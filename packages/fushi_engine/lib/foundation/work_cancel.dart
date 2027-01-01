/// 一件可取消的工作的取消令牌，以及「正在跑的这件工作被取消了没有」的环境值。
///
/// 两种用法合在一处，是因为同一件工作两种都要：循环边界轮询 [WorkCancelToken.isCancelled]
/// 停下，在途的请求（AI 一次能等好几分钟）靠 [WorkCancelToken.whenCancelled] 立刻放弃。
/// 只有轮询时，点了取消还得等那一次请求自己写完。
library;

import 'dart:async';

/// 可手动触发的取消令牌。取消只发生一次，不带原因。
class WorkCancelToken {
  final Completer<void> _done = Completer<void>();

  bool get isCancelled => _done.isCompleted;

  /// 取消时完成；永不以错误完成。没取消就一直不完成。
  Future<void> get whenCancelled => _done.future;

  void cancel() {
    if (!_done.isCompleted) _done.complete();
  }
}

const Object _workCancelledKey = #fushiWorkCancelled;

/// 当前工作的取消信号（[runCancellableWork] 里的代码，含它经操作目录、回调间接调到的）；
/// 不在可取消的工作里为 null。建 AI 客户端时交给 `AiChatClient(cancelled: …)`。
Future<void>? get currentWorkCancelled =>
    switch (Zone.current[_workCancelledKey]) {
      final Future<void> cancelled => cancelled,
      _ => null,
    };

/// 跑 [body]，里面建的客户端都能从 [currentWorkCancelled] 接到 [cancelled]。嵌在另一件
/// 可取消的工作里时，外面那件取消也算取消。[cancelled] 为 null 时直接跑。
///
/// 走环境值而不是逐层传参：库管家经操作目录调整理、关联推断，中间那层只有 JSON 参数。
Future<T> runCancellableWork<T>(
  Future<void>? cancelled,
  Future<T> Function() body,
) {
  if (cancelled == null) return body();
  final Future<void>? outer = currentWorkCancelled;
  return runZoned(
    body,
    zoneValues: <Object?, Object?>{
      _workCancelledKey: outer == null
          ? cancelled
          : Future.any<void>(<Future<void>>[outer, cancelled]),
    },
  );
}
