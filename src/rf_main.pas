unit rf_main;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, IniFiles, Forms, Controls, Graphics, Dialogs,
  StdCtrls, ExtCtrls, ComCtrls, Grids, Spin, Menus, LCLType, rf_types, rf_data,
  rf_network, rf_population, rf_analysis, rf_charts, rf_stream, rf_focus,
  rf_topology_view, rf_topology_editor, rf_preferences, rf_ui, rf_projection, rf_mt5, rf_fourier, rf_auto_ui;

type
  TWorkbench = class(TForm)
  private
    FData: TMarketData;
    FRun: TPopulation;
    FModel: TNeuralNet;
    FSnapshot: TRunSnapshot;
    FReport: TBacktest;
    FRows: TStringList;
    FTimer: TTimer;
    FPages: TPageControl;
    FLabTab, FTestTab, FLiveTab, FTopologyTab, FWindowTab: TTabSheet;
    FCalibration: TThresholdSelection;
    FCalibrationRevision: Integer;
    FCalibrationSource: string;
    FThresholdInfo: TLabel;
    FDataInfo, FModelInfo, FTestInfo, FLog: TMemo;
    FGrid, FMiniGrid, FDataGrid: TStringGrid;
    FMarket, FLoss, FPrediction, FWeights, FEquity, FTestPlot: TLabChart;
    FTopology: TTopologyView;
    FTopologyEditor: TTopologyEditor;
    FTopPair, FBottomPair: TPanel;
    FProgress: TProgressBar;
    FStatus: TStatusBar;
    FFamily, FInputStyle: TComboBox;
    FFourierConfig: TFourierConfig;
    FFourierQuality: Double;
    FTrainingChart: TForecastChart;
    FFollowTraining: TCheckBox;
    FLastWindowOrigin, FLastWindowID: Integer;
    FLastRunMessage: Integer;
    FProjectionMode: TComboBox;
    FChampionPasses, FMAPeriod: TSpinEdit;
    FPopulation, FWorkers, FGenerations, FEpochs, FSamples, FWindow, FHidden,
      FHorizon, FSeed, FDataOffset: TSpinEdit;
    FRate, FMutation, FCost, FThreshold: TFloatSpinEdit;
    FStartButton, FPauseButton, FStopButton: TButton;
    FBridge: TMT5Bridge;
    FLiveData: TMarketData;
    FForecast: TForecastChart;
    FDetail: TPredictionDetail;
    FStrategyDesk: TStrategyDesk;
    FOpenDetailPending, FOpenStrategyPending: Boolean;
    FModelRevision: Integer;
    FSeek: TTrackBar;
    FWindowView, FCurrentBar: TCheckBox;
    FBridgePath: TEdit;
    FLiveStatus, FForecastInfo: TLabel;
    FConnectButton, FReplayButton: TButton;
    FLiveEnabled, FReplay, FUpdatingSeek: Boolean;
    FClosedCount: Integer;
    FLastStreamError: string;
    FLastHistory: Integer;
    FDoneLogged, FSmoke, FSmokeStarted, FClosing: Boolean;
    FPreferencesReadable: Boolean;
    procedure BuildUI;
    procedure Log(const S: string);
    procedure SetData(D: TMarketData);
    procedure UpdateDataGrid(Sender: TObject);
    procedure RefreshPreview;
    procedure AdoptFourierModel;
    procedure RefreshScores;
    procedure RefreshTrainingWindow;
    procedure RefreshForecast(RecalculateHistory: Boolean);
    procedure PublishDetail(CalculationMS: QWord);
    procedure OpenPredictionDetail(Sender: TObject);
    procedure OpenTopology(Sender: TObject);
    procedure OpenFourier(Sender: TObject);
    procedure OpenStrategy(Sender: TObject);
    procedure ChampionTopologyCopied(Sender: TObject);
    procedure ForecastChanged(Sender: TObject);
    procedure ConnectLive(Sender: TObject);
    procedure Replay(Sender: TObject);
    procedure ImportLiveHistory(Sender: TObject);
    procedure PollLive;
    procedure ResizePanels(Sender: TObject);
    procedure Tick(Sender: TObject);
    procedure OpenData(Sender: TObject);
    procedure DemoData(Sender: TObject);
    procedure StartRun(Sender: TObject);
    procedure RefineModel(Sender: TObject);
    procedure PauseRun(Sender: TObject);
    procedure StopRun(Sender: TObject);
    procedure SaveModel(Sender: TObject);
    procedure LoadModel(Sender: TObject);
    procedure TestModel(Sender: TObject);
    procedure CalibrateThreshold(Sender: TObject);
    function CalibratedThreshold: Boolean;
    procedure ExportReport(Sender: TObject);
    procedure ExportScores(Sender: TObject);
    procedure ExportLog(Sender: TObject);
    procedure ExportIndicator(Sender: TObject);
    procedure About(Sender: TObject);
    procedure ExitApp(Sender: TObject);
    procedure Closing(Sender: TObject; var CanClose: Boolean);
    function Busy: Boolean;
    function ReadConfig: TRunConfig;
    procedure Preferences(SaveIt: Boolean);
    procedure ErrorBox(E: Exception);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

var Workbench: TWorkbench;

implementation

{$R *.lfm}

function Panel(Owner: TComponent; Parent: TWinControl; AlignValue: TAlign; Size: Integer): TPanel;
begin
  Result := TPanel.Create(Owner); Result.Parent := Parent; Result.Align := AlignValue;
  Result.BevelOuter := bvNone;
  if AlignValue in [alLeft, alRight] then Result.Width := Size else Result.Height := Size;
end;

function LabelAt(Owner: TComponent; Parent: TWinControl; const Text: string;
  X, Y: Integer): TLabel;
begin
  Result := TLabel.Create(Owner); Result.Parent := Parent;
  Result.Caption := Text; Result.Left := X; Result.Top := Y;
end;

function ButtonAt(Owner: TComponent; Parent: TWinControl; const Text: string;
  X, Y, W: Integer; Event: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Owner); Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 28); Result.Caption := Text; Result.OnClick := Event;
end;

function IntControl(Owner: TComponent; Parent: TWinControl; const Text: string;
  X, Y, Value, Lo, Hi: Integer): TSpinEdit;
begin
  LabelAt(Owner, Parent, Text, X, Y);
  Result := TSpinEdit.Create(Owner); Result.Parent := Parent;
  Result.SetBounds(X, Y + 18, 120, 25); Result.MinValue := Lo; Result.MaxValue := Hi; Result.Value := Value;
end;

function FloatControl(Owner: TComponent; Parent: TWinControl; const Text: string;
  X, Y: Integer; Value, Lo, Hi, Step: Double; Digits: Integer): TFloatSpinEdit;
begin
  LabelAt(Owner, Parent, Text, X, Y);
  Result := TFloatSpinEdit.Create(Owner); Result.Parent := Parent;
  Result.SetBounds(X, Y + 18, 120, 25); Result.MinValue := Lo; Result.MaxValue := Hi;
  Result.DecimalPlaces := Digits; Result.Increment := Step; Result.Value := Value;
end;

function MemoIn(Owner: TComponent; Parent: TWinControl): TMemo;
begin
  Result := TMemo.Create(Owner); Result.Parent := Parent; Result.Align := alClient;
  Result.ReadOnly := True; Result.ScrollBars := ssAutoVertical;
  Result.Font.Name := 'Consolas'; Result.Font.Size := 9;
  Result.Color := $F3F3F0;
end;

function CommandValue(const Key: string): string;
var I: Integer; Prefix: string;
begin
  Result := ''; Prefix := '--' + Key + '=';
  for I := 1 to ParamCount do if Copy(ParamStr(I), 1, Length(Prefix)) = Prefix then
    Result := Copy(ParamStr(I), Length(Prefix) + 1, MaxInt);
end;

procedure SetupGrid(G: TStringGrid; Columns: Integer);
begin
  G.ColCount := Columns; G.RowCount := 2; G.FixedCols := 0; G.FixedRows := 1;
  G.DefaultRowHeight := 23; G.DefaultColWidth := 84;
  G.Options := [goFixedVertLine, goFixedHorzLine, goVertLine, goHorzLine,
    goRowSelect, goColSizing, goThumbTracking];
  G.Font.Name := 'Tahoma'; G.Font.Size := 9; G.Color := $F9FAF7;
  G.FixedColor := $DDDCD6;
end;

constructor TWorkbench.Create(AOwner: TComponent);
var D: TMarketData; FileName: string; TargetPPI: Integer;
begin
  inherited Create(AOwner);
  PixelsPerInch := 96; Font.PixelsPerInch := 96;
  FRows := TStringList.Create; FLastHistory := -1; FBridge := TMT5Bridge.Create;
  FSmoke := FindCmdLineSwitch('smoke') or FindCmdLineSwitch('-smoke');
  BuildUI;
  TargetPPI := Screen.PixelsPerInch;
  if CommandValue('ui-scale') <> '' then TargetPPI := Round(96*StrToInt(CommandValue('ui-scale'))/100);
  ScaleDesktopForm(Self,Max(96,Min(288,TargetPPI)));
  Preferences(False); DemoData(nil);
  FileName := LowerCase(CommandValue('projection'));
  if FileName = 'sma' then FProjectionMode.ItemIndex := 1;
  if FileName = 'ema' then FProjectionMode.ItemIndex := 2;
  if CommandValue('ma-period') <> '' then FMAPeriod.Value := StrToInt(CommandValue('ma-period'));
  FileName := CommandValue('data');
  if FileName <> '' then begin
    D := TMarketData.Create;
    try
      if LowerCase(ExtractFileExt(FileName)) = '.hst' then D.LoadHST(FileName) else D.LoadCSV(FileName);
      SetData(D); D := nil;
    finally D.Free; end;
  end;
  FileName := CommandValue('model');
  if FileName <> '' then begin FModel := TNeuralNet.Load(FileName); AdoptFourierModel; RefreshPreview; end;
  if FindCmdLineSwitch('live') or FindCmdLineSwitch('-live') then begin
    ConnectLive(nil); FPages.ActivePage := FLiveTab;
  end;
  OnResize := @ResizePanels; OnCloseQuery := @Closing;
  ResizePanels(nil);
  FTimer := TTimer.Create(Self); FTimer.Interval := 250; FTimer.OnTimer := @Tick;
  FTimer.Enabled := True;
  FOpenDetailPending := FindCmdLineSwitch('prediction-window') or FindCmdLineSwitch('-prediction-window');
  if FOpenDetailPending then FPages.ActivePage := FLiveTab;
  FOpenStrategyPending := (CommandValue('strategy-config')<>'') or (CommandValue('strategy')<>'');
  Log('NN-Remind připraven. BPN / RNN / GRU v Pascalu; LSTM přes RemindCZ CUDA DLL.');
end;

destructor TWorkbench.Destroy;
begin
  FClosing := True;
  if Assigned(FTimer) then FTimer.Enabled := False;
  OnResize := nil;
  if Assigned(FMarket) then FMarket.Market := nil;
  if Assigned(FForecast) then FForecast.Market := nil;
  if Assigned(FTrainingChart) then FTrainingChart.Market := nil;
  FreeAndNil(FDetail);
  FreeAndNil(FStrategyDesk);
  FRun.Free; FModel.Free; FData.Free; FLiveData.Free; FBridge.Free; FRows.Free;
  inherited Destroy;
end;

procedure TWorkbench.BuildUI;
var Header, Bar, LeftSide, P, P2, DataBar, TestBar: TPanel;
  Scroll: TScrollBox; Group: TGroupBox; Tab: TTabSheet;
  L: TLabel; MenuBar: TMainMenu; Root: TMenuItem; Cfg: TRunConfig;
  function Page(const CaptionText: string): TTabSheet;
  begin Result := TTabSheet.Create(Self); Result.PageControl := FPages; Result.Caption := CaptionText; end;
  function Chart(ParentControl: TWinControl; AAlign: TAlign; const Title, Sub: string): TLabChart;
  begin
    Result := TLabChart.Create(Self); Result.Parent := ParentControl; Result.Align := AAlign;
    Result.TitleText := Title; Result.Subtitle := Sub;
    if AAlign = alLeft then Result.Width := 460;
  end;
  procedure MenuItem(const Text: string; Event: TNotifyEvent);
  var Item: TMenuItem;
  begin Item := TMenuItem.Create(Self); Item.Caption := Text; Item.OnClick := Event; Root.Add(Item); end;
begin
  Font.Name := 'Tahoma'; Font.Size := 9; Color := clBtnFace; DoubleBuffered := True;
  Cfg := DefaultRunConfig;
  MenuBar := TMainMenu.Create(Self); Menu := MenuBar;
  Root := TMenuItem.Create(Self); Root.Caption := '&Soubor'; MenuBar.Items.Add(Root);
  MenuItem('Otevřít CSV / HST…', @OpenData); MenuItem('Syntetická demonstrace', @DemoData);
  MenuItem('Uložit síť…', @SaveModel); MenuItem('Načíst síť…', @LoadModel); MenuItem('Konec', @ExitApp);
  Root := TMenuItem.Create(Self); Root.Caption := '&Experiment'; MenuBar.Items.Add(Root);
  MenuItem('Dotrénovat aktuálního šampióna…', @RefineModel);
  MenuItem('Autonomní strategie / NN TP-SL…', @OpenStrategy);
  MenuItem('Spustit populaci', @StartRun); MenuItem('Pozastavit / pokračovat', @PauseRun);
  MenuItem('Zastavit', @StopRun); MenuItem('Vyhodnotit testovací období', @TestModel);
  Root := TMenuItem.Create(Self); Root.Caption := '&Zobrazení'; MenuBar.Items.Add(Root);
  MenuItem('Plovoucí detail predikce', @OpenPredictionDetail);
  Root.Items[0].ShortCut := ShortCut(VK_F8, []);
  MenuItem('Topologie / editor a šampión', @OpenTopology);
  Root := TMenuItem.Create(Self); Root.Caption := '&Export'; MenuBar.Items.Add(Root);
  MenuItem('Výsledky testu (CSV)…', @ExportReport); MenuItem('Populace (CSV)…', @ExportScores);
  MenuItem('Deník experimentu…', @ExportLog);
  MenuItem('Predikční indikátor MT5…', @ExportIndicator);
  Root := TMenuItem.Create(Self); Root.Caption := '&Nápověda'; MenuBar.Items.Add(Root);
  MenuItem('O programu / metodika', @About);
  Header := Panel(Self, Self, alTop, 60); Header.Color := $302A22;
  L := LabelAt(Self, Header, 'NN-REMIND', 15, 8);
  L.Font.Name := 'Tahoma'; L.Font.Size := 18; L.Font.Style := [fsBold]; L.Font.Color := $DDE4E7;
  L := LabelAt(Self, Header, 'NEURAL MARKET LABORATORY    /    remind.cz', 17, 38);
  L.Font.Size := 8; L.Font.Color := $A5B5B8;
  L := LabelAt(Self, Header, 'BPN  ·  ELMAN RNN  ·  GRU  ·  LSTM', 400, 12);
  L.Font.Name := 'Consolas'; L.Font.Size := 11; L.Font.Color := $91D6A0;
  L := LabelAt(Self, Header, 'CPU + CUDA   /   genetická populace   /   MT5 live   /   časově oddělené testy', 400, 35);
  L.Font.Size := 8; L.Font.Color := $A5B5B8;
  Bar := Panel(Self, Self, alTop, 42);
  ButtonAt(Self, Bar, 'Otevřít data…', 8, 6, 105, @OpenData);
  ButtonAt(Self, Bar, 'Demo', 117, 6, 65, @DemoData);
  FStartButton := ButtonAt(Self, Bar, '► Spustit', 198, 6, 100, @StartRun);
  FPauseButton := ButtonAt(Self, Bar, 'Ⅱ Pauza', 302, 6, 90, @PauseRun);
  FStopButton := ButtonAt(Self, Bar, '■ Stop', 396, 6, 80, @StopRun);
  ButtonAt(Self, Bar, 'Uložit NN…', 494, 6, 100, @SaveModel);
  ButtonAt(Self, Bar, 'Načíst NN…', 598, 6, 100, @LoadModel);
  ButtonAt(Self, Bar, 'Test mimo učení', 716, 6, 125, @TestModel);
  ButtonAt(Self, Bar, 'Export CSV…', 845, 6, 105, @ExportReport);
  ButtonAt(Self, Bar, 'Detail predikce / F8', 958, 6, 157, @OpenPredictionDetail);
  FStatus := TStatusBar.Create(Self); FStatus.Parent := Self; FStatus.SimplePanel := True;
  FProgress := TProgressBar.Create(Self); FProgress.Parent := Self; FProgress.Align := alBottom; FProgress.Height := 10;
  LeftSide := Panel(Self, Self, alLeft, 288);
  Scroll := TScrollBox.Create(Self); Scroll.Parent := LeftSide; Scroll.Align := alClient;
  Scroll.HorzScrollBar.Visible := False; Scroll.BorderStyle := bsNone;
  Group := TGroupBox.Create(Self); Group.Parent := Scroll; Group.SetBounds(8, 6, 270, 604);
  Group.Caption := '  Genetická populace  ';
  LabelAt(Self, Group, 'Rodina neuronových sítí', 9, 21);
  FFamily := TComboBox.Create(Self); FFamily.Parent := Group;
  FFamily.SetBounds(9, 39, 250, 25); FFamily.Style := csDropDownList;
  FFamily.Items.Add('Smíšená: BPN + RNN + GRU'); FFamily.Items.Add('BPN / backpropagation');
  FFamily.Items.Add('Elman RNN / BPTT'); FFamily.Items.Add('GRU / BPTT'); FFamily.ItemIndex := 0;
  FFamily.Items.Add('LSTM / RemindCZ CUDA'); FFamily.Items.Add('BPN + RNN + GRU + LSTM CUDA');
  FPopulation := IntControl(Self, Group, 'Počet jedinců', 9, 74, Cfg.Population, 2, 32);
  FWorkers := IntControl(Self, Group, 'Pracovní vlákna', 140, 74, Cfg.Workers, 1, 16);
  FGenerations := IntControl(Self, Group, 'Generací', 9, 126, Cfg.Generations, 1, 200);
  FEpochs := IntControl(Self, Group, 'Epoch / generaci', 140, 126, Cfg.EpochsPerGeneration, 1, 50);
  FWindow := IntControl(Self, Group, 'Historie [svíčky]', 9, 178, Cfg.WindowSize, 4, MaxWindowSize);
  FHidden := IntControl(Self, Group, 'Skryté neurony', 140, 178, Cfg.HiddenSize, 4, 48);
  FHorizon := IntControl(Self, Group, 'Horizont [svíčky]', 9, 230, Cfg.Horizon, 1, 256);
  FSamples := IntControl(Self, Group, 'Oken / epochu', 140, 230, Cfg.SamplesPerEpoch, 16, 4096);
  FRate := FloatControl(Self, Group, 'Rychlost učení η', 9, 282, Cfg.Rate, 0.00005, 0.02, 0.0005, 5);
  FMutation := FloatControl(Self, Group, 'Mutace [0–1]', 140, 282, Cfg.Mutation, 0, 1, 0.01, 2);
  FSeed := IntControl(Self, Group, 'Seed experimentu', 9, 334, Cfg.Seed, 1, 100000000);
  L := LabelAt(Self, Group, 'Elitismus: 25 %'#10'Křížení + mutace'#10'Gradient clip: 5', 140, 347); L.Font.Size := 8;
  FChampionPasses := IntControl(Self, Group, 'Plné průchody šampióna', 9, 391, Cfg.ChampionPasses, 1, 100);
  L := LabelAt(Self, Group, 'Všechny vzorky'#10'v každém průchodu.', 140, 409); L.Font.Size := 8;
  LabelAt(Self, Group, 'Vstupní okno a cíl učení', 9, 445);
  FInputStyle := TComboBox.Create(Self); FInputStyle.Parent := Group;
  FInputStyle.SetBounds(9, 464, 250, 25); FInputStyle.Style := csDropDownList;
  FInputStyle.Items.Add('Výnosy / původní model'); FInputStyle.Items.Add('Posuvné OHLC okno / OHLC4');
  FInputStyle.Items.Add('Fourier / NN kvalita křivky');
  FFourierConfig := DefaultFourierConfig;
  FInputStyle.ItemIndex := Ord(Cfg.InputMode);
  ButtonAt(Self, Group, 'Fourier / historie / kvalita…', 9, 494, 250, @OpenFourier);
  ButtonAt(Self, Group, 'Topologie / vrstvy / genetika…', 9, 528, 250, @OpenTopology);
  L := LabelAt(Self, Group, 'Výběr na CELÉ VALIDACI.'#10'Závěrečný test zůstává mimo učení.', 9, 566);
  L.Font.Size := 8;
  Group := TGroupBox.Create(Self); Group.Parent := Scroll; Group.SetBounds(8, 622, 270, 192);
  Group.Caption := '  Datový soubor / 60 : 20 : 20  '; FDataInfo := MemoIn(Self, Group);
  FDataInfo.Font.Size := 8; FDataInfo.BorderStyle := bsNone;
  FPages := TPageControl.Create(Self); FPages.Parent := Self; FPages.Align := alClient;
  FLabTab := Page('Laboratoř');
  P := Panel(Self, FLabTab, alBottom, 155);
  FMiniGrid := TStringGrid.Create(Self); FMiniGrid.Parent := P; FMiniGrid.Align := alClient; SetupGrid(FMiniGrid, 9);
  FTopPair := Panel(Self, FLabTab, alTop, 260);
  FMarket := Chart(FTopPair, alLeft, '01  /  TRŽNÍ DATA', 'Posledních 120 svíček / OHLC'); FMarket.Mode := cmCandles;
  FPrediction := Chart(FTopPair, alClient, '02  /  VALIDAČNÍ PREDIKCE', 'Logaritmické výnosy [bp] / zmrazená nejlepší síť');
  FPrediction.LegendA := 'predikce'; FPrediction.LegendB := 'skutečnost';
  FBottomPair := Panel(Self, FLabTab, alClient, 260);
  FLoss := Chart(FBottomPair, alLeft, '03  /  PRŮBĚH UČENÍ', 'Samostatná měřítka / epochy a úplné průchody');
  FLoss.Mode := cmLearning;
  FLoss.LegendA := 'Trénink: ½ MSE ve výstupní škále sítě';
  FLoss.LegendB := 'Validace: MSE log-výnosu / σ²';
  FTopology := TTopologyView.Create(Self); FTopology.Parent := FBottomPair;
  FTopology.Overview := True; FTopology.Align := alClient; FTopology.OnDblClick := @OpenTopology;
  FWindowTab := Page('Posuvné okno / učení');
  P := Panel(Self, FWindowTab, alTop, 40);
  FFollowTraining := TCheckBox.Create(Self); FFollowTraining.Parent := P;
  FFollowTraining.SetBounds(12, 8, 270, 24); FFollowTraining.Caption := 'Sledovat zpracovávané okno'; FFollowTraining.Checked := True;
  LabelAt(Self, P, 'Pracovní síť: odhad před aktualizací vah. Ověření výsledků je na validaci.', 290, 12);
  FTrainingChart := TForecastChart.Create(Self); FTrainingChart.Parent := FWindowTab; FTrainingChart.Align := alClient;
  FTrainingChart.CaptionText := 'POSUVNÉ OKNO / ČEKÁM NA UČENÍ';
  FTrainingChart.DetailText := 'Zelený rám: vstup. Žlutý bod: odhad. Bílý kříž: skutečný cíl.';
  FLastWindowOrigin := -1;
  Tab := Page('Populace / DNA');
  FGrid := TStringGrid.Create(Self); FGrid.Parent := Tab; FGrid.Align := alTop; FGrid.Height := 300; SetupGrid(FGrid, 14);
  P := Panel(Self, Tab, alClient, 200); P2 := Panel(Self, P, alLeft, 300);
  FModelInfo := MemoIn(Self, P2);
  FWeights := Chart(P, alClient, 'GENOM / VÁHY ŠAMPIONA', 'Prvních 512 vah / zelená kladné / červená záporné'); FWeights.Mode := cmWeights;
  Tab := Page('Data'); DataBar := Panel(Self, Tab, alTop, 62);
  FDataOffset := IntControl(Self, DataBar, 'První řádek', 10, 4, 1, 1, 10000000);
  ButtonAt(Self, DataBar, 'Zobrazit 500 řádků', 130, 23, 140, @UpdateDataGrid);
  LabelAt(Self, DataBar, 'Chronologické oddíly; normalizace se počítá pouze z tréninku.', 286, 28);
  FDataGrid := TStringGrid.Create(Self); FDataGrid.Parent := Tab; FDataGrid.Align := alClient; SetupGrid(FDataGrid, 9);
  FTestTab := Page('Test mimo učení'); Tab := FTestTab; TestBar := Panel(Self, Tab, alTop, 94);
  FCost := FloatControl(Self, TestBar, 'Náklady [bp]', 10, 6, 2, 0, 500, 0.5, 1);
  FThreshold := FloatControl(Self, TestBar, 'Práh navíc [bp]', 155, 6, 0, 0, 1e8, 0.5, 1);
  ButtonAt(Self, TestBar, 'Vyhodnotit test', 300, 24, 130, @TestModel);
  ButtonAt(Self, TestBar, 'Export výsledků…', 440, 24, 140, @ExportReport);
  ButtonAt(Self, TestBar, 'Najít práh na validaci', 590, 24, 180, @CalibrateThreshold);
  FThresholdInfo := LabelAt(Self,TestBar,'Práh lze vybrat na prostředních 20 % dat; test zůstává stranou.',10,65);
  P := Panel(Self, Tab, alLeft, 300); FTestInfo := MemoIn(Self, P);
  FTestInfo.Lines.Text := 'Testovací období čeká na zmrazený model.'#13#10#13#10+
    'Náklady v bp zahrnují spread, provizi a skluz za celý obchod.'#13#10#13#10+
    'Vstup: další open po signálu.'#13#10'Výstup: close po zadaném horizontu.'#13#10+
    'Pozice se nepřekrývají. Bez páky.';
  P := Panel(Self, Tab, alClient, 200);
  FTestPlot := Chart(P, alBottom, 'PREDIKCE NA TESTOVACÍM OBDOBÍ', 'Logaritmické výnosy [bp]'); FTestPlot.Height := 220;
  FTestPlot.LegendA := 'predikce'; FTestPlot.LegendB := 'skutečnost';
  FEquity := Chart(P, alClient, 'MODEL OVĚŘENÝ MIMO UČENÍ / EQUITY', 'Počáteční kapitál 10 000 / náklady podle nastavení'); FEquity.LegendA := 'equity';
  Tab := Page('Deník'); FLog := MemoIn(Self, Tab); FLog.Color := $211A14; FLog.Font.Color := $C8D6C7;
  FLog.WordWrap := False; FLog.ScrollBars := ssAutoBoth;
  FLiveTab := Page('Predikce / LIVE'); Tab := FLiveTab;
  P := Panel(Self, Tab, alTop, 192);
  FConnectButton := ButtonAt(Self, P, 'Připojit MT5', 8, 6, 112, @ConnectLive);
  FReplayButton := ButtonAt(Self, P, 'Přehrát historii', 126, 6, 128, @Replay);
  ButtonAt(Self, P, 'Historie MT5 → učení', 260, 6, 170, @ImportLiveHistory);
  FWindowView := TCheckBox.Create(Self); FWindowView.Parent := P;
  FWindowView.SetBounds(448, 8, 176, 24); FWindowView.Caption := 'Zobrazit posuvné okno';
  FWindowView.Checked := True; FWindowView.OnChange := @ForecastChanged;
  FCurrentBar := TCheckBox.Create(Self); FCurrentBar.Parent := P;
  FCurrentBar.SetBounds(632, 8, 260, 24); FCurrentBar.Caption := 'Včetně vznikající svíčky (průběžné)';
  FCurrentBar.Checked := True; FCurrentBar.OnChange := @ForecastChanged;
  LabelAt(Self, P, 'Místní můstek:', 10, 47);
  FBridgePath := TEdit.Create(Self); FBridgePath.Parent := P;
  FBridgePath.SetBounds(100, 42, 740, 25); FBridgePath.Text := FBridge.Folder;
  FBridgePath.Anchors := [akLeft, akTop, akRight];
  FLiveStatus := LabelAt(Self, P, 'HISTORIE / ruční posuv nebo přehrávání', 10, 77);
  FLiveStatus.Font.Style := [fsBold];
  FForecastInfo := LabelAt(Self, P, 'Nejprve vytrénuj nebo načti model.', 10, 102);
  LabelAt(Self, P, 'Zobrazení predikce', 10, 132);
  FProjectionMode := TComboBox.Create(Self); FProjectionMode.Parent := P;
  FProjectionMode.SetBounds(10, 151, 185, 26); FProjectionMode.Style := csDropDownList;
  FProjectionMode.Items.Add('Cenový cíl'); FProjectionMode.Items.Add('MA / SMA'); FProjectionMode.Items.Add('MA / EMA');
  FProjectionMode.ItemIndex := 0; FProjectionMode.OnChange := @ForecastChanged;
  FMAPeriod := IntControl(Self, P, 'Perioda MA', 210, 132, 20, 1, 5000);
  FMAPeriod.OnChange := @ForecastChanged;
  ButtonAt(Self, P, 'Export indikátoru MT5…', 350, 150, 190, @ExportIndicator);
  LabelAt(Self, P, 'MA z cenové projekce / plynulá křivka', 560, 157);
  P2 := Panel(Self, Tab, alBottom, 55);
  FSeek := TTrackBar.Create(Self); FSeek.Parent := P2; FSeek.Align := alClient;
  FSeek.Min := 0; FSeek.Max := 1; FSeek.OnChange := @ForecastChanged;
  FSeek.ShowHint := True; FSeek.Hint := 'Okamžik, ke kterému se počítá predikce. Vstup neobsahuje budoucí svíčky.';
  FForecast := TForecastChart.Create(Self); FForecast.Parent := Tab; FForecast.Align := alClient;
  FTopologyTab := Page('Topologie'); Tab := FTopologyTab;
  FTopologyEditor := TTopologyEditor.Create(Self); FTopologyEditor.Parent := Tab; FTopologyEditor.Align := alClient;
  FTopologyEditor.OnChampionCopied := @ChampionTopologyCopied;
  FPages.ActivePage := FLabTab;
end;

procedure TWorkbench.OpenTopology(Sender: TObject);
begin FPages.ActivePage := FTopologyTab; FTopologyEditor.SetWindow(FWindow.Value); end;

procedure TWorkbench.ChampionTopologyCopied(Sender: TObject);
begin
  FWindow.Value := FTopologyEditor.WindowSize; FInputStyle.ItemIndex := Ord(FTopologyEditor.InputMode);
  if Assigned(FModel) and (FModel.Genome.InputMode=imFourierQuality) then FFourierConfig := FModel.Genome.Fourier;
end;

procedure TWorkbench.ResizePanels(Sender: TObject);
begin
  if not Assigned(FTopPair) then Exit;
  FMarket.Width := FTopPair.Width div 2; FLoss.Width := FBottomPair.Width div 2;
  FTopPair.Height := Max(Round(190*PixelsPerInch/96), (FPages.Height - Round(185*PixelsPerInch/96)) div 2);
end;

procedure TWorkbench.Log(const S: string);
begin
  if Assigned(FLog) then FLog.Lines.Add(FormatDateTime('hh:nn:ss', Now) + '  ' + S);
end;

procedure TWorkbench.ErrorBox(E: Exception);
begin
  Log('CHYBA: ' + E.Message);
  if not FSmoke then MessageDlg('NN-Remind', E.Message, mtError, [mbOK], 0);
end;

function TWorkbench.Busy: Boolean;
begin
  Result := False;
  if Assigned(FRun) then Result := FRun.Snapshot.Running;
end;

procedure TWorkbench.RefineModel(Sender: TObject);
var Config: TRunConfig;
begin
  if Busy or not Assigned(FData) or not Assigned(FModel) then begin
    Log('Dotrénování vyžaduje načtený model, data a dokončený předchozí běh.'); Exit;
  end;
  try
    Config := ReadConfig; Config.WindowSize := FModel.Genome.WindowSize; Config.Horizon := FModel.Horizon;
    FreeAndNil(FRun); FLastHistory := -1; FDoneLogged := False; FLastRunMessage := 0;
    FRun := TPopulation.Create(FData, Config, FModel); FRun.Start;
    Log(Format('Úplné dotrénování šampióna #%d: %d průchodů tréninkovou částí. Výběr na celé validaci.',
      [FModel.Genome.ID, Config.ChampionPasses]));
  except on E: Exception do ErrorBox(E); end;
end;

function TWorkbench.ReadConfig: TRunConfig;
begin
  Result := DefaultRunConfig;
  Result.Population := FPopulation.Value; Result.Workers := FWorkers.Value;
  Result.Generations := FGenerations.Value; Result.EpochsPerGeneration := FEpochs.Value;
  Result.SamplesPerEpoch := FSamples.Value; Result.WindowSize := FWindow.Value;
  Result.HiddenSize := FHidden.Value; Result.Horizon := FHorizon.Value;
  Result.ChampionPasses := FChampionPasses.Value;
  Result.Seed := FSeed.Value; Result.Rate := FRate.Value; Result.Mutation := FMutation.Value;
  Result.Family := FFamily.ItemIndex; Result.InputMode := TInputMode(FInputStyle.ItemIndex);
  Result.Fourier := FFourierConfig;
  FTopologyEditor.WriteConfig(Result);
end;

procedure TWorkbench.OpenStrategy(Sender: TObject);
begin
  if not Assigned(FStrategyDesk) then FStrategyDesk := TStrategyDesk.Create(Self);
  if Assigned(FData) then FStrategyDesk.SetSource(FData.Source);
  FStrategyDesk.Show; FStrategyDesk.BringToFront;
end;

procedure TWorkbench.OpenFourier(Sender: TObject);
var D: TForm; HistoryMode, Weight: TComboBox; Bars, Multiple, Harmonics, Iterations: TSpinEdit;
  HalfLife, Tolerance, Threshold: TFloatSpinEdit; B: TButton; L: TLabel; C: TFourierConfig;
begin
  if Busy then Exit;
  D := TForm.CreateNew(Self);
  try
    D.Caption := 'Fourierova křivka / hodnocení neuronovou sítí'; D.Position := poOwnerFormCenter;
    D.BorderStyle := bsDialog; D.ClientWidth := 600; D.ClientHeight := 420;
    LabelAt(D,D,'Historie pro výpočet FT',16,16);
    HistoryMode := TComboBox.Create(D); HistoryMode.Parent := D; HistoryMode.Style := csDropDownList;
    HistoryMode.SetBounds(16,38,280,26); HistoryMode.Items.Add('Pevný počet svíček'); HistoryMode.Items.Add('Násobek výchozího okna NN');
    HistoryMode.ItemIndex := Ord(FFourierConfig.WindowMultiplier > 0);
    Bars := IntControl(D,D,'Svíček FT',16,80,FFourierConfig.HistoryBars,32,32768);
    Multiple := IntControl(D,D,'Násobek okna NN',162,80,Max(1,FFourierConfig.WindowMultiplier),1,100);
    if FFourierConfig.WindowMultiplier = 0 then Multiple.Value := 10;
    Harmonics := IntControl(D,D,'Harmonických',308,80,FFourierConfig.Harmonics,1,200);
    Iterations := IntControl(D,D,'Iterací / harmonická',454,80,FFourierConfig.MaxIterations,4,256);
    LabelAt(D,D,'Váhování historie',16,145); Weight := TComboBox.Create(D); Weight.Parent := D;
    Weight.Style := csDropDownList; Weight.SetBounds(16,167,280,26);
    Weight.Items.Add('Rovnoměrné'); Weight.Items.Add('Exponenciální'); Weight.Items.Add('Hann'); Weight.Items.Add('Hamming'); Weight.Items.Add('Lineární');
    Weight.ItemIndex := FFourierConfig.WeightMode;
    HalfLife := FloatControl(D,D,'Poločas [svíčky]',308,145,FFourierConfig.HalfLife,1,32768,10,0);
    Tolerance := FloatControl(D,D,'Chyba pro skóre 50 [ATR]',16,216,FFourierConfig.ToleranceATR,0.01,100,0.1,2);
    Threshold := FloatControl(D,D,'Práh přijetí NN [0–100]',308,216,100*FFourierConfig.AcceptQuality,0,100,1,1);
    L := LabelAt(D,D,'FT vytváří celou budoucí křivku OHLC4. NN odhaduje pouze její kvalitu.'#10+
      'Skóre = 100 / (1 + (RMSE celé křivky / (ATR14 × tolerance))²).'#10+
      'Délka FT se při startu zmrazí; genetika dále mění pouze okno a síť.'#10+
      'Práh filtruje signál. Tvar ani amplitudu křivky nemění.',16,280);
    L.AutoSize := False; L.SetBounds(16,280,568,82); L.WordWrap := True;
    B := TButton.Create(D); B.Parent := D; B.Caption := 'Použít režim FT'; B.SetBounds(300,375,150,30); B.ModalResult := mrOK; B.Default := True;
    B := TButton.Create(D); B.Parent := D; B.Caption := 'Zrušit'; B.SetBounds(464,375,120,30); B.ModalResult := mrCancel; B.Cancel := True;
    ScaleDesktopForm(D,PixelsPerInch);
    if D.ShowModal = mrOK then begin
    C := FFourierConfig; C.HistoryBars := Bars.Value; C.WindowMultiplier := 0;
    if HistoryMode.ItemIndex = 1 then C.WindowMultiplier := Multiple.Value;
    C.Harmonics := Harmonics.Value; C.MaxIterations := Iterations.Value; C.WeightMode := Weight.ItemIndex;
    C.HalfLife := HalfLife.Value; C.ToleranceATR := Tolerance.Value; C.AcceptQuality := Threshold.Value/100;
    C := ResolveFourier(C,FWindow.Value); FFourierConfig := C; FInputStyle.ItemIndex := Ord(imFourierQuality);
    Log(Format('FT: %d svíček / %d harmonických / tolerance %.2f ATR / práh kvality %.1f',[C.HistoryBars,C.Harmonics,C.ToleranceATR,100*C.AcceptQuality]));
    end;
  except on E: Exception do ErrorBox(E); end;
  D.Free;
end;

procedure TWorkbench.Preferences(SaveIt: Boolean);
var F: TIniFile; Store: TPreferenceStore;
  procedure IntValue(const Key: string; Edit: TSpinEdit);
  begin
    if SaveIt then F.WriteInteger('Experiment', Key, Edit.Value)
    else Edit.Value := Max(Edit.MinValue, Min(Edit.MaxValue, F.ReadInteger('Experiment', Key, Edit.Value)));
  end;
begin
  if FSmoke and not (FindCmdLineSwitch('preferences-check') or FindCmdLineSwitch('-preferences-check')) then Exit;
  if SaveIt and not FPreferencesReadable then begin
    Log('Nastavení při startu nebylo dostupné; původní soubor zůstává zachován.'); Exit;
  end;
  Store := TPreferenceStore.Create(ExtractFilePath(ParamStr(0)) + 'workbench.ini'); F := Store.Ini;
  try
    if not SaveIt then FPreferencesReadable := Store.Loaded;
    if not Store.Loaded then begin
      Log('Nastavení je nedostupné; používám výchozí hodnoty. ' + Store.WarningText);
      if SaveIt then Exit;
    end;
    IntValue('Population', FPopulation); IntValue('Workers', FWorkers);
    IntValue('Generations', FGenerations); IntValue('Epochs', FEpochs);
    IntValue('Samples', FSamples); IntValue('Window', FWindow); IntValue('Hidden', FHidden);
    IntValue('Horizon', FHorizon); IntValue('Seed', FSeed);
    IntValue('ChampionPasses', FChampionPasses); IntValue('MAPeriod', FMAPeriod);
    FTopologyEditor.Preferences(F, SaveIt);
    FTopologyEditor.SetWindow(FWindow.Value);
    if SaveIt then begin
      F.WriteInteger('Experiment', 'Family', FFamily.ItemIndex);
      F.WriteInteger('Experiment', 'InputMode', FInputStyle.ItemIndex);
      WriteFourier(F,FFourierConfig);
      F.WriteInteger('Live', 'ProjectionMode', FProjectionMode.ItemIndex);
      F.WriteString('Experiment', 'Rate', RealText(FRate.Value));
      F.WriteString('Experiment', 'Mutation', RealText(FMutation.Value));
      F.WriteString('Live', 'Folder', FBridgePath.Text);
    end else begin
      FFamily.ItemIndex := Max(0, Min(5, F.ReadInteger('Experiment', 'Family', 0)));
      FInputStyle.ItemIndex := Max(0, Min(2, F.ReadInteger('Experiment', 'InputMode', 1)));
      try FFourierConfig := ReadFourier(F); except FFourierConfig := DefaultFourierConfig; end;
      FProjectionMode.ItemIndex := Max(0, Min(2, F.ReadInteger('Live', 'ProjectionMode', 0)));
      try FRate.Value := ReadReal(F.ReadString('Experiment', 'Rate', '0.003')); except FRate.Value := 0.003; end;
      try FMutation.Value := ReadReal(F.ReadString('Experiment', 'Mutation', '0.12')); except FMutation.Value := 0.12; end;
      FBridgePath.Text := F.ReadString('Live', 'Folder', FBridge.Folder);
    end;
    if SaveIt and not Store.Save then Log('Nastavení nebylo uloženo; původní soubor zachován. ' + Store.WarningText);
  finally Store.Free; end;
end;

procedure TWorkbench.SetData(D: TMarketData);
begin
  FMarket.Market := nil; FForecast.Market := nil; FTrainingChart.Market := nil;
  FTrainingChart.Inputs := nil; FTrainingChart.HasTarget := False; FTrainingChart.HasForecast := False; FLastWindowOrigin := -1;
  FreeAndNil(FRun); FreeAndNil(FModel); FData.Free; FData := D;
  FRows.Clear; FMarket.Market := FData; FMarket.Subtitle := FData.Name;
  FPrediction.A := nil; FPrediction.B := nil; FLoss.A := nil; FLoss.B := nil;
  FEquity.A := nil; FTestPlot.A := nil; FTestPlot.B := nil; FWeights.A := nil;
  FTopology.Clear; FTopologyEditor.ClearChampion;
  SetLength(FSnapshot.Scores, 0); FProgress.Position := 0;
  FModelInfo.Clear; FDataInfo.Lines.Clear;
  FDataInfo.Lines.Add(FData.Name);
  FDataInfo.Lines.Add(Format('%d svíček', [Length(FData.Bars)]));
  FDataInfo.Lines.Add(FormatDateTime('dd.mm.yyyy', FData.Bars[0].Time) + ' – ' +
    FormatDateTime('dd.mm.yyyy', FData.Bars[High(FData.Bars)].Time));
  FDataInfo.Lines.Add('');
  FDataInfo.Lines.Add(Format('Trénink:  1 – %d', [FData.TrainEnd + 1]));
  FDataInfo.Lines.Add(Format('Validace: %d – %d', [FData.TrainEnd + 2, FData.ValidationEnd + 1]));
  FDataInfo.Lines.Add(Format('Test:     %d – %d', [FData.ValidationEnd + 2, Length(FData.Bars)]));
  FDataInfo.Lines.Add(''); FDataInfo.Lines.Add('σ výnosů: ' + FormatFloat('0.000000', FData.PriceScale));
  FDataOffset.Value := 1; UpdateDataGrid(nil); RefreshScores;
  FMarket.Invalidate; FPrediction.Invalidate; FLoss.Invalidate; FTopology.Invalidate;
  FEquity.Invalidate; FTestPlot.Invalidate; FWeights.Invalidate;
  FTestInfo.Lines.Text := 'Nová data. Test je potřeba vyhodnotit znovu.';
  Log('Data: ' + FData.Fingerprint);
  FReplay := False; FReplayButton.Caption := 'Přehrát historii';
  FUpdatingSeek := True; FSeek.Max := High(FData.Bars); FSeek.Position := FSeek.Max; FUpdatingSeek := False;
  RefreshForecast(True);
end;

procedure TWorkbench.OpenData(Sender: TObject);
var Dlg: TOpenDialog; D: TMarketData;
begin
  if Busy then begin Log('Před výměnou dat zastav experiment.'); Exit; end;
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Filter := 'Tržní data (*.csv;*.hst)|*.csv;*.hst|Všechny soubory|*.*';
    Dlg.InitialDir := ExpandFileName(ExtractFilePath(ParamStr(0)) + 'data');
    if not DirectoryExists(Dlg.InitialDir) then
      Dlg.InitialDir := ExpandFileName(ExtractFilePath(ParamStr(0)) + '..' + DirectorySeparator + 'data');
    if not Dlg.Execute then Exit;
    D := TMarketData.Create;
    try
      if LowerCase(ExtractFileExt(Dlg.FileName)) = '.hst' then D.LoadHST(Dlg.FileName) else D.LoadCSV(Dlg.FileName);
      SetData(D); D := nil;
    except on E: Exception do ErrorBox(E); end;
    D.Free;
  finally Dlg.Free; end;
end;

procedure TWorkbench.DemoData(Sender: TObject);
var D: TMarketData;
begin
  if Busy then Exit;
  D := TMarketData.Create;
  try D.MakeDemo(1600, 2015); SetData(D); D := nil;
  finally D.Free; end;
  Log('Syntetická demonstrace obsahuje pravidelný signál; nedokládá predikci skutečného trhu.');
end;

procedure TWorkbench.UpdateDataGrid(Sender: TObject);
const Heads: array[0..8] of string = ('#', 'Čas', 'Open', 'High', 'Low', 'Close', 'Tick vol.', 'Spread', 'Oddíl');
var I, J, Start, Count: Integer; B: TBar; S: string;
begin
  if not Assigned(FData) then Exit;
  Start := Min(High(FData.Bars), Max(0, FDataOffset.Value - 1)); Count := Min(500, Length(FData.Bars) - Start);
  FDataGrid.RowCount := Count + 1;
  for J := 0 to 8 do FDataGrid.Cells[J, 0] := Heads[J];
  FDataGrid.ColWidths[0] := 65; FDataGrid.ColWidths[1] := 150;
  for I := 0 to Count - 1 do begin
    J := Start + I; B := FData.Bars[J];
    if J <= FData.TrainEnd then S := 'TRAIN' else if J <= FData.ValidationEnd then S := 'VALID' else S := 'TEST';
    FDataGrid.Cells[0, I + 1] := IntToStr(J + 1); FDataGrid.Cells[1, I + 1] := FormatDateTime('dd.mm.yy hh:nn', B.Time);
    FDataGrid.Cells[2, I + 1] := FormatFloat('0.00000', B.Open); FDataGrid.Cells[3, I + 1] := FormatFloat('0.00000', B.High);
    FDataGrid.Cells[4, I + 1] := FormatFloat('0.00000', B.Low); FDataGrid.Cells[5, I + 1] := FormatFloat('0.00000', B.Close);
    FDataGrid.Cells[6, I + 1] := FormatFloat('0', B.Volume); FDataGrid.Cells[7, I + 1] := FormatFloat('0', B.Spread);
    FDataGrid.Cells[8, I + 1] := S;
  end;
end;

procedure TWorkbench.StartRun(Sender: TObject);
var Config: TRunConfig;
begin
  if Busy or not Assigned(FData) then Exit;
  try
    FreeAndNil(FRun); Config := ReadConfig;
    FRun := TPopulation.Create(FData, Config);
    FreeAndNil(FModel); FRows.Clear; FLastHistory := -1; FDoneLogged := False;
    FTopology.Clear; FTopologyEditor.ClearChampion;
    FLastWindowOrigin := -1; FLastRunMessage := 0; FRun.Start;
    RefreshForecast(True);
    Log(Format('START seed=%d / populace=%d / workers=%d / generace=%d / η=%s',
      [Config.Seed, Config.Population, Config.Workers, Config.Generations, RealText(Config.Rate)]));
    Log(Format('Vstup: %s / okno %d / horizont %d / epoch na generaci %d / oken na epochu %d / plných průchodů %d',
      [InputModeName(Config.InputMode), Config.WindowSize, Config.Horizon,
       Config.EpochsPerGeneration, Config.SamplesPerEpoch, Config.ChampionPasses]));
    FPages.ActivePage := FWindowTab;
  except on E: Exception do ErrorBox(E); end;
end;

procedure TWorkbench.PauseRun(Sender: TObject);
begin if Assigned(FRun) then begin FRun.TogglePause; Log('Pauza / pokračování požadováno.'); end; end;

procedure TWorkbench.StopRun(Sender: TObject);
begin if Assigned(FRun) then begin FRun.RequestStop; Log('Zastavení požadováno; čekám na pracovní vlákna.'); end; end;

procedure TWorkbench.RefreshScores;
const Headers: array[0..13] of string = ('ID', 'Rodina', 'Historie', 'Jednotky', 'Epocha', 'Train loss', 'Valid MSE', 'Skill %', 'Stav', 'Rodič', 'η', 'Seed', 'Vrstev', 'Topologie');
var I, J: Integer; S: TScore; Values: array[0..13] of string; Shape: TGenome;
begin
  FGrid.RowCount := Max(2, Length(FSnapshot.Scores) + 1); FMiniGrid.RowCount := FGrid.RowCount;
  for J := 0 to 13 do begin FGrid.Cells[J, 0] := Headers[J]; if J < 9 then FMiniGrid.Cells[J, 0] := Headers[J]; end;
  for I := 0 to High(FSnapshot.Scores) do begin
    S := FSnapshot.Scores[I]; Values[0] := IntToStr(S.Genome.ID); Values[1] := KindName(S.Genome.Kind);
    Values[2] := IntToStr(S.Genome.WindowSize); Values[3] := IntToStr(HiddenNeuronCount(S.Genome)); Values[4] := IntToStr(S.Epoch);
    Values[5] := FormatFloat('0.00000', S.TrainLoss); Values[6] := FormatFloat('0.00000', S.Validation.MSE);
    Values[7] := FormatFloat('0.0000', S.Validation.Skill * 100); Values[8] := S.Status;
    Values[9] := IntToStr(S.Genome.ParentID); Values[10] := FormatFloat('0.00000', S.Genome.Rate); Values[11] := IntToStr(Int64(S.Genome.Seed));
    Shape := EffectiveGenome(S.Genome); Values[12] := IntToStr(Shape.LayerCount); Values[13] := TopologyText(Shape);
    for J := 0 to 13 do begin FGrid.Cells[J, I + 1] := Values[J]; if J < 9 then FMiniGrid.Cells[J, I + 1] := Values[J]; end;
  end;
  if Length(FSnapshot.Scores) = 0 then begin
    for J := 0 to 13 do FGrid.Cells[J, 1] := '';
    for J := 0 to 8 do FMiniGrid.Cells[J, 1] := '';
  end;
  FGrid.ColWidths[1] := UI(Self,110); FMiniGrid.ColWidths[1] := UI(Self,110);
  FGrid.ColWidths[8] := UI(Self,106); FMiniGrid.ColWidths[8] := UI(Self,106);
  FGrid.ColWidths[13] := UI(Self,460);
end;

procedure TWorkbench.RefreshTrainingWindow;
begin
  if not FFollowTraining.Checked or (FSnapshot.WindowOrigin < 0) then Exit;
  if (FLastWindowOrigin = FSnapshot.WindowOrigin) and (FLastWindowID = FSnapshot.WindowModelID)
    and (FTrainingChart.ForecastPrice = FSnapshot.WindowPrediction) then Exit;
  FLastWindowOrigin := FSnapshot.WindowOrigin; FLastWindowID := FSnapshot.WindowModelID;
  FTrainingChart.Market := FData; FTrainingChart.CursorIndex := FSnapshot.WindowOrigin;
  FTrainingChart.WindowLength := FSnapshot.WindowSize; FTrainingChart.Horizon := FSnapshot.WindowHorizon;
  FTrainingChart.InputMode := FSnapshot.WindowMode; FTrainingChart.Inputs := FSnapshot.WindowInputs;
  FTrainingChart.ForecastPrice := FSnapshot.WindowPrediction; FTrainingChart.TargetPrice := FSnapshot.WindowTarget;
  FTrainingChart.HasForecast := True; FTrainingChart.HasTarget := True;
  FTrainingChart.CaptionText := Format('POSUVNÉ OKNO / SÍŤ #%d / SVÍČKA %d / %s',
    [FSnapshot.WindowModelID, FSnapshot.WindowOrigin+1, FormatDateTime('dd.mm.yy hh:nn', FData.Bars[FSnapshot.WindowOrigin].Time)]);
  FTrainingChart.DetailText := InputModeName(FSnapshot.WindowMode) + ' / odhad před učebním krokem / bílý kříž: skutečný cíl / TRÉNINK';
  FTrainingChart.FutureCurve := nil; FTrainingChart.ContextLength := 0;
  if FSnapshot.WindowMode = imFourierQuality then begin
    FTrainingChart.ContextLength := FSnapshot.WindowFourier.HistoryBars;
    FTrainingChart.FutureCurve := ProjectFourier(FData,FSnapshot.WindowOrigin,FSnapshot.WindowHorizon,1,FSnapshot.WindowFourier,pmPrice);
    FTrainingChart.DetailText := Format('FT: %d svíček / kvalita NN před učením %.1f / skutečná kvalita %.1f / skóre 0–100',
      [FSnapshot.WindowFourier.HistoryBars,100*FSnapshot.WindowQuality,100*FSnapshot.WindowActualQuality]);
  end;
  FTrainingChart.Invalidate;
end;

procedure TWorkbench.RefreshPreview;
var A, B, I, N, Step: Integer; X: TVector; Y, P: Double;
begin
  if not Assigned(FModel) or not Assigned(FData) then Exit;
  Inc(FModelRevision); FCalibrationRevision := -1;
  FThresholdInfo.Caption := 'Nový model: práh lze vybrat na validační části.';
  FModel.Bounds(FData,dsValidation,A,B);
  FPrediction.TitleText := '02  /  VALIDAČNÍ PREDIKCE';
  FPrediction.Subtitle := 'Logaritmické výnosy [bp] / zmrazená nejlepší síť';
  FPrediction.LegendA := 'predikce'; FPrediction.LegendB := 'skutečnost';
  if FModel.Genome.InputMode = imFourierQuality then begin
    FPrediction.TitleText := '02  /  KVALITA FOURIEROVY PREDIKCE';
    FPrediction.Subtitle := 'Skóre 0–100 / shoda celé budoucí FT křivky s OHLC4';
    FPrediction.LegendA := 'odhad NN'; FPrediction.LegendB := 'skutečná kvalita FT';
  end;
  Step := Max(1, (B - A + 1) div 100); I := A; N := 0;
  FPrediction.A := nil; FPrediction.B := nil;
  while I <= B do begin
    FModel.Sample(FData, I, X, Y);
    P := FModel.Predict(X); SetLength(FPrediction.A, N + 1); SetLength(FPrediction.B, N + 1);
    if FModel.Genome.InputMode = imFourierQuality then begin
      FPrediction.A[N] := 100*QualityScore(P); FPrediction.B[N] := 100*QualityScore(Y);
    end else begin
      FPrediction.A[N] := FModel.OutputReturn(FData, I, P) * 10000; FPrediction.B[N] := FModel.TargetReturn(FData, I, Y) * 10000;
    end;
    Inc(N); Inc(I, Step);
  end;
  FTopology.SetGenome(FModel.Genome, '04  /  TOPOLOGIE ŠAMPIÓNA #' + IntToStr(FModel.Genome.ID));
  FTopologyEditor.SetChampion(FModel.Genome, FModel.ParameterCount);
  FWeights.A := FModel.PreviewWeights(512);
  FModelInfo.Lines.Text := Format('ŠAMPION #%d'#13#10'%s'#13#10#13#10'Generace: %d'#13#10'Rodič: %d'#13#10'Historie: %d svíček'#13#10'Neurony: %d'#13#10'Parametry: %d'#13#10'Horizont: %d'#13#10'Seed: %d',
    [FModel.Genome.ID, KindName(FModel.Genome.Kind), FModel.Genome.Generation, FModel.Genome.ParentID,
      FModel.Genome.WindowSize, HiddenNeuronCount(FModel.Genome), FModel.ParameterCount, FModel.Horizon, Int64(FModel.Genome.Seed)]);
  FModelInfo.Lines.Add(''); FModelInfo.Lines.Add(TopologyText(FModel.Genome));
  FModelInfo.Lines.Add(InputModeName(FModel.Genome.InputMode));
  FModelInfo.Lines.Add(''); FModelInfo.Lines.Add('Zdroj učení:'); FModelInfo.Lines.Add(FModel.TrainingSource);
  FModel.Sample(FData, High(FData.Bars), X, Y);
  if FModel.Genome.InputMode = imFourierQuality then begin
    FModelInfo.Lines.Add(Format('FT historie: %d / harmonických: %d',[FModel.Genome.Fourier.HistoryBars,FModel.Genome.Fourier.Harmonics]));
    FModelInfo.Lines.Add(Format('NN: kvalita FT %.2f / 100',[100*QualityScore(FModel.Predict(X))]));
    FModelInfo.Lines.Add(Format('Baseline kvality z tréninku: %.4f',[FModel.QualityBaseline]));
  end;
  P := FModel.OutputReturn(FData, High(FData.Bars), FModel.Predict(X));
  FModelInfo.Lines.Add('');
  if FModel.Genome.InputMode = imFourierQuality then FModelInfo.Lines.Add('Poslední FT predikce: ' + FormatFloat('0.00',P*10000)+' bp')
  else FModelInfo.Lines.Add('Poslední predikce: ' + FormatFloat('0.00', P * 10000) + ' bp');
  FModelInfo.Lines.Add('Odhad ceny: ' + FormatFloat('0.00000', FData.Bars[High(FData.Bars)].Close * Exp(Clamp(P, -20, 20))));
  if FModel.FullTrainingPasses > 0 then
    FModelInfo.Lines.Add(Format('Checkpoint: po %d úplných průchodech × %d vzorků',
      [FModel.FullTrainingPasses, FModel.FullTrainingSamples]))
  else FModelInfo.Lines.Add('Checkpoint bez přijatého úplného dotrénování.');
  if Assigned(FRun) and (FSnapshot.RefinePasses > 0) then begin
    FModelInfo.Lines.Add(Format('Dokončené průchody v tomto běhu: %d / %d',
      [FSnapshot.RefineCompleted, FSnapshot.RefinePasses]));
    if FSnapshot.RefineBaselineReady and (FSnapshot.RefineCompleted > 0) and
      (FSnapshot.RefineSelectedPass = 0) then
      FModelInfo.Lines.Add('Ponechán šampión před dotrénováním: žádný průchod nezlepšil validaci.');
  end;
  FPrediction.Invalidate; FTopology.Invalidate; FWeights.Invalidate;
  RefreshForecast(True);
end;

procedure TWorkbench.AdoptFourierModel;
begin
  if not Assigned(FModel) or (FModel.Genome.InputMode <> imFourierQuality) then Exit;
  FFourierConfig := FModel.Genome.Fourier; FInputStyle.ItemIndex := Ord(imFourierQuality);
  FWindow.Value := FModel.Genome.WindowSize; FHorizon.Value := FModel.Horizon;
end;

procedure TWorkbench.RefreshForecast(RecalculateHistory: Boolean);
var D: TMarketData; I, Origin, Last, First: Integer; X: TVector;
  Y, P, Raw: Double; Started, CalculationMS: QWord; SourceText: string;
  Mode: TProjectionMode; Curve: TVector; BaseMA: Double;
begin
  if not Assigned(FForecast) then Exit;
  CalculationMS := 0;
  D := FData;
  if FLiveEnabled and Assigned(FLiveData) then D := FLiveData;
  FForecast.Market := D; FForecast.HasForecast := False;
  FForecast.FutureCurve := nil; FForecast.Average := nil;
  FForecast.ContextLength := 0; FFourierQuality := 0;
  if not Assigned(D) or (Length(D.Bars) = 0) then begin PublishDetail(0); Exit; end;
  Last := High(D.Bars);
  if FLiveEnabled and Assigned(FLiveData) and not FCurrentBar.Checked then Last := FClosedCount - 1;
  FUpdatingSeek := True;
  FSeek.Max := Max(1, Last);
  if FLiveEnabled then FSeek.Position := Last;
  FSeek.Enabled := not FLiveEnabled;
  Origin := Min(Last, FSeek.Position); FUpdatingSeek := False;
  if Assigned(FStrategyDesk) then FStrategyDesk.Observe(D,Origin);
  FForecast.CursorIndex := Origin; FForecast.ShowWindow := FWindowView.Checked;
  if FLiveEnabled then SourceText := FBridge.Quote.Status else if FReplay then SourceText := 'REPLAY / HISTORIE' else SourceText := 'HISTORIE / RUČNÍ POSUV';
  if FLiveEnabled and not Assigned(FLiveData) then SourceText := 'ČEKÁM NA MT5 / ZOBRAZENA LOKÁLNÍ HISTORIE';
  FForecast.CaptionText := SourceText + '   /   ' + D.Name;
  FForecast.DetailText := 'Modrá: zpětný přepočet současným modelem. Žlutá: odhad od kurzoru do budoucna.';
  Mode := TProjectionMode(FProjectionMode.ItemIndex);
  if Mode <> pmPrice then begin
    FForecast.Average := MovingAverage(D.Bars, Origin, FMAPeriod.Value, Mode);
    FForecast.DetailText := ProjectionName(Mode, FMAPeriod.Value) +
      ' / zelená: skutečná MA / žlutá: MA z log-lineární cenové projekce / hladká interpolace';
  end;
  FForecastInfo.Caption := 'Nejprve vytrénuj nebo načti model. Kurzorem lze procházet stará data.';
  if Assigned(FModel) then begin
    FForecast.InputMode := FModel.Genome.InputMode;
    FForecast.WindowLength := FModel.Genome.WindowSize; FForecast.Horizon := FModel.Horizon;
    if FModel.Genome.InputMode = imFourierQuality then begin
      FForecast.ContextLength := FModel.Genome.Fourier.HistoryBars;
      FForecast.DetailText := 'Žlutá: úplná FT křivka OHLC4 / modrá: historické konce FT predikcí / NN hodnotí kvalitu 0–100';
      if Mode <> pmPrice then FForecast.DetailText := 'Žlutá: '+ProjectionName(Mode,FMAPeriod.Value)+' z FT křivky OHLC4 / NN hodnotí kvalitu původní FT';
    end;
    if RecalculateHistory then begin
      SetLength(FForecast.Historical, Length(D.Bars));
      if Length(FForecast.Historical) > 0 then FillChar(FForecast.Historical[0], Length(FForecast.Historical) * SizeOf(Double), 0);
      First := Max(FModel.RequiredHistory, Origin - Max(150, FModel.Genome.WindowSize + 8) - FModel.Horizon);
      for I := First to Origin - FModel.Horizon do begin
        FModel.Sample(D, I, X, Y);
        P := FModel.OutputReturn(D, I, FModel.Predict(X));
        BaseMA := 0; if I < Length(FForecast.Average) then BaseMA := FForecast.Average[I];
        if FModel.Genome.InputMode = imFourierQuality then
          Curve := ProjectFourier(D,I,FModel.Horizon,FMAPeriod.Value,FModel.Genome.Fourier,Mode,1)
        else Curve := ProjectCurve(D.Bars, I, FModel.Horizon, FMAPeriod.Value, Mode, P, BaseMA);
        if Length(Curve) > 0 then FForecast.Historical[I + FModel.Horizon] := Curve[High(Curve)];
      end;
    end;
    if Origin >= FModel.RequiredHistory then begin
      Started := GetTickCount64;
      FModel.Sample(D, Origin, X, Y);
      FForecast.Inputs := Copy(X, 0, Length(X));
      Raw := FModel.Predict(X); P := FModel.OutputReturn(D, Origin, Raw);
      FForecast.ForecastPrice := D.Bars[Origin].Close * Exp(Clamp(P, -20, 20));
      BaseMA := 0; if Origin < Length(FForecast.Average) then BaseMA := FForecast.Average[Origin];
      if FModel.Genome.InputMode = imFourierQuality then begin
        FFourierQuality := QualityScore(Raw);
        Curve := ProjectFourier(D,Origin,FModel.Horizon,FMAPeriod.Value,FModel.Genome.Fourier,Mode);
      end else Curve := ProjectCurve(D.Bars, Origin, FModel.Horizon, FMAPeriod.Value, Mode, P, BaseMA);
      FForecast.HasForecast := Length(Curve) > 0;
      if FForecast.HasForecast then begin
        if FModel.Genome.InputMode = imFourierQuality then FForecast.FutureCurve := Curve
        else FForecast.FutureCurve := SmoothCurve(Curve);
        FForecast.ForecastPrice := Curve[High(Curve)];
      end;
      CalculationMS := GetTickCount64 - Started;
      FForecastInfo.Caption := ProjectionName(Mode, FMAPeriod.Value) + ' / ' + Format('%s #%d / %s → +%d sv. / hodnota %.5f / NN %.2f bp / %d ms',
        [KindName(FModel.Genome.Kind), FModel.Genome.ID, FormatDateTime('dd.mm.yy hh:nn:ss', D.Bars[Origin].Time),
        FModel.Horizon, FForecast.ForecastPrice, P * 10000, CalculationMS]);
      if FModel.Genome.InputMode = imFourierQuality then begin
        FForecastInfo.Caption := Format('FT / %d svíček / +%d / hodnota %.5f / NN kvalita %.1f ze 100 / práh %.1f / %d ms',
          [FModel.Genome.Fourier.HistoryBars,FModel.Horizon,FForecast.ForecastPrice,100*FFourierQuality,100*FModel.Genome.Fourier.AcceptQuality,CalculationMS]);
        if FFourierQuality >= FModel.Genome.Fourier.AcceptQuality then FForecastInfo.Caption := FForecastInfo.Caption+' / PŘIJATO'
        else FForecastInfo.Caption := FForecastInfo.Caption+' / POD PRAHEM';
      end;
      if not FForecast.HasForecast then FForecastInfo.Caption := 'Pro zvolenou periodu MA není dost historie před kurzorem.';
      if FLiveEnabled and FCurrentBar.Checked and (Origin >= FClosedCount) then
        FForecastInfo.Caption := FForecastInfo.Caption + ' / PRŮBĚŽNÉ';
      if Pos('SYNTHETIC', FModel.TrainingSource) = 1 then
        FForecast.DetailText := FForecast.DetailText + '  MODEL ZE SYNTETICKÝCH DAT.';
    end else FForecastInfo.Caption := Format('Pro tento model je před kurzorem potřeba %d svíček.',[FModel.RequiredHistory]);
  end else begin FForecast.Historical := nil; FForecast.Inputs := nil; end;
  FForecast.Invalidate;
  PublishDetail(CalculationMS);
end;

procedure TWorkbench.PublishDetail(CalculationMS: QWord);
var Frame: TPredictionFrame; D: TMarketData; First, Origin: Integer;
begin
  if not Assigned(FDetail) or not FDetail.Visible then Exit;
  Frame := Default(TPredictionFrame);
  Frame.Live := FLiveEnabled;
  Frame.Status := 'HISTORIE / RUČNÍ POSUV';
  if FReplay then Frame.Status := 'REPLAY / HISTORIE';
  Frame.Horizon := 1; Frame.PeriodSeconds := 60;
  D := FForecast.Market;
  if Assigned(D) and (Length(D.Bars) > 0) then begin
    Origin := Max(0, Min(High(D.Bars), FForecast.CursorIndex));
    First := Max(0, Origin - Max(127, FForecast.WindowLength + 8));
    { Oddelene pole: dalsi tick smi zmenit posledni svicku, ne rozkresleny snimek. }
    Frame.Bars := Copy(D.Bars, First, Origin - First + 1);
    Frame.Historical := Copy(FForecast.Historical, First, Origin - First + 1);
    Frame.Average := Copy(FForecast.Average, First, Origin - First + 1);
    Frame.Price := D.Bars[Origin].Close; Frame.OriginTime := D.Bars[Origin].Time;
    Frame.Symbol := D.Name; Frame.PeriodName := 'HISTORIE';
    if Length(Frame.Symbol) > 33 then Frame.Symbol := Copy(Frame.Symbol, 1, 30) + '...';
    if Origin > 0 then Frame.PeriodSeconds := Max(1, Round((D.Bars[Origin].Time - D.Bars[Origin - 1].Time) * 86400));
  end;
  if FLiveEnabled then begin
    Frame.Symbol := FBridge.Quote.Symbol; Frame.PeriodName := FBridge.Quote.Timeframe;
    Frame.Status := FBridge.Quote.Status; Frame.Fresh := FBridge.Quote.Fresh;
    Frame.Bid := FBridge.Quote.Bid; Frame.Ask := FBridge.Quote.Ask;
    Frame.TickAge := FBridge.Quote.TickAgeSeconds;
    Frame.PeriodSeconds := Max(1, FBridge.Quote.PeriodSeconds);
    Frame.Partial := Assigned(FLiveData) and FCurrentBar.Checked and (FForecast.CursorIndex >= FClosedCount);
    if not Assigned(FLiveData) then begin
      Frame.Fresh := False; Frame.Status := 'ČEKÁM NA HISTORII MT5';
      Frame.Bars := nil; Frame.Historical := nil; Frame.Price := 0;
    end;
  end;
  Frame.ModelName := 'model není načten';
  Frame.ProjectionTitle := ProjectionName(TProjectionMode(FProjectionMode.ItemIndex), FMAPeriod.Value);
  if Assigned(FModel) and (FModel.Genome.InputMode=imPriceWindow) and (FProjectionMode.ItemIndex=0) then Frame.ProjectionTitle := 'OHLC4';
  Frame.FutureCurve := Copy(FForecast.FutureCurve, 0, Length(FForecast.FutureCurve));
  if Assigned(FModel) then begin
    Frame.ModelName := KindName(FModel.Genome.Kind) + ' #' + IntToStr(FModel.Genome.ID) +
      ' / ' + IntToStr(HiddenNeuronCount(FModel.Genome)) + ' jednotek';
    Frame.ModelKey := Frame.ModelName + '/' + IntToStr(FModel.Genome.Generation) + '/' +
      IntToStr(FModel.Genome.Seed) + '/' + IntToStr(FModelRevision) + '/' + FModel.TrainingSource;
    Frame.ModelKey := Frame.ModelKey + '/' + Frame.ProjectionTitle;
    Frame.InputMode := FModel.Genome.InputMode;
    if Frame.InputMode = imFourierQuality then begin
      Frame.Quality := FFourierQuality; Frame.QualityThreshold := FModel.Genome.Fourier.AcceptQuality;
      Frame.FourierHistory := FModel.Genome.Fourier.HistoryBars;
      Frame.ProjectionTitle := 'FT / '+Frame.ProjectionTitle;
    end;
    Frame.WindowSize := FModel.Genome.WindowSize; Frame.Horizon := FModel.Horizon;
    Frame.Synthetic := Pos('SYNTHETIC', FModel.TrainingSource) = 1;
  end;
  Frame.HasForecast := FForecast.HasForecast and (Frame.Price > 0);
  if Frame.HasForecast then begin
    Frame.Inputs := Copy(FForecast.Inputs, 0, Length(FForecast.Inputs));
    Frame.Forecast := FForecast.ForecastPrice;
    Frame.ReturnBP := Ln(Max(1e-12,Frame.Forecast) / Frame.Price) * 10000;
    if (Length(Frame.Average) > 0) and (Length(Frame.FutureCurve) > 0) then
      Frame.ReturnBP := Ln(Frame.Forecast / Frame.FutureCurve[0]) * 10000;
  end;
  Frame.CalculationMS := CalculationMS;
  FDetail.SetFrame(Frame);
end;

procedure TWorkbench.OpenPredictionDetail(Sender: TObject);
begin
  if not Assigned(FDetail) then FDetail := TPredictionDetail.Create(Self);
  FDetail.Show; RefreshForecast(False); FDetail.BringToFront;
end;

procedure TWorkbench.ForecastChanged(Sender: TObject);
begin
  if FUpdatingSeek then Exit;
  try RefreshForecast(True); except on E: Exception do ErrorBox(E); end;
end;

procedure TWorkbench.ConnectLive(Sender: TObject);
begin
  FLiveEnabled := not FLiveEnabled; FReplay := False; FReplayButton.Caption := 'Přehrát historii';
  if FLiveEnabled then begin
    FreeAndNil(FBridge); FBridge := TMT5Bridge.Create; FBridge.Folder := FBridgePath.Text;
    FForecast.Market := FData;
    FreeAndNil(FLiveData); FClosedCount := 0; FLastStreamError := '';
    FConnectButton.Caption := 'Odpojit MT5'; PollLive;
    Log('MT5: připojen lokální datový můstek ' + FBridge.Folder);
  end else begin
    FConnectButton.Caption := 'Připojit MT5'; FLiveStatus.Caption := 'HISTORIE / MT5 odpojen';
  end;
  FBridgePath.Enabled := not FLiveEnabled; RefreshForecast(True);
end;

procedure TWorkbench.Replay(Sender: TObject);
begin
  if FLiveEnabled then ConnectLive(nil);
  FReplay := not FReplay;
  if FReplay then begin
    if FSeek.Position >= FSeek.Max then begin
      FUpdatingSeek := True; FSeek.Position := Max(32, FSeek.Max - 300); FUpdatingSeek := False;
    end;
    FReplayButton.Caption := 'Zastavit přehrávání'; FLiveStatus.Caption := 'REPLAY / HISTORICKÁ DATA / 4 svíčky za sekundu';
  end else begin FReplayButton.Caption := 'Přehrát historii'; FLiveStatus.Caption := 'HISTORIE / ruční posuv'; end;
  RefreshForecast(True);
end;

procedure TWorkbench.ImportLiveHistory(Sender: TObject);
var D: TMarketData;
begin
  if Busy then begin Log('Před výměnou tréninkových dat zastav populaci.'); Exit; end;
  if not FLiveEnabled or not Assigned(FLiveData) then begin Log('Nejprve připoj MT5 s alespoň 400 uzavřenými svíčkami.'); Exit; end;
  D := TMarketData.Create;
  try
    D.LoadCSV(IncludeTrailingPathDelimiter(FBridge.Folder) + 'bars.csv');
    D.Name := FBridge.Quote.Symbol + ' / ' + FBridge.Quote.Timeframe + ' / MT5';
    SetData(D); D := nil;
    Log('Uzavřená historie MT5 zmrazena pro učení. Živý přísun pokračuje odděleně.');
  except on E: Exception do ErrorBox(E); end;
  D.Free;
end;

procedure TWorkbench.PollLive;
var D, OldData: TMarketData; HistoryChanged, Synchronized: Boolean; B: TBar;
begin
  if not FLiveEnabled then Exit;
  D := nil;
  try
    Synchronized := FBridge.Poll(D); HistoryChanged := Assigned(D);
    if HistoryChanged then begin
      OldData := FLiveData; FLiveData := D; D := nil;
      { GDI muze prekreslit okno uz pri zmene popisku. Nejdrive prepoj data. }
      FForecast.Market := FLiveData;
      FClosedCount := Length(FLiveData.Bars); OldData.Free;
    end;
    if Assigned(FLiveData) and (FClosedCount > 0) then begin
      SetLength(FLiveData.Bars, FClosedCount);
      B := FBridge.Quote.CurrentBar;
      if Synchronized and (B.Time > FLiveData.Bars[FClosedCount - 1].Time + 0.5 / 86400) and (B.Close > 0) and
        (B.Low > 0) and (B.High >= Max(B.Open, B.Close)) and (B.Low <= Min(B.Open, B.Close)) then begin
        SetLength(FLiveData.Bars, FClosedCount + 1); FLiveData.Bars[FClosedCount] := B;
      end;
    end;
    FLiveStatus.Caption := Format('%s  /  %s %s  /  BID %.5f  ASK %.5f  /  stáří ticku %.1f s',
      [FBridge.Quote.Status, FBridge.Quote.Symbol, FBridge.Quote.Timeframe,
      FBridge.Quote.Bid, FBridge.Quote.Ask, FBridge.Quote.TickAgeSeconds]);
    if FBridge.Quote.Fresh then FLiveStatus.Font.Color := $237426 else FLiveStatus.Font.Color := $286EAA;
    RefreshForecast(HistoryChanged); FLastStreamError := '';
  except on E: Exception do begin
    if E.Message <> FLastStreamError then Log('MT5: ' + E.Message);
    FLastStreamError := E.Message; FLiveStatus.Caption := 'CHYBA MŮSTKU / ' + E.Message;
    FBridge.Quote.Fresh := False; FBridge.Quote.Status := 'CHYBA MŮSTKU';
    PublishDetail(0);
  end; end;
  D.Free;
end;

procedure TWorkbench.Tick(Sender: TObject);
var M: TNeuralNet; OutFile: string;
begin
  if FClosing then Exit;
  if FOpenDetailPending then begin FOpenDetailPending := False; OpenPredictionDetail(nil); end;
  if FOpenStrategyPending then begin
    FOpenStrategyPending := False; OpenStrategy(nil);
    if CommandValue('strategy-config')<>'' then FStrategyDesk.OpenConfiguration(CommandValue('strategy-config'));
    if CommandValue('strategy')<>'' then FStrategyDesk.OpenCandidate(CommandValue('strategy'));
  end;
  if Assigned(FDetail) then FDetail.RefreshClock;
  if FSmoke and FLiveEnabled then FBridge.RequestHistoryReload;
  PollLive;
  if FReplay then begin
    if FSeek.Position < FSeek.Max then FSeek.Position := FSeek.Position + 1 else Replay(nil);
  end;
  if FSmoke and not FSmokeStarted then begin
    FSmokeStarted := True; FPopulation.Value := 4; FWorkers.Value := 2;
    FGenerations.Value := 2; FEpochs.Value := 2; FSamples.Value := 32;
    FTopologyEditor.ConfigureSmoke(FindCmdLineSwitch('gpu-topology') or FindCmdLineSwitch('-gpu-topology'));
    FWindow.Value := 8; FHidden.Value := 4; FChampionPasses.Value := 1;
    if FindCmdLineSwitch('fourier-smoke') or FindCmdLineSwitch('-fourier-smoke') then begin
      FInputStyle.ItemIndex := Ord(imFourierQuality); FFourierConfig.HistoryBars := 128;
      FFourierConfig.Harmonics := 4; FHorizon.Value := 10;
    end;
    StartRun(nil);
  end;
  FStartButton.Enabled := not Busy; FPauseButton.Enabled := Busy; FStopButton.Enabled := Busy;
  FFamily.Parent.Enabled := not Busy;
  FFamily.Enabled := not FTopologyEditor.UsesCustom; FHidden.Enabled := not FTopologyEditor.UsesCustom;
  FTopologyEditor.SetLocked(Busy); FTopologyEditor.SetWindow(FWindow.Value);
  FTopologyEditor.SetInputMode(TInputMode(FInputStyle.ItemIndex));
  if not Assigned(FRun) then begin
    if Assigned(FData) then begin
      FStatus.SimpleText := 'Připraven  |  ' + FData.Fingerprint + '  |  ' + InputModeName(TInputMode(FInputStyle.ItemIndex));
      if Assigned(FModel) then FStatus.SimpleText := FStatus.SimpleText + ' / ' + KindName(FModel.Genome.Kind);
    end;
    Exit;
  end;
  FSnapshot := FRun.Snapshot; RefreshScores; RefreshTrainingWindow;
  while FLastRunMessage < Length(FSnapshot.Messages) do begin
    FLog.Lines.Add(FSnapshot.Messages[FLastRunMessage]); Inc(FLastRunMessage);
  end;
  if FSnapshot.Paused then FPauseButton.Caption := '► Pokračovat' else FPauseButton.Caption := 'Ⅱ Pauza';
  FProgress.Max := Max(1, FSnapshot.TotalJobs); FProgress.Position := FSnapshot.CompletedJobs;
  FStatus.SimpleText := Format('%s  |  generace %d  |  epochy %d/%d  |  validační skill %.4f %%',
    [FSnapshot.MessageText, FSnapshot.Generation, FSnapshot.CompletedJobs, FSnapshot.TotalJobs, FSnapshot.ChampionMetrics.Skill * 100]);
  if FSnapshot.Refining then begin
    FProgress.Max := Max(1, FSnapshot.RefineTotal); FProgress.Position := FSnapshot.RefineSamples;
    FStatus.SimpleText := Format('Šampión / plný průchod %d/%d / vzorky %d/%d / validace %d vzorků',
      [FSnapshot.RefinePass, FSnapshot.RefinePasses, FSnapshot.RefineSamples, FSnapshot.RefineTotal, FSnapshot.ChampionMetrics.Count]);
  end;
  if Length(FSnapshot.LossHistory) <> FLastHistory then begin
    FLoss.LegendA := 'Trénink: ½ MSE ve výstupní škále sítě';
    FLoss.LegendB := 'Validace: MSE log-výnosu / σ²';
    if FSnapshot.Champion.InputMode = imFourierQuality then begin
      FLoss.LegendA := 'Trénink: ½ MSE logitu kvality FT'; FLoss.LegendB := 'Validace: MSE kvality FT [0–1]';
    end;
    FLastHistory := Length(FSnapshot.LossHistory);
    FLoss.A := FSnapshot.LossHistory; FLoss.B := FSnapshot.ValidationHistory; FLoss.Invalidate;
    M := FRun.ChampionCopy;
    if Assigned(M) then begin FreeAndNil(FModel); FModel := M; RefreshPreview; end;
  end;
  if FSnapshot.Finished and not FDoneLogged then begin
    FDoneLogged := True; Log(FSnapshot.MessageText);
    if FSnapshot.ErrorText <> '' then Log('CHYBA: ' + FSnapshot.ErrorText);
    if Assigned(FModel) and (FSnapshot.ChampionMetrics.Count > 0) then
      Log(Format('Šampion #%d %s / validace MSE %.8f / baseline %.8f / skill %.4f %% / %d oken',
        [FModel.Genome.ID, KindName(FModel.Genome.Kind), FSnapshot.ChampionMetrics.MSE,
         FSnapshot.ChampionMetrics.BaselineMSE, FSnapshot.ChampionMetrics.Skill * 100, FSnapshot.ChampionMetrics.Count]));
    Log(Format('Souhrn: %d min %d s / učebních oken %d / oken v dokončených validacích %d',
      [Int64(FSnapshot.ElapsedMS div 60000), Int64(FSnapshot.ElapsedMS div 1000 mod 60),
       Int64(FSnapshot.TrainingWindows), Int64(FSnapshot.ValidationWindows)]));
    if FSnapshot.RefinePasses > 0 then begin
      if FSnapshot.RefineBaselineReady then
        Log(Format('Úplné dotrénování: dokončeno %d/%d průchodů / vybrán %d (0 = původní šampión) / MSE před %.8f → po %.8f',
          [FSnapshot.RefineCompleted, FSnapshot.RefinePasses, FSnapshot.RefineSelectedPass,
           FSnapshot.RefineBaselineMSE, FSnapshot.ChampionMetrics.MSE]))
      else Log('Výchozí validace dotrénování nebyla dokončena; původní checkpoint zachován.');
    end;
    if FSmoke then begin
      CalibrateThreshold(nil); TestModel(nil);
      OutFile := ExtractFilePath(ParamStr(0)) + 'smoke-results.txt';
      FLog.Lines.Add('SMOKE model=' + BoolToStr(Assigned(FModel), True) + ' rows=' + IntToStr(FRows.Count));
      if Assigned(FDetail) and FDetail.Visible then begin
        FDetail.Update;
        FLog.Lines.Add('SMOKE floating prediction window rendered');
      end;
      if Assigned(FModel) then begin
        FModel.Save(ExtractFilePath(ParamStr(0)) + 'smoke-model.rnn');
        OpenTopology(nil); FTopologyEditor.View.Repaint;
        FLog.Lines.Add('SMOKE topology: ' + TopologyText(FModel.Genome));
        FLog.Lines.Add(Format('SMOKE topology layers=%d units=%d parameters=%d model_parameters=%d',
          [FTopologyEditor.View.Graph.Genome.LayerCount,FTopologyEditor.View.Graph.UnitCount,
           FTopologyEditor.View.Graph.ParameterCount,FModel.ParameterCount]));
      end;
      FLog.Lines.SaveToFile(OutFile); FRows.SaveToFile(ExtractFilePath(ParamStr(0)) + 'smoke-holdout.csv');
      Application.Terminate;
    end;
  end;
end;

procedure TWorkbench.SaveModel(Sender: TObject);
var Dlg: TSaveDialog;
begin
  if not Assigned(FModel) then begin Log('Nejprve vytrénuj nebo načti síť.'); Exit; end;
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Filter := 'Remind neural network (*.rnn)|*.rnn'; Dlg.DefaultExt := 'rnn';
    Dlg.FileName := Format('remind-%s-%d.rnn', [KindName(FModel.Genome.Kind), FModel.Genome.ID]);
    Dlg.Options := Dlg.Options + [ofOverwritePrompt];
    if Dlg.Execute then try
      FModel.Save(Dlg.FileName);
      Log('Síť uložena: ' + Dlg.FileName);
    except on E: Exception do ErrorBox(E); end;
  finally Dlg.Free; end;
end;

procedure TWorkbench.LoadModel(Sender: TObject);
var Dlg: TOpenDialog; M: TNeuralNet;
begin
  if Busy then Exit;
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Filter := 'Remind neural network (*.rnn)|*.rnn';
    if Dlg.Execute then try
      M := TNeuralNet.Load(Dlg.FileName); FreeAndNil(FRun); FreeAndNil(FModel); FModel := M;
      FRows.Clear; AdoptFourierModel; RefreshPreview; Log('Načten model: ' + Dlg.FileName);
    except on E: Exception do ErrorBox(E); end;
  finally Dlg.Free; end;
end;

function TWorkbench.CalibratedThreshold: Boolean;
begin
  Result := Assigned(FModel) and Assigned(FData) and (FCalibrationRevision=FModelRevision) and
    (FCalibrationSource=FData.Fingerprint) and (Abs(FCalibration.CostBps-FCost.Value)<1e-8) and
    (Abs(FCalibration.ThresholdBps-FThreshold.Value)<1e-8);
end;

procedure TWorkbench.CalibrateThreshold(Sender: TObject);
begin
  if Busy or not Assigned(FModel) or not Assigned(FData) then begin
    Log('Výběr prahu potřebuje dokončený experiment nebo načtený model.'); Exit;
  end;
  Screen.Cursor := crHourGlass;
  try
    try
      FCalibration := SelectValidationThreshold(FModel,FData,FCost.Value);
      FThreshold.Value := FCalibration.ThresholdBps;
      FCalibrationRevision := FModelRevision; FCalibrationSource := FData.Fingerprint;
      FThresholdInfo.Caption := Format('VALIDACE: práh %.1f bp / %d možností / změna %.2f %% / %d obchodů',
        [FCalibration.ThresholdBps,FCalibration.Candidates,FCalibration.ValidationNetPercent,FCalibration.Trades]);
      Log(FThresholdInfo.Caption);
      Log('Práh vybrán bez testovacích dat. Validace se používá také při výběru sítě.');
      FPages.ActivePage := FTestTab;
    except on E: Exception do ErrorBox(E); end;
  finally Screen.Cursor := crDefault; end;
end;

procedure TWorkbench.TestModel(Sender: TObject);
begin
  if Busy then begin Log('Test je dostupný po dokončení nebo zastavení experimentu.'); Exit; end;
  if not Assigned(FModel) then begin Log('Pro test chybí vytrénovaný model.'); Exit; end;
  try
    Screen.Cursor := crHourGlass;
    FReport := RunHoldout(FModel, FData, FCost.Value, FThreshold.Value, FRows);
    FEquity.A := FReport.Equity; FTestPlot.A := FReport.Predicted; FTestPlot.B := FReport.Actual;
    FEquity.Invalidate; FTestPlot.Invalidate;
    FTestInfo.Lines.Text := Format('TEST / POSLEDNÍCH 20 %%'#13#10#13#10'MSE:           %.6f'#13#10'Baseline MSE:  %.6f'#13#10'Skill:         %.2f %%'#13#10'Přesnost směru: %.2f %%'#13#10'Vzorky:        %d'#13#10#13#10'Obchody:       %d'#13#10'Čistá změna:   %.2f %%'#13#10'Max. propad:   %.2f %%'#13#10'Náklady:       %.1f bp'#13#10'Práh navíc:    %.1f bp',
      [FReport.Metrics.MSE, FReport.Metrics.BaselineMSE, FReport.Metrics.Skill * 100,
      FReport.Metrics.DirectionAccuracy * 100, FReport.Metrics.Count, FReport.Trades,
      FReport.NetPercent, FReport.MaxDrawdown, FReport.CostBps, FReport.ThresholdBps]);
    FTestInfo.Lines.Add('');
    if CalibratedThreshold then begin
      FTestInfo.Lines.Add('Práh: pevná volba z VALIDACE.');
      FTestInfo.Lines.Add('Validace zároveň vybírá síť.');
    end else begin
      FTestInfo.Lines.Add('Práh: ruční nastavení.');
      FTestInfo.Lines.Add('Opakované ladění podle testu ruší jeho nezávislost.');
    end;
    FTestInfo.Lines.Add(''); FTestInfo.Lines.Add('Bez páky. Vstup na dalším open.');
    FTestInfo.Lines.Add('Pozice se nepřekrývají.');
    FTestInfo.Lines.Add('Baseline: nulový výnos / poslední cena.');
    if FModel.Genome.InputMode = imFourierQuality then begin
      FTestInfo.Text := StringReplace(FTestInfo.Text,'Přesnost směru:','Klasifikace FT:',[rfReplaceAll]);
      FTestInfo.Text := StringReplace(FTestInfo.Text,'Baseline: nulový výnos / poslední cena.',
        'Baseline: průměr kvality FT z TRÉNINKU. MSE a skill hodnotí kvalitu 0–1.',[rfReplaceAll]);
      FTestInfo.Lines.Add(Format('Obchody: směr FT, jen NN kvalita >= %.1f / 100.',[100*FModel.Genome.Fourier.AcceptQuality]));
      FTestPlot.Subtitle := 'FT / skutečná změna OHLC4 [bp]; NN samostatně hodnotí kvalitu celé křivky';
    end;
    FTestInfo.Lines.Add(''); FTestInfo.Lines.Add('Zdroj dat: ' + FData.Name);
    if Pos('SYNTHETIC', FData.Name) = 1 then FTestInfo.Lines.Add('SYNTETICKÁ DEMONSTRACE.');
    if FModel.TrainingSource <> FData.Fingerprint then FTestInfo.Lines.Add('Jiný soubor než při učení; oddíly nejsou důkazem nezávislosti vůči původní historii.');
    FPages.ActivePage := FTestTab;
    Log(Format('TEST: skill %.2f %% / změna %.2f %% / obchody %d',
      [FReport.Metrics.Skill * 100, FReport.NetPercent, FReport.Trades]));
  except on E: Exception do ErrorBox(E); end;
  Screen.Cursor := crDefault;
end;

procedure TWorkbench.ExportIndicator(Sender: TObject);
var Dlg: TSaveDialog;
begin
  if not Assigned(FModel) then begin Log('Nejprve vytrénuj nebo načti šampióna.'); Exit; end;
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Filter := 'MetaTrader 5 indikátor (*.mq5)|*.mq5'; Dlg.DefaultExt := 'mq5';
    Dlg.FileName := Format('NeuralMt4Chart_Champion_%d.mq5', [FModel.Genome.ID]);
    Dlg.Options := Dlg.Options + [ofOverwritePrompt];
    if Dlg.Execute then begin
      ExportMT5(FModel, Dlg.FileName, TProjectionMode(FProjectionMode.ItemIndex), FMAPeriod.Value);
      Log('Indikátor MT5 uložen: ' + Dlg.FileName + ' / vložená topologie a váhy; kompilace F7 v MetaEditoru.');
    end;
  except on E: Exception do ErrorBox(E); end;
  Dlg.Free;
end;

procedure TWorkbench.ExportReport(Sender: TObject);
var Dlg: TSaveDialog;
begin
  if FRows.Count < 2 then begin Log('Nejprve vyhodnoť testovací období.'); Exit; end;
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Filter := 'CSV (*.csv)|*.csv'; Dlg.DefaultExt := 'csv'; Dlg.FileName := 'remind-holdout.csv';
    Dlg.Options := Dlg.Options + [ofOverwritePrompt];
    if Dlg.Execute then try FRows.SaveToFile(Dlg.FileName); Log('CSV: ' + Dlg.FileName);
    except on E: Exception do ErrorBox(E); end;
  finally Dlg.Free; end;
end;

procedure TWorkbench.ExportScores(Sender: TObject);
var Dlg: TSaveDialog; Rows: TStringList; I: Integer; S: TScore;
begin
  Dlg := TSaveDialog.Create(Self); Rows := TStringList.Create;
  try
    Dlg.Filter := 'CSV (*.csv)|*.csv'; Dlg.DefaultExt := 'csv'; Dlg.FileName := 'remind-population.csv';
    Dlg.Options := Dlg.Options + [ofOverwritePrompt];
    if not Dlg.Execute then Exit;
    Rows.Add('id;parent;generation;kind;lookback;hidden;seed;learning_rate;epoch;train_loss;validation_mse;validation_skill;topology');
    for I := 0 to High(FSnapshot.Scores) do begin
      S := FSnapshot.Scores[I]; Rows.Add(Format('%d;%d;%d;%s;%d;%d;%d;%s;%d;%s;%s;%s;%s',
        [S.Genome.ID, S.Genome.ParentID, S.Genome.Generation, KindName(S.Genome.Kind), S.Genome.WindowSize,
        HiddenNeuronCount(S.Genome), Int64(S.Genome.Seed), RealText(S.Genome.Rate), S.Epoch, RealText(S.TrainLoss),
        RealText(S.Validation.MSE), RealText(S.Validation.Skill),TopologyText(S.Genome)]));
    end;
    try Rows.SaveToFile(Dlg.FileName); Log('Populace exportována: ' + Dlg.FileName);
    except on E: Exception do ErrorBox(E); end;
  finally Rows.Free; Dlg.Free; end;
end;

procedure TWorkbench.ExportLog(Sender: TObject);
var Dlg: TSaveDialog;
begin
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Filter := 'Text (*.txt)|*.txt'; Dlg.DefaultExt := 'txt'; Dlg.FileName := 'remind-experiment.txt';
    Dlg.Options := Dlg.Options + [ofOverwritePrompt];
    if Dlg.Execute then try FLog.Lines.SaveToFile(Dlg.FileName);
    except on E: Exception do ErrorBox(E); end;
  finally Dlg.Free; end;
end;

procedure TWorkbench.About(Sender: TObject);
begin
  MessageDlg('NN-Remind / remind.cz', 'Tomáš Bělák / remind.cz'#13#10+
    'Experimentální laboratoř predikce časových řad.'#13#10#13#10+
    'BPN: dopředná tanh síť, gradientní backpropagation.'#13#10+
    'Elman RNN a GRU: zpětné šíření přes celé vstupní okno.'#13#10+
    'CPU: SGD + momentum. Rozšíření GPU LSTM: MQL5GPULibrary_LSTM.'#13#10+
    'Genetika: elitismus, křížení kompatibilních sítí, mutace vah a topologie.'#13#10#13#10+
    'Trénink / validace / test: 60 / 20 / 20 %, chronologicky.'#13#10+
    'Skill = 1 − MSE sítě / MSE nulového výnosu.'#13#10+
    'Opakované ladění podle testu z něj dělá další validaci.'#13#10#13#10+
    'Metodika a sestavení: docs/README.txt.', mtInformation, [mbOK], 0);
end;

procedure TWorkbench.ExitApp(Sender: TObject);
begin Close; end;

procedure TWorkbench.Closing(Sender: TObject; var CanClose: Boolean);
begin
  FClosing := True;
  if Assigned(FRun) then FRun.RequestStop;
  try Preferences(True); except on E: Exception do Log('Nastavení se nepodařilo uložit: ' + E.Message); end;
  CanClose := True;
end;

end.
