/// 视频播放页的字幕选择存取策略（架构重构 H7 第二步，BUG-5839）。
///
/// 原先播放页每个字幕例程自己判「现在是哪种后端」再挑落点：远端写偏好键
/// （`video_remote_subtitle` / `video_remote_subtitle_files`）并把副字幕经同步通道上报 host，
/// 本机库书写库行（单视频 cue 与指针原子写、合集里的一集只写指针），流式原盘会话只放内存。
/// 同一个三岔判断散在主字幕选择 / 关闭 / 删除后清回、副字幕选择 / 关闭、本机档登记 / 恢复
/// 十几处。
///
/// 现在：落点是 [VideoSubtitleStore] 的一个实现，由后端给出
/// （`VideoPlaybackBackend.subtitleStore`，sealed，新加一种后端时必须回答「字幕存哪」）。
/// 页面只说「这一集（[EpisodeProgressKey]）的主 / 副字幕选成了什么（[SubtitleTrackRef]）」，
/// 不再知道偏好键、库行、同步上报这些落点。卡片片段回看期间暂存（BUG-3490）是页面的
/// 时机决策，仍在页面里包在调用外面。
///
/// 守卫：`test/media/video/backend/video_subtitle_store_test.dart`。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart'
    show StoredSubtitleSource, storedSubtitleSourceOfTrack;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/media/video/video_subtitle_inherit.dart'
    show RemoteSubtitleChoiceDescriptor;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleSource, SubtitleTrackRef;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoPlaybackSyncState;

import 'package:fushi/src/media/video/remote_subtitle_catalog.dart'
    show
        addRemoteLocalSubtitleFile,
        removeRemoteLocalSubtitleFile,
        restoreRemoteLocalSubtitleFiles;
import 'package:fushi/src/media/video/session/video_episode_session.dart'
    show EpisodeProgressKey;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteVideoPlaybackSync;

/// 各存取策略要用到的落点句柄；页面按自己的仓库组一份交给后端。
final class VideoSubtitleStoreDeps {
  const VideoSubtitleStoreDeps({
    required this.library,
    required this.playbackSettings,
    required this.prefs,
    required this.singleVideo,
  });

  /// 本机视频库（库行的字幕指针与 cue）。
  final VideoBookRepository library;

  /// 逐条播放设置（副字幕的带戳值，本机与互联 LWW 读同一份）。
  final VideoPlaybackSettingsStore playbackSettings;

  /// 偏好（远端集的主字幕选择与本机字幕档清单）。
  final PreferencesRepository prefs;

  /// 取这份策略时是单视频（不是合集里的一集）：本机单视频把 cue 与指针原子落库，重进
  /// 直接命中；合集里的一集只写指针、重进按指针重新解析（BUG-081）。
  final bool singleVideo;
}

/// 一集字幕选择存在哪（见库注释）。
sealed class VideoSubtitleStore {
  const VideoSubtitleStore();

  /// 记下 [key] 那一集的主字幕选择 [ref]（`null` = 清回无偏好，选中的档被删时用；
  /// [SubtitleTrackOff] = 显式关闭）。
  ///
  /// [cues] 是本机单视频与指针原子写入的 cue（图形轨 / 关闭 / 清回传空）；
  /// [replaceStoredCues] 为真时合集里的一集也把库里的 cue 换成 [cues]（图形轨没有 cue，
  /// 之前文本字幕留下的 cue 不清会在重开时盖掉图形字幕，BUG-3103）。
  Future<void> savePrimary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref, {
    List<AudioCue> cues = const <AudioCue>[],
    bool replaceStoredCues = false,
    RemoteSubtitleChoiceDescriptor? descriptor,
  });

  /// 记下 [key] 那一集的副字幕选择 [ref]（`null` = 显式清除，带戳传播）。
  Future<void> saveSecondary(EpisodeProgressKey key, SubtitleTrackRef? ref);

  /// 本机落盘的字幕档 [path]（下载 / 导入 / 生成）登记进（[add]）或移出 [key] 那一集的
  /// 清单。本机没有视频文件可枚举的后端据此在换集 / 重进时重建字幕轨列表；本机库书由
  /// 枚举承载、原盘会话不留，都不记。
  Future<void> rememberLocalFile(
    EpisodeProgressKey key,
    String path, {
    required bool add,
  });

  /// [key] 那一集登记过、盘上还在的本机字幕档（[rememberLocalFile] 的读侧）。
  Future<List<SubtitleSource>> restoreLocalFiles(EpisodeProgressKey key);
}

/// 本机库书（含网页档按库行记的选择）：主字幕写库行、副字幕写逐条播放设置。
final class LibraryVideoSubtitleStore extends VideoSubtitleStore {
  const LibraryVideoSubtitleStore(this._deps);

  final VideoSubtitleStoreDeps _deps;

  StoredSubtitleSource? _stored(SubtitleTrackRef? ref) =>
      ref == null ? null : storedSubtitleSourceOfTrack(ref);

  @override
  Future<void> savePrimary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref, {
    List<AudioCue> cues = const <AudioCue>[],
    bool replaceStoredCues = false,
    RemoteSubtitleChoiceDescriptor? descriptor,
  }) async {
    final StoredSubtitleSource? source = _stored(ref);
    if (replaceStoredCues || _deps.singleVideo) {
      await _deps.library.saveSubtitleSelection(
        bookUid: key.uid,
        subtitleSource: source,
        cues: cues,
      );
    } else {
      await _deps.library.updateSubtitleSource(key.uid, source);
    }
  }

  @override
  Future<void> saveSecondary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref,
  ) async {
    await _deps.playbackSettings.stampSecondarySubtitle(key.uid, _stored(ref));
  }

  @override
  Future<void> rememberLocalFile(
    EpisodeProgressKey key,
    String path, {
    required bool add,
  }) async {}

  @override
  Future<List<SubtitleSource>> restoreLocalFiles(
    EpisodeProgressKey key,
  ) async => const <SubtitleSource>[];
}

/// 远端流（互联 host / 媒体服务器 / 流媒体书 / 在线源）：本机没有这一集的库行。主字幕与
/// 本机字幕档按集记偏好；副字幕写逐条播放设置的带戳值并经 [_sync] 上报 host（对端 LWW
/// 跟随，host 旧版无端点 / 离线只记日志）。
final class RemoteVideoSubtitleStore extends VideoSubtitleStore {
  const RemoteVideoSubtitleStore(this._deps, this._sync);

  final VideoSubtitleStoreDeps _deps;
  final RemoteVideoPlaybackSync? _sync;

  @override
  Future<void> savePrimary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref, {
    List<AudioCue> cues = const <AudioCue>[],
    bool replaceStoredCues = false,
    RemoteSubtitleChoiceDescriptor? descriptor,
  }) async {
    await _deps.prefs.setRemoteSubtitleDescriptor(
      key.uid,
      key.episodeIndex,
      descriptor,
    );
    await _deps.prefs.setRemoteSubtitleSource(
      key.uid,
      key.episodeIndex,
      ref?.persisted,
    );
  }

  @override
  Future<void> saveSecondary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref,
  ) async {
    final int nowMs = await _deps.playbackSettings.stampSecondarySubtitle(
      key.uid,
      ref == null ? null : storedSubtitleSourceOfTrack(ref),
    );
    final RemoteVideoPlaybackSync? sync = _sync;
    if (sync == null) return;
    unawaited(() async {
      try {
        await sync.putRemoteVideoPlayback(
          key.uid,
          VideoPlaybackSyncState(
            secondarySubtitleSource: ref?.persisted,
            secondarySubtitleAt: nowMs,
          ),
        );
      } catch (e) {
        debugPrint('[VideoSubtitleStore] remote playback upload failed: $e');
      }
    }());
  }

  @override
  Future<void> rememberLocalFile(
    EpisodeProgressKey key,
    String path, {
    required bool add,
  }) async {
    final List<String> current = _deps.prefs.remoteSubtitleFiles(
      key.uid,
      episodeIndex: key.episodeIndex,
    );
    await _deps.prefs.setRemoteSubtitleFiles(
      key.uid,
      key.episodeIndex,
      add
          ? addRemoteLocalSubtitleFile(current, path)
          : removeRemoteLocalSubtitleFile(current, path),
    );
  }

  @override
  Future<List<SubtitleSource>> restoreLocalFiles(EpisodeProgressKey key) async {
    final List<String> persisted = _deps.prefs.remoteSubtitleFiles(
      key.uid,
      episodeIndex: key.episodeIndex,
    );
    if (persisted.isEmpty) return const <SubtitleSource>[];
    final Set<String> existing = <String>{
      for (final String path in persisted)
        if (await File(path).exists()) path,
    };
    return restoreRemoteLocalSubtitleFiles(
      persisted,
      exists: existing.contains,
    );
  }
}

/// 只在内存里应用、什么都不记：流式原盘会话（盘在 host 上，本机没有这张盘的库行，会话
/// 里的标题没有可记忆的集身份、不写进度）。
final class InMemoryVideoSubtitleStore extends VideoSubtitleStore {
  const InMemoryVideoSubtitleStore();

  @override
  Future<void> savePrimary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref, {
    List<AudioCue> cues = const <AudioCue>[],
    bool replaceStoredCues = false,
    RemoteSubtitleChoiceDescriptor? descriptor,
  }) async {}

  @override
  Future<void> saveSecondary(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref,
  ) async {}

  @override
  Future<void> rememberLocalFile(
    EpisodeProgressKey key,
    String path, {
    required bool add,
  }) async {}

  @override
  Future<List<SubtitleSource>> restoreLocalFiles(
    EpisodeProgressKey key,
  ) async => const <SubtitleSource>[];
}
