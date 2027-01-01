{ Setup's own screens: one page to start from, progress, done. They sit on
  Inno's page flow: NextButtonClick, path edits, tasks, [Run] and cancelling
  stay native. The header is shared with uninstall_ui.iss. }
const
  Md3Width = 680;
  Md3Side = 40;
  Md3SceneHeight = 150;
  Md3SceneTall = 250;
  Md3RowHeight = 58;

type
  TMd3Header = record
    Form: TSetupForm;
    Scene: TPanel;
    Title: TNewStaticText;
    Detail: TNewStaticText;
    Percent: TNewStaticText;
    SceneHeight: Integer;
  end;

var
  SetupHeader: TMd3Header;
  PathCard, PathLine, TaskCard, LockedPage, LockedCard: TPanel;
  ProgramLabel, ProgramError, DataLabel, DataFree, DataError: TNewStaticText;
  LockedPath, LockedNote: TNewStaticText;
  DataEdit: TEdit;
  DataBrowse, MoreButton, CloseButton: TNewButton;
  TaskBoxes: array of TNewCheckBox;
  TaskLines: array of TPanel;
  TasksExpanded, RetryInstall: Boolean;

procedure Md3Text(Text: TNewStaticText; Size: Integer; Color, Back: TColor);
begin
  Text.StyleElements := [];
  Text.ParentColor := False;
  Text.Color := Back;
  Text.ShowAccelChar := False;
  Text.Font.Name := Md3UiFontName(Text.Font.Name);
  Text.Font.Size := Size;
  Text.Font.Color := Color;
end;

{ Arabic: Inno mirrors every control once, when the form is shown. Anything
  placed later has to mirror its own coordinates. }
procedure Md3Place(Form: TSetupForm; Control: TControl; Left, Top, Width, Height: Integer);
begin
  if Form.ControlsFlipped then
    Left := Control.Parent.ClientWidth - Left - Width;
  Control.SetBounds(Left, Top, Width, Height);
end;

{ Wrapped text: takes the height it needs at the given width and returns it. }
function Md3PlaceText(Form: TSetupForm; Text: TNewStaticText; Left, Top, Width: Integer): Integer;
begin
  Text.AutoSize := False;
  Text.WordWrap := True;
  Text.Width := Width;
  Text.AdjustHeight;
  Result := Text.Height;
  Md3Place(Form, Text, Left, Top, Width, Result);
end;

function Md3Panel(Form: TSetupForm; Parent: TWinControl; Color: TColor): TPanel;
begin
  Result := TPanel.Create(Form);
  Result.Parent := Parent;
  Result.StyleElements := [];
  Result.ParentBackground := False;
  Result.BevelOuter := bvNone;
  Result.Color := Color;
  Result.TabStop := False;
end;

function Md3Label(Form: TSetupForm; Parent: TWinControl; Size: Integer; Bold: Boolean;
  Color, Back: TColor): TNewStaticText;
begin
  Result := TNewStaticText.Create(Form);
  Result.Parent := Parent;
  Md3Text(Result, Size, Color, Back);
  if Bold then
    Result.Font.Style := [fsBold];
end;

function Md3NewButton(Form: TSetupForm; Parent: TWinControl; const Caption: String): TNewButton;
begin
  Result := TNewButton.Create(Form);
  Result.Parent := Parent;
  Result.Caption := Caption;
  Md3PrepareButton(Result);
end;

{ Buttons are as wide as the current language needs (#2716). }
function Md3ButtonWidth(Form: TSetupForm; const Caption: String; MinWidth: Integer): Integer;
var
  Probe: TNewStaticText;
begin
  Probe := TNewStaticText.Create(Form);
  try
    Probe.Visible := False;
    Probe.Parent := Form;
    Probe.Font.Name := Md3UiFontName(Form.Font.Name);
    Probe.Font.Size := 9;
    Probe.Font.Style := [fsBold];
    Probe.Caption := Caption;
    Result := Probe.Width + ScaleX(36);
  finally
    Probe.Free;
  end;
  if Result < MinWidth then
    Result := MinWidth;
end;

{ Places a footer button whose right edge is Right; returns the next right edge. }
function Md3PlaceFooter(Form: TSetupForm; Btn: TNewButton; Right, Kind, MinWidth: Integer): Integer;
var
  Width: Integer;
begin
  Width := Md3ButtonWidth(Form, Btn.Caption, ScaleX(MinWidth));
  Md3Place(Form, Btn, Right - Width, Form.ClientHeight - ScaleY(62), Width, ScaleY(36));
  Btn.Visible := True;
  Md3StyleButton(Btn, Kind);
  Result := Right - Width - ScaleX(10);
end;

procedure Md3CreateHeader(Form: TSetupForm; var Header: TMd3Header);
begin
  Form.StyleElements := Form.StyleElements - [seClient];
  Form.Color := Md3Surface;
  Header.Form := Form;
  Header.Scene := Md3Panel(Form, Form, Md3Surface);
  Header.Title := Md3Label(Form, Form, 18, True, Md3OnSurface, Md3Surface);
  Header.Detail := Md3Label(Form, Form, 10, False, Md3OnSurfaceVariant, Md3Surface);
  Header.Percent := Md3Label(Form, Form, 18, True, Md3OnSurface, Md3Surface);
end;

{ Returns the top of the content below the header. Percent < 0 hides it. }
function Md3ShowHeader(var Header: TMd3Header; SceneHeight: Integer;
  const Title, Detail: String; Percent: Integer): Integer;
var
  Width, PercentWidth: Integer;
begin
  Width := Header.Form.ClientWidth - ScaleX(2 * Md3Side);
  Header.SceneHeight := SceneHeight;
  Md3Place(Header.Form, Header.Scene, 0, 0, Header.Form.ClientWidth, ScaleY(SceneHeight));
  Header.Scene.Visible := SceneHeight >= 110;
  PercentWidth := 0;
  Header.Percent.Visible := Percent >= 0;
  if Percent >= 0 then
  begin
    Header.Percent.Caption := IntToStr(Percent) + '%';
    PercentWidth := Header.Percent.Width + ScaleX(12);
    Md3Place(Header.Form, Header.Percent, ScaleX(Md3Side) + Width - Header.Percent.Width,
      ScaleY(SceneHeight + 12), Header.Percent.Width, Header.Percent.Height);
  end;
  Header.Title.Caption := Title;
  Result := ScaleY(SceneHeight + 12);
  Result := Result + Md3PlaceText(Header.Form, Header.Title, ScaleX(Md3Side), Result,
    Width - PercentWidth) + ScaleY(3);
  Header.Detail.Caption := Detail;
  Result := Result + Md3PlaceText(Header.Form, Header.Detail, ScaleX(Md3Side), Result, Width);
  Result := Result + ScaleY(16);
end;

{ Done runs from 0 to 1. }
procedure Md3ShowPercent(var Header: TMd3Header; Done: Extended);
var
  Percent: Integer;
begin
  Percent := Round(Done * 100);
  if Header.Percent.Caption = IntToStr(Percent) + '%' then
    Exit;
  Header.Percent.Caption := IntToStr(Percent) + '%';
  Md3Place(Header.Form, Header.Percent,
    Header.Form.ClientWidth - ScaleX(Md3Side) - Header.Percent.Width,
    ScaleY(Header.SceneHeight + 12), Header.Percent.Width, Header.Percent.Height);
end;

{ ---- Setup ---- }

function TaskWasDeselected(const Name: String): Boolean;
var
  Previous: String;
begin
  { Written by Inno next to the uninstall entry (UsePreviousTasks). }
  Previous := '';
  RegQueryStringValue(HKCU, FushiUninstallKey(), 'Inno Setup: Deselected Tasks', Previous);
  Result := Pos(',' + Name + ',', ',' + Previous + ',') > 0;
end;

procedure AddTaskRow(const Name, Caption: String);
var
  Index: Integer;
  Plain: String;
begin
  { Inno's stock caption carries an accelerator mark: "(&D)" or "&Desktop". }
  Plain := Md3CaptionWithoutHiddenAccelerator(Caption);
  StringChangeEx(Plain, '&', '', True);
  Index := GetArrayLength(TaskBoxes);
  SetArrayLength(TaskBoxes, Index + 1);
  SetArrayLength(TaskLines, Index + 1);
  TaskBoxes[Index] := TNewCheckBox.Create(WizardForm);
  TaskBoxes[Index].Parent := TaskCard;
  TaskBoxes[Index].StyleElements := [];
  TaskBoxes[Index].Color := Md3SurfaceContainer;
  TaskBoxes[Index].Caption := Plain;
  TaskBoxes[Index].Checked := not TaskWasDeselected(Name);
  if Index > 0 then
    TaskLines[Index] := Md3Panel(WizardForm, TaskCard, Md3Outline);
end;

{ The tasks page is never shown: its list is filled right before Inno asks
  whether to skip it, and that is where the switches are written into it. }
procedure ApplyTaskSwitches();
var
  Names: array of String;
  Index: Integer;
  Selection: String;
begin
  Names := ['desktopicon', 'videoassoc', 'bookassoc'];
  Selection := '';
  for Index := 0 to GetArrayLength(Names) - 1 do
  begin
    if Selection <> '' then
      Selection := Selection + ',';
    if not TaskBoxes[Index].Checked then
      Selection := Selection + '!';
    Selection := Selection + Names[Index];
  end;
  WizardSelectTasks(Selection);
end;

procedure UpdateFreeSpace();
var
  Free, Total: Int64;
begin
  DataFree.Caption := '';
  if GetSpaceOnDisk64(AddBackslash(ExtractFileDrive(DataEdit.Text)), Free, Total) then
    DataFree.Caption := FmtMessage(CustomMessage('FushiFreeSpace'), [
      IntToStr(Free div 1073741824)]);
end;

{ One path row: label, native edit, optional problem text. Returns its height. }
function LayoutPathRow(Top: Integer; Caption: TNewStaticText; Edit: TEdit; Problem: TNewStaticText;
  Browse: TNewButton): Integer;
var
  TextWidth, BrowseWidth: Integer;
begin
  BrowseWidth := 0;
  if Browse.Visible then
    BrowseWidth := Md3ButtonWidth(WizardForm, Browse.Caption, ScaleX(64));
  TextWidth := PathCard.ClientWidth - ScaleX(18 + 14 + 14) - BrowseWidth;
  Md3Place(WizardForm, Caption, ScaleX(18), Top + ScaleY(9), Caption.Width, Caption.Height);
  Md3Place(WizardForm, Edit, ScaleX(18), Top + ScaleY(30), TextWidth, ScaleY(20));
  Result := ScaleY(Md3RowHeight);
  Problem.Visible := Problem.Caption <> '';
  if Problem.Visible then
    Result := Result + Md3PlaceText(WizardForm, Problem, ScaleX(18), Top + ScaleY(52), TextWidth) +
      ScaleY(4);
  if Browse.Visible then
  begin
    Md3Place(WizardForm, Browse, PathCard.ClientWidth - ScaleX(14) - BrowseWidth,
      Top + ScaleY(13), BrowseWidth, ScaleY(32));
    Md3StyleRow(Browse.Handle, Md3KindTonal, 'card', '', False);
  end;
end;

function GetWindowLong(Wnd: THandle; Index: Integer): Integer;
  external 'GetWindowLongW@user32.dll stdcall';
function SetWindowLong(Wnd: THandle; Index, Value: Integer): Integer;
  external 'SetWindowLongW@user32.dll stdcall';

{ Arabic: Inno keeps its own path edit left-to-right; ours has to match. }
procedure MatchPathDirection();
begin
  SetWindowLong(DataEdit.Handle, -16, GetWindowLong(WizardForm.DirEdit.Handle, -16));
  SetWindowLong(DataEdit.Handle, -20, GetWindowLong(WizardForm.DirEdit.Handle, -20));
  DataEdit.Invalidate;
end;

function GetWorkArea(Action, Param: Cardinal; var Area: TRect; WinIni: Cardinal): Integer;
  external 'SystemParametersInfoW@user32.dll stdcall';

{ Height available to the window's client area on the primary screen. }
function MaxClientHeight(): Integer;
var
  Area: TRect;
begin
  Result := ScaleY(1000);
  if GetWorkArea($0030, 0, Area, 0) <> 0 then
    Result := Area.Bottom - Area.Top - (WizardForm.Height - WizardForm.ClientHeight);
end;

procedure ResizeWizard(ClientHeight: Integer);
var
  Area: TRect;
begin
  if WizardForm.ClientHeight <> ClientHeight then
    WizardForm.ClientHeight := ClientHeight;
  if (GetWorkArea($0030, 0, Area, 0) <> 0) and (WizardForm.Top >= Area.Top) and
    (WizardForm.Top < Area.Bottom) and (WizardForm.Top + WizardForm.Height > Area.Bottom) then
    WizardForm.Top := Area.Bottom - WizardForm.Height;
end;

procedure LayoutPages(Top: Integer);
var
  Height: Integer;
begin
  Height := WizardForm.ClientHeight - ScaleY(74) - Top;
  WizardForm.OuterNotebook.SetBounds(0, Top, WizardForm.ClientWidth, Height);
  WizardForm.InnerNotebook.SetBounds(ScaleX(Md3Side), 0,
    WizardForm.ClientWidth - ScaleX(2 * Md3Side), Height);
end;

procedure HideFooter();
begin
  WizardForm.BackButton.Visible := False;
  WizardForm.NextButton.Visible := False;
  WizardForm.CancelButton.Visible := False;
  MoreButton.Visible := False;
  CloseButton.Visible := False;
end;

procedure LayoutStartPage();
var
  Title, Detail, Previous: String;
  Top, Row, Content, Height, Scene, Index, Width: Integer;
begin
  Title := SetupMessage(msgWizardSelectDir);
  Detail := FmtMessage(CustomMessage('FushiVersionLine'), ['{#AppVersion}']) + '  ·  ' +
    WizardForm.DiskSpaceLabel.Caption;
  WizardForm.NextButton.Caption := SetupMessage(msgButtonInstall);
  Previous := '';
  if RegQueryStringValue(HKCU, FushiUninstallKey(), 'DisplayVersion', Previous) then
  begin
    Title := CustomMessage('FushiUpdateTitle');
    Detail := FmtMessage(CustomMessage('FushiUpdateLine'), [Previous, '{#AppVersion}']);
    WizardForm.NextButton.Caption := CustomMessage('FushiUpdateButton');
  end;

  Width := WizardForm.ClientWidth - ScaleX(2 * Md3Side);
  PathCard.Width := Width;
  Content := LayoutPathRow(0, ProgramLabel, WizardForm.DirEdit, ProgramError,
    WizardForm.DirBrowseButton);
  DataLabel.Visible := DataRootOffered;
  DataFree.Visible := DataRootOffered;
  DataEdit.Visible := DataRootOffered;
  DataBrowse.Visible := DataRootOffered;
  PathLine.Visible := DataRootOffered;
  if DataRootOffered then
  begin
    MatchPathDirection();
    Md3Place(WizardForm, PathLine, ScaleX(18), Content, Width - ScaleX(24), 1);
    Row := Content;
    Content := Content + LayoutPathRow(Content, DataLabel, DataEdit, DataError, DataBrowse);
    Md3Place(WizardForm, DataFree, ScaleX(18 + 10) + DataLabel.Width,
      Row + ScaleY(10), DataFree.Width, DataFree.Height);
  end
  else
    DataError.Visible := False;
  Md3Place(WizardForm, PathCard, 0, 0, Width, Content);

  TaskCard.Visible := TasksExpanded;
  if TasksExpanded then
  begin
    Md3Place(WizardForm, TaskCard, 0, Content + ScaleY(12), Width,
      GetArrayLength(TaskBoxes) * ScaleY(Md3RowHeight));
    for Index := 0 to GetArrayLength(TaskBoxes) - 1 do
    begin
      Md3Place(WizardForm, TaskBoxes[Index], ScaleX(5), Index * ScaleY(Md3RowHeight) + ScaleY(5),
        Width - ScaleX(10), ScaleY(Md3RowHeight - 10));
      if Index > 0 then
        Md3Place(WizardForm, TaskLines[Index], ScaleX(18), Index * ScaleY(Md3RowHeight),
          Width - ScaleX(24), 1);
    end;
    Content := Content + ScaleY(12) + TaskCard.Height;
  end;

  { Short screens give up the scene before anything else. }
  Scene := Md3SceneHeight;
  Top := Md3ShowHeader(SetupHeader, Scene, Title, Detail, -1);
  Height := Top + Content + ScaleY(84);
  if Height > MaxClientHeight() then
  begin
    Scene := 12;
    Top := Md3ShowHeader(SetupHeader, Scene, Title, Detail, -1);
    Height := Top + Content + ScaleY(84);
  end;
  if Height < ScaleY(454) then
    Height := ScaleY(454);
  ResizeWizard(Height);
  LayoutPages(Top);

  HideFooter();
  Md3PlaceFooter(WizardForm, WizardForm.NextButton, WizardForm.ClientWidth - ScaleX(Md3Side),
    Md3KindPrimary, 112);
  WizardForm.NextButton.Enabled := (ProgramError.Caption = '') and (DataError.Caption = '');
  Width := Md3ButtonWidth(WizardForm, MoreButton.Caption, ScaleX(84));
  Md3Place(WizardForm, MoreButton, ScaleX(Md3Side - 14), WizardForm.ClientHeight - ScaleY(62),
    Width, ScaleY(36));
  MoreButton.Visible := True;
  Md3StyleButton(MoreButton, Md3KindText);

  Md3StyleRow(PathCard.Handle, Md3KindCard, '', '', False);
  if TasksExpanded then
  begin
    Md3StyleRow(TaskCard.Handle, Md3KindCard, '', '', False);
    Md3StyleRow(TaskBoxes[0].Handle, Md3KindSwitch, '', '', WizardForm.ControlsFlipped);
    Md3StyleRow(TaskBoxes[1].Handle, Md3KindSwitch,
      CustomMessage('FushiTaskVideoDetail'), '', WizardForm.ControlsFlipped);
    Md3StyleRow(TaskBoxes[2].Handle, Md3KindSwitch,
      CustomMessage('FushiTaskBookDetail'), '', WizardForm.ControlsFlipped);
  end;
  Md3StyleScene(SetupHeader.Scene, 0, True, WizardForm.ControlsFlipped);
end;

{ Shown by NextButtonClick next to the path it is about. An update keeps its
  folder locked only while that folder works: gone (another drive) or not writable,
  the text asks for a different one, so let the user pick it. }
procedure ShowLocationProblems(const ProgramProblem, DataProblem: String);
begin
  if ProgramProblem <> '' then
  begin
    WizardForm.DirEdit.ReadOnly := False;
    WizardForm.DirBrowseButton.Visible := True;
  end;
  ProgramError.Caption := ProgramProblem;
  DataError.Caption := DataProblem;
  LayoutStartPage();
end;

procedure PathEdited(Sender: TObject);
begin
  if Sender = DataEdit then
    UpdateFreeSpace();
  { Edits change while the wizard is still being built, too. }
  if (ProgramError.Caption <> '') or (DataError.Caption <> '') then
    ShowLocationProblems('', '');
end;

procedure DataBrowseClick(Sender: TObject);
var
  Dir: String;
begin
  Dir := DataEdit.Text;
  if BrowseForFolder(CustomMessage('FushiDataRootLabel'), Dir, True) then
    DataEdit.Text := Dir;
end;

procedure MoreClick(Sender: TObject);
begin
  TasksExpanded := not TasksExpanded;
  LayoutStartPage();
end;

procedure CloseClick(Sender: TObject);
begin
  if WizardForm.RunList.Items.Count > 0 then
    WizardForm.RunList.Checked[0] := False;
  WizardForm.NextButton.OnClick(WizardForm.NextButton);
end;

procedure StylePathEdit(Edit: TEdit; Parent: TWinControl);
var
  Text: String;
begin
  Text := Edit.Text;
  Edit.Parent := Parent;
  Edit.StyleElements := [];
  Edit.BorderStyle := bsNone;
  Edit.AutoSize := False;
  Edit.Color := Md3SurfaceContainer;
  Edit.Font.Name := Md3UiFontName(Edit.Font.Name);
  Edit.Font.Size := 9;
  Edit.Font.Color := Md3OnSurfaceVariant;
  Edit.Text := Text;
  Edit.OnChange := @PathEdited;
end;

procedure CreateStartPage();
var
  Page: TWinControl;
begin
  Page := WizardForm.SelectDirPage;
  WizardForm.SelectDirBitmapImage.Visible := False;
  WizardForm.SelectDirLabel.Visible := False;
  WizardForm.SelectDirBrowseLabel.Visible := False;
  WizardForm.DiskSpaceLabel.Visible := False;

  PathCard := Md3Panel(WizardForm, Page, Md3SurfaceContainer);
  ProgramLabel := Md3Label(WizardForm, PathCard, 10, True, Md3OnSurface, Md3SurfaceContainer);
  ProgramLabel.Caption := CustomMessage('FushiInstallLocationLabel');
  ProgramError := Md3Label(WizardForm, PathCard, 9, False, Md3Error, Md3SurfaceContainer);
  PathLine := Md3Panel(WizardForm, PathCard, Md3Outline);
  DataLabel := Md3Label(WizardForm, PathCard, 10, True, Md3OnSurface, Md3SurfaceContainer);
  DataLabel.Caption := CustomMessage('FushiDataRootLabel');
  DataFree := Md3Label(WizardForm, PathCard, 9, False, Md3OnSurfaceVariant, Md3SurfaceContainer);
  DataError := Md3Label(WizardForm, PathCard, 9, False, Md3Error, Md3SurfaceContainer);
  StylePathEdit(WizardForm.DirEdit, PathCard);
  ProgramLabel.FocusControl := WizardForm.DirEdit;
  WizardForm.DirBrowseButton.Parent := PathCard;
  WizardForm.DirBrowseButton.Caption := SetupMessage(msgButtonBrowse);
  Md3PrepareButton(WizardForm.DirBrowseButton);
  DataEdit := TEdit.Create(WizardForm);
  DataEdit.Parent := PathCard;
  DataEdit.Text := ExpandConstant('{userdocs}\Fushi');
  StylePathEdit(DataEdit, PathCard);
  DataLabel.FocusControl := DataEdit;
  DataBrowse := Md3NewButton(WizardForm, PathCard, SetupMessage(msgButtonBrowse));
  DataBrowse.OnClick := @DataBrowseClick;
  UpdateFreeSpace();
  { An update stays where the program already is. }
  if RegKeyExists(HKCU, FushiUninstallKey()) then
  begin
    WizardForm.DirEdit.ReadOnly := True;
    WizardForm.DirBrowseButton.Visible := False;
  end;

  TaskCard := Md3Panel(WizardForm, Page, Md3SurfaceContainer);
  AddTaskRow('desktopicon', CustomMessage('CreateDesktopIcon'));
  AddTaskRow('videoassoc', CustomMessage('FushiTaskVideo'));
  AddTaskRow('bookassoc', CustomMessage('FushiTaskBook'));
  MoreButton := Md3NewButton(WizardForm, WizardForm, CustomMessage('FushiMoreOptions'));
  MoreButton.OnClick := @MoreClick;
  CloseButton := Md3NewButton(WizardForm, WizardForm, CustomMessage('FushiCloseButton'));
  CloseButton.OnClick := @CloseClick;
  CloseButton.Visible := False;
end;

procedure CreateSetupUi();
var
  Index: Integer;
begin
  WizardForm.ClientWidth := ScaleX(Md3Width);
  WizardForm.ClientHeight := ScaleY(454);
  ExtractTemporaryFile('umiushi.png');
  Md3LoadMascot(ExpandConstant('{tmp}\umiushi.png'));
  Md3CreateHeader(WizardForm, SetupHeader);
  WizardForm.MainPanel.Visible := False;
  WizardForm.Bevel.Visible := False;
  WizardForm.Bevel1.Visible := False;
  WizardForm.InnerPage.StyleElements := [];
  WizardForm.InnerPage.Color := Md3Surface;
  WizardForm.FinishedPage.StyleElements := [];
  WizardForm.FinishedPage.Color := Md3Surface;
  for Index := 0 to WizardForm.InnerNotebook.PageCount - 1 do
  begin
    WizardForm.InnerNotebook.Pages[Index].StyleElements := [];
    WizardForm.InnerNotebook.Pages[Index].Color := Md3Surface;
  end;
  Md3PrepareButton(WizardForm.NextButton);
  Md3PrepareButton(WizardForm.BackButton);
  Md3PrepareButton(WizardForm.CancelButton);
  CreateStartPage();

  LockedPage := Md3Panel(WizardForm, WizardForm.PreparingPage, Md3Surface);
  LockedPage.Visible := False;
  LockedCard := Md3Panel(WizardForm, LockedPage, Md3ErrorContainer);
  LockedPath := Md3Label(WizardForm, LockedCard, 9, True, Md3OnSurface, Md3ErrorContainer);
  LockedNote := Md3Label(WizardForm, LockedCard, 9, False, Md3OnSurfaceVariant, Md3ErrorContainer);

  { What these pages say is in the header. }
  WizardForm.StatusLabel.Visible := False;
  WizardForm.FilenameLabel.Visible := False;
  WizardForm.ProgressGauge.Visible := False;
  WizardForm.FinishedHeadingLabel.Visible := False;
  WizardForm.FinishedLabel.Visible := False;
  WizardForm.RunList.Visible := False;
  WizardForm.WizardBitmapImage2.Visible := False;
  Md3StyleTitleBar(WizardForm.Handle);
end;

procedure ShowInstalling();
begin
  ResizeWizard(ScaleY(454));
  LayoutPages(Md3ShowHeader(SetupHeader, Md3SceneTall, CustomMessage('FushiStepInstalling'),
    WizardForm.StatusLabel.Caption, 0));
  HideFooter();
  Md3PlaceFooter(WizardForm, WizardForm.CancelButton,
    WizardForm.ClientWidth - ScaleX(Md3Side), Md3KindTonal, 84);
  Md3StyleScene(SetupHeader.Scene, 0, True, WizardForm.ControlsFlipped);
end;

procedure ShowLocked();
var
  Width, Top, Height, Right: Integer;
begin
  ResizeWizard(ScaleY(454));
  LayoutPages(Md3ShowHeader(SetupHeader, Md3SceneHeight, CustomMessage('FushiLockedTitle'),
    CustomMessage('FushiLockedHint'), -1));
  Width := WizardForm.ClientWidth - ScaleX(2 * Md3Side);
  LockedPage.SetBounds(0, 0, Width, WizardForm.InnerNotebook.Height);
  LockedPage.Visible := True;
  LockedPage.BringToFront;
  LockedPath.Caption := LockedComponent;
  LockedNote.Caption := CustomMessage('FushiLockedNoChange');
  LockedCard.Width := Width;
  Top := ScaleY(14);
  Height := Md3PlaceText(WizardForm, LockedPath, ScaleX(18), Top, Width - ScaleX(36));
  Top := Top + Height + ScaleY(4);
  Height := Md3PlaceText(WizardForm, LockedNote, ScaleX(18), Top, Width - ScaleX(36));
  LockedCard.SetBounds(0, 0, Width, Top + Height + ScaleY(14));
  Md3StyleRow(LockedCard.Handle, Md3KindErrorCard, '', '', False);
  HideFooter();
  { Retry goes back to the start page, which presses Install again. }
  WizardForm.BackButton.Caption := SetupMessage(msgAbortRetryIgnoreRetry);
  WizardForm.CancelButton.Caption := CustomMessage('FushiCloseButton');
  Right := Md3PlaceFooter(WizardForm, WizardForm.BackButton,
    WizardForm.ClientWidth - ScaleX(Md3Side), Md3KindPrimary, 112);
  Md3PlaceFooter(WizardForm, WizardForm.CancelButton, Right, Md3KindTonal, 84);
  WizardForm.ActiveControl := WizardForm.BackButton;
  Md3StyleScene(SetupHeader.Scene, 0, True, WizardForm.ControlsFlipped);
end;

procedure ShowFinished();
var
  Right: Integer;
begin
  ResizeWizard(ScaleY(454));
  LayoutPages(Md3ShowHeader(SetupHeader, Md3SceneTall, CustomMessage('FushiDoneTitle'),
    CustomMessage('FushiDoneDetail'), -1));
  HideFooter();
  WizardForm.NextButton.Caption := CustomMessage('FushiCloseButton');
  if WizardForm.RunList.Items.Count > 0 then
    WizardForm.NextButton.Caption := CustomMessage('FushiOpenApp');
  Right := Md3PlaceFooter(WizardForm, WizardForm.NextButton,
    WizardForm.ClientWidth - ScaleX(Md3Side), Md3KindPrimary, 112);
  if WizardForm.RunList.Items.Count > 0 then
    Md3PlaceFooter(WizardForm, CloseButton, Right, Md3KindTonal, 84);
  Md3MoveScene(SetupHeader.Scene, 1);
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if WizardSilent() then
    Exit;
  if CurPageID = wpSelectDir then
  begin
    LayoutStartPage();
    WizardForm.ActiveControl := WizardForm.NextButton;
    if RetryInstall then
    begin
      RetryInstall := False;
      PostMessage(WizardForm.NextButton.Handle, $00F5, 0, 0); { BM_CLICK }
    end;
  end
  else if CurPageID = wpInstalling then
    ShowInstalling()
  else if (CurPageID = wpPreparing) and (LockedComponent <> '') then
    ShowLocked()
  else if CurPageID = wpFinished then
    ShowFinished();
end;

function BackButtonClick(CurPageID: Integer): Boolean;
begin
  RetryInstall := CurPageID = wpPreparing;
  Result := True;
end;

{ Nothing was changed on the blocked screen, so leaving it needs no question. }
procedure CancelButtonClick(CurPageID: Integer; var Cancel, Confirm: Boolean);
begin
  if CurPageID = wpPreparing then
    Confirm := False;
end;

procedure CurInstallProgressChanged(CurProgress, MaxProgress: Integer);
var
  Done: Extended;
begin
  if WizardSilent() then
    Exit;
  if MaxProgress <= 0 then
    Exit;
  Done := CurProgress;
  Done := Done / MaxProgress;
  Md3ShowPercent(SetupHeader, Done);
  Md3MoveScene(SetupHeader.Scene, Done);
  if SetupHeader.Detail.Caption <> WizardForm.StatusLabel.Caption then
    SetupHeader.Detail.Caption := WizardForm.StatusLabel.Caption;
end;

procedure DeinitializeSetup();
begin
  Md3FinalizeControls();
  { BUG-5529：安装没完成就把改名让路的 DLL 放回原位（fushi.iss）。 }
  RestoreSetAsideDllsIfInstallFailed();
end;
