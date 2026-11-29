/// 远程复习库的客户端（docs/specs/2026-11-01-srs-remote-review-design.md）：已配对设备不下载卡组，直接在
/// 互联主机的复习库上复习。
///
/// [SrsRemoteStore] 实现 [SrsDbStore] 的接口，每次调用转发到主机（线格式 V2：`/api/srs/remote2/call`，请求体带
/// `g: 4`），复习页 / 笔记编辑 / 牌组设置 / 浏览等页面原样跑在它上面（`srs_remote_review_page.dart` 在子作用域里把
/// `srsStoreProvider` 换成它），所以功能与在本机复习一致。实体搬主机内核算好的视图 `{id, tag, v}`，经与本机同一份
/// 解码器（srs_entity_views.dart）在本机物化（[SrsRemoteWire]）；笔记类型与牌组树按视图标签缓存，没变就不再搬。
/// ID 一律是主机集合里的规范 ID：内置实体 ID 取主机信封里的那一份、归一问主机的 `canonical_ids`，不在本机派生。
/// 卡面媒体按名字拉进本机缓存（[SrsRemoteMediaStore]）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_edit_history.dart';
import 'package:fushi_engine/srs/srs_entity_views.dart'
    show kSrsEntityViewsBatchMax;
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi/src/srs/srs_card_media.dart' show srsCardReferencedMedia;
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/sync/interconnect_host_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_targets.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

export 'package:fushi_engine/srs/srs_remote_store.dart'
    show SrsRemoteStoreError, SrsRemoteWireError;
export 'package:fushi_engine/srs/srs_remote_generation.dart'
    show SrsRemoteHostCompat, SrsRemoteHostGeneration;

/// 一台互联主机的远程复习库端点。失败抛 [InterconnectHostError]，`message` 是主机的机读码
/// （[SrsRemoteStoreError] 的常量）或连接层的码（[InterconnectHostError.unreachableCode] 等）。
class SrsRemoteHostClient extends InterconnectHostClient {
  SrsRemoteHostClient({
    required super.repository,
    required super.peer,
    super.httpClient,
    super.pinnedClientFactory,
    int Function()? localOffsetMin,
  }) : localOffsetMin = localOffsetMin ?? SrsDayContext.localOffsetMin;

  /// 本机此刻的 UTC 偏移（分钟）。远程会话里「今天」的时区取用户手上这台设备：每次调用都带上
  /// （[kSrsRemoteDeviceOffsetKey]），主机按它算日界；翻日时刻仍是 profile 同步的那一份。
  final int Function() localOffsetMin;

  /// 这次调用要带给主机的偏移：越出现实时区范围时不带（主机按自己的偏移算，与旧客户端相同）。
  int? get deviceOffsetMin => srsRemoteDeviceOffset(localOffsetMin());

  /// 一次调用（V2）；回包是整个信封（`result` 之外还有主机的集合、内置 ID、修订号、牌组树标签、时钟）。
  /// [collection]：握手时看到的集合，握手之后的读写都带上（主机期间换了集合就 409 `profile_changed`）。
  ///
  /// 对端回 404 而没有机读码：它不认 V2 前缀，是只说 V1 的旧主机（新主机复习关着时回 503 `unavailable`），报成
  /// 426 [SrsRemoteStoreError.upgradeRequired]——界面提示「主机需要升级」，不当成连不上。
  Future<Map<String, dynamic>> call(
    String op, {
    Map<String, Object?> args = const <String, Object?>{},
    String? profile,
    String? request,
    String? collection,
  }) async {
    try {
      return await postJson(
        '${kSrsRemoteStoreV2PathPrefix}call',
        body: <String, dynamic>{
          kSrsRemoteGenerationKey: kSrsRemoteStoreV2Generation,
          'op': op,
          'args': args,
          'profile': ?profile,
          'request': ?request,
          'col': ?collection,
          kSrsRemoteDeviceOffsetKey: ?deviceOffsetMin,
        },
        timeout: const Duration(seconds: 30),
        authErrorMessage: 'SRS remote store authentication rejected',
      );
    } on InterconnectHostError catch (e) {
      if (e.statusCode == 404 && e.message == 'HTTP 404') {
        throw const InterconnectHostError(
          SrsRemoteStoreError.upgradeRequired,
          statusCode: 426,
        );
      }
      rethrow;
    }
  }

  /// 主机是否声明了 V2 远程复习库（本构建能连的那一代）。null = 没有应答。
  Future<bool?> supportsRemoteStore() =>
      declaresCapability(kSrsRemoteStoreCapabilityV2);

  /// 主机远程复习的代（按 `/api/capabilities` 的能力位，[srsRemoteHostGenerationOf]）。null = 没有应答。
  Future<SrsRemoteHostGeneration?> remoteGeneration() async {
    final Map<Object?, Object?>? declared = await capabilities();
    return declared == null ? null : srsRemoteHostGenerationOf(declared);
  }

  /// 一个媒体文件的字节；主机没有时 null。
  Future<Uint8List?> media(String name) async {
    final http.Response? r = await getFromHost(
      '${kSrsRemoteStoreV2PathPrefix}media/${Uri.encodeComponent(name)}',
      timeout: const Duration(seconds: 30),
    );
    return r?.bodyBytes;
  }
}

/// 探一台对端远程复习的代。null = 没有应答。
typedef SrsRemoteGenerationProbe =
    Future<SrsRemoteHostGeneration?> Function(
      SyncRepository repository,
      FushiClientUrl peer,
    );

/// 远程复习的代际探测（一次性 client，探完关掉它的连接）。[probeSrsRemoteHosts] 的默认探测。
Future<SrsRemoteHostGeneration?> probeSrsRemoteGeneration(
  SyncRepository repository,
  FushiClientUrl peer,
) async {
  final SrsRemoteHostClient client = SrsRemoteHostClient(
    repository: repository,
    peer: peer,
  );
  try {
    return await client.remoteGeneration();
  } finally {
    client.cancelPending();
  }
}

/// [candidates]（[configuredInterconnectHostTargets] 列出的）逐台探远程复习的代，按本机能说的线格式配对
/// （[srsRemoteHostCompat]）：hostId → 能不能接上。没应答、超过 [timeout]、探测抛错、没有远程复习
/// （[SrsRemoteHostCompat.unavailable]）的主机不在结果里；代对不上的主机在结果里，界面列出来并标明该升级哪边，
/// 不再悄悄滤掉。各 host 并发探测。
Future<Map<String, SrsRemoteHostCompat>> probeSrsRemoteHosts(
  SyncRepository repository,
  List<InterconnectHostTarget> candidates, {
  SrsRemoteGenerationProbe probe = probeSrsRemoteGeneration,
  Duration timeout = const Duration(seconds: 6),
}) async {
  Future<SrsRemoteHostCompat> compatOf(InterconnectHostTarget target) async {
    try {
      final SrsRemoteHostGeneration? generation = await probe(
        repository,
        target.peer,
      ).timeout(timeout);
      return generation == null
          ? SrsRemoteHostCompat.unavailable
          : srsRemoteHostCompat(generation);
    } catch (_) {
      return SrsRemoteHostCompat.unavailable;
    }
  }

  final List<SrsRemoteHostCompat> results = await Future.wait(
    candidates.map(compatOf),
  );
  return <String, SrsRemoteHostCompat>{
    for (int i = 0; i < candidates.length; i++)
      if (results[i] != SrsRemoteHostCompat.unavailable)
        candidates[i].hostId: results[i],
  };
}

/// [candidates] 里此刻能直接连上远程复习库的那些（[probeSrsRemoteHosts] 判为 [SrsRemoteHostCompat.ready]，
/// 顺序不变）。代对不上的（[SrsRemoteHostCompat.hostNeedsUpgrade] / [SrsRemoteHostCompat.clientNeedsUpgrade]）不在内。
Future<List<InterconnectHostTarget>> filterSrsRemoteStoreTargets(
  SyncRepository repository,
  List<InterconnectHostTarget> candidates, {
  SrsRemoteGenerationProbe probe = probeSrsRemoteGeneration,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final Map<String, SrsRemoteHostCompat> compat = await probeSrsRemoteHosts(
    repository,
    candidates,
    probe: probe,
    timeout: timeout,
  );
  return <InterconnectHostTarget>[
    for (final InterconnectHostTarget c in candidates)
      if (compat[c.hostId] == SrsRemoteHostCompat.ready) c,
  ];
}

/// 主机的回包不合契约（[SrsRemoteWireError]）：按 [InterconnectHostError] 的形状抛，机读码是
/// [SrsRemoteStoreError.badResponse]，页面与别的远程失败走同一套文案和重试。[op] 是哪一次调用，
/// [cause] 带着出错的路径（写进错误日志）。
class SrsRemoteBadResponse extends InterconnectHostError {
  const SrsRemoteBadResponse(this.op, this.cause)
    : super(SrsRemoteStoreError.badResponse, statusCode: 200);

  final String op;
  final SrsRemoteWireError cause;

  @override
  String toString() => '${SrsRemoteStoreError.badResponse} ($op): $cause';
}

/// 一台主机牌组摘要的快照：[decks] 给界面画，[cache] 是落盘格式（[SrsRemoteWire.deckCache]）。
typedef SrsRemoteDeckSnapshot = ({
  List<SrsDeckSummary> decks,
  Map<String, Object?> cache,
});

/// 握手回包里主机提供的 profile（老主机 / 桌面 host 不带 = 空）。
List<SrsRemoteServedProfile> srsServedProfilesOf(Map<String, dynamic> hello) {
  final Object? raw = hello['profiles'];
  if (raw is! List) return const <SrsRemoteServedProfile>[];
  return <SrsRemoteServedProfile>[
    for (final Object? e in raw)
      if (e is Map && e['uid'] is String)
        SrsRemoteServedProfile.fromJson(e.cast<String, Object?>()),
  ];
}

/// 用户在「选哪份复习库」时取消了。
class SrsRemoteProfileChoiceCancelled implements Exception {
  const SrsRemoteProfileChoiceCancelled();
}

/// 打开主机上的哪一份 profile（见 [SrsRemoteStore.connect]）：本机自己的在 [served] 里 → 它；主机提供不止一份
/// 又没有本机的 → [chooseProfile]（没给就用主机默认）；其余 → 主机默认 [hostDefault]。
Future<String> srsPickRemoteProfile({
  required String hostDefault,
  required List<SrsRemoteServedProfile> served,
  String? preferProfile,
  Future<String?> Function(List<SrsRemoteServedProfile> profiles)?
  chooseProfile,
}) async {
  if (preferProfile != null &&
      served.any((SrsRemoteServedProfile p) => p.uid == preferProfile)) {
    return preferProfile;
  }
  if (served.length < 2 || chooseProfile == null) return hostDefault;
  final String? chosen = await chooseProfile(served);
  if (chosen == null) throw const SrsRemoteProfileChoiceCancelled();
  return chosen;
}

/// 主机上的复习库（见文件头）。本类没覆盖的 [SrsDbStore] 成员（导入、同步、备份等库管理）调用时抛
/// [UnsupportedError]：它们不在复习会话可达的页面里，守卫测试核对可达页面用到的成员都已覆盖。
///
/// 回包一律经 [SrsRemoteWire] 的解码器校验（[_call]）：不合契约抛 [SrsRemoteBadResponse]，不漏成 `TypeError`。
class SrsRemoteStore implements SrsDbStore, SrsRemoteForwarding {
  SrsRemoteStore._(
    this._client,
    this.profileUid, {
    required this.engine,
    this.prefetchMedia,
  });

  /// 握手：读主机当前的 profile 与状态。
  ///
  /// 主机同时提供几份 profile 时（无头服务端，握手回包带 `profiles`）：本机自己的 profile（[preferProfile]）在
  /// 里面就直接打开那一份；不在就交给 [chooseProfile] 让用户选（返回 null = 用户取消，抛
  /// [SrsRemoteProfileChoiceCancelled]）。主机只有一份（桌面 host、老服务端）时照旧打开主机的那一份。
  static Future<SrsRemoteStore> connect(
    SrsRemoteHostClient client, {
    required FsrsEngine engine,
    String? preferProfile,
    Future<String?> Function(List<SrsRemoteServedProfile> profiles)?
    chooseProfile,
    Future<void> Function(Set<String> names)? prefetchMedia,
  }) async {
    Map<String, dynamic> hello = await client.call('hello');
    final String hostDefault = _parse('hello', () {
      final Object? p = hello['profile'];
      if (p is! String) throw const SrsRemoteWireError('profile');
      return p;
    });
    final String pick = await srsPickRemoteProfile(
      hostDefault: hostDefault,
      served: srsServedProfilesOf(hello),
      preferProfile: preferProfile,
      chooseProfile: chooseProfile,
    );
    if (pick != hostDefault) {
      hello = await client.call('hello', profile: pick);
    }
    final SrsRemoteEnvelope envelope = _parse('hello', () {
      final SrsRemoteEnvelope e = SrsRemoteWire.envelopeFrom(hello);
      if (e.profile == null) throw const SrsRemoteWireError('profile');
      return e;
    });
    final SrsRemoteStore store = SrsRemoteStore._(
      client,
      envelope.profile!,
      engine: engine,
      prefetchMedia: prefetchMedia,
    );
    // V2 主机的信封总带集合与内置 ID：缺了说明对端不合契约，不用派生值顶上。
    _parse('hello', () {
      if (envelope.collection == null) throw const SrsRemoteWireError('col');
      if (envelope.roots == null) throw const SrsRemoteWireError('ids');
    });
    store._absorb(envelope);
    return store;
  }

  /// 解码失败统一换成 [SrsRemoteBadResponse]（嵌套调用抛出的已经是它，原样穿过）。
  static T _parse<T>(String op, T Function() decode) {
    try {
      return decode();
    } on SrsRemoteWireError catch (e) {
      throw SrsRemoteBadResponse(op, e);
    }
  }

  final SrsRemoteHostClient _client;

  @override
  final String profileUid;

  /// 渲染出卡面之后、交给页面之前把卡面引用的媒体拉进本机缓存（`[sound:]` 播放读本地文件）。
  final Future<void> Function(Set<String> names)? prefetchMedia;

  /// 主机这份 profile 绑定的集合（信封的 `col`）；握手之后的读写都带上它（[SrsRemoteHostClient.call]），
  /// 只在握手时取一次，之后回包里看到别的集合就报 profile_changed（[_absorb]）。
  String? _collection;

  /// 主机集合里根上内置实体的规范 ID（信封的 `ids`）；握手之后恒非空。
  SrsRemoteRootIds? _roots;

  int _revision = 0;

  /// 收到过主机的修订号（之后它再动才算变化）。
  bool _seenRevision = false;

  /// 发过几条变更事件（[_write] 据此判断这次写入报过没有）。
  int _announced = 0;
  String _fingerprint = '';
  String _treeTag = '';
  bool _rwkvReady = false;
  String? _device;
  int _clockOffsetMs = 0;
  SrsTimeSource _timeSource = SrsTimeSource.wall;

  _RemoteTree? _tree;
  ({String fp, int? tz, SrsDayContext day})? _day;
  final Map<String, ({String tag, SrsNoteTypeView view})> _types =
      <String, ({String tag, SrsNoteTypeView view})>{};

  /// 本机读到的每张卡的最后一条日志：作答时交给主机核对卡在此期间变没变（别的设备 / 主机自己复习过）。
  final Map<String, String?> _bases = <String, String?>{};

  final Random _random = Random.secure();

  /// 主机那边不跑 RWKV 的装配：RWKV 在主机上跑，这里的赋值不起作用。
  @override
  SrsRwkvScheduling? rwkv;

  /// 主机 RWKV 的准备状态（信封里的 `rwkv` / `rk`）：复习页「等 RWKV」时显示它、听它的「就绪」重新排队、
  /// 出错时经它让主机重试。作用域里由 `srsRwkvStatusProvider` 交给页面。
  late final SrsRemoteRwkvStatus hostRwkv = SrsRemoteRwkvStatus._(this);

  void _absorb(SrsRemoteEnvelope e) {
    final String? col = e.collection;
    if (col != null && col != _collection) {
      if (_collection == null) {
        _collection = col;
      } else {
        // 主机这份 profile 换了集合（并入 / 认领）：按旧集合缓存的视图、ID、作答基准全部作废，并且不在这里悄悄
        // 换成新集合——页面手里的卡 / 笔记 ID 都按旧集合，报 profile_changed 让上层重新握手；`_collection` 留着旧值，
        // 之后的读写主机照样回 409，不会按新集合落写。
        _tree = null;
        _types.clear();
        _day = null;
        _bases.clear();
        throw const InterconnectHostError(
          SrsRemoteStoreError.profileChanged,
          statusCode: 409,
        );
      }
    }
    _roots = e.roots ?? _roots;
    // 主机的修订号动了（本会话的写入、或主机 / 别的设备在底下写了）：线上没有逐实体的变更清单，按「全变了」报。
    final int? hostRevision = e.revision;
    // 握手的那一包（[_collection] 刚认下）只立基线。
    if (hostRevision != null &&
        _seenRevision &&
        hostRevision != _revision &&
        !_changes.isClosed) {
      _announced++;
      _changes.add(const SrsStoreChange.everything(SrsChangeOrigin.remote));
    }
    _revision = e.revision ?? _revision;
    if (hostRevision != null) _seenRevision = true;
    _fingerprint = e.fingerprint ?? _fingerprint;
    _treeTag = e.treeTag ?? _treeTag;
    _rwkvReady = e.rwkvReady;
    hostRwkv._absorb(e.rwkvReady, e.rwkvStatus);
    _device = e.device ?? _device;
    final int? now = e.nowMs;
    if (now != null) {
      _clockOffsetMs = now - DateTime.now().millisecondsSinceEpoch;
      _timeSource = SrsTimeSource.parse(e.timeSource);
    }
  }

  String _newRequestId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${_random.nextInt(1 << 32).toRadixString(36)}';

  /// 信封与 `result` 都经校验：先吸收信封（修订号、树标签、时钟），再交 [decode] 解 `result`。
  /// [decode] 可以再发调用（取牌组树 / 笔记类型），那些调用自己的解码失败已换成 [SrsRemoteBadResponse]。
  Future<T> _call<T>(
    String op,
    Map<String, dynamic> envelope,
    FutureOr<T> Function(Object? result) decode,
  ) async {
    try {
      _absorb(SrsRemoteWire.envelopeFrom(envelope));
      return await decode(envelope['result']);
    } on SrsRemoteWireError catch (e) {
      throw SrsRemoteBadResponse(op, e);
    }
  }

  Future<T> _read<T>(
    String op,
    Map<String, Object?>? args,
    FutureOr<T> Function(Object? result) decode,
  ) async => _call(
    op,
    await _client.call(
      op,
      args: args ?? const <String, Object?>{},
      profile: profileUid,
      collection: _collection,
    ),
    decode,
  );

  /// 写操作：请求 id 只生成一次，连接层失败（回包丢了）用同一个 id 重发一次——主机按 id 去重，不会写两遍。
  Future<T> _write<T>(
    String op,
    Map<String, Object?> args,
    FutureOr<T> Function(Object? result) decode,
  ) async {
    final String request = _newRequestId();
    Map<String, dynamic> env;
    try {
      env = await _client.call(
        op,
        args: args,
        profile: profileUid,
        request: request,
        collection: _collection,
      );
    } on InterconnectHostError catch (e) {
      if (e.message != InterconnectHostError.unreachableCode) rethrow;
      env = await _client.call(
        op,
        args: args,
        profile: profileUid,
        request: request,
        collection: _collection,
      );
    }
    final int announced = _announced;
    final T out = await _call(op, env, decode);
    // 写成功了而信封里的修订号没动（或没带）：照样报一次，订阅方不靠主机的修订号口径。
    if (_announced == announced && !_changes.isClosed) {
      _announced++;
      _changes.add(const SrsStoreChange.everything(SrsChangeOrigin.remote));
    }
    return out;
  }

  static void _ignore(Object? _) {}

  // ---------------------------------------------------------------- 同步成员

  SrsRemoteRootIds get _rootIds =>
      _roots ??
      (throw StateError('SrsRemoteStore: root ids come with the handshake'));

  /// 主机集合里内置默认牌组的规范 ID（信封的 `ids`，不在本机按 uid 派生）。
  @override
  String get defaultDeckId => _rootIds.defaultDeck;

  /// 同 [defaultDeckId]：内置 Lapis 笔记类型。
  @override
  String get lapisNoteTypeId => _rootIds.lapis;

  /// 同 [defaultDeckId]：内置 Fushi 卡片笔记类型。
  @override
  String get fushiCardNoteTypeId => _rootIds.fushiCard;

  /// 规范 ID 问主机的内核（`canonicalIds` → `canonical_ids`，只读），逐项对应；一次最多
  /// [kSrsEntityViewsBatchMax] 条，多了分批。
  @override
  Future<List<String>> canonicalIds(List<String> ids) async {
    final List<String> out = <String>[];
    for (int at = 0; at < ids.length; at += kSrsEntityViewsBatchMax) {
      final List<String> chunk = ids.sublist(
        at,
        min(at + kSrsEntityViewsBatchMax, ids.length),
      );
      final List<String> got = await _read('canonicalIds', <String, Object?>{
        'ids': chunk,
      }, SrsRemoteWire.stringsFrom);
      if (got.length != chunk.length) {
        throw SrsRemoteBadResponse(
          'canonicalIds',
          SrsRemoteWireError('result(${got.length} != ${chunk.length})'),
        );
      }
      out.addAll(got);
    }
    return out;
  }

  @override
  int get revision => _revision;
  @override
  String get contentFingerprint => _fingerprint;
  @override
  String get deckTreeKey => _treeTag;
  @override
  bool get isClosed => false;

  /// 本机的排程内核。评分与预览在主机上算（走 [_call]）；本机这份只给在本机算的展示用（记忆曲线、
  /// 算法默认参数）。
  @override
  final FsrsEngine engine;

  /// 远程库没有本机的缓存行变更日志：[cacheChangesSince] 一律答 null（调用方按「答不了」整份重读 / 逐项比对，
  /// 见 srs_review_freshness.dart）。
  @override
  int get cacheGeneration => 0;
  @override
  ({Set<String> notes, Set<String> cards})? cacheChangesSince(int generation) =>
      null;

  /// 主机在同步集合里的设备 ID（修改历史据此标出「本机」= 主机写的）。
  @override
  String? get sync2Device => _device;

  /// 主机的复习时钟：最近一次回包里的主机此刻 + 之后本机走过的量。
  @override
  (int, SrsTimeSource) now() =>
      (DateTime.now().millisecondsSinceEpoch + _clockOffsetMs, _timeSource);

  /// 主机上没有跨调用的事务：每个写操作在主机上各自独占执行。
  @override
  Future<T> runExclusive<T>(Future<T> Function() body) => body();

  /// 远程库的变更流：回包信封里主机的修订号一动就发一条（[_absorb]），来源 [SrsChangeOrigin.remote]。
  @override
  Stream<SrsStoreChange> get changes => _changes.stream;
  final StreamController<SrsStoreChange> _changes =
      StreamController<SrsStoreChange>.broadcast();

  /// 远程会话没有绑定变化：主机换了集合时按 `profile_changed` 报错重新握手（[_absorb]）。
  @override
  Stream<void> get bindingChanges => const Stream<void>.empty();

  /// 变化随每个回包的信封来，没有要主动去认的。
  @override
  void checkForChanges({
    SrsChangeOrigin unattributed = SrsChangeOrigin.external,
  }) {}

  @override
  bool instantActiveFor(SrsDeckTree tree, String deckId) =>
      _rwkvReady &&
      tree
          .schedulingConfig(
            tree.effectiveDeckOf(deckId, fallback: defaultDeckId),
          )
          .algorithm
          .usesRwkv;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'SrsRemoteStore: ${invocation.memberName} is not available on a remote '
    'collection',
  );

  /// 复习的翻日时刻是本机设置的同步那一份：只由本机激活副本读写（`AppModel.setStatDayResetHourByUser` /
  /// `adoptSyncedDayRollover`，都走 `SrsProfileStores` 的本地副本）。远程复习库是主机的数据，本机日界设置不读
  /// 也不改它；远程会话里的「今天」取主机的 [dayContext]：翻日时刻是主机 profile 的，时区是本机报过去的偏移
  /// （[SrsRemoteHostClient.localOffsetMin]）。
  @override
  Future<SrsDayRollover?> syncedDayRollover() => throw UnsupportedError(
    'SrsRemoteStore: the day rollover setting is local-only; read it from '
    'the local active store, not a remote collection',
  );

  @override
  Future<SrsDayRollover?> setDayRolloverHour(int hour) =>
      throw UnsupportedError(
        'SrsRemoteStore: the day rollover setting is local-only; it is never '
        'written to a remote collection',
      );

  // ---------------------------------------------------------------- 牌组 / 笔记类型缓存

  Future<_RemoteTree> _currentEntry() async {
    final _RemoteTree? cached = _tree;
    if (cached != null && cached.tag == _treeTag) return cached;
    final List<SrsEntityView> views = await _read(
      'deckTree',
      null,
      SrsRemoteWire.viewsFrom,
    );
    final _RemoteTree entry = _RemoteTree(
      _treeTag,
      views,
      _parse('deckTree', () => SrsRemoteWire.deckTreeFrom(views)),
    );
    _tree = entry;
    return entry;
  }

  Future<SrsDeckTree> _currentTree() async => (await _currentEntry()).tree;

  /// 按引用 `{id, tag}` 取笔记类型视图：缓存里标签一致的直接用，其余一次搬齐。
  Future<List<SrsNoteTypeView>> _typesOf(List<SrsRemoteTypeRef> refs) async {
    final List<String> missing = <String>[
      for (final SrsRemoteTypeRef r in refs)
        if (_types[r.id]?.tag != r.tag) r.id,
    ];
    if (missing.isNotEmpty) {
      final List<SrsEntityView> wire = await _read(
        'noteTypeViews',
        <String, Object?>{'ids': missing},
        SrsRemoteWire.viewsFrom,
      );
      final List<SrsNoteTypeView> views = _parse(
        'noteTypeViews',
        () => SrsRemoteWire.noteTypesFrom(_rootIds, wire),
      );
      final Map<String, String> tags = <String, String>{
        for (final SrsEntityView v in wire) v.id: v.tag,
      };
      for (final SrsNoteTypeView v in views) {
        _types[v.id] = (tag: tags[v.id]!, view: v);
      }
    }
    return <SrsNoteTypeView>[
      for (final SrsRemoteTypeRef r in refs)
        if (_types[r.id] case final ({String tag, SrsNoteTypeView view}) hit)
          hit.view,
    ];
  }

  SrsCardCacheRow? _remember(SrsCardCacheRow? row) {
    if (row != null) _bases[row.id] = row.lastLogId;
    return row;
  }

  List<SrsCardCacheRow> _rows(Object? json) {
    final List<SrsCardCacheRow> rows = SrsRemoteWire.cardRowsFrom(json);
    rows.forEach(_remember);
    return rows;
  }

  Map<String, SrsNoteView?> _notesFrom(Object? json, Iterable<String> ids) {
    final List<SrsNoteView> views = SrsRemoteWire.notesFrom(
      SrsRemoteWire.viewsFrom(json),
    );
    final Map<String, SrsNoteView> byId = <String, SrsNoteView>{
      for (final SrsNoteView v in views) v.id: v,
    };
    return <String, SrsNoteView?>{for (final String id in ids) id: byId[id]};
  }

  // ---------------------------------------------------------------- 读

  @override
  Future<SrsDayContext> dayContext() async {
    // 本机换了时区（带的偏移变了）也要重取：主机按每次调用带的偏移算。
    final int? tz = _client.deviceOffsetMin;
    final ({String fp, int? tz, SrsDayContext day})? cached = _day;
    if (cached != null && cached.fp == _fingerprint && cached.tz == tz) {
      return cached.day;
    }
    final SrsDayContext day = await _read(
      'dayContext',
      null,
      SrsRemoteWire.dayContextFrom,
    );
    _day = (fp: _fingerprint, tz: tz, day: day);
    return day;
  }

  @override
  Future<SrsDeckTree> deckTree() async {
    // 先问一次主机拿到当前树标签（缓存命中时不再搬树）。
    if (_tree == null) return _currentTree();
    await _read('hello', null, _ignore);
    return _currentTree();
  }

  Future<(List<SrsDeckSummary>, _RemoteTree)> _summaries() =>
      _read('deckSummaries', null, (Object? json) async {
        final _RemoteTree entry = await _currentEntry();
        return (SrsRemoteWire.summariesFrom(json, entry.tree), entry);
      });

  @override
  Future<List<SrsDeckSummary>> deckSummaries() async => (await _summaries()).$1;

  /// 牌组摘要 + 解码它们用的那份牌组树（同一次读出）：复习首页据此落盘缓存。
  Future<SrsRemoteDeckSnapshot> deckSnapshot() async {
    final (List<SrsDeckSummary> decks, _RemoteTree entry) = await _summaries();
    return (decks: decks, cache: SrsRemoteWire.deckCache(entry.views, decks));
  }

  @override
  Future<Set<String>> limitUnitLegacyDecks() => _read(
    'limitUnitLegacyDecks',
    null,
    (Object? json) => <String>{
      for (final Object? d in json! as List<Object?>) d! as String,
    },
  );

  @override
  Future<SrsTodayReviewSummary> todayReviewSummary() =>
      _read('todayReviewSummary', null, SrsRemoteWire.todayReviewsFrom);

  @override
  Future<SrsDeckSummary?> deckSummary(String deckId) => _read(
    'deckSummary',
    <String, Object?>{'deck': deckId},
    (Object? json) async =>
        SrsRemoteWire.summaryFrom(json, await _currentTree()),
  );

  @override
  Future<SrsStudyState?> studyState(
    String deckId, {
    Set<String> exclude = const <String>{},
    SrsCustomStudy? custom,
  }) => _read(
    'studyState',
    <String, Object?>{
      'deck': deckId,
      'exclude': exclude.toList(),
      'custom': SrsRemoteWire.customStudy(custom),
    },
    (Object? json) async => SrsRemoteWire.studyFrom(json, await _currentTree()),
  );

  @override
  Future<String?> nextCard(
    String deckId, {
    Set<String> exclude = const <String>{},
    SrsCustomStudy? custom,
  }) async =>
      (await studyState(deckId, exclude: exclude, custom: custom))?.next;

  @override
  Future<SrsCardCacheRow?> cardRow(String cardId) => _read(
    'cardRow',
    <String, Object?>{'card': cardId},
    (Object? json) => _remember(SrsRemoteWire.cardRowFrom(json)),
  );

  @override
  Future<List<SrsCardCacheRow>> cardRows(Iterable<String> cardIds) =>
      _read('cardRows', <String, Object?>{'cards': cardIds.toList()}, _rows);

  @override
  Future<List<SrsCardCacheRow>> cardsOfNote(String noteId) =>
      _read('cardsOfNote', <String, Object?>{'note': noteId}, _rows);

  @override
  Future<SrsCardDetail?> cardDetail(String cardId) => _read(
    'cardDetail',
    <String, Object?>{'card': cardId},
    (Object? json) async {
      final SrsRemoteCardDetail? d = SrsRemoteWire.cardDetailFrom(json);
      if (d == null) return null;
      _remember(d.card);
      // 卡在、笔记视图却没有身份记录：主机回包自相矛盾，按不合契约报，不当成「卡不存在」。
      final SrsNoteView note =
          SrsRemoteWire.notesFrom(<SrsEntityView>[d.note]).firstOrNull ??
          (throw const SrsRemoteWireError('cardDetail.note'));
      final List<SrsNoteTypeView> types = await _typesOf(<SrsRemoteTypeRef>[
        d.type,
      ]);
      if (types.isEmpty) return null;
      final SrsNoteTypeView type = types.single;
      return SrsCardDetail(
        card: d.card,
        note: note,
        noteType: type,
        template: type.templates
            .where((SrsTemplateDef t) => t.id == d.templateId)
            .firstOrNull,
        deckName: d.deckName,
      );
    },
  );

  @override
  Future<SrsRenderedCard?> renderCard(
    String cardId, {
    SrsCardDetail? detail,
  }) async {
    final SrsRenderedCard? r = await _read('renderCard', <String, Object?>{
      'card': cardId,
    }, SrsRemoteWire.renderedFrom);
    final Future<void> Function(Set<String>)? prefetch = prefetchMedia;
    if (r != null && prefetch != null) {
      await prefetch(<String>{
        ...srsCardReferencedMedia(r.question),
        ...srsCardReferencedMedia(r.answer),
        ...srsCardReferencedMedia(r.css),
        for (final String v in r.fields.values) ...srsCardReferencedMedia(v),
        if (r.fushiCardDefinitions != null)
          ...srsCardReferencedMedia(r.fushiCardDefinitions!),
      });
    }
    return r;
  }

  @override
  Future<SrsAnswerPreview> preview(String cardId) => _read(
    'preview',
    <String, Object?>{'card': cardId},
    SrsRemoteWire.previewFrom,
  );

  @override
  Future<SrsNoteView?> note(String id) async => (await notes(<String>[id]))[id];

  @override
  Future<Map<String, SrsNoteView?>> notes(Iterable<String> ids) {
    final List<String> list = ids.toSet().toList();
    return _read('notes', <String, Object?>{
      'ids': list,
    }, (Object? json) => _notesFrom(json, list));
  }

  @override
  Future<SrsNoteTypeView?> noteType(String id) async =>
      (await noteTypesById(<String>[id]))[id];

  @override
  Future<Map<String, SrsNoteTypeView?>> noteTypesById(Iterable<String> ids) {
    final List<String> list = ids.toSet().toList();
    return _read('noteTypeRefs', <String, Object?>{'ids': list}, (
      Object? json,
    ) async {
      final List<SrsNoteTypeView> views = await _typesOf(
        SrsRemoteWire.typeRefsFrom(json),
      );
      final Map<String, SrsNoteTypeView> byId = <String, SrsNoteTypeView>{
        for (final SrsNoteTypeView v in views) v.id: v,
      };
      return <String, SrsNoteTypeView?>{
        for (final String id in list) id: byId[id],
      };
    });
  }

  @override
  Future<List<SrsNoteTypeView>> noteTypes() => _read(
    'allNoteTypeRefs',
    null,
    (Object? json) => _typesOf(SrsRemoteWire.typeRefsFrom(json)),
  );

  @override
  Future<SrsCardHistory> history(String cardId) => _read(
    'history',
    <String, Object?>{'card': cardId},
    SrsRemoteWire.historyFrom,
  );

  @override
  Future<SrsEntityEdits> entityEdits(SrsEntityKind kind, String id) => _read(
    'entityEdits',
    <String, Object?>{'kind': kind.wire, 'id': id},
    SrsRemoteWire.entityEditsFrom,
  );

  @override
  Future<Map<String, String>> expandFields(
    Map<String, String> fields, {
    bool dropMissing = false,
  }) => _read('expandFields', <String, Object?>{
    'fields': fields,
    'dropMissing': dropMissing,
  }, SrsRemoteWire.stringMapFrom);

  @override
  Future<List<(SrsEntityKind, String, SrsRegister)>> syncConflicts({
    ({SrsEntityKind kind, String id})? entity,
  }) => _read('syncConflicts', <String, Object?>{
    if (entity != null) 'entityKind': entity.kind.wire,
    if (entity != null) 'entityId': entity.id,
  }, SrsRemoteWire.syncConflictsFrom);

  @override
  Future<Set<String>?> instantDueCardIds() => _read(
    'instantDueCardIds',
    null,
    (Object? json) =>
        json == null ? null : SrsRemoteWire.stringsFrom(json).toSet(),
  );

  @override
  Future<SrsSync2Result> browseCommand(
    SrsKernelOp op, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) => _read('browseCommand', <String, Object?>{
    'request': <String, Object?>{...args, 'op': op.wire},
  }, SrsRemoteWire.sync2ResultFrom);

  @override
  Future<List<String>> remoteNoteIdsOfType(String noteTypeId, {int? limit}) =>
      _read('noteIdsOfType', <String, Object?>{
        'type': noteTypeId,
        'limit': limit,
      }, SrsRemoteWire.stringsFrom);

  @override
  Future<SrsNoteTypeChangePreview> remotePreviewNoteTypeChange({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> fieldMap,
    required Map<String, String?> templateMap,
  }) => _read(
    'previewNoteTypeChange',
    <String, Object?>{
      'notes': noteIds,
      'target': targetTypeId,
      'fieldMap': fieldMap,
      'templateMap': templateMap,
    },
    (Object? json) async {
      final SrsRemoteNoteTypeChange c = SrsRemoteWire.noteTypeChangeFrom(json);
      final List<SrsNoteTypeView> types = await _typesOf(<SrsRemoteTypeRef>[
        c.from,
        c.to,
      ]);
      if (types.length != 2) {
        throw const SrsRemoteWireError('previewNoteTypeChange.from/to');
      }
      return SrsNoteTypeChangePreview(
        from: types[0],
        to: types[1],
        plans: c.plans,
      );
    },
  );

  @override
  Future<List<SrsHistoryEntry>> remoteEditHistory(
    SrsEntityKind kind,
    String entityId,
  ) => _read('editHistory', <String, Object?>{
    'kind': kind.wire,
    'id': entityId,
  }, SrsRemoteWire.historyEntriesFrom);

  @override
  Future<Map<String, String>> remoteDeviceNames() =>
      _read('deviceNames', null, SrsRemoteWire.stringMapFrom);

  // ---------------------------------------------------------------- 写

  @override
  Future<void> remoteChangeNoteType({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> fieldMap,
    required Map<String, String?> templateMap,
  }) => _write('changeNoteType', <String, Object?>{
    'notes': noteIds,
    'target': targetTypeId,
    'fieldMap': fieldMap,
    'templateMap': templateMap,
  }, _ignore);

  @override
  Future<int> remoteMigrateLegacyLapis(
    String sourceTypeId, {
    List<String>? noteIds,
    String? targetDeckId,
  }) => _write('migrateLegacyLapis', <String, Object?>{
    'source': sourceTypeId,
    'notes': noteIds,
    'deck': targetDeckId,
  }, SrsRemoteWire.intFrom);

  @override
  Future<SrsAnswerOutcome> answerAndStudy(
    String cardId,
    int rating, {
    int durationMs = 0,
    String? studyDeckId,
    SrsCustomStudy? custom,
    // 主机一侧的前置条件（路由按请求里的基准传给主机的库）；这一侧的基准是 [_bases]，不看这个参数。
    ({String? lastLogId})? expectBase,
  }) async {
    final bool known = _bases.containsKey(cardId);
    final String? base = _bases.remove(cardId);
    final Object? result;
    try {
      result = await _write('answerAndStudy', <String, Object?>{
        'card': cardId,
        'rating': rating,
        'durationMs': durationMs,
        'deck': studyDeckId,
        'custom': SrsRemoteWire.customStudy(custom),
        if (known) 'checkBase': true,
        if (known) 'base': base,
      }, (Object? json) => json);
    } on SrsRemoteBadResponse {
      // 信封不合契约：主机已经处理了这次作答，基线作废（同 stale）。
      rethrow;
    } on InterconnectHostError catch (e) {
      // 出题之后卡在主机上变了：基线作废（不然重新出这张卡也永远 stale），交给复习页跳过重排。
      if (e.message == SrsRemoteStoreError.stale) {
        throw SrsCardChangedError(cardId);
      }
      // 其余失败（连不上等）没写成，基线仍有效，留着给重试。
      if (known) _bases[cardId] = base;
      rethrow;
    }
    // 作答已落在主机上；这里解码失败同样不恢复基线。
    final SrsDeckTree tree = await _currentTree();
    return _parse(
      'answerAndStudy',
      () => SrsRemoteWire.answerFrom(result, tree),
    );
  }

  @override
  Future<bool> undo(String cardId, String logId) {
    _bases.remove(cardId);
    return _write('undo', <String, Object?>{
      'card': cardId,
      'log': logId,
    }, (Object? json) => json == true);
  }

  Future<void> _cardWrite(
    String op,
    String cardId, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) {
    _bases.remove(cardId);
    return _write(op, <String, Object?>{'card': cardId, ...args}, _ignore);
  }

  @override
  Future<void> resetCard(String cardId) => _cardWrite('resetCard', cardId);

  @override
  Future<void> setSuspended(String cardId, bool value) =>
      _cardWrite('setSuspended', cardId, <String, Object?>{'value': value});

  @override
  Future<void> buryUntil(String cardId, int? dayIndex) =>
      _cardWrite('buryUntil', cardId, <String, Object?>{'day': dayIndex});

  @override
  Future<void> setFlag(String cardId, int flag) =>
      _cardWrite('setFlag', cardId, <String, Object?>{'flag': flag});

  @override
  Future<void> moveCard(String cardId, String deckId) =>
      _cardWrite('moveCard', cardId, <String, Object?>{'deck': deckId});

  @override
  Future<List<SrsReviewLog>> resetCards(Iterable<String> cardIds) {
    final List<String> ids = cardIds.toList();
    ids.forEach(_bases.remove);
    return _write('resetCards', <String, Object?>{
      'cards': ids,
    }, SrsRemoteWire.logsFrom);
  }

  @override
  Future<List<SrsReviewLog>> setDueDays(Map<String, int> dueDays) {
    dueDays.keys.forEach(_bases.remove);
    return _write('setDueDays', <String, Object?>{
      'days': dueDays,
    }, SrsRemoteWire.logsFrom);
  }

  @override
  Future<int> rescheduleDeck(String deckId) => _write(
    'rescheduleDeck',
    <String, Object?>{'deck': deckId},
    SrsRemoteWire.intFrom,
  );

  @override
  Future<({int newCards, int reviews})> extendTodayLimits(
    String deckId, {
    int newCards = 0,
    int reviews = 0,
  }) => _write('extendTodayLimits', <String, Object?>{
    'deck': deckId,
    'newCards': newCards,
    'reviews': reviews,
  }, SrsRemoteWire.extendedLimitsFrom);

  @override
  Future<String> createNote({
    required String noteTypeId,
    required Map<String, String> fieldsById,
    String? deckId,
    List<String> tags = const <String>[],
    SrsSourceRef? source,
    String? guid,
    int? createdAt,
  }) => _write('createNote', <String, Object?>{
    'type': noteTypeId,
    'fields': fieldsById,
    'deck': deckId,
    'tags': tags,
    'source': source?.toJson(),
    'guid': guid,
    'createdAt': createdAt,
  }, SrsRemoteWire.stringFrom);

  @override
  Future<void> updateNote(
    String noteId, {
    Map<String, String>? fieldsById,
    List<String>? tags,
  }) => _write('updateNote', <String, Object?>{
    'note': noteId,
    'fields': fieldsById,
    'tags': tags,
  }, _ignore);

  @override
  Future<void> deleteNote(String noteId) =>
      _write('deleteNote', <String, Object?>{'note': noteId}, _ignore);

  @override
  Future<void> restoreNote(String noteId) =>
      _write('restoreNote', <String, Object?>{'note': noteId}, _ignore);

  @override
  Future<SrsFieldEdit?> editField(
    SrsEntityKind kind,
    String entityId,
    String key,
    Object? value, {
    bool machine = false,
  }) async => (await editFields(kind, entityId, <String, Object?>{
    key: value,
  }, machine: machine))?.firstOrNull;

  @override
  Future<List<SrsFieldEdit>?> editFields(
    SrsEntityKind kind,
    String entityId,
    Map<String, Object?> values, {
    bool machine = false,
  }) {
    if (kind == SrsEntityKind.card) _bases.remove(entityId);
    return _write('editFields', <String, Object?>{
      'kind': kind.wire,
      'id': entityId,
      'values': values,
      'machine': machine,
    }, (Object? json) => json == null ? null : SrsRemoteWire.editsFrom(json));
  }

  /// 条件写笔记字段（批量改字段的落计划与撤销）。主机没有「比对 + 写」一条路由：读一遍主机上的现值、在这一侧
  /// 比对、再用 [editFieldsBatch] 写——比对与写入之间主机上别的写入插得进来（远程副本上一直如此；本机库上这是内核的
  /// 一条命令）。规则与 [SrsDbStore.editNoteFieldsIf] 相同。
  @override
  Future<Set<String>> editNoteFieldsIf(
    List<SrsNoteFieldWrite> writes, {
    required bool wholeNote,
  }) async {
    final (Set<String> rejected, List<SrsFieldChange> changes) =
        await _noteFieldsIfChanges(writes, wholeNote: wholeNote);
    if (changes.isNotEmpty) await editFieldsBatch(changes);
    return rejected;
  }

  /// 同 [editNoteFieldsIf] 的落计划模式，写入走 [editFieldsUndoable]（主机在它自己的写锁里记撤销凭据）。
  @override
  Future<(Set<String>, SrsEditUndo)> editNoteFieldsIfUndoable(
    List<SrsNoteFieldWrite> writes,
  ) async {
    final (Set<String> rejected, List<SrsFieldChange> changes) =
        await _noteFieldsIfChanges(writes, wholeNote: true);
    return (
      rejected,
      changes.isEmpty ? SrsEditUndo.empty : await editFieldsUndoable(changes),
    );
  }

  /// [editNoteFieldsIf] 的比对：读一遍主机上的现值，交回被拒的笔记与通过的写入。
  Future<(Set<String>, List<SrsFieldChange>)> _noteFieldsIfChanges(
    List<SrsNoteFieldWrite> writes, {
    required bool wholeNote,
  }) async {
    if (writes.isEmpty) {
      return (const <String>{}, const <SrsFieldChange>[]);
    }
    final Map<String, SrsNoteView?> views = await notes(<String>{
      for (final SrsNoteFieldWrite w in writes) w.noteId,
    });
    final Set<String> rejected = <String>{};
    final List<SrsNoteFieldWrite> passed = <SrsNoteFieldWrite>[];
    for (final SrsNoteFieldWrite w in writes) {
      final SrsNoteView? n = views[w.noteId];
      if (n == null || n.deletedAt != null || n.field(w.fieldId) != w.expect) {
        rejected.add(w.noteId);
      } else {
        passed.add(w);
      }
    }
    final List<SrsFieldChange> changes = <SrsFieldChange>[
      for (final SrsNoteFieldWrite w in passed)
        if (!wholeNote || !rejected.contains(w.noteId))
          SrsFieldChange(
            SrsEntityKind.note,
            w.noteId,
            SrsFieldKeys.noteField(w.fieldId),
            w.value,
          ),
    ];
    return (rejected, changes);
  }

  @override
  Future<List<SrsFieldEdit>> editFieldsBatch(List<SrsFieldChange> changes) {
    for (final SrsFieldChange c in changes) {
      if (c.kind == SrsEntityKind.card) _bases.remove(c.entityId);
    }
    return _write('editFieldsBatch', <String, Object?>{
      'changes': SrsRemoteWire.editSpecs(<SrsEditSpec>[
        for (final SrsFieldChange c in changes)
          SrsEditSpec(c.kind, c.entityId, c.key, c.value),
      ]),
    }, SrsRemoteWire.editsFrom);
  }

  @override
  Future<SrsEditUndo> editFieldsUndoable(List<SrsFieldChange> changes) {
    for (final SrsFieldChange c in changes) {
      if (c.kind == SrsEntityKind.card) _bases.remove(c.entityId);
    }
    return _write('editFieldsUndoable', <String, Object?>{
      'changes': SrsRemoteWire.editSpecs(<SrsEditSpec>[
        for (final SrsFieldChange c in changes)
          SrsEditSpec(c.kind, c.entityId, c.key, c.value),
      ]),
    }, SrsEditUndo.fromJson);
  }

  /// 撤销在主机的写锁里按主机库的修改记录裁决（撤销凭据里的 dot 是主机内核分配的）。
  @override
  Future<SrsEditUndoResult> revertEdits(SrsEditUndo undo) {
    for (final SrsEditUndoItem i in undo.items) {
      if (i.kind == SrsEntityKind.card) _bases.remove(i.entityId);
    }
    return _write('revertEdits', <String, Object?>{
      'undo': undo.toJson(),
    }, SrsEditUndoResult.fromJson);
  }

  /// [onRecords]：远程协议的 `writeEdits` 只回修改记录、不回落下的规范 ID（远程的 ID 对回归 G10-2），这里报请求里的
  /// 身份记录 ID（与 [canonicalIds] 同一处理）。本机入口请求的 ID 来自 [SrsKernelIds]，本来就是规范 ID。
  @override
  Future<List<SrsFieldEdit>> writeEdits(
    List<SrsEditSpec> specs, {
    List<SrsEntityRecord> records = const <SrsEntityRecord>[],
    void Function(List<String> landed)? onRecords,
  }) async {
    for (final SrsEditSpec s in specs) {
      if (s.kind == SrsEntityKind.card) _bases.remove(s.entityId);
    }
    final List<SrsFieldEdit> out = await _write('writeEdits', <String, Object?>{
      'specs': SrsRemoteWire.editSpecs(specs),
      'records': <Object?>[for (final SrsEntityRecord r in records) r.toJson()],
    }, SrsRemoteWire.editsFrom);
    onRecords?.call(<String>[for (final SrsEntityRecord r in records) r.id]);
    return out;
  }
}

/// 缓存的主机牌组树：按树标签失效；[views] 留着给首页落盘（[SrsRemoteStore.deckSnapshot]）。
class _RemoteTree {
  const _RemoteTree(this.tag, this.views, this.tree);

  final String tag;
  final List<SrsEntityView> views;
  final SrsDeckTree tree;
}

/// 远程复习的卡面媒体缓存：卡面照旧经 [SrsMediaStore] 读本地文件，缺的从主机按名字补拉。
///
/// 媒体名是内容哈希（[SrsMediaStore.contentName]），同名即同内容、永不变，所以按名字缓存不会读到旧内容；
/// 缓存放在临时目录，系统可随时清。
class SrsRemoteMediaStore extends SrsMediaStore {
  SrsRemoteMediaStore(super.root, this._client);

  final SrsRemoteHostClient _client;
  final Map<String, Future<bool>> _fetching = <String, Future<bool>>{};

  /// [hostId] 那台主机的缓存目录。
  static Directory directoryFor(Directory tempRoot, String hostId) => Directory(
    p.join(
      AppStorageArea.srsRemoteMediaTemp.pathUnder(tempRoot.path),
      hostId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_'),
    ),
  );

  @override
  Future<Uint8List?> load(String name) async {
    final Uint8List? hit = await super.load(name);
    if (hit != null) return hit;
    if (!await fetch(name)) return null;
    return super.load(name);
  }

  /// 把 [names] 里还没缓存的拉下来。失败的跳过：卡面照常显示，缺的媒体在卡面里显示为缺失。
  Future<void> prefetch(Iterable<String> names) async {
    await Future.wait(<Future<bool>>[for (final String n in names) fetch(n)]);
  }

  /// 缓存里有或拉成功返回 true。同名并发只拉一次。
  Future<bool> fetch(String name) {
    final File? file = resolve(name);
    if (file == null) return Future<bool>.value(false);
    return _fetching.putIfAbsent(name, () async {
      try {
        if (await file.exists()) return true;
        final Uint8List? bytes = await _client.media(name);
        if (bytes == null) return false;
        await root.create(recursive: true);
        // 先写临时文件再改名：被杀时不留下半截文件（名字即内容，半截文件会一直错）。
        final File tmp = File('${file.path}.part');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
        return true;
      } catch (_) {
        return false;
      } finally {
        unawaited(Future<void>(() => _fetching.remove(name)));
      }
    });
  }
}

/// 主机 RWKV 准备状态在客户端的影子（[SrsRemoteStore.hostRwkv]）。
///
/// 状态随每次回包的信封更新。主机 RWKV 就绪不是库的写入、不推进修订号，客户端没有别的途径得知，所以**有人在听
/// [statusChanges] 且主机还没就绪**时每 [pollEvery] 问一次主机（一次握手）；就绪后停。复习页 / 牌组列表只在
/// 「等 RWKV」时订阅，平时不轮询。
class SrsRemoteRwkvStatus implements SrsRwkvStatusSource {
  SrsRemoteRwkvStatus._(this._store);

  final SrsRemoteStore _store;

  static const Duration pollEvery = Duration(seconds: 2);

  SrsRwkvStatus _status = const SrsRwkvStatus(SrsRwkvPhase.idle);
  late final StreamController<SrsRwkvStatus> _changes =
      StreamController<SrsRwkvStatus>.broadcast(
        onListen: _arm,
        onCancel: _disarm,
      );
  Timer? _poll;
  bool _asking = false;

  @override
  SrsRwkvStatus get status => _status;

  @override
  Stream<SrsRwkvStatus> get statusChanges => _changes.stream;

  @override
  bool get ready => _status.phase == SrsRwkvPhase.ready;

  /// 让主机（重新）准备；回包的信封带回主机此刻的状态。
  @override
  Future<void> start({bool force = false}) => _store._read(
    'rwkvStart',
    <String, Object?>{'force': force},
    SrsRemoteStore._ignore,
  );

  /// [host] 为 null = 主机没报状态（老主机）：只按就绪与否分「就绪」与「还没开始」。
  void _absorb(bool ready, SrsRwkvStatus? host) {
    final SrsRwkvStatus next = ready
        ? const SrsRwkvStatus(SrsRwkvPhase.ready)
        : host != null && host.phase != SrsRwkvPhase.ready
        ? host
        : const SrsRwkvStatus(SrsRwkvPhase.idle);
    final SrsRwkvStatus prev = _status;
    _status = next;
    if (prev.phase == next.phase &&
        prev.done == next.done &&
        prev.total == next.total &&
        '${prev.error}' == '${next.error}') {
      return;
    }
    if (_changes.hasListener) _changes.add(next);
    if (ready) {
      _disarm();
    } else {
      _arm();
    }
  }

  void _arm() {
    if (_poll != null || _asking || ready || !_changes.hasListener) return;
    _poll = Timer(pollEvery, () async {
      _poll = null;
      _asking = true;
      try {
        await _store._read('hello', null, SrsRemoteStore._ignore);
      } on Object {
        // 主机暂时连不上：下一轮再问（页面上别的调用会报连接错误）。
      } finally {
        _asking = false;
      }
      _arm();
    });
  }

  void _disarm() {
    _poll?.cancel();
    _poll = null;
  }
}
