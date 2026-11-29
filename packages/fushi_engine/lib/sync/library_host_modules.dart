/// 库服务的功能模块表（架构重构 A3，审计 interconnect-host 的「能力位即模块存在」）。
///
/// 以前服务器对着一个 [FushiLibraryHostService] 做 `is` 探测：实现了哪个可选接口就算装了哪个功能。接口
/// 实现了、装配期依赖却没给的（无头端没有 PDF 引擎），只能再加一个运行时 getter（`acceptsPdfBooks`）或者
/// 到调用时抛 `UnsupportedError`。现在装配方交出一张 [LibraryHostModules]：每个可选模块一个 required 的
/// [HostSlot]，**依赖不齐就不给模块**，服务器只读这张表（路由的门、能力位、handler 的二级分发读的是同一个
/// 槽位），不再做类型探测。
library;

import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:meta/meta.dart';

export 'package:fushi_engine/foundation/host_slot.dart';

/// 自己说得清装了哪些模块的库服务（[LocalLibraryHostService]）：模块表由它按装配期依赖给出，
/// [LibraryHostModules.probe] 遇到它就直接用，不按「实现了哪些接口」猜。
abstract interface class LibraryHostModuleSource {
  LibraryHostModules get modules;
}

final class LibraryHostModules {
  const LibraryHostModules({
    required this.library,
    required this.hostDependencies,
    required this.bookProgressBatch,
    required this.manga,
    required this.mangaChapterProgress,
    required this.livePositionWrite,
    required this.pdfBooks,
    required this.tombstones,
    required this.peerPushDeletionGate,
    required this.videoDeletion,
    required this.videoPlaybackSync,
    required this.videoDanmakuKey,
    required this.discShare,
    required this.videoClipExport,
    required this.videoDiscTitleAudio,
    required this.audiobookDelay,
    required this.audiobookSubtitles,
    required this.audiobookContentRevision,
    required this.videoSubtitleDefault,
    required this.videoSubtitleClear,
    required this.videoSidecarSubtitles,
    required this.videoSidecarAudio,
    required this.serviceConfig,
    required this.profile,
    required this.videoMetadata,
    required this.videoMetadataOrdering,
    required this.tags,
    required this.mediaLinks,
    required this.manifestBodies,
    required this.streamVideos,
    required this.onlineItems,
  });

  /// 测试替身用：按替身实现了哪些可选接口探测出模块表（没实现的记「测试替身没实现」）。生产装配一律用
  /// 主构造器逐个明说——类型探测只留在这一个测试入口里。真实的库服务（[LibraryHostModuleSource]）
  /// 不走探测：它实现了全部接口，装没装要看装配期依赖，用它自己给的那张表。
  @visibleForTesting
  factory LibraryHostModules.probe(FushiLibraryHostService library) =>
      library is LibraryHostModuleSource
      ? (library as LibraryHostModuleSource).modules
      : LibraryHostModules._probed(library);

  factory LibraryHostModules._probed(FushiLibraryHostService library) =>
      LibraryHostModules(
        library: library,
        hostDependencies: const <HostSlotEntry>[],
        bookProgressBatch: _probe<BookProgressBatchHost>(library),
        manga: _probe<MangaLibraryHost>(library),
        mangaChapterProgress: _probe<MangaChapterProgressHost>(library),
        livePositionWrite: _probe<LivePositionWriteHost>(library),
        pdfBooks: _probe<PdfBookImportHost>(library),
        tombstones: _probe<DeletionTombstoneHost>(library),
        peerPushDeletionGate: _probe<PeerPushDeletionGate>(library),
        videoDeletion: _probe<VideoDeletionHost>(library),
        videoPlaybackSync: _probe<VideoPlaybackSyncHost>(library),
        videoDanmakuKey: _probe<VideoDanmakuKeyHost>(library),
        discShare: _probe<VideoDiscShareHost>(library),
        videoClipExport: _probe<VideoClipExportHost>(library),
        videoDiscTitleAudio: _probe<VideoDiscTitleAudioHost>(library),
        audiobookDelay: _probe<AudiobookDelayHost>(library),
        audiobookSubtitles: _probe<AudiobookSubtitleHost>(library),
        audiobookContentRevision: _probe<AudiobookContentRevisionHost>(library),
        videoSubtitleDefault: _probe<VideoSubtitleDefaultHost>(library),
        videoSubtitleClear: _probe<VideoSubtitleClearHost>(library),
        videoSidecarSubtitles: _probe<VideoSidecarSubtitleListHost>(library),
        videoSidecarAudio: _probe<VideoSidecarAudioListHost>(library),
        serviceConfig: _probe<InterconnectServiceConfigHost>(library),
        profile: _probe<InterconnectProfileHost>(library),
        videoMetadata: _probe<VideoMetadataHost>(library),
        videoMetadataOrdering: _probe<VideoMetadataOrderingHost>(library),
        tags: _probe<TagSyncHost>(library),
        mediaLinks: _probe<MediaLinkSyncHost>(library),
        manifestBodies: _probe<HostManifestBodyHost>(library),
        streamVideos: _probe<StreamVideoSyncHost>(library),
        onlineItems: _probe<OnlineLibrarySyncHost>(library),
      );

  /// 主库服务（书 / 有声书 / 视频 / 词典 / 本地音频的基本读写）。
  final FushiLibraryHostService library;

  /// 库服务自己那几样「宿主可以不给」的装配期依赖（封面抽帧、删书后的磁盘清理、在线漫画取页……）：
  /// 不是对端看得见的模块，但同样是两个宿主各接各的，一并列进钩子表。测试替身没有这一层，给空表。
  final List<HostSlotEntry> hostDependencies;

  /// 阅读进度批量端点。
  final HostSlot<BookProgressBatchHost> bookProgressBatch;

  /// 漫画书架。
  final HostSlot<MangaLibraryHost> manga;

  /// 章级漫画进度。
  final HostSlot<MangaChapterProgressHost> mangaChapterProgress;

  /// live 位置写入的结果回执与前置条件（BUG-4431）。
  final HostSlot<LivePositionWriteHost> livePositionWrite;

  /// 收下对端推来的 PDF 书。
  final HostSlot<PdfBookImportHost> pdfBooks;

  /// 同步删除墓碑。
  final HostSlot<DeletionTombstoneHost> tombstones;

  /// 对端推送导入的删除墓碑闸门。
  final HostSlot<PeerPushDeletionGate> peerPushDeletionGate;

  /// 删除视频。
  final HostSlot<VideoDeletionHost> videoDeletion;

  /// 视频播放状态同步。
  final HostSlot<VideoPlaybackSyncHost> videoPlaybackSync;

  /// 弹幕匹配键。
  final HostSlot<VideoDanmakuKeyHost> videoDanmakuKey;

  /// 光盘共享。
  final HostSlot<VideoDiscShareHost> discShare;

  /// 视频片段导出。
  final HostSlot<VideoClipExportHost> videoClipExport;

  /// 光盘标题音轨。
  final HostSlot<VideoDiscTitleAudioHost> videoDiscTitleAudio;

  /// 有声书延迟。
  final HostSlot<AudiobookDelayHost> audiobookDelay;

  /// 有声书字幕。
  final HostSlot<AudiobookSubtitleHost> audiobookSubtitles;

  /// 有声书内容版本。
  final HostSlot<AudiobookContentRevisionHost> audiobookContentRevision;

  /// 视频默认字幕。
  final HostSlot<VideoSubtitleDefaultHost> videoSubtitleDefault;

  /// 清除视频字幕。
  final HostSlot<VideoSubtitleClearHost> videoSubtitleClear;

  /// 外挂字幕列表。
  final HostSlot<VideoSidecarSubtitleListHost> videoSidecarSubtitles;

  /// 外挂音轨列表。
  final HostSlot<VideoSidecarAudioListHost> videoSidecarAudio;

  /// 服务配置同步。
  final HostSlot<InterconnectServiceConfigHost> serviceConfig;

  /// 档案传输。
  final HostSlot<InterconnectProfileHost> profile;

  /// 视频元数据。
  final HostSlot<VideoMetadataHost> videoMetadata;

  /// 视频元数据排序。
  final HostSlot<VideoMetadataOrderingHost> videoMetadataOrdering;

  /// 标签清单。
  final HostSlot<TagSyncHost> tags;

  /// 作品图谱清单。
  final HostSlot<MediaLinkSyncHost> mediaLinks;

  /// 清单体的引擎侧整包编码。
  final HostSlot<HostManifestBodyHost> manifestBodies;

  /// 流媒体视频清单。
  final HostSlot<StreamVideoSyncHost> streamVideos;

  /// 在线书架清单。
  final HostSlot<OnlineLibrarySyncHost> onlineItems;

  /// 全部可选模块（钩子表与守卫用；字段与这里一一对应，守卫见 `library_host_modules_test.dart`）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('library.bookProgressBatch', bookProgressBatch),
    HostSlotEntry('library.manga', manga),
    HostSlotEntry('library.mangaChapterProgress', mangaChapterProgress),
    HostSlotEntry('library.livePositionWrite', livePositionWrite),
    HostSlotEntry('library.pdfBooks', pdfBooks),
    HostSlotEntry('library.tombstones', tombstones),
    HostSlotEntry('library.peerPushDeletionGate', peerPushDeletionGate),
    HostSlotEntry('library.videoDeletion', videoDeletion),
    HostSlotEntry('library.videoPlaybackSync', videoPlaybackSync),
    HostSlotEntry('library.videoDanmakuKey', videoDanmakuKey),
    HostSlotEntry('library.discShare', discShare),
    HostSlotEntry('library.videoClipExport', videoClipExport),
    HostSlotEntry('library.videoDiscTitleAudio', videoDiscTitleAudio),
    HostSlotEntry('library.audiobookDelay', audiobookDelay),
    HostSlotEntry('library.audiobookSubtitles', audiobookSubtitles),
    HostSlotEntry('library.audiobookContentRevision', audiobookContentRevision),
    HostSlotEntry('library.videoSubtitleDefault', videoSubtitleDefault),
    HostSlotEntry('library.videoSubtitleClear', videoSubtitleClear),
    HostSlotEntry('library.videoSidecarSubtitles', videoSidecarSubtitles),
    HostSlotEntry('library.videoSidecarAudio', videoSidecarAudio),
    HostSlotEntry('library.serviceConfig', serviceConfig),
    HostSlotEntry('library.profile', profile),
    HostSlotEntry('library.videoMetadata', videoMetadata),
    HostSlotEntry('library.videoMetadataOrdering', videoMetadataOrdering),
    HostSlotEntry('library.tags', tags),
    HostSlotEntry('library.mediaLinks', mediaLinks),
    HostSlotEntry('library.manifestBodies', manifestBodies),
    HostSlotEntry('library.streamVideos', streamVideos),
    HostSlotEntry('library.onlineItems', onlineItems),
    ...hostDependencies,
  ];
}

const String _kNotOnFake = '测试替身没实现';

HostSlot<T> _probe<T extends Object>(FushiLibraryHostService library) =>
    switch (library) {
      final T module => HostProvided<T>(module),
      _ => HostNotApplicable<T>(_kNotOnFake),
    };
