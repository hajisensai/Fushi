/// OpenAI 兼容协议（`POST {baseUrl}/chat/completions`）：绝大多数厂商与本地推理
/// 服务都走它。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/wire/ai_wire_adapter.dart';

/// OpenAI 官方 API 的 host：只有它要求 `max_completion_tokens`，也只有它上面
/// Fushi 认得哪些模型不收推理档位。
const String kOpenAiOfficialHost = 'api.openai.com';

/// OpenAI 官方端点上**不收** `reasoning_effort` 的模型名前缀（小写比较）。
///
/// 收的是一个封闭的旧族（gpt-3.5 / gpt-4 / gpt-4o / gpt-4.1 / gpt-4.5、ChatGPT
/// 快照与 `*-chat-latest`、搜索专用模型）：这些模型带上该字段一律 400
/// `unsupported_parameter`（BUG-5468）。不反过来列「推理模型白名单」：OpenAI 新出的
/// 对话模型都是推理模型，白名单会让每个新模型在 Fushi 更新前都调不了推理档位。
/// `*-chat-latest` 在 5.1 之后只收 `medium`，同样按「档位不可调」处理。
const List<String> _kOpenAiNonReasoningModelPrefixes = <String>[
  'gpt-3.5',
  'gpt-4',
  'chatgpt-',
  'gpt-5-search',
];

class OpenAiWireAdapter implements AiWireAdapter {
  const OpenAiWireAdapter();

  @override
  Map<String, String> headers(String key) => <String, String>{
    'content-type': 'application/json',
    if (key.isNotEmpty) 'authorization': 'Bearer $key',
  };

  @override
  AiWireRequest chatRequest({
    required AiProviderConfig provider,
    required String key,
    required List<AiChatMessage> messages,
    required int maxTokens,
    required List<AiChatToolSpec> tools,
  }) => (
    uri: resolveAiUri(provider.baseUrl, 'chat/completions'),
    payload: _payload(provider, messages, maxTokens, tools),
  );

  Map<String, Object?> _payload(
    AiProviderConfig provider,
    List<AiChatMessage> messages,
    int maxTokens,
    List<AiChatToolSpec> tools,
  ) => <String, Object?>{
    'model': provider.model,
    'messages': <Map<String, Object?>>[
      for (final AiChatMessage m in messages)
        if (m.isToolResult)
          <String, Object?>{
            'role': 'tool',
            'tool_call_id': m.toolCallId,
            'content': m.content,
          }
        else if (m.hasToolCalls)
          <String, Object?>{
            'role': 'assistant',
            // 只调工具时正文发 null：部分兼容端点不收空串 content 的 assistant 消息。
            'content': m.content.isEmpty ? null : m.content,
            'tool_calls': <Map<String, Object?>>[
              for (final AiChatToolCall call in m.toolCalls)
                <String, Object?>{
                  'id': call.id,
                  'type': 'function',
                  'function': <String, Object?>{
                    'name': call.name,
                    'arguments': jsonEncode(call.arguments),
                  },
                },
            ],
          }
        else
          <String, Object?>{
            'role': m.role,
            // 无图时仍发纯字符串：大量兼容端点（含部分本地服务）不认 content 数组。
            'content': m.images.isEmpty
                ? m.content
                : <Map<String, Object?>>[
                    for (final AiChatImage image in m.images)
                      <String, Object?>{
                        'type': 'image_url',
                        'image_url': <String, String>{
                          'url':
                              'data:${image.mimeType};base64,${image.base64Data}',
                        },
                      },
                    <String, Object?>{'type': 'text', 'text': m.content},
                  ],
          },
    ],
    // 不发 tool_choice：默认 auto，由模型决定调不调工具。
    if (tools.isNotEmpty)
      'tools': <Map<String, Object?>>[
        for (final AiChatToolSpec tool in tools)
          <String, Object?>{
            'type': 'function',
            'function': <String, Object?>{
              'name': tool.name,
              'description': tool.description,
              'parameters': tool.parameters,
            },
          },
      ],
    // OpenAI 官方的推理模型（o 系列 / gpt-5 系列）拒收 `max_tokens`、只认
    // `max_completion_tokens`（官方其余模型两者都认）；大量兼容端点却只认前者。
    _isOfficial(provider.baseUrl) ? 'max_completion_tokens' : 'max_tokens':
        maxTokens,
    // 档位是否生效由 [acceptsReasoningEffort] 统一判：用户没选不发（大量兼容
    // 端点不认识这个字段），所配模型明确不收也不发（BUG-5468：OpenAI 官方的
    // 非推理模型对它回 400）。
    if (acceptsReasoningEffort(
          baseUrl: provider.baseUrl,
          model: provider.model,
        ) &&
        provider.reasoningEffort != AiReasoningEffort.none)
      'reasoning_effort': provider.reasoningEffort.storageKey,
  };

  /// 判据是端点 host 而不是 presetId：presetId 只管 UI 显示（见
  /// [AiProviderConfig.presetId]），「自定义」里填官方地址照样要按官方规矩发，
  /// 「OpenAI」预设改指第三方中转则要按中转的规矩发。
  static bool _isOfficial(Uri baseUrl) =>
      baseUrl.host.toLowerCase() == kOpenAiOfficialHost;

  @override
  String get replyKey => 'choices';

  /// `choices[0]`；形状不对为 null。
  static Map<Object?, Object?>? _firstChoice(Map<Object?, Object?> body) {
    final Object? choices = body['choices'];
    if (choices is! List || choices.isEmpty) return null;
    final Object? first = choices.first;
    return first is Map ? first : null;
  }

  @override
  String? parseText(Map<Object?, Object?> body) {
    final Object? message = _firstChoice(body)?['message'];
    if (message is! Map) return null;
    final Object? content = message['content'];
    return content is String ? content : null;
  }

  /// `choices[0].message.tool_calls`；`arguments` 是 JSON 字符串（个别兼容端点
  /// 直接给对象，也认）。
  @override
  List<AiChatToolCall> parseToolCalls(Map<Object?, Object?> body) {
    final Object? message = _firstChoice(body)?['message'];
    if (message is! Map) return const <AiChatToolCall>[];
    final Object? raw = message['tool_calls'];
    if (raw is! List) return const <AiChatToolCall>[];
    final List<AiChatToolCall> calls = <AiChatToolCall>[];
    for (final Object? entry in raw) {
      if (entry is! Map) continue;
      final Object? function = entry['function'];
      if (function is! Map) continue;
      final Object? name = function['name'];
      if (name is! String || name.isEmpty) continue;
      final Object? id = entry['id'];
      calls.add(
        AiChatToolCall(
          id: id is String && id.isNotEmpty ? id : 'call_${calls.length}',
          name: name,
          arguments: _decodeToolArguments(function['arguments']),
        ),
      );
    }
    return calls;
  }

  /// OpenAI 的 `arguments`：空串 / 缺失 = 无参数；不是 JSON 对象时给
  /// `{'_raw': 原串}`，不抛。
  static Map<String, Object?> _decodeToolArguments(Object? raw) {
    if (raw is Map) return raw.cast<String, Object?>();
    if (raw is! String || raw.trim().isEmpty) return <String, Object?>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on FormatException {
      // 落到下面的 _raw。
    }
    return <String, Object?>{'_raw': raw};
  }

  @override
  String? parseStopReason(Map<Object?, Object?> body) {
    final Object? reason = _firstChoice(body)?['finish_reason'];
    return reason is String ? reason : null;
  }

  @override
  String get truncatedStopReason => 'length';

  /// `prompt_tokens` 含命中缓存的部分：有 `prompt_tokens_details.cached_tokens`
  /// （OpenAI）或 `prompt_cache_hit_tokens`（DeepSeek）时减掉它记进缓存读；没有
  /// 「缓存写入」的概念。
  @override
  AiChatUsage? parseUsage(Map<Object?, Object?> body) {
    final Object? u = body['usage'];
    if (u is! Map) return null;
    final int? prompt = aiJsonInt(u['prompt_tokens']);
    final Object? details = u['prompt_tokens_details'];
    final int? cached =
        (details is Map ? aiJsonInt(details['cached_tokens']) : null) ??
        aiJsonInt(u['prompt_cache_hit_tokens']);
    final AiChatUsage usage = AiChatUsage(
      inputTokens: prompt == null
          ? aiJsonInt(u['prompt_cache_miss_tokens'])
          : cached == null
          ? prompt
          : (prompt - cached).clamp(0, prompt),
      outputTokens: aiJsonInt(u['completion_tokens']),
      cacheReadTokens: cached,
    );
    return usage.isEmpty ? null : usage;
  }

  @override
  Uri modelsUri(Uri baseUrl, String key) => resolveAiUri(baseUrl, 'models');

  /// 内容审核把输出截掉（Azure / OpenAI 都用这个原文）。
  @override
  Set<String> get refusalStopReasons => const <String>{'content_filter'};

  /// Chat Completions 的推理在服务端，不需要回放任何块。
  @override
  AiProviderContent? parseReplayContent(Map<Object?, Object?> body) => null;

  /// - OpenAI 官方 host 上按模型名判（见 [_kOpenAiNonReasoningModelPrefixes]）；
  ///   微调模型 `ft:<基座>:…` 按基座判；
  /// - 其余兼容端点 Fushi 无从得知，信用户显式的选择 → true（不收时服务端的 400 会被
  ///   归成 `reasoning_unsupported`，界面告诉用户去关掉）。
  @override
  bool acceptsReasoningEffort({required Uri baseUrl, required String model}) {
    if (!_isOfficial(baseUrl)) return true;
    String name = model.trim().toLowerCase();
    if (name.startsWith('ft:')) name = name.substring(3);
    if (name.contains('chat-latest')) return false;
    return !_kOpenAiNonReasoningModelPrefixes.any(name.startsWith);
  }

  /// `POST {baseUrl}/audio/transcriptions`（OpenAI Whisper、Groq 等）。
  @override
  Uri? transcriptionUri(Uri baseUrl) =>
      resolveAiUri(baseUrl, 'audio/transcriptions');
}
