/// `ctl --interconnect`：绕过 `fushi_server`，以 host 口令直连一台互联 host。那一面给配对设备用，
/// 对端分不出是设备还是外部 AI，也没有地方存外部 AI 的决定，所以发请求之前在这边核对：会用到 AI
/// 的请求每次都要带 `--ai-route`，选外部 AI 的不发出去。
library;

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show kVideoSubtitleJobKind;
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/host_ai_endpoints.dart';

class InterconnectAiGate implements CtlTransport {
  InterconnectAiGate(this.client);

  final AdminClient client;

  /// 经这里提交的任务：提交时已经核对过，启动不再问。
  final Set<String> _submitted = <String>{};

  static const AiFeatureAgentPath _path = AiFeatureAgentPath.unavailable(
    '直连互联时没有写回操作，也没法让主机跳过 AI；字幕任务可以加 --no-ai',
  );

  static final AiAgentRouteHost _host = AiAgentRouteHost(
    read: () => const AiAgentRoutes(),
    write: (AiAgentRoutes _) async {},
    confirmApi: null,
    // 用哪家由对端决定，这边不知道。
    providerOf: (AiFeature _) => null,
    isAiEnabled: () => true,
    pathOf: (AiFeature _) => _path,
    ops: () => const <String>{},
  );

  @override
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final ({HostAiEndpoint endpoint, String? id})? hit = HostAiEndpoint.match(
      method,
      path,
    );
    if (hit == null) return client.call(method, path, query: query, body: body);
    final Map<String, Object?> given = body ?? const <String, Object?>{};
    final Object? scope = given[kAiRouteScopeParam.name];
    if (scope != null && scope != AiRouteScope.once.name) {
      throw CtlUsageError(
        tr(
          '直连互联时没有地方记住选择：--$kAiRouteScopeOption 只能是 once',
          'A direct interconnect connection cannot remember the choice: --$kAiRouteScopeOption must be once',
        ),
      );
    }
    await _admit(hit.endpoint, method, path, given, id: hit.id);
    final Map<String, Object?> clean = withoutAiRouteParams(given);
    final Object? reply = await client.call(
      method,
      path,
      query: query,
      body: body == null ? null : clean,
    );
    if (hit.endpoint == HostAiEndpoint.jobCreate && reply is Map) {
      _submitted.add('${reply['jobId']}');
    }
    return reply;
  }

  /// 别处提交的任务：对端的任务视图只有种类、没有「要不要校对」，视频字幕任务一律按会用到算。
  Future<List<OpAiUse>> _usesOfStart(String path, String? id) async {
    if (_submitted.contains(id)) return const <OpAiUse>[];
    final Object? job = await client.get(
      path.substring(0, path.length - '/start'.length),
    );
    return job is Map && job['kind'] == kVideoSubtitleJobKind
        ? HostAiEndpoint.jobStart.uses
        : const <OpAiUse>[];
  }

  Future<void> _admit(
    HostAiEndpoint endpoint,
    String method,
    String path,
    Map<String, Object?> body, {
    required String? id,
  }) async {
    final List<OpAiUse> uses = <OpAiUse>[
      for (final OpAiUse use
          in endpoint == HostAiEndpoint.jobStart
              ? await _usesOfStart(path, id)
              : endpoint.usesFor(body))
        // 对端跳不过 AI：选外部 AI 就等于不能执行。
        OpAiUse.primary(use.feature),
    ];
    if (uses.isEmpty) return;
    try {
      await OpAiGate(op: endpoint.op, uses: uses).resolve(
        CtlCall(
          method: method,
          path: path,
          params: const <String, String>{},
          query: const <String, String>{},
          body: body,
          origin: CtlCallOrigin.cli,
        ),
        origin: CtlCallOrigin.cli,
        host: _host,
      );
    } on CtlFailure catch (failure) {
      throw AdminApiException(
        failure.status,
        failure.message ?? failure.code,
        code: failure.code,
        body: <String, Object?>{
          'error': failure.message,
          'reason': failure.code,
          'details': failure.details,
        },
      );
    }
  }

  @override
  void close() => client.close();
}
