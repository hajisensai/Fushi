/// Anthropic Messages 协议（`POST {baseUrl}/v1/messages`）。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/wire/ai_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';

/// Anthropic 官方端点的 host：只有它上面的模型名 Fushi 认得（见
/// [AnthropicWireAdapter.acceptsReasoningEffort]）。
const String kAnthropicOfficialHost = 'api.anthropic.com';

/// 官方模型名 `claude-<系列>-<主版本>[-<次版本>][-<日期>]`；次版本只有一两位，
/// 八位的是日期快照后缀。`claude-3-5-sonnet-…` 这类旧命名不匹配（它们都不收档位）。
final RegExp _kClaudeModelName = RegExp(
  r'^claude-(opus|sonnet|haiku|fable|mythos)-(\d+)(?:-(\d{1,2})(?!\d))?',
);

/// 官方模型收不收 `output_config.effort`：Opus 4.5 起、Sonnet 4.6 起、Haiku 5 起，
/// 以及 Fable / Mythos 全系。
bool _claudeModelAcceptsEffort(String model) {
  final RegExpMatch? m = _kClaudeModelName.firstMatch(
    model.trim().toLowerCase(),
  );
  if (m == null) return false;
  final String family = m.group(1)!;
  if (family == 'fable' || family == 'mythos') return true;
  final int major = int.parse(m.group(2)!);
  final int minor = int.tryParse(m.group(3) ?? '') ?? 0;
  if (major >= 5) return true;
  if (major < 4) return false;
  return switch (family) {
    'opus' => minor >= 5,
    'sonnet' => minor >= 6,
    _ => false,
  };
}

class AnthropicWireAdapter implements AiWireAdapter {
  const AnthropicWireAdapter();

  @override
  Map<String, String> headers(String key) => <String, String>{
    'content-type': 'application/json',
    'x-api-key': key,
    'anthropic-version': '2023-06-01',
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
    // Anthropic 把 system 提到顶层，不放进 messages 数组。
    final String system = aiSystemText(messages);
    return (
      uri: resolveAiUri(provider.baseUrl, 'v1/messages'),
      payload: <String, Object?>{
        'model': provider.model,
        'max_tokens': maxTokens,
        // 用量在 `message_start` / `message_delta` 里自带，不需要另要。
        'stream': true,
        // 思考常开的模型（Opus 5.5 等）思考深度只由档位控制，Opus 5.5 不发时按
        // `medium` 跑。用户没选不发；所配模型不收也不发（同 OpenAI 的 BUG-5468）。
        if (effectiveReasoningEffort(provider)
            case final AiReasoningEffort level when level.isLevel)
          'output_config': <String, Object?>{'effort': level.storageKey},
        if (system.isNotEmpty) 'system': _system(messages, system),
        'messages': _messages(messages, cacheTail: tools.isNotEmpty),
        if (tools.isNotEmpty)
          'tools': <Map<String, Object?>>[
            for (int i = 0; i < tools.length; i++)
              <String, Object?>{
                'name': tools[i].name,
                'description': tools[i].description,
                'input_schema': tools[i].parameters,
                // 工具定义是逐字稳定的前缀（排在 system 之前），断点挂在最后一个
                // 工具上，整份工具表进缓存。
                if (i == tools.length - 1)
                  'cache_control': const <String, String>{'type': 'ephemeral'},
              },
          ],
      },
    );
  }

  /// messages 数组：普通消息形状与以往逐字相同；工具调用回放成 `tool_use` 块；
  /// **连续的** tool result 合进同一条 user 消息（Anthropic 要求 user / assistant
  /// 严格交替，一轮多个工具调用的结果必须在同一条里回）。
  ///
  /// [cacheTail]：给最后一条消息的最后一块挂 `cache_control`（滚动断点）。带工具
  /// 的请求是 agent 多轮循环：每一步都把整段历史（工具结果动辄数千 token）原样
  /// 重发，只缓存工具表与 system 时历史部分每步全价重算——实测一次 K-ON 整理
  /// 会话 61 万输入 token 只有 5 万命中缓存。断点挂在尾部，下一步请求的前缀就是
  /// 这一步已写入的缓存。一次性请求不挂：没有下一步来读，白付 1.25 倍写入价。
  /// 断点共 3 个（工具表 / system / 尾部），在 Anthropic 每请求 4 个的上限内。
  static List<Map<String, Object?>> _messages(
    List<AiChatMessage> messages, {
    bool cacheTail = false,
  }) {
    final List<Map<String, Object?>> out = _messageList(messages);
    if (cacheTail && out.isNotEmpty) {
      final Map<String, Object?> last = out.last;
      final Object? content = last['content'];
      const Map<String, String> breakpoint = <String, String>{
        'type': 'ephemeral',
      };
      if (content is String && content.isNotEmpty) {
        out[out.length - 1] = <String, Object?>{
          ...last,
          'content': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'text',
              'text': content,
              'cache_control': breakpoint,
            },
          ],
        };
      } else if (content is List<Map<String, Object?>> && content.isNotEmpty) {
        content[content.length - 1] = <String, Object?>{
          ...content.last,
          'cache_control': breakpoint,
        };
      }
    }
    return out;
  }

  static List<Map<String, Object?>> _messageList(List<AiChatMessage> messages) {
    final List<Map<String, Object?>> out = <Map<String, Object?>>[];
    List<Map<String, Object?>>? pendingResults;
    for (final AiChatMessage m in messages) {
      if (m.isSystem) continue;
      if (m.isToolResult) {
        if (pendingResults == null) {
          pendingResults = <Map<String, Object?>>[];
          out.add(<String, Object?>{'role': 'user', 'content': pendingResults});
        }
        pendingResults.add(<String, Object?>{
          'type': 'tool_result',
          'tool_use_id': m.toolCallId,
          'content': m.content,
          if (m.isError) 'is_error': true,
        });
        continue;
      }
      pendingResults = null;
      final AiProviderContent? replay = m.providerContent;
      if (m.role == 'assistant' &&
          replay != null &&
          replay.protocol == AiWireProtocol.anthropicMessages &&
          replay.blocks.isNotEmpty) {
        // 带思考块的回合逐字回放（见 [AiProviderContent]）；拷一份，挂缓存断点时
        // 不改到历史里存着的那份。
        out.add(<String, Object?>{
          'role': 'assistant',
          'content': aiJsonBlocks(replay.blocks),
        });
        continue;
      }
      if (m.hasToolCalls) {
        out.add(<String, Object?>{
          'role': 'assistant',
          'content': <Map<String, Object?>>[
            // Anthropic 拒收空文本块，只调工具时不带 text 块。
            if (m.content.isNotEmpty)
              <String, Object?>{'type': 'text', 'text': m.content},
            for (final AiChatToolCall call in m.toolCalls)
              <String, Object?>{
                'type': 'tool_use',
                'id': call.id,
                'name': call.name,
                'input': call.arguments,
              },
          ],
        });
        continue;
      }
      out.add(<String, Object?>{
        'role': m.role,
        'content': m.images.isEmpty
            ? m.content
            : <Map<String, Object?>>[
                for (final AiChatImage image in m.images)
                  <String, Object?>{
                    'type': 'image',
                    'source': <String, String>{
                      'type': 'base64',
                      'media_type': image.mimeType,
                      'data': image.base64Data,
                    },
                  },
                <String, Object?>{'type': 'text', 'text': m.content},
              ],
      });
    }
    return out;
  }

  /// 顶层 `system`：没有 [AiChatMessage.cacheable] 段时仍是纯字符串（与以往逐字
  /// 相同）；有时改成文本块数组，每条 system 一块，**最后一个**可缓存块挂
  /// `cache_control: {type: ephemeral}`——缓存命中按前缀算，最后一个断点之前的
  /// 全部内容都在缓存里，多挂只会占掉每次请求 4 个断点的名额。
  ///
  /// 低于模型的最小可缓存长度（512~4096 token，按模型）时 Anthropic 静默不缓存、
  /// 不报错，所以这里不必判长度。
  static Object _system(List<AiChatMessage> messages, String joined) {
    final List<AiChatMessage> parts = <AiChatMessage>[
      for (final AiChatMessage m in messages)
        if (m.isSystem && m.content.isNotEmpty) m,
    ];
    final int lastCacheable = parts.lastIndexWhere(
      (AiChatMessage m) => m.cacheable,
    );
    if (lastCacheable < 0) return joined;
    return <Map<String, Object?>>[
      for (int i = 0; i < parts.length; i++)
        <String, Object?>{
          'type': 'text',
          // 与纯字符串形态同一口径：块之间原本以空行相接。
          'text': i + 1 < parts.length
              ? '${parts[i].content}\n\n'
              : parts[i].content,
          if (i == lastCacheable)
            'cache_control': const <String, String>{'type': 'ephemeral'},
        },
    ];
  }

  @override
  String get replyKey => 'content';

  @override
  String? parseText(Map<Object?, Object?> body) {
    final Object? content = body['content'];
    if (content is! List) return null;
    final StringBuffer text = StringBuffer();
    for (final Object? block in content) {
      if (block is Map && block['type'] == 'text' && block['text'] is String) {
        text.write(block['text'] as String);
      }
    }
    return text.toString();
  }

  @override
  List<AiChatToolCall> parseToolCalls(Map<Object?, Object?> body) {
    final Object? content = body['content'];
    if (content is! List) return const <AiChatToolCall>[];
    final List<AiChatToolCall> calls = <AiChatToolCall>[];
    for (final Object? block in content) {
      if (block is! Map || block['type'] != 'tool_use') continue;
      final Object? name = block['name'];
      if (name is! String || name.isEmpty) continue;
      final Object? id = block['id'];
      final Object? input = block['input'];
      calls.add(
        AiChatToolCall(
          id: id is String && id.isNotEmpty ? id : 'call_${calls.length}',
          name: name,
          arguments: input is Map
              ? input.cast<String, Object?>()
              : <String, Object?>{},
        ),
      );
    }
    return calls;
  }

  @override
  String? parseStopReason(Map<Object?, Object?> body) {
    final Object? reason = body['stop_reason'];
    return reason is String ? reason : null;
  }

  @override
  String get truncatedStopReason => 'max_tokens';

  @override
  Set<String> get refusalStopReasons => const <String>{'refusal'};

  /// 应答带 `thinking` / `redacted_thinking` 块时整份 `content` 原样留着回放；
  /// 没有思考块时为 null——那时按正文与工具调用重建的消息与应答等价，历史与
  /// 以往逐字相同。
  @override
  AiProviderContent? parseReplayContent(Map<Object?, Object?> body) {
    final Object? content = body['content'];
    if (content is! List) return null;
    final bool hasThinking = content.any(
      (Object? block) =>
          block is Map &&
          (block['type'] == 'thinking' || block['type'] == 'redacted_thinking'),
    );
    if (!hasThinking) return null;
    return AiProviderContent(
      protocol: AiWireProtocol.anthropicMessages,
      blocks: aiJsonBlocks(content),
    );
  }

  /// 输入 / 输出 / 缓存读 / 缓存写本来就分开报。
  @override
  AiChatUsage? parseUsage(Map<Object?, Object?> body) {
    final Object? u = body['usage'];
    if (u is! Map) return null;
    final AiChatUsage usage = AiChatUsage(
      inputTokens: aiJsonInt(u['input_tokens']),
      outputTokens: aiJsonInt(u['output_tokens']),
      cacheReadTokens: aiJsonInt(u['cache_read_input_tokens']),
      cacheWriteTokens: aiJsonInt(u['cache_creation_input_tokens']),
    );
    return usage.isEmpty ? null : usage;
  }

  @override
  Uri modelsUri(Uri baseUrl, String key) => resolveAiUri(baseUrl, 'v1/models');

  /// 档位发成 `output_config.effort`（low / medium / high 与 Fushi 的档位同名）。
  /// - 官方端点：按模型名判（[_claudeModelAcceptsEffort]），旧模型收到会 400；
  /// - 其余 Anthropic 兼容端点 Fushi 无从得知，信用户显式的选择 → true（不收时
  ///   服务端的 400 归成 `reasoning_unsupported`，界面告诉用户去关掉）。
  @override
  bool acceptsReasoningEffort({required Uri baseUrl, required String model}) =>
      baseUrl.host.toLowerCase() != kAnthropicOfficialHost ||
      _claudeModelAcceptsEffort(model);

  /// 不提供「关闭」：思考常开的模型（Claude 5 / Opus 4.7 起）没有关掉的开关，
  /// 不发 `thinking` 字段只是各模型的默认。
  @override
  bool canDisableReasoning({required Uri baseUrl, required String model}) =>
      false;

  /// Anthropic 没有语音转录端点。
  @override
  Uri? transcriptionUri(Uri baseUrl) => null;

  @override
  AiWireStreamAccumulator streamAccumulator() => _AnthropicStreamAccumulator();

  /// Claude 5 / Opus 4.7 起思考常开，且思考显示默认是 `omitted`：流里只有一个空的
  /// `thinking_delta` 与思考结束时的 `signature_delta`，想多久就沉默多久（官方
  /// 「Controlling thinking display」/「Streaming thinking」）。请求不发
  /// `thinking.display`，第三方中转背后也常是这些模型，所以不按 host / 模型名分。
  @override
  bool mayThinkSilently(AiProviderConfig provider) => true;
}

/// Messages 流式事件 → 非流式应答体（`message_start` 的 message，`content` 按块
/// 下标拼好，`stop_reason` 与用量取 `message_delta` 的）。
///
/// 块按类型通用地拼：`text_delta` 接 `text`、`thinking_delta` 接 `thinking`、
/// `signature_delta` 接 `signature`、`citations_delta` 追加进 `citations`、
/// `input_json_delta` 攒到流末再解成 `input`（见 [finish]：停止原因在块之后才到）。思考块因此与
/// 非流式逐字相同（签名完整），回放（[AnthropicWireAdapter.parseReplayContent]）不受影响。
class _AnthropicStreamAccumulator implements AiWireStreamAccumulator {
  Map<Object?, Object?>? _message;
  final Map<int, Map<Object?, Object?>> _blocks =
      <int, Map<Object?, Object?>>{};
  final Map<int, StringBuffer> _partialJson = <int, StringBuffer>{};
  final Map<Object?, Object?> _usage = <Object?, Object?>{};

  /// 开了还没收到 `content_block_stop` 的块。
  final Set<int> _open = <int>{};
  bool _sawEnd = false;

  bool get _hitOutputLimit => _message?['stop_reason'] == 'max_tokens';

  /// 没关上的 `tool_use` 只有参数已经是完整 JSON 才算数：起始块自带的 `input` 是
  /// 空的 `{}`，拿它去执行就是一次没有参数的工具调用。没关上的其它块只在整条消息
  /// 也没有结束标记时才说明断了。
  ///
  /// 写到输出上限也会把参数停在半截，但那是服务端说清楚的收尾，不是断流：重发只会
  /// 再撞一次上限，交给调用层报 `output_limit`（BUG-6368）。
  @override
  AiWireStreamEnd get end {
    if (_hitOutputLimit) return AiWireStreamEnd.marked;
    for (final int index in _open) {
      if (_blocks[index]?['type'] == 'tool_use' &&
          !isAiCompleteJson('${_partialJson[index] ?? ''}')) {
        return AiWireStreamEnd.broken;
      }
    }
    if (_sawEnd) return AiWireStreamEnd.marked;
    return _open.isEmpty ? AiWireStreamEnd.unmarked : AiWireStreamEnd.broken;
  }

  @override
  bool add(AiSseEvent event) {
    final Map<Object?, Object?>? data = aiSseJson(event.data);
    if (data == null) return false;
    final Object? type = data['type'] ?? event.event;
    switch (type) {
      case 'error':
        throw AiWireStreamError(_errorStatus(data['error']), data);
      case 'message_start':
        final Object? message = data['message'];
        if (message is Map) {
          _message = Map<Object?, Object?>.of(message);
          final Object? usage = message['usage'];
          if (usage is Map) _usage.addAll(usage);
        }
        return false;
      case 'content_block_start':
        final Object? index = data['index'];
        final Object? block = data['content_block'];
        if (index is! int || block is! Map) return false;
        _blocks[index] = Map<Object?, Object?>.of(block);
        _open.add(index);
        // 服务端工具（web search 等）的结果块整块随 start 到达，也是输出。
        return block['type'] != 'text' &&
            block['type'] != 'thinking' &&
            block['type'] != 'tool_use';
      case 'content_block_delta':
        final Object? index = data['index'];
        final Object? delta = data['delta'];
        if (index is! int || delta is! Map) return false;
        final Map<Object?, Object?> block = _blocks.putIfAbsent(
          index,
          () => <Object?, Object?>{},
        );
        return _applyDelta(index, block, delta);
      case 'content_block_stop':
        final Object? index = data['index'];
        if (index is int) _open.remove(index);
        return false;
      case 'message_delta':
        final Object? delta = data['delta'];
        if (delta is Map) {
          final Map<Object?, Object?> message = _message ??=
              <Object?, Object?>{};
          for (final MapEntry<Object?, Object?> e in delta.entries) {
            message[e.key] = e.value;
          }
          final Object? stop = delta['stop_reason'];
          if (stop is String && stop.isNotEmpty) _sawEnd = true;
        }
        final Object? usage = data['usage'];
        if (usage is Map) {
          for (final MapEntry<Object?, Object?> e in usage.entries) {
            if (e.value != null) _usage[e.key] = e.value;
          }
        }
        return false;
      case 'message_stop':
        _sawEnd = true;
        return false;
      default:
        // ping 与日后新增的事件：没有要拼的内容。
        return false;
    }
  }

  bool _applyDelta(
    int index,
    Map<Object?, Object?> block,
    Map<Object?, Object?> delta,
  ) {
    /// 接上一片，返回这片有没有内容：`omitted` 思考开头那个空的 `thinking_delta`
    /// 不是输出，算成输出会在随后的沉默思考里按输出间停顿误判超时。
    bool append(String field, Object? piece) {
      if (piece is! String) return false;
      block[field] = '${block[field] ?? ''}$piece';
      return piece.isNotEmpty;
    }

    switch (delta['type']) {
      case 'text_delta':
        return append('text', delta['text']);
      case 'thinking_delta':
        return append('thinking', delta['thinking']);
      case 'signature_delta':
        append('signature', delta['signature']);
        return false;
      case 'input_json_delta':
        final Object? piece = delta['partial_json'];
        if (piece is! String) return false;
        _partialJson.putIfAbsent(index, StringBuffer.new).write(piece);
        return piece.isNotEmpty;
      case 'citations_delta':
        final Object? citation = delta['citation'];
        if (citation != null) {
          final Object? list = block['citations'];
          block['citations'] = <Object?>[if (list is List) ...list, citation];
        }
        return false;
      default:
        return false;
    }
  }

  /// Anthropic 错误类型 → 等价 HTTP 状态码（官方错误表），归类与 ≥400 应答同口径。
  static int _errorStatus(Object? error) =>
      switch (error is Map ? error['type'] : null) {
        'invalid_request_error' => 400,
        'authentication_error' => 401,
        'billing_error' => 402,
        'permission_error' => 403,
        'not_found_error' => 404,
        'request_too_large' => 413,
        'rate_limit_error' => 429,
        'timeout_error' => 504,
        'overloaded_error' => 529,
        _ => 500,
      };

  @override
  Map<Object?, Object?> finish() {
    final Map<Object?, Object?>? message = _message;
    if (message == null) return <Object?, Object?>{};
    // 输出到上限时参数会断在半截：这里不解，调用层按停止原因报 `output_limit`、
    // 不把调用交出去（BUG-6368）。没截断却解不开才是坏应答（抛 FormatException）。
    for (final MapEntry<int, StringBuffer> e in _partialJson.entries) {
      final String raw = e.value.toString();
      _blocks[e.key]?['input'] = _hitOutputLimit || raw.trim().isEmpty
          ? <String, Object?>{}
          : jsonDecode(raw);
    }
    final List<int> order = _blocks.keys.toList()..sort();
    return <Object?, Object?>{
      ...message,
      'content': <Object?>[for (final int i in order) _blocks[i]],
      if (_usage.isNotEmpty) 'usage': Map<Object?, Object?>.of(_usage),
    };
  }
}
