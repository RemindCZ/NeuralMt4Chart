unit rf_strategy_cache;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, rf_types, rf_data, rf_network, rf_fourier, rf_strategy, rf_io;

const StrategyCacheVersion = 2;
type
  TCacheStage = (csQuality, csPolicy, csValidation, csTest);
  TCacheProgress = procedure(const Text: string; Done, Total: Int64) of object;
  TCacheHeader = packed record
    Magic, Version, SourceHash, SettingsHash: LongWord;
    Width, WindowSize, Horizon, Bars, Stride, Stage: LongInt;
    Count: Int64;
  end;
  TStrategySample = packed record
    Origin, Fold, Side: LongInt;
    Time, Quality, ATR, Close, EntryTime, Entry: Double;
    Inputs: TPolicyInput;
    NetR, Returns, StopFractions, ExitTime, ExitPrice: TActionValues;
    ExitIndex: array[0..PolicyActions-1] of LongInt;
    ExitKind, Ambiguous: array[0..PolicyActions-1] of Byte;
  end;
  TStrategyCacheReader = class
  private
    F: TFileStream;
    FPacked: array of Single;
    FRead: Int64;
  public
    Header: TCacheHeader;
    constructor Create(const FileName: string);
    destructor Destroy; override;
    function Read(out S: TStrategySample; out X: TVector): Boolean;
    procedure Rewind;
    procedure SeekSample(Index: Int64);
    procedure SeekOrigin(Origin: Integer);
  end;

function FileFingerprint(const FileName: string): LongWord;
function TextFingerprint(const Text: string): LongWord;
function CacheSettingsHash(WindowSize,Horizon,Stride: Integer;
  const FT: TFourierConfig; CostBps: Double; DistanceScale: Double = 1): LongWord;
function StageName(S: TCacheStage): string;
function SampleStage(Origin,Horizon,Bars: Integer; out Stage: TCacheStage; out Fold: Integer): Boolean;
procedure BuildStrategyCache(const SourceFile,Directory: string; WindowSize,Horizon,Stride: Integer;
  const FT: TFourierConfig; CostBps: Double; ContinueWork: TContinueCalculation;
  Progress: TCacheProgress; DistanceScale: Double = 1);

implementation

function TextFingerprint(const Text: string): LongWord;
var I: Integer;
begin
  Result := 2166136261;
  for I := 1 to Length(Text) do Result := LongWord((QWord(Result xor Ord(Text[I]))*16777619) and $FFFFFFFF);
end;

function FileFingerprint(const FileName: string): LongWord;
var F: TFileStream; B: array[0..65535] of Byte; N,I: Integer;
begin
  Result := 2166136261; F := TFileStream.Create(FileName,fmOpenRead or fmShareDenyWrite);
  try
    repeat
      N := F.Read(B,SizeOf(B));
      for I := 0 to N-1 do Result := LongWord((QWord(Result xor B[I])*16777619) and $FFFFFFFF);
    until N=0;
  finally F.Free; end;
end;

function CacheSettingsHash(WindowSize,Horizon,Stride: Integer;
  const FT: TFourierConfig; CostBps: Double; DistanceScale: Double): LongWord;
begin
  Result := TextFingerprint(IntToStr(StrategyCacheVersion)+'|'+IntToStr(WindowSize)+'|'+
    IntToStr(Horizon)+'|'+IntToStr(Stride)+'|'+FourierKey(FT,Horizon)+'|'+RealText(CostBps));
  if DistanceScale<>1 then Result := TextFingerprint(IntToStr(Result)+'|'+RealText(DistanceScale));
end;

function StageName(S: TCacheStage): string;
begin
  case S of
    csQuality: Result := 'quality'; csPolicy: Result := 'policy';
    csValidation: Result := 'validation'; csTest: Result := 'test';
  end;
end;

function SampleStage(Origin,Horizon,Bars: Integer; out Stage: TCacheStage; out Fold: Integer): Boolean;
var Q,P,V: Integer;
begin
  Q := Bars*2 div 5; P := Bars*3 div 5; V := Bars*4 div 5; Fold := 0;
  Result := True;
  if Origin<Q then begin Stage := csQuality; Result := Origin+Horizon<Q; end
  else if Origin<P then begin Stage := csPolicy; Result := Origin+Horizon<P; end
  else if Origin<V then begin
    Stage := csValidation; Fold := Min(2,(Origin-P)*3 div (V-P));
    { Labels never reach the next validation block. }
    Result := Origin+Horizon<P+(V-P)*(Fold+1) div 3;
  end else begin Stage := csTest; Result := Origin+Horizon<Bars; end;
end;

constructor TStrategyCacheReader.Create(const FileName: string);
var Size: Int64;
begin
  inherited Create; F := TFileStream.Create(FileName,fmOpenRead or fmShareDenyWrite);
  try
    F.ReadBuffer(Header,SizeOf(Header));
    if (Header.Magic<>$52465343) or (Header.Version<>StrategyCacheVersion) or
      (Header.WindowSize<4) or (Header.WindowSize>MaxWindowSize) or
      (Header.Width<>Header.WindowSize*FourierFeatureCount) or (Header.Count<1) or
      (Header.Horizon<1) or (Header.Horizon>256) or (Header.Stage<0) or (Header.Stage>3) then
      raise Exception.Create('Invalid strategy cache header');
    Size := SizeOf(Header)+Header.Count*(SizeOf(TStrategySample)+Int64(Header.Width)*SizeOf(Single));
    if F.Size<>Size then raise Exception.Create('Incomplete strategy cache');
    SetLength(FPacked,Header.Width);
  except FreeAndNil(F); raise; end;
end;

destructor TStrategyCacheReader.Destroy;
begin F.Free; inherited Destroy; end;

procedure TStrategyCacheReader.Rewind;
begin F.Position := SizeOf(Header); FRead := 0; end;

procedure TStrategyCacheReader.SeekSample(Index: Int64);
begin
  if (Index<0) or (Index>Header.Count) then raise Exception.Create('Invalid strategy cache position');
  F.Position := SizeOf(Header)+Index*(SizeOf(TStrategySample)+Int64(Header.Width)*SizeOf(Single));
  FRead := Index;
end;

procedure TStrategyCacheReader.SeekOrigin(Origin: Integer);
var L,H,M: Int64; S: TStrategySample; X: TVector;
begin
  L := 0; H := Header.Count;
  while L<H do begin
    M := L+(H-L) div 2; SeekSample(M); Read(S,X);
    if S.Origin<Origin then L := M+1 else H := M;
  end;
  SeekSample(L);
end;

function TStrategyCacheReader.Read(out S: TStrategySample; out X: TVector): Boolean;
var I: Integer;
begin
  Result := FRead<Header.Count; if not Result then Exit;
  F.ReadBuffer(S,SizeOf(S)); F.ReadBuffer(FPacked[0],Header.Width*SizeOf(Single));
  SetLength(X,Header.Width); for I := 0 to High(X) do X[I] := FPacked[I]; Inc(FRead);
end;

procedure BuildStrategyCache(const SourceFile,Directory: string; WindowSize,Horizon,Stride: Integer;
  const FT: TFourierConfig; CostBps: Double; ContinueWork: TContinueCalculation; Progress: TCacheProgress; DistanceScale: Double);
var Data: TMarketData; Streams: array[TCacheStage] of TFileStream;
  Headers: array[TCacheStage] of TCacheHeader; S: TCacheStage; Fold,I,J,N: Integer;
  R: TStrategySample; Fit: TFourierFit; X: TVector; Y: Double;
  PackedX: array of Single; Trade: TBarrierResult; SourceHash,SettingsHash: LongWord;
  Reader: TStrategyCacheReader; Ready: Boolean; FileName: string;
begin
  ValidateFourier(FT);
  if (WindowSize<4) or (WindowSize>MaxWindowSize) or (Horizon<1) or (Horizon>256) or
    (Stride<1) or (Stride>1024) or not Finite(DistanceScale) or (DistanceScale<0.5) or
    (DistanceScale>8) then raise Exception.Create('Invalid cache configuration');
  ForceDirectories(Directory); SourceHash := FileFingerprint(SourceFile);
  SettingsHash := CacheSettingsHash(WindowSize,Horizon,Stride,FT,CostBps,DistanceScale); Ready := True;
  for S := Low(S) to High(S) do begin
    Streams[S] := nil; FileName := IncludeTrailingPathDelimiter(Directory)+StageName(S)+'.rfc';
    if not FileExists(FileName) then begin Ready := False; Continue; end;
    Reader := TStrategyCacheReader.Create(FileName);
    try
      if (Reader.Header.SourceHash<>SourceHash) or (Reader.Header.SettingsHash<>SettingsHash) or
        (Reader.Header.Stage<>Ord(S)) then raise Exception.Create('Cache belongs to different data/settings; use a new run directory');
    finally Reader.Free; end;
  end;
  if Ready then begin if Assigned(Progress) then Progress('Cache ověřena / obnova',1,1); Exit; end;
  Data := TMarketData.Create;
  try
    Data.LoadCSV(SourceFile); Data.LimitFourierCache(8);
    { Posledni exportovana svicka muze byt stale rozepsana. }
    N := Length(Data.Bars)-1;
    if N*2 div 5<Max(WindowSize,FT.HistoryBars)+Horizon+64 then raise Exception.Create('Not enough quality-training history');
    if Assigned(Progress) then Progress('Příprava kauzálních FT vzorků',0,N);
    for S := Low(S) to High(S) do begin
      FillChar(Headers[S],SizeOf(TCacheHeader),0);
      Headers[S].Magic := $52465343; Headers[S].Version := StrategyCacheVersion;
      Headers[S].SourceHash := SourceHash; Headers[S].SettingsHash := SettingsHash;
      Headers[S].WindowSize := WindowSize; Headers[S].Width := WindowSize*FourierFeatureCount;
      Headers[S].Horizon := Horizon; Headers[S].Bars := N; Headers[S].Stride := Stride; Headers[S].Stage := Ord(S);
      Streams[S] := TFileStream.Create(IncludeTrailingPathDelimiter(Directory)+StageName(S)+'.rfc.writing',fmCreate);
      Streams[S].WriteBuffer(Headers[S],SizeOf(TCacheHeader));
    end;
    I := Max(24,Max(WindowSize-1,FT.HistoryBars-1));
    while I+Horizon<N do begin
      if Assigned(ContinueWork) and not ContinueWork() then raise EAbort.Create('Příprava přerušena');
      if SampleStage(I,Horizon,N,S,Fold) then begin
        FillChar(R,SizeOf(R),0); R.Origin := I; R.Fold := Fold; R.Time := Data.Bars[I].Time;
        Fit := Data.FourierAt(I,Horizon,FT); Data.SampleFourier(I,WindowSize,Horizon,FT,X,Y);
        R.Quality := QualityScore(Y); R.ATR := Fit.Scale; R.Close := Data.Bars[I].Close;
        R.Entry := Data.Bars[I+1].Open; R.EntryTime := Data.Bars[I+1].Time;
        R.Side := FourierSide(Fit,R.Close,Horizon); R.Inputs := PolicyInput(Data,I,Horizon,Fit,0);
        if R.Side<>0 then for J := 0 to PolicyActions-1 do begin
          Trade := SimulateBarrier(Data,I,Horizon,R.Side,J,Fit.Scale,CostBps,DistanceScale);
          R.NetR[J] := Trade.NetR; R.Returns[J] := Trade.NetReturn; R.StopFractions[J] := Trade.StopFraction;
          R.ExitIndex[J] := Trade.ExitIndex; R.ExitKind[J] := Ord(Trade.ExitKind); R.Ambiguous[J] := Ord(Trade.Ambiguous);
          R.ExitTime[J] := Data.Bars[Trade.ExitIndex].Time; R.ExitPrice[J] := Trade.ExitPrice;
        end;
        SetLength(PackedX,Length(X)); for J := 0 to High(X) do PackedX[J] := X[J];
        Streams[S].WriteBuffer(R,SizeOf(R)); Streams[S].WriteBuffer(PackedX[0],Length(PackedX)*SizeOf(Single));
        Inc(Headers[S].Count);
      end;
      if ((I div Stride) mod 256=0) and Assigned(Progress) then Progress('Příprava kauzálních FT vzorků',I,N);
      Inc(I,Stride);
    end;
    for S := Low(S) to High(S) do begin
      if Headers[S].Count<16 then raise Exception.Create('Too few records in '+StageName(S));
      Streams[S].Position := 0; Streams[S].WriteBuffer(Headers[S],SizeOf(TCacheHeader));
      FileName := IncludeTrailingPathDelimiter(Directory)+StageName(S)+'.rfc';
      CommitFile(Streams[S],FileName+'.writing',FileName);
    end;
    if Assigned(Progress) then Progress('FT cache připravena',N,N);
  finally
    for S := Low(S) to High(S) do Streams[S].Free;
    Data.Free;
  end;
end;

end.
