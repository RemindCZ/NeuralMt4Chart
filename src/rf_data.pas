unit rf_data;

{$mode objfpc}{$H+}

interface

uses Classes, SysUtils, Math, DateUtils, rf_types;

type
  TBar = record
    Time: TDateTime;
    Open, High, Low, Close, Volume, Spread: Double;
  end;
  TBars = array of TBar;
  TMarketData = class
  private
    procedure CheckAndPrepare;
  public
    Bars: TBars;
    Name, Source: string;
    PriceScale, VolumeScale: Double;
    TrainEnd, ValidationEnd: Integer;
    procedure LoadCSV(const FileName: string);
    procedure LoadHST(const FileName: string);
    procedure MakeDemo(Count: Integer; Seed: LongWord);
    procedure Bounds(Split: TDataSplit; WindowSize, Horizon: Integer;
      out FirstIndex, LastIndex: Integer);
    procedure Sample(Index, WindowSize, Horizon: Integer; PScale, VScale: Double;
      out X: TVector; out Y: Double);
    function ReturnAt(Index, Horizon: Integer): Double;
    function Fingerprint: string;
  end;

implementation

function ParseStamp(const S: string): TDateTime;
var V: string; Y, M, D, HH, NN, SS: Word;
begin
  V := StringReplace(Trim(S), '.', '-', [rfReplaceAll]);
  V := StringReplace(V, '/', '-', [rfReplaceAll]);
  if Length(V) < 10 then raise Exception.Create('Expected YYYY.MM.DD date');
  Y := StrToInt(Copy(V, 1, 4)); M := StrToInt(Copy(V, 6, 2));
  D := StrToInt(Copy(V, 9, 2)); HH := 0; NN := 0; SS := 0;
  if Length(V) >= 16 then begin
    HH := StrToInt(Copy(V, 12, 2)); NN := StrToInt(Copy(V, 15, 2));
  end;
  if Length(V) >= 19 then SS := StrToInt(Copy(V, 18, 2));
  Result := EncodeDate(Y, M, D) + EncodeTime(HH, NN, SS, 0);
end;

procedure TMarketData.CheckAndPrepare;
var I: Integer; B: TBar; S1, S2, V1, V2, R, V: Double;
begin
  if Length(Bars) < 400 then
    raise Exception.Create('At least 400 bars are required for train / validation / test.');
  S1 := 0; S2 := 0; V1 := 0; V2 := 0;
  TrainEnd := Trunc(Length(Bars) * 0.60) - 1;
  ValidationEnd := Trunc(Length(Bars) * 0.80) - 1;
  for I := 0 to High(Bars) do begin
    B := Bars[I];
    if not (Finite(B.Open) and Finite(B.High) and Finite(B.Low) and
      Finite(B.Close) and Finite(B.Volume) and Finite(B.Spread)) then
      raise Exception.CreateFmt('Invalid number at bar %d', [I + 1]);
    if (B.Low <= 0) or (B.High < Max(B.Open, B.Close)) or
      (B.Low > Min(B.Open, B.Close)) or (B.Volume < 0) or (B.Spread < 0) then
      raise Exception.CreateFmt('Invalid OHLC / volume at bar %d', [I + 1]);
    if (I > 0) and (B.Time <= Bars[I - 1].Time) then
      raise Exception.CreateFmt('Unsorted or duplicate time at bar %d', [I + 1]);
    if (I > 0) and (I <= TrainEnd) then begin
      R := Ln(B.Close / Bars[I - 1].Close);
      V := Ln((B.Volume + 1) / (Bars[I - 1].Volume + 1));
      S1 := S1 + R; S2 := S2 + Sqr(R);
      V1 := V1 + V; V2 := V2 + Sqr(V);
    end;
  end;
  { Budoucnost zustane v testu. Marketing to bude muset rozdychat. }
  PriceScale := Max(0.000001, Sqrt(Max(0, S2 / TrainEnd - Sqr(S1 / TrainEnd))));
  VolumeScale := Max(0.01, Sqrt(Max(0, V2 / TrainEnd - Sqr(V1 / TrainEnd))));
end;

procedure TMarketData.LoadCSV(const FileName: string);
var F: TextFile; Line, H: string; Fields, Headers: TStringList;
  N, RowNo, I, IDt, ITm, IO, IH, IL, IC, IV, ISpr: Integer; Delim: Char;
  B: TBar;
  function Col(const Key: string): Integer;
  begin Result := Headers.IndexOf(Key); end;
  function Value(C: Integer; Default: Double): Double;
  begin
    if C < 0 then Result := Default
    else if C >= Fields.Count then raise Exception.Create('Missing CSV column')
    else Result := ReadReal(Fields[C]);
  end;
begin
  Fields := TStringList.Create; Headers := TStringList.Create;
  try
    AssignFile(F, FileName); Reset(F);
    try
      if EOF(F) then raise Exception.Create('Empty CSV');
      ReadLn(F, Line);
      if Copy(Line, 1, 3) = #$EF#$BB#$BF then Delete(Line, 1, 3);
      if Pos(#9, Line) > 0 then Delim := #9
      else if Pos(';', Line) > 0 then Delim := ';' else Delim := ',';
      Headers.StrictDelimiter := True; Headers.Delimiter := Delim;
      Headers.DelimitedText := Line;
      for I := 0 to Headers.Count - 1 do begin
        H := UpperCase(Trim(Headers[I]));
        H := StringReplace(H, '<', '', [rfReplaceAll]);
        Headers[I] := StringReplace(H, '>', '', [rfReplaceAll]);
      end;
      IDt := Col('DATE'); ITm := Col('TIME');
      if IDt < 0 then IDt := Col('DATETIME');
      IO := Col('OPEN'); IH := Col('HIGH'); IL := Col('LOW'); IC := Col('CLOSE');
      IV := Col('TICKVOL'); if IV < 0 then IV := Col('VOLUME');
      if IV < 0 then IV := Col('VOL'); ISpr := Col('SPREAD');
      if (IDt < 0) or (IO < 0) or (IH < 0) or (IL < 0) or (IC < 0) then
        raise Exception.Create('CSV needs DATE, OPEN, HIGH, LOW, CLOSE headers.');
      Fields.StrictDelimiter := True; Fields.Delimiter := Delim;
      N := 0; RowNo := 1; SetLength(Bars, 4096);
      while not EOF(F) do begin
        ReadLn(F, Line); Inc(RowNo);
        if Trim(Line) = '' then Continue;
        try
          Fields.DelimitedText := Line;
          if Fields.Count <> Headers.Count then raise Exception.Create('Column count mismatch');
          H := Fields[IDt]; if ITm >= 0 then H := H + ' ' + Fields[ITm];
          B.Time := ParseStamp(H);
          B.Open := Value(IO, 0); B.High := Value(IH, 0); B.Low := Value(IL, 0);
          B.Close := Value(IC, 0); B.Volume := Value(IV, 0); B.Spread := Value(ISpr, 0);
          if N = Length(Bars) then SetLength(Bars, N * 2);
          Bars[N] := B; Inc(N);
        except on E: Exception do
          raise Exception.CreateFmt('CSV line %d: %s', [RowNo, E.Message]);
        end;
      end;
      SetLength(Bars, N);
    finally CloseFile(F); end;
    Name := ChangeFileExt(ExtractFileName(FileName), ''); Source := FileName;
    CheckAndPrepare;
  finally Fields.Free; Headers.Free; end;
end;

procedure TMarketData.LoadHST(const FileName: string);
type
  THeader = packed record
    Version: LongInt; Copyright: array[0..63] of AnsiChar;
    Symbol: array[0..11] of AnsiChar; Period, Digits, Timesign, LastSync: LongInt;
    Unused: array[0..12] of LongInt;
  end;
  TOldBar = packed record Stamp: LongWord; O, L, H, C, V: Double; end;
  TNewBar = packed record
    Stamp: Int64; O, H, L, C: Double; V: Int64; Spread: LongInt; RealVolume: Int64;
  end;
var F: TFileStream; Head: THeader; Old: TOldBar; New: TNewBar;
  I, Size, N: Integer; B: TBar;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    F.ReadBuffer(Head, SizeOf(Head));
    case Head.Version of
      400: Size := SizeOf(Old);
      401: Size := SizeOf(New);
      else raise Exception.Create('Only MT4 HST versions 400 and 401 are supported.');
    end;
    if (F.Size - SizeOf(Head)) mod Size <> 0 then raise Exception.Create('Truncated HST file');
    N := (F.Size - SizeOf(Head)) div Size;
    SetLength(Bars, N);
    for I := 0 to N - 1 do begin
      if Head.Version = 400 then begin
        F.ReadBuffer(Old, Size); B.Time := EncodeDate(1970, 1, 1) + Old.Stamp / 86400;
        B.Open := Old.O; B.High := Old.H; B.Low := Old.L; B.Close := Old.C;
        B.Volume := Old.V; B.Spread := 0;
      end else begin
        F.ReadBuffer(New, Size); B.Time := EncodeDate(1970, 1, 1) + New.Stamp / 86400;
        B.Open := New.O; B.High := New.H; B.Low := New.L; B.Close := New.C;
        B.Volume := New.V; B.Spread := New.Spread;
      end;
      Bars[I] := B;
    end;
    Name := ChangeFileExt(ExtractFileName(FileName), ''); Source := FileName;
    CheckAndPrepare;
  finally F.Free; end;
end;

procedure TMarketData.MakeDemo(Count: Integer; Seed: LongWord);
var R: TRandomStream; I: Integer; P, Ret, V: Double;
begin
  R := TRandomStream.Create(Seed);
  try
    SetLength(Bars, Count); P := 1.12;
    for I := 0 to Count - 1 do begin
      Ret := 0.00035 * Sin(I * 0.14) + 0.00012 * Sin(I * 0.037) + R.Gaussian * 0.00009;
      Bars[I].Time := EncodeDate(2015, 1, 5) + I / 24;
      Bars[I].Open := P; Bars[I].Close := P * Exp(Ret);
      V := Abs(R.Gaussian) * 0.00012;
      Bars[I].High := Max(P, Bars[I].Close) + V;
      Bars[I].Low := Min(P, Bars[I].Close) - V;
      Bars[I].Volume := 1000 + 300 * Sin(I * 0.14) + R.Uniform * 100;
      Bars[I].Spread := 10; P := Bars[I].Close;
    end;
    Name := 'SYNTHETIC / H1 / 2015'; Source := 'Generated demonstration; not market evidence';
    CheckAndPrepare;
  finally R.Free; end;
end;

procedure TMarketData.Bounds(Split: TDataSplit; WindowSize, Horizon: Integer;
  out FirstIndex, LastIndex: Integer);
begin
  case Split of
    dsTrain: begin FirstIndex := WindowSize; LastIndex := TrainEnd - Horizon; end;
    dsValidation: begin FirstIndex := TrainEnd + 1 + WindowSize; LastIndex := ValidationEnd - Horizon; end;
    dsTest: begin FirstIndex := ValidationEnd + 1 + WindowSize; LastIndex := High(Bars) - Horizon; end;
  end;
  if LastIndex < FirstIndex then raise Exception.Create('Not enough bars in this partition. Reduce lookback or horizon.');
end;

function TMarketData.ReturnAt(Index, Horizon: Integer): Double;
begin
  Result := Ln(Bars[Index + Horizon].Close / Bars[Index].Close);
end;

procedure TMarketData.Sample(Index, WindowSize, Horizon: Integer; PScale, VScale: Double;
  out X: TVector; out Y: Double);
var T, J, K: Integer; B: TBar; Prev: Double;
begin
  if (Index < WindowSize) or (Index > High(Bars)) then raise Exception.Create('Sample index out of bounds');
  SetLength(X, WindowSize * FeatureCount);
  for T := 0 to WindowSize - 1 do begin
    J := Index - WindowSize + 1 + T; B := Bars[J]; Prev := Bars[J - 1].Close;
    K := T * FeatureCount;
    X[K] := Ln(B.Close / Prev) / PScale;
    X[K + 1] := (B.Close - B.Open) / Prev / PScale;
    X[K + 2] := (B.High - B.Low) / Prev / PScale;
    X[K + 3] := Ln((B.Volume + 1) / (Bars[J - 1].Volume + 1)) / VScale;
    X[K + 4] := (B.Close - B.Low) / Max(1e-12, B.High - B.Low) - 0.5;
    for J := K to K + FeatureCount - 1 do X[J] := Clamp(X[J], -8, 8);
  end;
  if Index + Horizon <= High(Bars) then Y := ReturnAt(Index, Horizon) / PScale
  else Y := 0; { Live forecast: the target does not exist yet. }
end;

function TMarketData.Fingerprint: string;
begin
  Result := Format('%s | %d | %s .. %s', [Name, Length(Bars),
    FormatDateTime('yyyy-mm-dd', Bars[0].Time), FormatDateTime('yyyy-mm-dd', Bars[High(Bars)].Time)]);
end;

end.
