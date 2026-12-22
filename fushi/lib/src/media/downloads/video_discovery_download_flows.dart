import 'dart:async';
import 'dart:io';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:fushi/src/media/downloads/download_execution_target.dart';
import 'package:fushi/src/media/downloads/torrent_acquisition_backend.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_check_page.dart'
    show showInterconnectUnreachableNotice;
import 'package:fushi/src/pages/implementations/home_nav_peek.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/app_model.dart'
    show
        AppModel,
        appProvider,
        appUpdatesProvider,
        dictionaryLookupProvider,
        interconnectNetworkCheckServicesProvider,
        localAudioProvider,
        syncHostProvider;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show BoxParentData, RenderShiftedBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:fushi_anki/fushi_anki.dart' show AnkiMediaDedupReport;
import 'package:fushi/src/anki/anki_media_dedup_dialogs.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_mini_bar.dart';
import 'package:fushi/src/onboarding/recommended_pack_tutorial_prompt.dart';
import 'package:fushi/src/onboarding/recommended_pack_tutorial_state.dart';
import 'package:fushi/src/updates/update_probes.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeInset,
        FushiShellInlineTitle,
        fushiMastheadOuterGap,
        kFushiFloatingChromeGap;
import 'package:fushi/src/utils/components/nav_rail_brand_button.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/pages/implementations/managed_video_source_prompt.dart';
import 'package:fushi/src/sync/background_tasks_indicator.dart';
import 'package:fushi/src/sync/interconnect_download_background_tasks.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/pages/implementations/interconnect_download_tasks_page.dart'
    show openInterconnectDownloadTasksPage;
import 'package:fushi/src/sync/desktop_foreground_guard.dart';
import 'package:fushi/src/anki/anki_media_dedup_runner.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show ankiRepositoryProvider;
import 'package:fushi/src/anki/lapis_template_service.dart';
import 'package:fushi/src/leaderboard/leaderboard_paired_login.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/source_library/source_auto_scan.dart';
import 'package:fushi/src/media/source_library/source_kind_ui.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/source_library/source_scan_temp.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/collections/collection_continue.dart';
import 'package:fushi/src/sync/interconnect_assistant_client.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_host_failure_text.dart';
import 'package:fushi/src/sync/interconnect_subscription_client.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart'
    show HostSubscriptionCreateRequest;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/assistant/video_acquisition_assistant_host.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/media/torrent/magnet_utils.dart'
    show magnetUriFromInfoHash;
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_service.dart';
import 'package:fushi/src/media/video/acquisition/app_video_acquisition_assembly.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi/src/media/video/acquisition/remote_video_acquisition_session.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_service.dart';
import 'package:fushi_engine/media/video/download/video_discovery_submit.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/ai_video_acquisition_page.dart';
import 'package:fushi/src/pages/implementations/game_stream_client_page.dart';
import 'package:fushi/src/pages/implementations/game_stream_library_page.dart';
import 'package:fushi_engine/media/video/discovery/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi/src/media/drag_drop/drop_surface_scope.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart'
    show VideoSubtitleCandidate;
import 'package:fushi/src/media/video/video_subtitle_attach.dart';
import 'package:fushi/src/media/video/video_subtitle_attach_messages.dart';
import 'package:fushi/src/media/video/metadata/video_country_display.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart'
    show VideoSourceWorkPlanner;
import 'package:fushi_engine/ai/ai_video_acquisition_assistant.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi/src/media/video/metadata/video_source_scrape_dialog.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_cleanup_action.dart';
import 'package:fushi/src/media/video/metadata/video_local_index_rebuild.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart'
    show shouldOpenInWebVideoPlayer;
import 'package:fushi/src/media/video/video_player_controller.dart'
    show VideoPlayerController;
import 'package:fushi/src/mining/web_mine_background.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi/src/pages/implementations/web_video_fushi_page.dart'
    show WebVideoFushiPage;
import 'package:fushi/src/pages/implementations/video_discovery_acquisition_dialogs.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_page.dart'
    show VideoDiscoveryController;
import 'package:fushi/src/pages/implementations/video_library_shell.dart';
import 'package:fushi/src/pages/implementations/shell_layout_choice_dialog.dart'
    show maybeShowShellLayoutChoice;
import 'package:fushi/src/pages/implementations/browse_moved_notice.dart'
    show maybeShowBrowseMovedNotice;
import 'package:fushi/src/profile/combo/combo_migration_report_dialog.dart'
    show maybeShowComboMigrationNotice;
import 'package:fushi/src/profile/profile_view_model.dart'
    show profileRepositoryProvider;
import 'package:fushi/src/pages/implementations/overwrite_snapshot_notice.dart'
    show maybeShowOverwriteSnapshotNotice;
import 'package:fushi/src/pages/implementations/android_storage_move_prompt.dart'
    show maybeShowAndroidStorageMoveBackPrompt, maybeShowLibraryVanishedAlert;
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart'
    show openFeedbackComposeWith;
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show startAndroidDocumentsMigration;
import 'package:fushi/src/pages/implementations/media_server/media_server_browse_page.dart'
    show MediaServerEntry, pushMediaServerPlayer;
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart'
    show MediaServerSession, MediaServerPlayRequest;
import 'package:fushi/src/media/video/discovery/video_work_acquisition_backends.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart'
    show MihonExtensionsPage;
import 'package:fushi/src/pages/implementations/media_server/media_server_server_list_view.dart'
    show openMediaServerSettings;
import 'package:fushi/src/settings/video_resource_site_settings_link.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart'
    show MediaServerConfig;
import 'package:fushi/src/media/video/media_server/media_server_library.dart'
    show MediaServerVideoLibrary;
import 'package:fushi/src/sync/remote_library_cache.dart'
    show remoteLibraryCacheProvider;
import 'package:fushi/src/media/audiobook/now_listening_mini_bar.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/media/manga/manga_library_page.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/browse_page.dart';
import 'package:fushi/src/pages/implementations/fushi_settings_page.dart';
import 'package:fushi/src/pages/implementations/home_dashboard_page.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_game_page.dart';
import 'package:fushi/src/pages/implementations/home_reader_page.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/pages/implementations/shared_lookup_popup_host.dart';
import 'package:fushi/src/pages/implementations/onboarding_wizard_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/pages/implementations/web_hub_page.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/src/pages/implementations/home_module_swipe.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_error_text.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/apple_sidebar_library_host.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart'
    show FushiFocusController, FushiFocusRoot;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show GamepadButton, ModifierKey;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show
        GamepadButtonIntent,
        arrowFocusMoveDirection,
        arrowKeyClaimedByFocus,
        arrowTraversalDirection,
        dispatchNativeGamepadButtonIntent,
        focusedEditableText,
        resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction, resolveMouseBindingAction;
import 'package:fushi/src/shortcuts/page_scroll_shortcuts.dart'
    show pageScrollRequestFor;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show SurfaceShortcutHit, resolveSurfaceShortcut;
import 'package:fushi/src/shortcuts/text_field_key_ownership.dart'
    show keyTypesIntoFocusedTextField;
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        MediaCollectionItemRow,
        MediaCollectionRow,
        MediaKind,
        MediaSourceRow,
        SourceContentMode,
        SourceLibraryKind,
        VideoBookRow,
        VideoDownloadJobLifecycle,
        VideoDownloadJobRow,
        VideoDownloadJobStage,
        VideoDownloadSubscriptionRow,
        VideoMetadataProviderIdentityRow,
        VideoMetadataWorkRow,
        VideoSourceScrapeRunRow,
        VideoSourceScrapeSettingRow,
        rootRegistry;
import 'package:fushi_engine/sync/lookup_query.dart';

/// 视频发现条目上的下载动作（首页经 [VideoDiscoveryDownloadFlows] 拿到）：搜资源、订阅、搜字幕、
/// 取消在飞任务。每次动作都现取 AppModel 与下载中心，不绑定某一代。
class AppVideoDiscoveryDownloadFlows implements VideoDiscoveryDownloadFlows {
  const AppVideoDiscoveryDownloadFlows(this._ports);

  final VideoDiscoveryDownloadPorts _ports;

  AppModel get _appModel => _ports.appModel();
  DownloadCenterHost get _downloads => _appModel.downloadCenter.full;
  VideoBookRepository get _videoRepository => _ports.videoRepository();

  @override
  VideoAcquisitionChannelBackend torrentChannel(VideoDiscoveryItem item) =>
      TorrentAcquisitionBackend(
        registry: () => _downloads.videoResourceRegistry,
        openSearch: (BuildContext context) => searchResource(context, item),
        configure: openVideoResourceSiteSettings,
      );

  /// 取消本作品当前在飞的下载任务。
  ///
  /// 逐条调 [VideoDownloadPipelineService.cancelJob]：它对已完成的任务会拒绝，
  /// 这里不预判——状态流是异步的，读到的 activeJobIds 可能已经过期，让服务层
  /// 用真值裁决。任一条失败不影响其余（一条取消不了不该把其他几条也留下）。
  @override
  Future<void> cancelDownloads(List<String> jobIds) async {
    if (jobIds.isEmpty) return;
    final VideoDownloadPipelineService? pipeline =
        _downloads.videoDownloadPipelineService;
    if (pipeline == null) return;

    // 一颗按钮会停掉**该作品全部**在飞任务，而这个入口的动机场景恰恰是「A 下错
    // 了再下 B」—— 不确认就点等于把 A 和 B 一起干掉。条数摆出来让用户自己判断。
    final BuildContext? dialogContext = _ports.hostContext();
    if (dialogContext == null || !dialogContext.mounted) return;
    final FushiDestructiveConfirmResult? confirmed =
        await showAppDialog<FushiDestructiveConfirmResult>(
          context: dialogContext,
          builder: (BuildContext _) => FushiDestructiveConfirmDialog(
            title: t.video_discovery_cancel_downloads_title,
            message: t.video_discovery_cancel_downloads_body(n: jobIds.length),
            confirmLabel: t.cancel,
            leadingIcon: Icons.close,
          ),
        );
    if (confirmed == null) return;

    int cancelled = 0;
    for (final String jobId in jobIds) {
      try {
        await pipeline.cancelJob(jobId);
        cancelled++;
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'HomePage.cancelVideoDiscoveryDownload',
          e,
          stack,
        );
      }
    }
    // 一条都没取消掉必须说话：cancelJob 在 backendTaskId 还没落库、或后端解析不
    // 出来时会失败，而 UI 这边什么都不变 —— 用户只看到「点了没反应，还在下」。
    final BuildContext? messageContext = _ports.hostContext();
    if (cancelled == 0 && messageContext != null && messageContext.mounted) {
      _ports.showMessage(
        messageContext,
        t.video_discovery_cancel_downloads_failed,
      );
    }
    // 不必手动戳刷新信号：cancelJob 落库后 watchVideoDownloadJobs() 会自己让
    // 状态流重新求值（见 _watchVideoDiscoveryStatus 的三条订阅）。
  }

  @override
  Future<void> searchResource(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final VideoResourceRegistry? registry = _downloads.videoResourceRegistry;
    final VideoDownloadPipelineService? pipeline =
        _downloads.videoDownloadPipelineService;
    // 下载可以交给已配对 host（设计 §3.3，手机让电脑下）：先探一遍，有 host 时
    // 本地下载后端 / 落地源都不是硬前置——手机上常常两个都没有。
    final InterconnectDownloadClient downloadClient =
        InterconnectDownloadClient(repo: SyncRepository(_appModel.database));
    // client 被 onRemoteSubmit 闭包捕获：页面关掉（push 返回）或提前 return 时关。
    try {
      final List<InterconnectCapabilityOutcome<HostDownloadTarget>> outcomes =
          await downloadClient.probeAllOutcomes();
      final List<HostDownloadTarget> remoteTargets = <HostDownloadTarget>[
        for (final InterconnectCapabilityOutcome<HostDownloadTarget> o
            in outcomes)
          if (o is InterconnectCapabilityAvailable<HostDownloadTarget>)
            o.target,
      ];
      if (!context.mounted) return;
      // 本机跑不了、一台可用 host 也没有时，先把能动手解决的原因说出来（重新配对、
      // 证书变了、版本旧 / 能力没开），而不是只剩一句「去配置下载后端」；本机能下
      // 时远端用不了不是故障，不说。
      final String? reason = interconnectRemoteOnlyFailureNotice(
        outcomes,
        localRunnable: registry != null && pipeline != null,
      );
      if (reason != null) FushiToast.show(msg: reason);
      if (registry == null || (pipeline == null && remoteTargets.isEmpty)) {
        unawaited(_ports.promptBackendSetup(context));
        return;
      }
      // 本机没有管线时「本机」这一档根本提交不了：不列本地落地源，下拉只剩 host。
      final List<MediaSourceRow> sources = pipeline == null
          ? const <MediaSourceRow>[]
          : remoteTargets.isEmpty
          ? await _ports.managedSourcesOrPrompt(context)
          : await _downloads.getManagedVideoDownloadSources();
      // PR #1021 把「后端 runtime 是否可用」延后到真正提交下载时（target 在
      // onSubmit 里取），后端没配好也能先搜资源。但「有没有受管视频来源」是另一
      // 回事：没有落地文件夹时来源下拉是空的、提交按钮永远灰着，所以 BUG-1872 的
      // 引导必须留在打开页面之前。两个原因本来就是两条分支，别再合成一条。
      // 有 host 可用时例外：落点在 host，没有本地来源也能下。
      if (!context.mounted || (sources.isEmpty && remoteTargets.isEmpty)) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => VideoDiscoveryResourceSearchPage(
            item: item,
            registry: registry,
            sources: sources,
            defaultSourceId: _appModel.prefsRepo.videoDownloadTargetSourceId,
            // 后端 runtime 的可用性延后到提交时才判（见上），所以「后端没配好」这条
            // 失败必然发生在页面里。页面自己拿不到 AppModel，把配置引导按端口注入，
            // 失败态那句话才有一颗能真正解决它的按钮。
            onConfigureBackend: _ports.promptBackendSetup,
            resolveAliases: _ports.resolveAliases,
            remoteTargets: remoteTargets,
            defaultRemoteTargetUrl:
                _appModel.prefsRepo.downloadExecutionHostUrl,
            onRemoteSubmit:
                (VideoDiscoveryRemoteDownloadSelection selection) async {
                  final VideoResourceCandidate resource = selection.resource;
                  // host 只收磁链：索引器没给现成磁链就用 infoHash 造一条；两者都没有
                  // （Torznab 只给 .torrent 地址）的候选投不了远端，如实报。
                  final String? infoHash = resource.infoHash;
                  final String? magnet =
                      resource.magnetUri ??
                      (infoHash == null
                          ? null
                          : magnetUriFromInfoHash(
                              infoHash,
                              displayName: resource.title,
                            ));
                  if (magnet == null) {
                    throw const HostDownloadException('magnet_only');
                  }
                  await downloadClient.addMagnet(
                    selection.target,
                    magnetUri: magnet,
                    title: resource.title,
                    mediaKind:
                        selection.media.mediaKind == VideoMetadataMediaKind.tv
                        ? 'tv'
                        : 'movie',
                  );
                },
            onSubmit: (VideoDiscoveryDownloadSelection selection) async {
              if (pipeline == null) {
                // 本机没有管线时 sources 为空、「本机」档不渲染，这里到不了；留
                // 一道硬门免得日后有人把 sources 接回来。
                throw const VideoDownloadPipelineActionRequired(
                  'no local download pipeline',
                );
              }
              final VideoDownloadBackendTarget target = await _downloads
                  .currentVideoDownloadBackendTarget();
              await enqueueLocalVideoDownload(
                pipeline: pipeline,
                coverUrl: item.posterUrl,
                selection: selection,
                target: target,
              );
            },
          ),
        ),
      );
    } finally {
      downloadClient.close();
    }
  }

  @override
  Future<void> subscribe(BuildContext context, VideoDiscoveryItem item) async {
    final List<VideoDownloadSubscriptionRow> existing =
        await matchingVideoDiscoverySubscriptions(
          _appModel.database,
          item.reference,
        );
    if (!context.mounted) return;
    if (existing.any((VideoDownloadSubscriptionRow row) => row.enabled)) {
      // 已订阅 → 唯一有意义的动作是「去管理」，落在下载页订阅 tab。
      // 下载模块关掉时 onOpenSubscriptions 端口不接线，订阅按钮会退化成本回调，
      // 于是这条分支仍可达；`openSubscriptions` 先判可达再动导航栈，去不了就只
      // 给一句可操作提示，绝不把用户的详情页弹掉后无声消失。
      if (!_ports.openSubscriptions()) {
        _ports.showMessage(context, t.module_downloads_hidden_hint);
      }
      return;
    }
    final VideoResourceRegistry? registry = _downloads.videoResourceRegistry;
    // 订阅可以交给已配对 host 跑（host 自己搜、自己下）：先探一遍，有 host 时
    // 本地下载后端/落地源都不是硬前置。
    final InterconnectSubscriptionClient remoteClient =
        InterconnectSubscriptionClient(
          repo: SyncRepository(_appModel.database),
        );
    // client 被 onRemoteSubmit 闭包捕获：页面关掉（push 返回）或提前 return 时关。
    try {
      final List<InterconnectCapabilityOutcome<HostSubscriptionTarget>>
      outcomes = await remoteClient.probeAllOutcomes();
      final List<HostSubscriptionTarget> remoteTargets =
          <HostSubscriptionTarget>[
            for (final InterconnectCapabilityOutcome<HostSubscriptionTarget> o
                in outcomes)
              if (o is InterconnectCapabilityAvailable<HostSubscriptionTarget>)
                o.target,
          ];
      if (!context.mounted) return;
      final bool localRunnable =
          registry != null &&
          _downloads.videoDownloadPipelineService != null &&
          _downloads.videoDownloadSubscriptionService != null;
      // 同资源搜索：只在远端是唯一出路时说出远端为什么用不了。
      final String? reason = interconnectRemoteOnlyFailureNotice(
        outcomes,
        localRunnable: localRunnable,
      );
      if (reason != null) FushiToast.show(msg: reason);
      if (registry == null || (!localRunnable && remoteTargets.isEmpty)) {
        unawaited(_ports.promptBackendSetup(context));
        return;
      }
      final List<MediaSourceRow> sources = remoteTargets.isEmpty
          ? await _ports.managedSourcesOrPrompt(context)
          : await _downloads.getManagedVideoDownloadSources();
      // PR #1021 把「后端 runtime 是否可用」延后到真正提交下载时（target 在
      // onSubmit 里取），后端没配好也能先搜资源。但「有没有受管视频来源」是另一
      // 回事：没有落地文件夹时来源下拉是空的、提交按钮永远灰着，所以 BUG-1872 的
      // 引导必须留在打开页面之前。两个原因本来就是两条分支，别再合成一条。
      // 有 host 可用时例外：落点在 host，没有本地来源也能订阅。
      if (!context.mounted || (sources.isEmpty && remoteTargets.isEmpty)) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => VideoDiscoverySubscriptionPage(
            item: item,
            registry: registry,
            sources: sources,
            defaultSourceId: _appModel.prefsRepo.videoDownloadTargetSourceId,
            // 同资源搜索页：后端没配好这条失败落在页面里，配置引导按端口注入。
            onConfigureBackend: _ports.promptBackendSetup,
            resolveAliases: _ports.resolveAliases,
            remoteTargets: remoteTargets,
            onRemoteSubmit:
                (VideoDiscoveryRemoteSubscriptionSelection selection) async {
                  final VideoMediaReference reference = selection.media;
                  await remoteClient.create(
                    selection.target,
                    HostSubscriptionCreateRequest(
                      // 与本地订阅同一个稳定 id：同一作品在同一台 host 上重复订阅只 upsert。
                      subscriptionId: videoDiscoverySubscriptionId(reference),
                      title: reference.title,
                      searchQuery: videoResourceSubscriptionSearchQuery(
                        reference,
                      ),
                      mediaKind: reference.mediaKind.name,
                      // 整包与电影同属「一次下完就结束」：按追更建出来的规则在整包上
                      // 结构性地永不命中（BUG-2619）。
                      mode:
                          selection.batchRelease ||
                              reference.mediaKind ==
                                  VideoMetadataMediaKind.movie
                          ? 'oneShot'
                          : 'ongoing',
                      resourceProvider: persistedVideoResourceProviderId(
                        selection.resource,
                      ),
                      identityJson: encodeVideoMediaReference(reference),
                      metadataProvider: reference.providerId,
                      externalId: reference.mediaId,
                      discoveryCategory: reference.discoveryCategory.name,
                      year: reference.year,
                      season: reference.season,
                      coverUrl: item.posterUrl,
                      filterJson: selection.filter.json,
                      startAfterEpisode: selection.startAfterEpisode,
                      subtitlePolicy: selection.subtitlePolicy.name,
                    ),
                  );
                },
            onSubmit: (VideoDiscoverySubscriptionSelection selection) async {
              final VideoDownloadBackendTarget target = await _downloads
                  .currentVideoDownloadBackendTarget();
              await createLocalVideoDownloadSubscription(
                database: _appModel.database,
                // 身份仍取发现条目；页面补齐的罗马字 / 英文别名（BUG-2794）并进来，
                // 订阅快照与默认检索词才不会退回只有原名的状态。
                reference: item.reference.withLeadingAliases(
                  selection.download.media.aliases,
                ),
                coverUrl: item.posterUrl,
                selection: selection,
                target: target,
                checkNow: () async =>
                    _downloads.videoDownloadSubscriptionService?.checkNow(),
              );
            },
          ),
        ),
      );
    } finally {
      remoteClient.close();
    }
  }

  @override
  Future<void> searchSubtitle(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final registry = _downloads.videoSubtitleRegistry;
    if (registry == null) {
      _ports.showMessage(context, t.video_discovery_load_failed);
      return;
    }
    final VideoDownloadPipelineService? pipeline =
        _downloads.videoDownloadPipelineService;
    final List<VideoDownloadJobRow> attachableJobs =
        (await _appModel.database.getVideoDownloadJobsByMetadataIdentities(
              videoDiscoveryIdentityKeys(item.reference),
            ))
            .where(
              (VideoDownloadJobRow job) =>
                  isAttachableVideoDownloadJob(job, item.reference),
            )
            .toList(growable: false);
    if (!context.mounted) return;
    await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => VideoDiscoverySubtitleSearchPage(
          item: item,
          registry: registry,
          pickVideo: (BuildContext pickerContext) => pickRealFilePath(
            context: pickerContext,
            appModel: _appModel,
            allowedExtensions: videoDiscoveryPickerExtensions,
          ),
          pickDirectory: (BuildContext pickerContext) => pickRealDirectoryPath(
            context: pickerContext,
            appModel: _appModel,
          ),
          attachableJobs: attachableJobs,
          onAttach: pipeline == null
              ? null
              : (VideoDownloadJobRow job, VideoSubtitleCandidate candidate) =>
                    pipeline.attachSubtitleSelection(
                      jobId: job.jobId,
                      candidate: candidate,
                      season: item.reference.season,
                      episode: item.reference.episode,
                    ),
          onInstalled:
              (
                SubtitleInstallTarget target,
                String selectedPath,
                String installedPath,
              ) async {
                if (target != SubtitleInstallTarget.existingVideo) return;
                // BUG-1504：字幕下载成功 ≠ 挂上了。此前这里只在 attached 时刷新，
                // 「视频不在库」「格式不支持」「文件坏」「落库失败」全部静默，弹窗
                // 照样关掉报喜。现在每条失败都由这里 await 到手并呈现给用户——文案
                // 与主页拖放同源（[subtitleAttachMessage]）。
                final VideoBookRow? book = await _videoRepository
                    .findByVideoPath(selectedPath);
                if (book == null) {
                  if (!context.mounted) return;
                  _ports.showMessage(
                    context,
                    t.video_subtitle_attach_book_missing,
                  );
                  return;
                }
                final SubtitleAttachResult result =
                    await attachSubtitleToVideoBook(
                      repo: _videoRepository,
                      book: book,
                      subtitlePath: installedPath,
                    );
                if (result.outcome == SubtitleAttachOutcome.attached) {
                  _ports.onVideoLibraryChanged();
                  return;
                }
                if (!context.mounted) return;
                _ports.showMessage(
                  context,
                  subtitleAttachMessage(result, title: book.title),
                );
              },
        ),
      ),
    );
  }
}
