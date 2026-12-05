unit rf_checkpoint;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, rf_types, rf_io;

procedure WriteCheckpoint(const FileName: string; Header: TMemoryStream;
  const Weights, Momentum: TVector);
function ReadCheckpoint(const FileName: string; Header: TMemoryStream;
  out Weights, Momentum: TVector): Boolean;

implementation

const Magic: array[0..7] of AnsiChar = ('R','M','D','N','N','3',#13,#10);
  MaxParameters = 16777216;
  MaxHeader = 65536;
type TPrefix = packed record
  Signature: array[0..7] of AnsiChar;
  HeaderBytes, WeightCount, MomentumCount, CRC: LongWord;
end;
var CRCTable: array[0..255] of LongWord;

function UpdateCRC(CRC: LongWord; Data: Pointer; Count: SizeInt): LongWord;
var P: PByte; I: SizeInt;
begin
  P := Data; Result := CRC;
  for I := 0 to Count - 1 do begin
    Result := CRCTable[(Result xor P^) and $FF] xor (Result shr 8); Inc(P);
  end;
end;

function ContentCRC(Header: TMemoryStream; const W, M: TVector): LongWord;
begin
  Result := UpdateCRC($FFFFFFFF, Header.Memory, Header.Size);
  if Length(W) > 0 then Result := UpdateCRC(Result, @W[0], Length(W) * SizeOf(Double));
  if Length(M) > 0 then Result := UpdateCRC(Result, @M[0], Length(M) * SizeOf(Double));
  Result := not Result;
end;

procedure ValidateVector(const Values: TVector);
var I: Integer;
begin
  for I := 0 to High(Values) do
    if not Finite(Values[I]) then raise Exception.Create('Non-finite checkpoint parameter');
end;

procedure WriteCheckpoint(const FileName: string; Header: TMemoryStream;
  const Weights, Momentum: TVector);
var Prefix: TPrefix; Output: TFileStream; TempName: string;
begin
  if (Header.Size < 1) or (Header.Size > MaxHeader) or
    (Length(Weights) < 1) or (Length(Weights) > MaxParameters) or
    ((Length(Momentum) <> 0) and (Length(Momentum) <> Length(Weights))) then
    raise Exception.Create('Invalid checkpoint dimensions');
  ValidateVector(Weights); ValidateVector(Momentum);
  Prefix.Signature := Magic; Prefix.HeaderBytes := Header.Size;
  Prefix.WeightCount := Length(Weights); Prefix.MomentumCount := Length(Momentum);
  Prefix.CRC := ContentCRC(Header, Weights, Momentum);
  TempName := TransactionName(FileName); Output := nil;
  try
    Output := TFileStream.Create(TempName, fmCreate);
    Output.WriteBuffer(Prefix, SizeOf(Prefix)); Header.Position := 0;
    Output.CopyFrom(Header, Header.Size);
    Output.WriteBuffer(Weights[0], Length(Weights) * SizeOf(Double));
    if Length(Momentum) > 0 then Output.WriteBuffer(Momentum[0], Length(Momentum) * SizeOf(Double));
    CommitFile(Output, TempName, FileName);
  finally Output.Free; if FileExists(TempName) then DeleteFile(TempName); end;
end;

function ReadCheckpoint(const FileName: string; Header: TMemoryStream;
  out Weights, Momentum: TVector): Boolean;
var Input: TFileStream; Prefix: TPrefix; Size: Int64;
begin
  Result := False; Weights := nil; Momentum := nil; Header.Clear;
  Input := OpenSharedRead(FileName);
  try
    if Input.Size < SizeOf(Magic) then Exit;
    Input.ReadBuffer(Prefix.Signature, SizeOf(Magic));
    if not CompareMem(@Prefix.Signature[0], @Magic[0], SizeOf(Magic)) then Exit;
    Input.Position := 0; Input.ReadBuffer(Prefix, SizeOf(Prefix));
    if (Prefix.HeaderBytes < 1) or (Prefix.HeaderBytes > MaxHeader) or
      (Prefix.WeightCount < 1) or (Prefix.WeightCount > MaxParameters) or
      ((Prefix.MomentumCount <> 0) and (Prefix.MomentumCount <> Prefix.WeightCount)) then
      raise Exception.Create('Invalid checkpoint dimensions');
    Size := SizeOf(Prefix) + Int64(Prefix.HeaderBytes) +
      (Int64(Prefix.WeightCount) + Prefix.MomentumCount) * SizeOf(Double);
    if Input.Size <> Size then raise Exception.Create('Truncated checkpoint or trailing data');
    Header.CopyFrom(Input, Prefix.HeaderBytes); Header.Position := 0;
    SetLength(Weights, Prefix.WeightCount); SetLength(Momentum, Prefix.MomentumCount);
    Input.ReadBuffer(Weights[0], Length(Weights) * SizeOf(Double));
    if Length(Momentum) > 0 then Input.ReadBuffer(Momentum[0], Length(Momentum) * SizeOf(Double));
    if ContentCRC(Header, Weights, Momentum) <> Prefix.CRC then raise Exception.Create('Checkpoint checksum mismatch');
    ValidateVector(Weights); ValidateVector(Momentum);
    Result := True;
  finally Input.Free; end;
end;

procedure PrepareCRC;
var I, J: Integer; C: LongWord;
begin
  for I := 0 to 255 do begin
    C := I;
    for J := 1 to 8 do if (C and 1) <> 0 then C := (C shr 1) xor $EDB88320 else C := C shr 1;
    CRCTable[I] := C;
  end;
end;

initialization
  PrepareCRC;
end.
