/// Fushi 桌面客户端命令行与本机控制通道。
///
/// - app 侧：[CtlServer] + [CtlDesktopHandler]（`fushi/lib/src/platform/desktop/desktop_ctl_host.dart` 接线）。
/// - CLI 侧：[runFushiCli]（`bin/fushi_cli.dart`）。
/// - 外部 AI：[McpServer] / [McpHttpEndpoint]（挂在控制通道 `/mcp`）与
///   `fushi_cli mcp`（[McpStdioBridge]，stdio ↔ `/mcp`）。
/// - 两侧共用：[CtlEndpoint] 发现文件与 [resolveCtlStateDir] 路径约定。
library;

export 'src/agent_ask.dart';
export 'src/ctl_ai_route.dart';
export 'src/ctl_cli.dart';
export 'src/ctl_client.dart';
export 'src/ctl_http_transport.dart';
export 'src/ctl_transport.dart';
export 'src/ctl_dispatch.dart';
export 'src/ctl_endpoint.dart';
export 'src/ctl_launcher.dart';
export 'src/ctl_paths.dart';
export 'src/ctl_protocol.dart';
export 'src/ctl_routes.dart';
export 'src/ctl_command_probe.dart';
export 'src/ctl_command_registry.dart';
export 'src/commands/library_commands.dart' show kLibrarySourceKinds;
export 'src/commands/reader_commands.dart' show kOcrEngineKeys;
export 'src/commands/settings_ai_commands.dart'
    show
        aiPendingCall,
        aiPendingDoneCall,
        aiRouteClearCall,
        aiRouteListCall,
        aiRouteSetCall,
        configureAiRouteFeature,
        renderAiRoutes;
export 'src/commands/settings_model_commands.dart' show kIrodoriModelCliNames;
export 'src/commands/srs_commands.dart';
export 'src/commands/tts_commands.dart' show kTtsMangaLineEmotions;
export 'src/ctl_commands.dart';
export 'src/ctl_server.dart';
export 'src/ctl_write_outcome.dart' show ctlBatchOutcome, ctlWriteOutcome;
export 'src/ctl_shelf.dart';
export 'src/guide/ai_guide.dart';
export 'src/mcp/mcp_http.dart';
export 'src/mcp/mcp_server.dart';
export 'src/mcp/mcp_stdio_bridge.dart';
export 'src/process_local_id.dart';
export 'src/srs_mined_import_filter.dart';
export 'src/ops/fushi_op.dart';
export 'src/ops/op_ai_route.dart';
export 'src/ops/op_catalog.dart';
export 'src/ops/op_routes.dart';
export 'src/ops/op_spec.dart';
export 'src/ops/op_task_watch.dart';
export 'src/ops/declared_op_specs.dart';
export 'src/ops/specs/audiobook_export_ops.dart';
export 'src/ops/specs/ai_route_ops.dart';
export 'src/ops/specs/audiobook_package_ops.dart';
export 'src/ops/specs/dictionary_ops.dart';
export 'src/ops/specs/discovery_stream_ops.dart';
export 'src/ops/specs/download_job_ops.dart';
export 'src/ops/specs/download_ops.dart';
export 'src/ops/specs/game_ocr_ops.dart';
export 'src/ops/specs/host_job_ops.dart';
export 'src/ops/specs/leaderboard_ops.dart';
export 'src/ops/specs/library_archive_ops.dart';
export 'src/ops/specs/library_removed_ops.dart';
export 'src/ops/specs/music_lyrics_ops.dart';
export 'src/ops/specs/manga_annotation_ops.dart';
export 'src/ops/specs/manga_ocr_text_ops.dart';
export 'src/ops/specs/music_lyrics_theme_ops.dart';
export 'src/ops/specs/music_playlist_ops.dart';
export 'src/ops/specs/music_visualizer_ops.dart';
export 'src/ops/specs/anki_card_ops.dart';
export 'src/ops/specs/profile_combo_ops.dart';
export 'src/ops/specs/remote_book_ops.dart';
export 'src/ops/specs/remote_debug_ops.dart';
export 'src/ops/specs/restore_point_ops.dart';
export 'src/ops/specs/server_storage_ops.dart';
export 'src/ops/specs/server_task_ops.dart';
export 'src/ops/specs/srs_deck_ops.dart';
export 'src/ops/specs/srs_lookup_ops.dart';
export 'src/ops/specs/srs_model_ops.dart';
export 'src/ops/specs/srs_conflict_ops.dart';
export 'src/ops/specs/srs_pending_ops.dart';
export 'src/ops/specs/srs_trash_ops.dart';
export 'src/ops/specs/srs_rebuild_ops.dart';
export 'src/ops/specs/subscription_ops.dart';
export 'src/ops/specs/tts_studio_ops.dart';
export 'src/ops/specs/url_import_ops.dart';
export 'src/ops/specs/video_cover_ops.dart';
export 'src/ops/specs/video_subtitle_choice_ops.dart';
export 'src/ops/specs/video_discovery_ops.dart';
export 'src/ops/specs/video_iptv_ops.dart';
export 'src/ops/specs/video_subtitle_transcript_ops.dart';
export 'src/ops/specs/voice_pack_ops.dart';
export 'src/ops/specs/web_feeds_ops.dart';
export 'src/ops/specs/web_search_ops.dart';
export 'src/ops/op_undo_kit.dart';

export 'src/commands/game_commands.dart' show gameMetadataSourceKeys;
