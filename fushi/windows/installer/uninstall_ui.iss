{ Uninstall's screens: choose what happens to the data, progress, done.

  Inno asks its own question after InitializeUninstall unless it runs with
  /SILENT, so the entry in Windows' app list starts it with /SILENT /FUSHIUI
  (RegisterUninstallUi) and this file asks instead. Without /FUSHIUI - unattended
  removal, or unins000.exe started by hand - Inno's own flow runs and the data
  always stays. }
var
  UninstallForm: TSetupForm;
  UninstallHeader, ProgressHeader: TMd3Header;
  KeepChoice, DeleteChoice: TNewRadioButton;
  UninstallButton, UninstallCancel, OpenFolderButton: TNewButton;
  FolderCard: TPanel;
  FolderLabel, FolderPath: TNewStaticText;
  UninstallAsks, DeleteData: Boolean;
  DataState: Integer;
  SizeTimer: TMd3NativeUInt;
  ProgressSubclass: TMd3NativeInt;
  DataLeftover, OpenTarget: String;

function UiSetTimer(Wnd: THandle; Id: TMd3NativeUInt; Elapse: Cardinal;
  Callback: TMd3NativeInt): TMd3NativeUInt;
  external 'SetTimer@user32.dll stdcall';
function PathToItem(Path: String): TMd3NativeUInt;
  external 'ILCreateFromPathW@shell32.dll stdcall';
procedure FreeItem(Item: TMd3NativeUInt);
  external 'ILFree@shell32.dll stdcall';
function ShowItem(Item: TMd3NativeUInt; Count: Cardinal; Children: TMd3NativeUInt;
  Flags: Cardinal): Integer;
  external 'SHOpenFolderAndSelectItems@shell32.dll stdcall';

{ Setup side: make Windows' app list open the screens below. Quiet removal keeps
  using Inno's own QuietUninstallString. /NORESTART: the cover thumbnail DLL
  Explorer still holds is removed at the next start, no need to restart now. }
procedure RegisterUninstallUi();
begin
  if not RegWriteStringValue(HKCU, FushiUninstallKey(), 'UninstallString',
    '"' + ExpandConstant('{uninstallexe}') + '" /SILENT /NORESTART /FUSHIUI') then
    Log('UninstallString not updated; Windows will show the stock uninstaller.');
end;

{ Package managers append their own silent switches to UninstallString: nobody is
  there to answer, so the screens stay away and the data is kept. }
function HasUninstallUiSwitch(): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 1 to ParamCount do
  begin
    if (CompareText(ParamStr(Index), '/VERYSILENT') = 0) or
      (CompareText(ParamStr(Index), '/SUPPRESSMSGBOXES') = 0) then
    begin
      Result := False;
      Exit;
    end;
    if CompareText(ParamStr(Index), '/FUSHIUI') = 0 then
      Result := True;
  end;
end;

procedure StyleChoices();
var
  Detail, Size: String;
  Kind: Integer;
begin
  Md3StyleRow(KeepChoice.Handle, Md3KindChoice, CustomMessage('FushiKeepDataDetail'), '',
    UninstallForm.ControlsFlipped);
  Detail := CustomMessage('FushiDeleteDataDetail');
  Size := '';
  if DataState = DataShared then
    Detail := CustomMessage('FushiDeleteShared')
  else if DataState = DataUnknown then
    Detail := CustomMessage('FushiDeleteUnknown')
  else if SizeTimer = 0 then
    Size := SizeText(DataBytes)
  else
    Size := '…';
  Md3StyleRow(DeleteChoice.Handle, Md3KindDangerChoice, Detail, Size,
    UninstallForm.ControlsFlipped);
  Kind := Md3KindPrimary;
  UninstallButton.Caption := CustomMessage('FushiUninstallButton');
  if DeleteChoice.Checked then
  begin
    Kind := Md3KindDanger;
    UninstallButton.Caption := CustomMessage('FushiUninstallDeleteButton');
  end;
  Md3PlaceFooter(UninstallForm, UninstallCancel,
    Md3PlaceFooter(UninstallForm, UninstallButton,
      UninstallForm.ClientWidth - ScaleX(Md3Side), Kind, 112), Md3KindTonal, 84);
end;

procedure ChoiceClick(Sender: TObject);
begin
  StyleChoices();
end;

procedure StopSizeTimer();
begin
  if SizeTimer <> 0 then
    Md3KillTimer(0, SizeTimer);
  SizeTimer := 0;
end;

procedure SizeTick(Wnd: THandle; Msg: Cardinal; Id: TMd3NativeUInt; Time: Cardinal);
begin
  if (SizeTimer = 0) or not ContinueSizeScan(12) then
    Exit;
  StopSizeTimer();
  StyleChoices();
end;

procedure UninstallFormShown(Sender: TObject);
begin
  Md3StyleScene(UninstallHeader.Scene, 1, False, UninstallForm.ControlsFlipped);
  StyleChoices();
  if DataState = DataOwned then
  begin
    StartSizeScan();
    SizeTimer := UiSetTimer(0, 0, 15, CreateCallback(@SizeTick));
    StyleChoices();
  end;
end;

function NewChoice(const Caption: String; Top, Height: Integer): TNewRadioButton;
begin
  Result := TNewRadioButton.Create(UninstallForm);
  Result.Parent := UninstallForm;
  Result.StyleElements := [];
  Result.Color := Md3Surface;
  Result.Caption := Caption;
  Result.SetBounds(ScaleX(Md3Side), Top, UninstallForm.ClientWidth - ScaleX(2 * Md3Side), Height);
end;

function NewUninstallForm(var Header: TMd3Header; Height: Integer): TSetupForm;
begin
  Result := CreateCustomForm(Md3Width, Height, True, True);
  Result.Caption := 'Fushi';
  Md3CreateHeader(Result, Header);
end;

function AskUninstall(): Boolean;
var
  Top: Integer;
begin
  { An error below must end in "not uninstalled", never in an unasked removal. }
  Result := False;
  DeleteData := False;
  DataState := ReadDataLocations();
  UninstallForm := NewUninstallForm(UninstallHeader, 500);
  try
    Top := Md3ShowHeader(UninstallHeader, Md3SceneHeight, CustomMessage('FushiUninstallTitle'),
      CustomMessage('FushiUninstallDetail'), -1);
    KeepChoice := NewChoice(CustomMessage('FushiKeepData'), Top, ScaleY(78));
    KeepChoice.Checked := True;
    DeleteChoice := NewChoice(CustomMessage('FushiDeleteData'), Top + ScaleY(84), ScaleY(92));
    DeleteChoice.Enabled := DataState = DataOwned;
    UninstallCancel := Md3NewButton(UninstallForm, UninstallForm, SetupMessage(msgButtonCancel));
    UninstallCancel.ModalResult := mrCancel;
    UninstallCancel.Cancel := True;
    UninstallButton := Md3NewButton(UninstallForm, UninstallForm,
      CustomMessage('FushiUninstallButton'));
    UninstallButton.ModalResult := mrOk;
    { Enter must not uninstall: Cancel has the focus. }
    UninstallForm.ActiveControl := UninstallCancel;
    { Only now: checking a choice above would already call it. }
    KeepChoice.OnClick := @ChoiceClick;
    DeleteChoice.OnClick := @ChoiceClick;
    UninstallForm.OnShow := @UninstallFormShown;
    Md3StyleTitleBar(UninstallForm.Handle);
    Result := UninstallForm.ShowModal() = mrOk;
    DeleteData := Result and (DataState = DataOwned) and DeleteChoice.Checked;
  finally
    StopSizeTimer();
    StopSizeScan();
    UninstallForm.Free;
    UninstallForm := nil;
  end;
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  UninstallAsks := HasUninstallUiSwitch();
  if UninstallSilent() and not UninstallAsks then
    Exit;
  { The picture is removed with the program, so show a copy. }
  if CopyFile(ExpandConstant('{app}\uninstall_umiushi.png'),
    ExpandConstant('{tmp}\umiushi.png'), False) then
    Md3LoadMascot(ExpandConstant('{tmp}\umiushi.png'));
  if UninstallAsks then
    Result := AskUninstall();
end;

type
  TUiMessage = record
    Wnd: THandle;
    Msg, WParam, LParam, Time: Cardinal;
    X, Y: Integer;
  end;

function UiPeekMessage(var Msg: TUiMessage; Wnd: THandle; First, Last, Remove: Cardinal): Integer;
  external 'PeekMessageW@user32.dll stdcall';
function UiTranslateMessage(var Msg: TUiMessage): Integer;
  external 'TranslateMessage@user32.dll stdcall';
function UiDispatchMessage(var Msg: TUiMessage): Integer;
  external 'DispatchMessageW@user32.dll stdcall';

{ Long steps keep painting and answering Windows through this. Input is
  dropped: these screens have nothing to click. }
procedure PumpMessages();
var
  Msg: TUiMessage;
begin
  while UiPeekMessage(Msg, 0, 0, 0, 1) <> 0 do
    if ((Msg.Msg < $0100) or (Msg.Msg > $0109)) and
      ((Msg.Msg < $0200) or (Msg.Msg > $020E)) and (Msg.Msg <> $00A1) then
    begin
      UiTranslateMessage(Msg);
      UiDispatchMessage(Msg);
    end;
end;

{ Removing the files often takes less time than the walk: let it arrive. }
procedure FinishWalk(Panel: TPanel);
var
  Started: Cardinal;
begin
  Started := GetTickCount();
  while Md3SceneMoving(Panel) and (GetTickCount() - Started < 800) do
  begin
    PumpMessages();
    Sleep(5);
  end;
end;

{ Share of the whole bar that removing the program takes. }
function ProgramShare(): Extended;
begin
  Result := 1;
  if DeleteData then
    Result := 0.3;
end;

{ Inno reports uninstall progress only through its bar. }
function ProgressBarProc(Wnd: THandle; Msg: Cardinal; WParam: TMd3NativeUInt;
  LParam: TMd3NativeInt; SubclassId, RefData: TMd3NativeUInt): TMd3NativeInt;
var
  Done: Extended;
begin
  Result := Md3DefSubclassProc(Wnd, Msg, WParam, LParam);
  if Msg = Md3WmNcDestroy then
    Md3RemoveWindowSubclass(Wnd, ProgressSubclass, SubclassId)
  else if Msg = $0402 then { PBM_SETPOS }
  begin
    Done := WParam;
    Done := Done / 65535 * ProgramShare(); { TNewProgressBar's internal range }
    Md3ShowPercent(ProgressHeader, Done);
    Md3MoveScene(ProgressHeader.Scene, 1 - Done);
    if WParam >= 65535 then
      FinishWalk(ProgressHeader.Scene);
  end;
end;

procedure InitializeUninstallProgressForm();
begin
  if UninstallSilent() and not UninstallAsks then
    Exit;
  UninstallProgressForm.ClientWidth := ScaleX(Md3Width);
  UninstallProgressForm.ClientHeight := ScaleY(500);
  UninstallProgressForm.Position := poScreenCenter;
  Md3CreateHeader(UninstallProgressForm, ProgressHeader);
  { Keep the bar alive but out of sight; it still drives the taskbar button. }
  UninstallProgressForm.OuterNotebook.SetBounds(0, UninstallProgressForm.ClientHeight, 1, 1);
  UninstallProgressForm.CancelButton.Visible := False;
  UninstallProgressForm.Bevel.Visible := False;
  Md3ShowHeader(ProgressHeader, Md3SceneTall, CustomMessage('FushiUninstallingTitle'), '', 0);
  Md3StyleScene(ProgressHeader.Scene, 1, False, UninstallProgressForm.RightToLeft);
  Md3StyleTitleBar(UninstallProgressForm.Handle);
  ProgressSubclass := CreateCallback(@ProgressBarProc);
  Md3SetWindowSubclass(UninstallProgressForm.ProgressBar.Handle, ProgressSubclass,
    Md3ButtonSubclassId, 0);
end;

{ ---- After the program is gone ---- }

var
  LastProgress: Cardinal;

procedure DeletingProgress();
var
  Done: Extended;
begin
  if GetTickCount() - LastProgress < 30 then
    Exit;
  LastProgress := GetTickCount();
  Done := 1;
  if DataBytes > 0 then
    Done := DeletedBytes / DataBytes;
  if Done > 1 then
    Done := 1;
  Done := 0.3 + 0.7 * Done;
  Md3ShowPercent(UninstallHeader, Done);
  Md3MoveScene(UninstallHeader.Scene, 1 - Done);
  PumpMessages();
end;

procedure DeleteDataWithProgress();
begin
  UninstallForm := NewUninstallForm(UninstallHeader, 500);
  try
    Md3ShowHeader(UninstallHeader, Md3SceneTall, CustomMessage('FushiUninstallingTitle'),
      CustomMessage('FushiDeletingData'), 30);
    Md3StyleTitleBar(UninstallForm.Handle);
    UninstallForm.Show;
    Md3StyleScene(UninstallHeader.Scene, 0.7, False, UninstallForm.ControlsFlipped);
    { The scan may have been cut short by a quick click. }
    StartSizeScan();
    while not ContinueSizeScan(30) do
      PumpMessages();
    DataLeftover := DeleteUserData();
  finally
    UninstallForm.Free;
    UninstallForm := nil;
  end;
end;

{ Opens Explorer with the folder selected, without starting a process. }
procedure OpenFolderClick(Sender: TObject);
var
  Item: TMd3NativeUInt;
begin
  Item := PathToItem(OpenTarget);
  if Item = 0 then
    Exit;
  ShowItem(Item, 0, 0, 0);
  FreeItem(Item);
end;

procedure DoneShown(Sender: TObject);
begin
  Md3StyleScene(UninstallHeader.Scene, 0, False, UninstallForm.ControlsFlipped);
  { It walks out of the window; only the tail stays in view. }
  Md3MoveScene(UninstallHeader.Scene, -0.21);
  Md3PlaceFooter(UninstallForm, UninstallButton, UninstallForm.ClientWidth - ScaleX(Md3Side),
    Md3KindPrimary, 112);
  if FolderCard <> nil then
  begin
    Md3StyleRow(FolderCard.Handle, Md3KindCard, '', '', False);
    Md3StyleRow(OpenFolderButton.Handle, Md3KindTonal, 'card', '', False);
  end;
end;

procedure ShowUninstalled();
var
  Top, Width, ButtonWidth, TextHeight: Integer;
  Detail: String;
begin
  if FileExists(ExpandConstant('{app}\fushi.exe')) then
  begin
    OpenTarget := ExpandConstant('{app}');
    Detail := CustomMessage('FushiUninstalledLeft');
  end
  else if DataLeftover <> '' then
  begin
    OpenTarget := DataLeftover;
    Detail := CustomMessage('FushiUninstalledLeft');
  end
  else if DeleteData then
    Detail := CustomMessage('FushiUninstalledDeleted')
  else
  begin
    OpenTarget := DataFolder;
    Detail := CustomMessage('FushiUninstalledKept');
  end;
  if (OpenTarget <> '') and not DirExists(OpenTarget) then
    OpenTarget := '';

  UninstallForm := NewUninstallForm(UninstallHeader, 500);
  try
    Top := Md3ShowHeader(UninstallHeader, Md3SceneHeight,
      CustomMessage('FushiUninstalledTitle'), Detail, -1);
    UninstallButton := Md3NewButton(UninstallForm, UninstallForm, CustomMessage('FushiCloseButton'));
    UninstallButton.ModalResult := mrOk;
    UninstallButton.Default := True;
    UninstallButton.Cancel := True;
    FolderCard := nil;
    if OpenTarget <> '' then
    begin
      Width := UninstallForm.ClientWidth - ScaleX(2 * Md3Side);
      FolderCard := Md3Panel(UninstallForm, UninstallForm, Md3SurfaceContainer);
      FolderCard.SetBounds(ScaleX(Md3Side), Top, Width, ScaleY(Md3RowHeight));
      OpenFolderButton := Md3NewButton(UninstallForm, FolderCard, CustomMessage('FushiOpenFolder'));
      OpenFolderButton.OnClick := @OpenFolderClick;
      ButtonWidth := Md3ButtonWidth(UninstallForm, OpenFolderButton.Caption, ScaleX(84));
      FolderLabel := Md3Label(UninstallForm, FolderCard, 10, True, Md3OnSurface, Md3SurfaceContainer);
      FolderLabel.Caption := CustomMessage('FushiDataRootLabel');
      if Detail = CustomMessage('FushiUninstalledLeft') then
        FolderLabel.Caption := ExtractFileName(OpenTarget);
      FolderLabel.Left := ScaleX(18);
      FolderLabel.Top := ScaleY(9);
      FolderPath := Md3Label(UninstallForm, FolderCard, 9, False, Md3OnSurfaceVariant,
        Md3SurfaceContainer);
      FolderPath.Caption := OpenTarget;
      TextHeight := Md3PlaceText(UninstallForm, FolderPath, ScaleX(18), ScaleY(31),
        Width - ButtonWidth - ScaleX(46));
      FolderCard.Height := ScaleY(31 + 11) + TextHeight;
      OpenFolderButton.SetBounds(Width - ScaleX(14) - ButtonWidth,
        (FolderCard.Height - ScaleY(32)) div 2, ButtonWidth, ScaleY(32));
    end;
    UninstallForm.ActiveControl := UninstallButton;
    UninstallForm.OnShow := @DoneShown;
    Md3StyleTitleBar(UninstallForm.Handle);
    UninstallForm.ShowModal();
  finally
    UninstallForm.Free;
    UninstallForm := nil;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if not UninstallAsks then
    Exit;
  if (CurUninstallStep = usPostUninstall) and DeleteData then
    DeleteDataWithProgress()
  else if CurUninstallStep = usDone then
    ShowUninstalled();
end;

procedure DeinitializeUninstall();
begin
  Md3FinalizeControls();
end;
