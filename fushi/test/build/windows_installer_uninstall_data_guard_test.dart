import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_paths.dart';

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
    final int start = code.indexOf(head);
    expect(start, greaterThanOrEqualTo(0), reason: 'expected $head');
    return collapse(
      code.substring(
        start,
        code.indexOf(RegExp(r'^end;', multiLine: true), start),
      ),
    );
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

  test('a library mixed into Documents is never offered', () {
    final String code = block(
      read('uninstall_data.iss'),
      'function ReadDataLocations(): Integer;',
    );
    final int flat = code.indexOf(
      "if Layout = '${AppPaths.documentsLayoutFlat}' then",
    );
    expect(flat, greaterThan(0));
    final String branch = code.substring(flat, code.indexOf('end;', flat));
    expect(branch, contains('Result := DataShared; Exit;'));
    expect(branch, isNot(contains('AddDataTarget')));
    expect(code, startsWith(RegExp(r'.*begin Result := DataUnknown;')));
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
