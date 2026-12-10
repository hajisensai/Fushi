import 'package:flutter/foundation.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 主进程初始化**第一次成功**时要跑一次的启动装配（BUG-6031）。
///
/// `main()` 里依赖已装载偏好 / 主库的装配（复习模块常驻装配、Anki 仓库读取器、互联隧道
/// 等）以前紧跟在 `initialise()` 之后无条件执行：初始化失败（出错页 / 专屏）时它们一读
/// 偏好就抛，异常把 main 余下的部分一起跳过。现在由 `AppModel` 在初始化成功的那一刻
/// （[fire]）执行：失败时根本走不到，用户在出错页点重试、初始化转成功时再执行；执行过
/// 一次之后不再重复。调用方不必、也不该自己去问「初始化好了没」。
///
/// 与设计系统无关的纯启动编排。
final class AfterInitialiseWiring {
  VoidCallback? _pending;

  /// 登记要在初始化成功后执行一次的装配（后登记的替换先登记的）。
  void register(VoidCallback wiring) => _pending = wiring;

  /// 初始化成功时由 `AppModel` 调：取出登记的装配并执行，之后再调什么也不做。装配本身
  /// 抛出的失败记错误日志、不回头把已成功的初始化改判成失败（与它以前在 main 的 zone
  /// 里抛出时同一归宿）。
  void fire() {
    final VoidCallback? wiring = _pending;
    if (wiring == null) return;
    _pending = null;
    try {
      wiring();
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.afterInitialiseWiring', e, stack);
    }
  }
}
