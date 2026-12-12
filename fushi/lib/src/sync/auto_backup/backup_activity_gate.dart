/// 本地备份的两类互斥活动：**导出**（手动导出、控制通道导出、自动备份共用一把锁）与**会关库 /
/// 换库的流程**（备份导入、还原点替换 / 补回，从校验到重启）。
///
/// 只是状态位，与设计系统无关、不握任何一代库连接；`AppModel` 用一个 `final` 字段持有它，
/// 通知与进度条仍由 `AppModel` 负责。
library;

/// 导出锁按**持有者凭据**记：[tryBeginExport] 返回凭据，[endExport] 只放自己的那把。以前是一个
/// 布尔，先跑完的一方会把另一方正持有的锁放掉，随后第三方就能插进来同时导出。
///
/// 流程计数（[beginRestoreFlow]）只增减：调用方必须在同一段同步代码里先查过 [exportActive]
/// 再占流程，两者之间没有 await，就与自动备份的「查库可用 + 拿锁」互斥。
final class BackupActivityGate {
  Object? _exportOwner;
  int _restoreFlows = 0;

  /// 有导出持着锁。
  bool get exportActive => _exportOwner != null;

  /// 有会关库 / 换库的流程在进行。
  bool get restoreFlowActive => _restoreFlows > 0;

  /// 拿导出锁：成功返回这次持有的凭据，已被别人持有返回 null。
  Object? tryBeginExport() {
    if (_exportOwner != null) return null;
    final Object token = Object();
    _exportOwner = token;
    return token;
  }

  /// 放导出锁：[token] 是当前持有者才放，返回放没放。
  bool endExport(Object token) {
    if (!identical(_exportOwner, token)) return false;
    _exportOwner = null;
    return true;
  }

  /// 开始一个会关库 / 换库的流程；返回的回调结束它（可重复调，只生效一次）。
  void Function() beginRestoreFlow() {
    _restoreFlows++;
    bool ended = false;
    return () {
      if (ended) return;
      ended = true;
      _restoreFlows--;
    };
  }
}
