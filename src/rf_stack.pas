unit rf_stack;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses SysUtils, Math, rf_types;

type
  TLayerWork = record
    Spec: TLayerSpec;
    Inputs, Outputs, Base, GateSize, GateCount, Recurrent: Integer;
    State, Gates, Cell: TVector;
  end;
  TStackNetwork = class
  private
    FLayers: array of TLayerWork;
    FSteps, FInputs, FOutputBase, FParameters: Integer;
    FRaw: TVector;
    function InputValue(Layer, TimeIndex, Index: Integer): Double;
    function PreviousValue(Layer, TimeIndex, Index: Integer): Double;
    function Affine(const W: TVector; Layer, TimeIndex, Neuron, Gate: Integer;
      ResetCandidate: Boolean = False): Double;
  public
    constructor Create(const G: TGenome);
    procedure InitializeWeights(Seed: LongWord; out W: TVector);
    function Predict(const W, X: TVector): Double;
    function Gradient(const W, X: TVector; Target: Double; out Grad: TVector): Double;
    property ParameterCount: Integer read FParameters;
  end;

implementation

function Sigmoid(X: Double): Double;
begin
  if X >= 0 then Result := 1 / (1 + Exp(-X))
  else begin X := Exp(X); Result := X / (1 + X); end;
end;

function Activate(X: Double; Kind: TActivation): Double;
begin
  case Kind of
    acTanh: Result := Tanh(X);
    acSigmoid: Result := Sigmoid(X);
    acReLU: if X > 0 then Result := X else Result := 0;
    acLinear: Result := X;
    acLeakyReLU: if X >= 0 then Result := X else Result := 0.01 * X;
  end;
end;

function Derivative(Output: Double; Kind: TActivation): Double;
begin
  case Kind of
    acTanh: Result := 1 - Sqr(Output);
    acSigmoid: Result := Output * (1 - Output);
    acReLU: if Output > 0 then Result := 1 else Result := 0;
    acLinear: Result := 1;
    acLeakyReLU: if Output >= 0 then Result := 1 else Result := 0.01;
  end;
end;

constructor TStackNetwork.Create(const G: TGenome);
var S: TGenome; I, Width, Offset: Integer;
begin
  inherited Create; ValidateTopology(G); S := EffectiveGenome(G);
  FSteps := G.WindowSize; FInputs := InputFeatures(G.InputMode);
  if FlattenedInput(G) then begin FSteps := 1; FInputs := G.WindowSize * InputFeatures(G.InputMode); end;
  SetLength(FLayers, S.LayerCount); Width := FInputs; Offset := 0;
  for I := 0 to High(FLayers) do with FLayers[I] do begin
    Spec := S.Layers[I]; Inputs := Width; Outputs := Spec.Neurons;
    Base := Offset; Recurrent := Outputs;
    if Spec.Kind = lkDense then Recurrent := 0;
    GateCount := 1;
    if Spec.Kind = lkGRU then GateCount := 3 else if Spec.Kind = lkLSTM then GateCount := 4;
    GateSize := Outputs * (Inputs + Recurrent + 1);
    Inc(Offset, GateSize * GateCount); Width := Outputs;
    SetLength(State, FSteps * Outputs); SetLength(Gates, FSteps * Outputs * GateCount);
    if Spec.Kind = lkLSTM then SetLength(Cell, FSteps * Outputs);
  end;
  FOutputBase := Offset; FParameters := Offset + Width + 1;
end;

procedure TStackNetwork.InitializeWeights(Seed: LongWord; out W: TVector);
var Rng: TRandomStream; L, I, J, K, N: Integer; Scale: Double;
begin
  SetLength(W, FParameters); Rng := TRandomStream.Create(Seed);
  try
    for L := 0 to High(FLayers) do with FLayers[L] do begin
      Scale := Sqrt(2 / (Inputs + Outputs));
      for J := 0 to GateCount - 1 do begin
        K := Base + J * GateSize; N := Outputs * (Inputs + Recurrent);
        for I := 0 to N - 1 do W[K + I] := Rng.Gaussian * Scale;
        for I := 0 to Outputs - 1 do begin
          W[K + N + I] := 0;
          if (Spec.Kind = lkLSTM) and (J = 1) then W[K + N + I] := 1;
        end;
      end;
    end;
    N := FLayers[High(FLayers)].Outputs; Scale := Sqrt(2 / (N + 1));
    for I := 0 to N - 1 do W[FOutputBase + I] := Rng.Gaussian * Scale;
    W[FParameters - 1] := 0;
  finally Rng.Free; end;
end;

function TStackNetwork.InputValue(Layer, TimeIndex, Index: Integer): Double;
begin
  if Layer = 0 then Result := FRaw[TimeIndex * FInputs + Index]
  else Result := FLayers[Layer - 1].State[TimeIndex * FLayers[Layer - 1].Outputs + Index];
end;

function TStackNetwork.PreviousValue(Layer, TimeIndex, Index: Integer): Double;
begin
  if TimeIndex = 0 then Result := 0
  else Result := FLayers[Layer].State[(TimeIndex - 1) * FLayers[Layer].Outputs + Index];
end;

function TStackNetwork.Affine(const W: TVector; Layer, TimeIndex, Neuron, Gate: Integer;
  ResetCandidate: Boolean): Double;
var I, K, H: Integer; V: Double;
begin
  with FLayers[Layer] do begin
    H := Outputs; K := Base + Gate * GateSize;
    Result := W[K + H * (Inputs + Recurrent) + Neuron];
    for I := 0 to Inputs - 1 do Result := Result + W[K + Neuron * Inputs + I] * InputValue(Layer, TimeIndex, I);
    for I := 0 to Recurrent - 1 do begin
      V := PreviousValue(Layer, TimeIndex, I);
      if ResetCandidate then V := V * Gates[(TimeIndex * GateCount + 1) * H + I];
      Result := Result + W[K + H * Inputs + Neuron * H + I] * V;
    end;
  end;
end;

function TStackNetwork.Predict(const W, X: TVector): Double;
var L, T, I, H, K, P: Integer; Z, R, N, C, PrevC: Double;
begin
  if (Length(W) <> FParameters) or (Length(X) <> FSteps * FInputs) then
    raise Exception.Create('Stack input or weight shape mismatch');
  FRaw := X;
  for L := 0 to High(FLayers) do with FLayers[L] do begin
    H := Outputs;
    for T := 0 to FSteps - 1 do begin
      K := T * H; P := T * GateCount * H;
      case Spec.Kind of
        lkDense, lkRNN:
          for I := 0 to H - 1 do State[K + I] := Activate(Affine(W, L, T, I, 0), Spec.Activation);
        lkGRU: begin
          for I := 0 to H - 1 do begin
            Gates[P + I] := Sigmoid(Affine(W, L, T, I, 0));
            Gates[P + H + I] := Sigmoid(Affine(W, L, T, I, 1));
          end;
          for I := 0 to H - 1 do begin
            Z := Gates[P + I]; N := Tanh(Affine(W, L, T, I, 2, True));
            Gates[P + 2 * H + I] := N;
            State[K + I] := Z * PreviousValue(L, T, I) + (1 - Z) * N;
          end;
        end;
        lkLSTM:
          for I := 0 to H - 1 do begin
            Z := Sigmoid(Affine(W, L, T, I, 0));
            R := Sigmoid(Affine(W, L, T, I, 1));
            N := Sigmoid(Affine(W, L, T, I, 2));
            C := Tanh(Affine(W, L, T, I, 3));
            Gates[P + I] := Z; Gates[P + H + I] := R;
            Gates[P + 2 * H + I] := N; Gates[P + 3 * H + I] := C;
            PrevC := 0; if T > 0 then PrevC := Cell[K - H + I];
            Cell[K + I] := R * PrevC + Z * C;
            State[K + I] := N * Tanh(Cell[K + I]);
          end;
      end;
    end;
  end;
  L := High(FLayers); H := FLayers[L].Outputs; K := (FSteps - 1) * H;
  Result := W[FParameters - 1];
  for I := 0 to H - 1 do Result := Result + W[FOutputBase + I] * FLayers[L].State[K + I];
  if not Finite(Result) then raise Exception.Create('Stack produced a non-finite output');
end;

function TStackNetwork.Gradient(const W, X: TVector; Target: Double; out Grad: TVector): Double;
var L, T, I, J, H, K, P, Gate, Offset: Integer;
  ErrorValue, D, V, Z, R, N, Previous, DC, PrevC, TanC: Double;
  DH, DX, DP, DG, CarryC: TVector;
  procedure Accumulate(GateIndex: Integer; ResetCandidate: Boolean);
  var A, B, At, HN, INN: Integer; Delta, InputV: Double;
  begin
    with FLayers[L] do begin
      HN := Outputs; INN := Inputs; At := Base + GateIndex * GateSize;
      for A := 0 to HN - 1 do begin
        Delta := DG[GateIndex * HN + A];
        Grad[At + HN * (INN + Recurrent) + A] := Grad[At + HN * (INN + Recurrent) + A] + Delta;
        for B := 0 to INN - 1 do begin
          Grad[At + A * INN + B] := Grad[At + A * INN + B] + Delta * InputValue(L, T, B);
          DX[T * INN + B] := DX[T * INN + B] + W[At + A * INN + B] * Delta;
        end;
        for B := 0 to Recurrent - 1 do begin
          InputV := PreviousValue(L, T, B);
          if ResetCandidate then InputV := InputV * Gates[P + HN + B];
          Grad[At + HN * INN + A * HN + B] := Grad[At + HN * INN + A * HN + B] + Delta * InputV;
          if not ResetCandidate then DP[B] := DP[B] + W[At + HN * INN + A * HN + B] * Delta;
        end;
      end;
    end;
  end;
begin
  ErrorValue := Predict(W, X) - Target; Result := 0.5 * Sqr(ErrorValue);
  SetLength(Grad, FParameters); FillChar(Grad[0], Length(Grad) * SizeOf(Double), 0);
  L := High(FLayers); H := FLayers[L].Outputs; K := (FSteps - 1) * H;
  SetLength(DH, FSteps * H);
  for I := 0 to H - 1 do begin
    Grad[FOutputBase + I] := ErrorValue * FLayers[L].State[K + I];
    DH[K + I] := ErrorValue * W[FOutputBase + I];
  end;
  Grad[FParameters - 1] := ErrorValue;
  for L := High(FLayers) downto 0 do with FLayers[L] do begin
    H := Outputs;
    SetLength(DX, FSteps * Inputs); FillChar(DX[0], Length(DX) * SizeOf(Double), 0);
    SetLength(DP, H); SetLength(DG, H * GateCount);
    SetLength(CarryC, H); FillChar(CarryC[0], H * SizeOf(Double), 0);
    for T := FSteps - 1 downto 0 do begin
      K := T * H; P := T * H * GateCount;
      FillChar(DP[0], H * SizeOf(Double), 0); FillChar(DG[0], Length(DG) * SizeOf(Double), 0);
      case Spec.Kind of
        lkDense, lkRNN: begin
          for I := 0 to H - 1 do DG[I] := DH[K + I] * Derivative(State[K + I], Spec.Activation);
          Accumulate(0, False);
        end;
        lkGRU: begin
          for I := 0 to H - 1 do begin
            D := DH[K + I]; Z := Gates[P + I]; N := Gates[P + 2 * H + I];
            Previous := PreviousValue(L, T, I);
            DG[I] := D * (Previous - N) * Z * (1 - Z);
            DG[2 * H + I] := D * (1 - Z) * (1 - N * N);
            DP[I] := D * Z;
          end;
          Offset := Base + 2 * GateSize + H * Inputs;
          for I := 0 to H - 1 do begin
            V := 0; for J := 0 to H - 1 do V := V + W[Offset + J * H + I] * DG[2 * H + J];
            R := Gates[P + H + I]; Previous := PreviousValue(L, T, I);
            DG[H + I] := V * Previous * R * (1 - R); DP[I] := DP[I] + V * R;
          end;
          Accumulate(0, False); Accumulate(1, False); Accumulate(2, True);
        end;
        lkLSTM: begin
          for I := 0 to H - 1 do begin
            D := DH[K + I]; Z := Gates[P + I]; R := Gates[P + H + I];
            N := Gates[P + 2 * H + I]; V := Gates[P + 3 * H + I];
            TanC := Tanh(Cell[K + I]); DC := CarryC[I] + D * N * (1 - TanC * TanC);
            PrevC := 0; if T > 0 then PrevC := Cell[K - H + I];
            DG[I] := DC * V * Z * (1 - Z);
            DG[H + I] := DC * PrevC * R * (1 - R);
            DG[2 * H + I] := D * TanC * N * (1 - N);
            DG[3 * H + I] := DC * Z * (1 - V * V);
            CarryC[I] := DC * R;
          end;
          for Gate := 0 to 3 do Accumulate(Gate, False);
        end;
      end;
      if (T > 0) and (Recurrent > 0) then
        for I := 0 to H - 1 do DH[K - H + I] := DH[K - H + I] + DP[I];
    end;
    DH := DX; DX := nil;
  end;
end;

end.
