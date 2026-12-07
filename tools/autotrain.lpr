program autotrain;
{$mode objfpc}{$H+}{$codepage utf8}
uses {$ifdef unix}cthreads,{$endif} Classes, SysUtils, IniFiles, rf_types, rf_autopilot;
var C: TAutoConfig; Run: TAutoTrainer; S: TAutoSnapshot; Last: string; T: QWord;
  Arguments: array of UnicodeString; I: Integer; State: TMemIniFile;
function Arg(Index: Integer): string;
begin Result := UTF8Encode(Arguments[Index]); end;
begin
  SetLength(Arguments,ParamCount+1);
  for I := 0 to ParamCount do Arguments[I] := UnicodeString(ParamStr(I));
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  Run := nil;
  try
    if (ParamCount=4) and (Arg(1)='--new') then begin
      C := DefaultAutoConfig; C.SourceFile := Arg(3); C.Directory := Arg(4);
      ValidateAutoConfig(C); SaveAutoConfig(Arg(2),C); WriteLn('Configuration: ',Arg(2)); Halt(0);
    end;
    if (ParamCount=2) and (Arg(1)='--finalize') then begin
      C := LoadAutoConfig(Arg(2)); C.EvaluateFinalTest := True;
      State := TMemIniFile.Create(IncludeTrailingPathDelimiter(C.Directory)+'state.ini');
      try C.Generations := State.ReadInteger('State','Generation',0); finally State.Free; end;
      if C.Generations<1 then raise Exception.Create('No completed search to finalize');
    end else if ParamCount=1 then C := LoadAutoConfig(Arg(1))
    else begin
      WriteLn('NN-Remind autonomous FT / quality / TP-SL trainer');
      WriteLn('autotrain.exe config.ini');
      WriteLn('autotrain.exe --new config.ini data.csv run-directory');
      WriteLn('autotrain.exe --finalize config.ini (open sealed test once, frozen validation winner)');
      WriteLn('Stop: create stop.request in run-directory. Resume: remove it, rerun identical config.');
      Halt(2);
    end;
    Run := TAutoTrainer.Create(C); Run.Start; Last := ''; T := 0;
    repeat
      Sleep(250); S := Run.Snapshot;
      if (Last<>S.MessageText) or (GetTickCount64-T>15000) then begin
        WriteLn(FormatDateTime('hh:nn:ss',Now),' ',S.MessageText,' / ',S.Done,'/',S.Total,
          ' / generation ',S.Generation,' / members ',S.Completed,'/',S.Population); Flush(Output);
        Last := S.MessageText; T := GetTickCount64;
      end;
    until S.Finished;
    Run.WaitFor;
    if S.ErrorText<>'' then raise Exception.Create(S.ErrorText);
    WriteLn('Champion: ',S.ChampionPath); WriteLn('Validation eligible: ',S.Champion.Eligible);
    FreeAndNil(Run);
  except on E: Exception do begin
    WriteLn(E.ClassName,': ',E.Message); Run.Free; Halt(1);
  end; end;
end.
