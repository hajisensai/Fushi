/// 扩展后台自动更新的「在用」判据，按宿主运行时登记（online-host-twin-stacks）。
///
/// 自动更新装完要让运行时失效（桌面 Mihon = 重启 sidecar，LNReader = 卸掉已载入
/// 的插件），正在用在线源读 / 播 / 下载时装会打断会话。运行时没有「此刻正有会话
/// 在用」的信号，于是取最保守的判据：**本进程里用户侧取过这个运行时的宿主就算
/// 在用**，不再自动装，推迟到下次启动。
///
/// 以前这是 `AppModel` 里一个只有 Mihon 两个 getter 会写的全局布尔：用户只在读
/// 在线小说时它恒为 false，周期探针照样把正在用的 LNReader 插件卸掉重装。之后
/// 改成每个公开 getter 自己调 `markInUse`，再改成取宿主时带一个「用户侧 / 后台」
/// 参数——两次都还留着「AppModel 里有个成员能不标在用地拿到宿主」，新长一个用户
/// 侧入口去调它，守卫照绿（复审两次实测）。
///
/// 现在宿主只能装在 [OnlineHostSlot] 里，三种取法都由槽位自己提供，AppModel 里
/// 不再有「返回宿主但不标在用」的成员：
/// - [OnlineHostSlot.obtain]：用户侧唯一入口，取即标在用，没有参数可选；
/// - [OnlineHostSlot.updateCheckRegistration]：后台更新检查的登记行，由槽位用
///   私有路径取宿主，调用方只给「这一轮要不要为后台检查建」的条件，拿不到取法；
/// - [OnlineHostSlot.peekUnmarked]：只读已建的、不建不标，只许在少数后台 / 配置
///   成员里用（守卫 `online_source_host_guard_test.dart` 按成员白名单查）。
library;

import 'package:flutter/foundation.dart';

import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/startup/database_session.dart';

/// 宿主运行时。漫画与视频扩展共用一个 Mihon 运行时（桌面一个 sidecar JVM），
/// 任一边在用都不能重启它，所以它们是同一个值。
enum OnlineHostRuntime { mihon, lnReader }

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
/// 怎么建、「在用」登记收成一个对象。
///
/// 槽位本体与建宿主的方式都是私有的：用户侧只能经 [obtain]（取即标在用），后台
/// 更新检查只能经 [updateCheckRegistration] 产出的登记行。
final class OnlineHostSlot<H extends OnlineSourceHost<Object?, Object?>> {
  OnlineHostSlot({
    required String label,
    required this.runtime,
    required OnlineHostUsage usage,
    required ResourceScope Function() scope,
    required H Function() create,
    required ResourceClose<H> close,
  }) : _usage = usage,
       _scope = scope,
       _create = create,
       _slot = OwnedSlot<H>(label, close);

  /// 这个宿主跑在哪个运行时上（「在用」判据按它取）。
  final OnlineHostRuntime runtime;
  final OnlineHostUsage _usage;
  final ResourceScope Function() _scope;
  final H Function() _create;
  final OwnedSlot<H> _slot;

  /// 宿主已经建了（判空用，不交出宿主）。
  bool get isBuilt => _slot.valueOrNull != null;

  /// 已建的宿主，不建、不标在用；没建过、或所属的那一代已经把它收掉时为 null。
  ///
  /// 只给不该把运行时判成「在用」的后台 / 配置代码（后台探针、把偏好同步到已建
  /// 实例）。拿它跑用户侧功能就是又开了一个「取了却没标」的入口——守卫只许它
  /// 出现在 AppModel 的白名单成员里。
  H? get peekUnmarked => _slot.valueOrNull;

  /// 用户侧取宿主（没有就在当前生命周期上建），同一步标记 [runtime] 在用。
  H obtain() {
    _usage._inUse.add(runtime);
    return _slot.obtain(_scope(), _create);
  }

  /// 后台更新检查的登记行：已建就用已建的；没建时先问 [shouldCreate]（这一轮
  /// 值不值得为后台检查建一个：自动更新开着、平台门过、库里确有已装扩展……），
  /// 是才建，再经 [prepareCreated]（初始化、判这一轮查不查）决定用不用。取宿主
  /// 走槽位的私有路径、不标在用：后台检查不能把自己判成「在用」。
  OnlineHostRegistration updateCheckRegistration({
    required Future<bool> Function() shouldCreate,
    required Future<bool> Function(H created) prepareCreated,
  }) => OnlineHostRegistration._(
    runtime: runtime,
    usage: _usage,
    obtain: () async {
      final H? existing = _slot.valueOrNull;
      if (existing != null) return existing;
      if (!await shouldCreate()) return null;
      final H created = _slot.obtain(_scope(), _create);
      return await prepareCreated(created) ? created : null;
    },
  );
}

/// 宿主登记表的一行：后台更新检查怎么拿到宿主，以及此刻能不能自动装。只由
/// [OnlineHostSlot.updateCheckRegistration] 产出。
final class OnlineHostRegistration {
  const OnlineHostRegistration._({
    required this.runtime,
    required OnlineHostUsage usage,
    required Future<OnlineSourceHost<Object?, Object?>?> Function() obtain,
  }) : _usage = usage,
       _obtain = obtain;

  /// 宿主跑在哪个运行时上。
  final OnlineHostRuntime runtime;
  final OnlineHostUsage _usage;
  final Future<OnlineSourceHost<Object?, Object?>?> Function() _obtain;

  /// 此刻能不能为这个运行时自动装更新（用户侧没碰过它）。
  bool isIdle() => _usage.isIdle(runtime);

  /// 后台检查要用的宿主（null = 这一轮跳过）。不标在用；只许后台探针调（守卫
  /// 查调用点）。
  Future<OnlineSourceHost<Object?, Object?>?> obtainForUpdateCheck() =>
      _obtain();
}
