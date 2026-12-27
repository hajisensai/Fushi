part of 'srs_deck_list_page.dart';

// 复习首页「已配对设备」分区（用户 2026-11-07 拍板方案 A；取代同步菜单里「复习已配对设备的卡组」那两层页面）：
//
// - 本机牌组树下面，每台声明了远程复习能力的已配对主机一组：组头是设备名、连接状态与三色计数，点组头展开 /
//   收起；展开后是这台主机的牌组树，用的就是本机牌组树的行组件 [_DeckRow] 与同一套色块编排
//   [_srsDeckBandGroups]（设计稿 11-20 #17：以前这里固定走分段卡外壳，成了直角深色条、计数不进药丸、
//   徽章退成主题紫，和本机行两个样子）。数据源换成主机的牌组快照，色块按牌组名取色、与本机同名牌组同色；
//   墨水屏两边一起退回分段卡行；
// - 卡组不下载：组里的行跑在 [SrsRemoteCollectionScope] 里，点行 / 播放 / 自定义学习 / 浏览 / 牌组设置压出的
//   都是本机同一套页面，读写主机的库（见 srs_remote_review_page.dart）；
// - 主机的数字只在它自己那组里显示，不并进本机的「今日计划」（用户同日拍板不要「另有 N 张在别的设备」那行）；
// - 收起 / 展开子牌组只是本机界面状态：远程库不转发 setDeckCollapsed（改主机的牌组结构留给主机自己）；
// - 主机列表、会话与牌组摘要由 [_srsPairedHostsProvider] 在 app 级持有：再进复习页先画上次的结果（组头标明
//   更新时间 / 刷新中），后台用已有会话重读牌组，不重新握手；加载失败只记错误，不清掉上次的牌组。
//   缓存的只是界面要画的牌组摘要（主机的库仍在主机上，翻页 / 作答都实时打到主机）。
// - 牌组摘要连同探测时刻落盘（[kSrsHomePairedCachePrefKey]，设备本地，格式是远程复习的线格式
//   [SrsRemoteWire.deckCache]，读回经同一套校验）：冷启动第一次进复习页也先画上次的数字，再握手重读。
// - 代对不上的主机（只说 V1 的旧主机配说 V2 的本机，或反过来，见 srs_remote_generation.dart）不再悄悄滤掉：
//   照样列一组，组头写明该升级哪一边（[_PairedHost.upgrade]），不握手、不发调用，也不能展开。
// - 探测结果有效期 [kSrsPairedProbeTtl]：过期的已知主机下次进页面自动重探（关了远程复习 / 离线的去掉），
//   不在分区里的主机（新配对、上次没应答）每次进页面都探，所以新上线的主机不用点「立即同步」也能出现。
// - 缓存的是「网络探测」的结果，不是「本机配置门控」：每次进页面都先按本机互联配置（总开关、服务端模式、
//   启用且有凭据的已配对条目，只读本地库）对账——配置里没有了的主机移除并作废会话，凭据变了的当新主机，
//   新出现的只对它探能力 + 握手；配置没变的主机才复用会话。请求层只按 hostId + 凭据挑地址，不看总开关与
//   服务端模式，所以这道门只能在这里。

/// 已配对主机的能力探测结果多久内算数：超过就在下次进页面时重新探（主机关了远程复习 / 已离线的从分区去掉），
/// 不必点「立即同步」。没进分区的主机（新配对 / 上次没应答）不受它限制，每次进页面都探。
const Duration kSrsPairedProbeTtl = Duration(minutes: 15);

/// 首页缓存落盘格式的版本（[kSrsHomePairedCachePrefKey]）；对不上的整份不读（只是首页先画上次数字的缓存，
/// 丢了就等握手重读）。3 = 线格式第 5 代：牌组树按内核视图存（`SrsKernelView`，架构重构 K3）。
const int _kPairedCacheVersion = 3;

/// 进行中的加载被代际判定作废（[_PairedHost.epoch] 变了）。
class _SrsPairedLoadStale implements Exception {
  const _SrsPairedLoadStale();
}

/// 一台已配对主机在首页上的状态。
class _PairedHost {
  _PairedHost(this.target);

  /// 最近一次对账时本机配置里的这台主机（显示名可能随配置更新；hostId 与凭据不变，变了就是另一个 [_PairedHost]）。
  InterconnectHostTarget target;

  /// [next] 是否还是这台主机的同一份配对：同 hostId、同凭据（请求层按这两项挑地址，会话据此仍然有效）。
  bool sameAs(InterconnectHostTarget next) =>
      next.hostId == target.hostId && next.peer.token == target.peer.token;

  /// 连上后的会话（本次运行内复用，不每次进页面都握手）；出错后为 null（下次加载重新握手）。冷启动从落盘缓存
  /// 恢复的主机也是 null。
  SrsRemoteSession? session;

  /// 上次读到的主机牌组（先序），界面用的摘要缓存；还没读到过为 null。加载失败不清它。
  List<SrsDeckSummary>? decks;

  /// [decks] 的落盘格式（[SrsRemoteWire.deckCache]）。
  Map<String, Object?>? deckCache;

  /// [decks] 读到的时刻。
  DateTime? updatedAt;

  /// 最近一次确认它声明了远程复习能力的时刻（超过 [kSrsPairedProbeTtl] 重新探）。
  DateTime? probedAt;

  /// 代对不上时该升级哪一边（[SrsRemoteHostCompat.hostNeedsUpgrade] / [SrsRemoteHostCompat.clientNeedsUpgrade]）；
  /// 能接上时为 null。非 null 时不握手、不读牌组，组头只显示升级提示，下次探测时重判。
  SrsRemoteHostCompat? upgrade;

  /// 会话代次：判成代对不上（[applyCompat]）时加一。进行中的 [_SrsPairedHosts.load] 开头记下它，写回前对不上就
  /// 整次作废（不挂会话、不写牌组、不落错误态），否则先于判定发出的加载会给升级提示下的主机重新挂上会话与牌组。
  int epoch = 0;

  /// 把探测结果 [compat] 记下：能接上清掉升级提示；代对不上就作废会话与上次的牌组（那是另一代主机的数据）。
  void applyCompat(SrsRemoteHostCompat compat) {
    if (compat == SrsRemoteHostCompat.ready) {
      upgrade = null;
      return;
    }
    session?.client.cancelPending();
    epoch++;
    upgrade = compat;
    session = null;
    decks = null;
    deckCache = null;
    updatedAt = null;
    error = null;
    expanded = false;
  }

  /// 组头上的升级提示；能接上时为 null。
  String? get upgradeNotice => switch (upgrade) {
    SrsRemoteHostCompat.hostNeedsUpgrade =>
      t.srs_remote_review_host_upgrade_required,
    SrsRemoteHostCompat.clientNeedsUpgrade =>
      t.srs_remote_review_client_upgrade_required,
    SrsRemoteHostCompat.ready ||
    SrsRemoteHostCompat.unavailable ||
    null => null,
  };

  /// 最近一次加载失败的提示（下次加载开始时清掉）。
  String? error;
  bool loading = false;
  bool expanded = false;

  /// 本机点过的收起 / 展开（不写回主机）；没点过的按主机牌组自身的 collapsed。
  final Map<String, bool> collapsed = <String, bool>{};

  bool isCollapsed(SrsDeckSummary d) =>
      collapsed[d.deck.id] ?? d.deck.collapsed;

  /// 探测结果是否过期（或从没探过）。
  bool probeDue(DateTime now) {
    final DateTime? at = probedAt;
    return at == null || now.difference(at) >= kSrsPairedProbeTtl;
  }

  /// 落盘的一条；还没读到过牌组时没有（冷启动照常探测）。
  Map<String, Object?>? toCache() {
    final Map<String, Object?>? cache = deckCache;
    final DateTime? at = updatedAt;
    final DateTime? probed = probedAt;
    if (cache == null || at == null || probed == null) return null;
    return <String, Object?>{
      'id': target.hostId,
      'at': at.millisecondsSinceEpoch,
      'probed': probed.millisecondsSinceEpoch,
      'decks': cache,
    };
  }
}

/// 落盘缓存里的一台主机（[_PairedHost.toCache] 的读回）。
class _CachedPairedHost {
  const _CachedPairedHost({
    required this.decks,
    required this.deckCache,
    required this.updatedAt,
    required this.probedAt,
  });

  final List<SrsDeckSummary> decks;
  final Map<String, Object?> deckCache;
  final DateTime updatedAt;
  final DateTime probedAt;

  _PairedHost restore(InterconnectHostTarget target) => _PairedHost(target)
    ..decks = decks
    ..deckCache = deckCache
    ..updatedAt = updatedAt
    ..probedAt = probedAt;
}

/// 读回落盘缓存：hostId → 那台主机。格式对不上（版本 / 字段 / 牌组线格式）的条目记进错误日志后不用，
/// 那台主机按冷启动探测；缓存只是先画的数字，主机的库仍以实时读到的为准。
Map<String, _CachedPairedHost> _decodePairedCache(String raw) {
  final Map<String, _CachedPairedHost> out = <String, _CachedPairedHost>{};
  final Object? json;
  try {
    json = jsonDecode(raw);
  } on FormatException catch (e, stack) {
    ErrorLogService.instance.log('SrsPairedHosts.cache', e, stack);
    return out;
  }
  if (json is! Map || json['v'] != _kPairedCacheVersion) return out;
  final Object? hosts = json['hosts'];
  if (hosts is! List) return out;
  for (final Object? h in hosts) {
    if (h case {
      'id': final String id,
      'at': final int at,
      'probed': final int probed,
      'decks': final Map<String, Object?> cache,
    }) {
      try {
        out[id] = _CachedPairedHost(
          decks: SrsRemoteWire.deckCacheFrom(cache),
          deckCache: cache,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(at),
          probedAt: DateTime.fromMillisecondsSinceEpoch(probed),
        );
      } on SrsRemoteWireError catch (e, stack) {
        ErrorLogService.instance.log('SrsPairedHosts.cache', e, stack);
      }
    } else {
      ErrorLogService.instance.log(
        'SrsPairedHosts.cache',
        const SrsRemoteWireError('hosts[]'),
        StackTrace.current,
      );
    }
  }
  return out;
}

/// 首页「已配对设备」的 app 级状态：跟着根容器活，复习页关掉再开不重新探测 / 握手。
final Provider<_SrsPairedHosts> _srsPairedHostsProvider =
    Provider<_SrsPairedHosts>((Ref ref) {
      final _SrsPairedHosts hosts = _SrsPairedHosts(
        connector: ref.read(srsRemoteHostConnectorProvider),
      );
      ref.onDispose(hosts.dispose);
      return hosts;
    });

/// 已配对主机列表与各自的会话 / 牌组摘要缓存。
class _SrsPairedHosts extends ChangeNotifier {
  _SrsPairedHosts({required this.connector});

  final SrsRemoteHostConnector connector;

  /// 主机提供几份 profile 又没有本机这份时让用户选（见 [SrsRemoteHostConnector.open]）。本对象是 app 级的、
  /// 没有界面上下文，由当前显示的复习首页挂上 / 摘下；没有页面时为 null（连接按主机默认 profile 打开）。
  SrsRemoteProfileChooser? chooseProfile;

  List<_PairedHost> hosts = const <_PairedHost>[];
  bool _disposed = false;

  /// 正在按本机配置对账（读本地库，还没开始重读各主机的牌组）：组头照样标「刷新中」。
  bool reconciling = false;

  /// 正在跑的一轮对账（同一时刻只跑一轮：页面重进 / 点刷新撞上时等同一轮）。
  Future<void>? _syncing;

  /// 跑完之后还要不要补一轮全量重探（对账进行中点了「立即同步」）。
  bool _reprobeQueued = false;

  /// 落盘缓存读回过没有（本次运行只读一次：之后内存里的就是最新的）。
  bool _restored = false;

  /// 最近一次写盘的内容（没变就不写，免得白白递增偏好版本号）。
  String? _persisted;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 进复习首页时调：先按本机配置对账（关了互联 / 切成服务端就清空，取消配对或停用的移除），配置没变、探测
  /// 结果没过期（[kSrsPairedProbeTtl]）的主机复用会话、只在后台重读牌组（界面先画缓存）；配置里新出现的、
  /// 上次没应答的、探测结果过期的主机探能力（需要时握手）。冷启动第一次进来先从落盘缓存恢复上次的牌组。
  Future<void> refresh() => _run(reprobeKnown: false);

  /// 全量重探（「立即同步」）：对账后连已在列表里的主机也重新探能力（已有的保留会话、牌组缓存与展开状态），
  /// 再并行读各自的牌组。
  Future<void> probe() {
    if (_syncing != null) {
      _reprobeQueued = true;
      return _syncing!;
    }
    return _run(reprobeKnown: true);
  }

  Future<void> _run({required bool reprobeKnown}) {
    final Future<void>? running = _syncing;
    if (running != null) return running;
    final Future<void> run = _sync(reprobeKnown: reprobeKnown).whenComplete(() {
      _syncing = null;
      _notify();
      _persist();
      if (_reprobeQueued && !_disposed) {
        _reprobeQueued = false;
        srsRunLogged('SrsPairedHosts.probe', probe);
      }
    });
    _syncing = run;
    return run;
  }

  /// 冷启动第一次对账时：落盘缓存里、配置里还有、内存里还没有的主机恢复成上次的样子（没有会话）。
  Map<String, _PairedHost> _restore(List<InterconnectHostTarget> configured) {
    if (_restored) return const <String, _PairedHost>{};
    final String raw = connector.readHomeCache();
    _restored = true;
    _persisted = raw;
    if (raw.isEmpty) return const <String, _PairedHost>{};
    final Map<String, _CachedPairedHost> cached = _decodePairedCache(raw);
    final Set<String> live = <String>{
      for (final _PairedHost h in hosts) h.target.hostId,
    };
    return <String, _PairedHost>{
      for (final InterconnectHostTarget c in configured)
        if (!live.contains(c.hostId))
          if (cached[c.hostId] case final _CachedPairedHost hit)
            c.hostId: hit.restore(c),
    };
  }

  Future<void> _sync({required bool reprobeKnown}) async {
    final List<InterconnectHostTarget> configured;
    reconciling = true;
    _notify();
    try {
      configured = await connector.configured();
    } finally {
      reconciling = false;
    }
    if (_disposed) return;

    // 第一步（纯本地）：配置里没有了 / 凭据变了的主机立刻移除并作废会话，配置门控关闭时清空；冷启动时
    // 落盘缓存里的主机按已知主机接上（先画上次的牌组）。
    final Map<String, _PairedHost> old = <String, _PairedHost>{
      for (final _PairedHost h in hosts) h.target.hostId: h,
      ..._restore(configured),
    };
    final Map<String, _PairedHost> kept = <String, _PairedHost>{};
    for (final InterconnectHostTarget c in configured) {
      final _PairedHost? prev = old[c.hostId];
      if (prev != null && prev.sameAs(c)) {
        prev.target = c;
        kept[c.hostId] = old.remove(c.hostId)!;
      }
    }
    for (final _PairedHost gone in old.values) {
      gone.session?.client.cancelPending();
    }
    hosts = <_PairedHost>[
      for (final InterconnectHostTarget c in configured) ?kept[c.hostId],
    ];
    _notify();

    // 第二步（走网络）：只探需要探的——新出现的 / 凭据变了的 / 上次没应答的 / 探测结果过期的；全量重探时
    // 连已有的一起。探测结果还算数的主机同时用已有会话重读牌组，不等探测。
    final DateTime now = connector.now();
    final Set<String> due = <String>{
      for (final _PairedHost h in kept.values)
        if (reprobeKnown || h.probeDue(now)) h.target.hostId,
    };
    final List<InterconnectHostTarget> candidates = <InterconnectHostTarget>[
      for (final InterconnectHostTarget c in configured)
        if (!kept.containsKey(c.hostId) || due.contains(c.hostId)) c,
    ];
    final Future<Map<String, SrsRemoteHostCompat>> probing = connector
        .probeHosts(candidates);
    final List<Future<void>> loads = <Future<void>>[
      for (final _PairedHost h in kept.values)
        if (!due.contains(h.target.hostId)) load(h),
    ];
    final Map<String, SrsRemoteHostCompat> supported = await probing;
    if (_disposed) {
      await Future.wait(loads);
      return;
    }

    // 合并：探测期间本轮外没人改 [hosts]（同一时刻只跑一轮），按配置顺序排。重探了的已有主机没应答 / 不再
    // 声明能力就去掉（与新主机同一个判据）；代对不上的留在列表里、只显示升级提示，不读牌组。
    final DateTime probedAt = connector.now();
    final List<_PairedHost> reload = <_PairedHost>[];
    final List<_PairedHost> next = <_PairedHost>[];
    for (final InterconnectHostTarget c in configured) {
      final _PairedHost? prev = kept[c.hostId];
      if (prev != null && !due.contains(c.hostId)) {
        next.add(prev);
      } else if (supported[c.hostId] case final SrsRemoteHostCompat compat) {
        final _PairedHost h = (prev ?? _PairedHost(c))
          ..probedAt = probedAt
          ..applyCompat(compat);
        if (h.upgrade == null) reload.add(h);
        next.add(h);
      } else {
        prev?.session?.client.cancelPending();
      }
    }
    hosts = next;
    _notify();
    await Future.wait(<Future<void>>[
      ...loads,
      for (final _PairedHost h in reload) load(h),
    ]);
  }

  /// 重读 [h] 的牌组（还没连上时先握手）。任何失败都落成组头上可重试的错误态：会话作废（下次重新握手），
  /// 上次的牌组缓存保留。连接层 / 主机报的错、回包不合契约（[SrsRemoteBadResponse]）按机读码出文案；其余
  /// 异常记进错误日志，组头出通用的加载失败。
  Future<void> load(_PairedHost h) async {
    // 代对不上的主机不发任何调用（V1 拒绝桩只会回 upgrade_required）。
    if (h.loading || _disposed || h.upgrade != null) return;
    h
      ..loading = true
      ..error = null;
    _notify();
    final int epoch = h.epoch;
    try {
      final SrsRemoteDeckSnapshot snapshot = await _readDecks(h, epoch);
      // 加载期间主机被判成代对不上：结果是另一代主机的数据，丢掉。
      if (h.epoch != epoch) return;
      h
        ..decks = snapshot.decks
        ..deckCache = snapshot.cache
        ..updatedAt = connector.now();
    } on _SrsPairedLoadStale {
      // 握手期间被判成代对不上：新会话已关掉，什么都不写。
    } on InterconnectHostError catch (e, stack) {
      // 被作废的会话上的失败（applyCompat 取消了它的请求）不落成可重试的错误态。
      if (h.epoch != epoch) return;
      if (e is SrsRemoteBadResponse) {
        ErrorLogService.instance.log('SrsPairedHosts.load', e, stack);
      }
      _fail(h, srsRemoteReviewErrorText(e));
    } on SrsRemoteProfileChoiceCancelled {
      if (h.epoch != epoch) return;
      // 没选复习库：组头提示去选，点组头重试时再问一次。
      _fail(h, t.srs_remote_review_choose_profile);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsPairedHosts.load', e, stack);
      if (h.epoch != epoch) return;
      _fail(h, t.srs_home_paired_error_load);
    } finally {
      h.loading = false;
      _notify();
      // 对账一轮里的加载由那一轮结束时统一落盘。
      if (_syncing == null) _persist();
    }
  }

  void _fail(_PairedHost h, String error) {
    h.session?.client.cancelPending();
    h
      ..error = error
      ..session = null;
  }

  /// 用已有会话读牌组；没有会话、或主机回「已换配置」（这个会话绑定的 profile 作废）时握手开新会话再读。
  /// 握手完成时 [h] 的代次已不是 [epoch]（期间被判成代对不上）就关掉新会话、抛 [_SrsPairedLoadStale]，不挂上去。
  Future<SrsRemoteDeckSnapshot> _readDecks(_PairedHost h, int epoch) async {
    final SrsRemoteSession? reused = h.session;
    if (reused != null) {
      try {
        return await reused.store.deckSnapshot();
      } on InterconnectHostError catch (e) {
        if (e.message != SrsRemoteStoreError.profileChanged) rethrow;
        reused.client.cancelPending();
        h.session = null;
      }
    }
    final SrsRemoteSession session = await connector.open(
      h.target,
      chooseProfile: chooseProfile,
    );
    if (h.epoch != epoch) {
      session.client.cancelPending();
      throw const _SrsPairedLoadStale();
    }
    h.session = session;
    return session.store.deckSnapshot();
  }

  /// 把主机列表与牌组摘要写进 [kSrsHomePairedCachePrefKey]（没有主机时写空串，配置门控关掉后不留旧数据）。
  void _persist() {
    if (_disposed) return;
    final String encoded = hosts.isEmpty
        ? ''
        : jsonEncode(<String, Object?>{
            'v': _kPairedCacheVersion,
            'hosts': <Object?>[for (final _PairedHost h in hosts) ?h.toCache()],
          });
    if (encoded == _persisted) return;
    _persisted = encoded;
    srsRunLogged(
      'SrsPairedHosts.persist',
      () => connector.writeHomeCache(encoded),
    );
  }

  void toggleExpanded(_PairedHost h) {
    h.expanded = !h.expanded;
    _notify();
  }

  void setCollapsed(_PairedHost h, SrsDeckSummary deck, bool collapsed) {
    if (h.isCollapsed(deck) == collapsed) return;
    h.collapsed[deck.deck.id] = collapsed;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final _PairedHost h in hosts) {
      h.session?.client.cancelPending();
    }
    super.dispose();
  }
}

/// 首页的「已配对设备」分区：小标题 + 每台主机一组。没有可用主机时页面不放它（见 [_SrsHomeView]）。
class _SrsPairedDevicesSection extends StatelessWidget {
  const _SrsPairedDevicesSection({super.key, required this.paired});

  final _SrsPairedHosts paired;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return ListenableBuilder(
      listenable: paired,
      builder: (BuildContext context, Widget? _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacing.gap * 1.5,
        children: <Widget>[
          _SrsHomeSectionHeader(title: t.srs_home_paired_header),
          for (final _PairedHost h in paired.hosts)
            _SrsPairedDeviceGroup(
              key: ValueKey<String>('srs-paired-${h.target.hostId}'),
              host: h,
              paired: paired,
            ),
        ],
      ),
    );
  }
}

/// 配对主机的远程会话作用域包装（Material / Apple 共用）。
/// 按会话换作用域：重连后是新的远程库，子作用域的 overrideWith 不随重建更新。
class _SrsPairedSessionScope extends StatelessWidget {
  const _SrsPairedSessionScope({required this.host, required this.builder});

  final _PairedHost host;
  final Widget Function(BuildContext context, WidgetRef? ref) builder;

  @override
  Widget build(BuildContext context) {
    final SrsRemoteSession? session = host.session;
    if (session == null) return builder(context, null);
    return SrsRemoteCollectionScope(
      key: ObjectKey(session),
      store: session.store,
      media: session.media,
      child: Consumer(
        builder: (BuildContext context, WidgetRef ref, Widget? _) =>
            builder(context, ref),
      ),
    );
  }
}

/// 配对主机牌组树的非视图折叠/计数模型（Material / Apple 共用）。
class _PairedHostDeckTree {
  factory _PairedHostDeckTree.of(_PairedHost host, WidgetRef? ref) {
    final List<SrsDeckSummary> decks = host.decks ?? const <SrsDeckSummary>[];
    final bool open = host.expanded && ref != null && host.decks != null;
    final Map<String, SrsDeckSummary> byId = <String, SrsDeckSummary>{
      for (final SrsDeckSummary d in decks) d.deck.id: d,
    };
    // 只看子牌组折叠；整组的展开 / 收起由外面那一个 [FushiTreeReveal.section] 管。
    final List<bool> visible = <bool>[
      for (final SrsDeckSummary d in decks)
        !_srsDeckHiddenByCollapse(
          d,
          byId,
          rootId: null,
          collapsed: host.isCollapsed,
        ),
    ];
    final int visibleRows = visible.where((bool v) => v).length;
    final bool empty = decks.isEmpty;
    // 组头是第 0 项，可见的牌组行（或「没有牌组」）接在后面。
    final int count = 1 + visibleRows + (empty ? 1 : 0);
    final Set<String> parents = <String>{
      for (final SrsDeckSummary d in decks)
        if (d.parentId != null) d.parentId!,
    };
    return _PairedHostDeckTree._(
      host: host,
      decks: decks,
      open: open,
      visible: visible,
      empty: empty,
      count: count,
      parents: parents,
      hostId: host.target.hostId,
    );
  }

  const _PairedHostDeckTree._({
    required this.host,
    required this.decks,
    required this.open,
    required this.visible,
    required this.empty,
    required this.count,
    required this.parents,
    required this.hostId,
  });

  final _PairedHost host;
  final List<SrsDeckSummary> decks;
  final bool open;
  final List<bool> visible;
  final bool empty;
  final int count;
  final Set<String> parents;
  final String hostId;

  Widget buildRow(
    int i, {
    required _SrsPairedHosts paired,
    required _PairedDeckActions actions,
    required int index,
    required int rowCount,
    RoundedPolygon? badge,
    _DeckBand? band,
  }) {
    final SrsDeckSummary d = decks[i];
    return FushiTreeReveal(
      key: ValueKey<String>('srs-paired-deck-$hostId-${d.deck.id}'),
      visible: visible[i],
      child: _DeckRow(
        deck: d,
        depth: d.depth,
        badge: badge,
        doneToday: null,
        selected: false,
        deleting: null,
        index: index,
        count: rowCount,
        isDefault: false,
        hasTree: parents.isNotEmpty,
        hasChildren: parents.contains(d.deck.id),
        collapsed: host.isCollapsed(d),
        onSetCollapsed: (bool c) => paired.setCollapsed(host, d, c),
        onOpen: actions.review,
        onReview: actions.review,
        onAction: actions.run,
        canMoveUp: false,
        canMoveDown: false,
        remote: true,
        band: band,
      ),
    );
  }
}

/// 配对主机组头的共享状态与动作（totals / status / retry / onTap）。
class _PairedHeaderViewModel {
  factory _PairedHeaderViewModel.of(
    BuildContext context, {
    required _PairedHost host,
    required _SrsPairedHosts paired,
  }) {
    final List<SrsDeckSummary>? decks = host.decks;
    final _PairedDeckTotals? totals = decks == null
        ? null
        : _PairedDeckTotals.of(decks);
    final String? error = host.error;
    // 展开要有会话（牌组行压出的页面读写主机的库）；只有缓存、会话作废时组头仍画上次的数字，点了重试。
    final bool canExpand = totals != null && host.session != null;
    return _PairedHeaderViewModel._(
      host: host,
      paired: paired,
      totals: totals,
      error: error,
      hostId: host.target.hostId,
      status: _srsPairedStatus(context, host, paired, totals, error),
      canExpand: canExpand,
    );
  }

  const _PairedHeaderViewModel._({
    required this.host,
    required this.paired,
    required this.totals,
    required this.error,
    required this.hostId,
    required this.status,
    required this.canExpand,
  });

  final _PairedHost host;
  final _SrsPairedHosts paired;
  final _PairedDeckTotals? totals;
  final String? error;
  final String hostId;
  final String status;
  final bool canExpand;

  void retry() => srsRunLogged('SrsPairedHosts.load', () => paired.load(host));

  VoidCallback? get onTap => error != null
      ? retry
      : canExpand
      ? () => paired.toggleExpanded(host)
      : null;

  void runHostAction(
    BuildContext context,
    WidgetRef scoped,
    _PairedHostAction action,
  ) => _PairedDeckActions(
    context: context,
    ref: scoped,
    host: host,
    paired: paired,
  ).runHost(action);
}

/// 一台主机：组头 + （展开时）它的牌组树。连上后整组跑在 [SrsRemoteCollectionScope] 里，从组里压出的页面
/// 经 [srsPushPage] 带上同一个作用域，读写主机的库。
class _SrsPairedDeviceGroup extends StatelessWidget {
  const _SrsPairedDeviceGroup({
    super.key,
    required this.host,
    required this.paired,
  });

  final _PairedHost host;
  final _SrsPairedHosts paired;

  @override
  Widget build(BuildContext context) =>
      _SrsPairedSessionScope(host: host, builder: _group);

  /// [ref] 是主机作用域里的 ref；还没连上时为 null（只有组头）。
  Widget _group(BuildContext context, WidgetRef? ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _PairedHostDeckTree tree = _PairedHostDeckTree.of(host, ref);
    final Map<String, int> rootIndex = _srsDeckRootIndex(tree.decks);
    final String hostId = tree.hostId;

    // 色块版式（与本机牌组树同一判据）：组头自成一张设备卡，牌组按顶层切成色块排在下面；
    // 墨水屏仍是组头 + 牌组行连成的一组分段卡。
    final bool bands = shellRedesignActive(context);
    final int headerCount = bands || !tree.open ? 1 : tree.count;
    final List<Widget> rows = <Widget>[];
    if (ref != null) {
      final _PairedDeckActions actions = _PairedDeckActions(
        context: context,
        ref: ref,
        host: host,
        paired: paired,
      );
      int shown = 0;
      Widget rowAt(int i, {required int index, _DeckBand? band}) {
        final int? rootAt = rootIndex[tree.decks[i].deck.id];
        return tree.buildRow(
          i,
          paired: paired,
          actions: actions,
          index: index,
          rowCount: band == null ? tree.count : 1,
          badge: rootAt == null ? null : _srsDeckBadgeShape(rootAt),
          band: band,
        );
      }

      if (bands) {
        final List<Widget> groups = _srsDeckBandGroups(
          context,
          decks: tree.decks,
          baseDepth: 0,
          keyPrefix: 'srs-paired-band-$hostId-',
          rowAt: rowAt,
        );
        for (final Widget g in groups) {
          rows.add(
            Padding(
              key: ValueKey<Object?>(('srs-paired-group', g.key)),
              padding: const EdgeInsets.only(top: kFushiCoverBlockSpacing),
              child: g,
            ),
          );
        }
      } else {
        for (int i = 0; i < tree.decks.length; i++) {
          rows.add(rowAt(i, index: 1 + (tree.visible[i] ? shown++ : shown)));
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SrsPairedDeviceHeader(
          host: host,
          paired: paired,
          count: headerCount,
          ref: ref,
        ),
        FushiTreeReveal.section(
          key: ValueKey<String>('srs-paired-section-$hostId'),
          visible: tree.open,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              ...rows,
              if (tree.empty)
                Padding(
                  key: ValueKey<String>('srs-paired-empty-$hostId'),
                  padding: EdgeInsets.only(
                    top: bands ? kFushiCoverBlockSpacing : 0,
                  ),
                  child: FushiGroupedListItem(
                    index: bands ? 0 : 1,
                    count: bands ? 1 : tree.count,
                    child: FushiListItem(
                      density: srsListDensityOf(context),
                      title: Text(t.srs_remote_review_decks_empty),
                    ),
                  ),
                )
              else
                Padding(
                  key: ValueKey<String>('srs-paired-hint-$hostId'),
                  padding: EdgeInsets.fromLTRB(
                    tokens.spacing.rowHorizontal,
                    tokens.spacing.gap,
                    tokens.spacing.rowHorizontal,
                    0,
                  ),
                  child: Text(
                    t.srs_remote_review_hint,
                    style: context.fushiType.bodySmall.copyWith(
                      color: FushiRoleColors.of(context).secondaryLabel,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

enum _PairedHostAction { addNote, browse, refresh }

/// 一台主机牌组摘要的合计：顶层牌组行之和（顶层已含子牌组，与本机首页同一口径，见 [SrsDeckListData]）。
class _PairedDeckTotals {
  const _PairedDeckTotals({
    required this.cards,
    required this.newCount,
    required this.learnCount,
    required this.review,
  });

  factory _PairedDeckTotals.of(List<SrsDeckSummary> decks) {
    int cards = 0, newCount = 0, learnCount = 0;
    for (final SrsDeckSummary d in decks) {
      if (d.depth != 0) continue;
      cards += d.totalCards;
      newCount += d.newCount;
      learnCount += d.learnCount;
    }
    return _PairedDeckTotals(
      cards: cards,
      newCount: newCount,
      learnCount: learnCount,
      review: SrsReviewCell.ofRoots(decks),
    );
  }

  final int cards;
  final int newCount;
  final int learnCount;
  final SrsReviewCell review;
}

/// 组头副标题里「更新于 …」的时刻：今天只写钟点，更早的带上日期。
String _srsPairedUpdatedText(BuildContext context, DateTime at) {
  final String clock = TimeOfDay.fromDateTime(at).format(context);
  final DateTime now = DateTime.now();
  final bool today =
      at.year == now.year && at.month == now.month && at.day == now.day;
  final String when = today
      ? clock
      : '${MaterialLocalizations.of(context).formatShortMonthDay(at)} $clock';
  return t.srs_home_paired_updated(time: when);
}

/// 组头副标题：没有缓存时「连接中 / 错误」；有缓存时「N 张 · 更新于 … · 刷新中 / 错误」。
/// M3E 组头与 Apple 组头（srs/apple/）共用这一份口径。
String _srsPairedStatus(
  BuildContext context,
  _PairedHost host,
  _SrsPairedHosts paired,
  _PairedDeckTotals? totals,
  String? error,
) {
  final String? upgrade = host.upgradeNotice;
  if (upgrade != null) return upgrade;
  final DateTime? at = host.updatedAt;
  final bool loading = host.loading || paired.reconciling;
  if (totals == null || at == null) {
    return loading ? t.srs_home_paired_connecting : error ?? '';
  }
  return <String>[
    t.srs_home_deck_cards(n: totals.cards),
    _srsPairedUpdatedText(context, at),
    if (loading) t.srs_home_paired_refreshing,
    ?error,
  ].join(' · ');
}

/// 组头：设备图标、名字、状态（连接中 / 出错 / N 张）、三色计数、菜单与展开箭头。点组头展开 / 收起；出错时
/// 点组头重试。
class _SrsPairedDeviceHeader extends StatelessWidget {
  const _SrsPairedDeviceHeader({
    required this.host,
    required this.paired,
    required this.count,
    required this.ref,
  });

  final _PairedHost host;
  final _SrsPairedHosts paired;
  final int count;

  /// 主机作用域里的 ref；还没连上时为 null（没有菜单）。
  final WidgetRef? ref;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _PairedHeaderViewModel vm = _PairedHeaderViewModel.of(
      context,
      host: host,
      paired: paired,
    );
    final _PairedDeckTotals? totals = vm.totals;
    final String hostId = vm.hostId;
    final WidgetRef? scoped = ref;
    return FushiPressScale(
      child: FushiGroupedListItem(
        key: ValueKey<String>('srs-paired-header-$hostId'),
        index: 0,
        count: count,
        onTap: vm.onTap,
        child: Semantics(
          expanded: vm.canExpand ? host.expanded : null,
          child: FushiListItem(
            density: srsListDensityOf(context),
            leading: const FushiListLeadingIcon(FushiIcons.devices),
            title: Text(host.target.displayName),
            subtitle: Text(vm.status),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: tokens.spacing.gap / 2,
              children: <Widget>[
                if (totals != null)
                  SrsCountTriple(
                    dense: true,
                    tight: true,
                    newCount: totals.newCount,
                    learnCount: totals.learnCount,
                    reviewCount: totals.review.due,
                    reviewPending: totals.review.pending,
                    reviewEstimated: totals.review.estimated,
                    reviewEligible: totals.review.eligible,
                  ),
                if (vm.error != null)
                  FushiIconButton(
                    key: ValueKey<String>('srs-paired-retry-$hostId'),
                    icon: FushiIcons.refresh,
                    tooltip: t.retry,
                    onTap: vm.retry,
                  ),
                if (scoped != null)
                  FushiPopupMenuButton<_PairedHostAction>(
                    key: ValueKey<String>('srs-paired-menu-$hostId'),
                    tooltip: t.srs_deck_menu,
                    icon: const FushiIcon(FushiIcons.more),
                    onSelected: (_PairedHostAction a) =>
                        vm.runHostAction(context, scoped, a),
                    itemBuilder: (BuildContext context) =>
                        <PopupMenuEntry<_PairedHostAction>>[
                          PopupMenuItem<_PairedHostAction>(
                            value: _PairedHostAction.addNote,
                            child: Text(t.srs_note_add),
                          ),
                          PopupMenuItem<_PairedHostAction>(
                            value: _PairedHostAction.browse,
                            child: Text(t.srs_browse_title),
                          ),
                          PopupMenuItem<_PairedHostAction>(
                            value: _PairedHostAction.refresh,
                            child: Text(t.refresh),
                          ),
                        ],
                  ),
                if (vm.canExpand)
                  FushiTreeChevron(
                    expanded: host.expanded,
                    child: const FushiIcon(FushiIcons.chevronRight),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 主机牌组上的动作：都在主机作用域里压页（[context] / [ref] 取自 [SrsRemoteCollectionScope] 之下），
/// 回来时重读这台主机的计数。
class _PairedDeckActions {
  const _PairedDeckActions({
    required this.context,
    required this.ref,
    required this.host,
    required this.paired,
  });

  final BuildContext context;
  final WidgetRef ref;
  final _PairedHost host;
  final _SrsPairedHosts paired;

  Future<void> _push(WidgetBuilder builder) async {
    await srsPushPage<void>(context, builder);
    await paired.load(host);
  }

  Future<void> _review(SrsDeckSummary deck, [SrsCustomStudy? custom]) => _push(
    (_) => SrsReviewPage(
      deckId: deck.deck.id,
      deckName: deck.fullName,
      custom: custom,
    ),
  );

  Future<void> _browse({String? query}) => _push(
    (_) => SrsBrowsePage(
      initialQuery: query,
      onChangeNoteType: showSrsChangeNoteTypeFlow,
      onMigrateToFushiCard: srsMigrateNotesToFushiCard,
    ),
  );

  void review(SrsDeckSummary deck) =>
      srsRunLogged('SrsPairedHosts.review', () => _review(deck));

  /// 牌组行菜单（远程只有这三项，见 [_deckMenuItems]）。
  void run(SrsDeckSummary deck, _DeckAction action) {
    switch (action) {
      case _DeckAction.customStudy:
        srsRunLogged(
          'SrsPairedHosts.customStudy',
          () => srsRunCustomStudy(
            context,
            ref,
            deck,
            openReview: (SrsCustomStudy? custom) => _review(deck, custom),
          ),
        );
      case _DeckAction.browse:
        srsRunLogged(
          'SrsPairedHosts.browseDeck',
          () => _browse(query: srsDeckQuery(deck.fullName)),
        );
      case _DeckAction.settings:
        srsRunLogged(
          'SrsPairedHosts.settings',
          () => _push((_) => SrsDeckSettingsPage(deckId: deck.deck.id)),
        );
      case _DeckAction.details ||
          _DeckAction.addChild ||
          _DeckAction.rename ||
          _DeckAction.move ||
          _DeckAction.moveUp ||
          _DeckAction.moveDown ||
          _DeckAction.fillWordAudio ||
          _DeckAction.export ||
          _DeckAction.delete:
        // 远程菜单不出这些项（改主机的牌组结构 / 批量补词音 / 导出留给主机自己）。
        break;
    }
  }

  void runHost(_PairedHostAction action) {
    switch (action) {
      case _PairedHostAction.addNote:
        srsRunLogged(
          'SrsPairedHosts.addNote',
          () => _push((_) => const SrsNoteEditorPage()),
        );
      case _PairedHostAction.browse:
        srsRunLogged('SrsPairedHosts.browse', _browse);
      case _PairedHostAction.refresh:
        srsRunLogged('SrsPairedHosts.load', () => paired.load(host));
    }
  }
}
