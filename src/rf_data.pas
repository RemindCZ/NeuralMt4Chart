unit rf_data;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, DateUtils, SyncObjs, rf_types, rf_io, rf_fourier;

type
  TBar = record
    Time: TDateTime;
    Open, High, Low, Close, Volume, Spread: Double;
  end;
  TBars = array of TBar;
  TWindowScale = record
    First, Last: Integer;
    Low, High, Span, LogVolume: Double;
  end;
  TMarketData = class
  private
    FFourierLock: TCriticalSection;
    FFourierKey: string;
    FFourierCache: array of TFourierFit;
    FFourierIndices: array of Integer;
    FFourierLimit: Integer;
    procedure CheckAndPrepare;
  public
    constructor Create;
    destructor Destroy; override;
    procedure InvalidateFourier;
    procedure LimitFourierCache(Entries: Integer);
    function FourierAt(Index, Horizon: Integer; const Config: TFourierConfig): TFourierFit;
    function FourierQuality(Index, Horizon: Integer; const Fit: TFourierFit; ToleranceATR: Double): Double;
    procedure SampleFourier(Index, WindowSize, Horizon: Integer; const Config: TFourierConfig; out X: TVector; out Y: Double);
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
    procedure ForecastBounds(Split: TDataSplit; WindowSize, Horizon, ContextSize: Integer;
      out FirstIndex, LastIndex: Integer);
    procedure Sample(Index, WindowSize, Horizon: Integer; PScale, VScale: Double;
      out X: TVector; out Y: Double);
    function WindowScale(Index, WindowSize: Integer): TWindowScale;
    procedure SampleWindow(Index, WindowSize, Horizon: Integer; out X: TVector; out Y: Double);
    function WindowOutputReturn(Index, WindowSize: Integer; Output: Double): Double;
    function ReturnAt(Index, Horizon: Integer): Double;
    function Fingerprint: string;
  end;

function ParseStamp(const S: string): TDateTime;

implementation

constructor TMarketData.Create;
begin inherited Create; FFourierLock := TCriticalSection.Create; end;

destructor TMarketData.Destroy;
begin FFourierCache := nil; FFourierLock.Free; inherited Destroy; end;

procedure TMarketData.InvalidateFourier;
begin
  FFourierLock.Acquire;
  try FFourierCache := nil; FFourierIndices := nil; FFourierKey := ''; finally FFourierLock.Release; end;
end;

procedure TMarketData.LimitFourierCache(Entries: Integer);
begin
  if Entries<0 then raise Exception.Create('Invalid Fourier cache limit');
  InvalidateFourier; FFourierLimit := Entries;
end;

function TMarketData.FourierAt(Index, Horizon: Integer; const Config: TFourierConfig): TFourierFit;
var Key: string; Values: TVector; I, J, Slot, Slots: Integer; ATR, Prev, TR: Double;
begin
  ValidateFourier(Config);
  if (Index < Config.HistoryBars-1) or (Index > High(Bars)) then
    raise Exception.CreateFmt('FT potřebuje %d známých svíček; k dispozici %d', [Config.HistoryBars,Index+1]);
  Key := FourierKey(Config,Horizon);
  FFourierLock.Acquire;
  try
    if Key <> FFourierKey then begin FFourierCache := nil; FFourierIndices := nil; FFourierKey := Key; end;
    Slots := Length(Bars); if FFourierLimit>0 then Slots := Min(Slots,FFourierLimit);
    if Length(FFourierCache) <> Slots then begin
      SetLength(FFourierCache,Slots); SetLength(FFourierIndices,Slots);
      for I := 0 to Slots-1 do FFourierIndices[I] := -1;
    end;
    Slot := Index mod Slots;
    { Posledni svicka se muze menit s kazdym tickem. Ta do trvale cache nepatri. }
    if (FFourierIndices[Slot]<>Index) or not FFourierCache[Slot].Ready or (Index = High(Bars)) then begin
      SetLength(Values,Config.HistoryBars); ATR := 0;
      for I := 0 to Config.HistoryBars-1 do begin
        J := Index-I; Values[I] := (Bars[J].Open+Bars[J].High+Bars[J].Low+Bars[J].Close)/4;
        if I < Min(14,Config.HistoryBars-1) then begin
          Prev := Bars[Max(0,J-1)].Close;
          TR := Max(Bars[J].High-Bars[J].Low,Max(Abs(Bars[J].High-Prev),Abs(Bars[J].Low-Prev)));
          ATR := ATR+TR/Min(14,Config.HistoryBars-1);
        end;
      end;
      ATR := Max(ATR,Max(1e-12,Abs(Values[0])*1e-8));
      FFourierCache[Slot] := FitFourier(Values,ATR,Horizon,Config);
      FFourierIndices[Slot] := Index;
    end;
    Result := FFourierCache[Slot];
  finally FFourierLock.Release; end;
end;

function TMarketData.FourierQuality(Index, Horizon: Integer; const Fit: TFourierFit; ToleranceATR: Double): Double;
var J: Integer; Actual, Error: Double;
begin
  if (Index+Horizon > High(Bars)) or (Horizon < 1) or (Length(Fit.Future) <> Horizon+1) then
    raise Exception.Create('Skutečná kvalita FT zatím není známá');
  Error := 0;
  for J := 1 to Horizon do begin
    Actual := (Bars[Index+J].Open+Bars[Index+J].High+Bars[Index+J].Low+Bars[Index+J].Close)/4;
    Error := Error+Sqr((Fit.Future[J]-Actual)/(Fit.Scale*ToleranceATR))/Horizon;
  end;
  Result := 1/(1+Error);
end;

procedure TMarketData.SampleFourier(Index, WindowSize, Horizon: Integer; const Config: TFourierConfig; out X: TVector; out Y: Double);
var Fit: TFourierFit; Old, Past: TVector; Scale: TWindowScale; K, J, B, At, Next: Integer; P, Fraction, Actual: Double;
begin
  Fit := FourierAt(Index,Horizon,Config); SampleWindow(Index,WindowSize,Horizon,Old,Y);
  Scale := WindowScale(Index,WindowSize); Past := FourierSegment(Fit,WindowSize-1,-1,WindowSize);
  SetLength(X,WindowSize*FourierFeatureCount);
  for K := 0 to WindowSize-1 do begin
    B := K*FourierFeatureCount;
    for J := 0 to WindowFeatureCount-1 do X[B+J] := Old[K*WindowFeatureCount+J];
    J := Index-WindowSize+1+K;
    Actual := (Bars[J].Open+Bars[J].High+Bars[J].Low+Bars[J].Close)/4;
    X[B+9] := Clamp((Past[K]-Scale.Low)/Scale.Span,-8,8);
    X[B+10] := Clamp((Actual-Past[K])/Fit.Scale,-8,8);
    P := K*Horizon/(WindowSize-1); At := Floor(P); Next := Min(Horizon,At+1); Fraction := P-At;
    X[B+11] := Clamp((Fit.Future[At]*(1-Fraction)+Fit.Future[Next]*Fraction-Fit.Anchor)/Fit.Scale,-8,8);
    X[B+12] := Clamp((Fit.Future[Next]-Fit.Future[Max(0,Next-1)])/Fit.Scale,-8,8);
    X[B+13] := Clamp(Fit.FitRMSE,0,8);
    X[B+14] := Length(Fit.Frequency)/Config.Harmonics; X[B+15] := Fit.DominantFrequency/Pi;
  end;
  Y := 0;
  if Index+Horizon <= High(Bars) then Y := QualityLogit(FourierQuality(Index,Horizon,Fit,Config.ToleranceATR));
end;

function ParseStamp(const S: string): TDateTime;
var V: string; P, Y, M, D, HH, NN, SS, MS, N, TZH, TZM, Sign: Integer; Sep: Char;
  function Number(MinDigits, MaxDigits: Integer): Integer;
  var Start: Integer;
  begin
    Start := P; Result := 0;
    while (P <= Length(V)) and (V[P] in ['0'..'9']) do begin
      if P - Start >= MaxDigits then raise Exception.Create('Too many timestamp digits');
      Result := Result * 10 + Ord(V[P]) - Ord('0'); Inc(P);
    end;
    if P - Start < MinDigits then raise Exception.Create('Missing timestamp digits');
  end;
  procedure Expect(C: Char);
  begin
    if (P > Length(V)) or (V[P] <> C) then raise Exception.Create('Invalid timestamp separator');
    Inc(P);
  end;
begin
  V := Trim(S); P := 1; HH := 0; NN := 0; SS := 0; MS := 0; TZH := 0; TZM := 0; Sign := 0;
  Y := Number(4,4);
  if (P > Length(V)) or not (V[P] in ['-', '.', '/']) then raise Exception.Create('Expected YYYY-MM-DD date');
  Sep := V[P]; Inc(P); M := Number(1,2); Expect(Sep); D := Number(1,2);
  if P <= Length(V) then begin
    if not (V[P] in [' ', 'T', 't']) then raise Exception.Create('Expected date/time separator');
    Inc(P); HH := Number(1,2); Expect(':'); NN := Number(2,2);
    if (P <= Length(V)) and (V[P] = ':') then begin
      Inc(P); SS := Number(2,2);
      if (P <= Length(V)) and (V[P] = '.') then begin
        Inc(P); N := 0;
        while (P <= Length(V)) and (V[P] in ['0'..'9']) do begin
          if N < 3 then MS := MS * 10 + Ord(V[P]) - Ord('0');
          Inc(P); Inc(N);
        end;
        if (N = 0) or (N > 9) then raise Exception.Create('Invalid fractional seconds');
        while N < 3 do begin MS := MS * 10; Inc(N); end;
      end;
    end;
    if (P <= Length(V)) and (V[P] in ['Z','z']) then Inc(P)
    else if (P <= Length(V)) and (V[P] in ['+','-']) then begin
      Sign := 1; if V[P] = '-' then Sign := -1;
      Inc(P); TZH := Number(2,2); Expect(':'); TZM := Number(2,2);
      if (TZH > 14) or (TZM > 59) or ((TZH = 14) and (TZM <> 0)) then
        raise Exception.Create('Invalid UTC offset');
    end;
  end;
  if P <= Length(V) then raise Exception.Create('Unexpected timestamp suffix');
  Result := EncodeDate(Y,M,D) + EncodeTime(HH,NN,SS,MS) - Sign * (TZH*60+TZM)/1440;
end;

procedure TMarketData.CheckAndPrepare;
var I: Integer; B: TBar; S1, S2, V1, V2, R, V: Double;
begin
  InvalidateFourier;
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

procedure TMarketData.ForecastBounds(Split: TDataSplit; WindowSize, Horizon, ContextSize: Integer;
  out FirstIndex, LastIndex: Integer);
begin
  Bounds(Split,WindowSize,Horizon,FirstIndex,LastIndex);
  { Delsi FT kontext smi sahat do predchoziho oddilu. Zadny cil pres hranici nesmi. }
  FirstIndex := Max(FirstIndex,ContextSize-1);
  if FirstIndex > LastIndex then raise Exception.CreateFmt('Nedostatek dat pro FT historii %d svíček v oddílu %d', [ContextSize,Ord(Split)+1]);
end;

procedure TMarketData.LoadCSV(const FileName: string);
var F: TSharedTextReader; Line, H: string; Fields, Headers: TStringList;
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
    F := TSharedTextReader.Create(FileName);
    try
      if not F.ReadLine(Line) then raise Exception.Create('Empty CSV');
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
      while F.ReadLine(Line) do begin
        Inc(RowNo);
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
    finally F.Free; end;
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

function TMarketData.WindowScale(Index, WindowSize: Integer): TWindowScale;
var I: Integer; RangeValue, Padding: Double;
begin
  if (WindowSize < 2) or (WindowSize > MaxWindowSize) or
    (Index < WindowSize - 1) or (Index >= Length(Bars)) then
    raise Exception.Create('Sliding window outside available history');
  Result.First := Index - WindowSize + 1; Result.Last := Index;
  Result.Low := Bars[Result.First].Low; Result.High := Bars[Result.First].High;
  Result.LogVolume := 0;
  for I := Result.First to Index do begin
    Result.Low := Min(Result.Low, Bars[I].Low); Result.High := Max(Result.High, Bars[I].High);
    Result.LogVolume := Max(Result.LogVolume, Ln(1 + Bars[I].Volume));
  end;
  RangeValue := Max(Result.High - Result.Low, Max(1e-12, Bars[Index].Close * 1e-6));
  Padding := 0.1 * RangeValue;
  Result.Low := Result.Low - Padding; Result.High := Result.High + Padding;
  Result.Span := Result.High - Result.Low;
  Result.LogVolume := Max(1.0, Result.LogVolume);
end;

procedure TMarketData.SampleWindow(Index, WindowSize, Horizon: Integer; out X: TVector; out Y: Double);
var S: TWindowScale; I, J, K: Integer; HourAngle, DayAngle, Price: Double; B: TBar;
begin
  if Horizon < 1 then raise Exception.Create('Invalid window horizon');
  S := WindowScale(Index, WindowSize);
  SetLength(X, WindowSize * WindowFeatureCount);
  for I := 0 to WindowSize - 1 do begin
    J := S.First + I; K := I * WindowFeatureCount; B := Bars[J];
    X[K] := (B.Open - S.Low) / S.Span; X[K+1] := (B.High - S.Low) / S.Span;
    X[K+2] := (B.Low - S.Low) / S.Span; X[K+3] := (B.Close - S.Low) / S.Span;
    HourAngle := 2 * Pi * (HourOf(B.Time) * 60 + MinuteOf(B.Time)) / 1440;
    DayAngle := 2 * Pi * (DayOfWeek(B.Time) - 1) / 7;
    X[K+4] := Sin(HourAngle); X[K+5] := Cos(HourAngle);
    X[K+6] := Sin(DayAngle); X[K+7] := Cos(DayAngle);
    X[K+8] := Ln(1 + B.Volume) / S.LogVolume;
  end;
  Y := 0;
  if Index + Horizon < Length(Bars) then begin
    B := Bars[Index + Horizon]; Price := (B.Open + B.High + B.Low + B.Close) / 4;
    { Cil smi opustit okno. Orezat budoucnost by byl az prilis levny optimismus. }
    Y := (Price - S.Low) / S.Span;
  end;
end;

function TMarketData.WindowOutputReturn(Index, WindowSize: Integer; Output: Double): Double;
var S: TWindowScale; Price: Double;
begin
  if not Finite(Output) then raise Exception.Create('Non-finite window prediction');
  S := WindowScale(Index, WindowSize); Price := S.Low + Output * S.Span;
  if not Finite(Price) then raise Exception.Create('Non-finite window price');
  Result := Ln(Max(Price, Bars[Index].Close * 1e-12) / Bars[Index].Close);
end;

end.
