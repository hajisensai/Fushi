/// 「哪些错误必须中止整轮同步」的唯一判据（BUG-5614）。
///
/// 编排器的阶段错误边界（`SyncStageRunner` / `_noteDimensionError`）与文件箱书阶段的逐本
/// 错误边界（`SyncManager.syncBook`）都只问这里：记成某一维度 / 某一本书的失败、流水线
/// 继续，还是原样冲出本轮。各处不再各写各的 `on X { rethrow; }`。
library;

import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';

/// 一个异常是**本轮同步的事实**（必须中止整轮、交给通道层处理），还是只属于某一个
/// 维度 / 条目的失败（记进报告、流水线继续）。编排器错误边界的唯一判据（BUG-5614）。
///
/// - [SyncCancelledException]：模块被关掉。记成维度错误会让流水线接着跑后续阶段，
///   取消形同虚设，还把「取消」误报成「N 项失败」。
/// - [SyncPeerUnreachableError]：所有候选地址都探不到对端。
/// - [SyncAuthError]：按 [syncAuthFailureAbortsRound] 分流——凭据类失效必须冲出
///   `run()`，手动同步才走得到登出 / 重新配对的提示（TODO-836 / BUG-1323），
///   后续维度拿同一份凭据也只会逐个再被拒一遍。
bool syncErrorAbortsRound(Object error) => switch (error) {
  SyncCancelledException() => true,
  SyncPeerUnreachableError() => true,
  SyncAuthError(:final SyncAuthFailureKind kind) => syncAuthFailureAbortsRound(
    kind,
  ),
  _ => false,
};

/// 鉴权失败是否是**通道级**（这条通道的凭据本身出了问题，整轮都不用跑了）。
///
/// 逐值 switch 而非 `!= forbidden`：枚举一加新值，编译器就逼着在这里表态（同
/// `shouldSignOutOnAuthError` 的理由）。
///
/// - 403 一族（[SyncAuthFailureKind.forbidden] / [SyncAuthFailureKind.htmlPage]）：
///   凭据已被接受或根本没被评估，只是服务端拒了**这一次**请求（如 host 对明文会话
///   拒发 service config，BUG-1311）。它属于那一个维度：记进报告并带类型进
///   `authFailures`（BUG-1324），其余维度照常同步。
/// - 其余：凭据失效 / 配对被拒 / 没配对 / 授权流程超时或被用户取消——同一通道上的
///   后续请求必然同样失败，中止本轮。
bool syncAuthFailureAbortsRound(SyncAuthFailureKind kind) => switch (kind) {
  SyncAuthFailureKind.credentials => true,
  SyncAuthFailureKind.forbidden => false,
  SyncAuthFailureKind.browserTimeout => true,
  SyncAuthFailureKind.cancelled => true,
  SyncAuthFailureKind.pairingRejected => true,
  SyncAuthFailureKind.pairingNotConfigured => true,
  SyncAuthFailureKind.htmlPage => false,
  SyncAuthFailureKind.hostKeyChanged => true,
};
