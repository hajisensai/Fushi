/// 流式应答（SSE）的解码与拼装：三家协议的流式事件各自拼回**与非流式一模一样的
/// 应答体**，之后的解析（正文、工具调用、停止原因、用量、思考块回放）全走各家
/// 适配器已有的 `parse*`，流式与非流式不会各说各话。
///
/// 为什么要流式：非流式下一次请求只有「整份应答到了」这一个进度信号，「服务端挂着
/// 不回」和「模型还在写」分不出来，时限只能按「最低生成速度 × 输出上限」去猜
/// （拍板 pr4327-ask1 选 a）。流式下每收到一个字节就续期，判活只看「多久没动静」
/// （[AiChatClient] 的 `_readStreamed`）。
library;

import 'dart:convert';

/// 一条 SSE 事件：`event:` 行（没有为 null）与 `data:` 行按换行相接的内容。
typedef AiSseEvent = ({String? event, String data});

/// 增量 SSE 解码器（WHATWG「server-sent events」的解析规则）：字节按到达顺序喂进
/// [add]，返回这一块里凑齐的事件。注释行（`:` 开头，常用作心跳）不产生事件，`id:` /
/// `retry:` 与本用途无关，忽略。
class AiSseDecoder {
  final StringBuffer _pending = StringBuffer();
  final ByteConversionSink _utf8;
  final StringBuffer _decoded;
  String? _event;
  final List<String> _data = <String>[];

  AiSseDecoder._(this._decoded, this._utf8);

  factory AiSseDecoder() {
    final StringBuffer decoded = StringBuffer();
    final ByteConversionSink sink = const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(_StringBufferSink(decoded));
    return AiSseDecoder._(decoded, sink);
  }

  /// 喂一块字节，返回这块里凑齐的事件（可能为空：一个事件跨了几块）。
  List<AiSseEvent> add(List<int> bytes) {
    _utf8.add(bytes);
    return _drain(flush: false);
  }

  /// 流结束：没以空行收尾的最后一个事件也交出去（有的服务端最后不补空行）。
  List<AiSseEvent> close() {
    _utf8.close();
    final List<AiSseEvent> out = _drain(flush: true);
    if (_data.isNotEmpty) out.add(_dispatch());
    return out;
  }

  List<AiSseEvent> _drain({required bool flush}) {
    _pending.write(_decoded.toString());
    _decoded.clear();
    final String text = _pending.toString();
    _pending.clear();
    final List<AiSseEvent> out = <AiSseEvent>[];
    int start = 0;
    for (int i = 0; i < text.length; i++) {
      final int c = text.codeUnitAt(i);
      if (c != 0x0A && c != 0x0D) continue;
      // `\r` 落在块尾时还不知道后面是不是 `\n`：留到下一块再判。
      if (c == 0x0D && i + 1 == text.length && !flush) break;
      _line(text.substring(start, i), out);
      if (c == 0x0D && i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) {
        i++;
      }
      start = i + 1;
    }
    final String rest = text.substring(start);
    if (flush) {
      if (rest.isNotEmpty) _line(rest, out);
    } else {
      _pending.write(rest);
    }
    return out;
  }

  void _line(String line, List<AiSseEvent> out) {
    if (line.isEmpty) {
      if (_data.isNotEmpty) out.add(_dispatch());
      _event = null;
      return;
    }
    if (line.startsWith(':')) return;
    final int colon = line.indexOf(':');
    final String field = colon < 0 ? line : line.substring(0, colon);
    String value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _event = value;
      case 'data':
        _data.add(value);
    }
  }

  AiSseEvent _dispatch() {
    final AiSseEvent event = (event: _event, data: _data.join('\n'));
    _event = null;
    _data.clear();
    return event;
  }
}

class _StringBufferSink implements Sink<String> {
  _StringBufferSink(this._out);

  final StringBuffer _out;

  @override
  void add(String data) => _out.write(data);

  @override
  void close() {}
}

/// 一家协议的流式拼装器：一次请求一个，按顺序喂事件，最后 [finish] 拿到与这家
/// 非流式应答同形的应答体。
abstract interface class AiWireStreamAccumulator {
  /// 喂一条事件。返回这条事件有没有带来模型**生成的内容**（正文、思考、工具调用
  /// 参数）：判活据此从「等第一口输出」切到「输出之间的停顿」。流里报错（Anthropic
  /// 的 `event: error`、OpenAI / Gemini 的 `{"error": …}`）抛 [AiWireStreamError]；
  /// 数据不是 JSON 抛 [FormatException]。
  bool add(AiSseEvent event);

  /// 到目前为止收到的内容算怎么收尾（流结束时由调用层问一次）。
  AiWireStreamEnd get end;

  /// 拼好的应答体，与这家非流式应答同形。
  Map<Object?, Object?> finish();
}

/// 一条流的收尾状态。传输层在应答写到一半时也可能**干净地**结束（代理超时、上游
/// 掉线后网关照常收尾），不抛任何异常，只能从协议内容上看出来（BUG-6318）。
enum AiWireStreamEnd {
  /// 收到了这家协议的结束标记（OpenAI `finish_reason` / `[DONE]`、Anthropic
  /// `stop_reason` / `message_stop`、Gemini `finishReason` / `blockReason`），
  /// 工具参数也是整的。
  marked,

  /// 没有结束标记，但收到的内容本身看不出缺口。个别兼容端点从不发结束标记，所以
  /// 单凭这一点不能判失败；同一端点以前发过标记时才是断流（调用层判）。
  unmarked,

  /// 内容自己就证明没写完：工具参数停在半截 JSON、内容块开了没关。
  broken,
}

/// 流在应答写完之前就干净地结束了。调用层按传输失败（`network_error`，临时性、
/// 会重试）处理。
class AiWireStreamIncompleteException implements Exception {
  const AiWireStreamIncompleteException();

  @override
  String toString() => 'AiWireStreamIncompleteException';
}

/// [raw] 是不是一份完整的 JSON（半截工具参数解不开）。
bool isAiCompleteJson(String raw) {
  try {
    jsonDecode(raw);
    return true;
  } on FormatException {
    return false;
  }
}

/// 流里报的错（应答头已经是 200，错误跟在事件里）：按这家协议的错误类型折成等价
/// 的 HTTP 状态码 + 错误体，由调用层与 ≥400 应答走同一套归类（`classifyAiHttpFailure`），
/// 过载 / 限流 / 上下文超长 / 余额不足的判定不因为「错在流里」而走样。
class AiWireStreamError implements Exception {
  const AiWireStreamError(this.statusCode, this.body);

  final int statusCode;

  /// 错误事件的原始 JSON（只用来找特征词，绝不透出）。
  final Map<Object?, Object?> body;

  @override
  String toString() => 'AiWireStreamError($statusCode)';
}

/// 把 SSE 的 `data` 解成 JSON 对象。OpenAI 的结束标记 `[DONE]` 与空数据为 null；
/// 其余不是 JSON 对象的数据抛 [FormatException]（调用层报 `bad_response`）——
/// 静默跳过会把一段正文悄悄丢掉。
Map<Object?, Object?>? aiSseJson(String data) {
  final String trimmed = data.trim();
  if (trimmed.isEmpty || trimmed == '[DONE]') return null;
  final Object? decoded = jsonDecode(trimmed);
  if (decoded is! Map) {
    throw const FormatException('SSE data is not a JSON object');
  }
  return decoded;
}

/// `{"error": {...}}` 形状的流内错误（OpenAI 兼容 / Gemini）：`error.code` 是数字
/// 状态码时用它（Gemini 给 429 / 503 等），否则按 500。
AiWireStreamError? aiStreamErrorOf(Map<Object?, Object?> chunk) {
  final Object? error = chunk['error'];
  if (error == null) return null;
  final Object? code = error is Map ? error['code'] : null;
  final int status = code is int && code >= 400 && code < 600 ? code : 500;
  return AiWireStreamError(status, chunk);
}
