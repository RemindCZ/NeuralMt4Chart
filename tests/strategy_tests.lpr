program strategy_tests;
{$mode objfpc}{$H+}{$codepage utf8}
uses {$ifdef unix}cthreads,{$endif} Classes, SysUtils, Math, IniFiles, rf_types, rf_data,
  rf_fourier, rf_network, rf_strategy, rf_strategy_cache, rf_autopilot, rf_mt5, rf_projection;
var Checks: Integer; Root: string;
procedure Check(OK: Boolean; const MessageText: string);
begin Inc(Checks); if not OK then raise Exception.Create('FAIL: '+MessageText); end;

procedure PolicyTests;
var P,L,C: TTradingPolicy; Conf: TPolicyConfig; Rng: TRandomStream;
  X: TPolicyInput; Y,A,B: TActionValues; G,Dummy: TVector;
  I,J: Integer; Old,V1,V2,Loss1,Loss2: Double;
begin
  Conf := DefaultPolicyConfig; Conf.Hidden := 4; P := TTradingPolicy.Create(Conf,42); L := nil; C := nil;
  Rng := TRandomStream.Create(91);
  try
    for I := 0 to High(X) do X[I] := 0.1*Sin(I); X[0] := 0.6; X[1] := 1;
    for I := 0 to High(Y) do Y[I] := Cos(I)*0.4;
    Loss1 := P.Gradient(X,Y,G);
    for I := 0 to High(P.Weights) do begin
      Old := P.Weights[I]; P.Weights[I] := Old+1e-5; V1 := P.Gradient(X,Y,Dummy);
      P.Weights[I] := Old-1e-5; V2 := P.Gradient(X,Y,Dummy); P.Weights[I] := Old;
      Check(Abs((V1-V2)/2e-5-G[I])<1e-7,'policy gradient '+IntToStr(I));
    end;
    for I := 1 to 200 do P.Train(X,Y);
    Loss2 := P.Gradient(X,Y,G); Check(Loss2<Loss1*0.8,'supervised policy learns targets');
    P.Save(Root+'policy.ini'); L := TTradingPolicy.Load(Root+'policy.ini'); A := P.Predict(X); B := L.Predict(X);
    for I := 0 to High(A) do Check(A[I]=B[I],'policy persistence');
    C := P.Offspring(Rng,0.5,L); Check(C.Config.Hidden>=4,'policy genetics');
    B := P.Predict(X); for I := 0 to High(A) do Check(A[I]=B[I],'parent remains immutable');
    for J := 0 to PolicyActions-1 do begin
      Check(TradeAction(J).TP>0,'TP positive'); Check(TradeAction(J).SL>0,'SL positive');
      Check(TradeAction(J).Direction=1-2*Ord(J>=9),'action direction');
    end;
  finally P.Free; L.Free; C.Free; Rng.Free; end;
end;

procedure BarrierTests;
var D: TMarketData; R: TBarrierResult; I: Integer;
begin
  D := TMarketData.Create;
  try
    SetLength(D.Bars,5);
    for I := 0 to 4 do begin D.Bars[I].Open := 100; D.Bars[I].High := 100.2; D.Bars[I].Low := 99.8; D.Bars[I].Close := 100; end;
    D.Bars[1].High := 103; D.Bars[1].Low := 98;
    R := SimulateBarrier(D,0,3,1,4,1,2);
    Check(R.Ambiguous and (R.ExitKind=ekStopLoss),'SL first on ambiguous long'); Check(Abs(R.NetReturn+0.0102)<1e-12,'long stop costs');
    R := SimulateBarrier(D,0,3,1,13,1,2);
    Check(R.Ambiguous and (R.ExitKind=ekStopLoss),'opposite direction SL first');
    D.Bars[1].High := 100.2; D.Bars[1].Low := 99.8; D.Bars[2].Open := 97; D.Bars[2].High := 98; D.Bars[2].Low := 96;
    R := SimulateBarrier(D,0,3,1,4,1,0); Check((R.ExitKind=ekGapStop) and (R.ExitPrice=97),'gap fills at worse open');
    D.Bars[2].Open := 104; D.Bars[2].High := 105; D.Bars[2].Low := 103;
    R := SimulateBarrier(D,0,3,1,4,1,0); Check((R.ExitKind=ekTakeProfit) and (R.ExitPrice=102),'TP gap capped at target');
    Check(Abs(RiskExposure(DefaultPolicyConfig,0.01)-0.5)<1e-12,'fixed risk sizing');
    Check(RiskExposure(DefaultPolicyConfig,0.0001)=1,'notional cap');
    R := SimulateBarrier(D,0,3,1,4,1,0,2); Check((R.ExitKind=ekTakeProfit) and (R.ExitPrice=104),'scaled ATR barriers');
  finally D.Free; end;
end;

procedure CacheTests;
var D: TMarketData; FT: TFourierConfig; F1,F2: TFourierFit; X1,X2: TPolicyInput;
  I,Fold: Integer; Stage: TCacheStage; Lines: TStringList; Reader: TStrategyCacheReader;
  S: TStrategySample; X: TVector; C: TAutoConfig; T: TAutoTrainer; Snap: TAutoSnapshot;
  A,B: TStrategyCandidate; State: TMemIniFile; PathA,PathB: string;
begin
  D := TMarketData.Create; Lines := TStringList.Create; A := nil; B := nil;
  try
    D.MakeDemo(800,2015); FT := DefaultFourierConfig; FT.HistoryBars := 32; FT.Harmonics := 2;
    D.LimitFourierCache(2); F1 := D.FourierAt(100,4,FT);
    X1 := PolicyInput(D,100,4,F1,0.7);
    D.Bars[104].Close := D.Bars[104].Close*1.1; D.InvalidateFourier;
    F2 := D.FourierAt(100,4,FT); X2 := PolicyInput(D,100,4,F2,0.7);
    for I := 0 to High(X1) do Check(X1[I]=X2[I],'policy feature causality');
    F2 := D.FourierAt(102,4,FT); F2 := D.FourierAt(100,4,FT);
    Check(F1.Future[4]=F2.Future[4],'bounded cache collision');
    Check(not SampleStage(318,4,800,Stage,Fold),'purge quality boundary');
    Check(not SampleStage(478,4,800,Stage,Fold),'purge policy boundary');
    Check(SampleStage(480,4,800,Stage,Fold) and (Stage=csValidation),'validation stage');
    Check(SampleStage(640,4,800,Stage,Fold) and (Stage=csTest),'test stage');
    D.MakeDemo(800,2015); Lines.Add('DATE;OPEN;HIGH;LOW;CLOSE;VOLUME');
    for I := 0 to High(D.Bars) do with D.Bars[I] do Lines.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',Time)+';'+
      RealText(Open)+';'+RealText(High)+';'+RealText(Low)+';'+RealText(Close)+';'+RealText(Volume));
    AtomicText(Root+'demo.csv',Lines.Text);
    C := DefaultAutoConfig; C.SourceFile := Root+'demo.csv'; C.Directory := Root+'resumed';
    C.Fourier := FT; C.WindowSize := 4; C.Horizon := 4; C.Stride := 4; C.Population := 2; C.Workers := 2;
    C.Generations := 1; C.MinGenerations := 1; C.MinTradesPerFold := 10000; C.StopWhenEligible := False;
    T := TAutoTrainer.Create(C);
    try T.Start; T.WaitFor; Snap := T.Snapshot; Check(Snap.ErrorText='','first search generation '+Snap.ErrorText); finally T.Free; end;
    Check(not FileExists(C.Directory+PathDelim+'holdout-trades.csv'),'test remains sealed');
    Reader := TStrategyCacheReader.Create(C.Directory+PathDelim+'cache'+PathDelim+'quality.rfc');
    try while Reader.Read(S,X) do Check(S.Origin+C.Horizon<800*2 div 5,'cached quality target boundary'); finally Reader.Free; end;
    C.Generations := 2; T := TAutoTrainer.Create(C);
    try T.Start; T.WaitFor; Snap := T.Snapshot; Check(Snap.ErrorText='','resumed search '+Snap.ErrorText); PathA := Snap.ChampionPath; finally T.Free; end;
    C.Directory := Root+'continuous'; T := TAutoTrainer.Create(C);
    try T.Start; T.WaitFor; Snap := T.Snapshot; Check(Snap.ErrorText='','continuous search '+Snap.ErrorText); PathB := Snap.ChampionPath; finally T.Free; end;
    A := TStrategyCandidate.Load(PathA); B := TStrategyCandidate.Load(PathB);
    Check(A.ID=B.ID,'resume deterministic champion'); Check(A.Metrics.Fitness=B.Metrics.Fitness,'resume deterministic validation');
    Check(A.QualityPasses=B.QualityPasses,'resume passes');
    Check(A.Quality.FullTrainingPasses=A.QualityPasses,'candidate lineage is authoritative for quality export');
    for I := 0 to High(A.Policy.Weights) do Check(A.Policy.Weights[I]=B.Policy.Weights[I],'resume policy weights');
    State := TMemIniFile.Create(C.Directory+PathDelim+'state.ini');
    try Check(not State.ReadBool('State','FinalTestOpened',True),'holdout not used in evolution'); finally State.Free; end;
    Check(A.KnownThrough=D.Bars[High(D.Bars)-1].Time,'checkpoint provenance excludes forming candle');
    C.SeedChampion:=PathA; C.Directory:=Root+'rejected-overlap'; C.Generations:=1;
    T:=TAutoTrainer.Create(C);
    try T.Start; T.WaitFor; Snap:=T.Snapshot;
      Check(Pos('Nové učení TP/SL',Snap.ErrorText)>0,'warm start rejects already known policy interval');
    finally T.Free; end;
    Lines.Clear; Lines.Add('DATE;OPEN;HIGH;LOW;CLOSE;VOLUME');
    for I:=0 to High(D.Bars) do with D.Bars[I] do Lines.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',Time+100)+';'+
      RealText(Open)+';'+RealText(High)+';'+RealText(Low)+';'+RealText(Close)+';'+RealText(Volume));
    ForceDirectories(Root+'future'); AtomicText(Root+'future'+PathDelim+'demo.csv',Lines.Text);
    C.SourceFile:=Root+'future'+PathDelim+'demo.csv'; C.Directory:=Root+'warm-future';
    T:=TAutoTrainer.Create(C);
    try T.Start; T.WaitFor; Snap:=T.Snapshot;
      Check(Snap.ErrorText='','warm start on future data '+Snap.ErrorText);
      FreeAndNil(B); B:=TStrategyCandidate.Load(Snap.ChampionPath);
      Check(B.QualityPasses>A.QualityPasses,'warm quality keeps full learning passes');
      Check(B.PolicyPasses>A.PolicyPasses,'warm policy keeps full learning passes');
      Check(B.KnownThrough>A.KnownThrough,'future provenance advances');
      Check(not FileExists(C.Directory+PathDelim+'holdout-trades.csv'),'warm holdout remains sealed');
    finally T.Free; end;
  finally D.Free; Lines.Free; A.Free; B.Free; end;
end;

procedure ExportTests;
var Data: TMarketData; Net: TNeuralNet; Policy: TTradingPolicy; C: TPolicyConfig;
  G: TGenome; Fit: TFourierFit; X: TVector; P: TPolicyInput; A: TActionValues;
  Rows,Features,PolicyRows,Bars: TStringList; CaseNo,I,J,Action,Origin: Integer;
  Y,Q,Score: Double; Base,Line: string;
begin
  Data:=TMarketData.Create; Rows:=TStringList.Create; Features:=TStringList.Create;
  PolicyRows:=TStringList.Create; Bars:=TStringList.Create;
  try
    Data.MakeDemo(500,2015); FillChar(G,SizeOf(G),0); G.Kind:=nkRNN; G.HiddenSize:=4;
    G.WindowSize:=4; G.InputMode:=imFourierQuality; G.Fourier:=DefaultFourierConfig;
    G.Fourier.HistoryBars:=32; G.Fourier.Harmonics:=3; G.Rate:=0.003; G.Momentum:=0.9; G.Seed:=781;
    for I:=0 to High(Data.Bars) do with Data.Bars[I] do begin
      Bars.Add(RealText(Open)+';'+RealText(High)+';'+RealText(Low)+';'+RealText(Close)+';'+RealText(Volume)+';'+
        RealText(Frac(Time)*1440)+';'+IntToStr(DayOfWeek(Time)-1));
    end;
    AtomicText(Root+'feature-bars.csv',Bars.Text);
    for CaseNo:=0 to 3 do begin
      Net:=TNeuralNet.Create(G); Net.Horizon:=6; Net.TrainingSource:='C:\\data\\EURUSD_H1_202501010000.csv / quality first 40%';
      C:=DefaultPolicyConfig; C.Hidden:=4*(1 shl CaseNo); C.MinimumQuality:=0.3;
      C.Margin:=0.05; C.DistanceScale:=1+CaseNo*0.5; if CaseNo=1 then C.ActionMask:=511;
      if CaseNo=2 then C.ActionMask:=PolicyActionMask-511;
      Policy:=TTradingPolicy.Create(C,CaseNo+457);
      if CaseNo>=2 then begin
        Policy.Calibration.Enabled:=True; Policy.Calibration.Ready:=CaseNo=2;
        Policy.Calibration.MinimumCount:=24; Policy.Calibration.Count:=30;
        Policy.Calibration.Offset:=0.12; Policy.Calibration.Slope:=0.5;
        Policy.Calibration.Penalty:=0.05; Policy.Calibration.Low:=-0.2; Policy.Calibration.High:=0.3;
      end;
      try
        Rows.Clear; Features.Clear; PolicyRows.Clear;
        Base:=Root+'portable-'+IntToStr(9000+CaseNo);
        ExportMT5(Net,Base+'.mqh',pmPrice,20,True,Policy);
        if CaseNo=0 then ExportMT5(Net,Root+'NeuralStrategyFixture.mq5',pmPrice,20,False,Policy);
        for I:=0 to 15 do begin
          Origin:=45+I*6; Net.Sample(Data,Origin,X,Y); Y:=Net.Predict(X);
          Line:=RealText(Y); for J:=0 to High(X) do Line:=Line+';'+RealText(X[J]); Rows.Add(Line);
          Features.Add(IntToStr(Origin)+';'+RealText(Net.OutputReturn(Data,Origin,Y)));
          Fit:=Data.FourierAt(Origin,Net.Horizon,G.Fourier); Q:=(I mod 4)*0.3;
          P:=PolicyInput(Data,Origin,Net.Horizon,Fit,Q); A:=Policy.Predict(P); Action:=Policy.Choose(P,Score);
          Line:=IntToStr(Origin)+';'+RealText(Q)+';'+IntToStr(Action)+';'+RealText(Score);
          for J:=0 to High(P) do Line:=Line+';'+RealText(P[J]);
          for J:=0 to High(A) do Line:=Line+';'+RealText(A[J]); PolicyRows.Add(Line);
        end;
        AtomicText(Base+'.csv',Rows.Text); AtomicText(Base+'.decoded.csv',Features.Text);
        AtomicText(Base+'.policy.csv',PolicyRows.Text);
      finally Policy.Free; Net.Free; end;
    end;
  finally Bars.Free; PolicyRows.Free; Features.Free; Rows.Free; Data.Free; end;
end;

procedure LedgerTests;
var Rejected: Boolean;
begin
  ReserveFinalTest(Root+'ledger-a','EURAUD_H1_first',45000,45100,1);
  Rejected:=False;
  try ReserveFinalTest(Root+'ledger-b','EURAUD_H1_extended',45050,45200,2);
  except on E:Exception do Rejected:=Pos('již bylo otevřeno',E.Message)>0; end;
  Check(Rejected,'different run and file cannot reuse overlapping test period');
  ReserveFinalTest(Root+'ledger-c','EURAUD_H1_future',45101,45200,1);
  ReserveFinalTest(Root+'ledger-d','EURUSD_H1_first',45000,45100,1);
  Rejected:=False;
  try ReserveFinalTest(Root+'ledger-e','EURAUD_H1_first',45000,45100,3);
  except on E:Exception do Rejected:=Pos('již bylo otevřeno',E.Message)>0; end;
  Check(Rejected,'ledger keeps earlier intervals after new future data');
end;

procedure StopPollingTests;
var C: TAutoConfig; T: TAutoTrainer;
begin
  C:=DefaultAutoConfig; C.SourceFile:=Root+'demo.csv'; C.Directory:=Root+'stop-polling';
  C.Fourier.HistoryBars:=32; C.Fourier.Harmonics:=2;
  T:=TAutoTrainer.Create(C);
  try
    Check(T.ContinueWork,'fresh trainer can continue');
    AtomicText(C.Directory+PathDelim+'stop.request','stop'); Sleep(300);
    Check(not T.ContinueWork,'throttled file stop reaches workers');
    Check(not T.ContinueWork,'stop remains latched between disk polls');
  finally T.RequestStop; T.Start; T.WaitFor; T.Free; end;
end;

begin
  try
    SetMultiByteConversionCodePage(CP_UTF8);
    SetMultiByteRTLFileSystemCodePage(CP_UTF8);
    Root := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)))+'strategy-test-'+FormatDateTime('yyyymmdd-hhnnss-zzz',Now)+PathDelim;
    ForceDirectories(Root); PolicyTests; BarrierTests; CacheTests; ExportTests; LedgerTests; StopPollingTests;
    WriteLn('Fixtures: ',Root);
    WriteLn('PASS ',Checks,' strategy checks / gradients, causal features, barriers, partitions, genetics, resume');
  except on E: Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
end.
