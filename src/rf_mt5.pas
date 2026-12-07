unit rf_mt5;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, rf_types, rf_network, rf_projection, rf_io, rf_strategy;

procedure ExportMT5(Net: TNeuralNet; const FileName: string;
  Mode: TProjectionMode; Period: Integer; CoreOnly: Boolean = False;
  Policy: TTradingPolicy = nil);

implementation

function QuotedMQL(const Value: string): string;
begin
  Result := StringReplace(Value, '\', '\\', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '\"', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
  Result := '"' + Result + '"';
end;

procedure Core(S: TStrings);
begin
  {$I rf_mt5_core.inc}
end;

procedure Indicator(S: TStrings);
begin
  {$I rf_mt5_indicator.inc}
end;

procedure PolicyCore(S: TStrings);
begin
  {$I rf_mt5_policy.inc}
end;

procedure ExportMT5(Net: TNeuralNet; const FileName: string;
  Mode: TProjectionMode; Period: Integer; CoreOnly: Boolean; Policy: TTradingPolicy);
var S: TStringList; W: TVector; G: TGenome; I, J, Width, Offset, H, R, Gates: Integer;
  Kinds, Widths, Inputs, Bases, Acts, Line, TempName, Symbol, Timeframe, Source: string;
  Payload: UTF8String;
  At: Integer; Output: TFileStream;
  FT: TFourierConfig;
  procedure Append(var List: string; Value: Integer);
  begin if List <> '' then List := List + ','; List := List + IntToStr(Value); end;
  procedure Define(const Name, Value: string);
  begin S.Add('#define ' + Name + ' ' + Value); end;
begin
  if not Assigned(Net) or (Period < 1) or (Period > 5000) then raise Exception.Create('Invalid MT5 export settings');
  G := EffectiveGenome(Net.Genome); ValidateTopology(G); W := Net.Weights;
  if Assigned(Policy) then begin
    ValidatePolicy(Policy.Config);
    if G.InputMode<>imFourierQuality then raise Exception.Create('Trading policy requires a Fourier quality model');
  end;
  S := TStringList.Create; Output := nil; TempName := '';
  try
    S.Add('// NeuralMt4Chart - remind.cz / frozen champion #' + IntToStr(G.ID));
    if Assigned(Policy) then begin
      S.Add('// Quality lineage passes: '+IntToStr(Net.FullTrainingPasses));
      if Net.FullTrainingSamples>0 then S.Add('// Samples in latest complete quality pass: '+IntToStr(Net.FullTrainingSamples))
      else S.Add('// Per-pass sample count not recorded in this legacy checkpoint; see candidate.ini for cumulative training windows.');
    end
    else S.Add('// Full training passes: ' + IntToStr(Net.FullTrainingPasses) +
      '; samples in each complete pass: ' + IntToStr(Net.FullTrainingSamples));
    FT := DefaultFourierConfig;
    if G.InputMode = imFourierQuality then begin
      FT := G.Fourier;
      S.Add('// FT predicts OHLC4; NN output is the logit of whole-curve quality. Quality never scales the price curve.');
    end else S.Add('// MA is derived from a log-linear price scenario ending at the NN horizon target.');
    Define('NNFTHistory',IntToStr(FT.HistoryBars)); Define('NNFTHarmonics',IntToStr(FT.Harmonics));
    Define('NNFTWeight',IntToStr(FT.WeightMode)); Define('NNFTIterations',IntToStr(FT.MaxIterations));
    Define('NNFTHalfLife',RealText(FT.HalfLife)); Define('NNFTTolerance',RealText(FT.ToleranceATR));
    Define('NNFTThreshold',RealText(FT.AcceptQuality)); Define('NNFTBaseline',RealText(Net.QualityBaseline));
    Define('NNInputMode', IntToStr(Ord(G.InputMode)));
    Define('NNFeatureCount', IntToStr(InputFeatures(G.InputMode)));
    S.Add('// Input: ' + InputModeName(G.InputMode));
    Define('NNLayers', IntToStr(G.LayerCount)); Define('NNWindow', IntToStr(G.WindowSize));
    Define('NNHorizon', IntToStr(Net.Horizon)); Define('NNChampion', IntToStr(G.ID));
    Define('NNGPU', LowerCase(BoolToStr(Net.IsGPU, True)));
    Define('NNFlat', LowerCase(BoolToStr(FlattenedInput(G), True)));
    Define('NNPriceScale', RealText(Net.PriceScale)); Define('NNVolumeScale', RealText(Net.VolumeScale));
    Source := Net.TrainingSource; At := Pos(' / ',Source);
    if At>0 then Source := Copy(Source,1,At-1);
    Source := ExtractFileName(Source);
    Define('NNSource', QuotedMQL(Source));
    Symbol := ''; Timeframe := 'CURRENT'; At := Pos('_', Source);
    if At > 1 then begin
      Symbol := Copy(Source, 1, At - 1); Delete(Source, 1, At); At := Pos('_', Source);
      if At > 1 then Timeframe := UpperCase(Copy(Source, 1, At - 1));
      if Pos('|' + Timeframe + '|', '|M1|M2|M3|M4|M5|M6|M10|M12|M15|M20|M30|H1|H2|H3|H4|H6|H8|H12|D1|W1|MN1|') = 0 then begin
        Symbol := ''; Timeframe := 'CURRENT';
      end;
    end;
    Define('NNExpectedSymbol', QuotedMQL(Symbol)); Define('NNExpectedPeriod', 'PERIOD_' + Timeframe);
    case Mode of
      pmPrice: Define('NNDefaultMode', 'PriceTarget');
      pmSMA: Define('NNDefaultMode', 'SMAProjection');
      pmEMA: Define('NNDefaultMode', 'EMAProjection');
    end;
    Define('NNDefaultPeriod', IntToStr(Period));
    Width := InputFeatures(G.InputMode); if FlattenedInput(G) then Width := Width * G.WindowSize;
    Offset := 0; Kinds := ''; Widths := ''; Inputs := ''; Bases := ''; Acts := '';
    for I := 0 to G.LayerCount - 1 do begin
      H := G.Layers[I].Neurons; R := H; if G.Layers[I].Kind = lkDense then R := 0;
      Gates := 1;
      if G.Layers[I].Kind = lkLSTM then Gates := 4;
      if G.Layers[I].Kind = lkGRU then begin if Net.IsGPU then Gates := 2 else Gates := 3; end;
      Append(Kinds, Ord(G.Layers[I].Kind)); Append(Widths, H); Append(Inputs, Width);
      Append(Bases, Offset); Append(Acts, Ord(G.Layers[I].Activation));
      Inc(Offset, Gates * H * (Width + R + 1));
      if Net.IsGPU and (G.Layers[I].Kind = lkGRU) then Inc(Offset, H * (Width + H + 2));
      Width := H;
    end;
    if Offset + Width + 1 <> Length(W) then raise Exception.Create('Unsupported MT5 weight layout');
    Define('NNOutput', IntToStr(Offset));
    S.Add('int NNKind[]={' + Kinds + '}, NNWidth[]={' + Widths + '}, NNInput[]={' + Inputs + '};');
    S.Add('int NNBase[]={' + Bases + '}, NNAct[]={' + Acts + '};');
    S.Add('double NNWeights[]={');
    I := 0;
    while I < Length(W) do begin
      Line := '';
      for J := 0 to 5 do if I < Length(W) then begin
        if not Finite(W[I]) then raise Exception.Create('Non-finite export parameter');
        Line := Line + RealText(W[I]); Inc(I); if I < Length(W) then Line := Line + ',';
      end;
      S.Add(Line);
    end;
    S.Add('};'); Core(S);
    if Assigned(Policy) then begin
      Define('NNPolicy','1'); Define('NPFeatures',IntToStr(PolicyFeatures));
      Define('NPActions',IntToStr(PolicyActions)); Define('NPHidden',IntToStr(Policy.Config.Hidden));
      Define('NPMask',IntToStr(Policy.Config.ActionMask));
      Define('NPMargin',RealText(Policy.Config.Margin));
      Define('NPQuality',RealText(Policy.Config.MinimumQuality));
      Define('NPRisk',RealText(Policy.Config.RiskFraction));
      Define('NPExposure',RealText(Policy.Config.MaxExposure));
      Define('NPCost',RealText(Policy.Config.CostBps));
      Define('NPStressCost',RealText(Policy.Config.StressCostBps));
      Define('NPDistanceScale',RealText(Policy.Config.DistanceScale));
      Define('NPCalibrated',IntToStr(Ord(Policy.Calibration.Enabled)));
      Define('NPCalReady',IntToStr(Ord(Policy.Calibration.Ready)));
      Define('NPCalOffset',RealText(Policy.Calibration.Offset));
      Define('NPCalSlope',RealText(Policy.Calibration.Slope));
      Define('NPCalPenalty',RealText(Policy.Calibration.Penalty));
      Define('NPCalLow',RealText(Policy.Calibration.Low));
      Define('NPCalHigh',RealText(Policy.Calibration.High));
      S.Add('// Frozen neural TP/SL policy; expected R is an estimate, not a probability.');
      S.Add('double NPWeights[]={');
      W := Policy.Weights; I := 0;
      while I<Length(W) do begin
        Line := '';
        for J := 0 to 5 do if I<Length(W) then begin
          if not Finite(W[I]) then raise Exception.Create('Non-finite policy parameter');
          Line := Line+RealText(W[I]); Inc(I); if I<Length(W) then Line := Line+',';
        end;
        S.Add(Line);
      end;
      S.Add('};'); PolicyCore(S);
    end;
    if not CoreOnly then Indicator(S);
    Payload := UTF8Encode(S.Text); TempName := TransactionName(FileName); Output := TFileStream.Create(TempName, fmCreate);
    if Length(Payload) > 0 then Output.WriteBuffer(Payload[1], Length(Payload));
    CommitFile(Output, TempName, FileName);
  finally
    Output.Free; if (TempName <> '') and FileExists(TempName) then DeleteFile(TempName); S.Free;
  end;
end;

end.
