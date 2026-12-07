unit rf_charts;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, Types, Graphics, Controls, rf_types, rf_data, rf_ui;

type
  TChartMode = (cmLines, cmCandles, cmWeights, cmLearning);
  TLabChart = class(TCustomControl)
  private
    procedure PaintLearning;
  public
    TitleText, Subtitle, LegendA, LegendB: string;
    A, B: TVector;
    Market: TMarketData;
    Mode: TChartMode;
    constructor Create(AOwner: TComponent); override;
    procedure Paint; override;
  end;
  TForecastChart = class(TCustomControl)
  public
    Market: TMarketData;
    CursorIndex, WindowLength, Horizon, ContextLength: Integer;
    ShowWindow, HasForecast: Boolean;
    ForecastPrice, TargetPrice: Double;
    HasTarget: Boolean;
    HasRiskLevels: Boolean;
    TakeProfitPrice, StopLossPrice: Double;
    InputMode: TInputMode;
    Historical, Inputs: TVector;
    Average, FutureCurve: TVector;
    CaptionText, DetailText: string;
    constructor Create(AOwner: TComponent); override;
    procedure Paint; override;
  end;

implementation

const
  Bg = $211A14;
  GridColor = $3B3126;
  TextColor = $B5C4CB;
  Green = $91D6A0;
  Amber = $67B6E9;

constructor TLabChart.Create(AOwner: TComponent);
begin
  inherited Create(AOwner); DoubleBuffered := True;
  Mode := cmLines; Color := Bg;
end;

constructor TForecastChart.Create(AOwner: TComponent);
begin
  inherited Create(AOwner); DoubleBuffered := True;
  WindowLength := 24; Horizon := 1; ShowWindow := True;
end;

function PriceLabel(Value: Double): string;
begin
  if Abs(Value) >= 100 then Result := FormatFloat('0.00', Value)
  else Result := FormatFloat('0.00000', Value);
end;

procedure TForecastChart.Paint;
var R: TRect; A, B, MaxIndex, I, X, Y, X2, Y2, K, J, HeatHeight, Level: Integer;
  Lo, Hi, Span, V: Double; Candle: TBar; C: TColor; FirstPoint: Boolean;
  PaintBars: TBars; Count, PaintCursor, Features: Integer; WLow, WHigh: Double;
  function PX(Index: Integer): Integer;
  begin Result := R.Left + Round((Index - A) * (R.Right - R.Left) / Max(1, MaxIndex - A)); end;
  function PY(Value: Double): Integer;
  begin Result := R.Bottom - Round((Value - Lo) * (R.Bottom - R.Top) / Span); end;
begin
  Canvas.Brush.Color := Bg; Canvas.FillRect(ClientRect);
  Canvas.Font.Name := 'Tahoma'; Canvas.Font.Height := -UI(Self,15); Canvas.Font.Style := [fsBold]; Canvas.Font.Color := TextColor;
  Canvas.TextOut(UI(Self,16), UI(Self,12), CaptionText);
  Canvas.Font.Height := -UI(Self,12); Canvas.Font.Style := []; Canvas.Font.Color := $A3A296;
  Canvas.TextOut(UI(Self,16), UI(Self,36), DetailText);
  if not Assigned(Market) then Exit;
  { Drz referenci po cely Paint: zivy mustek smi mezitim vymenit historii. }
  PaintBars := Market.Bars; Count := Length(PaintBars);
  if Count = 0 then Exit;
  Features := InputFeatures(InputMode); HeatHeight := 0;
  if ShowWindow and (Length(Inputs) = WindowLength * Features) then HeatHeight := UI(Self,46 + Features * 12);
  { Matice neni tak dulezita, aby kvuli ni zmizela cela burza. }
  if Height - HeatHeight < UI(Self,280) then HeatHeight := 0;
  R := Rect(UI(Self,90), UI(Self,72), Width - UI(Self,36), Height - UI(Self,70) - HeatHeight);
  if (R.Right <= R.Left) or (R.Bottom <= R.Top) then Exit;
  PaintCursor := Max(0, Min(Count - 1, CursorIndex));
  A := Max(0, PaintCursor - 139);
  if ShowWindow then A := Max(0, PaintCursor - Max(139, WindowLength + 8));
  B := Min(Count - 1, PaintCursor + Horizon + 8);
  MaxIndex := Max(PaintCursor + Horizon + 12, B);
  Lo := 1e100; Hi := -1e100;
  for I := A to B do begin
    if (I < 0) or (I >= Count) then raise Exception.CreateFmt('Forecast bounds: I=%d A=%d B=%d count=%d', [I,A,B,Count]);
    Lo := Min(Lo, PaintBars[I].Low); Hi := Max(Hi, PaintBars[I].High);
    if (I < Length(Historical)) and (Historical[I] > 0) then begin
      Lo := Min(Lo, Historical[I]); Hi := Max(Hi, Historical[I]);
    end;
  end;
  if HasTarget then begin Lo := Min(Lo, TargetPrice); Hi := Max(Hi, TargetPrice); end;
  if HasForecast then begin Lo := Min(Lo, ForecastPrice); Hi := Max(Hi, ForecastPrice); end;
  if HasRiskLevels then begin
    Lo := Min(Lo,Min(TakeProfitPrice,StopLossPrice));
    Hi := Max(Hi,Max(TakeProfitPrice,StopLossPrice));
  end;
  for I := A to Min(PaintCursor, High(Average)) do if Average[I] > 0 then begin Lo := Min(Lo, Average[I]); Hi := Max(Hi, Average[I]); end;
  for I := 0 to High(FutureCurve) do begin Lo := Min(Lo, FutureCurve[I]); Hi := Max(Hi, FutureCurve[I]); end;
  Span := Max(1e-8, Hi - Lo); Lo := Lo - Span * 0.12; Hi := Hi + Span * 0.12; Span := Hi - Lo;
  if ShowWindow then begin
    X := PX(Max(A, PaintCursor - WindowLength + 1)); X2 := PX(PaintCursor);
    Canvas.Brush.Color := $443626; Canvas.FillRect(Rect(X - 2, R.Top, X2 + 3, R.Bottom));
    WLow := 1e100; WHigh := -1e100;
    for I := Max(0, PaintCursor - WindowLength + 1) to PaintCursor do begin
      WLow := Min(WLow, PaintBars[I].Low); WHigh := Max(WHigh, PaintBars[I].High);
    end;
    Canvas.Brush.Style := bsClear; Canvas.Pen.Color := Green; Canvas.Pen.Width := 2;
    Canvas.Rectangle(X - 2, PY(WHigh) - 3, X2 + 3, PY(WLow) + 3);
    Canvas.Brush.Style := bsSolid; Canvas.Pen.Width := 1;
    Canvas.Font.Color := Green; Canvas.TextOut(X + UI(Self,4), R.Top + UI(Self,5), 'VSTUPNÍ OKNO / ' + IntToStr(WindowLength));
    if ContextLength > 0 then begin
      Canvas.Font.Color := Amber;
      Canvas.TextOut(R.Left+UI(Self,4),R.Top+UI(Self,23),'FT KONTEXT / '+IntToStr(ContextLength)+' svíček');
    end;
  end;
  Canvas.Brush.Color := Bg; Canvas.Font.Name := 'Consolas'; Canvas.Font.Height := -UI(Self,12);
  for I := 0 to 5 do begin
    Y := R.Top + (R.Bottom - R.Top) * I div 5;
    Canvas.Pen.Color := GridColor; Canvas.Line(R.Left, Y, R.Right, Y);
    Canvas.Font.Color := TextColor; Canvas.TextOut(UI(Self,7), Y - UI(Self,6), PriceLabel(Hi - Span * I / 5));
  end;
  K := Max(1, (R.Right - R.Left) div Max(1, MaxIndex - A) div 3);
  for I := A to B do begin
    Candle := PaintBars[I]; if Candle.Close >= Candle.Open then C := Green else C := $7776D5;
    if I > PaintCursor then C := $777777;
    X := PX(I); Canvas.Pen.Color := C; Canvas.Brush.Color := C;
    Canvas.Line(X, PY(Candle.High), X, PY(Candle.Low));
    Y := PY(Max(Candle.Open, Candle.Close)); Y2 := Max(Y + 1, PY(Min(Candle.Open, Candle.Close)));
    Canvas.Rectangle(X - K, Y, X + K + 1, Y2 + 1);
  end;
  FirstPoint := True; Canvas.Pen.Width := 2; Canvas.Pen.Color := $E9C06D;
  for I := A to Min(B, High(Historical)) do
    if (Historical[I] > 0) and (I <= PaintCursor) then begin
      if FirstPoint then Canvas.MoveTo(PX(I), PY(Historical[I])) else Canvas.LineTo(PX(I), PY(Historical[I]));
      FirstPoint := False;
    end;
  Canvas.Pen.Width := 1; Canvas.Pen.Style := psDash; Canvas.Pen.Color := Amber;
  Canvas.Pen.Style := psSolid; Canvas.Pen.Color := Green; Canvas.Pen.Width := 2;
  for I := A + 1 to Min(PaintCursor, High(Average)) do
    if (Average[I - 1] > 0) and (Average[I] > 0) then
      Canvas.Line(PX(I - 1), PY(Average[I - 1]), PX(I), PY(Average[I]));
  Canvas.Pen.Width := 1; Canvas.Pen.Style := psDash; Canvas.Pen.Color := Amber;
  X := PX(PaintCursor); Canvas.Line(X, R.Top, X, R.Bottom); Canvas.Pen.Style := psSolid;
  if HasForecast then begin
    X2 := PX(PaintCursor + Horizon); Y2 := PY(ForecastPrice);
    Canvas.Pen.Width := 3; Canvas.Pen.Color := Amber;
    if Length(FutureCurve) > 1 then begin
      Canvas.MoveTo(X, PY(FutureCurve[0]));
      for I := 1 to High(FutureCurve) do
        Canvas.LineTo(X + Round((X2 - X) * I / High(FutureCurve)), PY(FutureCurve[I]));
    end else Canvas.Line(X, PY(PaintBars[PaintCursor].Close), X2, Y2);
    Canvas.Brush.Color := Amber; Canvas.Ellipse(X2 - 5, Y2 - 5, X2 + 5, Y2 + 5);
    Canvas.Pen.Width := 1; Canvas.Brush.Color := Bg; Canvas.Font.Color := Amber;
    Canvas.TextOut(Min(X2 + UI(Self,9), Width - UI(Self,170)), Max(R.Top + UI(Self,22), Y2 - UI(Self,20)), PriceLabel(ForecastPrice));
  end;
  if HasTarget then begin
    X := PX(PaintCursor + Horizon); Y := PY(TargetPrice);
    Canvas.Pen.Color := clWhite; Canvas.Pen.Width := 2;
    Canvas.Line(X-6,Y-6,X+6,Y+6); Canvas.Line(X-6,Y+6,X+6,Y-6); Canvas.Pen.Width := 1;
    Canvas.Brush.Color := Bg; Canvas.Font.Color := clWhite;
    Canvas.TextOut(Min(X+UI(Self,10), Width-UI(Self,200)), Min(R.Bottom-UI(Self,16),Y+UI(Self,8)), 'CÍL / '+PriceLabel(TargetPrice));
  end;
  if HasRiskLevels then begin
    Canvas.Pen.Width := 1; Canvas.Pen.Style := psDash;
    X := PX(PaintCursor); X2 := R.Right;
    Canvas.Pen.Color := Green; Canvas.Font.Color := Green; Y := PY(TakeProfitPrice);
    Canvas.Line(X,Y,X2,Y); Canvas.TextOut(R.Left+UI(Self,6),Y-UI(Self,15),'TP / '+PriceLabel(TakeProfitPrice));
    Canvas.Pen.Color := $7776D5; Canvas.Font.Color := $7776D5; Y := PY(StopLossPrice);
    Canvas.Line(X,Y,X2,Y); Canvas.TextOut(R.Left+UI(Self,6),Y-UI(Self,15),'SL / '+PriceLabel(StopLossPrice));
    Canvas.Pen.Style := psSolid;
  end;
  Canvas.Brush.Color := Bg; Canvas.Font.Color := TextColor;
  Canvas.TextOut(R.Left, R.Bottom + UI(Self,8), FormatDateTime('dd.mm.yy hh:nn', PaintBars[A].Time));
  Canvas.TextOut(Max(R.Left, PX(PaintCursor) - UI(Self,70)), R.Bottom + UI(Self,8), FormatDateTime('dd.mm.yy hh:nn', PaintBars[PaintCursor].Time));
  if HeatHeight > 0 then begin
    Canvas.Font.Height := -UI(Self,11); Canvas.Font.Color := TextColor;
    Canvas.TextOut(R.Left, R.Bottom + UI(Self,29), 'VSTUP SÍTĚ / čas → / normalizované příznaky / zelená + / červená −');
    for J := 0 to Features - 1 do begin
      Y := R.Bottom + UI(Self,48 + J * 12); Canvas.Brush.Color := Bg; Canvas.Font.Color := TextColor;
      Canvas.TextOut(UI(Self,16), Y - 1, FeatureName(InputMode, J));
      for I := 0 to WindowLength - 1 do begin
        V := Inputs[I * Features + J];
        if InputMode <> imReturns then begin if (J < 4) or (J = 8) or (J = 9) then V := 2 * V - 1; end else V := V / 3;
        Level := Round(Clamp(Abs(V), 0, 1) * 170);
        if V >= 0 then C := RGBToColor(25, 45 + Level, 45 + Level div 2)
        else C := RGBToColor(60 + Level, 35, 40);
        X := R.Left + I * (R.Right - R.Left) div WindowLength;
        X2 := R.Left + (I + 1) * (R.Right - R.Left) div WindowLength;
        Canvas.Brush.Color := C; Canvas.FillRect(Rect(X, Y, Max(X+1, X2), Y + UI(Self,10)));
      end;
    end;
  end;
  Canvas.Brush.Color := Bg; Canvas.Font.Name := 'Tahoma'; Canvas.Font.Height := -UI(Self,12);
  if HasTarget then begin
    Canvas.Font.Color := clWhite; Canvas.TextOut(UI(Self,16), Height - UI(Self,29), 'Bílý kříž: skutečná cílová cena');
  end else begin
    Canvas.Font.Color := $E9C06D; Canvas.TextOut(UI(Self,16), Height - UI(Self,29), 'Modrá: historické přepočty modelu');
  end;
  Canvas.Font.Color := Amber; Canvas.TextOut(UI(Self,276), Height - UI(Self,29), 'Žlutá: predikce z vybraného okamžiku');
  Canvas.Font.Color := $999999; Canvas.TextOut(UI(Self,590), Height - UI(Self,29), 'Šedá: následná skutečnost v historii');
end;

procedure TLabChart.PaintLearning;
var Middle, Count: Integer;
  procedure Band(const Values: TVector; const Caption: string; Ink: TColor; Top, Bottom: Integer);
  var R: TRect; I, X, Y, Step, Last: Integer; HighValue, V: Double; Connected: Boolean;
    function PX(Index: Integer): Integer;
    begin Result := R.Left + Round(Index * (R.Right - R.Left) / Max(1, Count - 1)); end;
    function PY(Value: Double): Integer;
    begin Result := R.Bottom - Round(Value / HighValue * (R.Bottom - R.Top)); end;
  begin
    R := Rect(UI(Self,70), Top + UI(Self,19), Width - UI(Self,14), Bottom - UI(Self,17));
    Canvas.Font.Name := 'Tahoma'; Canvas.Font.Height := -UI(Self,11);
    Canvas.Font.Color := Ink; Canvas.TextOut(R.Left, Top, Caption);
    if (R.Bottom - R.Top < UI(Self,16)) or (R.Right <= R.Left) then Exit;
    HighValue := 0;
    for I := 0 to High(Values) do if Finite(Values[I]) then HighValue := Max(HighValue, Values[I]);
    if HighValue > 0 then HighValue := HighValue * 1.08 else HighValue := 1;
    Canvas.Font.Name := 'Consolas'; Canvas.Font.Height := -UI(Self,10);
    for I := 0 to 2 do begin
      Y := R.Top + (R.Bottom - R.Top) * I div 2;
      Canvas.Pen.Color := GridColor; Canvas.Line(R.Left, Y, R.Right, Y);
      Canvas.Font.Color := TextColor;
      Canvas.TextOut(UI(Self,5), Y - UI(Self,5), FormatFloat('0.####', HighValue * (2 - I) / 2));
    end;
    for I := 0 to 4 do begin
      X := R.Left + (R.Right - R.Left) * I div 4;
      Canvas.Pen.Color := GridColor; Canvas.Line(X, R.Top, X, R.Bottom);
    end;
    if Length(Values) = 0 then begin
      Canvas.TextOut(R.Left + UI(Self,8), R.Top + UI(Self,5), 'Čekám na vyhodnocení…'); Exit;
    end;
    Step := Max(1, Length(Values) div Max(1, R.Right - R.Left));
    Canvas.Pen.Color := Ink; Canvas.Pen.Width := 1; Connected := False; I := 0; Last := High(Values);
    repeat
      V := Values[I];
      if Finite(V) then begin
        X := PX(I); Y := PY(V);
        if Connected then Canvas.LineTo(X, Y) else Canvas.MoveTo(X, Y);
        Connected := True;
        if Last = 0 then Canvas.Line(X - 2, Y, X + 3, Y);
      end else Connected := False;
      if I = Last then Break;
      I := Min(Last, I + Step);
    until False;
    Canvas.Font.Color := TextColor;
    Canvas.TextOut(R.Left, R.Bottom + UI(Self,4), '1');
    Canvas.TextOut(Max(R.Left, R.Right - UI(Self,114)), R.Bottom + UI(Self,4), 'vyhodnocení ' + IntToStr(Count));
  end;
begin
  Count := Max(Length(A), Length(B)); Middle := (Height + UI(Self,48)) div 2;
  { Lokalni cena a log-vynos nemaji spolecnou stupnici, i kdyz se oba jmenuji chyba. }
  Band(A, LegendA, Green, UI(Self,48), Middle - UI(Self,6));
  Band(B, LegendB, Amber, Middle + UI(Self,4), Height - UI(Self,4));
end;

procedure TLabChart.Paint;
var R: TRect; I, J, N, X, Y, X2, Y2, Start, Finish, Cols, Cell, K: Integer;
  MinV, MaxV, Span, V, OpenV, CloseV: Double; C: TColor;
  function PX(Index, Count: Integer): Integer;
  begin Result := R.Left + Round(Index * (R.Right - R.Left) / Max(1, Count - 1)); end;
  function PY(Value: Double): Integer;
  begin Result := R.Bottom - Round((Value - MinV) / Span * (R.Bottom - R.Top)); end;
  procedure LineSeries(const Values: TVector; ColorValue: TColor);
  var T, Step: Integer;
  begin
    if Length(Values) = 0 then Exit;
    Canvas.Pen.Color := ColorValue; Canvas.Pen.Width := 1;
    Step := Max(1, Length(Values) div Max(1, R.Right - R.Left));
    T := 0; Canvas.MoveTo(PX(0, Length(Values)), PY(Values[0]));
    while T < Length(Values) do begin
      Canvas.LineTo(PX(T, Length(Values)), PY(Values[T])); Inc(T, Step);
    end;
  end;
begin
  Canvas.Brush.Color := Bg; Canvas.FillRect(ClientRect);
  Canvas.Font.Name := 'Tahoma'; Canvas.Font.Height := -UI(Self,12);
  Canvas.Font.Style := [fsBold]; Canvas.Font.Color := TextColor;
  Canvas.TextOut(UI(Self,12), UI(Self,10), TitleText);
  Canvas.Font.Style := []; Canvas.Font.Height := -UI(Self,11); Canvas.Font.Color := $8E8B80;
  Canvas.TextOut(UI(Self,12), UI(Self,29), Subtitle);
  if Mode = cmLearning then begin PaintLearning; Exit; end;
  R := Rect(UI(Self,62), UI(Self,54), Width - UI(Self,14), Height - UI(Self,29));
  if (R.Right <= R.Left) or (R.Bottom <= R.Top) then Exit;
  if Mode = cmWeights then begin
    if Length(A) = 0 then Exit;
    Cols := 32; Cell := Max(2, Min((Width - UI(Self,28)) div Cols, (Height - UI(Self,60)) div 16));
    for I := 0 to Min(511, High(A)) do begin
      V := Clamp(Abs(A[I]) * 2, 0, 1);
      if A[I] >= 0 then C := RGBToColor(35, 55 + Round(V * 150), 74)
      else C := RGBToColor(60 + Round(V * 175), 65, 50);
      X := UI(Self,14) + (I mod Cols) * Cell; Y := UI(Self,52) + (I div Cols) * Cell;
      Canvas.Brush.Color := C; Canvas.FillRect(Rect(X, Y, X + Cell - 1, Y + Cell - 1));
    end;
    Exit;
  end;
  MinV := 1e100; MaxV := -1e100; N := Length(A); Start := 0; Finish := -1;
  if (Mode = cmCandles) and Assigned(Market) then begin
    Finish := High(Market.Bars); Start := Max(0, Finish - 119); N := Finish - Start + 1;
    for I := Start to Finish do begin
      MinV := Min(MinV, Market.Bars[I].Low); MaxV := Max(MaxV, Market.Bars[I].High);
    end;
  end else begin
    for I := 0 to High(A) do if Finite(A[I]) then begin MinV := Min(MinV, A[I]); MaxV := Max(MaxV, A[I]); end;
    for I := 0 to High(B) do if Finite(B[I]) then begin MinV := Min(MinV, B[I]); MaxV := Max(MaxV, B[I]); end;
  end;
  if (N = 0) or (MaxV < MinV) then begin
    Canvas.Font.Color := $8E8B80; Canvas.TextOut(R.Left, R.Top + UI(Self,35), 'Čekám na data experimentu…'); Exit;
  end;
  Span := Max(1e-8, MaxV - MinV); MinV := MinV - Span * 0.08; MaxV := MaxV + Span * 0.08;
  Span := MaxV - MinV;
  Canvas.Font.Name := 'Consolas'; Canvas.Font.Height := -UI(Self,11);
  for I := 0 to 4 do begin
    Y := R.Top + (R.Bottom - R.Top) * I div 4;
    Canvas.Pen.Color := GridColor; Canvas.Line(R.Left, Y, R.Right, Y);
    Canvas.Font.Color := $8E8B80;
    Canvas.TextOut(UI(Self,5), Y - UI(Self,6), FormatFloat('0.####', MaxV - Span * I / 4));
  end;
  for I := 0 to 6 do begin
    X := R.Left + (R.Right - R.Left) * I div 6;
    Canvas.Pen.Color := GridColor; Canvas.Line(X, R.Top, X, R.Bottom);
  end;
  if Mode = cmCandles then begin
    K := Max(1, (R.Right - R.Left) div Max(1, N) div 3);
    for I := Start to Finish do begin
      OpenV := Market.Bars[I].Open; CloseV := Market.Bars[I].Close;
      if CloseV >= OpenV then C := Green else C := $7776D5;
      X := PX(I - Start, N); Canvas.Pen.Color := C; Canvas.Brush.Color := C;
      Canvas.Line(X, PY(Market.Bars[I].High), X, PY(Market.Bars[I].Low));
      Y := PY(Max(OpenV, CloseV)); Y2 := Max(Y + 1, PY(Min(OpenV, CloseV)));
      Canvas.Rectangle(X - K, Y, X + K + 1, Y2 + 1);
    end;
    Canvas.Brush.Color := Bg; Canvas.Font.Color := TextColor;
    Canvas.TextOut(R.Left, Height - UI(Self,20), FormatDateTime('dd.mm.yy hh:nn', Market.Bars[Start].Time));
    Canvas.TextOut(Max(R.Left, Width - UI(Self,140)), Height - UI(Self,20), FormatDateTime('dd.mm.yy hh:nn', Market.Bars[Finish].Time));
  end else begin
    LineSeries(A, Green); LineSeries(B, Amber);
    Canvas.Brush.Color := Bg; Canvas.Font.Color := Green;
    Canvas.TextOut(R.Left, Height - UI(Self,20), LegendA);
    X2 := R.Left + Canvas.TextWidth(LegendA) + UI(Self,22);
    Canvas.Font.Color := Amber; Canvas.TextOut(X2, Height - UI(Self,20), LegendB);
  end;
end;

end.
