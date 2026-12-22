/// 视频进度的唯一读写口（第 3 批 H1，设计 §3.6）。
///
/// 真相在 `video_progress`（`(video_uid, episode_index)` 一行：断点 + LWW 戳、最近播放
/// 时刻、片长、看完标记 + 它的 LWW 戳）。本地视频与远端视频同一命名空间：本地 = `video_books.book_uid`，
/// 远端 = `RemoteVideoInfo.id`；本地合集成员各自是独立 uid，集号恒 0，只有 host 播放列表
/// 的非首集才带集号。
///
/// 写者只有这里：播放页（本地 / 远端 / 网页源）、互联 sweep 与冲突裁决的落地、本机作为
/// 互联 host 收到的对端上报、媒体服务器回灌、手动「标记已看 / 清除进度」。读者分两类：
/// - 单条（开播续播点、host 端点、sweep）：[read] / [resumePoint]；
/// - 列表（书架、继续观看、合集续播）：`FushiDatabase` 的视图 `video_book_entries`（行上
///   带 `(book_uid, 0)` 的投影），远端条目用 [readMany]。
///
/// [VideoProgress] 的构造器私有，只有本类产出：读到的进度一定来自这张表。
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/position_lww.dart';

/// 一条视频进度的身份。
final class VideoProgressKey {
  /// [episodeIndex] 只有 host 播放列表的非首集才 > 0。
  const VideoProgressKey(this.videoUid, {this.episodeIndex = 0});

  /// 视频身份。
  final String videoUid;

  /// 集号（见类文档）。
  final int episodeIndex;

  @override
  bool operator ==(Object other) =>
      other is VideoProgressKey &&
      other.videoUid == videoUid &&
      other.episodeIndex == episodeIndex;

  @override
  int get hashCode => Object.hash(videoUid, episodeIndex);

  @override
  String toString() => episodeIndex == 0
      ? 'VideoProgressKey($videoUid)'
      : 'VideoProgressKey($videoUid#ep$episodeIndex)';
}

/// 带戳的位置：毫秒位置 + 它的 LWW 戳（epoch 毫秒，0 = 时刻未知）。
typedef VideoPositionStamp = ({int positionMs, int updatedAtMs});

/// 一条视频进度（只由 [VideoProgressStore] 产出）。
final class VideoProgress {
  VideoProgress._empty(this.key)
    : positionMs = 0,
      positionAt = 0,
      playedAt = null,
      durationMs = null,
      completedAt = null,
      completedStampAt = 0;

  VideoProgress._fromRow(VideoProgressRow row)
    : key = VideoProgressKey(row.videoUid, episodeIndex: row.episodeIndex),
      positionMs = row.positionMs,
      positionAt = row.positionAt,
      playedAt = row.playedAt,
      durationMs = row.durationMs,
      completedAt = row.completedAt,
      completedStampAt = row.completedStampAt;

  /// 身份。
  final VideoProgressKey key;

  /// 断点（毫秒）。
  final int positionMs;

  /// 断点的 LWW 戳（毫秒）；0 = 时刻未知 / 从没记过。只用来比「两份断点谁新」：标记
  /// 已看 / 未看、清除进度、互联抬戳都会改它，它不是观看时刻（[playedAt]）。
  final int positionAt;

  /// 这一集最近一次被播放的时刻（毫秒）；null = 没有观看痕迹。合集续播锚点、「最近
  /// 看过」排序读它（BUG-1542）。
  final int? playedAt;

  /// 本机播放器记下的真实片长（毫秒）；未知为 null。
  final int? durationMs;

  /// 看完时刻（毫秒）；null = 未看完。
  final int? completedAt;

  /// 看完标记（含显式取消）的 LWW 戳（毫秒）。
  final int completedStampAt;

  /// 是否看完。
  bool get isCompleted => completedAt != null;

  /// 带戳的断点。
  VideoPositionStamp get position =>
      (positionMs: positionMs, updatedAtMs: positionAt);

  @override
  String toString() =>
      'VideoProgress($key, $positionMs@$positionAt, played=$playedAt, '
      'duration=$durationMs, completed=$completedAt@$completedStampAt)';
}

/// 一次播放写入来自哪类后端（[ProgressPolicy] 按它取门槛）。
enum VideoProgressSource {
  /// 本机播放本地库视频（含书架上的流媒体书、原盘）：每个断点都记。
  localPlayback,

  /// 本机播放远端流（互联 / 媒体服务器 / 云盘 / 在线源）：近起点不记，见
  /// [ProgressPolicy.minMeaningfulMs]。
  remotePlayback,

  /// 直播频道（IPTV 频道列表导入的频道）：position 只是「开播至今」或滑动窗口里的
  /// 偏移，记下来下次会带着 start=<旧位置> 起播、跳出直播窗口——断点一律不记。看过
  /// 哪个台由 [VideoProgressStore.recordLivePlay] 记播放时刻。
  liveChannel,
}

/// 远端流断点的「真看过」下限（毫秒）：低于它的断点不记，续播也不认（BUG-996，见
/// [ProgressPolicy.of] 的 [VideoProgressSource.remotePlayback]）。
const int kRemoteProgressMinMeaningfulMs = 5000;

/// 播放写入的门槛（审计 video/video-progress-single-store 修正版：按后端取）。
final class ProgressPolicy {
  const ProgressPolicy._({
    required this.persists,
    required this.minMeaningfulMs,
  });

  /// [source] 的门槛。
  factory ProgressPolicy.of(VideoProgressSource source) => switch (source) {
    VideoProgressSource.localPlayback => const ProgressPolicy._(
      persists: true,
      minMeaningfulMs: 0,
    ),
    // BUG-996：慢远端流续播 seek 没落地（恢复守护耗尽兜底到 ~0）时写下的 ~0 断点带
    // now 戳，会在 LWW 里完胜 host 的真进度 → 下次打开从头播放。近起点不算有效进度。
    VideoProgressSource.remotePlayback => const ProgressPolicy._(
      persists: true,
      minMeaningfulMs: kRemoteProgressMinMeaningfulMs,
    ),
    VideoProgressSource.liveChannel => const ProgressPolicy._(
      persists: false,
      minMeaningfulMs: 0,
    ),
  };

  /// 这类后端的播放断点记不记。
  final bool persists;

  /// 低于它的断点不记（毫秒）。
  final int minMeaningfulMs;

  /// [positionMs] 该不该落库。
  bool accepts(int positionMs) => persists && positionMs >= minMeaningfulMs;
}

/// 「标记已看 / 未看」前的一条状态（撤销用）。
typedef VideoWatchState = ({String videoUid, int? completedAt, int positionMs});

/// 见库文档。
class VideoProgressStore {
  /// [clock] 只给测试注入（毫秒）。生产代码用 [VideoProgressStore.of]：合并槽是
  /// 按条目的进程内状态，同一个库只能有一个写口。
  VideoProgressStore(this._db, {int Function()? clock})
    : _clock = clock ?? _wallClock;

  /// [db] 的那一个 store。
  factory VideoProgressStore.of(FushiDatabase db) =>
      _instances[db] ??= VideoProgressStore(db);

  static final Expando<VideoProgressStore> _instances =
      Expando<VideoProgressStore>('VideoProgressStore');

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;
  final int Function() _clock;

  /// 播放写入的合并槽：同一条目在途时新值只顶替待写值（每条最多一个在途 + 一个待写），
  /// 播放器每秒一拍、慢盘上也不会排队按旧值逐个落库。
  final Map<VideoProgressKey, _PendingWrite> _pending =
      <VideoProgressKey, _PendingWrite>{};
  final Map<VideoProgressKey, Future<void>> _inFlight =
      <VideoProgressKey, Future<void>>{};

  $VideoProgressRecordsTable get _t => _db.videoProgressRecords;

  // ── 读 ──────────────────────────────────────────────────────────────

  /// [key] 的进度；没有记录时是零值（[VideoProgress.positionAt] = 0）。
  Future<VideoProgress> read(VideoProgressKey key) async {
    final VideoProgressRow? row = await _row(key);
    return row == null
        ? VideoProgress._empty(key)
        : VideoProgress._fromRow(row);
  }

  /// 一批视频的全部进度（含各集），一次查询；没有记录的不在结果里。
  Future<Map<VideoProgressKey, VideoProgress>> readMany(
    Iterable<String> videoUids,
  ) async {
    final List<String> uids = videoUids.toSet().toList(growable: false);
    final Map<VideoProgressKey, VideoProgress> out =
        <VideoProgressKey, VideoProgress>{};
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> chunk = uids.sublist(
        i,
        i + 500 > uids.length ? uids.length : i + 500,
      );
      for (final VideoProgressRow row in await (_db.select(
        _t,
      )..where((t) => t.videoUid.isIn(chunk))).get()) {
        final VideoProgress p = VideoProgress._fromRow(row);
        out[p.key] = p;
      }
    }
    return out;
  }

  /// [readMany] 结果里 [key] 的进度；没有记录时是零值（与 [read] 同口径），调用方不必
  /// 为缺席的键再单查一次。
  static VideoProgress pick(
    Map<VideoProgressKey, VideoProgress> many,
    VideoProgressKey key,
  ) => many[key] ?? VideoProgress._empty(key);

  /// 全部已知片长（`video_uid → 毫秒`，只取集号 0）。详情页 / 追踪一次查完，不按集
  /// N+1。
  Future<Map<String, int>> knownDurationsMs() async => <String, int>{
    for (final VideoProgressRow row
        in await (_db.select(_t)..where(
              (t) =>
                  t.episodeIndex.equals(0) & t.durationMs.isBiggerThanValue(0),
            ))
            .get())
      row.videoUid: row.durationMs!,
  };

  /// 全表（同步出站、诊断用）。
  Future<List<VideoProgress>> readAll() async => <VideoProgress>[
    for (final VideoProgressRow row in await _db.select(_t).get())
      VideoProgress._fromRow(row),
  ];

  /// 续播点：[key] 的本机断点与一份已知的对端快照「取较新戳」（[newestVideoPosition]，
  /// 即 `resolvePositionLww`：严格较新者胜，平局取较大位置）。开播位置一律经这里
  /// 算，不在调用方另写判定。只读。
  Future<VideoPositionStamp> resumePoint(
    VideoProgressKey key, {
    VideoPositionStamp? remoteSnapshot,
  }) async => newestVideoPosition(
    (await read(key)).position,
    remoteSnapshot,
    nowMs: _clock(),
  );

  /// 进度变了就 emit（不带数据）。[videoUids] 给了就只看这几条视频。首次只登记基线。
  Stream<void> watch([Set<String>? videoUids]) {
    Future<String> signature() async {
      final SimpleSelectStatement<$VideoProgressRecordsTable, VideoProgressRow>
      q = _db.select(_t)
        ..orderBy(<OrderClauseGenerator<$VideoProgressRecordsTable>>[
          (t) => OrderingTerm(expression: t.videoUid),
          (t) => OrderingTerm(expression: t.episodeIndex),
        ]);
      if (videoUids != null) {
        q.where((t) => t.videoUid.isIn(videoUids));
      }
      final StringBuffer b = StringBuffer();
      for (final VideoProgressRow r in await q.get()) {
        b.write(
          '${r.videoUid}\u0001${r.episodeIndex}\u0001${r.positionMs}\u0001'
          '${r.positionAt}\u0001${r.playedAt}\u0001${r.durationMs}\u0001'
          '${r.completedAt}\u0001'
          '${r.completedStampAt}\u0002',
        );
      }
      return b.toString();
    }

    late final StreamController<void> controller;
    StreamSubscription<void>? sub;
    String? last;
    Future<void> chain = Future<void>.value();
    void check() {
      chain = chain
          .then((_) async {
            final String s = await signature();
            if (controller.isClosed) return;
            final String? prev = last;
            last = s;
            if (prev != null && prev != s) controller.add(null);
          })
          .catchError((Object e, StackTrace st) {
            if (!controller.isClosed) controller.addError(e, st);
          });
    }

    controller = StreamController<void>(
      onListen: () {
        check();
        sub = _db
            .tableUpdates(TableUpdateQuery.onTable(_t))
            .listen((_) => check());
      },
      onCancel: () async {
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  // ── 播放写入 ─────────────────────────────────────────────────────────

  /// 播放器的断点写入（每秒一拍 / 退出 flush）。门槛按 [source]
  /// （[ProgressPolicy]）；戳与播放时刻都 = 现在。[durationMs] 是播放器此刻知道的片长（文件事实，
  /// 变了才写）。同一条目的写入合并：在途时新值只顶替待写值，一个事务落位置 + 片长，
  /// 表级通知一次。返回这一拍落库的戳：调用方把同一拍上报给对端时用它，本机断点与上报
  /// 的戳一致。没落库的一拍返回 null——被门槛挡下，或在途期间被后一拍顶替（顶替它的那
  /// 一拍自己落库、自己返回戳并上报，不会把从没落库的 (位置, 戳) 报给对端）。
  Future<int?> record(
    VideoProgressKey key,
    int positionMs, {
    required VideoProgressSource source,
    int? durationMs,
  }) {
    final int clamped = positionMs < 0 ? 0 : positionMs;
    if (!ProgressPolicy.of(source).accepts(clamped)) {
      return Future<int?>.value();
    }
    final _PendingWrite write = _PendingWrite(
      positionMs: clamped,
      at: _clock(),
      durationMs: durationMs != null && durationMs > 0 ? durationMs : null,
    );
    _pending[key]?.superseded = true;
    _pending[key] = write;
    return _drain(key).then((_) => write.superseded ? null : write.at);
  }

  /// 等 [key]（不给则全部条目）在途与待写的播放写入落库。
  Future<void> flush([VideoProgressKey? key]) async {
    if (key != null) {
      await _drain(key);
      return;
    }
    await Future.wait<void>(<Future<void>>[
      for (final VideoProgressKey k in <VideoProgressKey>{
        ..._pending.keys,
        ..._inFlight.keys,
      })
        _drain(k),
    ]);
  }

  Future<void> _drain(VideoProgressKey key) {
    final Future<void>? running = _inFlight[key];
    if (running != null) return running.then((_) => _drain(key));
    final _PendingWrite? next = _pending.remove(key);
    if (next == null) return Future<void>.value();
    final Future<void> write = _writePlayback(key, next).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = write;
    return write.then((_) => _drain(key));
  }

  Future<void> _writePlayback(VideoProgressKey key, _PendingWrite w) =>
      _db.transaction(() async {
        final VideoProgressRow? held = await _row(key);
        await _upsert(
          key,
          VideoProgressRecordsCompanion(
            positionMs: Value<int>(w.positionMs),
            positionAt: Value<int>(w.at),
            playedAt: Value<int?>(w.at),
            durationMs: w.durationMs == null || held?.durationMs == w.durationMs
                ? const Value<int?>.absent()
                : Value<int?>(w.durationMs),
          ),
        );
      });

  /// 直播频道播出来了：只记「最近看过」的时刻，不记断点——直播没有可续的位置。旧版本
  /// 按窗口时长误记过的断点顺带归零并盖新戳（不盖戳会被对端的旧断点盖回来）；本来就
  /// 没有断点的不动戳。
  Future<void> recordLivePlay(VideoProgressKey key) =>
      _db.transaction(() async {
        final VideoProgressRow? held = await _row(key);
        final int now = _clock();
        final bool stale = (held?.positionMs ?? 0) > 0;
        await _upsert(
          key,
          VideoProgressRecordsCompanion(
            playedAt: Value<int?>(now),
            positionMs: stale ? const Value<int>(0) : const Value<int>.absent(),
            positionAt: stale ? Value<int>(now) : const Value<int>.absent(),
          ),
        );
      });

  /// 第一次看完（播放到片尾区）：未看完时记下看完时刻并盖戳；已看完的不动（重看不
  /// 覆盖原完成时刻）。
  Future<void> markCompleted(String videoUid, {int? at}) =>
      _db.transaction(() async {
        final VideoProgressKey key = VideoProgressKey(videoUid);
        final VideoProgressRow? held = await _row(key);
        if (held?.completedAt != null) return;
        final int now = at ?? _clock();
        await _upsert(
          key,
          VideoProgressRecordsCompanion(
            completedAt: Value<int?>(now),
            completedStampAt: Value<int>(now),
          ),
        );
      });

  /// 一个「在 [at] 时刻播放留下的断点」的直写：原盘导入、对端 / 媒体服务器的断点落地
  /// （[at] 是断点留下的那个时刻，不是现在——传 now 会把对方三天前看的冒充成本机刚看
  /// 的，钉死合集续播锚点，BUG-1542）。戳与播放时刻都 = [at]；[at] 为 0（时刻未知）时
  /// 不留播放时刻。
  Future<void> putPosition(
    VideoProgressKey key, {
    required int positionMs,
    required int at,
  }) => _upsert(
    key,
    VideoProgressRecordsCompanion(
      positionMs: Value<int>(positionMs < 0 ? 0 : positionMs),
      positionAt: Value<int>(at < 0 ? 0 : at),
      playedAt: Value<int?>(at > 0 ? at : null),
    ),
  );

  /// 库改形（原盘整卷 ↔ 分集互转）时直写看完时刻，不改它的戳：这不是一次看完 /
  /// 取消看完，只是同一份事实换了归属行。
  Future<void> reshapeCompletedAt(String videoUid, int? completedAt) => _upsert(
    VideoProgressKey(videoUid),
    VideoProgressRecordsCompanion(completedAt: Value<int?>(completedAt)),
  );

  // ── 同步落地 ─────────────────────────────────────────────────────────

  /// 带前置条件的落地：仅当 [key] 的断点戳仍是判定时读到的 [expectedAt] 才写
  /// [next]（读与写同一事务，BUG-3537）。返回是否写了。
  Future<bool> putPositionIfStampUnchanged(
    VideoProgressKey key, {
    required VideoPositionStamp next,
    required int expectedAt,
  }) => _db.transaction(() async {
    final VideoProgressRow? held = await _row(key);
    if ((held?.positionAt ?? 0) != expectedAt) return false;
    await putPosition(key, positionMs: next.positionMs, at: next.updatedAtMs);
    return true;
  });

  /// 只把断点的 LWW 戳从 [expectedAt] 改成 [newAt]（位置与播放时刻不动），断点戳已不是
  /// [expectedAt] 就不写（读与写同一事务，BUG-3537）。互联上报后对齐 host 写后的戳
  /// 用：抬戳不是一次观看，不能动播放时刻（BUG-1542）。返回是否写了。
  Future<bool> restampPositionIfUnchanged(
    VideoProgressKey key, {
    required int expectedAt,
    required int newAt,
  }) => _db.transaction(() async {
    final VideoProgressRow? held = await _row(key);
    if ((held?.positionAt ?? 0) != expectedAt) return false;
    await _upsert(
      key,
      VideoProgressRecordsCompanion(
        positionAt: Value<int>(newAt < 0 ? 0 : newAt),
      ),
    );
    return true;
  });

  /// 记录 [key] 的已知片长（毫秒，只补不覆盖已有片长）：同集换身份迁移用。
  Future<void> preserveDuration(VideoProgressKey key, int durationMs) {
    if (durationMs <= 0) return Future<void>.value();
    return _db.transaction(() async {
      final VideoProgressRow? held = await _row(key);
      if (held?.durationMs != null && held!.durationMs! > 0) return;
      await _upsert(
        key,
        VideoProgressRecordsCompanion(durationMs: Value<int?>(durationMs)),
      );
    });
  }

  /// 本机另一条进度（同一视频换了行：重复行合并）按断点 LWW 并进 [key]：[source] 的
  /// 断点胜出（严格较新；平局取较大位置）就连同它的播放时刻一起落——那是本机自己的
  /// 观看历史，播放时刻原样带过来，不拿戳冒充。
  Future<void> mergeFrom(VideoProgressKey key, VideoProgress source) =>
      _db.transaction(() async {
        final VideoProgress held = await read(key);
        final int now = _clock();
        final VideoPositionStamp winner = newestVideoPosition(
          held.position,
          source.position,
          nowMs: now,
        );
        // 胜者带的是可信戳：本方已存毒戳时胜者与已存行只差戳（落成 0），照样写下去自愈。
        if (winner == held.position) return;
        // 胜者的戳不是本方的可信戳 = [source] 严格较新（平局时胜者保留本方的戳，只换
        // 位置）。由唯一规则的结果推出，不在这里另比一次戳。
        final bool sourceNewer =
            winner.updatedAtMs !=
            trustedStoredSyncStamp(held.positionAt, nowMs: now);
        await _upsert(
          key,
          VideoProgressRecordsCompanion(
            positionMs: Value<int>(winner.positionMs),
            positionAt: Value<int>(winner.updatedAtMs),
            playedAt: sourceNewer
                ? Value<int?>(source.playedAt)
                : const Value<int?>.absent(),
          ),
        );
      });

  /// 对端的断点按 LWW 落到本机：胜者由位置 LWW 的唯一定义 [newestVideoPosition] 定（两侧
  /// 毒戳按 0、严格较新者胜、平局取较大位置，BUG-3367）。返回落地后的值。
  ///
  /// 对端严格较新：连同播放时刻按它的戳落（[putPosition]；胜者的戳是可信戳，已在未来
  /// 余量内）。平局换成较远的位置、或本机已存毒戳被换成可信戳：只改断点与戳，不动播放
  /// 时刻——那不是一次新的观看。
  Future<VideoPositionStamp> mergePosition(
    VideoProgressKey key,
    VideoPositionStamp incoming,
  ) => _db.transaction(() async {
    final VideoProgress held = await read(key);
    final int now = _clock();
    final VideoPositionStamp winner = newestVideoPosition(
      held.position,
      incoming,
      nowMs: now,
    );
    if (winner == held.position) return held.position;
    if (winner.updatedAtMs !=
        trustedStoredSyncStamp(held.positionAt, nowMs: now)) {
      await putPosition(
        key,
        positionMs: winner.positionMs,
        at: winner.updatedAtMs,
      );
    } else {
      await _upsert(
        key,
        VideoProgressRecordsCompanion(
          positionMs: Value<int>(winner.positionMs < 0 ? 0 : winner.positionMs),
          positionAt: Value<int>(winner.updatedAtMs),
        ),
      );
    }
    return winner;
  });

  /// 对端的看完标记按戳落地：[stampAt] 严格较新才写（含显式取消：[completedAt] 为
  /// null），判定与落地戳经 [syncStampToLand]。返回是否写了。
  Future<bool> mergeCompleted(
    String videoUid, {
    required int? completedAt,
    required int stampAt,
  }) => _db.transaction(() async {
    final VideoProgressKey key = VideoProgressKey(videoUid);
    final VideoProgressRow? held = await _row(key);
    final int? landed = syncStampToLand(
      stampAt,
      held?.completedStampAt ?? 0,
      nowMs: _clock(),
    );
    if (landed == null) return false;
    await _upsert(
      key,
      VideoProgressRecordsCompanion(
        completedAt: Value<int?>(
          completedAt != null && completedAt > 0 ? completedAt : null,
        ),
        completedStampAt: Value<int>(landed),
      ),
    );
    return true;
  });

  /// 远端条目落成本机行（下载 / 整盘认领）时接上 host 下发的看完标记：[markedAt] 是
  /// host 的标记戳（旧 host 不带时按看完时刻当戳），按 [mergeCompleted] 的戳规则落地。
  Future<void> adoptRemoteCompleted(
    String videoUid, {
    required int? completedAt,
    required int markedAt,
  }) async {
    final int stamp = markedAt > 0 ? markedAt : (completedAt ?? 0);
    if (stamp <= 0) return;
    await mergeCompleted(videoUid, completedAt: completedAt, stampAt: stamp);
  }

  // ── 用户操作 ─────────────────────────────────────────────────────────

  /// 手动「标记已看 / 未看」（视频库卡菜单、合集详情页、CLI / AI 操作共用的唯一写入
  /// 口）：看完标记按 [watched] 写（已看过的再标已看保留原完成时刻），断点归零；两者都
  /// 盖戳 = 现在，同步时作为一次本机写入推给对端，对端的旧值不会被灌回来。播放时刻
  /// 不动：标记不是一次观看，「最近播放的是这一集」仍成立——标记正在看的一集已看后，
  /// 合集续播锚点还在它身上、推进到下一集（BUG-1542）。
  ///
  /// 断点必须一起收：已打勾但断点停在中途会被判成「重看到一半」，「下一集」不推进。
  /// 返回写前状态（撤销用，[restoreWatchState]）与看完标记真变了的条数。
  Future<({int changed, List<VideoWatchState> before})> setWatched(
    List<String> videoUids, {
    required bool watched,
    int? at,
  }) {
    if (videoUids.isEmpty) {
      return Future<({int changed, List<VideoWatchState> before})>.value((
        changed: 0,
        before: const <VideoWatchState>[],
      ));
    }
    final int now = at ?? _clock();
    return _db.transaction(() async {
      int changed = 0;
      final List<VideoWatchState> before = <VideoWatchState>[];
      for (final String uid in videoUids.toSet()) {
        final VideoProgressKey key = VideoProgressKey(uid);
        final VideoProgressRow? held = await _row(key);
        before.add((
          videoUid: uid,
          completedAt: held?.completedAt,
          positionMs: held?.positionMs ?? 0,
        ));
        final int? completedAt = watched ? (held?.completedAt ?? now) : null;
        if (completedAt != held?.completedAt) changed++;
        await _upsert(
          key,
          VideoProgressRecordsCompanion(
            positionMs: const Value<int>(0),
            positionAt: Value<int>(now),
            completedAt: Value<int?>(completedAt),
            completedStampAt: Value<int>(now),
          ),
        );
      }
      return (changed: changed, before: before);
    });
  }

  /// 原样恢复一条的「看完标记 + 断点」（撤销 [setWatched]）。恢复本身是一次新的本机
  /// 写入，戳 = 现在；播放时刻 [setWatched] 没动，这里也不动。
  Future<void> restoreWatchState(VideoWatchState state, {int? at}) {
    final int now = at ?? _clock();
    return _upsert(
      VideoProgressKey(state.videoUid),
      VideoProgressRecordsCompanion(
        positionMs: Value<int>(state.positionMs),
        positionAt: Value<int>(now),
        completedAt: Value<int?>(state.completedAt),
        completedStampAt: Value<int>(now),
      ),
    );
  }

  /// 清除观看进度（卡菜单「清除观看进度」）：断点归零、看完标记与播放时刻清掉（三者
  /// 合起来才是「这一集有没有看过的痕迹」，只清位置会让合集续播锚点照样钉在这一集，
  /// BUG-1542），戳都 = 现在——同步时这是一次本机写入，对端的旧进度不会被灌回来。片长
  /// 是文件事实，保留。
  /// 只动整条视频（集号 0）；不动观看时长统计（那是「看了多久」的历史，不是进度）。
  Future<void> clear(String videoUid, {int? at}) {
    final int now = at ?? _clock();
    return _upsert(
      VideoProgressKey(videoUid),
      VideoProgressRecordsCompanion(
        positionMs: const Value<int>(0),
        positionAt: Value<int>(now),
        playedAt: const Value<int?>(null),
        completedAt: const Value<int?>(null),
        completedStampAt: Value<int>(now),
      ),
    );
  }

  // ── 内部 ─────────────────────────────────────────────────────────────

  Future<VideoProgressRow?> _row(VideoProgressKey key) =>
      (_db.select(_t)..where(
            (t) =>
                t.videoUid.equals(key.videoUid) &
                t.episodeIndex.equals(key.episodeIndex),
          ))
          .getSingleOrNull();

  /// 只写 [values] 里给出的列；没有行时以零值为底插入。
  Future<void> _upsert(
    VideoProgressKey key,
    VideoProgressRecordsCompanion values,
  ) => _db
      .into(_t)
      .insert(
        values.copyWith(
          videoUid: Value<String>(key.videoUid),
          episodeIndex: Value<int>(key.episodeIndex),
        ),
        onConflict: DoUpdate(
          (_) => values,
          target: <Column<Object>>[_t.videoUid, _t.episodeIndex],
        ),
      );
}

/// 两份带戳断点取较新：[a] 是本方（平局保留它的位置），[b] 为 null 时就是 [a]。规则不在
/// 这里写——委托位置 LWW 的唯一定义 [resolvePositionLww]（两侧按可信戳比较、毒戳按 0；
/// 严格较新者胜，平局取较大位置；胜者带可信戳），续播、清单卡片、落地与合并因此永远给出
/// 同一个胜者。[nowMs] 是判定毒戳的此刻。
VideoPositionStamp newestVideoPosition(
  VideoPositionStamp a,
  VideoPositionStamp? b, {
  required int nowMs,
}) => b == null
    ? a
    : resolvePositionLww(
        localPositionMs: a.positionMs,
        localUpdatedAtMs: a.updatedAtMs,
        remotePositionMs: b.positionMs,
        remoteUpdatedAtMs: b.updatedAtMs,
        nowMs: nowMs,
      );

final class _PendingWrite {
  _PendingWrite({
    required this.positionMs,
    required this.at,
    required this.durationMs,
  });

  final int positionMs;
  final int at;
  final int? durationMs;

  /// 还在待写时被同一条目的后一拍顶替：这一拍不会落库。
  bool superseded = false;
}
