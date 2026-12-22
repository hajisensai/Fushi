/// OpenAI 兼容协议（`POST {baseUrl}/chat/completions`）：绝大多数厂商与本地推理
/// 服务都走它。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/wire/ai_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';

/// OpenAI 官方 API 的 host：只有它要求 `max_completion_tokens`，也只有它上面
/// Fushi 认得哪些模型不收推理档位。
const String kOpenAiOfficialHost = 'api.openai.com';

/// DeepSeek 官方 API 的 host：思考默认开、默认档位 high，关掉要发
/// `thinking: {"type": "disabled"}`（官方「Thinking Mode」）。Fushi 认得关闭开关的
/// OpenAI 兼容端点只有它（[OpenAiWireAdapter.canDisableReasoning]）。
const String kDeepSeekOfficialHost = 'api.deepseek.com';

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
    required bool streamUsage,
  }) => (
    uri: resolveAiUri(provider.baseUrl, 'chat/completions'),
    payload: _payload(provider, messages, maxTokens, tools, streamUsage),
  );

  Map<String, Object?> _payload(
    AiProviderConfig provider,
    List<AiChatMessage> messages,
    int maxTokens,
    List<AiChatToolSpec> tools,
    bool streamUsage,
  ) => <String, Object?>{
    'model': provider.model,
    'stream': true,
    // 流式应答默认不带用量，要显式要一个流末的用量块（费用统计靠它）。
    if (streamUsage)
      'stream_options': const <String, Object?>{'include_usage': true},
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
    // 实际生效的档位由 [AiWireReasoning.effectiveReasoningEffort] 统一判：「默认」
    // 不发（大量兼容端点不认识这个字段），所配模型明确不收也不发（BUG-5468：
    // OpenAI 官方的非推理模型对它回 400）；「关闭」只在认得开关的端点上发开关
    // （BUG-6365）。
    ...switch (effectiveReasoningEffort(provider)) {
      AiReasoningEffort.off => const <String, Object?>{
        'thinking': <String, String>{'type': 'disabled'},
      },
      final AiReasoningEffort level when level.isLevel => <String, Object?>{
        'reasoning_effort': level.storageKey,
      },
      _ => const <String, Object?>{},
    },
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

  /// 只有 DeepSeek 官方端点（[kDeepSeekOfficialHost]）：其余兼容端点关思考的写法
  /// 各不相同（甚至没有），Fushi 不认得就不提供「关闭」，免得发出去不生效或 400。
  @override
  bool canDisableReasoning({required Uri baseUrl, required String model}) =>
      baseUrl.host.toLowerCase() == kDeepSeekOfficialHost;

  @override
  AiWireStreamAccumulator streamAccumulator() => _OpenAiStreamAccumulator();

  /// 官方推理模型（o 系列 / gpt-5 系列）的思考一律在服务端、流里不吐任何东西，
  /// 不论发没发推理档位；其余兼容端点只有用户显式开了推理档位才算——本地推理服务
  /// 默认思考时把思考流成 `reasoning_content`，那是看得见的输出。
  @override
  bool mayThinkSilently(AiProviderConfig provider) =>
      _isOfficial(provider.baseUrl)
      ? acceptsReasoningEffort(baseUrl: provider.baseUrl, model: provider.model)
      : provider.reasoningEffort.isLevel;

  /// `POST {baseUrl}/audio/transcriptions`（OpenAI Whisper、Groq 等）。
  @override
  Uri? transcriptionUri(Uri baseUrl) =>
      resolveAiUri(baseUrl, 'audio/transcriptions');
}

/// Chat Completions 流式块（`chat.completion.chunk`）→ 非流式应答体
/// `{choices: [{message: {role, content, tool_calls}, finish_reason}], usage}`。
///
/// 只拼 `choices` 里下标 0 那一路（与非流式只读 `choices[0]` 同口径）。工具调用按
/// `tool_calls[].index` 归位，`arguments` 逐片相接；个别兼容端点不给 `index`，带新
/// `id` 的片算新调用、不带的接到上一个调用后面。思考（`reasoning_content` /
/// `reasoning`）只算判活用的输出，不进应答体（非流式解析也不读它）。
class _OpenAiStreamAccumulator implements AiWireStreamAccumulator {
  bool _sawChoice = false;
  String? _role;
  StringBuffer? _content;
  String? _finishReason;
  Object? _usage;
  final List<_OpenAiToolCallSlot> _calls = <_OpenAiToolCallSlot>[];
  bool _sawDone = false;

  /// 有结束标记时参数解不开是模型写坏了（按 `_raw` 交给工具去报），没有标记时才
  /// 是断在半截。参数为空串不算缺口：无参工具就是这样发的。
  @override
  AiWireStreamEnd get end {
    if (_sawDone || _finishReason != null) return AiWireStreamEnd.marked;
    final bool cut = _calls.any((_OpenAiToolCallSlot call) {
      final String raw = call.arguments.toString();
      return call.objectArguments == null &&
          raw.trim().isNotEmpty &&
          !isAiCompleteJson(raw);
    });
    return cut ? AiWireStreamEnd.broken : AiWireStreamEnd.unmarked;
  }

  @override
  bool add(AiSseEvent event) {
    if (event.data.trim() == '[DONE]') _sawDone = true;
    final Map<Object?, Object?>? chunk = aiSseJson(event.data);
    if (chunk == null) return false;
    final AiWireStreamError? error = aiStreamErrorOf(chunk);
    if (error != null) throw error;
    final Object? usage = chunk['usage'];
    if (usage is Map) _usage = usage;
    final Object? choices = chunk['choices'];
    if (choices is! List) return false;
    bool produced = false;
    for (final Object? choice in choices) {
      if (choice is! Map) continue;
      final Object? index = choice['index'];
      if (index is int && index != 0) continue;
      _sawChoice = true;
      final Object? finish = choice['finish_reason'];
      if (finish is String && finish.isNotEmpty) _finishReason = finish;
      final Object? delta = choice['delta'];
      if (delta is! Map) continue;
      final Object? role = delta['role'];
      if (role is String) _role = role;
      final Object? content = delta['content'];
      if (content is String && content.isNotEmpty) {
        (_content ??= StringBuffer()).write(content);
        produced = true;
      }
      for (final String key in const <String>[
        'reasoning_content',
        'reasoning',
      ]) {
        final Object? thought = delta[key];
        if (thought is String && thought.isNotEmpty) produced = true;
      }
      final Object? calls = delta['tool_calls'];
      if (calls is List) {
        for (final Object? call in calls) {
          if (call is Map && _addToolCallDelta(call)) produced = true;
        }
      }
    }
    return produced;
  }

  bool _addToolCallDelta(Map<Object?, Object?> delta) {
    final Object? index = delta['index'];
    final Object? id = delta['id'];
    _OpenAiToolCallSlot? slot;
    if (index is int) {
      for (final _OpenAiToolCallSlot s in _calls) {
        if (s.index == index) slot = s;
      }
    } else if (id is String &&
        id.isNotEmpty &&
        !_calls.any((_OpenAiToolCallSlot s) => s.id == id)) {
      slot = null;
    } else if (_calls.isNotEmpty) {
      slot = _calls.last;
    }
    if (slot == null) {
      slot = _OpenAiToolCallSlot(index is int ? index : _calls.length);
      _calls.add(slot);
    }
    if (id is String && id.isNotEmpty) slot.id = id;
    final Object? type = delta['type'];
    if (type is String) slot.type = type;
    final Object? function = delta['function'];
    if (function is! Map) return false;
    bool produced = false;
    final Object? name = function['name'];
    if (name is String && name.isNotEmpty && slot.name.isEmpty) {
      slot.name = name;
      produced = true;
    }
    final Object? arguments = function['arguments'];
    if (arguments is String && arguments.isNotEmpty) {
      slot.arguments.write(arguments);
      produced = true;
    } else if (arguments is Map) {
      slot.objectArguments = arguments;
      produced = true;
    }
    return produced;
  }

  @override
  Map<Object?, Object?> finish() {
    final List<_OpenAiToolCallSlot> calls = List<_OpenAiToolCallSlot>.of(_calls)
      ..sort(
        (_OpenAiToolCallSlot a, _OpenAiToolCallSlot b) =>
            a.index.compareTo(b.index),
      );
    return <Object?, Object?>{
      if (_sawChoice)
        'choices': <Object?>[
          <Object?, Object?>{
            'index': 0,
            'message': <Object?, Object?>{
              'role': _role ?? 'assistant',
              'content': _content?.toString(),
              if (calls.isNotEmpty)
                'tool_calls': <Object?>[
                  for (final _OpenAiToolCallSlot call in calls)
                    <Object?, Object?>{
                      if (call.id != null) 'id': call.id,
                      'type': call.type,
                      'function': <Object?, Object?>{
                        'name': call.name,
                        'arguments':
                            call.objectArguments ?? call.arguments.toString(),
                      },
                    },
                ],
            },
            'finish_reason': _finishReason,
          },
        ],
      if (_usage != null) 'usage': _usage,
    };
  }
}

class _OpenAiToolCallSlot {
  _OpenAiToolCallSlot(this.index);

  final int index;
  String? id;
  String type = 'function';
  String name = '';
  final StringBuffer arguments = StringBuffer();
  Map<Object?, Object?>? objectArguments;
}
