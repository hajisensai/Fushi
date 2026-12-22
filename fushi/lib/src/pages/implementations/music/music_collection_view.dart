/// 音乐列表 / 网格类视图的「网格 / 列表」两种样式的通用件（2026-11-13 用户：「专辑
/// 好像都没有两种布局，一种卡片一种列表」）：
///
/// - [MusicViewStyleBuilder]：读这一类视图（[MusicViewKind]）当前的样式并跟着切换
///   重建；墨水屏（非重设计外壳）恒给调用页的原有画法，不出切换键；
/// - [musicViewStyleToggle] / [musicViewStyleToggleButton]：页头动作组里的切换键，
///   图标与文案是「点了会换成的那一种」。只有带封面网格卡的视图（专辑、来源歌单）
///   才给；曲目、艺人、本地歌单恒为单列行；
/// - [MusicStyledCollection]：同一份条目按样式排成封面网格卡或单列行，惰性构建、
///   错峰进场；
/// - [MusicCollectionRow]：专辑 / 艺人 / 歌单通用的单列行（基于
///   [MusicTrackRowSurface]：悬停 / 焦点 / 按下铺封面取色底）。
///
/// 记忆本身（按种类分键持久化）在 `media/music/music_view_style.dart`。本文件不接
/// AppModel（不进 import 大环）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/media/music/music_view_style.dart';
import 'package:fushi/src/models/library_grid_columns.dart'
    show libraryGridColumnChoices;
import 'package:fushi/src/pages/implementations/library_layout/library_grid_size_class.dart';
import 'package:fushi/src/pages/implementations/library_layout/library_grid_zoom.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart'
    show MusicCover, musicMaterialCover;
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart'
    show MusicTrackRowSurface;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart'
    show ShelfCoverMaterial, ShelfCoverMaterialScope;
import 'package:fushi/src/utils/fushi_icons.dart';

export 'package:fushi/src/media/music/music_view_style.dart'
    show MusicViewKind, MusicViewStyle, MusicViewStyleStore;

/// 这一页能不能切样式：重设计外壳生效（非墨水屏）。墨水屏保持原有画法、不出切换键。
bool musicViewStyleSwitchable(BuildContext context) =>
    shellRedesignActive(context);

/// [kind] 在本页生效的样式（不监听：调用方自己在 [MusicViewStyleStore.instance]
/// 变化时重建，或用 [MusicViewStyleBuilder]）。墨水屏恒为 [fallback]。
MusicViewStyle musicViewStyleOf(
  BuildContext context,
  MusicViewKind kind,
  MusicViewStyle fallback,
) => musicViewStyleSwitchable(context)
    ? MusicViewStyleStore.instance.effective(kind, fallback)
    : fallback;

/// 读 [kind] 当前的样式并跟着切换重建。[fallback] 是调用页的原有画法：用户没选过
/// 时用它；墨水屏恒用它。
class MusicViewStyleBuilder extends StatelessWidget {
  const MusicViewStyleBuilder({
    required this.kind,
    required this.fallback,
    required this.builder,
    super.key,
  });

  final MusicViewKind kind;
  final MusicViewStyle fallback;
  final Widget Function(BuildContext context, MusicViewStyle style) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MusicViewStyleStore.instance,
    builder: (BuildContext context, Widget? _) =>
        builder(context, musicViewStyleOf(context, kind, fallback)),
  );
}

/// 切换键的 key（每类一个，测试与焦点驱动用）。
ValueKey<String> musicViewStyleToggleKey(MusicViewKind kind) =>
    ValueKey<String>('music-view-style-toggle-${kind.prefSuffix}');

IconData _toggleIcon(MusicViewStyle current) => current == MusicViewStyle.blocks
    ? FushiIcons.listView
    : FushiIcons.gridView;

String _toggleLabel(MusicViewStyle current) => current == MusicViewStyle.blocks
    ? t.music_detail_view_list
    : t.music_detail_view_blocks;

void _toggle(MusicViewKind kind, MusicViewStyle current) =>
    unawaited(MusicViewStyleStore.instance.set(kind, current.other));

/// 页头动作组（[FushiToolbarItem]）里的样式切换键：图标与文案是「点了会换成的那
/// 一种」。[current] 是本页生效的样式（[MusicViewStyleBuilder] 给的）。
FushiToolbarItem musicViewStyleToggle(
  MusicViewKind kind,
  MusicViewStyle current,
) => FushiToolbarItem(
  key: musicViewStyleToggleKey(kind),
  icon: _toggleIcon(current),
  label: _toggleLabel(current),
  onPressed: () => _toggle(kind, current),
);

/// 同一个切换键的图标按钮形（页头动作组是 widget 列表的页面用，如曲库页的
/// `FushiShellHeaderActions`）。
Widget musicViewStyleToggleButton(
  MusicViewKind kind,
  MusicViewStyle current, {
  bool padTouchTarget = false,
}) => FushiIconButton(
  key: musicViewStyleToggleKey(kind),
  icon: _toggleIcon(current),
  tooltip: _toggleLabel(current),
  label: _toggleLabel(current),
  padTouchTarget: padTouchTarget,
  onTap: () => _toggle(kind, current),
);

/// 圆形头像（艺人）：有封面（或内嵌封面）裁成圆，都没有画人像图标占位。
class MusicAvatar extends StatelessWidget {
  const MusicAvatar({
    super.key,
    this.coverPath,
    this.embeddedFromPath,
    this.size,
  });

  final String? coverPath;

  /// 没有 [coverPath] 时从这个音频文件取内嵌封面（本地艺人用其专辑的封面）。
  final String? embeddedFromPath;

  /// null = 撑满父级给的方形。
  final double? size;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String? cover = coverPath;
    final String? embedded = embeddedFromPath;
    final Widget child = (cover == null || cover.isEmpty) && embedded == null
        ? ColoredBox(
            color: scheme.secondaryContainer,
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints c) => Center(
                child: FushiIcon(
                  FushiIcons.person,
                  color: scheme.onSecondaryContainer,
                  size:
                      (c.biggest.shortestSide.isFinite
                          ? c.biggest.shortestSide
                          : 40) *
                      0.45,
                ),
              ),
            ),
          )
        : MusicCover(
            coverPath: cover,
            embeddedFromPath: embedded,
            borderRadius: BorderRadius.zero,
          );
    return SizedBox(
      width: size,
      height: size,
      child: AspectRatio(aspectRatio: 1, child: ClipOval(child: child)),
    );
  }
}

/// 专辑 / 艺人 / 歌单的单列行（「列表」样式）：基于 [MusicTrackRowSurface]——悬停 /
/// 键盘焦点 / 按下整条铺封面取色底、小封面抬起偏转。起始侧是方形封面（专辑 /
/// 歌单）或圆形头像（[circular]，艺人）；副行由调用方拼好（专辑：艺人 · 年份 ·
/// 曲目数；艺人：专辑数）；行尾默认一枚「进入」箭头。
class MusicCollectionRow extends StatelessWidget {
  const MusicCollectionRow({
    required this.title,
    super.key,
    this.subtitle,
    this.coverPath,
    this.embeddedFromPath,
    this.circular = false,
    this.badges = const <Widget>[],
    this.trailing,
    this.focusId,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
  });

  /// 起始侧封面边长。
  static const double coverSize = 48;

  final String title;
  final String? subtitle;
  final String? coverPath;
  final String? embeddedFromPath;
  final bool circular;

  /// 紧跟标题的小标记（试听来源 / 光盘规格……）。
  final List<Widget> badges;

  /// 行尾控件；null = 一枚「进入」箭头（随阅读方向镜像）。
  final List<Widget>? trailing;
  final FushiFocusId? focusId;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;

  @override
  Widget build(BuildContext context) => MusicTrackRowSurface(
    title: title,
    subtitle: subtitle,
    leading: circular
        ? MusicAvatar(
            coverPath: coverPath,
            embeddedFromPath: embeddedFromPath,
            size: coverSize,
          )
        : musicMaterialCover(
            MusicCover(
              coverPath: coverPath,
              embeddedFromPath: embeddedFromPath,
              size: coverSize,
            ),
            size: coverSize,
            compact: true,
          ),
    coverPath: coverPath,
    embeddedFromPath: embeddedFromPath,
    badges: badges,
    trailing: trailing ?? const <Widget>[FushiIcon(FushiIcons.chevronRight)],
    focusId: focusId,
    onTap: onTap,
    onLongPress: onLongPress,
    onSecondaryTap: onSecondaryTap,
  );
}

/// 封面网格的几何（[MusicStyledCollection.gridDelegate]）：[width] 是滚动视口宽
/// （含左右页边）。
typedef MusicGridDelegateBuilder =
    SliverGridDelegate Function(BuildContext context, double width);

/// 同一份条目按 [style] 排成封面网格 / 单列行的滚动视图：
///
/// - [MusicViewStyle.list]：单列行（[rowBuilder]），惰性、错峰进场；
/// - [MusicViewStyle.blocks]：封面网格卡（[gridCardBuilder] + [gridDelegate]）；
///   没给网格卡的视图排单列行。
///
/// [header] 排在条目前、随列表一起滚（详情页的头部色块），与条目隔 [headerGap]；
/// [footer] 排在最后（分页加载的转圈）。[shrinkWrap] 时不自己滚（嵌在外层滚动里）。
/// [leading] 排在最前（[header] 之前）、随列表一起滚：曲库分区的「继续收听」，
/// 自带与下方内容的间距；[shrinkWrap] 时不画（首块只属于自己负责滚动的列表）。
class MusicStyledCollection extends StatelessWidget {
  const MusicStyledCollection({
    required this.style,
    required this.itemCount,
    required this.rowBuilder,
    super.key,
    this.gridCardBuilder,
    this.gridDelegate,
    this.gridMaterial,
    this.wideCardBuilder,
    this.wideDelegate,
    this.padding = EdgeInsets.zero,
    this.leading,
    this.header,
    this.headerGap = 0,
    this.footer,
    this.shrinkWrap = false,
    this.controller,
    this.scrollKey,
    this.gridColumnsOf,
    this.onGridColumnsChanged,
  });

  final MusicViewStyle style;
  final int itemCount;
  final IndexedWidgetBuilder rowBuilder;

  /// 封面网格卡；null = 恒排单列行（[rowBuilder]）。
  final IndexedWidgetBuilder? gridCardBuilder;
  final MusicGridDelegateBuilder? gridDelegate;

  /// 网格卡的封面材质（专辑 = 方形「唱片」）。
  final ShelfCoverMaterial? gridMaterial;

  /// [MusicViewStyle.wide] 的 4:3 宽封面卡与它的网格几何；两者都给才认 wide，
  /// 没给（该视图种类没有宽卡片）时 wide 退回单列行。
  final IndexedWidgetBuilder? wideCardBuilder;
  final MusicGridDelegateBuilder? wideDelegate;
  final EdgeInsetsGeometry padding;
  final Widget? leading;
  final Widget? header;
  final double headerGap;
  final Widget? footer;
  final bool shrinkWrap;
  final ScrollController? controller;

  /// 滚动视图的 key（调用页原有列表的 key 原样传进来）。
  final Key? scrollKey;

  /// 网格卡此刻的列数（[width] 是滚动视口宽）；与 [onGridColumnsChanged] 同时给出
  /// 时网格接 Apple 外壳的「捏合 / ⌘± 调每行个数」（[LibraryGridZoom]，M3E 不变）。
  final int Function(BuildContext context, double width)? gridColumnsOf;

  /// 写回「每行数量」（null = 自动）。
  final ValueChanged<int?>? onGridColumnsChanged;

  bool get _useGridCards =>
      style == MusicViewStyle.blocks &&
      gridCardBuilder != null &&
      gridDelegate != null;

  bool get _useWideCards =>
      style == MusicViewStyle.wide &&
      wideCardBuilder != null &&
      wideDelegate != null;

  Widget _body(BuildContext context, double viewportWidth) {
    if (_useWideCards) {
      return SliverGrid(
        gridDelegate: wideDelegate!(context, viewportWidth),
        delegate: SliverChildBuilderDelegate(
          fushiStaggeredItemBuilder(wideCardBuilder!),
          childCount: itemCount,
        ),
      );
    }
    if (!_useGridCards) {
      return SliverList(
        delegate: SliverChildBuilderDelegate(
          fushiStaggeredItemBuilder(rowBuilder),
          childCount: itemCount,
        ),
      );
    }
    final Widget grid = SliverGrid(
      gridDelegate: gridDelegate!(context, viewportWidth),
      delegate: SliverChildBuilderDelegate(
        fushiStaggeredItemBuilder(gridCardBuilder!),
        childCount: itemCount,
      ),
    );
    final ShelfCoverMaterial? material = gridMaterial;
    return material == null
        ? grid
        : ShelfCoverMaterialScope(material: material, child: grid);
  }

  Widget _scroll(BuildContext context, double viewportWidth) {
    final Widget? leading = shrinkWrap ? null : this.leading;
    final Widget? header = this.header;
    final Widget? footer = this.footer;
    return CustomScrollView(
      key: scrollKey,
      controller: controller,
      shrinkWrap: shrinkWrap,
      primary: shrinkWrap ? false : null,
      physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
      slivers: <Widget>[
        SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(
            slivers: <Widget>[
              if (leading != null) SliverToBoxAdapter(child: leading),
              if (header != null) ...<Widget>[
                SliverToBoxAdapter(
                  child: FushiStaggeredEntrance(index: 0, child: header),
                ),
                SliverToBoxAdapter(child: SizedBox(height: headerGap)),
              ],
              _body(context, viewportWidth),
              if (footer != null) SliverToBoxAdapter(child: footer),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    child: _useWideCards
        ? LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) =>
                _scroll(context, c.maxWidth),
          )
        : _useGridCards
        ? LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) =>
                _zoomable(context, c.maxWidth, _scroll(context, c.maxWidth)),
          )
        : _scroll(context, double.infinity),
  );

  Widget _zoomable(BuildContext context, double width, Widget child) {
    final int Function(BuildContext, double)? columnsOf = gridColumnsOf;
    final ValueChanged<int?>? onChanged = onGridColumnsChanged;
    if (columnsOf == null || onChanged == null) return child;
    return LibraryGridZoom(
      columns: columnsOf(context, width),
      choices: libraryGridColumnChoices(libraryGridSizeClassOf(context)),
      onColumnsChanged: onChanged,
      child: child,
    );
  }
}
