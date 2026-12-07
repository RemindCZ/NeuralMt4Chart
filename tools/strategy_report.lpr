program strategy_report;
{$mode objfpc}{$H+}{$codepage utf8}
uses Classes, SysUtils, IniFiles, rf_types, rf_strategy, rf_autopilot;
var C: TAutoConfig; F: TMemIniFile; Net: TStrategyCandidate; M: TStrategyMetrics;
  Rows: TStringList; Args: array of UnicodeString; I: Integer; ModelPath: string;
begin
  SetLength(Args,ParamCount+1); for I := 0 to ParamCount do Args[I] := UnicodeString(ParamStr(I));
  SetMultiByteConversionCodePage(CP_UTF8); SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  if ParamCount<>1 then Halt(2);
  C := LoadAutoConfig(UTF8Encode(Args[1])); F := TMemIniFile.Create(IncludeTrailingPathDelimiter(C.Directory)+'state.ini');
  try
    if F.ReadBool('State','FinalTestOpened',False) then raise Exception.Create('Use stored final results; this report audits validation only');
    ModelPath := F.ReadString('State','Champion','');
  finally F.Free; end;
  Net := TStrategyCandidate.Load(ModelPath); Rows := TStringList.Create;
  try
    M := EvaluateStrategy(Net,IncludeTrailingPathDelimiter(C.Directory)+'cache'+PathDelim+'validation.rfc',C,nil,Rows);
    AtomicText(IncludeTrailingPathDelimiter(C.Directory)+'validation-trades.csv',Rows.Text);
    WriteLn('Validation audit / champion ',Net.ID,' / net ',RealText(M.NetPercent),' / stress ',RealText(M.StressPercent),' / DD ',RealText(M.StressDrawdown),' / trades ',M.Trades);
    WriteLn('Fitness delta: ',RealText(M.Fitness-Net.Metrics.Fitness));
    if Abs(M.Fitness-Net.Metrics.Fitness)>0.001 then raise Exception.Create('Saved validation mismatch');
    for I := 0 to 2 do WriteLn('Fold ',I,' / net ',RealText(M.FoldNet[I]),' / stress ',RealText(M.FoldStress[I]),' / trades ',M.FoldTrades[I]);
  finally Net.Free; Rows.Free; end;
end.
