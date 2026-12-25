import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_gamepad_keyboard.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// The input-assist suffix icon for a text field. On desktop (no system IME) it
/// opens the on-screen [showGamepadKeyboard]; on mobile it offers one-tap
/// clipboard paste (the system IME types, but paste otherwise needs a
/// long-press). [onChanged] is forwarded so a programmatic edit (on-screen
/// keyboard input or paste) still updates reactive fields — Flutter does not
/// fire `onChanged` on programmatic controller mutations.
/// [iconSize] / [padding] 为空时保持 [FushiIconButton] 的默认尺寸（[FushiTextField]
/// 等常规输入框沿用原样）；[FushiSearchField] 传紧凑值，否则默认按钮会撑破 40 高的
/// 搜索框内容区。
Widget? fushiTextFieldInputSuffix({
  required BuildContext context,
  required TextEditingController? controller,
  ValueChanged<String>? onChanged,
  double? iconSize,
  EdgeInsets? padding,
  bool padTouchTarget = true,
  Color? color,
  FocusNode? revealOnFocus,
}) {
  if (controller == null) return null;
  // Cupertino 输入框（Apple 与 Fushi；iOS / macOS 没有常驻的输入辅助钮）：给了字段焦点节点就只在字段聚焦
  // （或钮自己拿着焦点）时出现，不在每个框尾巴上常驻一枚键盘 / 粘贴图标。
  if (revealOnFocus != null && usesAppleContentLayer(context)) {
    final Widget? button = fushiTextFieldInputSuffix(
      context: context,
      controller: controller,
      onChanged: onChanged,
      iconSize: iconSize,
      padding: padding,
      padTouchTarget: padTouchTarget,
      color: color,
    );
    if (button == null) return null;
    return FushiFieldFocusReveal(
      fieldFocus: revealOnFocus,
      builder: (BuildContext context, bool active) =>
          active ? button : const SizedBox.shrink(),
    );
  }
  // 彩色色块里的字段：尾部钮跟指示线 / 标题同一档压暗的块前景色；其余用
  // [color]（Apple 搜索框的灰色辅助钮）或 IconButton 默认（M3 trailing icon =
  // onSurfaceVariant）。
  final Color? quiet =
      FushiFieldFillScope.foregroundOf(context)?.withValues(alpha: 0.72) ??
      color;
  final TargetPlatform platform = Theme.of(context).platform;
  final bool isDesktop =
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.macOS;
  if (isDesktop) {
    return FushiIconButton(
      icon: FushiIcons.keyboard,
      tooltip: t.on_screen_keyboard,
      enabledColor: quiet,
      size: iconSize,
      padding: padding,
      padTouchTarget: padTouchTarget,
      onTap: () =>
          showGamepadKeyboard(context, controller, onChanged: onChanged),
    );
  }
  return FushiIconButton(
    icon: FushiIcons.paste,
    tooltip: t.paste,
    enabledColor: quiet,
    size: iconSize,
    padding: padding,
    padTouchTarget: padTouchTarget,
    onTap: () async {
      if (await gamepadKeyboardPaste(controller)) {
        onChanged?.call(controller.text);
      }
    },
  );
}

/// 输入框尾部「只在编辑中出现」的件（Cupertino 输入框的清除钮 / 输入辅助钮）：[builder]
/// 的 `active` = 字段 [fieldFocus] 聚焦，或这组件里的按钮自己拿着焦点（键盘 /
/// 手柄从字段 Tab 到按钮上时不消失）。整组挂在字段的 [TextFieldTapRegion] 里：
/// 点按钮不算「点到字段外」，桌面上不会先失焦把按钮收掉、点击落空。
///
/// 与设计系统无关的行为原语（外观由 [builder] 给）；墨水屏不用。
class FushiFieldFocusReveal extends StatefulWidget {
  const FushiFieldFocusReveal({
    required this.fieldFocus,
    required this.builder,
    super.key,
  });

  final FocusNode fieldFocus;
  final Widget Function(BuildContext context, bool active) builder;

  @override
  State<FushiFieldFocusReveal> createState() => _FushiFieldFocusRevealState();
}

class _FushiFieldFocusRevealState extends State<FushiFieldFocusReveal>
    with StateResourceScope<FushiFieldFocusReveal> {
  bool _selfFocused = false;

  @override
  void initState() {
    super.initState();
    listenTo(widget.fieldFocus, _onFieldFocus, slot: #fieldFocus);
  }

  @override
  void didUpdateWidget(FushiFieldFocusReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fieldFocus != widget.fieldFocus) {
      listenTo(widget.fieldFocus, _onFieldFocus, slot: #fieldFocus);
    }
  }

  void _onFieldFocus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return TextFieldTapRegion(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (bool focused) => setState(() => _selfFocused = focused),
        child: widget.builder(
          context,
          widget.fieldFocus.hasFocus || _selfFocused,
        ),
      ),
    );
  }
}
