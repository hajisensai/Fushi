{ Which folders hold the user's data, and deleting exactly those.

  Only folders Fushi creates for itself are ever deleted:
    - a chosen data location: its "documents" and "support" subfolders;
    - the default location: <Documents>\Fushi\data (or the older Hibiki\data);
    - %APPDATA%\Fushi\Fushi (database, settings) and the browser/cache folders
      Fushi keeps under %LOCALAPPDATA%\Fushi.
  Old installs keep the library directly in Documents ("flat" layout), where
  names such as "videos" may belong to the user. That case, and anything that
  cannot be read with certainty, is never offered for deletion. Names mirror
  AppPaths; windows_installer_uninstall_data_guard_test.dart ties them together. }
#ifndef FushiSupportDir
  #define FushiSupportDir "{userappdata}\Fushi\Fushi"
#endif
#ifndef FushiLocalDir
  #define FushiLocalDir "{localappdata}\Fushi"
#endif
#ifndef FushiDocumentsDir
  #define FushiDocumentsDir "{userdocs}"
#endif

function GetTickCount(): Cardinal;
  external 'GetTickCount@kernel32.dll stdcall';

const
  DataOwned = 1;
  DataShared = 2;
  DataUnknown = 3;
  ReparsePoint = $400;

var
  { The folder to show to the user, and every folder to delete. }
  DataFolder: String;
  DataTargets: array of String;
  ScanStack: array of String;
  ScanRecord: TFindRec;
  ScanOpen: Boolean;
  DataBytes, DeletedBytes: Int64;

{ A string value of shared_preferences.json. Found is False when the key is
  absent; an unreadable value raises, which the caller treats as "unknown". }
function JsonString(const Json, Key: String; var Found: Boolean): String;
var
  At: Integer;
  Ch: String;
begin
  Result := '';
  At := Pos('"' + Key + '":', Json);
  Found := At > 0;
  if not Found then
    Exit;
  At := At + Length(Key) + 3;
  while Copy(Json, At, 1) = ' ' do
    At := At + 1;
  if Copy(Json, At, 1) <> '"' then
    RaiseException('not a string: ' + Key);
  At := At + 1;
  while True do
  begin
    if At > Length(Json) then
      RaiseException('unterminated: ' + Key);
    Ch := Copy(Json, At, 1);
    if Ch = '"' then
      Exit;
    if Ch = '\' then
    begin
      At := At + 1;
      Ch := Copy(Json, At, 1);
      if Ch = 'u' then
      begin
        Ch := Chr(StrToInt('$' + Copy(Json, At + 1, 4)));
        At := At + 4;
      end
      else if (Ch <> '\') and (Ch <> '/') and (Ch <> '"') then
        RaiseException('unexpected escape: ' + Key);
    end;
    Result := Result + Ch;
    At := At + 1;
  end;
end;

procedure AddDataTarget(const Dir: String);
var
  Index: Integer;
begin
  if not DirExists(Dir) then
    Exit;
  Index := GetArrayLength(DataTargets);
  SetArrayLength(DataTargets, Index + 1);
  DataTargets[Index] := Dir;
end;

{ A drive or share root, a relative path or a folder holding the program can
  only mean a damaged setting. Right under the user's own folder (or the OneDrive
  folder, or wherever Documents lives) "documents" is the real Documents folder. }
function IsUsableDataRoot(const Root: String): Boolean;
begin
  Result := (Length(Root) > 3) and
    ((Copy(Root, 2, 2) = ':\') or (Copy(Root, 1, 2) = '\\')) and
    (Pos('\..', Root) = 0) and
    (not IsSameOrAncestorDir(Root, ExpandConstant('{app}'))) and
    (not IsSameOrAncestorDir(Root, GetEnv('USERPROFILE'))) and
    (not IsSameOrAncestorDir(Root, GetEnv('OneDrive'))) and
    (not IsSameOrAncestorDir(Root, ExtractFileDir(ExpandConstant('{#FushiDocumentsDir}')))) and
    DirExists(Root);
end;

function ReadDataLocations(): Integer;
var
  Lines: TArrayOfString;
  Support, Local, Json, Root, Layout, Container: String;
  Names: array of String;
  Index: Integer;
  Found: Boolean;
begin
  Result := DataUnknown;
  SetArrayLength(DataTargets, 0);
  DataFolder := '';
  Support := ExpandConstant('{#FushiSupportDir}');
  if not LoadStringsFromFile(Support + '\shared_preferences.json', Lines) then
    Exit;
  Json := '';
  for Index := 0 to GetArrayLength(Lines) - 1 do
    Json := Json + Lines[Index];
  try
    Root := RemoveBackslashUnlessRoot(Trim(JsonString(Json, 'flutter.data_root', Found)));
    if Root <> '' then
    begin
      if not IsUsableDataRoot(Root) then
        Exit;
      { Settings can name a folder this library was never in (copied from another
        computer, a different disk under the same letter). The database proves it. }
      if not FileExists(AddBackslash(Root) + 'support\fushi.db') then
        Exit;
      DataFolder := Root;
      AddDataTarget(AddBackslash(Root) + 'documents');
      AddDataTarget(AddBackslash(Root) + 'support');
    end
    else
    begin
      Layout := JsonString(Json, 'flutter.documents_layout', Found);
      if Layout = 'flat' then
      begin
        DataFolder := ExpandConstant('{#FushiDocumentsDir}');
        Result := DataShared;
        Exit;
      end;
      Container := JsonString(Json, 'flutter.documents_container', Found);
      if (Layout <> 'nested') or ((Container <> 'Fushi') and (Container <> 'Hibiki')) then
        Exit;
      DataFolder := ExpandConstant('{#FushiDocumentsDir}\') + Container + '\data';
      AddDataTarget(DataFolder);
    end;
  except
    Log('Data location: ' + GetExceptionMessage);
    SetArrayLength(DataTargets, 0);
    DataFolder := '';
    Exit;
  end;
  { Logins and caches. The program folder is usually this same folder, so it is
    never deleted as a whole. }
  Local := ExpandConstant('{#FushiLocalDir}');
  Names := ['Fushi', 'ClipboardPanelWebView2', 'GlobalLookupWebView2', 'MangaWebView2',
    'WebVideoWebView2', 'WebVideoWebView2-4k', 'WebView2', 'crashdumps', 'ctl'];
  for Index := 0 to GetArrayLength(Names) - 1 do
    AddDataTarget(Local + '\' + Names[Index]);
  { Last: it holds the setting that says where everything else is. }
  AddDataTarget(Support);
  Result := DataOwned;
end;

{ Book titles easily push a path past 260 characters. }
function LongPath(const Path: String): String;
begin
  if Copy(Path, 1, 2) = '\\' then
    Result := '\\?\UNC' + Copy(Path, 2, Length(Path))
  else
    Result := '\\?\' + Path;
end;

{ ---- Size, measured in slices so the window stays responsive ---- }

procedure StartSizeScan();
var
  Index: Integer;
begin
  DataBytes := 0;
  ScanOpen := False;
  SetArrayLength(ScanStack, GetArrayLength(DataTargets));
  for Index := 0 to GetArrayLength(DataTargets) - 1 do
    ScanStack[Index] := LongPath(DataTargets[Index]);
end;

function FileBytes(const Rec: TFindRec): Int64;
begin
  Result := Rec.SizeHigh;
  Result := Result * 65536 * 65536 + Rec.SizeLow;
end;

var
  ScanDir: String;

{ Runs for about Milliseconds; True once everything is counted. }
function ContinueSizeScan(Milliseconds: Cardinal): Boolean;
var
  Started: Cardinal;
  Last: Integer;
begin
  Started := GetTickCount;
  Result := False;
  while GetTickCount - Started < Milliseconds do
  begin
    if not ScanOpen then
    begin
      Last := GetArrayLength(ScanStack) - 1;
      if Last < 0 then
      begin
        Result := True;
        Exit;
      end;
      ScanDir := ScanStack[Last];
      SetArrayLength(ScanStack, Last);
      ScanOpen := FindFirst(ScanDir + '\*', ScanRecord);
      if not ScanOpen then
        Continue;
    end;
    if (ScanRecord.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
      DataBytes := DataBytes + FileBytes(ScanRecord)
    else if (ScanRecord.Name <> '.') and (ScanRecord.Name <> '..') and
      ((ScanRecord.Attributes and ReparsePoint) = 0) then
    begin
      Last := GetArrayLength(ScanStack);
      SetArrayLength(ScanStack, Last + 1);
      ScanStack[Last] := ScanDir + '\' + ScanRecord.Name;
    end;
    if not FindNext(ScanRecord) then
    begin
      FindClose(ScanRecord);
      ScanOpen := False;
    end;
  end;
end;

procedure StopSizeScan();
begin
  if ScanOpen then
    FindClose(ScanRecord);
  ScanOpen := False;
  SetArrayLength(ScanStack, 0);
end;

function SizeText(Bytes: Int64): String;
var
  Tenths: Int64;
begin
  Tenths := Bytes * 10 div 1073741824;
  if Tenths >= 10 then
    Result := IntToStr(Tenths div 10) + '.' + IntToStr(Tenths mod 10) + ' GB'
  else
    Result := IntToStr(Bytes div 1048576) + ' MB';
end;

{ ---- Deleting ---- }

procedure DeletingProgress(); forward;

{ Depth first. Links and junctions are removed themselves; what they point to
  is somebody else's and stays. }
procedure DeleteDataTree(const Dir: String);
var
  Rec: TFindRec;
  Folders: array of String;
  Index: Integer;
  Bytes: Int64;
begin
  Bytes := 0;
  if FindFirst(Dir + '\*', Rec) then
  begin
    try
      repeat
        if (Rec.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
          Bytes := Bytes + FileBytes(Rec)
        else if (Rec.Name <> '.') and (Rec.Name <> '..') then
        begin
          if (Rec.Attributes and ReparsePoint) <> 0 then
            RemoveDir(Dir + '\' + Rec.Name)
          else
          begin
            Index := GetArrayLength(Folders);
            SetArrayLength(Folders, Index + 1);
            Folders[Index] := Dir + '\' + Rec.Name;
          end;
        end;
      until not FindNext(Rec);
    finally
      FindClose(Rec);
    end;
  end;
  { Files of this folder only, including read-only ones. }
  DelTree(Dir + '\*', False, True, False);
  DeletedBytes := DeletedBytes + Bytes;
  DeletingProgress();
  for Index := 0 to GetArrayLength(Folders) - 1 do
    DeleteDataTree(Folders[Index]);
  RemoveDir(Dir);
end;

{ A folder that cannot be looked at counts as a link: links are never entered. }
function IsLink(const Dir: String): Boolean;
var
  Rec: TFindRec;
begin
  Result := True;
  if FindFirst(Dir, Rec) then
  begin
    Result := (Rec.Attributes and ReparsePoint) <> 0;
    FindClose(Rec);
  end;
end;

{ Returns the first folder that could not be removed completely, or ''. }
function DeleteUserData(): String;
var
  Index: Integer;
  Target: String;
begin
  Result := '';
  DeletedBytes := 0;
  for Index := 0 to GetArrayLength(DataTargets) - 1 do
  begin
    Target := DataTargets[Index];
    if IsLink(Target) then
      RemoveDir(Target)
    else
      DeleteDataTree(LongPath(Target));
    if DirExists(Target) then
    begin
      Log('Data not fully deleted: ' + Target);
      if Result = '' then
        Result := Target;
    end;
    { The container goes only when nothing else is left in it. RemoveDir takes a
      link away even when the folder behind it is not empty, so links stay. }
    if not IsLink(ExtractFileDir(Target)) then
      RemoveDir(ExtractFileDir(Target));
  end;
end;
