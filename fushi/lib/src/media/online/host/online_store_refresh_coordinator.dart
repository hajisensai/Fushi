import 'dart:async';

/// 扩展仓库刷新协调器（Mihon / LNReader 共用）：
///
/// - 并发的刷新请求合并到同一轮在途 [Future]，避免后来者拿到旧目录或并行写库；
/// - 只刷一个仓库（`only`）与全量刷新共用这一条在途：全量在跑时单仓请求直接并进去；
///   单仓在跑时来了它盖不住的请求，同一个 [Future] 里接着补一轮；
/// - 增 / 改 / 删仓库时调用 [bumpGeneration]，在途刷新结束后若代际已前进且宿主未销毁，
///   在同一个 [Future] 内自动补跑**全量**直到代际稳定。
final class OnlineStoreRefreshCoordinator {
  int _generation = 0;
  Future<void>? _inFlight;

  /// 正在跑的那一轮的范围；null = 全部仓库。只在 [_inFlight] 非 null 时有意义。
  Set<String>? _running;

  /// 正在跑的那一轮盖不住、要接着补的范围；[_queued] 为 false 时没有。
  Set<String>? _next;
  bool _queued = false;

  int get generation => _generation;

  /// 仓库集合发生变更（增 / 改 / 删）时调用，使在途刷新结束后补跑一轮。
  void bumpGeneration() {
    _generation++;
  }

  /// 执行 [run] 直到一轮执行前后 [generation] 不再变化（或 [isDisposed] 为真）；
  /// 已有刷新在途时复用同一 [Future]（范围不够时排一轮补跑）。[only] 是要刷的仓库
  /// 索引地址，null = 全部。全部轮次稳定且未销毁后调用 [onSettled]。
  Future<void> refreshUntilStable(
    Future<void> Function(Set<String>? only) run, {
    required bool Function() isDisposed,
    void Function()? onSettled,
    Set<String>? only,
  }) {
    final Future<void>? existing = _inFlight;
    if (existing != null) {
      _enqueue(only);
      return existing;
    }
    late final Future<void> future;
    future = _loop(run, only, isDisposed: isDisposed, onSettled: onSettled)
        .whenComplete(() {
          if (identical(_inFlight, future)) _inFlight = null;
        });
    _inFlight = future;
    return future;
  }

  void _enqueue(Set<String>? only) {
    final Set<String>? running = _running;
    if (running == null) return;
    if (only != null && running.containsAll(only)) return;
    final Set<String>? next = _next;
    _next = only == null || (_queued && next == null)
        ? null
        : <String>{...?next, ...only};
    _queued = true;
  }

  Future<void> _loop(
    Future<void> Function(Set<String>? only) run,
    Set<String>? only, {
    required bool Function() isDisposed,
    void Function()? onSettled,
  }) async {
    Set<String>? scope = only;
    bool again;
    do {
      final int seen = _generation;
      _running = scope;
      _next = null;
      _queued = false;
      await run(scope);
      again = seen != _generation || _queued;
      // 仓库集合变了：新加 / 改址的仓库不在原来的范围里，按全量补。
      scope = seen != _generation ? null : _next;
    } while (again && !isDisposed());
    _running = null;
    if (!isDisposed()) onSettled?.call();
  }
}
