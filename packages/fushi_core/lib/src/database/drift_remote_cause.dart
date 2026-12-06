/// 从 drift 后台 isolate 连接的远端异常还原根因（唯一实现）。
///
/// 后台连接（`createInBackground` / `DriftIsolate`）上抛出的错误只以
/// [DriftRemoteException] 送回，而且可能套了不止一层；开库的类型化异常还原
/// （`database.dart`）与 v183 迁移段的 `SQLITE_BUSY` / `SQLITE_FULL` 分类
/// （`migrations/v183/runner.dart`）都从这里剥。
library;

// drift/remote.dart 标了 experimental，但 DriftRemoteException 是后台 isolate 连接
// 抛错的唯一载体。
// ignore: experimental_member_use
import 'package:drift/remote.dart' show DriftRemoteException;

/// 把（可能多层）[DriftRemoteException] 剥到后台 isolate 里抛出的原始异常与它的远端
/// 栈；[error] 不是 [DriftRemoteException] 时原样返回。
(Object, StackTrace) unwrapDriftRemote(Object error, StackTrace stack) {
  Object cause = error;
  StackTrace causeStack = stack;
  while (cause is DriftRemoteException) {
    causeStack = cause.remoteStackTrace ?? causeStack;
    cause = cause.remoteCause;
  }
  return (cause, causeStack);
}

/// [unwrapDriftRemote] 只要根因、不要栈的写法。
Object driftRemoteRootCause(Object error) =>
    unwrapDriftRemote(error, StackTrace.empty).$1;
