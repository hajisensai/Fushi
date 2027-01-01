import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/components/section_visibility.dart';

/// 查词弹窗开着时，页面级返回（系统返回 / 侧滑 / 根上的「返回上一级」）先关一层弹窗。
/// 与设计系统无关，不画任何东西。
///
/// 查词弹窗栈挂在**根 Overlay**、不是路由：页面自己不拦，[Navigator.maybePop] 就连页带
/// 弹窗一起退出。宿主页把自己的页面包进来即可，不各写一份 [PopScope]。已经有多级返回
/// 阶梯的页面（视频播放页、手机遥控、查词 tab、app 内浏览器）把弹窗当成阶梯里最先退的一
/// 级，不再套这一层——同一路由上所有 [PopScope] 的回调都会被调用，套了就一次退两级。
/// 两种写法之外的新宿主由 `lookup_popup_back_guard_test.dart` 拦下。
///
/// 所在分区藏着时不拦（[SectionPopScope]）。
class LookupPopupPopScope extends StatefulWidget {
  const LookupPopupPopScope({
    required this.popup,
    required this.isOpen,
    required this.closeTop,
    required this.child,
    super.key,
  });

  /// 弹窗栈变化时通知（栈的 controller）。
  final Listenable popup;

  /// 本页的弹窗（含搜索期占位）此刻是否在屏上。
  final bool Function() isOpen;

  /// 关掉最上面一层。
  final VoidCallback closeTop;
  final Widget child;

  @override
  State<LookupPopupPopScope> createState() => _LookupPopupPopScopeState();
}

class _LookupPopupPopScopeState extends State<LookupPopupPopScope> {
  /// 上一次 build 用的判据。
  bool _open = false;

  @override
  void initState() {
    super.initState();
    widget.popup.addListener(_onPopupChanged);
  }

  @override
  void didUpdateWidget(LookupPopupPopScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.popup, widget.popup)) return;
    oldWidget.popup.removeListener(_onPopupChanged);
    widget.popup.addListener(_onPopupChanged);
  }

  @override
  void dispose() {
    widget.popup.removeListener(_onPopupChanged);
    super.dispose();
  }

  void _onPopupChanged() {
    if (widget.isOpen() == _open) return;
    // 共用弹窗栈会在别的宿主页挂载途中变（种热槽）：build 阶段不能标脏，帧后再看。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _open = widget.isOpen();
    return SectionPopScope(
      intercepting: _open,
      onIntercept: () {
        if (widget.isOpen()) widget.closeTop();
      },
      child: widget.child,
    );
  }
}
