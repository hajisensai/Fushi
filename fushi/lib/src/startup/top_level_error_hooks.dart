import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show FlutterError, FlutterErrorDetails;

import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';

/// 应用各个入口（`main` / `popupMain` / `secondScreenMain`，清单见平台通道清单的 `AndroidEngine`）共用的
/// 顶层错误钩子：`FlutterError.onError`、`PlatformDispatcher.onError` 与 zone 的 onError
/// 三处都先过 [absorbStorageReadonlyError]——只读拒绝不是崩溃前兆（提示已在拒绝那一刻
/// 由判据出过，见 [showStorageReadonlyRejections]），只留诊断痕迹；别的错误交给各入口
/// 自己的处理（主界面落盘致命级，辅助入口照旧打到控制台）。
///
/// 与设计系统无关（不渲染任何控件）。
void installTopLevelErrorHooks({
  required void Function(FlutterErrorDetails details) onFlutterError,
  required bool Function(Object error, StackTrace stack) onPlatformError,
}) {
  FlutterError.onError = (FlutterErrorDetails details) {
    if (absorbStorageReadonlyError(details.exception)) return;
    onFlutterError(details);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    if (absorbStorageReadonlyError(error)) return true;
    return onPlatformError(error, stack);
  };
}

/// `runZonedGuarded` 的 onError：同 [installTopLevelErrorHooks]，只读拒绝先吸收。
void Function(Object error, StackTrace stack) topLevelZoneErrorHandler(
  void Function(Object error, StackTrace stack) onError,
) => (Object error, StackTrace stack) {
  if (absorbStorageReadonlyError(error)) return;
  onError(error, stack);
};
