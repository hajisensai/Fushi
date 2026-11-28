import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

import '../helpers/scan_scale.dart';
import '../helpers/storage_derivation_scan.dart';

/// D1 守卫：受管目录只从登记表派生（接替被删掉的 `documents_whitelist_guard_test`）。
///
/// 旧守卫的做法是「扫出 documents 根的字面量派生点，再对一遍手写白名单」。白名单现在
/// 由登记表派生（`AppPaths.fushiOwnedDocumentsEntries`），所以对齐不再需要守；要守的
/// 变成「有没有人绕开登记表手拼目录」——绕开了，那个目录就不在迁移白名单 / 存储类目 /
/// 证据豁免里，数据根迁移会把它留在旧位置（TODO-1226 同型）。
///
/// 四层：
///  1. documents 根的三种手拼写法：**零容忍**（迁完了，一处都不该再有）；
///  2. 已登记区域的目录名不许在登记表之外的路径构造里手写：从登记表**派生**出要查的
///     名字，新登记一个区域自动纳入；存量只减不增；
///  3. 持久数据根（documents / support / 平台 support）下「根 + 字面量」的派生点：
///     **零容忍、没有基线**（拍板台 design-arch-b1-storage-areas 把存量全部登记成了
///     区域，原来那份只减不增的棘轮清单已经清空并删除）；
///  4. 生产迁移入口确实把登记表派生的白名单接给了迁移引擎。
void main() {
  const List<String> scanRoots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_audio/lib',
  ];

  late final List<File> sources = <File>[
    for (final String root in scanRoots) ...dartSourcesUnder(root),
  ];

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what: 'fushi/lib + fushi_engine/lib + fushi_audio/lib 下的 .dart',
      atLeast: 3600,
      measured: 4500,
    );
  });

  test('documents 根没有任何手拼字面量的派生点（零容忍）', () {
    final Map<String, List<String>> hits = <String, List<String>>{};
    for (final File f in sources) {
      final String code = codeOf(f);
      for (final RegExp re in kDocumentsLiteralDerivations) {
        for (final RegExpMatch m in re.allMatches(code)) {
          (hits[posixPath(f)] ??= <String>[]).add(m.group(0)!);
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          'documents 根下的目录必须先登记成区域（app_storage_areas.dart 的 '
          'AppStorageArea / fushi_engine 的 EngineStorageArea），再用 '
          'AppPaths.areaDirectory / area.pathUnder 取路径。手拼字面量的目录不在数据根'
          '迁移白名单里，老扁平布局的用户迁移后它会留在旧根（数据分家）：$hits',
    );
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写（只减不增）', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kAppStorageAreas.areas) ...a.topLevelNames,
    };
    expect(areaNames.length, greaterThan(30));
    final Map<String, Set<String>> actual = registeredNameLiterals(
      sources,
      areaNames: areaNames,
      registryFiles: const <String>{
        'fushi_engine/lib/foundation/storage_area.dart',
        'lib/src/storage/app_storage_areas.dart',
        'lib/src/storage/export_directory.dart',
        'fushi_engine/lib/sync/fushi_sync_server.dart',
      },
    );
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(actual: actual, baseline: _registeredNameBaseline);
    expect(
      diff.added,
      isEmpty,
      reason:
          '这些文件在拼路径时手写了已登记区域的目录名。改成从区域取'
          '（EngineStorageArea.x.pathUnder(...) / AppPaths.areaDirectory(...) / '
          'area.topLevelName），不要往基线里加：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '这些字面量已经迁走了，把它们从 _registeredNameBaseline 里删掉：${diff.stale}',
    );
  });

  test('持久数据根下没有任何手拼字面量的派生点（零容忍，没有基线）', () {
    expect(
      rootLiteralDerivations(
        sources,
        pattern: kPersistentRootLiteralDerivation,
      ),
      isEmpty,
      reason:
          '数据根（documents / support / 平台 support）下的目录或状态文件必须先登记成'
          '区域（app_storage_areas.dart 的 AppStorageArea / fushi_engine 的 '
          'EngineStorageArea，写明类目、性质与可删性），再用 AppPaths.areaDirectory / '
          'area.pathUnder(根路径) 取路径。手拼字面量的目录不在登记表里：存储页会把它'
          '归进「数据库 · 只读」，迁移 / 清理也不认识它。这里没有基线可加。',
    );
  });

  test('历史 `/` 拼接形态的调用点只减不增（路径存储格式统一前的冻结形态）', () {
    final Map<String, int> actual = <String, int>{};
    for (final File f in sources) {
      final int n = 'slashJoinedPathUnder('.allMatches(codeOf(f)).length;
      if (n > 0) actual[posixPath(f)] = n;
    }
    expect(actual, <String, int>{
      '../packages/fushi_engine/lib/foundation/storage_area.dart': 1,
      'lib/src/anki/card_source_router.dart': 1,
      'lib/src/models/app_model.dart': 2,
      'lib/src/pages/implementations/home_page.dart': 1,
      'lib/src/sync/manual_sync_ui.dart': 2,
    }, reason: '新代码用 pathUnder；这里只留登记表落地前就用 `/` 手拼、且字符串会进持久化的调用点');
  });

  test('生产迁移入口把登记表派生的白名单接给了迁移引擎', () {
    // 白名单本身就是登记表的派生量（不是另一份清单）。
    expect(
      AppPaths.fushiOwnedDocumentsEntries,
      kAppStorageAreas.dataRootDocumentsEntries,
    );
    final File wiring = File(
      'lib/src/sync/sync_settings_schema/data_root.part.dart',
    );
    expect(wiring.existsSync(), isTrue);
    final String src = wiring.readAsStringSync();
    expect(
      RegExp(
        r'documentsTopLevelIncludeNames:\s*sharedDocumentsRoot\s*'
        r'\?\s*AppPaths\.fushiOwnedDocumentsEntries\s*:\s*null',
      ).hasMatch(src),
      isTrue,
      reason:
          '数据根迁移 UI 必须在默认根（共享 Documents）时把 '
          'AppPaths.fushiOwnedDocumentsEntries 传给 DataRootMigrationRequest.'
          'documentsTopLevelIncludeNames，否则会整树搬移用户 Documents（TODO-1226）。',
    );
  });
}

/// 路径构造里手写的已登记区域名（存量；只减不增）。
///
/// - `audiobook_storage.dart`：fushi_audio 在登记表（fushi_engine）之下，引用不到区域；
///   它的 persist 目录派生是有声书所有者的单一实现，存储页直接调它，不另抄一份。
const Map<String, Set<String>> _registeredNameBaseline = <String, Set<String>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart': <String>{
    'audiobooks',
  },
};
