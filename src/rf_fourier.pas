unit rf_fourier;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses SysUtils, Math, IniFiles, rf_types;

type
  TFourierFit = record
    Ready: Boolean;
    Anchor, Scale, Offset, FitRMSE, DominantFrequency: Double;
    Frequency, Cosine, Sine, Future: TVector;
  end;

{ Age zero is the last known candle; negative ages are the forecast. }
function FourierValue(const F: TFourierFit; Age: Double): Double;
function FourierSegment(const F: TFourierFit; Age, Step: Double; Count: Integer): TVector;
function FitFourier(const NewestFirst: TVector; Scale: Double; Horizon: Integer;
  const Config: TFourierConfig): TFourierFit;
function FourierKey(const Config: TFourierConfig; Horizon: Integer): string;
procedure WriteFourier(F: TCustomIniFile; const C: TFourierConfig);
function ReadFourier(F: TCustomIniFile): TFourierConfig;

implementation

function FourierValue(const F: TFourierFit; Age: Double): Double;
var J: Integer;
begin
  Result := F.Offset;
  for J := 0 to High(F.Frequency) do
    Result := Result + F.Cosine[J] * Cos(F.Frequency[J] * Age) + F.Sine[J] * Sin(F.Frequency[J] * Age);
  Result := F.Anchor + F.Scale * Result;
end;

function FourierSegment(const F: TFourierFit; Age, Step: Double; Count: Integer): TVector;
var I, J: Integer; C, S, CW, SW, NextC: Double;
begin
  Result := nil; SetLength(Result, Count);
  for I := 0 to Count - 1 do Result[I] := F.Offset;
  for J := 0 to High(F.Frequency) do begin
    C := Cos(F.Frequency[J] * Age); S := Sin(F.Frequency[J] * Age);
    CW := Cos(F.Frequency[J] * Step); SW := Sin(F.Frequency[J] * Step);
    for I := 0 to Count - 1 do begin
      Result[I] := Result[I] + F.Cosine[J] * C + F.Sine[J] * S;
      NextC := C * CW - S * SW; S := S * CW + C * SW; C := NextC;
    end;
  end;
  for I := 0 to Count - 1 do Result[I] := F.Anchor + F.Scale * Result[I];
end;

procedure TrigFit(const X, Base, W: TVector; Frequency: Double; out M, A, B: Double);
var I: Integer; SC, SS, SCC, SSS, SCS, SX, SXC, SXS, Total, C, S, CW, SW, NC,
  DX, WI, CC, CS, S2, DC, DS, Det: Double;
begin
  SC := 0; SS := 0; SCC := 0; SSS := 0; SCS := 0; SX := 0; SXC := 0; SXS := 0; Total := 0;
  C := 1; S := 0; CW := Cos(Frequency); SW := Sin(Frequency);
  for I := 0 to High(X) do begin
    DX := X[I] - Base[I]; WI := W[I];
    SC := SC + WI*C; SS := SS + WI*S; SCC := SCC + WI*C*C;
    SSS := SSS + WI*S*S; SCS := SCS + WI*C*S;
    SX := SX + WI*DX; SXC := SXC + WI*DX*C; SXS := SXS + WI*DX*S; Total := Total + WI;
    NC := C*CW-S*SW; S := S*CW+C*SW; C := NC;
  end;
  SC := SC/Total; SS := SS/Total; SCC := SCC/Total; SSS := SSS/Total;
  SCS := SCS/Total; SX := SX/Total; SXC := SXC/Total; SXS := SXS/Total;
  CC := SCC-SC*SC; S2 := SSS-SS*SS; CS := SCS-SC*SS;
  DC := SXC-SX*SC; DS := SXS-SX*SS; Det := CC*S2-CS*CS;
  if Abs(Det) <= 1e-14 then begin M := SX; A := 0; B := 0; Exit; end;
  A := (DC*S2-DS*CS)/Det; B := (DS*CC-DC*CS)/Det;
  M := SX-A*SC-B*SS;
end;

function FitFourier(const NewestFirst: TVector; Scale: Double; Horizon: Integer;
  const Config: TFourierConfig): TFourierFit;
var X, Base, W, Z: TVector; I, J, Iter, N, Used: Integer;
  Total, T, Alpha, Beta, Num, Den, Frequency, M, A, B, C, S, CW, SW, NC, Amp, BestAmp: Double;
begin
  Result := Default(TFourierFit); ValidateFourier(Config);
  N := Length(NewestFirst);
  if (N <> Config.HistoryBars) or (Horizon < 1) or (Horizon > 256) or not Finite(Scale) or (Scale <= 0) then
    raise Exception.Create('Fourier: neplatná délka historie, horizont nebo volatilita');
  Result.Anchor := NewestFirst[0]; Result.Scale := Scale;
  SetLength(X,N); SetLength(Base,N); SetLength(W,N); SetLength(Z,N); Total := 0;
  for I := 0 to N-1 do begin
    if not Finite(NewestFirst[I]) then raise Exception.Create('Fourier: neplatná cena');
    X[I] := (NewestFirst[I]-Result.Anchor)/Scale; Result.Offset := Result.Offset + X[I]/N;
    T := I/(N-1);
    case Config.WeightMode of
      1: W[I] := Exp(-Ln(2)*I/Config.HalfLife);
      2: W[I] := 0.5*(1-Cos(2*Pi*T));
      3: W[I] := 0.54-0.46*Cos(2*Pi*T);
      4: W[I] := 1-0.75*T;
      else W[I] := 1;
    end;
    Total := Total+W[I];
  end;
  for I := 0 to N-1 do begin W[I] := W[I]*N/Total; Base[I] := Result.Offset; end;
  Used := 0; BestAmp := 0;
  { Fourier-PatternStat: vazeny Quinn-Fernandes + postupne odebirani harmonickych.
    Iterace maji konec. Vecnost si nechame na hledani svateho gralu. }
  for J := 0 to Min(Config.Harmonics, N div 3)-1 do begin
    Alpha := 0; Beta := 2;
    Z[0] := (X[0]-Base[0])*W[0];
    for Iter := 1 to Config.MaxIterations do begin
      if Abs(Alpha-Beta) <= 1e-6 then Break;
      Alpha := Beta;
      Z[1] := (X[1]-Base[1])*W[1]+Alpha*Z[0];
      Num := W[0]*Z[0]*Z[1]; Den := W[0]*Sqr(Z[0]);
      for I := 2 to N-1 do begin
        Z[I] := (X[I]-Base[I])*W[I]+Alpha*Z[I-1]-Z[I-2];
        Num := Num+W[I-1]*Z[I-1]*(Z[I]+Z[I-2]); Den := Den+W[I-1]*Sqr(Z[I-1]);
      end;
      if (Den <= 1e-24) or not Finite(Num) or not Finite(Den) then Break;
      Beta := Clamp(Num/Den, -1.999999, 1.999999);
    end;
    Frequency := ArcCos(Clamp(Beta/2,-0.9999995,0.9999995));
    TrigFit(X,Base,W,Frequency,M,A,B);
    Amp := Sqrt(A*A+B*B);
    if not Finite(Amp) or not Finite(M) then raise Exception.Create('Fourier: nestabilní harmonická');
    if Amp < 1e-7 then Break;
    SetLength(Result.Frequency,Used+1); SetLength(Result.Cosine,Used+1); SetLength(Result.Sine,Used+1);
    Result.Frequency[Used] := Frequency; Result.Cosine[Used] := A; Result.Sine[Used] := B;
    Result.Offset := Result.Offset+M; Inc(Used);
    if Amp > BestAmp then begin BestAmp := Amp; Result.DominantFrequency := Frequency; end;
    C := 1; S := 0; CW := Cos(Frequency); SW := Sin(Frequency);
    for I := 0 to N-1 do begin
      Base[I] := Base[I]+M+A*C+B*S;
      NC := C*CW-S*SW; S := S*CW+C*SW; C := NC;
    end;
  end;
  for I := 0 to N-1 do Result.FitRMSE := Result.FitRMSE+W[I]*Sqr(X[I]-Base[I])/N;
  Result.FitRMSE := Sqrt(Result.FitRMSE);
  Result.Future := FourierSegment(Result,0,-1,Horizon+1);
  Result.Ready := True;
end;

function FourierKey(const Config: TFourierConfig; Horizon: Integer): string;
begin
  Result := IntToStr(Config.HistoryBars)+'/'+IntToStr(Config.Harmonics)+'/'+IntToStr(Config.WeightMode)+'/'+
    IntToStr(Config.MaxIterations)+'/'+RealText(Config.HalfLife)+'/'+IntToStr(Horizon);
end;

procedure WriteFourier(F: TCustomIniFile; const C: TFourierConfig);
begin
  F.WriteInteger('Fourier','HistoryBars',C.HistoryBars); F.WriteInteger('Fourier','WindowMultiplier',C.WindowMultiplier);
  F.WriteInteger('Fourier','Harmonics',C.Harmonics); F.WriteInteger('Fourier','WeightMode',C.WeightMode);
  F.WriteInteger('Fourier','MaxIterations',C.MaxIterations); F.WriteString('Fourier','HalfLife',RealText(C.HalfLife));
  F.WriteString('Fourier','ToleranceATR',RealText(C.ToleranceATR)); F.WriteString('Fourier','AcceptQuality',RealText(C.AcceptQuality));
end;

function ReadFourier(F: TCustomIniFile): TFourierConfig;
begin
  Result := DefaultFourierConfig;
  Result.HistoryBars := F.ReadInteger('Fourier','HistoryBars',Result.HistoryBars);
  Result.WindowMultiplier := F.ReadInteger('Fourier','WindowMultiplier',0);
  Result.Harmonics := F.ReadInteger('Fourier','Harmonics',Result.Harmonics);
  Result.WeightMode := F.ReadInteger('Fourier','WeightMode',Result.WeightMode);
  Result.MaxIterations := F.ReadInteger('Fourier','MaxIterations',Result.MaxIterations);
  Result.HalfLife := ReadReal(F.ReadString('Fourier','HalfLife','240'));
  Result.ToleranceATR := ReadReal(F.ReadString('Fourier','ToleranceATR','1'));
  Result.AcceptQuality := ReadReal(F.ReadString('Fourier','AcceptQuality','0.5'));
  ValidateFourier(Result);
end;

end.
