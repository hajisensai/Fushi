/// 互联接口里会让 host 发 AI 请求的端点：一张表，admin 代调（`/api/admin/host/*`）的核对、
/// `ctl` 命令的选项、`ctl --interconnect` 直连前的核对都从它派生。
///
/// 这些接口给配对设备用，声明上不带 AI 选择；经代调进来的外部 AI 在转发之前先过这张表。表外的
/// 接口不会发 AI 请求；真发了，`AiChatClient` 的出口核对会拦下并点名。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show VideoSubtitleJobParams, kVideoSubtitleJobKind;

/// admin 代调的路径前缀。
const String kAdminHostProxyRoot = '/api/admin/host';

const String kHostAiBackfill =
    'POST $kAdminHostProxyRoot/library/videos/:id/subtitle/backfill';
const String kHostAiJobCreate = 'POST $kAdminHostProxyRoot/jobs';
const String kHostAiJobStart = 'POST $kAdminHostProxyRoot/jobs/:id/start';
const String kHostAiAssistantOpen =
    'POST $kAdminHostProxyRoot/assistant/sessions';
const String kHostAiAssistantAct =
    'POST $kAdminHostProxyRoot/assistant/sessions/:id/actions';
const String kHostAiRelayChat = 'POST $kAdminHostProxyRoot/ai/relay/chat';

const OpAiUse _agent = OpAiUse.primary('agent');
const OpAiUse _acquire = OpAiUse.primary('videoAcquire');

enum HostAiEndpoint {
  /// 补字幕：下载前由 AI 给候选排序，排不了按本地顺序。
  backfill(kHostAiBackfill, 'host.video.subtitle.backfill', <OpAiUse>[
    OpAiUse.assist('videoSearch'),
  ]),

  /// 提交任务。只有带校对的视频字幕任务用 AI。上传之前就问，免得传完才被拒。
  jobCreate(kHostAiJobCreate, 'host.job.create', <OpAiUse>[
    OpAiUse.assist('subtitleProofread'),
  ]),
  jobStart(kHostAiJobStart, 'host.job.start', <OpAiUse>[
    OpAiUse.assist('subtitleProofread'),
  ]),
  assistantOpen(kHostAiAssistantOpen, 'host.assistant.open', <OpAiUse>[
    _agent,
    _acquire,
  ]),
  assistantAct(kHostAiAssistantAct, 'host.assistant.act', <OpAiUse>[
    _agent,
    _acquire,
  ]),

  /// 替调用方向提供商发一次请求。请求体不说是哪项功能，按「AI 助手」算。
  relayChat(kHostAiRelayChat, 'host.ai.relay', <OpAiUse>[_agent]);

  const HostAiEndpoint(this.endpoint, this.op, this.uses);

  /// `METHOD 路径模式`（[CtlCommandSpec.aiEndpoints] 的写法）。
  final String endpoint;

  /// 错误里报的名字（这些接口不在操作目录里）。
  final String op;

  /// 这条接口可能用到的全部功能；这次请求真用到哪些见 [usesFor]。
  final List<OpAiUse> uses;

  static final Map<HostAiEndpoint, CtlRoute> _routes =
      <HostAiEndpoint, CtlRoute>{
        for (final HostAiEndpoint e in values)
          e: CtlRoute(
            e.endpoint.split(' ').first,
            e.endpoint.split(' ').last,
            (CtlCall _) async => null,
          ),
      };

  /// [path] 是 `/api/admin/host/...` 形式。
  static ({HostAiEndpoint endpoint, String? id})? match(
    String method,
    String path,
  ) {
    for (final HostAiEndpoint e in values) {
      final CtlRoute route = _routes[e]!;
      if (route.method != method.toUpperCase()) continue;
      final Map<String, String>? params;
      try {
        params = route.match(path);
        // 坏的百分号转义：交给原来的接口去报。
      } on ArgumentError {
        continue;
      } on FormatException {
        continue;
      }
      if (params != null) return (endpoint: e, id: params['id']);
    }
    return null;
  }

  /// 这次请求真会用到的 AI 功能。[jobParams] 是 [jobStart] 要启动的那个视频字幕任务的参数
  /// （不是这类任务 / 查不到 = null）。
  List<OpAiUse> usesFor(
    Map<String, Object?> body, {
    Map<String, Object?>? jobParams,
  }) => switch (this) {
    backfill || assistantAct || relayChat => uses,
    jobCreate =>
      body['kind'] == kVideoSubtitleJobKind && _proofreads(body['params'])
          ? uses
          : const <OpAiUse>[],
    jobStart => _proofreads(jobParams) ? uses : const <OpAiUse>[],
    assistantOpen => switch (body['feature']) {
      'agent' => const <OpAiUse>[_agent],
      'videoAcquire' => const <OpAiUse>[_acquire],
      // 不认识的功能名由接口自己拒绝。
      _ => const <OpAiUse>[],
    },
  };

  static bool _proofreads(Object? params) {
    if (params is! Map) return false;
    try {
      return VideoSubtitleJobParams.parse(
        params.cast<String, Object?>(),
      ).proofread;
    } on FormatException {
      // 参数本身不对：交给接口去报。
      return false;
    }
  }
}

/// 请求体解成 JSON 对象；空的是 `{}`，不是对象返回 null（交给接口去报）。
Map<String, Object?>? decodeHostAiBody(String text) {
  if (text.trim().isEmpty) return <String, Object?>{};
  try {
    final Object? decoded = jsonDecode(text);
    return decoded is Map ? decoded.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

/// 去掉 `aiRoute` / `aiRouteScope`：互联接口不认它们，任务参数还会原样落盘。
Map<String, Object?> withoutAiRouteParams(Map<String, Object?> body) =>
    <String, Object?>{
      for (final MapEntry<String, Object?> e in body.entries)
        if (!kAiRouteParams.any((OpParam p) => p.name == e.key)) e.key: e.value,
    };
