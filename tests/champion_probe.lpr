program champion_probe;
{$mode objfpc}{$H+}{$codepage utf8}
uses Classes, SysUtils, Math, IniFiles, rf_types, rf_data, rf_network,
  rf_population, rf_projection, rf_mt5;
var Data: TMarketData; Run: TPopulation; Net, Loaded: TNeuralNet; C: TRunConfig;
  S: TRunSnapshot; M, Holdout: TMetrics; Report: TMemIniFile; Rows: TStringList;
  Folder: string; Started, Printed: QWord; I, A, B: Integer; X, Curve: TVector; Y, P: Double;
begin
  Data:=nil; Run:=nil; Net:=nil; Loaded:=nil; Report:=nil; Rows:=nil;
  try
    if ParamCount<2 then raise Exception.Create('Usage: champion_probe input.csv new-output-folder [gpu]');
    SetExceptionMask([exInvalidOp,exDenormalized,exZeroDivide,exOverflow,exUnderflow,exPrecision]);
    Folder:=IncludeTrailingPathDelimiter(ExpandFileName(ParamStr(2)));
    if FileExists(Folder+'summary.ini') then raise Exception.Create('Choose a new report directory');
    ForceDirectories(Folder); Data:=TMarketData.Create; Data.LoadCSV(ParamStr(1));
    C:=DefaultRunConfig; C.Population:=4; C.Workers:=2; C.Generations:=1;
    C.EpochsPerGeneration:=2; C.SamplesPerEpoch:=128; C.WindowSize:=250; C.Horizon:=13;
    C.CustomTopology:=True; C.TopologyMutation:=False; C.TopologyGPU:=ParamStr(3)='gpu';
    C.LayerCount:=3; C.ChampionPasses:=3;
    for I:=0 to 2 do begin C.Layers[I].Kind:=lkLSTM; C.Layers[I].Activation:=acTanh; end;
    C.Layers[0].Neurons:=8; C.Layers[1].Neurons:=5; C.Layers[2].Neurons:=3;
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
    Data.Bounds(dsTrain,Net.Genome.WindowSize,Net.Horizon,A,B);
    if (S.RefineTotal<>B-A+1) or (S.RefineCompleted<>C.ChampionPasses) or
      (S.ChampionMetrics.MSE>S.RefineBaselineMSE) then raise Exception.Create('Incomplete or regressed champion refinement');
    M:=Evaluate(Net,Data,dsValidation,0);
    if (M.Count<>S.ChampionMetrics.Count) or (Abs(M.MSE-S.ChampionMetrics.MSE)>1e-10) then
      raise Exception.Create('Selection/full validation mismatch');
    Holdout:=Evaluate(Net,Data,dsTest,0);
    Net.Save(Folder+'champion.rnn'); Loaded:=TNeuralNet.Load(Folder+'champion.rnn');
    Net.Sample(Data,High(Data.Bars),X,Y);
    P:=Net.Predict(X); if Abs(P-Loaded.Predict(X))>1e-7 then raise Exception.Create('Checkpoint mismatch');
    ExportMT5(Net,Folder+'NeuralMt4Chart_BTCUSD_H1.mq5',pmEMA,20);
    ExportMT5(Net,Folder+'portable-99.mqh',pmEMA,20,True);
    Rows:=TStringList.Create; Rows.Add(RealText(P));
    for I:=0 to High(X) do Rows[0]:=Rows[0]+';'+RealText(X[I]); Rows.SaveToFile(Folder+'portable-99.csv');
    Curve:=SmoothCurve(ProjectCurve(Data.Bars,High(Data.Bars),Net.Horizon,20,pmEMA,Net.OutputReturn(Data,High(Data.Bars),P)));
    Rows.Clear; Rows.Add('future_bar;EMA20_projection');
    for I:=0 to High(Curve) do Rows.Add(RealText(I/8.0)+';'+RealText(Curve[I]));
    Rows.SaveToFile(Folder+'ma-projection.csv');
    Report:=TMemIniFile.Create(Folder+'summary.ini');
    Report.WriteString('Data','Source',Data.Fingerprint); Report.WriteInteger('Data','Bars',Length(Data.Bars));
    Report.WriteString('Run','Seconds',RealText((GetTickCount64-Started)/1000));
    Report.WriteInteger('Run','FullPassesExecuted',S.RefineCompleted);
    Report.WriteInteger('Run','SelectedPass',S.RefineSelectedPass);
    Report.WriteString('Run','ValidationBefore',RealText(S.RefineBaselineMSE));
    Report.WriteInteger('Champion','BestCompletePass',Net.FullTrainingPasses);
    Report.WriteInteger('Champion','TrainingSamplesPerPass',Net.FullTrainingSamples);
    Report.WriteString('Champion','Topology',TopologyText(Net.Genome));
    Report.WriteString('Champion','InputMode',InputModeName(Net.Genome.InputMode));
    Report.WriteInteger('Champion','Window',Net.Genome.WindowSize);
    Report.WriteInteger('Champion','Horizon',Net.Horizon);
    Report.WriteInteger('Validation','Samples',M.Count); Report.WriteString('Validation','MSE',RealText(M.MSE));
    Report.WriteString('Validation','SkillPercent',RealText(M.Skill*100));
    Report.WriteInteger('Holdout','Samples',Holdout.Count); Report.WriteString('Holdout','MSE',RealText(Holdout.MSE));
    Report.WriteString('Holdout','SkillPercent',RealText(Holdout.Skill*100)); Report.UpdateFile;
    WriteLn('PASS full champion training, full validation, checkpoint, MA and MT5 export; seconds=',(GetTickCount64-Started)/1000:0:1);
  except on E:Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
  Rows.Free; Report.Free; Loaded.Free; Net.Free; Run.Free; Data.Free;
end.
