unit rf_types;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses SysUtils, Math;

const
  FeatureCount = 5;
  MaxPopulation = 32;
  FeatureVersion = 1;
  WindowFeatureCount = 9;
  FourierFeatureCount = 16;
  MaxWindowSize = 1024;
  MaxHiddenLayers = 32;
  MaxLayerNeurons = 512;

type
  TVector = array of Double;
  TNetKind = (nkBPN, nkRNN, nkGRU, nkLSTM, nkStack);
  TLayerKind = (lkDense, lkRNN, lkGRU, lkLSTM);
  TActivation = (acTanh, acSigmoid, acReLU, acLinear, acLeakyReLU);
  TLayerSpec = record
    Kind: TLayerKind;
    Neurons: Integer;
    Activation: TActivation;
  end;
  TLayerSpecs = array[0..MaxHiddenLayers - 1] of TLayerSpec;
  TDataSplit = (dsTrain, dsValidation, dsTest);
  TInputMode = (imReturns, imPriceWindow, imFourierQuality);
  TFourierConfig = record
    HistoryBars, WindowMultiplier, Harmonics, WeightMode, MaxIterations: Integer;
    HalfLife, ToleranceATR, AcceptQuality: Double;
  end;
  TGenome = record
    ID, ParentID, Generation, WindowSize, HiddenSize: Integer;
    Kind: TNetKind;
    Rate, Momentum: Double;
    Seed: LongWord;
    LayerCount: Integer;
    Layers: TLayerSpecs;
    UseGPU: Boolean;
    InputMode: TInputMode;
    Fourier: TFourierConfig;
  end;
  TRandomStream = class
  private
    FState: LongWord;
  public
    constructor Create(ASeed: LongWord);
    function Uniform: Double;
    function Gaussian: Double;
    function Pick(N: Integer): Integer;
  end;
  TMetrics = record
    MSE, BaselineMSE, MAE, DirectionAccuracy, Skill: Double;
    Count: Integer;
  end;
  TScore = record
    Genome: TGenome;
    Epoch: Integer;
    TrainLoss: Double;
    Validation: TMetrics;
    Status: string;
  end;
  TScores = array of TScore;
  TRunConfig = record
    Population, Workers, Generations, EpochsPerGeneration, SamplesPerEpoch: Integer;
    WindowSize, HiddenSize, Horizon: Integer;
    InputMode: TInputMode;
    Fourier: TFourierConfig;
    ChampionPasses: Integer;
    Seed: LongWord;
    Rate, Mutation: Double;
    Family: Integer; { 0 = mixed, 1 = BPN, 2 = Elman, 3 = GRU }
    CustomTopology, TopologyMutation, TopologyGPU: Boolean;
    LayerCount: Integer;
    Layers: TLayerSpecs;
  end;
  TRunMessages = array of string;
  TRunSnapshot = record
    Running, Paused, Finished: Boolean;
    Generation, CompletedJobs, TotalJobs: Integer;
    Refining: Boolean;
    RefinePass, RefinePasses, RefineSamples, RefineTotal: Integer;
    RefineCompleted, RefineSelectedPass: Integer;
    RefineBaselineMSE: Double;
    RefineBaselineReady: Boolean;
    TrainingWindows, ValidationWindows, ElapsedMS: QWord;
    Messages: TRunMessages;
    MessageText, ErrorText: string;
    Scores: TScores;
    LossHistory, ValidationHistory: TVector;
    Champion: TGenome;
    ChampionMetrics: TMetrics;
    WindowOrigin, WindowSize, WindowHorizon, WindowModelID: Integer;
    WindowMode: TInputMode;
    WindowPrediction, WindowTarget: Double;
    WindowQuality, WindowActualQuality: Double;
    WindowFourier: TFourierConfig;
    WindowInputs: TVector;
  end;

function DefaultRunConfig: TRunConfig;
function DefaultFourierConfig: TFourierConfig;
function ResolveFourier(const C: TFourierConfig; WindowSize: Integer): TFourierConfig;
procedure ValidateFourier(const C: TFourierConfig);
function QualityScore(Logit: Double): Double;
function QualityLogit(Score: Double): Double;
function InputFeatures(Mode: TInputMode): Integer;
function FeatureName(Mode: TInputMode; Index: Integer): string;
function InputModeName(Mode: TInputMode): string;
function KindName(K: TNetKind): string;
function LayerKindName(K: TLayerKind): string;
function ActivationName(A: TActivation): string;
function EffectiveGenome(const G: TGenome): TGenome;
function FlattenedInput(const G: TGenome): Boolean;
function SameTopology(const A, B: TGenome): Boolean;
function TopologyText(const G: TGenome): string;
function HiddenNeuronCount(const G: TGenome): Integer;
procedure ValidateTopology(const G: TGenome);
function InvariantSettings: TFormatSettings;
function RealText(X: Double): string;
function ReadReal(const S: string): Double;
function Finite(X: Double): Boolean;
function Clamp(X, Lo, Hi: Double): Double;

implementation

function DefaultFourierConfig: TFourierConfig;
begin
  Result.HistoryBars := 512; Result.WindowMultiplier := 0;
  Result.Harmonics := 12; Result.WeightMode := 1; Result.MaxIterations := 32;
  Result.HalfLife := 240; Result.ToleranceATR := 1; Result.AcceptQuality := 0.5;
end;

procedure ValidateFourier(const C: TFourierConfig);
begin
  if (C.HistoryBars < 32) or (C.HistoryBars > 32768) or
    (C.WindowMultiplier < 0) or (C.WindowMultiplier > 100) or
    (C.Harmonics < 1) or (C.Harmonics > 200) or
    (C.WeightMode < 0) or (C.WeightMode > 4) or
    (C.MaxIterations < 4) or (C.MaxIterations > 256) or
    not Finite(C.HalfLife) or (C.HalfLife < 1) or
    not Finite(C.ToleranceATR) or (C.ToleranceATR < 0.01) or (C.ToleranceATR > 100) or
    not Finite(C.AcceptQuality) or (C.AcceptQuality < 0) or (C.AcceptQuality > 1) then
    raise Exception.Create('Neplatné nastavení Fourierovy predikce');
end;

function ResolveFourier(const C: TFourierConfig; WindowSize: Integer): TFourierConfig;
begin
  Result := C;
  if C.WindowMultiplier > 0 then Result.HistoryBars := WindowSize * C.WindowMultiplier;
  { Historie FT se zmrazi pro cely experiment. Mutace okna NN ji nesmi prepisovat. }
  ValidateFourier(Result);
end;

function QualityScore(Logit: Double): Double;
begin
  if Logit >= 0 then Result := 1 / (1 + Exp(-Logit))
  else begin Logit := Exp(Logit); Result := Logit / (1 + Logit); end;
end;

function QualityLogit(Score: Double): Double;
begin
  Score := Clamp(Score, 0.0001, 0.9999);
  Result := Ln(Score / (1 - Score));
end;

function InputFeatures(Mode: TInputMode): Integer;
begin
  case Mode of
    imPriceWindow: Result := WindowFeatureCount;
    imFourierQuality: Result := FourierFeatureCount;
    else Result := FeatureCount;
  end;
end;

function FeatureName(Mode: TInputMode; Index: Integer): string;
const OldNames: array[0..4] of string = ('log C', 'body', 'range', 'd VOL', 'C pos.');
  WindowNames: array[0..8] of string = ('OPEN', 'HIGH', 'LOW', 'CLOSE', 'sin hod', 'cos hod', 'sin den', 'cos den', 'log VOL');
  FourierNames: array[0..6] of string = ('FT fit', 'FT chyba', 'FT budoucí', 'FT sklon', 'FT RMSE', 'FT harmon.', 'FT frekv.');
begin
  if Mode = imFourierQuality then begin
    Index := Index mod FourierFeatureCount;
    if Index < 9 then Result := WindowNames[Index] else Result := FourierNames[Index - 9];
  end else if Mode = imPriceWindow then Result := WindowNames[Index mod WindowFeatureCount]
  else Result := OldNames[Index mod FeatureCount];
end;

function InputModeName(Mode: TInputMode): string;
begin
  if Mode = imFourierQuality then Result := 'Fourierova křivka / NN hodnotí kvalitu FT'
  else if Mode = imPriceWindow then Result := 'Posuvné OHLC okno / cena OHLC4'
  else Result := 'Výnosové příznaky / close';
end;

constructor TRandomStream.Create(ASeed: LongWord);
begin
  inherited Create;
  FState := ASeed;
end;

function TRandomStream.Uniform: Double;
begin
  { Kazde vlakno ma vlastni kostky. Globalni Random by nam delal odbory. }
  FState := LongWord((QWord(FState) * 1664525 + 1013904223) and $FFFFFFFF);
  Result := (FState + 0.5) / 4294967296.0;
end;

function TRandomStream.Gaussian: Double;
begin
  Result := Sqrt(-2 * Ln(Uniform)) * Cos(2 * Pi * Uniform);
end;

function TRandomStream.Pick(N: Integer): Integer;
begin
  if N <= 0 then raise Exception.Create('Invalid random range');
  Result := Trunc(Uniform * N);
end;

function DefaultRunConfig: TRunConfig;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Population := 8;
  Result.Workers := 4;
  Result.Generations := 12;
  Result.EpochsPerGeneration := 3;
  Result.SamplesPerEpoch := 128;
  Result.WindowSize := 250;
  Result.InputMode := imPriceWindow;
  Result.Fourier := DefaultFourierConfig;
  Result.HiddenSize := 12;
  Result.Horizon := 13;
  Result.ChampionPasses := 5;
  Result.Seed := 2015;
  Result.Rate := 0.003;
  Result.Mutation := 0.12;
  Result.Family := 0;
  Result.TopologyMutation := True;
  Result.LayerCount := 2;
  Result.Layers[0].Kind := lkRNN; Result.Layers[0].Neurons := 12;
  Result.Layers[0].Activation := acTanh;
  Result.Layers[1].Kind := lkDense; Result.Layers[1].Neurons := 8;
  Result.Layers[1].Activation := acTanh;
end;

function KindName(K: TNetKind): string;
begin
  case K of
    nkBPN: Result := 'BPN';
    nkRNN: Result := 'Elman RNN';
    nkGRU: Result := 'GRU';
    nkLSTM: Result := 'LSTM CUDA';
    nkStack: Result := 'Vlastni sit';
  end;
end;

function LayerKindName(K: TLayerKind): string;
begin
  case K of
    lkDense: Result := 'Dense / BPN'; lkRNN: Result := 'Elman RNN';
    lkGRU: Result := 'GRU'; lkLSTM: Result := 'LSTM';
  end;
end;

function ActivationName(A: TActivation): string;
begin
  case A of
    acTanh: Result := 'tanh'; acSigmoid: Result := 'sigmoid'; acReLU: Result := 'ReLU';
    acLinear: Result := 'linear'; acLeakyReLU: Result := 'leaky ReLU';
  end;
end;

function EffectiveGenome(const G: TGenome): TGenome;
begin
  Result := G;
  if G.Kind = nkStack then Exit;
  Result.LayerCount := 1; Result.UseGPU := G.Kind = nkLSTM;
  FillChar(Result.Layers, SizeOf(Result.Layers), 0);
  Result.Layers[0].Kind := TLayerKind(Ord(G.Kind));
  Result.Layers[0].Neurons := G.HiddenSize;
  Result.Layers[0].Activation := acTanh;
end;

function FlattenedInput(const G: TGenome): Boolean;
var S: TGenome; I: Integer;
begin
  S := EffectiveGenome(G); Result := True;
  for I := 0 to S.LayerCount - 1 do if S.Layers[I].Kind <> lkDense then Result := False;
end;

function SameTopology(const A, B: TGenome): Boolean;
var X, Y: TGenome; I: Integer;
begin
  X := EffectiveGenome(A); Y := EffectiveGenome(B);
  Result := (A.Kind = B.Kind) and (A.WindowSize = B.WindowSize) and
    (A.InputMode = B.InputMode) and
    (X.UseGPU = Y.UseGPU) and (X.LayerCount = Y.LayerCount);
  if not Result then Exit;
  for I := 0 to X.LayerCount - 1 do
    if (X.Layers[I].Kind <> Y.Layers[I].Kind) or
      (X.Layers[I].Neurons <> Y.Layers[I].Neurons) or
      (X.Layers[I].Activation <> Y.Layers[I].Activation) then Exit(False);
end;

function TopologyText(const G: TGenome): string;
var S: TGenome; I: Integer;
begin
  S := EffectiveGenome(G); Result := '';
  for I := 0 to S.LayerCount - 1 do begin
    if I > 0 then Result := Result + ' > ';
    Result := Result + LayerKindName(S.Layers[I].Kind) + '(' + IntToStr(S.Layers[I].Neurons) + ')';
    if S.Layers[I].Kind in [lkDense, lkRNN] then
      Result := Result + '/' + ActivationName(S.Layers[I].Activation);
  end;
end;

function HiddenNeuronCount(const G: TGenome): Integer;
var S: TGenome; I: Integer;
begin
  S := EffectiveGenome(G); Result := 0;
  for I := 0 to S.LayerCount - 1 do Inc(Result, S.Layers[I].Neurons);
end;

procedure ValidateTopology(const G: TGenome);
var S: TGenome; I, InputWidth, Gates, RecurrentWidth: Integer; Parameters: Int64;
begin
  S := EffectiveGenome(G);
  if (S.LayerCount < 1) or (S.LayerCount > MaxHiddenLayers) then
    raise Exception.CreateFmt('Hidden layer count must be between 1 and %d.', [MaxHiddenLayers]);
  if (Ord(G.InputMode) < 0) or (Ord(G.InputMode) > Ord(High(TInputMode))) then
    raise Exception.Create('Invalid input encoding');
  InputWidth := InputFeatures(G.InputMode); if FlattenedInput(G) then InputWidth := InputWidth * G.WindowSize;
  Parameters := 0;
  for I := 0 to S.LayerCount - 1 do with S.Layers[I] do begin
    if (Neurons < 1) or (Neurons > MaxLayerNeurons) or
      (Ord(Kind) < Ord(Low(TLayerKind))) or (Ord(Kind) > Ord(High(TLayerKind))) or
      (Ord(Activation) < Ord(Low(TActivation))) or (Ord(Activation) > Ord(High(TActivation))) then
      raise Exception.CreateFmt('Invalid definition of hidden layer %d.', [I + 1]);
    if (Kind in [lkGRU, lkLSTM]) and (Activation <> acTanh) then
      raise Exception.Create('GRU/LSTM use tanh candidates and sigmoid gates.');
    if S.UseGPU and (((Kind <> lkDense) and (Activation <> acTanh)) or (Activation = acLeakyReLU)) then
      raise Exception.Create('CUDA recurrent layers use tanh; CUDA Dense supports linear, tanh, ReLU and sigmoid.');
    Gates := 1; if Kind = lkGRU then Gates := 3 else if Kind = lkLSTM then Gates := 4;
    RecurrentWidth := Neurons; if Kind = lkDense then RecurrentWidth := 0;
    Inc(Parameters, Int64(Neurons) * Gates * (InputWidth + RecurrentWidth + 1));
    if S.UseGPU and (Kind = lkGRU) then Inc(Parameters, Neurons);
    InputWidth := Neurons;
  end;
  Inc(Parameters, InputWidth + 1);
  if Parameters > 16777216 then raise Exception.Create('Topology exceeds 16 million parameters per model.');
end;

function InvariantSettings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := #0;
end;

function RealText(X: Double): string;
begin
  { Str zachova 17 platnych mist Double i na Win64; FloatToStrF zde krati na 15. }
  Str(X:26, Result);
  Result := Trim(Result);
end;

function ReadReal(const S: string): Double;
begin
  Result := StrToFloat(Trim(S), InvariantSettings);
  if not Finite(Result) then raise Exception.Create('Non-finite number');
end;

function Finite(X: Double): Boolean;
begin
  Result := not IsNan(X) and not IsInfinite(X);
end;

function Clamp(X, Lo, Hi: Double): Double;
begin
  Result := Max(Lo, Min(Hi, X));
end;

end.
