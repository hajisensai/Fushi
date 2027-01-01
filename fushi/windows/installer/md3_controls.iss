// Painting keeps the native HWNDs: buttons, check boxes (switch rows) and radio
// buttons (choice cards) still own their caption, checked state, tab stop,
// accelerator and accessibility tree; surfaces leave their child edits intact.
// Shared by Setup and Uninstall, so nothing here may touch WizardForm.
// Inno 6.7.3 ships a 32-bit Setup runtime, including on 64-bit Windows.
type
  TMd3NativeInt = Longint;
  TMd3NativeUInt = Longword;

type
  TMd3PaintStruct = record
    DC: THandle;
    Erase: Integer;
    PaintRect: TRect;
    Restore: Integer;
    IncUpdate: Integer;
    Reserved: array[0..31] of Byte;
  end;
  TMd3GdiplusInput = record
    Version: Cardinal;
    DebugCallback: TMd3NativeUInt;
    SuppressBackgroundThread: Integer;
    SuppressExternalCodecs: Integer;
  end;
  TMd3MouseTracking = record
    Size: Cardinal;
    Flags: Cardinal;
    Wnd: THandle;
    HoverTime: Cardinal;
  end;
  TMd3Control = record
    Wnd: THandle;
    Kind: Integer;
    Hover: Boolean;
    Rtl: Boolean;
    { Second line and right-hand text of switch rows and choice cards. }
    Detail: String;
    Trailing: String;
    { Scene only: positions run from 0 (left end) to 1 (right end). }
    Position: Extended;
    Target: Extended;
    FaceRight: Boolean;
    Moving: Boolean;
  end;

const
  Md3KindPrimary = 1;
  Md3KindTonal = 2;
  Md3KindText = 3;
  Md3KindDanger = 4;
  Md3KindCard = 5;
  Md3KindErrorCard = 6;
  Md3KindSwitch = 7;
  Md3KindChoice = 8;
  Md3KindDangerChoice = 9;
  Md3KindScene = 10;
  Md3SceneTimerId = 1;
  Md3WmTimer = $0113;
  Md3ButtonSubclassId = 6473;
  Md3WmPaint = $000F;
  Md3WmEraseBackground = $0014;
  Md3WmPrintClient = $0318;
  Md3WmNcDestroy = $0082;
  Md3WmMouseMove = $0200;
  Md3WmMouseLeave = $02A3;
  Md3BmGetState = $00F2;
  Md3BstPushed = $0004;

var
  Md3GdiplusToken: TMd3NativeUInt;
  Md3ButtonCallback: TMd3NativeInt;
  Md3Controls: array of TMd3Control;
  Md3Mascot: TMd3NativeUInt;

function Md3SetWindowSubclass(Wnd: THandle; Callback: TMd3NativeInt;
  SubclassId, RefData: TMd3NativeUInt): Integer;
  external 'SetWindowSubclass@comctl32.dll stdcall';
function Md3RemoveWindowSubclass(Wnd: THandle; Callback: TMd3NativeInt;
  SubclassId: TMd3NativeUInt): Integer;
  external 'RemoveWindowSubclass@comctl32.dll stdcall';
function Md3DefSubclassProc(Wnd: THandle; Msg: Cardinal;
  WParam: TMd3NativeUInt; LParam: TMd3NativeInt): TMd3NativeInt;
  external 'DefSubclassProc@comctl32.dll stdcall';
function Md3BeginPaint(Wnd: THandle; var Paint: TMd3PaintStruct): THandle;
  external 'BeginPaint@user32.dll stdcall';
function Md3EndPaint(Wnd: THandle; var Paint: TMd3PaintStruct): Integer;
  external 'EndPaint@user32.dll stdcall';
function Md3GetClientRect(Wnd: THandle; var Bounds: TRect): Integer;
  external 'GetClientRect@user32.dll stdcall';
function Md3IsWindowEnabled(Wnd: THandle): Integer;
  external 'IsWindowEnabled@user32.dll stdcall';
function Md3GetFocus(): THandle;
  external 'GetFocus@user32.dll stdcall';
function Md3GetWindowText(Wnd: THandle; Text: String; MaxCount: Integer): Integer;
  external 'GetWindowTextW@user32.dll stdcall';
function Md3SendMessage(Wnd: THandle; Msg: Cardinal;
  WParam: TMd3NativeUInt; LParam: TMd3NativeInt): TMd3NativeInt;
  external 'SendMessageW@user32.dll stdcall';
function Md3TrackMouseEvent(var Tracking: TMd3MouseTracking): Integer;
  external 'TrackMouseEvent@user32.dll stdcall';
function Md3InvalidateRect(Wnd: THandle; Bounds: TMd3NativeUInt;
  Erase: Integer): Integer;
  external 'InvalidateRect@user32.dll stdcall';
function Md3CreateSolidBrush(Color: TColor): THandle;
  external 'CreateSolidBrush@gdi32.dll stdcall';
function Md3DeleteObject(Obj: THandle): Integer;
  external 'DeleteObject@gdi32.dll stdcall';
function Md3FillRect(DC: THandle; var Bounds: TRect; Brush: THandle): Integer;
  external 'FillRect@user32.dll stdcall';
function Md3SaveDC(DC: THandle): Integer;
  external 'SaveDC@gdi32.dll stdcall';
function Md3RestoreDC(DC: THandle; Saved: Integer): Integer;
  external 'RestoreDC@gdi32.dll stdcall';
function Md3SelectObject(DC, Obj: THandle): THandle;
  external 'SelectObject@gdi32.dll stdcall';
function Md3SetBkMode(DC: THandle; Mode: Integer): Integer;
  external 'SetBkMode@gdi32.dll stdcall';
function Md3SetTextColor(DC: THandle; Color: TColor): TColor;
  external 'SetTextColor@gdi32.dll stdcall';
function Md3DrawText(DC: THandle; Text: String; Count: Integer;
  var Bounds: TRect; Format: Cardinal): Integer;
  external 'DrawTextW@user32.dll stdcall';
function Md3GdiplusStartup(var Token: TMd3NativeUInt;
  var Input: TMd3GdiplusInput; Output: TMd3NativeUInt): Integer;
  external 'GdiplusStartup@gdiplus.dll stdcall';
procedure Md3GdiplusShutdown(Token: TMd3NativeUInt);
  external 'GdiplusShutdown@gdiplus.dll stdcall';
function Md3CreateGraphics(DC: THandle; var Graphics: TMd3NativeUInt): Integer;
  external 'GdipCreateFromHDC@gdiplus.dll stdcall';
function Md3DeleteGraphics(Graphics: TMd3NativeUInt): Integer;
  external 'GdipDeleteGraphics@gdiplus.dll stdcall';
function Md3SetSmoothingMode(Graphics: TMd3NativeUInt; Mode: Integer): Integer;
  external 'GdipSetSmoothingMode@gdiplus.dll stdcall';
function Md3CreatePath(FillMode: Integer; var Path: TMd3NativeUInt): Integer;
  external 'GdipCreatePath@gdiplus.dll stdcall';
function Md3AddPathArc(Path: TMd3NativeUInt; X, Y, Width, Height: Integer;
  StartAngle, SweepAngle: Single): Integer;
  external 'GdipAddPathArcI@gdiplus.dll stdcall';
function Md3ClosePath(Path: TMd3NativeUInt): Integer;
  external 'GdipClosePathFigure@gdiplus.dll stdcall';
function Md3AddPathLine(Path: TMd3NativeUInt; X1, Y1, X2, Y2: Integer): Integer;
  external 'GdipAddPathLineI@gdiplus.dll stdcall';
function Md3DeletePath(Path: TMd3NativeUInt): Integer;
  external 'GdipDeletePath@gdiplus.dll stdcall';
function Md3CreateGdiBrush(Color: Cardinal; var Brush: TMd3NativeUInt): Integer;
  external 'GdipCreateSolidFill@gdiplus.dll stdcall';
function Md3DeleteGdiBrush(Brush: TMd3NativeUInt): Integer;
  external 'GdipDeleteBrush@gdiplus.dll stdcall';
function Md3FillPath(Graphics, Brush, Path: TMd3NativeUInt): Integer;
  external 'GdipFillPath@gdiplus.dll stdcall';
function Md3CreatePen(Color: Cardinal; Width: Single; UnitType: Integer;
  var Pen: TMd3NativeUInt): Integer;
  external 'GdipCreatePen1@gdiplus.dll stdcall';
function Md3DeletePen(Pen: TMd3NativeUInt): Integer;
  external 'GdipDeletePen@gdiplus.dll stdcall';
function Md3DrawPath(Graphics, Pen, Path: TMd3NativeUInt): Integer;
  external 'GdipDrawPath@gdiplus.dll stdcall';

function Md3AddPathEllipse(Path: TMd3NativeUInt; X, Y, Width, Height: Integer): Integer;
  external 'GdipAddPathEllipseI@gdiplus.dll stdcall';
function Md3FillEllipse(Graphics, Brush: TMd3NativeUInt; X, Y, Width, Height: Single): Integer;
  external 'GdipFillEllipse@gdiplus.dll stdcall';
function Md3DrawLine(Graphics, Pen: TMd3NativeUInt; X1, Y1, X2, Y2: Single): Integer;
  external 'GdipDrawLine@gdiplus.dll stdcall';
function Md3SetPenStartCap(Pen: TMd3NativeUInt; Cap: Integer): Integer;
  external 'GdipSetPenStartCap@gdiplus.dll stdcall';
function Md3SetPenEndCap(Pen: TMd3NativeUInt; Cap: Integer): Integer;
  external 'GdipSetPenEndCap@gdiplus.dll stdcall';
function Md3LoadImage(FileName: String; var Image: TMd3NativeUInt): Integer;
  external 'GdipCreateBitmapFromFile@gdiplus.dll stdcall';
function Md3DisposeImage(Image: TMd3NativeUInt): Integer;
  external 'GdipDisposeImage@gdiplus.dll stdcall';
function Md3SetInterpolation(Graphics: TMd3NativeUInt; Mode: Integer): Integer;
  external 'GdipSetInterpolationMode@gdiplus.dll stdcall';
function Md3DrawImage(Graphics, Image: TMd3NativeUInt; X, Y, Width, Height: Single): Integer;
  external 'GdipDrawImageRect@gdiplus.dll stdcall';
function Md3CreateCompatibleDC(DC: THandle): THandle;
  external 'CreateCompatibleDC@gdi32.dll stdcall';
function Md3CreateCompatibleBitmap(DC: THandle; Width, Height: Integer): THandle;
  external 'CreateCompatibleBitmap@gdi32.dll stdcall';
function Md3DeleteDC(DC: THandle): Integer;
  external 'DeleteDC@gdi32.dll stdcall';
function Md3BitBlt(Dest: THandle; X, Y, Width, Height: Integer; Source: THandle;
  SourceX, SourceY: Integer; Rop: Cardinal): Integer;
  external 'BitBlt@gdi32.dll stdcall';
function Md3SetTimer(Wnd: THandle; Id: TMd3NativeUInt; Elapse: Cardinal;
  Callback: TMd3NativeUInt): TMd3NativeUInt;
  external 'SetTimer@user32.dll stdcall';
function Md3KillTimer(Wnd: THandle; Id: TMd3NativeUInt): Integer;
  external 'KillTimer@user32.dll stdcall';
function Md3UpdateWindow(Wnd: THandle): Integer;
  external 'UpdateWindow@user32.dll stdcall';
function Md3GetAnimationsEnabled(Action, Param: Cardinal; var Enabled: Integer;
  WinIni: Cardinal): Integer;
  external 'SystemParametersInfoW@user32.dll stdcall';

{ Palette, shared with the design of the app icon. Md3Surface equals [Setup]
  WizardBackColor / WizardBackColorDynamicDark. }
function Md3Pick(const Light, Dark: String): TColor;
begin
  if IsDarkInstallMode then
    Result := StrToColor(Dark)
  else
    Result := StrToColor(Light);
end;

function Md3Primary(): TColor;
begin
  Result := Md3Pick('#6750A4', '#CFBDFE');
end;

function Md3OnPrimary(): TColor;
begin
  Result := Md3Pick('#FFFFFF', '#36275D');
end;

function Md3PrimaryContainer(): TColor;
begin
  Result := Md3Pick('#E9E1FA', '#3B3150');
end;

function Md3OnPrimaryContainer(): TColor;
begin
  Result := Md3Pick('#33293A', '#ECE6F2');
end;

function Md3OnSurface(): TColor;
begin
  Result := Md3Pick('#33293A', '#ECE6F2');
end;

function Md3OnSurfaceVariant(): TColor;
begin
  Result := Md3Pick('#675C72', '#B3A9BF');
end;

function Md3Surface(): TColor;
begin
  Result := Md3Pick('#F6F3FC', '#18151D');
end;

function Md3SurfaceContainer(): TColor;
begin
  Result := Md3Pick('#FFFFFF', '#24202B');
end;

function Md3Outline(): TColor;
begin
  Result := Md3Pick('#E6E1EC', '#35303D');
end;

function Md3SwitchOff(): TColor;
begin
  Result := Md3Pick('#CDC5D8', '#50485C');
end;

function Md3Thread(): TColor;
begin
  Result := Md3Pick('#3E3040', '#CBBFDC');
end;

function Md3Error(): TColor;
begin
  Result := Md3Pick('#B3261E', '#FFB4AB');
end;

function Md3OnError(): TColor;
begin
  Result := Md3Pick('#FFFFFF', '#690005');
end;

function Md3ErrorContainer(): TColor;
begin
  Result := Md3Pick('#FBE9E7', '#3C2422');
end;

function Md3Argb(Color: TColor): Cardinal;
begin
  // TColor is COLORREF (BGR); GDI+ expects opaque ARGB.
  Result := $FF000000 or ((Color and $FF) shl 16) or
    (Color and $FF00) or ((Color shr 16) and $FF);
end;

function Md3Blend(Base, Overlay: TColor; Percent: Integer): TColor;
var
  R, G, B: Integer;
begin
  R := ((Base and $FF) * (100 - Percent) + (Overlay and $FF) * Percent) div 100;
  G := (((Base shr 8) and $FF) * (100 - Percent) +
    ((Overlay shr 8) and $FF) * Percent) div 100;
  B := (((Base shr 16) and $FF) * (100 - Percent) +
    ((Overlay shr 16) and $FF) * Percent) div 100;
  Result := R or (G shl 8) or (B shl 16);
end;

function Md3PillPath(const Bounds: TRect; Inset: Integer): TMd3NativeUInt;
var
  X, Y, W, H: Integer;
begin
  Result := 0;
  X := Bounds.Left + Inset;
  Y := Bounds.Top + Inset;
  W := Bounds.Right - Bounds.Left - 2 * Inset;
  H := Bounds.Bottom - Bounds.Top - 2 * Inset;
  if (W <= 0) or (H <= 0) then
    Exit;
  if Md3CreatePath(0, Result) <> 0 then
    Exit;
  Md3AddPathArc(Result, X, Y, H, H, 90, 180);
  Md3AddPathArc(Result, X + W - H, Y, H, H, 270, 180);
  Md3ClosePath(Result);
end;

function Md3RoundRectPath(const Bounds: TRect; Radius: Integer): TMd3NativeUInt;
var
  X, Y, W, H, Diameter: Integer;
begin
  Result := 0;
  X := Bounds.Left;
  Y := Bounds.Top;
  W := Bounds.Right - Bounds.Left;
  H := Bounds.Bottom - Bounds.Top;
  Diameter := Radius * 2;
  if Diameter > W then Diameter := W;
  if Diameter > H then Diameter := H;
  if (W <= 0) or (H <= 0) or (Diameter <= 0) then
    Exit;
  if Md3CreatePath(0, Result) <> 0 then
    Exit;
  Md3AddPathArc(Result, X, Y, Diameter, Diameter, 180, 90);
  Md3AddPathArc(Result, X + W - Diameter, Y, Diameter, Diameter, 270, 90);
  Md3AddPathArc(Result, X + W - Diameter, Y + H - Diameter, Diameter, Diameter, 0, 90);
  Md3AddPathArc(Result, X, Y + H - Diameter, Diameter, Diameter, 90, 90);
  Md3ClosePath(Result);
end;

procedure Md3FillRound(Graphics: TMd3NativeUInt; const Bounds: TRect; Radius: Integer;
  Color: TColor);
var
  Path, Fill: TMd3NativeUInt;
begin
  Path := Md3RoundRectPath(Bounds, Radius);
  if Path = 0 then Exit;
  Fill := 0;
  if Md3CreateGdiBrush(Md3Argb(Color), Fill) = 0 then
  begin
    Md3FillPath(Graphics, Fill, Path);
    Md3DeleteGdiBrush(Fill);
  end;
  Md3DeletePath(Path);
end;

procedure Md3StrokeRound(Graphics: TMd3NativeUInt; const Bounds: TRect; Radius, Width: Integer;
  Color: TColor);
var
  Path, Pen: TMd3NativeUInt;
begin
  Path := Md3RoundRectPath(Bounds, Radius);
  if Path = 0 then Exit;
  Pen := 0;
  if Md3CreatePen(Md3Argb(Color), Width, 2, Pen) = 0 then
  begin
    Md3DrawPath(Graphics, Pen, Path);
    Md3DeletePen(Pen);
  end;
  Md3DeletePath(Path);
end;

function Md3Inset(const Bounds: TRect; Amount: Integer): TRect;
begin
  Result.Left := Bounds.Left + Amount;
  Result.Top := Bounds.Top + Amount;
  Result.Right := Bounds.Right - Amount;
  Result.Bottom := Bounds.Bottom - Amount;
end;

{ Arabic: the wizard is mirrored, so painted rows mirror inside their control. }
function Md3Mirror(const R, Within: TRect; Rtl: Boolean): TRect;
begin
  Result := R;
  if Rtl then
  begin
    Result.Left := Within.Left + Within.Right - R.Right;
    Result.Right := Within.Left + Within.Right - R.Left;
  end;
end;

procedure Md3PaintBackground(DC: THandle; const Bounds: TRect; Color: TColor);
var
  Brush: THandle;
  Area: TRect;
begin
  Area := Bounds;
  Brush := Md3CreateSolidBrush(Color);
  Md3FillRect(DC, Area, Brush);
  Md3DeleteObject(Brush);
end;

function Md3NewCanvas(DC: THandle): TMd3NativeUInt;
begin
  Result := 0;
  if Md3CreateGraphics(DC, Result) = 0 then
    Md3SetSmoothingMode(Result, 4)
  else
    Result := 0;
end;

procedure Md3PaintSurface(Index: Integer; DC: THandle);
var
  Bounds: TRect;
  Graphics: TMd3NativeUInt;
  Color: TColor;
begin
  Md3GetClientRect(Md3Controls[Index].Wnd, Bounds);
  Md3PaintBackground(DC, Bounds, Md3Surface);
  Graphics := Md3NewCanvas(DC);
  if Graphics = 0 then Exit;
  Color := Md3SurfaceContainer;
  if Md3Controls[Index].Kind = Md3KindErrorCard then Color := Md3ErrorContainer;
  Md3FillRound(Graphics, Md3Inset(Bounds, 1), ScaleY(14), Color);
  if Md3Controls[Index].Kind = Md3KindCard then
    Md3StrokeRound(Graphics, Md3Inset(Bounds, 1), ScaleY(14), 1, Md3Outline);
  Md3DeleteGraphics(Graphics);
end;

function Md3WindowText(Wnd: THandle): String;
var
  Count: Integer;
begin
  Count := Md3SendMessage(Wnd, $000E, 0, 0); // WM_GETTEXTLENGTH
  Result := StringOfChar(#0, Count + 1);
  Count := Md3GetWindowText(Wnd, Result, Length(Result));
  SetLength(Result, Count);
end;

function Md3CaptionWithoutHiddenAccelerator(const Caption: String): String;
var
  I: Integer;
  Letter: String;
begin
  Result := Caption;
  I := Length(Result) - 3;
  while I > 0 do
  begin
    if (Copy(Result, I, 2) = '(&') and (Copy(Result, I + 3, 1) = ')') then
    begin
      Letter := Uppercase(Copy(Result, I + 2, 1));
      if (Letter >= 'A') and (Letter <= 'Z') then
        Delete(Result, I, 4);
    end;
    I := I - 1;
  end;
end;

{ Title, optional second line and optional right-hand text, centred as a block. }
procedure Md3PaintRowText(Index: Integer; DC: THandle; const Area: TRect;
  Enabled: Boolean);
var
  Title, Detail: TFont;
  TitleBox, DetailBox, Measure: TRect;
  TitleHeight, DetailHeight, Top, Side, Flags: Integer;
  Text: String;
  Muted, Ink: TColor;
begin
  Ink := Md3OnSurface;
  Muted := Md3OnSurfaceVariant;
  if not Enabled then
  begin
    Ink := Md3Blend(Md3SurfaceContainer, Ink, 45);
    Muted := Md3Blend(Md3SurfaceContainer, Muted, 80);
  end;
  Flags := $0800; // NOPREFIX
  Side := 0;
  if Md3Controls[Index].Rtl then
  begin
    Flags := Flags or $00020000; // RTLREADING
    Side := 2; // RIGHT
  end;
  Title := TFont.Create;
  Detail := TFont.Create;
  try
    Title.Name := Md3UiFontName('Segoe UI');
    Title.Size := 10;
    Title.Style := [fsBold];
    Detail.Name := Title.Name;
    Detail.Size := 9;
    Md3SetBkMode(DC, 1);
    TitleBox := Area;
    if Md3Controls[Index].Trailing <> '' then
    begin
      Text := Md3Controls[Index].Trailing;
      Md3SelectObject(DC, Detail.Handle);
      Measure := Area;
      Md3DrawText(DC, Text, Length(Text), Measure, Flags or $0400);
      if Md3Controls[Index].Rtl then
        TitleBox.Left := TitleBox.Left + Measure.Right - Measure.Left + ScaleX(12)
      else
        TitleBox.Right := TitleBox.Right - (Measure.Right - Measure.Left) - ScaleX(12);
    end;
    Text := Md3WindowText(Md3Controls[Index].Wnd);
    Md3SelectObject(DC, Title.Handle);
    Measure := TitleBox;
    TitleHeight := Md3DrawText(DC, Text, Length(Text), Measure, Flags or $0410);
    DetailHeight := 0;
    if Md3Controls[Index].Detail <> '' then
    begin
      Md3SelectObject(DC, Detail.Handle);
      Measure := Area;
      DetailHeight := Md3DrawText(DC, Md3Controls[Index].Detail,
        Length(Md3Controls[Index].Detail), Measure, Flags or $0410);
    end;
    Top := Area.Top + (Area.Bottom - Area.Top - TitleHeight - DetailHeight) div 2;
    TitleBox.Top := Top;
    TitleBox.Bottom := Top + TitleHeight;
    Md3SelectObject(DC, Title.Handle);
    Md3SetTextColor(DC, Ink);
    Md3DrawText(DC, Text, Length(Text), TitleBox, Flags or Side or $0010);
    Md3SelectObject(DC, Detail.Handle);
    Md3SetTextColor(DC, Muted);
    if Md3Controls[Index].Trailing <> '' then
    begin
      Measure := Area;
      Measure.Top := Top;
      Text := Md3Controls[Index].Trailing;
      Md3DrawText(DC, Text, Length(Text), Measure, Flags or (2 - Side));
    end;
    if DetailHeight > 0 then
    begin
      DetailBox := Area;
      DetailBox.Top := Top + TitleHeight;
      DetailBox.Bottom := DetailBox.Top + DetailHeight;
      Md3DrawText(DC, Md3Controls[Index].Detail, Length(Md3Controls[Index].Detail),
        DetailBox, Flags or Side or $0010);
    end;
  finally
    { The DC must let go of both fonts before they are freed. }
    Md3SelectObject(DC, Md3SendMessage(Md3Controls[Index].Wnd, $0031, 0, 0));
    Title.Free;
    Detail.Free;
  end;
end;

function Md3ShowsFocus(Wnd: THandle): Boolean;
begin
  { WM_QUERYUISTATE / UISF_HIDEFOCUS: the ring follows keyboard use only. }
  Result := (Md3GetFocus() = Wnd) and
    ((Md3SendMessage(Wnd, $0129, 0, 0) and 1) = 0);
end;

procedure Md3PaintSwitch(Index: Integer; DC: THandle);
var
  Wnd: THandle;
  Bounds, Track, Knob, Area: TRect;
  Graphics: TMd3NativeUInt;
  Checked: Boolean;
  Mid: Integer;
  Color: TColor;
begin
  Wnd := Md3Controls[Index].Wnd;
  Md3GetClientRect(Wnd, Bounds);
  Md3PaintBackground(DC, Bounds, Md3SurfaceContainer);
  Checked := Md3SendMessage(Wnd, $00F0, 0, 0) = 1; // BM_GETCHECK
  Graphics := Md3NewCanvas(DC);
  if Graphics <> 0 then
  begin
    Mid := (Bounds.Top + Bounds.Bottom) div 2;
    Track.Right := Bounds.Right - ScaleX(9);
    Track.Left := Track.Right - ScaleX(46);
    Track.Top := Mid - ScaleY(14);
    Track.Bottom := Track.Top + ScaleY(28);
    Knob.Top := Track.Top + ScaleY(3);
    Knob.Bottom := Track.Bottom - ScaleY(3);
    if Checked then
      Knob.Left := Track.Right - ScaleX(3) - (Knob.Bottom - Knob.Top)
    else
      Knob.Left := Track.Left + ScaleX(3);
    Knob.Right := Knob.Left + Knob.Bottom - Knob.Top;
    Color := Md3SwitchOff;
    if Checked then Color := Md3Primary;
    Md3FillRound(Graphics, Md3Mirror(Track, Bounds, Md3Controls[Index].Rtl), ScaleY(14), Color);
    Color := StrToColor('#FFFFFF');
    if Checked then Color := Md3OnPrimary;
    Md3FillRound(Graphics, Md3Mirror(Knob, Bounds, Md3Controls[Index].Rtl), ScaleY(11), Color);
    if Md3ShowsFocus(Wnd) then
      Md3StrokeRound(Graphics, Md3Mirror(Md3Inset(Track, -ScaleY(3)), Bounds,
        Md3Controls[Index].Rtl), ScaleY(17), ScaleY(2), Md3Primary);
    Md3DeleteGraphics(Graphics);
  end;
  Area := Bounds;
  Area.Left := ScaleX(13);
  Area.Right := Bounds.Right - ScaleX(71);
  Md3PaintRowText(Index, DC, Md3Mirror(Area, Bounds, Md3Controls[Index].Rtl), True);
end;

procedure Md3PaintChoice(Index: Integer; DC: THandle);
var
  Wnd: THandle;
  Bounds, Dot, Area: TRect;
  Graphics: TMd3NativeUInt;
  Checked, Enabled: Boolean;
  Mid: Integer;
  Accent: TColor;
begin
  Wnd := Md3Controls[Index].Wnd;
  Md3GetClientRect(Wnd, Bounds);
  Md3PaintBackground(DC, Bounds, Md3Surface);
  Checked := Md3SendMessage(Wnd, $00F0, 0, 0) = 1;
  Enabled := Md3IsWindowEnabled(Wnd) <> 0;
  Accent := Md3Primary;
  if Md3Controls[Index].Kind = Md3KindDangerChoice then Accent := Md3Error;
  Graphics := Md3NewCanvas(DC);
  if Graphics <> 0 then
  begin
    Md3FillRound(Graphics, Md3Inset(Bounds, ScaleY(2)), ScaleY(14), Md3SurfaceContainer);
    if Checked then
      Md3StrokeRound(Graphics, Md3Inset(Bounds, ScaleY(2)), ScaleY(14), ScaleY(2), Accent)
    else
      Md3StrokeRound(Graphics, Md3Inset(Bounds, ScaleY(2)), ScaleY(14), 1, Md3Outline);
    if Md3ShowsFocus(Wnd) then
      Md3StrokeRound(Graphics, Md3Inset(Bounds, ScaleY(6)), ScaleY(11), 1, Accent);
    Mid := (Bounds.Top + Bounds.Bottom) div 2;
    Dot.Left := ScaleX(19);
    Dot.Right := Dot.Left + ScaleY(20);
    Dot.Top := Mid - ScaleY(10);
    Dot.Bottom := Dot.Top + ScaleY(20);
    Dot := Md3Mirror(Dot, Bounds, Md3Controls[Index].Rtl);
    if Checked then
    begin
      Md3FillRound(Graphics, Dot, ScaleY(10), Accent);
      Md3FillRound(Graphics, Md3Inset(Dot, ScaleY(6)), ScaleY(4), Md3SurfaceContainer);
    end
    else
      Md3StrokeRound(Graphics, Md3Inset(Dot, 1), ScaleY(9), ScaleY(2), Md3SwitchOff);
    Md3DeleteGraphics(Graphics);
  end;
  Area := Bounds;
  Area.Left := ScaleX(54);
  Area.Right := Bounds.Right - ScaleX(20);
  Md3PaintRowText(Index, DC, Md3Mirror(Area, Bounds, Md3Controls[Index].Rtl), Enabled);
end;

{ The stitched line: needle holes everywhere, thread up to where the sea hare
  stands. Its position is the progress, so Setup and Uninstall share this. }
procedure Md3DrawScene(Index: Integer; DC: THandle; const Bounds: TRect);
var
  Graphics, Thread, Hole: TMd3NativeUInt;
  Unit_, W, H, X1, X2, Y1, Y2, HareW, HareH, HareX, Front, DrawX, DrawW: Extended;
  Stitch: Integer;
  Sewn, Right: Boolean;
begin
  Md3PaintBackground(DC, Bounds, Md3Surface);
  Graphics := Md3NewCanvas(DC);
  if Graphics = 0 then Exit;
  W := Bounds.Right;
  H := Bounds.Bottom;
  Unit_ := W / 680;
  HareW := 148;
  if H > 200 * Unit_ then HareW := 222;
  HareH := HareW * 238 / 326;
  HareX := 8 + Md3Controls[Index].Position * (664 - HareW);
  Front := HareX + HareW / 2;
  Thread := 0;
  Hole := 0;
  Md3CreatePen(Md3Argb(Md3Thread), 5 * Unit_, 2, Thread);
  Md3SetPenStartCap(Thread, 2);
  Md3SetPenEndCap(Thread, 2);
  Md3CreateGdiBrush(Md3Argb(Md3Blend(Md3Surface, Md3Thread, 24)), Hole);
  for Stitch := 0 to 19 do
  begin
    X1 := Stitch * 34 + 8;
    X2 := X1 + 18;
    Y1 := H / Unit_ - 24 + 4 * Sin(X1 / 95);
    Y2 := H / Unit_ - 24 + 4 * Sin(X2 / 95);
    Sewn := (Md3Controls[Index].Position >= 0) and
      ((Md3Controls[Index].Position >= 0.999) or (X2 < Front));
    if Md3Controls[Index].Rtl then
    begin
      X1 := 680 - X1;
      X2 := 680 - X2;
    end;
    if Sewn then
      Md3DrawLine(Graphics, Thread, X1 * Unit_, Y1 * Unit_, X2 * Unit_, Y2 * Unit_)
    else
    begin
      Md3FillEllipse(Graphics, Hole, (X1 - 2) * Unit_, (Y1 - 2) * Unit_, 4 * Unit_, 4 * Unit_);
      Md3FillEllipse(Graphics, Hole, (X2 - 2) * Unit_, (Y2 - 2) * Unit_, 4 * Unit_, 4 * Unit_);
    end;
  end;
  Md3DeletePen(Thread);
  Md3DeleteGdiBrush(Hole);
  if Md3Mascot <> 0 then
  begin
    Md3SetInterpolation(Graphics, 7);
    Right := Md3Controls[Index].FaceRight;
    if Md3Controls[Index].Rtl then
    begin
      HareX := 680 - HareX - HareW;
      Right := not Right;
    end;
    Y1 := H / Unit_ - 24 + 4 * Sin(Front / 95) + HareH * 0.09 - HareH;
    { The artwork faces left; a negative width mirrors it. }
    DrawX := HareX;
    DrawW := HareW;
    if Right then
    begin
      DrawX := HareX + HareW;
      DrawW := -HareW;
    end;
    Md3DrawImage(Graphics, Md3Mascot, DrawX * Unit_, Y1 * Unit_, DrawW * Unit_, HareH * Unit_);
  end;
  Md3DeleteGraphics(Graphics);
end;

procedure Md3PaintScene(Index: Integer; DC: THandle);
var
  Bounds: TRect;
  Memory, Bitmap, Previous: THandle;
begin
  Md3GetClientRect(Md3Controls[Index].Wnd, Bounds);
  if (Bounds.Right <= 0) or (Bounds.Bottom <= 0) then Exit;
  Memory := Md3CreateCompatibleDC(DC);
  Bitmap := Md3CreateCompatibleBitmap(DC, Bounds.Right, Bounds.Bottom);
  Previous := Md3SelectObject(Memory, Bitmap);
  try
    Md3DrawScene(Index, Memory, Bounds);
    Md3BitBlt(DC, 0, 0, Bounds.Right, Bounds.Bottom, Memory, 0, 0, $00CC0020);
  finally
    Md3SelectObject(Memory, Previous);
    Md3DeleteObject(Bitmap);
    Md3DeleteDC(Memory);
  end;
end;

function Md3AnimationsEnabled(): Boolean;
var
  Enabled: Integer;
begin
  Enabled := 1;
  Md3GetAnimationsEnabled($1042, 0, Enabled, 0); // SPI_GETCLIENTAREAANIMATION
  Result := Enabled <> 0;
end;

{ One frame toward the target; the timer stops itself on arrival. }
procedure Md3StepScene(Index: Integer);
var
  Gap: Extended;
begin
  Gap := Md3Controls[Index].Target - Md3Controls[Index].Position;
  if Abs(Gap) < 0.002 then
  begin
    Md3Controls[Index].Position := Md3Controls[Index].Target;
    Md3Controls[Index].Moving := False;
    Md3KillTimer(Md3Controls[Index].Wnd, Md3SceneTimerId);
  end
  else
    Md3Controls[Index].Position := Md3Controls[Index].Position + Gap * 0.22;
  Md3InvalidateRect(Md3Controls[Index].Wnd, 0, 0);
end;

procedure Md3PaintButton(Index: Integer; DC: THandle);
var
  Wnd, Brush: THandle;
  Bounds, TextBounds: TRect;
  Backdrop: TColor;
  Graphics, Path, Fill, Pen, FocusPath: TMd3NativeUInt;
  FillColor, TextColor: TColor;
  Caption: String;
  Enabled, Focused, Pressed: Boolean;
  SavedDC, TextFlags: Integer;
begin
  Wnd := Md3Controls[Index].Wnd;
  { Detail marks the buttons that sit on a card instead of the page. }
  Backdrop := Md3Surface;
  if Md3Controls[Index].Detail = 'card' then Backdrop := Md3SurfaceContainer;
  Md3GetClientRect(Wnd, Bounds);
  Enabled := Md3IsWindowEnabled(Wnd) <> 0;
  Focused := (Md3GetFocus() = Wnd) and Enabled;
  Pressed := (Md3SendMessage(Wnd, Md3BmGetState, 0, 0) and Md3BstPushed) <> 0;
  if Md3Controls[Index].Kind = Md3KindText then
  begin
    FillColor := Md3Surface;
    TextColor := Md3Primary;
  end
  else if Md3Controls[Index].Kind = Md3KindPrimary then
  begin
    FillColor := Md3Primary;
    TextColor := Md3OnPrimary;
  end
  else if Md3Controls[Index].Kind = Md3KindDanger then
  begin
    FillColor := Md3Error;
    TextColor := Md3OnError;
  end
  else
  begin
    FillColor := Md3PrimaryContainer;
    TextColor := Md3OnPrimaryContainer;
  end;
  if not Enabled then
  begin
    if Md3Controls[Index].Kind = Md3KindText then
      FillColor := Md3Surface
    else
      FillColor := Md3Blend(Md3Surface, Md3OnSurface, 12);
    TextColor := Md3Blend(Md3Surface, Md3OnSurface, 38);
  end
  else if Pressed then
    FillColor := Md3Blend(FillColor, TextColor, 12)
  else if Focused then
    FillColor := Md3Blend(FillColor, TextColor, 8)
  else if Md3Controls[Index].Hover then
    FillColor := Md3Blend(FillColor, TextColor, 8);

  SavedDC := Md3SaveDC(DC);
  try
    Brush := Md3CreateSolidBrush(Backdrop);
    Md3FillRect(DC, Bounds, Brush);
    Md3DeleteObject(Brush);
    Graphics := 0;
    if Md3CreateGraphics(DC, Graphics) = 0 then
    begin
      try
        Md3SetSmoothingMode(Graphics, 4); // AntiAlias: no binary window-region edge.
        Path := Md3PillPath(Bounds, ScaleY(1));
        if Path <> 0 then
        begin
          Fill := 0;
          if Md3CreateGdiBrush(Md3Argb(FillColor), Fill) = 0 then
          begin
            Md3FillPath(Graphics, Fill, Path);
            Md3DeleteGdiBrush(Fill);
          end;
          Md3DeletePath(Path);
        end;
        if Focused then
        begin
          FocusPath := Md3PillPath(Bounds, ScaleY(1));
          if FocusPath <> 0 then
          begin
            Pen := 0;
            if Md3CreatePen(Md3Argb(Md3Primary), ScaleY(1), 2, Pen) = 0 then
            begin
              Md3DrawPath(Graphics, Pen, FocusPath);
              Md3DeletePen(Pen);
            end;
            Md3DeletePath(FocusPath);
          end;
        end;
      finally
        Md3DeleteGraphics(Graphics);
      end;
    end;
    // Fetch live native text/font each paint: Inno changes Next to Install/Finish.
    Caption := Md3WindowText(Wnd);
    Md3SelectObject(DC, Md3SendMessage(Wnd, $0031, 0, 0)); // WM_GETFONT
    Md3SetTextColor(DC, TextColor);
    Md3SetBkMode(DC, 1); // TRANSPARENT
    TextBounds := Bounds;
    TextBounds.Left := TextBounds.Left + ScaleX(12);
    TextBounds.Right := TextBounds.Right - ScaleX(12);
    TextFlags := $0001 or $0004 or $0020; // CENTER | VCENTER | SINGLELINE
    if (Md3SendMessage(Wnd, $0129, 0, 0) and $0002) <> 0 then
    begin
      TextFlags := TextFlags or $00100000; // WM_QUERYUISTATE / DT_HIDEPREFIX
      // Keep the native caption and accelerator intact. Only the visual copy
      // hides Chinese "(&N)" suffixes while Windows hides keyboard cues.
      Caption := Md3CaptionWithoutHiddenAccelerator(Caption);
    end;
    Md3DrawText(DC, Caption, Length(Caption), TextBounds, TextFlags);
  finally
    Md3RestoreDC(DC, SavedDC);
  end;
end;

procedure Md3PaintControl(Index: Integer; DC: THandle);
var
  SavedDC: Integer;
begin
  SavedDC := Md3SaveDC(DC);
  try
    case Md3Controls[Index].Kind of
      Md3KindCard, Md3KindErrorCard: Md3PaintSurface(Index, DC);
      Md3KindSwitch: Md3PaintSwitch(Index, DC);
      Md3KindChoice, Md3KindDangerChoice: Md3PaintChoice(Index, DC);
      Md3KindScene: Md3PaintScene(Index, DC);
    else
      Md3PaintButton(Index, DC);
    end;
  finally
    Md3RestoreDC(DC, SavedDC);
  end;
end;

function Md3ButtonWindowProc(Wnd: THandle; Msg: Cardinal;
  WParam: TMd3NativeUInt; LParam: TMd3NativeInt;
  SubclassId, RefData: TMd3NativeUInt): TMd3NativeInt;
var
  Index: Integer;
  DC: THandle;
  Paint: TMd3PaintStruct;
  Tracking: TMd3MouseTracking;
begin
  Index := RefData - 1;
  if (Index < 0) or (Index >= GetArrayLength(Md3Controls)) then
  begin
    Result := Md3DefSubclassProc(Wnd, Msg, WParam, LParam);
    Exit;
  end;
  if Msg = Md3WmNcDestroy then
  begin
    Md3RemoveWindowSubclass(Wnd, Md3ButtonCallback, SubclassId);
    Md3Controls[Index].Wnd := 0;
    Result := Md3DefSubclassProc(Wnd, Msg, WParam, LParam);
    Exit;
  end;
  if (Msg = Md3WmPaint) and (Md3GdiplusToken <> 0) then
  begin
    DC := Md3BeginPaint(Wnd, Paint);
    try
      if DC <> 0 then
        Md3PaintControl(Index, DC);
    finally
      Md3EndPaint(Wnd, Paint);
    end;
    Result := 0;
    Exit;
  end;
  if (Msg = Md3WmPrintClient) and (Md3GdiplusToken <> 0) then
  begin
    if WParam <> 0 then
      Md3PaintControl(Index, WParam);
    Result := 0;
    Exit;
  end;
  if Msg = Md3WmEraseBackground then
  begin
    Result := 1;
    Exit;
  end;
  // A surface is a native parent, not an interactive replacement for its child
  // edit/memo. Forward every input, focus, and child-notification message.
  if (Msg = Md3WmTimer) and (Md3Controls[Index].Kind = Md3KindScene) then
  begin
    Md3StepScene(Index);
    Result := 0;
    Exit;
  end;
  if (Md3Controls[Index].Kind = Md3KindCard) or
    (Md3Controls[Index].Kind = Md3KindErrorCard) or
    (Md3Controls[Index].Kind = Md3KindScene) then
  begin
    Result := Md3DefSubclassProc(Wnd, Msg, WParam, LParam);
    Exit;
  end;
  if (Msg = Md3WmMouseMove) and not Md3Controls[Index].Hover then
  begin
    Md3Controls[Index].Hover := True;
    Tracking.Size := SizeOf(Tracking);
    Tracking.Flags := $0002; // TME_LEAVE
    Tracking.Wnd := Wnd;
    Tracking.HoverTime := 0;
    Md3TrackMouseEvent(Tracking);
    Md3InvalidateRect(Wnd, 0, 0);
  end
  else if Msg = Md3WmMouseLeave then
  begin
    Md3Controls[Index].Hover := False;
    Md3InvalidateRect(Wnd, 0, 0);
  end;

  // Input, dialog, accessibility and native state messages always continue.
  Result := Md3DefSubclassProc(Wnd, Msg, WParam, LParam);
  // Native buttons may redraw directly while changing state; schedule our paint
  // after that work. Do not dispatch a second click or alter any button style bit.
  if (Msg = $0007) or (Msg = $0008) or (Msg = $000A) or
    (Msg = $000C) or (Msg = $0030) or (Msg = $00F1) or (Msg = $00F3) or (Msg = $00F4) or
    (Msg = $0100) or (Msg = $0101) or (Msg = $0128) or
    (Msg = $0201) or (Msg = $0202) or (Msg = $0215) or
    (Msg = $0115) or (Msg = $020A) then
    Md3InvalidateRect(Wnd, 0, 0);
end;

procedure Md3InitializeControls();
var
  Input: TMd3GdiplusInput;
begin
  if Md3GdiplusToken <> 0 then
    Exit;
  Input.Version := 1;
  Input.DebugCallback := 0;
  Input.SuppressBackgroundThread := 0;
  Input.SuppressExternalCodecs := 0;
  if Md3GdiplusStartup(Md3GdiplusToken, Input, 0) <> 0 then
  begin
    Md3GdiplusToken := 0;
    Log('MD3: GDI+ initialization failed; keeping native buttons.');
    Exit;
  end;
  Md3ButtonCallback := CreateCallback(@Md3ButtonWindowProc);
end;

function Md3IndexOf(Wnd: THandle): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to GetArrayLength(Md3Controls) - 1 do
    if (Wnd <> 0) and (Md3Controls[Index].Wnd = Wnd) then
      Result := Index;
end;

{ Attach (or update) the painter of a control whose native window exists.
  Returns -1 when GDI+ or the subclass is unavailable: the control then keeps
  its stock look and every behaviour still works. }
function Md3Attach(Wnd: THandle; Kind: Integer; Rtl: Boolean): Integer;
begin
  Result := -1;
  Md3InitializeControls();
  if Md3GdiplusToken = 0 then
    Exit;
  Result := Md3IndexOf(Wnd);
  if Result < 0 then
  begin
    Result := GetArrayLength(Md3Controls);
    SetArrayLength(Md3Controls, Result + 1);
    Md3Controls[Result].Wnd := Wnd;
    if Md3SetWindowSubclass(Wnd, Md3ButtonCallback, Md3ButtonSubclassId, Result + 1) = 0 then
    begin
      Md3Controls[Result].Wnd := 0;
      Log('MD3: subclass failed; keeping the native control.');
      Result := -1;
      Exit;
    end;
  end;
  Md3Controls[Result].Kind := Kind;
  Md3Controls[Result].Rtl := Rtl;
  Md3InvalidateRect(Wnd, 0, 0);
end;

{ Call before the control is shown: changing StyleElements later can recreate
  the HWND and drop the painter. }
procedure Md3PrepareButton(Btn: TNewButton);
begin
  Btn.Font.Name := Md3UiFontName(Btn.Font.Name);
  Btn.Font.Size := 9;
  Btn.Font.Style := [fsBold];
  Btn.StyleElements := [];
end;

procedure Md3StyleButton(Btn: TNewButton; Kind: Integer);
begin
  Md3Attach(Btn.Handle, Kind, False);
end;

procedure Md3StyleRow(Wnd: THandle; Kind: Integer; const Detail, Trailing: String;
  Rtl: Boolean);
var
  Index: Integer;
begin
  Index := Md3Attach(Wnd, Kind, Rtl);
  if Index < 0 then Exit;
  Md3Controls[Index].Detail := Detail;
  Md3Controls[Index].Trailing := Trailing;
end;

procedure Md3StyleScene(Panel: TPanel; Position: Extended; FaceRight, Rtl: Boolean);
var
  Index: Integer;
begin
  Index := Md3Attach(Panel.Handle, Md3KindScene, Rtl);
  if Index < 0 then Exit;
  Md3Controls[Index].Position := Position;
  Md3Controls[Index].Target := Position;
  Md3Controls[Index].FaceRight := FaceRight;
end;

{ Glide toward a new progress value. File copying pumps messages, so the timer
  runs; with system animations off the scene jumps straight there. }
procedure Md3MoveScene(Panel: TPanel; Target: Extended);
var
  Index: Integer;
begin
  Index := Md3IndexOf(Panel.Handle);
  if Index < 0 then Exit;
  Md3Controls[Index].Target := Target;
  if not Md3AnimationsEnabled() then
  begin
    Md3Controls[Index].Position := Target;
    Md3InvalidateRect(Panel.Handle, 0, 0);
  end
  else if not Md3Controls[Index].Moving then
  begin
    Md3Controls[Index].Moving := True;
    Md3SetTimer(Panel.Handle, Md3SceneTimerId, 16, 0);
  end;
end;

function Md3SceneMoving(Panel: TPanel): Boolean;
var
  Index: Integer;
begin
  Index := Md3IndexOf(Panel.Handle);
  Result := (Index >= 0) and Md3Controls[Index].Moving;
end;

procedure Md3LoadMascot(const FileName: String);
begin
  Md3InitializeControls();
  if (Md3GdiplusToken = 0) or (Md3Mascot <> 0) or not FileExists(FileName) then
    Exit;
  if Md3LoadImage(FileName, Md3Mascot) <> 0 then
    Md3Mascot := 0;
end;

procedure Md3FinalizeControls();
var
  Index: Integer;
begin
  for Index := 0 to GetArrayLength(Md3Controls) - 1 do
  begin
    if Md3Controls[Index].Wnd <> 0 then
      Md3RemoveWindowSubclass(Md3Controls[Index].Wnd,
        Md3ButtonCallback, Md3ButtonSubclassId);
  end;
  SetArrayLength(Md3Controls, 0);
  if Md3Mascot <> 0 then
  begin
    Md3DisposeImage(Md3Mascot);
    Md3Mascot := 0;
  end;
  if Md3GdiplusToken <> 0 then
  begin
    Md3GdiplusShutdown(Md3GdiplusToken);
    Md3GdiplusToken := 0;
  end;
end;
