/// 资源结果行与它的表头：书 / 漫画 / 游戏的搜索结果、翻目录里的文件、AI 找资源页
/// 共用这一套。
///
/// 宽屏是一张表：封面、标题 + 标签 + 来源，大小 / 做种 / 日期各占一列，行尾是动作；
/// 窄屏收成两行字 + 行尾动作，数字并进副行。下载进度、失败、「已在书架」都写在行里。
/// 标题不截断：卷号 / 版本 / 汉化组常在文件名尾部。
///
/// 与设计系统无关：行只有文字、分隔线与留白，颜色取主题；其中的标签、按钮、进度条、
/// 可点面都是自带三种外观的公共组件。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart'
    show kNavRailFallbackShapes;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';

/// 正文宽到能把大小 / 做种 / 日期排成列的分界。
const double kDiscoveryTableBreakpoint = 640;

const double _kColumnGap = 18;
const double _kActionExtent = 48;

/// 本表画哪几列。整列没有数据（书目服务器没有做种数）就不画。表头与每一行共用同一份，
/// 行尾动作的宽度也在里面：各行自己按按钮个数撑开的话，数字列会跟着左移、对不齐表头。
@immutable
class DiscoveryResourceColumns {
  const DiscoveryResourceColumns({
    this.size = true,
    this.seeders = true,
    this.date = true,
    this.actionSlots = 1,
  });

  final bool size;
  final bool seeders;
  final bool date;

  /// 行尾留几枚图标按钮的宽度：取本表里按钮最多的那一行。按钮少的行靠右。
  final int actionSlots;

  double get _actionExtent => _kActionExtent * actionSlots;
}

double _columnWidth(BuildContext context, double base) =>
    MediaQuery.textScalerOf(context).scale(base).clamp(base, base * 2);

/// 行与分组之间的 1px 线：墨水屏用正文黑，其余用弱描边。
Color discoveryRuleColor(BuildContext context) {
  final ColorScheme scheme = Theme.of(context).colorScheme;
  return isEinkTheme(context) ? scheme.onSurface : scheme.outlineVariant;
}

/// 无框可点面（行、封面格、目录）的描边。墨水屏的 [FushiCard] 默认给每张卡补 1px
/// 前景色边框；这几处靠分隔线 / 封面自己的边分界，画成底色把它抹掉。
Color discoveryFlatBorder(BuildContext context) => isEinkTheme(context)
    ? Theme.of(context).colorScheme.surface
    : Colors.transparent;

/// 表头：只在宽屏出现；屏幕阅读器跳过（每行自己报列名）。
class DiscoveryResourceTableHeader extends StatelessWidget {
  const DiscoveryResourceTableHeader({required this.columns, super.key});

  final DiscoveryResourceColumns columns;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = context.fushiType.bodySmall.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    Widget cell(String text, double width) => SizedBox(
      width: _columnWidth(context, width),
      child: Text(text, textAlign: TextAlign.end, maxLines: 1, style: style),
    );
    return ExcludeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          spacing: _kColumnGap,
          children: <Widget>[
            const Spacer(),
            if (columns.size) cell(t.discovery_column_size, 84),
            if (columns.seeders) cell(t.discovery_column_seeders, 84),
            if (columns.date) cell(t.discovery_column_date, 92),
            SizedBox(width: columns._actionExtent),
          ],
        ),
      ),
    );
  }
}

/// 一行资源。
class DiscoveryResourceRow extends StatelessWidget {
  const DiscoveryResourceRow({
    required this.title,
    required this.source,
    required this.wide,
    this.columns = const DiscoveryResourceColumns(),
    this.leading,
    this.tags = const <Widget>[],
    this.notes = const <String>[],
    this.sizeText,
    this.seeders,
    this.leechers,
    this.dateText,
    this.status,
    this.statusIsError = false,
    this.statusKey,
    this.progress,
    this.showProgress = false,
    this.actions = const <Widget>[],
    this.onTap,
    this.focusId,
    this.dimmed = false,
    super.key,
  });

  final String title;

  /// 来源展示名。
  final String source;
  final bool wide;
  final DiscoveryResourceColumns columns;

  /// 宽屏 42 宽的封面 / 标记；窄屏有封面才传。
  final Widget? leading;
  final List<Widget> tags;

  /// 跟在来源后面的附注。
  final List<String> notes;
  final String? sizeText;
  final int? seeders;
  final int? leechers;
  final String? dateText;

  /// 下载状态一句话；接在来源后面。
  final String? status;
  final bool statusIsError;

  /// 副行的 key：测试据此认下载状态，不影响行本身的身份（状态变化不重挂整行）。
  final Key? statusKey;

  /// 0–1；null 且 [showProgress] 时是不确定进度。
  final double? progress;
  final bool showProgress;

  /// 行尾动作，从左到右；宽屏每枚占一格（见 [DiscoveryResourceColumns.actionSlots]）。
  final List<Widget> actions;
  final VoidCallback? onTap;
  final FushiFocusId? focusId;

  /// 无人做种：整行变淡。
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color quiet = scheme.onSurfaceVariant;
    final TextStyle small = context.fushiType.bodyMedium.copyWith(
      height: 1.35,
      color: quiet,
    );
    final int? seeders = this.seeders;
    final int? leechers = this.leechers;
    final String? seedersLabel = seeders == null
        ? null
        : leechers == null
        ? t.discovery_seeders_count(n: seeders)
        : t.discovery_seeders_leechers(seeders: seeders, leechers: leechers);
    final String? status = this.status;
    // 窄屏：大小用正文色打头，来源、做种、日期跟在后面。
    final Widget meta = Text.rich(
      key: statusKey,
      TextSpan(
        children: <InlineSpan>[
          if (!wide && sizeText != null) ...<InlineSpan>[
            TextSpan(
              text: sizeText,
              style: small.tabular.copyWith(
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const TextSpan(text: ' · '),
          ],
          TextSpan(
            text: <String>[
              source,
              if (!wide && seedersLabel != null) seedersLabel,
              if (!wide && dateText != null) dateText!,
              ...notes,
            ].join(' · '),
          ),
          if (status != null)
            TextSpan(
              text: ' · $status',
              style: TextStyle(
                color: statusIsError ? scheme.error : scheme.primary,
              ),
            ),
        ],
      ),
      style: small,
    );
    final Widget text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          style: context.fushiType.titleMedium.copyWith(
            height: 1.35,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        if (tags.isEmpty)
          meta
        else
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[...tags, meta],
          ),
        if (showProgress)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 2),
            child: FushiLinearProgressIndicator(
              value: progress,
              minHeight: 4,
              wavy: false,
            ),
          ),
      ],
    );
    Widget cell(
      String? value,
      double width, {
      bool strong = false,
      String? semanticLabel,
    }) => SizedBox(
      width: _columnWidth(context, width),
      child: Text(
        value ?? '',
        semanticsLabel: semanticLabel,
        textAlign: TextAlign.end,
        maxLines: 2,
        style: context.fushiType.bodyMedium.tabular.copyWith(
          fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
          color: strong ? scheme.onSurface : quiet,
        ),
      ),
    );
    final Widget? leading = this.leading;
    final Widget row = Row(
      spacing: wide ? _kColumnGap : 12,
      children: <Widget>[
        if (leading != null)
          SizedBox(width: 42, child: Center(heightFactor: 1, child: leading)),
        Expanded(child: text),
        if (wide && columns.size) cell(sizeText, 84, strong: true),
        if (wide && columns.seeders)
          cell(
            seeders == null
                ? null
                : leechers == null
                ? '$seeders'
                : '$seeders / $leechers',
            84,
            semanticLabel: seedersLabel,
          ),
        if (wide && columns.date) cell(dateText, 92),
        ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: wide ? columns._actionExtent : 0,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              // 每枚各占一格、在格里居中：只约束整块的话，按钮比一格窄时，
              // 一枚的行与两枚的行会差出半格的余量。
              for (final Widget action in actions)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: wide ? _kActionExtent : 0,
                  ),
                  child: Center(widthFactor: 1, heightFactor: 1, child: action),
                ),
            ],
          ),
        ),
      ],
    );
    return Opacity(
      opacity: dimmed ? 0.5 : 1,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 1,
            child: ColoredBox(color: discoveryRuleColor(context)),
          ),
          FushiCard(
            color: Colors.transparent,
            borderColor: discoveryFlatBorder(context),
            borderRadius: BorderRadius.circular(FushiRadii.controlValue),
            padding: EdgeInsets.symmetric(vertical: wide ? 8 : 12),
            pressScale: false,
            focusId: focusId,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: wide ? 59 : 48),
              child: row,
            ),
          ),
        ],
      ),
    );
  }
}

/// 结果行行首：源给了封面就放封面，否则一枚 M3E 多边形 + 来源首字（墨水屏描边）。
class DiscoveryResourceLeading extends StatelessWidget {
  const DiscoveryResourceLeading({
    required this.cover,
    required this.source,
    required this.shapeIndex,
    this.square = false,
    super.key,
  });

  final ImageProvider? cover;
  final String source;

  /// 决定用哪一种多边形；同一来源恒定。
  final int shapeIndex;

  /// 游戏：方形裁切；书 / 漫画是 2:3 书封。
  final bool square;

  @override
  Widget build(BuildContext context) {
    final ImageProvider? cover = this.cover;
    if (cover != null) {
      return ShelfCoverMaterialScope(
        material: square
            ? ShelfCoverMaterial.glossyPoster
            : ShelfCoverMaterial.glossyBook,
        child: SizedBox(
          width: 42,
          height: square ? 42 : 60,
          child: ShelfCoverFrame(
            density: ShelfCoverDensity.compact,
            child: DiscoveryImageCover(image: cover),
          ),
        ),
      );
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: eink
            ? Colors.transparent
            : fushiNeutralTagColors(context).background,
        shape: MaterialShapeBorder(
          shape:
              kNavRailFallbackShapes[shapeIndex %
                  kNavRailFallbackShapes.length],
          side: eink ? BorderSide(color: scheme.onSurface) : BorderSide.none,
        ),
      ),
      child: SizedBox.square(
        dimension: 42,
        child: Center(
          child: Text(
            source.characters.firstOrNull?.toUpperCase() ?? '',
            textScaler: TextScaler.noScaling,
            style: context.fushiType.titleSmall.copyWith(
              height: 1,
              fontWeight: FontWeight.w700,
              color: eink ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 加载中：与结果行同尺寸的骨架。
class DiscoveryResourceSkeleton extends StatelessWidget {
  const DiscoveryResourceSkeleton({
    required this.wide,
    this.rows = 6,
    super.key,
  });

  final bool wide;
  final int rows;

  @override
  Widget build(BuildContext context) => FushiSkeletonShimmer(
    child: Column(
      children: <Widget>[
        for (int i = 0; i < rows; i++)
          Container(
            height: 76,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: discoveryRuleColor(context)),
              ),
            ),
            child: Row(
              spacing: _kColumnGap,
              children: <Widget>[
                if (wide)
                  const FushiSkeleton(
                    width: 42,
                    height: 58,
                    borderRadius: BorderRadius.all(Radius.circular(4)),
                  ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: <Widget>[
                      FushiSkeleton.line(
                        widthFactor: i.isEven ? 0.62 : 0.48,
                        height: 14,
                      ),
                      FushiSkeleton.line(widthFactor: 0.3),
                    ],
                  ),
                ),
                if (wide)
                  for (final double width in const <double>[84, 84, 92])
                    SizedBox(
                      width: width,
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FushiSkeleton.line(widthFactor: 0.7),
                      ),
                    ),
                const FushiSkeleton(width: 28, height: 28, circle: true),
              ],
            ),
          ),
      ],
    ),
  );
}
