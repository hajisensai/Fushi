/// 限时远程调试的互联模块（拍板台 Q-VhIhw-1v；`/api/debug/*` + 能力位 `remoteDebug`）。
///
/// ```
/// GET  /api/debug/status   本机只读状态            门：已配对设备 + 本机窗口开着
/// GET  /api/debug/logs     本机日志一页（游标分页）  门：已配对设备 + 本机窗口开着
/// POST /api/debug/inbox    client 推自己的日志进来   门：已配对设备
/// ```
///
/// 「窗口开着」不在 handler 里判：它就是 [RemoteDebugInterconnectModule.feedFeature] 的
/// 「装没装」——窗口关着（含到点自动关）时功能对象取不到，端点表回 404 `not_available`、
/// 能力位里 `feed` 为 false。到点那一刻起任何请求都拿不到日志，不靠定时器。
///
/// 门用 [InterconnectGate.pairedPeer]：只收已配对设备自己的专属凭据，host 的共享口令
/// 不行（复用互联配对鉴权，拍板原文）。
///
/// 路由不在这里手写：JSON 端点是 [buildRemoteDebugInterconnectOps] 按
/// [InterconnectRemoteDebugOps] 声明绑出来的。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_window.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:shelf/shelf.dart' as shelf;

/// 宿主给远程调试模块的东西（app 实现；无头服务端不提供）。
abstract interface class RemoteDebugHost {
  /// 本机的调试窗口（开没开的唯一判据）。
  RemoteDebugWindow get window;

  /// 本机日志一页。
  RemoteDebugLogPage readLog({
    required int after,
    String? clientEpoch,
    int? limit,
  });

  /// 本机只读状态（版本、平台、运行时长、错误计数……）。窗口相关的键由
  /// [remoteDebugStatusOf] 补，宿主不必填。
  Future<Map<String, Object?>> status();

  /// client 推来的日志。
  RemoteDebugInbox get inbox;
}

/// 本机状态 + 窗口到期时刻 + 日志 epoch（拉与推共用这一份拼法）。
Future<Map<String, Object?>> remoteDebugStatusOf(RemoteDebugHost host) async {
  final Map<String, Object?> base = await host.status();
  final DateTime? expiresAt = host.window.expiresAt;
  return <String, Object?>{
    ...base,
    kRemoteDebugExpiresAtKey: expiresAt?.toUtc().toIso8601String(),
    kRemoteDebugEpochKey: host.readLog(after: 0, limit: 1).epoch,
  };
}

/// 互联这一面的操作实现（[caller] 是端点表的门认出来的已配对设备）。
List<FushiOp> buildRemoteDebugInterconnectOps(
  RemoteDebugHost host,
  InterconnectPairedCaller caller,
) => <FushiOp>[
  InterconnectRemoteDebugOps.status.bind(
    handler: (OpArgs args) => remoteDebugStatusOf(host),
  ),
  InterconnectRemoteDebugOps.logs.bind(
    handler: (OpArgs args) async => host
        .readLog(
          after: args.integer(RemoteDebugOps.after) ?? 0,
          clientEpoch: args.text(RemoteDebugOps.epoch),
          limit: args.integer(RemoteDebugOps.limit),
        )
        .toJson(),
  ),
  InterconnectRemoteDebugOps.inbox.bind(
    handler: (OpArgs args) async {
      final RemoteDebugPushBatch? batch =
          RemoteDebugPushBatch.fromJson(<String, Object?>{
            'epoch': args.text(InterconnectRemoteDebugOps.pushEpoch),
            'device': args.text(InterconnectRemoteDebugOps.pushDevice),
            'status': args.object(InterconnectRemoteDebugOps.pushStatus),
            'records': args.objects(InterconnectRemoteDebugOps.pushRecords),
            'dropped': args.integer(InterconnectRemoteDebugOps.pushDropped),
          });
      if (batch == null) {
        throw const CtlFailure.badRequest('invalid remote debug batch');
      }
      final bool firstPush = host.inbox.peers.every(
        (RemoteDebugPeerFeed f) => f.device != batch.device,
      );
      final RemoteDebugPeerFeed feed = host.inbox.accept(
        caller.peerIdentity,
        batch,
      );
      if (firstPush) {
        engineLog.logDiagnostic(
          'RemoteDebug',
          'inbox: ${batch.device} started pushing logs (feed ${feed.id})',
        );
      }
      return <String, Object?>{'ok': true, 'accepted': batch.records.length};
    },
  ),
];

/// 互联模块。[host] 为 null = 本 host 不提供（端点 404、能力位不出现）。
class RemoteDebugInterconnectModule extends InterconnectHostModule {
  RemoteDebugInterconnectModule(this.host);

  final RemoteDebugHost? host;

  @override
  String get name => 'remoteDebug';

  /// 本机日志 / 状态：窗口开着才「装着」。
  late final InterconnectFeature<RemoteDebugHost> feedFeature =
      InterconnectFeature<RemoteDebugHost>(
        'remoteDebugFeed',
        () => switch (host) {
          final RemoteDebugHost h when h.window.isOpen => h,
          _ => null,
        },
      );

  /// 收件箱：宿主接了就收（推送方自己的窗口是它那边的事）。
  late final InterconnectFeature<RemoteDebugHost> inboxFeature =
      InterconnectFeature<RemoteDebugHost>('remoteDebugInbox', () => host);

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability(kRemoteDebugCapability, capability),
  ];

  /// `{feed, inbox, expiresAt?}`；宿主没接 = null（键不出现）。
  Future<Object?> capability() async {
    final RemoteDebugHost? h = host;
    if (h == null) return null;
    final DateTime? expiresAt = h.window.expiresAt;
    return <String, Object?>{
      'feed': expiresAt != null,
      'inbox': true,
      if (expiresAt != null)
        kRemoteDebugExpiresAtKey: expiresAt.toUtc().toIso8601String(),
    };
  }

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    for (final OpSpec spec in <OpSpec>[
      InterconnectRemoteDebugOps.status,
      InterconnectRemoteDebugOps.logs,
    ])
      InterconnectRoute.on<InterconnectPairedCaller, RemoteDebugHost>(
        InterconnectPath.exact(spec.pattern),
        feature: feedFeature,
        gate: InterconnectGate.pairedPeer(),
        handler: _handle,
        methods: <String>{spec.method},
      ),
    InterconnectRoute.on<InterconnectPairedCaller, RemoteDebugHost>(
      InterconnectPath.exact(InterconnectRemoteDebugOps.inbox.pattern),
      feature: inboxFeature,
      gate: InterconnectGate.pairedPeer(),
      handler: _handle,
      methods: <String>{InterconnectRemoteDebugOps.inbox.method},
    ),
  ];

  /// 每个请求按门认出的调用方现绑一份操作（三条，便宜）：收件箱要知道是谁推的。
  Future<shelf.Response> _handle(
    InterconnectRequest request,
    InterconnectPairedCaller caller,
    RemoteDebugHost h,
  ) {
    final List<CtlRoute> routes = <CtlRoute>[
      for (final FushiOp op in buildRemoteDebugInterconnectOps(h, caller))
        op.route,
    ];
    return CtlShelfDispatcher(
      origin: CtlCallOrigin.app,
      routes: () => routes,
      presenter: const _RemoteDebugPresenter(),
    ).handle(request.raw, path: request.raw.requestedUri.path);
  }
}

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  },
);

shelf.Response _error(int status, String code, String? message) => _json(
  <String, Object?>{'reason': code, 'code': code, 'message': message ?? code},
  status: status,
);

/// 线上形状：成功体原样 JSON；错误 `{reason, code, message}`（同订阅模块）。
class _RemoteDebugPresenter extends CtlShelfPresenter {
  const _RemoteDebugPresenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    if (route.method != 'POST') return <String, Object?>{};
    final String text = await readBoundedBodyString(
      request,
      maxBytes: kRemoteDebugInboxBodyMaxBytes,
    );
    if (text.trim().isEmpty) return <String, Object?>{};
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('JSON object body required');
    }
    return Map<String, Object?>.from(decoded);
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) =>
      _json(result ?? const <String, Object?>{'ok': true});

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => switch (error) {
    final CtlFailure f => _error(f.status, f.code, f.message),
    final FormatException e => _error(400, 'bad_request', e.message),
    _ => Error.throwWithStackTrace(error, stack),
  };

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => pathKnown
      ? _error(405, 'method_not_allowed', '$method $path')
      : _error(404, 'not_found', 'Unknown debug route');

  @override
  shelf.Response notReady(CtlRoute route) =>
      _error(409, 'not_ready', 'not_ready');
}
