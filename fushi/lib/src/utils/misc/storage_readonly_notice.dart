import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:fushi_core/fushi_core.dart' show StorageReadonlyException;
import 'package:fushi_engine/media/library_agent/library_changeset.dart'
    show LibraryChangesetFailure;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 这个错误是不是「存储只读，写入被拒」（`StorageWriteGate` 抛的
/// [StorageReadonlyException]）。
///
/// 包装层会把它包起来再抛（变更集执行器的 [LibraryChangesetFailure] 为了不丢撤销载荷；
/// drift 把远端 isolate 的异常包成 [DriftRemoteException]）：沿原因链认。各调用面
/// （控制通道回包、界面提示）都问这一处，不各自拆包。
bool isStorageReadonlyError(Object error) {
  Object? cause = error;
  for (int depth = 0; depth < 8 && cause != null; depth++) {
    if (cause is StorageReadonlyException) return true;
    cause = switch (cause) {
      LibraryChangesetFailure(:final Object error) => error,
      DriftRemoteException(:final Object remoteCause) => remoteCause,
      _ => null,
    };
  }
  return false;
}

DateTime? _lastNotice;

/// 界面上没人接的只读拒绝的**唯一**映射处：提示「已迁移只读」并返回 true；不是只读
/// 拒绝返回 false（调用方照旧按未捕获错误记）。
///
/// 只读的判定点在存储写入层，界面入口不再各自预判——用户在只读状态下点了会写库的
/// 操作，写入那一刻被拒，异常一路冒到应用的顶层错误钩子（`main.dart` 的
/// `FlutterError.onError` / `PlatformDispatcher.onError` / zone），由这里翻成提示。
/// 它不是崩溃前兆：只留诊断痕迹，不计入致命错误。一次操作里连着被拒的多条写入只
/// 提示一次。
bool noticeStorageReadonly(
  Object error, {
  DateTime Function() now = DateTime.now,
  void Function(String message)? show,
}) {
  if (!isStorageReadonlyError(error)) return false;
  ErrorLogService.instance.logDiagnostic('StorageReadonly', error);
  final DateTime at = now();
  final DateTime? last = _lastNotice;
  if (last == null || at.difference(last).abs() >= const Duration(seconds: 2)) {
    _lastNotice = at;
    final String message = t.migration_readonly_note;
    show != null ? show(message) : FushiToast.show(msg: message);
  }
  return true;
}
