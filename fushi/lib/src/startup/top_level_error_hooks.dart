import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, FlutterExceptionHandler;

import 'package:fushi/src/utils/misc/flutter_error_log.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';

/// 应用各个入口（`main` / `popupMain` / `secondScreenMain`，清单见平台通道清单的 `AndroidEngine`）共用的
/// 顶层错误钩子：`FlutterError.onError`、`PlatformDispatcher.onError` 与 zone 的 onError
/// 三处都先过 [absorbStorageReadonlyError]——只读拒绝不是崩溃前兆（提示已在拒绝那一刻
/// 由判据出过，见 [showStorageReadonlyRejections]），只留诊断痕迹；别的错误交给各入口
/// 自己的处理（主界面落盘致命级，辅助入口照旧打到控制台）。
///
/// 与设计系统无关（不渲染任何控件）。
///
/// 框架错误的「展示」只在这里做一次（BUG-5601）：替换前先取出宿主已装的
/// `FlutterError.onError`，经 [flutterErrorPresenterFor] 得到展示函数，先展示、再交入口的
/// [onFlutterError]（入口只管落盘等自己的事，不再自己调 `FlutterError.presentError`）。
/// 正式运行时宿主就是框架默认的 `presentError`，行为不变；集成测试在 flutter_test 里跑
/// 真实入口时，宿主是测试 binding 的处理器——直接覆盖它会让框架错误判不了红、测试失败
/// 时死循环吃满内存。
void installTopLevelErrorHooks({
  void Function(FlutterErrorDetails details) onFlutterError = _noEntryHandling,
  required bool Function(Object error, StackTrace stack) onPlatformError,
}) {
  final FlutterExceptionHandler present = flutterErrorPresenterFor(
    FlutterError.onError,
  );
  FlutterError.onError = (FlutterErrorDetails details) {
    if (absorbStorageReadonlyError(details.exception)) return;
    present(details);
    onFlutterError(details);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    if (absorbStorageReadonlyError(error)) return true;
    return onPlatformError(error, stack);
  };
}

/// 辅助入口（`popupMain` / `secondScreenMain`）不落盘：展示已由安装器做过，这里什么都不做。
void _noEntryHandling(FlutterErrorDetails details) {}

/// `runZonedGuarded` 的 onError：同 [installTopLevelErrorHooks]，只读拒绝先吸收。
void Function(Object error, StackTrace stack) topLevelZoneErrorHandler(
  void Function(Object error, StackTrace stack) onError,
) => (Object error, StackTrace stack) {
  if (absorbStorageReadonlyError(error)) return;
  onError(error, stack);
};
