unit rf_calibration;
{$mode objfpc}{$H+}{$codepage utf8}
interface
uses SysUtils, Math, IniFiles, rf_types;
type
  TCalibrationPair = record Raw, Actual, Time: Double; end;
  TCalibrationPairs = array of TCalibrationPair;
  TReturnCalibration = record
    Enabled, Ready: Boolean;
    Count, MinimumCount: Integer;
    Offset, Slope, Penalty, Low, High, MeanTarget, MeanRaw: Double;
    RMSEBefore, RMSEAfter, FirstTime, LastTime: Double;
  end;
function FitReturnCalibration(const Pairs: TCalibrationPairs; MinimumCount: Integer;
  Uncertainty: Double): TReturnCalibration;
function CalibratedReturn(const C: TReturnCalibration; Raw: Double): Double;
procedure WriteCalibration(F: TCustomIniFile; const C: TReturnCalibration);
function ReadCalibration(F: TCustomIniFile): TReturnCalibration;
implementation
function CalibratedReturn(const C: TReturnCalibration; Raw: Double): Double;
begin
  Result := Raw;
  if C.Enabled then Result := C.Offset+C.Slope*Clamp(Raw,C.Low,C.High);
end;
function FitReturnCalibration(const Pairs: TCalibrationPairs; MinimumCount: Integer;
  Uncertainty: Double): TReturnCalibration;
var I,N: Integer; XX,XY,SSE,D: Double;
begin
  Result := Default(TReturnCalibration); N := Length(Pairs);
  if (MinimumCount<8) or not Finite(Uncertainty) or (Uncertainty<0) then
    raise Exception.Create('Invalid calibration configuration');
  Result.Enabled := True; Result.Count := N; Result.MinimumCount := MinimumCount;
  if N=0 then Exit;
  Result.Low := Pairs[0].Raw; Result.High := Result.Low;
  Result.FirstTime := Pairs[0].Time; Result.LastTime := Pairs[N-1].Time;
  for I := 0 to N-1 do begin
    if not Finite(Pairs[I].Raw) or not Finite(Pairs[I].Actual) or not Finite(Pairs[I].Time) then
      raise Exception.Create('Invalid calibration observation');
    if (I>0) and (Pairs[I].Time<=Pairs[I-1].Time) then
      raise Exception.Create('Calibration observations must be chronological');
    Result.MeanRaw := Result.MeanRaw+Pairs[I].Raw/N;
    Result.MeanTarget := Result.MeanTarget+Pairs[I].Actual/N;
    Result.Low := Min(Result.Low,Pairs[I].Raw); Result.High := Max(Result.High,Pairs[I].Raw);
    Result.RMSEBefore := Result.RMSEBefore+Sqr(Pairs[I].Raw-Pairs[I].Actual)/N;
  end;
  XX := 0; XY := 0;
  for I := 0 to N-1 do begin
    D := Pairs[I].Raw-Result.MeanRaw;
    XX := XX+D*D; XY := XY+D*(Pairs[I].Actual-Result.MeanTarget);
  end;
  { Malemu vzorku nedame megafon. Sklon se stahuje k nulovemu signalu. }
  if XX>1e-12 then Result.Slope := Clamp(XY/XX*N/(N+20),0,1.5);
  Result.Offset := Result.MeanTarget-Result.Slope*Result.MeanRaw;
  SSE := 0;
  for I := 0 to N-1 do SSE := SSE+Sqr(CalibratedReturn(Result,Pairs[I].Raw)-Pairs[I].Actual);
  Result.RMSEBefore := Sqrt(Result.RMSEBefore); Result.RMSEAfter := Sqrt(SSE/N);
  Result.Penalty := Uncertainty*Sqrt(SSE/Max(1,N-2))/Sqrt(N);
  Result.Ready := N>=MinimumCount;
end;
procedure WriteCalibration(F: TCustomIniFile; const C: TReturnCalibration);
begin
  F.WriteBool('Calibration','Enabled',C.Enabled); F.WriteBool('Calibration','Ready',C.Ready);
  F.WriteInteger('Calibration','Count',C.Count); F.WriteInteger('Calibration','MinimumCount',C.MinimumCount);
  F.WriteString('Calibration','Offset',RealText(C.Offset)); F.WriteString('Calibration','Slope',RealText(C.Slope));
  F.WriteString('Calibration','Penalty',RealText(C.Penalty)); F.WriteString('Calibration','Low',RealText(C.Low));
  F.WriteString('Calibration','High',RealText(C.High)); F.WriteString('Calibration','MeanTarget',RealText(C.MeanTarget));
  F.WriteString('Calibration','MeanRaw',RealText(C.MeanRaw)); F.WriteString('Calibration','RMSEBefore',RealText(C.RMSEBefore));
  F.WriteString('Calibration','RMSEAfter',RealText(C.RMSEAfter)); F.WriteString('Calibration','FirstTime',RealText(C.FirstTime));
  F.WriteString('Calibration','LastTime',RealText(C.LastTime));
end;
function ReadCalibration(F: TCustomIniFile): TReturnCalibration;
  function R(const Name: string): Double;
  begin Result := ReadReal(F.ReadString('Calibration',Name,'0')); if not Finite(Result) then raise Exception.Create('Invalid calibration number'); end;
begin
  Result := Default(TReturnCalibration);
  Result.Enabled := F.ReadBool('Calibration','Enabled',False);
  Result.Ready := F.ReadBool('Calibration','Ready',False);
  Result.Count := F.ReadInteger('Calibration','Count',0);
  Result.MinimumCount := F.ReadInteger('Calibration','MinimumCount',0);
  Result.Offset := R('Offset'); Result.Slope := R('Slope'); Result.Penalty := R('Penalty');
  Result.Low := R('Low'); Result.High := R('High'); Result.MeanTarget := R('MeanTarget'); Result.MeanRaw := R('MeanRaw');
  Result.RMSEBefore := R('RMSEBefore'); Result.RMSEAfter := R('RMSEAfter'); Result.FirstTime := R('FirstTime'); Result.LastTime := R('LastTime');
  if Result.Enabled and ((Result.Low>Result.High) or (Result.Slope<0) or (Result.Slope>1.5) or
    (Result.Penalty<0) or (Result.Count<0) or (Result.MinimumCount<8) or
    (Result.Ready and (Result.Count<Result.MinimumCount)) or (Result.FirstTime>Result.LastTime)) then
    raise Exception.Create('Invalid return calibration');
end;
end.
