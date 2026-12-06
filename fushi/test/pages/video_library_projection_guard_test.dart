// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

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

  /// 识别 `video_books` 出现在任意表级监听里的写法：`tableUpdates(...)` /
  /// `TableUpdateQuery.onTable(...)` / `onAllTables(...)` / `onTableName(...)` 的实参里
  /// 有它，或一条语句里既有 `.watch()` / `.watchSingle()` / `.watchSingleOrNull()`
  /// 又提到它（`select(videoBooks)`、`readsFrom: {videoBooks}`、SQL 里的表名）。
  bool watchesVideoBooks(String source) {
    final RegExp table = RegExp(r'\bvideoBooks\b|\bvideo_books\b');
    final RegExp watch = RegExp(r'\.watch(?:Single(?:OrNull)?)?\(\)');
    for (final RegExpMatch call in RegExp(
      r'(?:\btableUpdates|TableUpdateQuery\.(?:onTable|onAllTables|onTableName))\(',
    ).allMatches(source)) {
      int depth = 1;
      int i = call.end;
      while (i < source.length && depth > 0) {
        final String c = source[i];
        if (c == '(') depth++;
        if (c == ')') depth--;
        i++;
      }
      if (table.hasMatch(source.substring(call.end, i))) return true;
    }
    for (final String statement in source.split(';')) {
      if (watch.hasMatch(statement) && table.hasMatch(statement)) return true;
    }
    return false;
  }

  /// 整表读视频行的调用点数：`allVideoBooks()` 字面量，加上它的仓储包装
  /// `VideoBookRepository.listAll()`（按接收者认：`VideoBookRepository(...)`、惯用的
  /// 仓储变量名，以及仓储类内部的裸调用）。
  final RegExp repoListAll = RegExp(
    r'(?:VideoBookRepository\([^()]*\)|\b(?:repo|_repo|_videoRepo|_repository|'
    r'repository|_videos|widget\.repo))\.listAll\(\)',
  );
  int fullTableReads(String path, String source) {
    int count =
        'allVideoBooks()'.allMatches(source).length +
        repoListAll.allMatches(source).length;
    if (path.endsWith('/media/video/video_book_repository.dart')) {
      // 仓储内部的裸调用（减去定义本身那一处）。
      count += RegExp(r'(?<![.\w])listAll\(\)').allMatches(source).length - 1;
    }
    return count;
  }

  /// 注释掩成空白后的源码（注释里讲历史沿革可以提旧名字；行注释、行尾注释、
  /// 块注释一起掩，字符串照留）。
  String code(File file) => maskComments(file.readAsStringSync());

  test('只有书库行读缓存对 video_books 挂表级监听', () {
    final List<String> offenders = <String>[
      for (final File file in dartSources())
        if (normalized(file.path) != projectionFile &&
            watchesVideoBooks(code(file)))
          normalized(file.path),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '要跟着视频库行变化走，订阅 VideoLibraryProjection.of(db).watch() / '
          'changes()（首页类信号用 watchHomeDataChanges）；不要再对 video_books '
          '挂表级监听（tableUpdates / onTable / onAllTables / .watch() / readsFrom）',
    );
  });

  test('表级监听识别器认得出每一种写法（防守卫自己失效）', () {
    const List<String> caught = <String>[
      'db.tableUpdates(TableUpdateQuery.onTable(db.videoBooks)).listen(f);',
      'tableUpdates(TableUpdateQuery.onAllTables(<X>[a, videoBooks])).listen(f);',
      'tableUpdates(TableUpdateQuery.onTableName(\'video_books\')).listen(f);',
      'final s = select(videoBooks).watch();',
      '(select(videoBooks)..where((t) => t.x)).watchSingleOrNull();',
      'customSelect(\'SELECT 1\', readsFrom: {videoBooks}).watch();',
      'customSelect(\'SELECT * FROM video_books\').watch();',
    ];
    for (final String snippet in caught) {
      expect(watchesVideoBooks(snippet), isTrue, reason: snippet);
    }
    const List<String> allowed = <String>[
      // 发通知不是监听。
      'notifyUpdates({TableUpdate.onTable(videoBooks, kind: k)});',
      'select(videoBooks).get();',
      'tableUpdates(TableUpdateQuery.onTable(db.preferences)).listen(f);',
      'VideoLibraryProjection.of(db).watch().listen(f);',
    ];
    for (final String snippet in allowed) {
      expect(watchesVideoBooks(snippet), isFalse, reason: snippet);
    }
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
    // 基线 = 当前精确值（不留可新增的名额）。读缓存自己的整表重读不计（它就是唯一
    // 该整表读的展示源）；写路径 / 迁移 / 备份 / 刮削规划需要与写入一致的读，留在
    // 这里。新增展示类读取请改用 `VideoLibraryProjection.of(db).rows()`；迁走一处就
    // 把基线调小，多了少了都红。
    const int baseline = 67;
    int count = 0;
    for (final File file in dartSources()) {
      final String path = normalized(file.path);
      if (path == projectionFile) continue;
      if (path.startsWith('../packages/fushi_core/')) continue;
      count += fullTableReads(path, code(file));
    }
    expect(count, baseline);
  });

  test('库页订阅书库行读缓存并在 dispose 取消（BUG-793）', () {
    final String src = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    expect(src, contains('VideoLibraryProjection.of('));
    expect(src, contains('.watch().listen(_onLibrarySnapshot'));
    // 订阅经 StateResourceScope 登记（BUG-5604）：dispose 与挂载失败共用撤销。
    expect(
      RegExp(r'ownSubscription\(\s*VideoLibraryProjection\.of\(').hasMatch(src),
      isTrue,
    );
    // 后台维护（缺封面回填 / 内容指纹补算）不挂在页面上。
    expect(src, isNot(contains('CoverBackfillLedger')));
    expect(src, isNot(contains('backfillContentFingerprintsOncePerProcess')));
  });
}
