/// 种子快照总线：同一个后端绑定（kind / profile / fingerprint）只有一处在拉
/// [TorrentBackend.listTorrents]，管线观察、任务面板、桌面小组件等观测方都从这里
/// 读或订阅，不再各自起 Timer 去拉全量。
///
/// - [read]：一次性读取。比 [notBefore] 新的结果直接复用；同一绑定正在拉时并入
///   那一次（不并发重复读同一后端）。管线每轮 drain 用本轮起点当 [notBefore]，
///   于是一轮里同一后端只列一次，结果分给本轮各任务。
/// - [watch]：订阅。有订阅者时每个绑定一个轮询循环（[activeInterval]），最后
///   一个订阅者取消即停；没有订阅者不轮询。
/// - [refresh]：立刻补一轮（用户动作后面板要马上看到新状态）。
///
/// 与设计系统无关的纯 Dart 观测层（无 Flutter 依赖）。
library;

import 'dart:async';

import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// 列出某个绑定当前全部种子的函数（调用方负责解析出真实后端、用完关闭）。
typedef TorrentSnapshotLister = Future<List<TorrentSnapshot>> Function();

/// 某个绑定一次观测的结果（按小写 info hash 索引）。
final class TorrentObservation {
  TorrentObservation({
    required Map<String, TorrentSnapshot> byHash,
    required this.observedAt,
  }) : byHash = Map<String, TorrentSnapshot>.unmodifiable(byHash);

  final Map<String, TorrentSnapshot> byHash;
  final DateTime observedAt;

  TorrentSnapshot? operator [](String hash) => byHash[hash.toLowerCase()];
}

final class TorrentObservationHub {
  TorrentObservationHub({
    this.activeInterval = const Duration(seconds: 3),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// 有订阅者时的轮询间隔。
  final Duration activeInterval;
  final DateTime Function() _now;
  final Map<String, _Binding> _bindings = <String, _Binding>{};
  bool _disposed = false;

  _Binding _binding(String key) =>
      _bindings.putIfAbsent(key, () => _Binding(key));

  /// 最近一次观测；从没观测过 = null。
  TorrentObservation? latest(String key) => _bindings[key]?.latest;

  /// 一次性读取：已有不早于 [notBefore] 的结果就复用，否则并入正在进行的那次
  /// 拉取或新拉一次。拉取失败向调用方抛出（不缓存失败）。
  Future<TorrentObservation> read(
    String key,
    TorrentSnapshotLister list, {
    DateTime? notBefore,
  }) {
    if (_disposed) throw StateError('TorrentObservationHub is disposed');
    final _Binding binding = _binding(key);
    final TorrentObservation? cached = binding.latest;
    if (cached != null &&
        notBefore != null &&
        !cached.observedAt.isBefore(notBefore)) {
      return Future<TorrentObservation>.value(cached);
    }
    return _pull(binding, list);
  }

  Future<TorrentObservation> _pull(
    _Binding binding,
    TorrentSnapshotLister list,
  ) {
    final Future<TorrentObservation>? inflight = binding.inflight;
    if (inflight != null) return inflight;
    final DateTime startedAt = _now();
    final Future<TorrentObservation> pull = () async {
      final List<TorrentSnapshot> snapshots = await list();
      final TorrentObservation observation = TorrentObservation(
        byHash: <String, TorrentSnapshot>{
          for (final TorrentSnapshot s in snapshots) s.hash.toLowerCase(): s,
        },
        observedAt: startedAt,
      );
      binding.latest = observation;
      binding.controller?.add(observation);
      return observation;
    }();
    binding.inflight = pull;
    unawaited(
      pull.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(binding.inflight, pull)) binding.inflight = null;
      }),
    );
    return pull;
  }

  /// 订阅某个绑定的观测流。首个订阅者触发一次立即拉取并起轮询循环；拉取失败
  /// 不向订阅者报错（观测是增强信息），下一轮再试。[list] 以最近一个订阅者给的为准。
  Stream<TorrentObservation> watch(String key, TorrentSnapshotLister list) {
    if (_disposed) return const Stream<TorrentObservation>.empty();
    final _Binding binding = _binding(key);
    binding.lister = list;
    final StreamController<TorrentObservation> controller =
        binding.controller ??= StreamController<TorrentObservation>.broadcast(
          onListen: () => _startPolling(binding),
          onCancel: () => _stopPolling(binding),
        );
    return controller.stream;
  }

  /// 立刻补拉一轮（有订阅者的绑定才有意义；没有就什么也不做）。
  void refresh(String key) {
    final _Binding? binding = _bindings[key];
    final TorrentSnapshotLister? list = binding?.lister;
    if (binding == null || list == null || binding.timer == null) return;
    unawaited(_pull(binding, list).then<void>((_) {}, onError: (Object _) {}));
  }

  /// 全部有订阅者的绑定立刻补拉一轮。
  void refreshAll() {
    for (final String key in _bindings.keys.toList(growable: false)) {
      refresh(key);
    }
  }

  void _startPolling(_Binding binding) {
    if (_disposed || binding.timer != null) return;
    void tick() {
      final TorrentSnapshotLister? list = binding.lister;
      if (list == null) return;
      unawaited(
        _pull(binding, list).then<void>((_) {}, onError: (Object _) {}),
      );
    }

    binding.timer = Timer.periodic(activeInterval, (_) => tick());
    tick();
  }

  void _stopPolling(_Binding binding) {
    binding.timer?.cancel();
    binding.timer = null;
  }

  void dispose() {
    _disposed = true;
    for (final _Binding binding in _bindings.values) {
      _stopPolling(binding);
      unawaited(binding.controller?.close());
    }
    _bindings.clear();
  }
}

final class _Binding {
  _Binding(this.key);

  final String key;
  TorrentObservation? latest;
  Future<TorrentObservation>? inflight;
  StreamController<TorrentObservation>? controller;
  TorrentSnapshotLister? lister;
  Timer? timer;
}
