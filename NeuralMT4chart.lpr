program NeuralMT4chart;
{$mode objfpc}{$H+}{$codepage utf8}
uses {$ifdef unix}cthreads,{$endif} Interfaces, Forms, SysUtils, rf_main;
{$R app.res}
type
  TErrorRecorder = class
    procedure Handle(Sender: TObject; E: Exception);
  end;
var ErrorRecorder: TErrorRecorder;

procedure TErrorRecorder.Handle(Sender: TObject; E: Exception);
var F: TextFile;
begin
  try
    AssignFile(F, ExtractFilePath(ParamStr(0)) + 'error.log');
    if FileExists(ExtractFilePath(ParamStr(0)) + 'error.log') then Append(F) else Rewrite(F);
    WriteLn(F, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now), ' ', E.ClassName, ': ', E.Message);
    DumpExceptionBackTrace(F); CloseFile(F);
  except { Chyba zapisovace nesmi prehlušit puvodni chybu. } end;
  if FindCmdLineSwitch('smoke') or FindCmdLineSwitch('-smoke') then Halt(1);
  Application.ShowException(E);
end;
procedure StartupTrace(const S: string);
var F: TextFile;
begin
  if not (FindCmdLineSwitch('smoke') or FindCmdLineSwitch('-smoke')) then Exit;
  AssignFile(F, ExtractFilePath(ParamStr(0)) + 'startup.log');
  if FileExists(ExtractFilePath(ParamStr(0)) + 'startup.log') then Append(F) else Rewrite(F);
  WriteLn(F, S); CloseFile(F);
end;
begin
  try
    StartupTrace('begin');
    RequireDerivedFormResource := True;
    Application.Title := 'NN-Remind';
    Application.MainFormOnTaskBar := True;
    Application.Initialize;
    ErrorRecorder := TErrorRecorder.Create;
    Application.OnException := @ErrorRecorder.Handle;
    StartupTrace('initialized');
    Application.CreateForm(TWorkbench, Workbench);
    Workbench.Show;
    StartupTrace('form created');
    Application.Run;
    Application.OnException := nil; ErrorRecorder.Free;
    StartupTrace('finished');
  except on E: Exception do begin
    StartupTrace(E.ClassName + ': ' + E.Message);
    if not (FindCmdLineSwitch('smoke') or FindCmdLineSwitch('-smoke')) then Application.ShowException(E);
    Halt(1);
  end; end;
end.
