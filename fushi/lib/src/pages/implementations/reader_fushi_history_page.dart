import 'dart:async' show FutureOr, Timer, unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:fushi/src/utils/components/fushi_undo_snack_bar.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:fushi/src/media/async_file_existence_cache.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart';
import 'package:fushi/src/utils/components/fushi_series_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_continue_hero.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart'
    show FushiRefreshIndicator;
import 'package:fushi/src/pages/implementations/collection_management_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:transparent_image/transparent_image.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_pdf_source.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart'
    show BookSourceRefresh, SourceLibraryScanner;
import 'package:fushi_engine/media/source_library/book_source_condition.dart';
import 'package:fushi/src/pages/base_history_page.dart';
import 'package:fushi/src/pages/implementations/history_reader_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/pages/implementations/media_sources_dialog.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/epub/book_file_location.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubImageRef;
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart'
    show BookVolumeOrder, collectionMemberVolumeNumber;
import 'package:fushi_engine/sync/remote_collection_adoption_service.dart';
import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart'
    show syncTransferFractionOnly;
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_progress_refresher.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/audiobook/audiobook_file_order_section.dart'
    show confirmAudiobookFileOrder;
import 'package:fushi/src/media/audiobook/audiobook_import_dialog.dart';
import 'package:fushi/src/media/audiobook/audiobook_launch_refusal.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart'
    show AudiobookLaunchAudioIncomplete;
import 'package:fushi/src/media/audiobook/srt_book_missing_audio.dart';
import 'package:fushi/src/media/audiobook/srt_book_reimport_dialog.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_studio_availability.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_page.dart';
import 'package:fushi/src/media/import/srt_book_attach_epub.dart';
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/drag_drop/card_drop_registry.dart';
import 'package:fushi/src/media/drag_drop/reader_shelf_drop_router.dart';
import 'package:fushi/src/media/tags/tag_drop.dart';
import 'package:fushi/src/media/tags/tag_picker_sheet.dart';
import 'package:fushi/src/media/collections/collection_art_scrape.dart'
    show CollectionArtScrape;
import 'package:fushi/src/media/collections/collection_member_view.dart'
    show CollectionMemberInfo, pickContinueIndex;
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_import_flow.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_entry.dart';
import 'package:fushi/src/media/manga/book_format_convert.dart';
import 'package:fushi/src/media/manga/book_format_rebuild.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_manager_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart'
    show OnlineMangaRefreshResult;
import 'package:fushi/src/media/manga/manga_import_dialog.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_feature_flags.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/pages/implementations/book_drag_target.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/src/pages/implementations/collection_name_dialog.dart';
import 'package:fushi/src/pages/implementations/name_input_dialog.dart';
import 'package:fushi/src/pages/implementations/tag_filter_bar.dart';
import 'package:fushi/src/pages/implementations/library_view_options.dart';
import 'package:fushi/src/pages/implementations/library_layout/library_grid_zoom.dart';
import 'package:fushi/src/models/library_grid_columns.dart'
    show
        LibraryGridDomain,
        kLibraryGridColumnsPrefKey,
        libraryGridColumnChoices;
import 'package:fushi/src/utils/components/fushi_header_search.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeInset,
        FushiFloatingChromeInsetPadding,
        FushiFloatingChromeOverlay,
        FushiSpringReveal;
import 'package:fushi_core/fushi_core.dart';
import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdateQuery;
import 'package:fushi/src/prefs/decoded_pref.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/audiobook_session_host.dart'
    show
        BackgroundListenAudioIncomplete,
        BackgroundListenLoadFailed,
        BackgroundListenNoAudio,
        BackgroundListenResult,
        BackgroundListenStarted;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/shelf_collection_open_request.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi/src/pages/implementations/book_css_editor_page.dart';
import 'package:fushi/src/pages/implementations/illustrations_viewer_page.dart';
import 'package:fushi/src/pages/implementations/media_item_stats_dialog.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/library_progress_reset.dart';
import 'package:fushi/src/pages/implementations/library_progress_reset_dialog.dart';
import 'package:fushi/src/media/collections/add_to_collection_dialog.dart';
import 'package:fushi/src/media/collections/book_continue.dart'
    show BookContinueCandidate, selectMediaItemContinueCandidates;
import 'package:fushi/src/media/collections/batch_combine.dart';
import 'package:fushi/src/media/collections/library_organize_runner.dart';
import 'package:fushi/src/media/identity/app_pending_identity.dart';
import 'package:fushi/src/media/identity/pending_identity_widgets.dart';
import 'package:fushi_engine/media/identity/curator_pending_identity.dart'
    show CuratorPendingIdentityDomain;
import 'package:fushi_engine/media/identity/pending_identity.dart';
import 'package:fushi_engine/media/collections/collection_merge.dart';
import 'package:fushi/src/media/collections/collection_content_language_action.dart';
import 'package:fushi/src/media/collections/collection_context_dialog.dart';
import 'package:fushi/src/media/metadata/book_cover_scrape_dialog.dart';
import 'package:fushi/src/media/metadata/book_metadata_scrape_facade.dart';
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/banner/banner_picker_sheet.dart'
    show BannerPickerTarget, showBannerPickerSheet;
import 'package:fushi/src/media/banner/collection_banner_sources.dart'
    show pickCollectionBanner;
import 'package:fushi/src/media/banner/book_banner_sources.dart'
    show loadBookBannerPickerTarget;
import 'package:fushi/src/pages/implementations/book_detail_page.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart'
    show FavoriteOriginNavigator;
import 'package:fushi/src/media/detail/book_detail_data.dart'
    show BookSeriesVolume, loadBookDetailExtras;
import 'package:fushi/src/media/detail/book_detail_source.dart'
    show rescanBookLibrarySource, showBookLibrarySource;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart'
    show ItemScrapeKey;
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show scheduleAutomaticCollectionAiOrder;
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/media/collections/collection_grouping.dart';
import 'package:fushi/src/media/collections/collection_one_key_sort.dart'
    show sortNewCollectionMembersNaturally;
import 'package:fushi_engine/media/collections/shelf_sort.dart';
import 'package:fushi/src/media/collections/book_read_progress.dart';
import 'package:fushi/src/media/collections/remote_collection_member_info.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/collections/collection_drag.dart';
import 'package:fushi/src/media/collections/collection_shelf_row.dart'
    show shelfGridCardLayout;
import 'package:fushi/src/media/selection/media_selection_controller.dart';
import 'package:fushi/src/media/selection/selection_gestures.dart';
import 'package:fushi/src/pages/implementations/media_collection_grid_detail_page.dart';
import 'package:fushi/src/pages/implementations/series_shelf_card.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/shelf_ordering.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/book_profile_context.dart';
import 'package:fushi/src/profile/combo/work_combo_panel.dart';
import 'package:fushi/src/profile/combo/combo_editing.dart';
import 'package:fushi/src/pages/implementations/profile_management_page.dart'
    show askWorkComboSaveAsName;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/second_screen/companion/companion_cover_files.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart'
    show CompanionLibraryKind;
import 'package:fushi/src/second_screen/companion/modules/library_companion_hook.dart';
import 'package:fushi/src/second_screen/companion/modules/library_companion_schema.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadLongPressActions;
import 'package:fushi/src/sync/cloud_remote_book_client.dart';
import 'package:fushi/src/sync/delete_sync_everywhere_confirm.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart';
import 'package:fushi/src/sync/local_file_delete_feedback.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/deletion_propagation_availability.dart';
import 'package:fushi/src/sync/deletion_prompt_preferences.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/interconnect_download_background_tasks.dart'
    show interconnectDownloadStageLabel, interconnectDownloadStageStatus;
import 'package:fushi/src/sync/hidden_remote_books.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_book_source_host.dart';
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentityBook;
import 'package:fushi/src/sync/hidden_remote_book.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/remote_audiobook_fetch.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart';
import 'package:fushi/src/sync/remote_download_progress_badge.dart';
import 'package:fushi/src/sync/remote_book_download.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;
import 'package:fushi/src/sync/remote_cover_image.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_book_sources.dart';
import 'package:fushi/src/sync/remote_deletion_filter.dart';
import 'package:fushi/src/sync/remote_delete_availability.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart' show syncBackendLabel;
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/utils/components/section_deferred_build.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_header_menu_anchor.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_grid.dart';
import 'package:fushi/src/utils/components/library_reorder.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/media/links/media_link_entries.dart'
    show MediaLinkEntry;
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart'
    show mediaLinkRemoteVideoSources, mediaLinkSearchAction, openMediaLinkEntry;
import 'package:fushi/src/media/links/media_links_section.dart'
    show MediaLinksSection, showMediaLinksDialog;
import 'package:fushi/src/media/links/work_kinds_badge.dart';
import 'package:fushi/src/media/tracking/book_tracking_dialog.dart';
import 'package:fushi/src/media/tracking/series_card_tracking_section.dart';
import 'package:fushi/src/media/tracking/tracking_format_relink.dart';
import 'package:fushi/src/media/tracking/tracking_series_card_open.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

part 'reader_history/card_widgets.part.dart';
part 'reader_history/remote.part.dart';
part 'reader_history/video.part.dart';
part 'reader_history/books.part.dart';
part 'reader_history/dialogs.part.dart';
part 'reader_history/companion.part.dart';
part 'reader_history/book_card_audio_actions.part.dart';
part 'reader_history/book_menu_actions.part.dart';

/// Stable gamepad/keyboard focus ids for the shelf chrome, used both to place
/// [FushiFocusTarget]s and to wire directional anchors (see
/// [FushiFocusController.registerDirectionalAnchor]). Kept as constants (not
/// derived per-instance ids) precisely so anchors can point at them by name.
const FushiFocusId kShelfImportFocusId = FushiFocusId('reader-shelf-import');

/// 库页条目分流：漫画独立书架只收 manga 源条目，普通书架反向排除它们。
///
/// PR#474 让同一个页面按 `mangaOnly` 服务两个入口。这条分流是用户直接可见的
/// （漫画从普通书架消失、只在漫画书架出现），提成纯函数后两侧共用同一个谓词：
/// 写反任何一侧都会同时破坏「漫画不在普通书架露出」和「漫画书架非空」，
/// 也就不可能只坏一半而没人发现（BUG-1164）。
///
/// 用一次相等判断代替两个分支：两页的条件天然互补，不需要 if/else。
List<MediaItem> filterShelfEntriesByMangaSplit(
  List<MediaItem> books, {
  required bool mangaOnly,
}) => books
    .where(
      (MediaItem item) =>
          (item.mediaSourceIdentifier == MangaFushiSource.kUniqueKey) ==
          mangaOnly,
    )
    .toList();

/// `reader_positions` 写入到达时，书架是立刻重算进度还是记一笔等切回再算。
///
/// 只在书架真被看着时（书架 tab 在前、没有书开着）重算：阅读器每翻几页就写一次
/// 位置，那时书架藏在阅读器后面，跟着重算整个书列表是白费；关书时
/// `ReaderFushiSource.onSourceExit` 自己会失效同一对缓存。
bool shouldReloadShelfProgressNow({
  required bool shelfVisible,
  required bool mediaOpen,
}) => shelfVisible && !mediaOpen;

/// 两个书架都不在前台（别的 tab / 书正开着）时到达的进度写入：只记一笔，切回
/// 任一书架再重算。阅读器每翻几页就写一次位置，不能让藏在后面的书架跟着重算
/// 整个书列表。
///
/// 书架与漫画书架共用同一对进度缓存 provider，欠账也只记一份：此前各记各的、
/// 且都按「书 tab 在前」判，停在漫画 tab 时到达的写入要等切到书 tab 才生效
/// （BUG-4847）。
final StateProvider<bool> _shelfProgressReloadOwedProvider =
    StateProvider<bool>((Ref ref) => false);

/// 藏在别的 tab / 别的库视图后面时不重建（[SectionDeferredBuild]）：首页切回时
/// 失效书列表 provider，藏着的书架与漫画书架不再各跟着整页重建四次
/// （BUG-4848），等切回书架再按新值构建一次。
class ReaderFushiHistoryPage extends HistoryReaderPage
    with SectionDeferredBuild {
  const ReaderFushiHistoryPage({
    this.mangaOnly = false,
    this.navigation,
    this.remoteBookSourcesLoader,
    this.remoteBookDownloadDestination,
    this.remoteBookImporter,
    this.remoteAudiobookFetcher,
    this.remoteAudiobookImporter,
    super.key,
  });

  /// 独立漫画书架只显示 `format='manga'`；普通书架则排除漫画。
  ///
  /// 两个入口仍复用本页的搜索、排序、标签、合集、进度和删除管线，不另建数据表。
  final bool mangaOnly;

  /// 库页视图导航条（由 [MediaLibraryShell] 传入，作为页头主内容与动作同一行）。
  /// 本页作为独立页面使用时为 null，页头与此前逐像素一致。
  final Widget? navigation;

  /// 测试注入点：书架的远端书来源（按优先级，互联 > 云盘），替代生产解析
  /// （`resolveShelfRemoteBookSources`）。空表 = 没有远端来源。
  final Future<List<RemoteBookClient>> Function()? remoteBookSourcesLoader;
  final Future<File> Function(RemoteBookInfo book)?
  remoteBookDownloadDestination;
  // 返回本地入库的 bookKey（生产路径来自 importSyncedBookFile）。
  final Future<String?> Function(File file)? remoteBookImporter;

  /// 测试注入：按远端 bookKey 下载有声书包，返回包文件（绕过真实互联后端）。
  final Future<File> Function(String remoteBookKey)? remoteAudiobookFetcher;

  /// 测试注入：导入有声书包（package + bookKeyOverride），绕过真实解包落盘。
  final Future<void> Function(File package, String? bookKeyOverride)?
  remoteAudiobookImporter;

  /// 测试钩子：按 mediaIdentifier 确定性打开书（绕开离屏不可靠的焦点卡激活——
  /// 焦点+Enter 在离屏 IndexedStack 下偶发不触发书卡 onTap）。走与书卡 onTap 同一
  /// 路径 appModel.openMedia。仅 debug/profile build 在 build 注册。
  @visibleForTesting
  static Future<void> Function(String mediaIdentifier)? debugOpenBook;

  @override
  BaseHistoryPageState<BaseHistoryPage> createState() =>
      _ReaderFushiHistoryPageState();
}

/// 书架画的 AppModel 状态。书单、封面、合集、阅读状态各走自己的 provider / 表变更流。
final AppModelScope _shelfScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => (
    model.moduleVisibility,
    prefs.showRemoteEntries,
    prefs.getPref(kLibraryGridColumnsPrefKey),
    prefs.shelfSortModeName,
    prefs.shelfReadStatusFilterName,
    prefs.libraryManualOrder('book'),
    prefs.libraryManualOrder('manga'),
  ),
);

class _ReaderFushiHistoryPageState<T extends HistoryReaderPage>
    extends HistoryReaderPageState
    with LibraryReorderHost<BaseHistoryPage> {
  @override
  AppModelScope get appModelScope => _shelfScope;

  ReaderFushiHistoryPage get _pageWidget => widget as ReaderFushiHistoryPage;
  bool get _mangaOnly => _pageWidget.mangaOnly;

  /// 「同时删除统计数据」勾选行的副标题：漫画库与书架各说各的统计口径。
  String get _statisticsSubtitle => _mangaOnly
      ? t.delete_statistics_manga_desc
      : t.delete_statistics_book_desc;

  @override
  MediaType get mediaType => mediaSource.mediaType;

  /// 本页自己的滚动控制器。书架与漫画库是同一个页面类、取同一个
  /// `ReaderFushiSource.instance.mediaType`，两个 tab 保活并存；共用
  /// `mediaType.scrollController` 会让一个控制器附着两个位置，`thumbVisibility`
  /// 常显的滚动条（现为 [FushiScrollbar]）每次依赖变化都断言（BUG-1181 遗留）。
  final ScrollController _shelfScrollController = ScrollController();

  @override
  ReaderFushiSource get mediaSource => ReaderFushiSource.instance;

  Future<Map<String, _AudiobookInfo>>? _batchAudiobookInfoFuture;
  Map<String, _AudiobookInfo> _batchAudiobookInfoResult = const {};

  /// 拖拽导入：书卡登记表，范型 = bookKey。书卡经 [CardDropZone] 注册自身屏幕
  /// 矩形，落点命中后据此找到目标书 key（字幕/音频附加到该书）。
  final CardDropRegistry<String> _cardDropRegistry = CardDropRegistry<String>();

  /// 库内 part 文件（extension）改状态的入口：扩展不被视作 State 子类实例成员，
  /// 直接调 @protected 的 setState 会报 invalid_use_of_protected_member。由本 State
  /// 子类持有的这个转发器统一承接，零行为变化（仅转发）。
  void _rebuild(VoidCallback fn) => setState(fn);

  /// Dual-screen companion (Library tab, Main mode): see
  /// `reader_history/companion.part.dart`.
  late final LibraryCompanionHook _companion = _createShelfCompanion();

  /// The card whose long-press menu is open (companion highlight).
  FushiFocusId? _companionPressedId;

  /// The "continue reading" hero's book (its card has a fixed focus id).
  MediaItem? _companionHero;

  /// The companion highlight's cover, probed once per item.
  String? _companionCoverKey;
  String _companionCoverPath = '';

  /// 「功能模块」可见性快照（书架与它全部 part 共用的唯一读取口）。
  ///
  /// 用 [appModelNoUpdate]：本 getter 也会在 prefsRepo 回调 / 拖放回调等 build 之外
  /// 的时机被调用，那里 `ref.watch` 非法（与本页 `_shouldLoadRemoteBooks` 同款理由）；
  /// AppModel 是全局单例，读到的 pref 恒为当前真值。
  /// [AppModel.moduleVisibility] 每读一次都重新合成一个 Set——同一帧要连问几个模块
  /// 时先落成局部变量。
  ModuleVisibility get _moduleVisibility => appModelNoUpdate.moduleVisibility;

  Future<Map<String, _AudiobookInfo>> _loadAllAudiobookInfo() async {
    final repo = AudiobookRepository(appModel.database);
    final allAudiobooks = await repo.buildBookKeyMap();
    final result = <String, _AudiobookInfo>{};
    // 健康度就在已读出的 audiobooks 行上（唯一真相），不再逐本另查。
    for (final entry in allAudiobooks.entries) {
      result[entry.key] = _AudiobookInfo(
        hasAudiobook: true,
        healthKind: AudiobookHealth.fromAudiobook(entry.value).kind,
      );
    }
    _batchAudiobookInfoResult = result;
    return result;
  }

  _AudiobookInfo _getAudiobookInfo(String bookKey) {
    return _batchAudiobookInfoResult[bookKey] ??
        const _AudiobookInfo(
          hasAudiobook: false,
          healthKind: HealthKind.notApplicable,
        );
  }

  /// 批量选择状态机（与视频库 tab 共用同一个 [MediaSelectionController]）：模式位、
  /// 散卡选中集、合集整选集、Shift / 长按扫选的锚点全在里面。下面三个 getter 保留
  /// 旧字段名，让本页几十处读取点原样成立。
  final MediaSelectionController _selection = MediaSelectionController();

  bool get _selectionMode => _selection.active;

  Set<String> get _selectedKeys => _selection.looseKeys;

  /// 多选态合集整选（块2）：选中合集 id 集，与散卡选中集 [_selectedKeys] 并存。
  /// 组合三档（块3）与批量解散/删除（块4）都读这两个集。
  Set<int> get _selectedCollectionIds => _selection.collectionIds;

  /// 当前渲染成合集格子的合集 id 列表（[_buildBodyWithSrtBooks] 每帧写入），供
  /// 全选 / 反选把可见合集纳入整选集。
  List<int> _visibleCollectionIds = const <int>[];

  /// 本页合集卡的成员数，发布给「管理合集」页（与卡片「N 卷 / N 项」同源）。
  final CollectionDisplayCounts _collectionDisplayCounts =
      CollectionDisplayCounts();

  /// 合集格子里折进去的远端占位成员（合集 id → 成员槽，组内序），与
  /// [_visibleCollectionIds] 同帧、同一份 shelfGroups 推出（BUG-3337）：多选里勾了
  /// 合集再点「下载」，下的就是这个合集格子里画着的那些云端成员——此前批量下载只认
  /// 散卡远端键，只勾合集时按钮恒灰。
  Map<int, List<_ShelfBookSlot>> _remoteMembersByCollection =
      const <int, List<_ShelfBookSlot>>{};
  // The manager owns active transfers. Reserve the rest of each serial batch
  // until dispatch finishes, including while the first transfer is in flight.
  final Set<String> _reservedRemoteBookTasks = <String>{};
  List<MediaItem> _visibleEpubBooks = const [];

  /// 待确认身份提醒条的刷新信号（库管家每趟结束、手动搜索写回后；BUG-5283）。
  final PendingIdentityRefresh _pendingIdentityRefresh =
      PendingIdentityRefresh();
  List<SrtBook> _visibleSrtBooks = const [];
  Map<String, String> _epubCoverUrisByBookKey = const {};
  // TODO-1191：书架 SRT 卡长按菜单「查看插画」的 EPUB-backing 门控真值。
  // 收录当前 `books`（fushiBooksProvider 的全部 EpubBooks 行）解析出的 bookKey；
  // SRT 卡的 bookKey 命中此集合 = 有对应 EpubBooks 行（extractDir 存在），才对称
  // 展示「查看插画」。EPUB 未生成完（`srt_epub_not_ready`）的 SRT 书不在此集合，
  // 避免展示打不开的死项。生成型 EPUB（TextToEpub，无真实插图）仍展示，交由
  // IllustrationsViewerPage（阅读器内同一份插图册）的 `reader_gallery_empty`
  // 空态友好兜底。
  Set<String> _epubBackedBookKeys = const {};

  // BUG-728：EPUB-backed 有声书在书架**只渲染成 SRT 卡**（其 EpubBooks 行被
  // `srtBookKeys` 过滤出 EPUB 卡列表），而 SRT 卡以前不画进度条。这里收录当前
  // `books`（fushiBooksProvider）里每本 EpubBooks 行**已算好的** position/duration
  // （经 [ReaderFushiSource.computeBookProgress]，含听书 normCharOffset 回退），
  // 供 SRT 卡按 bookKey 复用同一进度，无需重复读 DB / 重算。
  Map<String, ({int position, int duration})> _epubProgressByBookKey = const {};

  // 反馈 Ndnxy3mNdG：SRT 卡打开哪个阅读器、原书卡要不要被它顶替，都取决于配对书的
  // [BookFormat]。这里收录全量书架行的 format（由卡上已派生的
  // `mediaSourceIdentifier` 经 [ReaderFushiSource.formatForMediaSourceKey] 反查，
  // 不再读库），与 [_epubProgressByBookKey] 同源同时机。
  Map<String, BookFormat> _bookFormatByBookKey = const {};

  Future<_RemoteBookState?>? _remoteBooksFuture;
  // BUG-992：上次成功的远端书态，自动刷新重拉（future→waiting）时沿用，避免闪屏。
  _RemoteBookState? _lastRemoteState;

  /// 排序交互重设计层次 A：当前排序方式（偏好 `shelf_sort_mode` 持久化，默认
  /// 最近阅读=历史序，现状零变化）。旧 `ShelfEntries.sortOrder` 手动权重已废弃；
  /// 「手动」的顺序存在偏好 `library_manual_order::book` / `::manga`。
  ///
  /// 两项都现读偏好、不在页面里另存一份：书架与漫画库是两个同时活着的页面、共用
  /// 排序方式，另存的话在一边改了、或切了配置，另一边停在旧排序。
  ShelfSortMode get _sortMode =>
      ShelfSortMode.fromName(appModel.prefsRepo.shelfSortModeName);
  Future<void>? _shelfMapsFuture;

  /// 「手动」排序的名次表（单元 tieKey → 下标），见 [compareShelfSortKeys]。
  Map<String, int> get _manualRanks => _manualRanksPref.of(
    appModel.prefsRepo.libraryManualOrder(_manualOrderLibrary),
  );
  final DecodedPref<Map<String, int>> _manualRanksPref =
      DecodedPref<Map<String, int>>(decodeShelfManualOrder);

  /// 排序模式（条目菜单「排序」进入，[LibraryReorderHost]）：主网格换成拖排网格，
  /// 触屏按住即拖，底部「完成」退出。
  bool _reordering = false;

  /// 本帧按当前排序排好、尚未经标签筛选的全部单元 tieKey：进排序模式时用它给
  /// 手动序播种（被筛掉的单元也按原位排进去）。
  List<String> _sortedUnitKeys = const <String>[];

  /// 书架与漫画库各存一份手动序（同一页面类，单元集合不同）。
  String get _manualOrderLibrary => _mangaOnly ? 'manga' : 'book';

  /// P5-A：书架搜索词（原文，匹配时才归一化）。**刻意不持久化**——下次进书架还
  /// 挂着上次的搜索词只会让人以为书没了（与游戏库页同一决定）。
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  /// 单行页头的可展开搜索（2026-10-14）：平时是页头里的 🔍，点开整行换成搜索
  /// 栏；搜索词仍是上面的 [_searchQuery]（不落库）。书架 / 漫画库各一份焦点 id。
  late final FushiHeaderSearchController _headerSearch =
      FushiHeaderSearchController(
        textController: _searchController,
        buttonFocusId: FushiFocusId(
          _mangaOnly ? 'manga-library-search' : 'book-library-search',
        ),
        hintText: t.library_search,
        fieldKey: const ValueKey<String>('shelf_search_field'),
        onQueryChanged: (String value) => setState(() => _searchQuery = value),
      );

  /// 页头「排序与筛选」按钮打开的菜单（常驻锚点见 [_buildSortMenuAnchor]）。
  final FushiHeaderMenuController _sortMenu = FushiHeaderMenuController();

  /// BUG-2327：书架搜索命中判据，**四路**卡源（本地 EPUB / 本地 SRT / 远端 EPUB
  /// 占位 / 远端 SRT 占位）共用同一口径 [matchesMediaSearch]（空查询恒命中）。
  /// 此前只裁本地 EPUB 列表，其余三路走未过滤源——挂了有声书的书本身就以 SRT 卡
  /// 渲染，用户实报「书架搜索不生效」。
  bool _matchesShelfSearch(Iterable<String> titles) =>
      matchesMediaSearch(query: _searchQuery, titles: titles);

  /// 搜索栏「阅读状态」下拉（null = 全部）。与搜索词不同，**持久化**到偏好
  /// `shelf_read_status_filter`：这是用户刻意选的视图（同排序方式、游戏库页游玩
  /// 状态筛选），重启就丢等于每次打开都要重选（用户实报）。现读偏好，切配置当场跟上。
  ShelfReadStatus? get _readStatusFilter => ShelfReadStatus.values
      .asNameMap()[appModel.prefsRepo.shelfReadStatusFilterName];

  void _setReadStatusFilter(ShelfReadStatus? value) {
    unawaited(
      appModel.prefsRepo.setShelfReadStatusFilterName(value?.name ?? ''),
    );
    setState(() {});
  }

  /// 本地书（EPUB / 漫画 / SRT 有声书的配对 bookKey）的阅读状态，本页唯一的读完
  /// 判据：读完看 [_completedBookKeys]（`EpubBooks.completedAt`），否则看位置是否
  /// 到达末尾，在读 / 未读看进度（无进度 = 未读），口径即 [classifyShelfReadStatus]。
  /// 状态筛选、书架概览统计、合集成员信息（[_collectionMemberInfo] /
  /// [_slotContinueInfo]）与合集进度条都从这里取，不各自再判。
  ShelfReadStatus _bookReadStatus({
    required String? bookKey,
    required ({int position, int duration})? progress,
  }) => classifyShelfReadStatus(
    completed:
        bookKey != null &&
        bookKey.isNotEmpty &&
        _completedBookKeys.contains(bookKey),
    position: progress?.position ?? 0,
    duration: progress?.duration ?? 0,
  );

  /// 阅读状态筛选命中判据，本地 EPUB / 漫画卡与 SRT 有声书卡共用（[_bookReadStatus]）。
  bool _matchesReadStatusFilter({
    required String? bookKey,
    required ({int position, int duration})? progress,
  }) {
    final ShelfReadStatus? filter = _readStatusFilter;
    if (filter == null) return true;
    return _bookReadStatus(bookKey: bookKey, progress: progress) == filter;
  }

  String _readStatusLabel(ShelfReadStatus status) => switch (status) {
    ShelfReadStatus.unread => t.shelf_filter_read_status_unread,
    ShelfReadStatus.reading => t.shelf_filter_read_status_reading,
    ShelfReadStatus.finished => t.shelf_filter_read_status_finished,
  };

  /// 层次 C：`'mediaType|entryKey' → 该条目在其主折叠合集里的 sortIndex`（组内序
  /// 真相源，与详情页 `getCollectionItems` 同源）。
  Map<String, int> _memberSortIndex = const <String, int>{};

  /// 「导入时间」排序用：epub bookKey → importedAt 毫秒（MediaItem 不携带导入
  /// 时间；SRT 卡的 SrtBook 自带）。
  Map<String, int> _epubImportedAtByKey = const <String, int>{};

  /// v82：epub bookKey → 稳定 uid（[bookLastReadAtProvider] 的键换算表，与
  /// [_epubImportedAtByKey] 同批预取）。v83 起同时是合集域的换算表：成员表
  /// epub entryKey = uid，页面身份（选择键/MediaItem）仍是 bookKey，查归属映射
  /// 或落 addToCollection 前都经此表单向换算。
  Map<String, String> _epubUidByKey = const <String, String>{};

  /// 已标记「读完」的书 bookKey 集合（EpubBooks.completedAt 非 null 的单一真值）。
  /// EPUB 小说卡按自身 bookKey、有声书 SRT 卡按其配对 bookKey 命中同一集合，供概览
  /// 「Completed」统计、卡片完成视觉、菜单「标记/取消」标签联动。随 [_loadShelfMaps]
  /// 一次性预取，手动切换或删书后 `_shelfMapsFuture = _loadShelfMaps()` 重取。
  Set<String> _completedBookKeys = const <String>{};

  /// 统一合集 Phase 4：书籍合集字典（id → 行）+ 条目折叠归属（'mediaType|entryKey' →
  /// 最小 collectionId），与上述映射同一次 [_loadShelfMaps] 预取，替代 Series 折叠。
  Map<int, MediaCollectionRow> _collectionsById =
      const <int, MediaCollectionRow>{};
  Map<String, int> _primaryCollectionByEntry = const <String, int>{};

  /// 合集刮削资料（collectionId → 行）与附加图组里**文件还在**的横版背景图 /
  /// 艺术字路径（collectionId → 绝对路径），与 [_collectionsById] 同一次
  /// [_loadShelfMaps] 各一条查询批量预取（与视频页同口径：一次取全部
  /// media_images 按归属分桶），build 里不再逐卡查库 / 探文件。有任一项的合集
  /// 在色块布局下画系列色块（[_shelfCollectionSeriesMeta]）。
  Map<int, CollectionScrapeMetaRow> _collectionScrapeMetaById =
      const <int, CollectionScrapeMetaRow>{};
  Map<int, String> _collectionBackdropPathById = const <int, String>{};
  Map<int, String> _collectionLogoPathById = const <int, String>{};

  /// 单本条目（书 / 漫画 / 字幕书）自己的刮削资料（`item_scrape_meta`）与附加图
  /// （`item_images`）里**文件还在**的横版背景图 / 艺术字路径，键
  /// `'mediaType|entryKey'`（epub uid / srt uid，与合集成员同一身份）。与合集映射
  /// 同一次 [_loadShelfMaps] 各一条查询批量预取、存在性在那里探好，build 零 IO。
  /// 有任一项的单本在色块布局下画系列色块（[_itemSeriesMetaFor]）。
  Map<String, ItemScrapeMetaRow> _itemScrapeMetaByKey =
      const <String, ItemScrapeMetaRow>{};
  Map<String, String> _itemBackdropPathByKey = const <String, String>{};
  Map<String, String> _itemLogoPathByKey = const <String, String>{};

  /// 当前的远端书来源（按优先级；互联与云盘并存，拍板台 pr4581-remote-sources）。
  /// 每本远端书归哪个来源见 [_RemoteBookState.bookSources]。
  List<RemoteBookClient> _remoteBookSources = const <RemoteBookClient>[];

  /// 远端清单的共享 TTL 缓存（BUG-1180）。与视频页 / 首页 dashboard 同一实例
  /// （app 级 provider），所以「首页刚拉过书列表、切到书架」不会再问对端要一次。
  RemoteLibraryCache get _remoteCache => ref.read(remoteLibraryCacheProvider);

  /// 上一次取数时 [_shouldLoadRemoteBooks] 的值（BUG-1182）。null = 还没取过。
  /// 用于识别「显示远端条目」开关翻转，翻转时重新取数。
  bool? _remoteGateAtLastLoad;

  /// 上次取远端列表时的「仅从本机移除」清单签名（见 [_onPrefsChangedForRemoteGate]）。
  String _hiddenRemoteBooksAtLastLoad = '';

  // 远端书 / 纯 SRT 有声书的下载进度与失败态不再挂本页 State（旧
  // `_downloadingBooks` 已删，BUG-1561 书侧补齐）：任务活在 app 级
  // InterconnectDownloadManager，占位卡经 _remoteBookTaskBadge 按任务状态渲染。

  /// 已在本机落地、但所属下载任务还没跑完的本地书键（本帧快照，取自
  /// [InterconnectDownloadManager.landedBookKeysSignature]，build 里 watch）。
  ///
  /// 远端书是「拉正文 → 导入 + 回填进度 → 拉有声书」一条任务：正文一落库，占位卡
  /// 就让位给本地卡（[_onRemoteBookLanded]），任务却还在跑。本地 EPUB 卡 / SRT 卡
  /// 据此继续画**同一个任务**的进度遮罩（阶段名 + 百分比，[_landedDownloadOverlay]），
  /// 不再是 BUG-990 那个不带数字的转圈。登记在 app 级任务上（不是本页 State），
  /// 切走书架再回来照样接得上。
  Set<String> _landedBookKeys = const <String>{};

  /// 正文已落地、有声书包下载失败的本地书键（同上，取自
  /// [InterconnectDownloadManager.failedLandedBookKeysSignature]）：书卡副行写
  /// 「有声书下载失败」，书照常可读；补拉入口在书卡菜单（BUG-2505）。
  Set<String> _failedLandedBookKeys = const <String>{};

  /// 已在本机落地、但远端清单还没按新本地状态重新去重的对端书（键 =
  /// [RemoteBookInfo.downloadId]，BUG-3452）。渲染时跳过它们的占位卡；由
  /// [_onRemoteBookLanded] 写入，那一轮远端清单回来后摘除。
  final Set<String> _landedRemoteDownloadIds = <String>{};

  /// 上一次看任务表时，正文已落地、还在跑的整书下载任务（见
  /// [_onRemoteBookDownloadsChanged]）。
  Set<String> _landedBookTaskIds = const <String>{};

  /// 本地卡在所属下载任务还没跑完时叠的进度遮罩；[bookKey] 不在
  /// [_landedBookKeys] 时返回 null（不叠）。
  ///
  /// 订阅挂在遮罩自己这层 [Consumer] 上、只 select 整数百分比与阶段（BUG-2944 /
  /// BUG-3337 同范式）：字节回报不整页重建，合集详情页里的成员卡也跟着走。
  Widget? _landedDownloadOverlay(String? bookKey) {
    if (bookKey == null || !_landedBookKeys.contains(bookKey)) return null;
    return Consumer(
      key: ValueKey<String>('landed_download_$bookKey'),
      builder: (BuildContext context, WidgetRef ref, Widget? _) {
        final InterconnectDownloadBadgeState? task = ref.watch(
          interconnectDownloadManagerProvider.select(
            (InterconnectDownloadManager m) => m.landedBadgeStateFor(bookKey),
          ),
        );
        if (task == null || task.status != InterconnectDownloadStatus.running) {
          return const SizedBox.shrink();
        }
        return RemoteDownloadProgressBadge(
          progress: _stageOverlayProgress(task),
          tooltip: _stageStatusText(task),
          caption: task.stage == null
              ? null
              : interconnectDownloadStageLabel(task.stage!),
        );
      },
    );
  }

  /// 遮罩环的值：导入阶段与尚无回报时为 null（不定态），其余为当前阶段进度。
  double? _stageOverlayProgress(InterconnectDownloadBadgeState task) =>
      task.percent < 0 || task.stage == InterconnectDownloadStage.importing
      ? null
      : task.percent / 100;

  /// 一行状态文字：多阶段任务写「有声书 45%」，单阶段任务写「45%」。
  String _stageStatusText(InterconnectDownloadBadgeState task) {
    final InterconnectDownloadStage? stage = task.stage;
    if (stage != null) {
      return interconnectDownloadStageStatus(stage, task.percent);
    }
    return task.percent < 0 ? t.remote_book_downloading : '${task.percent}%';
  }

  VideoBookRepository get _videoRepo => VideoBookRepository(appModel.database);

  double _gridExtent(BuildContext context, BoxConstraints constraints) {
    return readerShelfGridExtentForLayout(
      mediaWidth: MediaQuery.sizeOf(context).width,
      contentWidth: constraints.maxWidth,
    );
  }

  /// 书 [bookKey] 的「不可用 / 原件已变更」状况（整表由 [bookSourceConditionsProvider]
  /// 在后台算好，这里只查表；还没算完 / 没有状况时 null）。
  BookSourceCondition? _bookSourceCondition(String? bookKey) => bookKey == null
      ? null
      : ref.watch(bookSourceConditionsProvider).valueOrNull?[bookKey];

  void _refreshSrtBooks() {
    // 用户刷新书架：来源盘重新挂上 / 掉线不写库，状况表要跟着重探一次。
    ref.invalidate(bookSourceConditionsProvider);
    ref.invalidate(srtBooksProvider);
    _batchAudiobookInfoFuture = null;
    _batchAudiobookInfoResult = const {};
    _refreshRemoteBooks();
  }

  void _toggleSelectionMode() {
    setState(() {
      _reordering = false;
      _selection.toggleMode();
    });
  }

  @override
  VoidCallback? get libraryReorderEntry =>
      _selectionMode ? null : _startReorder;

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

  /// 桌面常态网格的直拖重排（[LibraryDragReorderScope]）：任何排序下都可拖，拖一次
  /// 即把当前显示顺序连同这次移动存为手动序（与合集详情页同一语义）。
  void _onShelfDragReorder(List<String> visible, int from, int to) {
    _adoptManualSort();
    _onShelfReorder(visible, from, to);
  }

  void _endReorder() => setState(() => _reordering = false);

  void _setManualOrder(List<String> order) {
    unawaited(
      appModel.prefsRepo.setLibraryManualOrder(
        _manualOrderLibrary,
        encodeShelfManualOrder(order),
      ),
    );
  }

  /// 排序模式里的一次拖动：[visible] 是网格上的单元（显示顺序）。没有名次的单元
  /// 显示在最前（[compareShelfSortKeys]），按显示顺序补进完整手动序再合并。
  void _onShelfReorder(List<String> visible, int from, int to) {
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

  void _exitSelectionMode() {
    setState(_selection.exit);
  }

  /// 散卡点击：普通点击切换 + 设锚点，Shift + 点击选中锚点到该卡的可见区间。
  void _toggleSelection(String key) {
    setState(
      () => _selection.applyTap(SelectionSlot.loose(key), selectionTapKind()),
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

  /// 散卡组的多选键（与 [_selectAll] 同一套：EPUB 用 `mediaIdentifier`、SRT 用
  /// `srt_` 前缀 uid；远端占位卡用 [_remoteBookSelectionKey] /
  /// [_remoteSrtSelectionKey]）。
  ///
  /// BUG-2458：远端占位卡此前返回 null = 不可多选，多选态点云书直接开下载。远端
  /// 键与本地键同住一个选中集（卡片勾选态 / 计数 / Shift 区间选 / 长按扫选全复用），
  /// 只在批量动作那层按 [_isRemoteSelectionKey] 分流：本地三动作只吃本地键、
  /// 「下载」只吃远端键。
  String? _looseSelectionKey(_ShelfBookSlot slot) {
    final MediaItem? epub = slot.epub;
    if (epub != null) return epub.mediaIdentifier;
    final SrtBook? srt = slot.srt;
    if (srt != null) return 'srt_${srt.uid}';
    final RemoteBookInfo? remote = slot.remote;
    if (remote != null) return _remoteBookSelectionKey(remote);
    final RemoteAudiobookInfo? remoteSrt = slot.remoteSrt;
    if (remoteSrt != null) return _remoteSrtSelectionKey(remoteSrt);
    return null;
  }

  /// 选中集里的本地条目键（EPUB / SRT）：组合 / 打标签 / 删除三个本地动作的输入。
  Set<String> get _selectedLocalKeys => <String>{
    for (final String key in _selectedKeys)
      if (!_isRemoteSelectionKey(key)) key,
  };

  /// 选中集里的远端占位键：批量「下载」的输入。
  Set<String> get _selectedRemoteKeys => <String>{
    for (final String key in _selectedKeys)
      if (_isRemoteSelectionKey(key)) key,
  };

  @override
  void initState() {
    super.initState();
    // 后台同步（关书后 / 启动）把合集成员落库后，只会 refreshTab() 通知本 tab；但
    // 折叠映射（_collectionsById / _primaryCollectionByEntry / _memberSortIndex）走
    // 非响应式的 _shelfMapsFuture，只在首帧 `??=` 懒加载一次，父 setState 不会让它
    // 重跑（本 State 存活、future 非 null）。这里显式监听刷新信号重载映射，使后台
    // 合集同步落库后书架立即成组（否则合集不渲染，直到重启 app）。
    listenTo(mediaType.tabRefreshNotifier, _reloadShelfMapsOnTabRefresh);
    // 合集自设封面 / 远端书封面的文件缺失是后台探到的：探到后换成回退封面。
    listenTo(LocalCoverPresence.instance, () => _rebuild(() {}));
    // BUG-1699：refreshTab 信号只覆盖「谁写库谁记得通知」登记过的路径（全量同步
    // 收尾的 refreshAfterSyncRun）；防抖轻量合集同步（runCollectionsOnly）与其它
    // 写入者没有登记，落库后书架照旧散卡。直接订阅合集两张表的数据层信号，任何
    // 写入者天然覆盖。
    ownSubscription(
      appModelNoUpdate.database.watchCollectionTablesChanged().listen(
        _onCollectionTablesChanged,
      ),
    );
    // BUG-4521：分卷归组（[_loadShelfMaps] 里的 BookSeriesGrouper）同样要跟着
    // 「书架上有哪些书」走。书列表 provider 自 BUG-793 起订阅书 / 有声书集合，
    // 任何导入路径落库都会刷新，但归组映射不会：mokuro 目录 / 导入对话框 / 拖放
    // 导入的第 2 卷只出现成散卡，直到别的事碰巧重载映射。订阅书 / 有声书行的
    // 插入与删除，与合集表同一个合并窗口。
    ownSubscription(
      appModelNoUpdate.database.watchShelfBookSetChanged().listen(
        _onCollectionTablesChanged,
      ),
    );
    // 单本刮削资料 / 附加图（刮削写回、控制通道脚本、删书清行）：系列色块的
    // 背景图 / 概览走 [_loadShelfMaps] 预取映射，同一个合并窗口重载。
    ownSubscription(
      appModelNoUpdate.database.watchItemScrapeChanged().listen(
        _onCollectionTablesChanged,
      ),
    );
    // 阅读进度同理：本机作为互联 host 时，对端推来的进度经 putBookProgress 直接
    // 落书级进度（reader_positions / 漫画章状态），不经本机同步收尾的 refreshTab，书架进度条与「继续阅读」
    // 会一直停在旧值（手机读到 2%，电脑书架仍显示 17%）。订阅表信号，任何写入者
    // 天然覆盖。
    ownSubscription(
      appModelNoUpdate.database.watchBookPositionsChanged().listen(
        _onReaderPositionsChanged,
      ),
    );
    // 统一下载中心：mokuro.moe 卷经漫画下载服务后台落库（可能在「在线目录」
    // 页关闭后才完成）。监听 mokuroImportedCount 增量失效书架 provider，取代旧的
    // 「对话框关闭回传导入数」信号（该信号已随对话框改队列化而移除）。
    _mokuroImported = ref
        .read(appProvider)
        .mangaDownloadService
        .mokuroImportedCount;
    _mokuroImportedSeen = _mokuroImported!.value;
    listenTo(_mokuroImported!, _onMokuroImportedChanged);
    // BUG-992：顶层 tab IndexedStack 保活（BUG-750）后，切回书架不再隐式重拉远端书 →
    // 远端占位卡 + 书库概览总数要等用户手动下拉刷新才补齐。监听全局 tab 信号，切回
    // 书架 tab 时自动重拉一次远端（缓存 _lastRemoteState 顶住 waiting、不闪屏）。
    //
    // 互联完整支持批次：漫画实例现在也消费远端（远端漫画占位卡 + 漫画包下载），
    // 两个实例都订阅。BUG-1181 担心的重复网络由共享 TTL 清单缓存（BUG-1180）吸收，
    // 两个实例命中同一份清单。
    listenTo(homeShellTabNotifier, _onShellTabActivated);
    listenTo(
      ref.read(interconnectDownloadManagerProvider),
      _onRemoteBookDownloadsChanged,
    );
    // 首页「最近添加」系列合并卡点开 = 请本页打开对应合集（H8）。
    listenTo(shelfCollectionOpenRequest, _onCollectionOpenRequested);
    // Kavita 绑定书：服务器端改了进度时静默对账，采用后刷新书架进度条。
    final AppLifecycleListener kavitaLifecycle = AppLifecycleListener(
      onResume: _onResumeForKavita,
    );
    onTeardown(kavitaLifecycle.dispose);
    _reconcileKavitaProgress();
    // BUG-1182：「显示远端条目」开关落在 prefsRepo（独立 ChangeNotifier），不经
    // AppModel 通知，本页不会因它重建 → 门控翻转后既不重取也不重渲染。显式订阅。
    // 用 appModelNoUpdate：initState 里读 appModel 会走 ref.watch，触发
    // 「initState 完成前依赖 InheritedWidget」断言。
    listenTo(appModelNoUpdate.prefsRepo, _onPrefsChangedForRemoteGate);
    _hiddenRemoteBooksAtLastLoad = _hiddenRemoteBooksSignature();
  }

  /// prefsRepo 变更回调：只关心「显示远端条目」门控是否翻转（BUG-1182）。其余偏好
  /// 变动一概忽略——prefsRepo 的通知很频繁，不能每次都去动远端 future。
  ///
  /// 翻转时只触发一次重建，真正的重新取数交给 build 里那段门控比对（单一路径，避免
  /// 这里和 build 各自重取一遍）。
  void _onPrefsChangedForRemoteGate() {
    if (!mounted) return;
    // 「仅从本机移除」清单变了（隐藏 / 撤销 / 找回列表里恢复）：重取远端列表。
    final String hidden = _hiddenRemoteBooksSignature();
    if (hidden != _hiddenRemoteBooksAtLastLoad) {
      _hiddenRemoteBooksAtLastLoad = hidden;
      _refreshRemoteBooks();
      return;
    }
    if (_remoteGateAtLastLoad == null) return;
    if (_remoteGateAtLastLoad == _shouldLoadRemoteBooks) return;
    _rebuild(() {});
  }

  /// 隐藏清单的比对签名（偏好通知很频繁，只在清单真变时重取）。
  String _hiddenRemoteBooksSignature() => <String>[
    for (final HiddenRemoteBook h
        in appModelNoUpdate.prefsRepo.hiddenRemoteBooks)
      h.key,
  ].join('|');

  /// 回前台只在书架真的在屏上时对账：书架 tab 被选中、且上面没压着别的路由
  /// （阅读器开着回前台时不去动服务器进度——那本书归阅读器管）。
  void _onResumeForKavita() {
    if (!mounted || homeShellTabNotifier.value != HomeTab.books) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _reconcileKavitaProgress();
  }

  void _reconcileKavitaProgress() {
    if (!mounted) return;
    final AppModel model = appModelNoUpdate;
    unawaited(
      KavitaProgressRefresher.shared
          .refresh(
            db: model.database,
            servers: model.prefsRepo.kavitaServers,
            apiFor: KavitaApiRegistry.instance.apiFor,
          )
          .then((int adopted) {
            if (adopted > 0 && mounted) {
              ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
              ref.invalidate(bookLastReadAtProvider);
            }
          })
          .catchError((Object _) {}),
    );
  }

  /// 本实例所在的顶层 tab：漫画书架（`mangaOnly`）住在漫画 tab，其余住在书 tab。
  HomeTab get _shelfTab => _mangaOnly ? HomeTab.manga : HomeTab.books;

  /// 切回**本书架所在的** tab 时自动对账远端书（BUG-992）。别的 tab 的切换忽略。
  ///
  /// 书架与漫画书架是同一个 State 类的两个实例、都订阅这一个信号。此前两个实例
  /// 判的都是 `== HomeTab.books`：切到书 tab 时藏着的漫画书架跟着整页重建，而切到
  /// 漫画 tab 时漫画书架反而不对账（BUG-4847）。
  void _onShellTabActivated() {
    if (!mounted) return;
    final HomeTab active = homeShellTabNotifier.value;
    if (active == _shelfTab) {
      _reconcileKavitaProgress();
      unawaited(_reconcileRemoteBooksOnActivation());
      // 两个书架都不在前台时攒下的进度重算，谁先被切回来谁补（欠账两个实例
      // 共用一份，见 [_shelfProgressReloadOwedProvider]）。
      if (ref.read(_shelfProgressReloadOwedProvider)) _reloadBookProgress();
    }
  }

  Timer? _progressReloadDebounce;

  /// reader_positions 写入回调：防抖后失效书列表 / 最近阅读时刻两个缓存 provider。
  void _onReaderPositionsChanged(void _) {
    _progressReloadDebounce?.cancel();
    _progressReloadDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final HomeTab active = homeShellTabNotifier.value;
      final bool mediaOpen = appModelNoUpdate.isMediaOpen;
      if (shouldReloadShelfProgressNow(
        shelfVisible: active == _shelfTab,
        mediaOpen: mediaOpen,
      )) {
        _reloadBookProgress();
        return;
      }
      // 另一个书架实例正被看着：这次写入归它当场重算，这里不记欠账。
      final bool otherShelfShowing =
          !mediaOpen && (active == HomeTab.books || active == HomeTab.manga);
      if (otherShelfShowing) return;
      ref.read(_shelfProgressReloadOwedProvider.notifier).state = true;
    });
  }

  void _reloadBookProgress() {
    ref.read(_shelfProgressReloadOwedProvider.notifier).state = false;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(bookLastReadAtProvider);
  }

  /// tabRefreshNotifier 回调：重载书架合集折叠映射。后台合集同步（仅
  /// collectionsUpdated>0）现也触发 refreshTab（`SyncHostAssembly.refreshAfterSyncRun`），
  /// 落到这里重载 _shelfMapsFuture，让新同步进来的合集成员立即成组。
  void _reloadShelfMapsOnTabRefresh() {
    if (!mounted) return;
    // 同步拉回对端更远的阅读进度（localBookProgressPulled>0 同样走 refreshTab）
    // 时，书列表 / 最近阅读时刻 provider 的缓存也必须失效——否则书架进度条与
    // 「最近阅读」排序停在旧值，要下拉刷新或重启才对（BUG-686 只修了触发信号，
    // 消费端一直没接上这两个缓存）。
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(bookLastReadAtProvider);
    setState(() {
      _shelfMapsFuture = _loadShelfMaps();
    });
  }

  /// BUG-1699：合集表变更订阅的合并窗口（同视频页 _onCollectionTablesChanged，
  /// 同步/导入批量落库合并成一次映射重载）。
  Timer? _collectionsReloadDebounce;

  /// BUG-1699：合集表写入回调——重载书架折叠映射（只动 _shelfMapsFuture，不
  /// invalidate 书列表 provider：合集归属变化不改变书行本身）。书 / 有声书集合
  /// 变化（BUG-4521）也走这里：重载时先跑分卷归组。
  void _onCollectionTablesChanged(void _) {
    _collectionsReloadDebounce?.cancel();
    _collectionsReloadDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {
        _shelfMapsFuture = _loadShelfMaps();
      });
    });
  }

  /// mokuro.moe 卷新建书行的计数（`MangaDownloadService.mokuroImportedCount`，
  /// app 级；initState 挂监听、dispose 摘除）。
  ValueNotifier<int>? _mokuroImported;
  int _mokuroImportedSeen = 0;

  void _onMokuroImportedChanged() {
    if (!mounted) return;
    final int imported = _mokuroImported?.value ?? 0;
    if (imported == _mokuroImportedSeen) return;
    _mokuroImportedSeen = imported;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(srtBooksProvider);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _companion.attach(
      context,
      focusChanges: FushiFocusRoot.maybeControllerOf(context),
    );
  }

  @override
  void dispose() {
    _pendingIdentityRefresh.dispose();
    _companion.dispose();
    _collectionDisplayCounts.dispose();
    _memberInfoRevision.dispose();
    _headerSearch.dispose();
    _searchController.dispose();
    _shelfScrollController.dispose();
    _collectionsReloadDebounce?.cancel();
    _progressReloadDebounce?.cancel();
    assert(() {
      ReaderFushiHistoryPage.debugOpenBook = null;
      return true;
    }());
    super.dispose();
  }

  /// 合集详情页成员信息（最后阅读 / 进度 / 读完）的版本号：源数据 provider 刷新、
  /// 本页重建完之后 +1，详情页订阅它重算「继续阅读」（4h4uGUck4k）。书架映射重载
  /// 完（[_loadShelfMaps]）也 +1：详情页 hero 借的成员刮削资料 / 背景图
  /// （`collectionSeriesFallback`，含「获取各卷封面与横幅」贴上的横幅，BUG-6012）
  /// 读的就是这些映射。单本详情页同样订阅它重取书架侧状态
  /// （[BookDetailPage.shelfChanges]）。
  final ValueNotifier<int> _memberInfoRevision = ValueNotifier<int>(0);

  void _bumpMemberInfoRevision() {
    // 等本页按新 provider 值重建完（_visibleEpubBooks 的进度在 build 里赋值）再通知。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _memberInfoRevision.value++;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 「已落地、任务未完」的本地书：只在有书落地 / 任务结束时变（签名按值比较），
    // 进度回报不触发本页重建——进度由各卡遮罩自己的 Consumer 订阅。
    final String landedSignature = ref.watch(
      interconnectDownloadManagerProvider.select(
        (InterconnectDownloadManager m) => m.landedBookKeysSignature,
      ),
    );
    _landedBookKeys = landedSignature.isEmpty
        ? const <String>{}
        : landedSignature.split('\n').toSet();
    final String failedSignature = ref.watch(
      interconnectDownloadManagerProvider.select(
        (InterconnectDownloadManager m) => m.failedLandedBookKeysSignature,
      ),
    );
    _failedLandedBookKeys = failedSignature.isEmpty
        ? const <String>{}
        : failedSignature.split('\n').toSet();
    ref.listen<AsyncValue<Map<String, int>>>(
      bookLastReadAtProvider,
      (_, __) => _bumpMemberInfoRevision(),
    );
    ref.listen<AsyncValue<List<MediaItem>>>(
      fushiBooksProvider(JapaneseLanguage.instance),
      (_, __) => _bumpMemberInfoRevision(),
    );
    // 导入 / 移除有声书只动字幕书单：详情页要换一张卡（[_shelfCardFor]）。漫画书架
    // 没有字幕书卡。
    if (!_mangaOnly) {
      ref.listen<AsyncValue<List<SrtBook>>>(
        srtBooksProvider,
        (_, __) => _bumpMemberInfoRevision(),
      );
    }
    // 读完集的唯一驱动：[completedEpubBookKeysProvider] 是 `epub_books.completed_at`
    // 的 drift watch 流，任何写口（本页菜单 / 批量、阅读器读到末尾、ctl / AI ops、
    // 互联同步）写库后都会推新值。这里同步本页镜像并重绘（卡片角标 / 概览统计 /
    // 状态筛选），再通知合集详情页重算成员信息；各写点不再各自失效或手改镜像。
    ref.listen<AsyncValue<Set<String>>>(completedEpubBookKeysProvider, (
      _,
      AsyncValue<Set<String>> next,
    ) {
      final Set<String>? keys = next.valueOrNull;
      if (keys == null) return;
      if (mounted) _rebuild(() => _completedBookKeys = keys);
      _bumpMemberInfoRevision();
    });
    // 卡片标题按书键现查显示名。
    ref.watch(displayTitleEditsProvider);
    final AsyncValue<List<MediaItem>> books = ref.watch(
      fushiBooksProvider(JapaneseLanguage.instance),
    );
    assert(() {
      ReaderFushiHistoryPage.debugOpenBook = (String mediaId) async {
        final List<MediaItem> items =
            ref
                .read(fushiBooksProvider(JapaneseLanguage.instance))
                .valueOrNull ??
            const <MediaItem>[];
        MediaItem? target;
        for (final MediaItem m in items) {
          if (m.mediaIdentifier == mediaId) {
            target = m;
            break;
          }
        }
        if (target == null) {
          return;
        }
        await appModel.openMedia(
          ref: ref,
          mediaSource: target.getMediaSource(appModel: appModel),
          item: target,
        );
      };
      return true;
    }());
    final AsyncValue<Set<String>?> filteredIds = ref.watch(
      filteredBookIdsProvider,
    );
    // BUG-940：合集标签维度（含全部选中标签的合集 id；null=无选中标签不过滤）。成员
    // 级标签过滤须并入此维度，否则「合集打了标签但成员没打」时成员被剥光、折叠不出
    // 合集组，合集永远筛不出来。
    final Set<int>? tagCollectionFilter = ref
        .watch(filteredCollectionIdsProvider)
        .valueOrNull;
    final allTags = ref.watch(allTagsProvider);

    // BUG-250: 书架批量选择模式（[_selectionMode]）活在本 tab 内容里，不是独立
    // route。顶层 HomePage 的 PopScope 对它无感，返回键会直接弹掉 root route 退
    // 出 App，而不是退出选择模式。这里像查词 tab（home_dictionary_page）一样用
    // 嵌套 PopScope 拦截：选择模式开启时 canPop=false，返回先退出选择模式。
    // 只在书架所在分区可见时拦（HBK-AUDIT-017）：停在「发现」等视图时，背后保活
    // 的书架多选不能吃掉返回键。
    return SectionPopScope(
      intercepting: _selectionMode || _reordering,
      onIntercept: _reordering ? _endReorder : _exitSelectionMode,
      child: FushiFileDropTarget(
        debugLabel: 'reader-shelf',
        onDrop: _handleShelfDrop,
        child: CardDropScope<String>(
          registry: _cardDropRegistry,
          child: DesktopContentLayout(
            kind: DesktopContentKind.readerShelf,
            child: Column(
              children: [
                // 页头 / 搜索筛选行 / 标签行（连同同步横幅）与库页外壳的浮动
                // 工具栏是同一组工具区：往下滚一起收起、往上滚一起弹回（同一个
                // [FushiFloatingChromeController]，与视频库同构）。工具区叠在
                // 正文上，收起只滑出画面、不改正文视口高度（BUG-2975）；正文主
                // 滚动视图把 [FushiFloatingChromeInset] 加成顶部内边距。不在外壳
                // 里时原样常驻（竖排）。
                Expanded(
                  child: FushiFloatingChromeOverlay(
                    chrome: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // 单行页头（2026-10-14）：页签 + 右侧 🔍 / 多选 / 排序 /
                        // 管理标签，搜索点开整行换成搜索栏；标签 chip 只在有
                        // 标签时在下面占一行。
                        _buildPageHeader(allTags.valueOrNull ?? const []),
                        _buildTagBar(allTags.valueOrNull ?? const []),
                        // 书 / 漫画没认出来时的常驻提醒（BUG-5283）：与视频库同一个
                        // 提醒条组件，只数本书架的媒体。
                        PendingIdentityBannerHost(
                          key: ValueKey<String>(
                            'pending-identity-host-${_pendingIdentityKind.wire}',
                          ),
                          kind: _pendingIdentityKind,
                          source: _pendingIdentitySource,
                          changes: _pendingIdentityRefresh.stream,
                          onOpen: _openPendingIdentity,
                        ),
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
                      onBoxSelectBegin: () =>
                          setState(_selection.beginBoxSelect),
                      onBoxSelectUpdate: (Set<SelectionSlot> slots) =>
                          setState(() => _selection.updateBoxSelect(slots)),
                      child: books.when(
                        // BUG-3337：书集合一变（下载 / 导入落库）fushiBooksProvider
                        // 就因依赖变化重算，AsyncValue 进 reload 态。默认
                        // skipLoadingOnReload=false 会把整个网格换成转圈再换回来——
                        // CustomScrollView 被卸掉重建，滚动位置归零跳回顶部，卡片
                        // 错峰进场再放一遍（用户：「整个书架刷新回流重排、回到顶部」）。
                        // 重算期间留着旧数据，新数据到了原地替换对应条目。
                        skipLoadingOnReload: true,
                        data: (bookList) {
                          _batchAudiobookInfoFuture ??= _mangaOnly
                              ? Future<Map<String, _AudiobookInfo>>.value(
                                  const <String, _AudiobookInfo>{},
                                )
                              : _loadAllAudiobookInfo();
                          // BUG-1182：「显示远端条目」门控已前移进 _loadRemoteBooks
                          // （关掉就不联网，而不是拉完再丢）。开关从关翻到开时 `??=` 不会
                          // 重跑，故这里显式比对上轮门控值，翻转时重新取数——否则用户在设置
                          // 里打开开关后要下拉刷新才看得到远端卡。
                          if (_remoteGateAtLastLoad != null &&
                              _remoteGateAtLastLoad != _shouldLoadRemoteBooks) {
                            _remoteBooksFuture = null;
                          }
                          _remoteGateAtLastLoad = _shouldLoadRemoteBooks;
                          _remoteBooksFuture ??= _loadRemoteBooks();
                          _shelfMapsFuture ??= _loadShelfMaps();
                          // 上锁的作品（未解锁时）先拿掉：之后的标签 / 搜索 /
                          // 阅读状态筛选、合集折叠、继续阅读都只见到可见的书。
                          final MediaVisibility visibility = MediaVisibility.of(
                            context,
                          );
                          final List<MediaItem> shelfBooks =
                              filterShelfEntriesByMangaSplit(
                                visibility.hidesAnything
                                    ? bookList
                                          .where(
                                            (MediaItem item) =>
                                                !_hidesShelfBook(
                                                  visibility,
                                                  item,
                                                ),
                                          )
                                          .toList()
                                    : bookList,
                                mangaOnly: _mangaOnly,
                              );
                          final Set<String>? filterSet =
                              filteredIds.valueOrNull;
                          List<MediaItem> filtered;
                          if (filterSet == null) {
                            filtered = shelfBooks;
                          } else {
                            filtered = shelfBooks.where((item) {
                              final String? key = _parseBookKey(
                                item.mediaIdentifier,
                              );
                              if (key == null) return false;
                              // BUG-940：成员命中标签、或所属合集命中标签都保留（后者让
                              // 打了标签的合集其成员整组存活，折叠出合集组）。
                              // v83：归属映射 epub 键 = uid，bookKey 经换算表转一跳。
                              return keepMemberUnderTagFilter(
                                memberMatched: filterSet.contains(key),
                                primaryCollectionId:
                                    _primaryCollectionByEntry[MediaKind.epub
                                        .compositeKey(
                                          _epubUidByKey[key] ?? key,
                                        )],
                                collectionFilter: tagCollectionFilter,
                              );
                            }).toList();
                          }
                          // P5-A：搜索按**显示名 + DB 原名**双口径匹配——改过名的书
                          // 用户既可能记得新名也可能记得旧名，只匹配其一都会「搜不到
                          // 明明在书架上的书」。归一化走与游戏库页同一份
                          // [matchesMediaSearch]（全角/片假名/标点折叠）。
                          if (_searchQuery.trim().isNotEmpty) {
                            filtered = filtered.where((MediaItem item) {
                              return _matchesShelfSearch(<String>[
                                ReaderFushiSource.instance
                                    .getDisplayTitleFromMediaItem(item),
                                item.title,
                              ]);
                            }).toList();
                          }
                          return FutureBuilder<Map<String, _AudiobookInfo>>(
                            future: _batchAudiobookInfoFuture,
                            builder: (context, abSnapshot) =>
                                FutureBuilder<_RemoteBookState?>(
                                  future: _remoteBooksFuture,
                                  builder: (context, remoteSnapshot) =>
                                      FutureBuilder<void>(
                                        future: _shelfMapsFuture,
                                        builder: (context, _) =>
                                            buildBody(filtered, remoteSnapshot),
                                      ),
                                ),
                          );
                        },
                        error: (error, stack) =>
                            FushiFloatingChromeInsetPadding(
                              child: buildError(
                                error: error,
                                stack: stack,
                                refresh: () {
                                  _refreshSrtBooks();
                                  ref.invalidate(
                                    fushiBooksProvider(
                                      JapaneseLanguage.instance,
                                    ),
                                  );
                                },
                              ),
                            ),
                        // BasePage 家族历史样式（25×25 主色圈），参数化保留、视觉不变。
                        loading: () => FushiFloatingChromeInsetPadding(
                          child: buildLoading(
                            size: 25,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 批量栏是多选态的底部浮动工具栏：弹簧从底边浮起 / 沉下（与视频库
                // 同一形态）。
                // 排序模式的「完成」栏：与批量栏同一种弹簧进出。
                FushiSpringReveal(
                  visible: _reordering,
                  edge: VerticalDirection.down,
                  maintainState: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Center(
                      child: LibraryReorderBar(onDone: _endReorder),
                    ),
                  ),
                ),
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
          ),
        ),
      ),
    );
  }

  /// 最近一次画出的批量栏：退出多选后沉下动画期间继续画它。
  Widget? _lastBatchActionBar;

  bool get _compactLibraryToolbar =>
      windowSizeClassReal(
        MediaQuery.sizeOf(context).width,
        FushiAppUiScale.of(context),
      ) ==
      WindowSizeClass.compact;

  /// [part]：工具行行尾的「管理标签 / 批量选择 / 排序」（[FushiTagFilterBarPart.actions]，
  /// 窄屏用 44 触控尺寸；管理标签常驻，key `library_tag_settings`）或工具行下方的
  /// 标签 chip 段（无标签时零高度）。
  Widget _buildTagBar(
    List<BookTagRow> allTags, {
    FushiTagFilterBarPart part = FushiTagFilterBarPart.tags,
    bool tagsInMenu = false,
    bool inlineTags = false,
  }) {
    return FushiTagFilterBar(
      tags: allTags,
      part: part,
      tagsInMenu: tagsInMenu,
      inlineTags: inlineTags,
      pinActions: _compactLibraryToolbar,
      onToggleFilter: _toggleFilter,
      onReorder: _reorderTags,
      selectionMode: _selectionMode,
      onToggleSelectionMode: _toggleSelectionMode,
      // 排序交互重设计层次 A：「排序方式」菜单（原「整理」按钮位置；整理页已删）。
      // 分组管理走批量「组合成合集」+ 合集详情页（改名/删除/移出成员/一键排序）。
      sortMode: _sortMode,
      sortModeLabel: _sortModeLabel,
      onSortModeChanged: _setSortMode,
      // 「阅读状态」单选组（原工具行上的下拉 chip，2026-10-10 用户：「阅读状态
      // 下拉框放在排序那」）。持久化仍是 `shelf_read_status_filter`；生效时排序
      // 按钮亮圆点。
      filterOptionsTitle: t.shelf_filter_read_status,
      filterActive: _readStatusFilter != null,
      filterOptions: <LibraryViewOption>[
        for (final ShelfReadStatus? status in <ShelfReadStatus?>[
          null,
          ...ShelfReadStatus.values,
        ])
          LibraryViewOption(
            key: ValueKey<String>(
              'shelf_filter_read_status_${status?.name ?? 'all'}',
            ),
            label: status == null
                ? t.home_filter_all
                : _readStatusLabel(status),
            selected: status == _readStatusFilter,
            onSelected: () => _setReadStatusFilter(status),
          ),
      ],
      extraSections: <LibraryViewSection>[_gridColumnsSection()],
      onOpenViewSheet: libraryViewOptionsUseSheet(context)
          ? _openViewSheet
          : null,
      onTagsChanged: () => ref.invalidate(bookTagMapProvider),
      // AI 整理库（spec 2026-10-20 §10.1）：过 AI 模块门；没指派提供商时入口照常
      // 可见，点了引导去设置指派（BUG-2694 同口径）。
      onAiOrganize: isAiModuleEnabled(_moduleVisibility)
          ? () => unawaited(_aiOrganizeShelf())
          : null,
    );
  }

  /// 「AI 整理」整个书架 / 漫画库。
  Future<void> _aiOrganizeShelf({Set<String>? onlyEntryKeys}) =>
      runLibraryOrganizeInteractive(
        context: context,
        appModel: appModel,
        domain: _mangaOnly
            ? CollectionShelfDomain.manga
            : CollectionShelfDomain.books,
        onlyEntryKeys: onlyEntryKeys,
        onChanged: () {
          if (!mounted) return;
          _shelfMapsFuture = _loadShelfMaps();
          _rebuild(() {});
        },
      );

  /// 「排序与筛选」菜单的常驻锚点（[FushiPageHeader.menuAnchor]，铺满页头
  /// 动作组）：页头里的排序按钮可能被收进「⋯」，菜单挂在这里才总能打开；弹出
  /// 位置跟着触发控件（按钮或 ⋯，BUG-4715）。
  Widget _buildSortMenuAnchor(List<BookTagRow> allTags) {
    return FushiTagFilterBar(
      tags: allTags,
      part: FushiTagFilterBarPart.sortMenuAnchor,
      sortMenuController: _sortMenu,
      onToggleFilter: _toggleFilter,
      onReorder: _reorderTags,
      sortMode: _sortMode,
      sortModeLabel: _sortModeLabel,
      onSortModeChanged: _setSortMode,
      filterOptionsTitle: t.shelf_filter_read_status,
      filterActive: _readStatusFilter != null,
      filterOptions: _readStatusFilterOptions(),
      extraSections: <LibraryViewSection>[_gridColumnsSection()],
    );
  }

  /// 最近一次 build 折叠出的书架单元（合集详情页借成员资料时按合集 id 找组）。
  List<CollectionGroup<_ShelfBookSlot>> _lastShelfGroups =
      const <CollectionGroup<_ShelfBookSlot>>[];

  /// 库墙版式（封面网格 / 拼贴 / 规整色块），跟库页布局设置走。
  ShellContentLayout get _shelfWallLayout => shellContentLayoutOf(context);

  /// **窄屏（compact 档）色块布局**下库墙按元数据分两段（2026-11-16 用户拍板
  /// 方案 A，取代整墙按比例降级）：刮削过的条目（[_groupHasRichMetadata]）在上段
  /// 画色块 / 系列块，其余在下段画普通封面网格（「每行数量」照常生效），两段
  /// 内部各保持原排序。平板 / 桌面宽度不分段，整墙色块。顶部「继续阅读」不受影响。
  bool get _shelfSplitsByMetadata =>
      _shelfWallLayout != ShellContentLayout.grid &&
      libraryGridSizeClassOf(context) == WindowSizeClass.compact;

  /// 书架单元（散书 / 合集）是否算「刮削过」：散书走 [_slotHasRichMetadata]；合集
  /// 有系列刮削资料 / 背景图（[_shelfCollectionSeriesMeta]）或任一成员刮削过即算。
  /// 远端占位不算。
  bool _groupHasRichMetadata(
    CollectionGroup<_ShelfBookSlot> group,
    Map<String, String> epubCoverUrisByBookKey,
  ) {
    final MediaCollectionRow? collection = group.collection;
    if (collection != null && _shelfCollectionSeriesMeta(group) != null) {
      return true;
    }
    for (final CollectionOrderingItem<_ShelfBookSlot> it in group.items) {
      if (_slotHasRichMetadata(it.payload, epubCoverUrisByBookKey) ?? false) {
        return true;
      }
    }
    return false;
  }

  /// 单本是否「刮削过」：只认真正的刮削数据（单本刮削资料 `item_scrape_meta` 行
  /// 或横版背景图，[_itemScrapeKeyForEpub] / [_itemScrapeKeyForSrt]）。换过封面、
  /// EPUB 自带作者都不算（2026-11-16 用户：没刮削的书不该进上段）。远端占位等
  /// 不参与判断的条目返回 null。
  bool? _slotHasRichMetadata(
    _ShelfBookSlot slot,
    Map<String, String> epubCoverUrisByBookKey,
  ) {
    final MediaItem? epub = slot.epub;
    if (epub != null) {
      return _itemScrapeKeyForEpub(_parseBookKey(epub.mediaIdentifier)) != null;
    }
    final SrtBook? srt = slot.srt;
    if (srt != null) return _itemScrapeKeyForSrt(srt) != null;
    return null;
  }

  /// 合集详情页成员的元数据判据（与书架库墙同一口径，[_slotHasRichMetadata]）；
  /// 认不出的成员返回 null（不参与统计）。
  bool? _collectionMemberRich(String mediaType, String entryKey) {
    final MediaKind? kind = MediaKind.tryParse(mediaType);
    if (kind == MediaKind.srt) {
      for (final SrtBook book in _visibleSrtBooks) {
        if (book.uid != entryKey) continue;
        return _slotHasRichMetadata(
          _ShelfBookSlot(srt: book),
          _epubCoverUrisByBookKey,
        );
      }
      return null;
    }
    if (kind == MediaKind.epub) {
      for (final MediaItem item in _visibleEpubBooks) {
        final String? bookKey = _parseBookKey(item.mediaIdentifier);
        if (bookKey == null) continue;
        if (bookKey != entryKey && _epubUidByKey[bookKey] != entryKey) continue;
        return _slotHasRichMetadata(
          _ShelfBookSlot(epub: item),
          _epubCoverUrisByBookKey,
        );
      }
    }
    return null;
  }

  /// 本页在网格偏好里的库（书架 / 漫画库分别记）。
  LibraryGridDomain get _gridDomain =>
      _mangaOnly ? LibraryGridDomain.manga : LibraryGridDomain.books;

  /// 写本页当前尺寸档的「每行数量」（null = 自动）并重建网格。
  void _setGridColumns(int? columns) {
    // 偏好内存缓存在第一个 await 前已更新，这里 setState 读到的就是新值。
    unawaited(
      appModel.prefsRepo.setLibraryGridColumns(
        _gridDomain,
        libraryGridSizeClassOf(context),
        columns,
      ),
    );
    setState(() {});
  }

  /// 「每行数量」一组（菜单与窄窗抽屉共用）。
  LibraryViewSection _gridColumnsSection() {
    final WindowSizeClass sizeClass = libraryGridSizeClassOf(context);
    return libraryGridColumnsSection(
      sizeClass: sizeClass,
      selected: appModel.prefsRepo.libraryGridColumns(_gridDomain, sizeClass),
      onSelected: _setGridColumns,
    );
  }

  /// 窄窗「排序与筛选」底部抽屉：排序方式 / 阅读状态 / 每行数量。
  void _openViewSheet() {
    unawaited(
      showLibraryViewSheet(
        context: context,
        title: t.library_sort_filter,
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
          LibraryViewSection(
            title: t.shelf_filter_read_status,
            options: _readStatusFilterOptions(),
          ),
          _gridColumnsSection(),
        ],
      ),
    );
  }

  List<LibraryViewOption> _readStatusFilterOptions() => <LibraryViewOption>[
    for (final ShelfReadStatus? status in <ShelfReadStatus?>[
      null,
      ...ShelfReadStatus.values,
    ])
      LibraryViewOption(
        key: ValueKey<String>(
          'shelf_filter_read_status_${status?.name ?? 'all'}',
        ),
        label: status == null ? t.home_filter_all : _readStatusLabel(status),
        selected: status == _readStatusFilter,
        onSelected: () => _setReadStatusFilter(status),
      ),
  ];

  Widget _buildPageHeader(List<BookTagRow> allTags) {
    final Widget sortMenuAnchor = _buildSortMenuAnchor(allTags);
    final List<Widget> actions = <Widget>[
      // 原工具行行尾的「批量选择 / 排序与筛选 / 管理标签」并进页头（单行页头，
      // 2026-10-14），放不下时按优先级逐颗收进 ⋯：多选 > 排序 > 管理标签。
      ...libraryHeaderTagActions(
        context,
        ref: ref,
        sortMenu: _sortMenu,
        sortGrouped: true,
        sortFilterActive: _readStatusFilter != null,
        selectionMode: _selectionMode,
        onToggleSelectionMode: _toggleSelectionMode,
        onTagsChanged: () => ref.invalidate(bookTagMapProvider),
        onManageCollections: _openCollectionManagement,
        onOpenViewSheet: libraryViewOptionsUseSheet(context)
            ? _openViewSheet
            : null,
      ),
      // 单件导入入口已统一收敛到库页「导入」视图的快速导入区（书 / 漫画 / 视频 /
      // 游戏四域同位，2026-08-13 定案）；页头只在书架被**独立使用**（无导航壳、
      // 够不到「导入」视图）时保留导入按钮兜底。漫画和书籍载体不同，兜底按钮
      // 仍指向两个不同的对话框。
      if (_pageWidget.navigation == null)
        if (_mangaOnly)
          MangaFushiSource.instance.buildMangaImportButton(
            context: context,
            ref: ref,
            appModel: appModel,
            focusId: kShelfImportFocusId,
            label: t.manga_import_action,
          )
        else
          mediaSource.buildBookImportButton(
            context: context,
            ref: ref,
            appModel: appModel,
            focusId: kShelfImportFocusId,
            label: t.srt_import,
          ),
      // 书 / 漫画页头不再挂「全部刮削」（用户定案 2026-10-14：批量刮削只有视频
      // 和 galgame 需要，入口留在视频来源页与游戏库页）；单本封面刮削仍在卡片菜单。
      // 「管理来源」在库页导航壳里已是一等视图（`BookImportPage` / `MangaSourcesPage`），页头再放一个
      // 按钮就是同一件事的两个入口。书架独立使用（无导航条）时才保留书籍来源按钮；
      // 漫画入口由专属导入对话框负责，不复用书籍来源管理。
      if (_pageWidget.navigation == null && !_mangaOnly)
        _headerAction(
          tooltip: t.media_source_manage_title,
          icon: Icons.folder_copy_outlined,
          onTap: _openManageSources,
        ),
      // 漫画「在线目录」入口已从书架移除（属漫画域，入口收敛到下载页）；
      // mokuro.moe 下载队列监听仍保留在 initState——下载页触发的后台落库
      // 依赖它刷新书架。
      // 漫画 OCR 任务管理（反馈 iuv4-jWC8S）：全部整卷识别任务的进度与逐项 / 批量
      // 暂停、继续。任务在书架外起（卡菜单、作品页、下载钩子、阅读器），书架是
      // 它们共同的上级入口。
      if (_mangaOnly)
        _headerAction(
          tooltip: t.manga_ocr_manager_title,
          icon: FushiIcons.ocr,
          onTap: () => unawaited(MangaOcrManagerPage.push(context)),
        ),
      // 视频导入入口**只属于视频 tab**（HomeVideoPage），书架不放视频导入——
      // 书架是书的地方。这里保留编译期常量门控（默认关）只为旧调试路径，运行时
      // 实验开关不再在书架放出视频导入（用户反馈：书架不该有视频导入入口）。
      if (kVideoImportEnabled)
        _headerAction(
          tooltip: t.video_import_action,
          icon: Icons.movie_outlined,
          onTap: _openVideoImport,
        ),
      // 统计入口已收敛到首页 dashboard（用户定案 2026-09-01：各媒体页头不再
      // 各挂一个「xx统计」，统一从首页进统计中心）。收藏夹入口同理（用户定案
      // 2026-10-14）：收藏夹不按模块隔离，各库页都挂一个只会误导，统一从首页进。
    ];
    final Widget? navigation = _pageWidget.navigation;
    if (navigation != null) {
      return FushiPageHeader.customTitle(
        title: navigation,
        actions: actions,
        search: _headerSearch,
        menuAnchor: sortMenuAnchor,
      );
    }
    return FushiPageHeader(
      title: _mangaOnly ? t.manga_library : t.books,
      actions: actions,
      search: _headerSearch,
      menuAnchor: sortMenuAnchor,
    );
  }

  Widget _headerAction({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return FushiIconButton(
      tooltip: tooltip,
      // 页头动作宽窗展开文字（tooltip 即标签文案）；窄窗由组件自动回落纯图标。
      label: tooltip,
      icon: icon,
      onTap: onTap,
    );
  }

  /// 打开「管理来源」对话框（漫画书架管漫画扫描根，普通书架管书籍来源库）。
  /// 关闭后失效书架 provider 刷新列表（扫描可能新增 EPUB / 漫画）。
  Future<void> _openManageSources() async {
    await showAppDialog<void>(
      context: context,
      builder: (_) => MediaSourcesDialog(
        kind: _mangaOnly ? SourceLibraryKind.manga : SourceLibraryKind.book,
      ),
    );
    _refreshShelfAfterSourceChange();
  }

  /// 来源被重扫 / 改过之后刷新书架列表（详情页开着时书架可能已经被切走）。
  void _refreshShelfAfterSourceChange() {
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(srtBooksProvider);
  }

  /// 一次性预取书架排序/分组所需映射：合集字典、折叠归属、组内 sortIndex、
  /// epub 导入时间。
  Future<void> _loadShelfMaps() async {
    // 书架 / 漫画库：本地分卷按系列自动收进合集（「志乃と恋」1–4 卷叠成一张卡）。
    // 每次导入 / 合集变化都会重载到这里，所以这一处覆盖全部导入入口；归组幂等，
    // 已在合集里的卷与用户删过 / 移出过的不动，书架没变过就不重跑。
    final BookSeriesGroupSummary grouped = await BookSeriesGrouping.of(
      appModel.database,
    ).settle();
    // 归组器按卷号排完后，卷号判不出的卷（汉字卷号 / 上下卷 / 外传）交 AI 定位：
    // 只在指派了提供商、用户没手动排过时才发请求，后台跑、不阻塞书架加载。
    scheduleAutomaticCollectionAiOrder(
      db: appModel.database,
      collectionIds: <int>[
        ...grouped.createdCollectionIds,
        ...grouped.updatedCollectionIds,
      ],
    );
    // 规则归不了组的新书：开了「导入后自动 AI 整理」时去抖后交 AI（门在 runner）。
    scheduleAutomaticLibraryOrganize(
      _mangaOnly ? CollectionShelfDomain.manga : CollectionShelfDomain.books,
    );
    final List<MediaCollectionRow> collections = await appModel.database
        .getAllMediaCollections();
    // 书架只按书 / 字幕书键问归属：只取这两种成员，不读视频等别的成员（媒体服务器
    // 镜像的播放列表成员可达数万行，从前首次进书架整表读两遍）。
    const Set<MediaKind> shelfKinds = <MediaKind>{
      MediaKind.epub,
      MediaKind.srt,
    };
    final Map<String, int> primaryMap = await appModel.database
        .getPrimaryCollectionIdByEntry(kinds: shelfKinds);
    // 层次 C：条目在其主折叠合集里的 sortIndex（只记归属合集的行，与 primaryMap
    // 同口径；详情页拖完 onChanged 重载本映射，库页行立即同序）。
    // BUG-959: 一次 getAllCollectionItems 查全部成员内存分组，替代逐合集
    // getCollectionItems 的 N+1（合集越多首屏合集行渲染越慢）。判据
    // `primaryMap[key] == m.collectionId` 与旧逐合集 `== c.id` 等价。
    final Map<String, int> memberSortIndex = <String, int>{};
    // 有书 / 字幕书成员的合集：只给它们探系列色块的背景图 / 艺术字文件。
    final Set<int> shelfCollectionIds = <int>{};
    for (final MediaCollectionItemRow m
        in await appModel.database.getCollectionItemsOfKinds(shelfKinds)) {
      final String key = '${m.mediaType}|${m.entryKey}';
      if (primaryMap[key] == m.collectionId) memberSortIndex[key] = m.sortIndex;
      if (m.mediaType == MediaKind.epub.dbValue ||
          m.mediaType == MediaKind.srt.dbValue) {
        shelfCollectionIds.add(m.collectionId);
      }
    }
    final List<EpubBookMeta> epubRows = await appModel.database
        .getEpubBookMetas();
    _epubImportedAtByKey = <String, int>{
      for (final EpubBookMeta r in epubRows) r.bookKey: r.importedAt,
    };
    // v82：reader_positions 键 = uid；书架条目身份仍是 bookKey，查 recency 前
    // 经此表换算（同一批行零额外查询）。空 uid 行不进表（视同无阅读记录）。
    _epubUidByKey = <String, String>{
      for (final EpubBookMeta r in epubRows)
        if (r.uid.isNotEmpty) r.bookKey: r.uid,
    };
    _completedBookKeys = await appModel.database.getCompletedEpubBookKeys();
    final Map<int, CollectionScrapeMetaRow> scrapeById =
        <int, CollectionScrapeMetaRow>{
          for (final CollectionScrapeMetaRow row
              in await appModel.database.getAllCollectionScrapeMeta())
            row.collectionId: row,
        };
    final Map<int, String> backdropById = await _firstExistingCollectionImages(
      MediaImageKind.backdrop,
      shelfCollectionIds,
    );
    final Map<int, String> logoById = await _firstExistingCollectionImages(
      MediaImageKind.logo,
      shelfCollectionIds,
    );
    final Map<String, ItemScrapeMetaRow> itemScrape =
        <String, ItemScrapeMetaRow>{
          for (final ItemScrapeMetaRow row
              in await appModel.database.getAllItemScrapeMeta())
            if (_isShelfItemKind(row.mediaType))
              '${row.mediaType}|${row.entryKey}': row,
        };
    final Map<String, String> itemBackdrop = await _firstExistingItemImages(
      MediaImageKind.backdrop,
    );
    final Map<String, String> itemLogo = await _firstExistingItemImages(
      MediaImageKind.logo,
    );
    _collectionScrapeMetaById = scrapeById;
    _collectionBackdropPathById = backdropById;
    _collectionLogoPathById = logoById;
    _itemScrapeMetaByKey = itemScrape;
    _itemBackdropPathByKey = itemBackdrop;
    _itemLogoPathByKey = itemLogo;
    _memberSortIndex = memberSortIndex;
    _collectionsById = <int, MediaCollectionRow>{
      for (final MediaCollectionRow c in collections) c.id: c,
    };
    _primaryCollectionByEntry = primaryMap;
    // 打开着的合集详情页借的成员背景图 / 刮削资料变了：通知它重算 hero。
    _bumpMemberInfoRevision();
  }

  /// [collectionIds] 里各合集附加图组中 [kind] 种类、position 最小且文件还在的
  /// 那张（collectionId → 路径）。一条 [getMediaImagesOfKind] 查询取全库该种类的
  /// 行再按归属分桶，存在性在这里异步探好，build 零 IO。
  Future<Map<int, String>> _firstExistingCollectionImages(
    MediaImageKind kind,
    Set<int> collectionIds,
  ) async {
    final List<MediaImageRow> rows =
        (await appModel.database.getMediaImagesOfKind(kind))
            .where(
              (MediaImageRow r) =>
                  collectionIds.contains(r.collectionId) &&
                  rootRegistry.localPathOrEmpty(r.path).isNotEmpty,
            )
            .toList()
          ..sort(
            (MediaImageRow a, MediaImageRow b) =>
                a.position.compareTo(b.position),
          );
    final Map<int, String> out = <int, String>{};
    for (final MediaImageRow row in rows) {
      final int cid = row.collectionId!;
      if (out.containsKey(cid)) continue;
      if (await File(rootRegistry.localPathOrEmpty(row.path)).exists()) {
        out[cid] = rootRegistry.localPathOrEmpty(row.path);
      }
    }
    return out;
  }

  /// 书架 / 漫画库的单本条目种类（epub：书 / 漫画 / PDF；srt：字幕书 / 有声书）。
  static bool _isShelfItemKind(String mediaType) =>
      mediaType == MediaKind.epub.dbValue || mediaType == MediaKind.srt.dbValue;

  /// 书架单本（epub / srt）附加图组中 [kind] 种类、position 最小且文件还在的那张
  /// （`'mediaType|entryKey'` → 路径）。一条 [FushiDatabase.getItemImagesOfKind]
  /// 查询取全库该种类的行再按宿主分桶，存在性在这里异步探好，build 零 IO。
  Future<Map<String, String>> _firstExistingItemImages(
    MediaImageKind kind,
  ) async {
    final List<ItemImageRow> rows =
        (await appModel.database.getItemImagesOfKind(kind))
            .where(
              (ItemImageRow r) =>
                  _isShelfItemKind(r.mediaType) &&
                  rootRegistry.localPathOrEmpty(r.path).isNotEmpty,
            )
            .toList()
          ..sort(
            (ItemImageRow a, ItemImageRow b) =>
                a.position.compareTo(b.position),
          );
    final Map<String, String> out = <String, String>{};
    for (final ItemImageRow row in rows) {
      final String key = '${row.mediaType}|${row.entryKey}';
      if (out.containsKey(key)) continue;
      if (await File(rootRegistry.localPathOrEmpty(row.path)).exists()) {
        out[key] = rootRegistry.localPathOrEmpty(row.path);
      }
    }
    return out;
  }

  /// 该键在 [_loadShelfMaps] 预取的单本刮削映射里有没有任一项（资料行 / 背景图 /
  /// 艺术字）。
  bool _hasItemScrape(String key) =>
      _itemScrapeMetaByKey.containsKey(key) ||
      _itemBackdropPathByKey.containsKey(key) ||
      _itemLogoPathByKey.containsKey(key);

  /// EPUB / 漫画单本的刮削键（`epub|<uid>`，bookKey 经 [_epubUidByKey] 换算）；
  /// 没有任何刮削数据为 null。
  String? _itemScrapeKeyForEpub(String? bookKey) {
    if (bookKey == null) return null;
    final String? uid = _epubUidByKey[bookKey];
    if (uid == null) return null;
    final String key = '${MediaKind.epub.dbValue}|$uid';
    return _hasItemScrape(key) ? key : null;
  }

  /// 字幕书 / 有声书单本的刮削键：先认自己的 `srt|<uid>`，没有再退到配对 EPUB
  /// 的 `epub|<uid>`（EPUB 有声书行，[SrtBook.bookKey] 是配对书的 bookKey）；
  /// 都没有为 null。
  String? _itemScrapeKeyForSrt(SrtBook book) {
    final String own = '${MediaKind.srt.dbValue}|${book.uid}';
    if (_hasItemScrape(own)) return own;
    return book.bookKey.isEmpty ? null : _itemScrapeKeyForEpub(book.bookKey);
  }

  /// 单本的系列色块元数据（[itemSeriesMeta]：竖版封面斜放 + 背景图 + 概览 /
  /// chip）；[key] 为 null（没有刮削数据）时 null，色块保持书封摆法。只读预取
  /// 映射，零查询 / 零 IO。
  FushiSeriesMeta? _itemSeriesMetaFor(String? key) {
    if (key == null) return null;
    final String? backdrop = _itemBackdropPathByKey[key];
    final String? logo = _itemLogoPathByKey[key];
    return itemSeriesMeta(
      scrape: _itemScrapeMetaByKey[key],
      backdrop: backdrop == null ? null : resizedFileImage(File(backdrop)),
      logo: logo == null ? null : resizedFileImage(File(logo)),
    );
  }

  /// 用户切换排序方式：立即重排 + 偏好持久化（跨启动记住）。
  void _setSortMode(ShelfSortMode mode) {
    if (mode == _sortMode) return;
    _writeSortMode(mode);
  }

  void _writeSortMode(ShelfSortMode mode) {
    // 写入调用返回时偏好缓存已是新值，下面的重建直接画新排序。
    unawaited(appModel.prefsRepo.setShelfSortModeName(mode.name));
    setState(() {});
  }

  String _sortModeLabel(ShelfSortMode mode) => switch (mode) {
    ShelfSortMode.recent => t.sort_recent_read,
    ShelfSortMode.title => t.sort_title,
    ShelfSortMode.imported => t.sort_imported,
    ShelfSortMode.manual => t.sort_manual,
  };

  /// 每本书（书稳定身份 → reader_positions.updatedAt 毫秒）的最后阅读时间；
  /// v82 起键 = epub uid（bookKey 经 [_epubUidByKey] 换算后查）。关书时经
  /// [ReaderFushiSource.onSourceExit] 与书列表同点失效（BUG-777）。
  Map<String, int> get _lastReadAtByBookKey =>
      ref.watch(bookLastReadAtProvider).valueOrNull ?? const <String, int>{};

  /// 组级排序键：散卡取条目自身；合集行取成员聚合（recent/imported 取成员 max、
  /// title 取合集名）。recentScore = 最后阅读时间（[_lastReadAtByBookKey]，
  /// EPUB/SRT 同走 bookKey），没读过退 importedAt——与视频页 watch-stats 语义
  /// 镜像（BUG-777：旧的 -历史序名次实为 SRT 表序+EPUB 导入序，假 recency）；
  /// importedAt 用 [CollectionOrderingItem.importedAt]（epub 走
  /// [_epubImportedAtByKey]，srt 自带）。
  ///
  /// title 必须是卡片上**显示**的名字（改名覆盖层 ?? 原名），与
  /// [_buildSrtBookCard] / EPUB 卡同源：读 DB 原始列会让改过名的条目按看不见的
  /// 旧名（常是导入文件名）参与「名称」排序，同系列各卷被拆散（BUG-3337）。
  List<String> _titleOrderTitles = const <String>[];
  BookVolumeOrder _titleOrder = BookVolumeOrder(const <String>[]);

  /// 「名称」排序用的卷序：同系列的散卷按卷号排，没写卷号的第 1 卷在最前。每个书名
  /// 要跑一遍书名文法，书单没变就沿用上一次建好的（书架每次重建都会走到这里）。
  BookVolumeOrder _titleOrderFor(List<String> titles) {
    if (!listEquals(titles, _titleOrderTitles)) {
      _titleOrderTitles = titles;
      _titleOrder = BookVolumeOrder(titles);
    }
    return _titleOrder;
  }

  ShelfSortKey _shelfGroupSortKey(CollectionGroup<_ShelfBookSlot> group) {
    int recentOf(CollectionOrderingItem<_ShelfBookSlot> it) {
      // 远端占位卡（EPUB 或纯 SRT）没有本地阅读记录，但 host 清单**自带**它那边的
      // 「最近阅读 / 最近听」时刻——用它才能和本地条目排在同一把尺子上（视频页
      // [_VideoHomeState._groupSortKey] 早就这么做了）。host 没带（旧 host / 那边
      // 也没读过）才退化到注入时编码的目录序（负 importedAt）排在本地条目之后。
      // 此前无条件返回负值，于是「最近阅读」排序下远端书恒沉底，等于没排序。
      final RemoteBookInfo? remote = it.payload.remote;
      if (remote != null) {
        return remote.progressUpdatedAtMs > 0
            ? remote.progressUpdatedAtMs
            : it.importedAt;
      }
      final RemoteAudiobookInfo? remoteSrt = it.payload.remoteSrt;
      if (remoteSrt != null) {
        return remoteSrt.positionUpdatedAtMs > 0
            ? remoteSrt.positionUpdatedAtMs
            : it.importedAt;
      }
      final String? bookKey =
          it.payload.srt?.bookKey ??
          _parseBookKey(it.payload.epub!.mediaIdentifier);
      // v82：recency 表键 = uid；bookKey（SRT 卡为其配对 epub bookKey）经换算表
      // 转一跳，换算不上（standalone SRT 空键/书行已删）与旧行为同样查不到。
      return lastReadAtForBookKey(
            _lastReadAtByBookKey,
            _epubUidByKey,
            bookKey,
          ) ??
          it.importedAt;
    }

    final MediaCollectionRow? collection = group.collection;
    if (collection == null) {
      final CollectionOrderingItem<_ShelfBookSlot> it = group.coverItem;
      return ShelfSortKey(
        recentScore: recentOf(it),
        title: _slotDisplayTitle(it.payload),
        importedAt: it.importedAt,
        tieKey: '${it.mediaType}|${it.entryKey}',
      );
    }
    // 聚合基准取**首成员**而不是 0：成员键可以是负的（远端占位的目录序退化值），
    // 从 0 起 max 会把「全员远端」的合集组抬到 0——排在所有远端散卡之前、本地条目
    // 之后的一个不存在的位置。取真实 max 才与成员同尺。（group.items 恒非空，
    // 见 [CollectionGroup.coverItem]。）
    int recent = recentOf(group.items.first);
    int imported = group.items.first.importedAt;
    for (final CollectionOrderingItem<_ShelfBookSlot> it in group.items) {
      final int r = recentOf(it);
      if (r > recent) recent = r;
      if (it.importedAt > imported) imported = it.importedAt;
    }
    return ShelfSortKey(
      recentScore: recent,
      title: collection.name,
      importedAt: imported,
      tieKey: 'c${collection.id}',
    );
  }

  void _toggleFilter(int tagId) {
    final current = Set<int>.from(ref.read(selectedTagIdsProvider));
    if (current.contains(tagId)) {
      current.remove(tagId);
    } else {
      current.add(tagId);
    }
    ref.read(selectedTagIdsProvider.notifier).state = current;
  }

  Future<void> _reorderTags(int oldIndex, int newIndex) async {
    final tags = ref.read(allTagsProvider).valueOrNull;
    if (tags == null) return;
    final reordered = List<BookTagRow>.from(tags);
    final item = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, item);
    final orderedIds = reordered.map((t) => t.id).toList();
    final bool ok = await reorderTagsSafely(
      write: () => ref.read(appProvider).database.reorderTags(orderedIds),
    );
    if (!ok) return;
    ref.invalidate(allTagsProvider);
  }

  /// 给某媒体（epub/srt/video）打标签的共用流程：已有则提示并返回；否则写 DB →
  /// 失效相关 provider → 成功提示。三种媒体只差「标签表 provider / DB 方法 / filtered
  /// provider / 成功文案」，作参数注入（[alreadyHas] 由各调用方按自己的标签 map 算好，
  /// [successMsg] 区分书籍 `tag_added_to_book` vs 视频 `tag_added_to_video`）。
  ///
  /// 「查重 → 幂等提示 → 落库 → 失败提示」收口在 [addTagToTarget]（永不抛）；这里
  /// 只留 widget 层该管的两件事：拿到 [TagAddOutcome.added] 才刷新，`mounted` 才报成功。
  Future<void> _addTagToMedia({
    required bool alreadyHas,
    required BookTagRow tag,
    required Future<void> Function() addToDb,
    required List<ProviderOrFamily> invalidate,
    required String successMsg,
  }) async {
    final TagAddOutcome outcome = await addTagToTarget(
      tag: tag,
      isAlreadyTagged: () async => alreadyHas,
      addToDb: addToDb,
      alreadyTaggedMessage: t.tag_already_on_book(name: tag.name),
    );
    if (outcome != TagAddOutcome.added) return;
    for (final ProviderOrFamily p in invalidate) {
      ref.invalidate(p);
    }
    if (mounted) {
      FushiToast.show(msg: successMsg, severity: ToastSeverity.success);
    }
  }

  Future<void> _addTagToBook(String bookKey, BookTagRow tag) async {
    final existing = ref.read(bookTagMapProvider).valueOrNull;
    await _addTagToMedia(
      alreadyHas: existing?[bookKey]?.any((t) => t.id == tag.id) ?? false,
      tag: tag,
      addToDb: () =>
          ref.read(appProvider).database.addTagToBook(bookKey, tag.id),
      invalidate: <ProviderOrFamily>[
        bookTagMapProvider,
        filteredBookIdsProvider,
      ],
      successMsg: t.tag_added_to_book(name: tag.name),
    );
  }

  Future<void> _addTagToSrtBook(String srtUid, BookTagRow tag) async {
    final existing = ref.read(srtBookTagMapProvider).valueOrNull;
    await _addTagToMedia(
      alreadyHas: existing?[srtUid]?.any((t) => t.id == tag.id) ?? false,
      tag: tag,
      addToDb: () =>
          ref.read(appProvider).database.addTagToSrtBook(srtUid, tag.id),
      invalidate: <ProviderOrFamily>[
        srtBookTagMapProvider,
        filteredSrtBookUidsProvider,
      ],
      successMsg: t.tag_added_to_book(name: tag.name),
    );
  }

  /// 把标签拖到书架合集格子 = 给整个合集打标签（合集格子的 `BookDragTarget.onTagDropped`）。
  /// 不复用 [_addTagToMedia]：它的「已存在」提示固定是 `tag_already_on_book`，对合集
  /// 文案不对。`addTagToCollection` 幂等，这里先查现有标签给合集专属提示，成功后失效
  /// [filteredCollectionIdsProvider] 让标签过滤下合集卡显隐立即刷新。
  ///
  /// 查重 + 落库 + 失败提示同样收口在 [addTagToTarget]——与 [_addTagToMedia] 的差别
  /// 只剩「已存在」文案，不是另一套流程。
  Future<void> _addTagToCollection(int collectionId, BookTagRow tag) async {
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

  /// 把媒体卡拖到书架合集行头 = 把该条目加入本合集
  /// （合集格子的 `CollectionDropTarget.onMediaDropped`）。
  ///
  /// 「查成员 → 幂等提示 → 落库 → 失败提示」收口在 [addMediaRefToCollection]
  /// （书架 / 视频库 / 游戏库同一份，且永不抛出——它挂在 `void` 回调上）；
  /// 真写进去了才按 [_addEpubToCollection] 同款刷新（重取分组映射 + 重绘）。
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
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
    FushiToast.show(
      msg: t.batch_add_to_collection_success(n: 1),
      severity: ToastSeverity.success,
    );
  }

  /// 某媒体卡上挂的用户标签（进封面下的副行，2026-10-25 起不再画在封面上）：
  /// 标签 map 为空 / 该 key 无标签都返回空列表。三种媒体（epub/srt/合集）只差
  /// 「watch 哪个标签 provider + key 类型」，故各 caller 自己
  /// `ref.watch(provider).valueOrNull`（保响应式订阅）后把解析好的 map 传进来。
  List<BookTagRow> _tagsFromMap<K>(Map<K, List<BookTagRow>>? tagMap, K key) {
    if (tagMap == null) return const <BookTagRow>[];
    return tagMap[key] ?? const <BookTagRow>[];
  }

  List<BookTagRow> _bookTags(String bookKey) =>
      _tagsFromMap(ref.watch(bookTagMapProvider).valueOrNull, bookKey);

  Widget buildBody(
    List<MediaItem> books, [
    AsyncSnapshot<_RemoteBookState?>? remoteSnapshot,
  ]) {
    final List<SrtBook> srtBooks = _mangaOnly
        ? const <SrtBook>[]
        : ref.watch(srtBooksProvider).valueOrNull ?? const <SrtBook>[];
    return _buildBodyWithSrtBooks(books, srtBooks, remoteSnapshot);
  }

  /// UI v2：书架顶部「继续阅读 hero + 书库概览」条（对齐视频页）。
  ///
  /// 数据边界（诚实外显）：hero = 在读（0<position<duration）EPUB-backed 书中
  /// 「最后阅读时间」（[bookLastReadAtProvider]，即 reader_positions.updatedAt）
  /// 最新者，显示「已读 x%」；无候选整块隐藏。BUG-777：旧实现取列表第一本
  /// 在读书，但列表序 = getAllEpubBooks 的 importedAt 倒序，选中的是「最近导入」
  /// 而非「最近阅读」的书。
  ///
  /// BUG-804：[progressBooks] 必须是**未按 srt 过滤的全量 EPUB-backed 列表**
  /// （`fushiBooksProvider` 全部行，含有声书——EPUB 正文 + SRT 字幕同 bookKey）。
  /// 旧实现只喂 srt 过滤后的 `epubBooks`，有声书虽有进度与 lastReadAt 却被整类
  /// 排除，读了有声书回书架「继续阅读」永不更新。过滤到纯 EPUB 只为主网格卡
  /// 去重（有声书渲染成 SRT 卡），与 hero 无关。
  ///
  /// 原并排的「统计」三格（总数/在读/已完成，BUG-991 的口径修正随之退役）已按
  /// 用户反馈移除——与右上角「阅读统计」入口重复。
  /// 书架网格的列数与格宽（hero 宽度上限与网格共用同一份）。
  ///
  /// 列数：用户在「每行数量」里给这一尺寸档定了值就用它；否则（自动）按**整个**
  /// 内容宽算——BUG-4219：10-30 给网格加左右各 gap 的内缩（封面外缘对齐顶栏）时
  /// 连列数也改按内缩后的宽度算，360dp 手机在 80% 缩放下（逻辑宽 450）从 3 列掉成
  /// 2 列。内缩只是视觉对齐，只该从卡宽里扣，不该改列数。
  ({int columns, double cardWidth}) _shelfCardLayout(
    BoxConstraints constraints,
  ) {
    final double gridInset = FushiDesignTokens.of(context).spacing.gap;
    return shelfGridCardLayout(
      contentWidth: constraints.maxWidth,
      gridInset: gridInset,
      targetWidth: _gridExtent(context, constraints),
      fixedColumns: appModel.prefsRepo.libraryGridColumns(
        _gridDomain,
        libraryGridSizeClassOf(context),
      ),
    );
  }

  /// 「继续阅读」候选：[hero] = 第一个候选，[others] = 其余候选（时刻倒序）；
  /// 没有候选为 null。选书与侧栏速览、首页「继续」区同一份
  /// [selectMediaItemContinueCandidates]（BUG-5332）：合集按 Next-Up 推进（读完
  /// 第 1 卷 → hero 是第 2 卷），散书只收「在读」，读完判据同阅读状态筛选
  /// （[_completedBookKeys]）。输入口径（BUG-777 / BUG-804）见 [_shelfCardLayout]
  /// 上方「UI v2：书架顶部继续阅读」那段注释。
  ({MediaItem hero, List<MediaItem> others})? _pickShelfContinue(
    List<MediaItem> progressBooks,
  ) {
    final List<BookContinueCandidate<MediaItem>> candidates =
        selectMediaItemContinueCandidates(
          books: progressBooks,
          lastReadAtByUid: _lastReadAtByBookKey,
          epubUidByKey: _epubUidByKey,
          completedBookKeys: _completedBookKeys,
          primaryCollectionIdByEntry: _primaryCollectionByEntry,
          collectionIds: _collectionsById.keys.toSet(),
          memberSortIndex: _memberSortIndex,
        );
    if (candidates.isEmpty) return null;
    return (
      hero: candidates.first.item,
      others: <MediaItem>[
        for (final BookContinueCandidate<MediaItem> c in candidates.skip(1))
          c.item,
      ],
    );
  }

  /// 库墙首块已经就是「继续阅读」那本、且带「继续」标识（封面色块拼贴布局：首块
  /// 是加大色块，读到一半的单本书顶上有「继续阅读」chip 与「继续」按钮外观，
  /// 见 [_shelfCoverBlock]）时为 true——此时顶部「继续阅读」区整段不画，同一本书
  /// 不在相邻两处各出现一次；首块本身就是续读入口，其余在读的书按最近阅读排序时
  /// 紧随其后。排序模式下库墙是原网格（无标识），合集 / 远端占位首块不是单本书，
  /// 都不算。
  bool _wallLeadsWithContinue(
    List<CollectionGroup<_ShelfBookSlot>> groups,
    MediaItem hero,
  ) {
    if (!FushiContinueBlocks.active(context) ||
        _shelfWallLayout != ShellContentLayout.collage ||
        _reordering ||
        groups.isEmpty) {
      return false;
    }
    // 窄屏分段时库墙首块是上段（刮削过）的第一个单元。
    final CollectionGroup<_ShelfBookSlot>? first = _shelfSplitsByMetadata
        ? groups
              .where(
                (CollectionGroup<_ShelfBookSlot> g) =>
                    _groupHasRichMetadata(g, _epubCoverUrisByBookKey),
              )
              .firstOrNull
        : groups.first;
    if (first == null || first.collection != null) return false;
    final _ShelfBookSlot slot = first.items.first.payload;
    final MediaItem? epub = slot.epub;
    if (epub != null) return epub.mediaIdentifier == hero.mediaIdentifier;
    final SrtBook? srt = slot.srt;
    final String? heroKey = _parseBookKey(hero.mediaIdentifier);
    return srt != null && heroKey != null && srt.bookKey == heroKey;
  }

  Widget _buildShelfOverviewSection(
    ({MediaItem hero, List<MediaItem> others}) pick,
    BoxConstraints constraints,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool blocks = FushiContinueBlocks.active(context);
    return Padding(
      // 顶上不再另加 gap：列表顶部已留「工具区高度 + gap」，再叠一层会让 hero
      // 离顶栏比离下面的书格远一截（2026-10-30 用户截图）。封面色块版式与库墙
      // 色块同一条页边（page）。
      padding: EdgeInsets.symmetric(
        horizontal: blocks ? tokens.spacing.page : tokens.spacing.card,
      ),
      child: _buildContinueReadingHero(
        pick.hero,
        tokens,
        pick.others,
        constraints: constraints,
      ),
    );
  }

  /// 继续阅读区：库页共用的封面取色并列卡 [FushiContinueCardRow]
  /// （2026-11-01 用户选定设计稿「5 · 封面取色卡」）。最近读的那本排第一张
  /// （光面书皮封面、书名、进度「已读 x%」，整卡点按开书），其余在读的书按最近
  /// 阅读同款同大并列，卡宽卡在书架网格列上。
  Widget _buildContinueReadingHero(
    MediaItem hero,
    FushiDesignTokens tokens,
    List<MediaItem> others, {
    required BoxConstraints constraints,
  }) {
    // 进度条与百分比与书架卡同一口径（[_itemReadFraction] / [_readProgressLabel]）：
    // 同一本书在这里和网格卡上不会一处 3% 一处 4%。
    double fractionOf(MediaItem item) => _itemReadFraction(item);
    Widget coverOf(MediaItem item) {
      final String? bookKey = _parseBookKey(item.mediaIdentifier);
      // NSFW 书的「继续」封面同书架卡一样按「模糊 NSFW 封面」打模糊。
      return MediaNsfwCover(
        target: bookKey == null ? null : MediaNsfwTarget.book(bookKey),
        child: FadeInImage(
          imageErrorBuilder: (_, __, ___) =>
              _coverPlaceholderIcon(Icons.menu_book_outlined),
          placeholder: MemoryImage(kTransparentImage),
          image: mediaSource.getDisplayThumbnailFromMediaItem(
            appModel: appModel,
            item: item,
          ),
          fit: BoxFit.cover,
        ),
      );
    }

    VoidCallback openerOf(MediaItem item) =>
        () => unawaited(_openShelfItem(item));

    final ({int columns, double cardWidth}) layout = _shelfCardLayout(
      constraints,
    );
    // BUG-1108：与同卡封面（getDisplayThumbnailFromMediaItem）同源，经
    // getDisplayTitleFromMediaItem 应用编辑弹窗写入的 override 书名；直读 DB
    // 原始列 hero.title 会在改名后仍显示旧名。
    FushiContinueEntry entryOf(MediaItem item, {required bool main}) =>
        FushiContinueEntry(
          key: main
              ? const ValueKey<String>('reader_shelf_continue_hero')
              : ValueKey<String>(
                  'reader_shelf_continue_side/${item.mediaIdentifier}',
                ),
          focusId: main
              ? const FushiFocusId('reader-shelf-continue-hero')
              : null,
          progressKey: main
              ? const ValueKey<String>('reader_shelf_continue_hero_progress')
              : null,
          // 与书架网格同一个光面书皮材质（网格的 Scope 只包 SliverGrid）。
          material: ShelfCoverMaterial.glossyBook,
          cover: coverOf(item),
          colorSource: mediaSource.getDisplayThumbnailFromMediaItem(
            appModel: appModel,
            item: item,
          ),
          title: mediaSource.getDisplayTitleFromMediaItem(item),
          // 封面色块的署名行（与库墙色块同一份：导入时读出的作者）。
          byline: item.author,
          progress: fractionOf(item),
          progressLabel: switch (shelfReadPercent(fractionOf(item))) {
            final int percent => t.book_read_progress(percent: percent),
            null => _readProgressLabel(fractionOf(item)),
          },
          onOpen: openerOf(item),
          // 长按 / 右键 = 与书架网格书卡同一个书条目菜单（BUG-5173）；伴屏高亮主卡
          // 认主卡的固定 id，其余卡认书卡 id（都能解析回这本书）。
          onLongPress: () => unawaited(
            _companionPressed(
              main
                  ? const FushiFocusId('reader-shelf-continue-hero')
                  : FushiFocusId('reader-shelf-book-${item.mediaIdentifier}'),
              () => _showEpubItemMenu(item),
            ),
          ),
        );
    // 封面取色并列卡（2026-11-01 用户选定设计稿「5 · 封面取色卡」）：主卡与
    // 其余在读的书同款同大，卡宽卡在网格列上。
    return FushiContinueCardRow.grid(
      rowKey: const ValueKey<String>('reader_shelf_continue_side_row'),
      label: t.book_continue_reading,
      // 外层 Padding 的左右页边距：横滑行在页边才裁切。
      bleed: tokens.spacing.card,
      cellWidth: layout.cardWidth,
      cellInset: tokens.spacing.card - tokens.spacing.gap,
      columns: layout.columns,
      // 封面色块版式（重设计外壳 + 拼贴 / 规整色块）下整排换成一行色块横滑。
      entries: <FushiContinueEntry>[
        entryOf(hero, main: true),
        for (final MediaItem item in others.take(12))
          entryOf(item, main: false),
      ],
    );
  }

  /// 书架显示单元折叠：本地 SRT / EPUB 卡 + 远端占位卡 → [groupByCollections]
  /// 的合集组与散卡组（未排序）。主网格吃筛选后的输入，「管理合集」页的成员数
  /// （[_collectionDisplayCounts]）吃未筛选的全量输入——两处同一份折叠规则，
  /// 卡片「N 卷」与管理页「共 N 项」在无筛选时逐个相等（BUG-4277）。
  List<CollectionGroup<_ShelfBookSlot>> _foldShelfUnits({
    required List<SrtBook> srtBooks,
    required List<MediaItem> epubBooks,
    required List<RemoteBookInfo> remoteBooks,
    required List<RemoteAudiobookInfo> remoteSrtBooks,
  }) {
    // 统一合集：把 SRT + EPUB 混排序列经 groupByCollections 折叠——散书每条单独成
    // group、同合集折叠成一组（组内序 = 合集 sortIndex，与详情页同源），再按当前
    // 排序方式排 group（散书与合集行同层混排）。「最近阅读」量纲 = 最后阅读时间
    // （[_lastReadAtByBookKey]，BUG-777），不再依赖列表下标假名次。
    final List<CollectionOrderingItem<_ShelfBookSlot>> shelfItems =
        <CollectionOrderingItem<_ShelfBookSlot>>[
          for (final SrtBook srt in srtBooks)
            CollectionOrderingItem<_ShelfBookSlot>(
              mediaType: MediaKind.srt,
              entryKey: srt.uid,
              // 配了 EPUB 的有声书卡是「这本书」的卡（它顶替书卡，BUG-728），
              // 按书的入库时刻排：从对端下完有声书那一刻，SRT 卡接替 EPUB 卡
              // 时留在原位，不按有声书包自带的时刻跳到别处。standalone 用自己的。
              importedAt: srt.bookKey.isEmpty
                  ? srt.importedAt
                  : (_epubImportedAtByKey[srt.bookKey] ?? srt.importedAt),
              payload: _ShelfBookSlot(srt: srt),
            ),
          // v83：本地 epub 折叠身份 = uid（成员表/归属映射同键）；uid 缺失的异常行
          // 沿用 bookKey（与透传成员行同键，仍可折进合集）。
          for (final MediaItem epub in epubBooks)
            if ((_parseBookKey(epub.mediaIdentifier) ?? '') case final String k)
              // 刚从对端落地、折叠映射还没重载到它的书先不画：此刻它的 uid /
              // 入库时刻 / 合集归属都查不到，会以「入库时刻 0、不在合集」的散卡
              // 排到别处闪一下。远端占位卡（带同一条任务的进度）在原位顶着，映射
              // 重载完与本地卡同一帧交接（[_onRemoteBookLanded]）。
              if (!_landedBookKeys.contains(k) ||
                  _epubImportedAtByKey.containsKey(k))
                CollectionOrderingItem<_ShelfBookSlot>(
                  mediaType: MediaKind.epub,
                  entryKey: _epubUidByKey[k] ?? k,
                  importedAt: _epubImportedAtByKey[k] ?? 0,
                  payload: _ShelfBookSlot(epub: epub),
                ),
        ];
    // 远端占位书混入（多端库联合视图 §2.3 任务10）：远端书是 host EPUB 库条目，给
    // **真实 mediaType='epub' + entryKey=bookKey**（downloadId）。v83 后本地成员键
    // 是 uid，但远端-only 书的成员行是照抄 wire bookKey 的透传行——占位卡与透传行
    // 天然同键；host 路径的归属注入（下方 membership 分支）也按同键写映射。
    // importedAt：host 下发了真入库戳（[RemoteBookInfo.importedAt] /
    // [RemoteAudiobookInfo.importedAt]）就按它排，与本地条目同一把尺子——「导入
    // 时间」排序才跨端一致（视频页 [_VideoHomeState._groupVideos] 同范式）。旧
    // host 不带 → 回落 `-1-index`：全为负，稳定排在所有本地条目（正毫秒戳）之后，
    // 组内保持远端目录序（spec §2.1「无本地 importedAt/lastReadAt 时目录序退化」）。
    // 纯 SRT 远端有声书占位混入：mediaType='srt' + entryKey=uid，与本地 SRT 成员及
    // 已同步的合集成员（entryKey=uid）**同键**，故经现有 _primaryCollectionByEntry 就能
    // 折进合集（无需 epub 那样的 downloadId≠bookKey 回填）。importedAt 负值排本地之后。
    for (int i = 0; i < remoteSrtBooks.length; i++) {
      shelfItems.add(
        CollectionOrderingItem<_ShelfBookSlot>(
          mediaType: MediaKind.srt,
          entryKey: remoteSrtBooks[i].identity,
          importedAt:
              remoteSrtBooks[i].importedAt ?? (-1 - remoteBooks.length - i),
          payload: _ShelfBookSlot(remoteSrt: remoteSrtBooks[i]),
        ),
      );
    }
    for (int i = 0; i < remoteBooks.length; i++) {
      shelfItems.add(
        CollectionOrderingItem<_ShelfBookSlot>(
          mediaType: MediaKind.epub,
          entryKey: remoteBooks[i].downloadId,
          importedAt: remoteBooks[i].importedAt ?? (-1 - i),
          payload: _ShelfBookSlot(remote: remoteBooks[i]),
        ),
      );
    }
    // 归属和顺序以 DAO 裁决后的持久关系为准，DTO 不得绕过墓碑或本地排序。
    final Map<String, int> primaryByEntry = Map<String, int>.of(
      _primaryCollectionByEntry,
    );
    final Map<String, int> memberSortIndex = Map<String, int>.of(
      _memberSortIndex,
    );
    for (final RemoteBookInfo book in remoteBooks) {
      final String key = MediaKind.epub.compositeKey(book.downloadId);
      if (book.collection != null || primaryByEntry.containsKey(key)) continue;
      // 云盘后端（CloudRemoteBookClient）没有 host 实时库 API，不下发 collection
      // 字段。但合集成员已由 collection_sync_engine 落进本地 MediaCollectionItems。
      // 远端占位卡的 title 与本地书同名，故用其本地等价 bookKey 回查已同步的折叠
      // 归属注入——云盘远端书也能折进对应合集行（否则云盘合集永远不成组，BUG：
      // 云盘书架合集不渲染）。v83：本地有同名书行的成员键 = uid（bookKey 经换算
      // 表转一跳）；本地无行的透传成员键仍是对端 bookKey，换算不上原样查。
      final String sanitizedKey = sanitizeTtuFilename(book.title);
      final String localKey = MediaKind.epub.compositeKey(
        _epubUidByKey[sanitizedKey] ?? sanitizedKey,
      );
      final int? cid = _primaryCollectionByEntry[localKey];
      if (cid == null) continue; // 本地无已同步的合集归属 → 散卡降级
      primaryByEntry[key] = cid;
      final int? sidx = _memberSortIndex[localKey];
      if (sidx != null) memberSortIndex[key] = sidx;
    }
    return groupByCollections<_ShelfBookSlot>(
      items: shelfItems,
      primaryCollectionIdByEntry: primaryByEntry,
      collectionsById: _collectionsById,
      memberSortIndex: memberSortIndex,
    );
  }

  Widget _buildBodyWithSrtBooks(
    List<MediaItem> books,
    List<SrtBook> allSrtBooks,
    AsyncSnapshot<_RemoteBookState?>? remoteSnapshot,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // BUG-963：这三张「从 EPUB 借用」的展示映射（封面 / 有 EPUB 背书门控 / 借用进度）
    // 必须以**未筛选的全量 EpubBooks 行**为源，而不是筛选后的 `books`。标签筛选只裁剪
    // 参与网格展示的列表；合集内只打了标签的有声书（SRT）成员会向其关联 EPUB 借封面 /
    // 进度 / 「查看插画」门控，若以筛选子集构建，关联 EPUB 未命中同一标签即被筛掉 → 借不到
    // → 合集成员丢封面（BUG-937 让被筛合集能带命中成员显示后暴露此缺陷）。此处已 watch
    // 于上层 build（filteredBookIdsProvider 之上的 fushiBooksProvider），read 全量安全。
    // BUG-1164：PR#474 曾在这里插一个 `_mangaOnly ? books :` 三元，把借用源换成
    // 筛选后的列表。它零收益（mangaOnly 下 buildBody 把 srtBooks 写死成空，三张
    // 借用映射的消费方全是 SRT 卡，漫画书架上一个消费者都没有）却在 mangaOnly
    // 分支上破了上面这条不变量，等 mangaOnly 将来接 SRT 就复发丢封面。已删除。
    final List<MediaItem> allEpubBooksForBorrow =
        ref.read(fushiBooksProvider(JapaneseLanguage.instance)).valueOrNull ??
        books;
    final Map<String, String> epubCoverUrisByBookKey = {};
    // TODO-1191：`allEpubBooksForBorrow` 是 fushiBooksProvider 的全部 EpubBooks 行；
    // 解析出的 bookKey 全集即「有 EpubBooks 行」的真值，供 SRT 卡「查看插画」门控用。
    final Set<String> epubBackedBookKeys = {};
    // BUG-728：过滤前先收 EPUB 卡已算好的进度，供只以 SRT 卡出现的有声书复用。
    final Map<String, ({int position, int duration})> epubProgressByBookKey =
        {};
    final Map<String, BookFormat> bookFormatByBookKey = {};
    for (final MediaItem item in allEpubBooksForBorrow) {
      final String? key = _parseBookKey(item.mediaIdentifier);
      if (key != null) {
        epubBackedBookKeys.add(key);
        final BookFormat? format = ReaderFushiSource.formatForMediaSourceKey(
          item.mediaSourceIdentifier,
        );
        if (format != null) bookFormatByBookKey[key] = format;
        epubProgressByBookKey[key] = (
          position: item.position,
          duration: item.duration,
        );
      }
      final String? imageUrl = item.imageUrl;
      if (key != null && imageUrl != null && imageUrl.isNotEmpty) {
        epubCoverUrisByBookKey[key] = imageUrl;
      }
    }
    // BUG-728 隐藏规则：有声书配对行顶替原书卡——只对能挂有声书的格式成立
    // （反馈 Ndnxy3mNdG：存量「PDF + 有声书」不再把 PDF 卡藏掉）。
    final Set<String> srtBookKeys = ReaderFushiSource.audiobookShadowedBookKeys(
      allSrtBooks,
      formatOf: (String key) => bookFormatByBookKey[key],
    );
    // SRT 卡在本帧 build 里就会读 format 派生阅读器，必须在 build 前就位。
    _bookFormatByBookKey = bookFormatByBookKey;
    // 阅读状态筛选在这里而不在搜索那一层：读完判据 [_completedBookKeys] 由
    // [_loadShelfMaps] 异步预取，只有本函数（_shelfMapsFuture 完成后）读得到真值。
    // 继续阅读 hero 也吃这份列表——筛「未读」时不该再顶着一本在读的书。
    // （展示列表过滤走 books.where；借用映射仍只遍历上面的全量列表，BUG-963。）
    final List<MediaItem> shelfBooks = books
        .where(
          (MediaItem item) => _matchesReadStatusFilter(
            bookKey: _parseBookKey(item.mediaIdentifier),
            progress: (position: item.position, duration: item.duration),
          ),
        )
        .toList();
    final List<MediaItem> epubBooks = srtBookKeys.isEmpty
        ? shelfBooks
        : shelfBooks.where((item) {
            final String? key = _parseBookKey(item.mediaIdentifier);
            return key == null || !srtBookKeys.contains(key);
          }).toList();

    final bool hasActiveFilter = ref.read(selectedTagIdsProvider).isNotEmpty;
    final Set<String>? srtFilterSet = ref
        .watch(filteredSrtBookUidsProvider)
        .valueOrNull;
    // BUG-940：合集标签维度（含全部选中标签的合集 id）。srt 成员级过滤与末尾的
    // 合集组保留（[shelfGroups.removeWhere]）共用此集，避免「合集打了标签但成员没打」
    // 时 srt 成员被剥光、折叠不出合集组。
    final Set<int>? collectionFilter = ref
        .watch(filteredCollectionIdsProvider)
        .valueOrNull;
    final List<SrtBook> tagFilteredSrtBooks;
    if (srtFilterSet != null) {
      tagFilteredSrtBooks = allSrtBooks
          .where(
            (b) => keepMemberUnderTagFilter(
              memberMatched: srtFilterSet.contains(b.uid),
              primaryCollectionId:
                  _primaryCollectionByEntry[MediaKind.srt.compositeKey(b.uid)],
              collectionFilter: collectionFilter,
            ),
          )
          .toList();
    } else if (hasActiveFilter) {
      tagFilteredSrtBooks = const [];
    } else {
      tagFilteredSrtBooks = allSrtBooks;
    }
    // BUG-2327：SRT 卡与 EPUB 卡同口径过搜索（显示名 + DB 原名双匹配）。
    // 阅读状态按配对 bookKey 借 EPUB 的读完标记与进度（与卡片进度条同源）。
    final MediaVisibility visibility = MediaVisibility.of(context);
    final List<SrtBook> srtBooks = <SrtBook>[
      for (final SrtBook b in tagFilteredSrtBooks)
        // 上锁：字幕书自己，或它配对的书上锁都不显示。
        if (!visibility.hidesSrtBook(b.uid) &&
            (b.bookKey.isEmpty || !visibility.hidesBook(b.bookKey)) &&
            _matchesShelfSearch(<String>[_srtDisplayTitle(b), b.title]) &&
            _matchesReadStatusFilter(
              bookKey: b.bookKey,
              progress: epubProgressByBookKey[b.bookKey],
            ))
          b,
    ];
    // 视频归「视频」tab（HomeVideoPage）独占，书架不再显示视频分区（用户反馈：
    // 书架是书的地方）。已导入视频只在视频 tab 呈现；书架拖入视频仍可导入（经
    // _handleShelfDrop → VideoImportDialog），落库后同样只在视频 tab 可见。
    _visibleEpubBooks = epubBooks;
    _visibleSrtBooks = srtBooks;
    // 书列表到了才接首页的「打开合集」请求（[_onCollectionOpenRequested]）。
    if (!_shelfBooksReady) {
      _shelfBooksReady = true;
      if (shelfCollectionOpenRequest.value != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _onCollectionOpenRequested(),
        );
      }
    }
    // 多端库联合视图（spec 2026-07-12 §2.1/§2.4/§2.5）：把「远端有、本地无」的书
    // 混排成主网格占位卡。远端目录拉取失败/未配对/无后端（remoteState==null 或
    // failed）→ 占位卡不出现（离线=只剩本地）；「显示远端条目」开关关闭 → 同样不
    // 渲染；标签筛选激活时占位卡不参与（远端书无本地标签），只在无筛选时混排。
    // BUG-992：自动刷新（切回书架重拉远端）期间 future 切成 waiting → data 暂为 null。
    // 缓存上次成功的远端态、waiting 时沿用，避免每次切回远端占位卡 + 书库概览总数闪一
    // 下（仿视频页 _videosCache）。失败态不覆盖缓存（离线时下一次 waiting 仍能顶住旧数据）。
    final _ShelfDeletes deletes = ref.watch(_shelfDeletesProvider);
    final _RemoteBookState? snapState = remoteSnapshot?.data;
    if (snapState != null && !snapState.failed) {
      _lastRemoteState = snapState;
    }
    final _RemoteBookState? remoteState = snapState ?? _lastRemoteState;
    // 互联完整支持批次：漫画书架同样显示远端占位卡（_loadRemoteBooks 已按
    // _mangaOnly 分架过滤：漫画架只来 format='manga'+hasMangaContent 的条目）。
    // 「同步与备份 + 互联」模块关掉 → 远端占位卡（含其下载按钮与长按面板）整块不
    // 渲染。取数侧由 [_shouldLoadRemoteBooks] 同门挡住，两处合起来做到零网络请求。
    final bool showRemote =
        remoteState != null &&
        !remoteState.failed &&
        _remotePlaceholdersAllowed;
    // #6352：本地书 / 纯 SRT 有声书刚通过同步或导入进入本帧列表，而远端占位态
    // （snapState ?? _lastRemoteState）尚未完成重拉时，必须按当前帧实时本地键
    // 立即去重（与视频库页 `_remoteEpisodesMirroredLocally` 同口径），否则本地卡与
    // 陈旧远端占位卡会在网格中相邻出现两张同封面卡片，直到进出页面触发对账才恢复。
    final Set<String> liveLocalBookKeys = <String>{
      for (final MediaItem item in allEpubBooksForBorrow)
        if (_parseBookKey(item.mediaIdentifier)
            case final String k) ...<String>[
          k,
          if (_epubUidByKey[k] case final String uid when uid.isNotEmpty) uid,
        ],
      for (final SrtBook srt in allSrtBooks)
        if (srt.bookKey.isNotEmpty) srt.bookKey,
    };
    final Set<String> liveLocalSrtUids = <String>{
      for (final SrtBook srt in allSrtBooks) srt.uid,
    };
    bool isRemoteBookMirroredLocally(RemoteBookInfo b) {
      if (liveLocalBookKeys.contains(sanitizeTtuFilename(b.title))) return true;
      final String? hostKey = b.bookKey;
      if (hostKey != null &&
          hostKey.isNotEmpty &&
          liveLocalBookKeys.contains(hostKey)) {
        return true;
      }
      if (liveLocalBookKeys.contains(b.downloadId)) return true;
      if (b.hasMangaChapters &&
          liveLocalBookKeys.contains(
            InterconnectMangaCatalog.localBookKeyFor(b.downloadId),
          )) {
        return true;
      }
      return false;
    }

    // BUG-2327：远端占位卡同样过搜索——它们与本地卡混排在同一网格里，搜索时
    // 本地卡被裁、远端卡还满屏，用户看到的就是「搜索不生效」。
    final List<RemoteBookInfo> remoteBooks = <RemoteBookInfo>[
      if (showRemote)
        for (final RemoteBookInfo b in remoteState.books)
          // 对端上锁的书（本次会话未解锁）不出占位卡。
          if (!deletes.hidesBook(remoteState, b) &&
              !_landedRemoteDownloadIds.contains(b.downloadId) &&
              !isRemoteBookMirroredLocally(b) &&
              !visibility.hidesRemoteBook(b) &&
              _matchesShelfSearch(<String>[b.title]))
            b,
    ];
    // 纯 SRT（standalone）远端有声书占位（互联后端 listRemoteAudiobooks 的 standalone
    // 项，本地无同 uid SrtBook）——与远端 EPUB 书同门控混排进主网格。
    final List<RemoteAudiobookInfo> remoteSrtBooks = <RemoteAudiobookInfo>[
      if (showRemote)
        for (final RemoteAudiobookInfo b in remoteState.srtAudiobooks)
          if (!deletes.hidesSrt(remoteState, b) &&
              !liveLocalSrtUids.contains(b.identity) &&
              !visibility.hidesRemoteAudiobook(b) &&
              _matchesShelfSearch(<String>[b.title ?? b.identity]))
            b,
    ];
    final List<CollectionGroup<_ShelfBookSlot>> shelfGroups = _foldShelfUnits(
      srtBooks: srtBooks,
      epubBooks: epubBooks,
      remoteBooks: remoteBooks,
      remoteSrtBooks: remoteSrtBooks,
    );
    _lastShelfGroups = shelfGroups;
    // 「管理合集」页的成员数（BUG-4277）：管理页列的是本域全部合集、不随书架
    // 搜索 / 标签 / 阅读状态筛选变，成员数也就只能取**未筛选**全量的折叠结果——
    // 吃上面筛选后的 shelfGroups，搜索一下其它合集在管理页就全成「0 项」，旁边
    // 还挂着删除。全量输入 = 本书架全部 EPUB（去掉以 SRT 卡出现的有声书）+ 全部
    // SRT + 未落地的远端占位（只过「显示远端条目」门，不过搜索）。
    _collectionDisplayCounts.publish<_ShelfBookSlot>(
      // 上锁（未解锁）的作品不计数：管理页的成员数不该透露藏起来的书。
      _foldShelfUnits(
        srtBooks: <SrtBook>[
          for (final SrtBook b in allSrtBooks)
            if (!visibility.hidesSrtBook(b.uid) &&
                (b.bookKey.isEmpty || !visibility.hidesBook(b.bookKey)))
              b,
        ],
        epubBooks: <MediaItem>[
          for (final MediaItem item in filterShelfEntriesByMangaSplit(
            allEpubBooksForBorrow,
            mangaOnly: _mangaOnly,
          ))
            if (!srtBookKeys.contains(_parseBookKey(item.mediaIdentifier)) &&
                !_hidesShelfBook(visibility, item))
              item,
        ],
        remoteBooks: <RemoteBookInfo>[
          if (showRemote)
            for (final RemoteBookInfo b in remoteState.books)
              if (!deletes.hidesBook(remoteState, b) &&
                  !_landedRemoteDownloadIds.contains(b.downloadId) &&
                  !isRemoteBookMirroredLocally(b) &&
                  !visibility.hidesRemoteBook(b))
                b,
        ],
        remoteSrtBooks: <RemoteAudiobookInfo>[
          if (showRemote)
            for (final RemoteAudiobookInfo b in remoteState.srtAudiobooks)
              if (!deletes.hidesSrt(remoteState, b) &&
                  !liveLocalSrtUids.contains(b.identity) &&
                  !visibility.hidesRemoteAudiobook(b))
                b,
        ],
      ),
    );
    // 每组的键只算一次：键要聚合成员并解析显示名，放进比较器会被重算 O(n log n) 次。
    final Map<CollectionGroup<_ShelfBookSlot>, ShelfSortKey> sortKeys =
        <CollectionGroup<_ShelfBookSlot>, ShelfSortKey>{
          for (final CollectionGroup<_ShelfBookSlot> g in shelfGroups)
            g: _shelfGroupSortKey(g),
        };
    final int Function(String a, String b) compareTitles =
        _sortMode == ShelfSortMode.title
        ? _titleOrderFor(<String>[
            for (final ShelfSortKey k in sortKeys.values) k.title,
          ]).compare
        : naturalCompare;
    shelfGroups.sort(
      (CollectionGroup<_ShelfBookSlot> a, CollectionGroup<_ShelfBookSlot> b) =>
          compareShelfSortKeys(
            sortKeys[a]!,
            sortKeys[b]!,
            _sortMode,
            manualRanks: _manualRanks,
            compareTitles: compareTitles,
          ),
    );
    _sortedUnitKeys = <String>[
      for (final CollectionGroup<_ShelfBookSlot> g in shelfGroups)
        sortKeys[g]!.tieKey,
    ];
    // 合集标签过滤：含【全部】选中标签的合集 id（null = 无选中标签，不过滤）。被标签
    // 过滤隐藏的合集连同成员从 shelfGroups 移除（成员随合集隐藏，符合按合集标签显隐
    // 语义）；散书由 filteredBookIdsProvider / filteredSrtBookIdsProvider 另行过滤。
    // collectionFilter 已在 srt 过滤前读取（BUG-940 成员救回共用同一集）。
    // BUG-2968：成员自己命中标签的组也要留（书打了标签、合集没打），否则那本书
    // 活过成员级过滤、折进合集组后又随组被删，按标签筛选就找不到它。
    if (collectionFilter != null) {
      final Set<String>? epubTagged = ref
          .read(filteredBookIdsProvider)
          .valueOrNull;
      bool memberMatched(CollectionOrderingItem<_ShelfBookSlot> it) {
        final _ShelfBookSlot slot = it.payload;
        final SrtBook? srt = slot.srt;
        if (srt != null) return srtFilterSet?.contains(srt.uid) ?? false;
        final MediaItem? epub = slot.epub;
        if (epub == null) return false;
        final String? key = _parseBookKey(epub.mediaIdentifier);
        return key != null && (epubTagged?.contains(key) ?? false);
      }

      shelfGroups.removeWhere(
        (CollectionGroup<_ShelfBookSlot> g) =>
            g.collection != null &&
            !keepCollectionGroupUnderTagFilter(
              collectionId: g.collection!.id,
              collectionFilter: collectionFilter,
              anyMemberMatched: g.items.any(memberMatched),
            ),
      );
    }
    // 块2：记录本帧渲染成合集格子的合集 id（供全选/反选把可见合集纳入整选集）。
    _visibleCollectionIds = <int>[
      for (final CollectionGroup<_ShelfBookSlot> g in shelfGroups)
        if (g.collection != null) g.collection!.id,
    ];
    _remoteMembersByCollection = <int, List<_ShelfBookSlot>>{
      for (final CollectionGroup<_ShelfBookSlot> g in shelfGroups)
        if (g.collection != null)
          g.collection!.id: <_ShelfBookSlot>[
            for (final CollectionOrderingItem<_ShelfBookSlot> it in g.items)
              if (it.payload.remote != null || it.payload.remoteSrt != null)
                it.payload,
          ],
    };
    // Shift 区间选 / 长按扫选的顺序真值：与上面的合集顺序取自同一份 shelfGroups，
    // 故与用户屏幕上的排列逐项一致（排序 / 搜索 / 标签筛选都已作用其上）。散卡组
    // `collection == null` 且 items 长度恒 1；远端占位卡自 BUG-2458 起同样入序
    // （[_looseSelectionKey] 给远端键）。顺序一变，控制器自动清锚点。
    final List<String> visibleLooseKeys = <String>[];
    for (final CollectionGroup<_ShelfBookSlot> g in shelfGroups) {
      if (g.collection != null) continue;
      final String? key = _looseSelectionKey(g.items.first.payload);
      if (key != null) visibleLooseKeys.add(key);
    }
    // 可见序真变了就补一帧：它是 build 期算出来的（搜索 / 标签筛选 / 排序的
    // 结果），而底栏「已选 N」在同一帧更早的位置就读过选中集，会慢一拍且没有
    // 后续 setState 补上。只在多选态补（非多选态选中集恒空）。
    if (_selection.setVisibleOrder(
          loose: visibleLooseKeys,
          collections: _visibleCollectionIds,
        ) &&
        _selectionMode) {
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted) setState(() {});
      });
    }
    _epubCoverUrisByBookKey = epubCoverUrisByBookKey;
    _epubBackedBookKeys = epubBackedBookKeys;
    _epubProgressByBookKey = epubProgressByBookKey;
    // BUG-1008：空态判定看**全部**会渲染成卡的列表（含纯 SRT 远端占位）。标签筛选
    // 激活时才可能落到 tag_no_books_for_filter；旧实现另有一个
    // `hasActiveFilter && epubBooks.isEmpty` 特殊分支——SRT 命中已渲染网格却仍
    // 无条件叠「无匹配」空态文案，且丢 RefreshIndicator / 合集横排行 / 书库概览。
    // 筛选态与常态统一走下方主分支组装（shelfGroups 已能承载纯 SRT 命中结果），
    // 特殊分支消灭。
    // BUG-2327：搜索零命中与标签筛选零命中同一空态（「没有符合筛选的书」），
    // 不能落到「书架为空」占位——那会把用户引去导入。
    final bool searching =
        _searchQuery.trim().isNotEmpty || _readStatusFilter != null;
    if (epubBooks.isEmpty &&
        srtBooks.isEmpty &&
        remoteBooks.isEmpty &&
        remoteSrtBooks.isEmpty) {
      return hasActiveFilter || searching
          ? FushiFloatingChromeInsetPadding(
              child: Center(
                child: FushiPlaceholderMessage(
                  icon: Icons.filter_list_off,
                  message: t.tag_no_books_for_filter,
                ),
              ),
            )
          : FushiFloatingChromeInsetPadding(child: buildPlaceholder());
    }
    // 书架顶部「继续阅读」：hero 喂**未过滤的全量 EPUB-backed `shelfBooks`**
    // （BUG-804，见 [_pickShelfContinue]）。库墙首块已经是同一本且带「继续」标识时
    // 不再单画（[_wallLeadsWithContinue]）。
    final bool hasLocalBooks = epubBooks.isNotEmpty || srtBooks.isNotEmpty;
    final ({MediaItem hero, List<MediaItem> others})? continuePick =
        hasLocalBooks ? _pickShelfContinue(shelfBooks) : null;
    if (hasLocalBooks) _companionHero = continuePick?.hero;
    final bool continueShown =
        continuePick != null &&
        !_wallLeadsWithContinue(shelfGroups, continuePick.hero);
    // 2026-10 动效重做：书架首屏的散书卡错峰淡入（见 FushiStaggeredEntrance）；
    // 窗口关闭后滚动带出的卡瞬间出现，不拖影。
    return FushiEntranceScope(
      child: FushiScrollbar(
        controller: _shelfScrollController,
        child: LayoutBuilder(
          // 下拉刷新：保活后切回书架不再隐式重拉远端，给用户显式强制刷新入口。
          builder: (context, constraints) => LibraryGridZoom(
            // Apple 库页：双指 / 触控板捏合、⌘+ ⌘− 改每行个数（写回「每行数量」
            // 偏好，与「显示」菜单同一份值）；M3E 原样返回子树。
            columns: _shelfCardLayout(constraints).columns,
            choices: libraryGridColumnChoices(libraryGridSizeClassOf(context)),
            onColumnsChanged: _setGridColumns,
            child: FushiRefreshIndicator(
              onRefresh: _pullToRefreshBooks,
              // 叠放工具区的高度（恒定，不随显隐变）：转圈从工具区下沿出来。
              edgeOffset: FushiFloatingChromeInset.of(context),
              child: CustomScrollView(
                controller: _shelfScrollController,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                slivers: [
                  // 叠放工具区让出的顶部高度（不在外壳里时为 0）+ 原有的 gap：内容
                  // 从工具区下方开始、滚动时滚到工具区底下。
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height:
                          FushiFloatingChromeInset.of(context) +
                          tokens.spacing.gap,
                    ),
                  ),
                  // 书架顶部「继续阅读 hero」条。原并排的「统计」三格（总数/在读/
                  // 已完成）按用户反馈移除——右上角「阅读统计」已有完整入口，此处
                  // 属重复信息。无在读候选时整条隐藏。
                  // BUG-804：hero 喂**未过滤的全量 EPUB-backed `books`**（含有声书），
                  // 不是 srt 过滤后的 `epubBooks`——否则读了有声书「继续阅读」永不更新。
                  // 库墙首块已是同一本且带「继续」标识时整段不画（去重，见
                  // [_wallLeadsWithContinue]）。
                  if (continuePick != null && continueShown)
                    SliverToBoxAdapter(
                      child: _buildShelfOverviewSection(
                        continuePick,
                        constraints,
                      ),
                    ),
                  // 封面色块版式：「继续阅读」色块与库墙色块之间隔一个分区标题，
                  // 两组色块不连成一片。
                  if (continueShown && FushiContinueBlocks.active(context))
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        tokens.spacing.page,
                        tokens.spacing.card * 2,
                        tokens.spacing.page,
                        tokens.spacing.card,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: FushiBlockSectionTitle(
                          _mangaOnly
                              ? t.library_organize_domain_manga
                              : t.library_organize_domain_books,
                        ),
                      ),
                    ),
                  // TODO-902: 书架不再按类型分区（删 srt_books_section / section_epub
                  // 两个分区头），SRT 有声书卡与 EPUB 卡混排进同一网格（SRT 在前、EPUB
                  // 在后，沿用各自现有顺序，卡片本身的类型标识保留）。视频不再进书架
                  // （归「视频」tab 独占）。
                  // 合集折成网格里的一个格子，与散书同一个 SliverGrid。多端库联合
                  // 视图（spec §2.1）：远端占位书已作为散卡混入 shelfGroups（撤独立远端分区），
                  // shelfGroups 非空即渲染（含仅远端占位、无任何本地书的情形）。
                  if (shelfGroups.isNotEmpty)
                    ..._buildShelfGroupSlivers(
                      shelfGroups,
                      epubCoverUrisByBookKey,
                      constraints,
                      unitKeys: <String>[
                        for (final CollectionGroup<_ShelfBookSlot> g
                            in shelfGroups)
                          sortKeys[g]!.tieKey,
                      ],
                      // 与合集详情页 `canReorder` 同一口径：多选 / 搜索 / 筛选下不直拖
                      // 重排（只剩拖进合集），排序模式另走拖排网格。
                      dragReorderable:
                          !_selectionMode && !hasActiveFilter && !searching,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 主网格 sliver 组装：合集折成网格里的**一个格子**（[_buildShelfCollectionCard]，
  /// 叠层封面），与散书同一个网格、按 [groups] 已排好的同一顺序混排（合集取成员的
  /// 代表值参与排序，见 `_shelfGroupSortKey`）。远端占位书归属合集时折进该合集格子，
  /// 要下载就进合集详情页点它（[_openCollectionMember]）。
  ///
  /// 历史上还有「整行展开」模式（每个合集一条全宽横排行，偏好值 `rows`），2026-10-13
  /// 用户拍板移除（切换要整棵 sliver 树换形、几百张卡重建，iOS 掉帧；合集多了还把
  /// 散书挤到很下面）。偏好 key `shelf_collection_layout` 冻结不用，旧值 `rows` 无人读取
  /// = 一律按格子显示。
  ///
  /// 排序模式（[_reordering]）下换成 [FushiReorderableGrid]：同列数、同格子比例，
  /// 卡片包 [IgnorePointer]（手势归网格），[unitKeys] 是各格的单元 tieKey。
  List<Widget> _buildShelfGroupSlivers(
    List<CollectionGroup<_ShelfBookSlot>> groups,
    Map<String, String> epubCoverUrisByBookKey,
    BoxConstraints constraints, {
    required List<String> unitKeys,
    required bool dragReorderable,
  }) {
    // 书卡自带约 12 的内边距：网格再左右各缩 gap（8），封面外缘落在页边 20
    // 上，与顶栏胶囊、「继续阅读」hero 同一条竖线（2026-10-30 窄屏截图里书格
    // 比上面两者各往外多出一截）。
    final double gridInset = FushiDesignTokens.of(context).spacing.gap;
    final ({int columns, double cardWidth}) cardLayout = _shelfCardLayout(
      constraints,
    );
    final double cellInset = shelfGridCellInsetFor(
      cardLayout.cardWidth,
      FushiDesignTokens.of(context).spacing.rowVertical,
    );
    // 格子比例按格宽现算：封面区恒为书封比例（见 [shelfBookCellAspectRatio]）。
    final double cellAspectRatio = shelfBookCellAspectRatio(
      cellWidth: cardLayout.cardWidth,
      inset: cellInset,
      footerHeight: ShelfCardMeta.heightFor(context),
    );
    if (_reordering) {
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gridInset),
          sliver: SliverToBoxAdapter(
            child: ShelfCoverMaterialScope(
              material: ShelfCoverMaterial.glossyBook,
              child: ShelfGridCellInset(
                inset: cellInset,
                child: FushiReorderableGrid(
                  key: const ValueKey<String>('reader_shelf_reorder_grid'),
                  itemCount: groups.length,
                  crossAxisCount: cardLayout.columns,
                  childAspectRatio: cellAspectRatio,
                  reordering: true,
                  keyForIndex: (int i) => ValueKey<String>(unitKeys[i]),
                  onReorder: (int from, int to) =>
                      _onShelfReorder(unitKeys, from, to),
                  itemBuilder: (_, int i) => FushiStaggeredEntrance(
                    index: i,
                    child: IgnorePointer(
                      child: _buildShelfGroupCard(
                        groups[i],
                        epubCoverUrisByBookKey,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        // 底部浮动「完成」栏不压住末行。
        const SliverToBoxAdapter(child: SizedBox(height: 96)),
      ];
    }
    final ShellContentLayout contentLayout = _shelfWallLayout;
    if (_shelfSplitsByMetadata) {
      final List<int> rich = <int>[];
      final List<int> rest = <int>[];
      for (int i = 0; i < groups.length; i++) {
        (_groupHasRichMetadata(groups[i], epubCoverUrisByBookKey) ? rich : rest)
            .add(i);
      }
      List<CollectionGroup<_ShelfBookSlot>> pick(List<int> ix) =>
          <CollectionGroup<_ShelfBookSlot>>[for (final int i in ix) groups[i]];
      List<String> keys(List<int> ix) => <String>[
        for (final int i in ix) unitKeys[i],
      ];
      return <Widget>[
        if (rich.isNotEmpty)
          ..._buildShelfBlockSlivers(
            pick(rich),
            epubCoverUrisByBookKey,
            contentLayout,
            unitKeys: keys(rich),
            dragReorderable: dragReorderable,
          ),
        if (rich.isNotEmpty && rest.isNotEmpty)
          SliverToBoxAdapter(
            child: SizedBox(
              height: FushiDesignTokens.of(context).spacing.section,
            ),
          ),
        if (rest.isNotEmpty)
          ..._buildShelfGridSlivers(
            pick(rest),
            epubCoverUrisByBookKey,
            cardLayout: cardLayout,
            cellInset: cellInset,
            cellAspectRatio: cellAspectRatio,
            gridInset: gridInset,
            unitKeys: keys(rest),
            dragReorderable: dragReorderable,
          ),
      ];
    }
    if (contentLayout != ShellContentLayout.grid) {
      return _buildShelfBlockSlivers(
        groups,
        epubCoverUrisByBookKey,
        contentLayout,
        unitKeys: unitKeys,
        dragReorderable: dragReorderable,
      );
    }
    return _buildShelfGridSlivers(
      groups,
      epubCoverUrisByBookKey,
      cardLayout: cardLayout,
      cellInset: cellInset,
      cellAspectRatio: cellAspectRatio,
      gridInset: gridInset,
      unitKeys: unitKeys,
      dragReorderable: dragReorderable,
    );
  }

  /// 色块库墙（拼贴 / 规整色块）的 sliver。
  List<Widget> _buildShelfBlockSlivers(
    List<CollectionGroup<_ShelfBookSlot>> groups,
    Map<String, String> epubCoverUrisByBookKey,
    ShellContentLayout contentLayout, {
    required List<String> unitKeys,
    required bool dragReorderable,
  }) {
    {
      // 封面色块布局：同一份分组、同一套直拖重排；每格包 [FushiCoverBlockScope]
      // 让散卡视觉（[_bookCardLayout]）换成色块，格子内边距清零（色块自带圆角
      // 与间距）。合集卡尺寸档显式传入。左右边距与顶栏胶囊同一条竖线（page）。
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.symmetric(
            horizontal: FushiDesignTokens.of(context).spacing.page,
          ),
          sliver: LibraryDragReorderScope(
            enabled: dragReorderable,
            onReorder: (int from, int to) =>
                _onShelfDragReorder(unitKeys, from, to),
            // 单本书收窄到 [kFushiCoverBlockTargetWidthSingle]，合集（扇形
            // 多封面）占宽块（2026-11-12 用户：「感觉一本书占太多位置了」）。
            child: SliverFushiCoverBlocks(
              layout: contentLayout,
              itemCount: groups.length,
              targetWidth: kFushiCoverBlockTargetWidthWide,
              narrowTargetWidth: kFushiCoverBlockTargetWidthSingle,
              isWideItem: (int i) => groups[i].collection != null,
              itemBuilder:
                  (BuildContext context, int i, FushiCoverBlockSize size) =>
                      KeyedSubtree(
                        key: ValueKey<String>(unitKeys[i]),
                        child: FushiCoverBlockScope(
                          size: size,
                          child: ShelfGridCellInset(
                            inset: 0,
                            child: LibraryReorderCell(
                              index: i,
                              child: _buildShelfGroupCard(
                                groups[i],
                                epubCoverUrisByBookKey,
                                block: size,
                              ),
                            ),
                          ),
                        ),
                      ),
            ),
          ),
        ),
      ];
    }
  }

  /// 普通封面网格库墙的 sliver。
  List<Widget> _buildShelfGridSlivers(
    List<CollectionGroup<_ShelfBookSlot>> groups,
    Map<String, String> epubCoverUrisByBookKey, {
    required ({int columns, double cardWidth}) cardLayout,
    required double cellInset,
    required double cellAspectRatio,
    required double gridInset,
    required List<String> unitKeys,
    required bool dragReorderable,
  }) {
    final Map<String, int> unitIndexByKey = <String, int>{
      for (int i = 0; i < unitKeys.length; i++) unitKeys[i]: i,
    };
    return <Widget>[
      // 2026-10-25 库页定版：书架 / 漫画库的条目材质是光面书皮（单本）/ 扇形
      // （合集），墨水屏由 [shelfCoverMaterialOf] 自动退回描边封面框。只包网格：
      // 顶部「继续阅读」hero 不在本次定版范围内。
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gridInset),
        sliver: ShelfGridCellInset(
          inset: cellInset,
          child: ShelfCoverMaterialScope(
            material: ShelfCoverMaterial.glossyBook,
            // 桌面直拖：卡与卡之间 = 重排，合集卡正中 = 放进合集（懒构建不变）。
            child: LibraryDragReorderScope(
              enabled: dragReorderable,
              onReorder: (int from, int to) =>
                  _onShelfDragReorder(unitKeys, from, to),
              child: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cardLayout.columns,
                  childAspectRatio: cellAspectRatio,
                ),
                itemCount: groups.length,
                findChildIndexCallback: (Key key) {
                  if (key is ValueKey<String>) {
                    return unitIndexByKey[key.value];
                  }
                  return null;
                },
                itemBuilder: (_, int i) => FushiStaggeredEntrance(
                  key: ValueKey<String>(unitKeys[i]),
                  index: i,
                  child: LibraryReorderCell(
                    index: i,
                    child: _buildShelfGroupCard(
                      groups[i],
                      epubCoverUrisByBookKey,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  /// 统一合集 Phase 4：渲染一个书架 group——散书（collection==null，单成员）回退到原有
  /// 卡片渲染（与历史逐像素一致）；合集 group 渲染 [SeriesShelfCard]（扇形封面 + 副行）。
  /// 合集 group 走 [_buildShelfCollectionCard] 格子。
  Widget _buildShelfGroupCard(
    CollectionGroup<_ShelfBookSlot> group,
    Map<String, String> epubCoverUrisByBookKey, {
    FushiCoverBlockSize? block,
  }) {
    final MediaCollectionRow? collection = group.collection;
    if (collection == null) {
      final _ShelfBookSlot slot = group.coverItem.payload;
      // 多端库联合视图（spec §2.1）：远端占位散卡走远端书卡渲染（副行「☁ 未下载」+ 远端封面
      // + 下载按钮，点击复用下载→入库链）。远端书永无合集归属，只走此散卡路径。
      final RemoteBookInfo? remote = slot.remote;
      if (remote != null) {
        return _buildRemoteBookCard(remote);
      }
      final RemoteAudiobookInfo? remoteSrt = slot.remoteSrt;
      if (remoteSrt != null) {
        return _buildRemoteSrtCard(remoteSrt);
      }
      final SrtBook? srt = slot.srt;
      if (srt != null) {
        return _withWorkKindsBadge(
          _buildSrtCard(srt, epubCoverUri: epubCoverUrisByBookKey[srt.bookKey]),
          bookKey: srt.bookKey,
        );
      }
      final MediaItem epub = slot.epub!;
      return _withWorkKindsBadge(
        buildMediaItem(epub),
        bookKey: _parseBookKey(epub.mediaIdentifier),
      );
    }
    return WorkKindsBadgeOverlay.collection(
      database: ref.read(appProvider).database,
      collectionId: collection.id,
      enabled: !_selectionMode && !_reordering,
      onPressed: _showWorkLinks,
      child: _buildShelfCollectionCard(
        group,
        epubCoverUrisByBookKey,
        block: block,
      ),
    );
  }

  /// 书卡右上角的「另有：漫画 · 动画」角标（AI 库管家 spec §4.3），数据取进程级
  /// 作品图缓存，不逐卡查库。没有 bookKey（异常行）原样返回。
  Widget _withWorkKindsBadge(Widget card, {required String? bookKey}) {
    if (bookKey == null || bookKey.isEmpty) return card;
    return WorkKindsBadgeOverlay.entry(
      database: ref.read(appProvider).database,
      endpoint: (kind: MediaLinkKind.book, key: bookKey),
      enabled: !_selectionMode && !_reordering,
      onPressed: _showWorkLinks,
      child: card,
    );
  }

  /// 「同一作品」弹窗（书没有详情页，区块装进弹窗）：书卡菜单与卡片角标共用。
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

  /// 书架散卡的封面色块视觉（[_bookCardLayout] 在色块布局格子里改走这里）：
  /// 信息与网格卡同一份 [_ShelfMetaSpec]，勾选圈 / 选中罩读卡壳广播的
  /// [ShelfCoverSelection]。
  Widget _shelfCoverBlock({
    required FushiCoverBlockSize size,
    required String title,
    required List<Widget> covers,
    required _ShelfMetaSpec meta,
    List<BookTagRow> tags = const <BookTagRow>[],
    List<ShelfMetaTag>? metaTags,
    Widget? coverOverlay,
    ImageProvider? tintImage,
    String? byline,
    bool continuesOnTap = false,
    FushiSeriesMeta? series,
  }) {
    final List<ShelfMetaTag> resolvedTags = metaTags ?? _shelfMetaTags(tags);
    // 拼贴首块（设计稿 `.bk.hero`）：读到一半的书顶上一枚「继续阅读」chip；点卡
    // 就是接着读的（单本书，不是合集 / 远端占位）再画「继续」按钮外观。
    final bool hero = size == FushiCoverBlockSize.hero;
    final double? value = meta.completed ? 1 : meta.progress;
    final bool reading = !meta.completed && value != null && value > 0;
    // 有刮削资料的合集（[series] 非 null）与视频库系列卡同一个系列色块
    // （[fushiSeriesCoverBlock]：竖版海报斜放 + 无字背景图 + logo / 概览 /
    // chip）；其余参数（继续阅读 / 进度 / 标签 / 选中）与书封摆法同一份。
    final Widget block = fushiSeriesCoverBlock(
      size: size,
      art: series == null
          ? FushiCoverBlockArt.book
          : FushiCoverBlockArt.portrait,
      title: title,
      covers: covers,
      meta: series,
      backdrop: fushiSeriesBackdrop(series?.backdrop),
      byline: byline != null && byline.trim().isNotEmpty ? byline.trim() : null,
      eyebrow: hero && reading ? t.book_continue_reading : null,
      action: hero && reading && continuesOnTap && !_selectionMode
          ? FushiCoverBlockAction(
              icon: Icons.auto_stories_rounded,
              label: t.home_continue,
            )
          : null,
      tintImage:
          tintImage ??
          (covers.isEmpty ? null : fushiCoverImageOf(covers.first)),
      metaKey: meta.key,
      subtitle: meta.status,
      leadingIcon: meta.icon,
      tone: meta.tone,
      progress: meta.progress,
      completed: meta.completed,
      trailing: resolvedTags.isEmpty ? null : ShelfMetaTags(tags: resolvedTags),
      coverOverlay: coverOverlay,
      hoverEnabled: !_selectionMode,
    );
    final String? tooltip = meta.tooltip;
    // 色块整块都是卡面：触屏长按必须归卡壳（[_bookCardShell] 的 onLongPress =
    // 上下文菜单 / 远端占位卡选项面板，BUG-416），tooltip 不能挂长按识别器抢走
    // 它（原网格卡的 tooltip 只包封面下那行副行，不覆盖封面）。manual = 触屏不
    // 触发，鼠标悬停照常显示。
    return tooltip == null
        ? block
        : FushiTooltip(
            message: tooltip,
            triggerMode: TooltipTriggerMode.manual,
            child: block,
          );
  }

  /// 合集「单个格子」卡：扇形封面（材质库页下组内最多 4 本，[_collectionCardCovers]）
  /// + 封面下副行「N 卷 · 读到第 X 卷 · ●标签」+ 合集阅读进度条（封面上不压角标）。
  /// 整行展开模式下合集行头的能力全部搬到这张卡上：
  /// - 点击 = 进合集详情页；多选态点击 = 整选合集；Ctrl/⌘/Shift + 点击直接进多选；
  /// - 长按 / 右键 = 合集上下文菜单（[_showCollectionContextMenu]，与行头同一个）；
  /// - 拖标签到卡 = 给合集打标签；拖书卡到卡 = 加入该合集；
  /// - focusId 沿用 `reader-shelf-collection-<id>`（手柄 / 键盘映射不变）。
  Widget _buildShelfCollectionCard(
    CollectionGroup<_ShelfBookSlot> group,
    Map<String, String> epubCoverUrisByBookKey, {
    FushiCoverBlockSize? block,
  }) {
    final MediaCollectionRow collection = group.collection!;
    final int memberCount = group.items.length;
    final bool selected =
        _selectionMode && _selectedCollectionIds.contains(collection.id);
    void openOrSelect() {
      if (selectionEntryModifierPressed(context)) {
        _enterSelectionWith(SelectionSlot.collection(collection.id));
        return;
      }
      _openCollectionDetail(collection);
    }

    final double? readFraction = _collectionReadFraction(group);
    final Widget card = block != null
        ? _shelfCollectionBlockCard(
            group,
            collection,
            epubCoverUrisByBookKey,
            size: block,
            readFraction: readFraction,
            selected: selected,
            onOpen: openOrSelect,
          )
        : SeriesShelfCard(
            key: ValueKey<String>(
              'reader_shelf_collection_card_${collection.id}',
            ),
            name: collection.name,
            itemCount: memberCount,
            // 「N 卷 · 读到第 X 卷」（原封面左上「N 册」+ 右上「系列」两枚角标）；
            // 标签排在副行尾部（色点 + 名字）。
            subtitle: _collectionStatusLabel(group, readFraction),
            tags: _shelfMetaTags(
              _tagsFromMap(
                ref.watch(collectionTagMapProvider).valueOrNull,
                collection.id,
              ),
            ),
            slotAspectRatio: kShelfBookCardAspectRatio,
            // Gamepad/keyboard focus id：与散书卡同 'reader-shelf-<kind>-<id>' 方案，
            // 折叠合集可被 D-pad 到达。
            focusId: FushiFocusId('reader-shelf-collection-${collection.id}'),
            covers: _collectionCardCovers(group, epubCoverUrisByBookKey),
            progress: readFraction,
            selectionKey: 'collection_${collection.id}',
            selectionMode: _selectionMode,
            selected: selected,
            onSelectionToggle: () => _toggleCollectionSelection(collection.id),
            onTap: openOrSelect,
            onLongPress: () => _companionPressed(
              FushiFocusId('reader-shelf-collection-${collection.id}'),
              () => _showCollectionContextMenu(collection),
            ),
            onSecondaryTap: () => _showCollectionContextMenu(collection),
          );
    final SelectionSlot slot = SelectionSlot.collection(collection.id);
    // 多选态不建拖放接收端（选卡时不误触拖标签 / 拖书，与散书卡一致）。
    if (_selectionMode) return SelectionSlotTarget(slot: slot, child: card);
    return SelectionSlotTarget(
      slot: slot,
      child: CollectionDropTarget(
        onMediaDropped: (MediaRef mediaRef) =>
            _addMediaToCollection(collection.id, mediaRef),
        child: BookDragTarget(
          bookId: 'collection:${collection.id}',
          onTagDropped: (BookTagRow tag) =>
              _addTagToCollection(collection.id, tag),
          child: card,
        ),
      ),
    );
  }

  /// 合集的封面色块卡（色块布局下代替 [SeriesShelfCard]）：交互与 [SeriesShelfCard]
  /// 同一套——点击 / Enter = [onOpen]（多选态 = 整选合集）、长按 / 手柄长按 A /
  /// 右键 = 合集菜单（多选态压制）、focusId 沿用 `reader-shelf-collection-<id>`；
  /// 封面是成员扇形（最多 3 本），副行 / 进度 / 标签与网格卡同源。
  Widget _shelfCollectionBlockCard(
    CollectionGroup<_ShelfBookSlot> group,
    MediaCollectionRow collection,
    Map<String, String> epubCoverUrisByBookKey, {
    required FushiCoverBlockSize size,
    required double? readFraction,
    required bool selected,
    required VoidCallback onOpen,
  }) {
    final FushiFocusId focusId = FushiFocusId(
      'reader-shelf-collection-${collection.id}',
    );
    void openMenu() => _companionPressed(
      focusId,
      () => _showCollectionContextMenu(collection),
    );
    final double? progress = readFraction?.clamp(0.0, 1.0);
    final Widget card = shelfCoverCard(
      key: ValueKey<String>('reader_shelf_collection_card_${collection.id}'),
      focusId: focusId,
      onTap: _selectionMode
          ? () => _toggleCollectionSelection(collection.id)
          : onOpen,
      onLongPress: _selectionMode ? null : openMenu,
      onSecondaryTap: _selectionMode
          ? null
          : () => _showCollectionContextMenu(collection),
      child: _shelfCoverBlock(
        size: size,
        title: collection.name,
        covers: _collectionCardCovers(
          group,
          epubCoverUrisByBookKey,
        ).take(3).toList(growable: false),
        meta: _ShelfMetaSpec(
          status: _collectionStatusLabel(group, readFraction),
          progress: progress,
          completed: progress != null && progress >= 1,
        ),
        metaTags: _shelfMetaTags(
          _tagsFromMap(
            ref.watch(collectionTagMapProvider).valueOrNull,
            collection.id,
          ),
        ),
        series: _shelfCollectionSeriesMeta(group),
      ),
    );
    return FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => ShelfCoverSelection(
        selectionMode: _selectionMode,
        selected: selected,
        child: GamepadLongPressActions(
          onLongPress: _selectionMode ? null : openMenu,
          child: card,
        ),
      ),
    );
  }

  /// 合集的系列色块元数据：合集有刮削资料（[CollectionScrapeMeta] 行）或附加图组
  /// 里有横版背景图时非 null，色块改画与视频库系列卡同一个系列色块；都没有为
  /// null（保持书封扇形摆法）。概览 = 刮削标签前两个 · ★ 评分，chip = 年份 · N 卷。
  /// 只读 [_loadShelfMaps] 已批量预取的映射，零查询 / 零 IO。
  ///
  /// 合集自己没刮削过时借成员的（[_borrowedCollectionSeries]，2026-11-16 用户
  /// 拍板）：最前那卷的横版海报 / 类型 / 评分画成系列块；合集有资料行但没有背景图
  /// 时只借背景图（[fushiCollectionSeriesInfo]，与合集详情页 / 首页同一口径）。
  FushiSeriesMeta? _shelfCollectionSeriesMeta(
    CollectionGroup<_ShelfBookSlot> group,
  ) {
    final MediaCollectionRow? collection = group.collection;
    if (collection == null) return null;
    final String? backdrop = _collectionBackdropPathById[collection.id];
    final String? logo = _collectionLogoPathById[collection.id];
    final FushiSeriesMeta? own = collectionSeriesMeta(
      scrape: _collectionScrapeMetaById[collection.id],
      backdrop: backdrop == null ? null : resizedFileImage(File(backdrop)),
      logo: logo == null ? null : resizedFileImage(File(logo)),
      countLabel: t.shelf_collection_volume_count(n: group.items.length),
    );
    return fushiCollectionSeriesInfo(
      own: own == null ? null : (meta: own, summary: null),
      borrowed: () => _borrowedCollectionSeries(group),
    )?.meta;
  }

  /// 合集借用的成员刮削资料：先看「继续」会打开的那卷（[_collectionContinueIndex]），
  /// 再按组内序找第一个有单本刮削数据的成员；chip 的数量段仍是合集卷数。都没有
  /// 为 null。
  ({FushiSeriesMeta meta, String? summary})? _borrowedCollectionSeries(
    CollectionGroup<_ShelfBookSlot> group,
  ) {
    final List<CollectionOrderingItem<_ShelfBookSlot>> items = group.items;
    if (items.isEmpty) return null;
    final int front = _collectionContinueIndex(group) ?? 0;
    for (final int i in <int>[
      front,
      for (int j = 0; j < items.length; j++)
        if (j != front) j,
    ]) {
      final _ShelfBookSlot slot = items[i].payload;
      final MediaItem? epub = slot.epub;
      final SrtBook? srt = slot.srt;
      final String? key = epub != null
          ? _itemScrapeKeyForEpub(_parseBookKey(epub.mediaIdentifier))
          : srt != null
          ? _itemScrapeKeyForSrt(srt)
          : null;
      if (key == null) continue;
      final String? backdrop = _itemBackdropPathByKey[key];
      final String? logo = _itemLogoPathByKey[key];
      final FushiSeriesMeta? meta = itemSeriesMeta(
        scrape: _itemScrapeMetaByKey[key],
        backdrop: backdrop == null ? null : resizedFileImage(File(backdrop)),
        logo: logo == null ? null : resizedFileImage(File(logo)),
        countLabel: t.shelf_collection_volume_count(n: items.length),
      );
      if (meta == null) continue;
      return (meta: meta, summary: _itemScrapeMetaByKey[key]?.summary);
    }
    return null;
  }

  /// 合集格子的扇形封面（2026-10-25 库页定版，最多 4 本，首个 = 最前）。
  ///
  /// 最前那本：合集自设封面（`MediaCollections.coverPath`，文件还在才用）→ 没设时
  /// 显示「继续」会打开的那本（与合集详情页同一判据 [pickContinueIndex]）——看到
  /// 第五本，系列卡最前就是第五本。后面依次是组内序里其余成员的封面（跳过已当最前
  /// 的那本），凑满 4 本为止。
  ///
  /// NSFW（拍板台 w04vrhUAaX）**逐张判定**：成员封面按成员自己（自己被标或所在任一
  /// NSFW 合集），合集自设封面按合集。不在卡壳上挂合集一层——那样没标 NSFW 的合集
  /// 会把其中被标的那一卷原样露出来；合集被标时成员经合集继承同样全部模糊。只有
  /// 最前那张压「已隐藏」图标，叠在后面的几张只模糊。
  List<Widget> _collectionCardCovers(
    CollectionGroup<_ShelfBookSlot> group,
    Map<String, String> epubCoverUrisByBookKey,
  ) {
    final List<CollectionOrderingItem<_ShelfBookSlot>> items = group.items;
    if (items.isEmpty) return const <Widget>[];
    Widget memberCover(_ShelfBookSlot slot, {required bool front}) =>
        MediaNsfwCover(
          target: _slotNsfwTarget(slot),
          showIcon: front,
          child: _slotCover(slot, epubCoverUrisByBookKey),
        );
    final int? frontIndex;
    final Widget front;
    final MediaCollectionRow? collection = group.collection;
    final String? own = rootRegistry.tryResolveNullable(collection?.coverPath);
    if (LocalCoverPresence.instance.mayExist(own)) {
      frontIndex = null;
      front = MediaNsfwCover(
        target: collection == null
            ? null
            : MediaNsfwTarget.collection(collection.id),
        child: _buildFileCover(own!, Icons.collections_bookmark_outlined),
      );
    } else {
      frontIndex = _collectionContinueIndex(group) ?? 0;
      front = memberCover(items[frontIndex].payload, front: true);
    }
    return <Widget>[
      front,
      for (int i = 0; i < items.length; i++)
        if (i != frontIndex) memberCover(items[i].payload, front: false),
    ].take(4).toList(growable: false);
  }

  /// 书架槽位的 NSFW 宿主：本地 EPUB 按 bookKey、本地字幕书按 uid；远端占位条目
  /// 在本机不可标（null，不模糊）。
  MediaNsfwTarget? _slotNsfwTarget(_ShelfBookSlot slot) {
    if (slot.remote != null || slot.remoteSrt != null) return null;
    final SrtBook? srt = slot.srt;
    if (srt != null) return MediaNsfwTarget.srtBook(srt.uid);
    final MediaItem? epub = slot.epub;
    final String? bookKey = epub == null
        ? null
        : _parseBookKey(epub.mediaIdentifier);
    return bookKey == null ? null : MediaNsfwTarget.book(bookKey);
  }

  /// 合集里「继续」会打开的那本的下标（[pickContinueIndex]）；空合集 null。
  int? _collectionContinueIndex(CollectionGroup<_ShelfBookSlot> group) =>
      pickContinueIndex<CollectionOrderingItem<_ShelfBookSlot>>(
        group.items,
        (CollectionOrderingItem<_ShelfBookSlot> it) =>
            _slotContinueInfo(it.payload),
      );

  /// 合集卡副行的状态段：读过任一成员 →「N 卷 · 读到第 X 卷」（X = 「继续」那本
  /// 在组内序的位置）；一本没读过 →「N 卷 · 未读」；成员都没有进度真值（远端
  /// 占位 / 纯字幕书）→ 只写「N 卷」，再按 [readFraction] 补合集阅读进度。
  String _collectionStatusLabel(
    CollectionGroup<_ShelfBookSlot> group,
    double? readFraction,
  ) {
    final int count = group.items.length;
    final String countLabel = t.shelf_collection_volume_count(n: count);
    final bool anyRead = group.items.any((
      CollectionOrderingItem<_ShelfBookSlot> it,
    ) {
      final CollectionMemberInfo? info = _slotContinueInfo(it.payload);
      return info != null &&
          (info.finished ||
              info.lastReadAt != null ||
              (info.progress ?? 0) > 0);
    });
    if (anyRead) {
      final int index = _collectionContinueIndex(group) ?? 0;
      // 「读到第 N 卷」的 N 是卷号（与首页续读卡同一判据），不是组内位置：合集
      // 顺序错乱时位置会把第 3 卷说成第 13 卷。
      final List<String> titles = <String>[
        for (final CollectionOrderingItem<_ShelfBookSlot> it in group.items)
          _slotDisplayTitle(it.payload),
      ];
      return t.shelf_card_meta_series_reading(
        n: count,
        index: collectionMemberVolumeNumber(
          title: titles[index],
          memberTitles: titles,
          memberOrdinal: index + 1,
        ),
      );
    }
    if (readFraction == null) return countLabel;
    return '$countLabel · ${_readProgressLabel(readFraction)}';
  }

  /// 书架合集卡挑封面用的成员进度（不建封面 / 标题，口径同
  /// [_collectionMemberInfo]）。远端占位没有本地进度，用 host 清单带来的进度
  /// （[remoteBookMemberInfo]，反馈 vHa0VKme1R：没下载的那卷读过也要算）。
  CollectionMemberInfo? _slotContinueInfo(_ShelfBookSlot slot) {
    final RemoteBookInfo? remote = slot.remote;
    if (remote != null) return remoteBookMemberInfo(remote);
    final RemoteAudiobookInfo? remoteSrt = slot.remoteSrt;
    if (remoteSrt != null) return remoteAudiobookMemberInfo(remoteSrt);
    final MediaItem? epub = slot.epub;
    final SrtBook? srt = slot.srt;
    final String? bookKey =
        srt?.bookKey ??
        (epub == null ? null : _parseBookKey(epub.mediaIdentifier));
    if (bookKey == null || bookKey.isEmpty) return null;
    final ({int position, int duration})? progress = epub != null
        ? (position: epub.position, duration: epub.duration)
        : _epubProgressByBookKey[bookKey];
    return CollectionMemberInfo(
      progress: progress == null || progress.duration <= 0
          ? null
          : (progress.position / progress.duration).clamp(0.0, 1.0),
      lastReadAt: lastReadAtForBookKey(
        _lastReadAtByBookKey,
        _epubUidByKey,
        bookKey,
      ),
      finished:
          _bookReadStatus(bookKey: bookKey, progress: progress) ==
          ShelfReadStatus.finished,
    );
  }

  /// 合集阅读进度（格子封面底边进度条）：成员进度的平均值，标了读完的成员按满格
  /// 算；远端书占位按 host 清单的进度计（[remoteBookProgressFraction]）；纯字幕书
  /// （本地 / 远端，没有进度真值）不计入分母。没有可计的成员返回 null。
  double? _collectionReadFraction(CollectionGroup<_ShelfBookSlot> group) {
    double sum = 0;
    int counted = 0;
    for (final CollectionOrderingItem<_ShelfBookSlot> it in group.items) {
      final _ShelfBookSlot slot = it.payload;
      final RemoteBookInfo? remote = slot.remote;
      if (remote != null) {
        counted++;
        sum += remoteBookProgressFraction(remote) ?? 0;
        continue;
      }
      final MediaItem? epub = slot.epub;
      final String? bookKey =
          slot.srt?.bookKey ??
          (epub == null ? null : _parseBookKey(epub.mediaIdentifier));
      if (bookKey == null || bookKey.isEmpty) continue;
      final ({int position, int duration})? progress = epub != null
          ? (position: epub.position, duration: epub.duration)
          : _epubProgressByBookKey[bookKey];
      counted++;
      if (_bookReadStatus(bookKey: bookKey, progress: progress) ==
          ShelfReadStatus.finished) {
        sum += 1;
      } else if (progress != null && progress.duration > 0) {
        sum += (progress.position / progress.duration).clamp(0.0, 1.0);
      }
    }
    if (counted == 0) return null;
    return sum / counted;
  }

  /// 取一个排序槽的封面图（仅封面，无交互），供系列折叠卡片复用。
  Widget _slotCover(
    _ShelfBookSlot slot,
    Map<String, String> epubCoverUrisByBookKey,
  ) {
    // 远端占位卡的堆叠封面：EPUB 用远端封面，纯 SRT 用占位图标（无远端封面来源）。
    final RemoteBookInfo? remote = slot.remote;
    if (remote != null) return _buildRemoteBookCover(remote);
    if (slot.remoteSrt != null) {
      return _coverPlaceholderIcon(Icons.headphones_outlined);
    }
    final SrtBook? srt = slot.srt;
    if (srt != null) {
      return _buildSrtCover(
        srt,
        epubCoverUri: epubCoverUrisByBookKey[srt.bookKey],
      );
    }
    final MediaItem item = slot.epub!;
    return FadeInImage(
      imageErrorBuilder: (_, __, ___) =>
          _coverPlaceholderIcon(Icons.menu_book_outlined),
      placeholder: MemoryImage(kTransparentImage),
      image: mediaSource.getDisplayThumbnailFromMediaItem(
        appModel: appModel,
        item: item,
      ),
      fit: _bookCardCoverFit,
    );
  }

  /// 合集行头长按/右键菜单（统一三库页合集菜单）：打开/重命名/标签/删除，动作
  /// 语义与合集详情页 AppBar 同源；删除支持「连同书一起删」勾选（复用
  /// [_deleteCollectionMembersMedia] 分派纪律）。
  /// 合集长按菜单的封面图源：自设封面 → 按合集内顺序第一本有封面的书（与书卡
  /// 同一取图链 `getDisplayThumbnailFromMediaItem`）。都没有时为 null。
  Future<ImageProvider?> _collectionMenuCoverImage(
    MediaCollectionRow collection,
  ) async {
    final String? own = rootRegistry.tryResolveNullable(collection.coverPath);
    if (presentCoverImage(own) case final ImageProvider image) return image;
    final List<MediaItem> books =
        ref.read(fushiBooksProvider(JapaneseLanguage.instance)).valueOrNull ??
        const <MediaItem>[];
    final Map<String, MediaItem> byKey = <String, MediaItem>{
      for (final MediaItem item in books)
        if (_parseBookKey(item.mediaIdentifier) case final String key)
          key: item,
    };
    // 成员键（uid / 旧行 bookKey）→ 本机 bookKey；不在本机库的成员 byKey 里也没有。
    for (final String bookKey in await appModel.database.epubMemberBookKeys(
      await appModel.database.getCollectionItems(collection.id),
    )) {
      final MediaItem? item = byKey[bookKey];
      if (item == null || (item.imageUrl?.isEmpty ?? true)) continue;
      return mediaSource.getDisplayThumbnailFromMediaItem(
        appModel: appModel,
        item: item,
      );
    }
    return null;
  }

  Future<void> _showCollectionContextMenu(MediaCollectionRow collection) async {
    // 右键锚点只在同步派发期间可读：先取下来，下面 await 取封面后仍弹在指针处。
    final Offset? anchor = activeContextMenuAnchor;
    final RenderRepaintBoundary? source = activeContextMenuSource;
    final ImageProvider? coverImage = await _collectionMenuCoverImage(
      collection,
    );
    if (!mounted) return;
    return showCollectionContextDialog(
      context: context,
      anchor: anchor,
      source: source,
      db: appModel.database,
      collection: collection,
      coverImage: coverImage,
      coverMaterial: ShelfCoverMaterial.glossyBook,
      onOpenDetail: () => _openCollectionDetail(collection),
      onChanged: () {
        // 改名/删除影响折叠映射；标签影响行头 chip；删本体影响书架条目。
        ref.invalidate(collectionTagMapProvider);
        ref.invalidate(filteredCollectionIdsProvider);
        ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
        ref.invalidate(srtBooksProvider);
        _shelfMapsFuture = _loadShelfMaps();
        if (mounted) setState(() {});
      },
      onDeleteMembersMedia: _deleteCollectionMembersMedia,
      deleteMembersCheckboxLabel: t.delete_collection_also_books,
      deleteMembersStatisticsSubtitle: _statisticsSubtitle,
      deleteMembersDisclosure: buildDeletionDisclosure(
        target: DeletionDisclosureTarget.shelfBook,
      ),
      extraListActions: <DialogListAction>[
        // 整部作品的默认内容语言：没有自己语言的书继承它。
        DialogListAction(
          label: t.book_language_action,
          icon: Icons.translate,
          group: DialogActionGroup.settings,
          onPressed: () => unawaited(
            pickCollectionContentLanguage(
              context: context,
              db: appModel.database,
              collectionId: collection.id,
            ),
          ),
        ),
        // 漫画合集「识别文字」（拍板 xermqKZnVP）：右键菜单里是一个子菜单行，宽屏
        // 对话框里展开成下面两项。
        if (_collectionOcrAvailable)
          DialogWorkbenchAction(
            label: t.manga_library_ocr_action,
            icon: FushiIcons.ocr,
            onPressed: () {},
            children: <DialogListAction>[
              DialogListAction(
                label: t.manga_collection_ocr_all_action,
                icon: FushiIcons.ocr,
                group: DialogActionGroup.content,
                onPressed: () => unawaited(
                  _recognizeCollectionText(collection, pickVolumes: false),
                ),
              ),
              DialogListAction(
                label: t.manga_collection_ocr_pick_action,
                icon: FushiIcons.checklist,
                group: DialogActionGroup.content,
                onPressed: () => unawaited(
                  _recognizeCollectionText(collection, pickVolumes: true),
                ),
              ),
            ],
          ),
      ],
    );
  }

  /// 「管理合集」页：本库页域（书架 / 漫画库）的全部合集，行动作复用本页的
  /// 合集详情与合集菜单。
  void _openCollectionManagement() {
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => CollectionManagementPage(
          database: appModel.database,
          domain: _mangaOnly
              ? CollectionShelfDomain.manga
              : CollectionShelfDomain.books,
          onOpenCollection: _openCollectionDetail,
          onShowCollectionMenu: _showCollectionContextMenu,
          displayCounts: _collectionDisplayCounts,
        ),
      ),
    );
  }

  /// 本页书列表是否已经到过一次（[_buildBodyWithSrtBooks] 置位）。之前不接「打开
  /// 合集」请求：详情页成员可见性（[_isCollectionMemberVisible]）按本页书列表判，
  /// 书还没到时详情页会是空的。
  bool _shelfBooksReady = false;

  /// 首页「最近添加」系列合并卡要打开本库的某个合集（[requestShelfCollectionOpen]，
  /// H8）：请求属于本实例（书架 / 漫画库按 [_mangaOnly] 分）且书列表已到时接单，
  /// 用与书架合集卡同一个出口 [_openCollectionDetail] 打开。tab 懒构建时请求先于
  /// 本页存在，由书列表首次到达时补一次（见 [_buildBodyWithSrtBooks]）。
  void _onCollectionOpenRequested() {
    if (!mounted || !_shelfBooksReady) return;
    final int? collectionId = takeShelfCollectionOpenRequest(manga: _mangaOnly);
    if (collectionId == null) return;
    unawaited(_openRequestedCollection(collectionId));
  }

  Future<void> _openRequestedCollection(int collectionId) async {
    final MediaCollectionRow? collection = await appModelNoUpdate.database
        .getMediaCollectionById(collectionId);
    if (collection == null || !mounted) return;
    _openCollectionDetail(collection);
  }

  /// 统一合集 Phase 4：打开合集详情页（成员网格 / 重命名 / 删除 / 移出）。写库后重载。
  void _openCollectionDetail(MediaCollectionRow collection) {
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => MediaCollectionGridDetailPage(
          database: appModel.database,
          collection: collection,
          memberCardBuilder: _buildCollectionMemberCard,
          onDownloadBooks:
              _remoteMembersByCollection[collection.id]?.any(
                    (_ShelfBookSlot slot) =>
                        slot.remote?.hasMangaChapters != true,
                  ) ==
                  true
              ? (BuildContext detail) =>
                    _downloadCollectionBooks(detail, collection.id)
              : null,
          isMemberVisible: _isCollectionMemberVisible,
          onOpenMember: _openCollectionMember,
          // BUG-2969：成员右键 / 长按与书架卡同一个菜单（含标签）。
          onShowMemberMenu: _showCollectionMemberMenu,
          onChanged: () {
            _shelfMapsFuture = _loadShelfMaps();
            if (mounted) setState(() {});
          },
          onDeleteMembersMedia: _deleteCollectionMembersMedia,
          deleteMembersStatisticsSubtitle: _statisticsSubtitle,
          // 2026-10-06 合集详情重设计：hero 进度 / 继续阅读 / 阅读状态筛选 /
          // 阅读时间排序 / 列表缩略图读这里；批量标记读完写 EpubBooks.completedAt。
          memberInfoOf: _collectionMemberInfo,
          memberInfoRefresh: _memberInfoRevision,
          // 窄屏元数据不够时成员墙降级成普通网格（与书架库墙同一判据）。
          memberHasRichMetadata: _collectionMemberRich,
          collectionSeriesFallback: () {
            for (final CollectionGroup<_ShelfBookSlot> g in _lastShelfGroups) {
              if (g.collection?.id == collection.id) {
                return _borrowedCollectionSeries(g);
              }
            }
            return null;
          },
          onSetMembersCompleted: _setCollectionMembersCompleted,
          collectionAiSettings: isAiModuleEnabled(appModel.moduleVisibility)
              ? appModel.prefsRepo
              : null,
          // 「获取各卷封面与横幅」：只传数据，按钮与结果面板在详情页 / 刮削模块里。
          artScrape: CollectionArtScrape(
            database: appModel.database,
            thumbnailsDirectory: appModel.thumbnailsDirectory,
            servicesEnabled: () =>
                appModel.moduleVisibility.isEnabled(ModuleId.services),
          ),
          // 「识别文字」：弹勾选面板，默认勾上全部未识别的卷（拍板 xermqKZnVP）。
          onRecognizeText: _collectionOcrAvailable
              ? () => _recognizeCollectionText(collection, pickVolumes: true)
              : null,
          // 「横幅…」：合集自己的横版背景（附加图组，用户选的上来源锁）。
          onPickBanner: () => pickCollectionBanner(
            context: context,
            db: appModel.database,
            collection: collection,
            onlineEnabled: _moduleVisibility.isEnabled(ModuleId.services),
            thumbnailsDirectory: appModel.thumbnailsDirectory,
          ),
          // 系列关联（一个关联计入每一卷）在系列卡的「追踪」区管理。
          trackingSection: isMediaTrackingEnabled(appModel.moduleVisibility)
              ? SeriesCardTrackingSection(
                  service: appModel.mediaTrackingService,
                  collectionId: collection.id,
                )
              : null,
        ),
      ),
    );
  }

  /// 合集详情页成员的展示信息（显示名 / 纯封面 / 进度 / 最后阅读 / 读完），与书架卡
  /// 同一份数据（可见书列表 + 进度 / 读完 / 最后阅读映射）。认不出的成员（远端占位、
  /// 视频 / 游戏）返回 null，详情页只显示卡片本身。
  CollectionMemberInfo? _collectionMemberInfo(
    String mediaType,
    String entryKey,
  ) {
    final Map<String, int> lastRead =
        ref.read(bookLastReadAtProvider).valueOrNull ?? const <String, int>{};
    final MediaKind? kind = MediaKind.tryParse(mediaType);
    if (kind == MediaKind.srt) {
      for (final SrtBook book in _visibleSrtBooks) {
        if (book.uid != entryKey) continue;
        final String bookKey = book.bookKey;
        final ({int position, int duration})? p = bookKey.isEmpty
            ? null
            : _epubProgressByBookKey[bookKey];
        return CollectionMemberInfo(
          title: _srtDisplayTitle(book),
          cover: _slotCover(_ShelfBookSlot(srt: book), _epubCoverUrisByBookKey),
          progress: p == null || p.duration <= 0
              ? null
              : (p.position / p.duration).clamp(0.0, 1.0),
          lastReadAt: bookKey.isEmpty
              ? null
              : lastReadAtForBookKey(lastRead, _epubUidByKey, bookKey),
          finished:
              _bookReadStatus(bookKey: bookKey, progress: p) ==
              ShelfReadStatus.finished,
        );
      }
    }
    if (kind == MediaKind.epub) {
      // v83：uid / bookKey 双判据匹配（与 [_buildCollectionMemberCard] 同口径）。
      for (final MediaItem item in _visibleEpubBooks) {
        final String? bookKey = _parseBookKey(item.mediaIdentifier);
        if (bookKey == null) continue;
        if (bookKey != entryKey && _epubUidByKey[bookKey] != entryKey) continue;
        return CollectionMemberInfo(
          title: mediaSource.getDisplayTitleFromMediaItem(item),
          cover: _slotCover(
            _ShelfBookSlot(epub: item),
            _epubCoverUrisByBookKey,
          ),
          progress: item.duration > 0
              ? (item.position / item.duration).clamp(0.0, 1.0)
              : null,
          lastReadAt: lastReadAtForBookKey(lastRead, _epubUidByKey, bookKey),
          finished:
              _bookReadStatus(
                bookKey: bookKey,
                progress: (position: item.position, duration: item.duration),
              ) ==
              ShelfReadStatus.finished,
        );
      }
    }
    // 远端占位成员（本地还没下载）：标题 / 进度取 host 清单。此前返回 null，详情页
    // 拿不到标题只能按成员行 entryKey（对端 bookKey）排卷号，卷序乱成 2、1、3
    // （反馈 ky0eLY4LHa），读过的远端卷也不算进度（反馈 vHa0VKme1R）。判据与
    // [_resolveCollectionMember] 同源：本地有就走上面，本地没有才认远端。
    final _ShelfBookSlot? slot = _resolveCollectionMember(mediaType, entryKey);
    final RemoteBookInfo? remote = slot?.remote;
    if (remote != null) {
      return remoteBookMemberInfo(
        remote,
        cover: _slotCover(slot!, _epubCoverUrisByBookKey),
      );
    }
    final RemoteAudiobookInfo? remoteSrt = slot?.remoteSrt;
    if (remoteSrt != null) {
      return remoteAudiobookMemberInfo(
        remoteSrt,
        cover: _slotCover(slot!, _epubCoverUrisByBookKey),
      );
    }
    return null;
  }

  /// 合集详情页多选「标记读完 / 未读」：epub 成员（uid → bookKey）与配对了书的字幕书
  /// 写 `EpubBooks.completedAt`（与卡菜单「标记为已读完」同一真值）；纯字幕书没有
  /// 读完载体，跳过。写完先同步刷内存读完集，详情页随即重建就能读到。
  Future<void> _setCollectionMembersCompleted(
    List<MediaCollectionItemRow> members,
    bool completed,
  ) async {
    final FushiDatabase db = appModel.database;
    List<String> keysOf(MediaKind kind) => <String>[
      for (final MediaCollectionItemRow m in members)
        if (MediaKind.tryParse(m.mediaType) == kind) m.entryKey,
    ];
    final Map<String, String> epubKeys = await db.resolveEpubBookKeysForMembers(
      keysOf(MediaKind.epub),
    );
    final Map<String, SrtBookRow> srtBooks = await db.getSrtBooksByUids(
      keysOf(MediaKind.srt),
    );
    final Set<String> bookKeys = <String>{};
    for (final MediaCollectionItemRow m in members) {
      switch (MediaKind.tryParse(m.mediaType)) {
        case MediaKind.epub:
          bookKeys.add(epubKeys[m.entryKey] ?? m.entryKey);
        case MediaKind.srt:
          final String bookKey = srtBooks[m.entryKey]?.bookKey ?? '';
          if (bookKey.isNotEmpty) bookKeys.add(bookKey);
        case MediaKind.video:
        case MediaKind.game:
        case null:
          break;
      }
    }
    await setBooksFinished(
      db: db,
      tracking: appModel.libraryFinishTracking,
      bookKeys: bookKeys,
      finished: completed,
    );
    // 读完集由 [completedEpubBookKeysProvider]（drift watch）驱动：写库后流自己
    // 推新值，build 里的 listen 同步 [_completedBookKeys] 并通知合集详情页重算。
  }

  /// 「删除合集」时连同成员本体一起删：按 (mediaType, entryKey) 分派到删书/删视频。
  /// 复用批量删除同一分派纪律（[_batchDeleteConfirm]）——epub 直接删；srt 先 findByUid
  /// 拿 bookKey 删本体再删 srt 行；video 逐个删并末尾一次 compact。删书同样逐本不回收、
  /// 末尾（finally）回收一次。
  /// [deleteLocalFiles] / [deleteStatistics] 与视频侧共用同一回调形状。书架合集不提供
  /// 「同时删除本地文件」（书的原件删除自有纪律，走 [ReaderFushiSource.deleteBook]），
  /// 故 [deleteLocalFiles] 恒 false；[deleteStatistics] 来自「同时删除统计数据」勾选，
  /// 书成员经 deleteBook 落地。混入的视频成员照旧只删 DB 行 + app 副本、保留原始
  /// 文件与统计——这里的勾选副标题只承诺删书的统计。
  Future<void> _deleteCollectionMembersMedia(
    List<MediaCollectionItemRow> members,
    bool deleteLocalFiles,
    bool deleteStatistics,
  ) async {
    bool anyVideo = false;
    bool anyBook = false;
    try {
      await _deleteCollectionMembersMediaLoop(
        members,
        deleteStatistics,
        onBookDeleted: () => anyBook = true,
        onVideoDeleted: () => anyVideo = true,
      );
    } finally {
      if (anyBook) {
        await ReaderFushiSource.compactAfterBookDeleteBestEffort(
          appModel.database,
        );
      }
      if (anyVideo) {
        await _videoRepo.compactAfterVideoDeleteBestEffort();
      }
    }
  }

  Future<void> _deleteCollectionMembersMediaLoop(
    List<MediaCollectionItemRow> members,
    bool deleteStatistics, {
    required void Function() onBookDeleted,
    required void Function() onVideoDeleted,
  }) async {
    final Map<String, String> bookKeys = await appModel.database
        .resolveEpubBookKeysForMembers(<String>[
          for (final MediaCollectionItemRow m in members)
            if (MediaKind.tryParse(m.mediaType) == MediaKind.epub) m.entryKey,
        ]);
    for (final MediaCollectionItemRow m in members) {
      switch (MediaKind.tryParse(m.mediaType)) {
        case MediaKind.epub:
          // v83：本地成员行 entryKey = uid，删本体前反查 bookKey；反查不上的是
          // 透传行（远端-only 书，本地无行可删）或残留 bookKey 旧值——沿用原值
          // 交给 deleteBook 按 bookKey 处理（本地无行时自然 no-op，不误删）。
          final String epubBookKey = bookKeys[m.entryKey] ?? m.entryKey;
          final DeleteBookResult result = await ReaderFushiSource.instance
              .deleteBook(
                db: appModel.database,
                bookKey: epubBookKey,
                thumbnailsDirectory: appModel.thumbnailsDirectory,
                deleteStatistics: deleteStatistics,
                compactDatabase: false,
              );
          if (result.deleted) onBookDeleted();
        case MediaKind.srt:
          final SrtBookRepository repo = SrtBookRepository(appModel.database);
          final SrtBook? book = await repo.findByUid(m.entryKey);
          if (book != null) {
            if (book.bookKey.isNotEmpty) {
              final DeleteBookResult result = await ReaderFushiSource.instance
                  .deleteBook(
                    db: appModel.database,
                    bookKey: book.bookKey,
                    thumbnailsDirectory: appModel.thumbnailsDirectory,
                    deleteStatistics: deleteStatistics,
                    compactDatabase: false,
                  );
              if (result.deleted) onBookDeleted();
            }
            // 纯字幕书（bookKey 空）刻意不删统计：它的 legacy 统计与墓碑只能按
            // title 定位，会连坐同名 EPUB 的统计（与书架单删 / 批删同一边界）。
            await repo.delete(m.entryKey);
          }
        case MediaKind.video:
          // 混合合集里若混入视频成员：删视频 DB 行 + app 拥有副本，保留原始视频文件。
          await _videoRepo.deleteVideoBookAndReclaimAssets(
            m.entryKey,
            compactDatabase: false,
            dismissFromSources: true,
          );
          onVideoDeleted();
        case MediaKind.game:
          // 游戏成员**刻意跳过**：game 维度只支持解散合集不删本体——游戏本体是
          // 用户安装目录（exe 及其资源），绝不能从合集删除路径连带删除；从库移除
          // 走游戏库页自己的「移除」。合集引用行随后由 deleteMediaCollection
          // cascade 清理，游戏回到游戏库散卡。
          break;
        case null:
          // 未知种类（对端未来新增 / '' 哨兵）：本页不认识 → 跳过，不误删。
          break;
      }
    }
  }

  /// 远端占位卡能否混排的**唯一**门控（书架主网格 `showRemote` 与合集详情页
  /// [_detailRemoteState] 共用）：「显示远端条目」开关开 + 同步模块启用 + 无标签
  /// 筛选 + 无阅读状态筛选。远端书没有本地标签，也没有本机的阅读进度与读完标记，
  /// 归进任何一档筛选都是猜。两处以前各抄一份，新加条件时漏掉一处就会出现「合集
  /// 行头数字与详情页对不上」。
  bool get _remotePlaceholdersAllowed =>
      ref.read(selectedTagIdsProvider).isEmpty &&
      _readStatusFilter == null &&
      appModel.prefsRepo.showRemoteEntries &&
      _moduleVisibility.isEnabled(ModuleId.sync);

  /// 远端占位卡在**合集详情页**的可见门控：目录拉取成功 + [_remotePlaceholdersAllowed]。
  /// 详情页的本地成员卡同样取自被筛选过的 [_visibleEpubBooks] / [_visibleSrtBooks]，
  /// 与主网格同门。
  _RemoteBookState? get _detailRemoteState {
    final _RemoteBookState? state = _lastRemoteState;
    if (state == null || state.failed) return null;
    return _remotePlaceholdersAllowed ? state : null;
  }

  /// 合集成员行 entryKey → 远端 EPUB 占位。成员行有两种键形态：透传行照抄对端
  /// bookKey（= [RemoteBookInfo.downloadId]，host 归属经
  /// `RemoteCollectionAdoptionService` 收养落行时写的就是它），本地曾有同名书的
  /// 成员行则是本机 uid——后者按远端书标题的本地等价键再比一次
  /// （`sanitizeTtuFilename` → uid 换算，与主网格的折叠归属注入同口径，见
  /// [buildBody]）。
  RemoteBookInfo? _remoteBookForEntry(String entryKey) {
    final _RemoteBookState? state = _detailRemoteState;
    if (state == null) return null;
    final MediaVisibility visibility = MediaVisibility.of(context);
    final _ShelfDeletes deletes = ref.read(_shelfDeletesProvider);
    for (final RemoteBookInfo book in state.books) {
      if (deletes.hidesBook(state, book) || visibility.hidesRemoteBook(book)) {
        continue;
      }
      if (book.downloadId == entryKey) return book;
      final String sanitized = sanitizeTtuFilename(book.title);
      if (sanitized == entryKey || _epubUidByKey[sanitized] == entryKey) {
        return book;
      }
    }
    return null;
  }

  /// 合集成员行 entryKey → 纯 SRT 远端有声书占位。键 =
  /// [RemoteAudiobookInfo.identity]，与本地 SRT 成员行的 uid 天然同域（见
  /// [buildBody] 混入注释），无需 epub 那样的标题回查。
  RemoteAudiobookInfo? _remoteSrtForEntry(String entryKey) {
    final _RemoteBookState? state = _detailRemoteState;
    if (state == null) return null;
    final MediaVisibility visibility = MediaVisibility.of(context);
    final _ShelfDeletes deletes = ref.read(_shelfDeletesProvider);
    for (final RemoteAudiobookInfo book in state.srtAudiobooks) {
      if (deletes.hidesSrt(state, book) ||
          visibility.hidesRemoteAudiobook(book)) {
        continue;
      }
      if (book.identity == entryKey) return book;
    }
    return null;
  }

  /// 系列详情页按成员行渲染卡片：epub → 经书架 provider 找 MediaItem；srt → 经 uid
  /// 找 SrtBook。本地找不到时回退到远端占位卡（[_remoteBookForEntry] /
  /// [_remoteSrtForEntry]），两处都没有（条目已删 / 远端离线 / 被筛选）才返回 null
  /// 让详情页跳过该成员。
  ///
  /// [onRemoveFromCollection]（详情页注入 `() => _removeMember(row)`）非空时把「移出合集」
  /// 接进该成员卡长按 / 右键对话框（键盘/手柄用户聚焦长按 A 走此对话框而非网格指针菜单，
  /// 不注入就没有移出项）。
  /// 合集成员行 → 本页能画出来的条目（详情页成员卡与「加入合集」弹窗计数同一
  /// 判据，BUG-3361）。null = 本页画不出来（孤儿行 / 被过滤 / 别的库页的条目）。
  _ShelfBookSlot? _resolveCollectionMember(String mediaType, String entryKey) {
    final MediaKind? kind = MediaKind.tryParse(mediaType);
    if (kind == MediaKind.srt) {
      for (final SrtBook book in _visibleSrtBooks) {
        if (book.uid == entryKey) return _ShelfBookSlot(srt: book);
      }
      // 远端占位成员：成员行**在库里**（host 归属由
      // `RemoteCollectionAdoptionService` 收养落行、云盘归属由合集同步落行），只是
      // 本地还没有这本书。书架主网格早就按 [_ShelfBookSlot.remoteSrt] 渲染带「☁ 未下载」副行
      // 的占位卡了，详情页此前却直接 return null 把它们静默丢掉——于是行头写着
      // 「14 项」、点进去只剩本地那两本（用户实报）。
      final RemoteAudiobookInfo? remoteSrt = _remoteSrtForEntry(entryKey);
      return remoteSrt == null ? null : _ShelfBookSlot(remoteSrt: remoteSrt);
    }
    if (kind == MediaKind.epub) {
      // v83：本地成员行 entryKey = uid；透传行（远端-only）仍是对端 bookKey。
      // uid / bookKey 双判据匹配可见书——两个值域形状不同（uid 是生成串），
      // 撞值概率忽略；下载落地、sync 尚未把 bookKey 行收敛成 uid 行的窗口期
      // 也因此不丢卡。
      for (final MediaItem item in _visibleEpubBooks) {
        final String? bookKey = _parseBookKey(item.mediaIdentifier);
        if (bookKey == null) continue;
        if (bookKey == entryKey || _epubUidByKey[bookKey] == entryKey) {
          return _ShelfBookSlot(epub: item);
        }
      }
      // 远端占位成员（同上 srt 分支的理由）：本地无此书 → 渲染远端占位卡而不是丢卡。
      final RemoteBookInfo? remote = _remoteBookForEntry(entryKey);
      return remote == null ? null : _ShelfBookSlot(remote: remote);
    }
    // 其它 mediaType（'video' / 'game' / 未来新增）：本页不认识 → null 由详情页
    // 跳过，不当成 epub 渲染。混合合集的 game 成员在游戏库页打开同一合集时渲染。
    return null;
  }

  bool _isCollectionMemberVisible(String mediaType, String entryKey) =>
      _resolveCollectionMember(mediaType, entryKey) != null;

  Widget? _buildCollectionMemberCard(
    String mediaType,
    String entryKey, {
    VoidCallback? onRemoveFromCollection,
  }) {
    // BUG-1009：详情页与书架是两条同时存活的路由（详情页 push 在书架之上），成员卡
    // 若复用书架同名 focusId，两个 FushiFocusTarget 撞号——焦点注册表按 id 覆盖，
    // 后注册者赢、pop 后书架卡失焦。详情页渲染路径统一加 route 前缀隔离命名空间。
    const String prefix = 'collection-detail-';
    final _ShelfBookSlot? slot = _resolveCollectionMember(mediaType, entryKey);
    if (slot == null) return null;
    final SrtBook? srt = slot.srt;
    if (srt != null) {
      return _buildSrtCard(
        srt,
        epubCoverUri: _epubCoverUrisByBookKey[srt.bookKey],
        removeFromCollection: onRemoveFromCollection,
        focusIdPrefix: prefix,
      );
    }
    final RemoteAudiobookInfo? remoteSrt = slot.remoteSrt;
    if (remoteSrt != null) {
      return _buildRemoteSrtCard(
        remoteSrt,
        selectable: false,
        focusIdPrefix: prefix,
      );
    }
    final MediaItem? epub = slot.epub;
    if (epub != null) {
      return _buildEpubBookCard(
        epub,
        removeFromCollection: onRemoveFromCollection,
        focusIdPrefix: prefix,
      );
    }
    return _buildRemoteBookCard(
      slot.remote!,
      selectable: false,
      focusIdPrefix: prefix,
    );
  }

  /// 合集详情页「打开成员」（点卡片 / 菜单「打开」）：卡片自身手势被 IgnorePointer
  /// 屏蔽（见 [MediaCollectionGridDetailPage]），故打开统一经此回调走与书架卡片
  /// onTap 相同的路径——epub 经 openMedia，srt 经 _openSrtBook。
  void _openCollectionMember(String mediaType, String entryKey) {
    final MediaKind? kind = MediaKind.tryParse(mediaType);
    if (kind == MediaKind.srt) {
      for (final SrtBook book in _visibleSrtBooks) {
        if (book.uid == entryKey) {
          unawaited(_openSrtBook(book));
          return;
        }
      }
      // 远端占位成员：与书架占位卡 onTap 同路径——点它就是下载入库（详情页的卡片
      // 手势被 IgnorePointer 屏蔽，打开动作统一经本回调，见
      // [MediaCollectionGridDetailPage]）。
      final RemoteAudiobookInfo? remoteSrt = _remoteSrtForEntry(entryKey);
      if (remoteSrt != null) {
        unawaited(_downloadRemoteSrtAudiobook(remoteSrt));
      }
      return;
    }
    if (kind == MediaKind.epub) {
      // v83：uid / bookKey 双判据匹配（与 [_buildCollectionMemberCard] 同口径）。
      for (final MediaItem item in _visibleEpubBooks) {
        final String? bookKey = _parseBookKey(item.mediaIdentifier);
        if (bookKey == null) continue;
        if (bookKey == entryKey || _epubUidByKey[bookKey] == entryKey) {
          final MediaSource source = item.getMediaSource(appModel: appModel);
          unawaited(
            appModel.openMedia(ref: ref, mediaSource: source, item: item),
          );
          return;
        }
      }
      // 远端占位成员：同上，点击 = 下载入库。
      final RemoteBookInfo? remote = _remoteBookForEntry(entryKey);
      if (remote != null) {
        unawaited(_downloadRemoteBook(remote));
      }
    }
  }

  /// 弹删除确认框，返回用户的 [DeleteDecision]（scope：[DeleteScope.syncEverywhere]
  /// = 同步删除到其他设备 / [DeleteScope.keepLocalOnly] = 仅本机；deleteLocalFiles：
  /// 是否连原始音频文件一起删，仅 [localFilesSubtitle] 非 null 时可勾）；取消或已 unmount 返回
  /// null。
  Future<DeleteDecision?> _confirmMediaDelete({
    required String title,
    required String message,
    DeletionDisclosure? disclosure,
    String? localFilesSubtitle,
    String? statisticsSubtitle,
    String? keepDownloadsSubtitle,
  }) async {
    // TODO-2470 死角②：本机没有任何删除传播通道时不摆那个兑现不了的勾选框。
    // 纯本地零网络判据，在弹窗弹出前解析完（弹窗自身不做 IO）。
    final bool canSyncEverywhere = await hasDeletionPropagationChannel(
      SyncRepository(appModel.database),
    );
    final DeletePromptPreferenceStore preferenceStore =
        DeletePromptPreferenceStore(appModel.database);
    final DeletePromptRememberedChoices? rememberedChoices =
        await preferenceStore.load();
    if (!mounted) return null;
    final DeleteDecision? decision = await showAppDialog<DeleteDecision>(
      context: context,
      builder: (ctx) => ReaderHistoryDeleteDialog(
        title: title,
        message: message,
        disclosure: disclosure,
        showSyncScope: canSyncEverywhere,
        localFilesSubtitle: localFilesSubtitle,
        statisticsSubtitle: statisticsSubtitle,
        keepDownloadsSubtitle: keepDownloadsSubtitle,
        rememberedChoices: rememberedChoices,
        onPersistChoices: preferenceStore.write,
        onConfirm: (DeleteDecision d) => Navigator.pop(ctx, d),
      ),
    );
    if (!mounted) return null;
    return decision;
  }

  @override
  Widget buildPlaceholder() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 在库页导航壳里：空态引导去「导入」视图（快速导入 + 常驻来源都在那），教会
    // 用户唯一入库位置；独立使用（无壳）时回退为直接开导入对话框。
    final MediaLibraryShellScope? shell = MediaLibraryShellScope.maybeOf(
      context,
    );

    final Widget button = shell != null
        ? FushiFilledButton.icon(
            icon: const FushiIcon(Icons.library_add_outlined, size: 18),
            label: Text(t.library_empty_go_import),
            onPressed: () => shell.select(MediaLibraryViewKind.sources),
          )
        : FushiFilledButton.icon(
            icon: const FushiIcon(Icons.library_add_outlined, size: 18),
            label: Text(_mangaOnly ? t.manga_import_action : t.srt_import),
            onPressed: () async {
              // 空态兜底与页头兜底指向同一个对话框：漫画库开漫画框，书架开书籍框。
              final bool? imported = await showAppDialog<bool>(
                context: context,
                builder: (_) => _mangaOnly
                    ? MangaImportDialog(db: appModel.database)
                    : BookImportDialog(
                        prefs: appModel.prefsRepo,
                        repo: SrtBookRepository(appModel.database),
                        audiobookRepo: AudiobookRepository(appModel.database),
                        db: appModel.database,
                      ),
              );
              if (imported == true) {
                ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
                ref.invalidate(srtBooksProvider);
              }
            },
          );
    // Apple：ContentUnavailableView 式——大图标 + 标题 + 说明（可直接拖放）+
    // 主按钮同一块居中（方案 A 第 24 项）；M3E 版面不变。
    return FushiSkinSwitch(
      apple: (_) => FushiPlaceholderMessage(
        icon: mediaSource.icon,
        message: t.reader_no_books_added,
        detail: t.book_import_drop_hint,
        action: button,
      ),
      material: (_) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FushiPlaceholderMessage(
              icon: mediaSource.icon,
              message: t.reader_no_books_added,
            ),
            SizedBox(height: tokens.spacing.gap + tokens.spacing.gap / 2),
            button,
          ],
        ),
      ),
    );
  }

  @override
  Widget buildMediaItemContent(MediaItem item) {
    final String? bookKey = _parseBookKey(item.mediaIdentifier);
    // Audiobook info is keyed by the book's bookKey (the Audiobooks table key),
    // NOT the MediaItem.uniqueKey (which is the source-prefixed identifier).
    final info = _getAudiobookInfo(bookKey ?? '');
    final bool hasAudiobook = info.hasAudiobook;
    final HealthKind healthKind = info.healthKind;

    final bool completed =
        bookKey != null && _completedBookKeys.contains(bookKey);

    return _bookCardLayout(
      title: mediaSource.getDisplayTitleFromMediaItem(item),
      cover: FadeInImage(
        imageErrorBuilder: (_, __, ___) =>
            _coverPlaceholderIcon(Icons.menu_book_outlined),
        placeholder: MemoryImage(kTransparentImage),
        image: mediaSource.getDisplayThumbnailFromMediaItem(
          appModel: appModel,
          item: item,
        ),
        fit: _bookCardCoverFit,
      ),
      // 普通书 / 漫画副行只写阅读状态（不标类型）；有声书写「🎧 有声书 · 46%」，
      // 对齐失败 / 部分对齐换语气色与原因（原封面右上角的耳机角标）。
      meta: _localBookMeta(
        fraction: _itemReadFraction(item, completed: completed),
        completed: completed,
        audiobook: hasAudiobook,
        health: healthKind,
        updateAvailable:
            hasAudiobook &&
            bookKey != null &&
            _remoteAudiobookHasUpdate(
              remoteAudiobookRevisionKeyForBook(bookKey),
            ),
        audiobookDownloadFailed:
            bookKey != null && _failedLandedBookKeys.contains(bookKey),
        condition: _bookSourceCondition(bookKey),
      ),
      tags: bookKey == null ? const <BookTagRow>[] : _bookTags(bookKey),
      // 这本书的下载任务还没跑完（导入收尾 / 有声书包）→ 本地卡接着画任务进度。
      loadingOverlay: _landedDownloadOverlay(bookKey),
      // 色块卡的署名行（设计稿 `.bk .vol`）：导入时从书里读出的作者。
      byline: item.author,
      // 刮削过的书点卡先进详情页（[_activateEpubCard]），首块不画「继续」按钮外观。
      continuesOnTap:
          _isMangaItem(item) || _itemScrapeKeyForEpub(bookKey) == null,
      // 有单本刮削资料 / 横版背景图：色块换系列色块（2026-11-16 所有者）。
      series: _itemSeriesMetaFor(_itemScrapeKeyForEpub(bookKey)),
    );
  }

  @override
  Widget buildMediaItem(MediaItem item) =>
      _buildEpubBookCard(item, selectable: true);

  /// EPUB 书卡渲染。[selectable]（默认经 [buildMediaItem] 传 true）= 多选态可单独勾选；
  /// 块2：合集行成员卡传 false（selectionKey 置空 → 不画勾、不可单独勾）。
  /// [removeFromCollection] 非空（合集详情页成员卡）时给长按 / 右键对话框补一条
  /// 「移出合集」动作，让键盘/手柄用户（聚焦长按 A 弹此对话框，不经网格指针菜单）也能移出。
  /// [focusIdPrefix]：详情页渲染路径传 'collection-detail-' 隔离焦点 id 命名空间
  /// （BUG-1009，见 [_buildCollectionMemberCard]）；书架路径恒空串（id 不变）。
  Widget _buildEpubBookCard(
    MediaItem item, {
    bool selectable = true,
    VoidCallback? removeFromCollection,
    String focusIdPrefix = '',
  }) {
    final String? bookKey = _parseBookKey(item.mediaIdentifier);
    final Widget card = _bookCardShell(
      slotAspectRatio: kShelfBookCardAspectRatio,
      nsfw: bookKey == null ? null : MediaNsfwTarget.book(bookKey),
      cardKey: ValueKey<String>('book_entry_${item.mediaIdentifier}'),
      focusId: FushiFocusId(
        '${focusIdPrefix}reader-shelf-book-${item.mediaIdentifier}',
      ),
      selectionKey: selectable ? item.mediaIdentifier : null,
      dragBookId: bookKey,
      onTagDropped: bookKey == null
          ? null
          : (tag) => _addTagToBook(bookKey, tag),
      // 拖卡进合集：EPUB / PDF / 漫画同为 EpubBooks 行，合集身份统一是
      // (epub, uid)（v83；bookKey 经 [_epubUidByKey] 换算，卡片渲染时映射已随
      // [_loadShelfMaps] 就绪）——漫画书架复用本卡，故一处接线两个书架都生效。
      dragMediaRef: bookKey == null
          ? null
          : MediaRef(
              kind: MediaKind.epub,
              entryKey: _epubUidByKey[bookKey] ?? bookKey,
            ),
      dragLabel: displayTitleForBook(item: item, rawTitle: item.title),
      onTap: () => _activateEpubCard(item),
      onLongPress: () => _companionPressed(
        FushiFocusId(
          '${focusIdPrefix}reader-shelf-book-${item.mediaIdentifier}',
        ),
        () =>
            _showEpubItemMenu(item, removeFromCollection: removeFromCollection),
      ),
      child: buildMediaItemContent(item),
    );
    // 仅 EPUB 书卡作为字幕/音频拖放目标；SRT 卡/视频卡不在 books 表面范围内。
    if (bookKey == null) return card;
    return CardDropZone<String>(meta: bookKey, child: card);
  }

  /// 点 / Enter / 手柄 A 激活书架上的 EPUB / PDF / 漫画卡（2026-11-16 所有者「有
  /// 元数据的都要有详情页，小说也是」）：刮削过的单本书（[_itemScrapeKeyForEpub]
  /// 非 null）先进元数据详情页（主按钮再开书）；没刮削的书照旧直接开书；漫画一律
  /// 先进作品页（作品页自己显示刮削资料）。「继续阅读」行 / 伴屏「继续」仍直接开书
  /// （[_openEpubCard]）。
  Future<void> _activateEpubCard(MediaItem item) async {
    if (!_isMangaItem(item) &&
        _itemScrapeKeyForEpub(_parseBookKey(item.mediaIdentifier)) != null) {
      await _pushEpubDetail(item);
      return;
    }
    await _openEpubCard(item);
  }

  /// Activating an EPUB / PDF / manga card's reader path (the detail page's
  /// primary button, the companion's Continue; manga opens its series page).
  Future<void> _openEpubCard(MediaItem item) async {
    final String? bookKey = _parseBookKey(item.mediaIdentifier);
    // 漫画先进作品页，不直接开书。
    //
    // 作品页**刻意不走 `openMedia`**：那条路是「媒体会话」语义——沉浸模式、
    // wakelock、audio handler、_currentMediaSource 全在里面开。作品页是个可
    // 浏览的库页面（章节列表、已读标记、刷新），当媒体会话打开会让它顶着
    // 隐藏的系统 UI、亮着屏。真正的会话由作品页内部再 `openMedia` 开阅读器
    // 时启动，语义与 v88 前逐字相同。
    if (_isMangaItem(item) && bookKey != null) {
      await Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          zoomFromCard: true,
          builder: (BuildContext context) =>
              MangaSeriesPage(target: _mangaSeriesTarget(bookKey, item)),
        ),
      );
      return;
    }
    final MediaSource source = item.getMediaSource(appModel: appModel);
    await appModel.openMedia(ref: ref, mediaSource: source, item: item);
  }

  /// EPUB / 漫画 / PDF 书卡的长按 / 右键菜单（书架卡与合集详情页成员卡**同一个**
  /// 入口，BUG-2969）。[removeFromCollection] 非空 = 合集详情页语境：隐藏「加入
  /// 合集」（同一条目在详情页语境下再加合集没有意义），只补「移出合集」。
  ///
  /// [fromDetailPage] = 从漫画作品页的「管理本卷」打开（作品页已在栈上）：隐藏
  /// 「打开作品页」，否则会在作品页上再叠一层同一个作品页。
  Future<void> _showEpubItemMenu(
    MediaItem item, {
    VoidCallback? removeFromCollection,
    bool fromDetailPage = false,
  }) async {
    // 右键锚点只在同步派发期间可读：先取下来，下面 await 查页数后仍弹在卡片上。
    final Offset? anchor = activeContextMenuAnchor;
    final RenderRepaintBoundary? source = activeContextMenuSource;
    final String? pages = await _itemPageProgress(item);
    if (!mounted) return;
    final double fraction = _menuReadFraction(item);
    await showMediaItemActions(
      context: context,
      anchor: anchor,
      source: source,
      builder: (_) => MediaItemDialogPage(
        item: item,
        isHistory: isHistory,
        nsfw: switch (_parseBookKey(item.mediaIdentifier)) {
          final String bookKey => MediaNsfwTarget.book(bookKey),
          null => null,
        },
        // 右键菜单不放「继续阅读」：旁边那张卡点一下就是它（#3803 用户拍板）；盖住
        // 卡片的面板与抽屉照稿放。作品页上已经有自己的阅读按钮。
        showLaunchAction: !fromDetailPage,
        launchInMenu: false,
        launchLabel: _menuReadLabel(fraction),
        onLaunch: () => unawaited(_openShelfItem(item)),
        progressLabel: _menuProgressLabel(fraction),
        progress: fraction > 0 ? fraction : null,
        progressDetail: pages,
        // 合集语境的「移出合集」由登记表排在整理段最前（[BookMenuAction]）。
        extraActions: (MediaItem it) => _epubExtraActions(
          it,
          removeFromCollection: removeFromCollection,
          fromDetailPage: fromDetailPage,
        ),
      ),
    );
    if (isHistory && mounted) {
      setState(() {});
    }
  }

  /// 直接进阅读器继续读（首页「继续阅读」卡与条目菜单的主动作同一条路）。
  Future<void> _openShelfItem(MediaItem item) => appModel.openMedia(
    ref: ref,
    mediaSource: item.getMediaSource(appModel: appModel),
    item: item,
  );

  /// 条目菜单里的阅读比例，与书卡进度条同一份 [_itemReadFraction]。
  double _menuReadFraction(MediaItem item) {
    final String? bookKey = _parseBookKey(item.mediaIdentifier);
    return _itemReadFraction(
      item,
      completed: bookKey != null && _completedBookKeys.contains(bookKey),
    );
  }

  /// 条目菜单的进度文字：读到 N%；没读过 / 读完了写状态。
  String _menuProgressLabel(double fraction) =>
      switch (shelfReadPercent(fraction)) {
        final int percent => t.online_work_read_percent(n: percent),
        null => _readProgressLabel(fraction),
      };

  String _menuReadLabel(double fraction) =>
      fraction > 0 && fraction < 1 ? t.book_continue_reading : t.dialog_read;

  /// 「第 N / M 页」，只给进度单位真的是页的书：本地漫画与 PDF。在线漫画的
  /// 比例按章算，小说没有固定页数，都返回 null。
  Future<String?> _itemPageProgress(MediaItem item) async {
    if (item.position <= 0) return null;
    final bool manga = _isMangaItem(item);
    if (!manga && item.mediaSourceIdentifier != ReaderPdfSource.kUniqueKey) {
      return null;
    }
    if (manga) {
      final String? bookKey = _parseBookKey(item.mediaIdentifier);
      if (bookKey == null || await _isOnlineManga(bookKey)) return null;
    }
    return t.book_detail_progress_page(
      page: item.position,
      total: item.duration,
    );
  }

  /// 漫画作品页的目标。作品页「管理本卷」开的就是本页的 [_showEpubItemMenu]——
  /// 同一份动作、同一套刷新纪律。本页已销毁（作品页还开着时切走了书架）就什么都
  /// 不做，作品页照常收尾。
  ShelfMangaSeriesTarget _mangaSeriesTarget(String bookKey, MediaItem item) =>
      ShelfMangaSeriesTarget(
        bookKey,
        item: item,
        showShelfMenu: () async {
          if (!mounted) return;
          await _showEpubItemMenu(
            _shelfCardFor(bookKey: bookKey)?.item ?? item,
            fromDetailPage: true,
          );
        },
        siblingTarget: (String key) {
          final _DetailCard? card = mounted
              ? _shelfCardFor(bookKey: key)
              : null;
          return card == null ? null : _mangaSeriesTarget(key, card.item);
        },
        // 刮削要打第三方 API，属「在线服务」模块（与书卡菜单 / 书详情页同一道门）。
        scrape: _moduleVisibility.isEnabled(ModuleId.services)
            ? () async {
                if (!mounted) return;
                await _scrapeBookItem(item);
              }
            : null,
      );

  /// 合集详情页成员的右键 / 长按菜单（BUG-2969）：按 (mediaType, entryKey) 找到与
  /// 书架同一张卡，打开**同一个**菜单（[_showEpubItemMenu] / [_showSrtBookDialog] /
  /// 远端占位的 [_showRemoteBookDialog] / [_showRemoteSrtDialog]），只多一条「移出
  /// 合集」。此前详情页自绘「打开 / 移出」两项菜单，合集内既选不了标签、也和外面
  /// 对不上。成员解析与 [_buildCollectionMemberCard] 同口径（uid / bookKey 双判据）。
  Future<void> _showCollectionMemberMenu(
    String mediaType,
    String entryKey, {
    required VoidCallback onRemoveFromCollection,
  }) async {
    final MediaKind? kind = MediaKind.tryParse(mediaType);
    if (kind == MediaKind.srt) {
      for (final SrtBook book in _visibleSrtBooks) {
        if (book.uid == entryKey) {
          return _showSrtBookDialog(
            book,
            removeFromCollection: onRemoveFromCollection,
          );
        }
      }
      final RemoteAudiobookInfo? remoteSrt = _remoteSrtForEntry(entryKey);
      if (remoteSrt != null) {
        _showRemoteSrtDialog(
          remoteSrt,
          removeFromCollection: onRemoveFromCollection,
        );
      }
      return;
    }
    if (kind == MediaKind.epub) {
      for (final MediaItem item in _visibleEpubBooks) {
        final String? bookKey = _parseBookKey(item.mediaIdentifier);
        if (bookKey == null) continue;
        if (bookKey == entryKey || _epubUidByKey[bookKey] == entryKey) {
          return _showEpubItemMenu(
            item,
            removeFromCollection: onRemoveFromCollection,
          );
        }
      }
      final RemoteBookInfo? remote = _remoteBookForEntry(entryKey);
      if (remote != null) {
        _showRemoteBookDialog(
          remote,
          removeFromCollection: onRemoveFromCollection,
        );
      }
    }
  }

  @override
  List<DialogAction> extraActions(MediaItem item) {
    return _epubExtraActions(item);
  }

  /// 本地 [bookKey] 这本书在对端的「只缺有声书」候选（BUG-2505）：最近一次远端清单
  /// 里对端有配套有声书、本端只有书没有有声书时非 null。远端清单没拉到 / 非互联 /
  /// 本端已有有声书都是 null → 菜单不露这一项。
  ///
  /// 与远端卡同一道门（[_shouldLoadRemoteBooks]）：`_lastRemoteState` 只在成功快照时
  /// 被替换、关掉「显示远端条目」/ 同步模块后不会清空，若只看它，远端卡已经消失、
  /// 本地书卡菜单还露着「从互联对端下载有声书」，点下去只能弹「不可用」。
  RemoteBookInfo? _remoteAudiobookOnlyFor(String bookKey) =>
      _shouldLoadRemoteBooks ? _lastRemoteState?.audiobookOnly[bookKey] : null;

  /// 本地 [bookKey] 这本书在对端的「重新拉取有声书 / 字幕」候选：本端已有书和有声书、
  /// 对端也有配套有声书时非 null。门与 [_remoteAudiobookOnlyFor] 相同。
  RemoteBookInfo? _remoteAudiobookRefetchFor(String bookKey) =>
      _shouldLoadRemoteBooks
      ? _lastRemoteState?.audiobookRefetch[bookKey]
      : null;

  /// EPUB / 漫画 / PDF 书卡的长按菜单动作：与顶替书卡的有声书卡同一份登记表
  /// （[BookMenuAction]，构建点 `_bookMenuActions`，BUG-5827）。
  /// [removeFromCollection] 非空 = 合集详情页成员卡语境：补「移出合集」、藏「加入合集」。
  List<DialogAction> _epubExtraActions(
    MediaItem item, {
    VoidCallback? removeFromCollection,
    bool fromDetailPage = false,
  }) {
    final String? bookKey = _parseBookKey(item.mediaIdentifier);
    if (bookKey == null) return const <DialogAction>[];
    return _bookMenuActions(
      _BookMenuTarget.bookCard(
        item: item,
        bookKey: bookKey,
        menuContext: context,
        removeFromCollection: removeFromCollection,
        fromDetailPage: fromDetailPage,
      ),
    );
  }

  /// 书卡菜单直达「重命名」（EPUB / 漫画 / PDF / SRT 有声书共用——身份换算全在
  /// [MediaSource] 里，这一层只认 [MediaItem]）。
  ///
  /// 与上面「在线刮削封面」同一形状的入口下沉：改名的**能力**一直都在，但只长在
  /// 「编辑信息」弹窗的标题字段里，用户得先想到那是个改名入口再点进两层；视频卡和
  /// 游戏卡的菜单第一项就是「重命名」。书卡此前缺这一档，纯属三库页不对称。
  ///
  /// 落点是**显示名覆盖偏好**（`override_title://`），绝不写 `epub_books.title`：
  /// 那一列派生出主键 `bookKey`，改列等于换身份、十来张子表连坐重键（理由见
  /// `override_title_key.dart` 的文件头）。清空改名仍然只在「编辑信息」里做——本
  /// 弹窗按共享原语的约定拒绝空名，避免「确认键点不动」被误读成改名失败。
  ///
  /// [dialogContext] 是**要关掉的那个菜单**的 context：EPUB 卡菜单由页面 context
  /// 承载，SRT 卡菜单自带一个 dialogContext，两者不能混用（拿页面 context 去 pop
  /// SRT 菜单会连页面一起弹掉）。
  Future<void> _renameBook(BuildContext dialogContext, MediaItem item) async {
    Navigator.pop(dialogContext);
    final MediaSource mediaSource = item.getMediaSource(appModel: appModel);
    // 初值取**当前显示名**（override ?? 原名）而不是原始 title：否则改过一次名的
    // 书再次打开改名框会闪回原名，用户以为改名丢了。统一走显示名门面。
    final String current = displayTitleForBook(
      item: item,
      rawTitle: item.title,
    );
    final String? name = await showNameInputDialog(
      context: context,
      title: t.book_rename,
      labelText: t.book_rename_label,
      initialName: current,
      leadingIcon: Icons.drive_file_rename_outline,
    );
    if (!mounted || name == null || name == current) return;
    await mediaSource.setOverrideTitleFromMediaItem(item: item, title: name);
    if (!mounted) return;
    // BUG-1018 同款刷新纪律：书架的响应式源按 key 集合去重，纯覆盖层写入不会
    // 自动重发，只 refreshTab 会拿旧的缓存 MediaItem 重绘、看着像"没保存"。
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(srtBooksProvider);
    _rebuild(() {});
  }

  PendingIdentityMediaKind get _pendingIdentityKind => _mangaOnly
      ? PendingIdentityMediaKind.manga
      : PendingIdentityMediaKind.book;

  PendingIdentitySource _pendingIdentitySource() =>
      curatorPendingIdentitySourceOf(
        db: appModel.database,
        prefs: appModel.prefsRepo,
        domain: CuratorPendingIdentityDomain.books,
      );

  /// 提醒条「去确认」：本书架媒体的待确认清单（BUG-5283）。手动搜索 = 书卡同一个
  /// 「在线刮削」弹窗；让 AI 重试 = 库管家对这一条重跑书刮削阶段。
  Future<void> _openPendingIdentity() => showPendingIdentityDialog(
    context: context,
    kind: _pendingIdentityKind,
    source: _pendingIdentitySource(),
    actions: PendingIdentityActions(
      identifyManually: (BuildContext _, PendingIdentityEntry e) =>
          _identifyPendingBook(e),
      retryWithAi: isAiModuleEnabled(appModel.moduleVisibility)
          ? (BuildContext dialogContext, PendingIdentityEntry e) =>
                retryPendingIdentityWithAi(
                  entry: e,
                  prefs: appModel.prefsRepo,
                  aiModuleEnabled: true,
                  ensureConsent: () => ensureLibraryOrganizeConsent(
                    dialogContext,
                    appModel.prefsRepo,
                  ),
                )
          : null,
    ),
  );

  /// 待确认条目的「手动搜索」：开书卡同一个刮削弹窗。系列单元一次处理一卷（第一本
  /// 还缺资料的）；写回后清单重读，还缺资料的卷仍留在这一条里。
  Future<String?> _identifyPendingBook(PendingIdentityEntry entry) async {
    if (entry.memberKeys.isEmpty) return t.identity_pending_item_missing;
    final String bookKey = entry.memberKeys.first;
    final List<MediaItem> books = await ref.read(
      fushiBooksProvider(JapaneseLanguage.instance).future,
    );
    MediaItem? item;
    for (final MediaItem candidate in books) {
      if (_parseBookKey(candidate.mediaIdentifier) == bookKey) {
        item = candidate;
        break;
      }
    }
    if (item == null) return t.identity_pending_item_missing;
    if (!mounted) return null;
    await _scrapeBookItem(item);
    _pendingIdentityRefresh.ping();
    return null;
  }

  /// 「在线刮削封面」流程本体（书卡菜单与详情页的「刮削资料 / 重新刮削」共用）：
  /// 选条目 → 门面写封面 + 资料 + 背景 → 刷新书架映射。不碰导航栈。
  Future<void> _scrapeBookItem(MediaItem item) async {
    final BookCoverScrapeSelection? scraped =
        await showBookCoverScrapeDialogForItem(
          context: context,
          db: appModel.database,
          item: item,
          initialQuery: displayTitleForBook(item: item, rawTitle: item.title),
          rakuten: appModel.bookScrapeRakutenCredentials,
        );
    if (scraped == null || !mounted) return;
    // 写回经门面（与 `fushi_cli book scrape-apply` 同一个方法）：封面 + 条目资料
    // （简介 / 评分 / 标签 / 源给的横版背景，单本书的系列色块读它）。
    await BookMetadataScrapeFacade().applyToBook(
      appModel: appModel,
      item: item,
      cover: scraped.cover,
      details: scraped.candidate,
    );
    if (!mounted) return;
    _shelfMapsFuture = _loadShelfMaps();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(srtBooksProvider);
    _rebuild(() {});
  }

  /// 书卡封面的图片源；没有封面（[MediaSource] 回落的透明占位图）为 null。
  ImageProvider? _bookDetailCover(MediaItem item) {
    final ImageProvider provider = mediaSource.getDisplayThumbnailFromMediaItem(
      appModel: appModel,
      item: item,
    );
    if (provider is MemoryImage &&
        identical(provider.bytes, kTransparentImage)) {
      return null;
    }
    return provider;
  }

  /// EPUB / 漫画 / PDF 单本的元数据详情页（书卡菜单「详情」）。主按钮 = 点书卡
  /// （[_openEpubCard]，漫画先进作品页）；刮削 = 书卡菜单同一个流程。
  Future<void> _openEpubDetail(MediaItem item) async {
    Navigator.pop(context);
    await _pushEpubDetail(item);
  }

  /// 推 EPUB / 漫画 / PDF 单本的详情页（书卡菜单「详情」与点刮削过的书卡共用）。
  Future<void> _pushEpubDetail(MediaItem item) =>
      _pushBookDetail((item: item, srt: null, book: item));

  /// 字幕书 / 有声书单本的详情页（SRT 卡菜单「详情」）。
  Future<void> _openSrtDetail(BuildContext dialogContext, SrtBook book) async {
    Navigator.pop(dialogContext);
    await _pushSrtDetail(book);
  }

  /// 推字幕书 / 有声书单本的详情页（SRT 卡菜单「详情」与点刮削过的 SRT 卡共用）。
  Future<void> _pushSrtDetail(SrtBook book) => _pushBookDetail(
    _shelfCardFor(bookKey: book.bookKey, srtUid: book.uid) ??
        (item: _srtBookMediaItem(book), srt: book, book: null),
  );

  /// 这本书此刻由书架上哪张卡代表：有配对有声书就是有声书卡（它顶替原书卡，
  /// [ReaderFushiSource.audiobookShadowedBookKeys]），否则是书卡；[srtUid] 点名的字幕书
  /// 还在就是它自己。导入 / 移除有声书会换卡，所以不存、每次现判。
  ///
  /// 数据源是**没筛过**的全量书单，不是 [_visibleEpubBooks] / [_visibleSrtBooks]：搜索词、
  /// 标签、阅读状态只裁网格，不该让已经打开的详情页（或同系列的另一卷）找不到书。
  _DetailCard? _shelfCardFor({required String bookKey, String? srtUid}) {
    final List<SrtBook> srtBooks = _mangaOnly
        ? const <SrtBook>[]
        : ref.read(srtBooksProvider).valueOrNull ?? const <SrtBook>[];
    final SrtBook? own = srtUid == null
        ? null
        : srtBooks.where((SrtBook b) => b.uid == srtUid).firstOrNull;
    final String key = own?.bookKey ?? bookKey;
    MediaItem? book;
    SrtBook? paired;
    if (key.isNotEmpty) {
      final List<MediaItem>? books = ref
          .read(fushiBooksProvider(JapaneseLanguage.instance))
          .valueOrNull;
      book = books
          ?.where((MediaItem it) => _parseBookKey(it.mediaIdentifier) == key)
          .firstOrNull;
      final List<SrtBook> pairs = srtBooks
          .where((SrtBook b) => b.bookKey == key)
          .toList();
      final String? source = book?.mediaSourceIdentifier;
      final Set<String> shadowed = ReaderFushiSource.audiobookShadowedBookKeys(
        pairs,
        formatOf: (_) => source == null
            ? null
            : ReaderFushiSource.formatForMediaSourceKey(source),
      );
      if (shadowed.contains(key)) paired = pairs.first;
    }
    final SrtBook? srt = own ?? paired;
    if (srt != null) {
      return (item: _srtBookMediaItem(srt), srt: srt, book: book);
    }
    return book == null ? null : (item: book, srt: null, book: book);
  }

  /// 详情页的刮削资料与横幅挂在哪个条目上：字幕书先认自己的 `(srt, uid)`，没有资料再
  /// 退到配对 EPUB（与书架色块 [_itemScrapeKeyForSrt] 同口径）。读资料与写横幅共用
  /// 这一个判据，否则横幅写到自己身上会把配对书的资料挡掉。
  Future<ItemScrapeKey?> _detailScrapeKey(
    FushiDatabase db,
    _DetailCard card,
  ) async {
    final SrtBook? srt = card.srt;
    if (srt == null) return itemScrapeKeyForBook(db, card.item);
    final ItemScrapeKey own = ItemScrapeKey(MediaKind.srt, srt.uid);
    if (srt.bookKey.isEmpty ||
        !(await ItemScrapeDetail.load(db, own)).isEmpty) {
      return own;
    }
    final String? uid = await db.resolveEpubBookUid(srt.bookKey);
    return uid == null || uid.isEmpty
        ? own
        : ItemScrapeKey(MediaKind.epub, uid);
  }

  /// 推单本详情页。[opened] 只定这本书的身份与首帧；之后页面上的每一项（书名、进度、
  /// 动作、打开方式）都从 [_shelfCardFor] 现取。
  Future<void> _pushBookDetail(_DetailCard opened) async {
    final String bookKey =
        opened.srt?.bookKey ?? _parseBookKey(opened.item.mediaIdentifier) ?? '';
    final String? srtUid = opened.srt?.uid;
    // 找不到只有两种：书刚被删（[BookDetailPage.exists] 随后让页面退出），或本页已经
    // 销毁、读不了书单。两种都停在最后一次取到的那张卡。
    _DetailCard last = opened;
    _DetailCard card() => last = mounted
        ? _shelfCardFor(bookKey: bookKey, srtUid: srtUid) ?? last
        : last;
    BookDetailSnapshot snapshot() {
      final _DetailCard c = card();
      final bool completed =
          bookKey.isNotEmpty && _completedBookKeys.contains(bookKey);
      return BookDetailSnapshot.fromShelf(
        title: mediaSource.getDisplayTitleFromMediaItem(c.item),
        // 有声书卡不带作者（真值在配对书上）。
        author: c.item.author ?? c.book?.author,
        cover: _bookDetailCover(c.item),
        position: c.item.position,
        duration: c.item.duration,
        markedRead: completed,
      );
    }

    final FushiDatabase db = appModel.database;
    // 菜单里的动作先看本页还在不在：详情页开着时书架可能已经被切走。
    VoidCallback? guarded(VoidCallback? run) => run == null
        ? null
        : () {
            if (mounted) run();
          };
    // 刮削要打第三方 API，属「在线服务」模块（与书卡菜单同一道门）。
    final bool canScrape = _moduleVisibility.isEnabled(ModuleId.services);
    await Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (BuildContext context) => BookDetailPage(
          snapshot: snapshot,
          loadDetail: () async {
            final ItemScrapeKey? key = await _detailScrapeKey(db, card());
            return key == null
                ? ItemScrapeDetail.empty
                : ItemScrapeDetail.load(db, key);
          },
          changes: _bookDetailChanges,
          shelfChanges: _memberInfoRevision,
          onOpen: () {
            final _DetailCard c = card();
            return switch (c.srt) {
              final SrtBook srt => _openSrtBook(srt),
              null => _openEpubCard(c.item),
            };
          },
          loadExtras: () => loadBookDetailExtras(
            db,
            bookKey: bookKey,
            title: snapshot().title,
            statKeys: <String>{?srtUid, ?card().srt?.uid},
          ),
          exists: () async =>
              (bookKey.isNotEmpty && await db.getEpubBook(bookKey) != null) ||
              (srtUid != null && await db.getSrtBookByUid(srtUid) != null),
          shelfActions: () {
            final _DetailCard c = card();
            final SrtBook? srt = c.srt;
            final _BookMenuTarget t = srt == null
                ? _BookMenuTarget.bookCard(
                    item: c.item,
                    bookKey: bookKey,
                    menuContext: null,
                    fromDetailPage: true,
                  )
                : _BookMenuTarget.srtCard(
                    book: srt,
                    item: c.item,
                    menuContext: null,
                    fromDetailPage: true,
                  );
            final _BookAudioEntries audio = _bookAudioEntries(
              t,
              _moduleVisibility,
            );
            return BookDetailShelfActions(
              importAudio: guarded(
                audio.reimportAudiobook ?? audio.importAudiobook,
              ),
              hasAudio: audio.reimportAudiobook != null,
              makeAudio: guarded(audio.makeAudiobook),
              track: guarded(_bookTrackingEntry(t, _moduleVisibility)),
              manage: () async {
                if (!mounted) return;
                await (srt == null
                    ? _showEpubItemMenu(c.item, fromDetailPage: true)
                    : _showSrtBookDialog(srt, fromDetailPage: true));
              },
            );
          },
          onOpenSection: bookKey.isEmpty
              ? null
              : (int section) => _openBookSection(card().item, section),
          onOpenFavorite: (FavoriteSentence f) =>
              FavoriteOriginNavigator.openFavoriteSentence(
                context: context,
                ref: ref,
                appModel: appModel,
                favorite: f,
                displayTitle: snapshot().title,
              ),
          onOpenVolume: (BookSeriesVolume v) =>
              unawaited(_openDetailVolume(v.bookKey)),
          volumeCover: (BookSeriesVolume v) =>
              ReaderFushiSource.instance.displayCoverFileForBook(
                appModel: appModel,
                bookKey: v.bookKey,
                extractDir: v.extractDir,
                coverPath: v.coverPath,
              ),
          links: bookKey.isEmpty
              ? null
              : MediaLinksSection(
                  embedded: true,
                  remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
                  database: db,
                  self: (kind: MediaLinkKind.book, key: bookKey),
                  onOpen: (MediaLinkEntry e) =>
                      openMediaLinkEntry(context: context, ref: ref, entry: e),
                  searchActionFor: (MediaLinkKind k) => mediaLinkSearchAction(
                    context: context,
                    ref: ref,
                    kind: k,
                  ),
                  onInfer: mediaLinkInferCallback(
                    ref: ref,
                    self: (kind: MediaLinkKind.book, key: bookKey),
                  ),
                ),
          onRescanSource: (SourceLibraryRow source) => rescanBookLibrarySource(
            context,
            appModel: appModel,
            source: source,
            onLibraryChanged: _refreshShelfAfterSourceChange,
          ),
          onShowSource: (SourceLibraryRow source) async {
            await showBookLibrarySource(context, source);
            _refreshShelfAfterSourceChange();
          },
          onScrape: canScrape ? () => _scrapeBookItem(card().item) : null,
          onBanner: () => _openBookBanner(
            key: () => _detailScrapeKey(db, card()),
            title: snapshot().title,
          ),
        ),
      ),
    );
    if (mounted) _rebuild(() {});
  }

  /// 详情页要跟着重读的库变化：刮削资料、收藏句，以及书行 / 字幕书 / 有声书
  /// （改名、删除、导入或移除有声书）。
  List<Stream<void>> get _bookDetailChanges {
    final FushiDatabase db = appModel.database;
    return <Stream<void>>[
      db.watchItemScrapeChanged(),
      FavoriteSentenceRepository(db).watchChanges(),
      db.tableUpdates(
        TableUpdateQuery.onAllTables(
          <ResultSetImplementation<dynamic, dynamic>>[
            db.epubBooks,
            db.srtBooks,
            db.audiobooks,
          ],
        ),
      ),
    ];
  }

  /// 从指定章（PDF 是页）打开：详情页目录与「重读」用。
  Future<void> _openBookSection(MediaItem item, int section) =>
      appModel.openMedia(
        ref: ref,
        mediaSource: item.getMediaSource(appModel: appModel),
        item: item,
        initialBookmarkJump: Bookmark(
          sectionIndex: section,
          normCharOffset: 0,
          label: '',
          createdAt: DateTime.now(),
        ),
      );

  /// 详情页「同系列」点一卷：开那一卷自己的详情页。
  Future<void> _openDetailVolume(String bookKey) async {
    final _DetailCard? card = _shelfCardFor(bookKey: bookKey);
    if (card != null) await _pushBookDetail(card);
  }

  /// 书 / 漫画 / 字幕书详情页「横幅…」：装配来源（在线来源跟刮削同一道「在线服务」
  /// 模块门）后弹面板；换了横幅就重取书架映射（系列色块读横版背景）。
  Future<void> _openBookBanner({
    required Future<ItemScrapeKey?> Function() key,
    required String title,
  }) async {
    final ItemScrapeKey? itemKey = await key();
    if (itemKey == null || !mounted) return;
    final BannerPickerTarget target = await loadBookBannerPickerTarget(
      db: appModel.database,
      key: itemKey,
      title: title,
      onlineEnabled: _moduleVisibility.isEnabled(ModuleId.services),
      thumbnailsDirectory: appModel.thumbnailsDirectory,
    );
    if (!mounted) return;
    final bool changed = await showBannerPickerSheet(
      context: context,
      target: target,
    );
    if (!changed || !mounted) return;
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
  }

  /// 单卡「标签」（统一三库页卡菜单，用户 2026-07-28 拍板推翻 TODO-455）：先收起
  /// 长按菜单，进共享标签池的 [TagPickerPage]（媒体路，epub/srt 通用）；返回后
  /// 失效标签 map 与筛选 provider，卡面 chip 与标签过滤立即刷新。
  Future<void> _openMediaTagPicker(MediaRef media) async {
    Navigator.pop(context);
    await showTagPicker(context, targets: TagTargets(media: <MediaRef>[media]));
    if (!mounted) return;
    ref.invalidate(allTagsProvider);
    ref.invalidate(bookTagMapProvider);
    ref.invalidate(filteredBookIdsProvider);
    ref.invalidate(filteredSrtBookUidsProvider);
  }

  /// 单卡「加入合集」（EPUB 卡菜单入口）：先收起长按菜单，再弹共享的合集选择
  /// 弹窗（新建合集默认名 = 该书标题剥卷号，与批量档1同款推导）；加入成功后按
  /// [_combineAddToExisting] 同款刷新（重取分组映射 + 重绘）。
  Future<void> _addEpubToCollection(MediaItem item, String bookKey) async {
    Navigator.pop(context);
    // v83：成员表 epub entryKey = uid。卡菜单手里只有 MediaItem 的 bookKey，落库
    // 前按 DB 真值换算（不用页缓存——弹窗开着期间书可能刚导入/重载）；换算不上
    // （书行被并发删除的残余竞态）沿用 bookKey，与批量档的兜底口径一致。
    final String entryKey =
        await appModel.database.resolveEpubBookUid(bookKey) ?? bookKey;
    if (!mounted) return;
    final bool added = await showAddToCollectionDialog(
      context: context,
      database: appModel.database,
      members: <CollectionMemberAddition>[
        CollectionMemberAddition.of(MediaKind.epub, entryKey),
      ],
      isMemberVisible: _isCollectionMemberVisible,
      // P4：用户看到的默认合集名应是改名后的显示名（身份 entryKey 仍是 raw
      // 键，不受影响）。
      defaultNewName: deriveSeriesDefaultName(<String>[
        displayTitleForBook(item: item, rawTitle: item.title),
      ], fallback: t.series_default_name),
    );
    if (!added || !mounted) return;
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
  }

  /// 手动切换书 / 有声书「已读完」状态：写 EpubBooks.completedAt（单一真值，按
  /// bookKey），有声书 SRT 卡也调它（传其配对 bookKey）。已完成 → 清除；未完成 →
  /// 置当前时间。切换后重取完成集合并重绘，概览统计与卡片视觉下一帧即同步。
  /// [bookKey] 为空（无 EPUB 正文的纯字幕书）时静默忽略——该书无进度维度、也无
  /// 完成真值载体，与 [_openSrtBook] 的 `srt_epub_not_ready` 门控一致。
  Future<void> _toggleBookCompleted(String bookKey) async {
    Navigator.pop(context);
    if (bookKey.isEmpty) return;
    final bool wasCompleted = _completedBookKeys.contains(bookKey);
    await setBooksFinished(
      db: appModel.database,
      tracking: appModel.libraryFinishTracking,
      bookKeys: <String>[bookKey],
      finished: !wasCompleted,
    );
    // 不手动改 [_completedBookKeys]、不失效 provider：读完集是 drift watch 流
    // （[completedEpubBookKeysProvider]），写库后由 build 里的 listen 同步并重绘。
    if (!mounted) return;
    FushiToast.show(
      msg: wasCompleted ? t.book_marked_uncompleted : t.book_marked_completed,
      severity: ToastSeverity.success,
    );
  }

  /// 这张卡是不是漫画。判据与书架的漫画/书分流
  /// （[filterShelfEntriesByMangaSplit]）逐字相同：`mediaSourceIdentifier` 由
  /// `EpubBooks.format` 经 `ReaderFushiSource.mediaSourceKeyFor` 派生，卡上已有，
  /// 不必为了画一行菜单再去读一次库。
  bool _isMangaItem(MediaItem item) =>
      item.mediaSourceIdentifier == MangaFushiSource.kUniqueKey;

  /// 在系统文件管理器里定位这本书的磁盘文件（EPUB / PDF / 漫画同一条路径）。
  ///
  /// 与 [_convertBookFormat] 同款：读行 + 探磁盘都放在**点击后**，塞进菜单 build 会让
  /// 书架每次重绘都吃一遍 IO。定位不到（书目录已被外部删除、文件管理器起不来）时给
  /// 一句提示，不静默——静默的「打开文件位置」和坏掉的按钮无法区分。
  Future<void> _openBookFileLocation(String bookKey) async {
    Navigator.pop(context);
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    final bool revealed = row != null && await revealBookLocation(row);
    if (revealed || !mounted) return;
    FushiToast.show(
      msg: t.media_file_location_failed,
      severity: ToastSeverity.error,
    );
  }

  /// 单卡「书 ↔ 漫画」转化：重建目标格式的磁盘产物，再把 `EpubBooks` 行指过去。
  ///
  /// `bookKey` 与 `mediaIdentifier` 全程不变，所以合集/标签/进度/统计/Profile 一条
  /// 不断，书架与首页「继续」上仍然是同一条目——转化不会把一本书变成两本。
  ///
  /// 判定放在**点击后**：探测要解析 OPF/磁盘，塞进菜单 build 会让书架每次重绘都吃
  /// 一遍 IO；而且转不了的时候给一句具体原因，远比灰掉一个按钮有用（用户报过
  /// 「拖进去一点反应都没有」）。
  Future<void> _convertBookFormat(
    String bookKey,
    BookFormatTarget target,
  ) async {
    Navigator.pop(context);
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    if (row == null || !mounted) return;
    final BookConvertVerdict verdict = await BookFormatRebuild.resolveVerdict(
      row: row,
      target: target,
    );
    if (!mounted) return;
    final BookConvertBlocker? blocker = verdict.blocker;
    if (blocker != null) {
      FushiToast.show(
        msg: _bookConvertBlockerMessage(blocker),
        severity: ToastSeverity.error,
      );
      return;
    }
    FushiToast.show(msg: t.book_convert_running, severity: ToastSeverity.info);
    try {
      await BookFormatRebuild.convert(
        db: appModel.database,
        row: row,
        target: target,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderHistory.convertBookFormat', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.book_convert_failed,
          severity: ToastSeverity.error,
        );
      }
      return;
    }
    if (!mounted) return;
    // 转化只改列、不改 bookKey 集合，而 `fushiBooksProvider` 的响应源按 bookKey
    // 集合去重 —— 不显式 invalidate，书架会一直画着旧格式的卡。
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _rebuild(() {});
    FushiToast.show(msg: t.book_convert_done, severity: ToastSeverity.success);
    // 追踪关联的 kind / 进度单位 / 站点条目都是按转化前的格式定的（BUG-1318）：
    // 转化后旧关联不再上报，换成新格式的关联会改写到另一个站点条目，所以问一次、
    // 用户确认才换。没点确认的留在追踪页「需要处理」里，随时可以再换。
    await confirmTrackingRelinkAfterFormatChange(
      context: context,
      service: appModel.mediaTrackingService,
      bookKey: bookKey,
    );
  }

  /// 把「为什么不能转」翻译成一句给用户看的话。每一条都说清具体原因，不是笼统
  /// 一句「不支持」。
  String _bookConvertBlockerMessage(BookConvertBlocker blocker) {
    switch (blocker) {
      case BookConvertBlocker.alreadyTarget:
        return t.book_convert_blocked_already;
      case BookConvertBlocker.textOnlyBook:
        return t.book_convert_blocked_text_only;
      case BookConvertBlocker.noOriginalFile:
        return t.book_convert_blocked_no_original;
      case BookConvertBlocker.sourceMissing:
        return t.book_convert_blocked_source_missing;
    }
  }

  /// 书架卡是不是上锁作品（未解锁时不显示）。认不出 bookKey 的条目不藏。
  bool _hidesShelfBook(MediaVisibility visibility, MediaItem item) {
    final String? key = _parseBookKey(item.mediaIdentifier);
    return key != null && visibility.hidesBook(key);
  }

  String? _parseBookKey(String mediaIdentifier) =>
      ReaderFushiSource.parseBookKey(mediaIdentifier);

  // ── 拖拽导入（books 表面） ──────────────────────────────────────────────────
}

/// 书架混排网格的单个排序槽（SRT / EPUB / 远端占位三类卡片到一个有序列表）。
/// BUG-2458：远端占位卡的多选键（库级私有，parts 共用）。
const String _kRemoteBookSelectionPrefix = 'remote_book_';
const String _kRemoteSrtSelectionPrefix = 'remote_srt_';

/// 远端 EPUB 占位卡的多选键：身份是 host 的 `downloadId`（与 [_ShelfBookSlot]
/// 的 entryKey、下载任务 id 同源），不是可被 host 改名的显示名。
String _remoteBookSelectionKey(RemoteBookInfo book) =>
    '$_kRemoteBookSelectionPrefix${book.downloadId}';

/// 纯 SRT 远端有声书占位卡的多选键：身份是 `identity`（与 entryKey 同源）。
String _remoteSrtSelectionKey(RemoteAudiobookInfo book) =>
    '$_kRemoteSrtSelectionPrefix${book.identity}';

bool _isRemoteSelectionKey(String key) =>
    key.startsWith(_kRemoteBookSelectionPrefix) ||
    key.startsWith(_kRemoteSrtSelectionPrefix);

/// 详情页上代表一本书的那张书架卡（`_shelfCardFor`）：[item] 是卡片的条目（有声书 /
/// 字幕书卡是 `_srtBookMediaItem`），[srt] 是字幕书那一行（书卡为 null），[book] 是配对
/// 的书单条目（没有书行的字幕书为 null）。
typedef _DetailCard = ({MediaItem item, SrtBook? srt, MediaItem? book});

/// [srt]/[epub]/[remote] 恰有一个非空。「最近阅读」量纲不在槽里——由页面级
/// `_lastReadAtByBookKey`（reader_positions.updatedAt）按 bookKey 查（BUG-777）。
///
/// [remote] = 多端库联合视图（spec 2026-07-12 §2.1）的「远端有、本地无」占位卡：
/// 无本地 importedAt/lastReadAt，排序退化到目录序（注入时以 `-1-index` 编码进
/// CollectionOrderingItem.importedAt，稳定排在本地条目之后、组内保持目录序）。
/// 书架卡上**显示**的名字（改名覆盖层 ?? 原名），与 SRT / EPUB 卡同源：组排序
/// （BUG-3337）与合集卡「读到第 N 卷」的卷号判据都读它。
String _slotDisplayTitle(_ShelfBookSlot s) {
  final SrtBook? srt = s.srt;
  if (srt != null) {
    return displayTitleForBook(
      bookKey: srt.bookKey.isNotEmpty ? srt.bookKey : null,
      srtUid: srt.uid,
      rawTitle: srt.title,
    );
  }
  final MediaItem? epub = s.epub;
  if (epub != null) {
    return displayTitleForBook(item: epub, rawTitle: epub.title);
  }
  return s.remote?.displayName ?? s.remoteSrt?.title ?? '';
}

class _ShelfBookSlot {
  const _ShelfBookSlot({this.srt, this.epub, this.remote, this.remoteSrt});

  final SrtBook? srt;
  final MediaItem? epub;
  final RemoteBookInfo? remote;

  /// 纯 SRT（standalone）远端有声书占位卡（互联后端 listRemoteAudiobooks 的
  /// standalone 项，本地尚无同 uid 的 SrtBook）。与 [remote] 同为「远端占位」，无本地
  /// 阅读进度，排在本地条目之后；下载后原地变本地 SRT 卡。
  final RemoteAudiobookInfo? remoteSrt;
}
