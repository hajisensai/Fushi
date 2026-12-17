import 'dart:async';

import 'package:flutter/widgets.dart';

/// 外部投递进 app 的链接（快捷方式 / 小组件 / 排行榜 / 年度总结……）的冷启动排队，
/// 各类链接共用这一份实现（与设计系统无关，纯调度）。
///
/// 冷启动时 URL 比 `initialise()` 先到，而 HomePage.initState 会把首页 tab 重置成启动
/// tab，所以先存着，等宿主就绪后的首帧再落地；连点多次只落最后一条。
class DeferredLinkQueue<T extends Object> {
  DeferredLinkQueue({
    required this.isActive,
    required this.run,
    this.prepare,
    this.exclusive = false,
  });

  /// 宿主（根 widget）是否还挂着；帧回调跑到时已卸载就丢弃。
  final bool Function() isActive;

  /// 真正的落地动作。
  final Future<void> Function(T link) run;

  /// 路由前需要独占的准备工作（小组件切配置）。准备期间有更新的点击时丢弃旧落点。
  /// 与 [exclusive] 分开，因为真正的路由可能要等用户关掉页面才返回。
  final Future<bool> Function(T link)? prepare;

  /// 上一条的 [run] 还没结束时不并发跑下一条：跑完再看队里有没有新的（仍只留最新一条）。
  /// 落地动作本身耗时（如汇总一年数据再开浏览器）的链接用；落地只是切页的链接不用，
  /// 以免被一个一直开着的页面占住队列。
  final bool exclusive;

  T? _pending;
  bool _scheduled = false;
  bool _running = false;

  @visibleForTesting
  T? get pending => _pending;

  /// 链接到达：先存下；[ready]（app 已初始化）时立刻排到下一帧。未就绪时由宿主在
  /// 就绪后的 build 里调 [schedule]。
  void enqueue(T link, {required bool ready}) {
    _pending = link;
    if (ready) schedule();
  }

  /// 有排队的链接就在下一帧落地。根 build 每次都会调，重复调用是 no-op。
  void schedule() {
    if (_scheduled || _running || _pending == null) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final T? link = _pending;
      _pending = null;
      if (link == null || !isActive()) return;
      if (!exclusive && prepare == null) {
        unawaited(run(link));
        return;
      }
      _running = true;
      unawaited(
        _dispatch(link).whenComplete(() {
          _running = false;
          if (isActive()) schedule();
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _dispatch(T link) async {
    final Future<bool> Function(T)? before = prepare;
    if (before != null &&
        (!await before(link) || _pending != null || !isActive())) {
      return;
    }
    if (exclusive) {
      await run(link);
    } else {
      unawaited(run(link));
    }
  }
}
