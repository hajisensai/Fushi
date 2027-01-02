import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi/src/restricted/downloads_ops_feature.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_action_confirmation.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart' show AiAgentRouteHost;
import 'package:fushi_engine/media/source_library/source_dismissal_ops.dart';
import 'package:fushi_core/fushi_core.dart'
    show AiAgentActionsCompanion, FushiDatabase;

import 'package:fushi/src/restricted/music_plugin_ops_feature.dart';
import 'package:fushi/src/ai/agent/ai_agent_toolbox.dart'
    show redactAiAgentArgs;

import 'package:fushi/src/ops/ctl_ai_agent_routes.dart';
import 'package:fushi/src/ops/ctl_ai_download_routes.dart';
import 'package:fushi/src/ops/ctl_ai_route_routes.dart';
import 'package:fushi/src/ops/ctl_anki_card_routes.dart';
import 'package:fushi/src/ops/ctl_audiobook_export_routes.dart';
import 'package:fushi/src/ops/ctl_audiobook_package_routes.dart';
import 'package:fushi/src/ops/ctl_book_metadata_routes.dart';
import 'package:fushi/src/ops/ctl_data_routes.dart';
import 'package:fushi/src/ops/ctl_dictionary_routes.dart';
import 'package:fushi/src/ops/ctl_disc_routes.dart';
import 'package:fushi/src/ops/ctl_feedback_routes.dart';
import 'package:fushi/src/ops/ctl_game_hook_code_routes.dart';
import 'package:fushi/src/ops/ctl_game_routes.dart';
import 'package:fushi/src/ops/ctl_leaderboard_routes.dart';
import 'package:fushi/src/ops/ctl_library_archive_routes.dart';
import 'package:fushi/src/ops/ctl_library_routes.dart';
import 'package:fushi/src/ops/ctl_manga_annotation_routes.dart';
import 'package:fushi/src/ops/ctl_manga_ocr_text_routes.dart';
import 'package:fushi/src/ops/ctl_media_links_routes.dart';
import 'package:fushi/src/ops/ctl_music_import_routes.dart';
import 'package:fushi/src/ops/ctl_music_lyrics_routes.dart';
import 'package:fushi/src/ops/ctl_music_lyrics_theme_routes.dart';
import 'package:fushi/src/ops/ctl_music_playlist_routes.dart';
import 'package:fushi/src/ops/ctl_music_routes.dart';
import 'package:fushi/src/ops/ctl_music_visualizer_routes.dart';
import 'package:fushi/src/ops/ctl_page_backdrop_routes.dart';
import 'package:fushi/src/ops/ctl_playback_routes.dart';
import 'package:fushi/src/ops/ctl_profile_combo_routes.dart';
import 'package:fushi/src/ops/ctl_remote_book_routes.dart';
import 'package:fushi/src/ops/ctl_remote_debug_routes.dart';
import 'package:fushi/src/ops/ctl_settings_routes.dart';
import 'package:fushi/src/ops/ctl_srs_layout_routes.dart';
import 'package:fushi/src/ops/ctl_srs_mined_import_routes.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/ctl_tts_routes.dart';
import 'package:fushi/src/ops/ctl_tts_studio_routes.dart';
import 'package:fushi/src/ops/ctl_url_import_routes.dart';
import 'package:fushi/src/ops/ctl_video_cover_routes.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_choice_routes.dart';
import 'package:fushi/src/ops/ctl_video_iptv_routes.dart';
import 'package:fushi/src/ops/ctl_video_routes.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_transcript_routes.dart';
import 'package:fushi/src/ops/ctl_voice_pack_routes.dart';
import 'package:fushi/src/ops/ctl_web_feeds_routes.dart';
import 'package:fushi/src/ops/ctl_web_routes.dart';
import 'package:fushi/src/ops/ctl_web_search_routes.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/restricted/online_ops_feature.dart';
import 'package:fushi/src/restricted/video_discovery_ops_feature.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart' show srsCtlMapClosedStore;

/// 全部按域注册的路由，外加操作目录的通用面（`/api/admin/ops*`，`fushi_cli op`）。
///
/// 目录**当场**组装：旧路径的描述在这里就挂到手写路由上，路由的可用性门随之接好
/// （[CtlRoute.bindAvailability]）。不能等「第一次有人访问 /api/admin/ops*」——那样
/// HTTP 直连一条带可用性的旧路由有没有门取决于调用顺序。描述与路由的构造都只收
/// 闭包，不读 AppModel 的状态。
List<CtlRoute> buildOpRoutes(OpContext context) {
  final List<CtlRoute> domain = buildDomainOpRoutes(context);
  final OpInvoker invoker = OpInvoker(buildAppOpCatalog(context, domain));
  return <CtlRoute>[
    ...domain,
    ...buildOpCatalogRoutes(
      () => invoker,
      recordUndo: (FushiOp op, Map<String, Object?> args, OpUndoRecord undo) =>
          recordCliOpUndo(context.appModel.database, op, args, undo),
    ),
  ];
}

/// 用户经 `/api/admin/ops/call`（`fushi_cli`）执行的可撤销操作记进的「会话」id：与 AI 助手的
/// 操作记录同一张表（`ai_agent_actions`），操作记录页 / `fushi_cli ai undo <id>` 照样能撤销。
const String kCliOpSessionId = 'cli';

/// 把一次 CLI 发起的可撤销操作记进操作记录，返回记录 id。
Future<int> recordCliOpUndo(
  FushiDatabase db,
  FushiOp op,
  Map<String, Object?> args,
  OpUndoRecord undo, {
  DateTime Function() clock = DateTime.now,
}) => db.insertAiAgentAction(
  AiAgentActionsCompanion.insert(
    sessionId: kCliOpSessionId,
    opId: op.id,
    argsJson: jsonEncode(redactAiAgentArgs(args)),
    risk: op.risk.name,
    // 命令行那头是人还是外部 AI 程序分不出：只有执行途中 app 弹过确认、用户点了的才算。
    confirmation:
        (undo.userConfirmed
                ? AiActionConfirmation.user
                : AiActionConfirmation.auto)
            .dbValue,
    resultCode: 'ok',
    undoPayloadJson: Value<String?>(jsonEncode(undo.storagePayload)),
    beforeText: Value<String?>(undo.before),
    afterText: Value<String?>(undo.after),
    createdAt: clock().millisecondsSinceEpoch,
  ),
);

/// 进程内调用器（五个平台的 AI 助手用）：同一批路由 + 只在进程内有的操作 [extra]。
OpInvoker buildInProcessOpInvoker(
  OpContext context, {
  Iterable<FushiOp> extra = const <FushiOp>[],
}) {
  final List<FushiOp> inProcess = extra.toList(growable: false);
  final List<CtlRoute> domain = buildDomainOpRoutes(context);
  final OpAiRouteHost aiRoutes = aiAgentRouteHostOf(
    context,
    () => domain.followedBy(_routesOf(inProcess)),
  );
  for (final FushiOp op in inProcess) {
    op.route.bindFailureTranslator(translateStorageFailure);
    op.route.bindAiRouteHost(aiRoutes);
  }
  return OpInvoker(
    buildAppOpCatalog(context, domain, extra: inProcess),
    ready: () => context.appModel.isInitialised,
  );
}

/// 全部按域注册的控制通道路由。每个域只改自己的 `ctl_<域>_routes.dart`。
///
/// 已迁到 [OpSpec] 的域给的是 [FushiOp]（声明 + 实现），路由由它派生（[FushiOp.route]），
/// 目录组装时直接从路由上取操作；还在旧路径上的域给手写 [CtlRoute]。位置保持原顺序
/// （路由按顺序匹配）。
List<CtlRoute> buildDomainOpRoutes(OpContext context) {
  final OpDescribeKit kit = OpDescribeKit(context);
  late final List<CtlRoute> routes;
  final AiAgentRouteHost aiRoutes = aiAgentRouteHostOf(context, () => routes);
  routes = <CtlRoute>[
    ...buildLibraryCtlRoutes(context),
    ..._routesOf(buildLibraryArchiveOps(context)),
    ..._routesOf(
      buildLibraryRemovedOps(
        LibraryRemovedOpMount.app,
        database: () => context.appModel.database,
        writeGate: context.gates.writes,
      ),
    ),
    ...buildDictionaryCtlRoutes(context),
    ..._routesOf(buildDictionaryBrowseOps(context)),
    ..._routesOf(buildAnkiCardOps(context)),
    ...buildSettingsCtlRoutes(context),
    ..._routesOf(
      buildAiRouteOps(aiRoutes, database: () => context.appModel.database),
    ),
    ..._routesOf(buildProfileComboOps(context)),
    ..._routesOf(buildMusicPlaylistOps(context)),
    ..._routesOf(buildMusicLyricsOps(context)),
    ..._routesOf(buildMusicVisualizerOps(context)),
    ..._routesOf(buildVideoSubtitleTranscriptOps(context)),
    ..._routesOf(buildMusicLyricsThemeOps(context)),
    ...buildPageBackdropCtlRoutes(context),
    ...buildDataCtlRoutes(context),
    ..._routesOf(downloadsOpsFeature.orNull?.ops(context) ?? const <FushiOp>[]),
    ..._routesOf(buildRestorePointOps(context)),
    ...?onlineOpsFeature.orNull?.routes(context),
    ...buildPlaybackCtlRoutes(context),
    ...buildAiDownloadCtlRoutes(context),
    ...buildVideoCtlRoutes(context),
    ..._routesOf(videoDiscoveryOps.orNull?.call(kit) ?? const <FushiOp>[]),
    ...buildGameCtlRoutes(context),
    ..._routesOf(buildGameOcrOps(context)),
    ...buildGameHookCodeCtlRoutes(context),
    ...buildMusicCtlRoutes(context),
    ...buildMusicImportCtlRoutes(context),
    // 本机插件管理：实现不在包里的构建（iOS）就没有这几条路由。
    ...?musicPluginOpsFeature.orNull?.routes(context),
    ...buildSrsCtlRoutes(context),
    ...srsCtlMapClosedStore(_routesOf(buildSrsLayoutOps(context))),
    ...buildSrsMinedImportCtlRoutes(context),
    ...buildTtsCtlRoutes(context),
    ..._routesOf(buildMangaAnnotationOps(context)),
    ..._routesOf(buildMangaOcrTextOps(context)),
    ..._routesOf(buildTtsStudioOps(kit)),
    ..._routesOf(buildVoicePackOps(context)),
    ..._routesOf(buildAudiobookExportOps(kit)),
    ..._routesOf(buildAudiobookPackageOps(kit)),
    ...buildBookMetadataCtlRoutes(context),
    ...buildMediaLinksCtlRoutes(context),
    ...buildDiscCtlRoutes(context),
    ..._routesOf(buildUrlImportOps(kit)),
    ..._routesOf(buildVideoIptvOps(context)),
    ..._routesOf(buildVideoCoverOps(context)),
    ..._routesOf(buildVideoSubtitleChoiceOps(context)),
    ...buildWebCtlRoutes(context),
    ..._routesOf(buildWebFeedsOps(context)),
    ..._routesOf(buildWebSearchOps(kit)),
    ...buildFeedbackCtlRoutes(context),
    ..._routesOf(buildLeaderboardOps(kit)),
    ..._routesOf(buildRemoteDebugOps(kit)),
    ..._routesOf(buildRemoteBookOps(context)),
    ...buildAiAgentCtlRoutes(context),
  ];
  kit.attach(routes);
  for (final CtlRoute route in routes) {
    route.bindFailureTranslator(translateStorageFailure);
    route.bindAiRouteHost(aiRoutes);
  }
  return routes;
}

/// 存储层的类型化拒绝 → 控制通道的错误。接在每条路由的唯一入口上
/// （[CtlRoute.bindFailureTranslator]）：HTTP 直连、AI 助手、撤销拿到的是同一条。
///
/// 只读的判定点在存储写入层（`StorageWriteGate`）：路由上声明的只读门
/// （`OpGates.writes`）只是让要写库的操作在动手之前就被拒，没声明的写路径写到库那
/// 一刻同样被拒——两处回同一条：422 `rejected` + 既有文案。
///
/// 包装层会把中途的错误包起来再抛（变更集执行器的 `LibraryChangesetFailure` 为了不
/// 丢撤销载荷）：沿原因链认。认法只有 [isStorageReadonlyError] 一处（含为什么链上不会
/// 出现 drift 的远端包装），这里不另拆包。
CtlFailure? translateStorageFailure(Object error) =>
    isStorageReadonlyError(error)
    ? const CtlFailure.rejected(kReadonlyDirectMessage)
    : null;

Iterable<CtlRoute> _routesOf(List<FushiOp> ops) =>
    ops.map((FushiOp op) => op.route);
