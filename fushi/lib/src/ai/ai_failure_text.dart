/// AI 调用失败短码 → 界面文案的唯一映射。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/ai/ai_failure_code.dart';

/// 把 `AiChatFailure.message` 的脱敏短码映射成界面文案。
///
/// 短码登记在 [AiFailureCode]，这里对它穷举：新增短码没配文案编译不过，别加 `_`
/// 分支。认不出的码原样返回（刮削运行记录里也可能是异常类型名）。
String aiFailureText(String code) {
  if (code.startsWith(kAiHttpFailurePrefix)) {
    return t.ai_error_http(code: code.substring(kAiHttpFailurePrefix.length));
  }
  final AiFailureCode? known = AiFailureCode.tryParse(code);
  if (known == null) return code;
  return switch (known) {
    AiFailureCode.unauthorized => t.ai_error_unauthorized,
    AiFailureCode.rateLimited => t.ai_error_rate_limited,
    AiFailureCode.quotaExhausted => t.ai_error_quota_exhausted,
    AiFailureCode.networkError => t.ai_error_network,
    AiFailureCode.timeout => t.ai_error_timeout,
    AiFailureCode.cancelled => t.ai_video_acquire_cancelled,
    AiFailureCode.badResponse => t.ai_error_bad_response,
    AiFailureCode.emptyResponse => t.ai_error_empty_response,
    AiFailureCode.outputLimit => t.ai_error_output_limit,
    AiFailureCode.refused => t.ai_error_refused,
    AiFailureCode.endpointError => t.ai_error_endpoint,
    AiFailureCode.providerNotConfigured => t.ai_error_not_configured,
    AiFailureCode.contextOverflow => t.ai_error_context_overflow,
    AiFailureCode.reasoningUnsupported => t.ai_error_reasoning_unsupported,
    AiFailureCode.reasoningConflict => t.ai_error_reasoning_conflict,
    AiFailureCode.unsupportedProtocol => t.ai_error_unsupported_protocol,
    AiFailureCode.handedToAgent => t.ai_error_handed_to_agent,
    AiFailureCode.unexpected => t.ai_error_unexpected,
    AiFailureCode.replyIncomplete => t.video_subtitle_ai_error_reply_incomplete,
    AiFailureCode.relayUnavailable => t.ai_error_relay_unavailable,
    AiFailureCode.relayHostNotPaired => t.ai_error_relay_host_not_paired,
    AiFailureCode.relayHostUnreachable =>
      t.interconnect_host_failure_unreachable,
    AiFailureCode.relayCertificateMismatch =>
      t.interconnect_host_failure_certificate_mismatch,
    AiFailureCode.relayAuthRejected =>
      t.interconnect_host_failure_auth_rejected,
    AiFailureCode.relayHostUnsupported => t.ai_error_relay_host_unsupported,
    AiFailureCode.relayDisabled => t.ai_error_relay_disabled,
    AiFailureCode.relayNoProvider => t.ai_error_relay_no_provider,
    AiFailureCode.relayBadRequest => t.ai_error_relay_bad_request,
    AiFailureCode.relayOperationUnsupported =>
      t.ai_error_relay_operation_unsupported,
  };
}
