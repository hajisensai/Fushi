/// `/api/assistant` 的 shelf 路由。判门在互联端点表上（[HostAssistantInterconnectModule.routes]）：
/// 会话路由收任一有效凭据，会话历史整棵子树只收已配对设备（表上的 `pairedPeer` 门）。
///
/// ```
/// POST   /api/assistant/sessions                 {feature, locale, resume?} → {id, revision, view}
/// GET    /api/assistant/sessions/<id>?after=&wait=  长轮询          → {id, revision, view}
/// POST   /api/assistant/sessions/<id>/actions    {type, ...}      → {id, revision, view}
/// DELETE /api/assistant/sessions/<id>
///
/// // 远端会话历史（BUG-4067，能力位 `agentHistory` ≥ 1 才有；只对已配对设备）
/// GET    /api/assistant/history?feature=          → {sessions: [{id, title, createdAt, updatedAt, tokens}]}
/// PATCH  /api/assistant/history/<sid>             {feature, title} → {ok}
/// DELETE /api/assistant/history/<sid>?feature=    → {ok}
/// ```
///
/// 开不了会话（host 没指派 AI / 下载没配好 / 要续接的会话正被别处打开着）→ 409
/// `{reason}`；会话不存在 → 404。历史路由：共享口令 / 认不出的设备 → 403
/// `{error: paired_peer_required}`（端点表判，先于任何参数校验）；会话不在或不是这台设备发起的 → 404
/// （不区分）。`POST sessions` 带 `resume` 同样要已配对设备——这一条由请求体决定，路由的门判不了，
/// handler 读出 `resume` 后在门产出的凭证上判（[InterconnectCaller.requirePairedPeer]），表回同一种 403。
///
/// 兼容：老 host 没有 `history` 路由也不认 `resume` 字段——客户端只在能力位宣告了
/// `agentHistory` 时才发它们；老客户端从不发，行为同升级前。
library;

import 'dart:convert';

import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:shelf/shelf.dart' as shelf;

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

Future<Map<String, Object?>?> _readObject(shelf.Request request) async {
  final String text = await readBoundedBodyString(request);
  if (text.trim().isEmpty) return <String, Object?>{};
  final Object? decoded = jsonDecode(text);
  if (decoded is! Map) return null;
  return decoded.map(
    (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
  );
}

bool _badId(String id) => id.isEmpty || id.contains('..') || id.contains('/');

List<String> _segments(String reqPath) => reqPath
    .substring('/api/assistant'.length)
    .split('/')
    .where((String s) => s.isNotEmpty)
    .map(Uri.decodeComponent)
    .toList(growable: false);

/// 会话与历史两组路由共用的错误翻译。「要已配对设备」在进服务之前就已经在门的凭证上判过（历史路由的
/// `pairedPeer` 门、续接的 [InterconnectCaller.requirePairedPeer]）；服务再抛 [HostAssistantPeerRequired]
/// 只剩一种情况——判门之后这台设备在配对表里被吊销了，照样交回表回同一种拒绝。
Future<shelf.Response> _translating(
  Future<shelf.Response> Function() run,
) async {
  try {
    return await run();
  } on HostAssistantUnavailable catch (e) {
    return _json(<String, Object?>{'reason': e.reason}, status: 409);
  } on HostAssistantPeerRequired {
    throw const InterconnectPairedPeerRequired();
  } on HostAssistantHistoryNotFound {
    return shelf.Response.notFound('No such session');
  } on ArgumentError catch (e) {
    return shelf.Response(400, body: '${e.message}');
  } on FormatException catch (e) {
    return shelf.Response(400, body: e.message);
  }
}

/// `/api/assistant/sessions*`（`/api/assistant/history*` 是另一条路由：[handleHostAssistantHistoryRequest]）。
Future<shelf.Response> handleHostAssistantRequest(
  HostAssistantSessions sessions,
  shelf.Request request,
  String method,
  String reqPath,
  InterconnectCaller caller,
) {
  final List<String> seg = _segments(reqPath);
  return _translating(() async {
    if (seg.isEmpty || seg.first != 'sessions') {
      return shelf.Response.notFound('Unknown assistant route');
    }
    if (seg.length == 1) {
      if (method != 'POST') return shelf.Response(405);
      final Map<String, Object?>? body = await _readObject(request);
      if (body == null) {
        return shelf.Response(400, body: 'JSON object body required');
      }
      final String feature = (body['feature'] ?? '').toString().trim();
      if (feature.isEmpty) return shelf.Response(400, body: 'Missing feature');
      final String locale = (body['locale'] ?? '').toString().trim();
      final Object? resume = body['resume'];
      if (resume != null && (resume is! String || _badId(resume))) {
        return shelf.Response(400, body: 'resume must be a session id');
      }
      // 会话归属（BUG-4067）：够已配对设备信任级的才算「哪台设备」发起的；共享口令 / legacy 行 / 老
      // client 是匿名调用方——能开会话。续接存档会话则**必须**是已配对设备：这条要求由请求体决定，在门
      // 产出的凭证上判，不够就由表回 403，进不了服务。
      final InterconnectPairedCaller? peer = resume == null
          ? await caller.asPairedPeer()
          : await caller.requirePairedPeer();
      return _json(
        await sessions.open(
          feature,
          locale: locale,
          caller: peer == null
              ? HostAssistantCaller.anonymous
              : HostAssistantCaller(peerToken: peer.peerToken),
          resume: resume as String?,
        ),
      );
    }
    final String id = seg[1];
    if (_badId(id)) return shelf.Response(400);
    if (seg.length == 2) {
      if (method == 'DELETE') {
        final bool closed = await sessions.close(id);
        if (!closed) return shelf.Response.notFound('No such session');
        return _json(const <String, Object?>{'ok': true});
      }
      if (method != 'GET') return shelf.Response(405);
      final Map<String, String> query = request.url.queryParameters;
      final int? after = int.tryParse(query['after'] ?? '');
      final int waitSeconds = int.tryParse(query['wait'] ?? '') ?? 0;
      final Map<String, Object?>? envelope = await sessions.read(
        id,
        after: after,
        wait: Duration(seconds: waitSeconds.clamp(0, 60)),
      );
      if (envelope == null) return shelf.Response.notFound('No such session');
      return _json(envelope);
    }
    if (seg.length == 3 && seg[2] == 'actions') {
      if (method != 'POST') return shelf.Response(405);
      final Map<String, Object?>? body = await _readObject(request);
      if (body == null) {
        return shelf.Response(400, body: 'JSON object body required');
      }
      final Map<String, Object?>? envelope = await sessions.act(id, body);
      if (envelope == null) return shelf.Response.notFound('No such session');
      return _json(envelope);
    }
    return shelf.Response.notFound('Unknown assistant route');
  });
}

/// `/api/assistant/history*`：[caller] 是已配对设备（端点表上这条路由的门保证）。
Future<shelf.Response> handleHostAssistantHistoryRequest(
  HostAssistantSessions sessions,
  shelf.Request request,
  String method,
  String reqPath,
  HostAssistantCaller caller,
) {
  final List<String> seg = _segments(reqPath);
  return _translating(
    () => _handleHistory(sessions, request, method, seg, caller),
  );
}

Future<shelf.Response> _handleHistory(
  HostAssistantSessions sessions,
  shelf.Request request,
  String method,
  List<String> seg,
  HostAssistantCaller caller,
) async {
  if (seg.length == 1) {
    if (method != 'GET') return shelf.Response(405);
    final String feature = (request.url.queryParameters['feature'] ?? '')
        .trim();
    if (feature.isEmpty) return shelf.Response(400, body: 'Missing feature');
    return _json(<String, Object?>{
      'sessions': await sessions.listHistory(feature, caller),
    });
  }
  if (seg.length != 2) {
    return shelf.Response.notFound('Unknown assistant route');
  }
  final String id = seg[1];
  if (_badId(id)) return shelf.Response(400);
  switch (method) {
    case 'PATCH':
      final Map<String, Object?>? body = await _readObject(request);
      if (body == null) {
        return shelf.Response(400, body: 'JSON object body required');
      }
      final String feature = (body['feature'] ?? '').toString().trim();
      final Object? title = body['title'];
      if (feature.isEmpty) return shelf.Response(400, body: 'Missing feature');
      if (title is! String || title.trim().isEmpty) {
        return shelf.Response(400, body: 'title must be a non-empty string');
      }
      await sessions.renameHistory(feature, id, title, caller);
      return _json(const <String, Object?>{'ok': true});
    case 'DELETE':
      final String feature = (request.url.queryParameters['feature'] ?? '')
          .trim();
      if (feature.isEmpty) return shelf.Response(400, body: 'Missing feature');
      await sessions.deleteHistory(feature, id, caller);
      return _json(const <String, Object?>{'ok': true});
    default:
      return shelf.Response(405);
  }
}

/// AI 助手会话（手机把一句话交给电脑的 AI 去办）的互联模块（`/api/assistant*` + 能力位 `assistant`）。
class HostAssistantInterconnectModule extends InterconnectHostModule {
  HostAssistantInterconnectModule(HostAssistantProvider? provider)
    : sessions = provider == null ? null : HostAssistantSessions(provider);

  final HostAssistantSessions? sessions;

  @override
  String get name => 'assistant';

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability('assistant', capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async => sessions?.capability();

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    // 会话历史（BUG-4067）整棵子树只对已配对设备：门声明在表上，共享口令 / 认不出的设备进不了 handler。
    InterconnectRoute.on<InterconnectPairedCaller, HostAssistantSessions>(
      const InterconnectPath.subtree('/api/assistant/history'),
      feature: feature,
      gate: InterconnectGate.pairedPeer(),
      handler: handleHistory,
    ),
    InterconnectRoute.on<InterconnectCaller, HostAssistantSessions>(
      const InterconnectPath.subtree('/api/assistant'),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，handler 收到的会话表恒非空。
  late final InterconnectFeature<HostAssistantSessions> feature =
      InterconnectFeature<HostAssistantSessions>('assistant', () => sessions);

  Future<shelf.Response> handleHistory(
    InterconnectRequest request,
    InterconnectPairedCaller caller,
    HostAssistantSessions s,
  ) => handleHostAssistantHistoryRequest(
    s,
    request.raw,
    request.method.toUpperCase(),
    request.path,
    HostAssistantCaller(peerToken: caller.peerToken),
  );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    HostAssistantSessions s,
  ) => handleHostAssistantRequest(
    s,
    request.raw,
    request.method.toUpperCase(),
    request.path,
    caller,
  );

  @override
  Future<void> dispose() async => sessions?.dispose();
}
