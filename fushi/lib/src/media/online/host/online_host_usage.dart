/// 扩展后台自动更新的「在用」判据，按宿主运行时登记（online-host-twin-stacks）。
///
/// 自动更新装完要让运行时失效（桌面 Mihon = 重启 sidecar，LNReader = 卸掉已载入
/// 的插件），正在用在线源读 / 播 / 下载时装会打断会话。运行时没有「此刻正有会话
/// 在用」的信号，于是取最保守的判据：**本进程里碰过这个运行时的宿主就算在用**，
/// 不再自动装，推迟到下次启动。
///
/// 以前这是 `AppModel` 里一个只有 Mihon 两个 getter 会写的全局布尔：用户只在读
/// 在线小说时它恒为 false，周期探针照样把正在用的 LNReader 插件卸掉重装。按运行时
/// 分开登记后，每个宿主的公开入口只标记自己的运行时，漏标就是漏一个枚举分支。
library;

import 'package:fushi/src/media/online/host/online_source_host.dart';

/// 宿主运行时。漫画与视频扩展共用一个 Mihon 运行时（桌面一个 sidecar JVM），
/// 任一边在用都不能重启它，所以它们是同一个值。
enum OnlineHostRuntime { mihon, lnReader }

/// 「哪些运行时在本进程里被用户侧碰过」。
class OnlineHostUsage {
  final Set<OnlineHostRuntime> _inUse = <OnlineHostRuntime>{};

  /// 用户侧入口（宿主的公开 getter）取宿主时调用。
  void markInUse(OnlineHostRuntime runtime) => _inUse.add(runtime);

  /// 此刻能不能为 [runtime] 自动装更新。
  bool isIdle(OnlineHostRuntime runtime) => !_inUse.contains(runtime);
}

/// 宿主登记表的一行：后台更新检查怎么拿到宿主，以及它跑在哪个运行时上。
class OnlineHostRegistration {
  const OnlineHostRegistration({
    required this.runtime,
    required this.obtainForUpdateCheck,
  });

  final OnlineHostRuntime runtime;

  /// 后台检查要用的宿主（null = 这一轮跳过）。**不得**经宿主的公开 getter 取，
  /// 否则后台检查会把自己判成「在用」。
  final Future<OnlineSourceHost<Object?, Object?>?> Function()
  obtainForUpdateCheck;
}
