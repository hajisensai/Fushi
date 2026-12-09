/// 来源库种类在 app 上的能力表（架构重构 E2）：每个种类属于哪个功能模块、来源页给哪些
/// 控件、计数怎么说。领域属性（允许的传输、缺失策略、条目落点、哪个宿主已接）在
/// fushi_core 的 [SourceLibraryKind] 登记里，这里不重抄；这里只放 UI 能力。
///
/// [sourceKindUiOf] 对 [SourceLibraryKind] 穷举：新加一个种类不在这里表态就编译不过；
/// 表态与登记里的「app 已接」不一致由 `source_kind_registry_alignment_test.dart` 判红。
/// 来源页、自动扫描、首页、ctl 都按这张表分派，不再按落库串比较。一个模块可以有多种
/// 来源（书库 = 书 + 有声书文件夹），模块 → 种类走 [sourceKindsOfModule]。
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
    this.addFolderTitle,
    this.addFolderHint,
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

  /// 来源级私密开关（条目挂来源外键、出站路径按来源判私密的种类才有意义）。
  final bool privacy;

  /// 「导入文件夹（仅此一次）」里「设为常驻来源」的提示语；null = 本种类没有这个入口。
  final String Function()? folderImportAsSourceHint;

  /// iOS 收件箱的子目录名（不翻译）；null = 收件箱不收本种类。
  final String? inboxFolderName;

  /// 来源页「添加来源」里本种类的本地文件夹选项标题。模块的主种类（[sourceKindsOfModule]
  /// 的第一个）为 null，用通用的「本地文件夹」；同模块的其余种类必须给（守卫
  /// `source_kind_registry_alignment_test.dart`），否则同一个选择框里分不出加的是哪种。
  final String Function()? addFolderTitle;

  /// 与 [addFolderTitle] 配套的副文案；null = 不显示。
  final String Function()? addFolderHint;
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
    // 曲目挂来源外键，来源级私密管得到（Discord 动态 / 年度总结按曲目判，散曲没有专辑、
    // 只能靠这一级；拍板 pr4659：私密是所有种类都有的）。
    privacy: true,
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
  // 拍板 design-arch-audiobook-kind（选 a）：有声书文件夹是书库模块下的第二种来源，
  // 与书来源同一个来源页 / 列表（[sourceKindsOfModule]），「添加来源」多一项。
  SourceLibraryKind.audiobook => SourceKindUi(
    module: ModuleId.books,
    countLabel: (int n) => t.media_source_count_audiobook(n: n),
    videoScrape: false,
    videoGrouping: false,
    videoDownloadTarget: false,
    pureAudioToMusic: false,
    audioCdImport: false,
    // 有声书来源里只有音频的书不导入（引擎 `importAudiobookSource` 计入缺字幕），
    // 没有书可交给转录队列；「书配上有声书音频」是书来源的能力。
    bookAudiobooks: false,
    musicSubtitleGeneration: false,
    // 正文落 `epub_books` 且带 `sourceId`，与书来源同样进排行榜 / Bangumi。
    privacy: true,
    // 「导入文件夹（仅此一次）」与收件箱是书来源的入口（书库模块的主种类）。
    folderImportAsSourceHint: null,
    inboxFolderName: null,
    addFolderTitle: () => t.media_source_add_audiobook_folder,
    addFolderHint: () => t.media_source_add_audiobook_folder_hint,
  ),
};

/// [module] 下 app 已接的来源种类，按枚举顺序；第一个是这个模块的**主种类**（导入页的
/// 「导入文件夹」「收件箱」「网络共享」都落在它上面）。来源页按这张表列出模块下全部
/// 种类的来源，「添加来源」为主种类之外的种类各多一项。没有来源的模块返回空表。
List<SourceLibraryKind> sourceKindsOfModule(ModuleId module) =>
    <SourceLibraryKind>[
      for (final SourceLibraryKind kind in SourceLibraryKind.values)
        if (sourceKindUiOf(kind)?.module == module) kind,
    ];

/// 与 [kind] 同列在一个来源页里的种类（同模块的全部种类，含它自己）；app 上没接的种类
/// 只有它自己。「添加本地文件夹」的去重与排序按这一组算：同一个根不该被书来源与有声书
/// 文件夹各登记一次、把同一批文件导入两遍。
List<SourceLibraryKind> sourceKindsListedWith(SourceLibraryKind kind) {
  final SourceKindUi? ui = sourceKindUiOf(kind);
  return ui == null
      ? <SourceLibraryKind>[kind]
      : sourceKindsOfModule(ui.module);
}

/// [mediaKind] 落库串对应的 app UI 能力；未知串或 app 上没接的种类返回 null。
SourceKindUi? sourceKindUiOfDbValue(String mediaKind) {
  final SourceLibraryKind? kind = SourceLibraryKind.tryParse(mediaKind);
  return kind == null ? null : sourceKindUiOf(kind);
}

/// 来源种类所属的功能模块；未知种类或 app 上没接的种类返回 null。
ModuleId? sourceLibraryKindModule(String mediaKind) =>
    sourceKindUiOfDbValue(mediaKind)?.module;
