import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 把来源自己的进度画法与正文 slivers 装进详情版式（封面、标题、百分比、摘要、
/// 动作按钮由版式出）。
typedef DownloadTaskDetailFrame =
    Widget Function({Widget? progressBar, required List<Widget> slivers});

/// 来源自己排详情正文；拿到 [frame] 后把自己的部分填进去。
typedef DownloadTaskDetailBuilder =
    Widget Function(BuildContext context, DownloadTaskDetailFrame frame);

/// 任务详情：列表右侧的面板与窄屏整页共用同一份内容（同一张 [DownloadTaskCard]
/// 的数据）。
///
/// 自上而下：封面 + 标题 + 来源；大号百分比 + 速度与剩余时间；进度条（BT 任务是
/// 分片条）；摘要（阶段）；动作按钮；来源的正文。
///
/// 与设计系统无关：排版两套共用，按钮 / 进度条走公共组件各自分外观。
class DownloadTaskDetailView extends StatelessWidget {
  const DownloadTaskDetailView({
    required this.card,
    required this.quickAction,
    required this.menuActions,
    required this.onMenuAction,
    required this.inPanel,
    this.onClose,
    super.key,
  });

  final DownloadTaskCard card;
  final DownloadTaskQuickAction? quickAction;
  final List<DownloadTaskMenuAction> menuActions;
  final ValueChanged<String> onMenuAction;

  /// 面板：高度随内容收缩、自带关闭按钮；整页：占满、返回键在页面顶栏。
  final bool inPanel;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final DownloadTaskDetailBuilder? builder = card.detailBuilder;
    if (builder != null) {
      return builder(
        context,
        ({Widget? progressBar, required List<Widget> slivers}) =>
            _frame(context, progressBar: progressBar, slivers: slivers),
      );
    }
    final Widget? details = card.details;
    return _frame(
      context,
      slivers: <Widget>[
        if (details != null)
          SliverToBoxAdapter(
            child: DefaultTextStyle.merge(
              style: context.fushiType.bodyMedium,
              child: details,
            ),
          ),
      ],
    );
  }

  Widget _frame(
    BuildContext context, {
    required List<Widget> slivers,
    Widget? progressBar,
  }) {
    final double pad = inPanel ? 24 : 16;
    return CustomScrollView(
      key: ValueKey<String>('download-task-detail-${card.taskId}'),
      primary: inPanel ? false : null,
      shrinkWrap: inPanel,
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, inPanel ? pad : 8, pad, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _header(context),
                if (card.problem case final String problem) ...<Widget>[
                  const SizedBox(height: 16),
                  Text(
                    problem,
                    key: ValueKey<String>(
                      'download-task-detail-problem-${card.taskId}',
                    ),
                    style: context.fushiType.bodyMedium.copyWith(
                      color: downloadTaskToneColor(
                        context,
                        DownloadTaskTone.error,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                _progress(context, progressBar),
                if (card.summary != null) ...<Widget>[
                  const SizedBox(height: 14),
                  card.summary!,
                ],
                ..._actions(context),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
        for (final Widget sliver in slivers)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: sliver,
          ),
        SliverToBoxAdapter(
          child: SizedBox(
            height: inPanel ? pad : 24 + MediaQuery.paddingOf(context).bottom,
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final String? subtitle = card.subtitle?.trim();
    final DownloadTransferMethod? method = card.method;
    final TextStyle meta = context.fushiType.bodyMedium.copyWith(
      color: roles.secondaryLabel,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DownloadTaskCoverThumb(
          url: card.coverUrl,
          width: 76,
          radius: const BorderRadius.all(Radius.circular(8)),
          fallback: DownloadTaskGlyph(width: 76, icon: card.leading),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                card.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.titleLargeEmphasized,
              ),
              if (subtitle != null && subtitle.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: meta,
                ),
              ],
              if (method != null) ...<Widget>[
                const SizedBox(height: 8),
                DownloadSourceTags(
                  method: method,
                  external: card.externalSource,
                ),
              ],
            ],
          ),
        ),
        if (onClose != null)
          FushiIconButton(
            key: const ValueKey<String>('download-task-detail-close'),
            tooltip: t.dialog_close,
            icon: FushiIcons.close,
            onTap: onClose,
          ),
      ],
    );
  }

  Widget _progress(BuildContext context, Widget? progressBar) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final DownloadTaskTone tone = card.tone ?? DownloadTaskTone.neutral;
    final double? progress = card.progress?.clamp(0, 1).toDouble();
    final bool showPercent = progress != null && progress < 1;
    final TextStyle meta = context.fushiType.bodyMedium.tabular.copyWith(
      color: roles.secondaryLabel,
    );
    final String side = <String>[
      if (showPercent) card.status,
      if (card.speed != null) card.speed!,
      if (card.remaining != null)
        t.download_task_time_left(time: card.remaining!),
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: <Widget>[
            Text(
              showPercent ? downloadTaskPercentLabel(progress) : card.status,
              key: ValueKey<String>(
                'download-task-detail-progress-${card.taskId}',
              ),
              style: showPercent
                  ? context.fushiType.displayMediumEmphasized.tabular.copyWith(
                      height: 1.1,
                    )
                  : context.fushiType.headlineSmallEmphasized,
            ),
            if (side.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(side, style: meta),
              ),
          ],
        ),
        if (card.metrics.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            card.metrics
                .map((DownloadTaskMetric metric) => metric.text)
                .join(' · '),
            style: context.fushiType.bodySmall.tabular.copyWith(
              color: roles.secondaryLabel,
            ),
          ),
        ],
        if (progressBar != null) ...<Widget>[
          const SizedBox(height: 12),
          progressBar,
        ] else if (showPercent) ...<Widget>[
          const SizedBox(height: 12),
          FushiLinearProgressIndicator(
            value: progress,
            minHeight: 6,
            wavy: false,
            color: downloadTaskToneColor(context, tone),
          ),
        ],
        if (card.notice case final String notice) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            notice,
            style: context.fushiType.bodySmall.copyWith(
              color: downloadTaskToneColor(context, DownloadTaskTone.warning),
            ),
          ),
        ],
      ],
    );
  }

  /// 主操作与菜单动作平铺成按钮；优先级三档之类只进「⋯」。
  List<Widget> _actions(BuildContext context) {
    final DownloadTaskQuickAction? quick = quickAction;
    final List<DownloadTaskMenuAction> buttons = <DownloadTaskMenuAction>[
      for (final DownloadTaskMenuAction action in menuActions)
        // 与主操作同名的（重新入库 / 继续）不画第二颗。
        if (!action.menuOnly &&
            !action.destructive &&
            action.label != quick?.tooltip)
          action,
    ];
    final List<DownloadTaskMenuAction> rest = <DownloadTaskMenuAction>[
      for (final DownloadTaskMenuAction action in menuActions)
        if (action.menuOnly || action.destructive) action,
    ];
    final bool emphasized = buttons.any(
      (DownloadTaskMenuAction action) => action.emphasized,
    );
    if (quick == null && buttons.isEmpty && rest.isEmpty) {
      return const <Widget>[];
    }
    Widget button({
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
      required bool filled,
      Key? key,
    }) {
      final Widget iconWidget = FushiIcon(icon, size: 18);
      final Widget text = Text(label, maxLines: 1);
      return filled
          ? FushiFilledButton.icon(
              key: key,
              size: FushiButtonSize.s,
              onPressed: onPressed,
              icon: iconWidget,
              label: text,
            )
          : FushiFilledButton.tonalIcon(
              key: key,
              size: FushiButtonSize.s,
              onPressed: onPressed,
              icon: iconWidget,
              label: text,
            );
    }

    ValueKey<String> keyOf(DownloadTaskMenuAction action) => ValueKey<String>(
      'download-task-detail-action-${card.taskId}-${action.id}',
    );
    return <Widget>[
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final DownloadTaskMenuAction action in buttons)
            if (action.emphasized)
              button(
                key: keyOf(action),
                icon: action.icon,
                label: action.label,
                onPressed: () => onMenuAction(action.id),
                filled: true,
              ),
          if (quick != null)
            button(
              key: ValueKey<String>(
                'download-task-detail-quick-${card.taskId}',
              ),
              icon: quick.icon,
              label: quick.tooltip,
              onPressed: quick.onPressed,
              filled: !emphasized,
            ),
          for (final DownloadTaskMenuAction action in buttons)
            if (!action.emphasized)
              button(
                key: keyOf(action),
                icon: action.icon,
                label: action.label,
                onPressed: () => onMenuAction(action.id),
                filled: false,
              ),
          if (rest.isNotEmpty)
            FushiOverflowMenu<String>(
              key: ValueKey<String>('download-task-detail-menu-${card.taskId}'),
              tooltip: t.common_more_actions,
              onSelected: onMenuAction,
              items: <PopupMenuEntry<String>>[
                for (final DownloadTaskMenuAction action in rest)
                  FushiPopupMenuItem<String>(
                    value: action.id,
                    icon: action.icon,
                    label: action.label,
                    selected: action.selected,
                    color: action.destructive
                        ? downloadTaskToneColor(context, DownloadTaskTone.error)
                        : null,
                  ),
              ],
            ),
        ],
      ),
    ];
  }
}

/// 详情正文里的「名称　值」行：名称一列对齐，值可换行。[value] 为空的行不画。
///
/// 与设计系统无关：纯文字排版。
class DownloadTaskDetailRows extends StatelessWidget {
  const DownloadTaskDetailRows({required this.rows, super.key});

  final List<(String label, String? value)> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final (String label, String? value) in rows)
        if (value != null && value.trim().isNotEmpty)
          DownloadTaskDetailRow(label: label, child: Text(value.trim())),
    ],
  );
}

/// 一行「名称　值」，值可以是控件（优先级下拉）。
///
/// 与设计系统无关：纯排版。
class DownloadTaskDetailRow extends StatelessWidget {
  const DownloadTaskDetailRow({
    required this.label,
    required this.child,
    super.key,
  });

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = context.fushiType.bodyMedium.tabular;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: style.copyWith(
                color: FushiRoleColors.of(context).secondaryLabel,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: DefaultTextStyle.merge(style: style, child: child),
          ),
        ],
      ),
    );
  }
}
