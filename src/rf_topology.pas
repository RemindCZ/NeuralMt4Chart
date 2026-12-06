unit rf_topology;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses SysUtils, Math, rf_types;

type
  TNodeRole = (nrInput, nrUnit, nrPreviousH, nrPreviousC, nrBias, nrOutput);
  TLinkRole = (lrForward, lrRecurrent, lrCell, lrBias);
  TTopologyNode = record
    Role: TNodeRole;
    Layer, Index, X, Y: Integer;
    Caption: string;
  end;
  TTopologyNodes = array of TTopologyNode;
  TTopologyLinkGroup = record
    Source, SourceCount, Target, TargetCount, Multiplicity: Integer;
    Role: TLinkRole;
    Diagonal: Boolean;
  end;
  TTopologyGroups = array of TTopologyLinkGroup;
  TTopologyGraph = class
  public
    Genome: TGenome;
    Nodes: TTopologyNodes;
    Groups: TTopologyGroups;
    LayerX: array[0..MaxHiddenLayers - 1] of Integer;
    Width, Height, InputCount, UnitCount: Integer;
    LinkCount, ParameterCount: Int64;
    constructor Create(const G: TGenome);
    function NodeDescription(N: Integer): string;
  end;

implementation

constructor TTopologyGraph.Create(const G: TGenome);
var L, I, N, X, Units, Previous, PreviousCount, HState, CState, Bias, Gates, Biases: Integer;
  function AddNodes(NodeRole: TNodeRole; LayerIndex, Count, PX: Integer; const Prefix: string): Integer;
  var J: Integer;
  begin
    Result := Length(Nodes); SetLength(Nodes, Result + Count);
    for J := 0 to Count - 1 do with Nodes[Result + J] do begin
      Role := NodeRole; Layer := LayerIndex;
      Index := J; X := PX; Y := 158 + J * 38;
      Caption := Prefix + IntToStr(J + 1);
      if Role = nrBias then begin Y := 106; Caption := '1'; end;
      Height := Max(Height, Y + 70);
    end;
  end;
  procedure Links(S, SC, T, TC, Mult: Integer; LinkRole: TLinkRole; IsDiagonal: Boolean = False);
  var J: Integer; Count: Int64;
  begin
    J := Length(Groups); SetLength(Groups, J + 1);
    with Groups[J] do begin
      Source := S; SourceCount := SC; Target := T; TargetCount := TC;
      Multiplicity := Mult; Role := LinkRole; Diagonal := IsDiagonal;
    end;
    if IsDiagonal then Count := SC else Count := Int64(SC) * TC;
    Inc(LinkCount, Count);
    if LinkRole <> lrCell then Inc(ParameterCount, Count * Mult);
  end;
begin
  inherited Create; Genome := EffectiveGenome(G); ValidateTopology(Genome);
  InputCount := InputFeatures(Genome.InputMode);
  if FlattenedInput(Genome) then InputCount := InputFeatures(Genome.InputMode) * Genome.WindowSize;
  Height := 360; UnitCount := HiddenNeuronCount(Genome);
  Previous := AddNodes(nrInput, -1, InputCount, 65, 'x'); PreviousCount := InputCount;
  X := 160;
  for L := 0 to Genome.LayerCount - 1 do begin
    N := Genome.Layers[L].Neurons; Gates := 1;
    if Genome.Layers[L].Kind = lkGRU then Gates := 3;
    if Genome.Layers[L].Kind = lkLSTM then Gates := 4;
    Biases := Gates;
    if Genome.UseGPU and (Genome.Layers[L].Kind = lkGRU) then Biases := 4;
    HState := -1; CState := -1;
    if Genome.Layers[L].Kind <> lkDense then begin
      HState := AddNodes(nrPreviousH, L, N, X + 35, 'h-'); Inc(X, 115);
    end;
    LayerX[L] := X + 100;
    Units := AddNodes(nrUnit, L, N, X + 100, '');
    Bias := AddNodes(nrBias, L, 1, X + 100, '');
    Links(Previous, PreviousCount, Units, N, Gates, lrForward);
    Links(Bias, 1, Units, N, Biases, lrBias);
    if HState >= 0 then Links(HState, N, Units, N, Gates, lrRecurrent);
    if Genome.Layers[L].Kind = lkLSTM then begin
      CState := AddNodes(nrPreviousC, L, N, X + 205, 'c-');
      Links(CState, N, Units, N, 0, lrCell, True); Inc(X, 100);
    end;
    Previous := Units; PreviousCount := N; Inc(X, 220);
  end;
  I := AddNodes(nrOutput, Genome.LayerCount, 1, X + 65, 'y');
  Bias := AddNodes(nrBias, Genome.LayerCount, 1, X + 65, '');
  Links(Previous, PreviousCount, I, 1, 1, lrForward); Links(Bias, 1, I, 1, 1, lrBias);
  Width := X + 150;
end;

function TTopologyGraph.NodeDescription(N: Integer): string;
var V: TTopologyNode; L: TLayerSpec;
begin
  if (N < 0) or (N >= Length(Nodes)) then Exit('');
  V := Nodes[N];
  case V.Role of
    nrInput: begin
      Result := 'Vstup ' + IntToStr(V.Index + 1) + ': ' + FeatureName(Genome.InputMode, V.Index);
      if FlattenedInput(Genome) then Result := Result + ' / krok ' + IntToStr(V.Index div InputFeatures(Genome.InputMode) + 1)
      else Result := Result + ' / každý krok sekvence';
    end;
    nrBias: Result := 'Konstanta 1 / bias vrstvy ' + IntToStr(V.Layer + 1);
    nrOutput: if Genome.InputMode = imFourierQuality then
      Result := 'Lineární výstup: logit kvality FT; zobrazení sigmoid × 100. Žádná cenová predikce NN.'
      else if Genome.InputMode = imPriceWindow then
      Result := 'Lineární výstup: budoucí OHLC4 normalizované vstupním oknem'
      else Result := 'Lineární výstup: normalizovaný logaritmický výnos za horizont modelu';
    nrPreviousH: Result := Format('Vrstva %d / h[%d,t-1]: předchozí skrytý stav, plná rekurentní matice', [V.Layer + 1, V.Index + 1]);
    nrPreviousC: Result := Format('Vrstva %d / c[%d,t-1]: předchozí paměť LSTM, spoj pouze do stejné buňky', [V.Layer + 1, V.Index + 1]);
    nrUnit: begin
      L := Genome.Layers[V.Layer];
      Result := Format('Vrstva %d / jednotka %d / %s / ', [V.Layer + 1, V.Index + 1, LayerKindName(L.Kind)]);
      case L.Kind of
        lkDense, lkRNN: Result := Result + ActivationName(L.Activation);
        lkGRU: begin
          Result := Result + 'z,r: sigmoid; n: tanh; 3 váhy na spoj';
          if Genome.UseGPU then Result := Result + '; h=(1-z)*h-+z*n; reset-after / 4 biasy' else Result := Result + '; h=z*h-+(1-z)*n; reset-before / 3 biasy';
        end;
        lkLSTM: Result := Result + 'i,f,o: sigmoid; g: tanh; c=f*c-+i*g; h=o*tanh(c); 4 váhy na spoj';
      end;
    end;
  end;
end;

end.
