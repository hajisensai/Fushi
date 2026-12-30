import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 跟随顶栏显隐的浮层，纯布局与命中逻辑，和设计系统无关。
///
/// 浮层和桌面控制条是 Stack 里的兄弟。鼠标命中浮层时，下层控制条先收到
/// onExit 并收起；浮层跟着上移又会把命中交回下层，静止的鼠标也能触发反复进出。
/// 命中期间停在当前帧（包括顶栏正在过渡时），移开再从该帧跟到最新目标。
class VideoTopChromeFollower extends StatefulWidget {
  const VideoTopChromeFollower({
    super.key,
    required this.visible,
    required this.duration,
    required this.holdControls,
    required this.builder,
  });

  final bool visible;
  final Duration duration;

  /// 按住这一帧可见的控制条，返回放开操作。已隐藏的控制条不唤醒。
  final VoidCallback Function() holdControls;
  final Widget Function(BuildContext context, double presence) builder;

  @override
  State<VideoTopChromeFollower> createState() => _VideoTopChromeFollowerState();
}

class _VideoTopChromeFollowerState extends State<VideoTopChromeFollower>
    with SingleTickerProviderStateMixin {
  late final AnimationController _presence = AnimationController(
    vsync: this,
    value: widget.visible ? 1 : 0,
  );
  final Set<int> _hovering = <int>{};
  VoidCallback? _release;

  void _follow() {
    _presence.animateTo(
      widget.visible ? 1 : 0,
      duration: fushiMotionDuration(context, widget.duration),
      curve: FushiMotion.standard,
    );
  }

  @override
  void didUpdateWidget(VideoTopChromeFollower oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_hovering.isEmpty &&
        (oldWidget.visible != widget.visible ||
            oldWidget.duration != widget.duration)) {
      _follow();
    }
  }

  void _enter(PointerEnterEvent event) {
    if (!_hovering.add(event.device) || _hovering.length != 1) return;
    _presence.stop();
    // MouseTracker 先派下层的 exit，再派这里的 enter。用画出命中区域的那一帧
    // 的 visible 判定，此时直接读控制条的 notifier 已经是 false。
    if (widget.visible) _release = widget.holdControls();
  }

  void _exit(PointerExitEvent event) {
    if (!_hovering.remove(event.device) || _hovering.isNotEmpty) return;
    _release?.call();
    _release = null;
    _follow();
  }

  @override
  void dispose() {
    // 整层被卸载没有 onExit。等树解锁后释放自己的按住，避免唤回时在 dispose 中 setState。
    final VoidCallback? release = _release;
    if (release != null) scheduleMicrotask(release);
    _presence.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    // Align 铺满播放区，只有子树实际命中才接管。普通 IgnorePointer 提示和空白仍穿透。
    hitTestBehavior: HitTestBehavior.deferToChild,
    onEnter: _enter,
    onExit: _exit,
    child: AnimatedBuilder(
      animation: _presence,
      builder: (BuildContext context, Widget? _) =>
          widget.builder(context, _presence.value),
    ),
  );
}
