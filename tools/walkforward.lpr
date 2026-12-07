program walkforward;
{$mode objfpc}{$H+}{$codepage utf8}
uses {$ifdef unix}cthreads,{$endif} SysUtils, rf_autopilot, rf_walkforward;
var Args: array of UnicodeString; C: TWalkConfig; Run: TWalkForwardTrainer;
  S: TAutoSnapshot; I: Integer; Last: string;
begin
  SetLength(Args,ParamCount+1); for I := 0 to ParamCount do Args[I] := UnicodeString(ParamStr(I));
  SetMultiByteConversionCodePage(CP_UTF8); SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  try
    if ParamCount<>1 then raise Exception.Create('walkforward.exe configuration.ini');
    C := LoadWalkConfig(UTF8Encode(Args[1])); Run := TWalkForwardTrainer.Create(C);
    try
      Run.Start; Last := '';
      repeat
        S := Run.Snapshot;
        if S.MessageText<>Last then begin WriteLn(FormatDateTime('hh:nn:ss',Now),' ',S.MessageText,' / ',S.Done,'/',S.Total); Flush(Output); Last := S.MessageText; end;
        if S.Running then Sleep(250);
      until not S.Running;
      if S.ErrorText<>'' then raise Exception.Create(S.ErrorText);
      WriteLn('Walk-forward completed: ',C.Base.Directory);
      WriteLn('Latest candidate: ',S.ChampionPath);
    finally Run.Free; end;
  except on E:Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
end.
