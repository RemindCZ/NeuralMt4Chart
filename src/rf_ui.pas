unit rf_ui;

{$mode objfpc}{$H+}{$codepage utf8}

interface

uses Classes, SysUtils, Forms, Controls, Grids, Math;

procedure ScaleDesktopForm(Form: TForm; TargetPPI: Integer);
function UI(Control: TControl; Value: Integer): Integer;

implementation

function UI(Control: TControl; Value: Integer): Integer;
var Form: TCustomForm; PPI: Integer;
begin
  Form := GetParentForm(Control); PPI := Screen.PixelsPerInch;
  if Assigned(Form) then PPI := Form.PixelsPerInch;
  Result := Round(Value*PPI/96);
end;

procedure ScaleDesktopForm(Form: TForm; TargetPPI: Integer);
  procedure ScaleGrid(Control: TControl);
  var I, RowHeight: Integer; Grid: TStringGrid;
  begin
    if Control is TStringGrid then begin
      Grid := TStringGrid(Control); RowHeight := Grid.DefaultRowHeight;
      for I := 0 to Grid.ColCount-1 do Grid.ColWidths[I] := Round(Grid.ColWidths[I]*TargetPPI/96);
      Grid.DefaultColWidth := Round(Grid.DefaultColWidth*TargetPPI/96);
      Grid.DefaultRowHeight := Round(RowHeight*TargetPPI/96);
    end;
    if Control is TWinControl then
      for I := 0 to TWinControl(Control).ControlCount-1 do ScaleGrid(TWinControl(Control).Controls[I]);
  end;
begin
  if TargetPPI < 96 then TargetPPI := 96;
  if TargetPPI <> 96 then begin
    Form.ScaleBy(TargetPPI,96);
    { ScaleBy v LCL 1.6 nezna rozmery bunek tabulky. }
    ScaleGrid(Form);
  end;
  Form.PixelsPerInch := TargetPPI;
  Form.Constraints.MinWidth := Min(Form.Constraints.MinWidth,Screen.WorkAreaWidth-32);
  Form.Constraints.MinHeight := Min(Form.Constraints.MinHeight,Screen.WorkAreaHeight-32);
  Form.Width := Min(Form.Width,Screen.WorkAreaWidth-32);
  Form.Height := Min(Form.Height,Screen.WorkAreaHeight-32);
end;

end.
