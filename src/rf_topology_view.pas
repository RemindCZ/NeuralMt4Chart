unit rf_topology_view;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, Types, Controls, Graphics, rf_types, rf_topology, rf_ui;

type
  TTopologyView = class(TGraphicControl)
  private
    FGraph: TTopologyGraph;
    FZoom: Integer;
    FSelected: Integer;
    FAllLinks, FOverview: Boolean;
    FTitle: string;
    procedure SetZoom(Value: Integer);
    procedure SetAllLinks(Value: Boolean);
    procedure SetOverview(Value: Boolean);
    function Scale: Double;
    procedure SizeGraph;
  protected
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
  public
    OnSelection: TNotifyEvent;
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetGenome(const G: TGenome; const Title: string);
    procedure Clear;
    function SelectionText: string;
    property Graph: TTopologyGraph read FGraph;
    property Zoom: Integer read FZoom write SetZoom;
    property AllLinks: Boolean read FAllLinks write SetAllLinks;
    property Overview: Boolean read FOverview write SetOverview;
    property OnDblClick;
  end;

implementation

const Bg = $211A14; Ink = $D4D8D5; ForwardColor = $69533C;
  StateColor = $67B6E9; CellColor = $D49DCE; NodeColor = $91D6A0;

constructor TTopologyView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner); FZoom := 100; FSelected := -1; FAllLinks := True;
  ShowHint := True; Width := 500; Height := 360;
end;

destructor TTopologyView.Destroy;
begin FGraph.Free; inherited Destroy; end;

procedure TTopologyView.Clear;
begin FreeAndNil(FGraph); FSelected := -1; Invalidate; end;

procedure TTopologyView.SetGenome(const G: TGenome; const Title: string);
var NewGraph: TTopologyGraph; I: Integer;
begin
  NewGraph := TTopologyGraph.Create(G);
  FGraph.Free; FGraph := NewGraph; FTitle := Title;
  FSelected := FGraph.InputCount;
  for I := 0 to High(FGraph.Nodes) do if FGraph.Nodes[I].Role=nrUnit then begin FSelected := I; Break; end;
  { Velka sit neni duvod osm neuronu vydavat za vsechny ostatni. }
  FAllLinks := FGraph.LinkCount <= 12000; SizeGraph; Invalidate;
end;

procedure TTopologyView.SizeGraph;
begin
  if Assigned(FGraph) and not FOverview then
    SetBounds(Left, Top, Max(300, Round(FGraph.Width * Scale)),
      Max(240, Round(FGraph.Height * Scale)));
end;

procedure TTopologyView.SetZoom(Value: Integer);
begin FZoom := Max(25, Min(200, Value)); SizeGraph; Invalidate; end;

procedure TTopologyView.SetAllLinks(Value: Boolean);
begin FAllLinks := Value; Invalidate; if Assigned(OnSelection) then OnSelection(Self); end;

procedure TTopologyView.SetOverview(Value: Boolean);
begin FOverview := Value; SizeGraph; Invalidate; end;

function TTopologyView.Scale: Double;
begin
  Result := FZoom / 100 * UI(Self,100) / 100;
  if FOverview and Assigned(FGraph) then
    Result := Max(0.001, Min((Width - UI(Self,16)) / FGraph.Width, (Height - UI(Self,78)) / (FGraph.Height - 84)));
end;

function TTopologyView.SelectionText: string;
begin
  Result := '';
  if not Assigned(FGraph) then Exit;
  if FAllLinks then Result := 'Všechny spoje. ' else Result := 'Filtr: pouze spoje vybraného uzlu. ';
  Result := Result + FGraph.NodeDescription(FSelected);
end;

procedure TTopologyView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var I: Integer; S: Double;
begin
  inherited MouseDown(Button, Shift, X, Y);
  if not Assigned(FGraph) or FOverview then Exit;
  S := Scale;
  for I := 0 to High(FGraph.Nodes) do
    if (Abs(X - Round(FGraph.Nodes[I].X*S)) <= Max(7, Round(14*S))) and
      (Abs(Y - Round(FGraph.Nodes[I].Y*S)) <= Max(7, Round(14*S))) then begin
      FSelected := I; Invalidate; if Assigned(OnSelection) then OnSelection(Self); Break;
    end;
end;

procedure TTopologyView.MouseMove(Shift: TShiftState; X, Y: Integer);
var I: Integer; S: Double; HintText: string;
begin
  inherited MouseMove(Shift, X, Y);
  if not Assigned(FGraph) then Exit;
  HintText := 'Dvojklik: úplná topologie. Každý uzel odpovídá skutečné jednotce modelu.';
  if not FOverview then begin
    HintText := 'Klikni na uzel pro popis jeho typu a spojů.'; S := Scale;
    for I := 0 to High(FGraph.Nodes) do
      if (Abs(X-Round(FGraph.Nodes[I].X*S)) < Max(7, Round(14*S))) and
        (Abs(Y-Round(FGraph.Nodes[I].Y*S)) < Max(7, Round(14*S))) then begin
        HintText := FGraph.NodeDescription(I); Break;
      end;
  end;
  if Hint <> HintText then Hint := HintText;
end;

procedure TTopologyView.Paint;
var S: Double; I, J, K, A, B, X1, X2, Y1, Y2, Radius, OffsetY: Integer;
  Link: TTopologyLinkGroup; N: TTopologyNode; C: TColor; Clip: TRect; T: string;
  function PX(X: Integer): Integer;
  begin Result := Round(X*S); if FOverview then Inc(Result, UI(Self,8)); end;
  function PY(Y: Integer): Integer;
  begin Result := Round(Y*S) + OffsetY; end;
  procedure DrawLink(FromNode, ToNode: Integer);
  var SelectedEdge: Boolean;
  begin
    SelectedEdge := (FromNode = FSelected) or (ToNode = FSelected);
    if not FAllLinks and not SelectedEdge then Exit;
    X1 := PX(FGraph.Nodes[FromNode].X); Y1 := PY(FGraph.Nodes[FromNode].Y);
    X2 := PX(FGraph.Nodes[ToNode].X); Y2 := PY(FGraph.Nodes[ToNode].Y);
    if (Max(X1,X2) < Clip.Left) or (Min(X1,X2) > Clip.Right) or
      (Max(Y1,Y2) < Clip.Top) or (Min(Y1,Y2) > Clip.Bottom) then Exit;
    case Link.Role of
      lrForward: C := ForwardColor; lrRecurrent: C := $477892;
      lrCell: C := CellColor; lrBias: C := $515551;
    end;
    if SelectedEdge and not FOverview then case Link.Role of
      lrForward: C := $DEC782; lrRecurrent: C := StateColor;
      lrBias: C := Ink;
    end;
    Canvas.Pen.Color := C; Canvas.Line(X1,Y1,X2,Y2);
    if SelectedEdge and not FOverview and (S >= 0.7) then begin
      if X1 < X2 then J := -1 else J := 1;
      Canvas.Line(X2 + J*Radius,Y2,X2+J*(Radius+5),Y2-3);
      Canvas.Line(X2 + J*Radius,Y2,X2+J*(Radius+5),Y2+3);
    end;
  end;
begin
  Canvas.Pen.Style := psSolid; Canvas.Pen.Mode := pmCopy; Canvas.Pen.Width := 1;
  Canvas.Brush.Style := bsSolid; Canvas.Brush.Color := Bg; Canvas.FillRect(ClientRect);
  Canvas.Font.Name := 'Tahoma'; Canvas.Font.Height := -UI(Self,12); Canvas.Font.Style := []; Canvas.Font.Color := Ink;
  if not Assigned(FGraph) then begin
    Canvas.TextOut(UI(Self,16), UI(Self,16), 'TOPOLOGIE ŠAMPIONA');
    Canvas.TextOut(UI(Self,16), UI(Self,42), 'Síť čeká na první validační výsledek.'); Exit;
  end;
  S := Scale; OffsetY := 0;
  if FOverview then OffsetY := UI(Self,52) - Round(84*S);
  Radius := Max(1, Round(12*S)); Clip := Canvas.ClipRect;
  for I := 0 to High(FGraph.Groups) do begin
    Link := FGraph.Groups[I];
    { Pri filtru vybirame jen prislusny radek/sloupec; miliony vah nemusi brzdit mys. }
    if not FAllLinks and ((FSelected < Link.Source) or (FSelected >= Link.Source + Link.SourceCount)) and
      ((FSelected < Link.Target) or (FSelected >= Link.Target + Link.TargetCount)) then Continue;
    for A := Link.Source to Link.Source + Link.SourceCount - 1 do begin
      if Link.Diagonal then DrawLink(A, Link.Target + A - Link.Source)
      else if not FAllLinks and (FSelected <> A) then begin
        if (FSelected >= Link.Target) and (FSelected < Link.Target + Link.TargetCount) then DrawLink(A, FSelected);
      end else for B := Link.Target to Link.Target + Link.TargetCount - 1 do DrawLink(A,B);
    end;
  end;
  Canvas.Font.Height := -Max(8, Round(11*S)); Canvas.Brush.Color := Bg;
  for I := 0 to High(FGraph.Nodes) do begin
    N := FGraph.Nodes[I]; X1 := PX(N.X); Y1 := PY(N.Y);
    if (X1 + Radius < Clip.Left) or (X1-Radius > Clip.Right) or
      (Y1 + Radius < Clip.Top) or (Y1-Radius > Clip.Bottom) then Continue;
    C := NodeColor;
    case N.Role of
      nrInput, nrOutput: C := $DEC782;
      nrPreviousH: C := StateColor; nrPreviousC: C := CellColor; nrBias: C := $888888;
    end;
    Canvas.Pen.Color := C; Canvas.Brush.Color := Bg; Canvas.Pen.Width := 1;
    if (I=FSelected) and not FOverview then begin Canvas.Pen.Width := 2; Canvas.Brush.Color := $56412A; end;
    if N.Role in [nrPreviousH,nrPreviousC,nrBias] then
      Canvas.Rectangle(X1-Radius,Y1-Radius,X1+Radius+1,Y1+Radius+1)
    else Canvas.Ellipse(X1-Radius,Y1-Radius,X1+Radius+1,Y1+Radius+1);
    Canvas.Pen.Width := 1; Canvas.Font.Color := C;
    Canvas.Brush.Style := bsClear;
    if not FOverview and (S>=0.6) then
      Canvas.TextOut(X1-Canvas.TextWidth(N.Caption) div 2,Y1-Canvas.TextHeight(N.Caption) div 2,N.Caption);
    Canvas.Brush.Style := bsSolid;
  end;
  Canvas.Brush.Color := Bg; Canvas.Font.Color := Ink; Canvas.Font.Height := -UI(Self,12);
  if FOverview then begin
    Canvas.TextOut(UI(Self,12),UI(Self,10),FTitle); Canvas.Font.Height := -UI(Self,11);
    T := Format('%d vrstev / %d jednotek / %d parametrů', [FGraph.Genome.LayerCount,FGraph.UnitCount,FGraph.ParameterCount]);
    Canvas.TextOut(UI(Self,12),UI(Self,29),T);
    if FAllLinks then T := 'Všechny uzly a spoje / dvojklik: detail'
    else T := 'Všechny uzly / filtr spojů / dvojklik: detail';
    Canvas.TextOut(UI(Self,12),Height-UI(Self,20),T);
  end else begin
    Canvas.TextOut(UI(Self,12),UI(Self,12),FTitle);
    Canvas.Font.Height := -Max(9,Round(11*S));
    Canvas.TextOut(PX(20),PY(62),'VSTUPY'); Canvas.TextOut(PX(FGraph.Width-125),PY(62),'VÝSTUP');
    for K := 0 to FGraph.Genome.LayerCount - 1 do begin
      T := Format('L%d / %s / %d', [K+1,LayerKindName(FGraph.Genome.Layers[K].Kind),FGraph.Genome.Layers[K].Neurons]);
      Canvas.TextOut(PX(FGraph.LayerX[K]-80),PY(42),T);
      T := ActivationName(FGraph.Genome.Layers[K].Activation);
      if FGraph.Genome.Layers[K].Kind = lkGRU then T := 'z,r,n / 3 váhy na spoj';
      if FGraph.Genome.Layers[K].Kind = lkLSTM then T := 'i,f,o,g / 4 váhy na spoj';
      Canvas.TextOut(PX(FGraph.LayerX[K]-80),PY(62),T);
      if FGraph.Genome.Layers[K].Kind <> lkDense then begin
        Canvas.Font.Color := StateColor;
        Canvas.TextOut(PX(FGraph.LayerX[K]-180),PY(128),'h[t-1]');
        Canvas.Font.Color := Ink; Canvas.TextOut(PX(FGraph.LayerX[K]-20),PY(128),'h[t]');
      end;
      if FGraph.Genome.Layers[K].Kind = lkLSTM then begin
        Canvas.Font.Color := CellColor; Canvas.TextOut(PX(FGraph.LayerX[K]+85),PY(128),'c[t-1]'); Canvas.Font.Color := Ink;
      end;
    end;
  end;
end;

end.
