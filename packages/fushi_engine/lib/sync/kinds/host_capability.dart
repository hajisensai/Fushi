/// 互联 host 在 `/api/capabilities` 的 `liveLibrary` 分组里声明的能力位——**唯一登记处**。
///
/// host 的能力分组成员（`fushi_sync_server/host_routes.part.dart` 的 `liveLibrary` 分组）由
/// [HostCapability.values] 派生，client 只经 [HostCapabilities.stateOf] / [HostCapabilities.has]
/// 读，不再各写一遍键名字面量。新增一位：在这里加一项（位置即线上键序），host 的模块给出它的
/// 值，client 按枚举读。
///
/// 顶层能力（AI 转发、远程复习、音乐、代下载…）不在这里：它们各是一个 host 模块的顶层键，
/// 由模块自己的 wire 文件声明并由对应功能 client 解析。
library;

import 'package:fushi_engine/media/video/stream_video_sync.dart'
    show kLiveLibraryStreamVideosCapability;
import 'package:fushi_engine/sync/audiobook_partial_package.dart'
    show kAudiobookPartialPackageCapability;
import 'package:fushi_engine/sync/disc_share_routes.dart'
    show kDiscShareCapability;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        kLiveLibraryDeletionTombstonesCapability,
        kLiveLibraryLocalAudioContentIdCapability,
        kLiveLibraryProgressOnlyCapability,
        kLiveLibraryVideoDeletionCapability,
        kVideoClipAudioDiscTitleAngleCapability,
        kVideoClipAudioDiscTitleCapability,
        kVideoClipAudioDiscTitleDvdAngleCapability,
        kVideoClipAudioDiscTitleDvdCapability,
        kVideoClipExportCapability,
        kVideoSidecarAudioCapability,
        kVideoSidecarSubtitlesCapability;
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart'
    show kInterconnectPluginRelayFeature;
import 'package:fushi_engine/sync/interconnect_source_share.dart'
    show kInterconnectSourceShareFeature;
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart'
    show kLiveLibraryProgressOnlyMangaChaptersCapability;
import 'package:fushi_engine/sync/online_library_sync.dart'
    show kLiveLibraryOnlineItemsCapability;
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show kLiveLibraryPdfBooksCapability;
import 'package:fushi_engine/sync/remote_json.dart';

/// `/api/capabilities` 里装 [HostCapability] 的那个顶层分组键。
const String kHostCapabilityGroup = 'liveLibrary';

/// `liveLibrary` 分组的一位。**声明顺序就是线上键序**（`interconnect_host_surface_test.dart`
/// 逐字节钉住能力表），只在末尾追加。
enum HostCapability {
  dictionaries('dictionaries'),
  books('books'),
  audio('audio'),
  localAudioContentId(kLiveLibraryLocalAudioContentIdCapability),
  videos('videos'),
  manga('manga'),
  videoMetadata('videoMetadata'),
  tags('tags'),
  pdfBooks(kLiveLibraryPdfBooksCapability),
  mediaLinks('mediaLinks'),
  onlineItems(kLiveLibraryOnlineItemsCapability),
  streamVideos(kLiveLibraryStreamVideosCapability),
  deletionTombstones(kLiveLibraryDeletionTombstonesCapability),
  videoDeletion(kLiveLibraryVideoDeletionCapability),
  videoTranscode('videoTranscode'),
  videoSubtitleDefault('videoSubtitleDefault'),
  videoSubtitleDefaultEpisode('videoSubtitleDefaultEpisode'),
  videoSubtitleClear('videoSubtitleClear'),
  videoSidecarSubtitles(kVideoSidecarSubtitlesCapability),
  videoSidecarAudio(kVideoSidecarAudioCapability),
  discShare(kDiscShareCapability),
  videoClipExport(kVideoClipExportCapability),
  videoClipAudioDiscTitle(kVideoClipAudioDiscTitleCapability),
  videoClipAudioDiscTitleAngle(kVideoClipAudioDiscTitleAngleCapability),
  videoClipAudioDiscTitleDvd(kVideoClipAudioDiscTitleDvdCapability),
  videoClipAudioDiscTitleDvdAngle(kVideoClipAudioDiscTitleDvdAngleCapability),
  videoSubtitleBackfill('videoSubtitleBackfill'),
  videoGraphicSubtitleTrack('videoGraphicSubtitleTrack'),
  videoMetadataOrdering('videoMetadataOrdering'),
  serviceConfig('serviceConfig'),
  sourceShare(kInterconnectSourceShareFeature),
  pluginRelay(kInterconnectPluginRelayFeature),
  profileTransfer('profileTransfer'),
  bookFinishMarks('bookFinishMarks'),
  videoArchiveMarks('videoArchiveMarks'),

  /// host 替配对 client 记住它库里没有的书 / 有声书 / 视频的进度（`ProgressOnlyHost`）。
  progressOnly(kLiveLibraryProgressOnlyCapability),

  /// host 替配对 client 记住它库里没有的在线源章节式漫画的每章状态
  /// （`ProgressOnlyMangaChapterHost`）。
  progressOnlyMangaChapters(kLiveLibraryProgressOnlyMangaChaptersCapability),

  /// host 收发更新中心通知的已读 / 清除状态（`NoticeStateSyncHost`）。
  noticeStates('noticeStates'),

  /// host 按作品键回刮削元数据（`POST /api/library/metadata/works`）。没有这一位的
  /// host，client 退回按 `since` 拉（见 app 的 `sync_orchestrator/video_metadata.part.dart`）。
  videoMetadataByKeys('videoMetadataByKeys'),

  /// 有声书增量包：只传对方没有的文件（`audiobook_partial_package.dart`）。没有这一位的
  /// host，client 照旧传整包。
  audiobookPartialPackage(kAudiobookPartialPackageCapability),

  /// host 的库单项端点认不透明标识（`LibraryItemAddress`）。没有这一位的 host 会把标识当成
  /// 书名照收，client 不发给它。
  opaqueItemAddress('opaqueItemAddress'),

  /// host 收到同名新版 / 改名新版词典时整本换掉旧版并留住自己的设置（反馈 ZHr8nhs8vF）。
  /// 没有这一位的 host 会把新文件摊在旧文件上，client 不向它推更新。
  dictionaryEditions('dictionaryEditions');

  const HostCapability(this.wireKey);

  /// `liveLibrary` 里的键名。
  final String wireKey;

  /// 线上键序（[values] 的 [wireKey]）。
  static List<String> get wireKeys => <String>[
    for (final HostCapability c in values) c.wireKey,
  ];
}

/// host 对某一能力位的声明状态。
///
/// 同步维度在 host 上走不通（端点 404 / 能力位不是 true）时，靠它区分两种情形：
/// - [undeclared]：host 根本不认识这一位（或连 `/api/capabilities` 都没有）——它的
///   Fushi 比这个能力旧，升级对端就能用；
/// - [declaredOff]：host 认识这一位但说不支持（例如它的装配里没有 PDF 导入模块）——升级
///   解决不了，是那台设备的能力边界。
enum HostCapabilityState { supported, declaredOff, undeclared }

/// 一台 host 某一时刻的 `liveLibrary` 能力快照（值对象）。
///
/// 从 `GET /api/capabilities` 的解码结果构造；老 host 没有这个端点（404 / 405）时用
/// [HostCapabilities.legacyHost]：每一位都是 [HostCapabilityState.undeclared]，调用方
/// 只能靠端点自身的 404 降级。
final class HostCapabilities {
  const HostCapabilities._(
    this._modules,
    this._live, {
    required this.endpointPresent,
  });

  /// 没有 `/api/capabilities` 端点的老 host。
  static const HostCapabilities legacyHost = HostCapabilities._(
    null,
    null,
    endpointPresent: false,
  );

  /// [decoded] 是能力表的 JSON 解码结果（非对象 / 没有 `liveLibrary` 段 = 每位都未声明）。
  ///
  /// 在这里定型：顶层只留「哪些模块键声明了（值非 null）」，`liveLibrary` 分组只留
  /// 「键 → 是不是 `true`」，不把原始 JSON `Map` 留在值对象里（fushi_lints
  /// `fushi_remote_json_parse`）。
  factory HostCapabilities.fromDecoded(Object? decoded) {
    if (decoded is! Map) {
      return const HostCapabilities._(<String>{}, null, endpointPresent: true);
    }
    final Object? live = decoded[kHostCapabilityGroup];
    return HostCapabilities._(
      <String>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value != null) e.key! as String,
      },
      live is Map
          ? <String, bool>{
              for (final MapEntry<Object?, Object?> e in live.entries)
                if (e.key is String) e.key! as String: e.value == true,
            }
          : null,
      endpointPresent: true,
    );
  }

  /// [document] 是 `GET /api/capabilities` 的读取结果：解码后的 JSON，老 host（端点
  /// 404 / 405）为 null。
  @remoteJsonParser
  factory HostCapabilities.fromDocument(Object? document) => document == null
      ? HostCapabilities.legacyHost
      : HostCapabilities.fromDecoded(document);

  /// 能力表顶层声明了的模块键（值非 null）；老 host 为 null。
  final Set<String>? _modules;

  /// `liveLibrary` 分组：键 → 值是不是 `true`；分组缺失 / 老 host 为 null。
  final Map<String, bool>? _live;

  /// host 的某个模块有没有在能力表**顶层**声明（模块自己的键，如章级进度、AI 转发；
  /// 值非 null）。老 host 一律 false。顶层键的内容由各模块的 wire 文件定义、由对应
  /// 功能 client 自己解析，这里只答「声明没有」。
  bool declaresModule(String topLevelKey) =>
      _modules?.contains(topLevelKey) ?? false;

  /// host 有没有 `/api/capabilities` 端点（false = 老 host，见 [legacyHost]）。
  final bool endpointPresent;

  /// `true` → supported；键在但不是 `true` → declaredOff；键 / 分组 / 整个能力表缺失 →
  /// undeclared。
  HostCapabilityState stateOf(HostCapability capability) {
    return switch (_live?[capability.wireKey]) {
      null => HostCapabilityState.undeclared,
      true => HostCapabilityState.supported,
      false => HostCapabilityState.declaredOff,
    };
  }

  /// host 是否声明支持 [capability]（`== true`）。
  bool has(HostCapability capability) =>
      stateOf(capability) == HostCapabilityState.supported;
}
