import 'dart:async' show unawaited;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/download_tasks/download_page_skin.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_task_detail_view.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ContextMenuTrigger;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme, isGlassDesign;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show fushiMenuAnchorPosition, fushiMenuPointerPosition, showFushiMenu;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';

/// 任务的状态色调（M3E：下载中 primary、暂停中性、完成 tertiary、出错 error；
/// Apple 落到强调色 / 系统绿 / 系统红 / 次级灰）。
enum DownloadTaskTone {
  active,
  paused,
  completed,

  /// 结论成立但有待用户核对的事（已完成任务在后端里数据不完整——待校验）。
  warning,
  error,
  neutral,
}

/// 任务行副标题里的一项指标（大小 / 分享率 / 已收字节……）。速度与剩余时间各有
/// 自己的列（[DownloadTaskCard.speed] / [DownloadTaskCard.remaining]），不放这里。
class DownloadTaskMetric {
  const DownloadTaskMetric({required this.label, this.tooltip});

  final String label;

  /// 指标的含义：副标题里写成「分享率 1.42」；null = [label] 自明（字节量）。
  final String? tooltip;

  String get text => tooltip == null ? label : '$tooltip $label';
}

/// 行尾的主操作（暂停 / 继续 / 重试 / 补对齐文件……）。
class DownloadTaskQuickAction {
  const DownloadTaskQuickAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.key,
    this.labelled = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Key? key;

  /// 画成带文字的按钮（要用户处理的事把动作直接写出来）；false = 图标钮。
  /// 有 [DownloadTaskCard.problem] 的行一律带文字。
  final bool labelled;
}

/// 「⋯」菜单里的一项。[destructive] 的项用 error 色。
///
/// [id] 是这一项的稳定动作身份：菜单弹出后任务状态仍会实时刷新，[menuActions]
/// 可能整组换掉（多了「补对齐」、busy 时清空……）。菜单值只带 [id]，选中时回到
/// **当前**的 [DownloadTaskCard.menuActions] 里按 [id] 找动作——找不到（能力已
/// 消失 / 任务正忙）就什么都不做，绝不按旧下标映射到新列表里的别的动作
/// （HBK-AUDIT-036：旧「删除」被重映射成「补对齐」）。
class DownloadTaskMenuAction {
  const DownloadTaskMenuAction({
    required this.id,
    required this.icon,
    required this.label,
    required this.onSelected,
    this.destructive = false,
    this.selected = false,
    this.emphasized = false,
    this.menuOnly = false,
  });

  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onSelected;
  final bool destructive;

  /// 当前值（优先级三档里正在生效的那一档）：菜单里打勾。
  final bool selected;

  /// 详情里画成主色按钮（边下边播）。
  final bool emphasized;

  /// 只出现在菜单里，详情的按钮排不画（优先级三档、错误详情）。
  final bool menuOnly;
}

/// 状态色调 → 强调色（进度条 / 状态字）。
Color downloadTaskToneColor(BuildContext context, DownloadTaskTone tone) =>
    DownloadPageSkin.of(context).toneColor(context, tone);

/// 任务行能放下几列（由任务浏览器按列表宽度定）。
enum DownloadTaskColumns {
  /// 窄屏：状态 / 速度 / 剩余时间并进副标题，行尾只留一个动作。
  compact,

  /// 状态、速度各一列。
  medium,

  /// 再加剩余时间一列。
  full,
}

/// 同一张 [DownloadTaskCard] 画成什么。
enum DownloadTaskPresentation {
  /// 列表里的一行。
  row,

  /// 列表右侧的详情面板（带关闭按钮）。
  panel,

  /// 窄屏的整页详情（返回键由页面的顶栏给）。
  page,
}

/// 任务浏览器替每一行备好的通用动作（从 [DownloadTaskEntry.actions] 派生）。
///
/// 来源自己给了主操作 / 同 id 的菜单项时以来源为准；没给的（远端、互联、直链、
/// 转录……）用这里的补上，每条任务行上都直接有它支持的动作，不必进多选。
class DownloadTaskFallbackActions {
  const DownloadTaskFallbackActions({
    this.transport = const <DownloadTaskMenuAction>[],
    this.manage = const <DownloadTaskMenuAction>[],
  });

  static const DownloadTaskFallbackActions none = DownloadTaskFallbackActions();

  /// 暂停 / 继续 / 重试（都没有时是取消）：第一个当主操作。来源自带主操作时整组不用。
  final List<DownloadTaskMenuAction> transport;

  /// 取消 / 移出列表 / 删除：进菜单。
  final List<DownloadTaskMenuAction> manage;
}

/// 浏览器给行 / 详情的呈现参数。不在浏览器里（单独一张卡）时没有这一层，按中等
/// 列宽的一行画。
class DownloadTaskCardScope extends InheritedWidget {
  const DownloadTaskCardScope({
    required super.child,
    super.key,
    this.columns = DownloadTaskColumns.medium,
    this.presentation = DownloadTaskPresentation.row,
    this.selected = false,
    this.onOpen,
    this.onClose,
    this.fallback = DownloadTaskFallbackActions.none,
  });

  final DownloadTaskColumns columns;
  final DownloadTaskPresentation presentation;

  /// 这一行的详情正开着。
  final bool selected;

  /// 打开这条任务的详情；null = 宿主不接详情。
  final VoidCallback? onOpen;

  /// 关掉详情面板（只在 [DownloadTaskPresentation.panel] 下有）。
  final VoidCallback? onClose;
  final DownloadTaskFallbackActions fallback;

  static DownloadTaskCardScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DownloadTaskCardScope>();

  /// 回调每次重建都是新闭包；行跟着列表一起重建，恒通知即可。
  @override
  bool updateShouldNotify(DownloadTaskCardScope oldWidget) => true;
}

/// 任务行 / 组头行首的小海报（2:3）。没有封面或加载失败时退回 [fallback]。
class DownloadTaskCoverThumb extends StatelessWidget {
  const DownloadTaskCoverThumb({
    required this.url,
    required this.fallback,
    this.width = 32,
    this.radius = FushiM3eShape.smallRadius,
    super.key,
  });

  final String? url;
  final Widget fallback;
  final double width;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final String value = url?.trim() ?? '';
    if (value.isEmpty) return fallback;
    final double height = width * 10 / 7;
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: width,
        height: height,
        child: ColoredBox(
          color: FushiDesignTokens.of(context).surfaces.group,
          child: PortraitCoverImage(
            image: AppCachedHttpImage(value),
            errorBuilder: (_) => fallback,
          ),
        ),
      ),
    );
  }
}

/// 一条下载任务：每个下载来源都用这一张。
///
/// 画成什么由 [DownloadTaskCardScope.presentation] 定：
/// - 列表行：封面、标题、副标题（资源 / 来源 / 指标，要处理的写原因）、进度条，
///   状态 / 速度 / 剩余时间各占一列，行尾主操作 +「⋯」；窄屏三列并进副标题。
/// - 详情（面板 / 整页）：[DownloadTaskDetailView]，同一份数据加上 [summary]、
///   [details] 与来源自己的 [detailBuilder]。
///
/// 点一行 = 打开详情；长按 / 右键 / 菜单键 / Shift+F10 = 行菜单。
///
/// @design dual
/// Fushi / 墨水屏：平铺行（行间分隔线由浏览器画）；Apple：inset 分组行，整行一个
/// 焦点停靠点，Enter = 主操作、Space = 详情。
class DownloadTaskCard extends StatefulWidget {
  const DownloadTaskCard({
    required this.taskId,
    required this.title,
    required this.status,
    super.key,
    this.details,
    this.detailBuilder,
    this.subtitle,
    this.progress,
    this.statusCarriesProgress = false,
    this.speed,
    this.remaining,
    this.problem,
    this.notice,
    this.leading,
    this.tone,
    this.metrics = const <DownloadTaskMetric>[],
    this.quickAction,
    this.menuActions = const <DownloadTaskMenuAction>[],
    this.busy = false,
    this.method,
    this.externalSource = false,
    this.summary,
    this.coverUrl,
  });

  final String taskId;
  final String title;

  /// 短状态（「下载中」「排队中」）；百分比由卡片自己接。
  final String status;

  /// 资源名 / 来源 / 设备等一句话。
  final String? subtitle;
  final double? progress;

  /// [status] 自己已经写了百分比（「停在 62%」），卡片不再接一遍。
  final bool statusCarriesProgress;

  /// 状态与百分比合成的一句（列表的状态列、窄屏副标题）。
  String get statusText {
    final double? value = progress?.clamp(0, 1).toDouble();
    if (statusCarriesProgress || value == null || value <= 0 || value >= 1) {
      return status;
    }
    return '$status ${(value * 100).round()}%';
  }

  /// 此刻的速度（「8.4 MB/s」，做种写「↑ 1.8 MB/s」）；没在传输时为 null。
  final String? speed;

  /// 剩余时间（「1 分钟」）；算不出时为 null。
  final String? remaining;

  /// 要用户处理的原因：代替副标题用错误色写在行上，状态列让位给动作。
  final String? problem;

  /// 不是错误、但要让人看见的一句（远端「显示的是上次取到的进度」）：接在副标题
  /// 前面，警示色。
  final String? notice;
  final Widget? leading;

  /// null = 来源没给状态语义：中性。
  final DownloadTaskTone? tone;
  final List<DownloadTaskMetric> metrics;
  final DownloadTaskQuickAction? quickAction;
  final List<DownloadTaskMenuAction> menuActions;

  /// 任务上有动作在跑：不补通用动作（来源自己的菜单此时也是空的）。
  final bool busy;

  /// 这条任务实际走的传输方式（BT / 直链 / 扩展源）；null = 不是下载（如转录
  /// 任务），不画方式标签。
  final DownloadTransferMethod? method;

  /// 内容来自第三方站点：方式标签旁多一枚「外部来源」。
  final bool externalSource;

  /// 详情里进度条下的摘要（转录的阶段轨、视频任务的阶段）。
  final Widget? summary;

  /// 详情正文；[detailBuilder] 非空时由它决定怎么排。
  final Widget? details;

  /// 来源自己排详情正文（BT 任务的分片条 + 总览 / 文件 / 节点 / Tracker）。
  final DownloadTaskDetailBuilder? detailBuilder;

  /// 作品海报（远端 URL）。
  final String? coverUrl;

  @override
  State<DownloadTaskCard> createState() => _DownloadTaskCardState();
}

class _OpenDetailIntent extends Intent {
  const _OpenDetailIntent();
}

class _OpenMenuIntent extends Intent {
  const _OpenMenuIntent();
}

class _DownloadTaskCardState extends State<DownloadTaskCard> {
  late final FocusNode _focusNode = FocusNode(
    debugLabel: 'download-task-${widget.taskId}',
  );
  bool _focused = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  DownloadTaskFallbackActions get _fallback => widget.busy
      ? DownloadTaskFallbackActions.none
      : DownloadTaskCardScope.maybeOf(context)?.fallback ??
            DownloadTaskFallbackActions.none;

  DownloadTaskQuickAction? get _quickAction {
    if (widget.quickAction != null) return widget.quickAction;
    final DownloadTaskMenuAction? first = _fallback.transport.firstOrNull;
    if (first == null) return null;
    return DownloadTaskQuickAction(
      key: ValueKey<String>('download-task-quick-${first.id}-${widget.taskId}'),
      icon: first.icon,
      tooltip: first.label,
      onPressed: () => _dispatchMenuAction(first.id),
    );
  }

  /// 此刻全部菜单动作：来源给的在前，通用的补在后面（同 id 以来源为准）。
  List<DownloadTaskMenuAction> get _menuActions {
    final Set<String> own = <String>{
      for (final DownloadTaskMenuAction action in widget.menuActions) action.id,
    };
    final DownloadTaskFallbackActions fallback = _fallback;
    return <DownloadTaskMenuAction>[
      ...widget.menuActions,
      if (widget.quickAction == null)
        for (final DownloadTaskMenuAction action in fallback.transport)
          if (!own.contains(action.id)) action,
      for (final DownloadTaskMenuAction action in fallback.manage)
        if (!own.contains(action.id)) action,
    ];
  }

  /// 按稳定 [DownloadTaskMenuAction.id] 在**当前**动作表里派发；动作已不可用
  /// （能力消失、任务进入 busy 时整表清空）就丢弃这次选择。
  void _dispatchMenuAction(String id) {
    if (!mounted) return;
    for (final DownloadTaskMenuAction action in _menuActions) {
      if (action.id == id) {
        action.onSelected();
        return;
      }
    }
  }

  List<PopupMenuEntry<String>> _menuItems(
    List<DownloadTaskMenuAction> actions,
  ) => <PopupMenuEntry<String>>[
    for (final DownloadTaskMenuAction action in actions)
      FushiPopupMenuItem<String>(
        key: ValueKey<String>(
          'download-task-menu-item-${widget.taskId}-${action.id}',
        ),
        value: action.id,
        icon: action.icon,
        label: action.label,
        selected: action.selected,
        color: action.destructive
            ? downloadTaskToneColor(context, DownloadTaskTone.error)
            : null,
      ),
  ];

  static const String _kDetailMenuId = '__open-detail';

  Future<void> _openMenu({Offset? at}) async {
    final VoidCallback? open = DownloadTaskCardScope.maybeOf(context)?.onOpen;
    final List<DownloadTaskMenuAction> actions = _menuActions;
    if (actions.isEmpty && open == null) return;
    final String? id = await showFushiMenu<String>(
      context: context,
      positionBuilder: at != null
          ? fushiMenuPointerPosition(at)
          : fushiMenuAnchorPosition(context),
      items: <PopupMenuEntry<String>>[
        if (open != null)
          FushiPopupMenuItem<String>(
            value: _kDetailMenuId,
            icon: FushiIcons.info,
            label: t.download_task_details,
          ),
        ..._menuItems(actions),
      ],
    );
    if (id == null || !mounted) return;
    if (id == _kDetailMenuId) {
      DownloadTaskCardScope.maybeOf(context)?.onOpen?.call();
      return;
    }
    _dispatchMenuAction(id);
  }

  @override
  Widget build(BuildContext context) {
    final DownloadTaskCardScope? scope = DownloadTaskCardScope.maybeOf(context);
    final DownloadTaskPresentation presentation =
        scope?.presentation ?? DownloadTaskPresentation.row;
    if (presentation != DownloadTaskPresentation.row) {
      return DownloadTaskDetailView(
        card: widget,
        quickAction: _quickAction,
        menuActions: _menuActions,
        onMenuAction: _dispatchMenuAction,
        inPanel: presentation == DownloadTaskPresentation.panel,
        onClose: scope?.onClose,
      );
    }
    return _buildRow(context, scope);
  }

  // ───────────── 列表行 ─────────────

  double? get _progress => widget.progress?.clamp(0, 1).toDouble();

  /// 进度只在没做完、也没卡在错误上时有意义。
  bool get _showsProgress {
    final double? progress = _progress;
    return progress != null && progress < 1;
  }

  Widget _buildRow(BuildContext context, DownloadTaskCardScope? scope) {
    final DownloadTaskColumns columns =
        scope?.columns ?? DownloadTaskColumns.medium;
    final bool compact = columns == DownloadTaskColumns.compact;
    final bool apple = isGlassDesign(context);
    final bool eink = isEinkTheme(context);
    final double inset = apple
        ? FushiAppleMetrics.of(context).rowHorizontal
        : kDownloadTaskRowInset;
    final VoidCallback? open = scope?.onOpen;
    final bool selected = scope?.selected ?? false;
    final DownloadTaskQuickAction? quick = _quickAction;
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: compact ? 84 : 74),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          inset,
          compact ? 10 : 7,
          compact ? inset / 2 : inset / 4,
          compact ? 10 : 7,
        ),
        child: Row(
          children: <Widget>[
            _buildLeading(context, compact ? 44 : 42),
            const SizedBox(width: 14),
            Expanded(child: _buildText(context, compact)),
            const SizedBox(width: 12),
            if (!compact && widget.problem == null)
              _buildColumns(context, columns),
            if (compact)
              ?_compactTrailing(context, quick)
            else
              ..._wideTrailing(context, quick),
          ],
        ),
      ),
    );
    final BorderRadius radius = apple
        ? BorderRadius.zero
        : const BorderRadius.all(Radius.circular(16));
    final Key tapKey = ValueKey<String>(
      'download-task-toggle-${widget.taskId}',
    );
    final Widget surface = eink
        ? Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: tapKey,
              canRequestFocus: false,
              borderRadius: radius,
              onTap: open,
              onLongPress: () => unawaited(_openMenu()),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    width: 2,
                    color: selected
                        ? Theme.of(context).colorScheme.outline
                        : Colors.transparent,
                  ),
                ),
                child: content,
              ),
            ),
          )
        : FushiPressScale(
            enabled: open != null,
            child: FushiAppleRow(
              key: tapKey,
              focusable: false,
              selected: selected,
              selectedBackground: apple
                  ? null
                  : Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: radius,
              onTap: open,
              onLongPress: () => unawaited(_openMenu()),
              child: content,
            ),
          );
    return FushiFocusRegistration(
      id: FushiFocusId('download-task-row-${widget.taskId}'),
      focusNode: _focusNode,
      child: FocusableActionDetector(
        focusNode: _focusNode,
        onShowFocusHighlight: (bool value) {
          if (mounted && value != _focused) setState(() => _focused = value);
        },
        shortcuts: <ShortcutActivator, Intent>{
          const SingleActivator(LogicalKeyboardKey.contextMenu):
              const _OpenMenuIntent(),
          const SingleActivator(LogicalKeyboardKey.f10, shift: true):
              const _OpenMenuIntent(),
          // Apple 整行一个停靠点（行尾按钮不收焦点）：Space 留给详情。别的外观
          // 行尾按钮自己可聚焦，Space 是它们的激活键，不在这里截。
          if (apple)
            const SingleActivator(LogicalKeyboardKey.space):
                const _OpenDetailIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              final VoidCallback? primary = quick?.onPressed;
              if (apple && primary != null) {
                primary();
              } else {
                open?.call();
              }
              return null;
            },
          ),
          _OpenDetailIntent: CallbackAction<_OpenDetailIntent>(
            onInvoke: (_) {
              open?.call();
              return null;
            },
          ),
          _OpenMenuIntent: CallbackAction<_OpenMenuIntent>(
            onInvoke: (_) {
              unawaited(_openMenu());
              return null;
            },
          ),
        },
        child: ContextMenuTrigger(
          onInvoke: (Offset position) => unawaited(_openMenu(at: position)),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                width: 2,
                color: _focused
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
              ),
            ),
            child: surface,
          ),
        ),
      ),
    );
  }

  Widget _buildLeading(BuildContext context, double width) =>
      DownloadTaskCoverThumb(
        url: widget.coverUrl,
        width: width,
        radius: const BorderRadius.all(Radius.circular(6)),
        fallback: DownloadTaskGlyph(width: width, icon: widget.leading),
      );

  Widget _buildText(BuildContext context, bool compact) {
    final bool problem = widget.problem != null;
    final DownloadTaskTone tone = widget.tone ?? DownloadTaskTone.neutral;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: compact
              ? context.fushiType.titleSmallEmphasized
              : context.fushiType.titleMediumEmphasized,
        ),
        const SizedBox(height: 2),
        if (widget.method case final DownloadTransferMethod method
            when !compact)
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) => Row(
              children: <Widget>[
                Flexible(
                  child: _DownloadTaskSubtitle(card: widget, compact: compact),
                ),
                const SizedBox(width: 8),
                // 标签文字长（译文 / 大字号）时自己折行，不把行撑出界。
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.6,
                  ),
                  child: DownloadSourceTags(
                    method: method,
                    external: widget.externalSource,
                    explains: false,
                  ),
                ),
              ],
            ),
          )
        else
          _DownloadTaskSubtitle(card: widget, compact: compact),
        if (_showsProgress && !problem) ...<Widget>[
          SizedBox(height: compact ? 6 : 5),
          FushiLinearProgressIndicator(
            value: _progress,
            color: downloadTaskToneColor(context, tone),
            minHeight: 4,
            wavy: false,
          ),
        ],
      ],
    );
  }

  Widget _buildColumns(BuildContext context, DownloadTaskColumns columns) {
    final TextStyle base = context.fushiType.bodyMedium.tabular;
    Widget cell(double width, String? text, TextStyle style, {String? label}) =>
        SizedBox(
          width: width,
          child: text == null
              ? null
              // 长语言的状态字等比缩小，不撑破列、不换行。
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    text,
                    maxLines: 1,
                    style: style,
                    semanticsLabel: label == null ? null : '$label $text',
                  ),
                ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        cell(
          112,
          widget.statusText,
          base.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 12),
        cell(92, widget.speed, base),
        if (columns == DownloadTaskColumns.full) ...<Widget>[
          const SizedBox(width: 12),
          cell(
            72,
            widget.remaining,
            base.copyWith(color: FushiRoleColors.of(context).secondaryLabel),
            label: t.download_task_eta,
          ),
        ],
        const SizedBox(width: 8),
      ],
    );
  }

  bool _labelled(DownloadTaskQuickAction quick) =>
      quick.labelled || widget.problem != null;

  List<Widget> _wideTrailing(
    BuildContext context,
    DownloadTaskQuickAction? quick,
  ) {
    final List<DownloadTaskMenuAction> actions = _menuActions;
    final bool apple = isGlassDesign(context);
    final List<Widget> children = <Widget>[
      if (quick == null)
        const SizedBox(width: 40)
      else if (_labelled(quick))
        FushiFilledButton.tonalIcon(
          key: quick.key,
          size: FushiButtonSize.s,
          onPressed: quick.onPressed,
          icon: FushiIcon(quick.icon, size: 18),
          label: Text(quick.tooltip, maxLines: 1),
        )
      else
        FushiIconButton(
          key: quick.key,
          tooltip: quick.tooltip,
          icon: quick.icon,
          size: 20,
          enabled: quick.onPressed != null,
          onTap: quick.onPressed,
        ),
      const SizedBox(width: 4),
      if (actions.isEmpty)
        const SizedBox(width: 40)
      else
        FushiOverflowMenu<String>(
          key: ValueKey<String>('download-task-menu-${widget.taskId}'),
          tooltip: t.common_more_actions,
          iconSize: 20,
          onSelected: _dispatchMenuAction,
          items: _menuItems(actions),
        ),
    ];
    if (!apple) return children;
    return <Widget>[
      for (final Widget child in children) ExcludeFocus(child: child),
    ];
  }

  Widget? _compactTrailing(
    BuildContext context,
    DownloadTaskQuickAction? quick,
  ) {
    if (quick == null) return null;
    final Widget button = _labelled(quick)
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: FushiTextButton(
              key: quick.key,
              onPressed: quick.onPressed,
              child: Text(
                quick.tooltip,
                maxLines: 2,
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
        : FushiIconButton(
            key: quick.key,
            tooltip: quick.tooltip,
            icon: quick.icon,
            size: 22,
            padTouchTarget: true,
            enabled: quick.onPressed != null,
            onTap: quick.onPressed,
          );
    return isGlassDesign(context) ? ExcludeFocus(child: button) : button;
  }
}

/// 平铺行的左右内缩：悬停 / 选中底比文字多出这一截，文字仍与组标题左对齐
/// （列表的页边相应少给这么多）。
const double kDownloadTaskRowInset = 12;

/// 没有封面的任务：封面大小的中性方块 + 类型图标。
class DownloadTaskGlyph extends StatelessWidget {
  const DownloadTaskGlyph({required this.width, this.icon, super.key});

  final double width;
  final Widget? icon;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Container(
      width: width,
      height: width * 10 / 7,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isEinkTheme(context) ? cs.surface : cs.surfaceContainerHighest,
        border: isEinkTheme(context) ? Border.all(color: cs.outline) : null,
        borderRadius: const BorderRadius.all(Radius.circular(6)),
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: cs.onSurfaceVariant, size: width * 0.5),
        child: icon ?? const FushiIcon(FushiIcons.downloading),
      ),
    );
  }
}

/// 行的第二行：要处理的写原因（错误色）；否则「提示 · 副标题 · 指标」，窄屏再把
/// 状态 / 速度 / 剩余时间与来源标签的文字版排在最前。
class _DownloadTaskSubtitle extends StatelessWidget {
  const _DownloadTaskSubtitle({required this.card, required this.compact});

  final DownloadTaskCard card;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final TextStyle base = context.fushiType.bodySmall.tabular.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
    );
    final String? problem = card.problem;
    if (problem != null) {
      return Text(
        problem,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: base.copyWith(
          color: downloadTaskToneColor(context, DownloadTaskTone.error),
        ),
      );
    }
    final Color warning = fushiStatusColor(context, FushiStatusTone.warning);
    final DownloadTransferMethod? method = card.method;
    final String? subtitle = card.subtitle?.trim();
    final List<InlineSpan> parts = <InlineSpan>[
      if (compact) TextSpan(text: card.statusText),
      if (compact && card.speed != null) TextSpan(text: card.speed),
      if (compact && card.remaining != null)
        TextSpan(text: t.download_task_time_left(time: card.remaining!)),
      if (card.notice != null)
        TextSpan(
          text: card.notice,
          style: TextStyle(color: warning),
        ),
      if (subtitle != null && subtitle.isNotEmpty) TextSpan(text: subtitle),
      for (final DownloadTaskMetric metric in card.metrics)
        TextSpan(text: metric.text),
      // 每条下载都标出方式与外部来源（所有者 2026-10-09）；窄屏放不下标签，写成字。
      if (compact && method != null) TextSpan(text: method.label),
      if (compact && card.externalSource)
        TextSpan(
          text: t.download_source_external,
          style: TextStyle(color: warning),
        ),
    ];
    return Text.rich(
      TextSpan(
        style: base,
        children: <InlineSpan>[
          for (int i = 0; i < parts.length; i++) ...<InlineSpan>[
            if (i > 0) const TextSpan(text: ' · '),
            parts[i],
          ],
        ],
      ),
      key: ValueKey<String>('download-task-meta-${card.taskId}'),
      maxLines: compact ? 2 : 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
