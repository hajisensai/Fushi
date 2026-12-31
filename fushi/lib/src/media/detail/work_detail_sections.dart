/// 作品详情页三域（小说 / 漫画 / 视频）共用的条目区与右栏区块：平铺章节行、懒建列表
/// 与跳转、区块标题、资料、下载范围、正在下载。版式由 `BookDetailLayout` 摆。
///
/// 内容层，与设计系统无关：只用主题色与公共组件，按钮 / 筛选片 / 进度条由公共组件自己
/// 分外观；行是平铺文字 + 细分隔线，三种外观同一份。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderSliverMultiBoxAdaptor;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show fushiPageBackgroundColor;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_anchored_sliver_list.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 条目区窄于它时，行尾的状态文字挪到标题下面、标题行的排序钮只留图标。
const double kWorkItemsNarrowWidth = 520;

/// 右栏叠在列表下面时，收起态最多摆几条。
const int kWorkItemsCollapsedCount = 12;

/// 条目的说法：同是「第 N 条」，小说是章、漫画是话、视频是集；读和看也不同。
enum WorkItemKind {
  novel,
  manga,
  video;

  /// 主按钮 / 悬浮按钮：「接着读第 5 章」。
  String continueLabel(Object n) => switch (this) {
    novel => t.online_work_continue_novel(n: n),
    manga => t.online_work_continue_manga(n: n),
    video => t.online_work_continue_video(n: n),
  };

  /// 「677 章」。
  String countLabel(int n) => switch (this) {
    novel => t.online_work_count_novel(n: n),
    manga => t.online_work_count_manga(n: n),
    video => t.online_work_count_video(n: n),
  };

  /// 标题旁的小结：「677 章，读到第 5 章」；[at] 为 null 时只写总数。
  String summary(int count, {Object? at}) => at == null
      ? countLabel(count)
      : switch (this) {
          novel => t.online_work_progress_novel(count: count, at: at),
          manga => t.online_work_progress_manga(count: count, at: at),
          video => t.online_work_progress_video(count: count, at: at),
        };

  /// 「读过」/「看过」。
  String get doneLabel => switch (this) {
    novel => t.online_work_read_novel,
    manga => t.online_work_read_manga,
    video => t.online_work_read_video,
  };

  String showAllLabel(int n) => switch (this) {
    novel => t.online_work_show_all_novel(n: n),
    manga => t.online_work_show_all_manga(n: n),
    video => t.online_work_show_all_video(n: n),
  };
}

/// 源给的话数 / 集数写成序号：整数不带小数点；没给（扩展用 -1 / 0 表示未知）为 null。
String? workItemNumber(double? number) {
  if (number == null || number < 0) return null;
  return number == number.truncateToDouble() ? '${number.toInt()}' : '$number';
}

/// 主按钮与悬浮按钮的文案：没开始 =「开始阅读 / 开始观看」，开始了 =「接着读第 N 章」；
/// 说不出第几条（[at] 为 null）时带上那一条的名字。
String workResumeLabel(
  WorkItemKind kind, {
  required bool started,
  required String itemLabel,
  Object? at,
}) => started && at != null
    ? kind.continueLabel(at)
    : MediaDetailResumeFab.labelFor(
        watching: kind == WorkItemKind.video,
        started: started,
        itemLabel: started ? itemLabel : '',
      );

/// 扩展源的连载状态（`SManga.status` / `SAnime.status` 同一套取值）→ 显示文案；0 = 未知，
/// 不显示。
String? extensionWorkStatusLabel(int? status) => switch (status) {
  1 => t.novel_status_ongoing,
  2 => t.novel_status_completed,
  3 => t.novel_status_licensed,
  4 => t.novel_status_publishing_finished,
  5 => t.novel_status_cancelled,
  6 => t.novel_status_on_hiatus,
  _ => null,
};

/// 把源给的「类型」字段拆成标签：扩展 / 插件多半给逗号分隔的一串。
List<String> splitOnlineWorkGenres(String? raw) => <String>[
  for (final String part in (raw ?? '').split(RegExp(r'[,，、]')))
    if (part.trim().isNotEmpty) part.trim(),
];

// ---------------------------------------------------------------------------
// 页面外壳
// ---------------------------------------------------------------------------

/// 作品详情页的外壳：重设计外壳是「按封面换色 + 裸图标页头」，墨水屏是带页头的普通
/// 页面（标题等正文里的大标题滚出视口再淡入）。正文都铺到页头底下。
class WorkDetailScaffold extends StatelessWidget {
  const WorkDetailScaffold({
    required this.title,
    required this.coverImage,
    required this.child,
    super.key,
    this.subtitle,
    this.bottomNavigationBar,
  });

  final String title;
  final String? subtitle;
  final ImageProvider? coverImage;
  final Widget? bottomNavigationBar;
  final Widget child;

  @override
  Widget build(BuildContext context) => shellRedesignActive(context)
      ? Scaffold(
          backgroundColor: fushiPageBackgroundColor(context),
          bottomNavigationBar: bottomNavigationBar,
          body: MediaPosterDetailTheme(
            image: coverImage,
            fallbackKey: title,
            child: MediaPosterDetailChrome(
              title: title,
              ownPrimaryScroll: true,
              child: child,
            ),
          ),
        )
      : FushiPageScaffold(
          revealTitleAfterScroll: kMediaDetailTitleRevealOffset,
          title: title,
          subtitle: subtitle,
          bottomNavigationBar: bottomNavigationBar,
          body: child,
        );
}

/// 封面字节到手了：由自己取图的封面组件（扩展源封面要带鉴权头，拿不到现成的
/// [ImageProvider]）发出，[WorkCoverImageBuilder] 接住。
class WorkCoverLoaded extends Notification {
  const WorkCoverLoaded(this.image);

  final ImageProvider image;
}

/// 接住子树里封面组件取到的图，交给 [builder] 取色、量宽高比；还没到手为 null。
class WorkCoverImageBuilder extends StatefulWidget {
  const WorkCoverImageBuilder({required this.builder, super.key});

  final Widget Function(BuildContext context, ImageProvider? image) builder;

  @override
  State<WorkCoverImageBuilder> createState() => _WorkCoverImageBuilderState();
}

class _WorkCoverImageBuilderState extends State<WorkCoverImageBuilder> {
  ImageProvider? _image;

  @override
  Widget build(BuildContext context) => NotificationListener<WorkCoverLoaded>(
    onNotification: (WorkCoverLoaded loaded) {
      if (loaded.image != _image) setState(() => _image = loaded.image);
      return true;
    },
    child: Builder(
      builder: (BuildContext context) => widget.builder(context, _image),
    ),
  );
}

// ---------------------------------------------------------------------------
// 条目区
// ---------------------------------------------------------------------------

/// 条目区标题：「章节  677 章，读到第 5 章」，右侧是排序 / 跳转等入口。
class WorkItemsHeader extends StatelessWidget {
  const WorkItemsHeader({
    required this.title,
    super.key,
    this.summary,
    this.newestFirst,
    this.onSortToggled,
    this.sortKey,
    this.onJumpToCurrent,
    this.jumpToCurrentKey,
    this.trailing = const <Widget>[],
  });

  final String title;
  final String? summary;

  /// 当前方向；[onSortToggled] 为 null 时不出排序钮。
  final bool? newestFirst;
  final VoidCallback? onSortToggled;
  final Key? sortKey;

  /// null = 没有当前条，不出。
  final VoidCallback? onJumpToCurrent;
  final Key? jumpToCurrentKey;

  /// 其余入口，排在跳转与排序之间。
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final String? summary = this.summary;
    final String sortLabel = newestFirst ?? true
        ? t.online_work_sort_newest
        : t.online_work_sort_oldest;
    return Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final bool narrow = box.maxWidth < kWorkItemsNarrowWidth;
            return Row(
              children: <Widget>[
                Expanded(
                  child: Wrap(
                    spacing: 14,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          style: type.titleLarge.copyWith(
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                      if (summary != null)
                        Text(
                          summary,
                          style: type.bodyMedium.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onJumpToCurrent != null)
                  FushiIconButtonControl(
                    key: jumpToCurrentKey,
                    tooltip: t.online_work_jump_current,
                    onPressed: onJumpToCurrent,
                    icon: const FushiIcon(FushiIcons.myLocation),
                  ),
                ...trailing,
                if (onSortToggled != null)
                  narrow
                      ? FushiIconButtonControl(
                          key: sortKey,
                          tooltip: sortLabel,
                          onPressed: onSortToggled,
                          icon: const FushiIcon(FushiIcons.swapVert),
                        )
                      : FushiTextButton.icon(
                          key: sortKey,
                          onPressed: onSortToggled,
                          icon: const FushiIcon(FushiIcons.swapVert),
                          label: Text(sortLabel),
                        ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 行尾的下载钮。[onPressed] 为 null = 画出来但不可点（此刻还不能下）。
@immutable
class WorkItemDownload {
  const WorkItemDownload({
    required this.tooltip,
    required this.onPressed,
    this.key,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final Key? key;
}

/// 一章 / 一话 / 一集：序号、标题、状态文字、下载状态，底部一条细分隔线。
///
/// - [current]：读 / 看到的那一条，序号、标题、状态用强调色加粗；
/// - [completed]：读过的整行文字降透明度（状态图标不降，保持可读）；
/// - [selected] 非 null = 多选态，序号位换成勾选标记，行尾动作让位；
/// - 放得下时 [status] 在行尾，窄屏与 [details] 合成标题下面一行。
class WorkItemRow extends StatelessWidget {
  const WorkItemRow({
    required this.title,
    super.key,
    this.number,
    this.status,
    this.details = const <String>[],
    this.detailMaxLines = 2,
    this.current = false,
    this.completed = false,
    this.downloadState = MediaDetailDownloadState.none,
    this.downloadProgress,
    this.download,
    this.statusIcons = const <MediaDetailStatusIcon>[],
    this.trailing,
    this.selected,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
  });

  final String title;
  final String? number;

  /// 进度或日期：「读过」「读到 40%」「2026-11-02」。
  final String? status;

  /// 标题下面的补充（翻译组、下载进行到哪、失败原因）。
  final List<String> details;
  final int detailMaxLines;
  final bool current;
  final bool completed;
  final MediaDetailDownloadState downloadState;
  final double? downloadProgress;

  /// 没下 / 下载失败 / 已暂停时行尾的下载钮；null = 不出。
  final WorkItemDownload? download;
  final List<MediaDetailStatusIcon> statusIcons;
  final Widget? trailing;
  final bool? selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 「唤出上下文菜单」（默认鼠标右键）。
  final VoidCallback? onSecondaryTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) =>
        _build(context, narrow: box.maxWidth < kWorkItemsNarrowWidth),
  );

  Widget _build(BuildContext context, {required bool narrow}) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final bool? selected = this.selected;
    final bool picking = selected != null;
    final String? status = this.status;
    final Widget? trailing = picking ? null : this.trailing;
    final WorkItemDownload? download =
        !picking &&
            switch (downloadState) {
              MediaDetailDownloadState.none ||
              MediaDetailDownloadState.failed ||
              MediaDetailDownloadState.paused => true,
              _ => false,
            }
        ? this.download
        : null;
    final List<String> below = <String>[
      if (narrow && status != null) status,
      ...details,
    ];
    final TextStyle quiet = type.bodyMedium.tabular.copyWith(
      color: current ? cs.primary : cs.onSurfaceVariant,
      fontWeight: current ? FontWeight.w600 : null,
    );
    final double opacity = completed && !current && !picking
        ? kMediaDetailCompletedOpacity
        : 1;
    final Duration motion = fushiMotionDuration(context, FushiMotion.short);
    Widget dimmed(Widget child) =>
        AnimatedOpacity(opacity: opacity, duration: motion, child: child);

    return ContextMenuTrigger(
      // 右键不硬绑：由快捷键绑定表决定哪个鼠标键触发，被别的动作占用时让位。多选态里
      // 宿主不给动作也照挂：摘掉这一层整行会重挂，序号换成勾选标记的动画就断了。
      onInvoke: contextMenuInvoker(onSecondaryTap ?? (picking ? () {} : null)),
      child: FushiPressScale(
        enabled: onTap != null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            borderRadius: FushiM3eShape.smallRadius,
            child: Semantics(
              selected: selected ?? current,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: cs.outlineVariant)),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: narrow ? 56 : 48),
                  child: Row(
                    children: <Widget>[
                      ConstrainedBox(
                        constraints: BoxConstraints(minWidth: narrow ? 40 : 56),
                        child: AnimatedSwitcher(
                          duration: motion,
                          layoutBuilder: (Widget? child, List<Widget> old) =>
                              Stack(
                                alignment: AlignmentDirectional.centerStart,
                                children: <Widget>[...old, ?child],
                              ),
                          child: picking
                              ? MediaDetailSelectionMark(selected: selected)
                              : Padding(
                                  key: const ValueKey<String>(
                                    'work-item-number',
                                  ),
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 10,
                                  ),
                                  child: dimmed(
                                    Text(number ?? '', style: quiet),
                                  ),
                                ),
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: AnimatedOpacity(
                            key: const ValueKey<String>('work-item-content'),
                            opacity: opacity,
                            duration: motion,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: type.bodyLarge.copyWith(
                                    color: current ? cs.primary : cs.onSurface,
                                    fontWeight: current
                                        ? FontWeight.w700
                                        : null,
                                  ),
                                ),
                                if (below.isNotEmpty)
                                  Text(
                                    below.join(' · '),
                                    maxLines: detailMaxLines,
                                    overflow: TextOverflow.ellipsis,
                                    style: type.bodySmall.copyWith(
                                      color: current
                                          ? cs.primary
                                          : cs.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (!narrow && status != null) ...<Widget>[
                        const SizedBox(width: 12),
                        dimmed(
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: 200),
                            child: Text(status, maxLines: 1, style: quiet),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      for (final MediaDetailStatusIcon icon in statusIcons)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: MediaDetailStatusGlyph.icon(icon),
                        ),
                      if (downloadState != MediaDetailDownloadState.none)
                        download != null
                            ? MediaDetailDownloadGlyph(
                                state: downloadState,
                                progress: downloadProgress,
                                compact: true,
                              )
                            // 与没下时的下载钮同一个 48dp 位置，状态变了图标不横跳。
                            : SizedBox(
                                width: 48,
                                child: Center(
                                  child: MediaDetailDownloadGlyph(
                                    state: downloadState,
                                    progress: downloadProgress,
                                  ),
                                ),
                              ),
                      if (download != null)
                        FushiIconButtonControl(
                          key: download.key,
                          tooltip: download.tooltip,
                          onPressed: download.onPressed,
                          icon: const FushiIcon(FushiIcons.download),
                        ),
                      ?trailing,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 条目列表（sliver，懒建）。
///
/// 详情页里默认只摆 [currentIndex] 附近的 [kWorkItemsCollapsedCount] 条、「全部 N 章」
/// 就地展开，两种情形各有理由：右栏叠在列表下面（[BookDetailAsideBelow]，两栏 / 手机）
/// 时，上千章会把资料、下载范围埋到底；宽窗三栏时，读到的那条不在头一段里，打开页面就
/// 看不到它。读到的就在头一段（或还没开始）的宽窗列表整份摆出来。详情页以外（阅读器
/// 抽屉）从不收。收起 / 展开（含进出多选）时正在看的行留在屏幕原处
/// （[FushiAnchoredSliverList]）。
class WorkItemList extends StatefulWidget {
  const WorkItemList({
    required this.kind,
    required this.itemCount,
    required this.itemKey,
    required this.itemBuilder,
    super.key,
    this.currentIndex = -1,
    this.expanded = false,
  });

  final WorkItemKind kind;
  final int itemCount;

  /// 第 i 条的稳定身份：换序 / 筛选后已建的行按它找回自己的 element。
  final String Function(int index) itemKey;
  final IndexedWidgetBuilder itemBuilder;

  /// 读 / 看到的那一条；-1 = 没有。
  final int currentIndex;

  /// 强制全部摆出来（多选时）。
  final bool expanded;

  @override
  State<WorkItemList> createState() => WorkItemListState();
}

class WorkItemListState extends State<WorkItemList> {
  final GlobalKey _rows = GlobalKey(debugLabel: 'work_item_rows');
  bool _expanded = false;

  /// 右栏是否叠在下面；null = 不在详情页版式里。
  bool? _asideBelow;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _asideBelow = BookDetailAsideBelow.maybeOf(context);
  }

  /// 此刻摆出来的一段；[folds] = 有「全部 / 收起」可切。
  ({int start, int count, bool folds}) get _window {
    final int total = widget.itemCount;
    final bool folds =
        switch (_asideBelow) {
          null => false,
          true => true,
          false => widget.currentIndex >= kWorkItemsCollapsedCount,
        } &&
        total > kWorkItemsCollapsedCount + 2 &&
        !widget.expanded;
    if (!folds || _expanded) return (start: 0, count: total, folds: folds);
    return (
      start: (widget.currentIndex - 2).clamp(
        0,
        total - kWorkItemsCollapsedCount,
      ),
      count: kWorkItemsCollapsedCount,
      folds: true,
    );
  }

  /// 把第 [index] 条滚进视口；收起时先展开。
  void jumpTo(int index, {bool animate = true}) {
    if (index < 0 || index >= widget.itemCount) return;
    final ({int start, int count, bool folds}) window = _window;
    final Duration duration = animate ? FushiMotion.medium : Duration.zero;
    if (index >= window.start && index < window.start + window.count) {
      scrollToWorkItem(
        rowsKey: _rows,
        index: index - window.start,
        duration: duration,
      );
      return;
    }
    setState(() => _expanded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        scrollToWorkItem(rowsKey: _rows, index: index, duration: duration);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ({int start, int count, bool folds}) window = _window;
    final List<String> keys = <String>[
      for (int i = 0; i < window.count; i++) widget.itemKey(window.start + i),
    ];
    return SliverMainAxisGroup(
      slivers: <Widget>[
        FushiAnchoredSliverList(
          key: _rows,
          itemKeys: keys,
          folded: window.count < widget.itemCount,
          fallbackIndex: math.max(widget.currentIndex, 0) - window.start,
          itemBuilder: (BuildContext context, int i) => FushiStaggeredEntrance(
            key: ValueKey<String>(keys[i]),
            index: i,
            child: widget.itemBuilder(context, window.start + i),
          ),
        ),
        if (window.folds)
          SliverToBoxAdapter(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FushiTextButton(
                  key: const ValueKey<String>('work-items-toggle'),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(
                    _expanded
                        ? t.collection_collapse
                        : widget.kind.showAllLabel(widget.itemCount),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 把 [rowsKey] 那个懒列表的第 [index] 行滚到视口偏上（30%）处，上下文各留几条。
///
/// 那一行已经建出来就直接对齐；还没建（懒列表只建视口附近）就按已建行的平均行高估位
/// 跳过去，等这一帧把那一带建出来再对齐。行高不一时一次估不准，就以新建出来的那一带
/// 为样本再估，最多 [maxPasses] 轮——每轮样本都更靠近目标，收敛是确定的。
///
/// 返回是否发起了滚动（列表还没布局时为 false）。
bool scrollToWorkItem({
  required GlobalKey rowsKey,
  required int index,
  Duration duration = Duration.zero,
  int maxPasses = 4,
}) {
  const double alignment = 0.3;
  final BuildContext? context = rowsKey.currentContext;
  final RenderObject? list = context?.findRenderObject();
  if (context == null || list is! RenderSliverMultiBoxAdaptor || index < 0) {
    return false;
  }
  final ScrollPosition position = Scrollable.of(context).position;
  double clamped(double offset) =>
      offset.clamp(position.minScrollExtent, position.maxScrollExtent);
  final RenderBox? row = _childAt(list, index);
  if (row != null) {
    final double offset = clamped(
      RenderAbstractViewport.of(row).getOffsetToReveal(row, alignment).offset,
    );
    final Duration motion = fushiMotionDuration(context, duration);
    if (motion == Duration.zero) {
      position.jumpTo(offset);
    } else {
      unawaited(
        position.animateTo(
          offset,
          duration: motion,
          curve: FushiMotion.standard,
        ),
      );
    }
    return true;
  }
  final double? target = estimateWorkItemOffset(list, index);
  if (target == null) return false;
  position.jumpTo(clamped(target - position.viewportDimension * alignment));
  if (maxPasses > 1) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scrollToWorkItem(
        rowsKey: rowsKey,
        index: index,
        duration: duration,
        maxPasses: maxPasses - 1,
      );
    });
  }
  return true;
}

/// 估还没建出来的第 [index] 行在滚动视图里的起点：列表起点 + 已建行里离它最近一端的
/// 实际偏移 + 差几行 × 已建行平均行高。没有已建行返回 null。
@visibleForTesting
double? estimateWorkItemOffset(RenderSliverMultiBoxAdaptor list, int index) {
  final RenderBox? first = list.firstChild;
  final RenderBox? last = list.lastChild;
  if (first == null || last == null) return null;
  final int firstIndex = list.indexOf(first);
  final int lastIndex = list.indexOf(last);
  final double start = list.childScrollOffset(first) ?? 0;
  final double end = (list.childScrollOffset(last) ?? 0) + last.size.height;
  final double average = (end - start) / (lastIndex - firstIndex + 1);
  final double local = index < firstIndex
      ? start - (firstIndex - index) * average
      : end + (index - lastIndex - 1) * average;
  return list.constraints.precedingScrollExtent + local;
}

RenderBox? _childAt(RenderSliverMultiBoxAdaptor list, int index) {
  for (RenderBox? c = list.firstChild; c != null; c = list.childAfter(c)) {
    if (list.indexOf(c) == index) return c;
  }
  return null;
}

/// 条目区加载中 / 空列表的占位。
class WorkItemsPlaceholder extends StatelessWidget {
  const WorkItemsPlaceholder({
    required this.loading,
    required this.emptyText,
    super.key,
    this.rows = 6,
  });

  final bool loading;
  final String emptyText;
  final int rows;

  @override
  Widget build(BuildContext context) => loading
      ? FushiSkeletonShimmer(
          child: Column(
            key: const ValueKey<String>('online_work_items_loading'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < rows; i++)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: FushiSkeleton(
                    height: 44,
                    borderRadius: FushiM3eShape.smallRadius,
                  ),
                ),
            ],
          ),
        )
      : Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: FushiPlaceholderMessage(
            icon: FushiIcons.searchOff,
            message: emptyText,
          ),
        );
}

// ---------------------------------------------------------------------------
// 右栏区块
// ---------------------------------------------------------------------------

/// 「资料」：两列，标签列按内容定宽（最多占 40%）。没有资料时别建它。
class WorkDetailFacts extends StatelessWidget {
  const WorkDetailFacts({required this.facts, super.key});

  final List<(String, String)> facts;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle style = context.fushiType.bodyMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        BookDetailSectionTitle(t.book_detail_info_heading, top: 0),
        Table(
          columnWidths: const <int, TableColumnWidth>{
            0: MinColumnWidth(IntrinsicColumnWidth(), FractionColumnWidth(0.4)),
            1: FlexColumnWidth(),
          },
          children: <TableRow>[
            for (final (String label, String value) in facts)
              TableRow(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      top: 7,
                      bottom: 7,
                      end: 24,
                    ),
                    child: Text(
                      label,
                      style: style.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Text(
                      value,
                      // 文件路径常有四五行，截断的恰好是最想看的末段。
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: style.copyWith(color: cs.onSurface),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

/// 「下载范围」里的一项：文字 + 真要下的条目。
@immutable
class WorkDownloadRange<T> {
  const WorkDownloadRange({
    required this.id,
    required this.label,
    required this.items,
  });

  final String id;
  final String label;
  final List<T> items;
}

/// 「下载范围」：全部 / 没读过的 / 接下来 N 章，按钮写明会下几章。
///
/// 三项是层层包含的（接下来 ⊆ 没读过的 ⊆ 全部），条数相同就是同一批，只留先给的那项；
/// 空的不列。一项都不剩时整块不画（[available] 供宿主判断要不要给它留位置）。
class WorkDownloadRangeSection<T> extends StatefulWidget {
  const WorkDownloadRangeSection({
    required this.kind,
    required this.ranges,
    required this.initialId,
    required this.onDownload,
    super.key,
    this.note,
  });

  final WorkItemKind kind;
  final List<WorkDownloadRange<T>> ranges;

  /// 一开始选中的那项；它被并掉 / 为空时落到第一项。
  final String initialId;

  /// null = 此刻不能下（按钮不可点）。
  final void Function(List<T> items)? onDownload;
  final String? note;

  static List<WorkDownloadRange<T>> distinct<T>(
    List<WorkDownloadRange<T>> ranges,
  ) {
    final Set<int> counts = <int>{};
    return <WorkDownloadRange<T>>[
      for (final WorkDownloadRange<T> r in ranges)
        if (r.items.isNotEmpty && counts.add(r.items.length)) r,
    ];
  }

  static bool available<T>(List<WorkDownloadRange<T>> ranges) =>
      ranges.any((WorkDownloadRange<T> r) => r.items.isNotEmpty);

  @override
  State<WorkDownloadRangeSection<T>> createState() =>
      _WorkDownloadRangeSectionState<T>();
}

class _WorkDownloadRangeSectionState<T>
    extends State<WorkDownloadRangeSection<T>> {
  late String _selected = widget.initialId;

  @override
  Widget build(BuildContext context) {
    final List<WorkDownloadRange<T>> ranges = WorkDownloadRangeSection.distinct(
      widget.ranges,
    );
    if (ranges.isEmpty) return const SizedBox.shrink();
    final WorkDownloadRange<T> selected = ranges.firstWhere(
      (WorkDownloadRange<T> r) => r.id == _selected,
      orElse: () => ranges.first,
    );
    final int count = selected.items.length;
    final void Function(List<T> items)? onDownload = widget.onDownload;
    final String? note = widget.note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        BookDetailSectionTitle(t.online_work_range_heading, top: 0),
        if (ranges.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final WorkDownloadRange<T> r in ranges)
                  FushiFlatChip(
                    key: ValueKey<String>('work-download-range-${r.id}'),
                    label: r.label,
                    selected: identical(r, selected),
                    onTap: () => setState(() => _selected = r.id),
                  ),
              ],
            ),
          ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              note,
              style: context.fushiType.bodyMedium.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        // 右栏里按内容宽靠左；叠在下面（两栏 / 手机）时占满整行。
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SizedBox(
            width: BookDetailAsideBelow.of(context) ? double.infinity : null,
            child: FushiPressScale(
              enabled: onDownload != null,
              child: FushiFilledButton.tonalIcon(
                key: const ValueKey<String>('work-download-range-start'),
                onPressed: onDownload == null
                    ? null
                    : () => onDownload(selected.items),
                icon: const FushiIcon(FushiIcons.download),
                label: Text(
                  widget.kind == WorkItemKind.novel
                      ? t.online_work_download_novel(n: count)
                      : t.online_work_download_manga(n: count),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 「正在下载」里的一条：名称、进行到哪、进度条。
class WorkDownloadProgressTile extends StatelessWidget {
  const WorkDownloadProgressTile({
    required this.title,
    required this.detail,
    required this.progress,
    super.key,
    this.failed = false,
    this.indeterminate = false,
  });

  final String title;
  final String detail;

  /// 0..1；null 且 [indeterminate] = 一直转，null 且否 = 不画进度条。
  final double? progress;
  final bool failed;
  final bool indeterminate;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final double? progress = this.progress;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.bodyLarge.copyWith(color: cs.onSurface),
          ),
          Text(
            detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: type.bodyMedium.tabular.copyWith(
              color: failed ? cs.error : cs.onSurfaceVariant,
            ),
          ),
          if (progress != null || indeterminate) ...<Widget>[
            const SizedBox(height: 8),
            FushiLinearProgressIndicator(
              value: progress?.clamp(0.0, 1.0),
              minHeight: 4,
            ),
          ],
        ],
      ),
    );
  }
}
