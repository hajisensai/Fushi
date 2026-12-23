/// 首页「待发卡片」小组件（[HomeWidgetKind.pendingCards]，可选组件，默认不放；拍板台
/// OX0GaMWn7M：这个入口以前只在「设置 › 制卡 › Anki」里，常看 / 常删待发卡的人每次都
/// 要进设置找）。显示待发队列此刻的张数，点块本身进待发卡片列表——与设置页那一行、
/// 「已加入待发队列」提示上的「查看队列」、全局快捷键「打开待发卡片」同一个落点
/// （`openPendingMinesPage`）。
///
/// 外框走 [HomeWidgetFrame]（M3E 分区卡 / Apple 分区卡 / 海报色块由它按设计系统分），
/// 本文件只排内容层，与设计系统无关。
library;

import 'package:fushi_core/fushi_core.dart'
    show PendingMineRow, PendingMineStatus;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/home_widget_rows.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「待发卡片」小组件本体（只管画，数据由调用方给）。
///
/// - 有待发卡：张数大字 + 「等待发送」；矮格只留大字。
/// - 队列为空：一行「没有待发卡片」。
/// - [count] 为 null（首帧还没读到）：不画数字，免得先闪一个 0。
class HomePendingCardsPanel extends StatelessWidget {
  const HomePendingCardsPanel({
    super.key,
    required this.count,
    required this.onOpen,
    this.recent = const <PendingMineRow>[],
  });

  /// 待发张数；null = 还没读到。
  final int? count;
  final VoidCallback onOpen;

  /// 最近的待发卡（新的在前）：格子够高时列在张数下面。
  final List<PendingMineRow> recent;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool dense = homeWidgetIsDense(c.maxHeight);
        final int? n = count;
        return HomeWidgetFrame(
          key: const ValueKey<String>('home-pending-cards-panel'),
          tapKey: const ValueKey<String>('home-pending-cards-panel-open'),
          title: t.anki_pending_mines_title,
          icon: FushiIcons.cloudUpload,
          dense: dense,
          semanticLabel: n == null
              ? t.anki_pending_mines_title
              : '${t.anki_pending_mines_title}, '
                    '${n == 0 ? t.anki_pending_mines_empty : n}',
          onTap: onOpen,
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[...previous, ?current],
            ),
            // 内容在外框之下取色（[HomeWidgetStyle] 由 [HomeWidgetFrame] 提供）。
            child: Builder(
              key: ValueKey<String>(
                n == null ? 'loading' : (n == 0 ? 'empty' : 'count'),
              ),
              builder: (BuildContext context) =>
                  _body(context, n, dense: dense),
            ),
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context, int? n, {required bool dense}) {
    if (n == null) {
      return const SizedBox.expand();
    }
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    if (n == 0) {
      return HomeWidgetEmpty(
        icon: FushiIcons.check,
        color: style.accent,
        text: t.anki_pending_mines_empty,
        textKey: const ValueKey<String>('home-pending-cards-panel-empty'),
      );
    }
    final TextStyle caption = context.fushiType.bodySmall.copyWith(
      color: style.muted,
    );
    final Widget figure = HomeWidgetFigureWithLine(
      figure: HomeWidgetFigure(
        key: const ValueKey<String>('home-pending-cards-panel-count'),
        value: '$n',
      ),
      line: dense
          ? null
          : Text(
              t.anki_pending_mines_status_pending,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: caption,
            ),
      lineStyle: caption,
    );
    if (recent.isEmpty) return figure;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final double scale = MediaQuery.textScalerOf(context).scale(1);
        final double head = 58 * scale;
        final Widget list = HomeWidgetRowList(
          key: const ValueKey<String>('home-pending-cards-panel-list'),
          count: recent.length,
          columnMinWidth: 160,
          rowBuilder: (BuildContext context, int i, double height) {
            final PendingMineRow row = recent[i];
            final bool failed = row.status == PendingMineStatus.failed;
            final Color error = Theme.of(context).colorScheme.error;
            return HomeWidgetRow(
              title: row.expression,
              subtitle: row.reading.isEmpty ? null : row.reading,
              trailing: failed
                  ? FushiIcon(FushiIcons.error, size: 18, color: error)
                  : null,
            );
          },
        );
        final double row = kHomeWidgetRowMin * scale;
        final bool wide = homeWidgetIsWide(box.maxWidth);
        if (box.maxHeight < head + 8 + row * (wide ? 2 : 1)) {
          // 矮而宽：张数在起始侧，单词排在它旁边；一行都放不下时接成一句。
          if (!wide) return figure;
          return Row(
            children: <Widget>[
              SizedBox(width: 88 * scale, child: figure),
              const SizedBox(width: 12),
              Expanded(
                child: box.maxHeight >= row
                    ? Align(child: list)
                    : Text(
                        <String>[
                          for (final PendingMineRow r in recent) r.expression,
                        ].join(' · '),
                        key: const ValueKey<String>(
                          'home-pending-cards-panel-line',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption,
                      ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: head, child: figure),
            const SizedBox(height: 8),
            Expanded(child: list),
          ],
        );
      },
    );
  }
}
