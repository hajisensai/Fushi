/// 来源库种类在 app 上的能力表（架构重构 E2）：每个种类属于哪个功能模块、来源页给哪些
/// 控件、计数怎么说。领域属性（允许的传输、缺失策略、条目落点、哪个宿主已接）在
/// fushi_core 的 [SourceLibraryKind] 登记里，这里不重抄；这里只放 UI 能力。
///
/// [sourceKindUiOf] 对 [SourceLibraryKind] 穷举：新加一个种类不在这里表态就编译不过；
/// 表态与登记里的「app 已接」不一致由 `source_kind_registry_alignment_test.dart` 判红。
/// 来源页、自动扫描、首页、ctl 都按这张表分派，不再按落库串比较。
///
/// 与设计系统无关：纯数据。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

/// 一个来源种类在 app 上的 UI 能力。
final class SourceKindUi {
  const SourceKindUi({
    required this.module,
    required this.countLabel,
    required this.videoScrape,
    required this.videoGrouping,
    required this.videoDownloadTarget,
    required this.pureAudioToMusic,
    required this.audioCdImport,
    required this.bookAudiobooks,
    required this.musicSubtitleGeneration,
    required this.privacy,
    required this.folderImportAsSourceHint,
    required this.inboxFolderName,
  });

  /// 来源所属的功能模块；模块关掉时来源不显示、不自动扫描。
  final ModuleId module;

  /// 「n 本 / n 卷 / n 个视频 …」计数文案。
  final String Function(int n) countLabel;

  /// 视频刮削：扫描后自动刮削、刮削设置、刮削摘要、刮削诊断导出、刮削维护期间算忙。
  final bool videoScrape;

  /// 作品归组模式（series / folder）可选、改了要重扫。
  final bool videoGrouping;

  /// 能作视频下载的目标来源（移除时迁移下载订阅 / 在途任务）。
  final bool videoDownloadTarget;

  /// 扫到的纯音频交给音乐库、自动登记音乐来源（移除时一并移除）。
  final bool pureAudioToMusic;

  /// 选中的文件夹若是音频 CD 就抓轨导入。
  final bool audioCdImport;

  /// 书配上有声书音频：扫描排转录、显示有声书摘要。
  final bool bookAudiobooks;

  /// 本地来源可整源生成字幕（音乐）。
  final bool musicSubtitleGeneration;

  /// 来源级私密开关（会进排行榜 / Bangumi 的条目才有意义）。
  final bool privacy;

  /// 「导入文件夹（仅此一次）」里「设为常驻来源」的提示语；null = 本种类没有这个入口。
  final String Function()? folderImportAsSourceHint;

  /// iOS 收件箱的子目录名（不翻译）；null = 收件箱不收本种类。
  final String? inboxFolderName;
}

/// [kind] 在 app 上的 UI 能力；app 上没接的种类（登记里不是 [SourceKindHosted]）返回 null。
SourceKindUi? sourceKindUiOf(SourceLibraryKind kind) => switch (kind) {
  SourceLibraryKind.book => SourceKindUi(
    module: ModuleId.books,
    countLabel: (int n) => t.media_source_count_book(n: n),
    videoScrape: false,
    videoGrouping: false,
    videoDownloadTarget: false,
    pureAudioToMusic: false,
    audioCdImport: false,
    bookAudiobooks: true,
    musicSubtitleGeneration: false,
    privacy: true,
    folderImportAsSourceHint: () => t.book_import_folder_as_source_hint,
    inboxFolderName: 'Books',
  ),
  SourceLibraryKind.video => SourceKindUi(
    module: ModuleId.video,
    countLabel: (int n) => t.media_source_count_video(n: n),
    videoScrape: true,
    videoGrouping: true,
    videoDownloadTarget: true,
    pureAudioToMusic: true,
    audioCdImport: true,
    bookAudiobooks: false,
    musicSubtitleGeneration: false,
    privacy: true,
    folderImportAsSourceHint: () => t.video_import_folder_as_source_hint,
    // 视频是 `Video` 而不是 `Videos`：见 `ImportInbox.kindFolderNames` 的说明。
    inboxFolderName: 'Video',
  ),
  SourceLibraryKind.manga => SourceKindUi(
    module: ModuleId.manga,
    countLabel: (int n) => t.media_source_count_manga(n: n),
    videoScrape: false,
    videoGrouping: false,
    videoDownloadTarget: false,
    pureAudioToMusic: false,
    audioCdImport: false,
    bookAudiobooks: false,
    musicSubtitleGeneration: false,
    privacy: true,
    folderImportAsSourceHint: () => t.manga_import_folder_as_source_hint,
    inboxFolderName: 'Manga',
  ),
  SourceLibraryKind.music => SourceKindUi(
    module: ModuleId.music,
    countLabel: (int n) => t.media_source_count_music(n: n),
    videoScrape: false,
    videoGrouping: false,
    videoDownloadTarget: false,
    pureAudioToMusic: false,
    audioCdImport: false,
    bookAudiobooks: false,
    musicSubtitleGeneration: true,
    // 音乐不上传任何公开路径。
    privacy: false,
    folderImportAsSourceHint: null,
    // 视频页的 `Video` 收纯音频并交给音乐库，音乐不单列。
    inboxFolderName: null,
  ),
  SourceLibraryKind.game => SourceKindUi(
    module: ModuleId.games,
    countLabel: (int n) => t.media_source_count_game(n: n),
    videoScrape: false,
    videoGrouping: false,
    videoDownloadTarget: false,
    pureAudioToMusic: false,
    audioCdImport: false,
    bookAudiobooks: false,
    musicSubtitleGeneration: false,
    // 游戏行不挂来源外键，来源级私密管不到它们。
    privacy: false,
    folderImportAsSourceHint: null,
    // iOS 上游戏模块只是串流接收端，本机没有游戏导入管线。
    inboxFolderName: null,
  ),
  // 登记里 app 侧延后：app 的有声书随书源挂载。
  SourceLibraryKind.audiobook => null,
};

/// [mediaKind] 落库串对应的 app UI 能力；未知串或 app 上没接的种类返回 null。
SourceKindUi? sourceKindUiOfDbValue(String mediaKind) {
  final SourceLibraryKind? kind = SourceLibraryKind.tryParse(mediaKind);
  return kind == null ? null : sourceKindUiOf(kind);
}

/// 来源种类所属的功能模块；未知种类或 app 上没接的种类返回 null。
ModuleId? sourceLibraryKindModule(String mediaKind) =>
    sourceKindUiOfDbValue(mediaKind)?.module;
