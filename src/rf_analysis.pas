unit rf_analysis;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Math, rf_types, rf_data, rf_network;

type
  TBacktest = record
    Metrics: TMetrics;
    Equity, Predicted, Actual: TVector;
    Trades: Integer;
    NetPercent, MaxDrawdown, CostBps, ThresholdBps: Double;
  end;

  TThresholdSelection = record
    ThresholdBps, CostBps, ValidationNetPercent, ValidationDrawdown: Double;
    Trades, Candidates, Samples: Integer;
  end;

function SelectValidationThreshold(Net: TNeuralNet; Data: TMarketData;
  CostBps: Double): TThresholdSelection;

function RunHoldout(Net: TNeuralNet; Data: TMarketData; CostBps, ThresholdBps: Double;
  Rows: TStrings): TBacktest;

implementation

function RunPartition(Net: TNeuralNet; Data: TMarketData; Split: TDataSplit; CostBps, ThresholdBps: Double;
  Rows: TStrings): TBacktest;
var A, B, I, N, Side: Integer; X: TVector;
  Y, P, Forecast, Equity, Peak, R, ExecReturn: Double; Extra: string;
begin
  if not Finite(CostBps) or not Finite(ThresholdBps) or (CostBps < 0) or (ThresholdBps < 0) then raise Exception.Create('Costs and threshold must be non-negative');
  Result.Trades := 0; Result.MaxDrawdown := 0; Result.NetPercent := 0;
  Result.CostBps := CostBps; Result.ThresholdBps := ThresholdBps;
  Result.Metrics := Evaluate(Net, Data, Split, 0);
  Net.Bounds(Data,Split,A,B);
  SetLength(Result.Equity, 0); SetLength(Result.Predicted, 0); SetLength(Result.Actual, 0);
  if Assigned(Rows) then begin
    Rows.Clear;
    Rows.Add('signal_time;entry_time;exit_time;forecast_log_return;actual_log_return;side;entry_open;exit_close;cost_bps;equity;input_mode;window_bars;horizon_bars;threshold_bps;model_id');
    if Net.Genome.InputMode = imFourierQuality then Rows[0] := Rows[0]+
      ';nn_ft_quality;actual_ft_quality;quality_threshold;ft_history_bars;ft_harmonics;ft_tolerance_atr';
  end;
  I := A; N := 0; Equity := 1; Peak := 1;
  { Signal po uzavreni svicky, vstup az na dalsim open. Stroj casu zatim nekompiluje. }
  while I <= B do begin
    Net.Sample(Data, I, X, Y);
    P := Net.Predict(X); Forecast := Net.OutputReturn(Data, I, P); Side := 0;
    if Forecast * 10000 > CostBps + ThresholdBps then Side := 1;
    if Forecast * 10000 < -CostBps - ThresholdBps then Side := -1;
    if (Net.Genome.InputMode = imFourierQuality) and (QualityScore(P) < Net.Genome.Fourier.AcceptQuality) then Side := 0;
    ExecReturn := Data.Bars[I + Net.Horizon].Close / Data.Bars[I + 1].Open - 1;
    R := 0;
    if Side <> 0 then begin R := Side * ExecReturn - CostBps / 10000; Inc(Result.Trades); end;
    { Max(0, 1 + R) vybere v nekterych FPC pretezovani Single. Kapital drzime v Double. }
    if R <= -1 then Equity := 0 else Equity := Equity * (1 + R);
    Peak := Max(Peak, Equity);
    Result.MaxDrawdown := Max(Result.MaxDrawdown, 100 * (Peak - Equity) / Peak);
    SetLength(Result.Equity, N + 1); SetLength(Result.Predicted, N + 1); SetLength(Result.Actual, N + 1);
    Result.Equity[N] := 10000 * Equity;
    Result.Predicted[N] := Forecast * 10000; Result.Actual[N] := Net.TargetReturn(Data, I, Y) * 10000;
    Extra := '';
    if Net.Genome.InputMode = imFourierQuality then Extra := ';'+RealText(QualityScore(P))+';'+RealText(QualityScore(Y))+';'+
      RealText(Net.Genome.Fourier.AcceptQuality)+';'+IntToStr(Net.Genome.Fourier.HistoryBars)+';'+
      IntToStr(Net.Genome.Fourier.Harmonics)+';'+RealText(Net.Genome.Fourier.ToleranceATR);
    if Assigned(Rows) then Rows.Add(
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I].Time) + ';' +
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I + 1].Time) + ';' +
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I + Net.Horizon].Time) + ';' +
      RealText(Forecast) + ';' + RealText(Net.TargetReturn(Data, I, Y)) + ';' + IntToStr(Side) + ';' +
      RealText(Data.Bars[I + 1].Open) + ';' + RealText(Data.Bars[I + Net.Horizon].Close) + ';' +
      RealText(CostBps) + ';' + RealText(10000 * Equity) + ';' + IntToStr(Ord(Net.Genome.InputMode)) + ';' +
      IntToStr(Net.Genome.WindowSize) + ';' + IntToStr(Net.Horizon) + ';' + RealText(ThresholdBps) + ';' + IntToStr(Net.Genome.ID)+Extra);
    Inc(N); Inc(I, Net.Horizon); { No overlapping capital allocations. }
  end;
  Result.NetPercent := (Equity - 1) * 100;
end;

function RunHoldout(Net: TNeuralNet; Data: TMarketData; CostBps, ThresholdBps: Double;
  Rows: TStrings): TBacktest;
begin Result := RunPartition(Net, Data, dsTest, CostBps, ThresholdBps, Rows); end;

function SelectValidationThreshold(Net: TNeuralNet; Data: TMarketData;
  CostBps: Double): TThresholdSelection;
const Grid: array[0..15] of Double = (0,0.5,1,2,3,5,8,13,21,34,55,89,144,233,377,500);
var Forecasts, Returns, X: TVector; A,B,I,J,N,Side,Trades,BestTrades: Integer;
  Y,P,Raw,Threshold,FlatThreshold,Equity,Peak,Drawdown,BestEquity,R: Double;
begin
  if not Finite(CostBps) or (CostBps<0) then raise Exception.Create('Invalid validation costs');
  FillChar(Result,SizeOf(Result),0); Result.CostBps := CostBps;
  Net.Bounds(Data,dsValidation,A,B);
  N := (B-A) div Net.Horizon + 1; SetLength(Forecasts,N); SetLength(Returns,N);
  I := A; FlatThreshold := 0;
  for J := 0 to N-1 do begin
    Net.Sample(Data,I,X,Y);
    Raw := Net.Predict(X); P := Net.OutputReturn(Data,I,Raw)*10000;
    if (Net.Genome.InputMode = imFourierQuality) and (QualityScore(Raw) < Net.Genome.Fourier.AcceptQuality) then P := 0;
    if not Finite(P) or (Abs(P)>1e8) then raise Exception.Create('Prediction outside calibration range');
    Forecasts[J] := P; FlatThreshold := Max(FlatThreshold,Abs(P)-CostBps);
    Returns[J] := Data.Bars[I+Net.Horizon].Close/Data.Bars[I+1].Open-1;
    Inc(I,Net.Horizon);
  end;
  FlatThreshold := Ceil(FlatThreshold*10)/10+0.1;
  BestEquity := -1; BestTrades := MaxInt;
  { Pravidla se vybiraji na validaci. Test neni katalog prihodnych prahu. }
  for I := 0 to Length(Grid) do begin
    if I=Length(Grid) then Threshold := FlatThreshold else Threshold := Grid[I];
    Equity := 1; Peak := 1; Drawdown := 0; Trades := 0;
    for J := 0 to N-1 do begin
      Side := 0;
      if Forecasts[J]>CostBps+Threshold then Side := 1;
      if Forecasts[J]<-CostBps-Threshold then Side := -1;
      if Side<>0 then begin
        Inc(Trades); R := Side*Returns[J]-CostBps/10000;
        if R <= -1 then Equity := 0 else Equity := Equity*(1+R);
      end;
      Peak := Max(Peak,Equity); Drawdown := Max(Drawdown,100*(Peak-Equity)/Peak);
    end;
    if (Equity>BestEquity+1e-12) or ((Abs(Equity-BestEquity)<=1e-12) and
      ((Trades<BestTrades) or ((Trades=BestTrades) and (Threshold>Result.ThresholdBps)))) then begin
      BestEquity := Equity; BestTrades := Trades;
      Result.ThresholdBps := Threshold; Result.ValidationNetPercent := (Equity-1)*100;
      Result.ValidationDrawdown := Drawdown; Result.Trades := Trades;
    end;
  end;
  Result.Candidates := Length(Grid)+1; Result.Samples := N;
end;

end.
