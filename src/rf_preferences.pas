unit rf_preferences;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, IniFiles, Windows;

type
  TPreferenceStore = class
  private
    FMemory: TMemoryStream;
    FIni: TIniFile;
    FFileName, FWarning: string;
    FLoaded: Boolean;
    procedure ReadSnapshot;
  public
    constructor Create(const FileName: string);
    destructor Destroy; override;
    function Save: Boolean;
    property Ini: TIniFile read FIni;
    property Loaded: Boolean read FLoaded;
    property WarningText: string read FWarning;
  end;

implementation

constructor TPreferenceStore.Create(const FileName: string);
begin
  inherited Create;
  FFileName := FileName; FMemory := TMemoryStream.Create;
  ReadSnapshot;
  FMemory.Position := 0; FIni := TIniFile.Create(FMemory); FIni.CacheUpdates := True;
end;

destructor TPreferenceStore.Destroy;
begin
  { Ini smi pri destrukci flushnout jen pamet, nikoliv soubor jine instance. }
  FIni.Free; FMemory.Free; inherited Destroy;
end;

procedure TPreferenceStore.ReadSnapshot;
var Attempt: Integer; Input: TFileStream;
begin
  FLoaded := False;
  for Attempt := 0 to 5 do begin
    try
      FMemory.Clear;
      if FileExists(FFileName) then begin
        Input := TFileStream.Create(FFileName, fmOpenRead or fmShareDenyWrite);
        try FMemory.CopyFrom(Input, 0); finally Input.Free; end;
      end;
      FLoaded := True; FWarning := ''; Exit;
    except on E: Exception do FWarning := E.Message; end;
    if Attempt < 5 then Sleep(30);
  end;
  FMemory.Clear;
end;

function TPreferenceStore.Save: Boolean;
var TempName: string; ID: TGUID; Output: TFileStream; Attempt, LastError: Integer;
  SourceWide, TargetWide: UnicodeString;
begin
  Result := False;
  { Zamcene nastaveni neni pokyn prepsat uzivateli jeho predchozi volby. }
  if not FLoaded then Exit;
  TempName := '';
  try
    if CreateGUID(ID) <> 0 then raise Exception.Create('Cannot create settings transaction ID');
    TempName := FFileName + '.' + GUIDToString(ID) + '.tmp';
    FIni.UpdateFile;
    Output := TFileStream.Create(TempName, fmCreate);
    try
      FMemory.Position := 0; Output.CopyFrom(FMemory, 0);
      if not FlushFileBuffers(Output.Handle) then RaiseLastOSError;
    finally Output.Free; end;
    SourceWide := UnicodeString(TempName); TargetWide := UnicodeString(FFileName);
    LastError := 0;
    for Attempt := 0 to 5 do begin
      if MoveFileExW(PWideChar(SourceWide),PWideChar(TargetWide),MOVEFILE_REPLACE_EXISTING) then begin
        Result := True; FWarning := ''; Exit;
      end;
      LastError := GetLastError;
      if Attempt < 5 then Sleep(30);
    end;
    FWarning := SysErrorMessage(LastError);
  except on E: Exception do FWarning := E.Message; end;
  if (TempName <> '') and FileExists(TempName) then SysUtils.DeleteFile(TempName);
end;

end.
