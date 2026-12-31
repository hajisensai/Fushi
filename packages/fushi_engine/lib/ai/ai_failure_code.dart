/// AI 调用失败短码的唯一登记表。
///
/// 短码是 [AiChatFailure.message] 的取值，也是 `/api/ai/*` 的 wire 值和落库的失败
/// 原因，取值冻结。新增一个短码 = 在这里加一项：
/// - [AiFailureCode.stopsBatch] 必填，不写编译不过；
/// - 界面文案 `aiFailureText`（`fushi/lib/src/ai/ai_failure_text.dart`）对本枚举穷举
///   switch，没配文案编译不过；
/// - 抛了没登记的短码由 `test/ai/ai_failure_code_registry_test.dart` 判红。
///
/// 只有 `http_<状态码>`（[kAiHttpFailurePrefix]）不在表里：它带参数，文案统一，
/// 从不停批。
library;

import 'package:fushi_engine/ai/ai_agent_route.dart' show kAiHandedToAgentCode;
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart'
    show kSubtitleAiReplyIncomplete;

/// 其余 ≥400 应答的短码前缀，后面接状态码。
const String kAiHttpFailurePrefix = 'http_';

/// 见文件头。
enum AiFailureCode {
  unauthorized('unauthorized', stopsBatch: true),
  rateLimited('rate_limited', stopsBatch: false),
  quotaExhausted('quota_exhausted', stopsBatch: true),
  networkError('network_error', stopsBatch: false),
  timeout(kAiTimeoutCode, stopsBatch: false),
  cancelled(kAiCancelledCode, stopsBatch: false),
  badResponse('bad_response', stopsBatch: false),
  emptyResponse('empty_response', stopsBatch: false),
  outputLimit(kAiOutputLimitCode, stopsBatch: false),
  refused(kAiRefusalCode, stopsBatch: false),
  endpointError(kAiEndpointErrorCode, stopsBatch: true),
  providerNotConfigured('provider_not_configured', stopsBatch: true),
  contextOverflow(kAiContextOverflowCode, stopsBatch: false),
  reasoningUnsupported(kAiReasoningUnsupportedCode, stopsBatch: true),
  reasoningConflict(kAiReasoningConflictCode, stopsBatch: true),
  unsupportedProtocol(kAiTranscriptionUnsupportedProtocol, stopsBatch: true),

  /// 这一问交给了外部 AI，没发请求：不是故障，按没有 AI 走规则。
  handedToAgent(kAiHandedToAgentCode, stopsBatch: false),

  /// 本机一侧没预料到的失败（回复解析 / 落盘抛异常），原因已进错误日志。
  unexpected('unexpected', stopsBatch: false),

  /// 逐行问答反复收不到合格回复（字幕 / 转录校对）。
  replyIncomplete(kSubtitleAiReplyIncomplete, stopsBatch: false),

  // 「互联主机」提供商。
  relayUnavailable(kAiRelayUnavailable, stopsBatch: true),
  relayHostNotPaired(kAiRelayHostNotPaired, stopsBatch: true),
  relayHostUnreachable(kAiRelayHostUnreachable, stopsBatch: false),
  relayCertificateMismatch(kAiRelayCertificateMismatch, stopsBatch: true),
  relayAuthRejected(kAiRelayAuthRejected, stopsBatch: true),
  relayHostUnsupported(kAiRelayHostUnsupported, stopsBatch: true),
  relayDisabled(kAiRelayDisabled, stopsBatch: true),
  relayNoProvider(kAiRelayNoProvider, stopsBatch: true),
  relayBadRequest(kAiRelayBadRequest, stopsBatch: false),
  relayOperationUnsupported(kAiRelayOperationUnsupported, stopsBatch: false);

  const AiFailureCode(this.code, {required this.stopsBatch});

  /// 短码原文（wire / 落库取值）。
  final String code;

  /// 这家提供商眼下根本用不了，批量任务该停掉后续所有 AI 调用
  /// （判据见 [aiFailureStopsBatch]）。
  final bool stopsBatch;

  static final Map<String, AiFailureCode> _byCode = <String, AiFailureCode>{
    for (final AiFailureCode value in values) value.code: value,
  };

  /// 认不出（`http_*`、更新版本主机发来的新码、异常类型名）为 null。
  static AiFailureCode? tryParse(String code) => _byCode[code];
}
