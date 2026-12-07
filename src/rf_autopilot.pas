unit rf_autopilot;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, IniFiles, SyncObjs, rf_types, rf_data, rf_network,
  rf_fourier, rf_strategy, rf_strategy_cache;

type
  TAutoConfig = record
    SourceFile, Directory, SeedChampion: string;
    WindowSize, Horizon, Stride, Population, Workers, Generations, Epochs: Integer;
    MinGenerations, MinTradesPerFold: Integer;
    Seed: LongWord;
    Mutation, MaximumDrawdown: Double;
    StopWhenEligible, EvaluateFinalTest: Boolean;
    Fourier: TFourierConfig;
    Policy: TPolicyConfig;
  end;
  TStrategyMetrics = record
    NetPercent, StressPercent, Drawdown, StressDrawdown, Fitness, QualityMSE: Double;
    FoldNet, FoldStress: array[0..2] of Double;
    FoldTrades: array[0..2] of Integer;
    Trades, Wins, Ambiguous, Samples: Integer;
    Eligible: Boolean;
  end;
  TStrategyCandidate = class
  public
    Quality: TNeuralNet;
    Policy: TTradingPolicy;
    Metrics: TStrategyMetrics;
    ID, Parent, Generation: Integer;
    QualityPasses, PolicyPasses: Integer;
    TrainingWindows: Int64;
    KnownThrough: TDateTime;
    SourceName: string;
    destructor Destroy; override;
    function Clone: TStrategyCandidate;
    procedure Save(const Directory: string);
    class function Load(const Directory: string): TStrategyCandidate;
  end;
  TAutoSnapshot = record
    Running, Paused, Finished: Boolean;
    Generation, Generations, Completed, Population: Integer;
    Done, Total: Int64;
    MessageText, ErrorText, ChampionPath: string;
    Champion: TStrategyMetrics;
  end;
  TAutoTrainer = class;
  TAutoWorker = class(TThread)
  private
    Owner: TAutoTrainer;
    Candidate: TStrategyCandidate;
  protected
    procedure Execute; override;
  public
    ErrorText: string;
    constructor Create(AOwner: TAutoTrainer; ACandidate: TStrategyCandidate);
  end;
  TAutoTrainer = class(TThread)
  private
    FConfig: TAutoConfig;
    FLock: TCriticalSection;
    FStop, FPaused: Boolean;
    FNextStopCheck: QWord;
    FSnapshot: TAutoSnapshot;
    FCandidates: array of TStrategyCandidate;
    FChampion: TStrategyCandidate;
    FGeneration, FNextID: Integer;
    FProtocolHash: LongWord;
    FSourceEnd: TDateTime;
    FTestStart: TDateTime;
    FSourceName: string;
    FRunLock: TFileStream;
    procedure Progress(const Text: string; Done,Total: Int64);
    procedure TrainCandidate(C: TStrategyCandidate);
    procedure Initialize;
    procedure Breed;
    procedure SaveGeneration;
    procedure FinalTest;
    procedure Log(const Text: string);
  protected
    procedure Execute; override;
  public
    constructor Create(const Config: TAutoConfig);
    destructor Destroy; override;
    function ContinueWork: Boolean;
    procedure RequestStop;
    procedure TogglePause;
    function Snapshot: TAutoSnapshot;
  end;

function DefaultAutoConfig: TAutoConfig;
procedure ValidateAutoConfig(const C: TAutoConfig);
procedure SaveAutoConfig(const FileName: string; const C: TAutoConfig);
function LoadAutoConfig(const FileName: string): TAutoConfig;
procedure ReserveFinalTest(const Directory, SourceName: string; FirstTime,LastTime: TDateTime; SourceHash: LongWord);
function EvaluateStrategy(C: TStrategyCandidate; const CacheFile: string;
  const Config: TAutoConfig; ContinueWork: TContinueCalculation = nil;
  Rows: TStrings = nil; FixedAction: Integer = -1;
  FirstOrigin: Integer = 0; EndOrigin: Integer = MaxInt): TStrategyMetrics;

implementation

function DefaultAutoConfig: TAutoConfig;
begin
  Result.SourceFile := ''; Result.Directory := ''; Result.SeedChampion := '';
  Result.WindowSize := 24; Result.Horizon := 12; Result.Stride := 1;
  Result.Population := 12; Result.Workers := 4; Result.Generations := 24; Result.Epochs := 1;
  Result.MinGenerations := 4; Result.MinTradesPerFold := 10;
  Result.Seed := 2015; Result.Mutation := 0.12; Result.MaximumDrawdown := 15;
  Result.StopWhenEligible := True;
  Result.EvaluateFinalTest := False;
  Result.Fourier := DefaultFourierConfig;
  Result.Fourier.HistoryBars := 256; Result.Fourier.Harmonics := 8;
  Result.Fourier.HalfLife := 96; Result.Policy := DefaultPolicyConfig;
end;

procedure ValidateAutoConfig(const C: TAutoConfig);
begin
  ValidateFourier(C.Fourier); ValidatePolicy(C.Policy);
  if not FileExists(C.SourceFile) or (C.Directory='') or
    (C.WindowSize<4) or (C.WindowSize>128) or (C.Horizon<1) or (C.Horizon>256) or
    (C.Stride<1) or (C.Stride>1024) or (C.Population<2) or (C.Population>32) or
    (C.Workers<1) or (C.Workers>16) or (C.Generations<1) or (C.Generations>10000) or
    (C.Epochs<1) or (C.Epochs>50) or (C.MinGenerations<1) or
    (C.MinTradesPerFold<1) or not Finite(C.Mutation) or (C.Mutation<0) or (C.Mutation>1) or
    not Finite(C.MaximumDrawdown) or (C.MaximumDrawdown<=0) or (C.MaximumDrawdown>50) then
    raise Exception.Create('Neplatné nastavení autonomního tréninku');
end;

procedure SaveAutoConfig(const FileName: string; const C: TAutoConfig);
var F: TMemIniFile; S: TStringList;
begin
  F := TMemIniFile.Create(''); S := TStringList.Create;
  try
    F.WriteString('Run','Source',UTF8Encode(UnicodeString(C.SourceFile)));
    F.WriteString('Run','Directory',UTF8Encode(UnicodeString(C.Directory)));
    F.WriteString('Run','SeedChampion',UTF8Encode(UnicodeString(C.SeedChampion)));
    F.WriteInteger('Run','Window',C.WindowSize); F.WriteInteger('Run','Horizon',C.Horizon);
    F.WriteInteger('Run','Stride',C.Stride); F.WriteInteger('Run','Population',C.Population);
    F.WriteInteger('Run','Workers',C.Workers); F.WriteInteger('Run','Generations',C.Generations);
    F.WriteInteger('Run','Epochs',C.Epochs); F.WriteInteger('Run','MinGenerations',C.MinGenerations);
    F.WriteInteger('Run','MinTradesPerFold',C.MinTradesPerFold); F.WriteInteger('Run','Seed',C.Seed);
    F.WriteString('Run','Mutation',RealText(C.Mutation)); F.WriteString('Run','MaximumDrawdown',RealText(C.MaximumDrawdown));
    F.WriteBool('Run','StopWhenEligible',C.StopWhenEligible); WriteFourier(F,C.Fourier);
    F.WriteBool('Run','EvaluateFinalTest',C.EvaluateFinalTest);
    F.WriteString('Risk','RiskFraction',RealText(C.Policy.RiskFraction));
    F.WriteString('Risk','MaxExposure',RealText(C.Policy.MaxExposure));
    F.WriteString('Risk','CostBps',RealText(C.Policy.CostBps));
    F.WriteString('Risk','StressCostBps',RealText(C.Policy.StressCostBps));
    F.WriteString('Risk','DistanceScale',RealText(C.Policy.DistanceScale));
    F.GetStrings(S); AtomicText(FileName,S.Text);
  finally S.Free; F.Free; end;
end;

function LoadAutoConfig(const FileName: string): TAutoConfig;
var F: TMemIniFile;
begin
  if not FileExists(FileName) then raise Exception.Create('Run configuration not found');
  Result := DefaultAutoConfig; F := TMemIniFile.Create(FileName);
  try
    Result.SourceFile := UTF8Decode(F.ReadString('Run','Source',''));
    Result.Directory := UTF8Decode(F.ReadString('Run','Directory',''));
    Result.SeedChampion := UTF8Decode(F.ReadString('Run','SeedChampion',''));
    Result.WindowSize := F.ReadInteger('Run','Window',24); Result.Horizon := F.ReadInteger('Run','Horizon',12);
    Result.Stride := F.ReadInteger('Run','Stride',1); Result.Population := F.ReadInteger('Run','Population',12);
    Result.Workers := F.ReadInteger('Run','Workers',4); Result.Generations := F.ReadInteger('Run','Generations',24);
    Result.Epochs := F.ReadInteger('Run','Epochs',1); Result.MinGenerations := F.ReadInteger('Run','MinGenerations',4);
    Result.MinTradesPerFold := F.ReadInteger('Run','MinTradesPerFold',10); Result.Seed := F.ReadInteger('Run','Seed',2015);
    Result.Mutation := ReadReal(F.ReadString('Run','Mutation','0.12'));
    Result.MaximumDrawdown := ReadReal(F.ReadString('Run','MaximumDrawdown','15'));
    Result.StopWhenEligible := F.ReadBool('Run','StopWhenEligible',True); Result.Fourier := ReadFourier(F);
    Result.EvaluateFinalTest := F.ReadBool('Run','EvaluateFinalTest',False);
    Result.Policy.RiskFraction := ReadReal(F.ReadString('Risk','RiskFraction','0.005'));
    Result.Policy.MaxExposure := ReadReal(F.ReadString('Risk','MaxExposure','1'));
    Result.Policy.CostBps := ReadReal(F.ReadString('Risk','CostBps','5'));
    Result.Policy.StressCostBps := ReadReal(F.ReadString('Risk','StressCostBps','10'));
    Result.Policy.DistanceScale := ReadReal(F.ReadString('Risk','DistanceScale','1'));
    ValidateAutoConfig(Result);
  finally F.Free; end;
end;

procedure WriteMetrics(F: TCustomIniFile; const Section: string; const M: TStrategyMetrics);
var I: Integer;
begin
  F.WriteString(Section,'NetPercent',RealText(M.NetPercent)); F.WriteString(Section,'StressPercent',RealText(M.StressPercent));
  F.WriteString(Section,'Drawdown',RealText(M.Drawdown)); F.WriteString(Section,'StressDrawdown',RealText(M.StressDrawdown));
  F.WriteString(Section,'Fitness',RealText(M.Fitness)); F.WriteString(Section,'QualityMSE',RealText(M.QualityMSE));
  F.WriteInteger(Section,'Trades',M.Trades); F.WriteInteger(Section,'Wins',M.Wins);
  F.WriteInteger(Section,'Ambiguous',M.Ambiguous); F.WriteInteger(Section,'Samples',M.Samples);
  F.WriteBool(Section,'Eligible',M.Eligible);
  for I := 0 to 2 do begin
    F.WriteString(Section,'Fold'+IntToStr(I)+'Net',RealText(M.FoldNet[I]));
    F.WriteString(Section,'Fold'+IntToStr(I)+'Stress',RealText(M.FoldStress[I]));
    F.WriteInteger(Section,'Fold'+IntToStr(I)+'Trades',M.FoldTrades[I]);
  end;
end;

function ReadMetrics(F: TCustomIniFile; const Section: string): TStrategyMetrics;
var I: Integer;
begin
  FillChar(Result,SizeOf(Result),0);
  Result.NetPercent := ReadReal(F.ReadString(Section,'NetPercent','0'));
  Result.StressPercent := ReadReal(F.ReadString(Section,'StressPercent','0'));
  Result.Drawdown := ReadReal(F.ReadString(Section,'Drawdown','0'));
  Result.StressDrawdown := ReadReal(F.ReadString(Section,'StressDrawdown','0'));
  Result.Fitness := ReadReal(F.ReadString(Section,'Fitness','-1000000'));
  Result.QualityMSE := ReadReal(F.ReadString(Section,'QualityMSE','0'));
  Result.Trades := F.ReadInteger(Section,'Trades',0); Result.Wins := F.ReadInteger(Section,'Wins',0);
  Result.Samples := F.ReadInteger(Section,'Samples',0); Result.Ambiguous := F.ReadInteger(Section,'Ambiguous',0);
  Result.Eligible := F.ReadBool(Section,'Eligible',False);
  for I := 0 to 2 do begin
    Result.FoldNet[I] := ReadReal(F.ReadString(Section,'Fold'+IntToStr(I)+'Net','0'));
    Result.FoldStress[I] := ReadReal(F.ReadString(Section,'Fold'+IntToStr(I)+'Stress','0'));
    Result.FoldTrades[I] := F.ReadInteger(Section,'Fold'+IntToStr(I)+'Trades',0);
  end;
end;

destructor TStrategyCandidate.Destroy;
begin Quality.Free; Policy.Free; inherited Destroy; end;

function TStrategyCandidate.Clone: TStrategyCandidate;
begin
  Result := TStrategyCandidate.Create;
  Result.Quality := Quality.Clone; Result.Policy := Policy.Clone; Result.Metrics := Metrics;
  Result.ID := ID; Result.Parent := Parent; Result.Generation := Generation;
  Result.QualityPasses := QualityPasses; Result.PolicyPasses := PolicyPasses; Result.TrainingWindows := TrainingWindows;
  Result.KnownThrough := KnownThrough; Result.SourceName := SourceName;
end;

procedure TStrategyCandidate.Save(const Directory: string);
var F: TMemIniFile; S: TStringList; P: string;
begin
  P := IncludeTrailingPathDelimiter(Directory); ForceDirectories(P);
  Quality.Save(P+'quality.rnn'); Policy.Save(P+'policy.ini');
  F := TMemIniFile.Create(''); S := TStringList.Create;
  try
    F.WriteInteger('Candidate','ID',ID); F.WriteInteger('Candidate','Parent',Parent);
    F.WriteInteger('Candidate','Generation',Generation); F.WriteInteger('Candidate','QualityPasses',QualityPasses);
    F.WriteInteger('Candidate','PolicyPasses',PolicyPasses); F.WriteString('Candidate','TrainingWindows',IntToStr(TrainingWindows));
    F.WriteString('Candidate','KnownThrough',RealText(KnownThrough));
    F.WriteString('Candidate','SourceName',SourceName);
    WriteMetrics(F,'Validation',Metrics); F.GetStrings(S); AtomicText(P+'candidate.ini',S.Text);
  finally S.Free; F.Free; end;
end;

class function TStrategyCandidate.Load(const Directory: string): TStrategyCandidate;
var F: TMemIniFile; P: string;
begin
  Result := TStrategyCandidate.Create; P := IncludeTrailingPathDelimiter(Directory);
  F := TMemIniFile.Create(P+'candidate.ini');
  try
    Result.ID := F.ReadInteger('Candidate','ID',0); if Result.ID<=0 then raise Exception.Create('Incomplete candidate');
    Result.Quality := TNeuralNet.Load(P+'quality.rnn'); Result.Policy := TTradingPolicy.Load(P+'policy.ini');
    Result.Parent := F.ReadInteger('Candidate','Parent',0); Result.Generation := F.ReadInteger('Candidate','Generation',0);
    Result.QualityPasses := F.ReadInteger('Candidate','QualityPasses',0); Result.PolicyPasses := F.ReadInteger('Candidate','PolicyPasses',0);
    Result.Quality.FullTrainingPasses := Result.QualityPasses;
    Result.TrainingWindows := StrToInt64(F.ReadString('Candidate','TrainingWindows','0'));
    Result.KnownThrough := ReadReal(F.ReadString('Candidate','KnownThrough','0'));
    Result.SourceName := F.ReadString('Candidate','SourceName','');
    Result.Metrics := ReadMetrics(F,'Validation');
  except Result.Free; F.Free; raise; end;
  F.Free;
end;

function EvaluateStrategy(C: TStrategyCandidate; const CacheFile: string;
  const Config: TAutoConfig; ContinueWork: TContinueCalculation; Rows: TStrings; FixedAction: Integer;
  FirstOrigin, EndOrigin: Integer): TStrategyMetrics;
var Reader: TStrategyCacheReader; S: TStrategySample; X: TVector;
  LastExit: array[0..2] of Integer; Eq,Stress,Peak,StressPeak: array[0..2] of Double;
  I,Fold,Action,Folds: Integer; Q,R,SR,Exposure,ExpectedR,Score,MeanNet,WorstNet,Spread: Double;
  TotalEquity,TotalStress,TotalPeak,TotalStressPeak: Double;
  A: TTradeAction;
begin
  FillChar(Result,SizeOf(Result),0); Result.Eligible := True;
  TotalEquity := 1; TotalStress := 1; TotalPeak := 1; TotalStressPeak := 1;
  for I := 0 to 2 do begin LastExit[I] := -1; Eq[I] := 1; Stress[I] := 1; Peak[I] := 1; StressPeak[I] := 1; end;
  Reader := TStrategyCacheReader.Create(CacheFile);
  try
    if (Reader.Header.Width<>C.Quality.Genome.WindowSize*FourierFeatureCount) or
      (Reader.Header.Horizon<>C.Quality.Horizon) or
      (Reader.Header.SettingsHash<>CacheSettingsHash(C.Quality.Genome.WindowSize,C.Quality.Horizon,
        Config.Stride,C.Quality.Genome.Fourier,C.Policy.Config.CostBps,C.Policy.Config.DistanceScale)) then
      raise Exception.Create('Strategy/cache contract mismatch');
    if Reader.Header.Stage=Ord(csValidation) then Folds := 3 else Folds := 1;
    if Assigned(Rows) then begin
      Rows.Clear; Rows.Add('signal_time;entry_time;exit_time;side;tp_atr;sl_atr;expected_net_R;quality;actual_quality;entry;exit;exit_kind;ambiguous;exposure;net_return;equity;stress_equity');
    end;
    Reader.SeekOrigin(FirstOrigin);
    while Reader.Read(S,X) do begin
      if S.Origin+Reader.Header.Horizon>=EndOrigin then Break;
      if Assigned(ContinueWork) and not ContinueWork() then raise EAbort.Create('Vyhodnocení přerušeno');
      Q := QualityScore(C.Quality.Predict(X)); S.Inputs[0] := Q;
      Result.QualityMSE := Result.QualityMSE+Sqr(Q-S.Quality); Inc(Result.Samples);
      Fold := S.Fold; if Folds=1 then Fold := 0;
      if S.Origin<LastExit[Fold] then Continue;
      Action := C.Policy.Choose(S.Inputs,ExpectedR); if FixedAction>=0 then Action := FixedAction;
      if (Action<0) or (S.Side=0) then Continue;
      Exposure := RiskExposure(C.Policy.Config,S.StopFractions[Action]); R := S.Returns[Action]*Exposure;
      SR := (S.Returns[Action]-(C.Policy.Config.StressCostBps-C.Policy.Config.CostBps)/10000)*Exposure;
      if R<=-1 then begin Eq[Fold] := 0; TotalEquity := 0; end
      else begin Eq[Fold] := Eq[Fold]*(1+R); TotalEquity := TotalEquity*(1+R); end;
      if SR<=-1 then begin Stress[Fold] := 0; TotalStress := 0; end
      else begin Stress[Fold] := Stress[Fold]*(1+SR); TotalStress := TotalStress*(1+SR); end;
      TotalPeak := Max(TotalPeak,TotalEquity); TotalStressPeak := Max(TotalStressPeak,TotalStress);
      Peak[Fold] := Max(Peak[Fold],Eq[Fold]); StressPeak[Fold] := Max(StressPeak[Fold],Stress[Fold]);
      Result.Drawdown := Max(Result.Drawdown,100*(1-TotalEquity/TotalPeak));
      Result.StressDrawdown := Max(Result.StressDrawdown,100*(1-TotalStress/TotalStressPeak));
      LastExit[Fold] := S.ExitIndex[Action]; Inc(Result.Trades); Inc(Result.FoldTrades[Fold]);
      if R>0 then Inc(Result.Wins); Inc(Result.Ambiguous,S.Ambiguous[Action]);
      if Assigned(Rows) then begin
        A := TradeAction(Action,C.Policy.Config.DistanceScale);
        Rows.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss',S.Time)+';'+FormatDateTime('yyyy-mm-dd hh:nn:ss',S.EntryTime)+';'+
          FormatDateTime('yyyy-mm-dd hh:nn:ss',S.ExitTime[Action])+';'+IntToStr(S.Side*A.Direction)+';'+
          RealText(A.TP)+';'+RealText(A.SL)+';'+RealText(ExpectedR)+';'+RealText(Q)+';'+RealText(S.Quality)+';'+
          RealText(S.Entry)+';'+RealText(S.ExitPrice[Action])+';'+IntToStr(S.ExitKind[Action])+';'+IntToStr(S.Ambiguous[Action])+';'+
          RealText(Exposure)+';'+RealText(R)+';'+RealText(10000*TotalEquity)+';'+RealText(10000*TotalStress));
      end;
    end;
    if Result.Samples>0 then Result.QualityMSE := Result.QualityMSE/Result.Samples;
    MeanNet := 0; WorstNet := 1e100; Result.NetPercent := 1; Result.StressPercent := 1;
    Score := 0;
    for I := 0 to Folds-1 do begin
      Result.FoldNet[I] := 100*(Eq[I]-1); Result.FoldStress[I] := 100*(Stress[I]-1);
      MeanNet := MeanNet+Result.FoldStress[I]/Folds; WorstNet := Min(WorstNet,Result.FoldStress[I]);
      Result.NetPercent := Result.NetPercent*Eq[I]; Result.StressPercent := Result.StressPercent*Stress[I];
      if Result.FoldTrades[I]<Config.MinTradesPerFold then begin
        Result.Eligible := False; Score := Score-2*(Config.MinTradesPerFold-Result.FoldTrades[I]);
      end;
      if Result.FoldStress[I]<=0 then Result.Eligible := False;
    end;
    Result.NetPercent := 100*(Result.NetPercent-1); Result.StressPercent := 100*(Result.StressPercent-1);
    Spread := 0; for I := 0 to Folds-1 do Spread := Spread+Sqr(Result.FoldStress[I]-MeanNet)/Folds;
    Result.Fitness := WorstNet+MeanNet*0.5-Result.StressDrawdown*0.5-Sqrt(Spread)*0.25+Score;
    if Result.StressDrawdown>Config.MaximumDrawdown then begin
      Result.Fitness := Result.Fitness-5*(Result.StressDrawdown-Config.MaximumDrawdown); Result.Eligible := False;
    end;
  finally Reader.Free; end;
end;

constructor TAutoWorker.Create(AOwner: TAutoTrainer; ACandidate: TStrategyCandidate);
begin inherited Create(True); FreeOnTerminate := False; Owner := AOwner; Candidate := ACandidate; end;

procedure TAutoWorker.Execute;
begin
  try
    SetExceptionMask([exInvalidOp,exDenormalized,exZeroDivide,exOverflow,exUnderflow,exPrecision]);
    Owner.TrainCandidate(Candidate);
  except on E: Exception do ErrorText := E.ClassName+': '+E.Message; end;
end;

constructor TAutoTrainer.Create(const Config: TAutoConfig);
begin
  inherited Create(True); FreeOnTerminate := False; FLock := TCriticalSection.Create;
  FConfig := Config; ValidateAutoConfig(FConfig); FConfig.Directory := IncludeTrailingPathDelimiter(ExpandFileName(FConfig.Directory));
  ForceDirectories(FConfig.Directory);
  if not FileExists(FConfig.Directory+'run.lock') then AtomicText(FConfig.Directory+'run.lock','NN-Remind autonomous trainer');
  FRunLock := TFileStream.Create(FConfig.Directory+'run.lock',fmOpenReadWrite or fmShareExclusive);
  FSnapshot.Running := True; FSnapshot.Generations := Config.Generations; FSnapshot.Population := Config.Population;
  FSnapshot.MessageText := 'Příprava autonomního tréninku'; FNextID := 1;
end;

destructor TAutoTrainer.Destroy;
var I: Integer;
begin
  RequestStop; if not Suspended then WaitFor;
  for I := 0 to High(FCandidates) do FCandidates[I].Free;
  FChampion.Free; FRunLock.Free; FLock.Free; inherited Destroy;
end;

function TAutoTrainer.ContinueWork: Boolean;
var PausedNow,CheckStopFile: Boolean; Tick: QWord;
begin
  repeat
    Tick := GetTickCount64;
    FLock.Acquire;
    try
      Result := not FStop; PausedNow := FPaused;
      CheckStopFile := Tick>=FNextStopCheck;
      if CheckStopFile then FNextStopCheck := Tick+250;
    finally FLock.Release; end;
    { Disk nema byt nejpilnejsi neuron v cele populaci. }
    if CheckStopFile and FileExists(FConfig.Directory+'stop.request') then begin RequestStop; Exit(False); end;
    if not Result or not PausedNow then Exit;
    Sleep(30);
  until False;
end;

procedure TAutoTrainer.RequestStop;
begin
  if not Assigned(FLock) then Exit;
  FLock.Acquire; try FStop := True; FPaused := False; finally FLock.Release; end;
end;

procedure TAutoTrainer.TogglePause;
begin FLock.Acquire; try FPaused := not FPaused; FSnapshot.Paused := FPaused; finally FLock.Release; end; end;

function TAutoTrainer.Snapshot: TAutoSnapshot;
begin FLock.Acquire; try Result := FSnapshot; finally FLock.Release; end; end;

procedure TAutoTrainer.Progress(const Text: string; Done,Total: Int64);
begin
  FLock.Acquire; try FSnapshot.MessageText := Text; FSnapshot.Done := Done; FSnapshot.Total := Total; finally FLock.Release; end;
end;

procedure TAutoTrainer.Log(const Text: string);
var F: TextFile;
begin
  AssignFile(F,FConfig.Directory+'journal.log'); if FileExists(FConfig.Directory+'journal.log') then Append(F) else Rewrite(F);
  try WriteLn(F,FormatDateTime('yyyy-mm-dd hh:nn:ss',Now),' ',Text); finally CloseFile(F); end;
  Progress(Text,0,0);
end;

procedure TAutoTrainer.TrainCandidate(C: TStrategyCandidate);
var Reader: TStrategyCacheReader; S: TStrategySample; X: TVector; Y,P,D,MeanQ: Double;
  Epoch: Integer; N: Int64;
begin
  if C.Policy.Calibration.Enabled then
    raise Exception.Create('Kalibrovaný model se učí v režimu časových oken / walk-forward.');
  for Epoch := 1 to FConfig.Epochs do begin
    Reader := TStrategyCacheReader.Create(FConfig.Directory+'cache'+PathDelim+'quality.rfc'); MeanQ := 0; N := 0;
    try
      while Reader.Read(S,X) do begin
        if not ContinueWork then Exit;
        { Brier gradient through sigmoid; same linear head and checkpoint as quality models. }
        P := C.Quality.Predict(X); Y := QualityScore(P); D := (Y-S.Quality)*Y*(1-Y);
        C.Quality.Train(X,P-D); MeanQ := MeanQ+S.Quality; Inc(N); Inc(C.TrainingWindows);
      end;
      C.Quality.QualityBaseline := MeanQ/Max(1,N); Inc(C.QualityPasses);
      C.Quality.FullTrainingPasses := C.QualityPasses; C.Quality.FullTrainingSamples := N;
    finally Reader.Free; end;
    Reader := TStrategyCacheReader.Create(FConfig.Directory+'cache'+PathDelim+'policy.rfc');
    try
      while Reader.Read(S,X) do begin
        if not ContinueWork then Exit;
        if S.Side=0 then Continue;
        S.Inputs[0] := QualityScore(C.Quality.Predict(X));
        C.Policy.Train(S.Inputs,S.NetR); Inc(C.TrainingWindows);
      end;
      Inc(C.PolicyPasses);
    finally Reader.Free; end;
  end;
  if ContinueWork then C.Metrics := EvaluateStrategy(C,FConfig.Directory+'cache'+PathDelim+'validation.rfc',FConfig,@ContinueWork);
end;

procedure TAutoTrainer.Initialize;
var I: Integer; G: TGenome; P: TPolicyConfig; F: TMemIniFile; FileName: string; R: TRandomStream;
  SeedCandidate: TStrategyCandidate; Data: TMarketData;
  Reader: TStrategyCacheReader; Sample: TStrategySample; X: TVector;
  function MarketKey(const Value: string): string;
  var At: Integer;
  begin
    Result := UpperCase(ExtractFileName(Value)); At := Pos('_',Result);
    if At>0 then begin
      At := At+Pos('_',Copy(Result,At+1,Length(Result)));
      if At>0 then Result := Copy(Result,1,At-1);
    end;
  end;
begin
  Data := TMarketData.Create;
  try
    Data.LoadCSV(FConfig.SourceFile); FSourceEnd := Data.Bars[High(Data.Bars)-1].Time;
    FTestStart := Data.Bars[(Length(Data.Bars)-1)*4 div 5].Time;
    FSourceName := Data.Name;
  finally Data.Free; end;
  FProtocolHash := TextFingerprint(IntToStr(FileFingerprint(FConfig.SourceFile))+'|'+
    IntToStr(CacheSettingsHash(FConfig.WindowSize,FConfig.Horizon,FConfig.Stride,FConfig.Fourier,FConfig.Policy.CostBps,FConfig.Policy.DistanceScale))+'|'+
    IntToStr(FConfig.Population)+'|'+IntToStr(FConfig.Seed)+'|'+IntToStr(FConfig.Epochs)+'|'+RealText(FConfig.Mutation)+'|'+
    RealText(FConfig.Policy.RiskFraction)+'|'+RealText(FConfig.Policy.MaxExposure)+'|'+RealText(FConfig.Policy.StressCostBps)+'|'+
    IntToStr(FConfig.MinTradesPerFold)+'|'+RealText(FConfig.MaximumDrawdown));
  if FConfig.SeedChampion<>'' then
    FProtocolHash := TextFingerprint(IntToStr(FProtocolHash)+'|'+
      IntToStr(FileFingerprint(IncludeTrailingPathDelimiter(FConfig.SeedChampion)+'quality.rnn'))+'|'+
      IntToStr(FileFingerprint(IncludeTrailingPathDelimiter(FConfig.SeedChampion)+'policy.ini'))+'|'+
      IntToStr(FileFingerprint(IncludeTrailingPathDelimiter(FConfig.SeedChampion)+'candidate.ini')));
  SetLength(FCandidates,FConfig.Population); FileName := FConfig.Directory+'state.ini';
  if FileExists(FileName) then begin
    F := TMemIniFile.Create(FileName);
    try
      if F.ReadString('State','Protocol','')<>IntToHex(FProtocolHash,8) then raise Exception.Create('Resume protocol/data mismatch');
      if F.ReadBool('State','FinalTestOpened',False) then raise Exception.Create('Závěrečný test tohoto běhu již byl otevřen. Výsledek se znovu neladí.');
      FGeneration := F.ReadInteger('State','Generation',0); FNextID := F.ReadInteger('State','NextID',1);
      for I := 0 to High(FCandidates) do FCandidates[I] := TStrategyCandidate.Load(F.ReadString('Population',IntToStr(I),''));
      FileName := F.ReadString('State','Champion','');
      if FileName<>'' then begin FChampion := TStrategyCandidate.Load(FileName); FSnapshot.ChampionPath := FileName; FSnapshot.Champion := FChampion.Metrics; end;
      Log('Obnoven checkpoint generace '+IntToStr(FGeneration));
    finally F.Free; end;
    Exit;
  end;
  R := TRandomStream.Create(FConfig.Seed); SeedCandidate := nil;
  try
    if FConfig.SeedChampion<>'' then begin
      SeedCandidate := TStrategyCandidate.Load(FConfig.SeedChampion);
      if (SeedCandidate.KnownThrough<=0) or (SeedCandidate.SourceName='') then
        raise Exception.Create('Původní šampión nemá časovou provenienci; nelze bezpečně pokračovat na dalších datech.');
      if MarketKey(SeedCandidate.SourceName)<>MarketKey(FSourceName) then
        raise Exception.Create('Šampión pochází z jiného trhu nebo časového rámce.');
      if (SeedCandidate.Quality.Genome.WindowSize<>FConfig.WindowSize) or
        (SeedCandidate.Policy.Config.DistanceScale<>FConfig.Policy.DistanceScale) or
        (SeedCandidate.Quality.Horizon<>FConfig.Horizon) or
        (FourierKey(SeedCandidate.Quality.Genome.Fourier,FConfig.Horizon)<>FourierKey(FConfig.Fourier,FConfig.Horizon)) then
        raise Exception.Create('Pokračování šampióna vyžaduje stejný vstupní kontrakt FT / NN.');
      Reader := TStrategyCacheReader.Create(FConfig.Directory+'cache'+PathDelim+'policy.rfc');
      try
        if not Reader.Read(Sample,X) or (Sample.Time<=SeedCandidate.KnownThrough) then
          raise Exception.Create('Nové učení TP/SL musí začínat až za celým datovým obdobím původního šampióna.');
      finally Reader.Free; end;
    end;
    for I := 0 to High(FCandidates) do begin
      if Assigned(SeedCandidate) then begin
        FCandidates[I] := SeedCandidate.Clone;
        FCandidates[I].Parent := SeedCandidate.ID; FCandidates[I].ID := FNextID; Inc(FNextID);
        if I>0 then begin
          FCandidates[I].Quality.Mutate(R,FConfig.Mutation,nil);
          FCandidates[I].Policy.Free; FCandidates[I].Policy := SeedCandidate.Policy.Offspring(R,FConfig.Mutation,nil);
        end;
        FCandidates[I].Quality.Genome.ID := FCandidates[I].ID;
        FCandidates[I].Quality.TrainingSource := FConfig.SourceFile+' / quality first 40%';
        FCandidates[I].Policy.Config.RiskFraction := FConfig.Policy.RiskFraction;
        FCandidates[I].Policy.Config.MaxExposure := FConfig.Policy.MaxExposure;
        FCandidates[I].Policy.Config.CostBps := FConfig.Policy.CostBps;
        FCandidates[I].Policy.Config.StressCostBps := FConfig.Policy.StressCostBps;
        FillChar(FCandidates[I].Metrics,SizeOf(TStrategyMetrics),0);
        Continue;
      end;
      FCandidates[I] := TStrategyCandidate.Create; FCandidates[I].ID := FNextID; Inc(FNextID);
      FillChar(G,SizeOf(G),0); G.Kind := TNetKind(I mod 3); G.HiddenSize := 8+4*(I mod 3);
      G.WindowSize := FConfig.WindowSize; G.Rate := 0.003; G.Momentum := 0.9;
      G.Seed := LongWord((QWord(FConfig.Seed)+QWord(I)*7919) and $FFFFFFFF);
      G.InputMode := imFourierQuality; G.Fourier := FConfig.Fourier; G.ID := FCandidates[I].ID;
      FCandidates[I].Quality := TNeuralNet.Create(G); FCandidates[I].Quality.Horizon := FConfig.Horizon;
      FCandidates[I].Quality.TrainingSource := FConfig.SourceFile+' / quality first 40%';
      P := FConfig.Policy; P.Hidden := 8+4*(I mod 5); P.Margin := (I mod 4)*0.05;
      P.MinimumQuality := (I div 4)*0.1;
      FCandidates[I].Policy := TTradingPolicy.Create(P,G.Seed xor $504F4C49);
    end;
  finally SeedCandidate.Free; R.Free; end;
end;

procedure TAutoTrainer.Breed;
var Order: array of Integer; Children: array of TStrategyCandidate; I,J,T,Parent,Mate,Elite: Integer;
  R: TRandomStream; G: TGenome;
begin
  SetLength(Order,Length(FCandidates)); SetLength(Children,Length(FCandidates));
  for I := 0 to High(Order) do Order[I] := I;
  for I := 0 to High(Order)-1 do for J := I+1 to High(Order) do
    if FCandidates[Order[J]].Metrics.Fitness>FCandidates[Order[I]].Metrics.Fitness then begin T := Order[I]; Order[I] := Order[J]; Order[J] := T; end;
  Elite := Max(1,Length(Order) div 4);
  R := TRandomStream.Create(LongWord((QWord(FConfig.Seed)+QWord(FGeneration)*104729) and $FFFFFFFF));
  try
    for I := 0 to High(Children) do begin
      if I<Elite then Children[I] := FCandidates[Order[I]].Clone
      else begin
        Parent := Order[R.Pick(Max(2,Length(Order) div 2))]; Mate := Order[R.Pick(Max(2,Length(Order) div 2))];
        Children[I] := TStrategyCandidate.Create; Children[I].Parent := FCandidates[Parent].ID;
        Children[I].ID := FNextID; Inc(FNextID);
        G := FCandidates[Parent].Quality.Genome; G.ParentID := G.ID; G.ID := Children[I].ID;
        G.Seed := LongWord((QWord(FConfig.Seed)+QWord(G.ID)*7919) and $FFFFFFFF);
        if R.Uniform<FConfig.Mutation then G.HiddenSize := Max(4,Min(32,G.HiddenSize+(R.Pick(3)-1)*4));
        Children[I].Quality := FCandidates[Parent].Quality.Descendant(G);
        Children[I].Quality.Mutate(R,FConfig.Mutation,FCandidates[Mate].Quality);
        Children[I].Policy := FCandidates[Parent].Policy.Offspring(R,FConfig.Mutation,FCandidates[Mate].Policy);
        Children[I].QualityPasses := FCandidates[Parent].QualityPasses;
        Children[I].PolicyPasses := FCandidates[Parent].PolicyPasses;
        Children[I].TrainingWindows := FCandidates[Parent].TrainingWindows;
        Children[I].KnownThrough := FCandidates[Parent].KnownThrough;
        Children[I].SourceName := FCandidates[Parent].SourceName;
      end;
    end;
    for I := 0 to High(Children) do begin FCandidates[I].Free; FCandidates[I] := Children[I]; Children[I] := nil; end;
  finally for I := 0 to High(Children) do Children[I].Free; R.Free; end;
end;

procedure TAutoTrainer.SaveGeneration;
var I: Integer; F: TMemIniFile; S: TStringList; Directory,P,BestPath: string;
begin
  Directory := FConfig.Directory+Format('generation-%.5d',[FGeneration])+PathDelim;
  ForceDirectories(Directory); F := TMemIniFile.Create(''); S := TStringList.Create;
  try
    BestPath := FSnapshot.ChampionPath;
    for I := 0 to High(FCandidates) do begin
      FCandidates[I].KnownThrough := FSourceEnd; FCandidates[I].SourceName := FSourceName;
      P := Directory+Format('candidate-%.5d',[FCandidates[I].ID]); FCandidates[I].Save(P);
      F.WriteString('Population',IntToStr(I),P);
      if not Assigned(FChampion) or (FCandidates[I].Metrics.Fitness>FChampion.Metrics.Fitness) or
        (FCandidates[I].Metrics.Eligible and not FChampion.Metrics.Eligible) then begin
        if Assigned(FChampion) and FChampion.Metrics.Eligible and not FCandidates[I].Metrics.Eligible then Continue;
        FreeAndNil(FChampion); FChampion := FCandidates[I].Clone; BestPath := P;
      end;
    end;
    F.WriteString('State','Protocol',IntToHex(FProtocolHash,8)); F.WriteInteger('State','Generation',FGeneration);
    F.WriteInteger('State','NextID',FNextID); F.WriteString('State','Champion',BestPath); F.WriteBool('State','FinalTestOpened',False);
    F.GetStrings(S); AtomicText(FConfig.Directory+'state.ini',S.Text);
    FLock.Acquire;
    try FSnapshot.ChampionPath := BestPath; FSnapshot.Champion := FChampion.Metrics; finally FLock.Release; end;
  finally F.Free; S.Free; end;
end;

procedure ReserveFinalTest(const Directory, SourceName: string; FirstTime,LastTime: TDateTime; SourceHash: LongWord);
var Ledger: TMemIniFile; S,Sections: TStringList;
  LedgerPath,LockPath,Section,Market: string; Lock: TFileStream; I,P: Integer;
begin
  if (SourceName='') or (FirstTime<=0) or (LastTime<FirstTime) then raise Exception.Create('Invalid final test interval');
  LedgerPath := IncludeTrailingPathDelimiter(ExtractFileDir(ExcludeTrailingPathDelimiter(Directory)))+'holdouts.ini';
  LockPath := ChangeFileExt(LedgerPath,'.lock');
  if not FileExists(LockPath) then AtomicText(LockPath,'NN-Remind evaluation ledger');
  Lock := TFileStream.Create(LockPath,fmOpenReadWrite or fmShareExclusive);
  Ledger := TMemIniFile.Create(LedgerPath); Sections := TStringList.Create; S := TStringList.Create;
  try
    Market := UpperCase(SourceName); P := Pos('_',Market);
    if P>0 then begin P := P+Pos('_',Copy(Market,P+1,Length(Market))); Market := Copy(Market,1,P-1); end;
    Ledger.ReadSections(Sections);
    for I := 0 to Sections.Count-1 do
      if (Ledger.ReadString(Sections[I],'Market','')=Market) and
        (ReadReal(Ledger.ReadString(Sections[I],'First','0'))<=LastTime) and
        (ReadReal(Ledger.ReadString(Sections[I],'Last','0'))>=FirstTime) then
        raise Exception.Create('Toto závěrečné období již bylo otevřeno v jiném experimentu: '+Ledger.ReadString(Sections[I],'Run',''));
    Section := 'Test_'+IntToStr(Sections.Count+1)+'_'+IntToHex(SourceHash,8);
    Ledger.WriteString(Section,'Market',Market); Ledger.WriteString(Section,'First',RealText(FirstTime));
    Ledger.WriteString(Section,'Last',RealText(LastTime)); Ledger.WriteString(Section,'Run',Directory);
    Ledger.GetStrings(S); AtomicText(LedgerPath,S.Text);
  finally S.Free; Sections.Free; Ledger.Free; Lock.Free; end;
end;

procedure TAutoTrainer.FinalTest;
var F: TMemIniFile; S,Rows: TStringList; M,Baseline: TStrategyMetrics;
begin
  { Otevreni holdoutu se zapise pred ctenim. Havarii nelze pouzit jako gumovaci tlacitko. }
  ReserveFinalTest(FConfig.Directory,FSourceName,FTestStart,FSourceEnd,FileFingerprint(FConfig.SourceFile));
  F := TMemIniFile.Create(FConfig.Directory+'state.ini'); S := TStringList.Create; Rows := TStringList.Create;
  try
    F.WriteBool('State','FinalTestOpened',True); F.GetStrings(S); AtomicText(FConfig.Directory+'state.ini',S.Text);
    M := EvaluateStrategy(FChampion,FConfig.Directory+'cache'+PathDelim+'test.rfc',FConfig,@ContinueWork,Rows);
    AtomicText(FConfig.Directory+'holdout-trades.csv',Rows.Text);
    Baseline := EvaluateStrategy(FChampion,FConfig.Directory+'cache'+PathDelim+'test.rfc',FConfig,@ContinueWork,nil,4);
    WriteMetrics(F,'FinalTest',M); WriteMetrics(F,'FTFixedTP2SL1',Baseline);
    F.GetStrings(S); AtomicText(FConfig.Directory+'state.ini',S.Text);
    Log(Format('ZÁVĚREČNÝ TEST / %.4f %% / stres %.4f %% / DD %.4f %% / %d obchodů / ověřen=%s',
      [M.NetPercent,M.StressPercent,M.StressDrawdown,M.Trades,BoolToStr(M.Eligible,True)]));
  finally F.Free; S.Free; Rows.Free; end;
end;

procedure TAutoTrainer.Execute;
var I,J,Count: Integer; Workers: array of TAutoWorker;
begin
  try
    SetExceptionMask([exInvalidOp,exDenormalized,exZeroDivide,exOverflow,exUnderflow,exPrecision]);
    Log('Autonomní FT / NN kvalita / NN TP-SL; výběr pouze na validaci');
    BuildStrategyCache(FConfig.SourceFile,FConfig.Directory+'cache',FConfig.WindowSize,FConfig.Horizon,
      FConfig.Stride,FConfig.Fourier,FConfig.Policy.CostBps,@ContinueWork,@Progress,FConfig.Policy.DistanceScale);
    Initialize; SaveAutoConfig(FConfig.Directory+'configuration.ini',FConfig);
    while (FGeneration<FConfig.Generations) and ContinueWork do begin
      if FGeneration>0 then Breed;
      Inc(FGeneration); FLock.Acquire;
      try FSnapshot.Generation := FGeneration; FSnapshot.Completed := 0; finally FLock.Release; end;
      Log('Generace '+IntToStr(FGeneration)+' / celé průchody kvality a TP/SL');
      I := 0;
      while (I<Length(FCandidates)) and ContinueWork do begin
        Count := Min(FConfig.Workers,Length(FCandidates)-I); SetLength(Workers,Count);
        try
          for J := 0 to Count-1 do begin FCandidates[I+J].Generation := FGeneration; Workers[J] := TAutoWorker.Create(Self,FCandidates[I+J]); Workers[J].Start; end;
          for J := 0 to Count-1 do Workers[J].WaitFor;
          for J := 0 to Count-1 do if Workers[J].ErrorText<>'' then raise Exception.Create(Workers[J].ErrorText);
        finally for J := 0 to High(Workers) do FreeAndNil(Workers[J]); end;
        Inc(I,Count); FLock.Acquire; try FSnapshot.Completed := I; finally FLock.Release; end;
      end;
      if not ContinueWork then Break;
      SaveGeneration;
      Log(Format('Šampión #%d / fitness %.5f / validace %.3f %% / stres %.3f %% / DD %.3f %% / obchodů %d / způsobilý=%s',
        [FChampion.ID,FChampion.Metrics.Fitness,FChampion.Metrics.NetPercent,FChampion.Metrics.StressPercent,
         FChampion.Metrics.StressDrawdown,FChampion.Metrics.Trades,BoolToStr(FChampion.Metrics.Eligible,True)]));
      if FConfig.StopWhenEligible and (FGeneration>=FConfig.MinGenerations) and FChampion.Metrics.Eligible then Break;
    end;
    if ContinueWork and Assigned(FChampion) and FChampion.Metrics.Eligible and FConfig.EvaluateFinalTest then FinalTest
    else if ContinueWork and Assigned(FChampion) and FChampion.Metrics.Eligible then
      Log('Validační podmínky splněny. Šampión uložen; závěrečný test zůstává uzavřen do uzamčení celého hledání.')
    else if ContinueWork then Log('Rozpočet dokončen. Žádný kandidát nesplnil podmínky; holdout zůstal uzavřen.')
    else Log('Pozastaveno zastavením / obnovit lze poslední dokončenou generaci.');
  except on E: Exception do begin
    FLock.Acquire; try FSnapshot.ErrorText := E.ClassName+': '+E.Message; finally FLock.Release; end;
    Log('Přerušení: '+E.Message);
  end; end;
  FLock.Acquire;
  try FSnapshot.Running := False; FSnapshot.Finished := True; finally FLock.Release; end;
end;

end.
