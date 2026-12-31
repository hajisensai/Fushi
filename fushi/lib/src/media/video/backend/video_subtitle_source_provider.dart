/// 远端流的字幕来源端点（架构重构 H7 第三步 2/2，BUG-5839）。
///
/// 原先播放页的远端字幕例程各自伸手拿后端的客户端与当前条目（`_backend.remote?.client`
/// / `_backend.remote?.info`），判空后自己拼临时档名、自己调客户端的字幕端点：内嵌轨抽取、
/// 后端默认 / host 外挂字幕下载、图形轨整轨计时、整集音频——同一组「客户端 + 条目 id +
/// host 集序号 + 临时档名」散在主字幕 / 副字幕 / 起播恢复 / 副字幕恢复 / 整轨 OCR /
/// 对轴七八处。
///
/// 现在：这些端点是 [VideoSubtitleSourceProvider] 的方法，由远端流后端给出
/// （`RemoteVideoPlaybackBackend.subtitleSources`）。页面只在「远端流字幕路线」里拿到它
/// （类型上就是远端流，不判空），按这一程的身份（[EpisodeIdentity]）要字幕档 / 计时输入 /
/// 整集音频，不再知道客户端、条目 id、host 集序号与临时档名怎么来。
///
/// 守卫：`test/media/video/backend/video_subtitle_source_provider_test.dart`。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_core/fushi_core.dart' show createScratchTemp;
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart'
    show recordSpeechSubtitleFile;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show subtitleFormatForPath;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        RemoteVideoEmbeddedSubtitleTrack,
        RemoteVideoInfo,
        RemoteVideoSidecarSubtitle;
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/backend/video_playback_backend.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/video_player_controller.dart'
    show GraphicSubtitleTimingHostTrack, GraphicSubtitleTimingInput;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart'
    show interconnectHostOf;

/// 整集音频的一份取法：[key] 是缓存键（来源 + 集 + 音轨），[download] 把它落到给定文件。
typedef VideoSubtitleWholeAudioFetch = ({
  String key,
  Future<void> Function(File dest) download,
});

/// 远端流的字幕来源端点（见库注释）。
final class VideoSubtitleSourceProvider {
  /// [sessionDirectory] 是字幕临时档落的会话目录（生产是
  /// `AppPaths.sessionTempDirectory`：在途文件，进程一死整个回收）。
  VideoSubtitleSourceProvider(
    this._backend, {
    required Future<Directory> Function() sessionDirectory,
  }) : _sessionDirectory = sessionDirectory;

  final RemoteVideoPlaybackBackend _backend;
  final Future<Directory> Function() _sessionDirectory;

  RemoteVideoClient get _client => _backend.client;

  /// [identity] 那一集在来源上的条目（合集连播是那个成员）。
  RemoteVideoInfo itemOf(EpisodeIdentity identity) =>
      _backend.infoFor(identity);

  static HostEpisodeIndex _episodeOf(EpisodeIdentity identity) =>
      identity.hostEpisodeIndex ?? HostEpisodeIndex.single;

  Future<File> _tempFile(String videoTag, String? hostFileName) async {
    final Directory session = await _sessionDirectory();
    return File(
      p.join(session.path, remoteSubtitleTempFileName(videoTag, hostFileName)),
    );
  }

  // ── 内嵌轨抽取 ────────────────────────────────────────────────────────────

  /// 向来源抽取 [identity] 那一集第 [streamIndex] 条内嵌文本轨，落到临时档后返回它。
  ///
  /// [tag] 区分同一集同一轨的几份落地（主字幕 `''`、副字幕 `_sec<n>`、起播重放
  /// `_emb<n>`）；[fileName] 是轨自带的文件名（扩展名随原格式，BUG-3260），没有时按
  /// `embedded_<n>.srt`。抽取失败原样抛出，由调用方决定回落（libmpv 解码等）。
  Future<File> extractEmbeddedTrack(
    EpisodeIdentity identity, {
    required int streamIndex,
    required String tag,
    String? fileName,
  }) async {
    final RemoteVideoInfo item = itemOf(identity);
    final File subtitle = await _tempFile(
      '${item.id}$tag',
      fileName ?? 'embedded_$streamIndex.srt',
    );
    await _client.getRemoteVideoSubtitle(
      item.id,
      subtitle,
      embeddedStreamIndex: streamIndex,
      episodeIndex: _episodeOf(identity),
    );
    return subtitle;
  }

  // ── 外挂字幕下载 ──────────────────────────────────────────────────────────

  /// 把后端这一集的默认外挂字幕下到临时目录（起播挂字幕与「只登记成菜单行」共用）。
  ///
  /// 主机侧集序号取 [identity] 的 [EpisodeIdentity.hostEpisodeIndex]（类型上就不是
  /// 合集内位置：反馈 XmUBLYR1Ut，BUG-3615 漏的客户端一半）。
  Future<File> downloadDefaultSubtitle(
    EpisodeIdentity identity, {
    required String? fileName,
    required List<RemoteVideoSidecarSubtitle> sidecars,
    void Function(double progress)? onProgress,
  }) async {
    final RemoteVideoInfo item = itemOf(identity);
    final File subtitle = await _tempFile(
      '${item.id}_ep${identity.listIndex}',
      fileName,
    );
    await _client.getRemoteVideoSubtitle(
      item.id,
      subtitle,
      episodeIndex: _episodeOf(identity),
      onProgress: onProgress,
    );
    // 默认字幕也列在 [sidecars] 里：主机说它是识别出来的就按内容登记。
    if (sidecars.any(
      (RemoteVideoSidecarSubtitle s) => s.isDefault && s.speechRecognized,
    )) {
      await recordSpeechSubtitleFile(subtitle.path);
    }
    return subtitle;
  }

  /// 把互联 host 上 [session] 那一集的外挂字幕 [sidecar] 按文件名下到临时目录（反馈
  /// -CaVsioFhG）。同一程里已下过且文件还在 → 直接复用
  /// （[VideoEpisodeState.remoteSidecarSubtitlePaths]）；下好的登记在发起下载的那一程上，
  /// 换集后才回来的下载随旧一程的状态一起丢掉，不进新一集的缓存。
  Future<File> downloadHostSidecar(
    RemoteVideoSidecarSubtitle sidecar, {
    required VideoEpisodeSession session,
  }) async {
    final RemoteVideoClient client = _client;
    if (client is! RemoteVideoSidecarSubtitleFetch) {
      throw ContractError('remote client cannot fetch host sidecar subtitles');
    }
    final String? cached =
        session.state.remoteSidecarSubtitlePaths[sidecar.fileName];
    if (cached != null && await File(cached).exists()) return File(cached);
    final EpisodeIdentity identity = session.identity;
    final RemoteVideoInfo item = itemOf(identity);
    final File subtitle = await _tempFile(
      '${item.id}_ep${identity.listIndex}_sc',
      sidecar.fileName,
    );
    await (client as RemoteVideoSidecarSubtitleFetch)
        .getRemoteVideoSidecarSubtitle(
          item.id,
          subtitle,
          fileName: sidecar.fileName,
          episodeIndex: _episodeOf(identity),
        );
    if (sidecar.speechRecognized) await recordSpeechSubtitleFile(subtitle.path);
    session.state.remoteSidecarSubtitlePaths[sidecar.fileName] = subtitle.path;
    return subtitle;
  }

  // ── 图形轨计时 ────────────────────────────────────────────────────────────

  /// 来源能回传 host 抽好的整轨（[RemoteVideoGraphicSubtitleTrackFetch]，互联 host 有
  /// 原文件）。其它来源（媒体服务器 / URL 流）的整轨由播放器按流地址 + 请求头抽。
  bool get fetchesGraphicTracksFromHost =>
      _client is RemoteVideoGraphicSubtitleTrackFetch;

  /// [identity] 那一集图形轨 [track] 的整轨时间表来源（见
  /// [buildRemoteGraphicSubtitleTimingInput]）；来源不回传整轨时 null。
  GraphicSubtitleTimingInput? graphicTrackTiming(
    EpisodeIdentity identity,
    RemoteVideoEmbeddedSubtitleTrack track, {
    required int containerOrdinal,
  }) => buildRemoteGraphicSubtitleTimingInput(
    client: _client,
    videoId: itemOf(identity).id,
    track: track,
    containerOrdinal: containerOrdinal,
    episodeIndex: _episodeOf(identity),
  );

  // ── 整集音频 ──────────────────────────────────────────────────────────────

  /// 互联 host 上 [identity] 那一集的定位；非互联远端（媒体服务器 / 在线源 / 直链）为
  /// null——那些来源没有「host 本地裁音频」「收字幕」「跑管线」的端点。
  InterconnectHostVideoTarget? hostTarget(EpisodeIdentity identity) {
    final InterconnectSyncBackend? host = interconnectHostOf(_client);
    if (host == null) return null;
    return (host, itemOf(identity).id, _episodeOf(identity));
  }

  /// 请互联 host 在它本地裁出 [identity] 那一集**整集**的当前音轨（复用制卡的 clipaudio
  /// 端点，老 host 也有）。非互联来源或时长未知时 null（在线流改走整集音频副本，见
  /// [streamWholeAudioIdentity]）。
  VideoSubtitleWholeAudioFetch? hostWholeEpisodeAudio(
    EpisodeIdentity identity, {
    required int durationMs,
    required int? audioStreamIndex,
    required int audioStreamCount,
  }) {
    final InterconnectHostVideoTarget? target = hostTarget(identity);
    if (target == null || durationMs <= 0) return null;
    final (InterconnectSyncBackend host, String id, HostEpisodeIndex episode) =
        target;
    return (
      key: '$id|${episode.value}|${audioStreamIndex ?? '-'}',
      download: (File dest) => host.getRemoteVideoAudioClip(
        id,
        dest,
        startMs: 0,
        endMs: durationMs,
        episodeIndex: episode,
        audioStreamIndex: audioStreamIndex,
        audioStreamCount: audioStreamCount,
      ),
    );
  }

  /// 在线流整集音频副本的来源身份：来源 id（[RemoteVideoClient.remoteLibrarySourceId]）、
  /// [identity] 那一集的条目 id 与标题，以及取地址用的客户端。
  ({String sourceId, String videoId, String title, RemoteVideoClient client})
  streamWholeAudioIdentity(EpisodeIdentity identity) {
    final RemoteVideoInfo item = itemOf(identity);
    return (
      sourceId: _client.remoteLibrarySourceId,
      videoId: item.id,
      title: item.title,
      client: _client,
    );
  }
}

/// 远端字幕临时档名：host 给的文件名（扩展名是认得的字幕格式）取其主干，否则按
/// [videoTag] 落 `.srt`。文件名里不安全的字符一律换成 `_`。
String remoteSubtitleTempFileName(String videoTag, String? hostFileName) {
  String safe(String input) =>
      input.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  final String fallback = 'fushi_remote_${safe(videoTag)}.srt';
  if (hostFileName == null || hostFileName.trim().isEmpty) return fallback;
  final String baseName = p.basename(hostFileName.trim());
  if (subtitleFormatForPath(baseName) == null) return fallback;
  final String stem = safe(p.basenameWithoutExtension(baseName));
  final String safeStem = stem.isEmpty ? safe(videoTag) : stem;
  return 'fushi_remote_$safeStem${p.extension(baseName)}';
}

/// 远端图形轨的整轨时间表来源：[client] 能回传 host 抽好的整轨
/// （[RemoteVideoGraphicSubtitleTrackFetch]，互联 host 有原文件）时给出
/// [GraphicSubtitleTimingHostTrack]——client 只下几百 KB，**绝不**退回按流地址整片读；
/// 其它来源（媒体服务器 / URL 流 / 在线源直链）返回 null，由播放器按当前流地址 + 请求头
/// 推导网络流抽取（`graphicSubtitleTimingInputForSource`）。
///
/// [track] 是 host 清单里的轨（下载按 host 的 [RemoteVideoEmbeddedSubtitleTrack.streamIndex]），
/// [containerOrdinal] 是它在容器内字幕轨里的序号（播放器选轨用的那个）。下载失败只记
/// 日志、返回 null：时间表退回边播边记，不打扰播放。
GraphicSubtitleTimingInput? buildRemoteGraphicSubtitleTimingInput({
  required RemoteVideoClient client,
  required String videoId,
  required RemoteVideoEmbeddedSubtitleTrack track,
  required int containerOrdinal,
  required HostEpisodeIndex episodeIndex,
}) {
  if (client is! RemoteVideoGraphicSubtitleTrackFetch) return null;
  final RemoteVideoGraphicSubtitleTrackFetch fetcher =
      client as RemoteVideoGraphicSubtitleTrackFetch;
  return GraphicSubtitleTimingHostTrack(
    streamIndex: containerOrdinal,
    codec: track.codec,
    ownsDirectory: true,
    download: () async {
      // 每次下载独占一个会话临时目录（BUG-5821 / BUG-5824）：逐句时间表与整轨 OCR
      // 并发下同一条轨也天然不撞名、不互相截断；失败立即清掉，成功则在最后一个持有者
      // 放下时连目录一起删。
      final Directory workDir = await createScratchTemp(
        'fushi_remote_graphic_',
      );
      Future<void> cleanupDir() async {
        try {
          if (await workDir.exists()) {
            await workDir.delete(recursive: true);
          }
        } on FileSystemException {
          // 删不掉的留给会话回收。
        }
      }

      final File payload = File(p.join(workDir.path, 'track.bin'));
      try {
        await fetcher.getRemoteVideoGraphicSubtitleTrack(
          videoId,
          payload,
          embeddedStreamIndex: track.streamIndex,
          episodeIndex: episodeIndex,
        );
      } catch (error) {
        debugPrint('[VideoFushiPage] remote graphic subtitle track: $error');
        await cleanupDir();
        return null;
      }
      if (!await payload.exists()) {
        await cleanupDir();
        return null;
      }
      // 轨头：VobSub / DVB 的 extradata 不在载荷里；PGS 没有也能解（host 404 即无）。
      final File header = File(
        p.join(workDir.path, 'track.header.download.json'),
      );
      bool hasHeader = true;
      try {
        await fetcher.getRemoteVideoGraphicSubtitleTrackHeader(
          videoId,
          header,
          embeddedStreamIndex: track.streamIndex,
          episodeIndex: episodeIndex,
        );
      } catch (error) {
        debugPrint('[VideoFushiPage] remote graphic subtitle header: $error');
        hasHeader = false;
      }
      final bool headerWritten = hasHeader && await header.exists();
      return (payload: payload, header: headerWritten ? header : null);
    },
  );
}
