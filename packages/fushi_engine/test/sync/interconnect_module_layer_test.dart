/// 统一互联模块层（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §3.5，拍板
/// design-imusic-q0 选 a）的验收：
///
/// 1. 六个迁进模块层的功能（漫画 OCR 任务、通用任务、代下载、BT 引擎、订阅、助手）全接上时，
///    `/api/capabilities` 与迁移前**逐字节相同**（[_kLegacyCapabilitiesJson] 是迁移前的服务器在同样
///    装配下吐出的原文）；
/// 2. 都没接时键不出现、前缀仍被模块占住回 404（不掉进 WebDAV 文件树）；
/// 3. 模块前缀 / 能力键冲突、模块内路由遮蔽在构造时就报错；同有同无的能力键一次求值；
/// 4. 统一流票：签发 → Range 取流 → 释放即作废；签发凭据吊销即作废（BUG-4393）；视频票不能走统一
///    取流路径，音乐票也不能拿去取视频。
/// 5. 判门（架构重构 A2）：顺序只有一种、拒绝回包只有一种、「装没装 / 要不要 TLS」每个功能只声明一遍
///    （`InterconnectFeature`），handler 收到的请求里没有凭据头、收到的功能对象恒非空。
/// 6. 棘轮（文件末尾的几条「守卫」）：端点表之外还没收口的东西——handler 里的二级路径分发，以及跟着它
///    留在 handler 里的「子资源这台 host 不支持」——逐项列名、只减不增；门与功能声明逐条快照。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/media/torrent/remote_torrent_wire.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/fushi_manga_ocr_host.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

const String _token = 'module-layer-token';
const String _peerToken = 'peer-token-1';

/// 迁移前（815279ce19，即 develop d095b87a48 + 设计稿）的服务器在 [_startFull] 同样装配下 `/api/capabilities` 的原文，
/// 加上之后新增、与模块层无关的能力位（`liveLibrary.onlineItems`，在线源条目同步 1037455d2a；
/// `liveLibrary.videoSidecarAudio`，远端外挂音轨 1f681d0624 / BUG-5509；`liveLibrary.progressOnly`，
/// host 替 client 记进度，外部 PR #4665；`liveLibrary.progressOnlyMangaChapters`，在线源漫画章状态的
/// progress-only 记录，外部 PR #4666）。
/// `liveLibrary.audiobookPartialPackage`：有声书增量包，只传对方没有的文件（PR #5992）。
/// `downloads.conditionalRestore`：支持按写入凭据条件撤销的下载 host（#5159）。
/// `torrentEngine.features`：测试桩只给 supported、不给能力，能力单层化后「未知」
/// 按全套宣告（真实 host 引擎未起时本来就宣告全套 + 两个 null 位，wire 不变）。
/// `torrentEngine.leaseOwnerByPeer`：租约按 peerId 认主、点名查询分清「没有」与「有、但不归
/// 你」（BUG-5589 / PR #5266），由 BT 引擎模块的路由层宣告，只增不改。
const String _kLegacyCapabilitiesJson =
    '{"srsChangesV1":true,"srsRebuildV1":true,"mangaOcr":{"supported":false,"modelsReady":fal'
    'se},"jobs":{"kinds":[]},"downloads":{"supported":true,"backend":"emb'
    'edded","kinds":["video"],"deleteFilesParam":true,"conditionalRestore":true},'
    '"torrentEngine":{"'
    'supported":true,"backend":"embedded","features":["bulkPriority","det'
    'ail","metainfo","pause","pausedMetainfo","removal","trackers"],"pauseControlAvai'
    'lable":null,"detailAvailable":null,"allowedRoots":[],"leaseOwnerByPeer":true},"subscriptions'
    '":{"supported":true,"providers":["nyaa"]},"assistant":{"available":t'
    'rue},"lookup":{"dictionary":false,"history":false},"mining":false,"g'
    'ameStream":false,"hostUpdate":false,"webdav":{"treeListingLevels":2}'
    ',"liveLibrary":{"dictionaries":false,"books":false,"audio":false,"lo'
    'calAudioContentIdV2":false,"videos":false,"manga":false,"videoMetada'
    'ta":false,"tags":false,"pdfBooks":false,"mediaLinks":false,"onlineItems":false,"streamVi'
    'deos":false,"deletionTombstones":false,"videoDeletion":false,"videoT'
    'ranscode":false,"videoSubtitleDefault":false,"videoSubtitleDefaultEp'
    'isode":false,"videoSubtitleClear":false,"videoSidecarSubtitles":fals'
    'e,"videoSidecarAudio":false,"discShareV1":false,"videoClipExport":false,"videoClipAudioDiscTit'
    'le":false,"videoClipAudioDiscTitleAngle":false,"videoClipAudioDiscTi'
    'tleDvd":false,"videoClipAudioDiscTitleDvdAngle":false,"videoSubtitle'
    'Backfill":false,"videoGraphicSubtitleTrack":false,"videoMetadataOrde'
    'ring":false,"serviceConfig":false,"sourceShare":false,"pluginRelay":'
    'false,"profileTransfer":false,"bookFinishMarks":false,"videoArchiveMarks":false,"progressOnly":false,"progressOnlyMangaChapters":false,"noticeStates":false,"videoMetadataByKeys":false,"audiobookPartialPackage":false,"opaqueItemAddress":false,"dictionaryEditions":false},"tls":{"enabled":false},"pairing":{"v'
    '2":true}}';

class _OcrService implements MangaOcrService {
  @override
  bool get isSupportedPlatform => false;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _DownloadHost implements HostDownloadHost {
  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': true,
    'backend': 'embedded',
    'kinds': <String>['video'],
  };

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _SubscriptionHost implements HostSubscriptionHost {
  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': true,
    'providers': <String>['nyaa'],
  };

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _TorrentEngine implements HostTorrentEngine {
  @override
  Future<TorrentEngineCapability> capability() async =>
      const TorrentEngineCapability(supported: true, backend: 'embedded');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Assistant implements HostAssistantProvider {
  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'available': true,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// 测试用模块：提供一种流（音乐曲目），id → 临时目录里的文件。
class _StreamModule extends InterconnectHostModule {
  _StreamModule(this.files);

  final Map<String, File> files;
  final String prefix = '/api/test-module';

  @override
  String get name => 'testModule';

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability('testModule', () => <String, Object?>{'v': 1}),
  ];

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute<InterconnectCaller>(
      InterconnectPath.subtree(prefix),
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
  ) async => shelf.Response.ok(
    jsonEncode(<String, Object?>{
      'path': request.path,
      'pairedPeer': await caller.asPairedPeer() != null,
      'hasFingerprint': caller.credentialFingerprint.isNotEmpty,
    }),
  );

  @override
  Map<LibraryMediaStreamKind, LibraryMediaResolver> get streamResolvers =>
      <LibraryMediaStreamKind, LibraryMediaResolver>{
        LibraryMediaStreamKind.musicTrack: (LibraryMediaRequest r) async {
          final File? f = files[r.id];
          return f == null ? null : LibraryMediaFile(f);
        },
      };
}

class _PrefixModule extends InterconnectHostModule {
  _PrefixModule(this.name, List<String> prefixes)
    : routes = <InterconnectRoute<Object?>>[
        for (final String prefix in prefixes)
          InterconnectRoute<InterconnectCaller>(
            InterconnectPath.subtree(prefix),
            gate: InterconnectGate.credential(),
            handler: (InterconnectRequest _, InterconnectCaller _) async =>
                shelf.Response.ok(''),
          ),
      ];

  @override
  final String name;

  @override
  final List<InterconnectRoute<Object?>> routes;
}

/// 任意路由 / 能力位的测试模块。
class _DeclaredModule extends InterconnectHostModule {
  _DeclaredModule(
    this.name, {
    this.routes = const <InterconnectRoute<Object?>>[],
    this.capabilities = const <InterconnectCapability>[],
  });

  @override
  final String name;

  @override
  final List<InterconnectRoute<Object?>> routes;

  @override
  final List<InterconnectCapability> capabilities;
}

/// 一条回固定正文的路由；[gate] 缺省是普通 Basic。
InterconnectRoute<Object?> _ok(
  InterconnectPath path, {
  Set<String>? methods,
  InterconnectGate<Object?>? gate,
  String body = '',
}) => InterconnectRoute<Object?>(
  path,
  methods: methods,
  gate: gate ?? InterconnectGate.credential(),
  handler: (InterconnectRequest _, Object? _) async => shelf.Response.ok(body),
);

/// 判门单测用的假 host：Authorization 头原样就是口令，`shared` / `legacy` / `peer` / `owner` 四种有效
/// （`legacy` = `legacy-` 行 token：是一台认得出的设备，但不到已配对设备信任级），外加 `extension` =
/// 签给浏览器扩展的凭据（只到扩展自己的端点）。
class _FakeAuthority implements InterconnectGateAuthority {
  _FakeAuthority({required this.tlsEnabled});

  @override
  final bool tlsEnabled;

  final LibraryMediaStreams _streams = LibraryMediaStreams(
    now: DateTime.now,
    libraryConnection: () => null,
  );

  @override
  Future<InterconnectCaller?> authenticate(shelf.Request request) async {
    final String? password = request.headers['authorization'];
    if (!const <String>{
      'shared',
      'legacy',
      'peer',
      'owner',
      'extension',
    }.contains(password)) {
      return null;
    }
    return InterconnectCaller(
      credentialFingerprint: 'fp-$password',
      password: password!,
      sharedCredential: password == 'shared',
      scope: password == 'extension'
          ? InterconnectCredentialScope.browserExtension
          : InterconnectCredentialScope.full,
      // 已配对设备的稳定身份是配对记录的 peerId，与口令（及其指纹）无关。
      pairedPeerIdentity: () async =>
          password == 'peer' || password == 'owner' ? 'id-$password' : null,
    );
  }

  @override
  InterconnectRequest request(shelf.Request raw, String path) =>
      InterconnectRequest(
        raw: raw,
        path: path,
        hostId: null,
        streams: _streams,
      );
}

bool _always(String _) => true;

String _basic(String password) =>
    'Basic ${base64Encode(utf8.encode('hibiki:$password'))}';

Future<({int status, String body, Map<String, String> headers})> _send(
  FushiSyncServer server,
  String method,
  String pathAndQuery, {
  String? password = _token,
  Object? json,
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$pathAndQuery'),
    );
    if (password != null) req.headers.set('authorization', _basic(password));
    headers.forEach(req.headers.set);
    if (json != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(json));
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = <int>[
      for (final List<int> chunk in await res.toList()) ...chunk,
    ];
    final String body = utf8.decode(bytes, allowMalformed: true);
    final Map<String, String> out = <String, String>{};
    res.headers.forEach((String k, List<String> v) => out[k] = v.join(','));
    return (status: res.statusCode, body: body, headers: out);
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('interconnect_module_layer_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Map<String, String> peerCredentials = <String, String>{};

  Future<FushiSyncServer> start({
    bool full = false,
    List<InterconnectHostModule> modules = const <InterconnectHostModule>[],
  }) async {
    peerCredentials = <String, String>{'peer-1': _peerToken};
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token,
      mangaOcrJobs: full
          ? MangaOcrHostJobManager(
              service: _OcrService(),
              jobRoot: Directory('${tmp.path}/ocr'),
            )
          : null,
      hostJobs: full
          ? HostJobManager(
              jobRoot: Directory('${tmp.path}/jobs'),
              runners: const [],
            )
          : null,
      downloads: full ? _DownloadHost() : null,
      torrentEngine: full ? _TorrentEngine() : null,
      subscriptions: full ? _SubscriptionHost() : null,
      assistant: full ? _Assistant() : null,
      modules: modules,
      // 钩子在构造时定死：吊销用例改 [peerCredentials]，这里每次现读。
      pairedPeerCredentialsProvider: () async => peerCredentials,
    );
    await server.start();
    addTearDown(server.stop);
    return server;
  }

  test('六个功能全接：能力 JSON 与迁移前逐字节相同', () async {
    final FushiSyncServer server = await start(full: true);
    final res = await _send(server, 'GET', '/api/capabilities');
    expect(res.status, 200);
    expect(res.body, _kLegacyCapabilitiesJson);
  });

  test('都没接：键不出现，前缀仍归模块回 404（不落进 WebDAV）', () async {
    final FushiSyncServer server = await start();
    final res = await _send(server, 'GET', '/api/capabilities');
    final Map<String, dynamic> caps =
        jsonDecode(res.body) as Map<String, dynamic>;
    for (final String key in <String>[
      'mangaOcr',
      'jobs',
      'downloads',
      'torrentEngine',
      'subscriptions',
      'assistant',
    ]) {
      expect(caps.containsKey(key), isFalse, reason: key);
    }
    // 「没接」一律由表回统一的判门拒绝（功能声明取不到功能对象），handler 不自己回。音乐库由服务器无条件
    // 登记：没给 host 时照样占住前缀（PUT 不再落进 WebDAV 树回 201）。
    final Map<String, String> offBodies = <String, String>{
      for (final String path in const <String>[
        '/api/ocr/job',
        '/api/jobs',
        '/api/jobs/x',
        '/api/downloads',
        '/api/subscriptions',
        '/api/assistant',
        '/api/assistant/history',
        '/api/library/music',
        '/api/library/music/tracks',
        '/api/torrent-engine/torrents',
      ])
        path: InterconnectDenial.notAvailable.body,
    };
    for (final MapEntry<String, String> e in offBodies.entries) {
      for (final String method in <String>['GET', 'PUT']) {
        final r = await _send(server, method, e.key);
        expect(r.status, 404, reason: '$method ${e.key}');
        expect(r.body, e.value, reason: '$method ${e.key}');
      }
    }
    expect(Directory('${tmp.path}/sync-data/api').existsSync(), isFalse);
  });

  test('BT 引擎：共享 token 403，已配对设备放行到 handler', () async {
    final FushiSyncServer server = await start(full: true);
    final shared = await _send(server, 'GET', '/api/torrent-engine/torrents');
    expect(shared.status, 403);
    expect(shared.body, InterconnectDenial.pairedPeerRequired.body);
  });

  test('新模块：经 modules 注册即分发、拼能力位，请求带上身份', () async {
    final FushiSyncServer server = await start(
      modules: <InterconnectHostModule>[_StreamModule(<String, File>{})],
    );
    final caps =
        jsonDecode((await _send(server, 'GET', '/api/capabilities')).body)
            as Map<String, dynamic>;
    expect(caps['testModule'], <String, Object?>{'v': 1});
    final shared = await _send(server, 'GET', '/api/test-module/a/b');
    expect(jsonDecode(shared.body), <String, Object?>{
      'path': '/api/test-module/a/b',
      'pairedPeer': false,
      'hasFingerprint': true,
    });
    final peer = await _send(
      server,
      'GET',
      '/api/test-module',
      password: _peerToken,
    );
    expect((jsonDecode(peer.body) as Map<String, dynamic>)['pairedPeer'], true);
    final anon = await _send(server, 'GET', '/api/test-module', password: null);
    expect(anon.status, 401, reason: '模块路由一律要 Basic');
  });

  group('模块表构造即查冲突', () {
    test('前缀相同 / 互为前缀 / 与内置模块冲突都报错', () {
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _PrefixModule('a', <String>['/api/x']),
          _PrefixModule('b', <String>['/api/x/y']),
        ]),
        throwsArgumentError,
      );
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _PrefixModule('a', <String>['/api/x']),
          _PrefixModule('a', <String>['/api/y']),
        ]),
        throwsArgumentError,
      );
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _PrefixModule('a', <String>['/api/x/']),
        ]),
        throwsArgumentError,
      );
      expect(
        () => partialSyncServer(
          syncDataDir: tmp.path,
          port: 0,
          token: _token,
          modules: <InterconnectHostModule>[
            _PrefixModule('rogue', <String>['/api/jobs']),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('/api/xy 不归 /api/x', () {
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _PrefixModule('a', <String>['/api/x']),
        ],
      );
      expect(table.lookup('/api/x', 'GET'), isA<InterconnectRouteHit>());
      expect(table.lookup('/api/x/1', 'GET'), isA<InterconnectRouteHit>());
      expect(table.lookup('/api/xy', 'GET'), isA<InterconnectRouteMiss>());
    });

    test('精确路径 / under / where 的跨模块冲突', () {
      InterconnectModuleTable two(InterconnectPath a, InterconnectPath b) =>
          InterconnectModuleTable(<InterconnectHostModule>[
            _DeclaredModule('a', routes: <InterconnectRoute<Object?>>[_ok(a)]),
            _DeclaredModule('b', routes: <InterconnectRoute<Object?>>[_ok(b)]),
          ]);
      expect(
        () => two(
          const InterconnectPath.exact('/api/m'),
          const InterconnectPath.exact('/api/m'),
        ),
        throwsArgumentError,
      );
      expect(
        () => two(
          const InterconnectPath.exact('/api/x/y'),
          const InterconnectPath.subtree('/api/x'),
        ),
        throwsArgumentError,
      );
      expect(
        () => two(
          const InterconnectPath.under('/api/x/'),
          const InterconnectPath.where('/api/x/y', _always),
        ),
        throwsArgumentError,
      );
      // 互不相交的不报：一条精确路径是另一条的「前缀」、under 不含前缀本身。
      two(
        const InterconnectPath.exact('/api/m'),
        const InterconnectPath.exact('/api/m/targets'),
      );
      two(
        const InterconnectPath.under('/api/v/'),
        const InterconnectPath.exact('/api/v'),
      );
      // 同一模块里可以先窄后宽（免 Basic 的子路径 + 整棵子树）。
      InterconnectModuleTable(<InterconnectHostModule>[
        _DeclaredModule(
          'a',
          routes: <InterconnectRoute<Object?>>[
            _ok(
              const InterconnectPath.exact('/api/a/s'),
              methods: <String>{'GET'},
            ),
            _ok(const InterconnectPath.subtree('/api/a')),
          ],
        ),
      ]);
    });

    test('路由的方法集：非空、大写；路径命中而方法不受理是单独一态（405）', () {
      expect(
        () => _ok(const InterconnectPath.exact('/api/a'), methods: <String>{}),
        throwsArgumentError,
      );
      expect(
        () => _ok(
          const InterconnectPath.exact('/api/a'),
          methods: <String>{'get'},
        ),
        throwsArgumentError,
      );
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'a',
            routes: <InterconnectRoute<Object?>>[
              _ok(
                const InterconnectPath.exact('/api/a'),
                methods: <String>{'POST'},
              ),
            ],
          ),
        ],
      );
      expect(table.lookup('/api/a', 'POST'), isA<InterconnectRouteHit>());
      expect(
        table.lookup('/api/a', 'GET'),
        isA<InterconnectRouteMethodNotAllowed>(),
      );
      expect(table.lookup('/api/b', 'GET'), isA<InterconnectRouteMiss>());
    });

    test('模块内遮蔽：一条路由声明的每个方法都必须到得了', () {
      InterconnectModuleTable build(List<InterconnectRoute<Object?>> routes) =>
          InterconnectModuleTable(<InterconnectHostModule>[
            _DeclaredModule('m', routes: routes),
          ]);
      final InterconnectGate<Object?> ticket = InterconnectGate.ticket<String>(
        '测试票',
        (InterconnectRequest _) => 'ok',
      );
      const Set<String> get = <String>{'GET'};

      // 宽的写在了窄的前面：免 Basic 的取流子路径永远到不了（会悄悄变成要 Basic）。
      for (final InterconnectPath narrow in const <InterconnectPath>[
        InterconnectPath.exact('/api/v/1/stream'),
        InterconnectPath.subtree('/api/v/1'),
        InterconnectPath.under('/api/v/1/'),
        InterconnectPath.where('/api/v', _always),
      ]) {
        for (final InterconnectPath wide in const <InterconnectPath>[
          InterconnectPath.subtree('/api/v'),
          InterconnectPath.under('/api/v/'),
        ]) {
          // under('/api/v/') 不含 `/api/v` 本身，盖不住以它为根的 where。
          final bool shadowed =
              !(wide is InterconnectUnderPath &&
                  narrow is InterconnectWherePath);
          final List<InterconnectRoute<Object?>> routes =
              <InterconnectRoute<Object?>>[
                _ok(wide),
                _ok(narrow, methods: get, gate: ticket),
              ];
          expect(
            () => build(routes),
            shadowed ? throwsArgumentError : returnsNormally,
            reason: '$wide 在 $narrow 之前',
          );
          expect(
            () => build(routes.reversed.toList()),
            returnsNormally,
            reason: '先窄后宽合法：$narrow 在 $wide 之前',
          );
        }
      }

      // 原盘那种写法：同一路径模式，前一条只收 GET（免 Basic），后一条不限方法兜底——合法；反过来不行。
      final List<InterconnectRoute<Object?>> disc =
          <InterconnectRoute<Object?>>[
            _ok(
              const InterconnectPath.under('/api/d/'),
              methods: get,
              gate: ticket,
            ),
            _ok(const InterconnectPath.under('/api/d/')),
          ];
      expect(() => build(disc), returnsNormally);
      expect(() => build(disc.reversed.toList()), throwsArgumentError);

      // 方法集只要有一个被前面盖住就算（那个方法在后一条上是死的）；不相交则各收各的。
      expect(
        () => build(<InterconnectRoute<Object?>>[
          _ok(const InterconnectPath.subtree('/api/s'), methods: get),
          _ok(
            const InterconnectPath.exact('/api/s/x'),
            methods: <String>{'GET', 'HEAD'},
            gate: ticket,
          ),
        ]),
        throwsArgumentError,
      );
      expect(
        () => build(<InterconnectRoute<Object?>>[
          _ok(const InterconnectPath.subtree('/api/s'), methods: get),
          _ok(
            const InterconnectPath.exact('/api/s/x'),
            methods: <String>{'POST'},
          ),
        ]),
        returnsNormally,
      );
      // 同一条路由写了两遍。
      expect(
        () => build(<InterconnectRoute<Object?>>[
          _ok(const InterconnectPath.exact('/api/e'), methods: get),
          _ok(const InterconnectPath.exact('/api/e'), methods: get),
        ]),
        throwsArgumentError,
      );
      // where 的谓词不透明：只认「同一棵子树、同一个谓词」。
      expect(
        () => build(<InterconnectRoute<Object?>>[
          _ok(const InterconnectPath.where('/api/w', _always), methods: get),
          _ok(const InterconnectPath.where('/api/w', _always), methods: get),
        ]),
        throwsArgumentError,
      );
      expect(
        () => build(<InterconnectRoute<Object?>>[
          _ok(const InterconnectPath.where('/api/w', _always), methods: get),
          _ok(const InterconnectPath.subtree('/api/w')),
        ]),
        returnsNormally,
      );
    });

    test('同有同无的能力键：一项声明只求值一次，写进每个键', () async {
      const InterconnectCapabilityGroup g = InterconnectCapabilityGroup(
        'grp',
        <String>['x', 'y'],
      );
      int topCalls = 0;
      int memberCalls = 0;
      bool on = true;
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'pair',
            capabilities: <InterconnectCapability>[
              InterconnectCapability.keys(const <String>['v2', 'v1'], () {
                topCalls++;
                return on ? true : null;
              }),
              InterconnectCapability.members(g, const <String>['y', 'x'], () {
                memberCalls++;
                return on;
              }),
            ],
          ),
        ],
      );
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: false)),
        '{"v2":true,"v1":true,"grp":{"x":true,"y":true}}',
      );
      expect((topCalls, memberCalls), (1, 1));
      on = false;
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: false)),
        '{"grp":{"x":false,"y":false}}',
        reason: '两个顶层键一起缺',
      );
      expect((topCalls, memberCalls), (2, 2));

      expect(
        () => InterconnectCapability.keys(const <String>[], () => true),
        throwsArgumentError,
      );
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _DeclaredModule(
            'dup',
            capabilities: <InterconnectCapability>[
              InterconnectCapability.keys(const <String>['a', 'a'], () => 1),
            ],
          ),
        ]),
        throwsArgumentError,
        reason: '一项里的键也不得重复',
      );
    });

    test('能力文档在同一个同步段里求值：异步能力位不把前后两项隔成两个时刻', () async {
      bool on = true;
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'm',
            capabilities: <InterconnectCapability>[
              InterconnectCapability('before', () => on),
              InterconnectCapability('slow', () async {
                await Future<void>.delayed(Duration.zero);
                // 求值途中 host 状态变了（如用户关掉了复习模块）。
                on = false;
                return true;
              }),
              InterconnectCapability('after', () => on),
            ],
          ),
        ],
      );
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: false)),
        '{"before":true,"slow":true,"after":true}',
      );
    });

    test('能力分组：成员须声明、恰好一个提供者；分组按成员序、落在第一个提供者处', () async {
      const InterconnectCapabilityGroup g = InterconnectCapabilityGroup(
        'grp',
        <String>['x', 'y'],
      );
      InterconnectCapability member(String key, Object? v) =>
          InterconnectCapability.member(g, key, () => v);
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _DeclaredModule(
            'a',
            capabilities: <InterconnectCapability>[member('x', true)],
          ),
        ]),
        throwsArgumentError,
        reason: 'y 没人提供',
      );
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _DeclaredModule(
            'a',
            capabilities: <InterconnectCapability>[
              member('x', true),
              member('y', true),
              member('z', true),
            ],
          ),
        ]),
        throwsArgumentError,
        reason: 'z 不是成员',
      );
      expect(
        () => InterconnectModuleTable(<InterconnectHostModule>[
          _DeclaredModule(
            'a',
            capabilities: <InterconnectCapability>[
              member('x', true),
              member('y', true),
            ],
          ),
          _DeclaredModule(
            'b',
            capabilities: <InterconnectCapability>[member('x', false)],
          ),
        ]),
        throwsArgumentError,
        reason: 'x 重复提供',
      );
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'top',
            capabilities: <InterconnectCapability>[
              InterconnectCapability('first', () => 1),
              InterconnectCapability('absent', () => null),
            ],
          ),
          _DeclaredModule(
            'b',
            capabilities: <InterconnectCapability>[member('y', false)],
          ),
          _DeclaredModule(
            'c',
            capabilities: <InterconnectCapability>[
              InterconnectCapability('last', () async => true),
              member('x', true),
            ],
          ),
        ],
      );
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: false)),
        '{"first":1,"grp":{"x":true,"y":false},"last":true}',
      );
    });
  });

  group('判门', () {
    /// 经表受理一条请求，回 `状态码 正文`。
    Future<String> serve(
      InterconnectModuleTable table,
      String method,
      String path, {
      String? credential,
      bool tls = true,
    }) async {
      final shelf.Response? res = await table.serve(
        shelf.Request(
          method,
          Uri.parse('http://host$path'),
          headers: <String, String>{'authorization': ?credential},
        ),
        Uri.parse(path).path,
        _FakeAuthority(tlsEnabled: tls),
      );
      return res == null
          ? 'miss'
          : '${res.statusCode} ${await res.readAsString()}';
    }

    String denied(InterconnectDenial d) => '${d.httpStatus} ${d.body}';

    test('顺序固定：认人 → 功能在不在 → TLS → 已配对设备 → 我的设备，过了才进 handler', () async {
      bool available = false;
      final List<String> seen = <String>[];
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'gated',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute.on<InterconnectOwnerCaller, String>(
                const InterconnectPath.exact('/api/g'),
                methods: const <String>{'GET'},
                feature: InterconnectFeature<String>('g', () {
                  seen.add('resolve');
                  return available ? 'the-host' : null;
                }, tlsRequired: true),
                gate: InterconnectGate.ownerDevice(
                  isOwner: (String token) async {
                    seen.add('isOwner($token)');
                    return token == 'owner';
                  },
                ),
                handler:
                    (
                      InterconnectRequest r,
                      InterconnectOwnerCaller caller,
                      String host,
                    ) async => shelf.Response.ok(
                      '${caller.peerToken} ${caller.peerIdentity} $host',
                    ),
              ),
            ],
          ),
        ],
      );
      // 每一步都把后面的门全弄成「不满足」：回的必须是最靠前的那一条。
      expect(
        await serve(table, 'GET', '/api/g', tls: false),
        denied(InterconnectDenial.unauthorized),
        reason: '没认出人：功能状态一概问不出来',
      );
      expect(
        await serve(table, 'GET', '/api/g', credential: 'bad', tls: false),
        denied(InterconnectDenial.unauthorized),
      );
      expect(seen, isEmpty, reason: '没认出人：连「功能在不在」都不去取');
      expect(
        await serve(table, 'GET', '/api/g', credential: 'shared', tls: false),
        denied(InterconnectDenial.notAvailable),
      );
      available = true;
      expect(
        await serve(table, 'GET', '/api/g', credential: 'shared', tls: false),
        denied(InterconnectDenial.httpsRequired),
      );
      expect(
        await serve(table, 'GET', '/api/g', credential: 'shared'),
        denied(InterconnectDenial.pairedPeerRequired),
      );
      expect(
        seen.where((String s) => s.startsWith('isOwner')),
        isEmpty,
        reason: '前面的门没过，不问「我的设备」',
      );
      seen.clear();
      expect(
        await serve(table, 'GET', '/api/g', credential: 'peer'),
        denied(InterconnectDenial.notOwnerDevice),
      );
      expect(
        await serve(table, 'GET', '/api/g', credential: 'owner'),
        '200 owner id-owner the-host',
      );
      expect(seen, <String>[
        'resolve',
        'isOwner(peer)',
        'resolve',
        'isOwner(owner)',
      ], reason: '功能对象一次请求只取一次，取到的那一个直接交给 handler');
      // 方法不受理：先要 Basic，再 405；OPTIONS 预检不带凭据，直接 405，不进 handler。
      expect(
        await serve(table, 'POST', '/api/g'),
        denied(InterconnectDenial.unauthorized),
      );
      expect(
        await serve(table, 'POST', '/api/g', credential: 'shared'),
        denied(InterconnectDenial.methodNotAllowed),
      );
      expect(
        await serve(table, 'OPTIONS', '/api/g'),
        denied(InterconnectDenial.methodNotAllowed),
      );
      expect(await serve(table, 'GET', '/api/other'), 'miss');
    });

    test('pairedPeer：共享凭据进不了，已配对设备的凭证带口令与身份键', () async {
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'paired',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute<InterconnectPairedCaller>(
                const InterconnectPath.exact('/api/p'),
                gate: InterconnectGate.pairedPeer(),
                handler:
                    (
                      InterconnectRequest r,
                      InterconnectPairedCaller caller,
                    ) async => shelf.Response.ok(
                      '${caller.peerToken} ${caller.peerIdentity}',
                    ),
              ),
            ],
          ),
        ],
      );
      expect(
        await serve(table, 'GET', '/api/p', credential: 'shared', tls: false),
        denied(InterconnectDenial.pairedPeerRequired),
      );
      expect(
        await serve(table, 'GET', '/api/p', credential: 'legacy', tls: false),
        denied(InterconnectDenial.pairedPeerRequired),
        reason: 'legacy 行认得出是哪台设备，但不到已配对设备信任级',
      );
      expect(
        await serve(table, 'GET', '/api/p', credential: 'peer', tls: false),
        '200 peer id-peer',
      );
    });

    test('凭证分两层：「是哪台设备」每枚非共享凭据都有，「已配对设备信任级」只有专属口令有', () async {
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'layers',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute<InterconnectCaller>(
                const InterconnectPath.exact('/api/who'),
                gate: InterconnectGate.credential(),
                handler:
                    (InterconnectRequest r, InterconnectCaller caller) async =>
                        shelf.Response.ok(
                          'device=${caller.deviceToken} '
                          'paired=${await caller.asPairedPeer() != null}',
                        ),
              ),
            ],
          ),
        ],
      );
      expect(
        await serve(table, 'GET', '/api/who', credential: 'shared'),
        '200 device=null paired=false',
        reason: '共享口令多台设备共用：分不出是谁',
      );
      expect(
        await serve(table, 'GET', '/api/who', credential: 'legacy'),
        '200 device=legacy paired=false',
      );
      expect(
        await serve(table, 'GET', '/api/who', credential: 'peer'),
        '200 device=peer paired=true',
      );
    });

    test('浏览器扩展凭据：表默认拒绝，只到扩展自己的端点；不看功能在不在、方法对不对', () async {
      InterconnectRoute<Object?> route(
        InterconnectPath path, {
        Set<String>? methods,
        InterconnectGate<Object?>? gate,
        Object? feature = 'on',
      }) => InterconnectRoute.on<Object?, Object>(
        path,
        methods: methods,
        feature: InterconnectFeature<Object>('f', () => feature),
        gate: gate ?? InterconnectGate.credential(),
        handler: (InterconnectRequest _, Object? _, Object _) async =>
            shelf.Response.ok('in'),
      );
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'scope',
            routes: <InterconnectRoute<Object?>>[
              route(const InterconnectPath.exact('/api/mine')),
              route(
                const InterconnectPath.exact('/api/duplicate'),
                feature: null,
              ),
              route(
                const InterconnectPath.exact('/api/extension/status'),
                methods: const <String>{'POST'},
              ),
              // 扩展端点的邻居与一条谁都能进的新路由：没写进允许清单就进不去。
              route(const InterconnectPath.exact('/api/mine/forward')),
              route(const InterconnectPath.exact('/api/brand-new')),
              route(const InterconnectPath.exact('/api/off'), feature: null),
              route(
                const InterconnectPath.exact('/api/open'),
                gate: InterconnectGate.reachabilityProbe,
              ),
            ],
          ),
        ],
      );
      Future<String> ask(String method, String path) =>
          serve(table, method, path, credential: 'extension');
      expect(await ask('GET', '/api/mine'), '200 in');
      expect(await ask('POST', '/api/extension/status'), '200 in');
      expect(
        await ask('GET', '/api/duplicate'),
        denied(InterconnectDenial.notAvailable),
      );
      expect(
        await ask('GET', '/api/extension/status'),
        denied(InterconnectDenial.methodNotAllowed),
      );
      expect(await ask('GET', '/api/open'), '200 in', reason: '公开路由不看凭据');
      for (final String path in <String>[
        '/api/mine/forward',
        '/api/brand-new',
        '/api/off',
      ]) {
        expect(
          await ask('GET', path),
          denied(InterconnectDenial.credentialScope),
          reason: path,
        );
        expect(
          await serve(table, 'GET', path, credential: 'legacy'),
          isNot(denied(InterconnectDenial.credentialScope)),
          reason: '别的凭据不受作用域限制：$path',
        );
      }
    });

    test('票据门：校验器由表执行，handler 只收到票上的授权内容；带 Basic 也替不了票', () async {
      bool available = true;
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'ticket',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute.on<InterconnectTicket<String>, Object>(
                const InterconnectPath.exact('/api/s'),
                methods: const <String>{'GET'},
                feature: InterconnectFeature<Object>(
                  's',
                  () => available ? 'on' : null,
                  tlsRequired: true,
                ),
                gate: InterconnectGate.ticket<String>(
                  '测试票',
                  (InterconnectRequest r) =>
                      r.raw.url.queryParameters['token'] == 'good'
                      ? 'grant-1'
                      : null,
                ),
                handler:
                    (
                      InterconnectRequest r,
                      InterconnectTicket<String> ticket,
                      Object _,
                    ) async => shelf.Response.ok(ticket.grant),
              ),
            ],
          ),
        ],
      );
      expect(await serve(table, 'GET', '/api/s?token=good'), '200 grant-1');
      for (final String path in <String>['/api/s', '/api/s?token=bad']) {
        expect(
          await serve(table, 'GET', path, credential: 'owner'),
          denied(InterconnectDenial.invalidTicket),
          reason: path,
        );
      }
      // 票有效之后才轮到「功能在不在」与 TLS。
      expect(
        await serve(table, 'GET', '/api/s?token=good', tls: false),
        denied(InterconnectDenial.httpsRequired),
      );
      available = false;
      expect(
        await serve(table, 'GET', '/api/s?token=good', tls: false),
        denied(InterconnectDenial.notAvailable),
      );
      expect(
        await serve(table, 'GET', '/api/s?token=bad', tls: false),
        denied(InterconnectDenial.invalidTicket),
        reason: '票没过：功能状态问不出来',
      );
    });

    test('handler 拿不到凭据头；请求体才定的「要已配对设备」交回表回同一种拒绝', () async {
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'm',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute<InterconnectCaller>(
                const InterconnectPath.exact('/api/h'),
                gate: InterconnectGate.credential(),
                handler:
                    (InterconnectRequest r, InterconnectCaller caller) async {
                      final String body = await r.raw.readAsString();
                      if (body == 'resume') {
                        final InterconnectPairedCaller peer = await caller
                            .requirePairedPeer();
                        return shelf.Response.ok(
                          'resumed by ${peer.peerToken}',
                        );
                      }
                      return shelf.Response.ok(
                        'auth=${r.raw.headers['authorization']} '
                        'x=${r.raw.headers['x-keep']} '
                        'who=${caller.credentialFingerprint} body=$body',
                      );
                    },
              ),
            ],
          ),
        ],
      );
      Future<String> post(String credential, String body) async {
        final shelf.Response? res = await table.serve(
          shelf.Request(
            'POST',
            Uri.parse('http://host/api/h'),
            // 大小写不同的头名也要摘掉。
            headers: <String, String>{
              'Authorization': credential,
              'X-Keep': 'kept',
            },
            body: body,
          ),
          '/api/h',
          _FakeAuthority(tlsEnabled: false),
        );
        return '${res!.statusCode} ${await res.readAsString()}';
      }

      expect(
        await post('shared', 'hello'),
        '200 auth=null x=kept who=fp-shared body=hello',
        reason: '凭据头已换成凭证；别的头与请求体原样',
      );
      expect(
        await post('shared', 'resume'),
        denied(InterconnectDenial.pairedPeerRequired),
      );
      expect(await post('peer', 'resume'), '200 resumed by peer');
    });

    test('表外兜底（WebDAV 树）的门也由表判：任一有效 Basic，拒绝同一种格式', () async {
      Future<InterconnectAdmission<InterconnectCaller>> admit(
        String? credential,
      ) => InterconnectModuleTable.admitOffTable(
        shelf.Request(
          'GET',
          Uri.parse('http://host/some/file'),
          headers: <String, String>{'authorization': ?credential},
        ),
        '/some/file',
        _FakeAuthority(tlsEnabled: false),
      );
      for (final (String? bad, InterconnectDenial denial)
          in <(String?, InterconnectDenial)>[
            (null, InterconnectDenial.unauthorized),
            ('nope', InterconnectDenial.unauthorized),
            ('extension', InterconnectDenial.credentialScope),
          ]) {
        final InterconnectAdmission<InterconnectCaller> refused = await admit(
          bad,
        );
        expect(refused, isA<InterconnectRefused<InterconnectCaller>>());
        final shelf.Response res =
            (refused as InterconnectRefused<InterconnectCaller>).response;
        expect(
          '${res.statusCode} ${await res.readAsString()}',
          denied(denial),
          reason: '$bad',
        );
      }
      final InterconnectAdmission<InterconnectCaller> ok = await admit('peer');
      expect(
        (ok as InterconnectAdmitted<InterconnectCaller>)
            .caller
            .credentialFingerprint,
        'fp-peer',
      );
    });

    test('拒绝回包只有一种格式：{error, message} JSON，401 带质询头', () async {
      // 判门拒绝只有表造得出来：逐条经真实的门触发一遍，[InterconnectDenial] 的每个值都要覆盖到。
      bool installed = true;
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'denials',
            routes: <InterconnectRoute<Object?>>[
              InterconnectRoute.on<InterconnectOwnerCaller, Object>(
                const InterconnectPath.exact('/api/o'),
                methods: const <String>{'GET'},
                feature: InterconnectFeature<Object>(
                  'o',
                  () => installed ? 'on' : null,
                  tlsRequired: true,
                ),
                gate: InterconnectGate.ownerDevice(
                  isOwner: (String token) async => token == 'owner',
                ),
                handler:
                    (
                      InterconnectRequest r,
                      InterconnectOwnerCaller _,
                      Object _,
                    ) async => shelf.Response.ok('in'),
              ),
              InterconnectRoute<InterconnectTicket<String>>(
                const InterconnectPath.exact('/api/t'),
                gate: InterconnectGate.ticket<String>(
                  '测试票',
                  (InterconnectRequest r) => null,
                ),
                handler:
                    (
                      InterconnectRequest r,
                      InterconnectTicket<String> _,
                    ) async => shelf.Response.ok('in'),
              ),
            ],
          ),
        ],
      );
      Future<shelf.Response> raw(
        String method,
        String path, {
        String? credential,
        bool tls = true,
      }) async => (await table.serve(
        shelf.Request(
          method,
          Uri.parse('http://host$path'),
          headers: <String, String>{'authorization': ?credential},
        ),
        path,
        _FakeAuthority(tlsEnabled: tls),
      ))!;
      final Map<InterconnectDenial, shelf.Response> produced =
          <InterconnectDenial, shelf.Response>{
            InterconnectDenial.malformedPath:
                InterconnectModuleTable.malformedPath(),
            InterconnectDenial.unauthorized: await raw('GET', '/api/o'),
            InterconnectDenial.invalidTicket: await raw('GET', '/api/t'),
            InterconnectDenial.methodNotAllowed: await raw(
              'POST',
              '/api/o',
              credential: 'owner',
            ),
            InterconnectDenial.httpsRequired: await raw(
              'GET',
              '/api/o',
              credential: 'owner',
              tls: false,
            ),
            InterconnectDenial.pairedPeerRequired: await raw(
              'GET',
              '/api/o',
              credential: 'shared',
            ),
            InterconnectDenial.notOwnerDevice: await raw(
              'GET',
              '/api/o',
              credential: 'peer',
            ),
            InterconnectDenial.credentialScope: await raw(
              'GET',
              '/api/o',
              credential: 'extension',
            ),
          };
      installed = false;
      produced[InterconnectDenial.notAvailable] = await raw(
        'GET',
        '/api/o',
        credential: 'owner',
      );
      expect(produced.keys.toSet(), InterconnectDenial.values.toSet());
      for (final InterconnectDenial d in InterconnectDenial.values) {
        final shelf.Response res = produced[d]!;
        expect(res.statusCode, d.httpStatus, reason: d.name);
        expect(res.headers['content-type'], 'application/json; charset=utf-8');
        expect(res.headers['cache-control'], 'no-store');
        expect(
          res.headers['www-authenticate'],
          d == InterconnectDenial.unauthorized
              ? 'Basic realm="Fushi Sync"'
              : isNull,
          reason: d.name,
        );
        final String body = await res.readAsString();
        expect(jsonDecode(body), <String, Object?>{
          'error': d.code,
          'message': d.message,
        });
        expect(InterconnectDenial.parseBody(body), d);
      }
      // 旧版 host 的码仍解析得出（对端没升级）；不认得的回 null。
      expect(
        InterconnectDenial.fromCode('peer_token_required'),
        InterconnectDenial.pairedPeerRequired,
      );
      // 游戏串流旧版的 `unauthorized_peer` 是它自己错误体的 `code` 字段，不是这里的 `error` 码。
      expect(InterconnectDenial.fromCode('unauthorized_peer'), isNull);
      expect(InterconnectDenial.fromCode('disabled'), isNull);
      // 各功能自己的拒绝枚举把门的那一项读进来（新旧码都认）。
      expect(
        HostUpdateDenial.fromCode('paired_peer_required'),
        HostUpdateDenial.peerTokenRequired,
      );
      expect(
        HostUpdateDenial.fromCode('peer_token_required'),
        HostUpdateDenial.peerTokenRequired,
      );
      expect(
        InterconnectProfileDenial.fromCode('paired_peer_required'),
        InterconnectProfileDenial.peerTokenRequired,
      );
      expect(
        InterconnectProfileDenial.fromCode('peer_token_required'),
        InterconnectProfileDenial.peerTokenRequired,
      );
      expect(
        InterconnectProfileDenial.fromCode('https_required'),
        InterconnectProfileDenial.httpsRequired,
      );
      expect(
        GameStreamRejection.ofDenial(InterconnectDenial.notAvailable),
        GameStreamRejection.streamOff,
      );
      expect(
        GameStreamRejection.ofDenial(InterconnectDenial.pairedPeerRequired),
        GameStreamRejection.unauthorizedPeer,
      );
      expect(
        GameStreamRejection.ofDenial(InterconnectDenial.methodNotAllowed),
        isNull,
      );
      expect(InterconnectDenial.parseBody('HTTPS required'), isNull);
    });

    test('从功能声明派生的能力位：要 TLS 的明文下不声明；advertiseWithoutTls 只看装配', () async {
      bool available = true;
      final InterconnectFeature<Object> feature = InterconnectFeature<Object>(
        'caps',
        () => available ? 'on' : null,
        tlsRequired: true,
      );
      final InterconnectModuleTable table = InterconnectModuleTable(
        <InterconnectHostModule>[
          _DeclaredModule(
            'caps',
            capabilities: <InterconnectCapability>[
              InterconnectCapability.feature(const <String>[
                'strict',
                'strictAlias',
              ], feature),
              InterconnectCapability.feature(
                const <String>['hinted'],
                feature,
                advertiseWithoutTls: true,
              ),
              InterconnectCapability.feature(
                const <String>['sparse'],
                feature,
                encode: (bool on) => on ? true : null,
              ),
            ],
          ),
        ],
      );
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: true)),
        '{"strict":true,"strictAlias":true,"hinted":true,"sparse":true}',
      );
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: false)),
        '{"strict":false,"strictAlias":false,"hinted":true}',
      );
      available = false;
      expect(
        jsonEncode(await table.capabilities(tlsEnabled: true)),
        '{"strict":false,"strictAlias":false,"hinted":false}',
      );
    });

    test('真实服务器：匿名门 / 票据门只对声明的方法免 Basic；其余照常 401', () async {
      final FushiSyncServer server = await start(
        modules: <InterconnectHostModule>[
          _DeclaredModule(
            'trust',
            routes: <InterconnectRoute<Object?>>[
              _ok(
                const InterconnectPath.exact('/api/t/stream'),
                methods: <String>{'GET'},
                gate: InterconnectGate.ticket<String>(
                  '测试票',
                  (InterconnectRequest r) => r.raw.url.queryParameters['token'],
                ),
                body: 'ticket',
              ),
              _ok(
                const InterconnectPath.exact('/api/t/probe'),
                methods: <String>{'GET'},
                gate: InterconnectGate.reachabilityProbe,
                body: 'probe',
              ),
              _ok(
                const InterconnectPath.exact('/api/t/pair'),
                methods: <String>{'POST'},
                gate: InterconnectGate.pairingBootstrap,
                body: 'pair',
              ),
              _ok(const InterconnectPath.subtree('/api/t'), body: 'basic'),
            ],
          ),
        ],
      );
      Future<String> anon(String method, String path) async {
        final r = await _send(server, method, path, password: null);
        return '${r.status} ${r.body}';
      }

      final String unauthorized = denied(InterconnectDenial.unauthorized);
      expect(await anon('GET', '/api/t/stream?token=x'), '200 ticket');
      expect(
        await anon('GET', '/api/t/stream'),
        denied(InterconnectDenial.invalidTicket),
      );
      expect(await anon('POST', '/api/t/stream'), unauthorized);
      expect(await anon('GET', '/api/t/probe'), '200 probe');
      expect(await anon('POST', '/api/t/pair'), '200 pair');
      expect(await anon('GET', '/api/t/pair'), unauthorized);
      expect(await anon('GET', '/api/t/other'), unauthorized);
      expect(await anon('GET', '/some/webdav/file'), unauthorized);
      final r = await _send(server, 'POST', '/api/t/stream');
      expect('${r.status} ${r.body}', '200 basic', reason: '带凭据走宽路由');
      // OPTIONS：表里的路径不进 handler（405）；WebDAV 树照旧免凭据答预检。
      expect(
        await anon('OPTIONS', '/api/t/other'),
        denied(InterconnectDenial.methodNotAllowed),
      );
      final dav = await _send(server, 'OPTIONS', '/x', password: null);
      expect(dav.status, 200);
      expect(dav.headers['dav'], '1');
    });

    test('queryTicketOrCredential：票有效免 Basic，无效落到 Basic', () async {
      final FushiSyncServer server = await start(
        modules: <InterconnectHostModule>[
          _DeclaredModule(
            'query',
            routes: <InterconnectRoute<Object?>>[
              _ok(
                const InterconnectPath.exact('/api/q'),
                methods: <String>{'GET'},
                gate: InterconnectGate.queryTicketOrCredential(
                  (shelf.Request r) async =>
                      r.url.queryParameters['key'] == 'good',
                ),
                body: 'q',
              ),
            ],
          ),
        ],
      );
      Future<int> status(String path, {String? password}) async =>
          (await _send(server, 'GET', path, password: password)).status;
      expect(await status('/api/q?key=good'), 200);
      expect(await status('/api/q?key=bad'), 401);
      expect(await status('/api/q?key=bad', password: _token), 200);
    });
  });

  group('统一流票', () {
    late File audio;
    late FushiSyncServer server;

    setUp(() async {
      audio = File('${tmp.path}/track.flac')
        ..writeAsBytesSync(List<int>.generate(1000, (int i) => i % 256));
      server = await start(
        modules: <InterconnectHostModule>[
          _StreamModule(<String, File>{'uid-1': audio}),
        ],
      );
    });

    Future<Map<String, dynamic>> issue(String id, {String? password}) async {
      final res = await _send(
        server,
        'POST',
        kLibraryMediaStreamUrlPath,
        password: password ?? _token,
        json: <String, Object?>{'kind': 'musicTrack', 'id': id},
      );
      expect(res.status, 200, reason: res.body);
      return jsonDecode(res.body) as Map<String, dynamic>;
    }

    String pathOf(String url) {
      final Uri u = Uri.parse(url);
      return '${u.path}?${u.query}';
    }

    test('签发 → 免 Basic Range 取流 206 → 释放后 403', () async {
      final Map<String, dynamic> grant = await issue('uid-1');
      final String path = pathOf(grant['url'] as String);
      expect(path, startsWith('$kLibraryMediaStreamPath?token='));
      final ranged = await _send(
        server,
        'GET',
        path,
        password: null,
        headers: <String, String>{'range': 'bytes=10-19'},
      );
      expect(ranged.status, 206);
      expect(ranged.body.length, 10);
      expect(server.mediaStreamCount, 1);
      expect(server.videoStreamTokenCount, 0);

      final released = await _send(
        server,
        'POST',
        '$kLibraryMediaStreamReleasePath?ticket=${grant['ticket']}',
      );
      expect(released.status, 204);
      expect(server.mediaStreamCount, 0);
      final after = await _send(server, 'GET', path, password: null);
      expect(after.status, 403);
    });

    test('只有签发者能释放', () async {
      final Map<String, dynamic> grant = await issue('uid-1');
      final other = await _send(
        server,
        'POST',
        '$kLibraryMediaStreamReleasePath?ticket=${grant['ticket']}',
        password: _peerToken,
      );
      expect(other.status, 204);
      expect(server.mediaStreamCount, 1, reason: '别人的凭据释放不动');
    });

    test('签发凭据被吊销即作废（BUG-4393）', () async {
      final Map<String, dynamic> grant = await issue(
        'uid-1',
        password: _peerToken,
      );
      final String path = pathOf(grant['url'] as String);
      expect((await _send(server, 'GET', path, password: null)).status, 200);
      peerCredentials = <String, String>{};
      server.invalidatePeerTokenCache();
      final revoked = await _send(server, 'GET', path, password: null);
      expect(revoked.status, 403);
      expect(
        InterconnectDenial.parseBody(revoked.body),
        InterconnectDenial.invalidTicket,
      );
      expect(server.mediaStreamCount, 0);
    });

    test('未知 id 404、未知种类 / 没人提供的种类拒签、签发要 Basic', () async {
      expect(
        (await _send(
          server,
          'POST',
          kLibraryMediaStreamUrlPath,
          json: <String, Object?>{'kind': 'musicTrack', 'id': 'nope'},
        )).status,
        404,
      );
      expect(
        (await _send(
          server,
          'POST',
          kLibraryMediaStreamUrlPath,
          json: <String, Object?>{'kind': 'musicVideo', 'id': '1'},
        )).status,
        404,
      );
      expect(
        (await _send(
          server,
          'POST',
          kLibraryMediaStreamUrlPath,
          json: <String, Object?>{'kind': 'bogus', 'id': '1'},
        )).status,
        400,
      );
      expect(
        (await _send(
          server,
          'POST',
          kLibraryMediaStreamUrlPath,
          password: null,
          json: <String, Object?>{'kind': 'musicTrack', 'id': 'uid-1'},
        )).status,
        401,
      );
    });

    test('音乐票取不了视频，视频路径也不认音乐票', () async {
      final Map<String, dynamic> grant = await issue('uid-1');
      final video = await _send(
        server,
        'GET',
        '/api/library/videos/uid-1/stream?token=${grant['ticket']}',
        password: null,
      );
      expect(video.status, isNot(200));
      expect(video.status, isNot(206));
    });
  });

  group('LibraryMediaStreams', () {
    test('上限淘汰最旧者，TTL 过期清掉，onDrop 每张都回调', () {
      DateTime clock = DateTime(2026, 11, 23);
      final List<String> dropped = <String>[];
      final LibraryMediaStreams streams = LibraryMediaStreams(
        libraryConnection: () => null,
        now: () => clock,
        capacity: 3,
        onDrop: dropped.add,
      );
      final List<String> tokens = <String>[];
      for (int i = 0; i < 4; i++) {
        clock = clock.add(const Duration(seconds: 1));
        tokens.add(
          streams.issue(
            kind: LibraryMediaStreamKind.musicTrack,
            id: 'u$i',
            issuer: 'f',
          ),
        );
      }
      expect(streams.length, 3);
      expect(streams.contains(tokens.first), isFalse);
      expect(dropped, <String>[tokens.first]);
      clock = clock.add(const Duration(hours: 7));
      streams.prune();
      expect(streams.length, 0);
      expect(dropped, hasLength(4));
    });

    test('release 只认同种类同 id，并连带附属票', () {
      final LibraryMediaStreams streams = LibraryMediaStreams(
        libraryConnection: () => null,
        now: DateTime.now,
      );
      final String main = streams.issue(
        kind: LibraryMediaStreamKind.musicVideo,
        id: '7',
        issuer: 'f',
      );
      streams.issue(
        kind: LibraryMediaStreamKind.musicVideo,
        id: '7',
        issuer: 'f',
        ticket: main,
      );
      expect(
        streams.release(
          kind: LibraryMediaStreamKind.musicTrack,
          id: '7',
          ticket: main,
        ),
        isEmpty,
      );
      expect(
        streams.release(
          kind: LibraryMediaStreamKind.musicVideo,
          id: '7',
          ticket: main,
        ),
        hasLength(2),
      );
      expect(streams.length, 0);
    });

    test('同一种流只能注册一个解析器', () {
      final LibraryMediaStreams streams = LibraryMediaStreams(
        libraryConnection: () => null,
        now: DateTime.now,
      );
      streams.registerResolver(
        LibraryMediaStreamKind.musicTrack,
        (LibraryMediaRequest _) async => null,
      );
      expect(
        () => streams.registerResolver(
          LibraryMediaStreamKind.musicTrack,
          (LibraryMediaRequest _) async => null,
        ),
        throwsStateError,
      );
    });
  });

  /// 端点表所在的库（`fushi_sync_server.dart`）经 `import` / `export` / `part` 能到的全部引擎源码：
  /// `lib/` 下的相对路径 → 内容。表上每条路由的 handler、每个注入模块的类，都必须被这个库引用到才进得了
  /// 表，所以这个闭包就是「端点表实际引用的代码」——不是手抄清单，新模块 / 新 handler 文件自动进来。
  /// 例外是装配方按接口交进来的模块（代下载 / 订阅 / 出借 BT 引擎，见 `optional_host_modules.dart`）：服务器
  /// 库不 import 它们，所以声明 [InterconnectHostModule] 子类的文件也都当起点。
  Map<String, String> tableClosure() {
    final RegExp directive = RegExp(
      r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""",
      multiLine: true,
    );
    final Map<String, String> seen = <String, String>{};
    final RegExp declaresModule = RegExp(
      r'\bextends\s+InterconnectHostModule\b',
    );
    final List<String> queue = <String>[
      'lib/sync/fushi_sync_server.dart',
      for (final FileSystemEntity f in Directory(
        'lib/sync',
      ).listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            declaresModule.hasMatch(f.readAsStringSync()))
          f.path.replaceAll(r'\', '/'),
    ];
    while (queue.isNotEmpty) {
      final String path = queue.removeLast();
      if (seen.containsKey(path)) continue;
      final String source = File(path).readAsStringSync();
      seen[path] = source;
      for (final RegExpMatch m in directive.allMatches(source)) {
        final String uri = m.group(1)!;
        if (uri.startsWith('package:fushi_engine/')) {
          queue.add('lib/${uri.substring('package:fushi_engine/'.length)}');
        } else if (!uri.contains(':')) {
          queue.add(
            p.posix.normalize(p.posix.join(p.posix.dirname(path), uri)),
          );
        }
      }
    }
    return seen;
  }

  /// 端点表本身（门、功能声明、拒绝回包的唯一实现）：它不是 handler，判门拒绝的字面量只该在它里面。
  const String tableFile = 'lib/sync/interconnect_module.dart';
  bool isServerFile(String path) =>
      path == 'lib/sync/fushi_sync_server.dart' ||
      path.startsWith('lib/sync/fushi_sync_server/');

  /// 服务器本体之外、端点表引用到的 handler 所在文件（注入模块与它们的 handler 正文、与扩展服务器共用的
  /// 查词 / 制卡正文……）：[tableClosure] 里造得出 HTTP 回包的文件（import 了 shelf），去掉服务器本体
  /// （[serverFiles]）与端点表本身。键是 `lib/` 之下的路径。
  Map<String, String> moduleFiles() => <String, String>{
    for (final MapEntry<String, String> e in tableClosure().entries)
      if (!isServerFile(e.key) &&
          e.key != tableFile &&
          e.value.contains("import 'package:shelf/shelf.dart'"))
        e.key.substring('lib/'.length): e.value,
  };

  /// 服务器本体各文件的源码：文件名 → 内容。
  Map<String, String> serverFiles() => <String, String>{
    for (final File f in <File>[
      File('lib/sync/fushi_sync_server.dart'),
      for (final FileSystemEntity f in Directory(
        'lib/sync/fushi_sync_server',
      ).listSync())
        if (f is File && f.path.endsWith('.dart')) f,
    ])
      f.uri.pathSegments.last: f.readAsStringSync(),
  };

  test('守卫的扫描范围从端点表派生：表引用到的 handler 文件都在里面', () {
    final Map<String, String> modules = moduleFiles();
    // 与扩展服务器共用的查词 / 制卡正文：端点表的查词音频、制卡、Anki 路由正文都在这个文件里。
    expect(modules.keys, contains('sync/remote_lookup_routes.dart'));
    // 反向用目录枚举核一遍：`lib/` 下凡是写得出端点 handler / 模块的文件（提到 `InterconnectRequest`
    // 或 `InterconnectHostModule`），不是服务器本体与端点表本身，就必须在扫描范围里。
    final Set<String> scanned = <String>{
      for (final String k in modules.keys) 'lib/$k',
    };
    final RegExp handlerish = RegExp(
      r'\bInterconnectRequest\b|\bInterconnectHostModule\b',
    );
    final List<String> escaped = <String>[
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          if (f.path.replaceAll(r'\', '/') case final String path
              when !isServerFile(path) &&
                  path != tableFile &&
                  !scanned.contains(path) &&
                  handlerish.hasMatch(f.readAsStringSync()))
            path,
    ];
    expect(escaped, isEmpty, reason: '这些文件写了互联 handler / 模块，却不在守卫的扫描范围里');
    // 服务器本体的每个文件也都在闭包里（part 都挂在库上，没有游离的）。
    final Set<String> closure = tableClosure().keys.toSet();
    for (final FileSystemEntity f in Directory(
      'lib/sync/fushi_sync_server',
    ).listSync()) {
      if (f is File && f.path.endsWith('.dart')) {
        expect(closure, contains(f.path.replaceAll(r'\', '/')));
      }
    }
  });

  test('守卫：服务器本体不手写路径分支，端点只经端点表登记', () {
    // 放宽名单：服务器本体里现存的每一处「拿路径做判断」，`文件: 原文片段` → 出现次数。A1 已把
    // `_handleRequest` 的一级分支全部迁完；名单里剩两类——
    //   · handler 在自己的前置门（库服务 null → 404 等）之后再按子路径分的**二级**分发。拆成独立路由要先
    //     给模块加「前置门 + 子路由 + 模块内兜底 404」的声明，不在 A1；
    //   · 与端点无关的文件系统路径判断（`davPath`、解析结果判空），列在这里只因为正则
    //     分不出来。
    // 只列现存项、只减不增：新增一处即红；迁走一处也红，提醒从这里删掉。
    //
    // 正则认的写法：任何名字里带 path 的标识符做 `==` / `!=` / `.startsWith(` / `.endsWith(` / `.contains(`
    // / `switch (…)`，以及任何值与名字以 Path 结尾的标识符（路径常量）比较。换个不带 path 的变量名再拿
    // 字面量比，由下一条「`/api/` 字面量」守卫按文件计数卡住。两条都是词法棘轮，不是结构保证：二级分发
    // 迁进端点表之后它们才能整条删掉。
    const Map<String, int> notYetMigrated = <String, int>{
      'fushi_sync_server.dart: reqPath.startsWith(prefix': 1,
      'fushi_sync_server.dart: reqPath.endsWith(fullSuffix': 1,
      'fushi_sync_server.dart: path == null': 1,
      "fushi_sync_server.dart: reqPath.startsWith('/'": 1,
      "library.part.dart: reqPath == '/api/library/dictionaries'": 1,
      "library.part.dart: reqPath == '/api/library/books'": 1,
      'library.part.dart: reqPath.startsWith(bookPrefix': 2,
      'library.part.dart: reqPath.endsWith(coverSuffix': 1,
      'library.part.dart: reqPath.endsWith(progressSuffix': 1,
      "library.part.dart: reqPath == '/api/library/localaudio'": 1,
      "library.part.dart: reqPath == '/api/library/audiobooks'": 1,
      'library.part.dart: reqPath.startsWith(audiobookPrefix': 3,
      'library.part.dart: reqPath.endsWith(positionSuffix': 1,
      'library.part.dart: reqPath.endsWith(delaySuffix': 1,
      'library.part.dart: reqPath.endsWith(subtitlesSuffix': 1,
      'lookup.part.dart: path == null': 1,
      'lookup.part.dart: switch (path)': 1,
      'plugin_relay.part.dart: path.startsWith(kInterconnectPluginRelayStreamPrefix':
          1,
      "video.part.dart: reqPath == '/api/library/videos'": 1,
      "video.part.dart: reqPath.startsWith('/api/library/videos/'": 2,
      'video.part.dart: reqPath.startsWith(prefix': 1,
      'video_metadata.part.dart: reqPath == syncLiveEndpointPath(SyncKindId.videoMetadata':
          1,
      "video_metadata.part.dart: reqPath == '/api/library/metadata/candidates'":
          1,
      "video_metadata.part.dart: reqPath == '/api/library/metadata/scrape'": 1,
      "video_metadata.part.dart: reqPath.endsWith('/episode-groups'": 1,
      "webdav.part.dart: davPath.endsWith('/'": 1,
    };
    final RegExp branch = RegExp(
      r'\b\w*[Pp]ath\w*\s*[!=]=\s*[^\s;)|&,]+'
      r'|\b\w*[Pp]ath\w*\.(?:startsWith|endsWith|contains)\(\s*[^\s,)]+'
      r'|switch\s*\(\s*\w*[Pp]ath\w*\s*\)'
      r'|[!=]=\s*\w*[Pp]ath\b',
    );
    final Map<String, int> found = <String, int>{};
    serverFiles().forEach((String name, String source) {
      for (final RegExpMatch m in branch.allMatches(source)) {
        final String key =
            '$name: ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}';
        found[key] = (found[key] ?? 0) + 1;
      }
    });
    expect(
      found,
      notYetMigrated,
      reason: '路径分支一律写进端点表（InterconnectRoute）；放宽名单只减不增，迁走的要从名单删掉',
    );
  });

  test('守卫：`/api/` 路径字面量只在端点表里，其余文件按现存数只减不增', () {
    // 端点表（host_routes.part.dart）之外，服务器本体里现存的 `/api/` 字面量个数：都是上一条名单里那些
    // 二级分发和从路径里切 id 用的前缀。新端点的路径写进端点表，不在 handler 里再出现一次。
    const Map<String, int> literalsOutsideTable = <String, int>{
      'fushi_sync_server.dart': 2,
      'library.part.dart': 10,
      'lookup.part.dart': 2,
      'video.part.dart': 12,
      'video_metadata.part.dart': 2,
    };
    final RegExp literal = RegExp('[\'"]/api/');
    final Map<String, int> found = <String, int>{};
    serverFiles().forEach((String name, String source) {
      if (name == 'host_routes.part.dart') return;
      final int n = literal.allMatches(source).length;
      if (n > 0) found[name] = n;
    });
    expect(found, literalsOutsideTable, reason: '只减不增；减了要同步改小这里的数');
  });

  test('守卫：判门原语只在门的实现里调用，handler 拿不到', () {
    // 凭据校验的两个原语只该出现在 auth.part（定义 + `_HostGateAuthority`）；例外一处：插件中继的流票
    // 校验器要现查「签发它的凭据仍是已配对设备」。handler 要更严的门，就在路由上换一种 InterconnectGate。
    final Map<String, String> files = serverFiles();
    Map<String, int> callers(String primitive) => <String, int>{
      for (final MapEntry<String, String> e in files.entries)
        if (primitive.allMatches(e.value).isNotEmpty)
          e.key: primitive.allMatches(e.value).length,
    };
    expect(callers('_identifyCredential('), <String, int>{'auth.part.dart': 2});
    expect(callers('_pairedPeerIdentity('), <String, int>{
      'auth.part.dart': 2,
      'plugin_relay.part.dart': 1,
    });
    // 「调用方是谁」只有门产出的凭证一条取法：全服务器只有 `_HostGateAuthority.authenticate` 读
    // Authorization 头（表交给 handler 的请求里这个头已被摘掉，见「判门」组）。
    final Map<String, String> hostSide = <String, String>{
      ...files,
      ...moduleFiles(),
    };
    final RegExp readsCredential = RegExp(
      r'''headers\[\s*['"]authorization|authorizationHeader|headersAll\[\s*['"]authorization''',
      caseSensitive: false,
    );
    expect(
      <String, int>{
        for (final MapEntry<String, String> e in hostSide.entries)
          if (readsCredential.hasMatch(e.value))
            e.key: readsCredential.allMatches(e.value).length,
      },
      <String, int>{'auth.part.dart': 1},
    );
    // 统一判门之前各 handler 自己拼的判门写法，一处都不留。判门拒绝的回包只有表造得出来
    // （`InterconnectRefused` 的构造函数私有）：handler 这边连码的字面量都不该出现。
    final String all = hostSide.values.join('\n');
    for (final String banned in <String>[
      '_validatePeerAuth',
      '_validateAuth(',
      '_authMiddleware',
      '_pairedIdentity',
      '_requestCredentialFingerprint',
      'InterconnectTrust',
      'interconnectDenialResponse',
      'InterconnectDenial.',
      "'https_required'",
      "'paired_peer_required'",
      "'not_owner_device'",
      "'not_available'",
      'HTTPS required',
    ]) {
      expect(all.contains(banned), isFalse, reason: banned);
    }
  });

  test('守卫：「没装」只由表回——handler 里剩下的「这台 host 不支持」逐条列名、只减不增', () {
    // 整条路由属于某个功能的，功能没装由表按 `InterconnectFeature` 回 404 `not_available`，handler 收到的
    // 功能对象恒非空。这里列的是还留在 handler 里的：**子资源级**的可选能力——它们挂在
    // `/api/library/videos/<id>/…` 这类 handler 自己做二级分发的子路径上，要等二级分发拆成表上的独立路由
    // （BUG-5298 登记的剩余项）才能声明成功能；以及由请求体决定的（统一流票的 `kind`）。
    final RegExp notInstalled = RegExp(
      r"notFound\(\s*'([^']*(?: off|not supported|unsupported|not available|unavailable|not offered)[^']*)'",
      caseSensitive: false,
    );
    final Map<String, List<String>> found = <String, List<String>>{};
    <String, String>{...serverFiles(), ...moduleFiles()}.forEach((
      String name,
      String source,
    ) {
      final List<String> hits = <String>[
        for (final RegExpMatch m in notInstalled.allMatches(source))
          m.group(1)!,
      ];
      if (hits.isNotEmpty) found[name] = hits;
    });
    expect(found, <String, List<String>>{
      // 由请求体里的 `kind` 决定：这种流此刻没有模块提供。
      'media_streams.part.dart': <String>['Stream kind not offered'],
      // 不是「没装」：这一段此刻裁不出来（资源级）。
      'video.part.dart': <String>['Clip unavailable', 'Clip unavailable'],
    });
    // 子资源级的可选能力：handler 在二级分发里读同一个功能声明、取不到回表的那一种 404
    // （`InterconnectFeature.notInstalled`）。逐文件计数，只减不增——减到 0 就是二级分发全上表了。
    Map<String, int> count(Pattern needle) => <String, int>{
      for (final MapEntry<String, String> e in <String, String>{
        ...serverFiles(),
        ...moduleFiles(),
      }.entries)
        if (needle.allMatches(e.value).isNotEmpty)
          e.key: needle.allMatches(e.value).length,
    };
    expect(count(RegExp(r'\.notInstalled;')), <String, int>{
      'library.part.dart': 2,
      'video.part.dart': 9,
    });
    // 「没装」的另一种旧写法——handler / 服务自己回 501——同样一处不留：扫端点表引用到的全部源码
    // （不只是造回包的文件：服务里抛「带状态码的错误」再由 handler 转成回包也算）。
    final RegExp status501 = RegExp(r'\(\s*501\s*[,)]');
    expect(<String, int>{
      for (final MapEntry<String, String> e in tableClosure().entries)
        if (status501.hasMatch(e.value))
          e.key: status501.allMatches(e.value).length,
    }, isEmpty);
    // 由请求体决定的「要已配对设备」：只有助手续接存档会话这一处，判在门产出的凭证上
    // （`requirePairedPeer`）。服务再抛「认不出设备」只剩判门之后被吊销的竞态，转回表的同一种拒绝。
    expect(count(RegExp(r'\brequirePairedPeer\(\)')), <String, int>{
      'sync/assistant/host_assistant_routes.dart': 1,
    });
    expect(count(RegExp(r'InterconnectPairedPeerRequired\(')), <String, int>{
      'sync/assistant/host_assistant_routes.dart': 1,
    });
  });

  test('门与功能声明快照：不是「任一有效 Basic、恒在」的路由逐条列名', () {
    // 从真实服务器的端点表派生。免 Basic 的面（票据门 / 匿名门）、更严的门（已配对设备 / 我的设备）、
    // 路由属于哪个功能（`@功能名`，`+tls` = 只在 HTTPS 上提供）都在这里：放宽、收紧、多开一个面、把一条
    // 路由从功能上摘下来（它就没有了「没装 → 404」）都会让它变红，改之前先确认是有意的。
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token,
    );
    final List<String> gated = <String>[
      for (final (InterconnectHostModule m, InterconnectRoute<Object?> r)
          in server.endpointTable.routes)
        if ('${r.gate}' != 'credential')
          '${m.name}: ${(r.methods?.toList()?..sort())?.join('/') ?? '*'} '
              '${r.path} → ${r.gate}',
    ];
    expect(gated, <String>[
      'srsChanges: GET /api/srs/sync-status → credential @srsSyncStatus',
      'mangaOcr: * /api/ocr/job/** → credential @mangaOcr',
      'jobs: * /api/jobs/** → credential @jobs',
      'downloads: * /api/downloads/** → credential @downloads',
      'torrentEngine: * /api/torrent-engine/** → pairedPeer @torrentEngine',
      'subscriptions: * /api/subscriptions/** → credential @subscriptions',
      'assistant: * /api/assistant/history/** → pairedPeer @assistant',
      'assistant: * /api/assistant/** → credential @assistant',
      // 私密音乐临时读票：只给「我的设备」、只在 HTTPS 上（媒体锁的配对设备临时访问）。
      'music: GET/POST /api/library/music/unlock → ownerDevice @musicUnlock+tls',
      'music: POST /api/library/music/relock → ownerDevice @musicUnlock+tls',
      // 正在听的合集：读票到期后还能播完（拍板台 design-music-private-playback）。
      'music: DELETE/POST/PUT /api/library/music/playback → ownerDevice @musicUnlock+tls',
      'music: POST /api/library/music/**? → credential @music.videoMatch',
      'music: GET /api/library/music/**? → credential @music.videoMatch',
      'music: POST /api/library/music/**? → credential @music.videoMatch',
      'music: * /api/library/music/** → credential @music',
      // 限时远程调试（拍板台 Q-VhIhw-1v）：拉日志要本机窗口开着（功能 = 窗口），收件箱只要宿主接了。
      'remoteDebug: GET /api/debug/status → pairedPeer @remoteDebugFeed',
      'remoteDebug: GET /api/debug/logs → pairedPeer @remoteDebugFeed',
      'remoteDebug: POST /api/debug/inbox → pairedPeer @remoteDebugInbox',
      'mangaChapterProgress: * /api/library/manga-chapter-progress/** → credential @mangaChapterProgress',
      'lookup: GET/HEAD /api/lookup/audio/file → ticket(查词音频短时 id)',
      'lookup: POST /api/lookup/dictionary → credential @lookup',
      'lookup: POST /api/lookup/dictionary/styles → credential @dictionaryStyles',
      'lookup: POST /api/lookup/dictionary/media → credential @dictionaryMedia',
      'lookup: POST /api/lookup/audio → credential @lookup',
      'lookup: POST /api/lookup/audio/list → credential @lookup',
      'lookup: POST /api/lookup/lemmas → credential @lookup',
      'lookup: GET/HEAD /api/media/dictionary → queryTicketOrCredential @dictionaryMedia',
      'mining: POST /api/mine → credential @mining',
      'mining: POST /api/mine/targets → credential @miningTargets',
      'mining: POST /api/mine/preview → credential @minePreview',
      'mining: POST /api/mine/forward → credential @mining',
      'mining: POST /api/anki/note-type/* → credential @mining',
      'mining: POST /api/anki/source/* → credential @sourceNotes',
      'mining: POST /api/anki/media/dedup/* → credential @mining',
      'gameStream: * /api/game-stream/sessions → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/sessions/* → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/join → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/signal → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/stop → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/mine → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/library → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/library/cover → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/launch → pairedPeer @gameStream+tls',
      'gameStream: * /api/game-stream/launch/status → pairedPeer @gameStream+tls',
      'hostUpdate: GET/POST /api/host/update → pairedPeer @hostUpdate',
      'libraryDictionaries: * /api/library/dictionaries/** → credential @library',
      'libraryBooks: * /api/library/book-progress → credential @bookProgressBatch',
      'libraryBooks: * /api/library/books/** → credential @library',
      'libraryProgressOnly: GET /api/library/progress-only-positions → credential @progressOnly',
      'libraryLocalAudio: * /api/library/localaudio/** → credential @library',
      'libraryAudiobooks: POST /api/library/audiobooks/**? → credential @audiobookPartialPackage',
      'libraryAudiobooks: POST /api/library/audiobooks/**? → credential @audiobookPartialPackage',
      'libraryAudiobooks: GET /api/library/audiobooks/**? → credential @audiobookPartialPackage',
      'libraryAudiobooks: * /api/library/audiobooks/** → credential @library',
      'libraryVideos: GET /api/library/videos/**? → ticket(视频流 token) @library',
      'libraryVideos: POST /api/library/videos/**? → credential @videoSubtitleBackfill',
      'libraryVideos: GET /api/library/videos/**? → credential @videoGraphicSubtitleTrack',
      'libraryVideos: * /api/library/videos/** → credential @library',
      'libraryDiscShare: GET /api/library/disc/* → ticket(原盘会话 token) @discShare',
      'libraryManga: * /api/library/manga/* → credential @manga',
      'libraryVideoMetadata: POST /api/library/metadata/episode-groups → credential @videoMetadataOrdering',
      'libraryVideoMetadata: POST /api/library/metadata/episode-group → credential @videoMetadataOrdering',
      'libraryVideoMetadata: * /api/library/metadata/works → credential @videoMetadata',
      'libraryVideoMetadata: * /api/library/metadata/** → credential @videoMetadata',
      'libraryTags: * /api/library/tags → credential @tags',
      'libraryMediaLinks: * /api/library/media-links → credential @mediaLinks',
      'libraryBookFinishMarks: * /api/library/book-finish-marks → credential @bookFinishMarks',
      'libraryNoticeStates: * /api/library/notice-states → credential @noticeStates',
      'libraryVideoArchiveMarks: * /api/library/video-archive-marks → credential @videoArchiveMarks',
      'libraryOnlineItems: * /api/library/online-items → credential @onlineItems',
      'tombstones: * /api/tombstones → credential @tombstones',
      'libraryState: * /api/library/aggregate → credential @library',
      'libraryState: * /api/library/activity → credential @library',
      'libraryState: * /api/library/collections → credential @library',
      'libraryMediaStreams: GET/HEAD /api/library/media/stream → ticket(统一流票)',
      'serviceConfig: GET /api/interconnect/service-config → pairedPeer @serviceConfig+tls',
      'sourceShare: GET /api/interconnect/source-share → ownerDevice @sourceShare+tls',
      'sourceShare: GET /api/interconnect/source-share/package → ownerDevice @sourceShare+tls',
      'pluginRelay: GET /api/interconnect/plugin-relay → ownerDevice @pluginRelay+tls',
      'pluginRelay: POST /api/interconnect/plugin-relay/invoke → ownerDevice @pluginRelay+tls',
      'pluginRelay: POST /api/interconnect/plugin-relay/covers → ownerDevice @pluginRelay+tls',
      'pluginRelay: POST /api/interconnect/plugin-relay/media → ownerDevice @pluginRelay+tls',
      'pluginRelay: GET/HEAD /api/interconnect/plugin-relay/**? → ticket(插件中继流票) @pluginRelay+tls',
      'profileTransfer: GET/PUT /api/interconnect/profile → pairedPeer @profileTransfer+tls',
      'pairing: POST /api/pair → pairingBootstrap',
      'pairing: POST /api/pair/v2 → pairingBootstrap',
      'pairing: POST /api/pair/v2/confirm → pairingBootstrap',
      'pairing: GET /api/ping → reachabilityProbe',
      'pairing: GET /api/host/addresses → credential @hostId',
      'videoRemote: POST /api/video-remote/* → pairedPeer @videoRemote',
      'leaderboardLink: POST /api/interconnect/leaderboard-link → ownerDevice @leaderboardLink+tls',
      'srsRemoteStore: GET/POST /api/srs/remote2/purge → pairedPeer @srsRemotePurge+tls',
      'srsRemoteStore: * /api/srs/remote/* → credential @srsRemoteStore',
      'screenOcr: * /api/ocr/screen → credential @screenOcr',
      'aiRelay: * /api/ai/relay/* → credential @aiRelay',
    ]);
  });

  test('守卫：游戏串流的路径只登记在 GameStreamEndpoint，端点表与服务分发都从它派生', () {
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token,
    );
    final InterconnectModuleTable table = server.endpointTable;
    for (final GameStreamEndpoint endpoint in GameStreamEndpoint.values) {
      final String sample = endpoint.isPrefix
          ? '${endpoint.path}s1/join'
          : endpoint.path;
      expect(GameStreamEndpoint.of(sample), endpoint);
      expect(
        table.lookup(sample, 'POST'),
        isA<InterconnectRouteHit>().having(
          (InterconnectRouteHit hit) => hit.module.name,
          'module',
          'gameStream',
        ),
        reason: sample,
      );
    }
    expect(
      table.routes
          .where(
            ((InterconnectHostModule, InterconnectRoute<Object?>) e) =>
                e.$1.name == 'gameStream',
          )
          .length,
      GameStreamEndpoint.values.length,
      reason: '表里的串流路由一条不多、一条不少',
    );
    // 路径字面量不在别处再抄一份（服务内部的分发按枚举穷尽 switch，漏一个编不过）。
    final RegExp literal = RegExp('[\'"]/api/game-stream');
    final Map<String, int> found = <String, int>{};
    for (final FileSystemEntity f in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final int n = literal.allMatches(f.readAsStringSync()).length;
      if (n > 0) found[f.uri.pathSegments.last] = n;
    }
    expect(found, <String, int>{
      'game_stream_service.dart': GameStreamEndpoint.values.length,
    });
    expect(GameStreamEndpoint.carriesMineBody('/api/game-stream/mine'), isTrue);
    expect(
      GameStreamEndpoint.carriesMineBody('/api/game-stream/sessions/s1/mine'),
      isTrue,
    );
    expect(
      GameStreamEndpoint.carriesMineBody('/api/game-stream/sessions/s1/join'),
      isFalse,
    );
    expect(GameStreamEndpoint.carriesMineBody('/api/library/mine'), isFalse);
  });

  test('守卫：服务器本体不再持有已迁进模块层的功能的处理函数 / 字段', () {
    final String server = serverFiles().values.join('\n');
    for (final String banned in <String>[
      'kTorrentEngineRoutePrefix',
      // 免 Basic 表与能力位手拼段已并进端点表。
      '_kPublicRoutes',
      '_capabilitiesBase',
      'handleMangaOcrRequest(',
      'handleHostJobRequest(',
      'handleHostDownloadRequest(',
      'handleHostTorrentEngineRequest(',
      'handleHostAssistantRequest(',
      'handleHostSubscriptionRequest(',
      'HostAssistantSessions? _assistant',
      'HostJobManager? _hostJobs',
      '_VideoStreamToken> _videoStreamTokens',
    ]) {
      expect(server.contains(banned), isFalse, reason: banned);
    }
  });
}
