import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart' show fushiDatabaseFileName;

/// 守卫：卸载界面的「连数据一起删除」只删 Fushi 自己建的目录，且默认保留。
///
/// 删掉的书库找不回来，而这段 Pascal 只有 Windows 打包时才编译，所以把三件事钉死：
///  - 目录名与偏好键跟 [AppPaths] 同源，Dart 改了这里就红；
///  - 老安装（书库直接摊在「文档」里）和读不准的情况一律不给删；
///  - 没有人点过「删除」（静默卸载、直接运行 unins000.exe、中途出错）就不删。
void main() {
  String read(String name) =>
      File('windows/installer/$name').readAsStringSync();
  String collapse(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
  String block(String code, String head) {
    final String? found = RegExp(
      '${RegExp.escape(head)}[\\s\\S]*?^end;',
      multiLine: true,
    ).firstMatch(code)?.group(0);
    expect(found, isNotNull, reason: 'expected $head');
    return collapse(found!);
  }

  test('locations use the names AppPaths uses', () {
    final String code = block(
      read('uninstall_data.iss'),
      'function ReadDataLocations(): Integer;',
    );
    for (final String key in <String>[
      AppPaths.dataRootPrefKey,
      AppPaths.documentsLayoutPrefKey,
      AppPaths.documentsContainerPrefKey,
    ]) {
      expect(code, contains("JsonString(Json, 'flutter.$key', Found)"));
    }
    for (final String child in <String>[
      AppPaths.dataRootDocumentsChild,
      AppPaths.dataRootSupportChild,
    ]) {
      expect(code, contains("AddDataTarget(AddBackslash(Root) + '$child');"));
    }
    expect(
      code,
      contains(
        "(Layout <> '${AppPaths.documentsLayoutNested}') or "
        "((Container <> '${AppPaths.documentsContainerFushi}') and "
        "(Container <> '${AppPaths.documentsContainerHibiki}')) then Exit;",
      ),
    );
  });

  test('a chosen folder must be provably a Fushi data folder', () {
    final String usable = block(
      read('uninstall_data.iss'),
      'function IsUsableDataRoot(const Root: String): Boolean;',
    );
    // `<个人文件夹>\documents` 就是用户自己的「文档」（Windows 不分大小写）。
    for (final String own in <String>[
      "ExpandConstant('{app}')",
      "GetEnv('USERPROFILE')",
      "GetEnv('OneDrive')",
      "ExtractFileDir(ExpandConstant('{#FushiDocumentsDir}'))",
    ]) {
      expect(usable, contains('(not IsSameOrAncestorDir(Root, $own)) and'));
    }
    expect(
      block(
        read('uninstall_data.iss'),
        'function ReadDataLocations(): Integer;',
      ),
      contains(
        'if not FileExists(AddBackslash(Root) + '
        "'${AppPaths.dataRootSupportChild}\\$fushiDatabaseFileName') then Exit;",
      ),
      reason: '设置里的路径可能来自别的电脑：没有主库就不算 Fushi 的数据',
    );
  });

  test('a library mixed into Documents is never offered', () {
    final String code = block(
      read('uninstall_data.iss'),
      'function ReadDataLocations(): Integer;',
    );
    // 整个分支逐字比对：里面多出任何一句（例如登记删除目标）都算红。
    expect(
      code,
      contains(
        "if Layout = '${AppPaths.documentsLayoutFlat}' then begin "
        "DataFolder := ExpandConstant('{#FushiDocumentsDir}'); "
        'Result := DataShared; Exit; end;',
      ),
    );
    expect(
      code,
      contains('begin Result := DataUnknown; SetArrayLength(DataTargets, 0);'),
      reason: 'every early exit must mean "cannot tell"',
    );
    expect(
      RegExp(r'Result := DataOwned;').allMatches(code).length,
      1,
      reason: 'only the fully understood case may offer deletion',
    );
  });

  test('links are removed, never followed', () {
    final String code = block(
      read('uninstall_data.iss'),
      'procedure DeleteDataTree(const Dir: String);',
    );
    expect(
      code,
      contains(
        'if (Rec.Attributes and ReparsePoint) <> 0 then '
        r"RemoveDir(Dir + '\' + Rec.Name) else",
      ),
    );
    expect(
      code,
      contains(r"DelTree(Dir + '\*', False, True, False);"),
      reason: 'files of one folder at a time, no blanket recursion',
    );
    final String all = block(
      read('uninstall_data.iss'),
      'function DeleteUserData(): String;',
    );
    expect(
      all,
      contains(
        'if IsLink(Target) then RemoveDir(Target) else '
        'DeleteDataTree(LongPath(Target));',
      ),
    );
    expect(
      all,
      contains(
        'if not IsLink(ExtractFileDir(Target)) then '
        'RemoveDir(ExtractFileDir(Target));',
      ),
      reason: 'RemoveDirectory 删联接不看里面空不空',
    );
  });

  test('data is deleted only after the user picked it', () {
    final String ui = read('uninstall_ui.iss');
    final String ask = block(ui, 'function AskUninstall(): Boolean;');
    expect(ask, contains('Result := False; DeleteData := False;'));
    expect(ask, contains('KeepChoice.Checked := True;'));
    expect(ask, isNot(contains('DeleteChoice.Checked := True')));
    expect(
      ask,
      contains(
        'DeleteData := Result and (DataState = DataOwned) and '
        'DeleteChoice.Checked;',
      ),
    );
    expect(
      RegExp(r'DeleteData := ').allMatches(ui).length,
      2,
      reason: 'nothing else may turn deletion on',
    );
    expect(
      block(ui, 'procedure CurUninstallStepChanged('),
      contains(
        'if not UninstallAsks then Exit; '
        'if (CurUninstallStep = usPostUninstall) and DeleteData then',
      ),
    );
    expect(RegExp(r'DeleteUserData\(\)').allMatches(ui).length, 1);
  });

  test('silent switches win over the UI switch', () {
    final String code = block(
      read('uninstall_ui.iss'),
      'function HasUninstallUiSwitch(): Boolean;',
    );
    expect(
      code,
      contains(
        "if (CompareText(ParamStr(Index), '/VERYSILENT') = 0) or "
        "(CompareText(ParamStr(Index), '/SUPPRESSMSGBOXES') = 0) then "
        'begin Result := False; Exit; end;',
      ),
      reason: '包管理器会在 UninstallString 后面追加自己的静默开关',
    );
  });

  test('Windows opens this UI, quiet removal keeps its own command', () {
    final String code = block(
      read('uninstall_ui.iss'),
      'procedure RegisterUninstallUi();',
    );
    expect(code, contains("'UninstallString'"));
    expect(code, contains('/SILENT /NORESTART /FUSHIUI'));
    expect(code, isNot(contains('QuietUninstallString')));
    expect(read('fushi.iss'), contains('  RegisterUninstallUi();'));
  });
}
