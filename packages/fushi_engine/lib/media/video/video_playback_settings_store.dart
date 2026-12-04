/// 逐条视频播放设置的唯一读写口（第 3 批 F5b，设计 §3.5、§10.1 第 3 条）。
///
/// 存放在 `video_playback_settings`（每条视频一行：调轴 / 音轨 / 副字幕源 / 副字幕调轴
/// 各带 LWW 戳，外加音量 / 倍速 / 方向 / 弹幕绑定）与 `video_collection_playback_settings`
/// （系列音量 / 倍速）。取代 v182 的 `video_remote_*_` 键对、`video_volume_` /
/// `video_speed_`（含 `_collection_`）、`video_orientation::`、`video_danmaku_episode/`
/// 偏好键族（已退役，写它们抛错）。
///
/// 每个字段都带 LWW 戳，值与戳同一行、同一条语句写（[FushiDatabase.patchVideoPlaybackSettings]）：
/// 值 null 且戳 > 0 = 显式清除过，跨设备同样收敛（互联 host 的带戳四字段；全部字段随
/// 设置同步，`state_sync.dart`）。本机视频与远端视频（`RemoteVideoInfo.id`）共用一个
/// 命名空间；不随 Profile。
library;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/series_playback_prefs.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoPlaybackSyncState;

/// 逐条视频播放设置的读写（见库文档）。
final class VideoPlaybackSettingsStore {
  /// 绑定到 [_db]。
  const VideoPlaybackSettingsStore(this._db);

  final FushiDatabase _db;

  int _now() => DateTime.now().millisecondsSinceEpoch;

  /// [videoUid] 的整行；没有时 null。
  Future<VideoPlaybackSettingsRow?> row(String videoUid) =>
      _db.getVideoPlaybackSettings(videoUid);

  /// 一批视频的行（没有行的不出现）。
  Future<Map<String, VideoPlaybackSettingsRow>> rows(
    Iterable<String> videoUids,
  ) => _db.getVideoPlaybackSettingsFor(videoUids);

  /// 行里的带戳四字段（调轴 / 音轨 / 副字幕源 / 副字幕调轴）拼成同步状态；看完标记不在
  /// 这张表里，由调用方给。
  static VideoPlaybackSyncState stampedOf(
    VideoPlaybackSettingsRow? row, {
    int? completedAt,
    int completedMarkedAt = 0,
  }) => VideoPlaybackSyncState(
    delayMs: row?.delayMs ?? 0,
    delayAt: row?.delayAt ?? 0,
    audioTrackId: row?.audioTrackId,
    audioTrackAt: row?.audioTrackAt ?? 0,
    secondarySubtitleSource: _localSecondary(row),
    // 读不出 / 本机解析不了的副字幕文件不带戳：发出去的「null + 戳」会被对端当成显式清除。
    secondarySubtitleAt: _secondaryUnresolvable(row)
        ? 0
        : row?.secondarySubtitleAt ?? 0,
    secondaryDelayMs: row?.secondaryDelayMs,
    secondaryDelayAt: row?.secondaryDelayAt ?? 0,
    completedAt: completedAt,
    completedMarkedAt: completedMarkedAt,
  );

  /// 一条视频**生效**的播放设置：系列级 ?? 逐条值作无戳基底（与 [series] 同系列共享，
  /// `series_playback_prefs.dart`），再与逐条的带戳字段逐字段「严格较新者胜」合并
  /// （[VideoPlaybackSyncState.merge]）。本机播放、互联 host 的清单与 `GET /playback`
  /// 都经这一处，三处读到的同一条视频永远是同一组值。
  ///
  /// [baseCompletedAt] 是没有标记戳时的看完时刻；[completedAt] / [completedMarkedAt] 是
  /// 带戳的看完标记（都不在这张表里，由调用方给）。[nowMs] 是调用方的当前时刻：库里
  /// 存着的未来戳（毒戳，BUG-3367）按它判，压不过真实戳（[VideoPlaybackSyncState.merge]）。
  static VideoPlaybackSyncState resolve(
    VideoPlaybackSettingsRow? row, {
    required int nowMs,
    MediaCollectionRow? series,
    int? baseCompletedAt,
    int? completedAt,
    int completedMarkedAt = 0,
  }) => VideoPlaybackSyncState.merge(
    VideoPlaybackSyncState(
      delayMs: effectiveSeriesDelayMs(
        series?.subtitleDelayMs,
        row?.delayMs ?? 0,
      ),
      audioTrackId: effectiveSeriesAudioTrackId(
        series?.audioTrackId,
        row?.audioTrackId,
      ),
      secondarySubtitleSource: _localSecondary(row),
      secondaryDelayMs: effectiveSeriesSecondaryDelayMs(
        series?.secondarySubtitleDelayMs,
        row?.secondaryDelayMs,
      ),
      completedAt: baseCompletedAt,
    ),
    stampedOf(
      row,
      completedAt: completedAt,
      completedMarkedAt: completedMarkedAt,
    ),
    nowMs: nowMs,
  );

  /// 副字幕来源的本机文本形态（[VideoPlaybackSyncState] 是播放器 / wire 的形态）；字幕文件
  /// 读不出或本机解析不了时 null（来源本身不是 null，见 [_secondaryUnresolvable]）。
  static String? _localSecondary(VideoPlaybackSettingsRow? row) =>
      switch (row?.secondarySubtitle) {
        final StoredSubtitleSource source => localSubtitleSourceText(source),
        null => null,
      };

  static bool _secondaryUnresolvable(VideoPlaybackSettingsRow? row) =>
      row?.secondarySubtitle != null && _localSecondary(row) == null;

  /// 写主字幕调轴与它的戳（[atMs] 缺省 = 现在）。返回盖下的戳。
  Future<int> stampDelay(String videoUid, int delayMs, {int? atMs}) async {
    final int at = atMs ?? _now();
    await _db.patchVideoPlaybackSettings(
      videoUid,
      VideoPlaybackSettingsCompanion(
        delayMs: Value<int?>(delayMs),
        delayAt: Value<int>(at),
      ),
    );
    return at;
  }

  /// 写音轨选择与它的戳；[audioTrackId] null = 显式清除（跟随默认轨）。返回盖下的戳。
  Future<int> stampAudioTrack(
    String videoUid,
    String? audioTrackId, {
    int? atMs,
  }) async {
    final int at = atMs ?? _now();
    await _db.patchVideoPlaybackSettings(
      videoUid,
      VideoPlaybackSettingsCompanion(
        audioTrackId: Value<String?>(audioTrackId),
        audioTrackAt: Value<int>(at),
      ),
    );
    return at;
  }

  /// 写副字幕来源与它的戳；[source] null = 显式清除。返回盖下的戳。调用方手里是本机
  /// 文本形态（播放器 / 对端交来的新选择）时经 `storedSubtitleSourceOf` 换算。
  Future<int> stampSecondarySubtitle(
    String videoUid,
    StoredSubtitleSource? source, {
    int? atMs,
  }) async {
    final int at = atMs ?? _now();
    await _db.patchVideoPlaybackSettings(
      videoUid,
      VideoPlaybackSettingsCompanion(
        secondarySubtitle: Value<StoredSubtitleSource?>(source),
        secondarySubtitleAt: Value<int>(at),
      ),
    );
    return at;
  }

  /// 副字幕文件被搬走（改名 / 换下载位置）后把来源改写成新路径。**不盖戳**：这是本机
  /// 文件位置的跟随，不是用户的新选择，不应在互联 LWW 里盖过对端更晚的真实选择。
  Future<void> relocateSecondarySubtitle(String videoUid, StoredPath newPath) =>
      _db.patchVideoPlaybackSettings(
        videoUid,
        VideoPlaybackSettingsCompanion(
          secondarySubtitle: Value<StoredSubtitleSource?>(
            StoredSubtitleSource.file(newPath),
          ),
        ),
      );

  /// 写副字幕独立调轴与它的戳；[delayMs] null = 回到跟随主字幕（显式清除）。返回盖下的戳。
  Future<int> stampSecondaryDelay(
    String videoUid,
    int? delayMs, {
    int? atMs,
  }) async {
    final int at = atMs ?? _now();
    await _db.patchVideoPlaybackSettings(
      videoUid,
      VideoPlaybackSettingsCompanion(
        secondaryDelayMs: Value<int?>(delayMs),
        secondaryDelayAt: Value<int>(at),
      ),
    );
    return at;
  }

  /// 记住的音量：作为合集某一集打开时系列值优先，回退本条目值；都没有 null（跟随全局）。
  Future<double?> volume({required String videoUid, int? collectionId}) async {
    if (collectionId != null) {
      final double? series = (await _db.getVideoCollectionPlaybackSettings(
        collectionId,
      ))?.volume;
      if (series != null) return series;
    }
    return (await row(videoUid))?.volume;
  }

  /// 记住音量：作为合集某一集打开时写**系列**（全系列共享），单视频写本条目。值与它的
  /// LWW 戳同一条语句写（设置同步逐字段比较，`state_sync.dart`）。
  Future<void> setVolume({
    required String videoUid,
    int? collectionId,
    required double value,
  }) {
    final int at = _now();
    return collectionId == null
        ? _db.patchVideoPlaybackSettings(
            videoUid,
            VideoPlaybackSettingsCompanion(
              volume: Value<double?>(value),
              volumeAt: Value<int>(at),
            ),
          )
        : _db.patchVideoCollectionPlaybackSettings(
            collectionId,
            VideoCollectionPlaybackSettingsCompanion(
              volume: Value<double?>(value),
              volumeAt: Value<int>(at),
            ),
          );
  }

  /// 记住的倍速（读取口径同 [volume]）。
  Future<double?> speed({required String videoUid, int? collectionId}) async {
    if (collectionId != null) {
      final double? series = (await _db.getVideoCollectionPlaybackSettings(
        collectionId,
      ))?.speed;
      if (series != null) return series;
    }
    return (await row(videoUid))?.speed;
  }

  /// 记住倍速（写入口径同 [setVolume]）。
  Future<void> setSpeed({
    required String videoUid,
    int? collectionId,
    required double value,
  }) {
    final int at = _now();
    return collectionId == null
        ? _db.patchVideoPlaybackSettings(
            videoUid,
            VideoPlaybackSettingsCompanion(
              speed: Value<double?>(value),
              speedAt: Value<int>(at),
            ),
          )
        : _db.patchVideoCollectionPlaybackSettings(
            collectionId,
            VideoCollectionPlaybackSettingsCompanion(
              speed: Value<double?>(value),
              speedAt: Value<int>(at),
            ),
          );
  }

  /// 「记住每部作品的方向」记下的方向（`landscape` / `portrait`）；没记过 null。
  Future<String?> orientation(String videoUid) async =>
      (await row(videoUid))?.orientation;

  /// 记下这部作品的方向。
  Future<void> setOrientation(String videoUid, String value) =>
      _db.patchVideoPlaybackSettings(
        videoUid,
        VideoPlaybackSettingsCompanion(
          orientation: Value<String?>(value),
          orientationAt: Value<int>(_now()),
        ),
      );

  /// 弹幕绑定的剧集 id；没绑定 null。
  Future<int?> danmakuEpisodeId(String videoUid) async {
    final int? id = (await row(videoUid))?.danmakuEpisodeId;
    return id != null && id > 0 ? id : null;
  }

  /// 记下弹幕绑定的剧集 id；[episodeId] ≤ 0 = 解绑（值 null、戳照盖，解绑同样跨设备）。
  Future<void> setDanmakuEpisodeId(String videoUid, int episodeId) =>
      _db.patchVideoPlaybackSettings(
        videoUid,
        VideoPlaybackSettingsCompanion(
          danmakuEpisodeId: Value<int?>(episodeId > 0 ? episodeId : null),
          danmakuEpisodeAt: Value<int>(_now()),
        ),
      );
}
