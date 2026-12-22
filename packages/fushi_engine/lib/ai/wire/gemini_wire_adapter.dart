/// Google Gemini generateContent 协议（`POST {baseUrl}/models/{model}:generateContent`）。
/// key 走 query 参数，不进 header。
library;

import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/wire/ai_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';

/// Gemini `functionDeclarations[].parameters` 不认的 JSON Schema 关键字。
///
/// Gemini 只收 OpenAPI 3 schema 的一个子集，带上这些键整个请求 400。
const Set<String> _kGeminiUnsupportedSchemaKeys = <String>{
  'additionalProperties',
  r'$schema',
  r'$id',
  r'$comment',
  'default',
  'examples',
};

/// 把一份 JSON Schema 净化成 Gemini 认的形状：递归去掉
/// [_kGeminiUnsupportedSchemaKeys]。
///
/// 只剥 **schema 关键字**：`properties` 底下的键是参数名（参数完全可以叫
/// `default`），只递归它们的值；`items` / `anyOf` / `oneOf` / `allOf` 的元素按
/// 子 schema 递归。只对 Gemini 用，另两家原样发。
Map<String, Object?> sanitizeGeminiToolSchema(Map<Object?, Object?> schema) {
  Object? sub(Object? value) =>
      value is Map ? sanitizeGeminiToolSchema(value) : value;
  final Map<String, Object?> out = <String, Object?>{};
  for (final MapEntry<Object?, Object?> e in schema.entries) {
    final Object? key = e.key;
    if (key is! String || _kGeminiUnsupportedSchemaKeys.contains(key)) {
      continue;
    }
    final Object? value = e.value;
    out[key] = switch (key) {
      'properties' when value is Map => <String, Object?>{
        for (final MapEntry<Object?, Object?> p in value.entries)
          '${p.key}': sub(p.value),
      },
      'items' => value is List ? value.map(sub).toList() : sub(value),
      'anyOf' ||
      'oneOf' ||
      'allOf' when value is List => value.map(sub).toList(),
      _ => value,
    };
  }
  return out;
}

class GeminiWireAdapter implements AiWireAdapter {
  const GeminiWireAdapter();

  /// key 走 query 参数（见 [chatRequest] / [modelsUri]），不进 header。
  @override
  Map<String, String> headers(String key) => <String, String>{
    'content-type': 'application/json',
  };

  @override
  AiWireRequest chatRequest({
    required AiProviderConfig provider,
    required String key,
    required List<AiChatMessage> messages,
    required int maxTokens,
    required List<AiChatToolSpec> tools,
    required bool streamUsage,
  }) {
    final String system = aiSystemText(messages);
    return (
      // 流式端点；`alt=sse` 让它按 SSE 吐块（不带时回一整个 JSON 数组，等写完才到）。
      // 每块都带 `usageMetadata`，不需要另要用量。
      uri: resolveAiUri(
        provider.baseUrl,
        'models/${provider.model}:streamGenerateContent',
      ).replace(queryParameters: <String, String>{'alt': 'sse', 'key': key}),
      payload: <String, Object?>{
        if (system.isNotEmpty)
          'systemInstruction': <String, Object?>{
            'parts': <Map<String, String>>[
              <String, String>{'text': system},
            ],
          },
        'contents': _contents(messages),
        if (tools.isNotEmpty)
          'tools': <Map<String, Object?>>[
            <String, Object?>{
              'functionDeclarations': <Map<String, Object?>>[
                for (final AiChatToolSpec tool in tools)
                  <String, Object?>{
                    'name': tool.name,
                    'description': tool.description,
                    'parameters': sanitizeGeminiToolSchema(tool.parameters),
                  },
              ],
            },
          ],
        'generationConfig': <String, Object?>{'maxOutputTokens': maxTokens},
      },
    );
  }

  /// contents：普通消息形状与以往逐字相同；工具调用回放成 model 回合的
  /// `functionCall` part（带回 `thoughtSignature`——Gemini 思考模型缺了它会拒收
  /// 回放的工具调用）；连续的 tool result 合进同一条 user 回合的
  /// `functionResponse` part（按 name 配对）。
  static List<Map<String, Object?>> _contents(List<AiChatMessage> messages) {
    final List<Map<String, Object?>> out = <Map<String, Object?>>[];
    List<Map<String, Object?>>? pendingResults;
    for (final AiChatMessage m in messages) {
      if (m.isSystem) continue;
      if (m.isToolResult) {
        if (pendingResults == null) {
          pendingResults = <Map<String, Object?>>[];
          out.add(<String, Object?>{'role': 'user', 'parts': pendingResults});
        }
        pendingResults.add(<String, Object?>{
          'functionResponse': <String, Object?>{
            'name': m.toolName,
            'response': <String, Object?>{
              'content': m.content,
              if (m.isError) 'error': true,
            },
          },
        });
        continue;
      }
      pendingResults = null;
      if (m.hasToolCalls) {
        out.add(<String, Object?>{
          'role': 'model',
          'parts': <Map<String, Object?>>[
            if (m.content.isNotEmpty) <String, Object?>{'text': m.content},
            for (final AiChatToolCall call in m.toolCalls)
              <String, Object?>{
                'functionCall': <String, Object?>{
                  'name': call.name,
                  'args': call.arguments,
                },
                if (call.providerMeta['thoughtSignature'] != null)
                  'thoughtSignature': call.providerMeta['thoughtSignature'],
              },
          ],
        });
        continue;
      }
      out.add(<String, Object?>{
        // Gemini 管 assistant 叫 model。
        'role': m.role == 'assistant' ? 'model' : 'user',
        'parts': <Map<String, Object?>>[
          for (final AiChatImage image in m.images)
            <String, Object?>{
              'inline_data': <String, String>{
                'mime_type': image.mimeType,
                'data': image.base64Data,
              },
            },
          <String, Object?>{'text': m.content},
        ],
      });
    }
    return out;
  }

  @override
  String get replyKey => 'candidates';

  static Map<Object?, Object?>? _firstCandidate(Map<Object?, Object?> body) {
    final Object? candidates = body['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final Object? first = candidates.first;
    return first is Map ? first : null;
  }

  @override
  String? parseText(Map<Object?, Object?> body) {
    final Object? content = _firstCandidate(body)?['content'];
    if (content is! Map) return null;
    final Object? parts = content['parts'];
    if (parts is! List) return null;
    final StringBuffer text = StringBuffer();
    for (final Object? part in parts) {
      if (part is Map && part['text'] is String) {
        text.write(part['text'] as String);
      }
    }
    return text.toString();
  }

  /// `candidates[0].content.parts[*].functionCall`；同一 part 上的
  /// `thoughtSignature` 记进 [AiChatToolCall.providerMeta]，回放时原样带回。
  /// Gemini 不一定给 id（新版本才有 `functionCall.id`），没有就按本轮序号生成。
  @override
  List<AiChatToolCall> parseToolCalls(Map<Object?, Object?> body) {
    final Object? content = _firstCandidate(body)?['content'];
    if (content is! Map) return const <AiChatToolCall>[];
    final Object? parts = content['parts'];
    if (parts is! List) return const <AiChatToolCall>[];
    final List<AiChatToolCall> calls = <AiChatToolCall>[];
    for (final Object? part in parts) {
      if (part is! Map) continue;
      final Object? call = part['functionCall'];
      if (call is! Map) continue;
      final Object? name = call['name'];
      if (name is! String || name.isEmpty) continue;
      final Object? id = call['id'];
      final Object? args = call['args'];
      final Object? signature = part['thoughtSignature'];
      calls.add(
        AiChatToolCall(
          id: id is String && id.isNotEmpty ? id : 'call_${calls.length}',
          name: name,
          arguments: args is Map
              ? args.cast<String, Object?>()
              : <String, Object?>{},
          providerMeta: <String, Object?>{
            if (signature != null) 'thoughtSignature': signature,
          },
        ),
      );
    }
    return calls;
  }

  /// 安全过滤 / 禁止内容 / 屏蔽词表 / 敏感个人信息。
  @override
  Set<String> get refusalStopReasons => const <String>{
    'SAFETY',
    'PROHIBITED_CONTENT',
    'BLOCKLIST',
    'SPII',
  };

  /// 思考签名走 [AiChatToolCall.providerMeta]（`thoughtSignature`），不另存内容块。
  @override
  AiProviderContent? parseReplayContent(Map<Object?, Object?> body) => null;

  @override
  String? parseStopReason(Map<Object?, Object?> body) {
    final Object? reason = _firstCandidate(body)?['finishReason'];
    return reason is String ? reason : null;
  }

  @override
  String get truncatedStopReason => 'MAX_TOKENS';

  /// `promptTokenCount` 含 `cachedContentTokenCount`，减掉它记进缓存读；输出 =
  /// `candidatesTokenCount` + `thoughtsTokenCount`（思考按输出计费）。
  @override
  AiChatUsage? parseUsage(Map<Object?, Object?> body) {
    final Object? u = body['usageMetadata'];
    if (u is! Map) return null;
    final int? prompt = aiJsonInt(u['promptTokenCount']);
    final int? cached = aiJsonInt(u['cachedContentTokenCount']);
    final int? candidates = aiJsonInt(u['candidatesTokenCount']);
    final int? thoughts = aiJsonInt(u['thoughtsTokenCount']);
    final AiChatUsage usage = AiChatUsage(
      inputTokens: prompt == null
          ? null
          : cached == null
          ? prompt
          : (prompt - cached).clamp(0, prompt),
      outputTokens: candidates == null && thoughts == null
          ? null
          : (candidates ?? 0) + (thoughts ?? 0),
      cacheReadTokens: cached,
    );
    return usage.isEmpty ? null : usage;
  }

  @override
  Uri modelsUri(Uri baseUrl, String key) => resolveAiUri(
    baseUrl,
    'models',
  ).replace(queryParameters: <String, String>{'key': key});

  /// 载荷从不带推理档位字段（Gemini 的 thinking budget 不在 Fushi 的推理档位里）。
  @override
  bool acceptsReasoningEffort({required Uri baseUrl, required String model}) =>
      false;

  /// 不提供「关闭」：Gemini 的 thinking budget 不在 Fushi 的推理档位里。
  @override
  bool canDisableReasoning({required Uri baseUrl, required String model}) =>
      false;

  /// Gemini 协议没有语音转录端点。
  @override
  Uri? transcriptionUri(Uri baseUrl) => null;

  @override
  AiWireStreamAccumulator streamAccumulator() => _GeminiStreamAccumulator();

  /// Gemini 2.5 起的模型默认就思考，不请求 `includeThoughts` 时思考不进流，第一块
  /// 之前一直沉默；也没有心跳。
  @override
  bool mayThinkSilently(AiProviderConfig provider) => true;
}

/// `streamGenerateContent` 的块 → 非流式应答体：`candidates[0].content.parts`
/// 按到达顺序相接（相邻的纯文本片段并成一片，与非流式同形），`finishReason`、
/// `usageMetadata`（每块都是累计值）与 `promptFeedback` 取最后一次出现的。
class _GeminiStreamAccumulator implements AiWireStreamAccumulator {
  bool _sawCandidate = false;
  final List<Map<Object?, Object?>> _parts = <Map<Object?, Object?>>[];
  String? _role;
  String? _finishReason;
  final Map<Object?, Object?> _extra = <Object?, Object?>{};
  final Map<Object?, Object?> _top = <Object?, Object?>{};

  /// 提示词被拦时没有候选、也就没有 `finishReason`，`blockReason` 就是收尾。
  /// 函数调用整片到达，不会停在半截。
  @override
  AiWireStreamEnd get end {
    final Object? feedback = _top['promptFeedback'];
    final bool blocked = feedback is Map && feedback['blockReason'] != null;
    return _finishReason != null || blocked
        ? AiWireStreamEnd.marked
        : AiWireStreamEnd.unmarked;
  }

  @override
  bool add(AiSseEvent event) {
    final Map<Object?, Object?>? chunk = aiSseJson(event.data);
    if (chunk == null) return false;
    final AiWireStreamError? error = aiStreamErrorOf(chunk);
    if (error != null) throw error;
    for (final String key in const <String>[
      'usageMetadata',
      'promptFeedback',
      'modelVersion',
      'responseId',
    ]) {
      if (chunk[key] != null) _top[key] = chunk[key];
    }
    final Object? candidates = chunk['candidates'];
    if (candidates is! List || candidates.isEmpty) return false;
    final Object? first = candidates.first;
    if (first is! Map) return false;
    _sawCandidate = true;
    final Object? finish = first['finishReason'];
    if (finish is String && finish.isNotEmpty) _finishReason = finish;
    for (final MapEntry<Object?, Object?> e in first.entries) {
      if (e.key != 'content' && e.key != 'finishReason' && e.value != null) {
        _extra[e.key] = e.value;
      }
    }
    final Object? content = first['content'];
    if (content is! Map) return false;
    final Object? role = content['role'];
    if (role is String) _role = role;
    final Object? parts = content['parts'];
    if (parts is! List) return false;
    bool produced = false;
    for (final Object? part in parts) {
      if (part is! Map) continue;
      produced = true;
      final Map<Object?, Object?> copy = Map<Object?, Object?>.of(part);
      final Map<Object?, Object?>? last = _parts.isEmpty ? null : _parts.last;
      if (last != null && _isPlainText(last) && _isPlainText(copy)) {
        last['text'] = '${last['text']}${copy['text']}';
      } else {
        _parts.add(copy);
      }
    }
    return produced;
  }

  /// 只有 `text` 一个键的片段（思考签名、函数调用等带别的键的不并）。
  static bool _isPlainText(Map<Object?, Object?> part) =>
      part.length == 1 && part['text'] is String;

  @override
  Map<Object?, Object?> finish() => <Object?, Object?>{
    ..._top,
    if (_sawCandidate)
      'candidates': <Object?>[
        <Object?, Object?>{
          ..._extra,
          'content': <Object?, Object?>{
            'parts': _parts,
            'role': _role ?? 'model',
          },
          if (_finishReason != null) 'finishReason': _finishReason,
        },
      ],
  };
}
