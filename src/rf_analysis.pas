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

function RunHoldout(Net: TNeuralNet; Data: TMarketData; CostBps, ThresholdBps: Double;
  Rows: TStrings): TBacktest;

implementation

function RunHoldout(Net: TNeuralNet; Data: TMarketData; CostBps, ThresholdBps: Double;
  Rows: TStrings): TBacktest;
var A, B, I, N, Side: Integer; X: TVector;
  Y, P, Forecast, Equity, Peak, R, ExecReturn: Double;
begin
  if (CostBps < 0) or (ThresholdBps < 0) then raise Exception.Create('Costs and threshold must be non-negative');
  Result.Trades := 0; Result.MaxDrawdown := 0; Result.NetPercent := 0;
  Result.CostBps := CostBps; Result.ThresholdBps := ThresholdBps;
  Result.Metrics := Evaluate(Net, Data, dsTest, 0);
  Data.Bounds(dsTest, Net.Genome.WindowSize, Net.Horizon, A, B);
  SetLength(Result.Equity, 0); SetLength(Result.Predicted, 0); SetLength(Result.Actual, 0);
  if Assigned(Rows) then begin
    Rows.Clear;
    Rows.Add('signal_time;entry_time;exit_time;forecast_log_return;actual_log_return;side;entry_open;exit_close;cost_bps;equity');
  end;
  I := A; N := 0; Equity := 1; Peak := 1;
  { Signal po uzavreni svicky, vstup az na dalsim open. Stroj casu zatim nekompiluje. }
  while I <= B do begin
    Data.Sample(I, Net.Genome.WindowSize, Net.Horizon, Net.PriceScale, Net.VolumeScale, X, Y);
    P := Net.Predict(X); Forecast := P * Net.PriceScale; Side := 0;
    if Forecast * 10000 > CostBps + ThresholdBps then Side := 1;
    if Forecast * 10000 < -CostBps - ThresholdBps then Side := -1;
    ExecReturn := Data.Bars[I + Net.Horizon].Close / Data.Bars[I + 1].Open - 1;
    R := 0;
    if Side <> 0 then begin R := Side * ExecReturn - CostBps / 10000; Inc(Result.Trades); end;
    Equity := Equity * Max(0, 1 + R); Peak := Max(Peak, Equity);
    Result.MaxDrawdown := Max(Result.MaxDrawdown, 100 * (Peak - Equity) / Peak);
    SetLength(Result.Equity, N + 1); SetLength(Result.Predicted, N + 1); SetLength(Result.Actual, N + 1);
    Result.Equity[N] := 10000 * Equity;
    Result.Predicted[N] := Forecast * 10000; Result.Actual[N] := Y * Net.PriceScale * 10000;
    if Assigned(Rows) then Rows.Add(
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I].Time) + ';' +
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I + 1].Time) + ';' +
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Data.Bars[I + Net.Horizon].Time) + ';' +
      RealText(Forecast) + ';' + RealText(Y * Net.PriceScale) + ';' + IntToStr(Side) + ';' +
      RealText(Data.Bars[I + 1].Open) + ';' + RealText(Data.Bars[I + Net.Horizon].Close) + ';' +
      RealText(CostBps) + ';' + RealText(10000 * Equity));
    Inc(N); Inc(I, Net.Horizon); { No overlapping capital allocations. }
  end;
  Result.NetPercent := (Equity - 1) * 100;
end;

end.
