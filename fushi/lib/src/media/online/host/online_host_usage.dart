/// 扩展后台自动更新的「在用」判据，按宿主运行时登记（online-host-twin-stacks）。
///
/// 自动更新装完要让运行时失效（桌面 Mihon = 重启 sidecar，LNReader = 卸掉已载入
/// 的插件），正在用在线源读 / 播 / 下载时装会打断会话。运行时没有「此刻正有会话
/// 在用」的信号，于是取最保守的判据：**本进程里用户侧取过这个运行时的宿主就算
/// 在用**，不再自动装，推迟到下次启动。
///
/// 以前这是 `AppModel` 里一个只有 Mihon 两个 getter 会写的全局布尔：用户只在读
/// 在线小说时它恒为 false，周期探针照样把正在用的 LNReader 插件卸掉重装。之后
/// 改成每个公开 getter 自己调 `markInUse`，但「取宿主」与「标在用」仍是两步，
/// 新长一个入口忘了标就又漏（复审实测：加一个不标记的 getter，守卫照绿）。
///
/// 现在宿主只能装在 [OnlineHostSlot] 里：槽位本体是这里的私有字段，取宿主的唯一
/// 入口 [OnlineHostSlot.obtain] 必须显式说明是用户侧还是后台检查
/// （[OnlineHostAccess]），用户侧就在同一步标在用——结构上没有「取了却没标」的写法。
library;

import 'package:flutter/foundation.dart';

import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/startup/database_session.dart';

/// 宿主运行时。漫画与视频扩展共用一个 Mihon 运行时（桌面一个 sidecar JVM），
/// 任一边在用都不能重启它，所以它们是同一个值。
enum OnlineHostRuntime { mihon, lnReader }

/// 取宿主的一方是谁。
enum OnlineHostAccess {
  /// 用户侧入口（在线源页、扩展页、在线阅读 / 播放 / 章节下载、全局搜索、ctl
  /// 在线路由…）：取宿主即标记它的运行时在用。
  userFacing,

  /// 宿主登记表的后台更新检查（[OnlineHostRegistration.obtainForUpdateCheck]）：
  /// 不标在用，否则后台检查会把自己判成「在用」、永远不自动装。只许出现在登记表
  /// 引用的那几个实现里（守卫 `online_source_host_guard_test.dart` 查）。
  updateCheck,
}

/// 「哪些运行时在本进程里被用户侧碰过」。
class OnlineHostUsage {
  final Set<OnlineHostRuntime> _inUse = <OnlineHostRuntime>{};

  /// 直接标在用。生产代码不调它：用户侧经 [OnlineHostSlot.obtain] 取宿主时同一步
  /// 标记。只给单测在不建宿主的情况下摆出「在用」状态。
  @visibleForTesting
  void markInUse(OnlineHostRuntime runtime) => _inUse.add(runtime);

  /// 此刻能不能为 [runtime] 自动装更新。
  bool isIdle(OnlineHostRuntime runtime) => !_inUse.contains(runtime);
}

/// 一个在线源宿主的槽位：把 [OwnedSlot]（生命周期）、宿主跑在哪个运行时上、
/// 「在用」登记收成一个对象，取宿主与标在用是同一步。
///
/// 槽位本体是私有的，持有方拿不到 `OwnedSlot.obtain`，只能经 [obtain] 并显式给出
/// [OnlineHostAccess]。
final class OnlineHostSlot<H extends OnlineSourceHost<Object?, Object?>> {
  OnlineHostSlot({
    required String label,
    required this.runtime,
    required OnlineHostUsage usage,
    required ResourceClose<H> close,
  }) : _usage = usage,
       _slot = OwnedSlot<H>(label, close);

  /// 这个宿主跑在哪个运行时上（「在用」判据按它取）。
  final OnlineHostRuntime runtime;
  final OnlineHostUsage _usage;
  final OwnedSlot<H> _slot;

  /// 已建的宿主；没建过、或所属的那一代已经把它收掉时为 null。只读不建，不算
  /// 「取宿主」：拿它去跑用户侧功能要改走 [obtain]。
  H? get valueOrNull => _slot.valueOrNull;

  /// 取属于 [scope] 的宿主（没有就用 [create] 建，语义同 [OwnedSlot.obtain]）。
  /// [access] 为 [OnlineHostAccess.userFacing] 时同一步标记 [runtime] 在用。
  H obtain(
    ResourceScope scope,
    H Function() create, {
    required OnlineHostAccess access,
  }) {
    if (access == OnlineHostAccess.userFacing) _usage._inUse.add(runtime);
    return _slot.obtain(scope, create);
  }
}

/// 宿主登记表的一行：后台更新检查怎么拿到宿主，以及它跑在哪个运行时上。
class OnlineHostRegistration {
  const OnlineHostRegistration({
    required this.runtime,
    required this.obtainForUpdateCheck,
  });

  final OnlineHostRuntime runtime;

  /// 后台检查要用的宿主（null = 这一轮跳过）。取宿主一律带
  /// [OnlineHostAccess.updateCheck]，否则后台检查会把自己判成「在用」。
  final Future<OnlineSourceHost<Object?, Object?>?> Function()
  obtainForUpdateCheck;
}
