import 'package:flutter/foundation.dart' show mapEquals;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';

/// 当前书类阅读会话（EPUB / PDF / 漫画）的遥控路由（CLI：`fushi_cli reader ...`）。
///
/// 只转调阅读页登记的 [ReaderSessionRemote]（翻页键 / 浮动翻页条 / 目录跳章 / 进度条
/// 拖动背后的同一批方法）；没有打开的阅读页时回 409。定位方式按阅读器种类：
/// EPUB = `chapter`（+ 章内 `progress`）或全书 `percent`；PDF = `page`；漫画 =
/// `page`，在线作品另可 `chapter`（第几话）。打开某本书到指定位置用
/// `library open <key> --chapter/--page`。
///
/// [database]：每次回答前现取，查正在读的那本有没有上锁。
List<CtlRoute> buildReaderCtlRoutes({
  required FushiDatabase Function() database,
  ReaderSessionRemoteRegistry? registry,
}) {
  final ReaderSessionRemoteRegistry remotes = registry ?? readerSessionRemotes;
  return <CtlRoute>[
    CtlRoute.get(kReaderCtlPath, (CtlCall call) async {
      final ReaderSessionRemote? remote = remotes.current.value;
      final ReaderSessionSnapshot? snapshot = remote?.snapshot();
      if (snapshot == null) return <String, Object?>{'active': false};
      return _view(database(), snapshot);
    }),
    CtlRoute.post('$kReaderCtlPath/turn', (CtlCall call) async {
      final ReaderSessionRemote remote = _requireRemote(remotes);
      final String direction = call.optString('direction') ?? 'next';
      if (direction != 'next' && direction != 'prev') {
        throw const CtlFailure.badRequest('direction 只能是 next / prev');
      }
      final int count = call.optInt('count') ?? 1;
      if (count < 1 || count > kReaderCtlMaxTurns) {
        throw const CtlFailure.badRequest('count 必须在 1–$kReaderCtlMaxTurns 之间');
      }
      for (int i = 0; i < count; i++) {
        await remote.turnPage(forward: direction == 'next');
      }
      return _snapshotOrInactive(database(), remote);
    }),
    CtlRoute.post('$kReaderCtlPath/goto', (CtlCall call) async {
      final ReaderSessionRemote remote = _requireRemote(remotes);
      final ReaderSessionSnapshot snapshot = remote.snapshot()!;
      final ReaderCtlGotoTarget target = parseReaderCtlGoto(
        snapshot,
        chapter: call.optInt('chapter'),
        page: call.optInt('page'),
        percent: _optDouble(call, 'percent'),
        progress: _optDouble(call, 'progress'),
      );
      final bool landed = await _goTo(remote, target);
      if (!landed) {
        throw CtlFailure.conflict(switch (target) {
          ReaderCtlGotoPercent() => '全书字数还没统计完，暂时不能按百分比跳转',
          _ => '跳转没有落定（阅读器正在加载或导航被打断）',
        });
      }
      return _snapshotOrInactive(database(), remote);
    }),
  ];
}

/// 显式的遥控定位和用户撤销统一在这里分派。百分比定位可能触发跟读，
/// 只由当前阅读会话决定如何播放，不从操作描述直接播放或恢复播放。
Future<bool> _goTo(ReaderSessionRemote remote, ReaderCtlGotoTarget target) =>
    switch (target) {
      ReaderCtlGotoChapter(:final int index, :final double progress) =>
        remote.goToChapter(index, progress: progress),
      ReaderCtlGotoPage(:final int index) => remote.goToPage(index),
      ReaderCtlGotoPercent(:final double percent) => remote.goToBookPercent(
        percent,
      ),
    };

/// 章内位置可用时不依赖仍在后台统计的全书字数。
Map<String, Object?>? readerCtlPosition(Object? value) {
  if (value is! Map || value['active'] != true) return null;
  final Object? key = value['key'];
  return <String, Object?>{
    // 记下之后才上锁 / 解锁的，一边是键一边是代号：都还原成键再比。
    'key': key is String ? CtlLockedWorks.bareKeyOf(key) : key,
    'kind': value['kind'],
    'chapter': value['chapter'],
    'page': value['page'],
    'chapterProgress': value['chapterProgress'],
    if (value['chapter'] == null && value['page'] == null)
      'percent': value['percent'],
  };
}

ConditionalRestore readerCtlPositionRestore({
  ReaderSessionRemoteRegistry? registry,
}) => ConditionalRestore((
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final ReaderSessionRemoteRegistry remotes = registry ?? readerSessionRemotes;
  final ReaderSessionRemote? remote = remotes.current.value;
  final ReaderSessionSnapshot? snapshot = remote?.snapshot();
  final Map<String, Object?>? before = readerCtlPosition(payload['old']);
  if (remote == null || snapshot == null || before == null) {
    return const OpUndoOutcome.superseded();
  }
  final Map<String, Object?> now = readerCtlSnapshotJson(snapshot);
  // 核对当前会话后同步提交命令，中间不能 await 或重新选择远端。
  if (!CtlLockedWorks.sameWork(before['key'], now['key']) ||
      before['kind'] != now['kind'] ||
      !mapEquals(readerCtlPosition(now), readerCtlPosition(payload['new']))) {
    return const OpUndoOutcome.superseded();
  }
  final int? chapter = before['chapter'] as int?;
  final int? page = before['page'] as int?;
  bool moved = false;
  switch (snapshot.kind) {
    case ReaderSessionKind.epub:
      if (chapter != null &&
          fields.contains('chapter') &&
          fields.contains('chapterProgress')) {
        moved = await _goTo(
          remote,
          parseReaderCtlGoto(
            snapshot,
            chapter: chapter,
            progress: (before['chapterProgress'] as num?)?.toDouble(),
          ),
        );
      } else if (chapter == null &&
          before['percent'] is num &&
          fields.contains('percent')) {
        moved = await _goTo(
          remote,
          parseReaderCtlGoto(
            snapshot,
            percent: (before['percent']! as num).toDouble(),
          ),
        );
      }
    case ReaderSessionKind.manga:
    case ReaderSessionKind.pdf:
      ReaderSessionSnapshot current = snapshot;
      if (chapter != null &&
          chapter != now['chapter'] &&
          fields.contains('chapter')) {
        moved = await _goTo(
          remote,
          parseReaderCtlGoto(snapshot, chapter: chapter),
        );
        final ReaderSessionSnapshot? next = remote.snapshot();
        if (!moved ||
            !identical(remote, remotes.current.value) ||
            next == null ||
            next.bookKey != snapshot.bookKey ||
            next.chapterIndex != chapter - 1) {
          return const OpUndoOutcome.superseded();
        }
        current = next;
      }
      if (page != null && fields.contains('page')) {
        moved = await _goTo(remote, parseReaderCtlGoto(current, page: page));
      }
  }
  return moved
      ? const OpUndoOutcome.done()
      : const OpUndoOutcome.failed('无法恢复阅读位置');
});

const String kReaderCtlPath = '/api/admin/library/reader';

/// `reader next/prev --count` 上限（防一条命令把整本书翻完）。
const int kReaderCtlMaxTurns = 50;

/// `reader goto` 解析后的目标（下标全部 0 起计）。
sealed class ReaderCtlGotoTarget {
  const ReaderCtlGotoTarget();
}

class ReaderCtlGotoChapter extends ReaderCtlGotoTarget {
  const ReaderCtlGotoChapter(this.index, this.progress);
  final int index;

  /// 章内分数 0–1（漫画忽略）。
  final double progress;
}

class ReaderCtlGotoPage extends ReaderCtlGotoTarget {
  const ReaderCtlGotoPage(this.index);
  final int index;
}

class ReaderCtlGotoPercent extends ReaderCtlGotoTarget {
  const ReaderCtlGotoPercent(this.percent);
  final double percent;
}

/// 按当前阅读器种类校验 `goto` 参数（用户输入 1 起计、百分比 0–100）。
/// 不合法抛 [CtlFailure.badRequest]。
ReaderCtlGotoTarget parseReaderCtlGoto(
  ReaderSessionSnapshot snapshot, {
  int? chapter,
  int? page,
  double? percent,
  double? progress,
}) {
  final int given = <Object?>[
    chapter,
    page,
    percent,
  ].where((Object? v) => v != null).length;
  if (given != 1) {
    throw const CtlFailure.badRequest('chapter / page / percent 只给一个');
  }
  if (progress != null && chapter == null) {
    throw const CtlFailure.badRequest('progress 只配合 chapter 使用');
  }
  switch (snapshot.kind) {
    case ReaderSessionKind.epub:
      if (page != null) {
        throw const CtlFailure.badRequest('EPUB 没有固定页码，用 chapter 或 percent');
      }
    case ReaderSessionKind.pdf:
      if (page == null) throw const CtlFailure.badRequest('PDF 只能按 page 跳转');
    case ReaderSessionKind.manga:
      if (percent != null || progress != null) {
        throw const CtlFailure.badRequest('漫画按 page 跳转（在线作品可用 chapter 切话）');
      }
      if (chapter != null && snapshot.chapterCount == null) {
        throw const CtlFailure.badRequest('本地漫画卷没有「话」，只用 page');
      }
  }
  if (chapter != null) {
    final int count = snapshot.chapterCount ?? 0;
    if (chapter < 1 || chapter > count) {
      throw CtlFailure.badRequest('章号超出范围：共 $count 章 / 话，收到 $chapter');
    }
    if (progress != null && (progress < 0 || progress > 100)) {
      throw const CtlFailure.badRequest('progress 是章内百分比 0–100');
    }
    return ReaderCtlGotoChapter(chapter - 1, (progress ?? 0) / 100);
  }
  if (page != null) {
    final int count = snapshot.pageCount ?? 0;
    if (page < 1 || page > count) {
      throw CtlFailure.badRequest('页码超出范围：共 $count 页，收到 $page');
    }
    return ReaderCtlGotoPage(page - 1);
  }
  if (percent! < 0 || percent > 100) {
    throw const CtlFailure.badRequest('percent 是全书百分比 0–100');
  }
  return ReaderCtlGotoPercent(percent);
}

ReaderSessionRemote _requireRemote(ReaderSessionRemoteRegistry remotes) {
  final ReaderSessionRemote? remote = remotes.current.value;
  if (remote == null || remote.snapshot() == null) {
    throw const CtlFailure.conflict('没有打开的阅读器（先 library open）');
  }
  return remote;
}

Future<Map<String, Object?>> _snapshotOrInactive(
  FushiDatabase db,
  ReaderSessionRemote remote,
) async {
  final ReaderSessionSnapshot? snapshot = remote.snapshot();
  return snapshot == null
      ? <String, Object?>{'active': false}
      : _view(db, snapshot);
}

/// 正在读的是上锁（未解锁）的书时只报读到哪，不说是哪本。
Future<Map<String, Object?>> _view(
  FushiDatabase db,
  ReaderSessionSnapshot snapshot,
) async => (await CtlLockedWorks.load(db)).row(
  readerCtlSnapshotJson(snapshot),
  keep: const <String>{
    'chapter',
    'chapterCount',
    'chapterProgress',
    'percent',
    'page',
    'pageCount',
  },
);

double? _optDouble(CtlCall call, String name) {
  final Object? raw = call.body[name] ?? call.query[name];
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  final double? parsed = double.tryParse('$raw'.trim());
  if (parsed == null) throw CtlFailure.badRequest('$name 必须是数字');
  return parsed;
}

/// 快照 → 线上 JSON（章号 / 页码 1 起计，百分比 0–100；不适用的字段不出现）。
Map<String, Object?> readerCtlSnapshotJson(ReaderSessionSnapshot s) =>
    <String, Object?>{
      'active': true,
      'kind': s.kind.name,
      'key': 'book:${s.bookKey}',
      if (s.title != null) 'title': s.title,
      if (s.chapterIndex != null) 'chapter': s.chapterIndex! + 1,
      if (s.chapterCount != null) 'chapterCount': s.chapterCount,
      if (s.chapterProgress != null)
        'chapterProgress': (s.chapterProgress! * 1000).round() / 10,
      if (s.bookPercent != null) 'percent': s.bookPercent,
      if (s.pageIndex != null) 'page': s.pageIndex! + 1,
      if (s.pageCount != null) 'pageCount': s.pageCount,
      'ready': s.contentReady,
    };
