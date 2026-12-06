program core_tests;

{$mode objfpc}{$H+}

uses {$ifdef unix}cthreads,{$endif} Classes, SysUtils, Math, DateUtils, IniFiles,
  rf_types, rf_data, rf_network, rf_population, rf_analysis, rf_lstm, rf_stream, rf_topology, rf_preferences, rf_checkpoint, rf_projection, rf_mt5, rf_fourier;

var Passed: Integer; TestDir: string;

procedure Check(Condition: Boolean; const MessageText: string);
begin
  if not Condition then raise Exception.Create('FAIL: ' + MessageText);
  Inc(Passed);
end;

function SmallGenome(K: TNetKind): TGenome;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.ID := 1; Result.ParentID := 0; Result.Generation := 1;
  Result.Kind := K; Result.WindowSize := 3; Result.HiddenSize := 3;
  Result.Rate := 0.003; Result.Momentum := 0.8; Result.Seed := 2015;
  Result.Fourier := DefaultFourierConfig;
end;

procedure TestGradients(Mode: TInputMode = imReturns);
var K: TNetKind; Net: TNeuralNet; X, G: TVector; Shape: TGenome;
  I: Integer; Old, L1, L2, Numeric, MaxError, Loss: Double;
begin
  SetLength(X, 3 * InputFeatures(Mode));
  for I := 0 to High(X) do X[I] := Sin(I * 0.31) * 0.4;
  for K := nkBPN to nkGRU do begin
    Shape := SmallGenome(K); Shape.InputMode := Mode; Net := TNeuralNet.Create(Shape);
    try
      Loss := Net.Gradient(X, 0.27, G); MaxError := 0;
      for I := 0 to High(Net.Weights) do begin
        Old := Net.Weights[I]; Net.Weights[I] := Old + 1e-5;
        L1 := 0.5 * Sqr(Net.Predict(X) - 0.27);
        Net.Weights[I] := Old - 1e-5; L2 := 0.5 * Sqr(Net.Predict(X) - 0.27);
        Net.Weights[I] := Old; Numeric := (L1 - L2) / 2e-5;
        MaxError := Max(MaxError, Abs(G[I] - Numeric));
      end;
      Check(MaxError < 1e-6, KindName(K) + ' finite-difference gradients');
      for I := 1 to 150 do Net.Train(X, 0.27);
      Check(0.5 * Sqr(Net.Predict(X) - 0.27) < Loss * 0.05, KindName(K) + ' learns target');
      WriteLn(KindName(K), ' gradient max error = ', MaxError:0:10);
    finally Net.Free; end;
  end;
end;

procedure TestDataAndPersistence;
var Data, CopyData: TMarketData; Net, Loaded: TNeuralNet; X: TVector;
  Y, Before, Expected: Double; I, A, B, C, D: Integer; Lines: TStringList;
  G: TGenome; F: string; Failed: Boolean; Fields: TStringList; J: Integer;
begin
  Data := TMarketData.Create; CopyData := TMarketData.Create; Lines := TStringList.Create;
  try
    Data.MakeDemo(800, 17); Before := Data.PriceScale;
    Data.Bounds(dsTrain, 24, 3, A, B); Data.Bounds(dsValidation, 24, 3, C, D);
    Check(B + 3 < C - 24, 'non-overlapping train and validation windows');
    Lines.Add('<DATE>'#9'<TIME>'#9'<OPEN>'#9'<HIGH>'#9'<LOW>'#9'<CLOSE>'#9'<TICKVOL>'#9'<VOL>'#9'<SPREAD>');
    for I := 0 to High(Data.Bars) do with Data.Bars[I] do
      Lines.Add(FormatDateTime('yyyy.mm.dd', Time) + #9 + FormatDateTime('hh:nn:ss', Time) + #9 +
        RealText(Open) + #9 + RealText(High) + #9 + RealText(Low) + #9 + RealText(Close) + #9 +
        RealText(Volume) + #9'0'#9'10');
    F := TestDir + 'roundtrip.csv'; Lines.SaveToFile(F); CopyData.LoadCSV(F);
    Check(Length(CopyData.Bars) = 800, 'MT5 angle-bracket CSV import');
    Check(Abs(CopyData.PriceScale - Before) < 1e-10, 'CSV precision');
    Fields := TStringList.Create;
    try
      Fields.StrictDelimiter := True; Fields.Delimiter := #9;
      for I := 650 to 799 do begin
        Fields.DelimitedText := Lines[I + 1];
        for J := 2 to 5 do Fields[J] := RealText(ReadReal(Fields[J]) * 10);
        Lines[I + 1] := Fields.DelimitedText;
      end;
    finally Fields.Free; end;
    Lines.SaveToFile(F); CopyData.LoadCSV(F);
    Check(Abs(CopyData.PriceScale - Before) < 1e-10, 'test partition cannot change training scaler');
    G := SmallGenome(nkGRU); Net := TNeuralNet.Create(G);
    try
      Net.PriceScale := Data.PriceScale; Net.VolumeScale := Data.VolumeScale;
      Data.Sample(100, 3, 1, Net.PriceScale, Net.VolumeScale, X, Y);
      for I := 1 to 30 do Net.Train(X, Y);
      Expected := Net.Predict(X); Net.Save(TestDir + 'roundtrip.rnn');
      Loaded := TNeuralNet.Load(TestDir + 'roundtrip.rnn');
      try
        Check(Abs(Loaded.Predict(X) - Expected) < 1e-12, 'model prediction round trip');
        Check(Abs(Loaded.Velocity[0] - Net.Velocity[0]) < 1e-12, 'optimizer round trip');
        Check(Abs(Loaded.PriceScale - Net.PriceScale) < 1e-15 * Net.PriceScale, 'model retains train-only scaler');
      finally Loaded.Free; end;
    finally Net.Free; end;
    Lines[2] := Lines[1]; Lines.SaveToFile(F); Failed := False;
    try CopyData.LoadCSV(F); except Failed := True; end;
    Check(Failed, 'duplicate timestamps rejected');
  finally Lines.Free; CopyData.Free; Data.Free; end;
end;

procedure TestPopulation;
var Data: TMarketData; P: TPopulation; Config: TRunConfig;
  Snap: TRunSnapshot; Champion: TNeuralNet; R: TBacktest; Rows: TStringList;
  I: Integer; Started: QWord;
begin
  Data := TMarketData.Create; Rows := TStringList.Create;
  try
    Data.MakeDemo(800, 17); Config := DefaultRunConfig;
    Config.Population := 4; Config.Workers := 2; Config.Generations := 2;
    Config.WindowSize := 8; Config.HiddenSize := 4;
    Config.EpochsPerGeneration := 2; Config.SamplesPerEpoch := 32;
    P := TPopulation.Create(Data, Config);
    try
      P.Start; Started := GetTickCount64;
      repeat
        Sleep(20); Snap := P.Snapshot;
        if GetTickCount64 - Started > 60000 then begin P.RequestStop; raise Exception.Create('Population timeout'); end;
      until Snap.Finished;
      Check(Snap.ErrorText = '', 'parallel population has no errors: ' + Snap.ErrorText);
      Check(Snap.CompletedJobs = Snap.TotalJobs, 'all scheduled epochs completed');
      Check(Snap.Generation = 2, 'genetic generation completed');
      Check(Length(Snap.LossHistory) = 4 + Config.ChampionPasses, 'evolution and complete champion passes published');
      Check(Snap.ChampionMetrics.Count > 0, 'champion selected on validation');
      for I := 0 to High(Snap.Scores) do
        Check(Snap.Scores[I].Genome.ID > 0, 'genotype identity');
      Champion := P.ChampionCopy;
      try
        Check(Assigned(Champion), 'champion deep copy');
        Check((Snap.RefineCompleted = Config.ChampionPasses) and
          (Champion.FullTrainingPasses = Snap.RefineSelectedPass), 'completed passes are distinct from the selected checkpoint');
        Check(Snap.RefineTotal = Data.TrainEnd - Champion.Horizon - Champion.Genome.WindowSize + 1,
          'every eligible training window visited in a complete pass');
        Check(Snap.ChampionMetrics.MSE <= Snap.RefineBaselineMSE, 'full refinement never worsens the evolutionary champion');
        Check(Snap.TrainingWindows = QWord(Config.Population * Config.Generations * Config.EpochsPerGeneration * Config.SamplesPerEpoch +
          Config.ChampionPasses * Snap.RefineTotal), 'actual training window count includes evolution and every complete pass');
        Check(Snap.ValidationWindows = QWord((Snap.CompletedJobs + Config.ChampionPasses + 1) * Snap.ChampionMetrics.Count),
          'validation counter includes each worker, initial champion and full pass');
        Check(Length(Snap.Messages) = Config.Generations + Config.ChampionPasses + 1,
          'generation and refinement reports survive missed UI refreshes');
        Check(Snap.ChampionMetrics.Count = Data.ValidationEnd - Data.TrainEnd - 16 - Champion.Horizon,
          'champion scored on the entire common validation partition');
        R := RunHoldout(Champion, Data, 2, 0, Rows);
        Check(R.Metrics.Count > 0, 'untouched holdout evaluated');
        Check(Length(R.Equity) = Rows.Count - 1, 'trade report row count');
        Check(Finite(R.NetPercent), 'backtest finite');
        WriteLn('Champion validation skill = ', Snap.ChampionMetrics.Skill:0:4);
      finally Champion.Free; end;
    finally P.Free; end;
    Config.Generations := 200;
    P := TPopulation.Create(Data, Config);
    try
      P.Start; P.TogglePause; Sleep(100); Snap := P.Snapshot;
      Check(Snap.Paused, 'pause state');
      P.RequestStop; P.WaitFor; Snap := P.Snapshot;
      Check(Snap.Finished and not Snap.Running, 'stop while paused does not deadlock');
    finally P.Free; end;
  finally Rows.Free; Data.Free; end;
end;

procedure TestHST;
type
  TOld = packed record Stamp: LongWord; O,L,H,C,V: Double; end;
  TNew = packed record Stamp: Int64; O,H,L,C: Double; V: Int64; Spread: LongInt; RealVolume: Int64; end;
var Data, Imported: TMarketData; Stream: TFileStream; Head: array[0..147] of Byte;
  Old: TOld; New: TNew; Version: LongInt; I: Integer; B: TBar; Name: string; Failed: Boolean;
begin
  Data:=TMarketData.Create; Imported:=TMarketData.Create;
  try
    Data.MakeDemo(800,17);
    for Version:=400 to 401 do begin
      Name:=TestDir+'format'+IntToStr(Version)+'.hst'; FillChar(Head,SizeOf(Head),0); Move(Version,Head[0],4);
      Stream:=TFileStream.Create(Name,fmCreate);
      try
        Stream.WriteBuffer(Head,SizeOf(Head));
        for I:=0 to High(Data.Bars) do begin
          B:=Data.Bars[I];
          if Version=400 then begin
            Old.Stamp:=DateTimeToUnix(B.Time); Old.O:=B.Open; Old.L:=B.Low; Old.H:=B.High; Old.C:=B.Close; Old.V:=B.Volume;
            Stream.WriteBuffer(Old,SizeOf(Old));
          end else begin
            New.Stamp:=DateTimeToUnix(B.Time); New.O:=B.Open; New.H:=B.High; New.L:=B.Low; New.C:=B.Close;
            New.V:=Round(B.Volume); New.Spread:=17; New.RealVolume:=0; Stream.WriteBuffer(New,SizeOf(New));
          end;
        end;
      finally Stream.Free; end;
      Imported.LoadHST(Name);
      Check((Length(Imported.Bars)=800) and (Abs(Imported.Bars[317].Close-Data.Bars[317].Close)<1e-12), 'HST '+IntToStr(Version)+' prices');
      Check((Imported.Bars[317].High>=Imported.Bars[317].Low) and (Abs(Imported.Bars[317].Time-Data.Bars[317].Time)<1/86400), 'HST '+IntToStr(Version)+' record order and time');
      if Version=401 then Check(Imported.Bars[317].Spread=17,'HST 401 spread field');
    end;
    Stream:=TFileStream.Create(Name,fmOpenReadWrite);
    try Stream.Size:=Stream.Size-1; finally Stream.Free; end;
    Failed:=False; try Imported.LoadHST(Name); except Failed:=True; end;
    Check(Failed,'truncated HST rejected');
  finally Imported.Free; Data.Free; end;
end;

procedure TestBridge;
var Data, History: TMarketData; Bridge: TMT5Bridge; Rows: TStringList;
  F: TMemIniFile; I: Integer; B: TBar; Folder: string; Failed: Boolean;
begin
  Data := TMarketData.Create; Bridge := TMT5Bridge.Create; Rows := TStringList.Create;
  Folder := TestDir + 'bridge' + DirectorySeparator; ForceDirectories(Folder); Bridge.Folder := Folder;
  try
    Data.MakeDemo(800, 17); B := Data.Bars[High(Data.Bars)];
    Rows.Add('DATETIME;OPEN;HIGH;LOW;CLOSE;VOLUME;SPREAD');
    for I := 0 to High(Data.Bars) do with Data.Bars[I] do
      Rows.Add(FormatDateTime('yyyy.mm.dd hh:nn:ss', Time) + ';' + RealText(Open) + ';' + RealText(High) + ';' +
        RealText(Low) + ';' + RealText(Close) + ';' + RealText(Volume) + ';10');
    Rows.SaveToFile(Folder + 'bars.csv'); F := TMemIniFile.Create(Folder + 'quote.ini');
    try
      F.WriteString('bridge', 'format', 'NNREMIND-1'); F.WriteString('bridge', 'symbol', 'TEST');
      F.WriteString('bridge', 'timeframe', 'PERIOD_H1'); F.WriteInteger('bridge', 'period_seconds', 3600);
      F.WriteInteger('bridge', 'connected', 1); F.WriteInteger('bridge', 'demo', 1);
      F.WriteString('bridge', 'history_file', 'bars.csv'); F.WriteString('bridge', 'history_token', 'one');
      F.WriteString('quote', 'bid', RealText(B.Close)); F.WriteString('quote', 'ask', RealText(B.Close + 0.0001));
      F.WriteString('quote', 'age_seconds', '0.5');
      F.WriteString('bar', 'time', IntToStr(DateTimeToUnix(B.Time + 1/24)));
      F.WriteString('bar', 'open', RealText(B.Open)); F.WriteString('bar', 'high', RealText(B.High));
      F.WriteString('bar', 'low', RealText(B.Low)); F.WriteString('bar', 'close', RealText(B.Close));
      F.WriteString('bar', 'volume', '12'); F.WriteString('bar', 'spread', '10'); F.UpdateFile;
      Check(Bridge.Poll(History), 'MT5 quote protocol read');
      try Check(Assigned(History) and (Length(History.Bars) = 800), 'closed MT5 history imported'); finally History.Free; end;
      Check(Bridge.Quote.Fresh and Bridge.Quote.DemoAccount, 'fresh demo tick recognized');
      Bridge.Poll(History); Check(History = nil, 'unchanged history is not reloaded');
      F.WriteString('quote', 'age_seconds', '45'); F.UpdateFile; Bridge.Poll(History);
      Check(not Bridge.Quote.Fresh, 'stale tick is never labeled live');
      F.WriteInteger('bridge', 'connected', 0); F.UpdateFile; Bridge.Poll(History);
      Check(not Bridge.Quote.Connected and not Bridge.Quote.Fresh, 'disconnected bridge state');
      F.WriteString('bridge', 'history_token', 'two'); F.WriteString('bridge', 'history_file', '..\bars.csv');
      F.UpdateFile; Failed := False;
      try Bridge.Poll(History); except Failed := True; end;
      Check(Failed, 'bridge cannot traverse outside configured data folder');
      F.WriteString('bridge', 'history_file', 'bars.csv');
      F.WriteString('bar', 'time', IntToStr(DateTimeToUnix(B.Time))); F.UpdateFile;
      Check(not Bridge.Poll(History) and (History = nil) and not Bridge.Quote.Fresh,
        'rollover waits without publishing mixed snapshots or raising an error');
      F.WriteString('bar', 'time', IntToStr(DateTimeToUnix(B.Time + 1/24))); F.UpdateFile;
      Check(Bridge.Poll(History) and Assigned(History), 'same pending token is retried after rollover');
      FreeAndNil(History);
    finally F.Free; end;
  finally Data.Free; Bridge.Free; Rows.Free; end;
end;

procedure TestGPU(Mode: TInputMode = imReturns);
var N, CopyNet, Loaded: TNeuralNet; G: TGenome; X, BX, BY: TVector;
  I, J: Integer; Before, After, V: Double; Rng: TRandomStream;
  Data: TMarketData; Config: TRunConfig; P: TPopulation; S: TRunSnapshot; Started: QWord;
begin
  WriteLn('CUDA library version = ', LSTMVersion);
  G := SmallGenome(nkLSTM); G.InputMode := Mode; G.Rate := 0.01;
  N := TNeuralNet.Create(G); CopyNet := nil; Loaded := nil; Rng := TRandomStream.Create(91);
  try
    SetLength(X, G.WindowSize * InputFeatures(Mode));
    for I := 0 to High(X) do X[I] := Sin(I * 0.31) * 0.4;
    V := N.Predict(X); CopyNet := TNeuralNet.Create(G);
    Check(Abs(CopyNet.Predict(X) - V) < 1e-7, 'LSTM seeded initialization'); FreeAndNil(CopyNet);
    Before := Sqr(V - 0.27); SetLength(BX, 32 * Length(X)); SetLength(BY, 32);
    for I := 0 to 31 do begin
      BY[I] := 0.27; for J := 0 to High(X) do BX[I * Length(X) + J] := X[J];
    end;
    for I := 1 to 80 do N.TrainBatch(BX, BY, 32);
    After := Sqr(N.Predict(X) - 0.27);
    WriteLn('CUDA squared error before=', Before:0:8, ' after=', After:0:8);
    Check(After < Before * 0.1, 'LSTM GPU learns from minibatches');
    CopyNet := N.Clone; V := N.Predict(X);
    Check(Abs(CopyNet.Predict(X) - V) < 1e-7, 'LSTM clone preserves predictions');
    N.Save(TestDir + 'lstm.rnn'); Loaded := TNeuralNet.Load(TestDir + 'lstm.rnn');
    Check(Abs(Loaded.Predict(X) - V) < 1e-7, 'LSTM checkpoint round trip');
    CopyNet.Mutate(Rng, 1, N);
    Check(Abs(CopyNet.Predict(X) - V) > 1e-6, 'LSTM genetic mutation changes predictions');
    Check(Abs(N.Predict(X) - V) < 1e-7, 'LSTM clone has independent device weights');
  finally N.Free; CopyNet.Free; Loaded.Free; Rng.Free; end;
  Data := TMarketData.Create;
  try
    Data.MakeDemo(800, 17); Config := DefaultRunConfig;
    Config.Family := 4; Config.Population := 3; Config.Workers := 2;
    Config.Generations := 2; Config.EpochsPerGeneration := 1; Config.SamplesPerEpoch := 32;
    Config.WindowSize := 4; Config.HiddenSize := 4;
    Config.InputMode := Mode; Config.Fourier.HistoryBars := 64; Config.Fourier.Harmonics := 4;
    P := TPopulation.Create(Data, Config);
    try
      P.Start; Started := GetTickCount64;
      repeat
        Sleep(25); S := P.Snapshot;
        if GetTickCount64 - Started > 90000 then begin P.RequestStop; raise Exception.Create('CUDA population timeout'); end;
      until S.Finished;
      Check(S.ErrorText = '', 'parallel LSTM workers: ' + S.ErrorText);
      Check(S.CompletedJobs = S.TotalJobs, 'parallel CUDA evolution completed all epochs');
      N := P.ChampionCopy;
      try Check(Assigned(N) and (N.Genome.Kind = nkLSTM), 'LSTM champion exported'); finally N.Free; end;
    finally P.Free; end;
  finally Data.Free; end;
end;

function StackGenome(CaseIndex: Integer; GPU: Boolean = False): TGenome;
begin
  Result := SmallGenome(nkStack); Result.UseGPU := GPU; Result.Rate := 0.01;
  Result.LayerCount := 2;
  Result.Layers[0].Kind := TLayerKind(CaseIndex mod 4);
  Result.Layers[0].Neurons := 3; Result.Layers[0].Activation := acTanh;
  Result.Layers[1].Kind := lkDense; Result.Layers[1].Neurons := 2;
  Result.Layers[1].Activation := acSigmoid;
  if CaseIndex = 4 then begin
    Result.LayerCount := 3; Result.Layers[0].Kind := lkRNN;
    Result.Layers[0].Activation := acLeakyReLU;
    Result.Layers[2] := Result.Layers[1]; Result.Layers[2].Activation := acLinear;
    Result.Layers[1].Kind := lkGRU; Result.Layers[1].Activation := acTanh;
  end;
  if CaseIndex = 5 then begin
    Result.Layers[0].Kind := lkDense; Result.Layers[0].Activation := acReLU;
    Result.Layers[1].Activation := acLinear;
  end;
  if CaseIndex = 6 then begin
    Result.LayerCount := 3; Result.Layers[0].Kind := lkRNN; Result.Layers[0].Activation := acSigmoid;
    Result.Layers[2] := Result.Layers[1]; Result.Layers[2].Activation := acLeakyReLU;
    Result.Layers[1].Kind := lkLSTM; Result.Layers[1].Activation := acTanh;
  end;
end;

procedure TestStackCPU(Mode: TInputMode = imReturns);
var G: TGenome; N, Loaded, Clone: TNeuralNet; X, Grad: TVector;
  CaseIndex, I: Integer; Old, L1, L2, Numeric, MaxError, Loss, Prediction: Double;
  Bad: Boolean; F: TIniFile; Header: TMemoryStream; W, M: TVector;
begin
  SetLength(X, 3 * InputFeatures(Mode));
  for I := 0 to High(X) do X[I] := Sin(I * 0.37 + 0.3) * 0.5;
  for CaseIndex := 0 to 6 do begin
    G := StackGenome(CaseIndex); G.InputMode := Mode; N := TNeuralNet.Create(G);
    try
      Loss := N.Gradient(X, 0.27, Grad); MaxError := 0;
      for I := 0 to High(N.Weights) do begin
        Old := N.Weights[I]; N.Weights[I] := Old + 1e-5; L1 := 0.5 * Sqr(N.Predict(X) - 0.27);
        N.Weights[I] := Old - 1e-5; L2 := 0.5 * Sqr(N.Predict(X) - 0.27);
        N.Weights[I] := Old; Numeric := (L1 - L2) / 2e-5;
        MaxError := Max(MaxError, Abs(Grad[I] - Numeric));
      end;
      WriteLn('Stack ', CaseIndex, ' gradient max error = ', MaxError:0:10);
      Check(MaxError < 1e-6, 'stack gradients: ' + TopologyText(G));
      for I := 1 to 200 do N.Train(X, 0.27);
      Check(0.5 * Sqr(N.Predict(X) - 0.27) < Max(1e-12, Loss * 0.1), 'stack learns target');
      N.Save(TestDir + 'stack.rnn'); Prediction := N.Predict(X);
      Loaded := TNeuralNet.Load(TestDir + 'stack.rnn');
      try
        Check(SameTopology(G, Loaded.Genome) and (Abs(Prediction - Loaded.Predict(X)) < 1e-12), 'stack topology and weights round trip');
        Check(Abs(Loaded.Velocity[High(Loaded.Velocity)] - N.Velocity[High(N.Velocity)]) < 1e-12, 'stack momentum round trip');
      finally Loaded.Free; end;
      Clone := N.Clone;
      try Clone.Weights[0] := Clone.Weights[0] + 1; Check(Clone.Weights[0] <> N.Weights[0], 'stack clone owns its weights');
      finally Clone.Free; end;
    finally N.Free; end;
  end;
  Header := TMemoryStream.Create;
  try
    ReadCheckpoint(TestDir + 'stack.rnn',Header,W,M);
    F := TIniFile.Create(Header); F.CacheUpdates := True;
    try F.WriteInteger('Layer1','Neurons',4); F.UpdateFile; finally F.Free; end;
    WriteCheckpoint(TestDir + 'stack.rnn',Header,W,M);
  finally Header.Free; end;
  Bad := False; Loaded := nil;
  try Loaded := TNeuralNet.Load(TestDir + 'stack.rnn'); except Bad := True; end;
  Loaded.Free; Check(Bad, 'mismatched topology checkpoint rejected');
end;

procedure TestStackPopulation(GPU: Boolean);
var Data: TMarketData; P: TPopulation; Config: TRunConfig; S: TRunSnapshot;
  G: TGenome; N: TNeuralNet; Started: QWord; Changed: Boolean; I: Integer;
begin
  Data := TMarketData.Create;
  try
    Data.MakeDemo(800, 17); Config := DefaultRunConfig;
    G := StackGenome(3, GPU); G.WindowSize := 4; Config.InputMode := G.InputMode;
    Config.CustomTopology := True; Config.TopologyGPU := GPU;
    Config.LayerCount := G.LayerCount; Config.Layers := G.Layers;
    Config.Population := 4; Config.Workers := 2; Config.Generations := 3;
    Config.EpochsPerGeneration := 1; Config.SamplesPerEpoch := 16;
    Config.WindowSize := G.WindowSize; Config.Mutation := 1; Config.TopologyMutation := True;
    P := TPopulation.Create(Data, Config);
    try
      P.Start; Started := GetTickCount64;
      repeat
        Sleep(25); S := P.Snapshot;
        if GetTickCount64 - Started > 90000 then begin P.RequestStop; raise Exception.Create('Stack population timeout'); end;
      until S.Finished;
      Check(S.ErrorText = '', 'stack population: ' + S.ErrorText);
      Check(S.CompletedJobs = S.TotalJobs, 'stack population completed');
      Changed := False;
      for I := 0 to High(S.Scores) do if not SameTopology(G, S.Scores[I].Genome) then Changed := True;
      Check(Changed, 'genetics changes stack topology');
      N := P.ChampionCopy;
      try Check(Assigned(N) and (N.Genome.Kind = nkStack), 'stack champion retained'); finally N.Free; end;
    finally P.Free; end;
    Config.TopologyMutation := False; Config.Generations := 2;
    P := TPopulation.Create(Data, Config);
    try
      P.Start; Started := GetTickCount64;
      repeat
        Sleep(25); S := P.Snapshot;
        if GetTickCount64 - Started > 90000 then begin P.RequestStop; raise Exception.Create('Locked stack timeout'); end;
      until S.Finished;
      Check(S.ErrorText = '', 'locked stack trains');
      Changed := False;
      for I := 0 to High(S.Scores) do if not SameTopology(G, S.Scores[I].Genome) then Changed := True;
      Check(not Changed, 'disabled topology mutation preserves every layer');
    finally P.Free; end;
  finally Data.Free; end;
end;

procedure TestStackGPU;
var N, Clone, Loaded: TNeuralNet; G: TGenome; X, BX, BY: TVector;
  I, K, C: Integer; Before, After, Expected: Double; Graph: TTopologyGraph;
begin
  for C := 0 to 3 do begin
    G := StackGenome(C, True); N := TNeuralNet.Create(G);
    try
      Graph := TTopologyGraph.Create(G);
      try Check(Graph.ParameterCount=Length(N.Weights),'CUDA graph matches actual parameter count'); finally Graph.Free; end;
      SetLength(X, G.WindowSize * FeatureCount);
      for I := 0 to High(X) do X[I] := Sin(I * 0.37) * 0.3;
      Before := Sqr(N.Predict(X) - 0.25);
      SetLength(BX, Length(X) * 8); SetLength(BY, 8);
      for K := 0 to 7 do begin
        BY[K] := 0.25; for I := 0 to High(X) do BX[K * Length(X) + I] := X[I];
      end;
      for I := 1 to 80 do N.TrainBatch(BX, BY, 8);
      After := Sqr(N.Predict(X) - 0.25);
      Check(After < Max(1e-6, Before * 0.1), 'CUDA stack learns: ' + TopologyText(G));
      Expected := N.Predict(X); Clone := N.Clone;
      try Check(Abs(Clone.Predict(X) - Expected) < 1e-6, 'CUDA graph clone'); finally Clone.Free; end;
      N.Save(TestDir + 'gpu-stack.rnn'); Loaded := TNeuralNet.Load(TestDir + 'gpu-stack.rnn');
      try Check(SameTopology(Loaded.Genome, G) and (Abs(Loaded.Predict(X) - Expected) < 1e-6), 'CUDA graph topology round trip');
      finally Loaded.Free; end;
    finally N.Free; end;
  end;
  TestStackPopulation(True);
end;

procedure TestTopologyGraph;
var G: TGenome; Graph: TTopologyGraph; Net: TNeuralNet;
  CaseIndex,I,HCount,CCount,Units,Inputs: Integer; RecLinks,CellLinks: Int64;
begin
  for CaseIndex := 0 to 6 do begin
    G := StackGenome(CaseIndex); Graph := TTopologyGraph.Create(G); Net := TNeuralNet.Create(G);
    try
      HCount := 0; CCount := 0; Units := 0; Inputs := 0; RecLinks := 0; CellLinks := 0;
      for I := 0 to High(Graph.Nodes) do case Graph.Nodes[I].Role of
        nrUnit: Inc(Units); nrPreviousH: Inc(HCount); nrPreviousC: Inc(CCount); nrInput: Inc(Inputs);
      end;
      for I := 0 to High(Graph.Groups) do with Graph.Groups[I] do begin
        if Role=lrRecurrent then Inc(RecLinks,Int64(SourceCount)*TargetCount);
        if Role=lrCell then begin Check(Diagonal,'LSTM memory is diagonal'); Inc(CellLinks,SourceCount); end;
      end;
      Check(Graph.ParameterCount=Length(Net.Weights),'graph matches actual model parameters');
      Check(Units=HiddenNeuronCount(G),'graph contains every hidden unit');
      Check(Inputs=Graph.InputCount,'graph input count');
      Check(CellLinks=CCount,'one memory edge per LSTM cell');
      Check((HCount=0)=(RecLinks=0),'recurrent edges exist exactly for recurrent layers');
      if CaseIndex=3 then Check((RecLinks=9) and (CCount=3),'LSTM full recurrent matrix and three memories');
    finally Graph.Free; Net.Free; end;
  end;
  G := StackGenome(0); G.Layers[0].Neurons := 31; G.Layers[1].Neurons := 17;
  Graph := TTopologyGraph.Create(G);
  try
    Check((Graph.UnitCount=48) and (Length(Graph.Nodes)=15+48+3+1),'no eight-neuron truncation');
    Check(Graph.LinkCount=15*31+31+31*17+17+17+1,'all feedforward and bias edges');
  finally Graph.Free; end;
  G := StackGenome(3); G.LayerCount := MaxHiddenLayers;
  for I := 0 to G.LayerCount-1 do begin G.Layers[I].Kind := lkLSTM; G.Layers[I].Neurons := 32; G.Layers[I].Activation := acTanh; end;
  Graph := TTopologyGraph.Create(G);
  try Check((Graph.UnitCount=1024) and (Graph.Genome.LayerCount=32),'full 32-layer topology retained'); finally Graph.Free; end;
end;

procedure TestPreferences;
var Name: string; A,B: TPreferenceStore; Lock: TFileStream; I: Integer; Files: TSearchRec;
begin
  Name := TestDir + 'locked-settings.ini';
  if FileExists(Name) then DeleteFile(Name);
  A := TPreferenceStore.Create(Name);
  try
    Check(A.Loaded,'new preference store opens');
    for I := 1 to 60 do A.Ini.WriteInteger('Topology','Unit'+IntToStr(I),I);
    A.Ini.WriteString('Unknown','Preserve','yes');
    Check(not FileExists(Name),'preference edits stay in memory until commit');
    Check(A.Save,'settings commit succeeds');
  finally A.Free; end;
  A := TPreferenceStore.Create(Name);
  try
    Check(A.Loaded and (A.Ini.ReadInteger('Topology','Unit60',0)=60),'settings complete round trip');
    Lock := TFileStream.Create(Name,fmOpenReadWrite or fmShareExclusive);
    try
      B := TPreferenceStore.Create(Name);
      try
        Check(not B.Loaded,'locked settings return fallback without exception');
        Check(B.Ini.ReadInteger('Topology','Unit60',99)=99,'locked settings use defaults');
        B.Ini.WriteInteger('Topology','Unit60',999);
        Check(not B.Save,'failed startup cannot overwrite original preferences');
      finally B.Free; end;
      A.Ini.WriteInteger('Topology','Unit60',777);
      Check(not A.Save,'locked commit leaves original file intact');
    finally Lock.Free; end;
    B := TPreferenceStore.Create(Name);
    try Check(B.Ini.ReadInteger('Topology','Unit60',0)=60,'failed commit preserves previous contents'); finally B.Free; end;
    Check(A.Save,'commit succeeds once lock is released');
  finally A.Free; end;
  A := TPreferenceStore.Create(Name);
  try Check((A.Ini.ReadInteger('Topology','Unit60',0)=777) and
    (A.Ini.ReadString('Unknown','Preserve','')='yes'),'retry preserves complete settings and unknown keys'); finally A.Free; end;
  I := FindFirst(Name + '.*.tmp',faAnyFile,Files);
  if I=0 then FindClose(Files);
  Check(I<>0,'no leftover settings transaction files');
end;

procedure TestReviewedIOAndInheritance;
var N, Child, Loaded: TNeuralNet; G: TGenome; X: TVector; I: Integer;
  Expected: Double; Name: string; Lock: TFileStream; Failed: Boolean;
  D: TMarketData;
begin
  G := SmallGenome(nkGRU); N := TNeuralNet.Create(G);
  try
    SetLength(X,G.WindowSize*FeatureCount);
    for I := 0 to High(X) do X[I] := Sin(I*0.2);
    for I := 1 to 30 do N.Train(X,0.27);
    Expected := N.Predict(X);
    G := N.Genome; G.Seed := 81; G.ParentID := G.ID; Inc(G.ID); Inc(G.Generation);
    Child := N.Descendant(G);
    try
      Check(Abs(Child.Predict(X)-Expected)<1e-14,'unchanged topology inherits learned weights despite new seed');
      Check((Child.Genome.ID=G.ID) and (Child.Velocity[0]=N.Velocity[0]),'descendant preserves lineage and optimizer');
      Child.Train(X,-0.5);
      Check(Abs(N.Predict(X)-Expected)<1e-14,'offspring training cannot modify parent');
    finally Child.Free; end;
    Inc(G.HiddenSize); Child := N.Descendant(G);
    try Check((Length(Child.Weights)<>Length(N.Weights)) and (Child.Genome.HiddenSize=G.HiddenSize),
      'changed architecture receives correctly shaped weights'); finally Child.Free; end;
    Name := TestDir+'atomic-model.rnn'; N.Save(Name);
    Lock := TFileStream.Create(Name,fmOpenRead or fmShareExclusive);
    try
      N.Train(X,0.9); Failed := False;
      try N.Save(Name); except on E: Exception do Failed := True; end;
      Check(Failed,'locked model replacement reports failure');
    finally Lock.Free; end;
    Loaded := TNeuralNet.Load(Name);
    try Check(Abs(Loaded.Predict(X)-Expected)<1e-14,'failed save retains complete previous model'); finally Loaded.Free; end;
    N.Save(Name); Loaded := TNeuralNet.Load(Name);
    try Check(Abs(Loaded.Predict(X)-N.Predict(X))<1e-14,'model replacement succeeds after lock release'); finally Loaded.Free; end;
  finally N.Free; end;
  Check(Abs(ParseStamp('2015.1.5 9:05:00.125')-(EncodeDate(2015,1,5)+EncodeTime(9,5,0,125)))<1e-10,
    'variable width market dates and fractional seconds');
  Check(Abs(ParseStamp('2015-01-05T09:05:00.125000+02:00')-ParseStamp('2015/01/05 7:05:00.125Z'))<1e-10,
    'ISO offset normalized to UTC without damaging fraction');
  Failed := False; try ParseStamp('2015-01-05 09:05:00garbage'); except Failed := True; end;
  Check(Failed,'timestamp trailing garbage rejected');
  Failed := False; try ParseStamp('2015-01-05 25:05:00'); except Failed := True; end;
  Check(Failed,'out of range timestamp rejected');
  Name := TestDir+'roundtrip.csv';
  { The earlier duplicate-time test intentionally damaged that CSV. }
  D := TMarketData.Create;
  try
    Name := TestDir+'bridge'+DirectorySeparator+'bars.csv';
    FileSetAttr(Name,faReadOnly);
    try
      Lock := TFileStream.Create(Name,fmOpenRead or fmShareDenyWrite);
      try D.LoadCSV(Name); Check(Length(D.Bars)=800,'read-only CSV can be read alongside another reader'); finally Lock.Free; end;
    finally FileSetAttr(Name,0); end;
  finally D.Free; end;
end;

procedure TestBinaryCheckpoints;
var G: TGenome; N, Loaded: TNeuralNet; X, W, M: TVector; I, J: Integer;
  Header: TMemoryStream; Stream: TFileStream; ByteValue: Byte; Failed: Boolean;
  Name: string; Started, Elapsed: QWord; Expected: Double;
begin
  SetLength(X, 3 * FeatureCount);
  for I := 0 to High(X) do X[I] := Sin(I*0.37+0.3)*0.5;
  for I := 0 to 1 do begin
    if I=0 then Name := 'legacy-gru-v1.rnn' else Name := 'legacy-stack-v2.rnn';
    N := TNeuralNet.Load('tests'+DirectorySeparator+'fixtures'+DirectorySeparator+Name);
    try
      Expected := N.Predict(X); N.Save(TestDir+'converted.rnn');
      Loaded := TNeuralNet.Load(TestDir+'converted.rnn');
      try
        Check((Abs(Expected-Loaded.Predict(X))<1e-14) and (N.Velocity[0]=Loaded.Velocity[0]),
          'legacy text model converts without changing prediction or momentum: '+Name);
      finally Loaded.Free; end;
    finally N.Free; end;
  end;
  G := StackGenome(0); G.WindowSize := 96; G.LayerCount := 4;
  for I := 0 to G.LayerCount-1 do begin G.Layers[I].Kind := lkDense; G.Layers[I].Neurons := 512; G.Layers[I].Activation := acTanh; end;
  N := TNeuralNet.Create(G); Header := TMemoryStream.Create;
  try
    Name := TestDir+'large-binary.rnn'; Started := GetTickCount64; N.Save(Name);
    Loaded := TNeuralNet.Load(Name); Elapsed := GetTickCount64-Started;
    try
      Check(Loaded.ParameterCount>1000000,'million-parameter checkpoint exercised');
      W := N.Weights; M := Loaded.Weights; Failed := False;
      for J := 0 to High(W) do if W[J]<>M[J] then Failed := True;
      Check(not Failed,'every large binary weight retained exactly');
    finally Loaded.Free; end;
    Stream := TFileStream.Create(Name,fmOpenRead);
    try
      Check(Stream.Size < Int64(N.ParameterCount)*16+65560,'binary size bounded by weights, momentum and small header');
      WriteLn('Binary checkpoint: ',N.ParameterCount,' parameters, ',Stream.Size,' bytes, save + load ',Elapsed,' ms');
    finally Stream.Free; end;
    Stream := TFileStream.Create(Name,fmOpenReadWrite);
    try Stream.Position := Stream.Size-1; Stream.ReadBuffer(ByteValue,1); ByteValue := ByteValue xor 1;
      Stream.Position := Stream.Size-1; Stream.WriteBuffer(ByteValue,1);
    finally Stream.Free; end;
    Failed := False; Loaded := nil;
    try Loaded := TNeuralNet.Load(Name); except on E: Exception do Failed := Pos('checksum',E.Message)>0; end;
    Loaded.Free; Check(Failed,'corrupted weight payload rejected by checksum');
    N.Save(Name); Stream := TFileStream.Create(Name,fmOpenReadWrite);
    try Stream.Size := Stream.Size-8; finally Stream.Free; end;
    Failed := False; Loaded := nil;
    try Loaded := TNeuralNet.Load(Name); except Failed := True; end;
    Loaded.Free; Check(Failed,'truncated binary checkpoint rejected before vector allocation');
    N.Save(Name); ReadCheckpoint(Name,Header,W,M); W[0] := Infinity; Failed := False;
    try WriteCheckpoint(Name,Header,W,M); except Failed := True; end;
    Check(Failed,'non-finite checkpoint values refused');
    Loaded := TNeuralNet.Load(Name);
    try Check(Loaded.Weights[0]=N.Weights[0],'invalid save preserves previous complete checkpoint'); finally Loaded.Free; end;
  finally N.Free; Header.Free; end;
end;

procedure TestBinaryGPU;
var G: TGenome; A,B: TLSTMModel; N,Loaded: TNeuralNet; X,W,Preview: TVector;
  I,J: Integer; P: Double; Failed: Boolean; Name: string; Started: QWord;
begin
  SetLength(X,3*FeatureCount);
  for I := 0 to High(X) do X[I] := Sin(I*0.1);
  for I := 0 to 3 do begin
    G := StackGenome(I); G.UseGPU := True;
    A := TLSTMModel.CreateTopology(G); B := TLSTMModel.CreateTopology(G);
    try
      W := A.Parameters; Preview := A.Parameters(7);
      Check((Length(W)=A.ParameterCount) and (Length(Preview)=7),'GPU binary count and partial preview');
      Failed := False;
      for J := 0 to High(Preview) do if Preview[J]<>W[J] then Failed := True;
      Check(not Failed,'GPU preview agrees with full parameter ordering');
      B.SetParameters(W); P := A.Predict(X);
      Check(Abs(B.Predict(X)-P)<1e-7,'GPU binary copy preserves prediction');
      B.SetState(A.StateText);
      Check(Abs(B.Predict(X)-P)<1e-7,'binary and legacy GPU state share parameter convention');
      W[High(W)] := Infinity; Failed := False;
      try B.SetParameters(W); except Failed := True; end;
      Check(Failed and (Abs(B.Predict(X)-P)<1e-7),'invalid GPU upload leaves model weights unchanged');
    finally A.Free; B.Free; end;
  end;
  for I := 0 to 1 do begin
    if I=0 then Name := 'legacy-lstm-v1.rnn' else Name := 'legacy-gpu-stack-v2.rnn';
    N := TNeuralNet.Load('tests'+DirectorySeparator+'fixtures'+DirectorySeparator+Name);
    try
      P := N.Predict(X); N.Save(TestDir+'gpu-converted.rnn'); Loaded := TNeuralNet.Load(TestDir+'gpu-converted.rnn');
      try Check(Abs(Loaded.Predict(X)-P)<1e-7,'legacy GPU checkpoint converts without changing prediction'); finally Loaded.Free; end;
    finally N.Free; end;
  end;
  G := StackGenome(3); G.Layers[0].Neurons := 256; G.UseGPU := True;
  A := TLSTMModel.CreateTopology(G);
  try
    Started := GetTickCount64; W := A.Parameters;
    if LSTMHasBinaryWeights then Name := 'binary' else Name := 'legacy fallback';
    WriteLn('GPU ',Name,' read: ',Length(W),' parameters in ',GetTickCount64-Started,' ms');
    Started := GetTickCount64; Name := A.StateText;
    WriteLn('GPU text export: ',Length(Name),' bytes in ',GetTickCount64-Started,' ms');
  finally A.Free; end;
end;

procedure TestValidationThreshold;
var D: TMarketData; N: TNeuralNet; First,Second: TThresholdSelection;
  G: TGenome; I,A,B,Trades,Side: Integer; X: TVector; Y,P,Equity,R: Double;
begin
  D := TMarketData.Create; N := nil;
  try
    D.MakeDemo(800,17); G := SmallGenome(nkBPN); N := TNeuralNet.Create(G);
    N.PriceScale := D.PriceScale; N.VolumeScale := D.VolumeScale; N.Horizon := 3;
    First := SelectValidationThreshold(N,D,2);
    for I := D.ValidationEnd+1 to High(D.Bars) do begin
      D.Bars[I].Open := D.Bars[I].Open*100;
      D.Bars[I].High := D.Bars[I].High*100;
      D.Bars[I].Low := D.Bars[I].Low*100;
      D.Bars[I].Close := D.Bars[I].Close*100;
      D.Bars[I].Volume := D.Bars[I].Volume+100000;
    end;
    Second := SelectValidationThreshold(N,D,2);
    Check((First.ThresholdBps=Second.ThresholdBps) and
      (First.ValidationNetPercent=Second.ValidationNetPercent) and (First.Trades=Second.Trades),
      'changing every holdout bar cannot influence validation threshold selection');
    Check((First.Candidates=17) and (First.Samples>0),'validation compares fixed grid plus flat candidate');
    D.Bounds(dsValidation,G.WindowSize,N.Horizon,A,B); I := A; Equity := 1; Trades := 0;
    while I<=B do begin
      D.Sample(I,G.WindowSize,N.Horizon,N.PriceScale,N.VolumeScale,X,Y);
      P := N.Predict(X)*N.PriceScale*10000; Side := 0;
      if Abs(P)>2+First.ThresholdBps then begin
        if P>0 then Side := 1 else Side := -1;
        R := D.Bars[I+N.Horizon].Close/D.Bars[I+1].Open-1;
        Equity := Equity + Equity*Side*R - Equity*2/10000;
        if Equity < 0 then Equity := 0;
        Inc(Trades);
      end;
      Inc(I,N.Horizon);
    end;
    Check((Abs(First.ValidationNetPercent-(Equity-1)*100)<1e-10) and (First.Trades=Trades),
      'selected validation threshold uses next-open execution and non-overlapping trades');
  finally N.Free; D.Free; end;
end;

procedure TestChampionRefinement;
var Data: TMarketData; Net, Best: TNeuralNet; Run: TPopulation; C: TRunConfig;
  G: TGenome; S: TRunSnapshot; X: TVector; Y, Before: Double; Started: QWord;
begin
  Data:=TMarketData.Create; Net:=nil;
  try
    Data.MakeDemo(800,17); G:=SmallGenome(nkRNN); Net:=TNeuralNet.Create(G);
    Net.PriceScale:=Data.PriceScale; Net.VolumeScale:=Data.VolumeScale;
    Data.Sample(100,G.WindowSize,1,Net.PriceScale,Net.VolumeScale,X,Y); Before:=Net.Predict(X);
    C:=DefaultRunConfig; C.ChampionPasses:=2;
    Run:=TPopulation.Create(Data,C,Net);
    try
      Run.Start; Started:=GetTickCount64;
      repeat
        Sleep(10); S:=Run.Snapshot;
        if GetTickCount64-Started>30000 then begin Run.RequestStop; raise Exception.Create('Refinement timeout'); end;
      until S.Finished;
      Best:=Run.ChampionCopy;
      try
        Check((S.ErrorText='') and (S.TotalJobs=0) and (S.RefinePass=2),'standalone champion refinement without a new population');
        Check((Best.Genome.ID=Net.Genome.ID) and (S.RefineCompleted=2) and
          (S.ChampionMetrics.MSE<=S.RefineBaselineMSE),'standalone refinement preserves identity and the best validation result');
        Check((Net.Predict(X)=Before) and (Net.FullTrainingPasses=0),'refinement works on a private clone');
      finally Best.Free; end;
    finally Run.Free; end;
    C.ChampionPasses:=100; Run:=TPopulation.Create(Data,C,Net);
    try
      Run.Start; Started:=GetTickCount64;
      repeat
        Sleep(1); S:=Run.Snapshot;
        if GetTickCount64-Started>30000 then begin Run.RequestStop; raise Exception.Create('Refinement start timeout'); end;
      until S.Refining or S.Finished;
      Run.TogglePause; Sleep(40); S:=Run.Snapshot;
      Check(S.Paused and S.Running,'complete champion pass can be paused');
      Run.RequestStop; Run.WaitFor; S:=Run.Snapshot;
      Check(S.Finished and not S.Running and not S.Paused and (S.ErrorText=''),'paused full refinement stops cleanly');
    finally Run.Free; end;
  finally Net.Free; Data.Free; end;
end;

procedure TestRefinementPreservesIncumbent;
var Data: TMarketData; Net, Best: TNeuralNet; Run: TPopulation;
  G: TGenome; C: TRunConfig; Before, After: TMetrics; S, Next: TRunSnapshot;
  W, Kept: TVector; I, Mode: Integer; Started: QWord;
begin
  for Mode := 0 to 1 do begin
    Data := TMarketData.Create; Net := nil; Run := nil; Best := nil;
    try
      Data.MakeDemo(800,17);
      for I := Data.TrainEnd+1 to High(Data.Bars) do begin
        Data.Bars[I].Open := 100; Data.Bars[I].High := 100;
        Data.Bars[I].Low := 100; Data.Bars[I].Close := 100;
      end;
      G := SmallGenome(nkBPN); G.WindowSize := 8; G.InputMode := TInputMode(Mode);
      Net := TNeuralNet.Create(G); Net.Horizon := 1;
      Net.TrainingSource := 'original training fixture';
      Net.PriceScale := Data.PriceScale; Net.VolumeScale := Data.VolumeScale;
      W := Net.Weights; FillChar(W[0], Length(W)*SizeOf(Double), 0);
      if Mode=1 then W[High(W)] := 0.5;
      Before := Evaluate(Net,Data,dsValidation,0);
      Check(Before.MSE=0,'flat validation fixture has an exact incumbent prediction');
      C := DefaultRunConfig; C.ChampionPasses := 2;
      Run := TPopulation.Create(Data,C,Net); Run.Start; Started := GetTickCount64;
      repeat
        Sleep(10); S := Run.Snapshot;
        if GetTickCount64-Started>30000 then begin Run.RequestStop; raise Exception.Create('Incumbent guard timeout'); end;
      until S.Finished;
      Best := Run.ChampionCopy; After := Evaluate(Best,Data,dsValidation,0);
      Check((S.ErrorText='') and (S.RefineCompleted=2) and (Length(S.ValidationHistory)=2),
        'both full passes are evaluated even when they worsen the incumbent');
      Check((S.ValidationHistory[0]>0) and (S.ValidationHistory[1]>0),
        'training really produced worse candidates in the regression fixture');
      Check((After.MSE=0) and (S.ChampionMetrics.MSE=0) and (S.RefineSelectedPass=0) and
        (Best.FullTrainingPasses=0),'worse refinement cannot replace a better pre-refinement champion');
      Kept := Best.Weights;
      Check(CompareMem(@W[0],@Kept[0],Length(W)*SizeOf(Double)), 'incumbent weights remain byte-identical after rejected passes');
      Check((Best.TrainingSource=Net.TrainingSource) and S.RefineBaselineReady,
        'rejected refinement preserves the original training source and records completed baseline validation');
      Check((S.TrainingWindows=QWord(2*S.RefineTotal)) and
        (S.ValidationWindows=QWord(3*Before.Count)), 'rejected passes still count every training and validation window');
      S.Messages[0] := 'caller change'; Sleep(20); Next := Run.Snapshot;
      Check((Length(Next.Messages)=3) and (Next.Messages[0]<>'caller change') and (Next.ElapsedMS=S.ElapsedMS),
        'run diagnostics are a private snapshot with a fixed completed duration');
    finally Best.Free; Run.Free; Net.Free; Data.Free; end;
  end;
end;

procedure TestProjectionAndBatch(GPU: Boolean; ModeInput: TInputMode = imReturns);
var Data: TMarketData; Net, Loaded: TNeuralNet; G: TGenome; K, I, J, CaseNumber: Integer;
  X, Batch, Expected, Actual, C, Smooth, Old, MA: TVector; Y, Error, Lo, Hi: Double;
  Rows, Decoded, Curves: TStringList; Line, Base: string; Mode: TProjectionMode;
begin
  Data := TMarketData.Create; Rows := TStringList.Create; Decoded := TStringList.Create; Curves := TStringList.Create;
  try
    Data.MakeDemo(800, 17);
    for K := 0 to 9 do begin
      if GPU and (K in [0,1,2,7,9]) then Continue;
      if K < 3 then G := SmallGenome(TNetKind(K)) else G := StackGenome(K - 3, GPU);
      if GPU then CaseNumber := K + 10 else CaseNumber := K;
      G.InputMode := ModeInput;
      G.Fourier := DefaultFourierConfig; G.Fourier.HistoryBars := 32; G.Fourier.Harmonics := 4;
      if ModeInput = imPriceWindow then Inc(CaseNumber,100);
      if ModeInput = imFourierQuality then Inc(CaseNumber,200);
      Net := TNeuralNet.Create(G);
      try
        Net.Horizon := 24; Net.PriceScale := Data.PriceScale; Net.VolumeScale := Data.VolumeScale;
        Net.FullTrainingSamples := 451; Net.FullTrainingPasses := 3;
        SetLength(Batch, 7 * G.WindowSize * InputFeatures(ModeInput)); SetLength(Expected, 7);
        Rows.Clear; Decoded.Clear;
        for I := 0 to 6 do begin
          Net.Sample(Data,50+I*73,X,Y);
          Move(X[0], Batch[I*Length(X)], Length(X)*SizeOf(Double));
          Expected[I] := Net.Predict(X); Line := RealText(Expected[I]);
          Decoded.Add(IntToStr(50+I*73)+';'+RealText(Net.OutputReturn(Data,50+I*73,Expected[I])));
          for J := 0 to High(X) do Line := Line + ';' + RealText(X[J]); Rows.Add(Line);
        end;
        Actual := Net.PredictBatch(Batch, 7); Error := 0;
        for I := 0 to 6 do Error := Max(Error, Abs(Actual[I]-Expected[I]));
        if GPU then Check(Error<1e-5,'GPU batch/scalar parity '+IntToStr(K))
        else Check(Error<1e-12,'CPU batch/scalar parity '+IntToStr(K));
        Base := TestDir + 'portable-' + IntToStr(CaseNumber);
        ExportMT5(Net, Base+'.mqh', pmEMA, 20, True); Rows.SaveToFile(Base+'.csv'); Decoded.SaveToFile(Base+'.decoded.csv');
        ExportMT5(Net, Base+'.mq5', pmEMA, 20);
        if (ModeInput=imFourierQuality) and (K=0) then begin
          Curves.Clear;
          for I := 0 to 6 do for Mode := pmPrice to pmEMA do begin
            C := ProjectFourier(Data,50+I*73,Net.Horizon,20,G.Fourier,Mode);
            Line := IntToStr(50+I*73)+';'+IntToStr(Ord(Mode));
            for J := 0 to High(C) do Line := Line+';'+RealText(C[J]);
            Curves.Add(Line);
          end;
          Curves.SaveToFile(Base+'.curve.csv');
        end;
        Net.Save(Base+'.rnn'); Loaded := TNeuralNet.Load(Base+'.rnn');
        try Check((Loaded.FullTrainingPasses=3) and (Loaded.FullTrainingSamples=451),'complete training provenance round-trip');
        finally Loaded.Free; end;
      finally Net.Free; end;
    end;
    if GPU or (ModeInput<>imReturns) then Exit;
    for I := 0 to High(Data.Bars) do Data.Bars[I].Close := I+1;
    for Mode := pmSMA to pmEMA do begin
      C := ProjectCurve(Data.Bars, 7, 12, 3, Mode, 0);
      MA := MovingAverage(Data.Bars, 7, 3, Mode);
      Check(Abs(C[0]-MA[7])<1e-12,'MA projection joins the actual moving average');
      for I := 8 to High(Data.Bars) do Data.Bars[I].Close := 1e6;
      Old := ProjectCurve(Data.Bars, 7, 12, 3, Mode, 0);
      Error := 0; for I := 0 to High(C) do Error := Max(Error, Abs(C[I]-Old[I]));
      Check(Error=0,'MA projection never reads future historical closes');
      if Mode=pmSMA then Check((Abs(C[1]-23/3)<1e-12) and (C[3]=8) and (C[12]=8),'SMA rolls from observed to projected prices');
      if Mode=pmEMA then Check(Abs(C[1]-(8+C[0])/2)<1e-12,'EMA recurrence');
    end;
    C := ProjectCurve(Data.Bars, 7, 24, 20, pmEMA, 0);
    Check(Length(C)=0,'MA requires enough observed warmup bars');
    SetLength(C,5); C[0]:=10; C[1]:=15; C[2]:=14; C[3]:=14; C[4]:=9;
    Smooth:=SmoothCurve(C); Error:=0;
    for I:=0 to 3 do begin
      Lo:=Min(C[I],C[I+1]); Hi:=Max(C[I],C[I+1]);
      for J:=0 to 8 do Error:=Max(Error,Max(Lo-Smooth[I*8+J],Smooth[I*8+J]-Hi));
    end;
    Check((Length(Smooth)=33) and (Smooth[0]=10) and (Smooth[32]=9) and (Error<1e-12),'smooth interpolation preserves knots and does not overshoot');
  finally Curves.Free; Decoded.Free; Rows.Free; Data.Free; end;
end;

procedure TestHoldoutPrecision;
var D: TMarketData; Net: TNeuralNet; G: TGenome; Report: TBacktest;
  Rows, Fields: TStringList; I, Side: Integer;
  Balance, Profit, Fee, MaxError: Double;
begin
  D := TMarketData.Create; Rows := TStringList.Create; Fields := TStringList.Create; Net := nil;
  try
    D.MakeDemo(800,17); G := SmallGenome(nkBPN); Net := TNeuralNet.Create(G);
    Net.PriceScale := D.PriceScale; Net.VolumeScale := D.VolumeScale; Net.Horizon := 3;
    for I := 0 to High(Net.Weights) do Net.Weights[I] := 0;
    Fields.StrictDelimiter := True; Fields.Delimiter := ';';
    for Side := -1 to 1 do if Side <> 0 then begin
      Net.Weights[High(Net.Weights)] := Side * 2;
      Report := RunHoldout(Net,D,2,0,Rows); Balance := 10000; MaxError := 0;
      for I := 1 to Rows.Count - 1 do begin
        Fields.DelimitedText := Rows[I];
        Profit := Balance * StrToInt(Fields[5]) * (ReadReal(Fields[7])/ReadReal(Fields[6])-1);
        Fee := Balance * ReadReal(Fields[8])/10000;
        Balance := Balance + Profit - Fee;
        if Balance < 0 then Balance := 0;
        MaxError := Max(MaxError,Abs(Report.Equity[I-1]-Balance));
      end;
      Check((Report.Trades=Rows.Count-1) and (Report.Trades>30), 'precision fixture executes long or short trades');
      Check(MaxError<1e-8, 'holdout equity matches a Double cash ledger at every trade');
    end;
  finally Net.Free; Fields.Free; Rows.Free; D.Free; end;
end;

procedure TestSlidingWindows;
var D: TMarketData; X, Changed, Shifted: TVector; S, NextScale: TWindowScale;
  I,J,A,B: Integer; Y, Y2, Error, Price, MSE, Base: Double; Bad: Boolean;
  N, Loaded: TNeuralNet; G: TGenome; Metrics: TMetrics; Rows: TStringList;
  C: TRunConfig; Run: TPopulation; Snapshot: TRunSnapshot; Started: QWord;
begin
  D := TMarketData.Create; N := nil; Loaded := nil; Rows := TStringList.Create;
  try
    D.MakeDemo(800,17);
    for I := 0 to High(D.Bars) do with D.Bars[I] do
      Rows.Add(RealText(Open)+';'+RealText(High)+';'+RealText(Low)+';'+RealText(Close)+';'+
        RealText(Volume)+';'+IntToStr(HourOf(Time)*60+MinuteOf(Time))+';'+IntToStr(DayOfWeek(Time)-1));
    Rows.SaveToFile(TestDir+'feature-bars.csv'); Rows.Clear;
    D.SampleWindow(300,250,13,X,Y); S := D.WindowScale(300,250);
    Check((Length(X)=2250) and (S.First=51) and (S.Last=300),'250-bar OHLC window contains exactly 2250 causal features');
    Price := (D.Bars[313].Open+D.Bars[313].High+D.Bars[313].Low+D.Bars[313].Close)/4;
    Check(Abs(S.Low+Y*S.Span-Price)<1e-12,'window target is the future OHLC4 at the requested horizon');
    Check(Abs(D.WindowOutputReturn(300,250,Y)-Ln(Price/D.Bars[300].Close))<1e-12,'target decoder returns the OHLC4 log change');
    D.SampleWindow(301,250,13,Shifted,Y2); NextScale := D.WindowScale(301,250); Error := 0;
    for I := 0 to 248 do for J := 0 to 3 do Error := Max(Error,
      Abs(S.Low+X[(I+1)*9+J]*S.Span-NextScale.Low-Shifted[I*9+J]*NextScale.Span));
    Check(Error<1e-12,'one step drops exactly the oldest bar and adds exactly the next bar');
    for I := 301 to High(D.Bars) do begin
      D.Bars[I].Open := D.Bars[I].Open*10; D.Bars[I].High := D.Bars[I].High*10;
      D.Bars[I].Low := D.Bars[I].Low*10; D.Bars[I].Close := D.Bars[I].Close*10; D.Bars[I].Volume := 1e9;
    end;
    D.SampleWindow(300,250,13,Changed,Y2); Error := 0;
    for I := 0 to High(X) do Error := Max(Error,Abs(X[I]-Changed[I]));
    Check((Error=0) and (Y2>1),'future prices and volumes never change input scaling; targets are not clipped');
    D.Bars[0].High := 1e12; D.Bars[0].Volume := 1e12;
    D.SampleWindow(300,250,13,Changed,Y2); Error := 0;
    for I := 0 to High(X) do Error := Max(Error,Abs(X[I]-Changed[I]));
    Check(Error=0,'bars before the input window do not alter its normalization');
    Bad := False; try D.SampleWindow(248,250,13,X,Y); except Bad := True; end;
    Check(Bad,'incomplete sliding windows are rejected before indexing');
    for I := 0 to 9 do begin
      D.Bars[I].Open := 100; D.Bars[I].High := 100; D.Bars[I].Low := 100; D.Bars[I].Close := 100; D.Bars[I].Volume := 0;
    end;
    D.SampleWindow(9,10,1,X,Y); Bad := False;
    for I := 0 to High(X) do if not Finite(X[I]) then Bad := True;
    Check(not Bad,'flat prices and zero volume yield finite window inputs');
    D.MakeDemo(800,17); G := SmallGenome(nkBPN); G.InputMode := imPriceWindow; G.WindowSize := 8;
    N := TNeuralNet.Create(G); N.PriceScale := D.PriceScale; N.VolumeScale := D.VolumeScale; N.Horizon := 4;
    N.Sample(D,High(D.Bars),X,Y); Check((Length(X)=72) and (Y=0),'live window works without a future target');
    Metrics := Evaluate(N,D,dsTest,0); D.Bounds(dsTest,G.WindowSize,N.Horizon,A,B); MSE := 0; Base := 0;
    for I := A to B do begin
      N.Sample(D,I,X,Y); Price := N.OutputReturn(D,I,N.Predict(X))/N.PriceScale; Y := N.OutputReturn(D,I,Y)/N.PriceScale;
      MSE := MSE+Sqr(Price-Y); Base := Base+Sqr(Y);
    end;
    Check((Abs(Metrics.MSE-MSE/(B-A+1))<1e-10) and (Abs(Metrics.BaselineMSE-Base/(B-A+1))<1e-10),
      'validation compares decoded returns in common units across different window scales');
    RunHoldout(N,D,2,3,Rows);
    Check((Rows.Count>1) and (Pos(';input_mode;window_bars;horizon_bars;threshold_bps;model_id',Rows[0])>0)
      and (Pos(';1;8;4;'+RealText(3)+';',Rows[1])>0),
      'holdout CSV identifies input encoding, window, horizon and fixed threshold');
    N.Save(TestDir+'window-model.rnn'); Loaded := TNeuralNet.Load(TestDir+'window-model.rnn');
    Check((Loaded.Genome.InputMode=imPriceWindow) and (Abs(N.Predict(X)-Loaded.Predict(X))<1e-12),'checkpoint preserves OHLC encoding and target');
    C := DefaultRunConfig; C.Population := 2; C.Workers := 2; C.Generations := 1; C.EpochsPerGeneration := 2;
    C.SamplesPerEpoch := 16; C.WindowSize := 8; C.HiddenSize := 4; C.Horizon := 4; C.TopologyMutation := False; C.ChampionPasses := 0;
    Run := TPopulation.Create(D,C);
    try
      Run.Start; Started := GetTickCount64;
      repeat Sleep(20); Snapshot := Run.Snapshot;
        if GetTickCount64-Started>30000 then begin Run.RequestStop; raise Exception.Create('Window traversal timeout'); end;
      until Snapshot.Finished;
      Check(Snapshot.ErrorText='','sequential window population: '+Snapshot.ErrorText);
      Check((Snapshot.WindowOrigin=24) and (Length(Snapshot.WindowInputs)=72),'successive epochs continue the chronological input window');
      Check((Snapshot.WindowOrigin+Snapshot.WindowHorizon<=D.TrainEnd) and (Snapshot.WindowModelID=1),'training visualization contains only training targets of the identified worker');
    finally Run.Free; end;
    D.MakeDemo(2000,17); G.WindowSize := MaxWindowSize; FreeAndNil(N); N := TNeuralNet.Create(G);
    N.Sample(D,1500,X,Y); Check((Length(X)=MaxWindowSize*9) and Finite(N.Predict(X)),'1024-bar window is supported');
  finally Rows.Free; Loaded.Free; N.Free; D.Free; end;
end;

procedure TestFourierQuality;
var D: TMarketData; C, Resolved: TFourierConfig; G: TGenome; N, Loaded, Best: TNeuralNet;
  F, Changed: TFourierFit; Values, X, X2, Curve, Dense: TVector; I, J, A, B: Integer;
  Y, Y2, Q, Error, Actual, MSE, Base: Double; Metrics: TMetrics; Rows: TStringList;
  Config: TRunConfig; Run: TPopulation; S: TRunSnapshot; Started: QWord; Bad: Boolean; Report: TBacktest;
begin
  C := DefaultFourierConfig; C.HistoryBars := 128; C.Harmonics := 8; C.WeightMode := 0;
  C.WindowMultiplier := 10; Resolved := ResolveFourier(C,16);
  Check(Resolved.HistoryBars=160,'FT context supports ten NN windows, resolved once'); C.WindowMultiplier := 0;
  SetLength(Values,128);
  for I := 0 to High(Values) do Values[I] := 100+2*Sin(2*Pi*I/24+0.4);
  F := FitFourier(Values,1,16,C); Error := 0;
  for I := 1 to 16 do Error := Error+Sqr(F.Future[I]-(100+2*Sin(-2*Pi*I/24+0.4)))/16;
  Check(Sqrt(Error)<0.2,'harmonic extraction extrapolates an independently specified sine wave');
  Dense := FourierSegment(F,0,-0.125,129); Error := 0;
  for I := 0 to High(Dense) do Error := Max(Error,Abs(Dense[I]-FourierValue(F,-I/8)));
  Check(Error<1e-10,'dense FT curve evaluates actual harmonics at fractional candle positions');
  for I := 0 to High(Values) do Values[I] := 42;
  F := FitFourier(Values,1,16,C);
  Check((Length(F.Frequency)=0) and (F.Future[16]=42) and (F.FitRMSE=0),'constant market yields a finite constant FT without artificial oscillations');
  D := TMarketData.Create; N := nil; Loaded := nil; Rows := TStringList.Create;
  try
    D.MakeDemo(800,17); G := SmallGenome(nkRNN); G.WindowSize := 8; G.InputMode := imFourierQuality; G.Fourier := C;
    N := TNeuralNet.Create(G); N.Horizon := 10; N.QualityBaseline := 0.37;
    N.Sample(D,300,X,Y); F := D.FourierAt(300,10,C); Error := 0;
    for I := 1 to 10 do begin
      with D.Bars[300+I] do Actual := (Open+High+Low+Close)/4;
      Error := Error+Sqr(F.Future[I]-Actual)/10;
    end;
    Q := 1/(1+Error/Sqr(F.Scale*C.ToleranceATR));
    Check((Length(X)=8*16) and (Abs(QualityScore(Y)-Q)<1e-10),'NN target is the quality of the WHOLE FT curve, normalized by past ATR');
    for I := 301 to High(D.Bars) do with D.Bars[I] do begin Open:=Open*2; High:=High*2; Low:=Low*2; Close:=Close*2; Volume:=1e9; end;
    D.InvalidateFourier; N.Sample(D,300,X2,Y2); Changed := D.FourierAt(300,10,C); Error := 0;
    for I := 0 to High(X) do Error := Max(Error,Abs(X[I]-X2[I]));
    Check((Error=0) and (Abs(Y-Y2)>0.1),'future changes alter only the label, never NN inputs or their scaling');
    Check(Changed.Future[10]=F.Future[10],'future changes never alter Fourier extrapolation');
    D.Bars[190].High := D.Bars[190].High*1.1; D.InvalidateFourier; Changed := D.FourierAt(300,10,C);
    Check(Abs(Changed.Future[10]-F.Future[10])>1e-10,'FT really reads history much longer than the eight-bar NN window');
    Curve := ProjectFourier(D,300,10,20,C,pmPrice);
    for I := 0 to High(N.Weights) do N.Weights[I] := N.Weights[I]+0.1;
    Dense := ProjectFourier(D,300,10,20,C,pmPrice); Error := 0;
    for I := 0 to High(Curve) do Error := Max(Error,Abs(Curve[I]-Dense[I]));
    Check(Error=0,'NN weights and quality cannot flatten or rescale the FT curve');
    N.Sample(D,High(D.Bars),X,Y); Check((Y=0) and Finite(N.Predict(X)),'live quality inference needs no future labels');
    F := D.FourierAt(High(D.Bars),10,C);
    with D.Bars[High(D.Bars)] do begin Close := Close*1.005; High := Max(High,Close); end;
    N.Sample(D,High(D.Bars),X2,Y2); Changed := D.FourierAt(High(D.Bars),10,C); Error := 0;
    for I := 0 to High(X) do Error := Max(Error,Abs(X[I]-X2[I]));
    Check((Error>1e-8) and (Abs(F.Future[10]-Changed.Future[10])>1e-8),'forming-bar ticks invalidate the FT calculation without stale cached predictions');
    X := X2;
    N.Save(TestDir+'fourier-model.rnn'); Loaded := TNeuralNet.Load(TestDir+'fourier-model.rnn');
    Check((Loaded.Genome.InputMode=imFourierQuality) and (Loaded.Genome.Fourier.HistoryBars=128) and
      (Abs(Loaded.QualityBaseline-0.37)<1e-14) and (Abs(Loaded.Predict(X)-N.Predict(X))<1e-12),'checkpoint preserves FT settings, quality baseline and prediction');
    Bad := False; try N.Sample(D,100,X,Y); except Bad := True; end;
    Check(Bad,'insufficient FT context is rejected before accessing bars');
    D.MakeDemo(800,17); N.Bounds(D,dsTest,A,B); Metrics := Evaluate(N,D,dsTest,0); MSE := 0; Base := 0;
    for I := A to B do begin
      N.Sample(D,I,X,Y); Q := QualityScore(Y); MSE := MSE+Sqr(QualityScore(N.Predict(X))-Q); Base := Base+Sqr(Q-0.37);
    end;
    Check((Abs(Metrics.MSE-MSE/(B-A+1))<1e-12) and (Abs(Metrics.BaselineMSE-Base/(B-A+1))<1e-12),
      'FT validation measures quality, not price, against the saved TRAIN-only mean');
    N.Genome.Fourier.AcceptQuality := 1; Report := RunHoldout(N,D,2,0,Rows);
    Check(Pos('nn_ft_quality;actual_ft_quality',Rows[0])>0,'holdout exposes quality predictions and labels separately from FT returns');
    Check((Report.Trades=0) and (Report.NetPercent=0),'rejecting all qualities leaves trading signals flat');
    Config := DefaultRunConfig; Config.Population:=2; Config.Workers:=2; Config.Generations:=1;
    Config.EpochsPerGeneration:=1; Config.SamplesPerEpoch:=32; Config.WindowSize:=8; Config.HiddenSize:=4;
    Config.Horizon:=10; Config.ChampionPasses:=1; Config.InputMode:=imFourierQuality; Config.Fourier:=C;
    Config.TopologyMutation:=False; Run := TPopulation.Create(D,Config); Best := nil;
    try
      Run.Start; Started := GetTickCount64;
      repeat Sleep(20); S := Run.Snapshot;
        if GetTickCount64-Started>60000 then begin Run.RequestStop; raise Exception.Create('Fourier population timeout'); end;
      until S.Finished;
      Check(S.ErrorText='','parallel FT quality population and full refinement: '+S.ErrorText);
      Best := Run.ChampionCopy; Check(Assigned(Best),'FT training produces a champion');
      D.ForecastBounds(dsTrain,8,10,128,A,B); Base := 0;
      for J := A to B do begin F := D.FourierAt(J,10,C); Base := Base+QualityScore(QualityLogit(D.FourierQuality(J,10,F,C.ToleranceATR))); end;
      Check(Abs(Best.QualityBaseline-Base/(B-A+1))<1e-12,'parallel workers share the exact train-only quality baseline');
      Check((S.WindowMode=imFourierQuality) and (S.WindowOrigin+S.WindowHorizon<=D.TrainEnd),'training preview is a causal FT quality sample');
      Check(S.RefineCompleted=1,'FT champion completes full sliding-window training pass');
    finally Best.Free; Run.Free; end;
  finally Rows.Free; Loaded.Free; N.Free; D.Free; end;
end;

begin
  try
    TestDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'test-data' + DirectorySeparator;
    ForceDirectories(TestDir);
    TestGradients; TestGradients(imPriceWindow); TestGradients(imFourierQuality);
    TestDataAndPersistence;
    TestPopulation;
    TestBridge;
    TestHST;
    TestStackCPU; TestStackCPU(imPriceWindow); TestStackCPU(imFourierQuality);
    TestStackPopulation(False);
    TestTopologyGraph;
    TestPreferences;
    TestReviewedIOAndInheritance;
    TestBinaryCheckpoints;
    TestValidationThreshold;
    TestHoldoutPrecision;
    TestSlidingWindows;
    TestFourierQuality;
    TestProjectionAndBatch(False); TestProjectionAndBatch(False,imPriceWindow);
    TestProjectionAndBatch(False,imFourierQuality);
    TestChampionRefinement;
    TestRefinementPreservesIncumbent;
    if FindCmdLineSwitch('gpu') or FindCmdLineSwitch('-gpu') then begin
      if FindCmdLineSwitch('require-binary') or FindCmdLineSwitch('-require-binary') then
        Check(LSTMHasBinaryWeights,'binary GPU extension is loaded');
      TestGPU; TestGPU(imPriceWindow); TestGPU(imFourierQuality); TestStackGPU; TestBinaryGPU;
      TestProjectionAndBatch(True); TestProjectionAndBatch(True,imPriceWindow);
      TestProjectionAndBatch(True,imFourierQuality);
    end;
    WriteLn('PASS: ', Passed, ' checks');
  except on E: Exception do begin WriteLn(E.ClassName, ': ', E.Message); Halt(1); end; end;
end.
