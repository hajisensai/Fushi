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
///  3. 「根 + 路径段」的派生点（判据见 `storage_derivation_scan.dart` 的
///     [rootDerivationsIn]，与 fushi_server 的守卫是**同一条**）：除了
///     [_pendingLayoutMigration] 里那几处「登记要先改布局」的，一处都不许有；
///  4. 平台 Application Support 目录只经 `AppPaths.platformSupportRootDirectory` 取
///     （测试 / 隔离运行模式下它落在测试根里）；
///  5. 生产迁移入口确实把登记表派生的白名单接给了迁移引擎。
///
/// 第 3 层是词法守卫：根经名字不像根的形参传下去再拼的写法它认不出，那要靠取根函数的
/// 返回类型封堵（另一条流）。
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

  group('判据本身（app 与 fushi_server 共用的那一条）', () {
    Set<String> hits(String code) => rootDerivationsIn(code);

    test('根变量 / 取根调用后面拼字面量', () {
      expect(hits("p.join(support.path, 'x_dir')"), <String>{'x_dir'});
      expect(hits(r"'${docs.path}/y_dir'"), <String>{'y_dir'});
      expect(
        hits("p.join((await AppPaths.supportRootDirectory()).path, 'z')"),
        <String>{'z'},
      );
      expect(hits("File(p.join(_supportRoot.path, 'state.json'))"), <String>{
        'state.json',
      });
      expect(hits("p.join(paths.temp.path, 'work')"), <String>{'work'});
      expect(hits("p.join(dataDir.path, 'sync-x')"), <String>{'sync-x'});
    });

    test('用平台分隔符、字符串相加拼出来的同样算', () {
      expect(
        hits(
          r"'${appModel.appDirectory.path}${Platform.pathSeparator}adblock'",
        ),
        <String>{'adblock'},
      );
      expect(hits("support.path + '/joined'"), <String>{'joined'});
      expect(
        hits("support.path + Platform.pathSeparator + 'joined2'"),
        <String>{'joined2'},
      );
    });

    test('把字面量换成命名常量绕不过去', () {
      expect(hits('p.join(support.path, _kExtensionDirName)'), <String>{
        '_kExtensionDirName',
      });
      expect(hits(r"File('${appDir.path}/$_kStateFileName')"), <String>{
        '_kStateFileName',
      });
      expect(
        hits(r"Directory('${appDir.path}/${AppPaths.metricKitDirectoryName}')"),
        <String>{'AppPaths.metricKitDirectoryName'},
      );
      expect(hits('p.join(supportRoot.path, recordFileName)'), <String>{
        'recordFileName',
      });
    });

    test('由取根调用绑定的变量不论叫什么都算根', () {
      expect(
        hits(
          'final Directory root = await AppPaths.supportRootDirectory();\n'
          r"return Directory('${root.path}${Platform.pathSeparator}backdrop');",
        ),
        <String>{'backdrop'},
      );
      expect(
        hits(
          'final Directory dir = await getTemporaryDirectory();\n'
          "final String out = p.join(dir.path, 'fixed.aac');",
        ),
        <String>{'fixed.aac'},
      );
    });

    test('有证据不是根的变量：绑定自 createTemp / 区域接口', () {
      expect(
        hits(
          "final Directory tmp = createSourceScanTempDir('scan_');\n"
          "final Directory root = Directory(p.join(tmp.path, 'volume'));",
        ),
        isEmpty,
      );
      expect(
        hits(
          "final Directory tempDir = await Directory.systemTemp.createTemp('x');\n"
          "final File f = File(p.join(tempDir.path, 'cover.jpg'));",
        ),
        isEmpty,
      );
      expect(
        hits(
          'final Directory cacheDir = await AppPaths.areaDirectory(area);\n'
          "final File f = File(p.join(cacheDir.path, 'index.json'));",
        ),
        isEmpty,
      );
    });

    test('运行时拼名字的条目：缓存根下不算，持久根下照样算', () {
      expect(hits(r"p.join(tempDir.path, 'clip_$stamp.aac')"), isEmpty);
      expect(
        hits(
          'final Directory dir = await getTemporaryDirectory();\n'
          r"p.join(dir.path, 'frame_${now}.jpg');",
        ),
        isEmpty,
      );
      expect(hits(r"p.join(support.path, 'local_$stamp.db')"), <String>{
        'local_',
      });
      expect(
        hits(
          'final Directory temp = await getTemporaryDirectory();\n'
          r"'${temp.path}/work_' '${DateTime.now().microsecondsSinceEpoch}'",
        ),
        isEmpty,
      );
      // 标识符段：形参 / 局部变量是运行时的名字，文件里声明成 const 的不是。
      expect(
        hits(
          'Future<File> f(String fileName) async {\n'
          r"  return File('${tmpDir.path}/$fileName');"
          '\n}',
        ),
        isEmpty,
      );
      expect(
        hits(
          "static const String directoryName = 'lists';\n"
          'Directory(p.join(cacheRoot.path, directoryName));',
        ),
        <String>{'directoryName'},
      );
      expect(hits('File(p.join(support.path, fileName))'), <String>{
        'fileName',
      });
      // 缓存根下名字固定的目录照样要登记。
      expect(hits("p.join(tempDir.path, 'fixed_dir', name)"), <String>{
        'fixed_dir',
      });
    });

    test('map 的下一个键、区域接口、函数调用都不是路径段', () {
      expect(hits("'documents': docs.path, 'support': support.path,"), isEmpty);
      expect(hits('AREA.pathUnder(support.path)'), isEmpty);
      expect(hits('p.join(support.path, nameFor(id))'), isEmpty);
      expect(hits('copy(from: support.path, fileName: name)'), isEmpty);
    });
  });

  test('没有不经登记表从数据根手拼的目录 / 状态文件', () {
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(
      actual: rootDerivations(sources),
      baseline: _pendingLayoutMigration,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '数据根下的目录或状态文件必须先登记成区域（app_storage_areas.dart 的 '
          'AppStorageArea / fushi_engine 的 EngineStorageArea、HostSubsystemArea，'
          '写明类目、性质与可删性），再用 AppPaths.areaDirectory / area.pathUnder(根路径) '
          '取路径。手拼的目录不在登记表里：存储页会把它归进「数据库 · 只读」，迁移 / 清理'
          '也不认识它。区域内部的目录别起根的名字（见判据说明）。'
          '_pendingLayoutMigration 不是可以往里加的基线：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '已经迁走，从 _pendingLayoutMigration 里删掉：${diff.stale}',
    );
  });

  test(
    '平台 Application Support 目录只经 AppPaths.platformSupportRootDirectory 取',
    () {
      expect(
        directPlatformSupportCalls(sources),
        <String>['lib/src/storage/app_paths.dart'],
        reason:
            '直接调 getApplicationSupportDirectory() 会绕过测试根：测试 / 隔离运行模式下'
            '读写到开发者 / 用户真实的 Application Support。改用 '
            'AppPaths.platformSupportRootDirectory() 或 '
            'AppPaths.areaDirectory(<平台 support 下的区域>)。',
      );
    },
  );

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

/// 持久数据根下**运行时拼名字**的条目：没有固定名字，登记不了；要登记得先把它们收进
/// 一个登记过的目录，那是改磁盘布局（归发版前那一次迁移）。在那之前它们留在存储页的
/// 「数据库 · 只读」里。这不是基线：只许减，不许加（加 = 又多了一处登记不了的布局）。
///
/// - `local_audio_library_store.dart`：`<support>/local_audio_<时间戳>.db`（本地音频库，
///   文件名带导入时间戳）。
/// - `app_icon_preferences.dart`：`<平台 support>/window_icon_<预设>.png`（预设窗口图标
///   的导出副本，每个预设一个文件）。
const Map<String, Set<String>> _pendingLayoutMigration = <String, Set<String>>{
  '../packages/fushi_engine/lib/sync/local_audio_library_store.dart': <String>{
    'local_audio_',
  },
  'lib/src/utils/misc/app_icon_preferences.dart': <String>{'window_icon_'},
};
