program live_probe;
{$mode objfpc}{$H+}
uses Classes, SysUtils, Math, rf_types, rf_data, rf_network, rf_population, rf_stream;
var Bridge: TMT5Bridge; Data, Extra: TMarketData; P: TPopulation; Config: TRunConfig;
  S: TRunSnapshot; Model: TNeuralNet; Started: QWord; Rows, Report: TStringList;
  X: TVector; Y, Forecast, FirstBid: Double; I, Changes: Integer; OutDir: string;
begin
  Bridge := TMT5Bridge.Create; Data := nil; P := nil; Model := nil;
  Rows := TStringList.Create; Report := TStringList.Create;
  try
    try
      OutDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
      Bridge.Poll(Data);
      if not Assigned(Data) or not Bridge.Quote.Fresh or not Bridge.Quote.DemoAccount then
        raise Exception.Create('A fresh demo MT5 bridge with history is required');
      Report.Add('Source: '+Data.Name); Report.Add('Closed bars: '+IntToStr(Length(Data.Bars)));
      Config := DefaultRunConfig; Config.Population := 3; Config.Workers := 2;
      Config.Generations := 2; Config.EpochsPerGeneration := 2; Config.SamplesPerEpoch := 64;
      Config.WindowSize := 12; Config.HiddenSize := 8; Config.Family := 4;
      P := TPopulation.Create(Data, Config); P.Start; Started := GetTickCount64;
      repeat
        Sleep(25); S := P.Snapshot;
        if GetTickCount64 - Started > 90000 then begin P.RequestStop; raise Exception.Create('Live probe training timeout'); end;
      until S.Finished;
      if (S.ErrorText <> '') or (S.CompletedJobs <> S.TotalJobs) then raise Exception.Create('Training: '+S.ErrorText);
      Model := P.ChampionCopy;
      if not Assigned(Model) then raise Exception.Create('No LSTM champion');
      Model.Save(OutDir+'mt5-lstm.rnn');
      Report.Add('LSTM population: 3 independent models / 2 workers / 2 generations / 2 epochs');
      Report.Add('Validation MSE: '+RealText(S.ChampionMetrics.MSE));
      Report.Add('Validation baseline MSE: '+RealText(S.ChampionMetrics.BaselineMSE));
      Report.Add('Training milliseconds: '+IntToStr(GetTickCount64-Started));
      Rows.Add('observed_local;bar_time;bid;ask;tick_age;prediction_price;inference_ms');
      FirstBid := Bridge.Quote.Bid; Changes := 0;
      for I := 1 to 20 do begin
        Bridge.Poll(Extra);
        if Assigned(Extra) then begin
          FreeAndNil(P); Data.Free; Data := Extra;
        end;
        if not Bridge.Quote.Fresh then raise Exception.Create('Live quote became stale during test');
        { Prubezna svicka patri do nahledu, nikoli do zmrzle ucici mnoziny. }
        if Data.Bars[High(Data.Bars)].Time < Bridge.Quote.CurrentBar.Time - 0.5/86400 then
          SetLength(Data.Bars, Length(Data.Bars)+1);
        Data.Bars[High(Data.Bars)] := Bridge.Quote.CurrentBar;
        Data.Sample(High(Data.Bars), Model.Genome.WindowSize, Model.Horizon, Model.PriceScale, Model.VolumeScale, X, Y);
        Started := GetTickCount64;
        Forecast := Data.Bars[High(Data.Bars)].Close*Exp(Clamp(Model.Predict(X)*Model.PriceScale,-20,20));
        if not Finite(Forecast) or (Forecast <= 0) then raise Exception.Create('Invalid live prediction');
        Rows.Add(FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now)+';'+FormatDateTime('yyyy-mm-dd hh:nn:ss',Bridge.Quote.CurrentBar.Time)+';'+
          RealText(Bridge.Quote.Bid)+';'+RealText(Bridge.Quote.Ask)+';'+RealText(Bridge.Quote.TickAgeSeconds)+';'+RealText(Forecast)+';'+IntToStr(GetTickCount64-Started));
        if Abs(Bridge.Quote.Bid-FirstBid)>1e-10 then Inc(Changes);
        Sleep(250);
      end;
      if Changes=0 then raise Exception.Create('No changing bid observed during live test');
      Report.Add('PASS: 20 fresh live LSTM predictions, changing bid observed '+IntToStr(Changes)+' times.');
      Report.Add('No trade operation is implemented or invoked.');
      Report.SaveToFile(OutDir+'live-validation.txt'); Rows.SaveToFile(OutDir+'live-predictions.csv');
      WriteLn(Report.Text);
    except on E: Exception do begin WriteLn(E.ClassName,': ',E.Message); ExitCode:=1; end; end;
  finally P.Free; Model.Free; Data.Free; Bridge.Free; Rows.Free; Report.Free; end;
end.
