/// 插图册页：按章节分组的网格，从 reader_fushi/chrome.part.dart 抽出成独立组件。
/// 页面只负责提供图片列表 / 文件解析 / 揭开写回 / 跳章回调。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:fushi_engine/epub/epub_book.dart'
    show EpubImageRef, kEpubCoverChapterIndex;
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/reader/illustration_aspect_probe.dart';
import 'package:fushi/src/reader/illustration_grid_columns.dart';
import 'package:fushi/src/reader/image_actions_sheet.dart';
import 'package:fushi/src/reader/image_reveal_key.dart';
import 'package:fushi/src/reader/masked_illustration_cover.dart';
import 'package:fushi/src/reader/ttu_toc_flatten.dart'
    show resolveTocEntryForImage;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi_core/fushi_core.dart' show computeWithRoots;

/// 某一卷的插图表 + 文件解析（兄弟卷由页面层在 isolate 解析后提供）。
class ReaderGalleryVolumeImages {
  const ReaderGalleryVolumeImages({
    required this.images,
    required this.fileForRef,
  });

  final List<EpubImageRef> images;
  final File? Function(EpubImageRef ref) fileForRef;
}

/// 画廊的同合集卷切换接线（BUG-2521）。看兄弟卷的插图不离开画廊（[imagesOf] 在
/// isolate 解析、按卷缓存）；[onJumpTo] / [onOpenImage] 带卷号：跳转 = 切书 + 跳章，
/// 看大图 = 用该卷文件开查看器。当前卷仍走 [ReaderGalleryPage] 自己的回调。
class ReaderGalleryVolumeSwitch {
  const ReaderGalleryVolumeSwitch({
    required this.labels,
    required this.currentIndex,
    required this.imagesOf,
    required this.onJumpTo,
    required this.onOpenImage,
  });

  final List<String> labels;
  final int currentIndex;
  final Future<ReaderGalleryVolumeImages> Function(int volume) imagesOf;
  final void Function(int volume, EpubImageRef ref) onJumpTo;
  final void Function(int volume, EpubImageRef ref, File file) onOpenImage;
}

/// 画廊按目录分节的输入：压平后的目录与当前阅读位置落在的那一条。
///
/// 目录是 spine 的稀疏映射：一个 xhtml 可以装好几话（目录靠 `#anchor` 分节），
/// 连续几张插图页也可以各占一个 xhtml 却同属一话。按 spine 章分节时前者整文件
/// 的插图都挂在第一话名下，后者拆成好几节同名节。有了它，每张图按
/// `(章号, EpubImageRef.charOffset)` 落到不晚于它的最后一条目录项
/// （[resolveTocEntryForImage]，与阅读器顶栏章名同一 floor 口径），相邻同一条的
/// 图合成一节。[entries] 里的锚点偏移（[TtuTocEntry.anchorCharOffset]）必须已填好，
/// 否则同一 xhtml 的各条都按章首算，又退回「整文件归第一话」。
class ReaderGalleryToc {
  const ReaderGalleryToc({required this.entries, this.currentEntry});

  final List<TtuTocEntry> entries;

  /// 当前阅读位置落在 [entries] 的哪一条；null = 位置早于第一条目录项（或没有
  /// 阅读位置），此时退回按 spine 章号判当前节。
  final int? currentEntry;
}

class ReaderGalleryPage extends StatefulWidget {
  const ReaderGalleryPage({
    super.key,
    required this.images,
    required this.currentChapter,
    this.currentNormCharOffset = 0,
    required this.fileForRef,
    required this.onOpenImage,
    required this.onJumpTo,
    this.blurImages = false,
    this.unreadOverride,
    this.revealedImageKeys = const <String>{},
    this.onRevealImage,
    this.onUnrevealImage,
    this.chapterLabelFor,
    this.toc,
    this.volumeSwitch,
  });

  final List<EpubImageRef> images;

  /// 当前阅读到的 spine 章号。null = 这本书没有阅读位置（书架端打开一本从没
  /// 读过的书）：不出「当前阅读位置」标记与定位按钮，也不按进度遮「还没读到」
  /// ——退化成 (0, 0) 会把开篇之后每一张都判成未读、整个画廊糊成一片，而用户
  /// 没有任何开关能关掉它。总开关 [blurImages] 照常生效。
  final int? currentChapter;

  /// 当前阅读位置在 [currentChapter] 内的归一偏移（0~10000，与落库的
  /// `ReaderPosition.normCharOffset` 同基准）。与 [currentChapter] 一起构成
  /// 「读到哪了」，见 `_unreadAhead`。
  final int currentNormCharOffset;
  final File? Function(EpubImageRef ref) fileForRef;
  final void Function(EpubImageRef ref) onOpenImage;
  final void Function(EpubImageRef ref) onJumpTo;
  final bool blurImages;
  final Set<String> revealedImageKeys;
  final bool? Function(EpubImageRef)? unreadOverride;
  final void Function(String key)? onRevealImage;

  /// 撤销揭开（长按卡片「恢复遮罩」）。宿主据此从会话集 / Drift 删掉这张图的揭开
  /// 记录，并让阅读器正文重新遮上——与 [onRevealImage] 是同一条状态的两个方向。
  final void Function(String key)? onUnrevealImage;

  /// 章节节头文案（spine 章号 → 章名，通常来自 TOC）。缺省用「第 N 章」。
  final String Function(int chapterIndex)? chapterLabelFor;

  /// 按目录分节（见 [ReaderGalleryToc]）；null = 按 spine 章分节。只作用于当前卷：
  /// 兄弟卷有自己的目录，这里没有，看兄弟卷时退回按 spine 章分节。
  final ReaderGalleryToc? toc;

  /// 同合集卷切换；null = 单卷，头部不出卷 chip。
  final ReaderGalleryVolumeSwitch? volumeSwitch;

  @override
  State<ReaderGalleryPage> createState() => _ReaderGalleryPageState();
}

/// 一节 = 同一章（给了目录时是同一条目录项）的（当前过滤视图下）可见插图。
class _GallerySection {
  const _GallerySection({
    required this.chapterIndex,
    required this.tocEntry,
    required this.current,
    required this.images,
    required this.offset,
    required this.slots,
    required this.rows,
    required this.rowStarts,
  });

  /// 本节第一张图的 spine 章号（节头兜底文案、无目录时的节身份）。
  final int chapterIndex;

  /// 本节归属的目录项下标；null = 按 spine 章分节（没给目录 / 早于第一条目录项）。
  final int? tocEntry;

  /// 当前阅读位置就落在本节（节头高亮、打开时定位到这里）。
  final bool current;
  final List<EpubImageRef> images;

  /// 节头在滚动轴上的起点（逻辑像素）。
  final double offset;

  /// 每张图在本节网格里的槽位（与 [images] 同下标）。
  final List<_CardSlot> slots;

  /// 本节网格的行数。
  final int rows;

  /// 每行第一张图在 [images] 里的下标（长度 = [rows]）。
  final List<int> rowStarts;

  /// [row] 行里离 [column] 列最近的那张图的下标（同距取先出现的）。行由装填
  /// 保证非空。
  int nearestInRow(int row, int column) {
    int best = rowStarts[row];
    int bestDistance = (slots[best].column - column).abs();
    final int end = row + 1 < rows ? rowStarts[row + 1] : slots.length;
    for (int i = rowStarts[row] + 1; i < end; i++) {
      final int distance = (slots[i].column - column).abs();
      if (distance < bestDistance) {
        best = i;
        bestDistance = distance;
      }
    }
    return best;
  }
}

/// 网格里一张卡的槽位：第几行、起始列、占几列（横版图占两列）。
class _CardSlot {
  const _CardSlot({
    required this.row,
    required this.column,
    required this.span,
  });

  final int row;
  final int column;
  final int span;
}

/// 解析式布局模型：sliver 网格是惰性构建的，未进视口的卡片没有 RenderObject，
/// 框架的 `ensureVisible` 对它们无效。「打开时定位到当前章」「回到最近已看」
/// 「键盘焦点跟随」三处都要滚到还没构建的位置，所以列数 / 行高 / 每节偏移全由
/// 宽度推出来，网格本身也用同一份槽位表（[_SlotGridDelegate]），两边不会漂。
///
/// 横版图（宽 > 高，BUG-2589）占两列：竖版卡片比例塞不下双页插图，只能裁掉
/// 两侧。装填按阅读顺序走，一行剩一列放不下横版图就另起一行（上一行末尾留空，
/// 不拿后面的竖版图倒填——顺序比填满重要）。列数只有 1 时横版图退回占一列。
class _GalleryLayout {
  _GalleryLayout({
    required double gridWidth,
    required List<_ChapterGroup> groups,
    required bool Function(_ChapterGroup group)? isCurrent,
    required bool Function(_ChapterGroup group) isAhead,
    required int Function(EpubImageRef ref) spanOf,
  }) : columns = _columnsFor(gridWidth) {
    cellWidth = (gridWidth - (columns - 1) * _kGridSpacing) / columns;
    cellHeight = cellWidth / _kCardAspectRatio;
    // 当前节自己有插图 → 标记画在它的节头上；没有 → 独立标记条插在
    // 第一个「晚于当前位置」的节之前（全都早于当前位置就压在末尾）。
    // [isCurrent] 为 null（看兄弟卷 / 没有阅读位置）时没有可标的，不出标记。
    final bool needsMarker =
        isCurrent != null && groups.isNotEmpty && !groups.any(isCurrent);
    double cursor = _kTopPadding;
    int? markerBefore;
    final List<_GallerySection> built = <_GallerySection>[];
    for (final _ChapterGroup group in groups) {
      if (needsMarker && markerBefore == null && isAhead(group)) {
        markerBefore = built.length;
        markerOffset = cursor;
        cursor += _kMarkerHeight;
      }
      final _GallerySection section = _packSection(
        group,
        current: isCurrent?.call(group) ?? false,
        offset: cursor,
        columns: columns,
        spanOf: spanOf,
      );
      built.add(section);
      cursor += _kSectionHeaderHeight + rowsExtent(section) + _kSectionGap;
    }
    if (needsMarker && markerBefore == null) {
      markerBefore = built.length;
      markerOffset = cursor;
    }
    sections = List<_GallerySection>.unmodifiable(built);
    markerSectionIndex = markerBefore;
  }

  /// 列数与书架端插图库同一规则（卡片随窗口变宽而放大，见
  /// [illustrationGridColumnsForWidth]）。
  static int _columnsFor(double gridWidth) =>
      illustrationGridColumnsForWidth(gridWidth, spacing: _kGridSpacing);

  /// 按阅读顺序把一章的图装进 [columns] 列的网格。
  static _GallerySection _packSection(
    _ChapterGroup group, {
    required bool current,
    required double offset,
    required int columns,
    required int Function(EpubImageRef ref) spanOf,
  }) {
    final List<_CardSlot> slots = <_CardSlot>[];
    final List<int> rowStarts = <int>[];
    int row = 0;
    int column = 0;
    for (int i = 0; i < group.images.length; i++) {
      final int span = spanOf(group.images[i]).clamp(1, columns);
      if (column + span > columns) {
        row++;
        column = 0;
      }
      if (column == 0) rowStarts.add(i);
      slots.add(_CardSlot(row: row, column: column, span: span));
      column += span;
      if (column >= columns) {
        row++;
        column = 0;
      }
    }
    return _GallerySection(
      chapterIndex: group.chapterIndex,
      tocEntry: group.tocEntry,
      current: current,
      images: group.images,
      offset: offset,
      slots: slots,
      rows: rowStarts.length,
      rowStarts: rowStarts,
    );
  }

  final int columns;
  late final double cellWidth;
  late final double cellHeight;
  late final List<_GallerySection> sections;

  /// 「当前阅读位置」独立标记条插在第几节之前（当前章没有插图时才有）。
  late final int? markerSectionIndex;
  double? markerOffset;

  double get rowStride => cellHeight + _kGridSpacing;

  double rowsExtent(_GallerySection section) {
    final int rows = section.rows;
    if (rows <= 0) return 0;
    return rows * cellHeight + (rows - 1) * _kGridSpacing;
  }

  /// 某节第 [indexInSection] 张卡所在行的顶部偏移。
  double rowOffset(_GallerySection section, int indexInSection) =>
      section.offset +
      _kSectionHeaderHeight +
      section.slots[indexInSection].row * rowStride;
}

/// 把 [_GalleryLayout] 算好的槽位表交给 sliver 网格：每张卡的几何全部预先
/// 确定，网格与滚动定位读的是同一份数据。
class _SlotGridDelegate extends SliverGridDelegate {
  const _SlotGridDelegate({required this.layout, required this.section});

  final _GalleryLayout layout;
  final _GallerySection section;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) =>
      _SlotGridLayout(layout: layout, section: section);

  @override
  bool shouldRelayout(_SlotGridDelegate oldDelegate) =>
      !identical(oldDelegate.section, section) ||
      oldDelegate.layout.cellWidth != layout.cellWidth ||
      oldDelegate.layout.cellHeight != layout.cellHeight;
}

class _SlotGridLayout extends SliverGridLayout {
  const _SlotGridLayout({required this.layout, required this.section});

  final _GalleryLayout layout;
  final _GallerySection section;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    if (index >= section.slots.length) {
      // RenderSliverGrid 在 addInitialChild 之前就会拿 firstIndex 的几何；
      // 整节滚过时 firstIndex 越界（见 getMinChildIndexForScrollOffset），
      // 给一个落在本节末尾之后的空槽几何即可，与标准算术布局同形。
      return SliverGridGeometry(
        scrollOffset: section.rows * layout.rowStride,
        crossAxisOffset: 0,
        mainAxisExtent: layout.cellHeight,
        crossAxisExtent: layout.cellWidth,
      );
    }
    final _CardSlot slot = section.slots[index];
    return SliverGridGeometry(
      scrollOffset: slot.row * layout.rowStride,
      crossAxisOffset: slot.column * (layout.cellWidth + _kGridSpacing),
      mainAxisExtent: layout.cellHeight,
      crossAxisExtent:
          slot.span * layout.cellWidth + (slot.span - 1) * _kGridSpacing,
    );
  }

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) {
    if (section.rows == 0) return 0;
    final int row = (scrollOffset / layout.rowStride).floor();
    if (row < 0) return 0;
    // 整节已滚过视口（含 cacheExtent）：返回越界下标让 RenderSliverGrid 走
    // 「past the end」不挂任何子节点。clamp 到末行会让每个滚过的章永远挂着
    // 末行缩略图，几十章的书拉到底 = 几十行常驻内存。
    if (row >= section.rows) return section.slots.length;
    return section.rowStarts[row];
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    if (section.rows == 0) return 0;
    // 与 SliverGridRegularTileLayout 同口径：滚动偏移落在第 k 行顶边之前时，
    // 最后一张可见卡属于第 k-1 行。
    final int row = (scrollOffset / layout.rowStride).ceil() - 1;
    if (row < 0) return 0;
    if (row + 1 >= section.rows) return section.slots.length - 1;
    return section.rowStarts[row + 1] - 1;
  }

  @override
  double computeMaxScrollOffset(int childCount) => layout.rowsExtent(section);
}

class _ChapterGroup {
  const _ChapterGroup(this.chapterIndex, this.tocEntry, this.images);

  /// 第一张图的 spine 章号。
  final int chapterIndex;

  /// 归属的目录项下标；null = 按 spine 章分节。
  final int? tocEntry;
  final List<EpubImageRef> images;

  /// [ref] 与本组是否同一节：有目录项就比目录项（连续几张各占一个 xhtml 的
  /// 插图页同属一话，合成一节），没有就比 spine 章号。
  bool accepts(EpubImageRef ref, int? refTocEntry) => refTocEntry != null
      ? tocEntry == refTocEntry
      : tocEntry == null && chapterIndex == ref.chapterIndex;
}

enum _LockedAction { backToLastSeen, revealAnyway }

const double _kCardAspectRatio = 0.72;
const double _kGridSpacing = 12;
const double _kPagePadding = 16;
const double _kTopPadding = 8;

/// 顶栏宽度不小于它时过滤分段按钮与标题同行，否则另起一行（Material 的
/// compact / medium 宽度档分界）。
const double _kHeaderInlineFilterMinWidth = 600;
const double _kSectionHeaderHeight = 44;
const double _kSectionGap = 16;
const double _kMarkerHeight = 32;

/// 插图册：顶栏「插图册 · 已解锁 n / N · [已解锁 | 全部] · 定位 · ×」；主体按章分组
/// 的网格。卡片两态——已解锁显示缩略图，未解锁盖这张图自己的高斯模糊层
/// （[maskedIllustrationCover]，墨水屏换实心遮板），点它弹出「回到最近已看 / 仍要
/// 查看」并带上解锁条件。解锁判据与阅读器正文、书架端插图库同源：
/// [ImageRevealKey.shouldBlur]（已揭开 ∪ 已读到 = 解锁）。
/// 点已解锁卡进页内全屏单图查看器（←/→ 切图、滚轮、Esc 关；点图交给 [onOpenImage]
/// 的既有缩放查看器，不造第二条缩放路径）。打开时自动滚到当前阅读章那一节。
/// 长按（桌面右键）任意卡片出菜单：跳到正文对应位置、揭开 / 恢复遮罩。
///
/// 同合集卷切换（BUG-2521）：头部卷 chip 行只换网格数据源，不切书；兄弟卷没有
/// 「当前阅读位置」，也不参与解锁判据（全视为已解锁），跳转 / 看大图带卷号走
/// [ReaderGalleryVolumeSwitch] 的回调。
class _ReaderGalleryPageState extends State<ReaderGalleryPage>
    with StateResourceScope<ReaderGalleryPage> {
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'reader-gallery');
  final Set<String> _revealedHere = <String>{};

  /// 本页内被「恢复遮罩」的 key。宿主传进来的 [ReaderGalleryPage.revealedImageKeys]
  /// 是阅读器的会话集，本页只能读；撤销要生效就得在判据里把它们减掉，否则卡片得等
  /// 整页重建才变回遮罩态。
  final Set<String> _relockedHere = <String>{};

  bool _unlockedOnly = false;

  /// 键盘焦点落在哪张卡（按 src 记，过滤切换后下标会变、src 不变）。
  String? _focusedSrc;

  /// 全屏单图查看器当前在解锁列表里的下标；null = 查看器关着。
  int? _viewerIndex;

  /// 触屏查看器的横滑分页控制器（查看器开着且是触屏形态时才有）。
  PageController? _viewerPages;

  /// 桌面查看器：指针是否悬停在查看区（左右切图按钮只在悬停时出现）。
  bool _viewerHover = false;

  /// 触屏查看器当前页是否处于放大态：放大时 PageView 不吃单指横滑（交给
  /// InteractiveViewer 平移），复原后才恢复横滑切图。
  bool _viewerZoomed = false;

  _GalleryLayout? _layout;

  /// 当前查看那一卷里每张图的像素尺寸（按 `src` 记），开页 / 切卷后在 isolate 里
  /// 读文件头填上（[_probeAspects]）。没探到的按竖版、非行内小图处理。
  Map<String, ImagePixelSize> _sizes = const <String, ImagePixelSize>{};
  int _aspectProbeSeq = 0;

  /// 打开时自动定位落在的滚动偏移。宽高比探测完成会改行数，若用户此前没动过
  /// 滚动条（偏移还停在这个值），就按新布局重新定位一次，否则「定位到当前章」
  /// 会随行数变化漂到别的地方。
  double? _autoScrolledTo;

  /// 当前查看的卷（初值 = 当前卷）。看兄弟卷时 [_sibling] 持有该卷的插图表；
  /// 装载中 / 失败为 null（主体显示占位）。
  late int _viewedVolume = widget.volumeSwitch?.currentIndex ?? 0;
  ReaderGalleryVolumeImages? _sibling;
  Object? _siblingError;
  int _volumeLoadSeq = 0;

  bool get _peekingSibling =>
      widget.volumeSwitch != null &&
      _viewedVolume != widget.volumeSwitch!.currentIndex;

  /// 当前查看那一卷书里引用到的全部图（未过滤）：当前卷走 widget，兄弟卷走已
  /// 装载的表。只给尺寸探测用。
  List<EpubImageRef> get _allImages => _peekingSibling
      ? (_sibling?.images ?? const <EpubImageRef>[])
      : widget.images;

  /// 网格 / 查看器 / 计数展示的插图表：[_allImages] 去掉行内小图。
  List<EpubImageRef> get _images => _allImages
      .where((EpubImageRef r) => !_isInlineGlyph(r))
      .toList(growable: false);

  /// 外字、章节号小图之类排进文字流的小图（[isInlineSizedImage]，与阅读器正文
  /// 同一判据）不是插图。OPF 封面豁免：它再小也是这本书的封面。尺寸没探到的
  /// （探测未完成、SVG 等认不出的格式）照常展示，宁可多放不误删。
  bool _isInlineGlyph(EpubImageRef ref) {
    if (ref.chapterIndex == kEpubCoverChapterIndex) return false;
    final ImagePixelSize? size = _sizes[ref.src];
    return size != null && isInlineSizedImage(size);
  }

  File? _fileFor(EpubImageRef ref) =>
      _peekingSibling ? _sibling?.fileForRef(ref) : widget.fileForRef(ref);

  // ── 判据 ─────────────────────────────────────────────────────────────

  /// 这张图是否还没读到。判据与书架端插图库同一把尺：spine 章号 **加章内归一
  /// 偏移**（`EpubImageRef.normCharOffset`，与落库的阅读位置同 0~10000 基准）。
  /// 只比章号曾是 BUG-2559 的一半——当前章里读到一半，章内靠后的插图在这里算
  /// 「已读到」不遮，书架那边按偏移算「还没读到」照遮，同一本书两处糊的图不一样。
  bool _unreadAhead(EpubImageRef ref) {
    final bool? override = widget.unreadOverride?.call(ref);
    if (override != null) return override;
    final int? currentChapter = widget.currentChapter;
    if (currentChapter == null) return false;
    if (ref.chapterIndex != currentChapter) {
      return ref.chapterIndex > currentChapter;
    }
    return ref.normCharOffset > widget.currentNormCharOffset;
  }

  /// 有没有「当前阅读位置」可标 / 可定位：当前卷且宿主给了章号。
  bool get _hasReadingPosition =>
      !_peekingSibling && widget.currentChapter != null;

  /// 当前有效的已揭开集：宿主会话集 ∪ 本页揭开的 − 本页恢复遮罩的。
  Set<String> get _revealedNow =>
      <String>{...widget.revealedImageKeys, ..._revealedHere}
        ..removeAll(_relockedHere);

  /// 兄弟卷没有阅读进度也不写本书的揭开表，一律视为已解锁；当前卷与阅读器正文 /
  /// 书架端插图库同一判据。
  bool _isLocked(EpubImageRef ref) =>
      !_peekingSibling &&
      ImageRevealKey.shouldBlur(
        blurEnabled: widget.blurImages,
        revealKey: ref.revealKey,
        revealed: _revealedNow,
        unreadAhead: _unreadAhead(ref),
      );

  List<EpubImageRef> get _unlocked =>
      _images.where((EpubImageRef r) => !_isLocked(r)).toList(growable: false);

  List<EpubImageRef> get _visible => _unlockedOnly ? _unlocked : _images;

  /// 当前生效的目录分节输入：兄弟卷没有它的目录，退回按 spine 章分节。
  ReaderGalleryToc? get _toc => _peekingSibling ? null : widget.toc;

  /// [ref] 落在哪条目录项上（不晚于它的最后一条，与阅读器顶栏章名同一口径）；
  /// 没给目录 / 早于第一条目录项 / 未被正文引用的封面时 null。
  int? _tocEntryOf(EpubImageRef ref) {
    final ReaderGalleryToc? toc = _toc;
    if (toc == null || ref.chapterIndex < 0) return null;
    return resolveTocEntryForImage(toc.entries, ref);
  }

  List<_ChapterGroup> _groupsOf(List<EpubImageRef> refs) {
    final List<_ChapterGroup> groups = <_ChapterGroup>[];
    for (final EpubImageRef ref in refs) {
      final int? entry = _tocEntryOf(ref);
      if (groups.isNotEmpty && groups.last.accepts(ref, entry)) {
        groups.last.images.add(ref);
      } else {
        groups.add(_ChapterGroup(ref.chapterIndex, entry, <EpubImageRef>[ref]));
      }
    }
    return groups;
  }

  /// 当前阅读位置是否落在 [group] 这一节。有目录项可比就比目录项；阅读位置
  /// 早于第一条目录项（或没给目录）时比 spine 章号，只认同样没有目录项的节。
  bool _isCurrentGroup(_ChapterGroup group) {
    final int? current = _toc?.currentEntry;
    if (current != null) return group.tocEntry == current;
    return group.tocEntry == null &&
        group.chapterIndex == widget.currentChapter;
  }

  /// [group] 是否整节都在当前阅读位置之后（「当前阅读位置」标记条插在第一个
  /// 这样的节之前）。
  bool _isAheadGroup(_ChapterGroup group) {
    final int? current = _toc?.currentEntry;
    if (current != null) {
      final int? entry = group.tocEntry;
      return entry != null && entry > current;
    }
    final int currentChapter = widget.currentChapter ?? 0;
    // 阅读位置早于第一条目录项：凡是已经归到某条目录项的节都在它之后。
    return group.chapterIndex > currentChapter ||
        (group.chapterIndex == currentChapter && group.tocEntry != null);
  }

  /// 节头 / 查看器 / 锁定提示里这张图所在节的名字。
  String _sectionLabelOf(EpubImageRef ref) =>
      _labelFor(_tocEntryOf(ref), ref.chapterIndex);

  String _labelFor(int? tocEntry, int chapterIndex) {
    final ReaderGalleryToc? toc = _toc;
    if (toc != null && tocEntry != null) return toc.entries[tocEntry].label;
    return _chapterLabel(chapterIndex);
  }

  String _chapterLabel(int chapterIndex) {
    // 正文没引用的 OPF 封面挂在 kEpubCoverChapterIndex（-1）上：它不是 spine 里的
    // 第 0 章，按「第 N 章」算会写成「第 0 章」。
    if (chapterIndex == kEpubCoverChapterIndex) return t.reader_gallery_cover;
    return widget.chapterLabelFor?.call(chapterIndex) ??
        t.auto_chapter(n: chapterIndex + 1);
  }

  // ── 生命周期 ─────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _probeAspects();
    schedulePostFrame((_) {
      if (!mounted) return;
      _autoScrolledTo = _scrollToCurrentPosition(animate: false);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _viewerPages?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // ── 宽高比探测（BUG-2589） ──────────────────────────────────────────

  /// 横版 = 宽 > 高，占两列；没探到 / 竖版占一列。
  int _spanOf(EpubImageRef ref) {
    final ImagePixelSize? size = _sizes[ref.src];
    return size != null && size.width > size.height ? 2 : 1;
  }

  /// 在 isolate 里读当前查看那一卷全部图的文件头，拿到尺寸后重排网格（横版占
  /// 两列、行内小图剔除）。按 seq 丢弃切卷后才回来的旧结果。
  void _probeAspects() {
    final int seq = ++_aspectProbeSeq;
    final Map<String, String> pathBySrc = <String, String>{};
    for (final EpubImageRef ref in _allImages) {
      final File? file = _fileFor(ref);
      if (file != null) pathBySrc[ref.src] = file.path;
    }
    if (pathBySrc.isEmpty) return;
    unawaited(
      computeWithRoots(
        probeIllustrationSizes,
        pathBySrc.values.toList(growable: false),
      ).then<void>(
        (Map<String, ImagePixelSize> byPath) {
          if (!mounted || seq != _aspectProbeSeq) return;
          final Map<String, ImagePixelSize> bySrc = <String, ImagePixelSize>{
            for (final MapEntry<String, String> e in pathBySrc.entries)
              if (byPath[e.value] != null) e.key: byPath[e.value]!,
          };
          if (bySrc.isEmpty) return;
          final bool reanchor =
              _autoScrolledTo != null &&
              _scrollController.hasClients &&
              (_scrollController.offset - _autoScrolledTo!).abs() < 0.5;
          // 剔除小图会改变 _unlocked 的下标：查看器按图本身重新定位，正在看的
          // 恰好是被剔除的小图就关掉。
          final EpubImageRef? viewing = _viewerRef();
          setState(() {
            _sizes = bySrc;
            if (viewing != null) {
              final int index = _unlocked.indexOf(viewing);
              _viewerIndex = index < 0 ? null : index;
            }
          });
          if (!reanchor) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _autoScrolledTo = _scrollToCurrentPosition(animate: false);
          });
        },
        onError: (Object error, StackTrace stack) {
          ErrorLogService.instance.log(
            'ReaderGalleryPage.probeAspects',
            error,
            stack,
          );
        },
      ),
    );
  }

  // ── 滚动 ─────────────────────────────────────────────────────────────

  /// 滚到 [offset]（夹在可滚范围内），返回实际落点；没挂上滚动视图返回 null。
  double? _scrollTo(double offset, {required bool animate}) {
    if (!_scrollController.hasClients) return null;
    final double target = offset.clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    if (animate) {
      _scrollController.animateTo(
        target,
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiSpringCurve.effects,
      );
    } else {
      _scrollController.jumpTo(target);
    }
    return target;
  }

  /// 当前阅读位置在滚动轴上的偏移：当前章那一节的节头；当前章没插图就是标记条。
  /// 没有阅读位置（看兄弟卷 / 书架端没读过的书）时 null（布局也不出标记）。
  double? _currentPositionOffset() {
    final _GalleryLayout? layout = _layout;
    if (layout == null || !_hasReadingPosition) return null;
    for (final _GallerySection section in layout.sections) {
      if (section.current) return section.offset;
    }
    return layout.markerOffset;
  }

  /// 返回实际落点（见 [_scrollTo]）。
  double? _scrollToCurrentPosition({required bool animate}) {
    final double? offset = _currentPositionOffset();
    if (offset == null) return null;
    return _scrollTo(offset, animate: animate);
  }

  /// 卡片的行不在视口里时滚到让它可见（上下各留一格间距）。
  void _ensureCardVisible(EpubImageRef ref) {
    final _GalleryLayout? layout = _layout;
    if (layout == null || !_scrollController.hasClients) return;
    for (final _GallerySection section in layout.sections) {
      final int i = section.images.indexOf(ref);
      if (i < 0) continue;
      final double top = layout.rowOffset(section, i);
      final double bottom = top + layout.cellHeight;
      final ScrollPosition position = _scrollController.position;
      final double viewTop = position.pixels;
      final double viewBottom = viewTop + position.viewportDimension;
      if (top - _kGridSpacing < viewTop) {
        _scrollTo(top - _kGridSpacing, animate: true);
      } else if (bottom + _kGridSpacing > viewBottom) {
        _scrollTo(
          bottom + _kGridSpacing - position.viewportDimension,
          animate: true,
        );
      }
      return;
    }
  }

  /// 「回到最近已看」：聚焦并滚到阅读顺序上最后一张已解锁的图；一张都没有就回顶部。
  void _backToLastSeen() {
    final List<EpubImageRef> unlocked = _unlocked;
    if (unlocked.isEmpty) {
      _scrollTo(0, animate: true);
      return;
    }
    final EpubImageRef last = unlocked.last;
    setState(() => _focusedSrc = last.src);
    _ensureCardVisible(last);
  }

  // ── 卷切换（BUG-2521） ───────────────────────────────────────────────

  /// 切换查看的卷：当前卷直接回到 widget 数据并重新定位到当前章；兄弟卷起一次
  /// 装载（按 seq 丢弃过期结果），装载完把网格滚到顶部。焦点 / 查看器随卷清空，
  /// 否则按 src 记的焦点会串到另一卷的同名文件上。
  void _selectVolume(int volume) {
    final ReaderGalleryVolumeSwitch? volumes = widget.volumeSwitch;
    if (volumes == null || volume == _viewedVolume) return;
    final int seq = ++_volumeLoadSeq;
    // 宽高比按卷探：旧表清掉，旧探测结果按 seq 作废（同名文件在另一卷可能
    // 是另一张图）。
    _aspectProbeSeq++;
    _autoScrolledTo = null;
    setState(() {
      _viewedVolume = volume;
      _sibling = null;
      _siblingError = null;
      _focusedSrc = null;
      _viewerIndex = null;
      _sizes = const <String, ImagePixelSize>{};
    });
    if (volume == volumes.currentIndex) {
      _probeAspects();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _autoScrolledTo = _scrollToCurrentPosition(animate: false);
        }
      });
      return;
    }
    unawaited(
      volumes
          .imagesOf(volume)
          .then<void>(
            (ReaderGalleryVolumeImages data) {
              if (!mounted || seq != _volumeLoadSeq) return;
              setState(() => _sibling = data);
              _probeAspects();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _scrollTo(0, animate: false);
              });
            },
            onError: (Object error) {
              if (!mounted || seq != _volumeLoadSeq) return;
              setState(() => _siblingError = error);
            },
          ),
    );
  }

  // ── 动作 ─────────────────────────────────────────────────────────────

  void _reveal(EpubImageRef ref) {
    final String key = ref.revealKey;
    setState(() {
      _relockedHere.remove(key);
      _revealedHere.add(key);
    });
    widget.onRevealImage?.call(key);
  }

  /// 「恢复遮罩」：撤销这张图的揭开状态，卡片重新盖回模糊层。
  void _relock(EpubImageRef ref) {
    final String key = ref.revealKey;
    setState(() {
      _revealedHere.remove(key);
      _relockedHere.add(key);
    });
    widget.onUnrevealImage?.call(key);
    // 正在看的就是这张、或过滤在「已解锁」时，撤销后它不再属于已解锁列表，
    // 查看器的下标会指向另一张图。直接关掉，不让它悄悄跳到隔壁那张。
    if (_viewerIndex != null) _closeViewer();
  }

  /// 这张图能否「恢复遮罩」：撤销揭开后确实会重新遮住才给这个动作。总开关关着
  /// 又已经读到的图，撤销只是删一条不起作用的记录，菜单里放一个点了没有任何可见
  /// 效果的项比不放更糟。
  bool _canRelock(EpubImageRef ref) =>
      !_peekingSibling &&
      (widget.blurImages || _unreadAhead(ref)) &&
      !_isLocked(ref);

  void _activate(EpubImageRef ref) {
    setState(() => _focusedSrc = ref.src);
    if (_isLocked(ref)) {
      unawaited(_showLockedDialog(ref));
      return;
    }
    _openViewer(ref);
  }

  Future<void> _showLockedDialog(EpubImageRef ref) async {
    final _LockedAction? action = await showAppDialog<_LockedAction>(
      context: context,
      builder: (BuildContext dialogContext) =>
          _LockedIllustrationDialog(hint: _lockedHint(ref)),
    );
    _restoreGridFocus();
    if (!mounted || action == null) return;
    switch (action) {
      case _LockedAction.backToLastSeen:
        _backToLastSeen();
      case _LockedAction.revealAnyway:
        _reveal(ref);
    }
  }

  /// 卡片的动作菜单：跳到正文对应位置，外加这张图当前那一个方向的遮罩动作——锁着
  /// 给「仍要查看」，已揭开且撤销后会重新遮住的给「恢复遮罩」。
  ///
  /// 网格里点一下的语义是「看这张图」，跳转与遮罩开关都不该抢那一下；反过来，跳转
  /// 此前只在全屏查看器的顶栏有，锁着的图根本进不去查看器，于是那些图没有任何跳转
  /// 入口——菜单挂在卡片上正是为了补上这一半。
  ///
  /// 容器交给 [showFushiActionMenu]：桌面右键在指针处弹统一右键菜单，长按 / 菜单键 /
  /// 手柄走面板。此前右键也弹屏幕居中的面板，与查看器里、书里的右键菜单长得不一样
  /// （反馈 FE1HAf43Nb）。
  Future<void> _showCardMenu(EpubImageRef ref) async {
    setState(() => _focusedSrc = ref.src);
    final bool locked = _isLocked(ref);
    // 已解锁的图才给「保存图片」：遮罩中的图存出去等于绕过防剧透。
    final File? saveFile = locked ? null : _fileFor(ref);
    FushiMenuAction<VoidCallback> action(
      String id,
      IconData icon,
      String label,
      VoidCallback run,
    ) => FushiMenuAction<VoidCallback>(
      key: ValueKey<String>('fushi_gallery_menu_$id'),
      value: run,
      icon: icon,
      label: label,
    );
    final VoidCallback? picked = await showFushiActionMenu<VoidCallback>(
      context: context,
      title: _sectionLabelOf(ref),
      subtitle: locked ? _lockedHint(ref) : null,
      leadingIcon: Icons.image_outlined,
      actions: <FushiMenuAction<VoidCallback>>[
        action(
          'jump',
          Icons.my_location_outlined,
          t.reader_gallery_jump,
          () => _jumpTo(ref),
        ),
        if (locked)
          action(
            'reveal',
            Icons.visibility_outlined,
            t.reader_gallery_locked_reveal,
            () => _reveal(ref),
          ),
        if (saveFile != null)
          action(
            'save',
            FushiIcons.download,
            t.reader_image_save,
            () =>
                unawaited(runImageAction(context, ImageAction.save, saveFile)),
          ),
        if (_canRelock(ref))
          action(
            'relock',
            Icons.visibility_off_outlined,
            t.reader_gallery_relock,
            () => _relock(ref),
          ),
      ],
    );
    picked?.call();
    // 菜单 / 弹窗吃掉焦点后必须还回来：不还，用键盘或手柄选完一项，网格的方向键
    // 就再也不响应了（焦点停在已经销毁的 sheet 子树上），表现是「菜单用一次，
    // 键盘导航就废了」。指针用户看不见这个坑，正因为如此它更容易漏。
    _restoreGridFocus();
  }

  /// 把焦点还给网格（菜单 / 弹窗关闭后调）。
  void _restoreGridFocus() {
    if (!mounted) return;
    _focusNode.requestFocus();
  }

  String _lockedHint(EpubImageRef ref) => _unreadAhead(ref)
      ? t.reader_gallery_locked_unlock_hint(chapter: _sectionLabelOf(ref))
      : t.reader_gallery_locked_blur_hint;

  /// 「跳到此插图」：兄弟卷 = 切书 + 跳章（带卷号），当前卷走页面自己的回调。
  void _jumpTo(EpubImageRef ref) {
    if (_peekingSibling) {
      widget.volumeSwitch!.onJumpTo(_viewedVolume, ref);
      return;
    }
    widget.onJumpTo(ref);
  }

  /// 交给既有缩放查看器：兄弟卷要带该卷的文件（页面层用它开查看器），文件解析
  /// 不到就没有可看的东西。
  void _openImage(EpubImageRef ref) {
    if (_peekingSibling) {
      final File? file = _fileFor(ref);
      if (file != null) {
        widget.volumeSwitch!.onOpenImage(_viewedVolume, ref, file);
      }
      return;
    }
    widget.onOpenImage(ref);
  }

  void _openViewer(EpubImageRef ref) {
    final int index = _unlocked.indexOf(ref);
    if (index < 0) return;
    _replaceViewerPages(PageController(initialPage: index));
    setState(() {
      _viewerIndex = index;
      _viewerHover = false;
    });
    // 网格层随查看器打开退出焦点树（见 build 里的 ExcludeFocus）；焦点若在某张卡上
    // （方向键 / 手柄走过去再确认），显式交回页面根节点，查看器的方向键 / Esc 由它接。
    _focusNode.requestFocus();
    _precacheNeighbours(index);
  }

  void _closeViewer() {
    setState(() => _viewerIndex = null);
    _replaceViewerPages(null);
  }

  /// 换掉横滑分页控制器：旧的那个可能还挂在本帧要卸载的 PageView 上，帧末再释放。
  void _replaceViewerPages(PageController? next) {
    final PageController? old = _viewerPages;
    _viewerPages = next;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _viewerStep(int delta) {
    final int? current = _viewerIndex;
    if (current == null) return;
    final List<EpubImageRef> unlocked = _unlocked;
    final int next = (current + delta).clamp(0, unlocked.length - 1);
    if (next == current) return;
    _showViewerPage(next);
    // 触屏形态下页面跟着滑过去（键盘 / 手柄在触屏设备上也走这里）。
    final PageController? pages = _viewerPages;
    if (pages != null && pages.hasClients) {
      unawaited(
        pages.animateToPage(
          next,
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
        ),
      );
    }
  }

  /// 查看器落到第 [index] 张（键盘切图与触屏横滑共用）。
  void _showViewerPage(int index) {
    if (_viewerZoomed) setState(() => _viewerZoomed = false);
    if (_viewerIndex == index) return;
    final List<EpubImageRef> unlocked = _unlocked;
    if (index < 0 || index >= unlocked.length) return;
    setState(() {
      _viewerIndex = index;
      _focusedSrc = unlocked[index].src;
    });
    _precacheNeighbours(index);
  }

  /// 预解码相邻两张（前 / 后），箭头 / 滚轮连续切图时不闪白。
  void _precacheNeighbours(int index) {
    final List<EpubImageRef> unlocked = _unlocked;
    for (final int i in <int>[index - 1, index + 1]) {
      if (i < 0 || i >= unlocked.length) continue;
      final File? file = _fileFor(unlocked[i]);
      if (file == null) continue;
      // BUG-2496：precacheImage 不传 onError 时解码失败会自己
      // FlutterError.reportError（silent）——前后两张相邻图同帧预热正是错误日志里
      // 「两条同毫秒 Invalid image data」的形状。这里接住只留诊断痕迹。
      unawaited(
        precacheImage(
          FileImage(file),
          context,
          onError: (Object error, StackTrace? _) {
            ErrorLogService.instance.logDiagnostic(
              'ReaderGalleryPage.precache.coverDecode',
              '${file.path}: $error',
            );
          },
        ),
      );
    }
  }

  // ── 键盘 / 滚轮 ─────────────────────────────────────────────────────

  /// 网格内移动焦点：←/→ 沿阅读顺序 ±1；↑/↓ 落到相邻行里离当前列最近的那张
  /// （横版图占两列、行末可能留空，按槽位几何找而不是 ±列数），越过节边界时
  /// 落到相邻节的末行 / 首行。
  void _moveFocus(int dx, int dy) {
    final _GalleryLayout? layout = _layout;
    final List<EpubImageRef> visible = _visible;
    if (layout == null || visible.isEmpty) return;
    final int current = visible.indexWhere(
      (EpubImageRef r) => r.src == _focusedSrc,
    );
    int next;
    if (current < 0) {
      next = 0;
    } else if (dx != 0) {
      next = (current + dx).clamp(0, visible.length - 1);
    } else {
      next = _verticalNeighbour(layout, current, dy);
    }
    final EpubImageRef target = visible[next];
    setState(() => _focusedSrc = target.src);
    _ensureCardVisible(target);
  }

  int _verticalNeighbour(_GalleryLayout layout, int flatIndex, int dy) {
    final List<_GallerySection> sections = layout.sections;
    int base = 0;
    for (int s = 0; s < sections.length; s++) {
      final int len = sections[s].images.length;
      if (flatIndex >= base + len) {
        base += len;
        continue;
      }
      final _GallerySection section = sections[s];
      final _CardSlot slot = section.slots[flatIndex - base];
      final int targetRow = slot.row + dy;
      if (targetRow >= 0 && targetRow < section.rows) {
        return base + section.nearestInRow(targetRow, slot.column);
      }
      if (dy < 0) {
        if (s == 0) return flatIndex;
        final _GallerySection prev = sections[s - 1];
        return base -
            prev.images.length +
            prev.nearestInRow(prev.rows - 1, slot.column);
      }
      if (s == sections.length - 1) return flatIndex;
      return base + len + sections[s + 1].nearestInRow(0, slot.column);
    }
    return flatIndex;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (_viewerIndex != null) return _onViewerKey(key);
    if (key == LogicalKeyboardKey.arrowLeft) {
      _moveFocus(-1, 0);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _moveFocus(1, 0);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _moveFocus(0, -1);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _moveFocus(0, 1);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final EpubImageRef? focused = _focusedRef();
      if (focused != null) _activate(focused);
    } else if (_isContextMenuKey(event)) {
      // 卡片菜单的键盘入口。指针那侧是长按 / 右键，键盘与手柄用户此前够不着菜单里
      // 的跳转与恢复遮罩——而插图册整页本来就是方向键 + Enter 驱动的，只有这一处
      // 动作没有键位，等于对不用指针的人不存在。菜单键 / Shift+F10 是两个平台通行
      // 的「唤出上下文菜单」键位，不与页内既有键冲突。
      final EpubImageRef? focused = _focusedRef();
      if (focused != null) unawaited(_showCardMenu(focused));
    } else if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// 「唤出上下文菜单」的键位：菜单键，或 Windows 通行的 Shift+F10。
  static bool _isContextMenuKey(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.contextMenu) return true;
    return event.logicalKey == LogicalKeyboardKey.f10 &&
        HardwareKeyboard.instance.isShiftPressed;
  }

  KeyEventResult _onViewerKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowLeft) {
      _viewerStep(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _viewerStep(1);
    } else if (key == LogicalKeyboardKey.home) {
      _viewerStep(-_unlocked.length);
    } else if (key == LogicalKeyboardKey.end) {
      _viewerStep(_unlocked.length);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final EpubImageRef? current = _viewerRef();
      if (current != null) _openImage(current);
    } else if (key == LogicalKeyboardKey.escape) {
      _closeViewer();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  EpubImageRef? _focusedRef() {
    for (final EpubImageRef ref in _visible) {
      if (ref.src == _focusedSrc) return ref;
    }
    return null;
  }

  EpubImageRef? _viewerRef() {
    final int? index = _viewerIndex;
    if (index == null) return null;
    final List<EpubImageRef> unlocked = _unlocked;
    if (index < 0 || index >= unlocked.length) return null;
    return unlocked[index];
  }

  /// 查看器里鼠标滚轮：向下 / 向右 = 下一张。
  void _onViewerPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final double delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (delta == 0) return;
    _viewerStep(delta > 0 ? 1 : -1);
  }

  // ── 构建 ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<EpubImageRef> unlocked = _unlocked;
    final EpubImageRef? viewerRef = _viewerRef();
    return Scaffold(
      backgroundColor: fushiPageBackgroundColor(context),
      body: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          children: <Widget>[
            // 画廊是从阅读器 push 出去的全页路由，没有 AppBar 也没有
            // FushiPageScaffold —— 裸 Scaffold 的 body 不会自己让开系统 inset，
            // 于是 iOS 上顶栏（过滤 / 定位 / 关闭）整条压在状态栏与灵动岛底下，
            // 点不到。顶 / 左 / 右交给 SafeArea，底部沿用页面通行的
            // [withBottomSafeInset]（网格自己补），不在这里吃掉一整条。
            // 查看器开着时它整页盖在网格上，网格这一层必须退出焦点树：方向导航引擎
            // 在当前焦点作用域的**所有**可聚焦叶子上做几何选择（focus-ownership.md
            // 「方向导航引擎的候选集」），被盖住的卡片仍会被走到，焦点框画在查看器
            // 右侧的空白处——「虚空焦点」（反馈 8igm9GDbRo）。查看器的键（方向 / Esc）
            // 由外层 [_focusNode] 接，不在这一层里。
            ExcludeFocus(
              excluding: viewerRef != null,
              child: SafeArea(
                bottom: false,
                child: Column(
                  children: <Widget>[
                    _buildHeader(tokens, unlocked.length),
                    if (widget.volumeSwitch != null) _buildVolumeChips(),
                    Expanded(child: _buildBody(tokens)),
                  ],
                ),
              ),
            ),
            if (viewerRef != null)
              Positioned.fill(
                child: _buildViewer(tokens, viewerRef, unlocked.length),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(FushiDesignTokens tokens, int unlockedCount) {
    final ThemeData theme = Theme.of(context);
    // 兄弟卷全视为已解锁、也没有当前阅读位置：过滤与定位两个控件对它无意义。
    final bool showControls = _images.isNotEmpty && !_peekingSibling;
    // 标题与计数上下叠放，横向只占两者中较宽的一个：同一行里还要放过滤分段
    // 按钮和两个图标按钮，并排时 iPhone 竖屏（390pt）上计数被挤成 0 宽、
    // 英文等长文案整行溢出。
    final Widget titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          t.reader_gallery_title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        Text(
          t.reader_gallery_unlocked_count(
            unlocked: unlockedCount,
            total: _images.length,
          ),
          key: const ValueKey<String>('fushi_gallery_count'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tokens.type.metadata,
        ),
      ],
    );
    final Widget filter = FushiSegmentedButton<bool>(
      key: const ValueKey<String>('fushi_gallery_filter'),
      segments: <ButtonSegment<bool>>[
        ButtonSegment<bool>(
          value: true,
          label: Text(t.reader_gallery_filter_unlocked),
        ),
        ButtonSegment<bool>(
          value: false,
          label: Text(t.reader_gallery_filter_all),
        ),
      ],
      selected: <bool>{_unlockedOnly},
      onSelectionChanged: (Set<bool> selection) {
        setState(() => _unlockedOnly = selection.single);
      },
    );
    final List<Widget> actions = <Widget>[
      // 没有阅读位置（书架端打开没读过的书）就没有可定位的地方。
      if (showControls && _hasReadingPosition)
        FushiIconButtonControl(
          key: const ValueKey<String>('fushi_gallery_position'),
          tooltip: t.reader_gallery_position_jump,
          icon: const FushiIcon(Icons.my_location_outlined),
          onPressed: () => _scrollToCurrentPosition(animate: true),
        ),
      Semantics(
        identifier: 'fushi.reader.gallery.close',
        child: FushiIconButtonControl(
          key: const ValueKey<String>('fushi_gallery_close'),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const FushiIcon(Icons.close),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 窄窗（手机竖屏 / 桌面窄窗，Material compact 宽度档）把过滤按钮挪到
        // 第二行：一行放不下标题、计数、分段按钮和两个图标按钮。
        final bool inlineFilter =
            constraints.maxWidth >= _kHeaderInlineFilterMinWidth;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(child: titleBlock),
                  if (showControls && inlineFilter) ...<Widget>[
                    filter,
                    const SizedBox(width: 8),
                  ],
                  ...actions,
                ],
              ),
              if (showControls && !inlineFilter)
                Padding(
                  padding: const EdgeInsets.only(top: 8, right: 12),
                  child: filter,
                ),
            ],
          ),
        );
      },
    );
  }

  /// 卷 chip 行（BUG-2521）：当前卷带书图标；点别的卷只换网格内容，不切书。
  Widget _buildVolumeChips() {
    final ReaderGalleryVolumeSwitch volumes = widget.volumeSwitch!;
    return SizedBox(
      height: 44,
      child: HorizontalDragScrollable(
        child: ListView.separated(
          key: const ValueKey<String>('reader-gallery-volume-chips'),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
          itemCount: volumes.labels.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (BuildContext context, int i) => FushiChoiceChip(
            key: ValueKey<String>('reader-gallery-volume-chip-$i'),
            label: Text(
              volumes.labels[i],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            avatar: i == volumes.currentIndex
                ? const FushiIcon(Icons.menu_book_outlined, size: 16)
                : null,
            selected: i == _viewedVolume,
            onSelected: (bool _) => _selectVolume(i),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(FushiDesignTokens tokens) {
    final ThemeData theme = Theme.of(context);
    // 兄弟卷装载中转圈、失败提示；真无图沿用原文案。
    if (_peekingSibling && _siblingError != null) {
      _layout = null;
      return Center(
        child: Text(
          t.reader_volume_peek_failed,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      );
    }
    if (_peekingSibling && _sibling == null) {
      _layout = null;
      return const FushiLoadingView();
    }
    if (_images.isEmpty) {
      _layout = null;
      return Center(
        child: Text(t.reader_gallery_empty, style: theme.textTheme.bodyLarge),
      );
    }
    final List<EpubImageRef> visible = _visible;
    if (visible.isEmpty) {
      _layout = null;
      return Center(
        child: Text(
          t.reader_gallery_unlocked_empty,
          style: theme.textTheme.bodyLarge,
        ),
      );
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final _GalleryLayout layout = _GalleryLayout(
          gridWidth: math.max(1, constraints.maxWidth - _kPagePadding * 2),
          groups: _groupsOf(visible),
          isCurrent: _hasReadingPosition ? _isCurrentGroup : null,
          isAhead: _isAheadGroup,
          spanOf: _spanOf,
        );
        _layout = layout;
        return FushiScrollbar(
          controller: _scrollController,
          thumbVisibility: null,
          child: CustomScrollView(
            controller: _scrollController,
            slivers: <Widget>[
              const SliverToBoxAdapter(child: SizedBox(height: _kTopPadding)),
              for (int s = 0; s < layout.sections.length; s++) ...<Widget>[
                if (layout.markerSectionIndex == s)
                  _buildPositionMarker(tokens),
                _buildSectionHeader(tokens, layout.sections[s]),
                _buildSectionGrid(tokens, layout, layout.sections[s]),
                const SliverToBoxAdapter(child: SizedBox(height: _kSectionGap)),
              ],
              if (layout.markerSectionIndex == layout.sections.length)
                _buildPositionMarker(tokens),
              // 末行卡片自己让开 home indicator / 手势条（与书架端插图库
              // BUG-2440 同一口径：viewport 不扣安全区，内容 padding 补）。
              SliverToBoxAdapter(
                child: SizedBox(height: bottomSafeInsetOf(context)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPositionMarker(FushiDesignTokens tokens) {
    return SliverToBoxAdapter(
      child: SizedBox(
        height: _kMarkerHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _kPagePadding),
          child: Row(
            children: <Widget>[
              Flexible(child: _PositionBadge(tokens: tokens)),
              const SizedBox(width: 8),
              Expanded(
                child: FushiDividerControl(
                  color: tokens.surfaces.primary,
                  thickness: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(
    FushiDesignTokens tokens,
    _GallerySection section,
  ) {
    final ThemeData theme = Theme.of(context);
    final bool current = section.current;
    final int? tocEntry = section.tocEntry;
    return SliverToBoxAdapter(
      key: ValueKey<String>(
        tocEntry != null
            ? 'fushi_gallery_section_toc_$tocEntry'
            : 'fushi_gallery_section_${section.chapterIndex}',
      ),
      child: SizedBox(
        height: _kSectionHeaderHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _kPagePadding),
          child: Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  _labelFor(tocEntry, section.chapterIndex).toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 1.2,
                    color: current
                        ? tokens.surfaces.primary
                        : tokens.surfaces.onVariant,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FushiDividerControl(
                  color: current
                      ? tokens.surfaces.primary
                      : tokens.surfaces.outline,
                  thickness: 1,
                ),
              ),
              if (current) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(child: _PositionBadge(tokens: tokens)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionGrid(
    FushiDesignTokens tokens,
    _GalleryLayout layout,
    _GallerySection section,
  ) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _kPagePadding),
      sliver: SliverGrid(
        // 横版图占两列（BUG-2589）：槽位由 _GalleryLayout 装填，网格照着画。
        gridDelegate: _SlotGridDelegate(layout: layout, section: section),
        delegate: SliverChildBuilderDelegate(
          (BuildContext context, int index) =>
              _buildCard(tokens, section.images[index]),
          childCount: section.images.length,
        ),
      ),
    );
  }

  Widget _buildCard(FushiDesignTokens tokens, EpubImageRef ref) {
    final bool locked = _isLocked(ref);
    final Widget thumbnail = _thumbnail(tokens, ref);
    final Widget card = _GalleryCard(
      key: ValueKey<String>('fushi_gallery_card_${ref.src}'),
      tokens: tokens,
      focused: ref.src == _focusedSrc,
      onTap: () => _activate(ref),
      onLongPress: () => unawaited(_showCardMenu(ref)),
      // 锁着的卡是这张图本身的高斯模糊，不是一张写着「尚未读到」的纸：糊图既遮住了
      // 内容，又让人一眼看出这一格确实有张画、大致是什么色调，属于「还没读到」的
      // 正确观感。解锁条件那句话挪进点击后的弹窗与本菜单里，信息一点没少。
      child: locked
          ? maskedIllustrationCover(context, thumbnail, iconSize: 32)
          : thumbnail,
    );
    return ContextMenuTrigger(
      onInvoke: contextMenuInvoker(() => unawaited(_showCardMenu(ref))),
      child: card,
    );
  }

  Widget _thumbnail(FushiDesignTokens tokens, EpubImageRef ref) {
    final File? file = _fileFor(ref);
    final Widget missing = Center(
      child: FushiIcon(
        Icons.broken_image_outlined,
        size: 24,
        color: tokens.surfaces.onVariant,
      ),
    );
    if (file == null) return missing;
    return Image.file(
      file,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      // BUG-2496：坏图解码失败与「文件缺失」同一占位，不再当致命 FlutterError。
      errorBuilder: (_, Object error, __) {
        ErrorLogService.instance.logDiagnostic(
          'ReaderGalleryPage.thumb.coverDecode',
          '${file.path}: $error',
        );
        return missing;
      },
    );
  }

  /// 查看器里的一张图（解码失败退回占位图标）。
  Widget _viewerImage(FushiDesignTokens tokens, EpubImageRef current) {
    final File? file = _fileFor(current);
    final Widget missing = FushiIcon(
      Icons.broken_image_outlined,
      size: 64,
      color: tokens.surfaces.onVariant,
    );
    return file == null
        ? missing
        : Image.file(
            file,
            key: ValueKey<String>('fushi_gallery_stage_${current.src}'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            // BUG-2496：坏图解码失败退回占位图标，不再当致命 FlutterError。
            errorBuilder: (_, Object error, __) {
              ErrorLogService.instance.logDiagnostic(
                'ReaderGalleryPage.stage.coverDecode',
                '${file.path}: $error',
              );
              return missing;
            },
          );
  }

  Widget _buildViewer(
    FushiDesignTokens tokens,
    EpubImageRef current,
    int unlockedCount,
  ) {
    final ThemeData theme = Theme.of(context);
    final int index = _viewerIndex ?? 0;
    final Widget image = _viewerImage(tokens, current);
    // 触屏形态（手机 / 平板）：横滑切图、不画左右按钮；桌面：按钮在图外两侧。
    final TargetPlatform platform = theme.platform;
    final bool touch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return ColoredBox(
      key: const ValueKey<String>('fushi_gallery_viewer'),
      color: tokens.surfaces.page,
      // 查看器是 Positioned.fill 盖在网格之上的第二层整页 UI，外层那个 SafeArea
      // 管不到它；不自己让开的话「跳转 / 关闭」两个按钮在 iOS 上同样点不到。
      child: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
              child: Row(
                children: <Widget>[
                  Text(
                    '${index + 1} / $unlockedCount',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(width: 12),
                  // Expanded 而不是 Flexible + Spacer：后者与 Spacer 平分剩余宽度，
                  // 跳转 / 关闭两个按钮被推到中间偏右，而不是贴右上角（2026-10-09
                  // 反馈截图）。
                  Expanded(
                    child: Text(
                      _sectionLabelOf(current),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.type.metadata,
                    ),
                  ),
                  FushiIconButtonControl(
                    key: const ValueKey<String>('fushi_gallery_jump'),
                    tooltip: t.reader_gallery_jump,
                    icon: const FushiIcon(Icons.my_location_outlined),
                    onPressed: () => _jumpTo(current),
                  ),
                  FushiIconButtonControl(
                    key: const ValueKey<String>('fushi_gallery_viewer_close'),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    icon: const FushiIcon(Icons.close),
                    onPressed: _closeViewer,
                  ),
                ],
              ),
            ),
            Expanded(
              child: touch
                  ? _buildTouchStage(tokens, unlockedCount)
                  : _buildDesktopStage(tokens, image, index, unlockedCount),
            ),
          ],
        ),
      ),
    );
  }

  /// 触屏查看器（手机 / 平板）：图片铺满整个查看区，左右横滑切上一张 / 下一张
  /// （2026-10-09 反馈：移动端不要左右两个按钮，点进来就是大图）。双指缩放与
  /// 横滑同时支持，见 [_ZoomableGalleryImage]。
  Widget _buildTouchStage(FushiDesignTokens tokens, int unlockedCount) {
    final List<EpubImageRef> unlocked = _unlocked;
    return PageView.builder(
      key: const ValueKey<String>('fushi_gallery_viewer_pages'),
      controller: _viewerPages,
      itemCount: unlockedCount,
      // 放大态下单指拖动归 InteractiveViewer 平移，PageView 不参与；拖到图边再
      // 继续拖由 [_ZoomableGalleryImage.onEdgePage] 切图（系统相册手感）。
      physics: _viewerZoomed
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      onPageChanged: _showViewerPage,
      itemBuilder: (BuildContext context, int i) {
        final EpubImageRef ref = unlocked[i];
        return _ZoomableGalleryImage(
          key: ValueKey<String>('fushi_gallery_zoom_${ref.src}'),
          active: i == _viewerIndex,
          onZoomChanged: (bool zoomed) {
            if (i != _viewerIndex || zoomed == _viewerZoomed) return;
            setState(() => _viewerZoomed = zoomed);
          },
          onEdgePage: _viewerStep,
          // 长按 = 全局图片动作面板（保存 / 分享），与阅读器正文同一个。
          onLongPress: () {
            final File? file = _fileFor(ref);
            if (file != null) {
              unawaited(showImageActionsSheet(context, file: file));
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(child: _viewerImage(tokens, ref)),
          ),
        );
      },
    );
  }

  /// 桌面查看器：图片两侧各留一条按钮栏，左右切图按钮放在栏里、**不压在图上**，
  /// 平时隐藏、指针进入查看区才淡入（2026-10-09 反馈）；方向键 / 滚轮照常切图。
  /// 双击交给缩放查看器。
  Widget _buildDesktopStage(
    FushiDesignTokens tokens,
    Widget image,
    int index,
    int unlockedCount,
  ) {
    final Duration fade = fushiMotionDuration(context, FushiMotion.short);
    Widget arrow({
      required bool left,
      required bool enabled,
      required VoidCallback onPressed,
    }) {
      return AnimatedOpacity(
        opacity: _viewerHover ? 1 : 0,
        duration: fade,
        curve: FushiMotion.standard,
        child: IgnorePointer(
          ignoring: !_viewerHover,
          child: _arrowButton(
            tokens,
            icon: left ? Icons.chevron_left : Icons.chevron_right,
            enabled: enabled,
            onPressed: onPressed,
          ),
        ),
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _viewerHover = true),
      onExit: (_) => setState(() => _viewerHover = false),
      child: Listener(
        onPointerSignal: _onViewerPointerSignal,
        child: Row(
          children: <Widget>[
            SizedBox(
              width: _kViewerArrowGutter,
              child: Center(
                child: arrow(
                  left: true,
                  enabled: index > 0,
                  onPressed: () => _viewerStep(-1),
                ),
              ),
            ),
            Expanded(
              child: GestureDetector(
                onDoubleTap: () {
                  final EpubImageRef? current = _viewerRef();
                  if (current != null) _openImage(current);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(child: image),
                ),
              ),
            ),
            SizedBox(
              width: _kViewerArrowGutter,
              child: Center(
                child: arrow(
                  left: false,
                  enabled: index < unlockedCount - 1,
                  onPressed: () => _viewerStep(1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _arrowButton(
    FushiDesignTokens tokens, {
    required IconData icon,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    final Widget button = FushiIconButtonControl(
      icon: FushiIcon(icon),
      iconSize: 24,
      color: tokens.surfaces.onSurface,
      onPressed: enabled ? onPressed : null,
    );
    return FushiSkinSwitch(
      material: (_) => Material(
        color: tokens.surfaces.overlay.withValues(alpha: 0.8),
        shape: const CircleBorder(),
        child: button,
      ),
      // Apple：按钮在图外的留白栏里，用无底字形钮，不垫 MD3 圆底。
      apple: (_) => button,
    );
  }
}

/// 桌面查看器两侧放左右切图按钮的栏宽：按钮在栏里、不压在图上。
const double _kViewerArrowGutter = 72;

/// 触屏查看器的一页：[InteractiveViewer] 双指缩放 / 放大后单指平移，双击在
/// 放大与复原之间切换（以双击点为中心放大到 [_kZoomDoubleTapScale] 倍）。
///
/// 手势冲突不自己识别：未放大时外层 PageView 用 PageScrollPhysics 吃单指横滑
/// （横向拖动识别器的 slop 先于缩放识别器的平移 slop 胜出），双指仍交给
/// InteractiveViewer；放大后宿主把 PageView 换成 NeverScrollableScrollPhysics，
/// 单指拖动全归 InteractiveViewer 平移。平移已贴到左 / 右边、手指还在往外拖，
/// 累计超过 [_kZoomEdgePageDistance] 就回调 [onEdgePage] 切上一张 / 下一张。
class _ZoomableGalleryImage extends StatefulWidget {
  const _ZoomableGalleryImage({
    required this.active,
    required this.onZoomChanged,
    required this.onEdgePage,
    required this.child,
    this.onLongPress,
    super.key,
  });

  /// 是否是当前页；滑走后复原缩放，回来时从全图开始。
  final bool active;
  final ValueChanged<bool> onZoomChanged;
  final ValueChanged<int> onEdgePage;
  final Widget child;

  /// 长按：图片动作面板（保存 / 分享）。
  final VoidCallback? onLongPress;

  @override
  State<_ZoomableGalleryImage> createState() => _ZoomableGalleryImageState();
}

const double _kZoomDoubleTapScale = 2.5;
const double _kZoomEdgePageDistance = 64;

class _ZoomableGalleryImageState extends State<_ZoomableGalleryImage>
    with SingleTickerProviderStateMixin<_ZoomableGalleryImage> {
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoomAnimation = AnimationController(
    vsync: this,
  );
  Animation<Matrix4>? _zoomTween;
  Offset _doubleTapAt = Offset.zero;
  bool _zoomed = false;
  double _edgePull = 0;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransform);
    _zoomAnimation.addListener(() {
      final Animation<Matrix4>? tween = _zoomTween;
      if (tween != null) _transform.value = tween.value;
    });
  }

  @override
  void didUpdateWidget(_ZoomableGalleryImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _zoomAnimation.stop();
      _transform.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _zoomAnimation.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _onTransform() {
    final bool zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed || !mounted) return;
    // panEnabled 跟着放大态切换：未放大时单指不平移，留给外层 PageView 横滑。
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged(zoomed);
  }

  void _animateTo(Matrix4 target) {
    _zoomTween = Matrix4Tween(begin: _transform.value, end: target).animate(
      CurvedAnimation(parent: _zoomAnimation, curve: FushiMotion.standard),
    );
    _zoomAnimation
      ..duration = fushiMotionDuration(context, FushiMotion.medium)
      ..forward(from: 0);
  }

  void _onDoubleTap() {
    if (_zoomed) {
      _animateTo(Matrix4.identity());
      return;
    }
    const double s = _kZoomDoubleTapScale;
    final Offset p = _doubleTapAt;
    _animateTo(
      Matrix4.identity()
        ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1),
    );
  }

  void _onInteractionUpdate(ScaleUpdateDetails details) {
    if (!_zoomed || details.pointerCount != 1) {
      _edgePull = 0;
      return;
    }
    final Size? size = context.size;
    if (size == null) return;
    final Matrix4 m = _transform.value;
    final double scale = m.getMaxScaleOnAxis();
    final double tx = m.getTranslation().x;
    final bool atLeft = tx >= -0.5;
    final bool atRight = tx + size.width * scale <= size.width + 0.5;
    final double dx = details.focalPointDelta.dx;
    if ((dx > 0 && atLeft) || (dx < 0 && atRight)) {
      _edgePull += dx;
    } else {
      _edgePull = 0;
    }
    if (_edgePull.abs() >= _kZoomEdgePageDistance) {
      final int direction = _edgePull > 0 ? -1 : 1;
      _edgePull = 0;
      widget.onEdgePage(direction);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (TapDownDetails d) => _doubleTapAt = d.localPosition,
      onDoubleTap: _onDoubleTap,
      onLongPress: widget.onLongPress,
      child: InteractiveViewer(
        transformationController: _transform,
        maxScale: 5,
        panEnabled: _zoomed,
        onInteractionStart: (_) => _edgePull = 0,
        onInteractionUpdate: _onInteractionUpdate,
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

/// 「当前阅读位置」徽标：竖线 + 小号标签。节头里当前章带它；当前章没插图时
/// 它独占一条标记行插在前后章之间。
class _PositionBadge extends StatelessWidget {
  const _PositionBadge({required this.tokens});

  final FushiDesignTokens tokens;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 2,
          height: 14,
          decoration: ShapeDecoration(
            color: tokens.surfaces.primary,
            shape: const StadiumBorder(),
          ),
        ),
        const SizedBox(width: 6),
        // 节头行里与章名、分隔线共用一行：窄屏 / 长章名时省略而不是溢出。
        Flexible(
          child: Text(
            t.reader_gallery_position_current,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: tokens.surfaces.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// 网格卡片外壳（M3E 填充卡）：小件 12 圆角、无可见描边（1px 透明边保几何），
/// 键盘焦点用 2px 主色描边；按下轻微下沉（[FushiPressScale]）。
class _GalleryCard extends StatelessWidget {
  const _GalleryCard({
    super.key,
    required this.tokens,
    required this.focused,
    required this.onTap,
    required this.onLongPress,
    required this.child,
  });

  final FushiDesignTokens tokens;
  final bool focused;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const BorderRadius radius = FushiM3eShape.smallRadius;
    // 墨水屏：填充塌缩成页面底，未聚焦的卡仍需实描边才看得出边界。
    final bool eink = isEinkTheme(context);
    return FushiPressScale(
      child: AnimatedContainer(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        decoration: ShapeDecoration(
          color: tokens.surfaces.card,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: focused
                  ? tokens.surfaces.primary
                  : (eink ? tokens.surfaces.outline : Colors.transparent),
              width: focused ? 2 : 1,
            ),
          ),
        ),
        child: FushiSkinSwitch(
          material: (BuildContext context) => Material(
            type: MaterialType.transparency,
            shape: const RoundedRectangleBorder(borderRadius: radius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              onLongPress: onLongPress,
              borderRadius: radius,
              overlayColor: eink
                  ? null
                  : fushiMd3ContentStateLayer(Theme.of(context).colorScheme),
              child: child,
            ),
          ),
          apple: (_) => FushiAppleRow(
            onTap: onTap,
            onLongPress: onLongPress,
            borderRadius: radius,
            child: ClipRRect(borderRadius: radius, child: child),
          ),
        ),
      ),
    );
  }
}

/// 点锁着的卡弹出的两个动作：「回到最近已看」/「仍要查看」。
class _LockedIllustrationDialog extends StatelessWidget {
  const _LockedIllustrationDialog({required this.hint});

  final String hint;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 360,
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIcon(
            Icons.auto_stories_outlined,
            size: 40,
            color: tokens.surfaces.onVariant,
          ),
          const SizedBox(height: 16),
          Text(
            t.reader_gallery_locked_title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.surfaces.onVariant,
            ),
          ),
          const SizedBox(height: 24),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FushiTextButton(
                key: const ValueKey<String>('fushi_gallery_locked_reveal'),
                onPressed: () =>
                    Navigator.of(context).pop(_LockedAction.revealAnyway),
                child: Text(t.reader_gallery_locked_reveal),
              ),
              FushiFilledButton.tonal(
                key: const ValueKey<String>('fushi_gallery_locked_back'),
                onPressed: () =>
                    Navigator.of(context).pop(_LockedAction.backToLastSeen),
                child: Text(t.reader_gallery_locked_back),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
