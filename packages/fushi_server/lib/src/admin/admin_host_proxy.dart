/// `/api/admin/host/<rest>` 代调里会用到 AI 的那几条：转发之前核对由谁做，转发之后把交给
/// 外部 AI 判断的项并进回包。其余请求原样转发。
library;

import 'dart:collection';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show kVideoSubtitleJobKind;
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/host_ai_endpoints.dart';
import 'package:fushi_server/src/server_ai_route.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 记住多少个任务 / 会话的选择；再多就丢最早的（丢了只是下一步要重新带上选择）。
const int _kRemembered = 256;

class AdminHostAiGate {
  AdminHostAiGate({
    required this.route,
    required HostJobManager? Function() jobs,
  }) : _jobs = jobs;

  final ServerAiRoute route;
  final HostJobManager? Function() _jobs;

  /// 任务 / 会话建立时的那次调用：选择「只这一次」管到它结束，之后的启动、对话不再问一遍；
  /// 交给外部 AI 判断的项查状态时接着给。
  final LinkedHashMap<String, AiCallContext> _chosen =
      LinkedHashMap<String, AiCallContext>();

  /// 最近一次对这个任务 / 会话的动作自己的上下文：它在后台走到没声明的 AI 功能，记在这里。
  final LinkedHashMap<String, AiCallContext> _latest =
      LinkedHashMap<String, AiCallContext>();

  /// 任务还查得到状态，它交给外部 AI 的项就还能续读、还能被写回答掉。
  final AiPendingShelf _pending = AiPendingShelf(capacity: _kRemembered);

  /// [admin] 是 `/api/admin/host/...` 的原路径，[forward] 把请求交给互联 host。
  Future<shelf.Response> handle(
    shelf.Request request, {
    required String admin,
    required CtlCallOrigin origin,
    required Future<shelf.Response> Function(shelf.Request request) forward,
  }) async {
    if (!origin.isExternalAi) return forward(request);
    final ({HostAiEndpoint endpoint, String? id})? hit = HostAiEndpoint.match(
      request.method,
      admin,
    );
    if (hit == null) {
      return _forwardOther(request, admin, forward);
    }
    final String text = await request.readAsString();
    final Map<String, Object?>? body = decodeHostAiBody(text);
    if (body == null) return forward(request.change(body: text));

    final HostAiEndpoint endpoint = hit.endpoint;
    final String? id = hit.id;
    final Map<String, AiRoute> inherited =
        _chosen['${_kindOf(endpoint)}/$id']?.routes ??
        const <String, AiRoute>{};
    final AiCallContext context;
    try {
      context = await route.admit(
        CtlCall(
          method: request.method,
          path: admin,
          params: const <String, String>{},
          query: request.requestedUri.queryParameters,
          body: body,
          origin: origin,
        ),
        op: endpoint.op,
        uses: <OpAiUse>[
          for (final OpAiUse use in endpoint.usesFor(
            body,
            jobParams: endpoint == HostAiEndpoint.jobStart
                ? _videoSubtitleJob(id)?.params
                : null,
          ))
            // 从这里开的会话知道是哪项功能；别处开的不知道，两项都要有结论。
            if (endpoint != HostAiEndpoint.assistantAct ||
                inherited.isEmpty ||
                inherited.containsKey(use.feature))
              use,
        ],
        inherited: inherited,
      );
    } on CtlFailure catch (failure) {
      return adminResponse(adminFailureReply(failure));
    }

    final Map<String, Object?> clean = withoutAiRouteParams(body);
    final shelf.Request next = request.change(
      body: text.trim().isEmpty ? text : jsonEncode(clean),
    );
    if (endpoint == HostAiEndpoint.relayChat) {
      // 选择已经定了；代发不绑功能，在外部 AI 的上下文里会被当成漏声明拦下。应答是带心跳的流，
      // 原样交出去。
      return AiCallContext.detached(() => forward(next));
    }
    final shelf.Request readable = _uncompressed(next);
    final shelf.Response response;
    try {
      response = await context.runGuarded(
        () => forward(readable),
        writes: true,
      );
    } on AiRouteUndeclaredFailure catch (failure) {
      return adminResponse(adminFailureReply(await _readable(failure)));
    }
    if (response.statusCode >= 300) return response;
    return _rewrite(response, (Map<String, Object?> reply) {
      final String? made = switch (endpoint) {
        HostAiEndpoint.jobCreate => reply['jobId'] as String?,
        HostAiEndpoint.assistantOpen => reply['id'] as String?,
        _ => id,
      };
      if (made == null) return _withPending(reply, context);
      final String key = '${_kindOf(endpoint)}/$made';
      // 同一个任务的提交与启动共用提交那次的待判断项；启动时改了选择的从头算。
      final AiCallContext? submitted = _isJob(endpoint) ? _chosen[key] : null;
      final AiCallContext kept =
          submitted != null && _sameRoutes(submitted, context)
          ? submitted
          : context;
      if (_isJob(endpoint) && kept.pending.isEmpty && _proofreadsItself(kept)) {
        kept.handOver(
          subtitleProofreadPending(<String, Object?>{'jobId': made}),
        );
      }
      if (_isJob(endpoint) && !kept.pending.isEmpty) {
        _pending.keep(kept.pending);
      }
      if (context.routes.isNotEmpty) _put(_chosen, key, kept);
      _put(_latest, key, context);
      return _withPending(reply, kept);
    });
  }

  static Map<String, Object?> _withPending(
    Map<String, Object?> reply,
    AiCallContext context,
  ) => withAiPending(reply, context.pending)! as Map<String, Object?>;

  /// 接口自己的回包是 HTTP 响应：读成 JSON 再放进错误里。
  static Future<AiRouteUndeclaredFailure> _readable(
    AiRouteUndeclaredFailure failure,
  ) async {
    final Object? result = failure.result;
    if (result is! shelf.Response) return failure;
    final String text = await result.readAsString();
    return AiRouteUndeclaredFailure(
      failure.cause,
      mayHaveWritten: result.statusCode < 300,
      returned: true,
      result: decodeHostAiBody(text) ?? text,
      sensitiveResult: failure.sensitiveResult,
    );
  }

  /// 这个任务的字幕校对交给了外部 AI。
  static bool _proofreadsItself(AiCallContext context) =>
      context.routes['subtitleProofread'] == AiRoute.agent;

  static bool _sameRoutes(AiCallContext a, AiCallContext b) =>
      a.routes.length == b.routes.length &&
      a.routes.entries.every(
        (MapEntry<String, AiRoute> e) => b.routes[e.key] == e.value,
      );

  static bool _isJob(HostAiEndpoint endpoint) =>
      endpoint == HostAiEndpoint.jobCreate ||
      endpoint == HostAiEndpoint.jobStart;

  static String _kindOf(HostAiEndpoint endpoint) => _isJob(endpoint)
      ? 'job'
      : endpoint == HostAiEndpoint.backfill
      ? 'video'
      : 'session';

  static void _put(
    LinkedHashMap<String, AiCallContext> table,
    String key,
    AiCallContext context,
  ) {
    if (key.startsWith('video/')) return;
    table.remove(key);
    table[key] = context;
    if (table.length > _kRemembered) table.remove(table.keys.first);
  }

  HostJobRecord? _videoSubtitleJob(String? id) {
    final HostJobManager? jobs = _jobs();
    if (jobs == null || id == null) return null;
    try {
      final HostJobRecord job = jobs.get(id);
      return job.kind == kVideoSubtitleJobKind ? job : null;
    } on HostJobNotFound {
      return null;
    }
  }

  /// 查任务 / 会话的状态：校对交给了外部 AI 的任务一样带着待判断项；它在后台走到了没声明的
  /// AI 功能（那时提交的请求早已返回），在这里报出来。
  Future<shelf.Response> _forwardOther(
    shelf.Request request,
    String admin,
    Future<shelf.Response> Function(shelf.Request request) forward,
  ) async {
    String? key;
    for (final (String root, String kind) in const <(String, String)>[
      ('$kAdminHostProxyRoot/jobs/', 'job'),
      ('$kAdminHostProxyRoot/assistant/sessions/', 'session'),
    ]) {
      if (admin.startsWith(root)) {
        key = '$kind/${admin.substring(root.length)}';
      }
    }
    final AiPendingLog? pending = _chosen[key]?.pending;
    final AiRouteUndeclaredException? violation = _latest[key]?.violation;
    if (request.method.toUpperCase() != 'GET' ||
        ((pending?.isEmpty ?? true) && violation == null)) {
      return forward(request);
    }
    final shelf.Response response = await forward(_uncompressed(request));
    if (response.statusCode != 200) return response;
    return _rewrite(
      response,
      (Map<String, Object?> reply) => <String, Object?>{
        ...reply,
        if (pending != null && !pending.isEmpty) ...pending.page(),
        if (violation case final AiRouteUndeclaredException cause)
          'aiRouteError': AiRouteUndeclaredFailure(
            cause,
            mayHaveWritten: true,
          ).toJson(),
      },
    );
  }

  /// 回包要在这里读改的请求：互联 host 按 Accept-Encoding 压缩，压过的读不了。
  static shelf.Request _uncompressed(shelf.Request request) =>
      request.change(headers: const <String, Object?>{'accept-encoding': null});

  /// 回包不是 JSON 对象的原样放过。
  Future<shelf.Response> _rewrite(
    shelf.Response response,
    Map<String, Object?> Function(Map<String, Object?> reply) edit,
  ) async {
    final String text = await response.readAsString();
    final Map<String, Object?>? reply = text.trim().isEmpty
        ? null
        : decodeHostAiBody(text);
    return response.change(
      body: reply == null ? text : jsonEncode(edit(reply)),
    );
  }
}

/// 字幕交给外部 AI 校对时的待判断项。服务端没有写回字幕稿的操作，`writeBack` 如实为空。
AiPendingItem subtitleProofreadPending(Map<String, Object?> subject) =>
    AiPendingItem(
      feature: 'subtitleProofread',
      question:
          'Proofread the recognized subtitles: fix misheard words, names and '
          'punctuation against the work they belong to. The server has no '
          'operation to write a transcript back; edit the subtitle file '
          'directly if you can reach it.',
      input: <String, Object?>{'subject': subject},
      writeBack: const <Map<String, Object?>>[],
    );
