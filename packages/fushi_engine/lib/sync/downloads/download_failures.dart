/// 下载域的类型化异常 → [CtlFailure]：全仓**唯一一张**映射表（BUG-5854）。
///
/// 下载任务（`buildDownloadOps`，app / 服务端 admin / 互联 host 三面同一份）、下载订阅
/// （`buildSubscriptionOps`）、改名 / 移动（app `DownloadJobOps.relocate`）、发现页入队
/// （app `video.discovery.acquire`）与服务端 admin 的错误回包都从这一张表派生，不再各写
/// 一份 `on VideoDownload… catch` 映射——以前两份表分叉过：同一个
/// `VideoDownloadPipelineActionRequired`，下载任务回 409 `action_required`，发现页入队回
/// 422 `rejected`；`VideoDownloadBackendUnavailable` 在下载任务那份里根本没有，原样穿出成
/// 500。守卫 `fushi/test/ops/download_failure_alignment_guard_test.dart` 查：每个调用面都
/// 接了这张表、操作面目录里没有第二份映射。
///
/// 两种接法，查的是同一张表：
/// - 路由（处理器与撤销快照都在路由的唯一入口里跑）：[mapDownloadFailures] 把表接成路由的
///   异常翻译（[CtlRoute.bindFailureTranslator]），[mapsDownloadFailures] 供守卫查漏接；
/// - 不经路由的调用路径（长任务读数、撤销执行）：[guardDownloadFailures]。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendUnavailable;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadAlreadyQueued, VideoDownloadPipelineActionRequired;

/// 映射表本体；不认得的回 null（交给下一层翻译，都不认得就原样上抛）。
///
/// - 已有任务管着（[VideoDownloadAlreadyQueued]）→ 409 `conflict`；
/// - 要用户先处理下载后端（[VideoDownloadPipelineActionRequired]）、下载后端没配好 / 运行库
///   缺失（[VideoDownloadBackendUnavailable]）→ 409 `action_required`；
/// - 调用要撤销凭据、执行设备却做不到条件撤销（[DownloadUndoUnsupportedByHost]）→ 422
///   `undo_unsupported`；
/// - 参数不合格（[FormatException] / [ArgumentError]）→ 400 `bad_request`。
CtlFailure? downloadCtlFailure(Object error) => switch (error) {
  DownloadUndoUnsupportedByHost(:final String message) => CtlFailure(
    422,
    kDownloadUndoUnsupportedCode,
    message,
  ),
  // 子类先于父类：已入队是「需要处理」的一种，但调用方据 `conflict` 提示「已在队列」。
  VideoDownloadAlreadyQueued(:final String message) => CtlFailure.conflict(
    message,
  ),
  VideoDownloadPipelineActionRequired(:final String message) => CtlFailure(
    409,
    kDownloadActionRequiredCode,
    message,
  ),
  VideoDownloadBackendUnavailable(:final String message) => CtlFailure(
    409,
    kDownloadActionRequiredCode,
    message,
  ),
  FormatException(:final String message) => CtlFailure.badRequest(message),
  ArgumentError(:final Object? message) => CtlFailure.badRequest('$message'),
  _ => null,
};

/// 「下载后端要用户先处理」的短码（409）。
const String kDownloadActionRequiredCode = 'action_required';

/// 「这次调用要撤销凭据，执行设备做不到条件撤销」的短码（422）。
const String kDownloadUndoUnsupportedCode = 'undo_unsupported';

/// 要记撤销凭据的下载写操作（[OpArgs.undoReceipt] 非空：AI 助手与
/// `/api/admin/ops/call` 的新建 / 暂停 / 重试 / 恢复 / 调优先级）落到了一台没有条件撤销
/// 命令的互联 host 上（旧版本，能力位 `downloads.conditionalRestore` 缺失）。
///
/// 正式契约（拍板 pr5159c，2026-12-14）：**写入之前拒绝**，不放行成一笔撤销不了的写入
/// ——AI 写操作必须可回滚，而旧 host 的撤销只能是客户端「先读任务再发普通写入」，比较与
/// 写入不在同一把任务写锁里，会覆盖 host 上别人刚做的改动。调用方的出路写在 [message]
/// 里：升级那台 host，或改用本机（`device=local`）。不记撤销的调用（下载页、
/// `fushi_cli dl …` 的 HTTP 直连）不受影响。`downloads.job.targets` 的每台 host 带
/// `conditionalRestore`，调用前就能看出来。
final class DownloadUndoUnsupportedByHost implements Exception {
  const DownloadUndoUnsupportedByHost(this.host);

  /// 那台互联 host 的设备名。
  final String host;

  String get message =>
      'host「$host」版本较旧，不支持条件撤销：可撤销的下载写操作不能交给它执行'
      '（任务没有创建 / 改动）。升级这台 host，或用 device=local 在本机执行';

  @override
  String toString() => 'DownloadUndoUnsupportedByHost: $message';
}

/// 把 [downloadCtlFailure] 接到 [ops] 每条操作的路由上，原样交回 [ops]。
List<FushiOp> mapDownloadFailures(List<FushiOp> ops) {
  for (final FushiOp op in ops) {
    op.route.bindFailureTranslator(downloadCtlFailure);
  }
  return ops;
}

/// [route] 是否接了 [downloadCtlFailure]（装配守卫用）。
bool mapsDownloadFailures(CtlRoute route) =>
    route.translatesWith(downloadCtlFailure);

/// 不经路由的调用路径用：[body] 抛的下载域异常按 [downloadCtlFailure] 换成 [CtlFailure]，
/// 其余原样上抛。
Future<T> guardDownloadFailures<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on Object catch (error, stack) {
    final CtlFailure? failure = error is CtlFailure
        ? null
        : downloadCtlFailure(error);
    if (failure == null) rethrow;
    Error.throwWithStackTrace(failure, stack);
  }
}
