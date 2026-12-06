unit rf_population;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, SyncObjs, rf_types, rf_data, rf_network, rf_fourier;

type
  TPopulation = class;
  TTrainWorker = class(TThread)
  private
    FOwner: TPopulation;
    FIndex: Integer;
  protected
    procedure Execute; override;
  public
    Loss: Double;
    Metrics: TMetrics;
    TrainingWindows: QWord;
    ErrorText: string;
    constructor Create(AOwner: TPopulation; AIndex: Integer);
  end;
  TPopulation = class(TThread)
  private
    FData: TMarketData;
    FConfig: TRunConfig;
    FLock: TCriticalSection;
    FStop, FPaused: Boolean;
    FNets: array of TNeuralNet;
    FRngs: array of TRandomStream;
    FChampion: TNeuralNet;
    FBest: Double;
    FSnapshot: TRunSnapshot;
    FNextID, FCommonWindow: Integer;
    FStartedAt, FFinishedAt: QWord;
    FCursors: array of Integer;
    procedure AppendMessage(const MessageText: string);
    procedure PublishWindow(Net: TNeuralNet; Origin: Integer; const X: TVector; Target: Double);
    procedure CreatePopulation;
    procedure ChangeArchitecture(var G: TGenome; R: TRandomStream);
    procedure Breed;
    procedure PublishEpoch;
    procedure RefineChampion;
    procedure PrepareFourier;
    function ContinueWork: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(AData: TMarketData; const Config: TRunConfig; InitialChampion: TNeuralNet = nil);
    destructor Destroy; override;
    procedure RequestStop;
    procedure TogglePause;
    function Snapshot: TRunSnapshot;
    function ChampionCopy: TNeuralNet;
  end;

implementation

constructor TTrainWorker.Create(AOwner: TPopulation; AIndex: Integer);
begin
  inherited Create(True); FreeOnTerminate := False;
  FOwner := AOwner; FIndex := AIndex;
end;

procedure TTrainWorker.Execute;
var Net: TNeuralNet; A, B, I, N, Index, J, Width, Count: Integer;
  X, BatchX, BatchY: TVector; Y: Double;
begin
  try
    SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
    Net := FOwner.FNets[FIndex];
    Net.Bounds(FOwner.FData,dsTrain,A,B);
    Loss := 0; N := 0; Width := Net.Genome.WindowSize * InputFeatures(Net.Genome.InputMode);
    while N < FOwner.FConfig.SamplesPerEpoch do begin
      Count := Min(Net.BatchCapacity, FOwner.FConfig.SamplesPerEpoch - N);
      SetLength(BatchX, Count * Width); SetLength(BatchY, Count);
      for I := 0 to Count - 1 do begin
        if not FOwner.ContinueWork then Exit;
        if Net.Genome.InputMode <> imReturns then begin
          Index := A + FOwner.FCursors[FIndex] mod (B - A + 1);
          FOwner.FCursors[FIndex] := (FOwner.FCursors[FIndex] + 1) mod (B - A + 1);
        end else Index := A + FOwner.FRngs[FIndex].Pick(B - A + 1);
        Net.Sample(FOwner.FData, Index, X, Y);
        if (FIndex = 0) and (I mod 16 = 0) then FOwner.PublishWindow(Net, Index, X, Y);
        if Net.IsGPU then begin
          Move(X[0], BatchX[I * Width], Width * SizeOf(Double)); BatchY[I] := Y;
        end else begin Loss := Loss + Net.Train(X, Y); Inc(TrainingWindows); end;
      end;
      if Net.IsGPU then begin
        Loss := Loss + Net.TrainBatch(BatchX, BatchY, Count) * Count; Inc(TrainingWindows, Count);
      end;
      Inc(N, Count);
    end;
    if N > 0 then Loss := Loss / N;
    Metrics := Evaluate(Net, FOwner.FData, dsValidation, 0, FOwner.FCommonWindow, @FOwner.ContinueWork);
  except on E: Exception do ErrorText := E.Message; end;
end;

procedure TPopulation.AppendMessage(const MessageText: string);
var N: Integer;
begin
  { Volajici drzi FLock. Zpravy se neztraceji mezi dvema prekreslenimi okna. }
  N := Length(FSnapshot.Messages); SetLength(FSnapshot.Messages, N + 1);
  FSnapshot.Messages[N] := FormatDateTime('hh:nn:ss', Now) + '  ' + MessageText;
end;

procedure TPopulation.PublishWindow(Net: TNeuralNet; Origin: Integer; const X: TVector; Target: Double);
var Prediction, Actual, Raw: Double;
begin
  { Nejdriv odhad, pak uceni. Jinak by nam graf gratuloval k opisovani. }
  Raw := Net.Predict(X); Prediction := Net.OutputReturn(FData, Origin, Raw);
  Actual := Net.TargetReturn(FData, Origin, Target);
  FLock.Acquire;
  try
    FSnapshot.WindowOrigin := Origin; FSnapshot.WindowSize := Net.Genome.WindowSize;
    FSnapshot.WindowHorizon := Net.Horizon; FSnapshot.WindowModelID := Net.Genome.ID;
    FSnapshot.WindowMode := Net.Genome.InputMode;
    FSnapshot.WindowFourier := Net.Genome.Fourier;
    FSnapshot.WindowQuality := QualityScore(Raw); FSnapshot.WindowActualQuality := QualityScore(Target);
    FSnapshot.WindowInputs := Copy(X, 0, Length(X));
    FSnapshot.WindowPrediction := FData.Bars[Origin].Close * Exp(Clamp(Prediction, -20, 20));
    FSnapshot.WindowTarget := FData.Bars[Origin].Close * Exp(Clamp(Actual, -20, 20));
  finally FLock.Release; end;
end;

constructor TPopulation.Create(AData: TMarketData; const Config: TRunConfig; InitialChampion: TNeuralNet);
var A, B, History: Integer;
begin
  inherited Create(True); FreeOnTerminate := False;
  FLock := TCriticalSection.Create;
  FData := AData; FConfig := Config; FBest := 1e100; FNextID := 1;
  if (Config.Population < 2) or (Config.Population > MaxPopulation) or
    (Config.Workers < 1) or (Config.Workers > 16) or
    (Config.Generations < 1) or (Config.Generations > 200) or
    (Config.EpochsPerGeneration < 1) or (Config.EpochsPerGeneration > 50) or
    (Config.SamplesPerEpoch < 16) or (Config.SamplesPerEpoch > 4096) or
    (Config.ChampionPasses < 0) or (Config.ChampionPasses > 100) or
    ((not Assigned(InitialChampion)) and ((Config.WindowSize < 4) or (Config.WindowSize > MaxWindowSize))) or
    ((not Config.CustomTopology) and ((Config.HiddenSize < 4) or (Config.HiddenSize > 48))) or
    (Config.Horizon < 1) or (Config.Horizon > 256) or
    (Config.Rate <= 0) or (Config.Rate > 0.02) or
    (Config.Mutation < 0) or (Config.Mutation > 1) or
    (Config.Family < 0) or (Config.Family > 5) then
    raise Exception.Create('Invalid experiment settings');
  FCommonWindow := Min(MaxWindowSize, Config.WindowSize + 8);
  if not Config.TopologyMutation then FCommonWindow := Config.WindowSize;
  if Assigned(InitialChampion) then begin
    FConfig.Horizon := InitialChampion.Horizon; FCommonWindow := InitialChampion.Genome.WindowSize;
    FConfig.InputMode := InitialChampion.Genome.InputMode; FConfig.Fourier := InitialChampion.Genome.Fourier;
    FConfig.Generations := 0;
  end else if FConfig.InputMode = imFourierQuality then FConfig.Fourier := ResolveFourier(Config.Fourier,Config.WindowSize);
  History := FCommonWindow;
  if FConfig.InputMode = imFourierQuality then History := Max(History,FConfig.Fourier.HistoryBars);
  FData.ForecastBounds(dsTrain,FCommonWindow,FConfig.Horizon,History,A,B);
  FData.ForecastBounds(dsValidation,FCommonWindow,FConfig.Horizon,History,A,B);
  FData.ForecastBounds(dsTest,FCommonWindow,FConfig.Horizon,History,A,B);
  FSnapshot.WindowOrigin := -1; FSnapshot.Running := True;
  FSnapshot.TotalJobs := Config.Population * Config.Generations * Config.EpochsPerGeneration;
  FSnapshot.MessageText := 'Preparing population';
  if Assigned(InitialChampion) then begin
    FChampion := InitialChampion.Clone;
    FSnapshot.Champion := FChampion.Genome; FSnapshot.TotalJobs := 0;
    FSnapshot.MessageText := 'Šampión / příprava úplného tréninku';
  end else CreatePopulation;
end;

destructor TPopulation.Destroy;
var I: Integer;
begin
  { Zadny Synchronize: hlavni vlakno smi pri zavirani cekat bez male obcanske valky. }
  RequestStop;
  if not Suspended then WaitFor;
  for I := 0 to High(FNets) do FNets[I].Free;
  for I := 0 to High(FRngs) do FRngs[I].Free;
  FChampion.Free; FLock.Free;
  inherited Destroy;
end;

procedure TPopulation.CreatePopulation;
var R: TRandomStream; G: TGenome; I: Integer;
begin
  R := TRandomStream.Create(FConfig.Seed);
  try
    { T. B.: Na remind.cz pripominam schuzky. Tady se snazim pripomenout siti vcerejsek. }
    SetLength(FNets, FConfig.Population); SetLength(FRngs, FConfig.Population);
    SetLength(FSnapshot.Scores, FConfig.Population); SetLength(FCursors, FConfig.Population);
    for I := 0 to High(FNets) do begin
      FillChar(G, SizeOf(G), 0);
      G.InputMode := FConfig.InputMode;
      G.Fourier := FConfig.Fourier;
      G.ID := FNextID; Inc(FNextID); G.ParentID := 0; G.Generation := 1;
      if FConfig.Family = 0 then G.Kind := TNetKind(I mod 3)
      else if FConfig.Family = 5 then G.Kind := TNetKind(I mod 4)
      else G.Kind := TNetKind(FConfig.Family - 1);
      G.WindowSize := Max(4, Min(MaxWindowSize, FConfig.WindowSize + (R.Pick(5) - 2) * 2));
      G.HiddenSize := Max(4, Min(64, FConfig.HiddenSize + (R.Pick(5) - 2) * 2));
      G.Rate := Clamp(FConfig.Rate * Exp((R.Uniform - 0.5) * 0.7), 0.00005, 0.02);
      G.Momentum := 0.80 + R.Uniform * 0.12;
      G.Seed := FConfig.Seed + I * 7919;
      if not FConfig.TopologyMutation then begin G.WindowSize := FConfig.WindowSize; G.HiddenSize := FConfig.HiddenSize; end;
      if FConfig.CustomTopology then begin
        G.Kind := nkStack; G.LayerCount := FConfig.LayerCount; G.Layers := FConfig.Layers;
        G.UseGPU := FConfig.TopologyGPU; G.WindowSize := FConfig.WindowSize;
        ValidateTopology(G); G.HiddenSize := G.Layers[0].Neurons;
        if (I > 0) and FConfig.TopologyMutation and (R.Uniform < FConfig.Mutation) then ChangeArchitecture(G, R);
      end;
      FNets[I] := TNeuralNet.Create(G);
      FNets[I].PriceScale := FData.PriceScale; FNets[I].VolumeScale := FData.VolumeScale;
      FNets[I].Horizon := FConfig.Horizon; FNets[I].TrainingSource := FData.Fingerprint;
      FRngs[I] := TRandomStream.Create(G.Seed + 97);
      FSnapshot.Scores[I].Genome := FNets[I].Genome; FSnapshot.Scores[I].Status := 'ready';
    end;
  finally R.Free; end;
end;

procedure TPopulation.ChangeArchitecture(var G: TGenome; R: TRandomStream);
var Previous: TGenome; Index, I, Operation, Delta: Integer;
begin
  if G.Kind <> nkStack then Exit;
  Previous := G; Index := R.Pick(G.LayerCount); Operation := R.Pick(5);
  case Operation of
    0: begin
      Delta := Max(1, G.Layers[Index].Neurons div 4);
      if R.Pick(2) = 0 then Delta := -Delta;
      G.Layers[Index].Neurons := Max(1, Min(MaxLayerNeurons, G.Layers[Index].Neurons + Delta));
    end;
    1: if G.LayerCount < MaxHiddenLayers then begin
      for I := G.LayerCount downto Index + 1 do G.Layers[I] := G.Layers[I - 1];
      Inc(G.LayerCount); G.Layers[Index].Kind := TLayerKind(R.Pick(4));
      G.Layers[Index].Activation := acTanh;
    end;
    2: if G.LayerCount > 1 then begin
      for I := Index to G.LayerCount - 2 do G.Layers[I] := G.Layers[I + 1];
      Dec(G.LayerCount); FillChar(G.Layers[G.LayerCount], SizeOf(TLayerSpec), 0);
    end;
    3: begin
      G.Layers[Index].Kind := TLayerKind((Ord(G.Layers[Index].Kind) + 1 + R.Pick(3)) mod 4);
      G.Layers[Index].Activation := acTanh;
    end;
    4: if G.Layers[Index].Kind in [lkDense, lkRNN] then begin
      if G.UseGPU then begin
        if G.Layers[Index].Kind = lkDense then G.Layers[Index].Activation := TActivation(R.Pick(4));
      end else G.Layers[Index].Activation := TActivation(R.Pick(5));
    end;
  end;
  G.HiddenSize := G.Layers[0].Neurons;
  { Evoluce smi zmenit plan, ne pozadat Windows o nekonecnou pamet. }
  try ValidateTopology(G); except G := Previous; end;
end;

function TPopulation.ContinueWork: Boolean;
var PausedNow: Boolean;
begin
  repeat
    FLock.Acquire;
    try Result := not FStop; PausedNow := FPaused; finally FLock.Release; end;
    if not Result or not PausedNow then Exit;
    Sleep(30);
  until False;
end;

procedure TPopulation.RequestStop;
begin
  if not Assigned(FLock) then Exit;
  FLock.Acquire;
  try FStop := True; FPaused := False; finally FLock.Release; end;
end;

procedure TPopulation.TogglePause;
begin
  FLock.Acquire;
  try
    if FSnapshot.Running then begin FPaused := not FPaused; FSnapshot.Paused := FPaused; end;
  finally FLock.Release; end;
end;

function TPopulation.Snapshot: TRunSnapshot;
begin
  FLock.Acquire;
  try
    Result := FSnapshot;
    Result.Messages := Copy(FSnapshot.Messages, 0, Length(FSnapshot.Messages));
    if FStartedAt > 0 then begin
      if FFinishedAt > 0 then Result.ElapsedMS := FFinishedAt - FStartedAt
      else Result.ElapsedMS := GetTickCount64 - FStartedAt;
    end;
    Result.Scores := Copy(FSnapshot.Scores, 0, Length(FSnapshot.Scores));
    Result.WindowInputs := Copy(FSnapshot.WindowInputs, 0, Length(FSnapshot.WindowInputs));
    Result.LossHistory := Copy(FSnapshot.LossHistory, 0, Length(FSnapshot.LossHistory));
    Result.ValidationHistory := Copy(FSnapshot.ValidationHistory, 0, Length(FSnapshot.ValidationHistory));
  finally FLock.Release; end;
end;

function TPopulation.ChampionCopy: TNeuralNet;
begin
  FLock.Acquire;
  try
    Result := nil; if Assigned(FChampion) then Result := FChampion.Clone;
  finally FLock.Release; end;
end;

procedure TPopulation.PublishEpoch;
var I, BestIndex, N: Integer; Loss, Val: Double;
begin
  BestIndex := -1; Val := 1e100; Loss := 0;
  for I := 0 to High(FNets) do begin
    Loss := Loss + FSnapshot.Scores[I].TrainLoss;
    if FSnapshot.Scores[I].Validation.MSE < Val then begin
      Val := FSnapshot.Scores[I].Validation.MSE; BestIndex := I;
    end;
  end;
  FLock.Acquire;
  try
    N := Length(FSnapshot.LossHistory);
    SetLength(FSnapshot.LossHistory, N + 1); SetLength(FSnapshot.ValidationHistory, N + 1);
    FSnapshot.LossHistory[N] := Loss / Length(FNets);
    FSnapshot.ValidationHistory[N] := Val;
    if (BestIndex >= 0) and (Val < FBest) then begin
      FBest := Val; FreeAndNil(FChampion); FChampion := FNets[BestIndex].Clone;
      FSnapshot.Champion := FChampion.Genome;
      FSnapshot.ChampionMetrics := FSnapshot.Scores[BestIndex].Validation;
    end;
  finally FLock.Release; end;
end;

procedure TPopulation.Breed;
var Order: array of Integer; Children: array of TNeuralNet;
  R: TRandomStream; I, J, T, Elite, Parent, Mate: Integer; G: TGenome;
begin
  SetLength(Order, Length(FNets)); SetLength(Children, Length(FNets));
  for I := 0 to High(Order) do Order[I] := I;
  for I := 0 to High(Order) - 1 do for J := I + 1 to High(Order) do
    if FSnapshot.Scores[Order[J]].Validation.MSE < FSnapshot.Scores[Order[I]].Validation.MSE then begin
      T := Order[I]; Order[I] := Order[J]; Order[J] := T;
    end;
  Elite := Max(1, Length(FNets) div 4);
  R := TRandomStream.Create(FConfig.Seed + FSnapshot.Generation * 104729);
  try
    try
      for I := 0 to High(FNets) do begin
        if I < Elite then Children[I] := FNets[Order[I]].Clone
        else begin
          Parent := Order[R.Pick(Max(2, Length(Order) div 2))];
          Mate := Order[R.Pick(Max(2, Length(Order) div 2))];
          G := FNets[Parent].Genome;
          G.ParentID := G.ID; G.ID := FNextID; Inc(FNextID);
          G.Generation := FSnapshot.Generation + 1;
          G.Seed := FConfig.Seed + G.ID * 7919;
          if FConfig.TopologyMutation and (R.Uniform < FConfig.Mutation) then begin
            if G.Kind = nkStack then ChangeArchitecture(G, R)
            else G.HiddenSize := Max(4, Min(64, G.HiddenSize + (R.Pick(3) - 1) * 4));
            G.WindowSize := Max(4, Min(FCommonWindow, G.WindowSize + (R.Pick(3) - 1) * 4));
            if not FConfig.CustomTopology then begin
              if FConfig.Family = 0 then G.Kind := TNetKind(R.Pick(3))
              else if FConfig.Family = 5 then G.Kind := TNetKind(R.Pick(4));
            end;
          end;
          Children[I] := FNets[Parent].Descendant(G);
          Children[I].Mutate(R, FConfig.Mutation, FNets[Mate]);
        end;
      end;
      FLock.Acquire;
      try
        for I := 0 to High(FNets) do begin
          FNets[I].Free; FNets[I] := Children[I]; Children[I] := nil;
          FRngs[I].Free; FRngs[I] := TRandomStream.Create(FNets[I].Genome.Seed + FSnapshot.Generation);
          FSnapshot.Scores[I].Genome := FNets[I].Genome;
          FSnapshot.Scores[I].Epoch := 0; FSnapshot.Scores[I].Status := 'offspring';
          FillChar(FSnapshot.Scores[I].Validation, SizeOf(TMetrics), 0);
          FSnapshot.Scores[I].TrainLoss := 0;
        end;
      finally FLock.Release; end;
    finally for I := 0 to High(Children) do Children[I].Free; end;
  finally R.Free; end;
end;

procedure TPopulation.RefineChampion;
var Net, Selected: TNeuralNet; Order: array of Integer; R: TRandomStream;
  A, B, Pass, I, J, T, Count, At, Width, N, Trained: Integer;
  X, BatchX, BatchY: TVector; Y, Loss, BestRefined: Double; Metrics: TMetrics;
begin
  if not Assigned(FChampion) or (FConfig.ChampionPasses = 0) then Exit;
  Net := FChampion.Clone; Net.TrainingSource := FData.Fingerprint; R := nil;
  try
    SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
    Net.Bounds(FData,dsTrain,A,B);
    SetLength(Order, B - A + 1); for I := 0 to High(Order) do Order[I] := A + I;
    R := TRandomStream.Create(Net.Genome.Seed xor $46554C4C);
    Net.Genome.Rate := Net.Genome.Rate * 0.1;
    Width := Net.Genome.WindowSize * InputFeatures(Net.Genome.InputMode);
    FLock.Acquire;
    try
      FSnapshot.Refining := True; FSnapshot.RefinePasses := FConfig.ChampionPasses;
      FSnapshot.RefineTotal := Length(Order);
      FSnapshot.MessageText := 'Šampión / úplný trénink';
    finally FLock.Release; end;
    Metrics := Evaluate(Net, FData, dsValidation, 0, FCommonWindow, @ContinueWork);
    if not ContinueWork then Exit;
    BestRefined := Metrics.MSE;
    FLock.Acquire;
    try
      FBest := BestRefined; FSnapshot.ChampionMetrics := Metrics;
      FSnapshot.RefineBaselineMSE := BestRefined;
      FSnapshot.RefineBaselineReady := True;
      Inc(FSnapshot.ValidationWindows, Metrics.Count);
      AppendMessage(Format('Před dotrénováním: šampión #%d / validace MSE %.8f / baseline %.8f / skill %.4f %% / %d oken',
        [Net.Genome.ID, Metrics.MSE, Metrics.BaselineMSE, Metrics.Skill * 100, Metrics.Count]));
    finally FLock.Release; end;
    for Pass := 1 to FConfig.ChampionPasses do begin
      if not ContinueWork then Exit;
      { Losujeme poradi, nikoli to, jestli se na nektery vzorek vubec dostane. }
      if Net.Genome.InputMode = imReturns then for I := High(Order) downto 1 do begin
        J := R.Pick(I + 1); T := Order[I]; Order[I] := Order[J]; Order[J] := T;
      end;
      FLock.Acquire;
      try FSnapshot.RefinePass := Pass; FSnapshot.RefineSamples := 0;
      finally FLock.Release; end;
      At := 0; Loss := 0;
      while At < Length(Order) do begin
        if not ContinueWork then Exit;
        Count := Min(Net.BatchCapacity, Length(Order) - At);
        SetLength(BatchX, Count * Width); SetLength(BatchY, Count);
        Trained := 0;
        try
          for J := 0 to Count - 1 do begin
            if not ContinueWork then Exit;
            Net.Sample(FData, Order[At + J], X, Y);
            if J mod 16 = 0 then PublishWindow(Net, Order[At + J], X, Y);
            if Net.IsGPU then begin
              Move(X[0], BatchX[J * Width], Width * SizeOf(Double)); BatchY[J] := Y;
            end else begin Loss := Loss + Net.Train(X, Y); Inc(Trained); end;
          end;
          if Net.IsGPU then begin
            Loss := Loss + Net.TrainBatch(BatchX, BatchY, Count) * Count; Trained := Count;
          end;
        finally
          FLock.Acquire;
          try
            Inc(FSnapshot.TrainingWindows, Trained); FSnapshot.RefineSamples := At + Trained;
          finally FLock.Release; end;
        end;
        Inc(At, Count);
      end;
      Metrics := Evaluate(Net, FData, dsValidation, 0, FCommonWindow, @ContinueWork);
      if not ContinueWork then Exit;
      Net.FullTrainingPasses := Pass; Net.FullTrainingSamples := Length(Order);
      Selected := nil;
      if Metrics.MSE < BestRefined then begin Selected := Net.Clone; BestRefined := Metrics.MSE; end;
      FLock.Acquire;
      try
        FSnapshot.RefineCompleted := Pass; Inc(FSnapshot.ValidationWindows, Metrics.Count);
        N := Length(FSnapshot.LossHistory);
        SetLength(FSnapshot.LossHistory, N + 1); SetLength(FSnapshot.ValidationHistory, N + 1);
        FSnapshot.LossHistory[N] := Loss / Length(Order); FSnapshot.ValidationHistory[N] := Metrics.MSE;
        if Assigned(Selected) then begin
          FChampion.Free; FChampion := Selected; FBest := Metrics.MSE;
          FSnapshot.Champion := FChampion.Genome; FSnapshot.ChampionMetrics := Metrics;
          FSnapshot.RefineSelectedPass := Pass;
        end;
        AppendMessage(Format('Dotrénování %d/%d / %d učebních oken / validace MSE %.8f / skill %.4f %% / vybraný průchod %d (0 = před dotrénováním)',
          [Pass, FConfig.ChampionPasses, Length(Order), Metrics.MSE, Metrics.Skill * 100, FSnapshot.RefineSelectedPass]));
      finally FLock.Release; end;
    end;
  finally
    R.Free; Net.Free;
    FLock.Acquire; try FSnapshot.Refining := False; finally FLock.Release; end;
  end;
end;

procedure TPopulation.PrepareFourier;
var A, B, I, J, Count, History: Integer; Fit: TFourierFit; Mean: Double; Split: TDataSplit;
begin
  if FConfig.InputMode <> imFourierQuality then Exit;
  History := Max(FCommonWindow,FConfig.Fourier.HistoryBars); Mean := 0; Count := 0;
  FLock.Acquire;
  try
    AppendMessage(Format('FT: historie %d svíček / %d harmonických / horizont %d / NN = pouze kvalita celé křivky',
      [FConfig.Fourier.HistoryBars,FConfig.Fourier.Harmonics,FConfig.Horizon]));
    AppendMessage('Učení: logit kvality FT. Validace: MSE skóre 0..1 proti průměru z tréninku.');
  finally FLock.Release; end;
  for Split := dsTrain to dsValidation do begin
    FData.ForecastBounds(Split,FCommonWindow,FConfig.Horizon,History,A,B);
    for I := A to B do begin
      if not ContinueWork then Exit;
      Fit := FData.FourierAt(I,FConfig.Horizon,FConfig.Fourier);
      if Split = dsTrain then begin
        Mean := Mean+QualityScore(QualityLogit(FData.FourierQuality(I,FConfig.Horizon,Fit,FConfig.Fourier.ToleranceATR)));
        Inc(Count);
      end;
      if ((I-A) mod 32 = 0) or (I=B) then begin
        FLock.Acquire;
        try FSnapshot.MessageText := Format('Příprava FT / oddíl %d / %d z %d oken',[Ord(Split)+1,I-A+1,B-A+1]);
        finally FLock.Release; end;
      end;
    end;
  end;
  Mean := Mean/Max(1,Count);
  for J := 0 to High(FNets) do FNets[J].QualityBaseline := Mean;
  if Assigned(FChampion) then FChampion.QualityBaseline := Mean;
  FLock.Acquire;
  try AppendMessage(Format('FT připravena / trénink %d oken / průměrná kvalita %.4f',[Count,Mean]));
  finally FLock.Release; end;
end;

procedure TPopulation.Execute;
var Workers: array of TTrainWorker; Gen, Epoch, Offset, I, Count: Integer;
  Failure: string;
begin
  FLock.Acquire; try FStartedAt := GetTickCount64; finally FLock.Release; end;
  try
    PrepareFourier;
    for Gen := 1 to FConfig.Generations do begin
      if not ContinueWork then Break;
      FLock.Acquire;
      try FSnapshot.Generation := Gen; FSnapshot.MessageText := 'Training / validation';
      finally FLock.Release; end;
      for Epoch := 1 to FConfig.EpochsPerGeneration do begin
        if not ContinueWork then Break;
        Offset := 0;
        while Offset < Length(FNets) do begin
          if not ContinueWork then Break;
          Count := Min(FConfig.Workers, Length(FNets) - Offset);
          SetLength(Workers, Count); Failure := '';
          try
            for I := 0 to Count - 1 do begin
              Workers[I] := TTrainWorker.Create(Self, Offset + I);
              FLock.Acquire;
              try FSnapshot.Scores[Offset + I].Status := 'training'; finally FLock.Release; end;
              Workers[I].Start;
            end;
            for I := 0 to Count - 1 do begin
              Workers[I].WaitFor;
              FLock.Acquire;
              try
                if Workers[I].ErrorText <> '' then Failure := Workers[I].ErrorText;
                FSnapshot.Scores[Offset + I].TrainLoss := Workers[I].Loss;
                FSnapshot.Scores[Offset + I].Validation := Workers[I].Metrics;
                Inc(FSnapshot.Scores[Offset + I].Epoch);
                FSnapshot.Scores[Offset + I].Status := 'evaluated';
                Inc(FSnapshot.CompletedJobs);
                Inc(FSnapshot.TrainingWindows, Workers[I].TrainingWindows);
                Inc(FSnapshot.ValidationWindows, Workers[I].Metrics.Count);
              finally FLock.Release; end;
            end;
          finally
            for I := 0 to High(Workers) do if Assigned(Workers[I]) then begin
              Workers[I].WaitFor; FreeAndNil(Workers[I]);
            end;
          end;
          if Failure <> '' then raise Exception.Create(Failure);
          Inc(Offset, Count);
        end;
        if not ContinueWork then Break;
        PublishEpoch;
      end;
      if not ContinueWork then Break;
      FLock.Acquire;
      try
        AppendMessage(Format('Generace %d/%d dokončena / šampión #%d / validace MSE %.8f / baseline %.8f / skill %.4f %% / %d oken',
          [Gen, FConfig.Generations, FSnapshot.Champion.ID, FSnapshot.ChampionMetrics.MSE,
           FSnapshot.ChampionMetrics.BaselineMSE, FSnapshot.ChampionMetrics.Skill * 100, FSnapshot.ChampionMetrics.Count]));
      finally FLock.Release; end;
      if Gen < FConfig.Generations then Breed;
    end;
    if ContinueWork then RefineChampion;
  except on E: Exception do begin
    FLock.Acquire;
    try FSnapshot.ErrorText := E.Message; finally FLock.Release; end;
  end; end;
  FLock.Acquire;
  try
    FFinishedAt := GetTickCount64;
    FSnapshot.Running := False; FSnapshot.Paused := False; FSnapshot.Finished := True;
    if FStop then FSnapshot.MessageText := 'Stopped; best validated model retained'
    else if FSnapshot.ErrorText <> '' then FSnapshot.MessageText := 'Experiment failed'
    else FSnapshot.MessageText := 'Experiment complete';
  finally FLock.Release; end;
end;

end.
