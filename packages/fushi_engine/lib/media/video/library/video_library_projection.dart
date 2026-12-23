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
// - 派生（合集折叠、继续观看、筛选）一律是吃快照的纯函数，不在这里存；
// - 播放时断点每秒写一次，行因此每秒都在变。订阅方必须声明自己关心哪些字段
//   （[VideoBookRowDiffers]），没声明就编译不过——漏过滤 = 每秒白重算一遍。
//
// 同一份日志还记着进度表的写入（任一集，含本机没有行的远端视频）：
// [VideoLibraryProjection.progressChanges] 把它们按 uid 发出，读日志仍只有这里一家。
//
// 每个库连接一份（[VideoLibraryProjection.of]），app 与 fushi_server 都用同一个入口。
import 'dart:async';

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdate, TableUpdateQuery, Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:meta/meta.dart';

/// 一行的变更算不算订阅方关心的变化。收到变更前 / 后的行：新增时前者为 null、删除时
/// 后者为 null。现成的见 [videoBookAdded] / [videoBookMembershipDiffers] /
/// [videoBookDisplayDiffers] / [anyVideoBookFieldDiffers]。
typedef VideoBookRowDiffers =
    bool Function(VideoBookRow? before, VideoBookRow? after);

/// 视频库行的一份不可变快照。
@immutable
final class VideoLibrarySnapshot {
  VideoLibrarySnapshot._({
    required List<VideoBookRow> rows,
    required this.revision,
    required this.changedUids,
    required Map<String, VideoBookRow> previousByUid,
  }) : previousByUid = Map<String, VideoBookRow>.unmodifiable(previousByUid),
       rows = List<VideoBookRow>.unmodifiable(rows),
       byUid = Map<String, VideoBookRow>.unmodifiable(<String, VideoBookRow>{
         for (final VideoBookRow row in rows) row.bookUid: row,
       });

  /// 全部行。顺序 = 首次被看见的顺序（整表读时的表序，之后新增的接在末尾；uid 改名
  /// 是「删旧加新」，也接在末尾）。与 rowid 序不保证一致，要排序的消费方自己排。
  final List<VideoBookRow> rows;

  /// 按 uid 索引的同一批行。
  final Map<String, VideoBookRow> byUid;

  /// 每发布一份新快照 +1（同一投影内单调）。
  final int revision;

  /// 相对上一份快照变了（新增 / 改动 / 删除）的 uid；null = 整表重读得来。
  final Set<String>? changedUids;

  /// [changedUids] 里每个 uid 在上一份快照里的行；新增的行不在其中。整表重读为空。
  ///
  /// 消费方据此只对自己关心的列起反应（例：缺封面回填只看「新增 / 封面被清空 /
  /// 视频路径变了」，不因每秒一次的断点写入排活）。
  final Map<String, VideoBookRow> previousByUid;

  /// 相对上一份快照，是否有行在 [differs] 关心的列上变了。整表重读一律视为变了。
  bool changedWhere(VideoBookRowDiffers differs) {
    final Set<String>? changed = changedUids;
    if (changed == null) return true;
    for (final String uid in changed) {
      if (differs(previousByUid[uid], byUid[uid])) return true;
    }
    return false;
  }

  /// 相对任意一份更早拿到的快照 [base]，是否有行在 [differs] 关心的列上变了。中间隔了
  /// 几份、有没有整表重读都无所谓：[changedWhere] 只跟**上一份**比，攒着没用过几份的
  /// 消费方拿它判断会漏掉中间的变化。没被写到的行两份快照里是同一个对象，整库也只比引用。
  bool differsFrom(VideoLibrarySnapshot base, VideoBookRowDiffers differs) {
    if (identical(this, base)) return false;
    for (final VideoBookRow after in rows) {
      final VideoBookRow? before = base.byUid[after.bookUid];
      if (!identical(before, after) && differs(before, after)) return true;
    }
    for (final VideoBookRow before in base.rows) {
      if (!byUid.containsKey(before.bookUid) && differs(before, null)) {
        return true;
      }
    }
    return false;
  }
}

/// 一批落库的视频进度变化（不带数据，只说是哪些视频）。
@immutable
final class VideoProgressChange {
  /// 见 [videoUids]。
  const VideoProgressChange(this.videoUids);

  /// 进度行被写到的视频 uid（任一集；同值重写也算）。null = 说不清是哪些（变更日志失效
  /// 后整表重读），按全部处理。
  final Set<String>? videoUids;

  /// [videoUid] 的进度可能变了。
  bool touches(String videoUid) => videoUids?.contains(videoUid) ?? true;

  /// 两批合成一批（不在眼前的页面攒着，露出来时一次补读）。
  VideoProgressChange merge(VideoProgressChange other) {
    final Set<String>? mine = videoUids;
    final Set<String>? theirs = other.videoUids;
    if (mine == null || theirs == null) return const VideoProgressChange(null);
    return VideoProgressChange(<String>{...mine, ...theirs});
  }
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

  /// [db] 的 `video_books`（及 [alsoTables] 这几张表）刚被写过的**原始**信号：给「拿着自己
  /// 查出来的行，写入一到就得作废」的一方用（入库批的预取快照）。
  ///
  /// 与 [changes] 不同：这里就是表级通知本身，不等读缓存把变了的行重读回来，空写也发。
  /// [changes] 在重读落地后才发，拿它作废快照会有一段时间照旧用着过期的行。要新行的消费方
  /// 用 [watch] / [changes]。
  static Stream<Set<TableUpdate>> rowsTouched(
    FushiDatabase db, {
    List<ResultSetImplementation<dynamic, dynamic>> alsoTables =
        const <ResultSetImplementation<dynamic, dynamic>>[],
  }) => db.tableUpdates(
    TableUpdateQuery.onAllTables(<ResultSetImplementation<dynamic, dynamic>>[
      db.videoBooks,
      ...alsoTables,
    ]),
  );

  static final Expando<VideoLibraryProjection> _byDatabase =
      Expando<VideoLibraryProjection>('VideoLibraryProjection');

  /// 一次变更碰到的 uid 多于此数时整表重读（全库清理逐 uid 分块重读反而更慢）。
  @visibleForTesting
  static const int maxPatchUids = 500;

  final FushiDatabase _db;
  final StreamController<VideoLibrarySnapshot> _published =
      StreamController<VideoLibrarySnapshot>.broadcast(sync: true);
  final StreamController<VideoProgressChange> _progress =
      StreamController<VideoProgressChange>.broadcast();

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

  /// 订阅快照：先发一份当前快照（已加载过就立即发，否则等首次加载），之后有行在
  /// [differs] 关心的字段上变了就发一份新的。投影被撤（[release]）时流结束。
  ///
  /// 加载失败经错误事件送达：这是给要**画状态**的订阅方（库页首屏）的——它据此收起
  /// 骨架、按空库画。下一次库写入或任意 [current] 调用会再试，成功后照常发快照。
  /// 只要「变了就重算」信号的订阅方用 [changes]。
  Stream<VideoLibrarySnapshot> watch({required VideoBookRowDiffers differs}) {
    StreamSubscription<VideoLibrarySnapshot>? inner;
    late final StreamController<VideoLibrarySnapshot> out;
    out = StreamController<VideoLibrarySnapshot>(
      onListen: () {
        // 投影被撤（关库 / 换库）时订阅随之结束。
        inner = _published.stream.listen(
          (VideoLibrarySnapshot snapshot) {
            if (snapshot.changedWhere(differs)) out.add(snapshot);
          },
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

  /// 订阅之后、有行在 [differs] 关心的字段上变了的每次变化（不重放当前快照、首次加载
  /// 也不算变化，适合「变了就重算」
  /// 的信号订阅方，它们订阅时已经自己对齐过一次）。加载失败不作为错误事件送达——读缓存在 [_drain]
  /// 一处记日志，下一次库写入或 [current] 调用会再试；投影被撤时流结束。
  Stream<VideoLibrarySnapshot> changes({required VideoBookRowDiffers differs}) {
    StreamSubscription<VideoLibrarySnapshot>? inner;
    late final StreamController<VideoLibrarySnapshot> out;
    out = StreamController<VideoLibrarySnapshot>(
      onListen: () {
        inner = _published.stream.listen(
          (VideoLibrarySnapshot snapshot) {
            // 首次加载不是「变化」（订阅方自己对齐过当前状态）；之后的整表重读
            // （日志失效等）照常算变化。
            if (snapshot.revision > 1 && snapshot.changedWhere(differs)) {
              out.add(snapshot);
            }
          },
          onError: (Object _, StackTrace _) {},
          onDone: out.close,
        );
        // 挂上表级监听（首次订阅时库可能还没人读过）；失败已在 [_drain] 记过。
        _sync().ignore();
      },
      onCancel: () async => inner?.cancel(),
    );
    return out.stream;
  }

  /// 订阅之后每批落库的进度变化，按 uid（`VideoProgressStore.changes` 是它的公开入口）。
  /// 记在 SQLite 层的日志里：互联 / 同步落库、共享连接的后台 isolate、裸 SQL 写的都到，
  /// 不靠写入方通知。发出时行快照（[latest]）已经跟上这批写入。投影被撤时流结束。
  Stream<VideoProgressChange> progressChanges() {
    StreamSubscription<VideoProgressChange>? inner;
    late final StreamController<VideoProgressChange> out;
    out = StreamController<VideoProgressChange>(
      onListen: () {
        inner = _progress.stream.listen(out.add, onDone: out.close);
        // 挂上表级监听、登记游标；失败已在 [_drain] 记过，下次写入再试。
        _sync().ignore();
      },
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
    // 行是视图 `video_book_entries`（`video_books` + 进度表 `(book_uid, 0)` 的投影）：
    // 两张底表任一写入都可能改了行，逐行日志两张表都记（`readVideoBookRowChanges`）。
    _tableUpdates ??= _db
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              _db.videoBooks,
              _db.videoProgressRecords,
            ],
          ),
        )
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
      // 唯一记日志处：[watch] 的订阅方另收错误事件画状态，[changes] 的不收。
      engineLog.log('VideoLibraryProjection.load', error, stack);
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
      _publishProgress(changes.progressUids);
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
    _publishProgress(changes.progressUids);
  }

  /// 整表重读。游标先于读取取：读到的快照至少包含游标之前的全部写入，之后的由
  /// 下一轮增量补上（重读一次已包含的行是幂等的）。
  ///
  /// 游标往前跳过的那一段没有逐条看过（日志失效，或读完日志到取新游标之间又有写入），
  /// 进度变化因此按「说不清是哪些」发；首次加载没有「变化」可发。
  Future<void> _reload() async {
    final VideoScrapeJournalCursor cursor = await _db
        .videoScrapePresentationJournalCursor();
    final List<VideoBookRow> rows = await _db.allVideoBooks();
    if (_disposed) return;
    final bool first = _snapshot == null;
    _cursor = cursor;
    _publish(
      VideoLibrarySnapshot._(
        rows: rows,
        revision: (_snapshot?.revision ?? 0) + 1,
        changedUids: null,
        previousByUid: const <String, VideoBookRow>{},
      ),
    );
    if (!first) _publishProgress(null);
  }

  /// [uids] 为 null = 说不清是哪些，按全部发；空集不发。
  void _publishProgress(Set<String>? uids) {
    if (_progress.isClosed || (uids != null && uids.isEmpty)) return;
    _progress.add(VideoProgressChange(uids));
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
    final Map<String, VideoBookRow> previous = <String, VideoBookRow>{};
    final List<VideoBookRow> rows = <VideoBookRow>[];
    for (final VideoBookRow row in base.rows) {
      if (!touched.contains(row.bookUid)) {
        rows.add(row);
        continue;
      }
      final VideoBookRow? next = freshByUid.remove(row.bookUid);
      if (next == null) {
        changed.add(row.bookUid);
        previous[row.bookUid] = row;
        continue;
      }
      if (next != row) {
        changed.add(row.bookUid);
        previous[row.bookUid] = row;
      }
      rows.add(next);
    }
    for (final VideoBookRow added in freshByUid.values) {
      rows.add(added);
      changed.add(added.bookUid);
    }
    // 只有空写（UPDATE 成同值）：不发新快照，消费方不白重建。
    if (changed.isEmpty) return;
    _publish(
      VideoLibrarySnapshot._(
        rows: rows,
        revision: base.revision + 1,
        changedUids: changed,
        previousByUid: previous,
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
    unawaited(_progress.close());
  }
}

/// 任一字段变了都算：手里要**留着整行**用的订阅方（库页）才用它。
bool anyVideoBookFieldDiffers(VideoBookRow? before, VideoBookRow? after) =>
    before != after;

/// 只认新增与删除（库里有哪些视频变了）。改 uid 是「删旧加新」，也算。
bool videoBookMembershipDiffers(VideoBookRow? before, VideoBookRow? after) =>
    (before == null) != (after == null);

/// 只认新增的行。
bool videoBookAdded(VideoBookRow? before, VideoBookRow? after) =>
    before == null && after != null;

/// 视频卡 / 「继续观看」这类展示面关心的列有没有变（[VideoLibrarySnapshot.changedWhere]
/// 的判据）。新增 / 删除一律算变。只排除**播放配置**列（字幕来源 / 格式 / 内嵌轨、
/// 语言）——它们只在播放页里用，改了不该让首页、小组件、伴屏重算（音轨、调轴、副字幕
/// 在逐条播放设置表里，不在行上）；以后新增的列默认算展示相关（宁可多算一次，不漏刷新）。
bool videoBookDisplayDiffers(VideoBookRow? before, VideoBookRow? after) {
  if (before == null || after == null) return before != after;
  return _withoutPlaybackConfig(before) != _withoutPlaybackConfig(after);
}

VideoBookRow _withoutPlaybackConfig(VideoBookRow row) => row.copyWith(
  language: const Value<String?>(null),
  subtitleSource: const Value<StoredSubtitleSource?>(null),
  subtitleFormat: const Value<String?>(null),
  embeddedSubtitleTrack: const Value<int?>(null),
);
