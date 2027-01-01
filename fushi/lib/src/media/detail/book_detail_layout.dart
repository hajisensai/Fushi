/// 书 / 漫画 / 音乐详情页的正文版式（设计稿 A，2026-12-25 定稿；音乐 2026-12-30 接入）：
///
/// - 宽窗三栏：左 = 立正的封面、主按钮、进度、带文字的动作；中 = 书名、简介与各区块；
///   右 = 阅读记录、资料、同一作品。
/// - 中等宽度两栏：右栏的内容挪到中栏区块之后并排。
/// - 手机单列：封面与书名同排，动作一行四个。
///
/// 只有真的有横版图（[BookDetailLayout.backdrop]）时顶部才出横幅，且不模糊；没有就只用
/// 封面取的底色，不拿封面放大垫底。
///
/// 纯版式，三种设计系统共用：颜色取主题（重设计外壳由 `MediaPosterDetailTheme` 按封面
/// 换色，墨水屏是纸面原色），按钮 / 进度条 / 开关都是公共组件，各自分设计系统。
/// 整页滚动、悬浮按钮、页头淡入书名沿用 [MediaPosterDetailLayout]。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/video/cover_ui/cover_aspect_probe.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_anchored_sliver_list.dart'
    show FushiSliverCrossAxisGroup;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 三栏 / 两栏起用的正文宽度（再窄就是手机单列）。
const double kBookDetailThreeColumnMinWidth = 1320;
const double kBookDetailTwoColumnMinWidth = 760;

enum _Form { phone, two, three }

/// 右栏（资料、下载范围…）此刻叠在中栏各区块**下面**（两栏 / 手机单列）：区块里的
/// 长列表据此默认只摆当前附近一段，否则上千章会把右栏内容埋到底。右栏自成一列，或
/// 根本没有右栏内容时为 false；不在 [BookDetailLayout] 里也为 false。
class BookDetailAsideBelow extends InheritedWidget {
  const BookDetailAsideBelow({
    required this.below,
    required super.child,
    super.key,
  });

  final bool below;

  static bool of(BuildContext context) => maybeOf(context) ?? false;

  /// null = 不在 [BookDetailLayout] 里。
  static bool? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookDetailAsideBelow>()?.below;

  @override
  bool updateShouldNotify(BookDetailAsideBelow oldWidget) =>
      below != oldWidget.below;
}

/// 书名下面那行事实里的一条（评分、年份、类型、页数…）。
@immutable
class BookDetailMeta {
  const BookDetailMeta(this.text, {this.strong, this.icon, this.key});

  /// 粗体先写的那一截（评分数字）；[text] 跟在后面，可为空。
  final String? strong;
  final String text;
  final IconData? icon;
  final Key? key;
}

/// 主按钮下面的进度：波浪条 + 左右两端各一句。
@immutable
class BookDetailProgress {
  const BookDetailProgress({
    required this.value,
    required this.label,
    this.trailing,
  });

  final double value;
  final String label;
  final String? trailing;
}

/// 封面位的形状。
enum BookDetailCoverShape {
  /// 按原图宽高比的一本书。
  book,

  /// 方形唱片（专辑 / 歌单 / 单曲）。
  album,

  /// 正圆头像（艺人）。
  artist,
}

class BookDetailLayout extends StatelessWidget {
  const BookDetailLayout({
    required this.title,
    required this.cover,
    required this.coverImage,
    required this.primaryAction,
    required this.actions,
    this.titleKey,
    this.subtitle,
    this.byline,
    this.originalTitle,
    this.meta = const <BookDetailMeta>[],
    this.metaBadges = const <Widget>[],
    this.coverShape = BookDetailCoverShape.book,
    this.belowPrimary,
    this.backdrop,
    this.progress,
    this.synopsis,
    this.synopsisKey,
    this.synopsisHeading,
    this.notices = const <Widget>[],
    this.stats,
    this.sections = const <Widget>[],
    this.aside = const <Widget>[],
    this.asideUnderActions = false,
    this.actionsKey,
    this.coverMaterial = ShelfCoverMaterial.glossyBook,
    this.fab,
    this.controller,
    super.key,
  });

  final String title;
  final Key? titleKey;

  /// 书名下的强调色一行（「第 24 卷 · 作者」）。
  final String? subtitle;

  /// 代替 [subtitle] 的那一行（艺人名各自可点），拿到的是同一种字样。
  final Widget Function(BuildContext context, TextStyle style)? byline;
  final String? originalTitle;
  final List<BookDetailMeta> meta;

  /// 事实行最前面的角标（光盘规格）。
  final List<Widget> metaBadges;
  final BookDetailCoverShape coverShape;

  /// 主按钮与动作之间的附加控件（单曲的「从头播放 / 清掉断点」）。
  final Widget? belowPrimary;

  /// 真正的横版图；null = 不出横幅。
  final ImageProvider? backdrop;

  /// 封面内容（铺满封面位）与取宽高比用的图片源。
  final Widget cover;
  final ImageProvider? coverImage;

  /// 封面的实体材质：书 / 漫画是带书脊的光面书，影片是光面海报。
  final ShelfCoverMaterial coverMaterial;

  final Widget primaryAction;
  final BookDetailProgress? progress;
  final List<MediaDetailMenuItem> actions;
  final Key? actionsKey;

  final String? synopsis;
  final Key? synopsisKey;

  /// 非 null = 宽窗三栏时简介带着这个标题排在右栏最前；窄了仍在标题下面。
  final String? synopsisHeading;

  /// 简介位置下面的提示条（没刮削、刷新失败、下载 / 识别进行中）。
  final List<Widget> notices;

  /// 「阅读记录」卡。
  final Widget? stats;

  /// 中栏各区块（sliver，自己不留左右页边距）。
  final List<Widget> sections;

  /// 右栏在阅读记录之后的区块。
  final List<Widget> aside;

  /// 两栏时右栏内容接在左栏动作下面，而不是各区块之后：中栏是几千首的曲目表时，
  /// 排在它后面等于没有。
  final bool asideUnderActions;

  final Widget? fab;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final double width = constraints.maxWidth;
      final _Form form = width >= kBookDetailThreeColumnMinWidth
          ? _Form.three
          : width >= kBookDetailTwoColumnMinWidth
          ? _Form.two
          : _Form.phone;
      final double inset = MediaQuery.paddingOf(context).top;
      final Widget content = switch (form) {
        _Form.phone => _phone(context, inset),
        _ => _columns(context, form, width, inset),
      };
      final ImageProvider? backdrop = this.backdrop;
      return BookDetailAsideBelow(
        below: switch (form) {
          _Form.three => false,
          _Form.two =>
            !asideUnderActions && (stats != null || aside.isNotEmpty),
          // 手机上阅读记录排在各区块之前，只有 aside 在下面。
          _Form.phone => aside.isNotEmpty,
        },
        child: MediaPosterDetailLayout(
          controller: controller,
          fab: fab,
          slivers: <Widget>[
            if (backdrop == null)
              content
            else
              DecoratedSliver(
                key: const ValueKey<String>('book-detail-backdrop'),
                decoration: _TopBannerDecoration(
                  image: backdrop,
                  height: _bannerHeight(form),
                ),
                sliver: content,
              ),
          ],
        ),
      );
    },
  );

  static double _bannerHeight(_Form form) => form == _Form.phone ? 210 : 300;

  Widget _columns(
    BuildContext context,
    _Form form,
    double width,
    double inset,
  ) {
    final bool three = form == _Form.three;
    final bool roomy = width >= 1500;
    final double page = roomy ? 80 : 48;
    final double gap = roomy ? 64 : 44;
    final bool banner = backdrop != null;
    // 有横幅时封面骑在横幅下沿上，书名从横幅下面起排。
    final double top = banner ? 204 : inset + 24;
    final double drop = banner ? _bannerHeight(form) - top + 28 : 0;
    final Widget? stats = this.stats;
    final Widget? railSynopsis = three ? _railSynopsis() : null;
    final List<Widget> rail = <Widget>[?stats, ?railSynopsis, ...aside];
    final bool underActions = !three && asideUnderActions && rail.isNotEmpty;

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(page, top, page, 0),
      sliver: FushiSliverCrossAxisGroup(
        slivers: <Widget>[
          SliverConstrainedCrossAxis(
            maxExtent: three ? 300 : 240,
            sliver: SliverToBoxAdapter(
              child: FushiStaggeredEntrance(
                index: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _BookDetailCover(
                      image: coverImage,
                      shape: coverShape,
                      framed: banner,
                      material: coverMaterial,
                      child: cover,
                    ),
                    const SizedBox(height: 24),
                    _controls(columns: three ? 2 : 1),
                    if (underActions)
                      Padding(
                        padding: const EdgeInsets.only(top: 28),
                        child: _stack(rail, firstIndex: 2),
                      ),
                  ],
                ),
              ),
            ),
          ),
          _gap(gap),
          SliverCrossAxisExpanded(
            flex: 1,
            sliver: SliverMainAxisGroup(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: MediaPosterDetailTitleExtent(
                    offset: top,
                    child: Padding(
                      padding: EdgeInsets.only(top: drop),
                      child: FushiStaggeredEntrance(
                        index: 1,
                        child: _heading(
                          context,
                          titleStyle: three
                              ? context.fushiType.displayMedium
                              : context.fushiType.headlineLarge,
                        ),
                      ),
                    ),
                  ),
                ),
                ..._body(withSynopsis: railSynopsis == null),
                if (!three && rail.isNotEmpty && !underActions)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 32),
                      child: _splitRail(rail),
                    ),
                  ),
              ],
            ),
          ),
          if (three && rail.isNotEmpty) ...<Widget>[
            _gap(gap),
            SliverConstrainedCrossAxis(
              maxExtent: roomy ? 380 : 340,
              sliver: SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: drop),
                  child: _stack(rail, firstIndex: 2),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static Widget _gap(double width) => SliverConstrainedCrossAxis(
    maxExtent: width,
    sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
  );

  Widget _phone(BuildContext context, double inset) {
    final double top = backdrop == null ? inset + 8 : 150;
    final Widget? stats = this.stats;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(20, top, 20, 0),
      sliver: SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: MediaPosterDetailTitleExtent(
              offset: top,
              child: FushiStaggeredEntrance(
                index: 0,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    SizedBox(
                      width: 128,
                      child: _BookDetailCover(
                        image: coverImage,
                        shape: coverShape,
                        framed: backdrop != null,
                        material: coverMaterial,
                        child: cover,
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Padding(
                        // 有横幅时文字不能压到图上去。
                        padding: EdgeInsets.only(
                          top: backdrop == null
                              ? 0
                              : _bannerHeight(_Form.phone) - top + 12,
                        ),
                        child: _heading(
                          context,
                          titleStyle: context.fushiType.headlineSmall,
                          phone: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 22),
              child: FushiStaggeredEntrance(
                index: 1,
                child: _controls(columns: 4),
              ),
            ),
          ),
          ..._body(collapsedLines: 3, stats: stats),
          if (aside.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 28),
                child: _stack(aside, firstIndex: 4),
              ),
            ),
        ],
      ),
    );
  }

  /// 右栏里的简介（[synopsisHeading]）；没有简介为 null。
  Widget? _railSynopsis() {
    final String? heading = synopsisHeading;
    final String? synopsis = this.synopsis?.trim();
    if (heading == null || synopsis == null || synopsis.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        BookDetailSectionTitle(heading, top: 0),
        _synopsisText(synopsis, collapsedLines: 6),
      ],
    );
  }

  Widget _synopsisText(String text, {required int collapsedLines}) =>
      MediaDetailSynopsis(
        key: synopsisKey,
        text: text,
        selectable: true,
        collapsedLines: collapsedLines,
      );

  /// 简介 → 提示条 →（手机）阅读记录 → 各区块。
  List<Widget> _body({
    int collapsedLines = 6,
    Widget? stats,
    bool withSynopsis = true,
  }) {
    final String? synopsis = withSynopsis ? this.synopsis?.trim() : null;
    return <Widget>[
      if (synopsis != null && synopsis.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 22),
            child: FushiStaggeredEntrance(
              index: 2,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: _synopsisText(
                    synopsis,
                    collapsedLines: collapsedLines,
                  ),
                ),
              ),
            ),
          ),
        ),
      for (final Widget notice in notices)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 20),
            child: FushiStaggeredEntrance(index: 2, child: notice),
          ),
        ),
      if (stats != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 20),
            child: FushiStaggeredEntrance(index: 3, child: stats),
          ),
        ),
      ...sections,
    ];
  }

  static Widget _stack(List<Widget> children, {required int firstIndex}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (int i, Widget child) in children.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 28),
              child: FushiStaggeredEntrance(
                index: firstIndex + i,
                child: child,
              ),
            ),
        ],
      );

  static Widget _splitRail(List<Widget> rail) => rail.length == 1
      ? _stack(rail, firstIndex: 4)
      : Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: _stack(rail.sublist(0, 1), firstIndex: 4)),
            const SizedBox(width: 32),
            Expanded(child: _stack(rail.sublist(1), firstIndex: 5)),
          ],
        );

  Widget _controls({required int columns}) {
    final BookDetailProgress? progress = this.progress;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 走动作栏登记主按钮的位置：它滚出视口后悬浮按钮才出现。
        MediaDetailActionBar(
          key: actionsKey,
          primary: SizedBox(width: double.infinity, child: primaryAction),
        ),
        ?belowPrimary,
        if (progress != null) ...<Widget>[
          const SizedBox(height: 16),
          _ProgressLine(progress: progress),
        ],
        if (actions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          _ActionGrid(items: actions, columns: columns),
        ],
      ],
    );
  }

  Widget _heading(
    BuildContext context, {
    required TextStyle titleStyle,
    bool phone = false,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final String? subtitle = this.subtitle;
    final String? originalTitle = this.originalTitle;
    final TextStyle subtitleStyle = (phone ? type.titleMedium : type.titleLarge)
        .copyWith(fontWeight: FontWeight.w600, color: cs.primary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        FushiSelectableText(
          title,
          key: titleKey,
          style: titleStyle.copyWith(
            height: 1.22,
            fontWeight: FontWeight.w800,
            color: cs.onSurface,
          ),
        ),
        if (originalTitle != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: FushiSelectableText(
              originalTitle,
              style: type.bodyMedium.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        if (byline != null || (subtitle != null && subtitle.isNotEmpty))
          Padding(
            padding: EdgeInsets.only(top: phone ? 6 : 10),
            child:
                byline?.call(context, subtitleStyle) ??
                FushiSelectableText(subtitle!, style: subtitleStyle),
          ),
        if (meta.isNotEmpty || metaBadges.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: phone ? 8 : 12),
            child: Wrap(
              spacing: phone ? 12 : 22,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                ...metaBadges,
                for (final BookDetailMeta m in meta) _MetaText(meta: m),
              ],
            ),
          ),
      ],
    );
  }
}

class _MetaText extends StatelessWidget {
  const _MetaText({required this.meta});

  final BookDetailMeta meta;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle base = context.fushiType.bodyMedium.copyWith(
      color: cs.onSurfaceVariant,
    );
    final String? strong = meta.strong;
    final IconData? icon = meta.icon;
    return Row(
      key: meta.key,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (icon != null) ...<Widget>[
          FushiIcon(icon, size: 16, color: cs.primary),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text.rich(
            TextSpan(
              children: <InlineSpan>[
                if (strong != null)
                  TextSpan(
                    text: meta.text.isEmpty ? strong : '$strong  ',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                TextSpan(text: meta.text),
              ],
            ),
            style: base,
          ),
        ),
      ],
    );
  }
}

class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.progress});

  final BookDetailProgress progress;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle style = context.fushiType.bodyMedium;
    final String? trailing = progress.trailing;
    return Column(
      key: const ValueKey<String>('book-detail-progress'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiLinearProgressIndicator(value: progress.value.clamp(0, 1)),
        const SizedBox(height: 8),
        // 放不下一行时（长章名、大字号）剩余时长自己换到下一行。
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 2,
          children: <Widget>[
            Text(
              progress.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            if (trailing != null)
              Text(trailing, style: style.copyWith(color: cs.onSurfaceVariant)),
          ],
        ),
      ],
    );
  }
}

/// 带文字的动作：[columns] 列，等宽。四列（手机）图标在上文字在下，其余图标在左。
class _ActionGrid extends StatelessWidget {
  const _ActionGrid({required this.items, required this.columns});

  final List<MediaDetailMenuItem> items;
  final int columns;

  @override
  Widget build(BuildContext context) => Column(
    children: <Widget>[
      for (int i = 0; i < items.length; i += columns)
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int c = 0; c < columns; c++) ...<Widget>[
                if (c > 0) SizedBox(width: columns == 4 ? 0 : 8),
                Expanded(
                  child: i + c < items.length
                      ? _ActionTile(item: items[i + c], stacked: columns == 4)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ),
    ],
  );
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.item, required this.stacked});

  final MediaDetailMenuItem item;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final double alpha = item.enabled ? 1 : 0.38;
    final double iconSize = stacked ? 22 : 20;
    final Widget icon = item.busy
        ? SizedBox.square(
            dimension: iconSize,
            child: const FushiCircularProgressIndicator(strokeWidth: 2.5),
          )
        : FushiIcon(
            item.icon,
            size: iconSize,
            color: cs.primary.withValues(alpha: alpha),
          );
    final Widget label = Text(
      item.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: stacked ? TextAlign.center : TextAlign.start,
      style: (stacked ? type.labelMedium : type.bodyMedium).copyWith(
        color: cs.onSurface.withValues(alpha: alpha),
      ),
    );
    final Widget tile = BookDetailTap(
      key: item.key,
      onTap: item.enabled && !item.busy ? item.onSelected : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: stacked ? 68 : 48),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: stacked ? 2 : 4),
          child: stacked
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[icon, const SizedBox(height: 6), label],
                )
              : Row(
                  children: <Widget>[
                    icon,
                    const SizedBox(width: 12),
                    Expanded(child: label),
                  ],
                ),
        ),
      ),
    );
    final String? tooltip = item.tooltip;
    return tooltip == null ? tile : FushiTooltip(message: tooltip, child: tile);
  }
}

/// 详情页里可点的一小块：按压缩放 + 悬停 / 焦点底色，键盘与手柄可聚焦。
class BookDetailTap extends StatelessWidget {
  const BookDetailTap({required this.child, required this.onTap, super.key});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FushiPressScale(
    enabled: onTap != null,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: FushiM3eShape.smallRadius,
        child: child,
      ),
    ),
  );
}

/// 立正的封面：按原图宽高比整张显示，光面书脊材质 + 投影。压在横幅上时
/// （[framed]）描一圈底色边把两张图分开。
class _BookDetailCover extends StatefulWidget {
  const _BookDetailCover({
    required this.image,
    required this.shape,
    required this.framed,
    required this.material,
    required this.child,
  });

  final ImageProvider? image;
  final BookDetailCoverShape shape;
  final bool framed;
  final ShelfCoverMaterial material;
  final Widget child;

  @override
  State<_BookDetailCover> createState() => _BookDetailCoverState();
}

class _BookDetailCoverState extends State<_BookDetailCover> {
  /// 固定 1:1 的封面（唱片 / 头像），不按原图比例。
  bool get _square => widget.shape != BookDetailCoverShape.book;
  bool get _round => widget.shape == BookDetailCoverShape.artist;

  @override
  Widget build(BuildContext context) {
    final ImageProvider? image = widget.image;
    return image == null || _square
        ? _frame(context, null)
        : _CoverAspect(image: image, builder: _frame);
  }

  Widget _frame(BuildContext context, double? aspect) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 夹住极端比例：条漫长图、横版截图当封面时不能把整栏撑满或压成一条。
    final double ratio = _square ? 1 : (aspect ?? 0.7).clamp(0.55, 1.4);
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: _round ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: _round
            ? null
            : _square
            ? FushiM3eShape.cardRadius
            : const BorderRadius.all(Radius.circular(FushiM3eShape.extraSmall)),
        // 图还没解码出来时垫一层底：没有它，露出来的是下面那圈向内收的投影，看着像
        // 封面比播放键窄一截。
        color: widget.framed
            ? cs.surface
            : _square
            ? FushiDesignTokens.of(context).surfaces.card
            : null,
        boxShadow: shellRedesignActive(context)
            ? <BoxShadow>[
                BoxShadow(
                  color: cs.shadow.withValues(alpha: 0.36),
                  blurRadius: 34,
                  spreadRadius: -14,
                  offset: const Offset(0, 22),
                ),
              ]
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.all(widget.framed ? 4 : 0),
        child: AspectRatio(
          key: const ValueKey<String>('book-detail-poster'),
          aspectRatio: ratio,
          child: _round
              ? ClipOval(child: SizedBox.expand(child: widget.child))
              : _square
              ? ClipRRect(
                  borderRadius: FushiM3eShape.cardRadius,
                  child: SizedBox.expand(child: widget.child),
                )
              : ShelfMaterialSurface(
                  material: widget.material,
                  child: SizedBox.expand(child: widget.child),
                ),
        ),
      ),
    );
  }
}

/// 探封面的固有宽高比（与封面内容同一个 provider，不多解码一次）。
class _CoverAspect extends StatefulWidget {
  const _CoverAspect({required this.image, required this.builder});

  final ImageProvider image;
  final Widget Function(BuildContext context, double? aspect) builder;

  @override
  State<_CoverAspect> createState() => _CoverAspectState();
}

class _CoverAspectState extends State<_CoverAspect>
    with StateResourceScope<_CoverAspect>, CoverAspectProbe<_CoverAspect> {
  @override
  ImageProvider probedImageOf(_CoverAspect widget) => widget.image;

  @override
  bool needsBackdropSeed(double aspect) => false;

  @override
  Widget build(BuildContext context) => widget.builder(context, coverAspect);
}

/// 没有封面的书：用书名和作者排一张书皮。
class BookDetailTypesetCover extends StatelessWidget {
  const BookDetailTypesetCover({required this.title, this.author, super.key});

  final String title;
  final String? author;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? author = this.author?.trim();
    return ColoredBox(
      color: cs.primaryContainer,
      // 按一本书的固定尺寸排版，再整张缩放到封面位：书皮是一幅画，大小封面排法一致。
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: 220,
          height: 314,
          child: MediaQuery.withNoTextScaling(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 7,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.titleLargeEmphasized.copyWith(
                        height: 1.35,
                        color: cs.onPrimaryContainer,
                      ),
                    ),
                  ),
                  if (author != null && author.isNotEmpty)
                    Text(
                      author,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodySmall.copyWith(
                        color: cs.onPrimaryContainer,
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

/// 只画在内容顶端一段高度里的横幅图，随内容一起滚。
class _TopBannerDecoration extends Decoration {
  const _TopBannerDecoration({required this.image, required this.height});

  final ImageProvider image;
  final double height;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _TopBannerPainter(this, onChanged!);

  @override
  bool operator ==(Object other) =>
      other is _TopBannerDecoration &&
      other.image == image &&
      other.height == height;

  @override
  int get hashCode => Object.hash(image, height);
}

class _TopBannerPainter extends BoxPainter {
  _TopBannerPainter(this.decoration, VoidCallback onChanged)
    : _painter = DecorationImage(
        image: decoration.image,
        fit: BoxFit.cover,
        alignment: const Alignment(0, -0.35),
      ).createPainter(onChanged),
      super(onChanged);

  final _TopBannerDecoration decoration;
  final DecorationImagePainter _painter;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final Rect rect =
        offset & Size(configuration.size!.width, decoration.height);
    _painter.paint(canvas, rect, null, configuration.copyWith(size: rect.size));
  }

  @override
  void dispose() {
    _painter.dispose();
    super.dispose();
  }
}

/// 区块标题 + 可选的右侧入口 / 计数。
class BookDetailSectionTitle extends StatelessWidget {
  const BookDetailSectionTitle(
    this.title, {
    this.trailing,
    this.trailingKey,
    this.onTrailing,
    this.top = 28,
    super.key,
  });

  final String title;
  final String? trailing;
  final Key? trailingKey;

  /// null = [trailing] 只是计数，不可点。
  final VoidCallback? onTrailing;
  final double top;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? trailing = this.trailing;
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: context.fushiType.titleLarge.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
            if (trailing != null)
              onTrailing == null
                  ? Text(
                      trailing,
                      style: context.fushiType.bodyMedium.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    )
                  : FushiTextButton(
                      key: trailingKey,
                      onPressed: onTrailing,
                      child: Text(trailing),
                    ),
          ],
        ),
      ),
    );
  }
}
