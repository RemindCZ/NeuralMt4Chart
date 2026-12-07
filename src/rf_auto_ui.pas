unit rf_auto_ui;
{$mode objfpc}{$H+}{$codepage utf8}
interface
uses Classes, SysUtils, Math, IniFiles, Forms, Controls, Graphics, StdCtrls, ExtCtrls,
  ComCtrls, Spin, Dialogs, rf_types, rf_data, rf_network, rf_fourier,
  rf_strategy, rf_autopilot, rf_walkforward, rf_charts, rf_projection, rf_ui, rf_mt5;
type
  TStrategyDesk = class(TForm)
  private
    FRun: TAutoTrainer;
    FWalk: TWalkForwardTrainer;
    FWalkConfig: TWalkConfig;
    FWalkEnabled: TCheckBox;
    FConfig: TAutoConfig;
    FCandidate: TStrategyCandidate;
    FData: TMarketData;
    FTimer: TTimer;
    FSource, FDirectory, FSeedChampion: TEdit;
    FWindow,FHorizon,FHistory,FHarmonics,FPopulation,FWorkers,FGenerations,FEpochs,FStride: TSpinEdit;
    FCost,FStress,FRisk,FDD,FDistance: TFloatSpinEdit;
    FStatus,FSignal: TLabel;
    FMemo: TMemo;
    FChart: TForecastChart;
    FSettings: TPanel;
    FProgress: TProgressBar;
    FLastMessage: string;
    procedure ReadControls;
    procedure WriteControls;
    procedure BrowseData(Sender: TObject);
    procedure BrowseDirectory(Sender: TObject);
    procedure LoadConfiguration(Sender: TObject);
    procedure SaveConfiguration(Sender: TObject);
    procedure StartTraining(Sender: TObject);
    procedure PauseTraining(Sender: TObject);
    procedure StopTraining(Sender: TObject);
    procedure Tick(Sender: TObject);
    procedure LoadChampion(Sender: TObject);
    procedure Preview(Sender: TObject);
    procedure ToggleSettings(Sender: TObject);
    procedure ExportIndicator(Sender: TObject);
    procedure BrowseSeed(Sender: TObject);
    procedure FinalizeRun(Sender: TObject);
    procedure HideDesk(Sender: TObject; var CloseAction: TCloseAction);
    procedure ShowError(E: Exception);
    procedure EditWalkSettings(Sender: TObject);
    function Busy: Boolean;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetSource(const Source: string);
    procedure OpenConfiguration(const FileName: string);
    procedure OpenCandidate(const Directory: string);
    procedure Observe(Data: TMarketData; Origin: Integer);
  end;
implementation

constructor TStrategyDesk.Create(AOwner: TComponent);
var SettingsPanel,Buttons,Bottom: TPanel; Pages: TPageControl; Page: TTabSheet;
  procedure LabelAt(const Text: string; X,Y: Integer);
  var L: TLabel;
  begin L := TLabel.Create(Self); L.Parent := SettingsPanel; L.Caption := Text; L.SetBounds(X,Y,150,18); end;
  function EditAt(X,Y,W: Integer): TEdit;
  begin Result := TEdit.Create(Self); Result.Parent := SettingsPanel; Result.SetBounds(X,Y,W,24); end;
  function IntAt(const Text: string; X,Y,Lo,Hi: Integer): TSpinEdit;
  begin
    LabelAt(Text,X,Y); Result := TSpinEdit.Create(Self); Result.Parent := SettingsPanel;
    Result.SetBounds(X,Y+20,110,24); Result.MinValue := Lo; Result.MaxValue := Hi;
  end;
  function FloatAt(const Text: string; X,Y: Integer; Lo,Hi: Double): TFloatSpinEdit;
  begin
    LabelAt(Text,X,Y); Result := TFloatSpinEdit.Create(Self); Result.Parent := SettingsPanel;
    Result.SetBounds(X,Y+20,110,24); Result.MinValue := Lo; Result.MaxValue := Hi; Result.DecimalPlaces := 2; Result.Increment := 0.1;
  end;
  procedure Button(const Text: string; X,Y,W: Integer; ParentControl: TWinControl; Handler: TNotifyEvent);
  var B: TButton;
  begin B := TButton.Create(Self); B.Parent := ParentControl; B.Caption := Text; B.SetBounds(X,Y,W,26); B.OnClick := Handler; end;
begin
  inherited CreateNew(AOwner); Caption := 'NeuralMt4Chart | Autonomní strategie / remind.cz';
  Position := poScreenCenter; SetBounds(100,100,1100,760); Font.Name := 'Tahoma'; Font.Size := 9;
  Constraints.MinWidth := 1100; Constraints.MinHeight := 760; OnClose := @HideDesk;
  FConfig := DefaultAutoConfig;
  FConfig.Directory := ExpandFileName(ExtractFilePath(ParamStr(0))+'runs'+PathDelim+FormatDateTime('yyyymmdd-hhnnss',Now));
  SettingsPanel := TPanel.Create(Self); SettingsPanel.Parent := Self; SettingsPanel.Align := alTop; SettingsPanel.Height := 310; SettingsPanel.BevelOuter := bvNone;
  FSettings := SettingsPanel;
  LabelAt('Tržní data CSV',12,10); FSource := EditAt(12,30,920); Button('Otevřít…',940,30,130,SettingsPanel,@BrowseData);
  LabelAt('Adresář běhu / checkpointy',12,64); FDirectory := EditAt(12,84,920); Button('Adresář…',940,84,130,SettingsPanel,@BrowseDirectory);
  FWindow := IntAt('Okno NN',12,120,4,128); FHorizon := IntAt('Horizont',130,120,1,256);
  FHistory := IntAt('Historie FT',248,120,32,32768); FHarmonics := IntAt('Harmonické',366,120,1,200);
  FPopulation := IntAt('Populace',484,120,2,32); FWorkers := IntAt('Vlákna',602,120,1,16);
  FGenerations := IntAt('Generace',720,120,1,10000); FEpochs := IntAt('Průchody/gen.',838,120,1,50);
  FStride := IntAt('Krok oken',956,120,1,1024);
  FCost := FloatAt('Náklady [bp]',12,180,0,100); FStress := FloatAt('Zátěž [bp]',130,180,0,200);
  FRisk := FloatAt('Riziko na SL [%]',248,180,0.01,2); FDD := FloatAt('Max. DD [%]',366,180,0.1,50);
  FDistance := FloatAt('Násobek TP/SL',484,180,0.5,8);
  LabelAt('Standardní dělení 40/20/20/20 nebo průběžná časová okna',602,187);
  LabelAt('18 variant TP/SL + bez pozice. Expozice nejvýše 1×.',602,211);
  LabelAt('Pokračovat ze šampióna na nových datech (prázdné = nová populace)',12,248);
  FSeedChampion := EditAt(12,270,920); Button('Šampión…',940,270,130,SettingsPanel,@BrowseSeed);
  Buttons := TPanel.Create(Self); Buttons.Parent := Self; Buttons.Align := alTop; Buttons.Height := 70; Buttons.BevelOuter := bvNone;
  Button('Spustit / obnovit',12,5,145,Buttons,@StartTraining); Button('Pauza',164,5,80,Buttons,@PauseTraining);
  Button('Stop',252,5,80,Buttons,@StopTraining); Button('Načíst nastavení…',344,5,145,Buttons,@LoadConfiguration);
  Button('Uložit nastavení…',496,5,145,Buttons,@SaveConfiguration); Button('Načíst šampióna…',648,5,150,Buttons,@LoadChampion);
  Button('Náhled posledních dat',806,5,180,Buttons,@Preview);
  Button('Export MT5 / TP-SL…',12,37,180,Buttons,@ExportIndicator);
  Button('Uzamknout hledání / závěrečný test',200,37,270,Buttons,@FinalizeRun);
  Button('Tréninkové parametry',480,37,170,Buttons,@ToggleSettings);
  FWalkConfig := DefaultWalkConfig;
  FWalkEnabled := TCheckBox.Create(Self); FWalkEnabled.Parent := Buttons;
  FWalkEnabled.Caption := 'Průběžná časová okna'; FWalkEnabled.SetBounds(660,40,210,25);
  Button('Nastavit okna…',880,37,150,Buttons,@EditWalkSettings);
  Bottom := TPanel.Create(Self); Bottom.Parent := Self; Bottom.Align := alBottom; Bottom.Height := 55; Bottom.BevelOuter := bvNone;
  FStatus := TLabel.Create(Self); FStatus.Parent := Bottom; FStatus.Align := alClient; FStatus.WordWrap := True;
  FStatus.Caption := 'Připraveno. Zavření tohoto okna jej skryje; trénink pokračuje do ukončení aplikace.';
  FProgress := TProgressBar.Create(Self); FProgress.Parent := Bottom; FProgress.Align := alBottom; FProgress.Height := 12;
  Pages := TPageControl.Create(Self); Pages.Parent := Self; Pages.Align := alClient;
  Page := TTabSheet.Create(Self); Page.PageControl := Pages; Page.Caption := 'Vývoj populace';
  FMemo := TMemo.Create(Self); FMemo.Parent := Page; FMemo.Align := alClient;
  FMemo.ReadOnly := True; FMemo.ScrollBars := ssBoth; FMemo.WordWrap := False; FMemo.Font.Name := 'Consolas';
  Page := TTabSheet.Create(Self); Page.PageControl := Pages; Page.Caption := 'FT / kvalita / TP-SL';
  FSignal := TLabel.Create(Self); FSignal.Parent := Page; FSignal.Align := alTop; FSignal.AutoSize := False;
  FSignal.Height := 72; FSignal.WordWrap := True; FSignal.Caption := 'Načti šampióna pro návrh TP/SL.';
  FChart := TForecastChart.Create(Self); FChart.Parent := Page; FChart.Align := alClient;
  FChart.CaptionText := 'FT / NEURAL STRATEGY';
  FTimer := TTimer.Create(Self); FTimer.Interval := 500; FTimer.OnTimer := @Tick;
  WriteControls; ScaleDesktopForm(Self,Screen.PixelsPerInch);
  if ClientHeight<UI(Self,710) then FSettings.Visible := False;
end;

destructor TStrategyDesk.Destroy;
begin
  FTimer.Enabled := False; FWalk.Free; FRun.Free; FChart.Market := nil; FData.Free; FCandidate.Free; inherited Destroy;
end;

procedure TStrategyDesk.HideDesk(Sender: TObject; var CloseAction: TCloseAction);
begin CloseAction := caHide; end;

procedure TStrategyDesk.ToggleSettings(Sender: TObject);
begin FSettings.Visible := not FSettings.Visible; end;

procedure TStrategyDesk.ShowError(E: Exception);
begin MessageDlg('NN-Remind',E.Message,mtError,[mbOK],0); end;

procedure TStrategyDesk.SetSource(const Source: string);
begin if (FSource.Text='') and FileExists(Source) then FSource.Text := Source; end;

procedure TStrategyDesk.ReadControls;
begin
  FConfig.SourceFile := FSource.Text; FConfig.Directory := FDirectory.Text;
  FConfig.SeedChampion := FSeedChampion.Text;
  FConfig.WindowSize := FWindow.Value; FConfig.Horizon := FHorizon.Value;
  FConfig.Fourier.HistoryBars := FHistory.Value; FConfig.Fourier.Harmonics := FHarmonics.Value; FConfig.Fourier.WindowMultiplier := 0;
  FConfig.Population := FPopulation.Value; FConfig.Workers := FWorkers.Value; FConfig.Generations := FGenerations.Value;
  FConfig.Epochs := FEpochs.Value; FConfig.Stride := FStride.Value;
  FConfig.Policy.CostBps := FCost.Value; FConfig.Policy.StressCostBps := FStress.Value;
  FConfig.Policy.RiskFraction := FRisk.Value/100; FConfig.MaximumDrawdown := FDD.Value;
  FConfig.Policy.DistanceScale := FDistance.Value;
  FConfig.EvaluateFinalTest := False; ValidateAutoConfig(FConfig);
end;

procedure TStrategyDesk.WriteControls;
begin
  FSource.Text := FConfig.SourceFile; FDirectory.Text := FConfig.Directory;
  FSeedChampion.Text := FConfig.SeedChampion;
  FWindow.Value := FConfig.WindowSize; FHorizon.Value := FConfig.Horizon;
  FHistory.Value := FConfig.Fourier.HistoryBars; FHarmonics.Value := FConfig.Fourier.Harmonics;
  FPopulation.Value := FConfig.Population; FWorkers.Value := FConfig.Workers; FGenerations.Value := FConfig.Generations;
  FEpochs.Value := FConfig.Epochs; FStride.Value := FConfig.Stride;
  FCost.Value := FConfig.Policy.CostBps; FStress.Value := FConfig.Policy.StressCostBps;
  FRisk.Value := FConfig.Policy.RiskFraction*100; FDD.Value := FConfig.MaximumDrawdown;
  FDistance.Value := FConfig.Policy.DistanceScale;
end;

procedure TStrategyDesk.BrowseData(Sender: TObject);
var D: TOpenDialog;
begin D := TOpenDialog.Create(Self); try D.Filter := 'CSV|*.csv'; if D.Execute then FSource.Text := D.FileName; finally D.Free; end; end;

procedure TStrategyDesk.BrowseDirectory(Sender: TObject);
var D: TSelectDirectoryDialog;
begin D := TSelectDirectoryDialog.Create(Self); try if D.Execute then FDirectory.Text := D.FileName; finally D.Free; end; end;

procedure TStrategyDesk.BrowseSeed(Sender: TObject);
var D: TOpenDialog;
begin
  D:=TOpenDialog.Create(Self);
  try D.Filter:='Původní šampión strategie|candidate.ini';
    if D.Execute then FSeedChampion.Text:=ExcludeTrailingPathDelimiter(ExtractFilePath(D.FileName));
  finally D.Free; end;
end;

procedure TStrategyDesk.FinalizeRun(Sender: TObject);
var State: TMemIniFile;
begin
  try
    if FWalkEnabled.Checked then raise Exception.Create('Časová okna uzamykají každého vítěze před následujícím obdobím automaticky.');
    if Busy then raise Exception.Create('Nejprve dokonči nebo zastav hledání.');
    ReadControls;
    State:=TMemIniFile.Create(IncludeTrailingPathDelimiter(FConfig.Directory)+'state.ini');
    try FConfig.Generations:=State.ReadInteger('State','Generation',0); finally State.Free; end;
    if FConfig.Generations<1 then raise Exception.Create('Není uložen dokončený běh.');
    FConfig.EvaluateFinalTest:=True; FreeAndNil(FRun);
    FRun:=TAutoTrainer.Create(FConfig); FRun.Start; FLastMessage:='';
  except on E:Exception do ShowError(E); end;
end;

procedure TStrategyDesk.LoadConfiguration(Sender: TObject);
var D: TOpenDialog;
begin
  D := TOpenDialog.Create(Self);
  try D.Filter := 'Nastavení autonomního běhu|*.ini'; if D.Execute then
    try OpenConfiguration(D.FileName); except on E:Exception do ShowError(E); end;
  finally D.Free; end;
end;

procedure TStrategyDesk.OpenConfiguration(const FileName: string);
var F: TMemIniFile;
begin
  if Busy then raise Exception.Create('Nejprve zastav běžící učení.');
  F := TMemIniFile.Create(FileName);
  try FWalkEnabled.Checked := F.SectionExists('WalkForward'); finally F.Free; end;
  if FWalkEnabled.Checked then begin FWalkConfig := LoadWalkConfig(FileName); FConfig := FWalkConfig.Base; end
  else FConfig := LoadAutoConfig(FileName);
  WriteControls;
end;

procedure TStrategyDesk.SaveConfiguration(Sender: TObject);
var D: TSaveDialog;
begin
  D := TSaveDialog.Create(Self);
  try D.Filter := 'Nastavení autonomního běhu|*.ini'; D.FileName := 'autotrain.ini'; D.Options := D.Options+[ofOverwritePrompt];
    if D.Execute then try
      ReadControls;
      if FWalkEnabled.Checked then begin FWalkConfig.Base:=FConfig; SaveWalkConfig(D.FileName,FWalkConfig); end
      else SaveAutoConfig(D.FileName,FConfig);
    except on E:Exception do ShowError(E); end;
  finally D.Free; end;
end;

function TStrategyDesk.Busy: Boolean;
begin Result := (Assigned(FRun) and FRun.Snapshot.Running) or (Assigned(FWalk) and FWalk.Snapshot.Running); end;

procedure TStrategyDesk.EditWalkSettings(Sender: TObject);
var D: TForm; FirstEdit,LastEdit: TEdit; Quality,Policy,Cal,Selection,Step,Minimum: TSpinEdit;
  Penalty: TFloatSpinEdit; B: TButton; C: TWalkConfig;
  procedure LabelAt(const CaptionText: string; Y: Integer);
  var L: TLabel;
  begin L:=TLabel.Create(D); L.Parent:=D; L.Caption:=CaptionText; L.SetBounds(16,Y+4,280,22); end;
  function Number(const CaptionText: string; Y,Value,Low,High: Integer): TSpinEdit;
  begin LabelAt(CaptionText,Y); Result:=TSpinEdit.Create(D); Result.Parent:=D;
    Result.SetBounds(306,Y,150,26); Result.MinValue:=Low; Result.MaxValue:=High; Result.Value:=Value; end;
begin
  if Busy then begin MessageDlg('NN-Remind','Nastavení lze změnit po zastavení učení.',mtInformation,[mbOK],0); Exit; end;
  D:=TForm.CreateNew(Self); C:=FWalkConfig;
  try
    D.Caption:='Průběžné učení / časová okna'; D.Position:=poOwnerFormCenter;
    D.BorderStyle:=bsDialog; D.ClientWidth:=480; D.ClientHeight:=430;
    LabelAt('První hodnocené období (YYYY-MM-DD)',16);
    FirstEdit:=TEdit.Create(D); FirstEdit.Parent:=D; FirstEdit.SetBounds(306,16,150,26); FirstEdit.Text:=FormatDateTime('yyyy-mm-dd',C.FirstTest);
    LabelAt('Konec období, bez tohoto dne',52);
    LastEdit:=TEdit.Create(D); LastEdit.Parent:=D; LastEdit.SetBounds(306,52,150,26); LastEdit.Text:=FormatDateTime('yyyy-mm-dd',C.UntilTest);
    Quality:=Number('Učení kvality FT / měsíců',88,C.QualityMonths,1,120);
    Policy:=Number('Učení výnosu TP/SL / měsíců',124,C.PolicyMonths,1,120);
    Cal:=Number('Samostatná kalibrace / měsíců',160,C.CalibrationMonths,1,60);
    Selection:=Number('Výběr populace / měsíců',196,C.SelectionMonths,1,60);
    Step:=Number('Následující test a posun / měsíců',232,C.StepMonths,1,24);
    Minimum:=Number('Minimum nepřekrývajících se oken',268,C.MinimumCalibration,8,10000);
    LabelAt('Násobek nejistoty kalibrace',304); Penalty:=TFloatSpinEdit.Create(D); Penalty.Parent:=D;
    Penalty.SetBounds(306,304,150,26); Penalty.MinValue:=0; Penalty.MaxValue:=5; Penalty.DecimalPlaces:=2; Penalty.Value:=C.Uncertainty;
    LabelAt('Každý krok se učí znovu pouze z minulosti.',342);
    B:=TButton.Create(D); B.Parent:=D; B.Caption:='Použít'; B.SetBounds(260,380,95,28); B.ModalResult:=mrOK; B.Default:=True;
    B:=TButton.Create(D); B.Parent:=D; B.Caption:='Zrušit'; B.SetBounds(363,380,95,28); B.ModalResult:=mrCancel; B.Cancel:=True;
    ScaleDesktopForm(D,Screen.PixelsPerInch);
    if D.ShowModal=mrOK then begin
      try
        C.FirstTest:=ParseStamp(FirstEdit.Text); C.UntilTest:=ParseStamp(LastEdit.Text);
        if C.FirstTest>=C.UntilTest then raise Exception.Create('Konec musí následovat po začátku.');
        C.QualityMonths:=Quality.Value; C.PolicyMonths:=Policy.Value; C.CalibrationMonths:=Cal.Value;
        C.SelectionMonths:=Selection.Value; C.StepMonths:=Step.Value; C.MinimumCalibration:=Minimum.Value;
        C.Uncertainty:=Penalty.Value; FWalkConfig:=C; FWalkEnabled.Checked:=True;
      except on E:Exception do ShowError(E); end;
    end;
  finally D.Free; end;
end;

procedure TStrategyDesk.StartTraining(Sender: TObject);
begin
  try
    if Busy then raise Exception.Create('Trénink už běží.');
    FreeAndNil(FRun); FreeAndNil(FWalk); ReadControls;
    if FWalkEnabled.Checked then begin
      FWalkConfig.Base:=FConfig; FWalk:=TWalkForwardTrainer.Create(FWalkConfig); FWalk.Start;
    end else begin FRun := TAutoTrainer.Create(FConfig); FRun.Start; end;
    FLastMessage := '';
  except on E:Exception do ShowError(E); end;
end;

procedure TStrategyDesk.PauseTraining(Sender: TObject);
begin if Assigned(FRun) then FRun.TogglePause; if Assigned(FWalk) then FWalk.TogglePause; end;

procedure TStrategyDesk.StopTraining(Sender: TObject);
begin if Assigned(FRun) then FRun.RequestStop; if Assigned(FWalk) then FWalk.RequestStop; end;

procedure TStrategyDesk.Tick(Sender: TObject);
var S: TAutoSnapshot;
begin
  if Assigned(FWalk) then S:=FWalk.Snapshot else if Assigned(FRun) then S:=FRun.Snapshot else Exit;
  if Assigned(FWalk) then FStatus.Caption:=Format('Časové okno %d/%d | %s',[S.Generation,S.Generations,S.MessageText])
  else FStatus.Caption := Format('Generace %d/%d | populace %d/%d | %s',[S.Generation,S.Generations,S.Completed,S.Population,S.MessageText]);
  if S.Total>0 then FProgress.Position := Round(100*S.Done/S.Total)
  else if S.Population>0 then FProgress.Position := 100*S.Completed div S.Population;
  if FLastMessage<>S.MessageText then begin
    FMemo.Lines.Add(FormatDateTime('hh:nn:ss',Now)+'  '+S.MessageText); FLastMessage := S.MessageText;
  end;
  if S.Paused then FStatus.Caption := 'PAUZA | '+FStatus.Caption;
  if S.ErrorText<>'' then FStatus.Caption:='CHYBA | '+S.ErrorText;
end;

procedure TStrategyDesk.LoadChampion(Sender: TObject);
var D: TOpenDialog;
begin
  D := TOpenDialog.Create(Self);
  try
    D.Filter := 'Šampión strategie|candidate.ini'; D.InitialDir := FDirectory.Text;
    if D.Execute then try
      OpenCandidate(ExtractFilePath(D.FileName));
    except on E:Exception do ShowError(E); end;
  finally D.Free; end;
end;

procedure TStrategyDesk.OpenCandidate(const Directory: string);
var N: TStrategyCandidate;
begin
  N := TStrategyCandidate.Load(Directory); FCandidate.Free; FCandidate := N;
  FSignal.Caption := Format('Šampión #%d | validace %.3f %% | stres %.3f %% | způsobilý %s',
    [N.ID,N.Metrics.NetPercent,N.Metrics.StressPercent,BoolToStr(N.Metrics.Eligible,True)]);
  (FChart.Parent as TTabSheet).PageControl.ActivePage := FChart.Parent as TTabSheet;
  Preview(nil);
end;

procedure TStrategyDesk.Preview(Sender: TObject);
var D: TMarketData;
begin
  try
    if not Assigned(FCandidate) then raise Exception.Create('Nejprve načti candidate.ini šampióna.');
    D := TMarketData.Create;
    try D.LoadCSV(FSource.Text); FChart.Market := nil; FData.Free; FData := D; D := nil;
    finally D.Free; end;
    Observe(FData,High(FData.Bars)-1);
  except on E:Exception do ShowError(E); end;
end;

procedure TStrategyDesk.ExportIndicator(Sender: TObject);
var D: TSaveDialog;
begin
  if not Assigned(FCandidate) then begin
    MessageDlg('NN-Remind','Nejprve načti šampióna strategie.',mtInformation,[mbOK],0); Exit;
  end;
  D := TSaveDialog.Create(Self);
  try
    D.Filter := 'Predikční indikátor MetaTrader 5|*.mq5'; D.DefaultExt := 'mq5';
    D.FileName := 'NeuralStrategy_'+IntToStr(FCandidate.ID)+'.mq5'; D.Options := D.Options+[ofOverwritePrompt];
    if D.Execute then try
      ExportMT5(FCandidate.Quality,D.FileName,pmPrice,20,False,FCandidate.Policy);
      FMemo.Lines.Add('MT5 indikátor uložen: '+D.FileName);
    except on E:Exception do ShowError(E); end;
  finally D.Free; end;
end;

procedure TStrategyDesk.Observe(Data: TMarketData; Origin: Integer);
var X: TVector; Y,Q,ExpectedR,Entry,TP,SL: Double; P: TPolicyInput; Fit: TFourierFit;
  Index,Side,I,ChartOrigin,FirstBar: Integer; A: TTradeAction; SourceName,Symbol,Frame: string;
begin
  if not Visible or not Assigned(FCandidate) or not Assigned(Data) or (Origin<24) then Exit;
  if Origin<FCandidate.Quality.RequiredHistory-1 then Exit;
  SourceName := FCandidate.Quality.TrainingSource; I := Pos(' / ',SourceName);
  if I>0 then SourceName := Copy(SourceName,1,I-1);
  SourceName := UpperCase(ExtractFileName(SourceName)); I := Pos('_',SourceName);
  if I>0 then begin
    Symbol := Copy(SourceName,1,I-1); Delete(SourceName,1,I); I := Pos('_',SourceName); Frame := Copy(SourceName,1,I-1);
    if (Pos(Symbol,UpperCase(Data.Name))=0) or (Pos(Frame,UpperCase(Data.Name))=0) then begin
      FSignal.Caption := 'Načtený šampión patří trhu '+Symbol+' / '+Frame+'.'; Exit;
    end;
  end;
  FCandidate.Quality.Sample(Data,Origin,X,Y); Q := QualityScore(FCandidate.Quality.Predict(X));
  Fit := Data.FourierAt(Origin,FCandidate.Quality.Horizon,FCandidate.Quality.Genome.Fourier);
  P := PolicyInput(Data,Origin,FCandidate.Quality.Horizon,Fit,Q); Index := FCandidate.Policy.Choose(P,ExpectedR);
  if FourierSide(Fit,Data.Bars[Origin].Close,FCandidate.Quality.Horizon)=0 then Index := -1;
  FSignal.Caption := Format('NN kvalita FT %.1f / 100 | odhad výsledku %.3f R | BEZ POZICE',[100*Q,ExpectedR]);
  if Index>=0 then begin
    A := TradeAction(Index,FCandidate.Policy.Config.DistanceScale); Side := FourierSide(Fit,Data.Bars[Origin].Close,FCandidate.Quality.Horizon)*A.Direction;
    Entry := Data.Bars[Origin].Close; TP := Entry+Side*A.TP*Fit.Scale; SL := Entry-Side*A.SL*Fit.Scale;
    FSignal.Caption := Format('NN kvalita FT %.1f / 100 | odhad výsledku %.3f R | směr %d | TP/SL %.2f'#10+
      'TP %.5f (%.2f ATR) / SL %.5f (%.2f ATR) | úrovně vůči poslední známé ceně; vstup na dalším open.',
      [100*Q,ExpectedR,Side,A.TP/A.SL,TP,A.TP,SL,A.SL]);
  end;
  if FCandidate.Policy.Calibration.Enabled then begin
    FSignal.Caption:=FSignal.Caption+Format(#10'Kalibrace: %d nepřekrývajících se horizontů / rezerva %.3f R',
      [FCandidate.Policy.Calibration.Count,FCandidate.Policy.Calibration.Penalty]);
    if not FCandidate.Policy.Calibration.Ready then FSignal.Caption:=FSignal.Caption+' / nedostatek kalibračních dat';
  end;
  { Zivy graf drzi vlastni vyrez. Hlavni okno smi mezitim vymenit cely zdroj. }
  ChartOrigin := Origin;
  if Data<>FData then begin
    if not Assigned(FData) then FData := TMarketData.Create;
    FirstBar := Max(0,Origin-Max(140,FCandidate.Quality.Genome.WindowSize+8));
    FData.InvalidateFourier;
    FData.Bars := Copy(Data.Bars,FirstBar,Origin-FirstBar+1);
    FData.Name := Data.Name; FData.Source := Data.Source;
    ChartOrigin := Origin-FirstBar;
  end;
  begin
    FChart.Market := FData; FChart.CursorIndex := ChartOrigin; FChart.WindowLength := FCandidate.Quality.Genome.WindowSize;
    FChart.Horizon := FCandidate.Quality.Horizon; FChart.ContextLength := FCandidate.Quality.Genome.Fourier.HistoryBars;
    FChart.HasForecast := True; FChart.HasTarget := False; FChart.InputMode := imFourierQuality;
    FChart.HasRiskLevels := Index>=0;
    if FChart.HasRiskLevels then begin FChart.TakeProfitPrice := TP; FChart.StopLossPrice := SL; end;
    FChart.Inputs := X; FChart.FutureCurve := ProjectFourier(Data,Origin,FChart.Horizon,1,FCandidate.Quality.Genome.Fourier,pmPrice);
    FChart.ForecastPrice := Fit.Future[FChart.Horizon]; FChart.CaptionText := 'FT / '+Data.Name;
    FChart.DetailText := 'NeuralMt4Chart - remind.cz | FT tvoří cenu, NN hodnotí kvalitu a TP/SL'; FChart.Invalidate;
  end;
end;

end.
