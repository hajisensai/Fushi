/// 种子快照总线：同一个后端绑定（kind / profile / fingerprint）只有一处在拉
/// [TorrentBackend.listTorrents]，管线观察、任务面板、桌面小组件等观测方都从这里
/// 读或订阅，不再各自起 Timer 去拉全量。拉全量这件事本身也只在总线里（库私有的
/// `_listEntireBackend`）：外部只交「怎么解析出这个绑定的后端」，拿不到列举函数。
///
/// - [TorrentObservationHub.read]：一次性读取。不早于 `notBefore` 拉完、且在该绑定
///   最近一次变更**之后**才开始的结果直接复用；同一绑定同一变更代里正在拉时并入
///   那一次。管线每轮 drain 用本轮起点（一轮久过轮询间隔时用一个间隔之前）当
///   `notBefore`，于是同一后端一次列表分给本轮各任务。
/// - [TorrentObservationHub.watch]：订阅。有订阅者时每个绑定一个轮询循环，最后
///   一个订阅者取消即停；没有订阅者不轮询。
/// - [TorrentObservationHub.invalidate]：「后端变了」的唯一口子（投递 / 删除 /
///   暂停 / 恢复 / 挪位置 / 用户动作）。作废该绑定已有的观测与变更前就在飞的那次
///   拉取，有订阅者时立刻补拉一轮。对后端的写操作经
///   [TorrentObservationHub.trackMutations] 包一层后自动走这里。
///
/// 与设计系统无关的纯 Dart 观测层（无 Flutter 依赖）。
library;

import 'dart:async';

import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_core/fushi_core.dart' show InvariantError;

/// 解析出某个绑定的真实后端（调用方负责后端的生命周期）。总线拿它列全量；
/// 解析失败与列举失败一样向 [TorrentObservationHub.read] 的调用方抛出。
typedef TorrentBindingResolver = Future<TorrentBackend> Function();

/// 某个绑定一次观测的结果（按小写 info hash 索引）。
final class TorrentObservation {
  TorrentObservation({
    required Map<String, TorrentSnapshot> byHash,
    required this.observedAt,
  }) : byHash = Map<String, TorrentSnapshot>.unmodifiable(byHash);

  final Map<String, TorrentSnapshot> byHash;

  /// 拉取**完成**的时刻，新鲜度（`notBefore`）按它算：按开始算，列一次比新鲜度窗口还久
  /// 的后端刚拉完就过期，每个读者都要重列。变更有没有被看到由变更代判断，与它无关。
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

  /// 一次性读取：已有不早于 [notBefore]、且开始于最近一次变更之后的结果就复用，
  /// 否则并入同一变更代里正在进行的那次拉取或新拉一次。拉取失败向调用方抛出
  /// （不缓存失败）。
  Future<TorrentObservation> read(
    String key,
    TorrentBindingResolver resolve, {
    DateTime? notBefore,
  }) {
    if (_disposed) throw InvariantError('TorrentObservationHub is disposed');
    final _Binding binding = _binding(key);
    final TorrentObservation? cached = binding.latest;
    if (cached != null &&
        binding.latestEpoch == binding.epoch &&
        notBefore != null &&
        !cached.observedAt.isBefore(notBefore)) {
      return Future<TorrentObservation>.value(cached);
    }
    return _pull(binding, resolve);
  }

  Future<TorrentObservation> _pull(
    _Binding binding,
    TorrentBindingResolver resolve,
  ) {
    final Future<TorrentObservation>? inflight = binding.inflight;
    // 变更前就在飞的拉取看不到这次变更，不并给变更后的读者。
    if (inflight != null && binding.inflightEpoch == binding.epoch) {
      return inflight;
    }
    final int epoch = binding.epoch;
    final Future<TorrentObservation> pull = () async {
      final List<TorrentSnapshot> snapshots = await _listEntireBackend(
        await resolve(),
      );
      final TorrentObservation observation = TorrentObservation(
        byHash: <String, TorrentSnapshot>{
          for (final TorrentSnapshot s in snapshots) s.hash.toLowerCase(): s,
        },
        observedAt: _now(),
      );
      // 较旧变更代的拉取晚到时不覆盖较新的观测（latest 供诊断，按 >= 更新）；
      // 只把**当前**变更代的观测推给订阅者——变更后的那次拉取还没回来时，
      // 变更前就在飞的那次晚到也不能让面板闪回旧状态。
      if (epoch >= binding.latestEpoch) {
        binding.latest = observation;
        binding.latestEpoch = epoch;
      }
      if (epoch == binding.epoch) binding.controller?.add(observation);
      return observation;
    }();
    binding.inflight = pull;
    binding.inflightEpoch = epoch;
    unawaited(
      pull.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(binding.inflight, pull)) binding.inflight = null;
      }),
    );
    return pull;
  }

  /// 订阅某个绑定的观测流。首个订阅者触发一次立即拉取并起轮询循环；拉取失败
  /// 不向订阅者报错（观测是增强信息），下一轮再试。[resolve] 以最近一个订阅者
  /// 给的为准。
  Stream<TorrentObservation> watch(String key, TorrentBindingResolver resolve) {
    if (_disposed) return const Stream<TorrentObservation>.empty();
    final _Binding binding = _binding(key);
    binding.resolver = resolve;
    final StreamController<TorrentObservation> controller =
        binding.controller ??= StreamController<TorrentObservation>.broadcast(
          onListen: () => _startPolling(binding),
          onCancel: () => _stopPolling(binding),
        );
    return controller.stream;
  }

  /// 后端 [key] 变了：作废已有观测与变更前在飞的拉取（之后的 [read] 不再复用
  /// 它们）；有订阅者时立刻补拉一轮，面板不必等下一个轮询节拍。
  void invalidate(String key) {
    if (_disposed) return;
    final _Binding binding = _binding(key);
    binding.epoch += 1;
    final TorrentBindingResolver? resolve = binding.resolver;
    if (resolve == null || binding.timer == null) return;
    unawaited(
      _pull(binding, resolve).then<void>((_) {}, onError: (Object _) {}),
    );
  }

  /// 全部绑定都按「后端变了」处理（用户动作后面板要马上看到新状态）。
  void invalidateAll() {
    for (final String key in _bindings.keys.toList(growable: false)) {
      invalidate(key);
    }
  }

  /// 把 [backend] 包一层：每次写操作（投递、删除、暂停、恢复、挪位置、改名、
  /// 改优先级、加 tracker）结束后都 [invalidate] 绑定 [key]，于是经这个句柄做的
  /// 变更不可能被同一绑定上的旧观测掩盖。
  ///
  /// 同一 ([key], [backend]) 总是拿到同一个包装（身份稳定：按后端实例去重的
  /// 调用方不会因为包装而多列一次）。
  TorrentBackend trackMutations(String key, TorrentBackend backend) {
    // 已经是本总线为同一绑定包过的：原样交回（不认类型，认登记）。
    if (_wrapperKeys[backend] == key) return backend;
    final Expando<_MutationTrackingBackend> wrappers = _wrappers.putIfAbsent(
      key,
      () => Expando<_MutationTrackingBackend>('torrent mutation tracking'),
    );
    final _MutationTrackingBackend? existing = wrappers[backend];
    if (existing != null) return existing;
    final _MutationTrackingBackend wrapper = _MutationTrackingBackend(
      this,
      key,
      backend,
    );
    _wrapperKeys[wrapper] = key;
    return wrappers[backend] = wrapper;
  }

  final Map<String, Expando<_MutationTrackingBackend>> _wrappers =
      <String, Expando<_MutationTrackingBackend>>{};

  /// 本总线造出的包装 → 它所属的绑定键。
  final Expando<String> _wrapperKeys = Expando<String>('torrent wrapper key');

  void _startPolling(_Binding binding) {
    if (_disposed || binding.timer != null) return;
    void tick() {
      final TorrentBindingResolver? resolve = binding.resolver;
      if (resolve == null) return;
      unawaited(
        _pull(binding, resolve).then<void>((_) {}, onError: (Object _) {}),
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

  /// 变更代：每次 [TorrentObservationHub.invalidate] 加一。
  int epoch = 0;
  TorrentObservation? latest;

  /// [latest] 那次拉取开始时的变更代。
  int latestEpoch = -1;
  Future<TorrentObservation>? inflight;

  /// [inflight] 开始时的变更代。
  int inflightEpoch = -1;
  StreamController<TorrentObservation>? controller;
  TorrentBindingResolver? resolver;
  Timer? timer;
}

/// 列出 [backend] 里**全部**种子（按 hash 认领、不按分类过滤）：整个仓库里观测方
/// 拉全量的唯一一处，库私有——外部经 [TorrentObservationHub.read] /
/// [TorrentObservationHub.watch] 取观测，找一颗用 [findTorrentByHash]。
Future<List<TorrentSnapshot>> _listEntireBackend(TorrentBackend backend) =>
    backend.listTorrents();

/// [TorrentObservationHub.trackMutations] 的包装：读操作原样转发，写操作结束后
/// （无论成败——失败的写也可能已改了后端一半）作废绑定的观测。
final class _MutationTrackingBackend implements TorrentBackend {
  _MutationTrackingBackend(this.hub, this.key, this.inner);

  final TorrentObservationHub hub;
  final String key;
  final TorrentBackend inner;

  Future<T> _mutating<T>(Future<T> Function() write) async {
    try {
      return await write();
    } finally {
      hub.invalidate(key);
    }
  }

  @override
  TorrentBackendCapabilities get capabilities => inner.capabilities;

  @override
  Future<TorrentProbeOutcome> probeConnection() => inner.probeConnection();

  @override
  Future<bool> prepareCategory(String category) =>
      inner.prepareCategory(category);

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) => _mutating(
    () => inner.addTorrent(
      magnetOrUrl,
      category: category,
      savePath: savePath,
      sequential: sequential,
      firstLastPiecePrio: firstLastPiecePrio,
    ),
  );

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) => inner.listTorrents(category: category, hashes: hashes);

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) =>
      inner.listFiles(torrentId);

  @override
  Future<TorrentPresence> torrentPresence(String torrentId) =>
      inner.torrentPresence(torrentId);

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) => _mutating(() => inner.renameFile(torrentId, fileIndex, newPath));

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) => _mutating(() => inner.moveStorage(torrentId, newSavePath));

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) => _mutating(
    () => inner.addTorrentMetainfo(
      payload,
      category: category,
      savePath: savePath,
      sequential: sequential,
      firstLastPiecePrio: firstLastPiecePrio,
    ),
  );

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) => _mutating(
    () => inner.addTorrentMetainfoPaused(
      payload,
      category: category,
      savePath: savePath,
    ),
  );

  @override
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  ) => _mutating(() => inner.addTrackers(torrentId, trackerUrls));

  @override
  Future<bool> removeTorrent(String torrentId, {bool deleteFiles = false}) =>
      _mutating(() => inner.removeTorrent(torrentId, deleteFiles: deleteFiles));

  @override
  Future<bool> pauseTorrent(String torrentId) =>
      _mutating(() => inner.pauseTorrent(torrentId));

  @override
  Future<bool> resumeTorrent(String torrentId) =>
      _mutating(() => inner.resumeTorrent(torrentId));

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) =>
      inner.listPeers(torrentId);

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId) =>
      inner.listTrackers(torrentId);

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) =>
      inner.filePriorities(torrentId);

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) => _mutating(() => inner.setFilePriority(torrentId, fileIndex, priority));

  @override
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  ) => _mutating(
    () => inner.setFilePriorities(torrentId, fileIndexes, priority),
  );

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() => inner.sessionStatus();

  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) =>
      inner.pieceStates(torrentId);

  @override
  void close() => inner.close();
}
