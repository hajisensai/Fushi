import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:flutter/rendering.dart' show FlexParentData, RenderFlex;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';

import 'package:fushi/src/media/collections/add_to_collection_dialog.dart'
    show CollectionMemberVisibility, pickTargetCollectionForMembers;
import 'package:fushi/src/media/collections/collection_art_scrape.dart';
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show CollectionAiClientFactory;
import 'package:fushi/src/media/collections/collection_detail_hero.dart';
import 'package:fushi/src/media/collections/collection_drag.dart'
    show LibraryDragReorderScope, LibraryReorderCell;
import 'package:fushi/src/media/collections/collection_tag_row.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout, shellContentLayoutOf, shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_series_cover_block.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show
        FushiCoverBlockScope,
        FushiCoverBlockSize,
        fushiCoverBlockRadius,
        fushiCoverImageOf;
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show SliverFushiCoverBlocks, kFushiCoverBlockTargetWidthSingle;
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi/src/media/collections/collection_member_view.dart';
import 'package:fushi/src/media/tags/tag_chips.dart';
import 'package:fushi/src/media/tags/tag_picker_sheet.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/library_reorder.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show ShelfReadStatus;
import 'package:fushi/src/media/collections/collection_one_key_sort.dart'
    show
        collectionDetailSortPrefKey,
        kCollectionDetailManualSortValue,
        loadCollectionMemberMeta,
        sortedCollectionRows;
import 'package:fushi/src/media/collections/collection_shelf_row.dart'
    show unifiedShelfCardLayout;
import 'package:fushi/src/pages/implementations/collection_detail_shared.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart'
    show DialogListAction, MediaItemDialogFrame, showMediaItemActions;
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show ShelfCoverFrame, ShelfGridCellInset, shelfBookCellAspectRatio;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_grid.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/components/fushi_divider.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/pages/implementations/library_view_options.dart'
    show libraryGridSizeClassOf;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 合集详情页（书架 / 漫画库 / 游戏库共用；2026-10-06 M3E 重设计）。
///
/// - **hero**（[CollectionDetailHeroCard]）：堆叠封面 + 合集名 + 项数 / 读完数 +
///   整体进度波浪条 + 「继续」主按钮 + 彩色标签 chip；宽屏左右排、窄屏上下排。
/// - **成员工具条**：合集内搜索、筛选（标签 / 阅读状态）、排序（卷号 / 添加时间 /
///   阅读时间 / 手动）、网格 ↔ 列表、多选。卷号 / 添加时间 / 阅读时间是**视图排序**
///   （不落库），「存为手动顺序」才写穿 sortIndex（即旧的一键整理）。
/// - **成员**：无筛选的网格是可拖排网格（[FushiReorderableGrid]，消缩放 2D 拖排，
///   落盘 sortIndex 与库页合集行同源，筛选态下保序合并 [mergeCollectionOrder]）；
///   其余是错峰进场的普通网格 / 列表。长按与库页卡片同一时机直接弹成员菜单；
///   触屏重排从菜单「排序」进入排序模式（[LibraryReorderHost]，筛选 / 列表下
///   也进拖排网格），底部 [LibraryReorderBar]「完成」退出。
/// - **多选批量**：移出合集、打标签（共享 [showTagPicker]）、标记读完 / 未读、移到
///   其他合集；底部 M3E 浮动操作栏（spring 进出）。
///
/// 成员卡由调用方 [memberCardBuilder] 按 mediaType/entryKey 提供；进度 / 封面 /
/// 读完状态由可选的 [memberInfoOf] 提供（不传时进度、阅读状态筛选、标记读完不出现）。
/// 删除合集只解链、绝不删条目（除非勾选连同成员一起删）；移空后合集自删并退回上层。
class MediaCollectionGridDetailPage extends StatefulWidget {
  const MediaCollectionGridDetailPage({
    required this.database,
    required this.collection,
    required this.memberCardBuilder,
    required this.onChanged,
    this.onOpenMember,
    this.onShowMemberMenu,
    this.onDeleteMembersMedia,
    this.deleteMembersStatisticsSubtitle,
    this.memberInfoOf,
    this.memberHasRichMetadata,
    this.collectionSeriesFallback,
    this.memberInfoRefresh,
    this.onSetMembersCompleted,
    this.isMemberVisible,
    this.collectionAiSettings,
    this.memberCoverOf,
    this.memberNsfwOf,
    this.aiClientFactory,
    this.artScrape,
    this.trackingSection,
    this.onPickBanner,
    this.onRecognizeText,
    this.onDownloadBooks,
    super.key,
  });

  /// 「识别文字」：给合集里的漫画卷排整卷 OCR（宿主弹勾选面板，可整套也可只勾
  /// 几卷）。null = 不出入口（不是漫画库 / 漫画模块关着 / 游戏库）。
  final Future<void> Function()? onRecognizeText;

  /// Shelf-owned action for collections with remote volumes.
  final Future<void> Function(BuildContext context)? onDownloadBooks;

  /// 「横幅…」：弹面板给合集挑横版背景（附加图组 backdrop，用户选的上来源锁），
  /// 返回横幅是否变了。null = 不出入口（宿主没装配）。
  final Future<bool> Function()? onPickBanner;

  /// The card's "Tracking" section under its members (series links of book
  /// and manga cards: one link counts every volume). Null = none (tracking
  /// off, games).
  final Widget? trackingSection;

  /// 书 / 漫画合集的「获取各卷封面与横幅」「清除已获取的封面」。null = 不提供
  /// （游戏库等）；合集里没有本地书或「在线服务」模块关着时也不出现。
  final CollectionArtScrape? artScrape;

  final FushiDatabase database;
  final MediaCollectionRow collection;

  /// 「排序」菜单的「AI 排序」用的 AI 指派来源。null = 不显示该项（AI 模块关着，
  /// 调用方按 `isAiModuleEnabled` 求值后传）。
  final AiSettingsSource? collectionAiSettings;

  /// 测试注入假 AI 客户端；生产为 null（默认构造）。
  final CollectionAiClientFactory? aiClientFactory;

  /// 按成员 (mediaType, entryKey) 渲染卡片；返回 null = 该成员当前不可见（孤儿/被过滤），
  /// 详情页跳过它。
  ///
  /// [onRemoveFromCollection]（详情页在此处注入 `() => _removeMember(row)`）供调用方把
  /// 「移出合集」接进该成员卡的**长按/右键对话框**（[MediaItemDialogPage] 的 extraActions）。
  /// 触摸/鼠标经网格接管走上下文菜单移出，但键盘/手柄用户是聚焦长按 A 弹卡片自身的
  /// [MediaItemDialogPage]（不经网格指针路径），若不注入就没有移出项——故给可聚焦对话框
  /// 补一条「移出合集」DialogAction，键盘/手柄用户不失能。
  final Widget? Function(
    String mediaType,
    String entryKey, {
    VoidCallback? onRemoveFromCollection,
  })
  memberCardBuilder;

  /// 打开某成员（点卡片 / 菜单「打开」/ hero「继续」）。null = 不提供打开。卡片自身的
  /// 手势被 [IgnorePointer] 屏蔽（避免其内部 long-press 与网格触摸拖拽争用），故「打开」
  /// 统一经此回调，由调用方按 (mediaType, entryKey) 找到条目并打开。
  final void Function(String mediaType, String entryKey)? onOpenMember;

  /// 与 [memberCardBuilder] 同一判据、但不建卡的可见性谓词：「移到其他合集」
  /// 弹窗按它数各合集的成员（BUG-3361）。null = 按原始成员行数。
  final CollectionMemberVisibility? isMemberVisible;

  /// 成员卡的上下文菜单（网格右键 / 触摸长按）。非 null 时整个菜单交给调用方：
  /// 书架传入与库页书卡**同一个**菜单构建（标签 / 标记读完 / 删除 / 重命名…再补
  /// 「移出合集」，[onRemoveFromCollection] 即本页的移出流程），合集内外右键一致
  /// （BUG-2969：此前合集内只有「打开 / 移出」两项，选不了标签、也读不出这是同一本书）。
  /// null = 本页自带的「打开 / 移出」精简菜单（游戏库等没有卡片级菜单的调用方）。
  final Future<void> Function(
    String mediaType,
    String entryKey, {
    required VoidCallback onRemoveFromCollection,
  })?
  onShowMemberMenu;

  /// 改名 / 删除 / 移出成员后刷新书架。
  final VoidCallback onChanged;

  /// 「删除合集」时可选连同成员本体一起删（默认不删，保持只解链语义）。null = 详情页
  /// 不提供该选项（确认框不显示复选框），退回纯解链删除。
  final Future<void> Function(
    List<MediaCollectionItemRow> members,
    bool deleteLocalFiles,
    bool deleteStatistics,
  )?
  onDeleteMembersMedia;

  /// 「同时删除统计数据」勾选行的副标题；null = 不提供该选项。
  final String? deleteMembersStatisticsSubtitle;

  /// 成员的展示信息（显示名 / 纯封面 / 进度 / 最后阅读时刻 / 读完）。null = 调用方
  /// 不提供：hero 不画进度、没有阅读状态筛选与「阅读时间」排序、没有标记读完。
  final CollectionMemberInfoResolver? memberInfoOf;

  /// 成员是否刮削过（有单本刮削资料或横版海报）；null = 认不出的成员。给了它时
  /// **窄屏**色块成员墙分两段：刮削过的在上段画色块，其余在下段画普通封面网格
  /// （与书架库墙同一规则，2026-11-16 用户拍板方案 A）。不给 = 不分段。
  final bool? Function(String mediaType, String entryKey)?
  memberHasRichMetadata;

  /// 合集自己没有刮削资料 / 背景图时，头部系列横幅借用的成员资料（书架：最前
  /// 那卷的单本刮削资料与横版海报）；null = 不借，头部保持原样。
  final ({FushiSeriesMeta meta, String? summary})? Function()?
  collectionSeriesFallback;

  /// 头部封面扇形 / 取色用的成员纯封面，[memberInfoOf] 没给封面时的后备。给游戏
  /// 这类没有阅读进度（不传 [memberInfoOf]，否则会冒出读完筛选 / 标记读完）但有
  /// 封面的成员用；null = 只认 [memberInfoOf] 的封面。
  final Widget? Function(String mediaType, String entryKey)? memberCoverOf;

  /// 头部成员封面（扇形 / 大封面）逐张判定 NSFW 用的宿主（拍板台 w04vrhUAaX）。
  /// null = 按成员行 [MediaNsfwTarget.collectionMember]；游戏要并入自己的成人向
  /// 标记，由调用方给。成员卡自己的封面由 [memberCardBuilder] 的卡壳负责。
  final MediaNsfwTarget? Function(String mediaType, String entryKey)?
  memberNsfwOf;

  /// [memberInfoOf] 背后的数据（最后阅读时刻 / 进度 / 读完）变了的通知。详情页是压在
  /// 阅读器之下的独立路由，不会因调用方的 provider 变化而重建；不订阅这条，读完一本
  /// 回到详情页，「继续阅读」与 hero 进度仍停在进页时的快照（4h4uGUck4k）。
  final Listenable? memberInfoRefresh;

  /// 多选「标记读完 / 未读」落库（调用方按成员种类写各自的读完真值）。null = 不提供。
  final Future<void> Function(
    List<MediaCollectionItemRow> members,
    bool completed,
  )?
  onSetMembersCompleted;

  @override
  State<MediaCollectionGridDetailPage> createState() =>
      _MediaCollectionGridDetailPageState();
}

class _MediaCollectionGridDetailPageState
    extends State<MediaCollectionGridDetailPage>
    with
        CollectionDetailShared<MediaCollectionGridDetailPage>,
        LibraryReorderHost<MediaCollectionGridDetailPage>,
        StateResourceScope<MediaCollectionGridDetailPage> {
  late String _name;
  List<MediaCollectionItemRow> _rows = const <MediaCollectionItemRow>[];

  @override
  FushiDatabase get detailDatabase => widget.database;
  @override
  MediaCollectionRow get detailCollection => widget.collection;
  @override
  String get detailName => _name;
  @override
  set detailName(String value) => _name = value;
  @override
  VoidCallback get detailOnChanged => widget.onChanged;

  bool _loading = true;

  /// 成员标题 / 导入时刻（四表现查，与一键整理同一份）。
  Map<String, ({String title, int importedAt})> _meta =
      const <String, ({String title, int importedAt})>{};

  /// 成员身份键 → 所挂标签 id（标签筛选用）。
  Map<String, Set<int>> _memberTagIds = const <String, Set<int>>{};

  /// 合集的刮削资料（[CollectionScrapeMeta] 行）与附加图组里 position 最小且
  /// 文件还在的横版背景图 / 艺术字路径（[_reload] 里一并取好、存在性探好，build
  /// 零 IO）。有其一时合集信息块换成系列海报 hero（[_buildSeriesHero]）。
  CollectionScrapeMetaRow? _scrapeMeta;
  String? _backdropPath;
  String? _logoPath;

  /// 全部标签（筛选面板取名 / 色）与合集自身的标签（hero）。
  List<BookTagRow> _allTags = const <BookTagRow>[];
  List<BookTagRow> _collectionTags = const <BookTagRow>[];

  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 默认按卷号：成员表 sortIndex 只是加入顺序（逐本加入、目录扫描序），不是
  /// 用户排出来的序——直接按它展示就是「21, 25, 24, 23, 22」。每合集偏好
  /// （[collectionDetailSortPrefKey]）记着用户选过的排序；用户保存过手动顺序
  /// （选「手动」/ 拖拽 / 存为手动顺序 / 一键整理）后才默认走手动序。
  CollectionMemberSort _sort = CollectionMemberSort.volume;

  /// 排序偏好只在首次加载时读一次；之后成员增删的 reload 不覆盖本页当前选择。
  bool _sortPrefLoaded = false;
  CollectionMemberViewMode _viewMode = CollectionMemberViewMode.grid;
  Set<int> _tagFilter = <int>{};
  ShelfReadStatus? _statusFilter;
  bool _filtersOpen = false;
  bool _selecting = false;
  final Set<String> _selected = <String>{};

  /// 排序模式（成员菜单「排序」进入）：触屏按住即拖，见 [LibraryReorderHost]。
  bool _reordering = false;

  /// hero 滚出视口后 AppBar 才显示合集名。
  bool _titleVisible = false;

  @override
  void initState() {
    super.initState();
    _name = widget.collection.name;
    _scroll.addListener(_onScroll);
    final Listenable? memberInfoRefresh = widget.memberInfoRefresh;
    if (memberInfoRefresh != null) {
      listenTo(memberInfoRefresh, _onMemberInfoChanged, slot: #memberInfo);
    } else {
      onTeardown(() {}, slot: #memberInfo);
    }
    _reload();
  }

  void _onMemberInfoChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant MediaCollectionGridDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.memberInfoRefresh != widget.memberInfoRefresh) {
      final Listenable? memberInfoRefresh = widget.memberInfoRefresh;
      if (memberInfoRefresh != null) {
        listenTo(memberInfoRefresh, _onMemberInfoChanged, slot: #memberInfo);
      } else {
        onTeardown(() {}, slot: #memberInfo);
      }
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onScroll() {
    final bool visible = _scroll.hasClients && _scroll.offset > 220;
    if (visible != _titleVisible) setState(() => _titleVisible = visible);
  }

  Future<void> _reload() async {
    final FushiDatabase db = widget.database;
    final List<MediaCollectionItemRow> rows = await db.getCollectionItems(
      widget.collection.id,
    );
    final Map<String, ({String title, int importedAt})> meta =
        await loadCollectionMemberMeta(db);
    final List<BookTagRow> allTags = await db.getAllTags();
    final List<BookTagRow> collectionTags = await db.getTagsForCollection(
      widget.collection.id,
    );
    final CollectionScrapeMetaRow? scrapeMeta = await db
        .getCollectionScrapeMeta(widget.collection.id);
    final List<MediaImageRow> images = await db.getMediaImagesForCollection(
      widget.collection.id,
    );
    final String? backdropPath = await _firstExistingImage(
      images,
      MediaImageKind.backdrop,
    );
    final String? logoPath = await _firstExistingImage(
      images,
      MediaImageKind.logo,
    );
    CollectionMemberSort? savedSort;
    if (!_sortPrefLoaded) {
      final String? raw = await db.getPref(
        collectionDetailSortPrefKey(widget.collection.id),
      );
      for (final CollectionMemberSort s in CollectionMemberSort.values) {
        if (s.name == raw) savedSort = s;
      }
      // 阅读时间排序要靠调用方给的最后阅读时刻；没有就回落默认卷号。
      if (savedSort == CollectionMemberSort.read &&
          widget.memberInfoOf == null) {
        savedSort = null;
      }
    }
    if (!mounted) return;
    final CollectionMemberSort? restoredSort = savedSort;
    setState(() {
      if (!_sortPrefLoaded) {
        _sortPrefLoaded = true;
        if (restoredSort != null) _sort = restoredSort;
      }
      _rows = rows;
      _meta = meta;
      _allTags = allTags;
      _collectionTags = collectionTags;
      _scrapeMeta = scrapeMeta;
      _backdropPath = backdropPath;
      _logoPath = logoPath;
      _loading = false;
      _selected.retainWhere(
        (String key) => rows.any(
          (MediaCollectionItemRow r) => '${r.mediaType}|${r.entryKey}' == key,
        ),
      );
    });
    // 成员标签只供筛选用，逐个成员要查一次库：放在内容上屏之后，大合集不必等它。
    final Map<String, Set<int>> tagIds = <String, Set<int>>{};
    for (final (int i, MediaRef? ref) in (await tagRefsForMembers(
      db,
      rows,
    )).indexed) {
      if (ref == null) continue;
      final MediaCollectionItemRow row = rows[i];
      tagIds['${row.mediaType}|${row.entryKey}'] = <int>{
        for (final BookTagRow tag in await tagsForMediaRef(db, ref)) tag.id,
      };
    }
    // 期间又重读过一次：成员已经换了，让那一次来写。
    if (mounted && identical(_rows, rows)) {
      setState(() => _memberTagIds = tagIds);
    }
  }

  /// [images] 里 [kind] 种类、文件还在的第一张（用户选的优先，再按 position）的
  /// 路径；没有为 null。
  static Future<String?> _firstExistingImage(
    List<MediaImageRow> images,
    MediaImageKind kind,
  ) async {
    final List<MediaImageRow> rows =
        images
            .where(
              (MediaImageRow r) =>
                  r.kind == kind.dbValue &&
                  rootRegistry.localPathOrEmpty(r.path).isNotEmpty,
            )
            .toList()
          ..sort((MediaImageRow a, MediaImageRow b) {
            // 用户在「横幅…」里选的那张（v187 段 8 来源锁）先于刮削的。
            if (a.userChosen != b.userChosen) return a.userChosen ? -1 : 1;
            return a.position.compareTo(b.position);
          });
    for (final MediaImageRow row in rows) {
      final String path = rootRegistry.localPathOrEmpty(row.path);
      if (await File(path).exists()) return path;
    }
    return null;
  }

  /// 切换排序方式并记进本合集的排序偏好（下次打开沿用）。
  void _setSort(CollectionMemberSort sort) {
    setState(() => _sort = sort);
    _persistSort(sort);
  }

  Future<void> _persistSort(CollectionMemberSort sort) =>
      widget.database.setPref(
        collectionDetailSortPrefKey(widget.collection.id),
        sort == CollectionMemberSort.manual
            ? kCollectionDetailManualSortValue
            : sort.name,
      );

  /// 阅读时间排序没有一键整理比较器：按页内视图序排，视图外的成员保持原序接在后面。
  List<MediaCollectionItemRow> _rowsInViewOrder(
    List<CollectionMemberEntry> arranged,
  ) {
    final Set<String> shown = <String>{
      for (final CollectionMemberEntry e in arranged) e.key,
    };
    return <MediaCollectionItemRow>[
      for (final CollectionMemberEntry e in arranged) e.row,
      for (final MediaCollectionItemRow r in _rows)
        if (!shown.contains('${r.mediaType}|${r.entryKey}')) r,
    ];
  }

  /// 「存为手动顺序」（原一键整理，排序交互重设计层次 B2）：把当前视图排序写穿
  /// sortIndex（`reorderCollectionItems`），库页合集行同源立即同序。阅读时间排序
  /// 没有对应的一键整理比较器，按页内视图序落盘。
  Future<void> _saveViewOrder(List<CollectionMemberEntry> arranged) async {
    // 用 switch 表达式在声明处取值，不在 switch 语句里给推迟赋值的 final 赋值再让
    // setState 闭包捕获（Dart 3.14.0 AOT 对该形状有 dart-lang/sdk#64917 崩溃，
    // 修复 dart-lang/sdk@7848cfe821d；守卫
    // test/build/aot_deferred_final_switch_capture_guard_test.dart）。
    final List<MediaCollectionItemRow>? sorted = switch (_sort) {
      CollectionMemberSort.manual => null,
      CollectionMemberSort.volume ||
      CollectionMemberSort.added => await sortedCollectionRows(
        db: widget.database,
        rows: _rows,
        byTitle: _sort == CollectionMemberSort.volume,
      ),
      CollectionMemberSort.read => _rowsInViewOrder(arranged),
    };
    if (sorted == null) return;
    final List<MediaCollectionItemRow> next = sorted;
    if (!mounted) return;
    setState(() {
      _rows = next;
      _sort = CollectionMemberSort.manual;
    });
    await _persistSort(CollectionMemberSort.manual);
    await widget.database
        .reorderCollectionItems(widget.collection.id, <CollectionMemberKey>[
          for (final MediaCollectionItemRow r in next)
            (mediaType: r.mediaType, entryKey: r.entryKey),
        ]);
    widget.onChanged();
  }

  /// 「AI 排序」：卷号判不出的卷（汉字卷号 / 上下卷 / 外传）交 AI 定位后整表落盘；
  /// 落了盘即切到手动序展示（偏好已由 [runDetailAiSort] 写成 manual）。
  Future<void> _sortWithAi(AiSettingsSource settings) async {
    final bool persisted = await runDetailAiSort(
      settings: settings,
      clientFactory: widget.aiClientFactory,
    );
    if (!persisted || !mounted) return;
    setState(() => _sort = CollectionMemberSort.manual);
    await _reload();
  }

  Future<void> _delete() async {
    // 仅当调用方注入了删本体回调、且合集当前有成员时，才给用户「连同书一起删」
    // 勾选行；否则退回纯解链删除。确认框统一走 [confirmDetailCollectionDelete]。
    final bool canDeleteMembers =
        widget.onDeleteMembersMedia != null && _rows.isNotEmpty;
    final FushiDestructiveConfirmResult?
    result = await confirmDetailCollectionDelete(
      checkboxLabel: canDeleteMembers ? t.delete_collection_also_books : null,
      statisticsSubtitle: canDeleteMembers
          ? widget.deleteMembersStatisticsSubtitle
          : null,
      checkedDisclosure: canDeleteMembers
          ? buildDeletionDisclosure(target: DeletionDisclosureTarget.shelfBook)
          : null,
    );
    if (result == null || !mounted) return;
    // 先删成员本体，再解散容器（清残留引用 + 合集级墓碑 + 回收合集自有封面，BUG-1319）。
    if (result.checked && widget.onDeleteMembersMedia != null) {
      await widget.onDeleteMembersMedia!(
        List<MediaCollectionItemRow>.of(_rows),
        false,
        result.deleteStatistics,
      );
    }
    await widget.database.deleteMediaCollection(widget.collection.id);
    if (!mounted) return;
    widget.onChanged();
    Navigator.of(context).maybePop();
  }

  Future<void> _removeMember(MediaCollectionItemRow row) async {
    // 按成员行值移出（行值可能是对端未知种类）→ raw 版，保证移得掉。
    await widget.database.removeFromCollectionRaw(
      widget.collection.id,
      row.mediaType,
      row.entryKey,
    );
    if (!mounted) return;
    widget.onChanged();
    await _afterMembershipChange();
  }

  /// 移出 / 移走成员后：移空则合集已自删（removeFromCollection），退回上层；否则重载。
  Future<void> _afterMembershipChange() async {
    final List<MediaCollectionItemRow> remaining = await widget.database
        .getCollectionItems(widget.collection.id);
    if (!mounted) return;
    if (remaining.isEmpty) {
      Navigator.of(context).maybePop();
      return;
    }
    await _reload();
  }

  /// 网格拖拽落序：from/to 是**显示序** [arranged] 的下标（卷号 / 加入时间 /
  /// 阅读时间排序下与 [_rows] 的手动序不同）。先在显示序上应用 removeAt/insert，
  /// 再用共享的 [mergeCollectionOrder] **保序合并**回 [_rows] 全表：可见槽按新
  /// 显示序依次填入、孤儿行（当前不可见）留在原下标；随后切到手动序展示。
  Future<void> _onReorder(
    List<CollectionMemberEntry> arranged,
    int from,
    int to,
  ) async {
    if (from == to) return;
    final List<MediaCollectionItemRow> visible = <MediaCollectionItemRow>[
      for (final CollectionMemberEntry e in arranged) e.row,
    ];
    if (from < 0 || from >= visible.length || to < 0 || to >= visible.length) {
      return;
    }
    final MediaCollectionItemRow moved = visible.removeAt(from);
    visible.insert(to, moved);
    final List<MediaCollectionItemRow> next = mergeCollectionOrder(
      all: _rows,
      subset: visible,
      keyOf: (MediaCollectionItemRow r) =>
          (mediaType: r.mediaType, entryKey: r.entryKey),
    );
    setState(() {
      _rows = next;
      _sort = CollectionMemberSort.manual;
    });
    await _persistSort(CollectionMemberSort.manual);
    await widget.database
        .reorderCollectionItems(widget.collection.id, <CollectionMemberKey>[
          for (final MediaCollectionItemRow r in visible)
            (mediaType: r.mediaType, entryKey: r.entryKey),
        ]);
    widget.onChanged();
  }

  /// 长按 / 右键 / 「⋯」上下文菜单（菜单里的「排序」进入本页排序模式）。
  ///
  /// 容器由 [showMediaItemActions] 按触发方式决定，与库页卡片同一套：右键（同步
  /// 派发期间 [activeContextMenuAnchor] 非空）在指针处弹右键菜单，长按 / ⋯ /
  /// 键盘手柄弹抽屉或对话框。调用方的共享菜单（[MediaCollectionGridDetailPage.onShowMemberMenu]）
  /// 必须在第一个 await 之前弹出，才读得到锚点。
  Future<void> _showMemberMenu(
    MediaCollectionItemRow row,
    Offset globalPosition,
  ) async {
    final Future<void> Function(
      String mediaType,
      String entryKey, {
      required VoidCallback onRemoveFromCollection,
    })?
    shared = widget.onShowMemberMenu;
    if (shared != null) {
      // BUG-2969：调用方的卡片菜单（与库页同一份），移出合集仍走本页流程。
      // 菜单在调用方 context 上弹出，「排序」入口须同步压成本页的（否则指向库页）。
      Future<void> pending = Future<void>.value();
      runWithLibraryReorder(_startReorder, () {
        pending = shared(
          row.mediaType,
          row.entryKey,
          onRemoveFromCollection: () => _removeMember(row),
        );
      });
      await pending;
      if (mounted) await _reload();
      return;
    }
    final void Function(String mediaType, String entryKey)? open =
        widget.onOpenMember;
    final _MemberMenuAction?
    action = await showMediaItemActions<_MemberMenuAction>(
      context: context,
      builder: (BuildContext menuContext) => MediaItemDialogFrame(
        title: _meta['${row.mediaType}|${row.entryKey}']?.title ?? row.entryKey,
        showLaunchAction: open != null,
        launchLabel: t.collection_open,
        onLaunch: () => Navigator.pop(menuContext, _MemberMenuAction.open),
        listActions: <DialogListAction>[
          DialogListAction(
            label: t.collection_remove_member,
            icon: FushiIcons.removeCircle,
            onPressed: () =>
                Navigator.pop(menuContext, _MemberMenuAction.remove),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MemberMenuAction.open:
        open?.call(row.mediaType, row.entryKey);
      case _MemberMenuAction.remove:
        await _removeMember(row);
    }
  }

  /// 编辑合集自身的标签（共享标签选择器，合集路）；返回后重载 hero 标签。
  Future<void> _editCollectionTags() async {
    await showTagPicker(
      context,
      targets: TagTargets(collectionIds: <int>[widget.collection.id]),
    );
    if (!mounted) return;
    widget.onChanged();
    await _reload();
  }

  // ── 多选 ──────────────────────────────────────────────────────────────

  void _toggleSelecting() {
    setState(() {
      _selecting = !_selecting;
      _selected.clear();
      _reordering = false;
    });
  }

  // ── 排序模式 ──────────────────────────────────────────────────────────

  void _startReorder() {
    if (!mounted) return;
    setState(() {
      _reordering = true;
      _selecting = false;
      _selected.clear();
    });
  }

  void _endReorder() => setState(() => _reordering = false);

  @override
  VoidCallback? get libraryReorderEntry => _startReorder;

  void _toggleSelected(CollectionMemberEntry entry) {
    setState(() {
      if (!_selected.remove(entry.key)) _selected.add(entry.key);
      if (!_selecting) _selecting = true;
    });
  }

  List<MediaCollectionItemRow> get _selectedRows => <MediaCollectionItemRow>[
    for (final MediaCollectionItemRow r in _rows)
      if (_selected.contains('${r.mediaType}|${r.entryKey}')) r,
  ];

  void _endSelection() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  Future<void> _batchRemove() async {
    final List<MediaCollectionItemRow> rows = _selectedRows;
    if (rows.isEmpty || !await confirmDetailRemoveMember() || !mounted) return;
    await widget.database
        .removeAllFromCollection(widget.collection.id, <CollectionMemberKey>[
          for (final MediaCollectionItemRow row in rows)
            (mediaType: row.mediaType, entryKey: row.entryKey),
        ]);
    if (!mounted) return;
    widget.onChanged();
    _endSelection();
    FushiToast.show(
      msg: t.collection_member_removed,
      severity: ToastSeverity.success,
    );
    await _afterMembershipChange();
  }

  Future<void> _batchTag() async {
    final List<MediaRef> refs = (await tagRefsForMembers(
      widget.database,
      _selectedRows.toList(growable: false),
    )).nonNulls.toList();
    if (refs.isEmpty || !mounted) return;
    final bool changed = await showTagPicker(
      context,
      targets: TagTargets(media: refs),
    );
    if (!mounted) return;
    if (changed) widget.onChanged();
    await _reload();
  }

  Future<void> _batchSetCompleted(bool completed) async {
    final Future<void> Function(List<MediaCollectionItemRow>, bool)? apply =
        widget.onSetMembersCompleted;
    final List<MediaCollectionItemRow> rows = _selectedRows;
    if (apply == null || rows.isEmpty) return;
    await apply(rows, completed);
    if (!mounted) return;
    widget.onChanged();
    _endSelection();
    FushiToast.show(
      msg: completed ? t.book_marked_completed : t.book_marked_uncompleted,
      severity: ToastSeverity.success,
    );
  }

  Future<void> _batchMove() async {
    final List<MediaCollectionItemRow> rows = _selectedRows;
    if (rows.isEmpty) return;
    final MediaKind? domainKind = MediaKind.tryParse(rows.first.mediaType);
    if (domainKind == null) return;
    final int? target = await pickTargetCollectionForMembers(
      context: context,
      database: widget.database,
      domainKind: domainKind,
      domainEntryKey: rows.first.entryKey,
      currentCollectionId: widget.collection.id,
      isMemberVisible: widget.isMemberVisible,
    );
    if (target == null || target == widget.collection.id || !mounted) return;
    // 先加进目标再移出本合集：移空自删发生在最后一步，目标里成员已就位。
    await widget.database.addAllToCollection(target, <CollectionMemberAddition>[
      for (final MediaCollectionItemRow row in rows)
        CollectionMemberAddition(row.mediaType, row.entryKey),
    ]);
    await widget.database
        .removeAllFromCollection(widget.collection.id, <CollectionMemberKey>[
          for (final MediaCollectionItemRow row in rows)
            (mediaType: row.mediaType, entryKey: row.entryKey),
        ]);
    if (!mounted) return;
    widget.onChanged();
    _endSelection();
    FushiToast.show(
      msg: t.collection_detail_moved(n: rows.length),
      severity: ToastSeverity.success,
    );
    await _afterMembershipChange();
  }

  // ── 构建 ──────────────────────────────────────────────────────────────

  /// AppBar 动作收纳的回差状态（见 [FushiHeaderOverflowFit]）。
  final FushiHeaderOverflowFit _appBarActionsFit = FushiHeaderOverflowFit();

  /// [availableWidth] 是这条 AppBar 实际拿到的约束宽（由 [LayoutBuilder] 下发）。
  PreferredSizeWidget _buildAppBar(
    double availableWidth,
    List<CollectionMemberEntry> arranged,
  ) {
    return FushiAppBar(
      // hero 里已经有大号合集名；滚过 hero 后才在 AppBar 淡入。
      title: AnimatedOpacity(
        opacity: _titleVisible ? 1 : 0,
        duration: fushiMotionDuration(context, FushiMotion.short),
        child: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      // BUG-1184：放不下时按优先级逐颗把动作收进 ⋯，给合集名让出宽度；判据与
      // 页头同一套（[fushiResolveHeaderActions]），宽度取这条 AppBar 的局部约束。
      actions: fushiResolveHeaderActions(
        context,
        actions: <Widget>[
          FushiIconButton(
            icon: FushiIcons.rename,
            tooltip: t.rename_collection,
            onTap: renameDetailCollection,
          ),
          // 「编辑标签」只在 hero（标签 chip 旁）一处：顶栏再摆一颗同功能的标签钮
          // 是重复入口（用户实报两个按钮功能重复）。
          if (_sort != CollectionMemberSort.manual)
            FushiIconButton(
              icon: FushiIcons.save,
              tooltip: t.collection_detail_save_order,
              onTap: () => _saveViewOrder(arranged),
            ),
          if (widget.onDownloadBooks case final download?)
            FushiIconButton(
              icon: FushiIcons.download,
              tooltip: t.collection_detail_download_books,
              onTap: () => download(context),
            ),
          if (widget.onRecognizeText != null)
            FushiIconButton(
              key: const ValueKey<String>('collection_detail_ocr'),
              icon: FushiIcons.ocr,
              tooltip: t.manga_library_ocr_action,
              onTap: _recognizeText,
            ),
          if (widget.onPickBanner != null)
            FushiIconButton(
              key: const ValueKey<String>('collection_detail_banner'),
              icon: FushiIcons.image,
              tooltip: t.media_banner_action,
              onTap: _pickBanner,
            ),
          if (_artScrapeAvailable) ...<Widget>[
            FushiIconButton(
              icon: FushiIcons.imageSearch,
              tooltip: t.collection_art_scrape_action,
              onTap: _scrapeArt,
            ),
            FushiIconButton(
              icon: FushiIcons.imageClear,
              tooltip: t.collection_art_scrape_clear,
              onTap: _clearArt,
            ),
          ],
          FushiIconButton(
            icon: FushiIcons.delete,
            tooltip: t.delete_collection,
            onTap: _delete,
          ),
        ],
        budget: fushiAppBarActionsBudget(context, availableWidth),
        fit: _appBarActionsFit,
      ).items,
    );
  }

  /// 色块语言是否生效：库页布局不是封面网格。
  bool _blockStyleFor(List<CollectionMemberEntry> entries) =>
      shellContentLayoutOf(context) != ShellContentLayout.grid;

  /// 窄屏（compact 档）色块成员墙按元数据分两段（与书架库墙同一规则，2026-11-16
  /// 用户拍板方案 A）：刮削过的成员在上段画色块，其余在下段画普通封面网格。
  /// 没给 [MediaCollectionGridDetailPage.memberHasRichMetadata] 时不分段。
  bool get _splitsByMetadata =>
      widget.memberHasRichMetadata != null &&
      libraryGridSizeClassOf(context) == WindowSizeClass.compact;

  bool _memberIsRich(CollectionMemberEntry e) =>
      widget.memberHasRichMetadata?.call(e.row.mediaType, e.row.entryKey) ??
      false;

  @override
  Widget build(BuildContext context) =>
      FushiZoomArrivalHold(ready: !_loading, child: _buildPage(context));

  Widget _buildPage(BuildContext context) {
    final Map<String, Widget> cards = <String, Widget>{};
    final Map<String, Widget Function()> landings =
        <String, Widget Function()>{};
    final List<CollectionMemberEntry> entries = <CollectionMemberEntry>[];
    // 上锁（未解锁）的成员不画（[MediaVisibility]，唯一的上锁过滤入口）。
    final MediaVisibility lockVisibility = MediaVisibility.of(context);
    for (final MediaCollectionItemRow r in _rows) {
      if (lockVisibility.hidesCollectionMember(r.mediaType, r.entryKey)) {
        continue;
      }
      final Widget? built = widget.memberCardBuilder(
        r.mediaType,
        r.entryKey,
        onRemoveFromCollection: () => _removeMember(r),
      );
      if (built == null) continue;
      final String key = '${r.mediaType}|${r.entryKey}';
      final ({String title, int importedAt})? meta = _meta[key];
      // 详情页成员卡与库页同一套条目材质（2026-10-25 库页定版）。
      final ShelfCoverMaterial? material = _coverMaterialFor(r.mediaType);
      Widget wrap(Widget child) {
        final Widget card = KeyedSubtree(key: _memberCardKey(r), child: child);
        return material == null
            ? card
            : ShelfCoverMaterialScope(material: material, child: card);
      }

      cards[key] = wrap(built);
      landings[key] = () => wrap(FushiZoomLanding(child: built));
      entries.add(
        CollectionMemberEntry(
          row: r,
          title: meta?.title ?? r.entryKey,
          importedAt: meta?.importedAt ?? 0,
          info: widget.memberInfoOf?.call(r.mediaType, r.entryKey),
          tagIds: _memberTagIds[key] ?? const <int>{},
        ),
      );
    }
    // 库页合集卡最前面那本（正在读的，没有就第一本）打开时飞到这里自己的位置。
    final CollectionMemberEntry? front =
        pickContinueMember(entries) ?? entries.firstOrNull;
    if (front != null) cards[front.key] = landings[front.key]!();
    final List<CollectionMemberEntry> arranged = arrangeCollectionMembers(
      entries,
      sort: _sort,
      query: _search.text,
      tagIds: _tagFilter,
      status: _statusFilter,
    );
    final bool filtered =
        _search.text.trim().isNotEmpty ||
        _tagFilter.isNotEmpty ||
        _statusFilter != null;

    final bool redesign = shellRedesignActive(context);
    Widget withPopScope(Widget child) => PopScope(
      canPop: !_selecting && !_reordering,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) return;
        if (_reordering) {
          _endReorder();
        } else if (_selecting) {
          _endSelection();
        }
      },
      child: child,
    );
    List<Widget> overlays() => <Widget>[
      _buildSelectionBar(arranged),
      LibraryReorderBar.overlay(
        context: context,
        visible: _reordering,
        onDone: _endReorder,
      ),
    ];
    final Widget? placeholder = _loading
        ? Center(child: adaptiveIndicator(context: context))
        : entries.isEmpty
        ? _EmptyCollection(onBack: () => Navigator.of(context).maybePop())
        : null;

    if (redesign) {
      // 重设计外壳：与视频 / 漫画系列详情同一套海报面板（封面取色整页底 + 斜放
      // 海报 + 大标题 + 信息胶囊 + 继续 + 动作栏），不挂 AppBar：返回键与合集
      // 管理动作（重命名 / 存为手动顺序 / 删除）是 [MediaPosterDetailChrome] 的
      // 裸图标页头（桌面画进窗口标题行）。正文铺到窗口底，多选 / 排序浮动栏
      // 单独让开底部安全区。墨水屏走下面的原版式。
      // 色块风格（库页布局为拼贴 / 规整色块）：页面保持 app 底色，与库页色块墙
      // 同一观感——封面色只在各成员色块上；封面网格布局整页取色。
      final bool blockStyle = _blockStyleFor(entries);
      // 宽屏、没有横版背景图：合集名直接写在页头那一行，正文不再另起一行大标题。
      final Widget chrome = LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) =>
            MediaPosterDetailChrome(
              title: _name,
              titlePinned:
                  MediaPosterDetailLayout.isWide(context, c.maxWidth) &&
                  _collectionSeries()?.meta.backdrop == null,
              actions: _headerActions(arranged),
              child: placeholder != null
                  ? Builder(
                      builder: (BuildContext context) => ColoredBox(
                        color: Theme.of(context).colorScheme.surface,
                        child: SafeArea(child: placeholder),
                      ),
                    )
                  : withPopScope(
                      Stack(
                        children: <Widget>[
                          Positioned.fill(
                            child: _buildScroll(
                              entries,
                              arranged,
                              cards,
                              filtered,
                            ),
                          ),
                          Positioned.fill(
                            child: SafeArea(
                              top: false,
                              child: Stack(children: overlays()),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
      );
      return Scaffold(
        body: blockStyle
            ? chrome
            : MediaPosterDetailTheme(
                image: _heroCoverImage(entries),
                fallbackKey: _name,
                child: chrome,
              ),
      );
    }

    return Scaffold(
      // BUG-1186：折叠判据取这条 AppBar 的局部约束宽，不是整窗宽。
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              _buildAppBar(constraints.maxWidth, arranged),
        ),
      ),
      body: SafeArea(
        child:
            placeholder ??
            withPopScope(
              Stack(
                children: <Widget>[
                  _buildScroll(entries, arranged, cards, filtered),
                  ...overlays(),
                ],
              ),
            ),
      ),
    );
  }

  /// 重设计外壳页头右侧的合集管理动作（与原 AppBar 同一组、同一 tooltip 与回调）：
  /// 裸图标，不装胶囊底。「编辑标签」只在 hero 一处（见 [_buildAppBar]）。
  List<Widget> _headerActions(List<CollectionMemberEntry> arranged) {
    return <Widget>[
      FushiIconButton(
        key: const ValueKey<String>('collection_detail_rename'),
        tooltip: t.rename_collection,
        icon: FushiIcons.rename,
        onTap: renameDetailCollection,
      ),
      if (_sort != CollectionMemberSort.manual)
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_header_save_order'),
          tooltip: t.collection_detail_save_order,
          icon: FushiIcons.save,
          onTap: () => _saveViewOrder(arranged),
        ),
      if (widget.onDownloadBooks case final download?)
        FushiIconButton(
          icon: FushiIcons.download,
          tooltip: t.collection_detail_download_books,
          onTap: () => download(context),
        ),
      if (widget.onRecognizeText != null)
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_header_ocr'),
          tooltip: t.manga_library_ocr_action,
          icon: FushiIcons.ocr,
          onTap: _recognizeText,
        ),
      if (widget.onPickBanner != null)
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_header_banner'),
          tooltip: t.media_banner_action,
          icon: FushiIcons.image,
          onTap: _pickBanner,
        ),
      if (_artScrapeAvailable) ...<Widget>[
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_art_scrape'),
          tooltip: t.collection_art_scrape_action,
          icon: FushiIcons.imageSearch,
          onTap: _scrapeArt,
        ),
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_art_clear'),
          tooltip: t.collection_art_scrape_clear,
          icon: FushiIcons.imageClear,
          onTap: _clearArt,
        ),
      ],
      FushiIconButton(
        key: const ValueKey<String>('collection_detail_delete'),
        tooltip: t.delete_collection,
        icon: FushiIcons.delete,
        onTap: _delete,
      ),
    ];
  }

  bool _ocrOpen = false;

  /// 「识别文字」：面板开着时不重入（连点 / 键盘连按）。
  Future<void> _recognizeText() async {
    final Future<void> Function()? recognize = widget.onRecognizeText;
    if (recognize == null || _ocrOpen) return;
    _ocrOpen = true;
    try {
      await recognize();
    } finally {
      _ocrOpen = false;
    }
  }

  bool _bannerOpen = false;

  /// 「横幅…」：换了 / 移除了就重读合集图组（hero 背景）并通知宿主刷新书架色块。
  Future<void> _pickBanner() async {
    final Future<bool> Function()? pick = widget.onPickBanner;
    if (pick == null || _bannerOpen) return;
    _bannerOpen = true;
    try {
      if (!await pick() || !mounted) return;
      widget.onChanged();
      await _reload();
    } finally {
      _bannerOpen = false;
    }
  }

  bool get _artScrapeAvailable {
    final CollectionArtScrape? art = widget.artScrape;
    return art != null && art.enabled && CollectionArtScrape.appliesTo(_rows);
  }

  void _afterArtChanged() {
    widget.onChanged();
    if (mounted) setState(() {});
  }

  Future<void> _scrapeArt() => widget.artScrape!.scrape(
    context,
    collectionId: widget.collection.id,
    onChanged: _afterArtChanged,
  );

  Future<void> _clearArt() => widget.artScrape!.clear(
    context,
    collectionId: widget.collection.id,
    onChanged: _afterArtChanged,
  );

  /// 海报 / 面板取色用的封面：「继续」会打开的那本（与旧 hero 叠层的前排同一
  /// 判据），没有就按合集序第一本有封面的；都没有为 null（面板按合集名折色相）。
  Widget? _heroCover(List<CollectionMemberEntry> entries) {
    final CollectionMemberEntry? current = pickContinueMember(entries);
    if (_coverOf(current) case final Widget cover) return cover;
    for (final CollectionMemberEntry e in entries) {
      if (_coverOf(e) case final Widget cover) return cover;
    }
    return null;
  }

  /// 成员纯封面：[MediaCollectionGridDetailPage.memberInfoOf] 的封面优先，其次
  /// [MediaCollectionGridDetailPage.memberCoverOf]。
  Widget? _coverOf(CollectionMemberEntry? e) {
    if (e == null) return null;
    return e.info?.cover ??
        widget.memberCoverOf?.call(e.row.mediaType, e.row.entryKey);
  }

  /// [_coverOf] 再按该成员判定 NSFW 包一层模糊（头部封面用；取色 / 宽高比仍用
  /// [_coverOf] 的原图源，只用于配色、不显示原图）。
  Widget? _displayCoverOf(CollectionMemberEntry? e) {
    final Widget? cover = _coverOf(e);
    if (e == null || cover == null) return cover;
    final String mediaType = e.row.mediaType;
    final String entryKey = e.row.entryKey;
    final MediaNsfwTarget? target = widget.memberNsfwOf != null
        ? widget.memberNsfwOf!(mediaType, entryKey)
        : MediaNsfwTarget.collectionMember(mediaType, entryKey);
    return MediaNsfwCover(target: target, child: cover);
  }

  /// [_heroCover] 那一本，按它判定 NSFW 后的显示版本。
  Widget? _heroDisplayCover(List<CollectionMemberEntry> entries) {
    final CollectionMemberEntry? current = pickContinueMember(entries);
    if (_coverOf(current) != null) return _displayCoverOf(current);
    for (final CollectionMemberEntry e in entries) {
      if (_coverOf(e) != null) return _displayCoverOf(e);
    }
    return null;
  }

  ImageProvider? _heroCoverImage(List<CollectionMemberEntry> entries) {
    final Widget? cover = _heroCover(entries);
    return cover == null ? null : fushiCoverImageOf(cover);
  }

  Widget _buildScroll(
    List<CollectionMemberEntry> entries,
    List<CollectionMemberEntry> arranged,
    Map<String, Widget> cards,
    bool filtered,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool redesign = shellRedesignActive(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= 840;
        // 重设计外壳一律单栏平铺（用户 2026-12-23「左边那个直接移除、全部平铺」）：
        // 头部一条（[_buildHeader]）、工具条、成员铺满整行，宽窄同一套。
        final bool wideTiles =
            redesign &&
            MediaPosterDetailLayout.isWide(context, constraints.maxWidth);
        // 库页布局为拼贴 / 规整色块时成员换色块语言，
        // 排库页同款单本色块（[_buildBlockGrid]）；封面网格布局保持
        // 封面网格（2026-11-13 用户：「和封面网格要做区分」）。
        final bool blockStyle = redesign && _blockStyleFor(entries);
        // 色块成员墙只在网格视图、非排序模式（排序模式仍是拖排封面网格）。
        final bool blockGrid =
            blockStyle &&
            _viewMode == CollectionMemberViewMode.grid &&
            !_reordering;
        // 海报面板：左右页边与 hero / 漫画作品页的区块同一条竖线。
        final double hPad = redesign
            ? (wideTiles ? tokens.spacing.section : tokens.spacing.page)
            : (wide ? tokens.spacing.card * 1.5 : 12);
        final ({int finished, int counted, double? progress}) summary =
            summarizeCollectionMembers(entries);
        // 封面前排 = 正在读的那本（看到第五本就显示第五本），其余按合集序垫在
        // 后面当叠层。
        final CollectionMemberEntry? current = pickContinueMember(entries);
        final List<Widget> covers = <Widget>[
          if (_displayCoverOf(current) case final Widget cover) cover,
          for (final CollectionMemberEntry e in entries)
            if (!identical(e, current))
              if (_displayCoverOf(e) case final Widget cover) cover,
        ];
        // 任何排序下都可拖：拖一次即把当前显示顺序连同这次移动存为手动序
        // （[_onReorder]）。此前只在「手动」下才进拖排网格，而默认排序是卷号，
        // 没手动排过的合集一律拖不动、长按还弹菜单（用户实报「不能拖动排序」）。
        // 排序模式下筛选 / 列表也进拖排网格（筛选态由 [mergeCollectionOrder] 保序合并）。
        final bool canReorder =
            _reordering ||
            (!filtered &&
                !_selecting &&
                _viewMode == CollectionMemberViewMode.grid);
        // 成员一律排封面网格（书 / 漫画竖封面为主、书名两行 + 进度条，与书架
        // 同一套卡），不再排横向小色块：色块里封面只占一角、背后还压着被裁
        // 一半的水印字，成员看不清（2026-11-12 用户「很丑重新设计」）。

        // 旧 hero 卡（墨水屏）：叠层封面与成员卡同一套条目材质，按成员主类型
        // （数量最多的那类）选。
        final ShelfCoverMaterial? heroMaterial = _dominantCoverMaterial(_rows);
        final Widget heroCard = CollectionDetailHeroCard(
          name: _name,
          memberCount: entries.length,
          finished: widget.memberInfoOf == null ? null : summary.finished,
          progress: summary.progress,
          covers: covers.take(3).toList(),
          tags: _collectionTags,
          wide: wide,
          onEditTags: _editCollectionTags,
          // 整块点按 = 接着看 / 读 current（不放按钮，hero 上有播放标记示意）。
          continueLabel: current?.displayTitle,
          onContinue: current == null || widget.onOpenMember == null
              ? null
              : () => widget.onOpenMember!(
                  current.row.mediaType,
                  current.row.entryKey,
                ),
        );
        final Widget hero = heroMaterial == null
            ? heroCard
            : ShelfCoverMaterialScope(material: heroMaterial, child: heroCard);

        // 书卡自带内边距：网格外扩这一圈，封面边缘才与头部 / 搜索框对齐。
        final double coverPad = redesign && !_isGameDomain()
            ? math.max(0, hPad - tokens.spacing.rowVertical)
            : hPad;
        final double available = constraints.maxWidth - coverPad * 2;
        const double spacing = 12;
        // 重设计外壳：宽屏目标列宽 200，窄屏排三列；墨水屏照旧跟书架网格同一档。
        final double targetWidth = !redesign
            ? readerShelfGridExtentForLayout(
                mediaWidth: MediaQuery.sizeOf(context).width,
                contentWidth: available,
              )
            : wideTiles
            ? 200
            : math.max(100.0, (available - spacing * 2) / 3);
        final ({int columns, double cardWidth}) layout = unifiedShelfCardLayout(
          availableWidth: available > 0 ? available : targetWidth,
          targetWidth: targetWidth,
          spacing: spacing,
          // 成员少到一行排不满时放大封面把整行铺满（列宽封顶 [_kMaxCoverWidth]）；
          // 按全部成员数算，筛选时格子大小不跳。
          fixedColumns: redesign && available > 0
              ? _coverColumns(
                  available: available,
                  target: targetWidth,
                  spacing: spacing,
                  count: entries.length,
                )
              : null,
        );
        // 游戏合集：卡盒竖长 1:1.6 + 封面下文字块，按真实行高算格子比例（书卡
        // 比例装不下，卡片会溢出格子）。书 / 漫画：与书架网格同一公式
        // （[shelfBookCellAspectRatio]，封面区恒为书封比例；成员卡自带标准内边距，
        // 本页不包 [ShelfGridCellInset]）——固定卡槽比例在格宽偏离设计值时封面
        // 两侧会露出材质衬底。
        final bool gameDomain = _isGameDomain();
        final double memberAspect = gameDomain
            ? layout.cardWidth /
                  (layout.cardWidth / kShelfGameCaseAspectRatio +
                      ShelfCardMeta.heightFor(context))
            : shelfBookCellAspectRatio(
                cellWidth: layout.cardWidth,
                inset: tokens.spacing.rowVertical,
                footerHeight: ShelfCardMeta.heightFor(context),
              );

        final ({Widget search, Widget actions}) toolbar = _toolbarParts(
          arranged,
          entries,
          compact: constraints.maxWidth - hPad * 2 < _kToolbarRowWidth,
        );
        // 宽屏平铺头部把工具条并进自己那一行，这里不再另占一行。
        final bool toolbarInHeader =
            wideTiles && _collectionSeries()?.meta.backdrop == null;
        final List<Widget> slivers = <Widget>[
          if (!redesign)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, tokens.spacing.gap, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: FushiStaggeredEntrance(index: 0, child: hero),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              hPad,
              tokens.spacing.card,
              hPad,
              tokens.spacing.gap,
            ),
            sliver: SliverToBoxAdapter(
              child: FushiStaggeredEntrance(
                index: 1,
                child: toolbarInHeader
                    ? const SizedBox.shrink()
                    : _buildToolbar(toolbar),
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverToBoxAdapter(child: _buildFilterPanel(entries)),
          ),
        ];

        if (arranged.isEmpty) {
          slivers.add(
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(tokens.spacing.card * 2),
                child: FushiPlaceholderMessage(
                  icon: FushiIcons.filterOff,
                  message: t.collection_detail_filter_empty,
                  action: FushiTextButton(
                    key: const ValueKey<String>(
                      'collection_detail_clear_filters',
                    ),
                    onPressed: _clearFilters,
                    child: Text(t.library_filters_clear),
                  ),
                ),
              ),
            ),
          );
        } else if (blockGrid && _splitsByMetadata) {
          final List<CollectionMemberEntry> rich = <CollectionMemberEntry>[
            for (final CollectionMemberEntry e in arranged)
              if (_memberIsRich(e)) e,
          ];
          final List<CollectionMemberEntry> rest = <CollectionMemberEntry>[
            for (final CollectionMemberEntry e in arranged)
              if (!_memberIsRich(e)) e,
          ];
          // 分段时两段各是全序的子集，直拖重排关掉（排序模式仍可拖排全序）。
          if (rich.isNotEmpty) {
            slivers.add(
              _buildBlockGrid(
                hPad: hPad,
                bleed: hPad,
                arranged: rich,
                cards: cards,
                dragReorderable: false,
              ),
            );
          }
          if (rich.isNotEmpty && rest.isNotEmpty) {
            slivers.add(
              SliverToBoxAdapter(
                child: SizedBox(height: tokens.spacing.section),
              ),
            );
          }
          if (rest.isNotEmpty) {
            slivers.add(
              _buildPlainGrid(
                hPad: coverPad,
                arranged: rest,
                cards: cards,
                columns: layout.columns,
                aspect: memberAspect,
                spacing: spacing,
              ),
            );
          }
        } else if (blockGrid) {
          slivers.add(
            _buildBlockGrid(
              hPad: hPad,
              bleed: hPad,
              arranged: arranged,
              cards: cards,
              dragReorderable: !filtered && !_selecting,
            ),
          );
        } else if (_viewMode == CollectionMemberViewMode.list && !canReorder) {
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: _buildMemberList(
                arranged,
                // 整行铺满后一行太长（名称在头、进度在尾），够宽就并排几列。
                columns: wideTiles
                    ? (available / _kListColumnWidth).floor().clamp(1, 3)
                    : 1,
                spacing: spacing,
              ),
            ),
          );
        } else if (canReorder) {
          // 消缩放 2D 拖排网格（轻点 → 打开、鼠标按下拖 → 重排、长按 / 右键 →
          // 上下文菜单；排序模式下触屏按住即拖）。卡片包在 IgnorePointer 里，避免
          // 其内部 InkWell 的 long-press 与网格触摸手势争用竞技场。
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: coverPad),
              sliver: SliverToBoxAdapter(
                child: FushiReorderableGrid(
                  itemCount: arranged.length,
                  crossAxisCount: layout.columns,
                  childAspectRatio: memberAspect,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                  feedbackBorderRadius: FushiBorderRadius.card,
                  reordering: _reordering,
                  keyForIndex: (int i) => ValueKey<String>(arranged[i].key),
                  onReorder: (int from, int to) =>
                      _onReorder(arranged, from, to),
                  onActivateItem: widget.onOpenMember == null
                      ? null
                      : (int i) => _openMember(arranged[i].row),
                  onContextMenu: (int i, Offset globalPosition) =>
                      _showMemberMenu(arranged[i].row, globalPosition),
                  itemBuilder: (BuildContext context, int i) =>
                      FushiStaggeredEntrance(
                        index: i,
                        child: _HoverableMemberCard(
                          child: cards[arranged[i].key]!,
                        ),
                      ),
                ),
              ),
            ),
          );
        } else {
          slivers.add(
            _buildPlainGrid(
              hPad: coverPad,
              arranged: arranged,
              cards: cards,
              columns: layout.columns,
              aspect: memberAspect,
              spacing: spacing,
            ),
          );
        }
        if (widget.trackingSection case final Widget section) {
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                tokens.spacing.section,
                hPad,
                0,
              ),
              sliver: SliverToBoxAdapter(child: section),
            ),
          );
        }
        // 底部留白：多选浮动栏出现时不压住末行。
        final double bottomGap = _selecting || _reordering
            ? 120
            : tokens.spacing.card * 2;
        if (redesign) {
          // 2026-10 动效：头部 / 工具条 / 成员错峰进场（头部内部各块自带错峰）。
          return FushiEntranceScope(
            child: MediaPosterDetailLayout(
              controller: _scroll,
              bottomPadding: bottomGap,
              header: _buildHeader(
                entries: entries,
                summary: summary,
                toolbar: toolbarInHeader ? toolbar : null,
              ),
              slivers: slivers,
            ),
          );
        }
        slivers.add(SliverToBoxAdapter(child: SizedBox(height: bottomGap)));
        // 2026-10 动效：hero / 工具条 / 成员错峰进场。
        return FushiEntranceScope(
          child: CustomScrollView(controller: _scroll, slivers: slivers),
        );
      },
    );
  }

  /// 合集头部（重设计外壳）。有真正的横版背景图时是整宽海报 hero
  /// （[_buildPosterHero]）；没有就是一条平铺的资料：合集名、统计、进度、标签直接
  /// 排在页面底上——封面就在下面，不在头部重复，也不拿封面糊一块色底。
  /// [toolbar] 非 null = 宽屏：搜索与视图动作排在资料同一行右侧。
  Widget _buildHeader({
    required List<CollectionMemberEntry> entries,
    required ({int finished, int counted, double? progress}) summary,
    required ({Widget search, Widget actions})? toolbar,
  }) {
    final ({FushiSeriesMeta meta, String? summary})? series =
        _collectionSeries();
    return KeyedSubtree(
      key: const ValueKey<String>('collection_detail_poster_hero'),
      child: series?.meta.backdrop == null
          ? _CollectionFlatHeader(
              name: _name,
              stats: _statsLine(entries, summary.finished),
              progress: summary.progress,
              pills: _seriesPills(series?.meta),
              summary: series?.summary,
              tags: _collectionTags,
              onEditTags: _editCollectionTags,
              toolbar: toolbar,
            )
          : _buildPosterHero(
              entries: entries,
              summary: summary,
              series: series!,
            ),
    );
  }

  String _statsLine(List<CollectionMemberEntry> entries, int finished) =>
      <String>[
        t.collection_detail_member_count(n: entries.length),
        if (widget.memberInfoOf != null)
          t.collection_detail_finished_count(
            done: finished,
            total: entries.length,
          ),
      ].join(' · ');

  List<MediaDetailChip> _seriesPills(FushiSeriesMeta? meta) =>
      <MediaDetailChip>[
        if (meta?.rating case final double rating)
          MediaDetailChip(
            '★ ${rating.toStringAsFixed(1)}',
            tone: MediaDetailChipTone.primary,
            key: const ValueKey<String>('collection_detail_series_rating'),
          ),
        if (meta?.year case final int year)
          MediaDetailChip('$year', icon: FushiIcons.calendar),
        for (final String genre in meta?.genres ?? const <String>[])
          MediaDetailChip(genre),
      ];

  /// 列表视图：[columns] 列并排，行高由内容定。
  Widget _buildMemberList(
    List<CollectionMemberEntry> arranged, {
    required int columns,
    required double spacing,
  }) {
    Widget row(int i) => FushiStaggeredEntrance(
      index: i,
      child: _MemberListRow(
        key: ValueKey<String>('member-row-${arranged[i].key}'),
        entry: arranged[i],
        selecting: _selecting,
        selected: _selected.contains(arranged[i].key),
        showStatus: widget.memberInfoOf != null,
        onTap: () => _activate(arranged[i]),
        onLongPress: () => _toggleSelected(arranged[i]),
        longPressOpensMenu: !_selecting,
        onMenu: (Offset p) => _showMemberMenu(arranged[i].row, p),
      ),
    );
    if (columns <= 1) {
      return SliverList.builder(
        itemCount: arranged.length,
        itemBuilder: (BuildContext context, int i) => row(i),
      );
    }
    return SliverList.builder(
      itemCount: (arranged.length / columns).ceil(),
      itemBuilder: (BuildContext context, int r) => Row(
        spacing: spacing,
        children: <Widget>[
          for (int c = 0; c < columns; c++)
            Expanded(
              child: r * columns + c < arranged.length
                  ? row(r * columns + c)
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  /// 有横版背景图的合集头部：与漫画作品页 / 书详情 / 视频系列同一个海报 hero
  /// （[MediaPosterDetailHero]），整宽铺在成员上面。封面是「正在读」那本（没有就
  /// 合集序第一本有封面的）；游戏套卡盒材质。不放继续入口（2026-11-12 用户
  /// 「合集右上角那些去掉」）。
  Widget _buildPosterHero({
    required List<CollectionMemberEntry> entries,
    required ({int finished, int counted, double? progress}) summary,
    required ({FushiSeriesMeta meta, String? summary}) series,
  }) {
    final Widget? cover = _heroCover(entries);
    final FushiSeriesMeta meta = series.meta;
    final bool gameCase = _isGameDomain();
    // 游戏卡盒不按封面图比例量（卡盒比例固定），其余按封面真实比例显示全。
    final ImageProvider? coverImage = cover == null
        ? null
        : fushiCoverImageOf(cover);
    // 显示用按该成员判定 NSFW 包一层模糊；取色 / 宽高比仍用原图源。
    final Widget posterContent =
        _heroDisplayCover(entries) ??
        const MediaDetailCoverPlaceholder(icon: FushiIcons.collection);
    return MediaPosterDetailHero(
      key: const ValueKey<String>('collection_detail_series_hero'),
      kicker: t.collection_detail_kicker,
      title: _name,
      originalTitle: _statsLine(entries, summary.finished),
      originalTitleKey: const ValueKey<String>('collection_detail_hero_meta'),
      poster: SizedBox.expand(
        key: const ValueKey<String>('collection_detail_header_cover'),
        child: gameCase
            ? ShelfCoverMaterialScope(
                material: ShelfCoverMaterial.gameCase,
                child: ShelfCoverFrame(child: posterContent),
              )
            : posterContent,
      ),
      posterImage: gameCase ? null : coverImage,
      backdrop: meta.backdrop,
      backdropFallback: coverImage,
      logo: meta.logo,
      logoSemanticsName: _name,
      pills: _seriesPills(meta),
      summary: series.summary,
      summaryKey: const ValueKey<String>('collection_detail_scrape_summary'),
      selectableSummary: false,
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (summary.progress case final double progress) ...<Widget>[
            CollectionDetailHeroProgress(value: progress, compact: true),
            const SizedBox(height: 16),
          ],
          CollectionTagRow(
            key: const ValueKey<String>('collection_detail_tag_row'),
            tags: _collectionTags,
            onEditTags: _editCollectionTags,
          ),
        ],
      ),
    );
  }

  /// 合集的系列资料：合集自己有刮削资料 / 背景图就用自己的，否则借最前那卷（继续
  /// 会打开的那本）的刮削资料与横版海报；都没有为 null（头部保持原样）。只读
  /// [_reload] 预取的字段，零 IO。
  ///
  /// 背景带优先级：合集自己的背景图 > 借来那卷的背景图 > 没有（hero 用封面模糊
  /// 垫底）；合集有资料行但没有背景图时文字资料用自己的、背景图照样借
  /// （[fushiCollectionSeriesInfo]，与书架 / 首页同一口径）。「获取各卷封面与横幅」
  /// 的系列横幅就贴在每卷的背景图上（BUG-6012），经借来那卷显示，与书详情页 /
  /// 首页 / 书架同一份，本页不另读第二处。
  ({FushiSeriesMeta meta, String? summary})? _collectionSeries() {
    final String? backdropPath = _backdropPath;
    final String? logoPath = _logoPath;
    final FushiSeriesMeta? own = collectionSeriesMeta(
      scrape: _scrapeMeta,
      backdrop: backdropPath == null
          ? null
          : resizedFileImage(File(backdropPath)),
      logo: logoPath == null ? null : resizedFileImage(File(logoPath)),
      countLabel: null,
    );
    final FushiSeriesInfo? series = fushiCollectionSeriesInfo(
      own: own == null ? null : (meta: own, summary: _scrapeMeta?.summary),
      borrowed: () => widget.collectionSeriesFallback?.call(),
    );
    if (series == null) return null;
    final String? summary = series.summary?.trim();
    return (
      meta: series.meta,
      summary: summary == null || summary.isEmpty ? null : summary,
    );
  }

  /// 色块成员墙（库页布局为拼贴 / 规整色块）：与书架库墙单本书同一套色块与
  /// 尺寸规则（[SliverFushiCoverBlocks] 等尺寸规整块、目标宽
  /// [kFushiCoverBlockTargetWidthSingle]、两端对齐）。每格是同一个
  /// [_MemberGridTile]（轻点打开 / 长按菜单 / 右键 / 多选勾选），卡片包
  /// [FushiCoverBlockScope] 由调用方的成员卡自己换成色块视觉；桌面直拖重排经
  /// [LibraryDragReorderScope]，与库页色块布局同一套。
  Widget _buildBlockGrid({
    required double hPad,
    required double bleed,
    required List<CollectionMemberEntry> arranged,
    required Map<String, Widget> cards,
    required bool dragReorderable,
  }) {
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: hPad),
      sliver: LibraryDragReorderScope(
        enabled: dragReorderable,
        onReorder: (int from, int to) => _onReorder(arranged, from, to),
        child: SliverFushiCoverBlocks(
          itemCount: arranged.length,
          targetWidth: kFushiCoverBlockTargetWidthSingle,
          // 悬停放大越进页边距：色块左右与工具条 / 搜索框同一条竖线，不再缩进。
          hoverBleed: bleed,
          itemBuilder: (BuildContext context, int i, FushiCoverBlockSize size) {
            final CollectionMemberEntry e = arranged[i];
            return LibraryReorderCell(
              index: i,
              child: _MemberGridTile(
                key: ValueKey<String>('member-tile-${e.key}'),
                block: size,
                selecting: _selecting,
                selected: _selected.contains(e.key),
                onTap: () => _activate(e),
                onLongPress: () => _toggleSelected(e),
                longPressOpensMenu: !_selecting,
                onMenu: (Offset p) => _showMemberMenu(e.row, p),
                child: FushiCoverBlockScope(
                  size: size,
                  child: ShelfGridCellInset(inset: 0, child: cards[e.key]!),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 普通封面网格成员墙（封面网格布局，或窄屏分段的下段）。
  Widget _buildPlainGrid({
    required double hPad,
    required List<CollectionMemberEntry> arranged,
    required Map<String, Widget> cards,
    required int columns,
    required double aspect,
    required double spacing,
  }) {
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: hPad),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          childAspectRatio: aspect,
          crossAxisSpacing: spacing,
          mainAxisSpacing: spacing,
        ),
        itemCount: arranged.length,
        itemBuilder: (BuildContext context, int i) {
          final CollectionMemberEntry e = arranged[i];
          return FushiStaggeredEntrance(
            index: i,
            child: _MemberGridTile(
              key: ValueKey<String>('member-tile-${e.key}'),
              selecting: _selecting,
              selected: _selected.contains(e.key),
              onTap: () => _activate(e),
              onLongPress: () => _toggleSelected(e),
              longPressOpensMenu: !_selecting,
              onMenu: (Offset p) => _showMemberMenu(e.row, p),
              child: cards[e.key]!,
            ),
          );
        },
      ),
    );
  }

  /// 成员全是游戏（卡盒竖长 1:1.6）。
  bool _isGameDomain() =>
      _rows.isNotEmpty &&
      _rows.every(
        (MediaCollectionItemRow r) => r.mediaType == MediaKind.game.dbValue,
      );

  void _activate(CollectionMemberEntry entry) {
    if (_selecting) {
      _toggleSelected(entry);
      return;
    }
    _openMember(entry.row);
  }

  static Key _memberCardKey(MediaCollectionItemRow row) =>
      ValueKey<String>('member-card-${row.mediaType}|${row.entryKey}');

  /// 打开成员：点击由格子接走，成员卡自己收不到，在这里替它登记放大的起点。
  void _openMember(MediaCollectionItemRow row) {
    FushiZoomSource.activateWithin(context, _memberCardKey(row));
    widget.onOpenMember?.call(row.mediaType, row.entryKey);
  }

  void _clearFilters() {
    setState(() {
      _search.clear();
      _tagFilter = <int>{};
      _statusFilter = null;
    });
  }

  /// 成员区工具条：搜索 · 筛选 · 排序 · 网格 / 列表 · 多选。
  /// [compact]（手机宽）：网格 / 列表收成一枚切换键，搜索与动作才排得进一行。
  ({Widget search, Widget actions}) _toolbarParts(
    List<CollectionMemberEntry> arranged,
    List<CollectionMemberEntry> entries, {
    required bool compact,
  }) {
    final int activeFilters =
        _tagFilter.length + (_statusFilter == null ? 0 : 1);
    final bool hasFilterDims =
        widget.memberInfoOf != null ||
        entries.any((CollectionMemberEntry e) => e.tagIds.isNotEmpty);
    final Widget search = FushiSearchField(
      fieldKey: const ValueKey<String>('collection_detail_search'),
      controller: _search,
      focusNode: _searchFocus,
      hintText: t.collection_detail_search_hint,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) {},
      onClear: () => setState(_search.clear),
    );
    final Widget actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (hasFilterDims)
          FushiBadgeControl(
            isLabelVisible: activeFilters > 0,
            label: Text('$activeFilters'),
            child: FushiIconButton(
              key: const ValueKey<String>('collection_detail_filter'),
              icon: FushiIcons.filterList,
              tooltip: t.shelf_toolbar_filters,
              selected: _filtersOpen,
              onTap: () => setState(() => _filtersOpen = !_filtersOpen),
            ),
          ),
        _buildSortMenu(arranged),
        _ViewModeToggle(
          compact: compact,
          mode: _viewMode,
          onChanged: (CollectionMemberViewMode m) =>
              setState(() => _viewMode = m),
        ),
        FushiIconButton(
          key: const ValueKey<String>('collection_detail_select'),
          icon: _selecting ? FushiIcons.close : FushiIcons.checklist,
          tooltip: _selecting
              ? MaterialLocalizations.of(context).closeButtonTooltip
              : t.batch_select,
          selected: _selecting,
          onTap: _toggleSelecting,
        ),
      ],
    );
    return (search: search, actions: actions);
  }

  Widget _buildToolbar(({Widget search, Widget actions}) parts) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final (:Widget search, :Widget actions) = parts;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        if (c.maxWidth >= _kToolbarRowWidth) {
          return Row(
            children: <Widget>[
              SizedBox(
                width: (c.maxWidth * 0.4).clamp(240.0, 420.0),
                child: search,
              ),
              const Spacer(),
              actions,
            ],
          );
        }
        if (c.maxWidth >= _kToolbarCompactRowWidth) {
          return Row(
            spacing: tokens.spacing.gap / 2,
            children: <Widget>[
              Expanded(child: search),
              actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            search,
            SizedBox(height: tokens.spacing.gap),
            Align(alignment: Alignment.centerRight, child: actions),
          ],
        );
      },
    );
  }

  Widget _buildSortMenu(List<CollectionMemberEntry> arranged) {
    String label(CollectionMemberSort s) => switch (s) {
      CollectionMemberSort.manual => t.collection_detail_sort_manual,
      CollectionMemberSort.volume => t.collection_detail_sort_volume,
      CollectionMemberSort.added => t.collection_detail_sort_added,
      CollectionMemberSort.read => t.collection_detail_sort_read,
    };
    IconData icon(CollectionMemberSort s) => switch (s) {
      CollectionMemberSort.manual => FushiIcons.dragIndicator,
      CollectionMemberSort.volume => FushiIcons.sortByAlpha,
      CollectionMemberSort.added => FushiIcons.history,
      CollectionMemberSort.read => FushiIcons.schedule,
    };
    return FushiMenuAnchor(
      menuChildren: <Widget>[
        for (final CollectionMemberSort s in CollectionMemberSort.values)
          // 阅读时间排序要靠调用方给的最后阅读时刻。
          if (s != CollectionMemberSort.read || widget.memberInfoOf != null)
            MenuItemButton(
              key: ValueKey<String>('collection_detail_sort_${s.name}'),
              leadingIcon: FushiIcon(icon(s), size: 20),
              trailingIcon: s == _sort
                  ? const FushiIcon(FushiIcons.check, size: 20)
                  : null,
              autofocus: s == _sort,
              onPressed: () => _setSort(s),
              child: Text(label(s)),
            ),
        const FushiDivider(),
        MenuItemButton(
          key: const ValueKey<String>('collection_detail_save_order'),
          leadingIcon: const FushiIcon(FushiIcons.save, size: 20),
          onPressed: _sort == CollectionMemberSort.manual
              ? null
              : () => _saveViewOrder(arranged),
          child: Text(t.collection_detail_save_order),
        ),
        if (widget.collectionAiSettings case final AiSettingsSource settings)
          MenuItemButton(
            key: const ValueKey<String>('collection_detail_sort_ai'),
            leadingIcon: const FushiIcon(FushiIcons.ai, size: 20),
            onPressed: () => _sortWithAi(settings),
            child: Text(t.collection_sort_ai),
          ),
      ],
      builder: (BuildContext context, MenuController controller, Widget? _) =>
          FushiIconButton(
            key: const ValueKey<String>('collection_detail_sort'),
            icon: FushiIcons.sort,
            tooltip: t.sort_by,
            selected: _sort != CollectionMemberSort.volume,
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
    );
  }

  /// 筛选面板（展开时）：阅读状态（有成员信息时）+ 成员身上出现过的标签。
  Widget _buildFilterPanel(List<CollectionMemberEntry> entries) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Set<int> present = <int>{
      for (final CollectionMemberEntry e in entries) ...e.tagIds,
    };
    final List<BookTagRow> tags = <BookTagRow>[
      for (final BookTagRow tag in _allTags)
        if (present.contains(tag.id)) tag,
    ];
    String statusLabel(ShelfReadStatus s) => switch (s) {
      ShelfReadStatus.unread => t.shelf_filter_read_status_unread,
      ShelfReadStatus.reading => t.shelf_filter_read_status_reading,
      ShelfReadStatus.finished => t.shelf_filter_read_status_finished,
    };
    final Widget panel = !_filtersOpen
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
            child: Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (widget.memberInfoOf != null)
                  for (final ShelfReadStatus s in ShelfReadStatus.values)
                    FushiTagToggleChip(
                      key: ValueKey<String>(
                        'collection_detail_status_${s.name}',
                      ),
                      label: statusLabel(s),
                      color: scheme.primary,
                      state: _statusFilter == s
                          ? TagCheckState.all
                          : TagCheckState.none,
                      onTap: () => setState(
                        () => _statusFilter = _statusFilter == s ? null : s,
                      ),
                    ),
                for (final BookTagRow tag in tags)
                  FushiTagToggleChip(
                    key: ValueKey<String>('collection_detail_tag_${tag.id}'),
                    label: tag.name,
                    color: Color(tag.colorValue),
                    state: _tagFilter.contains(tag.id)
                        ? TagCheckState.all
                        : TagCheckState.none,
                    onTap: () => setState(() {
                      final Set<int> next = Set<int>.of(_tagFilter);
                      if (!next.remove(tag.id)) next.add(tag.id);
                      _tagFilter = next;
                    }),
                  ),
                if (_tagFilter.isNotEmpty || _statusFilter != null)
                  FushiTextButton(
                    onPressed: () => setState(() {
                      _tagFilter = <int>{};
                      _statusFilter = null;
                    }),
                    child: Text(t.library_filters_clear),
                  ),
              ],
            ),
          );
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiMotion.enter,
      alignment: Alignment.topCenter,
      child: panel,
    );
  }

  /// 多选底部浮动操作栏（M3E floating toolbar；spring 从底部进出）。Apple 走
  /// iOS 编辑态的玻璃底栏 [BatchActionBar]（「已选 n 项」+ 全选 / 反选 + 动作
  /// 字形），退出编辑仍由工具栏的选择开关 / 返回键负责。
  Widget _buildSelectionBar(List<CollectionMemberEntry> arranged) {
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildAppleSelectionBar(arranged),
      material: (BuildContext context) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(context);
        final bool hasSelection = _selected.isNotEmpty;
        final ({
          Color container,
          Color foreground,
          Color selectedContainer,
          Color selectedForeground,
        })
        palette = fushiFloatingToolbarPalette(context);
        final Widget countPill = FushiFloatingPill(
          color: palette.container,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIconButtonControl(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const FushiIcon(FushiIcons.close),
                onPressed: _endSelection,
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Text(
                  t.batch_selected_count(n: _selected.length),
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(color: palette.foreground),
                ),
              ),
            ],
          ),
        );
        final Widget toolbar = FushiFloatingToolbar(
          variant: FushiFloatingToolbarVariant.vibrant,
          groups: <List<FushiToolbarItem>>[
            <FushiToolbarItem>[
              FushiToolbarItem(
                key: const ValueKey<String>('collection_detail_batch_tag'),
                icon: FushiIcons.tag,
                label: t.tag_label,
                onPressed: hasSelection ? _batchTag : null,
              ),
              if (widget.onSetMembersCompleted != null) ...<FushiToolbarItem>[
                FushiToolbarItem(
                  key: const ValueKey<String>('collection_detail_batch_read'),
                  icon: FushiIcons.success,
                  label: t.book_mark_completed_action,
                  onPressed: hasSelection
                      ? () => _batchSetCompleted(true)
                      : null,
                ),
                FushiToolbarItem(
                  key: const ValueKey<String>('collection_detail_batch_unread'),
                  icon: FushiIcons.radioUnchecked,
                  label: t.book_mark_uncompleted_action,
                  onPressed: hasSelection
                      ? () => _batchSetCompleted(false)
                      : null,
                ),
              ],
              FushiToolbarItem(
                key: const ValueKey<String>('collection_detail_batch_move'),
                icon: FushiIcons.moveFile,
                label: t.collection_detail_move_to,
                onPressed: hasSelection ? _batchMove : null,
              ),
              FushiToolbarItem(
                key: const ValueKey<String>('collection_detail_batch_remove'),
                icon: FushiIcons.removeCircle,
                label: t.collection_remove_member,
                onPressed: hasSelection ? _batchRemove : null,
              ),
            ],
          ],
        );
        return Positioned(
          left: 0,
          right: 0,
          bottom: tokens.spacing.card,
          child: FushiChromeReveal(
            visible: _selecting,
            from: AxisDirection.down,
            child: Center(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  if (c.maxWidth >= 640) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        countPill,
                        SizedBox(width: tokens.spacing.gap),
                        toolbar,
                      ],
                    );
                  }
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      countPill,
                      SizedBox(height: tokens.spacing.gap),
                      toolbar,
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// Apple 多选底栏：[BatchActionBar] 玻璃胶囊；全选 / 反选以当前筛选后可见的
  /// [arranged] 为域（被筛掉的成员不受影响），动作与 M3E 工具栏同 key 同语义。
  Widget _buildAppleSelectionBar(List<CollectionMemberEntry> arranged) {
    final bool hasSelection = _selected.isNotEmpty;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: FushiChromeReveal(
        visible: _selecting,
        from: AxisDirection.down,
        child: BatchActionBar(
          selectedCount: _selected.length,
          onSelectAll: () => setState(() {
            _selected.addAll(<String>[
              for (final CollectionMemberEntry e in arranged) e.key,
            ]);
          }),
          onInvertSelection: () => setState(() {
            for (final CollectionMemberEntry e in arranged) {
              if (!_selected.remove(e.key)) _selected.add(e.key);
            }
          }),
          actions: <Widget>[
            FushiIconButton(
              key: const ValueKey<String>('collection_detail_batch_tag'),
              icon: FushiIcons.tag,
              tooltip: t.tag_label,
              enabled: hasSelection,
              onTap: _batchTag,
            ),
            if (widget.onSetMembersCompleted != null) ...<Widget>[
              FushiIconButton(
                key: const ValueKey<String>('collection_detail_batch_read'),
                icon: FushiIcons.success,
                tooltip: t.book_mark_completed_action,
                enabled: hasSelection,
                onTap: () => _batchSetCompleted(true),
              ),
              FushiIconButton(
                key: const ValueKey<String>('collection_detail_batch_unread'),
                icon: FushiIcons.radioUnchecked,
                tooltip: t.book_mark_uncompleted_action,
                enabled: hasSelection,
                onTap: () => _batchSetCompleted(false),
              ),
            ],
            FushiIconButton(
              key: const ValueKey<String>('collection_detail_batch_move'),
              icon: FushiIcons.moveFile,
              tooltip: t.collection_detail_move_to,
              enabled: hasSelection,
              onTap: _batchMove,
            ),
            FushiIconButton(
              key: const ValueKey<String>('collection_detail_batch_remove'),
              icon: FushiIcons.removeCircle,
              tooltip: t.collection_remove_member,
              enabled: hasSelection,
              onTap: _batchRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// 成员卡是否套着条目材质（墨水屏下材质整体退场，仍走旧的罩层 / 描边反馈）。
bool _hasCoverMaterial(BuildContext context, Widget card) =>
    card is ShelfCoverMaterialScope && !isEinkTheme(context);

/// 网格 / 列表切换：M3E 连接式按钮组（选中段形变）/ Apple 分段控件。
/// 成员媒体类型 → 条目材质：书 / 字幕书 = 光面书皮、视频 = 光面海报、游戏 =
/// 透明卡盒；未知类型不套材质。
ShelfCoverMaterial? _coverMaterialFor(String mediaType) {
  switch (MediaKind.tryParse(mediaType)) {
    case MediaKind.epub:
    case MediaKind.srt:
      return ShelfCoverMaterial.glossyBook;
    case MediaKind.video:
      return ShelfCoverMaterial.glossyPoster;
    case MediaKind.game:
      return ShelfCoverMaterial.gameCase;
    case null:
      return null;
  }
}

/// 合集主类型的条目材质：成员里数量最多的媒体类型（并列取先出现的）经
/// [_coverMaterialFor] 映射；没有成员 / 类型都不认识时为 null。
ShelfCoverMaterial? _dominantCoverMaterial(List<MediaCollectionItemRow> rows) {
  final Map<ShelfCoverMaterial, int> counts = <ShelfCoverMaterial, int>{};
  ShelfCoverMaterial? best;
  for (final MediaCollectionItemRow r in rows) {
    final ShelfCoverMaterial? m = _coverMaterialFor(r.mediaType);
    if (m == null) continue;
    final int n = (counts[m] ?? 0) + 1;
    counts[m] = n;
    if (best == null || n > counts[best]!) best = m;
  }
  return best;
}

/// 工具条宽到这个值，搜索取固定宽、动作靠右；更窄时搜索占满余下的宽。
const double _kToolbarRowWidth = 640;

/// 比这还窄时搜索与动作各占一行。
const double _kToolbarCompactRowWidth = 320;

class _ViewModeToggle extends StatelessWidget {
  const _ViewModeToggle({
    required this.compact,
    required this.mode,
    required this.onChanged,
  });

  /// 一枚按钮，画的是点了会切到的那种视图。
  final bool compact;
  final CollectionMemberViewMode mode;
  final ValueChanged<CollectionMemberViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return switch (mode) {
        CollectionMemberViewMode.grid => FushiIconButton(
          key: const ValueKey<String>('collection_detail_view_list'),
          icon: FushiIcons.viewAgenda,
          tooltip: t.collection_detail_view_list,
          onTap: () => onChanged(CollectionMemberViewMode.list),
        ),
        CollectionMemberViewMode.list => FushiIconButton(
          key: const ValueKey<String>('collection_detail_view_grid'),
          icon: FushiIcons.gridView,
          tooltip: t.collection_detail_view_grid,
          onTap: () => onChanged(CollectionMemberViewMode.grid),
        ),
      };
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: adaptiveSegmentedButton<CollectionMemberViewMode>(
        context: context,
        segments: <ButtonSegment<CollectionMemberViewMode>>[
          ButtonSegment<CollectionMemberViewMode>(
            value: CollectionMemberViewMode.grid,
            tooltip: t.collection_detail_view_grid,
            icon: const FushiIcon(
              FushiIcons.gridView,
              size: 18,
              key: ValueKey<String>('collection_detail_view_grid'),
            ),
          ),
          ButtonSegment<CollectionMemberViewMode>(
            value: CollectionMemberViewMode.list,
            tooltip: t.collection_detail_view_list,
            icon: const FushiIcon(
              FushiIcons.viewAgenda,
              size: 18,
              key: ValueKey<String>('collection_detail_view_list'),
            ),
          ),
        ],
        selected: <CollectionMemberViewMode>{mode},
        onSelectionChanged: (Set<CollectionMemberViewMode> v) {
          if (v.isNotEmpty) onChanged(v.first);
        },
      ),
    );
  }
}

/// 长按的分流：[longPressOpensMenu] 时弹上下文菜单（锚点取 [context] 盒子中心），
/// 否则走 [onLongPress]（多选态切换勾选）。
///
/// 触屏没有右键，[ContextMenuTrigger] 只认鼠标按钮；此前非拖排网格 / 列表的长按恒
/// 为「进多选」，触屏用户在合集里根本拿不到与库页同一份卡片菜单（iPad 用户实报
/// 「合集里的漫画长按缺少各种功能」）。进多选另有工具条按钮。
VoidCallback _memberLongPressHandler(
  BuildContext context, {
  required bool longPressOpensMenu,
  required VoidCallback onLongPress,
  required ValueChanged<Offset> onMenu,
}) {
  if (!longPressOpensMenu) return onLongPress;
  return () {
    final RenderObject? box = context.findRenderObject();
    onMenu(
      box is RenderBox && box.hasSize
          ? box.localToGlobal(box.size.center(Offset.zero))
          : Offset.zero,
    );
  };
}

/// 成员封面放大到铺满一行时的最大列宽。
const double _kMaxCoverWidth = 260;

/// 列表视图多列时每列的目标宽度。
const double _kListColumnWidth = 560;

/// 封面网格的列数：成员够多按 [target] 排满；一行就放得下全部时按成员数分列、
/// 放大封面铺满整行，列宽不超过 [_kMaxCoverWidth]。
int _coverColumns({
  required double available,
  required double target,
  required double spacing,
  required int count,
}) {
  // [target] 本身由列数反推（窄屏三等分）时商正好是整数，浮点误差会让它少一列。
  final int natural = ((available + spacing) / (target + spacing) + 1e-6)
      .floor()
      .clamp(1, 1 << 10);
  if (count >= natural) return natural;
  final int least = ((available + spacing) / (_kMaxCoverWidth + spacing))
      .ceil()
      .clamp(1, natural);
  return count.clamp(least, natural);
}

/// 没有横版背景图的合集头部：资料直接排在页面底上，无卡片、无色底（内容层，与
/// 设计系统无关；按钮 / 标签 / 进度条走公共组件）。宽屏连同搜索 / 视图动作排成一行、合集名
/// 在页头；窄屏是合集名、统计一行、标签依次往下。
class _CollectionFlatHeader extends StatelessWidget {
  const _CollectionFlatHeader({
    required this.name,
    required this.stats,
    required this.progress,
    required this.pills,
    required this.summary,
    required this.tags,
    required this.onEditTags,
    this.toolbar,
  });

  final String name;
  final String stats;
  final double? progress;
  final List<MediaDetailChip> pills;
  final String? summary;
  final List<BookTagRow> tags;
  final VoidCallback onEditTags;

  /// 宽屏并进资料行右侧的搜索 / 视图动作；此时合集名写在页头里，这里不重复。
  final ({Widget search, Widget actions})? toolbar;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ({bool wide, double topInset}) metrics =
        MediaPosterDetailLayout.metricsOf(context);
    final bool wide = metrics.wide;
    final double hPad = wide ? tokens.spacing.section : tokens.spacing.page;
    final Widget statsText = Text(
      stats,
      key: const ValueKey<String>('collection_detail_hero_meta'),
      style: context.fushiType.bodyMedium.copyWith(
        color: scheme.onSurfaceVariant,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
    final Widget tagRow = CollectionTagRow(
      key: const ValueKey<String>('collection_detail_tag_row'),
      tags: tags,
      onEditTags: onEditTags,
    );
    Widget bar(double value) => ClipRRect(
      borderRadius: FushiBorderRadius.chip,
      child: FushiLinearProgressIndicator(value: value, minHeight: 6),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        hPad,
        metrics.topInset + tokens.spacing.gap,
        hPad,
        0,
      ),
      child: FushiStaggeredEntrance(
        index: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (toolbar case (:final Widget search, :final Widget actions))
              LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  final Widget facts = Wrap(
                    spacing: tokens.spacing.card,
                    runSpacing: tokens.spacing.gap,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      statsText,
                      if (progress case final double value)
                        SizedBox(width: 160, child: bar(value)),
                      if (pills.isNotEmpty) MediaDetailChipRow(chips: pills),
                      tagRow,
                    ],
                  );
                  // 一行排不下（窗口刚过宽屏线）时搜索与动作落到下一行。
                  // 标签折成好几行时搜索与动作跟第一行，不悬在半腰。
                  final bool oneRow = c.maxWidth >= 960;
                  final Widget tools = _TopToolsRow(
                    spacing: tokens.spacing.card,
                    children: <Widget>[
                      if (oneRow) Expanded(child: facts),
                      SizedBox(
                        width: (c.maxWidth * 0.26).clamp(240.0, 420.0),
                        child: search,
                      ),
                      if (!oneRow) const Spacer(),
                      actions,
                    ],
                  );
                  return oneRow
                      ? tools
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: tokens.spacing.gap,
                          children: <Widget>[facts, tools],
                        );
                },
              )
            else ...<Widget>[
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.headlineMedium.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: tokens.spacing.gap),
              // 统计、进度、「编辑标签」一行；挂了标签才另起一行排标签。
              Row(
                spacing: tokens.spacing.gap * 1.5,
                children: <Widget>[
                  Flexible(child: statsText),
                  if (progress case final double value)
                    Expanded(child: bar(value)),
                  if (tags.isEmpty) tagRow,
                ],
              ),
              if (pills.isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                MediaDetailChipRow(chips: pills),
              ],
              if (tags.isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                tagRow,
              ],
            ],
            if (summary case final String text) ...<Widget>[
              SizedBox(height: tokens.spacing.gap * 1.5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 880),
                child: MediaDetailSynopsis(
                  key: const ValueKey<String>(
                    'collection_detail_scrape_summary',
                  ),
                  text: text,
                  collapsedLines: 3,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 首个子件（资料）折成多行时，其余子件（搜索与动作）整组贴行顶的 [Row]，彼此仍
/// 按中线对齐；资料只有一行时与普通居中行一致。一行资料也可能比工具略高（「编辑
/// 标签」按钮的点按区），所以高出工具半行以上才算折行。
class _TopToolsRow extends Row {
  const _TopToolsRow({required super.children, super.spacing});

  @override
  RenderFlex createRenderObject(BuildContext context) => _RenderTopToolsRow(
    direction: direction,
    mainAxisAlignment: mainAxisAlignment,
    mainAxisSize: mainAxisSize,
    crossAxisAlignment: crossAxisAlignment,
    textDirection: getEffectiveTextDirection(context),
    verticalDirection: verticalDirection,
    textBaseline: textBaseline,
    clipBehavior: clipBehavior,
    spacing: spacing,
  );
}

class _RenderTopToolsRow extends RenderFlex {
  _RenderTopToolsRow({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
  });

  @override
  void performLayout() {
    super.performLayout();
    final RenderBox? facts = firstChild;
    if (facts == null) return;
    double tools = 0;
    for (RenderBox? c = childAfter(facts); c != null; c = childAfter(c)) {
      tools = math.max(tools, c.size.height);
    }
    if (facts.size.height < tools * 1.5) return;
    final double lift = (size.height - tools) / 2;
    for (RenderBox? c = childAfter(facts); c != null; c = childAfter(c)) {
      final FlexParentData data = c.parentData! as FlexParentData;
      data.offset = data.offset.translate(0, -lift);
    }
  }
}

/// 非拖排网格里的一格：轻点打开（多选态切换勾选）、长按弹卡片菜单（多选态切换
/// 勾选）、右键菜单；卡片本体仍包在 [IgnorePointer] 里（手势统一由本格接管），
/// 多选态叠一枚勾选圆钮。
class _MemberGridTile extends StatelessWidget {
  const _MemberGridTile({
    required this.child,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.longPressOpensMenu,
    required this.onMenu,
    this.block,
    super.key,
  });

  final Widget child;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool longPressOpensMenu;
  final ValueChanged<Offset> onMenu;

  /// 非 null = 封面色块格（[FushiCoverBlockSize]）：选中罩 / 墨水波纹按色块圆角
  /// 画，悬停是整块抬升（[FushiHoverLift]，卡片本体被 IgnorePointer 屏蔽，色块
  /// 自己的悬停收不到指针），不垫灰底板。
  final FushiCoverBlockSize? block;

  @override
  Widget build(BuildContext context) {
    final FushiCoverBlockSize? block = this.block;
    if (block == null) return _buildTile(context, null);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) => FushiHoverLift(
        enabled: !selecting,
        scale: 1.02,
        builder: (BuildContext context, bool _) => _buildTile(
          context,
          BorderRadius.all(
            Radius.circular(fushiCoverBlockRadius(block, c.maxHeight)),
          ),
        ),
      ),
    );
  }

  /// [blockRadius] 非 null = 色块格（见 [block]）。
  Widget _buildTile(BuildContext context, BorderRadius? blockRadius) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool coverMaterial =
        blockRadius != null || _hasCoverMaterial(context, child);
    final BorderRadius radius = blockRadius ?? tokens.radii.cardRadius;
    return ContextMenuTrigger(
      onInvoke: (Offset p) => runWithContextMenuAnchor(p, () => onMenu(p)),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          // 材质卡的悬停 / 按压反馈是卡片自己的抬升 + 扫光，不再垫灰底板。
          overlayColor: coverMaterial
              ? const WidgetStatePropertyAll<Color>(Colors.transparent)
              : null,
          splashFactory: coverMaterial ? NoSplash.splashFactory : null,
          onTap: onTap,
          onLongPress: _memberLongPressHandler(
            context,
            longPressOpensMenu: longPressOpensMenu,
            onLongPress: onLongPress,
            onMenu: onMenu,
          ),
          // 卡片在 [_HoverableMemberCard] 里被 IgnorePointer 挡住，自己那份按压
          // 缩放 / 封面扫光收不到指针，由本格代收（只旁观指针，不与 InkWell 抢）。
          child: FushiPressScale(
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                _HoverableMemberCard(
                  hoverOverlay: blockRadius == null,
                  child: child,
                ),
                if (selecting) ...<Widget>[
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedContainer(
                        duration: fushiMotionDuration(
                          context,
                          FushiMotion.short,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          color: selected
                              ? scheme.primary.withValues(alpha: 0.18)
                              : Colors.transparent,
                          border: Border.all(
                            color: selected
                                ? scheme.primary
                                : Colors.transparent,
                            width: 3,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: IgnorePointer(
                      child: _SelectionMark(selected: selected),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表形态的一行：小封面 + 名称 + 进度 + 阅读状态；多选态行尾勾选。
class _MemberListRow extends StatelessWidget {
  const _MemberListRow({
    required this.entry,
    required this.selecting,
    required this.selected,
    required this.showStatus,
    required this.onTap,
    required this.onLongPress,
    required this.longPressOpensMenu,
    required this.onMenu,
    super.key,
  });

  final CollectionMemberEntry entry;
  final bool selecting;
  final bool selected;
  final bool showStatus;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool longPressOpensMenu;
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final _MemberRowStyle rowStyle = _MemberRowStyle.of(context);
    final CollectionMemberInfo? info = entry.info;
    final double? progress = info == null
        ? null
        : (info.finished ? 1.0 : info.progress);
    final String? status = !showStatus || info == null
        ? null
        : switch (info.readStatus) {
            ShelfReadStatus.unread => t.shelf_filter_read_status_unread,
            ShelfReadStatus.reading => t.shelf_filter_read_status_reading,
            ShelfReadStatus.finished => t.shelf_filter_read_status_finished,
          };
    final Widget thumb = ClipRRect(
      borderRadius: rowStyle.thumbRadius,
      child: SizedBox(
        width: 44,
        height: 66,
        child:
            info?.cover ??
            ColoredBox(
              color: scheme.secondaryContainer,
              child: Center(
                child: FushiIcon(
                  FushiIcons.books,
                  color: scheme.onSecondaryContainer,
                ),
              ),
            ),
      ),
    );
    return ContextMenuTrigger(
      onInvoke: (Offset p) => runWithContextMenuAnchor(p, () => onMenu(p)),
      child: Padding(
        padding: EdgeInsets.only(bottom: tokens.spacing.gap),
        child: Material(
          color: selected ? scheme.secondaryContainer : rowStyle.restFill,
          borderRadius: rowStyle.rowRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            onLongPress: _memberLongPressHandler(
              context,
              longPressOpensMenu: longPressOpensMenu,
              onLongPress: onLongPress,
              onMenu: onMenu,
            ),
            child: Padding(
              padding: EdgeInsets.all(tokens.spacing.gap * 1.25),
              child: Row(
                children: <Widget>[
                  thumb,
                  SizedBox(width: tokens.spacing.gap * 1.5),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          entry.displayTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.type.listTitle.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (progress != null) ...<Widget>[
                          SizedBox(height: tokens.spacing.gap),
                          ClipRRect(
                            borderRadius: FushiBorderRadius.chip,
                            // 与书架封面进度条（[CoverProgressStrip]）同一套配色：
                            // 在读 primary、读完换完成色（MD3 tertiary / Apple 系统
                            // 绿），平直静态形态。此前恒为 primary 的 M3E 波浪条：
                            // vibrant 方案下 primary 是高彩度蓝紫，一列「读完」行
                            // 全是同一道饱和蓝，读作与主题无关的固定蓝（2026-10-09
                            // 反馈），且波浪常驻动画。
                            child: FushiLinearProgressIndicator(
                              key: const ValueKey<String>(
                                'collection_member_list_progress',
                              ),
                              value: progress.clamp(0.0, 1.0),
                              minHeight: 4,
                              wavy: false,
                              color:
                                  info?.readStatus == ShelfReadStatus.finished
                                  ? (FushiRoleColors.of(context).success)
                                  : (FushiRoleColors.of(context).accent),
                              backgroundColor: rowStyle.progressTrack,
                            ),
                          ),
                        ],
                        if (status != null) ...<Widget>[
                          SizedBox(height: tokens.spacing.gap / 2),
                          Text(
                            progress != null && progress > 0 && progress < 1
                                ? '$status · ${(progress * 100).round()}%'
                                : status,
                            style: tokens.type.metadata,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selecting)
                    _SelectionMark(selected: selected)
                  else
                    Builder(
                      builder: (BuildContext buttonContext) =>
                          FushiIconButtonControl(
                            tooltip: t.shelf_toolbar_more,
                            icon: const FushiIcon(FushiIcons.more),
                            onPressed: () {
                              final RenderBox box =
                                  buttonContext.findRenderObject()!
                                      as RenderBox;
                              onMenu(
                                box.localToGlobal(box.size.center(Offset.zero)),
                              );
                            },
                          ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 多选勾选圆钮：选中实心主色 + 勾，未选空心描边（选中时弹一下）。
class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return AnimatedScale(
      scale: selected ? 1 : 0.88,
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.release,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected
              ? scheme.primary
              : scheme.surface.withValues(alpha: 0.85),
          border: Border.all(
            color: selected ? scheme.primary : scheme.outline,
            width: 2,
          ),
        ),
        child: selected
            ? FushiIcon(FushiIcons.check, size: 18, color: scheme.onPrimary)
            : null,
      ),
    );
  }
}

/// 空合集：M3E 大号形状底图标 + 一句话 + 返回。
class _EmptyCollection extends StatelessWidget {
  const _EmptyCollection({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _EmptyCollectionBadgeStyle badge = _EmptyCollectionBadgeStyle.of(
      context,
    );
    return Center(
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.card * 2),
        child: FushiStaggeredEntrance(
          index: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 112,
                height: 112,
                decoration: BoxDecoration(
                  color: badge.fill,
                  borderRadius: badge.radius,
                ),
                child: FushiIcon(
                  FushiIcons.collection,
                  size: 52,
                  color: badge.foreground,
                ),
              ),
              SizedBox(height: tokens.spacing.card),
              Text(
                t.collection_empty,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.collection_detail_empty_hint,
                textAlign: TextAlign.center,
                style: tokens.type.listSubtitle,
              ),
              SizedBox(height: tokens.spacing.card),
              FushiFilledButton(
                key: const ValueKey<String>('collection_detail_empty_back'),
                onPressed: onBack,
                child: Text(
                  MaterialLocalizations.of(context).backButtonTooltip,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 成员卡的指针悬停反馈壳：卡片本体仍被 [IgnorePointer] 屏蔽（长按拖拽手势竞技场
/// 决策不变），悬停与指针位置由 [FushiHoverLiftRelay] 的 [MouseRegion]（默认
/// opaque，自身参与命中测试）代收再往下传——卡片照常走库页同一套抬升 / 扫光 /
/// 接触阴影 / 3D 倾斜视差（反馈 bsbJ4OVa8o：此前只代收悬停位，倾斜层拿不到指针
/// 位置，合集里的书卡永远是平的）。触摸/手柄路径零变化。
class _HoverableMemberCard extends StatelessWidget {
  const _HoverableMemberCard({required this.child, this.hoverOverlay = true});

  final Widget child;

  /// false = 不画悬停灰罩（色块格的悬停是外层整块抬升）。
  final bool hoverOverlay;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool eink = isEinkTheme(context);
    final bool coverMaterial = _hasCoverMaterial(context, child);
    return FushiHoverLiftRelay(
      cursor: SystemMouseCursors.click,
      builder: (BuildContext context, bool hovering) => Stack(
        fit: StackFit.expand,
        children: <Widget>[
          IgnorePointer(child: child),
          if (hovering && hoverOverlay && !coverMaterial)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  // eink 半透明 hover 罩合成抖动灰 → 改描边反馈。
                  decoration: eink
                      ? BoxDecoration(
                          border: Border.all(color: tokens.surfaces.outline),
                          borderRadius: tokens.radii.cardRadius,
                        )
                      : BoxDecoration(
                          color: tokens.surfaces.onSurface.withValues(
                            alpha: 0.08,
                          ),
                          borderRadius: tokens.radii.cardRadius,
                        ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 成员卡上下文菜单动作。
enum _MemberMenuAction { open, remove }

/// 合集成员行的样式契约。M3E：surfaceContainerLow 底的 20 圆角卡、封面 10 圆角、
/// 进度条轨道 secondaryContainer；Apple：无底的小圆角行、封面 6 圆角、进度条轨道
/// tertiaryFill。选中态两套都是 secondaryContainer（不在契约里）。
@immutable
class _MemberRowStyle implements FushiSkinStyle {
  const _MemberRowStyle({
    required this.thumbRadius,
    required this.restFill,
    required this.rowRadius,
    required this.progressTrack,
  });

  factory _MemberRowStyle.of(BuildContext context) =>
      fushiStyleBySkin<_MemberRowStyle>(
        context,
        material: () {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return _MemberRowStyle(
            thumbRadius: const BorderRadius.all(Radius.circular(10)),
            restFill: scheme.surfaceContainerLow,
            rowRadius: FushiM3eShape.cardRadius,
            progressTrack: scheme.secondaryContainer,
          );
        },
        apple: () => _MemberRowStyle(
          thumbRadius: const BorderRadius.all(Radius.circular(6)),
          restFill: Colors.transparent,
          rowRadius: FushiM3eShape.smallRadius,
          progressTrack: appleColorsOf(context).tertiaryFill,
        ),
      );

  final BorderRadius thumbRadius;
  final Color restFill;
  final BorderRadius rowRadius;
  final Color progressTrack;
}

/// 空合集插画徽记的样式契约：M3E tertiaryContainer 36 圆角方块；Apple
/// secondaryFill 圆形 + secondaryLabel 字形。
@immutable
class _EmptyCollectionBadgeStyle implements FushiSkinStyle {
  const _EmptyCollectionBadgeStyle({
    required this.fill,
    required this.radius,
    required this.foreground,
  });

  factory _EmptyCollectionBadgeStyle.of(BuildContext context) =>
      fushiStyleBySkin<_EmptyCollectionBadgeStyle>(
        context,
        material: () {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return _EmptyCollectionBadgeStyle(
            fill: scheme.tertiaryContainer,
            radius: const BorderRadius.all(Radius.circular(36)),
            foreground: scheme.onTertiaryContainer,
          );
        },
        apple: () {
          final FushiAppleColors apple = appleColorsOf(context);
          return _EmptyCollectionBadgeStyle(
            fill: apple.secondaryFill,
            radius: const BorderRadius.all(Radius.circular(56)),
            foreground: apple.secondaryLabel,
          );
        },
      );

  final Color fill;
  final BorderRadius radius;
  final Color foreground;
}
