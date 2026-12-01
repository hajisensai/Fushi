// 视频库的行读缓存（架构重构 H5，审计 video-library-projection）。
//
// 视频库页、首页、速览、伴屏、桌面小组件、互联 host 的库清单都要「库里现在有哪些
// 视频、每条的断点 / 封面 / 标题」。从前每个消费方各自整表 `select(video_books)`，
// 库页还自己订阅两条表级流（uid 集合流、整表拼签名的进度流），播放时每秒一次断点
// 写入就让它们在 DB 侧整表重查一遍。
//
// 这里只维护一份「按 uid 增量 patch 的行缓存」：
// - 输入是 SQLite 层的逐行变更日志（`readVideoBookRowChanges`，TEMP 触发器记下每次
//   写入碰到的 uid，任何写入路径都逃不掉），收到表级通知后只按 uid 重读变了的行；
// - 它是 DB 的读缓存，不是另一个真相源：日志失效（连接重开 / 裁剪）或一次变更太多
//   时整表重读，结果与整表读逐项相同；
// - 派生（合集折叠、继续观看、筛选）一律是吃快照的纯函数，不在这里存。
//
// 每个库连接一份（[VideoLibraryProjection.of]），app 与 fushi_server 都用同一个入口。
import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate, TableUpdateQuery;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

/// 视频库行的一份不可变快照。
@immutable
final class VideoLibrarySnapshot {
  VideoLibrarySnapshot._({
    required List<VideoBookRow> rows,
    required this.revision,
    required this.changedUids,
    required this.uidSetChanged,
  }) : rows = List<VideoBookRow>.unmodifiable(rows),
       byUid = Map<String, VideoBookRow>.unmodifiable(<String, VideoBookRow>{
         for (final VideoBookRow row in rows) row.bookUid: row,
       });

  /// 全部行。顺序 = 首次被看见的顺序（整表读时的表序，之后新增的接在末尾）。
  final List<VideoBookRow> rows;

  /// 按 uid 索引的同一批行。
  final Map<String, VideoBookRow> byUid;

  /// 每发布一份新快照 +1（同一投影内单调）。
  final int revision;

  /// 相对上一份快照变了（新增 / 改动 / 删除）的 uid；null = 整表重读得来。
  final Set<String>? changedUids;

  /// 相对上一份快照新增或删除了行（uid 集合变了）。整表重读一律视为变了。
  final bool uidSetChanged;
}

/// 视频库行读缓存，见文件头。
final class VideoLibraryProjection {
  VideoLibraryProjection._(this._db);

  /// [db] 这条连接的投影（首次取时建）。
  static VideoLibraryProjection of(FushiDatabase db) =>
      _byDatabase[db] ??= VideoLibraryProjection._(db);

  /// 关库 / 换库时撤掉 [db] 的投影（停监听、关流）。之后再 [of] 会建新的。
  static void release(FushiDatabase db) {
    final VideoLibraryProjection? projection = _byDatabase[db];
    if (projection == null) return;
    _byDatabase[db] = null;
    projection._dispose();
  }

  static final Expando<VideoLibraryProjection> _byDatabase =
      Expando<VideoLibraryProjection>('VideoLibraryProjection');

  /// 一次变更碰到的 uid 多于此数时整表重读（全库清理逐 uid 分块重读反而更慢）。
  @visibleForTesting
  static const int maxPatchUids = 500;

  final FushiDatabase _db;
  final StreamController<VideoLibrarySnapshot> _published =
      StreamController<VideoLibrarySnapshot>.broadcast(sync: true);

  StreamSubscription<Set<TableUpdate>>? _tableUpdates;
  VideoLibrarySnapshot? _snapshot;
  VideoScrapeJournalCursor? _cursor;
  Future<void>? _running;
  bool _dirty = false;
  bool _disposed = false;

  /// 最近一份已发布的快照（还没加载过为 null）。
  VideoLibrarySnapshot? get latest => _snapshot;

  /// 与库对齐后的当前快照：先把此刻之前的全部写入补进来再返回（读到自己刚写的）。
  Future<VideoLibrarySnapshot> current() async {
    await _sync();
    return _snapshot!;
  }

  /// [current] 的行。
  Future<List<VideoBookRow>> rows() async => (await current()).rows;

  /// 订阅快照：先发一份当前快照（已加载过就立即发，否则等首次加载），之后每次库行
  /// 变化发一份新的。加载失败经错误事件送达；投影被撤（[release]）时流结束。
  Stream<VideoLibrarySnapshot> watch() {
    StreamSubscription<VideoLibrarySnapshot>? inner;
    late final StreamController<VideoLibrarySnapshot> out;
    out = StreamController<VideoLibrarySnapshot>(
      onListen: () {
        // 投影被撤（关库 / 换库）时订阅随之结束。
        inner = _published.stream.listen(
          out.add,
          onError: out.addError,
          onDone: out.close,
        );
        final VideoLibrarySnapshot? now = _snapshot;
        if (now != null) out.add(now);
        // 首次加载 / 补齐；失败已经作为错误事件发给订阅方，这里不再上抛。
        _sync().ignore();
      },
      // 手动 controller（不用 async*）：订阅取消必须能收敛（BUG-834）。
      onCancel: () async => inner?.cancel(),
    );
    return out.stream;
  }

  Future<void> _sync() {
    if (_disposed) {
      return Future<void>.error(
        StateError('VideoLibraryProjection used after release'),
      );
    }
    _tableUpdates ??= _db
        .tableUpdates(TableUpdateQuery.onTable(_db.videoBooks))
        .listen((_) => _sync().ignore());
    _dirty = true;
    return _running ??= _drain();
  }

  /// 单飞：在途期间来的请求只置脏，在途这轮结束前再补一轮。
  Future<void> _drain() async {
    try {
      while (_dirty && !_disposed) {
        _dirty = false;
        await _step();
      }
    } catch (error, stack) {
      if (!_published.isClosed) _published.addError(error, stack);
      rethrow;
    } finally {
      _running = null;
    }
  }

  Future<void> _step() async {
    final VideoScrapeJournalCursor? since = _cursor;
    final VideoLibrarySnapshot? base = _snapshot;
    if (since == null || base == null) return _reload();
    final VideoBookRowChanges? changes = await _db.readVideoBookRowChanges(
      since,
    );
    if (changes == null || changes.bookUids.length > maxPatchUids) {
      return _reload();
    }
    if (changes.bookUids.isEmpty) {
      _cursor = changes.cursor;
      return;
    }
    final List<VideoBookRow> fresh = await _db.getVideoBooksByBookUids(
      changes.bookUids,
    );
    if (_disposed || !identical(_snapshot, base)) {
      // 期间整表重读落地了：本批基于旧快照，丢掉重来（游标未动，下一轮重读）。
      _dirty = true;
      return;
    }
    _cursor = changes.cursor;
    _patch(base, fresh, changes.bookUids);
  }

  /// 整表重读。游标先于读取取：读到的快照至少包含游标之前的全部写入，之后的由
  /// 下一轮增量补上（重读一次已包含的行是幂等的）。
  Future<void> _reload() async {
    final VideoScrapeJournalCursor cursor = await _db
        .videoScrapePresentationJournalCursor();
    final List<VideoBookRow> rows = await _db.allVideoBooks();
    if (_disposed) return;
    _cursor = cursor;
    _publish(
      VideoLibrarySnapshot._(
        rows: rows,
        revision: (_snapshot?.revision ?? 0) + 1,
        changedUids: null,
        uidSetChanged: true,
      ),
    );
  }

  void _patch(
    VideoLibrarySnapshot base,
    List<VideoBookRow> fresh,
    Set<String> touched,
  ) {
    final Map<String, VideoBookRow> freshByUid = <String, VideoBookRow>{
      for (final VideoBookRow row in fresh) row.bookUid: row,
    };
    final Set<String> changed = <String>{};
    bool uidSetChanged = false;
    final List<VideoBookRow> rows = <VideoBookRow>[];
    for (final VideoBookRow row in base.rows) {
      if (!touched.contains(row.bookUid)) {
        rows.add(row);
        continue;
      }
      final VideoBookRow? next = freshByUid.remove(row.bookUid);
      if (next == null) {
        changed.add(row.bookUid);
        uidSetChanged = true;
        continue;
      }
      if (next != row) changed.add(row.bookUid);
      rows.add(next);
    }
    for (final VideoBookRow added in freshByUid.values) {
      rows.add(added);
      changed.add(added.bookUid);
      uidSetChanged = true;
    }
    // 只有空写（UPDATE 成同值）：不发新快照，消费方不白重建。
    if (changed.isEmpty) return;
    _publish(
      VideoLibrarySnapshot._(
        rows: rows,
        revision: base.revision + 1,
        changedUids: changed,
        uidSetChanged: uidSetChanged,
      ),
    );
  }

  void _publish(VideoLibrarySnapshot snapshot) {
    _snapshot = snapshot;
    if (!_published.isClosed) _published.add(snapshot);
  }

  void _dispose() {
    _disposed = true;
    unawaited(_tableUpdates?.cancel());
    _tableUpdates = null;
    unawaited(_published.close());
  }
}
