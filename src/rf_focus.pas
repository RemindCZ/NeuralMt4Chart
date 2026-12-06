unit rf_focus;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, Types, Forms, Controls, Graphics, ExtCtrls,
  StdCtrls, rf_types, rf_data, rf_ui;

type
  TPredictionFrame = record
    Bars: TBars;
    Historical, Inputs: TVector;
    Average, FutureCurve: TVector;
    ProjectionTitle: string;
    Symbol, PeriodName, Status, ModelName, ModelKey: string;
    Live, Fresh, Partial, HasForecast, Synthetic: Boolean;
    WindowSize, Horizon, PeriodSeconds, FourierHistory: Integer;
    InputMode: TInputMode;
    Bid, Ask, Price, Forecast, ReturnBP, TickAge: Double;
    Quality, QualityThreshold: Double;
    OriginTime: TDateTime;
    CalculationMS: QWord;
  end;
  TObservedEstimate = record
    Received: QWord;
    Value: Double;
  end;
  TObservedEstimates = array of TObservedEstimate;
  TPredictionView = class(TCustomControl)
  private
    FFrame: TPredictionFrame;
    FTrace: TObservedEstimates;
    FLastChange: QWord;
    FScale: Double;
    function SX(X: Double): Integer;
    procedure Ink(X, Y: Double; const S: string; Size: Integer;
      AColor: TColor; Bold: Boolean = False);
    procedure Rule(X1, Y1, X2, Y2: Double; AColor: TColor; Thickness: Integer = 1);
    procedure Block(X1, Y1, X2, Y2: Double; AColor: TColor);
    procedure Ring(X, Y, Radius: Double; AColor: TColor; Thickness: Integer = 1);
  public
    ShowWindow: Boolean;
    constructor Create(AOwner: TComponent); override;
    procedure SetFrame(const Value: TPredictionFrame);
    procedure Paint; override;
  end;
  TPredictionDetail = class(TForm)
  private
    FView: TPredictionView;
    FPin, FWindow: TCheckBox;
    FStatus: TLabel;
    procedure PinChanged(Sender: TObject);
    procedure WindowChanged(Sender: TObject);
    procedure ReturnToWorkbench(Sender: TObject);
    procedure HideDetail(Sender: TObject; var CloseAction: TCloseAction);
  public
    constructor Create(AOwner: TComponent); override;
    procedure SetFrame(const Value: TPredictionFrame);
    procedure RefreshClock;
  end;

implementation

const
  Back = $1D140E;
  Surface = $291E15;
  Grid = $3B3024;
  Pale = $E6E7D9;
  Muted = $A59982;
  Cyan = $DCCA70;
  Gold = $76C2F3;
  UpColor = $ABC97B;
  DownColor = $8C87E7;

function PriceText(Value: Double): string;
begin
  if Abs(Value) >= 100 then Result := FormatFloat('0.00', Value)
  else Result := FormatFloat('0.00000', Value);
end;

function SignedText(Value: Double): string;
begin
  Result := FormatFloat('0.00', Value);
  if Value > 0 then Result := '+' + Result;
end;

constructor TPredictionView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  DoubleBuffered := True; Color := Back; ShowWindow := True;
end;

procedure TPredictionView.SetFrame(const Value: TPredictionFrame);
var DataChanged: Boolean; I, N, First: Integer; ClockNow: QWord;
begin
  ClockNow := GetTickCount64;
  if (Value.ModelKey <> FFrame.ModelKey) or (Value.Symbol <> FFrame.Symbol) or
    (Value.PeriodName <> FFrame.PeriodName) or (Value.Live <> FFrame.Live) or
    not Value.HasForecast then FTrace := nil;
  DataChanged := (Value.Bid <> FFrame.Bid) or (Value.Ask <> FFrame.Ask) or
    (Value.Forecast <> FFrame.Forecast) or (Value.Quality <> FFrame.Quality) or (Value.OriginTime <> FFrame.OriginTime);
  if Value.Live and Value.Fresh and Value.HasForecast and
    (DataChanged or (Length(FTrace) = 0)) then begin
    FLastChange := ClockNow;
    First := 0;
    while (First < Length(FTrace)) and (ClockNow - FTrace[First].Received > 60000) do Inc(First);
    N := Length(FTrace) - First;
    if N > 239 then begin Inc(First, N - 239); N := 239; end;
    for I := 0 to N - 1 do FTrace[I] := FTrace[I + First];
    SetLength(FTrace, N + 1);
    FTrace[N].Received := ClockNow; FTrace[N].Value := Value.ReturnBP;
    if Value.InputMode = imFourierQuality then FTrace[N].Value := 100*Value.Quality;
  end;
  { Zadny ukazatel do ziveho trhu. Referencni citani je levnejsi nez seance s debuggerem. }
  FFrame := Value;
  Invalidate;
end;

function TPredictionView.SX(X: Double): Integer;
begin Result := Round(X * FScale); end;

procedure TPredictionView.Ink(X, Y: Double; const S: string; Size: Integer;
  AColor: TColor; Bold: Boolean);
begin
  Canvas.Brush.Style := bsClear; Canvas.Font.Name := 'Tahoma';
  Canvas.Font.Height := -SX(Size); Canvas.Font.Color := AColor;
  if Bold then Canvas.Font.Style := [fsBold] else Canvas.Font.Style := [];
  Canvas.TextOut(SX(X), SX(Y), S); Canvas.Brush.Style := bsSolid;
end;

procedure TPredictionView.Rule(X1, Y1, X2, Y2: Double; AColor: TColor; Thickness: Integer);
begin
  Canvas.Pen.Style := psSolid; Canvas.Pen.Width := Max(1, SX(Thickness));
  Canvas.Pen.Color := AColor;
  Canvas.Line(SX(X1), SX(Y1), SX(X2), SX(Y2)); Canvas.Pen.Width := 1;
end;

procedure TPredictionView.Block(X1, Y1, X2, Y2: Double; AColor: TColor);
begin
  Canvas.Brush.Style := bsSolid; Canvas.Brush.Color := AColor;
  Canvas.FillRect(Rect(SX(X1), SX(Y1), SX(X2), SX(Y2)));
end;

procedure TPredictionView.Ring(X, Y, Radius: Double; AColor: TColor; Thickness: Integer);
begin
  Canvas.Brush.Style := bsClear; Canvas.Pen.Color := AColor;
  Canvas.Pen.Width := Max(1, SX(Thickness)); Canvas.Pen.Style := psSolid;
  Canvas.Ellipse(SX(X - Radius), SX(Y - Radius), SX(X + Radius), SX(Y + Radius));
  Canvas.Pen.Width := 1; Canvas.Brush.Style := bsSolid;
end;

procedure TPredictionView.Paint;
var F: TPredictionFrame; W, H, Side, LeftX, RightX, TopY, BottomY, NowX: Double;
  Lo, Hi, Span, X, Y, X2, Y2, V, Angle, CX, CY, RowY, CellW, Mid, Size: Double;
  I, J, N, First, HeatTop, Level, StartTrace, Features, RowStep: Integer;
  C, StatusColor: TColor; CaptionText, S, ChangeText: string;
  Points: array of TPoint; Trace: TObservedEstimates; ClockNow: QWord; TargetTime: TDateTime;
  function PX(Index: Integer): Double;
  begin Result := LeftX + (Index - First) * (NowX - LeftX) / Max(1, N - First - 1); end;
  function PY(Value: Double): Double;
  begin Result := BottomY - (Value - Lo) * (BottomY - TopY) / Span; end;
begin
  F := FFrame; Features := InputFeatures(F.InputMode); Trace := FTrace; { Stabilni snimek i pri prekresech behem vymeny modelu. }
  Canvas.Brush.Color := Back; Canvas.FillRect(ClientRect);
  if (Width < 100) or (Height < 100) then Exit;
  FScale := Min(Width / 1080, Height / 670);
  W := Width / FScale; H := Height / FScale; Side := W - 282;
  ClockNow := GetTickCount64;
  StatusColor := Gold; if F.Live and F.Fresh then StatusColor := UpColor;

  Rule(24, 18, 60, 18, Cyan, 2);
  if F.InputMode = imFourierQuality then Ink(72,10,'FOURIER  /  NEURAL QUALITY',12,Muted,True)
  else Ink(72, 10, 'NEURAL  /  PREDICTION', 12, Muted, True);
  CaptionText := F.Symbol; if CaptionText = '' then CaptionText := 'PREDIKCE';
  Ink(24, 35, CaptionText, 29, Pale, True);
  Ink(24, 70, F.PeriodName + '   /   ' + F.ModelName, 12, Muted);
  Ink(Side + 18, 22, FormatDateTime('hh:nn:ss', Now), 30, Pale);
  Ink(Side + 20, 59, 'HODINY PC  /  ' + FormatDateTime('dd.mm.yyyy', Now), 10, Muted);
  Rule(24, 94, W - 24, 94, Grid);

  { Tri cisla, zadna ozdobna pravdepodobnost vycucana z klobouku. }
  Mid := (Side - 48) / 3;
  Ink(24, 112, 'TRH / POSLEDNÍ CENA', 10, Muted, True);
  V := F.Price; if F.Live and (F.Bid > 0) then V := F.Bid;
  if V > 0 then S := PriceText(V) else S := '—';
  Ink(24, 133, S, 30, Pale);
  Ink(24 + Mid, 112, F.ProjectionTitle + ' / +' + IntToStr(F.Horizon) + ' SV.', 10, Gold, True);
  if F.HasForecast then S := PriceText(F.Forecast) else S := '—';
  Ink(24 + Mid, 133, S, 30, Gold);
  if Length(F.Average) > 0 then S := 'OD SOUČASNÉ MA' else S := 'OD VSTUPNÍ CENY';
  if F.InputMode = imFourierQuality then S := 'NN / KVALITA FT';
  Ink(24 + 2 * Mid, 112, S, 10, Muted, True);
  C := UpColor; if F.ReturnBP < 0 then C := DownColor;
  if F.HasForecast then ChangeText := SignedText(F.ReturnBP) else ChangeText := '—';
  if F.InputMode = imFourierQuality then begin
    C := DownColor; if F.Quality >= F.QualityThreshold then C := UpColor;
    S := '—'; if F.HasForecast then S := FormatFloat('0.0',100*F.Quality)+' / 100';
    Ink(24+2*Mid,133,S,28,C);
  end else Ink(24 + 2 * Mid, 133, ChangeText + ' bp', 28, C);

  Block(Side, 108, W - 24, H - 31, Surface);
  Block(Side, 108, Side + 3, 151, StatusColor);
  CaptionText := 'HISTORIE';
  if F.Live then begin
    if F.Fresh then CaptionText := 'ŽIVÝ PŘÍSUN' else CaptionText := 'DATA NEJSOU AKTUÁLNÍ';
  end;
  Ink(Side + 18, 122, CaptionText, 12, StatusColor, True);
  S := F.Status; if Length(S) > 36 then S := Copy(S, 1, 33) + '...';
  Ink(Side + 18, 143, S, 10, Muted);

  CX := Side + (W - 24 - Side) / 2; CY := 253;
  if (F.InputMode = imFourierQuality) and (Length(F.FutureCurve)>1) then begin
    Ink(Side+18,177,'DETAIL FT / VLASTNÍ CENOVÁ OSA',10,Gold,True);
    Lo := F.FutureCurve[0]; Hi := Lo;
    for I := 1 to High(F.FutureCurve) do begin Lo := Min(Lo,F.FutureCurve[I]); Hi := Max(Hi,F.FutureCurve[I]); end;
    Span := Max(1e-8,Hi-Lo);
    for I := 0 to 4 do Rule(Side+18,210+I*26,W-42,210+I*26,Grid);
    for I := 1 to High(F.FutureCurve) do begin
      X := Side+18+(I-1)*(W-Side-60)/High(F.FutureCurve); X2 := Side+18+I*(W-Side-60)/High(F.FutureCurve);
      Y := 314-(F.FutureCurve[I-1]-Lo)*104/Span; Y2 := 314-(F.FutureCurve[I]-Lo)*104/Span;
      Rule(X,Y,X2,Y2,Gold,2);
    end;
    Ink(Side+18,194,PriceText(Hi),10,Muted); Ink(Side+18,320,PriceText(Lo),10,Muted);
    Ink(W-130,320,'+'+IntToStr(F.Horizon)+' svíček',10,Muted);
  end else begin
  Ring(CX, CY, 74, Grid); Ring(CX, CY, 64, $52432E);
  for I := 0 to 47 do begin
    Angle := I * Pi / 24;
    V := 70; if I mod 4 = 0 then V := 66;
    Rule(CX + Cos(Angle) * V, CY + Sin(Angle) * V,
      CX + Cos(Angle) * 73, CY + Sin(Angle) * 73, $695742);
  end;
  if F.HasForecast then begin
    Ring(CX, CY, 60, C);
    if F.Live and F.Fresh and (ClockNow - FLastChange < 650) then
      Ring(CX, CY, 78, $807149);
    if Length(F.Average) > 0 then S := 'POSUN MA' else S := 'VÝSTUP SÍTĚ';
    Ink(CX - 40, CY - 33, S, 11, Muted);
    Size := 29; if Length(ChangeText) > 6 then Size := 23;
    Canvas.Font.Height := -SX(Size); Canvas.Font.Style := [];
    X := Canvas.TextWidth(ChangeText) / FScale;
    Ink(CX - X / 2, CY - 10, ChangeText, Round(Size), C);
    Ink(CX - 7, CY + 24, 'bp', 12, Muted);
  end else begin
    S := 'BEZ SÍTĚ'; if F.WindowSize > 0 then S := 'ČEKÁM';
    Ink(CX - 30, CY - 8, S, 12, Muted);
  end;
  end;

  if F.HasForecast then begin
    TargetTime := F.OriginTime + (F.Horizon + 1) * F.PeriodSeconds / 86400;
    if FFrame.InputMode <> imReturns then Ink(Side + 18, 347, 'CÍL / OHLC4 SVÍČKY', 10, Muted)
    else Ink(Side + 18, 347, 'CÍL / CLOSE SVÍČKY', 10, Muted);
    Ink(Side + 18, 365, FormatDateTime('dd.mm. hh:nn', TargetTime) + ' / čas dat', 15, Gold);
    Ink(Side + 18, 394, 'Vstup: ' + PriceText(F.Price), 12, Pale);
    S := 'uzavřená svíčka'; if F.Partial then S := 'vznikající svíčka';
    Ink(Side + 18, 415, S + ' / ' + IntToStr(F.WindowSize) + ' kroků', 11, Muted);
    if F.InputMode = imFourierQuality then Ink(Side+18,437,Format('FT historie %d / práh NN %.1f',[F.FourierHistory,100*F.QualityThreshold]),10,Muted);
  end else begin
    S := 'Načti nebo vytrénuj model.';
    if F.WindowSize > 0 then S := 'Čekám na vstupní data.';
    Ink(Side + 18, 353, S, 12, Muted);
  end;

  LeftX := 83; RightX := Side - 26; TopY := 219;
  BottomY := H - 215; if Features > 5 then BottomY := H - 245;
  if Features > 9 then BottomY := H - 99 - Features*14;
  if not ShowWindow then BottomY := H - 84;
  NowX := LeftX + (RightX - LeftX) * 0.71;
  Ink(24, 185, '01  /  CENOVÁ TRAJEKTORIE', 11, Muted, True);
  N := Length(F.Bars); First := Max(0, N - Max(36, F.WindowSize + 8));
  if (N > 1) and (BottomY > TopY + 40) then begin
    Lo := 1e100; Hi := -1e100;
    for I := First to N - 1 do begin
      Lo := Min(Lo, F.Bars[I].Low); Hi := Max(Hi, F.Bars[I].High);
      if (I < Length(F.Historical)) and (F.Historical[I] > 0) then begin
        Lo := Min(Lo, F.Historical[I]); Hi := Max(Hi, F.Historical[I]);
      end;
    end;
    if F.HasForecast then begin Lo := Min(Lo, F.Forecast); Hi := Max(Hi, F.Forecast); end;
    for I := First to Min(N - 1, High(F.Average)) do if F.Average[I] > 0 then begin Lo := Min(Lo, F.Average[I]); Hi := Max(Hi, F.Average[I]); end;
    for I := 0 to High(F.FutureCurve) do begin Lo := Min(Lo, F.FutureCurve[I]); Hi := Max(Hi, F.FutureCurve[I]); end;
    Span := Max(1e-8, Hi - Lo); Lo := Lo - Span * 0.2; Hi := Hi + Span * 0.2; Span := Hi - Lo;
    Block(NowX + 1, TopY, RightX, BottomY, $261E19);
    if ShowWindow and (F.WindowSize > 0) then begin
      X := PX(Max(First, N - F.WindowSize));
      Block(X, TopY, NowX, BottomY, $322B1C);
      Rule(X, TopY, X, BottomY, $5F5032);
      Ink(X + 6, TopY + 6, 'OKNO / ' + IntToStr(F.WindowSize), 10, Cyan);
    end;
    for I := 0 to 4 do begin
      Y := TopY + (BottomY - TopY) * I / 4;
      Rule(LeftX, Y, RightX, Y, Grid);
      Ink(5, Y - 7, PriceText(Hi - Span * I / 4), 10, Muted);
    end;
    for I := 0 to 5 do begin X := LeftX + (NowX - LeftX) * I / 5; Rule(X, TopY + 28, X, BottomY, Grid); end;
    { Cena ma zarit, ne prekricet data. Vypln zustava pod knotem svicky. }
    SetLength(Points, N - First + 2);
    Points[0] := Point(SX(LeftX), SX(BottomY));
    for I := First to N - 1 do Points[I - First + 1] := Point(SX(PX(I)), SX(PY(F.Bars[I].Close)));
    Points[High(Points)] := Point(SX(NowX), SX(BottomY));
    Canvas.Brush.Color := $332B1B; Canvas.Pen.Style := psClear; Canvas.Polygon(Points); Canvas.Pen.Style := psSolid;
    for I := First to N - 1 do begin
      X := PX(I); Rule(X, PY(F.Bars[I].Low), X, PY(F.Bars[I].High), $736B42);
      if I > First then begin
        X2 := PX(I - 1); Y2 := PY(F.Bars[I - 1].Close); Y := PY(F.Bars[I].Close);
        Rule(X2, Y2, X, Y, $4C4430, 5); Rule(X2, Y2, X, Y, Cyan, 2);
      end;
      if (I > First) and (I < Length(F.Historical)) and
        (F.Historical[I - 1] > 0) and (F.Historical[I] > 0) then
        Rule(PX(I - 1), PY(F.Historical[I - 1]), PX(I), PY(F.Historical[I]), $967251);
    end;
    Rule(NowX, TopY, NowX, BottomY, $80745C);
    for I := First + 1 to Min(N - 1, High(F.Average)) do
      if (F.Average[I - 1] > 0) and (F.Average[I] > 0) then
        Rule(PX(I - 1), PY(F.Average[I - 1]), PX(I), PY(F.Average[I]), UpColor, 2);
    Ink(NowX + 9, TopY + 7, 'PROJEKCE', 10, Gold, True);
    Ink(NowX + 9, TopY + 23, '+' + IntToStr(F.Horizon) + ' sv. / zvětšeno', 10, Muted);
    if F.HasForecast then begin
      Y := PY(F.Price); X2 := RightX - 22; Y2 := PY(F.Forecast);
      for I := 0 to 15 do begin
        X := NowX + (RightX - NowX) * I / 16; Rule(X, Y, X + 3, Y, $7A6B51);
      end;
      if Length(F.FutureCurve) > 1 then begin
        Y := PY(F.FutureCurve[0]);
        for I := 1 to High(F.FutureCurve) do begin
          X := NowX + (X2 - NowX) * (I - 1) / High(F.FutureCurve);
          V := NowX + (X2 - NowX) * I / High(F.FutureCurve);
          Rule(X, PY(F.FutureCurve[I - 1]), V, PY(F.FutureCurve[I]), $594732, 6);
        end;
        for I := 1 to High(F.FutureCurve) do begin
          X := NowX + (X2 - NowX) * (I - 1) / High(F.FutureCurve);
          V := NowX + (X2 - NowX) * I / High(F.FutureCurve);
          Rule(X, PY(F.FutureCurve[I - 1]), V, PY(F.FutureCurve[I]), Gold, 2);
        end;
      end else begin
        Rule(NowX, Y, X2, Y2, $594732, 7);
        Rule(NowX, Y, X2, Y2, Gold, 2);
      end;
      Ring(NowX, Y, 4, Cyan, 2); Ring(X2, Y2, 11, $80684A);
      Ring(X2, Y2, 6, Gold, 2);
      Block(X2 - 2, Y2 - 2, X2 + 3, Y2 + 3, Pale);
      Y := Y2 - 26; if Y < TopY + 47 then Y := Y2 + 14;
      Ink(NowX + 10, Min(BottomY - 25, Y), PriceText(F.Forecast), 15, Gold, True);
    end else Ink(LeftX + 20, TopY + 65, 'Čekám na výstup modelu…', 16, Muted);
    Ink(LeftX, BottomY + 10, FormatDateTime('hh:nn', F.Bars[First].Time), 10, Muted);
    Ink(NowX - 45, BottomY + 10, FormatDateTime('hh:nn', F.Bars[N - 1].Time), 10, Cyan);
    Ink(NowX + 10, BottomY + 10, F.ProjectionTitle + ' / projekce', 10, Gold);
    Ink(LeftX, BottomY + 29, 'CENA', 9, Cyan, True);
    Ink(LeftX + 55, BottomY + 29, 'ZPĚTNÝ PŘEPOČET', 9, $B29679);
    Ink(LeftX + 196, BottomY + 29, 'ODHAD', 9, Gold, True);
    if Length(F.Average) > 0 then Ink(LeftX + 270, BottomY + 29, F.ProjectionTitle, 9, UpColor, True);
  end else Ink(34, 250, 'Čekám na tržní data…', 18, Muted);

  if ShowWindow then begin
    HeatTop := Round(H - 149); RowStep := 17;
    if Features > 5 then begin HeatTop := Round(H - 190); RowStep := 14; end;
    if Features > 9 then HeatTop := Round(H-44-Features*14);
    Ink(24, HeatTop - 15, '02  /  PAMĚŤ SÍTĚ', 11, Muted, True);
    Ink(225, HeatTop - 15, 'skutečné vstupy / čas →', 11, Muted);
    Ink(Side - 133, HeatTop - 15, '−', 12, DownColor); Ink(Side - 112, HeatTop - 15, '0', 12, Muted);
    Ink(Side - 92, HeatTop - 15, '+', 12, UpColor);
    if (F.WindowSize > 0) and (Length(F.Inputs) = F.WindowSize * Features) then begin
      CellW := (Side - 130) / F.WindowSize;
      for J := 0 to Features - 1 do begin
        RowY := HeatTop + 12 + J * RowStep;
        Ink(24, RowY, FeatureName(F.InputMode, J), 11, Muted);
        for I := 0 to F.WindowSize - 1 do begin
          V := F.Inputs[I * Features + J];
          if F.InputMode <> imReturns then begin if (J < 4) or (J = 8) or (J = 9) then V := 2*V-1; end else V := V/3;
          Level := Round(Clamp(Abs(V), 0, 1) * 145);
          if V >= 0 then C := RGBToColor(28 + Level div 5, 48 + Level, 49 + Level div 2)
          else C := RGBToColor(58 + Level, 38 + Level div 6, 51 + Level div 5);
          X := 83 + I * CellW; Block(X, RowY, X + Max(1, CellW - 2), RowY + 13, C);
        end;
        V := F.Inputs[(F.WindowSize - 1) * Features + J];
        C := UpColor; if V < 0 then C := DownColor;
        Ink(Side - 41, RowY, SignedText(V), 10, C);
      end;
    end else Ink(83, HeatTop + 38, 'Vstupní okno bude dostupné po načtení modelu.', 12, Muted);
  end;

  RowY := H - 185;
  Rule(Side + 18, RowY - 15, W - 42, RowY - 15, Grid);
  Ink(Side + 18, RowY, 'ODEČTY ODHADU / 60 s', 10, Muted, True);
  StartTrace := 0;
  while (StartTrace < Length(Trace)) and (ClockNow - Trace[StartTrace].Received > 60000) do Inc(StartTrace);
  if F.Live and (Length(Trace) - StartTrace > 1) then begin
    Lo := 1e100; Hi := -1e100;
    for I := StartTrace to High(Trace) do begin Lo := Min(Lo, Trace[I].Value); Hi := Max(Hi, Trace[I].Value); end;
    Span := Max(0.01, Hi - Lo);
    for I := StartTrace + 1 to High(Trace) do begin
      X := Side + 18 + (1 - (ClockNow - Trace[I - 1].Received) / 60000) * (W - Side - 62);
      X2 := Side + 18 + (1 - (ClockNow - Trace[I].Received) / 60000) * (W - Side - 62);
      Y := RowY + 72 - (Trace[I - 1].Value - Lo) * 42 / Span;
      Y2 := RowY + 72 - (Trace[I].Value - Lo) * 42 / Span;
      Rule(X, Y, X2, Y2, Gold, 2);
    end;
    if F.InputMode = imFourierQuality then Ink(Side+18,RowY+20,FormatFloat('0.0',Hi)+' / 100',10,Muted)
    else Ink(Side + 18, RowY + 20, SignedText(Hi) + ' bp', 10, Muted);
  end else begin
    S := 'Čekám na další živé odečty.'; if not F.Live then S := 'Historický snímek / bez ticků.';
    Ink(Side + 18, RowY + 39, S, 11, Muted);
  end;
  S := 'HISTORICKÁ DATA';
  if F.Live then S := 'Tick ' + FormatFloat('0.0', F.TickAge) + ' s / výpočet ' + IntToStr(F.CalculationMS) + ' ms';
  Ink(Side + 18, H - 78, S, 11, StatusColor);
  if F.Synthetic then S := 'MODEL ZE SYNTETICKÝCH DAT'
  else if F.Partial then S := 'PRŮBĚŽNÝ VSTUP / neuzavřený bar' else S := 'VSTUP / uzavřené svíčky';
  Ink(Side + 18, H - 55, S, 10, Muted);
  Rule(24, H - 17, W - 24, H - 17, Grid);
end;

constructor TPredictionDetail.Create(AOwner: TComponent);
var Bar, Footer: TPanel; Button: TButton; Signature: TLabel;
begin
  inherited CreateNew(AOwner, 0);
  PixelsPerInch := 96; Font.PixelsPerInch := 96;
  Caption := 'NeuralMt4Chart | Detail predikce';
  Font.Name := 'Tahoma'; Font.Size := 9; Color := Back;
  DoubleBuffered := True; Position := poScreenCenter;
  ClientWidth := Min(1280, Screen.WorkAreaWidth - 80);
  ClientHeight := Min(850, Screen.WorkAreaHeight - 80);
  Constraints.MinWidth := 900; Constraints.MinHeight := 665;
  BorderStyle := bsSizeable; ShowInTaskBar := stAlways;
  FormStyle := fsStayOnTop; OnClose := @HideDetail;
  if AOwner is TForm then Icon.Assign(TForm(AOwner).Icon);
  Bar := TPanel.Create(Self); Bar.Parent := Self; Bar.Align := alTop;
  Bar.Height := 34; Bar.BevelOuter := bvNone; Bar.ParentColor := False; Bar.Color := clBtnFace;
  FPin := TCheckBox.Create(Self); FPin.Parent := Bar;
  FPin.SetBounds(14, 6, 136, 23); FPin.Caption := 'Vždy navrchu';
  FPin.Checked := True; FPin.OnChange := @PinChanged;
  FWindow := TCheckBox.Create(Self); FWindow.Parent := Bar;
  FWindow.SetBounds(162, 6, 145, 23); FWindow.Caption := 'Posuvné okno';
  FWindow.Checked := True; FWindow.OnChange := @WindowChanged;
  Button := TButton.Create(Self); Button.Parent := Bar; Button.SetBounds(324, 3, 118, 27);
  Button.Caption := 'Laboratoř'; Button.OnClick := @ReturnToWorkbench;
  Footer := TPanel.Create(Self); Footer.Parent := Self; Footer.Align := alBottom;
  Footer.Height := 24; Footer.BevelOuter := bvNone; Footer.Color := Back;
  Signature := TLabel.Create(Self); Signature.Parent := Footer;
  Signature.Align := alRight; Signature.Layout := tlCenter;
  Signature.Caption := 'NeuralMt4Chart - remind.cz    ';
  Signature.Font.Size := 8; Signature.Font.Color := Muted;
  FStatus := TLabel.Create(Self); FStatus.Parent := Footer;
  FStatus.Left := 24; FStatus.Top := 4; FStatus.Font.Size := 8; FStatus.Font.Color := Muted;
  FView := TPredictionView.Create(Self); FView.Parent := Self; FView.Align := alClient;
  if AOwner is TForm then ScaleDesktopForm(Self,TForm(AOwner).PixelsPerInch)
  else ScaleDesktopForm(Self,Screen.PixelsPerInch);
end;

procedure TPredictionDetail.SetFrame(const Value: TPredictionFrame);
begin
  FView.SetFrame(Value);
  FStatus.Caption := Value.Status;
  if Value.HasForecast then FStatus.Caption := FStatus.Caption + '  |  predikce ' +
    PriceText(Value.Forecast) + '  |  ' + SignedText(Value.ReturnBP) + ' bp';
  if Value.HasForecast and (Value.InputMode = imFourierQuality) then
    FStatus.Caption := FStatus.Caption+Format('  |  FT %d svíček / NN kvalita %.1f / práh %.1f',[Value.FourierHistory,100*Value.Quality,100*Value.QualityThreshold]);
end;

procedure TPredictionDetail.RefreshClock;
begin if Visible then FView.Invalidate; end;

procedure TPredictionDetail.PinChanged(Sender: TObject);
begin
  if FPin.Checked then FormStyle := fsStayOnTop else FormStyle := fsNormal;
end;

procedure TPredictionDetail.WindowChanged(Sender: TObject);
begin FView.ShowWindow := FWindow.Checked; FView.Invalidate; end;

procedure TPredictionDetail.ReturnToWorkbench(Sender: TObject);
begin
  if Owner is TForm then begin
    if TForm(Owner).WindowState = wsMinimized then TForm(Owner).WindowState := wsNormal;
    TForm(Owner).Show; TForm(Owner).BringToFront;
  end;
end;

procedure TPredictionDetail.HideDetail(Sender: TObject; var CloseAction: TCloseAction);
begin CloseAction := caHide; end;

end.
