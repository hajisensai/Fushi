import 'dart:io';

import 'package:test/test.dart';

/// 架构重构 H5（审计 video-library-projection）的类守卫：视频库行只有一个读缓存。
///
/// 从前视频库页自己订阅两条表级流（uid 集合流、整表拼签名的进度流）并整表重读，
/// 首页 / 速览 / 伴屏 / 小组件 / 互联 host 各自 `select(video_books)`，封面路径自愈
/// 还藏在书架读路径里写库。现在：
/// - 书库行由 `VideoLibraryProjection`（按 uid 增量 patch 的读缓存）独家订阅表级
///   变化，其它地方不再对 `video_books` 挂表级监听；
/// - 被删掉的整表信号流 / 自愈式读路径不许回来；
/// - 「再加一个整表读视频行的消费方」只减不增（新的展示类读取走读缓存）；
/// - 库页订阅读缓存、dispose 时取消（BUG-793：任意入库路径落库后自动出现）。
///
/// 读缓存本身的行为（增量、空写不发、日志失效整表重读）由
/// `packages/fushi_engine/test/media/video/library/video_library_projection_test.dart` 守。
void main() {
  // Tests run with CWD = `fushi/`.
  const List<String> roots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
    '../packages/fushi_core/lib',
  ];
  const String projectionFile =
      '../packages/fushi_engine/lib/media/video/library/video_library_projection.dart';

  Iterable<File> dartSources() sync* {
    for (final String root in roots) {
      for (final FileSystemEntity entity in Directory(
        root,
      ).listSync(recursive: true)) {
        if (entity is File &&
            entity.path.endsWith('.dart') &&
            !entity.path.endsWith('.g.dart')) {
          yield entity;
        }
      }
    }
  }

  String normalized(String path) => path.replaceAll(r'\', '/');

  /// 去掉注释行后的源码（注释里讲历史沿革可以提旧名字）。
  String code(File file) => file
      .readAsLinesSync()
      .where((String line) => !line.trimLeft().startsWith('//'))
      .join('\n');

  test('只有书库行读缓存对 video_books 挂表级监听', () {
    final RegExp tableWatch = RegExp(
      r'TableUpdateQuery\.onTable\(\s*(?:\w+\.)?videoBooks\b',
    );
    final List<String> offenders = <String>[
      for (final File file in dartSources())
        if (normalized(file.path) != projectionFile &&
            tableWatch.hasMatch(code(file)))
          normalized(file.path),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '要跟着视频库行变化走，订阅 VideoLibraryProjection.of(db).watch()；'
          '不要再对 video_books 挂表级监听后整表重查',
    );
  });

  test('删掉的整表信号流与自愈式读路径不许回来', () {
    final RegExp removed = RegExp(
      r'\b(watchVideoBookUids|watchVideoWatchProgressChanged|'
      r'listForShelf|listForShelfByUids|mergeVideoShelfRows)\b',
    );
    final List<String> offenders = <String>[
      for (final File file in dartSources())
        if (removed.hasMatch(code(file))) normalized(file.path),
    ];
    expect(offenders, isEmpty);
  });

  test('整表读视频行的调用点只减不增（展示类读取走读缓存）', () {
    // 2026-12-01 基线。读缓存自己的整表重读不计（它就是唯一该整表读的展示源）；
    // 写路径 / 迁移 / 备份需要事务内一致读，留在这里。新增展示类读取请改用
    // `VideoLibraryProjection.of(db).rows()`；迁走一处就把基线调小。
    const int baseline = 53;
    int count = 0;
    for (final File file in dartSources()) {
      if (normalized(file.path) == projectionFile) continue;
      if (normalized(file.path).startsWith('../packages/fushi_core/')) continue;
      count += 'allVideoBooks()'.allMatches(code(file)).length;
    }
    expect(count, lessThanOrEqualTo(baseline));
  });

  test('库页订阅书库行读缓存并在 dispose 取消（BUG-793）', () {
    final String src = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    expect(src, contains('VideoLibraryProjection.of('));
    expect(src, contains('.watch().listen(_onLibrarySnapshot'));
    expect(src, contains('_librarySub?.cancel()'));
    // 后台维护（缺封面回填 / 内容指纹补算）不挂在页面上。
    expect(src, isNot(contains('CoverBackfillLedger')));
    expect(src, isNot(contains('backfillContentFingerprintsOncePerProcess')));
  });
}
