import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/ai/agent/ai_agent_entry.dart'
    show openAiAgentFromShortcut;
import 'package:fushi/src/ai/mcp/ai_mcp_ui.dart' show buildAiMcpHttpEndpoint;
import 'package:fushi/src/platform/desktop/windows_owned_file_picker.dart';
import 'package:fushi/src/platform/file_picker_failure_notice.dart';
import 'package:fushi/src/platform/mobile/file_picker_copy_notice.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_import.dart'
    show recoverAudiobookPackageImports;
import 'package:fushi/src/media/audiobook/package/audiobook_package_page.dart'
    show refreshShelfAfterAudiobookPackage;
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart'
    show MangaAudioPackageTasks;
import 'package:fushi/src/media/video/windows_hwdec_capability.dart';
import 'package:fushi/src/media/video/subtitle/opensubtitles_app_key.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/asr_host/asr_host.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart';
import 'package:fushi/src/focus/main_window_focus_gate.dart';
import 'package:macos_window_utils/macos_window_utils.dart'
    show WindowManipulator;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/native_wakeup.dart';
import 'package:fushi_compute/fushi_compute.dart' show fushiComputePortWakeup;
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:receive_intent/receive_intent.dart' as intents;
import 'package:stack_trace/stack_trace.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:fushi/src/utils/misc/stale_pointer_guard.dart';
import 'package:window_manager/window_manager.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/startup/root_app_view.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kDesktopCloseToTrayPref;
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_job_notices.dart'
    show registerTtsRenderJobNotices;
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart'
    show bindMangaAudioPageUpdates;
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart'
    show registerMangaAudioWorkbenchEntry;
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_providers.dart';
import 'package:fushi/src/media/privacy/media_visibility_providers.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiFallbackTheme;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/popup_main.dart' as popup_entrypoint;
import 'package:fushi/second_screen_main.dart' as second_screen_entrypoint;
import 'package:fushi/srs_write_host_main.dart' as srs_write_host_entrypoint;
import 'package:fushi/src/srs/srs_write_relay.dart' show SrsWriteRelayHost;
import 'package:fushi/src/srs/srs_write_relay_channel.dart'
    show SrsWriteRelayHostChannel;
import 'package:fushi/src/second_screen/companion/companion_context.dart'
    show companionContextRouteObserver;
import 'package:fushi/src/second_screen/second_screen_approval_host.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/srs/srs_app_host.dart' show srsPushProfileNoteEditor;
import 'package:fushi/src/srs/srs_app_runtime.dart'
    show SrsAppRuntime, installSrsAppRuntime, srsAppRuntimeProvider;
import 'package:fushi/src/srs/srs_sync_scheduler.dart' show SrsCollectionJoin;
import 'package:fushi/src/srs/srs_memory_probe.dart';
import 'package:fushi_engine/srs/srs_db_store.dart' show SrsDbStore;
import 'package:fushi_engine/utils/archive/archive_passwords.dart'
    show ArchivePasswords;
import 'package:fushi_engine/srs/srs_miner.dart' show SrsMiner;
import 'package:fushi/src/srs/srs_providers.dart'
    show miningDestinationProvider, srsProfileStoresProvider;
import 'package:fushi/src/stats/wrapped/year_wrapped_handoff.dart';
import 'package:fushi/src/stats/wrapped/year_wrapped_link.dart';
import 'package:fushi/src/sync/interconnect_lan_relocation.dart'
    show
        InterconnectLanRelocator,
        appInterconnectLanRelocator,
        installInterconnectLanRelocation;
import 'package:fushi/src/sync/interconnect_p2p_app.dart'
    show installInterconnectP2pClient;
import 'package:fushi/src/sync/sync_repository.dart' show SyncRepository;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/fushi_api_port_conflict_notice.dart'
    show installFushiApiPortConflictNotice;
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/onedrive_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/misc/app_icon_apply.dart'
    show loadAppIconCustomSupport, restoreWindowsWindowIcon;
import 'package:fushi/src/utils/misc/app_icon_preferences.dart';
import 'package:fushi/src/utils/misc/flutter_error_log.dart';
import 'package:fushi/src/utils/misc/present_watchdog.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:fushi/src/utils/rasterized_frame_size_reporter.dart';
import 'package:fushi/src/utils/dart_heartbeat.dart';
import 'package:fushi/src/utils/scheduling/ambient_ticker.dart'
    show waitForUiIdle;
import 'package:fushi/src/utils/settled_theme.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_theme.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_focus_ring.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiCheckboxListTile;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/debug_log_service.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/startup/top_level_error_hooks.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/shortcuts/global_hotkey_backend.dart'
    show GlobalHotKeyBackendKind;
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/leaderboard/leaderboard_deep_link.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/desktop_lookup_startup.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/gal_hook_overlay_theme_sync.dart';
import 'package:fushi/src/startup/desktop_window_placement.dart';
import 'package:fushi/src/diagnostics/java_heap_probe.dart';
import 'package:fushi/src/diagnostics/native_heap_probe.dart';
import 'package:fushi/src/diagnostics/windows_memory_probe.dart';
import 'package:fushi/src/diagnostics/interaction_trail.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart';
import 'package:fushi/src/diagnostics/slow_task_tracer.dart';
import 'package:fushi/src/diagnostics/status_monitor.dart';
import 'package:fushi/src/pages/implementations/status_monitor_overlay.dart';
import 'package:fushi/src/diagnostics/native_attribution_probe.dart';
import 'package:fushi/src/diagnostics/fushi_binding.dart';
import 'package:fushi/src/diagnostics/manga_page_diag.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:fushi/src/diagnostics/diag_channels.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/diagnostics/storage_footprint_log.dart';
import 'package:fushi/src/storage/scratch_root_sweep.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/stats/study_cover_tracker.dart';
import 'package:fushi/src/stats/study_diag_log.dart';
import 'package:fushi_audio/fushi_audio.dart' show StudyClock;
import 'package:fushi/src/settings/settings_schema.dart'
    show resetSettingsSchemaCache;
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_tracking.dart'
    show buildMediaTrackingDestination;
import 'package:fushi/src/media/tracking/page/tracking_page.dart'
    show openTrackingPage;
import 'package:fushi/src/media/tracking/tracking_series_card_open.dart';
import 'package:fushi/src/media/tracking/page/tracking_page_data.dart'
    show TrackingPageTab;
import 'package:fushi/src/media/tracking/tracking_auto_link_notice.dart';
import 'package:fushi/src/presence/discord_presence_wiring.dart';
import 'package:fushi/src/updates/app_update_check.dart'
    show appUpdateChannelOf;
import 'package:fushi/src/updates/build_listing.dart';
import 'package:fushi/src/updates/notice_feed.dart';
import 'package:fushi/src/updates/notice_layer.dart';
import 'package:fushi/src/media/listening_reminder_app.dart'
    show listeningReminderProvider;
import 'package:fushi/src/storage/data_root_migration_view.dart';
import 'package:fushi/src/startup/loading_watchdog_view.dart';
import 'package:fushi/src/sync/backup_import_overlay_view.dart';
import 'package:fushi/src/pages/implementations/restore_point_rollback_panel.dart'
    show RestorePointRollbackPanel;
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show
        backupImportRestart,
        dataRootMigrationRestart,
        runInterconnectLinkPairingFlow;
import 'package:fushi/src/startup/webview_prewarm.dart';
import 'package:fushi/src/startup/startup_stall_deadline.dart';
import 'package:fushi/src/startup/startup_timeline.dart';
import 'package:fushi/src/startup/headless_launch_gate.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/startup/android_view_lifecycle.dart';
import 'package:fushi/src/startup/test_root_shared_preferences.dart';
import 'package:fushi/src/startup/durable_shared_preferences.dart';
import 'package:fushi/src/sync/book_exit_sync_scope.dart';
import 'package:fushi/src/anki/anki_desktop_auto_launch.dart';
import 'package:fushi/src/anki/anki_video_template_entry.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/ankimobile_mined_ledger.dart';
import 'package:fushi/src/anki/ankimobile_repository.dart';
import 'package:fushi/src/anki/card_source_router.dart';
import 'package:fushi/src/anki/card_source_relocation_startup.dart';
import 'package:fushi/src/anki/source_review_navigation.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_relay.dart';
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart';
import 'package:fushi/src/mining/mining_destination_choice_dialog.dart'
    show miningDestinationAskerFor;
import 'package:fushi_engine/mining/mining_destination.dart'
    show ChoicePendingDestination, MiningDestination;
import 'package:fushi/src/mining/mining_destination_chooser.dart'
    show MiningDestinationChooser;
import 'package:fushi/src/anki/pending_mining/pending_mines_page.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/platform/app_exit_coordinator.dart';
import 'package:fushi/src/platform/desktop/windows_native_pre_exit.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/platform/incoming_fushi_link.dart';
import 'package:fushi/src/platform/deferred_link_queue.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link_launch.dart'
    show openSubtitleGenerateLink;
import 'package:fushi/src/platform/source_url_channel.dart';
import 'package:fushi/src/platform/desktop/desktop_ctl_host.dart';
import 'package:fushi/src/platform/desktop/desktop_tray.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart'
    show isDesktopSystemBallPlatform;
import 'package:fushi/src/media/drag_drop/desktop_drop_reinitializer.dart';
import 'package:fushi/src/media/import/android_open_with.dart';
import 'package:fushi/src/media/import/archive_password_prompt.dart';
import 'package:fushi/src/media/import/external_book.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicateChoice;
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/media/library_curate/library_agent_review.dart'
    show registerAppLibraryAgentReviewer;
import 'package:fushi/src/media/library_curate/library_curate_host.dart'
    show registerAppLibraryCurator;
import 'package:fushi/src/ops/app_op_context.dart';
import 'package:fushi/src/ops/ctl_library_import.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlOpenResult, CtlServer;
import 'package:fushi/src/platform/app_shortcuts.dart';
import 'package:fushi/src/platform/app_shortcut_router.dart';
import 'package:fushi/src/platform/home_widgets/apple_widgets_host.dart';
import 'package:fushi/src/platform/widget_link_actions.dart';
import 'package:fushi/src/platform/widget_links.dart';
import 'package:fushi/src/platform/widget_snapshot_source.dart';
import 'package:fushi/src/platform/windows_ime_guard.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/ios/ios_url_event_channel.dart';
import 'package:fushi/src/platform/engine_deep_link_route_guard.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/floating_ball/app_floating_ball_host.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/eink_full_refresh.dart';
import 'package:fushi/src/feedback/crash_report.dart';
import 'package:fushi/src/feedback/feedback_service.dart'
    show feedbackServiceProvider;
import 'package:fushi/src/feedback/feedback_diagnostics.dart';
import 'package:fushi/src/feedback/feedback_entry_gate.dart';
import 'package:fushi/src/feedback/feedback_reply_alerts.dart';
import 'package:fushi/src/feedback/feedback_reply_notifier.dart';
import 'package:fushi/src/feedback/feedback_reply_state.dart'
    show kFeedbackReplyPollInterval;
import 'package:fushi/src/feedback/feedback_push.dart' show RemotePushPlatform;
import 'package:fushi/src/pages/implementations/feedback/crash_report_prompt.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart'
    show openFeedbackTicket, showFeedbackReplyNotice;
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/external_video.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_engine/stats/stat_facts.dart' show StatFactsService;
import 'package:fushi/src/platform/desktop/linux_external_open_channel.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/media/video/external_video_ingest.dart';
import 'package:fushi/src/profile/extension_profile_adapter.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        BookFormat,
        EpubBookRow,
        FushiDatabaseFailureKind,
        fushiTestRootPath,
        kLegacySchemaBridgeAppVersion,
        kLegacySchemaBridgeReleaseUrl,
        VideoBookRow,
        registerVolumeFreeBytes;
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;
import 'package:fushi/src/media/media_item.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/storage/legacy_support_dir_migration.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_challenge.dart';
import 'package:fushi/src/media/discovery/download_gateway_challenge_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime_factory.dart';
import 'package:fushi/src/utils/system_transparency.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_theme_cross_fade.dart';

Color? _savedSplashColor;

/// 桌面端「从 app 外打开视频文件」时，runner 经 `set_dart_entrypoint_arguments`
/// 把视频路径传进 `main(List<String> args)`；这里暂存，待 app 初始化完成后由
/// [_FushiReaderAppState] 打开播放页并加入书架。null 表示本次启动不是外部打开视频。
String? _pendingExternalVideoPath;

/// 同上，「从 app 外用 Fushi 打开书 / 漫画」（`.epub` / `.pdf` / `.txt` / `.cbz` …，
/// 见 [kExternalBookOpenExtensions]）。与视频互斥：同一个 argv 只落一边。
String? _pendingExternalBookPath;
bool _deferStartupFrame = false;

/// BUG-1666：桌面端 `fushi://lookup?word=<词>` 深链（Anki 卡片上的词典交叉引用）在
/// app 初始化完成前经单实例转交到达时暂存的待查词；初始化完成后由 [_FushiReaderAppState]
/// 经 [DesktopLookupService.triggerLookup] 排队查词。null = 没有待查的深链词。
String? _pendingLookupDeepLinkWord;
final List<String> _pendingCardSourceUrls = <String>[];

/// `fushi://pair?…` 配对链接（扫码 / NFC 贴纸 / 系统相机 / 协议启动）。app 初始化
/// 完成前到达的先暂存，首帧后逐条弹确认框再配对
/// （docs/specs/2026-09-28-interconnect-remote-reach.md §4）。
final List<String> _pendingPairLinks = <String>[];

/// AnkiMobile 加完卡回跳（`fushi://ankiSuccess?expression=`）里要读制卡仓库的那一半
/// （待发队列确认送达）。与别的入站链接同一机制：app 初始化完成前到达的只入队，
/// 根组件进入正常界面（[_FushiReaderAppState._syncShellIntegrations]）时再排空——装载前
/// 根本走不到制卡仓库与偏好。
final List<String> _pendingAnkiMobileDeliveries = <String>[];

/// AnkiMobile `infoForAdding` 往返的终点（`fushi://ankiFetch` 回调 / iOS 回前台兜底）
/// 在初始化完成前到达时记下的那一次触发，就绪后再消费；同上。
AnkiMobileInfoReturnTrigger? _pendingAnkiMobileInfoReturn;

/// 桌面冷启动 argv 里的 `fushi://` 链接（Windows / Linux 协议注册把整个 scheme 交给
/// `fushi "%1"`）。只按 [FushiIncomingLink.classify] 认，不在这里按种类拆：根组件进入
/// 正常界面时（[_FushiReaderAppState._syncShellIntegrations]）原样交给 `handleIncomingUrl`，
/// 与 Android / iOS / macOS 的入站链接同一个分流口——新增一类链接不必再改这里
/// （守卫 desktop_incoming_link_routing_guard_test）。
final List<String> _pendingArgvIncomingLinks = <String>[];

/// Single source of truth for the status/navigation bar overlay style.
///
/// Maps an app [brightness] to the matching system bar icon brightness while
/// keeping both bars transparent + uncontrasted for edge-to-edge layout. Used
/// both at startup (keyed off the platform brightness, to avoid a white flash
/// before init) and at runtime via an [AnnotatedRegion] keyed off the live
/// theme brightness, so the system navigation bar follows in-app theme
/// switches instead of being frozen at the launch-time platform brightness.
SystemUiOverlayStyle fushiSystemOverlayStyle(Brightness brightness) {
  // A dark app surface needs light (bright) bar icons; a light surface needs
  // dark icons. We set the icon brightnesses *explicitly* rather than reuse
  // SystemUiOverlayStyle.light/.dark, because both of those presets hardcode
  // systemNavigationBarIconBrightness: Brightness.light (they assume an opaque
  // black nav bar). With our transparent edge-to-edge nav bar that would leave
  // the gesture pill / buttons light on a light theme — invisible, and frozen
  // across theme switches.
  final iconBrightness = brightness == Brightness.dark
      ? Brightness.light
      : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: iconBrightness,
    // iOS: statusBarBrightness is the *background* brightness behind the bar.
    statusBarBrightness: brightness,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: iconBrightness,
    systemNavigationBarContrastEnforced: false,
  );
}

@pragma('vm:entry-point')
void popupMain() {
  popup_entrypoint.popupMain();
}

/// The panel on a second display (Android `SecondScreenActivity`): the
/// companion or the game stream's lookup panel. Engines resolve entry points
/// in the root library, so it is forwarded from here like [popupMain].
@pragma('vm:entry-point')
void secondScreenMain() {
  second_screen_entrypoint.secondScreenMain();
}

/// Android 主进程里主界面不在时、替辅助进程（`:popup` / 第二块屏）执行复习写入的无界面引擎（BUG-5542，原生
/// `SrsWriteRelay` 拉起）。同上，入口要在根库里。
@pragma('vm:entry-point')
void srsWriteHostMain() {
  srs_write_host_entrypoint.srsWriteHostMain();
}

/// 冷启动恢复 Windows 窗口 / 任务栏图标的在途操作；显窗前等它落定。运行期失败它自己收住，
/// 程序错误上抛时显窗走兜底（[_FushiReaderAppState._releaseStartupFrame] 的 catch）。
Future<void>? _startupWindowIconRestore;

/// Application execution starts here.
///
/// [args] are the Dart entrypoint arguments. On Windows the runner forwards the
/// process argv (minus the binary name) via `set_dart_entrypoint_arguments`, so
/// opening a video with Fushi (file association / drag-onto-exe / CLI) lands the
/// video path here. We stash the first supported video path for the widget tree
/// to act on once the app has finished initialising.
void main([List<String> args = const <String>[]]) {
  // 本 isolate 跑在哪个 Android 引擎上：清单派生的 isSupported 按它回答。
  declareFushiAndroidEngine(FushiAndroidEngine.main);
  StartupTimeline.begin();
  // 引擎不持有烘进包的密钥：OpenSubtitles 应用 key 由 app 在一切客户端构造之前交过去。
  installBakedOpenSubtitlesKey();
  // 写备份 / 还原点前的空间检查用 fushi_fsrs 的平台实现（fushi_core 不依赖 fushi_srs，由入口登记；第五期）。
  // iOS 不登记可用空间探针：那里 statvfs 的 f_bavail 不含系统可按需清除的空间，看着满了的 iPhone 会被误拒；
  // 在 Runner 提供 volumeAvailableCapacityForImportantUsage 探针之前一律按「不知道」照常写
  // （docs/specs/2026-11-25-auto-backup-restore-points.md Phase 5 open question 4）。
  registerVolumeFreeBytes(
    Platform.isIOS ? null : FfiFsrsEngine.volumeFreeBytes,
    volumeId: FfiFsrsEngine.volumeId,
  );
  // 启动期限：到点主窗还没显示，把已走到的启动阶段落盘（卡在哪个 await，见该文件注释）。
  armStartupStallDeadline();
  // 有声漫画工作台挂到环外入口（书卡菜单 / 侧栏速览经入口打开，见入口文件注释）。
  registerMangaAudioWorkbenchEntry();
  // 桌面端：从 args 里挑出外部打开的视频路径（Windows / Linux runner 传 argv）。
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final String? videoArg = firstExternalVideoArg(args);
    if (videoArg != null && File(videoArg).existsSync()) {
      _pendingExternalVideoPath = videoArg;
    } else {
      final String? bookArg = firstExternalBookArg(args);
      if (bookArg != null && File(bookArg).existsSync()) {
        _pendingExternalBookPath = bookArg;
      }
    }
    // BUG-1666：系统协议注册把 `fushi://…` 交给 `fushi.exe "%1"`，冷启动时该 URL 就在
    // argv 里；与视频路径互斥判定（URL 不会命中视频白名单）。认不认只看统一分类。
    for (final String arg in args) {
      if (FushiIncomingLink.classify(arg) != null) {
        _pendingArgvIncomingLinks.add(arg);
        break;
      }
    }
  }

  /// Run and handle an error zone to customise the action performed upon
  /// an error or exception. This allows for error logging for debug purposes
  /// as well as communicating errors to Crashlytics if enabled.
  runZonedGuarded<Future<void>>(
    () async {
      /// Necessary to initialise Flutter when running native code before
      /// starting the application. 用本类而非裸 WidgetsFlutterBinding：内存采样的要帧归因
      /// （`req= fcb= fvis=`，BUG-4075）只能在 binding 的要帧入口上记。
      final binding = FushiWidgetsFlutterBinding.ensureInitialized();
      // BUG-4072 方案 C：无界面拉起（Android audio_service 的 MediaBrowserService 被媒体
      // 续播 / 媒体键 / 车机绑、iOS 后台拉起）的引擎停在精简入口，界面接上来（第一个
      // resumed / inactive）之前不往下跑：不 runApp、不读写会话标记、不判闪退 / 不提示 /
      // 不 auto_send、不碰 MainActivity 才注册的通道、不开数据库。必须是 binding 之后的
      // 第一步（守卫 test/startup/headless_launch_entry_guard_test.dart）。
      await holdHeadlessLaunchUntilUi(binding: binding);
      StartupTimeline.mark('binding+headless-gate');
      // 只在 debug 下生效：build 里读了没订阅的状态就报错。
      AppStateReadAudit.install();
      final bool hiddenTestMode =
          Platform.environment['FUSHI_TEST_HIDDEN']?.isNotEmpty == true ||
          Platform.environment.containsKey('HIBIKI_TEST_HIDDEN');
      _deferStartupFrame = !hiddenTestMode;
      if (_deferStartupFrame) {
        binding.deferFirstFrame();
        // 压住的这一帧就是用户看到的第一眼：首页直接显示终态，不再从透明淡入。
        FushiColdStartEntrance.begin();
      }
      // 测试根（FUSHI_TEST_ROOT）下 SharedPreferences 也要隔离，且必须抢在下面第一次
      // 读 prefs 之前：否则集成测试写的 Anki 设置会落进用户真实的 prefs 文件。
      isolateSharedPreferencesUnderTestRoot();
      // 反馈 p8vt5jHJgC：官方 Windows / Linux 偏好插件原地写、读时不接异常，断电留下
      // 的 NUL 文件让每次 getInstance() 都抛 FormatException、整个启动失败。换成原子写
      // + 坏文件隔离 / 备份恢复的同文件存储（测试根已隔离时不动）。
      installDurableDesktopSharedPreferences();
      // Fushi 改名：app-support 根一次性搬迁（Windows
      // %APPDATA%\Hibiki\Hibiki -> %APPDATA%\Fushi\Fushi；macOS
      // ~/Library/Application Support/com.example.hibiki -> app.fushi.reader）。
      // 必须先于进程内**第一次** SharedPreferences 读取（下面的
      // applyInitialPlacement 就会读）——插件会在新路径缓存空 prefs，数据根配置
      // 与 documents 布局锚点全在里面，晚了就等于丢配置。
      await migrateLegacySupportDir();
      // macOS 的 prefs 走 NSUserDefaults（域名 = bundle id），不在上面搬走的
      // app-support 根里。bundle id 从 com.example.hibiki 改成 app.fushi.reader
      // 后旧域整份不可见，其中就有用户自选的数据根路径——只捞回那几个锚点键。
      await recoverLegacyMacosPrefsFromSharedPreferences();
      // BUG-6372：旧版数据根迁移把浏览器扩展、签名私钥、图标、日志这些只在平台目录里找的
      // 东西一起搬走了。必须在下面读窗口图标、错误日志就绪、扩展刷新之前移回；要读
      // data_root，所以在偏好就绪之后。
      await restorePlatformFixedEntriesAtStartup();
      // 引擎包与 ASR 包（fushi_asr_core）的数据根 / 出站 HTTP / 日志等装配点由宿主
      // 装上。放在入口而不是 `AppModel.initialise()`：装的全是同步工厂，没有时序前置
      // 条件，而 `initialise()` 有别的 entry point 绕开它。副 engine 的入口不跑
      // main()，各自调同一个函数（BUG-4940）。
      StartupTimeline.mark('support-dir-migration');
      installEntryPointHostBindings();
      // 丢了抬起事件的指针补发取消，免得拖动识别器一直卡在「按着」（见该函数注释）。
      installStalePointerGuard();
      // Windows：偏好落在 DirectML 且环境已下载时换用它的 onnxruntime core。必须
      // 先于本进程任何 ORT 调用（一个进程只能绑定一份 onnxruntime.dll），且要在
      // 数据根解析器装好之后。
      await selectGpuRuntimeAtStartup();
      // BUG-3286：Windows 系统文件对话框以主窗为 owner，视频全屏（TOPMOST）时不被压住。
      StartupTimeline.mark('gpu-runtime');
      installWindowsOwnedFilePicker();
      // BUG-5967：安卓 / iOS 选择器把选中文件复制进缓存期间弹「正在准备所选文件…」。
      installFilePickerCopyNotice();
      // BUG-6364：选择器出错不再「点了没反应」——记日志并提示。包在最外层，须在上面两层之后。
      installFilePickerFailureNotice();
      // BUG-3315：按 DXGI 显卡身份判定 NVDEC 能否硬解 H.264 High 10，确认支持才在
      // auto-safe 候选表末尾加 nvdec-copy（resolvePlatformHwdec 同步读这份装配值）。
      installWindowsHwdecCapability();
      // 原生 TtsChannelHandler 只挂在主 Activity 引擎上（popupMain 等副引擎没有）；
      // 单词音频据此改走不申请音频焦点的原生播放器（BUG-3311）。
      TtsChannel.markHostPlaybackRegistered();
      // 跨应用语音缓存（拍板 oqk37s3QFL）：只有主引擎接原生的录音状态推送（设置页
      // 开关的值）；引擎重建而前台服务还在录时这里读回「在录」。非 Android 无操作。
      unawaited(CrossAppAudioCapture.instance.init());
      // 系统「降低透明度」信号（Windows / macOS / iOS），玻璃设计系统据此回退实心。
      StartupTimeline.mark('win-installs');
      unawaited(SystemTransparency.initialize());
      // 用户的模型选择 / 自带模型包住在数据根下，必须在装完数据根解析器之后读。
      // 不 await 的话第一次转录会按内置表规划，用户的选择要等下一次才生效。
      await loadAsrModelCatalog();
      StartupTimeline.mark('asr-catalog');
      // 老用户：语音模型早已下好、不会再经过「下模型阶段」，以前靠随包的 DirectML
      // 跑 GPU。后台补下 15 MB 的 DirectML 环境，不补就会悄悄掉到 CPU。
      unawaited(
        backfillGpuRuntimeForExistingModels(
          hasDownloadedModel: hasDownloadedAsrModel,
        ),
      );
      AppIconSelection startupAppIcon = currentAppIconSelection.value;
      try {
        // BUG-1920：在 runApp 前把持久化选择灌入 Flutter 侧唯一真值，避免侧栏
        // 第一帧先画固定旧图标，直到用户重新打开设置页才刷新。
        startupAppIcon = await loadAppIconSelection();
      } catch (e) {
        debugPrint('[Fushi] app icon preference restore failed: $e');
      }
      if (Platform.isAndroid) {
        try {
          // Android 启动器 alias 才是老用户当前图标的权威来源。旧版本没有写 Dart
          // 偏好；冷启动必须先读 native 状态，避免 rail 每次都回到 default。
          final String nativePreset =
              await FushiChannels.iconSwitch.invokeMethod<String>(
                'getCurrentIcon',
              ) ??
              'default';
          final AppIconSelection nativeSelection = AppIconSelection(
            presetKey: nativePreset,
          );
          try {
            // 值没变就不写盘：getCurrentIcon 只是把 launcher alias 的既有真值读回来，
            // 每次冷启动无条件 setString 是纯浪费（且发生在 runApp 之前）。仅发布，
            // 让 rail 拿到正确图标即可。
            if (nativePreset == startupAppIcon.presetKey) {
              startupAppIcon = await publishAppIconSelection(nativeSelection);
            } else {
              startupAppIcon = await saveAppIconSelection(nativeSelection);
            }
          } catch (e) {
            // 偏好写入失败也不能覆盖已经生效的 launcher 真值；本次运行仍同步 rail。
            startupAppIcon = await publishAppIconSelection(nativeSelection);
            debugPrint('[Fushi] Android app icon preference sync failed: $e');
          }
        } catch (e) {
          debugPrint('[Fushi] Android launcher icon restore failed: $e');
        }
      }
      // BUG-5869 / BUG-5870：「能否自定义应用图标」是进程常量，在启动装配里探一次并
      // 发布到 [appIconCustomSupported]；图标网格、分组脚注只读它，不在 widget 生命周期
      // 里探测（Windows 分支没有 await，挂在 initState 上会在父级 build 期同步通知）。
      try {
        await loadAppIconCustomSupport();
      } catch (e) {
        debugPrint('[Fushi] app icon custom-support probe failed: $e');
      }
      // BUG-2462：Windows 子窗 resize 闸门的确认信号。必须在 runApp 之前挂——
      // 首帧起 runner 就在等这条上报来确认它交付的第一个尺寸。
      StartupTimeline.mark('app-icon');
      installRasterizedFrameSizeReporter();
      installDartHeartbeat();
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        await windowManager.ensureInitialized();
        await WindowCaptionChannel.beginStartupWindowPreparation();
        try {
          if (Platform.isWindows || Platform.isMacOS) {
            // window_manager's Windows plugin implements setTitleBarStyle as a
            // string assignment + SetWindowPos and always reports success, so there
            // is no failure mode to fall back from here (the macOS plugin likewise
            // just flips NSWindow properties). The app frame is therefore
            // unconditional on both hosts once the plugin is initialised.
            //
            // macOS 也用自绘顶栏：`hidden` 在 macOS 上是 `titleVisibility=.hidden` +
            // `titlebarAppearsTransparent` + `fullSizeContentView`（AppKit 仍拥有
            // 四边 resize 边框）。窗口按钮按平台：
            // 2026-10-04 用户改主意：macOS 无论设计系统一律用系统原生红绿灯（自绘
            // 顶栏左侧给它们留位，内容全屏时由 FushiDesktopTitleBar 隐藏），
            // Windows / Linux 仍是 MD3 按钮。
            await windowManager.setTitleBarStyle(
              TitleBarStyle.hidden,
              windowButtonVisibility: Platform.isMacOS,
            );
            FushiDesktopTitleBar.markEnabled();
          }
          // BUG-1619：主窗前台真值的唯一来源，必须在 window_manager 初始化之后、
          // 任何页面挂载之前起来——焦点闸门与焦点控制器都读它。
          StartupTimeline.mark('wm-init+titlebar');
          MainWindowForegroundWatcher.instance.start();
          await DesktopWindowPlacement.applyInitialPlacement();
        } finally {
          await WindowCaptionChannel.endStartupWindowPreparation();
        }
        // Intercept the native window-close signal so we can tear down Bonsoir's
        // mDNS event sources (LAN broadcast + discovery) BEFORE the Flutter engine
        // exits. Without this, a queued mDNS event delivered to a torn-down
        // messenger crashes the process on exit (TODO-036, Windows). The actual
        // event-source cut + fast exit runs in
        // [_FushiReaderAppState.onWindowClose] (TODO-086).
        StartupTimeline.mark('window-placement');
        await windowManager.setPreventClose(true);
        // Windows runner keeps the main window hidden until the first usable
        // home or error frame has reached the raster thread.
        // 热重载清理残留全局热键（hotkey_manager 的初始化约定）。Linux Wayland
        // 桌面的热键走 GlobalShortcuts portal，不碰 X11 keybinder。
        StartupTimeline.mark('prevent-close');
        if (GlobalLookupController.platformHotKeyBackendKind ==
            GlobalHotKeyBackendKind.native) {
          await hotKeyManager.unregisterAll();
        }
        StartupTimeline.mark('hotkey-reset');
        // 运行时按持久化偏好重应用窗口/任务栏图标（Windows exe 静态图标改不了，
        // 启动后由 setWindowIcon 覆盖成用户所选预设/自定义图）。失败静默降级。
        // 不在这里 await：窗口此刻还藏着，图标只需在显窗前就位（[_releaseStartupFrame]
        // 显窗前等它），让导出图标文件 + 原生设置与后面的初始化并行（实测 22-30 ms）。
        if (Platform.isWindows) {
          _startupWindowIconRestore = restoreWindowsWindowIcon(startupAppIcon);
        }
      }
      StartupTimeline.mark('window-icon');
      JustAudioMediaKit.title = 'Fushi';
      // 关闭 pitch-shift 控制（默认 true）。开启时 media_kit 的 setRate 会在每次调速时
      // 重写 mpv 的 `af` 音频滤镜图（scaletempo:scale=…）；在 Windows 上播放过程中反复
      // 重配滤镜图会触发 libmpv 进程级崩溃（有声书拖动倍速闪退，BUG-070）。本 app 从不
      // 调用 setPitch（无变调 UI），关掉后调速改走 mpv 原生 `speed` 属性（稳定，不重配
      // 滤镜图），mpv 默认 `audio-pitch-correction=yes` 仍保留音高 → 有声书加速不变调。
      JustAudioMediaKit.pitch = false;
      JustAudioMediaKit.ensureInitialized();
      MediaKit.ensureInitialized();
      // BUG-5413：libmpv 的唤醒回调改走 Dart 端口（fushi_compute 的 `ffc_port_wakeup`），不再给 libmpv
      // 一个随 isolate 销毁的 NativeCallable。Android 上 audio_service 会在 Activity 走后销毁引擎、进程
      // 留在后台，libmpv 核心线程再唤醒已删的 callable，VM 就 abort 整个进程（反馈 Wgbo462Sfc）。
      // 必须在建任何播放器之前。
      useNativePortWakeup(fushiComputePortWakeup());
      // 液态玻璃材质的着色器预热：只把 FragmentProgram 读进内存，免得第一次打开
      // 弹层时闪一帧占位。纯 IO、与启动无依赖，后台跑不挡首帧；没开 liquid 档的
      // 用户也只是多读几个着色器文件。
      StartupTimeline.mark('media-kit');
      unawaited(LiquidGlassWidgets.initialize(enablePerformanceMonitor: false));

      // BUG-1015 的查词播放器冷启动静音预热**不在启动路径**（BUG-1690）：预热要在真实
      // 音频输出设备上开渲染流，启动即预热会打断其他 app 正在播的音乐（iOS 激活音频会话
      // 直接暂停对方；蓝牙多点/独占输出被抢走）。预热已改为惰性——首次真实查词播放前，
      // 由桌面查词播放器在自身的激活串行队列里就地执行（见 desktop_audio_playback.dart），
      // BUG-1015 的保护不变。启动路径不得新增任何打开音频输出流的调用。
      // （BUG-1093 弹窗 WebView <audio> 首次无声是 WebView2 autoplay 策略，与此无关。）

      // macOS：初始化 macos_window_utils 通道（与 MainFlutterWindow.swift 的
      // MainFlutterWindowManipulator.start 配对）。enableWindowDelegate 是全屏
      // presentation options 与 [MacosFullscreenState] 的前提；透明标题栏 +
      // full-size content view 让自绘顶栏与 vibrancy 窗口材质铺到交通灯下方
      // （Material 壳用 kMacTitleBarHeight 让位）。必须在 runApp 前设好 style mask。
      if (Platform.isMacOS) {
        await WindowManipulator.initialize(enableWindowDelegate: true);
        await WindowManipulator.makeTitlebarTransparent();
        await WindowManipulator.enableFullSizeContentView();
      }

      /// Ensure no pop-in for the selected app icon. Precaching is a best-effort
      /// optimisation: if the decode fails (e.g. the CI software-GPU emulator
      /// can't decompress the PNG → "Could not decompress image", or low memory),
      /// it must NOT surface as an unhandled FlutterError — that would both spam
      /// error reporting on real devices and fail the appSmoke integration test.
      /// Swallow it via precacheImage's onError; the icon just falls back to a
      /// one-frame decode-on-demand later.
      binding.addPostFrameCallback((_) async {
        final context = binding.rootElement;
        if (context != null) {
          precacheImage(
            appIconImageProvider(startupAppIcon),
            context,
            onError: (Object error, StackTrace? stack) {
              debugPrint('[startup] app icon precache skipped: $error');
            },
          );
        }
      });

      /// Ensure wake prevention is disabled if not reverted from entering a
      /// media source. setScreenWakelock never throws (failures such as a missing
      /// org.freedesktop.ScreenSaver D-Bus service on Linux are only logged).
      unawaited(setScreenWakelock(enable: false, source: 'startup'));
      if (Platform.isAndroid || Platform.isIOS) {
        // Home/menu shell: show both system bars. Media pages manage their own
        // immersive mode and restore the home-shell mode when they exit.
        unawaited(setHomeShellSystemUiMode());
      }

      // Match system bar overlays to the platform brightness immediately so the
      // status bar and navigation bar don't flash white on dark-mode devices.
      final platformBrightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      SystemChrome.setSystemUIOverlayStyle(
        fushiSystemOverlayStyle(platformBrightness),
      );

      if (Platform.isAndroid || Platform.isIOS) {
        try {
          final raw = await FushiChannels.splash.invokeMethod<int>(
            'getSplashColor',
          );
          if (raw != null && raw != 0) _savedSplashColor = Color(raw);
        } catch (e) {
          debugPrint('[Fushi] getSplashColor failed: $e');
        }

        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }

      /// Some packages propagate their [StackTrace] in an unusual format as
      /// opposed to the format generated by Dart. This function allows the
      /// Flutter framework to handle such formats so they can be displayed
      /// appropriately.
      StartupTimeline.mark('system-ui');
      FlutterError.demangleStackTrace = (stack) {
        if (stack is Trace) {
          return stack.vmTrace;
        }
        if (stack is Chain) {
          return stack.toTrace().vmTrace;
        }
        return stack;
      };

      /// Construct platform-specific service implementations once, before the
      /// provider container is created.  This value object is injected into both
      /// [platformServicesProvider] (for widget-layer access) and [AppModel]
      /// (via [appProvider]).
      final platformServices = PlatformServices.forCurrentPlatform();

      /// Create the provider container before running the app so the same
      /// [AppModel] instance is shared between the widget tree and the
      /// initialisation call below.
      final container = ProviderContainer(
        overrides: [
          platformServicesProvider.overrideWithValue(platformServices),
        ],
      );
      // 本引擎画出的查词结果（弹窗 / 面板）结束时写查词事件（spec 2026-12-11「实现契约 B」）。
      attachLookupEventRecorder(container);

      /// BUG-1450：Windows 上没有文本框持焦时解除窗口的 IME 关联，否则中文输入法
      /// 会吞掉每一个按键（引擎把它们报成 physical=0/logical=0），整张快捷键表失效。
      /// 必须在 runApp 之前挂上：install 会立刻同步一次，冷启动第一帧起就生效。
      WindowsImeGuard.install();

      /// BUG-2953：查词浮层自带导航层里开着菜单时，系统返回键只关菜单。observer 按注册
      /// 顺序被询问，必须排在 runApp 里 WidgetsApp 注册的那个之前，否则返回先被根
      /// Navigator 交给页面 PopScope、把浮层连同菜单一起关掉。
      LookupOverlayNavigator.installSystemBackInterceptor();

      StartupTimeline.mark('pre-runapp');

      /// Start the application immediately so the user sees the loading page
      /// rather than a blank white screen while initialisation is in progress.
      runApp(
        UncontrolledProviderScope(
          container: container,
          child: const FushiReaderApp(),
        ),
      );

      StartupTimeline.mark('runApp');

      await _initialiseMain(container, binding);
    },
    topLevelZoneErrorHandler((Object exception, StackTrace stack) {
      /// Log the error. UncaughtZone 是致命级（zone 顶层未捕获），同步 flush 落盘
      /// （TODO-607 P0-1）——这条之后进程往往就终止了，异步 append 来不及写盘。
      ErrorLogService.instance.logFatal('UncaughtZone', exception, stack);
    }),
    // 卡顿黑匣子的深度归因（默认关）：在登记回调时记调用点、执行时计时。钩子常驻、
    // 关着时只多一次判断；开关即时生效（slow_task_tracer.dart）。
    zoneSpecification: SlowTaskTracer.zoneSpecification(),
  );
}

/// runApp 后到第一次 await 之间只登记步骤，不执行异步装配。加载看门狗、
/// 错误页的重试与冷启动共用 AppModel.initialise 的同一条在飞任务。
Future<void> _initialiseMain(
  ProviderContainer container,
  WidgetsBinding binding,
) async {
  final AppModel appModel = container.read(appProvider);
  appModel.startupPreparation
    ..add(() async {
      /// Initialise error log service.
      await ErrorLogService.instance.init();
      final String? fixedRestore = takePlatformFixedRestoreStartupReport();
      if (fixedRestore != null) {
        ErrorLogService.instance.logDataLocationIfChanged(
          'PlatformFixedRestore',
          fixedRestore,
        );
      }
      // 错误钩子在错误日志就绪后立刻装，早于首帧构建与 AppModel 初始化：首帧（根组件
      // initState）与初始化途中的框架 / 平台异常都要落盘（BUG-6040：以前装在 main 末尾，
      // 首帧构建抛错时日志里一个字都没有，用户只看到白屏）。
      /// Capture Flutter framework errors with full details. 只读拒绝先由共用钩子吸收、
      /// 再交宿主原有处理器展示（BUG-5965，[installTopLevelErrorHooks]，入口共用同一份），
      /// 这里只管落盘。
      installTopLevelErrorHooks(
        onFlutterError: (FlutterErrorDetails details) {
          final msg = details.exceptionAsString();
          // BUG-2496：框架自己标 `silent: true` 的错误（图片解码失败等
          // `MultiFrameImageStreamCompleter` 上报的非致命错误）不是崩溃前兆，
          // 只留诊断痕迹（不计入错误计数、不同步 flush），别把一张坏封面记成致命错误。
          if (details.silent) {
            ErrorLogService.instance.logDiagnostic(
              flutterErrorLogSource(details),
              '$msg\n${details.stack}',
            );
            return;
          }
          // TODO-607 P0-1：FlutterError 是致命级，用同步 flush 落盘——若这条错误紧接着把
          // 进程带崩（如 build/layout 期的 native 回调异常），异步 append 来不及写盘。
          ErrorLogService.instance.logFatal(
            flutterErrorLogSource(details),
            msg,
            details.stack,
          );
        },

        /// TODO-607 P0-1：平台/引擎层未捕获的异步错误（platform message handler、
        /// 原生回调、microtask 等）不经 [FlutterError.onError] 也不一定经
        /// [runZonedGuarded] 的 onError——它们走 `PlatformDispatcher.onError`。此前没装
        /// 这个钩子，这类错误对错误日志完全不可见（用户报「错误日志一片空白」的一类
        /// 来源）。装上后用同步 flush 落盘（致命级），返回 true 标记「已处理」，避免
        /// 引擎把它再当未处理崩溃上报。
        onPlatformError: (Object error, StackTrace stack) {
          ErrorLogService.instance.logFatal('PlatformDispatcher', error, stack);
          return true;
        },
      );
      // 这个进程是无界面拉起、在精简入口等过界面的：留一条证据（直接放行不写）。
      final String? headlessLaunchNote = lastHeadlessLaunchOutcome?.describe();
      if (headlessLaunchNote != null) {
        ErrorLogService.instance.logDiagnostic(
          kHeadlessLaunchLogSource,
          headlessLaunchNote,
        );
      }
      for (final String report
          in DurableFileSharedPreferencesStore.drainRecoveryReports()) {
        ErrorLogService.instance.log('SharedPreferences.recovered', report);
      }
      // 统计诊断流水（用户 2026-09-12：导出日志排查阅读速度异常）。StudyClock 在
      // fushi_audio 包里，靠静态 sink 接进来——五个装配点一处不改。
      StartupTimeline.mark('error-log');
      // 下面几步都只依赖错误日志已就绪、彼此独立（各自读写自己的文件 / 通道 / 资源），
      // 并发跑；串行 await 这些小 IO 是首帧之前的纯等待（实测串行时统计诊断 15-21 ms、
      // 变形表 17-29 ms 各自白等一轮）。
    })
    ..parallel(<Future<void> Function()>[
      () => StudyDiagLog.instance.init(),
      // 去屈折规则表（随包资源）：之后新建的词典引擎实例才装得上，须先于
      // AppModel.initialise()。
      () => FushiDicts.preloadTransforms(),
      // 阅读器 JS 引擎源码（assets/reader_engine）：阅读器、查词弹窗、漫画、卡面、
      // 浏览器拼 HTML / 注入脚本都同步读它，须在任何 WebView 宿主建起来之前装好。
      () => ReaderEngineAssets.preload(),
      () => DebugLogService.instance.init(),
      // 状态监测（设置 › 诊断）：只读悬浮小窗偏好；小窗关着时只剩黑匣子的轻量档。
      () => StatusMonitor.instance.init(),
      // 用户 2026-11-29：卡顿黑匣子（默认开）。常驻轻量采样 + 操作轨迹，卡顿落盘到
      // jank_log.txt 并随反馈附带（jank_black_box.dart）。
      () => JankBlackBox.instance.init(),
      // 用户 2026-09-22：视频卡顿 / 查词卡的分析日志。默认关闭（开关在设置 › 诊断），
      // init 只读一次偏好 + 解析日志文件位置，关着时后续全链路零开销。
      () => VideoDiagLog.instance.init(),
      // 原生证据通道（Windows；Linux 只有登记了缓存目录路径的看门狗，BUG-5625）：WGC 帧捕获
      // 生命周期（BUG-209）、present 楔死（BUG-772）、
      // 主线程停泵看门狗（BUG-2588）、智能应用控制 / WDAC 拦截（BUG-5484）……上次运行
      // 留下的记录读后清、按登记表的严重度折进错误日志，随反馈上传。新增一种原生证据只在
      // `diag_channels.dart` 的 kNativeEvidenceChannels 加一项。
      () => foldNativeEvidence(),
      // 上次进程「怎么没的」：会话标记（全平台）+ Android ApplicationExitInfo /
      // onTrimMemory、Windows 崩溃摘要、macOS .ips、iOS MetricKit 的摘要折进错误
      // 日志，随反馈日志上传（Dart 接不到的原生崩溃 / 被系统杀）。
      () => PreviousExitLog.foldIntoErrorLog(),
      // BUG-5576：这里曾经调 flutter_logs 插件的 initLogs。它在 Android 上把
      // 「导出目录」解析成 getExternalFilesDir 根本身，每 3 天冷启动对它
      // deleteRecursively，连外部书库 files/data 一起删光。已整个移除该插件，
      // 错误日志统一走 ErrorLogService；守卫 test/build/no_flutter_logs_guard_test.dart。
    ])
    ..add(() async {
      StudyClock.trace = (String line) =>
          StudyDiagLog.instance.add('clock', line);
      // BUG-4075：周期内存采样写进会话标记（进程 RSS + SRS 原生内核计数），下次启动的
      // 「上次未正常退出」带上崩前几分钟的内存曲线。
      // 帧数 + 可见页面：停着不动时是否仍在逐帧重绘、停在哪一页（BUG-4075 证据缺口 ⑥）。
      StartupTimeline.mark('log-fold');
      UiActivityProbe.install();
      // 开始采样时立即采的那一次要同步读一遍 /proc（各线程 CPU、匿名映射分组…），小米
      // 平板 5 上占启动 60-70 ms：等首帧上屏、入场动效跑完再采（周期采样照旧立即开始）。
      // 启动即闪退由会话标记另行判定，不靠这一次采样。
      JavaHeapProbe.start();
      PreviousExitLog.startMemorySampling(
        firstSampleAfter: binding.waitUntilFirstFrameRasterized.then(
          (_) => waitForUiIdle(),
        ),
        probes: const <MemoryProbe>[
          processRssBreakdownProbe,
          nativeHeapProbe,
          // Java 堆（BUG-5938）：WebView 拦截响应的页图在 Java 堆各拷一份，堆顶满即 OOM 闪退。
          JavaHeapProbe.probe,
          processThreadCountProbe,
          // Windows 没有 anon/file/malloc 分项：私有提交 + 系统内存 / 提交余量；解码图缓存各平台都记。
          windowsMemoryProbe,
          imageCacheProbe,
          srsMemoryProbe,
          srsOpLedgerProbe,
          UiActivityProbe.probe,
          // 漫画页图服务窗口汇总（拍板台 rResx7cznQ）：降采样 / 原图、字节数、原图尺寸、在飞数。
          MangaPageDiag.probe,
          // 原生内存归因（BUG-4075 证据缺口 ⑩）：各线程 CPU、匿名映射分组、malloc 越档详细 dump。
          threadCpuProbe,
          nativeMapsProbe,
          nativeAttributionDumpProbe,
        ],
      );
      nativeAttributionSink = (String text) => ErrorLogService.instance
          .logDiagnostic('NativeAttribution.dump', text);
      // 单次超过 3 s 或读回超过 32 MB 的 SRS 操作另记一条诊断日志（随反馈上传）。
      SrsOpLedger.onHeavy = (String line) =>
          ErrorLogService.instance.logDiagnostic('SrsOpLedger.heavy', line);
      // 同一 bug：启动后在后台量一遍 App 数据根的目录 / 大文件分项，记进诊断日志随反馈上传。
      scheduleStorageFootprintLog();
      // 已死进程留在专属临时根里的会话、桌面旧版本留在共享临时目录里的固定名目录清一次。
      scheduleScratchRootSweep();
      // 闪退报告（crash_report.dart）：上次是崩溃 / 异常退出就记进待报，下次问用户要不要
      // 把日志发给开发者。debug 构建（停 `flutter run` 就是强杀）与集成测试根下不问不发——
      // 测试绝不能往线上反馈服务交东西。
      final Directory? crashReportDir = ErrorLogService.instance.appDirectory;
      if (crashReportDir != null) {
        CrashReporter.instance
          ..attach(
            crashReportDir,
            enabled: !kDebugMode && fushiTestRootPath() == null,
          )
          ..recordVerdict(PreviousExitLog.verdict);
      }

      StartupTimeline.mark('probes');

      // 上次死在初始化完成之前（启动即闪退）：这次的初始化多半还会死、首页出不来，
      // 闪退报告的提示必须在初始化之前出现——在加载页上问、等用户选完再往下走。
      StartupTimeline.mark('flutter-logs');
    })
    ..add(() async {
      await runCrashReportStartupGate(CrashReporter.instance);
    })
    ..add(() async {
      /// Run the heavy initialisation after the first frame has been scheduled.
      /// [AppModel.isInitialised] will flip to true and notify listeners when
      /// done, causing [FushiReaderApp] to navigate from [LoadingPage] to
      /// [HomePage].
      StartupTimeline.mark('crash-gate');
      // 「制卡提示」过滤器是进程级接线，装在这里（与弹窗入口对称），不挂在根组件的
      // State 上。闭包每次现读：此刻偏好还没装载，当场读 prefsRepo 会抛
      // PrefsNotLoadedError（BUG-6040）；制卡结果只在初始化完成后才会出现。
      FushiToast.mineNoticeFilter = (MineToastStatus status) =>
          container.read(preferencesRepositoryProvider).mineNoticeShown(status);
      // 反馈 biLEesNqWb（并入 TODO-2936 的「浏览器」媒体类型绑定）：扩展请求按哪份配置处理
      // ——扩展手动所选 > 「浏览器」绑定 > 跟随 App；都只影响扩展请求、按该配置的只读设置
      // 视图读设置，不切换 App 的激活配置。须在 initialise() 之前注入（server 在其内启动）。
      appModel.browserExtensionHost.browserExtensionProfileApi =
          AppExtensionProfileApi(
            repository: () => container.read(profileRepositoryProvider),
            database: () => appModel.database,
            servicesForView: appModel.syncHost.extensionRequestServicesForView,
          );
      // 扩展所选配置的挖词目标是 Fushi 复习时，卡进那份配置的复习：同一个 srs.db 句柄上按它的
      // uid 取副本（srs_profile_stores.dart），「在复习里打开」的编辑页套那份副本。
      appModel.srsProfileStoresReader = () =>
          container.read(srsProfileStoresProvider);
      // 复习模块关着时用户改的日界：这份配置的复习库下次激活时补写（AppModel.flushPendingDayRollover）。
      // 先加入、后写入：还没定下集合的新设备在复习库激活时（用户写入之前）就有时限地先关联一遍同步位置上已有的集合
      // （SrsSyncScheduler.joinExistingCollection；首次同步没确认时什么都不做，不挡写入）。
      container.read(srsProfileStoresProvider).onActivated = (SrsDbStore s) {
        unawaited(appModel.flushPendingDayRollover(s));
        final SrsAppRuntime? runtime = container.read(srsAppRuntimeProvider);
        if (runtime != null) {
          unawaited(
            runtime.sync.joinExistingCollection().catchError((
              Object e,
              StackTrace stack,
            ) {
              ErrorLogService.instance.log('SrsJoinFirst.activated', e, stack);
              return SrsCollectionJoin.unavailable;
            }),
          );
        }
      };
      appModel.srsProfileNoteOpener = (SrsMiner miner, String noteId) =>
          srsPushProfileNoteEditor(
            appModel.navigatorKey.currentState,
            miner,
            noteId,
          );
      // BUG-5542：Android 辅助进程（`:popup` 查词窗 / 第二块屏面板）只读打开复习库，它们的写入（制卡、覆写、改字段、
      // 删卡）经原生 `SrsWriteRelayService` 转交到这里，在主界面的复习副本上执行（库自己发事件，列表 / 计数随之重读）。
      if (Platform.isAndroid) {
        final SrsWriteRelayHost srsRelayHost = SrsWriteRelayHost(
          resolveMiner: appModel.srsRelayMiner,
        );
        unawaited(
          SrsWriteRelayHostChannel.install(
            execute: srsRelayHost.handle,
          ).catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log('SrsWriteRelayHost.install', e, stack);
          }),
        );
      }
      // BUG-5085：复习库要升级时制卡失败提示上的「打开复习」：与小组件「复习」入口同一条路（切到复习 tab、
      // 退回首页层级，编辑页的 PopScope 照常拦未保存改动）。复习 tab 本身就是升级 / 说明页。
      mineFailureOpenReview = () {
        if (!appModel.moduleVisibility.isEnabled(ModuleId.srs)) return;
        final ExternalMediaNavigation media = ExternalMediaNavigation.instance;
        unawaited(
          media.navigate(() async {
            homeShellTabNotifier.value = HomeTab.srs;
            final NavigatorState? navigator =
                appModel.navigatorKey.currentState;
            if (navigator != null) {
              await unwindToHomeRoute(navigator, media: media);
            }
          }),
        );
      };
      // 「已加入待发队列」提示上的「查看队列」：在主导航器上推待发卡片列表（与 Anki 设置页
      // 「待发卡片」入口同一页）。
      mineQueuedOpenPending = () =>
          openPendingMinesPage(appModel.navigatorKey.currentState);
      // 桌面手柄按钮不是键事件、到不了 app 根的键处理器：global scope「直接做一件事」的
      // 动作（全屏 / AI 助手 / 待发卡片）由 GamepadService 兜底交给同一个执行体。
      appModel.gamepadService.runGlobalCommand = (ShortcutAction action) =>
          runGlobalCommandAction(
            action,
            openAiAssistant: () => openAiAgentFromShortcut(appModel),
            openPendingCards: () =>
                openPendingMinesPage(appModel.navigatorKey.currentState),
          );
    })
    ..add(() async {
      appModel.ankiRepositoryReader = () =>
          container.read(ankiRepositoryProvider);
      appModel.hostMiningRepositoryReader = () =>
          container.read(hostMiningAnkiRepositoryProvider);
    })
    ..add(() async {
      // BUG-3439：原生 TtsChannelHandler 随 Activity 重建（引擎被保留），新 handler
      // 的本地音频库是空的；它挂上时会通知这里重推。必须在 initialise() 之前装。
      TtsChannel.onNativeHandlerAttached(
        appModel.rebindLocalAudioForNativeHandler,
      );

      // BUG-6040：初始化失败（出错页 / 专屏）时 AppModel 的偏好与库都没装载，下面这批
      // 装配一读就抛：以前它们紧跟在 initialise() 后无条件执行，抛出的异常把 main 剩下的
      // 部分（当时排在最后的顶层错误钩子）一起跳过。改成只在初始化成功之后跑一次——首启
      // 成功就地跑；失败后用户在出错页点重试、初始化转成功时再跑。
      void wireAfterInitialised() {
        // 复习模块（SRS，默认关）的常驻装配：模块开着时装上 AnkiConnect 兼容端点、同步
        // 后置步骤与自动优化调度；关着时 provider 为 null，什么也不装（零开销）。开关切换
        // 时 provider 随 srsModuleEnabledProvider 重建 / 销毁。
        StartupTimeline.mark('app-model-init');
        installSrsAppRuntime(container);
        // 拍板 hSZjfrcejt：BUG-5049 修复（6463f4cf00）之前制的小说卡出处存的是音频
        // 匹配坐标，后台按卡上句子在原书里重定位、改写成阅读器坐标（一次性、幂等、
        // 可中断续跑）。
        scheduleCardSourceRelocationMigration(appModel.database);
        // issue #1949：用户打开了「启动 Fushi 时自动启动 Anki」且本机 AnkiConnect
        // 没在监听时拉起 Anki 桌面版；不等它就绪，不阻塞启动。
        unawaited(
          autoLaunchAnkiDesktopOnStartup(
            container.read(ankiRepositoryProvider),
          ),
        );
        // 互联 P2P 隧道（原生库可用才装）：client 选路在直连全失败后经隧道兜底
        // （docs/specs/2026-09-28-interconnect-remote-reach.md §5）。
        installInterconnectP2pClient(SyncRepository(appModel.database));
        // BUG-5068：已配对 host 换了网段（电脑改连手机热点）、存量直连地址全不通时，
        // 选路先在局域网上按 hostId 做一次限时 mDNS 浏览找它的新地址，再建隧道。
        final SyncRepository relocationRepo = SyncRepository(appModel.database);
        final InterconnectLanRelocator relocator = InterconnectLanRelocator(
          ownDeviceId: relocationRepo.getOrCreateDeviceId,
          onBrowseStart:
              appModel.syncHost.syncServerController.registerDiscovery,
          onBrowseEnd:
              appModel.syncHost.syncServerController.unregisterDiscovery,
        );
        appInterconnectLanRelocator = relocator;
        installInterconnectLanRelocation(relocationRepo, relocator.urlsFor);
        // 上一个进程没做完的有声书包导入 / 撤销：按日志放回原样，清掉暂存。
        unawaited(
          recoverAudiobookPackageImports(
            appModel,
            rules: TtsServices.of(
              container.read(preferencesRepositoryProvider),
            ).textRules,
            tasks: MangaAudioPackageTasks.instance,
          ).then((int recovered) {
            if (recovered > 0) refreshShelfAfterAudiobookPackage(container);
          }),
        );
        // BUG-4242：上一个进程上传途中被杀（iOS 挂起 / 内存压力）时，混淆临时目录
        // （与原文件同尺寸，有声书数百 MB）不会经 finally 删掉。启动时认领本进程的
        // 临时槽位，顺带删掉已死进程的槽位（活进程的锁拿不到、不删），并清旧版本留在
        // 系统临时目录根下的 obf_*。失败由 sweepStaleTemps 自己记错误日志。
        unawaited(
          ObfuscatingSyncBackend.sweepStaleTemps().then((int removed) {
            if (removed > 0) {
              debugPrint('[startup] removed $removed stale sync obf temp dirs');
            }
          }),
        );

        // ── 预热 WebView 引擎 ──────────────────────────────────────────────
        // 用户还在看主页/书架时就把冷启动成本吃掉：~500-1500ms。
        // 所有平台都等首帧光栅化 + 主线程空闲后再构造 HeadlessInAppWebView
        // （runWebViewPrewarmWhenIdle）：桌面 WebView2 需要 Flutter view 已挂载；
        // Android 插件在主线程同步初始化 chromium，首帧前跑会把首帧堵死、低端机
        // 8s「no focused window」ANR（反馈 LQhvpnzzkz）。

        // Windows/iOS 弹窗内联资产（popup.html/js/css ~300KB）异步预读：把 4 次
        // 同步读盘从「第一次查词」路径挪到启动空闲期（内部平台门控，其它平台 no-op）。
        unawaited(DictionaryPopupWebViewState.preloadInlinePopupAssets());

        final bool isMobilePlatform = Platform.isAndroid || Platform.isIOS;
        final bool isDesktopPlatform =
            Platform.isWindows || Platform.isLinux || Platform.isMacOS;
        if (shouldPrewarmWebView(
          isMobile: isMobilePlatform,
          isDesktop: isDesktopPlatform,
          lowMemory: appModel.prefsRepo.lowMemoryMode,
        )) {
          unawaited(
            runWebViewPrewarmWhenIdle(
              firstFrameRasterized:
                  WidgetsBinding.instance.waitUntilFirstFrameRasterized,
              whenIdle: waitForUiIdle,
              prewarm: () async {
                // 预热持有的是进程级资源（一个 headless WebView = 一个 chromium
                // renderer 子进程），销毁必须有确定终点，不能只挂在 onLoadStop 这条
                // 成功路径上：回调不来就是永久泄漏一个 renderer，而 renderer 被 OOM
                // kill 且 onRenderProcessGone 无人接管时，Android 默认会连整个 app
                // 进程一起杀（CI Android appSmoke 连续 4 次死于此）。终点交给
                // WebViewPrewarmSession 收口：载入完成 / 载入失败 / renderer 死亡 /
                // 超时兜底，先到者胜、只 dispose 一次。
                late final HeadlessInAppWebView warmup;
                final WebViewPrewarmSession session = WebViewPrewarmSession(
                  disposeWebView: () => warmup.dispose(),
                  onFinished: (String reason) => debugPrint(
                    '[Fushi] WebView engine pre-warm ended: $reason',
                  ),
                );
                try {
                  warmup = HeadlessInAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri('about:blank')),
                    onLoadStop: (controller, url) async {
                      // 100ms 让 onLoadStop 的回调栈先出栈再销毁：这是原实现就有的
                      // 保守做法（桌面 WebView2 上在回调里同步 dispose 曾不稳），
                      // 不是等待载入的重试窗口——真正的终点保证在 session 那边。
                      await Future.delayed(const Duration(milliseconds: 100));
                      await session.finish('loaded');
                    },
                    onReceivedError: (controller, request, error) =>
                        session.finish('load error: ${error.type}'),
                    // 接管 renderer 死亡：Android 侧只要注册了这个回调，
                    // InAppWebViewClient 就返回 true，chromium 不再连坐杀 app 进程。
                    onWebContentProcessDidTerminate: (controller) =>
                        session.finish('webkit content process terminated'),
                    onRenderProcessGone: (controller, detail) => session.finish(
                      'renderer gone (didCrash=${detail.didCrash})',
                    ),
                  );
                  await warmup.run();
                  session.armTimeout();
                } catch (e) {
                  debugPrint('[Fushi] WebView warmup failed (non-fatal): $e');
                  await session.finish('run failed: $e');
                }
              },
            ),
          );
        }

        // TODO-617: start the global lookup overlay trigger on desktop (Windows MVP).
        // After the first frame so the Flutter view / WebView2 host is attached.
        if (isDesktopPlatform) {
          unawaited(
            Future(() async {
              try {
                await WidgetsBinding.instance.endOfFrame;
                // 全局查词覆盖窗（app 外热键 / 鼠标侧键 / 手柄 / 离屏预热都依附它的
                // start()）与 galgame 台词浮窗：门控判据见
                // [startDesktopLookupSurfaces]——覆盖窗只看平台能力，不看查词模块。
                //
                // 「下次启动不再自启」的语义在这里是字面的：两个 start() 都只有单向
                // 闩（`_started`）、生产路径没有 stop，所以关掉 games 模块要到下次
                // 启动才真的不装 galgame 钩子；这正是用户选的「不切断进行中的任务」。
                await startDesktopLookupSurfaces(appModel);
              } on Exception catch (e, st) {
                // 🔴 这里以前只有 debugPrint —— release 构建下它**无处可去**。于是这一整段
                // 桌面查词启动链（全局查词覆盖窗 / galgame 台词浮窗）里任何一步抛异常，
                // 都会静默地把后面全部跳过：用户看到的是"某个功能
                // 就是不工作"，日志里一个字都没有。真机上正因为这个，galgame 台词浮窗控制器
                // 没启动这件事查了很久才定位到。落盘记录，别再让启动失败无声无息。
                glog('startup: global lookup chain FAILED (non-fatal): $e');
                glog('startup: stack: $st');
                debugPrint(
                  '[Fushi] global lookup start failed (non-fatal): $e',
                );
              }
            }),
          );
        }

        // galgame helper 与 Magpie 都只从 Windows 主包随附归档安装（BUG-1196 / BUG-1292）。
        // 版本与 app 强绑定：要新组件就更新 Fushi。不要恢复后台静默下载或旧包联网兜底。
      }

      appModel.runAfterFirstInitialise(wireAfterInitialised);
    });
  await appModel.initialise();
}

/// Encapsulates theming, spacing and other configurable options pertaining to
/// the entire app, with some parameters dependent on the [AppModel].
/// 桌面退出看门狗时长（退出中的进程最长存活时间）。Windows / Linux runner 等「正在
/// 退出的旧实例」的上界必须不小于它，守卫测试经此读出推导值与 runner 常量比对。
@visibleForTesting
Duration get desktopExitWatchdogTimeout =>
    _FushiReaderAppState._exitWatchdogTimeout;

class FushiReaderApp extends ConsumerStatefulWidget {
  /// Initialises an instance of the app.
  const FushiReaderApp({super.key});

  @override
  ConsumerState<FushiReaderApp> createState() => _FushiReaderAppState();
}

class _FushiReaderAppState extends ConsumerState<FushiReaderApp>
    with
        WidgetsBindingObserver,
        WindowListener,
        StateResourceScope<FushiReaderApp> {
  final navigatorKey = GlobalKey<NavigatorState>();
  bool _isMainIntent = true;

  /// Android「用其他应用打开」/ 分享进来的书（拍板台 oeJzVRQ9p1）：原生复制好的副本
  /// 从这里取，走与桌面 open-with 同一条 [_routeExternalBook]。
  final AndroidOpenWithInbox _openWithInbox = AndroidOpenWithInbox();

  /// 守卫：确保外部打开的视频只被打开一次（[build] 可能多次重建）。
  bool _externalVideoHandled = false;
  bool _externalBookHandled = false;

  /// BUG-1666：同上——`fushi://lookup` 深链查词只触发一次。
  bool _lookupDeepLinkHandled = false;

  /// 初始化完成后补发一次待发制卡 / 补一次 Anki 同步（桌面冷启动不一定有
  /// resumed 生命周期事件）。只触发一次。
  bool _startupPendingMinesFlushed = false;
  bool _startupFeedbackChecked = false;

  /// 服务端按构建信息下发的通知：初始化完成后的首次根 build 创建（只此一份），首帧后
  /// [NoticeFeed.start]，[dispose] 释放。[NoticeLayer] 挂在 MaterialApp.builder 里，
  /// 覆盖所有路由。
  NoticeFeed? _noticeFeed;

  /// Notices for links media tracking made by itself ([TrackingAutoLinkNotices]).
  TrackingAutoLinkNotices? _trackingAutoLinks;

  /// Discord 动态（[startDiscordPresence]；非桌面端 / 未配置应用 ID 时为 null）。
  DiscordPresenceHandle? _discordPresence;

  void _listenTrackingAutoLinks() {
    if (_trackingAutoLinks != null) return;
    final AppModel appModel = ref.read(appProvider);
    _trackingAutoLinks = TrackingAutoLinkNotices(
      links: appModel.mediaTrackingService.autoLinks,
      messenger: appModel.scaffoldMessengerKey,
      onReview: () {
        final BuildContext? navContext = appModel.navigatorKey.currentContext;
        if (navContext == null || !navContext.mounted) return;
        unawaited(
          openTrackingPage(
            navContext,
            service: appModel.mediaTrackingService,
            database: appModel.database,
            openSeriesCard: trackingSeriesCardOpener(appModel),
            initialTab: TrackingPageTab.linked,
            onOpenSettings: () {
              final NavigatorState? navigator =
                  appModel.navigatorKey.currentState;
              unawaited(
                navigator?.push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsDetailPage(
                      destination: buildMediaTrackingDestination(),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  /// 长按 app 图标点下的快捷方式（`fushi://shortcut/<id>`）。冷启动时 URL 比
  /// `initialise()` 先到，而 HomePage.initState 会把 [homeShellTabNotifier]
  /// 重置成启动 tab，所以先排队，等 home 挂载后的首帧再落地。
  late final AppShortcutQueue _appShortcuts = AppShortcutQueue(
    isActive: () => mounted,
    run: _runAppShortcut,
  );

  /// 桌面小组件 / 控制中心控件点按的深链（`fushi://widget/...`，Android 与 Apple 同一套
  /// 语法），冷启动排队同上。
  late final WidgetLinkQueue _widgetLinks = WidgetLinkQueue(
    isActive: () => mounted,
    prepare: (WidgetLink link) => prepareWidgetProfile(link, ref),
    run: _runWidgetLink,
  );

  /// 排行榜分享页「在 Fushi 中打开」的深链（`fushi://leaderboard/user|work/<id>`），
  /// 冷启动排队同上。
  late final LeaderboardDeepLinkQueue _leaderboardLinks =
      LeaderboardDeepLinkQueue(
        isActive: () => mounted,
        run: _runLeaderboardLink,
      );

  /// 官网年度总结页「用 Fushi 打开」的深链（`fushi://wrapped?…`），冷启动排队同上。
  late final YearWrappedLinkQueue _yearWrappedLinks = YearWrappedLinkQueue(
    isActive: () => mounted,
    run: (YearWrappedLink link) => runYearWrappedLink(link, ref),
    exclusive: true,
  );

  /// 浏览器扩展「在 Fushi 中生成字幕」的深链（`fushi://subtitles/generate?…`，拍板台
  /// Cw5paA2akm），冷启动排队同上。落地要落库、开播放页，跑完再看下一条。
  late final DeferredLinkQueue<SubtitleGenerateLink> _subtitleGenerateLinks =
      DeferredLinkQueue<SubtitleGenerateLink>(
        isActive: () => mounted,
        run: (SubtitleGenerateLink link) =>
            openSubtitleGenerateLink(link, ref.read(appProvider)),
        exclusive: true,
      );

  /// 桌面小组件的快照采集 / 推送（Android / iOS / macOS 同一份 JSON）；其余平台整个不工作。
  late final WidgetSnapshotSource _widgetSnapshots = WidgetSnapshotSource(
    ref: ref,
    isActive: () => mounted,
  );
  bool _widgetSnapshotsStartScheduled = false;

  bool _sourceNavigationScheduled = false;
  bool _sourceNavigationRunning = false;
  String? _openingCardSourceUrl;

  /// TODO-904 P0 回归：Windows 单实例守卫下，第二实例（文件关联 / 拖到 exe / CLI
  /// `fushi.exe "%1"`）不会自己起窗口，而是把视频路径经 WM_COPYDATA 转交首实例
  /// （见 `windows/runner/external_video_handoff.*` + `flutter_window.cpp`）。首实例
  /// 经此 MethodChannel 收到 `openExternalVideo`，复用现有 [_openExternalVideo]
  /// 打开链路。Linux 同一条通道：GTK runner 以 GApplication 单实例注册到会话
  /// D-Bus，第二次启动的 argv 经 `command-line` 信号落到首实例再推过来（见
  /// `linux/runner/my_application.cc`）。macOS 走 `source_urls` 事件流与系统
  /// open-file 事件，不注册本通道。
  static const MethodChannel _externalVideoChannel =
      FushiChannels.externalVideo;

  /// TODO-1092: Windows 系统强调色/主题色实时变更通知 channel。runner 侧
  /// （`windows/runner/flutter_window.cpp` 的 MessageHandler）收到
  /// WM_DWMCOLORIZATIONCOLORCHANGED / WM_SETTINGCHANGE("ImmersiveColorSet") /
  /// WM_THEMECHANGED 后经此 channel 推 `onSystemColorChanged`，Dart 侧据此调
  /// [AppModel.refreshSystemPalette] 让动态取色实时刷新（不再等生命周期 resumed）。
  static const MethodChannel _systemThemeChannel = FushiChannels.systemTheme;

  /// 去抖：一次系统色变更常连发多条 Win32 广播（DWM + ImmersiveColorSet +
  /// THEMECHANGED），合并到一次 [AppModel.refreshSystemPalette]，避免同一变更重复
  /// 取色 + notifyListeners 抖动。
  Timer? _systemColorRefreshDebounce;

  /// 守卫：退出清理（停 Bonsoir 事件源）只跑一次，避免 [onWindowClose] 与
  /// [didChangeAppLifecycleState] 的 `detached` 兜底重复触发。
  bool _shutdownStarted = false;

  /// 桌面本机控制通道（`fushi_cli` 的服务端，见 [_startCtlServer]）。
  CtlServer? _ctlServer;

  /// 退出链各步的超时预算。看门狗时长由它们**推出**（[_exitWatchdogTimeout]），
  /// 给哪一步加超时 / 放宽超时，必须同时进这张表。
  static const Duration _exitPlacementSaveTimeout = Duration(milliseconds: 800);
  static const Duration _exitHideTimeout = Duration(milliseconds: 300);
  static const Duration _exitBonsoirStopTimeout = Duration(milliseconds: 1500);
  static const Duration _exitCtlStopTimeout = Duration(milliseconds: 500);
  static const Duration _exitLocalServerStopTimeout = Duration(seconds: 2);
  static const Duration _bookExitDrainTimeout = Duration(seconds: 5);

  /// 退出总预算（看门狗）。窗口在 flush 开始前就已隐藏，这个上界只决定「进程最多在
  /// 后台多待多久」，不影响用户看到的关闭速度。过去拍了个 6s，比各步超时之和（~11s）
  /// 还短：慢网 / 慢盘时看门狗先到点、关库被截断，且到点直接 exit 不标 clean，下次
  /// 启动被当成闪退上报。现在 = 各串行阶段预算之和 + 余量；到点经
  /// [AppExitCoordinator.terminate] 结束（标 clean，terminatedBy=exitWatchdog）。
  static final Duration _exitWatchdogTimeout =
      AppExitCoordinator.watchdogTimeoutFor(<Duration>[
        _exitPlacementSaveTimeout,
        _exitHideTimeout,
        AppExitCoordinator.parallelBudget(<Duration>[
          _exitBonsoirStopTimeout,
          ExitFlushRegistry.perCallbackTimeout,
          _exitCtlStopTimeout,
          _exitLocalServerStopTimeout,
        ]),
        _bookExitDrainTimeout,
        _closeDatabaseOnExitTimeout,
        WindowsNativePreExit.prepareTimeout,
      ]);

  /// 关库上界。数据根迁移路径（`data_root.part.dart`）早就有这层保护，退出路径一直
  /// 缺；WAL 崩溃安全，超时放行只损失一次 checkpoint，不损失已提交的数据。
  static const Duration _closeDatabaseOnExitTimeout = Duration(seconds: 3);

  final AndroidViewLifecycle _androidViewLifecycle = AndroidViewLifecycle();

  /// 守卫：Windows 安装器 handoff reconcile 的 post-frame 调度只挂一个。
  bool _windowsUpdateHandoffScheduled = false;

  /// TODO-1260：启动加载「看门狗」。裸 loading 分支（[!appModel.isInitialised]）此前只有
  /// 一个**无超时**的 [CircularProgressIndicator]——若 `initialise()` 因某早期 IO（掉线
  /// 数据根盘的 stat / 目录创建）永不返回，就无限转圈、无任何逃生口（TODO-1260「偶发
  /// 无限加载」根因之一）。看门狗在进入裸加载态时启动，超过 [_loadingWatchdogTimeout]
  /// 仍未初始化完成就翻 [_loadingTimedOut]，加载分支改渲染「耗时超预期 + 说明 + 重试」
  /// 逃生 UI，消除「无 escape」的结构缺陷（Layer 1/2 的数据根超时降级是主修，这层是
  /// 兜底：任何未预见的启动挂起都有可点的出口，而非死转圈）。
  static const Duration _loadingWatchdogTimeout = Duration(seconds: 20);
  Timer? _loadingWatchdog;
  bool _loadingTimedOut = false;
  bool _startupFrameReleaseScheduled = false;
  bool _initialThemePresented = false;
  bool _initialThemeRestoreScheduled = false;

  /// BUG-772：present-watchdog 超时（比 20s 裸加载看门狗更长，确认是硬故障而非 IO 慢）。
  static const Duration _presentWatchdogTimeout = Duration(seconds: 30);

  /// 守卫：Windows 安装器 handoff marker 只在拿到真实 Navigator 后 reconcile 一次。
  bool _windowsUpdateHandoffChecked = false;

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// 热重载（debug）后丢弃设置 schema 缓存。schema 树按 locale 缓存，改
  /// `settings_schema_*.dart` 的树结构（增删项 / 改分区）不会改变 locale，缓存
  /// 命中会让热重载看不出效果；这里在每次 reassemble 时复位。仅 debug 触发。
  @override
  void reassemble() {
    super.reassemble();
    resetSettingsSchemaCache();
  }

  @override
  void initState() {
    super.initState();
    UserExitGate.install(_userExitGate);

    // 壳层副作用不在 build 里跑：订阅一次，输入（根组件进入 / 回到正常界面、界面语言、
    // 新手引导、模块开关）变了才触发；「关闭到托盘」按键订阅。订阅随本 State 一起撤。
    ref.listenManual<Object?>(rootShellInputsProvider, (
      Object? _,
      Object? next,
    ) {
      if (next != null) _syncShellIntegrations();
    }, fireImmediately: true);

    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    listenTo(crashReportStartupPrompt, _onCrashReportStartupPrompt);
    // 跨设备中转收到新卡（本机是落地设备）→ 补发，见 [PendingMineRelay.arrivals]。
    ownSubscription(
      PendingMineRelay.arrivals.listen((_) => _flushPendingMines()),
    );
    // BUG-772：仅 Windows 挂 present-watchdog——runApp 后 30s 仍无一帧 rasterize
    // （firstFrameRasterized==false）判定 raster/present 楔死（快速进出视频的
    // libmpv/ANGLE/WGC churn 污染进程共享 D3D device），落盘取证 + 一次性自动重启。
    // 这是 UI-isolate 看门狗（逃生 UI 同样送不上屏）够不着的 present 层兜底。
    if (Platform.isWindows) {
      final PresentWatchdog watchdog = PresentWatchdog(
        timeout: _presentWatchdogTimeout,
        isFirstFrameRasterized: () =>
            WidgetsBinding.instance.firstFrameRasterized,
        onStall: _onPresentStall,
      );
      watchdog.watchFirstFrame(
        WidgetsBinding.instance.waitUntilFirstFrameRasterized,
        () {
          final File? marker = PresentStallLog.resolveMarkerFile();
          if (marker != null) PresentStallLog.clearRestartMarker(marker);
        },
      );
      onTeardown(watchdog.disarm);
    }
    // 桌面端监听原生窗口关闭：配合 main() 里的 setPreventClose(true)，在引擎拆除前
    // 停掉 Bonsoir mDNS 事件源（TODO-036）。
    if (_isDesktop) {
      windowManager.addListener(this);
      onTeardown(() => windowManager.removeListener(this));
    }
    // Windows 托盘图标：菜单动作、「关闭到托盘」回调。菜单内容在根 build 里推。
    DesktopTray.instance.attach(
      onEntry: (DesktopTrayEntry entry) => unawaited(_runTrayEntry(entry)),
      onHiddenToTray: _onHiddenToTray,
      onCloseRequested: () => unawaited(_chooseTrayAction()),
    );
    onTeardown(DesktopTray.instance.detach);
    // BUG-2259：macOS 的「退出应用」不是「关窗口」。window_manager 的
    // setPreventClose(true) 只拦 NSWindow 的 windowShouldClose:（点红叉），而
    // ⌘Q / 菜单「退出 Fushi」/ Dock 右键退出 走的是 NSApplication 的
    // applicationShouldTerminate:——它完全不经过 [onWindowClose]，于是整条
    // [_flushAndExitForWindowClose]（窗口几何落盘 → ExitFlushRegistry 把活跃
    // 阅读/听书/观看页尚未落库的位置与统计写穿 → 关书同步 drain → close
    // database 做 WAL checkpoint）在 macOS 上最常用的退出方式下**一次都不跑**。
    // 结果：阅读位置只剩 500ms 去抖那一档、有声书位置只剩「整秒变化」那一档、
    // 阅读统计段落（StudyClock / ReadUnitLedger）整段丢失。
    //
    // AppLifecycleListener.onExitRequested 正是 applicationShouldTerminate: 在
    // Dart 侧的落点（engine 的 FlutterAppDelegate 把该 selector 转成
    // System.requestAppExit，framework 再派发给已注册的监听者），且系统会**等**
    // 我们的 Future 完成后才终止进程——这正是 flush 需要的「退出前还活着」窗口。
    // 只在 macOS 注册：Windows/Linux 的关闭信号已由 window_manager 的
    // preventClose 完整覆盖，两条路同时挂只会让同一次退出跑两遍（虽有
    // _shutdownStarted 幂等守卫，但没有收益）。
    if (Platform.isMacOS) {
      final AppLifecycleListener exitRequestListener = AppLifecycleListener(
        onExitRequested: _handleExitRequested,
      );
      onTeardown(exitRequestListener.dispose);
    }
    if (Platform.isWindows || Platform.isLinux) {
      _externalVideoChannel.setMethodCallHandler(_handleExternalVideoChannel);
      onTeardown(() => _externalVideoChannel.setMethodCallHandler(null));
    }
    if (Platform.isWindows) {
      _systemThemeChannel.setMethodCallHandler(_handleSystemThemeChannel);
      onTeardown(() => _systemThemeChannel.setMethodCallHandler(null));
    }
    registerAppOpContext(
      OpContext(
        ref: ref,
        focusMainWindow: _isDesktop ? _focusMainWindowForCtl : null,
        ingestExternalVideo: _ingestExternalVideo,
      ),
      buildInProcessInvoker: buildInProcessOpInvoker,
    );
    // AI 库管家：自动路径与设置页经这里拿进程级编排器（它依赖操作上下文，不能由
    // 大环里的 AppModel 直接 import）。
    registerAppLibraryCurator();
    // AI 管库自动复查（流水线之后起无人值守的助手会话，spec 2026-11-22 §7）。
    registerAppLibraryAgentReviewer();
    FushiToast.navigatorKey = ref.read(appProvider).navigatorKey;
    // 加密归档（zip / 7z / rar）导入的口令来源：所有走归档解包的导入入口共用。
    ArchivePasswords.provider = AppArchivePasswordProvider.forNavigator(
      ref.read(appProvider).navigatorKey,
    );
    // 制卡去向选择（拍板台 pr5045a）：只有主进程的前台界面能问。
    MiningDestinationChooser.instance.asker = miningDestinationAskerFor(
      ref.read(appProvider).navigatorKey,
    );
    installAnkiVideoTemplateFallbackNotice(
      navigatorKey: ref.read(appProvider).navigatorKey,
      prefs: () => ref.read(preferencesRepositoryProvider),
    );
    // 制作任务失败 / 完成但有静音占位时的全局提示（挂到唯一的制作队列上）。
    bindMangaAudioPageUpdates(ref.read(appProvider));
    registerTtsRenderJobNotices(
      prefs: () => ref.read(preferencesRepositoryProvider),
    );
    installFushiApiPortConflictNotice(
      navigatorKey: ref.read(appProvider).navigatorKey,
      conflictPort: ref
          .read(appProvider)
          .browserExtensionHost
          .fushiApiStartupPortConflict,
    );
    // 桌面 Mihon sidecar 是无头 JVM，被 Cloudflare 拦下时由宿主弹 WebView 解题；
    // Android 有自己的 CloudflareChallengeActivity，不走这条。
    if (MihonRuntimeFactory.usesDesktopSidecar) {
      installMihonCloudflareResolver(ref.read(appProvider).navigatorKey);
    }
    // 发现页直链下载撞上下载网关的人机验证（BUG-4354）时，由宿主弹 WebView 解题。
    installDownloadGatewayChallengeSolver(ref.read(appProvider).navigatorKey);

    if (Platform.isAndroid) {
      schedulePostFrame((_) async {
        intents.ReceiveIntent.getInitialIntent().then(
          (intent) => handleIntent(intent: intent, isInitial: true),
        );
        ownSubscription(
          intents.ReceiveIntent.receivedIntentStream.listen(
            (intent) => handleIntent(intent: intent, isInitial: false),
          ),
        );
        unawaited(
          _openWithInbox.start(
            onBook: _routeExternalBook,
            onRejected: (String? name) => FushiToast.show(
              msg: t.external_book_open_failed(name: name ?? '?'),
              severity: ToastSeverity.error,
            ),
          ),
        );
      });
    }
    if (Platform.isMacOS) {
      // 原生侧只转交 Fushi 自己认的 host（卡片出处 + 小组件 / 菜单栏链接，见
      // macos/Runner/AppDelegate.swift），统一走 [handleIncomingUrl] 分流。
      ownSubscription(
        SourceUrlChannel.urls.listen(
          (String url) => handleIncomingUrl(data: url, isInitial: false),
        ),
      );
    }
    if (Platform.isIOS) {
      schedulePostFrame((_) async {
        IosUrlEventChannel.getInitialUrl().then(
          (url) => handleIncomingUrl(data: url, isInitial: true),
        );
        ownSubscription(
          IosUrlEventChannel.urls.listen(
            (url) => handleIncomingUrl(data: url, isInitial: false),
          ),
        );
      });
    }
    // 以下异步任务起跑就撤不回来，放在同步装配全部完成之后（BUG-5604）。
    if (Platform.isLinux) {
      // BUG-3089：处理器挂上之前 runner 收到的二次启动参数在它那边排队，这里
      // 通知它冲出来；不排队的话处理器注册前只有 ChannelBuffers 的 1 条容量，
      // 首启加载期间连续转交，前一个会被挤掉。
      unawaited(
        LinuxExternalOpenChannel.notifyHandlerReady(_externalVideoChannel),
      );
    }
    if (_isDesktop) {
      // 起好时本 State 已挂载失败 / 已 dispose 则当场停掉（[resourcesReleased]）。
      unawaited(_startCtlServer());
    }
  }

  /// BUG-2459：引擎默认 deep linking 会把 `fushi://ankiFetch` 这类 x-callback
  /// 回跳再推成 `pushRouteInformation`，`WidgetsApp` 据此 `pushNamed('/')` 在
  /// 设置页上面又压一个 HomePage（用户看到「跳回主页」）。本 observer 在
  /// `WidgetsApp` 之前注册，先答 true 把这条推送截断；真正的 URL 处理仍由各平台
  /// 通道送进 [handleIncomingUrl]。理由与边界见 [swallowEngineDeepLinkRoute]。
  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    return swallowEngineDeepLinkRoute(routeInformation);
  }

  /// 启动后与回到前台时看一眼开发者有没有回复本机未结案的反馈（节流 / 无未结案不发
  /// 请求，见 [FeedbackReplyNotifier]）。只在主 app 入口：弹窗词典 / 悬浮词典是别的
  /// entry point，不经这里。有新进展就弹一次应用内提示；顺带同步移动端的后台检查
  /// 排程（全部结案了就撤掉），桌面起运行中的定时检查。
  Future<void> _checkFeedbackReplies() async {
    final FeedbackReplyAlerts alerts = ref.read(feedbackReplyAlertsProvider);
    final FeedbackReplyCheck result = await alerts.checker.check();
    unawaited(alerts.syncSchedule());
    _startFeedbackReplyPolling();
    if (result.announce) _showFeedbackReplyNotice(result.unseen);
  }

  void _showFeedbackReplyNotice(int count) {
    if (!mounted) return;
    final BuildContext? navContext = ref
        .read(appProvider)
        .navigatorKey
        .currentContext;
    if (navContext != null && navContext.mounted) {
      showFeedbackReplyNotice(navContext, count);
    }
  }

  /// iOS 远程推送（feedback_push.dart）：点推送 → 直达那条反馈；前台收到推送 → 立刻
  /// 刷新一次进度（红点）。系统横幅照常由 iOS 弹，被推送覆盖的反馈不再弹应用内提示。
  /// 冷启动由推送拉起时先取回那一次点击。只挂一次。
  final List<StreamSubscription<String>> _remotePushSubs =
      <StreamSubscription<String>>[];

  void _listenRemotePush() {
    final RemotePushPlatform push = ref.read(remotePushPlatformProvider);
    if (!push.supported || _remotePushSubs.isNotEmpty) return;
    _remotePushSubs
      ..add(push.taps.listen((String id) => unawaited(_openPushedFeedback(id))))
      ..add(
        push.foregroundPushes.listen((String _) async {
          final FeedbackReplyCheck result = await ref
              .read(feedbackReplyNotifierProvider)
              .check(force: true);
          if (result.announce) _showFeedbackReplyNotice(result.unseen);
        }),
      );
    unawaited(
      push.takeLaunchFeedbackId().then((String? id) async {
        if (id != null) await _openPushedFeedback(id);
      }),
    );
  }

  Future<void> _openPushedFeedback(String feedbackId) async {
    if (!mounted) return;
    final BuildContext? navContext = ref
        .read(appProvider)
        .navigatorKey
        .currentContext;
    if (navContext == null || !navContext.mounted) return;
    await openFeedbackTicket(navContext, feedbackId);
  }

  /// 桌面运行中（含最小化 / 托盘）的反馈回复定时检查；移动端交给系统后台任务。
  Timer? _feedbackReplyTimer;

  void _startFeedbackReplyPolling() {
    if (!feedbackReplyDesktopPolling || _feedbackReplyTimer != null) return;
    _feedbackReplyTimer = Timer.periodic(
      kFeedbackReplyPollInterval,
      (_) => unawaited(_feedbackReplyTick()),
    );
  }

  /// 窗口在前台 → 应用内提示；不在（最小化 / 失焦 / 托盘）→ 系统通知（开关关着时
  /// [FeedbackReplyAlerts.tick] 什么都不做）。
  Future<void> _feedbackReplyTick() async {
    final bool foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final ({FeedbackReplyDelivery delivery, FeedbackReplyCheck result}) r =
        await ref
            .read(feedbackReplyAlertsProvider)
            .tick(foreground: foreground);
    if (r.delivery == FeedbackReplyDelivery.inApp) {
      _showFeedbackReplyNotice(r.result.unseen);
    }
  }

  /// 回到前台补发待发制卡队列：桌面 / Android 上连续补发；AnkiMobile 只有在用户
  /// 点过「全部发送」的会话里才发下一张（每张卡 `x-success` 跳回都会走到这里）。
  void _flushPendingMines() {
    if (!ref.read(appProvider).isInitialised) return;
    // 「Anki 同步客户端」后端：上次没同步成功（离线等）的卡留在它自己的日志里，
    // 回到前台补一次。没登录时 syncNow 在读账号那一步就停，不会拉起 helper。
    final PlatformServices platform = ref.read(platformServicesProvider);
    if (platform.useAnkiSyncClient) platform.ankiSyncSession?.scheduleSync();
    final BaseAnkiRepository chain = ref.read(ankiRepositoryProvider);
    final PendingMiningAnkiRepository? repo = pendingQueueLayerOf(chain);
    if (repo == null) return;
    // 补发失败只影响那几张待发卡（它们留在队列里），不能冒泡成未处理异常。
    // 自动补发不报张数，但送达的卡带回的提示（如「保存到」被主机退回默认）必须让用户看到：
    // 这条路径上没有别的结果提示能挂它（BUG-4287）。
    unawaited(
      repo.flush(chain: chain).then((PendingFlushReport report) {
        final String? notice = report.notice;
        if (notice != null) {
          FushiToast.show(msg: notice, severity: ToastSeverity.warning);
        }
      }, onError: (Object _) {}),
    );
  }

  /// BUG-4289：安卓的查词弹窗是另一个进程，它写进库的偏好（「保存到」被主机退回默认）
  /// 主进程缓存看不见，回前台时重读。其它平台弹窗与主界面同进程，无需重读。
  Future<void> _reloadPopupWrittenPrefs() {
    if (!Platform.isAndroid) return Future<void>.value();
    return ref
        .read(popupDictionaryEntryProvider)
        .reloadPopupWrittenPrefs()
        .then<void>(
          (void _) {},
          onError: (Object e, StackTrace s) => ErrorLogService.instance.log(
            'main.reloadPopupWrittenPrefs',
            e,
            s,
          ),
        );
  }

  /// 制卡去向定下来（在去向选择里选了，或在设置里改了）→ 放行去向没定时冻结的卡
  /// （拍板台 pr5205b，[PendingMiningAnkiRepository.flush]）。订阅去向的唯一来源
  /// [miningDestinationProvider]（它按键监听去向读的每个偏好）。
  ///
  /// 只在首次初始化完成后挂一次（启动那条首帧回调里），之后直接读偏好、不按装载状态改道：
  /// 偏好仓库一经装载，换库窗口里读到的仍是上一代已装载的值（[AppModel.prefsRepo]）。
  void _listenMiningDestinationDecided() {
    ref.listenManual<MiningDestination>(miningDestinationProvider, (
      MiningDestination? previous,
      MiningDestination next,
    ) {
      if (previous is ChoicePendingDestination &&
          next is! ChoicePendingDestination) {
        _flushPendingMines();
      }
    });
  }

  /// 之前有制卡在没法弹窗的入口（应用外悬浮窗、后台、操作目录）因为制卡去向没选被拦下：
  /// app 回到前台 / 启动完成时主动问一次（拍板台 pr5045a，[MiningDestinationChooser.promptIfDue]）。
  /// 只在初始化完成之后调（回前台那条路径在初始化门里，启动那条在首页首帧之后）。
  void _promptMiningDestinationIfDue() {
    final AppModel app = ref.read(appProvider);
    unawaited(
      MiningDestinationChooser.instance
          .promptIfDue(app, ref.read(preferencesRepositoryProvider))
          .catchError(
            (Object e, StackTrace s) => ErrorLogService.instance.log(
              'main.promptMiningDestinationIfDue',
              e,
              s,
            ),
          ),
    );
  }

  /// 系统要内存时放掉统计事实面缓存（可随时重算的派生，见
  /// [StatFactsService.maxEntries] 的常驻上限）。放缓存与库开没开无关，不问装载状态。
  @override
  void didHaveMemoryPressure() => StatFactsService.releaseAllCached();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 小组件快照：进后台前补发一次最新数字（读完一本书 / 刷完卡回桌面就是最常见的
    // 时刻），回前台再对一次（跨日 / 外部同步）。必须排在 Android 早返回之前。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      unawaited(_widgetSnapshots.refreshNow());
    }
    if (state == AppLifecycleState.resumed) {
      ref.read(appProvider).refreshSystemPalette();
      _flushPendingMines();
      // 还没初始化完：偏好还没装载、反馈仓库还没建，初始化本身就读最新的，这一次不补。
      if (ref.read(appProvider).isInitialised) {
        // 弹窗进程写的「下次打开时问制卡去向」要先按行读进来，再看要不要问。
        unawaited(
          _reloadPopupWrittenPrefs().then(
            (_) => _promptMiningDestinationIfDue(),
          ),
        );
        unawaited(_checkFeedbackReplies());
        // 自动备份：回前台查一次到期（移动端 app 不在后台跑，错过的这里补）。
        ref.read(appProvider).autoBackup.onResumed();
      }
      if (Platform.isIOS) {
        unawaited(
          _consumeAnkiMobileInfoReturn(AnkiMobileInfoReturnTrigger.appResumed),
        );
      }
      return;
    }
    if (Platform.isAndroid) {
      // BUG-2280: AudioServiceActivity can detach while its cached engine
      // survives. A new Activity must retain that engine's DB and services.
      unawaited(_androidViewLifecycle.handleState(state));
      return;
    }
    // `detached` = the app is about to be terminated (the engine is detaching
    // from the view). Tear down Bonsoir's mDNS event sources here as a fallback
    // for platforms/paths that don't go through window_manager's onWindowClose.
    // Best-effort (the callback isn't awaited by the framework): the primary,
    // guaranteed path on desktop is [onWindowClose] under setPreventClose(true).
    if (state == AppLifecycleState.detached) {
      unawaited(_flushAndCloseForLifecycleDetach());
    }
  }

  /// BUG-2259：macOS「退出应用」（⌘Q / 菜单退出 / Dock 右键退出）的落点。
  ///
  /// 与 [onWindowClose] 走**同一条**退出链——两者的语义要求完全一样（把还没落库
  /// 的阅读位置 / 有声书位置 / 阅读统计写穿，再 checkpoint 关库），差别只在原生
  /// 侧由哪个 selector 触发。复用同一个方法而不是复制一条精简版，是为了让
  /// 「关窗口能保住的数据，⌘Q 也一定保得住」成为结构性事实，而不是靠两处实现
  /// 各自记得同步。[_flushAndExitForWindowClose] 自带 [_shutdownStarted] 幂等
  /// 守卫，⌘Q 与红叉竞发也只会跑一遍。
  ///
  /// 正常情况下这个方法不返回：链尾的 `exitApp()` 就把进程终止了。真返回时
  /// （exitApp 未能杀掉进程，或 flush 已由另一条路径跑过）答 [AppExitResponse.exit]
  /// 放行系统的终止流程——退出请求绝不能被我们卡住变成「⌘Q 关不掉」。
  ///
  /// 有不可中断的任务时先经 [_userExitGate]，用户选「继续」就答 cancel；系统关机 / 注销
  /// 不问，否则会把整台机器的关机拦下来。
  Future<AppExitResponse> _handleExitRequested() async {
    if (!_shutdownStarted &&
        _userExitGate.needsConfirmation &&
        !await WindowCaptionChannel.isSystemSessionEnding() &&
        !await _userExitGate.confirm()) {
      return AppExitResponse.cancel;
    }
    await _flushAndExitForWindowClose();
    return AppExitResponse.exit;
  }

  /// 桌面原生窗口关闭信号（main() 已 setPreventClose(true) → 窗口不会自己关）。
  /// 退出期先切断 Bonsoir 事件源（TODO-036 防崩），flush 数据后 exit(0) 快杀，
  /// 不再同步拆引擎（TODO-086）。详见 [_flushAndExitForWindowClose]。
  @override
  void onWindowClose() async {
    // Windows 上安装器 / taskkill 的裸 WM_CLOSE 也落到这里：它们等着进程让位，不能弹框。
    final bool userGesture =
        !Platform.isWindows || DesktopTray.instance.takeUserCloseGesture();
    await _exitForWindowClose(userInitiated: userGesture);
  }

  Future<void> _exitForWindowClose({required bool userInitiated}) async {
    if (_shutdownStarted) return;
    if (userInitiated && !await _userExitGate.confirm()) return;
    await _flushAndExitForWindowClose();
  }

  /// 用户发起的退出都先过这一关（关窗口、⌘Q / 菜单、托盘退出）；安装更新、重启这些不在
  /// 本 State 里的入口经 [UserExitGate.confirmExit] 用同一个。
  late final UserExitGate _userExitGate = UserExitGate(
    promptContext: () => _promptContext,
    revealWindow: DesktopLookupService.instance.bringMainWindowToFront,
  );

  /// 备份导入 / 数据迁移接管整个界面期间，[AppModel.navigatorKey] 不在树上；接管界面自己
  /// 的 Navigator 挂这个 key，关窗确认才有地方弹。不能复用前者：GlobalKey 会把旧页面栈
  /// 原样搬过来。
  final GlobalKey<NavigatorState> _takeoverNavigatorKey =
      GlobalKey<NavigatorState>();

  BuildContext? get _promptContext =>
      appModel.navigatorKey.currentContext ??
      _takeoverNavigatorKey.currentContext;

  @override
  void onWindowMoved() {
    DesktopWindowPlacement.rememberCurrentBounds();
  }

  @override
  void onWindowResized() {
    DesktopWindowPlacement.rememberCurrentBounds();
  }

  /// 最大化/还原直连记忆：Windows 上最大化不保证伴随 `onWindowResized`，只靠 resize
  /// 去抖会漏掉这个状态，下次冷启动就退回默认居中尺寸（用户「没记住窗口」）。
  @override
  void onWindowMaximize() {
    unawaited(DesktopWindowPlacement.rememberMaximized(true));
  }

  @override
  void onWindowUnmaximize() {
    unawaited(DesktopWindowPlacement.rememberMaximized(false));
    DesktopWindowPlacement.rememberCurrentBounds();
  }

  /// 桌面关闭快杀路径（TODO-086/BUG-191）。过去这里 await windowManager 的 destroy
  /// 触发原生 WM_DESTROY → 同步逐插件拆 Flutter 引擎（WebView2 / WGC 捕获 /
  /// libmpv），每个原生 teardown 几百 ms~秒级、串行叠加成几秒~十几秒卡死 UI 线程
  /// （用户「关闭要好久」）。改为：① 同步切断 Bonsoir 事件源（TODO-036 防崩）并把
  /// 原生 stop 后台化（根因B：Bonsoir 原生 stop 不归吃满超时）；② await flush 所有
  /// 活跃页面尚未落库的阅读位置/统计/观看时长（[ExitFlushRegistry]）；③ close
  /// database 做 WAL checkpoint，排空后台 isolate 的 pending 写——**这三步保证数据
  /// 完整性**；④ `exit(0)` 进程级终止，跳过 destroy() 的逐插件同步 teardown，由 OS
  /// 回收原生资源（WebView2/libmpv/socket），毫秒级返回。
  ///
  /// 不再调用 windowManager 的 destroy：exit(0) 是原子终止，没有「messenger 已拆但
  /// 进程仍在派发事件」的中间窗口，TODO-036 的崩溃前提随之消失。
  Future<void> _flushAndExitForWindowClose() async {
    if (_shutdownStarted) return;
    _shutdownStarted = true;
    // ⓪ 退出意图**同步**落盘，排在一切 await 之前：此后进程不论怎么没的（看门狗、
    //    安装器 WM_CLOSE 后强杀、系统关机 / 注销），下次启动都不会再判成「停在前台时
    //    没了，疑似闪退」。窗口 hide 之后 Windows 报的 lifecycle 是 inactive，过去
    //    正是这条被误报。
    AppExitCoordinator.instance.begin('windowClose');
    final Stopwatch exitWatch = Stopwatch()..start();
    // 退出总预算看门狗：从意图落盘就开始计时，覆盖整条链（含几何保存与 hide）。
    // ③ 的关库（内含下载管线收尾等待）与 ④ 的原生 WebView2 / DirectComposition
    // teardown 历史上都出现过不归（BUG-192）；窗口不可见后进程再卡住就成了用户看不见
    // 也关不掉的僵尸——到点经协调器终止（标 clean，terminatedBy=exitWatchdog，下次
    // 启动记一条带卡住阶段的诊断）。
    final Timer exitWatchdog = Timer(_exitWatchdogTimeout, () {
      debugPrint(
        '[Fushi] exit watchdog fired after '
        '${exitWatch.elapsedMilliseconds}ms at stage '
        '${AppExitCoordinator.instance.currentStage}; forcing exit',
      );
      AppExitCoordinator.instance.terminate(kExitTerminatedByWatchdog);
    });
    // BUG-3087：先让 Linux runner 进入「正在退出」，再隐藏窗口。此后二次启动不再
    // 交给本进程（文件会随进程一起丢、隐藏的窗口会被 present 回来），而是等本
    // 进程让出 D-Bus 名后自己按首实例启动。
    if (Platform.isLinux) {
      await _guardedExitStep('linux notify exiting', () async {
        await LinuxExternalOpenChannel.notifyExiting(_externalVideoChannel);
      });
    }
    // Windows 托盘：先摘「藏在托盘」标记再隐藏主窗，二次启动才会把这个进程判成
    // 退出中（runner startup_reveal_policy.h 的 kExiting）而不是「在托盘里运行」。
    if (Platform.isWindows) {
      await _guardedExitStep('tray notify exiting', () async {
        await DesktopTray.instance.notifyExiting().timeout(_exitHideTimeout);
      });
    }
    final AppModel appModel = ref.read(appProvider);
    await _guardedExitStep('window placement save', () async {
      await DesktopWindowPlacement.saveCurrentBoundsNow().timeout(
        _exitPlacementSaveTimeout,
      );
    });
    // ⓪' 几何已落盘 → 立刻把主窗从屏幕上摘掉。**用户感知的「关闭」到此为止**，后面
    //    的 flush / WAL checkpoint / 原生 teardown 都在看不见的窗口背后跑完。hide
    //    只是 ShowWindow(SW_HIDE)，不拆任何原生资源，不会把 ④ 的 WebView2 成本提前。
    //    必须排在 saveCurrentBoundsNow 之后：窗口隐藏后再读几何不可信。
    await _guardedExitStep('window hide', () async {
      await windowManager.hide().timeout(_exitHideTimeout);
    });
    // ①② 并行：切断 Bonsoir 事件源只动 mDNS 订阅，页面 flush 只写 Drift，两者互不
    //    依赖。过去串行 await 让各自的超时预算直接相加。
    await Future.wait(<Future<void>>[
      _guardedExitStep('sync source fast shutdown', () async {
        await appModel.syncHost.syncServerController
            .shutdownForExitFast()
            .timeout(_exitBonsoirStopTimeout);
      }),
      // ② flush 活跃页面 pending 进度/统计（缓存值落库，不碰退出期正在拆的 WebView）。
      _guardedExitStep('exit flush', () async {
        await ExitFlushRegistry.instance.flushAll();
      }),
      // 删掉 CLI 发现文件：exit(0) 之后不会再有 dispose，不删就留下一份残留
      // （CLI 能认出残留，但少一次连不上的探测）。
      _guardedExitStep('ctl channel stop', () async {
        await _ctlServer?.stop().timeout(_exitCtlStopTimeout);
      }),
      // app 外热键：注销 OS 热键 / 关掉 GlobalShortcuts portal 会话（连接断开时
      // portal 也会收，这里是显式收口）。
      _guardedExitStep('global hotkeys release', () async {
        await GlobalLookupController.instance.releaseHotKeys().timeout(
          _exitCtlStopTimeout,
        );
      }),
      // 本机 GPT-SoVITS：Windows 不连坐子进程，exit(0) 后服务会继续占着显存和端口，
      // 解压中的 tar 也会继续往安装目录写。shutdown 同时停服务、取消安装（杀 tar）。
      // 没起过时 [TtsServices.existing] 为 null，零成本。
      _guardedExitStep('local tts server stop', () async {
        await TtsServices.existing?.localGptSovits.shutdown().timeout(
          _exitLocalServerStopTimeout,
        );
      }),
      // 本机 Irodori-TTS-Server 同理：停服务（venv 启动器连坐子进程）、取消安装中的 uv。
      _guardedExitStep('local irodori server stop', () async {
        await TtsServices.existing?.localIrodori.shutdown().timeout(
          _exitLocalServerStopTimeout,
        );
      }),
      // 本机 VOICEVOX / AivisSpeech 同理：停引擎进程、取消安装中的解压子进程。
      _guardedExitStep('local voicevox engines stop', () async {
        final TtsServices? tts = TtsServices.existing;
        if (tts == null) return;
        await Future.wait(<Future<void>>[
          tts.localVoicevox.shutdown(),
          tts.localAivisSpeech.shutdown(),
        ]).timeout(_exitLocalServerStopTimeout);
      }),
    ]);
    // ②' TODO-132 诉求B：有界 drain 退出书 fire-and-forget 触发的、仍在飞的 app-scope
    //    关书同步（[BookExitSyncScope]）。退出书 export 与页面生命周期解耦后会继续
    //    在后台跑；若用户「退出书后立刻杀应用」，给这些远端传输一个有上限的机会跑完，
    //    避免内容/统计 export 被进程终止打成半截（与 132A/BUG-201 baseline 原子化互补）。
    //    syncContent 默认关时只剩小 JSON，几乎瞬间返回；卡住也由 drain 上限放行，
    //    绝不无限拖住退出。drain 自身不抛（退出清理失败不阻止退出）。
    await _guardedExitStep('book-exit sync drain', () async {
      await BookExitSyncScope.instance.drain(timeout: _bookExitDrainTimeout);
    });
    // ③ close database：WAL checkpoint + 排空后台 isolate pending 写。退出最后一道
    //    数据完整性闸门——必须在 exit(0) 之前完成。
    //    加超时上界：关库（DatabaseSession.close）要等在飞的下载任务收尾，
    //    这里过去是整条退出链上唯一的无界等待。WAL 本身崩溃安全，超时放行只损失一次
    //    checkpoint（下次启动自动回放），不损失任何已提交的数据。
    await _guardedExitStep('database close', () async {
      // 上界只在**这条**退出链上给：迁移导入 / 备份导入 / 数据根迁移也调
      // closeDatabase()，它们关库后要在文件层动整个 DB 目录，放行一个仍在飞的
      // `_process` 是数据安全问题（BUG-1505）。退出路径不同——进程马上就没了。
      await appModel
          .closeDatabase(
            pipelineDrainTimeout: VideoDownloadPipelineService.stopDrainTimeout,
          )
          .timeout(_closeDatabaseOnExitTimeout);
    });
    debugPrint(
      '[Fushi] exit teardown finished in ${exitWatch.elapsedMilliseconds}ms',
    );
    // ④ 进程级快杀（desktop lifecycle = exit(0)），跳过 destroy() 的同步插件拆除。
    //
    // **看门狗不在这之前 cancel**：exitApp() 里 WindowsNativePreExit + exit(0) 才是
    // 历史上最会不归的一步（原生 WebView2 / DirectComposition 同步析构），而窗口此刻
    // 已经 hide 掉，卡在这里就是「用户看不见也关不掉的僵尸」。exit(0) 一旦生效，
    // 这个 Timer 根本没机会跑；真走到下面说明 exitApp 没杀掉进程，那正是要它兜底的
    // 场景。cancel 放在最后，只为「万一 exitApp 返回了」留一个显式的收口点。
    await appModel.platformServices.lifecycle.exitApp();
    exitWatchdog.cancel();
  }

  /// 退出期单步执行器：统一吞掉超时/异常 + 耗时埋点。退出清理失败绝不阻止退出，但
  /// 也绝不静默——每步耗时都打出来，下次再遇「关闭慢」可直接读日志定位到具体哪一步。
  Future<void> _guardedExitStep(String label, Future<void> Function() run) =>
      AppExitCoordinator.instance.runStep(label, run);

  /// 停掉 Bonsoir 的 LAN 广播 + 发现（mDNS 事件源），再 flush 活跃页面并 close DB。
  ///
  /// 仅作非 Android 的 `detached` 生命周期兜底。Android view 脱离不代表引擎退出。桌面
  /// 点 X 走 [_flushAndExitForWindowClose]（flush + closeDB + exit(0)），不再到这里。
  /// 超时上限收紧到 1.5s（TODO-086）：原生 stop 不归时放行，避免拖住退出。
  Future<void> _flushAndCloseForLifecycleDetach() async {
    if (_shutdownStarted) return;
    _shutdownStarted = true;
    // 退出意图在一切 await 之前落盘（同 [_flushAndExitForWindowClose]）。
    AppExitCoordinator.instance.begin('lifecycleDetached');
    final AppModel appModel = ref.read(appProvider);
    try {
      await appModel.syncHost.syncServerController.shutdownForExit().timeout(
        const Duration(milliseconds: 1500),
      );
    } on TimeoutException {
      debugPrint('[Fushi] sync source shutdown on exit timed out; continuing');
    } catch (e) {
      debugPrint('[Fushi] sync source shutdown on exit failed: $e');
    }

    try {
      await ExitFlushRegistry.instance.flushAll();
    } catch (e) {
      debugPrint('[Fushi] lifecycle detach flush failed: $e');
    }

    try {
      await appModel.closeDatabase();
    } catch (e) {
      debugPrint('[Fushi] database close on lifecycle detach failed: $e');
    }
  }

  @override
  void dispose() {
    UserExitGate.uninstall(_userExitGate);
    _openWithInbox.stop();
    _systemColorRefreshDebounce?.cancel();
    _widgetSnapshots.dispose();
    _loadingWatchdog?.cancel();
    _feedbackReplyTimer?.cancel();
    for (final StreamSubscription<String> s in _remotePushSubs) {
      unawaited(s.cancel());
    }
    _trackingAutoLinks?.dispose();
    _discordPresence?.dispose();
    _noticeFeed?.dispose();
    _noticeFeed = null;
    unawaited(_ctlServer?.stop());
    _ctlServer = null;
    super.dispose();
  }

  void handleIntent({
    required intents.Intent? intent,
    required bool isInitial,
  }) async {
    if (intent == null || !mounted) {
      return;
    }

    final String? data = intent.data;
    if (await handleIncomingUrl(data: data, isInitial: isInitial)) {
      return;
    }

    switch (intent.action) {
      case 'android.intent.action.MAIN':
        setState(() {
          _isMainIntent = true;
        });
        return;
    }
  }

  Future<bool> handleIncomingUrl({
    required String? data,
    required bool isInitial,
  }) async {
    if (data == null || !mounted) return false;
    // 分类与 macOS 转交白名单（SourceUrlChannel.routedHosts）同一份判据，见
    // [FushiIncomingLink]；新增一类链接在那里加，两端一起生效。
    switch (FushiIncomingLink.classify(data)) {
      case null:
        return false;
      case CardSourceIncomingLink(:final String url):
        _queueCardSourceUrl(url);
      case PairIncomingLink(:final String url):
        _queuePairLink(url);
      case ShortcutIncomingLink(:final AppShortcut shortcut):
        _queueAppShortcut(shortcut);
      case WidgetIncomingLink(:final WidgetLink link):
        _queueWidgetLink(link);
      case LeaderboardIncomingLink(:final LeaderboardDeepLink link):
        _queueLeaderboardLink(link);
      case WrappedIncomingLink(:final YearWrappedLink link):
        _queueYearWrappedLink(link);
      case SubtitleGenerateIncomingLink(:final SubtitleGenerateLink link):
        _queueSubtitleGenerateLink(link);
      case LookupIncomingLink(:final String word):
        _deliverLookupLink(word);
      case OAuthRedirectIncomingLink(:final String url):
        await _handleOAuthRedirect(url);
      case AnkiFetchIncomingLink():
        await _consumeAnkiMobileInfoReturn(
          AnkiMobileInfoReturnTrigger.urlCallback,
        );
      case AnkiSuccessIncomingLink(:final String url):
        await _recordAnkiMobileMinedNote(url);
    }
    return true;
  }

  /// The companion on the second screen asked to open a `fushi://widget/...`
  /// link on this screen (continue an item, start reviews...).
  Future<void> _openCompanionLink(String link) async {
    await handleIncomingUrl(data: link, isInitial: false);
  }

  /// 防止重复关闭手势在同一个窗口叠加选择框。
  bool _trayPromptOpen = false;

  Future<void> _chooseTrayAction() async {
    if (!mounted || _shutdownStarted || _trayPromptOpen) return;
    final BuildContext? nav = _promptContext;
    if (nav == null) return;
    _trayPromptOpen = true;
    try {
      bool remember = false;
      final bool? hide = await showAppDialog<bool>(
        context: nav,
        builder: (BuildContext context) => StatefulBuilder(
          builder: (BuildContext context, StateSetter update) =>
              FushiAlertDialog(
                title: Text(t.desktop_tray_close_title),
                scrollable: true,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(t.desktop_tray_close_to_tray_hint),
                    FushiCheckboxListTile(
                      value: remember,
                      title: Text(t.desktop_tray_remember),
                      onChanged: (bool? value) =>
                          update(() => remember = value ?? false),
                    ),
                  ],
                ),
                actions: <Widget>[
                  FushiTextButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(t.desktop_tray_minimize),
                  ),
                  FushiFilledButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    autofocus: true,
                    child: Text(t.desktop_tray_quit),
                  ),
                ],
              ),
        ),
      );
      if (!mounted || hide == null || _shutdownStarted) return;
      if (remember) {
        await ref
            .read(preferencesRepositoryProvider)
            .setDesktopCloseToTray(hide);
        if (!mounted || _shutdownStarted) return;
        _syncDesktopTray();
      }
      if (!hide) {
        await _exitForWindowClose(userInitiated: true);
      } else if (!await DesktopTray.instance.hideToTray()) {
        // 托盘可能在选择期间消失。保留主窗口，避免用户选了最小化却意外退出。
        debugPrint('[Fushi] tray unavailable, keeping the window open');
      }
    } finally {
      _trayPromptOpen = false;
    }
  }

  /// 托盘菜单项的文案：导航项与底栏同名，其余复用悬浮球 / 托盘自己的文案。
  String _trayEntryLabel(DesktopTrayEntry entry) => switch (entry) {
    DesktopTrayEntry.show => t.desktop_tray_show_window,
    DesktopTrayEntry.clipboardLookup => t.floating_ball_action_clipboard,
    DesktopTrayEntry.screenOcr => t.floating_ball_action_screen_ocr,
    DesktopTrayEntry.exit => t.desktop_tray_quit,
    _ => homeNavItemFor(entry.homeTab!).label,
  };

  /// 托盘菜单动作。要露出主窗口的项，原生侧已经在菜单返回的同一调用栈里把窗口
  /// 带回前台了，这里只管落地。
  Future<void> _runTrayEntry(DesktopTrayEntry entry) async {
    if (!mounted) return;
    final AppModel appModel = ref.read(appProvider);
    switch (entry) {
      case DesktopTrayEntry.show:
        return;
      case DesktopTrayEntry.exit:
        await _exitForWindowClose(userInitiated: true);
        return;
      case DesktopTrayEntry.screenOcr:
        await GlobalLookupController.instance.triggerScreenOcr();
        return;
      case DesktopTrayEntry.clipboardLookup:
        await _trayClipboardLookup();
        return;
      case DesktopTrayEntry.lookup:
      case DesktopTrayEntry.books:
      case DesktopTrayEntry.manga:
      case DesktopTrayEntry.video:
      case DesktopTrayEntry.music:
      case DesktopTrayEntry.srs:
      case DesktopTrayEntry.settings:
        break;
    }
    if (!appModel.isInitialised) return;
    // 菜单可能是模块关掉之前发的：落地时再判一次门。
    final ModuleId? module = entry.module;
    if (module != null && !appModel.moduleVisibility.isEnabled(module)) return;
    final HomeTab tab = entry.homeTab!;
    void selectHomeTab(HomeTab tab) => homeShellTabNotifier.value = tab;
    // 新手引导没走完：只在引导下面切 tab，不动路由栈（与长按图标快捷方式同口径）。
    if (!appModel.prefsRepo.onboardingCompleted) {
      selectHomeTab(tab);
      return;
    }
    if (entry == DesktopTrayEntry.lookup) {
      // 点「查词」就是要打字：送进搜索框（与全局「打开查词页」热键同一入口）。
      appModel.requestHomeDictionaryTab(focusSearch: true);
      return;
    }
    await landOnHomeTab(
      tab,
      navigator: appModel.navigatorKey.currentState,
      selectHomeTab: selectHomeTab,
    );
  }

  /// 托盘「剪贴板查词」：与悬浮球剪贴板同一条整句路径——弹应用外查词窗（卡片顶部
  /// 源文本条显示全文、点字原地重查，带跨应用句子音频），不把主窗口带出来；查词窗
  /// 起不来时退回主窗查词页（同样是整句、源文本条显示全文）。
  ///
  /// 不得用 `FloatingLyricLookupNotifier.requestLookup(text, 0)`：那条路径按下标 0
  /// 分词，只查首词（反馈 fHVNnONskc），守卫见
  /// `floating_ball_whole_text_lookup_guard_test.dart`。
  Future<void> _trayClipboardLookup() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      await DesktopTray.instance.showNotification(
        title: 'Fushi',
        body: t.floating_ball_clipboard_empty,
      );
      return;
    }
    if (await GlobalLookupController.instance.lookupWholeText(
      text,
      sentenceAudio: CrossAppAudioCapture.instance.snapshot(),
    )) {
      return;
    }
    await DesktopLookupService.instance.bringMainWindowToFront();
    if (!mounted) return;
    ref.read(appProvider).queueExternalLookup(text);
  }

  /// 原生侧已把主窗口收进托盘（关闭按钮 / Alt+F4 且开着「关闭到托盘」）。窗口隐藏
  /// 后几何仍可读，趁此落一次盘；第一次收进托盘时弹一条通知，告诉用户它还在运行。
  void _onHiddenToTray() {
    unawaited(DesktopWindowPlacement.saveCurrentBoundsNow());
    if (!mounted) return;
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    if (prefs.desktopTrayHintShown) return;
    unawaited(prefs.setDesktopTrayHintShown(true));
    unawaited(
      DesktopTray.instance.showNotification(
        title: 'Fushi',
        body: t.desktop_tray_hidden_hint,
      ),
    );
  }

  /// 入站事件（快捷方式 / 排行榜 / 年度总结 / 小组件链接）能否立刻执行：根组件还挂着、
  /// 且初始化已完成。未就绪的只入队，由 [rootShellInputsProvider] 的订阅补发。
  /// 四个 `_queue*` 入口共用这一处判断，不各写一份。
  bool get _inboundEventsReady =>
      mounted && ref.read(appProvider).isInitialised;

  void _queueAppShortcut(AppShortcut shortcut) {
    final bool ready = _inboundEventsReady;
    // 未初始化：只入队；根组件进入正常界面时 [initState] 里对 [rootShellInputsProvider]
    // 的订阅会调 [AppShortcutQueue.schedule]。
    _appShortcuts.enqueue(shortcut, ready: ready);
  }

  Future<void> _runAppShortcut(AppShortcut shortcut) {
    final AppModel appModel = ref.read(appProvider);
    return runAppShortcut(
      shortcut,
      visibility: appModel.moduleVisibility,
      onboardingCompleted: appModel.prefsRepo.onboardingCompleted,
      navigator: appModel.navigatorKey.currentState,
      selectHomeTab: (HomeTab tab) => homeShellTabNotifier.value = tab,
      // 用户点「查词」就是要打字：送进搜索框。
      openLookup: () => appModel.requestHomeDictionaryTab(focusSearch: true),
    );
  }

  void _queueLeaderboardLink(LeaderboardDeepLink link) {
    final bool ready = _inboundEventsReady;
    // 未初始化：只入队，同 [_queueAppShortcut]。
    _leaderboardLinks.enqueue(link, ready: ready);
  }

  void _queueYearWrappedLink(YearWrappedLink link) {
    final bool ready = _inboundEventsReady;
    // 未初始化：只入队，同 [_queueAppShortcut]。
    _yearWrappedLinks.enqueue(link, ready: ready);
  }

  void _queueSubtitleGenerateLink(SubtitleGenerateLink link) {
    final bool ready = _inboundEventsReady;
    // 未初始化：只入队，同 [_queueAppShortcut]。
    _subtitleGenerateLinks.enqueue(link, ready: ready);
  }

  /// `fushi://lookup?word=` 落地。iOS / macOS：快捷指令 / 其它 app 打开的交给应用内
  /// 查词弹窗（[deliverExternalLookup]）。Windows / Linux（协议注册经 argv / 单实例转交，
  /// Anki 卡片上的词典交叉引用）：交 DesktopLookupService 排一次显式查词并打开查词 tab
  /// （explicit 起源，越过去重；Windows C++ 侧已前置主窗）；未初始化完成则暂存，交 build
  /// 首启分支接手。Android 的这条链接由 manifest 直接路由到 :popup 查词窗，到不了这里。
  void _deliverLookupLink(String word) {
    if (!Platform.isWindows && !Platform.isLinux) {
      deliverExternalLookup(word);
      return;
    }
    if (!appModel.isInitialised) {
      _pendingLookupDeepLinkWord = word;
      _lookupDeepLinkHandled = false;
      if (mounted) setState(() {});
      return;
    }
    appModel.queueExternalLookup(word);
  }

  Future<void> _runLeaderboardLink(LeaderboardDeepLink link) {
    return openLeaderboardDeepLink(
      link,
      navigator: ref.read(appProvider).navigatorKey.currentState,
      isLeaderboardActive: () async {
        final LeaderboardService service = ref.read(leaderboardServiceProvider);
        await service.load();
        return service.status == LeaderboardStatus.active;
      },
    );
  }

  void _queueWidgetLink(WidgetLink link) {
    final bool ready = _inboundEventsReady;
    // 未初始化：只入队，同 [_queueAppShortcut]。
    _widgetLinks.enqueue(link, ready: ready);
  }

  Future<void> _runWidgetLink(WidgetLink link) {
    final AppModel appModel = ref.read(appProvider);
    return runWidgetLink(
      link,
      visibility: appModel.moduleVisibility,
      onboardingCompleted: appModel.prefsRepo.onboardingCompleted,
      navigator: appModel.navigatorKey.currentState,
      selectHomeTab: (HomeTab tab) => homeShellTabNotifier.value = tab,
      openContinueItem: (WidgetContinueLink target) =>
          openWidgetContinueItem(ref, appModel, target),
      openSrsReview: () => openWidgetSrsReview(ref, appModel),
      openStats: () => openWidgetStats(appModel),
      openLookup: openWidgetLookup,
      openSettings: (WidgetSettingsTarget target) =>
          openWidgetSettings(appModel, target),
      openVocab: () => openWidgetVocab(appModel),
      openMusicPlayer: () => openWidgetMusicPlayer(appModel),
      openDownloads: openWidgetDownloads,
      openServerItem: (WidgetServerLink target) =>
          openWidgetServerItem(appModel, target),
      isContinueItemOpen: (WidgetContinueLink target) =>
          isWidgetContinueItemCurrentlyOpen(appModel, target),
      // 悬浮球宿主在 app 就绪后的首帧消费这两个标记（开相机 / 读剪贴板）。
      openCameraLookup: () => pendingCameraOcr.value = true,
      openClipboardLookup: () => pendingClipboardLookup.value = true,
    );
  }

  bool _pairLinkScheduled = false;
  bool _pairLinkRunning = false;

  void _queuePairLink(String url) {
    if (!_pendingPairLinks.contains(url)) _pendingPairLinks.add(url);
    // 未初始化：只入队，同 [_queueAppShortcut]（[_syncShellIntegrations] 就绪后排期）。
    if (!mounted || !ref.read(appProvider).isInitialised) return;
    _schedulePairLinks();
  }

  void _schedulePairLinks() {
    if (_pairLinkScheduled || _pairLinkRunning || _pendingPairLinks.isEmpty) {
      return;
    }
    _pairLinkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pairLinkScheduled = false;
      if (mounted) unawaited(_drainPairLinks());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 逐条弹「连接到 <设备>？」确认框再配对：链接可能来自任何网页，绝不静默配对。
  Future<void> _drainPairLinks() async {
    if (_pairLinkRunning) return;
    _pairLinkRunning = true;
    try {
      while (mounted && _pendingPairLinks.isNotEmpty) {
        final FushiPairLink? link = FushiPairLink.tryParse(
          _pendingPairLinks.removeAt(0),
        );
        final AppModel appModel = ref.read(appProvider);
        final BuildContext? navContext = appModel.navigatorKey.currentContext;
        if (link == null || navContext == null || !navContext.mounted) {
          continue;
        }
        try {
          await runInterconnectLinkPairingFlow(navContext, appModel, link);
        } on Exception catch (error, stackTrace) {
          ErrorLogService.instance.log('PairLink.open', error, stackTrace);
          FushiToast.show(msg: t.sync_pair_failed);
        }
      }
    } finally {
      _pairLinkRunning = false;
    }
  }

  void _queueCardSourceUrl(String url) {
    if (_openingCardSourceUrl == url) return;
    if (!_pendingCardSourceUrls.contains(url)) _pendingCardSourceUrls.add(url);
    // 未初始化：只入队，同 [_queueAppShortcut]（[_syncShellIntegrations] 就绪后排期）。
    if (!mounted || !ref.read(appProvider).isInitialised) return;
    _scheduleCardSourceNavigation();
  }

  void _scheduleCardSourceNavigation() {
    if (_sourceNavigationScheduled ||
        _sourceNavigationRunning ||
        _pendingCardSourceUrls.isEmpty) {
      return;
    }
    _sourceNavigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sourceNavigationScheduled = false;
      if (mounted) unawaited(_drainCardSourceNavigation());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _drainCardSourceNavigation() async {
    if (_sourceNavigationRunning) return;
    _sourceNavigationRunning = true;
    try {
      while (mounted && _pendingCardSourceUrls.isNotEmpty) {
        final String url = _pendingCardSourceUrls.removeAt(0);
        final CardSourceLink? link = CardSourceLink.tryParse(url);
        if (link == null) {
          FushiToast.show(msg: t.card_source_review_invalid);
          continue;
        }
        try {
          _openingCardSourceUrl = url;
          await openCardSource(ref: ref, link: link);
        } catch (error, stackTrace) {
          ErrorLogService.instance.log('CardSource.open', error, stackTrace);
          FushiToast.show(msg: t.card_source_review_failed);
        } finally {
          _openingCardSourceUrl = null;
        }
      }
    } finally {
      _sourceNavigationRunning = false;
    }
  }

  /// AnkiMobile 加完卡回跳（`fushi://ankiSuccess?expression=…`）。
  ///
  /// 这是 iOS 上**唯一**能确知「这张卡真的进了 Anki」的时刻：手册对 `x-success` 的
  /// 定义是「after the note is added」，而 `mineEntry` 那边只能确认「AnkiMobile 被
  /// 拉起来了」。此前这条回调收到就丢，于是 [AnkiMobileMinedLedger] 无从建立、
  /// `isDuplicate` 只能恒 `false`——iOS 用户永远看不到「已制卡」的 ✓。
  ///
  /// 不判后端类型：这个 scheme 只可能由我们发给 AnkiMobile 的 `x-success` 触发。
  /// 落账失败只吞掉记日志，绝不打断回跳（用户此刻正在看着 app 从 AnkiMobile 切回来）。
  ///
  /// 落账（[AnkiMobileMinedLedger]，SharedPreferences）不依赖偏好，收到就记；待发队列的
  /// 确认送达要读制卡仓库（由偏好派生），与别的入站链接同一机制：初始化完成前只入队，
  /// [_syncShellIntegrations] 就绪后排空（iOS 冷启动由这条回跳拉起时就走这条路）。
  Future<void> _recordAnkiMobileMinedNote(String data) async {
    final Uri? uri = Uri.tryParse(data);
    final String? expression = uri?.queryParameters['expression'];
    if (expression == null || expression.isEmpty) return;
    try {
      await AnkiMobileMinedLedger.instance.record(expression);
    } catch (e, stack) {
      debugPrint('AnkiMobile mined ledger record failed: $e\n$stack');
    }
    _pendingAnkiMobileDeliveries.add(expression);
    if (mounted && ref.read(appProvider).isInitialised) {
      await _drainAnkiMobileDeliveries();
    }
  }

  bool _ankiMobileDeliveriesRunning = false;

  /// 待发队列的「全部发送」：回跳是这张卡真正进了 Anki 的唯一证据，据此出队并发下一张。
  /// 只在初始化完成后跑（[_recordAnkiMobileMinedNote] / [_syncShellIntegrations]）。
  Future<void> _drainAnkiMobileDeliveries() async {
    if (_ankiMobileDeliveriesRunning) return;
    _ankiMobileDeliveriesRunning = true;
    try {
      while (mounted && _pendingAnkiMobileDeliveries.isNotEmpty) {
        final String expression = _pendingAnkiMobileDeliveries.removeAt(0);
        final PendingMiningAnkiRepository? repo = pendingQueueLayerOf(
          ref.read(ankiRepositoryProvider),
        );
        if (repo == null) continue;
        try {
          await repo.confirmAnkiMobileDelivery(expression);
        } catch (e, stack) {
          debugPrint('Pending mine AnkiMobile confirm failed: $e\n$stack');
        }
      }
    } finally {
      _ankiMobileDeliveriesRunning = false;
    }
  }

  /// AnkiMobile `infoForAdding` 往返的终点（BUG-2493）。两条路都进这里：
  /// `fushi://ankiFetch` 回调，以及 iOS 上 app 回到前台的兜底——回调没送达、
  /// 用户手动切回、或 AnkiMobile 那侧没同意时，用户此前只会看到设置页永远挂着
  /// 「已打开 AnkiMobile，请去同意」。同一次往返只读一次剪贴板，由
  /// [AnkiMobileInfoReturnCoordinator] 去重。
  ///
  /// 要读制卡仓库（由偏好派生），与别的入站链接同一机制：初始化完成前到达的只记下这次
  /// 触发（同一次往返只消费一次，记最先到的那个），[_syncShellIntegrations] 就绪后再消费。
  Future<void> _consumeAnkiMobileInfoReturn(
    AnkiMobileInfoReturnTrigger trigger,
  ) async {
    if (!mounted || !ref.read(appProvider).isInitialised) {
      _pendingAnkiMobileInfoReturn ??= trigger;
      return;
    }
    final AnkiMobileRepository? repo = resolveAnkiMobileRepository(
      ref.read(ankiRepositoryProvider),
    );
    if (repo == null) return;
    final AnkiFetchResult? result = await repo.consumeInfoForAddingReturn(
      trigger,
    );
    if (result == null || !mounted) return;
    switch (result) {
      case AnkiFetchSuccess():
        await ref
            .read(ankiViewModelProvider.notifier)
            .applyFetchedConfiguration();
        FushiToast.show(
          msg: t.anki_ankimobile_imported,
          severity: ToastSeverity.success,
        );
      case AnkiFetchError(:final message, :final code):
        // toast 几秒即逝，设置页那行错误才是用户真正盯着的：真结果必须覆盖
        // fetchConfiguration 留下的「去 AnkiMobile 点同意」中间态（BUG-2150）。
        ref
            .read(ankiViewModelProvider.notifier)
            .applyFetchedFailure(message, code);
        FushiToast.show(
          msg: AnkiViewModel.localizeAnkiFetchError(message, code),
          severity: ToastSeverity.error,
        );
    }
  }

  /// Completes a cloud-sync OAuth flow when the browser redirects back via
  /// `fushi://auth/<provider>?code=...`. The pending PKCE verifier/repo were
  /// stored by the backend's `authenticate()` call before the browser opened.
  Future<void> _handleOAuthRedirect(String data) async {
    final Uri? uri = Uri.tryParse(data);
    if (uri == null || uri.host != 'auth' || uri.pathSegments.isEmpty) return;

    final String provider = uri.pathSegments.first;
    final String? code = uri.queryParameters['code'];
    final String? error = uri.queryParameters['error'];
    if (code == null) {
      FushiToast.show(
        msg: t.sync_auth_error(message: error ?? 'missing code'),
        severity: ToastSeverity.error,
      );
      return;
    }

    try {
      switch (provider) {
        case 'onedrive':
          await OneDriveSyncBackend.instance.handleAuthCode(code);
        case 'dropbox':
          await DropboxSyncBackend.instance.handleAuthCode(code);
        default:
          return;
      }
      FushiToast.show(msg: t.sync_signed_in, severity: ToastSeverity.success);
    } on SyncAuthError catch (e) {
      FushiToast.show(
        msg: t.sync_auth_error(message: friendlySyncErrorDetail(e)),
        severity: ToastSeverity.error,
      );
    } catch (e) {
      FushiToast.show(msg: friendlySyncError(e), severity: ToastSeverity.error);
    }
  }

  /// TODO-904 P0 回归：首实例收到第二实例转交的外部视频路径（Windows 经
  /// WM_COPYDATA、Linux 经 GApplication `command-line`，两端都落到
  /// `app.fushi/external_video` channel）。这里做与首启 argv
  /// 路径（[main]）等价的校验：扩展名白名单（[isSupportedVideoFile]）+ 存在性
  /// （`File.existsSync`），通过后复用 [_openExternalVideo] 打开。
  ///
  /// 若 app 尚未初始化完成（首实例还在 LoadingPage），无法立刻 push 播放页：把路径
  /// 暂存到 [_pendingExternalVideoPath] 并复位 [_externalVideoHandled]，由 [build]
  /// 在 `isInitialised` 后的一次性 post-frame 分支接手——与首启路径汇聚到同一出口。
  Future<dynamic> _handleExternalVideoChannel(MethodCall call) async {
    if (call.method != 'openExternalVideo') return null;
    final Object? raw = call.arguments;
    if (raw is! String) return null;
    final String videoPath = raw;
    if (videoPath.isEmpty) return null;
    // BUG-1666：单实例转交的是「候选 argv 字符串」，不只视频路径——`fushi://` 协议启动
    // 第二实例后（Anki 卡片上的查词、排行榜 / 年度总结页、浏览器扩展的生成字幕……）经同一
    // WM_COPYDATA / D-Bus 通道到这里。深链先于视频白名单分流，且只经统一分类
    // [FushiIncomingLink.classify] 交给 [handleIncomingUrl]，不在这里按种类各拆一遍
    // （守卫 desktop_incoming_link_routing_guard_test）。
    if (FushiIncomingLink.classify(videoPath) != null) {
      await handleIncomingUrl(data: videoPath, isInitial: false);
      return null;
    }
    // 原生层（Windows WM_COPYDATA / Linux D-Bus）转交的是任意候选路径、不看扩展名：
    // 视频之外，书 / 漫画文件也从这里进来（文件关联「打开方式」）。
    final bool isVideo = isSupportedVideoFile(videoPath);
    final bool isBook = !isVideo && isSupportedExternalBookFile(videoPath);
    if (!isVideo && !isBook) return null;
    if (!File(videoPath).existsSync()) return null;

    if (isBook) {
      await _routeExternalBook(videoPath);
      return null;
    }
    if (!appModel.isInitialised || appModel.navigatorKey.currentState == null) {
      // 首实例尚未就绪：交还首启路径，build 完成后接手打开。
      _pendingExternalVideoPath = videoPath;
      _externalVideoHandled = false;
      if (mounted) setState(() {});
      return null;
    }
    await _openExternalVideo(videoPath);
    return null;
  }

  /// 外部交来的书 / 漫画路径（桌面单实例转交、Android「用其他应用打开」）的统一入口：
  /// app 还没就绪就交还首启路径（[build] 完成后一次性接手），否则直接 [_openExternalBook]。
  Future<void> _routeExternalBook(String bookPath) async {
    if (!appModel.isInitialised || appModel.navigatorKey.currentState == null) {
      // 首启只有一个待打开槽位（与桌面 argv 同一约定）：就绪前又来一本，后到的覆盖
      // 先到的，被覆盖的若是 Android 副本就顺手删掉。
      final String? replaced = _pendingExternalBookPath;
      if (replaced != null && replaced != bookPath) {
        unawaited(_openWithInbox.release(replaced));
      }
      _pendingExternalBookPath = bookPath;
      _externalBookHandled = false;
      if (mounted) setState(() {});
      return;
    }
    await _openExternalBook(bookPath);
  }

  /// 「从 app 外用 Fushi 打开书 / 漫画」：入库（已在库则复用那一本）→ 打开阅读器。
  ///
  /// 入库复用 `fushi_cli library import` 的 [LibraryCtlImporter]，不另写第二套分派：
  /// 载体判定（书 / PDF / 文本 / 漫画、图片型 EPUB 归漫画）与导入对话框同一判据，
  /// 模块门同一口径（书 / 漫画模块关着就不入库、给提示）。
  ///
  /// 同名书已在库时**问用户**（[_askExternalBookDuplicate]）：同名不等于同一本（两部
  /// 作品的 `01.cbz`、文库版与新装版），不能凭标题就替用户打开别的书。选「打开已有」
  /// 时导入层抛取消、结果带回已有那本的 key，打开它并保留进度；选「作为新书导入」
  /// 加序号后缀落一本新的。
  ///
  /// 文件被**复制**进书库（与导入对话框一致），不像外部视频那样引用原路径——阅读器
  /// 读的是解压后的书目录。同一路径导入进行中再被打开（用户以为没反应又双击一次）
  /// 直接忽略，不并发导入同一个文件。
  Future<void> _openExternalBook(String bookPath) async {
    try {
      if (appModel.navigatorKey.currentState == null) return;
      final String inFlightKey = p.canonicalize(bookPath);
      if (!_externalBooksOpening.add(inFlightKey)) return;
      try {
        await _importAndOpenExternalBook(bookPath);
      } finally {
        _externalBooksOpening.remove(inFlightKey);
      }
    } finally {
      // Android 收进来的副本已复制进书库（或导入失败）：删掉缓存副本。别的路径不动。
      await _openWithInbox.release(bookPath);
    }
  }

  /// 正在外部打开（导入中）的书路径（[p.canonicalize] 后）。
  final Set<String> _externalBooksOpening = <String>{};

  Future<void> _importAndOpenExternalBook(String bookPath) async {
    // 大的 EPUB / CBZ 解包要几秒，界面上什么都不变会让人以为没打开、再双击一次。
    FushiToast.show(
      msg: t.import_step_importing_book,
      severity: ToastSeverity.info,
    );
    final LibraryCtlImportResult result = (await LibraryCtlImporter(
      db: appModel.database,
      galgameRepo: appModel.galgameRepo,
      isKindEnabled: (LibraryCtlKind kind) =>
          appModel.moduleVisibility.isEnabled(kind.module),
      keepDuplicates: false,
      askOnDuplicate: _askExternalBookDuplicate,
      folderTranscribeAudiobook: appModel.folderImportTranscribePort,
    ).importAll(<String>[bookPath])).single;
    final String? bookKey = _externalBookKeyOf(result);
    if (bookKey == null) {
      debugPrint(
        '[Fushi] external book open failed: '
        '${result.status.name} ${result.message}',
      );
      final LibraryCtlKind? kind = result.kind;
      FushiToast.show(
        msg: kind != null && !appModel.moduleVisibility.isEnabled(kind.module)
            ? t.module_disabled_hint
            : t.external_book_open_failed(name: p.basename(bookPath)),
        severity: ToastSeverity.error,
      );
      return;
    }
    final EpubBookRow? book = await appModel.database.getEpubBook(bookKey);
    if (book == null || !mounted) return;
    final MediaItem item = buildCollectionReaderMediaItem(
      bookKey: bookKey,
      title: book.title,
      format: BookFormat.parseOrEpub(book.format),
    );
    await appModel.openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: appModel),
      item: item,
      waitUntilClosed: false,
    );
  }

  /// 外部打开撞上同名书：确认 = 作为新书导入（加序号后缀），取消 / 关框 = 打开已有
  /// 那本。没有可用的 navigator 上下文时按「打开已有」处理。
  Future<DuplicateChoice> _askExternalBookDuplicate(
    String proposedTitle,
  ) async {
    final BuildContext? context = appModel.navigatorKey.currentContext;
    if (context == null || !context.mounted) return DuplicateChoice.cancel;
    final bool importNew = await showFushiConfirmDialog(
      context: context,
      title: t.book_import_duplicate_title,
      message: t.external_book_open_duplicate_message(name: proposedTitle),
      cancelLabel: t.external_book_open_existing,
      confirmLabel: t.external_book_open_import_new,
    );
    return importNew ? DuplicateChoice.suffix : DuplicateChoice.cancel;
  }

  /// 导入结果里的书库 key（新入库或已在库），其余情况 null。
  static String? _externalBookKeyOf(LibraryCtlImportResult result) {
    if (result.status != LibraryCtlImportStatus.imported &&
        result.status != LibraryCtlImportStatus.skipped) {
      return null;
    }
    for (final String wire in result.keys) {
      final LibraryCtlKey? key = LibraryCtlKey.tryParse(wire);
      if (key != null && key.store == LibraryCtlStore.book) return key.id;
    }
    return null;
  }

  /// 启动桌面本机控制通道：`fushi_cli` 经 127.0.0.1 + token 驱动本 app。
  ///
  /// 在 initState 就开（不等初始化完成）：CLI 拉起 app 后靠它判断「进程已起、还在
  /// 初始化」，`status` 回 `initialised:false`，open / lookup 回 409 让 CLI 继续等。
  Future<void> _startCtlServer() async {
    final CtlServer? server = await startDesktopCtlServer(
      DesktopCtlHost(
        isReady: () {
          final AppModel model = ref.read(appProvider);
          return model.isInitialised && model.navigatorKey.currentState != null;
        },
        appVersion: () => ref.read(appProvider).packageInfo.version,
        openTarget: _handleCtlOpen,
        lookupWord: (String word) async {
          await _focusMainWindowForCtl();
          ref.read(appProvider).queueExternalLookup(word);
        },
        quitApp: _flushAndExitForWindowClose,
        routes: buildOpRoutes(appOpContext!),
      ),
      mcp: buildAiMcpHttpEndpoint(
        appVersion: () => ref.read(appProvider).packageInfo.version,
      ),
    );
    if (!mounted || resourcesReleased) {
      await server?.stop();
      return;
    }
    _ctlServer = server;
  }

  /// `fushi_cli open`：先按 argv 同一组候选裁决（拒绝要回给终端），接受的目标交给
  /// 单实例转交的同一个出口 [_handleExternalVideoChannel] 落地。
  ///
  /// 不 await 落地：视频分支会 await 播放页 push，那要等用户关掉播放页才返回，
  /// CLI 不该挂到那时候。
  Future<CtlOpenResult> _handleCtlOpen(String target) async {
    final CtlOpenResult verdict = classifyCtlOpenTarget(
      target,
      videoModuleEnabled: ref
          .read(appProvider)
          .moduleVisibility
          .isEnabled(ModuleId.video),
    );
    if (!verdict.accepted) return verdict;
    await _focusMainWindowForCtl();
    unawaited(
      _handleExternalVideoChannel(MethodCall('openExternalVideo', target)),
    );
    return verdict;
  }

  /// 单实例转交时 C++ 侧会前置主窗；CLI 走网络通道到这里，没人替我们做，自己前置。
  Future<void> _focusMainWindowForCtl() async {
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      debugPrint('[Fushi] ctl focus main window failed: $e');
    }
  }

  /// TODO-1092: Windows runner 报告「系统强调色/主题色已变」。经短去抖合并同一次
  /// 变更连发的多条广播，然后调 [AppModel.refreshSystemPalette] 让 `system-theme`
  /// 动态取色实时更新——修复「必须最小化/恢复/失焦触发生命周期 resumed 才刷新」。
  /// 与 [didChangeAppLifecycleState] 的 resumed 刷新共存：两者都只是重新取系统色，
  /// 幂等、互不冲突。
  Future<dynamic> _handleSystemThemeChannel(MethodCall call) async {
    if (call.method != 'onSystemColorChanged') return null;
    _systemColorRefreshDebounce?.cancel();
    _systemColorRefreshDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      unawaited(ref.read(appProvider).refreshSystemPalette());
    });
    return null;
  }

  /// 处理「从 app 外用 Fushi 打开视频」：建/取一条外部视频 VideoBook（videoPath
  /// 存外部绝对路径，不复制文件），然后用全局 navigator push [VideoFushiPage]
  /// 播放。bookUid 用 [externalVideoBookUid]（全路径 sha1）派生，幂等——同一文件
  /// 重复打开复用同条记录、保留上次进度。入库后书架视频分区自动出现该条目。
  ///
  /// 字幕无需在此预解析：[VideoFushiPage] 加载时若 [VideoBookRow.subtitleSource]
  /// 为空会自动探测同名 sidecar 字幕（见 `findSidecarSubtitle`）。
  Future<void> _openExternalVideo(String videoPath) async {
    final NavigatorState? navigator = appModel.navigatorKey.currentState;
    if (navigator == null) return;

    final String? bookUid = await _ingestExternalVideo(videoPath);
    if (bookUid == null) return;
    final VideoBookRepository repo = VideoBookRepository(appModel.database);

    if (!mounted) return;
    // This process-level launch path owns a NavigatorState but has no themed
    // descendant BuildContext, so its route contract is explicitly Material.
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            VideoFushiPage.neutralized(bookUid: bookUid, repo: repo),
      ),
    );
  }

  /// 外部视频入库（不打开）：模块门 → 存在性 → 按路径去重建/取 VideoBook。
  /// 失败（模块关 / 文件不存在 / 入库异常）已给 toast 并返回 null。
  /// [_openExternalVideo] 与 `fushi_cli library import` 共用这一个入口。
  Future<String?> _ingestExternalVideo(String videoPath) async {
    // ⓪ 模块门：视频模块关掉时「看不见也到不了」——文件关联 / 命令行 argv /
    // 单实例转发 / 拖拽四条外部路径都汇到这里，是唯一能读到偏好的落地点（冷启动
    // argv 分支跑在 AppModel.initialise 之前，那时 prefs 还在 Drift 里读不到）。
    //
    // 判定必须排在**入库之前**：下面会经 VideoBookRepository 建/取一行
    // video_books，若放行到那之后再拦，视频就进了一个用户根本看不见的库。给
    // toast 而不是静默——双击 mkv 毫无反应会被当成 app 坏了。
    if (!appModel.moduleVisibility.isEnabled(ModuleId.video)) {
      FushiToast.show(
        msg: t.module_disabled_hint,
        severity: ToastSeverity.info,
      );
      return null;
    }

    // ③ 存在性校验：冷启动 argv 路径虽在 main() 已 existsSync 过，但从那次检查到
    // 此处首帧入库之间文件可能被移动/删除（或检查与使用间的竞态），故再校验一次；
    // 文件不存在则不入库、不静默吞，给与既有失败路径一致的 toast 反馈（TODO-903）。
    if (!await File(videoPath).exists()) {
      FushiToast.show(
        msg: t.video_file_not_found,
        severity: ToastSeverity.error,
      );
      return null;
    }

    final VideoBookRepository repo = VideoBookRepository(appModel.database);

    try {
      return (await upsertExternalVideoBook(repo, videoPath)).bookUid;
    } catch (e) {
      debugPrint('[Fushi] external video upsert failed: $e');
      return null;
    }
  }

  void _scheduleWindowsUpdateHandoffReconcile() {
    if (_windowsUpdateHandoffScheduled || _windowsUpdateHandoffChecked) {
      return;
    }
    _windowsUpdateHandoffScheduled = true;
    final String currentVersion = appModel.packageInfo.version;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _windowsUpdateHandoffScheduled = false;
      if (!mounted || _windowsUpdateHandoffChecked) return;
      final BuildContext? navigatorContext =
          appModel.navigatorKey.currentContext;
      if (navigatorContext == null ||
          !UpdateChecker.canShowDialogFromContext(navigatorContext)) {
        debugPrint(
          '[Fushi] windows update handoff reconcile deferred: '
          'navigator context unavailable',
        );
        return;
      }
      _windowsUpdateHandoffChecked = true;
      // 按本平台安装器分派（Windows launcher / macOS 换包脚本；其余平台无交接）。
      unawaited(
        UpdateChecker.reconcilePendingInstallerHandoff(
          navigatorContext,
          currentVersion,
        ),
      );
    });
  }

  /// TODO-1260：进入裸加载态时启动看门狗（只挂一个；已翻超时标记则不再重启）。
  void _startLoadingWatchdogIfNeeded() {
    if (_loadingWatchdog != null || _loadingTimedOut) return;
    _loadingWatchdog = Timer(_loadingWatchdogTimeout, () {
      if (mounted) setState(() => _loadingTimedOut = true);
    });
  }

  /// TODO-1260：离开裸加载态（初始化完成 / 落错误屏 / 迁移 / 备份导入遮罩）或用户手动
  /// 重试时取消看门狗并复位，让下一轮加载重新计时、避免过时 timer 空转触发无用 setState。
  void _cancelLoadingWatchdog() {
    _loadingWatchdog?.cancel();
    _loadingWatchdog = null;
    _loadingTimedOut = false;
  }

  /// 首帧释放 + 显窗是一次性的：`allowFirstFrame()` 只能对应一次 `deferFirstFrame()`，
  /// 所以失败后不复位调度标志（重调度会二次 allow 触发断言），而是直接兜底显窗——
  /// runner 普通启动隐藏建窗，这里不显窗进程就永远不可见。
  void _scheduleStartupFrameRelease() {
    if (_startupFrameReleaseScheduled) return;
    _startupFrameReleaseScheduled = true;
    if (!_deferStartupFrame) {
      // 离屏测试模式没压首帧、也没藏窗：没有要放的东西，只把启动计时收尾。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        StartupTimeline.mark('home-build');
        unawaited(_sealStartupTimeline());
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_releaseStartupFrame());
    });
  }

  Future<void> _releaseStartupFrame() async {
    final WidgetsBinding binding = WidgetsBinding.instance;
    bool firstFrameAllowed = false;
    try {
      StartupTimeline.mark('home-build');
      binding.allowFirstFrame();
      firstFrameAllowed = true;
      await binding.waitUntilFirstFrameRasterized;
      StartupTimeline.mark('first-frame-raster');
      if (!mounted) return;
      await _startupWindowIconRestore;
      await _revealStartupWindow();
      StartupTimeline.mark('window-shown');
      await _sealStartupTimeline();
    } catch (e) {
      debugPrint('[Fushi] startup presentation release failed: $e');
      if (!firstFrameAllowed) {
        try {
          binding.allowFirstFrame();
        } catch (e) {
          debugPrint('[Fushi] startup first frame fallback failed: $e');
        }
      }
      await _revealStartupWindowFallback();
    }
    // 首帧已上屏（或放行失败走了兜底）：之后挂载的页面照常播进场。
    FushiColdStartEntrance.finish();
    if (mounted) {
      setState(() => _initialThemePresented = true);
    }
  }

  /// 取回原生侧那一段（没实现通道的平台没有），和 Dart 段拼成一行上报。
  Future<void> _sealStartupTimeline() async {
    NativeStartupTrace? native;
    try {
      native = NativeStartupTrace.tryParse(
        await FushiChannels.startupTrace.invokeMethod<Object?>('get'),
      );
    } on MissingPluginException {
      native = null;
    } on PlatformException catch (e) {
      debugPrint('[Fushi] native startup trace unavailable: $e');
    }
    final String? timeline = StartupTimeline.seal(native: native);
    if (timeline != null) _reportStartupTimeline(timeline);
  }

  /// 启动阶段计时落三处：诊断日志（随反馈上传）、控制台（logcat / syslog）、以及
  /// `FUSHI_STARTUP_TRACE` 指向的文件（桌面 release 没有控制台，测速脚本读它）。
  void _reportStartupTimeline(String timeline) {
    ErrorLogService.instance.logDiagnostic('Startup.timeline', timeline);
    // 控制台按段界折行：logcat 单条约 1 KB，整行打会截掉后半截。
    final List<String> lines = StartupTimeline.consoleLines(timeline);
    for (int i = 0; i < lines.length; i++) {
      debugPrint(
        i == 0
            ? '[Fushi] startup timeline: ${lines[i]}'
            : '[Fushi] startup timeline +$i: ${lines[i]}',
      );
    }
    final String? tracePath = Platform.environment['FUSHI_STARTUP_TRACE'];
    if (tracePath == null || tracePath.isEmpty) return;
    try {
      File(
        tracePath,
      ).writeAsStringSync('$timeline\n', mode: FileMode.append, flush: true);
    } on FileSystemException catch (e) {
      debugPrint('[Fushi] startup trace write failed: $e');
    }
  }

  /// 隐藏建窗的唯一显窗点（含迁移后自动重启的新进程，TODO-959）：首帧光栅化后
  /// show + focus 抢回前台。
  Future<void> _revealStartupWindow() async {
    if (Platform.isWindows) {
      // BUG-5521：runner 的显窗点一次往返做完撤启动隐身（恢复最大化时窗口已被
      // SC_MAXIMIZE 显出、但一直隐身到这里）+ 显示 + 前置。分两次往返实测会让
      // 显示排在首帧后的平台线程忙碌之后、晚 3 秒。通道失败退回 window_manager
      // 显窗；隐身没撤掉则由 runner 看门狗到期强制显窗（它按「隐身 = 不可见」判）。
      try {
        await WindowCaptionChannel.showStartupWindow();
      } catch (e) {
        debugPrint('[Fushi] startup window reveal channel failed: $e');
        await windowManager.show();
      }
      try {
        await windowManager.focus();
      } catch (e) {
        debugPrint('[Fushi] startup window focus skipped: $e');
      }
    } else if (Platform.isMacOS) {
      await WindowCaptionChannel.showStartupWindow();
    }
  }

  Future<void> _revealStartupWindowFallback() async {
    try {
      await _revealStartupWindow();
    } catch (e) {
      debugPrint('[Fushi] startup window fallback show failed: $e');
    }
  }

  void _scheduleInitialThemeAnimationRestore() {
    if (_deferStartupFrame ||
        _initialThemePresented ||
        _initialThemeRestoreScheduled) {
      return;
    }
    _initialThemeRestoreScheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialThemeRestoreScheduled = false;
      if (!mounted || _initialThemePresented) return;
      setState(() => _initialThemePresented = true);
    });
  }

  /// BUG-772：present 楔死自愈动作（仅 Windows）——落盘取证 + 一次性自动重启。marker 不
  /// 存在（首次楔死）→ 认领并 restartApp（有验证过的桌面重启路径）；已存在（上次重启后
  /// 仍卡，疑驱动级 device-lost 跨进程）→ 不再重启，避免无限循环，取证已落盘供下次上传。
  /// restartApp 走 platform 线程起新进程 + 退本进程，不依赖已楔死的 raster 线程。
  void _onPresentStall() {
    final File? logFile = PresentStallLog.resolveStallLogFile();
    if (logFile != null) {
      PresentStallLog.appendStall(
        logFile,
        DateTime.now(),
        afterTimeout: _presentWatchdogTimeout,
      );
    }
    final File? marker = PresentStallLog.resolveMarkerFile();
    if (marker != null && PresentStallLog.claimRestart(marker)) {
      unawaited(ref.read(appProvider).platformServices.lifecycle.restartApp());
    }
  }

  /// 启动前的闪退报告提示出现 / 消失：重建加载页（见 [runCrashReportStartupGate]）。
  void _onCrashReportStartupPrompt() {
    if (!mounted) return;
    if (crashReportStartupPrompt.value != null) {
      // 等用户选的这段时间不是「初始化卡住」：停掉看门狗，提示消失后重新计时。
      _cancelLoadingWatchdog();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 根组件只在它真正画出来的状态变了时重建（主题 / 语言 / 字体 / 界面缩放……），
    // 不跟 AppModel 的每一次通知走。
    ref.watch(rootAppViewProvider);
    final CrashReportStartupRequest? crashPrompt =
        crashReportStartupPrompt.value;
    if (appModel.isInitialised ||
        appModel.initError != null ||
        appModel.dataRootUnavailable != null ||
        appModel.dataRootRecoveryActive ||
        _loadingTimedOut ||
        crashPrompt != null) {
      // Release the held first frame after the home page or error UI is built.
      _scheduleStartupFrameRelease();
    }
    // TODO-1260：只要不再处于「裸加载」态（已初始化 / 已落错误屏 / 迁移或备份导入有自己
    // 的进度遮罩），就撤掉加载看门狗，避免它在这些态里事后空转触发一次无用重建。
    if (appModel.isInitialised ||
        appModel.initError != null ||
        appModel.dataRootMigrationActive ||
        appModel.dataRootRecoveryActive ||
        appModel.backupImportActive) {
      _cancelLoadingWatchdog();
    }
    // Fields like locales/theme are late and only available after
    // initialise() completes. Keep the platform startup surface visible while
    // this minimal loading surface is built; do not present it as the first frame.
    //
    // Use system brightness to match the native splash and avoid a white
    // flash when the user has dark mode enabled.
    // Downgrade protection: the on-disk DB was created by a newer build. Show a
    // dedicated, NON-retryable "update your app" notice (no Retry button —
    // retrying re-runs init and fails identically; the DB is intentionally left
    // untouched). Checked BEFORE the generic init-error screen.
    final downgrade = appModel.downgradeError;
    // 最低 schema 门槛：库比本版本能升级的下限还老（或只有改名前的 hibiki.db）。
    // 与降级同一块非重试专屏，只是文案换成「先装桥接版本打开一次，再更新」。
    final legacySchema = appModel.legacySchemaError;
    if (downgrade != null || legacySchema != null) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      final ColorScheme cs = fallbackTheme.colorScheme;
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: Scaffold(
            backgroundColor: _savedSplashColor ?? cs.surface,
            body: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FushiIcon(Icons.system_update, size: 48, color: cs.primary),
                    const SizedBox(height: 16),
                    Text(
                      downgrade != null
                          ? t.db_downgrade_title
                          : t.db_legacy_schema_title,
                      style: fallbackTheme.textTheme.titleLarge?.copyWith(
                        color: cs.onSurface,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      downgrade != null
                          ? t.db_downgrade_message(
                              dbVersion: downgrade.dbVersion,
                              appVersion: downgrade.appSchemaVersion,
                            )
                          : t.db_legacy_schema_message(
                              version: kLegacySchemaBridgeAppVersion,
                              url: kLegacySchemaBridgeReleaseUrl,
                            ),
                      style: fallbackTheme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    // 降级：库比本版本新。有更新前还原点时给出「恢复更新前的数据」出口（D5）。
                    if (downgrade != null)
                      RestorePointRollbackPanel(
                        loadPoints: appModel.restorePointsForRollback,
                        companionOf: appModel.companionSrsRestorePoint,
                        onRollback: appModel.rollbackToRestorePoint,
                        onRestart: () => backupImportRestart(appModel),
                      ),
                    // 门槛提示给出可执行出口：直接打开桥接版本的 Release 页。
                    if (downgrade == null) ...[
                      const SizedBox(height: 20),
                      FushiFilledButton.icon(
                        icon: const FushiIcon(FushiIcons.openInNew, size: 18),
                        label: Text(
                          t.db_legacy_schema_release_open(
                            version: kLegacySchemaBridgeAppVersion,
                          ),
                        ),
                        onPressed: () => launchUrl(
                          Uri.parse(kLegacySchemaBridgeReleaseUrl),
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    // TODO-905: the DB could not be opened even after WAL/sidecar recovery —
    // the main fushi.db is corrupt. Show an actionable notice (the recovery
    // ladder already ran inside the open path, so a plain Retry would loop
    // forever against the same un-openable file). Checked BEFORE the generic
    // init-error screen so the user gets the corrupt-DB guidance, not a raw
    // "disk I/O error" with a dead Retry loop.
    final unrecoverable = appModel.unrecoverableDbError;
    if (unrecoverable != null) {
      // BUG-1899：「打不开」不是「坏了」。父目录不存在 / 无权限 / 只读介质 / 盘断链
      // 都会让 sqlite 报 SQLITE_CANTOPEN(14)，此前它们共用「数据库损坏，请恢复备份或
      // 清空数据」这句话——在磁盘完好的情况下把用户往清空数据上引。
      //
      // BUG-5076：卷写满（SQLITE_FULL / ENOSPC）同理——此时 sqlite 报的 malformed(11)
      // 只是「写不进去」的表象，引导必须是「腾空间再重试」，绝不能是恢复备份 / 清数据。
      // kind 的判据只在 fushi_core 的 classifyFushiDatabaseOpenFailure 一处。
      final FushiDatabaseFailureKind kind = unrecoverable.kind;
      final IconData icon = switch (kind) {
        FushiDatabaseFailureKind.cannotOpen => Icons.folder_off_outlined,
        FushiDatabaseFailureKind.insufficientSpace =>
          Icons.sd_card_alert_outlined,
        FushiDatabaseFailureKind.corrupt => FushiIcons.brokenImage,
      };
      final String title = switch (kind) {
        FushiDatabaseFailureKind.cannotOpen => t.db_cannot_open_title,
        FushiDatabaseFailureKind.insufficientSpace =>
          t.db_insufficient_space_title,
        FushiDatabaseFailureKind.corrupt => t.db_unrecoverable_title,
      };
      final String message = switch (kind) {
        FushiDatabaseFailureKind.cannotOpen => t.db_cannot_open_message,
        FushiDatabaseFailureKind.insufficientSpace =>
          t.db_insufficient_space_message,
        FushiDatabaseFailureKind.corrupt => t.db_unrecoverable_message,
      };
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      final ColorScheme cs = fallbackTheme.colorScheme;
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: Scaffold(
            backgroundColor: _savedSplashColor ?? cs.surface,
            body: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FushiIcon(icon, size: 48, color: cs.error),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      style: fallbackTheme.textTheme.titleLarge?.copyWith(
                        color: cs.onSurface,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      message,
                      style: fallbackTheme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FushiSelectableText(
                      appModel.initError!,
                      style: fallbackTheme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    // 空间不足是可恢复的外部条件：腾出空间后重试会重新开库、重新按
                    // 唯一判据分类（空间够了但库真坏了，才会落到「已损坏」专屏）。
                    if (kind == FushiDatabaseFailureKind.insufficientSpace) ...[
                      const SizedBox(height: 20),
                      FushiFilledButton.icon(
                        icon: const FushiIcon(FushiIcons.refresh, size: 18),
                        label: Text(t.retry),
                        onPressed: () => appModel.retryInitialise(),
                      ),
                    ],
                    // 库坏了 / 打不开：有更新前还原点时同样可以换回去（空间不足时不给——
                    // 换库要先写一份副本，腾出空间重试才是对的出口）。
                    if (kind != FushiDatabaseFailureKind.insufficientSpace)
                      RestorePointRollbackPanel(
                        loadPoints: appModel.restorePointsForRollback,
                        companionOf: appModel.companionSrsRestorePoint,
                        onRollback: appModel.rollbackToRestorePoint,
                        onRestart: () => backupImportRestart(appModel),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    // BUG-815: a custom data location IS configured on desktop but is currently
    // unreachable (slow/sleeping/disconnected drive). AppPaths.resolve threw
    // instead of SILENTLY opening the empty default location — that empty view
    // reads as catastrophic data loss even though the real data sits untouched
    // on the configured drive, and any content created in that empty session
    // would land in the WRONG place. Show a dedicated escape screen that NEVER
    // presents empty-as-real: default action is Retry (re-probe → use the real
    // DB once the drive wakes); an explicit, clearly-worded second button lets
    // the user consciously start with the default location (their data is NOT
    // touched) for the drive-truly-gone case. Checked BEFORE the loading branch.
    final dataRootUnavailable = appModel.dataRootUnavailable;
    if (dataRootUnavailable != null) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      final ColorScheme cs = fallbackTheme.colorScheme;
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: Scaffold(
            backgroundColor: _savedSplashColor ?? cs.surface,
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FushiIcon(
                      Icons.folder_off_outlined,
                      size: 48,
                      color: cs.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      t.data_root_unavailable_title,
                      style: fallbackTheme.textTheme.titleLarge?.copyWith(
                        color: cs.onSurface,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      isDesktopPlatform
                          ? t.data_root_unavailable_message(
                              path: dataRootUnavailable.configuredPath,
                            )
                          : t.data_root_unavailable_message_android(
                              path: dataRootUnavailable.configuredPath,
                            ),
                      style: fallbackTheme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        FushiFilledButton.icon(
                          icon: const FushiIcon(FushiIcons.refresh, size: 18),
                          label: Text(t.retry),
                          onPressed: () => appModel.retryInitialise(),
                        ),
                        // 「用默认位置启动」只对桌面自定义数据根有意义。Android 的外部
                        // 书库根就是默认位置，退回内部根只会显示一个空库、把新内容写错
                        // 地方（BUG-815 铁律），只给重试。
                        if (isDesktopPlatform)
                          FushiOutlinedButton.icon(
                            icon: const FushiIcon(Icons.folder_open, size: 18),
                            label: Text(t.data_root_use_default_button),
                            onPressed: () =>
                                appModel.retryInitialiseWithDefaultRoot(),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (appModel.initError != null) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      final ColorScheme cs = fallbackTheme.colorScheme;
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: Scaffold(
            backgroundColor: _savedSplashColor ?? cs.surface,
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FushiIcon(Icons.error_outline, size: 48, color: cs.error),
                    const SizedBox(height: 16),
                    Text(
                      t.initialization_failed,
                      style: fallbackTheme.textTheme.titleLarge?.copyWith(
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FushiSelectableText(
                      appModel.initError!,
                      style: fallbackTheme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                      // 默认菜单项（复制 / 全选 / 查询……）之外加「分享」，
                      // 走应用自己的分享通道。
                      contextMenuBuilder:
                          (
                            BuildContext context,
                            EditableTextState state,
                          ) => FushiTextContextMenu(
                            anchors: state.contextMenuAnchors,
                            buttonItems: <ContextMenuButtonItem>[
                              for (final ContextMenuButtonItem item
                                  in state.contextMenuButtonItems)
                                if (item.type != ContextMenuButtonType.share)
                                  item,
                              ContextMenuButtonItem(
                                label: t.share,
                                onPressed: () {
                                  final TextEditingValue value =
                                      state.textEditingValue;
                                  state.hideToolbar();
                                  unawaited(
                                    FushiShare.shareText(
                                      value.selection.textInside(value.text),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        FushiFilledButton.icon(
                          icon: const FushiIcon(FushiIcons.refresh, size: 18),
                          label: Text(t.retry),
                          onPressed: () => appModel.retryInitialise(),
                        ),
                        FushiOutlinedButton.icon(
                          icon: const FushiIcon(Icons.copy, size: 18),
                          label: Text(t.copy_error),
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: appModel.initError!),
                            );
                            FushiToast.show(
                              msg: t.error_copied,
                              severity: ToastSeverity.success,
                            );
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    // TODO-959: 桌面「数据存储位置」整目录迁移期间，迁移引擎会 closeDatabase()（置
    // isInitialised=false）以释放 Windows 文件锁。若直接落到下面的裸 loading 分支，背景
    // _savedSplashColor 可能为 null/深色 → 近黑 + 转圈，搬大库数秒~数分钟被误判死机。
    // 这里在 loading 分支之前拦截：改显一个带「请勿关闭」文案 + 进度条的迁移遮罩（明确
    // 主题色背景），并保证「遮罩已上屏 → closeDatabase → 搬文件」的顺序（见
    // _DataRootWidget._changeLocation 先调 beginDataRootMigration 再 migrate）。
    if (appModel.dataRootMigrationActive) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          navigatorKey: _takeoverNavigatorKey,
          home: DataRootMigrationView(
            progress: appModel.dataRootMigrationProgress,
            background: _savedSplashColor,
            // TODO-1182：失败态在同一遮罩上改显「原因 + 建议 + 重启」，用户点重启回旧根。
            failure: appModel.dataRootMigrationFailure,
            failureHint: appModel.dataRootMigrationFailureHint,
            notice: appModel.dataRootMigrationNotice,
            onRestart: () => dataRootMigrationRestart(appModel),
          ),
        ),
      );
    }
    // 启动时恢复上次中断的搬移：同一块遮罩换标题与说明。文件多时要跑很久，这里没有超时、
    // 也不给「重试」（重试只会等同一次恢复）。
    if (appModel.dataRootRecoveryActive) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: DataRootMigrationView(
            recovering: true,
            background: _savedSplashColor,
          ),
        ),
      );
    }
    // TODO-1151: 本地备份「导入/恢复」期间会 closeDatabase() 置 isInitialised=false。
    // 若落到下面的裸 loading 分支，设置页会「突然消失」变近黑转圈，导入完再 exit(0)，
    // 用户误以为崩溃/失败。这里镜像上面的迁移遮罩：running 显「正在导入备份，请勿关闭」
    // + 进度条；done 显结果，导入成功后 ~1s 自动重启（backupImportRestart 走 restartApp 真
    // 拉新进程），「立即重启」按钮保留为手动兜底可提前点；失败态不自动、由用户读完原因手点。
    // BUG-2106：**只有关库后的相位**（running/done/failed）才换根独占。validating 段
    // DB 仍打开、可取消，换根会把调用方路由连 Navigator 一起销毁（引导向导被整段摧毁），
    // 改由压在调用方页面之上的模态遮罩路由承载，见 [buildBackupValidatingOverlayRoute]。
    if (appModel.backupImportOwnsAppRoot) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          navigatorKey: _takeoverNavigatorKey,
          home: BackupImportOverlayView(
            phase: appModel.backupImportPhase!,
            message: appModel.backupImportMessage,
            background: _savedSplashColor,
            // TODO-1183: 确定进度条监听（只进度条重建，不整树重绘）。
            progress: appModel.backupImportProgress,
            onRestart: () => backupImportRestart(appModel),
            // BUG-2106：这里**不再**接 onCancel。「取消」只属于 validating 相位，而
            // validating 已不由本根分支承载（它是压在调用方页面之上的模态路由，取消按钮
            // 由 [buildBackupValidatingOverlayRoute] 的调用方接线）。本分支只剩
            // running/done/failed，本视图在这三个相位根本不渲染取消按钮。
          ),
        ),
      );
    }
    if (!appModel.isInitialised) {
      // TODO-1260：进入裸加载态即挂看门狗；超时前显示转圈，超时后显示逃生 UI。
      // 启动前的闪退报告提示在等用户选时不计时（初始化还没开始）。
      if (crashPrompt == null) _startLoadingWatchdogIfNeeded();
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      final ThemeData fallbackTheme = buildFushiFallbackTheme(brightness);
      final ColorScheme cs = fallbackTheme.colorScheme;
      if (crashPrompt != null) {
        return TranslationProvider(
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: fallbackTheme,
            home: Scaffold(
              backgroundColor: _savedSplashColor ?? cs.surface,
              body: CrashReportStartupPrompt(
                request: crashPrompt,
                reporter: CrashReporter.instance,
              ),
            ),
          ),
        );
      }
      return TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fallbackTheme,
          home: Scaffold(
            backgroundColor: _savedSplashColor ?? cs.surface,
            body: LoadingWatchdogView(
              timedOut: _loadingTimedOut,
              colorScheme: cs,
              onRetry: () {
                // 前置步骤与加载模型共用在飞任务。即使重试只是等待，也要重新计时。
                setState(_cancelLoadingWatchdog);
                appModel.retryInitialise();
              },
            ),
          ),
        ),
      );
    }

    if (!_startupFeedbackChecked) {
      _startupFeedbackChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // 首页出来了：之后再没了不算「启动即闪退」。
        PreviousExitLog.markInitialised();
        _listenRemotePush();
        _listenTrackingAutoLinks();
        // Discord 动态（桌面端、配置了应用 ID 时；其余平台返回 null）。
        _discordPresence ??= startDiscordPresence(
          ref.read(appProvider),
          prefs: ref.read(preferencesRepositoryProvider),
          leaderboard: ref.read(leaderboardServiceProvider),
        );
        // 服务端通知：先展示缓存，再后台拉一次（不支持的平台内部直接跳过）。
        _noticeFeed?.start();
        // 连续收听提醒：开关关着时只挂一个偏好监听，不起计时器。
        ref.read(listeningReminderProvider).start();
        unawaited(_checkFeedbackReplies());
        unawaited(
          offerCrashReportAfterStartup(
            context: () =>
                ref.read(appProvider).navigatorKey.currentContext ?? context,
            reporter: CrashReporter.instance,
            service: ref.read(feedbackServiceProvider),
          ),
        );
        offerSecurityKillNoticeAfterStartup(
          context: () =>
              ref.read(appProvider).navigatorKey.currentContext ?? context,
          verdict: PreviousExitLog.verdict,
        );
      });
    }

    if (!_startupPendingMinesFlushed) {
      _startupPendingMinesFlushed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _listenMiningDestinationDecided();
        _flushPendingMines();
        _promptMiningDestinationIfDue();
      });
    }

    // app 已初始化完成（走到这里说明 home 即将渲染）：若本次启动是「从 app 外
    // 打开视频」，在首帧后建/取 VideoBook 并打开播放页。只触发一次。
    if (!_externalVideoHandled && _pendingExternalVideoPath != null) {
      _externalVideoHandled = true;
      final String videoPath = _pendingExternalVideoPath!;
      _pendingExternalVideoPath = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_openExternalVideo(videoPath));
      });
    }
    // 同上，外部打开书 / 漫画。
    if (!_externalBookHandled && _pendingExternalBookPath != null) {
      _externalBookHandled = true;
      final String bookPath = _pendingExternalBookPath!;
      _pendingExternalBookPath = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_openExternalBook(bookPath));
      });
    }

    // BUG-1666：同上，冷启动带 `fushi://lookup?word=<词>` 深链时，初始化完成后
    // 排队一次显式查词并打开查词 tab（[AppModel.queueExternalLookup]）。
    if (!_lookupDeepLinkHandled && _pendingLookupDeepLinkWord != null) {
      _lookupDeepLinkHandled = true;
      final String word = _pendingLookupDeepLinkWord!;
      _pendingLookupDeepLinkWord = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(appProvider).queueExternalLookup(word);
      });
    }

    // TODO-960: live UI-language switch on desktop. [setAppLocale] no longer
    // restarts the process there (it raced the Windows single-instance mutex
    // and killed the app); it mutates [LocaleSettings] + notifyListeners
    // instead. Most of the UI reads the global Method A `t`, which does NOT
    // rebuild on a [LocaleSettings] change on its own, so this locale-keyed
    // [KeyedSubtree] remounts the whole app subtree whenever the display
    // language changes, forcing every widget (incl. global-`t` readers) to
    // re-resolve its strings. (The generated [TranslationProvider] takes no
    // `key`, so the key lives on the enclosing [KeyedSubtree].) The remount
    // returns to [home]; this is acceptable (a real restart also dropped the
    // navigation stack) and only fires on an explicit language change, not on
    // ordinary [notifyListeners] ticks.
    _scheduleInitialThemeAnimationRestore();
    final NoticeFeed noticeFeed = _noticeFeed ??= NoticeFeed.forFushi(
      prefs: appModel.prefsRepo,
      executableVersion: appModel.packageInfo.version,
      channel: () => appUpdateChannelOf(ref.read(appProvider)).name,
    );
    final ThemeData lightTheme = appModel.themeNotifier.theme;
    final ThemeData darkTheme = appModel.themeNotifier.darkTheme;
    return KeyedSubtree(
      key: ValueKey<String>('app-locale-${locale.toLanguageTag()}'),
      child: TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorKey: appModel.navigatorKey,
          // 与 navigatorKey 同理：根重挂（locale KeyedSubtree 等）时 messenger 被
          // reparent 而非销毁，已显示的 SnackBar 不会变成关不掉的僵尸条。
          scaffoldMessengerKey: appModel.scaffoldMessengerKey,
          // Resets the focus highlight to touch on every route push/pop so a ring
          // lit by keyboard/gamepad navigation on one page is not carried onto the
          // freshly-entered page (BUG-398).
          navigatorObservers: <NavigatorObserver>[
            appModel.focusHighlightObserver,
            // 卡顿黑匣子的操作轨迹：页面 push / pop（黑匣子关着时直接返回）。
            InteractionTrail.instance.navigatorObserver,
            floatingBallRouteObserver,
            // 反馈自动截图要等转场走完再截（BUG-3097）。
            feedbackRouteTransitions,
            // 阅读器靠它看见「整页路由盖住正文」（悬浮球打开反馈中心等），停表。
            appModel.routeObserver,
            // 学习计时的「被盖住」判据：学习页之上压着任何未豁免的模态路由就停表
            // （BUG-3994；整页 / 对话框 / 侧板 / 菜单一视同仁，新入口无需各自接线）。
            studyCoverTracker,
            // 页面离场时核对 Windows 拖入注册、丢了才重注册并记诊断（BUOxDR9WIJ）。
            desktopDropRouteObserver,
            // 第二块屏：顶屏当前是哪个页面（companion 的上下文）。
            companionContextRouteObserver,
          ],
          home: home,
          locale: locale,
          // material_ui 的 delegates 已含 Cupertino + Widgets 三份本地化。
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: appModel.locales.values,
          themeMode: themeMode,
          theme: lightTheme,
          darkTheme: darkTheme,
          // 桌面端自动滚动条：外观不变，按偏一点也能抓住拇指拖、点轨道不再
          // 整页乱跳（见 FushiScrollBehavior）。
          scrollBehavior: const FushiScrollBehavior(),
          // 换主题的过渡由下面 builder 里的 [FushiThemeCrossFade] 画（旧画面整屏
          // 淡出）；框架自带的逐帧插值会让整棵树重建几十次，关掉。
          themeAnimationStyle: AnimationStyle.noAnimation,
          // This is responsible for the initialising the global spacing across
          // the entire project, making use of the [spaces] package.
          builder: (context, child) {
            _scheduleWindowsUpdateHandoffReconcile();
            final cs = Theme.of(context).colorScheme;
            // 推给原生窗口的颜色一律取**目标**主题，而不是 builder 所在
            // AnimatedTheme 里逐帧插值出来的过渡主题（BUG 见下方 setCaptionColors
            // 注释）：主题交叉过渡 280ms 内 builder 每帧重跑，插值色每帧都不同，
            // 原生侧每次都 DwmSetWindowAttribute + FillSurfaceBackdrop 整窗铺底，
            // 切主题 / 切深色时整页连闪十几下。
            final ThemeData settledTheme = fushiSettledTheme(
              themeMode: themeMode,
              platformBrightness: MediaQuery.platformBrightnessOf(context),
              light: lightTheme,
              dark: darkTheme,
            );
            final ColorScheme settled = settledTheme.colorScheme;
            // BUG-1916: this is no longer about the *caption* — the Windows
            // native caption is hidden for good (see main()), and the themed
            // native title bar this call used to feed was correctly deleted
            // with it (`3c4a5960f8`). The same channel now also drives the
            // runner's own window-surface backdrop brush
            // (`FlutterWindow::ApplyCaptionColors` → `Win32Window::
            // SetBackdropColor`), and that surface is very much alive: DWM
            // animates it — not the Flutter view's composition layer — during
            // maximize / restore / DPI transitions, so whatever colour it holds
            // shows for a frame. Without this push the brush stays at the
            // TODO-959 cold-start splash teal forever and every maximize flashes
            // it (measured 100% of the window at +43ms). Hence: pushed
            // unconditionally, not behind a title-bar capability check — the
            // DwmSetWindowAttribute half is a harmless no-op under a hidden
            // caption, and the channel de-dupes identical values, so this is
            // cheap per rebuild. Guarded by
            // `test/build/win_resize_backdrop_guard_test.dart` (the native chain
            // is only as good as what Dart feeds it).
            WindowCaptionChannel.setCaptionColors(
              caption: settled.surface,
              text: settled.onSurface,
            );
            // Glass design system: ask for the system window material (Windows
            // 11 Mica via the runner, macOS NSVisualEffectView vibrancy). The
            // home shell only turns translucent once the platform reports
            // success (`systemBackdropActive`), so Win10 / others stay solid.
            syncWindowSystemBackdrop(
              context,
              dark: settled.brightness == Brightness.dark,
            );
            // Drive the status/navigation bar icon brightness from the *live*
            // theme so switching themes repaints the system bars. The builder
            // reruns on every theme change, so the AnnotatedRegion re-emits the
            // matching overlay style.
            // BUG-1619：整棵 app 焦点树的闸门——主窗不在前台时任何 requestFocus
            // 都不生效，杜绝「Dart 请求焦点 → 引擎 SetFocus(FlutterView) → Win32
            // 连带激活主窗」把主界面抢到用户的游戏 / 浏览器前面。见
            // [MainWindowFocusGate] 的完整推导。
            final TextStyle? bodyMedium = Theme.of(
              context,
            ).textTheme.bodyMedium;
            final Widget gated = MainWindowFocusGate(
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: fushiSystemOverlayStyle(cs.brightness),
                child: CupertinoTheme(
                  data: fushiCupertinoTheme(
                    cs,
                    fontFamily: appModel.appFontFamily,
                    fontFamilyFallback: bodyMedium?.fontFamilyFallback,
                    locale: bodyMedium?.locale,
                    textBaseline: bodyMedium?.textBaseline,
                  ),
                  // 玻璃设计系统的组件配色 / 渲染档位作用域（结构恒定，
                  // 见 FushiGlassScope 类注释）。
                  // LegacyDesignCompatibility：把新 material_ui / cupertino_ui
                  // 主题与本地化桥给仍用 SDK 旧 Material / Cupertino 的第三方
                  // 组件（必须在上面这层 CupertinoTheme 之内）。
                  child: LegacyDesignCompatibility(
                    child: FushiGlassScope(
                      child: LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints constraints) {
                          final Size viewport =
                              constraints.hasBoundedWidth &&
                                  constraints.hasBoundedHeight
                              ? constraints.biggest
                              : MediaQuery.sizeOf(context);
                          final double uiScale = appModel.themeNotifier
                              .resolveAppUiScaleForViewport(
                                viewport: viewport,
                                platform: Theme.of(context).platform,
                              );
                          Widget navigation = wrapWithGlobalNavigation(
                            navigatorKey: appModel.navigatorKey,
                            focusNavigationEnabled: appModel
                                .prefsRepo
                                .experimentalFocusNavigationEnabled,
                            registry: appModel.shortcutRegistry,
                            // 全局快捷键「呼出 AI 助手」（D4 ②，默认 Ctrl+J / ⌘J）：
                            // AI 模块关着时不认领。
                            openAiAssistant: () =>
                                openAiAgentFromShortcut(appModel),
                            // 全局快捷键「打开待发卡片」（应用内反馈 OElRvCndxk，默认
                            // 不绑键）：与「查看队列」同一个落点。
                            openPendingCards: () => openPendingMinesPage(
                              appModel.navigatorKey.currentState,
                            ),

                            // BUG-1349（第二处根因）：焦点导航层（FushiFocusRoot 的
                            // fallbackNode）必须在全局导航层**之内**。键事件沿焦点树
                            // 冒泡：fallbackNode 若在 wrapWithGlobalNavigation 之外，
                            // 零受管目标页把焦点回收到兜底节点后，Esc/全局快捷键根本
                            // 到不了全局处理器——整个全局键处理静默失效。
                            child: _wrapFocusNavigation(
                              enabled: appModel
                                  .prefsRepo
                                  .experimentalFocusNavigationEnabled,
                              // TODO-354 ①：常驻悬浮字幕查词宿主覆盖在导航之上，让书架/
                              // 首页开的悬浮字幕（无 reader）点词也能在主窗口弹查词。无
                              // 挂起请求时整层 IgnorePointer 透传，不抢任何页面的命中测试。
                              // 全局悬浮球（docs/specs/2026-09-28-floating-ball.md）
                              // 在查词宿主之下：球点出的查词弹窗要盖在球上。
                              child: Stack(
                                children: <Widget>[
                                  // 反馈截图截的是这一层（页面本身，不含悬浮球等
                                  // 全局浮层），见 captureFeedbackScreenshot。
                                  RepaintBoundary(
                                    key: feedbackScreenshotBoundaryKey,
                                    // iOS / macOS 的 Live Activity / 菜单栏播放条与小组件按钮
                                    // 回调宿主（其它平台原样透传）；快照走 [WidgetSnapshotSource]。
                                    child: AppleWidgetsHost(
                                      // NSFW 封面状态（拍板台 w04vrhUAaX）挂在
                                      // 导航器之上，所有路由 / 对话框都读得到。
                                      // 上锁作品的显示口径（唯一过滤入口）与 NSFW
                                      // 封面模糊并排挂在导航器之上，对话框 / 菜单
                                      // 也读得到。
                                      child: MediaVisibilityHost(
                                        child: MediaNsfwStateHost(
                                          child: child!,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const AppFloatingBallHost(),
                                  const FloatingLyricLookupHost(),
                                  // galgame Hook 浮窗（native 窗口）跟随 app 主题。
                                  const GalHookOverlayThemeSync(),
                                  // 状态监测悬浮小窗（默认关）：最上层、整层不吃点击。
                                  const StatusMonitorOverlayHost(),
                                  // 墨水屏「每 N 页全刷」的黑屏闪刷：最顶层，盖住
                                  // 悬浮球、状态监测小窗等一切浮层（整屏都要刷），
                                  // 平时为空且不吃指针。
                                  EinkFullRefreshHost(
                                    controller: appModel.einkFullRefresh,
                                  ),
                                ],
                              ),
                            ),
                          );
                          navigation = FushiAppUiScale(
                            scale: uiScale,
                            // 通知层包住整个 navigator（含全局浮层）：横幅 / 全屏层
                            // 对压栈出去的页面同样生效；放在全局导航层之外，全屏层
                            // 拿着焦点时按键不会冒泡到全局快捷键去翻下面的路由。
                            // 自绘顶栏在更外层，窗口按钮始终可用。
                            child: NoticeLayer(
                              feed: noticeFeed,
                              navigatorKey: appModel.navigatorKey,
                              localDialog: takeLocalStartupNotice,
                              child: navigation,
                            ),
                          );
                          // 自绘顶栏的唯一门控就是这条启动闩（Windows / macOS 由
                          // `main()` 置位）：不再叠一层 `Platform.isWindows`，否则
                          // macOS 明明已经隐藏了系统标题栏与交通灯，却拿不到替代顶栏
                          // ——窗口既没有标题也没有最小化/关闭按钮。
                          if (FushiDesktopTitleBar.isEnabled) {
                            navigation = ListenableBuilder(
                              // The home rail is only on screen while the home
                              // shell is the top route; opening a media item
                              // covers it, so the title has to
                              // un-indent with it. `navigation` is passed through
                              // as the unchanging `child`, so flipping this never
                              // rebuilds the navigator subtree.
                              listenable: Listenable.merge(<Listenable>[
                                appModel.mediaOpenNotifier,
                                appModel.navRailExpandedNotifier,
                              ]),
                              builder: (BuildContext context, Widget? child) {
                                final bool mediaOpen =
                                    appModel.mediaOpenNotifier.value;
                                final WindowSizeClass sizeClass =
                                    windowSizeClassForWidth(viewport.width);
                                final bool railVisible =
                                    !mediaOpen &&
                                    sizeClass != WindowSizeClass.compact;
                                // 主导航占掉的宽（玻璃 208 贴边侧栏 / MD3 220
                                // 展开 rail / 收起窄条 / Apple 顶部标签栏 0），
                                // 标题跟着它缩进；与首页外壳同一份形态判据
                                // （尺寸档 + 手动收展记忆）。
                                final double railWidth =
                                    adaptiveNavLeadingWidth(
                                      context,
                                      resolveAdaptiveNavLayout(
                                        context,
                                        sizeClass: sizeClass,
                                        userExpanded: appModel
                                            .navRailExpandedNotifier
                                            .value,
                                      ),
                                    );
                                return FushiDesktopTitleBar(
                                  // The native-sized frame sits outside app UI
                                  // zoom; align its title with the visually scaled
                                  // home rail. Breakpoint and rail width both come
                                  // from the widgets that own them (HomePage's
                                  // size class / adaptiveNavRail), so they cannot
                                  // drift apart behind a copied literal.
                                  leadingInset: railVisible
                                      ? railWidth * uiScale
                                      : 0,
                                  title: ValueListenableBuilder<HomeTab>(
                                    valueListenable: homeShellTabNotifier,
                                    builder:
                                        (
                                          BuildContext context,
                                          HomeTab tab,
                                          Widget? _,
                                        ) {
                                          return Text(
                                            homeNavItemFor(tab).label,
                                          );
                                        },
                                  ),
                                  child: child!,
                                );
                              },
                              child: navigation,
                            );
                          }
                          return navigation;
                        },
                      ),
                    ),
                  ),
                ),
              ),
            );
            // BUG-2834：全 app 鼠标滚轮无极滚动，一处接住所有滚动区。
            // 第二块屏：新副屏出现时在主屏问一次「要用这块屏幕吗」（auto 策略）。
            return SecondScreenApprovalHost(
              openLink: _openCompanionLink,
              // 启动首帧从 fallback 主题切到持久化主题时不淡变；墨水屏下始终关闭
              // （中间灰帧每帧一次局部刷新）。
              child: FushiThemeCrossFade(
                enabled:
                    _initialThemePresented && !appModel.themeNotifier.einkMode,
                child: SmoothWheelScrollScope(child: gated),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 根组件的壳层副作用：排队的链接落地、小组件快照、长按图标菜单、托盘菜单。由
  /// [initState] 里对 [rootShellInputsProvider] 的订阅触发（根组件进入正常界面那一刻、
  /// 以及此后输入每变一次），各自幂等 / 按签名去重。
  void _syncShellIntegrations() {
    final AppModel appModel = ref.read(appProvider);
    // 「关闭到托盘」按键订阅：偏好装载后才订（根组件进入正常界面这一刻起），装载前
    // 没有偏好可订。订阅随本 State 一起撤。
    _closeToTraySubscription ??= ref.listenManual<bool>(
      prefProvider(kDesktopCloseToTrayPref),
      (bool? _, bool _) {
        if (ref.read(rootShellInputsProvider) != null) _syncDesktopTray();
      },
    );
    if (_pendingAnkiMobileDeliveries.isNotEmpty) {
      unawaited(_drainAnkiMobileDeliveries());
    }
    final AnkiMobileInfoReturnTrigger? infoReturn =
        _pendingAnkiMobileInfoReturn;
    if (infoReturn != null) {
      _pendingAnkiMobileInfoReturn = null;
      unawaited(_consumeAnkiMobileInfoReturn(infoReturn));
    }
    _scheduleCardSourceNavigation();
    _schedulePairLinks();
    _appShortcuts.schedule();
    _widgetLinks.schedule();
    _leaderboardLinks.schedule();
    _yearWrappedLinks.schedule();
    _subtitleGenerateLinks.schedule();
    // 桌面冷启动 argv 里的链接：此刻已就绪，与热启动转交同一个分流口。
    if (_pendingArgvIncomingLinks.isNotEmpty) {
      final List<String> argvLinks = List<String>.of(_pendingArgvIncomingLinks);
      _pendingArgvIncomingLinks.clear();
      for (final String link in argvLinks) {
        unawaited(handleIncomingUrl(data: link, isInitial: true));
      }
    }
    // 小组件快照：初始化完成后的首帧起订阅一次（只启动一次）；之后界面语言 / 模块开关
    // 变化由 [onContextChanged] 去重后触发。
    if (!_widgetSnapshotsStartScheduled && _widgetSnapshots.enabled) {
      _widgetSnapshotsStartScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _widgetSnapshots.start();
      });
    }
    _widgetSnapshots.onContextChanged(appModel);
    // 长按图标菜单跟着模块开关与界面语言走，发布器按签名去重，平时不过通道。
    AppShortcutsPublisher.instance.sync(
      AppShortcut.available(appModel.moduleVisibility),
      labelOf: (AppShortcut shortcut) => homeNavItemFor(shortcut.homeTab).label,
      disabledMessage: t.module_disabled_hint,
    );
    _syncDesktopTray();
  }

  ProviderSubscription<bool>? _closeToTraySubscription;

  /// 托盘菜单：跟着模块开关、界面语言与「关闭到托盘」走，按签名去重。
  void _syncDesktopTray() {
    final AppModel appModel = ref.read(appProvider);
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    DesktopTray.instance.sync(
      items: buildDesktopTrayMenu(
        isModuleEnabled: appModel.moduleVisibility.isEnabled,
        labelOf: _trayEntryLabel,
        screenOcrAvailable: isDesktopSystemBallPlatform,
        clipboardLookupAvailable: true,
      ),
      tooltip: 'Fushi',
      closeToTray: prefs.desktopCloseToTray,
      askBeforeClose: !prefs.containsKey(kDesktopCloseToTrayPref.name),
    );
  }

  /// Responsible for managing global app-wide state. 只取句柄、不订阅：根组件订阅的是
  /// [rootAppViewProvider]（[build] 第一行），副作用走 [initState] 里的 `ref.listenManual`。
  AppModel get appModel => ref.read(appProvider);

  /// The application will open to this page upon startup.
  Widget get home => _isMainIntent ? const HomePage() : const Scaffold();

  ThemeMode get themeMode => appModel.themeNotifier.themeMode;

  /// The current app chrome locale, dependent on the display language.
  Locale get locale => appModel.appLocale;
}

/// 焦点导航层（[FushiFocusRoot] 焦点控制器 + [FushiFocusRing] 可见焦点环）
/// **恒定挂载，行为按实验开关门控**。禁用时 [FushiFocusRoot.maybeControllerOf]
/// 返回 null（各组件据此走原生焦点遍历，语义与「未包裹」时代逐字节一致）、
/// 焦点环不绘制。
///
/// **挂载位置纪律（BUG-1349）**：本层必须位于 [wrapWithGlobalNavigation]
/// **之内**——fallbackNode 是可聚焦节点，键事件沿焦点树只向祖先冒泡；挂在全局
/// 导航层之外时，零受管目标页把焦点回收到兜底节点后，Esc / 全局快捷键全部
/// 到不了全局处理器（详情页 Esc 失效正是此故障 + escape 解析遮蔽的叠加）。
///
/// 用户实报（2026-07-22）：旧实现按开关插/拔这两层——切「键盘/手柄焦点导航」
/// 开关时整棵 app 子树因结构变化被重挂载，被切的 Switch 以新状态直接 mount，
/// 滑块动画消失（其余开关都有动画）。结构恒定后 Element 全保留，动画回归，
/// 顺带不再丢各页滚动位置。
Widget _wrapFocusNavigation({required bool enabled, required Widget child}) {
  return FushiFocusRoot(
    enabled: enabled,
    child: FushiFocusRing(enabled: enabled, child: child),
  );
}
