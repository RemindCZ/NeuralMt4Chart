unit rf_network;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, IniFiles, rf_types, rf_data, rf_lstm, rf_stack, rf_io, rf_checkpoint, rf_fourier;

type
  TContinueCalculation = function: Boolean of object;
  TNeuralNet = class
  private
    FGpu: TLSTMModel;
    FStack: TStackNetwork;
    FGateSize, FOut, FInput: Integer;
    FState, FZ, FR, FN, FWeights: TVector;
    function GetWeights: TVector;
    function Forward(const X: TVector): Double;
  public
    Genome: TGenome;
    Velocity: TVector;
    PriceScale, VolumeScale: Double;
    QualityBaseline: Double;
    Horizon: Integer;
    FullTrainingPasses, FullTrainingSamples: Integer;
    TrainingSource: string;
    property Weights: TVector read GetWeights;
    function ParameterCount: Integer;
    function BatchCapacity: Integer;
    function PreviewWeights(Limit: Integer = 512): TVector;
    constructor Create(const G: TGenome);
    destructor Destroy; override;
    function Predict(const X: TVector): Double;
    function PredictBatch(const X: TVector; Count: Integer): TVector;
    function Gradient(const X: TVector; Target: Double; out Grad: TVector): Double;
    function Train(const X: TVector; Target: Double): Double;
    function TrainBatch(const X, Y: TVector; Count: Integer): Double;
    procedure Sample(Data: TMarketData; Index: Integer; out X: TVector; out Y: Double);
    function OutputReturn(Data: TMarketData; Index: Integer; Value: Double): Double;
    function TargetReturn(Data: TMarketData; Index: Integer; Value: Double): Double;
    function RequiredHistory: Integer;
    procedure Bounds(Data: TMarketData; Split: TDataSplit; out A, B: Integer; CommonWindow: Integer = 0);
    function IsGPU: Boolean;
    function Clone: TNeuralNet;
    function Descendant(const G: TGenome): TNeuralNet;
    procedure Mutate(Rng: TRandomStream; Amount: Double; Other: TNeuralNet);
    procedure Save(const FileName: string);
    class function Load(const FileName: string): TNeuralNet;
  end;

function Evaluate(Net: TNeuralNet; Data: TMarketData; Split: TDataSplit;
  Limit: Integer; CommonWindow: Integer = 0; ContinueCalculation: TContinueCalculation = nil): TMetrics;

implementation

function Sigmoid(X: Double): Double;
begin
  if X >= 0 then Result := 1 / (1 + Exp(-X))
  else begin X := Exp(X); Result := X / (1 + X); end;
end;

constructor TNeuralNet.Create(const G: TGenome);
var Rng: TRandomStream; I, J, H, Base, GateCount: Integer; S: Double;
begin
  inherited Create;
  if (G.WindowSize < 2) or (G.WindowSize > MaxWindowSize) or
    ((G.Kind <> nkStack) and ((G.HiddenSize < 2) or (G.HiddenSize > 64))) or
    (G.Rate <= 0) or (G.Rate > 0.1) or
    (G.Momentum < 0) or (G.Momentum >= 1) then raise Exception.Create('Invalid network genome');
  Genome := EffectiveGenome(G); PriceScale := 1; VolumeScale := 1; Horizon := 1;
  QualityBaseline := 0.5;
  if G.InputMode = imFourierQuality then ValidateFourier(G.Fourier);
  if G.Kind = nkStack then begin
    ValidateTopology(G); Genome.HiddenSize := G.Layers[0].Neurons;
    if G.UseGPU then begin
      FGpu := TLSTMModel.CreateTopology(G);
    end else begin
      FStack := TStackNetwork.Create(G); FStack.InitializeWeights(G.Seed, FWeights);
      SetLength(Velocity, Length(FWeights));
    end;
    Exit;
  end;
  if G.Kind = nkLSTM then begin
    FGpu := TLSTMModel.Create(G.WindowSize, G.HiddenSize, G.Seed, G.InputMode);
    Exit;
  end;
  H := G.HiddenSize;
  if G.Kind = nkBPN then begin
    FInput := InputFeatures(Genome.InputMode) * G.WindowSize;
    FGateSize := H * FInput + H; FOut := FGateSize;
  end else begin
    FInput := InputFeatures(Genome.InputMode);
    FGateSize := H * FInput + H * H + H;
    if G.Kind = nkGRU then FOut := 3 * FGateSize else FOut := FGateSize;
  end;
  SetLength(FWeights, FOut + H + 1); SetLength(Velocity, Length(FWeights));
  SetLength(FState, (G.WindowSize + 1) * H);
  SetLength(FZ, Length(FState)); SetLength(FR, Length(FState)); SetLength(FN, Length(FState));
  Rng := TRandomStream.Create(G.Seed);
  try
    S := Sqrt(2 / (FInput + H));
    for I := 0 to High(FWeights) do FWeights[I] := Rng.Gaussian * S;
    GateCount := 1; if G.Kind = nkGRU then GateCount := 3;
    for J := 0 to GateCount - 1 do begin
      Base := J * FGateSize;
      for I := 0 to H - 1 do begin
        if G.Kind = nkBPN then FWeights[Base + H * FInput + I] := 0
        else FWeights[Base + H * FInput + H * H + I] := 0;
      end;
    end;
    FWeights[FOut + H] := 0;
  finally Rng.Free; end;
end;

destructor TNeuralNet.Destroy;
begin FStack.Free; FGpu.Free; inherited Destroy; end;

procedure TNeuralNet.Sample(Data: TMarketData; Index: Integer; out X: TVector; out Y: Double);
begin
  if Genome.InputMode = imFourierQuality then Data.SampleFourier(Index,Genome.WindowSize,Horizon,Genome.Fourier,X,Y)
  else if Genome.InputMode = imPriceWindow then Data.SampleWindow(Index, Genome.WindowSize, Horizon, X, Y)
  else Data.Sample(Index, Genome.WindowSize, Horizon, PriceScale, VolumeScale, X, Y);
end;

function TNeuralNet.OutputReturn(Data: TMarketData; Index: Integer; Value: Double): Double;
var Fit: TFourierFit;
begin
  if Genome.InputMode = imFourierQuality then begin
    Fit := Data.FourierAt(Index,Horizon,Genome.Fourier);
    Result := Ln(Max(1e-12,Fit.Future[Horizon])/Data.Bars[Index].Close);
  end else if Genome.InputMode = imPriceWindow then Result := Data.WindowOutputReturn(Index, Genome.WindowSize, Value)
  else Result := Value * PriceScale;
end;

function TNeuralNet.TargetReturn(Data: TMarketData; Index: Integer; Value: Double): Double;
var B: TBar;
begin
  if Genome.InputMode = imFourierQuality then begin
    B := Data.Bars[Index+Horizon]; Result := Ln((B.Open+B.High+B.Low+B.Close)/4/Data.Bars[Index].Close);
  end else Result := OutputReturn(Data,Index,Value);
end;

function TNeuralNet.RequiredHistory: Integer;
begin
  Result := Genome.WindowSize;
  if Genome.InputMode = imFourierQuality then Result := Max(Result,Genome.Fourier.HistoryBars);
end;

procedure TNeuralNet.Bounds(Data: TMarketData; Split: TDataSplit; out A, B: Integer; CommonWindow: Integer);
begin Data.ForecastBounds(Split,Max(Genome.WindowSize,CommonWindow),Horizon,RequiredHistory,A,B); end;

function TNeuralNet.GetWeights: TVector;
begin
  if Assigned(FGpu) and (Length(FWeights) = 0) then FWeights := FGpu.Parameters;
  Result := FWeights;
end;

function TNeuralNet.ParameterCount: Integer;
begin
  if Assigned(FGpu) then Result := FGpu.ParameterCount else Result := Length(FWeights);
end;

function TNeuralNet.BatchCapacity: Integer;
begin
  Result := Max(1, Min(128, 8000000 div
    (Genome.WindowSize * (InputFeatures(Genome.InputMode) + 12 * HiddenNeuronCount(Genome)))));
end;

function TNeuralNet.PreviewWeights(Limit: Integer): TVector;
begin
  if Limit < 1 then begin Result := nil; Exit; end;
  if Assigned(FGpu) then Result := FGpu.Parameters(Limit) else Result := Copy(FWeights,0,Limit);
end;

function TNeuralNet.IsGPU: Boolean;
begin Result := Assigned(FGpu); end;

function TNeuralNet.Forward(const X: TVector): Double;
var H, T, I, J, O, Prev, Cur, WX, U, B: Integer; A: Double;
  function Gate(Base, Neuron, TimeIndex: Integer; Candidate: Boolean): Double;
  var K: Integer;
  begin
    Result := FWeights[Base + H * FInput + H * H + Neuron];
    for K := 0 to FInput - 1 do
      Result := Result + FWeights[Base + Neuron * FInput + K] * X[TimeIndex * FInput + K];
    for K := 0 to H - 1 do begin
      if Candidate then A := FR[Cur + K] * FState[Prev + K] else A := FState[Prev + K];
      Result := Result + FWeights[Base + H * FInput + Neuron * H + K] * A;
    end;
  end;
begin
  if Length(X) <> Genome.WindowSize * InputFeatures(Genome.InputMode) then raise Exception.Create('Network input shape mismatch');
  H := Genome.HiddenSize;
  FillChar(FState[0], Length(FState) * SizeOf(Double), 0);
  if Genome.Kind = nkBPN then begin
    for I := 0 to H - 1 do begin
      A := FWeights[H * FInput + I];
      for J := 0 to FInput - 1 do A := A + FWeights[I * FInput + J] * X[J];
      FState[H + I] := Tanh(A);
    end;
    O := H;
  end else begin
    WX := H * FInput; U := WX; B := U + H * H;
    for T := 0 to Genome.WindowSize - 1 do begin
      Prev := T * H; Cur := (T + 1) * H;
      if Genome.Kind = nkRNN then begin
        for I := 0 to H - 1 do begin
          A := FWeights[B + I];
          for J := 0 to FInput - 1 do A := A + FWeights[I * FInput + J] * X[T * FInput + J];
          for J := 0 to H - 1 do A := A + FWeights[U + I * H + J] * FState[Prev + J];
          FState[Cur + I] := Tanh(A);
        end;
      end else begin
        for I := 0 to H - 1 do begin
          FZ[Cur + I] := Sigmoid(Gate(0, I, T, False));
          FR[Cur + I] := Sigmoid(Gate(FGateSize, I, T, False));
        end;
        for I := 0 to H - 1 do begin
          FN[Cur + I] := Tanh(Gate(2 * FGateSize, I, T, True));
          FState[Cur + I] := (1 - FZ[Cur + I]) * FN[Cur + I] + FZ[Cur + I] * FState[Prev + I];
        end;
      end;
    end;
    O := Genome.WindowSize * H;
  end;
  Result := FWeights[FOut + H];
  for I := 0 to H - 1 do Result := Result + FWeights[FOut + I] * FState[O + I];
  if not Finite(Result) then raise Exception.Create('Network produced a non-finite value');
end;

function TNeuralNet.Predict(const X: TVector): Double;
begin
  if Assigned(FGpu) then Result := FGpu.Predict(X)
  else if Assigned(FStack) then Result := FStack.Predict(FWeights, X)
  else Result := Forward(X);
end;

function TNeuralNet.Gradient(const X: TVector; Target: Double; out Grad: TVector): Double;
var H, I, J, T, Cur, Prev, O, U, B: Integer;
  Err, D: Double; DH, DP, DZ, DR, DN, Tmp: TVector;
  procedure AccumulateGate(Base: Integer; const Delta: TVector; Candidate: Boolean);
  var N, K: Integer; R: Double;
  begin
    for N := 0 to H - 1 do begin
      Grad[Base + H * FInput + H * H + N] := Grad[Base + H * FInput + H * H + N] + Delta[N];
      for K := 0 to FInput - 1 do
        Grad[Base + N * FInput + K] := Grad[Base + N * FInput + K] + Delta[N] * X[T * FInput + K];
      for K := 0 to H - 1 do begin
        R := FState[Prev + K]; if Candidate then R := R * FR[Cur + K];
        Grad[Base + H * FInput + N * H + K] := Grad[Base + H * FInput + N * H + K] + Delta[N] * R;
        if not Candidate then DP[K] := DP[K] + FWeights[Base + H * FInput + N * H + K] * Delta[N];
      end;
    end;
  end;
begin
  if Assigned(FGpu) then raise Exception.Create('CUDA gradients are evaluated by MQL5GPULibrary_LSTM');
  if Assigned(FStack) then Exit(FStack.Gradient(FWeights, X, Target, Grad));
  Err := Forward(X) - Target; Result := 0.5 * Sqr(Err);
  SetLength(Grad, Length(FWeights)); FillChar(Grad[0], Length(Grad) * SizeOf(Double), 0);
  H := Genome.HiddenSize;
  if Genome.Kind = nkBPN then O := H else O := Genome.WindowSize * H;
  SetLength(DH, H); SetLength(DP, H); SetLength(DZ, H);
  SetLength(DR, H); SetLength(DN, H); SetLength(Tmp, H);
  Grad[FOut + H] := Err;
  for I := 0 to H - 1 do begin
    Grad[FOut + I] := Err * FState[O + I]; DH[I] := Err * FWeights[FOut + I];
  end;
  if Genome.Kind = nkBPN then begin
    for I := 0 to H - 1 do begin
      D := DH[I] * (1 - Sqr(FState[H + I]));
      Grad[H * FInput + I] := D;
      for J := 0 to FInput - 1 do Grad[I * FInput + J] := D * X[J];
    end;
  end else begin
    U := H * FInput; B := U + H * H;
    { BPTT pres cele vstupni okno. Gradient ma i znamenko; neni to dekorace. }
    for T := Genome.WindowSize - 1 downto 0 do begin
      Prev := T * H; Cur := (T + 1) * H;
      FillChar(DP[0], H * SizeOf(Double), 0);
      if Genome.Kind = nkRNN then begin
        for I := 0 to H - 1 do begin
          D := DH[I] * (1 - Sqr(FState[Cur + I]));
          Grad[B + I] := Grad[B + I] + D;
          for J := 0 to FInput - 1 do Grad[I * FInput + J] := Grad[I * FInput + J] + D * X[T * FInput + J];
          for J := 0 to H - 1 do begin
            Grad[U + I * H + J] := Grad[U + I * H + J] + D * FState[Prev + J];
            DP[J] := DP[J] + FWeights[U + I * H + J] * D;
          end;
        end;
      end else begin
        for I := 0 to H - 1 do begin
          DN[I] := DH[I] * (1 - FZ[Cur + I]) * (1 - Sqr(FN[Cur + I]));
          DZ[I] := DH[I] * (FState[Prev + I] - FN[Cur + I]) * FZ[Cur + I] * (1 - FZ[Cur + I]);
          DP[I] := DH[I] * FZ[Cur + I]; Tmp[I] := 0;
        end;
        for I := 0 to H - 1 do for J := 0 to H - 1 do
          Tmp[J] := Tmp[J] + FWeights[2 * FGateSize + U + I * H + J] * DN[I];
        for J := 0 to H - 1 do begin
          DR[J] := Tmp[J] * FState[Prev + J] * FR[Cur + J] * (1 - FR[Cur + J]);
          DP[J] := DP[J] + Tmp[J] * FR[Cur + J];
        end;
        AccumulateGate(0, DZ, False);
        AccumulateGate(FGateSize, DR, False);
        AccumulateGate(2 * FGateSize, DN, True);
      end;
      for I := 0 to H - 1 do DH[I] := DP[I];
    end;
  end;
end;

function TNeuralNet.Train(const X: TVector; Target: Double): Double;
var G: TVector; I: Integer; Norm, Factor: Double;
begin
  if Assigned(FGpu) then begin
    SetLength(G, 1); G[0] := Target; Result := TrainBatch(X, G, 1); Exit;
  end;
  Result := Gradient(X, Target, G); Norm := 0;
  for I := 0 to High(G) do begin
    if not Finite(G[I]) then raise Exception.Create('Non-finite gradient');
    Norm := Norm + Sqr(G[I]);
  end;
  Factor := 1; if Norm > 25 then Factor := 5 / Sqrt(Norm);
  for I := 0 to High(G) do begin
    Velocity[I] := Genome.Momentum * Velocity[I] + Factor * G[I];
    FWeights[I] := FWeights[I] - Genome.Rate * Velocity[I];
  end;
end;

function TNeuralNet.TrainBatch(const X, Y: TVector; Count: Integer): Double;
begin
  if not Assigned(FGpu) then raise Exception.Create('Batched GPU training needs an LSTM model');
  Result := FGpu.TrainBatch(X, Y, Count, Genome.Rate); FWeights := nil;
end;

function TNeuralNet.PredictBatch(const X: TVector; Count: Integer): TVector;
var I, Width: Integer; One: TVector;
begin
  Width := Genome.WindowSize * InputFeatures(Genome.InputMode);
  if (Count < 1) or (Int64(Count) * Width <> Length(X)) then
    raise Exception.Create('Invalid prediction batch shape');
  if Assigned(FGpu) then Exit(FGpu.PredictBatch(X, Count));
  SetLength(Result, Count); SetLength(One, Width);
  for I := 0 to Count - 1 do begin
    Move(X[I * Width], One[0], Width * SizeOf(Double));
    Result[I] := Predict(One);
  end;
end;

function TNeuralNet.Clone: TNeuralNet;
begin
  Result := TNeuralNet.Create(Genome);
  try
  if Assigned(FGpu) then begin
    Result.FGpu.SetParameters(FGpu.Parameters);
  end else begin
  Result.FWeights := Copy(FWeights, 0, Length(FWeights));
  Result.Velocity := Copy(Velocity, 0, Length(Velocity));
  end;
  Result.PriceScale := PriceScale; Result.VolumeScale := VolumeScale;
  Result.Horizon := Horizon; Result.TrainingSource := TrainingSource; Result.QualityBaseline := QualityBaseline;
  Result.FullTrainingPasses := FullTrainingPasses; Result.FullTrainingSamples := FullTrainingSamples;
  except Result.Free; raise; end;
end;

function TNeuralNet.Descendant(const G: TGenome): TNeuralNet;
begin
  { Zamichat rodokmenem neni duvod zapomenout vsechno, co se rodic naucil. }
  if SameTopology(Genome, G) then begin
    Result := Clone; Result.Genome := G;
  end else begin
    Result := TNeuralNet.Create(G);
    Result.PriceScale := PriceScale; Result.VolumeScale := VolumeScale;
    Result.Horizon := Horizon; Result.TrainingSource := TrainingSource; Result.QualityBaseline := QualityBaseline;
  end;
end;

procedure TNeuralNet.Mutate(Rng: TRandomStream; Amount: Double; Other: TNeuralNet);
var I: Integer; Compatible: Boolean; Mate: TLSTMModel;
begin
  if Assigned(FGpu) then begin
    Mate := nil; if Assigned(Other) then Mate := Other.FGpu;
    FGpu.Evolve(Rng, Amount, Mate, False); FWeights := nil;
    Genome.Rate := Clamp(Genome.Rate * Exp(Rng.Gaussian * Amount), 0.00005, 0.02); Exit;
  end;
  Compatible := Assigned(Other) and SameTopology(Genome, Other.Genome);
  for I := 0 to High(FWeights) do begin
    if Compatible and (Rng.Uniform < 0.5) then FWeights[I] := Other.FWeights[I];
    if Rng.Uniform < Amount then FWeights[I] := FWeights[I] + Rng.Gaussian * 0.08;
    Velocity[I] := 0;
  end;
  Genome.Rate := Clamp(Genome.Rate * Exp(Rng.Gaussian * Amount), 0.00005, 0.02);
end;

procedure TNeuralNet.Save(const FileName: string);
var F: TIniFile; I: Integer; S: string; Header: TMemoryStream; Values: TVector;
begin
  Header := TMemoryStream.Create; F := nil;
  try
  F := TIniFile.Create(Header); F.CacheUpdates := True;
  try
    F.WriteString('Network', 'Format', 'REMIND-NN-3');
    F.WriteInteger('Network', 'FeatureVersion', FeatureVersion + Ord(Genome.InputMode));
    F.WriteString('Network', 'InputDescription', InputModeName(Genome.InputMode));
    if Genome.InputMode = imFourierQuality then begin
      WriteFourier(F,Genome.Fourier);
      F.WriteString('Fourier','QualityBaseline',RealText(QualityBaseline));
      F.WriteString('Fourier','Target','logit(1/(1+(curve_RMSE/(past_ATR14*tolerance))^2))');
    end;
    F.WriteInteger('Network', 'Kind', Ord(Genome.Kind));
    F.WriteInteger('Network', 'Window', Genome.WindowSize);
    F.WriteInteger('Network', 'Hidden', Genome.HiddenSize);
    F.WriteInteger('Network', 'Horizon', Horizon);
    F.WriteInteger('Training', 'FullPasses', FullTrainingPasses);
    F.WriteInteger('Training', 'SamplesPerPass', FullTrainingSamples);
    F.WriteInteger('Network', 'ID', Genome.ID);
    F.WriteInteger('Network', 'Parent', Genome.ParentID);
    F.WriteInteger('Network', 'Generation', Genome.Generation);
    F.WriteString('Network', 'Seed', IntToStr(Int64(Genome.Seed)));
    F.WriteString('Network', 'Rate', RealText(Genome.Rate));
    F.WriteString('Network', 'Momentum', RealText(Genome.Momentum));
    F.WriteString('Network', 'PriceScale', RealText(PriceScale));
    F.WriteString('Network', 'VolumeScale', RealText(VolumeScale));
    F.WriteString('Network', 'Source', TrainingSource);
    F.WriteInteger('Network', 'Parameters', ParameterCount);
    if Genome.Kind = nkStack then begin
      F.WriteInteger('Topology', 'Layers', Genome.LayerCount);
      F.WriteBool('Topology', 'GPU', Genome.UseGPU);
      for I := 0 to Genome.LayerCount - 1 do begin
        S := 'Layer' + IntToStr(I + 1);
        F.WriteInteger(S, 'Type', Ord(Genome.Layers[I].Kind));
        F.WriteInteger(S, 'Neurons', Genome.Layers[I].Neurons);
        F.WriteInteger(S, 'Activation', Ord(Genome.Layers[I].Activation));
      end;
    end;
    if Assigned(FGpu) then F.WriteString('Network','WeightLayout','CUDA-V3-V4')
    else F.WriteString('Network','WeightLayout','CPU-1');
    F.UpdateFile;
  finally F.Free; end;
  if Assigned(FGpu) then Values := FGpu.Parameters else Values := FWeights;
  WriteCheckpoint(FileName, Header, Values, Velocity);
  finally Header.Free; end;
end;

class function TNeuralNet.Load(const FileName: string): TNeuralNet;
var F: TCustomIniFile; G: TGenome; I, K, LayerType, Act: Integer; S, ModelFormat: string;
  Header: TMemoryStream; Binary: Boolean; LoadedWeights, LoadedMomentum: TVector;
begin
  Result := nil;
  if not FileExists(FileName) then raise Exception.Create('Model file does not exist');
  Header := TMemoryStream.Create; F := nil;
  try
    Binary := ReadCheckpoint(FileName, Header, LoadedWeights, LoadedMomentum);
    if Binary then F := TIniFile.Create(Header) else F := TMemIniFile.Create(FileName);
    ModelFormat := F.ReadString('Network', 'Format', '');
    if ((ModelFormat <> 'REMIND-NN-1') and (ModelFormat <> 'REMIND-NN-2') and (ModelFormat <> 'REMIND-NN-3')) or
      not (F.ReadInteger('Network', 'FeatureVersion', 0) in [1,2,3]) then
      raise Exception.Create('Unsupported model format');
    if Binary <> (ModelFormat = 'REMIND-NN-3') then raise Exception.Create('Checkpoint header/container mismatch');
    K := F.ReadInteger('Network', 'Kind', -1);
    if (K < 0) or (K > Ord(High(TNetKind))) then raise Exception.Create('Invalid model family');
    FillChar(G, SizeOf(G), 0);
    G.InputMode := TInputMode(F.ReadInteger('Network', 'FeatureVersion', 1) - 1);
    if G.InputMode = imFourierQuality then G.Fourier := ReadFourier(F);
    G.Kind := TNetKind(K); G.WindowSize := F.ReadInteger('Network', 'Window', 0);
    G.HiddenSize := F.ReadInteger('Network', 'Hidden', 0);
    G.ID := F.ReadInteger('Network', 'ID', 0); G.ParentID := F.ReadInteger('Network', 'Parent', 0);
    G.Generation := F.ReadInteger('Network', 'Generation', 1);
    G.Seed := StrToInt64(F.ReadString('Network', 'Seed', '2015'));
    G.Rate := ReadReal(F.ReadString('Network', 'Rate', '0.003'));
    G.Momentum := ReadReal(F.ReadString('Network', 'Momentum', '0.9'));
    if G.Kind = nkStack then begin
      if ModelFormat = 'REMIND-NN-1' then raise Exception.Create('Topology requires model format 2 or 3');
      G.LayerCount := F.ReadInteger('Topology', 'Layers', 0);
      G.UseGPU := F.ReadBool('Topology', 'GPU', False);
      if (G.LayerCount < 1) or (G.LayerCount > MaxHiddenLayers) then raise Exception.Create('Invalid layer count');
      for I := 0 to G.LayerCount - 1 do begin
        S := 'Layer' + IntToStr(I + 1); LayerType := F.ReadInteger(S, 'Type', -1);
        Act := F.ReadInteger(S, 'Activation', -1);
        if (LayerType < 0) or (LayerType > Ord(High(TLayerKind))) or
          (Act < 0) or (Act > Ord(High(TActivation))) then raise Exception.Create('Invalid layer type or activation');
        G.Layers[I].Kind := TLayerKind(LayerType); G.Layers[I].Activation := TActivation(Act);
        G.Layers[I].Neurons := F.ReadInteger(S, 'Neurons', 0);
      end;
      ValidateTopology(G);
    end;
    Result := TNeuralNet.Create(G);
    try
      Result.Horizon := F.ReadInteger('Network', 'Horizon', 1);
      Result.FullTrainingPasses := F.ReadInteger('Training', 'FullPasses', 0);
      Result.FullTrainingSamples := F.ReadInteger('Training', 'SamplesPerPass', 0);
      Result.PriceScale := ReadReal(F.ReadString('Network', 'PriceScale', '1'));
      Result.VolumeScale := ReadReal(F.ReadString('Network', 'VolumeScale', '1'));
      if (Result.Horizon < 1) or (Result.Horizon > 256) or
        (Result.PriceScale <= 0) or (Result.VolumeScale <= 0) then raise Exception.Create('Invalid model scaling / horizon');
      Result.TrainingSource := F.ReadString('Network', 'Source', '');
      if G.InputMode = imFourierQuality then begin
        Result.QualityBaseline := ReadReal(F.ReadString('Fourier','QualityBaseline','0.5'));
        if (Result.QualityBaseline < 0) or (Result.QualityBaseline > 1) then raise Exception.Create('Invalid FT quality baseline');
      end;
      if F.ReadInteger('Network', 'Parameters', -1) <> Result.ParameterCount then
        raise Exception.Create('Model parameter count mismatch');
      if Binary then begin
        if Length(LoadedWeights) <> Result.ParameterCount then raise Exception.Create('Binary parameter count mismatch');
        if Assigned(Result.FGpu) then begin
          if (Length(LoadedMomentum) <> 0) or (F.ReadString('Network','WeightLayout','') <> 'CUDA-V3-V4') then
            raise Exception.Create('GPU checkpoint layout mismatch');
          Result.FGpu.SetParameters(LoadedWeights); Result.FWeights := nil;
        end else begin
          if (Length(LoadedMomentum) <> Length(LoadedWeights)) or (F.ReadString('Network','WeightLayout','') <> 'CPU-1') then
            raise Exception.Create('CPU checkpoint layout mismatch');
          Result.FWeights := LoadedWeights; Result.Velocity := LoadedMomentum;
        end;
      end else if Assigned(Result.FGpu) then begin
        Result.FGpu.SetState(F.ReadString('CUDA', 'State', ''));
        Result.FWeights := nil;
      end else for I := 0 to High(Result.FWeights) do begin
        Result.FWeights[I] := ReadReal(F.ReadString('Weights', IntToStr(I), ''));
        Result.Velocity[I] := ReadReal(F.ReadString('Momentum', IntToStr(I), '0'));
      end;
    except Result.Free; Result := nil; raise; end;
  finally F.Free; Header.Free; end;
end;

function Evaluate(Net: TNeuralNet; Data: TMarketData; Split: TDataSplit; Limit: Integer;
  CommonWindow: Integer; ContinueCalculation: TContinueCalculation): TMetrics;
var A, B, I, J, Count, Width, Step, N, Correct, Origin: Integer; X, Batch, Targets, Predictions: TVector; Y, P, Baseline: Double;
begin
  FillChar(Result, SizeOf(Result), 0);
  Net.Bounds(Data,Split,A,B,CommonWindow);
  Step := 1; if Limit > 0 then Step := Max(1, (B - A + 1) div Limit);
  I := A; N := 0; Correct := 0;
  Width := Net.Genome.WindowSize * InputFeatures(Net.Genome.InputMode);
  while I <= B do begin
    if Assigned(ContinueCalculation) and not ContinueCalculation() then Exit;
    Count := Min(Net.BatchCapacity, (B - I) div Step + 1);
    SetLength(Batch, Count * Width); SetLength(Targets, Count);
    for J := 0 to Count - 1 do begin
      Net.Sample(Data, I, X, Targets[J]);
      Move(X[0], Batch[J * Width], Width * SizeOf(Double)); Inc(I, Step);
    end;
    Predictions := Net.PredictBatch(Batch, Count);
    for J := 0 to Count - 1 do begin
      Origin := I - (Count - J) * Step;
      Baseline := 0;
      if Net.Genome.InputMode = imFourierQuality then begin
        P := QualityScore(Predictions[J]); Y := QualityScore(Targets[J]); Baseline := Net.QualityBaseline;
      end else begin
        P := Net.OutputReturn(Data, Origin, Predictions[J]) / Net.PriceScale;
        Y := Net.TargetReturn(Data, Origin, Targets[J]) / Net.PriceScale;
      end;
      Result.MSE := Result.MSE + Sqr(P - Y);
      Result.MAE := Result.MAE + Abs(P - Y); Result.BaselineMSE := Result.BaselineMSE + Sqr(Y-Baseline);
      if Net.Genome.InputMode = imFourierQuality then begin
        if (P >= Net.Genome.Fourier.AcceptQuality) = (Y >= Net.Genome.Fourier.AcceptQuality) then Inc(Correct);
      end else if ((P > 0) and (Y > 0)) or ((P < 0) and (Y < 0)) then Inc(Correct);
      Inc(N);
    end;
  end;
  Result.Count := N; Result.MSE := Result.MSE / N; Result.MAE := Result.MAE / N;
  Result.BaselineMSE := Result.BaselineMSE / N;
  Result.DirectionAccuracy := Correct / N;
  Result.Skill := 1 - Result.MSE / Max(1e-12, Result.BaselineMSE);
end;

end.
