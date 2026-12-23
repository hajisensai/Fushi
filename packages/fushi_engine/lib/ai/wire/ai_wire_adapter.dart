/// 一家 AI wire 协议的全部差异：请求怎么编、应答怎么解、有哪些能力。
///
/// [AiChatClient] 只管传输、key 轮换、限频与重试，不再出现任何按协议的分支；
/// 某个协议在某个环节（截断判定、推理档位、模型列表、转录、工具调用……）怎么做，
/// 全在这一家的适配器里。新增一家协议 = 新增一个实现 + 一个 [AiWireProtocol] 值，
/// 接口里每个方法都由编译器逼着实现——能力位（[acceptsReasoningEffort]、
/// [transcriptionUri]）没有默认值，不会因为漏写而静默变成「不支持」。
library;

import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';
import 'package:fushi_engine/ai/wire/anthropic_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/gemini_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/openai_wire_adapter.dart';

/// 一次 chat 请求的地址与 JSON 载荷。
typedef AiWireRequest = ({Uri uri, Map<String, Object?> payload});

abstract interface class AiWireAdapter {
  /// 请求头（含鉴权）；[key] 为空串表示没有 key（本地推理服务）。
  Map<String, String> headers(String key);

  /// 一次 chat 请求，一律**流式**（应答按 [streamAccumulator] 拼回非流式的形状）。
  /// [tools] 为空时载荷不带任何工具字段。
  ///
  /// [streamUsage]：要不要另外请求流末的用量块。只有 OpenAI 兼容协议需要显式要
  /// （`stream_options.include_usage`），个别严格校验的兼容端点不认这个字段、回 400，
  /// 调用层记下后对那个端点发 false；另两家流里本来就带用量，忽略它。
  AiWireRequest chatRequest({
    required AiProviderConfig provider,
    required String key,
    required List<AiChatMessage> messages,
    required int maxTokens,
    required List<AiChatToolSpec> tools,
    required bool streamUsage,
  });

  /// 这次流式应答的拼装器（一次请求一个）。
  AiWireStreamAccumulator streamAccumulator();

  /// 这家 + 所配模型会不会**一声不吭地**思考：推理在服务端进行、流里不吐任何思考
  /// 内容，第一口输出之前可能沉默很久（OpenAI 官方推理模型、Gemini thinking、
  /// 思考显示默认 `omitted` 的 Claude）。是 true 时第一口输出前的沉默只能按输出
  /// 上限界定（`aiChatSilentThinkingAllowance`），否则按固定的起步宽限判活。思考
  /// 内容确定会流出来的（本地推理服务的 `reasoning_content`）才算 false：那些字节
  /// 本身就是活着的证据。拿不准时取 true——误判成 false 的代价是模型还在想就被
  /// 掐断、且超时不重试。
  bool mayThinkSilently(AiProviderConfig provider);

  /// 合法应答体里必有的顶层键（`choices` / `content` / `candidates`）：没有它却有
  /// `error` 的 2xx 应答是端点不对；「测试连接」也拿它判应答形状。
  String get replyKey;

  /// 正文；形状不对为 null（空与否由调用方统一判）。
  String? parseText(Map<Object?, Object?> body);

  /// 这轮发起的工具调用；没有为空表。
  List<AiChatToolCall> parseToolCalls(Map<Object?, Object?> body);

  /// 原样的停止原因；应答里没有为 null。
  String? parseStopReason(Map<Object?, Object?> body);

  /// 这家「输出撞上上限被截断」的停止原因原文。
  String get truncatedStopReason;

  /// 这家「安全机制拒答」的停止原因原文（[isAiChatStopRefusal]）。
  Set<String> get refusalStopReasons;

  /// 这轮应答里要逐字回放给同一家的原始内容块；这家协议不需要（或这轮没有需要
  /// 回放的块）时为 null，回放时按正文与工具调用重建。
  AiProviderContent? parseReplayContent(Map<Object?, Object?> body);

  /// 用量；没有 usage 段或一个认得的字段都没有时为 null。
  AiChatUsage? parseUsage(Map<Object?, Object?> body);

  /// 模型列表地址。
  Uri modelsUri(Uri baseUrl, String key);

  /// 所配端点 + 模型收不收推理档位字段：推理档位设置是否有意义的唯一判据。
  bool acceptsReasoningEffort({required Uri baseUrl, required String model});

  /// 所配端点能不能**显式关掉**思考：推理档位「关闭」（[AiReasoningEffort.off]）
  /// 提不提供、发不发的唯一判据。只有认得这家关闭开关的才是 true；「不发推理字段」
  /// 只是厂商默认，不算关闭（BUG-6365）。
  bool canDisableReasoning({required Uri baseUrl, required String model});

  /// 语音转录端点；这家协议没有转录端点为 null。
  Uri? transcriptionUri(Uri baseUrl);
}

/// 协议 → 适配器：全仓唯一一处按协议分派。
extension AiWireProtocolAdapter on AiWireProtocol {
  AiWireAdapter get adapter => switch (this) {
    AiWireProtocol.openAiCompatible => const OpenAiWireAdapter(),
    AiWireProtocol.anthropicMessages => const AnthropicWireAdapter(),
    AiWireProtocol.geminiGenerateContent => const GeminiWireAdapter(),
  };
}

/// 把相对路径接到 base 上，容忍 base 带不带尾斜杠。
Uri resolveAiUri(Uri base, String path) {
  final String basePath = base.path.endsWith('/') ? base.path : '${base.path}/';
  return base.replace(path: '$basePath$path');
}

/// 全部 system 消息按空行相接（Anthropic / Gemini 把 system 提到顶层）。
String aiSystemText(List<AiChatMessage> messages) => messages
    .where((AiChatMessage m) => m.isSystem)
    .map((AiChatMessage m) => m.content)
    .join('\n\n');

/// 这次请求实际生效的推理档位：载荷构造与 `effectiveAiReasoningEffort` 共用这一处。
/// - [AiReasoningEffort.off]：这家认得关闭开关（[AiWireAdapter.canDisableReasoning]）
///   才是 off，否则按 [AiReasoningEffort.none]（不发）；
/// - 档位（[AiReasoningEffort.isLevel]）：所配模型收（[AiWireAdapter.acceptsReasoningEffort]）
///   才发，否则 none——档位跟着提供商存，换到不收的模型期间只是不生效，不会让请求 400。
extension AiWireReasoning on AiWireAdapter {
  AiReasoningEffort effectiveReasoningEffort(AiProviderConfig provider) {
    final AiReasoningEffort stored = provider.reasoningEffort;
    if (stored == AiReasoningEffort.off) {
      return canDisableReasoning(
            baseUrl: provider.baseUrl,
            model: provider.model,
          )
          ? AiReasoningEffort.off
          : AiReasoningEffort.none;
    }
    return stored.isLevel &&
            acceptsReasoningEffort(
              baseUrl: provider.baseUrl,
              model: provider.model,
            )
        ? stored
        : AiReasoningEffort.none;
  }
}
