// 远程复习（docs/specs/2026-11-01-srs-remote-review-design.md）的客户端端到端：
// SrsRemoteStore → MockClient → 真实的 `/api/srs/remote2/*` 路由（V2）→ SrsRemoteStoreService → 内存库上的 SrsDbStore。
//
// - 远程库读到的卡片详情 / 卡面 / 笔记类型与主机库直接读到的相同；笔记类型按标签缓存，只搬一次；
// - 卡片 / 笔记操作、扩展流程（按类型列笔记、更改笔记类型预演、修改历史）都落在主机库上；
// - 回包丢了用同一请求 id 重发：只记一条日志；出卡后卡在主机上被复习过：作答回 stale；
// - 媒体按名字拉进缓存，同名只拉一次，非法名字不发请求；
// - 本机同一个 SrsReviewPage 跑在远程作用域里：键盘翻面 → 评分 → 下一张 → Ctrl+Z 撤销，日志写在主机库。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsCountTriple;
import 'package:fushi/src/utils/components/fushi_poster_block.dart'
    show fushiPosterColors, fushiPosterHue;
import 'package:fushi/src/pages/implementations/srs/srs_edit_history_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_remote_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_remote_store_client.dart';
import 'package:fushi/src/srs/srs_review_undo.dart';
import 'package:fushi/src/sync/interconnect_host_client.dart'
    show InterconnectHostError;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_targets.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart'
    show kSrsBuiltinLapisKey, srsLapisFieldId;
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_edit_history.dart';
import 'package:fushi_engine/srs/srs_note_batch_edit.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_remote_store_routes.dart';
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shelf/shelf.dart' as shelf;

import '../helpers/test_platform_services.dart';
import '../../../packages/fushi_engine/test/srs/support/srs_remote_wire.dart';
import 'srs_test_support.dart';
import 'support/srs_write_settle.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/real_until.dart';

const FushiClientUrl _peer = FushiClientUrl(
  url: 'http://host:8765',
  token: 'tok',
  hostId: 'host-1',
  deviceName: 'Host',
);

/// 第二台已配对主机（配对清单里的条目；它的路由由 [_FakeConnector.hosts] 里的另一台 [_Host] 接）。
const FushiClientUrl _peer2 = FushiClientUrl(
  url: 'http://host2:8765',
  token: 'tok2',
  hostId: 'host-2',
  deviceName: 'Host 2',
);

/// 一台互联主机：内存库上的复习 + 远程复习库服务；[client] 经 MockClient 打到真实路由。
class _Host {
  _Host(this.db, this.store) {
    // 宿主得知远程写入的唯一途径：主机的库自己的变更流（服务没有写后回调）。
    store.changes
        .where((SrsStoreChange c) => c.needsPush)
        .listen((_) => writes++);
  }

  final FushiDatabase db;
  final SrsDbStore store;
  late final SrsRemoteStoreService service = SrsRemoteStoreService(
    readStore: () async => store,
    readMedia: (String name) async => media[name],
  );

  int writes = 0;

  /// 作答请求「主机处理完、回包丢了」的次数（> 0 时下一次作答回包丢掉）。
  int dropAnswerResponses = 0;
  String? offlineOp;
  String? lostReplyOp;
  Future<void> Function()? afterReset;

  /// 操作名 → 代替真实回包发回去的整个回包体（模拟不合契约的主机）。
  final Map<String, Map<String, Object?>> malformed =
      <String, Map<String, Object?>>{};

  /// deckSummaries 回一个不合契约的包（result 不是列表）。
  set malformedDeckSummaries(bool on) => on
      ? malformed['deckSummaries'] = <String, Object?>{'result': 5}
      : malformed.remove('deckSummaries');

  /// 收到的操作名（媒体请求记成 `media/<名字>`）。
  final List<String> ops = <String>[];
  final Map<String, Uint8List> media = <String, Uint8List>{};

  /// 收到的 `call` 请求体（原样，未剥字段）。
  final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];

  late final SyncRepository repository = SyncRepository(db);

  /// [localOffsetMin]：客户端设备的 UTC 偏移（缺省读系统时区）。[oldHost]：模拟线格式第 5 代以前的主机（握手回包
  /// 不带操作集合，经测试夹具 [SrsLegacyRemoteWire.oldHostHello]）。
  SrsRemoteHostClient client({
    int Function()? localOffsetMin,
    bool oldHost = false,
  }) => SrsRemoteHostClient(
    repository: repository,
    peer: _peer,
    localOffsetMin: localOffsetMin,
    httpClient: MockClient((http.Request r) async {
      final String path = r.url.path;
      if (!path.startsWith(kSrsRemoteStoreV2PathPrefix)) {
        return http.Response('', 404);
      }
      String? op;
      final String? body = r.method == 'GET' ? null : r.body;
      if (r.method == 'POST') {
        final Map<String, Object?> decoded = (jsonDecode(r.body) as Map)
            .cast<String, Object?>();
        bodies.add(decoded);
        op = decoded['op'] as String?;
        ops.add(op!);
        if (offlineOp == op) throw const SocketException('offline');
      } else {
        ops.add(path.substring(kSrsRemoteStoreV2PathPrefix.length));
      }
      if (malformed[op] case final Map<String, Object?> body) {
        return http.Response(
          jsonEncode(body),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      final shelf.Response res = await handleSrsRemoteStoreRequest(
        service,
        shelf.Request(r.method, Uri.parse('http://host$path'), body: body),
        r.method,
        path,
      );
      final List<int> bytes = <int>[
        for (final List<int> chunk in await res.read().toList()) ...chunk,
      ];
      if (op == 'resetCardWithReceipt') await afterReset?.call();
      if (op != null && lostReplyOp == op) {
        throw const SocketException('response lost');
      }
      if (op == 'answerAndStudy' && dropAnswerResponses > 0) {
        dropAnswerResponses--;
        throw const SocketException('response lost');
      }
      if (op == 'hello' && oldHost && res.statusCode == 200) {
        return http.Response(
          jsonEncode(
            SrsLegacyRemoteWire.oldHostHello(
              (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>(),
            ),
          ),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      return http.Response.bytes(bytes, res.statusCode, headers: res.headers);
    }),
  );

  Future<SrsRemoteStore> remote() =>
      SrsRemoteStore.connect(client(), engine: FfiFsrsEngine.create());
}

/// 主机上的 RWKV 替身：状态由测试拨，记下收到的「开始准备」。
class _HostRwkv implements SrsRwkvScheduling, SrsRwkvStatusSource {
  SrsRwkvStatus now = const SrsRwkvStatus(
    SrsRwkvPhase.preparing,
    done: 3,
    total: 10,
  );

  /// 每次 [start] 的 force。
  final List<bool> starts = <bool>[];

  @override
  SrsRwkvStatus get status => now;

  @override
  Stream<SrsRwkvStatus> get statusChanges =>
      const Stream<SrsRwkvStatus>.empty();

  @override
  bool get ready => now.phase == SrsRwkvPhase.ready;

  @override
  Future<void> start({bool force = false}) async => starts.add(force);

  @override
  Future<List<double>?> instantRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int atMs,
  }) async => ready ? List<double>.filled(cards.length, 0.1) : null;

  @override
  Future<List<double>?> currentRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int nowMs,
  }) async => ready ? List<double>.filled(cards.length, 0.1) : null;

  @override
  Future<List<List<double>>?> currentRetrievabilityAt(
    List<SrsRwkvCandidate> cards, {
    required List<int> atMs,
  }) async {
    final List<List<double>> out = <List<double>>[];
    for (final int at in atMs) {
      final List<double>? r = await currentRetrievability(cards, nowMs: at);
      if (r == null) return null;
      out.add(r);
    }
    return out;
  }

  @override
  Future<void> onAnswered(String cardId, SrsReviewLog log) async {}

  @override
  Future<void> onCardsPurged(List<String> cardIds) async {}
}

Future<_Host> _openHost(List<String> expressions, {SrsTestClock? clock}) async {
  final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
    clock: clock,
  );
  for (int i = 0; i < expressions.length; i++) {
    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      createdAt: 1700000000000 + i,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): expressions[i],
        srsLapisFieldId(kSrsTestProfile, 'MainDefinition'):
            'def-${expressions[i]}',
      },
    );
  }
  final SyncRepository repository = SyncRepository(db);
  await repository.setFushiClientUrls(const <FushiClientUrl>[_peer]);
  await repository.setInterconnectEnabled(true);
  return _Host(db, store);
}

/// 首页「已配对设备」用的连接器：本机互联配置读 [host] 的库（真实的配置门控与对账），代际探测只认
/// [hosts] 里有的 hostId（不走网络；「代 → 能不能接上 → 留哪些」走真实的 [probeSrsRemoteHosts]），连主机走对应
/// [_Host] 的 MockClient。
class _FakeConnector extends SrsRemoteHostConnector {
  _FakeConnector(AppModel app, this.host, this.dir, {Map<String, _Host>? hosts})
    : hosts = hosts ?? <String, _Host>{'host-1': host},
      super(app, FfiFsrsEngine.create());

  final _Host host;
  final Directory dir;
  final Map<String, _Host> hosts;

  /// 不再声明远程复习能力的主机（探测时不列）。
  final Set<String> unsupported = <String>{};

  /// 落盘缓存（代替偏好表；空串 = 没有缓存，同库开着但没写过）。
  String homeCache = '';

  /// 可拨的时钟。
  DateTime clock = DateTime(2026, 11, 7, 9);

  @override
  SyncRepository get repository => host.repository;

  @override
  String readHomeCache() => homeCache;

  @override
  Future<void> writeHomeCache(String value) async => homeCache = value;

  @override
  DateTime now() => clock;

  /// 各主机按能力位判定出的代（没写的是新代主机：声明 V2）。
  final Map<String, SrsRemoteHostGeneration> generations =
      <String, SrsRemoteHostGeneration>{};

  /// 没配的主机 / [unsupported] 里的不应答（null）；其余按 [generations]，没写的声明 V2。
  @override
  SrsRemoteGenerationProbe get generationProbe =>
      (SyncRepository _, FushiClientUrl peer) async {
        final String? id = peer.hostId;
        if (id == null || !hosts.containsKey(id) || unsupported.contains(id)) {
          return null;
        }
        return generations[id] ?? SrsRemoteHostGeneration.v2;
      };

  @override
  Future<SrsRemoteSession> open(
    InterconnectHostTarget target, {
    SrsRemoteProfileChooser? chooseProfile,
  }) async {
    final SrsRemoteHostClient client = hosts[target.hostId]!.client();
    final SrsRemoteMediaStore media = SrsRemoteMediaStore(dir, client);
    final SrsRemoteStore store = await SrsRemoteStore.connect(
      client,
      engine: FfiFsrsEngine.create(),
      prefetchMedia: media.prefetch,
    );
    return SrsRemoteSession(client: client, store: store, media: media);
  }
}

/// 记下能力探测 / 握手次数的连接器。
class _CountingConnector extends _FakeConnector {
  _CountingConnector(super.app, super.host, super.dir, {super.hosts});

  /// 探过能力的 hostId（按次序，一台探一次记一条）。
  final List<String> probed = <String>[];

  /// 握手过的 hostId。
  final List<String> opened = <String>[];

  int get probes => probed.length;
  int get opens => opened.length;

  /// 设了就让握手等它（看清握手之前界面画的是什么）。
  Completer<void>? openGate;

  @override
  Future<Map<String, SrsRemoteHostCompat>> probeHosts(
    List<InterconnectHostTarget> candidates,
  ) {
    probed.addAll(candidates.map((InterconnectHostTarget c) => c.hostId));
    return super.probeHosts(candidates);
  }

  @override
  Future<SrsRemoteSession> open(
    InterconnectHostTarget target, {
    SrsRemoteProfileChooser? chooseProfile,
  }) async {
    opened.add(target.hostId);
    await openGate?.future;
    return super.open(target, chooseProfile: chooseProfile);
  }
}

/// 主机提供两份 profile、没有本机这份：连接时问用户选哪份（[chosen] 记下每次的选择，null = 取消）。
class _ChoosingConnector extends _FakeConnector {
  _ChoosingConnector(super.app, super.host, super.dir);

  final List<String?> chosen = <String?>[];

  @override
  Future<SrsRemoteSession> open(
    InterconnectHostTarget target, {
    SrsRemoteProfileChooser? chooseProfile,
  }) async {
    final String? pick = await chooseProfile!(const <SrsRemoteServedProfile>[
      SrsRemoteServedProfile(uid: 'ja', name: 'Japanese'),
      SrsRemoteServedProfile(uid: 'zh', name: 'Chinese'),
    ]);
    chosen.add(pick);
    if (pick == null) throw const SrsRemoteProfileChoiceCancelled();
    return super.open(target);
  }
}

/// 首页（手机宽度：牌组行是窄屏排法，长按出菜单；高度放得下整页，懒列表把分区建出来）。
Future<void> _pumpHome(
  WidgetTester tester, {
  required AppModel app,
  required SrsDbStore local,
  List<Override> overrides = const <Override>[],
  GlobalKey<NavigatorState>? nav,
  Widget home = const SrsDeckListPage(),
}) async {
  tester.view.physicalSize = const Size(412, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await ensureMemoryPrefs(app, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => app),
        ...srsTestDonationOverrides,
        srsStoreProvider.overrideWith((Ref ref) async => local),
        srsRwkvServiceProvider.overrideWith((Ref ref) async => null),
        ...overrides,
      ],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            navigatorKey: nav,
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: home,
          ),
        ),
      ),
    ),
  );
}

void main() {
  // V-B4：明文地址拿凭据前要当场 ping 核对 hostId；这些用例的对端是 MockClient，
  // 把身份核对视为通过。
  setUp(() {
    resetInterconnectRaceCache();
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
  });
  tearDown(() {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
  });
  test('卡面引用的媒体名：[sound:]、src / poster、CSS url，只认裸文件名', () {
    expect(
      srsCardReferencedMedia(
        '[sound:a.mp3]<img src="b.png"><video poster=\'c.jpg\'>'
        '<img src="https://x/y.png"><img src="/abs.png">'
        '<style>.x{background:url("d.webp")}</style>'
        '<img src="e&amp;f.png">',
      ),
      <String>{'a.mp3', 'b.png', 'c.jpg', 'd.webp', 'e&f.png'},
    );
  });

  test('远程复习的换代机读码各有文案，不落成「Remote review failed (<码>)」', () {
    LocaleSettings.setLocale(AppLocale.en);
    String textOf(String code) =>
        srsRemoteReviewErrorText(InterconnectHostError(code, statusCode: 426));
    expect(
      textOf(SrsRemoteStoreError.upgradeRequired),
      t.srs_remote_review_error_upgrade_required,
    );
    expect(
      textOf(SrsRemoteStoreError.migrating),
      t.srs_remote_review_error_host_migrating,
    );
    expect(
      textOf(SrsRemoteStoreError.migrationFailed),
      t.srs_remote_review_error_host_migration_failed,
    );
    expect(
      textOf('something_else'),
      t.srs_remote_review_error_other(code: 'something_else'),
    );
  });

  test('首页已配对设备的落盘缓存：偏好键已登记且设备本地；偏好没装载就读写抛（不给「没有缓存」）', () async {
    expect(isKnownPreferenceKey(kSrsHomePairedCachePrefKey), isTrue);
    expect(
      SyncRepository.deviceLocalPrefKeys.keys,
      contains(kSrsHomePairedCachePrefKey),
      reason: '描述的是这台设备配对的主机，不随备份 / 同步 / Profile 走',
    );
    // 偏好层没接上的宿主（SrsTestAppModel 默认接一份固定偏好，这里要的正是「没装载」）。
    final SrsRemoteHostConnector connector = SrsRemoteHostConnector(
      AppModel(testPlatformServices()),
      FfiFsrsEngine.create(),
    );
    expect(connector.readHomeCache, throwsStateError);
    await expectLater(connector.writeHomeCache('x'), throwsStateError);
  });

  group('远程库 ↔ 主机', () {
    late _Host host;
    setUp(() async {
      host = await _openHost(<String>['犬', '猫', '鳥']);
    });
    tearDown(() => host.db.close());

    test('主机 RWKV 的准备状态随信封到客户端：进度 / 错误、重试转给主机、就绪由客户端自己发现', () async {
      final _HostRwkv rwkv = _HostRwkv();
      host.store.rwkv = rwkv;
      final SrsRemoteStore remote = await host.remote();
      final SrsRemoteRwkvStatus shadow = remote.hostRwkv;
      expect(shadow.ready, isFalse);
      expect(shadow.status.phase, SrsRwkvPhase.preparing);
      expect(shadow.status.done, 3);
      expect(shadow.status.total, 10);

      // 出错：错误文本跟着下一次回包过来；「重试」转给主机（不受失败后的重试间隔限制）。
      rwkv.now = SrsRwkvStatus(
        SrsRwkvPhase.failed,
        error: StateError('weights unreachable'),
      );
      await remote.deckSummaries();
      expect(shadow.status.phase, SrsRwkvPhase.failed);
      expect('${shadow.status.error}', contains('weights unreachable'));
      await shadow.start(force: true);
      expect(rwkv.starts, <bool>[true]);
      expect(host.ops.last, 'rwkvStart');

      // 主机就绪不是库的写入、不推进修订号：有人在听时客户端自己定时问主机，问到就绪就停。
      final List<SrsRwkvPhase> events = <SrsRwkvPhase>[];
      final StreamSubscription<SrsRwkvStatus> sub = shadow.statusChanges.listen(
        (SrsRwkvStatus s) => events.add(s.phase),
      );
      addTearDown(sub.cancel);
      rwkv.now = const SrsRwkvStatus(SrsRwkvPhase.ready);
      // 等到客户端自己问到（墙钟定时器 + 一次真实握手，耗时随机器负载）。30 秒只是挂死兜底，
      // 到点由 untilReal 报出 what；本条 test 的超时放宽到 90 秒，保证先到点的是这里而不是
      // 框架默认的 30 秒超时。
      await untilReal(
        () => events.isNotEmpty,
        what: '客户端问到 RWKV 就绪',
        timeout: const Duration(seconds: 30),
        interval: const Duration(milliseconds: 50),
      );
      expect(events, <SrsRwkvPhase>[SrsRwkvPhase.ready]);
      expect(shadow.ready, isTrue);
      expect(
        remote.instantActiveFor(await remote.deckTree(), remote.defaultDeckId),
        isTrue,
      );
      final int asked = host.ops.length;
      await Future<void>.delayed(
        SrsRemoteRwkvStatus.pollEvery + const Duration(milliseconds: 600),
      );
      expect(host.ops.length, asked, reason: '就绪后不再轮询');
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('主机没报 RWKV 状态（老主机 / 没有运行时）：只按就绪与否', () async {
      final SrsRemoteStore remote = await host.remote();
      expect(remote.hostRwkv.ready, isFalse);
      expect(remote.hostRwkv.status.phase, SrsRwkvPhase.idle);
      expect(
        SrsRemoteWire.envelopeFrom(const <String, Object?>{
          'rwkv': true,
        }).rwkvStatus,
        isNull,
      );
      // 更新的主机报了这一版不认识的阶段：当没有。
      expect(
        SrsRemoteWire.envelopeFrom(const <String, Object?>{
          'rk': <String, Object?>{'p': 'migrating', 'd': 1, 't': 2},
        }).rwkvStatus,
        isNull,
      );
      final SrsRwkvStatus round = SrsRemoteWire.rwkvStatusFrom(
        SrsRemoteWire.rwkvStatus(
          const SrsRwkvStatus(SrsRwkvPhase.downloading, done: 5, total: 9),
        ),
      )!;
      expect(round.phase, SrsRwkvPhase.downloading);
      expect(round.done, 5);
      expect(round.total, 9);
    });

    test('读到的与主机库相同；笔记类型按标签缓存只搬一次', () async {
      final SrsRemoteStore remote = await host.remote();
      expect(remote.profileUid, host.store.profileUid);
      expect(remote.defaultDeckId, host.store.defaultDeckId);
      final String deck = host.store.defaultDeckId;
      final SrsStudyState study = (await remote.studyState(deck))!;
      final SrsStudyState hostStudy = (await host.store.studyState(deck))!;
      expect(study.next, hostStudy.next);
      expect(study.summary.newCount, hostStudy.summary.newCount);

      final String card = study.next!;
      final SrsCardDetail detail = (await remote.cardDetail(card))!;
      final SrsCardDetail hostDetail = (await host.store.cardDetail(card))!;
      expect(detail.card, hostDetail.card);
      expect(detail.note.fields, hostDetail.note.fields);
      expect(detail.noteType.name, hostDetail.noteType.name);
      expect(detail.template?.id, hostDetail.template?.id);
      expect(detail.deckName, hostDetail.deckName);
      final SrsRenderedCard rendered = (await remote.renderCard(card))!;
      expect(rendered.question, (await host.store.renderCard(card))!.question);

      await remote.cardDetail(study.after!);
      expect(
        host.ops.where((String o) => o == 'noteTypeViews'),
        hasLength(1),
        reason: '同一笔记类型标签没变不再搬',
      );
      expect(
        (await remote.noteTypes()).map((SrsNoteTypeView t) => t.id),
        (await host.store.noteTypes()).map((SrsNoteTypeView t) => t.id),
      );
      expect(
        await remote.noteIdsOfType(host.store.lapisNoteTypeId),
        await host.store.noteIdsOfType(host.store.lapisNoteTypeId),
      );
    });

    test('「今天」的时区取本机：每次调用带本机偏移，主机按它算；本机换时区后重取', () async {
      final int hostOff = SrsDayContext.localOffsetMin();
      int off = hostOff == -300 ? 330 : -300;
      final SrsRemoteStore remote = await SrsRemoteStore.connect(
        host.client(localOffsetMin: () => off),
        engine: FfiFsrsEngine.create(),
      );
      final SrsDayContext hostDay = await host.store.dayContext();
      final SrsDayContext day = await remote.dayContext();
      expect(day.utcOffsetMin, off);
      expect(
        day.rolloverHour,
        hostDay.rolloverHour,
        reason: '翻日时刻仍取主机 profile',
      );
      expect(host.bodies, isNotEmpty);
      for (final Map<String, Object?> b in host.bodies) {
        expect(b[kSrsRemoteDeviceOffsetKey], off);
      }
      // 本机这台设备换了时区：缓存的「今天」作废，按新偏移重取。
      off = 540;
      expect((await remote.dayContext()).utcOffsetMin, 540);
      expect(host.bodies.last[kSrsRemoteDeviceOffsetKey], 540);
      // 主机自己的「今天」不受远程调用影响。
      expect((await host.store.dayContext()).utcOffsetMin, hostOff);
    });

    // 线格式换代（第 5 代）：握手必带操作集合。没带的是更旧的主机——探测与请求体代号本该已经把它拦住，这里是
    // 最后一道：不连，报「主机需要升级」的机读码，不把它当成「只有某些操作的主机」接着用。
    test('握手回包没带操作集合的主机：426 upgrade_required，不连、不发别的调用', () async {
      await expectLater(
        SrsRemoteStore.connect(
          host.client(oldHost: true),
          engine: FfiFsrsEngine.create(),
        ),
        throwsA(
          isA<InterconnectHostError>()
              .having(
                (InterconnectHostError e) => e.message,
                'message',
                SrsRemoteStoreError.upgradeRequired,
              )
              .having(
                (InterconnectHostError e) => e.statusCode,
                'statusCode',
                426,
              ),
        ),
      );
      expect(host.ops, <String>['hello']);
    });

    test('主机握手时列了什么操作，客户端就认它支持什么', () async {
      final SrsRemoteStore remote = await host.remote();
      for (final SrsCollectionOp<Object?, Object?> op
          in SrsCollectionOp.values) {
        expect(remote.supports(op), isTrue, reason: op.name);
      }
    });

    test('本机偏移越出现实时区范围：不带偏移，按主机时区算', () async {
      final SrsRemoteStore remote = await SrsRemoteStore.connect(
        host.client(localOffsetMin: () => 15 * 60),
        engine: FfiFsrsEngine.create(),
      );
      expect(
        (await remote.dayContext()).utcOffsetMin,
        SrsDayContext.localOffsetMin(),
      );
      for (final Map<String, Object?> b in host.bodies) {
        expect(b.containsKey(kSrsRemoteDeviceOffsetKey), isFalse);
      }
    });

    test('主机回包不合契约：抛机读码 bad_response 的错误（带出错路径），不漏成 TypeError', () async {
      final SrsRemoteStore remote = await host.remote();
      final String card = (await remote.studyState(
        host.store.defaultDeckId,
      ))!.next!;
      Matcher bad(String op, String path) => throwsA(
        isA<SrsRemoteBadResponse>()
            .having(
              (SrsRemoteBadResponse e) => e.message,
              'message',
              'bad_response',
            )
            .having((SrsRemoteBadResponse e) => e.op, 'op', op)
            .having((SrsRemoteBadResponse e) => e.cause.path, 'path', path),
      );

      host.malformed['cardDetail'] = <String, Object?>{
        'result': <String, Object?>{'card': 3},
      };
      await expectLater(
        remote.cardDetail(card),
        bad('cardDetail', 'result.card'),
      );
      host.malformed['deckSummaries'] = <String, Object?>{
        'rev': 'x',
        'result': <Object?>[],
      };
      await expectLater(remote.deckSummaries(), bad('deckSummaries', 'rev'));
      host.malformed['history'] = <String, Object?>{'result': 'x'};
      await expectLater(remote.history(card), bad('history', 'result'));
      host.malformed['deviceNames'] = <String, Object?>{
        'result': <String, Object?>{'a': 1},
      };
      await expectLater(
        remote.sync2DeviceNames(),
        bad('deviceNames', 'result.a'),
      );

      // 握手回包没有 profile：连不上，同样是 bad_response。
      host.malformed['hello'] = <String, Object?>{'result': null};
      await expectLater(host.remote(), bad('hello', 'profile'));

      // 主机恢复：同一个远程库照常读。
      host.malformed.clear();
      expect((await remote.cardDetail(card))!.card.id, card);
    });

    test('卡片 / 笔记操作与扩展流程落在主机库上', () async {
      final SrsRemoteStore remote = await host.remote();
      final String card = (await remote.studyState(
        host.store.defaultDeckId,
      ))!.next!;
      final SrsCardDetail detail = (await remote.cardDetail(card))!;
      final String note = detail.note.id;

      await remote.setFlag(card, 3);
      await remote.setSuspended(card, true);
      SrsCardCacheRow row = (await host.store.cardRow(card))!;
      expect(row.flag, 3);
      expect(row.suspended, isTrue);
      await remote.setSuspended(card, false);

      final String exprId = srsLapisFieldId(kSrsTestProfile, 'Expression');
      await remote.updateNote(
        note,
        fieldsById: <String, String>{exprId: '狐'},
        tags: <String>['remote'],
      );
      SrsNoteView hostNote = (await host.store.note(note))!;
      expect(hostNote.field(exprId), '狐');
      expect(hostNote.tags, <String>['remote']);

      final List<SrsHistoryEntry> edits = await remote.editHistory(
        SrsEntityKind.note,
        note,
      );
      expect(
        edits.map((SrsHistoryEntry e) => e.key),
        containsAll(<String>[SrsFieldKeys.noteField(exprId), 'tags']),
      );

      await remote.deleteNote(note);
      expect((await host.store.note(note))!.deletedAt, isNotNull);
      await remote.restoreNote(note);
      hostNote = (await host.store.note(note))!;
      expect(hostNote.deletedAt, isNull);

      // BUG-6013：改标签只读主机的笔记缓存行（noteStates），批量改字段的条件写比对按块读视图。
      final SrsNoteState state = (await remote.noteStates(<String>[
        note,
        'no-such-note',
      ])).values.single;
      expect(state.tags, hostNote.tags);
      expect(state.deletedAt, isNull);
      expect(state.noteTypeId, hostNote.noteTypeId);
      final SrsBatchOutcome tagged = await srsBatchEditTags(
        remote,
        <String>[note],
        add: <String>['bulk'],
      );
      expect((await host.store.note(note))!.tags, <String>['remote', 'bulk']);
      await tagged.revert!(remote);
      expect((await host.store.note(note))!.tags, <String>['remote']);
      final SrsNoteFieldApplied applied = await srsApplyNoteFieldPlan(
        remote,
        await srsPlanSetField(remote, <String>[note], 'Expression', '狸'),
      );
      expect((applied.noteCount, applied.conflicts), (1, 0));
      expect((await host.store.note(note))!.field(exprId), '狸');
      // notes() 只收一块（BUG-6013）；成批走 forEachNoteViews，远程上每块一次往返。
      expect(
        (await remote.notes(SrsNoteIdChunk.one(note)))[note]?.field(exprId),
        '狸',
      );
      final List<String> seen = <String>[];
      await remote.forEachNoteViews(<String>[note, 'missing'], (
        Map<String, SrsNoteView?> chunk,
      ) {
        seen.addAll(<String>[
          for (final MapEntry<String, SrsNoteView?> e in chunk.entries)
            '${e.key}:${e.value != null}',
        ]);
      });
      expect(seen, <String>['$note:true', 'missing:false']);

      final ({int newCards, int reviews}) ext = await remote.extendTodayLimits(
        host.store.defaultDeckId,
        newCards: 5,
      );
      expect(ext.newCards, 5);

      final SrsNoteTypeChangePreview preview = await remote
          .previewNoteTypeChange(
            noteIds: <String>[note],
            targetTypeId: host.store.lapisNoteTypeId,
            templateMap: const <String, String?>{},
          );
      final SrsNoteTypeChangePreview local = await host.store
          .previewNoteTypeChange(
            noteIds: <String>[note],
            targetTypeId: host.store.lapisNoteTypeId,
            templateMap: const <String, String?>{},
          );
      expect(preview.from.id, host.store.lapisNoteTypeId);
      expect(preview.droppedCards, local.droppedCards);
      expect(preview.linkedCards, local.linkedCards);
      // 认源类型经远程库与主机本机同一口径（BUG-5940：只回类型引用，不把笔记视图整批搬过来）。
      expect(
        (await remote.sourceTypeOf(<String>[note])).id,
        (await host.store.sourceTypeOf(<String>[note])).id,
      );
      expect(
        () => remote.sourceTypeOf(<String>[note, 'missing-note']),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.invalidValue,
            'invalidValue',
            'missing-note',
          ),
        ),
      );
      row = (await host.store.cardRow(card))!;
      expect(row.suspended, isFalse);
      expect(host.writes, greaterThanOrEqualTo(7));
    });

    test(
      '存量单位牌组（limitUnitLegacyDecks）经远程库往返与主机一致；回应提醒（settleSrsLegacyLimitUnit）写在主机库上',
      () async {
        final SrsTestClock clock = SrsTestClock();
        final _Host legacy = await _openHost(<String>['犬'], clock: clock);
        addTearDown(legacy.db.close);
        // 开库时刻 = 本机升级时刻（limitUnitSince）；时钟拨回 30 天，之后评的分模拟升级之前的复习，算「存量牌组」。
        clock.advance(const Duration(days: -30));
        final SrsDbStore hostStore = legacy.store;
        // 模拟加单位设置之前就有的牌组（单位寄存器为空），里面有卡评过分；另一个同样没写单位但没评过分。
        final String old = await hostStore.createDeck('Old');
        final String idle = await hostStore.createDeck('Idle');
        for (final String d in <String>[old, idle]) {
          await hostStore.editFields(SrsEntityKind.deck, d, <String, Object?>{
            SrsFieldKeys.deckLimitUnit: null,
          });
        }
        final String inOld = (await hostStore.cardsOfNote(
          await hostStore.createNote(
            noteTypeId: hostStore.lapisNoteTypeId,
            deckId: old,
            fieldsById: <String, String>{
              srsLapisFieldId(kSrsTestProfile, 'Expression'): '聞く',
            },
          ),
        )).single.id;
        final String inDefault = (await hostStore.studyState(
          hostStore.defaultDeckId,
        ))!.next!;
        await hostStore.answer(inOld, 3);
        await hostStore.answer(inDefault, 3);

        final Set<String> expected = await hostStore.limitUnitLegacyDecks();
        expect(expected, <String>{hostStore.defaultDeckId, old});

        final SrsRemoteStore remote = await legacy.remote();
        expect(await remote.limitUnitLegacyDecks(), expected);
        expect(legacy.ops, contains('limitUnitLegacyDecks'));

        await settleSrsLegacyLimitUnit(remote, SrsLimitUnit.cards);
        expect(legacy.ops, contains('editFieldsBatch'));
        final SrsDeckTree tree = await hostStore.deckTree();
        for (final String d in expected) {
          expect(tree[d]!.limitUnitSet, isTrue, reason: d);
          expect(tree[d]!.limitUnit, SrsLimitUnit.cards, reason: d);
        }
        expect(tree[idle]!.limitUnitSet, isFalse, reason: '没评过分的不写');
        expect(await remote.limitUnitLegacyDecks(), isEmpty);
        expect(await hostStore.limitUnitLegacyDecks(), isEmpty);
      },
    );

    test('重置回包前另一台设备评分，撤销只认自己的重置日志', () async {
      final SrsRemoteStore remote = await host.remote();
      final String card = (await remote.studyState(
        remote.defaultDeckId,
      ))!.next!;
      late final String resetId;
      late final String answerId;
      host.afterReset = () async {
        resetId = (await host.store.history(card)).lastEffective!.id;
        answerId = (await host.store.answer(card, 3)).id;
      };
      final String? receipt = await remote.resetCard(card);
      expect(receipt, resetId);
      expect(receipt, isNot(answerId));
      final SrsReviewUndoStack stack = SrsReviewUndoStack.of(remote)
        ..push(SrsReviewUndoStep(cardId: card, logId: receipt!));
      expect((await stack.undoLast())!.blocked, isTrue);
      expect(stack.isEmpty, isTrue);
      expect((await host.store.history(card)).lastEffective!.id, answerId);
    });

    for (final bool lostReply in <bool>[false, true]) {
      test('撤销第二张时${lostReply ? "回包丢失" : "断网"}，重试只撤一次，第一张不动', () async {
        final SrsRemoteStore remote = await host.remote();
        final SrsReviewUndoStack stack = SrsReviewUndoStack.of(remote);
        Future<String> answerNext() async {
          final String card = (await remote.studyState(
            remote.defaultDeckId,
          ))!.next!;
          await remote.cardDetail(card);
          final SrsAnswerOutcome out = await remote.answerAndStudy(card, 4);
          stack.push(SrsReviewUndoStep(cardId: card, logId: out.log.id));
          return card;
        }

        final String a = await answerNext();
        final String b = await answerNext();
        expect(a, isNot(b));
        if (lostReply) {
          host.lostReplyOp = 'undo';
        } else {
          host.offlineOp = 'undo';
        }
        await expectLater(
          stack.undoLast(),
          throwsA(isA<InterconnectHostError>()),
        );
        expect(stack.length, 2);
        expect(stack.latest!.cardId, b);
        expect((await host.store.history(b)).lastEffective == null, lostReply);
        host.offlineOp = null;
        host.lostReplyOp = null;
        expect((await stack.undoLast())!.blocked, isFalse);
        final List<Object?> ids = <Object?>[
          for (final Map<String, Object?> body in host.bodies)
            if (body['op'] == 'undo') body['request'],
        ];
        expect(ids, hasLength(3));
        expect(ids.toSet(), hasLength(1));
        expect(ids.first, isNotNull);
        expect((await host.store.history(a)).lastEffective, isNotNull);
        final SrsCardHistory history = await host.store.history(b);
        expect(history.lastEffective, isNull);
        expect(history.all, hasLength(2));
        // 写入确认之后的出卡失败不应让已消费的凭据复活。
        host.offlineOp = 'cardDetail';
        await expectLater(
          remote.cardDetail(b),
          throwsA(isA<InterconnectHostError>()),
        );
        expect(stack.length, 1);
        expect(stack.latest!.cardId, a);
      });
    }

    test('撤销编辑丢回包，重试拿到原写入结果，不能当成字段已被覆盖', () async {
      final SrsRemoteStore remote = await host.remote();
      final String card = (await remote.studyState(
        remote.defaultDeckId,
      ))!.next!;
      final SrsEditUndo edits = await remote.editFieldsUndoable(
        <SrsFieldChange>[
          SrsFieldChange(SrsEntityKind.card, card, SrsFieldKeys.flag, 3),
        ],
      );
      final SrsReviewUndoStack stack = SrsReviewUndoStack.of(remote)
        ..push(SrsReviewUndoStep(cardId: card, edits: edits));
      host.lostReplyOp = 'revertEdits';
      await expectLater(
        stack.undoLast(),
        throwsA(isA<InterconnectHostError>()),
      );
      expect(stack.length, 1);
      host.lostReplyOp = null;
      expect((await stack.undoLast())!.kept, 0);
      expect(stack.isEmpty, isTrue);
      expect((await host.store.cardRow(card))!.flag, 0);
    });

    test('回包丢了用同一请求 id 重发：只记一条日志', () async {
      final SrsRemoteStore remote = await host.remote();
      final String deck = host.store.defaultDeckId;
      final String card = (await remote.studyState(deck))!.next!;
      await remote.cardDetail(card);
      host.dropAnswerResponses = 1;
      final SrsAnswerOutcome out = await remote.answerAndStudy(
        card,
        3,
        durationMs: 1200,
        studyDeckId: deck,
      );
      final SrsCardHistory history = await host.store.history(card);
      expect(history.all, hasLength(1));
      expect(history.all.single.id, out.log.id);
      expect(host.ops.where((String o) => o == 'answerAndStudy'), hasLength(2));
      expect(out.study?.next, isNot(card));
    });

    test('出卡后卡在主机上被复习过：作答报卡已变，不记日志；重新出题后能正常作答', () async {
      final SrsRemoteStore remote = await host.remote();
      final String deck = host.store.defaultDeckId;
      final String card = (await remote.studyState(deck))!.next!;
      await remote.cardDetail(card);
      await host.store.answer(card, 4);
      await expectLater(
        remote.answerAndStudy(card, 1, durationMs: 1000, studyDeckId: deck),
        throwsA(
          isA<SrsCardChangedError>().having(
            (SrsCardChangedError e) => e.cardId,
            'cardId',
            card,
          ),
        ),
      );
      expect((await host.store.history(card)).all, hasLength(1));
      // 基线已作废：重新出这张卡后作答照常落库，不会一直 stale。
      await remote.cardDetail(card);
      await remote.answerAndStudy(card, 3, durationMs: 1000, studyDeckId: deck);
      expect((await host.store.history(card)).all, hasLength(2));
    });

    test('媒体缓存：缺的按名字拉一次，之后读本地；非法名字不发请求', () async {
      host.media['a.png'] = Uint8List.fromList(<int>[1, 2, 3]);
      final Directory dir = Directory.systemTemp.createTempSync('srs_rm_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final SrsRemoteMediaStore store = SrsRemoteMediaStore(dir, host.client());
      await Future.wait(<Future<bool>>[
        store.fetch('a.png'),
        store.fetch('a.png'),
      ]);
      expect(await store.load('a.png'), <int>[1, 2, 3]);
      expect(await store.load('missing.png'), isNull);
      expect(await store.load('../evil.png'), isNull);
      expect(host.ops.where((String o) => o == 'media/a.png'), hasLength(1));
      expect(host.ops.where((String o) => o.contains('evil')), isEmpty);
    });
  });

  group('远程复习 V2（G10-2）：进程内主机 + 客户端', () {
    late _Host host;
    setUp(() async {
      host = await _openHost(<String>['犬', '猫', '鳥']);
    });
    tearDown(() => host.db.close());

    test('出卡 → 作答 → 主机库里有日志；内置 ID 取主机的规范 ID、归一问主机', () async {
      final SrsRemoteStore remote = await host.remote();
      // 内置实体 ID 是主机集合里的规范 ID（信封 `ids`），不是本机按 uid 派生的那一份。
      expect(remote.defaultDeckId, host.store.defaultDeckId);
      expect(remote.lapisNoteTypeId, host.store.lapisNoteTypeId);
      expect(remote.fushiCardNoteTypeId, host.store.fushiCardNoteTypeId);
      final SrsKernelIds derived = host.store.kernelIds;
      expect(
        await remote.canonicalIds(<String>[
          derived.defaultDeck,
          derived.builtinNoteType(kSrsBuiltinLapisKey),
        ]),
        <String>[host.store.defaultDeckId, host.store.lapisNoteTypeId],
      );
      // 每个请求都走 V2 端点、带代号与（写操作）握手时的集合。
      expect(
        host.bodies.every(
          (Map<String, Object?> b) =>
              b[kSrsRemoteGenerationKey] == kSrsRemoteWireGeneration,
        ),
        isTrue,
      );

      final String deck = remote.defaultDeckId;
      // 卡 ID 从主机库直接读（不经出卡队列：主机新 profile 的出卡队列归「ID 口径」模块，见交接说明），
      // 这里卡住的是 V2 的读 → 作答 → 落日志链路。
      final String hostNote = (await host.store.noteIdsOfType(
        host.store.lapisNoteTypeId,
      )).first;
      final String card = (await host.store.cardsOfNote(hostNote)).first.id;
      final SrsCardDetail detail = (await remote.cardDetail(card))!;
      expect(
        detail.note.fields,
        (await host.store.cardDetail(card))!.note.fields,
        reason: '笔记按主机内核的视图搬、在本机用同一个解码器物化',
      );
      final SrsAnswerOutcome out = await remote.answerAndStudy(
        card,
        3,
        durationMs: 1500,
        studyDeckId: deck,
      );
      final SrsCardHistory history = await host.store.history(card);
      expect(history.all.map((SrsReviewLog l) => l.id), <String>[out.log.id]);
      final Map<String, Object?> answer = host.bodies.lastWhere(
        (Map<String, Object?> b) => b['op'] == 'answerAndStudy',
      );
      expect(answer['col'], host.store.sync2Collection);
      // 握手之后的读也带握手时的集合（主机据此对读同样回 409，不让读悄悄换集合）。
      expect(
        host.bodies
            .where((Map<String, Object?> b) => b['op'] != 'hello')
            .map((Map<String, Object?> b) => b['col'])
            .toSet(),
        <Object?>{host.store.sync2Collection},
      );
    });

    test('回包里的集合与握手时不同：报 profile_changed、作废缓存，不在读里悄悄换成新集合', () async {
      final SrsRemoteStore remote = await host.remote();
      final String col = host.store.sync2Collection!;
      final Map<String, Object?> real = await host.service.call(
        profile: host.store.profileUid,
        op: 'deckSummaries',
        args: const <String, Object?>{},
      );
      host.malformed['deckSummaries'] = <String, Object?>{
        ...real,
        'col': 'another-collection',
      };
      await expectLater(
        remote.deckSummaries(),
        throwsA(
          isA<InterconnectHostError>()
              .having(
                (InterconnectHostError e) => e.message,
                'message',
                SrsRemoteStoreError.profileChanged,
              )
              .having(
                (InterconnectHostError e) => e.statusCode,
                'statusCode',
                409,
              ),
        ),
      );
      // 之后的请求仍带握手时那一份集合（没有被那次读改掉），作答不会按别的集合落写。
      host.malformed.clear();
      await remote.deckSummaries();
      expect(host.bodies.last['col'], col);
    });

    test('卡片详情里的笔记视图不合契约：报 bad_response（带路径），不当成卡不存在', () async {
      final SrsRemoteStore remote = await host.remote();
      final String hostNote = (await host.store.noteIdsOfType(
        host.store.lapisNoteTypeId,
      )).first;
      final String card = (await host.store.cardsOfNote(hostNote)).first.id;
      final Map<String, Object?> real = await host.service.call(
        profile: host.store.profileUid,
        op: 'cardDetail',
        args: <String, Object?>{'card': card},
      );
      final Map<String, Object?> result = Map<String, Object?>.of(
        real['result']! as Map<String, Object?>,
      );
      final String noteId =
          (result['note']! as Map<String, Object?>)['id']! as String;
      Future<void> expectBad(Map<String, Object?> note, String path) async {
        host.malformed['cardDetail'] = <String, Object?>{
          ...real,
          'result': <String, Object?>{...result, 'note': note},
        };
        await expectLater(
          remote.cardDetail(card),
          throwsA(
            isA<SrsRemoteBadResponse>()
                .having((SrsRemoteBadResponse e) => e.op, 'op', 'cardDetail')
                .having((SrsRemoteBadResponse e) => e.cause.path, 'path', path),
          ),
          reason: path,
        );
      }

      // 线格式第 4 代的形状（`{id, tag, v: 原料串}`）：在线格式这一层就认不得。
      await expectBad(<String, Object?>{
        'id': noteId,
        'tag': 'x',
        'v': jsonEncode(<String, Object?>{'id': noteId, 'd': null}),
      }, 'result.note.v');
      // 形状对、内核视图是空的（没有内核算好的那一项）：解成视图时报，不悄悄给出一张空笔记。
      await expectBad(<String, Object?>{
        'id': noteId,
        'e': <Object?>[],
        'v': <String, Object?>{},
      }, 'notes');
    });

    test('新客户端 → 旧主机（不认 V2 前缀，404 无机读码）：报 upgrade_required，不当成连不上', () async {
      final SrsRemoteHostClient oldHost = SrsRemoteHostClient(
        repository: host.repository,
        peer: _peer,
        httpClient: MockClient(
          (http.Request r) async => http.Response('Not Found', 404),
        ),
      );
      await expectLater(
        SrsRemoteStore.connect(oldHost, engine: FfiFsrsEngine.create()),
        throwsA(
          isA<InterconnectHostError>()
              .having(
                (InterconnectHostError e) => e.message,
                'message',
                SrsRemoteStoreError.upgradeRequired,
              )
              .having(
                (InterconnectHostError e) => e.statusCode,
                'statusCode',
                426,
              ),
        ),
      );
      // 能力位协商：只声明 V1 的主机判「主机需要升级」，列出来但不发调用（页面测试另有覆盖）。
      expect(
        srsRemoteHostCompat(SrsRemoteHostGeneration.v1Only),
        SrsRemoteHostCompat.hostNeedsUpgrade,
      );
    });

    test('旧客户端 → 新主机：V1 请求一律 426，不碰库', () async {
      // V1 请求在路由层就被拒，不看参数：卡 ID 用不存在的也一样（不依赖出卡队列）。
      const String card = 'old-client-card';
      final int rev = host.store.revision;
      final (
        int callStatus,
        Map<String, Object?> call,
      ) = await SrsLegacyRemoteWire.v1ClientCall(
        host.service,
        <String, Object?>{
          'profile': host.store.profileUid,
          'op': 'answerAndStudy',
          'request': 'old-client',
          'args': <String, Object?>{
            'card': card,
            'rating': 3,
            'durationMs': 1000,
          },
        },
      );
      expect(
        (callStatus, call['error']),
        (426, SrsRemoteStoreError.upgradeRequired),
      );
      for (final String method in <String>['GET', 'POST']) {
        final shelf.Response media = await SrsLegacyRemoteWire.v1ClientMedia(
          host.service,
          'a.png',
          method: method,
        );
        expect(media.statusCode, 426, reason: method);
        expect(
          (jsonDecode(await media.readAsString()) as Map)['error'],
          SrsRemoteStoreError.upgradeRequired,
          reason: method,
        );
      }
      expect(host.store.revision, rev);
      expect(host.writes, 0);
    });

    test('白名单：经远程通道调身份 / 绑定 / 导入 / 清除类命令一律被拒，库不变', () async {
      final SrsRemoteHostClient client = host.client();
      final String profile = host.store.profileUid;
      final int rev = host.store.revision;
      for (final String op in <String>[
        'identity',
        'binding_set',
        'collection_join',
        'collection_adopt',
        'import',
        'export',
        'purge',
        'profile_purge',
        'sync2Command',
      ]) {
        await expectLater(
          // 客户端的入口只收目录里的操作（发不出这些名字），这里直接按线格式发，核对主机一侧的白名单。
          client.postJson(
            kSrsRemoteCallPath,
            body: srsRemoteCallBody(<String, Object?>{
              'op': op,
              'args': const <String, Object?>{},
              'profile': profile,
              'request': 'x-$op',
            }),
            authErrorMessage: 'rejected',
          ),
          throwsA(
            isA<InterconnectHostError>().having(
              (InterconnectHostError e) => e.message,
              'message',
              SrsRemoteStoreError.unknownOp,
            ),
          ),
          reason: op,
        );
        await expectLater(
          client.call(
            SrsCollectionOp.browseCommand,
            profile: profile,
            args: <String, Object?>{
              'request': <String, Object?>{'op': op},
            },
          ),
          throwsA(
            isA<InterconnectHostError>().having(
              (InterconnectHostError e) => e.message,
              'message',
              SrsRemoteStoreError.badRequest,
            ),
          ),
          reason: 'browseCommand($op)',
        );
      }
      expect(host.store.revision, rev);
      expect(host.writes, 0);
    });
  });

  group('页面', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.en));

    Future<void> settle(WidgetTester tester, {int rounds = 20}) async {
      await srsSettle(
        tester,
        minRounds: rounds,
        real: const Duration(milliseconds: 10),
      );
    }

    testWidgets('本机的复习页跑在主机的库上：翻面 → 评分 → 下一张 → 撤销', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬', '猫']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rp_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final SrsRemoteHostClient client = host.client();
      final SrsRemoteMediaStore media = SrsRemoteMediaStore(dir, client);
      final SrsRemoteStore remote = (await tester.runAsync(
        () => SrsRemoteStore.connect(
          client,
          engine: FfiFsrsEngine.create(),
          prefetchMedia: media.prefetch,
        ),
      ))!;
      final AppModel app = AppModel(testPlatformServices())
        ..shortcutRegistry.loadDefaults(TargetPlatform.windows);
      await ensureMemoryPrefs(app, tester: tester);
      final List<SrsCardFace> faces = <SrsCardFace>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ...srsTestDonationOverrides,
            srsCardFaceBuilderProvider.overrideWithValue((
              BuildContext context,
              SrsCardFace face,
            ) {
              faces.add(face);
              return SrsPlainCardFace(face: face);
            }),
          ],
          child: TranslationProvider(
            child: withShortcutScope(
              MaterialApp(
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: SrsRemoteCollectionScope(
                  store: remote,
                  media: media,
                  child: SrsReviewPage(
                    deckId: remote.defaultDeckId,
                    deckName: 'Default',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(faces, isNotEmpty);
      final String first = faces.last.cardId;
      expect(faces.last.showingAnswer, isFalse);
      expect(
        srsActiveReviewSessions.value,
        0,
        reason: '在主机的库上复习不推动本机 runtime 的活跃会话计数（批量推送 / 优化让路）',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester, rounds: 6);
      expect(faces.last.cardId, first);
      expect(faces.last.showingAnswer, isTrue);

      await srsUntilStoreWritten(
        tester,
        host.store,
        () => tester.sendKeyEvent(LogicalKeyboardKey.digit3),
        until: () => faces.last.cardId != first,
      );
      expect(faces.last.cardId, isNot(first), reason: '评分后换到下一张');
      final SrsCardHistory afterRate = (await tester.runAsync(
        () => host.store.history(first),
      ))!;
      expect(afterRate.all, hasLength(1), reason: '评分记在主机库');
      expect(afterRate.all.single.rating, 3);

      await srsUntilStoreWritten(tester, host.store, () async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }, until: () => faces.last.cardId == first);
      expect(faces.last.cardId, first, reason: '撤销带回上一张');
      final SrsCardHistory afterUndo = (await tester.runAsync(
        () => host.store.history(first),
      ))!;
      expect(afterUndo.lastEffective, isNull, reason: '主机库上的评分已撤销');
      expect(host.ops, contains('undo'));

      // 出题之后这张卡在主机上被复习了、而这一侧还没有任何回包带回主机的新修订号（带回了页面会按库重读这张卡，
      // 与本机库上「别处改了正在显示的卡」同一条路）：作答不记、跳过它，不卡在这张上。所以主机那一笔落在翻面
      // 之后、评分之前——中间没有别的往返。
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester, rounds: 6);
      await tester.runAsync(() => host.store.answer(first, 4));
      final int opsBefore = host.ops.length;
      // 这次作答不落库（主机回「卡已变」），没有写入信号：等页面跳过这张、重排出下一张。
      await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
      await srsPumpUntil(
        tester,
        () => faces.last.cardId != first,
        what: '卡已变后跳过重排',
      );
      await settle(tester);
      expect(faces.last.cardId, isNot(first), reason: '卡已变：跳过重排');
      final SrsCardHistory afterStale = (await tester.runAsync(
        () => host.store.history(first),
      ))!;
      expect(afterStale.lastEffective?.rating, 4, reason: '这次评分没记');
      expect(
        host.ops.sublist(opsBefore).first,
        'answerAndStudy',
        reason: '评分带着出题时的基准直接发出去，由主机判卡已变',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    // 设计稿 11-20 #17：远程卡组行就是本机卡组行（同一个 _DeckRow、同一套色块外壳），只是数据源换成
    // 主机快照；色块按牌组名取色（与本机同名牌组同色）；列表底部让出底部工具栏与悬浮按钮。
    testWidgets('「已配对设备」的牌组行与本机同一套色块行：计数装在药丸里、同名同色，列表底部让出工具栏和悬浮按钮', (
      WidgetTester tester,
    ) async {
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬', '猫']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final String parentId = (await tester.runAsync(
        () => host.store.createDeck('Parent'),
      ))!;
      final (FushiDatabase localDb, SrsDbStore local) = (await tester.runAsync(
        () => openSrsTestStore(deviceId: 'local'),
      ))!;
      addTearDown(() => tester.runAsync(localDb.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rd_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final AppModel app = SrsTestAppModel();
      // 外壳 extendBody：悬浮底栏的高度经 MediaQuery 底部 padding 传给正文。
      const double toolbar = 96;
      tester.view.padding = const FakeViewPadding(bottom: toolbar);
      addTearDown(tester.view.resetPadding);
      await _pumpHome(
        tester,
        app: app,
        local: local,
        overrides: <Override>[
          srsRemoteHostConnectorProvider.overrideWithValue(
            _FakeConnector(app, host, dir),
          ),
        ],
      );
      await settle(tester);

      final Finder list = find.ancestor(
        of: find.byKey(const ValueKey<String>('srs-home-paired')),
        matching: find.byType(ListView),
      );
      final double bottom =
          (tester.widget<ListView>(list.first).padding! as EdgeInsets).bottom;
      expect(
        bottom,
        greaterThanOrEqualTo(toolbar + 56),
        reason: '底部 padding = 分区间距 + 底部工具栏 + 悬浮按钮',
      );
      expect(
        bottom,
        srsHomeListBottomPadding(
          tester.element(find.byKey(const ValueKey<String>('srs-home-paired'))),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('srs-paired-header-host-1')),
      );
      await settle(tester);
      final Finder row = find.byKey(
        ValueKey<String>('srs-paired-deck-host-1-$parentId'),
      );
      expect(row, findsOneWidget);
      // 行组件就是本机牌组树用的那一个，且走色块外壳（不是分段卡）。
      final Finder deckRow = find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (Widget w) => w.runtimeType.toString() == '_DeckRow',
        ),
      );
      expect(deckRow, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SrsDeckCountChips)),
        findsOneWidget,
        reason: '三个计数装在药丸 chip 里',
      );
      expect(
        find.descendant(of: row, matching: find.byType(SrsCountTriple)),
        findsNothing,
        reason: '不再是分段卡行的裸数字',
      );
      // 色块按牌组名取色：与本机同名牌组的色块 / 海报同一个色相键。
      final Finder band = find.byKey(
        ValueKey<String>('srs-paired-band-host-1-$parentId'),
      );
      expect(band, findsOneWidget);
      final Color fill =
          (tester
                      .widget<DecoratedBox>(
                        find
                            .descendant(
                              of: band,
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as ShapeDecoration)
              .color!;
      expect(
        fill,
        fushiPosterColors(
          tester.element(band),
          fushiPosterHue('srs-deck:Parent'),
        ).container,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    // 远程牌组列表压出的页面（复习 / 浏览 / 牌组设置 / 添加笔记）必须沿用远程作用域：路由建在导航器的
    // overlay 里，不经 srsPushPage 就会落回根作用域、读写本机库（PR #2767 审查的阻断项）。
    testWidgets('复习首页「已配对设备」：主机牌组是树（缩进、可折叠），复习 / 浏览 / 牌组设置 / 添加笔记都读写主机的库', (
      WidgetTester tester,
    ) async {
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬', '猫']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final (String parentId, String childId) = (await tester.runAsync(
        () async {
          final String parent = await host.store.createDeck('Parent');
          final String child = await host.store.createDeck(
            'Child',
            parentId: parent,
          );
          return (parent, child);
        },
      ))!;
      // 根作用域里另有一份本机库（同一 profile、同 ID 的默认牌组，但没有卡）：页面若落回根作用域会读写它。
      final (FushiDatabase localDb, SrsDbStore local) = (await tester.runAsync(
        () => openSrsTestStore(deviceId: 'local'),
      ))!;
      addTearDown(() => tester.runAsync(localDb.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rd_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final int localRevision = local.revision;
      final AppModel app = SrsTestAppModel();
      final List<SrsCardFace> faces = <SrsCardFace>[];
      final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
      await _pumpHome(
        tester,
        app: app,
        local: local,
        nav: nav,
        overrides: <Override>[
          srsRemoteHostConnectorProvider.overrideWithValue(
            _FakeConnector(app, host, dir),
          ),
          srsCardFaceBuilderProvider.overrideWithValue((
            BuildContext context,
            SrsCardFace face,
          ) {
            faces.add(face);
            return SrsPlainCardFace(face: face);
          }),
        ],
      );
      await settle(tester);

      expect(
        find.byKey(const ValueKey<String>('srs-home-paired')),
        findsOneWidget,
        reason: '有可用主机：首页出现「已配对设备」分区',
      );
      final Finder header = find.byKey(
        const ValueKey<String>('srs-paired-header-host-1'),
      );
      expect(
        find.descendant(of: header, matching: find.text('Host')),
        findsOneWidget,
      );
      Finder inRow(String deckId, Finder matching) => find.descendant(
        of: find.byKey(ValueKey<String>('srs-paired-deck-host-1-$deckId')),
        matching: matching,
      );
      expect(
        inRow(parentId, find.text('Parent')),
        findsNothing,
        reason: '组默认收起',
      );

      // 展开：主机的牌组按树画，子牌组带层级竖线，父牌组能收起 / 展开子牌组。
      await tester.tap(header);
      await settle(tester);
      expect(inRow(parentId, find.text('Parent')), findsOneWidget);
      expect(inRow(childId, find.text('Child')), findsOneWidget);
      expect(
        inRow(
          childId,
          find.byKey(ValueKey<String>('srs-deck-indent-$childId')),
        ),
        findsOneWidget,
        reason: '子牌组带层级缩进（树），不是平铺',
      );
      final Finder toggle = inRow(
        parentId,
        find.byKey(ValueKey<String>('srs-deck-toggle-$parentId')),
      );
      await tester.tap(toggle);
      await settle(tester);
      expect(inRow(childId, find.text('Child')), findsNothing, reason: '收起父牌组');
      await tester.tap(toggle);
      await settle(tester);
      expect(inRow(childId, find.text('Child')), findsOneWidget, reason: '再展开');

      /// 压出的页面打开期间主机收到的操作（页面经远程库读数据才会有）。
      Future<List<String>> opsWhileOpen(Future<void> Function() open) async {
        final int before = host.ops.length;
        await open();
        await settle(tester);
        final List<String> during = host.ops.sublist(before);
        nav.currentState!.pop();
        await settle(tester);
        return during;
      }

      // 复习：点主机默认牌组的播放 → 出的是主机的卡，评分记在主机库。
      final String deckId = local.defaultDeckId;
      await tester.tap(
        inRow(deckId, find.byKey(ValueKey<String>('srs-deck-review-$deckId'))),
      );
      await settle(tester);
      expect(find.byType(SrsReviewPage), findsOneWidget);
      expect(faces, isNotEmpty, reason: '复习页读到的是主机库的卡（本机库没有卡）');
      final String first = faces.last.cardId;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester, rounds: 6);
      await srsUntilStoreWritten(
        tester,
        host.store,
        () => tester.sendKeyEvent(LogicalKeyboardKey.digit3),
      );
      final SrsCardHistory rated = (await tester.runAsync(
        () => host.store.history(first),
      ))!;
      expect(rated.all, hasLength(1), reason: '评分记在主机库');
      expect(host.ops, contains('answerAndStudy'));
      nav.currentState!.pop();
      await settle(tester);

      // 组头菜单：浏览、添加笔记；牌组行菜单（窄屏长按）：牌组设置。页面打开期间的读取都打到主机。
      Future<void> hostMenu(String label) async {
        await tester.tap(
          find.byKey(const ValueKey<String>('srs-paired-menu-host-1')),
        );
        await settle(tester, rounds: 6);
        await tester.tap(find.text(label).last);
      }

      final List<String> browseOps = await opsWhileOpen(
        () => hostMenu(t.srs_browse_title),
      );
      expect(browseOps, contains('browseCommand'), reason: '浏览会话跑在主机库上');
      final List<String> addOps = await opsWhileOpen(
        () => hostMenu(t.srs_note_add),
      );
      expect(addOps, isNotEmpty, reason: '添加笔记页读的是主机库');
      final List<String> settingsOps = await opsWhileOpen(() async {
        await tester.longPress(inRow(deckId, find.text('Default')));
        await settle(tester, rounds: 6);
        expect(
          find.text(t.srs_deck_rename),
          findsNothing,
          reason: '远程牌组菜单不出改结构的项',
        );
        await tester.tap(find.text(t.srs_deck_settings).last);
      });
      expect(settingsOps, isNotEmpty, reason: '牌组设置页读的是主机库');

      expect(local.revision, localRevision, reason: '本机库没被写过');
      expect((await tester.runAsync(() => local.history(first)))!.all, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    /// 能在同一个根容器里关掉 / 重开的首页（模拟离开复习页再回来）。
    Future<ValueNotifier<bool>> pumpReopenableHome(
      WidgetTester tester,
      _CountingConnector connector,
      SrsDbStore local,
    ) async {
      final ValueNotifier<bool> shown = ValueNotifier<bool>(true);
      addTearDown(shown.dispose);
      await _pumpHome(
        tester,
        app: connector.app,
        local: local,
        overrides: <Override>[
          srsRemoteHostConnectorProvider.overrideWithValue(connector),
        ],
        home: ValueListenableBuilder<bool>(
          valueListenable: shown,
          builder: (BuildContext context, bool on, Widget? _) =>
              on ? const SrsDeckListPage() : const SizedBox.shrink(),
        ),
      );
      return shown;
    }

    Finder pairedHeaderText(String text) => find.descendant(
      of: find.byKey(const ValueKey<String>('srs-paired-header-host-1')),
      matching: find.textContaining(text),
    );

    Future<(_Host, SrsDbStore, _CountingConnector)> openFixture(
      WidgetTester tester,
    ) async {
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬', '猫']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final (FushiDatabase localDb, SrsDbStore local) = (await tester.runAsync(
        () => openSrsTestStore(deviceId: 'local'),
      ))!;
      addTearDown(() => tester.runAsync(localDb.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rd_');
      addTearDown(() => dir.deleteSync(recursive: true));
      return (host, local, _CountingConnector(SrsTestAppModel(), host, dir));
    }

    testWidgets('再进复习首页：先画上次的主机牌组（更新时间 / 刷新中），后台用同一会话重读，不再探测 / 握手', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      expect(connector.probes, 1);
      expect(connector.opens, 1);
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);
      expect(
        pairedHeaderText(t.srs_home_paired_updated(time: '')),
        findsOneWidget,
      );

      // 离开复习页期间主机上多了一张卡。
      shown.value = false;
      await settle(tester, rounds: 4);
      await tester.runAsync(
        () => host.store.createNote(
          noteTypeId: host.store.lapisNoteTypeId,
          createdAt: 1700000009000,
          fieldsById: <String, String>{
            srsLapisFieldId(kSrsTestProfile, 'Expression'): '鳥',
            srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): 'def-鳥',
          },
        ),
      );
      final int hellos = host.ops.where((String o) => o == 'hello').length;

      shown.value = true;
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('srs-home-paired')),
        findsOneWidget,
        reason: '分区直接出现，不等探测',
      );
      expect(
        pairedHeaderText(t.srs_home_deck_cards(n: 2)),
        findsOneWidget,
        reason: '先画上次的数字',
      );
      expect(pairedHeaderText(t.srs_home_paired_refreshing), findsOneWidget);

      await settle(tester);
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 3)), findsOneWidget);
      expect(pairedHeaderText(t.srs_home_paired_refreshing), findsNothing);
      expect(connector.probes, 1, reason: '探测结果在本次运行内复用');
      expect(connector.opens, 1, reason: '会话复用，不重新握手');
      expect(
        host.ops.where((String o) => o == 'hello').length,
        hellos,
        reason: '没有新的握手请求',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('主机回包不合契约：组头是可重试的错误态（不停在「0 张」），重试重新握手；失败不清掉上次的牌组', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      host.malformedDeckSummaries = true;
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      final Finder retry = find.byKey(
        const ValueKey<String>('srs-paired-retry-host-1'),
      );
      expect(retry, findsOneWidget, reason: '回包不合契约也落成可重试的错误态');
      expect(
        pairedHeaderText(t.srs_remote_review_error_bad_response),
        findsOneWidget,
        reason: '按机读码 bad_response 出文案，不是 TypeError',
      );
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 0)), findsNothing);

      // 主机恢复正常：点重试重新握手，读到牌组。
      host.malformedDeckSummaries = false;
      await tester.tap(retry);
      await settle(tester);
      expect(connector.opens, 2, reason: '出错后会话作废，重试重新握手');
      expect(retry, findsNothing);
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);

      // 再进页面时又坏了：错误态，但上次的数字与更新时间还在。
      host.malformedDeckSummaries = true;
      shown.value = false;
      await settle(tester, rounds: 4);
      shown.value = true;
      await settle(tester);
      expect(retry, findsOneWidget);
      expect(
        pairedHeaderText(t.srs_remote_review_error_bad_response),
        findsOneWidget,
      );
      expect(
        pairedHeaderText(t.srs_home_deck_cards(n: 2)),
        findsOneWidget,
        reason: '失败不清缓存',
      );
      expect(
        pairedHeaderText(t.srs_home_paired_updated(time: '')),
        findsOneWidget,
      );
      expect(connector.probes, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    Future<void> reopen(WidgetTester tester, ValueNotifier<bool> shown) async {
      shown.value = false;
      await settle(tester, rounds: 4);
      shown.value = true;
      await settle(tester);
    }

    const Key pairedSection = ValueKey<String>('srs-home-paired');

    testWidgets('关掉互联总开关后再进首页：分区消失、不再向主机发请求；重新打开后重新发现；本机同时当主机不影响', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      expect(find.byKey(pairedSection), findsOneWidget);
      expect(connector.opens, 1);

      // 关总开关：缓存的会话不能再用。
      await tester.runAsync(
        () => host.repository.setInterconnectEnabled(false),
      );
      final int opsBefore = host.ops.length;
      await reopen(tester, shown);
      expect(find.byKey(pairedSection), findsNothing, reason: '尊重用户关掉互联');
      expect(connector.homeCache, isEmpty, reason: '关掉互联后落盘缓存一并清掉');
      expect(host.ops.length, opsBefore, reason: '关了互联不再用旧会话向主机发请求');
      expect(connector.probes, 1, reason: '配置门控关闭时不走网络探测');

      // 再打开：主机重新探测并握手（旧会话已作废）。
      await tester.runAsync(() => host.repository.setInterconnectEnabled(true));
      await reopen(tester, shown);
      expect(find.byKey(pairedSection), findsOneWidget);
      expect(connector.probes, 2);
      expect(connector.opens, 2, reason: '移除时会话作废，重新发现后重新握手');
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);

      // 本机同时当主机：两种角色并存（拍板台 review-interconnect-role-single-source 选 B），
      // 照样连着已配对的这台主机。
      await tester.runAsync(() => host.repository.setServerEnabled(true));
      await reopen(tester, shown);
      expect(
        find.byKey(pairedSection),
        findsOneWidget,
        reason: '本机当主机不妨碍它连别的主机',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('已有一台主机时再配对第二台：再进首页只探新的那台并发现它；停用一台后它从分区消失', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector first) =
          await openFixture(tester);
      final _Host host2 = (await tester.runAsync(
        () => _openHost(<String>['山']),
      ))!;
      addTearDown(() => tester.runAsync(host2.db.close));
      final _CountingConnector connector = _CountingConnector(
        first.app,
        host,
        first.dir,
        hosts: <String, _Host>{'host-1': host, 'host-2': host2},
      );
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      expect(connector.probed, <String>['host-1']);
      final Finder header2 = find.byKey(
        const ValueKey<String>('srs-paired-header-host-2'),
      );
      expect(header2, findsNothing);

      // 配对第二台。
      await tester.runAsync(
        () => host.repository.setFushiClientUrls(const <FushiClientUrl>[
          _peer,
          _peer2,
        ]),
      );
      await reopen(tester, shown);
      expect(header2, findsOneWidget, reason: '新配对的主机进页面就能发现');
      expect(
        find.descendant(of: header2, matching: find.text('Host 2')),
        findsOneWidget,
      );
      expect(connector.probed, <String>[
        'host-1',
        'host-2',
      ], reason: '只探新出现的那台，已有的不重探');
      expect(connector.opened, <String>[
        'host-1',
        'host-2',
      ], reason: '已有的主机复用会话，只给新的握手');
      expect(
        find.descendant(
          of: header2,
          matching: find.textContaining(t.srs_home_deck_cards(n: 1)),
        ),
        findsOneWidget,
      );

      // 停用第一台：它从分区消失，第二台还在；不再向第一台发请求。
      await tester.runAsync(
        () => host.repository.setFushiClientUrls(const <FushiClientUrl>[
          FushiClientUrl(
            url: 'http://host:8765',
            token: 'tok',
            hostId: 'host-1',
            deviceName: 'Host',
            enabled: false,
          ),
          _peer2,
        ]),
      );
      final int opsBefore = host.ops.length;
      await reopen(tester, shown);
      expect(
        find.byKey(const ValueKey<String>('srs-paired-header-host-1')),
        findsNothing,
        reason: '停用的主机不留在分区里停在错误态',
      );
      expect(header2, findsOneWidget);
      expect(host.ops.length, opsBefore, reason: '停用后不再向它发请求');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('冷启动：先画落盘的主机牌组（握手之前），再握手重读；探测结果没过期不重探', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector first) =
          await openFixture(tester);
      await pumpReopenableHome(tester, first, local);
      await settle(tester);
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);
      expect(first.homeCache, contains('host-1'), reason: '读到的牌组落盘');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));

      // 「重启」：新的根容器（app 级状态全没了），只剩落盘缓存；期间主机多了一张卡。
      await tester.runAsync(
        () => host.store.createNote(
          noteTypeId: host.store.lapisNoteTypeId,
          createdAt: 1700000009000,
          fieldsById: <String, String>{
            srsLapisFieldId(kSrsTestProfile, 'Expression'): '鳥',
            srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): 'def-鳥',
          },
        ),
      );
      final _CountingConnector connector =
          _CountingConnector(SrsTestAppModel(), host, first.dir)
            ..homeCache = first.homeCache
            ..clock = first.clock.add(const Duration(minutes: 5))
            ..openGate = Completer<void>();
      final int hellos = host.ops.where((String o) => o == 'hello').length;
      await pumpReopenableHome(tester, connector, local);
      await settle(tester, rounds: 6);
      expect(
        find.byKey(const ValueKey<String>('srs-home-paired')),
        findsOneWidget,
        reason: '冷启动第一次进来就出分区',
      );
      expect(
        pairedHeaderText(t.srs_home_deck_cards(n: 2)),
        findsOneWidget,
        reason: '握手之前先画上次落盘的数字',
      );
      expect(pairedHeaderText(t.srs_home_paired_refreshing), findsOneWidget);
      expect(connector.probes, 0, reason: '探测结果没过期，不重探');
      expect(host.ops.where((String o) => o == 'hello').length, hellos);

      connector.openGate!.complete();
      await settle(tester);
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 3)), findsOneWidget);
      expect(connector.opens, 1);
      expect(connector.probes, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('探测结果过期：再进首页自动重探已知主机，不再声明能力的从分区去掉', (
      WidgetTester tester,
    ) async {
      final (_, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      expect(connector.probes, 1);

      // 有效期内：不重探。
      connector.clock = connector.clock.add(const Duration(minutes: 10));
      await reopen(tester, shown);
      expect(connector.probes, 1);

      // 过期：自动重探，还支持的保留会话。
      connector.clock = connector.clock.add(kSrsPairedProbeTtl);
      await reopen(tester, shown);
      expect(connector.probed, <String>['host-1', 'host-1']);
      expect(connector.opens, 1, reason: '重探后仍支持：会话照用');
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);

      // 主机关了远程复习：再过期后进页面它就不在了，不用点「立即同步」。
      connector.unsupported.add('host-1');
      connector.clock = connector.clock.add(kSrsPairedProbeTtl);
      await reopen(tester, shown);
      expect(find.byKey(pairedSection), findsNothing);
      expect(connector.homeCache, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('代对不上的主机不再悄悄滤掉：列出来标明该升级哪边、不握手不发调用；重探后代对上了照常连', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      // 本机这个构建说 V2；主机还是旧代（只声明 V1）→ 主机需要升级。
      connector.generations['host-1'] = SrsRemoteHostGeneration.v1Only;
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      expect(find.byKey(pairedSection), findsOneWidget, reason: '不再静默过滤');
      expect(
        pairedHeaderText(t.srs_remote_review_host_upgrade_required),
        findsOneWidget,
      );
      expect(connector.probes, 1);
      expect(connector.opens, 0, reason: '代对不上不握手');
      expect(host.ops, isEmpty, reason: '不向主机发任何调用');
      expect(
        find.byKey(const ValueKey<String>('srs-paired-retry-host-1')),
        findsNothing,
        reason: '升级提示不是可重试的加载失败',
      );
      expect(connector.homeCache, isNot(contains('host-1')), reason: '没有牌组可落盘');

      // 有效期内再进首页：照旧只显示提示，不握手。
      await reopen(tester, shown);
      expect(connector.opens, 0);
      expect(host.ops, isEmpty);

      // 主机升级到本机能说的代（声明 V2），探测过期后重探：照常握手、读牌组。
      connector.generations.remove('host-1');
      connector.clock = connector.clock.add(kSrsPairedProbeTtl);
      await reopen(tester, shown);
      expect(connector.opens, 1);
      expect(
        pairedHeaderText(t.srs_remote_review_host_upgrade_required),
        findsNothing,
      );
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsOneWidget);

      // 反方向：主机重新判成代对不上时，已有会话与上次的牌组一并作废，只留提示。
      connector.generations['host-1'] = SrsRemoteHostGeneration.v1Only;
      connector.clock = connector.clock.add(kSrsPairedProbeTtl);
      final int opsBefore = host.ops.length;
      await reopen(tester, shown);
      expect(
        pairedHeaderText(t.srs_remote_review_host_upgrade_required),
        findsOneWidget,
      );
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsNothing);
      expect(host.ops.length, opsBefore, reason: '作废的会话不再发调用');
      expect(connector.homeCache, isNot(contains('host-1')));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('加载途中主机被判成代对不上：进行中的加载作废，不挂会话、不写牌组、不落成可重试的错误态', (
      WidgetTester tester,
    ) async {
      final (_Host host, SrsDbStore local, _CountingConnector connector) =
          await openFixture(tester);
      // 先落成可重试的错误态（会话作废），点重试时握手停在 [openGate] 上：对账一轮之外有一次加载在跑。
      host.malformedDeckSummaries = true;
      final ValueNotifier<bool> shown = await pumpReopenableHome(
        tester,
        connector,
        local,
      );
      await settle(tester);
      final Finder retry = find.byKey(
        const ValueKey<String>('srs-paired-retry-host-1'),
      );
      expect(retry, findsOneWidget);
      host.malformedDeckSummaries = false;
      connector.openGate = Completer<void>();
      await tester.tap(retry);
      await settle(tester, rounds: 4);
      expect(connector.opens, 2, reason: '重试的握手已发出、停在闸上');

      // 握手途中：主机换回旧代，探测过期后再进首页重探 → 判成代对不上。
      connector.generations['host-1'] = SrsRemoteHostGeneration.v1Only;
      connector.clock = connector.clock.add(kSrsPairedProbeTtl);
      await reopen(tester, shown);
      expect(
        pairedHeaderText(t.srs_remote_review_host_upgrade_required),
        findsOneWidget,
      );

      // 握手这才完成：结果作废，主机仍只显示升级提示。
      final int opsBefore = host.ops.length;
      connector.openGate!.complete();
      await settle(tester);
      expect(
        pairedHeaderText(t.srs_remote_review_host_upgrade_required),
        findsOneWidget,
      );
      expect(pairedHeaderText(t.srs_home_deck_cards(n: 2)), findsNothing);
      expect(retry, findsNothing, reason: '作废的加载不落成可重试的错误态');
      expect(
        host.ops.skip(opsBefore).where((String o) => o != 'hello'),
        isEmpty,
        reason: '作废的会话不读牌组',
      );
      expect(connector.homeCache, isNot(contains('host-1')), reason: '不落盘');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('远程复习页：主机回包不合契约是可重试的错误态，主机恢复后点重试接着复习', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬', '猫']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rpe_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final SrsRemoteHostClient client = host.client();
      final SrsRemoteMediaStore media = SrsRemoteMediaStore(dir, client);
      final SrsRemoteStore remote = (await tester.runAsync(
        () => SrsRemoteStore.connect(
          client,
          engine: FfiFsrsEngine.create(),
          prefetchMedia: media.prefetch,
        ),
      ))!;
      final AppModel app = AppModel(testPlatformServices())
        ..shortcutRegistry.loadDefaults(TargetPlatform.windows);
      await ensureMemoryPrefs(app, tester: tester);
      final List<SrsCardFace> faces = <SrsCardFace>[];
      host.malformed['studyState'] = <String, Object?>{'result': 7};
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ...srsTestDonationOverrides,
            srsCardFaceBuilderProvider.overrideWithValue((
              BuildContext context,
              SrsCardFace face,
            ) {
              faces.add(face);
              return SrsPlainCardFace(face: face);
            }),
          ],
          child: TranslationProvider(
            child: withShortcutScope(
              MaterialApp(
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: SrsRemoteCollectionScope(
                  store: remote,
                  media: media,
                  child: SrsReviewPage(
                    deckId: remote.defaultDeckId,
                    deckName: 'Default',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final Finder retry = find.byKey(
        const ValueKey<String>('srs-review-load-retry'),
      );
      expect(retry, findsOneWidget, reason: '统一错误态带重试');
      expect(find.text(t.srs_remote_review_error_bad_response), findsOneWidget);
      expect(find.textContaining('TypeError'), findsNothing);

      host.malformed.clear();
      await tester.tap(retry);
      await settle(tester);
      expect(retry, findsNothing);
      expect(faces, isNotEmpty, reason: '主机恢复后重试出卡');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('主机的 RWKV 没就绪：远程复习页显示主机的状态与错误，重试转给主机；主机就绪后自己重排出卡', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final SrsTestClock clock = SrsTestClock();
      final _HostRwkv rwkv = _HostRwkv()
        ..now = SrsRwkvStatus(
          SrsRwkvPhase.failed,
          error: StateError('weights unreachable'),
        );
      // 主机上只有一张复习卡（两天前毕业），默认牌组按 RWKV 排：主机的 RWKV 没就绪时它不出。
      final _Host host = (await tester.runAsync(() async {
        final _Host h = await _openHost(<String>['犬'], clock: clock);
        final String card = (await h.store.nextCard(h.store.defaultDeckId))!;
        await h.store.answer(card, 4);
        clock.advance(const Duration(days: 2));
        h.store.rwkv = rwkv;
        return h;
      }))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rpk_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final SrsRemoteHostClient client = host.client();
      final SrsRemoteMediaStore media = SrsRemoteMediaStore(dir, client);
      final SrsRemoteStore remote = (await tester.runAsync(
        () => SrsRemoteStore.connect(
          client,
          engine: FfiFsrsEngine.create(),
          prefetchMedia: media.prefetch,
        ),
      ))!;
      final AppModel app = AppModel(testPlatformServices())
        ..shortcutRegistry.loadDefaults(TargetPlatform.windows);
      await ensureMemoryPrefs(app, tester: tester);
      final List<SrsCardFace> faces = <SrsCardFace>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ...srsTestDonationOverrides,
            srsCardFaceBuilderProvider.overrideWithValue((
              BuildContext context,
              SrsCardFace face,
            ) {
              // 卡面占位（还没有卡）的 id 是空串：只记真正上屏的卡。
              if (face.cardId.isNotEmpty) faces.add(face);
              return SrsPlainCardFace(face: face);
            }),
          ],
          child: TranslationProvider(
            child: withShortcutScope(
              MaterialApp(
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: SrsRemoteCollectionScope(
                  store: remote,
                  media: media,
                  child: SrsReviewPage(
                    deckId: remote.defaultDeckId,
                    deckName: 'Default',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final Finder pending = find.byKey(
        const ValueKey<String>('srs-review-rwkv-pending'),
      );
      final Finder retry = find.byKey(
        const ValueKey<String>('srs-review-rwkv-retry'),
      );
      expect(pending, findsOneWidget, reason: '等主机的 RWKV，不按 FSRS-7 的到期日出');
      expect(faces, isEmpty);
      expect(find.textContaining('weights unreachable'), findsOneWidget);
      expect(retry, findsOneWidget, reason: '主机出错时给重试');

      await tester.tap(retry);
      await settle(tester, rounds: 6);
      expect(rwkv.starts, <bool>[true], reason: '重试转给主机，不受失败后的重试间隔限制');

      // 主机就绪：没有任何写入推进修订号，客户端靠自己的定时握手发现，复习页随即重排。
      rwkv.now = const SrsRwkvStatus(SrsRwkvPhase.ready);
      await tester.pump(SrsRemoteRwkvStatus.pollEvery);
      // 握手与重排是真异步（主机的库），耗时随机器负载：按轮推进到卡上屏，到不了由下面的断言报红。
      final Stopwatch waited = Stopwatch()..start();
      while (faces.isEmpty && waited.elapsed < const Duration(seconds: 30)) {
        await settle(tester, rounds: 2);
      }
      // 卡上屏后「等 RWKV」的占位还要走完切换动效才离开树。
      await settle(tester);
      expect(pending, findsNothing);
      expect(faces, isNotEmpty, reason: '主机就绪后出卡');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('远程修改历史页：主机回包不合契约是可重试的错误态（不停在转圈），主机恢复后点重试出历史', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rhe_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final String noteId = (await tester.runAsync(
        () => host.store.noteIdsOfType(host.store.lapisNoteTypeId, limit: 1),
      ))!.single;
      final SrsRemoteHostClient client = host.client();
      final SrsRemoteMediaStore media = SrsRemoteMediaStore(dir, client);
      final SrsRemoteStore remote = (await tester.runAsync(
        () => SrsRemoteStore.connect(
          client,
          engine: FfiFsrsEngine.create(),
          prefetchMedia: media.prefetch,
        ),
      ))!;
      final AppModel app = AppModel(testPlatformServices());
      await ensureMemoryPrefs(app, tester: tester);
      host.malformed['editHistory'] = <String, Object?>{'result': 7};
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ...srsTestDonationOverrides,
          ],
          child: TranslationProvider(
            child: withShortcutScope(
              MaterialApp(
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: SrsRemoteCollectionScope(
                  store: remote,
                  media: media,
                  child: SrsEditHistoryPage(noteId: noteId),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final Finder retry = find.byKey(
        const ValueKey<String>('srs-edit-history-load-retry'),
      );
      expect(retry, findsOneWidget, reason: '加载失败落成可重试的错误态，不是一直转圈');
      expect(find.text(t.srs_remote_review_error_bad_response), findsOneWidget);
      expect(find.textContaining('SrsRemoteWireError'), findsNothing);
      expect(find.byKey(const ValueKey<String>('srs-history-0')), findsNothing);

      host.malformed.clear();
      await tester.tap(retry);
      await settle(tester);
      expect(retry, findsNothing);
      expect(
        find.byKey(const ValueKey<String>('srs-history-0')),
        findsOneWidget,
        reason: '主机恢复后重试读出主机库上的修改历史',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('主机有几份复习库又没有本机这份：问用户选；取消后组头提示去选，点组头再问', (
      WidgetTester tester,
    ) async {
      final _Host host = (await tester.runAsync(
        () => _openHost(<String>['犬']),
      ))!;
      addTearDown(() => tester.runAsync(host.db.close));
      final (FushiDatabase localDb, SrsDbStore local) = (await tester.runAsync(
        () => openSrsTestStore(deviceId: 'local'),
      ))!;
      addTearDown(() => tester.runAsync(localDb.close));
      final Directory dir = Directory.systemTemp.createTempSync('srs_rd_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final AppModel app = SrsTestAppModel();
      final _ChoosingConnector connector = _ChoosingConnector(app, host, dir);
      await _pumpHome(
        tester,
        app: app,
        local: local,
        overrides: <Override>[
          srsRemoteHostConnectorProvider.overrideWithValue(connector),
        ],
      );
      await settle(tester);

      expect(
        find.text(t.srs_remote_review_choose_profile_hint),
        findsOneWidget,
      );
      expect(find.text('Japanese'), findsOneWidget);
      Navigator.of(tester.element(find.text('Japanese'))).pop();
      await settle(tester);
      expect(connector.chosen, <String?>[null]);
      final Finder header = find.byKey(
        const ValueKey<String>('srs-paired-header-host-1'),
      );
      expect(
        find.descendant(
          of: header,
          matching: find.textContaining(t.srs_remote_review_choose_profile),
        ),
        findsOneWidget,
        reason: '取消后组头提示去选复习库',
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('srs-paired-retry-host-1')),
      );
      await settle(tester);
      await tester.tap(find.text('Chinese'));
      await settle(tester);
      expect(connector.chosen, <String?>[null, 'zh']);
      expect(
        find.byKey(const ValueKey<String>('srs-paired-menu-host-1')),
        findsOneWidget,
        reason: '选好后连上主机（组头出主机菜单）',
      );
      expect(
        find.descendant(
          of: header,
          matching: find.textContaining(t.srs_remote_review_choose_profile),
        ),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('没有可用主机：首页不出「已配对设备」分区', (WidgetTester tester) async {
      final (FushiDatabase localDb, SrsDbStore local) = (await tester.runAsync(
        () => openSrsTestStore(deviceId: 'local'),
      ))!;
      addTearDown(() => tester.runAsync(localDb.close));
      // 测试用的 AppModel 没开 app 库：默认连接器找不到主机。
      await _pumpHome(tester, app: SrsTestAppModel(), local: local);
      await settle(tester);
      expect(
        find.byKey(ValueKey<String>('srs-deck-${local.defaultDeckId}')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-home-paired')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
