/// 「本机已有的下载内容」的后端视图：配置容得下的**全部**后端合成一个
/// [TorrentBackend]，列表合并、按种子所在的后端分派操作。
///
/// `auto` 的新任务落点会随内置引擎可用性在内置与外接 qB 之间翻转（BUG-5731），之前
/// 落在另一台后端上的种子仍在做种。任务面板、种子详情、改名 / 移动、整理文件名这类
/// 「对已有内容做操作」的入口以前只问当前落点那一台：翻转后另一台上的任务在面板里
/// 消失，整理文件名列不到 qB 上的种子、把在做种的文件当成普通文件直接在磁盘上改名
/// （做种当场断）。现在这些入口一律拿 [RoutedTorrentBackend]
/// （[TorrentBackendFactory.routed]）：
///
/// - 投递新任务、探测连接、分类问**落点**那一台（[primary]，与
///   [TorrentBackendFactory.forEnqueue] 同一条规则），只在第一次用到时才建；
/// - 能力位按 [TorrentFeatureScope] 分两类、结构上分开取：顶层 [capabilities] 只含
///   投递类（[TorrentFeatureScope.enqueue]，问落点那一台）；针对**某一颗**种子的
///   能力位（暂停 / 详情 / 摘种子 / tracker / 批量优先级 / 本机会话诊断，
///   [TorrentFeatureScope.holder]）只能经 [capabilitiesOf] 取，会话读数（详情里的
///   DHT、监听端口）只能经 [backendFor] 取到种子所在那台再问。顶层 [sessionStatus]
///   恒为 null（视图没有「一个会话」）。落点是内置引擎、种子在 qB 上时，qB 任务不能
///   套内置引擎的能力位与会话诊断，反之亦然；把 [RoutedTorrentBackend] 当普通
///   [TorrentBackend] 读顶层时，按种子的能力最多表现为「不支持」，不会张冠李戴；
/// - 列种子合并全部持有者（[holders]）的结果，落点那一台一旦建过也算在内；
/// - 对单个种子的操作（文件列表、改名、移动、暂停、删除、详情……）分派到它所在的
///   那一台（[backendOf]），问遍了、确实哪台都没有时交给落点那一台按它自己的契约答。
///
/// 连不上（[TorrentBackendUnreachable]，[TorrentBackend.listTorrents] 的类型化失败）按
/// 台记，不拖垮整个视图：一台连不上时其余持有者照样列、照样分派；但连不上的那台不能替
/// 自己作证——它上面有没有某颗种子是**未知**，不是「没有」。所以
/// [listTorrentsByBackend] 把连不上的几台随结果一起交出（[RoutedTorrentListing]），
/// 视图自己的 [listTorrents] 只在结果完整时返回（不完整抛，空列表仍只代表「确实没有」），
/// 问遍了找不到又有连不上的，[backendOf] 抛、单颗操作不落到落点那一台去。
///
/// 持有者只是配置容得下、此刻可用且配好了的后端（[classifyTorrentBackendClaim]）；
/// 内置引擎里一个种子都没有时不算持有者（不为列个表去建会话，BUG-1053）。配置容得
/// 下、但此刻不可用、又可能有内容的后端列在 [unreachable] 里：要对「这些文件在不在
/// 做种」下结论的调用方（整理文件名）据此判「说不清」，不当成没有。
///
/// 与设计系统无关的纯 Dart 层（引擎包，不依赖 Flutter）。
library;

import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend_selection.dart'
    show UnavailableTorrentBackend;

/// [RoutedTorrentBackend] 里的一台后端：具体后端名 + 第一次用到时才建的实例。
final class RoutedTorrentBackendMember {
  RoutedTorrentBackendMember(this.backend, TorrentBackend Function() open)
    : _open = open;

  /// 具体后端名（`embedded` / `qbittorrent` / `fushi_host`）。
  final String backend;

  final TorrentBackend Function() _open;
  TorrentBackend? _instance;

  TorrentBackend get _connection => _instance ??= _open();

  void _close() {
    _instance?.close();
    _instance = null;
  }
}

/// 列种子时带上它所在的后端（[RoutedTorrentBackend.listTorrentsByBackend]）。
typedef RoutedTorrentSnapshot = ({String backend, TorrentSnapshot torrent});

/// 列种子时连不上的一台：具体后端名 + 它报的原因（[TorrentBackendUnreachable.reason]）。
typedef RoutedTorrentUnreachable = ({String backend, String reason});

/// [RoutedTorrentBackend.listTorrentsByBackend] 的结果：问到的那几台列出的种子，与
/// 连不上的那几台（它们上面有什么是未知的，调用方不能把没列出来当成没有）。
typedef RoutedTorrentListing = ({
  List<RoutedTorrentSnapshot> torrents,
  List<RoutedTorrentUnreachable> unreachable,
});

/// 一颗种子在视图里的归属（[RoutedTorrentBackend._ownershipOf]）。
sealed class _Ownership {
  const _Ownership();
}

/// 在 [member] 上。
final class _Owned extends _Ownership {
  const _Owned(this.member);

  final RoutedTorrentBackendMember member;
}

/// 问遍了全部持有者，确实哪台都没有。
const _Ownership _absent = _Absent();

final class _Absent extends _Ownership {
  const _Absent();
}

/// 问到的那几台都没有，但有连不上的：它可能在连不上的某一台上。
final class _Unknown extends _Ownership {
  const _Unknown(this.unreachable);

  final List<({RoutedTorrentBackendMember member, String reason})> unreachable;

  TorrentBackendUnreachable get failure => TorrentBackendUnreachable(
    _describeUnreachable(<RoutedTorrentUnreachable>[
      for (final u in unreachable)
        (backend: u.member.backend, reason: u.reason),
    ]),
  );
}

String _describeUnreachable(List<RoutedTorrentUnreachable> unreachable) =>
    unreachable
        .map((RoutedTorrentUnreachable u) => '${u.backend}: ${u.reason}')
        .join('; ');

/// 见库注释。由 [TorrentBackendFactory.routed] 构造；调用方用完 `close()`。
final class RoutedTorrentBackend implements TorrentBackend {
  RoutedTorrentBackend({
    required RoutedTorrentBackendMember primary,
    required List<RoutedTorrentBackendMember> holders,
    required this.unreachable,
  }) : _primary = primary,
       _holders = holders;

  /// 只有一台后端的视图（宿主只配了一台 / 测试替身）：它既是落点也是唯一的持有者。
  factory RoutedTorrentBackend.single(
    String backend,
    TorrentBackend connection,
  ) {
    final RoutedTorrentBackendMember only = RoutedTorrentBackendMember(
      backend,
      () => connection,
    );
    return RoutedTorrentBackend(
      primary: only,
      holders: <RoutedTorrentBackendMember>[only],
      unreachable: const <String>[],
    );
  }

  final RoutedTorrentBackendMember _primary;
  final List<RoutedTorrentBackendMember> _holders;

  /// 配置容得下、可能有内容、但此刻不可用的后端（内置引擎缺运行库 / 下载服务还没
  /// 备好路径）。它们上面的种子此刻既列不到也动不了。
  final List<String> unreachable;

  /// 种子 info hash（小写）→ 它所在的那台。
  final Map<String, RoutedTorrentBackendMember> _owners =
      <String, RoutedTorrentBackendMember>{};

  /// 投递新任务落在哪台后端（具体后端名）。
  String get primaryBackend => _primary.backend;

  /// 持有已有内容的后端（具体后端名，落点那一台在前）。
  List<String> get holders => <String>[
    for (final RoutedTorrentBackendMember m in _members) m.backend,
  ];

  /// 参与列表与分派的后端：持有者，加上建过的落点那一台。
  List<RoutedTorrentBackendMember> get _members => <RoutedTorrentBackendMember>[
    if (_primary._instance != null &&
        !_holders.any(
          (RoutedTorrentBackendMember m) => m.backend == _primary.backend,
        ))
      _primary,
    ..._holders,
  ];

  TorrentBackend get _enqueue {
    for (final RoutedTorrentBackendMember m in _holders) {
      if (m.backend == _primary.backend) return m._connection;
    }
    return _primary._connection;
  }

  static String _key(String torrentId) => torrentId.trim().toLowerCase();

  /// [torrentId] 所在的那台后端（具体后端名）；问遍了全部持有者、确实哪台都没有 →
  /// null。问到的那几台都没有、又有连不上的 → 抛 [TorrentBackendUnreachable]（在不在、
  /// 在哪台都说不清，调用方不能按「没有」或按落点那一台处理）。
  Future<String?> backendOf(String torrentId) async =>
      switch (await _ownershipOf(torrentId)) {
        _Owned(:final RoutedTorrentBackendMember member) => member.backend,
        _Absent() => null,
        final _Unknown unknown => throw unknown.failure,
      };

  Future<_Ownership> _ownershipOf(String torrentId) async {
    final String id = _key(torrentId);
    if (id.isEmpty) return _absent;
    final RoutedTorrentBackendMember? known = _owners[id];
    if (known != null) return _Owned(known);
    final List<RoutedTorrentBackendMember> members = _members;
    // 只有一台时种子只可能在它上面，不必去问。
    if (members.length == 1) return _Owned(members.single);
    final List<({RoutedTorrentBackendMember member, String reason})>
    unreachable = <({RoutedTorrentBackendMember member, String reason})>[];
    for (final RoutedTorrentBackendMember m in members) {
      try {
        if (await findTorrentByHash(m._connection, id) != null) {
          _owners[id] = m;
          return _Owned(m);
        }
      } on TorrentBackendUnreachable catch (e) {
        // 一台连不上不拖垮其余几台：接着问，它上面有没有记为未知。
        unreachable.add((member: m, reason: e.reason));
      }
    }
    return unreachable.isEmpty ? _absent : _Unknown(unreachable);
  }

  /// 单个种子的操作落到哪台：它所在的那台；问遍了确实哪台都没有时落点那一台（按它
  /// 自己的契约答「没有这颗」）。问到的都没有、连不上的只有一台：种子只可能在那台上
  /// （或哪儿都没有），交给它按自己的容错契约答（此刻连不上就是失败值）；连不上的
  /// 不止一台：说不清在哪台，交给 [UnavailableTorrentBackend]——操作一律答失败值、
  /// 能力位为空，不落到落点那一台去。
  Future<TorrentBackend> _routeTo(String torrentId) async =>
      switch (await _ownershipOf(torrentId)) {
        _Owned(:final RoutedTorrentBackendMember member) => member._connection,
        _Absent() => _enqueue,
        _Unknown(:final unreachable) when unreachable.length == 1 =>
          unreachable.single.member._connection,
        final _Unknown unknown => UnavailableTorrentBackend(
          unknown.failure.reason,
        ),
      };

  /// [torrentId] 所在那台后端的连接；问遍了确实哪台都没有时落点那一台（新任务就投在
  /// 那里）；说不清在哪台时见 [_routeTo]。
  ///
  /// 针对某一颗种子要读能力位或会话状态（种子详情的详情能力 / DHT / 本机会话诊断
  /// 横幅）一律从这里取：本视图顶层的 [capabilities] 不含按种子的能力位，
  /// [sessionStatus] 恒为 null。种子在别的持有者上时不会为此去建落点那一台。返回的连接归本
  /// 视图所有：调用方不 close，本视图 close 之后不再用它。
  Future<TorrentBackend> backendFor(String torrentId) => _routeTo(torrentId);

  /// [torrentId] 所在那台后端的能力位（暂停 / 恢复、详情、摘种子的闸门按它判）。
  Future<TorrentBackendCapabilities> capabilitiesOf(String torrentId) async =>
      (await _routeTo(torrentId)).capabilities;

  /// 列全部持有者的种子并带上所在后端；同一颗种子只记第一台（落点那一台在前）。
  ///
  /// 连不上的那台（[TorrentBackendUnreachable]）记进结果的 `unreachable`，其余几台照样
  /// 列：要对「列表是不是完整」下结论的调用方（整理文件名核对做种）看它，不把没列出来
  /// 当成没有。不抛 [TorrentBackendUnreachable]。
  Future<RoutedTorrentListing> listTorrentsByBackend({
    String? category,
    Set<String>? hashes,
  }) async {
    final List<RoutedTorrentSnapshot> out = <RoutedTorrentSnapshot>[];
    final List<RoutedTorrentUnreachable> unreachable =
        <RoutedTorrentUnreachable>[];
    final Set<String> seen = <String>{};
    for (final RoutedTorrentBackendMember m in _members) {
      final List<TorrentSnapshot> listed;
      try {
        listed = await m._connection.listTorrents(
          category: category,
          hashes: hashes,
        );
      } on TorrentBackendUnreachable catch (e) {
        unreachable.add((backend: m.backend, reason: e.reason));
        continue;
      }
      for (final TorrentSnapshot torrent in listed) {
        final String id = _key(torrent.hash);
        if (!seen.add(id)) continue;
        _owners[id] = m;
        out.add((backend: m.backend, torrent: torrent));
      }
    }
    return (torrents: out, unreachable: unreachable);
  }

  // ── 投递 / 会话级：问落点那一台 ──

  /// 落点那一台的**投递类**能力位（[TorrentFeatureScope.enqueue]）。按种子的能力位
  /// 不在其中，用 [capabilitiesOf]。
  @override
  TorrentBackendCapabilities get capabilities =>
      _enqueue.capabilities.scoped(TorrentFeatureScope.enqueue);

  @override
  Future<TorrentProbeOutcome> probeConnection() => _enqueue.probeConnection();

  @override
  Future<bool> prepareCategory(String category) =>
      _enqueue.prepareCategory(category);

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) => _enqueue.addTorrent(
    magnetOrUrl,
    category: category,
    savePath: savePath,
    sequential: sequential,
    firstLastPiecePrio: firstLastPiecePrio,
  );

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) => _enqueue.addTorrentMetainfo(
    payload,
    category: category,
    savePath: savePath,
    sequential: sequential,
    firstLastPiecePrio: firstLastPiecePrio,
  );

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) => _enqueue.addTorrentMetainfoPaused(
    payload,
    category: category,
    savePath: savePath,
  );

  /// 恒为 null：几台后端合成的视图没有「一个会话」，会话读数属于
  /// [TorrentEngineFeature.detail]（按种子的能力位，顶层 [capabilities] 不含），
  /// 按契约答失败值。某一颗种子所在会话的读数经 [backendFor]。
  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async => null;

  // ── 已有内容：合并 / 按所在后端分派 ──

  /// 合并列表，按 [TorrentBackend.listTorrents] 的契约只交完整结果：有连不上的那台时，
  /// 只有按 [hashes] 问、且每一颗都在问到的那几台上找到了才算完整；否则抛
  /// [TorrentBackendUnreachable]（空列表 / 缺了几颗不能代表「没有」）。要部分结果的调用
  /// 方用 [listTorrentsByBackend]。
  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    final RoutedTorrentListing listing = await listTorrentsByBackend(
      category: category,
      hashes: hashes,
    );
    final List<TorrentSnapshot> torrents = <TorrentSnapshot>[
      for (final RoutedTorrentSnapshot s in listing.torrents) s.torrent,
    ];
    if (listing.unreachable.isEmpty) return torrents;
    if (hashes != null) {
      final Set<String> found = <String>{
        for (final TorrentSnapshot t in torrents) _key(t.hash),
      };
      if (hashes.every((String h) => found.contains(_key(h)))) return torrents;
    }
    throw TorrentBackendUnreachable(_describeUnreachable(listing.unreachable));
  }

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      (await _routeTo(torrentId)).listFiles(torrentId);

  /// 问遍参与分派的每一台：哪台答 [TorrentPresence.present] 就在那台；都不是时，只有
  /// 每一台都确证不在、且没有此刻不可用的后端（[unreachable] 与问不到的那几台）才答
  /// [TorrentPresence.absent]——它可能就在连不上的那台上，那样抛
  /// [TorrentBackendUnreachable]；有一台答「有、但不归你」/「说不准」就照答。
  @override
  Future<TorrentPresence> torrentPresence(String torrentId) async {
    final String id = _key(torrentId);
    final List<RoutedTorrentUnreachable> failed = <RoutedTorrentUnreachable>[
      for (final String backend in unreachable)
        (backend: backend, reason: 'unavailable'),
    ];
    final Set<TorrentPresence> answers = <TorrentPresence>{};
    for (final RoutedTorrentBackendMember m in _members) {
      final TorrentPresence presence;
      try {
        presence = await m._connection.torrentPresence(id);
      } on TorrentBackendUnreachable catch (e) {
        failed.add((backend: m.backend, reason: e.reason));
        continue;
      }
      if (presence == TorrentPresence.present) {
        _owners[id] = m;
        return TorrentPresence.present;
      }
      answers.add(presence);
    }
    if (answers.contains(TorrentPresence.heldElsewhere)) {
      return TorrentPresence.heldElsewhere;
    }
    if (failed.isNotEmpty) {
      throw TorrentBackendUnreachable(_describeUnreachable(failed));
    }
    return answers.contains(TorrentPresence.unconfirmed)
        ? TorrentPresence.unconfirmed
        : TorrentPresence.absent;
  }

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async =>
      (await _routeTo(torrentId)).renameFile(torrentId, fileIndex, newPath);

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async => (await _routeTo(torrentId)).moveStorage(torrentId, newSavePath);

  @override
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  ) async => (await _routeTo(torrentId)).addTrackers(torrentId, trackerUrls);

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    final bool ok = await (await _routeTo(
      torrentId,
    )).removeTorrent(torrentId, deleteFiles: deleteFiles);
    if (ok) _owners.remove(_key(torrentId));
    return ok;
  }

  @override
  Future<bool> pauseTorrent(String torrentId) async =>
      (await _routeTo(torrentId)).pauseTorrent(torrentId);

  @override
  Future<bool> resumeTorrent(String torrentId) async =>
      (await _routeTo(torrentId)).resumeTorrent(torrentId);

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) async =>
      (await _routeTo(torrentId)).listPeers(torrentId);

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId) async =>
      (await _routeTo(torrentId)).listTrackers(torrentId);

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async =>
      (await _routeTo(torrentId)).filePriorities(torrentId);

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) async => (await _routeTo(
    torrentId,
  )).setFilePriority(torrentId, fileIndex, priority);

  @override
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  ) async => (await _routeTo(
    torrentId,
  )).setFilePriorities(torrentId, fileIndexes, priority);

  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) async =>
      (await _routeTo(torrentId)).pieceStates(torrentId);

  @override
  void close() {
    _primary._close();
    for (final RoutedTorrentBackendMember m in _holders) {
      m._close();
    }
    _owners.clear();
  }
}
