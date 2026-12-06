import 'dart:async';

import 'package:fushi_core/fushi_core.dart'
    show StorageReadonlyAuthority, StorageReadonlyException;
import 'package:fushi_engine/media/library_agent/library_changeset.dart'
    show LibraryChangesetFailure;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 这个错误是不是「存储只读，写入被拒」（`StorageWriteGate` / `ManagedFileWrites` 抛的
/// [StorageReadonlyException]）。
///
/// 包装层会把它包起来再抛（变更集执行器的 [LibraryChangesetFailure] 为了不丢撤销载荷）：
/// 沿原因链认。各调用面（控制通道回包、顶层错误钩子）都问这一处，不各自拆包。
///
/// drift 的远端包装（`DriftRemoteException`）不会出现在这条链上：只读门是每个
/// [FushiDatabase] 实例在**调用方 isolate** 里的拦截器（`StorageWriteGateInterceptor`
/// 包在 drift 连接外面，跨 isolate 的 `FushiSharedConnection` 也在接的一方装自己的门），
/// 拒绝在 SQL 进 drift 请求通道之前就地抛出，从不经后台 isolate 绕回来。
bool isStorageReadonlyError(Object error) {
  Object? cause = error;
  for (int depth = 0; depth < 8 && cause != null; depth++) {
    if (cause is StorageReadonlyException) return true;
    cause = switch (cause) {
      LibraryChangesetFailure(:final Object error) => error,
      _ => null,
    };
  }
  return false;
}

DateTime? _lastNotice;

/// 「已迁移只读」提示的**唯一**出处（界面的预判与写入被拒都走这里）。一次操作里连着
/// 被拒的多条写入只提示一次。
void showStorageReadonlyNotice({
  DateTime Function() now = DateTime.now,
  void Function(String message)? show,
}) {
  final DateTime at = now();
  final DateTime? last = _lastNotice;
  if (last != null && at.difference(last).abs() < const Duration(seconds: 2)) {
    return;
  }
  _lastNotice = at;
  final String message = t.migration_readonly_note;
  show != null
      ? show(message)
      : FushiToast.show(msg: message, severity: ToastSeverity.warning);
}

/// 把判据上的每一次写入拒绝翻成提示（有界面的入口在开主库时接上）。
///
/// 提示在**拒绝发生那一刻**出，不靠异常冒到某个 catch：中途吞掉异常的调用方
/// （`catch (_) {}`、只记日志的后台任务、别的 isolate 上的连接）也照样让用户看到
/// 「已迁移只读」，不会出现「点了没反应」。
StreamSubscription<StorageReadonlyException> showStorageReadonlyRejections(
  StorageReadonlyAuthority authority, {
  DateTime Function() now = DateTime.now,
  void Function(String message)? show,
}) => authority.rejections.listen(
  (StorageReadonlyException _) =>
      showStorageReadonlyNotice(now: now, show: show),
);

/// 顶层错误钩子（`FlutterError.onError` / `PlatformDispatcher.onError` / zone）先问这里：
/// 只读拒绝不是崩溃前兆，只留诊断痕迹并返回 true（提示已由
/// [showStorageReadonlyRejections] 在拒绝那一刻出过）；别的错误返回 false，调用方照旧记。
bool absorbStorageReadonlyError(Object error) {
  if (!isStorageReadonlyError(error)) return false;
  ErrorLogService.instance.logDiagnostic('StorageReadonly', error);
  return true;
}
