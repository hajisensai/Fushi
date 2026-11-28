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
/// 五层：
///  1. documents 根的三种手拼写法：**零容忍**（迁完了，一处都不该再有）；
///  2. 已登记区域的目录名不许在登记表之外的路径构造里手写：从登记表**派生**出要查的
///     名字，新登记一个区域自动纳入；存量只减不增；
///  3. 「根的路径 + 分隔 + 任意段」的派生点（判据见 `storage_derivation_scan.dart` 的
///     [rootDerivationsIn]，与 fushi_server 的守卫是**同一条**）：段写成字面量、常量、
///     局部变量、函数调用都算。存量按原因分在文件末尾几张只减不增的清单里
///     （[_knownRootDerivations]），清单外一处都不许有；
///  4. 平台 Application Support 目录只经 `AppPaths.platformSupportRootDirectory` 取
///     （测试 / 隔离运行模式下它落在测试根里）；
///  5. 生产迁移入口确实把登记表派生的白名单接给了迁移引擎。
///
/// 第 3 层是词法守卫：根以名字不像根的形参传进来、或经别的文件转一手再拼的写法它认
/// 不出，那要靠取根函数的返回类型封堵（另一条流）；这类已知落点逐个登记在登记表里。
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
      expect(hits("p.joinAll(<String>[support.path, 'a', 'b'])"), <String>{
        'a',
      });
      expect(hits("p.join(Directory.systemTemp.path, 'fushi_fixed')"), <String>{
        'fushi_fixed',
      });
      // 带前缀的根名字（迁移代码里的新旧两个根）。
      expect(hits('p.join(req.oldSupportRoot.path, dbFileName)'), <String>{
        'dbFileName',
      });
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
      expect(hits(r"'${support.path}\\win_dir'"), <String>{'win_dir'});
      // 前缀比较不是派生点；紧跟相邻字面量才是。
      expect(hits(r"path.startsWith('${support.path}/')"), isEmpty);
      expect(hits(r"'${support.path}/' 'tail'"), <String>{'<拼接>'});
    });

    test('段写成什么都算：常量、局部变量、形参、函数调用、插值', () {
      expect(hits('p.join(support.path, _kExtensionDirName)'), <String>{
        '_kExtensionDirName',
      });
      expect(hits(r"File('${appDir.path}/$_kStateFileName')"), <String>{
        r'$_kStateFileName',
      });
      expect(
        hits(r"Directory('${appDir.path}/${AppPaths.metricKitDirectoryName}')"),
        <String>{r'${AppPaths.metricKitDirectoryName}'},
      );
      // 复审点名的写法：根绑到局部变量，段是另一个局部变量。
      expect(
        hits(
          'final Directory dir = await AppPaths.platformSupportRootDirectory();\n'
          'final String name = shortcutIcoFileName(sourceBytes);\n'
          r"final File dest = File('${dir.path}${Platform.pathSeparator}$name');",
        ),
        <String>{r'$name'},
      );
      expect(hits('path.join(_databaseDirectory.path, internalName)'), <String>{
        'internalName',
      });
      expect(hits('p.join(support.path, nameFor(id))'), <String>{
        'nameFor(id)',
      });
      expect(hits(r"p.join(support.path, 'local_$stamp.db')"), <String>{
        r"'local_$stamp.db'",
      });
      // 缓存根下也一样：名字固定与否都算（要么登记，要么用 fushi_scratch 区域）。
      expect(hits(r"p.join(tempDir.path, 'clip_$stamp.aac')"), <String>{
        r"'clip_$stamp.aac'",
      });
      expect(
        hits(
          'Future<File> f(String fileName) async {\n'
          r"  return File('${tmpDir.path}/$fileName');"
          '\n}',
        ),
        <String>{r'$fileName'},
      );
    });

    test('根赋给变量之后照样认：Directory、String、函数 / getter 的返回值', () {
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
      expect(
        hits(
          'final String base = (await AppPaths.supportRootDirectory()).path;\n'
          "final File f = File(p.join(base, 'state.json'));",
        ),
        <String>{'state.json'},
      );
      expect(
        hits(
          'final String dir = appModel.databaseDirectory.path;\n'
          r"final File f = File('$dir/x.json');",
        ),
        <String>{'x.json'},
      );
      expect(
        hits(
          'String _dataDir() => databaseDirectory.path;\n'
          r"Directory('${_dataDir()}${Platform.pathSeparator}screen_ocr');",
        ),
        <String>{'screen_ocr'},
      );
      expect(
        hits(
          'Future<Directory> _base() => AppPaths.supportRootDirectory();\n'
          "p.join((await _base()).path, 'x');",
        ),
        <String>{'x'},
      );
      expect(
        hits(
          'final Directory dir = override ?? await getTemporaryDirectory();\n'
          "p.join(dir.path, 'y');",
        ),
        <String>{'y'},
      );
      expect(
        hits(
          'final Directory d = Directory((await supportRootDirectory()).path);\n'
          "p.join(d.path, 'w');",
        ),
        <String>{'w'},
      );
    });

    test('有证据不是根的变量：绑定自 createTemp / 区域接口 / 就地拼出来的子目录', () {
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
      // 子系统自己的取目录函数（函数体走区域接口）不是取根调用。
      expect(
        hits(
          'static Future<Directory> defaultTempRoot() =>\n'
          '    AppPaths.areaDirectory(AppStorageArea.syncObfuscationTemp);\n'
          'final Directory slots = await defaultTempRoot();\n'
          "p.join(slots.path, 'registry.lock');",
        ),
        isEmpty,
      );
      expect(hits("p.join(onlineMangaPageCacheRoot().path, 'x')"), isEmpty);
      // 就地从根拼出来的子目录：拼它的那一处是派生点，它下面再拼的不是。
      expect(
        hits(
          "final Directory cacheDir = Directory(p.join(support.path, 'x'));\n"
          "final File f = File(p.join(cacheDir.path, 'index.json'));",
        ),
        <String>{'x'},
      );
    });

    test('map 的键、区域接口、命名实参都不是派生点', () {
      expect(hits("'documents': docs.path, 'support': support.path,"), isEmpty);
      expect(hits('AREA.pathUnder(support.path)'), isEmpty);
      expect(hits('copy(from: support.path, fileName: name)'), isEmpty);
      expect(hits("separator.join(<String>[support.path, 'x'])"), isEmpty);
    });
  });

  test('没有不经登记表从数据根手拼的目录 / 状态文件', () {
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(
      actual: rootDerivations(sources),
      baseline: _knownRootDerivations(),
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '从根的路径后面又手拼了一段。数据根下的目录或状态文件必须先登记成区域'
          '（app_storage_areas.dart 的 AppStorageArea / fushi_engine 的 '
          'EngineStorageArea、HostSubsystemArea，写明类目、性质与可删性），再用 '
          'AppPaths.areaDirectory / area.pathUnder(根路径) 取路径；一次性临时文件放 '
          'AppPaths.scratchDirectory()（fushi_scratch 区域）。手拼的条目不在登记表里：'
          '存储页会把它归进「数据库 · 只读」，迁移 / 清理也不认识它。区域内部的目录别起'
          '根的名字（见判据说明）。下面几张清单都只许减，不是可以往里加的基线：\n'
          '${describeRootDerivations(sources, diff.added)}',
    );
    expect(diff.stale, isEmpty, reason: '已经迁走，从清单里删掉：${diff.stale}');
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

/// 第 3 层的全部已知派生点：下面几张清单的并集。每张都**只许减**——清单外多出一处
/// 就红（去登记，或用 fushi_scratch 区域），清单里的迁走了也红（把那一条删掉）。
Map<String, Set<String>> _knownRootDerivations() {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final Map<String, Set<String>> list in <Map<String, Set<String>>>[
    _rootLayout,
    _pendingLayoutMigration,
    _hostBaseDirectoryNames,
    _existingEntries,
    _registryOutOfReach,
    _areaInternals,
    _systemTempFixedNames,
    _temporaryWorkFiles,
  ]) {
    for (final MapEntry<String, Set<String>> e in list.entries) {
      (out[e.key] ??= <String>{}).addAll(e.value);
    }
  }
  return out;
}

/// 根自己的布局，不是根下面的区域：`AppPaths` 从平台目录 / 数据根解析出 documents 根与
/// support 根（容器目录 `Fushi` / 旧名 `Hibiki`、数据根下的 `documents` / `support` 两半、
/// 老安装扁平布局的存量搬迁）。这些段决定「根在哪」，登记表登记的是根下面有什么。
const Map<String, Set<String>> _rootLayout = <String, Set<String>>{
  'lib/src/storage/app_paths.dart': <String>{
    r'container',
    r'...defaultDocumentsChildSegments',
    r'dataRootDocumentsChild',
    r'containerName',
    r'name',
    r'documentsContainerHibiki',
    r'documentsContainerFushi',
    r'dataRootSupportChild',
  },
};

/// 持久数据根下**运行时拼名字**的条目：没有固定名字，登记不了；要登记得先把它们收进
/// 一个登记过的目录，那是改磁盘布局（并入发版前那一次迁移）。在那之前它们留在存储页的
/// 「数据库 · 只读」里。
///
/// - `local_audio_library_store.dart` / `local_audio_manager.dart`：
///   `<support>/local_audio_<时间戳>.db`（本地音频库，文件名带导入时间戳；两处是引擎与
///   app 各一个派生点，外加按库里存的文件名找回它的那一处）。
/// - `app_icon_preferences.dart`：`<平台 support>/window_icon_<预设>.png`（预设窗口图标的
///   导出副本，每个预设一个文件）。
/// - `shortcut_icon_sync.dart`：`<平台 support>/shortcut_icon_<内容哈希>.ico`（快捷方式
///   图标，按源图内容哈希命名，旧哈希的文件写新文件前清掉）。
/// - `audio_recorder_enhancement.dart`：`<平台 support>/<字段 key>/audioRecorder[Temp]`
///   （制卡录音的工作目录，第一段是字段的 key）。
/// - `database_check_action.dart`：`<support>/<主库名>.check-bak-<毫秒戳>.db`（数据库检查
///   修复前的备份快照，存储页的「数据库备份快照」所有者按名字形状认领）。
const Map<String, Set<String>> _pendingLayoutMigration = <String, Set<String>>{
  '../packages/fushi_engine/lib/sync/local_audio_library_store.dart': <String>{
    r"'local_audio_$stamp.db'",
    r'_basenameAnySep(storedPath)',
  },
  'lib/src/creator/enhancements/audio_recorder_enhancement.dart': <String>{
    r'${field.uniqueKey}',
  },
  'lib/src/models/local_audio_manager.dart': <String>{r'internalName'},
  'lib/src/settings/database_check_action.dart': <String>{
    r'databaseCheckBackupFileName(DateTime.now().millisecondsSinceEpoch)',
  },
  'lib/src/utils/misc/app_icon_preferences.dart': <String>{
    r'window_icon_$presetKey.png',
  },
  'lib/src/utils/misc/shortcut_icon_sync.dart': <String>{r'$name'},
};

/// 互联 host 基目录下按**登记过的常量名**拼的子目录：基目录由宿主给（app 是 support
/// 根，服务端是 `<data_dir>/interconnect`），名字常量与两个宿主的落点表
/// （`kAppHostAreas` / `kServerHostAreas`）是同一个，所以路径与登记逐字节一致。
/// `sync-data`、`video_fingerprints.json` 在 `fushi_sync_server.dart` 里是同样的写法
/// （那里的形参名字不像根，词法上看不到）。
const Map<String, Set<String>> _hostBaseDirectoryNames = <String, Set<String>>{
  '../packages/fushi_engine/lib/sync/tls/fushi_tls_identity.dart': <String>{
    r'kInterconnectTlsDirName',
  },
};

/// 不是派生新落点：把库里一条过期的绝对路径按它相对 documents 的那一截重新接到当前
/// documents 根上（BUG-1115 的沙盒重定位），段是存量路径本身。
const Map<String, Set<String>> _existingEntries = <String, Set<String>>{
  'lib/src/media/video/video_resource_check.dart': <String>{r'relative'},
};

/// 登记表够不着的包：fushi_audio 在 fushi_engine 之下，引用不到区域；它的 persist 目录
/// 派生是有声书所有者的单一实现，存储页直接调它，名字与 `EngineStorageArea.audiobooks`
/// 一致（第 2 层的 [_registeredNameBaseline] 记的是同一处）。
const Map<String, Set<String>> _registryOutOfReach = <String, Set<String>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart': <String>{
    r'audiobooks',
  },
};

/// 名字像根、实际是区域内部的目录：`ErrorLogService.appDirectory` 是诊断目录
/// （[AppStorageArea.diagnosticsLogs]），崩溃取证的状态文件与 MetricKit 目录都在它里面。
const Map<String, Set<String>> _areaInternals = <String, Set<String>>{
  'lib/src/diagnostics/previous_exit_log.dart': <String>{
    r'session_marker.json',
    r'$_kExitReportStateFileName',
    r'${AppPaths.metricKitDirectoryName}',
  },
};

/// `Directory.systemTemp` 下名字固定的目录 / 文件。它们与已登记的临时根区域同型，但取的
/// 是系统临时目录而不是登记的临时根（`AppPaths.tempRootDirectory`：macOS 上两者不是
/// 同一个目录，测试 / 隔离运行模式下后者落测试根），所以现在登记不上；要登记得先把取根
/// 改经 `AppPaths` / `enginePaths`（多数是同步调用点，要连带改成异步）。存储页不受影响：
/// 它们不在任何受管根里。
const Map<String, Set<String>> _systemTempFixedNames = <String, Set<String>>{
  '../packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart':
      <String>{r'fushi_music_streams'},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String>{r'fushi_vsub_cache'},
  '../packages/fushi_engine/lib/sync/online_manga_host_reader.dart': <String>{
    r'fushi_interconnect_manga',
  },
  '../packages/fushi_engine/lib/utils/misc/atomic_text_file.dart': <String>{
    r'kAtomicWriteReplaceLockFileName',
  },
  'lib/src/lookup/global_lookup_log.dart': <String>{r'hibiki_glookup.log'},
  'lib/src/media/audiobook/audiobook_subtitle_export_flow.dart': <String>{
    r'kAudiobookSubtitleShareStagingDirName',
  },
  'lib/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart': <String>{
    r'kTtsAudiobookShareStagingDirName',
  },
  'lib/src/media/links/theme_song/theme_song_detector.dart': <String>{
    r'fushi_theme_song',
  },
  'lib/src/media/manga/audio/manga_audio_package_page.dart': <String>{
    r'fushi_manga_audio_share',
  },
  'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': <String>{
    r'fushi_mokuro_moe',
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart': <String>{
    r'fushi_music_analysis',
  },
  'lib/src/media/music/metadata/music_scrape_service.dart': <String>{
    r'fushi_music_acoustid',
  },
  'lib/src/media/nsfw/nsfw_card_image.dart': <String>{
    r'fushi_nsfw_card_images',
  },
  'lib/src/media/source_library/source_scan_temp.dart': <String>{
    r'kSourceScanTempRootName',
  },
  'lib/src/media/video/subtitle/remote_video_subtitle_service.dart': <String>{
    r'fushi_remote_subtitle_jobs',
  },
  'lib/src/media/video/video_graphic_subtitle_regions.dart': <String>{
    r'fushi_graphic_sub_regions',
  },
  'lib/src/media/video/video_player_controller.dart': <String>{
    r'fushi_lua_subtitle_mirror',
  },
  'lib/src/mining/galgame_audio_source.dart': <String>{r'fushi_gal_voice'},
  'lib/src/ocr/local_screen_ocr.dart': <String>{r'fushi_screen_ocr'},
  'lib/src/ops/ctl_game_routes.dart': <String>{r'fushi_cli'},
  'lib/src/pages/implementations/music/music_mv_page.dart': <String>{
    r'fushi_karaoke',
  },
  'lib/src/pages/implementations/music/music_playlist_actions.dart': <String>{
    r'fushi_playlist_export',
  },
  'lib/src/updates/local_update_notifier.dart': <String>{
    r'fushi_notification_attachments',
  },
  'lib/src/utils/misc/word_audio_cache.dart': <String>{r'fushi_word_audio'},
};

/// 临时根 / 缓存根 / 系统临时目录下**一次性**的工作文件与目录（名字运行时拼：时间戳、
/// 序号、哈希、对端给的文件名），以及名字带 temp / tmp / cache 的形参——调用方传进来的
/// 是按任务建的工作目录或某个子系统自己的缓存目录，函数在里面放自己的条目。缓存根整根
/// 都是缓存（`StorageRootId.wholeRootIsCache`），这些条目不登记也按纯缓存算；新代码的
/// 一次性文件放 `AppPaths.scratchDirectory()`（fushi_scratch 区域），缓存目录从区域取并
/// 起它自己的名字。
const Map<String, Set<String>> _temporaryWorkFiles = <String, Set<String>>{
  '../packages/fushi_engine/lib/epub/epub_image_index_cache.dart': <String>{
    r"'$key.json'",
  },
  '../packages/fushi_engine/lib/media/audiobook/audiobookshelf/audiobookshelf_subtitle_book.dart':
      <String>{r"'abs_${itemId}_$safeName'"},
  '../packages/fushi_engine/lib/media/audiobook/standalone_subtitle_book.dart':
      <String>{
        r"'cues_to_epub_$uid.epub'",
        r"'cues_to_epub_${uid}_rebuild.epub'",
      },
  '../packages/fushi_engine/lib/media/metadata/image_download.dart': <String>{
    r"'fushi_scrape_${url.hashCode.toRadixString(16)}.img'",
  },
  '../packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart':
      <String>{r"'$key.$ext'"},
  '../packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_proofreader.dart':
      <String>{r"'${range.$1.toString().padLeft(5, '0')}.json'"},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String>{
        r"'sub_$index${_ext(format)}'",
        r"'sub_$streamIndex${subtitleExtensionForFormat(format)}'",
        r"'sub_${track.streamIndex}${subtitleExtensionForFormat(format)}'",
        r"'sub_${track.streamIndex}${_ext(fmt)}'",
      },
  '../packages/fushi_engine/lib/srs/srs_media_sync.dart': <String>{
    r"'fushi_srs_media_${tag}_${DateTime.now().microsecondsSinceEpoch}_' '${rand.nextInt(1 << 30)}'",
  },
  '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart': <String>{
    r"'fushi_srs2_${DateTime.now().microsecondsSinceEpoch}_${_rand.nextInt(1 << 30)}'",
  },
  'lib/src/anki/ankimobile_repository.dart': <String>{r'<拼接>'},
  'lib/src/media/audiobook/book_import_dialog.dart': <String>{
    r"'audio_cover_${DateTime.now().millisecondsSinceEpoch}.jpg'",
  },
  'lib/src/media/manga/mihon/online_manga_reader_session.dart': <String>{
    r'_digest(bookKey)',
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart': <String>{
    r"'mana_${_tempTag}_$token.s16le'",
  },
  'lib/src/media/source_library/source_scan_temp.dart': <String>{
    r'name',
    r"'$name$_lockSuffix'",
  },
  'lib/src/media/video/remote_video_subtitle_refetch.dart': <String>{
    r'option.localFileName(video.id)',
  },
  'lib/src/media/video/video_graphic_subtitle_regions.dart': <String>{
    r"'fushi_graphic_sub_track_${pid}_' '${DateTime.now().microsecondsSinceEpoch}_${_seq++}'",
    r"'$key.json'",
  },
  'lib/src/media/video/video_thumbnail_preview_controller.dart': <String>{
    r'fushi_thumb_${identityHashCode(this)}_${_ffmpegSeq++}.jpg',
  },
  'lib/src/mining/gal_hook_session_controller.dart': <String>{r'<拼接>'},
  'lib/src/mining/galgame_audio_encode.dart': <String>{
    r'gal_pcm_${pcm.length}',
    r'gal_voice_${resourcePath.hashCode}',
  },
  'lib/src/mining/immersion_capture_channel.dart': <String>{
    r'nf_clip_${clipBytes.length}',
  },
  'lib/src/mining/immersion_mining_engine.dart': <String>{
    r'immersion_clip',
    r'immersion_frame.${attempt.fileExtension}',
    r'immersion_audio_host.aac',
    r'immersion_audio_src',
    r'immersion_audio.${immersionMiningAudioExtension()}',
    r'immersion_audio_gain.${immersionMiningAudioExtension()}',
  },
  'lib/src/pages/implementations/anki_settings_page.dart': <String>{
    r'anki_backup_import_',
  },
  'lib/src/pages/implementations/media_sources_view.dart': <String>{
    r'fileName',
  },
  'lib/src/pages/implementations/reader_fushi/audiobook.part.dart': <String>{
    r"'audiobook_clip_$stamp'",
  },
  'lib/src/pages/implementations/video_fushi/advanced_mining.part.dart':
      <String>{
        r"'advanced_mining_${DateTime.now().microsecondsSinceEpoch}.mkv'",
        r"'advanced_mining_frame_${DateTime.now().microsecondsSinceEpoch}.jpg'",
      },
  'lib/src/pages/implementations/video_fushi/clip_export.part.dart': <String>{
    r'name',
    r'uniqueName',
  },
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': <String>{
    r"_remoteSubtitleTempFileName( info.id, track.fileName ?? 'embedded_${track.streamIndex}.srt', )",
    r"_remoteSubtitleTempFileName( '${info.id}_sec${track.streamIndex}', track.fileName ?? 'embedded_${track.streamIndex}.srt', )",
    r"_remoteSubtitleTempFileName( '${info.id}_sec$streamIndex', 'embedded_$streamIndex.srt', )",
    r"'fushi_remote_graphic_${safeId}_e${episodeIndex}_s${track.streamIndex}' '_${DateTime.now().microsecondsSinceEpoch}'",
  },
  'lib/src/pages/implementations/video_fushi_page.dart': <String>{
    r"_remoteSubtitleTempFileName( '${info.id}_emb$streamIndex', track?.fileName ?? 'embedded_$streamIndex.srt', )",
    r"_remoteSubtitleTempFileName('${info.id}_ep$index', fileName)",
    r"_remoteSubtitleTempFileName( '${info.id}_ep${index}_sc', sidecar.fileName, )",
  },
  'lib/src/second_screen/second_screen_pipe.dart': <String>{r'$client'},
  'lib/src/sync/font_sync.dart': <String>{
    r"'font-sync-${DateTime.now().microsecondsSinceEpoch}'",
  },
  'lib/src/sync/ftp_sync_backend.dart': <String>{r'$name'},
  'lib/src/sync/fushi_remote_lookup_client.dart': <String>{
    r"'$digest.$extension'",
  },
  'lib/src/sync/obfuscating_sync_backend.dart': <String>{r'_registryLockName'},
  'lib/src/sync/sync_compare_dialog.dart': <String>{
    r"'fushi-compare-audio-' '${DateTime.now().microsecondsSinceEpoch}.fushiaudio'",
    r"'fushi-compare-${DateTime.now().microsecondsSinceEpoch}.epub'",
  },
  'lib/src/sync/sync_orchestrator.dart': <String>{
    r"'fushi_sync_$_tmpCounter$suffix'",
    r"'fushi_sync_pull_$id$suffix'",
    r"'fushi_remote_${DateTime.now().microsecondsSinceEpoch}.epub'",
    r"'fushi_remote_audio_${DateTime.now().microsecondsSinceEpoch}.fushiaudio'",
  },
  'lib/src/sync/sync_settings_schema/backup.part.dart': <String>{r'filename'},
  'lib/src/utils/misc/fushi_share.dart': <String>{r'name'},
  'lib/src/utils/misc/local_audio_db.dart': <String>{
    r'local_audio_$key$ext',
    r'local_audio_$legacyKey$ext',
  },
  'lib/src/utils/misc/log_exporter.dart': <String>{r'$fileName'},
  'lib/src/utils/misc/word_audio_cache.dart': <String>{r'$name'},
  'lib/src/web_browser/tab_view/web_browser_downloader.dart': <String>{
    r'fileName',
    r"'$base ($i)$ext'",
  },
};
