/// 服务端的「外部 AI 操作时，用到 AI 的部分由谁做」
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）：决定存在服务端自己的库里，
/// 解析与核对用引擎和 `fushi_cli` 那一份，这里只给存取口、服务端真有的操作，以及不经操作目录
/// 的入口（互联代调、离线命令）怎么过同一道核对。
///
/// 谁算外部 AI：
/// - 拿 `admin_token` 进来的（`fushi_server ctl`、脚本）与本机离线命令 —— 是；
/// - WebUI 的登录会话、互联端口上的配对设备 —— 不是，人在自己的界面里点；
/// - 服务端 AI 助手会话里的工具调用 —— 不是，用户在那里说话就是在用 API；
/// - 启动扫描、定时任务、刮削与下载之后的后续 —— 不是。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_route_ops.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_server/src/admin/admin_ops.dart'
    show buildServerAdminOpCatalog;

/// 决定存在服务端 `preferences` 表的这个键（与 app 同名同形状，各存各的、不同步）。
const String kServerAiAgentRoutesPref = 'ai_agent_routes';

/// 命令行做的选择在 `ai_agent_actions` 里的会话 id（与 app 相同）。
const String _kCliSessionId = 'cli';

const AiFeatureAgentPath _notOnServer = AiFeatureAgentPath.unavailable(
  '服务端没有这个功能',
);

/// 每个功能在服务端交给外部 AI 时怎么做。**不写默认分支**：新增功能必须在这里选一种。
/// 只写服务端真有的操作（`server_ai_route_test.dart` 按操作目录核对）。
AiFeatureAgentPath serverAiFeatureAgentPathOf(AiFeature feature) =>
    switch (feature) {
      AiFeature.videoIdentify => const AiFeatureAgentPath.ops(
        <String>['server.scrape.pending'],
        note:
            '再用命令 fushi_server ctl scrape search 查候选、'
            'fushi_server ctl scrape identify 写回',
      ),
      AiFeature.acquire => const AiFeatureAgentPath.ops(<String>[
        'server.download.add',
      ], note: '先用命令 fushi_server discover search 找资源（离线命令，要先停掉 serve）'),
      AiFeature.videoSearch => const AiFeatureAgentPath.unavailable(
        '服务端没有逐条挑选字幕的操作；停掉 serve 后可用 fushi_server subs search / '
        'subs download',
      ),
      AiFeature.subtitleProofread => const AiFeatureAgentPath.unavailable(
        '服务端没有读写字幕稿的操作；会照常出不校对的字幕文件，外部 AI 只能直接改那个文件',
      ),
      AiFeature.mangaOcr => const AiFeatureAgentPath.unavailable(
        '服务端没有读写漫画识别文字的操作；会照常出本机识别的结果',
      ),
      AiFeature.libraryOrganize => const AiFeatureAgentPath.unavailable(
        '服务端没有整理库的操作；扫描后的自动整理按配置照旧',
      ),
      AiFeature.agent => const AiFeatureAgentPath.unavailable(
        '外部 AI 自己就是助手，直接调用要用的操作即可；用户明说要服务端的助手时选 api',
      ),
      AiFeature.galgameTextProcess ||
      AiFeature.dictStyle ||
      AiFeature.lapisStyle ||
      AiFeature.srsTemplate ||
      AiFeature.srsNoteField ||
      AiFeature.customTheme ||
      AiFeature.audiobookCast ||
      AiFeature.mangaAudio ||
      AiFeature.collectionOrder ||
      AiFeature.cloudTranscription ||
      AiFeature.mediaLinks ||
      AiFeature.musicVisualizerTheme => _notOnServer,
    };

/// 服务端操作目录里全部操作的 id：交给外部 AI 的写回只写这里有的。目录怎么组只在
/// [buildServerAdminOpCatalog] 写一次；这里只要声明，依赖全给空。
final Set<String> _serverOpIds = <String>{
  for (final FushiOp op in buildServerAdminOpCatalog(
    () => throw StateError('只取声明'),
    downloads: () => null,
    jobs: () => null,
    dictionaries: () => null,
    database: () => throw StateError('只取声明'),
    srs: () => null,
    subscriptions: () => null,
  ).ops)
    op.id,
  for (final OpSpec spec in const <OpSpec>[
    ServerAiRouteOps.list,
    ServerAiRouteOps.set,
    ServerAiRouteOps.clear,
    ServerAiRouteOps.pending,
    ServerAiRouteOps.pendingDone,
  ])
    spec.id,
};

Set<String> serverOpIds() => _serverOpIds;

class ServerAiRoute {
  ServerAiRoute({
    required this.prefs,
    required this.db,
    required this.provider,
    DateTime Function() clock = DateTime.now,
  }) : _clock = clock;

  final PrefStore prefs;
  final FushiDatabase db;

  /// 配置 `ai:` 段那一家；null = 没配或没配全（现取，WebUI 改完即生效）。
  final AiProviderConfig? Function() provider;
  final DateTime Function() _clock;

  late final AiAgentRouteHost host = AiAgentRouteHost(
    read: () => AiAgentRoutes.fromJson(
      prefs.prefOrNull<String>(kServerAiAgentRoutesPref),
    ),
    write: (AiAgentRoutes routes) =>
        prefs.setPref(kServerAiAgentRoutesPref, routes.toJson()),
    // 无头服务端没有用户能点的界面：长期用 API 照命令行给的记（`ai route-set api` 是配好服务
    // 端脚本的正常一步），差异登记在 docs/agent/server-parity-gaps.md。
    confirmApi: null,
    providerOf: (AiFeature _) => provider(),
    // [admit] 已经把「本来就发不出请求」的放过去了，走到核对的都要有结论。
    isAiEnabled: () => true,
    pathOf: serverAiFeatureAgentPathOf,
    ops: serverOpIds,
    onChoice: (AiRouteChoice choice, AiRouteSaved saved) => recordAiRouteChoice(
      db,
      choice,
      saved,
      sessionId: _kCliSessionId,
      mount: AiRouteOpMount.server,
      clock: _clock,
    ),
  );

  /// `server.settings.ai.route.*`。
  List<FushiOp> ops() =>
      buildAiRouteOpsFor(host: host, mount: AiRouteOpMount.server);

  /// 核对一次外部 AI 的调用，返回执行它用的上下文；没决定、或主要工作交给了外部 AI 时抛
  /// [CtlFailure]（422，`ai_route_required` / `ai_route_agent`）。
  ///
  /// 服务端没配提供商、调用没带选择、也没记住要交给外部 AI 的：这次发不出请求，不问，照旧走
  /// 「没有提供商」的那条路。
  Future<AiCallContext> admit(
    CtlCall call, {
    required String op,
    required List<OpAiUse> uses,
    Map<String, AiRoute> inherited = const <String, AiRoute>{},
  }) async {
    final bool silent =
        provider() == null &&
        call.body[kAiRouteParam.name] == null &&
        call.query[kAiRouteParam.name] == null &&
        uses.every(
          (OpAiUse use) =>
              (inherited[use.feature] ?? host.resolve(use.feature)) !=
              AiRoute.agent,
        );
    return AiCallContext(
      origin: call.origin,
      op: op,
      routes: silent || uses.isEmpty
          ? inherited
          : await OpAiGate(op: op, uses: uses).resolve(
              call,
              origin: call.origin,
              host: host,
              inherited: inherited,
            ),
      host: host,
    );
  }
}
