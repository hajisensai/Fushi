import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:material_ui/material_ui.dart';

/// 面板宽（取自 mochi-compose 的 MochiConfirmationDialog，Apache-2.0）。
const double _kWidth = 270;
const double _kScreenMargin = 12;

/// 说明长过这么多字就不适合挤在小面板里，改用居中对话框。
const int _kMaxMessageLength = 140;

/// 在刚按下的按钮旁边问一句：上面一行小字说明，下面一行就是动作；点外面 / Esc /
/// 返回 = 取消。
///
/// 触发按钮取自 [FushiActionOrigin.current]，所以要在按钮回调的同步段里调用。拿不到
/// 触发按钮（从菜单、快捷键来的）或说明太长时返回 null，由调用方改用对话框。
///
/// 面、圆角与形变由 [FushiAnchoredPopover] 按设计系统分派；墨水屏直接出现，不形变。
Future<bool>? showFushiConfirmPopover({
  required String title,
  required String confirmLabel,
  String? message,
  bool destructive = false,
}) {
  final BuildContext? origin = FushiActionOrigin.current;
  if (origin == null ||
      title.length + (message?.length ?? 0) > _kMaxMessageLength) {
    return null;
  }
  final NavigatorState? navigator = Navigator.maybeOf(origin);
  final RenderObject? button = origin.findRenderObject();
  final Rect? anchor = fushiMenuRectIn(
    button is RenderBox ? button : null,
    navigator?.overlay?.context.findRenderObject(),
  );
  if (navigator == null || anchor == null) return null;
  final CapturedThemes themes = InheritedTheme.capture(
    from: origin,
    to: navigator.context,
  );
  Widget content(BuildContext context) => _ConfirmPanel(
    title: title,
    message: message,
    confirmLabel: confirmLabel,
    destructive: destructive,
  );
  return navigator
      .push<bool>(
        FushiAnchoredPopoverRoute<bool>(
          context: origin,
          builder: (BuildContext context) => themes.wrap(
            FushiAnchoredPopover(
              anchor: anchor,
              width: math.min(
                _kWidth,
                MediaQuery.sizeOf(context).width - 2 * _kScreenMargin,
              ),
              contentBuilder: content,
              flatBuilder: content,
            ),
          ),
        ),
      )
      .then((bool? ok) => ok ?? false);
}

class _ConfirmPanel extends StatelessWidget {
  const _ConfirmPanel({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.destructive,
  });

  final String title;
  final String? message;
  final String confirmLabel;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    final TextStyle note = context.fushiType.bodySmall.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final String? message = this.message;
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title,
      child: FushiFloatingPanelSurface.elevated(
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(2 * gap, 1.5 * gap, 2 * gap, gap),
                child: Column(
                  children: <Widget>[
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: note.copyWith(
                        color: message == null ? null : scheme.onSurface,
                        fontWeight: message == null ? null : FontWeight.w600,
                      ),
                    ),
                    if (message != null) ...<Widget>[
                      SizedBox(height: gap / 4),
                      Text(message, textAlign: TextAlign.center, style: note),
                    ],
                  ],
                ),
              ),
              Divider(height: 1, color: scheme.outlineVariant),
              FushiListItem(
                key: const ValueKey<String>('fushi-confirm-popover-action'),
                autofocus: true,
                // 列表行的标题只占文字那么宽，撑满才谈得上居中。
                title: SizedBox(
                  width: double.infinity,
                  child: Text(
                    confirmLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: destructive ? scheme.error : null),
                  ),
                ),
                onTap: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
