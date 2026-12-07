unit rf_walkforward;
{$mode objfpc}{$H+}{$codepage utf8}
interface
uses Classes, SysUtils, Math, DateUtils, IniFiles, SyncObjs, rf_types, rf_data,
  rf_network, rf_fourier, rf_strategy, rf_strategy_cache, rf_autopilot, rf_calibration, rf_io;
type
  TWalkConfig = record
    Base: TAutoConfig;
    FirstTest, UntilTest: TDateTime;
    QualityMonths, PolicyMonths, CalibrationMonths, SelectionMonths, StepMonths: Integer;
    MinimumCalibration: Integer;
    Uncertainty: Double;
  end;
  TWalkBounds = array[0..5] of Integer;
  TWalkForwardTrainer = class;
  TWalkWorker = class(TThread)
  public
    Owner: TWalkForwardTrainer;
    Candidate: TStrategyCandidate;
    ErrorText: string;
    procedure Execute; override;
  end;
  TWalkForwardTrainer = class(TThread)
  private
    FConfig: TWalkConfig;
    FLock: TCriticalSection;
    FSnapshot: TAutoSnapshot;
    FStop, FPaused: Boolean;
    FNextCheck: QWord;
    FData: TMarketData;
    FCache, FFolder, FModelPath: string;
    FBounds: TWalkBounds;
    FFold, FNextID: Integer;
    procedure Note(const MessageText: string; Done: Int64 = 0; Total: Int64 = 0);
    procedure BuildCache;
    procedure TrainStage(C: TStrategyCandidate; Stage: Integer; Seed: LongWord);
    procedure TrainMember(C: TStrategyCandidate);
    procedure Calibrate(C: TStrategyCandidate);
    procedure SearchFold;
    procedure EvaluateFold;
  protected
    procedure Execute; override;
  public
    constructor Create(const Config: TWalkConfig);
    destructor Destroy; override;
    function ContinueWork: Boolean;
    procedure RequestStop;
    procedure TogglePause;
    function Snapshot: TAutoSnapshot;
  end;
function DefaultWalkConfig: TWalkConfig;
procedure ValidateWalkConfig(const C: TWalkConfig);
procedure SaveWalkConfig(const FileName: string; const C: TWalkConfig);
function LoadWalkConfig(const FileName: string): TWalkConfig;
function OriginAt(Data: TMarketData; Time: TDateTime): Integer;
procedure BuildWalkCache(const SourceFile, CacheFile: string; const C: TAutoConfig;
  ContinueWork: TContinueCalculation = nil; Progress: TCacheProgress = nil);
implementation

function DefaultWalkConfig: TWalkConfig;
begin
  Result.Base := DefaultAutoConfig; Result.Base.Population := 4; Result.Base.Workers := 4;
  Result.Base.Generations := 4; Result.Base.Epochs := 2; Result.Base.WindowSize := 8;
  Result.Base.Horizon := 48; Result.Base.Policy.CostBps := 2; Result.Base.Policy.StressCostBps := 5;
  Result.Base.Policy.DistanceScale := 4; Result.Base.Policy.MeanSquaredLoss := True;
  Result.Base.Fourier.HistoryBars := 512; Result.Base.Fourier.Harmonics := 12;
  Result.Base.Fourier.HalfLife := 192; Result.Base.MinTradesPerFold := 10;
  Result.Base.MaximumDrawdown := 10;
  Result.FirstTest := EncodeDate(2022,1,1); Result.UntilTest := EncodeDate(2027,1,1);
  Result.QualityMonths := 18; Result.PolicyMonths := 18;
  Result.CalibrationMonths := 3; Result.SelectionMonths := 3; Result.StepMonths := 3;
  Result.MinimumCalibration := 24; Result.Uncertainty := 1.28;
end;
procedure ValidateWalkConfig(const C: TWalkConfig);
begin
  ValidateAutoConfig(C.Base);
  if (C.FirstTest>=C.UntilTest) or (C.QualityMonths<1) or (C.PolicyMonths<1) or
    (C.CalibrationMonths<1) or (C.SelectionMonths<1) or (C.StepMonths<1) or
    (C.StepMonths>24) or (C.MinimumCalibration<8) or not Finite(C.Uncertainty) or
    (C.Uncertainty<0) or (C.Uncertainty>5) or (C.Base.Stride<>1) or
    (C.Base.SeedChampion<>'') or C.Base.EvaluateFinalTest then
    raise Exception.Create('Neplatná časová okna; nová populace v každém kroku, krok vzorků 1.');
end;
procedure SaveWalkConfig(const FileName: string; const C: TWalkConfig);
var F: TMemIniFile; S: TStringList;
begin
  SaveAutoConfig(FileName,C.Base); F := TMemIniFile.Create(FileName); S := TStringList.Create;
  try
    F.WriteInteger('WalkForward','Version',1);
    F.WriteString('WalkForward','FirstTest',FormatDateTime('yyyy-mm-dd',C.FirstTest));
    F.WriteString('WalkForward','UntilTest',FormatDateTime('yyyy-mm-dd',C.UntilTest));
    F.WriteInteger('WalkForward','QualityMonths',C.QualityMonths); F.WriteInteger('WalkForward','PolicyMonths',C.PolicyMonths);
    F.WriteInteger('WalkForward','CalibrationMonths',C.CalibrationMonths); F.WriteInteger('WalkForward','SelectionMonths',C.SelectionMonths);
    F.WriteInteger('WalkForward','StepMonths',C.StepMonths); F.WriteInteger('WalkForward','MinimumCalibration',C.MinimumCalibration);
    F.WriteString('WalkForward','Uncertainty',RealText(C.Uncertainty));
    F.GetStrings(S); AtomicText(FileName,S.Text);
  finally S.Free; F.Free; end;
end;
function LoadWalkConfig(const FileName: string): TWalkConfig;
var F: TMemIniFile;
begin
  Result := DefaultWalkConfig; Result.Base := LoadAutoConfig(FileName);
  Result.Base.Policy.MeanSquaredLoss := True; F := TMemIniFile.Create(FileName);
  try
    if F.ReadInteger('WalkForward','Version',0)<>1 then raise Exception.Create('Unknown walk-forward configuration');
    Result.FirstTest := ParseStamp(F.ReadString('WalkForward','FirstTest',''));
    Result.UntilTest := ParseStamp(F.ReadString('WalkForward','UntilTest',''));
    Result.QualityMonths := F.ReadInteger('WalkForward','QualityMonths',18);
    Result.PolicyMonths := F.ReadInteger('WalkForward','PolicyMonths',18);
    Result.CalibrationMonths := F.ReadInteger('WalkForward','CalibrationMonths',3);
    Result.SelectionMonths := F.ReadInteger('WalkForward','SelectionMonths',3);
    Result.StepMonths := F.ReadInteger('WalkForward','StepMonths',3);
    Result.MinimumCalibration := F.ReadInteger('WalkForward','MinimumCalibration',24);
    Result.Uncertainty := ReadReal(F.ReadString('WalkForward','Uncertainty','1.28'));
  finally F.Free; end;
  ValidateWalkConfig(Result);
end;
function OriginAt(Data: TMarketData; Time: TDateTime): Integer;
var L,H,M: Integer;
begin
  L := 0; H := Length(Data.Bars)-1;
  while L<H do begin M := L+(H-L) div 2; if Data.Bars[M].Time<Time then L := M+1 else H := M; end;
  Result := L;
end;
procedure BuildWalkCache(const SourceFile, CacheFile: string; const C: TAutoConfig;
  ContinueWork: TContinueCalculation; Progress: TCacheProgress);
var D: TMarketData; F: TFileStream; Reader: TStrategyCacheReader; Header: TCacheHeader;
  S: TStrategySample; Fit: TFourierFit; X: TVector; PackedX: array of Single;
  Y: Double; I,J,N: Integer; R: TBarrierResult; SourceHash,SettingsHash: LongWord;
begin
  SourceHash := FileFingerprint(SourceFile);
  SettingsHash := CacheSettingsHash(C.WindowSize,C.Horizon,1,C.Fourier,C.Policy.CostBps,C.Policy.DistanceScale);
  if FileExists(CacheFile) then begin
    Reader := TStrategyCacheReader.Create(CacheFile);
    try if (Reader.Header.SourceHash<>SourceHash) or (Reader.Header.SettingsHash<>SettingsHash) or
      (Reader.Header.Stage<>Ord(csTest)) then raise Exception.Create('Walk-forward cache mismatch');
    finally Reader.Free; end; Exit;
  end;
  D := TMarketData.Create; F := nil;
  try
    D.LoadCSV(SourceFile); D.LimitFourierCache(8); N := Length(D.Bars)-1;
    FillChar(Header,SizeOf(Header),0); Header.Magic := $52465343; Header.Version := StrategyCacheVersion;
    Header.SourceHash := SourceHash; Header.SettingsHash := SettingsHash;
    Header.Width := C.WindowSize*FourierFeatureCount; Header.WindowSize := C.WindowSize;
    Header.Horizon := C.Horizon; Header.Bars := N; Header.Stride := 1; Header.Stage := Ord(csTest);
    ForceDirectories(ExtractFilePath(CacheFile)); F := TFileStream.Create(CacheFile+'.writing',fmCreate);
    F.WriteBuffer(Header,SizeOf(Header));
    for I := Max(24,Max(C.WindowSize-1,C.Fourier.HistoryBars-1)) to N-C.Horizon-1 do begin
      if Assigned(ContinueWork) and not ContinueWork() then raise EAbort.Create('Příprava přerušena');
      FillChar(S,SizeOf(S),0); S.Origin := I; S.Time := D.Bars[I].Time;
      Fit := D.FourierAt(I,C.Horizon,C.Fourier); D.SampleFourier(I,C.WindowSize,C.Horizon,C.Fourier,X,Y);
      S.Quality := QualityScore(Y); S.ATR := Fit.Scale; S.Close := D.Bars[I].Close;
      S.Entry := D.Bars[I+1].Open; S.EntryTime := D.Bars[I+1].Time;
      S.Side := FourierSide(Fit,S.Close,C.Horizon); S.Inputs := PolicyInput(D,I,C.Horizon,Fit,0);
      if S.Side<>0 then for J := 0 to PolicyActions-1 do begin
        R := SimulateBarrier(D,I,C.Horizon,S.Side,J,Fit.Scale,C.Policy.CostBps,C.Policy.DistanceScale);
        S.NetR[J] := R.NetR; S.Returns[J] := R.NetReturn; S.StopFractions[J] := R.StopFraction;
        S.ExitIndex[J] := R.ExitIndex; S.ExitKind[J] := Ord(R.ExitKind); S.Ambiguous[J] := Ord(R.Ambiguous);
        S.ExitTime[J] := D.Bars[R.ExitIndex].Time; S.ExitPrice[J] := R.ExitPrice;
      end;
      SetLength(PackedX,Length(X)); for J := 0 to High(X) do PackedX[J] := X[J];
      F.WriteBuffer(S,SizeOf(S)); F.WriteBuffer(PackedX[0],Header.Width*SizeOf(Single)); Inc(Header.Count);
      if (I mod 512=0) and Assigned(Progress) then Progress('Příprava FT pro časová okna',I,N);
    end;
    if Header.Count<16 then raise Exception.Create('Too little walk-forward history');
    F.Position := 0; F.WriteBuffer(Header,SizeOf(Header)); CommitFile(F,CacheFile+'.writing',CacheFile);
  finally F.Free; D.Free; end;
end;

constructor TWalkForwardTrainer.Create(const Config: TWalkConfig);
begin
  inherited Create(True); FLock := TCriticalSection.Create; FConfig := Config;
  FConfig.Base.Directory := IncludeTrailingPathDelimiter(FConfig.Base.Directory);
  FConfig.Base.Policy.MeanSquaredLoss := True;
  ValidateWalkConfig(FConfig); FSnapshot.Running := True;
  FCache := FConfig.Base.Directory+'windows.rfc';
end;
destructor TWalkForwardTrainer.Destroy;
begin RequestStop; if not Suspended then WaitFor; FData.Free; FLock.Free; inherited Destroy; end;
procedure TWalkForwardTrainer.RequestStop;
begin if not Assigned(FLock) then Exit; FLock.Acquire; try FStop := True; FPaused := False; finally FLock.Release; end; end;
procedure TWalkForwardTrainer.TogglePause;
begin FLock.Acquire; try FPaused := not FPaused; FSnapshot.Paused := FPaused; finally FLock.Release; end; end;
function TWalkForwardTrainer.Snapshot: TAutoSnapshot;
begin FLock.Acquire; try Result := FSnapshot; finally FLock.Release; end; end;
function TWalkForwardTrainer.ContinueWork: Boolean;
var PausedNow,Check: Boolean; Tick: QWord;
begin
  repeat
    Tick := GetTickCount64; FLock.Acquire;
    try Result := not FStop; PausedNow := FPaused; Check := Tick>=FNextCheck;
      if Check then FNextCheck := Tick+250;
    finally FLock.Release; end;
    if Check and FileExists(FConfig.Base.Directory+'stop.request') then begin RequestStop; Exit(False); end;
    if not Result or not PausedNow then Exit; Sleep(30);
  until False;
end;
procedure TWalkForwardTrainer.Note(const MessageText: string; Done: Int64; Total: Int64);
begin FLock.Acquire; try FSnapshot.MessageText := MessageText; FSnapshot.Done := Done; FSnapshot.Total := Total; finally FLock.Release; end; end;
procedure TWalkForwardTrainer.BuildCache;
begin BuildWalkCache(FConfig.Base.SourceFile,FCache,FConfig.Base,@ContinueWork,@Note); end;

procedure TWalkForwardTrainer.TrainStage(C: TStrategyCandidate; Stage: Integer; Seed: LongWord);
var Reader: TStrategyCacheReader; S: TStrategySample; X: TVector;
  Order: array of Integer; I,J,T,Blocks,Count,BlockSize,First,Limit,Index: Integer;
  P,Q,D,MeanQ: Double; Rng: TRandomStream;
begin
  Reader := TStrategyCacheReader.Create(FCache); Rng := TRandomStream.Create(Seed);
  try
    Reader.Read(S,X); First := S.Origin;
    First := Max(First,FBounds[Stage]); Limit := FBounds[Stage+1]-FConfig.Base.Horizon;
    if Limit<=First then raise Exception.Create('Empty purged training slice');
    BlockSize := Max(16,FConfig.Base.Horizon); Blocks := (Limit-First+BlockSize-1) div BlockSize;
    SetLength(Order,Blocks); for I := 0 to Blocks-1 do Order[I] := I;
    for I := Blocks-1 downto 1 do begin J := Rng.Pick(I+1); T := Order[I]; Order[I] := Order[J]; Order[J] := T; end;
    Count := 0; MeanQ := 0;
    for I := 0 to Blocks-1 do begin
      Index := First+Order[I]*BlockSize; Reader.SeekOrigin(Index);
      while Reader.Read(S,X) do begin
        if (S.Origin>=Limit) or (S.Origin>=Index+BlockSize) then Break;
        if not ContinueWork then raise EAbort.Create('Učení přerušeno');
        if Stage=0 then begin
          P := C.Quality.Predict(X); Q := QualityScore(P); D := (Q-S.Quality)*Q*(1-Q);
          C.Quality.Train(X,P-D); MeanQ := MeanQ+S.Quality;
        end else begin
          if S.Side=0 then Continue;
          S.Inputs[0] := QualityScore(C.Quality.Predict(X)); C.Policy.Train(S.Inputs,S.NetR);
        end;
        Inc(Count); Inc(C.TrainingWindows);
      end;
    end;
    if Stage=0 then begin
      C.Quality.QualityBaseline := MeanQ/Max(1,Count); Inc(C.QualityPasses);
      C.Quality.FullTrainingPasses := C.QualityPasses; C.Quality.FullTrainingSamples := Count;
    end else Inc(C.PolicyPasses);
  finally Rng.Free; Reader.Free; end;
end;
procedure TWalkForwardTrainer.Calibrate(C: TStrategyCandidate);
var Reader: TStrategyCacheReader; S: TStrategySample; X: TVector; Pairs: TCalibrationPairs;
  Action,N,NextOrigin: Integer; RawR: Double;
begin
  Reader := TStrategyCacheReader.Create(FCache); N := 0; NextOrigin := FBounds[2];
  try
    Reader.SeekOrigin(NextOrigin);
    while Reader.Read(S,X) do begin
      if S.Origin+FConfig.Base.Horizon>=FBounds[3] then Break;
      if not ContinueWork then raise EAbort.Create('Kalibrace přerušena');
      if S.Origin<NextOrigin then Continue;
      S.Inputs[0] := QualityScore(C.Quality.Predict(X)); Action := C.Policy.Rank(S.Inputs,RawR);
      if Action<0 then Continue;
      SetLength(Pairs,N+1); Pairs[N].Raw := RawR; Pairs[N].Actual := S.NetR[Action]; Pairs[N].Time := S.Time;
      Inc(N); NextOrigin := S.Origin+FConfig.Base.Horizon;
    end;
    C.Policy.Calibration := FitReturnCalibration(Pairs,FConfig.MinimumCalibration,FConfig.Uncertainty);
  finally Reader.Free; end;
end;
procedure TWalkForwardTrainer.TrainMember(C: TStrategyCandidate);
var E: Integer; Seed: LongWord;
begin
  for E := 1 to FConfig.Base.Epochs do begin
    Seed := LongWord((QWord(FConfig.Base.Seed)+QWord(FFold)*104729+QWord(C.ID)*7919+QWord(C.QualityPasses)*73) and $FFFFFFFF);
    TrainStage(C,0,Seed); TrainStage(C,1,Seed xor $504F4C49);
  end;
  Calibrate(C);
  C.Metrics := EvaluateStrategy(C,FCache,FConfig.Base,@ContinueWork,nil,-1,FBounds[3],FBounds[4]);
end;
procedure TWalkWorker.Execute;
begin
  try SetExceptionMask([exInvalidOp,exDenormalized,exZeroDivide,exOverflow,exUnderflow,exPrecision]); Owner.TrainMember(Candidate);
  except on E:Exception do ErrorText := E.ClassName+': '+E.Message; end;
end;

procedure TWalkForwardTrainer.SearchFold;
var Members,Children: array of TStrategyCandidate; Workers: array of TWalkWorker;
  I,J,K,Gen,Count,Parent,Mate: Integer; G: TGenome; P: TPolicyConfig; Rng: TRandomStream;
  Best,Swap: TStrategyCandidate; Path,BestPath: string; F: TMemIniFile; Lines: TStringList;
  function Better(A,B: TStrategyCandidate): Boolean;
  begin Result := not Assigned(B); if Assigned(B) then Result :=
    (A.Metrics.Eligible and not B.Metrics.Eligible) or ((A.Metrics.Eligible=B.Metrics.Eligible) and (A.Metrics.Fitness>B.Metrics.Fitness)); end;
begin
  SetLength(Members,FConfig.Base.Population); Best := nil; FNextID := 1;
  Rng := TRandomStream.Create(LongWord((QWord(FConfig.Base.Seed)+QWord(FFold)*104729) and $FFFFFFFF));
  try
    for I := 0 to High(Members) do begin
      Members[I] := TStrategyCandidate.Create; Members[I].ID := FNextID; Inc(FNextID);
      FillChar(G,SizeOf(G),0); G.Kind := TNetKind(I mod 3); G.HiddenSize := 8+4*(I mod 3);
      G.WindowSize := FConfig.Base.WindowSize; G.Rate := 0.003; G.Momentum := 0.9;
      G.Seed := LongWord(1+Rng.Pick(1000000000)); G.InputMode := imFourierQuality;
      G.Fourier := FConfig.Base.Fourier; G.ID := Members[I].ID;
      Members[I].Quality := TNeuralNet.Create(G); Members[I].Quality.Horizon := FConfig.Base.Horizon;
      Members[I].Quality.TrainingSource := FConfig.Base.SourceFile+' / rolling quality';
      P := FConfig.Base.Policy; P.Hidden := 8+4*(I mod 3); P.Margin := 0.05; P.MinimumQuality := 0;
      P.MeanSquaredLoss := True; Members[I].Policy := TTradingPolicy.Create(P,G.Seed xor $504F4C49);
      Members[I].Policy.Calibration.Enabled := True; Members[I].Policy.Calibration.MinimumCount := FConfig.MinimumCalibration;
      Members[I].KnownThrough := FData.Bars[FBounds[4]-1].Time; Members[I].SourceName := FData.Name;
    end;
    for Gen := 1 to FConfig.Base.Generations do begin
      if not ContinueWork then raise EAbort.Create('Hledání přerušeno');
      Note(Format('Okno %d / generace %d z %d / úplné učební průchody',[FFold,Gen,FConfig.Base.Generations]));
      I := 0;
      while I<Length(Members) do begin
        Count := Min(FConfig.Base.Workers,Length(Members)-I); SetLength(Workers,Count);
        try
          for J := 0 to Count-1 do begin
            Members[I+J].Generation := Gen; Workers[J] := TWalkWorker.Create(True);
            Workers[J].Owner := Self; Workers[J].Candidate := Members[I+J]; Workers[J].Start;
          end;
          for J := 0 to Count-1 do Workers[J].WaitFor;
          for J := 0 to Count-1 do if Workers[J].ErrorText<>'' then raise Exception.Create(Workers[J].ErrorText);
        finally for J := 0 to High(Workers) do FreeAndNil(Workers[J]); end;
        Inc(I,Count);
      end;
      for I := 0 to High(Members) do begin
        Path := FFolder+Format('generation-%.3d',[Gen])+PathDelim+Format('candidate-%.5d',[Members[I].ID]);
        Members[I].Save(Path);
        if Better(Members[I],Best) then begin FreeAndNil(Best); Best := Members[I].Clone; BestPath := Path; end;
      end;
      if Gen=FConfig.Base.Generations then Break;
      for I := 0 to High(Members)-1 do for J := I+1 to High(Members) do if Better(Members[J],Members[I]) then begin Swap := Members[I]; Members[I] := Members[J]; Members[J] := Swap; end;
      SetLength(Children,Length(Members)); Children[0] := Members[0].Clone;
      for I := 1 to High(Children) do begin
        Parent := Rng.Pick(Max(2,Length(Members) div 2)); Mate := Rng.Pick(Max(2,Length(Members) div 2));
        Children[I] := TStrategyCandidate.Create; Children[I].ID := FNextID; Inc(FNextID); Children[I].Parent := Members[Parent].ID;
        G := Members[Parent].Quality.Genome; G.ParentID := G.ID; G.ID := Children[I].ID;
        G.Seed := LongWord(1+Rng.Pick(1000000000));
        if Rng.Uniform<FConfig.Base.Mutation then G.HiddenSize := Max(4,Min(32,G.HiddenSize+(Rng.Pick(3)-1)*4));
        Children[I].Quality := Members[Parent].Quality.Descendant(G);
        Children[I].Quality.Mutate(Rng,FConfig.Base.Mutation,Members[Mate].Quality);
        Children[I].Policy := Members[Parent].Policy.Offspring(Rng,FConfig.Base.Mutation,Members[Mate].Policy);
        Children[I].QualityPasses := Members[Parent].QualityPasses; Children[I].PolicyPasses := Members[Parent].PolicyPasses;
        Children[I].TrainingWindows := Members[Parent].TrainingWindows;
        Children[I].KnownThrough := Members[Parent].KnownThrough; Children[I].SourceName := Members[Parent].SourceName;
      end;
      for K := 0 to High(Members) do begin Members[K].Free; Members[K] := Children[K]; Children[K] := nil; end;
    end;
    FModelPath := BestPath; F := TMemIniFile.Create(''); Lines := TStringList.Create;
    try
      F.WriteString('Frozen','Candidate',BestPath); F.WriteString('Frozen','QualityHash',IntToHex(FileFingerprint(BestPath+PathDelim+'quality.rnn'),8));
      F.WriteString('Frozen','PolicyHash',IntToHex(FileFingerprint(BestPath+PathDelim+'policy.ini'),8));
      F.WriteString('Frozen','SelectionThrough',FormatDateTime('yyyy-mm-dd hh:nn:ss',Best.KnownThrough));
      F.GetStrings(Lines); AtomicText(FFolder+'frozen.ini',Lines.Text);
    finally Lines.Free; F.Free; end;
  finally
    for I := 0 to High(Members) do Members[I].Free;
    for I := 0 to High(Children) do Children[I].Free;
    Best.Free; Rng.Free;
  end;
end;

procedure TWalkForwardTrainer.EvaluateFold;
var C: TStrategyCandidate; M,RawM,BaseM: TStrategyMetrics; Cal: TReturnCalibration;
  Reader: TStrategyCacheReader; Sample: TStrategySample; X: TVector;
  Rows,Predictions,Lines: TStringList; F: TMemIniFile; Action,N: Integer;
  RawR,CalR,Actual,Q,RawSSE,CalSSE,BaseSSE,QualitySSE,QualityBaseSSE,RawMean,CalMean,ActualMean: Double;
  procedure Metrics(const Section: string; const Value: TStrategyMetrics);
  begin
    F.WriteString(Section,'NetPercent',RealText(Value.NetPercent)); F.WriteString(Section,'StressPercent',RealText(Value.StressPercent));
    F.WriteString(Section,'Drawdown',RealText(Value.Drawdown)); F.WriteString(Section,'StressDrawdown',RealText(Value.StressDrawdown));
    F.WriteInteger(Section,'Trades',Value.Trades); F.WriteInteger(Section,'Wins',Value.Wins);
  end;
begin
  C := TStrategyCandidate.Load(FModelPath); Rows := TStringList.Create; Lines := TStringList.Create;
  Predictions := TStringList.Create; F := TMemIniFile.Create(''); Reader := nil;
  try
    if not FileExists(FFolder+'test-opened.txt') then AtomicText(FFolder+'test-opened.txt',FormatDateTime('yyyy-mm-dd hh:nn:ss',Now));
    M := EvaluateStrategy(C,FCache,FConfig.Base,@ContinueWork,Rows,-1,FBounds[4],FBounds[5]);
    AtomicText(FFolder+'trades.csv',Rows.Text); Cal := C.Policy.Calibration;
    try C.Policy.Calibration.Enabled := False;
      RawM := EvaluateStrategy(C,FCache,FConfig.Base,@ContinueWork,Rows,-1,FBounds[4],FBounds[5]);
      AtomicText(FFolder+'raw-trades.csv',Rows.Text);
    finally C.Policy.Calibration := Cal; end;
    BaseM := EvaluateStrategy(C,FCache,FConfig.Base,@ContinueWork,Rows,4,FBounds[4],FBounds[5]);
    AtomicText(FFolder+'ft-trades.csv',Rows.Text);
    Predictions.Add('time;raw_R;calibrated_R;actual_R;prior_mean_R;quality;actual_quality;quality_baseline');
    Reader := TStrategyCacheReader.Create(FCache); Reader.SeekOrigin(FBounds[4]); N := 0;
    RawSSE := 0; CalSSE := 0; BaseSSE := 0; QualitySSE := 0; QualityBaseSSE := 0; RawMean := 0; CalMean := 0; ActualMean := 0;
    while Reader.Read(Sample,X) do begin
      if Sample.Origin+FConfig.Base.Horizon>=FBounds[5] then Break;
      if not ContinueWork then raise EAbort.Create('Vyhodnocení přerušeno');
      Q := QualityScore(C.Quality.Predict(X)); Sample.Inputs[0] := Q;
      Action := C.Policy.Rank(Sample.Inputs,RawR); if Action<0 then Continue;
      CalR := CalibratedReturn(Cal,RawR); Actual := Sample.NetR[Action]; Inc(N);
      RawSSE := RawSSE+Sqr(RawR-Actual); CalSSE := CalSSE+Sqr(CalR-Actual); BaseSSE := BaseSSE+Sqr(Cal.MeanTarget-Actual);
      QualitySSE := QualitySSE+Sqr(Q-Sample.Quality); QualityBaseSSE := QualityBaseSSE+Sqr(C.Quality.QualityBaseline-Sample.Quality);
      RawMean := RawMean+RawR; CalMean := CalMean+CalR; ActualMean := ActualMean+Actual;
      Predictions.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',Sample.Time)+';'+RealText(RawR)+';'+RealText(CalR)+';'+RealText(Actual)+';'+
        RealText(Cal.MeanTarget)+';'+RealText(Q)+';'+RealText(Sample.Quality)+';'+RealText(C.Quality.QualityBaseline));
    end;
    AtomicText(FFolder+'predictions.csv',Predictions.Text);
    F.WriteString('Fold','Candidate',FModelPath); F.WriteInteger('Fold','Index',FFold);
    F.WriteString('Fold','TestFirst',FormatDateTime('yyyy-mm-dd hh:nn:ss',FData.Bars[FBounds[4]].Time));
    F.WriteString('Fold','TestLast',FormatDateTime('yyyy-mm-dd hh:nn:ss',FData.Bars[FBounds[5]-1].Time));
    F.WriteBool('Fold','ValidationEligible',C.Metrics.Eligible);
    F.WriteString('Fold','Interpretation','Historical walk-forward research; previously observed dates are not a new independent holdout');
    Metrics('Calibrated',M); Metrics('Raw',RawM); Metrics('FixedFT',BaseM);
    F.WriteInteger('Accuracy','Samples',N); N := Max(1,N);
    F.WriteString('Accuracy','RawMSE',RealText(RawSSE/N)); F.WriteString('Accuracy','CalibratedMSE',RealText(CalSSE/N));
    F.WriteString('Accuracy','BaselineMSE',RealText(BaseSSE/N)); F.WriteString('Accuracy','QualityMSE',RealText(QualitySSE/N));
    F.WriteString('Accuracy','QualityBaselineMSE',RealText(QualityBaseSSE/N));
    F.WriteString('Accuracy','RawMean',RealText(RawMean/N)); F.WriteString('Accuracy','CalibratedMean',RealText(CalMean/N));
    F.WriteString('Accuracy','ActualMean',RealText(ActualMean/N));
    F.GetStrings(Lines); AtomicText(FFolder+'result.ini',Lines.Text);
    FLock.Acquire;
    try FSnapshot.ChampionPath := FModelPath; FSnapshot.Champion := M; finally FLock.Release; end;
    Note(Format('Okno %d / výnos %.3f %% / zátěž %.3f %% / obchody %d / MSE %.4f -> %.4f',
      [FFold,M.NetPercent,M.StressPercent,M.Trades,RawSSE/N,CalSSE/N]));
  finally Reader.Free; F.Free; Predictions.Free; Lines.Free; Rows.Free; C.Free; end;
end;

procedure TWalkForwardTrainer.Execute;
var Lock: TFileStream; Times: array[0..5] of TDateTime; T: TDateTime;
  I,Total: Integer; F: TMemIniFile; Protocol,ConfigPath: string; Saved: TStringList;
begin
  Lock := nil; Saved := nil;
  try
    try
      ForceDirectories(FConfig.Base.Directory);
      if not FileExists(FConfig.Base.Directory+'run.lock') then AtomicText(FConfig.Base.Directory+'run.lock','walk-forward');
      Lock := TFileStream.Create(FConfig.Base.Directory+'run.lock',fmOpenReadWrite or fmShareExclusive);
      ConfigPath := FConfig.Base.Directory+'requested.ini'; SaveWalkConfig(ConfigPath,FConfig);
      Protocol := 'WF1|'+IntToHex(FileFingerprint(ConfigPath),8)+'|'+IntToHex(FileFingerprint(FConfig.Base.SourceFile),8);
      if FileExists(FConfig.Base.Directory+'protocol.txt') then begin
        Saved := TStringList.Create; Saved.LoadFromFile(FConfig.Base.Directory+'protocol.txt');
        if Trim(Saved.Text)<>Protocol then raise Exception.Create('Walk-forward resume configuration/source mismatch');
      end else begin
        AtomicText(FConfig.Base.Directory+'protocol.txt',Protocol);
        SaveWalkConfig(FConfig.Base.Directory+'configuration.ini',FConfig);
      end;
      FData := TMarketData.Create; FData.LoadCSV(FConfig.Base.SourceFile); BuildCache;
      T := FConfig.FirstTest; Total := 0;
      while (T<FConfig.UntilTest) and (T<FData.Bars[High(FData.Bars)-1].Time) do begin Inc(Total); T := IncMonth(T,FConfig.StepMonths); end;
      if Total=0 then raise Exception.Create('No available walk-forward test periods');
      FLock.Acquire; try FSnapshot.Generations := Total; finally FLock.Release; end;
      T := FConfig.FirstTest; FFold := 0;
      while (T<FConfig.UntilTest) and (T<FData.Bars[High(FData.Bars)-1].Time) do begin
        if not ContinueWork then raise EAbort.Create('Časová okna zastavena');
        Inc(FFold); FLock.Acquire; try FSnapshot.Generation := FFold; finally FLock.Release; end;
        Times[4] := T; Times[5] := Min(FConfig.UntilTest,IncMonth(T,FConfig.StepMonths));
        Times[3] := IncMonth(Times[4],-FConfig.SelectionMonths);
        Times[2] := IncMonth(Times[3],-FConfig.CalibrationMonths);
        Times[1] := IncMonth(Times[2],-FConfig.PolicyMonths); Times[0] := IncMonth(Times[1],-FConfig.QualityMonths);
        for I := 0 to 5 do FBounds[I] := OriginAt(FData,Times[I]);
        if FBounds[0]<Max(FConfig.Base.Fourier.HistoryBars,FConfig.Base.WindowSize) then
          raise Exception.Create('Insufficient history before first training window');
        for I := 0 to 4 do if FBounds[I+1]-FBounds[I]<=FConfig.Base.Horizon+16 then
          raise Exception.Create('Time window is too short after label purge');
        FFolder := FConfig.Base.Directory+'fold-'+FormatDateTime('yyyymmdd',T)+PathDelim; ForceDirectories(FFolder);
        if FileExists(FFolder+'frozen.ini') then begin
            F := TMemIniFile.Create(FFolder+'frozen.ini');
            try FModelPath := F.ReadString('Frozen','Candidate','');
              if (F.ReadString('Frozen','QualityHash','')<>IntToHex(FileFingerprint(FModelPath+PathDelim+'quality.rnn'),8)) or
                (F.ReadString('Frozen','PolicyHash','')<>IntToHex(FileFingerprint(FModelPath+PathDelim+'policy.ini'),8)) then
                raise Exception.Create('Frozen fold weights changed');
            finally F.Free; end;
        end else begin
          if FileExists(FFolder+'result.ini') then raise Exception.Create('Completed fold has no frozen model record');
          SearchFold;
        end;
        if not FileExists(FFolder+'result.ini') then begin
          EvaluateFold;
        end else begin
          F := TMemIniFile.Create(FFolder+'result.ini');
          try
            if F.ReadString('Fold','Candidate','')<>FModelPath then
              raise Exception.Create('Completed fold candidate mismatch');
          finally F.Free; end;
          FLock.Acquire; try FSnapshot.ChampionPath := FModelPath; finally FLock.Release; end;
          Note('Obnoveno dokončené okno '+IntToStr(FFold));
        end;
        T := IncMonth(T,FConfig.StepMonths);
      end;
      AtomicText(FConfig.Base.Directory+'complete.txt','Completed '+IntToStr(FFold)+' chronological folds');
    except on E:Exception do begin FLock.Acquire; try FSnapshot.ErrorText := E.Message; finally FLock.Release; end; end;
    end;
  finally
    Saved.Free; Lock.Free; FLock.Acquire;
    try FSnapshot.Running := False; FSnapshot.Finished := True; finally FLock.Release; end;
  end;
end;
end.
