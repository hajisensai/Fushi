import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiTopFadeScrim;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 发现页内容区顶缘的滚动渐隐：内容滚上去之后，在搜索 / 筛选控件下沿铺一条
/// 页面底色 → 透明的短渐变，滚动内容在这里「淡出」而不是被一刀切齐。
///
/// 动机（2026-10-05 移动端截图）：Hero 大卡往上滚、只剩底边一窄条时，被视口
/// 硬裁成一条孤立的暗色圆角胶囊，读起来像筛选 chip 下面多出来的空壳。未滚动
/// 时不画（首屏没有东西被裁，渐变只会把首行压暗）；墨水屏不画（灰阶渐变 =
/// 抖动噪点）。只认直属滚动（depth 0 的纵向滚动），横滑行不触发。
class DiscoveryScrollTopFade extends StatefulWidget {
  const DiscoveryScrollTopFade({required this.child, super.key});

  /// 发现页内容区的纵向滚动视图。
  final Widget child;

  @override
  State<DiscoveryScrollTopFade> createState() => _DiscoveryScrollTopFadeState();
}

class _DiscoveryScrollTopFadeState extends State<DiscoveryScrollTopFade> {
  bool _scrolled = false;
  bool _updateScheduled = false;
  bool _pendingScrolled = false;

  void _track(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != Axis.vertical) return;
    _pendingScrolled = metrics.extentBefore > 0.5;
    if (_updateScheduled) return;
    _updateScheduled = true;
    // 滚动 metrics 通知可能在布局阶段发出（恢复滚动位置、内容高度变化）：
    // 延到帧末再 setState。这条路径恒处在一帧之中，帧末回调必然执行。
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _updateScheduled = false;
      if (!mounted || _scrolled == _pendingScrolled) return;
      setState(() => _scrolled = _pendingScrolled);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool eink = isEinkTheme(context);
    final Color background = fushiOpaquePageColor(context);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (ScrollMetricsNotification notification) {
        _track(notification.metrics, notification.depth);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification notification) {
          _track(notification.metrics, notification.depth);
          return false;
        },
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: widget.child),
            if (!eink)
              Positioned(
                key: const ValueKey<String>('discovery-scroll-top-fade'),
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _scrolled ? 1 : 0,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    curve: FushiMotion.standard,
                    // 共享的平滑渐隐（smoothstep，无 Mach 带）：顶边紧贴搜索 /
                    // 筛选行下的不透明页面底色，从 1 起才看不出切线。
                    child: FushiTopFadeScrim(
                      solidHeight: 0,
                      topOpacity: 1,
                      color: background,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
