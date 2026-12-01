import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi/src/media/video/video_episode_start_policy.dart';
import 'package:fushi/src/sync/interconnect_register_remote.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

/// 一条播放位置：毫秒位置 + 最后更新时刻（epoch 毫秒，0 = 无记录 / 旧数据）。
typedef PlaybackPosition = ({int positionMs, int updatedAtMs});

/// 本机记下的远端视频断点（`video_remote_position_*` 位置 + `_at_` 时间戳键对），
/// **直接读库**。[episodeIndex] 的键规则见 [videoRemotePositionEpisodePrefKey]。
///
/// 这对键有多个写者：播放页（经 `PreferencesRepository.setPref`，库 + 内存缓存）、
/// 互联 sweep 与冲突弹窗（`_PlaybackPositionLocal._writeLocal`，只写库）、
/// 本机作为互联 host 收到的对端 PUT（引擎层，只写库）。库是唯一真相源；读
/// `PreferencesRepository` 的内存缓存会拿到本机上次自己写的旧断点（BUG-4304）。
/// sweep 与播放页开播都从这里读，两处口径不会漂移。
Future<PlaybackPosition> readLocalRemoteVideoPosition(
  FushiDatabase db,
  String uid, {
  int episodeIndex = 0,
}) async => (
  positionMs: await db.getPrefTyped<int>(
    videoRemotePositionEpisodePrefKey(uid, episodeIndex),
    0,
  ),
  updatedAtMs: await db.getPrefTyped<int>(
    videoRemotePositionEpisodeAtPrefKey(uid, episodeIndex),
    0,
  ),
);

/// [readLocalRemoteVideoPosition] 的批量版：从一次读齐的 `video_remote_position_*`
/// 偏好快照（[FushiDatabase.getPrefsByPrefix]）里取 [uid] 的本机断点，解码与
/// [FushiDatabase.getPrefTyped] 同口径。列表展示一次给几十上百条远端条目用，
/// 免逐条两次查询（BUG-4303）。
PlaybackPosition localRemoteVideoPositionFromPrefs(
  Map<String, String> prefs,
  String uid, {
  int episodeIndex = 0,
}) {
  int readInt(String key) {
    final String? raw = prefs[key];
    return raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
  }

  return (
    positionMs: readInt(videoRemotePositionEpisodePrefKey(uid, episodeIndex)),
    updatedAtMs: readInt(
      videoRemotePositionEpisodeAtPrefKey(uid, episodeIndex),
    ),
  );
}

/// 互联播放位置的两类条目（BUG-3367）。
enum PlaybackPositionKind { video, audiobook }

/// 一条播放位置的资源键（[syncResourceLocks]）。同一条目的「读基线 / 本端 → 判定
/// → 写 host / 本端 → 记基线」必须原子：sweep、播放页实时上报、冲突弹窗与对比弹窗
/// 各拿各的旧判定交错落地，基线会被旧判定改写（BUG-4432）。
///
/// 加锁顺序在「整轮 → 通道 → 书」之后：持有它的一方不再等任何别的资源。
String syncPlaybackPositionResource(PlaybackPositionKind kind, String key) =>
    'position:${kind.name}:$key';

/// 互联视频播放位置基线在 `sync_baselines` 里的 dimension（BUG-3367）。值 = 上次
/// 两端达成一致的位置（毫秒）；assetKey = 视频 uid。与书籍的 `progress_live`
/// 同表不同维度。
const String kInterconnectVideoPositionDimension = 'video_position_live';

/// 互联有声书播放位置基线的 dimension（BUG-3367）。assetKey = 有声书 identity
/// （srt-backed = bookKey；纯 SRT = uid，见 [RemoteAudiobookInfo.identity]）。
const String kInterconnectAudiobookPositionDimension =
    'audiobook_position_live';

/// [dimension] 对应的播放位置种类；不是播放位置维度返回 null。
PlaybackPositionKind? playbackPositionKindOfDimension(String dimension) =>
    switch (dimension) {
      kInterconnectVideoPositionDimension => PlaybackPositionKind.video,
      kInterconnectAudiobookPositionDimension => PlaybackPositionKind.audiobook,
      _ => null,
    };

/// 互联播放位置（视频 / 有声书）的三方同步（BUG-3367）：[RegisterSyncKernel] 在播放位置
/// 上的适配。sweep（`SyncOrchestrator`）、播放页开播与实时上报、冲突弹窗
/// （`PlaybackPositionConflictDialog`）共用同一份判定 / 推送 / 落地 / 记基线，几处口径
/// 不会漂移；与书进度（`InterconnectBookProgressSync`）也是同一个内核。这里只写播放位置
/// 特有的 IO：本端是位置 / 时间戳 pref 键对（书架视频另有 `VideoBooks.lastPositionMs`），
/// 远端是 host 的视频 / 有声书位置 live 端点。
///
/// 抬戳只写本端的时间戳 pref——**不**写 `VideoBooks.lastPlayedAt`：那一列是「这一集是
/// 什么时候看的」，抬戳不是一次观看，写进去会污染合集续播锚点（BUG-1542）。
///
/// 基线按 host 分槽（BUG-4434）：一个实例一生只绑一台 host（[bind]）；sweep 每轮、弹窗
/// 每次加载各建新实例。
final class InterconnectPlaybackPositionSync
    extends RegisterSyncKernel<String, PlaybackPosition, int> {
  InterconnectPlaybackPositionSync({
    required FushiDatabase db,
    required InterconnectSyncBackend backend,
    required PlaybackPositionKind kind,
  }) : this._(
         db,
         kind,
         _PlaybackPositionRemote(db: db, backend: backend, kind: kind),
       );

  InterconnectPlaybackPositionSync._(
    FushiDatabase db,
    this.kind,
    _PlaybackPositionRemote remote,
  ) : _remote = remote,
      super(
        db: db,
        semantics: kPlaybackPositionRegister,
        local: _PlaybackPositionLocal(db, kind),
        remote: remote,
      );

  /// 条目种类。
  final PlaybackPositionKind kind;
  final _PlaybackPositionRemote _remote;

  /// 本种类基线的**逻辑** dimension（冲突上报 / 裁决簿用；落库用 [bind] 后的存储
  /// 维度）。
  String get dimension => playbackPositionDimensionOf(kind);

  /// 绑定的 host（[bind] 之前为 null）。
  InterconnectHostPin? get pin => _remote.pin;

  /// 从整表偏好快照读本端位置（与本端读同口径，零 SQL）。
  ///
  /// [prefs] 是 sweep 开头一次读齐的 `preferences`（[FushiDatabase.getAllPrefs]）；
  /// [rowPositionMs] 是视频的 `VideoBooks.lastPositionMs`（无行 = null，有声书忽略）。
  /// 只用于 sweep 的「已收敛则跳过」判定（[isSettled]）；需要落地时一律重读本端。
  PlaybackPosition localPositionFromPrefs(
    String key, {
    required Map<String, String> prefs,
    int? rowPositionMs,
  }) {
    int readInt(String prefKey) {
      final String? raw = prefs[prefKey];
      return raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
    }

    switch (kind) {
      case PlaybackPositionKind.video:
        // 与本端读 / 播放页开播同一份键对解码（BUG-4304）。
        final PlaybackPosition prefsPosition =
            localRemoteVideoPositionFromPrefs(prefs, key);
        return (
          positionMs: rowPositionMs ?? prefsPosition.positionMs,
          updatedAtMs: prefsPosition.updatedAtMs,
        );
      case PlaybackPositionKind.audiobook:
        return (
          positionMs: readInt(audiobookPositionPrefKey(key)),
          updatedAtMs: readInt(audiobookPositionAtPrefKey(key)),
        );
    }
  }

  /// [loadBaselineSnapshot] 的不等待版：会话已选定 host 才读，否则返回 null、不触发
  /// 选路（库页卡片用，见 [displayPosition]）。
  Future<RegisterBaselineSnapshot?> loadBaselineSnapshotIfResolved() async {
    if (!_remote.backend.sessionResolved) return null;
    return loadBaselineSnapshot();
  }

  /// 库页卡片上 [key] 这条该显示哪一端的位置：开播会从哪一端起播就显示哪一端
  /// （BUG-4436）。与开播（[InterconnectRemotePlaybackSession.startPositionFor]）同
  /// 一份三方判定：host 单边前进 → host 值；本端单边前进 → 本端值；冲突（待弹窗裁决）
  /// → 本端值，因为开播也从本端起；两端位置相同 → 时间戳较新的那份（位置一样，戳只
  /// 影响「最近观看」排序）。
  ///
  /// 只读：不提升 pending、不写基线。[remote] 是清单带回的 host 值（可能是几分钟前
  /// 的快照）；开播时现读 host，host 在这期间变了两者才会不同。
  static PlaybackPosition displayPosition({
    required String key,
    required PlaybackPosition local,
    required PlaybackPosition remote,
    required RegisterBaselineSnapshot snapshot,
  }) {
    final RegisterSyncAction action = decideRegisterThreeWay(
      kPlaybackPositionRegister,
      local: local,
      remote: remote,
      base: effectiveRegisterBaseline(
        kPlaybackPositionRegister,
        base: snapshot.baselines[key],
        pending: snapshot.pending[key],
        remote: remote,
      ),
    );
    return switch (action) {
      RegisterSyncAction.applyRemote => remote,
      RegisterSyncAction.pushLocal || RegisterSyncAction.conflict => local,
      RegisterSyncAction.synced =>
        remote.updatedAtMs > local.updatedAtMs ? remote : local,
    };
  }

  /// [RegisterSyncKernel.reportLive] 在该条目的 [syncPlaybackPositionResource] 锁里跑
  /// （BUG-4432）：锁罩住网络往返，host 上的写入顺序与基线的写入顺序一致——否则先确认
  /// 的写可能后记基线，把基线倒退；sweep / 弹窗也不会拿各自的旧判定与它交错落地。
  /// 播放页的每秒上报经 [LivePositionReporter] 合并，积压不超过每条一个在途 + 一个待发。
  Future<({LiveReportResult result, int? baseline})> reportLiveLocked(
    String key,
    PlaybackPosition live,
  ) => syncResourceLocks.withResources(<String>{
    syncPlaybackPositionResource(kind, key),
  }, () => reportLive(key, live));
}

/// [kind] 的基线逻辑维度（冻结键）。
String playbackPositionDimensionOf(PlaybackPositionKind kind) => switch (kind) {
  PlaybackPositionKind.video => kInterconnectVideoPositionDimension,
  PlaybackPositionKind.audiobook => kInterconnectAudiobookPositionDimension,
};

/// 播放位置的远端：host 的视频 / 有声书位置 live 端点（钉住绑定的 host）。
final class _PlaybackPositionRemote
    extends InterconnectRegisterRemote<String, PlaybackPosition, int> {
  _PlaybackPositionRemote({
    required super.db,
    required super.backend,
    required this.kind,
  }) : super(
         logicalDimension: playbackPositionDimensionOf(kind),
         // 「已发出、尚未确认」推送位置的逻辑 dimension（BUG-3528）。
         logicalPendingDimension:
             '${playbackPositionDimensionOf(kind)}_pending',
       );

  final PlaybackPositionKind kind;

  @override
  Future<PlaybackPosition> read(String key) => switch (kind) {
    PlaybackPositionKind.video => backend.getLiveVideoPosition(key, pin: pin),
    PlaybackPositionKind.audiobook => backend.getLiveAudiobookPosition(
      key,
      pin: pin,
    ),
  };

  @override
  Future<LivePositionPush> write(
    String key,
    PlaybackPosition value, {
    required List<int> expected,
  }) => switch (kind) {
    PlaybackPositionKind.video => backend.putLiveVideoPosition(
      key,
      value.positionMs,
      value.updatedAtMs,
      expectedPositionsMs: expected,
      pin: pin,
    ),
    PlaybackPositionKind.audiobook => backend.putLiveAudiobookPosition(
      key,
      value.positionMs,
      value.updatedAtMs,
      expectedPositionsMs: expected,
      pin: pin,
    ),
  };
}

/// 播放位置的本端。视频：书架视频的位置在 `VideoBooks.lastPositionMs`，流式视频的位置
/// 在 `video_remote_position_<uid>` pref，时间戳统一取 `_at_` pref；有声书：
/// `audiobook_pos_<identity>` + `_at_` pref。比较后写入以时间戳 pref 为准
/// （[FushiDatabase.runIfIntPrefUnchanged]，重读与写入同一事务，BUG-3537）。
final class _PlaybackPositionLocal
    implements RegisterLocalStore<String, PlaybackPosition> {
  const _PlaybackPositionLocal(this._db, this._kind);

  final FushiDatabase _db;
  final PlaybackPositionKind _kind;

  @override
  String assetKeyOf(String key) => key;

  @override
  Future<PlaybackPosition> read(String key) async {
    switch (_kind) {
      case PlaybackPositionKind.video:
        final VideoBookRow? row = await _db.getVideoBookByBookUid(key);
        final PlaybackPosition prefs = await readLocalRemoteVideoPosition(
          _db,
          key,
        );
        return (
          positionMs: row?.lastPositionMs ?? prefs.positionMs,
          updatedAtMs: prefs.updatedAtMs,
        );
      case PlaybackPositionKind.audiobook:
        return (
          positionMs: await _db.getPrefTyped<int>(
            audiobookPositionPrefKey(key),
            0,
          ),
          updatedAtMs: await _db.getPrefTyped<int>(
            audiobookPositionAtPrefKey(key),
            0,
          ),
        );
    }
  }

  String _atPrefKey(String key) => switch (_kind) {
    PlaybackPositionKind.video => videoRemotePositionAtPrefKey(key),
    PlaybackPositionKind.audiobook => audiobookPositionAtPrefKey(key),
  };

  @override
  Future<bool> landIfUnchanged(
    String key,
    PlaybackPosition value, {
    required PlaybackPosition expected,
  }) => _db.runIfIntPrefUnchanged(
    stampKey: _atPrefKey(key),
    expectedStamp: expected.updatedAtMs,
    write: () => _writeLocal(key, value),
  );

  /// 只写时间戳 pref（见类头 BUG-1542）。
  @override
  Future<void> restampIfUnchanged(
    String key,
    PlaybackPosition landed, {
    required PlaybackPosition expected,
  }) => _db.runIfIntPrefUnchanged(
    stampKey: _atPrefKey(key),
    expectedStamp: expected.updatedAtMs,
    write: () => _db.setPrefTyped<int>(_atPrefKey(key), landed.updatedAtMs),
  );

  /// 把对端位置落到本端。视频写回 pref 键对，并**仅当本地有 VideoBooks 行时**
  /// 写穿 `lastPositionMs`（流式视频不强建行污染书架）；`playedAt` 用**对端的**
  /// 时刻而不是 now（BUG-1542）。
  Future<void> _writeLocal(String key, PlaybackPosition p) async {
    switch (_kind) {
      case PlaybackPositionKind.video:
        await _db.setPrefTyped<int>(
          videoRemotePositionPrefKey(key),
          p.positionMs,
        );
        await _db.setPrefTyped<int>(
          videoRemotePositionAtPrefKey(key),
          p.updatedAtMs,
        );
        if (await _db.getVideoBookByBookUid(key) != null) {
          await _db.updateVideoBookPosition(
            key,
            p.positionMs,
            playedAt: p.updatedAtMs,
          );
        }
      case PlaybackPositionKind.audiobook:
        await _db.setPrefTyped<int>(
          audiobookPositionPrefKey(key),
          p.positionMs,
        );
        await _db.setPrefTyped<int>(
          audiobookPositionAtPrefKey(key),
          p.updatedAtMs,
        );
    }
  }
}

/// 播放页的 live 位置上报（BUG-4432）：按条目 single-flight，任意时刻每条最多一个
/// 在途 + 一个待发（只留最新值）。
///
/// 播放页每秒节流一次上报；每次上报都要拿条目锁并走网络往返（旧 host 还多两个
/// GET），慢网下独立发出的上报会排成长队、按旧值逐个打到 host。这里把同一条目的
/// 上报合并：在途时新值只顶替待发槽，在途结束后发待发槽里最新的那一个。
///
/// host 已被别的设备改写（[LiveReportResult.held]）时记下当时的基线：之后的上报先
/// 核对会话仍连着绑定的 host（不发请求），再读一次本地基线，没变（冲突尚未裁决）就
/// 不发网络请求——否则冲突期间每秒一个注定被拒的 PUT；sweep 或弹窗裁决后基线变了，
/// 自动恢复上报；会话换了 host 则换绑、作废 held。
class LivePositionReporter {
  LivePositionReporter({
    required FushiDatabase db,
    required this.backend,
    required PlaybackPositionKind kind,
  }) : _db = db,
       _kind = kind,
       _sync = InterconnectPlaybackPositionSync(
         db: db,
         backend: backend,
         kind: kind,
       );

  /// 上报目标；播放页换了远端客户端就换一个上报器。
  final InterconnectSyncBackend backend;
  final FushiDatabase _db;
  final PlaybackPositionKind _kind;

  /// 绑在某一台 host 上的同步实例（BUG-4434）；会话换了 host 时换新实例。
  InterconnectPlaybackPositionSync _sync;

  /// 有上报在途的条目。
  final Set<String> _inFlight = <String>{};

  /// 条目 → 待发的最新值与它的完成信号。
  final Map<String, ({PlaybackPosition live, Completer<void> done})> _pending =
      <String, ({PlaybackPosition live, Completer<void> done})>{};

  /// 条目 → 被 host 拒绝（held）时的基线（可为 null）。
  final Map<String, int?> _held = <String, int?>{};

  bool _closed = false;

  /// 提交一次上报；返回的 Future 在这一值发送完成、或被更新的值顶替时完成。不抛
  /// （错误 debugPrint）。[close] 之后的上报直接丢弃。
  Future<void> report(String key, PlaybackPosition live) {
    if (_closed) return Future<void>.value();
    final Completer<void> done = Completer<void>();
    if (_inFlight.contains(key)) {
      _pending.remove(key)?.done.complete();
      _pending[key] = (live: live, done: done);
      return done.future;
    }
    _inFlight.add(key);
    unawaited(_drain(key, live, done));
    return done.future;
  }

  /// 不再接受新上报；待发槽里的最后一个值仍会发出（最多一次请求），保住退出时的
  /// 断点接力（BUG-3367）。
  void close() => _closed = true;

  Future<void> _drain(
    String key,
    PlaybackPosition first,
    Completer<void> firstDone,
  ) async {
    PlaybackPosition live = first;
    Completer<void> done = firstDone;
    while (true) {
      await _send(key, live);
      done.complete();
      final ({PlaybackPosition live, Completer<void> done})? next = _pending
          .remove(key);
      if (next == null) break;
      live = next.live;
      done = next.done;
    }
    _inFlight.remove(key);
  }

  Future<void> _send(String key, PlaybackPosition live) async {
    final InterconnectPlaybackPositionSync bound = _sync;
    try {
      await _sendWith(bound, key, live);
    } on InterconnectHostChangedException {
      // 会话换了 host（BUG-4434）：抛出点在发请求之前，这个值没到任何 host。换一个
      // 绑到新 host 的实例，按新 host 的基线把这个值重新判定一次。
      _rebind(bound);
      try {
        await _sendWith(_sync, key, live);
      } catch (e) {
        debugPrint('[sync] live position report "$key" failed: $e');
      }
    } catch (e) {
      debugPrint('[sync] live position report "$key" failed: $e');
    }
  }

  /// [bound] 绑的 host 已不是会话所连的 host（BUG-4434）：换一个新实例（下次用到时
  /// 绑到新 host）。held 记的是旧 host 的基线，一并作废。
  void _rebind(InterconnectPlaybackPositionSync bound) {
    if (!identical(_sync, bound)) return;
    _sync = InterconnectPlaybackPositionSync(
      db: _db,
      backend: backend,
      kind: _kind,
    );
    _held.clear();
  }

  Future<void> _sendWith(
    InterconnectPlaybackPositionSync sync,
    String key,
    PlaybackPosition live,
  ) async {
    if (_held.containsKey(key)) {
      // held 时不发请求，所以要主动核对会话还在不在绑定的 host 上（评审 compat-3）：
      // 换了 host 就在这里抛 [InterconnectHostChangedException]，[_send] 换绑到新
      // host、作废旧 host 的 held，按新 host 的基线重新判定这个值。
      await sync.verifyBoundHost();
      if (await sync.baseline(key) == _held[key]) return;
      _held.remove(key);
    }
    final ({LiveReportResult result, int? baseline}) r = await sync
        .reportLiveLocked(key, live);
    if (r.result == LiveReportResult.held) {
      _held[key] = r.baseline;
    }
  }
}

/// 互联远端视频这一集的开播位置是否经 [InterconnectRemotePlaybackSession.startPositionFor]
/// 走三方判定（BUG-4436；播放页只在互联客户端上调它）。纯函数。
///
/// - [episodeIndex] > 0（host-playlist 非首集）：那一集的位置不在 sweep 同步的键上，
///   照用本地值；
/// - [EpisodeStartIntent.explicitCue]（换画质 / 换线路回到当前位置）：调用方给的就是
///   此刻的播放位置，不重新判定；
/// - [sourceReviewActive]（卡片回看）：不碰服务器进度（BUG-3490）。
///
/// 其余（首开、合集切成员、换集、自动连播）都判。
bool remoteEpisodeStartUsesThreeWay({
  required int episodeIndex,
  required EpisodeStartIntent intent,
  required bool sourceReviewActive,
}) =>
    episodeIndex <= 0 &&
    intent != EpisodeStartIntent.explicitCue &&
    !sourceReviewActive;

/// 一个互联远端视频播放会话（BUG-4436）：每一集载入时的开播判定 + 实时上报。
///
/// 此前播放页开播用本地 prefs 与 host 清单值做「取较新时间戳」（LWW），不读基线、
/// 不判冲突；合集切成员 / 换集只读本地 prefs。之后的实时上报把这次未经三方判定的
/// 选择当作两端一致的起点。这里让每一集载入（首开、合集切成员、单视频重载）都在
/// 该条位置锁里现读钉住的 host、跑与 sweep 同一份
/// [InterconnectPlaybackPositionSync.syncOne]，开播位置按三方结论取。
///
/// 开播与上报共用 [LivePositionReporter] 里绑定的同一个同步实例：两者落同一台 host
/// 的基线作用域，开播判成冲突时上报器据此 held（见 [startPositionFor]）。
class InterconnectRemotePlaybackSession {
  InterconnectRemotePlaybackSession({
    required FushiDatabase db,
    required this.backend,
  }) : _reporter = LivePositionReporter(
         db: db,
         backend: backend,
         kind: PlaybackPositionKind.video,
       );

  /// 会话所用的互联客户端；播放页换了远端客户端就换一个会话。
  final InterconnectSyncBackend backend;
  final LivePositionReporter _reporter;

  /// 第 [key] 条（视频 uid / 合集成员 id）载入时的开播位置。
  ///
  /// 在该条位置锁内用带 pin 的 GET 现读 host，跑 [InterconnectPlaybackPositionSync.syncOne]：
  /// - `applyRemote` 且落地 → host 位置；本端在判定后被改写（CAS 未落地）→ 重读本端；
  /// - `pushLocal` / `synced` → 本端位置；
  /// - `conflict` → 本端位置（本机断点不被播放器覆盖），并让上报器对该条 held 在当时
  ///   的基线上：本次播放不向 host 上报，冲突留给弹窗；sweep / 弹窗裁决改了基线后
  ///   上报自动恢复。
  ///
  /// 网络失败 / 会话换了 host 时才求 [fallback]（离线照常能播），之后的上报照
  /// [InterconnectPlaybackPositionSync.reportLive] 的规则走。[fallback] 惰性求值：
  /// 判定成功时不算回退值——播放页的回退值本身要读库 / 清单，不该在每次开播前白算，
  /// 更不该再问一次 host（离线时多等一轮超时）。
  Future<int> startPositionFor(
    String key, {
    required FutureOr<int> Function() fallback,
  }) async {
    final InterconnectPlaybackPositionSync sync = _reporter._sync;
    try {
      return await syncResourceLocks.withResources(<String>{
        syncPlaybackPositionResource(sync.kind, key),
      }, () => _startPositionLocked(sync, key));
    } on InterconnectHostChangedException catch (e) {
      _reporter._rebind(sync);
      debugPrint('[sync] remote playback start "$key": $e');
    } catch (e) {
      debugPrint('[sync] remote playback start "$key" failed: $e');
    }
    return await fallback();
  }

  Future<int> _startPositionLocked(
    InterconnectPlaybackPositionSync sync,
    String key,
  ) async {
    final PlaybackPosition remote = await sync.remoteValue(key);
    final RegisterSyncStep<PlaybackPosition> step = await sync.syncOne(
      key,
      remote: remote,
    );
    final int start;
    switch (step.action) {
      case RegisterSyncAction.applyRemote:
        start = step.localChanged
            ? remote.positionMs
            : (await sync.localValue(key)).positionMs;
      case RegisterSyncAction.pushLocal:
      case RegisterSyncAction.synced:
        start = step.local.positionMs;
      case RegisterSyncAction.conflict:
        _reporter._held[key] = await sync.baseline(key);
        return step.local.positionMs < 0 ? 0 : step.local.positionMs;
    }
    // 这一条已按三方结论收敛：此前（同一会话里上一次载入）的 held 作废。
    _reporter._held.remove(key);
    return start < 0 ? 0 : start;
  }

  /// 实时上报（播放页节流回调）；语义见 [LivePositionReporter.report]。
  Future<void> report(String key, PlaybackPosition live) =>
      _reporter.report(key, live);

  /// 不再接受新上报；语义见 [LivePositionReporter.close]。
  void close() => _reporter.close();
}
