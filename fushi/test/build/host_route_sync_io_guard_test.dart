// tests-for-changes: packages/fushi_engine/lib/sync/fushi_sync_server/**
// tests-for-changes: packages/fushi_engine/lib/sync/local_library_host_service/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';

/// 互联 host 路由处理代码禁止同步文件 IO（BUG-5606）。
///
/// app 当 host 时 `FushiSyncServer` 与 `LocalLibraryHostService` 跑在 UI isolate 上：
/// 路由里一个 `existsSync` / `readAsStringSync` / `statSync` 在冷目录、网络盘
/// （BUG-3756）或大书库上就是一次界面冻结，iPhone 连过来同步时电脑界面一卡一卡。
///
/// 扫描范围是 host 路由可达的处理代码本身：`fushi_sync_server.dart` + 它的 part、
/// `local_library_host_service.dart` + 它的 part。查两类：
///
/// 1. 名字以 `Sync` 结尾的调用（`dart:io` 同步方法与仓里同步形态 helper 的命名）；
/// 2. 已知「内部做同步文件 IO」的判据 / 打包函数被直接调用（它们本身是同步的，
///    给后台 isolate 与非 host 调用方用）。
///
/// 确实只能同步做的探测放进 `host_background_io.dart`（每个入口都经 `Isolate.run`），
/// 或用对应的异步形态（`resolveEpubCoverFilePathAsync`、
/// `hasExportablePdfContentAsync`、`MangaStorage.resolvePageFilePathAsync`）。

/// 名字碰巧以 Sync 结尾、但与文件 IO 无关的函数。
const Set<String> _syncNamedAllowed = <String>{
  // 合集同步收敛（同步 = sync 轮次，不是同步 IO）。
  'convergeCollectionsAfterSync',
};

/// 内部做同步文件 IO 的顶层判据 / 打包 / 清理函数（直接裸调即违规）。
const Set<String> _syncHelperFunctions = <String>{
  'resolveEpubCoverFilePath',
  'resolveExtractedEpubRoot',
  'hasExportableMangaContent',
  'readExportableMangaPayload',
  'hasExportablePdfContent',
  'hasExportablePdfFile',
  'hasAnyChapterDirSync',
  'pruneOnlineMangaPageCache',
};

/// 按语法树找出 [source] 里的同步文件 IO 调用（返回 `行号: 调用源码`）。
List<String> _findSyncIoCalls(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> hits = <String>[];
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    final String name = call.methodName.name;
    final bool isSyncNamed =
        name.endsWith('Sync') && !_syncNamedAllowed.contains(name);
    final bool isBareSyncHelper =
        isBareCall(call) && _syncHelperFunctions.contains(name);
    final bool isMangaResolvePage =
        name == 'resolvePageFilePath' &&
        receiverOf(call) is SimpleIdentifier &&
        (receiverOf(call)! as SimpleIdentifier).name == 'MangaStorage';
    if (isSyncNamed || isBareSyncHelper || isMangaResolvePage) {
      final int line = unit.lineInfo.getLocation(call.offset).lineNumber;
      hits.add('$line: ${call.toSource()}');
    }
  }
  return hits;
}

void main() {
  const String engineSync = '../packages/fushi_engine/lib/sync';

  List<File> scopedFiles() => <File>[
    File('$engineSync/fushi_sync_server.dart'),
    ...Directory('$engineSync/fushi_sync_server').listSync().whereType<File>(),
    File('$engineSync/local_library_host_service.dart'),
    ...Directory(
      '$engineSync/local_library_host_service',
    ).listSync().whereType<File>(),
  ].where((File f) => f.path.endsWith('.dart')).toList();

  test('host 路由处理代码零同步文件 IO', () {
    final List<File> files = scopedFiles();
    expectScanScale(
      files.length,
      what: 'host 路由处理文件（fushi_sync_server* + local_library_host_service*）',
      atLeast: 20,
      measured: 24,
    );
    final List<String> offenders = <String>[];
    for (final File f in files) {
      for (final String hit in _findSyncIoCalls(f.readAsStringSync())) {
        offenders.add('${f.path}:$hit');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'host 路由在 app 里跑在 UI isolate 上，同步文件 IO 会冻结界面。改用异步 '
          'API，或把整批探测放进 host_background_io.dart 的 runIsolateWithRoots 入口。',
    );
  });

  test('守卫的 AST 扫描确实认得出违规写法（防判据写坏后恒绿）', () {
    expect(
      _findSyncIoCalls('void f() { if (File(p).existsSync()) {} }'),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls('void f() { final s = f.statSync(); }'),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls('Future<void> f() async { await f.exists(); }'),
      isEmpty,
    );
    expect(
      _findSyncIoCalls('void f() { hasLocalMediaFileSync(path); }'),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls('void f() { resolveEpubCoverFilePath(extractDir: d); }'),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls('void f() { hasExportablePdfContent(row); }'),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls('void f() { hasExportablePdfContentAsync(row); }'),
      isEmpty,
    );
    expect(
      _findSyncIoCalls(
        'void f() { resolveEpubCoverFilePathAsync(extractDir: d); }',
      ),
      isEmpty,
    );
    expect(
      _findSyncIoCalls(
        'void f() { MangaStorage.resolvePageFilePath(root, rel); }',
      ),
      isNotEmpty,
    );
    expect(
      _findSyncIoCalls(
        'void f() { MangaStorage.resolvePageFilePathAsync(root, rel); }',
      ),
      isEmpty,
    );
    expect(
      _findSyncIoCalls(
        'void f() { convergeCollectionsAfterSync(); /* File(p).existsSync(); */ }',
      ),
      isEmpty,
    );
  });
}
