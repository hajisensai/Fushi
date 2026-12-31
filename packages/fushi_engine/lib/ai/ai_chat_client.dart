/// AI 提供商的调用层：一次性问答 + 模型列表。
///
/// 三种 wire 协议（OpenAI 兼容 / Anthropic Messages / Gemini generateContent）的
/// 差异全在 `wire/` 下各家的 [AiWireAdapter] 里，这里只管传输、key 轮换、限频与
/// 重试，不按协议分支。上层只面对 [AiChatClient.complete]（一次性问答）与 [AiChatClient.chat]
/// （带原生 tool calling 的一轮对话，AI 助手的 agent loop 用）。chat 请求一律**流式**
/// 发出（`wire/ai_wire_stream.dart` 把流拼回非流式的应答体，解析不分两套），判活
/// 只看「多久没收到字节」：没有整体时限，也不再按「最低生成速度 × 输出上限」去猜
/// 一次请求该写多久（拍板 pr4327-ask1）。
///
/// 出站一律经 `createAppHttpIoClient()`——裸 `http.Client()` 既绕过应用代理与连接
/// 超时（代理环境下会出现「浏览器能开、app 里连不上」这种自相矛盾的结果），也会被
/// `test/tools/outbound_http_discipline_guard_test.dart` 的登记制守卫判红。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_failure_code.dart';
import 'package:fushi_engine/ai/ai_key_rotation.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:fushi_engine/ai/ai_upstream_model.dart';
import 'package:fushi_engine/ai/wire/ai_wire_adapter.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;

export 'package:fushi_engine/ai/ai_chat_wire_types.dart';
export 'package:fushi_engine/ai/ai_failure_code.dart';

/// 流式 chat 请求在**第一口输出之前**最多沉默多久：服务端排队、读入提示词、建立
/// 连接之后的往返。期间收到任何字节（应答头、SSE 注释心跳、OpenAI 的空角色块）都
/// 重新计时。也是模型列表这类非流式小请求的整体时限。
///
/// 与连接超时（`kAppHttpConnectionTimeout`）是两回事：那个管握手，这个管「连上了，
/// 服务端迟迟不出声」。模型可能一声不吭地思考时（[AiWireAdapter.mayThinkSilently]）
/// 改用 [aiChatSilentThinkingAllowance]。
const Duration kAiChatStartAllowance = Duration(seconds: 90);

/// 输出开始之后，两次收到字节之间最多停多久。模型在写就会持续吐字（本地 CPU 推理
/// 一秒也有几个 token），停这么久只能是服务端或连接挂了。
const Duration kAiChatStreamIdleTimeout = Duration(seconds: 60);

/// 一声不吭的思考按它推算的最低生成速度（token / 秒）：消费级显卡上的本地 14B
/// 模型约 15，留出余量取 10。
const int kAiChatMinTokensPerSecond = 10;

/// 模型可能一声不吭地思考时（[AiWireAdapter.mayThinkSilently]：OpenAI 官方推理
/// 模型、Gemini thinking、Claude 的 `omitted` 思考），第一口输出之前最多沉默多久：[kAiChatStartAllowance] +
/// 以 [kAiChatMinTokensPerSecond] 想满 [maxTokens] 个 token 要的时间（思考 token 算在
/// 输出上限里，三家都是）。
///
/// 只有这一段还得假设一个最低速度：流里一个字节都没有，「还在想」和「挂了」分不
/// 出来，唯一的上界是输出上限。一旦开始输出就改按 [kAiChatStreamIdleTimeout] 判活。
Duration aiChatSilentThinkingAllowance(int maxTokens) =>
    kAiChatStartAllowance +
    Duration(
      milliseconds:
          (maxTokens < 0 ? 0 : maxTokens) *
          Duration.millisecondsPerSecond ~/
          kAiChatMinTokensPerSecond,
    );

/// 流式应答沉默超过判活窗口（[kAiChatStartAllowance] /
/// [aiChatSilentThinkingAllowance] / [kAiChatStreamIdleTimeout]）。
///
/// 不是网络抖动（那是 `network_error`），**不重试**：窗口已经按「活着就该出声」
/// 给足，原样重发只会让模型把同一份回复从头再生成一遍（BUG-5467：旧实现把超时
/// 报成 `network_error`，本地模型的一块被整块重生成三次）。
const String kAiTimeoutCode = 'timeout';

/// 调用方已经不要结果（[AiChatClient.close]）。
const String kAiCancelledCode = 'cancelled';

/// 所配端点 + 模型收不收推理档位：推理档位设置是否有意义的唯一判据，由这家协议的
/// 适配器判（[AiWireAdapter.acceptsReasoningEffort]）。配置界面据此隐藏推理档位行，
/// 载荷构造据此决定发不发——两处同一份判据。
bool aiModelAcceptsReasoningEffort({
  required AiWireProtocol protocol,
  required Uri baseUrl,
  required String model,
}) => protocol.adapter.acceptsReasoningEffort(baseUrl: baseUrl, model: model);

/// 所配端点能不能显式关掉思考（[AiWireAdapter.canDisableReasoning]）：配置界面据此
/// 决定推理档位里有没有「关闭」，载荷构造据此决定发不发关闭开关——同一份判据。
bool aiModelCanDisableReasoning({
  required AiWireProtocol protocol,
  required Uri baseUrl,
  required String model,
}) => protocol.adapter.canDisableReasoning(baseUrl: baseUrl, model: model);

/// 配置界面推理档位的可选项：「默认」（[AiReasoningEffort.none]）总在；端点认得
/// 关闭开关才有「关闭」；所配模型收档位才有 low / medium / high。只剩「默认」时
/// 界面不显示这一行。
List<AiReasoningEffort> aiReasoningChoices({
  required AiWireProtocol protocol,
  required Uri baseUrl,
  required String model,
}) {
  final bool canDisable = aiModelCanDisableReasoning(
    protocol: protocol,
    baseUrl: baseUrl,
    model: model,
  );
  final bool acceptsLevels = aiModelAcceptsReasoningEffort(
    protocol: protocol,
    baseUrl: baseUrl,
    model: model,
  );
  return <AiReasoningEffort>[
    for (final AiReasoningEffort e in AiReasoningEffort.values)
      if (e == AiReasoningEffort.none ||
          (e == AiReasoningEffort.off && canDisable) ||
          (e.isLevel && acceptsLevels))
        e,
  ];
}

/// 这次请求实际生效的推理档位（[AiWireReasoning.effectiveReasoningEffort]）：所配
/// 模型不收档位、或端点不认得关闭开关时是 [AiReasoningEffort.none]，与存着的档位
/// 无关。
///
/// 档位跟着提供商存，换模型时不清：从推理模型换到非推理模型再换回来，用户选过的
/// 档位还在；换到不收的模型期间它只是不生效，不会让请求 400。
AiReasoningEffort effectiveAiReasoningEffort(AiProviderConfig provider) =>
    provider.protocol.adapter.effectiveReasoningEffort(provider);

/// [AiChatClient.ping] 的输出上限：够任何模型吐出第一个 token，也给推理模型的
/// 思考留了余量；正文被截断无所谓——测的是通路，不是回答。
const int _kPingMaxTokens = 32;

/// [AiChatClient.complete] 遇到临时性失败（[AiChatFailure.isTransient]：网络抖动 /
/// 超时、429、5xx）时最多尝试几次（含第一次）。2026-10-13 用户拍板：网络波动、
/// 偶发限流不能让一批 OCR 纠错直接作废。
const int kAiChatMaxAttempts = 3;

/// 重试的指数退避基数：第 n 次重试前等 base × 2^(n-1)（2 秒、4 秒）。提供商给了
/// `Retry-After` 就按它的。
const Duration kAiChatRetryBaseDelay = Duration(seconds: 2);

/// 提供商要求等得比这还久（`Retry-After` 动辄几分钟的额度耗尽）就不在后台干等，
/// 直接报失败——那不是抖动，是额度没了。
const Duration kAiChatMaxRetryWait = Duration(seconds: 60);

/// [AiChatClient.transcribeAudio] 一次请求的整体时限：上传一个音频分片（低码率
/// 十分钟约 2–3 MB，慢速移动网络要几十秒）再加服务端解码。
const Duration kAiTranscriptionRequestTimeout = Duration(minutes: 5);

/// 提供商协议没有语音转录端点（只有 OpenAI 兼容协议有 `/audio/transcriptions`）。
const String kAiTranscriptionUnsupportedProtocol = 'unsupported_protocol';

/// multipart 表单分隔串：随机 32 位十六进制，撞上音频字节的概率可忽略。
String aiMultipartBoundary() {
  final math.Random random = math.Random.secure();
  final StringBuffer sb = StringBuffer('----fushi');
  for (int i = 0; i < 32; i++) {
    sb.write(random.nextInt(16).toRadixString(16));
  }
  return sb.toString();
}

/// 手拼 `multipart/form-data` 请求体（RFC 7578）：普通字段按 [fields] 顺序（允许
/// 同名重复——`http.MultipartRequest.fields` 是 Map，装不下 OpenAI 的
/// `timestamp_granularities[]` 数组写法），最后一个文件字段。
List<int> encodeAiMultipartForm({
  required String boundary,
  required List<(String, String)> fields,
  required String fileField,
  required String fileName,
  required String fileContentType,
  required List<int> fileBytes,
}) {
  final BytesBuilder out = BytesBuilder(copy: false);
  void line(String text) => out.add(utf8.encode('$text\r\n'));
  String quote(String value) =>
      value.replaceAll('\r', ' ').replaceAll('\n', ' ').replaceAll('"', '%22');
  for (final (String name, String value) in fields) {
    line('--$boundary');
    line('Content-Disposition: form-data; name="${quote(name)}"');
    line('');
    line(value);
  }
  line('--$boundary');
  line(
    'Content-Disposition: form-data; name="${quote(fileField)}"; '
    'filename="${quote(fileName)}"',
  );
  line('Content-Type: $fileContentType');
  line('');
  out.add(fileBytes);
  out.add(utf8.encode('\r\n--$boundary--\r\n'));
  return out.takeBytes();
}

/// [AiChatClient.completeWithUsage] 的结果：正文 + 用量（取不到为 null）。
class AiChatCompletion {
  const AiChatCompletion({required this.text, this.usage, this.stopReason});

  final String text;
  final AiChatUsage? usage;

  /// 原样的停止原因（同 [AiChatTurn.stopReason]）；应答里没有时为 null。
  final String? stopReason;

  /// 输出撞上 `max_tokens` 被截断：[text] 只是回复的前半截。原样重发同一请求只会
  /// 在同一处再截一次，调用方要缩小这次要的输出（只问剩下的 / 接着往下写）。
  bool get truncated => isAiChatStopTruncated(stopReason);
}

/// 停止原因是不是某家协议的「输出到上限被截断」（[AiWireAdapter.truncatedStopReason]）。
/// 不按协议区分：互联主机转发回来的应答只带停止原因原文，不带协议。
bool isAiChatStopTruncated(String? stopReason) =>
    stopReason != null &&
    AiWireProtocol.values.any(
      (AiWireProtocol p) => p.adapter.truncatedStopReason == stopReason,
    );

/// 输出额度用尽的失败短码：回复正文为空、停止原因却是截断——推理模型（o 系列 /
/// gpt-5 / Gemini thinking / Claude extended thinking）把 `max_tokens` 全花在看不见
/// 的思考上，一个字的正文都没写（BUG-5469）。不是「模型什么也没回」
/// （`empty_response`），也不是临时性失败：原样重发只会在同一处再截一次，调用方要
/// 缩小这次要的输出（把输入拆小），或请用户调低推理强度。
const String kAiOutputLimitCode = 'output_limit';

/// 逐页 / 逐批的长任务里连续几次 [kAiOutputLimitCode] 就整次停下（BUG-6365）。
const int kAiOutputLimitStreakLimit = 2;

/// 逐页 / 逐批跑很多次请求的长任务（漫画演出标注、字幕 / 转录校对）数连续的
/// [kAiOutputLimitCode]。
///
/// 单独一次可能只是这一页 / 这一批特别密，记这一处失败、接着跑；连续
/// [kAiOutputLimitStreakLimit] 次就是推理强度这类设置问题——后面每次都一样，每次都
/// 按输出上限计费（BUG-6365：DeepSeek 默认 high 思考，一卷 120 页每页想光 8192
/// token），该整次停下、让用户改设置。中间拿到任何一次正文就清零。
class AiOutputLimitStreak {
  int _count = 0;

  /// 记一次 [kAiOutputLimitCode]；返回 true = 已连续 [kAiOutputLimitStreakLimit] 次，
  /// 该整次停下。
  bool recordOutputLimit() => ++_count >= kAiOutputLimitStreakLimit;

  /// 拿到了正文（不管合不合格）：清零。
  void recordReply() => _count = 0;
}

/// 正文为空的应答 → 失败：停止原因是截断时为 [kAiOutputLimitCode]，否则
/// `empty_response`。三种协议与互联主机转发同一口径。
AiChatFailure aiChatEmptyReplyFailure(String? stopReason) =>
    isAiChatStopTruncated(stopReason)
    ? const AiChatFailure(kAiOutputLimitCode)
    : const AiChatFailure('empty_response');

/// 模型的安全机制拒答的失败短码：Anthropic `stop_reason: "refusal"`、OpenAI
/// `finish_reason: "content_filter"`、Gemini `SAFETY` 等（各家原文见
/// [AiWireAdapter.refusalStopReasons]）。拒答时正文可能为空也可能只写了半截，
/// 两种都不是可用的回复；原样重发同一请求通常还是拒答，所以不重试。
const String kAiRefusalCode = 'refused';

/// 停止原因是不是某家协议的「安全机制拒答」。与 [isAiChatStopTruncated] 同理不按
/// 协议区分：互联主机转发回来的应答只带停止原因原文。
bool isAiChatStopRefusal(String? stopReason) =>
    stopReason != null &&
    AiWireProtocol.values.any(
      (AiWireProtocol p) => p.adapter.refusalStopReasons.contains(stopReason),
    );

/// 一轮应答能不能交给调用方：拒答（不论有没有正文）→ [kAiRefusalCode]；带工具
/// 调用却被截断 → [kAiOutputLimitCode]（参数可能只写了半截，照着执行会拿空参数 /
/// 残缺参数去跑写操作，BUG-6368）；正文为空且没有工具调用 →
/// [aiChatEmptyReplyFailure]；否则 null。直连三家协议与互联主机
/// 转发的 complete / chat 四条路径共用这一个判据。
AiChatFailure? aiChatReplyFailure({
  required String text,
  required bool hasToolCalls,
  required String? stopReason,
}) {
  if (isAiChatStopRefusal(stopReason)) {
    return const AiChatFailure(kAiRefusalCode);
  }
  if (hasToolCalls && isAiChatStopTruncated(stopReason)) {
    return const AiChatFailure(kAiOutputLimitCode);
  }
  if (text.trim().isEmpty && !hasToolCalls) {
    return aiChatEmptyReplyFailure(stopReason);
  }
  return null;
}

/// [AiChatClient.chat] 的结果：一轮应答的正文 + 工具调用 + 用量。
class AiChatTurn {
  const AiChatTurn({
    required this.text,
    required this.toolCalls,
    this.usage,
    this.stopReason,
    this.providerContent,
  });

  /// 可为空串（只调工具时）。
  final String text;
  final List<AiChatToolCall> toolCalls;
  final AiChatUsage? usage;

  /// 原样的 `finish_reason`（OpenAI）/ `stop_reason`（Anthropic）/
  /// `finishReason`（Gemini）；应答里没有时为 null。
  final String? stopReason;

  /// 这轮应答要逐字回放的原始内容块（[AiWireAdapter.parseReplayContent]）；
  /// 调用方把它挂到写进历史的 assistant 消息上。
  final AiProviderContent? providerContent;

  bool get hasToolCalls => toolCalls.isNotEmpty;
}

/// 调用失败。[message] 是**已脱敏**的短文案，可以直接进 UI——绝不含 API Key、
/// 完整 URL 或响应体原文（后两者都可能回显凭据）。
/// 2xx 应答里只有 `error`、没有应答本体（端点不对 / 兼容层拒绝）的失败短码，
/// 见 [AiChatClient] 的 `_postChat`。
const String kAiEndpointErrorCode = 'endpoint_error';

class AiChatFailure implements Exception {
  const AiChatFailure(this.message, {this.retryAfter});

  final String message;

  /// 服务端在限流应答里给的 `Retry-After`（没有就是 null）：决定这把 key 冷却多久；
  /// 所有 key 都被限流时也是整家提供商退避多久（[AiRateLimiter.backOff]）。
  final Duration? retryAfter;

  /// 换一把 key 重试可能成功：鉴权被拒、限流、余额 / 额度不足（见
  /// [aiFailureRotatesKey]）。
  bool get rotatesKey => aiFailureRotatesKey(message);

  /// 原样重试可能成功的失败：网络（`network_error`）、限流、5xx。
  /// 鉴权失败、4xx、坏回复、空回复、未配置都是配置或模型的问题，重试也一样；
  /// 超时（[kAiTimeoutCode]）是模型在给足的时限里没写完，重发只会从头再等一遍；
  /// [kAiCancelledCode]（客户端已 `close`）是调用方不要了，不重试。
  bool get isTransient =>
      message == 'network_error' ||
      message == 'rate_limited' ||
      message.startsWith('http_5');

  /// 配置类致命失败（[aiFailureStopsBatch]）：额度 / 余额用尽、鉴权被拒（换遍了 key
  /// 还是被拒才会抛到调用方）、没配提供商、端点 / 协议 / 互联主机配置不对。下一个
  /// 请求也必然同样失败，批量任务应立刻停掉后续所有 AI 调用，而不是逐条再问一遍。
  bool get stopsBatch => aiFailureStopsBatch(message);

  /// 这一问交给了外部 AI（[kAiHandedToAgentCode]）：不是故障，按「AI 没给答案」走规则。
  bool get handedToAgent => message == kAiHandedToAgentCode;

  @override
  String toString() => 'AiChatFailure: $message';
}

/// [AiChatFailure.stopsBatch] 的判据：哪些失败码说明「这家提供商眼下根本用不了」。
///
/// 与 [AiChatFailure.isTransient] 互斥：限流 / 网络 / 5xx 过一会儿就好，不在这里；
/// 坏回复、空回复、上下文超长、输出额度用完只跟这一次请求的内容有关，下一条照样
/// 可能成功，也不在这里。每个短码的取值登记在 [AiFailureCode.stopsBatch]；没登记的
/// （`http_*`、更新版本主机的新码）不停。
bool aiFailureStopsBatch(String code) =>
    AiFailureCode.tryParse(code)?.stopsBatch ?? false;

/// 造一件可取消的工作要用的客户端：[cancelled] 原样交给 [AiChatClient.new]。
/// 生产默认就是 `AiChatClient.new`；测试注入假上游时也必须把信号接上（见
/// [AiChatClient] 的「取消」一节）。
///
/// 生产闭包要写明是哪个 [AiFeature] 在用（`({cancelled}) => AiChatClient(feature: …,
/// cancelled: cancelled)`）。
typedef AiCancellableClientFactory =
    AiChatClient Function({Future<void>? cancelled});

/// 按 [AiProviderConfig.protocol] 分派的调用客户端。
///
/// [client] 可注入，测试用假客户端断言 wire 形状，不打真网。
///
/// 一家配了多把 key 时，每次请求都经 [_rotateKeys]：挑一把没在冷却的 key，
/// 遇到鉴权被拒 / 限流 / 额度不足就把它记进冷却、换下一把**重试当前请求**；全部
/// 失败时抛最有信息量的真实错误（[_KeyRoundFailure.reported]）。例外是 [ping]（用户点「测试连接」）：它逐把真打，
/// 冷却中的也打。健康记录存在 `healthStore`（默认全局 [aiKeyHealthStore]，app
/// 装配成持久化实现）。
///
/// **取消**：一件可取消的工作（用户能点「取消 / 停止」、任务能被撤）给它自己的
/// 客户端时把取消信号交给 [cancelled]——信号一完成客户端就 [close]，在途的请求
/// 立刻以 [kAiCancelledCode] 收场。这是全仓唯一的「取消即放弃在途请求」接法：
/// 流式请求没有整体时限，模型在写就一直等下去，只在请求之间轮询取消标志，点了
/// 取消就要等它写完。新的构造点要么接 [cancelled]，要么在
/// `fushi/test/ai/ai_chat_client_cancel_binding_guard_test.dart` 里登记为不可取消。
class AiChatClient {
  /// [feature]：哪个功能在用。外部 AI 发起的操作里，发送前按它核对用户的选择
  /// （[aiRequestHandedToAgent]）：没获许可的一次也不发。
  AiChatClient({
    required AiFeature feature,
    http.Client? client,
    AiKeyHealthStore? healthStore,
    DateTime Function()? clock,
    AiRateLimiter? rateLimiter,
    AiRelayTransport? relayTransport,
    Future<void>? cancelled,
  }) : this._(
         feature: feature,
         client: client,
         healthStore: healthStore,
         clock: clock,
         rateLimiter: rateLimiter,
         relayTransport: relayTransport,
         cancelled: cancelled,
       );

  /// 不属于任何功能的客户端，只有两处用：设置里测试连接 / 列模型（用户的显式自检，
  /// [ping] 与 [listModels] 不核对选择），以及互联主机替配对设备代发（是哪个功能由请求方
  /// 那台设备决定）。外部 AI 发起的操作里用它发对话会被拦下。
  AiChatClient.unbound({
    http.Client? client,
    AiKeyHealthStore? healthStore,
    DateTime Function()? clock,
    AiRateLimiter? rateLimiter,
    AiRelayTransport? relayTransport,
    Future<void>? cancelled,
  }) : this._(
         feature: null,
         client: client,
         healthStore: healthStore,
         clock: clock,
         rateLimiter: rateLimiter,
         relayTransport: relayTransport,
         cancelled: cancelled,
       );

  AiChatClient._({
    required AiFeature? feature,
    http.Client? client,
    AiKeyHealthStore? healthStore,
    DateTime Function()? clock,
    AiRateLimiter? rateLimiter,
    AiRelayTransport? relayTransport,
    Future<void>? cancelled,
  }) : _feature = feature,
       _client = client ?? createAppHttpIoClient(),
       _relayTransport = relayTransport,
       _ownsClient = client == null,
       _healthStore = healthStore,
       _clock = clock ?? DateTime.now,
       _rateLimiter = rateLimiter ?? AiRateLimiter.shared {
    // 信号只表示「不要了」，不带值、不该以错误完成。
    if (cancelled != null) unawaited(cancelled.then<void>((void _) => close()));
  }

  final http.Client _client;
  final bool _ownsClient;
  final AiFeature? _feature;

  /// 发送前的唯一核对（[completeWithUsage] / [chat] / [transcribeAudio] 都先过它）。
  void _authorize(List<AiChatMessage> messages) {
    if (aiRequestHandedToAgent(_feature, messages)) {
      throw const AiChatFailure(kAiHandedToAgentCode);
    }
  }

  /// 「互联主机」提供商（[AiProviderConfig.relay]）的出口；null = 现取全局装配点
  /// [aiRelayTransport]（app 在配对表可读之后才装上，客户端可能比那更早建）。
  final AiRelayTransport? _relayTransport;

  /// 互联主机提供商的一次调用：整个请求交给主机，限频 / key 轮换 / 临时性失败退避
  /// 都在主机上做（本机没有 key，也看不见主机那家的限额），这里不再叠一层重试——
  /// 重试一次就是让主机把一次花钱的补全重跑一遍。
  Future<AiChatTurn> _relay(
    AiProviderConfig provider,
    AiRelayMode mode, {
    List<AiChatMessage> messages = const <AiChatMessage>[],
    List<AiChatToolSpec> tools = const <AiChatToolSpec>[],
    int maxTokens = 2048,
  }) {
    if (_closed) throw const AiChatFailure(kAiCancelledCode);
    return _orCancelled(
      (Future<void> aborted) => sendAiRelayRequest(
        provider: provider,
        mode: mode,
        messages: messages,
        tools: tools,
        maxTokens: maxTokens,
        transport: _relayTransport,
        cancelled: aborted,
      ),
    );
  }

  /// 已经发出去、还在等应答的请求各自的「放弃」动作，[close] 时逐个调用。
  final Set<void Function()> _inFlight = <void Function()>{};

  /// [start] 发出的请求的结果；客户端在它完成前被 [close] 就立刻抛
  /// [kAiCancelledCode]，不等在途的请求自己结束（之后它成功还是失败都没人再看）。
  /// 传给 [start] 的 future 在那一刻完成，供它断开底层连接；这次请求结束后不再
  /// 持有任何东西（长寿的客户端发过多少请求都不累积）。
  Future<T> _orCancelled<T>(Future<T> Function(Future<void> aborted) start) {
    final Completer<T> out = Completer<T>();
    final Completer<void> aborted = Completer<void>();
    void abort() {
      if (out.isCompleted) return;
      aborted.complete();
      out.completeError(
        const AiChatFailure(kAiCancelledCode),
        StackTrace.current,
      );
    }

    _inFlight.add(abort);
    start(aborted.future)
        .then(
          (T value) {
            if (!out.isCompleted) out.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!out.isCompleted) out.completeError(error, stack);
          },
        )
        .whenComplete(() => _inFlight.remove(abort));
    return out.future;
  }

  final AiKeyHealthStore? _healthStore;
  final DateTime Function() _clock;

  /// 每次现取全局装配点：app 在偏好可读之后才换成持久化实现，客户端可能比那更早建。
  AiKeyHealthStore get _health => _healthStore ?? aiKeyHealthStore;

  /// 按提供商排队（[AiProviderConfig.requestsPerMinute] 与 `Retry-After`）。
  final AiRateLimiter _rateLimiter;

  /// 调用方已不要结果（[close]）。
  bool get _closed => _cancellation.isCancelled;

  /// 本客户端所有请求共用的取消信号，[close] 时触发：限频器里排队的、已经发出去
  /// 在等应答的都靠它立刻醒来。
  final AiRateLimitCancellation _cancellation = AiRateLimitCancellation();

  /// 调用方不再要结果：还在限频器里排队的请求立即放弃（不占空位），已经发出去的
  /// 请求不再等应答，之后的 [complete] 也不再发出——都抛 [kAiCancelledCode]。
  ///
  /// 取消不能靠「等这一次请求自己结束」：流式请求没有整体时限，模型在写就一直
  /// 写下去。
  void close() {
    _cancellation.cancel();
    for (final void Function() abort in _inFlight.toList()) {
      abort();
    }
    if (_ownsClient) {
      _client.close();
    }
  }

  /// 发一次问答，拿回模型的纯文本回复。
  ///
  /// 三种协议同一口径：回复为空或只有空白一律抛 `empty_response`——空串对每个
  /// 调用方都是「AI 什么也没给」，当成功返回只会把失败推迟成下游的解析错误。
  /// 例外：停止原因是截断（[isAiChatStopTruncated]）时抛 [kAiOutputLimitCode]——
  /// 推理模型把输出额度全花在了看不见的思考上，不是「模型没回」，原样重发也一样。
  ///
  /// 临时性失败（网络 / 超时、429、5xx）最多试 [kAiChatMaxAttempts] 轮，等待取指数
  /// 退避与 key 冷却到期中更晚者；退避写进限频器（[AiRateLimiter.backOff]），这家
  /// 并发在途的其它请求一起避让，不接着撞墙。要等超过 [kAiChatMaxRetryWait]、或
  /// 客户端已 [close]，不再重试、原样抛出（还在排队时被关抛 `cancelled`）。
  /// 鉴权 / 4xx / 坏回复重试也一样，直接抛。
  ///
  /// 只要正文的调用方用这个；要记账（token 用量）的用 [completeWithUsage]。
  Future<String> complete({
    required AiProviderConfig provider,
    required List<AiChatMessage> messages,
    int maxTokens = 2048,
  }) async => (await completeWithUsage(
    provider: provider,
    messages: messages,
    maxTokens: maxTokens,
  )).text;

  /// 同 [complete]，另外带回这次应答报告的 token 用量（[AiChatCompletion.usage]）。
  ///
  /// 失败语义与 [complete] 完全一致（空正文同样抛 `empty_response` /
  /// [kAiOutputLimitCode]）。应答里没有
  /// 用量字段时 `usage` 为 null——**不是 0**：费用统计要把它当「未知」单独计数。
  Future<AiChatCompletion> completeWithUsage({
    required AiProviderConfig provider,
    required List<AiChatMessage> messages,
    int maxTokens = 2048,
  }) async {
    _authorize(messages);
    if (!provider.isUsable) {
      throw const AiChatFailure('provider_not_configured');
    }
    if (provider.isInterconnectHost) {
      final AiChatTurn turn = await _relay(
        provider,
        AiRelayMode.complete,
        messages: messages,
        maxTokens: maxTokens,
      );
      final AiChatFailure? failure = aiChatReplyFailure(
        text: turn.text,
        hasToolCalls: false,
        stopReason: turn.stopReason,
      );
      if (failure != null) throw failure;
      return AiChatCompletion(
        text: turn.text,
        usage: turn.usage,
        stopReason: turn.stopReason,
      );
    }
    final Map<Object?, Object?> body = await _withRetry(
      provider,
      (String key) => _postChat(provider, key, messages, maxTokens),
    );
    final AiWireAdapter wire = provider.protocol.adapter;
    final String? text = wire.parseText(body);
    final String? stop = wire.parseStopReason(body);
    final AiChatFailure? failure = aiChatReplyFailure(
      text: text ?? '',
      hasToolCalls: false,
      stopReason: stop,
    );
    if (failure != null) throw failure;
    return AiChatCompletion(
      text: text!,
      usage: wire.parseUsage(body),
      stopReason: stop,
    );
  }

  /// 一轮带工具的对话：发 [messages]（可含 [AiChatMessage.assistantToolCalls] /
  /// [AiChatMessage.toolResult] 回放的历史）与 [tools]，拿回正文 + 工具调用。
  ///
  /// 发送路径与 [completeWithUsage] 完全同一条（限频、key 轮换、临时性失败退避）。
  /// [tools] 为空时请求体与 [complete] 逐字相同。不发 `tool_choice`，由模型自己决定
  /// 调不调工具。
  ///
  /// 只调工具、没有正文是合法的一轮；正文为空（或只有空白）**且**没有工具调用时抛
  /// `empty_response`（停止原因是截断时抛 [kAiOutputLimitCode]，同 [complete]）。是否该给这家发 [tools] 由调用方问
  /// [AiProviderConfig.supportsToolCalling]，这里不拦。
  Future<AiChatTurn> chat({
    required AiProviderConfig provider,
    required List<AiChatMessage> messages,
    List<AiChatToolSpec> tools = const <AiChatToolSpec>[],
    int maxTokens = 4096,
  }) async {
    _authorize(messages);
    if (!provider.isUsable) {
      throw const AiChatFailure('provider_not_configured');
    }
    if (provider.isInterconnectHost) {
      final AiChatTurn turn = await _relay(
        provider,
        AiRelayMode.chat,
        messages: messages,
        tools: tools,
        maxTokens: maxTokens,
      );
      final AiChatFailure? failure = aiChatReplyFailure(
        text: turn.text,
        hasToolCalls: turn.hasToolCalls,
        stopReason: turn.stopReason,
      );
      if (failure != null) throw failure;
      return turn;
    }
    final Map<Object?, Object?> body = await _withRetry(
      provider,
      (String key) => _postChat(provider, key, messages, maxTokens, tools),
    );
    final AiWireAdapter wire = provider.protocol.adapter;
    final List<AiChatToolCall> calls = wire.parseToolCalls(body);
    final String? stop = wire.parseStopReason(body);
    final String content = wire.parseText(body) ?? '';
    final AiChatFailure? failure = aiChatReplyFailure(
      text: content,
      hasToolCalls: calls.isNotEmpty,
      stopReason: stop,
    );
    if (failure != null) throw failure;
    return AiChatTurn(
      text: content,
      toolCalls: List<AiChatToolCall>.unmodifiable(calls),
      usage: wire.parseUsage(body),
      stopReason: stop,
      providerContent: wire.parseReplayContent(body),
    );
  }

  /// 「测试连接」：对**所配模型**发一次最小 chat 请求。
  ///
  /// 验证的是功能真正要走的那条路（chat 端点 + 鉴权 + 模型名）——listModels 只能
  /// 证明 key 和地址对，模型名拼错、账号没开通该模型、端点不支持 chat 都照样
  /// 「连接正常」，然后在功能里第一次真用时才失败。
  ///
  /// 成功判据是「这家按协议回了一份形状正确的应答」，**不要求有正文**：上限只给
  /// [_kPingMaxTokens]，推理模型（o 系列 / Gemini thinking）可能把额度全花在思考
  /// 上、正文为空并以长度截断收尾——那恰恰说明端点、鉴权、模型都是通的。
  ///
  /// 与 [complete] 不同，这里不问 [AiProviderConfig.isUsable]：停用的提供商也允许
  /// 先测再启用，缺 key 由服务端回 401 给出更具体的结论；没填模型则无从测起。
  ///
  /// 配了多把 key 时**每一把启用的 key 都真打一次**（按用户排的顺序，冷却中的也
  /// 打）：这是用户的显式自检，不是功能请求——余额不足被退避到几小时后的 key，
  /// 用户充值后点「测试连接」就该被重新验证、成功即清掉冷却；按轮换顺序只测第一把
  /// 能用的，会让它一直冷却到期。每把的结果照常落进健康记录（设置页框下的状态随之
  /// 刷新）。至少一把通过即成功；全部是换 key 类失败时抛最后一个真实错误；与 key
  /// 无关的失败（网络 / 5xx / 坏回复 / 模型不对）立即原样抛出。
  Future<void> ping(AiProviderConfig provider) async {
    // 互联主机提供商：由主机对它那家真发一次最小请求（主机逐把 key 测，结果落主机
    // 的健康记录）；模型名在主机上，本机不要求填。
    if (provider.isInterconnectHost) {
      await _relay(provider, AiRelayMode.ping, maxTokens: _kPingMaxTokens);
      return;
    }
    if (provider.model.trim().isEmpty) {
      throw const AiChatFailure('provider_not_configured');
    }
    final String topKey = provider.protocol.adapter.replyKey;
    final List<String> keys = provider.activeApiKeys;
    final List<String> probes = keys.isEmpty ? const <String>[''] : keys;
    AiChatFailure? last;
    bool anyOk = false;
    for (final String key in probes) {
      try {
        await _attemptKey(provider, key, (String probeKey) async {
          final Map<Object?, Object?> body = await _postChat(
            provider,
            probeKey,
            const <AiChatMessage>[AiChatMessage.user('ping')],
            _kPingMaxTokens,
          );
          if (body[topKey] is! List) {
            throw const AiChatFailure('bad_response');
          }
        });
        anyOk = true;
      } on AiChatFailure catch (failure) {
        if (!failure.rotatesKey) {
          rethrow;
        }
        last = failure;
      }
    }
    if (!anyOk) {
      throw last!;
    }
  }

  /// 拉这家提供商可用的模型，连同上游给的显示名 / 收图能力 / 单价（见
  /// [AiUpstreamModel]，没给的项为 null）。
  ///
  /// 存在的理由：内置预设里的默认模型名**必然过时**（厂商迭代比本 app 发版快），
  /// 把用户钉死在一个写死的字符串上迟早变成「开箱即 404」。
  ///
  /// 互联主机提供商没有模型列表可拉（选的是主机上的一家提供商，不是模型）：抛
  /// [kAiRelayOperationUnsupported]。
  Future<List<AiUpstreamModel>> listModels(AiProviderConfig provider) async {
    if (provider.isInterconnectHost) {
      throw const AiChatFailure(kAiRelayOperationUnsupported);
    }
    return _withKeyRotation(
      provider,
      (String key) => _listModels(provider, key),
    );
  }

  Future<List<AiUpstreamModel>> _listModels(
    AiProviderConfig provider,
    String key,
  ) async {
    final AiWireAdapter wire = provider.protocol.adapter;
    final Uri uri = wire.modelsUri(provider.baseUrl, key);
    final http.Response response = await _send(
      (Future<void> abortTrigger) =>
          http.AbortableRequest('GET', uri, abortTrigger: abortTrigger)
            ..headers.addAll(wire.headers(key)),
      timeout: kAiChatStartAllowance,
    );
    final Object? body = _decodeBody(response);
    if (body is! Map) {
      throw const AiChatFailure('bad_response');
    }
    return parseAiUpstreamModels(body);
  }

  /// 云端语音转录：一段音频发到 OpenAI 兼容的 `POST {baseUrl}/audio/transcriptions`
  /// （OpenAI Whisper、Groq 等），返回解码后的 `verbose_json` 应答（含 `segments`，
  /// 端点支持时还有逐词 `words`）。模型名取 [AiProviderConfig.model]——给转录用的
  /// 那家提供商填的就是 Whisper 模型（如 Groq 的 `whisper-large-v3`）。
  ///
  /// 与 [completeWithUsage] 同一套 key 轮换、限频与临时性失败退避（[_withRetry]），
  /// 失败同样只抛脱敏短码。协议没有转录端点（[AiWireAdapter.transcriptionUri] 为
  /// null，目前只有 OpenAI 兼容协议有）时抛 `unsupported_protocol`。单次上传大小由调用方控制（Groq 免费档 25 MB）。
  ///
  /// [language]：ISO-639 语言码（`ja` / `en` …），不传由服务端自动识别。
  /// [prompt]：Whisper 的提示文本（专名 / 文风示例），不传就不发。
  Future<Map<Object?, Object?>> transcribeAudio({
    required AiProviderConfig provider,
    required List<int> audioBytes,
    required String fileName,
    required String contentType,
    String? language,
    String? prompt,
  }) async {
    _authorize(const <AiChatMessage>[]);
    // 互联主机提供商只转发对话补全；音频转录整段交给主机有现成的任务通道（ASR
    // 任务），不在这里另开一条上传音频的路。
    if (provider.isInterconnectHost) {
      throw const AiChatFailure(kAiRelayOperationUnsupported);
    }
    final AiWireAdapter wire = provider.protocol.adapter;
    final Uri? endpoint = wire.transcriptionUri(provider.baseUrl);
    if (endpoint == null) {
      throw const AiChatFailure(kAiTranscriptionUnsupportedProtocol);
    }
    if (!provider.isUsable) {
      throw const AiChatFailure('provider_not_configured');
    }
    return _withRetry(
      provider,
      (String key) => _postTranscription(
        provider,
        wire,
        endpoint,
        key,
        audioBytes: audioBytes,
        fileName: fileName,
        contentType: contentType,
        language: language,
        prompt: prompt,
      ),
    );
  }

  Future<Map<Object?, Object?>> _postTranscription(
    AiProviderConfig provider,
    AiWireAdapter wire,
    Uri endpoint,
    String key, {
    required List<int> audioBytes,
    required String fileName,
    required String contentType,
    String? language,
    String? prompt,
  }) async {
    final String boundary = aiMultipartBoundary();
    final List<int> body = encodeAiMultipartForm(
      boundary: boundary,
      fields: <(String, String)>[
        ('model', provider.model.trim()),
        ('response_format', 'verbose_json'),
        // 同名字段要发两次（OpenAI 的数组写法）：Map 装不下，所以表单手拼。
        ('timestamp_granularities[]', 'segment'),
        ('timestamp_granularities[]', 'word'),
        ('temperature', '0'),
        if (language != null && language.trim().isNotEmpty)
          ('language', language.trim()),
        if (prompt != null && prompt.trim().isNotEmpty)
          ('prompt', prompt.trim()),
      ],
      fileField: 'file',
      fileName: fileName,
      fileContentType: contentType,
      fileBytes: audioBytes,
    );
    final Map<String, String> headers = wire.headers(key)
      ..['content-type'] = 'multipart/form-data; boundary=$boundary';
    final http.Response response = await _send(
      (Future<void> abortTrigger) =>
          http.AbortableRequest('POST', endpoint, abortTrigger: abortTrigger)
            ..headers.addAll(headers)
            ..bodyBytes = body,
      timeout: kAiTranscriptionRequestTimeout,
    );
    final Object? decoded = _decodeBody(response);
    if (decoded is! Map) {
      throw const AiChatFailure('bad_response');
    }
    return decoded;
  }

  // -------------------------------------------------------------------------
  // 多 key 轮换
  // -------------------------------------------------------------------------

  /// 一轮换 key（[_rotateKeys]），不重试；全部失败时抛 [_KeyRoundFailure.reported]。
  Future<T> _withKeyRotation<T>(
    AiProviderConfig provider,
    Future<T> Function(String key) attempt,
  ) async {
    try {
      return await _rotateKeys(provider, attempt);
    } on _KeyRoundFailure catch (round) {
      throw round.reported;
    }
  }

  /// 用 [provider] 的 key 依次执行 [attempt]，直到成功或这一轮没有 key 可试。
  ///
  /// - 候选是 [among]（null = 全部启用的 key）；没有任何 key（本地推理服务）时
  ///   候选只有空 key，不记健康。
  /// - **每一把**都是先 [beforeEach]（限频排队）、再按排完队那一刻的健康记录
  ///   （[orderAiKeysForRequest]）挑下一把：排队期间别的请求刚让某把 key 冷却，
  ///   这一把就不会被选中。
  /// - 冷却中的 key 只在本轮第一把、且没有别的可用 key 时真打一次（「宁可真打
  ///   一次拿回真实错误」，见 [orderAiKeysForRequest]），打完本轮结束；本轮已经有
  ///   key 失败之后，剩下的都在冷却就不再去撞。
  /// - 换 key 类失败（鉴权 / 限流 / 额度，[aiFailureRotatesKey]）：记进冷却
  ///   （[_attemptKey]），换下一把；与 key 无关的临时性失败（网络 / 5xx）：换了
  ///   也一样，本轮结束；与 key 无关的非临时性失败（4xx / 坏回复）：原样抛出。
  /// - 本轮结束仍没成功：抛 [_KeyRoundFailure]，带每把试过的 key 各自的失败原因，
  ///   由调用方决定重不重试、重试时只在哪些 key 里选。
  Future<T> _rotateKeys<T>(
    AiProviderConfig provider,
    Future<T> Function(String key) attempt, {
    Set<String>? among,
    Future<void> Function()? beforeEach,
  }) async {
    final List<String> keys = provider.activeApiKeys;
    final List<String> pool = keys.isEmpty
        ? const <String>['']
        : keys.where((String k) => among?.contains(k) ?? true).toList();
    final Map<String, AiChatFailure> failures = <String, AiChatFailure>{};
    while (true) {
      final List<String> left = pool
          .where((String k) => !failures.containsKey(k))
          .toList();
      if (left.isEmpty) break;
      await beforeEach?.call();
      final DateTime now = _clock();
      final String key = orderAiKeysForRequest(
        providerId: provider.id,
        keys: left,
        store: _health,
        now: now,
      ).first;
      final bool cooling =
          _health.read(aiKeyFingerprint(provider.id, key))?.isCoolingAt(now) ??
          false;
      if (cooling && failures.isNotEmpty) break;
      try {
        return await _attemptKey(provider, key, attempt);
      } on AiChatFailure catch (failure) {
        if (!failure.rotatesKey && !failure.isTransient) rethrow;
        failures[key] = failure;
        if (!failure.rotatesKey || cooling) break;
      }
    }
    throw _KeyRoundFailure(failures);
  }

  /// 用一把具体的 key 执行一次 [attempt]，并把结果落进健康记录；失败原样抛出。
  ///
  /// 发出前先记下这把 key 的记录（`seen`），落账走 [AiKeyHealthStore.update]，由
  /// [aiKeyHealthAfterSuccess] / [aiKeyHealthAfterFailure] 拿 `seen` 与落账时的
  /// 当前值比较：同一把 key 上并发的请求不会把一阵限流记成多次失败，按旧视图
  /// 发出的成功也不会抹掉别处刚记的冷却。只有换 key 类失败（[aiFailureRotatesKey]）
  /// 才记冷却。[key] 为空（本地推理服务没有 key）时不记健康。
  ///
  /// 限频排队必须在调用本函数**之前**完成（[_rotateKeys] 的 `beforeEach`）：`seen`
  /// 若在排队前读，排队期间别处记下的失败会被当成「同一阵限流」，不再累加。
  Future<T> _attemptKey<T>(
    AiProviderConfig provider,
    String key,
    Future<T> Function(String key) attempt,
  ) async {
    if (key.isEmpty) {
      return attempt(key);
    }
    final AiKeyHealthStore store = _health;
    final String fingerprint = aiKeyFingerprint(provider.id, key);
    final AiKeyHealth? seen = store.read(fingerprint);
    try {
      final T result = await attempt(key);
      store.update(
        fingerprint,
        (AiKeyHealth? current) =>
            aiKeyHealthAfterSuccess(seen: seen, current: current),
      );
      return result;
    } on AiChatFailure catch (failure) {
      if (failure.rotatesKey) {
        final DateTime now = _clock();
        store.update(
          fingerprint,
          (AiKeyHealth? current) => aiKeyHealthAfterFailure(
            seen: seen,
            current: current,
            reason: failure.message,
            retryAfter: failure.retryAfter,
            now: now,
          ),
        );
      }
      rethrow;
    }
  }

  /// 发一次 chat 请求（请求形状由这家协议的适配器给，一律流式），返回拼好的应答
  /// 对象（与这家非流式应答同形，不解释正文）。
  ///
  /// [tools] 为空时三家的请求体都不带工具字段，与没有 tool calling 之前逐字相同。
  ///
  /// 判活见 [_readStreamed]：第一口输出之前按 [kAiChatStartAllowance]（模型可能
  /// 一声不吭地思考时按 [aiChatSilentThinkingAllowance]），开始输出之后按
  /// [kAiChatStreamIdleTimeout]，每收到一个字节重新计时。
  Future<Map<Object?, Object?>> _postChat(
    AiProviderConfig provider,
    String key,
    List<AiChatMessage> messages,
    int maxTokens, [
    List<AiChatToolSpec> tools = const <AiChatToolSpec>[],
  ]) async {
    final AiWireAdapter wire = provider.protocol.adapter;
    final String endpoint = '${provider.protocol.name} ${provider.baseUrl}';
    final bool streamUsage = !_streamUsageRejected.contains(endpoint);
    final AiWireRequest request = wire.chatRequest(
      provider: provider,
      key: key,
      messages: messages,
      maxTokens: maxTokens,
      tools: tools,
      streamUsage: streamUsage,
    );
    final Map<Object?, Object?> body;
    try {
      body = await _sendStreamed(
        (Future<void> abortTrigger) =>
            http.AbortableRequest(
                'POST',
                request.uri,
                abortTrigger: abortTrigger,
              )
              ..headers.addAll(wire.headers(key))
              ..body = jsonEncode(request.payload),
        accumulator: wire.streamAccumulator(),
        untilOutput: wire.mayThinkSilently(provider)
            ? aiChatSilentThinkingAllowance(maxTokens)
            : kAiChatStartAllowance,
        sentStreamUsage: streamUsage,
        sentReasoning:
            wire.effectiveReasoningEffort(provider) != AiReasoningEffort.none,
        source: '$endpoint ${provider.model}',
      );
    } on _StreamUsageRejected {
      // 这个端点不认 `stream_options`（严格校验的兼容层回 400）：记下来，本进程里
      // 对它不再要用量块，这次请求按不要的形状重发一次（400 不计费、模型没开始
      // 生成）。用量拿不到时记「未知」，不是 0。
      _streamUsageRejected.add(endpoint);
      return _postChat(provider, key, messages, maxTokens, tools);
    }
    // 2xx 却是一份错误体、没有应答本体：LM Studio 对它不认识的路径回
    // `200 {"error":"Unexpected endpoint or method. (POST /chat/completions)"}`
    // （base URL 少了 `/v1` 时就是这样）。当成功解析只会报「AI 没有返回内容」，
    // 用户无从下手；单独报 `endpoint_error`，界面提示检查接口地址（反馈
    // GewyVIt5oo）。短码不带服务端原文（可能含路径等）。
    if (body[wire.replyKey] == null && body['error'] != null) {
      throw const AiChatFailure(kAiEndpointErrorCode);
    }
    return body;
  }

  /// 拒收 `stream_options` 的端点（`协议 baseUrl`）：进程内记住，之后对它的请求
  /// 不再要流末用量块（[AiWireAdapter.chatRequest] 的 `streamUsage`）。
  static final Set<String> _streamUsageRejected = <String>{};

  /// 发过结束标记的来源（`协议 baseUrl 模型`），进程内记住：没有结束标记的流是
  /// 「断了」还是「这家从来不发」，单看一条流分不出来，看它以前发没发过就能分
  /// （BUG-6318）。聚合端点后面不同模型的上游行为不同，所以带上模型。
  static final Set<String> _streamEndMarked = <String>{};

  /// 流结束时把拼好的应答体交出去；没写完的抛 [AiWireStreamIncompleteException]。
  /// 从没发过结束标记的来源照常返回（停止原因为 null，与非流式缺这个字段同形）。
  ///
  /// [wholeBody]：应答是一份解得开的 JSON 数组（不是 SSE）。数组有右括号收尾，断在
  /// 中间根本解不开，所以没有结束标记也算写完，只查内容本身有没有缺口。
  static Map<Object?, Object?> _finishStream(
    AiWireStreamAccumulator accumulator,
    String source, {
    bool wholeBody = false,
  }) {
    switch (accumulator.end) {
      case AiWireStreamEnd.marked:
        _streamEndMarked.add(source);
      case AiWireStreamEnd.unmarked:
        if (!wholeBody && _streamEndMarked.contains(source)) {
          throw const AiWireStreamIncompleteException();
        }
      case AiWireStreamEnd.broken:
        throw const AiWireStreamIncompleteException();
    }
    return accumulator.finish();
  }

  /// 发一次流式请求并拼出应答体（[_readStreamed]）。沉默超过判活窗口抛
  /// [kAiTimeoutCode]，客户端被 [close] 抛 [kAiCancelledCode]，≥400 与流内错误按
  /// [classifyAiHttpFailure] 归类，数据不成形抛 `bad_response`，其余传输层失败（含
  /// 应答没写完流就结束，[_finishStream]）抛 `network_error`。
  Future<Map<Object?, Object?>> _sendStreamed(
    _AbortableRequestBuilder request, {
    required AiWireStreamAccumulator accumulator,
    required Duration untilOutput,
    required bool sentStreamUsage,
    required bool sentReasoning,
    required String source,
  }) async {
    if (_closed) throw const AiChatFailure(kAiCancelledCode);
    try {
      return await _orCancelled(
        (Future<void> aborted) => _readStreamed(
          request,
          accumulator: accumulator,
          untilOutput: untilOutput,
          sentStreamUsage: sentStreamUsage,
          sentReasoning: sentReasoning,
          source: source,
          aborted: aborted,
        ),
      );
    } on AiChatFailure {
      rethrow;
    } on _StreamUsageRejected {
      rethrow;
    } on TimeoutException {
      throw const AiChatFailure(kAiTimeoutCode);
    } on AiWireStreamError catch (error) {
      throw classifyAiHttpFailure(
        statusCode: error.statusCode,
        bodyBytes: utf8.encode(jsonEncode(error.body)),
        sentReasoning: sentReasoning,
        retryAfterHeader: null,
        now: _clock(),
      );
    } on FormatException {
      throw const AiChatFailure('bad_response');
    } catch (_) {
      // [close] 关掉自有连接时在途请求以传输层异常收场：那是取消，不是网络故障。
      if (_closed) throw const AiChatFailure(kAiCancelledCode);
      // 原始异常可能带完整 URL（含 Gemini 的 ?key=），绝不透出。
      throw const AiChatFailure('network_error');
    }
  }

  /// 读一次流式应答，按「多久没收到字节」判活：
  ///
  /// - 计时从发出请求开始，**每收到一块字节重新计时**（应答头、SSE 注释心跳、空
  ///   事件都算——那都是对端还活着的证据）；
  /// - 窗口在拼装器报告第一口生成内容（[AiWireStreamAccumulator.add]）之前是
  ///   [untilOutput]，之后是 [kAiChatStreamIdleTimeout]；
  /// - 窗口内一个字节都没到：抛 [TimeoutException]，经中止触发器断开连接（应答头
  ///   还没到时也断得开）。
  ///
  /// 应答不是 `text/event-stream`（个别兼容端点不理会 `stream: true`、照旧回整份
  /// JSON）时按非流式读：JSON 对象原样作应答体，JSON 数组（Gemini 不认 `alt=sse`
  /// 时的形状）逐项交给拼装器。≥400 读完错误体后抛归类好的 [AiChatFailure]。
  /// [aborted] 完成时断开连接、不再交结果（[_orCancelled] 已经替调用方收场）。
  Future<Map<Object?, Object?>> _readStreamed(
    _AbortableRequestBuilder buildRequest, {
    required AiWireStreamAccumulator accumulator,
    required Duration untilOutput,
    required bool sentStreamUsage,
    required bool sentReasoning,
    required String source,
    required Future<void> aborted,
  }) {
    final Completer<Map<Object?, Object?>> done =
        Completer<Map<Object?, Object?>>();
    Timer? watchdog;
    StreamSubscription<List<int>>? subscription;
    Duration window = untilOutput;
    // 放弃这次请求时真正断开连接：应答头还没到时只取消订阅断不了（订阅还不
    // 存在），挂着不回的服务端会把连接一直占着。
    final Completer<void> abort = Completer<void>();

    void fail(Object error, [StackTrace? stack]) {
      watchdog?.cancel();
      subscription?.cancel().ignore();
      if (!abort.isCompleted) abort.complete();
      if (!done.isCompleted) done.completeError(error, stack);
    }

    void rearm() {
      watchdog?.cancel();
      watchdog = Timer(
        window,
        () => fail(TimeoutException('AI stream went silent', window)),
      );
    }

    void feed(Iterable<AiSseEvent> events) {
      for (final AiSseEvent event in events) {
        if (accumulator.add(event)) window = kAiChatStreamIdleTimeout;
      }
    }

    rearm();
    unawaited(aborted.then<void>((void _) => fail(const _Aborted())));
    _client.send(buildRequest(abort.future)).then<void>((
      http.StreamedResponse response,
    ) {
      if (done.isCompleted) {
        response.stream.listen(null).cancel().ignore();
        return;
      }
      rearm();
      final int status = response.statusCode;
      final bool sse =
          status < 400 &&
          (response.headers['content-type'] ?? '').toLowerCase().contains(
            'text/event-stream',
          );
      final AiSseDecoder? decoder = sse ? AiSseDecoder() : null;
      final BytesBuilder raw = BytesBuilder(copy: false);
      subscription = response.stream.listen(
        (List<int> chunk) {
          if (done.isCompleted) return;
          try {
            if (decoder != null) {
              feed(decoder.add(chunk));
            } else {
              raw.add(chunk);
            }
          } catch (error, stack) {
            fail(error, stack);
            return;
          }
          rearm();
        },
        onError: fail,
        onDone: () {
          watchdog?.cancel();
          if (done.isCompleted) return;
          try {
            if (status >= 400) {
              final Uint8List bytes = raw.takeBytes();
              if (sentStreamUsage &&
                  (status == 400 || status == 422) &&
                  utf8
                      .decode(bytes, allowMalformed: true)
                      .contains('stream_options')) {
                throw const _StreamUsageRejected();
              }
              throw classifyAiHttpFailure(
                statusCode: status,
                bodyBytes: bytes,
                sentReasoning: sentReasoning,
                retryAfterHeader: response.headers['retry-after'],
                now: _clock(),
              );
            }
            if (decoder != null) {
              final List<AiSseEvent> tail = decoder.close();
              try {
                feed(tail);
              } on FormatException {
                // 最后一个事件没等到收尾的空行、数据又解不开：断在事件中间。
                throw const AiWireStreamIncompleteException();
              }
              done.complete(_finishStream(accumulator, source));
              return;
            }
            final Object? decoded = jsonDecode(utf8.decode(raw.takeBytes()));
            if (decoded is Map) {
              done.complete(decoded);
            } else if (decoded is List) {
              feed(<AiSseEvent>[
                for (final Object? item in decoded)
                  if (item is Map) (event: null, data: jsonEncode(item)),
              ]);
              done.complete(
                _finishStream(accumulator, source, wholeBody: true),
              );
            } else {
              throw const FormatException('reply is not a JSON object');
            }
          } catch (error, stack) {
            done.completeError(error, stack);
          }
        },
        cancelOnError: true,
      );
    }, onError: fail);
    return done.future;
  }

  // -------------------------------------------------------------------------
  // 共用
  // -------------------------------------------------------------------------

  /// 一次 [complete] 的完整发送：外层是临时性失败的退避重试，内层每一轮都经
  /// [_rotateKeys] 换 key，每把 key 真正发出前先在限频器排队（[_acquire]）。
  ///
  /// 某把 key 被限流只让**这把 key** 冷却（[_attemptKey]），轮换照常换下一把，不把
  /// 整家提供商拖进 `Retry-After`；只有一轮里所有候选 key 都失败、其中又有临时性
  /// 失败（限流、网络、5xx）时，才按 [_retryDelay] 让整家退避——这时并发在途的其它
  /// 请求本来也会撞同一堵墙。下一轮只在上一轮**因临时性原因**失败的 key 里选：
  /// 鉴权被拒 / 额度用尽的 key 在这次请求里不再试，最终报错也不会被它们顶替。
  Future<T> _withRetry<T>(
    AiProviderConfig provider,
    Future<T> Function(String key) send,
  ) async {
    Set<String>? among;
    for (int round = 1; ; round++) {
      try {
        return await _rotateKeys(
          provider,
          send,
          among: among,
          beforeEach: () => _acquire(provider),
        );
      } on _KeyRoundFailure catch (failed) {
        final Duration? wait = _retryDelay(provider, failed, round);
        if (wait == null) {
          // 放弃这次请求也要让整家先停一会儿：否则下一个请求立刻拿到空位、再撞同
          // 一堵墙（单 key 时冷却拦不住它，见 [orderAiKeysForRequest]）——漫画 AI
          // OCR 曾因此一页接一页地吃 429。暂停封顶 [kAiChatMaxRetryWait]：之后的
          // 请求仍然真的发出去（不凭本地冷却编失败），只是不再挤成一串。
          final Duration? cooling = _untilSoonestReady(provider, failed);
          if (cooling != null) {
            _rateLimiter.backOff(
              provider,
              cooling > kAiChatMaxRetryWait ? kAiChatMaxRetryWait : cooling,
            );
          }
          throw failed.reported;
        }
        _rateLimiter.backOff(provider, wait);
        among = failed.transientKeys;
      }
    }
  }

  /// 在限频器排到这家的空位；[close] 之后（含排队途中被关）抛 `cancelled`。
  Future<void> _acquire(AiProviderConfig provider) async {
    if (!await _rateLimiter.acquire(provider, cancellation: _cancellation)) {
      throw const AiChatFailure(kAiCancelledCode);
    }
  }

  /// 第 [round] 轮失败后还要不要再试、等多久；null = 不再试。
  ///
  /// 等待取「指数退避」与「上一轮因临时性原因失败的 key 里最早能再试的时刻」中
  /// 更晚的那个：一把 429 没带 `Retry-After` 的 key 冷却一分钟，2 秒后重打只会
  /// 撞在冷却上、把冷却越推越长。要等超过 [kAiChatMaxRetryWait] 就不在后台干等。
  Duration? _retryDelay(
    AiProviderConfig provider,
    _KeyRoundFailure failed,
    int round,
  ) {
    if (_closed || round >= kAiChatMaxAttempts) return null;
    final Duration? untilReady = _untilSoonestReady(provider, failed);
    if (untilReady == null) return null;
    final Duration backoff = kAiChatRetryBaseDelay * (1 << (round - 1));
    final Duration wait = untilReady > backoff ? untilReady : backoff;
    return wait > kAiChatMaxRetryWait ? null : wait;
  }

  /// 上一轮因临时性原因失败的 key 里，最早那把还要多久能再试；没有临时性失败
  /// （全是鉴权被拒 / 额度用尽）为 null。
  Duration? _untilSoonestReady(
    AiProviderConfig provider,
    _KeyRoundFailure failed,
  ) {
    DateTime? soonest;
    for (final String key in failed.transientKeys) {
      final DateTime ready = _keyReadyAt(provider, key, failed.failures[key]!);
      if (soonest == null || ready.isBefore(soonest)) soonest = ready;
    }
    return soonest?.difference(_clock());
  }

  /// 这把 key 刚以 [failure] 失败，何时能再试：冷却记录与应答里 `Retry-After`
  /// 两者更晚的那个（没有 key 的本地服务没有冷却记录，只看后者）。
  DateTime _keyReadyAt(
    AiProviderConfig provider,
    String key,
    AiChatFailure failure,
  ) {
    final DateTime now = _clock();
    final DateTime byReply = now.add(failure.retryAfter ?? Duration.zero);
    final DateTime? byHealth = _health
        .read(aiKeyFingerprint(provider.id, key))
        ?.cooldownUntil;
    return byHealth != null && byHealth.isAfter(byReply) ? byHealth : byReply;
  }

  /// 发一次请求并等整份应答，最多等 [timeout]：到时抛 [kAiTimeoutCode]，客户端
  /// 被 [close] 抛 [kAiCancelledCode]（不论底层连接断没断），其余传输层失败抛
  /// `network_error`。
  Future<http.Response> _send(
    _AbortableRequestBuilder buildRequest, {
    required Duration timeout,
  }) async {
    if (_closed) throw const AiChatFailure(kAiCancelledCode);
    final http.Response response;
    // 超时或被 [close] 时真正断开连接（同 [_readStreamed]），不只是不再等。
    final Completer<void> abort = Completer<void>();
    void abandon() {
      if (!abort.isCompleted) abort.complete();
    }

    try {
      response = await _orCancelled((Future<void> aborted) {
        unawaited(aborted.then<void>((void _) => abandon()));
        return _client
            .send(buildRequest(abort.future))
            .then(http.Response.fromStream)
            .timeout(
              timeout,
              onTimeout: () {
                abandon();
                throw TimeoutException('AI request timed out', timeout);
              },
            );
      });
    } on AiChatFailure {
      rethrow;
    } on TimeoutException {
      throw const AiChatFailure(kAiTimeoutCode);
    } catch (_) {
      // [close] 关掉自有连接时在途请求以传输层异常收场：那是取消，不是网络故障。
      if (_closed) throw const AiChatFailure(kAiCancelledCode);
      // 原始异常可能带完整 URL（含 Gemini 的 ?key=），绝不透出。
      throw const AiChatFailure('network_error');
    }
    if (response.statusCode >= 400) {
      throw classifyAiHttpFailure(
        statusCode: response.statusCode,
        bodyBytes: response.bodyBytes,
        // 走这里的是拉模型列表与音频转录：都没有推理字段。
        sentReasoning: false,
        retryAfterHeader: response.headers['retry-after'],
        now: _clock(),
      );
    }
    return response;
  }

  Object? _decodeBody(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const AiChatFailure('bad_response');
    }
  }
}

/// 按给定的中止触发器建一次请求（[http.AbortableRequest]）：调用层放弃这次请求
/// （判活超时、[AiChatClient.close]）时完成触发器，底层连接随之断开。
typedef _AbortableRequestBuilder =
    http.BaseRequest Function(Future<void> abortTrigger);

/// 端点拒收 `stream_options`（[AiChatClient._postChat] 记下后不带它重发）。
class _StreamUsageRejected implements Exception {
  const _StreamUsageRejected();
}

/// [AiChatClient._orCancelled] 已经替调用方以 [kAiCancelledCode] 收场，读流的那一侧
/// 只需断开连接，这个错误没人再看。
class _Aborted implements Exception {
  const _Aborted();
}

/// 一轮换 key 没有成功（[AiChatClient._rotateKeys]）：每把试过的 key 各自因什么
/// 失败，按尝试顺序（没有 key 的本地服务记在空串下）。至少有一条。
class _KeyRoundFailure implements Exception {
  _KeyRoundFailure(this.failures) : assert(failures.isNotEmpty);

  final Map<String, AiChatFailure> failures;

  /// 因临时性原因（限流 / 网络 / 5xx）失败、过一会儿可能就好的 key。
  Set<String> get transientKeys => <String>{
    for (final MapEntry<String, AiChatFailure> e in failures.entries)
      if (e.value.isTransient) e.key,
  };

  /// 这次请求最终报给调用方的错误：有临时性失败时报最后一个临时性失败——请求
  /// 是被它挡住的（「限流了，稍后再试」），某把失效 key 的 `unauthorized` 只说明
  /// 那一把的问题，不能顶替它；全是 key 本身的问题时报最后一个。
  AiChatFailure get reported => failures.values.lastWhere(
    (AiChatFailure f) => f.isTransient,
    orElse: () => failures.values.last,
  );
}

/// 应答体里只看开头这么多字节找特征词：错误体都很短，没必要整份解码。
const int _kFailureBodyScanBytes = 4096;

/// 余额 / 额度用尽的特征词（各家错误体里的 code 或 message 片段，小写比较）：
/// - OpenAI：`insufficient_quota`、`billing_hard_limit_reached`、`billing_not_active`；
/// - DeepSeek 等：`Insufficient Balance` / 「余额不足」；SiliconFlow：「balance is
///   insufficient」；
/// - Anthropic：「credit balance is too low」；OpenRouter：「requires more credits」；
/// - Moonshot：`exceeded_current_quota_error`；阿里云百炼：`Arrearage`；智谱：「欠费」。
///
/// **只收明确的错误码 / 短语**，不收裸词 `billing`：Gemini 的**普通限流** 429
/// （RESOURCE_EXHAUSTED）正文就写着「check your plan and billing details」，裸词
/// 命中会把一次过几十秒就好的限流当成余额耗尽——丢掉限流语义、按失败次数指数
/// 退避；任何正文里提到 billing 的无关 400 也会被误判。
const List<String> _kQuotaMarkers = <String>[
  'insufficient_quota',
  'insufficient quota',
  'insufficient_balance',
  'insufficient balance',
  'balance is insufficient',
  'credit balance',
  'more credits',
  'billing_hard_limit_reached',
  'billing_not_active',
  'exceeded_current_quota_error',
  'arrearage',
  '余额不足',
  '欠费',
];

/// 请求超出模型上下文窗口的失败短码（反馈 GewyVIt5oo：本地小上下文模型被 AI 助手
/// 的系统提示 + 对话撑爆）。界面据此提示调大服务端上下文长度或开新对话，而不是
/// 只报一个看不懂的 `http_400`。不是临时性失败：原样重发还是超长。
const String kAiContextOverflowCode = 'context_overflow';

/// 上下文超长的特征词（小写比较）：
/// - OpenAI / 兼容层：`context_length_exceeded`、「maximum context length」；
/// - llama.cpp server：「the request exceeds the available context size」；
/// - LM Studio：「…context length of only 4096 tokens」「context the overflows」；
/// - Ollama / vLLM：「context window」「n_ctx」；Anthropic：「prompt is too long」；
/// - Gemini：「exceeds the maximum number of tokens」。
///
/// 只认 400 / 413 / 422 / 500：OpenAI 的 TPM 限流是 429「Request too large … tokens
/// per min」，那是限流不是窗口，交给 `rate_limited`。
const List<String> _kContextOverflowMarkers = <String>[
  'context_length_exceeded',
  'context length',
  'context size',
  'context window',
  'maximum context',
  'context the overflows',
  'context overflow',
  'n_ctx',
  'prompt is too long',
  'maximum number of tokens',
];

/// 服务端不收请求里的 `reasoning_effort` 的失败短码（BUG-5468）：自定义兼容端点
/// 或 Fushi 认不出的模型不收推理档位时，界面据此提示去把「推理」改成关闭，而不是
/// 只报一个看不懂的 `http_400`。不是临时性失败：原样重发还是被拒。
const String kAiReasoningUnsupportedCode = 'reasoning_unsupported';

/// 服务端拿推理字段说事、但这次请求**没带任何推理设置**的失败短码（反馈 znCfif_38K）：
/// 拒的是模型自带的推理与请求里别的东西（多半是工具）在这个接口上的组合。用户把
/// 「推理」改成默认也没用——本来就是默认，所以不能归成 [kAiReasoningUnsupportedCode]。
const String kAiReasoningConflictCode = 'reasoning_conflict';

/// 推理字段被点名的特征词（小写比较）：OpenAI 回 `param: "reasoning_effort"`，
/// 兼容层多半回「Unrecognized request argument supplied: reasoning_effort」——
/// 都带字段名本身。只在 400 / 422 上认；这次发没发推理设置决定归哪一类。
const List<String> _kReasoningMarkers = <String>[
  'reasoning_effort',
  // Anthropic 协议的推理档位字段（`output_config.effort`）。
  'output_config',
];

/// key 本身无效的特征词：Gemini 对坏 key 回的是 **400** `API_KEY_INVALID`
/// （「API key not valid」），只看状态码认不出是鉴权问题。
const List<String> _kInvalidKeyMarkers = <String>[
  'api_key_invalid',
  'api key not valid',
  'invalid_api_key',
  'invalid api key',
  'incorrect api key',
];

/// 把一个 ≥400 的应答归成脱敏短码（绝不带出响应体原文）。
///
/// - 402，或 400/403/429 且体里有余额特征词 → `quota_exhausted`（换 key 重试）；
/// - 401 / 403，或 400 且体里有坏 key 特征词 → `unauthorized`（换 key 重试）；
/// - 400/413/422/500 且体里有上下文超长特征词 → [kAiContextOverflowCode]（不重试）；
/// - 400/422 且体里提到 `reasoning_effort` / `output_config`：这次请求带了推理
///   设置 → [kAiReasoningUnsupportedCode]，没带 → [kAiReasoningConflictCode]（都不重试）；
/// - 429 → `rate_limited`，带上 `Retry-After`（换 key 重试，这把按它冷却）；
/// - 其余 → `http_<状态码>`（与 key 无关，不换 key）。
///
/// [sentReasoning]：这次请求带没带推理设置，档位和「关闭」开关都算，与载荷构造同一
/// 判据（[AiWireReasoning.effectiveReasoningEffort]）。服务端点名推理字段不等于我们发了
/// 它，「改掉这项设置」的归类必须以真发过为准；点名的字段名不必与发的相同（「关闭」
/// 发的是 `thinking`，中转也会把一家的字段翻成另一家的）。
///
/// 余额判据排在限流之前：OpenAI 额度用尽回的是 429 `insufficient_quota`，按限流
/// 处理会把它当成「过一会儿就好」。
AiChatFailure classifyAiHttpFailure({
  required int statusCode,
  required List<int> bodyBytes,
  required bool sentReasoning,
  required String? retryAfterHeader,
  required DateTime now,
}) {
  final String body = utf8
      .decode(
        bodyBytes.length > _kFailureBodyScanBytes
            ? bodyBytes.sublist(0, _kFailureBodyScanBytes)
            : bodyBytes,
        allowMalformed: true,
      )
      .toLowerCase();
  bool has(List<String> markers) => markers.any(body.contains);
  if (statusCode == 402 ||
      ((statusCode == 400 || statusCode == 403 || statusCode == 429) &&
          has(_kQuotaMarkers))) {
    return const AiChatFailure('quota_exhausted');
  }
  if (statusCode == 401 ||
      statusCode == 403 ||
      (statusCode == 400 && has(_kInvalidKeyMarkers))) {
    return const AiChatFailure('unauthorized');
  }
  if ((statusCode == 400 ||
          statusCode == 413 ||
          statusCode == 422 ||
          statusCode == 500) &&
      has(_kContextOverflowMarkers)) {
    return const AiChatFailure(kAiContextOverflowCode);
  }
  if ((statusCode == 400 || statusCode == 422) && has(_kReasoningMarkers)) {
    return AiChatFailure(
      sentReasoning ? kAiReasoningUnsupportedCode : kAiReasoningConflictCode,
    );
  }
  if (statusCode == 429) {
    return AiChatFailure(
      'rate_limited',
      retryAfter: parseRetryAfter(retryAfterHeader, now),
    );
  }
  return AiChatFailure('http_$statusCode');
}
