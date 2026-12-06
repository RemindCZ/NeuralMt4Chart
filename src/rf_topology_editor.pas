unit rf_topology_editor;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, Forms, Controls, Graphics, StdCtrls, ExtCtrls,
  Grids, Spin, IniFiles, rf_types, rf_topology_view;

type
  TTopologyEditor = class(TPanel)
  private
    FEditPanel: TPanel;
    FCustom, FMutate, FGPU, FAllLinks: TCheckBox;
    FGrid: TStringGrid;
    FKind, FActivation, FSource, FZoom: TComboBox;
    FNeurons: TSpinEdit;
    FInfo, FSelection, FHelp: TLabel;
    FScroll: TScrollBox;
    FView: TTopologyView;
    FConfig: TRunConfig;
    FChampion: TGenome;
    FHasChampion, FLoading, FLocked: Boolean;
    FWindow: Integer;
    FInputMode: TInputMode;
    procedure UpdateGrid;
    procedure LoadLayer(Row: Integer);
    procedure SelectCell(Sender: TObject; ACol, ARow: Integer; var CanSelect: Boolean);
    procedure LayerChanged(Sender: TObject);
    procedure OptionsChanged(Sender: TObject);
    procedure Operation(Sender: TObject);
    procedure ViewChanged(Sender: TObject);
    procedure SelectionChanged(Sender: TObject);
    procedure CopyChampion(Sender: TObject);
    procedure RefreshView;
  public
    OnChampionCopied: TNotifyEvent;
    constructor Create(AOwner: TComponent); override;
    procedure SetChampion(const G: TGenome; ActualParameters: Integer);
    procedure ClearChampion;
    procedure SetWindow(Value: Integer);
    procedure SetInputMode(Value: TInputMode);
    procedure SetLocked(Value: Boolean);
    procedure WriteConfig(var Cfg: TRunConfig);
    procedure Preferences(F: TIniFile; SaveIt: Boolean);
    procedure ConfigureSmoke(GPU: Boolean);
    function UsesCustom: Boolean;
    property View: TTopologyView read FView;
    property WindowSize: Integer read FWindow;
    property InputMode: TInputMode read FInputMode;
  end;

implementation

constructor TTopologyEditor.Create(AOwner: TComponent);
var TopBar, Bottom, RightSide: TPanel; EditScroll: TScrollBox; L: TLabel; B: TButton; I: Integer;
  function LabelAt(P: TWinControl; const Text: string; X,Y: Integer): TLabel;
  begin Result := TLabel.Create(Self); Result.Parent := P; Result.Caption := Text; Result.SetBounds(X,Y,260,18); end;
  function Check(P: TWinControl; const Text: string; X,Y,W: Integer): TCheckBox;
  begin Result := TCheckBox.Create(Self); Result.Parent := P; Result.Caption := Text; Result.SetBounds(X,Y,W,23); end;
  function Combo(P: TWinControl; X,Y,W: Integer): TComboBox;
  begin Result := TComboBox.Create(Self); Result.Parent := P; Result.Style := csDropDownList; Result.SetBounds(X,Y,W,26); end;
  procedure Action(const Text: string; X,Y,W,TagValue: Integer);
  begin B := TButton.Create(Self); B.Parent := FEditPanel; B.Caption := Text;
    B.SetBounds(X,Y,W,27); B.Tag := TagValue; B.OnClick := @Operation; end;
begin
  inherited Create(AOwner); BevelOuter := bvNone; FConfig := DefaultRunConfig;
  FInputMode := FConfig.InputMode; FWindow := FConfig.WindowSize; FLoading := True;
  EditScroll := TScrollBox.Create(Self); EditScroll.Parent := Self; EditScroll.Align := alLeft;
  EditScroll.Width := 342; EditScroll.BorderStyle := bsNone; EditScroll.HorzScrollBar.Visible := False;
  FEditPanel := TPanel.Create(Self); FEditPanel.Parent := EditScroll; FEditPanel.Align := alTop;
  FEditPanel.Height := 692; FEditPanel.BevelOuter := bvNone;
  FCustom := Check(FEditPanel,'Použít vlastní topologii',8,8,270); FCustom.Checked := True;
  FCustom.OnChange := @OptionsChanged;
  FMutate := Check(FEditPanel,'Genetika smí měnit topologii',8,35,270); FMutate.Checked := True;
  FMutate.OnChange := @OptionsChanged;
  FGPU := Check(FEditPanel,'Učit tuto síť na GPU / CUDA',8,62,270); FGPU.OnChange := @OptionsChanged;
  L := LabelAt(FEditPanel,'VÝCHOZÍ SKRYTÉ VRSTVY',8,97); L.Font.Style := [fsBold];
  FGrid := TStringGrid.Create(Self); FGrid.Parent := FEditPanel;
  FGrid.SetBounds(8,122,314,190); FGrid.ColCount := 4; FGrid.FixedCols := 0; FGrid.FixedRows := 1;
  FGrid.RowCount := 3; FGrid.DefaultRowHeight := 24;
  FGrid.Options := [goRowSelect,goHorzLine,goVertLine,goFixedHorzLine,goFixedVertLine];
  FGrid.ColWidths[0] := 30; FGrid.ColWidths[1] := 110; FGrid.ColWidths[2] := 56; FGrid.ColWidths[3] := 94;
  FGrid.Cells[0,0] := '#'; FGrid.Cells[1,0] := 'Typ'; FGrid.Cells[2,0] := 'Počet'; FGrid.Cells[3,0] := 'Aktivace';
  FGrid.OnSelectCell := @SelectCell;
  Action('+ Vrstva',8,319,87,1); Action('− Vrstva',99,319,87,2);
  Action('↑',190,319,42,3); Action('↓',236,319,42,4);
  LabelAt(FEditPanel,'Typ jednotek ve vybrané vrstvě',8,360);
  FKind := Combo(FEditPanel,8,380,310);
  for I := 0 to Ord(High(TLayerKind)) do FKind.Items.Add(LayerKindName(TLayerKind(I)));
  FKind.OnChange := @LayerChanged;
  LabelAt(FEditPanel,'Počet',8,418); LabelAt(FEditPanel,'Aktivace',120,418);
  FNeurons := TSpinEdit.Create(Self); FNeurons.Parent := FEditPanel;
  FNeurons.SetBounds(8,438,100,26); FNeurons.MinValue := 1; FNeurons.MaxValue := MaxLayerNeurons;
  FNeurons.OnChange := @LayerChanged;
  FActivation := Combo(FEditPanel,120,438,158);
  for I := 0 to Ord(High(TActivation)) do FActivation.Items.Add(ActivationName(TActivation(I)));
  FActivation.OnChange := @LayerChanged;
  FHelp := LabelAt(FEditPanel,'',8,477); FHelp.AutoSize := False; FHelp.SetBounds(8,477,310,164); FHelp.WordWrap := True;
  B := TButton.Create(Self); B.Parent := FEditPanel; B.Caption := 'Převzít topologii šampióna';
  B.SetBounds(8,651,310,28); B.OnClick := @CopyChampion;
  RightSide := TPanel.Create(Self); RightSide.Parent := Self; RightSide.Align := alClient; RightSide.BevelOuter := bvNone;
  TopBar := TPanel.Create(Self); TopBar.Parent := RightSide; TopBar.Align := alTop; TopBar.Height := 91; TopBar.BevelOuter := bvNone;
  FSource := Combo(TopBar,8,6,230); FSource.Items.Add('Šampión / skutečný model'); FSource.Items.Add('Návrh / výchozí topologie');
  FSource.ItemIndex := 0; FSource.OnChange := @ViewChanged;
  FZoom := Combo(TopBar,246,6,78); FZoom.Items.CommaText := '25%,50%,75%,100%,125%,150%,200%'; FZoom.ItemIndex := 3;
  FZoom.OnChange := @ViewChanged;
  FAllLinks := Check(TopBar,'Všechny spoje',335,7,160); FAllLinks.Checked := True; FAllLinks.OnChange := @ViewChanged;
  FInfo := LabelAt(TopBar,'',8,40); FInfo.AutoSize := False; FInfo.Align := alBottom; FInfo.Height := 53; FInfo.WordWrap := True;
  Bottom := TPanel.Create(Self); Bottom.Parent := RightSide; Bottom.Align := alBottom; Bottom.Height := 73; Bottom.BevelOuter := bvNone;
  FSelection := TLabel.Create(Self); FSelection.Parent := Bottom; FSelection.Align := alClient; FSelection.WordWrap := True;
  FScroll := TScrollBox.Create(Self); FScroll.Parent := RightSide; FScroll.Align := alClient; FScroll.Color := $211A14;
  FScroll.HorzScrollBar.Tracking := True; FScroll.VertScrollBar.Tracking := True;
  FView := TTopologyView.Create(Self); FView.Parent := FScroll; FView.OnSelection := @SelectionChanged;
  UpdateGrid; FGrid.Row := 1; LoadLayer(1); FLoading := False; RefreshView;
end;

function TTopologyEditor.UsesCustom: Boolean;
begin Result := FCustom.Checked; end;

procedure TTopologyEditor.SetLocked(Value: Boolean);
begin FLocked := Value; FEditPanel.Enabled := not Value; end;

procedure TTopologyEditor.SetWindow(Value: Integer);
begin if Value = FWindow then Exit; FWindow := Value; RefreshView; end;

procedure TTopologyEditor.SetInputMode(Value: TInputMode);
begin if Value = FInputMode then Exit; FInputMode := Value; RefreshView; end;

procedure TTopologyEditor.UpdateGrid;
var I: Integer;
begin
  FGrid.RowCount := FConfig.LayerCount + 1;
  for I := 0 to FConfig.LayerCount-1 do begin
    FGrid.Cells[0,I+1] := IntToStr(I+1);
    FGrid.Cells[1,I+1] := LayerKindName(FConfig.Layers[I].Kind);
    FGrid.Cells[2,I+1] := IntToStr(FConfig.Layers[I].Neurons);
    if FConfig.Layers[I].Kind in [lkGRU,lkLSTM] then FGrid.Cells[3,I+1] := 'gates' else
      FGrid.Cells[3,I+1] := ActivationName(FConfig.Layers[I].Activation);
  end;
end;

procedure TTopologyEditor.LoadLayer(Row: Integer);
var Previous: Boolean;
begin
  if (Row<1) or (Row>FConfig.LayerCount) then Exit;
  Previous := FLoading; FLoading := True;
  FKind.ItemIndex := Ord(FConfig.Layers[Row-1].Kind); FNeurons.Value := FConfig.Layers[Row-1].Neurons;
  FActivation.ItemIndex := Ord(FConfig.Layers[Row-1].Activation);
  FActivation.Enabled := FConfig.Layers[Row-1].Kind in [lkDense,lkRNN]; FLoading := Previous;
end;

procedure TTopologyEditor.SelectCell(Sender: TObject; ACol, ARow: Integer; var CanSelect: Boolean);
begin if not FLoading then LoadLayer(ARow); end;

procedure TTopologyEditor.LayerChanged(Sender: TObject);
var I: Integer;
begin
  if FLoading or FLocked then Exit; I := FGrid.Row-1;
  if (I<0) or (I>=FConfig.LayerCount) then Exit;
  FConfig.Layers[I].Kind := TLayerKind(FKind.ItemIndex); FConfig.Layers[I].Neurons := FNeurons.Value;
  FConfig.Layers[I].Activation := TActivation(FActivation.ItemIndex);
  if FConfig.Layers[I].Kind in [lkGRU,lkLSTM] then FConfig.Layers[I].Activation := acTanh;
  FLoading := True; UpdateGrid; LoadLayer(I+1); FLoading := False; RefreshView;
end;

procedure TTopologyEditor.OptionsChanged(Sender: TObject);
begin if not FLoading then RefreshView; end;

procedure TTopologyEditor.Operation(Sender: TObject);
var I,J: Integer; Temp: TLayerSpec;
begin
  if FLocked then Exit; I := FGrid.Row-1;
  case TButton(Sender).Tag of
    1: if FConfig.LayerCount<MaxHiddenLayers then begin
      for J := FConfig.LayerCount downto I+2 do FConfig.Layers[J] := FConfig.Layers[J-1];
      FConfig.Layers[I+1] := FConfig.Layers[I]; Inc(FConfig.LayerCount); Inc(I);
    end;
    2: if FConfig.LayerCount>1 then begin
      for J := I to FConfig.LayerCount-2 do FConfig.Layers[J] := FConfig.Layers[J+1];
      Dec(FConfig.LayerCount); I := Min(I,FConfig.LayerCount-1);
    end;
    3: if I>0 then begin Temp := FConfig.Layers[I-1]; FConfig.Layers[I-1] := FConfig.Layers[I]; FConfig.Layers[I] := Temp; Dec(I); end;
    4: if I<FConfig.LayerCount-1 then begin Temp := FConfig.Layers[I+1]; FConfig.Layers[I+1] := FConfig.Layers[I]; FConfig.Layers[I] := Temp; Inc(I); end;
  end;
  FLoading := True; UpdateGrid; FGrid.Row := I+1; LoadLayer(I+1); FLoading := False; RefreshView;
end;

procedure TTopologyEditor.WriteConfig(var Cfg: TRunConfig);
var G: TGenome;
begin
  Cfg.CustomTopology := FCustom.Checked; Cfg.TopologyMutation := FMutate.Checked; Cfg.TopologyGPU := FGPU.Checked;
  Cfg.LayerCount := FConfig.LayerCount; Cfg.Layers := FConfig.Layers;
  if Cfg.CustomTopology then begin
    FillChar(G,SizeOf(G),0); G.Kind := nkStack; G.WindowSize := Cfg.WindowSize; G.InputMode := Cfg.InputMode;
    G.LayerCount := Cfg.LayerCount; G.Layers := Cfg.Layers; G.UseGPU := Cfg.TopologyGPU; ValidateTopology(G);
  end;
end;

procedure TTopologyEditor.RefreshView;
var G: TGenome; Title, Mode: string;
begin
  if FLoading then Exit;
  FHelp.Caption := Format('%d vrstev. 1–32 vrstev, 1–512 jednotek ve vrstvě.'#10+
    'GRU / LSTM: pevné sigmoidové brány a tanh kandidát. Dense / RNN: volitelná aktivace.'#10+
    'Mutace mění vrstvy, velikosti, typy i délku okna; nová architektura začíná s novými vahami.',[FConfig.LayerCount]);
  if (FSource.ItemIndex=0) and FHasChampion then begin G := FChampion; Title := Format('ŠAMPIÓN #%d / GENERACE %d',[G.ID,G.Generation]); end
  else begin
    FillChar(G,SizeOf(G),0); G.Kind := nkStack; G.WindowSize := FWindow; G.InputMode := FInputMode;
    G.LayerCount := FConfig.LayerCount; G.Layers := FConfig.Layers; G.UseGPU := FGPU.Checked;
    Title := 'NÁVRH / VÝCHOZÍ TOPOLOGIE';
    if FSource.ItemIndex=0 then Title := Title + ' / ŠAMPIÓN ZATÍM NENÍ';
  end;
  try
    FView.SetGenome(G,Title);
    FLoading := True; FAllLinks.Checked := FView.AllLinks; FLoading := False;
    Mode := 'CPU'; if G.UseGPU then Mode := 'CUDA';
    FInfo.Caption := Format('%s / %d vrstev / %d jednotek / %d parametrů / okno %d'#10+
      'Modrá: dopředné váhy. Oranžová: h[t−1]. Fialová: c[t−1]. Čtverec 1: bias. Všechny jednotky; zoom a posuv.',
      [Mode,G.LayerCount,FView.Graph.UnitCount,FView.Graph.ParameterCount,G.WindowSize]);
    SelectionChanged(nil);
  except on E: Exception do begin FView.Clear; FInfo.Caption := E.Message; FSelection.Caption := 'Uprav topologii podle podporovaných typů.'; end; end;
end;

procedure TTopologyEditor.ViewChanged(Sender: TObject);
const Zooms: array[0..6] of Integer = (25,50,75,100,125,150,200);
begin
  if FLoading then Exit;
  if Sender=FSource then RefreshView;
  if Sender=FZoom then FView.Zoom := Zooms[FZoom.ItemIndex];
  if Sender=FAllLinks then FView.AllLinks := FAllLinks.Checked;
end;

procedure TTopologyEditor.SelectionChanged(Sender: TObject);
begin FSelection.Caption := FView.SelectionText; end;

procedure TTopologyEditor.SetChampion(const G: TGenome; ActualParameters: Integer);
begin
  FChampion := EffectiveGenome(G); FHasChampion := True; RefreshView;
  if (FSource.ItemIndex=0) and Assigned(FView.Graph) and (FView.Graph.ParameterCount<>ActualParameters) then
    raise Exception.CreateFmt('Topology parameter count mismatch: graph=%d / model=%d',[FView.Graph.ParameterCount,ActualParameters]);
end;

procedure TTopologyEditor.ClearChampion;
begin FHasChampion := False; RefreshView; end;

procedure TTopologyEditor.CopyChampion(Sender: TObject);
begin
  if FLocked or not FHasChampion then Exit;
  FLoading := True; FConfig.LayerCount := FChampion.LayerCount; FConfig.Layers := FChampion.Layers;
  FCustom.Checked := True; FGPU.Checked := FChampion.UseGPU;
  FWindow := FChampion.WindowSize; FInputMode := FChampion.InputMode;
  UpdateGrid; FGrid.Row := 1; LoadLayer(1); FLoading := False; RefreshView;
  if Assigned(OnChampionCopied) then OnChampionCopied(Self);
end;

procedure TTopologyEditor.Preferences(F: TIniFile; SaveIt: Boolean);
var I: Integer; Section: string;
begin
  FLoading := True;
  try
    if SaveIt then begin
      F.WriteBool('TopologyEditor','Enabled',FCustom.Checked); F.WriteBool('TopologyEditor','Mutation',FMutate.Checked);
      F.WriteBool('TopologyEditor','GPU',FGPU.Checked); F.WriteInteger('TopologyEditor','Layers',FConfig.LayerCount);
    end else begin
      FCustom.Checked := F.ReadBool('TopologyEditor','Enabled',True); FMutate.Checked := F.ReadBool('TopologyEditor','Mutation',True);
      FGPU.Checked := F.ReadBool('TopologyEditor','GPU',False); FConfig.LayerCount := Max(1,Min(MaxHiddenLayers,F.ReadInteger('TopologyEditor','Layers',FConfig.LayerCount)));
    end;
    for I := 0 to FConfig.LayerCount-1 do begin
      Section := 'TopologyLayer'+IntToStr(I+1);
      if SaveIt then begin
        F.WriteInteger(Section,'Type',Ord(FConfig.Layers[I].Kind)); F.WriteInteger(Section,'Neurons',FConfig.Layers[I].Neurons);
        F.WriteInteger(Section,'Activation',Ord(FConfig.Layers[I].Activation));
      end else begin
        FConfig.Layers[I].Kind := TLayerKind(Max(0,Min(3,F.ReadInteger(Section,'Type',Ord(FConfig.Layers[I].Kind)))));
        FConfig.Layers[I].Neurons := Max(1,Min(MaxLayerNeurons,F.ReadInteger(Section,'Neurons',FConfig.Layers[I].Neurons)));
        FConfig.Layers[I].Activation := TActivation(Max(0,Min(4,F.ReadInteger(Section,'Activation',Ord(FConfig.Layers[I].Activation)))));
      end;
    end;
    if not SaveIt then begin UpdateGrid; FGrid.Row := 1; LoadLayer(1); end;
  finally FLoading := False; end;
  if not SaveIt then RefreshView;
end;

procedure TTopologyEditor.ConfigureSmoke(GPU: Boolean);
begin
  FLoading := True; FCustom.Checked := True; FGPU.Checked := GPU; FMutate.Checked := True;
  FConfig.LayerCount := 3;
  FConfig.Layers[0].Kind := lkRNN; FConfig.Layers[0].Neurons := 4; FConfig.Layers[0].Activation := acTanh;
  FConfig.Layers[1].Kind := lkLSTM; FConfig.Layers[1].Neurons := 3; FConfig.Layers[1].Activation := acTanh;
  FConfig.Layers[2].Kind := lkDense; FConfig.Layers[2].Neurons := 2; FConfig.Layers[2].Activation := acSigmoid;
  UpdateGrid; FGrid.Row := 1; LoadLayer(1); FLoading := False; RefreshView;
end;

end.
