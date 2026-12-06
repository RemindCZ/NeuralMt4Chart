unit rf_lstm;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, Dynlibs, Windows, rf_types;

type
  TParameterIndices = array of Integer;
  TLSTMModel = class
  private
    FHandle, FWindow, FHidden: Integer;
    FShape: TGenome;
    FGraph: Boolean;
    procedure Check(Code: Integer; const Operation: string);
    procedure ParseState(const State: string; Tokens: TStringList;
      out Indices: TParameterIndices; out Scales: TVector);
  public
    constructor Create(WindowSize, HiddenSize: Integer; Seed: LongWord; Mode: TInputMode = imReturns);
    constructor CreateTopology(const G: TGenome);
    destructor Destroy; override;
    function Predict(const X: TVector): Double;
    function PredictBatch(const X: TVector; Count: Integer): TVector;
    function TrainBatch(const X, Y: TVector; Count: Integer; Rate: Double): Double;
    function StateText: string;
    procedure SetState(const State: string);
    procedure Evolve(Rng: TRandomStream; Amount: Double; Other: TLSTMModel; ResetAll: Boolean);
    function ParameterCount: Integer;
    function Parameters(Limit: Integer = 0): TVector;
    procedure SetParameters(const Values: TVector);
  end;

procedure EnsureLSTM;
function LSTMVersion: Integer;
function LSTMHasBinaryWeights: Boolean;

implementation

type
  TAddDirectory = function(Path: PWideChar): Pointer; stdcall;
  TRemoveDirectory = function(Cookie: Pointer): LongBool; stdcall;
  TGetParameters = function(H: LongInt; Buffer: PDouble; Offset, Count: LongInt): LongInt; stdcall;
  TSetParameters = function(H: LongInt; Buffer: PDouble; Count: LongInt): LongInt; stdcall;
  TInt0 = function: LongInt; stdcall;
  TInt1 = function(H: LongInt): LongInt; stdcall;
  TVoid1 = procedure(H: LongInt); stdcall;
  TInt2 = function(H, Value: LongInt): LongInt; stdcall;
  TInt3 = function(H, A, B: LongInt): LongInt; stdcall;
  TGraphNode = function(H, Kind, Width, Activation: LongInt; Dropout: Double;
    Parents: PLongInt; ParentCount, Merge: LongInt): LongInt; stdcall;
  TLayer = function(H, Inputs, Outputs, Act, LN: LongInt; Drop: Double): LongInt; stdcall;
  TClip = function(H: LongInt; Clip: Double): LongInt; stdcall;
  TLoad = function(H: LongInt; X, Y: PDouble; Batch, Inputs, Outputs, Layout: LongInt): LongInt; stdcall;
  TPredict = function(H: LongInt; X: PDouble; Batch, Inputs, Layout: LongInt; Y: PDouble): LongInt; stdcall;
  TTrain = function(H, Epochs: LongInt; Target, Rate, Decay: Double): LongInt; stdcall;
  TResult = procedure(H: LongInt; MSE: PDouble; Epochs: PLongInt); stdcall;
  TGetState = function(H: LongInt; Buffer: PChar; Length: LongInt): LongInt; stdcall;
  TSetState = function(H: LongInt; Buffer: PChar): LongInt; stdcall;
  TError = procedure(Buffer: PWideChar; Length: LongInt); stdcall;

var Lib: TLibHandle = NilHandle;
  DNVersion, DNCreate: TInt0;
  DNFree: TVoid1; DNSequence, DNMiniBatch, DNOutput: TInt2;
  DNLayer: TLayer; DNClip: TClip; DNLoad: TLoad; DNPredict: TPredict;
  DNTrain: TTrain; DNResult: TResult; DNSave: TInt1; DNGetState: TGetState;
  DNSetState: TSetState; DNError: TError;
  DNBeginGraph, DNGraphOutput: TInt3; DNGraphNode: TGraphNode;
  DNWeightsVersion: TInt0; DNParameterCount: TInt1;
  DNGetParameters: TGetParameters; DNSetParameters: TSetParameters;
  LoaderLock: TRTLCriticalSection;

function ErrorText: string;
var Buf: array[0..1023] of WideChar;
begin
  FillChar(Buf, SizeOf(Buf), 0);
  if Assigned(DNError) then DNError(@Buf[0], Length(Buf));
  Result := UTF8Encode(WideString(PWideChar(@Buf[0])));
end;

procedure EnsureLSTM;
const SearchDllLoadDir = $100; SearchDefaultDirs = $1000;
var FileName, CudaPath: string; WideFile, WideCuda: UnicodeString;
  AddDirectory: TAddDirectory; RemoveDirectory: TRemoveDirectory; Cookie: Pointer;
  Kernel: HMODULE; LoadError: LongWord;
  procedure Bind(var Fn; const Name: string);
  var P: Pointer;
  begin
    P := GetProcedureAddress(Lib, Name);
    if P = nil then raise Exception.Create('LSTM DLL is missing ' + Name);
    Pointer(Fn) := P;
  end;
begin
  EnterCriticalSection(LoaderLock);
  try
  if Lib <> NilHandle then Exit;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  if SizeOf(Pointer) <> 8 then raise Exception.Create('RemindCZ CUDA LSTM requires the 64-bit build of NN-Remind.');
  FileName := ExtractFilePath(ParamStr(0)) + 'MQL5GPULibrary_LSTM.dll';
  if not FileExists(FileName) then raise Exception.Create('Missing MQL5GPULibrary_LSTM.dll next to the executable. Run build-lstm.ps1.');
  WideFile := UTF8Decode(ExpandFileName(FileName));
  { Nejdrive sousedni runtime. Instalace celeho Toolkitu neni povinna vybava ZIPu. }
  Lib := LoadLibraryExW(PWideChar(WideFile), 0, SearchDllLoadDir or SearchDefaultDirs);
  LoadError := GetLastError;
  if Lib = NilHandle then begin
    CudaPath := SysUtils.GetEnvironmentVariable('CUDA_PATH');
    if CudaPath = '' then CudaPath := 'C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.0';
    if FileExists(CudaPath + '\bin\x64\cudart64_13.dll') then CudaPath := CudaPath + '\bin\x64'
    else CudaPath := CudaPath + '\bin';
    Kernel := GetModuleHandle('kernel32.dll');
    Pointer(AddDirectory) := Windows.GetProcAddress(Kernel, 'AddDllDirectory');
    Pointer(RemoveDirectory) := Windows.GetProcAddress(Kernel, 'RemoveDllDirectory');
    if Assigned(AddDirectory) and Assigned(RemoveDirectory) and DirectoryExists(CudaPath) then begin
      WideCuda := UTF8Decode(CudaPath); Cookie := AddDirectory(PWideChar(WideCuda));
      if Cookie <> nil then try
        Lib := LoadLibraryExW(PWideChar(WideFile), 0, SearchDllLoadDir or SearchDefaultDirs);
        LoadError := GetLastError;
      finally RemoveDirectory(Cookie); end;
    end;
  end;
  if Lib = NilHandle then raise Exception.Create('Cannot load LSTM DLL. Check NVIDIA driver, CUDA runtime and Visual C++ x64 runtime. Windows error: ' + IntToStr(LoadError));
  try
    Bind(DNVersion, 'DN_GetVersion'); Bind(DNCreate, 'DN_Create'); Bind(DNFree, 'DN_Free');
    Bind(DNSequence, 'DN_SetSequenceLength'); Bind(DNMiniBatch, 'DN_SetMiniBatchSize');
    Bind(DNOutput, 'DN_SetOutputDim'); Bind(DNLayer, 'DN_AddLayerEx'); Bind(DNClip, 'DN_SetGradClip');
    Bind(DNLoad, 'DN_LoadBatch'); Bind(DNPredict, 'DN_PredictBatch'); Bind(DNTrain, 'DN_Train');
    Bind(DNResult, 'DN_GetTrainingResult'); Bind(DNSave, 'DN_SaveState');
    Bind(DNGetState, 'DN_GetState'); Bind(DNSetState, 'DN_LoadState'); Bind(DNError, 'DN_GetError');
    Bind(DNBeginGraph, 'DN_BeginGraph'); Bind(DNGraphNode, 'DN_AddGraphNode');
    Bind(DNGraphOutput, 'DN_SetGraphOutput');
    Pointer(DNWeightsVersion) := GetProcedureAddress(Lib, 'DN_GetWeightsVersion');
    DNParameterCount := nil; DNGetParameters := nil; DNSetParameters := nil;
    if Assigned(DNWeightsVersion) then begin
      if DNWeightsVersion() <> 1 then raise Exception.Create('Unsupported binary GPU weights extension');
      Bind(DNParameterCount, 'DN_ParameterCount'); Bind(DNGetParameters, 'DN_GetParameters');
      Bind(DNSetParameters, 'DN_SetParameters');
    end;
    if DNVersion() < 20300 then raise Exception.Create('CUDA LSTM 2.3.0 or newer is required.');
  except
    UnloadLibrary(Lib); Lib := NilHandle; raise;
  end;
  finally LeaveCriticalSection(LoaderLock); end;
end;

function LSTMVersion: Integer;
begin EnsureLSTM; Result := DNVersion(); end;

function LSTMHasBinaryWeights: Boolean;
begin EnsureLSTM; Result := Assigned(DNGetParameters) and Assigned(DNSetParameters); end;

procedure TLSTMModel.Check(Code: Integer; const Operation: string);
begin
  if Code <> 1 then raise Exception.Create('LSTM ' + Operation + ': ' + ErrorText);
end;

constructor TLSTMModel.Create(WindowSize, HiddenSize: Integer; Seed: LongWord; Mode: TInputMode);
var Rng: TRandomStream;
begin
  inherited Create; EnsureLSTM;
  FillChar(FShape, SizeOf(FShape), 0);
  FShape.InputMode := Mode; FShape.Kind := nkLSTM; FShape.WindowSize := WindowSize; FShape.HiddenSize := HiddenSize;
  FShape := EffectiveGenome(FShape); FGraph := False;
  FWindow := WindowSize; FHidden := HiddenSize; FHandle := DNCreate();
  if FHandle <= 0 then raise Exception.Create('LSTM create: ' + ErrorText);
  Check(DNSequence(FHandle, WindowSize), 'sequence');
  Check(DNMiniBatch(FHandle, 32), 'minibatch');
  Check(DNLayer(FHandle, InputFeatures(FShape.InputMode), HiddenSize, 0, 0, 0), 'layer');
  Check(DNOutput(FHandle, 1), 'output'); Check(DNClip(FHandle, 5), 'gradient clip');
  Rng := TRandomStream.Create(Seed);
  try Evolve(Rng, 1, nil, True); finally Rng.Free; end;
end;

function GPUActivation(A: TActivation): Integer;
begin
  case A of
    acTanh: Result := 1; acSigmoid: Result := 3; acReLU: Result := 2; acLinear: Result := 0;
    else raise Exception.Create('Unsupported CUDA activation');
  end;
end;

function GPUDiskType(K: TLayerKind): Integer;
begin
  case K of lkDense: Result := 3; lkRNN: Result := 0; lkGRU: Result := 1; lkLSTM: Result := 2; end;
end;

constructor TLSTMModel.CreateTopology(const G: TGenome);
var I, Kind, Activation, Width, Steps, Node: Integer; Parent: LongInt;
  Rng: TRandomStream;
begin
  inherited Create; ValidateTopology(G); EnsureLSTM;
  FGraph := True; FShape := EffectiveGenome(G); FWindow := G.WindowSize;
  FHidden := G.Layers[0].Neurons; FHandle := DNCreate();
  if FHandle <= 0 then raise Exception.Create('CUDA graph create: ' + ErrorText);
  Width := InputFeatures(FShape.InputMode); Steps := FWindow;
  if FlattenedInput(G) then begin Width := FWindow * InputFeatures(FShape.InputMode); Steps := 1; end;
  Check(DNBeginGraph(FHandle, Width, Steps), 'begin graph');
  Check(DNMiniBatch(FHandle, 32), 'minibatch');
  for I := 0 to G.LayerCount - 1 do begin
    case G.Layers[I].Kind of lkLSTM: Kind := 0; lkGRU: Kind := 1; lkRNN: Kind := 2; lkDense: Kind := 3; end;
    Activation := 0; if G.Layers[I].Kind = lkDense then Activation := GPUActivation(G.Layers[I].Activation);
    Parent := I - 1;
    Node := DNGraphNode(FHandle, Kind, G.Layers[I].Neurons, Activation, 0, @Parent, 1, 0);
    if Node <> I then raise Exception.Create('CUDA graph layer: ' + ErrorText);
  end;
  Check(DNGraphOutput(FHandle, G.LayerCount - 1, 1), 'graph output');
  Check(DNClip(FHandle, 5), 'gradient clip');
  Rng := TRandomStream.Create(G.Seed);
  try Evolve(Rng, 1, nil, True); finally Rng.Free; end;
end;

destructor TLSTMModel.Destroy;
begin
  if (FHandle > 0) and Assigned(DNFree) then DNFree(FHandle);
  inherited Destroy;
end;

function TLSTMModel.PredictBatch(const X: TVector; Count: Integer): TVector;
var I: Integer;
begin
  if (Count < 1) or (Int64(Count) * FWindow * InputFeatures(FShape.InputMode) <> Length(X)) then
    raise Exception.Create('Invalid prediction batch shape');
  SetLength(Result, Count);
  Check(DNPredict(FHandle, @X[0], Count, FWindow * InputFeatures(FShape.InputMode), 0, @Result[0]), 'batch prediction');
  for I := 0 to Count - 1 do if not Finite(Result[I]) then
    raise Exception.Create('Non-finite batch prediction');
end;

function TLSTMModel.Predict(const X: TVector): Double;
begin
  if Length(X) <> FWindow * InputFeatures(FShape.InputMode) then raise Exception.Create('LSTM input shape mismatch');
  Result := 0; Check(DNPredict(FHandle, @X[0], 1, Length(X), 0, @Result), 'prediction');
  if not Finite(Result) then raise Exception.Create('Non-finite LSTM output');
end;

function TLSTMModel.TrainBatch(const X, Y: TVector; Count: Integer; Rate: Double): Double;
var Epochs: LongInt;
begin
  if (Count < 1) or (Length(X) <> Count * FWindow * InputFeatures(FShape.InputMode)) or (Length(Y) <> Count) then
    raise Exception.Create('LSTM batch shape mismatch');
  Check(DNLoad(FHandle, @X[0], @Y[0], Count, FWindow * InputFeatures(FShape.InputMode), 1, 0), 'load batch');
  Check(DNTrain(FHandle, 1, 0, Rate, 0), 'training');
  Epochs := 0; Result := 0; DNResult(FHandle, @Result, @Epochs);
  if not Finite(Result) then raise Exception.Create('Non-finite LSTM loss');
  Result := 0.5 * Result;
end;

function TLSTMModel.StateText: string;
var N: Integer;
begin
  N := DNSave(FHandle);
  if (N < 2) or (N > 512 * 1024 * 1024) then raise Exception.Create('LSTM serialization failed: ' + ErrorText);
  SetLength(Result, N); Check(DNGetState(FHandle, PChar(Result), N), 'get state');
  SetLength(Result, N - 1);
end;

procedure TLSTMModel.SetState(const State: string);
var Header: TStringList; Indices: TParameterIndices; Scales: TVector;
begin
  Header := TStringList.Create;
  try
    ParseState(State, Header, Indices, Scales);
    Check(DNSetState(FHandle, PChar(State)), 'load state');
  finally Header.Free; end;
end;

procedure TLSTMModel.ParseState(const State: string; Tokens: TStringList;
  out Indices: TParameterIndices; out Scales: TVector);
var P, L, Width, H, Gates, Steps, Recurrent, NWeights, NBias, Act: Integer;
  Scale: Double;
  function Next: string;
  begin
    if P >= Tokens.Count then raise Exception.Create('Truncated CUDA checkpoint');
    Result := Tokens[P]; Inc(P);
  end;
  function Number: Integer;
  begin Result := StrToInt(Next); end;
  procedure Expect(const Value: string);
  begin if Next <> Value then raise Exception.Create('CUDA checkpoint field mismatch: ' + Value); end;
  procedure Equal(Expected: Integer);
  begin if Number <> Expected then raise Exception.Create('CUDA checkpoint does not match model topology'); end;
  procedure AppendParameters(N: Integer; InitScale: Double);
  var I, Start: Integer;
  begin
    if (N < 0) or (N > Tokens.Count - P) then raise Exception.Create('Truncated CUDA weights');
    Start := Length(Indices); SetLength(Indices, Start + N); SetLength(Scales, Start + N);
    for I := 0 to N - 1 do begin Indices[Start + I] := P + I; Scales[Start + I] := InitScale; end;
    Inc(P, N);
  end;
begin
  Tokens.Clear; ExtractStrings([' ', #9, #10, #13], [], PChar(State), Tokens);
  P := 0; Indices := nil; Scales := nil;
  if FGraph then Expect('SEQMODEL_V4') else Expect('SEQMODEL_V3');
  Steps := FWindow; Width := InputFeatures(FShape.InputMode);
  if FGraph and FlattenedInput(FShape) then begin Steps := 1; Width := FWindow * InputFeatures(FShape.InputMode); end;
  Expect('SEQ_LEN'); Equal(Steps);
  if FGraph then begin Expect('INPUT'); Equal(Width); end;
  Expect('LAYERS'); Equal(FShape.LayerCount);
  for L := 0 to FShape.LayerCount - 1 do begin
    H := FShape.Layers[L].Neurons;
    Equal(GPUDiskType(FShape.Layers[L].Kind)); Equal(Width); Equal(H);
    if ReadReal(Next) <> 0 then raise Exception.Create('Unexpected dropout in CUDA checkpoint');
    if FGraph then begin
      Expect('NODE'); Act := 0;
      if FShape.Layers[L].Kind = lkDense then Act := GPUActivation(FShape.Layers[L].Activation);
      Equal(Act); Equal(0); Equal(1); Equal(L - 1);
    end;
    Gates := 1; Recurrent := H;
    case FShape.Layers[L].Kind of lkDense: Recurrent := 0; lkGRU: Gates := 2; lkLSTM: Gates := 4; end;
    NWeights := (Width + Recurrent) * H * Gates; NBias := H * Gates;
    Equal(NWeights); Equal(NBias); Scale := Sqrt(1 / (Width + H));
    AppendParameters(NWeights + NBias, Scale);
    if FShape.Layers[L].Kind = lkGRU then begin
      Equal(Width * H); Equal(H * H); Equal(H); Equal(H);
      AppendParameters(Width * H + H * H + H * 2, Scale);
    end;
    Width := H;
  end;
  if FGraph then begin Expect('OUTPUT_NODE'); Equal(FShape.LayerCount - 1); end;
  Expect('OUTPUT'); Equal(Width); Equal(1); AppendParameters(Width + 1, Sqrt(1 / (InputFeatures(FShape.InputMode) + FHidden)));
  if P <> Tokens.Count then raise Exception.Create('Unexpected trailing CUDA checkpoint data');
end;

function TLSTMModel.ParameterCount: Integer;
var L, Width, H, Gates, Recurrent: Integer;
begin
  Width := InputFeatures(FShape.InputMode);
  if FGraph and FlattenedInput(FShape) then Width := Width * FWindow;
  Result := 0;
  for L := 0 to FShape.LayerCount - 1 do begin
    H := FShape.Layers[L].Neurons; Gates := 1; Recurrent := H;
    case FShape.Layers[L].Kind of lkDense: Recurrent := 0; lkGRU: Gates := 3; lkLSTM: Gates := 4; end;
    Inc(Result, (Width + Recurrent + 1) * H * Gates);
    if FShape.Layers[L].Kind = lkGRU then Inc(Result, H); { reset-after has two candidate biases }
    Width := H;
  end;
  Inc(Result, Width + 1);
end;

procedure TLSTMModel.Evolve(Rng: TRandomStream; Amount: Double; Other: TLSTMModel; ResetAll: Boolean);
var Values, Mate: TVector; I, L, H, Width, Gates, Recurrent, N, Offset: Integer; Compatible: Boolean;
  procedure Initialize(N: Integer; Scale: Double);
  var J: Integer;
  begin
    for J := Offset to Offset + N - 1 do Values[J] := Rng.Gaussian * Scale;
    Inc(Offset, N);
  end;
begin
  Compatible := Assigned(Other) and SameTopology(FShape, Other.FShape);
  if ResetAll then begin
    SetLength(Values, ParameterCount); Offset := 0; Width := InputFeatures(FShape.InputMode);
    if FGraph and FlattenedInput(FShape) then Width := Width * FWindow;
    for L := 0 to FShape.LayerCount - 1 do begin
      H := FShape.Layers[L].Neurons; Gates := 1; Recurrent := H;
      case FShape.Layers[L].Kind of lkDense: Recurrent := 0; lkGRU: Gates := 3; lkLSTM: Gates := 4; end;
      N := (Width + Recurrent + 1) * H * Gates;
      if FShape.Layers[L].Kind = lkGRU then Inc(N, H);
      Initialize(N, Sqrt(1 / (Width + H))); Width := H;
    end;
    Initialize(Width + 1, Sqrt(1 / (InputFeatures(FShape.InputMode) + FHidden)));
  end else begin
    Values := Parameters;
    if Compatible then Mate := Other.Parameters;
    for I := 0 to High(Values) do begin
      if Compatible and (Rng.Uniform < 0.5) then Values[I] := Mate[I];
      if Rng.Uniform < Amount then Values[I] := Values[I] + Rng.Gaussian * 0.06;
    end;
  end;
  SetParameters(Values);
end;

function TLSTMModel.Parameters(Limit: Integer): TVector;
var Tokens: TStringList; Indices: TParameterIndices; Scales: TVector; I, N: Integer;
begin
  N := ParameterCount;
  if Limit > 0 then N := Min(N, Limit);
  SetLength(Result, N);
  if Assigned(DNGetParameters) then begin
    if DNParameterCount(FHandle) <> ParameterCount then raise Exception.Create('GPU binary shape mismatch');
    Check(DNGetParameters(FHandle, @Result[0], 0, N), 'read binary parameters'); Exit;
  end;
  { Starsi DLL zustava citelna, rychla cesta nevyzaduje jeji textovy format. }
  Tokens := TStringList.Create;
  try
    ParseState(StateText, Tokens, Indices, Scales);
    if Length(Indices) <> ParameterCount then raise Exception.Create('GPU text shape mismatch');
    for I := 0 to N - 1 do Result[I] := ReadReal(Tokens[Indices[I]]);
  finally Tokens.Free; end;
end;

procedure TLSTMModel.SetParameters(const Values: TVector);
var Tokens: TStringList; Indices: TParameterIndices; Scales: TVector; I: Integer;
begin
  if Length(Values) <> ParameterCount then raise Exception.Create('GPU parameter count mismatch');
  if Assigned(DNSetParameters) then begin
    Check(DNSetParameters(FHandle, @Values[0], Length(Values)), 'write binary parameters'); Exit;
  end;
  Tokens := TStringList.Create;
  try
    ParseState(StateText, Tokens, Indices, Scales);
    if Length(Indices) <> Length(Values) then raise Exception.Create('GPU text shape mismatch');
    for I := 0 to High(Values) do begin
      if not Finite(Values[I]) then raise Exception.Create('Non-finite GPU parameter');
      Tokens[Indices[I]] := RealText(Values[I]);
    end;
    Tokens.StrictDelimiter := True; Tokens.Delimiter := ' ';
    SetState(Tokens.DelimitedText);
  finally Tokens.Free; end;
end;

initialization
  InitCriticalSection(LoaderLock);

finalization
  if Lib <> NilHandle then UnloadLibrary(Lib);
  DoneCriticalSection(LoaderLock);
end.
