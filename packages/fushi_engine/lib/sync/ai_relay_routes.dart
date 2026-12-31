/// `/api/ai/relay/*` 的 shelf 路由 + 主机开关（「允许已配对设备使用本机 AI」）。
///
/// wire 形状与语义见 `package:fushi_engine/ai/ai_relay.dart` 文件头。鉴权由
/// `FushiSyncServer` 的 middleware 统一做（与其它 `/api/*` 同一道门）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:shelf/shelf.dart' as shelf;

/// 主机开关的偏好键（设备本地，不随备份跨设备：「这台机器的 AI 额度给不给别的设备
/// 用」是这台机器主人的决定）。
const String kInterconnectAiRelayEnabledPref = 'interconnect_ai_relay_enabled';

/// 读主机开关。默认**开**：与「AI 下视频 / AI 助手整场交给主机办」同一口径——那两条
/// 路已经默认让已配对设备花本机的 AI 额度，这里只是把同一份能力开放给其余 AI 功能；
/// 对端不发请求就一次也不会调。不想分享的主人显式关掉。
bool readInterconnectAiRelayEnabled(PrefStore? prefs) {
  if (prefs == null) return true;
  final Object? raw = prefs.getPref(
    kInterconnectAiRelayEnabledPref,
    defaultValue: true,
  );
  if (raw is bool) return raw;
  // `preferences` 表存过字符串化的 bool（不同写入路径），读侧一并认。
  if (raw is String) return raw.toLowerCase() != 'false';
  return true;
}

/// shelf_io 的「不缓冲输出」上下文键：应答体每一块写出即发。也是 gzip 中间件
/// 放过流式应答的判据（`FushiSyncServer._gzipTextMiddleware`）。
const String kShelfIoBufferOutput = 'shelf.io.buffer_output';

shelf.Response _json(Map<String, Object?> body) => shelf.Response.ok(
  jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

/// 处理一次 `/api/ai/relay/*` 请求。[enabled] 是此刻的主机开关（每个请求现读）。
Future<shelf.Response> handleAiRelayRequest(
  AiRelayHostService service,
  shelf.Request request,
  String method,
  String reqPath, {
  required bool enabled,
}) async {
  if (reqPath != kAiRelayProvidersPath && reqPath != kAiRelayChatPath) {
    return shelf.Response.notFound('Unknown AI relay route');
  }
  if (method != 'POST') return shelf.Response(405);
  if (!enabled) {
    return _json(const <String, Object?>{
      'ok': false,
      'error': kAiRelayDisabled,
    });
  }
  final Map<String, Object?> body;
  try {
    final String text = await readBoundedBodyString(request);
    final Object? decoded = text.trim().isEmpty
        ? <String, Object?>{}
        : jsonDecode(text);
    if (decoded is! Map) throw const FormatException('object body required');
    body = decoded.cast<String, Object?>();
  } on FormatException {
    return _json(const <String, Object?>{
      'ok': false,
      'error': kAiRelayBadRequest,
    });
  }
  if (reqPath == kAiRelayProvidersPath) {
    return _json(service.providersReply());
  }
  return _heartbeatJson((Future<void> cancelled) async {
    try {
      return await service.chatReply(body, cancelled: cancelled);
    } on FormatException {
      return const <String, Object?>{'ok': false, 'error': kAiRelayBadRequest};
    }
  });
}

/// 心跳字节：JSON 前导空白，任何 JSON 解析器都跳过。
const List<int> _kHeartbeat = <int>[0x20];

/// 边算边回的 JSON 应答：应答头与第一个心跳立刻发出，之后每
/// [kAiRelayHeartbeatInterval] 一个空格，[compute] 完成时写 JSON 本体收尾。请求方
/// 据此按「多久没收到字节」判活（见 `ai_relay.dart` 文件头），不必猜主机要算多久。
///
/// 请求方断开（应答体订阅被取消）时 `cancelled` 完成，[compute] 应放弃在途的上游
/// 请求。`shelf.io.buffer_output: false` 让每个心跳立即上线；同一标记也让 gzip 中间件
/// 放过这个应答（压缩要攒齐整个体，心跳就到不了）。
shelf.Response _heartbeatJson(
  Future<Map<String, Object?>> Function(Future<void> cancelled) compute,
) {
  final Completer<void> cancelled = Completer<void>();
  // [compute] 等应答体被订阅才跑，那时已经不在请求的 zone 里了。
  final Future<Map<String, Object?>> Function() work = AiCallContext.bound(
    () => compute(cancelled.future),
  );
  Timer? heartbeat;
  late final StreamController<List<int>> out;
  void stop() {
    heartbeat?.cancel();
    if (!cancelled.isCompleted) cancelled.complete();
  }

  out = StreamController<List<int>>(
    onListen: () {
      out.add(_kHeartbeat);
      heartbeat = Timer.periodic(
        kAiRelayHeartbeatInterval,
        (_) => out.add(_kHeartbeat),
      );
      work().then<void>(
        (Map<String, Object?> reply) {
          heartbeat?.cancel();
          if (out.isClosed) return;
          out.add(utf8.encode(jsonEncode(reply)));
          out.close().ignore();
        },
        onError: (Object error, StackTrace stack) {
          heartbeat?.cancel();
          if (out.isClosed) return;
          out.addError(error, stack);
          out.close().ignore();
        },
      );
    },
    onCancel: stop,
  );
  return shelf.Response.ok(
    out.stream,
    headers: const <String, String>{'Content-Type': 'application/json'},
    context: const <String, Object>{kShelfIoBufferOutput: false},
  );
}
