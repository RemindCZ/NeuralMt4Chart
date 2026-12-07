unit rf_strategy;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, DateUtils, IniFiles, rf_types, rf_data,
  rf_fourier, rf_io, rf_calibration;

const
  PolicyFeatures = 24;
  PolicyActions = 18;
  PolicyActionMask = (1 shl PolicyActions)-1;
  PolicyVersion = 2;

type
  TPolicyInput = array[0..PolicyFeatures-1] of Double;
  TActionValues = array[0..PolicyActions-1] of Double;
  TTradeAction = record TP, SL: Double; Direction: Integer; end;
  TExitKind = (ekHorizon, ekTakeProfit, ekStopLoss, ekGapStop);
  TBarrierResult = record
    ExitIndex: Integer;
    ExitKind: TExitKind;
    Ambiguous: Boolean;
    Entry, ExitPrice, NetReturn, NetR, StopFraction: Double;
  end;
  TPolicyConfig = record
    Hidden, ActionMask: Integer;
    Rate, Momentum, Margin, MinimumQuality: Double;
    RiskFraction, MaxExposure, CostBps, StressCostBps, DistanceScale: Double;
    MeanSquaredLoss: Boolean;
  end;
  TTradingPolicy = class
  private
    function OutOffset: Integer;
  public
    Config: TPolicyConfig;
    Weights, Velocity: TVector;
    Calibration: TReturnCalibration;
    constructor Create(const C: TPolicyConfig; Seed: LongWord);
    function Predict(const X: TPolicyInput): TActionValues;
    function Gradient(const X: TPolicyInput; const Y: TActionValues; out G: TVector): Double;
    function Train(const X: TPolicyInput; const Y: TActionValues): Double;
    function Choose(const X: TPolicyInput; out ExpectedR: Double): Integer;
    function Rank(const X: TPolicyInput; out RawR: Double): Integer;
    function Clone: TTradingPolicy;
    function Offspring(Rng: TRandomStream; Mutation: Double; Mate: TTradingPolicy): TTradingPolicy;
    procedure Save(const FileName: string);
    class function Load(const FileName: string): TTradingPolicy;
  end;

function DefaultPolicyConfig: TPolicyConfig;
procedure ValidatePolicy(const C: TPolicyConfig);
function TradeAction(Index: Integer; DistanceScale: Double = 1): TTradeAction;
function FourierSide(const Fit: TFourierFit; Close: Double; Horizon: Integer): Integer;
function PolicyInput(Data: TMarketData; Origin, Horizon: Integer;
  const Fit: TFourierFit; Quality: Double): TPolicyInput;
function SimulateBarrier(Data: TMarketData; Origin, Horizon, Side, Action: Integer;
  ATR, CostBps: Double; DistanceScale: Double = 1): TBarrierResult;
function RiskExposure(const C: TPolicyConfig; StopFraction: Double): Double;
procedure AtomicText(const FileName, Contents: string);

implementation

procedure AtomicText(const FileName, Contents: string);
var S: TFileStream; Temp: string;
begin
  Temp := TransactionName(FileName); S := nil;
  try
    S := TFileStream.Create(Temp,fmCreate);
    if Length(Contents)>0 then S.WriteBuffer(Contents[1],Length(Contents));
    CommitFile(S,Temp,FileName);
  finally S.Free; if FileExists(Temp) then DeleteFile(Temp); end;
end;

function DefaultPolicyConfig: TPolicyConfig;
begin
  Result.Hidden := 16; Result.ActionMask := PolicyActionMask;
  Result.Rate := 0.001; Result.Momentum := 0.9;
  Result.Margin := 0.05; Result.MinimumQuality := 0;
  Result.RiskFraction := 0.005; Result.MaxExposure := 1;
  Result.CostBps := 5; Result.StressCostBps := 10;
  Result.DistanceScale := 1;
  Result.MeanSquaredLoss := False;
end;

procedure ValidatePolicy(const C: TPolicyConfig);
begin
  if (C.Hidden<4) or (C.Hidden>64) or (C.ActionMask<1) or (C.ActionMask>PolicyActionMask) or
    not Finite(C.Rate) or (C.Rate<=0) or (C.Rate>0.02) or
    not Finite(C.Momentum) or (C.Momentum<0) or (C.Momentum>=1) or
    not Finite(C.Margin) or (C.Margin<0) or (C.Margin>2) or
    not Finite(C.MinimumQuality) or (C.MinimumQuality<0) or (C.MinimumQuality>1) or
    not Finite(C.RiskFraction) or (C.RiskFraction<=0) or (C.RiskFraction>0.02) or
    not Finite(C.MaxExposure) or (C.MaxExposure<=0) or (C.MaxExposure>1) or
    not Finite(C.CostBps) or (C.CostBps<0) or (C.CostBps>100) or
    not Finite(C.StressCostBps) or (C.StressCostBps<C.CostBps) or (C.StressCostBps>200) or
    not Finite(C.DistanceScale) or (C.DistanceScale<0.5) or (C.DistanceScale>8) then
    raise Exception.Create('Neplatné nastavení strategie TP/SL');
end;

function TradeAction(Index: Integer; DistanceScale: Double): TTradeAction;
const TP: array[0..2] of Double = (1,2,3);
  SL: array[0..2] of Double = (0.75,1,1.5);
begin
  if (Index<0) or (Index>=PolicyActions) then raise Exception.Create('Invalid TP/SL action');
  Result.Direction := 1; if Index>=9 then Result.Direction := -1;
  Index := Index mod 9; Result.TP := TP[Index div 3]*DistanceScale; Result.SL := SL[Index mod 3]*DistanceScale;
end;

function FourierSide(const Fit: TFourierFit; Close: Double; Horizon: Integer): Integer;
begin
  Result := 0;
  if Fit.Future[Horizon]>Close then Result := 1
  else if Fit.Future[Horizon]<Close then Result := -1;
end;

function PolicyInput(Data: TMarketData; Origin, Horizon: Integer;
  const Fit: TFourierFit; Quality: Double): TPolicyInput;
var I, J, Side: Integer; C, A, Mn, Mx, Path, V, MeanRange, MeanVol, T: Double;
  B: TBar;
begin
  if (Origin<24) or (Horizon<1) or (Length(Fit.Future)<>Horizon+1) then
    raise Exception.Create('Nedostatek historie pro strategii');
  FillChar(Result,SizeOf(Result),0); C := Data.Bars[Origin].Close;
  A := Fit.Scale; Side := FourierSide(Fit,C,Horizon);
  Result[0] := Clamp(Quality,0,1); Result[1] := Side;
  Result[2] := (Fit.Future[Horizon]-C)/A;
  Result[3] := (Fit.Future[Max(1,Horizon div 2)]-C)/A;
  Mn := C; Mx := C; Path := 0;
  for I := 1 to Horizon do begin
    Mn := Min(Mn,Fit.Future[I]); Mx := Max(Mx,Fit.Future[I]);
    Path := Path+Abs(Fit.Future[I]-Fit.Future[I-1])/A;
  end;
  Result[4] := (Mx-C)/A; Result[5] := (Mn-C)/A;
  Result[6] := Path/Horizon; Result[7] := Fit.FitRMSE;
  Result[8] := Fit.DominantFrequency/Pi;
  Result[9] := (C-Fit.Future[0])/A;
  B := Data.Bars[Origin]; Result[10] := (B.Close-B.Open)/A;
  Result[11] := (B.High-B.Low)/A;
  Result[12] := (C-Data.Bars[Origin-3].Close)/A;
  Result[13] := (C-Data.Bars[Origin-12].Close)/A;
  Result[14] := (C-Data.Bars[Origin-24].Close)/A;
  V := 0; MeanRange := 0; MeanVol := 0;
  for J := Origin-23 to Origin do begin
    V := V+Sqr((Data.Bars[J].Close-Data.Bars[J-1].Close)/A)/24;
    MeanRange := MeanRange+(Data.Bars[J].High-Data.Bars[J].Low)/A/24;
    MeanVol := MeanVol+Ln(1+Data.Bars[J].Volume)/24;
  end;
  Result[15] := Sqrt(V); Result[16] := MeanRange;
  Result[17] := Ln(1+B.Volume)-MeanVol;
  Result[18] := 100*A/C;
  T := Frac(B.Time); Result[19] := Sin(T*2*Pi); Result[20] := Cos(T*2*Pi);
  T := (DayOfWeek(B.Time)-1)/7; Result[21] := Sin(T*2*Pi); Result[22] := Cos(T*2*Pi);
  Result[23] := (B.Close-B.Low)/Max(1e-12,B.High-B.Low);
  for I := 0 to High(Result) do Result[I] := Clamp(Result[I],-8,8);
end;

function SimulateBarrier(Data: TMarketData; Origin, Horizon, Side, Action: Integer;
  ATR, CostBps: Double; DistanceScale: Double): TBarrierResult;
var A: TTradeAction; I: Integer; SL, TP, Price: Double; StopHit, TakeHit: Boolean; B: TBar;
begin
  if (Origin<0) or (Horizon<1) or (Origin+Horizon>High(Data.Bars)) or
    ((Side<>-1) and (Side<>1)) or not Finite(ATR) or (ATR<=0) or
    not Finite(CostBps) or (CostBps<0) then raise Exception.Create('Invalid barrier sample');
  FillChar(Result,SizeOf(Result),0); A := TradeAction(Action,DistanceScale); Side := Side*A.Direction;
  Result.Entry := Data.Bars[Origin+1].Open;
  SL := Result.Entry-Side*A.SL*ATR; TP := Result.Entry+Side*A.TP*ATR;
  Result.StopFraction := A.SL*ATR/Result.Entry;
  if (SL<=0) or (TP<=0) then raise Exception.Create('TP/SL outside positive price domain');
  Result.ExitIndex := Origin+Horizon; Result.ExitPrice := Data.Bars[Result.ExitIndex].Close;
  Result.ExitKind := ekHorizon;
  for I := Origin+1 to Origin+Horizon do begin
    B := Data.Bars[I]; Price := B.Open;
    if Side*(Price-SL)<=0 then begin
      Result.ExitPrice := Price; Result.ExitIndex := I; Result.ExitKind := ekGapStop; Break;
    end;
    if Side*(Price-TP)>=0 then begin
      Result.ExitPrice := TP; Result.ExitIndex := I; Result.ExitKind := ekTakeProfit; Break;
    end;
    if Side=1 then begin StopHit := B.Low<=SL; TakeHit := B.High>=TP; end
    else begin StopHit := B.High>=SL; TakeHit := B.Low<=TP; end;
    if StopHit or TakeHit then begin
      Result.Ambiguous := StopHit and TakeHit; Result.ExitIndex := I;
      { Kdyz nevime poradi ticku, stop ma prednost. Vestirna ma dnes zavreno. }
      if StopHit then begin Result.ExitPrice := SL; Result.ExitKind := ekStopLoss; end
      else begin Result.ExitPrice := TP; Result.ExitKind := ekTakeProfit; end;
      Break;
    end;
  end;
  Result.NetReturn := Side*(Result.ExitPrice/Result.Entry-1)-CostBps/10000;
  Result.NetR := Result.NetReturn/Result.StopFraction;
end;

function RiskExposure(const C: TPolicyConfig; StopFraction: Double): Double;
begin
  if not Finite(StopFraction) or (StopFraction<=0) then raise Exception.Create('Invalid stop distance');
  Result := Min(C.MaxExposure,C.RiskFraction/StopFraction);
end;

function TTradingPolicy.OutOffset: Integer;
begin Result := Config.Hidden*(PolicyFeatures+1); end;

constructor TTradingPolicy.Create(const C: TPolicyConfig; Seed: LongWord);
var R: TRandomStream; I: Integer;
begin
  inherited Create; ValidatePolicy(C); Config := C;
  SetLength(Weights,OutOffset+PolicyActions*(Config.Hidden+1)); SetLength(Velocity,Length(Weights));
  R := TRandomStream.Create(Seed);
  try for I := 0 to High(Weights) do Weights[I] := R.Gaussian*0.08;
  finally R.Free; end;
end;

function TTradingPolicy.Predict(const X: TPolicyInput): TActionValues;
var H: TVector; I, J, B: Integer; S: Double;
begin
  SetLength(H,Config.Hidden);
  for I := 0 to High(H) do begin
    B := I*(PolicyFeatures+1); S := Weights[B+PolicyFeatures];
    for J := 0 to PolicyFeatures-1 do S := S+X[J]*Weights[B+J];
    H[I] := Tanh(S);
  end;
  for I := 0 to PolicyActions-1 do begin
    B := OutOffset+I*(Config.Hidden+1); S := Weights[B+Config.Hidden];
    for J := 0 to High(H) do S := S+H[J]*Weights[B+J];
    Result[I] := S;
  end;
end;

function TTradingPolicy.Gradient(const X: TPolicyInput; const Y: TActionValues; out G: TVector): Double;
var H, DH: TVector; I, J, B: Integer; S, E, D: Double;
begin
  SetLength(G,Length(Weights)); FillChar(G[0],Length(G)*SizeOf(Double),0);
  SetLength(H,Config.Hidden); SetLength(DH,Config.Hidden); Result := 0;
  for I := 0 to High(H) do begin
    B := I*(PolicyFeatures+1); S := Weights[B+PolicyFeatures];
    for J := 0 to PolicyFeatures-1 do S := S+X[J]*Weights[B+J];
    H[I] := Tanh(S);
  end;
  for I := 0 to PolicyActions-1 do begin
    B := OutOffset+I*(Config.Hidden+1); S := Weights[B+Config.Hidden];
    for J := 0 to High(H) do S := S+H[J]*Weights[B+J];
    E := S-Y[I]; D := Clamp(E,-1,1)/PolicyActions;
    if Config.MeanSquaredLoss then D := E/PolicyActions;
    if Config.MeanSquaredLoss or (Abs(E)<=1) then Result := Result+0.5*E*E/PolicyActions
    else Result := Result+(Abs(E)-0.5)/PolicyActions;
    G[B+Config.Hidden] := D;
    for J := 0 to High(H) do begin G[B+J] := D*H[J]; DH[J] := DH[J]+D*Weights[B+J]; end;
  end;
  for I := 0 to High(H) do begin
    B := I*(PolicyFeatures+1); D := DH[I]*(1-Sqr(H[I]));
    G[B+PolicyFeatures] := D;
    for J := 0 to PolicyFeatures-1 do G[B+J] := D*X[J];
  end;
end;

function TTradingPolicy.Train(const X: TPolicyInput; const Y: TActionValues): Double;
var G: TVector; I: Integer;
begin
  Calibration.Ready := False;
  Result := Gradient(X,Y,G);
  for I := 0 to High(Weights) do begin
    Velocity[I] := Config.Momentum*Velocity[I]-Config.Rate*(Clamp(G[I],-5,5)+1e-5*Weights[I]);
    Weights[I] := Clamp(Weights[I]+Velocity[I],-20,20);
  end;
end;

function TTradingPolicy.Rank(const X: TPolicyInput; out RawR: Double): Integer;
var P: TActionValues; I: Integer;
begin
  Result := -1; RawR := 0; P := Predict(X);
  if (X[0]<Config.MinimumQuality) or (X[1]=0) then Exit;
  RawR := -1e100;
  for I := 0 to PolicyActions-1 do
    if ((Config.ActionMask and (1 shl I))<>0) and (P[I]>RawR) then begin
      Result := I; RawR := P[I];
    end;
  if not Finite(RawR) then Result := -1;
end;

function TTradingPolicy.Choose(const X: TPolicyInput; out ExpectedR: Double): Integer;
var Penalty: Double;
begin
  Result := Rank(X,ExpectedR); if Result<0 then Exit;
  Penalty := 0;
  if Calibration.Enabled then begin
    if not Calibration.Ready then begin Result := -1; ExpectedR := 0; Exit; end;
    ExpectedR := CalibratedReturn(Calibration,ExpectedR); Penalty := Calibration.Penalty;
  end;
  if not Finite(ExpectedR) or (ExpectedR-Penalty<=Config.Margin) then Result := -1;
end;

function TTradingPolicy.Clone: TTradingPolicy;
begin
  Result := TTradingPolicy.Create(Config,1);
  Result.Weights := Copy(Weights,0,Length(Weights)); Result.Velocity := Copy(Velocity,0,Length(Velocity));
  Result.Calibration := Calibration;
end;

function TTradingPolicy.Offspring(Rng: TRandomStream; Mutation: Double; Mate: TTradingPolicy): TTradingPolicy;
var C: TPolicyConfig; I, J, OldBase, NewBase: Integer;
begin
  C := Config;
  if Rng.Uniform<Mutation then C.Hidden := Max(4,Min(64,C.Hidden+(Rng.Pick(3)-1)*4));
  C.Rate := Clamp(C.Rate*Exp((Rng.Uniform-0.5)*0.4),0.00005,0.005);
  C.Margin := Clamp(C.Margin+(Rng.Uniform-0.5)*0.15,0,0.75);
  C.MinimumQuality := Clamp(C.MinimumQuality+(Rng.Uniform-0.5)*0.15,0,0.6);
  if Rng.Uniform<Mutation then C.ActionMask := C.ActionMask xor (1 shl Rng.Pick(PolicyActions));
  if C.ActionMask=0 then C.ActionMask := PolicyActionMask;
  Result := TTradingPolicy.Create(C,LongWord(1+Rng.Pick(1000000000)));
  Result.Calibration.Enabled := Calibration.Enabled;
  Result.Calibration.MinimumCount := Calibration.MinimumCount;
  for I := 0 to Min(C.Hidden,Config.Hidden)-1 do
    for J := 0 to PolicyFeatures do Result.Weights[I*(PolicyFeatures+1)+J] := Weights[I*(PolicyFeatures+1)+J];
  for I := 0 to PolicyActions-1 do begin
    OldBase := OutOffset+I*(Config.Hidden+1); NewBase := Result.OutOffset+I*(C.Hidden+1);
    for J := 0 to Min(C.Hidden,Config.Hidden)-1 do Result.Weights[NewBase+J] := Weights[OldBase+J];
    Result.Weights[NewBase+C.Hidden] := Weights[OldBase+Config.Hidden];
  end;
  for I := 0 to High(Result.Weights) do begin
    if Assigned(Mate) and (Mate.Config.Hidden=C.Hidden) and (Rng.Uniform<0.25) then
      Result.Weights[I] := (Result.Weights[I]+Mate.Weights[I])*0.5;
    if Rng.Uniform<Mutation then Result.Weights[I] := Clamp(Result.Weights[I]+Rng.Gaussian*0.04,-20,20);
  end;
end;

procedure TTradingPolicy.Save(const FileName: string);
var F: TMemIniFile; S: TStringList; I: Integer;
begin
  F := TMemIniFile.Create(''); S := TStringList.Create;
  try
    F.WriteInteger('Policy','Version',PolicyVersion); F.WriteInteger('Policy','Hidden',Config.Hidden);
    F.WriteInteger('Policy','Actions',Config.ActionMask);
    F.WriteString('Policy','Rate',RealText(Config.Rate)); F.WriteString('Policy','Momentum',RealText(Config.Momentum));
    F.WriteString('Policy','Margin',RealText(Config.Margin)); F.WriteString('Policy','MinimumQuality',RealText(Config.MinimumQuality));
    F.WriteString('Policy','RiskFraction',RealText(Config.RiskFraction)); F.WriteString('Policy','MaxExposure',RealText(Config.MaxExposure));
    F.WriteString('Policy','CostBps',RealText(Config.CostBps)); F.WriteString('Policy','StressCostBps',RealText(Config.StressCostBps));
    F.WriteString('Policy','DistanceScale',RealText(Config.DistanceScale));
    F.WriteBool('Policy','MeanSquaredLoss',Config.MeanSquaredLoss);
    WriteCalibration(F,Calibration);
    F.WriteInteger('Policy','Weights',Length(Weights));
    for I := 0 to High(Weights) do begin
      F.WriteString('Weights',IntToStr(I),RealText(Weights[I]));
      F.WriteString('Momentum',IntToStr(I),RealText(Velocity[I]));
    end;
    F.GetStrings(S); AtomicText(FileName,S.Text);
  finally S.Free; F.Free; end;
end;

class function TTradingPolicy.Load(const FileName: string): TTradingPolicy;
var F: TMemIniFile; C: TPolicyConfig; I: Integer;
begin
  Result := nil; F := TMemIniFile.Create(FileName);
  try
    if not (F.ReadInteger('Policy','Version',0) in [1,PolicyVersion]) then raise Exception.Create('Unknown policy version');
    C := DefaultPolicyConfig; C.Hidden := F.ReadInteger('Policy','Hidden',0);
    C.ActionMask := F.ReadInteger('Policy','Actions',0);
    C.Rate := ReadReal(F.ReadString('Policy','Rate','')); C.Momentum := ReadReal(F.ReadString('Policy','Momentum',''));
    C.Margin := ReadReal(F.ReadString('Policy','Margin','')); C.MinimumQuality := ReadReal(F.ReadString('Policy','MinimumQuality',''));
    C.RiskFraction := ReadReal(F.ReadString('Policy','RiskFraction','')); C.MaxExposure := ReadReal(F.ReadString('Policy','MaxExposure',''));
    C.CostBps := ReadReal(F.ReadString('Policy','CostBps','')); C.StressCostBps := ReadReal(F.ReadString('Policy','StressCostBps',''));
    C.DistanceScale := ReadReal(F.ReadString('Policy','DistanceScale','1'));
    C.MeanSquaredLoss := F.ReadBool('Policy','MeanSquaredLoss',False);
    Result := TTradingPolicy.Create(C,1);
    Result.Calibration := ReadCalibration(F);
    if F.ReadInteger('Policy','Weights',0)<>Length(Result.Weights) then raise Exception.Create('Policy weight count mismatch');
    for I := 0 to High(Result.Weights) do begin
      Result.Weights[I] := ReadReal(F.ReadString('Weights',IntToStr(I),''));
      Result.Velocity[I] := ReadReal(F.ReadString('Momentum',IntToStr(I),''));
      if not Finite(Result.Weights[I]) or not Finite(Result.Velocity[I]) then raise Exception.Create('Invalid policy weights');
    end;
  except FreeAndNil(Result); F.Free; raise; end;
  F.Free;
end;

end.
