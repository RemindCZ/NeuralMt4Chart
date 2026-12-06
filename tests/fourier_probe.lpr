program fourier_probe;
{$mode objfpc}{$H+}{$codepage utf8}
uses Classes, SysUtils, Math, IniFiles, rf_types, rf_data, rf_network,
  rf_population, rf_projection, rf_fourier, rf_mt5, rf_analysis;
var Data: TMarketData; Run: TPopulation; Net, Loaded: TNeuralNet; C: TRunConfig;
  S: TRunSnapshot; M, Test: TMetrics; Report: TMemIniFile; Rows: TStringList;
  Folder: string; Started, Printed: QWord; I, A, B, Accepted, Rejected: Integer;
  X, Curve: TVector; Y, P, AcceptedQ, RejectedQ, MinPrice, MaxPrice: Double;
begin
  Data:=nil; Run:=nil; Net:=nil; Loaded:=nil; Report:=nil; Rows:=nil;
  try
    if ParamCount<2 then raise Exception.Create('Usage: fourier_probe input.csv new-output-folder');
    SetExceptionMask([exInvalidOp,exDenormalized,exZeroDivide,exOverflow,exUnderflow,exPrecision]);
    Folder:=IncludeTrailingPathDelimiter(ExpandFileName(ParamStr(2)));
    if FileExists(Folder+'summary.ini') then raise Exception.Create('Choose a new report directory');
    ForceDirectories(Folder); Data:=TMarketData.Create; Data.LoadCSV(ParamStr(1));
    C:=DefaultRunConfig; C.Population:=4; C.Workers:=4; C.Generations:=2;
    C.EpochsPerGeneration:=3; C.SamplesPerEpoch:=256; C.WindowSize:=24; C.HiddenSize:=8; C.Horizon:=12;
    C.InputMode:=imFourierQuality; C.Fourier:=DefaultFourierConfig;
    C.TopologyMutation:=False; C.ChampionPasses:=2;
    Run:=TPopulation.Create(Data,C); Started:=GetTickCount64; Printed:=Started; Run.Start;
    repeat
      Sleep(100); S:=Run.Snapshot;
      if (GetTickCount64-Printed>=10000) or S.Finished then begin
        WriteLn(S.MessageText,' jobs=',S.CompletedJobs,'/',S.TotalJobs,' pass=',S.RefinePass,
          '/',S.RefinePasses,' samples=',S.RefineSamples,'/',S.RefineTotal);
        Flush(Output); Printed:=GetTickCount64;
      end;
    until S.Finished;
    Run.WaitFor; if S.ErrorText<>'' then raise Exception.Create(S.ErrorText);
    Net:=Run.ChampionCopy; if not Assigned(Net) then raise Exception.Create('Missing champion');
    Net.Bounds(Data,dsTrain,A,B);
    if (S.RefineTotal<>B-A+1) or (S.RefineCompleted<>C.ChampionPasses) or
      (S.ChampionMetrics.MSE>S.RefineBaselineMSE) then raise Exception.Create('Incomplete or regressed champion refinement');
    M:=Evaluate(Net,Data,dsValidation,0); Test:=Evaluate(Net,Data,dsTest,0);
    Net.Save(Folder+'fourier-champion.rnn'); Loaded:=TNeuralNet.Load(Folder+'fourier-champion.rnn');
    Net.Sample(Data,High(Data.Bars),X,Y); P:=Net.Predict(X);
    if Abs(P-Loaded.Predict(X))>1e-10 then raise Exception.Create('Checkpoint mismatch');
    ExportMT5(Net,Folder+'NeuralMt4Chart_Fourier.mq5',pmPrice,20);
    Rows:=TStringList.Create; RunHoldout(Net,Data,2,0,Rows); Rows.SaveToFile(Folder+'holdout.csv');
    Net.Bounds(Data,dsTest,A,B); Accepted:=0; Rejected:=0; AcceptedQ:=0; RejectedQ:=0;
    Rows.Clear; Rows.Add('time;nn_quality;actual_ft_quality');
    for I:=A to B do begin
      Net.Sample(Data,I,X,Y); P:=QualityScore(Net.Predict(X)); Y:=QualityScore(Y);
      Rows.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',Data.Bars[I].Time)+';'+RealText(P)+';'+RealText(Y));
      if P>=Net.Genome.Fourier.AcceptQuality then begin Inc(Accepted); AcceptedQ:=AcceptedQ+Y; end
      else begin Inc(Rejected); RejectedQ:=RejectedQ+Y; end;
    end;
    Rows.SaveToFile(Folder+'quality-all-origins.csv');
    Curve:=ProjectFourier(Data,High(Data.Bars),Net.Horizon,20,Net.Genome.Fourier,pmPrice);
    Rows.Clear; Rows.Add('future_bar;ft_ohlc4'); MinPrice:=Curve[0]; MaxPrice:=Curve[0];
    for I:=0 to High(Curve) do begin
      Rows.Add(RealText(I/8.0)+';'+RealText(Curve[I])); MinPrice:=Min(MinPrice,Curve[I]); MaxPrice:=Max(MaxPrice,Curve[I]);
    end;
    Rows.SaveToFile(Folder+'ft-curve.csv');
    Report:=TMemIniFile.Create(Folder+'summary.ini'); WriteFourier(Report,Net.Genome.Fourier);
    Report.WriteString('Data','Source',Data.Fingerprint); Report.WriteInteger('Data','Bars',Length(Data.Bars));
    Report.WriteString('Run','Seconds',RealText((GetTickCount64-Started)/1000));
    Report.WriteInteger('Run','FullPassesExecuted',S.RefineCompleted); Report.WriteInteger('Run','SelectedPass',S.RefineSelectedPass);
    Report.WriteInteger('Run','SamplesPerPass',S.RefineTotal); Report.WriteString('Champion','Topology',TopologyText(Net.Genome));
    Report.WriteString('Champion','TrainQualityMean',RealText(Net.QualityBaseline));
    Report.WriteInteger('Validation','Samples',M.Count); Report.WriteString('Validation','MSE',RealText(M.MSE));
    Report.WriteString('Validation','BaselineMSE',RealText(M.BaselineMSE)); Report.WriteString('Validation','SkillPercent',RealText(M.Skill*100));
    Report.WriteInteger('Test','Samples',Test.Count); Report.WriteString('Test','MSE',RealText(Test.MSE));
    Report.WriteString('Test','BaselineMSE',RealText(Test.BaselineMSE)); Report.WriteString('Test','SkillPercent',RealText(Test.Skill*100));
    Report.WriteInteger('Test','Accepted',Accepted); Report.WriteInteger('Test','Rejected',Rejected);
    if Accepted>0 then Report.WriteString('Test','AcceptedActualQuality',RealText(AcceptedQ/Accepted));
    if Rejected>0 then Report.WriteString('Test','RejectedActualQuality',RealText(RejectedQ/Rejected));
    Report.WriteString('Curve','Minimum',RealText(MinPrice)); Report.WriteString('Curve','Maximum',RealText(MaxPrice));
    Report.UpdateFile;
    WriteLn('PASS FT quality training, complete validation, checkpoint, continuous curve and MT5 export; seconds=',(GetTickCount64-Started)/1000:0:1);
  except on E:Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
  Rows.Free; Report.Free; Loaded.Free; Net.Free; Run.Free; Data.Free;
end.
