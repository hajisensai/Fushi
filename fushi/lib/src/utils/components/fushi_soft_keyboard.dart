import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/services.dart' show SystemChannels;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 底部动作条跟着软键盘上移所需的最小剩余高度（逻辑像素，键盘以上整页的高度）。
/// 手机横屏键盘弹起后只剩一百多，页头再加动作条会把输入区挤没，那时动作条留在原位，
/// 由输入区的 [FushiHideKeyboardButton] 先收键盘。
const double kFushiKeyboardBarMinVisibleHeight = 320;

/// 挂进 [Scaffold.bottomNavigationBar] 的页面级底部动作条都经它包一层：软键盘弹出时
/// 整条上移到键盘上沿（BUG-6298）。
///
/// [Scaffold.resizeToAvoidBottomInset] 只缩 body，`bottomNavigationBar` 始终贴在
/// 窗口底边，也就是压在键盘下面。`FushiToolScaffold` / `FushiPageScaffold` /
/// `FushiMastheadScaffold` 统一套上，页面不用各自处理；body 的可用高度由 Scaffold 按
/// 本条（含键盘那段留白）的高度扣，不会重复扣键盘。
///
/// 主导航底栏（首页 / 副屏外壳）不走这里：打字时导航栏本就该留在键盘后面。
///
/// @design 与设计系统无关：只加留白，外观由 [child] 自己画。
class FushiKeyboardFollowingBar extends StatelessWidget {
  const FushiKeyboardFollowingBar({required this.child, super.key});

  final Widget child;

  /// 没有底栏时仍是 null：给了非空组件 Scaffold 就会去掉 body 的底部安全区。
  static Widget? wrap(Widget? bar) =>
      bar == null ? null : FushiKeyboardFollowingBar(child: bar);

  @override
  Widget build(BuildContext context) {
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final double visible = MediaQuery.sizeOf(context).height - keyboard;
    final double lift = visible >= kFushiKeyboardBarMinVisibleHeight
        ? math.max(0.0, keyboard)
        : 0.0;
    return Padding(
      padding: EdgeInsets.only(bottom: lift),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: lift > 0,
        child: child,
      ),
    );
  }
}

/// 「收起键盘」钮：只在触屏平台、软键盘弹着时出现。多行编辑框的回车是换行，iOS 键盘
/// 又没有收起键，没有它键盘一旦弹出就收不回去。
///
/// 只收键盘、不交焦点：unfocus 会被 `FushiFocusRoot` 的被动修复把焦点还回输入框，
/// 键盘又弹一次（BUG-2686）；再点一下输入框键盘就回来。
///
/// @design dual（外观由 [FushiIconButton] 按设计系统画）
class FushiHideKeyboardButton extends StatefulWidget {
  const FushiHideKeyboardButton({super.key});

  @override
  State<FushiHideKeyboardButton> createState() =>
      _FushiHideKeyboardButtonState();
}

class _FushiHideKeyboardButtonState extends State<FushiHideKeyboardButton>
    with WidgetsBindingObserver, StateResourceScope<FushiHideKeyboardButton> {
  bool _visible = false;

  /// Scaffold 会把 body 的 viewInsets 抹成 0，`MediaQuery.viewInsetsOf` 在这里读不到，
  /// 必须看 View 本身。
  bool _readVisible() => (View.maybeOf(context)?.viewInsets.bottom ?? 0) > 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 挂载时键盘可能已经弹着（切换编辑的文件）。
    _visible = _readVisible();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final bool visible = _readVisible();
    if (visible == _visible) return;
    setState(() => _visible = visible);
  }

  @override
  Widget build(BuildContext context) {
    final TargetPlatform platform = Theme.of(context).platform;
    final bool touch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    if (!touch || !_visible) return const SizedBox.shrink();
    return FushiIconButton(
      key: const ValueKey<String>('fushi_hide_keyboard_button'),
      tooltip: t.lookup_page_hide_keyboard,
      icon: FushiIcons.keyboard,
      onTap: () => unawaited(
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
      ),
    );
  }
}
