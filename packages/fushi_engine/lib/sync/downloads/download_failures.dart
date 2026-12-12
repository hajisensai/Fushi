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
/// - 参数不合格（[FormatException] / [ArgumentError]）→ 400 `bad_request`。
CtlFailure? downloadCtlFailure(Object error) => switch (error) {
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
