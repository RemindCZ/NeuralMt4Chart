program strategy_export;
{$mode objfpc}{$H+}{$codepage utf8}
uses SysUtils, rf_types, rf_autopilot, rf_projection, rf_mt5;
var C: TStrategyCandidate; Args: array of UnicodeString; I: Integer; Destination: string;
begin
  SetLength(Args,ParamCount+1); for I:=0 to ParamCount do Args[I]:=UnicodeString(ParamStr(I));
  SetMultiByteConversionCodePage(CP_UTF8); SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  C:=nil;
  try
    if ParamCount<>2 then raise Exception.Create('strategy_export.exe candidate-directory indicator.mq5');
    C:=TStrategyCandidate.Load(UTF8Encode(Args[1])); Destination:=UTF8Encode(Args[2]);
    ExportMT5(C.Quality,Destination,pmPrice,20,LowerCase(ExtractFileExt(Destination))='.mqh',C.Policy);
    WriteLn('Exported FT / quality / neural TP-SL candidate #',C.ID,': ',Destination);
    C.Free;
  except on E:Exception do begin C.Free; WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
end.
