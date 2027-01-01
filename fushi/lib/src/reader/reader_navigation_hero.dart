/// 导航面板的主色块：小说、漫画、视频、音乐共用一份（2027-01-01 拍板「四个模块一个
/// 样子」）——说明现在在哪、进度多少，下面各模块再放能跳去的地方。
///
/// 只收数据，不认识任何模块；外观（主色块 / 分组卡 / 墨水屏描边）全部来自
/// [ReaderPanelHero]、[ReaderPanelCard] 与 [ReaderPanelHeroBar]。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show FushiJumpProgressMarks;

/// 面板可用高度低于它时色块收成单行，把高度让给列表（底部 sheet 半屏档 / 横屏手机）。
const double kReaderNavCompactHeroBelow = 560;

/// 一块导航色块。缺数据的项目整项不画，不留占位符：没有封面标题铺满整行，没有
/// [fraction] 不画百分比与进度条，[footer] 为空不画读数行。
class ReaderNavigationHero extends StatelessWidget {
  const ReaderNavigationHero({
    required this.title,
    this.subtitle,
    this.cover,
    this.coverAspectRatio = 45 / 64,
    this.fraction,
    this.percentDecimals = 0,
    this.showPercent = true,
    this.footer = const <Widget>[],
    this.jumpMarks,
    this.compact = false,
    super.key,
  });

  /// 现在在哪（章名 / 话名 / 集名 / 曲名）。
  final String title;

  /// 位置（第几章、第几集）或作者信息。
  final String? subtitle;

  final Widget? cover;
  final double coverAspectRatio;

  /// 进度 0..1；null = 还不知道。
  final double? fraction;

  /// 百分比的小数位：小说按全书算，一位小数才看得出在动；其余模块取整。
  final int percentDecimals;

  /// 音乐只画进度条，不画百分比。
  final bool showPercent;

  /// 进度条下的读数，两端对齐，最多三项。
  final List<Widget> footer;

  /// 「跳转记录」在进度条上的落点（0..1，返回点 / 前进点），只看不点。
  final ({List<double> back, List<double> forward})? jumpMarks;

  /// 单行档，见 [kReaderNavCompactHeroBelow]。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final double? value = fraction?.clamp(0.0, 1.0);
    final Widget? percent = value == null || !showPercent
        ? null
        : _Percent(value: value, decimals: percentDecimals, compact: compact);
    final Widget? bar = value == null ? null : _bar(value);
    return compact
        ? ReaderPanelCard(
            key: const ValueKey<String>('reader_nav_progress_card'),
            tone: ReaderPanelCardTone.emphasis,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: ReaderPanelHeroTitle(title: title, maxLines: 1),
                    ),
                    if (percent != null) ...<Widget>[
                      const SizedBox(width: 12),
                      percent,
                    ],
                  ],
                ),
                if (bar != null) ...<Widget>[const SizedBox(height: 8), bar],
              ],
            ),
          )
        : ReaderPanelHero(
            key: const ValueKey<String>('reader_nav_progress_card'),
            headline: ReaderPanelHeroTitle(title: title, subtitle: subtitle),
            cover: cover,
            coverAspectRatio: coverAspectRatio,
            trailing: percent,
            progress: bar,
            footer: footer,
          );
  }

  /// 进度条 + 跳转刻度。刻度比条高：上下溢出画，不改条占的高度，刻度出现 / 消失
  /// 不推挤下面的内容。
  Widget _bar(double value) {
    final Widget bar = ReaderPanelHeroBar(
      key: const ValueKey<String>('reader_nav_progress_bar'),
      value: value,
    );
    final ({List<double> back, List<double> forward})? marks = jumpMarks;
    if (marks == null || (marks.back.isEmpty && marks.forward.isEmpty)) {
      return bar;
    }
    return Stack(
      // 条在松约束下只有已读那一截宽：把外层的满宽原样传下去。
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: <Widget>[
        bar,
        Positioned(
          left: 0,
          right: 0,
          top: -5,
          bottom: -5,
          child: FushiJumpProgressMarks(
            back: marks.back,
            forward: marks.forward,
            tickHeight: 14,
          ),
        ),
      ],
    );
  }
}

/// 大号百分比，`%` 缩小一档。系统大字号下整体缩进上限宽度，不把标题挤没。
class _Percent extends StatelessWidget {
  const _Percent({
    required this.value,
    required this.decimals,
    required this.compact,
  });

  final double value;
  final int decimals;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final Color? color = compact ? null : ReaderPanelHero.foregroundOf(context);
    final TextStyle? number = (compact ? text.titleMedium : text.headlineMedium)
        ?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 140),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Text.rich(
          TextSpan(
            text: (value * 100).toStringAsFixed(decimals),
            children: <InlineSpan>[
              TextSpan(
                text: '%',
                style: (compact ? text.labelMedium : text.titleSmall)?.copyWith(
                  color: color,
                ),
              ),
            ],
          ),
          key: const ValueKey<String>('reader_nav_progress_percent'),
          maxLines: 1,
          style: number,
        ),
      ),
    );
  }
}
