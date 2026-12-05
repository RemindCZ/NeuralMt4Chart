unit rf_stream;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, DateUtils, IniFiles, Math, rf_types, rf_data;

type
  TBridgeQuote = record
    Symbol, Timeframe, Status: string;
    Connected, Fresh, DemoAccount: Boolean;
    Bid, Ask, TickAgeSeconds: Double;
    PeriodSeconds: Integer;
    CurrentBar: TBar;
  end;
  TMT5Bridge = class
  private
    FLastHistory: string;
  public
    Folder: string;
    Quote: TBridgeQuote;
    constructor Create;
    procedure RequestHistoryReload;
    function Poll(out History: TMarketData): Boolean;
  end;

implementation

constructor TMT5Bridge.Create;
begin
  inherited Create;
  Folder := GetEnvironmentVariable('APPDATA') + '\MetaQuotes\Terminal\Common\Files\NNRemind';
end;

procedure TMT5Bridge.RequestHistoryReload;
begin FLastHistory := ''; end;

function TMT5Bridge.Poll(out History: TMarketData): Boolean;
var F: TMemIniFile; Meta, Token, HistoryName: string; Age: LongInt; Epoch: Int64; FileSeconds: Double;
begin
  Result := False; History := nil;
  Meta := IncludeTrailingPathDelimiter(Folder) + 'quote.ini';
  Quote.Connected := False; Quote.Fresh := False;
  if not FileExists(Meta) then begin Quote.Status := 'WAITING FOR MT5 BRIDGE'; Exit; end;
  F := TMemIniFile.Create(Meta);
  try
    if F.ReadString('bridge', 'format', '') <> 'NNREMIND-1' then raise Exception.Create('Unknown MT5 bridge protocol');
    Quote.Symbol := F.ReadString('bridge', 'symbol', '');
    Quote.Timeframe := F.ReadString('bridge', 'timeframe', '');
    Quote.PeriodSeconds := F.ReadInteger('bridge', 'period_seconds', 60);
    Quote.Connected := F.ReadInteger('bridge', 'connected', 0) = 1;
    Quote.DemoAccount := F.ReadInteger('bridge', 'demo', 0) = 1;
    Quote.TickAgeSeconds := ReadReal(F.ReadString('quote', 'age_seconds', '99999'));
    Quote.Bid := ReadReal(F.ReadString('quote', 'bid', '0'));
    Quote.Ask := ReadReal(F.ReadString('quote', 'ask', '0'));
    Epoch := StrToInt64(F.ReadString('bar', 'time', '0'));
    Quote.CurrentBar.Time := EncodeDate(1970, 1, 1) + Epoch / 86400;
    Quote.CurrentBar.Open := ReadReal(F.ReadString('bar', 'open', '0'));
    Quote.CurrentBar.High := ReadReal(F.ReadString('bar', 'high', '0'));
    Quote.CurrentBar.Low := ReadReal(F.ReadString('bar', 'low', '0'));
    Quote.CurrentBar.Close := ReadReal(F.ReadString('bar', 'close', '0'));
    Quote.CurrentBar.Volume := ReadReal(F.ReadString('bar', 'volume', '0'));
    Quote.CurrentBar.Spread := ReadReal(F.ReadString('bar', 'spread', '0'));
    if (Quote.PeriodSeconds < 1) or (Quote.TickAgeSeconds < 0) or (Quote.Ask < Quote.Bid) or
      (Quote.CurrentBar.Open <= 0) or (Quote.CurrentBar.Low <= 0) or
      (Quote.CurrentBar.High < Max(Quote.CurrentBar.Open, Quote.CurrentBar.Close)) or
      (Quote.CurrentBar.Low > Min(Quote.CurrentBar.Open, Quote.CurrentBar.Close)) or
      (Quote.CurrentBar.Volume < 0) then raise Exception.Create('Invalid MT5 quote or forming bar');
    Age := FileAge(Meta);
    FileSeconds := 1e9;
    if Age <> -1 then FileSeconds := Abs((Now - FileDateToDateTime(Age)) * 86400);
    Quote.Fresh := (FileSeconds < 6) and
      Quote.Connected and (Quote.TickAgeSeconds < 15) and (Quote.Bid > 0);
    if Quote.Fresh then Quote.Status := 'LIVE / MT5'
    else if FileSeconds >= 6 then Quote.Status := 'STALE BRIDGE / FILE NOT UPDATED'
    else if Quote.Connected then Quote.Status := 'CONNECTED / NO FRESH TICK'
    else Quote.Status := 'MT5 DISCONNECTED';
    if Quote.DemoAccount then Quote.Status := Quote.Status + ' / DEMO';
    Token := F.ReadString('bridge', 'history_token', '');
    if (Token <> '') and (Token <> FLastHistory) then begin
      HistoryName := F.ReadString('bridge', 'history_file', 'bars.csv');
      if ExtractFileName(HistoryName) <> HistoryName then raise Exception.Create('Bridge history must be a plain local filename');
      History := TMarketData.Create;
      try
        History.LoadCSV(IncludeTrailingPathDelimiter(Folder) + HistoryName);
        if History.Bars[High(History.Bars)].Time > Quote.CurrentBar.Time - 0.5 / 86400 then begin
          FreeAndNil(History); Quote.Fresh := False;
          Quote.Status := 'ČEKÁM NA SYNCHRONIZACI SVÍČKY';
          Exit;
        end;
        History.Name := Quote.Symbol + ' / ' + Quote.Timeframe + ' / MT5';
        FLastHistory := Token;
      except FreeAndNil(History); raise; end;
    end;
    Result := True;
  finally F.Free; end;
end;

end.
