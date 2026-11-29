import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/legacy_shared_temp_sweep.dart';

import '../helpers/source_guard.dart';

/// D5 守卫：Fushi 的临时文件只落在专属临时根（fushi_core `scratchRootDirectory()`）下。
///
/// 被守住的那类问题：某处直接用 `Directory.systemTemp`——桌面上那是全系统共享的目录，
/// 里面的东西分不清是谁的，存储页统计不到、清缓存清不掉，固定名目录还可能和别的程序
/// （或别的用户）撞。analyzer 规则 `fushi_platform_dirs_via_app_paths` 在写代码时就报；
/// 这里是同一条约束的仓库级兜底（覆盖规则作用域之外的包），外加两件规则管不到的事：
/// 操作系统临时目录本身的调用点逐个登记、专属临时根下的固定名全部来自登记表。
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

  test('旧残留清扫只认登记表里的名字', () {
    final Set<String> names = registeredTempEntryNames();
    expect(names, contains('fushi_word_audio'));
    expect(names, contains(AppStorageArea.sourceScanTemp.relativePath));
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
