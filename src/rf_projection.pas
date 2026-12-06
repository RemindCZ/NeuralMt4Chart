unit rf_projection;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses SysUtils, Math, rf_types, rf_data, rf_fourier;

type TProjectionMode = (pmPrice, pmSMA, pmEMA);

function MovingAverage(const Bars: TBars; Last, Period: Integer; Mode: TProjectionMode): TVector;
function ProjectCurve(const Bars: TBars; Origin, Horizon, Period: Integer;
  Mode: TProjectionMode; LogReturn: Double; KnownMA: Double = 0): TVector;
function SmoothCurve(const Values: TVector; Subdivisions: Integer = 8): TVector;
function ProjectionName(Mode: TProjectionMode; Period: Integer): string;
function ProjectFourier(Data: TMarketData; Origin, Horizon, Period: Integer;
  const Config: TFourierConfig; Mode: TProjectionMode; Subdivisions: Integer = 8): TVector;

implementation

function ProjectFourier(Data: TMarketData; Origin, Horizon, Period: Integer;
  const Config: TFourierConfig; Mode: TProjectionMode; Subdivisions: Integer): TVector;
var Fit: TFourierFit; Values, History: TVector; I: Integer; Sum, Alpha: Double;
begin
  if (Subdivisions < 1) or (Subdivisions > 64) or (Period < 1) then raise Exception.Create('Invalid Fourier projection settings');
  Fit := Data.FourierAt(Origin,Horizon,Config);
  if Mode = pmPrice then Exit(FourierSegment(Fit,0,-1.0/Subdivisions,Horizon*Subdivisions+1));
  Result := nil; if Origin < Period-1 then Exit;
  History := MovingAverage(Data.Bars,Origin,Period,Mode);
  SetLength(Values,Horizon+1); Values[0] := History[Origin]; Sum := 0; Alpha := 2.0/(Period+1);
  if Mode = pmSMA then for I := Origin-Period+1 to Origin do Sum := Sum+Data.Bars[I].Close;
  for I := 1 to Horizon do begin
    if Mode = pmEMA then Values[I] := Alpha*Fit.Future[I]+(1-Alpha)*Values[I-1]
    else begin
      Sum := Sum+Fit.Future[I];
      if I <= Period then Sum := Sum-Data.Bars[Origin+I-Period].Close else Sum := Sum-Fit.Future[I-Period];
      Values[I] := Sum/Period;
    end;
  end;
  Result := SmoothCurve(Values,Subdivisions);
end;

function ProjectionName(Mode: TProjectionMode; Period: Integer): string;
begin
  case Mode of
    pmPrice: Result := 'Cena';
    pmSMA: Result := 'SMA(' + IntToStr(Period) + ')';
    pmEMA: Result := 'EMA(' + IntToStr(Period) + ')';
  end;
end;

function MovingAverage(const Bars: TBars; Last, Period: Integer; Mode: TProjectionMode): TVector;
var I: Integer; Sum, Alpha: Double;
begin
  if (Last < 0) or (Last >= Length(Bars)) or (Period < 1) then
    raise Exception.Create('Invalid moving average bounds');
  SetLength(Result, Last + 1); Sum := 0; Alpha := 2.0 / (Period + 1);
  for I := 0 to Last do begin
    if Mode = pmPrice then Result[I] := Bars[I].Close
    else begin
      Sum := Sum + Bars[I].Close;
      if I >= Period then Sum := Sum - Bars[I - Period].Close;
      if I = Period - 1 then Result[I] := Sum / Period
      else if I >= Period then begin
        if Mode = pmSMA then Result[I] := Sum / Period
        else Result[I] := Alpha * Bars[I].Close + (1 - Alpha) * Result[I - 1];
      end;
    end;
  end;
end;

function ProjectCurve(const Bars: TBars; Origin, Horizon, Period: Integer;
  Mode: TProjectionMode; LogReturn: Double; KnownMA: Double): TVector;
var I: Integer; History, Prices: TVector; Sum, Alpha: Double;
begin
  if (Origin < 0) or (Origin >= Length(Bars)) or (Horizon < 1) or
    (Horizon > 256) or (Period < 1) or not Finite(LogReturn) then
    raise Exception.Create('Invalid projection settings');
  if (Mode <> pmPrice) and (Origin < Period - 1) then begin Result := nil; Exit; end;
  SetLength(Result, Horizon + 1); SetLength(Prices, Horizon + 1);
  Prices[0] := Bars[Origin].Close; Result[0] := Prices[0];
  Alpha := 2.0 / (Period + 1); Sum := 0;
  if Mode = pmSMA then begin
    for I := Origin - Period + 1 to Origin do Sum := Sum + Bars[I].Close;
    Result[0] := Sum / Period;
  end;
  if Mode = pmEMA then begin
    if KnownMA > 0 then Result[0] := KnownMA
    else begin History := MovingAverage(Bars, Origin, Period, Mode); Result[0] := History[Origin]; end;
  end;
  for I := 1 to Horizon do begin
    { Sit odhaduje konec horizontu. Mezikroky jsou log-linearni cenovy scenar. }
    Prices[I] := Prices[0] * Exp(Clamp(LogReturn, -20, 20) * I / Horizon);
    case Mode of
      pmPrice: Result[I] := Prices[I];
      pmEMA: Result[I] := Alpha * Prices[I] + (1 - Alpha) * Result[I - 1];
      pmSMA: begin
        Sum := Sum + Prices[I];
        if I <= Period then Sum := Sum - Bars[Origin + I - Period].Close
        else Sum := Sum - Prices[I - Period];
        Result[I] := Sum / Period;
      end;
    end;
  end;
end;

function SmoothCurve(const Values: TVector; Subdivisions: Integer): TVector;
var Slopes, D: TVector; I, J, N: Integer; T, T2, T3: Double;
begin
  N := Length(Values); Result := nil;
  if N < 2 then Exit(Copy(Values, 0, N));
  if (Subdivisions < 1) or (Subdivisions > 64) then raise Exception.Create('Invalid curve subdivision');
  SetLength(D, N - 1); SetLength(Slopes, N);
  for I := 0 to N - 2 do D[I] := Values[I + 1] - Values[I];
  Slopes[0] := D[0]; Slopes[N - 1] := D[N - 2];
  for I := 1 to N - 2 do
    if D[I - 1] * D[I] <= 0 then Slopes[I] := 0
    else Slopes[I] := 2 * D[I - 1] * D[I] / (D[I - 1] + D[I]);
  SetLength(Result, (N - 1) * Subdivisions + 1);
  for I := 0 to N - 2 do for J := 0 to Subdivisions - 1 do begin
    T := J / Subdivisions; T2 := T * T; T3 := T2 * T;
    Result[I * Subdivisions + J] := (2*T3-3*T2+1)*Values[I] +
      (T3-2*T2+T)*Slopes[I] + (-2*T3+3*T2)*Values[I+1] + (T3-T2)*Slopes[I+1];
  end;
  Result[High(Result)] := Values[N - 1];
end;

end.
