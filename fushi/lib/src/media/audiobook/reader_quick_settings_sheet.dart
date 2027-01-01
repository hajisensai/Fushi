import 'dart:async';
import 'dart:io';

import 'package:fushi/src/settings/lookup_popup_preview_row.dart';
import 'package:fushi/src/utils/components/fushi_dialog_color_picker.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_illustrations.dart'
    show LyricsIllustrationCue;
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_contract.dart'
    show LyricsControlsStyle;
import 'package:fushi/src/media/audiobook/audiobook_av_sync_stepper.dart';
import 'package:fushi/src/media/audiobook/audiobook_speed_slider.dart';
import 'package:fushi/src/media/audiobook/audiobook_volume_slider.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:intl/intl.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/book_css_editor_page.dart';
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/lyrics_cue_search.dart';
import 'package:fushi/src/reader/bookmark_edit_dialog.dart';
import 'package:fushi/src/reader/favorite_highlight_color_dot.dart';
import 'package:fushi/src/reader/highlight_stroke_preview.dart';
import 'package:fushi/src/reader/highlight_stroke_style.dart';
import 'package:fushi/src/reader/reader_bookmark_logic.dart';
import 'package:fushi/src/reader/reader_navigation_hero.dart';
import 'package:fushi/src/reader/reader_navigation_widgets.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_settings_ia.dart';
import 'package:fushi/src/reader/reader_settings_preview.dart';
import 'package:fushi/src/reader/reader_settings_side_dialog.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheet;
import 'package:fushi/src/reader/ttu_toc_flatten.dart'
    show resolveCurrentTocEntry;
import 'package:fushi/src/settings/master_detail_settings_sheet.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart'
    show buildAudiobookImagePauseItem;
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_color.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

/// 面板的呈现形态。
enum ReaderQuickSettingsPresentation {
  /// 居中对话框（桌面）/ 底部 modal sheet（移动端）：主页 + 分类子页 / 宽窗 master-detail。
  sheet,

  /// 桌面端右侧抽屉「导航」：阅读进度 + 书内搜索 + 按字数跳转 + 章节列表 + 收藏。
  sideSheetNavigation,

  /// 桌面端右侧抽屉「设置」：布局显示 / 阅读操作 / 查词 三个标签页，布局页末尾
  /// 是歌词模式切换。有声书不在这里（见 [audiobookPanel]）。
  sideSheetAppearance,

  /// 桌面端居中「有声书」面板（Niratan Sasayaki 形态）：封面 + 书名 + 进度条 +
  /// 播放控制，下接「资源 / 章节 / 设置」分段。
  audiobookPanel,
}

/// 章节列表的同合集卷切换接线（BUG-2521）。[labels] 是各卷标题（与
/// [currentIndex] 同序）；[tocOf] 取某卷目录（兄弟卷在 isolate 解析、按卷缓存，
/// 不可查看的卷返回空表）；[onJump] 切到某卷（[chapterIndex] null = 按该卷保存
/// 位置打开）——切书本身由阅读器页面走完整退出链后 pushReplacement。
class ReaderTocVolumeSwitch {
  const ReaderTocVolumeSwitch({
    required this.labels,
    required this.currentIndex,
    required this.tocOf,
    required this.onJump,
  });

  final List<String> labels;
  final int currentIndex;
  final Future<List<TtuTocEntry>> Function(int volume) tocOf;
  final Future<void> Function(int volume, int? chapterIndex) onJump;
}

class ReaderQuickSettingsSheet extends StatefulWidget {
  const ReaderQuickSettingsSheet({
    required this.controller,
    required this.toc,
    required this.readerProgress,
    required this.onJumpSection,
    required this.onExitReader,
    this.readerCharOffset,
    required this.ref,
    this.pageProgress,
    this.chapterCharProgress,
    this.onThemeChanged,
    this.favoriteSentences = const [],
    this.favoritePositionLabel,
    this.onDeleteFavorite,
    this.onRecolorFavorite,
    this.onJumpToFavorite,
    this.onPlayFavorite,
    this.bookmarks = const <Bookmark>[],
    this.resolveBookmarkPage,
    this.openBookmarks = false,
    this.openPositionJump = false,
    this.onAddBookmark,
    this.onDeleteBookmark,
    this.onEditBookmark,
    this.onJumpToBookmark,
    this.bookmarkChapterLabel,
    this.bookmarkPositionLabel,
    this.showMediaNotification = true,
    this.onToggleMediaNotification,
    this.showFloatingLyric = false,
    this.onToggleFloatingLyric,
    this.floatingLyricFontSize = 20,
    this.onFloatingLyricFontSizeChanged,
    this.floatingLyricClickLookup = true,
    this.onFloatingLyricClickLookupChanged,
    this.onSearchJump,
    this.onJumpToCharOffset,
    this.charProgress,
    this.onPageMarginChanged,
    this.isFushiReader = false,
    this.epubBook,
    this.chapterLabel,
    this.onStyleChanged,
    this.lyricsMode = false,
    this.onToggleLyricsMode,
    this.onOpenLyricsControlLayout,
    this.extractDir,
    this.onReloadChapter,
    this.onLyricsReload,
    this.onAudioImport,
    this.onOpenAudiobookStudio,
    this.onPickAlignment,
    this.onTranscribe,
    this.onStopTts,
    this.onOpenTtsVoices,
    this.onSwitchTtsVoice,
    this.cueStudyOffset,
    this.onOpenStatistics,
    this.autofocusSearch = false,
    this.initialSideSheetTab = '',
    this.requestedSideSheetTab,
    this.onSideSheetTabChanged,
    this.expandedTocParents,
    this.volumeSwitch,
    this.lyricsCueSearch,
    this.audioJumpMarks,
    this.bookJumpMarks,
    this.onOpenJumpHistory,
    this.initialSubPage,
    this.presentation = ReaderQuickSettingsPresentation.sheet,
    this.onClose,
    this.coverPath,
    this.nsfw,
    this.readerPaperColors,
    super.key,
  });

  final AudiobookPlayerController? controller;
  final List<TtuTocEntry> toc;

  /// 0-indexed section index and total chapter count.
  final (int section, int total)? readerProgress;

  /// 当前章内的字符偏移（`countStudyChars` 口径，与 [TtuTocEntry.anchorCharOffset]
  /// 同尺），未知为 null。同一 spine 章下靠锚点分节的多条目录项只有它能分清
  /// 读到哪一条。
  final int? readerCharOffset;
  final (int current, int total)? pageProgress;

  /// 本章已读字数 / 总字数；目录当前章那一行的行尾百分比。null = 还没算出来。
  final (int current, int total)? chapterCharProgress;

  /// 跳到目录条目。[fragment] 是该条目的章内锚（[TtuTocEntry.fragment]），
  /// 同一 spine 章下的多个目录项只有它能区分，为 null 时就是跳到章首。
  final Future<void> Function(int sectionIndex, String? fragment) onJumpSection;
  final VoidCallback onExitReader;

  /// Riverpod ref from the reader page, forwarded to the schema-projected
  /// settings so [SettingsContext] always has a real [WidgetRef]. 面板的
  /// [AppModel] 也只从它派生（[appProvider]），与 [SettingsContext.appModel]
  /// 同源，不另传第二个入参。
  final WidgetRef ref;
  final Future<void> Function()? onThemeChanged;
  final List<FavoriteSentence> favoriteSentences;

  /// 收藏行「阅读位置」标签（如 `78.6%`）解析器，由阅读器页面用每章字符账本折算全书
  /// 进度。返回 null 时该行不显示位置（账本未就绪 / 无 sectionIndex）。
  final String? Function(FavoriteSentence fav)? favoritePositionLabel;
  final Future<void> Function(FavoriteSentence fav)? onDeleteFavorite;

  /// 给已收藏的句子改色（BUG-5081）：[color] 是收藏五色之一。页面负责落库（带颜色
  /// 时钟，同步按它取新）并给正文重新上色；为空时收藏行不出「改颜色」。
  final Future<void> Function(FavoriteSentence fav, String color)?
  onRecolorFavorite;
  final Future<void> Function(FavoriteSentence fav)? onJumpToFavorite;
  final Future<void> Function(FavoriteSentence fav)? onPlayFavorite;

  /// 本书书签（导航面板「收藏」页的「书签」段；面板内按创建时间倒序显示）。页面
  /// 在整个面板会话里持有这份列表并在 [onAddBookmark] / [onDeleteBookmark] / [onEditBookmark] 里同步
  /// 写回，面板按种类重建本组件时据此恢复最新状态。
  final List<Bookmark> bookmarks;

  /// 现取当前页的章内字符区间（判「当前页有没有书签」，见 [readerBookmarkOnPage]）；
  /// 拿不到时回 null（不判，按钮为「添加」）。书签段第一次出现时取一次，点「添加 /
  /// 移除」前再取一次——面板开着时有声书跟读 / 改排版都会挪页，不能用开面板时的快照。
  final Future<ReaderBookmarkPageRange?> Function()? resolveBookmarkPage;

  /// 打开即落在「收藏」页的「书签」段（工具栏「书签」按钮）。
  final bool openBookmarks;

  /// 打开即落在「搜索」页（「按字数跳转」段所在页；歌词模式的「进度跳转」键）。
  /// 与 [autofocusSearch] 不同：不聚焦搜索框（不弹软键盘）。
  final bool openPositionJump;

  /// 在当前页加书签并落库，返回带 id 的书签；拿不到位置时 null。为 null（书没有
  /// 稳定 uid）时整段书签不出现，「收藏」页只显示收藏句（旧形态）。
  final Future<Bookmark?> Function()? onAddBookmark;
  final Future<void> Function(Bookmark bookmark)? onDeleteBookmark;

  /// 把编辑框交回的标题 / 备注落库，返回改后的书签（没写成为 null）。为 null 时书签行
  /// 不出「编辑」。
  final Future<Bookmark?> Function(Bookmark bookmark, BookmarkTextEdit edit)?
  onEditBookmark;
  final Future<void> Function(Bookmark bookmark)? onJumpToBookmark;

  /// 书签行标题（章节名，按阅读器的目录反查）；null 时用书签存的 [Bookmark.label]。
  final String Function(Bookmark bookmark)? bookmarkChapterLabel;

  /// 书签行「在全书哪里」（如 `55.9%`），与 [favoritePositionLabel] 同一口径；返回
  /// null 时该行不显示。
  final String? Function(Bookmark bookmark)? bookmarkPositionLabel;
  final bool showMediaNotification;
  final VoidCallback? onToggleMediaNotification;
  final bool showFloatingLyric;
  final Future<bool> Function()? onToggleFloatingLyric;
  final double floatingLyricFontSize;
  final ValueChanged<double>? onFloatingLyricFontSizeChanged;
  final bool floatingLyricClickLookup;
  final ValueChanged<bool>? onFloatingLyricClickLookupChanged;
  final Future<void> Function(BookSearchResult result, String query)?
  onSearchJump;
  final Future<void> Function(int globalCharOffset)? onJumpToCharOffset;
  final (int current, int total)? charProgress;
  final VoidCallback? onPageMarginChanged;

  /// Called after any display/style setting changes so the reader can
  /// live-update CSS without a full page reload.
  final Future<void> Function()? onStyleChanged;

  final bool lyricsMode;
  final VoidCallback? onToggleLyricsMode;

  /// 「歌词模式」页的「按钮布局」：打开歌词页次要按钮的布局编辑器。null = 不显示。
  final VoidCallback? onOpenLyricsControlLayout;

  /// When true, skip AudiobookBridge JS calls and disable ttu-only features.
  final bool isFushiReader;

  final EpubBook? epubBook;

  /// 当前章节名（由阅读器页面经 TOC 反查得到），用于阅读进度区块展示。
  final String? chapterLabel;

  final String? extractDir;
  final Future<void> Function()? onReloadChapter;

  /// TODO-907: 歌词模式整页重建（切竖排/横排）。歌词页是 WebView 整页 HTML，
  /// writing-mode 改了只能重建文档（[_loadLyricsPage]），不能 live 改样式。
  final Future<void> Function()? onLyricsReload;
  final VoidCallback? onAudioImport;

  /// 「有声书工作室」（BUG-5827）：null = 本书不能进工作室（非 EPUB / 听书模块关闭 /
  /// 正文由字幕生成），对应行不渲染。判据由阅读器按 `audiobookStudioAvailable` 给。
  final VoidCallback? onOpenAudiobookStudio;

  /// 有声书面板「资源」页：选择 / 更换对齐文件（打开预填当前音频的导入对话框）。
  final VoidCallback? onPickAlignment;

  /// 有声书面板「资源」页：对当前音频做设备端转录生成字幕。null = 本机不支持。
  final VoidCallback? onTranscribe;

  /// TTS 朗读会话：停止朗读 / 打开朗读声音设置（[ReaderAudiobookPanel] 同名参数）。
  final VoidCallback? onStopTts;
  final VoidCallback? onOpenTtsVoices;

  /// TTS 朗读中快速切换声音（[ReaderAudiobookPanel.onSwitchTtsVoice]）。
  final VoidCallback? onSwitchTtsVoice;

  /// cue 可匹配坐标 → 章内学习单位偏移（[ReaderAudiobookPanel.cueStudyOffset]）。
  final StudyOffset? Function(SubtitleRematchFragment fragment)? cueStudyOffset;

  /// 导航抽屉打开即把焦点放进书内搜索框（Ctrl+F 的语义就是要搜）。
  final bool autofocusSearch;

  /// 移动端 / 窄窗主页的「阅读统计」行（打开阅读器内统计浮层）；null 不显示。
  final VoidCallback? onOpenStatistics;

  /// 设置侧板初始分页（页面记忆上次打开的 tab id；空串 / 未知 id 按
  /// [readerSettingsInitialTab] 落默认页）。
  final String initialSideSheetTab;

  /// 定向入口请求的分页（如 Aa → 更多歌词设置），优先于上次记忆；普通入口为 null。
  final String? requestedSideSheetTab;
  final ValueChanged<String>? onSideSheetTabChanged;

  /// 目录折叠状态的会话记忆（页面持有的可变集合；null 则本面板自持）。
  final Set<String>? expandedTocParents;

  /// 同合集卷切换（BUG-2521）：目录区顶部出卷 chip，看别的卷的目录不离开面板、
  /// 点别的卷的章才真正切书。null = 不在多卷合集里，目录区与从前一样。
  final ReaderTocVolumeSwitch? volumeSwitch;

  /// 歌词模式导航侧板的「搜索字幕」接线（[ReaderLyricsCueSearch]）。非 null 时
  /// 「搜索」页搜的是音频 cue 文本、点结果跳句；null = 不提供（非歌词模式走书内
  /// 正文搜索 [onSearchJump]）。
  final ReaderLyricsCueSearch? lyricsCueSearch;

  /// 「跳转记录」落点（0~1）：[audioJumpMarks] 是全书时间轴上的（有声书整书进度
  /// 条），[bookJumpMarks] 是全书字数进度上的（导航页「阅读进度」条）。每次 build
  /// 现取；null = 不画（刻度设置关闭）。
  final ({List<double> back, List<double> forward}) Function()? audioJumpMarks;
  final ({List<double> back, List<double> forward}) Function()? bookJumpMarks;

  /// 打开「跳转记录」面板（本次会话有跳转时才给）：先关本面板再打开。
  final VoidCallback? onOpenJumpHistory;

  /// TODO-1309①：打开面板时直达的子页 id（如 'location' 导航子页）。null =
  /// 默认落主菜单（窄窗）/ 默认分类（宽窗）。仅用于初始化 [_subPage]，
  /// 之后由用户导航自行覆盖。
  final String? initialSubPage;

  /// 呈现形态（桌面端右侧抽屉 vs 既有 sheet），见 [ReaderQuickSettingsPresentation]。
  final ReaderQuickSettingsPresentation presentation;

  /// 抽屉形态的关闭回调（标题行 ×）。sheet 形态不用（由外壳路由自行关闭）。
  final VoidCallback? onClose;

  /// 书籍封面文件路径（有声书面板左侧显示；null 不显示）。
  final String? coverPath;

  /// 这本书的 NSFW 宿主（拍板台 w04vrhUAaX）：进度 hero 与有声书面板的封面按
  /// 「模糊 NSFW 封面」打模糊。null = 不判定（测试 / 不可标的书）。
  final MediaNsfwTarget? nsfw;

  /// [nsfw] 非空时给封面消费端挂 NSFW 作用域（hero 的封面框 / 有声书面板读它）。
  Widget _nsfwScope(Widget child) => switch (nsfw) {
    final MediaNsfwTarget target => MediaNsfwCoverScope(
      target: target,
      child: child,
    ),
    null => child,
  };

  /// 阅读器当前主题解析出的纸色 / 正文色（设置侧板「实时预览」卡用；面板的
  /// Theme 是 app 主题，读不到 ecru 之类的阅读纸色）。每次 build 现取，换主题后
  /// 预览随之变色。null = 退回 app 主题的 surface / onSurface。
  final ({Color bg, Color fg}) Function()? readerPaperColors;

  @override
  State<ReaderQuickSettingsSheet> createState() =>
      _ReaderQuickSettingsSheetState();
}

class _ReaderQuickSettingsSheetState extends State<ReaderQuickSettingsSheet>
    with
        SettingsContextHost<ReaderQuickSettingsSheet>,
        TickerProviderStateMixin {
  ReaderFushiSource get _src => ReaderFushiSource.instance;

  /// 与 [SettingsContext.appModel] 同源：读宿主 ref 所在 ProviderScope 的 [appProvider]。
  AppModel get _appModel => widget.ref.read(appProvider);

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _charJumpController = TextEditingController();
  List<BookSearchResult> _searchResults = const [];

  /// 歌词模式「搜索字幕」的结果（[ReaderQuickSettingsSheet.lyricsCueSearch]）。
  LyricsCueTextSearch _cueSearchResult = LyricsCueTextSearch.empty;
  String _searchResultsQuery = '';
  int _searchGeneration = 0;
  bool _isSearching = false;

  /// 2026-10 体验优化：上一次书内搜索是否抛错。出错不能显示成「无结果」
  /// （用户会以为书里真没有），要给出失败提示 + 重试。
  bool _searchFailed = false;
  bool _layoutReloading = false;
  bool _exitScheduled = false;

  late String? _subPage = widget.initialSubPage;

  /// 「听书」模块是否可见。关掉时本面板不再渲染「有声书」分类（设置抽屉标签栏 +
  /// 窄窗导航行两处），即便宿主还持有一个控制器也一样——模块关掉 = 入口消失。
  bool get _listeningEnabled =>
      _appModel.moduleVisibility.isEnabled(ModuleId.listening);

  /// 桌面端右侧「设置」抽屉当前展开的分组 id（初值来自页面记忆）。
  late String _sideSheetTab = widget.initialSideSheetTab;

  /// 「设置」抽屉标签栏的控制器，仅 [ReaderQuickSettingsPresentation.sideSheetAppearance]
  /// 形态首次 build 时创建（其余形态没有标签栏）。
  TabController? _sideSheetTabController;

  /// 导航抽屉里当前章那一行的 key：打开时滚到它。
  final GlobalKey _currentTocRowKey = GlobalKey();

  /// 目录里手动展开的父节（按父节 label）；子节默认折叠，当前章所在的父节自动
  /// 展开（层级见 [readerTocHierarchy]）。
  late final Set<String> _expandedTocParents =
      widget.expandedTocParents ?? <String>{};

  /// 用户手动收起的「当前章所在父项」（它们默认自动展开）。本面板会话内有效。
  final Set<String> _collapsedTocParents = <String>{};

  /// 目录区当前查看的卷（初值 = 当前卷）。只影响列表内容，不影响阅读器。
  late int _viewedVolume = widget.volumeSwitch?.currentIndex ?? 0;

  /// 卷 chip 行「打开即把当前卷滚到中央」只做一次（之后由用户自己滚）。
  bool _volumeChipsCentered = false;

  /// 最近一次 LayoutBuilder 是否判定为宽窗。供 PopScope.canPop 读取：宽窗
  /// master-detail 下选中态非 null 也允许直接关闭（不会卡在「返回上一级」）。
  /// 纯按窗口宽高确定性判定（>= 共享常量阈值），与视频设置同条件。
  bool _isWide = false;

  late List<FavoriteSentence> _favorites = List<FavoriteSentence>.of(
    widget.favoriteSentences,
  );

  /// 书签段的本地镜像（新的在上）；加 / 删在面板里即时反映。
  late List<Bookmark> _bookmarks = readerBookmarksNewestFirst(widget.bookmarks);

  /// 本次面板会话里在当前页新加的书签：页区间快照拿不到（重锚在飞）时，它仍能让
  /// 「添加 / 移除」按钮知道当前页已有书签。
  Bookmark? _addedPageBookmark;

  /// 加 / 删书签的异步写库期间禁用按钮，防连点加出两条。
  bool _bookmarkBusy = false;

  /// 最近一次现取的当前页区间（[ReaderQuickSettingsSheet.resolveBookmarkPage]）。
  ReaderBookmarkPageRange? _bookmarkPageRange;

  /// 书签段是否已发起过首次取页区间（只在书签段真正出现时取，开设置 / 有声书面板
  /// 不多跑一次 JS 求值）。
  bool _bookmarkPageRequested = false;

  Future<ReaderBookmarkPageRange?> _refreshBookmarkPageRange() async {
    final ReaderBookmarkPageRange? range = await widget.resolveBookmarkPage
        ?.call();
    if (mounted) setState(() => _bookmarkPageRange = range);
    return range;
  }

  bool get _bookmarksEnabled => widget.onAddBookmark != null;

  /// 「收藏」页当前分段。初值：工具栏「书签」键 → 书签；没有书签段 → 收藏句；没有
  /// 书签但有收藏句 → 收藏句（老用户打开不扑空）；其余 → 书签（第一段）。
  late _ReaderFavoritesSegment _favoritesSegment = !_bookmarksEnabled
      ? _ReaderFavoritesSegment.favorites
      : widget.openBookmarks
      ? _ReaderFavoritesSegment.bookmarks
      : (_bookmarks.isEmpty && _favorites.isNotEmpty)
      ? _ReaderFavoritesSegment.favorites
      : _ReaderFavoritesSegment.bookmarks;

  /// 当前页上的书签（没有为 null）。
  Bookmark? get _currentPageBookmark {
    final Bookmark? added = _addedPageBookmark;
    if (added != null && _bookmarks.contains(added)) return added;
    return readerBookmarkOnPage(_bookmarks, _bookmarkPageRange);
  }

  Future<void> _toggleCurrentPageBookmark() async {
    if (_bookmarkBusy) return;
    setState(() => _bookmarkBusy = true);
    try {
      // 判定前现取页区间：显示的「添加 / 移除」可能是几秒前的页。
      await _refreshBookmarkPageRange();
      if (!mounted) return;
      final Bookmark? existing = _currentPageBookmark;
      if (existing != null) {
        if (!await confirmBookmarkRemoval(context, existing)) return;
        await widget.onDeleteBookmark?.call(existing);
        if (!mounted) return;
        setState(() {
          _bookmarks = List<Bookmark>.of(_bookmarks)..remove(existing);
          if (identical(_addedPageBookmark, existing)) {
            _addedPageBookmark = null;
          }
        });
        FushiToast.show(msg: t.reader_bookmark_removed);
        return;
      }
      final Bookmark? added = await widget.onAddBookmark?.call();
      if (!mounted || added == null) return;
      setState(() {
        _bookmarks = <Bookmark>[added, ..._bookmarks];
        _addedPageBookmark = added;
      });
      FushiToast.show(
        msg: t.reader_bookmark_added,
        severity: ToastSeverity.success,
      );
    } finally {
      if (mounted) setState(() => _bookmarkBusy = false);
    }
  }

  /// 编辑书签的标题 / 备注（不动位置）；改后的书签原位换进本地镜像。
  Future<void> _editBookmark(Bookmark bookmark) async {
    final BookmarkTextEdit? edit = await showBookmarkEditDialog(
      context: context,
      bookmark: bookmark,
      autoTitle: _bookmarkAutoTitle(bookmark),
    );
    if (edit == null || !mounted) return;
    final Bookmark? saved = await widget.onEditBookmark?.call(bookmark, edit);
    if (saved == null || !mounted) return;
    setState(() {
      _bookmarks = <Bookmark>[
        for (final Bookmark b in _bookmarks) identical(b, bookmark) ? saved : b,
      ];
      if (identical(_addedPageBookmark, bookmark)) _addedPageBookmark = saved;
    });
  }

  Future<void> _deleteBookmark(Bookmark bookmark) async {
    if (!await confirmBookmarkRemoval(context, bookmark)) return;
    await widget.onDeleteBookmark?.call(bookmark);
    if (!mounted) return;
    setState(() {
      _bookmarks = List<Bookmark>.of(_bookmarks)..remove(bookmark);
      if (identical(_addedPageBookmark, bookmark)) _addedPageBookmark = null;
    });
    FushiToast.show(msg: t.reader_bookmark_removed);
  }

  /// 2026-10 体验优化：收藏句删除改为「先标记 + 撤销窗口」，窗口到期（或面板
  /// 关闭）才真正调 [ReaderQuickSettingsSheet.onDeleteFavorite] 落库；此前
  /// 一点即删、无确认无撤销，与相邻的复制键只隔 4dp，误触即丢数据。
  final Map<FavoriteSentence, Timer> _pendingFavoriteDeletes =
      <FavoriteSentence, Timer>{};

  static const Duration _favoriteUndoWindow = Duration(seconds: 5);

  /// 正在改色的收藏行（行尾动作换成五个色点）；同一时刻只展开一行。
  String? _recoloringFavoriteId;

  void _toggleFavoriteRecolor(FavoriteSentence fav) {
    setState(() {
      _recoloringFavoriteId = _recoloringFavoriteId == fav.id ? null : fav.id;
    });
  }

  /// 选了新颜色：本地镜像立即换色（色条跟着变），收起色点，再交页面落库与重绘正文。
  Future<void> _recolorFavorite(FavoriteSentence fav, String color) async {
    setState(() {
      _recoloringFavoriteId = null;
      if (fav.color != color) {
        final int i = _favorites.indexOf(fav);
        if (i >= 0) {
          _favorites = List<FavoriteSentence>.of(_favorites)
            ..[i] = fav.withColor(color, DateTime.now());
        }
      }
    });
    if (fav.color == color) return;
    await widget.onRecolorFavorite?.call(fav, color);
  }

  void _markFavoriteDeleted(FavoriteSentence fav) {
    if (_pendingFavoriteDeletes.containsKey(fav)) return;
    setState(() {
      _pendingFavoriteDeletes[fav] = Timer(
        _favoriteUndoWindow,
        () => unawaited(_commitFavoriteDelete(fav)),
      );
    });
  }

  void _undoFavoriteDelete(FavoriteSentence fav) {
    final Timer? timer = _pendingFavoriteDeletes.remove(fav);
    if (timer == null) return;
    timer.cancel();
    setState(() {});
  }

  Future<void> _commitFavoriteDelete(FavoriteSentence fav) async {
    final Timer? timer = _pendingFavoriteDeletes.remove(fav);
    if (timer == null) return;
    timer.cancel();
    if (mounted) {
      setState(() {
        _favorites = List<FavoriteSentence>.of(_favorites)..remove(fav);
      });
    }
    await widget.onDeleteFavorite?.call(fav);
  }

  // Local mirror of the audiobook overlay toggles. These are NOT schema items:
  // flipping them needs reader-page side effects (overlay show/hide, permission
  // request, live floating-lyric style) that a preference-only schema item
  // cannot perform, so the rows stay bespoke and call back into the page.
  late bool _localShowFloatingLyric = widget.showFloatingLyric;
  late bool _localShowMediaNotification = widget.showMediaNotification;
  late bool _localFloatingLyricClickLookup = widget.floatingLyricClickLookup;
  late double _localFloatingLyricFontSize = widget.floatingLyricFontSize;

  @override
  void dispose() {
    // 面板关闭时仍在撤销窗口里的删除照常落库（用户没点撤销 = 确认删除）。
    for (final FavoriteSentence fav in List<FavoriteSentence>.of(
      _pendingFavoriteDeletes.keys,
    )) {
      unawaited(_commitFavoriteDelete(fav));
    }
    _sideSheetTabController?.dispose();
    _navTabController?.dispose();
    for (final ScrollController controller in _navScrollControllers.values) {
      controller.dispose();
    }
    _searchController.dispose();
    _charJumpController.dispose();
    super.dispose();
  }

  Future<void> _updateSetting(String key, Object value) async {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    switch (key) {
      case 'fontSize':
        await src.setReaderFontSize((value as num).toDouble());
      case 'lineHeight':
        await src.setReaderLineHeight((value as num).toDouble());
      case 'writingMode':
        await src.setReaderWritingMode(value as String);
        widget.onPageMarginChanged?.call();
      case 'viewMode':
        await src.setReaderViewMode(value as ReaderViewMode);
      case 'theme':
        await src.setReaderTheme(value as String);
      case 'hideFurigana':
        // 布尔开关只能表达两态：开 = hidden，关 = off（旧实现关掉落到 toggle，
        // 永远回不到显示态）。
        await src.setReaderFuriganaMode((value as bool) ? 'hidden' : 'off');
      case 'textIndentation':
        await src.setReaderTextIndentation((value as num).toDouble());
      case 'marginTop':
        await src.setReaderMarginTop((value as num).toDouble());
        widget.onPageMarginChanged?.call();
      case 'marginBottom':
        await src.setReaderMarginBottom((value as num).toDouble());
        widget.onPageMarginChanged?.call();
      case 'marginLeft':
        await src.setReaderMarginLeft((value as num).toDouble());
        widget.onPageMarginChanged?.call();
      case 'marginRight':
        await src.setReaderMarginRight((value as num).toDouble());
        widget.onPageMarginChanged?.call();
      case 'pageSpread':
        await src.setReaderPageSpread(value as ReaderPageSpread);
      case 'spreadMode':
        await src.setReaderSpreadMode(value as String);
      case 'spreadDirection':
        await src.setReaderSpreadDirection(value as String);
      case 'enableVerticalFontKerning':
        await src.setReaderEnableVerticalFontKerning(value as bool);
      case 'enableFontVPAL':
        await src.setReaderEnableFontVPAL(value as bool);
      case 'verticalTextOrientation':
        await src.setReaderVerticalTextOrientation(value as String);
      case 'enableTextJustification':
        await src.setReaderEnableTextJustification(value as bool);
      case 'prioritizeReaderStyles':
        await src.setReaderPrioritizeReaderStyles(value as bool);
    }
    if (widget.isFushiReader) {
      const layoutKeys = {
        'writingMode',
        'viewMode',
        'pageSpread',
        'spreadMode',
        'spreadDirection',
        'prioritizeReaderStyles',
      };
      if (layoutKeys.contains(key)) {
        await _reloadLayoutLive();
      } else {
        await widget.onStyleChanged?.call();
      }
    }
  }

  Future<void> _reloadLayoutLive() async {
    final Future<void> Function()? reload = widget.onReloadChapter;
    if (reload == null || _layoutReloading) return;
    _layoutReloading = true;
    try {
      await reload();
    } finally {
      _layoutReloading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    switch (widget.presentation) {
      case ReaderQuickSettingsPresentation.sideSheetNavigation:
        return _buildNavigationSideSheet(context, theme);
      case ReaderQuickSettingsPresentation.sideSheetAppearance:
        return _buildAppearanceSideSheet(context, theme);
      case ReaderQuickSettingsPresentation.audiobookPanel:
        return _buildAudiobookPanel(context, theme);
      case ReaderQuickSettingsPresentation.sheet:
        break;
    }

    return FushiMasterDetailSettingsSheet(
      // 宽窗 master-detail：选中态始终有值（默认 appearance），返回键应直接关
      // 弹窗而非退回「未选中」；窄窗 push 时保留原「先回主页」语义。
      subPageActive: _subPage != null,
      onPopToParent: () => setState(() => _subPage = null),
      isWide: _isWide,
      onWideChanged: (bool wide) => _isWide = wide,
      narrowKey: () => ValueKey<String>(_subPage ?? 'main'),
      // 窄窗 padding：水平 page + gap/2，底部叠 card + gap + 键盘 inset（与视频不同，
      // 视频用 page + gap，不可统一；底部走共享公式
      // [FushiMasterDetailSettingsSheet.paneInsets]）。
      narrowPadding: (BuildContext context, BoxConstraints constraints) {
        return FushiMasterDetailSettingsSheet.paneInsets(
          context,
          horizontal: tokens.spacing.page + tokens.spacing.gap / 2,
          top: tokens.spacing.gap / 2,
        );
      },
      // 窄窗（含全部手机 bottom sheet）：维持现有 push 行为，外观仍内联。
      narrowChild: (BuildContext context, BoxConstraints constraints) {
        return _subPage != null
            ? _buildSubPage(context, theme)
            : _buildMainPage(context, theme);
      },
      // 宽窗不再有 master-detail：平板宽窗在到达本面板之前就被路由到左右抽屉
      // （readerUsesSideSheets），这里只保留外壳要求的回调，兜底铺同一份窄窗内容。
      wideBuilder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          key: ValueKey<String>(_subPage ?? 'main'),
          padding: FushiMasterDetailSettingsSheet.paneInsets(
            context,
            horizontal: tokens.spacing.page + tokens.spacing.gap / 2,
            top: tokens.spacing.gap / 2,
          ),
          child: _subPage != null
              ? _buildSubPage(context, theme)
              : _buildMainPage(context, theme),
        );
      },
    );
  }

  VoidCallback _sideSheetClose(BuildContext context) =>
      widget.onClose ?? () => Navigator.of(context).maybePop();

  /// 导航侧板此次出现的分页：目录（有目录 / 多卷时）/ 收藏（恒在，空时给空态）/
  /// 搜索（书内搜索或按字数跳转可用时；歌词模式两者都不传，改由字幕搜索
  /// [ReaderQuickSettingsSheet.lyricsCueSearch] 撑起这一页）。
  late final List<_ReaderNavTab> _navTabs = <_ReaderNavTab>[
    if (widget.toc.isNotEmpty || widget.volumeSwitch != null)
      _ReaderNavTab.contents,
    _ReaderNavTab.favorites,
    if ((widget.epubBook != null && widget.onSearchJump != null) ||
        widget.onJumpToCharOffset != null ||
        widget.lyricsCueSearch != null)
      _ReaderNavTab.search,
  ];

  TabController? _navTabController;

  /// 导航侧板各页自己的滚动位置：滚动条（[FushiScrollbar]）拖的就是它。每页一个——三页
  /// 都活在同一个 TabBarView 里，切页转场中两页同时在场，共用一个会挂上两个滚动视图。
  late final Map<_ReaderNavTab, ScrollController> _navScrollControllers =
      <_ReaderNavTab, ScrollController>{
        for (final _ReaderNavTab tab in _navTabs) tab: ScrollController(),
      };

  /// 导航侧板「打开即滚到当前章」只做一次（之后由用户自己滚）。
  bool _scrolledToCurrentTocRow = false;

  TabController _ensureNavTabController() {
    final TabController? existing = _navTabController;
    if (existing != null) return existing;
    // Ctrl+F（autofocusSearch）直达搜索页；其余落目录（没有目录时落第一页）。
    // 工具栏「书签」键直达「收藏」页（分段初值见 [_favoritesSegment]）。
    final int initial = widget.openBookmarks
        ? _navTabs.indexOf(_ReaderNavTab.favorites)
        : widget.autofocusSearch || widget.openPositionJump
        ? _navTabs.indexOf(_ReaderNavTab.search)
        : 0;
    return _navTabController = TabController(
      length: _navTabs.length,
      initialIndex: initial < 0 ? 0 : initial,
      animationDuration: fushiMotionDuration(context, FushiMotion.medium),
      vsync: this,
    );
  }

  String _navTabLabel(_ReaderNavTab tab) => switch (tab) {
    _ReaderNavTab.contents => t.reader_nav_tab_contents,
    // 计数 = 书签 + 收藏句（两段同在这一页）。
    _ReaderNavTab.favorites =>
      _favoritesTabCount == 0
          ? t.reader_nav_tab_favorites
          : '${t.reader_nav_tab_favorites} $_favoritesTabCount',
    _ReaderNavTab.search => t.reader_nav_tab_search,
  };

  /// 「导航」侧板（宽窗贴左 / 窄窗底部 sheet）：页头下固定色块 + 分页
  /// 标签（目录 / 收藏 / 搜索），每页各自滚动。目录打开即滚到当前章那一行；当前章
  /// 整行高亮（[_InBookTocRow]）；搜索结果带命中前后文（[_InBookSearchResultRow]）。
  Widget _buildNavigationSideSheet(BuildContext context, ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TabController controller = _ensureNavTabController();
    // 打开即滚到当前章那一行（只在首次 build 后做一次；行不存在 / 目录页不在场
    // 时 no-op）。只滚**最近**的那层纵向滚动视图：Scrollable.ensureVisible 会连带
    // 把外层横向的 TabBarView 也按 alignment 对齐，页面被拽离整页位置后又被
    // 吸附回去，来回打架永不落定。
    if (!_scrolledToCurrentTocRow) {
      _scrolledToCurrentTocRow = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final BuildContext? rowContext = _currentTocRowKey.currentContext;
        if (rowContext == null || !mounted) return;
        final ScrollableState? scrollable = Scrollable.maybeOf(rowContext);
        final RenderObject? row = rowContext.findRenderObject();
        if (scrollable == null || row == null) return;
        scrollable.position.ensureVisible(
          row,
          alignment: 0.3,
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
        );
      });
    }
    final EdgeInsets pagePadding = ReaderSideSheet.defaultPadding.copyWith(
      top: tokens.spacing.gap + tokens.spacing.gap / 2,
      left: tokens.spacing.page - tokens.spacing.gap / 2,
      right: tokens.spacing.page - tokens.spacing.gap / 2,
    );
    // 滚动时出现、停下后淡出，手指也能拖（几百章的目录一拖到底，反馈 xwKQQxssPi）。拇指
    // 画在页右边距里（[pagePadding] 比拇指 + 外边距宽），不压行尾的页码。
    Widget page(_ReaderNavTab tab, Widget child) => FushiScrollbar(
      key: ValueKey<String>('fushi_nav_scrollbar_${tab.name}'),
      controller: _navScrollControllers[tab]!,
      thumbVisibility: false,
      child: SingleChildScrollView(
        key: PageStorageKey<String>('fushi_nav_tab_${tab.name}'),
        controller: _navScrollControllers[tab],
        padding: pagePadding,
        child: FushiEntranceScope(
          child: FushiStaggeredEntrance(index: 0, child: child),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 矮面板（底部 sheet 半屏档 / 横屏手机）：进度 hero 收成单行，把高度
        // 让给列表。sheet 拖到另一档时外壳按新高度重新布局，这里随之换档。
        final bool compact =
            constraints.maxHeight.isFinite &&
            constraints.maxHeight < kReaderNavCompactHeroBelow;
        return ReaderSideSheet(
          title: t.section_navigation,
          onClose: _sideSheetClose(context),
          scrollable: false,
          bottom: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.page,
                  tokens.spacing.gap / 2,
                  tokens.spacing.page,
                  tokens.spacing.gap + tokens.spacing.gap / 2,
                ),
                child: FushiAnimatedSize(
                  duration: fushiMotionDuration(context, FushiMotion.medium),
                  curve: FushiMotion.release,
                  alignment: Alignment.topCenter,
                  child: _buildNavProgressCard(context, compact: compact),
                ),
              ),
              if (_buildJumpHistoryEntry(context) case final Widget entry)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.spacing.page,
                    0,
                    tokens.spacing.page,
                    tokens.spacing.gap / 2,
                  ),
                  child: entry,
                ),
              if (_navTabs.length > 1)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.spacing.page,
                    0,
                    tokens.spacing.page,
                    tokens.spacing.gap / 2,
                  ),
                  child: ReaderPanelControlledTabs(
                    key: const ValueKey<String>('fushi_nav_tabs'),
                    controller: controller,
                    padding: EdgeInsets.zero,
                    tabs: <({String label, Key? key})>[
                      for (final _ReaderNavTab tab in _navTabs)
                        (
                          label: _navTabLabel(tab),
                          key: ValueKey<String>('reader-nav-tab-${tab.name}'),
                        ),
                    ],
                  ),
                ),
            ],
          ),
          child: TabBarView(
            controller: controller,
            children: <Widget>[
              for (final _ReaderNavTab tab in _navTabs)
                switch (tab) {
                  _ReaderNavTab.contents => page(
                    tab,
                    _buildTocSection(context, theme),
                  ),
                  _ReaderNavTab.favorites => page(
                    tab,
                    _buildFavoritesTabPage(context, theme),
                  ),
                  _ReaderNavTab.search => page(tab, _buildNavSearchPage(theme)),
                },
            ],
          ),
        );
      },
    );
  }

  int get _favoritesTabCount =>
      _favorites.length + (_bookmarksEnabled ? _bookmarks.length : 0);

  /// 「收藏」页：顶部全宽分段「书签 | 收藏句子」，下面按分段显示各自的列表 / 空态；
  /// 切分段交叉淡入（时长走 [fushiMotionDuration]，墨水屏 / 减弱动态效果归零）。
  /// 没有书签段（书没有稳定 uid）时与旧形态一致：只有收藏句。
  Widget _buildFavoritesTabPage(BuildContext context, ThemeData theme) {
    if (!_bookmarksEnabled) return _buildFavoriteSentencesBody(context, theme);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          key: const ValueKey<String>('fushi_nav_favorites_segments'),
          width: double.infinity,
          child: ReaderPanelTabs<_ReaderFavoritesSegment>(
            padding: EdgeInsets.zero,
            showIcons: false,
            tabs: <ReaderPanelTab<_ReaderFavoritesSegment>>[
              ReaderPanelTab<_ReaderFavoritesSegment>(
                value: _ReaderFavoritesSegment.bookmarks,
                label: t.reader_nav_segment_bookmarks,
              ),
              ReaderPanelTab<_ReaderFavoritesSegment>(
                value: _ReaderFavoritesSegment.favorites,
                label: t.reader_nav_segment_favorites,
              ),
            ],
            selected: _favoritesSegment,
            onChanged: (_ReaderFavoritesSegment v) =>
                setState(() => _favoritesSegment = v),
          ),
        ),
        SizedBox(height: tokens.spacing.gap + tokens.spacing.gap / 2),
        AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          switchInCurve: FushiMotion.enter,
          switchOutCurve: FushiMotion.exit,
          layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
            alignment: Alignment.topCenter,
            children: <Widget>[...previous, if (current != null) current],
          ),
          child: KeyedSubtree(
            key: ValueKey<_ReaderFavoritesSegment>(_favoritesSegment),
            child: FushiEntranceScope(
              child: switch (_favoritesSegment) {
                _ReaderFavoritesSegment.bookmarks => _buildBookmarksBody(
                  context,
                  theme,
                ),
                _ReaderFavoritesSegment.favorites =>
                  _buildFavoriteSentencesBody(context, theme),
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 收藏句分段：列表或空态（旧「收藏」页的全部内容）。
  Widget _buildFavoriteSentencesBody(BuildContext context, ThemeData theme) {
    if (_favorites.isEmpty) {
      return _buildNavEmptyState(
        theme,
        icon: FushiIcons.star,
        message: t.reader_nav_favorites_empty,
      );
    }
    return _buildFavoritesSection(context, theme);
  }

  /// 书签分段：顶部「添加 / 移除书签」（按当前页有没有书签切换）+ 书签列表（新的在
  /// 上，错峰进场）或空态。
  Widget _buildBookmarksBody(BuildContext context, ThemeData theme) {
    if (!_bookmarkPageRequested) {
      _bookmarkPageRequested = true;
      unawaited(Future<void>.microtask(_refreshBookmarkPageRange));
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool onPage = _currentPageBookmark != null;
    final DateFormat fmt = DateFormat('MM/dd HH:mm');
    final Widget toggle = FushiListItem(
      key: const ValueKey<String>('fushi_nav_bookmark_toggle'),
      onTap: _bookmarkBusy
          ? null
          : () => unawaited(_toggleCurrentPageBookmark()),
      leading: FushiIcon(
        onPage
            ? FushiIcons.filled(FushiIcons.bookmark)
            : FushiIcons.bookmarkAdd,
        size: 22,
      ),
      title: Text(
        onPage ? t.reader_bookmark_remove : t.reader_nav_bookmark_add_here,
      ),
      titleMaxLines: 2,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiStaggeredEntrance(index: 0, child: toggle),
        SizedBox(height: tokens.spacing.gap + tokens.spacing.gap / 2),
        if (_bookmarks.isEmpty)
          FushiStaggeredEntrance(
            index: 1,
            child: _buildNavEmptyState(
              theme,
              icon: FushiIcons.bookmarks,
              message: t.reader_bookmarks_empty,
            ),
          )
        else
          ReaderPanelCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final (int i, Bookmark bookmark) in _bookmarks.indexed)
                  FushiStaggeredEntrance(
                    index: i + 1,
                    child: _InBookBookmarkRow(
                      key: ValueKey<String>(
                        'in_book_bookmark_${bookmark.id ?? bookmark.createdAt.millisecondsSinceEpoch}',
                      ),
                      title: _bookmarkTitle(bookmark),
                      note: bookmark.note,
                      meta: _bookmarkMetaLabel(bookmark, fmt),
                      position: widget.bookmarkPositionLabel?.call(bookmark),
                      // 正文批注不走书签编辑（它的内容整段在 label 里，见
                      // [isReaderAnnotation]）。
                      onEdit:
                          widget.onEditBookmark == null ||
                              isReaderAnnotation(bookmark.label)
                          ? null
                          : () => unawaited(_editBookmark(bookmark)),
                      onJump: widget.onJumpToBookmark == null
                          ? null
                          : () async {
                              Navigator.of(context).pop();
                              await widget.onJumpToBookmark?.call(bookmark);
                            },
                      onDelete: () => unawaited(_deleteBookmark(bookmark)),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  String _bookmarkTitle(Bookmark bookmark) {
    // 选区批注以多行书签标题持久化，章节重命名不能覆盖用户写的内容。
    if (isReaderAnnotation(bookmark.label)) return bookmark.label;
    return bookmark.customTitle ?? _bookmarkAutoTitle(bookmark);
  }

  /// 没改过名时显示的标题：现查的章节名，查不到用存下的 label。
  String _bookmarkAutoTitle(Bookmark bookmark) {
    final String? resolved = widget.bookmarkChapterLabel?.call(bookmark);
    if (resolved != null && resolved.isNotEmpty) return resolved;
    return bookmark.label.isEmpty ? t.untitled_chapter : bookmark.label;
  }

  /// 书签行副标题：「第 N/M 页 · 时间」（连续模式没有页码，只报时间）。改过名的书签
  /// 前面补上章节名——标题里已经看不出它在哪一章。
  String _bookmarkMetaLabel(Bookmark bookmark, DateFormat fmt) {
    final int? page = bookmark.pageInChapter;
    final int? total = bookmark.totalPagesInChapter;
    return <String>[
      if (bookmark.customTitle != null) _bookmarkAutoTitle(bookmark),
      if (page != null)
        t.reader_bookmark_page_label(
          page: total != null && total > 0 ? '$page/$total' : '$page',
        ),
      fmt.format(bookmark.createdAt),
    ].join(' · ');
  }

  /// 歌词模式：搜索页搜的是字幕（音频 cue），不是正文。
  bool get _cueSearchActive => widget.lyricsCueSearch != null;

  /// 搜索页：书内搜索（结果带上下文）+ 按字数跳转；歌词模式下是字幕搜索。用法
  /// 写在输入框的提示里，不再另放空态图。
  Widget _buildNavSearchPage(ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool canSearch =
        _cueSearchActive ||
        (widget.epubBook != null && widget.onSearchJump != null);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (canSearch) _buildSearchSection(theme),
        if (widget.onJumpToCharOffset != null) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          _buildCharJumpSection(theme),
        ],
      ],
    );
  }

  /// 分页空态：形状底大图标 + 一句说明（[ReaderPanelEmpty]）。
  Widget _buildNavEmptyState(
    ThemeData theme, {
    required IconData icon,
    required String message,
  }) {
    return ReaderPanelEmpty(icon: icon, message: message);
  }

  /// 导航页头下的色块：封面、章名、第几章 · 第几页、全书百分比，读数行是字数与音频
  /// 时间。缺哪项就不画哪项；章名缺失时标题用「阅读进度」。[compact] = 矮面板单行档。
  Widget _buildNavProgressCard(BuildContext context, {bool compact = false}) {
    final (int, int)? rp = widget.readerProgress;
    final (int, int)? cp = widget.charProgress;
    final (int, int)? pp = widget.pageProgress;
    final double? fraction = cp != null && cp.$2 > 0
        ? cp.$1 / cp.$2
        : rp != null && rp.$2 > 0
        ? (rp.$1 + 1) / rp.$2
        : null;
    final String chapter = widget.chapterLabel?.trim() ?? '';
    final AudiobookPlayerController? ctrl = widget.controller;
    final String position = <String>[
      if (rp != null && rp.$2 > 0)
        t.reader_nav_progress_chapter(current: rp.$1 + 1, total: rp.$2),
      if (pp != null && pp.$2 > 0)
        t.page_progress(current: pp.$1, total: pp.$2),
    ].join(' · ');
    if (fraction == null &&
        chapter.isEmpty &&
        position.isEmpty &&
        ctrl == null) {
      return const SizedBox.shrink();
    }
    final NumberFormat count = NumberFormat.decimalPattern();
    final String? cover = widget.coverPath;
    return widget._nsfwScope(
      ReaderNavigationHero(
        title: chapter.isEmpty ? t.reading_progress : chapter,
        subtitle: position,
        cover: cover == null
            ? null
            : Image(
                image: resizedFileImage(File(cover), width: 160),
                fit: BoxFit.cover,
                errorBuilder: (BuildContext context, _, __) => ColoredBox(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                ),
              ),
        fraction: fraction,
        percentDecimals: 1,
        jumpMarks: widget.bookJumpMarks?.call(),
        compact: compact,
        footer: <Widget>[
          if (cp != null && cp.$2 > 0)
            Text(
              t.reader_nav_progress_chars(
                current: count.format(cp.$1),
                total: count.format(cp.$2),
              ),
            ),
          if (ctrl != null)
            ListenableBuilder(
              listenable: ctrl,
              builder: (BuildContext context, _) => Text(
                t.reader_nav_progress_audio(
                  // 汇点：导航色块里的音频时间显示。
                  position: FushiTimeFormat.clock(
                    Duration(milliseconds: ctrl.globalPosition.sinkMs),
                  ),
                  duration: FushiTimeFormat.clock(ctrl.totalDuration),
                ),
                key: const ValueKey<String>('reader_nav_progress_audio'),
              ),
            ),
        ],
      ),
    );
  }

  /// 本次打开设置侧板出现的标签页（打开时定型：切歌词 / 书籍模式会关掉面板重开）。
  /// 信息架构（按任务分组、常用置顶、高级折叠）见 reader_settings_ia.dart。
  late final List<ReaderSettingsTab> _settingsTabs = readerSettingsTabs(
    lyricsMode: widget.lyricsMode,
    listeningEnabled: _listeningEnabled,
    lyricsAvailable:
        widget.onToggleLyricsMode != null &&
        (widget.controller != null || widget.lyricsMode),
  );

  TabController _ensureSideSheetTabController() {
    final TabController? existing = _sideSheetTabController;
    if (existing != null) return existing;
    final List<ReaderSettingsTab> tabs = _settingsTabs;
    final ReaderSettingsTab initial = readerSettingsInitialTab(
      tabs,
      remembered: _sideSheetTab,
      lyricsMode: widget.lyricsMode,
      requested: widget.requestedSideSheetTab,
    );
    final TabController controller = TabController(
      length: tabs.length,
      initialIndex: tabs.indexOf(initial),
      animationDuration: fushiMotionDuration(context, FushiMotion.medium),
      vsync: this,
    );
    controller.addListener(() {
      // 点标签时动画开始、结束各通知一次，只认落定后那次；滑动切页只通知落定。
      if (controller.indexIsChanging) return;
      final String id = tabs[controller.index].id;
      if (id == _sideSheetTab) return;
      // 换页由 TabBarView 自己完成，这里只记账、交给页面记忆，不必重建整个面板。
      _sideSheetTab = id;
      widget.onSideSheetTabChanged?.call(id);
    });
    return _sideSheetTabController = controller;
  }

  /// 「阅读设置」侧板（宽窗贴边 / 窄窗底部 sheet，外壳见 [showReaderSideSheet]）：
  /// 标题下固定一条标签栏——主题与字体 / 排版 / 翻页与手势 / 有声书 / 查词 /
  /// 歌词模式（按任务分组，[readerSettingsTabs]）。每页各自滚动、切走再切回保留
  /// 滚动位置；页内常用小节展开置顶、高级小节默认折叠（[kReaderSettingsSections]）。
  /// 有声书的传输（播放 / 上下句 / 章节）在它自己的面板
  /// （[ReaderQuickSettingsPresentation.audiobookPanel]），播放设置在本面板「有声书」页。
  Widget _buildAppearanceSideSheet(BuildContext context, ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<ReaderSettingsTab> tabs = _settingsTabs;
    final TabController controller = _ensureSideSheetTabController();
    return ReaderSideSheet(
      title: t.reader_settings_section,
      subtitle: widget.lyricsMode ? t.lyrics_mode : null,
      headerActions: const <Widget>[ReaderSettingsSideButton()],
      onClose: _sideSheetClose(context),
      scrollable: false,
      // 与漫画 / 视频 / 音乐面板同一个分段组件；与下方 TabBarView 共用 controller。
      bottom: ReaderPanelControlledTabs(
        key: const ValueKey<String>('fushi_side_sheet_tabs'),
        controller: controller,
        tabs: <({String label, Key? key})>[
          for (final ReaderSettingsTab tab in tabs)
            (
              label: tab.label,
              key: ValueKey<String>('reader-settings-tab-${tab.id}'),
            ),
        ],
      ),
      child: TabBarView(
        controller: controller,
        children: <Widget>[
          // 每页一个独立滚动视图（PageStorageKey 记住各自的滚动位置）；页面离屏即
          // 卸载，切换时整棵内容子树重建，不会复用上一页同位置 Element 的
          // Switch / Segmented 动画副作用。
          for (final ReaderSettingsTab tab in tabs)
            _withPinnedPreview(
              tab,
              SingleChildScrollView(
                key: PageStorageKey<String>('fushi_side_sheet_tab_${tab.id}'),
                padding: ReaderSideSheet.defaultPadding.copyWith(
                  top: tokens.spacing.gap + tokens.spacing.gap / 2,
                ),
                // 内容自成重绘边界：SingleChildScrollView 的子树不是边界，滚动每帧
                // 都要把整页设置重录一遍；隔开后滚动只平移已录好的层。Android 上
                // 面板压在 Hybrid Composition 的正文 WebView 之上，每帧 UI 线程省下
                // 的这段直接决定滚动跟不跟手。
                child: RepaintBoundary(
                  child: _buildSettingsTabContent(context, tab),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 「查词」页把缩小版弹窗预览钉在页顶：改下面任何一项都看得到弹窗变成什么样，往下滚也不走。
  Widget _withPinnedPreview(ReaderSettingsTab tab, Widget scroll) {
    if (tab != ReaderSettingsTab.lookup) return scroll;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        RepaintBoundary(
          child: buildLookupPopupPreview(
            _settingsContext(),
            module: ModuleId.books,
          ),
        ),
        const FushiDividerControl(height: 1),
        Expanded(child: scroll),
      ],
    );
  }

  /// 一个设置标签页的内容：面板自绘块（预览 / 主题 / 歌词专属控件）+ 该页的
  /// schema 小节（[buildReaderSettingsSections]）。各块错峰进场
  /// （[FushiEntranceScope]，墨水屏 / 减弱动态效果下瞬时出现）。
  Widget _buildSettingsTabContent(BuildContext context, ReaderSettingsTab tab) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<Widget> blocks = switch (tab) {
      ReaderSettingsTab.lyrics => _buildLyricsTabBlocks(context),
      _ => <Widget>[
        if (tab == ReaderSettingsTab.appearance) ...<Widget>[
          if (!widget.lyricsMode)
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap * 2),
              child: _buildReaderPreview(),
            ),
          _buildThemeSelectorSection(),
        ],
        // 有声书的播放设置（音量 / 速度 / 延迟 / 插图暂停 / 跳转方式 / 播放条 /
        // 换音频）置于「有声书」页顶：它们原在有声书面板的「设置」子页签，与本页
        // 重复入口，2026-10-09 起只留这一处（面板只剩章节）。
        if (tab == ReaderSettingsTab.listening)
          _buildAudiobookSettingsSection(Theme.of(context)),
        _buildReaderTabSchema(tab),
        if (tab == ReaderSettingsTab.appearance && widget.extractDir != null)
          _buildBookCssEditorSection(),
      ],
    };
    return FushiEntranceScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (int i, Widget block) in blocks.indexed)
            FushiStaggeredEntrance(index: i, child: block),
        ],
      ),
    );
  }

  /// 某标签页的 schema 小节（常用展开 / 高级折叠），按设计系统选渲染器。
  Widget _buildReaderTabSchema(ReaderSettingsTab tab) {
    final SettingsContext settingsContext = _settingsContext();
    // 预览已经钉在页顶（[_withPinnedPreview]），不在滚动的小节里再画一份。
    final Map<ReaderGroup, List<SettingsItem>> items =
        <ReaderGroup, List<SettingsItem>>{
          for (final MapEntry<ReaderGroup, List<SettingsItem>> group
              in collectReaderItems(settingsContext).entries)
            group.key: <SettingsItem>[
              for (final SettingsItem item in group.value)
                if (item.id != kLookupPopupPreviewItemId) item,
            ],
        };
    return _buildSettingsDestinationContent(
      settingsContext,
      SettingsDestination(
        id: SettingsDestinationId.readerQuickSettings,
        title: tab.label,
        icon: FushiIcons.settings,
        sections: buildReaderSettingsSections(
          items,
          tab,
          listeningTab: _settingsTabs.contains(ReaderSettingsTab.listening),
        ),
      ),
    );
  }

  /// 「主题与字体」页顶的实时预览卡：阅读纸色 + 正文色画一段样文，字号 / 字重 /
  /// 行高 / 横竖排随设置即时变化（schema 行改值经 SettingsContext.refresh 重建本
  /// 面板，预览随之重读 [ReaderFushiSource] 的现值）。
  Widget _buildReaderPreview() {
    final ({Color bg, Color fg})? paper = widget.readerPaperColors?.call();
    final ColorScheme cs = Theme.of(context).colorScheme;
    return ReaderSettingsPreviewCard(
      sample: t.reader_panel_preview_sample,
      label: t.reader_panel_preview_title,
      background: paper?.bg ?? cs.surface,
      foreground: paper?.fg ?? cs.onSurface,
      readerFontSize: _src.readerFontSize,
      lineHeight: _src.readerLineHeight,
      fontWeight: _src.readerFontWeight,
      vertical: _src.readerWritingMode.startsWith('vertical'),
    );
  }

  /// 「歌词模式」页：模式切换置顶，其后是歌词页专属控件按任务分三组——
  /// 文字与颜色（字号 / 文字色 / 当前行高亮色）、版式与边距（竖排 / 四边距，
  /// 默认折叠）、听力（模糊）。这些都不是 schema 项：它们写歌词专属的
  /// `setLyrics*`，并经 onStyleChanged / onLyricsReload 实时作用到歌词页。
  List<Widget> _buildLyricsTabBlocks(BuildContext context) {
    return <Widget>[
      if (widget.onToggleLyricsMode != null)
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsNavigationRow(
              key: const ValueKey<String>('fushi_lyrics_mode_toggle'),
              title: widget.lyricsMode ? t.book_mode : t.lyrics_mode,
              subtitle: widget.lyricsMode
                  ? t.reader_panel_lyrics_exit_hint
                  : t.reader_panel_lyrics_switch_hint,
              icon: widget.lyricsMode
                  ? FushiIcons.readingMode
                  : FushiIcons.lyrics,
              showIcon: true,
              onTap: () {
                Navigator.of(context).pop();
                widget.onToggleLyricsMode!();
              },
            ),
          ],
        ),
      AdaptiveSettingsSection(
        key: const ValueKey<String>('reader_panel_lyrics_text'),
        title: t.reader_panel_lyrics_section_text,
        children: <Widget>[
          _lyricsFontSizeRow(),
          _buildLyricsTextColorRow(context),
          _buildLyricsHighlightColorRow(context),
          _lyricsSweepRow(),
          _lyricsSkippedTextRow(),
        ],
      ),
      AdaptiveSettingsSection(
        key: const ValueKey<String>('reader_panel_lyrics_layout'),
        title: t.reader_panel_lyrics_section_layout,
        titlePlacement: SettingsSectionTitlePlacement.inside,
        collapsible: true,
        initiallyExpanded: false,
        children: <Widget>[_lyricsVerticalRow(), ..._lyricsMarginRows()],
      ),
      AdaptiveSettingsSection(
        key: const ValueKey<String>('reader_panel_lyrics_listening'),
        title: t.reader_panel_lyrics_section_listening,
        children: <Widget>[
          _lyricsBlurRow(),
          // 插图提示方式 + 停留秒数（「图片暂停」是全局听书设置，与「有声书」页的
          // 那一行是同一个 schema 定义）。
          _lyricsIllustrationCueRow(),
          ..._imagePauseRows(),
        ],
      ),
      // 播放控件布局（新版 / 经典）：MD3 与 Apple 两套设计系统都读它。
      AdaptiveSettingsSection(
        key: const ValueKey<String>('reader_panel_lyrics_controls'),
        children: <Widget>[_lyricsControlsStyleRow()],
      ),
      if (widget.onOpenLyricsControlLayout != null)
        AdaptiveSettingsSection(
          children: <Widget>[
            AdaptiveSettingsNavigationRow(
              key: const ValueKey<String>('reader_lyrics_control_layout'),
              title: t.lyrics_control_layout,
              subtitle: t.lyrics_control_layout_hint,
              icon: FushiIcons.dashboardCustomize,
              showIcon: true,
              onTap: () {
                // 先关设置面板再开编辑器：编辑器是同一外壳的侧板，叠两层没意义。
                Navigator.of(context).pop();
                widget.onOpenLyricsControlLayout!();
              },
            ),
          ],
        ),
    ];
  }

  /// 桌面端居中「有声书」面板：外壳与章节列表在 [ReaderAudiobookPanel]；播放设置
  /// （音量 / 速度 / 延迟等）在「阅读设置 › 有声书」页（[_buildSettingsTabContent]）。
  Widget _buildAudiobookPanel(BuildContext context, ThemeData theme) {
    return ReaderSideSheet(
      title: t.section_audiobook,
      scrollable: false,
      onClose: _sideSheetClose(context),
      child: _buildAudiobookPanelBody(context),
    );
  }

  Widget _buildAudiobookPanelBody(BuildContext context) {
    return widget._nsfwScope(_buildAudiobookPanelInner());
  }

  Widget _buildAudiobookPanelInner() {
    return ReaderAudiobookPanel(
      controller: widget.controller,
      toc: widget.toc,
      currentSection: widget.readerProgress?.$1,
      currentCharOffset: widget.readerCharOffset,
      onJumpSection: widget.onJumpSection,
      title: widget.epubBook?.title ?? '',
      chapterLabel: widget.chapterLabel,
      coverPath: widget.coverPath,
      onAudioImport: widget.onAudioImport,
      onOpenAudiobookStudio: widget.onOpenAudiobookStudio,
      onPickAlignment: widget.onPickAlignment,
      onTranscribe: widget.onTranscribe,
      onStopTts: widget.onStopTts,
      onOpenTtsVoices: widget.onOpenTtsVoices,
      onSwitchTtsVoice: widget.onSwitchTtsVoice,
      cueStudyOffset: widget.cueStudyOffset,
      jumpMarks: widget.audioJumpMarks,
    );
  }

  /// 「位置」页的「跳转记录」入口行（有历史时才出现）。
  Widget? _buildJumpHistoryEntry(BuildContext context) {
    final VoidCallback? open = widget.onOpenJumpHistory;
    if (open == null) return null;
    return AdaptiveSettingsNavigationRow(
      key: const ValueKey<String>('reader_nav_jump_history_row'),
      title: t.media_jump_history_title,
      icon: FushiIcons.history,
      onTap: () {
        _sideSheetClose(context)();
        open();
      },
    );
  }

  Widget _buildMainPage(BuildContext context, ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double sectionGap = tokens.spacing.gap + tokens.spacing.gap / 2;
    // TODO-725（手机/窄窗折叠）/ TODO-802：主页只剩「阅读进度 + 分类导航行 + 动作
    // 行」。「外观」组已删，主题选择器并入 layout 子页顶部（见 _buildLayoutDetail）。
    // 导航置首：location → layout → behavior → lookup → [audiobook]。
    final List<Widget> navigationRows = [
      _categoryTile(
        icon: FushiIcons.books,
        label: t.section_navigation,
        page: 'location',
      ),
      _categoryTile(
        icon: FushiIcons.readingMode,
        label: t.section_layout,
        page: 'layout',
      ),
      _categoryTile(
        icon: FushiIcons.touch,
        label: t.settings_destination_reading_controls,
        page: 'behavior',
      ),
      _categoryTile(
        icon: FushiIcons.manageSearch,
        label: t.settings_destination_lookup,
        page: 'lookup',
      ),
      if (widget.controller != null && _listeningEnabled)
        _categoryTile(
          icon: FushiIcons.audiobook,
          label: t.section_audiobook,
          page: 'audiobook',
        ),
    ];

    if (widget.onOpenStatistics != null) {
      // 移动端 / 窄窗也能到阅读器内统计浮层（桌面端在顶部工具栏）。
      navigationRows.add(
        AdaptiveSettingsNavigationRow(
          key: const ValueKey<String>('fushi_sheet_statistics_row'),
          title: t.reading_statistics,
          icon: FushiIcons.statistics,
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenStatistics!();
          },
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildProgressSection(theme),
        SizedBox(height: sectionGap),
        AdaptiveSettingsSection(children: navigationRows),
        SizedBox(height: sectionGap),
        _buildActionRow(context),
      ],
    );
  }

  Widget _buildSubPage(BuildContext context, ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String page = _subPage!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FushiSettingsSubPageHeader(
          title: _subPageTitle(page),
          onBack: () => setState(() => _subPage = null),
        ),
        SizedBox(height: tokens.spacing.gap + tokens.spacing.gap / 2),
        _subPageContent(page),
      ],
    );
  }

  /// 某分类的详情内容（不含返回页头）。窄窗 push 子页与宽窗右 pane 共用。
  Widget _subPageContent(String page) {
    switch (page) {
      case 'layout':
        // Lyrics mode keeps its bespoke font/margin controls — those are not
        // schema items (they write lyrics-only `setLyrics*` setters) — but still
        // exposes the theme selector + book-CSS row via _buildLyricsDisplaySection
        // so the theme/CSS stay reachable after the appearance group was dropped
        // (TODO-802 reachability).
        return widget.lyricsMode
            ? _buildLyricsDisplaySection()
            : _buildLayoutDetail();
      case 'behavior':
        return _buildReaderGroupContent(
          ReaderGroup.behavior,
          t.settings_destination_reading_controls,
        );
      case 'lookup':
        return _buildReaderGroupContent(
          ReaderGroup.lookup,
          t.settings_destination_lookup,
        );
      case 'location':
        return _buildLocationSection(Theme.of(context));
      case 'audiobook':
        return _buildAudiobookSettingsSection(Theme.of(context));
      default:
        return const SizedBox.shrink();
    }
  }

  String _subPageTitle(String page) {
    switch (page) {
      case 'layout':
        return t.section_layout;
      case 'behavior':
        return t.settings_destination_reading_controls;
      case 'lookup':
        return t.settings_destination_lookup;
      case 'location':
        return t.section_navigation;
      case 'audiobook':
        return t.section_audiobook;
      default:
        return '';
    }
  }

  /// 把某个 [ReaderGroup] 投影成 schema 渲染内容。写路径走 schema item 的
  /// `setReaderPref*` + notify helper，与本面板的 `_updateSetting` 落同一存储。
  ///
  /// 实时更新由 notify helper 经 `ReaderFushiSource` 的回调驱动，且是按 key
  /// 精确的：CSS-only key 走 `notifyReaderSettingsChanged`（=
  /// `onSettingsChangedLive`，CSS 注入），结构性布局 key（view mode / writing
  /// mode / columns / spread / prioritize reader styles）走
  /// `notifyReaderLayoutChanged`（= `onLayoutReloadLive`，整章重排）。schema
  /// 投影项实时从 `ReaderFushiSource.instance` 读写，本 refresh 回调只需
  /// setState 重读 live 值即可。
  SettingsContext _settingsContext() {
    return createSettingsContext(ref: widget.ref);
  }

  Widget _buildReaderGroupContent(ReaderGroup group, String title) {
    final SettingsContext settingsContext = _settingsContext();
    return _buildSettingsDestinationContent(
      settingsContext,
      buildReaderGroupDestination(settingsContext, group, title),
    );
  }

  Widget _buildSettingsDestinationContent(
    SettingsContext settingsContext,
    SettingsDestination destination,
  ) {
    // 按设计系统选渲染器（Apple（玻璃）→ GlassSettingsRenderer、MD3 →
    // MaterialSettingsRenderer），与设置主页 / 视频面板同一判据。
    final SettingsRenderer renderer = resolveSettingsRenderer(context);
    return renderer.buildDetailContent(
      settingsContext: settingsContext,
      destination: destination,
      shrinkWrap: true,
      // 本面板已在外层 SingleChildScrollView 提供横向 padding（widePanePadding /
      // narrowPadding）；让渲染器别再自带横向缩进，否则 schema 投影子页（布局 / 阅读
      // 控制 / 查词）会双重缩进、比 bespoke 的「导航 / 有声书」子页更窄（TODO-1321）。
      insetHorizontally: false,
    );
  }

  /// 主题行专用 [SettingsContext]：换肤后除 setState 外还要 `_syncThemeSelection`
  /// （把 appThemeKey 落 reader 设置 + 触发 `onThemeChanged` 的词典/歌词联动）。
  /// 与 appearance 其它行的普通 `_settingsContext()` 区分，故单列一个工厂。
  SettingsContext _themeSettingsContext() {
    return createSettingsContext(
      ref: widget.ref,
      beforeRefresh: () => unawaited(_syncThemeSelection()),
    );
  }

  Future<void> _syncThemeSelection() async {
    await _updateSetting('theme', _appModel.themeNotifier.readerThemeKey);
    await widget.onThemeChanged?.call();
  }

  /// 主题选择器卡。TODO-802：「外观」组删除后，主题（阅读纸张配色，改的也是阅读
  /// 显示）并入「布局与显示」子页顶部；普通布局子页与歌词模式子页共用此卡，保证
  /// 删外观组后主题仍可达。主题行用专门的 [_themeSettingsContext]（换肤后还要
  /// `_syncThemeSelection` 落 reader 设置 + 触发词典/歌词联动）。
  Widget _buildThemeSelectorSection() {
    // 主题卡与下方 layout schema section 并列同一 Column（见 _buildLayoutDetail）。
    // schema section 现走 buildDetailContent(insetHorizontally:false)，横向留白全部
    // 由本面板外层 padding 统一提供，schema 正文不再自带横向缩进；主题卡也裸放（无额
    // 外 Padding）即可与配置行、以及同面板 bespoke 的「导航 / 有声书」子页左右等宽、
    // 同为宽版（BUG-545/546 的等宽仍成立，只是统一到更宽的外层 padding 宽度，TODO-1321）。
    return AdaptiveSettingsSection(
      children: <Widget>[
        buildThemeSelector(_themeSettingsContext()),
        buildBrightnessSelector(_themeSettingsContext()),
        buildReaderPaperSelector(_themeSettingsContext(), dark: false),
        buildReaderPaperSelector(_themeSettingsContext(), dark: true),
      ],
    );
  }

  /// 「编辑书籍 CSS」入口行。归类语义对齐：CSS 改的是排版（字号/行高/边距等同
  /// 一维度），属「布局与显示」组而非「外观」，故随 layout 子页渲染（窄窗 push
  /// 子页 + 宽窗右 pane 共用）。仅当书籍解压目录可用（`extractDir != null`）时
  /// 出现；点击打开 [BookCssEditorPage]，返回后整章重排以应用新 CSS。
  Widget _buildBookCssEditorRow() {
    return AdaptiveSettingsNavigationRow(
      title: t.book_css_editor_edit_css,
      icon: FushiIcons.code,
      onTap: () async {
        await Navigator.push(
          context,
          adaptivePageRoute(
            context: context,
            builder: (_) => BookCssEditorPage(extractDir: widget.extractDir!),
          ),
        );
        await _reloadLayoutLive();
      },
    );
  }

  /// 「编辑书籍 CSS」入口行的外层 section。与主题卡（`_buildThemeSelectorSection`）
  /// 同构：普通布局子页与歌词模式子页里，它与走 `buildDetailContent` 的 schema
  /// section（layout 配置项组）并列同一 Column。schema 正文现走
  /// `insetHorizontally:false`、不再自带横向缩进，横向留白由本面板外层 padding 统一
  /// 提供，故 CSS 入口条裸放 section 即与配置行等宽（BUG-573），且与 bespoke 的
  /// 「导航 / 有声书」子页同为宽版（TODO-1321）。
  Widget _buildBookCssEditorSection() {
    // 与 _buildThemeSelectorSection 同理：CSS 入口条裸放即可与上方 layout 配置行、
    // 以及 bespoke 的「导航 / 有声书」子页左右等宽、同为宽版。横向留白由本面板外层
    // padding 统一提供，schema 正文经 insetHorizontally:false 不再自带横向缩进
    // （BUG-573 的等宽仍成立，统一到更宽的外层 padding 宽度，TODO-1321）。
    return AdaptiveSettingsSection(
      children: <Widget>[_buildBookCssEditorRow()],
    );
  }

  /// 「布局与显示」子页详情：主题选择器（TODO-802 并入）→ layout schema 行 →
  /// 可选「编辑书籍 CSS」行。窄窗 push 子页与宽窗右 pane 共用（经
  /// [_subPageContent] 的 'layout' 分支）。
  Widget _buildLayoutDetail() {
    final Widget layoutContent = _buildReaderGroupContent(
      ReaderGroup.layout,
      t.section_layout,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _buildThemeSelectorSection(),
        layoutContent,
        if (widget.extractDir != null) _buildBookCssEditorSection(),
      ],
    );
  }

  Widget _buildLocationSection(ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double sectionGap = tokens.spacing.gap + tokens.spacing.gap / 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?_buildJumpHistoryEntry(context),
        if (widget.epubBook != null && widget.onSearchJump != null)
          _buildSearchSection(theme),
        if (widget.onJumpToCharOffset != null) ...[
          SizedBox(height: sectionGap),
          _buildCharJumpSection(theme),
        ],
        if (widget.toc.isNotEmpty) ...[
          SizedBox(height: sectionGap),
          _buildTocSection(context, theme),
        ],
        if (_favorites.isNotEmpty) ...[
          SizedBox(height: sectionGap),
          _buildFavoritesSection(context, theme),
        ],
      ],
    );
  }

  Widget _categoryTile({
    required IconData icon,
    required String label,
    required String page,
  }) {
    return AdaptiveSettingsNavigationRow(
      title: label,
      icon: icon,
      onTap: () => setState(() => _subPage = page),
    );
  }

  Widget _buildProgressSection(ThemeData theme) {
    final List<String> lines = [];

    final (int, int)? rp = widget.readerProgress;
    if (rp != null && rp.$2 > 0) {
      final int displayIdx = rp.$1 + 1;
      final double pct = (displayIdx / rp.$2) * 100;
      lines.add(
        t.chapter_progress(
          idx: displayIdx,
          total: rp.$2,
          suffix: '',
          pct: pct.toStringAsFixed(1),
        ),
      );
    }

    final (int, int)? pp = widget.pageProgress;
    if (pp != null && pp.$2 > 0) {
      lines.add(t.page_progress(current: pp.$1, total: pp.$2));
    }

    final AudiobookPlayerController? ctrl = widget.controller;
    final String? rawTitle = widget.epubBook?.title.trim();
    final String? rawChapter = widget.chapterLabel?.trim();
    final bool hasTitle = rawTitle != null && rawTitle.isNotEmpty;
    final bool hasChapter = rawChapter != null && rawChapter.isNotEmpty;
    if (lines.isEmpty && ctrl == null && !hasTitle && !hasChapter) {
      return const SizedBox.shrink();
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionHeader(
          t.reading_progress,
          padding: EdgeInsets.only(bottom: tokens.spacing.gap),
        ),
        if (hasTitle) Text(rawTitle, style: theme.textTheme.titleSmall),
        if (hasChapter)
          Text(
            rawChapter,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        for (final String line in lines)
          Text(line, style: theme.textTheme.bodyMedium),
        if (ctrl != null) _buildAudioProgressLine(theme, ctrl),
      ],
    );
  }

  /// 音频播放进度行（position / duration），跟随控制器 notifyListeners 刷新
  /// （cue 切换 / 播放暂停时触发，与 `_buildSpeedSection` 同一订阅模式）。
  Widget _buildAudioProgressLine(
    ThemeData theme,
    AudiobookPlayerController ctrl,
  ) {
    return ListenableBuilder(
      listenable: ctrl,
      builder: (BuildContext context, _) {
        // 汇点：快捷设置里的播放进度行显示。
        final Duration pos = Duration(milliseconds: ctrl.globalPosition.sinkMs);
        final Duration dur = ctrl.totalDuration;
        final double fraction = dur.inMilliseconds > 0
            ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;
        final FushiDesignTokens tokens = FushiDesignTokens.of(context);
        return Padding(
          padding: EdgeInsets.only(top: tokens.spacing.gap / 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${_formatDuration(pos)} / ${_formatDuration(dur)}',
                style: theme.textTheme.bodyMedium,
              ),
              SizedBox(height: tokens.spacing.gap / 2),
              ClipRRect(
                borderRadius: tokens.radii.chipRadius,
                child: FushiLinearProgressIndicator(
                  value: fraction,
                  minHeight: 3,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _formatDuration(Duration d) => FushiTimeFormat.clockPadded(d);

  Future<void> _doSearch() async {
    final String query = _searchController.text.trim();
    if (query.isEmpty) return;
    final int gen = ++_searchGeneration;
    setState(() {
      _isSearching = true;
      _searchFailed = false;
    });
    try {
      final ReaderLyricsCueSearch? cueSearch = widget.lyricsCueSearch;
      if (cueSearch != null) {
        final LyricsCueTextSearch found = await cueSearch.search(query);
        if (!mounted || gen != _searchGeneration) return;
        setState(() {
          _cueSearchResult = found;
          _searchResultsQuery = query;
          _isSearching = false;
        });
        return;
      }
      final List<BookSearchResult> results = widget.epubBook != null
          ? await AudiobookBridge.searchBook(widget.epubBook!, query)
          : const <BookSearchResult>[];
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _searchResults = results;
        _searchResultsQuery = query;
        _isSearching = false;
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('AudiobookPlayBar.search', e, stack);
      debugPrint('[fushi-search] error: $e');
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _searchResults = const [];
        _cueSearchResult = LyricsCueTextSearch.empty;
        _searchResultsQuery = '';
        _isSearching = false;
        _searchFailed = true;
      });
    }
  }

  Widget _buildSearchSection(ThemeData theme) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool navPanel =
        widget.presentation ==
        ReaderQuickSettingsPresentation.sideSheetNavigation;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 导航侧板的页签已经写着「搜索」，只在设置 sheet 的定位子页补小节标题。
        if (!navPanel)
          SettingsSectionHeader(
            t.book_search,
            padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          ),
        if (navPanel)
          FushiTextField(
            controller: _searchController,
            autofocus: widget.autofocusSearch,
            hintText: _cueSearchActive
                ? t.lyrics_search_empty_hint
                : t.reader_nav_search_hint,
            textInputAction: TextInputAction.search,
            prefixIcon: FushiIcon(
              FushiIcons.search,
              size: 20,
              color: fushiNeutralSecondaryForeground(context),
            ),
            suffixIcon: _isSearching
                ? Padding(
                    padding: const EdgeInsets.all(14),
                    child: SizedBox.square(
                      dimension: 20,
                      child: adaptiveIndicator(
                        context: context,
                        strokeWidth: 2,
                      ),
                    ),
                  )
                : FushiIconButton(
                    icon: FushiIcons.forward,
                    size: 20,
                    padTouchTarget: true,
                    tooltip: t.search,
                    onTap: _doSearch,
                  ),
            style: theme.textTheme.bodyLarge,
            onSubmitted: (_) => _doSearch(),
          )
        else
          Row(
            children: [
              Expanded(
                child: FushiTextField(
                  controller: _searchController,
                  autofocus: widget.autofocusSearch,
                  hintText: t.book_search_hint,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: tokens.spacing.rowHorizontal,
                    vertical: tokens.spacing.rowVertical,
                  ),
                  style: theme.textTheme.bodyLarge,
                  onSubmitted: (_) => _doSearch(),
                ),
              ),
              SizedBox(width: tokens.spacing.gap),
              SizedBox.square(
                dimension: 48,
                child: Center(
                  child: _isSearching
                      ? SizedBox(
                          width: 22,
                          height: 22,
                          child: adaptiveIndicator(
                            context: context,
                            strokeWidth: 2,
                          ),
                        )
                      : FushiIconButton(
                          icon: FushiIcons.forward,
                          size: 22,
                          // M3E：主操作用强调色实心圆角方块（形状对比于胶囊输入框）；
                          // Apple：强调色实心圆。
                          backgroundColor: FushiRoleColors.of(context).accent,
                          enabledColor: FushiRoleColors.of(context).onAccent,
                          shapeBorder: fushiFieldActionShape(context),
                          padding: EdgeInsets.all(tokens.spacing.gap + 4),
                          tooltip: t.search,
                          onTap: _doSearch,
                        ),
                ),
              ),
            ],
          ),
        if (_cueSearchActive && _cueSearchResult.hits.isNotEmpty)
          ..._buildCueSearchResults(theme, navPanel: navPanel)
        else if (!_cueSearchActive && _searchResults.isNotEmpty) ...[
          SizedBox(height: tokens.spacing.gap * 2),
          ReaderPanelSectionLabel(
            t.book_search_results(n: _searchResults.length),
            trailing: Text('「$_searchResultsQuery」'),
          ),
          ConstrainedBox(
            // 导航侧板的「搜索」是独立分页，结果直接随页滚动；窄窗 sheet 里搜索与
            // 目录同列，结果框限高自滚。
            constraints: BoxConstraints(
              maxHeight: navPanel ? double.infinity : 280,
            ),
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              physics: navPanel ? const NeverScrollableScrollPhysics() : null,
              itemCount: _searchResults.length,
              separatorBuilder: (_, __) => SizedBox(height: tokens.spacing.gap),
              itemBuilder: (_, i) {
                final BookSearchResult r = _searchResults[i];
                final String query = _searchResultsQuery;
                final int rawIdx = r.sectionIndex;
                final List<TtuTocEntry> toc = widget.toc;
                // 目录是 spine 的稀疏映射：结果所在章用 floor 口径反查章名
                // （与当前章判据同一函数），落在目录未直接指向的 spine 位置上
                // 也能报出所属章。
                final int? tocRow = resolveCurrentTocEntry(toc, rawIdx, null);
                final String chapterLabel = tocRow != null
                    ? toc[tocRow].label
                    : t.go_to_chapter(n: rawIdx + 1);
                final int matchEnd = (r.matchStart + query.length).clamp(
                  0,
                  r.context.length,
                );
                return FushiStaggeredEntrance(
                  index: i,
                  child: _InBookSearchResultRow(
                    chapterLabel: chapterLabel,
                    text: r.context,
                    matchStart: r.matchStart,
                    matchEnd: matchEnd,
                    onTap: () async {
                      final String q = _searchResultsQuery;
                      Navigator.pop(context);
                      await widget.onSearchJump?.call(r, q);
                    },
                  ),
                );
              },
            ),
          ),
        ] else if (!_isSearching && _searchFailed) ...[
          SizedBox(height: tokens.spacing.gap),
          Row(
            key: const ValueKey<String>('book_search_failed'),
            children: <Widget>[
              Expanded(
                child: Text(
                  t.book_search_failed,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
              FushiTextButton(onPressed: _doSearch, child: Text(t.retry)),
            ],
          ),
        ] else if (!_isSearching &&
            _searchController.text.trim().isNotEmpty &&
            _searchResultsQuery.isNotEmpty) ...[
          ReaderPanelEmpty(
            icon: FushiIcons.searchOff,
            message: t.book_search_no_results,
          ),
        ],
      ],
    );
  }

  /// 字幕搜索结果：与书内搜索同一结果行（[_InBookSearchResultRow]：上标所属章节 ·
  /// 时间戳、命中词高亮），错峰进场；命中超过上限时提示只列了前 N 条。点结果 =
  /// 先关面板再跳句（与书内搜索点结果同一顺序）。
  List<Widget> _buildCueSearchResults(
    ThemeData theme, {
    required bool navPanel,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ReaderLyricsCueSearch cueSearch = widget.lyricsCueSearch!;
    final LyricsCueTextSearch found = _cueSearchResult;
    return <Widget>[
      SizedBox(height: tokens.spacing.gap * 2),
      ReaderPanelSectionLabel(
        t.book_search_results(n: found.total),
        trailing: Text('「$_searchResultsQuery」'),
      ),
      if (found.truncated)
        Padding(
          padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          child: Text(
            t.lyrics_search_results_truncated(
              n: found.hits.length,
              total: found.total,
            ),
            key: const ValueKey<String>('lyrics_search_truncated'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: fushiNeutralSecondaryForeground(context),
            ),
          ),
        ),
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: navPanel ? double.infinity : 280,
        ),
        child: ListView.separated(
          key: const ValueKey<String>('lyrics_search_results'),
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          physics: navPanel ? const NeverScrollableScrollPhysics() : null,
          itemCount: found.hits.length,
          separatorBuilder: (_, __) => SizedBox(height: tokens.spacing.gap),
          itemBuilder: (_, int i) {
            final LyricsCueTextHit hit = found.hits[i];
            final AudioCue cue = cueSearch.cues[hit.cueIndex];
            return FushiStaggeredEntrance(
              index: i,
              child: _InBookSearchResultRow(
                key: ValueKey<String>('lyrics_search_result_$i'),
                chapterLabel: cueSearch.locationLabel(cue),
                text: cue.text,
                matchStart: hit.matchStart,
                matchEnd: hit.matchEnd,
                onTap: () async {
                  Navigator.pop(context);
                  await cueSearch.onJump(cue);
                },
              ),
            );
          },
        ),
      ),
    ];
  }

  Widget _buildCharJumpSection(ThemeData theme) {
    final int? current = widget.charProgress?.$1;
    final int? total = widget.charProgress?.$2;
    final bool hasProgress = current != null && total != null && total > 0;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool navPanel =
        widget.presentation ==
        ReaderQuickSettingsPresentation.sideSheetNavigation;
    final NumberFormat count = NumberFormat.decimalPattern();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (navPanel)
          ReaderPanelSectionLabel(t.jump_to_char)
        else ...[
          SettingsSectionHeader(
            t.jump_to_char,
            padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          ),
          if (hasProgress)
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: Text(
                t.jump_to_char_current(current: current, total: total),
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
        Row(
          children: [
            Expanded(
              child: FushiTextField(
                controller: _charJumpController,
                keyboardType: TextInputType.number,
                // 导航侧板：现在读到第几字写在框里，总字数写在框尾。
                hintText: navPanel && hasProgress
                    ? count.format(current)
                    : t.jump_to_char_hint,
                suffixIcon: navPanel && hasProgress
                    ? _charJumpTotal(theme, count.format(total))
                    : null,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: tokens.spacing.rowHorizontal,
                  vertical: tokens.spacing.rowVertical,
                ),
                style: theme.textTheme.bodyMedium,
                onSubmitted: (_) => _doCharJump(context),
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            SizedBox.square(
              dimension: 48,
              child: Center(
                child: FushiIconButton(
                  icon: FushiIcons.forward,
                  size: 22,
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  enabledColor: theme.colorScheme.onSecondaryContainer,
                  shapeBorder: navPanel
                      ? const CircleBorder()
                      : fushiFieldActionShape(context),
                  padding: EdgeInsets.all(tokens.spacing.gap + 4),
                  tooltip: t.jump_to_char,
                  onTap: () => _doCharJump(context),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 框尾的「/ 总字数」。不用 `suffixText`：输入框空着且没聚焦时 Material 会把它藏掉。
  /// 系统大字号下缩进上限宽度，给输入留出位置。
  Widget _charJumpTotal(ThemeData theme, String total) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 150),
    child: Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, end: 14),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerEnd,
        child: Text(
          t.reader_nav_chars_total(total: total),
          style: theme.textTheme.bodySmall?.copyWith(
            color: fushiNeutralSecondaryForeground(context),
          ),
        ),
      ),
    ),
  );

  void _doCharJump(BuildContext context) {
    final String text = _charJumpController.text.trim();
    if (text.isEmpty) return;
    final int? target = int.tryParse(text);
    if (target == null || target < 0) return;
    Navigator.pop(context);
    widget.onJumpToCharOffset?.call(target);
  }

  Widget _buildTocSection(BuildContext context, ThemeData theme) {
    final ReaderTocVolumeSwitch? volumes = widget.volumeSwitch;
    if (volumes == null) return _buildCurrentTocSection(context, theme);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool peekingSibling = _viewedVolume != volumes.currentIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildVolumeChips(theme, volumes),
        SizedBox(height: tokens.spacing.gap),
        if (!peekingSibling)
          _buildCurrentTocSection(context, theme)
        else
          _buildSiblingTocSection(context, theme, volumes, _viewedVolume),
      ],
    );
  }

  /// 卷 chip 行：当前卷带书本图标；点别的卷只换下方列表（无感查看），不切书。
  /// 首次出现时把当前卷滚到行中央（[_ReaderVolumeChipRow]）。
  Widget _buildVolumeChips(ThemeData theme, ReaderTocVolumeSwitch volumes) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return _ReaderVolumeChipRow(
      labels: volumes.labels,
      currentIndex: volumes.currentIndex,
      viewedIndex: _viewedVolume,
      gap: tokens.spacing.gap,
      centerCurrent: !_volumeChipsCentered,
      onCentered: () => _volumeChipsCentered = true,
      onSelected: (int i) {
        if (i == _viewedVolume) return;
        setState(() => _viewedVolume = i);
      },
    );
  }

  /// 兄弟卷的目录：isolate 解析（按卷缓存）→ 列表；首行「打开本卷」按保存位置整卷
  /// 切过去；点某章 = 切书并落到该章。不可查看的卷（PDF / 漫画）只有首行。
  Widget _buildSiblingTocSection(
    BuildContext context,
    ThemeData theme,
    ReaderTocVolumeSwitch volumes,
    int volume,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    Future<void> jump(int? chapterIndex) async {
      Navigator.of(context).pop();
      await volumes.onJump(volume, chapterIndex);
    }

    final Widget openRow = _InBookTocRow(
      key: ValueKey<String>('reader-toc-volume-open-$volume'),
      // index 只用来区分 header（<0 = 标题行不可点）；本行是可点动作行，回调
      // 自带卷号，不读 index。
      entry: TtuTocEntry(index: 0, label: t.reader_volume_open),
      onTap: () => unawaited(jump(null)),
    );
    return FutureBuilder<List<TtuTocEntry>>(
      key: ValueKey<String>('reader-toc-volume-toc-$volume'),
      future: volumes.tocOf(volume),
      builder: (BuildContext context, AsyncSnapshot<List<TtuTocEntry>> snap) {
        final List<Widget> rows = <Widget>[openRow];
        if (snap.hasError) {
          rows.add(
            Padding(
              padding: EdgeInsets.all(tokens.spacing.rowHorizontal),
              child: Text(
                t.reader_volume_peek_failed,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          );
        } else if (!snap.hasData) {
          rows.add(
            Padding(
              padding: EdgeInsets.all(tokens.spacing.rowHorizontal),
              child: const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: FushiCircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          );
        } else {
          final List<TtuTocEntry> toc = snap.data!;
          final List<int> levels = readerTocHierarchy(toc).levels;
          for (int i = 0; i < toc.length; i++) {
            if (levels[i] > 0) continue; // 兄弟卷只列顶层章，够定位即可。
            rows.add(
              _InBookTocRow(
                entry: toc[i],
                onTap: toc[i].isHeader
                    ? null
                    : () => unawaited(jump(toc[i].index)),
              ),
            );
          }
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ReaderPanelSectionLabel(volumes.labels[volume]),
            ...rows,
          ],
        );
      },
    );
  }

  /// 当前章读到哪（`92%`）：按本章字数，字数还没算出来时按章内页码；都没有就不显示。
  String? get _currentChapterPercent {
    for (final (int, int)? p in <(int, int)?>[
      widget.chapterCharProgress,
      widget.pageProgress,
    ]) {
      if (p != null && p.$2 > 0) {
        return '${(p.$1 / p.$2 * 100).clamp(0, 100).round()}%';
      }
    }
    return null;
  }

  Widget _buildCurrentTocSection(BuildContext context, ThemeData theme) {
    final List<TtuTocEntry> toc = widget.toc;
    // BUG-2545：目录是 spine 的**稀疏**映射（同一章横跨多个 xhtml 只有头一个进
    // 目录，章间插图页根本不在目录里），所以「当前章」不能拿当前 spine 章号去和
    // 目录项 index 精确相等——那样一来读在任何没被目录直接指向的 spine 位置上
    // （实测一本 35 项 spine 的书里占 23 个位置）整个列表一行都不标、
    // `_currentTocRowKey` 也挂不上，「打开即滚到当前章」跟着静默失效。判据统一成
    // floor（最后一个不晚于当前位置的目录项），与页脚章名
    // `_currentChapterLabelFor` 和有声书面板「章节」tab 同一口径。
    //
    // 同一 spine 章下靠 `#anchor` 分节的多条目录项（一个 xhtml 装整卷）章号全
    // 相同，再按章内字符偏移比一次（[resolveCurrentTocEntry]），当前只落在
    // **一条**上——旧判据只比章号，那一章下的每一条都被标成当前（四个勾）。
    final int? currentRow = resolveCurrentTocEntry(
      toc,
      widget.readerProgress?.$1,
      widget.readerCharOffset,
    );
    // 层级与折叠（[readerTocHierarchy]）：旧口径 depth >= 2 与真实 EPUB 压平后
    // 只剩的 `parent` 链两套来源取其一；子项挂在父项下，任一祖先未展开则不画。
    // 当前章所在的祖先链自动展开。
    final ({List<int> levels, List<int> parents}) tree = readerTocHierarchy(
      toc,
    );
    final Set<int> autoExpanded = <int>{};
    if (currentRow != null) {
      for (int p = tree.parents[currentRow]; p >= 0; p = tree.parents[p]) {
        autoExpanded.add(p);
      }
    }
    bool hasFoldableChildren(int i) =>
        i + 1 < toc.length && tree.parents[i + 1] == i;
    bool isExpanded(int i) =>
        _expandedTocParents.contains(toc[i].label) ||
        (autoExpanded.contains(i) &&
            !_collapsedTocParents.contains(toc[i].label));
    bool isVisible(int i) {
      for (int p = tree.parents[i]; p >= 0; p = tree.parents[p]) {
        if (!isExpanded(p)) return false;
      }
      return true;
    }

    // 「当前章那一行」只能有**一行**：`_currentTocRowKey` 是 GlobalKey，同一个
    // key 挂到两个在场 widget 上，debug 直接抛 `Multiple widgets used the same
    // GlobalKey`，release 则由 `Element._retakeInactiveElement` 把 element 从前
    // 一行手里抢走——那一行被摘出渲染树，**目录里真的少一行**。
    // [resolveCurrentTocEntry] 返回的就是唯一一条的下标。
    final List<Widget> rows = <Widget>[
      for (int i = 0; i < toc.length; i++)
        if (isVisible(i))
          _InBookTocRow(
            key: i == currentRow ? _currentTocRowKey : null,
            entry: toc[i],
            level: tree.levels[i],
            state: currentRow == null
                ? ReaderTocRowState.unread
                : i == currentRow
                ? ReaderTocRowState.current
                : i < currentRow
                ? ReaderTocRowState.read
                : ReaderTocRowState.unread,
            progress: i == currentRow ? _currentChapterPercent : null,
            foldable: hasFoldableChildren(i),
            expanded: hasFoldableChildren(i) && isExpanded(i),
            onToggleExpanded: hasFoldableChildren(i)
                ? () => setState(() {
                    final String label = toc[i].label;
                    // 当前章所在的父项默认展开；收起它记进 _collapsedTocParents，
                    // 否则下次 build 又被自动展开。
                    if (isExpanded(i)) {
                      _expandedTocParents.remove(label);
                      _collapsedTocParents.add(label);
                    } else {
                      _expandedTocParents.add(label);
                      _collapsedTocParents.remove(label);
                    }
                  })
                : null,
            onTap: toc[i].isHeader
                ? null
                : () async {
                    Navigator.of(context).pop();
                    await widget.onJumpSection(toc[i].index, toc[i].fragment);
                  },
          ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 导航侧板的页签已经写着「目录」，只在别处（设置 sheet 的定位子页）
        // 才补小节标题。
        if (widget.presentation !=
            ReaderQuickSettingsPresentation.sideSheetNavigation)
          ReaderPanelSectionLabel(t.toc_section(n: toc.length)),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.enter,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ],
    );
  }

  Widget _buildVolumeSection(AudiobookPlayerController ctrl) {
    return AudiobookVolumeRow(
      volume: ctrl.volume,
      onChanged: (double v) {
        ctrl.setVolume(v);
        setState(() {});
      },
    );
  }

  Widget _buildSpeedSection(AudiobookPlayerController ctrl) {
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(context);
        final double current = ctrl.selectedSpeed;
        final String readout = AudiobookSpeedSlider.format(
          current,
          relisten: ctrl.relistenSpeed,
        );
        return AdaptiveSettingsRow(
          title: '${t.playback_speed} ($readout)',
          icon: FushiIcons.speed,
          controlBelow: true,
          trailing: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 与歌词模式倍速面板同一个组件（范围 / 吸附 / 步进只写一处）。
              AudiobookSpeedSlider(speed: current, onChanged: ctrl.setSpeed),
              Align(
                alignment: Alignment.centerRight,
                child: FushiIconButton(
                  icon: FushiIcons.restart,
                  size: 18,
                  enabled: (current - 1.0).abs() >= 0.001,
                  padding: EdgeInsets.all(tokens.spacing.gap / 2),
                  onTap: () => ctrl.setSpeed(1),
                  tooltip: t.av_sync_reset,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDelaySection(AudiobookPlayerController ctrl) {
    // 步进 / 读数 / 归零与歌词模式同步面板同一个组件（只写一处）；新值交给
    // setDelayMs（夹取 + 立即重查高亮 + 写偏好）。
    return AdaptiveSettingsRow(
      title: t.av_sync,
      icon: FushiIcons.sync,
      trailingWidth: AudiobookAvSyncStepper.intrinsicWidth,
      trailing: AudiobookAvSyncStepper(
        delayMs: ctrl.delayMs,
        onChanged: ctrl.setDelayMs,
      ),
    );
  }

  static const List<int> _skipActionOptions = [0, 5, 10, 15, 30];

  Widget _buildSkipActionSection() {
    final int current = _src.skipActionSeconds;
    return AdaptiveSettingsPickerRow<int>(
      title: t.skip_action,
      icon: FushiIcons.skipNext,
      options: _skipActionOptions
          .map(
            (s) => AdaptiveSettingsPickerOption<int>(
              value: s,
              label: s == 0
                  ? t.skip_action_sentence
                  : t.skip_action_seconds(n: s),
            ),
          )
          .toList(),
      selected: current,
      onChanged: (int value) {
        _src.setSkipActionSeconds(value);
        setState(() {});
      },
    );
  }

  /// 歌词模式页「听力」组里的「图片暂停」行：渲染全局听书设置那一项
  /// （[buildAudiobookImagePauseItem]，拍板台 SKqOPc00k6：所有书共用、不再逐书存），
  /// 与「有声书」页经 schema 投影出来的那一行同一个定义、同一个偏好。
  List<Widget> _imagePauseRows() =>
      resolveSettingsRenderer(context).buildSectionRows(
        settingsContext: _settingsContext(),
        section: SettingsSection(
          items: <SettingsItem>[buildAudiobookImagePauseItem()],
        ),
      );

  /// Bespoke audiobook overlay toggles. Not schema items: each toggle drives a
  /// reader-page side effect (media-notification publish/clear, floating-lyric
  /// overlay show/hide + permission request, live floating-lyric restyle) that
  /// a preference-only schema item cannot perform. The global Listening page
  /// keeps the plain preference toggles for the no-reader-open case.
  Widget _buildPlayBarToggle() {
    return AdaptiveSettingsSection(
      children: [
        AdaptiveSettingsSwitchRow(
          title: t.show_media_notification,
          subtitle: t.show_media_notification_hint,
          value: _localShowMediaNotification,
          onChanged: (_) {
            widget.onToggleMediaNotification?.call();
            setState(() {
              _localShowMediaNotification = !_localShowMediaNotification;
            });
          },
        ),
        AdaptiveSettingsSwitchRow(
          title: t.show_floating_lyric,
          subtitle: t.floating_lyric_hint,
          value: _localShowFloatingLyric,
          onChanged: (_) async {
            final bool ok = await widget.onToggleFloatingLyric?.call() ?? false;
            if (ok && mounted) {
              setState(() {
                _localShowFloatingLyric = !_localShowFloatingLyric;
              });
            }
          },
        ),
        AdaptiveSettingsStepperRow(
          title: t.floating_lyric_font_size,
          value: _localFloatingLyricFontSize,
          step: 1,
          min: 8,
          max: 64,
          format: (double value) => '${value.round()}',
          onChanged: (double value) {
            widget.onFloatingLyricFontSizeChanged?.call(value);
            setState(() => _localFloatingLyricFontSize = value);
          },
        ),
        AdaptiveSettingsSwitchRow(
          title: t.floating_lyric_click_lookup,
          subtitle: t.floating_lyric_click_lookup_hint,
          value: _localFloatingLyricClickLookup,
          onChanged: (_) {
            final bool value = !_localFloatingLyricClickLookup;
            widget.onFloatingLyricClickLookupChanged?.call(value);
            setState(() => _localFloatingLyricClickLookup = value);
          },
        ),
      ],
    );
  }

  Widget _buildAudiobookSettingsSection(ThemeData theme) {
    // The audiobook overlay toggles persist via AppModel but need reader-page
    // side effects, so they are rendered bespoke (not via the schema). With no
    // audiobook loaded, the toggles are the entire sub-page.
    if (widget.controller == null) {
      // 高亮样式是纯偏好，没装有声书时也能先调好。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildAudioHighlightStyleSection(context),
          _buildPlayBarToggle(),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Runtime transport controls — read live state off `widget.controller`,
        // not preferences, so they stay bespoke (not schema items).
        AdaptiveSettingsSection(
          children: [
            _buildVolumeSection(widget.controller!),
            _buildSpeedSection(widget.controller!),
            _buildDelaySection(widget.controller!),
            _buildSkipActionSection(),
          ],
        ),
        _buildAudioHighlightStyleSection(context),
        _buildPlayBarToggle(),
        if (widget.onAudioImport != null ||
            widget.onOpenAudiobookStudio != null)
          AdaptiveSettingsSection(
            children: [
              // Action row, not navigation: a leading icon + state-layer ripple
              // signals tappability (MD3 list-item convention, same as the
              // other rows in this sheet); the tap closes the sheet and runs the
              // audio-import callback rather than opening a subpage, so there is
              // no trailing chevron (plain AdaptiveSettingsRow, not
              // NavigationRow which would force a chevron_right).
              if (widget.onAudioImport != null)
                AdaptiveSettingsRow(
                  // 这一行现在换的是音频**与**字幕两半（[SrtBookReimportDialog]），
                  // 不再只是「替换音频文件」。
                  title: t.srt_book_reimport,
                  icon: FushiIcons.swap,
                  showIcon: true,
                  onTap: () {
                    Navigator.pop(context);
                    widget.onAudioImport!();
                  },
                ),
              // 有声书工作室（BUG-5827）：已有音频的书也能进（替换提醒、重新生成所选、
              // 补未配音句子、导出）。同一动作行约定：关面板再跑回调，不带 chevron。
              if (widget.onOpenAudiobookStudio != null)
                AdaptiveSettingsRow(
                  key: const ValueKey<String>(
                    'fushi_audiobook_settings_studio_row',
                  ),
                  title: t.audiobook_studio_title,
                  subtitle: t.audiobook_studio_hint,
                  icon: FushiIcons.audiobook,
                  showIcon: true,
                  onTap: () {
                    Navigator.pop(context);
                    widget.onOpenAudiobookStudio!();
                  },
                ),
            ],
          ),
      ],
    );
  }

  /// 歌词模式的「布局与显示」子页详情。TODO-802 可达性修复：删「外观」组后，歌词
  /// 模式以前经外观组才够得到的主题选择器 + 编辑书籍 CSS 行，现随歌词布局子页一并
  /// 露出（主题在最前，其次歌词字号/边距等专属控件，最后 extractDir 可用时的 CSS
  /// 行），否则歌词模式将完全够不到主题/CSS。歌词字号/边距是歌词专属设置（写
  /// 歌词-only `setLyrics*` setter），非 schema 项，故保持 bespoke。
  Widget _buildLyricsDisplaySection() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _buildThemeSelectorSection(),
        _buildLyricsMarginSection(),
        if (widget.extractDir != null) _buildBookCssEditorSection(),
      ],
    );
  }

  /// 歌词专属字号 / 文字色 / 高亮色 / 四边距控件（歌词-only `setLyrics*` setter，
  /// 非 schema）。窄窗 sheet 形态的歌词布局子页用它；设置侧板的「歌词模式」页把
  /// 同一批行按任务拆成三组（[_buildLyricsTabBlocks]）。
  Widget _buildLyricsMarginSection() {
    return AdaptiveSettingsSection(
      children: [
        AdaptiveSettingsRow(title: t.lyrics_font_size_hint),
        _lyricsVerticalRow(),
        _lyricsBlurRow(),
        _lyricsFontSizeRow(),
        _buildLyricsTextColorRow(context),
        _buildLyricsHighlightColorRow(context),
        _lyricsSweepRow(),
        _lyricsSkippedTextRow(),
        ..._lyricsMarginRows(),
      ],
    );
  }

  /// TODO-907: 歌词竖排开关（独立于正文 writing-mode）。切换走整页重建。
  Widget _lyricsVerticalRow() {
    return AdaptiveSettingsSwitchRow(
      title: t.lyrics_vertical_writing,
      subtitle: t.lyrics_vertical_writing_hint,
      value: _src.lyricsVerticalWriting,
      onChanged: (bool enabled) async {
        await _src.setLyricsVerticalWriting(enabled);
        if (!mounted) return;
        setState(() {});
        await widget.onLyricsReload?.call();
      },
    );
  }

  /// TODO-908: 歌词听力沉浸模糊开关（独立 key）。模糊是 live 维度，走
  /// onStyleChanged（_updateLyricsStyleLive → __lyricsSetBlur），不重建整页。
  Widget _lyricsBlurRow() {
    return AdaptiveSettingsSwitchRow(
      title: t.lyrics_blur,
      subtitle: t.lyrics_blur_hint,
      value: _src.lyricsBlur,
      onChanged: (bool enabled) async {
        await _src.setLyricsBlur(enabled);
        if (!mounted) return;
        setState(() {});
        widget.onStyleChanged?.call();
      },
    );
  }

  Widget _lyricsFontSizeRow() {
    return _numberStepper(
      label: t.lyrics_font_size,
      value: _src.lyricsFontSize,
      step: 1,
      min: 8,
      max: 64,
      format: (double v) => '${v.round()}',
      onChanged: (double v) {
        _src.setLyricsFontSize(v);
        setState(() {});
        widget.onStyleChanged?.call();
      },
    );
  }

  List<Widget> _lyricsMarginRows() {
    Widget margin(
      String label,
      double value,
      Future<void> Function(double) write,
    ) {
      return _numberStepper(
        label: label,
        value: value,
        step: 1,
        min: 0,
        max: 30,
        format: (double v) => '${v.round()}',
        onChanged: (double v) {
          write(v);
          setState(() {});
          widget.onStyleChanged?.call();
        },
      );
    }

    return <Widget>[
      margin(t.margin_top, _src.lyricsMarginTop, _src.setLyricsMarginTop),
      margin(
        t.margin_bottom,
        _src.lyricsMarginBottom,
        _src.setLyricsMarginBottom,
      ),
      margin(t.margin_left, _src.lyricsMarginLeft, _src.setLyricsMarginLeft),
      margin(t.margin_right, _src.lyricsMarginRight, _src.setLyricsMarginRight),
    ];
  }

  /// 歌词「当前行高亮色」（BUG：歌词模式高亮颜色无法修改）。开关 = 是否用自定义色
  /// （关 = 跟随播放器主题：MD3 封面取色 primary / Apple 白，哨兵 0）；开时下方展开
  /// 内联取色器。改色写穿 source 并触发 live 重绘（歌词页的 `--ly-current`）。
  Widget _buildLyricsHighlightColorRow(BuildContext context) {
    final int stored = _src.lyricsHighlightColor;
    final bool custom = stored != 0;
    final Color themeFallback = Theme.of(context).colorScheme.primary;
    final Color current = custom ? Color(stored) : themeFallback;
    return AdaptiveSettingsSwitchActionRow(
      key: const ValueKey<String>('reader_lyrics_highlight_color'),
      title: t.lyrics_highlight_color,
      subtitle: t.lyrics_highlight_color_hint,
      value: custom,
      onChanged: (bool enabled) async {
        if (enabled) {
          // 种一个不透明的初始色（当前主题强调色），避免落哨兵 0。
          await _src.setLyricsHighlightColor(
            0xFF000000 | (themeFallback.toARGB32() & 0xFFFFFF),
          );
        } else {
          await _src.clearLyricsHighlightColor();
        }
        if (!mounted) return;
        setState(() {});
        widget.onStyleChanged?.call();
      },
      body: Row(
        children: [
          FushiColorSwatch(
            color: current,
            size: 20,
            shape: FushiColorSwatchShape.dot,
            borderColor: Theme.of(context).dividerColor,
          ),
        ],
      ),
      panel: custom
          ? LayoutBuilder(
              builder:
                  (BuildContext layoutContext, BoxConstraints constraints) {
                    final double pickerWidth = constraints.maxWidth.clamp(
                      0.0,
                      MediaQuery.of(layoutContext).size.width - 64,
                    );
                    return FushiColorPicker(
                      pickerColor: current,
                      onColorChanged: (Color c) {
                        // 强制不透明（也保证非哨兵 0）。
                        _src.setLyricsHighlightColor(
                          0xFF000000 | (c.toARGB32() & 0xFFFFFF),
                        );
                        setState(() {});
                        widget.onStyleChanged?.call();
                      },
                      paletteWidth: pickerWidth,
                      paletteHeight: pickerWidth * 0.5,
                    );
                  },
            )
          : null,
    );
  }

  /// TODO-368: 歌词字幕文字色独立色选。开关 = 是否用自定义色（关 = 跟随主题，与历史
  /// 行为一致，哨兵 0）；开时下方展开内联取色器。改色即写穿 source + 触发 live 重绘。
  Widget _buildLyricsTextColorRow(BuildContext context) {
    final int stored = _src.lyricsTextColor;
    final bool custom = stored != 0;
    final Color themeFallback = Theme.of(context).colorScheme.onSurface;
    final Color current = custom ? Color(stored) : themeFallback;
    return AdaptiveSettingsSwitchActionRow(
      title: t.lyrics_text_color,
      subtitle: t.lyrics_text_color_hint,
      value: custom,
      onChanged: (bool enabled) {
        if (enabled) {
          // 开启自定义：种一个不透明的初始色（用当前主题文字色），避免落哨兵 0。
          final Color seed = Color(
            0xFF000000 | (themeFallback.value & 0xFFFFFF),
          );
          _src.setLyricsTextColor(seed.value);
        } else {
          _src.clearLyricsTextColor();
        }
        setState(() {});
        widget.onStyleChanged?.call();
      },
      body: Row(
        children: [
          FushiColorSwatch(
            color: current,
            size: 20,
            shape: FushiColorSwatchShape.dot,
            borderColor: Theme.of(context).dividerColor,
          ),
        ],
      ),
      panel: custom
          ? LayoutBuilder(
              builder:
                  (BuildContext layoutContext, BoxConstraints constraints) {
                    final double pickerWidth = constraints.maxWidth.clamp(
                      0.0,
                      MediaQuery.of(layoutContext).size.width - 64,
                    );
                    return FushiColorPicker(
                      pickerColor: current,
                      onColorChanged: (Color c) {
                        // 强制不透明（文字色透明无意义；也保证非哨兵 0）。
                        final Color opaque = Color(
                          0xFF000000 | (c.value & 0xFFFFFF),
                        );
                        _src.setLyricsTextColor(opaque.value);
                        setState(() {});
                        widget.onStyleChanged?.call();
                      },
                      paletteWidth: pickerWidth,
                      paletteHeight: pickerWidth * 0.5,
                    );
                  },
            )
          : null,
    );
  }

  /// 歌词模式当前行的逐字跟读渐变开关（`lyrics_sweep`，默认开）。live 维度：
  /// 写偏好 → `_updateLyricsStyleLive` 换 body class，不重建歌词页。
  Widget _lyricsSweepRow() {
    return AdaptiveSettingsSwitchRow(
      key: const ValueKey<String>('reader_lyrics_sweep'),
      title: t.lyrics_sweep,
      subtitle: t.lyrics_sweep_hint,
      value: _src.lyricsSweep,
      onChanged: (bool enabled) async {
        await _src.setLyricsSweep(enabled);
        if (!mounted) return;
        setState(() {});
        widget.onStyleChanged?.call();
      },
    );
  }

  /// 歌词模式播放控件布局：新版（默认）/ 经典（`lyrics_controls_style`），MD3 与
  /// Apple 两套设计系统都适用。
  /// 纯 Flutter 覆盖层布局，写偏好后 source 经 chrome 重建通道让覆盖层重排。
  Widget _lyricsControlsStyleRow() {
    return AdaptiveSettingsSegmentedRow<LyricsControlsStyle>(
      key: const ValueKey<String>('reader_lyrics_controls_style'),
      title: t.lyrics_controls_style,
      subtitle: t.lyrics_controls_style_hint,
      icon: FushiIcons.dashboardCustomize,
      segments: <ButtonSegment<LyricsControlsStyle>>[
        ButtonSegment<LyricsControlsStyle>(
          value: LyricsControlsStyle.modern,
          label: Text(t.lyrics_controls_style_modern),
        ),
        ButtonSegment<LyricsControlsStyle>(
          value: LyricsControlsStyle.classic,
          label: Text(t.lyrics_controls_style_classic),
        ),
      ],
      selected: _src.lyricsControlsStyle,
      onChanged: (LyricsControlsStyle style) async {
        await _src.setLyricsControlsStyle(style);
        if (mounted) setState(() {});
      },
    );
  }

  /// 歌词模式播放走过插图时的提示方式：弹出停留（默认）/ 红点
  /// （`lyrics_illustration_cue`）。停留秒数复用「图片暂停」。
  Widget _lyricsIllustrationCueRow() {
    return AdaptiveSettingsSegmentedRow<LyricsIllustrationCue>(
      key: const ValueKey<String>('reader_lyrics_illustration_cue'),
      title: t.lyrics_illustration_cue,
      subtitle: t.lyrics_illustration_cue_hint,
      icon: FushiIcons.collections,
      segments: <ButtonSegment<LyricsIllustrationCue>>[
        ButtonSegment<LyricsIllustrationCue>(
          value: LyricsIllustrationCue.popup,
          label: Text(t.lyrics_illustration_cue_popup),
        ),
        ButtonSegment<LyricsIllustrationCue>(
          value: LyricsIllustrationCue.dot,
          label: Text(t.lyrics_illustration_cue_dot),
        ),
      ],
      selected: _src.lyricsIllustrationCue,
      onChanged: (LyricsIllustrationCue cue) async {
        await _src.setLyricsIllustrationCue(cue);
        if (mounted) setState(() {});
      },
    );
  }

  /// 歌词模式「显示未朗读的原文」（`lyrics_show_skipped_text`，默认开）：两句之间
  /// 没被任何字幕认领的原文以灰色小字显示。live 维度：写偏好 →
  /// `_updateLyricsStyleLive` 换 body class，不重建歌词页。
  Widget _lyricsSkippedTextRow() {
    return AdaptiveSettingsSwitchRow(
      key: const ValueKey<String>('reader_lyrics_skipped_text'),
      title: t.lyrics_skipped_text_show,
      subtitle: t.lyrics_skipped_text_show_hint,
      value: _src.lyricsShowSkippedText,
      onChanged: (bool enabled) async {
        await _src.setLyricsShowSkippedText(enabled);
        if (!mounted) return;
        setState(() {});
        widget.onStyleChanged?.call();
      },
    );
  }

  /// 有声书「当前句高亮」样式组：正文底色开关、正文字色、歌词逐字渐变。三项
  /// 正交，能组合出「底色 + 原字色」（默认）、「只变字色、无底色」、「底色 +
  /// 字色」，歌词模式另可关掉渐变只留纯色。底色的颜色本身仍在主题编辑器里调。
  Widget _buildAudioHighlightStyleSection(BuildContext context) {
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('reader_audio_highlight_style'),
      title: t.audiobook_highlight_section,
      children: <Widget>[
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('reader_audio_highlight_background'),
          title: t.audiobook_highlight_background,
          subtitle: t.audiobook_highlight_background_hint,
          value: _src.audioHighlightBackground,
          onChanged: (bool enabled) async {
            await _src.setAudioHighlightBackground(enabled);
            if (!mounted) return;
            setState(() {});
            widget.onStyleChanged?.call();
          },
        ),
        _buildAudioHighlightTextColorRow(context),
        _lyricsSweepRow(),
      ],
    );
  }

  /// 正文当前句字色。开关 = 是否自定义（关 = 不改字色，哨兵 0）；开时展开取色器。
  Widget _buildAudioHighlightTextColorRow(BuildContext context) {
    final int stored = _src.audioHighlightTextColor;
    final bool custom = stored != 0;
    final Color seedFallback =
        _appModel.themeNotifier.audioHighlightColor ??
        Theme.of(context).colorScheme.primary;
    final Color current = custom ? Color(stored) : seedFallback;
    return AdaptiveSettingsSwitchActionRow(
      key: const ValueKey<String>('reader_audio_highlight_text_color'),
      title: t.audiobook_highlight_text_color,
      subtitle: t.audiobook_highlight_text_color_hint,
      value: custom,
      onChanged: (bool enabled) async {
        // 开启时种不透明的高亮色（避免落哨兵 0）；关闭回到不改字色。
        await _src.setAudioHighlightTextColor(
          enabled ? 0xFF000000 | (seedFallback.toARGB32() & 0xFFFFFF) : 0,
        );
        if (!mounted) return;
        setState(() {});
        widget.onStyleChanged?.call();
      },
      body: Row(
        children: [
          FushiColorSwatch(
            color: current,
            size: 20,
            shape: FushiColorSwatchShape.dot,
            borderColor: Theme.of(context).dividerColor,
          ),
        ],
      ),
      panel: custom
          ? LayoutBuilder(
              builder:
                  (BuildContext layoutContext, BoxConstraints constraints) {
                    final double pickerWidth = constraints.maxWidth.clamp(
                      0.0,
                      MediaQuery.of(layoutContext).size.width - 64,
                    );
                    return FushiColorPicker(
                      pickerColor: current,
                      onColorChanged: (Color c) {
                        _src.setAudioHighlightTextColor(
                          0xFF000000 | (c.toARGB32() & 0xFFFFFF),
                        );
                        setState(() {});
                        widget.onStyleChanged?.call();
                      },
                      paletteWidth: pickerWidth,
                      paletteHeight: pickerWidth * 0.5,
                    );
                  },
            )
          : null,
    );
  }

  Widget _numberStepper({
    required String label,
    required double value,
    required double step,
    required double min,
    required double max,
    required String Function(double) format,
    required ValueChanged<double> onChanged,
  }) {
    return AdaptiveSettingsStepperRow(
      title: label,
      value: value,
      step: step,
      min: min,
      max: max,
      format: format,
      onChanged: onChanged,
    );
  }

  /// 收藏行副标题：`书名 - 章节 - 时间`，末尾追加阅读位置百分比（解析成功时）。
  String _favoriteMetaLabel(FavoriteSentence favorite, DateFormat fmt) {
    // 面板就在这本书里：不再重复书名，只报 章名 · 时间 · 位置。
    final String? position = widget.favoritePositionLabel?.call(favorite);
    return <String>[
      if (favorite.chapterLabel != null && favorite.chapterLabel!.isNotEmpty)
        favorite.chapterLabel!,
      fmt.format(favorite.createdAt),
      if (position != null) position,
    ].join(' · ');
  }

  Widget _buildFavoritesSection(BuildContext context, ThemeData theme) {
    final DateFormat fmt = DateFormat('MM/dd HH:mm');
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<FavoriteSentence> favorites = _favorites;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReaderPanelSectionLabel(t.favorites(n: favorites.length)),
        for (int i = 0; i < favorites.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacing.gap),
            child: FushiStaggeredEntrance(
              index: i,
              child: AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                child: _pendingFavoriteDeletes.containsKey(favorites[i])
                    ? _InBookFavoriteUndoRow(
                        favorite: favorites[i],
                        onUndo: () => _undoFavoriteDelete(favorites[i]),
                      )
                    : _buildFavoriteRow(context, favorites[i], fmt),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildFavoriteRow(
    BuildContext context,
    FavoriteSentence favorite,
    DateFormat fmt,
  ) {
    return _InBookFavoriteRow(
      favorite: favorite,
      // BUG-875 附带（用户反馈）：收藏行加「阅读位置」百分比（如 78.6%），
      // 让用户不放音频 / 不复制文本也能一眼看出这条收藏在书里的位置。位置解析
      // 失败（章字符账本未就绪）时不追加、只显示原元信息。
      metaLabel: _favoriteMetaLabel(favorite, fmt),
      color: _highlightColor(favorite.color),
      recoloring: _recoloringFavoriteId == favorite.id,
      onToggleRecolor: widget.onRecolorFavorite == null
          ? null
          : () => _toggleFavoriteRecolor(favorite),
      onPickColor: (String color) =>
          unawaited(_recolorFavorite(favorite, color)),
      onPlay: widget.onPlayFavorite == null
          ? null
          : () async => widget.onPlayFavorite?.call(favorite),
      onJump: favorite.sectionIndex == null || widget.onJumpToFavorite == null
          ? null
          : () async {
              Navigator.of(context).pop();
              await widget.onJumpToFavorite?.call(favorite);
            },
      onCopy: () {
        Clipboard.setData(ClipboardData(text: favorite.text));
        // 2026-10 体验优化：提示文案是「已复制」而不是动作名「复制」。
        FushiToast.show(
          msg: t.copied_to_clipboard,
          severity: ToastSeverity.success,
        );
      },
      onDelete: () => _markFavoriteDeleted(favorite),
    );
  }

  static Color _highlightColor(String? color) {
    switch (color) {
      case 'green':
        return const Color(0xFF00C853);
      case 'blue':
        return const Color(0xFF448AFF);
      case 'pink':
        return const Color(0xFFFF4081);
      case 'purple':
        return const Color(0xFFAA00FF);
      default:
        return FushiColor.defaultHighlightYellow;
    }
  }

  Widget _buildActionRow(BuildContext context) {
    // 每个按钮包进 Expanded：行宽被均分，单个槽位宽度由可用宽度决定，
    // 不再受标签固有宽度 + 固定内边距之和驱动。这样任何语言/任意长标签
    // 都不会让 Row 溢出（spaceAround 只会分配正余白、负余白照样溢出）。
    return Row(
      children: [
        if (widget.onToggleLyricsMode != null)
          Expanded(
            child: Semantics(
              identifier: 'fushi.reader.quick_settings.lyrics_toggle',
              child: _actionBtn(
                context,
                key: const ValueKey<String>('fushi_lyrics_mode_toggle'),
                icon: widget.lyricsMode
                    ? FushiIcons.readingMode
                    : FushiIcons.lyrics,
                label: widget.lyricsMode ? t.book_mode : t.lyrics_mode,
                onTap: () {
                  Navigator.of(context).pop();
                  widget.onToggleLyricsMode!();
                },
              ),
            ),
          ),
        Expanded(
          child: _actionBtn(
            context,
            icon: FushiIcons.exitToApp,
            label: t.action_exit,
            onTap: () {
              if (_exitScheduled) {
                return;
              }
              _exitScheduled = true;
              final VoidCallback exitReader = widget.onExitReader;
              Navigator.of(context).pop();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                exitReader();
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _actionBtn(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.gap + tokens.spacing.gap / 2,
        vertical: tokens.spacing.gap * 0.75,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FushiIcon(icon, size: 20, color: theme.colorScheme.onSurface),
          SizedBox(height: tokens.spacing.gap / 2),
          Text(
            label,
            style: theme.textTheme.labelSmall,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    // Under FushiFocusRoot the registered FushiActivatableFocusTarget below
    // is the single focus stop; keep the press feedback for mouse/touch but
    // stop it grabbing a competing, unregistered focus node.
    final bool focusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    final Widget button = FushiSkinSwitch(
      material: (_) => InkWell(
        key: key,
        onTap: onTap,
        canRequestFocus: !focusRoot,
        borderRadius: tokens.radii.controlRadius,
        child: content,
      ),
      apple: (_) => ExcludeFocus(
        excluding: focusRoot,
        child: FushiPlainButton(
          key: key,
          onPressed: onTap,
          borderRadius: tokens.radii.controlRadius,
          child: content,
        ),
      ),
    );
    // A bare InkWell is invisible to the directional focus controller (it walks
    // only registered targets), so the whole action strip was skipped. Register
    // each button as a single focus stop that A/Enter activates.
    if (!focusRoot) return button;
    return FushiActivatableFocusTarget(
      focusIdPrefix: 'reader-action',
      onTap: onTap,
      child: button,
    );
  }
}

class _InBookTocRow extends StatelessWidget {
  const _InBookTocRow({
    super.key,
    required this.entry,
    this.level = 0,
    this.state = ReaderTocRowState.unread,
    this.progress,
    this.onTap,
    this.foldable = false,
    this.expanded = false,
    this.onToggleExpanded,
  });

  final TtuTocEntry entry;

  /// 层级（0 = 顶层），见 [readerTocHierarchy]。
  final int level;
  final ReaderTocRowState state;

  /// 当前章的章内进度。
  final String? progress;
  final VoidCallback? onTap;

  /// 有子节可折叠时，行尾给一个展开 / 收起箭头（旋转动画）。
  final bool foldable;
  final bool expanded;
  final VoidCallback? onToggleExpanded;

  @override
  Widget build(BuildContext context) {
    // 视觉见 [ReaderTocRow]：层级缩进 + 引导线、当前章整行色块 + 章内进度、
    // 已读淡化；章节名最多 [ReaderTocRow.titleMaxLines] 行（TODO-1055）。
    return ReaderTocRow(
      title: entry.label.isEmpty ? t.untitled_chapter : entry.label,
      level: level,
      header: entry.isHeader,
      state: state,
      foldable: foldable,
      expanded: expanded,
      onToggleExpanded: onToggleExpanded,
      trailing: progress,
      foldKey: ValueKey<String>('fushi_toc_fold_${entry.label}'),
      onTap: onTap,
    );
  }
}

class _InBookSearchResultRow extends StatelessWidget {
  const _InBookSearchResultRow({
    super.key,
    required this.chapterLabel,
    required this.text,
    required this.matchStart,
    required this.matchEnd,
    required this.onTap,
  });

  final String chapterLabel;

  /// 命中前后文与命中区间（[matchStart], [matchEnd]）。
  final String text;
  final int matchStart;
  final int matchEnd;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 引文卡：上标章名、正文命中词高亮（[ReaderQuoteCard.highlight]），整卡可点、
    // 焦点可遍历（登记为 reader-search-result 可激活目标）。
    return ReaderQuoteCard(
      overline: chapterLabel,
      text: text,
      highlight: TextRange(start: matchStart, end: matchEnd),
      textKey: const ValueKey<String>('reader_search_result_text'),
      maxLines: 3,
      onTap: onTap,
      focusIdPrefix: 'reader-search-result',
    );
  }
}

class _InBookFavoriteRow extends StatelessWidget {
  const _InBookFavoriteRow({
    required this.favorite,
    required this.metaLabel,
    required this.color,
    required this.onCopy,
    required this.onDelete,
    required this.onPickColor,
    this.recoloring = false,
    this.onToggleRecolor,
    this.onPlay,
    this.onJump,
  });

  final FavoriteSentence favorite;
  final String metaLabel;
  final Color color;
  final VoidCallback? onPlay;
  final VoidCallback? onJump;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  /// 行尾是否正展开五个色点（改颜色）。
  final bool recoloring;

  /// 「改颜色」按钮：展开 / 收起色点。null = 不提供改色。
  final VoidCallback? onToggleRecolor;
  final ValueChanged<String> onPickColor;

  static String _colorLabel(String name) => switch (name) {
    'green' => t.reader_favorite_color_green,
    'blue' => t.reader_favorite_color_blue,
    'pink' => t.reader_favorite_color_pink,
    'purple' => t.reader_favorite_color_purple,
    _ => t.reader_favorite_color_yellow,
  };

  /// 改色态：五个色点（当前色描边）+ 收起。
  Widget _colorPicker() {
    final String current = normalizeFavoriteHighlightColor(favorite.color);
    return Row(
      key: ValueKey<String>('in_book_favorite_colors_${favorite.id}'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final MapEntry<String, Color> e
            in kFavoriteHighlightColors.entries)
          FavoriteHighlightColorDot(
            key: ValueKey<String>(
              'in_book_favorite_color_${favorite.id}_${e.key}',
            ),
            color: e.value,
            selected: e.key == current,
            semanticLabel: _colorLabel(e.key),
            focusIdPrefix: 'reader-favorite-color',
            onTap: () => onPickColor(e.key),
          ),
        _InBookIconButton(
          materialIcon: FushiIcons.close,
          cupertinoIcon: CupertinoIcons.xmark,
          tooltip: t.cancel,
          onPressed: onToggleRecolor!,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 引文卡：左侧细色条 = 收藏高亮色；整卡点击跳到该句（单独的跳转图标与之
    // 重复，已移除）；右下 播放 / 复制 / 删除。
    return ReaderQuoteCard(
      key: ValueKey<String>('in_book_favorite_${favorite.id}'),
      railColor: color,
      text: favorite.text,
      maxLines: 6,
      meta: metaLabel,
      onTap: onJump,
      focusIdPrefix: 'reader-favorite',
      actions: <Widget>[
        // 改色态与常规动作互换，淡入淡出 + 尺寸过渡（时长取 FushiMotion）。
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.enter,
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            child: recoloring && onToggleRecolor != null
                ? _colorPicker()
                : _actions(tokens),
          ),
        ),
      ],
    );
  }

  Widget _actions(FushiDesignTokens tokens) {
    return Row(
      key: ValueKey<String>('in_book_favorite_actions_${favorite.id}'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (onToggleRecolor != null) ...[
          _InBookIconButton(
            materialIcon: FushiIcons.appearance,
            cupertinoIcon: CupertinoIcons.paintbrush,
            tooltip: t.reader_favorite_recolor,
            onPressed: onToggleRecolor!,
          ),
          SizedBox(width: tokens.spacing.gap),
        ],
        if (onPlay != null) ...[
          _InBookIconButton(
            materialIcon: FushiIcons.volumeUp,
            cupertinoIcon: CupertinoIcons.speaker_2,
            tooltip: t.play,
            onPressed: onPlay!,
          ),
          // 2026-10 体验优化：按钮间距 ≥ 8，避免复制 / 删除误触。
          SizedBox(width: tokens.spacing.gap),
        ],
        _InBookIconButton(
          materialIcon: FushiIcons.copy,
          cupertinoIcon: CupertinoIcons.doc_on_doc,
          tooltip: t.copy,
          onPressed: onCopy,
        ),
        SizedBox(width: tokens.spacing.gap),
        _InBookIconButton(
          materialIcon: FushiIcons.delete,
          cupertinoIcon: CupertinoIcons.delete,
          tooltip: t.options_delete,
          destructive: true,
          onPressed: onDelete,
        ),
      ],
    );
  }
}

/// 书签行：标题，下接备注与「页码 · 时间」，行尾是全书位置与编辑 / 删除；整行点击
/// 跳转。备注是用户写的内容，全文显示。
class _InBookBookmarkRow extends StatelessWidget {
  const _InBookBookmarkRow({
    required this.title,
    required this.meta,
    required this.onDelete,
    this.note,
    this.position,
    this.onEdit,
    this.onJump,
    super.key,
  });

  final String title;
  final String? note;
  final String meta;

  /// 在全书哪里（`55.9%`）；null = 算不出来，不显示。
  final String? position;
  final VoidCallback? onEdit;
  final VoidCallback? onJump;
  final VoidCallback onDelete;

  /// 备注不截断：只是个不会碰到的上限（[Text] 的 null 会回落到行组件的两行）。
  static const int _noteMaxLines = 1000;

  @override
  Widget build(BuildContext context) {
    final String noteText = note?.trim() ?? '';
    return FushiListItem(
      onTap: onJump,
      title: Text(title),
      titleMaxLines: isReaderAnnotation(title) ? null : 2,
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (noteText.isNotEmpty) Text(noteText, maxLines: _noteMaxLines),
          Text(meta),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (position case final String label)
            Text(label, style: Theme.of(context).textTheme.labelMedium),
          if (onEdit case final VoidCallback edit)
            _InBookIconButton(
              materialIcon: FushiIcons.edit,
              cupertinoIcon: CupertinoIcons.pencil,
              tooltip: t.reader_bookmark_edit,
              onPressed: edit,
            ),
          _InBookIconButton(
            materialIcon: FushiIcons.delete,
            cupertinoIcon: CupertinoIcons.delete,
            tooltip: t.reader_bookmark_delete,
            destructive: true,
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// 2026-10 体验优化：收藏句删除后的撤销窗口行——原文划线 + 「撤销」按钮。
class _InBookFavoriteUndoRow extends StatelessWidget {
  const _InBookFavoriteUndoRow({required this.favorite, required this.onUndo});

  final FavoriteSentence favorite;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      key: ValueKey<String>('in_book_favorite_undo_${favorite.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.rowHorizontal,
        vertical: tokens.spacing.gap / 2,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              favorite.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                decoration: TextDecoration.lineThrough,
              ),
            ),
          ),
          SizedBox(width: tokens.spacing.gap),
          FushiTextButton(onPressed: onUndo, child: Text(t.undo)),
        ],
      ),
    );
  }
}

class _InBookIconButton extends StatelessWidget {
  const _InBookIconButton({
    required this.materialIcon,
    required this.cupertinoIcon,
    required this.tooltip,
    required this.onPressed,
    this.destructive = false,
  });

  final IconData materialIcon;
  final IconData cupertinoIcon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final Color color = destructive
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.onSurfaceVariant;

    return FushiIconButton(
      icon: materialIcon,
      size: 18,
      enabledColor: color,
      tooltip: tooltip,
      // 2026-10 体验优化：命中区 32 → 48（标准触控目标）。
      constraints: const BoxConstraints(
        minWidth: kMinInteractiveDimension,
        minHeight: kMinInteractiveDimension,
      ),
      padding: EdgeInsets.zero,
      onTap: onPressed,
    );
  }
}

/// 有声书音量行：拖动按 1% 一档吸附，键盘 / 手柄左右键单按 5% 一步。
///
/// 粒度拆成两个常量：拖动要「细」（1% 档位足够精修不同书的响度差异），但
/// 方向键 / D-pad 若也按 1% 走，0–200% 全程要按 200 下，单按步进就退化成
/// 不可用 —— 所以按键步进固定 5%（仍比旧的 10% 细一倍），经
/// [AdaptiveSettingsSliderRow.step] 与拖动档位解耦。200 档刻度点过密时
/// Material Slider 自动不画（SDK 阈值 trackWidth/divisions >= 3*tickWidth），
/// 轨道保持干净；Cupertino 滑条本就不画刻度。
///
/// 独立成公开 widget（而非 sheet 私有方法）是为了让行为测试不实例化
/// [AudiobookPlayerController]（其构造即持有 just_audio 平台播放器，
/// headless 测试不可用）就能直接 pump 验证步进 / 档位 / 读数。
class AudiobookVolumeRow extends StatelessWidget {
  const AudiobookVolumeRow({
    required this.volume,
    required this.onChanged,
    super.key,
  });

  /// 音量上限（200%，与 [AudiobookPlayerController.setVolume] 的 clamp 一致）。
  /// 范围 / 档位 / 步进的唯一口径在 [AudiobookVolumeSlider]（漫画有声播放条的音量
  /// 弹层同用）。
  static const double maxVolume = AudiobookVolumeSlider.maxVolume;

  /// 拖动吸附档数：0–200% 共 200 档 = 1% 一档。
  static const int sliderDivisions = AudiobookVolumeSlider.sliderDivisions;

  /// 键盘 / 手柄左右键单按步进：5%。
  static const double keyStep = AudiobookVolumeSlider.keyStep;

  /// 当前音量（0.0–2.0，1.0 = 100%）。
  final double volume;

  /// 音量变化回调（已按档位吸附 / 步进对齐的值）。
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final double value = volume.clamp(0.0, maxVolume);
    final String percentLabel = AudiobookVolumeSlider.format(value);
    return AdaptiveSettingsSliderRow(
      // 与速度行同款的标题实时读数：1%/5% 的细步进没有可见读数等于白调。
      title: '${t.audio_volume} ($percentLabel)',
      icon: FushiIcons.volumeUp,
      value: value,
      max: maxVolume,
      divisions: sliderDivisions,
      label: percentLabel,
      step: keyStep,
      onChanged: onChanged,
    );
  }
}

/// 导航侧板的分页（目录 / 收藏 / 搜索）。
enum _ReaderNavTab { contents, favorites, search }

/// 目录区的卷 chip 行（BUG-2521）。
///
/// 用户实报：合集十几卷时当前卷（带书本图标）在行尾、要自己横滚才找得到。打开时
/// 把当前卷 chip 滚到行中央（两端不够时 [ScrollPosition.ensureVisible] 自然贴边），
/// 只做一次（[centerCurrent] 由面板会话记着），之后由用户自己滚。chip 宽度随卷名
/// 而变，所以不按像素算，而是首帧布局后量当前 chip 的渲染对象；卷数是个位到几十，
/// 整行一次建完（不用懒构建的 ListView——视口外的 chip 没有渲染对象就量不到）。
/// 只对最近这层横向滚动视图对齐：[Scrollable.ensureVisible] 会连带外层纵向页面和
/// TabBarView 一起对齐。时长走 [fushiMotionDuration]（减弱动态效果直接落位）。
class _ReaderVolumeChipRow extends StatefulWidget {
  const _ReaderVolumeChipRow({
    required this.labels,
    required this.currentIndex,
    required this.viewedIndex,
    required this.gap,
    required this.centerCurrent,
    required this.onCentered,
    required this.onSelected,
  });

  final List<String> labels;
  final int currentIndex;
  final int viewedIndex;
  final double gap;
  final bool centerCurrent;
  final VoidCallback onCentered;
  final ValueChanged<int> onSelected;

  @override
  State<_ReaderVolumeChipRow> createState() => _ReaderVolumeChipRowState();
}

class _ReaderVolumeChipRowState extends State<_ReaderVolumeChipRow>
    with StateResourceScope<_ReaderVolumeChipRow> {
  final GlobalKey _currentChipKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.centerCurrent) {
      schedulePostFrame((_) => _centerCurrent());
    }
  }

  void _centerCurrent() {
    if (!mounted) return;
    final BuildContext? chipContext = _currentChipKey.currentContext;
    final RenderObject? chip = chipContext?.findRenderObject();
    final ScrollableState? scrollable = chipContext == null
        ? null
        : Scrollable.maybeOf(chipContext);
    if (chip == null || scrollable == null) return;
    widget.onCentered();
    unawaited(
      scrollable.position.ensureVisible(
        chip,
        alignment: 0.5,
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: HorizontalDragScrollable(
        child: SingleChildScrollView(
          key: const ValueKey<String>('reader-toc-volume-chips'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: widget.gap / 2),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < widget.labels.length; i++) ...<Widget>[
                if (i > 0) SizedBox(width: widget.gap),
                KeyedSubtree(
                  key: i == widget.currentIndex ? _currentChipKey : null,
                  child: FushiChoiceChip(
                    key: ValueKey<String>('reader-toc-volume-chip-$i'),
                    label: Text(
                      widget.labels[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    avatar: i == widget.currentIndex
                        ? const FushiIcon(FushiIcons.books, size: 16)
                        : null,
                    selected: i == widget.viewedIndex,
                    onSelected: (bool _) => widget.onSelected(i),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 导航面板「收藏」页的分段：书签 / 收藏句子。
enum _ReaderFavoritesSegment { bookmarks, favorites }
