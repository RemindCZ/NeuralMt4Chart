program mt5_export;
{$mode objfpc}{$H+}
uses SysUtils, rf_network, rf_projection, rf_mt5;
var Net: TNeuralNet;
begin
  Net:=nil;
  try
    if ParamCount<>2 then raise Exception.Create('Usage: mt5_export model.rnn indicator.mq5');
    Net:=TNeuralNet.Load(ParamStr(1)); ExportMT5(Net,ParamStr(2),pmEMA,20,LowerCase(ExtractFileExt(ParamStr(2)))='.mqh');
    WriteLn('Exported frozen champion #',Net.Genome.ID,': ',ParamStr(2));
  except on E:Exception do begin WriteLn(E.ClassName,': ',E.Message); Halt(1); end; end;
  Net.Free;
end.
