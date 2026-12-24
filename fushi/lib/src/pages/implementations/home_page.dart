import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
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
import 'package:fushi/src/startup/user_exit_gate.dart';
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
import 'package:fushi/src/media/downloads/download_execution_target.dart';
import 'package:fushi/src/media/downloads/download_task_entry.dart';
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
import 'package:fushi_engine/media/video/download/video_media_reference_codec.dart';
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
import 'package:fushi_engine/media/video/metadata/video_metadata_languages.dart'
    show kFallbackVideoMetadataLocale;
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
import 'package:fushi/src/mining/queued_mine_count_provider.dart';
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
import 'package:fushi/src/pages/implementations/installer_data_root_notice.dart'
    show maybeShowInstallerDataRootNotice;
import 'package:fushi/src/pages/implementations/secure_storage_unmerged_notice.dart'
    show maybeShowSecureStorageUnmergedNotice;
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
        MediaCollectionRow,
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

export 'package:fushi/src/models/home_tab.dart';

/// 纯函数：给定模块可见性快照，返回可见顶层 tab 的**视觉顺序**。底栏/侧栏的位置
/// 索引由此列表导出，提取成顶层函数便于单测，不必实例化整个 [HomePage]。
///
/// 顺序是**用户自己排的**（设置 → 外观 → 功能模块 拖拽排序，存在
/// [ModuleVisibility.order]）；没排过时按 [ModuleId] 枚举顺序，即首页 → 书架 →
/// 漫画 → 视频 → 游戏 → 浏览 → 查词 → 浏览器扩展（与排序功能上线前写死的顺序
/// 一致，升级上来不变）。被关掉或平台上不存在的模块跳过但保留位置意愿；设置恒在、
/// 恰好一次，是全部模块关光后的安全回退面（故 [ModuleId] 里没有它）。设置默认在
/// 最后，用户可以把它拖到别处（[ModuleVisibility.settingsSlot]，反馈 TqJ_xq3UlO）。
///
/// 形参是**一个** [ModuleVisibility] 而不是一串 bool：此前这里收七个具名 bool，
/// 调用方（`_activeTabs()` 与 main.dart 的 macOS 根侧栏）各手抄一份实参表，两份
/// 已经漂移——macOS 那份漏传 `gamesEnabled`，靠缺省 false 恰好蒙对，注释还把漏写
/// 说成「macOS 恒 false」。收成一个快照后平台判据只在 [ModuleId.availableOn] 判
/// 一次，顺序也随快照一起走，所有调用点不可能再漏配。
List<HomeTab> homeActiveTabs(ModuleVisibility visibility) => <HomeTab>[
  for (final ModuleId? module in visibility.navOrder)
    if (module == null)
      HomeTab.settings
    else if (homeTabOfModule(module) case final HomeTab tab
        when visibility.isEnabled(module))
      tab,
];

/// 默认落地 tab：可见列表里第一个**不是设置**的 tab。首页开着就是首页；首页被
/// 关掉时是第一个启用的模块；用户把设置拖到最前也不会一打开就落在设置里。导航
/// 模块全关时只剩设置。设置恒在，所以 [tabs]（[homeActiveTabs] 的结果）永不为空。
HomeTab homeLandingTab(List<HomeTab> tabs) {
  for (final HomeTab tab in tabs) {
    if (tab != HomeTab.settings) return tab;
  }
  return HomeTab.settings;
}

/// 启动落地 tab：用户选的启动页（设置 → 系统 → 启动页，[startupModule]）在
/// [tabs]（[homeActiveTabs] 的结果）里可见时就落它，否则落默认 [homeLandingTab]。
///
/// 所选模块被关掉 / 平台上不存在 / 是没有 tab 的横切模块时都回退默认——返回一个
/// 不在 [tabs] 里的 tab 会让 `_currentTab` 从第一帧起就指向隐藏 tab（渲染由
/// `_visibleTab` 兜到首页，但选中身份一直是脏的，底栏高亮与 `_previousTab` 都跟着
/// 错），所以门控要在取值处，而不是靠下游兜底。
HomeTab homeInitialTab({
  required ModuleId? startupModule,
  required List<HomeTab> tabs,
}) {
  final HomeTab? chosen = startupModule == null
      ? null
      : homeTabOfModule(startupModule);
  if (chosen != null && tabs.contains(chosen)) return chosen;
  return homeLandingTab(tabs);
}

int homeVisualIndexForTab({
  required List<HomeTab> tabs,
  required HomeTab tab,
  required bool reversed,
}) {
  final int logical = tabs.indexOf(tab);
  if (logical < 0) return 0;
  return reversed ? tabs.length - 1 - logical : logical;
}

HomeTab homeTabForVisualIndex({
  required List<HomeTab> tabs,
  required int visualIndex,
  required bool reversed,
}) {
  final int logicalIndex = reversed
      ? (tabs.length - 1 - visualIndex)
      : visualIndex;
  // 回退到默认落地 tab（首页 / 书架都可被「功能模块」偏好隐藏，不再是安全回退）。
  if (logicalIndex < 0 || logicalIndex >= tabs.length) {
    return homeLandingTab(tabs);
  }
  return tabs[logicalIndex];
}

/// 单个 [HomeTab] 的导航项（图标 + 标签）。顶层函数，供 HomePage 的 rail/底栏与 macOS
/// 根侧栏共用，保证三处标签/图标一致。MD3 侧栏另读 [AdaptiveNavItem.railShape]
/// （各模块的专属形状）与 [peek]（悬停速览卡，只有 HomePage 的 rail 传）。
/// [queuedMines] 是全部视频还排着队的卡片张数，画成「视频」入口的数字角标。
AdaptiveNavItem homeNavItemFor(
  HomeTab tab, {
  AdaptiveNavPeek? peek,
  int queuedMines = 0,
}) {
  final AdaptiveNavItem base = _homeNavItemBase(tab);
  return AdaptiveNavItem(
    icon: base.icon,
    selectedIcon: base.selectedIcon,
    label: base.label,
    experimentalBadge: base.experimentalBadge,
    badgeCount: tab == HomeTab.video ? queuedMines : 0,
    badgeLabel: tab == HomeTab.video && queuedMines > 0
        ? t.video_mine_queue_nav_badge(n: queuedMines)
        : null,
    railShape: homeNavRailShapeFor(tab),
    peek: peek,
  );
}

AdaptiveNavItem _homeNavItemBase(HomeTab tab) {
  switch (tab) {
    case HomeTab.home:
      return AdaptiveNavItem(
        icon: FushiIcons.home,
        selectedIcon: FushiIcons.filled(FushiIcons.home),
        label: t.nav_home,
      );
    case HomeTab.books:
      return AdaptiveNavItem(
        icon: FushiIcons.books,
        selectedIcon: FushiIcons.filled(FushiIcons.books),
        label: t.books,
      );
    case HomeTab.manga:
      return AdaptiveNavItem(
        icon: FushiIcons.manga,
        selectedIcon: FushiIcons.filled(FushiIcons.manga),
        label: t.manga_library,
      );
    case HomeTab.video:
      return AdaptiveNavItem(
        icon: FushiIcons.video,
        selectedIcon: FushiIcons.filled(FushiIcons.video),
        label: t.nav_video,
      );
    case HomeTab.music:
      return AdaptiveNavItem(
        icon: FushiIcons.music,
        selectedIcon: FushiIcons.filled(FushiIcons.music),
        label: t.nav_music,
      );
    case HomeTab.browse:
      // Mihon 的 Browse：来源 / 扩展 / 发现 / 下载（2026-09-27 由「下载」改名）。
      return AdaptiveNavItem(
        icon: FushiIcons.browse,
        selectedIcon: FushiIcons.filled(FushiIcons.browse),
        label: t.nav_browse,
      );
    case HomeTab.dictionaries:
      return AdaptiveNavItem(
        icon: FushiIcons.lookup,
        selectedIcon: FushiIcons.filled(FushiIcons.lookup),
        label: t.nav_lookup,
      );
    case HomeTab.srs:
      return AdaptiveNavItem(
        icon: FushiIcons.repeat,
        selectedIcon: FushiIcons.filled(FushiIcons.repeat),
        label: t.nav_srs,
      );
    case HomeTab.games:
      return AdaptiveNavItem(
        icon: FushiIcons.games,
        selectedIcon: FushiIcons.filled(FushiIcons.games),
        label: t.nav_game,
      );
    case HomeTab.web:
      return AdaptiveNavItem(
        icon: FushiIcons.globe,
        selectedIcon: FushiIcons.filled(FushiIcons.globe),
        label: t.nav_web,
      );
    case HomeTab.settings:
      return AdaptiveNavItem(
        icon: FushiIcons.settings,
        selectedIcon: FushiIcons.filled(FushiIcons.settings),
        label: t.settings,
      );
  }
}

/// 纯函数：顶层同步态 [PopScope] 在收到系统返回时是否应弹「同步进行中」告警。
///
/// 仅当**正在同步**且**当前不在设置 tab**时才告警。设置 tab 的返回由它自己的内层
/// [PopScope]（[HomeSettingsTabContent]）拦截切回来源 tab；但同 route 多 PopScope 的
/// 回调会被**全部遍历**，故顶层必须按当前 tab 自我收窄，否则设置 tab + 同步同时进行
/// 时按返回会误弹告警（即使返回已被内层消费、route 未真正 pop）。
bool shouldWarnOnExit({required bool syncing, required bool isSettingsTab}) =>
    syncing && !isSettingsTab;

/// Keeps the UI contract out of the provider layer. The production service can
/// therefore stay usable by tests and background code without importing pages.
class _ProductionVideoDiscoveryController implements VideoDiscoveryController {
  const _ProductionVideoDiscoveryController(this.service);

  final VideoDiscoveryService service;

  @override
  Future<ProviderBatchResult<VideoDiscoveryPage>> load(
    VideoDiscoveryRequest request, {
    void Function(ProviderBatchResult<VideoDiscoveryPage> partial)? onProgress,
  }) => service.load(request, onProgress: onProgress);

  @override
  String displayNameFor(String providerId) =>
      service.displayNameFor(providerId);
}

String? _videoMetadataImageUrl(
  VideoMetadataWork work,
  VideoMetadataImageKind kind,
) {
  for (final VideoMetadataImage image in work.images) {
    if (image.kind == kind && image.url.trim().isNotEmpty) return image.url;
  }
  return null;
}

class HomePage extends BasePage {
  const HomePage({super.key});

  /// 测试钩子：确定性切换顶层 tab（离屏集成测试焦点驱动 nav 在 IndexedStack +
  /// 自绘 rail 下偶发切不过去，故提供直达入口）。仅 debug/profile build 注册。
  @visibleForTesting
  static void Function(HomeTab tab)? debugSelectTab;

  /// 测试钩子：切到「浏览」并打开指定页签（与站内跳转同一条 [_openBrowseTab] 路径）。
  /// 仅 debug/profile build 注册。
  @visibleForTesting
  static void Function(BrowseTab tab)? debugOpenBrowseTab;

  /// 测试钩子：拿到 HomePage 真正接线给发现页/详情页的
  /// [VideoDiscoveryActions]（`_productionVideoDiscoveryActions`）。这些回调的
  /// 签名是 `(BuildContext, VideoDiscoveryItem)`、不捕获 State 的 context，所以
  /// widget 测试可以直接调它们，钉住「打开资源搜索 / 订阅」这两条私有流程的行为。
  ///
  /// 存的是**闭包而不是值**：`_productionVideoDiscoveryActions` 会读 `appModel`
  /// （即 `ref.watch`），在 initState 里提前求值等于把一次 watch 提到首帧之前；
  /// 按需构造则与生产走同一条路径。仅 debug/profile build 注册。
  @visibleForTesting
  static VideoDiscoveryActions Function()? debugVideoDiscoveryActions;

  @override
  BasePageState<HomePage> createState() => _HomePageState();
}

/// 外壳画的只有导航（模块开关与顺序、方向、文字、形态）；各 tab 的内容自己订阅。
/// 关库由 initState 挂的 `databaseCloseNotifier` 单独触发重建，不在这里看。
///
/// 刮削配置指纹：视频库 / 浏览拿到的刮削控制器与发现控制器按它换代
/// （`_videoSourceScrapeController`、`_productionVideoDiscoveryController`），由这里重建时下发。
final AppModelScope _homeShellScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => (
    model.moduleVisibility,
    prefs.reverseNavigationBar,
    prefs.navBarLabelsVisible,
    prefs.navBarStyle,
    // 只用来认「刮削偏好变没变」；切界面语言会重挂整棵树，不必跟。
    videoDiscoveryScrapeConfig(
      prefs,
      uiLocaleTag: kFallbackVideoMetadataLocale,
    ).runtimeFingerprint,
  ),
);

class _HomePageState extends BasePageState<HomePage>
    with WidgetsBindingObserver {
  @override
  AppModelScope get appModelScope => _homeShellScope;

  /// BUG-1836：更新检查的「本机当前版本」走 [resolveCurrentAppVersion]，
  /// 半更新态下 exe 版本资源会谎报新版本，客户端据它永判「已是最新」。
  String get appVersion =>
      resolveCurrentAppVersion(appModel.packageInfo.version);

  HomeTab _currentTab = HomeTab.home;

  /// BUG-2719：tab 正文（[_bodyWithMiniBar]）的唯一身份。两套布局把正文挂在不同的父链下
  /// （底栏：`Scaffold.body > SafeArea`；侧栏：`Row > Expanded`），而 [LayoutBuilder] 只按**当前宽度**挑其一。没有这把 key，
  /// 宽度一越过 600 的断点，整棵正文就被卸载重建，所有 tab 的 State 一起丢掉。
  /// 最常见的触发是手机竖屏点开视频：播放页转横屏，被它盖住的首页跟着变宽换成侧栏
  /// 布局，退出视频转回竖屏再换一次——视频库的分区（系列 / 全部视频 / 媒体服务器…）
  /// 于是每次都回到第一个「首页」分区。持有 [GlobalKey] 让换布局变成同一子树换父节点。
  final GlobalKey _homeBodyKey = GlobalKey(debugLabel: 'home-tab-body');

  /// Android games tab（串流接收端）的依赖装配；只在首次切到该 tab 时构造。
  late final GameStreamLibraryServices _gameStreamLibraryServices =
      GameStreamLibraryServices.interconnect(appModel: appModelNoUpdate);

  /// 进入「设置」标签前的来源 tab，供设置全屏左上返回箭头切回。
  HomeTab _previousTab = HomeTab.home;
  final FocusNode _keyboardFocusNode = FocusNode();

  /// 待消费的查词页聚焦请求（见 [DictionaryFocusRequest]）。查词页不保活，请求得
  /// 能挂着等页面挂载来取，故是可空值而不是 bump 计数。
  final ValueNotifier<DictionaryFocusRequest?> _dictFocusSignal =
      ValueNotifier<DictionaryFocusRequest?>(null);
  final ValueNotifier<int> _videoLibraryRefreshSignal = ValueNotifier<int>(0);

  /// 待确认清单在刮削之外变了（用户在待确认队列里忽略 / 撤销忽略了作品）：视频
  /// 页据此只读重算提醒条（反馈 Fbchzxuq6f）。
  final ValueNotifier<int> _videoPendingScrapeChangedSignal =
      ValueNotifier<int>(0);
  final Map<HomeTab, ScrollController> _tabScrollControllers =
      <HomeTab, ScrollController>{};

  /// 刮削协调器 / 任务控制器 / 补刮调度器的持有者（见 [VideoScrapeRuntime]）。
  /// 本页是它唯一的生命周期主人，并把它登记到 [AppModel.videoScrapeRuntime]。
  late final VideoScrapeRuntime _videoScrapeRuntime = VideoScrapeRuntime.forApp(
    appModelNoUpdate,
    onTaskChanged: _onVideoSourceScrapeTaskChanged,
    onLibraryChanged: () {
      if (mounted) _notifyVideoLibraryChanged();
    },
  );
  bool _videoSourceScrapePanelOpen = false;

  /// 来源「自动扫描」调度（启动 + 回前台，见 [SourceAutoScanScheduler]）。挂在首页：
  /// 视频来源的扫描要走本页持有的刮削任务控制器门，扫完还要串联自动刮削。
  late final SourceAutoScanScheduler _sourceAutoScan = SourceAutoScanScheduler(
    loadCandidates: _loadAutoScanSources,
    scan: _runAutoSourceScan,
  );
  VideoDiscoveryService? _videoDiscoveryService;
  VideoDiscoveryController? _videoDiscoveryController;
  String? _videoDiscoveryConfigFingerprint;

  /// 待送达浏览页的跳转请求：只在跳转那一帧非空，送达后即清（见 [_openBrowseTab]）。
  BrowseNavigationRequest? _browseRequest;

  /// 定时后台同步：app 存活期每隔 [_periodicSyncInterval] 重跑一次 app-open 语义的全量
  /// sweep，让「手机一直开着、电脑那边改了数据」这种没有任何事件触发的场景也能自动拉到
  /// 远端改动。此前同步纯事件驱动（只在 app 打开 / 进入后台 / 关书时触发），设备静止不
  /// 动就永远不同步，只能手动点「立即同步」。
  ///
  /// 轮询间隔特意**小于** `_runAutoSyncAll` 里的 5 分钟冷却窗（`_syncCooldownMs`）：真正
  /// 是否发起网络同步由那道冷却闸决定，轮询只是「频繁探一下、到点即跑」。若把间隔取成恰
  /// 等于冷却窗，tick 会落在冷却下沿（now-lastSync≈4分58秒 < 5分）被跳过，把有效周期翻
  /// 倍成 10 分钟；小间隔 + 冷却闸则自校正，且 app-open / 关书 / 后台同步都会自然重置冷
  /// 却。被闸掉的 tick 只是两次本地 DB 读后早退，开销可忽略；退后台 / 熄屏时 OS 会挂起
  /// timer，不额外耗电。
  static const Duration _periodicSyncInterval = Duration(minutes: 1);
  Timer? _periodicSyncTimer;

  /// 用户不开播放页时，网页视频攒下的制卡队列也能在离开电脑时自动跑。停在哪一页都行
  /// （制卡页叠在上面，跑完关掉回到原处），只在 Fushi 里有东西在播时不开：
  /// 视频（本地 / 网页）在播、有声书 / 音乐在播，或者阅读器开着且窗口在前台（人可能
  /// 正盯着一页在读，键鼠两分钟不动很正常）。
  /// 调度器随 [StateResourceScope] 的撤销清单释放（BUG-5604：挂载失败与 dispose 共用）。
  void _startWebMineBackground() {
    // widget 测试里不起：调度器是常驻周期计时器，会让每个泵首页的测试都留下 pending timer。
    if (!Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    final VideoBookRepository repo = VideoBookRepository(
      appModelNoUpdate.database,
    );
    final WebMineQueueStore store = WebMineQueueStore(
      appModelNoUpdate.database,
    );
    final WebMineBackgroundRunner runner = WebMineBackgroundRunner(
      pendingBookUids: () async {
        final List<String> eligible = <String>[];
        final Iterable<String> pending = await store.pendingBookUids();
        final Map<String, VideoBookRow> rows = await appModelNoUpdate.database
            .videoBooksByUids(pending);
        for (final String uid in pending) {
          final VideoBookRow? row = rows[uid];
          if (row != null &&
              shouldOpenInWebVideoPlayer(
                rootRegistry.localPathOrEmpty(row.videoPath),
              )) {
            eligible.add(uid);
          }
        }
        return eligible;
      },
      nothingPlaying: () {
        if (!mounted || VideoPlayerController.anyPlaying) return false;
        if (appModelNoUpdate
                .audioCtrl
                .audioHandler
                ?.playbackState
                .value
                .playing ??
            false) {
          return false;
        }
        final bool focused =
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        return !(appModelNoUpdate.isMediaOpen && focused);
      },
      openMiningPage: (String uid) async {
        if (!mounted) return;
        await Navigator.of(context).push(
          adaptivePageRoute<void>(
            context: context,
            builder: (_) => WebVideoFushiPage.neutralized(
              bookUid: uid,
              repo: repo,
              autoRunMineQueue: true,
              idleAutoMining: true,
              closeAfterMining: true,
            ),
          ),
        );
      },
    );
    onTeardown(runner.dispose);
    runner.start();
  }

  @override
  void initState() {
    super.initState();
    // 7a：把本页持有的刮削控制器借给互联 host（远程候选搜索 / 重刮）。getter 按
    // 当前偏好惰性建，所以解析器每次都返回配置正确的那一个。
    appModelNoUpdate.videoScrapeControllerResolver = () async =>
        _videoSourceScrapeController;
    // 退场 / 成了孤儿（BUG-5604）都把借出去的控制器与运行时收回来。
    onTeardown(() {
      appModelNoUpdate.videoScrapeControllerResolver = null;
      if (identical(appModelNoUpdate.videoScrapeRuntime, _videoScrapeRuntime)) {
        appModelNoUpdate.videoScrapeRuntime = null;
      }
    });
    appModelNoUpdate.videoScrapeRuntime = _videoScrapeRuntime;
    listenTo(syncBackgroundTasksListenable, _onSyncTasksChanged);
    listenTo(_interconnectDownloads, _onInterconnectDownloadsChanged);

    // 首页可能被「功能模块」关掉：默认落地改为第一个启用的 tab，不让
    // `_currentTab` 从第一帧起就指向一个隐藏 tab（同 [homeInitialTab] 的理由）。
    final List<HomeTab> initialTabs = homeActiveTabs(
      appModelNoUpdate.moduleVisibility,
    );
    _currentTab = homeInitialTab(
      startupModule: appModelNoUpdate.prefsRepo.startupModule,
      tabs: initialTabs,
    );
    _previousTab = homeLandingTab(initialTabs);
    // Seed the shared shell notifier (drives the macOS root sidebar) and listen
    // for external selection from it. No-op on non-macOS (the sidebar that writes
    // it only exists under the macOS shell).
    homeShellTabNotifier.value = _currentTab;
    listenTo(homeShellTabNotifier, _onShellTabRequested);
    listenTo(externalBrowseRequest, _onExternalBrowseRequest);
    // 「功能模块」可在当前 tab 上被关掉（ctl `/api/admin/modules`、互联下载
    // 配置 / 备份恢复刷新偏好、新手引导写回）：选中身份与共享 notifier 要跟着
    // 落到默认落地 tab，否则桌面标题栏 / macOS 侧栏 / ctl 仍报被关掉的 tab。
    listenTo(appModelNoUpdate, _onModuleVisibilityMaybeChanged);

    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    assert(() {
      HomePage.debugSelectTab = _selectTab;
      HomePage.debugOpenBrowseTab = (BrowseTab tab) => _openBrowseTab(tab);
      HomePage.debugVideoDiscoveryActions = () =>
          _productionVideoDiscoveryActions;
      return true;
    }());
    listenTo(appModelNoUpdate.databaseCloseNotifier, refresh);
    _startWebMineBackground();
    // TODO-376：只监听显式「打开查词 tab」请求（桌面悬浮字幕点词等手势触发），切到
    // 查词 tab 让 HomeDictionaryPage 挂载并消费 pending。不在此监听 DesktopLookupService：
    // pending 只归 HomeDictionaryPage 消费，HomePage 根节点不消费查词请求。
    listenTo(
      appModelNoUpdate.homeDictionaryTabRequest,
      _onHomeDictionaryTabRequested,
    );

    // 首帧后的启动清理 + 来源自动扫描（与下面的新手引导 / 更新弹窗互不阻塞）。
    schedulePostFrame((_) {
      if (mounted) unawaited(_startupCleanupThenAutoScan());
    });

    schedulePostFrame((_) async {
      if (!mounted) return;
      // 在下面任何分支改写 first_time_setup 之前取：「下载 → 浏览」搬迁提示要据此
      // 区分全新安装与升级（见 browse_moved_notice.dart）。
      final bool freshInstall = appModelNoUpdate.prefsRepo.isFirstTimeSetup;
      final RecommendedPackTutorialState tutorialState =
          RecommendedPackTutorialState(appModelNoUpdate.appDirectory);
      if (await tutorialState.shouldPrompt) {
        // Persist before the prompt can consume its receipt or open a tutorial.
        // Killing the app in the tutorial must not replay the setup wizard.
        appModelNoUpdate.prefsRepo.setFirstTimeSetupFlag();
        await appModelNoUpdate.prefsRepo.setOnboardingCompleted(value: true);
      }
      if (!mounted) return;
      // Serialize follow-up with ordinary onboarding and update dialogs.
      final bool tutorialOffered = await showRecommendedPackTutorialPrompt(
        context: context,
        state: tutorialState,
        onStart: () async {
          await Navigator.of(context).push(
            adaptivePageRoute<void>(
              context: context,
              builder: (_) => const OnboardingWizardPage(tutorialOnly: true),
              fullscreenDialog: true,
            ),
          );
        },
      );
      if (!mounted) return;

      if (!tutorialOffered && appModel.prefsRepo.isFirstTimeSetup) {
        appModel.setLastSelectedDictionaryFormat(
          JapaneseLanguage.instance.standardFormat,
        );
        appModel.prefsRepo.setFirstTimeSetupFlag();
        // 全新安装：把新手引导标成「待完成」再进下面的弹出分支。既有安装升级
        // 上来时该键缺省即 true（不弹）；中途杀进程下次启动值仍是 false，会
        // 重新弹出（缺省语义见 PreferencesRepository.onboardingCompleted）。
        await appModel.prefsRepo.setOnboardingCompleted(value: false);
        // 「走完」与「弹过」分开记：跳过向导后首页常驻一张引导卡，走完才收。
        await appModel.prefsRepo.setOnboardingFinished(value: false);
      }

      // 新手引导在更新弹窗之前弹（避免两个模态抢同一帧）；向导关闭（完成/
      // 跳过/返回）后统一标记完成，之后可从「设置 → 系统」随时重新打开。
      if (mounted &&
          !tutorialOffered &&
          !appModel.prefsRepo.onboardingCompleted) {
        await Navigator.of(context).push(
          adaptivePageRoute<void>(
            context: context,
            builder: (_) => const OnboardingWizardPage(),
            fullscreenDialog: true,
          ),
        );
        await appModel.prefsRepo.setOnboardingCompleted(value: true);
      }

      // 「选一种库页布局」（G1）：升级上来、从没选过库页布局的老用户弹一次（新安装
      // 在新手引导欢迎页里选，不弹）。与引导 / 搬迁提示 / 更新弹窗串行。
      if (mounted) {
        await maybeShowShellLayoutChoice(
          context: context,
          appModel: appModelNoUpdate,
        );
      }

      // 「下载」改名「浏览」：升级前关着下载的用户照旧关着，但一次性告诉他们发现与
      // 在线来源搬到了哪里、在哪里打开（所有者 2026-09-28 拍板）。排在新手引导之后、
      // 更新弹窗之前，与它们串行，不抢同一帧。
      if (mounted) {
        await maybeShowBrowseMovedNotice(
          context: context,
          appModel: appModelNoUpdate,
          freshInstall: freshInstall,
        );
      }

      // 配置改成「组合」的迁移报告（拍板台 design-combo-node-split）：迁移改写了存量配置时
      // 提示一次哪些组合单独设置了哪些项、生效顺序变化等；之后在配置管理页可重看。
      if (mounted) {
        await maybeShowComboMigrationNotice(
          context: context,
          repository: ref.read(profileRepositoryProvider),
        );
      }

      // 覆盖导入完成后的一次性提示（快照留多久、在哪找回 / 删除）。导入完成时 app
      // 立刻重启，提示只能在这里补上；与上面的弹框串行，排在更新弹窗之前。
      if (mounted) {
        await maybeShowOverwriteSnapshotNotice(
          context: context,
          appModel: appModelNoUpdate,
        );
      }

      // 安装时选的数据目录没能用上：趁还没存进多少数据就告诉用户。
      if (mounted) await maybeShowInstallerDataRootNotice(context: context);

      // BUG-6372：旧版迁移误搬走的加密存储解不开、合并不回来，告诉用户文件在哪。
      if (mounted) await maybeShowSecureStorageUnmergedNotice(context: context);

      // BUG-5586：启动期哨兵发现书库文件被清空（外部目录被文件管理器 / 清理工具删掉
      // 之类），请用户带日志反馈。排在移回提示之前：先让用户知道丢了什么。
      // BUG-5570：同一入口也接书库内容对账（哨兵还在、但成片的书 / 有声书文件不在），
      // 五端都弹；可重新扫描书 / 漫画来源（与来源页「重新扫描」同一个扫描入口）。
      if (mounted) {
        await maybeShowLibraryVanishedAlert(
          context: context,
          supportRoot: appModelNoUpdate.databaseDirectory,
          openFeedback: openFeedbackComposeWith,
          contentAudit: appModelNoUpdate.libraryContentAudit,
          countRescannableSources: () async =>
              (await _loadLibraryRescanSources()).length,
          rescanSources: _rescanLibrarySources,
        );
      }

      // BUG-5586：书库还在外部 `Android/data` 的安装，一次性建议移回内部存储。
      // 选「移回内部存储」时迁移遮罩接管界面并自动重启，后面的更新检查不会再跑。
      if (mounted) {
        await maybeShowAndroidStorageMoveBackPrompt(
          context: context,
          startMigration: () => startAndroidDocumentsMigration(
            context: context,
            appModel: appModelNoUpdate,
            toExternal: false,
          ),
        );
      }

      if (mounted) {
        UpdateChecker.scheduleCheck(
          context,
          appVersion,
          // BUG-457：beta/debug 通道用 buildNumber 还原本机已安装 release sequence，
          // 避免无后缀 `X.Y.Z` release 包永判「已是最新」。
          currentBuildNumber: appModel.packageInfo.buildNumber,
          neverRemind: appModel.prefsRepo.updateNeverRemind,
          autoInstall: appModel.prefsRepo.updateAutoInstall,
          betaChannel: appModel.prefsRepo.updateBetaChannel,
          debugChannel: appModel.prefsRepo.updateDebugChannel,
          customProxy: appModel.prefsRepo.updateCustomProxy,
          // TODO-1024 / BUG-479：启动期后台检查跑完即把结果写回缓存，下次「检查更新」
          // 直接读缓存乐观反馈（恒快）。auto 路径不读缓存（仍后台静默刷新）。
          cacheWriter: appModel.prefsRepo.setUpdateCheckCache,
          // v101：把「确实有新版」这条事实同时投进更新中心。既有对话框照旧——
          // 用户点掉对话框之后，红点与更新页仍留着这条，不再是「弹过一次就没了」。
          // 回调是同步的（投递不该挡住更新流程），所以这里 unawaited 出去。
          onUpdateAvailable: (String version, String? releaseUrl) => unawaited(
            publishAppReleaseUpdate(
              feed: ref.read(appUpdatesProvider).feed,
              version: version,
              releaseUrl: releaseUrl,
            ),
          ),
        );
      }

      // v101 后台更新检查（漫画新章 / 漫画扩展）。与上面的 app 版本检查并列放在
      // 启动期：用户最想知道「我不在的时候更新了什么」的时刻就是刚打开应用。
      // 各域自己的到期判据挡住频繁重启造成的重复请求。
      ref.read(appUpdatesProvider).startUpdateChecks();
      // 自动备份与更新检查同一个时机起：首页已就绪，第一次到期检查挂在空闲任务上。
      ref.read(appProvider).startAutoBackup();
      // 在线漫画章节下载 worker（设计稿 2026-09-12 §4）：复位上次进程死亡留下的
      // running 行并续跑队列。放在这里而不是 initialise()：完成钩子的自动 OCR 要
      // 从 navigator 的 context 装配引擎，HomePage 就绪之前拿不到。
      unawaited(appModel.startMangaDownloads());

      // 这一段是 HomePage 层的模块专属后台自启：同步（sync）与视频索引（video）。
      // 模块关掉就不再拉起——「关掉的模块下次启动不该还在后台跑」。已经在飞的
      // 任务不受影响（这里只决定启不启，不去 stop 任何东西）。
      final ModuleVisibility startupModules = appModelNoUpdate.moduleVisibility;
      if (startupModules.isEnabled(ModuleId.sync)) {
        _triggerFullAutoSync();
      }
      if (startupModules.isEnabled(ModuleId.video)) {
        // 上一进程遗留的 running 刮削 run 已在 AppModel.initialise 里收成中断（与模块
        // 开关无关：那是数据对账，不是后台任务），这里不再重复。
        // v77 之前已经存在于库中的来源不会自动重触发扫描。启动时做一次纯本地、
        // 幂等的作品索引，把旧合集/独立电影补成规范 VideoMetadataWork；否则系列页
        // 能看到临时卡片，点进详情却永远只能落到无资料的旧合集视图。
        unawaited(_backfillVideoMetadataWorks());
      }
      // 首帧同步之后挂定时轮询，让静止不动的设备也能周期性拉到远端改动（见
      // [_periodicSyncInterval] 注释）。dispose 时 cancel。排行榜书架同步挂在同一个
      // 定时器上（它自己有 30 分钟节流），所以定时器不再只随同步模块开启。
      //
      // 每个 tick 都交给同步入口，由同步层的模块门（`syncModuleGate`）决定跑不跑：
      // 会话中途关掉「同步与备份 + 互联」模块，下一个 tick 起就不再开跑；重新打开，
      // 下一个 tick 起恢复（反馈 SJeJd5EEZO）。此前这里在启动时把模块开关抄成一个
      // 常量，中途关掉照跑、启动时关着的中途打开也永远不跑。
      _periodicSyncTimer = ownTimer(
        Timer.periodic(_periodicSyncInterval, (_) {
          _triggerFullAutoSync();
          _maybeSyncLeaderboard();
        }),
      );

      // Lapis 模板启动自动迁移：Fushi 基线/客制化变了且 Anki 端仍是 Fushi
      // 已知产物时，自动备份后推送新 styling（手改内容绝不自动覆盖，Anki 未
      // 运行静默跳过）。服务内部有每进程一次的闸门，HomePage 重建不会重跑。
      if (mounted) {
        unawaited(
          LapisTemplateService(
            ref.read(ankiRepositoryProvider),
          ).maybeAutoMigrateOnStartup().catchError((Object e, StackTrace s) {
            ErrorLogService.instance.log('HomePage.lapisAutoMigrate', e, s);
          }),
        );
      }

      // Anki 媒体去重的自动处理：**默认关**，只有用户在设置页主动打开才会跑。
      // 打开之后也只是自动干跑并把清单提示出来，用户确认后才真删；只有再显式
      // 打开「自动直接删除」才跳过确认（判定全在
      // [AnkiMediaDedupRunner.maybeAutoRunOnStartup]，这里不做二次决策）。
      if (mounted) {
        unawaited(
          _maybeAutoDedupAnkiMedia().catchError((Object e, StackTrace s) {
            ErrorLogService.instance.log('HomePage.ankiMediaDedupAuto', e, s);
          }),
        );
      }

      _maybeSyncLeaderboard();
    });
  }

  /// 首帧后的启动清理，清完再扫一轮到期来源。
  ///
  /// - 以前的进程在扫描中途被杀留下的「仅此一次」临时来源行与临时目录
  ///   （[sweepSourceScanLeftoversOnce]，gap-scanner-10）：以前要等下一次任意来源
  ///   扫描才清。排在自动扫描**之前**并 await：清扫要删的临时行不能先被自动扫描读进
  ///   待扫清单；扫描入口里的同一调用每库只跑一次，到时直接复用这次的结果。
  /// - 旧版本留下的制卡队列 `done` 行（[WebMineQueueStore.sweepLegacyDone]，BUG-4813）：
  ///   以前挂在两个读入口里当副作用。
  ///
  /// 两步都每库只做一遍、失败只记日志（#3722 c08 / c15 遗留）。
  Future<void> _startupCleanupThenAutoScan() async {
    final FushiDatabase db = appModelNoUpdate.database;
    await sweepSourceScanLeftoversOnce(
      db,
      releaseAccess: SourceFolderAccess.instance.release,
    );
    unawaited(
      WebMineQueueStore(db).sweepLegacyDone().catchError((
        Object error,
        StackTrace stack,
      ) {
        ErrorLogService.instance.log(
          'HomePage.sweepLegacyMineQueueDone',
          error,
          stack,
        );
      }),
    );
    if (!mounted) return;
    await _sourceAutoScan.trigger(SourceAutoScanTrigger.startup);
  }

  /// 排行榜书架后台同步：启动时一次，此后随 [_periodicSyncTimer] 每分钟探一次。未开启 /
  /// 上传关闭 / 30 分钟内同步或尝试过都是 no-op（节流在服务里）；失败只记日志。
  void _maybeSyncLeaderboard() {
    if (!mounted) return;
    unawaited(
      Future<void>(
        () => ref.read(leaderboardServiceProvider).maybeSyncInBackground(),
      ).catchError((Object e, StackTrace s) {
        ErrorLogService.instance.log('HomePage.leaderboardSync', e, s);
      }),
    );
    _maybeFollowPairedLogin();
  }

  /// 本机没有 Fushi 账户时跟随已配对设备自动登录（条件、退避、失败静默都在
  /// [LeaderboardPairedLogin] 里；未满足条件时只读本地配置，不发请求）。成功给一次轻提示。
  void _maybeFollowPairedLogin() {
    unawaited(() async {
      final LeaderboardPairedLoginSuccess? done = await ref
          .read(leaderboardPairedLoginProvider)
          .maybeRun();
      if (done == null || !mounted) return;
      final String? peer = done.peerName;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(
          content: Text(
            peer == null || peer.isEmpty
                ? t.leaderboard_paired_login_done_generic(
                    name: done.self.account.tag,
                  )
                : t.leaderboard_paired_login_done(
                    device: peer,
                    name: done.self.account.tag,
                  ),
          ),
        ),
      );
    }());
  }

  /// 启动期自动处理一轮 Anki 媒体去重的 UI 侧收尾：报结果，或提示 + 等确认。
  Future<void> _maybeAutoDedupAnkiMedia() async {
    final AnkiMediaDedupAutoOutcome? outcome = await AnkiMediaDedupRunner(
      ref.read(ankiRepositoryProvider),
    ).maybeAutoRunOnStartup();
    if (outcome == null || !mounted) return;
    final AnkiMediaDedupReport? applied = outcome.applied;
    if (applied != null) {
      // 用户显式选了「自动直接删除」：只报结果。
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(
          content: Text(
            t.anki_dedup_auto_done(
              count: '${applied.duplicatesRemoved}',
              size: formatAnkiMediaDedupBytes(applied.bytesSaved),
            ),
          ),
        ),
      );
      return;
    }
    if (!outcome.needsConfirmation) return;
    // 保守路径（默认）：只提示。用户点「查看」才摊开逐条清单，再点删除才真删。
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(
          t.anki_dedup_auto_found(
            count: '${outcome.plan.duplicatesRemoved}',
            size: formatAnkiMediaDedupBytes(outcome.plan.bytesSaved),
          ),
        ),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(
          label: t.anki_dedup_auto_review,
          onPressed: () => unawaited(_reviewAutoDedupPlan(outcome.plan)),
        ),
      ),
    );
  }

  /// 「查看」→ 逐条清单 + 删除确认 → 真删（带进度对话框，可取消）→ 结果
  /// 报告。与设置页手动路径同一套弹窗（见 anki_media_dedup_dialogs.dart）。
  Future<void> _reviewAutoDedupPlan(AnkiMediaDedupReport plan) async {
    if (!mounted) return;
    final bool confirmed = await showAnkiMediaDedupPlanDialog(
      context,
      plan,
      offerDelete: true,
    );
    if (!confirmed || !mounted) return;
    final AnkiMediaDedupReport? result = await runAnkiMediaDedupWithProgress(
      context,
      AnkiMediaDedupRunner(ref.read(ankiRepositoryProvider)),
      dryRun: false,
    );
    if (result == null || !mounted) return;
    await showAnkiMediaDedupReportDialog(context, result);
  }

  /// 触发一次 app-open 语义的全量双向同步（导入远端新书 + 同步进度 / 内容 / 词典 / 有声书
  /// / 统计 / 合集）。首帧 postFrame 与 [_periodicSyncTimer] 定时轮询共用同一入口，保持
  /// 单一逻辑。内部经 `_runAutoSyncAll` 的自动开关门控 + 5 分钟冷却 + `__all__` 去重锁，
  /// 重复触发天然安全。
  void _triggerFullAutoSync() {
    if (!mounted) return;
    triggerAutoSyncOnAppOpen(
      db: appModel.database,
      dictionaryResourceRoot: appModel.dictionaryResourceDirectory,
      audioDatabaseRoot: Directory(
        EngineStorageArea.audiobooks.slashJoinedPathUnder(
          appModel.appDirectory.path,
        ),
      ),
      tempDir: appModel.temporaryDirectory,
      localAudioEntries: ref.read(localAudioProvider).entries,
      onLocalAudioImported: appModel.importSyncedLocalAudioDb,
      onPostRun: ref.read(syncHostProvider).refreshAfterSyncRun,
      onReport: ref.read(syncHostProvider).presentSyncPrompts,
    );
  }

  void refresh() {
    setState(() {});
  }

  Future<void> _backfillVideoMetadataWorks() async {
    // 只在真写了库时才整页刷新视频库：什么都没变的启动不该让库页重载。
    final bool changed = await reindexLocalVideoSources(
      appModel.database,
      logSource: 'HomePage.backfillVideoMetadataWorks',
    );
    if (changed && mounted) _notifyVideoLibraryChanged();
  }

  /// TODO-376：响应显式「打开查词 tab」请求（[AppModel.homeDictionaryTabRequest]）。
  /// 桌面悬浮字幕条点词（reader 路由 `_lookupFromFloatingLyric`）这类**显式**手势会先
  /// 把待查词排进 [DesktopLookupService.pendingText]、唤主窗前台，再发本请求；这里只把
  /// 主窗切到查词 tab，让 [HomeDictionaryPage] 挂载——它在 initState 里无条件消费一次
  /// 已存在的 pending 并展示。
  ///
  /// 这是与被动剪贴板监听正交的显式导航：本回调不读 pendingText、也不被剪贴板/热键的
  /// 被动命中触发，故不违反「HomePage 根节点不消费查词请求（mainTab 分区只归
  /// HomeDictionaryPage，spec 2026-07-10 §7）」的守卫。已在查词 tab 时无需切换
  /// （页面已挂载并消费）。
  void _onHomeDictionaryTabRequested() {
    if (!mounted) return;
    // 「已经在查词 tab 上」只有在 HomePage 真的是栈顶时才等于「已经显示出来了」。
    // 阅读器 / 播放器压在上面时那个 tab 被完全遮住，早退会让本次请求变成彻底的
    // no-op（窗口弹到前台、一点反馈都没有）。被遮住时继续走 [_revealDictionary]，
    // 由它推独立查词路由到最上层。
    // app 外热键「置顶主窗并打开查词页」= 用户要打字：把用户送进搜索框并全选已有
    // 文本（直接打字就替换、什么都不打就保留上次结果）。携带待查词的调用方
    // （focusSearch: false）不碰焦点——它们正要把 pending 的词填进去出词卡。
    final DictionaryFocusIntent? focus =
        appModelNoUpdate.homeDictionaryTabRequest.value.focusSearch
        ? DictionaryFocusIntent.selectQuery
        : null;
    if (_currentTab == HomeTab.dictionaries &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      // 已经显示着：不切 tab，但聚焦意图仍要落地（否则「已在查词页时按热键」
      // 就成了唯一一条不聚焦的路径）。
      if (focus != null) {
        _dictFocusSignal.value = DictionaryFocusRequest(focus);
      }
      return;
    }
    // 这条是「用户刚用桌面取词 / 悬浮字幕点词 / 扩展回流发起了一次查词」，携带待
    // 消费的 pendingText，即便查词模块关着也必须给它落地面，否则请求永远挂着。
    _revealDictionary(carryingPendingLookup: true, focus: focus);
  }

  /// 本页所在路由：登记成主导航外壳，路由层页面背景跟着当前 tab 换模块背景
  /// （反馈 DYI1IOZxSM，见 [setFushiPageRouteModuleShell]）。
  Route<Object?>? _backdropShellRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Route<Object?>? route = ModalRoute.of(context);
    if (route == _backdropShellRoute) return;
    if (_backdropShellRoute case final Route<Object?> previous) {
      setFushiPageRouteModuleShell(previous, false);
    }
    _backdropShellRoute = route;
    if (route != null) setFushiPageRouteModuleShell(route, true);
  }

  @override
  void dispose() {
    _sidebarLibraryHost.dispose();
    // 正文里的宿主页（子元素）先于本 State 卸载、已各自注销；这里摘浮层、释放 controller。
    _sharedLookupPopupHost.dispose();
    _sourceAutoScan.dispose();
    if (_backdropShellRoute case final Route<Object?> route) {
      setFushiPageRouteModuleShell(route, false);
    }
    _appleChrome.dispose();
    _largeTitle.dispose();
    _shellActions.dispose();
    assert(() {
      HomePage.debugSelectTab = null;
      HomePage.debugOpenBrowseTab = null;
      HomePage.debugVideoDiscoveryActions = null;
      return true;
    }());
    _periodicSyncTimer?.cancel();
    _videoScrapeRuntime.shutdown();
    _videoDiscoveryService?.close();
    _videoDiscoveryService = null;
    _videoDiscoveryController = null;
    _dictFocusSignal.dispose();
    _videoLibraryRefreshSignal.dispose();
    _videoPendingScrapeChangedSignal.dispose();
    _scrapeTaskTick.dispose();
    for (final ScrollController controller in _tabScrollControllers.values) {
      controller.dispose();
    }
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (AppLifecycleState.resumed == state) {
      ref
          .read(dictionaryLookupProvider)
          .lookup(
            LookupQuery(
              rawTerm: JapaneseLanguage.instance.helloWorld,
              maxTerms: appModel.maximumTerms,
            ),
            useCache: false,
          );
      // TODO-900: OS 层失焦（Alt+Tab 切窗）后 Flutter 不保证把 primaryFocus 归还到
      // 首页键事件 Focus，导致切窗回来后页级 / 全局快捷键全死，只能重启 app 才靠
      // autofocus 抢回。对齐视频页 [_reclaimVideoFocusIfOwned] 的 resumed 回收范式。
      _reclaimHomeFocusIfOwned();
      // 回前台扫一轮到期的自动扫描来源（节流挡掉切窗口引起的高频 resumed）。
      unawaited(_sourceAutoScan.trigger(SourceAutoScanTrigger.resume));
    } else if (AppLifecycleState.detached == state) {
      _videoScrapeRuntime.currentController?.markInterrupted();
    } else if (AppLifecycleState.paused == state) {
      if (appModel.prefsRepo.lowMemoryMode) {
        PaintingBinding.instance.imageCache.clear();
      }
      final item = appModel.currentMediaItem;
      if (item != null) {
        triggerAutoSyncOnBackground(
          db: appModel.database,
          mediaIdentifier: item.mediaIdentifier,
        );
      }
    }
  }

  /// TODO-900：app 回前台时把 Flutter 焦点收回首页键事件入口，修复「切窗回来后
  /// 首页 / 全局快捷键整体失灵、只能重启复活」。两态分支（对齐 [_wrapFocusNavigation]）：
  /// - 实验焦点导航开（存在 [FushiFocusRoot] 控制器）→ `controller.ensureFocus()`，
  ///   把焦点 home 到一个真实可聚焦目标（仍落在首页 Focus 子树内，键事件照常冒泡到
  ///   [_handleKeyEvent]）。
  /// - 关（默认，无 FushiFocusRoot）→ 直接 requestFocus **既有** [_keyboardFocusNode]
  ///   （绑定 [_handleKeyEvent] 的同一节点，不新造节点）。
  /// 路由门控：首页非当前路由（上方压着对话框）时不抢焦点，避免夺走对话框焦点
  /// （Never break userspace）——对话框关闭时各自的返回点会归还焦点。
  void _reclaimHomeFocusIfOwned() {
    if (!mounted) return;
    // BUG-1619：进程级 resumed ≠ 主窗回到前台（剪贴板面板 / 查词覆盖窗夺焦
    // 也会触发它）。主窗不在前台就抢焦点 = 引擎 SetFocus(FlutterView) 连带
    // 把主界面激活到用户的游戏 / 浏览器之上。判据与共享入口
    // [PageFocusOwnership.reclaim] 同一条，见那里的完整说明。
    if (!DesktopForegroundGuard.isMainWindowForeground()) return;
    final ModalRoute<Object?>? owner = ModalRoute.of(context);
    if (owner != null && !owner.isCurrent) return;
    final FushiFocusController? controller = FushiFocusRoot.maybeControllerOf(
      context,
      listen: false,
    );
    if (controller != null) {
      controller.ensureFocus();
      return;
    }
    if (_keyboardFocusNode.canRequestFocus) {
      _keyboardFocusNode.requestFocus();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    // Arrow KeyDownEvent OR OS auto-repeat (KeyRepeatEvent) drives a step of
    // directional focus movement, so holding an arrow advances focus
    // continuously instead of one step per discrete press. KeyDown also runs the
    // shortcut/gamepad resolution below (once per press); a repeat must ONLY move
    // focus — re-resolving a bound shortcut on every repeat would fire it
    // repeatedly. Skipped while a text field is focused so the field's own caret
    // keeps the arrows (same guard as the KeyDown arrow branch below).
    //
    // 仲裁走 [arrowKeyClaimedByFocus]：有焦点目标才移焦并认领；没有（列表边缘 /
    // 焦点还停在本页键事件 sink 上）就放行冒泡，让 app 根的页面滚动兜底接住
    // ——按下沿的四个方向键在下面走的是**同一个**仲裁（六件套不在本页 return），
    // 重复沿若还自己 bootstrap 焦点，就成了「按一下滚页、按住却把焦点甩到首个卡片」。
    final TraversalDirection? repeatDir = event is KeyRepeatEvent
        ? arrowFocusMoveDirection(event)
        : null;
    if (repeatDir != null) {
      if (focusedEditableText() != null) return KeyEventResult.ignored;
      return arrowKeyClaimedByFocus(context, repeatDir)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 焦点在首页的文本框里（AI 助手块、搜索框）：要打进去的字符归文本框，不按
    // 首页 / 全局快捷键解析（用户把动作改绑成裸字母时，打字不会触发它）。
    if (keyTypesIntoFocusedTextField(event)) return KeyEventResult.ignored;

    final KeyEventResult focusedGamepadAction =
        dispatchNativeGamepadButtonIntent(event);
    if (focusedGamepadAction == KeyEventResult.handled) {
      return focusedGamepadAction;
    }

    final modifiers = <ModifierKey>{};
    if (HardwareKeyboard.instance.isControlPressed) {
      modifiers.add(ModifierKey.ctrl);
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      modifiers.add(ModifierKey.shift);
    }
    if (HardwareKeyboard.instance.isAltPressed) {
      modifiers.add(ModifierKey.alt);
    }
    if (HardwareKeyboard.instance.isMetaPressed) {
      modifiers.add(ModifierKey.meta);
    }

    // TODO-847: IME 激活时 logicalKey 被改写成 process，传 physicalKey 让 registry
    // 走物理键回退；文本框 composing（focusedEditableText != null）时传 null 关闭
    // 回退，避免搜索框打字误触 Ctrl+数字等快捷键。
    final PhysicalKeyboardKey? imeFallbackPhysicalKey =
        focusedEditableText() == null ? event.physicalKey : null;
    // 首页分派计划 [ShortcutSurface.home]：home → 「返回上一级」（universal，默认
    // Esc / Alt+← / 手柄 B；首页自解析它后不再冒泡到最外层 wrapper，与阅读器 / 漫画 /
    // 视频三页同一范式）→ global。
    // 查词弹窗可见时覆盖层按层表位置参与（首页排在页面层之后），命中弹窗动作已在弹窗
    // 上执行完（BUG-5968，与手柄同一入口）。
    final SurfaceShortcutHit? keyHit = resolveSurfaceShortcut(
      appModel.shortcutRegistry,
      ShortcutSurface.home,
      KeyboardShortcutInput(
        event.logicalKey,
        modifiers: modifiers,
        physicalKey: imeFallbackPhysicalKey,
      ),
    );
    if (keyHit != null && keyHit.ranOnPopup) return KeyEventResult.handled;
    ShortcutAction? action = keyHit?.action;

    if (action == null) {
      final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
      if (gamepad != null) {
        // 手柄键事件与 [_handleGamepadButton] 同一入口：经分派计划解析，查词弹窗可见
        // 时覆盖层按层表位置参与，命中弹窗动作已在弹窗上执行完。
        final ({ShortcutAction action, bool ranOnPopup})? hit =
            resolveSurfaceGamepadButton(
              appModel.shortcutRegistry,
              ShortcutSurface.home,
              gamepad,
            );
        if (hit != null && hit.ranOnPopup) return KeyEventResult.handled;
        action = hit?.action;
      }
    }

    // 页面滚动六件套（global scope，默认 ↑/↓ 单步）不由本页执行——执行体在 app 根
    // [wrapWithGlobalNavigation]，而且它对方向键的规则是「先问焦点、无目标才滚」。
    // 解析到六件套时**不能**在这里 return：`_executeShortcutAction` 对它们落 default
    // → ignored 冒泡到根固然也能滚，但下面那段方向键仲裁就对 ↑/↓ 永远不可达，按下沿
    // （根用 primaryFocus.context 仲裁）与重复沿（本页 context 仲裁）走成两条路。
    // 让六件套穿过来、与重复沿同走一条仲裁；用户改绑到其它动作的键仍照常先执行。
    if (action != null && pageScrollRequestFor(action) == null) {
      return _executeShortcutAction(action);
    }

    // Arrow keys carry no home-scope binding, so drive robust directional focus
    // navigation through the SAME helper the gamepad D-pad/stick uses — keyboard
    // and gamepad therefore behave identically. Skipped while a text field is
    // focused so the field's own cursor movement keeps working (up/down then
    // bubble to wrapWithGlobalNavigation, which lets them escape a single-line
    // field). Uses the shared arrow/editable helpers so home and the app-wide
    // wrapper read arrows and "is a text field focused" the same way — the old
    // private `is EditableText` check missed every field (the primary focus is
    // EditableText's inner Focus, not the EditableText), so it never actually
    // guarded the search field's caret.
    // 按下沿与上面的重复沿走**同一条**判据 [arrowKeyClaimedByFocus]：有焦点目标才
    // 移焦并认领，没有就放行冒泡给 app 根（↑/↓ 在那里按六件套落到页面滚动；←/→
    // 没有 global 绑定则交给框架）。此前按下沿单独走 gamepadMoveFocusInDirection 的
    // 阅读顺序回退，焦点导航关闭时同一个 ← 按一下会跳焦点、按住却不动。
    final TraversalDirection? dir = arrowTraversalDirection(event.logicalKey);
    if (dir != null && focusedEditableText() == null) {
      return arrowKeyClaimedByFocus(context, dir)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  /// 当前可见的顶层 tab：首页 → 书架 → 漫画 → 视频 → 游戏 → 下载 → 词典 → 设置。
  /// 漫画/视频/游戏三个媒体库 tab 按「功能模块」偏好显隐（默认全开，行为与旧版一致）；
  /// games（galgame 库）额外叠加 Windows 平台门控（galgame 引擎-hook 注入本就
  /// Windows-only），紧跟视频之后。底栏/侧栏的位置索引由此列表导出。
  /// 按「功能模块」偏好显隐（偏好默认全开，行为与旧版一致）。平台门控——games
  /// 的 Windows-only、扩展的桌面-only——已由 [AppModel.moduleVisibility] 合成，
  /// 这里不再叠第二遍。
  List<HomeTab> _activeTabs() => homeActiveTabs(appModel.moduleVisibility);

  /// 渲染用的当前 tab：若 `_currentTab` 已不在可见列表（例如刚在「功能模块」里
  /// 关掉当前所在库页），回落到默认落地 tab（[homeLandingTab]：首页开着是首页，
  /// 关了是第一个启用的模块），避免渲染一个不存在的 tab。
  /// `_currentTab` 与共享 notifier 随后由 [_onModuleVisibilityMaybeChanged]
  /// 纠正到同一个 tab（BUG-3256）。
  HomeTab get _visibleTab {
    final List<HomeTab> tabs = _activeTabs();
    return tabs.contains(_currentTab) ? _currentTab : homeLandingTab(tabs);
  }

  /// 设置页返回箭头的目标：来源 tab 若在设置里刚被「功能模块」关掉，回落到默认
  /// 落地 tab。
  HomeTab get _previousVisibleTab {
    final List<HomeTab> tabs = _activeTabs();
    return tabs.contains(_previousTab) ? _previousTab : homeLandingTab(tabs);
  }

  /// 查词 tab 被「功能模块」隐藏时用来承载查词页的独立路由（见 [_revealDictionary]）。
  /// 存住它是为了「已经开着就把它翻到最上层」而不是叠第二份 —— 同一时刻全 app 只能有
  /// 一个 [HomeDictionaryPage]，否则 mainTab 分区的 pending 查词会被双消费。
  Route<void>? _standaloneDictionaryRoute;

  /// 查词的**唯一**落地入口：热键（homeTabDict / homeFocusSearch）、桌面悬浮字幕点词
  /// （[AppModel.homeDictionaryTabRequest]）、剪贴板 mainTab 分区都走这里。
  ///
  /// 「功能模块 → 查词」关掉的是**页面入口**，不是查词能力本身（用户拍板：纯阅读器
  /// 仍要能查词）。于是这里按调用来源分流，[carryingPendingLookup] 就是那条界线：
  /// - **主动导航**（热键 homeTabDict / homeFocusSearch，`false`）：模块关了就是
  ///   「看不见也到不了」，直接不开——否则「关掉查词」却按 Ctrl+F 仍然弹出查词页。
  /// - **携带待消费查词**（桌面取词、悬浮字幕点词、浏览器扩展回流，`true`）：用户
  ///   刚用一个**仍然保留的能力**发起了查词，必须给它一个落地面。此时若吞掉请求，
  ///   用户只会看到窗口被唤到前台却什么也不显示，且
  ///   [DesktopLookupService.pendingText] 永远挂着（原注释记录的根因）。
  ///
  /// 两种情况下 tab 在就切 tab、tab 不在就推一个独立查词路由 —— 同一个
  /// [HomeDictionaryPage]，同一条消费路径，只是换了个承载面。
  void _revealDictionary({
    DictionaryFocusIntent? focus,
    bool carryingPendingLookup = false,
  }) {
    if (!mounted) return;
    if (!carryingPendingLookup &&
        !appModel.moduleVisibility.isEnabled(ModuleId.lookup)) {
      return;
    }
    void requestFocus() {
      if (focus == null) return;
      _dictFocusSignal.value = DictionaryFocusRequest(focus);
    }

    // 切 tab 只有在 HomePage **真的是栈顶**时才等于「用户看得见查词页」：阅读器 /
    // 播放器 / 漫画都是 `Navigator.push` 压在 HomePage 之上的全屏路由（BUG-286 已
    // 记过这条），此时 [_selectTab] 只是在被完全遮住的 IndexedStack 里换了一页 ——
    // 用户看到的是「窗口弹到前台却什么都没变」，正是本方法要消灭的那个形态。
    //
    // 所以判据是「查词页会不会被看见」，而不是「查词 tab 在不在导航里」。被遮住时
    // 改推独立查词路由压在最上层：立刻可见，返回键退回原来的书 / 视频。**刻意不用
    // popUntil 把上面的路由弹掉** —— BUG-286 定过这条边界：不能为了看个词强退阅读器
    // 并停掉有声书。
    final bool homeIsTopmost = ModalRoute.of(context)?.isCurrent ?? true;
    if (homeIsTopmost && _activeTabs().contains(HomeTab.dictionaries)) {
      _selectTab(HomeTab.dictionaries);
      requestFocus();
      return;
    }
    final Route<void>? existing = _standaloneDictionaryRoute;
    if (existing != null && existing.isActive) {
      // 已经开着：翻到最上层即可，绝不叠第二个查词页。
      Navigator.of(
        context,
      ).popUntil((Route<Object?> route) => route == existing);
      requestFocus();
      return;
    }
    final Route<void> route = adaptivePageRoute<void>(
      context: context,
      builder: (_) => _StandaloneDictionaryRoute(focusSignal: _dictFocusSignal),
    );
    _standaloneDictionaryRoute = route;
    unawaited(
      Navigator.of(context).push<void>(route).whenComplete(() {
        if (identical(_standaloneDictionaryRoute, route)) {
          _standaloneDictionaryRoute = null;
        }
      }),
    );
    // 请求是可挂起的 pending，页面挂载后自己取；不必等帧。
    requestFocus();
  }

  /// 用户从导航（移动底栏 / 桌面 rail）点选 tab 的**唯一**入口。
  ///
  /// 与程序化切 tab（桌面取词落地、dashboard 卡片、快捷键）分开：点「查词」是
  /// 「我要查个新词」这一条明确意图，故顺带清空上次残留的查询并聚焦搜索框——
  /// 键盘随焦点弹起。程序化路径继续走 [_selectTab]，不受影响（桌面取词正要把
  /// pending 的词填进去，清空会把它擦掉）。
  void _selectTabFromNav(HomeTab tab) {
    _selectTab(tab);
    if (tab != HomeTab.dictionaries) return;
    if (!_activeTabs().contains(HomeTab.dictionaries)) return;
    _dictFocusSignal.value = const DictionaryFocusRequest(
      DictionaryFocusIntent.clearQuery,
    );
  }

  /// 统一切换顶层 tab：进入「设置」前记录来源 tab，供设置全屏返回箭头切回。
  /// 所有切 tab 入口（侧栏 / 底栏 / 快捷键 / 程序化跳转）都走这里，保证
  /// _previousTab 一致。目标 tab 已被「功能模块」隐藏时直接忽略：隐藏即该页
  /// 不可达，快捷键 / 「查看下载」/ 桌面查词请求都不该把用户莫名其妙甩到首页
  /// （旧行为：`_currentTab` 设成隐藏 tab 后由 [_visibleTab] 兜底成首页）。
  void _selectTab(HomeTab tab) {
    if (!_activeTabs().contains(tab)) {
      // 拒绝之后必须把共享 notifier 拨回真实选中态：外部写入方（dashboard 卡片、
      // galgame 浮窗、设置里的游戏入口）是**先写 notifier 再由 [_onShellTabRequested]
      // 转交**的，早退不回滚就会留下脏值——macOS 根侧栏与桌面自绘顶栏标题都直接
      // 读它（main.dart 的 FushiDesktopTitleBar），于是关掉视频后顶栏仍写「视频」
      // 而正文是首页。
      if (homeShellTabNotifier.value != _currentTab) {
        homeShellTabNotifier.value = _currentTab;
      }
      return;
    }
    // A same-route home-tab switch (IndexedStack, no route push/pop) still
    // changes the visible screen, so reset any focus ring lit on the old tab so
    // it is not carried onto the new one (BUG-398). Route-based navigation is
    // covered by AppModel.focusHighlightObserver; this handles the tab case the
    // NavigatorObserver cannot see.
    if (tab != _currentTab) {
      appModelNoUpdate.gamepadService.resetHighlightForScreenSwitch();
    }
    setState(() {
      if (tab == HomeTab.settings && _currentTab != HomeTab.settings) {
        _previousTab = _currentTab;
      }
      _currentTab = tab;
    });
    // Reflect the selection into the shared notifier so the macOS root sidebar
    // (built outside HomePage) stays in sync. Guarded by value-equality inside
    // ValueNotifier, so this never re-enters _onShellTabRequested pointlessly.
    homeShellTabNotifier.value = tab;
  }

  /// 当前所在 tab 被「功能模块」关掉时，把选中身份（`_currentTab` + 共享
  /// [homeShellTabNotifier]）落到 [_visibleTab] 正在渲染的默认落地 tab。
  ///
  /// BUG-3256：首页（2026-10-09 起可关）等模块不一定从设置页关——ctl
  /// `/api/admin/modules`、互联下载配置 / 备份恢复后的偏好刷新、新手引导写回都能
  /// 在用户停在该 tab 时关掉它。正文由 [_visibleTab] 兜底到落地 tab，但 notifier
  /// 留着旧值：桌面自绘标题栏写「首页」、正文却是别的页。AppModel 一通知就核对
  /// 一次（只算一张 tab 表，代价可忽略）；构建期间的通知推到帧后，免得在别的
  /// widget 构建时改写 notifier。
  void _onModuleVisibilityMaybeChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _onModuleVisibilityMaybeChanged(),
      );
      return;
    }
    final List<HomeTab> tabs = homeActiveTabs(
      appModelNoUpdate.moduleVisibility,
    );
    if (tabs.contains(_currentTab)) return;
    _selectTab(homeLandingTab(tabs));
  }

  /// 外部入口（ctl 路由等）直接写 [homeShellTabNotifier]；route that
  /// external request through the SAME [_selectTab] path so _previousTab and the
  /// focus-ring reset run identically to a rail/bottom-bar/shortcut switch. Guard
  /// against the echo from _selectTab's own write-back.
  void _onShellTabRequested() {
    final HomeTab requested = homeShellTabNotifier.value;
    if (requested == _currentTab) return;
    if (!mounted) return;
    _selectTab(requested);
  }

  /// next/prev 快捷键：在当前可见 tab 列表里环形步进（视频开关变化时自动适配长度）。
  void _cycleTab(int delta) {
    final List<HomeTab> tabs = _activeTabs();
    final int current = tabs.indexOf(_visibleTab);
    final int next = (current + delta) % tabs.length;
    _selectTab(tabs[(next + tabs.length) % tabs.length]);
  }

  /// 首页的**鼠标绑定通道**：与 [_handleKeyEvent] 挂在同一层、同一份注册表、同一个
  /// 执行体 [_executeShortcutAction]，只是触发器换成了鼠标非主键。
  ///
  /// ⚠️ 与视频页同一条几何限制：查词浮层可见时，根 Overlay 的 `LookupDismissBarrier`
  /// （`Positioned.fill` + 叶子 `ColoredBox`，命中行为 opaque）会吃光指针，本入口收不到
  /// 任何按下。那半边由 barrier 自己的 `onNonPrimaryButtonDown` 承接。
  void _handleHomePointerDown(PointerDownEvent event) {
    final ShortcutAction? action = resolveMouseBindingAction(
      registry: appModel.shortcutRegistry,
      buttons: event.buttons,
      surface: ShortcutSurface.home,
    );
    if (action == null) return;
    // 执行体返回 ignored 说明本页没接（等价于键盘的 ignored 冒泡），此时**不认领**，
    // 让 app 根兜底照常有机会解析同一个按钮上的 universal / global 绑定。
    dispatchClaimedMouseAction(
      event,
      () => _executeShortcutAction(action) == KeyEventResult.handled,
    );
  }

  /// 切 tab 类快捷键的统一执行体：目标 tab 被「功能模块」关掉时返回
  /// [KeyEventResult.ignored] 而**不是** handled。
  ///
  /// 差别是真实的：handled 会把按键**认领掉**，同一个物理键上绑的 universal /
  /// global 动作再也收不到它——于是「关掉书架后 Ctrl+1 既不切 tab、也不再冒泡」，
  /// 变成一个吃键的黑洞。不可达就等于本页没接，让它照常往上冒。
  KeyEventResult _selectTabFromShortcut(HomeTab tab) {
    if (!_activeTabs().contains(tab)) return KeyEventResult.ignored;
    _selectTab(tab);
    return KeyEventResult.handled;
  }

  KeyEventResult _executeShortcutAction(ShortcutAction action) {
    switch (action) {
      case ShortcutAction.homeTabBooks:
        return _selectTabFromShortcut(HomeTab.books);
      case ShortcutAction.homeTabDict:
        if (!appModel.moduleVisibility.isEnabled(ModuleId.lookup)) {
          return KeyEventResult.ignored;
        }
        _revealDictionary();
        return KeyEventResult.handled;
      case ShortcutAction.homeTabSettings:
        // 设置恒在，不可能不可达；仍走同一条路保持形态一致。
        return _selectTabFromShortcut(HomeTab.settings);
      case ShortcutAction.homeTabNext:
        _cycleTab(1);
        return KeyEventResult.handled;
      case ShortcutAction.homeTabPrev:
        _cycleTab(-1);
        return KeyEventResult.handled;
      case ShortcutAction.homeFocusSearch:
        if (!appModel.moduleVisibility.isEnabled(ModuleId.lookup)) {
          return KeyEventResult.ignored;
        }
        _revealDictionary(focus: DictionaryFocusIntent.keepQuery);
        return KeyEventResult.handled;
      case ShortcutAction.globalBack:
        Navigator.of(context).maybePop();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  /// Handles a gamepad button delivered via [GamepadButtonIntent] (desktop
  /// polled path), routing it through the same actions as the key-event path.
  /// Returns true when consumed; false lets the GamepadService fall back to
  /// directional focus / activate / global back.
  /// Resolution goes through [resolveSurfaceGamepadButton] (the dispatch plan
  /// decides where the dictionary-popup overlay sits); a popup action that hit
  /// has already run on the visible popup.
  bool _handleGamepadButton(GamepadButton button) {
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          appModel.shortcutRegistry,
          ShortcutSurface.home,
          button,
        );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    return _executeShortcutAction(hit.action) == KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!appModel.isDatabaseOpen) {
      return const SizedBox.shrink();
    }

    _queuedMines = queuedMineCountOf(ref, appModel.database);

    final Widget home = HomeSyncExitScope(
      isSettingsTab: () => _visibleTab == HomeTab.settings,
      child: Actions(
        // Desktop gamepad path: the GamepadService dispatches
        // GamepadButtonIntent here (no gameButton* key events on desktop).
        // Resolving it against the home plan (home → universal on the gamepad
        // channel; gamepad global actions bubble to the app root, after the
        // dictionary-popup overlay) routes polled controller input through the
        // same actions as the key-event path.
        actions: <Type, Action<Intent>>{
          GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
            onInvoke: (GamepadButtonIntent intent) =>
                _handleGamepadButton(intent.button),
          ),
        },
        child: Focus(
          // Autofocus on every platform: on mobile no field on the home tabs
          // grabs focus at mount, so without this the FocusManager has no
          // primary focus and hardware-keyboard / gamepad shortcuts never
          // reach _handleKeyEvent until the user taps something. The home
          // search field focuses on demand, so this never fights an editable.
          autofocus: true,
          // But this wrapper spans the whole page, so it must NOT be a
          // traversal target: otherwise directional (keyboard arrow /
          // gamepad) navigation lands on it and the focus ring covers the
          // entire window. skipTraversal keeps it as a key-event sink only;
          // Tab/arrow/D-pad traversal moves between the real controls and
          // the ring follows them. Shortcut keys still bubble up here.
          skipTraversal: true,
          focusNode: _keyboardFocusNode,
          onKeyEvent: _handleKeyEvent,
          // 鼠标通道与键盘挂在同一层：作用域（整页）与解析阶梯都必须与
          // [_handleKeyEvent] 对齐，挂低了就会重演 BUG-1864 那种「注册表声明整页、
          // 挂载点只在子树，焦点一进面板整张表就够不着」。
          //
          // `translucent`：本层不画东西，默认 deferToChild 会让空白区收不到按下。
          // [Listener] 不进手势竞技场、不消费事件，下面那个 GestureDetector 的
          // onTap（只认主键）与所有子控件照常工作。
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _handleHomePointerDown,
            child: GestureDetector(
              onTap: () {
                final FocusNode? current = FocusManager.instance.primaryFocus;
                if (current != null && current != _keyboardFocusNode) {
                  current.unfocus();
                }
              },
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // BUG-401: classify on the real physical width
                  // (logical × appUiScale). This LayoutBuilder sits INSIDE
                  // FushiAppUiScale, so `constraints.maxWidth` is the
                  // inflated logical canvas width; reading it directly kept
                  // desktop locked to the nav-rail layout and the phone
                  // (bottom-bar) layout was unreachable however narrow the
                  // real window got dragged.
                  final sizeClass = windowSizeClassReal(
                    constraints.maxWidth,
                    FushiAppUiScale.of(context),
                  );
                  // compact(<600) → 底栏；medium/expanded(≥600，含竖屏平板) → 侧边布局。
                  if (sizeClass == WindowSizeClass.compact) {
                    return _buildMobileLayout();
                  }
                  return _buildDesktopLayout(sizeClass);
                },
              ),
            ),
          ),
        ),
      ),
    );
    // 桌面剪贴板/热键查词不再叠加独立 overlay 页；监听生命周期收窄到查词 tab。
    // 系统窗口材质（Windows 11 Mica / macOS vibrancy）生效时首页外壳 scaffold
    // 刷成 0.6 的 surface。注意：装了桌面 frame（[FushiDesktopTitleBar]）的宿主
    // 上，根层 frame 是一整块实色 surface 垫在所有路由下面，系统材质在正常画面
    // 里透不出来，这层半透明没有可见效果（BUG-5888，用户 2026-11-28 拍板维持
    // 现状，不改 frame）；只有外壳下面没有实色底时才真正透出系统背景。push
    // 出去的页面不受影响，仍是实心底。玻璃设计系统下内容区由
    // [_GlassContentSurface] 垫回实色分组底（Apple 26：内容层永远是实色）。
    // BackdropGroup：外壳里并排的玻璃导航（侧栏 / 底栏）用
    // BackdropFilter.grouped 共用一次背景采样，不再各自抓一遍屏。
    return ValueListenableBuilder<bool>(
      valueListenable: WindowCaptionChannel.systemBackdropActive,
      child: BackdropGroup(child: home),
      // 结构恒定：恒套一层 Theme、只换 data。按 mica 增删这层会让整棵首页
      // （满是 GlobalKey）在 LayoutBuilder 重建里重挂，触发 framework
      // `_elements.contains(element)` 断言（Mac 调试版红屏）。
      builder: (BuildContext context, bool mica, Widget? child) {
        final ThemeData theme = Theme.of(context);
        // 形状背景在画时整条路由底是实色（[FushiPageBackdrop]），窗口材质本来
        // 就透不出来；此时再刷 0.6 的 surface 只会把形状洗成一片白。
        return Theme(
          data: mica && !FushiPageBackdrop.activeOf(context)
              ? theme.copyWith(
                  scaffoldBackgroundColor: theme.colorScheme.surface.withValues(
                    alpha: 0.6,
                  ),
                )
              : theme,
          child: child!,
        );
      },
    );
  }

  /// Apple 设计系统（iOS 26 / macOS 26）的滚动驱动导航层状态：内容是否滚到
  /// 顶部 / 底部导航层下面（scroll edge effect）与底部标签栏的最小化。
  final FushiAppleScrollChrome _appleChrome = FushiAppleScrollChrome();

  /// 外壳大标题条的收起状态（两套设计系统共用）。
  final FushiLargeTitleCollapse _largeTitle = FushiLargeTitleCollapse();

  /// 外壳大标题条右侧的页头动作槽：库页 / 浏览 / 查词的页头在外壳里时把动作
  /// 登记到这里（分区页签因此独占整行），可见那份由大标题条画出。
  final _HomeShellActionsSlot _shellActions = _HomeShellActionsSlot();

  /// 内容区外包一层滚动观察（喂 [_appleChrome] 与 [_largeTitle]）+ 顶部的
  /// 页面大标题条（[FushiShellLargeTitleBar]）+ 内容区顶部的 scroll edge 带
  /// （内容滚上去之后，顶部一段 soft 渐隐；只渐隐不模糊——下面常是静止的
  /// 页头）。结构恒定：MD3 下同样挂着这层 NotificationListener / Stack，只是
  /// 不处理通知、不画边缘带，切设计系统不重挂内容子树。
  Widget _withAppleScrollChrome(Widget content) {
    _appleChrome.syncScope(_visibleTab);
    _largeTitle.syncScope(_visibleTab);
    final _HomeShellSkin skin = _HomeShellSkin.of(context);
    return NotificationListener<Notification>(
      onNotification: (Notification notification) {
        // 隐藏的保活 tab / 分区后台加载发来的尺寸通知不算数。
        if (!fushiNotificationDrivesPageChrome(notification)) return false;
        _largeTitle.handleNotification(notification);
        // 底栏随滚动收起（Apple 胶囊 / MD3 悬浮胶囊共用同一台状态机：只认
        // 用户滚动、到顶到底的回弹不触发，见 GlassTabBarMinimizeController）。
        // 顶部 scroll edge 带仍只有 Apple 画。
        _appleChrome.handleNotification(notification);
        return false;
      },
      // 外壳大标题条在内容之上（库页的分区页签行之上）；条与内容的父层两套
      // 设计系统、有无标题都恒定，只靠条的高度 / 透明度变化。
      //
      // MD3 库页（书 / 漫画 / 视频 / 游戏，内容顶部是叠放的浮动工具栏）：这一行
      // 不摆标题（[_HomeShellSkin.titleRow]）——宽窗页面名并进库页自己的工具栏行
      // （[_HomeShellSkin.inlineTitleScope]），窄窗不显示，内容经
      // [FushiFloatingChromeInset] 让出恒定的顶部高度。
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ListenableBuilder(
            listenable: _largeTitle,
            builder: (BuildContext context, Widget? _) => skin.titleRow(
              _visibleTab,
              () => Padding(
                // Apple 宽窗侧栏外壳：内容区从窗口上沿铺起，标题条排在窗口
                // 按钮行下面（见 [_appleSidebarTopInsetFor]）。
                padding: EdgeInsets.only(
                  top:
                      AppleSidebarTopBleed.activeOf(context) &&
                          _shellBarTitleFor(_visibleTab) != null
                      ? MediaQuery.paddingOf(context).top
                      : 0,
                ),
                child: _buildShellTitleBar(),
              ),
            ),
          ),
          Expanded(
            // 库页标题让出的顶部高度不在这里下发：它按 tab 不同，而这里是全部
            // 保活 tab 的共同祖先（见 [_shellTitleInsetFor]）。
            child: _withTopScrollEdge(content, skin: skin),
          ),
        ],
      ),
    );
  }

  bool _shellWindowCompact() =>
      windowSizeClassReal(
        MediaQuery.sizeOf(context).width,
        FushiAppUiScale.of(context),
      ) ==
      WindowSizeClass.compact;

  /// [tab] 的内容为外壳标题让出的顶部高度（[_HomeShellSkin.floatingTitleInset]：
  /// M3E 库页窄窗不显示标题、宽窗标题并进工具栏行，都只留 8 的呼吸；标题按行摆
  /// 的 tab 为 0）。
  ///
  /// 按 **tab 自己**算、由 [_buildTabContent] 在各 tab 的子树里下发
  /// [FushiFloatingChromeInset]，不能按当前可见 tab 算了挂在全部 tab 的共同祖先
  /// 上（BUG-4851）：那样每次在库页（8）与首页 / 查词 / 复习 / 设置（0）之间切，
  /// 这个值就翻一次，所有访问过的隐藏保活页里读它的浮动工具区、滚动视图、网格
  /// 都跟着在切 tab 的那一帧重建 + 重排。
  double _shellTitleInsetFor(HomeTab tab) {
    // 首页（重设计外壳的页头大字）在手机上与库页同一条大字行：外壳同样留
    // [fushiMastheadOuterGap]，页名基线、主按钮与书架对齐（设计稿 11-20 #18）。
    // 平板 / 桌面不在本次范围，仍为 0。
    if (tab == HomeTab.home &&
        shellRedesignActive(context) &&
        _shellWindowCompact()) {
      return fushiMastheadOuterGap(context);
    }
    return _HomeShellSkin.of(context).floatingTitleInset(tab);
  }

  /// 外壳大标题条（形态由 [_HomeShellSkin.titleBar] 定）。
  Widget _buildShellTitleBar() {
    _shellActions.shellTrailing = _navigationBarBackgroundTasksAction();
    return _HomeShellSkin.of(context).titleBar(
      tab: _visibleTab,
      title: _shellBarTitleFor(_visibleTab),
      scrolledCollapsed: _largeTitle.collapsed,
      actions: _shellActions,
    );
  }

  /// 导航栏里的「后台任务」入口（[_HomeShellSkin.navigationBarTasksAction]：Apple
  /// 外壳大标题行右侧一颗 bar button，外圈套分段进度环；行高为 0 时退回 FAB）。
  /// 视频库页头自带的补刮按钮是常驻入口（含空闲时看历史），与这颗不冲突。
  Widget? _navigationBarBackgroundTasksAction() {
    if (!_hasBackgroundTasks) return null;
    return _HomeShellSkin.of(context).navigationBarTasksAction(
      titleRowShown: _shellBarTitleFor(_visibleTab) != null,
      build: _buildNavigationBarBackgroundTasksAction,
    );
  }

  Widget _buildNavigationBarBackgroundTasksAction() {
    // 标准 bar button（焦点 / 按压 / 命中区照旧）外叠一圈不接点击的进度环。
    return ListenableBuilder(
      listenable: _backgroundTasksListenable,
      builder: (BuildContext context, _) {
        final List<BackgroundTask> tasks = _backgroundTasks();
        return Stack(
          alignment: Alignment.center,
          children: <Widget>[
            FushiIconButton(
              key: const ValueKey<String>('video-source-background-task-panel'),
              tooltip: _backgroundTasksTooltipText(tasks),
              label: t.video_source_scrape_tasks_open,
              icon: backgroundTasksIcon(tasks),
              onTap: () => unawaited(_openBackgroundTasks()),
            ),
            IgnorePointer(
              child: BackgroundTasksGlyph(
                tasks: tasks,
                size: 36,
                showIcon: false,
                color: appleColorsOf(context).accent,
              ),
            ),
          ],
        );
      },
    );
  }

  /// 悬停 / 长按气泡：每项一行；入口刚收起的那一拍任务已空时退回入口名。
  String _backgroundTasksTooltipText(List<BackgroundTask> tasks) {
    if (tasks.isEmpty) return t.video_source_scrape_tasks_open;
    final String running = backgroundTasksTooltip(tasks);
    // 只剩跑完但有失败、还没看过的那几轮：在跑的一行都没有，说失败。
    if (running.isNotEmpty) return running;
    return tasks.any((BackgroundTask t) => t.errors.isNotEmpty)
        ? t.sync_last_failed
        : t.video_source_scrape_tasks_open;
  }

  /// 内容顶部是叠放浮动工具栏（[FushiFloatingChromeOverlay]）的 tab：这些库页
  /// 的主滚动视图 / 分区都消费 [FushiFloatingChromeInset]，外壳大标题可以叠在
  /// 它们上面。
  static bool _tabHasFloatingChrome(HomeTab tab) => switch (tab) {
    HomeTab.books ||
    HomeTab.manga ||
    HomeTab.video ||
    HomeTab.games ||
    HomeTab.music ||
    HomeTab.browse ||
    // 「浏览器」模块（WebHubPage）同一套「标题胶囊 + 页签胶囊」工具栏行，子页
    // 消费 [FushiFloatingChromeInset]。
    HomeTab.web => true,
    _ => false,
  };

  /// 外壳大标题条下面那条 scroll edge 带（内容滚上去之后内容区顶部的 soft 渐隐，
  /// 画不画由 [_HomeShellSkin.topScrollEdge] 定）。
  Widget _withTopScrollEdge(Widget content, {required _HomeShellSkin skin}) {
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        content,
        ...skin.topScrollEdge(
          // Apple 宽窗侧栏外壳里没有标题条的 tab，内容从窗口按钮行下面开始
          // （见 [_appleSidebarTopInsetFor]），带子跟着下移。
          () => Builder(
            builder: (BuildContext context) => Positioned(
              top:
                  AppleSidebarTopBleed.activeOf(context) &&
                      _shellBarTitleFor(_visibleTab) == null
                  ? MediaQuery.paddingOf(context).top
                  : 0,
              left: 0,
              right: 0,
              height: 14,
              child: ListenableBuilder(
                listenable: _appleChrome,
                builder: (BuildContext context, Widget? _) =>
                    FushiAppleScrollEdge(
                      side: FushiScrollEdgeSide.top,
                      visible:
                          _appleChrome.contentUnderTop &&
                          !_tabOwnsTopScrollEdge(_visibleTab),
                      blur: false,
                    ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// [tab] 自己画顶部 scroll edge，外壳不再在内容区顶部叠一条（见
  /// [homeTabOwnsTopScrollEdge]）。
  bool _tabOwnsTopScrollEdge(HomeTab tab) =>
      homeTabOwnsTopScrollEdge(tab, redesign: shellRedesignActive(context));

  /// 外壳为 [tab] 显示的页面大标题：有自己分区页签行、却没有页面名的库页
  /// （书架 / 漫画 / 视频 / 游戏）与浏览、浏览器、查词。桌面自绘控制条已不再显示
  /// 页面标题，这里是这些页面唯一的页面名。首页（仪表盘）、复习与设置
  /// 自带标题或不需要，返回 null。
  String? _shellTitleFor(HomeTab tab) =>
      _HomeShellSkin.of(context).shellTitleFor(
        tab,
        compact:
            windowSizeClassReal(
              MediaQuery.sizeOf(context).width,
              FushiAppUiScale.of(context),
            ) ==
            WindowSizeClass.compact,
        redesign: shellRedesignActive(context),
      );

  /// 外壳大标题条**自己画**的页面名（null = 行高为 0）。与 [_shellTitleFor] 的
  /// 区别：重设计外壳下库页的页头大字已经用外壳下发的页面名画了这一行，外壳
  /// 条不再画第二遍（BUG：Cupertino 库页页名画两遍，见 [homeShellBarTitleFor]）。
  /// 「后台任务」入口是否进栏也按这一份判，条不画就退回右下 FAB。
  String? _shellBarTitleFor(HomeTab tab) =>
      _HomeShellSkin.of(context).shellBarTitleFor(
        tab,
        compact:
            windowSizeClassReal(
              MediaQuery.sizeOf(context).width,
              FushiAppUiScale.of(context),
            ) ==
            WindowSizeClass.compact,
        redesign: shellRedesignActive(context),
      );

  /// 全部视频里还排着队的卡片张数（[build] 每次读 [queuedMineCountOf]）。
  int _queuedMines = 0;

  /// 单个 [HomeTab] 的导航项（图标 + 标签）。底栏/侧栏/macOS 根侧栏共用同一顶层
  /// [homeNavItemFor]，保证三处标签/选中图标一致。
  AdaptiveNavItem _navItemFor(HomeTab tab) => homeNavItemFor(
    tab,
    queuedMines: _queuedMines,
    peek: homeNavPeekFor(
      tab,
      ref: ref,
      appModel: appModel,
      contextOf: () => context,
      videoRepo: () => _videoRepository,
      goToTab: _selectTabFromNav,
      // 与其它下载端口同走 _popToBrowseTab：先判可达、再回到 home 这一层路由
      // （peek 也可能在 pushed 页上被唤起），只切 tab 会停在原页面上。
      openDownloads: () {
        _popToBrowseTab(BrowseTab.downloads);
      },
    ),
  );

  /// 可见 tab 列表对应的导航项（与 [_activeTabs] 顺序一致）。
  List<AdaptiveNavItem> _navItems(List<HomeTab> tabs) =>
      tabs.map(_navItemFor).toList();

  Widget _buildDesktopLayout(WindowSizeClass sizeClass) {
    _inMobileLayout = false;
    // 设置 tab 与其它 tab 同壳：主导航 rail 常驻 + 设置自己的二栏 list-detail，
    // 全平台一致（用户 2026-11-17：平板 / Linux 宽屏也不再「隐藏 rail + 返回箭头 +
    // 『设置』大标题」的二级界面，统一成 Windows / macOS 的样子）。切走靠 rail，
    // 系统返回键由 [HomeSettingsTabContent] 的 PopScope 切回来源 tab。
    final List<HomeTab> tabs = _activeTabs();
    final bool reversed = appModel.prefsRepo.reverseNavigationBar;
    final List<AdaptiveNavItem> items = _navItems(tabs);
    final List<AdaptiveNavItem> displayItems = reversed
        ? items.reversed.toList()
        : items;
    final int visualIndex = homeVisualIndexForTab(
      tabs: tabs,
      tab: _visibleTab,
      reversed: reversed,
    );

    void selectVisual(int index) {
      _selectTabFromNav(
        homeTabForVisualIndex(
          tabs: tabs,
          visualIndex: index,
          reversed: reversed,
        ),
      );
    }

    // rail + 内容区（展开 / 收起由 [resolveAdaptiveNavLayout] 定；MD3 rail 顶部
    // 菜单钮手动切换并记住，M3E 展开 rail 取代旧侧边抽屉）。
    Widget railRow({required bool extended}) => Row(
      children: [
        // Each rail destination is its own gamepad/keyboard focus target,
        // so the app focus ring hugs the single selected item; D-pad
        // Up/Down steps between them and Left/Right leaves to the content.
        FocusTraversalGroup(
          child: adaptiveNavRail(
            context: context,
            currentIndex: visualIndex,
            onTap: selectVisual,
            items: displayItems,
            leading: const NavRailBrandButton(),
            extended: extended,
            onToggleExtended: () =>
                unawaited(appModel.setNavRailExpanded(!extended)),
          ),
        ),
        // 镂空脊：内容区起始边读成一块大圆角「舞台」。
        Expanded(
          child: ShellStageTopBleed(
            top: MediaQuery.paddingOf(context).top,
            child: NavRailStage(
              child: SafeArea(
                left: false,
                right: false,
                bottom: false,
                child: _homeContentPane(),
              ),
            ),
          ),
        ),
      ],
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: NavRailSafeArea(
        // 镂空脊 / Apple 贴边侧栏：侧栏色块铺到窗口上沿（自绘标题行浮在其上），
        // 顶部安全区改由侧栏内容与内容区各自让开（[NavRailSafeArea]）。
        // 这里曾是 macOS 交通灯保留带（BUG-869）：透明标题栏 + full-size content
        // view 下交通灯不计入 SafeArea，会压住导航 rail 顶部。macOS 现在与 Windows
        // 一样自绘顶栏、交通灯在 `main()` 里被隐藏，rail 本来就落在顶栏之下，
        // 再留一条 28pt 就是纯空白。
        // Two traversal groups so Tab / Shift+Tab walk each region as one block
        // in visual order (whole rail, then whole content) instead of zig-zagging
        // between the rail and the content pane row-by-row.
        //
        // rail 展开 / 收起过渡中被藏起的保活 tab 宽度保持恒定（见
        // NavRailContentSync 与 buildBody），免得它们每帧重排；可见内容照常
        // 随 rail 重排，否则右侧贴边内容整段过渡被裁、结束时弹回（BUG-3447）。
        //
        // 画哪种主导航只看 [resolveAdaptiveNavLayout]（桌面标题栏的缩进也读它），
        // 页面不另判设计系统与收展记忆。
        child: NavRailContentSync(
          child: ValueListenableBuilder<bool?>(
            valueListenable: appModel.navRailExpandedNotifier,
            builder: (BuildContext context, bool? userExpanded, _) =>
                switch (resolveAdaptiveNavLayout(
                  context,
                  sizeClass: sizeClass,
                  userExpanded: userExpanded,
                )) {
                  AdaptiveNavLayout.railCollapsed => railRow(extended: false),
                  AdaptiveNavLayout.railExpanded => railRow(extended: true),
                  AdaptiveNavLayout.appleSidebar => _appleSidebarShell(
                    tabs: tabs,
                    reversed: reversed,
                    displayItems: displayItems,
                    visualIndex: visualIndex,
                    selectVisual: selectVisual,
                    tabBar: false,
                  ),
                  AdaptiveNavLayout.appleTabBar => _appleSidebarShell(
                    tabs: tabs,
                    reversed: reversed,
                    displayItems: displayItems,
                    visualIndex: visualIndex,
                    selectVisual: selectVisual,
                    tabBar: true,
                  ),
                },
          ),
        ),
      ),
    );
  }

  /// 宽屏首页的内容区（rail / 侧栏右边那一块）。
  Widget _homeContentPane() => _GlassContentSurface(
    child: _withAppleScrollChrome(
      FocusTraversalGroup(child: _bodyWithMiniBar()),
    ),
  );

  /// Apple 宽窗侧栏里「当前库页展开的分区子项」的登记处（方案 A，见
  /// [AppleSidebarLibraryHost]）：各库页布局登记，侧栏外壳监听。
  final AppleSidebarLibraryHost _sidebarLibraryHost = AppleSidebarLibraryHost();

  /// Apple 设计系统宽窗口：侧栏 ↔ 顶部标签栏外壳（[AppleSidebarTabsShell]）。
  /// 分组按模块性质：媒体库（首页 + 各库页 + 网页）/ 工具（浏览、查词、复习）/
  /// 底部钉设置。[tabBar] 来自 [resolveAdaptiveNavLayout]（收成标签栏 = 用户
  /// 把 rail 记成「收起」，与 MD3 rail 的菜单钮同一个偏好）。
  Widget _appleSidebarShell({
    required List<HomeTab> tabs,
    required bool reversed,
    required List<AdaptiveNavItem> displayItems,
    required int visualIndex,
    required ValueChanged<int> selectVisual,
    required bool tabBar,
  }) {
    const Set<HomeTab> tools = <HomeTab>{
      HomeTab.browse,
      HomeTab.dictionaries,
      HomeTab.srs,
    };
    final List<int> library = <int>[];
    final List<int> toolIndices = <int>[];
    final List<int> footer = <int>[];
    for (int i = 0; i < displayItems.length; i++) {
      final HomeTab tab = homeTabForVisualIndex(
        tabs: tabs,
        visualIndex: i,
        reversed: reversed,
      );
      if (tab == HomeTab.settings) {
        footer.add(i);
      } else if (tools.contains(tab)) {
        toolIndices.add(i);
      } else {
        library.add(i);
      }
    }
    return FocusTraversalGroup(
      child: AppleSidebarTabsShell(
        libraryHost: _sidebarLibraryHost,
        items: displayItems,
        currentIndex: visualIndex,
        onTap: selectVisual,
        leading: const NavRailBrandButton(),
        sections: <AppleSidebarSection>[
          AppleSidebarSection(title: t.nav_section_library, indices: library),
          if (toolIndices.isNotEmpty)
            AppleSidebarSection(
              title: t.nav_section_tools,
              indices: toolIndices,
            ),
        ],
        footer: footer,
        tabBar: tabBar,
        onToggle: () => unawaited(appModel.setNavRailExpanded(tabBar)),
        child: AppleSidebarLibraryScope(
          host: _sidebarLibraryHost,
          child: _homeContentPane(),
        ),
      ),
    );
  }

  /// 内容主体 + 底部迷你条：推荐包下载（BUG-2165）在上、「正在听书」（TODO-291
  /// 阶段2）在下，各自无任务时收起（[SizedBox.shrink]，不占布局）。
  ///
  /// 这里是三套布局（移动底栏 / 桌面 rail / macOS）**唯一**的共用点，也是 app 里
  /// 唯一一处「跨全部 home tab 常驻」的挂载位。推荐包那条 9.5 GB 的下载在
  /// BUG-2097 之后确实活过了向导，但可见入口只剩设置 → 系统里那一行 —— 新用户
  /// 走完引导正好落在首页，屏幕上一个像素都不说明它还在下。挂在这里它才真的
  /// 「有个地方看进度」。
  Widget _bodyWithMiniBar() {
    // 这两条是全 app 唯一「跨全部 home tab 常驻」的挂载位，也因此是最显眼的一处
    // 模块泄漏：推荐包下载进度条属下载模块、正在听书条属听书模块，此前无条件挂着
    // ——关掉下载/听书后它们仍钉在首页底部，与「看起来像纯粹的阅读器」直接相反。
    final ModuleVisibility visibility = appModel.moduleVisibility;
    return Column(
      key: _homeBodyKey,
      children: <Widget>[
        // 横滑切模块（只在手机底栏布局启用）。结构三套布局恒定，只翻 enabled：
        // 按布局增删这一层会让 GlobalKey 下的整棵正文重挂（BUG-2719 的那个坑）。
        Expanded(
          // 音乐播放条真悬浮在正文之上（用户 2026-10-29：「做成真悬浮不要占住
          // 底部」）：不再占 Column 的一行，胶囊两侧透出、点得到下面的内容。
          child: MusicFloatingBarHost(
            // 各 tab 自管底部留白；音乐页自己包 MusicBarReserve。
            reserveSpace: false,
            child: HomeModuleSwipeDetector(
              enabled: _moduleSwipeEnabled(),
              tracker: _moduleRoot,
              controller: _moduleSwipe,
              targetFor: _moduleSwipeTarget,
              onSwipe: _selectTab,
              child: buildBody(),
            ),
          ),
        ),
        // 玻璃设计系统的移动布局里内容延伸到悬浮标签栏下面（extendBody），
        // 迷你条得抬到胶囊之上；它们空闲时收成零高，此时不能留空白，否则内容
        // 就滚不到胶囊底下了——见 [_FloatingBarInset]。其余布局这里的 bottom
        // padding 已被 SafeArea 吃掉，是 0，几何不变。
        _FloatingBarInset(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (visibility.isEnabled(ModuleId.browse))
                const RecommendedPackDownloadMiniBar(),
              if (visibility.isEnabled(ModuleId.listening))
                const NowListeningMiniBar(),
            ],
          ),
        ),
      ],
    );
  }

  /// tab 内容的「模块根」登记表（多选模式 / 嵌套栈钻进去时不许横滑切模块）。
  final ModuleRootTracker _moduleRoot = ModuleRootTracker();

  /// 底栏长按拖选切完模块后借横滑的进场转场（同一段共享轴动画）。
  final HomeModuleSwipeController _moduleSwipe = HomeModuleSwipeController();

  /// 当前是否在手机底栏布局（[_buildMobileLayout] 每次构建时置位）。
  bool _inMobileLayout = false;

  /// 横滑切模块此刻是否启用：手机底栏布局，且当前 tab 在横滑序列里
  /// （[homeModuleSwipeArmed]，含设置，BUG-3351）。两套设计系统一致——Apple 也
  /// 要能跨分区、跨模块横滑，切模块时同样轻震（用户 2026-10-30）。
  bool _moduleSwipeEnabled() {
    if (!_inMobileLayout) return false;
    return homeModuleSwipeArmed(tabs: _activeTabs(), current: _visibleTab);
  }

  HomeTab? _moduleSwipeTarget({required bool fingerTowardStart}) =>
      homeModuleSwipeTarget(
        tabs: _activeTabs(),
        current: _visibleTab,
        reversed: appModel.prefsRepo.reverseNavigationBar,
        fingerTowardStart: fingerTowardStart,
        textDirection: Directionality.of(context),
      );

  Widget _buildMobileLayout() {
    _inMobileLayout = true;
    final List<HomeTab> tabs = _activeTabs();
    final bool reversed = appModel.prefsRepo.reverseNavigationBar;
    final List<AdaptiveNavItem> items = _navItems(tabs);
    final List<AdaptiveNavItem> displayItems = reversed
        ? items.reversed.toList()
        : items;
    final int visualIndex = homeVisualIndexForTab(
      tabs: tabs,
      tab: _visibleTab,
      reversed: reversed,
    );

    // Two traversal groups so D-pad / arrow Left/Right walks each region as one
    // closed block (whole bottom bar, or whole content) instead of escaping from
    // an edge tab up into a content focus target. Mirrors the desktop layout,
    // which already isolates the rail and content panes (TODO-713: 移动端底栏
    // 边缘 tab 按左/右焦点跑到上部).
    // 两套设计系统的底栏都悬浮在内容上（Apple：iOS 26 玻璃胶囊；MD3：2026-10-06
    // 用户「底部栏改为 m3e 悬浮的」，离边 12 的 surfaceContainer 胶囊），内容从
    // 它下面滚过——extendBody 把胶囊区域的高度并进 body 的 MediaQuery bottom padding，
    // body 的 SafeArea 不再吃掉它，列表（ListView / GridView 的默认 padding）
    // 自己把末尾垫到胶囊之上。
    // Apple（iOS 26）：「查词」是搜索类目的地，拆成胶囊右侧的独立圆形搜索钮
    // （`Tab(role: .search)`）；下滑时胶囊最小化成只剩当前项的小圆，内容压在
    // 胶囊下面时底部有一段 scroll edge 渐隐（状态都在 [_appleChrome]）。
    // MD3：同一项拆成悬浮胶囊右侧的大号 FAB（M3E floating toolbar + FAB）。
    final int? glassSearchIndex = tabs.contains(HomeTab.dictionaries)
        ? homeVisualIndexForTab(
            tabs: tabs,
            tab: HomeTab.dictionaries,
            reversed: reversed,
          )
        : null;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      extendBody: true,
      body: _GlassContentSurface(
        child: ShellStageTopBleed(
          top: MediaQuery.paddingOf(context).top,
          child: SafeArea(
            bottom: false,
            child: _withAppleScrollChrome(
              FocusTraversalGroup(child: _bodyWithMiniBar()),
            ),
          ),
        ),
      ),
      // The FocusTraversalGroup keeps the bottom-nav isolated as one closed
      // traversal block (TODO-713).
      bottomNavigationBar: ListenableBuilder(
        listenable: _appleChrome,
        builder: (BuildContext context, Widget? _) => FocusTraversalGroup(
          child: adaptiveBottomBar(
            context: context,
            currentIndex: visualIndex,
            onTap: (int index) {
              _selectTabFromNav(
                homeTabForVisualIndex(
                  tabs: tabs,
                  visualIndex: index,
                  reversed: reversed,
                ),
              );
            },
            items: displayItems,
            glassMinimized: _appleChrome.minimized,
            onGlassExpand: _appleChrome.expand,
            glassContentUnder: _appleChrome.contentUnderBottom,
            glassSearchIndex: glassSearchIndex,
            showLabels: appModel.prefsRepo.navBarLabelsVisible,
            barStyle: appModel.prefsRepo.navBarStyle,
            // 反转底栏方向：查词钮 / FAB 跟着翻到左侧，整条底栏镜像。
            searchLeading: reversed,
            // 按下横拖（或长按后拖）选中指示器到目标模块（MD3 悬浮底栏）：落地
            // 走同一个切 tab 入口，再播一次与横滑同款的进场转场，方向按底栏视觉序。
            onDragSelect: (int index) {
              final HomeTab tab = homeTabForVisualIndex(
                tabs: tabs,
                visualIndex: index,
                reversed: reversed,
              );
              if (tab == _visibleTab) return;
              final bool towardEnd = index > visualIndex;
              _selectTabFromNav(tab);
              _moduleSwipe.playEnter(
                fromScreenRight: Directionality.of(context) == TextDirection.ltr
                    ? towardEnd
                    : !towardEnd,
              );
            },
          ),
        ),
      ),
    );
  }

  /// 需要跨 tab 切换**保活**（State 不随切走而销毁）的顶层 tab：书架、视频与游戏。
  ///
  /// 书架与视频进入时会做**无持久缓存的远端加载**——`listRemoteBooks()` /
  /// `listRemoteVideos()` 每次都实打实打网络，远端封面（`RemoteCoverImage`）只走进程
  /// 内 `ImageCache`、无磁盘缓存。若页面 State 随切走被销毁，切回时 `initState` 重跑
  /// 就会把远端列表 + 封面全部重新联网拉一遍（用户报「每次进书架/视频都重新加载」）。
  /// 保活让 State 常驻 → 切回沿用已加载的列表/封面/滚动位置，秒回。
  ///
  /// 游戏页也必须保活：捕获工作台拥有文本订阅、音频源与轮询会话，切去查词或设置时
  /// 只能隐藏，不能因 dispose 停止正在进行的 Hook。
  ///
  /// 浏览页也保活：它的来源 / 发现页签每次挂载都要对全部来源联网拉一遍（热门 /
  /// 发现列表），切去别的 tab 再回来不该丢掉搜索词、结果与滚动再重拉；跨页跳转
  /// 改走 [BrowsePage.navigationRequest] 原地切页签。
  ///
  /// 首页 dashboard 也保活（2026-10 切 tab 卡顿）：不保活时每切回一次就整页
  /// dispose → 重挂载——整棵子树从零 inflate、`initState` 重跑整批统计聚合（全表
  /// study_segments / 媒体图组 / 书架列表，行物化与聚合都在 UI isolate）、错峰
  /// 进场动画整页重放、封面模糊垫底重新烘焙，就是用户说的「回到首页卡一下」。
  /// 保活后它自己的表级变更流照常刷新数据；隐藏期间到达的变更推迟到切回时再
  /// 重载（见 `_HomeDashboardPageState._reloadDeferredWhileHidden`）。
  ///
  /// 查词与复习也保活（BUG-4849）：不保活时每次切入整页从零 inflate + 全量
  /// 布局（实测首帧 16～27 ms），查词页还要每次冷建一个预热用的查词 WebView、切走
  /// 再销毁（切入后约 0.6 s 处 UI 线程被堵 30～40 ms）。两页原先靠「切入即重挂」
  /// 做的事改成显式的「切入时做」：[HomeDictionaryPage] 藏着时不消费待查词 / 聚焦
  /// 请求，变成可见的那一帧之后再消费（与挂载时消费同一条路，TODO-376）；
  /// [SrsDeckListPage] 切回时刷新已配对主机。
  ///
  /// 设置与网页**不保活**、按需重建：设置每次进入从根页开始（来源 tab 的返回出口
  /// 也按进入时算），网页页首帧本来就在一帧内。
  static const Set<HomeTab> _keepAliveTabs = <HomeTab>{
    HomeTab.home,
    HomeTab.books,
    HomeTab.manga,
    HomeTab.video,
    HomeTab.music,
    HomeTab.games,
    HomeTab.browse,
    HomeTab.dictionaries,
    HomeTab.srs,
  };

  /// 用户已实际打开过至少一次的保活 tab。惰性构建：没进过的视频/书架 tab 不预建，
  /// 避免 app 一启动就把没访问的 tab 的远端列表/封面预拉一遍。
  final Set<HomeTab> _visitedKeepAliveTabs = <HomeTab>{};

  /// 游戏 tab（texthooker 工作台）与查词 tab 共用的查词弹窗栈 + 根 Overlay 浮层宿主
  /// （拍板台 design-shared-lookup-webview）。两页都保活、都把浮层挂在根 Overlay，
  /// 原先各 seed 一个常驻隐藏的预热 WebView，两个 tab 都进过后后台挂着两个；它们不会
  /// 同时可见，也不走阅读器的光标路由，所以共用一个 controller 与一个热槽 WebView。
  /// 经 [SharedLookupPopupScope] 下发到正文；别的查词表面（阅读器 / 视频 / 复习卡……）
  /// 不读它，照旧各有各的。
  final SharedLookupPopupHost _sharedLookupPopupHost = SharedLookupPopupHost();

  /// 缓存视频页仓库实例，令 [HomeVideoPage] 的 `widget.repo` 跨 [buildBody] 重建保持
  /// 同一对象，避免每次 `setState` 都塞入新 repo 触发无谓 didUpdateWidget。
  VideoBookRepository? _videoRepo;
  VideoBookRepository get _videoRepository =>
      _videoRepo ??= VideoBookRepository(appModel.database);

  VideoDiscoveryController get _productionVideoDiscoveryController {
    final VideoSourceScrapeGlobalConfig config = videoDiscoveryScrapeConfig(
      appModelNoUpdate.prefsRepo,
      uiLocaleTag: appModelNoUpdate.appLocale.toLanguageTag(),
    );
    final String fingerprint = config.runtimeFingerprint;
    final VideoDiscoveryController? existing = _videoDiscoveryController;
    if (existing != null && _videoDiscoveryConfigFingerprint == fingerprint) {
      return existing;
    }
    _videoDiscoveryService?.close();
    final VideoDiscoveryService service = VideoDiscoveryService.production(
      config,
      discoveryAvailable:
          StoreRestrictedCapability.externalDiscovery.isAvailable,
    );
    final VideoDiscoveryController controller =
        _ProductionVideoDiscoveryController(service);
    _videoDiscoveryService = service;
    _videoDiscoveryController = controller;
    _videoDiscoveryConfigFingerprint = fingerprint;
    return controller;
  }

  /// 下载页当前是否可达（「功能模块 → 下载」开着）。指向下载页的入口一律先问这里：
  /// 页面不可达时入口就不该渲染，而不是渲染出来再在点击时静默失败。
  bool get _browseReachable => _activeTabs().contains(HomeTab.browse);

  VideoDiscoveryActions get _productionVideoDiscoveryActions {
    // 「查看下载」「管理订阅」两个端口本就是 nullable、消费端已按 null 不渲染
    // （video_discovery_page 的页头按钮、detail 页的订阅按钮），所以下载模块关掉时
    // 直接不接线即可 —— 不必在点击路径上再加一个「其实去不了」的特例分支。
    final bool browseReachable = _browseReachable;
    return VideoDiscoveryActions(
      loadDetails: _loadVideoDiscoveryDetails,
      // 动画 → TMDB 交叉索引后台就绪时，详情 / Hero 重取一次换成资料语言简介。
      detailsUpdates: _videoDiscoveryService?.detailsUpdates,
      watchStatus: _watchVideoDiscoveryStatus,
      onSearchResource: _openVideoDiscoveryResourceSearch,
      onSearchSubtitle: _openVideoDiscoverySubtitleSearch,
      // 订阅本身与下载 tab 无关（订阅在后台照常拉取），故不随下载模块门控。
      onSubscribe: _openVideoDiscoverySubscription,
      onPlay: _openLocalVideoDiscoveryWork,
      // 必须走 _popToBrowseTab：作品**详情页**永远是 pushed route，而
      // _openBrowseTab 只 setState 切 home 的 tab、不动导航栈 —— tab 在
      // 底下切了，用户还停在详情页上，看起来什么都没发生。
      // 内联在 home 里的发现页已在栈顶，popUntil(isFirst) 对它是 no-op。
      onOpenDownloads: browseReachable
          ? () => _popToBrowseTab(BrowseTab.downloads)
          : null,
      // 详情页的「任务」：落到下载任务并只看这部作品（同一可达性门）。
      onOpenWorkDownloads: browseReachable
          ? (VideoMediaReference reference) => _popToBrowseTab(
              BrowseTab.downloads,
              downloadsWorkFocus: videoDiscoveryDownloadTaskFocus(reference),
            )
          : null,
      onOpenSubscriptions: browseReachable
          ? _openVideoDiscoverySubscriptionsPanel
          : null,
      // 取消不经下载 tab，所以**不随** browseReachable 门控：下载模块被关掉的
      // 用户照样可能有一条在飞的任务需要停掉。
      onCancelDownloads: _cancelVideoDiscoveryDownloads,
      // 「AI 下视频」入口：仅平台合规不可用（iOS）时不接线、整颗按钮不渲染；
      // AI 未指派 / 下载 runtime 没起在点击时引导配置（见 _canAiAcquire）。
      onAiAcquire: _canAiAcquire && _aiAcquireModulesEnabled
          ? _openAiVideoAcquisition
          : null,
      // 发现页「今日放送」小模块：与完整放送日历页同一条取数路径。
      loadAiringCalendar: _loadAiringCalendarWeek,
      // 作品详情页「获取途径」四渠道（方法 tear-off：详情页按 != 判重建）。
      acquisitionChannels: _videoWorkAcquisitionBackends,
    );
  }

  /// 作品详情页「获取途径」的生产装配。合规门在这里决定传不传某个渠道：
  /// 在线源过 [OnlineSourceKind.anime.isAvailable]（onlineVideoSource + Mihon 宿主），
  /// BT 搜索过 [StoreRestrictedCapability.downloads]，关掉的渠道整组不出现。
  List<VideoAcquisitionChannelBackend> _videoWorkAcquisitionBackends(
    VideoDiscoveryItem item,
  ) {
    return <VideoAcquisitionChannelBackend>[
      LibraryAcquisitionBackend(
        find: (VideoMediaReference reference) =>
            _findLibraryAcquisitionHit(item),
      ),
      if (OnlineSourceKind.anime.isAvailable)
        OnlineSourceAcquisitionBackend(
          targets: () => mihonAnimeAcquisitionTargets(
            appModelNoUpdate.onlineSourcesHost.animeMihonManager,
          ),
          configure: (BuildContext context) =>
              Navigator.of(context, rootNavigator: true).push<void>(
                adaptivePageRoute<void>(
                  context: context,
                  builder: (_) => MihonExtensionsPage(
                    manager:
                        appModelNoUpdate.onlineSourcesHost.animeMihonManager,
                  ),
                ),
              ),
        ),
      if (StoreRestrictedCapability.downloads.isAvailable)
        TorrentAcquisitionBackend(
          registry: () => appModelNoUpdate.downloadCenter.videoResourceRegistry,
          openSearch: (BuildContext context) =>
              _openVideoDiscoveryResourceSearch(context, item),
          configure: openVideoResourceSiteSettings,
        ),
      MediaServerAcquisitionBackend(
        sessions: _mediaServerAcquisitionSessions,
        // 媒体服务器管理页，不是整个在线服务分类：后者随模块门控，关着时推上去
        // 当帧自 pop（BUG-5445）。
        configure: openMediaServerSettings,
      ),
    ];
  }

  /// 媒体库渠道：与详情页「已在库 / 播放」同一个解析 [_resolveLocalDiscoveryTarget]，
  /// 命中点开 = [_openLocalVideoDiscoveryWork]（与 hero 的「播放」同一条路径）。
  Future<VideoAcquisitionHit?> _findLibraryAcquisitionHit(
    VideoDiscoveryItem item,
  ) async {
    final _LocalDiscoveryTarget? target = await _resolveLocalDiscoveryTarget(
      item.reference,
    );
    if (target == null) return null;
    String title = target.work?.title ?? item.reference.title;
    final int? collectionId = target.collectionId;
    if (target.work == null && collectionId != null) {
      for (final MediaCollectionRow row
          in await appModelNoUpdate.database.getAllMediaCollections()) {
        if (row.id == collectionId) title = row.name;
      }
    }
    return VideoAcquisitionHit(
      id: target.work?.bookUid ?? 'collection-$collectionId',
      title: title,
      subtitle: t.video_discovery_in_library,
      open: (BuildContext context) =>
          _openLocalVideoDiscoveryWork(context, item),
    );
  }

  /// 媒体服务器渠道的会话：与视频页「媒体服务器」分区同一份服务器清单与播放出口。
  Future<List<MediaServerSession>> _mediaServerAcquisitionSessions() async {
    final List<MediaServerEntry> entries = await _loadMediaServerEntries();
    return <MediaServerSession>[
      for (final MediaServerEntry entry in entries)
        MediaServerSession(
          browser: entry.browser,
          library: entry.library,
          play: (BuildContext context, MediaServerPlayRequest request) =>
              pushMediaServerPlayer(context, request, repo: _videoRepository),
        ),
    ];
  }

  /// 放送日历取数端口（[VideoDiscoveryActions.loadAiringCalendar]）：读的是
  /// 调用时的 appModel，与日历页 `loadAiringCalendarWeek(_appModel, ...)` 同源。
  Future<AiringCalendarSnapshot> _loadAiringCalendarWeek(
    AiringCalendarRequest request,
  ) => loadAiringCalendarWeek(appModelNoUpdate, request);

  /// 取消本作品当前在飞的下载任务。
  ///
  /// 逐条调 [VideoDownloadPipelineService.cancelJob]：它对已完成的任务会拒绝，
  /// 这里不预判——状态流是异步的，读到的 activeJobIds 可能已经过期，让服务层
  /// 用真值裁决。任一条失败不影响其余（一条取消不了不该把其他几条也留下）。
  Future<void> _cancelVideoDiscoveryDownloads(List<String> jobIds) async {
    if (jobIds.isEmpty) return;
    final VideoDownloadPipelineService? pipeline =
        appModelNoUpdate.downloadCenter.videoDownloadPipelineService;
    if (pipeline == null) return;

    // 一颗按钮会停掉**该作品全部**在飞任务，而这个入口的动机场景恰恰是「A 下错
    // 了再下 B」—— 不确认就点等于把 A 和 B 一起干掉。条数摆出来让用户自己判断。
    final BuildContext dialogContext = context;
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
    if (cancelled == 0 && mounted) {
      _showVideoDiscoveryMessage(
        context,
        t.video_discovery_cancel_downloads_failed,
      );
    }
    // 不必手动戳刷新信号：cancelJob 落库后 watchVideoDownloadJobs() 会自己让
    // 状态流重新求值（见 _watchVideoDiscoveryStatus 的三条订阅）。
  }

  /// 「先回到 home 这一层路由，再切下载 tab 并定位子 tab」的唯一出口。
  ///
  /// 不能只 pop 一层。发现页是 Offstage 内联在 home 里的，所以「切到下载页订阅 tab」
  /// 的前提是先真正回到 home 这一层路由。旧写法把「回到 home」编码成「pop 一次」：
  /// home → 详情（深度 1）成立，而 home → 放送日历 → 详情（深度 2）只会退回日历页，
  /// 切的是被日历完全盖住的 tab —— 用户点「管理订阅」屏幕纹丝不动。用 popUntil
  /// 收口，与栈深无关。
  ///
  /// **顺序是硬约束**：下载 tab 可被「功能模块」隐藏，隐藏后 [_selectTab] 会拒绝切换。
  /// 若先 popUntil 再发现去不了，用户的详情页 / 放送日历会被弹掉、界面停在首页且毫无
  /// 提示 —— 比「什么都不做」更坏。所以可达性判定必须在动导航栈**之前**。
  /// 返回是否真的落地到了下载页，调用方据此给出可操作提示。
  bool _popToBrowseTab(
    BrowseTab tab, {
    BrowseDownloadsSection downloadsSection = BrowseDownloadsSection.tasks,
    DownloadTaskWorkFocus? downloadsWorkFocus,
  }) {
    if (!_browseReachable) return false;
    Navigator.of(context).popUntil((Route<Object?> route) => route.isFirst);
    if (!mounted) return false;
    _openBrowseTab(
      tab,
      downloadsSection: downloadsSection,
      downloadsWorkFocus: downloadsWorkFocus,
    );
    return true;
  }

  void _openVideoDiscoverySubscriptionsPanel() => _popToBrowseTab(
    BrowseTab.downloads,
    downloadsSection: BrowseDownloadsSection.subscriptions,
  );

  Future<VideoDiscoveryDetailData> _loadVideoDiscoveryDetails(
    VideoDiscoveryItem item,
  ) async {
    final VideoMetadataWork? work = await _videoDiscoveryService?.loadDetails(
      item,
    );
    if (work == null) return VideoDiscoveryDetailData(item: item);
    final String? romajiTitle =
        work.romajiTitle ?? item.metadataWork?.romajiTitle;
    final String? englishTitle =
        work.englishTitle ?? item.metadataWork?.englishTitle;
    final VideoDiscoveryItem detailedItem = VideoDiscoveryItem(
      // 列表条目（尤其 TMDB）只带原名；详情里的罗马音 / 英文名前置进别名，
      // 「搜索资源」的默认检索词才会优先它们（nyaa 发布名多用罗马音）。
      reference: item.reference.withLeadingAliases(<String?>[
        romajiTitle,
        englishTitle,
      ]),
      overview: work.plot ?? item.overview,
      posterUrl:
          _videoMetadataImageUrl(work, VideoMetadataImageKind.cover) ??
          item.posterUrl,
      backdropUrl:
          _videoMetadataImageUrl(work, VideoMetadataImageKind.backdrop) ??
          item.backdropUrl,
      score: work.rating ?? item.score,
      releaseDate: work.premiered ?? item.releaseDate,
      genres: work.genres.isEmpty ? item.genres : work.genres,
      metadataWork: work.copyWith(
        romajiTitle: romajiTitle,
        englishTitle: englishTitle,
      ),
      confirmedLookup: item.confirmedLookup,
    );
    final Map<String, VideoDiscoveryPerson> people =
        <String, VideoDiscoveryPerson>{};
    for (final VideoMetadataCredit credit in work.credits) {
      final VideoMetadataPerson person = credit.person;
      final String key = person.id?.trim().isNotEmpty == true
          ? person.id!
          : person.name;
      people.putIfAbsent(
        key,
        () => VideoDiscoveryPerson(
          name: person.name,
          role: credit.roleName ?? credit.job ?? credit.department,
          imageUrl: person.profileUrl,
        ),
      );
    }
    return VideoDiscoveryDetailData(
      item: detailedItem,
      facts: <VideoDiscoveryFact>[
        if (work.year != null)
          VideoDiscoveryFact(label: t.video_filter_year, value: '${work.year}'),
        if (work.episodeCount != null)
          VideoDiscoveryFact(
            label: t.video_scrape_episodes,
            value: '${work.episodeCount}',
          ),
        if (work.studios.isNotEmpty)
          VideoDiscoveryFact(
            label: t.video_work_studios,
            value: work.studios.join(' · '),
          ),
        if (work.countries.isNotEmpty)
          VideoDiscoveryFact(
            label: t.video_work_countries,
            value: formatVideoCountriesForDisplay(work.countries).join(' · '),
          ),
        if (work.contentRating?.trim().isNotEmpty == true)
          VideoDiscoveryFact(
            label: t.video_work_content_rating,
            value: work.contentRating!,
          ),
      ],
      people: people.values,
    );
  }

  /// 后端没配好时的统一出口：**直接弹配置引导**，而不是甩一句「请先配置下载
  /// 后端」让用户自己去翻设置。配完再点一次原入口即可继续。
  ///
  /// 返回「是否真配完了」：同一个出口还要接给资源搜索 / 订阅页失败态那颗
  /// 「开始配置」按钮（[VideoDownloadBackendSetupPrompt]），那边据此决定要不要
  /// 自动重试原提交——不给回执的话，用户配完还得自己再找一遍刚才那条 release。
  Future<bool> _promptDownloadBackendSetup(BuildContext context) =>
      promptDownloadBackendSetup(context: context, appModel: appModelNoUpdate);

  /// 受管视频来源清单；为空时**弹「添加视频来源」引导**，用户加完再读一次。
  ///
  /// 此前这一环用错了 i18n key：拿通用扫描根的 `media_source_no_sources`
  /// （「暂无来源」）去描述「缺下载落地文件夹」，既说不清缺什么也没处点，用户自然
  /// 猜成「没配下载后端」（下载页在 BUG-1706 已把原因拆开，这里漏改）。
  /// 返回空表 = 用户取消或加完仍为空，调用方直接返回。
  ///
  /// **重读仍为空必须给回一句提示**：本条路径上没有可停留的空态门（有空态门的页面
  /// 关掉对话框后会重算前置条件、空态门继续留在页面上说明缺什么），静默返回等于
  /// 整个流程无声消失——比修前那句 snackbar 还糟。`promptManagedVideoSourceSetup` 返回 true 只表示用户走进了来源对话框，
  /// 不表示真加成了。
  Future<List<MediaSourceRow>> _managedVideoDownloadSourcesOrPrompt(
    BuildContext context,
  ) async {
    final List<MediaSourceRow> sources = await appModelNoUpdate.downloadCenter
        .getManagedVideoDownloadSources();
    if (sources.isNotEmpty || !context.mounted) return sources;
    final bool added = await promptManagedVideoSourceSetup(context: context);
    if (!added) return const <MediaSourceRow>[];
    final List<MediaSourceRow> retried = await appModelNoUpdate.downloadCenter
        .getManagedVideoDownloadSources();
    if (retried.isEmpty && context.mounted) {
      _showVideoDiscoveryMessage(context, t.download_no_managed_video_source);
    }
    return retried;
  }

  /// 资源搜索 / 订阅页的别名补齐端口（BUG-2794）：发现卡片没有拉丁标题时，用
  /// 作品详情（按卡片已有的 MAL / AniList / TMDB 身份取，TMDB 的罗马字来自
  /// alternative_titles）把罗马字 / 英文名前置进别名。与详情页同一条
  /// [VideoDiscoveryService.loadDetails]，不另起 provider；失败返回原条目。
  Future<VideoDiscoveryItem> _videoDiscoveryItemWithSearchAliases(
    VideoDiscoveryItem item,
  ) async {
    final VideoMetadataWork? work = await _videoDiscoveryService?.loadDetails(
      item,
    );
    return item.withReference(item.reference.withWorkLatinTitles(work));
  }

  Future<void> _openVideoDiscoveryResourceSearch(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final VideoResourceRegistry? registry =
        appModelNoUpdate.downloadCenter.videoResourceRegistry;
    final VideoDownloadPipelineService? pipeline =
        appModelNoUpdate.downloadCenter.videoDownloadPipelineService;
    // 下载可以交给已配对 host（设计 §3.3，手机让电脑下）：先探一遍，有 host 时
    // 本地下载后端 / 落地源都不是硬前置——手机上常常两个都没有。
    final InterconnectDownloadClient downloadClient =
        InterconnectDownloadClient(
          repo: SyncRepository(appModelNoUpdate.database),
        );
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
        unawaited(_promptDownloadBackendSetup(context));
        return;
      }
      // 本机没有管线时「本机」这一档根本提交不了：不列本地落地源，下拉只剩 host。
      final List<MediaSourceRow> sources = pipeline == null
          ? const <MediaSourceRow>[]
          : remoteTargets.isEmpty
          ? await _managedVideoDownloadSourcesOrPrompt(context)
          : await appModelNoUpdate.downloadCenter
                .getManagedVideoDownloadSources();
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
            defaultSourceId:
                appModelNoUpdate.prefsRepo.videoDownloadTargetSourceId,
            // 后端 runtime 的可用性延后到提交时才判（见上），所以「后端没配好」这条
            // 失败必然发生在页面里。页面自己拿不到 AppModel，把配置引导按端口注入，
            // 失败态那句话才有一颗能真正解决它的按钮。
            onConfigureBackend: _promptDownloadBackendSetup,
            resolveAliases: _videoDiscoveryItemWithSearchAliases,
            remoteTargets: remoteTargets,
            defaultRemoteTargetUrl:
                appModelNoUpdate.prefsRepo.downloadExecutionHostUrl,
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
              final VideoDownloadBackendTarget target = await appModelNoUpdate
                  .downloadCenter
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

  Future<void> _openVideoDiscoverySubscription(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final List<VideoDownloadSubscriptionRow> existing =
        await _matchingVideoDiscoverySubscriptions(item.reference);
    if (!context.mounted) return;
    if (existing.any((VideoDownloadSubscriptionRow row) => row.enabled)) {
      // 已订阅 → 唯一有意义的动作是「去管理」，落在下载页订阅 tab。
      // 下载模块关掉时 onOpenSubscriptions 端口不接线，订阅按钮会退化成本回调，
      // 于是这条分支仍可达；[_popToBrowseTab] 先判可达再动导航栈，去不了就只
      // 给一句可操作提示，绝不把用户的详情页弹掉后无声消失。
      if (!_popToBrowseTab(
        BrowseTab.downloads,
        downloadsSection: BrowseDownloadsSection.subscriptions,
      )) {
        _showVideoDiscoveryMessage(context, t.module_downloads_hidden_hint);
      }
      return;
    }
    final VideoResourceRegistry? registry =
        appModelNoUpdate.downloadCenter.videoResourceRegistry;
    // 订阅可以交给已配对 host 跑（host 自己搜、自己下）：先探一遍，有 host 时
    // 本地下载后端/落地源都不是硬前置。
    final InterconnectSubscriptionClient remoteClient =
        InterconnectSubscriptionClient(
          repo: SyncRepository(appModelNoUpdate.database),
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
          appModelNoUpdate.downloadCenter.videoDownloadPipelineService !=
              null &&
          appModelNoUpdate.downloadCenter.videoDownloadSubscriptionService !=
              null;
      // 同资源搜索：只在远端是唯一出路时说出远端为什么用不了。
      final String? reason = interconnectRemoteOnlyFailureNotice(
        outcomes,
        localRunnable: localRunnable,
      );
      if (reason != null) FushiToast.show(msg: reason);
      if (registry == null || (!localRunnable && remoteTargets.isEmpty)) {
        unawaited(_promptDownloadBackendSetup(context));
        return;
      }
      final List<MediaSourceRow> sources = remoteTargets.isEmpty
          ? await _managedVideoDownloadSourcesOrPrompt(context)
          : await appModelNoUpdate.downloadCenter
                .getManagedVideoDownloadSources();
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
            defaultSourceId:
                appModelNoUpdate.prefsRepo.videoDownloadTargetSourceId,
            // 同资源搜索页：后端没配好这条失败落在页面里，配置引导按端口注入。
            onConfigureBackend: _promptDownloadBackendSetup,
            resolveAliases: _videoDiscoveryItemWithSearchAliases,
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
              final VideoDownloadBackendTarget target = await appModelNoUpdate
                  .downloadCenter
                  .currentVideoDownloadBackendTarget();
              await createLocalVideoDownloadSubscription(
                database: appModelNoUpdate.database,
                // 身份仍取发现条目；页面补齐的罗马字 / 英文别名（BUG-2794）并进来，
                // 订阅快照与默认检索词才不会退回只有原名的状态。
                reference: item.reference.withLeadingAliases(
                  selection.download.media.aliases,
                ),
                coverUrl: item.posterUrl,
                selection: selection,
                target: target,
                checkNow: () async => appModelNoUpdate
                    .downloadCenter
                    .videoDownloadSubscriptionService
                    ?.checkNow(),
              );
            },
          ),
        ),
      );
    } finally {
      remoteClient.close();
    }
  }

  /// 「AI 下视频」入口渲染的门：只看本平台允许与否（iOS 合规）。判据只问
  /// [StoreRestrictedCapability]，不写 `Platform.isIOS`。
  ///
  /// **AI 未指派、下载 runtime 没起都不藏入口**：此前两者任一不满足整颗按钮不渲染，
  /// 而新装用户两者恰恰都不满足——入口对他们永远不存在，也没有任何线索提示「要先
  /// 去 AI 设置指派」（用户 2026-09-26 反馈 Windows / Mac 都找不到）。缺什么改由
  /// [_openAiVideoAcquisition] 在点击时直接弹对应的配置引导。
  bool get _canAiAcquire =>
      StoreRestrictedCapability.downloads.isAvailable &&
      StoreRestrictedCapability.externalDiscovery.isAvailable;

  /// 「AI 下视频」入口的模块门：用户在「功能模块」里关掉的东西，入口不能再把它
  /// 带出来。
  ///
  /// - AI 模块（`ModuleId.ai`）关了 = 用户不要 AI，「设置 › AI」也随之隐藏。入口
  ///   一旦出现，点击就会经 [_pushAiSettings] 推出这个被关掉的页面
  ///   （这条路径直接推详情页，不经设置主页的可见性过滤），所以按唯一判据 [isAiModuleEnabled]
  ///   收起。
  /// - 下载模块关了：这个功能的产物就是下载任务，与设置里「AI 下视频」段
  ///   （`settings_schema_ai.dart`）同一个门。
  bool get _aiAcquireModulesEnabled =>
      isAiModuleEnabled(appModel.moduleVisibility) &&
      appModel.moduleVisibility.isEnabled(ModuleId.browse);

  /// 打开「AI 下视频」对话页：组装全部端口后交给 [VideoAcquisitionService]。
  ///
  /// 前置按顺序逐个引导，配完即继续：AI 提供商未指派 → 推 AI 设置页；后端 runtime
  /// 没起 → 配置引导；没有受管视频来源 → 补来源引导。页面本身不挂 Riverpod，所有
  /// 能力按闭包注入，AI 提供商每次调用时现解析。
  Future<void> _openAiVideoAcquisition([String? initialQuery]) async {
    final BuildContext context = this.context;
    // 「下载执行设备」指向已配对的电脑时，整场对话交给那台电脑：用它的 AI 指派、
    // 资源搜索与下载管线（手机这边既不需要 AI 提供商也不需要下载后端）。点名的设备
    // 连不上 / 不支持时如实报，不悄悄退回本机——与四个下载入口同一口径。
    final DownloadExecutionResolution execution =
        await resolveDownloadExecution(appModelNoUpdate);
    // 远端分支只用到 host 的地址（整场对话交给那台电脑），探测用的 client 立即释放。
    if (execution is DownloadExecutionRemote) execution.release();
    if (!context.mounted) return;
    switch (execution) {
      case final DownloadExecutionUnreachable unreachable:
        if (unreachable.failure == InterconnectHostFailure.unreachable) {
          showInterconnectUnreachableNotice(
            context,
            downloadExecutionUnreachableMessage(unreachable),
            services: ref.read(interconnectNetworkCheckServicesProvider),
            hostUrl: unreachable.url,
          );
          return;
        }
        _showVideoDiscoveryMessage(
          context,
          downloadExecutionUnreachableMessage(unreachable),
        );
        return;
      case DownloadExecutionRemote(:final HostDownloadTarget target):
        await _openRemoteAiVideoAcquisition(
          context,
          target.baseUrl,
          initialQuery,
        );
        return;
      case DownloadExecutionLocal():
        break;
    }
    if (!context.mounted) return;
    if (resolveVideoAcquireAiProvider(appModelNoUpdate.prefsRepo) == null) {
      _showVideoDiscoveryMessage(context, t.ai_assist_no_provider);
      await _pushAiSettings(context);
      if (!context.mounted ||
          resolveVideoAcquireAiProvider(appModelNoUpdate.prefsRepo) == null) {
        return;
      }
    }
    final VideoResourceRegistry? registry =
        appModelNoUpdate.downloadCenter.videoResourceRegistry;
    final VideoDownloadPipelineService? pipeline =
        appModelNoUpdate.downloadCenter.videoDownloadPipelineService;
    if (registry == null || pipeline == null) {
      unawaited(_promptDownloadBackendSetup(context));
      return;
    }
    final List<MediaSourceRow> sources =
        await _managedVideoDownloadSourcesOrPrompt(context);
    if (!context.mounted || sources.isEmpty) return;
    final VideoAcquisitionService service = createAppVideoAcquisitionService(
      host: appModelNoUpdate,
      searchWorks: _productionVideoDiscoveryController.load,
      discoveryService: _videoDiscoveryService,
      registry: registry,
      pipeline: pipeline,
      sources: sources,
      locale: appModelNoUpdate.appLocale.toLanguageTag(),
    );
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AiVideoAcquisitionPage(
            service: service,
            initialQuery: initialQuery,
            onConfigureBackend: _promptDownloadBackendSetup,
          ),
        ),
      );
    } finally {
      service.dispose();
    }
  }

  /// 电脑代办：在「下载执行设备」那台 host 上开一场 AI 下视频会话，手机只渲染。
  /// host 开不了时按它给的短码说清楚缺什么（那台设备上没指派 AI / 下载没配好 /
  /// 版本太老），而不是笼统的「失败」。
  Future<void> _openRemoteAiVideoAcquisition(
    BuildContext context,
    String hostUrl,
    String? initialQuery,
  ) async {
    final InterconnectAssistantClient client = InterconnectAssistantClient(
      repo: SyncRepository(appModelNoUpdate.database),
    );
    final InterconnectCapabilityOutcome<HostAssistantTarget> outcome =
        await client.probeUrlOutcome(hostUrl);
    if (!context.mounted) {
      client.dispose();
      return;
    }
    // 每个 case 的后续工作都在 case 里做完，不把推迟赋值的 final 带出 switch：
    // Dart 3.14.0 对「switch 里赋值、之后被闭包捕获的推迟 final」AOT 编译崩溃
    // （dart-lang/sdk#64917，release 才暴露；修复 dart-lang/sdk@7848cfe821d）。
    // 升到含该修复的 Flutter 补丁版后可不再受此约束（守卫
    // test/build/aot_deferred_final_switch_capture_guard_test.dart 可删）。
    switch (outcome) {
      case InterconnectCapabilityAvailable<HostAssistantTarget>(
        :final HostAssistantTarget target,
      ):
        await _openRemoteAiVideoAcquisitionOn(
          context,
          client,
          target,
          initialQuery,
        );
      case InterconnectCapabilityUnavailable<HostAssistantTarget>(
        :final InterconnectHostFailure failure,
        :final String label,
        :final int? statusCode,
        :final InterconnectHostRef host,
      ):
        client.dispose();
        if (failure == InterconnectHostFailure.unreachable) {
          // 连不上：带「检测网络」直达检测页并定位到这台设备。
          if (context.mounted) {
            showInterconnectUnreachableNotice(
              context,
              t.download_execution_host_unreachable,
              services: ref.read(interconnectNetworkCheckServicesProvider),
              hostUrl: host.anchorUrl,
            );
          }
          return;
        }
        // 凭据 / 证书 / 配对 / 版本这类用户能动手解决的，说出具体原因。
        _showVideoDiscoveryMessage(
          context,
          interconnectHostFailureLine(
            failure,
            device: label,
            statusCode: statusCode,
          ),
        );
    }
  }

  /// host 探测可用后：确认它支持 AI 下视频、开会话、推页面。[client] 归本方法。
  Future<void> _openRemoteAiVideoAcquisitionOn(
    BuildContext context,
    InterconnectAssistantClient client,
    HostAssistantTarget target,
    String? initialQuery,
  ) async {
    if (!target.supports(kHostAssistantFeatureVideoAcquire)) {
      client.dispose();
      _showRemoteAiAcquisitionBlocked(
        context,
        target,
        target.reason ?? kHostAssistantReasonUnsupported,
      );
      return;
    }
    final RemoteVideoAcquisitionSession session;
    try {
      session = await RemoteVideoAcquisitionSession.open(
        client: client,
        target: target,
        locale: appModelNoUpdate.appLocale.toLanguageTag(),
      );
    } on HostAssistantException catch (error) {
      // 会话没开成：client 仍归这里。
      client.dispose();
      if (!context.mounted) return;
      if (error.code == 'http_409') {
        _showRemoteAiAcquisitionBlocked(
          context,
          target,
          error.detail ?? kHostAssistantReasonNotReady,
        );
      } else {
        _showVideoDiscoveryMessage(
          context,
          t.download_execution_host_unreachable,
        );
      }
      return;
    } on Exception {
      client.dispose();
      if (context.mounted) {
        _showVideoDiscoveryMessage(
          context,
          t.download_execution_host_unreachable,
        );
      }
      return;
    }
    if (!context.mounted) {
      session.dispose();
      return;
    }
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AiVideoAcquisitionPage(
            service: session,
            initialQuery: initialQuery,
            executorLabel: target.label,
          ),
        ),
      );
    } finally {
      session.dispose();
    }
  }

  /// host 开不了会话：按短码说清楚缺什么。
  void _showRemoteAiAcquisitionBlocked(
    BuildContext context,
    HostAssistantTarget target,
    String reason,
  ) {
    _showVideoDiscoveryMessage(context, switch (reason) {
      kHostAssistantReasonNoProvider => t.ai_video_acquire_remote_no_provider(
        device: target.label,
      ),
      kHostAssistantReasonNotReady => t.ai_video_acquire_remote_not_ready(
        device: target.label,
      ),
      _ => t.ai_video_acquire_remote_unsupported(device: target.label),
    });
  }

  Future<void> _openVideoDiscoverySubtitleSearch(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final registry = appModelNoUpdate.downloadCenter.videoSubtitleRegistry;
    if (registry == null) {
      _showVideoDiscoveryMessage(context, t.video_discovery_load_failed);
      return;
    }
    final VideoDownloadPipelineService? pipeline =
        appModelNoUpdate.downloadCenter.videoDownloadPipelineService;
    final List<VideoDownloadJobRow> attachableJobs =
        (await appModelNoUpdate.database
                .getVideoDownloadJobsByMetadataIdentities(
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
            appModel: appModelNoUpdate,
            allowedExtensions: videoDiscoveryPickerExtensions,
          ),
          pickDirectory: (BuildContext pickerContext) => pickRealDirectoryPath(
            context: pickerContext,
            appModel: appModelNoUpdate,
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
                  _showVideoDiscoveryMessage(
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
                  _notifyVideoLibraryChanged();
                  return;
                }
                if (!context.mounted) return;
                _showVideoDiscoveryMessage(
                  context,
                  subtitleAttachMessage(result, title: book.title),
                );
              },
        ),
      ),
    );
  }

  /// 推一页独立的「设置 › AI」（提供商 + 功能指派），返回即回到原入口。
  Future<void> _pushAiSettings(BuildContext context) =>
      pushAiSettingsPage(context);

  void _showVideoDiscoveryMessage(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(message)));
  }

  /// 外部（小组件深链）要求切浏览页签：取走请求并走与应用内端口同一个出口
  /// [_popToBrowseTab]，而不是裸 [_openBrowseTab]。
  ///
  /// [externalBrowseRequest] 是全局 notifier，任何非页面代码都能写；可达性门控与
  /// 「先回到 home 这一层路由」必须在落地点（这里）判，不能指望每个写入方各自做过。
  /// 浏览模块关着（「功能模块」隐藏 / iOS 商店合规下 [ModuleId.browse] 不存在）时
  /// 裸 [_openBrowseTab] 会被 [_selectTab] 静默吞掉；有 pushed route 盖着时只在
  /// 底下换 tab，用户看不见。小组件那条路径 `runWidgetLink` 已先判模块、退回根路由
  /// 才写请求，所以这里的门是纵深防御、popUntil 对它是 no-op；去不了就丢弃，与
  /// `runWidgetLink`「目标模块已关：什么都不做」同口径。
  void _onExternalBrowseRequest() {
    final BrowseNavigationRequest? request = externalBrowseRequest.value;
    if (request == null) return;
    externalBrowseRequest.value = null;
    if (!mounted) return;
    _popToBrowseTab(
      request.tab,
      downloadsSection: request.downloadsSection,
      downloadsWorkFocus: request.downloadsWorkFocus,
    );
  }

  void _openBrowseTab(
    BrowseTab tab, {
    BrowseDownloadsSection downloadsSection = BrowseDownloadsSection.tasks,
    DownloadTaskWorkFocus? downloadsWorkFocus,
  }) {
    // 浏览页是保活 tab：跳转是一条送给已挂载页面的请求（它原地切页签），不再换
    // key 整页重建——那会丢掉来源 / 发现 / 下载各页签的搜索词、结果与滚动。
    setState(() {
      _browseRequest = BrowseNavigationRequest(
        tab,
        downloadsSection: downloadsSection,
        downloadsWorkFocus: downloadsWorkFocus,
      );
    });
    _selectTab(HomeTab.browse);
    // 用后即清：请求随本帧送达一次；之后的无关重建传 null，不会把用户已切走的
    // 页签拽回来，模块开关重建出的新浏览页也不会落在这次过期的页签上。
    WidgetsBinding.instance.addPostFrameCallback((_) => _browseRequest = null);
  }

  Stream<VideoDiscoveryAcquisitionState> _watchVideoDiscoveryStatus(
    VideoMediaReference reference,
  ) {
    late final StreamController<VideoDiscoveryAcquisitionState> controller;
    final List<StreamSubscription<Object?>> subscriptions =
        <StreamSubscription<Object?>>[];
    bool reading = false;
    bool pending = false;

    Future<void> emit() async {
      if (reading) {
        pending = true;
        return;
      }
      reading = true;
      do {
        pending = false;
        final VideoDiscoveryAcquisitionState state =
            await _readVideoDiscoveryStatus(reference);
        if (!controller.isClosed) controller.add(state);
      } while (pending && !controller.isClosed);
      reading = false;
    }

    void onLibraryRefresh() => unawaited(emit());
    controller = StreamController<VideoDiscoveryAcquisitionState>(
      onListen: () {
        subscriptions.add(
          appModelNoUpdate.database.watchVideoDownloadJobs().listen(
            (_) => unawaited(emit()),
          ),
        );
        subscriptions.add(
          appModelNoUpdate.database.watchVideoDownloadSubscriptions().listen(
            (_) => unawaited(emit()),
          ),
        );
        // 库里多了 / 少了视频（任意入库路径）才重算；断点等列更新不影响获取状态。
        // 读缓存加载失败由它自己记日志、下次写入再试，这里只收变化。
        subscriptions.add(
          VideoLibraryProjection.of(appModelNoUpdate.database)
              .changes(differs: videoBookMembershipDiffers)
              .listen((_) => unawaited(emit())),
        );
        _videoLibraryRefreshSignal.addListener(onLibraryRefresh);
        unawaited(emit());
      },
      onCancel: () async {
        _videoLibraryRefreshSignal.removeListener(onLibraryRefresh);
        for (final StreamSubscription<Object?> subscription in subscriptions) {
          await subscription.cancel();
        }
      },
    );
    return controller.stream;
  }

  Future<VideoDiscoveryAcquisitionState> _readVideoDiscoveryStatus(
    VideoMediaReference reference,
  ) async {
    final List<VideoDownloadJobRow> jobs =
        (await appModelNoUpdate.database
                .getVideoDownloadJobsByMetadataIdentities(
                  videoDiscoveryIdentityKeys(reference),
                ))
            .where(
              (VideoDownloadJobRow row) => _discoveryIdentityMatches(
                reference,
                row.metadataProvider,
                row.externalId,
              ),
            )
            .toList(growable: false);
    final List<VideoDownloadSubscriptionRow> subscriptions =
        await _matchingVideoDiscoverySubscriptions(reference);
    final _LocalDiscoveryTarget? local = await _resolveLocalDiscoveryTarget(
      reference,
    );
    // 「在飞」是**任意一条** active，不是排序后第一条 active。同一部作品可以并存
    // 多条下载（换源重下时旧的还在跑），而排序是 priority DESC, createdAt DESC
    // —— 新提交的那条一旦完成，仍在跑的旧任务就会被判成「不忙」，取消入口跟着
    // 消失、进度也不再显示。
    final List<VideoDownloadJobRow> activeJobs = jobs
        .where(
          (VideoDownloadJobRow row) =>
              row.lifecycle == VideoDownloadJobLifecycle.active,
        )
        .toList(growable: false);
    // 状态文案优先讲还在跑的那条；都跑完了才退回排序首条（完成 / 失败 / 已取消）。
    final VideoDownloadJobRow? job = activeJobs.firstOrNull ?? jobs.firstOrNull;
    final bool busy = activeJobs.isNotEmpty;
    final bool subscribed = subscriptions.any(
      (VideoDownloadSubscriptionRow row) => row.enabled,
    );
    return VideoDiscoveryAcquisitionState(
      statusLabel: _videoDiscoveryStatusLabel(
        job: job,
        subscribed: subscribed,
        inLibrary: local != null,
      ),
      isSubscribed: subscribed,
      isInLibrary: local != null,
      isBusy: busy,
      activeJobIds: <String>[
        for (final VideoDownloadJobRow row in activeJobs) row.jobId,
      ],
    );
  }

  String? _videoDiscoveryStatusLabel({
    required VideoDownloadJobRow? job,
    required bool subscribed,
    required bool inLibrary,
  }) {
    if (job != null) {
      if (job.lifecycle == VideoDownloadJobLifecycle.needsAttention ||
          job.lifecycle == VideoDownloadJobLifecycle.failed) {
        return '${t.download_task_status_error} · '
            '${_videoDownloadStageLabel(job.stage)}';
      }
      if (job.lifecycle == VideoDownloadJobLifecycle.cancelled) {
        return t.download_status_cancelled;
      }
      if (job.lifecycle == VideoDownloadJobLifecycle.active) {
        return _videoDownloadStageLabel(job.stage);
      }
      if (job.lifecycle == VideoDownloadJobLifecycle.completed && !inLibrary) {
        return t.download_task_status_completed;
      }
    }
    if (inLibrary) return t.video_discovery_in_library;
    if (subscribed) return t.download_airing_calendar_subscribed;
    return null;
  }

  String _videoDownloadStageLabel(String stage) => switch (stage) {
    VideoDownloadJobStage.enqueue => t.download_status_queued,
    VideoDownloadJobStage.download => t.download_task_status_downloading,
    VideoDownloadJobStage.organize => t.download_task_status_moving,
    VideoDownloadJobStage.subtitle => t.video_loading_subtitle,
    VideoDownloadJobStage.import => t.import_step_persisting,
    VideoDownloadJobStage.scrape => t.video_source_scrape_phase_applying,
    _ => t.video_discovery_pipeline_idle,
  };

  Future<List<VideoDownloadSubscriptionRow>>
  _matchingVideoDiscoverySubscriptions(VideoMediaReference reference) =>
      matchingVideoDiscoverySubscriptions(appModelNoUpdate.database, reference);

  bool _discoveryIdentityMatches(
    VideoMediaReference reference,
    String? provider,
    String? externalId,
  ) => videoDiscoveryIdentityMatches(reference, provider, externalId);

  /// 「这条发现条目在本地对应什么」的**单一**解析。
  ///
  /// 在库判据与播放入口必须共用它。此前是两套真相源：日历徽章读
  /// `media_collections.anilistId`，详情页的 isInLibrary / 播放读
  /// `video_metadata_works` + provider identities。而早年番剧下载的自动入库（已删的
  /// 旧 JSON 计划系统）只写前者、从不写 metadata work —— 于是用户下好的番
  /// 在日历上标着「在库」，点进去却没有播放按钮，从日历完全打不开自己下好的番。
  ///
  /// 回落只按 anilistId 走：那正是番剧下载入库唯一写入的身份列，也是日历徽章用的同
  /// 一列，两边由构造保证一致。
  Future<_LocalDiscoveryTarget?> _resolveLocalDiscoveryTarget(
    VideoMediaReference reference,
  ) async {
    final VideoMetadataWorkRow? work = await _findLocalVideoDiscoveryWork(
      reference,
    );
    if (work != null) {
      return _LocalDiscoveryTarget(work: work, collectionId: work.collectionId);
    }
    final int? anilistId = reference.anilistId;
    if (anilistId == null) return null;
    final List<MediaCollectionRow> collections = await appModelNoUpdate.database
        .getAllMediaCollections();
    for (final MediaCollectionRow row in collections) {
      if (row.anilistId == anilistId) {
        return _LocalDiscoveryTarget(work: null, collectionId: row.id);
      }
    }
    return null;
  }

  Future<VideoMetadataWorkRow?> _findLocalVideoDiscoveryWork(
    VideoMediaReference reference,
  ) async {
    final FushiDatabase db = appModelNoUpdate.database;
    final List<VideoMetadataWorkRow> works = <VideoMetadataWorkRow>[
      for (final VideoMetadataWorkRow work
          in await db.getAllVideoMetadataWorks())
        if (work.mediaType == reference.mediaKind.name) work,
    ];
    final Map<int, List<VideoMetadataProviderIdentityRow>> identities = await db
        .getVideoMetadataIdentitiesOfWorks(<int>[
          for (final VideoMetadataWorkRow work in works) work.id,
        ]);
    for (final VideoMetadataWorkRow work in works) {
      if ((identities[work.id] ?? const <VideoMetadataProviderIdentityRow>[])
          .any(
            (VideoMetadataProviderIdentityRow identity) =>
                _discoveryIdentityMatches(
                  reference,
                  identity.provider,
                  identity.externalId,
                ),
          )) {
        return work;
      }
    }
    return null;
  }

  Future<void> _openLocalVideoDiscoveryWork(
    BuildContext context,
    VideoDiscoveryItem item,
  ) async {
    final _LocalDiscoveryTarget? target = await _resolveLocalDiscoveryTarget(
      item.reference,
    );
    if (target == null || !context.mounted) return;
    final String? bookUid = target.work?.bookUid;
    if (bookUid != null) {
      final VideoBookRow? book = await appModelNoUpdate.database
          .getVideoBookByBookUid(bookUid);
      if (book == null || !context.mounted) return;
      await openLocalVideoBook(
        context: context,
        repo: _videoRepository,
        bookUid: book.bookUid,
      );
      return;
    }
    final int? collectionId = target.collectionId;
    if (collectionId == null) return;
    final List<VideoBookRow> members = await appModelNoUpdate.database
        .getCollectionVideoBooks(collectionId);
    if (members.isEmpty || !context.mounted) return;
    final int index = continueMemberIndex(
      members
          .map(
            (VideoBookRow book) => CollectionMemberProgress(
              positionMs: book.lastPositionMs,
              completed: book.completedAt != null,
              lastPlayedAt: book.lastPlayedAt,
              // BUG-3491：片长用来分辨「已打勾的集正在重看」。
              durationMs: book.durationMs,
            ),
          )
          .toList(growable: false),
    );
    await openLocalVideoBook(
      context: context,
      repo: _videoRepository,
      bookUid: members[index].bookUid,
      playlistCollectionId: collectionId,
    );
  }

  void _notifyVideoLibraryChanged() {
    _videoLibraryRefreshSignal.value++;
  }

  /// 来源页改动了视频库（扫描 / 「仅此一次」导入 / 移除来源）。
  ///
  /// 「仅此一次」导入扫完删掉临时来源行、移除来源，都会让视频的 `sourceId` 归 NULL
  /// 落进无来源刮削范围，但条目集合不变，视频页按条目集合变化发起的补刮等不到这一
  /// 刻（扫描期间那一轮还对着临时行，计划器不为临时行立项）。这里补发一轮：补刮
  /// 本身幂等、受总闸与退避记账约束（拍板台 gtpgyff3l7-oneshot-scrape）。
  void _onVideoSourcesChangedLibrary() {
    _notifyVideoLibraryChanged();
    unawaited(_videoLibraryScrapeSweep.sweepRound());
  }

  VideoSourceScrapeTaskController get _videoSourceScrapeController =>
      _videoScrapeRuntime.controller;

  VideoLibraryScrapeSweep get _videoLibraryScrapeSweep =>
      _videoScrapeRuntime.sweep;

  /// 外壳只画「后台任务」浮钮（忙 / 有待确认两态），视频页角标读同两个量；
  /// 进度本身由任务面板自己监听。controller 每条进度都会通知（哈希期间每 MiB
  /// 一条），外壳若照单全收就是整棵保活 tab 树跟着重建——刮削期间卡顿的主因。
  /// 所以只在这两态翻转时 setState。
  (bool, bool)? _videoScrapeShellState;

  /// 补刮控制器每条通知都 +1，给「后台任务」进度环当 [Listenable]（控制器是
  /// 引擎侧的 EngineChangeNotifier，不是 Flutter Listenable）。
  final ValueNotifier<int> _scrapeTaskTick = ValueNotifier<int>(0);

  /// 同步类任务在不在跑；外壳只在这一位翻转时重建（进度本身由入口自己听）。
  bool _syncTasksActive = hasActiveSyncTasks();

  /// 有没有跑完但带失败、用户还没看过的同步：入口按钮据此常驻到用户打开明细。
  bool _syncFailuresUnseen = hasUnseenSyncFailures();

  void _onSyncTasksChanged() {
    final bool active = hasActiveSyncTasks();
    final bool unseen = hasUnseenSyncFailures();
    if (!mounted ||
        (active == _syncTasksActive && unseen == _syncFailuresUnseen)) {
      return;
    }
    setState(() {
      _syncTasksActive = active;
      _syncFailuresUnseen = unseen;
    });
  }

  /// app 级互联下载管理器（从已配对设备拉书 / 有声书 / 视频）：它的在跑任务也进
  /// 「后台任务」入口，离开库页同样看得到下载走到哪一步。
  late final InterconnectDownloadManager _interconnectDownloads = ref.read(
    interconnectDownloadManagerProvider,
  );

  /// 互联下载在不在跑；与 [_syncTasksActive] 同理，外壳只在这一位翻转时重建
  /// （下载进度一秒多次通知，进度本身由入口自己听）。
  late bool _interconnectDownloadsActive = hasRunningInterconnectDownloads(
    _interconnectDownloads,
  );

  void _onInterconnectDownloadsChanged() {
    final bool next = hasRunningInterconnectDownloads(_interconnectDownloads);
    if (!mounted || next == _interconnectDownloadsActive) return;
    setState(() => _interconnectDownloadsActive = next);
  }

  /// 「后台任务」入口与明细弹层听的全部数据源。
  late final Listenable _backgroundTasksListenable = Listenable.merge(
    <Listenable>[
      syncBackgroundTasksListenable,
      _scrapeTaskTick,
      _interconnectDownloads,
    ],
  );

  /// 有没有任何后台任务在跑（决定入口显隐）。
  bool get _hasBackgroundTasks =>
      _syncTasksActive ||
      _syncFailuresUnseen ||
      _interconnectDownloadsActive ||
      (_videoScrapeRuntime.currentController?.isBusy ?? false);

  /// 此刻的后台任务：同步类（常规 / 复习）+ 互联下载 + 视频源补刮。
  List<BackgroundTask> _backgroundTasks() {
    final VideoSourceScrapeTaskController? controller =
        _videoScrapeRuntime.currentController;
    return <BackgroundTask>[
      ...syncBackgroundTasks(),
      ...interconnectDownloadBackgroundTasks(
        _interconnectDownloads,
        onOpen: () => unawaited(openInterconnectDownloadTasksPage(context)),
      ),
      if (controller != null && controller.isBusy)
        _scrapeBackgroundTask(controller),
    ];
  }

  BackgroundTask _scrapeBackgroundTask(
    VideoSourceScrapeTaskController controller,
  ) {
    final VideoSourceScrapeProgress progress = controller.progress;
    final String phase = controller.isRunning
        ? videoSourceScrapePhaseLabel(progress.phase)
        : t.video_source_scrape_phase_scanning;
    final int total = progress.total;
    return BackgroundTask(
      id: 'video-scrape',
      icon: controller.pendingConfirmation == null
          ? FushiIcons.manageSearch
          : FushiIcons.pending,
      line: controller.isRunning && total > 0
          ? t.video_source_scrape_progress(
              phase: phase,
              current: progress.current,
              total: total,
            )
          : phase,
      fraction: controller.isRunning && total > 0
          ? (progress.current / total).clamp(0.0, 1.0)
          : null,
      onOpen: () => unawaited(_openVideoSourceScrapeTasks()),
      openLabel: t.video_library_scrape_pending_banner_action,
    );
  }

  /// 打开后台任务明细；关上后把看过的失败轮次移出任务表（入口按钮的红点随之消失，
  /// 只剩失败时按钮也一起收起）。
  Future<void> _openBackgroundTasks() async {
    await showBackgroundTasksSheet(
      context: context,
      listenable: _backgroundTasksListenable,
      tasks: _backgroundTasks,
    );
    acknowledgeFinishedSyncTasks();
  }

  void _onVideoSourceScrapeTaskChanged() {
    final VideoSourceScrapeTaskController? controller =
        _videoScrapeRuntime.currentController;
    if (!mounted || controller == null) return;
    // 进度环只重建自己（听这一拍），外壳仍只在两态翻转时重建。
    _scrapeTaskTick.value++;
    final (bool, bool) next = (
      controller.isBusy,
      controller.pendingConfirmation != null,
    );
    if (next == _videoScrapeShellState) return;
    _videoScrapeShellState = next;
    setState(() {});
  }

  Future<void> _openVideoSourceScrapeTasks() async {
    if (!mounted || _videoSourceScrapePanelOpen) return;
    _videoSourceScrapePanelOpen = true;
    try {
      await showVideoSourceScrapeTaskPanel(
        context: context,
        controller: _videoSourceScrapeController,
        loadRuns: () => appModel.database.getVideoSourceScrapeRuns(limit: 20),
        loadSource: (int sourceId) =>
            appModel.database.getMediaSourceById(sourceId),
        loadPendingWorks: () =>
            _videoLibraryScrapeSweep.pendingWorksWithReasons(),
        loadIgnoredWorks: () => _videoLibraryScrapeSweep.ignoredWorks(),
        onSetWorkIgnored:
            (VideoPendingScrapeWork entry, {required bool ignored}) async {
              await _videoLibraryScrapeSweep.setWorksIgnored(<String>[
                entry.work.stableKey,
              ], ignored: ignored);
              _videoPendingScrapeChangedSignal.value++;
            },
        showAiIdentify: isAiModuleEnabled(appModel.moduleVisibility),
        onRetry: (VideoSourceScrapeRunRow run) async {
          final int? sourceId = run.sourceId;
          if (sourceId == null) return;
          final SourceLibraryRow? source = await appModel.database
              .getMediaSourceById(sourceId);
          if (source == null) return;
          await _scrapeVideoSource(source);
        },
      );
    } finally {
      _videoSourceScrapePanelOpen = false;
    }
  }

  Future<SourceScrapeReport> _observeVideoSourceScrape(
    Future<SourceScrapeReport> task,
  ) => _videoScrapeRuntime.observe(task);

  /// 手动刮削发起前同步判定刮削门（拍板台 design-nmv-fyi-tail ②）：挡回时只出一条
  /// 「为什么没开始」的提示并返回 true，不再先报「已在后台开始」、过后又报「正在清理
  /// 再试」两条前后矛盾的 Toast。判定与随后的发起之间不能有 await（见
  /// [VideoSourceScrapeTaskController.startBlocker]）。
  bool _videoScrapeStartBlocked() {
    final Object? blocker = _videoSourceScrapeController.startBlocker();
    if (blocker == null) return false;
    FushiToast.show(
      msg: videoScrapeStartBlockedText(blocker),
      severity: ToastSeverity.warning,
    );
    return true;
  }

  Future<void> _scrapeVideoSource(SourceLibraryRow source) async {
    // 先判一次：挡回时不必让用户先过一遍覆盖确认框。
    if (_videoScrapeStartBlocked()) return;
    final ({bool proceed, bool grant}) overwrite =
        await _confirmProtectedSidecarOverwrite(<SourceLibraryRow>[source]);
    if (!mounted || !overwrite.proceed) return;
    // 确认框期间门可能变了：紧贴发起再判一次，两者之间没有 await。
    if (_videoScrapeStartBlocked()) return;
    final VideoSourceScrapeTaskController controller =
        _videoSourceScrapeController;
    unawaited(
      _observeVideoSourceScrape(
        controller.scrapeSource(
          source,
          interactive: true,
          allowProtectedOverwrite: overwrite.grant,
        ),
      ),
    );
    if (!mounted) return;
    FushiToast.show(msg: t.video_source_scrape_background_started);
    unawaited(_openVideoSourceScrapeTasks());
  }

  Future<void> _scrapeAllVideosFromSources() async {
    // 本机视频来源 + 无来源本机视频（「仅此一次」导入、手动导入的视频，拍板台
    // gtpgyff3l7-oneshot-scrape）：两类走同一条刮削链。
    final List<SourceLibraryRow> localSources = await localVideoScrapeScopes(
      appModel.database,
    );
    final bool nothingToScrape =
        localSources.every(isSourcelessVideoScrapeScope) &&
        (await VideoSourceWorkPlanner(
          appModel.database,
        ).plan(sourcelessLocalVideoScrapeScope)).isEmpty;
    if (!mounted) return;
    if (nothingToScrape) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.media_source_no_sources)));
      return;
    }
    if (_videoScrapeStartBlocked()) return;
    final ({bool proceed, bool grant}) overwrite =
        await _confirmProtectedSidecarOverwrite(localSources);
    if (!mounted || !overwrite.proceed) return;
    if (_videoScrapeStartBlocked()) return;
    final VideoSourceScrapeTaskController controller =
        _videoSourceScrapeController;
    unawaited(
      _observeVideoSourceScrape(
        controller.scrapeAllSources(
          localSources,
          interactive: true,
          allowProtectedOverwrite: overwrite.grant,
        ),
      ),
    );
    if (!mounted) return;
    FushiToast.show(msg: t.video_source_scrape_background_started);
    unawaited(_openVideoSourceScrapeTasks());
  }

  Future<void> _clearAllVideoScrapeRecords() async {
    await showClearAllVideoScrapeRecordsAction(
      context: context,
      database: appModel.database,
    );
  }

  Future<({bool proceed, bool grant})> _confirmProtectedSidecarOverwrite(
    Iterable<SourceLibraryRow> sources,
  ) async {
    bool requested = false;
    for (final SourceLibraryRow source in sources) {
      final VideoSourceScrapeSettingRow? settings = await appModel.database
          .getVideoSourceScrapeSettings(source.id);
      if (settings?.allowExternalOverwrite == true &&
          (settings?.nfoPolicy == 'overwrite' ||
              settings?.imagePolicy == 'overwrite')) {
        requested = true;
        break;
      }
    }
    if (!requested) return (proceed: true, grant: false);
    if (!mounted) return (proceed: false, grant: false);
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(t.video_source_scrape_external_overwrite_confirm_title),
        content: Text(t.video_source_scrape_external_overwrite_confirm_body),
        actions: <Widget>[
          adaptiveDialogAction(
            context: dialogContext,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t.dialog_cancel),
          ),
          adaptiveDialogAction(
            context: dialogContext,
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(t.dialog_replace),
          ),
        ],
      ),
    );
    return (proceed: confirmed == true, grant: confirmed == true);
  }

  /// 自动扫描的候选：开着开关、所属模块开着；库处于「已迁移只读」时一个都不扫。
  Future<List<SourceLibraryRow>> _loadAutoScanSources() async {
    if (appModelNoUpdate.storageReadonly.isReadonly) {
      return const <SourceLibraryRow>[];
    }
    final ModuleVisibility visibility = appModelNoUpdate.moduleVisibility;
    return autoScanEligibleSources(
      await appModelNoUpdate.database.getAutoScanMediaSources(),
      readonly: appModelNoUpdate.storageReadonly.isReadonly,
      isModuleEnabled: visibility.isEnabled,
    );
  }

  /// BUG-5570：书库内容成片缺失时可重扫的来源：内容拷进受管库的种类
  /// （[SourceContentMode.copiedIntoLibrary]，书 / 漫画；扫描会对照原件重建）。原地引用
  /// 源文件的种类不在受管书库里，不在此列。库处于「已迁移只读」时一个都不扫。
  Future<List<SourceLibraryRow>> _loadLibraryRescanSources() async {
    if (appModelNoUpdate.storageReadonly.isReadonly) {
      return const <SourceLibraryRow>[];
    }
    final ModuleVisibility visibility = appModelNoUpdate.moduleVisibility;
    return <SourceLibraryRow>[
      for (final SourceLibraryRow source
          in await appModelNoUpdate.database.getAllMediaSources())
        if (SourceLibraryKind.tryParse(source.mediaKind)
            case final SourceLibraryKind kind
            when kind.contentMode == SourceContentMode.copiedIntoLibrary)
          if (sourceKindUiOf(kind) case final SourceKindUi ui
              when visibility.isEnabled(ui.module))
            source,
    ];
  }

  /// 「书库里有些文件不见了」提示选「重新扫描来源」：逐个走自动扫描同一个入口
  /// （[_runAutoSourceScan]，与来源页「重新扫描」收尾一致、与其它扫描共用每来源锁），串行。
  Future<void> _rescanLibrarySources() async {
    for (final SourceLibraryRow source in await _loadLibraryRescanSources()) {
      if (!mounted) return;
      await _runAutoSourceScan(source);
    }
  }

  /// 自动扫描一个来源，收尾与来源页「重新扫描」一致；分支（视频门被占延后、只在新增
  /// 了视频时串联「扫描后自动刮削」）见 [runAutoSourceScan]。
  Future<SourceAutoScanOutcome> _runAutoSourceScan(SourceLibraryRow source) {
    final SourceLibraryScanner scanner = SourceLibraryScanner(
      appModelNoUpdate.database,
      transcribeAudiobook:
          sourceKindUiOfDbValue(source.mediaKind)?.bookAudiobooks == true
          ? appModelNoUpdate.folderImportTranscribePort
          : null,
    );
    return runAutoSourceScan(
      source,
      scan: () => scanner.scan(source),
      tryRunVideoScan: _videoSourceScrapeController.tryRunSourceScan,
      onVideoScanCreated: (SourceScanSummary summary) async {
        final SourceLibraryRow updated =
            await appModelNoUpdate.database.getMediaSourceById(source.id) ??
            source;
        await _onVideoSourceScanCompleted(updated, summary);
      },
      onVideoScanNoNew: () {
        if (mounted) _notifyVideoLibraryChanged();
      },
    );
  }

  Future<void> _onVideoSourceScanCompleted(
    SourceLibraryRow source,
    SourceScanSummary summary,
  ) async {
    _notifyVideoLibraryChanged();
    if (!summary.succeeded) return;
    final VideoSourceScrapeSettingRow? settings = await appModel.database
        .getVideoSourceScrapeSettings(source.id);
    if (!mounted ||
        settings?.enabled == false ||
        settings?.autoAfterScan != true ||
        _videoSourceScrapeController.isRunning) {
      return;
    }
    _observeVideoSourceScrape(
      _videoSourceScrapeController.scrapeSource(source),
    );
  }

  Widget buildBody() {
    final HomeTab visible = _visibleTab;
    if (_keepAliveTabs.contains(visible)) {
      _visitedKeepAliveTabs.add(visible);
    }
    // 模块被关掉 → 把它的保活子树**真正移出树**，让 State/Timer/流订阅走正常
    // dispose。此前这里只看 `_keepAliveTabs ∩ _visitedKeepAliveTabs`、从不剪枝：
    // 本次会话访问过视频页再去设置里关掉视频，那一页仍挂在树上，只是被 Offstage
    // 藏了、TickerMode 停帧——监听与定时器照跑，要重启 app 才消失。这与「关掉的
    // 模块不该还在后台跑」直接矛盾。
    //
    // 代价（有意接受）：正在 hook 一局 galgame 时关掉「游戏」模块，游戏页会被
    // dispose、当前 hook 会话随之中断。这是用户显式关模块的直接后果，不是切 tab
    // 的副作用——`_keepAliveTabs` 本身没动，切导航仍然不 dispose 任何页
    // （守卫 test/pages/home_tab_keepalive_guard_test.dart 钉的就是那一条）。
    final List<HomeTab> active = _activeTabs();
    _visitedKeepAliveTabs.removeWhere((HomeTab t) => !active.contains(t));
    _hiddenTabContent.removeWhere(
      (HomeTab t, Widget _) => !_visitedKeepAliveTabs.contains(t),
    );
    return SharedLookupPopupScope(
      host: _sharedLookupPopupHost,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 保活 tab：一旦访问过就常驻树中，仅用 Offstage 隐藏未选中者（State 不销毁）。
          // 隐藏时同步关掉 TickerMode，令其 AnimationController 停走、不与可见 tab 抢帧。
          for (final HomeTab tab in _keepAliveTabs)
            if (_visitedKeepAliveTabs.contains(tab))
              Offstage(
                key: ValueKey<HomeTab>(tab),
                offstage: visible != tab,
                child: TickerMode(
                  enabled: visible == tab,
                  child: DropSurfaceScope(
                    // Offstage 只关 Flutter 的 hitTest，不影响 desktop_drop——它按
                    // 全局广播 + 各自 paintBounds 判定，而隐藏的保活 tab 仍以全屏
                    // 约束布局，于是**每个访问过的 tab 都会收到同一次拖放**。判据与
                    // 上面 offstage 用的是同一个 `_visibleTab`，保证「看得见的那个」
                    // 与「接拖放的那个」永远是同一个。
                    isActive: () => _visibleTab == tab,
                    // 隐藏 tab 不参与焦点遍历与系统返回（HBK-AUDIT-017）；库页壳里的
                    // 视图可见性与它取与，外层 tab 藏起时里面的「当前」视图也不拦
                    // 返回、不持焦点。「切 tab 同时聚焦搜索框」只发生在查词 tab
                    // （_selectTabFromNav）：它藏着时不消费聚焦请求，等这一层按新的
                    // 可见性重建之后（后帧）再消费，焦点才不会被 ExcludeFocus 吞掉。
                    child: SectionVisibilityScope(
                      visible: visible == tab,
                      // 藏起的保活 tab 在 rail 展开 / 收起过渡中钉宽、不逐帧重排；
                      // 可见那一页照常重排（BUG-3447）。
                      child: NavRailSyncedContent(
                        hidden: visible != tab,
                        child: _keepAliveTabContent(
                          tab,
                          visible: visible == tab,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          // 非保活 tab：仅在选中时构建、切走即销毁，保留其 initState 挂载语义。
          if (!_keepAliveTabs.contains(visible))
            KeyedSubtree(
              key: ValueKey<HomeTab>(visible),
              child: _buildTabContent(visible),
            ),
          // 「后台任务」入口：同步 / 复习同步 / 补刮 / 互联下载共用一颗 FAB，外圈
          // 一项任务一段进度弧（替代此前各库页顶部的两行同步横幅，2026-11-03）。
          // 首页也挂：头像只管账户（拍板台 design-avatar-combo-placement，
          // 2026-11-23），不再在头像外圈承载同步状态。
          // 外壳的栏已承载入口时不画（[_HomeShellSkin.bodyTasksFab]）。
          if (_hasBackgroundTasks)
            ..._HomeShellSkin.of(context).bodyTasksFab(
              titleRowShown: _shellBarTitleFor(_visibleTab) != null,
              build: _buildBackgroundTasksFab,
            ),
        ],
      ),
    );
  }

  /// 「后台任务」入口的 FAB 形态（外壳的栏没承载时）。
  ///
  /// 按钮本体一律是设计系统的 [FushiFab]（MD3 走 M3E 尺寸档与按压形变，Apple
  /// 走强调色玻璃圆钮）。M3 Expressive 已废弃 Small FAB，[FushiFabSize] 没有
  /// 小号档，所以手机上叠放的这颗也是标准 FAB。
  ///
  /// - MD3 手机：悬浮底栏右侧那颗「查词」FAB 正上方再叠一颗，中线与底栏 FAB
  ///   对齐；底栏反转时跟着 FAB 翻到起始侧。body 是 `extendBody`，MediaQuery
  ///   底部 padding 已含底栏高度，所以从它往上留一段间距即可。
  /// - 其余（桌面、Apple 无标题行的 tab）：右下 FAB。
  Widget _buildBackgroundTasksFab() {
    final _HomeShellSkin skin = _HomeShellSkin.of(context);
    final Widget fab = ListenableBuilder(
      listenable: _backgroundTasksListenable,
      builder: (BuildContext context, _) {
        final List<BackgroundTask> tasks = _backgroundTasks();
        // 进度环贴着按钮内沿画：边长取 [FushiFab] 在当前设计系统下的实际边长
        // 再各让 5dp（MD3 56 → 46；Apple 移动 50 → 40、桌面 44 → 34）。
        final ({double size, double iconSize}) ring = skin.backgroundTasksRing(
          context,
        );
        return FushiFab(
          key: const ValueKey<String>('video-source-background-task-panel'),
          // 首页还有底栏的「查词」FAB：不参与路由 Hero，免得同一路由里两颗
          // FAB 共用默认 heroTag。
          heroTag: null,
          tooltip: _backgroundTasksTooltipText(tasks),
          onPressed: () => unawaited(_openBackgroundTasks()),
          icon: BackgroundTasksGlyph(
            tasks: tasks,
            size: ring.size,
            iconSize: ring.iconSize,
          ),
        );
      },
    );
    // 音乐悬浮条（[MusicFloatingBarHost]）整宽贴在底部 padding 之上、画在正文
    // 上面：有音乐在播时经 [MusicBarReserve] 把条高并进底部 padding 再定位，
    // 入口不会被条盖住。Align 只命中按钮本身，其余区域照常点到下面的内容。
    return Positioned.fill(
      child: MusicBarReserve(
        child: Builder(
          builder: (BuildContext context) => skin.placeTasksFab(
            context,
            fab: fab,
            mobileLayout: _inMobileLayout,
            navReversed: appModel.prefsRepo.reverseNavigationBar,
            navLabelsVisible: appModel.prefsRepo.navBarLabelsVisible,
          ),
        ),
      ),
    );
  }

  /// 视频页「媒体服务器」分区的服务器清单：每台已登录的服务器（Jellyfin 家族 /
  /// Plex）经 [MediaServerConfig.buildBrowser] 出一个浏览器（`client is
  /// MediaServerBrowser`），这里不按类型分支。每次进分区重取——设置页登入 / 登出
  /// 立即反映，不缓存 client 实例。
  Future<List<MediaServerEntry>> _loadMediaServerEntries() async {
    final SyncRepository syncRepo = SyncRepository(appModelNoUpdate.database);
    final List<MediaServerConfig> configs = await syncRepo.getMediaServers();
    final MediaServerVideoLibrary library = MediaServerVideoLibrary(
      database: appModelNoUpdate.database,
    );
    return <MediaServerEntry>[
      for (final MediaServerConfig config in configs)
        MediaServerEntry(
          browser: config.buildBrowser(),
          accountName: config.accountName,
          routeUrls: config.routeUrls,
          onSwitchRoute: (String url) => _switchMediaServerRoute(config, url),
          library: library,
        ),
    ];
  }

  /// 视频页服务器卡片上的「切换线路」：写回配置并失效这台的远端清单缓存槽
  /// （槽里的封面 / 流 URL 烤着旧线路的 host）。与设置页 `_switchRoute` 同口径；
  /// 身份锚（[MediaServerConfig.sourceId]）不变，历史 / 封面磁盘缓存照常。
  Future<void> _switchMediaServerRoute(
    MediaServerConfig config,
    String url,
  ) async {
    final SyncRepository syncRepo = SyncRepository(appModelNoUpdate.database);
    await syncRepo.upsertMediaServer(config.withActiveRoute(url));
    ref.read(remoteLibraryCacheProvider).invalidateSource(config.sourceId);
  }

  /// 隐藏中的保活 tab 上一次构建出的内容 widget（2026-10 切 tab 卡顿）。
  ///
  /// [_buildTabContent] 每次都 new 出页面 widget（视频外壳、首页 dashboard 带着
  /// 闭包与非 const 参数），而 Flutter 只在**同一个** widget 实例时跳过子树重建。
  /// 于是每切一次 tab、乃至 HomePage 任何一次 setState，**所有访问过的**保活页
  /// ——包括被 Offstage 藏起来、根本看不见的那几页——都要把整页 build 一遍：视频
  /// 首页那一遍是全库过滤 + 四条横滚行重算 + 卡片逐个 update，正好压在切 tab 的
  /// 那一帧上。
  ///
  /// 现在隐藏的 tab 冻结在它被藏起时构建的那份 widget 上：变成隐藏的那一帧照常
  /// 重建一次（`systemBackActive` 等可见性相关参数要落到 false），之后原样复用、
  /// 整棵子树跳过 build；重新可见时再按最新状态重建。页面自己的数据监听（表级
  /// 变更流、Riverpod watch、ChangeNotifier）不受影响，照常驱动它们自己的 setState。
  final Map<HomeTab, Widget> _hiddenTabContent = <HomeTab, Widget>{};

  Widget _keepAliveTabContent(HomeTab tab, {required bool visible}) {
    if (visible) {
      _hiddenTabContent.remove(tab);
      return _buildTabContent(tab);
    }
    return _hiddenTabContent[tab] ??= _buildTabContent(tab);
  }

  Widget _buildTabContent(HomeTab tab) {
    final Widget content = switch (tab) {
      HomeTab.home => HomeDashboardPage(videoRepo: _videoRepository),
      HomeTab.video => VideoLibraryShell(
        repository: _videoRepository,
        libraryRefreshSignal: _videoLibraryRefreshSignal,
        scrapeTaskController: _videoSourceScrapeController,
        onScrapeAll: _scrapeAllVideosFromSources,
        onClearAllScrapeRecords: _clearAllVideoScrapeRecords,
        onScrapeSource: _scrapeVideoSource,
        onVideoScanCompleted: _onVideoSourceScanCompleted,
        onOpenScrapeTasks: () => unawaited(_openVideoSourceScrapeTasks()),
        onLibraryChanged: _onVideoSourcesChangedLibrary,
        // 补刮的触发点收口在视频页：首次进入 / 切回 / 库里多出条目时各调一次
        // （BUG-2199）。旧实现把它挂在 HomePage 的进 tab 时机上并以进程为幂等
        // 键，于是本次会话下载入库的作品永远赶不上那唯一一轮。
        loadPendingScrapeWorks: () =>
            _videoLibraryScrapeSweep.sweepAndListPending(),
        // 刮削结果落库只读重算，绝不发起补刮（BUG-3072）。
        refreshPendingScrapeWorks: () =>
            _videoLibraryScrapeSweep.refreshPendingAfterScrapeResults(),
        pendingScrapeChangedSignal: _videoPendingScrapeChangedSignal,
        mediaServerServersLoader: _loadMediaServerEntries,
        // 视频库「发现」分区与浏览页签共用同一个生产端口（同一实例）。
        discoveryController: _productionVideoDiscoveryController,
        discoveryActions: _productionVideoDiscoveryActions,
        systemBackActive: _visibleTab == HomeTab.video,
      ),
      HomeTab.browse => BrowsePage(
        navigationRequest: _browseRequest,
        videoDiscoveryController: _productionVideoDiscoveryController,
        videoDiscoveryActions: _productionVideoDiscoveryActions,
      ),
      HomeTab.dictionaries => HomeDictionaryPage(focusSignal: _dictFocusSignal),
      // 非 Windows 的 games 模块是串流接收端：远端主机游戏库 + 远程启动串流；
      // Windows 仍是本机 galgame 库。形态判据只在 [GamesModuleForm.on]。两种
      // 形态都是库页壳（浮动工具栏 / 页头大字），页面名由外壳下发、壳自己画。
      HomeTab.games =>
        appModelNoUpdate.gamesModuleForm == GamesModuleForm.streamClient
            // 非 Windows 桌面另挂外部 texthooker 台词视图（没有 hook，只看 WS 来的
            // 台词）；手机 / 平板只有串流库。
            ? GameStreamClientPage(
                offersTexthooker:
                    appModelNoUpdate.gamesOffersExternalTexthooker,
                streamBuilder: (BuildContext context, Widget navigation) =>
                    GameStreamLibraryPage(
                      services: _gameStreamLibraryServices,
                      navigation: navigation,
                    ),
              )
            : const HomeGamePage(),
      HomeTab.web => const WebHubPage(),
      HomeTab.srs => const SrsDeckListPage(),
      HomeTab.settings =>
        // 设置 tab 走侧栏/底栏切回，不显示页头返回箭头；但仍需 PopScope 拦截系统
        // 返回键（否则冒泡到顶层 PopScope = 退出 app，见 BUG-236）。
        _buildSettingsTabContent(),
      HomeTab.books => const HomeReaderPage(),
      HomeTab.manga => const MangaLibraryPage(),
      HomeTab.music => const MusicLibraryPage(),
    };
    return _appleSidebarTopInsetFor(
      tab,
      child: FushiFloatingChromeInset(
        top: _shellTitleInsetFor(tab),
        child: FushiShellTitleScope(
          title: _shellTitleFor(tab),
          actionsSlot: _shellActions,
          child: _HomeShellSkin.of(context).inlineTitleScope(
            tab,
            compact: _shellWindowCompact(),
            child: PrimaryScrollController(
              controller: _tabScrollControllers.putIfAbsent(
                tab,
                ScrollController.new,
              ),
              automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
              child: content,
            ),
          ),
        ),
      ),
    );
  }

  /// Apple 宽窗侧栏外壳（[AppleSidebarTopBleed]）的内容区从窗口上沿铺起、窗口
  /// 按钮行以 MediaQuery 顶部 padding 交下来：外壳为 [tab] 画了大标题条的，条
  /// 已经让过（条在 [_withAppleScrollChrome] 里排在按钮行下面），内容不再让；
  /// 没有标题条的 tab 由这里整体让开（与以前外壳在外面让开同一版面），只有设置
  /// tab 自己处理——它的二级侧栏底 / 详情底一直画到窗口顶，内容排在让位下面。
  /// 结构恒定（Padding + MediaQuery），切 tab / 切外壳形态不重挂页面。
  Widget _appleSidebarTopInsetFor(HomeTab tab, {required Widget child}) {
    return Builder(
      builder: (BuildContext context) {
        final MediaQueryData media = MediaQuery.of(context);
        final bool bleed =
            AppleSidebarTopBleed.activeOf(context) && tab != HomeTab.settings;
        final bool hasBar = _shellBarTitleFor(tab) != null;
        final double top = media.padding.top;
        return Padding(
          padding: EdgeInsets.only(top: bleed && !hasBar ? top : 0),
          child: MediaQuery(
            data: bleed
                ? media.copyWith(
                    padding: media.padding.copyWith(top: 0),
                    viewPadding: media.viewPadding.copyWith(top: 0),
                  )
                : media,
            child: child,
          ),
        );
      },
    );
  }

  /// 设置 tab 的内容外壳：底栏 / rail 常驻、可直接切回，不画返回箭头；系统返回
  /// 手势由 [HomeSettingsTabContent] 内的 PopScope 拦截。
  Widget _buildSettingsTabContent() {
    return HomeSettingsTabContent(
      onReturnToPreviousTab: () => _selectTab(_previousVisibleTab),
    );
  }
}

/// 设置 tab 的内容外壳：用 [PopScope] 拦截系统返回键（Android 硬件返回 / 手势返回），
/// 消费后切回来源 tab（[onReturnToPreviousTab]）而不是让事件冒泡到 home 顶层
/// [PopScope] 退出 app（BUG-236）。注意：同 route 多个 PopScope 的回调会被**全部
/// 遍历**、popDisposition 按 OR 聚合（任一 canPop:false 即不真正 pop），没有「内层先收
/// 到」的顺序保证；故顶层同步 PopScope 在设置 tab 上也会触发，需按当前 tab 自我收窄
/// （见 [shouldWarnOnExit]，TODO-698）。非设置 tab 不构造此 widget，仍走顶层 PopScope
/// 的正常退出/同步告警逻辑。
///
/// 设置内容默认是 [FushiSettingsContent]；[child] 仅供 widget 测试注入轻量占位以独立
/// 验证 PopScope 拦截行为（生产路径始终用默认值）。
/// 玻璃设计系统下首页内容区的实色底。系统窗口材质（Windows 11 Mica / macOS
/// vibrancy）生效时外壳 scaffold 是半透明的（见 [_HomePageState.build] 的
/// Theme 包装）——Apple 26 只让导航层（侧栏 / 标签栏）透出背后，内容层永远
/// 是实色分组底，所以这里给内容区垫回 `colorScheme.surface`。
///
/// 结构恒定：MD3 / 无窗口材质时也挂着，只是透明色（不画任何像素、不接命中）。
///
/// 路由层背景层在画用户背景图片时（[FushiPageBackdrop.activeOf]）不垫：那时脚手架
/// 底色被背景层换成透明，这里若照「半透明 = 窗口材质」垫实色，就把图片整片盖住
/// （Apple 下选了背景图首页仍是白底）。图片本身已盖住窗口材质。
class _GlassContentSurface extends StatelessWidget {
  const _GlassContentSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Color fill = _HomeShellSkin.of(context).contentSurfaceFill(
      Theme.of(context),
      backdropActive: FushiPageBackdrop.activeOf(context),
    );
    // 底色画在不参与命中测试的背景槽里：ColoredBox 自身是 opaque 命中，直接
    // 包住内容会改变 MD3 下空白区的点击穿透。
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(child: ColoredBox(color: fill)),
        ),
        child,
      ],
    );
  }
}

/// 底部迷你条的避让：子树有内容（高度 > 0）时在其下方垫出当前 MediaQuery 的
/// bottom padding（玻璃移动布局里 = 悬浮标签栏占的高度），空闲收成零高时整块
/// 也是零高——普通 Padding / SafeArea 不管子组件多高都会垫，会让内容永远
/// 够不到胶囊底下。
class _FloatingBarInset extends StatelessWidget {
  const _FloatingBarInset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return _BottomInsetWhenVisible(
      inset: MediaQuery.paddingOf(context).bottom,
      child: child,
    );
  }
}

class _BottomInsetWhenVisible extends SingleChildRenderObjectWidget {
  const _BottomInsetWhenVisible({required this.inset, super.child});

  final double inset;

  @override
  _RenderBottomInsetWhenVisible createRenderObject(BuildContext context) =>
      _RenderBottomInsetWhenVisible(inset);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBottomInsetWhenVisible renderObject,
  ) {
    renderObject.inset = inset;
  }
}

class _RenderBottomInsetWhenVisible extends RenderShiftedBox {
  _RenderBottomInsetWhenVisible(this._inset) : super(null);

  double _inset;

  set inset(double value) {
    if (value == _inset) return;
    _inset = value;
    markNeedsLayout();
  }

  Size _sizeFor(Size childSize, BoxConstraints constraints) {
    final double extra = childSize.height > 0 ? _inset : 0;
    return constraints.constrain(
      Size(childSize.width, childSize.height + extra),
    );
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? box = child;
    if (box == null) return constraints.smallest;
    return _sizeFor(box.getDryLayout(constraints), constraints);
  }

  @override
  void performLayout() {
    final RenderBox? box = child;
    if (box == null) {
      size = constraints.smallest;
      return;
    }
    box.layout(constraints, parentUsesSize: true);
    (box.parentData! as BoxParentData).offset = Offset.zero;
    size = _sizeFor(box.size, constraints);
  }
}

class HomeSettingsTabContent extends StatelessWidget {
  const HomeSettingsTabContent({
    super.key,
    required this.onReturnToPreviousTab,
    this.child,
  });

  /// 系统返回键被拦截后调用：切回进入设置前的来源 tab。
  final VoidCallback onReturnToPreviousTab;

  /// 设置内容；为空时回落到默认的 [FushiSettingsContent]。
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        onReturnToPreviousTab();
      },
      child: child ?? const FushiSettingsContent(),
    );
  }
}

/// 首页顶层的「同步进行中」退出拦截：同步在跑时把系统返回拦下来，问用户要不要
/// 丢下同步退出。
///
/// 同 route 上**所有** [PopScope] 的回调都会被遍历（didPop=false）——只要任何一个
/// 内层 PopScope 拦了返回（设置 tab 切回来源 tab、查词页有查询时清查询、弹窗栈
/// 逐层关），这里的回调也会被调用，与同步是否在跑**无关**。所以回调里必须再判一次
/// [syncing] 的**当前值**（BUG-3305）：原实现只按设置 tab 收窄、没判 syncing，查词页
/// 有查询时侧滑返回 → 查词页 PopScope 拦下清查询 → 这里照样弹「同步进行中」，
/// 哪怕同步全关。判据收口在纯函数 [shouldWarnOnExit]。
class HomeSyncExitScope extends StatelessWidget {
  const HomeSyncExitScope({
    required this.isSettingsTab,
    required this.child,
    this.syncing,
    super.key,
  });

  /// 回调触发那一刻是否在设置 tab（读实时值，不是 build 时的快照）。
  final bool Function() isSettingsTab;
  final Widget child;

  /// 在飞同步标志；生产恒为全局 [syncInProgress]，测试注入自己的 notifier。
  final ValueListenable<bool>? syncing;

  @override
  Widget build(BuildContext context) {
    final ValueListenable<bool> source = syncing ?? syncInProgress;
    return ValueListenableBuilder<bool>(
      valueListenable: source,
      child: child,
      builder: (BuildContext context, bool active, Widget? child) => PopScope(
        canPop: !active,
        onPopInvokedWithResult: (bool didPop, Object? _) async {
          if (didPop) return;
          if (!shouldWarnOnExit(
            syncing: source.value,
            isSettingsTab: isSettingsTab(),
          )) {
            return;
          }
          final bool? confirmed = await showAppDialog<bool>(
            context: context,
            builder: (BuildContext ctx) => _SyncExitWarningDialog(
              onCancel: () => Navigator.pop(ctx, false),
              onExit: () => Navigator.pop(ctx, true),
            ),
          );
          if (confirmed == true && await UserExitGate.confirmExit()) {
            SystemNavigator.pop();
          }
        },
        child: child!,
      ),
    );
  }
}

class _SyncExitWarningDialog extends StatelessWidget {
  const _SyncExitWarningDialog({required this.onCancel, required this.onExit});

  final VoidCallback onCancel;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;

    return FushiDialogFrame(
      maxWidth: 380,
      padding: EdgeInsets.all(tokens.spacing.card + 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            t.sync_exit_warning_title,
            style: textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacing.gap + 4),
          Text(
            t.sync_exit_warning,
            style: textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          SizedBox(height: tokens.spacing.card + tokens.spacing.gap),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              adaptiveDialogAction(
                context: context,
                onPressed: onCancel,
                child: Text(t.dialog_cancel),
              ),
              SizedBox(width: tokens.spacing.gap),
              adaptiveDialogAction(
                context: context,
                isDestructiveAction: true,
                onPressed: onExit,
                child: Text(t.dialog_exit),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 发现条目在本地库里的落点：metadata work（若有）与可播的合集 id。
///
/// 存在的理由是消掉「在库判据」与「播什么」两套解析 —— 见
/// [_HomePageState._resolveLocalDiscoveryTarget]。番剧下载入库的条目只有
/// collectionId、没有 work，所以两个字段都可能单独为空，但至少有一个非空。
class _LocalDiscoveryTarget {
  const _LocalDiscoveryTarget({required this.work, required this.collectionId});

  final VideoMetadataWorkRow? work;
  final int? collectionId;
}

/// 查词 tab 被「功能模块」隐藏时的查词承载面（见 [_HomePageState._revealDictionary]）。
///
/// 只是给同一个 [HomeDictionaryPage] 套一层可 pop 的 [Scaffold]：查词能力（全局热键、
/// 桌面取词、悬浮字幕点词、浏览器扩展回流）不随导航项一起消失，而 mainTab 分区的
/// pending 查词仍由**唯一**的 HomeDictionaryPage 消费，分区互斥不变。
class _StandaloneDictionaryRoute extends StatelessWidget {
  const _StandaloneDictionaryRoute({required this.focusSignal});

  final ValueNotifier<DictionaryFocusRequest?> focusSignal;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: HomeDictionaryPage(
          focusSignal: focusSignal,
          showBackButton: true,
        ),
      ),
    );
  }
}

/// 首页外壳大标题条给 [tab] 画的页面名；null = 不画（标题行高度为 0）。
///
/// MD3 窄窗（[compact]）：模块名已在底部导航上，外壳不再在内容上方占一整行重复
/// 标题。叠放浮动工具区的库页本来就不按行摆这条标题（窄窗也不叠，见
/// `_HomeShellSkin.titleRow`），剩下按行摆的只有查词——2026-10-18 只删了查词页自己
/// 的页头，外壳这行还在（用户 2026-10-19 截图「顶部标题怎么还有」，BUG-3569）。
/// Apple（[apple]）保留 iOS 根页大标题（搜索中照常折叠）。
@visibleForTesting
String? homeShellTitleFor(
  HomeTab tab, {
  required bool titleInNavigationBar,
  required bool compact,
  bool redesign = false,
}) {
  if (compact &&
      !titleInNavigationBar &&
      !_HomePageState._tabHasFloatingChrome(tab)) {
    return null;
  }
  // 重设计外壳（[redesign]，[shellRedesignActive]）下查词页自己画页头大字
  // （页名 + 徽标 + 动作），外壳不再叠一行同名标题。
  if (redesign && tab == HomeTab.dictionaries) return null;
  return switch (tab) {
    HomeTab.books ||
    HomeTab.manga ||
    HomeTab.video ||
    HomeTab.games ||
    HomeTab.browse ||
    // 音乐库页与其他库页同一套浮动工具栏行（2026-10-30），页面名同样由外壳给。
    HomeTab.music ||
    // 「浏览器」模块：标题胶囊由 WebHubPage 的工具栏行画（宽窗 M3E inline），
    // 与其它库页同一套；此前返回 null，模块页左上只有页签没有标题。
    HomeTab.web ||
    HomeTab.dictionaries => homeNavItemFor(tab).label,
    // 复习页自己画页头（标题 + 牌组动作）。
    HomeTab.home || HomeTab.srs || HomeTab.settings => null,
  };
}

/// 外壳大标题条（[FushiShellLargeTitleBar]）**自己画**的页面名；null = 行高为 0。
///
/// [homeShellTitleFor] 是外壳给 tab 的页面名，经 `FushiShellTitleScope` 下发：
/// 重设计外壳（[redesign]）下库页根 overlay 挂着 `masthead: true`，页头大字
/// 正是拿这个名字画页名行（`FushiFloatingChromeBar._buildMasthead`）。此时外壳
/// 条再画一遍就是同一个页名两行——MD3 因库页标题本来就不按行摆（窄窗不叠、宽窗
/// 并进工具栏行）没露出来，Apple 的外壳条恒在内容上方按行画，于是 Cupertino 下
/// 「Video」小字 + 「Video」大字（反馈 4s8SaBMfyY）。页面名照常下发，只有外壳
/// 条不画。
@visibleForTesting
String? homeShellBarTitleFor(
  HomeTab tab, {
  required bool titleInNavigationBar,
  required bool compact,
  bool redesign = false,
}) {
  final bool mastheadOwnsTitle =
      redesign && _HomePageState._tabHasFloatingChrome(tab);
  if (mastheadOwnsTitle) return null;
  return homeShellTitleFor(
    tab,
    titleInNavigationBar: titleInNavigationBar,
    compact: compact,
    redesign: redesign,
  );
}

/// [tab] 的内容自己画顶部 scroll edge，外壳（Apple）不再在内容区顶部叠那条
/// 「页面底色 → 透明」的 soft 带（`_withTopScrollEdge`）。外壳那条带贴的是
/// **内容区顶部**，对自带顶栏 / 页头的页来说那正是自己底板的中段：
/// - 设置页各形态（窄屏导航栏、宽屏详情的 macOS 27 窗口工具栏、二级侧栏）把
///   滚动内容排在自己的栏下面并自带渐隐；叠上外壳的带，宽窗会在窗口按钮行与
///   设置工具栏之间压出一道页面底色（深色是黑）的横带（2026-11-24 用户截图）。
/// - 挂 `FushiFloatingChromeOverlay` 的库页 / 浏览 / 浏览器（[_tabHasFloatingChrome]）
///   与重设计外壳下的首页（页头大字）：overlay 自己从窗口顶起画整块 scroll edge
///   （Apple：[FushiAppleScrollEdgeBackdrop]）。外壳的带再从状态栏下沿起叠一条
///   不透明页面底色，正好横在状态栏与顶栏行之间，成了一条分割线（2026-11-25
///   用户 iPhone 截图，音乐页）。
/// - 重设计外壳下的复习页：页头是 [FushiStaticMasthead]，`FushiPageScaffold`
///   把它挂进同一套 `FushiFloatingChromeOverlay(masthead: true)`，与库页同理
///   自带整块 scroll edge（2026-11-26 用户 iPhone 截图，复习页状态栏下沿白条）。
///
/// 穷举每个 tab：新增模块必须在这里表态它的顶部归谁画，不再靠白名单漏项。
@visibleForTesting
bool homeTabOwnsTopScrollEdge(HomeTab tab, {required bool redesign}) =>
    switch (tab) {
      HomeTab.settings => true,
      HomeTab.books ||
      HomeTab.manga ||
      HomeTab.video ||
      HomeTab.music ||
      HomeTab.browse ||
      HomeTab.games ||
      HomeTab.web => _HomePageState._tabHasFloatingChrome(tab),
      // 页头大字 overlay 只在重设计外壳下挂（墨水屏走旧页头，排在正文上面）。
      HomeTab.home || HomeTab.srs => redesign,
      // 查词页的页头排在 Column 里（iOS 不画页头），正文从内容区顶部起、
      // 不铺进状态栏，内容区顶部那条渐隐仍由外壳画。
      HomeTab.dictionaries => false,
    };

/// 「后台任务」入口（同步 / 复习同步 / 补刮）是否由外壳的栏承载（承载时首页
/// body 不再画右下 FAB）。
///
/// - MD3：从不收走。桌面画右下 FAB；手机画成悬浮底栏 FAB 正上方的一颗小环钮
///   ——**不顶替**底栏那颗「查词」FAB（2026-11-04 用户「不可接受，多一个栏还差
///   不多」，选了「小环按钮」方案）。
/// - Apple（Cupertino）：没有悬浮底栏 FAB 位，入口进导航栏——但**只有**外壳
///   大标题行有高度（[shellTitleVisible]，右侧动作位画入口）时才收走 FAB。
///   首页 / 设置 / 复习的外壳标题行高度为 0，此前一律收走 FAB 会让后台任务跑着
///   时既看不到进度也打不开面板（review of PR #2074）。视频库页头自带的补刮按钮
///   只管补刮、不显示同步进度，不能再顶替这颗入口。
@visibleForTesting
bool homeBackgroundTasksHostedByChrome({
  required bool tasksInNavigationBar,
  required bool shellTitleVisible,
}) {
  if (!tasksInNavigationBar) return false;
  return shellTitleVisible;
}

/// 首页外壳的动作槽：页头登记的动作之外，再并上外壳自己的尾随动作
/// （Apple 下的「后台任务」入口，见 `_navigationBarBackgroundTasksAction`）。外壳在每次
/// 构建标题条时写 [shellTrailing]，标题条读 [actions] 时一起画在标题行右侧。
class _HomeShellActionsSlot extends FushiShellActionsSlot {
  /// 外壳自己的尾随动作；null = 只有页头登记的那份。
  Widget? shellTrailing;

  @override
  Widget? get actions {
    final Widget? page = super.actions;
    final Widget? trailing = shellTrailing;
    if (trailing == null) return page;
    if (page == null) return trailing;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(child: page),
        const SizedBox(width: 8),
        trailing,
      ],
    );
  }
}

//// 「后台任务」FAB 落在 body 右下角（音乐悬浮条之上，[MusicBarReserve] 已把条高
/// 并进底部 padding）。
Widget _cornerTasksFab(BuildContext context, Widget fab) => Align(
  alignment: Alignment.bottomRight,
  child: Padding(
    padding: EdgeInsets.only(
      right: 20,
      bottom: 20 + MediaQuery.paddingOf(context).bottom,
    ),
    child: fab,
  ),
);

/// 首页外壳在两套设计系统下的 chrome（页面级皮肤契约，[fushiStyleBySkin]）：外壳
/// 大标题怎么摆、「后台任务」入口放在哪、内容区顶部的 scroll edge 与内容底，都由
/// 契约给出 widget / 取值，页面只调用，不按皮肤分支。
sealed class _HomeShellSkin implements FushiSkinStyle {
  const _HomeShellSkin();

  static _HomeShellSkin of(BuildContext context) =>
      fushiStyleBySkin<_HomeShellSkin>(
        context,
        material: () => const _HomeShellMaterialSkin(),
        apple: () => const _HomeShellAppleSkin(),
      );

  /// 外壳为 [tab] 下发的页面名（[homeShellTitleFor]）。
  String? shellTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  });

  /// 外壳大标题条**自己画**的页面名（[homeShellBarTitleFor]）；null = 行高为 0。
  String? shellBarTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  });

  /// 排在内容上方的那一行外壳大标题条（[bar] 建条）。
  Widget titleRow(HomeTab tab, Widget Function() bar);

  /// 外壳大标题条；[scrolledCollapsed] 是随滚动的收起态。
  Widget titleBar({
    required HomeTab tab,
    required String? title,
    required bool scrolledCollapsed,
    required FushiShellActionsSlot actions,
  });

  /// [tab] 的内容为库页工具栏行里的标题让出的顶部高度。
  double floatingTitleInset(HomeTab tab);

  /// 把 [child] 包进 [FushiShellInlineTitle]（页面名是否并进库页自己的浮动工具栏
  /// 行）；结构恒定，切外观不重挂页面。
  Widget inlineTitleScope(
    HomeTab tab, {
    required bool compact,
    required Widget child,
  });

  /// 外壳在内容区顶部叠的 scroll edge soft 带（[edge] 建带）。
  List<Widget> topScrollEdge(Widget Function() edge);

  /// 导航栏里的「后台任务」bar button（[build] 建钮）；[titleRowShown] = 外壳大标题
  /// 行对可见 tab 有高度。null = 入口不进导航栏。
  Widget? navigationBarTasksAction({
    required bool titleRowShown,
    required Widget Function() build,
  });

  /// body 里的「后台任务」FAB（[build] 建）：外壳的栏已承载入口时不画
  /// （[homeBackgroundTasksHostedByChrome]）。
  List<Widget> bodyTasksFab({
    required bool titleRowShown,
    required Widget Function() build,
  });

  /// 「后台任务」FAB 在 body 里的位置。
  Widget placeTasksFab(
    BuildContext context, {
    required Widget fab,
    required bool mobileLayout,
    required bool navReversed,
    required bool navLabelsVisible,
  });

  /// 内容区垫的底色（[backdropActive] = 路由层正在画用户背景图片）。
  Color contentSurfaceFill(ThemeData theme, {required bool backdropActive});

  /// 「后台任务」FAB 里的进度环：贴着按钮内沿，边长取 [FushiFab] 在当前设计系统
  /// 下的实际边长再各让 5dp（MD3 56 → 46；Apple 移动 50 → 40、桌面 44 → 34）。
  ({double size, double iconSize}) backgroundTasksRing(BuildContext context);
}

/// M3E 外壳：大标题叠在库页浮动工具区之上、恒为收起的标题胶囊（宽窗并进库页工具栏
/// 行、窄窗不显示，按行只给其余 tab 摆）；「后台任务」入口是 FAB（手机叠在悬浮底栏
/// 「查词」FAB 正上方）；不画顶部 scroll edge，内容区不垫底。
final class _HomeShellMaterialSkin extends _HomeShellSkin {
  const _HomeShellMaterialSkin();

  @override
  String? shellTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  }) => homeShellTitleFor(
    tab,
    titleInNavigationBar: false,
    compact: compact,
    redesign: redesign,
  );

  @override
  String? shellBarTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  }) => homeShellBarTitleFor(
    tab,
    titleInNavigationBar: false,
    compact: compact,
    redesign: redesign,
  );

  @override
  Widget titleRow(HomeTab tab, Widget Function() bar) =>
      _HomePageState._tabHasFloatingChrome(tab)
      ? const SizedBox.shrink()
      : bar();

  /// 库页（叠放浮动工具区的 tab）一律用收起形态——一枚悬浮标题胶囊，不随滚动在
  /// 「裸大字」与「胶囊」之间切换：否则同样停在顶部的视频页与漫画页一个是胶囊、
  /// 一个是裸大字（2026-10-06 用户截图「标题形态不一致」）。
  @override
  Widget titleBar({
    required HomeTab tab,
    required String? title,
    required bool scrolledCollapsed,
    required FushiShellActionsSlot actions,
  }) => FushiShellLargeTitleBar(
    title: title,
    collapsed: scrolledCollapsed || _HomePageState._tabHasFloatingChrome(tab),
    actions: actions,
  );

  @override
  double floatingTitleInset(HomeTab tab) =>
      _HomePageState._tabHasFloatingChrome(tab) ? kFushiFloatingChromeGap : 0;

  /// 宽窗下叠放浮动工具区的库页：页面名并进库页自己的浮动工具栏行（标题胶囊排在
  /// 页签胶囊左边），外壳不再在页签上面叠一整行标题（2026-10-10「库页顶部只留两
  /// 行」）。窄窗本来就不显示这条标题。
  @override
  Widget inlineTitleScope(
    HomeTab tab, {
    required bool compact,
    required Widget child,
  }) => FushiShellInlineTitle(
    enabled: !compact && _HomePageState._tabHasFloatingChrome(tab),
    child: child,
  );

  @override
  List<Widget> topScrollEdge(Widget Function() edge) => const <Widget>[];

  @override
  Widget? navigationBarTasksAction({
    required bool titleRowShown,
    required Widget Function() build,
  }) => null;

  @override
  List<Widget> bodyTasksFab({
    required bool titleRowShown,
    required Widget Function() build,
  }) => <Widget>[
    if (!homeBackgroundTasksHostedByChrome(
      tasksInNavigationBar: false,
      shellTitleVisible: titleRowShown,
    ))
      build(),
  ];

  /// 手机：悬浮底栏右侧那颗「查词」FAB 正上方再叠一颗，中线与底栏 FAB 对齐；底栏
  /// 反转时跟着 FAB 翻到起始侧。body 是 `extendBody`，MediaQuery 底部 padding 已含
  /// 底栏高度，所以从它往上留一段间距即可。桌面：右下角。
  @override
  Widget placeTasksFab(
    BuildContext context, {
    required Widget fab,
    required bool mobileLayout,
    required bool navReversed,
    required bool navLabelsVisible,
  }) {
    if (!mobileLayout) return _cornerTasksFab(context, fab);
    final double fabExtent = fushiFabMetrics(FushiFabSize.regular).extent;
    final double navFabExtent = materialNavBarFabExtent(
      context,
      showLabels: navLabelsVisible,
    );
    final double sideInset =
        kAdaptiveNavFloatingMargin + (navFabExtent - fabExtent) / 2;
    return Align(
      alignment: navReversed
          ? AlignmentDirectional.bottomStart
          : AlignmentDirectional.bottomEnd,
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: navReversed ? sideInset : 0,
          end: navReversed ? 0 : sideInset,
          bottom:
              MediaQuery.paddingOf(context).bottom + kAdaptiveNavFloatingMargin,
        ),
        child: fab,
      ),
    );
  }

  @override
  Color contentSurfaceFill(ThemeData theme, {required bool backdropActive}) =>
      Colors.transparent;

  @override
  ({double size, double iconSize}) backgroundTasksRing(BuildContext context) =>
      (size: fushiFabMetrics(FushiFabSize.regular).extent - 10, iconSize: 22);
}

/// Apple 外壳：页面名常驻标准导航栏大标题（窄窗也画、随滚动收起）；「后台任务」入口
/// 进导航栏（外壳大标题行右侧的 bar button，行高为 0 的 tab 退回右下 FAB）；外壳在
/// 内容区顶部画 scroll edge soft 带；页面底半透明时内容区垫一层不透明 surface（Apple
/// 内容层是实色）。
final class _HomeShellAppleSkin extends _HomeShellSkin {
  const _HomeShellAppleSkin();

  @override
  String? shellTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  }) => homeShellTitleFor(
    tab,
    titleInNavigationBar: true,
    compact: compact,
    redesign: redesign,
  );

  @override
  String? shellBarTitleFor(
    HomeTab tab, {
    required bool compact,
    required bool redesign,
  }) => homeShellBarTitleFor(
    tab,
    titleInNavigationBar: true,
    compact: compact,
    redesign: redesign,
  );

  @override
  Widget titleRow(HomeTab tab, Widget Function() bar) => bar();

  @override
  Widget titleBar({
    required HomeTab tab,
    required String? title,
    required bool scrolledCollapsed,
    required FushiShellActionsSlot actions,
  }) => FushiShellLargeTitleBar(
    title: title,
    collapsed: scrolledCollapsed,
    actions: actions,
  );

  @override
  double floatingTitleInset(HomeTab tab) => 0;

  @override
  Widget inlineTitleScope(
    HomeTab tab, {
    required bool compact,
    required Widget child,
  }) => FushiShellInlineTitle(enabled: false, child: child);

  @override
  List<Widget> topScrollEdge(Widget Function() edge) => <Widget>[edge()];

  /// 标题行高度为 0 时（首页 / 复习 / 设置）不往里塞按钮（塞了也只会被压扁裁掉），
  /// 入口是右下 FAB（[bodyTasksFab]）。
  @override
  Widget? navigationBarTasksAction({
    required bool titleRowShown,
    required Widget Function() build,
  }) => titleRowShown ? build() : null;

  @override
  List<Widget> bodyTasksFab({
    required bool titleRowShown,
    required Widget Function() build,
  }) => <Widget>[
    if (!homeBackgroundTasksHostedByChrome(
      tasksInNavigationBar: true,
      shellTitleVisible: titleRowShown,
    ))
      build(),
  ];

  @override
  Widget placeTasksFab(
    BuildContext context, {
    required Widget fab,
    required bool mobileLayout,
    required bool navReversed,
    required bool navLabelsVisible,
  }) => _cornerTasksFab(context, fab);

  /// 路由层背景层在画用户背景图片时（[backdropActive]）不垫：那时脚手架底色被背景层
  /// 换成透明，这里若照「半透明 = 窗口材质」垫实色，就把图片整片盖住。
  @override
  Color contentSurfaceFill(ThemeData theme, {required bool backdropActive}) =>
      theme.scaffoldBackgroundColor.a < 1 && !backdropActive
      ? theme.colorScheme.surface
      : Colors.transparent;

  @override
  ({double size, double iconSize}) backgroundTasksRing(BuildContext context) =>
      fushiAppleCompact(context)
      ? (
          size: 44 * fushiAppleMacScale(context) - 10,
          iconSize: 18 * fushiAppleMacScale(context),
        )
      : (size: 40, iconSize: 22);
}
