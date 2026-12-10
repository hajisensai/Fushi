import 'package:flutter/foundation.dart';

/// 在 [model] 第一次处于「已初始化」（[isInitialised] 为 true）时调用 [run]，且只调用
/// 一次（BUG-6031）。调用时已初始化就同步执行；否则挂监听，等初始化成功（例如用户在
/// 初始化失败屏点了重试）那一刻再执行并摘掉监听。初始化一直不成功就一直不执行——依赖
/// 已装载偏好 / 主库的启动装配不能在失败态下跑。
///
/// 与设计系统无关的纯启动编排。
void runOnceWhenInitialised(
  Listenable model, {
  required bool Function() isInitialised,
  required VoidCallback run,
}) {
  if (isInitialised()) {
    run();
    return;
  }
  late final VoidCallback listener;
  listener = () {
    if (!isInitialised()) return;
    model.removeListener(listener);
    run();
  };
  model.addListener(listener);
}
