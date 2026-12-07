program walkforward_tests;
{$mode objfpc}{$H+}{$codepage utf8}
uses {$ifdef unix}cthreads,{$endif} Classes, SysUtils, Math, IniFiles, rf_types, rf_data,
  rf_network, rf_strategy, rf_strategy_cache, rf_calibration, rf_autopilot, rf_walkforward;
var Root: string; Checks: Integer;
procedure Check(Value: Boolean; const MessageText: string);
begin Inc(Checks); if not Value then raise Exception.Create('FAIL: '+MessageText); end;
procedure CalibrationTests;
var Pairs: TCalibrationPairs; C: TReturnCalibration; P,L,Child: TTradingPolicy;
  Config: TPolicyConfig; X: TPolicyInput; Y: TActionValues; G,Dummy: TVector;
  R: TRandomStream; I,A,B: Integer; Before,V1,V2,Raw,Loaded: Double; F: TMemIniFile; Failed: Boolean;
begin
  SetLength(Pairs,80);
  for I:=0 to High(Pairs) do begin Pairs[I].Raw:=I/40; Pairs[I].Actual:=0.1+Pairs[I].Raw*0.4; Pairs[I].Time:=I+1; end;
  C:=FitReturnCalibration(Pairs,24,1.28);
  Check(C.Ready and C.Enabled,'enough calibration blocks'); Check(C.RMSEAfter<C.RMSEBefore*0.2,'calibration corrects overconfidence');
  Check(CalibratedReturn(C,100)=CalibratedReturn(C,C.High),'no optimistic extrapolation');
  SetLength(Pairs,5); Check(not FitReturnCalibration(Pairs,24,1.28).Ready,'too little calibration disables trading');
  Config:=DefaultPolicyConfig; Config.Hidden:=4; Config.MeanSquaredLoss:=True;
  P:=TTradingPolicy.Create(Config,17); L:=nil; Child:=nil; R:=TRandomStream.Create(91);
  try
    FillChar(X,SizeOf(X),0); X[0]:=0.8; X[1]:=1; X[3]:=0.4;
    for I:=0 to High(Y) do Y[I]:=2.8*Cos(I);
    P.Gradient(X,Y,G);
    for I:=0 to High(P.Weights) do begin
      Before:=P.Weights[I]; P.Weights[I]:=Before+1e-5; V1:=P.Gradient(X,Y,Dummy);
      P.Weights[I]:=Before-1e-5; V2:=P.Gradient(X,Y,Dummy); P.Weights[I]:=Before;
      Check(Abs((V1-V2)/2e-5-G[I])<1e-7,'mean-return numerical gradient');
    end;
    P.Calibration:=C; A:=P.Choose(X,Raw); P.Save(Root+'calibrated.ini'); L:=TTradingPolicy.Load(Root+'calibrated.ini');
    B:=L.Choose(X,Loaded); Check((A=B) and (Raw=Loaded),'calibrated action survives checkpoint');
    Check(L.Config.MeanSquaredLoss,'mean-return loss survives checkpoint');
    Child:=P.Offspring(R,0.2,nil); Check(Child.Calibration.Enabled and not Child.Calibration.Ready,'mutation invalidates calibration');
    P.Train(X,Y); Check(P.Choose(X,Raw)=-1,'training invalidates stale calibration');
    F:=TMemIniFile.Create(Root+'calibrated.ini');
    try F.WriteInteger('Calibration','Count',1); F.UpdateFile; finally F.Free; end;
    Failed:=False; FreeAndNil(L);
    try L:=TTradingPolicy.Load(Root+'calibrated.ini'); except on E:Exception do Failed:=True; end;
    Check(Failed,'corrupted ready calibration rejected');
  finally R.Free; Child.Free; L.Free; P.Free; end;
end;
procedure WriteData(D: TMarketData; const FileName: string);
var Rows: TStringList; I: Integer;
begin
  Rows:=TStringList.Create;
  try Rows.Add('DATE;OPEN;HIGH;LOW;CLOSE;VOLUME');
    for I:=0 to High(D.Bars) do with D.Bars[I] do Rows.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',Time)+';'+
      RealText(Open)+';'+RealText(High)+';'+RealText(Low)+';'+RealText(Close)+';'+RealText(Volume));
    AtomicText(FileName,Rows.Text);
  finally Rows.Free; end;
end;
function RunConfig(const C: TWalkConfig): string;
var Run: TWalkForwardTrainer; S: TAutoSnapshot;
begin
  Run:=TWalkForwardTrainer.Create(C);
  try Run.Start; Run.WaitFor; S:=Run.Snapshot; Check(S.ErrorText='','walk-forward execution '+S.ErrorText); Result:=S.ChampionPath; finally Run.Free; end;
end;
procedure TemporalTests;
var C: TWalkConfig; D: TMarketData; A,B: TStrategyCandidate; P1,P2: string;
  I,Limit: Integer; Reader: TStrategyCacheReader; Sample: TStrategySample; X: TVector;
  M: TStrategyMetrics; Rows: TStringList; Stamp: string;
begin
  D:=TMarketData.Create; A:=nil; B:=nil; Rows:=TStringList.Create;
  try
    D.MakeDemo(6000,2015); C:=DefaultWalkConfig;
    C.Base.SourceFile:=Root+'original.csv'; C.Base.Directory:=Root+'first'; WriteData(D,C.Base.SourceFile);
    C.FirstTest:=EncodeDate(2015,6,1); C.UntilTest:=EncodeDate(2015,7,1);
    C.QualityMonths:=1; C.PolicyMonths:=1; C.CalibrationMonths:=1; C.SelectionMonths:=1; C.StepMonths:=1;
    C.Base.WindowSize:=4; C.Base.Horizon:=4; C.Base.Fourier.HistoryBars:=32; C.Base.Fourier.Harmonics:=2;
    C.Base.Population:=2; C.Base.Workers:=2; C.Base.Generations:=1; C.Base.Epochs:=1;
    P1:=RunConfig(C); A:=TStrategyCandidate.Load(P1);
    Check(RunConfig(C)=P1,'completed fold resumes without choosing a new model');
    Check(A.KnownThrough<C.FirstTest,'selected model frozen before test');
    Check(A.Policy.Calibration.LastTime<EncodeDate(2015,5,1),'calibration precedes selection');
    Reader:=TStrategyCacheReader.Create(C.Base.Directory+PathDelim+'windows.rfc');
    try Reader.SeekOrigin(321); Check(Reader.Read(Sample,X) and (Sample.Origin=321),'cache range seeks exact origin'); finally Reader.Free; end;
    Limit:=OriginAt(D,C.UntilTest);
    M:=EvaluateStrategy(A,C.Base.Directory+PathDelim+'windows.rfc',C.Base,nil,Rows,4,OriginAt(D,C.FirstTest),Limit);
    Check(M.Samples=Limit-OriginAt(D,C.FirstTest)-C.Base.Horizon,'every test sample has a complete purged horizon');
    for I:=1 to Rows.Count-1 do begin Stamp:=Copy(Rows[I],1,19); Check(ParseStamp(Stamp)>=C.FirstTest,'no earlier signals in test'); end;
    for I:=0 to High(D.Bars) do if D.Bars[I].Time>=C.FirstTest then begin
      D.Bars[I].Open:=D.Bars[I].Open*0.7; D.Bars[I].High:=D.Bars[I].High*0.7;
      D.Bars[I].Low:=D.Bars[I].Low*0.7; D.Bars[I].Close:=D.Bars[I].Close*0.7;
    end;
    C.Base.SourceFile:=Root+'future-changed.csv'; C.Base.Directory:=Root+'second'; WriteData(D,C.Base.SourceFile);
    P2:=RunConfig(C); B:=TStrategyCandidate.Load(P2);
    Check(A.ID=B.ID,'future prices cannot select a different model');
    for I:=0 to High(A.Quality.Weights) do Check(A.Quality.Weights[I]=B.Quality.Weights[I],'future prices cannot change quality weights');
    for I:=0 to High(A.Policy.Weights) do Check(A.Policy.Weights[I]=B.Policy.Weights[I],'future prices cannot change policy weights');
    Check(A.Policy.Calibration.Offset=B.Policy.Calibration.Offset,'future cannot change calibration offset');
    Check(A.Policy.Calibration.Slope=B.Policy.Calibration.Slope,'future cannot change calibration slope');
    Check(A.Metrics.Fitness=B.Metrics.Fitness,'future cannot change selection fitness');
  finally Rows.Free; B.Free; A.Free; D.Free; end;
end;
begin
  try
    SetMultiByteConversionCodePage(CP_UTF8); SetMultiByteRTLFileSystemCodePage(CP_UTF8);
    Root:=IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)))+'walk-test-'+FormatDateTime('yyyymmdd-hhnnss-zzz',Now)+PathDelim;
    ForceDirectories(Root); CalibrationTests; TemporalTests;
    WriteLn('PASS ',Checks,' walk-forward checks; calibration, mean gradients, chronology and future-mutation isolation');
  except on E:Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
end.
