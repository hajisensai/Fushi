import 'dart:async';

/// 扩展仓库刷新协调器（Mihon / LNReader 共用）：
///
/// - 并发的刷新请求合并到同一轮在途 [Future]，避免后来者拿到旧目录或并行写库；
/// - 增 / 改 / 删仓库时调用 [bumpGeneration]，在途刷新结束后若代际已前进且宿主未销毁，
///   在同一个 [Future] 内自动补跑直到代际稳定。
final class OnlineStoreRefreshCoordinator {
  int _generation = 0;
  Future<void>? _inFlight;

  int get generation => _generation;

  /// 仓库集合发生变更（增 / 改 / 删）时调用，使在途刷新结束后补跑一轮。
  void bumpGeneration() {
    _generation++;
  }

  /// 执行 [run] 直到一轮执行前后 [generation] 不再变化（或 [isDisposed] 为真）；
  /// 已有刷新在途时直接复用同一 [Future]。全部轮次稳定且未销毁后调用 [onSettled]。
  Future<void> refreshUntilStable(
    Future<void> Function() run, {
    required bool Function() isDisposed,
    void Function()? onSettled,
  }) {
    final Future<void>? existing = _inFlight;
    if (existing != null) return existing;
    late final Future<void> future;
    future = _loop(run, isDisposed: isDisposed, onSettled: onSettled)
        .whenComplete(() {
          if (identical(_inFlight, future)) _inFlight = null;
        });
    _inFlight = future;
    return future;
  }

  Future<void> _loop(
    Future<void> Function() run, {
    required bool Function() isDisposed,
    void Function()? onSettled,
  }) async {
    int seen;
    do {
      seen = _generation;
      await run();
    } while (seen != _generation && !isDisposed());
    if (!isDisposed()) onSettled?.call();
  }
}
