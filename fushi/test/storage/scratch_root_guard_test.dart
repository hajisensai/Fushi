import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/scratch_root_sweep.dart';

import '../helpers/source_guard.dart';

/// D5 守卫：Fushi 的临时文件只落在专属临时根（fushi_core `scratchRootDirectory()`）下。
///
/// 被守住的那类问题：某处直接用 `Directory.systemTemp`——桌面上那是全系统共享的目录，
/// 里面的东西分不清是谁的，存储页统计不到、清缓存清不掉，固定名目录还可能和别的程序
/// （或别的用户）撞。analyzer 规则 `fushi_platform_dirs_via_app_paths` 在写代码时就报；
/// 这里是同一条约束的仓库级兜底（覆盖规则作用域之外的包），外加几件规则管不到的事：
/// 操作系统临时目录本身的调用点逐个登记、专属临时根下的固定名全部来自登记表、
/// 专属临时根本身（跨进程共享的那一层）的调用点逐个登记——在途文件一律进本进程的
/// 会话目录，进程一死就能整个回收，不会和另一个 Fushi 进程互相看见 / 互相清掉。
void main() {
  const String entry = '../packages/fushi_core/lib/src/utils/scratch_root.dart';

  /// 全部产品代码（app 与各个包的 lib）。
  List<File> productSources() => <File>[
    for (final String root in <String>['lib', '../packages'])
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true))
        if (e is File &&
            e.path.endsWith('.dart') &&
            !e.path.endsWith('.g.dart') &&
            (root == 'lib' || e.path.replaceAll(r'\', '/').contains('/lib/')) &&
            // analyzer 插件自己：规则实现与账本里写着这个名字。
            !e.path.replaceAll(r'\', '/').contains('/fushi_lints/'))
          e,
  ];

  String normalized(File f) => f.path.replaceAll(r'\', '/');

  test('产品代码不直接用 Directory.systemTemp（唯一入口是 scratch_root.dart）', () {
    final List<String> hits = <String>[
      for (final File f in productSources())
        if (normalized(f) != entry &&
            maskComments(f.readAsStringSync()).contains('Directory.systemTemp'))
          normalized(f),
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '一次性工作目录用 createScratchTemp(prefix)；名字固定的临时目录先登记成 '
          'StorageRootId.scratch 下的区域，再用 appScratchDirectory(区域) / '
          'appScratchPath(区域)。',
    );
  });

  test('操作系统临时目录本身（systemTempRootDirectory）的调用点逐个登记', () {
    final Set<String> callers = <String>{
      for (final File f in productSources())
        if (normalized(f) != entry &&
            maskComments(
              f.readAsStringSync(),
            ).contains('systemTempRootDirectory('))
          normalized(f),
    };
    expect(
      callers,
      <String>{
        // iOS 文件选择器把选中的文件拷进 `<沙盒>/tmp`：要认得那个目录才能清。
        'lib/src/engine_bindings.dart',
        // 全局查词宿主（原生）按 GetTempPath 写的日志。
        'lib/src/lookup/global_lookup_log.dart',
        // 语音 hook DLL（原生）按 GetTempPath 落的 wav。
        'lib/src/mining/galgame_audio_source.dart',
        // 清扫旧版本直接建在共享临时目录里的残留。
        'lib/src/sync/obfuscating_sync_backend.dart',
        'lib/src/storage/app_paths.dart',
        // 原子替换的跨进程锁：新旧版本、两个宿主必须锁同一个文件才互斥，落点是
        // 跨版本契约，不能搬。
        '../packages/fushi_engine/lib/utils/misc/atomic_text_file.dart',
      },
      reason:
          '落点由 Fushi 自己决定的临时文件不许用它（桌面上它是全系统共享的）。'
          '只有落点由原生侧 / 旧版本约定的才登记进来，并写明是谁约定的。',
    );
  });

  test('专属临时根与临时根共用一个名字空间：登记表里顶层名不重', () {
    final List<String> names = <String>[
      for (final StorageRootId root in <StorageRootId>[
        StorageRootId.temp,
        StorageRootId.scratch,
      ])
        for (final StorageArea a in kAppStorageAreas.under(root))
          ...a.topLevelNames,
    ];
    expect(names.toSet().length, names.length, reason: '$names');
  });

  test('专属临时根下的区域全是纯缓存（整根可以随时清掉）', () {
    final List<StorageArea> scratch = kAppStorageAreas
        .under(StorageRootId.scratch)
        .toList();
    expect(scratch, isNotEmpty);
    for (final StorageArea a in scratch) {
      expect(a.category, StorageCategoryId.cache, reason: a.id);
      expect(
        a.entryDeletability,
        StorageEntryDeletability.cacheBulk,
        reason: a.id,
      );
    }
  });

  test('专属临时根本身（跨进程共享层）的调用点逐个登记', () {
    // 调用与 tear-off（`scratchRoot: scratchRootDirectory`）都算；import 的 `show`
    // 子句不算。
    final RegExp showClause = RegExp(r'\bshow\s[^;]*;');
    final Set<String> callers = <String>{
      for (final File f in productSources())
        if (normalized(f) != entry &&
            RegExp(r'\bscratchRootDirectory\b').hasMatch(
              maskComments(f.readAsStringSync()).replaceAll(showClause, ''),
            ))
          normalized(f),
    };
    expect(
      callers,
      <String>{
        // 根的解析：登记区域（固定名、跨进程共享的缓存）从这里取根。
        'lib/src/storage/app_paths.dart',
        '../packages/fushi_engine/lib/foundation/engine_paths.dart',
        '../packages/fushi_server/lib/src/server_paths.dart',
        // 存储页统计整个根（按会话拆开）、启动清扫回收已死会话。
        'lib/src/storage/storage_usage_service.dart',
        'lib/src/storage/scratch_root_sweep.dart',
        // 交给 Anki 的媒体暂存：固定名（Android FileProvider 根按它声明），判断
        // 「文件已经在 FileProvider 覆盖得到的根里」也要认整个根。
        '../packages/fushi_anki/lib/src/anki_models.dart',
        '../packages/fushi_anki/lib/src/ankidroid/anki_repository.dart',
      },
      reason:
          '在途文件用 createScratchTemp(prefix) / scratchSessionDirectory()'
          '（app 里 AppPaths.sessionTempDirectory()）：落在本进程的会话目录。'
          '名字固定、要跨进程 / 跨次启动复用的缓存登记成 StorageRootId.scratch '
          '下的区域，用 appScratchDirectory(区域)。',
    );
  });

  test('能碰到专属临时根的包，进程入口都在「入口必经认领」规则的作用域里', () {
    // 每个进程 / 根 isolate 入口必经会话认领由 analyzer 规则
    // fushi_process_entry_claims_scratch_session 按机制（vm:entry-point 顶层函数、
    // bin/ 的 main）枚举；它只看得见挂了插件、且在账本作用域里的包。这里从各包的
    // pubspec 派生「依赖闭包里有 fushi_core」的包（只有它们碰得到专属临时根），凡是
    // 带入口（bin/ 或 lib 里的 vm:entry-point）的都必须在作用域里——新加的命令行工具 /
    // 后台引擎包不会静默漏掉。
    final Directory packages = Directory('../packages');
    final Map<String, Set<String>> deps = <String, Set<String>>{};
    for (final Directory pkg in packages.listSync().whereType<Directory>()) {
      final File pubspec = File('${pkg.path}/pubspec.yaml');
      if (!pubspec.existsSync()) continue;
      deps[pkg.uri.pathSegments.where((String s) => s.isNotEmpty).last] =
          workspaceDependencies(pubspec.readAsLinesSync());
    }
    bool reachesCore(String name, [Set<String>? seen]) {
      if (name == 'fushi_core') return true;
      final Set<String> visited = seen ?? <String>{};
      if (!visited.add(name)) return false;
      return (deps[name] ?? const <String>{}).any(
        (String d) => reachesCore(d, visited),
      );
    }

    final String ledger = File(
      '../packages/fushi_lints/lib/src/ledger/'
      'process_entry_claims_scratch_session.dart',
    ).readAsStringSync();
    final List<String> missing = <String>[];
    final Set<String> checked = <String>{};
    for (final String name in deps.keys) {
      if (name == 'fushi_lints' || !reachesCore(name)) continue;
      final Directory bin = Directory('../packages/$name/bin');
      final Directory lib = Directory('../packages/$name/lib');
      final bool hasBin = bin.existsSync();
      final bool hasEntryPoint =
          lib.existsSync() &&
          lib
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))
              .any(
                (File f) => maskComments(
                  f.readAsStringSync(),
                ).contains("@pragma('vm:entry-point')"),
              );
      if (hasBin) {
        checked.add('$name/bin');
        if (!ledger.contains("'packages/$name/bin/'")) {
          missing.add('packages/$name/bin/');
        }
      }
      if (hasEntryPoint) {
        checked.add('$name/lib');
        if (!ledger.contains("'packages/$name/lib/'")) {
          missing.add('packages/$name/lib/');
        }
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          '这些目录里有进程 / 根 isolate 入口、又碰得到专属临时根，但不在规则作用域里：'
          '给包挂上 fushi_lints 插件，并把目录加进 '
          'packages/fushi_lints/lib/src/ledger/process_entry_claims_scratch_session.dart '
          '的 scope。',
    );
    // 防空转：服务端的命令行入口一定被扫到。
    expect(checked, contains('fushi_server/bin'));
  });

  test('旧残留清扫只认登记表里的名字与退役名', () {
    final Set<String> names = legacySharedTempEntryNames();
    expect(names, contains('fushi_word_audio'));
    expect(names, containsAll(kRetiredSharedTempNames));
    expect(
      names,
      containsAll(<String>[
        for (final StorageArea a in kAppStorageAreas.under(
          StorageRootId.scratch,
        ))
          ...a.topLevelNames,
      ]),
    );
  });
}

/// pubspec 顶层 `dependencies:` 段里的包名（只取名字；版本 / path / workspace 解析都
/// 不看）。
Set<String> workspaceDependencies(List<String> lines) {
  final Set<String> out = <String>{};
  bool inDeps = false;
  for (final String line in lines) {
    if (line.isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith(' ')) {
      inDeps = line.trimRight() == 'dependencies:';
      continue;
    }
    final RegExpMatch? m = RegExp(r'^  ([a-z0-9_]+):').firstMatch(line);
    if (inDeps && m != null) out.add(m.group(1)!);
  }
  return out;
}
