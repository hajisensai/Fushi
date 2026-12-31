/// 库服务的功能模块表（架构重构 A3，审计 interconnect-host 的「能力位即模块存在」）。
///
/// 以前服务器对着一个 [FushiLibraryHostService] 做 `is` 探测：实现了哪个可选接口就算装了哪个功能。接口
/// 实现了、装配期依赖却没给的（例如宿主没接 PDF 导入器），只能再加一个运行时 getter（`acceptsPdfBooks`）或者
/// 到调用时抛 `UnsupportedError`。现在装配方交出一张 [LibraryHostModules]：每个可选模块一个 required 的
/// [HostSlot]，**依赖不齐就不给模块**，服务器只读这张表（路由的门、能力位、handler 的二级分发读的是同一个
/// 槽位），不再做类型探测。
library;

import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/library_generation.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';

export 'package:fushi_engine/foundation/host_slot.dart';
export 'package:fushi_engine/sync/library_generation.dart';

@hostAssembly
final class LibraryHostModules {
  const LibraryHostModules({
    required this.library,
    required this.generation,
    required this.hostDependencies,
    required this.bookProgressBatch,
    required this.manga,
    required this.mangaChapterProgress,
    required this.livePositionWrite,
    required this.progressOnly,
    required this.progressOnlyMangaChapters,
    required this.pdfBooks,
    required this.tombstones,
    required this.peerPushDeletionGate,
    required this.videoDeletion,
    required this.videoPlaybackSync,
    required this.videoDanmakuKey,
    required this.videoLocalFiles,
    required this.discShare,
    required this.videoClipExport,
    required this.videoDiscTitleAudio,
    required this.audiobookDelay,
    required this.audiobookSubtitles,
    required this.audiobookContentRevision,
    required this.audiobookPartialPackage,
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
    required this.bookFinishMarks,
    required this.noticeStates,
    required this.videoArchiveMarks,
    required this.manifestBodies,
    required this.streamVideos,
    required this.onlineItems,
  });

  /// 主库服务（书 / 有声书 / 视频 / 词典 / 本地音频的基本读写）。
  final FushiLibraryHostService library;

  /// 这张表背后那个库的连接身份（库换代，`library_generation.dart`）。server 上从库派生、跨请求存活的
  /// 状态（导出包缓存、流票、原盘共享会话、已配对凭据快照）都按它建与失效。
  final LibraryGeneration generation;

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

  /// 替对端记住 host 库里没有的书 / 有声书 / 视频的进度（progress-only 记录）。
  final HostSlot<ProgressOnlyHost> progressOnly;

  /// 替对端记住 host 库里没有的在线源章节式漫画的每章状态（progress-only 章记录）。
  final HostSlot<ProgressOnlyMangaChapterHost> progressOnlyMangaChapters;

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

  /// 全部视频的本地文件（指纹预热）。
  final HostSlot<VideoLocalFilesHost> videoLocalFiles;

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

  /// 有声书增量包（只传对方没有的文件）。
  final HostSlot<AudiobookPartialPackageHost> audiobookPartialPackage;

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

  /// 书的读完标记清单（BUG-5948）。
  final HostSlot<BookFinishMarkSyncHost> bookFinishMarks;

  /// 通知的已读 / 清除状态清单（反馈 Zb7o3jYFLb）。
  final HostSlot<NoticeStateSyncHost> noticeStates;

  /// 视频的归档标记清单（拍板台 design-video-archive-sync-ask1）。
  final HostSlot<VideoArchiveMarkSyncHost> videoArchiveMarks;

  /// 清单体的引擎侧整包编码。
  final HostSlot<HostManifestBodyHost> manifestBodies;

  /// 流媒体视频清单。
  final HostSlot<StreamVideoSyncHost> streamVideos;

  /// 在线书架清单。
  final HostSlot<OnlineLibrarySyncHost> onlineItems;

  /// 全部可选模块（钩子表与守卫用；字段与这里一一对应，守卫见
  /// `packages/fushi_engine/test/sync/fushi_host_assembly_test.dart`）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('library.bookProgressBatch', bookProgressBatch),
    HostSlotEntry('library.manga', manga),
    HostSlotEntry('library.mangaChapterProgress', mangaChapterProgress),
    HostSlotEntry('library.livePositionWrite', livePositionWrite),
    HostSlotEntry('library.progressOnly', progressOnly),
    HostSlotEntry(
      'library.progressOnlyMangaChapters',
      progressOnlyMangaChapters,
    ),
    HostSlotEntry('library.pdfBooks', pdfBooks),
    HostSlotEntry('library.tombstones', tombstones),
    HostSlotEntry('library.peerPushDeletionGate', peerPushDeletionGate),
    HostSlotEntry('library.videoDeletion', videoDeletion),
    HostSlotEntry('library.videoPlaybackSync', videoPlaybackSync),
    HostSlotEntry('library.videoDanmakuKey', videoDanmakuKey),
    HostSlotEntry('library.videoLocalFiles', videoLocalFiles),
    HostSlotEntry('library.discShare', discShare),
    HostSlotEntry('library.videoClipExport', videoClipExport),
    HostSlotEntry('library.videoDiscTitleAudio', videoDiscTitleAudio),
    HostSlotEntry('library.audiobookDelay', audiobookDelay),
    HostSlotEntry('library.audiobookSubtitles', audiobookSubtitles),
    HostSlotEntry('library.audiobookContentRevision', audiobookContentRevision),
    HostSlotEntry('library.audiobookPartialPackage', audiobookPartialPackage),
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
    HostSlotEntry('library.bookFinishMarks', bookFinishMarks),
    HostSlotEntry('library.noticeStates', noticeStates),
    HostSlotEntry('library.videoArchiveMarks', videoArchiveMarks),
    HostSlotEntry('library.manifestBodies', manifestBodies),
    HostSlotEntry('library.streamVideos', streamVideos),
    HostSlotEntry('library.onlineItems', onlineItems),
    ...hostDependencies,
  ];
}
