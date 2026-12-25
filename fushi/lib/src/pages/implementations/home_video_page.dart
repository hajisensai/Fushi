import 'dart:async' show Completer, Timer, unawaited;
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/links/media_link_entries.dart'
    show MediaLinkEntry;
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart'
    show mediaLinkRemoteVideoSources, mediaLinkSearchAction, openMediaLinkEntry;
import 'package:fushi/src/media/links/media_links_section.dart'
    show showMediaLinksDialog;
import 'package:fushi/src/media/links/work_kinds_badge.dart';
import 'package:fushi/src/media/tags/tag_picker_sheet.dart';
import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_grid.dart';
import 'package:fushi/src/utils/components/library_reorder.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/background_keyed_derivation.dart';
import 'package:fushi/src/media/audio_cd/audio_cd_import.dart';
import 'package:fushi/src/media/collections/collection_owned_subscriptions.dart';
import 'package:fushi/src/media/video/subtitle/library_subtitle_fill_entry.dart'
    show librarySubtitleFillController;
import 'package:fushi/src/media/video/subtitle/library_subtitle_fill_sheet.dart'
    show showLibrarySubtitleFillSheet;
import 'package:fushi/src/media/video/cover_ui/video_series_meta.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi/src/pages/base_module_tab_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart' show HomeTab;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_provider_label.dart';
import 'package:fushi/src/pages/implementations/collection_management_page.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show activeContextMenuAnchor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart'
    show CompanionLibraryKind;
import 'package:fushi/src/second_screen/companion/modules/library_companion_hook.dart';
import 'package:fushi/src/second_screen/companion/modules/library_companion_schema.dart';
import 'package:fushi_engine/media/video/iptv/iptv_channel_lineup.dart'
    show isLiveIptvBook;
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart'
    show EnrichmentJobKind, EnrichmentUnitType, retryFailedLibraryEnrichment;
import 'package:fushi_engine/media/collections/collection_cover.dart'
    show collectionOwnCoverCandidates;
import 'package:fushi_engine/media/collections/collection_merge.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart'
    show classifyLocalVideoExtra;
import 'package:fushi_engine/media/collections/remote_series_overlay.dart';
import 'package:fushi_engine/sync/remote_collection_adoption_service.dart';
import 'package:fushi/src/media/drag_drop/card_drop_registry.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/pages/implementations/music/music_listen_from_video.dart'
    show musicListenAvailableFor, musicListenToVideos;
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/drop_decision.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/banner/banner_picker_sheet.dart'
    show BannerPickerTarget, showBannerPickerSheet;
import 'package:fushi/src/media/banner/video_banner_sources.dart'
    show loadVideoBannerPickerTarget;
import 'package:fushi_engine/media/video/media_image_user_store.dart'
    show MediaImageOwner;
import 'package:fushi/src/models/video_collection_open_request.dart';
import 'package:fushi/src/media/video/remote_video_source_resolver.dart';
import 'package:fushi/src/media/video/remote_video_sources.dart';
import 'package:fushi/src/media/video/cover_ui/cover_orientation_builder.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/media/video/cover_ui/landscape_cover_image.dart';
import 'package:fushi/src/media/video/cover_ui/video_frame_cover_picker.dart';
import 'package:fushi/src/media/video/cover_ui/video_online_cover_picker.dart';
import 'package:fushi/src/media/video/cover_ui/video_scrape_actions.dart';
import 'package:fushi/src/media/video/cover_ui/video_specs_badges.dart';
import 'package:fushi/src/media/video/cover_ui/disc_format_badge.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi/src/media/video/video_specs_providers.dart';
import 'package:fushi/src/media/video/remote_series_catalog.dart';
import 'package:fushi/src/media/video/video_continue_watching.dart';
import 'package:fushi/src/media/video/video_home_layout.dart';
import 'package:fushi/src/media/video/video_library_memo.dart';
import 'package:fushi/src/media/video/video_library_scrape_maps.dart';
import 'package:fushi/src/media/video/video_online_services_banner.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_services.dart';
import 'package:fushi/src/onboarding/online_services_onboarding_view.dart';
import 'package:fushi/src/media/video/video_subscription_updates.dart';
import 'package:fushi/src/media/video/scraper/auto_scrape_service.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart'
    show VideoProbeFacts, VideoStreamFacts, probeVideoDurationMs;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart'
    show blurayDiscRootForDirectory;
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi/src/media/video/scraper/cover_scraper_service.dart';
import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/async_file_existence_cache.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/video_folder_collection_policy.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/disc/disc_share_manifest.dart'
    show DiscShareFile;
import 'package:fushi/src/media/video/video_library_delete.dart';
import 'package:fushi_engine/media/video/video_archive.dart'
    show
        VideoArchivePlan,
        VideoArchiveResult,
        planVideoArchive,
        videoBookArchivable;
import 'package:fushi_engine/media/video/video_archive_sync.dart'
    show unarchiveVideoIfOriginalPresent;
import 'package:fushi/src/media/video/video_archive_prompt.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart'
    show MediaServerBrowser, MediaServerImageKind;
import 'package:fushi/src/media/video/media_server/media_server_images.dart'
    show mediaServerWorkArtImage;
import 'package:fushi/src/media/video/media_server/media_server_library.dart'
    show MediaServerLibraryWork, MediaServerVideoLibrary, mediaServerWorkOfRow;
import 'package:fushi/src/pages/implementations/media_server/media_server_library_remove_confirm.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show localVideoFileCandidates, videoBookHasLocalFiles;
import 'package:fushi/src/media/video/remote_video_resume.dart';
import 'package:fushi/src/media/video/remote_video_subtitle_refetch.dart';
import 'package:fushi/src/media/video/video_subtitle_attach.dart';
import 'package:fushi/src/media/video/video_subtitle_attach_messages.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/media/video/video_library_overview.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/identity/pending_identity.dart'
    show PendingIdentityMediaKind;
import 'package:fushi/src/media/identity/pending_identity_text.dart'
    show pendingIdentityBannerText;
import 'package:fushi/src/media/identity/pending_identity_widgets.dart'
    show PendingIdentityBanner;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_shader_downloader.dart';
import 'package:fushi/src/media/video/video_shader_manager.dart';
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/prefs/decoded_pref.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/collections/library_organize_runner.dart';
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/pages/implementations/book_drag_target.dart';
import 'package:fushi/src/media/collections/add_to_collection_dialog.dart';
import 'package:fushi/src/media/collections/batch_combine.dart';
import 'package:fushi/src/media/collections/collection_content_language_action.dart';
import 'package:fushi/src/media/collections/collection_context_dialog.dart';
import 'package:fushi/src/media/video/disc/disc_session_entry.dart';
import 'package:fushi/src/media/video/disc/disc_session_launcher.dart';
import 'package:fushi/src/media/collections/collection_continue.dart';
import 'package:fushi/src/media/video/video_watched_marks.dart';
import 'package:fushi/src/media/collections/collection_grouping.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/media/collections/collection_one_key_sort.dart'
    show sortNewCollectionMembersNaturally;
import 'package:fushi_engine/media/collections/shelf_sort.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/collections/collection_drag.dart';
import 'package:fushi/src/media/selection/media_selection_controller.dart';
import 'package:fushi/src/media/selection/selection_gestures.dart';
import 'package:fushi/src/media/tags/tag_drop.dart';
import 'package:fushi/src/media/collections/collection_shelf_row.dart';
import 'package:fushi/src/pages/implementations/subtitle_workbench_page.dart';
import 'package:fushi/src/pages/implementations/video_work_detail_page.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/pages/implementations/media_item_stats_dialog.dart';
import 'package:fushi/src/pages/implementations/video_filename_organize_dialog.dart';
import 'package:fushi/src/media/library_progress_reset.dart';
import 'package:fushi/src/pages/implementations/library_progress_reset_dialog.dart';
import 'package:fushi/src/pages/implementations/media_sources_dialog.dart';
import 'package:fushi/src/pages/implementations/library_filter_panel.dart';
import 'package:fushi/src/pages/implementations/tag_filter_bar.dart';
import 'package:fushi/src/pages/implementations/video_library_header_actions.dart';
import 'package:fushi/src/pages/implementations/video_library_drop_port.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart';
import 'package:fushi/src/pages/implementations/library_view_options.dart';
import 'package:fushi/src/models/library_grid_columns.dart'
    show
        LibraryGridDomain,
        kLibraryGridColumnsPrefKey,
        libraryGridColumnChoices;
import 'package:fushi/src/pages/implementations/library_layout/library_grid_zoom.dart';
import 'package:fushi/src/utils/components/fushi_header_search.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/pages/implementations/interconnect_download_tasks_page.dart'
    show openInterconnectDownloadTasksPage;
import 'package:fushi/src/sync/interconnect_video_resume_store.dart';
import 'package:fushi/src/sync/cloud_remote_video_client.dart';
import 'package:fushi/src/sync/remote_cover_image.dart';
import 'package:fushi/src/sync/remote_deletion_filter.dart';
import 'package:fushi/src/sync/remote_delete_availability.dart';
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/sync/remote_disc_share.dart';
import 'package:fushi/src/sync/remote_disc_host_open.dart';
import 'package:fushi/src/media/video/disc/remote_disc_actions.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart'
    show RemoteDiscHostTitle;
import 'package:fushi/src/media/video/disc/remote_disc_download.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/sync/persisted_remote_video_list.dart';
import 'package:fushi/src/sync/jellyfin_library_scope.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinVideoClient;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_client.dart';
import 'package:fushi/src/sync/video_remote_targets.dart';
import 'package:fushi/src/pages/implementations/video_remote_page.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_error_text.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';
import 'package:fushi/src/utils/components/cover_badge.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/section_swipe_navigator.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart';
import 'package:fushi/src/utils/components/fushi_series_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_continue_hero.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/pages/implementations/collection_name_dialog.dart';
import 'package:fushi/src/pages/implementations/name_input_dialog.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart'
    show currentRevealHost, revealFirstOf;
import 'package:fushi/src/utils/misc/shelf_ordering.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/video/metadata/video_source_scrape_run_detail_dialog.dart'
    show
        showVideoMetadataCandidateSearchDialog,
        showVideoSourceScrapeManualBindingDialog;
import 'package:fushi/src/media/video/metadata/video_tmdb_ordering_dialog.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_image_provider.dart';

part 'home_video/companion.part.dart';

/// 顶层 helper：打开本地视频播放页的**共享路由入口**（本页 hero/卡片与首页
/// dashboard 继续卡/活动条同一条路径），统一经 [VideoFushiPage.neutralized]
/// 在路由层中和全局缩放（video_render_fixes_guard 守卫的接线）。
/// [playlistCollectionId] 非空 = 调用方已知的系列上下文，照用；null = 由本入口按视频库
/// 折叠归属自己解析（[resolveVideoPlaylistCollectionId]，散片解析为 null 即单视频打开）。
/// 系列上下文不再靠每个入口各自记得去查：侧边栏「继续观看」、统计页、发现页等入口此前
/// 只传 bookUid，合集里的一集进播放页没有剧集列表 / 上下集 / 连播（BUG-4024）。
/// 返回的 Future 在播放页关闭后完成（调用方据此刷新）。
///
/// 已归档的条目（用户删了原件、留下记录与封面，`archivedAt`）没有可播的东西：所有入口
/// 都改进它的作品详情页（封面 / 资料 / 观看记录，播放按钮写明已归档，可取消归档），不进
/// 播放页、不弹「资源缺失」。标记可能是从别的设备同步来的，而本机原件其实在（落标记时盘没挂、
/// 文件又放了回来）：原件优先，清掉本机标记照常播放（[unarchiveVideoIfOriginalPresent]）。
Future<void> openLocalVideoBook({
  required BuildContext context,
  required VideoBookRepository repo,
  required String bookUid,
  int? playlistCollectionId,
  bool openBlurayMenu = false,
}) async {
  final VideoBookRow? row = await repo.getByBookUid(bookUid);
  if (row != null &&
      row.archivedAt != null &&
      !await unarchiveVideoIfOriginalPresent(repo.database, row)) {
    if (!context.mounted) return;
    await Navigator.push(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => VideoWorkDetailPage(
          database: repo.database,
          repository: repo,
          workRef: VideoWorkRef.book(bookUid),
          onChanged: () {},
        ),
      ),
    );
    return;
  }
  final int? collectionId =
      playlistCollectionId ??
      await resolveVideoPlaylistCollectionId(repo: repo, bookUid: bookUid);
  if (!context.mounted) return;
  await Navigator.push(
    context,
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => VideoFushiPage.neutralized(
        bookUid: bookUid,
        repo: repo,
        playlistCollectionId: collectionId,
        openBlurayMenu: openBlurayMenu,
      ),
    ),
  );
}

/// 经 [client]（互联 host / 媒体服务器的 live 能力）流播一条远端视频——视频页远端
/// 卡与侧栏速览「继续」的同一条入口。
///
/// [collectionMembers] 是客户端合集播放的有序远端成员（多于一个时播放器据此建
/// 剧集列表 + 跨成员连播），[startIndex] 是起播下标；[memberClients] 是其中不归
/// [client] 的成员各自的来源（跨来源合集，见 [VideoFushiPage.remoteCollectionMemberClients]）。
/// 返回的 future 在播放页关掉时完成。
Future<void> openRemoteVideoStream({
  required BuildContext context,
  required VideoBookRepository repo,
  required RemoteVideoClient client,
  required RemoteVideoInfo video,
  List<RemoteVideoInfo>? collectionMembers,
  Map<String, RemoteVideoClient>? memberClients,
  int startIndex = 0,
}) {
  final bool playlist =
      collectionMembers != null && collectionMembers.length > 1;
  return Navigator.push(
    context,
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => VideoFushiPage.neutralizedRemote(
        info: video,
        repo: repo,
        client: client,
        remoteCollectionMembers: playlist ? collectionMembers : null,
        remoteCollectionMemberClients: playlist ? memberClients : null,
        initialEpisodeIndex: playlist ? startIndex : null,
      ),
    ),
  );
}

enum _AllVideosLayout { grid, list }

/// 已归档视频卡的封面滤镜：去饱和（亮度权重 Rec.709）并略压暗，一眼看出「原件已删、
/// 留作纪念」。纯视觉层，与设计系统无关（两套外观同一处理）。
const ColorFilter kArchivedCoverFilter = ColorFilter.matrix(<double>[
  0.2126 * 0.85, 0.7152 * 0.85, 0.0722 * 0.85, 0, 0, //
  0.2126 * 0.85, 0.7152 * 0.85, 0.0722 * 0.85, 0, 0, //
  0.2126 * 0.85, 0.7152 * 0.85, 0.0722 * 0.85, 0, 0, //
  0, 0, 0, 1, 0, //
]);

/// 卡面标签 chip 的渲染形状（BUG-1808）：本地条目带库里的颜色；互联远端条目 host
/// 只下发标签**名**（[RemoteVideoInfo.tags]，标签本身每设备本地），同名标签在本机
/// 存在就借本机颜色，否则 [color] 为 null 走 chip 默认色。归一成同一形状后，本地
/// 卡与远端卡共用一条渲染路径，不再各画各的。
typedef _VideoTagChip = ({String label, Color? color});

/// 卡片副行的下载态（见 `_remoteDownloadMeta`）：[key] 挂在文字块上。
typedef _CardDownloadMeta = ({
  Key key,
  String label,
  double? progress,
  bool failed,
});

/// 合集封面卡取到的图源（见 `_collectionCoverSource`）：[errorIcon] 是解码失败时的
/// 占位图标；[remoteMember] 非 null = 图源是这个远端成员自己的封面，按远端卡槽位画；
/// [localMemberUid] 非 null = 图源借的是这一集本地成员的封面（NSFW 按这一集判定）。
typedef _CollectionCoverSource = ({
  ImageProvider image,
  IconData errorIcon,
  RemoteVideoInfo? remoteMember,
  String? localMemberUid,
});

/// 首页「视频」tab 的内容：已导入视频的库（独立于书架的 EPUB/有声书分区）。
///
/// 仅在实验性视频开关开启时由 [HomePage] 装配进底栏（见 home_page.dart 的
/// [HomeTab.video]）。列出 [VideoBookRepository.listAll] 的视频卡片，点开进
/// [VideoFushiPage] 播放/查词/制卡。常规入库统一从「来源」添加文件夹并扫描；
/// [VideoImportDialog] 仍服务拖放、外部打开、URL、m3u8 与缺失文件重链兼容路径。
///
/// 标签：视频书与书架（EPUB/SRT）**共用同一套标签系统**（共享 `BookTags` 标签池
/// + `video_book_tag_mappings` 映射）。顶部有标签筛选栏（共享 [selectedTagIdsProvider]，
/// 与书架联动），卡片渲染所挂标签，长按弹菜单（编辑标签 / 设置封面 / 删除）。
/// 「最近观看时刻」的两份映射：按 bookUid 键控的当前口径，以及迁移遗留 NULL-uid
/// 行按 title 的回退口径。
/// 页头是否需要显式「刷新」按钮（BUG-2567 / 反馈 #7m1x-R3yOn）。
///
/// 下拉刷新（[RefreshIndicator]）只认 `dragDevices` 里的设备，Flutter 默认集合
/// **不含鼠标**，桌面用户靠下拉够不到手动刷新，所以桌面平台需要按钮；触屏平台
/// （Android / iOS）下拉手势已是同一个入口，按钮只是重复。
bool videoLibraryNeedsHeaderRefresh(TargetPlatform platform) =>
    FushiAppUiScale.isDesktopPlatform(platform);

class HomeVideoPage extends BaseModuleTabPage {
  const HomeVideoPage({
    required this.repo,
    this.navigation,
    this.section = VideoLibrarySection.home,
    this.libraryRefreshSignal,
    this.onOpenScrapeTasks,
    this.scrapeTaskController,
    this.loadPendingScrapeWorks,
    this.refreshPendingScrapeWorks,
    this.pendingScrapeChangedSignal,
    this.onOpenSources,
    this.importDropPort,
    this.remoteVideoClientLoader,
    this.cloudRemoteVideoClientLoader,
    this.jellyfinVideoClientLoader,
    this.remoteVideoDownloadDestination,
    this.videoRemoteTargetsLoader,
    this.frameCoverDurationProbe = probeVideoDurationMs,
    this.frameCoverGrabber = grabVideoFrameToFile,
    super.key,
  });

  final VideoBookRepository repo;

  /// 库页视图导航条（由 [MediaLibraryShell] 传入，作为页头主内容与动作同一行）。
  /// 本页被独立使用时为 null，页头与此前逐像素一致。
  final Widget? navigation;
  final VideoLibrarySection section;

  /// 来源扫描或来源页批量刮削完成后的刷新信号。
  ///
  /// UID stream 只能发现插入/删除；合集成员、排序与封面列变化需要本信号让保活的
  /// 视频库重读。
  final Listenable? libraryRefreshSignal;
  final VoidCallback? onOpenScrapeTasks;
  final VideoSourceScrapeTaskController? scrapeTaskController;

  /// 跑一轮库内自动补刮，并回传当前**仍待人工确认身份**的作品清单。
  ///
  /// 一个端口两件事是有意的：这两件事读的是同一份「哪些作品还没刮出规范身份」，
  /// 拆成两个端口就会查两遍全库。null = 未接线（宿主/独立测试），提醒条不显示。
  ///
  /// 只在「库里可能有新作品」时调（首次进入、条目集合变化）。刮削结果落库**不**
  /// 走这里，走 [refreshPendingScrapeWorks]（BUG-3072）。
  final Future<List<VideoPendingScrapeWork>> Function()? loadPendingScrapeWorks;

  /// 刮削结果落库 / 批次结束后重算待确认清单（只读，不发起补刮）。
  ///
  /// 与 [loadPendingScrapeWorks] 分开是契约要求：补刮批次自己写运行记录与作品
  /// 资料，这些写入会触发展示层变更通知；若通知也发起补刮，一轮的写入就启动下
  /// 一轮，资料源连不上时同一作品被每分钟重刮十几次（BUG-3072）。null = 结果
  /// 变化后不刷新提醒条计数。
  final Future<List<VideoPendingScrapeWork>> Function()?
  refreshPendingScrapeWorks;

  /// 待确认清单在刮削之外变了：用户在待确认队列里忽略 / 撤销忽略了作品（反馈
  /// Fbchzxuq6f）。触发时走 [refreshPendingScrapeWorks] 只读重算提醒条。
  final Listenable? pendingScrapeChangedSignal;

  final VoidCallback? onOpenSources;

  /// 壳的「导入」视图整页落点转交到本页的拖放分发（BUG-4857 / 导入稿 IM2）：
  /// 本页挂上 [_importSurfaceDrop]，导入视图落下时走与库页同一套意图判定，
  /// 只是不命中视频卡（导入视图上没有卡）。
  final VideoLibraryDropPort? importDropPort;
  final Future<RemoteVideoClient?> Function()? remoteVideoClientLoader;

  /// 测试钩子（多端库联合视图 §2.2/§2.6）：注入云视频目录 client（[CloudRemoteVideoClient]），
  /// 让「云后端 → 云视频占位卡混排 + 按 uid 下载入库」在 widget 测试可落地。缺省时
  /// 生产路径经 [resolveCloudRemoteVideoClient]（resolveSyncBackend 产物包进 client）。
  final Future<CloudRemoteVideoClient?> Function()?
  cloudRemoteVideoClientLoader;

  /// 测试钩子：注入 Jellyfin/Emby client。混排闸门（`jellyfin_show_in_library`）
  /// 在 [resolveRemoteVideoSources] 里先于本钩子判定，关着时注入的 client 也不会
  /// 被问到——这正是闸门测试要断言的东西。缺省时生产路径从 SyncRepository 读配置。
  final Future<JellyfinVideoClient?> Function()? jellyfinVideoClientLoader;
  final Future<File> Function(RemoteVideoInfo video)?
  remoteVideoDownloadDestination;

  /// 测试钩子：注入「可遥控的电脑」探测结果。缺省时生产路径走
  /// [probeVideoRemoteTargets]（已配对、可达、声明 `videoRemoteControlV1`）。
  final Future<List<VideoRemoteTarget>> Function()? videoRemoteTargetsLoader;

  /// 「从视频画面选取封面」的读片长 / 取帧接缝。缺省是生产 ffprobe / ffmpeg 抽帧；
  /// widget 测试注入假实现，让「菜单入口 → 挑帧 → 手选封面落盘」整条可跑。
  final VideoFrameDurationProbe frameCoverDurationProbe;
  final VideoFrameFileGrabber frameCoverGrabber;

  /// 测试钩子：强制重载本地库页的分组映射（合集 / 刮削 / 来源）。书库行本身由
  /// 读缓存跟着写入走，不需要这一下；仅 debug/profile build 在 initState 注册。
  @visibleForTesting
  static void Function()? debugRefreshVideos;

  @override
  BaseModuleTabPageState<HomeVideoPage> createState() => _HomeVideoPageState();
}

/// 年份 / 看完状态这类不落库的筛选是页面自己的状态；远端条目的重取由偏好监听触发。
final AppModelScope _homeVideoScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => (
    model.moduleVisibility,
    prefs.showRemoteEntries,
    prefs.getPref(kLibraryGridColumnsPrefKey),
    prefs.videoSortModeName,
    prefs.libraryManualOrder('video'),
    prefs.videoAllSeriesFilterName,
  ),
);

class _HomeVideoPageState extends BaseModuleTabPageState<HomeVideoPage>
    with LibraryReorderHost<HomeVideoPage> {
  @override
  AppModelScope get appModelScope => _homeVideoScope;

  /// 已渲染的快照；null = 首份还没到（首屏画骨架）。
  VideoLibrarySnapshot? _library;

  /// 本页不在眼前（上面压着播放页 / 详情页，或停在别的 tab）时到达的快照：只留最新
  /// 一份，露出来再落（播放时每秒一次断点写入不在后台重建整页，BUG-3610 / BUG-4895）。
  VideoLibrarySnapshot? _pendingLibrary;

  /// 首份快照加载失败（库正在关 / 读库出错）。置位后首屏按空库画、不再转骨架；之后
  /// 任何一份快照到达（下一次库写入或下拉刷新时读缓存再试成功）就清掉。
  bool _libraryLoadFailed = false;

  List<VideoBookRow>? get _libraryRows => _library?.rows;

  /// 本地封面 / 海报 / 附加图的「文件在不在」异步记忆表（BUG-3756）：这些路径常落在
  /// 网络盘（rclone / SMB 挂载）上，build 里同步 stat 一次就能冻结 UI 与同 isolate
  /// 的互联 host 数秒。build 只读这张表，没见过的路径后台 async 探测、落定后重建；
  /// 还在探测的候选画 [kPendingCoverImage]（回退链停在它这里，不先闪成后备封面）。
  late final AsyncFileExistenceCache _coverExists = AsyncFileExistenceCache(
    onChanged: _onCoverExistenceChanged,
  );

  /// 远端清单下发的 host 侧封面路径（几乎只在同机联调时真的存在）的同款记忆表；
  /// 随远端清单换代清空（见 [_loadRemoteVideos]）。
  late final AsyncFileExistenceCache _remoteCoverExists =
      AsyncFileExistenceCache(onChanged: _onCoverExistenceChanged);

  /// 两张存在性表每落定一批探测就 +1。页面自身靠 setState 重建；页面之外、
  /// 却同样按这两张表取图的子树（长按菜单是独立路由，page 的 setState 重建不到它）
  /// 订阅这个计数，探测落定后自己重取图源。
  final ValueNotifier<int> _coverExistsRevision = ValueNotifier<int>(0);

  void _onCoverExistenceChanged() {
    if (!mounted) return;
    _coverExistsRevision.value++;
    setState(() {});
  }

  /// BUG-5253 余项：卡片 build 不在 UI 线程上排序刮削图组 / `jsonDecode` 标签
  /// （[videoSeriesMetaPlan]）、不逐集解析集号（[parsedEpisodeNumbersOf]）。两者都
  /// 按输入键控、在后台 isolate 整批算好：刮削映射 / 合集分组换代时预取
  /// （[_prefetchSeriesPlans] / [_prefetchEpisodeNumbers]），build 只读结果。
  late final BackgroundKeyedDerivation<
    String,
    VideoSeriesMetaInput,
    VideoSeriesMetaPlan
  >
  _seriesPlans =
      BackgroundKeyedDerivation<
        String,
        VideoSeriesMetaInput,
        VideoSeriesMetaPlan
      >(
        compute: videoSeriesMetaPlan,
        inputEquals: videoSeriesMetaInputSame,
        onReady: _onBackgroundDerivationReady,
      );
  late final BackgroundKeyedDerivation<int, List<String>, List<int?>>
  _episodeNumbers = BackgroundKeyedDerivation<int, List<String>, List<int?>>(
    compute: parsedEpisodeNumbersOf,
    inputEquals: _sameStrings,
    onReady: _onBackgroundDerivationReady,
  );

  void _onBackgroundDerivationReady() {
    if (!mounted) return;
    setState(() {});
  }

  /// 本地文件封面图源（回退链用）：已知存在 → [resizedFileImage]；已知不在 / 空 →
  /// null（链继续往后找）；还在探测 → [kPendingCoverImage]（链停下等重建）。零同步 IO。
  ImageProvider? _localFileCover(String? path) {
    final bool? exists = _coverExists.lookupOptional(path);
    if (exists == null) return kPendingCoverImage;
    return exists ? resizedFileImage(File(path!)) : null;
  }

  /// 合集竖版封面的自有层：自有封面 → 原盘竖版盘面图（优先级只在
  /// [collectionOwnCoverCandidates] 写一次），取第一个文件存在的；某一级还在探测
  /// 时停在 [kPendingCoverImage]，不先闪成后面的回退。都没有为 null。
  ImageProvider? _collectionOwnCover(MediaCollectionRow? collection) {
    if (collection == null) return null;
    for (final String path in collectionOwnCoverCandidates(
      collection,
      _mediaImagesByCollection[collection.id],
    )) {
      final ImageProvider? cover = _localFileCover(path);
      if (cover != null) return cover;
    }
    return null;
  }

  Future<_RemoteVideoState?>? _remoteFuture;

  /// 本页实例已尝试接回过的中断下载（视频 id）。见 [_resumeInterruptedRemoteDownloads]。
  final Set<String> _resumeAttempted = <String>{};

  /// 待人工确认身份的作品（stableKey；空 = 不显示提醒条）。用户忽略过的作品
  /// 不在内（引擎侧已剔除）。
  Set<String> _pendingScrapeKeys = const <String>{};

  /// 用户点提醒条「×」那一刻提醒条在提示的作品。只要当前待确认作品都在这里面，
  /// 提醒条就保持收起；冒出一部新的待确认作品就重新亮出来（反馈 Fbchzxuq6f）。
  ///
  /// 只记在本次会话里、不落盘：「×」是「知道了」，不是对这批作品下结论——
  /// 要永久不再提示某部作品（特典这类本来就没有条目的），在待确认队列里逐部
  /// 「忽略」，那里记得住、看得见、能撤销。若「×」直接忽略全部，真正等着认的
  /// 正片也会被一起永久挪出自动补刮。
  Set<String> _dismissedPendingScrapeKeys = const <String>{};

  bool _pendingScrapeInFlight = false;

  /// 批量删除在飞（35YfcYO-zR）：进度对话框挡住了页面，这里再挡一层，快捷键 /
  /// 手柄等绕过遮罩的入口也不能在删除期间再起一轮。
  bool _batchDeleteInFlight = false;

  /// 计数重算在飞时又来了一次请求：在飞那次读到的可能是旧状态（批次结束前那
  /// 一刻），完成后必须再补一次，不能整个吞掉（BUG-3085）。
  bool _pendingScrapeRecountQueued = false;
  _AllVideosLayout _allVideosLayout = _AllVideosLayout.grid;

  /// 当前可用的远端视频来源，按优先级排好（互联 host live 库 > 媒体服务器 > 云盘
  /// 目录，[resolveRemoteVideoSources]），**可以多个并存**（反馈 k5Ey2AglAf：此前
  /// 是「至多一个」，开了 Jellyfin 混排云盘视频就整批消失）。
  ///
  /// 「哪条远端视频归哪个来源」只认 [_remoteSourceOf]：开播 / 下载 / 取封面 / 标记
  /// 已看 / 删除都按条目找回产出它的来源，没有「页面当前的那个来源」。能力差异仍由
  /// 类型系统表达：只有 [RemoteVideoClient]（live）才有流播/字幕/断点，见
  /// [_liveClientOf]。
  List<RemoteVideoSource> _remoteVideoSources = const <RemoteVideoSource>[];

  /// 合集详情按 id 查到的远端成员的归属（库页清单之外的那部分，如 Jellyfin 关掉
  /// 「自动列出」时只按 id 查过的集）。库页清单里的归属在 [_lastRemoteState]。
  final Map<String, RemoteVideoSource> _lookedUpRemoteOwners =
      <String, RemoteVideoSource>{};

  /// 远端视频 [id] 的归属来源；不认识这条（来源已不可用 / 从没列到过）时 null。
  RemoteVideoSource? _remoteSourceOf(String id) =>
      _lastRemoteState?.owners[id] ?? _lookedUpRemoteOwners[id];

  /// [id] 所在来源的 live 能力视图；云盘源在这里是 null。拿不到它的地方**编译期**
  /// 就调不出流播/字幕/断点方法，而不是运行时抛异常。
  RemoteVideoClient? _liveClientOf(String id) {
    final RemoteVideoSource? source = _remoteSourceOf(id);
    return source is RemoteVideoClient ? source : null;
  }

  /// [id] 所在来源的云盘视图；其它源在这里是 null。仅用于云盘独有的动作（流播
  /// client、下载后按资产名取封面，见 [_registerDownloadedCloudVideo]）。
  CloudRemoteVideoClient? _cloudClientOf(String id) {
    final RemoteVideoSource? source = _remoteSourceOf(id);
    return source is CloudRemoteVideoClient ? source : null;
  }

  /// 第一个满足 [T] 能力的当前来源（互联独有的元数据 / 原盘端点等）。
  T? _firstRemoteSourceOf<T extends Object>() {
    for (final RemoteVideoSource source in _remoteVideoSources) {
      if (source is T) return source as T;
    }
    return null;
  }

  /// 远端清单的共享 TTL 缓存（BUG-1180）。与书架 / 首页 dashboard 同一实例
  /// （app 级 provider），切 tab 不再必然重打一轮网络。
  RemoteLibraryCache get _remoteCache => ref.read(remoteLibraryCacheProvider);

  Timer? _remotePositionsReloadDebounce;

  /// 断点变了、还没叠到远端卡上的视频；null = 没有。防抖期间与不在前台期间都攒在这里，
  /// 只攒 uid 不读库，叠的时候只补读这几条（同 [_pendingLibrary]）。
  VideoProgressChange? _remotePositionsDirty;

  Timer? _collectionsReloadDebounce;

  Timer? _scrapePresentationReloadDebounce;

  /// 视频卡片拖放命中注册表：每张 [CardDropZone] 注册自身几何，拖放时按屏幕坐标
  /// 命中查找目标视频卡（字幕外挂到该视频）。范型=VideoBookRow。
  final CardDropRegistry<VideoBookRow> _cardDropRegistry =
      CardDropRegistry<VideoBookRow>();

  /// 批量选择模式（与书架 tab 对齐）。开启后卡片点击切换勾选、长按/拖放禁用，
  /// 底部弹批量操作栏（打标签 / 删除）。视频书是扁平 bookUid（不像书架有
  /// epub `mediaIdentifier` + `srt_` 双类前缀），故选择集直接用 bookUid 字符串。
  /// 与书架 tab 共用的多选状态机（[MediaSelectionController]）：模式位、散卡选中集、
  /// 合集整选集、Shift / 长按扫选的锚点全在里面。下面三个 getter 保留旧字段名，
  /// 让本页几十处读取点原样成立。
  final MediaSelectionController _selection = MediaSelectionController();

  bool get _selectionMode => _selection.active;

  Set<String> get _selectedUids => _selection.looseKeys;

  /// 选中集里的本地条目（裸 bookUid）：组合 / 打标签 / 删除三个本地动作的输入。
  /// BUG-2458：散卡选中集里现在混着远端占位键（[_remoteVideoSelectionKey]）。
  Set<String> get _selectedLocalUids => <String>{
    for (final String key in _selectedUids)
      if (!_isRemoteVideoSelectionKey(key)) key,
  };

  /// 选中集里的远端占位键：批量「下载」的输入。
  Set<String> get _selectedRemoteKeys => <String>{
    for (final String key in _selectedUids)
      if (_isRemoteVideoSelectionKey(key)) key,
  };

  /// 多选态合集整选（块2）：选中合集 id 集，与散卡选中集 [_selectedUids] 并存。
  /// 组合三档判定（块3）与批量解散/删除（块4）都读这两个集。
  Set<int> get _selectedCollectionIds => _selection.collectionIds;

  /// Dual-screen companion (Library tab, Main mode): see
  /// `home_video/companion.part.dart`.
  late final LibraryCompanionHook _companion = _createVideoCompanion();

  /// The video whose menu is open (companion highlight).
  FushiFocusId? _companionPressedId;

  /// [setState] for the companion part (an extension cannot call it).
  void _rebuild(VoidCallback fn) => setState(fn);

  /// 当前可见（过滤后）的本地视频列表，供全选 / 反选用。
  List<VideoBookRow> _visibleVideos = const <VideoBookRow>[];

  // ── 库页派生数据的记忆化（2026-11-22 UI 线程卡顿根治）──────────────────
  //
  // 筛选 / 搜索 / 折叠 / 首页各行都是页面状态的纯派生。页面会因封面回填、刮削
  // 进度、各种 watcher 频繁重建，派生却只在它真正的输入（行列表、映射、筛选档位、
  // 搜索词、分区、远端清单……）换掉时才会变：输入按身份 / 值比较，没变就复用上次
  // 的结果（[DerivationMemo]）。页面状态里的映射一律整张替换、从不原地改，按身份
  // 比较是可靠的。build 方法只读这些结果。

  /// 去掉上锁条目后的本地行（[_unlockedRows]），下面各级派生的共同上游。
  final DerivationMemo<List<VideoBookRow>> _unlockedRowsMemo =
      DerivationMemo<List<VideoBookRow>>();

  /// 标签过滤 → 搜索 → 本地下拉筛选后的本地可见列表（[_buildVideoLibraryBody]）。
  final DerivationMemo<List<VideoBookRow>> _orderedMemo =
      DerivationMemo<List<VideoBookRow>>();

  /// 混排进主网格的远端占位（过筛选）与首页用的未过滤远端占位。
  final DerivationMemo<
    ({List<RemoteVideoInfo> filtered, List<RemoteVideoInfo> home})
  >
  _remoteListsMemo =
      DerivationMemo<
        ({List<RemoteVideoInfo> filtered, List<RemoteVideoInfo> home})
      >();

  /// 「管理合集」页的成员数（未筛选全量的折叠结果）。
  final DerivationMemo<Map<int, int>> _displayCountsMemo =
      DerivationMemo<Map<int, int>>();

  /// 系列墙的折叠 + 组间排序结果。
  final DerivationMemo<List<CollectionGroup<_VideoSlot>>> _seriesGroupsMemo =
      DerivationMemo<List<CollectionGroup<_VideoSlot>>>();

  /// 「全部视频」按当前排序方式排好的本地列表。
  final DerivationMemo<List<VideoBookRow>> _allVideosOrderMemo =
      DerivationMemo<List<VideoBookRow>>();

  /// 首页「继续观看」/「已更新未看」候选。
  final DerivationMemo<List<_HomeContinueItem>> _continueItemsMemo =
      DerivationMemo<List<_HomeContinueItem>>();
  final DerivationMemo<List<_HomeSubscriptionItem>> _subscriptionUpdatesMemo =
      DerivationMemo<List<_HomeSubscriptionItem>>();

  /// 首页「最近添加」行的候选（排好序），以及它的窗口判定下一次翻转的时刻
  /// （epoch 微秒，null = 不会再翻转）：到点前对同一批输入重算结果逐项相同。
  final DerivationMemo<_RecentlyAddedData> _recentlyAddedMemo =
      DerivationMemo<_RecentlyAddedData>();
  int? _recentlyAddedNextChangeMicros;

  /// 上一次读「最近添加」缓存时的时刻：之后若现在早于它，说明系统时钟回拨了。
  int? _recentlyAddedComputedAtMicros;

  /// 按裸 uid 键控的主合集归属 / 组内序（由 [_primaryCollectionByEntry] /
  /// [_memberSortIndex] 整张替换时重建，查询不再逐次拼复合键）。
  final DerivationMemo<Map<String, int>> _collectionIdByUidMemo =
      DerivationMemo<Map<String, int>>();
  final DerivationMemo<Map<String, int>> _sortIndexByUidMemo =
      DerivationMemo<Map<String, int>>();

  Map<String, int> get _collectionIdByUid => _collectionIdByUidMemo.of(
    <Object?>[_primaryCollectionByEntry],
    () => entriesOfKind<int>(_primaryCollectionByEntry, MediaKind.video),
  );

  Map<String, int> get _sortIndexByUid => _sortIndexByUidMemo.of(<Object?>[
    _memberSortIndex,
  ], () => entriesOfKind<int>(_memberSortIndex, MediaKind.video));

  /// 只看文件路径的逐条判据（纯音频 / 路径规则判出的特典），每个路径只算一次。
  /// 随行列表换代清空（同一路径的结论不会变，清空只为不让已删条目的路径常驻）。
  final Map<String, bool> _audioOnlyByPath = <String, bool>{};
  final Map<String, bool> _extraByPath = <String, bool>{};
  List<VideoBookRow>? _pathFactsRows;

  void _syncPathFacts(List<VideoBookRow> rows) {
    if (identical(rows, _pathFactsRows)) return;
    _pathFactsRows = rows;
    _audioOnlyByPath.clear();
    _extraByPath.clear();
  }

  bool _isAudioOnlyPathCached(String path) =>
      _audioOnlyByPath[path] ??= isAudioOnlyMediaPath(path);

  bool _isExtraPathCached(String path) =>
      _extraByPath[path] ??= classifyLocalVideoExtra(path) != null;

  /// 当前渲染成横排行的合集 id 列表（[_buildLocalVideoSlivers] 每帧写入），供
  /// 全选 / 反选把可见合集纳入整选集。
  List<int> _visibleCollectionIds = const <int>[];

  /// 本页合集卡的成员数，发布给「管理合集」页（与卡片「N 卷 / N 项」同源）。
  final CollectionDisplayCounts _collectionDisplayCounts =
      CollectionDisplayCounts();

  /// BUG-994：上次成功的远端视频态。自动刷新/重拉（_remoteFuture 换新→waiting、data
  /// 暂为 null）期间沿用，避免远端占位卡整批闪一下（对称本地 [_library]、书架
  /// `_lastRemoteState`）。失败态不覆盖缓存。
  _RemoteVideoState? _lastRemoteState;

  /// 页外（侧栏速览）复用本页继续观看结果与远端清单的共享口（见 [VideoContinueShare]）。
  late final VideoContinueShare _continueShare;

  /// [_remoteEpisodesMirroredLocally] 的记忆：本地全量列表、远端清单、合集归属表、刮削季号
  /// 四者都按对象身份比对（各自换代都是整体替换），build 期不重复解析文件名。
  List<VideoBookRow>? _mirrorMemoLocal;
  List<RemoteVideoInfo>? _mirrorMemoRemote;
  Map<String, int>? _mirrorMemoCollections;
  Map<String, int>? _mirrorMemoSeasons;
  Set<String> _mirrorMemo = const <String>{};

  /// 条目自动刮削调度器（懒建，随页面 dispose 停）。见 [_maybeAutoScrape]。
  VideoScrapeAutoService? _autoScrape;

  /// 排序交互重设计层次 A：当前排序方式（偏好 `video_sort_mode` 持久化，默认
  /// 最近观看，用户拍板）。旧 `ShelfEntries.sortOrder` 手动权重已废弃不再读取；
  /// 「手动」的顺序存在偏好 `library_manual_order::video`（系列墙与「全部视频」
  /// 共用一份名次表：合集是 `c<id>`、视频是 bookUid）。
  /// 排序方式、手动序与系列归属筛选都现读偏好，不在页面里另存一份：另存的话切配置后
  /// 停在旧值，要等下一次整库重载。
  ShelfSortMode get _sortMode =>
      ShelfSortMode.fromName(appModelNoUpdate.prefsRepo.videoSortModeName);

  /// 「手动」排序的名次表（单元 tieKey → 下标），见 [compareShelfSortKeys]。
  Map<String, int> get _manualRanks => _manualRanksPref.of(
    appModelNoUpdate.prefsRepo.libraryManualOrder(_manualOrderLibrary),
  );
  final DecodedPref<Map<String, int>> _manualRanksPref =
      DecodedPref<Map<String, int>>(decodeShelfManualOrder);

  /// 排序模式（条目菜单「排序」进入，[LibraryReorderHost]）：系列墙 / 「全部视频」
  /// 网格换成拖排网格，触屏按住即拖，底部「完成」退出。
  bool _reordering = false;

  /// 本帧当前分区按排序排好的单元 tieKey：进排序模式时用它给手动序播种。
  List<String> _sortedUnitKeys = const <String>[];

  static const String _manualOrderLibrary = 'video';

  /// P5-A：视频库搜索词（原文，匹配时才归一化）。**刻意不持久化**——下次进
  /// 视频库还挂着上次的搜索词只会让人以为库空了（与书架/游戏库页同一决定）。
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  /// 单行页头的可展开搜索（2026-10-14）：平时是页头里的 🔍，点开整行换成搜索
  /// 栏；搜索词仍是上面的 [_searchQuery]（不落库）。视频首页分区不出搜索。
  late final FushiHeaderSearchController _headerSearch =
      FushiHeaderSearchController(
        textController: _searchController,
        buttonFocusId: const FushiFocusId('video-library-search'),
        hintText: t.library_search,
        fieldKey: const ValueKey<String>('video_search_field'),
        onQueryChanged: (String value) => setState(() => _searchQuery = value),
      );

  /// 层次 C：`'video|<uid>' → 该条目在其主折叠合集里的 sortIndex`（组内序真相源，
  /// 与详情页/播放器 `getCollectionItems` 同源——详情页拖完库页行立即同序）。
  Map<String, int> _memberSortIndex = const <String, int>{};

  /// 统一合集 Phase 4：视频合集字典（id → 行）+ 条目折叠归属（'video|uid' → 最小
  /// collectionId），与 [_memberSortIndex] 同一次 [_loadLibraryMaps] 预取。
  Map<int, MediaCollectionRow> _collectionsById =
      const <int, MediaCollectionRow>{};
  Map<String, int> _primaryCollectionByEntry = const <String, int>{};

  /// 视频来源行（id → 行），与 [_loadLibraryMaps] 同一次预取（目录分组策略本来就要
  /// 这张表）。视频卡菜单用它同步判「重新刮削」画不画（[videoBookHasScrapePlan]），
  /// 不为开菜单多一次查询。
  Map<int, MediaSourceRow> _videoSourcesById = const <int, MediaSourceRow>{};

  /// UI v2 Phase B / v39：最近观看时间（watch-stats max(lastModified)），驱动
  /// 「继续观看 hero」排序与「上次观看」外显。v39 起按 bookUid 键控；迁移遗留
  /// NULL-uid 行按 title 回退。与 [_loadLibraryMaps] 同批预取。
  Map<String, DateTime> _watchAtByUid = const <String, DateTime>{};
  Map<String, DateTime> _legacyWatchAtByTitle = const <String, DateTime>{};

  /// TODO-2486：刮削展示映射（条目年份、合集资料、作品 / 图片、分集剧照、特典、
  /// 媒体图组），与 [_loadLibraryMaps] 同批预取（批量 DAO，无 N+1）；刮削写入之后
  /// 只按 [_scrapeCursor] 以来的增量替换变了的键（[_patchScrapePresentation]）。
  VideoLibraryScrapeMaps _scrapeMaps = VideoLibraryScrapeMaps.empty;

  /// [_scrapeMaps]（以及书架行的标题 / 封面）已与刮削展示日志对齐到的游标：
  /// 此游标之前的全部刮削写入都已反映在页面状态里。null = 还没有整表轮次落地。
  ///
  /// 只进不退：整表轮次落地前先按日志补齐到不低于它（[_catchUpScrapeMaps]），
  /// 增量只在不低于它时落地——页面不会被更旧的快照倒回去。
  VideoScrapeJournalCursor? _scrapeCursor;

  Map<String, int> get _airYearByUid => _scrapeMaps.airYearByUid;
  Map<int, CollectionScrapeMetaRow> get _collectionScrapeMetaById =>
      _scrapeMaps.collectionScrapeMetaById;
  Map<int, VideoMetadataWorkRow> get _metadataWorkByCollection =>
      _scrapeMaps.metadataWorkByCollection;
  Map<String, VideoMetadataWorkRow> get _metadataWorkByBook =>
      _scrapeMaps.metadataWorkByBook;
  Map<int, List<VideoMetadataImageRow>> get _metadataImagesByWork =>
      _scrapeMaps.metadataImagesByWork;

  /// 每个本地视频文件绑定的分集与各集刮削图（`episodeId` 归属），只收至少一集
  /// 带图的文件；主卡按续播点挑集（[_episodeStillProvider]）。
  Map<String, List<VideoFileEpisodeStills>> get _fileEpisodesByBook =>
      _scrapeMaps.fileEpisodesByBook;
  Map<String, int> get _runtimeMinutesByBookUid =>
      _scrapeMaps.runtimeMinutesByBookUid;
  Set<String> get _localExtraBookUids => _scrapeMaps.localExtraBookUids;

  /// 「已更新未看」行：订阅（新 Drift 订阅 + 旧 AniList JSON 订阅）解析到的
  /// 合集 id（[subscribedVideoCollectionIds]），与 [_loadLibraryMaps] 同批预取。
  Set<int> _subscribedCollectionIds = const <int>{};

  /// [_loadLibraryMaps] 的 latest-request-wins 代次（**作废代次**）。全量清理会触发
  /// 一轮新的空快照；清理前已在途的慢查询不得晚到后把旧 AniDB 映射重新写回页面
  /// 状态。每次 [_loadLibraryMaps] 都 +1，代次不符的结果一律在 setState 前丢弃——
  /// 不分首屏与否。
  ///
  /// 只有「外部变更信号」触发的重载（[_loadLibraryMapsKeepingInFlight]）不 +1：
  /// 见该方法。
  int _libraryMapsRequestGeneration = 0;

  /// 映射加载轮次的发起序号（每轮 +1，不分作废与否）与已落地的最大序号。
  ///
  /// 同一作废代次内可能有多轮并存（变更信号不作废在途轮次），它们按发起顺序
  /// 只进不退：发起更早的一轮晚于更新的一轮落地时被丢弃，页面不会倒回更旧的快照。
  int _libraryMapsRequestSequence = 0;
  int _libraryMapsAppliedSequence = 0;

  /// v68 附加图组（media_images）按归属分桶：合集（hero 背景/logo、续播行横卡）
  /// 与散装视频（续播行横卡）。属于 [_scrapeMaps]。
  Map<int, List<MediaImageRow>> get _mediaImagesByCollection =>
      _scrapeMaps.mediaImagesByCollection;
  Map<String, List<MediaImageRow>> get _mediaImagesByBookUid =>
      _scrapeMaps.mediaImagesByBookUid;

  /// TODO-2486：年份 / 看完状态下拉筛选（本地即筛，刻意不持久化——与搜索词同
  /// 一决定：下次进库还挂着上次的筛选只会让人以为库空了）。
  VideoYearFilter _yearFilter = const VideoYearFilter.all();
  VideoWatchStatusFilter _watchStatusFilter = VideoWatchStatusFilter.all;

  /// 归档筛选（已归档 = 删了原件、留下记录与封面）。
  VideoArchiveFilter _archiveFilter = VideoArchiveFilter.all;

  /// 系列归属筛选（只在「全部视频」露出）。「全部视频」把整库逐条平铺，系列的
  /// 每一集都混在里面；这个档位让用户把已归进系列的集数收掉、只看还没成系列的
  /// 散片（反过来也能只看系列内的集）。
  ///
  /// BUG-2835（用户拍板）：默认「非系列」并持久化上次选择（偏好
  /// `video_all_series_filter`）——合集成员已在系列页折成卡，平铺视图默认再铺一遍
  /// 只会把散片淹掉。与年份 / 看完状态「不持久化」的理由不冲突：那两个的默认是
  /// 「全部」，挂着上次的值会让人以为库空了；这一档本身就是常驻默认。
  VideoSeriesFilter get _seriesFilter => videoSeriesFilterFromName(
    appModelNoUpdate.prefsRepo.videoAllSeriesFilterName,
  );

  /// BUG-2835：「全部视频」的媒体类型 / 正片特典 / 来源筛选（本地即筛，与年份 /
  /// 看完状态同样不持久化）。来源 null = 不限。
  VideoMediaTypeFilter _mediaTypeFilter = VideoMediaTypeFilter.all;
  VideoExtrasFilter _extrasFilter = VideoExtrasFilter.all;
  int? _sourceFilter;

  /// 「规格」筛选（多选，2026-10-24 原盘交接第 9 项）：BD / UHD / DVD / 普通文件 +
  /// 4K / HDR。与年份 / 看完状态一样不持久化。
  Set<VideoSpecFilter> _specFilters = const <VideoSpecFilter>{};

  /// 规格筛选含 4K / HDR 时订阅着的规格服务（探测结果陆续回来要重筛）。
  VideoSpecsService? _specsListened;

  /// 规格筛选判过、但规格还没有结论的路径：攒成一批在帧后交给解析器 / 规格服务，
  /// 不在 build 里逐条发 IO。[_specPrimed] 记已经交过的，避免同一路径反复排队。
  final Set<String> _pendingDiscResolve = <String>{};
  final Set<String> _pendingSpecPrime = <String>{};
  final Set<String> _specPrimed = <String>{};

  /// 分组 / 折叠 / 筛选依赖的映射（合集字典、折叠归属、刮削资料、海报…）是否
  /// 已由 [_loadLibraryMaps] 首次落位。只从 false 变 true，此后的重载用旧映射顶住。
  ///
  /// 映射未就位时它们是空 map：合集一个都折不出来（全员散卡）、
  /// [_isCollectionMember] 对**每一条**返回 false、刮削海报全缺——那是「还不知道」，
  /// 不是「都是散片、都没海报」。拿它渲染，首屏就是先铺散卡、映射一到再收拢成合集
  /// 并换海报（BUG-3235，用户实报「视频一块块加载」）；「系列内」档位还会把整墙判空、闪一下
  /// 筛选空态（BUG-2835）。所以三个分区在它为 false 时都只画骨架。
  bool _libraryMapsReady = false;

  /// 系列归属筛选归「全部视频」独有：控件只在那个分区露出，所以别的分区必须恒
  /// 按「全部」过滤——否则同一个 State 被 tab 复用时，上个分区留下的档位会在没有
  /// 任何控件可复位的页面上隐形吃掉条目。
  ///
  /// 有搜索词时不套这一档（用户拍板）：搜「悲愴」要能搜到合集里的曲目，默认的
  /// 「非系列」不该让搜索静默落空。
  ///
  /// 映射未就位时**不**退回「全部」：默认档位是「非系列」后，退回「全部」等于
  /// 每次进页都先铺满整库再缩回散片。未就位期间整页画骨架
  /// （[_buildLibraryMapsPendingSlivers]），既不拿「还不知道」当判据筛，也不闪。
  VideoSeriesFilter get _effectiveSeriesFilter =>
      widget.section == VideoLibrarySection.allVideos &&
          _searchQuery.trim().isEmpty
      ? _seriesFilter
      : VideoSeriesFilter.all;

  /// 媒体类型 / 正片特典 / 来源三档同样只在「全部视频」露出，别的分区恒按「全部」。
  bool get _isAllVideosSection =>
      widget.section == VideoLibrarySection.allVideos;

  VideoMediaTypeFilter get _effectiveMediaTypeFilter =>
      _isAllVideosSection ? _mediaTypeFilter : VideoMediaTypeFilter.all;

  VideoExtrasFilter get _effectiveExtrasFilter =>
      _isAllVideosSection ? _extrasFilter : VideoExtrasFilter.all;

  /// 来源档只在下拉露出（≥2 个来源）且选中的来源还在时生效：来源被删或只剩一个
  /// 时下拉隐藏，残留的选择不能在没有控件可复位的情况下隐形吃掉条目。
  int? get _effectiveSourceFilter =>
      _isAllVideosSection &&
          _videoSourcesById.length >= 2 &&
          _videoSourcesById.containsKey(_sourceFilter)
      ? _sourceFilter
      : null;

  /// 本地条目是不是特典：刮削挂上的本地附件，或路径按 Kodi 目录 / NCOP 等规则
  /// 判成附件（与来源扫描排除特典同一个 [classifyLocalVideoExtra]）。
  bool _isLocalExtra(VideoBookRow book) =>
      _localExtraBookUids.contains(book.bookUid) ||
      _isExtraPathCached(rootRegistry.localPathOrEmpty(book.videoPath));

  /// TODO-2486：横滚行控制器（每行独立，横向偏移在 rebuild 间不串行）。
  final ScrollController _recentRowController = ScrollController();
  final ScrollController _subscriptionRowController = ScrollController();

  @override
  void initState() {
    super.initState();
    _continueShare = ref.read(videoContinueShareProvider);
    // 以下外部订阅 / 监听一律经 StateResourceScope 登记：dispose 与「initState
    // 半途抛错」两条退场路径共用这份撤销清单（BUG-5604）。随 widget 换的几项
    // （didUpdateWidget 里换挂）同槽位重挂，撤销落在挂上时的那个对象上。
    _bindImportDropPort();
    // BUG-4303：本机视频进度变化监听（[VideoProgressStore.changes]，按 uid）。本机远端断点
    // （sweep / 冲突弹窗 / 播放页 / 对端 PUT 写入）变了 → 远端卡的「看到 X」跟着重算。
    // 远端卡的「看到 X」是清单快照与本机库断点取较新（[withLocalRemoteVideoPositions]）；
    // 清单有 TTL 缓存、页面常驻，互联 sweep 落地 host 的新断点或本机刚看完回来时，
    // 只有本机库断点变了——由它驱动重算远端卡，不等清单过期 / 下拉刷新。
    ownSubscription(
      VideoProgressStore.of(
        appModelNoUpdate.database,
      ).changes().listen(_onRemotePositionsChanged),
    );
    // BUG-1699：合集表（MediaCollections / MediaCollectionItems）变更监听。合集
    // 折叠映射（_collectionsById 等）是进页快照，而写入方很多（后台互联/云合集
    // 同步、备份导入、其它页面的合集编辑）——不订阅数据层，host 同步落库的合集
    // 在本页恒散卡，直到下拉刷新或重启。落库常是一批行，经 [_collectionsReloadDebounce]
    // 合并后重载一次映射。
    ownSubscription(
      appModelNoUpdate.database.watchCollectionTablesChanged().listen(
        _onCollectionTablesChanged,
      ),
    );
    // 刮削展示表变化监听。清理 work/identity 时视频 uid 与合集成员都不变，前两条
    // watcher 均不会让系列页重读；单独订阅 canonical/兼容投影，批量写入后防抖刷新。
    ownSubscription(
      appModelNoUpdate.database.watchVideoScrapePresentationChanged().listen(
        _onScrapePresentationChanged,
      ),
    );
    _scrapeBatchWasBusy = widget.scrapeTaskController?.isBusy == true;
    // 三个可选信号随 widget 换：同一槽位再挂先摘旧的（didUpdateWidget 同样写法）。
    _listenScrapeTask();
    _backgroundTasksVisible =
        widget.scrapeTaskController != null &&
        videoBackgroundTasksSummaryOf(widget.scrapeTaskController!).visible;
    // 「已更新未看」行：订阅增删（订阅面板）后重解析订阅→合集映射。新订阅表走
    // Drift 流；旧 AniList JSON 订阅 store 没有表，用它的 revision 通知。入库落
    // 合集那一步已由上面的合集表流覆盖，这里只补「订阅本身变了」。
    // 只要「订阅变了」这个信号，不要行——所以走 *Changed（tableUpdates + 手写
    // controller）而不是裸 drift QueryStream：后者取消订阅时会排 Timer.run，
    // 页面 dispose 后它仍 pending，撞 widget 测试的 !timersPending（BUG-834）。
    ownSubscription(
      appModelNoUpdate.database.watchVideoDownloadSubscriptionsChanged().listen(
        _onCollectionTablesChanged,
      ),
    );
    listenTo(
      widget.libraryRefreshSignal,
      _onLibraryRefreshRequested,
      slot: #libraryRefreshSignal,
    );
    listenTo(
      widget.pendingScrapeChangedSignal,
      _onPendingScrapeChanged,
      slot: #pendingScrapeChangedSignal,
    );
    // BUG-1182：「显示远端条目」开关落在 prefsRepo（独立 ChangeNotifier），不经
    // AppModel 通知，本页不会因它重建 → 门控翻转后既不重取也不重渲染。显式订阅。
    // 用 appModelNoUpdate：initState 里读 appModel 会走 ref.watch，触发
    // 「initState 完成前依赖 InheritedWidget」断言。
    // （门控基线由 initState 末尾 _startBackgroundWork 里的 _loadRemoteVideos()
    // 首帧取数写入 _remoteGateAtLastLoad；监听不会同步触发，先挂后取不丢变化。）
    listenTo(
      ref.read(preferencesRepositoryProvider),
      _onPrefsChangedForRemoteGate,
    );
    // 页头遥控按钮：进页面、回前台、配对清单 / 互联开关变化时重探，build 不探。
    listenTo(
      SyncRepository.fushiClientUrlsRevision,
      _onVideoRemoteConfigChanged,
    );
    listenTo(
      SyncRepository.interconnectEnabledRevision,
      _onVideoRemoteConfigChanged,
    );
    final AppLifecycleListener videoRemoteLifecycle = AppLifecycleListener(
      onResume: _onVideoRemoteConfigChanged,
    );
    onTeardown(videoRemoteLifecycle.dispose);
    // 别处（「同一作品」等）要打开某个视频合集 = 请本页用唯一出口打开
    // （[requestVideoCollectionOpen]）。tab 懒构建时请求先于本页存在，补查一次。
    listenTo(videoCollectionOpenRequest, _onVideoCollectionOpenRequested);
    if (videoCollectionOpenRequest.value != null) {
      schedulePostFrame((_) => _onVideoCollectionOpenRequested());
    }
    assert(() {
      HomeVideoPage.debugRefreshVideos = _refresh;
      return true;
    }());
    // 必须放在最后（BUG-5602）。
    _startBackgroundWork();
  }

  /// 首帧的取数与后台任务，只在 [initState] 的同步装配**全部完成后**才起。
  ///
  /// 生命周期语义：initState 半途抛错时 Flutter 把元素停用
  /// （`_deactivateFailedChildSilently`）却永远不调 [dispose]，`mounted` 也一直是
  /// true——之前起的异步任务因此既不会被 [dispose] 停掉，`mounted` 闸门也挡不住，
  /// 跑完后在停用的元素上 `ref.read` 即断言「deactivated widget's ancestor」
  /// （BUG-5602）。initState 走到这里 = 装配成功、本 State 保证有配对的 dispose，
  /// 这些任务的「随页面 dispose 停」才成立。
  void _startBackgroundWork() {
    // 书库行：库连接级读缓存，任意写入方落库后按 uid 增量到达（BUG-793 / BUG-3610）。
    // 缺封面补抽、内容指纹补算是入库后增强队列的 worker（app 装配处起），
    // 不挂在本页。
    // 书库行：订阅库连接的行读缓存（[VideoLibraryProjection]，按 uid 增量 patch）。
    // 任意入口的入库 / 删除 / 播放断点 / 封面 / 刮削改名都经它到达，本页不再订阅
    // 表级流、不整表重读。
    ownSubscription(
      VideoLibraryProjection.of(appModelNoUpdate.database)
          .watch(differs: anyVideoBookFieldDiffers)
          .listen(_onLibrarySnapshot, onError: _onLibraryError),
    );
    _remoteFuture = _loadRemoteVideos();
    // 首帧就预取分组/排序映射（合集折叠首绘就要 _collectionsById，不能等刷新）。
    _loadLibraryMaps();
    // 条目自动刮削：进页面补刮还没有资料的本地视频（取代旧页头「批量匹配海报」按钮）。
    unawaited(_maybeAutoScrape());
    // 在线补刮 + 待确认提醒（BUG-2199/BUG-2201）。视频 tab 访问过才挂载
    // （HomePage `_visitedKeepAliveTabs`），所以这里就是「首次进入视频页」。
    unawaited(_refreshPendingScrape());
    unawaited(_refreshVideoRemoteTargets());
  }

  /// 接「打开视频合集」请求（[requestVideoCollectionOpen]），用与视频库合集卡同一个
  /// 出口 [_openCollectionDetail] 打开，详情页因此带着本页的远端上下文
  /// （Jellyfin / 互联上「本机没有」的集照常出现、可流播）。
  void _onVideoCollectionOpenRequested() {
    if (!mounted) return;
    final int? collectionId = takeVideoCollectionOpenRequest();
    if (collectionId == null) return;
    unawaited(_openRequestedVideoCollection(collectionId));
  }

  Future<void> _openRequestedVideoCollection(int collectionId) async {
    // 远端来源平时由首轮远端取数（[_loadRemoteVideos]）产出，请求可能先于它到达
    // （tab 刚懒构建、清单还在取）。不等整份清单——Jellyfin 大库全量枚举要几十秒，
    // 切过来干等就像没反应——只按同一条判据解析来源（不发清单请求）就打开；详情页
    // 自己的成员加载经共享 [RemoteLibraryCache] 拿清单，正在取的那一次会被复用。
    // 没有来源时详情页拿不到远端上下文、远端集全被丢弃（「合集为空」）。
    if (_remoteVideoSources.isEmpty && _shouldLoadRemoteVideos) {
      _remoteVideoSources = await _resolveRemoteVideoSources();
    }
    final MediaCollectionRow? collection = await appModelNoUpdate.database
        .getMediaCollectionById(collectionId);
    if (collection == null || !mounted) return;
    _openCollectionDetail(collection);
  }

  // BUG-994：顶层 tab 保活后，切回视频 tab 不再隐式重拉远端 → 远端视频要手动
  // 下拉刷新才出来（与书架 BUG-816 同病）。shell tab 信号监听三件套已收口到
  // BaseModuleTabPageState（shellTab / onTabActivated），切回视频 tab 时自动
  // 重拉一次远端视频（_lastRemoteState 缓存顶住 waiting、不闪屏）。
  @override
  HomeTab get shellTab => HomeTab.video;

  @override
  void onTabActivated() {
    setState(() {
      _remoteFuture = _loadRemoteVideos();
    });
    _applyPendingLibrary();
    _reloadStaleRemotePositions();
    _reloadStaleScrapePresentation();
    unawaited(_refreshVideoRemoteTargets());
    // 切回视频页**不再**重跑在线补刮 / 待确认清单（2026-10 切 tab 卡顿）：那一轮
    // 是「每个来源全库重列 + 逐文件 parseVideoFilename + 逐作品查规范身份」，全压在
    // UI isolate 上，恰好与切 tab 的首帧撞在一起。它要追的变化都有自己的信号，且
    // 这些监听在本页被 Offstage 隐藏时照常在跑：下载 / 导入入库走
    // [_onLibraryUidSetChanged]（BUG-2199 的那条路径）、刮削结果落库走
    // [_onScrapePresentationChanged]、批次结束走 [_onScrapeTaskBusyChanged]。
    // 切 tab 本身不会让待确认数变化。
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _companion.attach(
      context,
      focusChanges: FushiFocusRoot.maybeControllerOf(context),
    );
  }

  /// BUG-3610：本页被盖住（合集详情页 / 播放页）→ 又露出来的边沿，落下被盖住
  /// 期间到达的书库行快照与远端断点。
  @override
  void onShownToUserAgain() {
    _applyPendingLibrary();
    _reloadStaleRemotePositions();
    _reloadStaleScrapePresentation();
  }

  /// 书库行快照到达。首份立即落（首屏）；之后在眼前就落，不在眼前只留最新一份。
  void _onLibrarySnapshot(VideoLibrarySnapshot snapshot) {
    if (!mounted) return;
    _pendingLibrary = snapshot;
    if (_library == null || isShownToUser) _applyPendingLibrary();
  }

  /// 读缓存加载失败（库正在关等，读缓存已记日志）：还没有任何快照时按空库画，不让
  /// 首屏骨架一直转；已有快照就留着旧的（读缓存下次写入 / 下拉刷新时再试）。
  void _onLibraryError(Object error, StackTrace stack) {
    if (!mounted || _library != null || _libraryLoadFailed) return;
    setState(() => _libraryLoadFailed = true);
  }

  /// 把待落的快照落到页面上，并按「变了什么」补做派生：
  /// - uid 集合变了（任意入库 / 删除路径）→ 重载合集等映射、补刮；
  /// - 断点 / 看完时刻变了（任意入口播放、同步回灌）→ 重算「最近观看」；
  /// - 任何行变了 → 已知不存在的封面路径再探一次（抽帧 / 刮削可能刚把文件写到原先
  ///   探过的路径上）。
  void _applyPendingLibrary() {
    final VideoLibrarySnapshot? next = _pendingLibrary;
    if (next == null || !mounted) return;
    _pendingLibrary = null;
    final VideoLibrarySnapshot? previous = _library;
    if (identical(previous, next)) return;
    if (previous != null) _coverExists.revalidateMissing();
    setState(() {
      _library = next;
      _libraryLoadFailed = false;
    });
    if (previous == null) return;
    // 与页面上那份比，不看 [next] 自己相对上一份变了什么：不在眼前期间攒着的快照只留
    // 最新一份，播放每秒一次的断点快照会把中间「入库了一条」那份顶掉。
    if (next.differsFrom(previous, videoBookMembershipDiffers)) {
      _onLibraryUidSetChanged();
    }
    if (next.differsFrom(previous, _watchStateDiffers)) {
      unawaited(_loadWatchRecency());
    }
  }

  /// 断点 / 断点时刻 / 看完时刻变了（「最近观看」与它们同一次播放写下）。新增 / 删除的
  /// 行不算：那由 uid 集合变化重载。
  static bool _watchStateDiffers(VideoBookRow? before, VideoBookRow? after) =>
      before != null &&
      after != null &&
      (before.lastPositionMs != after.lastPositionMs ||
          before.lastPlayedAt != after.lastPlayedAt ||
          before.completedAt != after.completedAt);

  /// BUG-4303：本机远端断点变了。前台 → 防抖后把本机断点重新叠到远端卡上
  /// （[_overlayLocalRemotePositions]）；不在前台 → 只记下是哪些视频，露出来时再叠
  /// （播放页盖着本页时每秒到一次，不读库、不排定时器）。
  void _onRemotePositionsChanged(VideoProgressChange change) {
    if (!mounted) return;
    _remotePositionsDirty = _remotePositionsDirty?.merge(change) ?? change;
    if (!isShownToUser) return;
    _remotePositionsReloadDebounce?.cancel();
    _remotePositionsReloadDebounce = Timer(
      const Duration(milliseconds: 300),
      () {
        if (mounted && isShownToUser) _overlayLocalRemotePositions();
      },
    );
  }

  /// BUG-4303：只把此刻的本机库断点重新叠到当前远端清单上。变的只有断点，所以
  /// 不走 [_loadRemoteVideos] 整轮重载——那会在清单 TTL 过期后重新向 host 要清单、
  /// 重跑合集收养与中断下载扫描（host 侧对端每次上报断点都会触发到这里）。
  ///
  /// 接在当前 [_remoteFuture] 之后叠：在途的整轮重载照常完成、不被丢弃，完成后再叠
  /// 一次。叠加是「取较新时间戳」（[withLocalRemoteVideoPositions]），对已叠过的清单
  /// 重复叠结果不变，所以只叠断点变了的那几条。
  void _overlayLocalRemotePositions() {
    final VideoProgressChange? dirty = _remotePositionsDirty;
    if (dirty == null) return;
    _remotePositionsDirty = null;
    final Future<_RemoteVideoState?>? current = _remoteFuture;
    if (current == null) return;
    setState(() {
      _remoteFuture = current.then(
        (_RemoteVideoState? state) => _withLocalRemotePositions(state, dirty),
      );
    });
  }

  Future<_RemoteVideoState?> _withLocalRemotePositions(
    _RemoteVideoState? state,
    VideoProgressChange dirty,
  ) async {
    if (state == null || state.failed) return state;
    final List<RemoteVideoInfo> touched = <RemoteVideoInfo>[
      for (final RemoteVideoInfo video in state.videos)
        if (dirty.touches(video.id)) video,
    ];
    if (touched.isEmpty) return state;
    final Map<String, RemoteVideoInfo> byId = <String, RemoteVideoInfo>{
      for (final RemoteVideoInfo video in await _withRemoteVideoPositions(
        touched,
        state.owners,
      ))
        video.id: video,
    };
    return state.copyWithVideos(<RemoteVideoInfo>[
      for (final RemoteVideoInfo video in state.videos) byId[video.id] ?? video,
    ]);
  }

  /// 给远端卡叠上断点（BUG-4303 / BUG-4436）：互联 host 走三方判定，其余取清单
  /// 快照与本机库断点的较新者。基线按来源取，所以按归属来源分组各叠一次，再按
  /// [videos] 原顺序拼回。
  Future<List<RemoteVideoInfo>> _withRemoteVideoPositions(
    List<RemoteVideoInfo> videos,
    Map<String, RemoteVideoSource> owners,
  ) async {
    final Map<String, RemoteVideoInfo> byId = <String, RemoteVideoInfo>{};
    for (final MapEntry<RemoteVideoSource, List<RemoteVideoInfo>> group
        in groupRemoteVideosBySource(
          videos,
          (String id) => owners[id],
        ).entries) {
      for (final RemoteVideoInfo video in await withLocalRemoteVideoPositions(
        appModelNoUpdate.database,
        group.value,
        threeWay: await remoteVideoCardBaselines(
          appModelNoUpdate.database,
          group.key,
        ),
      )) {
        byId[video.id] = video;
      }
    }
    return <RemoteVideoInfo>[
      for (final RemoteVideoInfo video in videos) byId[video.id] ?? video,
    ];
  }

  /// 露出来时补叠被推迟的本机远端断点（没有推迟的就什么都不做）。
  void _reloadStaleRemotePositions() {
    if (!mounted) return;
    _overlayLocalRemotePositions();
  }

  /// 刮削任务控制器不是 Flutter [Listenable]，手挂 + 同槽位登记撤销：换控制器时
  /// 先摘旧的（BUG-5604）。
  void _listenScrapeTask() {
    final VideoSourceScrapeTaskController? task = widget.scrapeTaskController;
    if (task == null) {
      releaseSlot(#scrapeTaskController);
      return;
    }
    task.addListener(_onScrapeTaskBusyChanged);
    onTeardown(
      () => task.removeListener(_onScrapeTaskBusyChanged),
      slot: #scrapeTaskController,
    );
  }

  /// 拖放端口同样随 widget 换：先取局部再登记撤销，撤销时摘的是挂上时的那个。
  void _bindImportDropPort() {
    final VideoLibraryDropPort? port = widget.importDropPort;
    if (port == null) {
      releaseSlot(#importDropPort);
      return;
    }
    port.attach(_importSurfaceDrop);
    onTeardown(() => port.detach(_importSurfaceDrop), slot: #importDropPort);
  }

  @override
  void didUpdateWidget(covariant HomeVideoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.scrapeTaskController,
      widget.scrapeTaskController,
    )) {
      _listenScrapeTask();
      _scrapeBatchWasBusy = widget.scrapeTaskController?.isBusy == true;
      _backgroundTasksVisible =
          widget.scrapeTaskController != null &&
          videoBackgroundTasksSummaryOf(widget.scrapeTaskController!).visible;
    }
    if (oldWidget.pendingScrapeChangedSignal !=
        widget.pendingScrapeChangedSignal) {
      listenTo(
        widget.pendingScrapeChangedSignal,
        _onPendingScrapeChanged,
        slot: #pendingScrapeChangedSignal,
      );
    }
    if (!identical(oldWidget.importDropPort, widget.importDropPort)) {
      _bindImportDropPort();
    }
    if (oldWidget.libraryRefreshSignal == widget.libraryRefreshSignal) return;
    listenTo(
      widget.libraryRefreshSignal,
      _onLibraryRefreshRequested,
      slot: #libraryRefreshSignal,
    );
  }

  @override
  void dispose() {
    _continueShare.clearOwner(this);
    _companion.dispose();
    _collectionDisplayCounts.dispose();
    _coverExists.dispose();
    _remoteCoverExists.dispose();
    _coverExistsRevision.dispose();
    _seriesPlans.dispose();
    _episodeNumbers.dispose();
    _specsListened?.removeListener(_onVideoSpecsChangedForFilter);
    _headerSearch.dispose();
    _searchController.dispose();
    _recentRowController.dispose();
    _subscriptionRowController.dispose();
    _libraryUidSetRefreshTimer?.cancel();
    _remotePositionsReloadDebounce?.cancel();
    _collectionsReloadDebounce?.cancel();
    _scrapePresentationReloadDebounce?.cancel();
    _autoScrape?.dispose();
    assert(() {
      HomeVideoPage.debugRefreshVideos = null;
      return true;
    }());
    super.dispose();
  }

  /// BUG-793：书库 uid 集合变了（任意入库 / 删除路径）。行本身已由读缓存带到；
  /// 这里只重载依赖「库里有哪些视频」的映射（合集折叠等）并补刮新书。
  void _onLibraryUidSetChanged() {
    // 文件夹扫描是逐条落库（每条之间还隔着一次抽帧），几百个文件就是几百次集合
    // 变化；每次都重载全部映射 + 重算待确认队列，手机上导入期间整页持续卡顿。
    // 这里按最小间隔节流：首个变化立即刷，其后的合并到间隔末尾再刷一次（尾沿
    // 兜底，最后落库的那几条不会漏）。
    final DateTime now = DateTime.now();
    final DateTime? last = _lastLibraryUidSetRefreshAt;
    if (last == null || now.difference(last) >= _libraryUidSetRefreshInterval) {
      _lastLibraryUidSetRefreshAt = now;
      _refreshAfterLibraryUidSetChanged();
      return;
    }
    if (_libraryUidSetRefreshTimer != null) return; // 尾沿已排队。
    _libraryUidSetRefreshTimer = Timer(
      _libraryUidSetRefreshInterval - now.difference(last),
      () {
        _libraryUidSetRefreshTimer = null;
        _lastLibraryUidSetRefreshAt = DateTime.now();
        _refreshAfterLibraryUidSetChanged();
      },
    );
  }

  void _refreshAfterLibraryUidSetChanged() {
    if (!mounted) return;
    // 不作废在途轮次（[_loadLibraryMapsKeepingInFlight]，BUG-3235 审查）。
    _loadLibraryMapsKeepingInFlight();
    // 集合真变了 = 有新视频入库（任意导入路径）：给新书补刮条目资料。挂在这里而
    // 不是 _refresh 里，因为 _refresh 还被改标签/删除/播放返回等触发，那些不带来
    // 需要刮削的新书。
    unawaited(_maybeAutoScrape());
    // 同一个信号也喂在线补刮：内置下载管线 import 落库走的就是这条 uid 流，
    // 用户停在视频页不动也能等到资料补上，不必切走再切回或重启（BUG-2199）。
    unawaited(_refreshPendingScrape());
  }

  /// [_onLibraryUidSetChanged] 重载映射的最小间隔。
  static const Duration _libraryUidSetRefreshInterval = Duration(seconds: 1);
  DateTime? _lastLibraryUidSetRefreshAt;
  Timer? _libraryUidSetRefreshTimer;

  void _onLibraryRefreshRequested() {
    if (mounted) _refresh();
  }

  /// 忽略 / 撤销忽略只改待确认清单，不改库：只读重算提醒条，不整页刷新、不补刮。
  void _onPendingScrapeChanged() {
    if (mounted) unawaited(_refreshPendingScrapeCount());
  }

  /// BUG-1699：合集表写入回调。同步/导入常是一批行连写，300ms 合并窗口后重载
  /// 一次折叠映射（自带 setState，映射换新后网格自动重组）。
  ///
  /// 这是外部变更信号（扫描逐条 addToCollection 期间约每 300 ms 一次），走不作废
  /// 在途轮次的 [_loadLibraryMapsKeepingInFlight]；页面自己删 / 并合集的动作另有
  /// 作废式刷新。
  void _onCollectionTablesChanged(void _) {
    _collectionsReloadDebounce?.cancel();
    _collectionsReloadDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _loadLibraryMapsKeepingInFlight();
    });
  }

  /// 刮削批次进行中，展示层表变化的整页重载最小间隔。
  ///
  /// 批次里每部作品要写好几轮（run 表进度、作品/分集/图片、sidecar 账本），相邻
  /// 两次写入常隔几百毫秒到几秒（AniDB 限流），300 ms 尾沿防抖挡不住——每次重载
  /// 又是书架全表 + 十几张映射表 + 封面自愈，批次期间就成了持续掉帧。批次中改成
  /// 定距节流（不重置计时，结果仍会逐步出现），批次结束由
  /// [_onScrapeTaskBusyChanged] 补一次完整刷新。
  static const Duration _scrapeBatchReloadInterval = Duration(seconds: 2);

  bool _scrapeBatchWasBusy = false;

  /// 本页不在眼前（上面压着播放页 / 详情页，或停在别的 tab）时到达的刮削展示
  /// 变化：只记一笔，露出来再补（拍板 design-nmv-video16-scrape-refresh ①）。
  /// 播放期间刮削批次照跑，库页每 2 s 一轮的重算用户一帧都看不到，却占着 UI
  /// isolate，盖在上面的播放页会掉帧（与 BUG-4895 同理）。
  _ScrapePresentationStale _scrapePresentationStale =
      _ScrapePresentationStale.none;

  /// 增量刷新单飞：在途时再来的请求合并成在途结束后再跑一轮。
  bool _scrapePatchInFlight = false;
  bool _scrapePatchQueued = false;

  /// 增量涉及的键多于此数时直接整表重读（全量清理一次碰到全库，逐键分块重读
  /// 反而比十几张全表查询更慢）。
  static const int _scrapePatchMaxKeys = 500;

  void _markScrapePresentationStale(_ScrapePresentationStale stale) {
    if (stale.index > _scrapePresentationStale.index) {
      _scrapePresentationStale = stale;
    }
  }

  /// 露出来时补做被推迟的刮削展示刷新（没有推迟的就什么都不做）。
  void _reloadStaleScrapePresentation() {
    if (!mounted || !isShownToUser) return;
    final _ScrapePresentationStale stale = _scrapePresentationStale;
    _scrapePresentationStale = _ScrapePresentationStale.none;
    switch (stale) {
      case _ScrapePresentationStale.none:
        return;
      case _ScrapePresentationStale.changed:
        _reloadAfterScrapePresentationChanged();
      case _ScrapePresentationStale.batchFinished:
        _refreshAfterScrapeBatch();
    }
  }

  void _onScrapePresentationChanged(void _) {
    if (!isShownToUser) {
      _scrapePresentationReloadDebounce?.cancel();
      _markScrapePresentationStale(_ScrapePresentationStale.changed);
      return;
    }
    if (widget.scrapeTaskController?.isBusy == true) {
      if (_scrapePresentationReloadDebounce?.isActive == true) return;
      _scrapePresentationReloadDebounce = Timer(
        _scrapeBatchReloadInterval,
        _reloadAfterScrapePresentationChanged,
      );
      return;
    }
    _scrapePresentationReloadDebounce?.cancel();
    _scrapePresentationReloadDebounce = Timer(
      const Duration(milliseconds: 300),
      _reloadAfterScrapePresentationChanged,
    );
  }

  void _reloadAfterScrapePresentationChanged() {
    if (!mounted) return;
    if (!isShownToUser) {
      _markScrapePresentationStale(_ScrapePresentationStale.changed);
      return;
    }
    // 只重读变了的作品（[_patchScrapePresentation]），不再整表重读重算。
    unawaited(_patchScrapePresentation());
    // 批次中待确认清单（每次都要全来源重新规划 + 逐作品查身份）留给批次结束那一次。
    if (widget.scrapeTaskController?.isBusy == true) return;
    // 刚确认完一个作品的身份，提醒条上的数字要跟着掉下去。只读重算：这里的
    // 触发源就是刮削写入（含补刮批次自己的），不能再发起补刮（BUG-3072）。
    unawaited(_refreshPendingScrapeCount());
  }

  /// 批次忙 → 闲：补一次完整刷新（节流窗口里最后的写入、封面回填、待确认数）。
  void _onScrapeTaskBusyChanged() {
    _syncBackgroundTasksVisible();
    final bool busy = widget.scrapeTaskController?.isBusy == true;
    if (busy == _scrapeBatchWasBusy) return;
    _scrapeBatchWasBusy = busy;
    if (busy) return;
    _scrapePresentationReloadDebounce?.cancel();
    _scrapePresentationReloadDebounce = null;
    if (!mounted) return;
    if (!isShownToUser) {
      _markScrapePresentationStale(_ScrapePresentationStale.batchFinished);
      return;
    }
    _refreshAfterScrapeBatch();
  }

  /// 批次结束的兜底：映射整表重读一次（作废式）+ 待确认数。批次中的增量已经让
  /// 页面跟上了，这一轮兜的是节流窗口尾巴。
  void _refreshAfterScrapeBatch() {
    _refresh();
    unawaited(_refreshPendingScrapeCount());
  }

  /// 刮削写入后的增量刷新：按 [_scrapeCursor] 以来的日志只重读变了的作品 / 视频 /
  /// 合集，替换 [_scrapeMaps] 里这些键。书架行（刮削改写的标题 / 封面）由书库行读
  /// 缓存按 uid 带到，这里不碰。
  ///
  /// 不作废在途的整表轮次（那会丢掉它们带的合集 / 来源等其余映射），但清理不变式
  /// 照旧成立：整表轮次落地前先按日志补齐（[_catchUpScrapeMaps]），清理之前发起、
  /// 清理之后才落地的旧轮带不回已清掉的资料。
  Future<void> _patchScrapePresentation() async {
    if (_scrapePatchInFlight) {
      _scrapePatchQueued = true;
      return;
    }
    final VideoScrapeJournalCursor? since = _scrapeCursor;
    if (since == null) {
      // 首轮整表还没落地：它落地前自己会按日志补齐。首轮失败（游标一直没有）时
      // 退回整表重读。
      if (_libraryMapsReady) _refresh();
      return;
    }
    _scrapePatchInFlight = true;
    try {
      await _patchScrapePresentationFrom(since);
    } finally {
      _scrapePatchInFlight = false;
      if (_scrapePatchQueued && mounted) {
        _scrapePatchQueued = false;
        unawaited(_patchScrapePresentation());
      }
    }
  }

  Future<void> _patchScrapePresentationFrom(
    VideoScrapeJournalCursor since,
  ) async {
    final int requestGeneration = _libraryMapsRequestGeneration;
    final AppModel appModel = ref.read(appProvider);
    final FushiDatabase db = appModel.database;
    final VideoScrapePresentationDelta? delta = await db
        .readVideoScrapePresentationDelta(since);
    if (!mounted) return;
    if (delta == null || delta.keyCount > _scrapePatchMaxKeys) {
      // 日志重装过 / 被裁掉（增量不完整），或增量比整表还大：整表重读。
      _refresh();
      return;
    }
    if (delta.isEmpty) {
      // 只有与库页无关的写入（如刮削进度表）：不重读、不重建。
      if (_scrapeCursor == since) _scrapeCursor = delta.cursor;
      return;
    }
    final Future<VideoScrapePresentationRows> rowsF = db
        .getVideoScrapePresentationRows(delta);
    final Future<Set<int>?> subscribedF =
        delta.identitiesChanged || delta.workIds.isNotEmpty
        ? _loadSubscribedCollectionIds(
            db,
            appModel,
            _collectionsById.values.toList(growable: false),
          )
        : Future<Set<int>?>.value();
    await Future.wait<Object?>(<Future<Object?>>[rowsF, subscribedF]);
    final VideoScrapePresentationRows rows = await rowsF;
    final Set<int>? subscribed = await subscribedF;
    if (!mounted || requestGeneration != _libraryMapsRequestGeneration) return;
    final VideoScrapeJournalCursor? current = _scrapeCursor;
    // 期间已有更新的整表轮次 / 增量落地（游标越过这批增量）：本批全是旧数据。
    if (current == null ||
        current.epoch != delta.cursor.epoch ||
        current.seq > delta.cursor.seq) {
      return;
    }
    setState(() {
      _scrapeMaps = _scrapeMaps.patched(delta, rows);
      _scrapeCursor = delta.cursor;
      if (subscribed != null) _subscribedCollectionIds = subscribed;
    });
    _prefetchSeriesPlans();
  }

  /// 整表轮次落地前按刮削展示日志补齐：[cursor] 之后的写入由增量重读覆盖到
  /// [maps] 上，直到不低于页面当前游标。返回补齐后的映射与游标。
  ///
  /// 这是「清理写入后旧轮不得落地」在非作废式轮次上的保证：清理之前发起的轮次
  /// 读到的旧资料，在落地前就被清理碰到的键的当前状态覆盖掉。
  Future<(VideoLibraryScrapeMaps, VideoScrapeJournalCursor)> _catchUpScrapeMaps(
    FushiDatabase db,
    VideoLibraryScrapeMaps maps,
    VideoScrapeJournalCursor cursor,
  ) async {
    VideoLibraryScrapeMaps out = maps;
    VideoScrapeJournalCursor at = cursor;
    while (true) {
      final VideoScrapePresentationDelta? delta = await db
          .readVideoScrapePresentationDelta(at);
      if (delta == null) {
        // 日志在这一轮途中重装 / 裁掉：增量已不完整，按整表结果重新起算。
        // 整表本身是在重装之后才落地的最新快照（重装只发生在连接重开时，那时
        // 页面会被整体重建），从新日志的当前尾部起算即可。
        at = await db.videoScrapePresentationJournalCursor();
        break;
      }
      if (!delta.isEmpty) {
        out = out.patched(
          delta,
          await db.getVideoScrapePresentationRows(delta),
        );
      }
      at = delta.cursor;
      final VideoScrapeJournalCursor? current = _scrapeCursor;
      if (current == null ||
          current.epoch != at.epoch ||
          current.seq <= at.seq) {
        break;
      }
    }
    return (out, at);
  }

  /// 卡片 / 合集长按菜单里给不给「选择」：首页分区（横滚行、Hero）没有可勾选的
  /// 格（[_registerNoSelectableCards]），从那里进多选只会得到一个选中项看不见、
  /// 全选无物可选的空多选态——与页头「⋯」里的「选择」同一道门（非首页才有）。
  bool get _cardMenuOffersSelect => widget.section != VideoLibrarySection.home;

  /// 页头「后台任务」按钮出没跟着任务走（有任务才出现）：可见性翻转时重建页头。
  /// 进度与数量由按钮自己订阅控制器重画，这里只管出现 / 消失。
  bool _backgroundTasksVisible = false;

  void _syncBackgroundTasksVisible() {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    final bool visible =
        controller != null && videoBackgroundTasksSummaryOf(controller).visible;
    if (visible == _backgroundTasksVisible) return;
    if (!mounted) return;
    setState(() => _backgroundTasksVisible = visible);
  }

  /// 刷新库页。默认只刷**本地**分组映射（书库行由读缓存自己跟上）；远端互联清单
  /// 不因本地播放/导入/标签变化而改变，故不重拉，避免「看完视频返回→远端卡整片闪空
  /// 重新加载」（远端那层 FutureBuilder 无缓存顶值，future 一换即清空重拉）。
  /// 只有真正改变远端来源的路径（[_openManageSources]）才传 `remote: true` 重拉清单；
  /// 用户主动刷新走下拉 [_pullToRefresh]。
  void _refresh({bool remote = false}) {
    if (remote) setState(() => _remoteFuture = _loadRemoteVideos());
    _loadLibraryMaps();
  }

  /// 下拉刷新 = **手动同步**：先跑一遍云备份 / 互联同步，再强制重拉远端视频列表 + 本地
  /// 列表，await 全程完成后指示器才收起。
  ///
  /// 顶层 tab 保活（[HomePage] 的 `_keepAliveTabs`）后，切回视频 tab 不再隐式重拉远端，
  /// 故给用户一个**显式**强制刷新入口——别的设备新上传的互联视频，不重启 app 也能刷出来。
  ///
  /// 同步排在重读列表**之前**：同步会往本地库里落新视频和观看进度，先刷列表就会漏掉
  /// 本次同步的产物。没配同步后端或同步模块关掉时 [runPullToRefreshSync] 直接返回 notConfigured
  /// 且不弹提示，退化成纯列表刷新——与加同步之前的行为一字不差。
  /// [_loadRemoteVideos] 内部吞异常返回 `failed:true`，await 不会抛，指示器必定收起
  /// （客户端 [listRemoteVideos] 已用 listTimeout 封顶，host 卡响应也不会无限转圈）。
  /// 显式刷新失败时给一个可见 SnackBar（带原因），避免「看不到远端视频却不知为何」。
  Future<void> _pullToRefresh() async {
    // 同步模块门在 [runPullToRefreshSync] 里：模块关掉时只剩重拉列表。
    await runPullToRefreshSync(
      context: context,
      appModel: ref.read(appProvider),
    );
    if (!mounted) return;
    // 显式下拉 = 用户要最新的：强制穿透 [RemoteLibraryCache] 的 TTL（BUG-1180）。
    final Future<_RemoteVideoState?> remote = _loadRemoteVideos(
      forceRefresh: true,
    );
    if (mounted) setState(() => _remoteFuture = remote);
    _loadLibraryMaps();
    // BUG-1564：显式下拉 = 用户要「重新获取」——抽帧失败的封面作业放回队列再试一次
    // （自动路径仍被失败记账拦住：文件不变就不再白烧 ffmpeg）。
    unawaited(
      retryFailedLibraryEnrichment(
        appModelNoUpdate.database,
        unitType: EnrichmentUnitType.video,
        kind: EnrichmentJobKind.cover,
      ),
    );
    final _RemoteVideoState? state = await remote;
    if (!mounted) return;
    if (state != null && state.anyFailed) {
      // 只给用户一句本地化、可执行的友好提示；原始异常（TimeoutException /
      // SocketException 等开发者文本）绝不进 UI，只留在下方 debugPrint 供排查。
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_video_list_failed)));
    }
  }

  /// 页头刷新按钮是否正在跑（BUG-2567）。
  ///
  /// 下拉刷新的进度由 [RefreshIndicator] 自己画；页头按钮没有那层指示器，媒体
  /// 服务器全库枚举又动辄几十秒，不标 busy 就是「按下去毫无反应、于是连按五次
  /// 发五轮枚举」。
  bool _headerRefreshBusy = false;

  /// 页头刷新按钮的动作：与下拉刷新**同一条** [_pullToRefresh]，只多一层 busy 记账。
  ///
  /// 刻意不另写一套刷新逻辑——两个入口一旦各走各的，手动同步、TTL 穿透、封面回填
  /// 记账清空这三件事迟早在其中一边漏掉。
  Future<void> _refreshFromHeader() async {
    if (_headerRefreshBusy) return;
    setState(() => _headerRefreshBusy = true);
    try {
      await _pullToRefresh();
    } finally {
      if (mounted) setState(() => _headerRefreshBusy = false);
    }
  }

  /// 一次性预取库页排序/分组所需映射：合集字典、折叠归属、组内 sortIndex、
  /// watch-stats 最近观看，外加偏好里的排序方式。
  /// [_loadWatchRecency] 的记代，与 [_libraryMapsRequestGeneration] 相互独立。
  int _watchRecencyRequestGeneration = 0;

  /// 作废式重载：此前在途的轮次全部作废（代次 +1）。凡是页面自己做了会让旧快照
  /// **变错**的写入（清理刮削记录、删除、合并、改归属…）以及默认的 [_refresh]
  /// 都走这里。
  Future<void> _loadLibraryMaps() async {
    final int requestGeneration = ++_libraryMapsRequestGeneration;
    await _runLibraryMapsRound(requestGeneration);
  }

  /// 外部变更信号（uid 集合变化、合集表写入）触发的重载：沿用当前代次，
  /// **不作废在途轮次**。
  ///
  /// BUG-3235 审查：扫描 / 导入期间 uid 流约每秒、合集表约每 300 ms 发一次信号。
  /// 若每个信号都作废在途轮次，大库上一轮全表查询慢于信号
  /// 间隔时每一轮都在落地前被下一轮作废——首屏门永远打不开（整页一直骨架），
  /// 就位后映射也整个扫描期间不更新。这类信号只说明「库里多了 / 少了东西，需要
  /// 再读一轮更新的」，在途轮次读到的是更旧但自洽的快照，不是被清理作废的数据：
  /// 它照常落地，紧跟的新一轮按发起序号覆盖它（序号只进不退，见
  /// [_libraryMapsAppliedSequence]）。
  ///
  /// 刮削表变更**不走这里**，也不整表重读：按刮削展示日志只重读变了的作品
  /// （[_patchScrapePresentation]，拍板 design-nmv-video16-scrape-refresh）。只有
  /// 批次结束的补刷是作废式整表轮次。
  ///
  /// 清理不变式不受影响：页面自己的清理动作之后走作废式 [_loadLibraryMaps]，一旦
  /// 请求，清理前发起的所有轮次——包括这里沿用旧代次的——都因代次不符被拒；别处
  /// 发起的清理由日志记下碰到的键，任何整表轮次落地前都先按日志补齐
  /// （[_catchUpScrapeMaps]），清理前发起的旧轮带不回已清掉的资料。
  Future<void> _loadLibraryMapsKeepingInFlight() =>
      _runLibraryMapsRound(_libraryMapsRequestGeneration);

  Future<void> _runLibraryMapsRound(int requestGeneration) async {
    // 库里多了东西：开了「导入后自动 AI 整理」时去抖后交 AI（门在 runner；扫描期间
    // 每秒都来一次信号，去抖把它推到扫描结束后）。
    scheduleAutomaticLibraryOrganize(CollectionShelfDomain.video);
    try {
      await _loadLibraryMapsInner(requestGeneration);
    } catch (_) {
      // 失败也要标记「这一轮加载结束了」。只在成功路径置位的话，DB 一出错
      // [_libraryMapsReady] 就永远为 false，系列归属档位**永久静默失效**——chip
      // 照常显示用户选的档位，却什么都不筛。宁可让它按（空的）映射生效：
      // 「系列内」筛出空墙，不对劲是看得见的、用户能自己切回「全部」，也好过
      // 「看起来选了、其实没生效」。异常照常上抛，不吞。
      if (mounted && requestGeneration == _libraryMapsRequestGeneration) {
        setState(() => _libraryMapsReady = true);
      }
      rethrow;
    }
  }

  /// 「从播放器返回」专用的窄刷新：书库行（断点 / 完成时刻）由读缓存自己带到，
  /// 这里只重取「最近观看」投影（[StudyClock] 写的 `study_segments` 不在
  /// 书库行里）。合集、来源、刮削资料等映射播放页一行都不写，不重算。
  void _refreshAfterPlayback() => unawaited(_loadWatchRecency());

  /// 只重取「最近观看」投影（播放返回、书库行断点变化时）。
  ///
  /// 与 [_loadLibraryMapsInner] 各自记代（generation），互不取消：全量重载在途时
  /// 发起窄重载不会把前者的结果丢掉（那会让其余十几个映射永远停在旧值）。两条路径
  /// 取的是同一个 [loadVideoWatchRecency]（共享事实面上的唯一投影），后落地者覆盖
  /// 前者是等价的。
  Future<void> _loadWatchRecency() async {
    final int requestGeneration = ++_watchRecencyRequestGeneration;
    final VideoWatchRecency recency = await loadVideoWatchRecency(
      ref.read(appProvider).database,
    );
    if (!mounted || requestGeneration != _watchRecencyRequestGeneration) return;
    setState(() {
      _watchAtByUid = recency.byUid;
      _legacyWatchAtByTitle = recency.legacyByTitle;
    });
  }

  Future<void> _loadLibraryMapsInner(int requestGeneration) async {
    final int requestSequence = ++_libraryMapsRequestSequence;
    final AppModel appModel = ref.read(appProvider);
    final FushiDatabase db = appModel.database;
    _rehomeMaterializedSeriesRanks();
    // 刮削展示日志游标先于全表查询取：下面读到的快照至少包含它之前的全部刮削
    // 写入，之后的由落地前的补齐覆盖（[_catchUpScrapeMaps]）。
    final VideoScrapeJournalCursor scrapeCursor = await db
        .videoScrapePresentationJournalCursor();
    // 十三个全表查询互不依赖：一次全部发出去，让 Drift 的后台执行器流水线化，
    // 而不是每个都等上一个的往返回来再发下一个（合集行要等最后一个落地才能画）。
    // 先 Future.wait 挂上监听，某个查询失败时其余错误不会成为无人接的未处理异常。
    final Future<List<MediaCollectionRow>> collectionsF = db
        .getAllMediaCollections();
    final Future<List<VideoBookRow>> folderBooksF = VideoLibraryProjection.of(
      db,
    ).rows();
    final Future<List<MediaSourceRow>> folderSourcesF = db
        .getMediaSourcesByKind('video');
    // 折叠归属 + 组内序：后台 isolate 里读库套策略，不把成员行搬进 UI isolate
    // （见 [loadVideoLibraryMembership]）。
    final Future<VideoLibraryMembership> membershipF = folderBooksF.then(
      (List<VideoBookRow> books) =>
          loadVideoLibraryMembership(db, books: books),
    );
    final Future<VideoWatchRecency> recencyF = loadVideoWatchRecency(db);
    // 刮削展示映射（九个查询）：同批发出，聚合与增量共用 [VideoLibraryScrapeMaps]。
    final Future<VideoLibraryScrapeMaps> scrapeMapsF =
        VideoLibraryScrapeMaps.load(db);
    await Future.wait<Object?>(<Future<Object?>>[
      collectionsF,
      folderBooksF,
      folderSourcesF,
      membershipF,
      recencyF,
      scrapeMapsF,
    ]);
    final List<MediaCollectionRow> collections = await collectionsF;
    final List<MediaSourceRow> videoSources = await folderSourcesF;
    // 层次 C：条目在其主折叠合集里的 sortIndex（只记归属合集的行——一条目属多
    // 合集时行内序跟随折叠归属，与 primaryMap 同口径），不逐合集 N+1。
    final VideoLibraryMembership membership = await membershipF;
    final Map<String, int> primaryMap = membership.primary;
    final Map<String, int> memberSortIndex = membership.memberSortIndex;
    // 最近观看：共享事实面上的唯一投影（Profile 隔离、legacy 可见性、v39 前
    // NULL-uid 行按标题回退都在投影里），与窄重载 / 速览 / 首页同一份。
    final VideoWatchRecency recency = await recencyF;
    final Map<String, DateTime> watchByUid = recency.byUid;
    final Map<String, DateTime> legacyByTitle = recency.legacyByTitle;
    final Set<int> subscribedCollectionIds = await _loadSubscribedCollectionIds(
      db,
      appModel,
      collections,
    );
    // 落地前按日志补齐刮削展示映射（见 [_catchUpScrapeMaps]）。
    final (
      VideoLibraryScrapeMaps scrapeMaps,
      VideoScrapeJournalCursor caughtUpCursor,
    ) = await _catchUpScrapeMaps(
      db,
      await scrapeMapsF,
      scrapeCursor,
    );
    if (!mounted || requestGeneration != _libraryMapsRequestGeneration) return;
    // 同一代次内只进不退：发起更早的一轮晚于更新的一轮落地时丢弃。
    if (requestSequence < _libraryMapsAppliedSequence) return;
    setState(() {
      _libraryMapsAppliedSequence = requestSequence;
      _memberSortIndex = memberSortIndex;
      _collectionsById = <int, MediaCollectionRow>{
        for (final MediaCollectionRow c in collections) c.id: c,
        // 媒体服务器剧名临时分组（负 id，BUG-5601）：与真合集同一张字典折叠。
        ...membership.virtualCollections,
      };
      _primaryCollectionByEntry = primaryMap;
      _videoSourcesById = <int, MediaSourceRow>{
        for (final MediaSourceRow source in videoSources) source.id: source,
      };
      _libraryMapsReady = true;
      _watchAtByUid = watchByUid;
      _legacyWatchAtByTitle = legacyByTitle;
      _scrapeMaps = scrapeMaps;
      _scrapeCursor = caughtUpCursor;
      _subscribedCollectionIds = subscribedCollectionIds;
    });
    _prefetchSeriesPlans();
  }

  /// 「已更新未看」行的订阅→合集解析输入（新 Drift 订阅：条目→任务、元数据身份→
  /// 刮削作品；旧 AniList JSON 订阅：anilistId），纯逻辑在
  /// [subscribedVideoCollectionIds]。订阅数量是个位数到几十，逐订阅查条目/作品
  /// 身份的开销可忽略，不值得为它加全表 DAO。
  Future<Set<int>> _loadSubscribedCollectionIds(
    FushiDatabase db,
    AppModel appModel,
    List<MediaCollectionRow> collections,
  ) async {
    final List<VideoDownloadSubscriptionRow> subscriptions = await db
        .getVideoDownloadSubscriptions();
    final Map<String, List<VideoDownloadSubscriptionItemRow>>
    itemsBySubscription = <String, List<VideoDownloadSubscriptionItemRow>>{};
    final Map<String, int> collectionIdByProviderIdentity = <String, int>{};
    for (final VideoDownloadSubscriptionRow sub in subscriptions) {
      itemsBySubscription[sub.subscriptionId] = await db
          .getVideoDownloadSubscriptionItems(sub.subscriptionId);
      final String? provider = sub.metadataProvider;
      final String? externalId = sub.externalId;
      if (provider == null || externalId == null) continue;
      final String key = providerIdentityKey(provider, externalId);
      if (collectionIdByProviderIdentity.containsKey(key)) continue;
      final VideoMetadataWorkRow? work = await db
          .getVideoMetadataWorkByProviderIdentity(
            provider: provider,
            externalId: externalId,
          );
      if (work?.collectionId case final int cid) {
        collectionIdByProviderIdentity[key] = cid;
      }
    }
    // 只取解析用得到的任务：订阅条目指向的（主键）+ 与订阅同一元数据身份的（v184
    // 身份索引），不拿全表（BUG-5873）。身份查询按 videoIdentityFold 筛（原样相等必然命中），精确比对在
    // [subscribedVideoCollectionIds] 里照旧做。
    final Map<String, VideoDownloadJobRow> jobsById =
        <String, VideoDownloadJobRow>{
          for (final VideoDownloadJobRow job in <VideoDownloadJobRow>[
            ...await db.getVideoDownloadJobsByIds(<String>[
              for (final List<VideoDownloadSubscriptionItemRow> items
                  in itemsBySubscription.values)
                for (final VideoDownloadSubscriptionItemRow item in items)
                  ?item.jobId,
            ]),
            ...await db.getVideoDownloadJobsByMetadataIdentities(
              <({String provider, String externalId})>[
                for (final VideoDownloadSubscriptionRow sub in subscriptions)
                  if ((sub.metadataProvider, sub.externalId) case (
                    final String provider,
                    final String externalId,
                  ))
                    (provider: provider, externalId: externalId),
              ],
            ),
          ])
            job.jobId: job,
        };
    final List<VideoDownloadJobRow> jobs = jobsById.values.toList(
      growable: false,
    );
    return subscribedVideoCollectionIds(
      subscriptions: subscriptions,
      itemsBySubscription: itemsBySubscription,
      jobs: jobs,
      collectionIdByProviderIdentity: collectionIdByProviderIdentity,
      collections: collections,
    );
  }

  /// 附加图组里按种类偏好取首张可用图的 provider（文件悬空 = 视作没有）。
  /// 探测与渲染共用 [resizedFileImage] 的解码缓存键，零额外解码。
  ImageProvider? _mediaImageProvider(
    List<MediaImageRow>? rows,
    List<MediaImageKind> preference,
  ) {
    if (rows == null) return null;
    for (final MediaImageKind kind in preference) {
      for (final MediaImageRow row in rows) {
        if (row.kind != kind.dbValue ||
            rootRegistry.localPathOrEmpty(row.path).isEmpty) {
          continue;
        }
        final ImageProvider? image = _localFileCover(
          rootRegistry.localPathOrEmpty(row.path),
        );
        if (image != null) return image;
      }
    }
    return null;
  }

  ImageProvider? _canonicalWorkPosterProvider(VideoMetadataWorkRow? work) =>
      _canonicalWorkImageProvider(work, const <String>['cover', 'poster']);

  /// 主卡横图：刮削作品图组里的横版图。叠字的横排版先取无字 backdrop，
  /// 竖排版先取 landscape / thumb（带片名的横版卡图）。
  ImageProvider? _canonicalWorkLandscapeProvider(
    VideoMetadataWorkRow? work, {
    required bool overlay,
  }) => _canonicalWorkImageProvider(
    work,
    overlay
        ? const <String>['backdrop', 'landscape', 'thumb']
        : const <String>['landscape', 'thumb', 'backdrop'],
  );

  /// 主卡横图的第一选择：续播点所在那一集自己的刮削剧照（与合集选集页同一份
  /// [videoFileEpisodeStillImage]）。没有剧照返回 null，由调用方回落到原有选图链。
  ImageProvider? _episodeStillProvider(VideoBookRow book) =>
      videoFileEpisodeStillImage(
        _fileEpisodesByBook[book.bookUid],
        positionMs: book.lastPositionMs,
        localExists: _coverExists.lookupOptional,
      );

  ImageProvider? _canonicalWorkImageProvider(
    VideoMetadataWorkRow? work,
    List<String> kinds,
  ) {
    if (work == null) return null;
    final List<VideoMetadataImageRow>? rows = _metadataImagesByWork[work.id];
    if (rows == null) return null;
    final List<VideoMetadataImageRow> ordered = rows.toList()
      ..sort(
        (VideoMetadataImageRow a, VideoMetadataImageRow b) =>
            a.position.compareTo(b.position),
      );
    for (final String kind in kinds) {
      for (final VideoMetadataImageRow row in ordered) {
        if (row.kind != kind) continue;
        final ImageProvider? local = _localFileCover(
          rootRegistry.tryResolveNullable(row.localPath),
        );
        if (local != null) return local;
        // 远程回落与本地分支（[_localFileCover] = 720 宽）同一解码上限（#3722
        // video-18）：刮削图默认是 TMDB 原图，裸解码几张就压满 ImageCache。
        if (row.remoteUrl.isNotEmpty) return metadataRemoteImage(row.remoteUrl);
      }
    }
    return null;
  }

  ImageProvider? _canonicalCollectionPosterProvider(int collectionId) =>
      _canonicalWorkPosterProvider(_metadataWorkByCollection[collectionId]);

  ImageProvider? _canonicalBookPosterProvider(String bookUid) =>
      _canonicalWorkPosterProvider(_metadataWorkByBook[bookUid]);

  /// 用户切换排序方式：立即重排 + 偏好持久化（跨启动记住）。
  void _setSortMode(ShelfSortMode mode) {
    if (mode == _sortMode) return;
    _writeSortMode(mode);
  }

  void _writeSortMode(ShelfSortMode mode) {
    // 写入调用返回时偏好缓存已是新值，下面的重建直接画新排序。
    unawaited(
      ref.read(preferencesRepositoryProvider).setVideoSortModeName(mode.name),
    );
    setState(() {});
  }

  /// 当前可用的远端视频来源（TODO-2119 / 反馈 k5Ey2AglAf：互联、Jellyfin 媒体服务器、
  /// 云盘并存，按这个优先级）。只解析来源、不取清单；库页取数与「打开视频合集」请求
  /// 共用这一条判据。链本身在 [resolveRemoteVideoSources]（与「同一作品」卡片的远端
  /// 海报共用），这里只把本页的 widget 测试钩子转进去。
  Future<List<RemoteVideoSource>> _resolveRemoteVideoSources() =>
      resolveRemoteVideoSources(
        prefs: appModelNoUpdate.prefsRepo,
        database: appModelNoUpdate.database,
        interconnect: widget.remoteVideoClientLoader,
        jellyfin: widget.jellyfinVideoClientLoader,
        cloud: widget.cloudRemoteVideoClientLoader,
      );

  /// 是否应该去问远端要视频清单。
  ///
  /// BUG-1182：`showRemoteEntries` 开关此前只在渲染期的 [_visibleRemoteVideos] 生效，
  /// 拉取照发不误——关掉「显示远端条目」的用户仍全额付网络代价，只是结果被丢弃。
  /// 门控前移到取数之前。
  bool get _shouldLoadRemoteVideos =>
      appModelNoUpdate.prefsRepo.showRemoteEntries;

  /// 上一次取数时 [_shouldLoadRemoteVideos] 的值（BUG-1182），用于识别开关翻转。
  bool _remoteGateAtLastLoad = true;

  /// 上次取数时 Jellyfin 相关开关的取值，翻转时同样要重取。
  String? _jellyfinGateAtLastLoad;

  String get _jellyfinGate =>
      jellyfinLibraryScopeSignature(appModelNoUpdate.prefsRepo);

  /// prefsRepo 变更回调：只关心「显示远端条目」门控是否翻转。其余偏好变动一概忽略
  /// ——prefsRepo 的通知很频繁，不能每次都去动远端 future。
  void _onPrefsChangedForRemoteGate() {
    if (!mounted) return;
    final bool gate = _shouldLoadRemoteVideos;
    if (gate == _remoteGateAtLastLoad &&
        _jellyfinGate == _jellyfinGateAtLastLoad) {
      return;
    }
    _remoteGateAtLastLoad = gate;
    // 混排开关翻转：这台服务器的旧清单作废，重取到的是新范围而不是 TTL 内的旧清单。
    for (final RemoteVideoSource source in _remoteVideoSources) {
      _remoteCache.invalidateSource(source.remoteLibrarySourceId);
    }
    setState(() {
      _remoteFuture = _loadRemoteVideos();
    });
  }

  /// 每轮 [_loadRemoteVideos] 自增。后台重验（[_swapInRevalidatedList]）落定时
  /// 比对它：期间已经开了新的一轮（下拉刷新、切来源、开关翻转），旧重验的结果就
  /// 不再回头改 [_remoteFuture]。
  int _remoteLoadGeneration = 0;

  /// 先用旧清单画出卡片之后，等后台重验（[RemoteLibraryRead.fresh]）落定：
  ///  * 拿到的还是同一个清单对象（服务器报「没变」）→ 什么都不做；
  ///  * 换了清单 → 重跑一轮 [_loadRemoteVideos]（这时缓存已新鲜，直接拿到新清单，
  ///    收养只写差异）；
  ///  * 失败 → 与首轮取数失败同一语义（spec §2.4：该来源的占位卡不出现，其它来源
  ///    照旧），不再重试——重试会在离线时反复「显示旧清单 → 失败」打转。
  void _swapInRevalidatedList({
    required Future<List<RemoteVideoInfo>> fresh,
    required List<RemoteVideoInfo> stale,
    required RemoteVideoSource source,
  }) {
    final int generation = _remoteLoadGeneration;
    bool superseded() => !mounted || generation != _remoteLoadGeneration;
    unawaited(
      fresh.then(
        (List<RemoteVideoInfo> videos) {
          if (superseded() || identical(videos, stale)) return;
          setState(() {
            _remoteFuture = _loadRemoteVideos();
          });
        },
        onError: (Object e) {
          if (superseded()) return;
          debugPrint('[home-video] remote video list revalidation failed: $e');
          final Future<_RemoteVideoState?>? current = _remoteFuture;
          final _RemoteVideoState onlyThisFailed = _RemoteVideoState.failedFor(
            <RemoteVideoSource>[source],
          );
          setState(() {
            _remoteFuture = current == null
                ? Future<_RemoteVideoState?>.value(onlyThisFailed)
                : current.then(
                    (_RemoteVideoState? state) =>
                        state?.withSourceFailed(source) ?? onlyThisFailed,
                  );
          });
        },
      ),
    );
  }

  Future<_RemoteVideoState?> _loadRemoteVideos({
    bool forceRefresh = false,
  }) async {
    final int generation = ++_remoteLoadGeneration;
    _remoteGateAtLastLoad = _shouldLoadRemoteVideos;
    _jellyfinGateAtLastLoad = _jellyfinGate;
    // 每轮都按此刻的本机断点重算（[withLocalRemoteVideoPositions]），之前记下的
    // 「断点变了待重算」随之作废（BUG-4303）。
    _remotePositionsDirty = null;
    // 远端清单换代 = 封面文件路径集合可能变，记忆表随之作废（见 _remoteCoverFileExists）。
    _remoteCoverExists.clear();
    if (!_shouldLoadRemoteVideos) {
      return null;
    }
    // TODO-2119 / 反馈 k5Ey2AglAf：互联、Jellyfin 媒体服务器、云盘**并存**；三者都是
    // [RemoteVideoSource]，所以下面「列清单 → 去重 → 出占位卡」这条主干只写一遍，
    // 不按后端类型分叉，也不再三选一。
    final List<RemoteVideoSource> sources = await _resolveRemoteVideoSources();
    // 媒体服务器删掉 / 换掉了：它的剧名临时分组跟着撤（BUG-5601）。
    if (RemoteSeriesCatalog.instance.retainOnly(<String>{
          for (final RemoteVideoSource s in sources)
            if (s is DerivedSeriesGroupingSource) s.remoteLibrarySourceId,
        }) &&
        mounted) {
      unawaited(_loadLibraryMaps());
    }
    if (sources.isEmpty) return null;
    // 来源先于清单落定：首轮整库枚举（媒体服务器大库要几十秒）期间点开合集，详情页
    // 也拿得到远端上下文、按 id 查成员（[_collectionRemoteContext]），不必等清单。
    // 只在此前没有来源时补上（那时也没有远端卡片）；换来源时旧卡片仍配着产出它们的
    // 旧 client，直到新清单落定（build 里按 snapshot 同步）。
    if (_remoteVideoSources.isEmpty) _remoteVideoSources = sources;
    // 各来源互不依赖，并行取；一个来源失败只丢它自己的卡片（spec §2.4 离线语义）。
    final List<_RemoteSourceListing> listings =
        await Future.wait(<Future<_RemoteSourceListing>>[
          for (final RemoteVideoSource source in sources)
            _listRemoteSource(
              source,
              generation: generation,
              forceRefresh: forceRefresh,
            ),
        ]);
    final List<_RemoteSourceListing> listed = <_RemoteSourceListing>[
      for (final _RemoteSourceListing l in listings)
        if (l.videos != null) l,
    ];
    // 按来源优先级合并：同一 id 只留优先级最高的来源那一条。占位卡只给对端真能
    // 经 host 播放的条目（BUG-3875：网络流书 / `.strm` host 照常列出供同步，但没有
    // 字节可给），并剔除「从所有设备删除」过、墓碑还没送达的（BUG-3508 同形缺口）
    // ——两道过滤都按来源先做、再合并，一个来源给不出字节的条目可以由下一个来源补上。
    final MergedRemoteVideos all =
        mergeRemoteVideoListings(<RemoteVideoSourceListing>[
          for (final _RemoteSourceListing l in listed)
            RemoteVideoSourceListing(source: l.source, videos: l.videos!),
        ]);
    final MergedRemoteVideos playable =
        mergeRemoteVideoListings(<RemoteVideoSourceListing>[
          for (final _RemoteSourceListing l in listed)
            RemoteVideoSourceListing(
              source: l.source,
              videos: filterOutLocallyDeletedRemoteVideos(
                remote: peerPlayableRemoteVideos(l.videos!),
                deletedKeys: l.deletedKeys,
              ),
            ),
        ]);
    final Map<String, RemoteVideoSource> owners = <String, RemoteVideoSource>{
      ...all.owners,
      ...playable.owners,
    };
    final Set<RemoteVideoSource> failedSources = <RemoteVideoSource>{
      for (final _RemoteSourceListing l in listings)
        if (l.failed) l.source,
    };
    try {
      // #6: 远端与本地是同一视频时（同 bookUid）不在混排网格重复展示。
      final List<VideoBookRow> localVideos = await VideoLibraryProjection.of(
        appModelNoUpdate.database,
      ).rows();
      final Set<String> localUids = localVideos
          .map((VideoBookRow r) => r.bookUid)
          .toSet();
      final List<RemoteVideoInfo> remoteOnly = dedupeRemoteVideos(
        remote: playable.videos,
        localBookUids: localUids,
      );
      // BUG-2714：清单到手才知道哪些中断的下载还能接（不挡列表渲染）。
      for (final MapEntry<RemoteVideoSource, List<RemoteVideoInfo>> group
          in groupRemoteVideosBySource(
            remoteOnly,
            (String id) => owners[id],
          ).entries) {
        unawaited(_resumeInterruptedRemoteDownloads(group.key, group.value));
      }
      return _RemoteVideoState(
        // BUG-4303 / BUG-4436：卡片的断点与开播判定同一份。
        videos: await _withRemoteVideoPositions(remoteOnly, owners),
        localCopies: <String, RemoteVideoInfo>{
          for (final RemoteVideoInfo video in all.videos)
            if (localUids.contains(video.id)) video.id: video,
        },
        sources: sources,
        owners: owners,
        failedSources: failedSources,
      );
    } on Exception catch (e) {
      debugPrint('[home-video] remote video list failed: $e');
      return _RemoteVideoState.failedFor(sources);
    }
  }

  /// 问一个来源要清单（[_loadRemoteVideos] 的每来源一段）：墓碑、清单、后台重验、
  /// 合集收养都按来源做。
  Future<_RemoteSourceListing> _listRemoteSource(
    RemoteVideoSource source, {
    required int generation,
    required bool forceRefresh,
  }) async {
    try {
      // BUG-1180：经共享缓存取清单——切回视频 tab（[onTabActivated]）不再必然打一轮
      // 网络，TTL 内直接复用。缓存只包住「问对端要清单」这一步，本地库查询与去重
      // 仍每次照跑，本地新增/删除的视频立即反映在混排网格里。
      //
      // 槽 = 来源身份 + 域（BUG-1202）：来源身份由 source 自己申报，多个来源并存时
      // 各占各的槽，不会互相串味。
      //
      // 「从所有设备删除」过的视频（BUG-3508 同形缺口）：墓碑送达 host 前 host 清单里
      // 还有它，本地行一删去重就命不中，刚删的视频以远端占位卡复活。**先于取清单读**
      // （见 loadPendingRemoteDeletionKeys）。
      final Set<String> deletedVideoKeys = await _pendingRemoteVideoDeletions(
        source,
      );
      final RemoteLibraryRead<List<RemoteVideoInfo>>? read =
          await _readRemoteVideoList(
            source: source,
            forceRefresh: forceRefresh,
          );
      // BUG-1891：Jellyfin/Emby 关掉「自动列出条目」且手里还没有清单 → 本轮一个
      // 请求都不发，也不渲染它的远端卡（与「显示远端条目」关闭同款空态，不是失败态）。
      if (read == null) return _RemoteSourceListing(source: source);
      // 媒体服务器清单过期（含冷启动时从磁盘灌进来的上一份）：先用它把卡片画
      // 出来，后台重验落定再换（[_swapInRevalidatedList]）。
      final List<RemoteVideoInfo>? stale = read.stale;
      if (stale != null && generation == _remoteLoadGeneration) {
        _swapInRevalidatedList(fresh: read.fresh, stale: stale, source: source);
      }
      final List<RemoteVideoInfo> videos = stale ?? await read.fresh;
      // 2026-10 切 tab 卡顿：[RemoteLibraryCache] 在 TTL 内回的是**同一个**清单
      // 对象，而这份清单的合集收养已经落过库——再收养一遍、再整套重载十几张映射
      // 表，全是切回视频 tab 时压在 UI isolate 上的白功。清单对象换了（TTL 过期
      // 重取 / 下拉强刷 / 换来源）才需要重新收养；收养本身是差分批量的（清单没变
      // 时一次只读查询、零写入，有变化的条目同一个事务落库），没有任何归属变化
      // 时映射表也不重载。
      final String sourceId = source.remoteLibrarySourceId;
      if (source is DerivedSeriesGroupingSource) {
        // BUG-5601：媒体服务器的剧名归属是客户端现算的派生分组，不收养进库（从前整台
        // 服务器按剧名收养成几千个真合集、经同步扩散到所有设备）。只把清单交给
        // [RemoteSeriesCatalog]，库页的归属加载在后台叠加出临时分组；清单对象没换
        // （TTL 内的同一份）就不重算。
        if (RemoteSeriesCatalog.instance.update(sourceId, videos) && mounted) {
          await _loadLibraryMaps();
        }
      } else if (!identical(videos, _adoptedRemoteVideos[sourceId])) {
        final int adopted = await RemoteCollectionAdoptionService(
          appModelNoUpdate.database,
        ).adoptVideos(videos);
        _adoptedRemoteVideos[sourceId] = videos;
        if (adopted > 0 && mounted) await _loadLibraryMaps();
      }
      return _RemoteSourceListing(
        source: source,
        videos: videos,
        deletedKeys: deletedVideoKeys,
      );
    } on Exception catch (e) {
      // spec §2.4 离线语义：拉取失败 → 这个来源的占位卡不出现（其它来源照旧）。
      // 云盘侧清单结构非法（FormatException）也落这里 → 本轮云视频不可用。
      // 原始异常只落 debugPrint 供排查；显式下拉刷新时的用户可见反馈用本地化友好
      // 文案（见 _pullToRefresh），不把 TimeoutException 等开发者文本泄漏进 UI。
      debugPrint(
        '[home-video] remote video list failed '
        '(${source.remoteLibrarySourceId}): $e',
      );
      return _RemoteSourceListing(source: source, failed: true);
    }
  }

  /// 取远端视频清单：默认经 [RemoteLibraryCache] 取数；Jellyfin/Emby 且用户关掉
  /// 「自动列出条目」时**只读缓存、绝不取数**（BUG-1891）。库页主干
  /// （[_loadRemoteVideos]）与合集详情的远端上下文（[_collectionRemoteContext]）
  /// 都只能从这里拿清单——闸门只有一处，别在别的地方再写一遍 `_remoteCache.read`。
  ///
  /// 用户报的「加进去直接开始刮削、卡死、封号」不是刮削（Jellyfin/Emby 条目根本
  /// 不进任何刮削管线），是一进视频页就对整台服务器做全库递归枚举。几十万条目的
  /// 公共 Emby 服上这就是几十上百个重查询连发，与刮削在观感和服务器负载上完全一致。
  ///
  /// 关掉之后仍把**上一次**拉到的清单显示出来（[RemoteLibraryCache.peek] 不看 TTL）
  /// ——否则切一次 tab 回来卡片全没了，用户只能反复手动刷新，比自动枚举还糟。
  /// `null` = 本轮无清单可显示（且没有发出任何请求）。
  /// 手动刷新（下拉 = `forceRefresh: true`）永远照拉，开关不挡用户自己按的那一次。
  ///
  /// 媒体服务器（[PersistableRemoteVideoSource]）的清单另经 [PersistedRemoteVideoList]：
  /// 上一份清单落盘、冷启动先显示（[RemoteLibraryRead.stale]）、重验先问服务器
  /// 「变了没」，没变不整库枚举。关掉自动列出时的「上一份」也从磁盘来，跨重启仍在。
  Future<RemoteLibraryRead<List<RemoteVideoInfo>>?> _readRemoteVideoList({
    required RemoteVideoSource source,
    required bool forceRefresh,
  }) async {
    if (!shouldFetchRemoteVideoList(
      source: source,
      forceRefresh: forceRefresh,
      jellyfinAutoList: appModelNoUpdate.prefsRepo.jellyfinAutoListVideos,
    )) {
      final List<RemoteVideoInfo>? cached =
          source is PersistableRemoteVideoSource
          ? await PersistedRemoteVideoList.peek(
              cache: _remoteCache,
              source: source,
            )
          : _remoteCache.peek<List<RemoteVideoInfo>>(
              sourceId: source.remoteLibrarySourceId,
              key: RemoteLibraryCacheKeys.videos,
            );
      return cached == null
          ? null
          : RemoteLibraryRead<List<RemoteVideoInfo>>.settled(cached);
    }
    if (source is PersistableRemoteVideoSource) {
      return PersistedRemoteVideoList.read(
        cache: _remoteCache,
        source: source,
        forceRefresh: forceRefresh,
      );
    }
    return RemoteLibraryRead<List<RemoteVideoInfo>>(
      stale: null,
      fresh: _remoteCache.read<List<RemoteVideoInfo>>(
        sourceId: source.remoteLibrarySourceId,
        key: RemoteLibraryCacheKeys.videos,
        forceRefresh: forceRefresh,
        fetch: source.listRemoteVideos,
      ),
    );
  }

  /// 不需要「先画旧的」的消费方取整份远端清单：有可先用的旧值就用它，否则等新的；
  /// 闸门关且无缓存 → 空清单。
  Future<List<RemoteVideoInfo>> _readRemoteVideoListNow(
    RemoteVideoSource source,
  ) async {
    final RemoteLibraryRead<List<RemoteVideoInfo>>? read =
        await _readRemoteVideoList(source: source, forceRefresh: false);
    if (read == null) return const <RemoteVideoInfo>[];
    return read.stale ?? await read.fresh;
  }

  /// 只取远端视频里 id 在 [ids] 中的那几条（合集详情页的远端成员）。
  ///
  /// 打开合集不等整库清单：Jellyfin / Emby 大库的首轮全量枚举要几十秒，合集详情
  /// 此前经 [_readRemoteVideoList] 复用那次在途请求，整页骨架屏陪它转到底。来源支持
  /// 按 id 查（[RemoteVideoLookup]）时经 [RemoteLibraryCache.readByIds] 只问这几个
  /// id：整份清单已新鲜就从清单里挑，否则发一次按 id 查询、与在途的整库请求并行，
  /// 查到的条目记进同一份缓存（受同一套失效约束，但不冒充整份清单）。
  ///
  /// 按 id 查不是全库枚举，所以不受「自动列出条目」闸门（BUG-1891）约束——那道闸
  /// 挡的是对整台服务器的递归枚举；与「同一作品」卡片的远端海报同口径。不支持按 id
  /// 查的来源（互联 host / 云盘目录）退回整份清单，仍走 [_readRemoteVideoList] 那
  /// 一道闸门。
  Future<List<RemoteVideoInfo>> _readRemoteVideosByIds({
    required RemoteVideoSource source,
    required List<String> ids,
  }) async {
    if (ids.isEmpty) return const <RemoteVideoInfo>[];
    if (source is RemoteVideoLookup) {
      final RemoteVideoLookup lookup = source as RemoteVideoLookup;
      return _remoteCache.readByIds<RemoteVideoInfo>(
        sourceId: source.remoteLibrarySourceId,
        key: RemoteLibraryCacheKeys.videos,
        ids: ids,
        idOf: (RemoteVideoInfo video) => video.id,
        fetch: lookup.remoteVideosByIds,
        ttl: remoteVideoListTtlOf(source),
      );
    }
    final Set<String> wanted = ids.toSet();
    return <RemoteVideoInfo>[
      for (final RemoteVideoInfo video in await _readRemoteVideoListNow(source))
        if (wanted.contains(video.id)) video,
    ];
  }

  /// 本端视频删除墓碑里对 [source] 仍有效的键（远端占位卡据此剔除）。
  Future<Set<String>> _pendingRemoteVideoDeletions(RemoteVideoSource source) =>
      loadPendingRemoteDeletionKeys(
        appModelNoUpdate.database,
        SyncTombstoneKind.video,
        remoteLibrarySourceId: source.remoteLibrarySourceId,
      );

  /// 远端清单里「本机同一合集已有同一集」的条目 id（BUG-2978）。判据是共享的
  /// [remoteEpisodesMirroredLocally]——合集归属取库页折叠用的同一张主合集表。
  Set<String> _remoteEpisodesMirroredLocally(
    List<VideoBookRow> local,
    _RemoteVideoState? state,
  ) {
    final List<RemoteVideoInfo> remote =
        state?.videos ?? const <RemoteVideoInfo>[];
    final Map<String, int> collections = _primaryCollectionByEntry;
    final Map<String, int> seasons = _scrapeMaps.scrapedSeasonByUid;
    if (identical(local, _mirrorMemoLocal) &&
        identical(remote, _mirrorMemoRemote) &&
        identical(collections, _mirrorMemoCollections) &&
        identical(seasons, _mirrorMemoSeasons)) {
      return _mirrorMemo;
    }
    _mirrorMemoLocal = local;
    _mirrorMemoRemote = remote;
    _mirrorMemoCollections = collections;
    _mirrorMemoSeasons = seasons;
    return _mirrorMemo = remoteEpisodesMirroredLocally(
      local: local,
      remote: remote,
      scrapedSeasons: seasons,
      collectionOfEntry: (String entryKey) =>
          collections[MediaKind.video.compositeKey(entryKey)],
    );
  }

  /// 多端库联合视图（spec §2.1/§2.4/§2.5）：解析可混排进主网格的远端占位视频。
  ///
  /// 门控：① 「显示远端条目」开关关闭 → 空；② 远端目录拉取失败/未配对/无后端
  /// （[state] == null 或 [_RemoteVideoState.failed]）→ 空（离线=只剩本地，占位卡不
  /// 出现）；③ 标签筛选激活（[filter] != null）→ 空（远端视频无本地标签，不参与
  /// 筛选）。其余情况返回去重后的远端视频列表。
  List<RemoteVideoInfo> _visibleRemoteVideos(
    _RemoteVideoState? state,
    Set<String>? filter,
  ) {
    if (!ref.read(preferencesRepositoryProvider).showRemoteEntries) {
      return const <RemoteVideoInfo>[];
    }
    if (state == null || state.failed) return const <RemoteVideoInfo>[];
    if (filter != null) return const <RemoteVideoInfo>[];
    // 对端上锁的视频（本次会话未解锁）不出占位卡（[MediaVisibility]）。
    final MediaVisibility visibility = MediaVisibility.of(context);
    return <RemoteVideoInfo>[
      for (final RemoteVideoInfo v in state.videos)
        if (!visibility.hidesRemoteVideo(v)) v,
    ];
  }

  /// 标签改动（加/删/换书）后刷新：失效共享标签 provider + 重载视频列表。
  void _refreshAfterTagChange() {
    ref.invalidate(videoBookTagMapProvider);
    ref.invalidate(filteredVideoBookUidsProvider);
    ref.invalidate(allTagsProvider);
    _refresh();
  }

  // ── 批量选择（与书架 tab 对齐）────────────────────────────────────
  // 书架 [reader_fushi_history_page] 早有这套（_selectionMode / _selectedKeys /
  // 批量打标签 + 删除）；视频 tab 共用同一 [FushiTagFilterBar]（其 selectionMode /
  // onToggleSelectionMode 入参书架已用、视频此前没传）。这里给视频补上 wiring，
  // 批量操作语义对齐书架（批量打标签 + 批量删除），但因视频书是扁平 bookUid，
  // 选择集与 picker 比书架简单一层（无 epub/srt 双类分支）。

  void _toggleSelectionMode() {
    setState(() {
      _reordering = false;
      _selection.toggleMode();
    });
  }

  /// 只有系列墙与「全部视频」有可排的网格；多选中不提供。
  @override
  VoidCallback? get libraryReorderEntry =>
      !_selectionMode &&
          (widget.section == VideoLibrarySection.series ||
              widget.section == VideoLibrarySection.allVideos)
      ? _startReorder
      : null;

  /// 进入排序模式：排序方式切到「手动」；之前不是手动的，先把当前显示顺序存成
  /// 手动序，拖动从用户眼前的顺序开始。
  void _startReorder() {
    if (!mounted) return;
    _adoptManualSort();
    setState(() => _reordering = true);
  }

  /// 排序方式切到「手动」；之前不是手动的，先把当前显示顺序存成手动序（排序模式
  /// 与桌面直拖共用：拖动从用户眼前的顺序开始）。
  void _adoptManualSort() {
    if (_sortMode == ShelfSortMode.manual) return;
    _setManualOrder(_sortedUnitKeys);
    _writeSortMode(ShelfSortMode.manual);
  }

  /// 桌面常态网格能否直拖重排（[LibraryDragReorderScope]）：与合集详情页
  /// `canReorder` 同一口径——多选 / 搜索 / 筛选下不直拖（只剩拖进合集）。
  bool get _videoDragReorderable => !_selectionMode && !_hasAnyClearableFilter;

  /// 桌面常态网格的一次直拖：任何排序下都可拖，拖一次即把当前显示顺序连同这次
  /// 移动存为手动序（与合集详情页同一语义）。
  void _onVideoDragReorder(List<String> visible, int from, int to) {
    _adoptManualSort();
    _onVideoReorder(visible, from, to);
  }

  void _endReorder() => setState(() => _reordering = false);

  void _setManualOrder(List<String> order) {
    unawaited(
      ref
          .read(preferencesRepositoryProvider)
          .setLibraryManualOrder(
            _manualOrderLibrary,
            encodeShelfManualOrder(order),
          ),
    );
  }

  /// 排序模式里的一次拖动：[visible] 是网格上的单元（显示顺序）。没有名次的单元
  /// 显示在最前（[compareShelfSortKeys]），按显示顺序补进完整手动序再合并。
  void _onVideoReorder(List<String> visible, int from, int to) {
    final List<String> all = <String>[
      for (final String key in visible)
        if (!_manualRanks.containsKey(key)) key,
      ..._manualRanks.keys,
    ];
    setState(
      () => _setManualOrder(
        moveInShelfManualOrder(all: all, visible: visible, from: from, to: to),
      ),
    );
  }

  /// 排序模式下的拖排网格（系列墙 / 「全部视频」共用）：与常态网格同列数、同
  /// 间距、同格子比例，卡片包 [IgnorePointer]（手势归网格）。
  List<Widget> _buildVideoReorderSlivers({
    required List<String> unitKeys,
    required List<_VideoWallEntry> cells,
    required VideoCardOrientation orientation,
    required double childAspectRatio,
    required EdgeInsetsGeometry padding,
    required int columns,
  }) => <Widget>[
    SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: FushiReorderableGrid(
          key: const ValueKey<String>('home_video_reorder_grid'),
          itemCount: cells.length,
          crossAxisCount: columns,
          childAspectRatio: childAspectRatio,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          feedbackBorderRadius: FushiBorderRadius.card,
          reordering: true,
          keyForIndex: (int i) => ValueKey<String>(unitKeys[i]),
          onReorder: (int from, int to) => _onVideoReorder(unitKeys, from, to),
          itemBuilder: (BuildContext context, int i) => FushiStaggeredEntrance(
            index: i,
            child: IgnorePointer(child: cells[i].build(orientation, null)),
          ),
        ),
      ),
    ),
    // 底部浮动「完成」栏不压住末行。
    const SliverToBoxAdapter(child: SizedBox(height: 96)),
  ];

  void _exitSelectionMode() {
    setState(_selection.exit);
  }

  /// 散卡点击：普通点击切换 + 设锚点，Shift + 点击选中锚点到该卡的可见区间。
  void _toggleSelection(String bookUid) {
    setState(
      () =>
          _selection.applyTap(SelectionSlot.loose(bookUid), selectionTapKind()),
    );
  }

  /// 块2：切换整合集选中（合集行头勾选框）。Shift 同样在合集区内成段。
  void _toggleCollectionSelection(int collectionId) {
    setState(
      () => _selection.applyTap(
        SelectionSlot.collection(collectionId),
        selectionTapKind(),
      ),
    );
  }

  /// 桌面 Ctrl/⌘/Shift + 点击：直接进入多选并选中该项。
  /// 触屏（含外接键盘）只允许从明确的「选择」入口进入。
  void _enterSelectionWith(SelectionSlot slot) {
    setState(() => _selection.enterWith(slot));
  }

  /// 散卡点击的多选分发——本地 / 远端、网格 / 列表所有散卡的**唯一**入口
  /// （BUG-2458 视频侧根治）。此前每张卡各抄一份 `handleTap`，远端卡那份漏抄
  /// → 多选态点远端卡照走流播 / 下载。分发只认 [selectionKey]，不认卡是本地还是
  /// 远端：null = 该卡不可勾选（合集成员卡），多选态照常 [open]。
  void _dispatchCardTap({
    required String? selectionKey,
    required VoidCallback open,
  }) {
    if (selectionKey != null) {
      if (_selectionMode) {
        _toggleSelection(selectionKey);
        return;
      }
      // 桌面 Ctrl/⌘（macOS）/ Shift + 点击 = 不经工具栏直接进多选并选中该卡。
      if (selectionEntryModifierPressed(context)) {
        _enterSelectionWith(SelectionSlot.loose(selectionKey));
        return;
      }
    }
    open();
  }

  /// 散卡槽的多选键：本地 = 裸 bookUid（与 [shelfSelectionToEntry] 的 video 面
  /// 同源），远端 = [_remoteVideoSelectionKey]。
  String _videoSlotSelectionKey(_VideoSlot slot) {
    final VideoBookRow? local = slot.local;
    if (local != null) return local.bookUid;
    return _remoteVideoSelectionKey(slot.remote!);
  }

  /// 一个视频是否已归进某个系列（= 在系列视图里被折进合集卡）。
  ///
  /// 判据与 [_groupVideos] 的折叠判据同源（`collection_grouping.collectionIdOf`）：
  /// 主合集归属存在 **且那个合集本身还在**。归属指向已删合集的孤儿条目在墙上本来
  /// 就是散卡，不能算系列成员。「全部视频」的系列归属筛选按这份判据分档。
  /// 本地条目过全部下拉筛选（搜索在调用方先做）。
  ///
  /// BUG-1839：系列页**不按刮削身份门控**。用户拍板「没刮削也应该进，合集就
  /// 应该在系列里面」——AniDB primary 身份对没注册 client 的用户结构上永远写不
  /// 出来（isHttpApiAvailable 恒 false），拿它当准入门等于把整页清空。系列与
  /// 「全部视频」的区别是**折叠方式**（合集折成一张卡 vs 逐条平铺），不是刮削
  /// 资格。只保留花絮/短篇排除。
  bool _passesLocalFilters(VideoBookRow b) =>
      !(widget.section == VideoLibrarySection.series &&
          _localExtraBookUids.contains(b.bookUid)) &&
      _yearFilter.matches(_airYearByUid[b.bookUid]) &&
      matchesVideoSeriesFilter(
        filter: _effectiveSeriesFilter,
        inSeries: _isCollectionMember(b.bookUid),
        isAttachedExtra: _localExtraBookUids.contains(b.bookUid),
      ) &&
      matchesVideoWatchStatus(
        filter: _watchStatusFilter,
        completed: b.completedAt != null,
        lastPositionMs: b.lastPositionMs,
      ) &&
      matchesVideoArchive(
        filter: _archiveFilter,
        archived: b.archivedAt != null,
      ) &&
      matchesVideoMediaType(
        filter: _effectiveMediaTypeFilter,
        isAudio: _isAudioOnlyPathCached(
          rootRegistry.localPathOrEmpty(b.videoPath),
        ),
      ) &&
      // 特典判据要跑路径正则，「全部」档位不求值（每次 build 对全库求值）。
      (_effectiveExtrasFilter == VideoExtrasFilter.all ||
          matchesVideoExtras(
            filter: _effectiveExtrasFilter,
            isExtra: _isLocalExtra(b),
          )) &&
      matchesVideoSource(
        sourceFilter: _effectiveSourceFilter,
        sourceId: b.sourceId,
      ) &&
      _passesSpecFilter(b);

  /// 「规格」筛选判定。原盘规格（蓝光要读一次 `index.bdmv` 分 UHD）与 4K / HDR
  /// （规格服务的探测结果）都是纯读缓存；还没结论的路径攒批补解析，结论回来后重筛。
  /// 合集按成员逐条判、再折成合集卡，所以「合集里任一成员命中」即整张卡出现。
  bool _passesSpecFilter(VideoBookRow b) {
    if (_specFilters.isEmpty) return true;
    final String path = rootRegistry.localPathOrEmpty(b.videoPath);
    final DiscFormatResolver resolver = ref.read(discFormatResolverProvider);
    if (_specFilters.any(kVideoSpecCarrierFilters.contains) &&
        !resolver.isResolved(path)) {
      _queueDiscResolve(path);
    }
    final bool wantsQuality =
        _specFilters.contains(VideoSpecFilter.uhd4k) ||
        _specFilters.contains(VideoSpecFilter.hdr);
    final VideoSpecsService specs = ref.read(videoSpecsProvider);
    if (wantsQuality &&
        !specs.isResolved(path) &&
        !_specPrimed.contains(path)) {
      _queueSpecPrime(path);
    }
    final VideoProbeFacts? facts = wantsQuality ? specs.specsFor(path) : null;
    final VideoStreamFacts? video = facts?.video;
    return matchesVideoSpecFilter(
      selected: _specFilters,
      discFormat: resolver.peek(path),
      isDiscMember: isDiscMemberPath(path),
      is4k: video?.resolutionLabel == '4K',
      isHdr: video?.dynamicRange.isHdr ?? false,
    );
  }

  void _queueDiscResolve(String path) {
    final bool first = _pendingDiscResolve.isEmpty;
    _pendingDiscResolve.add(path);
    if (!first) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final List<String> batch = _pendingDiscResolve.toList();
      _pendingDiscResolve.clear();
      if (!mounted || batch.isEmpty) return;
      unawaited(
        ref.read(discFormatResolverProvider).resolveAll(batch).then((_) {
          if (mounted) setState(() {});
        }),
      );
    });
  }

  void _queueSpecPrime(String path) {
    final bool first = _pendingSpecPrime.isEmpty;
    _pendingSpecPrime.add(path);
    if (!first) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final List<String> batch = _pendingSpecPrime.toList();
      _pendingSpecPrime.clear();
      if (!mounted || batch.isEmpty) return;
      _specPrimed.addAll(batch);
      unawaited(ref.read(videoSpecsProvider).prime(batch));
    });
  }

  /// 改「规格」筛选：含 4K / HDR 时订阅规格服务（探测陆续回来要重筛），不含时退订。
  void _setSpecFilters(Set<VideoSpecFilter> next) {
    setState(() => _specFilters = next);
    final bool wantsQuality =
        next.contains(VideoSpecFilter.uhd4k) ||
        next.contains(VideoSpecFilter.hdr);
    final VideoSpecsService? listened = _specsListened;
    if (wantsQuality) {
      final VideoSpecsService service = ref.read(videoSpecsProvider);
      if (!identical(listened, service)) {
        listened?.removeListener(_onVideoSpecsChangedForFilter);
        service.addListener(_onVideoSpecsChangedForFilter);
        _specsListened = service;
      }
    } else if (listened != null) {
      listened.removeListener(_onVideoSpecsChangedForFilter);
      _specsListened = null;
    }
  }

  void _onVideoSpecsChangedForFilter() {
    if (mounted) setState(() {});
  }

  /// 生效中的规格档位，按档位声明顺序以「 / 」连接（生效 chip 的文字）。
  String _specFiltersSummary() => <String>[
    for (final VideoSpecFilter f in VideoSpecFilter.values)
      if (_specFilters.contains(f)) _specFilterLabel(f),
  ].join(' / ');

  String _specFilterLabel(VideoSpecFilter filter) => switch (filter) {
    VideoSpecFilter.bluray => t.video_filter_spec_bluray,
    VideoSpecFilter.uhdBluray => t.video_filter_spec_uhd_bluray,
    VideoSpecFilter.dvd => t.video_filter_spec_dvd,
    VideoSpecFilter.plainFile => t.video_filter_spec_plain_file,
    VideoSpecFilter.uhd4k => t.video_filter_spec_4k,
    VideoSpecFilter.hdr => t.video_filter_spec_hdr,
  };

  /// 原盘规格角标（BD / UHD / DVD，多盘 `BD ×3`）。2026-10-25 库页材质定版后封面上
  /// 不再压角标，它与文件规格角标、用户标签一起进封面下副行的尾部（[_videoCardMeta] 的
  /// `discBadge`）。成员里没有原盘标题时返回 null（不占位）——纯字符串判据，普通
  /// 视频卡不会多挂一个 widget。
  Widget? _discFormatBadge({
    required Key badgeKey,
    required List<String> memberPaths,
  }) {
    if (!memberPaths.any(isDiscMemberPath)) return null;
    return IgnorePointer(
      child: DiscFormatBadge(
        key: badgeKey,
        resolver: ref.read(discFormatResolverProvider),
        memberPaths: memberPaths,
      ),
    );
  }

  bool _isCollectionMember(String bookUid) {
    final int? collectionId = _collectionIdByUid[bookUid];
    return collectionId != null && _collectionsById.containsKey(collectionId);
  }

  /// 首页分区：登记空可见序（首页没有可勾选的格），不产出任何 sliver。
  List<Widget> _homeSectionSelectionReset() {
    _registerNoSelectableCards();
    return const <Widget>[];
  }

  /// 本帧屏幕上一张可勾选的卡都没有（首页横滚行、空态、首屏骨架）：可见序如实
  /// 清空，「全选 / 反选」与底栏计数才不会落到上一帧的、或拿空映射算出来的条目上。
  void _registerNoSelectableCards() {
    _visibleCollectionIds = const <int>[];
    _syncVisibleOrder(loose: const <String>[], collections: const <int>[]);
  }

  /// 空态 / 筛选空态那一帧的 slivers。
  ///
  /// 必须走这里而不是直接 return：这一帧屏幕上一张可勾选的卡都没有，可见序就得
  /// 跟着清空。此前空态在登记可见序**之前**提前 return，于是「勾了 2 个再切到一个
  /// 筛不出东西的档位」会停在上一档的可见序——墙上空空如也，底栏还写着「已选 2」，
  /// 点删除真的会删掉那两个看不见的条目。
  List<Widget> _emptyStateSlivers(Widget child) {
    _registerNoSelectableCards();
    return <Widget>[SliverFillRemaining(hasScrollBody: false, child: child)];
  }

  /// 登记本帧可见序，并在它真的变了时补一帧。
  ///
  /// 可见序是 build 期算出来的（筛选 / 排序的结果，写在 sliver 构建里），而底栏
  /// 「已选 N」在同一帧更早的位置就读过选中集——切档位那一帧它读到的还是上一帧的
  /// 可见序，计数会比墙上的卡片慢一拍，而且之后没有任何 setState 把这一帧补上，
  /// 数字就永久停在旧值。只在多选态补：非多选态选中集恒空，补帧没有意义。
  void _syncVisibleOrder({
    required List<String> loose,
    required List<int> collections,
  }) {
    final bool changed = _selection.setVisibleOrder(
      loose: loose,
      collections: collections,
    );
    if (!changed || !_selectionMode) return;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) setState(() {});
    });
  }

  /// 全选 / 反选的候选散卡键 = **屏幕上真的画出来的那些散卡**，直接取每帧
  /// [MediaSelectionController.setVisibleOrder] 登记的可见散卡序。
  ///
  /// 此前这里按 `!_isCollectionMember` 自己重推一遍资格。那条规则只在系列墙成立
  /// （成员折进合集卡、由整卡代选），而「全部视频」墙上压根没有合集卡、每一集都
  /// 是独立散卡——于是那里的合集成员单击能选、全选却选不上；系列归属筛选选到
  /// 「系列内」时满墙都是成员，全选/反选直接变成 no-op。系列墙传进去的可见序本来
  /// 就已排除折叠成员，改取真相源后那边行为逐项不变，两处口径也不会再漂开。
  Set<String> _selectableLooseUids() => _selection.visibleLooseKeys.toSet();

  void _selectAllVisible() {
    setState(
      () => _selection.selectAll(
        loose: _selectableLooseUids(),
        collections: _visibleCollectionIds,
      ),
    );
  }

  void _invertSelection() {
    setState(
      () => _selection.invert(
        loose: _selectableLooseUids(),
        collections: _visibleCollectionIds,
      ),
    );
  }

  /// 批量操作前把选中集收敛到真实存在的条目上，真剔掉了就明说。
  ///
  /// 选中集不随库变化剪枝（见 [MediaSelectionController.retainExisting]），多选态
  /// 期间同步下架 / 别处删除都会留下幽灵键。必须在**任何**批量操作落库前剔干净：
  /// 否则打标签撞外键会把弹窗卡死、组合撞外键会静默失败、确认框里的数字是虚数。
  ///
  /// 返回剔完后是否还有东西可做（全空则调用方直接返回）。
  Future<bool> _pruneStaleSelection() async {
    if (_selection.isEmpty) return false;
    final List<VideoBookRow> books = await VideoLibraryProjection.of(
      appModelNoUpdate.database,
    ).rows();
    final List<MediaCollectionRow> collections = await ref
        .read(appProvider)
        .database
        .getAllMediaCollections();
    if (!mounted) return false;
    // BUG-2458：远端占位键的存在性真值是最近一次拉到的远端目录（占位卡就是从它
    // 渲染的），不在本地表里；不纳入就会被当幽灵键整批剔光。
    final _RemoteVideoState? remoteState = _lastRemoteState;
    final int dropped = _selection.retainExisting(
      loose: <String>{
        for (final VideoBookRow b in books) b.bookUid,
        if (remoteState != null)
          for (final RemoteVideoInfo v in remoteState.videos)
            _remoteVideoSelectionKey(v),
      },
      collections: <int>{for (final MediaCollectionRow c in collections) c.id},
    );
    if (dropped == 0) return _selection.isNotEmpty;
    setState(() {});
    FushiToast.show(
      msg: t.batch_selection_stale_skipped(
        n: dropped + _selection.length,
        m: dropped,
      ),
      severity: ToastSeverity.warning,
    );
    return _selection.isNotEmpty;
  }

  /// 块4：批量删除区分解散/删媒体。
  /// - 选中合集 → 解散（[FushiDatabase.deleteMediaCollection]：只解除分组，不删媒体本体）；
  /// - 选中散卡 → 删媒体本体（[VideoBookRepository.deleteVideoBook]，现状语义）；
  /// - 混选 → 确认框文案写明「删 N 个媒体、解散 M 个合集」。
  Future<void> _batchDeleteConfirm() async {
    if (_batchDeleteInFlight) return;
    // 先剔幽灵键再取数：确认框里的 N / M 必须是真会被删的条数。
    if (!await _pruneStaleSelection() || !mounted) return;
    // **在弹确认框之前就把目标定死**。选中集现在是派生视图（只暴露当前可见的
    // 那部分），弹窗期间任何一次重建改变可见序——远端拉取落地、标签筛选 provider
    // 从 null 解析出集合、自动刮削刷新列表——都会让它自己变。跨 await 两侧各读
    // 一次的话，确认框说「删 5 个」而实际删 3 个，极端情况下甚至一个都没删还弹
    // 成功提示。
    final Set<String> targetUids = _selectedLocalUids;
    final Set<int> targetCollectionIds = Set<int>.of(_selectedCollectionIds);
    final int mediaCount = targetUids.length;
    final int collectionCount = targetCollectionIds.length;
    if (mediaCount == 0 && collectionCount == 0) return;
    // 纯删媒体分支用视频专用文案（batch_delete_confirm_video，develop 新增 key）；
    // 混选/纯解散仍走合集区分文案（本分支批量删除语义超集）。
    final String baseMessage = collectionCount == 0
        ? t.batch_delete_confirm_video(n: mediaCount)
        : mediaCount == 0
        ? t.batch_dissolve_confirm(m: collectionCount)
        : t.batch_delete_mixed_confirm(n: mediaCount, m: collectionCount);
    // 勾过但被当前筛选挡住的那些不会被删（批量操作只作用于看得见的条目），必须
    // 说出来——否则用户以为勾了几个就删了几个。
    // 只数本地键：远端占位键不是删除对象（BUG-2458）。
    final int hidden = _selection.hiddenSelectedCountWhere(
      (String key) => !_isRemoteVideoSelectionKey(key),
    );
    final String message = hidden == 0
        ? baseMessage
        : '$baseMessage\n\n${t.batch_hidden_by_filter_note(n: hidden)}';
    // 混选/纯解散不删媒体本体 → 不展示同步删除选项（合集解散走合集传播机制）；
    // 纯删媒体才有意义提供「从所有设备删除」与「同时删除本地文件」。
    // 不能写成三元表达式：两分支各含 await 时 analyzer 视互为 async gap，
    // 两处 context 都报 use_build_context_synchronously（CI warning 致命）。
    final DeleteDecision? decision;
    CollectionOwnedSubscriptions subscriptions =
        CollectionOwnedSubscriptions.none;
    bool deleteSubscriptions = true;
    if (collectionCount == 0) {
      // 「同时删除本地文件」只在选中集里至少有一条是本地文件时才摆出来
      // （全是远端流就没有文件可删，与同步勾选框「兑现不了就不显示」同一纪律）。
      // 只取选中的那些行（BUG-4748：原来整表 listAll 再过滤，大库全选时白读一遍）。
      final List<VideoBookRow> targetRows = await widget.repo.getByBookUids(
        targetUids,
      );
      final bool anyLocalFile = targetRows.any(videoBookHasLocalFiles);
      // 「只删文件，保留记录」一档：至少一条有本机原件、还没归档才摆。
      if (!mounted) return;
      final Future<VideoArchivePlan>? archivePlan =
          targetRows.any(videoBookArchivable) ? _planArchive(targetUids) : null;
      final DeleteConfirmChoice? choice = await showDeleteOrArchiveConfirm(
        context,
        title: t.dialog_delete,
        message: message,
        archive: archivePlan == null ? null : _archiveOptionFor(archivePlan),
        db: ref.read(appProvider).database,
        localFilesSubtitle: anyLocalFile
            ? t.delete_local_files_video_desc
            : null,
        statisticsSubtitle: t.delete_statistics_video_desc,
      );
      if (choice is ArchiveFilesChoice) {
        if (!mounted || _batchDeleteInFlight) return;
        _batchDeleteInFlight = true;
        final FushiProgressDialogHandle progress = showFushiProgressDialog(
          context: context,
          title: t.video_library_delete_progress_title,
          message: t.video_library_delete_progress_removing(n: mediaCount),
        );
        try {
          await _archiveVideos(
            (await archivePlan!).bookUids,
            syncMark: choice.syncMark,
          );
        } finally {
          progress.close();
          _batchDeleteInFlight = false;
        }
        if (mounted) _exitSelectionMode();
        return;
      }
      decision = (choice as DeleteEntriesChoice?)?.decision;
    } else {
      // 订阅快照在弹框前定死（删合集后归属线就断了，见
      // [CollectionOwnedSubscriptions]）；勾选态在框关后照读。
      subscriptions = await CollectionOwnedSubscriptions.load(
        ref.read(appProvider).database,
        targetCollectionIds,
      );
      if (!mounted) return;
      final String? subscriptionsLabel = subscriptions.deleteLabel;
      decision = await showAppDialog<DeleteDecision>(
        context: context,
        builder: (BuildContext ctx) => FushiAlertDialog(
          title: Text(t.dialog_delete),
          content: subscriptionsLabel == null
              ? Text(message)
              : StatefulBuilder(
                  builder: (BuildContext ctx, StateSetter setDialogState) =>
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(message),
                          // 与 FushiDestructiveConfirmDialog 的勾选行同一写法：
                          // 整行是唯一停靠点，Checkbox 只做显示。
                          FushiListItem(
                            key: const ValueKey<String>(
                              'batch-dissolve-delete-subscriptions',
                            ),
                            density: FushiListDensity.compact,
                            padding: EdgeInsets.zero,
                            titleMaxLines: 3,
                            title: Text(subscriptionsLabel),
                            leading: ExcludeFocus(
                              child: IgnorePointer(
                                child: FushiCheckbox(
                                  value: deleteSubscriptions,
                                  onChanged: (_) {},
                                ),
                              ),
                            ),
                            onTap: () => setDialogState(
                              () => deleteSubscriptions = !deleteSubscriptions,
                            ),
                          ),
                        ],
                      ),
                ),
          actions: <Widget>[
            FushiTextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: Text(t.dialog_cancel),
            ),
            FushiTextButton(
              onPressed: () => Navigator.pop(
                ctx,
                const DeleteDecision(scope: DeleteScope.keepLocalOnly),
              ),
              child: Text(
                t.dialog_delete,
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
            ),
          ],
        ),
      );
    }
    if (decision == null || !mounted || _batchDeleteInFlight) return;

    // 35YfcYO-zR：上万条删除要跑一阵，确认之后立刻挂上不可点掉的进度对话框（同时
    // 挡住重复点删除），按删除阶段更新文案 / 进度，结束（含失败）一定关掉。
    _batchDeleteInFlight = true;
    final FushiProgressDialogHandle progress = showFushiProgressDialog(
      context: context,
      title: t.video_library_delete_progress_title,
      message: t.video_library_delete_progress_removing(
        n: mediaCount + collectionCount,
      ),
    );
    try {
      await _runBatchDelete(
        decision: decision,
        targetUids: targetUids,
        targetCollectionIds: targetCollectionIds,
        collectionCount: collectionCount,
        subscriptions: subscriptions,
        deleteSubscriptions: deleteSubscriptions,
        progress: progress,
      );
    } finally {
      progress.close();
      _batchDeleteInFlight = false;
    }
  }

  /// [_batchDeleteConfirm] 点头之后的真删除（进度对话框已挂上）。
  Future<void> _runBatchDelete({
    required DeleteDecision decision,
    required Set<String> targetUids,
    required Set<int> targetCollectionIds,
    required int collectionCount,
    required CollectionOwnedSubscriptions subscriptions,
    required bool deleteSubscriptions,
    required FushiProgressDialogHandle progress,
  }) async {
    final AppModel appModel = ref.read(appProvider);
    final FushiDatabase db = appModel.database;
    // 先解散选中合集（只删合集容器 + 成员引用行，绝不删媒体本体）。
    // 用确认框弹出前定死的那份目标，不重新读选中集——否则删除量与用户刚点头的
    // 数字对不上。
    final Set<int> toDissolve = targetCollectionIds;
    // 订阅先于合集删：合集一没，后台下一轮轮询就可能按身份把它重建出来。
    if (deleteSubscriptions) await subscriptions.delete(db);
    int dissolved = 0;
    for (final int id in toDissolve) {
      final int removed = await db.deleteMediaCollection(id);
      if (removed > 0) dissolved++;
    }
    // 再删选中散卡的媒体本体（现状语义）。
    // 目标集在确认框弹出前就定死（[targetUids]），删除时不重新读 `_selectedUids`
    // ——否则删除量与用户刚点头的数字对不上。
    final Set<String> toDelete = targetUids;
    final VideoLibraryDeleteResult result;
    try {
      result = await deleteVideoBooksWithDecision(
        repo: widget.repo,
        database: db,
        pipeline: appModel.downloadCenter.videoDownloadPipelineService,
        bookUids: toDelete,
        decision: decision,
        afterDeleteBeforeReclaim: () async {
          if (!mounted) return;
          _exitSelectionMode();
          _refreshAfterTagChange();
          await _waitForVideoCardsToUnmount();
        },
        onProgress: (VideoLibraryDeleteProgress p) =>
            _showBatchDeleteProgress(progress, p),
      );
    } on Exception catch (e, stack) {
      // BUG-2754：整批删除抛出（如刮削清理占着操作闸门）不能半截中断、无提示、
      // 卡在多选里——退出多选、刷新到库里真实状态，并把原因告诉用户。逐条失败
      // 不走这里（它们汇总在 result.failed 里，由下方统一提示）。
      ErrorLogService.instance.log('HomeVideoPage.batchDelete', e, stack);
      if (!mounted) return;
      _exitSelectionMode();
      _refreshAfterTagChange();
      FushiToast.show(
        msg: t.video_library_delete_failed(reason: '$e'),
        severity: ToastSeverity.error,
      );
      return;
    }
    final int deleted = result.deleted;
    // 纯解散合集时上面的视频删除集合为空，仍需刷新页面。
    if (toDelete.isEmpty && mounted) {
      _exitSelectionMode();
      _refreshAfterTagChange();
      await _waitForVideoCardsToUnmount();
    }
    if (!mounted) return;
    // 复查 #7：零成功（deleted==0 且 dissolved==0）时兜底文案按「选择构成」诚实分派——
    // 只选散卡（collectionCount==0）说「已删除 0 个」，否则说「已解散 0 个合集」；不再
    // 无条件谎报解散类别（对齐 BUG-439 诚实计数精神）。纯删媒体分支用视频专用文案
    // （batch_delete_success_video，develop 新增 key）。
    final String successMsg = deleted > 0 && dissolved > 0
        ? t.batch_delete_mixed_success(n: deleted, m: dissolved)
        : deleted > 0
        ? t.batch_delete_success_video(n: deleted)
        : collectionCount == 0
        ? t.batch_delete_success_video(n: deleted)
        : t.batch_dissolve_success(m: dissolved);
    // 全部失败时只报失败（下方 reportVideoLibraryDeleteFailures），不再叠一条
    // 「已删除 0 个」。
    if (deleted > 0 || dissolved > 0 || result.failed.isEmpty) {
      FushiToast.show(
        msg: successMsg,
        severity: deleted > 0 || dissolved > 0
            ? ToastSeverity.success
            : ToastSeverity.warning,
      );
    }
    reportVideoLibraryDeleteFailures(
      result,
      source: 'HomeVideoPage.batchDeleteLocalFiles',
    );
  }

  /// 把一次删除进度写进对话框：删行、压缩数据库阶段不定态，回收阶段按已处理 /
  /// 总数。
  void _showBatchDeleteProgress(
    FushiProgressDialogHandle handle,
    VideoLibraryDeleteProgress p,
  ) {
    if (handle.isClosed) return;
    switch (p.stage) {
      case VideoLibraryDeleteStage.removingEntries:
        handle.progress.value = null;
      case VideoLibraryDeleteStage.cleaningUp:
        handle.message.value = t.video_library_delete_progress_cleanup;
        handle.progress.value = p.total <= 0 ? null : p.done / p.total;
      case VideoLibraryDeleteStage.compacting:
        // VACUUM 按整库大小走，给不出比例；停在 100% 会像卡住了。
        handle.message.value = t.video_library_delete_progress_cleanup;
        handle.progress.value = null;
    }
  }

  Future<void> _waitForVideoCardsToUnmount() async {
    try {
      // 删行已落库：取与库对齐的快照立即落，被删的卡片在下一帧卸下。
      _pendingLibrary = await VideoLibraryProjection.of(
        appModelNoUpdate.database,
      ).current();
      _applyPendingLibrary();
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (_) {
      // 读缓存失败由订阅的错误回调呈现；删除收尾是 best-effort，照常继续。
    }
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
  }

  /// 批量打标签：共享标签选择器 [showTagPicker]（每个标签三态：全有/部分/全无），
  /// 应用到所有选中视频书（落库经 addTagToVideoBook / removeTagFromVideoBook）与
  /// 选中合集（合集本身 / 合集内全部条目二选一），关闭后刷新映射。
  Future<void> _batchShowTagPicker() async {
    // 幽灵键会让 bookTags 的外键插入抛异常，而弹窗把落库 await 在 loading 态里，
    // 一抛就永远转圈（卡死）。必须在开弹窗前剔干净。
    if (!await _pruneStaleSelection() || !mounted) return;
    final Set<String> localUids = _selectedLocalUids;
    final TagTargets targets = TagTargets(
      media: <MediaRef>[
        for (final String uid in localUids)
          MediaRef(kind: MediaKind.video, entryKey: uid),
      ],
      collectionIds: _selectedCollectionIds.toList()..sort(),
    );
    if (targets.isEmpty) return;
    await showTagPicker(context, targets: targets);
    if (!mounted) return;
    ref.invalidate(allTagsProvider);
    ref.invalidate(collectionTagMapProvider);
    ref.invalidate(filteredCollectionIdsProvider);
    _refreshAfterTagChange();
  }

  /// 打开「管理来源」对话框（视频来源库）。关闭后刷新列表（扫描可能新增视频）。
  Future<void> _openManageSources() async {
    await showAppDialog<void>(
      context: context,
      builder: (_) => const MediaSourcesDialog(kind: SourceLibraryKind.video),
    );
    // 注意：本对话框管的是**扫描根**（本地目录 / SFTP / FTP 源库），改不了互联对端，
    // 所以这里不做远端缓存失效——换对端的失效由 [remoteLibraryCacheProvider] 订阅
    // `InterconnectSyncBackend.sessionIdentityRevision` 统一处理（BUG-1180）。
    // 这里仍传 remote: true，是因为扫描可能让本地与远端的去重结果变化。
    if (mounted) _refresh(remote: true);
  }

  /// 「导入」视图的整页落点（经 [HomeVideoPage.importDropPort] 转来，BUG-4857）。
  ///
  /// 与库页落点同一套分类与意图判定，唯一区别是不做视频卡命中：本页此刻藏在
  /// Offstage 里，卡片注册表里留的是上次可见时的屏幕矩形，拿导入视图上的落点去
  /// 命中会把字幕错挂到一张看不见的卡上。
  ///
  /// 「拖入文件夹 → 登记常驻来源」在这里等到落库扫描完才返回：导入视图正显示
  /// 来源色块，它在 [VideoLibraryDropPort.drop] 返回后重读来源（库页落点没有
  /// 来源区要刷新，照旧不等）。
  Future<void> _importSurfaceDrop(List<String> paths, Offset globalPosition) =>
      _handleVideoDrop(
        paths,
        globalPosition,
        cardTargets: false,
        awaitSourceChanges: true,
      );

  /// 拖放到视频 tab 时的处理：分类文件 → 局部坐标转屏幕坐标命中卡片 → 决策意图。
  ///
  /// [globalPosition] 为 [FushiFileDropTarget] 透出的 Flutter global/view 坐标，
  /// 可直接交给卡片注册表命中（注册表存的是同一坐标系的屏幕矩形）。
  /// [cardTargets] = false：落点不在库页上（导入视图），不命中视频卡。
  /// [awaitSourceChanges] = true：登记来源的那一支等到落库扫描完才返回（调用方
  /// 要在返回后重读来源列表）。
  Future<void> _handleVideoDrop(
    List<String> paths,
    Offset globalPosition, {
    bool cardTargets = true,
    bool awaitSourceChanges = false,
  }) async {
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    // 必须注入 isDirectory 谓词：不传的话目录落进 unknown，视频页对「拖入文件夹」
    // 完全静默（用户报的「拖文件夹没反应」）。分类只记录事实，目录算什么由
    // decideDropIntent 按落点表面决定。
    // 目录判定与盘根探测先 async 做完再交给纯函数分类器（BUG-3756：拖进来的常是
    // 网络盘上的文件 / 蓝光盘目录，同步 stat 冷目录要数秒、冻结 UI isolate）。
    // 各路径并发判（一次往返，不逐个串行等网络盘）。
    final List<bool> isDirectory = await Future.wait(<Future<bool>>[
      for (final String path in paths) FileSystemEntity.isDirectory(path),
    ]);
    final List<String> directoryPaths = <String>[
      for (int i = 0; i < paths.length; i++)
        if (isDirectory[i]) paths[i],
    ];
    final List<String?> discRootList = await Future.wait(<Future<String?>>[
      for (final String path in directoryPaths)
        blurayDiscRootForDirectory(path),
    ]);
    final Map<String, String> discRoots = <String, String>{
      for (int i = 0; i < directoryPaths.length; i++)
        if (discRootList[i] != null) directoryPaths[i]: discRootList[i]!,
    };
    // await 期间页面可能已销毁或被别的路由盖住：再判一次，与入口同一口径。
    if (!mounted || (route != null && !route.isCurrent)) return;
    final Set<String> directories = directoryPaths.toSet();
    final DroppedFiles files = classifyDroppedFiles(
      paths,
      isDirectory: directories.contains,
      blurayDiscRootForDirectory: (String directory) => discRoots[directory],
    );
    debugPrint(
      '[fushi-drop] [home-video] classified '
      'videos=${files.videos.length} audios=${files.audios.length} '
      'playlists=${files.playlists.length} '
      'blurayDiscs=${files.blurayDiscs.length} '
      'subtitles=${files.subtitles.length} books=${files.books.length} '
      'dictionaries=${files.dictionaries.length} unknown=${files.unknown.length} '
      'global=$globalPosition',
    );
    final VideoBookRow? hit = cardTargets
        ? _cardDropRegistry.hitTest(globalPosition)
        : null;
    final DropIntent intent = decideDropIntent(
      surface: DropSurface.video,
      files: files,
      cardHit: hit != null,
    );
    switch (intent) {
      case DropIntent.importNewVideo:
        // 拖入的**每个**视频都要导入。旧实现只取 `files.videos.first`，多选拖入时
        // 其余文件被静默丢弃（用户报「手动拖多个影片进去只会导入第一个」）。
        // VideoImportDialog 结构上是单条目的（每条视频各有标题/字幕/元数据要确认），
        // 所以这里排成队列逐个预填，而不是硬塞一个批量模式进对话框。
        // 同批拖入的纯音频不进视频库，交给音乐库（反馈 QAondMh4M5）。
        unawaited(_openVideoImportQueue(files.videos, files.subtitles));
        if (files.pureAudios.isNotEmpty) {
          unawaited(_sendDroppedAudioToMusic(files.pureAudios));
        }
      case DropIntent.importAudioToMusic:
        unawaited(_sendDroppedAudioToMusic(files.pureAudios));
      case DropIntent.addFolderAsSource:
        final Future<void> adding = _addDroppedFoldersAsSources(
          files.videoSourceFolders,
        );
        if (awaitSourceChanges) {
          await adding;
        } else {
          unawaited(adding);
        }
      case DropIntent.importNewPlaylist:
        _openPlaylistImportPrefilled(playlistPath: files.playlists.first);
      case DropIntent.importVideoUrl:
        // 拖入网络流 URL → 打开视频导入对话框预填 URL 并自动导入（TODO-1306）。
        _openStreamImportPrefilled(streamUrl: files.urls.first);
      case DropIntent.importTorrent:
        // 拖入 .torrent → 下载中心「添加任务」对话框预填种子，内容类型预填视频。
        // 与页头按钮同一入口：后端未配时同样弹引导，不在这里另写一套。下载中心
        // 关掉时给可见提示（与书架同一形态），不静默。
        if (!appModel.moduleVisibility.isEnabled(ModuleId.browse)) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(FushiSnackBar(content: Text(t.module_disabled_hint)));
          return;
        }
        unawaited(
          downloadsUiFeature.required.showManualTaskDialog(
            context: context,
            appModel: appModel,
            torrentPaths: files.torrents,
          ),
        );
      case DropIntent.attachToVideoCard:
        // 字幕拖到具体视频卡：直接挂到那张卡所代表的**现有**视频书（不重新导入）。
        // 旧实现走 _openVideoImportPrefilled→VideoImportDialog._doImport，对已存在
        // 视频重算 singleVideoBookUid 触发同名去重、建 `video/<name> (2)` 重复条目，
        // 字幕没挂到原视频（TODO-079 根因）。
        // 结果所有者是 [_attachSubtitleToVideoCard] 自己：它 await 落库、把每种
        // 结果都变成 SnackBar。这里显式 unawaited 而不是裸丢 Future——drop 回调
        // 是同步的，没有调用栈能承接异步失败（BUG-1504）。
        unawaited(_attachSubtitleToVideoCard(hit!, files.subtitles.first));
      case DropIntent.needCardTarget:
        debugPrint('[fushi-drop] [home-video] intent=needCardTarget');
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.drag_drop_need_card_target)),
        );
      case DropIntent.unsupportedSurface:
        debugPrint('[fushi-drop] [home-video] intent=unsupportedSurface');
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.drag_drop_unsupported_on_video)),
        );
      case DropIntent.importNewBook:
      case DropIntent.attachToBookCard:
      // 漫画意图只由 books/manga 表面产出（video 表面不可能命中），列在此处
      // 仅为穷尽 switch。
      case DropIntent.importNewManga:
      case DropIntent.unsupportedMangaArchive:
      case DropIntent.importBookArchive:
      case DropIntent.ignore:
        break;
    }
  }

  /// 复用 [VideoImportDialog] 打开方式，预填视频/字幕路径（**新建导入**用）。对话框
  /// 按文件名派生 bookUid，用户确认后保存，关闭后刷新列表。「把字幕挂到已有视频卡」
  /// 不走这里——它会对已存在视频重算 bookUid 触发同名去重建重复条目（TODO-079），
  /// 改走 [_attachSubtitleToVideoCard] 直接对命中卡 bookUid 落库。
  /// 拖入文件夹 → 登记成视频扫描根并扫描（每个拖入的目录各一条）。
  ///
  /// 媒体类型取自**当前页面**（视频页恒 `video`），不从目录内容猜——这正是用户要的
  /// 「以打开的页面为准」。走共享的 [addLocalFolderAsSource]，与来源页「添加本地
  /// 文件夹」按钮产出完全相同的来源行。
  Future<void> _addDroppedFoldersAsSources(List<String> directories) async {
    int added = 0;
    int folders = 0;
    bool audioCdTaken = false;
    for (final String dir in directories) {
      // 音频 CD 抓轨后按「仅此一次」导入、不登记来源（BUG-3312），结果已自己提示。
      final bool isAudioCd = await importAudioCdIfPresent(
        context,
        db: appModel.database,
        dir: dir,
      );
      if (!mounted) return;
      if (isAudioCd) {
        audioCdTaken = true;
        continue;
      }
      folders++;
      final AddLocalFolderResult result = await addLocalFolderAsSource(
        db: appModel.database,
        // 视频来源不扫书，没有有声书要转录。
        transcribeAudiobook: null,
        kind: SourceLibraryKind.video,
        path: dir,
      );
      switch (result.outcome) {
        case AddLocalFolderOutcome.added:
          added++;
        case AddLocalFolderOutcome.duplicate:
          break;
      }
      if (!mounted) return;
    }
    if (!mounted) return;
    if (added > 0 || audioCdTaken) _refresh();
    if (folders == 0) return;
    FushiToast.show(
      msg: added > 0
          ? t.drag_drop_folder_source_added
          : t.drag_drop_folder_source_exists,
      severity: added > 0 ? ToastSeverity.success : ToastSeverity.warning,
    );
  }

  /// 拖入的纯音频交给音乐库（反馈 QAondMh4M5：纯音频不进视频库）。已被音乐来源覆盖的
  /// 重扫那个来源，其余逐个「仅此一次」导入，入库仍走音乐模块自己的扫描。
  Future<void> _sendDroppedAudioToMusic(List<String> audios) async {
    final MusicAudioIntakeResult r = await MusicAudioIntake(
      appModel.database,
    ).importAudioFiles(audios);
    if (!mounted) return;
    if (r.errors.isNotEmpty) {
      FushiToast.show(
        msg: t.video_drop_audio_music_failed(error: r.errors.first),
        severity: ToastSeverity.warning,
      );
      return;
    }
    if (!r.handedOver) return;
    FushiToast.show(
      msg: t.video_drop_audio_sent_to_music(count: audios.length),
      severity: ToastSeverity.success,
    );
  }

  /// 逐个导入拖入的多个视频。
  ///
  /// 字幕配对：只有一个视频时沿用历史行为（把第一条字幕给它）；多个视频时按**文件
  /// 名主干**配对（`EP01.mkv` ↔ `EP01.srt`），配不上就不给——多集拖入时把同一条字幕
  /// 挂到每一集比不挂更糟。
  ///
  /// 用户在某一条上点取消只跳过该条，队列继续：拖 5 个进来、其中 1 个不想要，不应该
  /// 连带取消另外 4 个。
  Future<void> _openVideoImportQueue(
    List<String> videos,
    List<String> subtitles,
  ) async {
    for (final String video in videos) {
      if (!mounted) return;
      final String? subtitle = videos.length == 1
          ? (subtitles.isNotEmpty ? subtitles.first : null)
          : subtitleForVideoByStem(video, subtitles);
      await _openVideoImportPrefilled(videoPath: video, subtitlePath: subtitle);
    }
  }

  Future<void> _openVideoImportPrefilled({
    required String videoPath,
    String? subtitlePath,
  }) async {
    final String? bookUid = await showAppDialog<String>(
      context: context,
      builder: (_) => VideoImportDialog(
        repo: widget.repo,
        // 拖入的是用户原始位置上的文件。
        initialVideo: PickedFilePath(path: videoPath, isRealPath: true),
        initialSubtitlePath: subtitlePath,
      ),
    );
    if (bookUid != null) _refresh();
  }

  /// 拖入 m3u8/m3u 播放列表：打开 [VideoImportDialog] 并预填 playlist 路径，对话框
  /// 自动解析多集落库（与手动点「播放列表」按钮同一路径），关闭后刷新列表。
  Future<void> _openPlaylistImportPrefilled({
    required String playlistPath,
  }) async {
    final String? bookUid = await showAppDialog<String>(
      context: context,
      builder: (_) => VideoImportDialog(
        repo: widget.repo,
        initialPlaylistPath: playlistPath,
      ),
    );
    if (bookUid != null) _refresh();
  }

  /// 拖入网络流 URL（浏览器地址栏/链接）→ 打开 [VideoImportDialog] 预填 URL，对话框
  /// 可播时自动走 [_importStreamUrl] 导入（进视频书架），关闭后刷新列表（TODO-1306）。
  Future<void> _openStreamImportPrefilled({required String streamUrl}) async {
    final String? bookUid = await showAppDialog<String>(
      context: context,
      builder: (_) =>
          VideoImportDialog(repo: widget.repo, initialStreamUrl: streamUrl),
    );
    if (bookUid != null) _refresh();
  }

  /// 把拖到某张视频卡上的外挂字幕挂到**那张卡代表的现有视频书**（TODO-079）。
  ///
  /// 经 [attachSubtitleToVideoBook]：拷盘到 `<appDocs>/video_subtitles/` → 解析 cue →
  /// 对命中卡 `book.bookUid` 原子 saveSubtitleSelection（源指针 + cue），下次进播放页
  /// 直接 `loadCues` 命中。不新建视频书、不去重加后缀（修掉旧重复导入路径的 bug）。
  ///
  /// **本方法是这条拖放链路的结果所有者**（BUG-1504）：drop 回调是同步的、只负责
  /// 发起，成败一律由这里 await 到手再变成 SnackBar。[attachSubtitleToVideoBook]
  /// 是全函数（不抛），所以「无人接的异步异常」不再可能——每种结果都有文案，且
  /// 文案与字幕搜索页安装路径同源（[subtitleAttachMessage]）。
  Future<void> _attachSubtitleToVideoCard(
    VideoBookRow book,
    String subtitlePath,
  ) async {
    final SubtitleAttachResult result = await attachSubtitleToVideoBook(
      repo: widget.repo,
      book: book,
      subtitlePath: subtitlePath,
    );
    debugPrint(
      '[fushi-drop] [home-video] attachSubtitle outcome=${result.outcome.name} '
      'cueFailure=${result.cueFailure?.name} bookUid=${book.bookUid} '
      'cues=${result.cueCount} label=${result.label}',
    );
    if (!mounted) return;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    if (result.outcome == SubtitleAttachOutcome.attached) _refresh();
    messenger.showSnackBar(
      FushiSnackBar(
        content: Text(subtitleAttachMessage(result, title: book.title)),
      ),
    );
  }

  /// 块3：批量「组合」按钮三档自适应（[classifyCombine]）。视频选择键是裸 bookUid，
  /// 经 shelfSelectionToEntry 编成 ('video', uid)：
  /// - 仅散卡 → 命名弹窗新建合集（[_combineCreateNew]）；
  /// - 恰 1 合集 + 若干散卡 → 散卡并入该合集（[_combineAddToExisting]，不弹命名）；
  /// - ≥2 合集（可带散卡）→ 合并成一个（[_combineMergeCollections]，默认名=成员最多合集名）。
  /// 全部走既有 DAO（createMediaCollection / addToCollection / deleteMediaCollection）。
  Future<void> _batchCombineIntoSeries() async {
    // 幽灵键会让 addToCollection 撞外键，且它挂在无人 catch 的路径上——用户只会
    // 看到「点了没反应」，以为合集建好了。先剔干净再分档。
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = ref.read(appProvider).database;
    final List<int> collectionIds = _selectedCollectionIds.toList()..sort();
    // 成员序按标题自然序落盘，不用 `_selectedUids`（LinkedHashSet）的点选顺序：
    // 框选一整季建出来的合集此前「选集」列表是乱的（BUG-1436）。三档共用同一份
    // 已排好的 refs。
    final Map<String, String> titleByUid = <String, String>{
      for (final VideoBookRow b in _visibleVideos) b.bookUid: b.title,
    };
    final List<ShelfEntryRef> looseRefs = sortNewCollectionMembersNaturally(
      <ShelfEntryRef>[
        for (final String uid in _selectedLocalUids)
          if (shelfSelectionToEntry(uid, ShelfSelectionSurface.video)
              case final ShelfEntryRef ref)
            ref,
      ],
      titleOf: (ShelfEntryRef r) => titleByUid[r.entryKey] ?? r.entryKey,
      books: false,
    );
    final CombineTier tier = classifyCombine(
      collectionCount: collectionIds.length,
      looseCount: looseRefs.length,
    );
    switch (tier) {
      case CombineTier.noop:
        return;
      case CombineTier.createNew:
        await _combineCreateNew(db, looseRefs);
      case CombineTier.addToExisting:
        await _combineAddToExisting(db, collectionIds.single, looseRefs);
      case CombineTier.mergeCollections:
        await _combineMergeCollections(db, collectionIds, looseRefs);
    }
  }

  /// 档1：仅散卡 → 命名弹窗新建合集，逐条 addToCollection。
  Future<void> _combineCreateNew(
    FushiDatabase db,
    List<ShelfEntryRef> refs,
  ) async {
    // TODO-1125 B：预填合集默认名——把选中视频标题经 parseVideoFilename 去集号得系列名，
    // 再取最长公共前缀；推导为空则兜底 t.series_default_name（「新系列」）。
    final Set<String> selectedUids = _selectedLocalUids;
    final List<String> memberSeries = <String>[
      for (final VideoBookRow book in _visibleVideos)
        if (selectedUids.contains(book.bookUid))
          parseVideoFilename(book.title).series,
    ];
    final String defaultName = deriveSeriesDefaultName(
      memberSeries,
      fallback: t.series_default_name,
    );
    // TODO-947：把选中的前 4 个视频封面传进命名弹窗，铺成手机文件夹式网格缩略预览。
    final List<Widget> previewCovers = <Widget>[
      for (final VideoBookRow book in _visibleVideos)
        if (selectedUids.contains(book.bookUid)) _buildCover(book),
    ].take(4).toList();
    final String? name = await showCollectionNameDialog(
      context: context,
      title: t.create_series,
      initialName: defaultName,
      previewCovers: previewCovers,
    );
    if (name == null || !mounted) return;
    final int collectionId = await db.createMediaCollection(name);
    await db.addAllToCollection(collectionId, <CollectionMemberAddition>[
      for (final ShelfEntryRef ref in refs)
        CollectionMemberAddition.of(ref.mediaType, ref.entryKey),
    ]);
    if (!mounted) return;
    _exitSelectionMode();
    await _loadLibraryMaps();
    FushiToast.show(msg: t.series_created, severity: ToastSeverity.success);
  }

  /// 档2：恰 1 合集 + 若干散卡 → 散卡并入该合集（不弹命名）。
  Future<void> _combineAddToExisting(
    FushiDatabase db,
    int collectionId,
    List<ShelfEntryRef> refs,
  ) async {
    await db.addAllToCollection(collectionId, <CollectionMemberAddition>[
      for (final ShelfEntryRef ref in refs)
        CollectionMemberAddition.of(ref.mediaType, ref.entryKey),
    ]);
    if (!mounted) return;
    _exitSelectionMode();
    await _loadLibraryMaps();
    FushiToast.show(
      msg: t.batch_add_to_collection_success(n: refs.length),
      severity: ToastSeverity.success,
    );
  }

  /// 档3：≥2 合集（可带散卡）→ 合并成一个。目标 = 成员最多合集（其名作默认名，
  /// 确认框可改名）；目标吸收其余合集成员（addToCollection）+ 散卡加入，其余合集
  /// deleteMediaCollection 解散（只解除分组，不删媒体本体）。
  Future<void> _combineMergeCollections(
    FushiDatabase db,
    List<int> collectionIds,
    List<ShelfEntryRef> refs,
  ) async {
    final Map<int, List<MediaCollectionItemRow>> itemsById =
        <int, List<MediaCollectionItemRow>>{};
    for (final int id in collectionIds) {
      itemsById[id] = await db.getCollectionItems(id);
    }
    final MergeTargetChoice choice =
        chooseMergeTarget(<({int id, String name, int memberCount})>[
          for (final int id in collectionIds)
            (
              id: id,
              name: _collectionsById[id]?.name ?? '',
              memberCount: itemsById[id]!.length,
            ),
        ]);
    if (!mounted) return;
    final String? name = await showCollectionNameDialog(
      context: context,
      title: t.collection_merge_title,
      initialName: choice.defaultName,
    );
    if (name == null || !mounted) return;
    final int targetId = choice.targetId;
    // 复查 #6（TOCTOU）：确认框开着期间同步进源合集的新成员，由合并入口按源合集
    // 当前成员行搬家一并带上。
    await mergeMediaCollectionsInto(
      db,
      targetId: targetId,
      sourceIds: collectionIds,
    );
    await db.addAllToCollection(targetId, <CollectionMemberAddition>[
      for (final ShelfEntryRef ref in refs)
        CollectionMemberAddition.of(ref.mediaType, ref.entryKey),
    ]);
    await db.renameMediaCollection(targetId, name);
    if (!mounted) return;
    _exitSelectionMode();
    await _loadLibraryMaps();
    FushiToast.show(msg: t.collection_merged, severity: ToastSeverity.success);
  }

  /// 此刻可遥控的电脑（页头遥控按钮只在非空时出现）。
  List<VideoRemoteTarget> _videoRemoteTargets = const <VideoRemoteTarget>[];

  /// 遥控探测的记代：只认最后一轮的结果，旧轮次晚到时丢弃。
  int _videoRemoteProbeGeneration = 0;

  void _onVideoRemoteConfigChanged() {
    unawaited(_refreshVideoRemoteTargets());
  }

  Future<void> _refreshVideoRemoteTargets() async {
    final int generation = ++_videoRemoteProbeGeneration;
    final Future<List<VideoRemoteTarget>> Function()? injected =
        widget.videoRemoteTargetsLoader;
    List<VideoRemoteTarget> targets;
    try {
      targets = injected != null
          ? await injected()
          : await probeVideoRemoteTargets(
              repository: SyncRepository(appModelNoUpdate.database),
            );
    } catch (_) {
      targets = const <VideoRemoteTarget>[];
    }
    if (!mounted || generation != _videoRemoteProbeGeneration) return;
    setState(() => _videoRemoteTargets = targets);
  }

  /// 页头遥控按钮：一台直接进遥控页；多台先选（默认选中上次那台）。
  Future<void> _openVideoRemote() async {
    final List<VideoRemoteTarget> targets = _videoRemoteTargets;
    if (targets.isEmpty) return;
    final SyncRepository syncRepo = SyncRepository(appModelNoUpdate.database);
    VideoRemoteTarget target = targets.first;
    if (targets.length > 1) {
      final String? last = await syncRepo.getVideoRemoteLastHostId();
      if (!mounted) return;
      final String? hostId = await showFushiChoiceDialog<String>(
        context: context,
        title: t.video_remote_title,
        icon: FushiIcons.remoteControl,
        selected: last,
        options: <FushiChoiceOption<String>>[
          for (final VideoRemoteTarget candidate in targets)
            FushiChoiceOption<String>(
              value: candidate.hostId,
              label: candidate.displayName,
              icon: FushiIcons.laptop,
            ),
        ],
      );
      if (hostId == null || !mounted) return;
      target = targets.firstWhere(
        (VideoRemoteTarget candidate) => candidate.hostId == hostId,
      );
      await syncRepo.setVideoRemoteLastHostId(hostId);
      if (!mounted) return;
    }
    await Navigator.push(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoRemotePage(
          repository: syncRepo,
          peer: target.peer,
          hostKey: target.hostId,
        ),
      ),
    );
  }

  /// [playlistCollectionId] 非空 = 作为某 playlist 合集的一集打开（播放器据此建剧集面板/
  /// 上下集/连播）；null = 独立单视频打开（散视频卡）。
  Future<void> _open(VideoBookRow book, {int? playlistCollectionId}) async {
    await _showAnime4kFirstUsePromptIfNeeded();
    if (!mounted) return;
    // 路由构造走共享顶层入口 [openLocalVideoBook]（dashboard 续播同一条路径）。
    await openLocalVideoBook(
      context: context,
      repo: widget.repo,
      bookUid: book.bookUid,
      playlistCollectionId: playlistCollectionId,
    );
    // 从播放器返回后刷新：继续观看 hero / 概览统计 / 卡片观看进度行都依赖
    // lastPositionMs 与 watch-stats，播完不刷会展示陈旧数据（对抗审查确认）。
    // 走窄刷新——理由与边界见 [_refreshAfterPlayback]。
    if (mounted) _refreshAfterPlayback();
  }

  /// [id] 这条远端视频在哪个来源上能取流：live 来源（互联 / 媒体服务器）就是它
  /// 自己；云盘目录给它的分块流播 client（后端不支持按范围读时 null = 只能下载）。
  RemoteVideoClient? _streamClientOf(String id) =>
      _liveClientOf(id) ?? _cloudClientOf(id)?.streamingClient();

  /// 合集连播的成员与每个成员的取流来源（拍板台 pr4581-remote-sources）。
  ///
  /// 互联 / 媒体服务器 / 云盘并存后，一部合集的成员可能分属不同来源；播放器按成员
  /// 各自的来源取流（[openRemoteVideoStream] 的 `memberClients`），所以跨来源合集照样
  /// 整部连播。只略去此刻没有任何来源能取流的成员（来源已不可用、云盘后端不支持
  /// 流播），[startIndex] 随之换算到留下的列表里。全部能播时原样返回同一个列表对象。
  ({
    List<RemoteVideoInfo>? members,
    Map<String, RemoteVideoClient> clients,
    int startIndex,
  })
  _playableCollection(
    RemoteVideoInfo video,
    RemoteVideoClient launchClient,
    List<RemoteVideoInfo>? members,
    int startIndex,
  ) {
    if (members == null) {
      return (
        members: null,
        clients: const <String, RemoteVideoClient>{},
        startIndex: startIndex,
      );
    }
    final List<RemoteVideoInfo> playable = <RemoteVideoInfo>[];
    final Map<String, RemoteVideoClient> clients =
        <String, RemoteVideoClient>{};
    for (final RemoteVideoInfo m in members) {
      final RemoteVideoClient? c = m.id == video.id
          ? launchClient
          : _streamClientOf(m.id);
      if (c == null) continue;
      playable.add(m);
      if (!identical(c, launchClient)) clients[m.id] = c;
    }
    if (playable.length == members.length) {
      return (members: members, clients: clients, startIndex: startIndex);
    }
    return (
      members: playable,
      clients: clients,
      startIndex: playable.indexWhere((RemoteVideoInfo m) => m.id == video.id),
    );
  }

  Future<void> _openRemote(
    RemoteVideoInfo video, {
    List<RemoteVideoInfo>? collectionMembers,
    int startIndex = 0,
    // 云盘视频的「播放（流播）」动作显式传入 [CloudStreamVideoClient]；缺省按这条
    // 视频所在来源的 live 能力（互联 / 媒体服务器）走。
    RemoteVideoClient? streamClient,
  }) async {
    final RemoteVideoClient? client = streamClient ?? _liveClientOf(video.id);
    if (client == null) {
      // #4：云后端视频无 live host、不能流播；短按 = 下载入库（对齐书侧短按=下载语义），
      // 而不是静默 return（占位卡点了像没反应）。仅当它来自云盘时分派；来源不明时
      // _downloadRemote 自身会给「不可达」提示。
      if (_cloudClientOf(video.id) != null) {
        await _downloadRemote(video);
        return;
      }
      // 来源已不可用：给反馈并重取清单，而不是静默无反应。
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.remote_video_unavailable)),
        );
        setState(() {
          _remoteFuture = _loadRemoteVideos(forceRefresh: true);
        });
      }
      return;
    }
    // 打开远端播放页后再弹首次着色器提示（而非提示阻塞导航）：远端入口的契约是
    // 「点击立即建立远端流」（home_video_remote_interconnect_test），把一次性的着色器
    // 提示放到 await 导航前会让远端串流请求永远不发出（TODO-026 回归）。提示是纯信息
    // 性的（只置 videoAnime4kPromptShown），叠加在已打开的播放页之上即可，不必先于导航。
    // 远端来源多个并存时，一部合集的成员可能分属不同来源：每个成员配上它自己的
    // 取流来源，跨来源合集照样整部连播（[_playableCollection]）。
    final ({
      List<RemoteVideoInfo>? members,
      Map<String, RemoteVideoClient> clients,
      int startIndex,
    })
    playable = _playableCollection(
      video,
      client,
      collectionMembers,
      startIndex,
    );
    unawaited(
      openRemoteVideoStream(
        context: context,
        repo: widget.repo,
        client: client,
        video: video,
        collectionMembers: playable.members,
        memberClients: playable.clients,
        startIndex: playable.startIndex,
      ),
    );
    await _showAnime4kFirstUsePromptIfNeeded();
  }

  Future<void> _showAnime4kFirstUsePromptIfNeeded() async {
    // 移动端不弹「开启超分(Anime4K)」首次提示（TODO-874）：着色器超分在手机上掉帧、
    // 发热（参见 video_shader_mobile_perf_hint 文案），不该主动劝用户开启；仅桌面端
    // 保留此一次性提示。纯抑制——不置 videoAnime4kPromptShown 标记（零副作用，桌面端
    // 跨平台同步时仍能在桌面首次弹出）。单点拦截即覆盖 _open / _openRemote 两调用点。
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      return;
    }
    final AppModel appModel = ref.read(appProvider);
    if (appModel.prefsRepo.videoAnime4kPromptShown) return;
    await appModel.prefsRepo.setVideoAnime4kPromptShown();
    if (!mounted) return;
    // 首次打开视频的提示：除「知道了」外给一个「一键下载并启用」按钮（用户诉求 4），
    // 点它即下载推荐画质着色器（「中」档 = Anime4K Fast）并启用，不必自己摸进设置。
    final bool? download = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => FushiAlertDialog(
        title: Text(t.video_shader_first_use_title),
        content: Text(t.video_shader_first_use_body),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t.dialog_close),
          ),
          FushiFilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t.video_shader_first_use_download),
          ),
        ],
      ),
    );
    if (download == true && mounted) {
      await _downloadAndEnableDefaultShaderTier();
    }
  }

  /// 一键下载并启用「中」档（Anime4K Fast）：下载预设文件到着色器目录，再原子写
  /// mpv 内置缩放开关（开）+ 启用集（中档着色器），即下次打开视频生效。带 SnackBar 反馈。
  ///
  /// 不弹复杂进度对话框（首次提示场景从简）：下载用阻塞 await，开始/结束各一条提示。
  Future<void> _downloadAndEnableDefaultShaderTier() async {
    final AppModel appModel = ref.read(appProvider);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      FushiSnackBar(content: Text(t.video_shader_downloading)),
    );
    const VideoShaderTier tier = VideoShaderTier.medium;
    final Anime4kPreset? preset = shaderTierSpec(tier).preset;
    if (preset == null) return;
    Anime4kDownloadResult? result;
    try {
      result = await downloadAnime4kFiles(preset);
    } catch (_) {
      result = null;
    }
    if (!mounted) return;
    if (result == null || result.downloaded.isEmpty) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.video_shader_download_failed)),
      );
      return;
    }
    // 从目录现有文件按该档叠加顺序过滤出有序启用集。
    final List<String> present = await listShaderFiles();
    final List<String> enabled = orderedEnabledForTier(tier, present.toSet());
    final VideoMpvConfig cfg = VideoMpvConfig.decode(
      appModel.prefsRepo.videoMpvConfig,
    ).copyWith(highQuality: true);
    await appModel.prefsRepo.setVideoMpvConfig(VideoMpvConfig.encode(cfg));
    await appModel.prefsRepo.setVideoShadersEnabled(
      encodeEnabledShaders(enabled),
    );
    if (!mounted) return;
    messenger.showSnackBar(
      FushiSnackBar(
        content: Text(
          result.allOk
              ? t.video_shader_download_done(count: result.downloaded.length)
              : t.video_shader_download_partial(
                  ok: result.downloaded.length,
                  failed: result.failed.length,
                ),
        ),
      ),
    );
  }

  Future<void> _downloadRemote(RemoteVideoInfo video) async {
    final RemoteVideoSource? source = _remoteSourceOf(video.id);
    // #3: 服务不可达 / 未鉴权时给明确提示，不再静默 return（用户点了像没反应）。
    if (source == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_video_unavailable)));
      return;
    }
    // 根因修复（TODO-819）：下载任务委托给 app 级 InterconnectDownloadManager 而非
    // 本页 State —— 故切 tab / 退页 / 本页 dispose 时下载仍在管理器里推进到底，重进
    // 页面只 ref.watch 订阅渲染进度。manager 自身去重（同 id 在跑则忽略）。
    // #6 续传口径按分支写实：互联走 host live 下载引擎、Jellyfin / Emby / Plex 走
    // 媒体服务器续传下载（都是 Range + `.part`，中断留 part 下次可续，BUG-5042）；云后端
    // 分支（CloudRemoteVideoClient.getRemoteVideo）是整文件重下，失败清残片、无断点续传。
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    if (manager.isRunning(video.id)) return;

    final Future<void> Function() start = await _prepareRemoteDownload(
      video,
      source,
      manager,
    );
    try {
      await start();
    } on RemoteDownloadCancelled {
      // 用户在下载中心点了暂停：任务停在暂停态、`.part` 留着，不是失败。
      return;
    } catch (e) {
      debugPrint('[home-video] remote video download failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_video_download_failed)),
      );
      return;
    }
    if (!mounted) return;
    // 刷新列表让新建的 VideoBooks 行立即出现（并把已下载视频从「配对设备」区去重隐藏）。
    _refresh();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.remote_video_downloaded)));
  }

  /// BUG-2458：批量栏「下载」——把选中的远端占位卡逐个交给既有单本下载链
  /// （[_downloadRemote]，任务归 [InterconnectDownloadManager] 所有、与本页生命周期
  /// 无关），先退出多选态；进度 / 失败落在各卡副行上（[_remoteDownloadMeta]）。
  ///
  /// 选中键只是身份，占位对象要回到最近一次远端目录里找；目录已刷新、已下载入库
  /// 被去重隐藏的键找不到就跳过。**串行**：管理器只按 id 去重、无并发上限，
  /// 「全选 → 下载」若一帧内扇出 N 个并行下载 + 落库，对手机端 host 是真实压力；
  /// 逐个 await 让批量与用户逐张点的节奏等价。服务不可达进循环前判一次、只提示一次。
  Future<void> _batchDownloadSelectedRemote() async {
    final Set<String> keys = _selectedRemoteKeys;
    if (keys.isEmpty) return;
    final _RemoteVideoState? state = _lastRemoteState;
    _exitSelectionMode();
    if (state == null) return;
    if (_remoteVideoSources.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_video_unavailable)));
      return;
    }
    for (final RemoteVideoInfo video in state.videos) {
      if (!keys.contains(_remoteVideoSelectionKey(video))) continue;
      // 页面卸载后停止派发：已起的任务归管理器继续跑到底。
      if (!mounted) return;
      await _downloadRemote(video);
    }
  }

  /// 把一条远端视频的下载装配成**可延迟启动**的启动器：目标路径、传输原语、收尾
  /// 登记全在此刻解析，启动器本身不再碰 `ref` / 本页 State——合集批下载
  /// （[_downloadRemoteMembers]）串行排队时，轮到后面的成员起跑时本页可能早已 dispose。
  ///
  /// TODO-2119：下载本身是所有源的共同能力，不再分派——[RemoteVideoSource] 各自
  /// 实现续传口径（互联 host live 引擎、媒体服务器续传下载 Range + `.part` 可续；云盘
  /// 整文件重下）。
  /// bookUid 用稳定的远端 video.id（与 dedupeRemoteVideos 去重键一致：upsert 同行不
  /// 撞键），故下载好的视频立即出现在列表、并从混排占位区去重隐藏。
  Future<Future<void> Function()> _prepareRemoteDownload(
    RemoteVideoInfo video,
    RemoteVideoSource source,
    InterconnectDownloadManager manager,
  ) async {
    final _RemoteVideoDownloadPlan plan = _remoteDownloadPlan(
      video,
      source,
      await _remoteDownloadDestination(video),
    );
    return () => plan.start(manager);
  }

  /// [_prepareRemoteDownload] 的本体：落点 [dest] 由调用方给（新下载按命名规则
  /// 派生，续传沿用清单里记的落点——那才是 `.part` 所在）。
  _RemoteVideoDownloadPlan _remoteDownloadPlan(
    RemoteVideoInfo video,
    RemoteVideoSource source,
    File dest,
  ) {
    // 收尾登记仍按源分流：互联要回填外挂字幕 + host 断点，云盘要按资产名取封面、
    // 且没有字幕/进度可回填。这是两种源**真实**的能力差异，不是样板分支。分流看的是
    // 这条视频**自己的**来源 [source]（多个来源并存，反馈 k5Ey2AglAf）。
    final InterconnectDownloadComplete onComplete = switch (source) {
      final RemoteVideoClient client =>
        (File downloaded) =>
            _registerDownloadedVideo(client, video, downloaded),
      final CloudRemoteVideoClient cloud =>
        (File downloaded) =>
            _registerDownloadedCloudVideo(cloud, video, downloaded),
      _ => throw StateError(
        'remote video source ${source.remoteLibrarySourceId} '
        'has no download registration',
      ),
    };
    return _RemoteVideoDownloadPlan(
      video: video,
      source: source,
      dest: dest,
      onComplete: onComplete,
    );
  }

  /// BUG-2714：把上次没下完、进程就被杀掉的远端视频下载接回来。
  ///
  /// 真相是 `remote_videos/` 下与 `.part` 并排的续传清单：只接**同一来源**、且
  /// 该视频仍在本次远端清单里的（来源换了或对端删了片子，part 的归属就不可信，
  /// 留给用户下次手动点下载时覆盖）。用户上次主动暂停的只以暂停态登记进下载
  /// 中心；其余串行自动续（与合集整批下载同一理由：单台 host，不并发抢带宽）。
  ///
  /// 每个页面实例每条只接一次（[_resumeAttempted]）：清单刷新是高频事件，失败的
  /// 续传不该每次刷新都重打一轮。
  Future<void> _resumeInterruptedRemoteDownloads(
    RemoteVideoSource source,
    List<RemoteVideoInfo> videos,
  ) async {
    // 测试注入了落点时不碰真实文档目录。
    if (widget.remoteVideoDownloadDestination != null) return;
    final List<InterconnectVideoResumeRecord> records;
    try {
      records = await InterconnectVideoResumeStore.scan(
        await AppPaths.remoteVideosDirectory(),
      );
    } catch (e) {
      debugPrint('[home-video] scan resume manifests failed: $e');
      return;
    }
    if (records.isEmpty || !mounted) return;
    final Map<String, RemoteVideoInfo> byId = <String, RemoteVideoInfo>{
      for (final RemoteVideoInfo video in videos) video.id: video,
    };
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    final List<_RemoteVideoDownloadPlan> autoResume =
        <_RemoteVideoDownloadPlan>[];
    for (final InterconnectVideoResumeRecord record in records) {
      if (record.sourceId != source.remoteLibrarySourceId) continue;
      final RemoteVideoInfo? video = byId[record.videoId];
      if (video == null || !_resumeAttempted.add(record.videoId)) continue;
      final InterconnectDownloadTask? task = manager.taskFor(video.id);
      if (task != null && (task.isRunning || task.isPaused)) continue;
      final _RemoteVideoDownloadPlan plan = _remoteDownloadPlan(
        video,
        source,
        record.dest,
      );
      if (!record.paused) {
        autoResume.add(plan);
        continue;
      }
      int? received;
      try {
        received = await record.partFile.length();
      } catch (_) {
        received = null;
      }
      plan.registerPaused(
        manager,
        receivedBytes: received,
        totalBytes: record.totalBytes,
      );
    }
    // 串行续传：成员之间不撤保活（见 holdKeepAliveDuring）。
    await manager.holdKeepAliveDuring(() async {
      for (final _RemoteVideoDownloadPlan plan in autoResume) {
        try {
          await plan.start(manager);
        } catch (e) {
          // 失败 / 暂停的状态已落在任务快照里（下载中心与卡片角标可见）。
          debugPrint('[home-video] auto-resume ${plan.video.id} stopped: $e');
          continue;
        }
        if (mounted) _refresh();
      }
    });
  }

  /// 合集整体下载（#6）：把 [collection] 里**只在对端**的成员 [members] 串行排进
  /// [InterconnectDownloadManager.startBatch]。成员清单来自本地
  /// `media_collection_items`（合集清单经 `/api/library/collections` 跨端同步，
  /// 客户端本地必然有 host 侧成员行）+ 共享远端视频清单，不需要新 wire 端点。
  /// 已在跑的成员跳过；没有可下载成员时明确提示而不是静默。
  Future<void> _downloadRemoteMembers(
    MediaCollectionRow collection,
    List<RemoteVideoInfo> members,
  ) async {
    if (_remoteVideoSources.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_video_unavailable)));
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    final String batchId = InterconnectDownloadManager.collectionBatchId(
      collection.id,
    );
    if (manager.isBatchRunning(batchId)) return;
    final List<RemoteVideoInfo> pending = <RemoteVideoInfo>[
      for (final RemoteVideoInfo video in members)
        if (!manager.isRunning(video.id)) video,
    ];
    if (pending.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_collection_download_nothing)),
      );
      return;
    }
    // 先把整批启动器解析完再起跑：启动器不依赖本页 State（见 _prepareRemoteDownload）。
    // 远端来源多个并存时一部合集的成员可能分属不同来源：每个成员从它自己的来源下。
    final List<Future<void> Function()> starters = <Future<void> Function()>[];
    for (final MapEntry<RemoteVideoSource, List<RemoteVideoInfo>> group
        in groupRemoteVideosBySource(pending, _remoteSourceOf).entries) {
      final RemoteVideoSource source = group.key;
      // 原盘标题（`.mpls` / DVD title）不是一个能单独存下来的文件：按盘整体下载
      // （远端原盘第二期，一张盘一个任务），其余成员照旧逐集下载。
      final List<RemoteVideoInfo> discMembers = <RemoteVideoInfo>[
        for (final RemoteVideoInfo video in group.value)
          if (isRemoteDiscMemberFileName(video.fileName)) video,
      ];
      if (discMembers.isNotEmpty) {
        starters.addAll(
          await _prepareRemoteDiscDownloads(discMembers, source, manager),
        );
      }
      for (final RemoteVideoInfo video in group.value) {
        if (isRemoteDiscMemberFileName(video.fileName)) continue;
        starters.add(await _prepareRemoteDownload(video, source, manager));
      }
    }
    if (starters.isEmpty) return;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(
          content: Text(
            t.remote_collection_download_started(count: pending.length),
          ),
        ),
      );
    }
    final InterconnectDownloadBatch batch = await manager.startBatch(
      id: batchId,
      title: collection.name,
      starters: starters,
    );
    if (!mounted) return;
    _refresh();
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(
          t.remote_collection_download_done(
            ok: batch.completed,
            failed: batch.failed,
          ),
        ),
      ),
    );
  }

  /// 远端原盘整盘下载的启动器：按盘分组（一张盘签发一次共享会话、一个任务），每个
  /// 启动器在起跑时**重新签发**会话——任务可能被暂停很久，旧会话 token 早已按空闲
  /// 过期；盘身份（discKey）变了就是 host 上换了盘，按失败报而不是接着下。
  /// 对端不支持（老 host）或全部签发失败时给出原因并返回空表。
  Future<List<Future<void> Function()>> _prepareRemoteDiscDownloads(
    List<RemoteVideoInfo> members,
    RemoteVideoSource source,
    InterconnectDownloadManager manager,
  ) async {
    if (source is! RemoteDiscShareSource) {
      _showDiscDownloadNotice(t.video_disc_remote_download_unsupported);
      return const <Future<void> Function()>[];
    }
    final RemoteDiscShareSource discSource = source as RemoteDiscShareSource;
    final ({List<RemoteDiscShare> shares, List<RemoteVideoInfo> failed})
    grouped;
    try {
      grouped = await groupRemoteDiscMembers(
        members,
        discSource.openRemoteDiscShare,
      );
    } on RemoteDiscShareUnsupported {
      _showDiscDownloadNotice(t.video_disc_remote_download_unsupported);
      return const <Future<void> Function()>[];
    }
    if (grouped.failed.isNotEmpty) {
      _showDiscDownloadNotice(t.remote_video_download_failed);
    }
    final Directory root = Directory(
      p.join((await AppPaths.remoteVideosDirectory()).path, 'discs'),
    );
    final Map<String, RemoteVideoInfo> byId = <String, RemoteVideoInfo>{
      for (final RemoteVideoInfo video in _lastRemoteState?.videos ?? members)
        video.id: video,
      for (final RemoteVideoInfo video in members) video.id: video,
    };
    final VideoBookRepository repo = widget.repo;
    final RemoteCollectionAdoptionService adoption =
        RemoteCollectionAdoptionService(appModelNoUpdate.database);
    return <Future<void> Function()>[
      for (final RemoteDiscShare share in grouped.shares)
        if (!manager.isRunning(
          InterconnectDownloadManager.discTaskId(share.manifest.discKey),
        ))
          () => _startRemoteDiscDownload(
            share: share,
            source: discSource,
            manager: manager,
            localRoot: remoteDiscLocalRoot(root.path, share.manifest),
            repo: repo,
            adoption: adoption,
            remoteById: byId,
          ),
    ];
  }

  /// 起跑（或续跑）一张盘的整盘下载。不碰本页 State：批里排在后面的盘起跑时本页
  /// 可能早已 dispose。
  static Future<void> _startRemoteDiscDownload({
    required RemoteDiscShare share,
    required RemoteDiscShareSource source,
    required InterconnectDownloadManager manager,
    required String localRoot,
    required VideoBookRepository repo,
    required RemoteCollectionAdoptionService adoption,
    required Map<String, RemoteVideoInfo> remoteById,
  }) async {
    final String anyTitle = share.titles.isEmpty ? '' : share.titles.first.id;
    RemoteDiscShare current = share;
    await manager.startDiscDownload(
      discKey: share.manifest.discKey,
      title: share.manifest.name,
      dest: File(localRoot),
      discard: () => discardRemoteDiscDownload(localRoot),
      run:
          (
            File dest, {
            void Function(double progress)? onProgress,
            void Function(int received, int? total)? onBytes,
            Future<void>? cancelSignal,
          }) async {
            if (anyTitle.isNotEmpty) {
              final RemoteDiscShare fresh = await source.openRemoteDiscShare(
                anyTitle,
              );
              if (fresh.manifest.discKey != share.manifest.discKey) {
                throw StateError('the disc on the paired device changed');
              }
              current = fresh;
            }
            await downloadRemoteDisc(
              manifest: current.manifest,
              localRoot: dest.path,
              fetch:
                  (
                    DiscShareFile file,
                    File target, {
                    void Function(int received, int? total)? onBytes,
                    Future<void>? cancelSignal,
                  }) => source.downloadRemoteDiscFile(
                    current,
                    file,
                    target,
                    onBytes: onBytes,
                    cancelSignal: cancelSignal,
                  ),
              onBytes: (int received, int total) {
                onBytes?.call(received, total);
                if (total > 0) onProgress?.call(received / total);
              },
              cancelSignal: cancelSignal,
            );
          },
      onComplete: (File dest) async {
        await registerDownloadedRemoteDisc(
          repo: repo,
          adoption: adoption,
          share: current,
          localRoot: dest.path,
          remoteById: remoteById,
        );
      },
    );
  }

  void _showDiscDownloadNotice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(message)));
  }

  /// 合集卡右键「下载远端集」：先按详情页同一路径解析成员槽，取远端子集交给
  /// [_downloadRemoteMembers]。
  Future<void> _downloadRemoteCollection(MediaCollectionRow collection) async {
    final CollectionRemoteContext? remote = _collectionRemoteContext();
    if (remote == null) return;
    final List<CollectionEpisodeSlot> slots = await loadCollectionEpisodeSlots(
      repository: widget.repo,
      collectionId: collection.id,
      loadRemoteMembers: remote.loadRemoteMembers,
    );
    await _downloadRemoteMembers(collection, <RemoteVideoInfo>[
      for (final CollectionEpisodeSlot slot in slots)
        if (slot.remote case final RemoteVideoInfo info) info,
    ]);
  }

  /// 把刚下载到本机的对端视频 [dest] 登记成本地 [VideoBooksCompanion] 行，使其出现在
  /// 视频列表（TODO-820）。bookUid 直接取远端稳定 [RemoteVideoInfo.id]——与
  /// [dedupeRemoteVideos] 的去重键一致，故 upsert 语义下重复下载同一视频只覆盖同一行、
  /// 不产生重复条目，且下载后该视频从「配对设备」区消失、进入本地列表。
  ///
  /// 字幕：host 字幕原语 [RemoteVideoClient.getRemoteVideoSubtitle] 就绪，[video]
  /// 标记 [RemoteVideoInfo.hasSubtitle] 时下载外挂字幕落地、解析成 cue 一并写入，使
  /// 下载来的视频可查词/句导航。封面：host 下发 [RemoteVideoInfo.coverUrl]（`/cover`
  /// 端点，含刮削封面），client 具备 [RemoteCoverFetcher] 能力时先拉 host 封面落盘；
  /// 无 coverUrl / 拉取失败再退回本地抽帧 [extractVideoCover]（桌面 ffmpeg；移动端
  /// 无则留空占位）。此前这里无条件抽帧，host 上刮好的封面下载后变成一帧截图（7c）。
  ///
  /// `importedAt` / `completedAt` 镜像 host 值（旧 host 不带 importedAt 时才用本机
  /// now）：远端占位卡按 host 的 importedAt 排序、按 host 的 completedAt 画已看完角标，
  /// 下载落地后同一条目不该在「按导入时间」里跳位、也不该丢掉已看完标记。
  /// 本机开始拥有的时刻 `localAddedAt` 不经这里传：由 `upsertVideoBook` 单点记成
  /// 落地那一刻（v118，删除墓碑仲裁与首页「最近添加」读它）。
  Future<void> _registerDownloadedVideo(
    RemoteVideoClient client,
    RemoteVideoInfo video,
    File dest,
  ) async {
    final String bookUid = video.id;
    final RemoteCollectionAdoptionService adoption =
        RemoteCollectionAdoptionService(appModelNoUpdate.database);
    final ({String? source, String? format, List<AudioCue> cues}) subtitle =
        await _downloadRemoteSubtitleForBook(client, video, bookUid);
    // 身份是对端的视频 id：本机文件就是它的落点，重复下载覆盖同一行。
    (await VideoLibraryIntake(widget.repo.database).admitLocalFiles(
      <LocalVideoFileAdmission>[
        LocalVideoFileAdmission(
          path: dest.path,
          identity: VideoUidIdentity(bookUid),
          prepare: videoRowDraft(
            VideoRowDraft(
              title: video.title,
              fields: VideoBooksCompanion(
                subtitleSource: Value<StoredSubtitleSource?>(
                  subtitle.source == null
                      ? null
                      : storedSubtitleSourceOf(subtitle.source!),
                ),
                subtitleFormat: Value<String?>(subtitle.format),
                embeddedSubtitleTrack: subtitle.source == null
                    ? const Value<int?>(0)
                    : const Value<int?>(null),
                importedAt: Value(
                  video.importedAt ?? DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            ),
          ),
        ),
      ],
      atomicity: VideoAdmissionAtomicity.allOrNothing,
    )).single.admittedOrThrow;
    await widget.repo.progress.adoptRemoteCompleted(
      bookUid,
      completedAt: video.completedAt,
      markedAt: video.completedMarkedAtMs,
    );
    await adoption.adoptVideo(video);
    if (subtitle.cues.isNotEmpty) {
      await widget.repo.saveCues(bookUid: bookUid, cues: subtitle.cues);
    }
    // tags 稳健档：LWW 合并 host 传来的标签时钟 + 移除墓碑（删除/改名传播、防复活）。
    // host 带 tagsAddedAt/tagTombstones（v2）→ mergeRemoteVideoTags；旧 host 只有 tags
    // 名单 → 合成 addedAt=1 退化为「只增 + 尊重本地移除墓碑」（向后兼容）。
    if (video.tagsAddedAt.isNotEmpty ||
        video.tagTombstones.isNotEmpty ||
        video.tags.isNotEmpty) {
      final Map<String, int> remoteAddedAt = video.tagsAddedAt.isNotEmpty
          ? video.tagsAddedAt
          : <String, int>{
              for (final String name in video.tags)
                if (name.isNotEmpty) name: 1,
            };
      await widget.repo.mergeRemoteVideoTags(
        bookUid,
        remoteAddedAt: remoteAddedAt,
        remoteTombstones: video.tagTombstones,
      );
    }
    // 封面（先 host 封面、再抽帧）是慢的可选增强，绝不能挡在建行前——否则用户
    // 「下载完」要等到封面结束才看到视频。这里建行已落库，封面单独落好后再
    // updateCover 回写并刷新一次（extractVideoCover 内部已吞失败返 null，移动端无
    // ffmpeg 时留空占位，与本地导入一致）。
    final VideoScrapeOperationLease? coverLease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (coverLease == null) return;
    try {
      final bool wroteCover = await VideoCoverMutationGate.runExclusive(
        () async {
          final CoverMetaStore? coverMetaStore =
              await prepareAutoFrameCoverWrite(bookUid);
          if (coverMetaStore == null) return false;
          final String? hostCover = await _fetchHostCoverToDisk(
            client,
            video,
            bookUid,
          );
          final String? coverPath =
              hostCover ??
              await extractVideoCover(videoPath: dest.path, bookUid: bookUid);
          if (coverPath == null) return false;
          await widget.repo.updateCover(
            bookUid,
            rootRegistry.toStored(coverPath),
          );
          return commitAutoFrameCoverWrite(coverMetaStore, bookUid);
        },
      );
      if (wroteCover && mounted) _refresh();
    } finally {
      coverLease.release();
    }
  }

  /// 把 host 下发的封面（[RemoteVideoInfo.coverUrl]，`/cover` 端点）拉到
  /// `remote_videos/<uid>.cover.jpg`，返回落盘路径；无 coverUrl / client 不具备
  /// [RemoteCoverFetcher] 能力 / 拉取失败 / 空响应一律返回 null 让调用方退回抽帧。
  Future<String?> _fetchHostCoverToDisk(
    RemoteVideoClient client,
    RemoteVideoInfo video,
    String bookUid,
  ) async {
    final String? coverUrl = video.coverUrl;
    final RemoteCoverFetcher? fetcher = remoteCoverFetcherFor(client);
    if (coverUrl == null || coverUrl.isEmpty || fetcher == null) return null;
    try {
      final Uint8List bytes = await fetcher.fetchRemoteCover(coverUrl);
      if (bytes.isEmpty) return null;
      final File coverDest = await _remoteCoverDestination(bookUid);
      // 经收口写：bookUid 稳定 ⇒ 同一远端视频重下就是**同路径覆盖**，裸
      // writeAsBytes 不驱逐解码缓存，重下后照旧画旧封面（BUG-1118 的回归形态）。
      // applyCoverBytes 把「落稳 rename + 双键 evict」收在一个函数里。
      await MediaCoverService.applyCoverBytes(
        bytes: bytes,
        destPath: coverDest.path,
      );
      return coverDest.path;
    } catch (e) {
      debugPrint('[home-video] host video cover download failed: $e');
      return null;
    }
  }

  /// 把刚下载到本机的**云后端**视频 [dest] 登记成本地 [VideoBooksCompanion] 行
  /// （多端库联合视图 §2.2/§2.6）。与 [_registerDownloadedVideo] 同一「勿双重导入」语义
  /// （bookUid = 稳定的远端 [RemoteVideoInfo.id]，入库单一入口按 uid 覆盖同一行），但云清单
  /// 无外挂字幕/标签，故：无字幕（回退内嵌轨 0）、无标签重建；封面先试云端封面资产
  /// （[CloudRemoteVideoClient.getRemoteVideoCover]，可选），无则本地抽帧兜底。
  Future<void> _registerDownloadedCloudVideo(
    CloudRemoteVideoClient cloud,
    RemoteVideoInfo video,
    File dest,
  ) async {
    final String bookUid = video.id;
    // 身份是云清单的视频 id：本机文件就是它的落点，重复下载覆盖同一行。
    (await VideoLibraryIntake(widget.repo.database).admitLocalFiles(
      <LocalVideoFileAdmission>[
        LocalVideoFileAdmission(
          path: dest.path,
          identity: VideoUidIdentity(bookUid),
          prepare: videoRowDraft(
            VideoRowDraft(
              title: video.title,
              fields: VideoBooksCompanion(
                // 云视频无外挂字幕：回退内嵌默认轨（与 _registerDownloadedVideo 无字幕分支一致）。
                embeddedSubtitleTrack: const Value<int?>(0),
                importedAt: Value(DateTime.now().millisecondsSinceEpoch),
              ),
            ),
          ),
        ),
      ],
      atomicity: VideoAdmissionAtomicity.allOrNothing,
    )).single.admittedOrThrow;
    await RemoteCollectionAdoptionService(
      appModelNoUpdate.database,
    ).adoptVideo(video);
    // tags 稳健档：合并云清单携带的标签 LWW 时钟（删除/改名传播、防复活）。空则 no-op。
    if (video.tagsAddedAt.isNotEmpty || video.tagTombstones.isNotEmpty) {
      await widget.repo.mergeRemoteVideoTags(
        bookUid,
        remoteAddedAt: video.tagsAddedAt,
        remoteTombstones: video.tagTombstones,
      );
    }
    // 封面：先试云端封面资产（可选，无封面记录返回 false 不抛）；失败/无则本地抽帧兜底。
    // 与建行解耦（抽帧走 ffmpeg 慢，绝不挡建行落库），抽好后 updateCover 回写并刷新一次。
    final VideoScrapeOperationLease? coverLease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (coverLease == null) return;
    try {
      final bool wroteCover = await VideoCoverMutationGate.runExclusive(
        () async {
          final CoverMetaStore? coverMetaStore =
              await prepareAutoFrameCoverWrite(bookUid);
          if (coverMetaStore == null) return false;
          try {
            final File coverDest = await _remoteCoverDestination(bookUid);
            if (await cloud.getRemoteVideoCover(bookUid, coverDest)) {
              await widget.repo.updateCover(
                bookUid,
                rootRegistry.toStored(coverDest.path),
              );
              return await commitAutoFrameCoverWrite(coverMetaStore, bookUid);
            }
          } catch (e) {
            debugPrint('[home-video] cloud video cover download failed: $e');
          }
          final String? coverPath = await extractVideoCover(
            videoPath: dest.path,
            bookUid: bookUid,
          );
          if (coverPath == null) return false;
          await widget.repo.updateCover(
            bookUid,
            rootRegistry.toStored(coverPath),
          );
          return commitAutoFrameCoverWrite(coverMetaStore, bookUid);
        },
      );
      if (wroteCover && mounted) _refresh();
    } finally {
      coverLease.release();
    }
  }

  /// 云视频封面下载落点：`<documents>/remote_videos/<safeUid>.cover.jpg`（与视频落点
  /// 同目录，重复下载覆盖同一副本）。
  /// 远端（互联 host / 云盘）封面的本机落盘路径。
  Future<File> _remoteCoverDestination(String bookUid) async {
    final Directory dir = await AppPaths.remoteVideosDirectory();
    await dir.create(recursive: true);
    final String safeUid = safeWindowsFileName(bookUid);
    return File(p.join(dir.path, '$safeUid.cover.jpg'));
  }

  /// 下载并解析对端外挂字幕（TODO-820）：返回外挂字幕落地路径 / 格式 / 解析出的 cue。
  /// [video] 无可下载文本字幕（[RemoteVideoInfo.hasSubtitle]==false）时返回三者皆空，
  /// 由调用方退回内嵌默认轨。字幕落 `<appDocs>/video_subtitles/`（与本地导入同目录），
  /// 文件名据稳定 bookUid 派生（重复下载覆盖同一副本，不堆垃圾）。
  Future<({String? source, String? format, List<AudioCue> cues})>
  _downloadRemoteSubtitleForBook(
    RemoteVideoClient client,
    RemoteVideoInfo listInfo,
    String bookUid,
  ) async {
    // BUG-1891：Jellyfin/Emby 的清单不再带 MediaSources（它是全库枚举里最贵的
    // 一段），所以清单里的 hasSubtitle 退化成服务器的粗粒度 HasSubtitles（图形轨
    // 也算 true）且 subtitleFileName 为空 —— 后者会让下面按扩展名选解析器的那行
    // 恒落 srt，ASS 轨会被 srt 解析器解成 0 条 cue。这里按需补齐一次单条目详情
    // （只在真要下字幕时打一次 /Items/{id}），拿到精确文本轨与真实文件名。
    // 互联 / 云盘清单本来就是全量下发，不实现该能力，走不到这条分支、零额外请求。
    // 经 Object? 中转促成类型提升：RemoteVideoDetailFetch 是能力接口，不是
    // RemoteVideoClient 的子类型，直接 is 判断不会提升接收者。
    final Object fetcher = client;
    RemoteVideoInfo video = listInfo;
    if (fetcher is RemoteVideoDetailFetch && video.subtitleFileName == null) {
      try {
        video = await fetcher.remoteVideoDetail(video);
      } catch (e) {
        // 补齐失败不该把整条下载路径拖死：退回清单值，最差就是回到补齐前的行为。
        debugPrint('[home-video] remote video detail failed: $e');
      }
    }
    if (!video.hasSubtitle) {
      return (source: null, format: null, cues: const <AudioCue>[]);
    }
    final String ext = _remoteSubtitleExtension(video.subtitleFileName);
    // TODO-935 E0：经唯一入口 [AppPaths] 派生 `<documents>/video_subtitles`。
    final Directory dir = await AppPaths.videoSubtitlesDirectory();
    await dir.create(recursive: true);
    // BUG-1125：旧手写字符集漏了反斜杠（`[\/:*?"<>|]` 只转义了 `/`），id 含 `\`
    // 时字幕会落到与封面（[_remoteCoverDestination] 走全集）不同的目录。统一走
    // 共享 helper 根修。
    final String safeUid = safeWindowsFileName(video.id);
    final File subDest = File(p.join(dir.path, '$safeUid.$ext'));
    await client.getRemoteVideoSubtitle(video.id, subDest);
    final String content = await readTextWithEncoding(subDest);
    final List<AudioCue> cues = await parseSubtitleCues(
      content: content,
      format: ext,
      bookUid: bookUid,
    );
    return (source: subDest.path, format: ext, cues: cues);
  }

  /// 从 host 提供的字幕文件名取真实扩展名（保留 `.ass/.ssa/.vtt/.srt` 解析语义）；
  /// 缺失/无扩展名时回退 `srt`（host 文本字幕最常见格式）。纯函数。
  String _remoteSubtitleExtension(String? subtitleFileName) {
    if (subtitleFileName == null || subtitleFileName.isEmpty) return 'srt';
    final String ext = p
        .extension(subtitleFileName)
        .replaceFirst('.', '')
        .toLowerCase();
    return ext.isEmpty ? 'srt' : ext;
  }

  Future<File> _remoteDownloadDestination(RemoteVideoInfo video) async {
    final Future<File> Function(RemoteVideoInfo video)? injected =
        widget.remoteVideoDownloadDestination;
    if (injected != null) return injected(video);
    // TODO-935 E0：经唯一入口 [AppPaths] 派生 `<documents>/remote_videos`。
    final Directory dir = await AppPaths.remoteVideosDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, remoteVideoDownloadFileName(video)));
  }

  // ── 长按菜单 ──────────────────────────────────────────────────────

  /// 长按菜单头部的封面块：画 [image]（与打开菜单的那张卡同一个图源），没有图源
  /// 或解码失败时退回胶片占位。槽位是菜单的小封面卡，contain 完整显示、空带走
  /// [_coverBacking] 衬底（与 [_buildCover] 的非 poster 槽位同形）。
  Widget _menuCoverFor(ImageProvider? image) {
    if (image == null) return ShelfCoverPlaceholder(icon: FushiIcons.video);
    return _coverBacking(
      Image(
        image: image,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) =>
            ShelfCoverPlaceholder(icon: FushiIcons.video),
      ),
    );
  }

  /// 菜单里的动作要把封面交给只取一次快照、不会再重建的去处（原盘启动动画）时用：
  /// 封面还在探测时不传永远停在加载态的 [kPendingCoverImage]，按「没有封面」走。
  ImageProvider? _settledMenuCover(ImageProvider? cover) =>
      cover is PendingCoverImage ? null : cover;

  /// 长按视频卡：打开与书架书籍一致的封面背景动作面板。播放仍由卡片点击负责。
  ///
  /// [cover] / [title] 由打开菜单的那张卡传入、必须是它自己正在画的图源与标题
  /// （反馈 Lf32nO2gRK：首页行卡画刮削海报 + 作品名，菜单此前另走一条只认自身
  /// coverPath + 原始文件名的判据，头部就成了胶片占位 + 文件名）。各分区卡片的
  /// 取图 / 取名口径不同（首页行卡与「系列」刮削优先，「全部视频」按文件），菜单
  /// 不另立判据，跟卡走。
  ///
  /// [cover] 是取图函数而不是打开那一刻的图源：本地封面在网络盘冷目录上要异步探测
  /// 好几秒（BUG-3756），探测期间取到的是 [kPendingCoverImage]；菜单是独立路由，
  /// 若把那一刻的图源定死，探测落定后 page 的重建到不了菜单，头部就永远停在加载态
  /// （只剩空衬底）。菜单订阅 [_coverExistsRevision]，每次落定都重取一次。
  ///
  /// [selectable]：这张卡在多选里能单独勾选（散卡 / 列表行；合集成员卡不能）——
  /// 能的话菜单最前面给「选择」，从这里进多选并选中它。
  void _showVideoMenu(
    VideoBookRow book, {
    required ImageProvider? Function() cover,
    required String title,
    bool selectable = false,
  }) {
    final Future<void> menu = showMediaItemActions<void>(
      context: context,
      builder: (BuildContext dialogContext) => ValueListenableBuilder<int>(
        valueListenable: _coverExistsRevision,
        builder: (BuildContext _, int __, Widget? ___) => _buildVideoMenuFrame(
          dialogContext,
          book,
          cover: cover(),
          title: title,
          selectable: selectable,
        ),
      ),
    );
    _companionTrackMenu(book, menu);
  }

  /// [_showVideoMenu] 的面板本体；[cover] 是当前这一轮取到的图源（可能仍是
  /// [kPendingCoverImage]，落定后外层重建再换）。
  Widget _buildVideoMenuFrame(
    BuildContext dialogContext,
    VideoBookRow book, {
    required ImageProvider? cover,
    required String title,
    bool selectable = false,
  }) {
    return MediaItemDialogFrame(
      cover: _menuCoverFor(cover),
      coverBackdrop: cover,
      coverMaterial: ShelfCoverMaterial.glossyPoster,
      nsfw: MediaNsfwTarget.video(book.bookUid),
      title: title,
      // 不放「继续播放」主按钮：点卡本身就是播放，菜单里再放一个是重复入口
      // （#3803 用户拍板）。主操作行 = 选择 / 标记已看 / 观看统计（单集没有
      // 详情页与作品页，作品级入口在合集菜单上）。
      // 统一三库页卡菜单次序：重命名 → 封面/刮削 → 媒体特有 → 加入合集 →
      // 标签 → 删除（与书卡/游戏卡同一约定；「标签」原在首位，移到合集后）。
      // 最前面是「选择」：多选不再占页头按钮，长按 / 右键这张卡即从这里进入多选
      // 并选中它（设计稿 #video V2）。
      quickActions: <DialogQuickAction>[
        if (selectable && _cardMenuOffersSelect)
          DialogQuickAction(
            label: t.batch_select,
            icon: FushiIcons.checklist,
            group: DialogActionGroup.organize,
            slot: ItemMenuSlot.primary,
            onPressed: () {
              Navigator.pop(dialogContext);
              _enterSelectionWith(SelectionSlot.loose(book.bookUid));
            },
          ),
        if (collectDiscRefs(<VideoBookRow>[book]) case final List<DiscRef> discs
            when discs.isNotEmpty)
          DialogQuickAction(
            label: t.video_disc_open_menu,
            icon: FushiIcons.toc,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(
                openDiscSessionWithPicker(
                  context: context,
                  repo: widget.repo,
                  discs: discs,
                  cover: _settledMenuCover(cover),
                ),
              );
            },
          ),
        DialogQuickAction(
          label: t.video_rename,
          slot: ItemMenuSlot.edit,
          icon: Icons.drive_file_rename_outline,
          group: DialogActionGroup.organize,
          onPressed: () {
            Navigator.pop(dialogContext);
            _renameVideo(book);
          },
        ),
        DialogQuickAction(
          label: t.srt_import_pick_cover,
          slot: ItemMenuSlot.edit,
          icon: Icons.image_outlined,
          group: DialogActionGroup.organize,
          onPressed: () {
            Navigator.pop(dialogContext);
            _pickCover(book);
          },
        ),
        // 从视频画面选封面（拍板 wb8RZZbn90）：紧跟「选择封面图片」，同一条手选落盘。
        // 只对本地可抽帧的源出现（网络流 / .strm / 播放列表清单 / 蓝光分集虚拟路径
        // 抽不了帧）。
        if (isVideoFrameCoverPickableSource(
          rootRegistry.localPathOrEmpty(book.videoPath),
        ))
          DialogQuickAction(
            label: t.video_cover_from_frame,
            slot: ItemMenuSlot.edit,
            icon: Icons.photo_camera_back_outlined,
            group: DialogActionGroup.organize,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_pickFrameCover(book));
            },
          ),
        // 在线搜索封面（BUG-2999）：2026-08-23 把旧 Bangumi/TMDB 刮削链整条换成
        // canonical 资料源时，单集菜单的「在线匹配海报」随旧弹窗一起删了、没有
        // 接到新资料源上，设置封面从此只剩本地文件。这里接回到 AniDB / MAL /
        // TMDB 的同一条候选搜索。
        if (_onlineCoverController != null)
          DialogQuickAction(
            label: t.video_cover_online_search,
            slot: ItemMenuSlot.edit,
            icon: Icons.image_search_outlined,
            group: DialogActionGroup.organize,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_pickOnlineCover(book));
            },
          ),
        DialogQuickAction(
          label: t.add_to_collection,
          icon: Icons.collections_bookmark_outlined,
          group: DialogActionGroup.organize,
          onPressed: () {
            Navigator.pop(dialogContext);
            _addToCollection(book);
          },
        ),
        DialogQuickAction(
          label: t.tag_label,
          icon: Icons.sell_outlined,
          group: DialogActionGroup.organize,
          onPressed: () {
            Navigator.pop(dialogContext);
            _editTags(book);
          },
        ),
        // 内容语言：决定字幕用哪条字体链。自动值来自当前字幕轨声明的 language，
        // 但外挂 SRT 基本不带、内嵌轨的又常被打包者写错，所以必须能手动指定。
        DialogQuickAction(
          label: t.book_language_action,
          icon: Icons.translate,
          group: DialogActionGroup.settings,
          onPressed: () {
            Navigator.pop(dialogContext);
            _pickVideoLanguage(book);
          },
        ),
        // 「打开文件位置」：与书架书卡同一条动作、同一份文案。两道门都是必要条件，
        // 少一道就会画出点了必然失败的按钮——桌面才有文件管理器契约
        // （[currentRevealHost] 移动端为 null），而流媒体书 / 远端库的 `videoPath`
        // 是 URL，本机根本没有文件可定位（[videoBookHasLocalFiles] 是纯函数判据，
        // 不吃 IO，放在 build 里安全）。
        // 已归档的原件已经删了，没有可定位的文件。
        if (currentRevealHost() != null &&
            videoBookHasLocalFiles(book) &&
            book.archivedAt == null)
          DialogQuickAction(
            label: t.media_file_location_open,
            icon: Icons.folder_open_outlined,
            group: DialogActionGroup.organize,
            slot: ItemMenuSlot.more,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_openVideoFileLocation(book));
            },
          ),
        // 「清除观看进度」：只在这一集确有观看痕迹时出现（位置 / 时刻 / 完成标记
        // 三判据与合集续播 [CollectionMemberProgress.hasTrace] 同口径）——用户
        // 误点开下一集又退出后，「继续看」会被钉在那一集上，这条动作让它回到
        // 上一集看完后的下一集。从未看过的集画这个按钮只是一个什么都不会发生的钮。
        DialogQuickAction(
          label: _localCountsAsWatched(book)
              ? t.video_mark_unwatched
              : t.video_mark_watched,
          icon: _localCountsAsWatched(book)
              ? FushiIcons.visibilityOff
              : FushiIcons.check,
          slot: ItemMenuSlot.primary,
          onPressed: () {
            Navigator.pop(dialogContext);
            unawaited(
              _markWatched(
                watched: !_localCountsAsWatched(book),
                localUids: <String>[book.bookUid],
              ),
            );
          },
        ),
        if (videoBookHasWatchTrace(book))
          DialogQuickAction(
            label: t.video_watch_progress_clear,
            icon: Icons.restart_alt_outlined,
            group: DialogActionGroup.progress,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_clearWatchProgress(book));
            },
          ),
        // 已归档（删了原件、留作纪念）：取消归档（只清标记，不碰文件）。
        if (book.archivedAt != null)
          DialogQuickAction(
            label: t.video_unarchive_action,
            icon: FushiIcons.undo,
            group: DialogActionGroup.organize,
            slot: ItemMenuSlot.more,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_unarchiveVideos(<String>[book.bookUid]));
            },
          ),
      ],
      // 「重新刮削资料与封面」（BUG-2737）：与合集菜单同一形态（列表行）、同一份
      // 文案——做成快捷 chip 的话这条最长的标签会把整格 chip 的列数压少。门与
      // [planScrapeWorkForVideoBook] 同一判据 [videoBookHasScrapePlan]：没有
      // `sourceId` 的手动导入 / 互联下载、远端来源、目录分组模式、特典都不画，
      // 画出来就一定定位得到作品单元。
      listActions: <DialogListAction>[
        // 工作台「字幕与刮削」（#4b）：字幕与重刮收成一个入口，副行列出子项。
        DialogWorkbenchAction(
          label: t.item_menu_video_workbench,
          icon: Icons.subtitles_outlined,
          onPressed: () {},
          children: <DialogListAction>[
            DialogListAction(
              label: t.video_import_pick_subtitle,
              icon: Icons.subtitles_outlined,
              group: DialogActionGroup.content,
              onPressed: () {
                Navigator.pop(dialogContext);
                _pickSubtitle(book);
              },
            ),
            // 从服务端（互联 host / 媒体服务器）下载来的视频：服务端换了字幕、或
            // 下载时拿的那份不对，从这里重新拉一份（服务端有多份文本字幕时让用户挑）。
            if (_remoteSubtitleRefetchSource(book) != null)
              DialogListAction(
                label: t.video_remote_subtitle_refetch,
                icon: FushiIcons.subtitles,
                group: DialogActionGroup.content,
                onPressed: () {
                  Navigator.pop(dialogContext);
                  unawaited(_refetchRemoteSubtitle(book));
                },
              ),
            // 特典（含蓝光盘特典）挂在父作品下、不单独成作品：重刮它是断头路。
            if (widget.scrapeTaskController != null &&
                !_isLocalExtra(book) &&
                videoBookHasScrapePlan(book, _videoSourcesById[book.sourceId]))
              DialogListAction(
                label: t.collection_rescrape,
                icon: Icons.image_search,
                onPressed: () {
                  Navigator.pop(dialogContext);
                  unawaited(_rescrapeVideo(book));
                },
              ),
          ],
        ),
        // 右键 / 长按反查这一集的观看统计（身份 = bookUid）。
        DialogListAction(
          label: t.media_stats_action,
          icon: Icons.insights_outlined,
          group: DialogActionGroup.progress,
          slot: ItemMenuSlot.primary,
          onPressed: () {
            Navigator.pop(dialogContext);
            unawaited(
              showMediaItemStatsDialog(
                context,
                database: appModelNoUpdate.database,
                target: MediaItemStatsTarget(
                  mediaKind: kActivityMediaVideo,
                  mediaKeys: <String>{book.bookUid},
                  title: book.title,
                ),
              ),
            );
          },
        ),
        // 加入收听（拍板台 oo_8_5z6Aw）：交给音乐播放器只放声音，可后台 / 随机播放。
        // 只对本机视频文件出现（网络流 / 原盘 / 清单不行）。
        if (musicListenAvailableFor(<String>[
          rootRegistry.localPathOrEmpty(book.videoPath),
        ]))
          DialogListAction(
            label: t.video_listen_action,
            icon: FushiIcons.audiobook,
            group: DialogActionGroup.content,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_listenToVideos(<VideoBookRow>[book]));
            },
          ),
        // 隐私：分级（公开 / 私密 / 上锁）与 NSFW。整部剧要藏 / 要标就标在合集上。
        mediaPrivacyAction(
          context,
          db: appModelNoUpdate.database,
          kind: TagHostKind.video,
          entryKey: book.bookUid,
          title: book.title,
        ),
        // 「整理文件名」（ZDYNkAP3Ln）：按刮削资料改磁盘文件名。门只挡「本机根本
        // 没有文件」的条目；未刮削 / 已是规范名由计划判出、给明确提示。
        if (videoBookHasLocalFiles(book))
          DialogListAction(
            label: t.video_filename_organize_action,
            icon: Icons.drive_file_rename_outline,
            slot: ItemMenuSlot.edit,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_organizeVideoFilenames(<String>[book.bookUid]));
            },
          ),
        // 从媒体服务器加入的作品：移出整部作品（电影 = 自身，剧 = 全部集），与
        // 服务器详情页的「移出媒体库」同一动作。集卡上文案写明是整部剧。
        if (mediaServerWorkOfRow(book) case final MediaServerLibraryWork work)
          DialogListAction(
            label: work.workId == book.bookUid
                ? t.video_online_library_remove
                : t.video_online_library_remove_series,
            icon: FushiIcons.removeCircle,
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(
                _removeMediaServerWorks(
                  <MediaServerLibraryWork>{work},
                  confirmTitle: work.workId == book.bookUid
                      ? t.video_online_library_remove
                      : t.video_online_library_remove_series,
                ),
              );
            },
          ),
      ],
      dangerActions: <DialogDangerAction>[
        DialogDangerAction(
          label: t.dialog_delete,
          onPressed: () {
            Navigator.pop(dialogContext);
            _confirmDelete(book);
          },
        ),
      ],
    );
  }

  /// 库页「移出媒体库」（卡片 / 合集菜单）：删这些媒体服务器作品的入库行，与服务器
  /// 详情页的「移出」同一实现（[MediaServerVideoLibrary.removeWorks]），不联网。
  /// 已下载到本机的集是普通本地视频，不跟着移出。失败也刷新：批删可能删掉了一部分。
  /// 删行不可撤销（观看进度 / 字幕 / 标签随行消失），先经
  /// [confirmMediaServerLibraryRemoval] 确认；与单删同一顺序：行删后先让卡片卸载、
  /// 再回收封面等 app 资产（[_waitForVideoCardsToUnmount]）。
  Future<void> _removeMediaServerWorks(
    Set<MediaServerLibraryWork> works, {
    required String confirmTitle,
  }) async {
    if (!await confirmMediaServerLibraryRemoval(context, title: confirmTitle) ||
        !mounted) {
      return;
    }
    int removed = 0;
    Object? failure;
    try {
      removed =
          await MediaServerVideoLibrary(
            database: appModelNoUpdate.database,
            repository: widget.repo,
          ).removeWorks(
            works,
            afterDeleteBeforeReclaim: () async {
              if (!mounted) return;
              _refreshAfterTagChange();
              ref.invalidate(collectionTagMapProvider);
              ref.invalidate(filteredCollectionIdsProvider);
              await _waitForVideoCardsToUnmount();
            },
          );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'HomeVideoPage.removeMediaServerWorks',
        error,
        stack,
      );
      failure = error;
    }
    if (!mounted) return;
    ref.invalidate(collectionTagMapProvider);
    ref.invalidate(filteredCollectionIdsProvider);
    _refresh();
    if (failure != null) {
      FushiToast.show(msg: '$failure', severity: ToastSeverity.error);
    } else if (removed > 0) {
      FushiToast.show(msg: t.video_online_library_removed);
    }
  }

  /// [book] 若是从当前某个远端来源（互联 host / 媒体服务器）下载来的，返回服务端
  /// 清单里对应的那一条；否则 null（菜单不露「重新从服务端拉取字幕」）。云盘来源没有
  /// 字幕端点（[_liveClientOf] 为 null），播放列表书没有单一字幕语义，都不露。
  RemoteVideoInfo? _remoteSubtitleRefetchSource(VideoBookRow book) {
    if (playlistEpisodeCount(book.playlistJson) >= 2) return null;
    final RemoteVideoInfo? video = _lastRemoteState?.localCopies[book.bookUid];
    if (video == null || _liveClientOf(video.id) == null) return null;
    return video;
  }

  /// 「重新从服务端拉取字幕」：列出服务端当前能给的文本字幕（默认外挂 + 容器文本轨），
  /// 多于一份时让用户挑，然后经 [refetchRemoteVideoSubtitle] 原子替换本机字幕与 cue。
  /// 观看进度 / 调轴 / 统计不受影响。
  Future<void> _refetchRemoteSubtitle(VideoBookRow book) async {
    final RemoteVideoInfo? video = _remoteSubtitleRefetchSource(book);
    final RemoteVideoClient? client = video == null
        ? null
        : _liveClientOf(video.id);
    if (client == null || video == null) return;
    final List<RemoteSubtitleRefetchOption> options =
        remoteSubtitleRefetchOptions(video);
    if (options.isEmpty) {
      FushiToast.show(msg: t.video_remote_subtitle_refetch_none);
      return;
    }
    RemoteSubtitleRefetchOption? option = options.first;
    if (options.length > 1) {
      option = await showFushiChoiceDialog<RemoteSubtitleRefetchOption>(
        context: context,
        title: t.video_remote_subtitle_refetch_pick,
        icon: FushiIcons.subtitles,
        options: <FushiChoiceOption<RemoteSubtitleRefetchOption>>[
          for (final RemoteSubtitleRefetchOption o in options)
            FushiChoiceOption<RemoteSubtitleRefetchOption>(
              value: o,
              label: _remoteSubtitleOptionLabel(o),
              subtitle: o.fileName,
            ),
        ],
      );
      if (option == null || !mounted) return;
    }
    final SubtitleAttachResult result;
    final Directory tempDir = await createScratchTemp('fushi_subtitle_refetch');
    try {
      result = await refetchRemoteVideoSubtitle(
        client: client,
        video: video,
        option: option,
        repo: widget.repo,
        book: book,
        tempDir: tempDir,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('HomeVideo.refetchRemoteSubtitle', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: t.video_remote_subtitle_refetch_failed,
        severity: ToastSeverity.error,
      );
      return;
    } finally {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // best-effort temp cleanup
      }
    }
    if (!mounted) return;
    if (result.outcome == SubtitleAttachOutcome.attached) {
      _refresh();
      FushiToast.show(
        msg: t.video_remote_subtitle_refetched,
        severity: ToastSeverity.success,
      );
      return;
    }
    FushiToast.show(
      msg: subtitleAttachMessage(result, title: book.title),
      severity: ToastSeverity.error,
    );
  }

  /// 选择框里一条服务端字幕的标题：默认字幕用固定文案，内封轨按「标题 · 语言 ·
  /// codec」拼（服务端没给的段落省略）。
  String _remoteSubtitleOptionLabel(RemoteSubtitleRefetchOption option) {
    final RemoteVideoEmbeddedSubtitleTrack? track = option.track;
    if (track == null) return t.video_remote_subtitle_refetch_default;
    final List<String> parts = <String>[
      if (track.title != null && track.title!.trim().isNotEmpty)
        track.title!.trim(),
      if (track.language != null && track.language!.trim().isNotEmpty)
        track.language!.trim(),
      track.codec,
    ];
    return parts.join(' · ');
  }

  /// 合集成员里能「加入收听」的本机视频，按合集集序。
  List<VideoBookRow> _listenableMembers(
    List<String> memberUidOrder,
    List<VideoBookRow> library,
  ) {
    final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
      for (final VideoBookRow b in library) b.bookUid: b,
    };
    return <VideoBookRow>[
      for (final String uid in memberUidOrder)
        if (byUid[uid] case final VideoBookRow b
            when musicListenAvailableFor(<String>[
              rootRegistry.localPathOrEmpty(b.videoPath),
            ]))
          b,
    ];
  }

  /// 把 [books] 交给音乐播放器只放声音（拍板台 oo_8_5z6Aw，见 [musicListenToVideos]）。
  Future<void> _listenToVideos(List<VideoBookRow> books) async {
    if (!mounted) return;
    await musicListenToVideos(
      context,
      appModel: ref.read(appProvider),
      videoPaths: <String>[
        for (final VideoBookRow b in books)
          rootRegistry.localPathOrEmpty(b.videoPath),
      ],
    );
  }

  /// 批量设内容语言：散卡写各自的 `VideoBooks.language`，合集写作品级默认语言。
  Future<void> _batchPickContentLanguage() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = appModelNoUpdate.database;
    await showBatchContentLanguagePicker(
      context: context,
      db: db,
      collectionIds: _selectedCollectionIds,
      items: <BatchContentLanguageItem>[
        for (final String uid in _selectedLocalUids)
          (
            read: () async => (await db.getVideoBookByBookUid(uid))?.language,
            write: (String? tag) => db.updateVideoBookLanguage(uid, tag),
          ),
      ],
      onDone: () {
        if (!mounted) return;
        _exitSelectionMode();
        _refresh();
      },
    );
  }

  /// 批量「加入收听」：选中的合集按 id 序、各自按集序展开，再接散卡（按页面上的
  /// 可见顺序）；同一集只收一次。
  Future<void> _batchListen() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = ref.read(appProvider).database;
    final Set<String> looseUids = _selectedLocalUids;
    final List<int> collectionIds = _selectedCollectionIds.toList()..sort();
    final List<VideoBookRow> library = await VideoLibraryProjection.of(
      db,
    ).rows();
    final List<String> order = <String>[];
    for (final int id in collectionIds) {
      for (final MediaCollectionItemRow m in await db.getCollectionItems(id)) {
        if (MediaKind.tryParse(m.mediaType) == MediaKind.video) {
          order.add(m.entryKey);
        }
      }
    }
    for (final VideoBookRow b in _visibleVideos) {
      if (looseUids.contains(b.bookUid)) order.add(b.bookUid);
    }
    final List<VideoBookRow> books = _listenableMembers(
      <String>{...order}.toList(),
      library,
    );
    if (!mounted) return;
    await _listenToVideos(books);
  }

  /// 批量「补齐字幕」：选中的合集展开成全部视频成员，再接散卡；同一集只算一次。
  /// 判缺与补齐全在 [showLibrarySubtitleFillSheet] 背后的编排里。
  Future<void> _batchFillSubtitles() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final AppModel appModel = ref.read(appProvider);
    final List<int> collectionIds = _selectedCollectionIds.toList()..sort();
    final List<String> order = <String>[];
    for (final int id in collectionIds) {
      for (final MediaCollectionItemRow m
          in await appModel.database.getCollectionItems(id)) {
        if (MediaKind.tryParse(m.mediaType) == MediaKind.video) {
          order.add(m.entryKey);
        }
      }
    }
    order.addAll(_selectedLocalUids);
    if (!mounted) return;
    await showLibrarySubtitleFillSheet(
      context: context,
      controller: librarySubtitleFillController(appModel),
      bookUids: <String>{...order}.toList(),
    );
  }

  /// 手动标记已看 / 未看（本地行 + 媒体服务器条目）。落地见 [setVideosWatched]
  /// （本地入库的媒体服务器条目同时回写服务器）；之后刷新本页（本地行走表级流，
  /// 这里再显式 [_refresh] 一次）。服务器上有东西被改过就作废当前来源的清单缓存
  /// 并强制重拉，让卡片 / 系列进度读到新的「已播放」。
  Future<void> _markWatched({
    required bool watched,
    List<String> localUids = const <String>[],
    List<String> remoteIds = const <String>[],
  }) async {
    // 远端来源多个并存（反馈 k5Ey2AglAf）：每条远端视频按它自己的来源标；来源没有
    // 「已播放」协议（互联 / 云盘，看完状态归对端）的不进服务器回写。
    final RoutedRemoteVideoPlayedMark marker = RoutedRemoteVideoPlayedMark(
      (String id) => remoteVideoPlayedMarkOf(_remoteSourceOf(id)),
    );
    final List<String> markable = <String>[
      for (final String id in remoteIds)
        if (marker.supports(id)) id,
    ];
    final WatchedMarkResult result = await setVideosWatched(
      db: appModelNoUpdate.database,
      tracking: appModelNoUpdate.libraryFinishTracking,
      watched: watched,
      localUids: localUids,
      remoteIds: markable,
      remoteMarker: marker,
    );
    if (!mounted) return;
    if (_remoteVideoSources.isNotEmpty &&
        (markable.isNotEmpty || result.remoteChanged > 0)) {
      for (final RemoteVideoSource source in _remoteVideoSources) {
        _remoteCache.invalidateSource(source.remoteLibrarySourceId);
      }
      setState(() {
        _remoteFuture = _loadRemoteVideos(forceRefresh: true);
      });
    }
    _refresh();
    FushiToast.show(
      msg: watchedMarkFeedback(result, watched: watched),
      severity: result.hasFailures
          ? ToastSeverity.error
          : ToastSeverity.success,
    );
  }

  /// 本地行此刻是否算「看过了」（与「已看完 x/N」同口径：手动标记或进度到片尾）。
  bool _localCountsAsWatched(VideoBookRow book) => CollectionMemberProgress(
    positionMs: book.lastPositionMs,
    completed: book.completedAt != null,
    durationMs: book.durationMs,
  ).countsAsWatched;

  /// 合集菜单「全部标记已看 / 未看」的目标：本地成员 + 媒体服务器上的成员。
  ///
  /// 远端成员只收归属来源有「已播放」协议的那些（[remoteVideoPlayedMarkOf]）：多个
  /// 远端来源并存时一部合集可能混着云盘 / 互联成员，它们的看完状态归对端，
  /// [_markWatched] 不会回写——收进来只会让菜单对一部纯云盘合集也露出、点了却什么都
  /// 没改。与单集菜单、合集详情页（`_canMarkWatched`）同一判据。
  ({List<String> local, List<String> remote}) _collectionWatchedTargets(
    int collectionId,
    Set<String> localUids,
    List<String> memberUids,
  ) {
    final List<String> local = <String>[
      for (final String uid in memberUids)
        if (localUids.contains(uid)) uid,
    ];
    final List<String> remote = <String>[
      for (final RemoteVideoInfo v
          in _lastRemoteState?.videos ?? const <RemoteVideoInfo>[])
        if (_remoteCollectionId(v) == collectionId &&
            !localUids.contains(v.id) &&
            remoteVideoPlayedMarkOf(_remoteSourceOf(v.id)) != null)
          v.id,
    ];
    return (local: local, remote: remote);
  }

  /// 清除这一集的观看进度（行级四列 + 互联 LWW 镜像键，见
  /// [VideoBookRepository.clearWatchProgress]）。写库触发 videoBooks 表级变更，
  /// 墙卡 / 首页 hero / 合集续播锚点随流刷新；这里再显式 [_refresh] 一次与改名同纪律。
  ///
  /// 先过确认框（与书架「重置阅读状态」同一个）：误点开一集后除了进度，还可以选择
  /// 只撤最近一次观看会话或清掉这一集的全部统计（默认都不动），落地见
  /// [resetVideoWatchState]。
  Future<void> _clearWatchProgress(VideoBookRow book) async {
    final StudyRecordResetScope? records = await showLibraryProgressResetDialog(
      context,
      title: t.video_watch_progress_clear,
      message: t.library_progress_reset_video_message,
      trackingOn: appModel.isMediaTrackingOn,
      itemTitle: book.title,
    );
    if (records == null || !mounted) return;
    try {
      await resetVideoWatchState(
        db: appModelNoUpdate.database,
        repo: widget.repo,
        bookUid: book.bookUid,
        title: book.title,
        records: records,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('HomeVideo.clearWatchProgress', e, stack);
      if (!mounted) return;
      _refresh();
      FushiToast.show(
        msg: t.library_progress_reset_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    _refresh();
    FushiToast.show(
      msg: t.video_watch_progress_cleared,
      severity: ToastSeverity.success,
    );
  }

  /// 在系统文件管理器里定位这一行视频的原始文件。
  ///
  /// 候选表直接借 [localVideoFileCandidates]——「这一行在本机拥有哪些原始文件」已经
  /// 是删除路径的真相源（`videoPath` 在前、播放列表各集在后，且已按 platformPathKey
  /// 去重），定位与删除问的是同一个问题，不该再拼第二份。首选被外部删掉时顺延到下
  /// 一条，全都打不开才提示——静默的「打开文件位置」和坏掉的按钮无法区分。
  Future<void> _openVideoFileLocation(VideoBookRow book) async {
    final bool revealed = await revealFirstOf(
      localVideoFileCandidates(
        videoPath: rootRegistry.localPathOrEmpty(book.videoPath),
        playlistJson: book.playlistJson,
      ),
    );
    if (revealed || !mounted) return;
    FushiToast.show(
      msg: t.media_file_location_failed,
      severity: ToastSeverity.error,
    );
  }

  /// 视频内容语言选择框。写 VideoBooks.language；null = 恢复自动（继承所在合集的
  /// 默认语言，没有则跟随字幕轨声明的 language，再没有跟全局默认）。
  ///
  /// 改完刷新列表即可——字幕层在下一帧 build 时按新值重算回退链（overlay 的
  /// 链缓存以 contentLanguage 为键），不需要重开视频。
  Future<void> _pickVideoLanguage(VideoBookRow book) async {
    final String? inherited = await declaredContentLanguage(
      appModel.database,
      MediaKind.video,
      book.bookUid,
      own: null,
    );
    if (!mounted) return;
    await showContentLanguagePicker(
      context: context,
      title: t.book_language_action,
      description: t.book_language_description,
      current: book.language,
      autoDetected: inheritedContentLanguageLabel(inherited),
      onSelected: (String? tag) async {
        await appModel.database.updateVideoBookLanguage(book.bookUid, tag);
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> _pickSubtitle(VideoBookRow book) async {
    final String? subtitlePath = await pickSystemFilePath(
      context: context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    if (subtitlePath == null || !mounted) return;
    await _attachSubtitleToVideoCard(book, subtitlePath);
  }

  /// BUG-3361 跨域补漏：「加入合集」弹窗的成员数与合集详情页
  /// （[loadCollectionEpisodeSlots]）同一判据——本机视频行 + 远端占位（与详情页
  /// 同一远端门控：[_collectionRemoteContext] 为 null 时详情页不出远端槽）− 已被本机
  /// 同一集归并的远端行；已删视频的孤儿行、混合合集里的书 / 游戏行不数。
  CollectionMemberVisibility _videoCollectionMemberVisibility() {
    final List<VideoBookRow> local = _libraryRows ?? const <VideoBookRow>[];
    final _RemoteVideoState? remote =
        _remoteVideoSources.isNotEmpty && _shouldLoadRemoteVideos
        ? _lastRemoteState
        : null;
    return videoCollectionMemberVisibility(
      localBookUids: <String>{for (final VideoBookRow b in local) b.bookUid},
      remoteOnlyIds: <String>{
        for (final RemoteVideoInfo v
            in remote?.videos ?? const <RemoteVideoInfo>[])
          v.id,
      },
      mirroredRemoteIds: _remoteEpisodesMirroredLocally(local, remote),
    );
  }

  /// 单卡「加入合集」：entryKey 与批量组合三档同一编码——视频选择键就是裸
  /// bookUid（见 [shelfSelectionToEntry] 的 video 分支），落库同走
  /// addToCollection DAO；成功后按 [_combineAddToExisting] 同款
  /// [_loadLibraryMaps] 刷新分组/网格。
  Future<void> _addToCollection(VideoBookRow book) async {
    final bool added = await showAddToCollectionDialog(
      context: context,
      database: ref.read(appProvider).database,
      mediaType: MediaKind.video,
      entryKey: book.bookUid,
      isMemberVisible: _videoCollectionMemberVisibility(),
    );
    if (!added || !mounted) return;
    await _loadLibraryMaps();
  }

  /// 把视频卡拖到合集封面卡上 = 把该视频加入本合集（`CollectionDropTarget`）。
  ///
  /// 「查成员 → 幂等提示 → 落库 → 失败提示」收口在 [addMediaRefToCollection]
  /// （书架 / 视频库 / 游戏库同一份，且永不抛出——它挂在 `void` 回调上）；
  /// 真写进去了才走 [_loadLibraryMaps] 同款刷新并报成功。
  Future<void> _addMediaToCollection(
    int collectionId,
    MediaRef mediaRef,
  ) async {
    final CollectionAddOutcome outcome = await addMediaRefToCollection(
      database: ref.read(appProvider).database,
      collectionId: collectionId,
      mediaRef: mediaRef,
    );
    if (outcome != CollectionAddOutcome.added || !mounted) return;
    await _loadLibraryMaps();
    FushiToast.show(
      msg: t.batch_add_to_collection_success(n: 1),
      severity: ToastSeverity.success,
    );
  }

  Future<void> _editTags(VideoBookRow book) async {
    await showTagPicker(
      context,
      targets: TagTargets(
        media: <MediaRef>[
          MediaRef(kind: MediaKind.video, entryKey: book.bookUid),
        ],
      ),
    );
    if (mounted) _refreshAfterTagChange();
  }

  /// 「查重 → 幂等提示 → 落库 → 失败提示」收口在 [addTagToTarget]（永不抛）；这里
  /// 只留 widget 层该管的两件事：真写进去了才刷新，`mounted` 才报成功。
  Future<void> _addTagToVideoBook(String bookUid, BookTagRow tag) async {
    final Map<String, List<BookTagRow>>? existing = ref
        .read(videoBookTagMapProvider)
        .valueOrNull;
    final bool alreadyHas =
        existing?[bookUid]?.any((BookTagRow row) => row.id == tag.id) ?? false;
    final TagAddOutcome outcome = await addTagToTarget(
      tag: tag,
      isAlreadyTagged: () async => alreadyHas,
      addToDb: () =>
          ref.read(appProvider).database.addTagToVideoBook(bookUid, tag.id),
      alreadyTaggedMessage: t.tag_already_on_book(name: tag.name),
    );
    if (outcome != TagAddOutcome.added) return;
    ref.invalidate(videoBookTagMapProvider);
    ref.invalidate(filteredVideoBookUidsProvider);
    if (mounted) {
      FushiToast.show(
        msg: t.tag_added_to_video(name: tag.name),
        severity: ToastSeverity.success,
      );
    }
  }

  /// 把标签拖到合集封面卡 = 给整个合集打标签（[_buildCollectionCoverCard] 外包的
  /// [BookDragTarget]）。
  /// `addTagToCollection` 本身幂等（INSERT OR IGNORE），这里先查现有标签给「已存在」
  /// 提示，避免静默无反馈；成功后失效 [filteredCollectionIdsProvider] 让标签过滤下
  /// 合集卡显隐立即刷新（详情页标签行走 FutureBuilder，重进即新）。
  Future<void> _addTagToVideoCollection(
    int collectionId,
    BookTagRow tag,
  ) async {
    final FushiDatabase db = ref.read(appProvider).database;
    final TagAddOutcome outcome = await addTagToTarget(
      tag: tag,
      isAlreadyTagged: () async => (await db.getTagsForCollection(
        collectionId,
      )).any((BookTagRow row) => row.id == tag.id),
      addToDb: () => db.addTagToCollection(collectionId, tag.id),
      alreadyTaggedMessage: t.tag_already_on_collection(name: tag.name),
    );
    if (outcome != TagAddOutcome.added) return;
    ref.invalidate(collectionTagMapProvider);
    ref.invalidate(filteredCollectionIdsProvider);
    if (mounted) {
      FushiToast.show(
        msg: t.tag_added_to_collection(name: tag.name),
        severity: ToastSeverity.success,
      );
    }
  }

  /// 设置封面：统一封面服务（P3）——[MediaCoverService.pickCoverImage] 平台感知
  /// 选图（移动端相册 / 桌面文件对话框），再经 [MediaCoverService.applyVideoCoverManual]
  /// （拷盘 + 双键驱逐旧缓存 + 落库 + 记 manual 保护标记，批量刮削永不覆盖）→ 刷新。
  Future<void> _pickCover(VideoBookRow book) async {
    final File? picked = await MediaCoverService.pickCoverImage();
    if (picked == null || !mounted) return;
    await MediaCoverService.applyVideoCoverManual(
      repo: widget.repo,
      bookUid: book.bookUid,
      pickedPath: picked.path,
    );
    if (mounted) _refresh();
  }

  /// 从视频画面选封面：挑帧弹窗 → ffmpeg 截原尺寸帧 → 走与 [_pickCover] 同一条
  /// [MediaCoverService.applyVideoCoverManual]（手选保护标记照记，批量刮削不覆盖）。
  Future<void> _pickFrameCover(VideoBookRow book) async {
    final bool applied = await pickAndApplyVideoFrameCover(
      context: context,
      videoPath: rootRegistry.localPathOrEmpty(book.videoPath),
      probeDurationMs: widget.frameCoverDurationProbe,
      grabFrame: widget.frameCoverGrabber,
      apply: (String framePath) => MediaCoverService.applyVideoCoverManual(
        repo: widget.repo,
        bookUid: book.bookUid,
        pickedPath: framePath,
      ),
    );
    if (applied && mounted) _refresh();
  }

  /// 「在线搜索封面」用的候选搜索：与「手动指定作品」同一条
  /// [VideoSourceScrapeTaskController.searchManualCandidates]（AniDB / MAL / TMDB）。null = 当前装配没有
  /// 刮削 controller、它不支持手动搜索，或用户关掉了「在线服务」模块——此时
  /// 菜单项整条不渲染，而不是画一个点了必然失败的按钮。
  VideoSourceScrapeTaskController? get _onlineCoverController {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (controller == null || !controller.supportsManualBinding) return null;
    if (!ref.read(appProvider).moduleVisibility.isEnabled(ModuleId.services)) {
      return null;
    }
    return controller;
  }

  /// 在线搜索封面 → 下载成临时文件 → 走与 [_pickCover] 同一条
  /// [MediaCoverService.applyVideoCoverManual]（手选保护标记照记，批量刮削不覆盖）。
  Future<void> _pickOnlineCover(VideoBookRow book) async {
    final VideoSourceScrapeTaskController? controller = _onlineCoverController;
    if (controller == null) return;
    final File? picked = await pickVideoOnlineCoverFile(
      context: context,
      workTitle: book.title,
      controller: controller,
    );
    if (picked == null || !mounted) return;
    await MediaCoverService.applyVideoCoverManual(
      repo: widget.repo,
      bookUid: book.bookUid,
      pickedPath: picked.path,
    );
    if (mounted) _refresh();
  }

  /// 合集「在线搜索封面」：同上，只是落盘走 [_applyCollectionCoverFile]。
  Future<void> _setCollectionCoverOnline(MediaCollectionRow collection) async {
    final File? picked = await _pickOnlineCollectionCoverFile(collection.name);
    if (picked == null || !mounted) return;
    await _applyCollectionCoverFile(collection, picked);
  }

  /// 作品详情页的「横幅…」：装配来源（在线来源跟刮削同一道「在线服务」模块门；
  /// 有刮削 controller 时再现拉 TMDB 的全部背景图）后弹面板。返回横幅是否变了，
  /// 详情页据此重读并回调 [_refresh]。
  Future<bool> _pickVideoBanner(MediaImageOwner owner) async {
    final AppModel app = ref.read(appProvider);
    final VideoSourceScrapeTaskController? controller = _onlineCoverController;
    final BannerPickerTarget target = await loadVideoBannerPickerTarget(
      db: app.database,
      owner: owner,
      onlineEnabled: app.moduleVisibility.isEnabled(ModuleId.services),
      fetchWork: controller?.fetchWorkForLookup,
    );
    if (!mounted) return false;
    return showBannerPickerSheet(context: context, target: target);
  }

  /// 给合集详情页注入的在线选图回调（详情页不持刮削 controller）。
  Future<File?> _pickOnlineCollectionCoverFile(String workTitle) async {
    final VideoSourceScrapeTaskController? controller = _onlineCoverController;
    if (controller == null) return null;
    return pickVideoOnlineCoverFile(
      context: context,
      workTitle: workTitle,
      controller: controller,
    );
  }

  /// 旧封面流水线只组装 sidecar / 本地封面能力，不装配在线 metadata client。
  ///
  /// 读挂载时缓存的 [appModelNoUpdate]（与 `ref.read(appProvider)` 同一实例，
  /// provider 不会重建）：本方法作为 [VideoScrapeAutoService] 的工厂被后台任务
  /// 在异步缝隙里调用，不能去元素树上找 ProviderScope（BUG-5602）。
  Future<CoverScraperService> _scraperService() => createVideoScraperService(
    repository: widget.repo,
    artifactDatabase: appModelNoUpdate.database,
  );

  /// 本地封面补齐：进视频页 + 每次库变化（新视频入库）后跑一遍，仅识别 sidecar
  /// 并落本地封面。在线元数据由来源页的 canonical coordinator 负责。
  ///
  /// 受兼容偏好 [AppModel.videoAutoScrape] 门控；该偏好不再在设置页暴露。
  /// 服务自身负责串行/节流/去重与「每本每进程只试一次」，本方法只管喂书单，
  /// 重复调用是廉价的。刮到的新封面 / 标题经书库行读缓存自己出现在网格里。
  Future<void> _maybeAutoScrape() async {
    final VideoScrapeAutoService service = _autoScrape ??=
        VideoScrapeAutoService(
          repository: widget.repo,
          serviceFactory: _scraperService,
          // 每轮进场读一次总闸：设置里关掉后下一轮立刻停，无需重建服务。
          // 读挂载时缓存的 AppModel 而不是 ref：服务比任何一帧都活得长，闭包
          // 不能依赖元素仍挂在树上（BUG-5602）。
          isEnabled: () => appModelNoUpdate.prefsRepo.videoAutoScrape,
        );
    if (service.isRunning) return;
    final List<VideoBookRow> books = await VideoLibraryProjection.of(
      appModelNoUpdate.database,
    ).rows();
    if (!mounted) return;
    await service.sweep(books);
  }

  /// 跑一轮库内在线补刮，并把「仍待人工确认身份」的数量刷进顶部提醒条。
  ///
  /// 只在进页面、库里多出条目时调。端口自身幂等（同一作品在退避期内只自动尝试
  /// 一次、批次忙时记下请求待批次结束兑现），不在这里设在飞闸门：闸门会把撞上
  /// 计数刷新的补刮请求整个吞掉。
  Future<void> _refreshPendingScrape() =>
      _applyPendingScrape(widget.loadPendingScrapeWorks);

  /// 只重算待确认数（刮削结果落库 / 批次结束）。不发起补刮（BUG-3072）。
  Future<void> _refreshPendingScrapeCount() async {
    if (_pendingScrapeInFlight) {
      _pendingScrapeRecountQueued = true;
      return;
    }
    _pendingScrapeInFlight = true;
    try {
      do {
        _pendingScrapeRecountQueued = false;
        await _applyPendingScrape(widget.refreshPendingScrapeWorks);
      } while (_pendingScrapeRecountQueued && mounted);
    } finally {
      _pendingScrapeInFlight = false;
    }
  }

  Future<void> _applyPendingScrape(
    Future<List<VideoPendingScrapeWork>> Function()? load,
  ) async {
    if (load == null) return;
    try {
      final List<VideoPendingScrapeWork> pending = await load();
      final Set<String> keys = <String>{
        for (final VideoPendingScrapeWork entry in pending)
          entry.work.stableKey,
      };
      if (!mounted || setEquals(keys, _pendingScrapeKeys)) return;
      setState(() => _pendingScrapeKeys = keys);
    } catch (_) {
      // 提醒条是附加信息：取不到就保留上一次的数字，不打扰页面。
    }
  }

  /// 待确认身份提醒条。
  ///
  /// 这些作品刮不出资料**没有任何其他可见症状**——封面照样有（抽帧兜底的那张），
  /// 卡片照样进库，用户只会觉得「封面怎么是视频截图」而不知道有个确认队列在等他
  /// （BUG-2201）。数量为 0 时零高度。
  ///
  /// 右侧「×」收起（见 [_dismissedPendingScrapeKeys]）。与书架 / 游戏库页同一个
  /// 提醒条组件（[PendingIdentityBanner]，BUG-5283）。
  Widget _buildPendingScrapeBanner() => PendingIdentityBanner(
    keyPrefix: 'video-library-scrape-pending-banner',
    pendingKeys: _pendingScrapeKeys,
    dismissedKeys: _dismissedPendingScrapeKeys,
    message: (int count) =>
        pendingIdentityBannerText(PendingIdentityMediaKind.video, count),
    onDismiss: () =>
        setState(() => _dismissedPendingScrapeKeys = _pendingScrapeKeys),
    onOpen: widget.onOpenScrapeTasks,
    dismissTooltip: t.video_library_scrape_pending_banner_dismiss,
  );

  /// 重命名视频/播放列表（C 需求③）：弹输入框预填当前标题 → 落库 → 刷新列表。
  /// 空白标题不提交（保持原名）。
  ///
  /// 弹窗走库内共享的 [showNameInputDialog]：此前这里是一个**裸 AlertDialog**
  /// （全库唯一没走 Fushi 设计系统的改名框），且 controller 在 `await` 返回后
  /// 立即 dispose——那时弹窗还没拆完，属于过早释放（游戏改名踩过同一个坑并留了
  /// 注释）。收编后 trim / 空名短路 / controller 生命周期都由原语统一负责。
  Future<void> _renameVideo(VideoBookRow book) async {
    final String? newTitle = await showNameInputDialog(
      context: context,
      title: t.video_rename,
      labelText: t.video_rename_hint,
      initialName: book.title,
      leadingIcon: Icons.drive_file_rename_outline,
    );
    if (newTitle == null || newTitle == book.title) return;
    await widget.repo.updateTitle(book.bookUid, newTitle);
    if (mounted) _refresh();
  }

  /// 删除确认框里「只删文件，保留记录与封面」那一档的文案（单条 / 批量共用）。
  /// 给确认框用的归档计划。要去盘上核对路径，盘离线时很久才有结果，所以不在弹框前等它
  /// （[DeleteArchiveOption.description]）；用户没选归档就没人接它的错，先标成可忽略。
  Future<VideoArchivePlan> _planArchive(Iterable<String> bookUids) =>
      planVideoArchive(
        database: ref.read(appProvider).database,
        bookUids: bookUids,
      )..ignore();

  DeleteArchiveOption _archiveOptionFor(Future<VideoArchivePlan> plan) {
    final MediaVisibility visibility = MediaVisibility.of(context);
    return DeleteArchiveOption(
      deleteLabel: t.video_archive_mode_delete,
      archiveLabel: t.video_archive_mode_archive,
      description: plan.then(
        (VideoArchivePlan plan) =>
            videoArchivePlanDescription(plan, visibility: visibility),
      )..ignore(),
      confirmLabel: t.video_archive_confirm_action,
      syncLabel: t.video_archive_sync_option,
      syncDescription: t.video_archive_sync_option_desc,
    );
  }

  /// 「删除文件，保留记录与封面」：删 [bookUids] 的本机原件、条目标成已归档
  /// （[archiveVideoBooksKeepingRecord]，与控制通道 `library.video.archive` 同一方法）。
  /// [syncMark] = 用户勾了把标记同步到其他设备。
  Future<void> _archiveVideos(
    Iterable<String> bookUids, {
    required bool syncMark,
  }) async {
    final AppModel appModel = ref.read(appProvider);
    final VideoArchiveResult result;
    try {
      result = await archiveVideoBooksKeepingRecord(
        database: appModel.database,
        pipeline: ref.read(downloadCenterProvider).videoDownloadPipelineService,
        bookUids: bookUids,
        syncMark: syncMark,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('HomeVideoPage.archiveVideos', e, stack);
      if (!mounted) return;
      _refreshAfterTagChange();
      FushiToast.show(
        msg: t.video_library_delete_failed(reason: '$e'),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    _refreshAfterTagChange();
    reportVideoArchiveResult(result, source: 'HomeVideoPage.archiveVideos');
  }

  /// 取消归档（只清标记，文件不在的条目回到「文件缺失」）。标记同步过的先问其他设备要不要
  /// 一起取消（[resolveVideoUnarchiveSync]）。
  Future<void> _unarchiveVideos(Iterable<String> bookUids) async {
    final FushiDatabase database = ref.read(appProvider).database;
    final bool? syncMark = await resolveVideoUnarchiveSync(
      context,
      database: database,
      bookUids: bookUids,
    );
    if (syncMark == null) return;
    final int n = await unarchiveVideoBooks(
      database: database,
      bookUids: bookUids,
      syncMark: syncMark,
    );
    if (!mounted) return;
    _refreshAfterTagChange();
    if (n > 0) {
      FushiToast.show(
        msg: t.video_unarchive_done(n: n),
        severity: ToastSeverity.success,
      );
    }
  }

  /// 合集菜单「删除文件，保留记录」：确认后删掉 [memberUids] 的本机原件、归档成员。
  Future<void> _confirmArchiveCollection(
    MediaCollectionRow collection,
    List<String> memberUids,
  ) async {
    // 盘离线时算计划要等很久：挂上进度框，点取消就不等了。
    final Completer<VideoArchivePlan?> planned = Completer<VideoArchivePlan?>();
    final FushiProgressDialogHandle progress = showFushiProgressDialog(
      context: context,
      title: t.video_archive_action,
      onCancel: () {
        if (!planned.isCompleted) planned.complete(null);
      },
    );
    final VideoArchivePlan? plan;
    try {
      plan = await Future.any(<Future<VideoArchivePlan?>>[
        planned.future,
        _planArchive(memberUids),
      ]);
    } finally {
      progress.close();
    }
    if (plan == null || !mounted) return;
    final bool? syncMark = await showVideoArchiveConfirm(
      context,
      database: ref.read(appProvider).database,
      message: videoArchiveCollectionMessage(
        plan,
        collectionName: collection.name,
        visibility: MediaVisibility.of(context),
      ),
    );
    if (syncMark == null || !mounted) return;
    await _archiveVideos(plan.bookUids, syncMark: syncMark);
  }

  Future<void> _confirmDelete(VideoBookRow book) async {
    final AppModel appModel = ref.read(appProvider);
    // 远端流（互联直传 / WebDAV / Jellyfin）磁盘上没有文件，不摆勾选框，也没有
    // 「只删文件」一档（[videoBookArchivable]）；已归档的条目原件早删了，同样只剩
    // 「删除条目」。
    final bool hasLocalFiles = videoBookHasLocalFiles(book);
    final String message = t.video_delete_confirm(title: book.title);
    final String? localFilesSubtitle = hasLocalFiles
        ? t.delete_local_files_video_desc
        : null;
    // 统计与「条目还在不在库里」正交：默认不勾，勾了才连观看时长/字数一起删。
    final String statisticsSubtitle = t.delete_statistics_video_desc;
    final Future<VideoArchivePlan>? archivePlan = videoBookArchivable(book)
        ? _planArchive(<String>[book.bookUid])
        : null;
    final DeleteConfirmChoice? choice = await showDeleteOrArchiveConfirm(
      context,
      title: t.video_delete_title,
      message: message,
      archive: archivePlan == null ? null : _archiveOptionFor(archivePlan),
      db: appModel.database,
      localFilesSubtitle: localFilesSubtitle,
      statisticsSubtitle: statisticsSubtitle,
    );
    if (!mounted) return;
    final DeleteDecision decision;
    switch (choice) {
      case null:
        return;
      case ArchiveFilesChoice(:final bool syncMark):
        await _archiveVideos((await archivePlan!).bookUids, syncMark: syncMark);
        return;
      case DeleteEntriesChoice(decision: final DeleteDecision d):
        decision = d;
    }
    final VideoLibraryDeleteResult result;
    try {
      result = await deleteVideoBooksWithDecision(
        repo: widget.repo,
        database: appModel.database,
        pipeline: appModel.downloadCenter.videoDownloadPipelineService,
        bookUids: <String>[book.bookUid],
        decision: decision,
        afterDeleteBeforeReclaim: () async {
          if (!mounted) return;
          _refreshAfterTagChange();
          await _waitForVideoCardsToUnmount();
        },
      );
    } on Exception catch (e, stack) {
      // BUG-2754：删除抛出不能无声无息——刷新到真实状态并告知原因。
      ErrorLogService.instance.log('HomeVideoPage.deleteVideo', e, stack);
      if (!mounted) return;
      _refreshAfterTagChange();
      FushiToast.show(
        msg: t.video_library_delete_failed(reason: '$e'),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    reportVideoLibraryDeleteFailures(
      result,
      source: 'HomeVideoPage.deleteLocalFiles',
    );
  }

  @override
  Widget build(BuildContext context) {
    // 「视频」tab 已毕业为常驻：导入入口恒放出。build 路径里多处经 ref.read 读模块开关 /
    // 「显示远端条目」/ 每行数量，订阅统一在这里（[_homeVideoScope]）。
    watchAppModelScope();
    final List<BookTagRow> allTags =
        ref.watch(allTagsProvider).valueOrNull ?? const <BookTagRow>[];
    // 页头/布局与书架 [reader_fushi_history_page]、词典 [home_dictionary_page]
    // 统一：不再用自带 Scaffold + adaptiveAppBar（小标题 + 标准 IconButton），改成
    // DesktopContentLayout + FushiPageHeader（大标题 + FushiIconButton），三个
    // 首页 tab 的标题字号与动作按钮位置因此完全一致。外层 Scaffold 由 HomePage 提供。
    // BUG-250: 视频 tab 的批量选择模式（[_selectionMode]）和书架一样活在 tab
    // 内容里、不是独立 route。顶层 HomePage 的 PopScope 对它无感，返回键会直接
    // 退出 App，而不是退出选择模式。这里用嵌套 PopScope 拦截：选择模式开启时
    // canPop=false，返回先退出选择模式（与书架 / 查词 tab 一致）。只在本页所在
    // 分区可见时拦（HBK-AUDIT-017）：切到发现 / 媒体服务器等分区后，背后保活的
    // 多选不能吃掉返回键。
    return SectionPopScope(
      intercepting: _selectionMode || _reordering,
      onIntercept: _reordering ? _endReorder : _exitSelectionMode,
      child: FushiFileDropTarget(
        debugLabel: 'home-video',
        onDrop: _handleVideoDrop,
        child: CardDropScope<VideoBookRow>(
          registry: _cardDropRegistry,
          // 库页材质（2026-10-25 用户定版）：条目统一走光面
          // 海报（单部 = 海报、合集 = 碟盒叠层）；封面上不压任何角标，信息全进
          // 封面下的副行（[_videoCardMeta]）。墨水屏下材质自动关闭。
          child: ShelfCoverMaterialScope(
            material: ShelfCoverMaterial.glossyPoster,
            // 归档并同步过标记的视频重新导入后，在这里问要不要一起取消其他设备上的标记。
            child: VideoArchiveRecallPrompt(
              database: appModelNoUpdate.database,
              child: _buildPageLayout(allTags),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPageLayout(List<BookTagRow> allTags) {
    return DesktopContentLayout(
      kind: DesktopContentKind.readerShelf,
      child: Column(
        children: <Widget>[
          // 页头 / 搜索筛选行 / 标签行（连同几条提醒横幅）与视频库外壳的
          // 浮动工具栏是同一组工具区：往下滚一起收起、往上滚一起弹回（同一个
          // [FushiFloatingChromeController]）。工具区叠在正文上，收起只滑出
          // 画面、不改正文视口高度——曾经按高度收起，视口一变滚动位置就被
          // 夹紧 / 内容跳动、又被判成反向滚动，滚轮上下都「回弹、滚不动」。
          // 正文主滚动视图把 [FushiFloatingChromeInset] 加成顶部内边距。
          // 不在外壳里时原样常驻（竖排）。
          Expanded(
            child: FushiFloatingChromeOverlay(
              chrome: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildPageHeader(allTags),
                  // 单行页头（2026-10-14）：搜索 / 筛选 / 多选 / 排序 /
                  // 管理标签并进页头动作，搜索点开整行换成搜索栏；筛选
                  // 维度收进「筛选」面板。下面只剩一行 chip：生效中的
                  // 筛选条件（带 ✕）在前、标签在后，两者都没有时零高度。
                  if (widget.section != VideoLibrarySection.home)
                    _buildTagFilterBar(
                      allTags,
                      leadingChips: _activeFilterChips(),
                    ),
                  // 提醒配的是刮削 / 字幕凭据（AniDB / Jimaku 等），属于「在线服务」
                  // 模块；模块关着时那个设置分类不可达（推上去当帧自 pop），提醒
                  // 整条不渲染。媒体服务器不在此列，见 openMediaServerSettings
                  // （BUG-5445）。
                  if (ref
                      .read(appProvider)
                      .moduleVisibility
                      .isEnabled(ModuleId.services))
                    VideoOnlineServicesBanner(
                      preferences: ref.read(preferencesRepositoryProvider),
                      onRegister: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                const OnlineServicesOnboardingPage(),
                          ),
                        );
                      },
                      onOpenSettings: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => SettingsDetailPage(
                              destination: buildServicesDestination(),
                            ),
                          ),
                        );
                      },
                    ),
                  // 有作品刮不出身份时的常驻提醒（BUG-2201）。放在这里而不是正文
                  // sliver 里：正文按分区分三套 sliver，且会随列表滚走。
                  _buildPendingScrapeBanner(),
                ],
              ),
              // 多选态才接管长按：长按落在卡上 = 起手扫选，不抬手滑动即刷出
              // 一段区间。非多选态原样透传（长按仍归卡片自身的菜单）。
              child: SelectionDragArea(
                enabled: _selectionMode,
                onDragBegin: (SelectionSlot slot) =>
                    setState(() => _selection.beginRangeDrag(slot)),
                onDragUpdate: (SelectionSlot slot) =>
                    setState(() => _selection.updateRangeDrag(slot)),
                onDragEnd: () => setState(_selection.endRangeDrag),
                // 鼠标按下即拖 = 拉框框选（反馈 bFtYB0_Arl）；触屏仍是长按扫选。
                onBoxSelectBegin: () => setState(_selection.beginBoxSelect),
                onBoxSelectUpdate: (Set<SelectionSlot> slots) =>
                    setState(() => _selection.updateBoxSelect(slots)),
                child: _buildVideoLibraryBody(),
              ),
            ),
          ),
          // 排序模式的「完成」栏：与批量栏同一种弹簧进出。
          FushiSpringReveal(
            visible: _reordering,
            edge: VerticalDirection.down,
            maintainState: false,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Center(child: LibraryReorderBar(onDone: _endReorder)),
            ),
          ),
          // 批量栏是多选态的底部浮动工具栏：弹簧从底边浮起 / 沉下。
          FushiSpringReveal(
            visible: _selectionMode,
            edge: VerticalDirection.down,
            maintainState: false,
            // 退出多选后沉下去的那一程还画着上一帧的批量栏（只是不再接
            // 指针），沉到底才卸掉。
            child: _selectionMode
                ? (_lastBatchActionBar = _buildBatchActionBar())
                : (_lastBatchActionBar ?? const SizedBox.shrink()),
          ),
        ],
      ),
    );
  }

  /// 视频所属的（有效）合集上锁了：按文件夹 / 刮削归组的合集成员不一定在成员表
  /// 里，快照的成员继承认不到，这里按页面算出的有效合集再问一次。
  bool _hidesVideoByCollection(MediaVisibility visibility, VideoBookRow b) {
    if (!visibility.hidesAnything) return false;
    final int? collectionId = _effectiveCollectionIdForBook(b);
    return collectionId != null && visibility.hidesCollection(collectionId);
  }

  /// 去掉上锁条目后的本地行。下游派生全按这份列表的**身份**记忆化，所以没有要藏的
  /// 就原样返回，有要藏的也只在行 / 口径 / 合集归属换代时重筛——每次 build 都新建一份
  /// 会让整页的记忆化全部落空。
  List<VideoBookRow> _unlockedRows(
    List<VideoBookRow> rows,
    MediaVisibility visibility,
  ) => !visibility.hidesAnything
      ? rows
      : _unlockedRowsMemo.of(
          <Object?>[rows, visibility, _primaryCollectionByEntry],
          () {
            final List<VideoBookRow> visible = <VideoBookRow>[
              for (final VideoBookRow b in rows)
                if (!visibility.hidesVideo(b.bookUid) &&
                    !_hidesVideoByCollection(visibility, b))
                  b,
            ];
            return visible.length == rows.length ? rows : visible;
          },
        );

  Widget _buildVideoLibraryBody() {
    return Builder(
      builder: (BuildContext context) {
        // 首份快照加载失败时按空库画（[_libraryLoadFailed]）。
        final List<VideoBookRow>? loaded =
            _libraryRows ??
            (_libraryLoadFailed ? const <VideoBookRow>[] : null);
        // 首屏要列表与映射**都**到位才画真卡（见 [_libraryMapsReady]）；任一未到
        // 都画同几何骨架。后续刷新用旧列表 / 旧映射顶住，不闪屏。
        final bool firstPaintPending = loaded == null || !_libraryMapsReady;
        // 上锁（未解锁）的视频与上锁合集里的视频先拿掉：之后的标签 / 搜索 / 筛选、
        // 合集折叠、继续观看都只见到可见的条目。
        final MediaVisibility visibility = MediaVisibility.of(context);
        final List<VideoBookRow> all = _unlockedRows(
          loaded ?? const <VideoBookRow>[],
          visibility,
        );
        final Set<String>? filter = ref
            .watch(filteredVideoBookUidsProvider)
            .valueOrNull;
        // BUG-940：合集标签维度。视频成员级过滤须并入——否则「合集打了标签但成员
        // 没打」时成员被剥光、_groupVideos 折叠不出合集组，之后 collectionVisible 也
        // 救不回（无组可留），合集永远筛不出来。
        final Set<int>? collectionFilter = ref
            .watch(filteredCollectionIdsProvider)
            .valueOrNull;
        // 2026-11-22：整条本地派生（标签过滤 → 搜索 → 下拉筛选）只在输入换掉时
        // 重算（[_orderedMemo]）。「规格」筛选的判定读解析器 / 规格服务的异步
        // 结论（结论回来时 setState 重筛，且判定本身要攒批补解析），档位非空时
        // 不缓存、每帧照旧现算。
        List<VideoBookRow> deriveOrdered() {
          _syncPathFacts(all);
          final List<VideoBookRow> books = filter == null
              ? all
              : all.where((VideoBookRow b) {
                  // 成员命中标签、或所属合集命中标签都保留（后者让打了标签的合集其成员
                  // 整组存活、折叠出合集组）。
                  return keepMemberUnderTagFilter(
                    memberMatched: filter.contains(b.bookUid),
                    primaryCollectionId: _effectiveCollectionIdForBook(b),
                    collectionFilter: collectionFilter,
                  );
                }).toList();
          // P5-A：搜索按标题匹配，归一化走与书架/游戏库页同一份
          // [matchesMediaSearch]（全角/片假名/标点折叠），三页搜出的结果口径一致。
          final List<VideoBookRow> searched = _searchQuery.trim().isEmpty
              ? books
              : books.where((VideoBookRow b) {
                  final int? collectionId = _effectiveCollectionIdForBook(b);
                  return matchesMediaSearch(
                    query: _searchQuery,
                    titles: <String>[
                      b.title,
                      if (_metadataWorkByBook[b.bookUid]?.title
                          case final String title)
                        title,
                      if (collectionId != null &&
                          _metadataWorkByCollection[collectionId] != null)
                        _metadataWorkByCollection[collectionId]!.title,
                    ],
                  );
                }).toList();
          // 排序交互重设计：卡片间序在 group 层按当前排序方式做（[_groupVideos]），
          // 这里不再预排散列表（旧 ShelfEntries.sortOrder 死权重已废弃，用户拍板）。
          // TODO-2486：年份 / 看完状态下拉筛选（本地即筛）。年份由条目刮削 airDate
          // 派生（无资料 = 归「未知」桶，条目不消失）；看完状态按 completedAt /
          // lastPositionMs 三档判。
          // 首屏骨架期间屏幕上一张真卡都没有，筛选判据（系列归属 / 来源 / 年份）
          // 要的映射也还是空的：可见集如实为空，不拿空映射筛出一批看不见的条目。
          return <VideoBookRow>[
            if (!firstPaintPending)
              for (final VideoBookRow b in searched)
                if (_passesLocalFilters(b)) b,
          ];
        }

        final List<VideoBookRow> ordered = _specFilters.isNotEmpty
            ? deriveOrdered()
            : _orderedMemo.of(<Object?>[
                all,
                firstPaintPending,
                filter,
                collectionFilter,
                _searchQuery,
                widget.section,
                _yearFilter,
                _effectiveSeriesFilter,
                _watchStatusFilter,
                _archiveFilter,
                _effectiveMediaTypeFilter,
                _effectiveExtrasFilter,
                _effectiveSourceFilter,
                _primaryCollectionByEntry,
                _collectionsById,
                _scrapeMaps,
              ], deriveOrdered);
        // 记录当前可见（已过滤）的本地视频，供批量「全选 / 反选」用（骨架期为空，
        // 批量动作不会作用于看不见的条目）。
        _visibleVideos = ordered;
        return FutureBuilder<_RemoteVideoState?>(
          future: _remoteFuture,
          builder:
              (
                BuildContext context,
                AsyncSnapshot<_RemoteVideoState?> remoteSnap,
              ) {
                // 多端库联合视图（spec 2026-07-12 §2.1/§2.4/§2.5，撤独立远端分区）：把
                // 互联「远端有、本地无」的视频混排成主网格占位卡（云角标 + 远端封面，
                // 点击走现有远端流播 [_openRemote] / 下载 [_downloadRemote]）。云端视频本批
                // 不接（其目录 client 由并行批产出）——[resolveInterconnectVideoClient] 只对互联
                // 后端返回 client，故 remoteSnap 天然只含互联视频，不为云视频造假入口。
                // 离线/未配对/拉取失败（state==null 或 failed）→ 占位卡不出现（只剩本地）；
                // 「显示远端条目」开关关闭 / 标签筛选激活时同样不混排（远端视频无本地标签）。
                // BUG-994：自动刷新/重拉期间（future→waiting、data 暂 null）沿用上次成功态，
                // 避免远端占位卡整批闪一下（对称本地 _library）。失败态不覆盖缓存。
                final _RemoteVideoState? snapState = remoteSnap.data;
                if (snapState != null && !snapState.failed) {
                  _lastRemoteState = snapState;
                }
                if (snapState != null) {
                  // 来源与清单同步：卡片总是配着产出它们的 client（每条的归属
                  // 在 [_RemoteVideoState.owners]）。
                  _remoteVideoSources = snapState.sources;
                } else if (remoteSnap.connectionState == ConnectionState.done) {
                  // 加载完成但没有来源（开关关闭等）：丢弃旧清单，别留幽灵卡片。
                  _lastRemoteState = null;
                  _remoteVideoSources = const <RemoteVideoSource>[];
                  _lookedUpRemoteOwners.clear();
                }
                // 侧栏速览与首页同一份远端清单（不另取数）。
                _continueShare.publishRemote(
                  this,
                  _lastRemoteState?.videos,
                  _lastRemoteState?.owners ??
                      const <String, RemoteVideoSource>{},
                );
                // TODO-2486：远端条目与本地同规则过年份/看完状态筛选（远端无刮削
                // 资料 = 未知年份桶；无完成标记按未完成、进度取 positionMs）。
                // 本机已有同一集的远端条目不出占位卡（BUG-2978：与合集详情页
                // [loadCollectionEpisodeSlots] 的归并同一判据，库页合集卡的
                // 「已看完 x/N」与详情页集数一致）。判重看本地**全量**列表，
                // 本地那集被筛选/搜索藏起来时远端副本也不该顶上来。
                // 反馈 ZjKzpkfZ1N：首页分区没有任何筛选入口（标签栏、筛选面板、
                // 页头搜索都只在系列 / 全部视频出现），而筛选状态与那两个分区
                // 共享（标签还与书架共享）。首页若吃过滤后的列表，在别处选中的
                // 标签会把首页静默筛空、连空态都不出。首页一律取未过滤的全量：
                // 本地取 [all]（骨架期为空，同 [ordered] 口径），远端只保留
                // 「显示远端条目」开关与本机已有同集去重，不过任何筛选。
                final List<VideoBookRow> homeLocal = firstPaintPending
                    ? const <VideoBookRow>[]
                    : all;
                // 2026-11-22：两份远端占位清单只在输入换掉时重算（[_remoteListsMemo]）。
                final _RemoteVideoState? remoteState =
                    snapState ?? _lastRemoteState;
                final bool showRemoteEntries = ref
                    .read(preferencesRepositoryProvider)
                    .showRemoteEntries;
                final ({
                  List<RemoteVideoInfo> filtered,
                  List<RemoteVideoInfo> home,
                })
                remoteLists = _remoteListsMemo.of(
                  <Object?>[
                    all,
                    // 对端上锁条目的显隐（[_visibleRemoteVideos]）。
                    visibility,
                    remoteState,
                    remoteState?.videos,
                    remoteState?.failed,
                    showRemoteEntries,
                    filter,
                    _searchQuery,
                    _yearFilter,
                    _effectiveSeriesFilter,
                    _watchStatusFilter,
                    _archiveFilter,
                    _effectiveMediaTypeFilter,
                    _effectiveExtrasFilter,
                    _effectiveSourceFilter,
                    _specFilters,
                    _primaryCollectionByEntry,
                    _scrapeMaps.scrapedSeasonByUid,
                  ],
                  () {
                    final Set<String> mirroredRemote =
                        _remoteEpisodesMirroredLocally(all, remoteState);
                    final List<RemoteVideoInfo> filtered = <RemoteVideoInfo>[
                      for (final RemoteVideoInfo v in _visibleRemoteVideos(
                        remoteState,
                        filter,
                      ))
                        if (!mirroredRemote.contains(v.id))
                          // BUG-2327：远端占位卡与本地卡同口径过搜索（此前只裁本地列表，
                          // 搜索时远端占位卡照样满屏）。
                          // 远端占位与本地同规则过系列归属筛选，判据同样取**在系列墙上的
                          // 折叠形态**：host 下发的 membership 还要能解析到本机存在的合集
                          // （[_remoteCollectionId]，解析不到系列墙就按散卡降级）。只看
                          // `collection != null` 会让「host 有、本机没有同名合集」的占位卡
                          // 在系列墙上是散卡、在这里却算系列成员。
                          if (matchesMediaSearch(
                                query: _searchQuery,
                                titles: <String>[v.title],
                              ) &&
                              _yearFilter.matches(null) &&
                              matchesVideoSeriesFilter(
                                filter: _effectiveSeriesFilter,
                                inSeries: _remoteCollectionId(v) != null,
                                // 远端占位不带本机刮削挂载信息，判不出是否特典。
                                isAttachedExtra: false,
                              ) &&
                              matchesVideoWatchStatus(
                                filter: _watchStatusFilter,
                                completed: false,
                                lastPositionMs: v.positionMs,
                              ) &&
                              // 远端占位不是本机条目，谈不上归档。
                              matchesVideoArchive(
                                filter: _archiveFilter,
                                archived: false,
                              ) &&
                              // BUG-2835：占位 DTO 没有文件路径、不属于本机任何来源——判
                              // 不出是不是音频 / 特典，就只在这三档都「全部」时出现，不猜。
                              _effectiveMediaTypeFilter ==
                                  VideoMediaTypeFilter.all &&
                              _effectiveExtrasFilter == VideoExtrasFilter.all &&
                              _effectiveSourceFilter == null &&
                              // 远端占位不带文件路径，判不出载体 / 画质。
                              _specFilters.isEmpty)
                            v,
                    ];
                    final List<RemoteVideoInfo> home = visibleHomeRemoteVideos(
                      remote: remoteState == null || remoteState.failed
                          ? const <RemoteVideoInfo>[]
                          : remoteState.videos,
                      local: all,
                      primaryCollectionByEntry: _primaryCollectionByEntry,
                      scrapedSeasons: _scrapeMaps.scrapedSeasonByUid,
                      visibility: MediaVisibility.of(context),
                      showRemoteEntries: showRemoteEntries,
                    );
                    return (filtered: filtered, home: home);
                  },
                );
                final List<RemoteVideoInfo> remoteVideos = remoteLists.filtered;
                final List<RemoteVideoInfo> homeRemote = remoteLists.home;
                // 「管理合集」页的成员数（BUG-4277）：管理页列的是本域全部合集、
                // 不随搜索 / 筛选 / 分区变，成员数也只取未筛选全量（同首页口径）的
                // 折叠结果。放在分区分支之前：「全部视频」分区不建系列墙，挂在系列
                // 墙里就永远发布不到。骨架期归属映射还没到，不发布（不是 0）。
                // 折叠只在输入换掉时重算（[_displayCountsMemo]）；每帧照旧发布，
                // 同值发布在 [CollectionDisplayCounts.publishCounts] 里是空操作。
                if (!firstPaintPending) {
                  _collectionDisplayCounts.publishCounts(
                    _displayCountsMemo.of(
                      <Object?>[
                        homeLocal,
                        homeRemote,
                        _primaryCollectionByEntry,
                        _memberSortIndex,
                        _collectionsById,
                      ],
                      () => collectionDisplayCountsOf<_VideoSlot>(
                        _foldVideoUnits(
                          homeLocal,
                          homeRemote,
                          _primaryCollectionByEntry,
                          _memberSortIndex,
                        ),
                      ),
                    ),
                  );
                }
                // 下拉刷新：保活后切回不再隐式重拉远端，给用户显式强制刷新入口。
                // AlwaysScrollableScrollPhysics 保证内容不足一屏时也能下拉触发。
                // UI v2：散卡网格与合集横排行统一卡宽（用户实报合集卡大一截）——
                // 以 240 为目标宽算响应式列数，两处共用同一实际卡宽。
                // 2026-10 动效重做（与书架散书网格同一套）：首屏的墙格与横滚行卡
                // 错峰淡入；窗口关闭后滚动带出 / 懒加载补入的卡瞬间出现，不拖影。
                // 三个分区共用同一个 State，切分区（[widget.section]）时重开窗口，
                // 新的一屏也有一次进场。
                // 骨架换成真墙也重开窗口（BUG-3235）：窗口从挂载起计时，映射
                // 晚于窗口到达时真卡会直接蹦出来、早于窗口时才有错峰——进场与否
                // 取决于映射快慢。按「骨架 / 真墙」分代，真墙恒有一次完整进场。
                return FushiEntranceScope(
                  replayKey: (widget.section, firstPaintPending),
                  child: FushiRefreshIndicator(
                    onRefresh: _pullToRefresh,
                    // 叠放工具区的高度（恒定，不随显隐变）：转圈从工具区下沿出来。
                    edgeOffset: FushiFloatingChromeInset.of(context),
                    child: _gridZoom(
                      LayoutBuilder(
                        builder:
                            (BuildContext context, BoxConstraints constraints) {
                              final FushiDesignTokens tokens =
                                  FushiDesignTokens.of(context);
                              // 卡目标宽与书架同源（[readerShelfGridExtentForWidth]）：手机窄屏
                              // （宽<600）用 150 → 至少 2 列，不再「1 列铺满整屏、卡片过大」；宽屏
                              // 按断点收敛列数。此前硬编码 240 使手机可用宽≈380 时 floor 出 1 列。
                              final double availableWallWidth =
                                  constraints.maxWidth -
                                  tokens.spacing.card * 2;
                              final ({
                                ({int columns, double cardWidth}) cardLayout,
                                ({int columns, double cardWidth})
                                allVideosCardLayout,
                              })
                              wall = _wallLayouts(constraints);
                              final ({int columns, double cardWidth})
                              cardLayout = wall.cardLayout;
                              final ({int columns, double cardWidth})
                              allVideosCardLayout = wall.allVideosCardLayout;
                              final double chromeInset =
                                  FushiFloatingChromeInset.of(context);
                              // BUG-3235 首屏：分组 / 折叠 / 筛选要的映射还没到，此刻的
                              // 一切分组都是拿空映射算的（全员散卡、系列筛选全判否），
                              // 画出来就是「先铺散卡、再收拢成合集、再换海报」一块块地
                              // 变。等映射，期间画与真实墙同几何的骨架。
                              if (firstPaintPending) {
                                return CustomScrollView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  slivers: <Widget>[
                                    SliverToBoxAdapter(
                                      child: SizedBox(height: chromeInset),
                                    ),
                                    ..._buildLibraryMapsPendingSlivers(
                                      cardLayout: cardLayout,
                                      allVideosCardLayout: allVideosCardLayout,
                                      availableWidth: availableWallWidth,
                                      homeHeroLikely:
                                          loaded == null ||
                                          all.any(_mayHaveContinueProgress) ||
                                          remoteVideos.any(
                                            (RemoteVideoInfo v) =>
                                                v.positionMs > 0,
                                          ),
                                    ),
                                  ],
                                );
                              }
                              return CustomScrollView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                slivers: <Widget>[
                                  // 叠放工具区让出的顶部高度：内容从工具区下方开始、滚动时
                                  // 滚到工具区底下。高度恒定，工具区收起 / 弹回不改版面。
                                  // 恒在（不在外壳里时为 0）：不按条件插拔，免得后面的
                                  // sliver 错位重建。
                                  SliverToBoxAdapter(
                                    child: SizedBox(height: chromeInset),
                                  ),
                                  // UI v2 Phase B：顶部「继续观看 hero + 媒体库概览」条（用户拍板：
                                  // mockup 顶排的收藏筛选换成统计）。空库隐藏；统计按未过滤全量
                                  // [all] 描述整库，不随标签筛选变。
                                  // BUG-995：只看互联远端视频（无本地视频）时也要显示概览+继续观看，
                                  // 故门控与数据都并入 remoteVideos（否则整块消失=用户实报「远端的没有」）。
                                  if (widget.section ==
                                          VideoLibrarySection.home &&
                                      (all.isNotEmpty || homeRemote.isNotEmpty))
                                    SliverToBoxAdapter(
                                      child: _buildOverviewSection(
                                        all,
                                        homeRemote,
                                        homeLocal,
                                        constraints.maxWidth,
                                      ),
                                    ),
                                  if (widget.section ==
                                      VideoLibrarySection.series)
                                    ..._buildLocalVideoSlivers(
                                      all,
                                      ordered,
                                      remoteVideos,
                                      cardLayout,
                                    ),
                                  if (widget.section ==
                                      VideoLibrarySection.allVideos)
                                    ..._buildAllVideoSlivers(
                                      all,
                                      ordered,
                                      remoteVideos,
                                      allVideosCardLayout,
                                    ),
                                  // 首页只有 hero + 横滚行，横滚行卡不参与勾选，所以这一帧
                                  // 没有任何可勾选的格。必须如实登记空可见序：三个分区共用
                                  // 同一个 State，多选态下从「全部视频」切到首页时，可见序
                                  // 若停在上一档，底栏计数与批量删除就作用于一批屏幕上根本
                                  // 没有的条目（批量栏不按分区门控，切过来照样显示）。
                                  if (widget.section ==
                                      VideoLibrarySection.home)
                                    ..._homeSectionSelectionReset(),
                                  if (widget.section ==
                                          VideoLibrarySection.home &&
                                      all.isEmpty &&
                                      homeRemote.isEmpty)
                                    SliverFillRemaining(
                                      hasScrollBody: false,
                                      child: _buildEmpty(),
                                    ),
                                ],
                              );
                            },
                      ),
                    ),
                  ),
                );
              },
        );
      },
    );
  }

  /// 标签过滤、标题搜索与最终分组共用同一份归属：条目所属的**主合集**。
  ///
  /// BUG-1839：这里曾按分区分叉（系列只认 AniDB canonical collection），于是
  /// 用户合集在系列页既折不出合集卡、成员也被判成「无归属」。用户拍板合集就该
  /// 在系列里，分叉去掉后三处（标签过滤 / 标题搜索 / 最终分组）天然同口径。
  int? _effectiveCollectionIdForBook(VideoBookRow book) {
    return _collectionIdByUid[book.bookUid];
  }

  /// 视频首页概览（2026-10 重设计，设计稿 `fushi/build/video_home_design/`）：
  ///
  /// - **首屏**：[FushiContinueSpotlight]（与各库页同一个「继续」组件，
  ///   2026-10-31 合一）——最近在看的那部是主卡（有剧照 = 剧照叠层，只有竖海报 =
  ///   封面 + 信息列），其后几部是旁边（宽屏）/ 下面（窄屏横滑）的封面行。
  /// - 其下横滚行：「已更新未看 → 最近添加」。继续观看全在首屏，不再另起一行。
  /// - 「下一集」不再单独成行：[continueWatchingSeriesIndex] 本身就是 Next-Up 口径
  ///   （最近那集没看完停它、看完取下一集），每部作品在继续观看里只出现一次。
  ///
  /// 主卡与各行取 [filtered] + [remoteVideos]：调用方（首页分区）传的是**未过滤**
  /// 的全量——首页没有筛选入口，不能被别的分区选中的标签筛空（反馈 ZjKzpkfZ1N）。
  /// 远端占位（BUG-995 血缘）照常进继续观看：只看互联远端视频（无本地视频）时也
  /// 有续播入口。没有任何继续观看项时不画主卡，「已更新未看」回到行里；全空时
  /// 整段隐藏。
  Widget _buildOverviewSection(
    List<VideoBookRow> all,
    List<RemoteVideoInfo> remoteVideos,
    List<VideoBookRow> filtered,
    double availableWidth,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double contentWidth = (availableWidth - tokens.spacing.card * 2)
        .clamp(0.0, double.infinity);
    final double cardWidth = videoHomePosterCardWidth(contentWidth);
    // 两份候选只在输入换掉时重算（[_continueItemsMemo] /
    // [_subscriptionUpdatesMemo]）。片长随视频行（`VideoBookRow.durationMs`）：
    // 它只在播放时写，播放写下时读缓存会发新一代书库行，行列表换代即重算。
    final List<Object?> slotInputs = <Object?>[
      filtered,
      remoteVideos,
      _primaryCollectionByEntry,
      _collectionsById,
      _memberSortIndex,
      _scrapeMaps,
      _watchAtByUid,
      _legacyWatchAtByTitle,
    ];
    final List<_HomeContinueItem> continueItems = _continueItemsMemo.of(
      slotInputs,
      () => _collectContinueItems(filtered, remoteVideos),
    );
    final List<_HomeSubscriptionItem> updates = _subscriptionUpdatesMemo.of(
      <Object?>[...slotInputs, _subscribedCollectionIds],
      () => _collectSubscriptionUpdates(filtered, remoteVideos),
    );
    // 首屏就是全部的「继续观看」（[FushiContinueSpotlight]，与书架 / 游戏 /
    // 音乐 / 首页同一个组件；最多 15 部，与原继续观看行同一上限），下面不再
    // 另起一行。
    final List<_HomeHeroData> heroData = <_HomeHeroData>[
      for (final _HomeContinueItem item in continueItems.take(15)) item.hero(),
    ];
    final List<FushiContinueEntry> spotlight = <FushiContinueEntry>[
      for (final _HomeHeroData data in heroData) _spotlightEntry(data),
    ];
    final bool blocks = FushiContinueBlocks.active(context);
    // 首屏（2026-11-01 用户：「留一个大屏的显示，其他都按这个并列卡」）：最近
    // 在看的那部仍是大卡（剧照叠层 / 竖海报封面皮），其余条目换成与书架同一个
    // 封面取色并列卡（[FushiContinueCardRow]）——宽屏排在大卡旁、与大卡等高
    // （高度够就两行），窄屏挂在大卡下面一行横滑。首页没有网格，卡片铺满
    // 可见宽度，卡宽随剧照 / 海报自动定。
    Widget sideCards(double? height) => FushiContinueCardRow.fill(
      rowKey: const ValueKey<String>('video_home_continue_row'),
      bleed: height == null ? tokens.spacing.card : 0,
      fitHeight: height,
      gap: tokens.spacing.gap * 1.5,
      entries: spotlight.sublist(1),
    );
    // 重设计外壳 + 色块布局：最近那部是整行大封面主块（2026-11-12 用户：「视频
    // 首页还是要保留一个是大封面的设计」），其余条目排成与「系列」页签同组件、
    // 同尺寸的整块色块网格（[_rowBlockCard]，规整块、放不下换行），不用半高块
    // （同日：「视频首页都换成这种，现在太小块展示有问题」）。
    final Widget? hero;
    if (spotlight.isEmpty) {
      hero = null;
    } else if (blocks) {
      hero = _continueBlocksSection(spotlight, heroData);
    } else {
      hero = FushiContinueSpotlight(
        main: spotlight.first,
        side: spotlight.sublist(1),
        sideBuilder: spotlight.length > 1 ? sideCards : null,
      );
    }
    final Widget? subscriptionRow = _buildSubscriptionUpdatesRow(
      updates,
      cardWidth,
    );
    final Widget? recentRow = _buildRecentlyAddedRow(
      filtered,
      remoteVideos,
      cardWidth,
    );
    if (hero == null && subscriptionRow == null && recentRow == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.card,
        tokens.spacing.gap,
        tokens.spacing.card,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (hero != null)
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
              child: FushiStaggeredEntrance(index: 0, child: hero),
            ),
          if (subscriptionRow != null) subscriptionRow,
          if (recentRow != null) recentRow,
        ],
      ),
    );
  }

  /// 色块版式的「继续观看」（2026-11-12 用户：「左边大封面完整显示比例，右侧
  /// 两行横滑，跟之前一样只不过用上新样式」）：宽屏最近那部是按 16:9 完整显示的
  /// 剧照主卡（[FushiContinueStillCard]），右边两行「系列」同款整块色块横向
  /// 滑动，两行合起来与主卡等高；窄屏 / 没有剧照时主块在上、其余一行横滑。
  Widget _continueBlocksSection(
    List<FushiContinueEntry> spotlight,
    List<_HomeHeroData> heroData,
  ) {
    final int rest = heroData.length - 1;
    Widget strip({
      int rows = 1,
      double? tileHeight,
      double? tileWidth,
      bool besideLeading = false,
    }) => FushiCoverBlockStrip(
      key: const ValueKey<String>('home_video_continue_blocks'),
      leadingHero: false,
      besideLeading: besideLeading,
      rowSize: FushiCoverBlockSize.regular,
      rows: rows,
      tileHeight: tileHeight,
      tileWidth: tileWidth,
      itemCount: rest,
      itemBuilder: (BuildContext context, int i, FushiCoverBlockSize size) =>
          _rowBlockCard(_heroRowSpec(heroData[i + 1]), size),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final double width = c.maxWidth;
        final FushiContinueEntry first = spotlight.first;
        final bool wide = !FushiCoverBlockStrip.isCompact(width);
        // 宽屏一律左主卡 + 右两行横滑。条目是横图还是竖图要等图解码后才知道
        // （[FushiContinueOrientedEntry]），不能在这里按 `first.still` 分版式：
        // 冷启动时它恒为竖版，整段会退回整行主块（2026-11-13 用户：「视频首页
        // 好像还是没变成之前那样」）。
        if (wide) {
          const double spacing = kFushiCoverBlockSpacing;
          // 主卡：两行整块（204 × 2 + 间距）高、16:9 宽；窗口窄时按 55% 行宽
          // 收，两行块跟着等比缩。
          const double fullHeight = kFushiCoverBlockHeight * 2 + spacing;
          final double mainWidth = rest > 0
              ? (fullHeight * 16 / 9).clamp(0.0, width * 0.55)
              : (fullHeight * 16 / 9).clamp(0.0, width);
          final double mainHeight = mainWidth * 9 / 16;
          final Widget main = SizedBox(
            width: mainWidth,
            height: mainHeight,
            child: FushiContinueOrientedEntry(
              entry: first,
              builder: (FushiContinueEntry e) => e.still
                  ? FushiContinueStillCard(entry: e)
                  : FushiContinueBlockCard(
                      entry: e,
                      size: FushiCoverBlockSize.hero,
                      label: t.video_continue_watching,
                    ),
            ),
          );
          if (rest <= 0) {
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: main,
            );
          }
          final double tileHeight = (mainHeight - spacing) / 2;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              main,
              const SizedBox(width: spacing),
              Expanded(
                child: strip(
                  rows: 2,
                  besideLeading: true,
                  tileHeight: tileHeight,
                  tileWidth:
                      tileHeight *
                      kFushiCoverBlockTargetWidthMedia /
                      kFushiCoverBlockHeight,
                ),
              ),
            ],
          );
        }
        final Widget main = FushiContinueSpotlight(
          main: first,
          blockLabel: t.video_continue_watching,
          blockLeadingHero: true,
        );
        if (rest <= 0) return main;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            main,
            const SizedBox(height: kFushiCoverBlockSpacing),
            strip(),
          ],
        );
      },
    );
  }

  /// 主卡大图的选图顺序：竖排版文字在图下，带片名的横图优先——原盘自带的盘面图
  /// （discArt，区分同一部作品的不同盘）先于刮削的 titleCard；横排版标题叠在图
  /// 上，先取无字背景（backdrop），免得图里的片名与叠加标题重复。
  static List<MediaImageKind> _heroImageKinds({required bool overlay}) =>
      overlay
      ? const <MediaImageKind>[
          MediaImageKind.backdrop,
          MediaImageKind.titleCard,
          MediaImageKind.discArt,
        ]
      : const <MediaImageKind>[
          MediaImageKind.discArt,
          MediaImageKind.titleCard,
          MediaImageKind.backdrop,
        ];

  /// 首屏「继续观看」区的一个条目（[FushiContinueSpotlight]）：有横版剧照
  /// （无字背景优先）就是剧照卡——副标题（「看到第 N 集 · 剩余 M 分钟 · 已看
  /// N 集」）+ 片名 + 进度压在图上；只有竖版海报时按 2:3 封面走封面皮（主卡是
  /// 封面 + 信息列，封面行里是竖封面），不再把竖海报塞进 16:9 卡里垫模糊底
  /// （用户 2026-10-31「那要视频只有竖着的剧照呢」）。卡上不放按钮：点按 =
  /// 续播，长按 / 右键 = 条目菜单（合集菜单里有「打开详情」）。
  FushiContinueEntry _spotlightEntry(_HomeHeroData hero) {
    final String subtitle = <String>[
      if (hero.subtitle.isNotEmpty) hero.subtitle,
      if (hero.detailLine != null) hero.detailLine!,
    ].join(' · ');
    final ImageProvider? still = hero.image(overlay: true);
    final VoidCallback? onOpen = _selectionMode ? null : hero.onPlay;
    final VoidCallback? onLongPress = _selectionMode ? null : hero.onLongPress;
    // NSFW：合集条目按合集、散片按 bookUid；封面按「模糊 NSFW 封面」打模糊。
    final MediaNsfwTarget? nsfw = _videoNsfwTarget(
      collectionId: hero.collectionId,
      bookUid: hero.bookUid,
    );
    Widget nsfwCover(Widget cover) =>
        MediaNsfwCover(target: nsfw, child: cover);
    if (still == null && hero.poster != null) {
      return FushiContinueEntry(
        key: hero.cardKey,
        focusId: hero.focusId,
        cover: nsfwCover(_buildHomePosterImage(hero.poster!)),
        colorSource: hero.poster,
        material: ShelfCoverMaterial.glossyPoster,
        title: hero.title,
        eyebrow: hero.subtitle,
        metaLines: <String>[if (hero.detailLine != null) hero.detailLine!],
        metaIcon: hero.cloud ? FushiIcons.cloud : null,
        subtitle: hero.subtitle,
        byline: hero.detailLine,
        progress: hero.progress,
        onOpen: onOpen,
        onLongPress: onLongPress,
      );
    }
    // 「剧照」取图链的末端会回落到封面 / 远端海报（在线源、未刮削的远端条目
    // 只有竖图）：方向不能按来源猜，交给解码后的真实宽高比定（与首页 dashboard
    // 同一套 [FushiContinueEntry.orientationImage]）——横图是剧照叠层卡，竖图
    // 是封面皮，不再把竖图垫模糊底塞进 16:9（用户 2026-11-05「左边空了一大块，
    // 应该改成自适应」）。
    if (still == null) {
      return FushiContinueEntry(
        key: hero.cardKey,
        focusId: hero.focusId,
        cover: nsfwCover(_buildHomeHeroImage(null)),
        coverAspectRatio: 16 / 9,
        title: hero.title,
        eyebrow: subtitle,
        metaIcon: hero.cloud ? FushiIcons.cloud : null,
        subtitle: hero.subtitle,
        byline: hero.detailLine,
        progress: hero.progress,
        onOpen: onOpen,
        onLongPress: onLongPress,
      );
    }
    return FushiContinueEntry(
      key: hero.cardKey,
      focusId: hero.focusId,
      cover: nsfwCover(_buildHomePosterImage(still)),
      landscapeCover: nsfwCover(_buildHomeHeroImage(still)),
      orientationImage: still,
      colorSource: still,
      material: ShelfCoverMaterial.glossyPoster,
      title: hero.title,
      logo: hero.logo,
      eyebrow: subtitle,
      metaIcon: hero.cloud ? FushiIcons.cloud : null,
      subtitle: hero.subtitle,
      byline: hero.detailLine,
      progress: hero.progress,
      onOpen: onOpen,
      onLongPress: onLongPress,
    );
  }

  /// 竖版海报封面（只有海报、没有横版剧照的作品）：按封面框裁满，失败画占位。
  Widget _buildHomePosterImage(ImageProvider poster) => Image(
    image: poster,
    fit: BoxFit.cover,
    errorBuilder: (BuildContext _, Object __, StackTrace? ___) =>
        ShelfCoverPlaceholder(icon: FushiIcons.video),
  );

  /// 主卡大图：有图走 [LandscapeCoverImage]（竖图回落时自动垫模糊底，不硬裁）；
  /// 无图 / 解码失败画占位。
  Widget _buildHomeHeroImage(ImageProvider? image) {
    if (image == null) {
      return ShelfCoverPlaceholder(icon: FushiIcons.video);
    }
    return LandscapeCoverImage(
      image: image,
      errorBuilder: (BuildContext _) =>
          ShelfCoverPlaceholder(icon: FushiIcons.video),
    );
  }

  String _workTitle(MediaCollectionRow collection) => videoCollectionWorkTitle(
    collection,
    metadataWorkByCollection: _metadataWorkByCollection,
    collectionScrapeMetaById: _collectionScrapeMetaById,
  );

  /// hero / 行卡成员封面回落链：首个有本地封面的成员（组内序），全缺返回 null。
  ImageProvider? _collectionMembersCoverProvider(List<VideoBookRow> members) {
    for (final VideoBookRow m in members) {
      final ImageProvider? provider = _localCoverProvider(m);
      if (provider != null) return provider;
    }
    return null;
  }

  /// 「继续观看」候选：有进度未看完的条目/合集（本地散卡 + 合集 + 远端进度条目），
  /// 按最近观看倒序。第一项提成首屏主卡，其余进「继续观看」横滚行。
  ///
  /// 合集成员本地行 + 远端占位合成一条稳定集序再选集（BUG-3611）。此前远端占位
  /// 不分组、只看 `positionMs > 0` 逐条进行——互联子端看过的每一集（含早已看完
  /// 的）各占一张卡，同一部番在本行铺成一排。选集走 [continueWatchingSeriesIndex]
  /// （Next-Up：最近那集没看完停它、看完取下一集），原「下一集」行因此并入本行。
  List<_HomeContinueItem> _collectContinueItems(
    List<VideoBookRow> filtered,
    List<RemoteVideoInfo> remoteVideos,
  ) {
    final List<VideoContinueCandidate> candidates =
        selectVideoContinueCandidates(
          local: filtered,
          remote: remoteVideos,
          inputs: _continueInputs,
        );
    return <_HomeContinueItem>[
      for (final VideoContinueCandidate c in candidates)
        _HomeContinueItem(
          recentMs: c.recentMs,
          hero: switch (c) {
            VideoContinueSeriesCandidate() => () => _continueCollectionHero(c),
            VideoContinueLocalCandidate(:final VideoBookRow book) =>
              () => _continueEntryHero(book),
            VideoContinueRemoteCandidate(:final RemoteVideoInfo video) =>
              () => _continueRemoteHero(video),
          },
        ),
    ];
  }

  /// 选集输入：本页的合集归属 / 组内序 / 最近观看 / 片长 / 特典快照。
  VideoContinueInputs get _continueInputs => VideoContinueInputs(
    collectionIdByUid: _collectionIdByUid,
    collectionsById: _collectionsById,
    sortIndexByUid: _sortIndexByUid,
    watchAtByUid: _watchAtByUid,
    legacyWatchAtByTitle: _legacyWatchAtByTitle,
    excludedUids: _localExtraBookUids,
    metadataWorkByCollection: _metadataWorkByCollection,
    collectionScrapeMetaById: _collectionScrapeMetaById,
  );

  // ── 首页横滚行的「本地 / 远端」统一槽位 ───────────────────────────────
  //
  // 首页三行（继续观看 / 下一集 / 最近添加）里，一个合集的成员本来就可能一半在
  // 本机、一半只在 host 上。此前只有「继续观看」认远端，另两行的成员表结构上只
  // 装 [VideoBookRow]，于是同一个合集在同一屏上一半互联一半不互联——用户视角就是
  // 「视频首页没完全互联」。改成统一用 [_VideoSlot]：取组内序 / 取观看态 / 取封面 /
  // 点开这四件事按来源分流，其余逻辑（下一集选集、最近添加窗口、排序）两边同一份。

  /// 远端占位同样使用经过 DAO 墓碑裁决的持久归属。
  int? _remoteCollectionId(RemoteVideoInfo video) =>
      _collectionIdByUid[video.id];

  /// 本地与远端成员共享本地保存的组内顺序。
  int _slotSortIndex(_VideoSlot slot) => _continueInputs.sortIndexOf(slot);

  /// 最近观看时刻（epoch 毫秒，0 = 没看过），口径见 [VideoContinueInputs.watchedAtMsOf]。
  int _slotWatchedAtMs(_VideoSlot slot) => _continueInputs.watchedAtMsOf(slot);

  /// 入库时刻（epoch 毫秒）；远端 host 不带该字段（旧 host）时为 null。
  int? _slotImportedAtMs(_VideoSlot slot) =>
      slot.local?.importedAt ?? slot.remote?.importedAt;

  List<VideoSeriesPlaybackState> _slotPlaybackStates(List<_VideoSlot> slots) =>
      _continueInputs.playbackStatesOf(slots);

  ImageProvider? _slotCoverProvider(_VideoSlot slot) {
    final VideoBookRow? local = slot.local;
    return local != null
        ? _localCoverProvider(local)
        : _remoteCoverProvider(slot.remote!);
  }

  void _openSlot(_VideoSlot slot, {int? playlistCollectionId}) {
    final VideoBookRow? local = slot.local;
    if (local != null) {
      unawaited(_open(local, playlistCollectionId: playlistCollectionId));
      return;
    }
    unawaited(_openRemote(slot.remote!));
  }

  /// 合集成员里的本地行（合集自身封面回落链只认本地文件）。
  List<VideoBookRow> _localMembersOf(List<_VideoSlot> slots) => <VideoBookRow>[
    for (final _VideoSlot slot in slots)
      if (slot.local != null) slot.local!,
  ];

  /// 「已更新未看」候选：**订阅过的作品**（[_subscribedCollectionIds]）里还有
  /// 集数没看的合集，按未看成员最新入库时刻倒序；点开直接播第一集没看的
  /// （[selectVideoSubscriptionUpdate]，Next-Up 口径）。竖排版画成横滚行
  /// （[_buildSubscriptionUpdatesRow]），横排版画成主卡右侧的列表面板
  /// （[_buildSubscriptionPanel]），两处同一份候选。
  ///
  /// 用户视角：订阅的番剧「更新了就看，跟收菜一样」——不用逐个点进合集看哪部
  /// 更新了。与「继续观看」的区别：那一行要求有播放痕迹，新订阅一集没看过的
  /// 作品进不去；与「最近添加」的区别：那一行 14 天后消失、看没看不管。成员
  /// 序列与两行同口径（本地行 + 远端占位合成一条稳定集序）。
  List<_HomeSubscriptionItem> _collectSubscriptionUpdates(
    List<VideoBookRow> filtered,
    List<RemoteVideoInfo> remoteVideos,
  ) {
    if (_subscribedCollectionIds.isEmpty) {
      return const <_HomeSubscriptionItem>[];
    }
    final Map<int, List<_VideoSlot>> grouped = <int, List<_VideoSlot>>{};
    for (final VideoBookRow book in filtered) {
      if (_localExtraBookUids.contains(book.bookUid)) continue;
      final int? cid = _collectionIdByUid[book.bookUid];
      if (cid != null &&
          _subscribedCollectionIds.contains(cid) &&
          _collectionsById.containsKey(cid)) {
        grouped
            .putIfAbsent(cid, () => <_VideoSlot>[])
            .add(_VideoSlot(local: book));
      }
    }
    for (final RemoteVideoInfo video in remoteVideos) {
      final int? cid = _remoteCollectionId(video);
      if (cid == null || !_subscribedCollectionIds.contains(cid)) continue;
      grouped
          .putIfAbsent(cid, () => <_VideoSlot>[])
          .add(_VideoSlot(remote: video));
    }
    final List<_HomeSubscriptionItem> items = <_HomeSubscriptionItem>[];
    grouped.forEach((int cid, List<_VideoSlot> members) {
      // 只有远端占位、合集本机已不存在时没有卡可画（与改动前同口径）。
      final MediaCollectionRow? collection = _collectionsById[cid];
      if (collection == null) return;
      members.sort(
        (_VideoSlot a, _VideoSlot b) =>
            _slotSortIndex(a).compareTo(_slotSortIndex(b)),
      );
      final VideoSubscriptionUpdate? update = selectVideoSubscriptionUpdate(
        _slotPlaybackStates(members),
        <int?>[for (final _VideoSlot m in members) _slotImportedAtMs(m)],
      );
      if (update == null) return;
      items.add(
        _HomeSubscriptionItem(
          collection: collection,
          members: members,
          target: members[update.targetIndex],
          update: update,
        ),
      );
    });
    items.sort(
      (_HomeSubscriptionItem a, _HomeSubscriptionItem b) => b
          .update
          .latestUnwatchedImportedAtMs
          .compareTo(a.update.latestUnwatchedImportedAtMs),
    );
    return items;
  }

  /// 「已更新未看」横滚行（竖排版 / 没有主卡时）：前 15 部，副行「第 n 集 · N 集未看」。
  Widget? _buildSubscriptionUpdatesRow(
    List<_HomeSubscriptionItem> updates,
    double cardWidth,
  ) {
    if (updates.isEmpty) return null;
    return _buildHorizontalCardRow(
      title: t.video_home_subscription_updates,
      blocksKey: const ValueKey<String>('home_video_subscription_blocks'),
      controller: _subscriptionRowController,
      cardWidth: cardWidth,
      items: <_VideoRowItem>[
        for (final _HomeSubscriptionItem item in updates.take(15))
          _VideoRowItem(
            recentMs: item.update.latestUnwatchedImportedAtMs,
            spec: _RowCardSpec(
              cardKey: ValueKey<String>(
                'home_video_subscription_collection_${item.collection.id}',
              ),
              focusId: FushiFocusId(
                'home-video-subscription-collection-${item.collection.id}',
              ),
              cover: _collectionPosterProvider(
                item.collection,
                item.members,
                item.target,
              ),
              title: _workTitle(item.collection),
              onTap: () => _openSlot(
                item.target,
                playlistCollectionId: item.collection.id,
              ),
              onLongPress: () => _showCollectionContextMenu(
                item.collection,
                onContinue: () => _openSlot(
                  item.target,
                  playlistCollectionId: item.collection.id,
                ),
                cover: () => _collectionPosterProvider(
                  item.collection,
                  item.members,
                  item.target,
                ),
                title: _workTitle(item.collection),
              ),
              tags: _collectionTagChips(item.collection.id),
              secondaryText: t.video_home_subscription_unwatched_episode(
                n: item.episodeNumber,
                count: item.update.unwatchedCount,
              ),
              cloudBadge: item.target.local == null,
              collectionId: item.collection.id,
              remoteArt: _remoteArtSourceOf(item.members),
            ),
          ),
      ],
    );
  }

  /// 「最近添加」横滚行：入库 [kVideoRecentlyAddedWindow]（14 天）内的条目按入库
  /// 时刻倒序取前 15，副行「最近添加 · 第 N 集」。
  ///
  /// 远端占位也进本行——前提是 host 下发了 [RemoteVideoInfo.importedAt]（旧 host
  /// 不带 → 与改动前逐字节同行为，不进本行）。此前这一行结构上只装本地行，于是
  /// 「host 上新入库了一批」在子设备首页完全看不见。
  Widget? _buildRecentlyAddedRow(
    List<VideoBookRow> filtered,
    List<RemoteVideoInfo> remoteVideos,
    double cardWidth,
  ) {
    // 候选的分组 / 选集 / 排序只在输入换掉、或窗口判定到了下一次翻转时刻时重算
    // （[_recentlyAddedMemo]）；行卡 spec（封面、标签、文案）每帧照旧现建，只建
    // 显示出来的前 15 张。
    final List<Object?> keys = <Object?>[
      filtered,
      remoteVideos,
      _primaryCollectionByEntry,
      _collectionsById,
      _memberSortIndex,
      _scrapeMaps,
    ];
    final int? cachedNextChange = _recentlyAddedNextChangeMicros;
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    // 到了下一次翻转时刻，或系统时钟被往回拨过（回拨后窗口判定可能反向翻转，
    // 翻转时刻表只对「时间往前走」成立）：作废重算。
    final int? computedAt = _recentlyAddedComputedAtMicros;
    if ((cachedNextChange != null && nowMicros >= cachedNextChange) ||
        (computedAt != null && nowMicros < computedAt)) {
      _recentlyAddedMemo.clear();
    }
    final _RecentlyAddedData data = _recentlyAddedMemo.of(
      keys,
      () => _collectRecentlyAdded(filtered, remoteVideos),
    );
    _recentlyAddedNextChangeMicros = data.nextChangeMicros;
    _recentlyAddedComputedAtMicros = nowMicros;
    final List<_VideoRowItem> recent = <_VideoRowItem>[
      for (final _RecentlyAddedEntry entry in data.entries.take(15))
        _recentlyAddedRowItem(entry),
    ];
    if (recent.isEmpty) return null;
    return _buildHorizontalCardRow(
      title: t.home_recently_added,
      blocksKey: const ValueKey<String>('home_video_recent_blocks'),
      controller: _recentRowController,
      cardWidth: cardWidth,
      items: recent,
    );
  }

  /// 「最近添加」行的候选（与改动前同一套规则，只是不再每帧重算）：入库窗口内的
  /// 条目，合集成员合成一项（取最新入库那集，集号按全体成员组内序），按入库
  /// 时刻倒序。另带窗口判定下一次翻转的时刻，到点后缓存作废。
  _RecentlyAddedData _collectRecentlyAdded(
    List<VideoBookRow> filtered,
    List<RemoteVideoInfo> remoteVideos,
  ) {
    final DateTime now = DateTime.now();
    final Map<int, List<_VideoSlot>> allMembersByCollection =
        <int, List<_VideoSlot>>{};
    final Map<int, List<_VideoSlot>> grouped = <int, List<_VideoSlot>>{};
    final List<_VideoSlot> loose = <_VideoSlot>[];
    final List<_VideoSlot> candidates = <_VideoSlot>[
      for (final VideoBookRow book in filtered)
        if (!_localExtraBookUids.contains(book.bookUid))
          _VideoSlot(local: book),
      for (final RemoteVideoInfo video in remoteVideos)
        _VideoSlot(remote: video),
    ];
    for (final _VideoSlot slot in candidates) {
      final VideoBookRow? local = slot.local;
      final int? cid = local != null
          ? _collectionIdByUid[local.bookUid]
          : _remoteCollectionId(slot.remote!);
      final bool inCollection =
          cid != null && _collectionsById.containsKey(cid);
      if (inCollection) {
        allMembersByCollection.putIfAbsent(cid, () => <_VideoSlot>[]).add(slot);
      }
      if (!isVideoRecentlyAdded(
        importedAt: _slotImportedAtMs(slot),
        now: now,
      )) {
        continue;
      }
      if (inCollection) {
        grouped.putIfAbsent(cid, () => <_VideoSlot>[]).add(slot);
      } else {
        loose.add(slot);
      }
    }
    final List<_RecentlyAddedEntry> entries = <_RecentlyAddedEntry>[];
    grouped.forEach((int cid, List<_VideoSlot> members) {
      members.sort(
        (_VideoSlot a, _VideoSlot b) =>
            (_slotImportedAtMs(b) ?? 0).compareTo(_slotImportedAtMs(a) ?? 0),
      );
      final _VideoSlot latest = members.first;
      final List<_VideoSlot> allMembers =
          allMembersByCollection[cid] ?? members;
      allMembers.sort(
        (_VideoSlot a, _VideoSlot b) =>
            _slotSortIndex(a).compareTo(_slotSortIndex(b)),
      );
      final int latestIndex = allMembers.indexWhere(
        (_VideoSlot value) => identical(value, latest),
      );
      entries.add(
        _RecentlyAddedEntry(
          recentMs: _slotImportedAtMs(latest) ?? 0,
          slot: latest,
          collection: _collectionsById[cid]!,
          members: members,
          memberCount: allMembers.length,
          episodeNumber: latestIndex < 0 ? null : latestIndex + 1,
        ),
      );
    });
    for (final _VideoSlot slot in loose) {
      entries.add(
        _RecentlyAddedEntry(recentMs: _slotImportedAtMs(slot) ?? 0, slot: slot),
      );
    }
    entries.sort(
      (_RecentlyAddedEntry a, _RecentlyAddedEntry b) =>
          b.recentMs.compareTo(a.recentMs),
    );
    return (
      entries: entries,
      nextChangeMicros: videoRecentlyAddedNextChangeMicros(
        importedAts: <int?>[
          for (final _VideoSlot slot in candidates) _slotImportedAtMs(slot),
        ],
        now: now,
      ),
    );
  }

  /// 「最近添加」一项 → 行卡（合集项：竖版作品封面链 + 「第 N 集」；散项：
  /// [_recentlyAddedSpec] / [_recentlyAddedRemoteSpec]）。
  _VideoRowItem _recentlyAddedRowItem(_RecentlyAddedEntry entry) {
    final MediaCollectionRow? collection = entry.collection;
    final _VideoSlot latest = entry.slot;
    if (collection == null) {
      final VideoBookRow? local = latest.local;
      return _VideoRowItem(
        recentMs: entry.recentMs,
        spec: local != null
            ? _recentlyAddedSpec(local)
            : _recentlyAddedRemoteSpec(latest.remote!),
      );
    }
    final int cid = collection.id;
    final List<_VideoSlot> members = entry.members!;
    final int? episodeNumber = entry.episodeNumber;
    return _VideoRowItem(
      recentMs: entry.recentMs,
      spec: _RowCardSpec(
        cardKey: ValueKey<String>('home_video_recent_collection_$cid'),
        collectionId: cid,
        focusId: FushiFocusId('home-video-recent-collection-$cid'),
        // 竖版作品封面链；纯远端合集回落到最新那一集的远端封面。
        cover: _collectionPosterProvider(collection, members, latest),
        title: _workTitle(collection),
        onTap: () => _openCollectionDetail(collection),
        onLongPress: () => _showCollectionContextMenu(
          collection,
          cover: () => _collectionPosterProvider(collection, members, latest),
          title: _workTitle(collection),
        ),
        tags: _collectionTagChips(cid),
        secondaryText: episodeNumber == null
            ? t.video_playlist_episodes(count: entry.memberCount)
            : t.video_home_recent_episode_number(n: episodeNumber),
        cloudBadge: latest.local == null,
        remoteArt: _remoteArtSourceOf(members),
      ),
    );
  }

  /// 横滚行骨架：区块标题 + 定高横向 ListView。鼠标拖拽经
  /// [HorizontalDragScrollable] 放开；触屏行为不变。
  ///
  /// **裸滚轮不横滚，Shift + 滚轮才横滚**（BUG-1536，用户实报「视频主页的横向
  /// 滚动要按住 shift+滚轮才行，不然会把上下滚动行为抢走」）：本行嵌在首页的
  /// 纵向 `CustomScrollView` 里，指针停在行上时若把滚轮的 `dy` 投到横轴（旧的
  /// [WheelToHorizontalScroll] 桥），整页纵向滚动就被这一行吃掉。撤掉桥后
  /// 未按 Shift 时横向 `Scrollable` 只取 `scrollDelta.dx`（物理滚轮恒 0）→ 不
  /// 向 `PointerSignalResolver` 登记 → 事件冒泡给外层纵向滚动；按住 Shift 时
  /// Flutter 自己就会对物理鼠标翻轴（`ScrollBehavior.pointerAxisModifiers`
  /// 默认 Shift，见 `scrollable.dart` 的 `_pointerSignalEventDelta`），横滚由
  /// 框架提供，无需任何自有代码。行为守卫见
  /// `test/pages/collection_relations_section_test.dart`。
  ///
  /// 重设计外壳的色块布局（[FushiContinueBlocks.active]）下整段换成与「系列」
  /// 页签同一种卡片（[FushiCoverBlocks] 规整整块、放不下换行；每块是系列墙
  /// 同一个 [_videoCoverBlock]，横 / 竖封面自适应），上方粗大分区
  /// 标题；副行（「第 N 集 · M 集未看」/「最近添加」）、☁ 与标签进色块文字区
  /// （2026-11-12 用户：「这些也用新样式吧」「改成跟系列一样展示吧这里」）。
  /// 封面网格布局与墨水屏保留下面的竖版封面卡横滚行。
  Widget _buildHorizontalCardRow({
    required String title,
    required Key blocksKey,
    required ScrollController controller,
    required double cardWidth,
    required List<_VideoRowItem> items,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (FushiContinueBlocks.active(context)) {
      return _blocksSectionFrame(
        tokens,
        header: FushiBlockSectionTitle(title),
        blocks: FushiCoverBlocks(
          key: blocksKey,
          // 与系列页正常整块同尺寸（规整块，放不下换行）：分区里不排拼贴首块 /
          // 半高块。
          layout: null,
          itemCount: items.length,
          itemBuilder:
              (BuildContext context, int i, FushiCoverBlockSize size) =>
                  _rowBlockCard(items[i].spec, size),
        ),
      );
    }
    return _buildHorizontalRowFrame(
      header: Text(title, style: tokens.type.sectionLabel),
      controller: controller,
      cardWidth: cardWidth,
      itemCount: items.length,
      itemBuilder: (int i) => _buildRowMediaCard(items[i].spec, cardWidth),
    );
  }

  /// 色块分区（真内容与骨架共用）：分区标题 + 色块，分区之间留够色块投影的
  /// 余量，投影不压到下一段的标题上。
  Widget _blocksSectionFrame(
    FushiDesignTokens tokens, {
    required Widget header,
    required Widget blocks,
  }) => Padding(
    padding: EdgeInsets.only(bottom: tokens.spacing.card * 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        header,
        SizedBox(height: tokens.spacing.card),
        blocks,
      ],
    ),
  );

  /// 「继续观看」其余条目在色块版式下的信息：与主卡同一份 [_HomeHeroData]，
  /// 副行「看到第 N 集 · 剩 M 分钟 · 已看 N 集」，进度同主卡。
  _RowCardSpec _heroRowSpec(_HomeHeroData hero) => _RowCardSpec(
    cardKey: hero.cardKey,
    focusId: hero.focusId,
    cover: hero.poster ?? hero.image(overlay: false),
    title: hero.title,
    onTap: hero.onPlay,
    onLongPress: hero.onLongPress,
    secondaryText: <String>[
      if (hero.subtitle.isNotEmpty) hero.subtitle,
      if (hero.detailLine != null) hero.detailLine!,
    ].join(' · '),
    cloudBadge: hero.cloud,
    progress: hero.progress,
    collectionId: hero.collectionId,
    bookUid: hero.bookUid,
    remoteArt: hero.remoteArt,
  );

  /// 色块版式下分区的一块：与竖版行卡同一份信息（[_RowCardSpec]），卡壳与视觉
  /// 同系列墙（[shelfCoverCard] + [_videoCoverBlock] 竖版槽 + [FushiHoverLift]），
  /// 拼贴首块带刮削的 logo / 背景图 / 简介（[_videoBlockMeta]）。分区不参与多选
  /// （与行卡同一纪律）：多选态下点按 / 长按置 null、不画勾选圈。
  /// 视频库条目的 NSFW 宿主：合集条目按合集、本地散片按 bookUid；远端占位
  /// （两者都没有）不可标。
  MediaNsfwTarget? _videoNsfwTarget({int? collectionId, String? bookUid}) {
    if (collectionId != null) return MediaNsfwTarget.collection(collectionId);
    return bookUid == null ? null : MediaNsfwTarget.video(bookUid);
  }

  MediaNsfwTarget? _rowSpecNsfw(_RowCardSpec spec) =>
      _videoNsfwTarget(collectionId: spec.collectionId, bookUid: spec.bookUid);

  Widget _rowBlockCard(_RowCardSpec spec, FushiCoverBlockSize size) =>
      MediaNsfwCoverScope(
        target: _rowSpecNsfw(spec),
        child: _rowBlockCardInner(spec, size),
      );

  Widget _rowBlockCardInner(_RowCardSpec spec, FushiCoverBlockSize size) {
    final ImageProvider? cover = spec.cover;
    final int? collectionId = spec.collectionId;
    final String? bookUid = spec.bookUid;
    final Widget card = shelfCoverCard(
      key: spec.cardKey,
      focusId: spec.focusId,
      padding: EdgeInsets.zero,
      onTap: _selectionMode ? null : spec.onTap,
      onLongPress: _selectionMode ? null : spec.onLongPress,
      // 分区不参与勾选：多选态右键与点按 / 长按一样让位，不弹针对选中集的批量菜单。
      onSecondaryTap: _selectionMode ? null : spec.onLongPress,
      child: _videoCoverBlock(
        size: size,
        orientation: VideoCardOrientation.portrait,
        title: spec.title,
        covers: <Widget>[
          if (cover == null)
            ShelfCoverPlaceholder(icon: FushiIcons.video)
          else
            PortraitCoverImage(
              image: cover,
              errorBuilder: (BuildContext _) =>
                  ShelfCoverPlaceholder(icon: FushiIcons.video),
            ),
        ],
        tintImage: cover,
        selectionMode: false,
        selected: false,
        subtitle: spec.secondaryText,
        leadingIcon: spec.cloudBadge ? FushiIcons.cloud : null,
        progress: spec.progress,
        completed: (spec.progress ?? 0) >= 1,
        tags: spec.tags,
        poster:
            collectionId != null || bookUid != null || spec.remoteArt != null
            ? _videoBlockMeta(
                collectionId: collectionId,
                bookUid: bookUid,
                remoteArt: spec.remoteArt,
              )
            : null,
      ),
    );
    return FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => card,
    );
  }

  /// 横滚行的版式本体（标题 + 定高横向列表 + 悬停余量 + 错峰进场）。真实行
  /// [_buildHorizontalCardRow] 与首屏骨架行 [_buildHomeRowsSkeleton] 共用这一份，
  /// 骨架换成真行时标题、卡片的位置与行高逐像素不变（BUG-3235「同几何不跳」）。
  /// 首页行卡一律竖版 2:3（[cardWidth] 宽，[videoHomePosterCardWidth]）。
  Widget _buildHorizontalRowFrame({
    required Widget header,
    required ScrollController? controller,
    required double cardWidth,
    required int itemCount,
    required Widget Function(int index) itemBuilder,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double coverHeight = videoCoverHeightForPortraitWidth(cardWidth);
    final double rowCardHeight = coverHeight + _videoRowCardTextBlock(context);
    // BUG-2002：悬停放大是纯绘制变换（AnimatedScale 以卡中心放大），行视口高度
    // 恰等于卡高时，放大溢出的上下 (scale-1)/2 会被 ListView 视口裁成平边——
    // 墙格没这个问题（格间不裁、只有视口边缘裁），横滚行每张卡都贴着视口上下沿。
    // 行高留出溢出余量、卡片自身尺寸不变；不能用 Clip.none：懒加载 cacheExtent
    // 里已构建的卡会画到行外。
    final double liftHeadroom = rowCardHeight * (kFushiHoverLiftScale - 1) / 2;
    // 同理左右：首张 / 末张卡贴着视口左右沿，放大溢出的横向余量也被裁平
    // （BUG-3278，BUG-2281 首页「继续」行同款）。列表首尾各留一张卡的溢出量，
    // 卡片自身尺寸与间距不变。
    final double liftSideRoom = cardWidth * (kFushiHoverLiftScale - 1) / 2;
    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spacing.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap / 2),
            child: header,
          ),
          SizedBox(
            height: rowCardHeight + liftHeadroom * 2,
            // [SectionSwipeCascade]：首页几乎整屏都是横滚行，行内横滑归行；行已
            // 滚到边缘后继续拖，交给 [SectionSwipeNavigator] 级联切到相邻分区。
            child: SectionSwipeCascade(
              child: HorizontalDragScrollable(
                child: ListView.separated(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: liftSideRoom),
                  physics: desktopAwareScrollPhysics(),
                  itemCount: itemCount,
                  separatorBuilder: (BuildContext _, int __) =>
                      SizedBox(width: tokens.spacing.gap),
                  itemBuilder: (BuildContext context, int i) => Padding(
                    padding: EdgeInsets.symmetric(vertical: liftHeadroom),
                    child: FushiStaggeredEntrance(
                      index: i,
                      child: itemBuilder(i),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 横滚行通用卡：**恒竖版 2:3 作品封面**（2026-10 首页重设计：不再按封面图
  /// 宽高比探测横 / 竖卡，横图进竖槽由 [PortraitCoverImage] 垫模糊底）。
  ///
  /// 2026-10-25 材质定版：封面上不压任何角标（原「新」/「第 N 集」/ 云 / 标签
  /// chip / 底边进度条），信息全进封面下的 [_videoCardMeta]：[secondaryText] 是
  /// 副行，[cloudBadge] 变成副行前导 ☁，[progressFraction] 画在副行下的进度条，
  /// [tags]（BUG-1808）是副行尾部的「色点 + 标签名」。
  Widget _buildRowMediaCard(_RowCardSpec spec, double cardWidth) =>
      MediaNsfwCoverScope(
        target: _rowSpecNsfw(spec),
        child: _buildRowMediaCardInner(spec, cardWidth),
      );

  Widget _buildRowMediaCardInner(_RowCardSpec spec, double cardWidth) {
    final Key cardKey = spec.cardKey;
    final FushiFocusId focusId = spec.focusId;
    final ImageProvider? cover = spec.cover;
    final VoidCallback onTap = spec.onTap;
    final VoidCallback? onLongPress = spec.onLongPress;
    final double coverHeight = videoCoverHeightForPortraitWidth(cardWidth);
    final Widget card = SizedBox(
      width: cardWidth,
      child: shelfCoverCard(
        key: cardKey,
        focusId: focusId,
        padding: EdgeInsets.zero,
        // 多选纪律（PR#664 复核）：横滚行是墙内容的**快捷镜像，不参与勾选**
        // ——勾选一律走墙卡/合集卡（行卡不在 setVisibleOrder 的可见序里，
        // 参与勾选会打乱 Shift 区间语义）。进入多选态后行卡点击不得再触发
        // 播放/流播（误触会把批量操作中途弹进播放器），长按/右键置 null
        // 让位祖先 SelectionDragArea 扫选，与墙卡同一纪律。
        onTap: _selectionMode ? null : onTap,
        onLongPress: _selectionMode ? null : onLongPress,
        onSecondaryTap: _selectionMode ? null : onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              height: coverHeight,
              child: ShelfCoverFrame(
                child: cover == null
                    ? ShelfCoverPlaceholder(icon: FushiIcons.video)
                    : PortraitCoverImage(
                        image: cover,
                        errorBuilder: (BuildContext _) =>
                            ShelfCoverPlaceholder(icon: FushiIcons.video),
                      ),
              ),
            ),
            Expanded(
              child: _videoCardMeta(
                title: spec.title,
                subtitle: spec.secondaryText,
                leadingIcon: spec.cloudBadge ? FushiIcons.cloud : null,
                tags: spec.tags,
              ),
            ),
          ],
        ),
      ),
    );

    // BUG-2002 悬停抬升：与墙卡 [_buildCard] 同一个壳（含墨水屏/减弱动态效果
    // 两处降级）。横滚卡不参与勾选，但多选态下点击已置 null（见上方纪律注释），
    // 指针反馈一并关掉，与墙卡同一口径。
    return FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => card,
    );
  }

  /// 单个视频（非播放列表）的集内进度：播放器记下的片长优先，没有再用刮削片长；
  /// 都不知道 / 没开播返回 null（不造百分比）。播放列表的位置只对当前那一集，
  /// 片长口径对不上，同样返回 null。
  double? _bookPositionFraction(VideoBookRow book) {
    if (book.lastPositionMs <= 0) return null;
    if (playlistEpisodeCount(book.playlistJson) > 1) return null;
    final int? runtimeMinutes = _runtimeMinutesByBookUid[book.bookUid];
    final int? durationMs =
        book.durationMs ??
        (runtimeMinutes != null && runtimeMinutes > 0
            ? runtimeMinutes * 60000
            : null);
    if (durationMs == null || durationMs <= 0) return null;
    return (book.lastPositionMs / durationMs).clamp(0.0, 1.0);
  }

  /// 合集某一集（本地行或远端占位）的集内进度；不知道片长返回 null。
  double? _slotPositionFraction(_VideoSlot slot) {
    final VideoBookRow? local = slot.local;
    if (local != null) return _bookPositionFraction(local);
    final RemoteVideoInfo remote = slot.remote!;
    final int? durationMs = remote.durationMs;
    if (remote.positionMs <= 0 || durationMs == null || durationMs <= 0) {
      return null;
    }
    return (remote.positionMs / durationMs).clamp(0.0, 1.0);
  }

  /// 合集竖版作品封面链：合集自有封面 → 刮削作品海报 → 成员本地封面借用 →
  /// [fallback] 那一集（纯远端合集时是远端封面）。不取 titleCard / backdrop 横图。
  ImageProvider? _collectionPosterProvider(
    MediaCollectionRow collection,
    List<_VideoSlot> members,
    _VideoSlot fallback,
  ) {
    return _collectionOwnCover(collection) ??
        _canonicalCollectionPosterProvider(collection.id) ??
        _membersRemoteSeriesCoverProvider(members) ??
        _collectionMembersCoverProvider(_localMembersOf(members)) ??
        _slotCoverProvider(fallback);
  }

  /// 本地单条的竖版封面：刮削作品海报 → 自身封面。
  ImageProvider? _bookPosterProvider(VideoBookRow book) =>
      _canonicalBookPosterProvider(book.bookUid) ?? _localCoverProvider(book);

  /// 首屏继续观看卡·本地散片：大图 titleCard / backdrop（散装电影刮削图组）→
  /// 自身封面。
  _HomeHeroData _continueEntryHero(VideoBookRow book) {
    final int episodeCount = playlistEpisodeCount(book.playlistJson);
    final int? episodeNumber = episodeCount > 1
        ? book.currentEpisode + 1
        : null;
    final String title = _metadataWorkByBook[book.bookUid]?.title ?? book.title;
    final ImageProvider? poster = _bookPosterProvider(book);
    final _HeroCleanArt clean = _heroCleanArt(
      _episodeStillProvider(book),
      _videoBlockMeta(bookUid: book.bookUid),
    );
    return _HomeHeroData(
      cardKey: ValueKey<String>('home_video_continue_${book.bookUid}'),
      bookUid: book.bookUid,
      focusId: FushiFocusId('home-video-continue-${book.bookUid}'),
      title: title,
      subtitle: _continueSecondaryText(book, episodeNumber: episodeNumber),
      poster: poster,
      logo: clean.logo,
      image: ({required bool overlay}) =>
          (overlay ? clean.image : null) ??
          _episodeStillProvider(book) ??
          _mediaImageProvider(
            _mediaImagesByBookUid[book.bookUid],
            _heroImageKinds(overlay: overlay),
          ) ??
          _canonicalWorkLandscapeProvider(
            _metadataWorkByBook[book.bookUid],
            overlay: overlay,
          ) ??
          _localCoverProvider(book),
      progress: episodeNumber == null
          ? _bookPositionFraction(book)
          : videoWatchFraction(
              completed: book.completedAt != null,
              currentEpisode: book.currentEpisode,
              episodeCount: episodeCount,
            ),
      onPlay: () => unawaited(_open(book)),
      onLongPress: () => _showVideoMenu(
        book,
        cover: () => _bookPosterProvider(book),
        title: title,
      ),
    );
  }

  /// 合集目标集的副标题：目标集还没开播（上一集看完落到的下一集）→「下一集 ·
  /// 第 N 集」；有进度 →「看到第 N 集 · 剩 M 分钟」。由成员自身状态决定，不另传
  /// 标志。行卡与主卡共用。
  String _continueCollectionSecondaryText(
    VideoContinueSeriesCandidate candidate,
  ) => videoContinueSeriesSubtitle(
    candidate,
    startedLocalText: (VideoBookRow book, int n) =>
        _continueSecondaryText(book, episodeNumber: n),
  );

  /// 首屏继续观看卡·合集：大图走 v68 选图链（titleCard / backdrop，Jellyfin
  /// preferThumb 口径）→ 刮削作品横图 → 目标集截帧 → 竖版作品封面链；进度条 =
  /// 目标集集内进度（不知道片长时退回已看完成员 / 总数）。目标集只在 host 上时
  /// 点卡流播、副标题前导 ☁。
  _HomeHeroData _continueCollectionHero(
    VideoContinueSeriesCandidate candidate,
  ) {
    final MediaCollectionRow collection = candidate.collection;
    final List<_VideoSlot> members = candidate.members;
    final int completedCount = candidate.completedCount;
    final _VideoSlot target = candidate.target;
    final RemoteVideoInfo? remoteArt = _remoteArtSourceOf(members);
    final _HeroCleanArt clean = _heroCleanArt(
      target.local == null ? null : _episodeStillProvider(target.local!),
      _videoBlockMeta(collectionId: collection.id, remoteArt: remoteArt),
    );
    return _HomeHeroData(
      logo: clean.logo,
      cardKey: ValueKey<String>(
        'home_video_continue_collection_${collection.id}',
      ),
      collectionId: collection.id,
      focusId: FushiFocusId('home-video-continue-collection-${collection.id}'),
      title: candidate.title,
      subtitle: _continueCollectionSecondaryText(candidate),
      detailLine: completedCount > 0
          ? t.video_hero_episodes_watched(n: completedCount)
          : null,
      poster: _collectionPosterProvider(collection, members, target),
      image: ({required bool overlay}) =>
          (overlay ? clean.image : null) ??
          (target.local == null
              ? null
              : _episodeStillProvider(target.local!)) ??
          _mediaImageProvider(
            _mediaImagesByCollection[collection.id],
            _heroImageKinds(overlay: overlay),
          ) ??
          _canonicalWorkLandscapeProvider(
            _metadataWorkByCollection[collection.id],
            overlay: overlay,
          ) ??
          _slotCoverProvider(target) ??
          _collectionPosterProvider(collection, members, target),
      progress:
          _slotPositionFraction(target) ?? completedCount / members.length,
      onPlay: () => _openSlot(target, playlistCollectionId: collection.id),
      // 菜单头部与 hero 的竖版海报（[poster]）同源。
      onLongPress: () => _showCollectionContextMenu(
        collection,
        cover: () => _collectionPosterProvider(collection, members, target),
        title: _workTitle(collection),
        onContinue: () =>
            _openSlot(target, playlistCollectionId: collection.id),
        progressLabel: _continueCollectionSecondaryText(candidate),
      ),
      cloud: target.local == null,
      remoteArt: remoteArt,
    );
  }

  /// 主卡剧照里**不带片名**的那张（续播那一集的剧照 → 无字背景图），以及能叠在
  /// 它上面的 logo。两者都没有时 image 为 null，主卡回落原选图链且不叠 logo——
  /// 回落链里的 titleCard / 盘面图 / 带字背景图本身印着片名，再叠 logo 就是两份
  /// （设计稿 #1 / #3）。
  _HeroCleanArt _heroCleanArt(
    ImageProvider? episodeStill,
    FushiSeriesMeta meta,
  ) {
    final ImageProvider? image =
        episodeStill ?? (meta.backdropHasText ? null : meta.backdrop);
    return (image: image, logo: image == null ? null : meta.logo);
  }

  /// 首屏骨架预判主卡用（[_buildLibraryMapsPendingSlivers]）：这一条有任何播放
  /// 痕迹（有位置 / 已打勾 / 有行级播放时刻）。只是「可能有继续观看」的宽判据——
  /// 合集看完一集落到下一集时，目标集自己没进度，但上一集打了勾，同样命中。
  static bool _mayHaveContinueProgress(VideoBookRow book) =>
      !isLiveIptvBook(book) &&
      (book.lastPositionMs > 0 ||
          book.completedAt != null ||
          book.lastPlayedAt != null);

  /// 首屏继续观看卡·远端占位：大图即远端封面；点卡流播。副标题与原远端行卡
  /// 同口径（播放列表「第 N 集 · 共 M 集」，单视频「已看至 时间」）。
  _HomeHeroData _continueRemoteHero(RemoteVideoInfo video) {
    final String safeKey = _safeRemoteKey(video.id);
    final ImageProvider? cover = _remoteCoverProvider(video);
    // 媒体服务器上的电影 / 散集：主卡大图先用服务器的无字背景图并叠 logo
    // （BUG-5924），没有再用封面。
    final _HeroCleanArt clean = _heroCleanArt(
      null,
      _videoBlockMeta(remoteArt: video),
    );
    return _HomeHeroData(
      cardKey: ValueKey<String>('home_video_continue_remote_$safeKey'),
      focusId: FushiFocusId('home-video-continue-remote-$safeKey'),
      title: video.title,
      subtitle: video.isPlaylist
          ? '${t.video_home_continue_episode_number(n: video.currentEpisode.value + 1)}'
                ' · ${t.video_playlist_episodes(count: video.episodes.length)}'
          : t.video_watched_up_to(time: formatVideoPosition(video.positionMs)),
      poster: cover,
      logo: clean.logo,
      image: ({required bool overlay}) =>
          (overlay ? clean.image : null) ?? cover,
      progress: _slotPositionFraction(_VideoSlot(remote: video)),
      onPlay: () => unawaited(_openRemote(video)),
      onLongPress: () => _showRemoteVideoDialog(video),
      cloud: true,
      remoteArt: video,
    );
  }

  /// 最近添加行卡：副行「最近添加」；点击带主合集上下文开播。
  _RowCardSpec _recentlyAddedSpec(VideoBookRow book) {
    final int? cid = _collectionIdByUid[book.bookUid];
    final bool playlist = playlistEpisodeCount(book.playlistJson) > 1;
    final ImageProvider? poster = _bookPosterProvider(book);
    final String title = _metadataWorkByBook[book.bookUid]?.title ?? book.title;
    return _RowCardSpec(
      cardKey: ValueKey<String>('home_video_recent_${book.bookUid}'),
      bookUid: book.bookUid,
      focusId: FushiFocusId('home-video-recent-${book.bookUid}'),
      cover: poster,
      title: title,
      onTap: () => _open(book, playlistCollectionId: cid),
      onLongPress: () => _showVideoMenu(
        book,
        cover: () => _bookPosterProvider(book),
        title: title,
      ),
      tags: _videoBookTagChips(book.bookUid),
      secondaryText: playlist
          ? t.video_home_recent_episode_number(n: book.currentEpisode + 1)
          : t.home_recently_added,
    );
  }

  /// 远端占位的「最近添加」行卡：与本地同形（副行「最近添加」+ 集数），另带 ☁ 表明
  /// 内容还在 host 上；短按走既有远端流播 / 下载分派。
  _RowCardSpec _recentlyAddedRemoteSpec(RemoteVideoInfo video) {
    final String safeKey = _safeRemoteKey(video.id);
    return _RowCardSpec(
      cardKey: ValueKey<String>('home_video_recent_remote_$safeKey'),
      focusId: FushiFocusId('home-video-recent-remote-$safeKey'),
      cover: _remoteCoverProvider(video),
      title: video.title,
      onTap: () => unawaited(_openRemote(video)),
      onLongPress: () => _showRemoteVideoDialog(video),
      tags: _remoteTagChips(video.tags),
      secondaryText: video.isPlaylist
          ? t.video_home_recent_episode_number(
              n: video.currentEpisode.value + 1,
            )
          : t.home_recently_added,
      cloudBadge: true,
      remoteArt: video,
    );
  }

  String _continueSecondaryText(VideoBookRow book, {int? episodeNumber}) {
    final List<String> parts = <String>[
      if (episodeNumber != null)
        t.video_home_continue_episode_number(n: episodeNumber),
    ];
    final int? runtimeMinutes = _runtimeMinutesByBookUid[book.bookUid];
    if (runtimeMinutes != null && runtimeMinutes > 0) {
      final int remainingMs = runtimeMinutes * 60000 - book.lastPositionMs;
      if (remainingMs > 60000) {
        parts.add(
          t.video_home_remaining_minutes(minutes: (remainingMs / 60000).ceil()),
        );
      }
    }
    if (parts.isEmpty && book.lastPositionMs > 0) {
      parts.add(
        t.video_watched_up_to(time: formatVideoPosition(book.lastPositionMs)),
      );
    }
    return parts.join(' · ');
  }

  /// 概览用短日期（跨年补年份）。UI 巡检 PR-4：走 [MaterialLocalizations] 随
  /// locale 本地化（此前手拼 `M-dd`，任何 locale 都是同一种破折号格式）。
  String _formatOverviewDate(DateTime at) {
    final MaterialLocalizations localizations = MaterialLocalizations.of(
      context,
    );
    if (at.year == DateTime.now().year) {
      return localizations.formatShortMonthDay(at);
    }
    return localizations.formatShortDate(at);
  }

  /// 本地视频区的 sliver 列表：空库 / 筛选无结果时是占满剩余空间的提示；否则
  /// **单一网格**（用户拍板 2026-07-22 恢复封面形态：「一进去就是封面，跟小说
  /// 那种一样，一眼认出是哪部」）——合集渲染成与散卡同尺寸的**封面卡**
  /// （[_buildCollectionCoverCard]），与散卡（本地 + 未归属远端占位）合成同一个
  /// [SliverGrid]：合集卡在前（保持排序模式的组间序）、散卡在后。替代旧
  /// 「合集横排行 slivers + 散卡网格」两段式（全宽横排行一屏只装下一两个合集，
  /// 认不出是哪部）。分区序（合集区恒在散卡之上）沿袭去碎片方案 A 拍板。
  List<Widget> _buildLocalVideoSlivers(
    List<VideoBookRow> all,
    List<VideoBookRow> books,
    List<RemoteVideoInfo> remoteVideos,
    ({int columns, double cardWidth}) cardLayout,
  ) {
    // BUG-1839：远端占位卡曾被整体挡在系列外（理由是「没有本机 canonical identity
    // 证据」）。准入门去掉后这条也一起去：系列与「全部视频」的区别是折叠方式，
    // 不是条目资格；远端占位照常按 host 下发的主合集归属折进合集卡。
    final List<RemoteVideoInfo> groupedRemoteVideos = remoteVideos;
    // 空态/筛选空态须把远端占位一并纳入判断：仅本地空但有远端占位时仍要渲染网格。
    if (all.isEmpty && groupedRemoteVideos.isEmpty) {
      return _emptyStateSlivers(_buildEmpty());
    }
    if (books.isEmpty && groupedRemoteVideos.isEmpty) {
      return _emptyStateSlivers(_buildFilteredEmpty());
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // DTO 的归属已在目录加载时原子收养，渲染只读取本地裁决结果。
    final Map<String, int> primaryByEntry = _primaryCollectionByEntry;
    final Map<String, int> memberSortIndex = _memberSortIndex;
    // 折叠 + 组间排序只在输入换掉时重算（[_seriesGroupsMemo]）：组序键读观看
    // 时刻、刮削标题（[_workTitle]）、排序方式与手动序。
    final List<CollectionGroup<_VideoSlot>> groups =
        <CollectionGroup<_VideoSlot>>[
          for (final CollectionGroup<_VideoSlot> group in _seriesGroupsMemo.of(
            <Object?>[
              books,
              groupedRemoteVideos,
              primaryByEntry,
              memberSortIndex,
              _collectionsById,
              _sortMode,
              _manualRanks,
              _watchAtByUid,
              _legacyWatchAtByTitle,
              _scrapeMaps,
            ],
            () {
              final List<CollectionGroup<_VideoSlot>> folded = _groupVideos(
                books,
                groupedRemoteVideos,
                primaryByEntry,
                memberSortIndex,
              );
              // 分组换代才发：集号解析在后台跑，卡片 build 只读结果。
              _prefetchEpisodeNumbers(folded);
              return folded;
            },
          ))
            group,
        ];
    // 合集标签过滤：含【全部】选中标签的合集 id（null = 无选中标签，不过滤）。
    // 合集卡（及其成员）按此显隐；散卡由 filteredVideoBookUidsProvider 另行过滤。
    final Set<int>? collectionFilter = ref
        .watch(filteredCollectionIdsProvider)
        .valueOrNull;
    // BUG-2968：成员自己命中标签的合集也要留（视频打了标签、合集没打），否则该
    // 视频活过成员级过滤、折进合集后又随合集被藏，按标签筛选就找不到它。
    final Set<String>? memberTagged = ref
        .watch(filteredVideoBookUidsProvider)
        .valueOrNull;
    bool collectionVisible(CollectionGroup<_VideoSlot> group) =>
        keepCollectionGroupUnderTagFilter(
          collectionId: group.collection!.id,
          collectionFilter: collectionFilter,
          anyMemberMatched: group.items.any(
            (CollectionOrderingItem<_VideoSlot> it) =>
                memberTagged?.contains(it.payload.local?.bookUid) ?? false,
          ),
        );
    // 块2：记录本帧渲染成封面卡的合集 id（供全选/反选把可见合集纳入整选集）。
    // 被标签过滤隐藏的合集不计入可见集，避免全选勾中隐藏合集。
    _visibleCollectionIds = <int>[
      for (final CollectionGroup<_VideoSlot> g in groups)
        if (g.collection != null && collectionVisible(g)) g.collection!.id,
    ];
    // 合集卡在前（保持排序模式的组间序）、散卡（本地 + 未归属远端占位）在后，
    // 全部并入同一个网格（cell 逐像素同尺寸）。
    final List<CollectionGroup<_VideoSlot>> collectionGroups =
        <CollectionGroup<_VideoSlot>>[];
    final List<_VideoLooseCard> loose = <_VideoLooseCard>[];
    for (final CollectionGroup<_VideoSlot> group in groups) {
      if (group.collection == null) {
        final _VideoSlot slot = group.coverItem.payload;
        loose.add(
          _VideoLooseCard(
            sortKey: _groupSortKey(group),
            entry: _VideoWallEntry(
              build:
                  (
                    VideoCardOrientation orientation,
                    FushiCoverBlockSize? block,
                  ) => _buildVideoSlotCard(
                    slot,
                    orientation: orientation,
                    block: block,
                  ),
            ),
            selectionKey: _videoSlotSelectionKey(slot),
          ),
        );
      } else if (collectionVisible(group)) {
        collectionGroups.add(group);
      }
      // 标签过滤隐藏的合集：整卡连同成员一并跳过（成员随合集隐藏，符合按合集标签显隐语义）。
    }
    loose.sort(
      (_VideoLooseCard a, _VideoLooseCard b) => compareShelfSortKeys(
        a.sortKey,
        b.sortKey,
        _sortMode,
        manualRanks: _manualRanks,
      ),
    );
    // Shift 区间选 / 长按扫选的顺序真值：取排序**之后**的散卡序，与用户屏幕上的
    // 排列逐项一致（排序 / 搜索 / 标签筛选都已作用其上）。顺序一变，控制器自动
    // 清锚点，Shift 不会选中一片没看见的条目。
    _syncVisibleOrder(
      loose: <String>[
        for (final _VideoLooseCard card in loose)
          if (card.selectionKey != null) card.selectionKey!,
      ],
      collections: _visibleCollectionIds,
    );
    // 「手动」排序下合集卡与散卡按用户拖出来的顺序混排；其余排序方式合集在前、
    // 散卡在后。
    final List<({ShelfSortKey sortKey, _VideoWallEntry entry})> units =
        <({ShelfSortKey sortKey, _VideoWallEntry entry})>[
          for (final CollectionGroup<_VideoSlot> group in collectionGroups)
            (
              sortKey: _groupSortKey(group),
              entry: _VideoWallEntry(
                build:
                    (
                      VideoCardOrientation orientation,
                      FushiCoverBlockSize? block,
                    ) => _buildCollectionCoverCard(
                      group,
                      orientation: orientation,
                      block: block,
                    ),
              ),
            ),
          for (final _VideoLooseCard card in loose)
            (sortKey: card.sortKey, entry: card.entry),
        ];
    if (_sortMode == ShelfSortMode.manual) {
      units.sort(
        (
          ({ShelfSortKey sortKey, _VideoWallEntry entry}) a,
          ({ShelfSortKey sortKey, _VideoWallEntry entry}) b,
        ) => compareShelfSortKeys(
          a.sortKey,
          b.sortKey,
          _sortMode,
          manualRanks: _manualRanks,
        ),
      );
    }
    final List<String> unitKeys = <String>[
      for (final ({ShelfSortKey sortKey, _VideoWallEntry entry}) u in units)
        u.sortKey.tieKey,
    ];
    _sortedUnitKeys = unitKeys;
    final List<_VideoWallEntry> cells = <_VideoWallEntry>[
      for (final ({ShelfSortKey sortKey, _VideoWallEntry entry}) u in units)
        u.entry,
    ];
    if (cells.isEmpty) {
      return <Widget>[
        SliverFillRemaining(hasScrollBody: false, child: _buildFilteredEmpty()),
      ];
    }
    if (_reordering) {
      return _buildVideoReorderSlivers(
        unitKeys: unitKeys,
        cells: cells,
        orientation: VideoCardOrientation.portrait,
        childAspectRatio:
            cardLayout.cardWidth /
            (videoCoverHeightForPortraitWidth(cardLayout.cardWidth) +
                _videoCardTextBlock(context)),
        padding: EdgeInsets.all(tokens.spacing.card),
        columns: cardLayout.columns,
      );
    }
    return <Widget>[
      _buildVideoWallSliver(
        cells,
        EdgeInsets.all(tokens.spacing.card),
        cardLayout,
        dragReorderKeys: unitKeys,
      ),
    ];
  }

  /// 首屏映射未就位（[_libraryMapsReady] 为 false）时的骨架，版式按分区走各自的
  /// 真实版面，映射一到整页一次换成真内容、版面不跳：
  /// - 系列 / 全部视频：格子几何直接走真实的墙 / 网格 sliver（同列数、同卡宽、
  ///   同行高）。三行足够盖住一屏，不按库大小造格。
  /// - 首页：没有墙格，真实版面是横滚行（[_buildOverviewSection]）。骨架走同一个
  ///   行版式本体 [_buildHorizontalRowFrame]、同一份外边距与行高。
  ///
  /// 骨架上没有可勾选的卡：可见序在这里如实清空（与空态 / 首页同一纪律）。
  ///
  /// [homeHeroLikely]：首页骨架要不要画主卡位。主卡 = 继续观看的第一项，要等映射
  /// 才算得准；此刻本地列表已到，按「有没有任何播放痕迹」预判（见
  /// [_mayHaveContinueProgress]）。一部都没看过的库（刚导入）真实首页没有主卡，
  /// 骨架若照画主卡位，换真行时整段下跳一个主卡高（BUG-3235「同几何不跳」）。
  List<Widget> _buildLibraryMapsPendingSlivers({
    required ({int columns, double cardWidth}) cardLayout,
    required ({int columns, double cardWidth}) allVideosCardLayout,
    required double availableWidth,
    required bool homeHeroLikely,
  }) {
    _registerNoSelectableCards();
    const Key pendingKey = ValueKey<String>('home_video_library_maps_pending');
    if (widget.section == VideoLibrarySection.home) {
      return <Widget>[
        SliverToBoxAdapter(
          key: pendingKey,
          child: _buildHomeRowsSkeleton(
            availableWidth,
            withHero: homeHeroLikely,
          ),
        ),
      ];
    }
    final bool allVideos = widget.section == VideoLibrarySection.allVideos;
    final ({int columns, double cardWidth}) layout = allVideos
        ? allVideosCardLayout
        : cardLayout;
    final List<_VideoWallEntry> cells = List<_VideoWallEntry>.filled(
      layout.columns * 3,
      const _VideoWallEntry(build: _videoCardSkeleton),
    );
    final EdgeInsets padding = EdgeInsets.all(
      FushiDesignTokens.of(context).spacing.card,
    );
    return <Widget>[
      KeyedSubtree(
        key: pendingKey,
        child: allVideos
            ? _buildAllVideoGridSliver(cells, padding, layout)
            : _buildVideoWallSliver(cells, padding, layout),
      ),
    ];
  }

  /// 首页分区的首屏骨架：与 [_buildOverviewSection] 同外边距、同几何——主卡位
  /// （[FushiContinueSpotlight.placeholderStillSize]）+ 两条竖版 2:3 卡的横滚行
  /// （[videoHomePosterCardWidth]）。标题位是一条文字条，高度由同样式的单行文本
  /// 撑出，与真实行标题逐像素同高。真实版面随数据变（有无主卡 / 面板、0–3 条
  /// 行），骨架取最常见的「主卡 + 两条行」；[withHero] 为 false（库里没有任何播放
  /// 痕迹，真实首页不会有主卡）时不画主卡位，行从顶上开始。[availableWidth] 是
  /// 已扣外边距的内容宽。
  Widget _buildHomeRowsSkeleton(
    double availableWidth, {
    required bool withHero,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double cardWidth = videoHomePosterCardWidth(availableWidth);
    final double coverHeight = videoCoverHeightForPortraitWidth(cardWidth);
    // 盖满一行可视宽再多一张（行是懒加载列表，多出的不构建）。
    final int cardCount =
        ((availableWidth / (cardWidth + tokens.spacing.gap)).ceil() + 1).clamp(
          1,
          64,
        );
    final Widget header = ExcludeSemantics(
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: <Widget>[
          // 单行同样式文本只为撑出与真实标题相同的行高，本身不可见。
          Text(' ', style: tokens.type.sectionLabel),
          SizedBox(width: 96, child: FushiSkeleton.line(height: 12)),
        ],
      ),
    );
    Widget card(int _) => SizedBox(
      width: cardWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: coverHeight, child: const FushiSkeleton()),
          const SizedBox(height: 6),
          FushiSkeleton.line(widthFactor: 0.8),
          const SizedBox(height: 4),
          FushiSkeleton.line(widthFactor: 0.5, height: 10),
        ],
      ),
    );
    // 主卡位与真剧照主卡（[FushiContinueSpotlight]）同一套几何：量的是同一个
    // 可用宽（LayoutBuilder），贴起始侧，骨架换真卡不跳。
    final Widget hero = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        // 封面色块版式：骨架与真主块同位同高（整行一块主块高）。
        if (FushiContinueBlocks.active(context)) {
          return FushiContinueBlocks.placeholder(context, leadingHero: true);
        }
        final Size main = FushiContinueSpotlight.placeholderStillSize(
          c.maxWidth,
        );
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiSkeleton(
            width: main.width,
            height: main.height,
            borderRadius: FushiM3eShape.containerLargeRadius,
          ),
        );
      },
    );
    return FushiSkeletonShimmer(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (withHero)
              KeyedSubtree(
                key: const ValueKey<String>('home_video_hero_skeleton'),
                child: Padding(
                  padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
                  child: hero,
                ),
              ),
            for (int row = 0; row < 2; row++)
              if (FushiContinueBlocks.active(context))
                // 色块版式：与真色块分区同一套几何（标题位 + 一块规整块，与真
                // 首块同位同尺寸）。
                KeyedSubtree(
                  key: ValueKey<String>('home_video_row_skeleton_$row'),
                  child: _blocksSectionFrame(
                    tokens,
                    header: ExcludeSemantics(
                      child: Stack(
                        alignment: AlignmentDirectional.centerStart,
                        children: <Widget>[
                          // 同样式单行文本只撑出与真标题相同的行高，本身不可见。
                          const Opacity(
                            opacity: 0,
                            child: FushiBlockSectionTitle(' '),
                          ),
                          SizedBox(
                            width: 120,
                            child: FushiSkeleton.line(height: 16),
                          ),
                        ],
                      ),
                    ),
                    blocks: FushiCoverBlocks(
                      layout: null,
                      itemCount: 1,
                      staggerEntrance: false,
                      itemBuilder:
                          (BuildContext _, int i, FushiCoverBlockSize size) =>
                              KeyedSubtree(
                                key: ValueKey<String>(
                                  'home_video_row_skeleton_${row}_$i',
                                ),
                                child: _videoCardSkeleton(
                                  VideoCardOrientation.portrait,
                                  size,
                                ),
                              ),
                    ),
                  ),
                )
              else
                KeyedSubtree(
                  key: ValueKey<String>('home_video_row_skeleton_$row'),
                  child: _buildHorizontalRowFrame(
                    header: header,
                    controller: null,
                    cardWidth: cardWidth,
                    itemCount: cardCount,
                    itemBuilder: (int i) => KeyedSubtree(
                      key: ValueKey<String>(
                        'home_video_row_skeleton_${row}_$i',
                      ),
                      child: card(i),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  /// “全部视频”逐条展示原始 VideoBook，不按合集折叠；本地预告/花絮也因此保留。
  List<Widget> _buildAllVideoSlivers(
    List<VideoBookRow> all,
    List<VideoBookRow> books,
    List<RemoteVideoInfo> remoteVideos,
    ({int columns, double cardWidth}) cardLayout,
  ) {
    if (all.isEmpty && remoteVideos.isEmpty) {
      return _emptyStateSlivers(_buildEmpty());
    }
    // BUG-2835 的「映射未到先别拿空映射筛」已上移成所有分区共用的首屏门
    // （[_buildLibraryMapsPendingSlivers]），走到这里映射一定已就位。
    if (books.isEmpty && remoteVideos.isEmpty) {
      return _emptyStateSlivers(
        _buildFilteredEmpty(
          hint: _effectiveSeriesFilter == VideoSeriesFilter.standalone
              ? t.video_filter_series_standalone_empty_hint
              : null,
        ),
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 排序只在输入换掉时重算（[_allVideosOrderMemo]）。
    final List<VideoBookRow> ordered = _allVideosOrderMemo.of(
      <Object?>[
        books,
        _sortMode,
        _manualRanks,
        _watchAtByUid,
        _legacyWatchAtByTitle,
      ],
      () => books.toList()
        ..sort(
          (VideoBookRow a, VideoBookRow b) => compareShelfSortKeys(
            _videoSortKey(a),
            _videoSortKey(b),
            _sortMode,
            manualRanks: _manualRanks,
          ),
        ),
    );
    _sortedUnitKeys = <String>[
      for (final VideoBookRow book in ordered) book.bookUid,
    ];
    // 排序模式：只排本地视频（远端占位恒在本地之后、不参与手动序），列表布局
    // 也临时换成网格来拖。
    if (_reordering) {
      return _buildVideoReorderSlivers(
        unitKeys: _sortedUnitKeys,
        cells: <_VideoWallEntry>[
          for (final VideoBookRow book in ordered)
            _VideoWallEntry(
              build: (_, _) =>
                  _buildCard(book, orientation: VideoCardOrientation.landscape),
            ),
        ],
        orientation: VideoCardOrientation.landscape,
        childAspectRatio:
            cardLayout.cardWidth /
            (cardLayout.cardWidth / kVideoLandscapeCardAspect +
                _videoCardTextBlock(context)),
        padding: EdgeInsets.all(tokens.spacing.card),
        columns: cardLayout.columns,
      );
    }
    _visibleCollectionIds = const <int>[];
    // 本地在前、远端占位在后，与下面列表 / 网格两种布局的渲染序一致。
    _syncVisibleOrder(
      loose: <String>[
        for (final VideoBookRow book in ordered) book.bookUid,
        for (final RemoteVideoInfo video in remoteVideos)
          _remoteVideoSelectionKey(video),
      ],
      collections: const <int>[],
    );
    if (_allVideosLayout == _AllVideosLayout.list) {
      // 本地行与远端行合成一个索引空间、在 itemBuilder 里按 index 现建：此前先 for
      // 全量 eager 建好 rows 再喂 SliverList.builder，「懒构建」形同虚设，几千条目的
      // Jellyfin/Emby 库每帧都把整份列表 build 一遍。
      final int rowCount = ordered.length + remoteVideos.length;
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.all(tokens.spacing.card),
          sliver: SliverList.builder(
            itemCount: rowCount,
            itemBuilder: (BuildContext context, int index) => Padding(
              padding: EdgeInsets.only(
                bottom: index == rowCount - 1 ? 0 : tokens.spacing.gap,
              ),
              child: index < ordered.length
                  ? _buildAllVideoListRow(ordered[index])
                  : _buildAllVideoRemoteListRow(
                      remoteVideos[index - ordered.length],
                    ),
            ),
          ),
        ),
      ];
    }
    return <Widget>[
      _buildAllVideoGridSliver(
        <_VideoWallEntry>[
          for (final VideoBookRow book in ordered)
            _VideoWallEntry(
              build: (_, FushiCoverBlockSize? block) => _buildCard(
                book,
                orientation: VideoCardOrientation.landscape,
                block: block,
              ),
            ),
          for (final RemoteVideoInfo video in remoteVideos)
            _VideoWallEntry(
              build: (_, FushiCoverBlockSize? block) => _buildRemoteVideoCard(
                video,
                orientation: VideoCardOrientation.landscape,
                block: block,
              ),
            ),
        ],
        EdgeInsets.all(tokens.spacing.card),
        cardLayout,
        // 只有本地视频参与手动序（远端占位恒在其后，不可拖排）。
        dragReorderKeys: _sortedUnitKeys,
      ),
    ];
  }

  Widget _buildAllVideoListRow(VideoBookRow book) => MediaNsfwCoverScope(
    target: MediaNsfwTarget.video(book.bookUid),
    child: _buildAllVideoListRowInner(book),
  );

  Widget _buildAllVideoListRowInner(VideoBookRow book) {
    final bool selected =
        _selectionMode && _selectedUids.contains(book.bookUid);
    final SelectionSlot slot = SelectionSlot.loose(book.bookUid);
    // 列表行画的是自身封面 + 原始标题（见下方 [_buildCover] / Text），菜单同源。
    void openMenu() => _showVideoMenu(
      book,
      cover: () => _localCoverProvider(book),
      title: book.title,
      selectable: true,
    );

    final Widget row = FushiCard(
      key: ValueKey<String>('home_video_list_${book.bookUid}'),
      focusId: FushiFocusId('home-video-list-${book.bookUid}'),
      padding: EdgeInsets.zero,
      selected: selected,
      onTap: () =>
          _dispatchCardTap(selectionKey: book.bookUid, open: () => _open(book)),
      onLongPress: _selectionMode ? null : openMenu,
      onSecondaryTap: _selectionMode ? _showBatchMenu : openMenu,
      child: SizedBox(
        height: 96,
        // 2026-10 体验优化：窄屏收小封面槽（[videoListRowCoverWidth]），行高
        // 不变，外层给 BookDragTarget 的 96 高约束照旧成立。
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) => Row(
            children: <Widget>[
              SizedBox(
                width: videoListRowCoverWidth(box.maxWidth),
                // 列表行小缩略图走材质简化档（用户 2026-10-26）：圆角 + 内描边
                // + 轻光泽，不画投影 / 扫光；选中罩随封面圆角裁切。
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ShelfCoverFrame(
                      density: ShelfCoverDensity.compact,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          _buildCover(book, poster: false, landscapeSlot: true),
                          if (selected)
                            const Positioned.fill(
                              child: ShelfSelectedOverlay(),
                            ),
                        ],
                      ),
                    ),
                    if (_selectionMode)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: ShelfSelectionCheck(selected: selected),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _buildCardWatchMeta(
                            book,
                            episodeCount: playlistEpisodeCount(
                              book.playlistJson,
                            ),
                          ) ??
                          rootRegistry.localPathOrEmpty(book.videoPath),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FushiDesignTokens.of(context).type.metadata,
                    ),
                  ],
                ),
              ),
              if (!_selectionMode)
                FushiIconButtonControl(
                  tooltip: t.common_more_actions,
                  onPressed: openMenu,
                  icon: const FushiIcon(Icons.more_horiz),
                ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
    final Widget tagged = _selectionMode
        ? row
        : BookDragTarget(
            bookId: book.bookUid,
            onTagDropped: (BookTagRow tag) =>
                _addTagToVideoBook(book.bookUid, tag),
            child: row,
          );
    // BookDragTarget 内部使用 StackFit.expand；SliverList 的主轴约束是无界的，
    // 必须在完整交互外壳外给出行高，不能只约束最里面的卡片内容。
    return SizedBox(
      height: 96,
      child: CardDropZone<VideoBookRow>(
        meta: book,
        child: MediaCardDraggable(
          mediaRef: MediaRef(kind: MediaKind.video, entryKey: book.bookUid),
          label: book.title,
          enabled: !_selectionMode,
          child: SelectionSlotTarget(slot: slot, child: tagged),
        ),
      ),
    );
  }

  Widget _buildAllVideoRemoteListRow(RemoteVideoInfo video) {
    final String safeKey = _safeRemoteKey(video.id);
    final String selectionKey = _remoteVideoSelectionKey(video);
    final bool selected =
        _selectionMode && _selectedUids.contains(selectionKey);
    return FushiCard(
      key: ValueKey<String>('remote_video_list_$safeKey'),
      focusId: FushiFocusId('home-video-remote-list-$safeKey'),
      padding: EdgeInsets.zero,
      selected: selected,
      // BUG-2458：与本地行同走 [_dispatchCardTap]，多选态点击 = 勾选。
      onTap: () => _dispatchCardTap(
        selectionKey: selectionKey,
        open: () => _openRemote(video),
      ),
      onLongPress: _selectionMode
          ? null
          : () => _showRemoteVideoDialog(video, selectable: true),
      onSecondaryTap: _selectionMode
          ? null
          : () => _showRemoteVideoDialog(video, selectable: true),
      child: SizedBox(
        height: 96,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) => Row(
            children: <Widget>[
              SizedBox(
                width: videoListRowCoverWidth(box.maxWidth),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ShelfCoverFrame(
                      density: ShelfCoverDensity.compact,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          _buildRemoteVideoCover(
                            video,
                            poster: false,
                            landscapeSlot: true,
                          ),
                          if (selected)
                            const Positioned.fill(
                              child: ShelfSelectedOverlay(),
                            ),
                        ],
                      ),
                    ),
                    if (_selectionMode)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: ShelfSelectionCheck(selected: selected),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    // 2026-10 体验优化：副标题此前恒为「信息」二字，没有任何
                    // 信息量；改成真实的时长 / 大小，两者都缺就不占行。
                    if (_remoteVideoListMeta(video) case final String meta)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: FushiDesignTokens.of(context).type.metadata,
                        ),
                      ),
                  ],
                ),
              ),
              _remoteVideoCloudBadge(safeKey),
              // 与本地行同形：可见的「更多」入口，触屏不必靠长按发现操作面板。
              if (!_selectionMode)
                FushiIconButtonControl(
                  key: ValueKey<String>('remote_video_list_more_$safeKey'),
                  tooltip: t.common_more_actions,
                  onPressed: () =>
                      _showRemoteVideoDialog(video, selectable: true),
                  icon: const FushiIcon(Icons.more_horiz),
                ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  /// 远端列表行副标题：时长（分钟）· 大小；都没有返回 null。
  String? _remoteVideoListMeta(RemoteVideoInfo video) {
    final int? durationMs = video.durationMs;
    final int? sizeBytes = video.sizeBytes;
    final List<String> parts = <String>[
      if (durationMs != null && durationMs >= 60000)
        t.video_runtime_minutes(n: (durationMs / 60000).round()),
      if (sizeBytes != null && sizeBytes > 0) formatRemoteVideoSize(sizeBytes),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  ShelfSortKey _videoSortKey(VideoBookRow book) => ShelfSortKey(
    recentScore:
        (_watchAtByUid[book.bookUid] ?? _legacyWatchAtByTitle[book.title])
            ?.millisecondsSinceEpoch ??
        book.importedAt ??
        0,
    title: book.title,
    importedAt: book.importedAt ?? 0,
    tieKey: book.bookUid,
  );

  /// 散卡分派：本地卡 [_buildCard] / 远端占位卡 [_buildRemoteVideoCard]（任务10 union）。
  Widget _buildVideoSlotCard(
    _VideoSlot slot, {
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    FushiCoverBlockSize? block,
  }) {
    final VideoBookRow? local = slot.local;
    if (local != null) {
      return _buildCard(
        local,
        orientation: orientation,
        block: block,
        coverOverride: widget.section == VideoLibrarySection.series
            ? () => _canonicalBookPosterProvider(local.bookUid)
            : null,
        onTapOverride: widget.section == VideoLibrarySection.series
            ? () => _openBookWorkDetail(local)
            : null,
      );
    }
    final RemoteVideoInfo remote = slot.remote!;
    // 远端独立作品与本地同口径：「剧集」库页点开先进资料页（BUG-3613）。资料只有
    // 能按需取单部作品的来源（互联 host）才有；其余远端源照旧直接开播。
    final RemoteVideoClient? client = _liveClientOf(remote.id);
    return _buildRemoteVideoCard(
      remote,
      orientation: orientation,
      block: block,
      openOverride:
          widget.section == VideoLibrarySection.series &&
              client is RemoteVideoWorkMetadataFetch
          ? () => _openRemoteWorkDetail(
              remote,
              client as RemoteVideoWorkMetadataFetch,
            )
          : null,
    );
  }

  /// 远端独立作品的资料页（BUG-3613）；主按钮沿用远端流播 [_openRemote]。
  void _openRemoteWorkDetail(
    RemoteVideoInfo video,
    RemoteVideoWorkMetadataFetch metadata,
  ) {
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => RemoteVideoWorkDetailPage(
          info: video,
          metadata: metadata,
          fallbackCover: _remoteCoverProvider(video),
          onPlay: () => unawaited(_openRemote(video)),
        ),
      ),
    );
  }

  /// 本地卡朝向探测/渲染共用封面 provider（缺失/悬空路径 = null → 占位 + 恒竖卡）。
  ImageProvider? _localCoverProvider(VideoBookRow book) =>
      _localFileCover(rootRegistry.tryResolveNullable(book.coverPath));

  /// 远端占位卡封面 provider（本地缓存文件 → 钉扎客户端 URL；两者皆无 = null）。
  /// 渲染（[_buildRemoteVideoCover]）与其它取封面的地方都从这里拿：同一个 provider
  /// 键 = [ImageCache] 里同一份解码，不会一张封面裸键/缩放键各存一份。
  ///
  /// 两条分支都套 [kLocalCoverDecodePixelWidth] 解码上限（BUG-959 口径）：Jellyfin/
  /// Emby 下发的是原尺寸海报（常 1000×1500 以上），此前裸 [RemoteCoverImage]
  /// 整帧解码进 [ImageCache]，几十张就撑爆 100MB 上限、滚动时 LRU 反复淘汰重解码，
  /// 大库「系列 / 全部视频」页因此持续卡顿；本地封面早就恒过 720 宽缩放，远端没理由
  /// 例外。`allowUpscaling: false`：小图原样解码，不放大不裁切。
  ImageProvider? _remoteCoverProvider(RemoteVideoInfo video) {
    final bool? coverFileExists = _remoteCoverExists.lookupOptional(
      video.coverPath,
    );
    if (coverFileExists == null) return kPendingCoverImage;
    if (coverFileExists) return resizedFileImage(File(video.coverPath!));
    final String? coverUrl = video.coverUrl;
    final RemoteCoverFetcher? fetcher = remoteCoverFetcherFor(
      _liveClientOf(video.id),
    );
    if (coverUrl != null && coverUrl.isNotEmpty && fetcher != null) {
      return ResizeImage(
        RemoteCoverImage(coverUrl, fetcher, cacheKey: video.id),
        width: kLocalCoverDecodePixelWidth,
        allowUpscaling: false,
      );
    }
    return null;
  }

  /// 媒体服务器单集所属剧的海报（[RemoteVideoInfo.seriesCoverUrl]）。系列 / 合集
  /// 卡用它代替首集截图；没有（或没有可用的封面抓取器）返回 null。
  ImageProvider? _remoteSeriesCoverProvider(RemoteVideoInfo video) {
    final String? url = video.seriesCoverUrl;
    final RemoteCoverFetcher? fetcher = remoteCoverFetcherFor(
      _liveClientOf(video.id),
    );
    if (url == null || url.isEmpty || fetcher == null) return null;
    return ResizeImage(
      // 缓存键只取不含令牌的路径（/Items/<剧 id>/Images/Primary），同一部剧
      // 的所有单集共用一份磁盘缓存。
      RemoteCoverImage(url, fetcher, cacheKey: Uri.parse(url).path),
      width: kLocalCoverDecodePixelWidth,
      allowUpscaling: false,
    );
  }

  /// 成员里第一个带剧海报的远端集的剧海报（剧海报优先于任何单集截图）。
  ImageProvider? _membersRemoteSeriesCoverProvider(List<_VideoSlot> members) {
    for (final _VideoSlot m in members) {
      final RemoteVideoInfo? remote = m.remote;
      if (remote == null) continue;
      final ImageProvider? poster = _remoteSeriesCoverProvider(remote);
      if (poster != null) return poster;
    }
    return null;
  }

  /// 每个来源最近一次已完成合集收养的远端清单（来源身份 → 清单对象身份，见
  /// [_listRemoteSource]）。
  final Map<String, List<RemoteVideoInfo>> _adoptedRemoteVideos =
      <String, List<RemoteVideoInfo>>{};

  /// 过滤后视频（本地 + 远端占位 union）→ 合集折叠 + 按当前排序方式排 group。
  List<CollectionGroup<_VideoSlot>> _groupVideos(
    List<VideoBookRow> books,
    List<RemoteVideoInfo> remoteVideos,
    Map<String, int> primaryByEntry,
    Map<String, int> memberSortIndex,
  ) {
    final List<CollectionGroup<_VideoSlot>> groups = _foldVideoUnits(
      books,
      remoteVideos,
      primaryByEntry,
      memberSortIndex,
    );
    groups.sort(
      (CollectionGroup<_VideoSlot> a, CollectionGroup<_VideoSlot> b) =>
          compareShelfSortKeys(
            _groupSortKey(a),
            _groupSortKey(b),
            _sortMode,
            manualRanks: _manualRanks,
          ),
    );
    return groups;
  }

  /// 视频显示单元折叠：本地视频 + 远端占位 → [groupByCollections] 的合集组与散卡组
  /// （未排序）。系列墙吃筛选后的输入，「管理合集」页的成员数
  /// （[_collectionDisplayCounts]）吃未筛选的全量输入，两处同一份折叠规则
  /// （BUG-4277）。远端占位用 `-1-index` 编码 importedAt（全为负，稳定排在本地条目
  /// 之后、组内保持目录序）。
  List<CollectionGroup<_VideoSlot>> _foldVideoUnits(
    List<VideoBookRow> books,
    List<RemoteVideoInfo> remoteVideos,
    Map<String, int> primaryByEntry,
    Map<String, int> memberSortIndex,
  ) {
    final List<CollectionOrderingItem<_VideoSlot>> items =
        <CollectionOrderingItem<_VideoSlot>>[
          for (final VideoBookRow book in books)
            CollectionOrderingItem<_VideoSlot>(
              mediaType: MediaKind.video,
              entryKey: book.bookUid,
              importedAt: book.importedAt ?? 0,
              payload: _VideoSlot(local: book),
            ),
        ];
    for (int i = 0; i < remoteVideos.length; i++) {
      final RemoteVideoInfo video = remoteVideos[i];
      items.add(
        CollectionOrderingItem<_VideoSlot>(
          mediaType: MediaKind.video,
          entryKey: video.id,
          // host 下发了真入库戳就按它排（与本地条目同一把尺子，「最近添加」排序才
          // 跨端一致）；旧 host 不带 → 回落到递减负值，保持既有确定性尾部序。
          importedAt: video.importedAt ?? (-1 - i),
          payload: _VideoSlot(remote: video),
        ),
      );
    }
    return groupByCollections<_VideoSlot>(
      items: items,
      primaryCollectionIdByEntry: primaryByEntry,
      collectionsById: _collectionsById,
      memberSortIndex: memberSortIndex,
    );
  }

  /// 组级排序键：散卡取条目自身；合集行取成员聚合（recent/imported 取成员 max、
  /// title 取合集名）。本地 recentScore = watch-stats 最近观看毫秒（v39 uid 键控，遗留
  /// NULL-uid 行按 title 回退），无观看记录退 importedAt；远端占位 recentScore = 远端进度
  /// 时间戳（无则退目录序编码 it.importedAt），稳定排在本地条目之后。
  ShelfSortKey _groupSortKey(CollectionGroup<_VideoSlot> group) {
    int recentOf(CollectionOrderingItem<_VideoSlot> it) {
      final VideoBookRow? local = it.payload.local;
      if (local != null) {
        return (_watchAtByUid[local.bookUid] ??
                    _legacyWatchAtByTitle[local.title])
                ?.millisecondsSinceEpoch ??
            it.importedAt;
      }
      final RemoteVideoInfo remote = it.payload.remote!;
      return remote.positionUpdatedAtMs > 0
          ? remote.positionUpdatedAtMs
          : it.importedAt;
    }

    String titleOf(_VideoSlot s) => s.local?.title ?? s.remote!.title;
    String tieOf(_VideoSlot s) =>
        s.local != null ? s.local!.bookUid : 'remote:${s.remote!.id}';
    final MediaCollectionRow? collection = group.collection;
    if (collection == null) {
      final CollectionOrderingItem<_VideoSlot> it = group.coverItem;
      return ShelfSortKey(
        recentScore: recentOf(it),
        title: titleOf(it.payload),
        importedAt: it.importedAt,
        tieKey: tieOf(it.payload),
      );
    }
    int recent = 0;
    int imported = 0;
    for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
      final int rs = recentOf(it);
      if (rs > recent) recent = rs;
      if (it.importedAt > imported) imported = it.importedAt;
    }
    return ShelfSortKey(
      recentScore: recent,
      title: _workTitle(collection),
      importedAt: imported,
      tieKey: _collectionUnitKey(collection),
    );
  }

  /// 媒体服务器剧名临时分组在手动序里的键（自然键，BUG-5601）。
  static String _seriesUnitKey(String collectionType, String name) =>
      's:$collectionType:$name';

  /// 本会话物化过的剧：手动序里它按自然键记的名次换到真合集的 `c<id>` 名下，并写回
  /// 偏好（BUG-5601）。只靠 [_collectionUnitKey] 拿真合集的**当前**名去查 `s:` 键，
  /// 经改名物化（改名本身就是物化入口）后名字对不上，拖出来的位置就丢了。真合集已有
  /// 自己的名次时以它为准，`s:` 键直接撤掉。
  void _rehomeMaterializedSeriesRanks() {
    final Map<String, int> ranks = _manualRanks;
    if (ranks.isEmpty) return;
    final Map<String, String> rehome = <String, String>{
      for (final ({String name, String collectionType, int realId}) s
          in VirtualCollectionRegistry.instance.materializedSeries)
        _seriesUnitKey(s.collectionType, s.name): 'c${s.realId}',
    };
    if (rehome.isEmpty) return;
    bool changed = false;
    final List<String> order = <String>[];
    for (final String key in ranks.keys) {
      final String? target = rehome[key];
      if (target == null) {
        order.add(key);
        continue;
      }
      changed = true;
      if (!ranks.containsKey(target)) order.add(target);
    }
    if (!changed) return;
    unawaited(
      appModelNoUpdate.prefsRepo.setLibraryManualOrder(
        _manualOrderLibrary,
        encodeShelfManualOrder(order),
      ),
    );
  }

  /// 合集单元在手动序里的键。真合集 `c<id>`；媒体服务器剧名临时分组（虚拟行，负 id，
  /// BUG-5601）的 id 只在本次会话里稳定，改按自然键记 `s:<类型>:<名>`——物化后的真合集
  /// 没有自己的名次时沿用它，拖过的位置不因物化丢失。
  String _collectionUnitKey(MediaCollectionRow collection) {
    final String seriesKey = _seriesUnitKey(
      collection.collectionType,
      collection.name,
    );
    if (isVirtualCollection(collection)) return seriesKey;
    final String idKey = 'c${collection.id}';
    if (!_manualRanks.containsKey(idKey) &&
        _manualRanks.containsKey(seriesKey)) {
      return seriesKey;
    }
    return idKey;
  }

  /// 合集封面卡（用户拍板 2026-07-22 恢复封面形态：「文字合集替换成一个封面」）。
  /// 几何与散卡逐像素同规格（unifiedShelfCardLayout 卡宽 × [_videoCardExtent]
  /// cell 高：2:3 竖版海报封面 + 标题 footer + 进度行），并入主网格。
  ///
  /// 原横排行的能力全数搬进整卡（Never break userspace）：
  /// - 点击 = 进合集详情页（原「查看全部」，点某集从详情页进播放器带连播上下文）；
  /// - focusId 沿用 `home-video-collection-<id>`（手柄/键盘映射不变）；
  /// - 多选态整卡勾选 = 选中整个合集（[_selectedCollectionIds]）；
  /// - 拖标签到卡 = 给合集打标签（[BookDragTarget]，与散卡书级拖放一致）；
  /// - 计数含远端占位成员（与详情所见同源，BUG-790 口径）；含远端占位时副行前导 ☁。
  ///
  /// 折叠偏好（`collapsed_collection_ids`）视频侧退役：封面卡无成员行可折叠；
  /// 书架横排行照旧读写该偏好，pref 本身不动。
  Widget _buildCollectionCoverCard(
    CollectionGroup<_VideoSlot> group, {
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    FushiCoverBlockSize? block,
  }) => WorkKindsBadgeOverlay.collection(
    database: ref.read(appProvider).database,
    collectionId: group.collection!.id,
    enabled: !_selectionMode && !_reordering,
    onPressed: _showWorkLinks,
    child: MediaNsfwCoverScope(
      target: MediaNsfwTarget.collection(group.collection!.id),
      child: _buildCollectionCoverCardInner(
        group,
        orientation: orientation,
        block: block,
      ),
    ),
  );

  /// 卡片「另有：小说 · 漫画」作品角标点开的「同一作品」弹窗（AI 库管家 spec §4.3）。
  void _showWorkLinks(MediaLinkEndpoint self) {
    unawaited(
      showMediaLinksDialog(
        remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
        context: context,
        database: ref.read(appProvider).database,
        self: self,
        onOpen: (MediaLinkEntry e) =>
            openMediaLinkEntry(context: context, ref: ref, entry: e),
        searchActionFor: (MediaLinkKind k) =>
            mediaLinkSearchAction(context: context, ref: ref, kind: k),
        onInfer: mediaLinkInferCallback(ref: ref, self: self),
      ),
    );
  }

  Widget _buildCollectionCoverCardInner(
    CollectionGroup<_VideoSlot> group, {
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    FushiCoverBlockSize? block,
  }) {
    final MediaCollectionRow collection = group.collection!;
    final List<_VideoTagChip> tags = _collectionTagChips(collection.id);
    final int memberCount = group.items.length;
    final bool hasRemoteMember = group.items.any(
      (CollectionOrderingItem<_VideoSlot> it) => it.payload.remote != null,
    );
    // 远端成员整体下载态（各集任务键 = 远端 id，聚合见 aggregateFor）：合集卡在
    // 副行画进度 / 失败，与散卡远端占位卡同一出口。此前合集下载只有详情页菜单
    // 一个入口、没有任何进度出口，用户点完「下载远端集」什么都看不到。
    final _CardDownloadMeta? download = hasRemoteMember
        ? _collectionDownloadMeta(collection.id, <String>[
            for (final CollectionOrderingItem<_VideoSlot> it in group.items)
              if (it.payload.remote case final RemoteVideoInfo remote)
                remote.id,
          ])
        : null;
    final ({String label, int completed, int total, bool started, int index})
    progress = _collectionProgress(group);
    final bool selected =
        _selectionMode && _selectedCollectionIds.contains(collection.id);
    final bool landscape = orientation == VideoCardOrientation.landscape;
    // 副行一份数据，网格卡与色块卡共用。
    final Key metaKey =
        download?.key ??
        (hasRemoteMember
            ? ValueKey<String>('home_video_collection_cloud_${collection.id}')
            : ValueKey<String>('home_video_collection_meta_${collection.id}'));
    final String subtitle = download?.label ?? progress.label;
    final IconData? leadingIcon = download != null
        ? (download.failed ? Icons.error_outline : Icons.download_outlined)
        : (hasRemoteMember ? FushiIcons.cloud : null);
    final ShelfMetaTone tone = download?.failed ?? false
        ? ShelfMetaTone.error
        : ShelfMetaTone.normal;
    final double? metaProgress =
        download?.progress ??
        (progress.started || progress.completed > 0
            ? progress.completed / memberCount
            : null);
    final bool metaCompleted =
        download == null && progress.completed >= progress.total;
    final Widget? discBadge = _discFormatBadge(
      badgeKey: ValueKey<String>(
        'home_video_collection_disc_badge_${collection.id}',
      ),
      memberPaths: <String>[
        for (final CollectionOrderingItem<_VideoSlot> it in group.items)
          if (it.payload.local case final VideoBookRow local)
            rootRegistry.localPathOrEmpty(local.videoPath),
      ],
    );
    // 菜单头部与本卡同源：封面走 [_buildCollectionCover] 的同一条取图链，标题同副行。
    void openMenu() {
      final _VideoSlot target = group.items[progress.index].payload;
      unawaited(
        _showCollectionContextMenu(
          collection,
          cover: () => _collectionCoverSource(group)?.image,
          title: _workTitle(collection),
          onContinue: () =>
              _openSlot(target, playlistCollectionId: collection.id),
          progressLabel: progress.label,
        ),
      );
    }

    final FushiCard card = shelfCoverCard(
      key: ValueKey<String>('home_video_collection_card_${collection.id}'),
      focusId: FushiFocusId('home-video-collection-${collection.id}'),
      padding: EdgeInsets.zero,
      // 多选态整卡点击 = 整选合集；平时点击 = 进详情（原「查看全部」）。
      onTap: () {
        if (_selectionMode) {
          _toggleCollectionSelection(collection.id);
          return;
        }
        // 桌面 Ctrl/⌘（macOS）/ Shift + 点击 = 直接进多选并整选该合集。
        if (selectionEntryModifierPressed(context)) {
          _enterSelectionWith(SelectionSlot.collection(collection.id));
          return;
        }
        _openCollectionDetail(collection);
      },
      // 未进入选择态时，触屏与桌面长按都保留合集上下文菜单；只有显式进入选择态
      // 后才禁用菜单，让整卡点击/扫选负责勾选。
      onLongPress: _selectionMode ? null : openMenu,
      onSecondaryTap: _selectionMode ? _showBatchMenu : openMenu,
      child: block != null
          ? _videoCoverBlock(
              size: block,
              orientation: orientation,
              title: _workTitle(collection),
              // 合集 = 最前那张 + 后面的成员叠层（色块里画在主封面左后方）。
              covers: <Widget>[
                _buildCollectionCover(group, landscapeSlot: landscape),
                // 后两层只从主封面背后露出一条边：成员截帧（16:9）直接裁满 2:3，
                // 不走「模糊垫底 + 一条小图」。
                if (!landscape)
                  ..._collectionStackCovers(
                    group,
                    landscapeSlot: false,
                    cropMismatch: true,
                  ),
              ],
              tintImage: _collectionCoverSource(group)?.image,
              memberArt: landscape
                  ? null
                  : _collectionStackProviders(group).firstOrNull,
              selectionMode: _selectionMode,
              selected: selected,
              metaKey: metaKey,
              subtitle: subtitle,
              leadingIcon: leadingIcon,
              tone: tone,
              progress: metaProgress,
              completed: metaCompleted,
              tags: tags,
              discBadge: discBadge,
              poster: _videoBlockMeta(
                collectionId: collection.id,
                remoteArt: _remoteArtSourceOf(
                  group.items.map(
                    (CollectionOrderingItem<_VideoSlot> it) => it.payload,
                  ),
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AspectRatio(
                  // TODO-2486 朝向自适应：竖版 2:3 海报 / 横版 16:9（封面朝向由墙格
                  // CoverOrientationBuilder 探测注入），与散卡同分流。
                  aspectRatio: landscape ? 16 / 9 : 2 / 3,
                  // 合集 = 碟盒式叠层（材质下最近两个成员的封面往右上错开，悬停
                  // 散开）；封面上只留多选勾选圈 / 选中罩——集数 / 云 / 下载 /
                  // 标签进副行。
                  child: ShelfCoverFrame(
                    stackedBehind: _buildCollectionCover(
                      group,
                      landscapeSlot: landscape,
                    ),
                    stackedCovers: _collectionStackCovers(
                      group,
                      landscapeSlot: landscape,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        _buildCollectionCover(group, landscapeSlot: landscape),
                        if (_selectionMode)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: ShelfSelectionCheck(selected: selected),
                          ),
                        if (selected)
                          const Positioned.fill(child: ShelfSelectedOverlay()),
                      ],
                    ),
                  ),
                ),
                // 副行：「继续看 第n集 · N 集」/「已看完 x/N」；含远端成员时前导 ☁，
                // 成员在下载 / 刚失败时换成下载态（下载本身蕴含「有远端成员」）。
                Expanded(
                  child: _videoCardMeta(
                    key: metaKey,
                    title: _workTitle(collection),
                    subtitle: subtitle,
                    leadingIcon: leadingIcon,
                    tone: tone,
                    progress: metaProgress,
                    completed: metaCompleted,
                    tags: tags,
                    discBadge: discBadge,
                  ),
                ),
              ],
            ),
    );
    // BUG-2002 悬停抬升：与散卡 [_buildCard] 同壳同纪律（多选态关掉；嵌套顺序
    // 同散卡：lift 在内、拖放目标在外）。
    final Widget liftedCard = FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => card,
    );
    // 长按扫选身份标记：合集区自成一段区间，扫选可在合集之间连选。
    final SelectionSlot slot = SelectionSlot.collection(collection.id);
    // 选择态下禁用标签拖放命中（与散卡一致：避免选卡时误触拖标签）。
    if (_selectionMode) {
      return SelectionSlotTarget(slot: slot, child: liftedCard);
    }
    // 视频合集是封面卡（不是 CollectionShelfRow 行头——`unified_collections_
    // architecture_guard_test` 明令禁止视频页回退用行式布局），故接收端直接包在
    // 卡上：拖视频卡落到合集封面 = 加入该合集。
    return SelectionSlotTarget(
      slot: slot,
      child: CollectionDropTarget(
        onMediaDropped: (MediaRef mediaRef) =>
            _addMediaToCollection(collection.id, mediaRef),
        child: BookDragTarget(
          bookId: 'collection:${collection.id}',
          onTagDropped: (BookTagRow tag) =>
              _addTagToVideoCollection(collection.id, tag),
          child: liftedCard,
        ),
      ),
    );
  }

  /// 合集卡封面：**合集自有封面**（`MediaCollections.coverPath`，schema v61）优先 →
  /// 首个有本地封面的成员 → 首个远端成员封面（互联/云 fetch 路径）→ 无封面占位
  /// （与散卡同款 surfaceContainer + movie 图标）。成员段组内序优先，故默认就是
  /// [CollectionGroup.coverItem]（首成员）的封面，成员缺封面时向后借。
  ///
  /// 自有封面列 NULL（老库全部合集、从没换过封面的合集）→ 直接落到成员借用链，
  /// 与 v61 之前逐像素相同（Never break userspace）。文件不存在也回落，不出破图：
  /// overwrite 模式备份恢复会把源机的绝对路径原样带过来（备份不打包 `video_covers/`），
  /// 那种悬空路径必须表现得像「没设过封面」。
  Widget _buildCollectionCover(
    CollectionGroup<_VideoSlot> group, {
    bool landscapeSlot = false,
  }) {
    final _CollectionCoverSource? source = _collectionCoverSource(group);
    if (source == null) return ShelfCoverPlaceholder(icon: FushiIcons.video);
    final RemoteVideoInfo? remoteMember = source.remoteMember;
    if (remoteMember != null) {
      return _buildRemoteVideoCover(
        remoteMember,
        poster: true,
        landscapeSlot: landscapeSlot,
      );
    }
    // 朝向自适应槽位：不合槽封面由 [PortraitCoverImage] 用「模糊同图垫底 +
    // contain 前景」填充；本地封面解码上限与旧 cacheWidth 同源（resizedFileImage
    // 默认 720）。
    final Widget cover = PortraitCoverImage(
      image: source.image,
      landscapeSlot: landscapeSlot,
      errorBuilder: (BuildContext _) =>
          ShelfCoverPlaceholder(icon: source.errorIcon),
    );
    // 借的是某一集的封面：合集卡壳只按合集判定，没标的合集会把被标的那一集原样
    // 露出来（拍板台 w04vrhUAaX），这里按那一集自己再判一次。
    final String? memberUid = source.localMemberUid;
    if (memberUid == null) return cover;
    return MediaNsfwCover(
      target: MediaNsfwTarget.video(memberUid),
      child: cover,
    );
  }

  /// 合集封面卡的取图链（[_buildCollectionCover] 画它、合集菜单头部也取它，两处
  /// 同源，见 BUG-4201）：合集自有封面 → 刮削作品海报 → 媒体服务器剧海报（优先于
  /// 任何单集截图）→ 首个有本地封面的成员 → 首个有封面的远端成员。某一级还在探测
  /// 时停在 [kPendingCoverImage]。都没有为 null。
  _CollectionCoverSource? _collectionCoverSource(
    CollectionGroup<_VideoSlot> group,
  ) {
    final ImageProvider? own = _collectionOwnCover(group.collection);
    if (own != null) {
      return (
        image: own,
        errorIcon: FushiIcons.video,
        remoteMember: null,
        localMemberUid: null,
      );
    }
    final int? collectionId = group.collection?.id;
    if (collectionId != null) {
      final ImageProvider? canonical = _canonicalCollectionPosterProvider(
        collectionId,
      );
      if (canonical != null) {
        return (
          image: canonical,
          errorIcon: FushiIcons.video,
          remoteMember: null,
          localMemberUid: null,
        );
      }
    }
    for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
      final RemoteVideoInfo? remote = it.payload.remote;
      if (remote == null) continue;
      final ImageProvider? poster = _remoteSeriesCoverProvider(remote);
      if (poster != null) {
        return (
          image: poster,
          errorIcon: Icons.movie_outlined,
          remoteMember: null,
          localMemberUid: null,
        );
      }
    }
    for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
      final VideoBookRow? local = it.payload.local;
      if (local == null) continue;
      final ImageProvider? cover = _localFileCover(
        rootRegistry.tryResolveNullable(local.coverPath),
      );
      if (cover != null) {
        return (
          image: cover,
          errorIcon: FushiIcons.video,
          remoteMember: null,
          localMemberUid: local.bookUid,
        );
      }
    }
    for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
      final RemoteVideoInfo? remote = it.payload.remote;
      if (remote == null) continue;
      // 「有没有可用封面」与渲染用同一条判据（[_remoteCoverProvider]：记忆化的
      // 文件存在性 → 钉扎 URL），不在这里再裸 existsSync 一遍。
      final ImageProvider? cover = _remoteCoverProvider(remote);
      if (cover != null) {
        return (
          image: cover,
          errorIcon: FushiIcons.video,
          remoteMember: remote,
          localMemberUid: null,
        );
      }
    }
    return null;
  }

  /// 合集卡进度行：有观看痕迹且未整套看完 → 「继续看 第n集」；否则 →
  /// 「已看完 x/N」。[index] = 「继续」的目标集（合集菜单的「继续播放」与卡片副行
  /// 同一份；没有观看痕迹时是第一集）。
  ///
  /// BUG-1740：选集与时钟必须与详情页 hero **同一实现**——同走
  /// [continueMemberIndex]，锚点时刻同走 [_slotWatchedAtMs]（= BUG-1731 的
  /// max(本机统计, 行级 lastPlayedAt) 口径）。此前这里自绕一套
  /// `latestPlayedSeriesIndex` + 只读本机统计时钟：互联对端回灌的进度只写行级
  /// `lastPlayedAt`，外侧锚点便钉在本机最后播的那集，出现「卡片外『继续看
  /// 第8集』、进详情页变『第9集』」的两套答案。
  ({String label, int completed, int total, bool started, int index})
  _collectionProgress(CollectionGroup<_VideoSlot> group) {
    final int total = group.items.length;
    int completed = 0;
    final List<CollectionMemberProgress> progresses =
        <CollectionMemberProgress>[];
    for (final CollectionOrderingItem<_VideoSlot> item in group.items) {
      final _VideoSlot slot = item.payload;
      // 完成态与详情页 [CollectionEpisodeSlot.completed] 同口径：远端成员认
      // host 下发的 completedAt，不再只数本地行。
      final bool isCompleted = slot.local != null
          ? slot.local!.completedAt != null
          : slot.remote!.completedAt != null;
      final CollectionMemberProgress progress = CollectionMemberProgress(
        positionMs: slot.local?.lastPositionMs ?? slot.remote?.positionMs ?? 0,
        completed: isCompleted,
        lastPlayedAt: _slotWatchedAtMs(slot),
        durationMs: slot.local != null
            ? slot.local!.durationMs
            : slot.remote?.durationMs,
      );
      // 与详情页「已看完 x/N」同口径：手动标记或进度到片尾区（BUG-3491）。
      if (progress.countsAsWatched) completed++;
      progresses.add(progress);
    }
    final bool anyTrace = progresses.any(
      (CollectionMemberProgress p) =>
          p.completed || (p.positionMs ?? 0) > 0 || (p.lastPlayedAt ?? 0) > 0,
    );
    final int index = progresses.isEmpty ? 0 : continueMemberIndex(progresses);
    // BUG-4921：N 是续播那集的真实集号（与详情页集卡序号同一判据
    // [collectionMemberEpisodeNumber]），不是顺位号。整批解析在后台 isolate 做
    // （BUG-5253 余项，[_prefetchEpisodeNumbers]）；这份成员名单还没解析完时先
    // 写「已看完 x/N」，不拿顺位号冒充集号。
    final List<int?>? episodeNumbers = anyTrace && completed < total
        ? _episodeNumbers.lookup(
            group.collection!.id,
            _collectionEpisodeNames(group),
          )
        : null;
    if (episodeNumbers != null) {
      final int episodeNumber = episodeNumbers[index] ?? index + 1;
      return (
        label:
            '${t.collection_continue_progress(n: episodeNumber)}'
            ' · ${t.video_playlist_episodes(count: total)}',
        completed: completed,
        total: total,
        started: true,
        index: index,
      );
    }
    return (
      label: t.collection_watched_progress(done: completed, total: total),
      completed: completed,
      total: total,
      started: anyTrace,
      index: anyTrace ? index : 0,
    );
  }

  /// 合集成员的集号解析输入（与 [CollectionEpisodeSlot.filename] 同源：本地是视频
  /// 路径，远端是 [RemoteVideoInfo.parseName]），按成员顺序。
  static List<String> _collectionEpisodeNames(
    CollectionGroup<_VideoSlot> group,
  ) => <String>[
    for (final CollectionOrderingItem<_VideoSlot> item in group.items)
      rootRegistry.tryResolveNullable(item.payload.local?.videoPath) ??
          item.payload.remote!.parseName,
  ];

  /// 合集分组换代时把各合集的成员名单整批发往后台解析集号（名单没变的跳过）。
  void _prefetchEpisodeNumbers(List<CollectionGroup<_VideoSlot>> groups) {
    _episodeNumbers.prefetch(<int, List<String>>{
      for (final CollectionGroup<_VideoSlot> group in groups)
        if (group.collection case final MediaCollectionRow collection)
          collection.id: _collectionEpisodeNames(group),
    });
  }

  /// 合集叠层后几层的封面（近 → 远，最多两张）：按合集内顺序取成员自己的封面
  /// （本地截帧 / 远端封面），去重；前层若本就借了首个成员的封面就跳过它。
  /// 凑不够两张时用前层封面补齐，合集卡恒为叠层形态。
  List<Widget> _collectionStackCovers(
    CollectionGroup<_VideoSlot> group, {
    bool landscapeSlot = false,
    bool cropMismatch = false,
  }) {
    final List<Widget> covers = <Widget>[
      for (final ImageProvider image in _collectionStackProviders(group))
        PortraitCoverImage(
          image: image,
          landscapeSlot: landscapeSlot,
          cropMismatch: cropMismatch,
          errorBuilder: (BuildContext _) =>
              ShelfCoverPlaceholder(icon: FushiIcons.video),
        ),
    ];
    while (covers.length < 2) {
      covers.add(_buildCollectionCover(group, landscapeSlot: landscapeSlot));
    }
    return covers;
  }

  /// [_collectionStackCovers] 的取图：前层之外的成员封面，近 → 远，最多两张。
  List<ImageProvider> _collectionStackProviders(
    CollectionGroup<_VideoSlot> group,
  ) {
    final bool frontOwnsCover =
        _collectionOwnCover(group.collection) != null ||
        (group.collection != null &&
            _canonicalCollectionPosterProvider(group.collection!.id) != null);
    ImageProvider? coverOf(_VideoSlot slot) => slot.local != null
        ? _localFileCover(
            rootRegistry.tryResolveNullable(slot.local!.coverPath),
          )
        : _remoteCoverProvider(slot.remote!);
    // 前层借成员封面时的那一张（与 [_buildCollectionCover] 同链：先本地后远端）。
    ImageProvider? front;
    if (!frontOwnsCover) {
      for (final bool wantLocal in <bool>[true, false]) {
        for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
          if ((it.payload.local != null) != wantLocal) continue;
          front = coverOf(it.payload);
          if (front != null) break;
        }
        if (front != null) break;
      }
    }
    final List<ImageProvider> providers = <ImageProvider>[];
    for (final CollectionOrderingItem<_VideoSlot> it in group.items) {
      final ImageProvider? cover = coverOf(it.payload);
      if (cover == null || cover == front || providers.contains(cover)) {
        continue;
      }
      providers.add(cover);
      if (providers.length >= 2) break;
    }
    return providers;
  }

  /// 远端占位卡的下载态（BUG-1561）：进行中 → 副行「正在下载… 46%」+ 进度条；
  /// 失败 → 错误色副行（tooltip 不再有，真实错误文本拼在副行里）；其余 → null。
  ///
  /// 下载任务的所有者是 app 级 [InterconnectDownloadManager]，与本页生命周期无关；
  /// 失败态此前**只**通过 [_downloadRemote] 里那条 SnackBar 出现，页面已 dispose 时
  /// 被 `if (!mounted) return;` 吃掉 → 用户永远不知道下载挂了。这里让失败态跟进度
  /// 一样落在卡片上，重进页面照样看得到；再点一次下载即重试（新任务顶掉旧失败态）。
  /// 2026-10-25 材质定版后不再画封面角标，状态进封面下的副行（[_videoCardMeta]）；
  /// 返回的 key 挂在文字块上，供测试按状态定位。
  _CardDownloadMeta? _remoteDownloadMeta(
    RemoteVideoInfo video,
    String safeKey,
  ) {
    // 只订阅副行可见的状态（整数百分比），字节级进度回报不整页重建（BUG-2944）。
    final InterconnectDownloadBadgeState? task = ref.watch(
      interconnectDownloadManagerProvider.select(
        (m) => m.badgeStateFor(video.id),
      ),
    );
    if (task == null) return null;
    switch (task.status) {
      case InterconnectDownloadStatus.running:
        return (
          key: ValueKey<String>('remote_video_downloading_$safeKey'),
          label: _downloadingLabel(task.percent < 0 ? null : task.percent),
          progress: task.percent < 0 ? 0 : task.percent / 100,
          failed: false,
        );
      case InterconnectDownloadStatus.failed:
        return (
          key: ValueKey<String>('remote_video_download_failed_$safeKey'),
          label: task.error == null || task.error!.isEmpty
              ? t.remote_video_download_failed
              : '${t.remote_video_download_failed}: ${task.error}',
          progress: null,
          failed: true,
        );
      case InterconnectDownloadStatus.paused:
      case InterconnectDownloadStatus.completed:
        return null;
    }
  }

  /// 「正在下载… 46%」（百分比未知时只留前半句）。
  String _downloadingLabel(int? percent) => percent == null
      ? t.remote_video_downloading
      : '${t.remote_video_downloading} $percent%';

  /// 合集卡的整体下载态：成员任务聚合（[InterconnectDownloadManager.aggregateFor]）
  /// 有任务在跑 → 副行进度（各成员进度均值，已完成计满）；全部结束且有失败 →
  /// 错误色副行；没有成员有任务 / 全部完成 → null（副行画回 ☁ 远端）。
  _CardDownloadMeta? _collectionDownloadMeta(
    int collectionId,
    List<String> memberIds,
  ) {
    final InterconnectDownloadAggregateBadgeState? agg = ref.watch(
      interconnectDownloadManagerProvider.select(
        (m) => m.aggregateBadgeStateFor(memberIds),
      ),
    );
    if (agg == null) return null;
    if (agg.isRunning) {
      return (
        key: ValueKey<String>(
          'home_video_collection_downloading_$collectionId',
        ),
        label: _downloadingLabel(agg.percent),
        progress: agg.percent / 100,
        failed: false,
      );
    }
    if (agg.isFailed) {
      return (
        key: ValueKey<String>(
          'home_video_collection_download_failed_$collectionId',
        ),
        label: t.remote_video_download_failed,
        progress: null,
        failed: true,
      );
    }
    return null;
  }

  /// 多端库联合视图占位卡（spec 2026-07-12 §2.1，撤独立远端分区）：本地视频卡尺寸 +
  /// 远端封面 + 副行「☁ 远端」，混排进视频库主网格散卡区（[_buildLocalVideoSlivers]）。
  /// 短按走现有远端流播 [_openRemote]；右上角下载按钮/进度徽章复用 [_downloadRemote]
  /// （下载委托 InterconnectDownloadManager，切 tab/退页仍推进）。
  Widget _buildRemoteVideoCard(
    RemoteVideoInfo video, {
    List<RemoteVideoInfo>? collectionMembers,
    int memberIndex = 0,
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    VoidCallback? openOverride,
    FushiCoverBlockSize? block,
  }) {
    final String safeKey = _safeRemoteKey(video.id);
    final _CardDownloadMeta? download = _remoteDownloadMeta(video, safeKey);
    final List<_VideoTagChip> remoteTags = _remoteTagChips(video.tags);
    // BUG-2458：散卡区远端占位卡可勾选（勾选后经批量栏「下载」一起下）；带合集
    // 成员上下文的成员卡与本地成员卡同规则不可单独勾。
    final bool selectable = collectionMembers == null;
    final String selectionKey = _remoteVideoSelectionKey(video);
    final bool showSelection = _selectionMode && selectable;
    final bool selected = showSelection && _selectedUids.contains(selectionKey);
    final bool landscapeSlot = orientation == VideoCardOrientation.landscape;
    // 副行：下载中「正在下载… 46%」+ 进度条 / 失败（错误色，BUG-1561：失败态要有
    // 恒定出口，重进页面照样在）/ 平时「☁ 远端 · N 集」（多端库联合视图占位卡的
    // 「远端 / 未下载」标识，spec §2.1）。网格卡与色块卡同一份。
    final Key metaKey =
        download?.key ?? ValueKey<String>('remote_video_cloud_badge_$safeKey');
    final String subtitle =
        download?.label ??
        <String>[
          t.home_remote_source,
          if (video.isPlaylist)
            video.currentEpisode.isPlaylistEpisode || video.positionMs > 0
                ? t.video_home_continue_episode_number(
                    n: video.currentEpisode.value + 1,
                  )
                : t.video_playlist_episodes(count: video.episodes.length)
          else if (video.completedAt != null)
            t.video_stat_completed
          else if (video.positionMs > 0)
            t.video_watched_up_to(time: formatVideoPosition(video.positionMs)),
        ].join(' · ');
    final IconData leadingIcon = download != null
        ? (download.failed ? Icons.error_outline : Icons.download_outlined)
        : FushiIcons.cloud;
    final ShelfMetaTone tone = download?.failed ?? false
        ? ShelfMetaTone.error
        : ShelfMetaTone.normal;
    final double? progress =
        download?.progress ??
        (video.completedAt != null
            ? 1
            : _slotPositionFraction(_VideoSlot(remote: video)));
    final bool completed = download == null && video.completedAt != null;
    final Widget coverImage = _buildRemoteVideoCover(
      video,
      poster: true,
      landscapeSlot: landscapeSlot,
    );
    // 不再固定 260 宽：和本地 [_buildCard] 一样让卡片填满网格 cell，宽度由
    // 响应式网格决定（TODO-593）。
    final Widget card = shelfCoverCard(
      key: ValueKey<String>('remote_video_card_$safeKey'),
      focusId: FushiFocusId('home-video-remote-$safeKey'),
      padding: EdgeInsets.zero,
      // 合集行内点远端成员：带合集成员上下文进播放器（连播）；散卡区无上下文（单视频）。
      onTap: () => _dispatchCardTap(
        selectionKey: selectable ? selectionKey : null,
        open:
            openOverride ??
            () => _openRemote(
              video,
              collectionMembers: collectionMembers,
              startIndex: memberIndex,
            ),
      ),
      // 短按仍流式播放（_openRemote）；长按 / 桌面右键弹选项面板，与本地视频
      // 卡长按一致（TODO-768 / BUG-416）。原先远端视频卡无 onLongPress（长按
      // 没反应），现在补齐。
      //
      // 多选态压制，与本地散卡 / 合集卡同一纪律：远端占位卡不可单独勾选，但它
      // 此前**漏了这道门控**，多选态长按它会弹选项面板，而不是被祖先
      // [SelectionDragArea] 接走起手扫选——正好证伪了那一层「多选态下卡片长按
      // 本就置 null」的前提。
      onLongPress: _selectionMode
          ? null
          : () => _showRemoteVideoDialog(video, selectable: selectable),
      onSecondaryTap: _selectionMode
          ? null
          : () => _showRemoteVideoDialog(video, selectable: selectable),
      child: block != null
          ? _videoCoverBlock(
              size: block,
              orientation: orientation,
              title: video.title,
              covers: <Widget>[coverImage],
              tintImage: _remoteCoverProvider(video),
              selectionMode: showSelection,
              selected: selected,
              metaKey: metaKey,
              subtitle: subtitle,
              leadingIcon: leadingIcon,
              tone: tone,
              progress: progress,
              completed: completed,
              tags: remoteTags,
              playsOnTap: !_selectionMode,
              poster: _videoBlockMeta(remoteArt: video),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // BUG-926：与本地卡同因——封面从 Expanded 改为固定 AspectRatio，
                // 标题浮动高度不再反灌封面区。TODO-2486 朝向自适应：竖版 2:3 /
                // 横版 16:9，不合槽封面由 [PortraitCoverImage] 模糊垫底填充。
                AspectRatio(
                  aspectRatio: landscapeSlot ? 16 / 9 : 2 / 3,
                  child: ShelfCoverFrame(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        coverImage,
                        // 2026-10-25 材质定版：封面上只留多选勾选圈 / 选中罩。原
                        // 四角的下载进度 / 失败、字幕、集数、云角标与标签 chip 全部
                        // 进副行（[_videoCardMeta]）。封面内嵌下载按钮早已撤掉（UI
                        // 巡检 PR-4：卡内嵌套焦点目标违反 hero 卡「无独立按钮」
                        // 纪律），下载动作在长按 / 右键面板。
                        if (showSelection)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: ShelfSelectionCheck(selected: selected),
                          ),
                        if (selected)
                          const Positioned.fill(child: ShelfSelectedOverlay()),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: _videoCardMeta(
                    key: metaKey,
                    title: video.title,
                    subtitle: subtitle,
                    leadingIcon: leadingIcon,
                    tone: tone,
                    progress: progress,
                    completed: completed,
                    tags: remoteTags,
                  ),
                ),
              ],
            ),
    );
    // BUG-2002 悬停抬升：与本地散卡同壳（多选态关掉；远端占位卡不可单独勾选，
    // 指针纪律与本地卡一致）。
    return FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => card,
    );
  }

  /// [poster] = true：主网格 2:3 竖版槽位，走 [PortraitCoverImage]（横版截帧模糊
  /// 垫底 + contain 前景）；false：对话框等 16:9 语境保持原 contain + 衬底渲染。
  Widget _buildRemoteVideoCover(
    RemoteVideoInfo video, {
    bool poster = false,
    bool landscapeSlot = false,
  }) {
    final String safeKey = _safeRemoteKey(video.id);
    final Key coverKey = ValueKey<String>('remote_video_cover_$safeKey');
    // 本地缓存文件 → 钉扎客户端 URL（TODO-1235 / BUG-847：按稳定 video.id 磁盘
    // 缓存、不用 Image.network）的选链与解码上限统一在 [_remoteCoverProvider]，
    // 这里只管槽位形态。
    final ImageProvider? image = _remoteCoverProvider(video);
    if (image == null) {
      return ShelfCoverPlaceholder(icon: FushiIcons.video);
    }
    // TODO-616 phase C / BUG-926 后注释更新（UI 巡检 PR-4）：非 poster 槽位保留
    // contain 让非 16:9 源完整显示不裁切，露出的空带由 [_coverBacking] 垫
    // surfaceContainer 衬底（不再透出卡片底色的突兀白/黑边）。
    if (poster) {
      return PortraitCoverImage(
        image: image,
        landscapeSlot: landscapeSlot,
        imageKey: coverKey,
        errorBuilder: (BuildContext _) =>
            ShelfCoverPlaceholder(icon: FushiIcons.video),
      );
    }
    return _coverBacking(
      Image(
        image: image,
        key: coverKey,
        // 非 16:9 源 contain 完整显示，同上衬底。
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) =>
            ShelfCoverPlaceholder(icon: FushiIcons.video),
      ),
    );
  }

  /// 封面衬底（UI 巡检 PR-4）：contain 的非 16:9 封面在 16:9 槽位里露出的空带
  /// 垫 surfaceContainer（与共享 [ShelfCoverPlaceholder] 占位同色），本地 / 远端卡共用。
  Widget _coverBacking(Widget cover) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // eink：surfaceContainer 塌成页面底色，非 16:9 的封面在行里悬空没有槽位
    // 边界；描一圈边把 16:9 槽位画出来（ShelfCoverPlaceholder 同款）。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        border: isEinkTheme(context) ? Border.all(color: colors.outline) : null,
      ),
      child: cover,
    );
  }

  String _safeRemoteKey(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  /// 云角标 ☁：共享 [CoverBadge]。只剩列表视图行尾在用（列表行不是封面卡）。
  /// 多端库联合视图占位卡的「远端 / 未下载」标识（spec §2.1）。带稳定 key 供
  /// widget 测试定位。
  Widget _remoteVideoCloudBadge(String safeKey) {
    return CoverBadge(
      key: ValueKey<String>('remote_video_cloud_badge_$safeKey'),
      icon: FushiIcons.cloud,
      iconSize: 13,
    );
  }

  /// 页头（设计稿 #video V2，2026-11-15 所有者确认）：常驻**搜索、筛选与
  /// 排序、后台任务、添加**四样（搜索由 [_headerSearchForSection] 画，添加是外壳
  /// 页头右端的导入主按钮），其余低频库管理动作挂在「⋯」上——宽度够时由页头
  /// 统一收纳（[fushiResolveHeaderActions]）平铺成独立图标钮，放不下才收回「⋯」
  /// （用户 2026-11-24「有空间还是展开最好」）。
  ///
  /// * 筛选与排序合成一颗：点开同一个筛选面板，排序方式与每行数量排在最前。
  /// * 后台任务只在真有任务时出现（[VideoBackgroundTasksButton]：进度环 + 数量，
  ///   tooltip / Semantics 写「后台任务 · N 个进行中」）。
  /// * 多选不再占页头按钮：卡片长按 / 右键菜单第一项「选择」进入（键盘 / 手柄
  ///   用户在「⋯」里也有同一入口）。
  /// * 「⋯」：布局切换（全部视频）、遥控、管理标签、管理合集、管理来源（独立
  ///   使用时）、刷新（桌面，BUG-2567）、选择。刷新进行中这一项置灰（平铺时就是
  ///   那颗按钮本身，恒外露），免得「按了没反应、于是连按五次」。
  Widget _buildPageHeader(List<BookTagRow> tags) {
    final bool libraryGrid = widget.section != VideoLibrarySection.home;
    final VideoSourceScrapeTaskController? scrapeTasks =
        widget.scrapeTaskController;
    final VoidCallback? openScrapeTasks = widget.onOpenScrapeTasks;
    final List<Widget> actions = <Widget>[
      // 筛选与排序（原「筛选」+「排序」两颗）：有筛选条件生效时亮圆点。
      if (libraryGrid)
        FushiIconButton(
          key: const ValueKey<String>('video-library-filter-button'),
          tooltip: _hasActivePanelFilter
              ? '${t.library_sort_filter} · ${t.library_filter_active}'
              : t.library_sort_filter,
          icon: _hasActivePanelFilter
              ? FushiIcons.filled(FushiIcons.filter)
              : FushiIcons.filter,
          badge: _hasActivePanelFilter,
          overflowPriority: 40,
          // 与旁边的视频库「⋯」同样恒外露：页头只剩四样，再让它被页头自适应
          // 收纳另生一颗「⋯」，就成了并排两颗「⋯」。只在最窄的 collapsePinned
          // 位才收。
          alwaysVisible: true,
          onTap: () => unawaited(_showFilterPanel()),
        ),
      if (scrapeTasks != null &&
          openScrapeTasks != null &&
          _backgroundTasksVisible)
        VideoBackgroundTasksButton(
          key: const ValueKey<String>('video-background-tasks'),
          controller: scrapeTasks,
          onTap: openScrapeTasks,
        ),
      if (_headerMoreEntries(libraryGrid: libraryGrid)
          case final List<FushiHeaderMoreEntry> entries when entries.isNotEmpty)
        FushiHeaderMoreButton(
          key: const ValueKey<String>('video-library-more-anchor'),
          buttonKey: const ValueKey<String>('video-library-more'),
          entries: entries,
        ),
    ];
    final Widget? navigation = widget.navigation;
    if (navigation != null) {
      // 多选态是浮动工具栏的上下文切换（M3E floating toolbar）：悬浮动作组换成
      // 「已选 N · 退出多选」，批量动作在底部浮起的批量栏里；退出后原样换回。
      // 动作组按成员身份做形变交叉切换（[FushiFloatingActionsPill]）。
      return FushiPageHeader.customTitle(
        title: navigation,
        actions: _selectionMode ? _selectionHeaderActions() : actions,
        search: _headerSearchForSection,
      );
    }
    return FushiPageHeader(
      title: t.nav_video,
      actions: actions,
      search: _headerSearchForSection,
    );
  }

  /// 页头「⋯」的菜单项。都是低频的库管理动作；没有一项时不出「⋯」。
  List<FushiHeaderMoreEntry> _headerMoreEntries({required bool libraryGrid}) {
    final bool listLayout = _allVideosLayout == _AllVideosLayout.list;
    return <FushiHeaderMoreEntry>[
      if (widget.section == VideoLibrarySection.allVideos)
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('video-all-videos-layout-toggle'),
          icon: listLayout
              ? Icons.grid_view_outlined
              : Icons.view_list_outlined,
          label: listLayout
              ? t.video_all_videos_grid_view
              : t.video_all_videos_list_view,
          onSelected: () => setState(() {
            _allVideosLayout = listLayout
                ? _AllVideosLayout.grid
                : _AllVideosLayout.list;
          }),
        ),
      // 手机遥控电脑播放：只在探到可遥控的已配对电脑时出现（本机做 host 时没有）。
      if (_videoRemoteTargets.isNotEmpty)
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('video-library-remote-control'),
          icon: FushiIcons.remoteControl,
          label: t.video_remote_title,
          onSelected: _openVideoRemote,
        ),
      if (libraryGrid) ...<FushiHeaderMoreEntry>[
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('library_select_toggle'),
          icon: FushiIcons.checklist,
          label: t.batch_select,
          onSelected: _toggleSelectionMode,
        ),
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('library_tag_settings'),
          icon: FushiIcons.settingsGear,
          label: t.tag_manage,
          onSelected: () => openLibraryTagManagement(
            context,
            ref: ref,
            onTagsChanged: () => ref.invalidate(videoBookTagMapProvider),
          ),
        ),
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('library_collection_manage'),
          icon: FushiIcons.collection,
          label: t.collection_manage_title,
          onSelected: _openCollectionManagement,
        ),
      ],
      // 「管理来源」在库页导航壳里已是一等视图（`VideoImportPage`）；只有本页被
      // 独立使用（无导航条）时才保留入口。
      if (widget.navigation == null)
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('video-library-manage-sources'),
          icon: Icons.folder_copy_outlined,
          label: t.media_source_manage_title,
          onSelected: _openManageSources,
        ),
      // 「刷新」（BUG-2567）：桌面没有下拉刷新——[RefreshIndicator] 只认
      // [dragDevices]，Flutter 默认集合不含鼠标；媒体服务器清单被 TTL 挡住、或关了
      // 「进影片页时自动列出」时桌面用户只剩这个入口。只给桌面平台
      // （[videoLibraryNeedsHeaderRefresh]，触屏下拉即入口，反馈 #7m1x-R3yOn）。
      if (videoLibraryNeedsHeaderRefresh(defaultTargetPlatform))
        FushiHeaderMoreEntry(
          key: const ValueKey<String>('video-library-refresh-menu'),
          icon: Icons.refresh_outlined,
          label: t.refresh,
          // 进行中：平铺时就是这一颗置灰（且恒外露），留在「⋯」里也置灰——
          // 不再另挂一颗「进行中」刷新钮，否则宽窗平铺后并排两颗。
          busy: _headerRefreshBusy,
          onSelected: _refreshFromHeader,
        ),
    ];
  }

  /// 页头搜索：首页分区没有可搜的网格、多选态页头是「已选 N · 退出」，都不出 🔍。
  FushiHeaderSearchController? get _headerSearchForSection =>
      widget.section == VideoLibrarySection.home || _selectionMode
      ? null
      : _headerSearch;

  /// 系列墙与「全部视频」两种卡的列数 / 卡宽（[constraints] 是墙的版面约束）。
  ///
  /// 卡目标宽与书架同源（[readerShelfGridExtentForWidth]）：手机窄屏（宽<600）
  /// 用 150 → 至少 2 列；宽屏按断点收敛列数。「每行数量」（BUG-4219 /
  /// 2026-11-07）：系列墙与「全部视频」共用这一格设定，null = 自动按目标卡宽算。
  ({
    ({int columns, double cardWidth}) cardLayout,
    ({int columns, double cardWidth}) allVideosCardLayout,
  })
  _wallLayouts(BoxConstraints constraints) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double availableWallWidth =
        constraints.maxWidth - tokens.spacing.card * 2;
    final int? fixedColumns = _gridFixedColumns;
    return (
      cardLayout: unifiedShelfCardLayout(
        availableWidth: availableWallWidth,
        targetWidth: readerShelfGridExtentForWidth(constraints.maxWidth),
        fixedColumns: fixedColumns,
      ),
      allVideosCardLayout: unifiedShelfCardLayout(
        availableWidth: availableWallWidth,
        targetWidth: allVideoThumbnailTargetWidthForWidth(constraints.maxWidth),
        fixedColumns: fixedColumns,
      ),
    );
  }

  /// Apple 库页：双指 / 触控板捏合、⌘+ ⌘− 改每行个数（写回「每行数量」偏好，
  /// 与「显示」菜单同一份值）；M3E 原样返回 [child]。列数按当前分区的墙取
  /// （「全部视频」是缩略图墙，其余是海报墙）。
  ///
  /// 「全部视频」切到列表布局时没有「每行数量」可调：不登记缩放口，Apple 工具栏
  /// 的「每行数量」钮（[AppleLibraryZoomButton]，网格图标）随之消失——否则它与
  /// 「⋯」里平铺出来的「网格视图」切换钮是两枚同样的网格图标、做两件不同的事
  /// （用户截图里的第 2 / 第 7 枚）。
  Widget _gridZoom(Widget child) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final ({
        ({int columns, double cardWidth}) cardLayout,
        ({int columns, double cardWidth}) allVideosCardLayout,
      })
      wall = _wallLayouts(constraints);
      return LibraryGridZoom(
        columns: widget.section == VideoLibrarySection.allVideos
            ? wall.allVideosCardLayout.columns
            : wall.cardLayout.columns,
        choices: libraryGridColumnChoices(libraryGridSizeClassOf(context)),
        onColumnsChanged: _setGridColumns,
        enabled:
            widget.section != VideoLibrarySection.allVideos ||
            _allVideosLayout != _AllVideosLayout.list,
        child: child,
      );
    },
  );

  /// 写本页当前尺寸档的「每行数量」（null = 自动）并重建网格。
  void _setGridColumns(int? columns) {
    unawaited(
      ref
          .read(preferencesRepositoryProvider)
          .setLibraryGridColumns(
            LibraryGridDomain.video,
            libraryGridSizeClassOf(context),
            columns,
          ),
    );
    setState(() {});
  }

  /// 本页网格当前尺寸档下的「每行数量」，null = 自动。
  int? get _gridFixedColumns => ref
      .read(preferencesRepositoryProvider)
      .libraryGridColumns(
        LibraryGridDomain.video,
        libraryGridSizeClassOf(context),
      );

  /// 「每行数量」一组（排序菜单与窄窗抽屉共用）。
  LibraryViewSection _gridColumnsSection() {
    final WindowSizeClass sizeClass = libraryGridSizeClassOf(context);
    return libraryGridColumnsSection(
      sizeClass: sizeClass,
      selected: _gridFixedColumns,
      onSelected: _setGridColumns,
    );
  }

  /// 窄窗「排序与显示」底部抽屉：排序方式 / 每行数量（观看状态等维度仍在
  /// 「筛选」面板）。
  void _openViewSheet() {
    unawaited(
      showLibraryViewSheet(
        context: context,
        title: t.library_sort_view,
        sections: () => <LibraryViewSection>[
          LibraryViewSection(
            title: t.sort_by,
            options: <LibraryViewOption>[
              for (final ShelfSortMode mode in ShelfSortMode.values)
                LibraryViewOption(
                  key: ValueKey<String>('library_sort_${mode.name}'),
                  label: _sortModeLabel(mode),
                  selected: mode == _sortMode,
                  onSelected: () => _setSortMode(mode),
                ),
            ],
          ),
          _gridColumnsSection(),
        ],
      ),
    );
  }

  /// 筛选面板里的维度当前有没有任何一档偏离**分区默认值**（页头「筛选」按钮亮
  /// 圆点）。默认值不算「用户主动生效的筛选」（2026-10-14 用户拍板）：多数维度
  /// 默认是「全部」，「全部视频」的系列归属默认是「非系列」
  /// （[kDefaultVideoSeriesFilter]）。口径与 [_activeFilterChips] 一致：只算当前
  /// 分区真露出、真生效的维度。
  bool get _hasActivePanelFilter =>
      !_yearFilter.isAll ||
      _watchStatusFilter != VideoWatchStatusFilter.all ||
      _archiveFilter != VideoArchiveFilter.all ||
      _specFilters.isNotEmpty ||
      _seriesFilterIsNonDefault ||
      _effectiveMediaTypeFilter != VideoMediaTypeFilter.all ||
      _effectiveExtrasFilter != VideoExtrasFilter.all ||
      _effectiveSourceFilter != null;

  /// 系列归属偏离分区默认档（只在「全部视频」露出）。
  bool get _seriesFilterIsNonDefault =>
      _isAllVideosSection && _seriesFilter != kDefaultVideoSeriesFilter;

  void _setSeriesFilter(VideoSeriesFilter value) {
    // BUG-2835：记住上次选择（用户拍板）。
    unawaited(
      ref
          .read(preferencesRepositoryProvider)
          .setVideoAllSeriesFilterName(value.name),
    );
    setState(() {});
  }

  /// 页头下方 chip 行行首：每个偏离分区默认值的筛选条件一枚带 ✕ 的 chip，点 ✕
  /// 把该维度复位成**分区默认值**（多数是「全部」，系列归属是「非系列」），点
  /// chip 本身打开筛选面板。默认档不出 chip。数字 / 名称类的值（年份、
  /// 类型、来源）前缀维度名，免得一枚「2023」「视频」看不出是什么条件。
  List<Widget> _activeFilterChips() {
    void openPanel() => unawaited(_showFilterPanel());
    final int? source = _effectiveSourceFilter;
    return <Widget>[
      if (!_yearFilter.isAll)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_year'),
          label: _yearFilter.unknownOnly
              ? t.video_filter_year_unknown
              : '${t.video_filter_year} · ${_yearFilter.year}',
          onTap: openPanel,
          onRemove: () =>
              setState(() => _yearFilter = const VideoYearFilter.all()),
        ),
      if (_watchStatusFilter != VideoWatchStatusFilter.all)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_watch_status'),
          label: _watchStatusFilterLabel(_watchStatusFilter),
          onTap: openPanel,
          onRemove: () =>
              setState(() => _watchStatusFilter = VideoWatchStatusFilter.all),
        ),
      if (_archiveFilter != VideoArchiveFilter.all)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_archive'),
          label: _archiveFilterLabel(_archiveFilter),
          onTap: openPanel,
          onRemove: () =>
              setState(() => _archiveFilter = VideoArchiveFilter.all),
        ),
      if (_specFilters.isNotEmpty)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_spec'),
          label: '${t.video_filter_spec} · ${_specFiltersSummary()}',
          onTap: openPanel,
          onRemove: () => _setSpecFilters(const <VideoSpecFilter>{}),
        ),
      if (_seriesFilterIsNonDefault)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_series'),
          // 「全部」档要带维度名，单一枚「全部」看不出是哪个条件。
          label: _seriesFilter == VideoSeriesFilter.all
              ? '${t.video_filter_series} · ${t.home_filter_all}'
              : _seriesFilterLabel(_seriesFilter),
          onTap: openPanel,
          onRemove: () => _setSeriesFilter(kDefaultVideoSeriesFilter),
        ),
      if (_effectiveMediaTypeFilter != VideoMediaTypeFilter.all)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_media_type'),
          label:
              '${t.video_filter_media_type} · '
              '${_mediaTypeFilterLabel(_effectiveMediaTypeFilter)}',
          onTap: openPanel,
          onRemove: () =>
              setState(() => _mediaTypeFilter = VideoMediaTypeFilter.all),
        ),
      if (_effectiveExtrasFilter != VideoExtrasFilter.all)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_extras'),
          label: _extrasFilterLabel(_effectiveExtrasFilter),
          onTap: openPanel,
          onRemove: () => setState(() => _extrasFilter = VideoExtrasFilter.all),
        ),
      if (source != null)
        LibraryActiveFilterChip(
          key: const ValueKey<String>('video_active_filter_source'),
          label:
              '${t.video_filter_source} · '
              '${_videoSourcesById[source]?.label ?? ''}',
          onTap: openPanel,
          onRemove: () => setState(() => _sourceFilter = null),
        ),
    ];
  }

  /// 「筛选」面板（与游戏库同一个 [showLibraryFilterPanel]）：年份 / 看完状态，
  /// 「全部视频」另有系列归属 / 媒体类型 / 正片特典 / 来源（≥2 个来源才出）。
  /// 改动即时生效；过滤语义与持久化（只有系列归属落偏好）都与原下拉一致。
  ///
  /// 页头「筛选与排序」合成一颗后（设计稿 #video V2），排序方式与每行数量也排在
  /// 这张面板最前面（「清除全部」只复位筛选维度，不动排序与布局）。
  Future<void> _showFilterPanel() {
    return showLibraryFilterPanel(
      context: context,
      title: t.library_sort_filter,
      clearLabel: t.library_filters_clear,
      clearKey: const ValueKey<String>('video_filter_panel_clear'),
      onClearAll: _clearPanelFilters,
      canClear: () => _hasActivePanelFilter,
      sections: (BuildContext context, LibraryFilterPanelUpdate update) {
        final List<int> years = _airYearByUid.values.toSet().toList()
          ..sort((int a, int b) => b.compareTo(a));
        final List<MediaSourceRow> sources = _videoSourcesById.values.toList()
          ..sort((MediaSourceRow a, MediaSourceRow b) => a.id.compareTo(b.id));
        final LibraryViewSection columns = _gridColumnsSection();
        final int selectedColumn = columns.options.indexWhere(
          (LibraryViewOption option) => option.selected,
        );
        return <Widget>[
          // 单选、总有一档生效：没有「全部」档，[allValue] 取一个真实档位并给它
          // 自己的名字。
          LibraryFilterChoiceSection<ShelfSortMode>(
            key: const ValueKey<String>('video_filter_panel_sort'),
            title: t.sort_by,
            values: ShelfSortMode.values,
            selected: _sortMode,
            allValue: ShelfSortMode.values.first,
            allLabel: _sortModeLabel(ShelfSortMode.values.first),
            labelOf: _sortModeLabel,
            // Apple：Finder / 照片「排序方式」同款弹出菜单（当前项打勾）。
            alwaysMenu: true,
            onSelected: (ShelfSortMode mode) =>
                update(() => _setSortMode(mode)),
          ),
          if (columns.options.isNotEmpty)
            LibraryFilterChoiceSection<int>(
              key: const ValueKey<String>('video_filter_panel_columns'),
              title: columns.title,
              values: <int>[for (int i = 0; i < columns.options.length; i++) i],
              selected: selectedColumn,
              allValue: 0,
              allLabel: columns.options.first.label,
              labelOf: (int i) => columns.options[i].label,
              onSelected: (int i) =>
                  update(() => columns.options[i].onSelected()),
            ),
          // Apple：排序 / 每行数量一组，筛选维度另起一组（M3E 零尺寸）。
          const LibraryFilterGroupBreak(),
          LibraryFilterChoiceSection<VideoYearFilter>(
            key: const ValueKey<String>('video_filter_panel_year'),
            title: t.video_filter_year,
            values: <VideoYearFilter>[
              const VideoYearFilter.all(),
              for (final int year in years) VideoYearFilter.year(year),
              const VideoYearFilter.unknown(),
            ],
            selected: _yearFilter,
            allValue: const VideoYearFilter.all(),
            allLabel: t.home_filter_all,
            labelOf: (VideoYearFilter value) => value.unknownOnly
                ? t.video_filter_year_unknown
                : '${value.year}',
            onSelected: (VideoYearFilter value) =>
                update(() => setState(() => _yearFilter = value)),
          ),
          LibraryFilterChoiceSection<VideoWatchStatusFilter>(
            key: const ValueKey<String>('video_filter_panel_watch_status'),
            title: t.video_filter_watch_status,
            values: VideoWatchStatusFilter.values,
            selected: _watchStatusFilter,
            allValue: VideoWatchStatusFilter.all,
            allLabel: t.home_filter_all,
            labelOf: _watchStatusFilterLabel,
            onSelected: (VideoWatchStatusFilter value) =>
                update(() => setState(() => _watchStatusFilter = value)),
          ),
          LibraryFilterChoiceSection<VideoArchiveFilter>(
            key: const ValueKey<String>('video_filter_panel_archive'),
            title: t.video_filter_archive,
            values: VideoArchiveFilter.values,
            selected: _archiveFilter,
            allValue: VideoArchiveFilter.all,
            allLabel: t.home_filter_all,
            labelOf: _archiveFilterLabel,
            onSelected: (VideoArchiveFilter value) =>
                update(() => setState(() => _archiveFilter = value)),
          ),
          LibraryFilterMultiChoiceSection<VideoSpecFilter>(
            key: const ValueKey<String>('video_filter_panel_spec'),
            title: t.video_filter_spec,
            values: VideoSpecFilter.values,
            selected: _specFilters,
            labelOf: _specFilterLabel,
            onChanged: (Set<VideoSpecFilter> next) =>
                update(() => _setSpecFilters(next)),
          ),
          if (_isAllVideosSection) ...<Widget>[
            LibraryFilterChoiceSection<VideoSeriesFilter>(
              key: const ValueKey<String>('video_filter_panel_series'),
              title: t.video_filter_series,
              values: VideoSeriesFilter.values,
              selected: _seriesFilter,
              allValue: VideoSeriesFilter.all,
              allLabel: t.home_filter_all,
              labelOf: _seriesFilterLabel,
              onSelected: (VideoSeriesFilter value) =>
                  update(() => _setSeriesFilter(value)),
            ),
            LibraryFilterChoiceSection<VideoMediaTypeFilter>(
              key: const ValueKey<String>('video_filter_panel_media_type'),
              title: t.video_filter_media_type,
              values: VideoMediaTypeFilter.values,
              selected: _mediaTypeFilter,
              allValue: VideoMediaTypeFilter.all,
              allLabel: t.home_filter_all,
              labelOf: _mediaTypeFilterLabel,
              onSelected: (VideoMediaTypeFilter value) =>
                  update(() => setState(() => _mediaTypeFilter = value)),
            ),
            LibraryFilterChoiceSection<VideoExtrasFilter>(
              key: const ValueKey<String>('video_filter_panel_extras'),
              title: t.video_filter_extras,
              values: VideoExtrasFilter.values,
              selected: _extrasFilter,
              allValue: VideoExtrasFilter.all,
              allLabel: t.home_filter_all,
              labelOf: _extrasFilterLabel,
              onSelected: (VideoExtrasFilter value) =>
                  update(() => setState(() => _extrasFilter = value)),
            ),
            if (sources.length >= 2)
              LibraryFilterChoiceSection<int>(
                key: const ValueKey<String>('video_filter_panel_source'),
                title: t.video_filter_source,
                values: <int>[-1, for (final MediaSourceRow s in sources) s.id],
                selected: _effectiveSourceFilter ?? -1,
                allValue: -1,
                allLabel: t.home_filter_all,
                labelOf: (int id) => _videoSourcesById[id]?.label ?? '',
                onSelected: (int value) => update(
                  () =>
                      setState(() => _sourceFilter = value < 0 ? null : value),
                ),
              ),
          ],
        ];
      },
    );
  }

  /// 面板「清除全部」：只复位面板里的维度（搜索词与标签各有自己的入口，不动），
  /// 一律回到**分区默认值**——系列归属回「非系列」并写回偏好，清完筛选按钮的
  /// 圆点与 chip 一起消失。筛空态的 [_clearAllFilters] 同一口径，另外还清搜索词
  /// 与标签。
  void _clearPanelFilters() {
    setState(() {
      _yearFilter = const VideoYearFilter.all();
      _watchStatusFilter = VideoWatchStatusFilter.all;
      _archiveFilter = VideoArchiveFilter.all;
      _mediaTypeFilter = VideoMediaTypeFilter.all;
      _extrasFilter = VideoExtrasFilter.all;
      _sourceFilter = null;
    });
    _setSpecFilters(const <VideoSpecFilter>{});
    _setSeriesFilter(kDefaultVideoSeriesFilter);
  }

  /// 多选态的页头动作：选中计数 + 退出多选（与返回键 / Esc 同一条
  /// [_exitSelectionMode] 路径）。计数随勾选变化，但两项的 key 不变，悬浮动作组
  /// 不会因为数字变了而重播切换动效。
  ///
  /// Apple（iOS 27 照片 / macOS Finder 的选择态）：顶栏只留退出多选的 ✕ 玻璃钮，
  /// 选中计数只在底部浮动工具栏（批量栏）中央出现一次——顶栏再放一枚计数就是
  /// 同一信息两处（用户截图），且纯文字不是 bar button，塞进玻璃钮簇里只会
  /// 变成一枚不可点的空胶囊。
  List<Widget> _selectionHeaderActions() {
    final ThemeData theme = Theme.of(context);
    return <Widget>[
      ?_VideoLibrarySkin.of(context).selectionCount(
        () => Padding(
          key: const ValueKey<String>('video-selection-count'),
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Text(
            t.batch_selected_count(
              n: _selectedUids.length + _selectedCollectionIds.length,
            ),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      FushiIconButton(
        key: const ValueKey<String>('video-selection-exit'),
        tooltip: t.action_exit,
        icon: Icons.close,
        onTap: _exitSelectionMode,
      ),
    ];
  }

  /// 长按 / 桌面右键远端视频卡：弹与本地视频卡一致的封面背景动作面板
  /// （[MediaItemDialogFrame] 复用，不重写）。播放仍由卡片短按 [_openRemote] 负责。
  ///
  /// 动作：
  /// * 「下载」→ 复用 [_downloadRemote]（与封面下载按钮同一入口，内部已去重）。
  /// * 「信息」→ 弹基本元数据（标题 + 是否含字幕）。
  /// * 「删除」→ 仅互联后端（[InterconnectSyncBackend]，有 deleteRemoteVideo）才显示，
  ///   且只在对端此刻在线、可达时可点（[RemoteDeleteAvailabilityBuilder]）；
  ///   云盘后端（[CloudRemoteVideoClient]）无此能力，按类型门控隐藏，与远端书卡
  ///   [_showRemoteBookDialog] 同一纪律。
  ///
  /// 注：此处曾注明「均无 deleteRemoteVideo 能力，故不提供删除动作」——该能力现已补齐
  /// （host `VideoDeletionHost` + `DELETE /api/library/videos/<id>` + client 方法四层）。
  ///
  /// [selectable]：这张远端卡在多选里能单独勾选时，面板最前面给「选择」。
  void _showRemoteVideoDialog(
    RemoteVideoInfo video, {
    bool selectable = false,
  }) {
    final RemoteVideoClient? client = _liveClientOf(video.id);
    final InterconnectSyncBackend? deleter = interconnectHostOf(client);
    // 这一集的互联下载任务（反馈 _sZllpFQWm / BUG-3698）：在跑 / 暂停 / 失败时，
    // 「下载」换成暂停 / 继续 / 取消——就在发起下载的同一张卡上，任何平台都可达，
    // 不依赖「浏览 → 下载」。
    final InterconnectDownloadManager downloads = ref.read(
      interconnectDownloadManagerProvider,
    );
    final InterconnectDownloadTask? found = downloads.taskFor(video.id);
    final InterconnectDownloadTask? task =
        found != null && found.status != InterconnectDownloadStatus.completed
        ? found
        : null;
    // 云盘视频：后端能按 Range 读（OneDrive / Dropbox / Google Drive / WebDAV /
    // SFTP）时多给一个「播放（流播）」，不下载直接看；短按卡片仍是下载入库（#4 语义
    // 不变）。
    final CloudStreamVideoClient? cloudStream = _cloudClientOf(
      video.id,
    )?.streamingClient();
    showMediaItemActions<void>(
      context: context,
      // 远端删除只在对端此刻在线、可达时可用（反馈 R8duEiqRuy，与远端书卡同规则）。
      builder: (BuildContext dialogContext) => RemoteDeleteAvailabilityBuilder(
        probe: deleter?.probeHostReachability,
        // 封面跟 [_coverExistsRevision] 重取：远端封面缓存文件的存在性还在异步探测
        // 时 [_remoteCoverProvider] 给的是 [kPendingCoverImage]；菜单是独立路由，
        // page 的重建到不了它，不订阅的话头部就永远停在加载态（同 [_showVideoMenu]）。
        builder: (BuildContext _, String? deleteDisabledReason) =>
            ValueListenableBuilder<int>(
              valueListenable: _coverExistsRevision,
              builder: (BuildContext _, int __, Widget? ___) =>
                  MediaItemDialogFrame(
                    cover: _buildRemoteVideoCover(video),
                    coverBackdrop: _remoteCoverProvider(video),
                    coverMaterial: ShelfCoverMaterial.glossyPoster,
                    title: video.title,
                    showLaunchAction: false,
                    quickActions: <DialogQuickAction>[
                      // 多选入口（设计稿 #video V2）：长按 / 右键远端卡 →「选择」。
                      if (selectable && _cardMenuOffersSelect)
                        DialogQuickAction(
                          label: t.batch_select,
                          icon: FushiIcons.checklist,
                          group: DialogActionGroup.organize,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            _enterSelectionWith(
                              SelectionSlot.loose(
                                _remoteVideoSelectionKey(video),
                              ),
                            );
                          },
                        ),
                      // 流播与互联下载的发起 / 暂停 / 继续 / 取消显式进右键菜单主操作行（不写
                      // slot 时内容组被推断进「更多 ›」，就地停下载又藏起来了）；最多三项。
                      if (cloudStream != null)
                        DialogQuickAction(
                          label: t.remote_video_stream_play,
                          icon: Icons.play_circle_outline,
                          slot: ItemMenuSlot.primary,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            unawaited(
                              _openRemote(video, streamClient: cloudStream),
                            );
                          },
                        ),
                      if (task == null)
                        DialogQuickAction(
                          label: t.remote_video_download,
                          icon: Icons.download_outlined,
                          slot: ItemMenuSlot.primary,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            _downloadRemote(video);
                          },
                        ),
                      if (task != null && downloads.canPause(task.id))
                        DialogQuickAction(
                          label: t.download_task_pause,
                          icon: Icons.pause_outlined,
                          slot: ItemMenuSlot.primary,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            downloads.pause(task.id);
                          },
                        ),
                      if (task != null && downloads.canRestart(task.id))
                        DialogQuickAction(
                          label: t.download_task_resume,
                          icon: Icons.play_arrow_outlined,
                          slot: ItemMenuSlot.primary,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            unawaited(downloads.resume(task.id));
                          },
                        ),
                      if (task != null && downloads.canCancel(task.id))
                        DialogQuickAction(
                          label: t.interconnect_download_cancel,
                          icon: Icons.close,
                          slot: ItemMenuSlot.primary,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            unawaited(downloads.cancel(task.id));
                          },
                        ),
                      if (task != null)
                        DialogQuickAction(
                          label: t.interconnect_download_tasks_title,
                          icon: Icons.download_for_offline_outlined,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            unawaited(
                              openInterconnectDownloadTasksPage(context),
                            );
                          },
                        ),
                      DialogQuickAction(
                        label: t.remote_video_info,
                        icon: Icons.info_outline,
                        onPressed: () {
                          Navigator.pop(dialogContext);
                          _showRemoteVideoInfo(video);
                        },
                      ),
                      // 媒体服务器（Jellyfin / Emby）条目：手动标记已看 / 未看并同步到服务器。
                      if (_remoteSourceOf(video.id) is RemoteVideoPlayedMark)
                        DialogQuickAction(
                          label: video.completedAt != null
                              ? t.video_mark_unwatched
                              : t.video_mark_watched,
                          icon: video.completedAt != null
                              ? FushiIcons.visibilityOff
                              : FushiIcons.check,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            unawaited(
                              _markWatched(
                                watched: video.completedAt == null,
                                remoteIds: <String>[video.id],
                              ),
                            );
                          },
                        ),
                    ],
                    dangerActions: <DialogDangerAction>[
                      if (deleter != null)
                        DialogDangerAction(
                          label: t.dialog_delete,
                          disabledReason: deleteDisabledReason,
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            _confirmDeleteRemoteVideo(video, deleter);
                          },
                        ),
                    ],
                  ),
            ),
      ),
    );
  }

  /// 删除互联对端 host 上的远端视频，删完强制刷新远端列表。
  ///
  /// 删的是 host 库里的条目 + host app 自己拥有的封面/字幕缓存与上传副本；host 用户
  /// **自己导入的原始视频文件不删**（见 `LocalLibraryHostService.deleteVideo`）。
  ///
  /// 三种结果各有可见反馈——静默失败正是远端书删除的老毛病（只写日志、用户以为删了）：
  /// * 成功 → 成功提示 + 列表里消失（强制刷新绕过 [RemoteLibraryCache] TTL）；
  /// * host 版本过旧不支持（404/405）→ 提示升级对端；
  /// * 其它失败（网络 / host 500）→ 提示失败。
  Future<void> _confirmDeleteRemoteVideo(
    RemoteVideoInfo video,
    InterconnectSyncBackend backend,
  ) async {
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(video.title),
        content: Text(t.sync_peer_video_delete_confirm(name: video.title)),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t.dialog_cancel),
          ),
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(t.dialog_delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    bool supported = true;
    bool failed = false;
    try {
      supported = await backend.deleteRemoteVideo(video.id);
    } catch (e, stack) {
      failed = true;
      ErrorLogService.instance.log('HomeVideoPage.deleteRemoteVideo', e, stack);
    }
    if (!mounted) return;
    // 2026-10 体验优化：反馈统一走 FushiToast（与本页本地删除同一通道），
    // 成功也给一句——此前成功只靠卡片消失，远端刷新慢时用户以为没删掉。
    if (failed) {
      FushiToast.show(
        msg: t.remote_delete_failed,
        severity: ToastSeverity.error,
      );
    } else if (!supported) {
      FushiToast.show(
        msg: t.remote_delete_unsupported,
        severity: ToastSeverity.warning,
      );
    } else {
      FushiToast.show(
        msg: t.batch_delete_success_video(n: 1),
        severity: ToastSeverity.success,
      );
    }
    // 删成功才需要重取清单；失败时列表本就没变。forceRefresh 绕过远端库缓存 TTL，
    // 否则刚删掉的视频会在 TTL 内继续显示成幽灵卡片。
    if (!failed && supported) {
      // 该来源整库已变：全域失效（不止 videos——activity 槽不失效的话，首页
      // 时间轴 TTL 内继续显示已删条目的活动）。
      _remoteCache.invalidateSource(backend.remoteLibrarySourceId);
      setState(() {
        _remoteFuture = _loadRemoteVideos(forceRefresh: true);
      });
    }
  }

  /// 展示远端视频的基本元数据（标题 + 大小 + 字幕有无）。纯信息弹窗。
  ///
  /// UI 巡检 PR-4：此前只有「含字幕」一条且无字幕时正文整块为空（弹窗只剩标题，
  /// 像坏了）。补文件大小行（host 清单带 sizeBytes 时），字幕改为显式两态。
  void _showRemoteVideoInfo(RemoteVideoInfo video) {
    // BUG-1891：Jellyfin/Emby 的清单不再带 MediaSources（全库枚举里最贵的一段），
    // 文件大小与精确字幕轨改为**打开本弹窗时**按需取一次单条目详情。清单值先渲染，
    // 详情到了再原地补上——不让用户对着 spinner 等一次网络往返。互联/云盘清单本来
    // 就带全量字段、不实现该能力，走 null 分支，行为与补齐前一字不差。
    // 经 Object? 中转促成类型提升（同 video_fushi_page._pushRemotePlayback）：
    // RemoteVideoDetailFetch 是能力接口，不是 RemoteVideoSource 的子类型。
    final Object? source = _remoteSourceOf(video.id);
    final Future<RemoteVideoInfo>? detail =
        source is RemoteVideoDetailFetch && video.sizeBytes == null
        // 必须在这里就接住错误：FutureBuilder 要到下一帧才订阅，中间这段真空期
        // 里 future 若已失败，Dart 会把它当无人处理的异步错误抛进 Zone。
        ? source.remoteVideoDetail(video).catchError((Object e) {
            debugPrint('[home-video] remote video detail failed: $e');
            return video;
          })
        : null;
    showAppDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(video.title),
        content: FutureBuilder<RemoteVideoInfo>(
          future: detail,
          builder:
              (BuildContext context, AsyncSnapshot<RemoteVideoInfo> snapshot) {
                // 详情失败（网络/权限）就用清单值：信息弹窗不该因为补字段失败而报错。
                final RemoteVideoInfo shown = snapshot.data ?? video;
                final int? sizeBytes = shown.sizeBytes;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (sizeBytes != null && sizeBytes > 0)
                      Text(
                        t.remote_video_info_size(
                          size: formatRemoteVideoSize(sizeBytes),
                        ),
                      ),
                    Text(
                      shown.hasSubtitle
                          ? t.remote_video_info_has_subtitle
                          : t.remote_video_info_no_subtitle,
                    ),
                  ],
                );
              },
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(t.dialog_close),
          ),
        ],
      ),
    );
  }

  /// chip 上的档位名。「全部」态显示维度名（「系列」），因为 chip 要回答的是
  /// 「这个下拉管什么」；菜单项那边对同一档位显示的是「全部」，两处语义不同，
  /// 故三元只留在菜单项一侧，这里三个分支都可达。
  String _seriesFilterLabel(VideoSeriesFilter filter) => switch (filter) {
    VideoSeriesFilter.all => t.video_filter_series,
    VideoSeriesFilter.inSeries => t.video_filter_series_in,
    VideoSeriesFilter.standalone => t.video_filter_series_standalone,
  };

  String _mediaTypeFilterLabel(VideoMediaTypeFilter filter) => switch (filter) {
    VideoMediaTypeFilter.all => t.video_filter_media_type,
    VideoMediaTypeFilter.video => t.video_filter_media_type_video,
    VideoMediaTypeFilter.audio => t.video_filter_media_type_audio,
  };

  String _extrasFilterLabel(VideoExtrasFilter filter) => switch (filter) {
    VideoExtrasFilter.all => t.video_filter_extras,
    VideoExtrasFilter.main => t.video_filter_extras_main,
    VideoExtrasFilter.extras => t.video_filter_extras_only,
  };

  String _archiveFilterLabel(VideoArchiveFilter filter) => switch (filter) {
    VideoArchiveFilter.all => t.video_filter_archive,
    VideoArchiveFilter.present => t.video_filter_archive_present,
    VideoArchiveFilter.archived => t.video_filter_archive_only,
  };

  String _watchStatusFilterLabel(
    VideoWatchStatusFilter filter,
  ) => switch (filter) {
    VideoWatchStatusFilter.all => t.video_filter_watch_status,
    VideoWatchStatusFilter.unwatched => t.video_filter_watch_status_unwatched,
    VideoWatchStatusFilter.watching => t.video_filter_watch_status_watching,
    VideoWatchStatusFilter.completed => t.video_filter_watch_status_completed,
  };

  /// [part]：工具行行尾的「批量选择 / 排序」（[FushiTagFilterBarPart.actions]）
  /// 或工具行下方的标签 chip 段（[FushiTagFilterBarPart.tags]，无标签时零高度）。
  /// 两段同一组参数，批量选择按钮因此常驻在工具行里。
  Widget _buildTagFilterBar(
    List<BookTagRow> tags, {
    FushiTagFilterBarPart part = FushiTagFilterBarPart.tags,
    List<Widget> leadingChips = const <Widget>[],
  }) {
    return FushiTagFilterBar(
      tags: tags,
      part: part,
      leadingChips: leadingChips,
      onToggleFilter: _toggleFilter,
      onReorder: _reorderTags,
      selectionMode: _selectionMode,
      onToggleSelectionMode: _toggleSelectionMode,
      // 排序交互重设计层次 A：「排序方式」菜单（原「整理」按钮位置；整理页已删）。
      // 分组管理走批量「组合成合集」+ 合集详情页（改名/删除/移出成员/拖拽排集）。
      sortMode: _sortMode,
      sortModeLabel: _sortModeLabel,
      onSortModeChanged: _setSortMode,
      extraSections: <LibraryViewSection>[_gridColumnsSection()],
      onOpenViewSheet: libraryViewOptionsUseSheet(context)
          ? _openViewSheet
          : null,
      onTagsChanged: () => ref.invalidate(videoBookTagMapProvider),
      // AI 整理库（spec 2026-10-20 §10.1）：过 AI 模块门。
      onAiOrganize: isAiModuleEnabled(ref.read(appProvider).moduleVisibility)
          ? () => unawaited(_aiOrganizeVideos())
          : null,
    );
  }

  /// 「AI 整理」视频库（[onlyEntryKeys] 给「整理所选」用）。
  Future<void> _aiOrganizeVideos({Set<String>? onlyEntryKeys}) =>
      runLibraryOrganizeInteractive(
        context: context,
        appModel: ref.read(appProvider),
        domain: CollectionShelfDomain.video,
        onlyEntryKeys: onlyEntryKeys,
        onChanged: () {
          if (mounted) unawaited(_loadLibraryMaps());
        },
      );

  /// 多选「AI 整理所选」：选中的散视频 + 选中合集的成员。
  Future<void> _batchAiOrganize() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = ref.read(appProvider).database;
    final Set<String> keys = <String>{
      for (final String uid in _selectedLocalUids)
        '${MediaKind.video.dbValue}\u0000$uid',
    };
    for (final int id in _selectedCollectionIds) {
      for (final MediaCollectionItemRow m in await db.getCollectionItems(id)) {
        keys.add('${m.mediaType}\u0000${m.entryKey}');
      }
    }
    if (keys.isEmpty || !mounted) return;
    _exitSelectionMode();
    await _aiOrganizeVideos(onlyEntryKeys: keys);
  }

  String _sortModeLabel(ShelfSortMode mode) => switch (mode) {
    ShelfSortMode.recent => t.sort_recent_watched,
    ShelfSortMode.title => t.sort_title,
    ShelfSortMode.imported => t.sort_imported,
    ShelfSortMode.manual => t.sort_manual,
  };

  void _toggleFilter(int tagId) {
    final Set<int> next = Set<int>.from(ref.read(selectedTagIdsProvider));
    if (next.contains(tagId)) {
      next.remove(tagId);
    } else {
      next.add(tagId);
    }
    ref.read(selectedTagIdsProvider.notifier).state = next;
  }

  Future<void> _reorderTags(int oldIndex, int newIndex) async {
    final List<BookTagRow>? tags = ref.read(allTagsProvider).valueOrNull;
    if (tags == null) return;
    final List<BookTagRow> reordered = List<BookTagRow>.from(tags);
    final BookTagRow item = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, item);
    final List<int> orderedIds = reordered.map((BookTagRow t) => t.id).toList();
    final bool ok = await reorderTagsSafely(
      write: () => ref.read(appProvider).database.reorderTags(orderedIds),
    );
    if (!ok) return;
    ref.invalidate(allTagsProvider);
  }

  /// 空库引导去「导入」视图（快速导入 + 来源扫描根都在那）；与书 / 漫画 / 游戏
  /// 空态同一句引导词，全 app 只教一个入库位置。
  Widget _buildEmpty() {
    return FushiPlaceholderMessage(
      icon: FushiIcons.video,
      message: t.video_library_empty_source_hint,
      // Apple ContentUnavailable 式说明行：也可以直接拖放（M3E 不变）。
      detail: _VideoLibrarySkin.of(
        context,
      ).emptyStateDetail(dropHint: t.book_import_drop_hint),
      action: widget.onOpenSources == null
          ? null
          : FushiFilledButton.icon(
              onPressed: widget.onOpenSources,
              icon: const FushiIcon(Icons.library_add_outlined),
              label: Text(t.library_empty_go_import),
            ),
    );
  }

  /// 筛选空态。[hint] 非空时替换通用句——「全部视频」默认「非系列」档位筛空时
  /// 要告诉用户东西在系列页，而不是让人以为库空了（BUG-2835）。
  ///
  /// 2026-10 体验优化：通用句改用视频自己的 [t.video_library_filter_empty]
  /// （此前借书架的 `tag_no_books_for_filter`，文案说的是「书」），并给一个
  /// 「清除筛选」按钮一次性复位，不必逐个下拉找是哪一档把库筛空了。
  Widget _buildFilteredEmpty({String? hint}) {
    // 共享空状态（MD3 分组信息块 / Apple ContentUnavailableView），与库空态同族。
    return FushiPlaceholderMessage(
      key: const ValueKey<String>('home_video_filtered_empty'),
      icon: Icons.filter_list_off,
      message: hint ?? t.video_library_filter_empty,
      // 清除 = 复位到分区默认值；已经全在默认值（如「全部视频」默认「非系列」
      // 档筛空，hint 已指向系列页）时按钮按下去什么都不变，干脆不出。
      action: _hasAnyClearableFilter
          ? FushiOutlinedButton.icon(
              key: const ValueKey<String>('home_video_filters_clear'),
              onPressed: _clearAllFilters,
              icon: const FushiIcon(Icons.filter_alt_off_outlined),
              label: Text(t.library_filters_clear),
            )
          : null,
    );
  }

  /// 筛空态「清除筛选」有没有可清的东西：搜索词、偏离分区默认值的面板维度、
  /// 标签筛选三者任一。
  bool get _hasAnyClearableFilter =>
      _searchQuery.trim().isNotEmpty ||
      _hasActivePanelFilter ||
      ref.read(selectedTagIdsProvider).isNotEmpty;

  /// 一次性清空搜索词与全部筛选（年份 / 看完状态 / 系列归属 / 媒体类型 /
  /// 特典 / 来源 / 标签）。与 chip ✕、面板「清除全部」同一口径：每个维度回到
  /// **分区默认值**——系列归属回 [kDefaultVideoSeriesFilter]（「非系列」）而不是
  /// 「全部」（2026-10-14 用户拍板）。系列归属是唯一持久化的档位（BUG-2835），
  /// 经 [_setSeriesFilter] 同步写回偏好，否则下次进库又被旧档位筛空。标签筛选与
  /// 书架共享 [selectedTagIdsProvider]，库页语义上同属「当前筛选」，一并清空。
  void _clearAllFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _yearFilter = const VideoYearFilter.all();
      _watchStatusFilter = VideoWatchStatusFilter.all;
      _archiveFilter = VideoArchiveFilter.all;
      _mediaTypeFilter = VideoMediaTypeFilter.all;
      _extrasFilter = VideoExtrasFilter.all;
      _sourceFilter = null;
    });
    _setSpecFilters(const <VideoSpecFilter>{});
    if (ref.read(selectedTagIdsProvider).isNotEmpty) {
      ref.read(selectedTagIdsProvider.notifier).state = <int>{};
    }
    _setSeriesFilter(kDefaultVideoSeriesFilter);
  }

  /// 封面下方文字块的实际高度：材质库页统一的 [ShelfCardMeta]（标题一行 + 副行
  /// 一行 + 进度条），随文字缩放走。墙卡与横滚卡同高。
  ///
  /// 2026-10-25 库页材质定版：标题回到一行（与书架 / 游戏库同一文字块），原两行
  /// 标题（BUG-1184）放不下的全名照旧由 [ShelfTitleLine] 的溢出 tooltip 与长按
  /// 菜单看；进度条恒占位，同一行卡片高度一致。
  static double _videoCardTextBlock(BuildContext context) =>
      ShelfCardMeta.heightFor(context);

  /// 主页横卡文字块：与墙卡同一 [ShelfCardMeta]。
  static double _videoRowCardTextBlock(BuildContext context) =>
      _videoCardTextBlock(context);

  /// 媒体库墙 sliver（TODO-2486，随主 [CustomScrollView] 滚动）：**行高固定**
  /// （封面高 + 文字块）、恒竖卡（2:3 海报，合集卡与散卡同规格）的等宽网格；
  /// 合集卡在前、散卡在后的分区序不变（[cells] 已按此序拼好）。竖卡宽 =
  /// unifiedShelfCardLayout 卡宽（同 spacing 12），列数随之。
  ///
  /// 系列墙自 series-first 拆分后全员 forced 竖卡，旧 `SliverToBoxAdapter + Wrap`
  /// 形态只剩「每帧把几千个 cell 全部 build + layout」这一个效果——Jellyfin/Emby
  /// 大库进「系列」页直接卡死。[SliverGrid.builder] 只建视口内的 cell，几何与旧
  /// Wrap 逐像素相同（cell 宽 = 卡宽、间距 12、行高 = cellHeight）。
  Widget _buildVideoWallSliver(
    List<_VideoWallEntry> cells,
    EdgeInsetsGeometry padding,
    ({int columns, double cardWidth}) cardLayout, {
    List<String>? dragReorderKeys,
  }) {
    final ShellContentLayout layout = shellContentLayoutOf(context);
    if (layout != ShellContentLayout.grid) {
      return _buildVideoBlockSliver(
        cells,
        padding,
        layout,
        VideoCardOrientation.portrait,
        dragReorderKeys: dragReorderKeys,
      );
    }
    final double coverHeight = videoCoverHeightForPortraitWidth(
      cardLayout.cardWidth,
    );
    final double cellHeight = coverHeight + _videoCardTextBlock(context);
    return SliverPadding(
      padding: padding,
      sliver: _wrapVideoDragReorder(
        dragReorderKeys,
        SliverGrid.builder(
          itemCount: cells.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cardLayout.columns,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: cardLayout.cardWidth / cellHeight,
          ),
          itemBuilder: (BuildContext context, int index) =>
              FushiStaggeredEntrance(
                index: index,
                child: _videoDragReorderCell(
                  dragReorderKeys,
                  index,
                  cells[index].build(VideoCardOrientation.portrait, null),
                ),
              ),
        ),
      ),
    );
  }

  /// 库页布局为拼贴 / 规整色块时的墙（[SliverFushiCoverBlocks]）：同一份 cells、
  /// 同一套直拖重排包装，每格按色块尺寸档构造（[_VideoWallEntry.build] 的 block
  /// 参数）。错峰进场由 [SliverFushiCoverBlocks] 包。
  Widget _buildVideoBlockSliver(
    List<_VideoWallEntry> cells,
    EdgeInsetsGeometry padding,
    ShellContentLayout layout,
    VideoCardOrientation orientation, {
    List<String>? dragReorderKeys,
  }) {
    return SliverPadding(
      padding: padding,
      sliver: _wrapVideoDragReorder(
        dragReorderKeys,
        SliverFushiCoverBlocks(
          layout: layout,
          itemCount: cells.length,
          itemBuilder:
              (BuildContext context, int index, FushiCoverBlockSize size) =>
                  _videoDragReorderCell(
                    dragReorderKeys,
                    index,
                    cells[index].build(orientation, size),
                  ),
        ),
      ),
    );
  }

  /// 桌面直拖重排（[LibraryDragReorderScope]）包在常态网格外：卡与卡之间 = 重排，
  /// 合集卡正中 = 放进合集。[keys] 为 null（骨架）时原样返回。
  Widget _wrapVideoDragReorder(List<String>? keys, Widget grid) {
    if (keys == null) return grid;
    return LibraryDragReorderScope(
      enabled: _videoDragReorderable,
      onReorder: (int from, int to) => _onVideoDragReorder(keys, from, to),
      child: grid,
    );
  }

  /// 前 `keys.length` 格是可重排单元（其后是远端占位），包 [LibraryReorderCell]。
  Widget _videoDragReorderCell(List<String>? keys, int index, Widget card) =>
      keys != null && index < keys.length
      ? LibraryReorderCell(index: index, child: card)
      : card;

  /// “全部视频”固定 16:9 等宽网格。
  ///
  /// 这里的条目粒度是单个可播放视频，统一缩略图槽比比按图片朝向改变卡宽更利于
  /// 扫读。竖版海报仍由 [PortraitCoverImage] 的 `landscapeSlot` 路径完整显示并以
  /// 同图模糊垫底，不裁切、不变形。系列页继续走 [_buildVideoWallSliver] 的 2:3
  /// 竖卡墙，两种页面语义互不牵连。
  Widget _buildAllVideoGridSliver(
    List<_VideoWallEntry> cells,
    EdgeInsetsGeometry padding,
    ({int columns, double cardWidth}) cardLayout, {
    List<String>? dragReorderKeys,
  }) {
    final ShellContentLayout layout = shellContentLayoutOf(context);
    if (layout != ShellContentLayout.grid) {
      return _buildVideoBlockSliver(
        cells,
        padding,
        layout,
        VideoCardOrientation.landscape,
        dragReorderKeys: dragReorderKeys,
      );
    }
    final double coverHeight = cardLayout.cardWidth / kVideoLandscapeCardAspect;
    final double cellHeight = coverHeight + _videoCardTextBlock(context);
    return SliverPadding(
      padding: padding,
      sliver: _wrapVideoDragReorder(
        dragReorderKeys,
        SliverGrid.builder(
          itemCount: cells.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cardLayout.columns,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: cardLayout.cardWidth / cellHeight,
          ),
          itemBuilder: (BuildContext context, int index) =>
              FushiStaggeredEntrance(
                index: index,
                child: _videoDragReorderCell(
                  dragReorderKeys,
                  index,
                  cells[index].build(VideoCardOrientation.landscape, null),
                ),
              ),
        ),
      ),
    );
  }

  /// 合集长按菜单的封面图源，与合集卡同一优先级：自设封面 → 刮削到的作品海报
  /// → 按合集内顺序第一个有封面文件的本地成员。都没有时为 null（菜单不画封面）。
  ImageProvider? _collectionMenuCoverImage(
    MediaCollectionRow collection,
    List<String> memberUidOrder,
    List<VideoBookRow> library,
  ) {
    final ImageProvider? own = _collectionOwnCover(collection);
    if (own != null) return own;
    final ImageProvider? canonical = _canonicalCollectionPosterProvider(
      collection.id,
    );
    if (canonical != null) return canonical;
    final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
      for (final VideoBookRow b in library) b.bookUid: b,
    };
    for (final String uid in memberUidOrder) {
      final VideoBookRow? member = byUid[uid];
      if (member == null) continue;
      final ImageProvider? cover = _localCoverProvider(member);
      if (cover != null) return cover;
    }
    return null;
  }

  /// 合集封面卡长按/右键菜单（统一三库页合集菜单）：打开/重命名/标签/删除，动作
  /// 语义与合集详情页 AppBar 同源；删除支持「连同视频一起删」勾选（与详情页
  /// `onDeleteMembersMedia` 同一删除纪律）。
  ///
  /// [cover] / [title] 由打开菜单的那张卡传入，必须是它自己正在画的取图链与标题
  /// （BUG-4201：首页行卡 / 合集封面卡画的是含远端剧海报、远端成员封面的整条链和
  /// 刮削作品名，菜单此前另走一条只认本地成员的判据、标题固定合集名，纯远端合集
  /// 卡上有海报、菜单头部却空着）。没有卡可跟的入口（「管理合集」页）传 null，
  /// 退回 [_collectionMenuCoverImage] 与合集名。
  ///
  /// 取图是函数、菜单订阅 [_coverExistsRevision]：封面存在性在网络盘冷目录上要
  /// 异步探测好几秒，打开那一刻拿到的可能是 [kPendingCoverImage]；菜单是独立路由，
  /// page 的重建到不了它，探测落定后必须自己重取，否则头部永远停在加载态。
  ///
  /// [onContinue]：续播这部合集的下一集（与卡片单击同一目标）；给了时菜单主按钮
  /// 是「继续播放」、「全部集」排进主操作行（#4b）。[progressLabel] 写在头部。
  Future<void> _showCollectionContextMenu(
    MediaCollectionRow collection, {
    ImageProvider? Function()? cover,
    String? title,
    VoidCallback? onContinue,
    String? progressLabel,
  }) async {
    // 右键锚点只在同步派发期间可读：先取下来，下面 await 取成员后仍弹在指针处。
    final Offset? anchor = activeContextMenuAnchor;
    final VideoBookRepository repo = widget.repo;
    final AppModel appModel = ref.read(appProvider);
    final FushiDatabase db = appModel.database;
    // 「同时删除本地文件」二级勾选只在这个合集真有本机原件时才摆出来（成员全是
    // 远端流就没有文件可删，与单删 / 批删同一条「兑现不了就不显示」纪律）。判据
    // [videoBookHasLocalFiles] 要的是视频行本身，成员引用行只有 uid，故先取一遍库。
    final List<String> memberUidOrder = <String>[
      for (final MediaCollectionItemRow m in await db.getCollectionItems(
        collection.id,
      ))
        if (MediaKind.tryParse(m.mediaType) == MediaKind.video) m.entryKey,
    ];
    final Set<String> memberUids = memberUidOrder.toSet();
    final List<VideoBookRow> library = memberUids.isEmpty
        ? const <VideoBookRow>[]
        : await VideoLibraryProjection.of(db).rows();
    final bool anyLocalFile = library.any(
      (VideoBookRow b) =>
          memberUids.contains(b.bookUid) && videoBookHasLocalFiles(b),
    );
    // 原盘合集：菜单第一项「进入原盘菜单」，多张盘时展开成选盘子菜单（按盘号 /
    // 目录名排序，见 [collectDiscRefs]）。
    final List<DiscRef> discs = collectDiscRefs(<VideoBookRow>[
      for (final VideoBookRow b in library)
        if (memberUids.contains(b.bookUid)) b,
    ]);
    final ImageProvider? Function() coverOf =
        cover ??
        () => _collectionMenuCoverImage(collection, memberUidOrder, library);
    // 「移出媒体库」：合集里有从媒体服务器加入的作品（剧名合集）时才出。
    final Set<MediaServerLibraryWork> serverWorks = <MediaServerLibraryWork>{
      for (final VideoBookRow b in library)
        if (memberUids.contains(b.bookUid)) ?mediaServerWorkOfRow(b),
    };
    if (!mounted) return;
    return showCollectionContextDialog(
      context: context,
      anchor: anchor,
      db: db,
      collection: collection,
      resolveCoverImage: coverOf,
      coverRefresh: _coverExistsRevision,
      title: title,
      coverMaterial: ShelfCoverMaterial.glossyPoster,
      leadingListActions: <DialogListAction>[
        // 多选入口（设计稿 #video V2）：长按 / 右键合集卡 → 「选择」进入多选并
        // 整选这部合集。首页分区的横滚行没有可勾选的格，不给。
        if (_cardMenuOffersSelect)
          DialogListAction(
            label: t.batch_select,
            icon: FushiIcons.checklist,
            slot: ItemMenuSlot.primary,
            onPressed: () {
              if (!mounted) return;
              _enterSelectionWith(SelectionSlot.collection(collection.id));
            },
          ),
        if (discs.isNotEmpty)
          DialogListAction(
            label: t.video_disc_open_menu,
            icon: FushiIcons.toc,
            group: DialogActionGroup.content,
            onPressed: () => unawaited(
              openDiscSessionWithPicker(
                context: context,
                repo: repo,
                discs: discs,
                collectionId: collection.id,
                cover: _settledMenuCover(coverOf()),
              ),
            ),
          ),
      ],
      onOpenDetail: () => _openCollectionDetail(collection),
      onChanged: () {
        ref.invalidate(collectionTagMapProvider);
        ref.invalidate(filteredCollectionIdsProvider);
        _refresh();
      },
      onDeleteMembersMedia:
          (
            List<MediaCollectionItemRow> members,
            bool deleteLocalFiles,
            bool deleteStatistics,
          ) async {
            final List<String> uids = <String>[
              for (final MediaCollectionItemRow m in members)
                // 视频合集理论上只含 video 成员；混入的未知/跨域成员跳过不误删。
                if (MediaKind.tryParse(m.mediaType) == MediaKind.video)
                  m.entryKey,
            ];
            if (uids.isEmpty) return;
            // 必须走 [deleteVideoBooksWithDecision] 而不是裸仓库调用：勾了「删本地
            // 文件」时，删盘前要先让播放器放句柄（Windows 上不放就是 errno 32，
            // 用户看到「删除成功」而盘上一个文件没少）、把还在做种的文件在下载后端
            // 标 skip，删完再对账下载任务。这条纪律只存在于那一层。
            final VideoLibraryDeleteResult result =
                await deleteVideoBooksWithDecision(
                  repo: repo,
                  database: db,
                  pipeline:
                      appModel.downloadCenter.videoDownloadPipelineService,
                  bookUids: uids,
                  decision: DeleteDecision(
                    scope: DeleteScope.keepLocalOnly,
                    deleteLocalFiles: deleteLocalFiles,
                    deleteStatistics: deleteStatistics,
                  ),
                );
            reportVideoLibraryDeleteFailures(
              result,
              source: 'HomeVideoPage.deleteCollectionMembers',
            );
          },
      deleteMembersCheckboxLabel: t.delete_collection_also_videos,
      deleteMembersLocalFilesSubtitle: anyLocalFile
          ? t.delete_local_files_video_desc
          : null,
      deleteMembersStatisticsSubtitle: t.delete_statistics_video_desc,
      // 视频合集特有项：封面 / 重刮 / 批量字幕。
      //
      // 封面两项只给视频合集：书架与游戏库的合集入口是横排行头，根本没有封面槽，
      // 挂上去点了也看不出任何变化。「恢复默认」只在真有自有封面时出现——没有
      // 可恢复的东西就不该占一行菜单。
      extraListActions: <DialogListAction>[
        // 整部作品的默认内容语言：没有单独设置的集继承它。
        DialogListAction(
          label: t.book_language_action,
          icon: Icons.translate,
          group: DialogActionGroup.settings,
          onPressed: () => unawaited(
            pickCollectionContentLanguage(
              context: context,
              db: db,
              collectionId: collection.id,
              onChanged: _refresh,
            ),
          ),
        ),
        // 「删除文件，保留记录」：删掉这部合集在本机的原件，成员条目 / 封面 / 资料 /
        // 观看记录 / 合集本身都留着，标为已归档。还有可删原件的成员才出；已有归档成员
        // 时给「取消归档」。
        if (library.any(
          (VideoBookRow b) =>
              memberUids.contains(b.bookUid) && videoBookArchivable(b),
        ))
          DialogListAction(
            label: t.video_archive_action,
            icon: FushiIcons.bookmarks,
            slot: ItemMenuSlot.more,
            onPressed: () => unawaited(
              _confirmArchiveCollection(collection, memberUidOrder),
            ),
          ),
        if (library.any(
          (VideoBookRow b) =>
              memberUids.contains(b.bookUid) && b.archivedAt != null,
        ))
          DialogListAction(
            label: t.video_unarchive_action,
            icon: FushiIcons.undo,
            slot: ItemMenuSlot.more,
            onPressed: () => unawaited(_unarchiveVideos(memberUidOrder)),
          ),
        // 整部标记已看 / 未看：本地成员写库，媒体服务器成员同步到服务器。
        ...(() {
          final targets = _collectionWatchedTargets(collection.id, <String>{
            for (final VideoBookRow b in library) b.bookUid,
          }, memberUidOrder);
          if (targets.local.isEmpty && targets.remote.isEmpty) {
            return const <DialogListAction>[];
          }
          return <DialogListAction>[
            DialogListAction(
              label: t.item_menu_watched,
              group: DialogActionGroup.progress,
              icon: FushiIcons.check,
              slot: ItemMenuSlot.primary,
              onPressed: () => unawaited(
                _markWatched(
                  watched: true,
                  localUids: targets.local,
                  remoteIds: targets.remote,
                ),
              ),
            ),
            DialogListAction(
              label: t.collection_mark_all_unwatched,
              group: DialogActionGroup.progress,
              icon: FushiIcons.visibilityOff,
              onPressed: () => unawaited(
                _markWatched(
                  watched: false,
                  localUids: targets.local,
                  remoteIds: targets.remote,
                ),
              ),
            ),
          ];
        })(),
        // 整部加入收听（拍板台 oo_8_5z6Aw），按合集里的集序。
        if (_listenableMembers(memberUidOrder, library)
            case final List<VideoBookRow> members when members.isNotEmpty)
          DialogListAction(
            label: t.video_listen_action,
            icon: FushiIcons.audiobook,
            group: DialogActionGroup.content,
            onPressed: () => unawaited(_listenToVideos(members)),
          ),
        DialogListAction(
          label: t.collection_cover_set,
          icon: Icons.image_outlined,
          slot: ItemMenuSlot.edit,
          onPressed: () => _setCollectionCover(collection),
        ),
        if (_onlineCoverController != null)
          DialogListAction(
            label: t.video_cover_online_search,
            icon: Icons.image_search_outlined,
            slot: ItemMenuSlot.edit,
            onPressed: () => _setCollectionCoverOnline(collection),
          ),
        if (rootRegistry.tryResolveNullable(collection.coverPath)?.isNotEmpty ??
            false)
          DialogListAction(
            label: t.collection_cover_reset,
            icon: Icons.undo_outlined,
            slot: ItemMenuSlot.edit,
            onPressed: () => _resetCollectionCover(collection),
          ),
        DialogListAction(
          label: t.video_filename_organize_action,
          icon: Icons.drive_file_rename_outline,
          slot: ItemMenuSlot.edit,
          onPressed: () => _organizeCollectionFilenames(collection),
        ),
        // 工作台「字幕与刮削」（#4b）：字幕与刮削相关的动作收成一个入口。
        DialogWorkbenchAction(
          label: t.item_menu_video_workbench,
          icon: Icons.subtitles_outlined,
          onPressed: () {},
          children: <DialogListAction>[
            DialogListAction(
              label: t.video_jimaku_batch_title,
              icon: Icons.subtitles_outlined,
              group: DialogActionGroup.content,
              onPressed: () => _openCollectionSubtitles(collection),
            ),
            if (widget.scrapeTaskController != null)
              DialogListAction(
                label: t.collection_rescrape,
                icon: Icons.image_search,
                onPressed: () => _rescrapeCollection(collection),
              ),
            // 互联刮削（7a / 7b）：只在互联源上出现。
            if (_metadataBackend != null) ...<DialogListAction>[
              DialogListAction(
                label: t.remote_collection_scrape_on_host,
                icon: Icons.cloud_sync_outlined,
                onPressed: () => unawaited(_scrapeCollectionOnHost(collection)),
              ),
              if (widget.scrapeTaskController != null)
                DialogListAction(
                  label: t.remote_collection_scrape_push_to_host,
                  icon: Icons.cloud_upload_outlined,
                  onPressed: () =>
                      unawaited(_scrapeCollectionForHost(collection)),
                ),
            ],
          ],
        ),
        // 合集整体下载（#6）：只在有远端源时出现；成员全在本机时点了会明确提示
        // 「没有可下载的远端集」。
        if (_collectionRemoteContext() != null)
          DialogListAction(
            label: t.remote_collection_download_members,
            icon: Icons.cloud_download_outlined,
            group: DialogActionGroup.content,
            onPressed: () => unawaited(_downloadRemoteCollection(collection)),
          ),
        if (serverWorks.isNotEmpty)
          DialogListAction(
            label: t.video_online_library_remove,
            icon: FushiIcons.removeCircle,
            onPressed: () => unawaited(
              _removeMediaServerWorks(
                serverWorks,
                confirmTitle: t.video_online_library_remove,
              ),
            ),
          ),
      ],
      launchLabel: onContinue == null ? null : t.item_menu_continue_watching,
      onLaunch: onContinue,
      progressLabel: progressLabel,
    );
  }

  /// 合集右键「设置封面」：选图 → 落 `video_covers/collections/<id>.jpg` → 写
  /// `media_collections.cover_path` → 刷新。
  ///
  /// 合集封面在此之前**没有任何用户入口**：`coverPath` 只有在线刮削和番剧下载
  /// 导入器会写，`coverSource`（借哪个成员的图）更是只有导入器写。用户既改不了
  /// 也退不回，只能等刮削刮对。
  ///
  /// 手选的图不会被后续刮削顶掉：刮削覆盖判据是「coverPath 为空，或该文件是
  /// sidecar 登记表里 sha256 未变的生成产物」，手选图从不进那张登记表。
  Future<void> _setCollectionCover(MediaCollectionRow collection) async {
    final File? picked = await MediaCoverService.pickCoverImage();
    if (picked == null) return;
    await _applyCollectionCoverFile(collection, picked);
  }

  /// 本地选图与在线搜图共用的合集封面落盘 + 反馈。
  Future<void> _applyCollectionCoverFile(
    MediaCollectionRow collection,
    File picked,
  ) async {
    try {
      await MediaCoverService.applyCollectionCover(
        database: ref.read(appProvider).database,
        collectionId: collection.id,
        pickedPath: picked.path,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('video.setCollectionCover', e, stack);
      FushiToast.show(
        msg: videoScrapeMaintenanceText(e) ?? t.collection_cover_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    _refresh();
    FushiToast.show(
      msg: t.collection_cover_updated,
      severity: ToastSeverity.success,
    );
  }

  /// 合集右键「恢复默认封面」：清 `coverPath` + 回收那张图（与删合集共用同一套
  /// 受管文件账本回收），封面回落成员借用链 / canonical 海报。
  Future<void> _resetCollectionCover(MediaCollectionRow collection) async {
    await ref
        .read(appProvider)
        .database
        .updateMediaCollectionCoverPath(collection.id, null);
    _refresh();
  }

  /// 视频库「整理文件名」（反馈 ZDYNkAP3Ln）：按刮削资料改文件名（及同名字幕 /
  /// 元数据），做种的文件走下载引擎改名；预览、做种联动查不清时的提示、撤销都在
  /// [runVideoFilenameOrganize]。
  Future<void> _organizeVideoFilenames(List<String> bookUids) async {
    if (bookUids.isEmpty || !mounted) return;
    await runVideoFilenameOrganize(
      context,
      service: ref
          .read(appProvider)
          .downloadCenter
          .videoFilenameOrganizeService,
      bookUids: bookUids,
      onLibraryChanged: () async {
        if (mounted) _refresh();
      },
    );
  }

  /// 合集整体「整理文件名」：成员里的视频一次预览、一次确认。
  Future<void> _organizeCollectionFilenames(
    MediaCollectionRow collection,
  ) async {
    final FushiDatabase db = ref.read(appProvider).database;
    final List<String> uids = <String>[
      for (final MediaCollectionItemRow m in await db.getCollectionItems(
        collection.id,
      ))
        if (MediaKind.tryParse(m.mediaType) == MediaKind.video) m.entryKey,
    ];
    await _organizeVideoFilenames(uids);
  }

  /// 合集右键「重新刮削资料与封面」：手动指定作品身份 → 走 canonical 来源刮削
  /// 管线重刮这一个合集。
  ///
  /// 这个入口在 `1637876c64`（AniDB canonical 重构）里连同旧 TMDB 版
  /// `showCollectionScrapeDialog` 一起被删掉，理由是「在线元数据刮削统一从来源页
  /// 进入」。但来源页的作用域是**扫描根**，用户手上是**一个刮错的合集**，两者不
  /// 可互相替代——BUG-1662 当初补这个入口正是因为「想重刮某个合集」在库页是断头
  /// 路。这里按 canonical 管线接回来，不复活旧刮削路径。
  ///
  /// 三个必需事实（来源行 / 作品标题 / 稳定键）全部问计划器要
  /// （[planScrapeWorkForCollection]），与自动补刮、待确认队列同源；按
  /// `collection:<id>` 匹配，改过名或同名合集都不会认错。落库走
  /// [VideoSourceScrapeTaskController.rescrapeWorkWithLookup]——与批次内确认、
  /// 下载导入后的精确刮削共用同一条 `_store.apply`，不新开第二套绑定保存。
  Future<void> _rescrapeCollection(MediaCollectionRow collection) async {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (controller == null) return;
    final FushiDatabase db = ref.read(appProvider).database;
    final List<VideoPendingScrapeWork> planned =
        await planScrapeWorksForCollection(db, collection.id);
    if (!mounted) return;
    if (planned.isEmpty) {
      FushiToast.show(
        msg: t.collection_rescrape_not_planned,
        severity: ToastSeverity.info,
      );
      return;
    }
    // 合集在计划里对应多个独立作品（无集号的多片播放列表、目录合集）时不能默选
    // 第一个——猜错就把身份写到别的作品上。让用户选，而不是再给一句死胡同提示。
    final VideoPendingScrapeWork? chosen = planned.length == 1
        ? planned.single
        : await _pickCollectionScrapeWork(planned);
    if (chosen == null || !mounted) return;
    // 搜索种子：整个合集就是这一个作品时用合集名（成员标题可能是「S00E01」这种
    // 纯集号标签，拿它当种子等于让用户对着无意义的词搜）；合集里有多个作品时合
    // 集名描述的是整个播放列表，反而是选中成员自己的标题更贴。
    await _rescrapePlannedWork(
      controller,
      chosen,
      searchTitle: planned.length == 1 ? collection.name : chosen.work.title,
    );
  }

  /// 视频卡「重新刮削资料与封面」（BUG-2737）：独立电影不在任何合集里，合集菜单
  /// 那条入口够不着它，刮错了就只能整来源重刮。定位问计划器要包含这个视频的作品
  /// 单元（[planScrapeWorkForVideoBook]），之后与合集入口走同一条手动指定管线。
  Future<void> _rescrapeVideo(VideoBookRow book) async {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (controller == null) return;
    // 菜单以 unawaited 发起：定位阶段（读库 + 跑计划器）的异常在这里接住，不能
    // 变成无人处理的 Future 错误、让用户点完没有任何反馈。
    final VideoPendingScrapeWork? planned;
    try {
      planned = await planScrapeWorkForVideoBook(
        ref.read(appProvider).database,
        book.bookUid,
      );
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('video.rescrapeVideo.plan', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    if (planned == null) {
      FushiToast.show(
        msg: t.video_item_rescrape_not_planned,
        severity: ToastSeverity.info,
      );
      return;
    }
    await _rescrapePlannedWork(
      controller,
      planned,
      searchTitle: planned.work.title,
    );
  }

  /// 手动指定身份并重刮一个计划器作品单元：搜索弹窗 →
  /// [VideoSourceScrapeTaskController.rescrapeWorkWithLookup]。合集与单视频两个
  /// 入口共用，落库只有 `_store.apply` 这一条。
  Future<void> _rescrapePlannedWork(
    VideoSourceScrapeTaskController controller,
    VideoPendingScrapeWork chosen, {
    required String searchTitle,
  }) async {
    final VideoSourceScrapeConfirmationCandidate? candidate =
        await showVideoSourceScrapeManualBindingDialog(
          context: context,
          controller: controller,
          source: chosen.source,
          workTitle: searchTitle,
          workStableKey: chosen.work.stableKey,
        );
    if (candidate == null || !mounted) return;
    FushiToast.show(
      msg: t.collection_rescrape_started,
      severity: ToastSeverity.info,
    );
    try {
      await controller.rescrapeWorkWithLookup(
        source: chosen.source,
        workTitle: chosen.work.title,
        workStableKey: chosen.work.stableKey,
        lookup: candidate.lookup,
      );
    } on VideoSourceScrapeCancelled {
      // 用户在任务面板撤回了尚未执行的绑定，不是失败。
      return;
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('video.rescrapeWork', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: videoScrapeMaintenanceText(e) ?? t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    _refresh();
  }

  /// 合集详情页「TMDB 集编排」：选一套 TMDB 备选排序（或选回默认）决定这部剧的
  /// 季集划分（Shoko `PreferredAlternateOrderingID`）。三样事实同样问计划器要，
  /// 写排序 + 重刮都在 [chooseVideoTmdbOrdering] 里，与 [_rescrapeCollection]
  /// 共用同一条 `rescrapeWorkWithLookup` 管线。
  Future<void> _chooseTmdbOrdering(MediaCollectionRow collection) async {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (controller == null) return;
    final FushiDatabase db = ref.read(appProvider).database;
    final VideoMetadataWorkRow? work = await db
        .getVideoMetadataWorkByCollection(collection.id);
    if (!mounted) return;
    if (work == null) {
      FushiToast.show(
        msg: t.collection_tmdb_ordering_unavailable,
        severity: ToastSeverity.info,
      );
      return;
    }
    final List<VideoPendingScrapeWork> planned =
        await planScrapeWorksForCollection(db, collection.id);
    if (!mounted) return;
    if (planned.isEmpty) {
      FushiToast.show(
        msg: t.collection_rescrape_not_planned,
        severity: ToastSeverity.info,
      );
      return;
    }
    // 备选排序（episode group）是**合集级剧集单元**的事：计划器把合集拆成 N 个
    // `book:<uid>` 成员单元时（BUG-2433），每个成员各是一部作品，没有「这部剧
    // 的季集划分」可选——这时拿合集级 work.id 去写分组锁、再按成员 stableKey
    // 重刮，会把合集的 TMDB 身份静默写到成员单元上。
    final VideoPendingScrapeWork? chosen = planned
        .where((VideoPendingScrapeWork u) => u.work.collection != null)
        .firstOrNull;
    if (!mounted) return;
    if (chosen == null) {
      FushiToast.show(
        msg: t.collection_tmdb_ordering_unavailable,
        severity: ToastSeverity.info,
      );
      return;
    }
    bool changed = false;
    try {
      changed = await chooseVideoTmdbOrdering(
        context: context,
        database: db,
        controller: controller,
        source: chosen.source,
        workTitle: chosen.work.title,
        workStableKey: chosen.work.stableKey,
        workId: work.id,
      );
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('video.chooseTmdbOrdering', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: videoScrapeMaintenanceText(e) ?? t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (changed && mounted) _refresh();
  }

  /// 合集在刮削计划里对应多个独立作品时，让用户选一个重刮（BUG-2433）。
  ///
  /// 取消返回 null。列表项标题就是计划器给出的作品标题，与待确认队列、批次刮削
  /// 里看到的是同一份作品定义——用户在这里选的和系统在别处认的是同一个东西。
  Future<VideoPendingScrapeWork?> _pickCollectionScrapeWork(
    List<VideoPendingScrapeWork> works,
  ) => showAppDialog<VideoPendingScrapeWork>(
    context: context,
    builder: (BuildContext context) => FushiSimpleDialog(
      title: Text(t.collection_rescrape_pick_work),
      children: <Widget>[
        for (final VideoPendingScrapeWork entry in works)
          FushiSimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(entry),
            child: Text(entry.work.title),
          ),
      ],
    ),
  );

  /// 合集右键「为合集获取字幕」：与合集详情页 AppBar 同一 [SubtitleWorkbenchPage]
  /// （合集作用域：绑定 AniList 系列 → 统一来源 → 逐集拉最佳字幕）。collection 行重取一次拿最新
  /// anilistId 快照作对话框初值；无本地视频成员时无从拉取，给可见提示而不是静默返回
  /// （避免菜单关闭后静默无响应）。
  Future<void> _openCollectionSubtitles(MediaCollectionRow collection) async {
    final FushiDatabase db = ref.read(appProvider).database;
    final List<VideoBookRow> members = await db.getCollectionVideoBooks(
      collection.id,
    );
    final MediaCollectionRow fresh =
        await db.getMediaCollectionById(collection.id) ?? collection;
    // 分季与合集详情页同口径（手动分栏 / 手动季集指定优先）。
    final Map<String, String> sectionKeys =
        await loadCollectionSubtitleSectionKeys(db, members);
    if (!mounted) return;
    if (members.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.video_collection_no_local_member)),
      );
      return;
    }
    final String saveDir = (await AppPaths.videoSubtitlesDirectory()).path;
    if (!mounted) return;
    await SubtitleWorkbenchPage.open(
      context,
      host: AppSubtitleWorkbenchHost(ref.read(appProvider)),
      saveDirectory: saveDir,
      collection: SubtitleCollectionSpec(
        collection: fresh,
        members: members,
        sectionKeys: sectionKeys,
      ),
      initialScope: SubtitleWorkbenchScope.collection,
    );
  }

  /// 详情页的远端上下文（BUG-1704）：合集清单是跨端 union，客户端本地的成员行里必然
  /// 有「只在 host 上」的集。库页早就把它们混排成远端占位卡了，详情页拿同一份清单
  /// （共享 [RemoteLibraryCache]，TTL 内不打网络）、同一条鉴权封面链、同一个流播入口
  /// ——否则用户在库页看得见合集、点进去却是「合集为空」。
  ///
  /// 成员经 [_readRemoteVideosByIds] 取：只问合集缺的那几个 id，打开合集不等整库
  /// 清单。整份清单仍只能经 [_readRemoteVideoList]（BUG-1891 止血闸门的唯一入口）：
  /// 此前这里直接 `_remoteCache.read(fetch:)`，Jellyfin/Emby 关掉「自动列出」的大库
  /// 用户点进任意含远端成员的合集，TTL 一过照样触发整台服务器的全库递归枚举。
  ///
  /// 远端来源可以多个并存（反馈 k5Ey2AglAf）：成员向每个来源各问一次、按来源优先级
  /// 合并，每一集配着查到它的来源开播 / 取封面 / 标记已看 / 下载。
  ///
  /// 没有远端源（未启用互联 / 未配对 / 关掉「显示远端条目」）→ null = 纯本地视图。
  CollectionRemoteContext? _collectionRemoteContext() {
    final List<RemoteVideoSource> sources = _remoteVideoSources;
    if (sources.isEmpty || !_shouldLoadRemoteVideos) return null;
    RemoteDiscActions? discActions;
    for (final RemoteVideoSource source in sources) {
      discActions ??= _remoteDiscActions(source);
    }
    return CollectionRemoteContext(
      loadRemoteMembers: (List<String> ids) async {
        final List<RemoteVideoSourceListing> listings =
            await _loadCollectionMembersFromSources(sources, ids);
        final MergedRemoteVideos merged = mergeRemoteVideoListings(listings);
        _lookedUpRemoteOwners.addAll(merged.owners);
        // BUG-4303 / BUG-4436：与库页同一口径（[withLocalRemoteVideoPositions]）。
        return _withRemoteVideoPositions(merged.videos, merged.owners);
      },
      openEpisode:
          (RemoteVideoInfo episode, List<RemoteVideoInfo> members, int index) =>
              unawaited(
                _openRemote(
                  episode,
                  collectionMembers: members,
                  startIndex: index,
                ),
              ),
      coverFetcherFor: (RemoteVideoInfo video) =>
          remoteCoverFetcherFor(_liveClientOf(video.id)),
      downloadMembers: _downloadRemoteMembers,
      // 详情页每集的下载进度 / 失败角标从这里取任务快照（页内不取 provider）。
      downloads: ref.read(interconnectDownloadManagerProvider),
      scrapeOnHost: _metadataBackend == null ? null : _scrapeCollectionOnHost,
      scrapeForHost:
          _metadataBackend == null || widget.scrapeTaskController == null
          ? null
          : _scrapeCollectionForHost,
      chooseTmdbOrderingOnHost: _metadataBackend == null
          ? null
          : _chooseTmdbOrderingOnHost,
      deleteLocalCopy: _deleteDownloadedLocalCopy,
      discActions: discActions,
      playedMarkFor: (String id) =>
          remoteVideoPlayedMarkOf(_remoteSourceOf(id)),
      onPlayedMarked: () {
        for (final RemoteVideoSource source in sources) {
          _remoteCache.invalidateSource(source.remoteLibrarySourceId);
        }
      },
      mediaServerFor: (String id) => mediaServerBrowserOf(_remoteSourceOf(id)),
    );
  }

  /// 合集详情的远端成员：每个来源各问一次（[_readRemoteVideosByIds]），与库页同一道
  /// 删除墓碑过滤——先读墓碑、再取成员（顺序见 loadPendingRemoteDeletionKeys），详情页
  /// 不出已「从所有设备删除」的集。一个来源失败只丢它的成员；全部失败才抛（详情页
  /// 按失败态处理）。
  Future<List<RemoteVideoSourceListing>> _loadCollectionMembersFromSources(
    List<RemoteVideoSource> sources,
    List<String> ids,
  ) async {
    Object? firstError;
    StackTrace? firstStack;
    final List<RemoteVideoSourceListing?> listings =
        await Future.wait(<Future<RemoteVideoSourceListing?>>[
          for (final RemoteVideoSource source in sources)
            () async {
              try {
                final Set<String> deleted = await _pendingRemoteVideoDeletions(
                  source,
                );
                return RemoteVideoSourceListing(
                  source: source,
                  videos: filterOutLocallyDeletedRemoteVideos(
                    remote: peerPlayableRemoteVideos(
                      await _readRemoteVideosByIds(source: source, ids: ids),
                    ),
                    deletedKeys: deleted,
                  ),
                );
              } on Exception catch (e, stack) {
                debugPrint(
                  '[home-video] collection members from '
                  '${source.remoteLibrarySourceId} failed: $e',
                );
                firstError ??= e;
                firstStack ??= stack;
                return null;
              }
            }(),
        ]);
    final List<RemoteVideoSourceListing> ok = <RemoteVideoSourceListing>[
      for (final RemoteVideoSourceListing? l in listings) ?l,
    ];
    if (ok.isEmpty && firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
    return ok;
  }

  /// 远端原盘（第二期）：只有互联 host 能把一张盘按目录共享出来；它同时是视频遥控
  /// 的对端，「在 PC 上打开」走同一台 host 的遥控通道。
  RemoteDiscActions? _remoteDiscActions(RemoteVideoSource source) {
    if (source is! RemoteDiscShareSource) return null;
    final RemoteDiscShareSource discs = source as RemoteDiscShareSource;
    final SyncRepository repository = SyncRepository(appModelNoUpdate.database);
    Future<VideoRemoteClient?> hostClient() async {
      final InterconnectSyncBackend? host = interconnectHostOf(source);
      if (host == null) return null;
      final String identity = await host.connectedHostIdentity();
      final FushiClientUrl? peer = await interconnectHostPeerForHost(
        repository,
        identity,
      );
      return peer == null
          ? null
          : VideoRemoteClient(
              repository: repository,
              peer: peer,
              hostKey: identity,
            );
    }

    final InterconnectSyncBackend? interconnect = interconnectHostOf(source);
    return RemoteDiscActions(
      openShare: discs.openRemoteDiscShare,
      readFile: discs.readRemoteDiscFile,
      // 会话里的 title 由 host 本地裁音频（clipaudio；库里没有行的 title 带 discTitle）。
      fetchTitleAudio: interconnect == null
          ? null
          : (
              RemoteDiscHostTitle title,
              File dest, {
              required int startMs,
              required int endMs,
              int? audioStreamIndex,
              int? audioStreamCount,
            }) => interconnect.getRemoteVideoAudioClip(
              title.videoId,
              dest,
              startMs: startMs,
              endMs: endMs,
              discTitle: title.discTitle,
              audioStreamIndex: audioStreamIndex,
              audioStreamCount: audioStreamCount,
            ),
      hostCanOpenDisc: () async {
        final VideoRemoteClient? client = await hostClient();
        return client != null && await hostCanOpenDiscMenu(client);
      },
      openOnHost: (String videoId) async {
        final VideoRemoteClient? client = await hostClient();
        if (client == null) {
          throw const VideoRemoteError(VideoRemoteError.unreachableCode);
        }
        await openDiscOnHost(client, videoId);
      },
    );
  }

  /// 删掉一集**从配对设备下载到本机的副本**（反馈 _sZllpFQWm / BUG-3698：iPad 上
  /// 找不到删下载副本的地方）。
  ///
  /// 落地是 [deleteDownloadedPeerVideoCopy]（删前核对这一行确实是下载副本，BUG-6294），
  /// 与媒体库删除链的差别只有两点：
  /// - 只删本机（[DeleteScope.keepLocalOnly]）：对端的原片一个字节都不碰；
  /// - **合集成员行保留**（`removeFromCollections: false`）：成员行的 entryKey 就是
  ///   对端 id，留着它这一集就退回远端集，可再流播 / 再下载；按默认把它从合集里
  ///   摘掉，这一集会从详情页整个消失，合集只剩这一集时还会被连带自删。
  Future<bool> _deleteDownloadedLocalCopy(VideoBookRow row) async {
    final FushiDestructiveConfirmResult? confirmed =
        await showAppDialog<FushiDestructiveConfirmResult>(
          context: context,
          builder: (_) => FushiDestructiveConfirmDialog(
            title: t.collection_episode_local_copy_delete,
            message: t.collection_episode_local_copy_delete_confirm(
              title: row.title,
            ),
          ),
        );
    if (confirmed == null || !mounted) return false;
    final AppModel appModel = ref.read(appProvider);
    final VideoLibraryDeleteResult result;
    try {
      result = await deleteDownloadedPeerVideoCopy(
        repo: widget.repo,
        database: appModel.database,
        pipeline: appModel.downloadCenter.videoDownloadPipelineService,
        bookUid: row.bookUid,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('HomeVideoPage.deleteLocalCopy', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.video_library_delete_failed(reason: '$e'),
          severity: ToastSeverity.error,
        );
      }
      return false;
    }
    if (mounted) _refreshAfterTagChange();
    reportVideoLibraryDeleteFailures(
      result,
      source: 'HomeVideoPage.deleteLocalCopy',
    );
    final bool deleted = result.deleted > 0;
    if (deleted) {
      FushiToast.show(
        msg: t.collection_episode_local_copy_deleted,
        severity: ToastSeverity.success,
      );
    }
    return deleted;
  }

  /// TMDB 备选排序在 host 上选：列表从 host 拿（host 的 TMDB 配置 / 网络），选定
  /// 后 host 写行 + 锁 + 重刮，回传 entry 落本地镜像（与 7a 同一收尾）。
  Future<void> _chooseTmdbOrderingOnHost(MediaCollectionRow collection) async {
    final InterconnectSyncBackend? backend = _metadataBackend;
    if (backend == null) return;
    VideoMetadataWorkKey key = _metadataKeyOf(collection);
    try {
      var listed = await backend.listRemoteVideoMetadataEpisodeGroups(key: key);
      if (listed.conflict?.conflict == VideoMetadataConflict.ambiguousWork) {
        if (!mounted) return;
        final VideoMetadataWorkKey? picked = await _pickRemoteWorkKey(
          listed.conflict!.ambiguousWorks,
        );
        if (picked == null) return;
        key = picked;
        listed = await backend.listRemoteVideoMetadataEpisodeGroups(key: key);
      }
      final VideoMetadataEpisodeGroupListing? listing = listed.listing;
      if (!mounted) return;
      if (listing == null) {
        await _finishRemoteMetadataWrite(listed.conflict!);
        return;
      }
      if (listing.groups.isEmpty && listing.current == null) {
        FushiToast.show(
          msg: t.collection_tmdb_ordering_none,
          severity: ToastSeverity.info,
        );
        return;
      }
      final VideoTmdbOrderingChoice? choice = await showVideoTmdbOrderingPicker(
        context: context,
        groups: listing.groups,
        initial: listing.current,
      );
      if (choice == null || !mounted) return;
      FushiToast.show(
        msg: t.collection_tmdb_ordering_saved,
        severity: ToastSeverity.info,
      );
      await _finishRemoteMetadataWrite(
        await backend.setRemoteVideoMetadataEpisodeGroup(
          key: key,
          groupId: choice.groupId,
        ),
      );
    } on RemoteVideoMetadataUnsupported {
      if (!mounted) return;
      FushiToast.show(
        msg: t.remote_collection_scrape_unavailable,
        severity: ToastSeverity.warning,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('video.chooseTmdbOrderingOnHost', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  // ── 互联刮削元数据（7a / 7b）────────────────────────────────────────────
  // `docs/specs/2026-09-12-interconnect-scrape-metadata.md` §3。

  /// 元数据端点只在互联 backend 上有；云盘源没有。
  InterconnectSyncBackend? get _metadataBackend =>
      _firstRemoteSourceOf<InterconnectSyncBackend>();

  static VideoMetadataWorkKey _metadataKeyOf(MediaCollectionRow collection) =>
      VideoMetadataWorkKey.collection(
        name: collection.name,
        collectionType: collection.collectionType,
      );

  /// 7a：候选搜索与重刮都在 host 上跑（host 自己的 provider / 主源 / 资料语言），
  /// 客户端只负责让用户选身份，回来把 host 落好的作品条目落进本地并刷新。
  Future<void> _scrapeCollectionOnHost(MediaCollectionRow collection) async {
    final InterconnectSyncBackend? backend = _metadataBackend;
    if (backend == null) return;
    VideoMetadataWorkKey key = _metadataKeyOf(collection);
    final VideoSourceScrapeConfirmationCandidate? candidate =
        await showVideoMetadataCandidateSearchDialog(
          context: context,
          workTitle: collection.name,
          search: (String query) async =>
              <VideoSourceScrapeConfirmationCandidate>[
                for (final VideoMetadataCandidateEntry c
                    in await backend.searchRemoteVideoMetadataCandidates(
                      key: key,
                      query: query,
                    ))
                  VideoSourceScrapeConfirmationCandidate(
                    lookup: c.lookup,
                    work: c.work,
                  ),
              ],
        );
    if (candidate == null || !mounted) return;
    FushiToast.show(
      msg: t.collection_rescrape_started,
      severity: ToastSeverity.info,
    );
    try {
      VideoMetadataWriteResult result = await backend
          .requestRemoteVideoMetadataScrape(key: key, lookup: candidate.lookup);
      // BUG-2433 同款：合集在 host 计划里是 N 个独立作品时让用户选，不默选第一个。
      if (result.conflict == VideoMetadataConflict.ambiguousWork) {
        if (!mounted) return;
        final VideoMetadataWorkKey? picked = await _pickRemoteWorkKey(
          result.ambiguousWorks,
        );
        if (picked == null) return;
        key = picked;
        result = await backend.requestRemoteVideoMetadataScrape(
          key: key,
          lookup: candidate.lookup,
        );
      }
      await _finishRemoteMetadataWrite(result);
    } on RemoteVideoMetadataUnsupported {
      if (!mounted) return;
      FushiToast.show(
        msg: t.remote_collection_scrape_unavailable,
        severity: ToastSeverity.warning,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('video.scrapeCollectionOnHost', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  /// 7b：本机刮削链搜候选、拉完整资料，再 PUT 到 host（host 字段锁保留旧值；
  /// host 已绑不同身份时先问用户是否替换——手动指定 ID 不静默换源）。
  Future<void> _scrapeCollectionForHost(MediaCollectionRow collection) async {
    final InterconnectSyncBackend? backend = _metadataBackend;
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (backend == null || controller == null) return;
    final VideoMetadataWorkKey key = _metadataKeyOf(collection);
    final VideoSourceScrapeConfirmationCandidate? candidate =
        await showVideoSourceScrapeManualBindingDialog(
          context: context,
          controller: controller,
          workTitle: collection.name,
        );
    if (candidate == null || !mounted) return;
    FushiToast.show(
      msg: t.collection_rescrape_started,
      severity: ToastSeverity.info,
    );
    try {
      final VideoMetadataWork work =
          await controller.fetchWorkForLookup(candidate.lookup) ??
          candidate.work;
      VideoMetadataWriteResult result = await backend.putRemoteVideoMetadata(
        key: key,
        lookup: candidate.lookup,
        work: work,
      );
      if (result.conflict == VideoMetadataConflict.identity) {
        final VideoMetadataLookup? current = result.currentLookup;
        if (!mounted) return;
        final bool? replace = await showAppDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => FushiAlertDialog(
            title: Text(collection.name),
            content: Text(
              t.remote_collection_scrape_identity_conflict(
                provider: current == null
                    ? '?'
                    : videoMetadataShortLabel(current.provider.name),
                id: current?.externalId ?? '?',
              ),
            ),
            actions: <Widget>[
              FushiTextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(t.dialog_cancel),
              ),
              FushiTextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(t.dialog_replace),
              ),
            ],
          ),
        );
        if (replace != true) return;
        result = await backend.putRemoteVideoMetadata(
          key: key,
          lookup: candidate.lookup,
          work: work,
          replaceIdentity: true,
        );
      }
      await _finishRemoteMetadataWrite(result);
    } on RemoteVideoMetadataUnsupported {
      if (!mounted) return;
      FushiToast.show(
        msg: t.remote_collection_scrape_unavailable,
        severity: ToastSeverity.warning,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('video.scrapeCollectionForHost', e, stack);
      if (!mounted) return;
      FushiToast.show(
        msg: t.collection_rescrape_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  /// host 写操作的收尾：成功则把 host 回传的作品条目落本地（客户端立刻看到，
  /// 不等下一轮同步）并刷新；可解释拒绝给对应提示。
  Future<void> _finishRemoteMetadataWrite(
    VideoMetadataWriteResult result,
  ) async {
    final VideoMetadataWorkEntry? entry = result.entry;
    if (entry != null) {
      final RemoteVideoMetadataApplyResult applied =
          await applyRemoteVideoMetadata(
            ref.read(appProvider).database,
            <VideoMetadataWorkEntry>[entry],
          );
      if (!mounted) return;
      _refresh();
      // 本地被跳过（本地资料不比 host 旧 / 清理中）时不谎报「已更新」。
      FushiToast.show(
        msg: applied.applied > 0
            ? t.remote_collection_scrape_done
            : t.collection_rescrape_not_planned,
        severity: ToastSeverity.info,
      );
      return;
    }
    if (!mounted) return;
    FushiToast.show(
      msg: result.conflict == VideoMetadataConflict.notPlanned
          ? t.remote_collection_scrape_failed
          : t.collection_rescrape_failed,
      severity: ToastSeverity.error,
    );
  }

  /// host 报合集对应多个作品单元时让用户选一个（标题取远端清单里该 bookUid 的
  /// 标题，取不到退回 bookUid）。
  Future<VideoMetadataWorkKey?> _pickRemoteWorkKey(
    List<VideoMetadataWorkKey> works,
  ) async {
    // 作品单元是 host 报的，标题也只问 host（[_metadataBackend]）的清单。
    final RemoteVideoSource? source = _metadataBackend;
    final Map<String, String> titles = <String, String>{};
    if (source != null) {
      try {
        // 与库页同一入口（闸门 / TTL / 媒体服务器落盘清单都在那里判一次）。
        for (final RemoteVideoInfo v in await _readRemoteVideoListNow(source)) {
          titles[v.id] = v.title;
        }
      } on Exception catch (_) {
        // 取不到标题就显示 bookUid，不阻断选择。
      }
    }
    if (!mounted) return null;
    return showAppDialog<VideoMetadataWorkKey>(
      context: context,
      builder: (BuildContext context) => FushiSimpleDialog(
        title: Text(t.remote_collection_scrape_pick_work),
        children: <Widget>[
          for (final VideoMetadataWorkKey k in works)
            FushiSimpleDialogOption(
              onPressed: () => Navigator.pop(context, k),
              child: Text(titles[k.bookUid] ?? k.bookUid ?? k.toString()),
            ),
        ],
      ),
    );
  }

  /// 打开合集详情页（Jellyfin 式）。有序成员从 [FushiDatabase.getCollectionItems] 解析，
  /// 点某集经 playlistCollectionId 进播放器带剧集面板/上下集/连播；写库后重载库页。
  /// 「管理合集」页：视频库的全部合集，行动作复用本页的合集详情与合集菜单。
  void _openCollectionManagement() {
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => CollectionManagementPage(
          database: ref.read(appProvider).database,
          domain: CollectionShelfDomain.video,
          onOpenCollection: _openCollectionDetail,
          onShowCollectionMenu: _showCollectionContextMenu,
          displayCounts: _collectionDisplayCounts,
        ),
      ),
    );
  }

  void _openCollectionDetail(MediaCollectionRow collection) {
    final VideoBookRepository repo = widget.repo;
    final FushiDatabase db = ref.read(appProvider).database;
    final CollectionRemoteContext? remote = _collectionRemoteContext();
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => VideoWorkDetailPage(
          database: db,
          videoSpecs: ref.read(videoSpecsProvider),
          repository: repo,
          workRef: VideoWorkRef.collection(collection.id),
          onChanged: _refresh,
          remote: remote,
          collectionAiSettings:
              isAiModuleEnabled(ref.read(appProvider).moduleVisibility)
              ? ref.read(preferencesRepositoryProvider)
              : null,
          onDeleteMembersMedia:
              (
                List<VideoBookRow> members,
                bool deleteLocalFiles,
                bool deleteStatistics,
              ) async {
                if (members.isEmpty) return;
                // 与库页右键同一条删除纪律（先放句柄 / 标 skip，再删盘，删完对账）。
                final VideoLibraryDeleteResult result =
                    await deleteVideoBooksWithDecision(
                      repo: repo,
                      database: db,
                      pipeline: ref
                          .read(appProvider)
                          .downloadCenter
                          .videoDownloadPipelineService,
                      bookUids: members.map((VideoBookRow m) => m.bookUid),
                      decision: DeleteDecision(
                        scope: DeleteScope.keepLocalOnly,
                        deleteLocalFiles: deleteLocalFiles,
                        deleteStatistics: deleteStatistics,
                      ),
                    );
                reportVideoLibraryDeleteFailures(
                  result,
                  source: 'VideoWorkDetailPage.deleteCollectionMembers',
                );
              },
          deleteMembersLocalFilesSubtitle: t.delete_local_files_video_desc,
          deleteMembersStatisticsSubtitle: t.delete_statistics_video_desc,
          // 详情页的「重新刮削资料与封面」：controller 归 HomePage，注入库页同一
          // 条实现，合集语境下的重刮不再是断头路（BUG-1662 入口的 canonical 复位）。
          onRescrapeCollection: widget.scrapeTaskController == null
              ? null
              : _rescrapeCollection,
          onChooseTmdbOrdering: widget.scrapeTaskController == null
              ? null
              : _chooseTmdbOrdering,
          onPickOnlineCover: _onlineCoverController == null
              ? null
              : _pickOnlineCollectionCoverFile,
          // 单集菜单「整理文件名」（ZDYNkAP3Ln）：与库页同一条实现。
          onOrganizeFilenames: _organizeVideoFilenames,
          onPickBanner: _pickVideoBanner,
        ),
      ),
    );
  }

  void _openBookWorkDetail(VideoBookRow book) {
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => VideoWorkDetailPage(
          database: ref.read(appProvider).database,
          videoSpecs: ref.read(videoSpecsProvider),
          repository: widget.repo,
          workRef: VideoWorkRef.book(book.bookUid),
          onChanged: _refresh,
          onPickBanner: _pickVideoBanner,
        ),
      ),
    );
  }

  /// 单视频卡。[playlistCollectionId] 非空 = 卡在合集横排行里（UI v2 Phase C），
  /// 点击直接从该集进播放器并带剧集面板/上下集/连播。
  ///
  /// [selectable]（默认 true）= 该卡在多选态可单独勾选。块2：合集横排行里的成员卡
  /// 传 false——多选态不画勾选框、不可单独勾（整合集由行头勾选框选中），点击照常开播。
  Widget _buildCard(
    VideoBookRow book, {
    int? playlistCollectionId,
    bool selectable = true,
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    VoidCallback? onTapOverride,
    ImageProvider? Function()? coverOverride,
    FushiCoverBlockSize? block,
  }) => WorkKindsBadgeOverlay.entry(
    database: ref.read(appProvider).database,
    endpoint: (kind: MediaLinkKind.videoEpisode, key: book.bookUid),
    enabled: !_selectionMode && !_reordering,
    onPressed: _showWorkLinks,
    child: MediaNsfwCoverScope(
      target: MediaNsfwTarget.video(book.bookUid),
      child: _buildCardInner(
        book,
        playlistCollectionId: playlistCollectionId,
        selectable: selectable,
        orientation: orientation,
        onTapOverride: onTapOverride,
        coverOverride: coverOverride,
        block: block,
      ),
    ),
  );

  Widget _buildCardInner(
    VideoBookRow book, {
    int? playlistCollectionId,
    bool selectable = true,
    VideoCardOrientation orientation = VideoCardOrientation.portrait,
    VoidCallback? onTapOverride,
    ImageProvider? Function()? coverOverride,
    FushiCoverBlockSize? block,
  }) {
    // [coverOverride] 是取图函数：卡片这一轮画它取到的图源，菜单在探测落定后
    // 还要重取（见 [_showVideoMenu]）。
    final ImageProvider? override = coverOverride?.call();
    final bool landscapeSlot = orientation == VideoCardOrientation.landscape;
    // 已归档：原件删了、记录与封面留作纪念。封面褪成灰调，副行打头写「已归档」并挂
    // 图标；不探文件规格、不出「继续播放」。
    final bool archived = book.archivedAt != null;
    final Widget liveCover = override != null
        ? PortraitCoverImage(
            image: override,
            landscapeSlot: landscapeSlot,
            errorBuilder: (BuildContext _) =>
                _buildCover(book, poster: true, landscapeSlot: landscapeSlot),
          )
        : _buildCover(book, poster: true, landscapeSlot: landscapeSlot);
    final Widget coverImage = archived
        ? ColorFiltered(
            key: ValueKey<String>('home_video_archived_cover_${book.bookUid}'),
            colorFilter: kArchivedCoverFilter,
            child: liveCover,
          )
        : liveCover;
    final String displayTitle = widget.section == VideoLibrarySection.series
        ? (_metadataWorkByBook[book.bookUid]?.title ?? book.title)
        : book.title;
    // 菜单头部与本卡同源：[coverOverride] 在前，否则是下方 [_buildCover] 画的自身封面。
    void openMenu() => _showVideoMenu(
      book,
      cover: () => coverOverride?.call() ?? _localCoverProvider(book),
      title: displayTitle,
      selectable: selectable,
    );
    final List<_VideoTagChip> tags = _videoBookTagChips(book.bookUid);
    final int episodeCount = playlistEpisodeCount(book.playlistJson);
    // TODO-1346：视频观看进度分数（null=无可展示进度 → 不画进度条）。
    final double? watchFrac = videoWatchFraction(
      completed: book.completedAt != null,
      currentEpisode: book.currentEpisode,
      episodeCount: episodeCount,
    );
    // 块2：只有可单独勾选的卡才在多选态显示勾选框/高亮/切换选中。
    final bool showSelection = _selectionMode && selectable;
    final bool selected = showSelection && _selectedUids.contains(book.bookUid);
    final Widget? discBadge = _discFormatBadge(
      badgeKey: ValueKey<String>('home_video_disc_badge_${book.bookUid}'),
      memberPaths: <String>[rootRegistry.localPathOrEmpty(book.videoPath)],
    );
    // 原盘的规格由原盘角标说（BD / UHD），不再对盘目录跑 ffprobe。
    final String? specsPath =
        archived ||
            isDiscMemberPath(rootRegistry.localPathOrEmpty(book.videoPath))
        ? null
        : rootRegistry.tryResolveNullable(book.videoPath);
    final FushiCard fushiCard = shelfCoverCard(
      key: ValueKey<String>('home_video_${book.bookUid}'),
      focusId: FushiFocusId('home-video-${book.bookUid}'),
      padding: EdgeInsets.zero,
      // 选择态：点击切换勾选、长按交给祖先的扫选接管区（与书架 _bookCardShell 一致）。
      // 成员卡（selectable=false）多选态照常开播、不切换选中。分发走
      // [_dispatchCardTap]（所有散卡唯一入口）。
      onTap: () => _dispatchCardTap(
        selectionKey: selectable ? book.bookUid : null,
        open:
            onTapOverride ??
            () => _open(book, playlistCollectionId: playlistCollectionId),
      ),
      // 长按 / 桌面右键都弹管理菜单，与书架书卡（_bookCardShell）、远端视频卡
      // （_buildRemoteVideoCard）一致——本地视频卡此前只挂了 onLongPress、漏了
      // onSecondaryTap，故桌面右键本地视频卡无反应（BUG-758）。
      // 未进入选择态时，触屏与桌面长按都保留管理菜单；显式进入选择态后才摘掉
      // 卡片长按识别器，让祖先 SelectionDragArea 接管扫选。
      onLongPress: _selectionMode ? null : openMenu,
      onSecondaryTap: _selectionMode ? _showBatchMenu : openMenu,
      child: block != null
          ? _videoCoverBlock(
              size: block,
              orientation: orientation,
              title: displayTitle,
              covers: <Widget>[coverImage],
              tintImage: override ?? _localCoverProvider(book),
              selectionMode: showSelection,
              selected: selected,
              metaKey: ValueKey<String>('home_video_meta_${book.bookUid}'),
              subtitle: _buildCardWatchMeta(book, episodeCount: episodeCount),
              leadingIcon: archived ? FushiIcons.bookmarks : null,
              progress: watchFrac ?? _bookPositionFraction(book),
              completed: book.completedAt != null,
              tags: tags,
              discBadge: discBadge,
              specsPath: specsPath,
              poster: _videoBlockMeta(bookUid: book.bookUid),
              playsOnTap: onTapOverride == null && !_selectionMode && !archived,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // BUG-926：封面此前用 Expanded 吃掉「cell 高 − 下方文字块实际高度」的
                // 剩余，文字不足时多出的空间灌进封面区。改为固定 AspectRatio：封面
                // 比例恒定，与标题长短彻底解耦。TODO-2486 朝向自适应：竖版 2:3 海报
                // / 横版 16:9（朝向由墙格 CoverOrientationBuilder 探测注入），不合槽
                // 封面由 [PortraitCoverImage] 模糊垫底填充，无黑边/变形。
                AspectRatio(
                  aspectRatio: landscapeSlot ? 16 / 9 : 2 / 3,
                  child: ShelfCoverFrame(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        coverImage,
                        // 2026-10-25 材质定版：封面上只留多选勾选圈 / 选中罩，集数、
                        // 进度、标签、清晰度角标一律挪进封面下的副行（[_videoCardMeta]）。
                        if (showSelection)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: ShelfSelectionCheck(selected: selected),
                          ),
                        if (selected)
                          const Positioned.fill(child: ShelfSelectedOverlay()),
                      ],
                    ),
                  ),
                ),
                // 文字块占封面下方固定高度（cell 高 − 封面 = [_videoCardTextBlock]），
                // 浮动高度不反灌进封面区（BUG-926 血缘）。
                Expanded(
                  child: _videoCardMeta(
                    key: ValueKey<String>('home_video_meta_${book.bookUid}'),
                    title: displayTitle,
                    subtitle: _buildCardWatchMeta(
                      book,
                      episodeCount: episodeCount,
                    ),
                    leadingIcon: archived ? FushiIcons.bookmarks : null,
                    // TODO-1346：多集按「看到第几集」、单视频按集内位置（不知道片长
                    // 就只有看完才满格）；都没有时不画进度条。
                    progress: watchFrac ?? _bookPositionFraction(book),
                    completed: book.completedAt != null,
                    tags: tags,
                    discBadge: discBadge,
                    specsPath: specsPath,
                  ),
                ),
              ],
            ),
    );
    // 悬停抬升：与游戏库同一个壳（含墨水屏 / 减弱动态效果两处降级）。多选态
    // 关掉——那时卡片是勾选目标，跟着指针放大只会干扰框选。
    final Widget liftedCard = FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => fushiCard,
    );
    // 选择态下禁用标签拖放命中（避免选卡时误触拖标签）。
    final Widget card = _selectionMode
        ? liftedCard
        : BookDragTarget(
            bookId: book.bookUid,
            onTagDropped: (BookTagRow tag) =>
                _addTagToVideoBook(book.bookUid, tag),
            child: liftedCard,
          );
    return CardDropZone<VideoBookRow>(
      meta: book,
      // 拖卡进合集：拖拽源包在标签 drop target 外（这张卡既能被拖走、也能接住
      // 落下的标签，泛型不同互不干扰）；多选态不建拖拽源。
      child: MediaCardDraggable(
        mediaRef: MediaRef(kind: MediaKind.video, entryKey: book.bookUid),
        label: book.title,
        enabled: !_selectionMode,
        // 长按扫选靠命中测试反查「手指下面是哪一格」。仅可单独勾选的散卡贴标记：
        // 合集成员卡（selectable=false）不可单独勾，扫过去应当无事发生。
        child: selectable
            ? SelectionSlotTarget(
                slot: SelectionSlot.loose(book.bookUid),
                child: card,
              )
            : card,
      ),
    );
  }

  /// 视频卡副行：
  /// - 多集：`已完成 · N 集` / `看到第 n 集 · N 集` / `N 集`；
  /// - 单视频：`已完成` / `已看至 m:ss`（+ `上次观看 M-dd`）。
  /// 无任何可显示内容返回 null（副行留空，行高不变）。
  String? _buildCardWatchMeta(VideoBookRow book, {required int episodeCount}) {
    final DateTime? watched =
        _watchAtByUid[book.bookUid] ?? _legacyWatchAtByTitle[book.title];
    final bool playlist = episodeCount >= 2;
    final bool started = book.currentEpisode > 0 || book.lastPositionMs > 0;
    final List<String> parts = <String>[
      // 已归档（删了原件、留作纪念）打头，观看记录照常跟在后面。
      if (book.archivedAt != null) t.video_archive_badge,
      if (book.completedAt != null)
        t.video_stat_completed
      else if (playlist && started)
        t.video_home_continue_episode_number(n: book.currentEpisode + 1)
      else if (!playlist && book.lastPositionMs > 0)
        t.video_watched_up_to(time: formatVideoPosition(book.lastPositionMs)),
      if (playlist)
        t.video_playlist_episodes(count: episodeCount)
      else if (watched != null)
        t.video_last_watched(date: _formatOverviewDate(watched)),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// 批量操作栏（底部，仅选择态显示）：选中计数 + 全选 / 反选 + 打标签 + 删除。
  /// chrome 收敛到共享 [BatchActionBar]（与书架同一实现），本页只提供动作按钮与可用态。
  /// 最近一次构建的批量栏：退出多选时的下沉动画画它（见 build）。
  Widget? _lastBatchActionBar;

  /// 多选态的批量动作（底部批量操作栏与右键批量菜单同一份，#4b）。
  ///
  /// 块2/3/4：可用态涵盖散卡选中集 + 合集选中集。
  /// BUG-2458：散卡选中集里混着远端占位键——组合 / 打标签 / 删除三个本地动作只按
  /// 本地键判可用态与取目标；远端键只喂「下载」。
  List<BatchAction> _batchActions() {
    final Set<String> localUids = _selectedLocalUids;
    final Set<String> remoteKeys = _selectedRemoteKeys;
    final bool hasLocalSelection =
        localUids.isNotEmpty || _selectedCollectionIds.isNotEmpty;
    // 复查 #5：组合按钮 noop 档（0 合集 0 散卡 / 仅 1 合集且无散卡）不再当启用态死按钮，
    // 只在真能组合（新建 / 并入 / 合并）时才可点，与 [_batchCombineIntoSeries] 同判据。
    final bool canCombine =
        classifyCombine(
          collectionCount: _selectedCollectionIds.length,
          looseCount: localUids.length,
        ) !=
        CombineTier.noop;
    return <BatchAction>[
      BatchAction(
        key: 'home_video_batch_download',
        enabled: remoteKeys.isNotEmpty,
        onPressed: _batchDownloadSelectedRemote,
        icon: Icons.download_outlined,
        label: t.remote_video_download,
      ),
      BatchAction(
        key: 'home_video_batch_combine',
        enabled: canCombine,
        onPressed: _batchCombineIntoSeries,
        // 组合成系列用 playlist_add，与页头「收藏夹」入口的
        // collections_bookmark_outlined 区分开（二者语义无关，避免同图标歧义）。
        icon: Icons.playlist_add,
        label: t.combine_into_series,
      ),
      // 所选（散卡 + 合集的全部集）加入收听（拍板台 oo_8_5z6Aw）。
      BatchAction(
        key: 'home_video_batch_listen',
        enabled: hasLocalSelection,
        onPressed: () => unawaited(_batchListen()),
        icon: FushiIcons.audiobook,
        label: t.video_listen_action,
      ),
      // 补齐所选（散卡 + 合集全部集）缺的字幕；全选即整库。
      BatchAction(
        key: 'home_video_batch_fill_subtitles',
        enabled: hasLocalSelection,
        onPressed: () => unawaited(_batchFillSubtitles()),
        icon: FushiIcons.subtitles,
        label: t.video_subtitle_fill_title,
      ),
      // AI 整理所选（spec 2026-10-20 §10.1）。
      if (isAiModuleEnabled(ref.read(appProvider).moduleVisibility))
        BatchAction(
          key: 'home_video_batch_ai_organize',
          enabled: hasLocalSelection,
          onPressed: _batchAiOrganize,
          icon: FushiIcons.aiAssistant,
          label: t.library_organize_selection_action,
        ),
      // 散卡与合集都能打标签（合集在选择器里二选一：合集本身 / 合集内全部条目）。
      BatchAction(
        key: 'home_video_batch_tag',
        enabled: hasLocalSelection,
        onPressed: _batchShowTagPicker,
        icon: Icons.sell_outlined,
        label: t.tag_label,
      ),
      BatchAction(
        key: 'home_video_batch_language',
        enabled: hasLocalSelection,
        onPressed: () => unawaited(_batchPickContentLanguage()),
        icon: Icons.translate,
        label: t.book_language_action,
      ),
      BatchAction(
        key: 'home_video_batch_delete',
        enabled: hasLocalSelection,
        onPressed: _batchDeleteConfirm,
        icon: Icons.delete_outline,
        label: t.dialog_delete,
        destructive: true,
      ),
    ];
  }

  /// 多选态下右键 / 长按卡片：批量菜单（与底部批量操作栏同一份动作）。
  void _showBatchMenu() {
    unawaited(
      showBatchItemActions(
        context: context,
        selectedCount: _selectedUids.length + _selectedCollectionIds.length,
        actions: _batchActions(),
      ),
    );
  }

  Widget _buildBatchActionBar() {
    return BatchActionBar(
      selectedCount: _selectedUids.length + _selectedCollectionIds.length,
      onSelectAll: _selectAllVisible,
      onInvertSelection: _invertSelection,
      actions: batchActionButtons(context, _batchActions()),
    );
  }

  /// 封面下的文字块（2026-10-25 库页材质定版）：标题一行 + 副行一行 + 进度条。
  ///
  /// 封面上不再压任何角标（用户：「全部都不用角标设计」）——集数、续看位置、
  /// 远端 / 下载态都进 [subtitle]，远端用前导 ☁ 图标，下载中 / 已看进度画在
  /// [progress]。用户标签（BUG-1808）收成副行尾部的「色点 + 标签名」
  /// （[ShelfMetaTags]，悬停 / 长按看全部），不占封面。墙卡与横滚卡共用这一份，行高见
  /// [_videoCardTextBlock]。原盘角标（[_discFormatBadge]）与文件规格角标
  /// （[specsPath] → [VideoSpecsBadgeStrip]：4K / HDR10 / 5.1·7.1）同样排在副行
  /// 尾部、标签之前。
  Widget _videoCardMeta({
    required String title,
    String? subtitle,
    IconData? leadingIcon,
    ShelfMetaTone tone = ShelfMetaTone.normal,
    double? progress,
    bool completed = false,
    List<_VideoTagChip> tags = const <_VideoTagChip>[],
    Widget? discBadge,
    String? specsPath,
    Key? key,
  }) {
    return ShelfCardMeta(
      key: key,
      title: title,
      subtitle: subtitle,
      leadingIcon: leadingIcon,
      tone: tone,
      progress: progress,
      completed: completed,
      trailing: _videoMetaTrailing(
        tags: tags,
        discBadge: discBadge,
        specsPath: specsPath,
      ),
    );
  }

  /// 副行尾部：原盘角标、文件规格角标、用户标签（网格卡与色块卡同一份）。
  Widget? _videoMetaTrailing({
    required List<_VideoTagChip> tags,
    Widget? discBadge,
    String? specsPath,
  }) {
    final List<Widget> trailing = <Widget>[
      ?discBadge,
      if (specsPath != null && specsPath.isNotEmpty)
        Flexible(
          child: IgnorePointer(
            child: VideoSpecsBadgeStrip(
              service: ref.read(videoSpecsProvider),
              filePath: specsPath,
            ),
          ),
        ),
      if (tags.isNotEmpty) Flexible(child: ShelfMetaTags(tags: tags)),
    ];
    return trailing.isEmpty
        ? null
        : Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: trailing);
  }

  /// 封面色块卡的视觉（库页布局为拼贴 / 规整色块时代替「封面 + 副行」）：信息与
  /// [_videoCardMeta] 同一份，多选勾选圈 / 选中罩由色块自己画。
  Widget _videoCoverBlock({
    required FushiCoverBlockSize size,
    required VideoCardOrientation orientation,
    required String title,
    required List<Widget> covers,
    required ImageProvider? tintImage,
    required bool selectionMode,
    required bool selected,
    Key? metaKey,
    String? subtitle,
    IconData? leadingIcon,
    ShelfMetaTone tone = ShelfMetaTone.normal,
    double? progress,
    bool completed = false,
    List<_VideoTagChip> tags = const <_VideoTagChip>[],
    Widget? discBadge,
    String? specsPath,
    FushiSeriesMeta? poster,
    bool playsOnTap = false,
    ImageProvider? memberArt,
  }) {
    final bool landscape = orientation == VideoCardOrientation.landscape;
    final bool hero = size == FushiCoverBlockSize.hero;
    // 背景图：竖版槽（系列页）取刮削背景图；横版槽（全部视频）本身的 16:9 封面
    // 就是背景图，有 2:3 作品封面时左侧再斜放它（设计稿 `.vb` 的 bd + ps）。
    // 都没有时退回原摆法：竖版海报斜放在右 / 横版剧照铺右侧。
    final ImageProvider? posterImage = landscape ? poster?.poster : null;
    final Widget? scrapedBackdrop = fushiSeriesBackdrop(poster?.backdrop);
    final Widget? backdrop = landscape
        ? (posterImage != null ? covers.first : null)
        : scrapedBackdrop;
    final List<Widget> blockCovers = posterImage != null
        ? <Widget>[
            PortraitCoverImage(
              image: posterImage,
              errorBuilder: (BuildContext _) =>
                  ShelfCoverPlaceholder(icon: FushiIcons.video),
            ),
          ]
        : covers;
    // 拼贴首块：观看状态升格成顶上的状态 chip（「看到第 N 集 · 12 集」）。下载中 /
    // 失败 / 远端这类带图标或语气的副行保持原位，不换成 chip。
    final bool statusAsEyebrow =
        hero &&
        subtitle != null &&
        subtitle.isNotEmpty &&
        leadingIcon == null &&
        tone == ShelfMetaTone.normal;
    final double? value = completed ? 1 : progress;
    final bool started = !completed && value != null && value > 0;
    final ImageProvider? settledTint = tintImage == kPendingCoverImage
        ? null
        : tintImage;
    Widget block({
      required FushiCoverBlockArt art,
      required List<Widget> covers,
      required Widget? backdrop,
    }) => fushiSeriesCoverBlock(
      size: size,
      art: art,
      title: title,
      covers: covers,
      meta: poster,
      backdrop: backdrop,
      // 横版槽画的是这一条自己的 16:9 封面，不是 meta 的背景图：带不带字与
      // meta.backdropHasText 无关，logo 照叠。
      backdropHasText: landscape ? false : null,
      eyebrow: statusAsEyebrow ? subtitle : null,
      action: playsOnTap && started
          ? FushiCoverBlockAction(
              icon: Icons.play_arrow_rounded,
              label: t.home_continue,
            )
          : null,
      tintImage: settledTint,
      metaKey: metaKey,
      subtitle: statusAsEyebrow ? null : subtitle,
      leadingIcon: leadingIcon,
      tone: tone,
      progress: progress,
      completed: completed,
      trailing: _videoMetaTrailing(
        tags: tags,
        discBadge: discBadge,
        specsPath: specsPath,
      ),
      selectionMode: selectionMode,
      selected: selected,
      hoverEnabled: !_selectionMode,
    );
    if (landscape) {
      if (posterImage != null) {
        return block(
          art: FushiCoverBlockArt.portrait,
          covers: blockCovers,
          backdrop: backdrop,
        );
      }
      // 横版槽（全部视频）同样按封面固有朝向自适应：只有竖版海报、没有截帧的
      // 视频铺进横版剧照位只剩「模糊垫底 + 一条小图」，改走竖版摆法（海报斜放，
      // 有刮削背景图时铺在右侧）。未解码前按横版画，绝大多数卡不闪。
      return CoverOrientationBuilder(
        image: settledTint,
        unknownOrientation: VideoCardOrientation.landscape,
        builder: (BuildContext context, VideoCardOrientation resolved) {
          if (resolved == VideoCardOrientation.landscape ||
              settledTint == null) {
            return block(
              art: FushiCoverBlockArt.landscape,
              covers: blockCovers,
              backdrop: null,
            );
          }
          return block(
            art: FushiCoverBlockArt.portrait,
            covers: <Widget>[
              PortraitCoverImage(
                image: settledTint,
                errorBuilder: (BuildContext _) =>
                    ShelfCoverPlaceholder(icon: FushiIcons.video),
              ),
            ],
            backdrop: scrapedBackdrop,
          );
        },
      );
    }
    // 竖版槽（系列页）按封面的固有朝向自适应：合集没有竖版海报时取图链落到
    // 单集截帧（16:9），硬塞进 2:3 斜放封面只剩「模糊垫底 + 一条小图」。横图
    // 改走横版摆法——整张图铺在右侧渐入，有刮削背景图时用背景图（无字、构图
    // 更完整）。朝向判定与库墙卡宽分流同一个探针（[CoverOrientationBuilder]），
    // 未解码前按竖卡画。
    return CoverOrientationBuilder(
      image: settledTint,
      builder: (BuildContext context, VideoCardOrientation resolved) {
        if (resolved == VideoCardOrientation.portrait || settledTint == null) {
          final ImageProvider? member = memberArt == kPendingCoverImage
              ? null
              : memberArt;
          if (backdrop != null || member == null) {
            return block(
              art: FushiCoverBlockArt.portrait,
              covers: blockCovers,
              backdrop: backdrop,
            );
          }
          // 竖版海报 + 成员封面是横版截帧的合集（没刮到背景图）：横图不叠在
          // 海报背后当竖卡，按横图的摆法铺在右侧当背景，海报斜放在左——和刮到
          // 背景图的合集同一个样子。成员封面也是竖图时才叠层。
          return CoverOrientationBuilder(
            image: member,
            builder: (BuildContext context, VideoCardOrientation memberSide) {
              if (memberSide == VideoCardOrientation.portrait) {
                return block(
                  art: FushiCoverBlockArt.portrait,
                  covers: blockCovers,
                  backdrop: null,
                );
              }
              return block(
                art: FushiCoverBlockArt.portrait,
                covers: <Widget>[blockCovers.first],
                backdrop: Image(
                  image: member,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (BuildContext _, Object __, StackTrace? ___) =>
                      const SizedBox.shrink(),
                ),
              );
            },
          );
        }
        return block(
          art: FushiCoverBlockArt.landscape,
          covers: <Widget>[
            scrapedBackdrop ??
                PortraitCoverImage(
                  image: settledTint,
                  landscapeSlot: true,
                  errorBuilder: (BuildContext _) =>
                      ShelfCoverPlaceholder(icon: FushiIcons.video),
                ),
          ],
          backdrop: null,
        );
      },
    );
  }

  /// 色块卡的海报元数据（设计稿 `.vb`）：只读 [_loadLibraryMapsInner] 已批量预取
  /// 的刮削数据，不另发查询；背景图 / logo / 作品封面先本地文件、再远程地址（磁盘缓存，
  /// 与作品详情页同一条取图链）。没有的项为 null，卡上整项不画。
  ///
  /// - 背景图：附加图组 backdrop（v68 `media_images`）→ 刮削作品图组 backdrop；
  /// - logo：附加图组 logo → 刮削作品图组 logo；
  /// - 作品封面（「全部视频」横版槽左侧那张）：合集自有 / 原盘竖版封面 → 刮削作品
  ///   海报（cover / poster）；
  /// - 信息 chip：作品类型（TV / 电影）· 年份 · 总集数（合集刮削资料）；
  /// - 概览：合集刮削标签前两个 · ★ 评分。
  ///
  /// [bookUid] 给出而这本视频自己没有作品资料时（剧集里的一集），借它主合集的。
  ///
  /// 排序 / 解析部分（[VideoSeriesMetaPlan]）由后台 isolate 预算（BUG-5253 余项），
  /// 这里只做哈希查找与本地文件存在性查询；还没算好时先给上一份结果（同键旧
  /// 输入的）或空资料，算好后整页重建一次。
  ///
  /// [remoteArt]：这一条（合集的远端成员 / 远端散片）在媒体服务器上的作品
  /// （[_remoteArtSourceOf]）。本机没刮削到的背景图 / logo 由服务器补上
  /// （[FushiSeriesMeta.withMissingArt]，BUG-5924）——不在本机库里的 Jellyfin /
  /// Emby / Plex 剧此前只剩封面取色 + 大字水印。[collectionId] / [bookUid] 都没有时
  /// 只用服务器的图。
  FushiSeriesMeta _videoBlockMeta({
    int? collectionId,
    String? bookUid,
    RemoteVideoInfo? remoteArt,
  }) {
    FushiSeriesMeta scraped = const FushiSeriesMeta();
    if (collectionId != null || bookUid != null) {
      final ({String key, VideoSeriesMetaInput input, int? collectionId})
      source = _seriesPlanSource(collectionId: collectionId, bookUid: bookUid);
      final int? cid = source.collectionId;
      final VideoSeriesMetaPlan plan = _isEmptySeriesInput(source.input)
          ? VideoSeriesMetaPlan.empty
          : _seriesPlans.lookup(source.key, source.input, allowStale: true) ??
                VideoSeriesMetaPlan.empty;
      scraped = resolveVideoSeriesMeta(
        plan,
        localImage: _localFileCover,
        ownPoster: cid == null
            ? null
            : _collectionOwnCover(_collectionsById[cid]),
        fallbackYear: bookUid == null ? null : _airYearByUid[bookUid],
      );
    }
    if (remoteArt == null) return scraped;
    return scraped.withMissingArt(
      backdrop: _remoteWorkArt(remoteArt, MediaServerImageKind.backdrop),
      logo: _remoteWorkArt(remoteArt, MediaServerImageKind.logo),
    );
  }

  /// 远端占位在媒体服务器上的作品级背景图 / logo（[RemoteVideoInfo.workBackdropItemId]
  /// / [RemoteVideoInfo.workLogoItemId]）：经它所在来源的服务器取图器现拼地址
  /// （[mediaServerWorkArtImage]，与服务器页、首页「继续」同一缓存键）。非媒体
  /// 服务器来源 / 服务器没报这张图为 null。构造不发请求。
  ImageProvider? _remoteWorkArt(
    RemoteVideoInfo video,
    MediaServerImageKind kind,
  ) {
    final String? itemId = kind == MediaServerImageKind.logo
        ? video.workLogoItemId
        : video.workBackdropItemId;
    if (itemId == null || itemId.isEmpty) return null;
    final MediaServerBrowser? browser = mediaServerBrowserOf(
      _liveClientOf(video.id),
    );
    if (browser == null) return null;
    return mediaServerWorkArtImage(browser, itemId, kind);
  }

  /// 成员里第一个在媒体服务器上带作品级背景图或 logo 的远端集（同一部剧的集报的
  /// 是同一份剧的图）；没有为 null。
  static RemoteVideoInfo? _remoteArtSourceOf(Iterable<_VideoSlot> members) {
    for (final _VideoSlot m in members) {
      final RemoteVideoInfo? remote = m.remote;
      if (remote == null) continue;
      if (remote.workBackdropItemId != null || remote.workLogoItemId != null) {
        return remote;
      }
    }
    return null;
  }

  /// [_videoBlockMeta] 的取数口径：合集取合集自己的作品 / 图组 / 刮削资料；散片取
  /// 自己的，自己没有作品资料时（剧集里的一集）借主合集的作品与刮削资料（自己有
  /// 图组仍用自己的）。返回后台计划的缓存键（用的输入与合集完全相同时直接共用
  /// 合集的键）、输入，以及借到的合集 id（取自有封面用）。
  ({String key, VideoSeriesMetaInput input, int? collectionId})
  _seriesPlanSource({int? collectionId, String? bookUid}) {
    int? cid = collectionId;
    VideoMetadataWorkRow? work = cid != null
        ? _metadataWorkByCollection[cid]
        : _metadataWorkByBook[bookUid];
    List<MediaImageRow>? images = cid != null
        ? _mediaImagesByCollection[cid]
        : _mediaImagesByBookUid[bookUid];
    final bool ownBookData = cid == null && (work != null || images != null);
    if (cid == null && bookUid != null && work == null) {
      cid = _collectionIdByUid[bookUid];
      if (cid != null) {
        work = _metadataWorkByCollection[cid];
        images = images ?? _mediaImagesByCollection[cid];
      }
    }
    final VideoMetadataWorkRow? resolvedWork = work;
    return (
      key: collectionId != null
          ? 'c:$collectionId'
          : (ownBookData || cid == null ? 'b:$bookUid' : 'c:$cid'),
      input: (
        work: resolvedWork,
        mediaImages: images,
        workImages: resolvedWork == null
            ? null
            : _metadataImagesByWork[resolvedWork.id],
        scrape: cid == null ? null : _collectionScrapeMetaById[cid],
      ),
      collectionId: cid,
    );
  }

  static bool _isEmptySeriesInput(VideoSeriesMetaInput input) =>
      input.work == null &&
      input.mediaImages == null &&
      input.workImages == null &&
      input.scrape == null;

  /// 刮削映射换代（整表落地 / 增量补丁）后把所有带刮削资料的合集与散片的
  /// [VideoSeriesMetaPlan] 整批发往后台；输入没变的键（增量时没被点名的）跳过。
  void _prefetchSeriesPlans() {
    final Map<String, VideoSeriesMetaInput> inputs =
        <String, VideoSeriesMetaInput>{};
    void add(({String key, VideoSeriesMetaInput input, int? collectionId}) s) {
      if (!_isEmptySeriesInput(s.input)) inputs[s.key] = s.input;
    }

    for (final int cid in <int>{
      ..._metadataWorkByCollection.keys,
      ..._mediaImagesByCollection.keys,
      ..._collectionScrapeMetaById.keys,
    }) {
      add(_seriesPlanSource(collectionId: cid));
    }
    for (final String uid in <String>{
      ..._metadataWorkByBook.keys,
      ..._mediaImagesByBookUid.keys,
    }) {
      add(_seriesPlanSource(bookUid: uid));
    }
    _seriesPlans.prefetch(inputs);
  }

  /// 视频书的用户标签（BUG-1808）：墙卡与首页横滚卡共用同一口径，别再各处 inline
  /// 写一遍 watch——首页当初漏画标签层，正是因为标签只跟着墙卡那一处写法走。
  List<_VideoTagChip> _videoBookTagChips(String bookUid) =>
      _tagChipsOf(ref.watch(videoBookTagMapProvider).valueOrNull?[bookUid]);

  /// 合集的用户标签（与 [_videoBookTagChips] 同形，键是 collectionId）。
  List<_VideoTagChip> _collectionTagChips(int collectionId) => _tagChipsOf(
    ref.watch(collectionTagMapProvider).valueOrNull?[collectionId],
  );

  /// 互联远端条目的标签（BUG-1808）：host 清单下发的是标签**名**（标签本身每设备
  /// 本地，见 [RemoteVideoInfo.tags]），本机有同名标签就借它的颜色，没有就走 chip
  /// 默认色——远端卡此前一处都没画标签，数据其实一直在清单里。
  List<_VideoTagChip> _remoteTagChips(List<String> names) {
    if (names.isEmpty) return const <_VideoTagChip>[];
    final List<BookTagRow> local =
        ref.watch(allTagsProvider).valueOrNull ?? const <BookTagRow>[];
    final Map<String, int> colorByName = <String, int>{
      for (final BookTagRow tag in local) tag.name: tag.colorValue,
    };
    return <_VideoTagChip>[
      for (final String name in names)
        (
          label: name,
          color: colorByName[name] == null ? null : Color(colorByName[name]!),
        ),
    ];
  }

  List<_VideoTagChip> _tagChipsOf(List<BookTagRow>? tags) {
    if (tags == null || tags.isEmpty) return const <_VideoTagChip>[];
    return <_VideoTagChip>[
      for (final BookTagRow tag in tags)
        (label: tag.name, color: Color(tag.colorValue)),
    ];
  }

  /// [poster] = true：主网格 / 继续观看 hero 的 2:3 竖版槽位（BUG-1299 起 hero
  /// 也走此路径），走 [PortraitCoverImage]（横版截帧模糊垫底 + contain 前景）；
  /// false：长按菜单等 16:9 语境保持原渲染。
  Widget _buildCover(
    VideoBookRow book, {
    bool poster = false,
    bool landscapeSlot = false,
  }) {
    final String? cover = rootRegistry.tryResolveNullable(book.coverPath);
    // 已知不存在 / 还在探测的封面直接占位，避免对缺失文件发起无谓的异步解码。存在性
    // 读异步记忆表、零同步 IO（BUG-3756：封面常在网络盘上，旧实现在这里同步
    // existsSync，冷目录一次 stat 数秒、整页与同 isolate 的互联 host 一起冻结）。
    if (cover == null || _coverExists.lookupOptional(cover) != true) {
      return ShelfCoverPlaceholder(icon: FushiIcons.video);
    }
    if (poster) {
      // 解码上限与下方 cacheWidth 同源（resizedFileImage 默认 720，BUG-959）。
      return PortraitCoverImage(
        image: resizedFileImage(File(cover)),
        landscapeSlot: landscapeSlot,
        errorBuilder: (BuildContext _) =>
            ShelfCoverPlaceholder(icon: FushiIcons.video),
      );
    }
    // TODO-616 phase C / BUG-926 后注释更新（UI 巡检 PR-4）：非 poster 槽位保留
    // contain 为非 16:9 源完整显示，空带走 [_coverBacking] 的 surfaceContainer 衬底。
    return _coverBacking(
      Image.file(
        File(cover),
        fit: BoxFit.contain,
        // BUG-959: 按物理像素上限解码，避免视频原生分辨率(1080p/4K)整帧撑爆 ImageCache。
        cacheWidth: kLocalCoverDecodePixelWidth,
        errorBuilder: (_, __, ___) =>
            ShelfCoverPlaceholder(icon: FushiIcons.video),
      ),
    );
  }
}

/// 远端视频信息弹窗的文件大小格式化（UI 巡检 PR-4）：1024 进制 B/KB/MB/GB，
/// 保留 1 位小数（B 档不带小数）。委托 [FushiByteFormat]（G4 收敛），纯函数，
/// 测试同源。
String formatRemoteVideoSize(int bytes) => FushiByteFormat.bytes(bytes);

/// 多端库联合视图（spec §2.1）：视频库散卡区一个待渲染单元 = 排序键 + 墙格。
/// 本地散卡（[_buildCard]）与远端占位卡（[_buildRemoteVideoCard]）用同一列表按当前
/// 排序模式混排（[compareShelfSortKeys]）。构造用惰性闭包，排序后再取需要的那些。
class _VideoLooseCard {
  const _VideoLooseCard({
    required this.sortKey,
    required this.entry,
    required this.selectionKey,
  });

  final ShelfSortKey sortKey;

  /// 墙格（封面 provider + 按朝向构造卡片，TODO-2486）。
  final _VideoWallEntry entry;

  /// 该散卡的多选键（= `bookUid`）。远端占位卡不可多选，为 null——排序后按此
  /// 抽出「可见散卡顺序」喂给 [MediaSelectionController]，故顺序与屏幕一致。
  final String? selectionKey;
}

/// 媒体库墙一格（TODO-2486）：按朝向**惰性**构造卡片。墙与「全部视频」网格都是
/// `SliverGrid.builder`，只有滚进视口的格才会调 [build]；这里不再预先持有封面
/// provider——旧的 `cover` 字段在构造 cells 列表时就对每条目同步求值（含
/// `existsSync`），几千条目的库首帧先付几千次磁盘 stat。
class _VideoWallEntry {
  const _VideoWallEntry({required this.build});

  /// [block] 非 null = 以封面色块卡渲染（库页布局为拼贴 / 规整色块时，见
  /// [SliverFushiCoverBlocks]），null = 原封面网格卡。
  final Widget Function(
    VideoCardOrientation orientation,
    FushiCoverBlockSize? block,
  )
  build;
}

/// 骨架卡：封面块（按朝向 2:3 / 16:9）+ 两行文字条，与真卡同轮廓；色块布局下
/// 是一整块圆角骨架。
Widget _videoCardSkeleton(
  VideoCardOrientation orientation,
  FushiCoverBlockSize? block,
) => block != null
    ? ClipRRect(
        borderRadius: BorderRadius.circular(
          fushiCoverBlockRadius(block, kFushiCoverBlockHeight),
        ),
        child: const FushiSkeleton(),
      )
    : Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          AspectRatio(
            aspectRatio: orientation == VideoCardOrientation.portrait
                ? kVideoPortraitCardAspect
                : kVideoLandscapeCardAspect,
            child: const FushiSkeleton(),
          ),
          const SizedBox(height: 8),
          FushiSkeleton.line(widthFactor: 0.8),
          const SizedBox(height: 6),
          FushiSkeleton.line(widthFactor: 0.5, height: 10),
        ],
      );

/// 首页「继续观看」的一项：首屏 [FushiContinueSpotlight] 的一张卡（[hero]，
/// 惰性构造）+ 排序键。
class _HomeContinueItem {
  const _HomeContinueItem({required this.recentMs, required this.hero});

  /// 最近观看时刻（epoch 毫秒），排序键。
  final int recentMs;
  final _HomeHeroData Function() hero;
}

/// 首屏继续观看卡的数据（主卡 / 封面行共用，见 [FushiContinueSpotlight]）。
/// 主卡的无字剧照 + 可叠的 logo（[_HomeVideoPageState._heroCleanArt]）。
typedef _HeroCleanArt = ({ImageProvider? image, ImageProvider? logo});

class _HomeHeroData {
  const _HomeHeroData({
    required this.cardKey,
    required this.focusId,
    required this.title,
    required this.subtitle,
    required this.image,
    required this.onPlay,
    this.onLongPress,
    this.progress,
    this.detailLine,
    this.poster,
    this.cloud = false,
    this.collectionId,
    this.bookUid,
    this.logo,
    this.remoteArt,
  });

  /// 主卡剧照上叠的作品 logo（只在剧照不带片名时非 null，见 [_heroCleanArt]）。
  final ImageProvider? logo;

  final Key cardKey;
  final FushiFocusId focusId;
  final String title;

  /// 合集条目的合集 id / 本地散片的 bookUid（色块版式取刮削 logo / 背景图用）。
  final int? collectionId;
  final String? bookUid;

  /// 副标题（「看到第 N 集 · 剩余 M 分钟」等）；小卡只取第一段压在图上。
  final String subtitle;

  /// 副标题后追加的一段（「已看 N 集」）。
  final String? detailLine;

  /// 剧照 provider；[overlay] = 文字压在图上（首屏卡恒为 true），先取无字背景。
  final ImageProvider? Function({required bool overlay}) image;

  /// 竖版作品封面；没有横版剧照时卡面退回用它。
  final ImageProvider? poster;

  /// 进度 0–1；null = 不知道（进度条画空轨）。
  final double? progress;

  final VoidCallback onPlay;
  final VoidCallback? onLongPress;

  /// 目标集只在 host 上（点开流播）。
  final bool cloud;

  /// 媒体服务器上的作品图来源（远端成员 / 远端散片，见 `_remoteArtSourceOf`）：
  /// 色块版式据此补背景图 / logo（BUG-5924）。
  final RemoteVideoInfo? remoteArt;
}

/// 「已更新未看」的一部作品（竖排版横滚行卡 / 横排版面板条目共用）。
class _HomeSubscriptionItem {
  const _HomeSubscriptionItem({
    required this.collection,
    required this.members,
    required this.target,
    required this.update,
  });

  final MediaCollectionRow collection;

  /// 组内序排好的成员（本地行 + 远端占位）。
  final List<_VideoSlot> members;

  /// 点开要播的那一集（第一集没看的，[VideoSubscriptionUpdate.targetIndex]）。
  final _VideoSlot target;
  final VideoSubscriptionUpdate update;

  int get episodeNumber => update.targetIndex + 1;
}

/// 横滚行一项（TODO-2486）：最近时刻（排序键）+ 惰性构造。
/// 「最近添加」候选 + 窗口判定下一次翻转的时刻（epoch 微秒，null = 不再翻转）。
typedef _RecentlyAddedData = ({
  List<_RecentlyAddedEntry> entries,
  int? nextChangeMicros,
});

/// 「最近添加」行的一项：散项只有 [slot]；合集项另带合集、窗口内成员（按入库
/// 倒序，[slot] 是其中最新那集）、全体成员数与最新那集的集号。
class _RecentlyAddedEntry {
  const _RecentlyAddedEntry({
    required this.recentMs,
    required this.slot,
    this.collection,
    this.members,
    this.memberCount = 0,
    this.episodeNumber,
  });

  final int recentMs;
  final _VideoSlot slot;
  final MediaCollectionRow? collection;
  final List<_VideoSlot>? members;
  final int memberCount;
  final int? episodeNumber;
}

class _VideoRowItem {
  const _VideoRowItem({required this.recentMs, required this.spec});

  final int recentMs;
  final _RowCardSpec spec;
}

/// 首页横滚行一项的信息（竖版行卡 [_HomeVideoPageState._buildRowMediaCard] 与
/// 色块版式 [_HomeVideoPageState._rowBlockCard] 共用同一份）。
class _RowCardSpec {
  const _RowCardSpec({
    required this.cardKey,
    required this.focusId,
    required this.cover,
    required this.title,
    required this.onTap,
    this.onLongPress,
    this.secondaryText,
    this.tags = const <_VideoTagChip>[],
    this.cloudBadge = false,
    this.progress,
    this.collectionId,
    this.bookUid,
    this.remoteArt,
  });

  final Key cardKey;
  final FushiFocusId focusId;
  final ImageProvider? cover;
  final String title;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? secondaryText;
  final List<_VideoTagChip> tags;
  final bool cloudBadge;

  /// 进度 0–1（只有「继续观看」条目给；色块文字区画进度条）。
  final double? progress;

  /// 色块版式取刮削 logo / 背景图 / 简介用（[_HomeVideoPageState._videoBlockMeta]）：
  /// 合集条目给 [collectionId]，本地散片给 [bookUid]，远端占位都不给。
  final int? collectionId;
  final String? bookUid;

  /// 媒体服务器上的作品图来源（`_remoteArtSourceOf`）：本机没刮削到的背景图 /
  /// logo 由服务器补（BUG-5924）。
  final RemoteVideoInfo? remoteArt;
}

/// 两份成员名单逐项相同（集号解析的输入比较，[BackgroundKeyedDerivation]）。
bool _sameStrings(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 视频库分组 union 载荷（多端库联合视图 §2.3 任务10）：本地视频行 [local] 或
/// 「远端有本地无」占位 [remote]，二者恰一非空。让 [groupByCollections] 把本地成员与
/// 远端占位成员折进同一合集行（远端占位归属由 host 合集下发 + 本地自然键解析注入）。
/// BUG-2458：远端占位卡的多选键（与本地裸 bookUid 同住一个选中集，靠前缀分流）。
/// 身份是远端稳定 `video.id`；下载入库后 bookUid == id、占位卡被去重隐藏，两者
/// 不会同时可见。
const String _kRemoteVideoSelectionPrefix = 'remote_video_';

String _remoteVideoSelectionKey(RemoteVideoInfo video) =>
    '$_kRemoteVideoSelectionPrefix${video.id}';

bool _isRemoteVideoSelectionKey(String key) =>
    key.startsWith(_kRemoteVideoSelectionPrefix);

/// 首页横滚行的本地 / 远端统一槽位（与侧栏速览共用 [VideoHomeSlot]）。
typedef _VideoSlot = VideoHomeSlot;

/// 本轮该不该真的向远端要清单（BUG-1891）。**纯判定**，抽成顶层函数是为了能被
/// 单测直接锁住——它是「一进视频页就把整台 Emby 递归一遍」的唯一闸门。
///
/// 三条放行理由，任一成立就取数：
///  * [forceRefresh]：用户自己按的下拉刷新。开关不挡手动操作，否则关掉之后清单
///    永远更新不了。
///  * [source] 不是 Jellyfin/Emby：互联对端与云盘是自家后端，没有第三方媒体服务器
///    那种滥用检测，清单也是一次性全量下发，不受本闸门管。
///  * [jellyfinAutoList]：用户没关自动列出（默认就是没关）。
bool shouldFetchRemoteVideoList({
  required Object? source,
  required bool forceRefresh,
  required bool jellyfinAutoList,
}) =>
    source is! JellyfinVideoClient ||
    shouldFetchJellyfinList(
      forceRefresh: forceRefresh,
      autoList: jellyfinAutoList,
    );

class _RemoteVideoState {
  const _RemoteVideoState({
    required this.videos,
    this.localCopies = const <String, RemoteVideoInfo>{},
    this.sources = const <RemoteVideoSource>[],
    this.owners = const <String, RemoteVideoSource>{},
    this.failedSources = const <RemoteVideoSource>{},
  });

  /// 每个来源都没取到清单（离线 / 未配对 / 后端不可达 / host 响应超时）。
  _RemoteVideoState.failedFor(List<RemoteVideoSource> sources)
    : this(
        videos: const <RemoteVideoInfo>[],
        sources: sources,
        failedSources: sources.toSet(),
      );

  /// 产出这份清单的来源（按优先级，可多个并存）。
  final List<RemoteVideoSource> sources;

  /// 远端视频 id（[videos] 与 [localCopies] 里的）→ 产出它的来源。卡片只能用生成
  /// 它们的 client 取封面 / 开播，否则来源被关掉后旧卡片还在、封面空白且点击无反应。
  final Map<String, RemoteVideoSource> owners;

  final List<RemoteVideoInfo> videos;

  /// 远端清单里**本机已经下载过**的条目（被去重藏掉、不出占位卡），按 bookUid（=
  /// 远端 id）索引：视频卡菜单「重新从服务端拉取字幕」据此知道服务端当前给得出
  /// 哪些字幕。
  final Map<String, RemoteVideoInfo> localCopies;

  /// 这一轮没取到清单的来源（它们的占位卡不出现，其它来源照旧）。
  final Set<RemoteVideoSource> failedSources;

  /// 远端目录拉取失败（每个来源都失败）：占位卡不渲染（spec §2.4）。初次静默加载
  /// 走离线语义不打扰用户；**显式下拉刷新**时 [_pullToRefresh] 按 [anyFailed] 弹一句
  /// 本地化友好提示（不再「看不到远端视频还不知为何」）。
  bool get failed =>
      sources.isNotEmpty && sources.every(failedSources.contains);

  /// 至少一个来源没取到清单。
  bool get anyFailed => failedSources.isNotEmpty;

  _RemoteVideoState copyWithVideos(List<RemoteVideoInfo> videos) =>
      _RemoteVideoState(
        videos: videos,
        localCopies: localCopies,
        sources: sources,
        owners: owners,
        failedSources: failedSources,
      );

  /// [source] 后台重验失败：丢掉它的卡片，其它来源照旧。
  _RemoteVideoState withSourceFailed(RemoteVideoSource source) {
    bool kept(String id) => !identical(owners[id], source);
    return _RemoteVideoState(
      videos: <RemoteVideoInfo>[
        for (final RemoteVideoInfo video in videos)
          if (kept(video.id)) video,
      ],
      localCopies: <String, RemoteVideoInfo>{
        for (final MapEntry<String, RemoteVideoInfo> e in localCopies.entries)
          if (kept(e.key)) e.key: e.value,
      },
      sources: sources.contains(source)
          ? sources
          : <RemoteVideoSource>[...sources, source],
      owners: <String, RemoteVideoSource>{
        for (final MapEntry<String, RemoteVideoSource> e in owners.entries)
          if (kept(e.key)) e.key: e.value,
      },
      failedSources: <RemoteVideoSource>{...failedSources, source},
    );
  }
}

/// 一个来源这一轮的清单（[_HomeVideoPageState._listRemoteSource]）。
class _RemoteSourceListing {
  const _RemoteSourceListing({
    required this.source,
    this.videos,
    this.deletedKeys = const <String>{},
    this.failed = false,
  });

  final RemoteVideoSource source;

  /// 整份清单；null = 本轮没有清单（失败，或「自动列出」关着且无缓存）。
  final List<RemoteVideoInfo>? videos;

  /// 本端对这个来源仍有效的删除墓碑键。
  final Set<String> deletedKeys;

  final bool failed;
}

/// 远端视频下载到本机的文件名：`<标题>.<id 短哈希>.mp4`（纯函数）。
///
/// 此前只按标题命名（BUG-2714）：合集里同叫「第1話」的两部作品共用同一个
/// `.part`，续传会把另一部的字节接在后面；任务又按 id 去重，两者还能同时写同一个
/// part。id 哈希把落点钉到远端身份上，标题留着只是方便用户在文件管理器里认。
@visibleForTesting
String remoteVideoDownloadFileName(RemoteVideoInfo video) {
  String stem = safeWindowsFileName(video.title).trim();
  if (stem.toLowerCase().endsWith('.mp4')) {
    stem = stem.substring(0, stem.length - 4);
  }
  // 给哈希、扩展名和 `.part.etag` / `.part.resume` / `.resume.json` 后缀留出路径余量。
  if (stem.length > 80) stem = stem.substring(0, 80);
  final String idHash = sha1
      .convert(utf8.encode(video.id))
      .toString()
      .substring(0, 10);
  return stem.isEmpty ? '$idHash.mp4' : '$stem.$idHash.mp4';
}

/// 一条远端视频下载的全部装配（落点 + 传输原语 + 收尾登记 + 续传清单）。
///
/// 起跑（[start]）与以暂停态登记（[registerPaused]）用的是同一份东西——暂停后
/// 从下载中心「继续」时管理器正是拿它重跑。
class _RemoteVideoDownloadPlan {
  _RemoteVideoDownloadPlan({
    required this.video,
    required this.source,
    required this.dest,
    required this.onComplete,
  });

  final RemoteVideoInfo video;
  final RemoteVideoSource source;
  final File dest;
  final InterconnectDownloadComplete onComplete;

  // 续传清单与 `.part` 并排落盘——进程被杀（Android 切后台被回收）后管理器的
  // 内存任务表整张消失，下次拿到远端清单时靠它把任务接回来。
  InterconnectVideoResumeRecord get _resumeRecord =>
      InterconnectVideoResumeRecord(
        videoId: video.id,
        title: video.title,
        sourceId: source.remoteLibrarySourceId,
        destPath: dest.path,
        totalBytes: video.sizeBytes,
      );

  Future<void> _run(
    File target, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) => source.downloadRemoteVideo(
    video.id,
    target,
    onProgress: onProgress,
    onBytes: onBytes,
    cancelSignal: cancelSignal,
  );

  Future<InterconnectDownloadTask> start(InterconnectDownloadManager manager) =>
      manager.startVideoDownload(
        id: video.id,
        title: video.title,
        dest: dest,
        run: _run,
        onComplete: onComplete,
        resumeRecord: _resumeRecord,
      );

  void registerPaused(
    InterconnectDownloadManager manager, {
    int? receivedBytes,
    int? totalBytes,
  }) => manager.registerPausedVideoDownload(
    id: video.id,
    title: video.title,
    dest: dest,
    run: _run,
    onComplete: onComplete,
    resumeRecord: _resumeRecord.copyWith(paused: true),
    receivedBytes: receivedBytes,
    totalBytes: totalBytes ?? video.sizeBytes,
  );
}

/// 库页不在眼前期间被推迟的刮削展示刷新（[_HomeVideoPageState._scrapePresentationStale]）。
/// 按「要补的量」排序：露出来时取最大的那一档补一次。
enum _ScrapePresentationStale {
  /// 没有推迟的。
  none,

  /// 刮削展示表有写入：露出来补一次增量。
  changed,

  /// 期间有批次结束：露出来补批次结束的整表兜底刷新。
  batchFinished,
}

/// 视频库页在两套设计系统下的取舍（页面级皮肤契约，[fushiStyleBySkin]）。
enum _VideoLibrarySkin implements FushiSkinStyle {
  material,
  apple;

  static _VideoLibrarySkin of(BuildContext context) =>
      fushiStyleBySkin<_VideoLibrarySkin>(
        context,
        material: () => _VideoLibrarySkin.material,
        apple: () => _VideoLibrarySkin.apple,
      );

  /// 多选态顶栏的选中计数：M3E 放顶栏（[count] 建）；Apple 计数只在底部批量栏
  /// 中央出现一次，顶栏不放（null）。
  Widget? selectionCount(Widget Function() count) => switch (this) {
    _VideoLibrarySkin.material => count(),
    _VideoLibrarySkin.apple => null,
  };

  /// 空库占位的说明行：Apple 多一行 [dropHint]（「也可以直接拖放」，
  /// ContentUnavailable 式说明行）；M3E 没有（null）。
  String? emptyStateDetail({required String dropHint}) => switch (this) {
    _VideoLibrarySkin.material => null,
    _VideoLibrarySkin.apple => dropHint,
  };
}
