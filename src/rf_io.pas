unit rf_io;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Windows;

function OpenSharedRead(const FileName: string): TFileStream;
function TransactionName(const FileName: string): string;
procedure CommitFile(var Output: TFileStream; const TempName, FileName: string);

type
  TSharedTextReader = class
  private
    FStream: TFileStream;
    FBuffer: array[0..8191] of AnsiChar;
    FPosition, FCount: Integer;
  public
    constructor Create(const FileName: string);
    destructor Destroy; override;
    function ReadLine(out Line: string): Boolean;
  end;

implementation

function OpenSharedRead(const FileName: string): TFileStream;
var Attempt: Integer;
begin
  for Attempt := 0 to 5 do
    try Exit(TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite));
    except on E: EFOpenError do begin
      if Attempt = 5 then raise;
      Sleep(30);
    end; end;
  Result := nil;
end;

function TransactionName(const FileName: string): string;
var ID: TGUID;
begin
  if CreateGUID(ID) <> 0 then raise Exception.Create('Cannot create file transaction ID');
  Result := FileName + '.' + GUIDToString(ID) + '.tmp';
end;

procedure CommitFile(var Output: TFileStream; const TempName, FileName: string);
var Attempt, Error: Integer; SourceWide, TargetWide: UnicodeString;
begin
  if not FlushFileBuffers(Output.Handle) then RaiseLastOSError;
  FreeAndNil(Output);
  SourceWide := UTF8Decode(TempName); TargetWide := UTF8Decode(FileName);
  for Attempt := 0 to 5 do begin
    if MoveFileExW(PWideChar(SourceWide), PWideChar(TargetWide), MOVEFILE_REPLACE_EXISTING) then Exit;
    Error := GetLastError;
    if Attempt < 5 then Sleep(30);
  end;
  raise EOSError.CreateFmt('Cannot replace %s: %s', [FileName, SysErrorMessage(Error)]);
end;

constructor TSharedTextReader.Create(const FileName: string);
begin inherited Create; FStream := OpenSharedRead(FileName); end;

destructor TSharedTextReader.Destroy;
begin FStream.Free; inherited Destroy; end;

function TSharedTextReader.ReadLine(out Line: string): Boolean;
var N, Capacity: Integer; C: AnsiChar;
begin
  N := 0; Capacity := 256; SetLength(Line, Capacity); Result := False;
  while True do begin
    if FPosition = FCount then begin
      FCount := FStream.Read(FBuffer, SizeOf(FBuffer)); FPosition := 0;
      if FCount = 0 then Break;
    end;
    C := FBuffer[FPosition]; Inc(FPosition); Result := True;
    if C = #10 then Break;
    if N = Capacity then begin
      if Capacity >= 65536 then raise Exception.Create('CSV line exceeds 64 KiB');
      Capacity := Capacity * 2; SetLength(Line, Capacity);
    end;
    Inc(N); Line[N] := C;
  end;
  if (N > 0) and (Line[N] = #13) then Dec(N);
  SetLength(Line, N);
end;

end.
