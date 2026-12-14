/// AI 调用层与各家 wire 适配器（`wire/`）共用的值类型：消息、附图、工具描述 /
/// 调用、用量。与协议无关——各家怎么把它们编成请求、从应答里解出来，见
/// `wire/ai_wire_adapter.dart` 与三家实现。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_provider_config.dart' show AiWireProtocol;

/// 一轮 assistant 应答里必须**逐字**回放给同一家协议的原始内容块。
///
/// Anthropic 的思考模型（Claude Opus 5.5 / Sonnet 5.5 / Fable 等思考常开的模型）
/// 在应答里带 `thinking` / `redacted_thinking` 块，工具循环里要原样回传：思考块的
/// 签名绑定产出它的那段对话前缀，回放时改一个字节、删掉中间的一块，或只按
/// 正文 / 工具调用重建这条消息，都会让后面的思考块失效（新账号直接 400），
/// 不回传则模型每一步都丢掉上一步的推理。只有 [protocol] 与这次请求相同时才回放
/// [blocks]；换了协议就按 [AiChatMessage.content] / [AiChatMessage.toolCalls]
/// 重建（换家时思考本来就读不了）。
class AiProviderContent {
  const AiProviderContent({required this.protocol, required this.blocks});

  final AiWireProtocol protocol;

  /// 应答里 `content` 数组的原样副本（JSON 值，可直接再编码）。
  final List<Map<String, Object?>> blocks;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocol': protocol.cliName,
    'blocks': blocks,
  };

  /// [toJson] 的逆；形状不对（含未知协议）为 null——丢掉回放块只会让这一轮按正文
  /// 重建，不会让整条消息读不回来。
  static AiProviderContent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? name = raw['protocol'];
    final Object? blocks = raw['blocks'];
    if (blocks is! List) return null;
    for (final AiWireProtocol protocol in AiWireProtocol.values) {
      if (protocol.cliName != name) continue;
      return AiProviderContent(
        protocol: protocol,
        blocks: aiJsonBlocks(blocks),
      );
    }
    return null;
  }
}

/// JSON 内容块列表的深拷贝（键统一成 String）：回放块与原应答互不共享可变对象，
/// 编码请求时给最后一块挂缓存断点不会改到存着的那份。
List<Map<String, Object?>> aiJsonBlocks(List<Object?> raw) =>
    <Map<String, Object?>>[
      for (final Object? block in raw)
        if (block is Map)
          (jsonDecode(jsonEncode(block)) as Map<Object?, Object?>)
              .cast<String, Object?>(),
    ];

/// 一次应答报告的 token 用量。
///
/// 每个字段都可空：null = 这家没报这一项（**不是 0**）。四项互不重叠——
/// [inputTokens] 是**没走缓存**的输入：
/// - Anthropic：`input_tokens` / `output_tokens` / `cache_read_input_tokens` /
///   `cache_creation_input_tokens`，本来就分开报；
/// - OpenAI 兼容：`prompt_tokens` 含命中缓存的部分，有
///   `prompt_tokens_details.cached_tokens`（OpenAI）或 `prompt_cache_hit_tokens`
///   （DeepSeek）时减掉它记进 [cacheReadTokens]；都没有时 [inputTokens] 就是
///   `prompt_tokens`、[cacheReadTokens] 为 null。没有「缓存写入」的概念，
///   [cacheWriteTokens] 恒 null；
/// - Gemini：`usageMetadata.promptTokenCount` 同样含 `cachedContentTokenCount`，
///   照上面减；[outputTokens] = `candidatesTokenCount` + `thoughtsTokenCount`
///   （思考按输出计费）。
class AiChatUsage {
  const AiChatUsage({
    this.inputTokens,
    this.outputTokens,
    this.cacheReadTokens,
    this.cacheWriteTokens,
  });

  factory AiChatUsage.fromJson(Map<String, Object?> json) => AiChatUsage(
    inputTokens: aiJsonInt(json['input']),
    outputTokens: aiJsonInt(json['output']),
    cacheReadTokens: aiJsonInt(json['cacheRead']),
    cacheWriteTokens: aiJsonInt(json['cacheWrite']),
  );

  final int? inputTokens;
  final int? outputTokens;
  final int? cacheReadTokens;
  final int? cacheWriteTokens;

  /// 四项全为 null（应答里有 usage 段但一个认得的字段都没有）。
  bool get isEmpty =>
      inputTokens == null &&
      outputTokens == null &&
      cacheReadTokens == null &&
      cacheWriteTokens == null;

  Map<String, Object?> toJson() => <String, Object?>{
    if (inputTokens != null) 'input': inputTokens,
    if (outputTokens != null) 'output': outputTokens,
    if (cacheReadTokens != null) 'cacheRead': cacheReadTokens,
    if (cacheWriteTokens != null) 'cacheWrite': cacheWriteTokens,
  };

  @override
  bool operator ==(Object other) =>
      other is AiChatUsage &&
      other.inputTokens == inputTokens &&
      other.outputTokens == outputTokens &&
      other.cacheReadTokens == cacheReadTokens &&
      other.cacheWriteTokens == cacheWriteTokens;

  @override
  int get hashCode =>
      Object.hash(inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens);

  @override
  String toString() => 'AiChatUsage(${toJson()})';
}

/// 应答里的非负整数字段（double 四舍五入）；缺失 / 负数 / 非数为 null。
int? aiJsonInt(Object? value) => switch (value) {
  final int v when v >= 0 => v,
  final double v when v.isFinite && v >= 0 => v.round(),
  _ => null,
};

/// 一个给模型调用的工具。[parameters] 是 JSON Schema（object 类型）。
///
/// 三家协议共用这一份描述：OpenAI 包成 `{type: function, function: {...}}`、
/// Anthropic 叫 `input_schema`、Gemini 放进 `functionDeclarations` 并先经
/// [sanitizeGeminiToolSchema] 去掉它不认的关键字。
class AiChatToolSpec {
  const AiChatToolSpec({
    required this.name,
    required this.description,
    required this.parameters,
  });

  final String name;
  final String description;
  final Map<String, Object?> parameters;
}

/// 模型发起的一次工具调用。
class AiChatToolCall {
  const AiChatToolCall({
    required this.id,
    required this.name,
    required this.arguments,
    this.providerMeta = const <String, Object?>{},
  });

  /// OpenAI / Anthropic 用服务端给的 id；Gemini 没给 id 时本地按本轮序号生成
  /// `call_<序号>`（Gemini 回传结果按 [name] 对应，不需要 id）。
  final String id;
  final String name;

  /// 解析好的参数。OpenAI 的 `arguments` 是 JSON 字符串，解析失败（或不是对象）
  /// 时给 `{'_raw': 原串}`——坏参数交给执行层当一次失败的工具调用回报给模型，
  /// 不在这里抛掉整轮。
  final Map<String, Object?> arguments;

  /// 回传给同一家时需要原样带回的不透明字段（如 Gemini 的 `thoughtSignature`）。
  final Map<String, Object?> providerMeta;
}

/// 随消息一起发的一张图（视觉模型用）。
///
/// 只收已编码的位图字节——三家协议都按 base64 内联，不走 URL：本仓的图都在本机
/// （漫画页 / 截图），给外链等于先把图传到别处。
class AiChatImage {
  const AiChatImage({required this.bytes, this.mimeType = 'image/png'});

  final List<int> bytes;

  /// `image/png` / `image/jpeg` / `image/webp`（三家共同支持的集合）。
  final String mimeType;

  String get base64Data => base64Encode(bytes);
}

/// 一条对话消息。
class AiChatMessage {
  /// [cacheable]：这段 system 是调用方保证**逐字稳定**的前缀（同一批任务的每次请求
  /// 都一样），值得让提供商缓存。Anthropic 协议据此给这一块挂
  /// `cache_control: {type: ephemeral}`（显式断点，Anthropic 不会自己缓存）；
  /// OpenAI 兼容 / DeepSeek / Gemini 按请求前缀自动缓存，不需要标记——只要前缀稳定。
  const AiChatMessage.system(this.content, {this.cacheable = false})
    : role = 'system',
      images = const <AiChatImage>[],
      toolCalls = const <AiChatToolCall>[],
      toolCallId = null,
      toolName = null,
      isError = false,
      providerContent = null;

  /// [images] 只对 user 消息有意义：三家协议都只在用户回合收图。
  const AiChatMessage.user(this.content, {this.images = const <AiChatImage>[]})
    : role = 'user',
      cacheable = false,
      toolCalls = const <AiChatToolCall>[],
      toolCallId = null,
      toolName = null,
      isError = false,
      providerContent = null;

  /// [providerContent]：这条回复的原始内容块（见 [AiProviderContent]）。
  const AiChatMessage.assistant(this.content, {this.providerContent})
    : role = 'assistant',
      images = const <AiChatImage>[],
      cacheable = false,
      toolCalls = const <AiChatToolCall>[],
      toolCallId = null,
      toolName = null,
      isError = false;

  /// 模型上一轮发起了工具调用的那条 assistant 消息（原样回放进历史）。
  /// [content] 是同一轮的正文，可为空串。
  const AiChatMessage.assistantToolCalls(
    this.content,
    this.toolCalls, {
    this.providerContent,
  }) : role = 'assistant',
       images = const <AiChatImage>[],
       cacheable = false,
       toolCallId = null,
       toolName = null,
       isError = false;

  /// 一次工具调用的执行结果。[toolCallId] 对应 [AiChatToolCall.id]（OpenAI /
  /// Anthropic 按它配对），[toolName] 对应 [AiChatToolCall.name]（Gemini 按名配对）。
  /// [isError]：执行失败，Anthropic 发 `is_error: true`，Gemini 在 response 里带
  /// `error: true`；OpenAI 协议没有对应字段，失败信息只在 [content] 里。
  const AiChatMessage.toolResult({
    required String this.toolCallId,
    required String this.toolName,
    required this.content,
    this.isError = false,
  }) : role = 'tool',
       images = const <AiChatImage>[],
       cacheable = false,
       toolCalls = const <AiChatToolCall>[],
       providerContent = null;

  /// `system` / `user` / `assistant` / `tool`。
  final String role;
  final String content;

  /// 附图；非空时按各协议的多模态形状发（文字段在图之后）。
  final List<AiChatImage> images;

  /// 只对 system 消息有意义，见 [AiChatMessage.system]。
  final bool cacheable;

  /// 只对 [AiChatMessage.assistantToolCalls] 非空。
  final List<AiChatToolCall> toolCalls;

  /// 以下三项只对 [AiChatMessage.toolResult] 有意义。
  final String? toolCallId;
  final String? toolName;
  final bool isError;

  /// 只对 assistant 消息有意义：要逐字回放给同一家协议的原始内容块，没有为 null。
  final AiProviderContent? providerContent;

  /// 去掉 [providerContent] 的同一条 assistant 消息（其余角色原样返回）：历史被
  /// 改写（上下文压缩）后思考块的签名已失效，只能整段不回放。
  AiChatMessage withoutProviderContent() {
    if (providerContent == null) return this;
    return hasToolCalls
        ? AiChatMessage.assistantToolCalls(content, toolCalls)
        : AiChatMessage.assistant(content);
  }

  bool get isSystem => role == 'system';

  bool get isToolResult => role == 'tool';

  bool get hasToolCalls => toolCalls.isNotEmpty;
}
