import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show Image;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show Consumer, WidgetRef;
import 'package:fushi/src/lookup/lookup_match_measure.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/manga/manga_module.dart';
import 'package:fushi/src/media/nsfw/nsfw_card_image.dart';
import 'package:fushi/src/models/fushi_reader_palette.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi_engine/ocr/manga_ocr_selected_service.dart'
    show resolveMangaOcrEngineSignature;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show isMangaOcrRelayoutCandidate, isMangaOcrRelayoutPending;
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi_engine/media/manga/manga_page_identity.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi/src/media/manga/manga_reading_stats.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_panel_detector.dart';
import 'package:fushi/src/media/manga/manga_mining_crop.dart';
import 'package:fushi/src/media/manga/manga_panel_model_service.dart'
    show downloadMangaPanelModel, mangaPanelModelRevision;
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/mining_playback_volume_gain.dart'
    show audiobookMiningClipGainDb, audiobookPlaybackVolumeCurve;
import 'package:fushi_engine/media/manga/manga_page_crop.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart'
    show kMangaPanelModelManifest;
import 'package:fushi/src/media/manga/manga_panel_navigation.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_fold_posture.dart';
import 'package:fushi/src/media/manga/mihon/manga_page_provider.dart';
import 'package:fushi/src/media/manga/library/manga_adjacent_chapter.dart';
import 'package:fushi/src/media/manga/mihon/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_list.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/online_manga_failure_text.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show MangaRenderManifest;
import 'package:fushi/src/media/manga/pdf_text_layer_backfill.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_cache_recovery.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_run_error_text.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_auto_ocr.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_bar.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_controller.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/media/manga/reader/manga_lookup_pause.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_line_editor.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_mining.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_delivery.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show immersionMiningAudioExtension;
import 'package:fushi/src/media/manga/audio/manga_audio_playback_driver.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart'
    show readerVisibleForLifecycleState;
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart'
    show AudiobookSessionStartRequest;
import 'package:fushi/src/media/manga/reader/manga_page_sentences.dart';
import 'package:fushi/src/media/audiobook/tts/tts_media_voice_scope.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_quick_switch.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart'
    show openTtsVoiceSettingsPage;
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_synthesis_scheduler.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart';
import 'package:fushi/src/media/manga/reader/manga_bubble_focus_bar.dart';
import 'package:fushi/src/media/manga/manga_bubble_focus_js.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout_editor.dart'
    show showMangaControlLayoutEditorSheet;
import 'package:fushi/src/media/manga/reader/manga_reader_bookmarks.dart';
import 'package:fushi/src/media/manga/reader/manga_companion_hook.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart' show MediaItemAppLookup;
import 'package:fushi/src/second_screen/companion/companion_cover_files.dart';
import 'package:fushi/src/second_screen/companion/companion_lookup_routing.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_mode.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_target.dart';
import 'package:fushi/src/media/manga/manga_controller_cursor_scripts.dart';
import 'package:fushi/src/media/shared/controller_lookup_steps.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarFab, FushiToolbarItem;
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart'
    show
        FushiTitleBarColorScope,
        FushiTitleBarColors,
        FushiTitleBarRevealScope,
        fushiTitleBarColorsOn;
import 'package:fushi/src/media/manga/reader/manga_reader_settings_sheet.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_page_grid.dart';
import 'package:fushi/src/media/manga/manga_json_writeback.dart'
    show parseMangaJsonOffUi;
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart';
import 'package:fushi/src/media/manga/reader/manga_panel_prewarm.dart';
import 'package:fushi/src/media/manga/reader/manga_upscale_controller.dart';
import 'package:fushi_compute/fushi_compute.dart' show FfcUpscaleTier;
import 'package:fushi/src/media/manga/reader/manga_page_thumbnail_prefetcher.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_study_stats.dart';
import 'package:fushi/src/pages/implementations/statistics_center_page.dart';
import 'package:fushi/src/reader/reader_statistics_sheet.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi/src/media/manga/reader/manga_held_turn_gate.dart';
import 'package:fushi/src/media/manga/reader/manga_volume_key_paging_controller.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show contextMenuButtonNumberMatches;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent, resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/global_navigation.dart'
    show
        desktopWindowFullscreenSupported,
        readDesktopWindowFullscreen,
        setDesktopWindowFullscreen;
import 'package:fushi/src/shortcuts/window_fullscreen_hosts.dart'
    show WindowFullscreenHost;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show
        GamepadButton,
        InputBinding,
        ModifierKey,
        MouseBinding,
        activeModifierKeys,
        domMouseButtonFromPointerButtons;
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction, resolveMouseBindingActionForButton;
import 'package:fushi/src/shortcuts/manga_arrow_override.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/media/audiobook/pointer_seek.dart'
    show isSeekToClickedSentenceButton;
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/media/manga/reader/manga_window_document_snapshot.dart';
import 'package:fushi/src/media/manga/reader/manga_window_load_gate.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart'
    show DictionaryPopupInputSpec, dictionaryPopupInputSpecArrowPageTurn;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/reader/page_curl/page_curl.dart';
import 'package:fushi/src/reader/reader_chrome_controller.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_drawer.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderHeaderAction, ReaderSideSheetSide, showReaderSideSheet;
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:fushi/src/reader/image_actions_sheet.dart'
    show
        ImageAction,
        ImageSheetExtraAction,
        imageActionLabel,
        imageActionsFor,
        runImageAction,
        showImageActionsSheet;
import 'package:fushi/src/utils/components/fushi_haptics.dart'
    show fushiLiftHaptic;
import 'package:fushi/src/utils/misc/image_file_saver.dart'
    show defaultTargetPlatformForImageSave;
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/read_unit_ledger.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart'
    show isSystemOcrModelUnavailableFailure;
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show MethodChannelSystemOcr, SystemOcrModelSetup;
import 'package:fushi/src/ocr/system_ocr_setup_dialog.dart'
    show showSystemOcrSetupDialog;
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';
import 'package:fushi/src/media/video/video_exit_flush.dart';
import 'package:fushi/src/media/manga/reader/manga_jump_point.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi/src/media/manga/download/online_manga_download_gate.dart';
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_progress_conflict_dialog.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart'
    show KavitaProgress;
import 'package:fushi/src/storage/app_storage_areas.dart';

part 'manga_jump_history.part.dart';
part 'manga_fushi/companion.part.dart';
part 'manga_fushi/controller_lookup.part.dart';
part 'manga_fushi/kavita.part.dart';
part 'manga_fushi/page_curl.part.dart';
part 'manga_fushi/read_aloud.part.dart';
part 'manga_fushi/upscale.part.dart';

/// Manga reader implementation owned by the standalone manga module.
///
/// Public navigation exports this page through `pages.dart`; generic reader
/// code does not own manga rendering, interaction, or OCR overlay behavior.
/// 选区 payload → 弹窗锚点视口矩形。
///
/// 漫画 WebView 以 scale 1.0 渲染（[FushiAppUiScaleNeutralizer] 中和层），JS
/// `getClientRects` 的视口坐标加上 WebView 左上角在屏幕上的位置 [viewportOrigin]
/// 就是屏幕坐标。顶栏固定态让位时 WebView 顶部下移 [mangaChromeTopInset]，这里
/// 是**唯一**把 JS 坐标换成屏幕坐标的地方（右键菜单锚点走同一个偏移）。payload
/// 不带 `rect` 时（块级兜底命中）锚到 WebView 中心 1x1 矩形，镜像阅读器的回退。
Rect mangaSelectionRectFromPayload(
  ReaderSelectionData data, {
  required Size fallbackScreen,
  Offset viewportOrigin = Offset.zero,
}) {
  final Map<String, double>? rect = data.rect;
  if (rect != null) {
    return Rect.fromLTWH(
      rect['x'] ?? 0,
      rect['y'] ?? 0,
      rect['width'] ?? 0,
      rect['height'] ?? 0,
    ).shift(viewportOrigin);
  }
  return Rect.fromCenter(
    center: Offset(fallbackScreen.width / 2, fallbackScreen.height / 2),
    width: 1,
    height: 1,
  ).shift(viewportOrigin);
}

/// 被点字形的屏幕矩形（[ReaderSelectionData.glyphRect]，与 [mangaSelectionRectFromPayload]
/// 同一套视口→屏幕换算）。payload 不带（非分组命中 / 旧 payload）时为 null。
Rect? mangaGlyphRectFromPayload(
  ReaderSelectionData data, {
  Offset viewportOrigin = Offset.zero,
}) {
  final Map<String, double>? rect = data.glyphRect;
  if (rect == null) return null;
  return Rect.fromLTWH(
    rect['x'] ?? 0,
    rect['y'] ?? 0,
    rect['width'] ?? 0,
    rect['height'] ?? 0,
  ).shift(viewportOrigin);
}

enum MangaReaderInputAction {
  previous,
  next,
  dismissDictionary,

  /// 「返回上一级」在本页没有更内层可退时的落点：退出漫画（走 maybePop，页面自己的
  /// [PopScope] 闸门照跑）。与 [dismissDictionary] 是同一个键（默认 Esc）的两级——
  /// 弹窗可见先关弹窗，没弹窗才退出，判据在 [MangaFushiPage.inputActionForShortcut]。
  backOrExit,

  /// 键盘平移（默认 Ctrl+方向键）：在放大后的页面上把**视野**朝该方向挪一步。
  ///
  /// 与 [previous]/[next] 是不同语义——翻页换的是 spread，平移只动当前页的视野，
  /// 所以不吃「webtoon 让位原生滚动」「弹窗可见让位」那两道翻页门控（见
  /// [MangaFushiPage.inputActionForShortcut]）：webtoon 的上下平移本来就等于滚文档。
  panUp,
  panDown,
  panLeft,
  panRight,

  /// BUG-1888：切换界面（顶栏页码/工具按钮 + 左上返回键）。漫画此前**没有任何**
  /// 隐藏界面的方式，这两块恒挂在画面上遮住页图；移动端还联动系统栏沉浸，隐藏
  /// 界面即真全屏。
  toggleChrome,

  /// Toggle the desktop window's fullscreen presentation without rebuilding
  /// the manga WebView or losing its current OCR/selection state.
  toggleFullscreen,

  /// 打开统计侧栏（快捷键 [ShortcutAction.mangaOpenStatistics]，与控制条统计键同一
  /// 执行体）。
  openStatistics,

  /// 停 / 续学习计时（快捷键 [ShortcutAction.mangaToggleStudyClock]，与控制条计时键、
  /// 统计侧栏暂停键同一执行体）。
  toggleStudyClock,

  /// 当前页书签加 / 删（快捷键 [ShortcutAction.mangaToggleBookmark]，反馈
  /// FhspOXxPl_）。与书签面板「当前页」那一行同一执行体 `_toggleBookmarkHere`。
  toggleBookmark,

  /// 逐格读（气泡聚焦）进 / 出（快捷键 [ShortcutAction.mangaToggleBubbleFocus]，
  /// 与气泡放大浮层右上角的「⤢」同一执行体）。
  toggleBubbleFocus,

  /// 朗读 / 漫画有声的播放暂停、上一句、下一句（快捷键
  /// [ShortcutAction.mangaAudioPlayPause] 等，只开键盘通道）。
  readAloudPlayPause,
  readAloudPrevious,
  readAloudNext,
}

/// 一次键盘平移移动的视口比例。按比例而非像素，1080p 与 4K 手感一致。
const double kMangaPanStepFraction = 0.15;

/// 正文 WebView 的 `preventGestureDelay`：iOS 上触摸直接进 WKWebView，不经 Flutter
/// 手势竞技场延后投递（反馈 P2jQzOBBag，原因见 `_buildWebViewSurface`）。页内 JS
/// 的双击 / 长按 / 双指点按判据都按 DOM pointer 事件的时间算，投递必须实时。
/// 守卫：test/media/manga/manga_webview_gesture_policy_test.dart。
const bool kMangaWebViewPreventGestureDelay = true;

/// 「落在末页」的起始页码：远大于任何章的页数，装载链在页数已知处把它钳到
/// `pageCount - 1`（`_presentPayload` 与在线直读落点都是 `clamp(0, n - 1)`）。
/// 换章往回翻时用它，让上一章**一开始**就停在末页，而不是先画第 0 页再跳。
const int kMangaLandOnLastPage = 1 << 30;

/// 长按自动重复的处理结论（[_MangaFushiPageState._heldInputVerdict]）。
enum _MangaHeldInputVerdict { accept, throttled, notRepeatable }

enum _MangaReaderInputSource {
  flutter,
  nativeWebView,
  volumeKey,
  gamepad,
  mouse,
  floatingBall,

  /// 桌面控制通道（`fushi_cli reader next/prev`）。
  remote,
}

/// 翻页桥（`onMangaNavigationKey`）的固定键表。抽成常量是为了让命令键桥
/// （[MangaFushiPage.commandKeyBridgeTokens]）能剔除与之重叠的 token。
const List<String> _kNavigationBridgeKeys = <String>[
  'ArrowLeft',
  'ArrowRight',
  'Escape',
  'Esc',
  'F11',
];

/// 平移桥（`onMangaPanKey`）的固定键表，用途同 [_kNavigationBridgeKeys]。
const List<String> _kPanBridgeKeys = <String>[
  'Ctrl+ArrowUp',
  'Ctrl+ArrowDown',
  'Ctrl+ArrowLeft',
  'Ctrl+ArrowRight',
];

/// 漫画打开流程里的预期失败：卡片来源没带章节身份、条目没有章节、章节解析出零页。
///
/// 是源站 / 条目数据的运行期状态，不是编程错误：打开流程的 `on Exception` 错误边界接住它，记日志后进
/// 「加载失败」态 / 失败 toast。
final class MangaOpenException implements Exception {
  const MangaOpenException(this.message);

  final String message;

  @override
  String toString() => 'MangaOpenException: $message';
}

/// Serializes burst page-turn input across asynchronous WebView window loads.
///
/// While one step is awaiting `loadData`, later inputs are reduced to a net
/// delta instead of being discarded. Once the in-flight step finishes, the
/// same drain continues until the accumulated intent reaches zero.
class MangaTurnQueue {
  int _pendingDelta = 0;
  bool _draining = false;

  @visibleForTesting
  int get pendingDelta => _pendingDelta;

  @visibleForTesting
  bool get isDraining => _draining;

  /// 没有在跑的 drain、也没有攒着的步数——长按连发节流（[MangaHeldTurnGate]）
  /// 判「有没有翻页在飞」用。
  bool get isIdle => !_draining && _pendingDelta == 0;

  Future<void> enqueue(
    int delta, {
    required int maxMagnitude,
    required bool Function() canApply,
    required Future<void> Function(int step) applyStep,
  }) async {
    if (delta == 0 || maxMagnitude <= 0) return;
    _pendingDelta = (_pendingDelta + delta)
        .clamp(-maxMagnitude, maxMagnitude)
        .toInt();
    await drain(canApply: canApply, applyStep: applyStep);
  }

  /// 丢弃所有未消费的步数（换章：攒下的步数属于旧章）。正在执行的那一步不受
  /// 影响，drain 循环在它返回后看到 0 就停。
  void clear() => _pendingDelta = 0;

  /// 正在跑的 drain 循环结束时完成；没在 drain 时立即完成。
  Completer<void>? _drainDone;

  /// 等到眼下这一轮 drain 跑完（[enqueue] 在已有 drain 进行中时会立刻返回，
  /// 它排进去的那一步要等那一轮 drain 才消费）。
  ///
  /// 横滑跟手松手后，JS 要等 Dart「处理完这次翻页请求」才判断换没换页、没换才
  /// 回弹（BUG-3219）。只等 [enqueue] 不够：连滑时第二下的 enqueue 撞上第一下
  /// 还在跑的 drain 就立即返回，JS 以为没翻页先回弹，紧接着 drain 又把它翻过去，
  /// 页面「弹回去再翻过来」。**不能**在 applyStep 内部 await 它（自己等自己）。
  Future<void> get whenIdle => _drainDone?.future ?? Future<void>.value();

  Future<void> drain({
    required bool Function() canApply,
    required Future<void> Function(int step) applyStep,
  }) async {
    if (_draining || !canApply()) return;
    _draining = true;
    final Completer<void> done = Completer<void>();
    _drainDone = done;
    try {
      while (_pendingDelta != 0 && canApply()) {
        final int step = _pendingDelta > 0 ? 1 : -1;
        _pendingDelta -= step;
        await applyStep(step);
      }
    } finally {
      _draining = false;
      _drainDone = null;
      done.complete();
    }
  }
}

/// 窗口文档 generation 闸门（BUG-1153）。
///
/// WebView2 的 `loadData` Future 只证明导航被受理，旧文档可能还要多显示一帧、
/// 或迟到一次 `onLoadStop`。每份窗口文档都嵌了一个单调递增的 generation
/// （`window.__mangaDocumentGeneration`），收尾回调必须先用它证明「这份文档就是
/// 我刚请求的那一份」，否则整套解锁/平移/记进度都会作用在错的文档上。
///
/// 这里是纯函数，是为了让「旧 generation 被丢弃」这条不变量能被真正断言，而不是
/// 只断言 HTML 里写了个数字。
class MangaWindowGeneration {
  const MangaWindowGeneration._();

  /// 把 JS 回报的 `window.__mangaDocumentGeneration` 解析成 int。
  ///
  /// WebView 桥在不同平台上分别回 num / String，解析不出一律 null（fail-closed，
  /// 后续比较必然不等，回调被丢弃）。
  static int? parse(Object? raw) => switch (raw) {
    final num value => value.round(),
    final String value => int.tryParse(value),
    _ => null,
  };

  /// 回报值与 [current] 严格相等才放行。
  ///
  /// 严格相等而不是 `>=`：既要丢掉迟到的旧文档（更小），也要丢掉解析失败与任何
  /// 对不上号的值。
  static bool isCurrent(Object? rawGeneration, int current) =>
      parse(rawGeneration) == current;
}

/// 漫画选区 payload 的纯分发核心。页面方法 `processMangaSelection` 接真实回调
/// （setCurrentSentence / searchDictionaryResult）；这个接缝让词/句/矩形契约可以在
/// 无 WebView、无 AppModel 的纯单测里验证。
///
/// 语义：[ReaderSelectionData.text] 是扫描出的查询词；[ReaderSelectionData.sentence]
/// 是 OCR 几何重建出的完整句子，作为 Anki 句子；[ReaderSelectionData.verticalWriting]
/// 决定根弹窗从文字左右还是上下避让；[ReaderSelectionData.mangaPageIndex] 把
/// OCR 命中的精确页交给制卡图片解析，不能退化成双页 spread 的首页。
/// [maxQueryGraphemes] 是手柄查词模式的选区右端上限：查询词截到这么多个字素
/// （null = 不截，交给词典最长匹配），句子与矩形不变。
/// text 为空是 no-op。
Future<void> dispatchMangaSelection(
  ReaderSelectionData data, {
  required Size fallbackScreen,
  int? maxQueryGraphemes,
  Offset viewportOrigin = Offset.zero,
  required Future<void> Function(int? pageIndex) selectPageForMining,
  required void Function(String sentence) setSentence,
  required Future<void> Function(
    String term,
    Rect selectionRect,
    bool verticalWriting,
  )
  search,
  Rect Function(Rect groupRect, Rect? glyphRect, bool verticalWriting)?
  chooseAnchor,
}) async {
  if (data.text.isEmpty) {
    return;
  }
  // BUG-2555：制卡页物化（在线章节要 `session.localFile` + `exists()`）只有点「+」
  // 制卡才用得上，却串在查词前面——在线章节每次点字都先等一次磁盘/缓存往返才开始
  // 查词典。改成与查词并行：先发起、查完再等它结束；页面侧有代次守卫，慢的旧物化
  // 不会覆盖新点击。返回前仍等它完成，调用方语义（返回即两者都落地）不变。
  final Future<void> miningPage = selectPageForMining(data.mangaPageIndex);
  setSentence(data.sentence);
  final Rect groupRect = mangaSelectionRectFromPayload(
    data,
    fallbackScreen: fallbackScreen,
    viewportOrigin: viewportOrigin,
  );
  // BUG-3604：整句并集大到四周放不下弹窗（大段旁白 / 资料表、放大后超出屏幕）时，
  // 按并集避让会把弹窗压成 0 高挤出屏外——由宿主按真实弹窗参数退回贴被点字形。
  final Rect rect = chooseAnchor == null
      ? groupRect
      : chooseAnchor(
          groupRect,
          mangaGlyphRectFromPayload(data, viewportOrigin: viewportOrigin),
          data.verticalWriting,
        );
  await search(
    mangaControllerLookupQuery(data.text, maxQueryGraphemes),
    rect,
    data.verticalWriting,
  );
  await miningPage;
}

/// 保证交给 [AnkiMiningContext.coverPath] 的路径以合法图片扩展名结尾（两个 Anki
/// 后端都用 `filePath.split('.').last` 推导媒体扩展名）。
///
/// - 已是 `.png` → 原样返回。
/// - 其它图片扩展名 → 原样返回（本就合法）。
/// - 无扩展名（裁剪输出 `.../cropped` 之类）→ 拷贝成同名 `<name>.png` 返回。
Future<String> ensureMangaCoverPng(String sourcePath) async {
  if (p.extension(sourcePath).isNotEmpty) {
    return sourcePath;
  }
  final String dir = p.dirname(sourcePath);
  final String stem = p.basenameWithoutExtension(sourcePath);
  final String pngPath = p.join(dir, '$stem.png');
  await File(sourcePath).copy(pngPath);
  return pngPath;
}

enum _MangaContextAction {
  playFromSentence,
  copyText,
  copyPageText,
  editAudioLine,
  previous,
  next,
  jump,
  direction,
  zoomIn,
  zoomOut,
  copyImage(ImageAction.copy),
  shareImage(ImageAction.share),
  saveImage(ImageAction.save),
  setCover;

  const _MangaContextAction([this.imageAction]);

  /// 图片动作项对应的全局 [ImageAction]；非图片项为 null。
  final ImageAction? imageAction;

  static _MangaContextAction forImageAction(ImageAction action) =>
      values.firstWhere((_MangaContextAction a) => a.imageAction == action);
}

/// 长按 / 右键落点可复制的 OCR 文本：[sentence] 点中那句，[page] 整页。
typedef _MangaOcrCopyTexts = ({String? sentence, String? page});

/// 长按 / 右键落点那句：所在页与它的 OCR 块下标。
typedef _MangaHitSentence = ({int pageIndex, List<int> blocks});

Future<int?> showMangaPageJumpDialog(
  BuildContext context, {
  required int currentPage,
  required int total,
}) {
  String input = '$currentPage';
  return showAppDialog<int>(
    context: context,
    builder: (BuildContext dialogContext) => FushiAlertDialog(
      title: Text(t.manga_jump_to_page),
      content: FushiTextFormFieldControl(
        initialValue: input,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        decoration: InputDecoration(
          labelText: t.manga_page_number_hint(total: total),
        ),
        onFieldSubmitted: (String value) =>
            Navigator.pop(dialogContext, int.tryParse(value)),
        onChanged: (String value) => input = value,
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(t.dialog_cancel),
        ),
        FushiFilledButton(
          onPressed: () => Navigator.pop(dialogContext, int.tryParse(input)),
          child: Text(t.dialog_ok),
        ),
      ],
    ),
  );
}

/// 漫画阅读器页面（漫画 OCR P1：L5 媒体源路由 / L6 渲染 / L7 查词+制卡）。
///
/// 与 EPUB 的 [ReaderFushiPage]、PDF 的 [ReaderPdfPage] 平行的「第三种书」：mokuro
/// 页图 + 透明 OCR 覆盖层在 WebView 里渲染（文档由 [mangaWindowDocument] 生成），
/// 汇入同一批共享设施：[BaseSourcePageState.searchDictionaryResult]（查词弹窗）、
/// [MangaProgressStore]（每章阅读进度；本地卷是单章作品，章 key [kLocalVolumeChapterKey]）、
/// [StudyClock]（时长 / OCR 字数 / 页数统计，「读过」判据见 [ReadUnitLedger]、
/// 换算见 [mangaStatsForPages]）、[AnkiMiningContext]（制卡，
/// 卡图=当前页图文件路径）。
///
/// 身份统一 `hoshi://book/<bookKey>`（无漫画专属 scheme 特例），关书自动同步天然工作。
/// 存储契约：`p.join(row.extractDir, row.epubPath)` 指向 `manga.json`；页图在
/// `<书目录>/images/<manga.json 里 url 的相对路径>`（url 恒正斜杠，落盘按平台分隔符）。
///
/// 页面拥有专属虚拟域 [kMangaHost]（`manga.local`，与阅读器 `fushi.local` 互异，两个
/// 拦截器绝不混叠），经带路径穿越守卫的拦截器 serve 本地页图。spread 模式窗口化
/// loadData-per-window + translateX 翻页；webtoon 整本单文档竖滚（不窗口化）。
///
/// 选词接线（防串框契约 ERRATA H2/C1）：本页注册**恰好一个**
/// `onTextSelected` Dart handler；全工程唯一的 pointerup 选词监听内嵌在
/// [mangaWindowDocument]（调 `fushiSelection.selectFromPosition(node, 0, 40, x, y)`，
/// 第三参 maxLength 漏传会让扫描 gate 恒假、查词全程哑火），本页绝不再注册第二个。
class MangaFushiPage extends BaseSourcePage {
  const MangaFushiPage({
    super.key,
    required super.item,
    required this.bookKey,
    this.initialChapterIndex,
    this.initialPage,
    this.initialChapterKey,
    this.sourceReview,
    this.ocrEnginesOverride,
    this.lensDisclosureOverride,
    this.systemOcrSetupOverride,
  });

  /// 在线漫画：调用方点名要开的章（下标，见 [mangaReaderOpenChapterIndex]）。null =
  /// 没点名（直接开书），按「重新打开位置」偏好选章。本地卷忽略。
  final int? initialChapterIndex;

  /// 调用方点名的起始页（0 起计，越界钳到末页）；只作用于首次装载——本地卷取代
  /// 书级保存位置，在线章取代该章的章级进度。null = 按保存位置恢复。桌面控制通道
  /// `library open --page` 用它。
  final int? initialPage;

  /// 在线漫画：调用方按章稳定键点名要开的章（书签跳转用，见
  /// `MangaFushiSource.buildLaunchPage`）。优先于 [initialChapterIndex]；章键已不在
  /// 章节列表里时退回「没点名」，并且不再套用 [initialPage]（那一页属于找不到的章）。
  /// 本地卷忽略。
  final String? initialChapterKey;

  /// 进入即整卷识别用的引擎集合（测试缝；生产经 [MangaOcrWizardEngines.resolve]）。
  final MangaOcrWizardEngines? ocrEnginesOverride;

  /// Google Lens 上传同意闸门（测试缝；生产是 [ensureGoogleLensDisclosure]）。
  final GoogleLensDisclosureGate? lensDisclosureOverride;

  /// 系统 OCR 引导弹窗查状态 / 下载用的平台口（测试缝；生产是
  /// [MethodChannelSystemOcr]）。
  final SystemOcrModelSetup? systemOcrSetupOverride;

  /// `EpubBooks` 主键（净化后的标题），由 `hoshi://book/<bookKey>` 解析而来。
  ///
  /// 在线书架条目也只带 bookKey：读哪一章由 `sourceMetadata` 的
  /// `currentChapterIndex` 决定，且该章必须已下载（设计稿 2026-09-12 §1），阅读器
  /// 不再有任何在线取图路径。
  final String bookKey;

  /// Immutable card locator. Its position is applied only on the initial load.
  final CardSourceLink? sourceReview;

  /// 漫画拦截器专属虚拟域。必须与阅读器的 `fushi.local` 互异。
  static const String kMangaHost = 'manga.local';

  /// WKWebView 不支持用 `shouldInterceptRequest` 接管 http(s) 子资源；Apple
  /// 平台必须通过 WKURLSchemeHandler 注册一个非标准 scheme。
  static const String kMangaResourceScheme = 'fushi-manga';

  static String horizontalKeyTurn({
    required String direction,
    required bool rightKey,
  }) {
    final bool rtl = direction == 'rtl';
    return rightKey == rtl ? 'prev' : 'next';
  }

  /// 逐格读里 Flutter 持焦时的 Tab / Shift+Tab：返回跳气泡的步长（+1 / -1），
  /// 不归逐格读时返回 null（Tab 照常交给焦点遍历）。与 WebView 持焦那条
  /// （`manga_bubble_focus_js.dart` 的 keydown 监听）同口径：固定键、只在逐格读
  /// 开着时拦、带 Ctrl / Alt / Meta 的组合不拦。
  static int? bubbleFocusTabStep(
    LogicalKeyboardKey key, {
    required bool focusActive,
    required bool shift,
    required bool control,
    required bool alt,
    required bool meta,
  }) {
    if (!focusActive || key != LogicalKeyboardKey.tab) return null;
    if (control || alt || meta) return null;
    return shift ? -1 : 1;
  }

  /// 把注册表解析出的 [ShortcutAction] 落成本页的输入动作。
  ///
  /// 键位本身由 [FushiShortcutRegistry]（`ShortcutScope.manga`）解析，左右方向键的朝向
  /// 再由 [resolveMangaArrowPageTurn] 按跨页方向校正——两步都在调用侧完成，本函数
  /// 只负责「拿到动作之后，当前上下文该不该执行它」这层门控。
  ///
  /// [crossPageStep] = 触发键是否为**跨页步进**语义（左/右方向键、D-pad 左右与
  /// 手柄翻页键 RB/LB），两道门控都不适用：webtoon 的纵向滚动不影响跨页步进
  /// （手柄没有原生滚动路径，webtoon 也用锚点跳页）；词典弹窗可见时也要「关弹窗
  /// 并翻页」（本页与阅读器的关键差异）。其余前进/后退键则要让位——弹窗可见时空格
  /// 归词典自己，webtoon 模式下纵向键归 WebView 原生滚动。
  static MangaReaderInputAction? inputActionForShortcut({
    required ShortcutAction? action,
    required bool crossPageStep,
    required bool dictionaryShown,
    required MangaReadingMode mode,
  }) {
    if (action == null) return null;
    if (action == ShortcutAction.globalToggleFullscreen) {
      return MangaReaderInputAction.toggleFullscreen;
    }
    if (action == ShortcutAction.mangaDismissDict) {
      return dictionaryShown ? MangaReaderInputAction.dismissDictionary : null;
    }
    // 「返回上一级」（universal，默认 Esc / 手柄 B）的两级阶梯：弹窗可见先关弹窗，
    // 没弹窗才退出漫画。此前本页**根本没有退出动作**——Esc 只绑 mangaDismissDict，
    // 无弹窗时解析成 null 就地丢弃；而正文是原生 WebView，键经 JS 桥
    // （`stopPropagation: true`）转进 Dart，丢弃后也不会再冒泡到全局 Esc 兜底，
    // 于是漫画里按 Esc 是**死键**、退不出去。这一支就是那个 bug 的根因修复。
    if (action == ShortcutAction.globalBack) {
      return dictionaryShown
          ? MangaReaderInputAction.dismissDictionary
          : MangaReaderInputAction.backOrExit;
    }
    // BUG-1888：切换界面。与平移同理排在两道翻页门控**之前**——它既不翻页也不动
    // 视野，「webtoon 让位原生滚动」与「弹窗可见让位」对它都不适用：正在查词时
    // 想把顶栏收掉看清页图，是完全合理的操作。
    if (action == ShortcutAction.mangaToggleChrome) {
      return MangaReaderInputAction.toggleChrome;
    }
    // 统计侧栏 / 停续计时同理排在翻页门控之前：都不翻页，查词弹窗开着、webtoon
    // 模式下照样该能用。
    if (action == ShortcutAction.mangaOpenStatistics) {
      return MangaReaderInputAction.openStatistics;
    }
    if (action == ShortcutAction.mangaToggleStudyClock) {
      return MangaReaderInputAction.toggleStudyClock;
    }
    // 书签同理：不翻页、不动视野，查词弹窗开着 / webtoon 模式下照样能给当前页
    // 加书签。
    if (action == ShortcutAction.mangaToggleBookmark) {
      return MangaReaderInputAction.toggleBookmark;
    }
    // 逐格读同理：不翻页，弹窗开着 / webtoon 模式下照样能进出。
    if (action == ShortcutAction.mangaToggleBubbleFocus) {
      return MangaReaderInputAction.toggleBubbleFocus;
    }
    // 朗读 / 漫画有声的播放控制同理：不翻页、不动视野，任何模式下都执行。
    final MangaReaderInputAction? readAloud = switch (action) {
      ShortcutAction.mangaAudioPlayPause =>
        MangaReaderInputAction.readAloudPlayPause,
      ShortcutAction.mangaAudioPreviousLine =>
        MangaReaderInputAction.readAloudPrevious,
      ShortcutAction.mangaAudioNextLine => MangaReaderInputAction.readAloudNext,
      _ => null,
    };
    if (readAloud != null) return readAloud;
    // 平移排在两道翻页门控**之前**：它动的是当前页的视野、不是 spread，所以
    // 「webtoon 让位原生滚动」与「弹窗可见让位」都不适用——webtoon 的上下平移本身
    // 就是滚文档，弹窗开着时也该能挪画面去看被挡住的部分。
    final MangaReaderInputAction? pan = switch (action) {
      ShortcutAction.mangaPanUp => MangaReaderInputAction.panUp,
      ShortcutAction.mangaPanDown => MangaReaderInputAction.panDown,
      ShortcutAction.mangaPanLeft => MangaReaderInputAction.panLeft,
      ShortcutAction.mangaPanRight => MangaReaderInputAction.panRight,
      _ => null,
    };
    if (pan != null) return pan;
    if (!crossPageStep) {
      if (dictionaryShown) return null;
      if (mode.isContinuous) return null;
    }
    return switch (action) {
      ShortcutAction.mangaPageForward => MangaReaderInputAction.next,
      ShortcutAction.mangaPageBackward => MangaReaderInputAction.previous,
      _ => null,
    };
  }

  static MangaReaderInputAction? wheelInputAction(Offset delta) {
    final double dominant = delta.dy.abs() >= delta.dx.abs()
        ? delta.dy
        : delta.dx;
    if (dominant.abs() < 2) return null;
    return dominant > 0
        ? MangaReaderInputAction.next
        : MangaReaderInputAction.previous;
  }

  /// BUG-2553：barrier 点击转发到覆盖层 `__mangaBarrierTapAt` 后的三态结果 →
  /// 要不要关弹窗栈。只有命中**新字**（'hit'，onTextSelected 会接着换词）才保留
  /// 弹窗；'same'（再点同一个字）、'miss'（点空白）、eval 失败 / 返回不认识的值
  /// 一律关栈——宁可多关一次，也不能让弹窗卡住关不掉。各平台 evaluateJavascript
  /// 对字符串返回值有的裸给、有的带 JSON 引号，两种都认。
  static bool barrierTapClosesPopup(Object? raw) {
    if (raw is! String) return true;
    final String verdict = raw.trim().replaceAll('"', '');
    return verdict != 'hit';
  }

  /// Native WebView2 owns keyboard focus while the user is reading. Forward
  /// navigation keys from the manga document to Dart so page turns do not
  /// depend on the platform view bubbling key events through Flutter.
  /// 走共享生成器而非自写一份：手写版少了「放行修饰键组合 / IME 组字 / 输入框」
  /// 三条放行判据，会吞掉 Ctrl+方向键，以及词典搜索框里的方向键。
  ///
  /// 长按转发且回传 `e.repeat`（`reportRepeats`）：长按 ← / → 连发翻页，但由 Dart 侧
  /// [_heldInputVerdict] 等上一页动画落定才放行（反馈 uz_2m0E_Eu ②），Esc / F11 的
  /// 自动重复在那里按「不可连发」丢掉——与 Flutter 持焦路径同一判据；
  /// `stopPropagation: true` 保留独占（这些键必须只给 Dart）。`'Esc'` 与
  /// `'Escape'` 都列进键表，旧浏览器归一由 [_handleNativeNavigationKey] 完成。
  @visibleForTesting
  static final String navigationKeyBridgeScript = webViewKeyBridgeScript(
    handlerName: 'onMangaNavigationKey',
    keys: _kNavigationBridgeKeys,
    forwardRepeats: true,
    reportRepeats: true,
    stopPropagation: true,
  );

  /// 键盘平移专用的第二座桥。
  ///
  /// 单独一座而不是往 [navigationKeyBridgeScript] 的键表里加：翻页那座是
  /// `forwardRepeats: false`（本页有意「按住方向键不堆翻页风暴」），而平移恰恰要连发
  /// ——按住 Ctrl+↓ 应该持续挪画面。生成器按 handlerName 派生独立闭包与安装守卫，
  /// 同一 document 里多座桥共存互不干扰（见 webViewKeyBridgeScript 文档）。
  ///
  /// 键表是**默认键位**的 token。回传后仍走 [_handleNativeNavigationKey] →
  /// 注册表解析，所以改键在 Flutter 持焦路径立即生效；但 WebView2 持焦时只有列在
  /// 这张表里的键会被截获——这是翻页桥既有的同款限制（它的表同样是硬编码的
  /// ArrowLeft/ArrowRight），不是本次新引入的，要根治得让两座桥的 token 表都从
  /// 注册表实时生成，单独立项。
  @visibleForTesting
  static final String panKeyBridgeScript = webViewKeyBridgeScript(
    handlerName: 'onMangaPanKey',
    keys: _kPanBridgeKeys,
    forwardRepeats: true,
    stopPropagation: true,
  );

  /// 第三座桥：**鼠标按钮**。
  ///
  /// 与前两座（键盘）分开的两个理由，都不是风格问题：
  ///   · 按钮表必须**按当前绑定实时生成**——桥只回传列在表里的按钮号，硬编码就等于
  ///     「改了绑定，WebView 持有指针时还按老按钮响应」；
  ///   · 复用键盘那两座的 handlerName 会连带把它们的**键表覆盖成空**（脚本每次注入
  ///     都重写 `window[keysVar]`），翻页键当场失效。
  ///
  /// 只在**指针归 WebView** 的平台安装（[hostOwnsWebViewPointerInput] 为 false）。
  /// Windows 上指针先到 Flutter，页面根 [Listener] 已经接住，再装一份 JS 监听会让
  /// 中键/右键各触发两次（翻页会翻两页）。
  @visibleForTesting
  static String mouseBridgeScript(List<int> buttons) => webViewKeyBridgeScript(
    handlerName: 'onMangaMouseButton',
    mouseButtons: buttons,
    installMouseListeners: true,
    repeatMouseHold: true,
    stopPropagation: true,
  );

  /// 第四座桥：**命令键**（不翻页、不动视野的单发动作）。
  ///
  /// 前两座键盘桥的键表是硬编码的默认 token，只覆盖翻页 / 平移；切换界面（M）、
  /// 统计（I）、计时（P）、书签（B，反馈 FhspOXxPl_）这类动作在 WebView2 持有
  /// 键盘焦点时按下去只存在于 DOM 里、到不了 Dart——Windows 上点过一下页面后快捷键
  /// 就「按了没反应」，改键更是无从生效。这些动作在 [inputActionForShortcut] 里都
  /// 排在两道翻页门控**之前**、任何模式下都执行，所以截获它们的键不会抢走 webtoon
  /// 原生滚动或词典弹窗的按键——这正是它们能安全地按**当前绑定**实时生成键表、
  /// 而翻页桥不能的理由（翻页桥若按绑定生成，会把 webtoon 让给原生滚动的
  /// ↑/↓/Space 也截走）。
  ///
  /// 与 [mouseBridgeScript] 同一范式：键表随每次换窗注入时按注册表重算，生成器把
  /// 表存在 window 槽里、listener 只装一次，改键后下一次注入即生效。
  @visibleForTesting
  static const List<ShortcutAction> commandKeyActions = <ShortcutAction>[
    ShortcutAction.mangaToggleChrome,
    ShortcutAction.mangaOpenStatistics,
    ShortcutAction.mangaToggleStudyClock,
    ShortcutAction.mangaToggleBookmark,
    ShortcutAction.mangaToggleBubbleFocus,
    ShortcutAction.mangaAudioPlayPause,
    ShortcutAction.mangaAudioPreviousLine,
    ShortcutAction.mangaAudioNextLine,
  ];

  /// [commandKeyActions] 当前键盘绑定的桥 token（[InputBinding.bridgeToken]）。
  ///
  /// 已在翻页桥 / 平移桥键表里的 token 剔除：同一次按键被两座桥各回传一次就会
  /// 执行两遍（切换类动作连按两次 = 没按）。
  @visibleForTesting
  static List<String> commandKeyBridgeTokens(FushiShortcutRegistry registry) {
    final List<String> tokens = <String>[];
    for (final ShortcutAction action in commandKeyActions) {
      for (final InputBinding binding
          in registry.bindingsFor(action).keyboardBindings) {
        final String token = binding.bridgeToken;
        if (_kNavigationBridgeKeys.contains(token) ||
            _kPanBridgeKeys.contains(token) ||
            tokens.contains(token)) {
          continue;
        }
        tokens.add(token);
      }
    }
    return tokens;
  }

  /// 命令键桥脚本。`forwardRepeats: false`：按住 B 不该来回加删书签；
  /// `stopPropagation: true`：与翻页桥同样独占给 Dart。
  @visibleForTesting
  static String commandKeyBridgeScript(List<String> tokens) =>
      webViewKeyBridgeScript(
        handlerName: 'onMangaCommandKey',
        keys: tokens,
        forwardRepeats: false,
        stopPropagation: true,
      );

  /// [button] 这次按下归不归「跳到点击句」：绑定解析到它，且漫画页自己的分派计划
  /// （[ShortcutSurface.manga]）没把这个键派给别的动作。
  @visibleForTesting
  static bool seekToClickedLineClaimsButton(
    FushiShortcutRegistry registry,
    int button,
  ) =>
      isSeekToClickedSentenceButton(registry, button) &&
      resolveMouseBindingActionForButton(
            registry: registry,
            button: button,
            surface: ShortcutSurface.manga,
          ) ==
          null;

  /// 本页鼠标桥要拦截的按钮号：漫画页分派计划（[ShortcutSurface.manga]）自解析各层
  /// 上**所有**已绑按钮的并集。
  ///
  /// 取并集而不是只取 manga：桥不做解析，它只决定「哪些按钮值得回传」，解析仍由
  /// Dart 侧的 [_handleNativeNavigationKey] 按完整阶梯做。漏一个按钮号，那个绑定在
  /// WebView 持有指针时就是死的。
  @visibleForTesting
  static List<int> mouseBridgeButtons(FushiShortcutRegistry registry) {
    final List<int> buttons = <int>[];
    for (final ScopeLayer layer in ShortcutSurface.manga.resolvedLayers) {
      for (final ShortcutAction action in layer.actionsOn(
        ShortcutChannel.mouse,
      )) {
        for (final MouseBinding binding
            in registry.bindingsFor(action).mouseBindings) {
          if (!buttons.contains(binding.button)) buttons.add(binding.button);
        }
      }
    }
    return buttons;
  }

  /// 纯路径解析 + 穿越守卫。[relative] 在 [imagesRoot] 内解析到存在的文件时返回
  /// 规范绝对路径（**保留磁盘上的真实大小写**），否则 null（越界/缺文件都不 serve）。
  /// 从 WebView 路径抽出，安全边界无需 WebView 后端即可单测。
  ///
  /// BUG-1221：**越界校验**与**真实读写路径**必须用同一条路径的两种不同形式——
  /// - 校验用 `p.canonicalize`（在 Windows 上整体小写化，见 `path` 包
  ///   `style/windows.dart:181`，正好让 `../` 逃逸判定不被大小写差异绕过）；
  /// - 返回值用 `p.absolute` + `p.normalize`（同样绝对化并折叠 `.`/`..` 段，但
  ///   **保留大小写**）。
  ///
  /// 此前返回的是 canonicalize 的结果：漫画包里 `Vol1/P001.JPG` 这类混合大小写的
  /// 条目被记成 `vol1/p001.jpg`。Windows 文件系统不区分大小写所以侥幸能读，但这个
  /// 返回值会流出本次读取——`_updateCurrentPageImagePath` 把它存进
  /// `_currentPageImagePath`，制卡时经 `ensureMangaCoverPng` 直接当作 Anki 封面
  /// 源路径，媒体名因此被小写化；在大小写敏感平台上更是 `existsSync` 直接为 false
  /// （页图 404、制卡无封面）。与 EPUB 侧的 `EpubExtractRoot.resolve`（BUG-1218 /
  /// TODO-739）同款做法。
  ///
  /// 注意比 EPUB 侧多一个 `p.absolute`：本函数的契约是返回**绝对**路径，而
  /// `p.normalize` 与 `canonicalize` 不同、**不会**绝对化。
  static String? resolveMangaResource(String imagesRoot, String relative) =>
      MangaStorage.resolvePageFilePath(imagesRoot, relative);

  /// `manga.local/img/` 之后的 percent-encoded 段 → 裸相对路径；非法编码 → null。
  ///
  /// 解码只在这里（URL 边界）做一次，与 [mangaImageUrl] 的逐段 `encodeComponent`
  /// 对称；[resolveMangaResource] 只吃裸路径（BUG-2500）。外来 URL 编码非法是输入
  /// 校验失败，按「解析不到」处理，不让异常掀翻拦截器。
  ///
  /// **两类异常都要接**（实测）：`100%.jpg` / `%.jpg` / `%2` / `%GG` 这类 percent
  /// 语法本身非法的抛 `ArgumentError`；`%FF` / `%C3%28` 这类语法合法、解出来却不是
  /// 合法 UTF-8 的抛 `FormatException`。WebView 可以请求任意 `manga.local` URL，
  /// 后者同样可达。不能合并写成 `on Exception`——`ArgumentError` 继承 `Error`
  /// 而不是 `Exception`，那样反而会把前一半漏掉。
  static String? decodeMangaImagePath(String encodedRelative) {
    try {
      return Uri.decodeComponent(encodedRelative);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// 纯函数：`manga.local` 图片 URL → 树内文件路径；host 不对/越界/缺文件 → null。
  static String? resolveImageUrlToFile(String imagesRoot, String imgUrl) {
    final Uri? uri = Uri.tryParse(imgUrl);
    if (uri == null || uri.host != kMangaHost) return null;
    if (!uri.path.startsWith('/img/')) return null;
    final String? relative = decodeMangaImagePath(
      uri.path.substring('/img/'.length),
    );
    if (relative == null) return null;
    return resolveMangaResource(imagesRoot, relative);
  }

  /// 将 manga.json 中相对漫画根目录的 `images/foo.jpg` 转为相对
  /// [_imagesDir]（其本身已经是 `<book>/images`）的 `foo.jpg`。旧版
  /// `.mokuro` 直接保存 `foo.jpg`，因此两种格式都要兼容。
  static String mangaImageRelativePath(String storedUrl) =>
      MangaStorage.pageRelativePath(storedUrl);

  /// Resolve the exact image for a 0-based manga [pageIndex].
  ///
  /// Keeping this separate from spread navigation prevents mining a selection
  /// on the second page of a two-page spread with the spread's first image.
  static String? resolveMangaPageImage(
    MokuroPayload payload,
    String imagesRoot,
    int pageIndex,
  ) {
    if (pageIndex < 0 || pageIndex >= payload.images.length) return null;
    return resolveMangaResource(
      imagesRoot,
      mangaImageRelativePath(payload.images[pageIndex].url),
    );
  }

  /// 长按 / 右键 JS payload（overlay 的 `_ocrHitPayload`）里的落点页号：整卷
  /// 0-based，与 `data-page` 同一口径。没落在页上（页外空白 / 加载失败页，JS 报
  /// `page: null`）或越界返回 null——作用于「那一页」的动作此时没有目标，不得回落
  /// 到当前跨页：跨页里当前页只是两页中的一页，回落就会拿错图（反馈 NfaXdQeLyD）。
  static int? mangaHitPageIndex(Map<dynamic, dynamic> hit, int pageCount) {
    final Object? raw = hit['page'];
    if (raw is! num) return null;
    final int page = raw.toInt();
    if (page < 0 || page >= pageCount) return null;
    return page;
  }

  /// 在线直读章第 [index] 页（0-based）在 payload 里的占位 url。带章目录名一段：
  /// 各章页名同形，URL 不能在章与章之间撞（WebView 缓存）。不带扩展名、也不对应
  /// 盘上文件——页字节由会话按页序给（见 [cachedMangaPageImage]）。
  static String streamingPageUrl(String chapterDirName, int index) =>
      '${MangaStorage.kImagesDirName}/$chapterDirName/'
      'page-${(index + 1).toString().padLeft(6, '0')}';

  /// 第 [pageIndex] 页此刻已在盘上的页图路径（同步，不发请求）。
  ///
  /// 在线直读章（[session] 是 [OnlineMangaReaderSession]）的 payload url 只是
  /// 不带扩展名的占位名（`images/<章目录>/page-000001`），真文件是会话缓存目录里
  /// 带扩展名的 `page-000001.jpg`，按 url 拼路径永远落空——只认会话已落盘的那份，
  /// 没取到 → null。其余（本地卷 / 已下载章）按 manga.json 解析。
  static String? cachedMangaPageImage(
    MokuroPayload payload,
    String imagesRoot,
    MangaReaderSession? session,
    int pageIndex,
  ) {
    if (pageIndex < 0 || pageIndex >= payload.images.length) return null;
    if (session is OnlineMangaReaderSession) {
      return session.cachedFilePath(pageIndex);
    }
    return resolveMangaPageImage(payload, imagesRoot, pageIndex);
  }

  /// 纯函数：manga.json 的相对 url → WebView 可加载的拦截器 URL。逐段
  /// percent-encode（保留 `/` 结构），与拦截器侧 `Uri.decodeComponent` 对称
  /// （镜像 epubUrl 的 HBK-AUDIT-127 编解码对称纪律）。
  ///
  /// [version]：页会话代次，作查询串挂在 URL 上（拦截器只认 path，不受影响）。
  /// 已下载章的页名各章同形（`images/page-000001.*`），不带代次时换章后的新文档
  /// 与旧章同名页 URL 完全相同，响应又带 `max-age`，WebView 会直接复用旧章页图。
  ///
  /// [scope]：页图所属卷的身份（[mangaPageScope]），同样只进查询串。不同卷的页名
  /// 也常同形（`page_000000.jpg`、`001.jpg`），没有它时先开卷 2 再开卷 1，卷 1 的
  /// 首页 URL 与卷 2 一字不差，WebView 把卷 2 的缓存页图端给卷 1。
  static String mangaImageUrl(
    String relativeUrl, {
    bool useCustomScheme = false,
    int? version,
    String? scope,
    String? upscaleTag,
  }) {
    final String normalized = mangaImageRelativePath(relativeUrl);
    final String encoded = normalized
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
    final String scheme = useCustomScheme ? kMangaResourceScheme : 'https';
    final List<String> params = <String>[
      if (scope != null) 's=${Uri.encodeQueryComponent(scope)}',
      if (version != null) 'v=$version',
      // 低清页 AI 超分结果的标签（manga_upscale_controller.dart 的 mangaUpscaleTag）：拦截器按它
      // 从超分缓存取图；气泡放大层读 `data-src`，跟着拿到同一张。
      if (upscaleTag != null)
        '$kMangaUpscaleQueryParam=${Uri.encodeQueryComponent(upscaleTag)}',
    ];
    final String query = params.isEmpty ? '' : '?${params.join('&')}';
    return '$scheme://$kMangaHost/img/$encoded$query';
  }

  /// 纯函数：页图目录 → 稳定的短作用域串（FNV-1a 32 位，十六进制）。同一目录恒
  /// 得同一个值（保住同卷内的缓存复用），不同目录的同名页 URL 因此不同。
  static String mangaPageScope(String imagesDir) {
    final String normalized = p.normalize(imagesDir).replaceAll(r'\', '/');
    int hash = 0x811c9dc5;
    for (final int byte in utf8.encode(normalized)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 纯函数：围绕 [current]、半径 [radius] 的连续 spread 窗口，clamp 到
  /// [0, spreadCount)。驱动单文档窗口化（哪些 spread 的 <img>/OCR 节点存活）。
  static List<int> mangaWindowRange({
    required int spreadCount,
    required int current,
    required int radius,
  }) {
    if (spreadCount <= 0) return const <int>[];
    final int lo = (current - radius).clamp(0, spreadCount - 1);
    final int hi = (current + radius).clamp(0, spreadCount - 1);
    return <int>[for (int i = lo; i <= hi; i++) i];
  }

  /// 纯函数：[spreadIndex] 的首页页码（越界回 0）。
  static int firstPageOfSpread(
    List<MangaSpreadEntry> spreads,
    int spreadIndex,
  ) {
    if (spreadIndex < 0 || spreadIndex >= spreads.length) return 0;
    return spreads[spreadIndex].pageIndices.first;
  }

  /// 纯函数：包含 [page] 的 spread 序号（无命中回 0）。
  static int spreadIndexForPage(List<MangaSpreadEntry> spreads, int page) {
    for (int i = 0; i < spreads.length; i++) {
      if (spreads[i].pageIndices.contains(page)) return i;
    }
    return 0;
  }

  /// 纯函数：[spreadIndex] 要持久化的 (页码, 页内 fraction)。spread 模式 fraction
  /// 钉 0；webtoon 带页内归一化偏移。
  static (int, double) mangaProgressForSpread(
    List<MangaSpreadEntry> spreads,
    int spreadIndex, {
    required double webtoonFraction,
    required bool isWebtoon,
  }) {
    final int page = firstPageOfSpread(spreads, spreadIndex);
    return (page, isWebtoon ? webtoonFraction : 0.0);
  }

  /// 纯函数：落库页码 [page] 所在的那一屏是否已经显示到最后一页（「已读完」判据）。
  ///
  /// [mangaProgressForSpread] 落的是 spread **首页**：双页展开的最后一屏是
  /// `[n-2, n-1]`，落库页码恒为 `n-2`，旧判据 `page >= n - 1` 永远不成立——读到最后
  /// 一页也不写 completedAt，卷一直留在首页「继续阅读」。判据改看这一屏里的页。
  /// [spreads] 为空（payload 未就绪）时退回按页码判。
  static bool spreadReachesLastPage(
    List<MangaSpreadEntry> spreads,
    int page,
    int pageCount,
  ) {
    if (pageCount <= 0) return false;
    if (page >= pageCount - 1) return true;
    for (final MangaSpreadEntry s in spreads) {
      if (s.pageIndices.contains(page)) {
        return s.pageIndices.any((int p) => p >= pageCount - 1);
      }
    }
    return false;
  }

  /// 纯函数：持久化页码 → 恢复的 spread 序号（clamp 越界存档）。
  static int restoreSpreadFromProgress(
    List<MangaSpreadEntry> spreads,
    int lastPage,
  ) {
    if (spreads.isEmpty) return 0;
    final int clamped = lastPage.clamp(0, _maxPage(spreads));
    return spreadIndexForPage(spreads, clamped);
  }

  static int _maxPage(List<MangaSpreadEntry> spreads) {
    int m = 0;
    for (final MangaSpreadEntry s in spreads) {
      for (final int page in s.pageIndices) {
        if (page > m) m = page;
      }
    }
    return m;
  }

  /// 纯函数：页内阅读模式切换（分页 ↔ 长条，各自保留用户选的变体）。
  ///
  /// 四值枚举下不能再写成二元 `spread ? webtoon : spread`：用户选了
  /// `pagedVertical` / `webtoonGaps` 之后按一次顶栏切换就会被打回 spread/webtoon，
  /// 默默丢掉他选的布局。
  static MangaReadingMode toggleMangaMode(MangaReadingMode mode) =>
      switch (mode) {
        MangaReadingMode.spread => MangaReadingMode.webtoon,
        MangaReadingMode.pagedVertical => MangaReadingMode.webtoonGaps,
        MangaReadingMode.webtoon => MangaReadingMode.spread,
        MangaReadingMode.webtoonGaps => MangaReadingMode.pagedVertical,
      };

  /// 纯函数：[MangaReadingMode] → 持久化的 `EpubBooks.mangaReadingMode` 字符串。
  static String modeToDbString(MangaReadingMode mode) {
    return mode.storageKey;
  }

  /// 纯函数：持久化字符串 → [MangaReadingMode]（未知取 spread）。
  static MangaReadingMode modeFromDbString(String s) {
    return MangaReadingModeSemantics.fromStorageKey(s);
  }

  /// 纯函数：`EpubBooks.mangaReadingMode` 列值 → 用户覆盖模式。null/空 = 未覆盖
  /// （调用方回落 [detectReadingMode] 自动判定）。
  static MangaReadingMode? modeOverrideFromDb(String? s) {
    if (s == null || s.isEmpty) return null;
    return modeFromDbString(s);
  }

  /// Restore and live settings use the same precedence, including after the
  /// user removes the current book's override with Reset to defaults.
  static MangaReadingMode resolveReaderMode({
    required MangaReaderPreferences preferences,
    required MokuroPayload payload,
    required bool hasModeOverride,
    String? legacyMode,
  }) {
    if (!hasModeOverride) {
      final MangaReadingMode? legacy = modeOverrideFromDb(legacyMode);
      if (legacy != null) return legacy;
    }
    return preferences.autoMode ? detectReadingMode(payload) : preferences.mode;
  }

  /// 纯函数：webtoon 页内 fraction（0..1）→ `manga_chapter_states.lastFraction` 千分比
  /// 整数（0..1000）。漫画无章内字符偏移，charOffset 被复用为滚动位置存储。
  static int webtoonFractionToCharOffset(double fraction) {
    return (fraction.clamp(0.0, 1.0) * 1000).round();
  }

  /// [webtoonFractionToCharOffset] 的逆：charOffset（可空/脏值容错）→ fraction。
  static double charOffsetToWebtoonFraction(int? charOffset) {
    if (charOffset == null || charOffset <= 0) return 0;
    return (charOffset / 1000).clamp(0.0, 1.0);
  }

  @override
  BaseSourcePageState<MangaFushiPage> createState() => _MangaFushiPageState();
}

class _MangaFushiPageState extends BaseSourcePageState<MangaFushiPage>
    with WidgetsBindingObserver, WindowListener {
  InAppWebViewController? _controller;

  @override
  Object? get popupBodyWebViewId => _controller?.getViewId();

  /// 右键菜单盖在整页 WebView 上：macOS 上点 WebView 的事件到不了菜单遮罩，由页内
  /// JS 回报鼠标按下来关菜单（反馈 U_8sCB0h_f）；不叠加由 showFushiMenu 自己保证。
  final WebViewMenuDismissBridge _menuDismiss = WebViewMenuDismissBridge();

  @override
  ModuleId? get lookupHostModule => ModuleId.manga;

  /// BUG-2553：查词弹窗开着时全屏 dismiss barrier 盖在 WebView 之上，barrier 收到的
  /// 是**全局**指针坐标；要转发给覆盖层选字，必须用 WebView 自己的 RenderBox 逆映成
  /// WebView 局部（CSS）坐标——WebView 在页面 Stack 里可能被 chrome/安全区挤过，
  /// 原点 ≠ barrier 原点。挂在死亡守卫 [WebViewDeathGuard] 的重建子树**外面**：
  /// GlobalKey 若挂在重建子树里，重建时元素会被 reparent 复用，WebView 就不是新的了。
  final GlobalKey _webViewHostKey = GlobalKey(debugLabel: 'manga_webview_host');
  double _barrierHoverLastDx = -1;
  double _barrierHoverLastDy = -1;
  EpubBookRow? _bookRow;

  // ── 书架在线条目的「章」上下文 ──────────────────────────────────────
  //
  // 只在从书架打开一条在线漫画时非空。三个字段一起构成「我现在读的是这本书的
  // 第几章」，是换章、每章进度落库和读完标记的唯一依据。
  OnlineMangaLibraryService? _shelfLibraryService;
  OnlineMangaLibraryEntry? _shelfEntry;
  int _shelfChapterIndex = -1;

  /// 正在换章：挡住换章期间的翻页与重复触发。
  bool _switchingChapter = false;

  /// 桌面控制通道遥控面（见 [_MangaPageSessionRemote]）。
  late final _MangaPageSessionRemote _sessionRemote = _MangaPageSessionRemote(
    this,
  );

  /// 正在换去的章（[_switchingChapter] 期间有效），加载指示上显示它的章名。
  int? _switchingChapterTarget;

  /// 「已经是最新/第一章了」这一章内是否已经提示过。开新章时归零。
  bool _edgeToastShown = false;

  /// 墨水屏「每 N 页全刷」：翻页撞章边界换了章，这一页要等新章窗口就绪（[_windowGate]
  /// 判 ready）才计——在 `_loadInitialWindow` 之前计会全刷到还没装好图的画面上。
  bool _einkTurnPendingOnWindowReady = false;

  /// 当前选中的在线章还没下载、在线直读也没成（源不可用 / 取不到页）：正文区显示
  /// 「本章未下载」态（入队 / 选章两个出口），
  /// 顶部 chrome 不显示，返回键照常在。下载服务把这一章下完后自动装载。
  bool _chapterNotDownloaded = false;

  /// 当前章是在线直读（未下载，页经 [OnlineMangaReaderSession] 懒取）。
  ///
  /// 为真时阅读器内一切 OCR 入口 / 自动识别 / 任务接回都关着：设计稿 2026-09-12
  /// §1.2 / §1.3 仍有效，OCR 只对下载完成的章在阅读器外起。
  bool _streamingChapter = false;

  /// 「本章未下载」态下观察下载表的订阅：任务表一变就复核磁盘判据。
  StreamSubscription<void>? _downloadWatch;

  /// 本会话里已经为哪些章做过「预下载下一话」判定（按当前章 key）。每章只判
  /// 一次：翻页每一步都会进来，不去重就是每页一次数据库 + 磁盘探测。
  final Set<String> _prefetchCheckedChapterKeys = <String>{};

  /// Kavita 条目当前章的进度同步会话（开章拉取 + 阅读中推送）；非 Kavita 恒 null。
  /// 逻辑全在 `media/kavita/kavita_manga_sync.dart`，接线见 `manga_fushi/kavita.part.dart`。
  KavitaMangaSyncSession? _kavitaMangaSync;

  /// 当前 Kavita 章开章时的落点页（0 起）；落到末页（换章往回翻）或非 Kavita 为 null。
  /// 迟到的服务器进度只在用户还停在这里时才补采用（见 `_acceptKavitaLateAdopt`）。
  int? _kavitaLandingPage;

  /// 当前章在书架体系里的身份；非书架在线条目为 null。
  String? get _shelfChapterKey {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null ||
        _shelfChapterIndex < 0 ||
        _shelfChapterIndex >= entry.chapters.length) {
      return null;
    }
    return entry.chapters[_shelfChapterIndex].key;
  }

  /// 本书在书级进度仓里的写口：只有单章作品（本地卷、互联单卷，
  /// [BookProgressShape.hasBookLevel]）有——它唯一那一章就是书级进度，归进度仓
  /// （BUG-5655）。每次载入本地载荷时按现行书级进度重开。位置只经它落库；别的写者
  /// （互联 / 云同步 / host 收 PUT / 重置）落进来时按同一条裁决决定要不要跟过去
  /// （[_onExternalLanding]）。章节式作品为 null：各章进度经 [MangaProgressStore]。
  ReaderProgressSession? _progressSession;

  /// 章节式作品开着的那一章在章状态仓里的写口（BUG-5655 的章级等价物）：每次开章
  /// （[_openShelfChapter]）按那一章现行状态重开。当前章的进度只经它落库；别的写者（互联
  /// 按章 LWW、Kavita、作品页标记）落到这一章时按同一条裁决决定要不要跟过去
  /// （[_onChapterLanding]）。单章作品为 null（它的进度归 [_progressSession]）。
  MangaChapterSession? _chapterSession;

  /// [_chapterSession] 那一章的载荷已经呈现：之前到达的外部落地不跳页（会话基线不动，
  /// 没翻过的位置在下一次提交时照样让位给外部落地）。
  bool _chapterSessionReady = false;

  /// [_progressSession] 那本单章作品唯一那一章的 key（本地卷 [kLocalVolumeChapterKey]、
  /// 互联单卷是对端 bookKey）：位置落库时篇幅 / 读完标记随同一事务写这一章。与会话
  /// 同生同灭。
  String? _progressVolumeChapterKey;

  /// P4 写侧收敛：查词 / 制卡计数归属本书（此前漫画漏覆写，全落 '' 汇总桶）。
  /// 口径照抄 EPUB 阅读器（reader_fushi_page 的同名覆写）：[bookKey] 存书身份
  /// （在线阅读的兜底行同样以 widget.bookKey 为身份键），title 恒 raw
  /// （`_bookRow?.title`，统计聚合键不过 display-title 门面）。
  @override
  ({String? bookKey, String? title})? get lookupBookIdentity =>
      (bookKey: widget.bookKey, title: _bookRow?.title);

  /// v82：阅读位置子表键（= **持久化**书行的 `uid`）。与 [_bookRow] 分开存：
  /// 在线阅读无持久行时 [_bookRow] 是现造 uid 的内存兜底行（v81，仅供 UI 元数据），
  /// 那个随机 uid 不在库里、绝不能拿去写 reader_positions（每次会话都变，写了就是
  /// 永远 JOIN 不上的孤儿行）。null = 无持久行/旧行空 uid → 位置读写跳过。
  String? _bookUid;

  /// 书签归属的书身份（= 持久书行 uid；书行在 [_loadBook] 一拿到就定）。与
  /// [_bookUid] 分开：在线直读章不经 [_loadLocalPayload]，[_bookUid] 可能一直为
  /// null，但书架条目本身是持久行，书签照样能记。null = 不提供书签。
  String? _bookmarkBookUid;

  /// 本书全部书签（含在线条目其它章的），createdAt 倒序；顶栏书签键的实心 / 空心
  /// 据此判定。
  List<Bookmark> _bookmarks = const <Bookmark>[];

  /// `<书目录>/images`（页图根，拦截器/封面解析的穿越守卫边界）。
  String? _imagesDir;
  MangaReaderSession? _pageSession;
  Map<String, int> _localPageIndices = const <String, int>{};
  MokuroPayload? _payload;
  MangaReadingMode _mode = MangaReadingMode.spread;
  List<MangaSpreadEntry> _spreads = <MangaSpreadEntry>[];
  bool _loadFailed = false;

  /// AI 分镜导航是会话态：检测结果在设备本地 LRU 中复用，游标只跟随当前 spread，
  /// 不写入阅读进度。没有模型/检测器时所有输入自然回落到原有分页。
  /// 检测器的所有权槽：翻页预热 / 按键翻分镜 / 制卡裁切同时要它时只建一份，
  /// 页面关掉后才落地的那份当场关掉（gap-mangamisc-7）。
  final PanelDetectorSlot _panelDetectorSlot = PanelDetectorSlot();
  final Map<int, PanelDetectionResult> _panelResults =
      <int, PanelDetectionResult>{};
  final MangaPanelNavigationCursor _panelCursor = MangaPanelNavigationCursor();
  int _panelGeneration = 0;
  PanelDetectionStatus? _panelStatus;

  /// 翻页预热分镜检测的单飞调度（manga-21）：检测器内部串行，快速翻页 / 跳页时
  /// 只追最新的跨页，不给翻过去的页排推理，免得按键时当前页排在陈旧预热后面。
  late final MangaPanelPrewarmer<({int generation, int spread})>
  _panelPrewarmer = MangaPanelPrewarmer<({int generation, int spread})>(
    target: _panelPrewarmTarget,
    warm: (({int generation, int spread}) target) =>
        _panelEntriesForSpread(target.spread),
    onError: (Object error, StackTrace stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.prewarmPanels',
        error,
        stack,
      );
    },
  );

  /// 工厂回报「模型不可用」（未下载 / 校验失败 / 未装配）时的 [mangaPanelModelRevision]。
  /// 缓存它是因为工厂每次都对 9.8 MB 模型整份算 sha256，不缓存的话每次翻页 / 每次
  /// 制卡都白算一遍；任何入口（设置页 / 制卡对话框）下载完模型都会推进修订号，
  /// 下一次检测自动重试，不必重开书。
  int? _panelModelUnavailableRevision;

  /// BUG-1888：界面（顶栏 + 左上返回键）是否可见。隐藏态下右上角仍留一个半透明
  /// 「显示界面」按钮——漫画正文是原生 WebView，空白点击手势全在注入的 JS 里且
  /// 已被翻页占用，没有这个按钮的话触屏设备再没有第二条通道能把界面唤回来。
  bool _chromeVisible = true;

  /// 顶栏形态偏好快照（打开书时读一次，见 [AppModel.mangaChromeFloating]）：
  /// true = 悬浮（不占布局、默认收起、点页面中央 / 顶边悬停唤出、自动收起）；
  /// false = 固定（常驻、占 [kMangaChromeBarHeight]，正文 WebView 让位）。
  bool _chromeFloating = true;

  /// 悬浮态的唤出 / 自动收起状态机（与 EPUB 阅读器共用同一台控制器）。固定态下
  /// 它的 `transientVisible` 无意义，顶栏只看 [_chromeVisible]。
  final ReaderChromeController _chrome = ReaderChromeController();

  bool _isWindowFullscreen = false;
  bool _ownsWindowFullscreen = false;
  bool _fullscreenTransitioning = false;

  /// 双页布局偏好：页内菜单运行时切换，不持久化，默认自动（横屏双页/竖屏单页）。
  MangaSpreadPreference _spreadPreference = MangaSpreadPreference.auto;
  String _spreadDirection = 'rtl';

  /// 顶栏方向按钮已发出、但 [_reapplyReaderPreferences] 还没读回的目标方向。
  /// [_spreadDirection] 要等写库 + 重读完才更新，连点时第二下若按它取反，读到的
  /// 还是旧值，两下写成同一个方向（第二下被吞）。按钮与早退都以在途值为准。
  String? _pendingSpreadDirection;
  MangaReaderPreferences _readerPreferences = const MangaReaderPreferences();
  bool _readerSettingsOpen = false;
  bool _readerLookupOpen = false;
  int _zoomPercent = 100;

  /// 静止倍率 = 设置里的默认缩放（钳到合法区间）。换页 / 换章复位到它。
  int get _restZoomPercent => _readerPreferences.zoomStart.clamp(
    kMangaZoomMinPercent,
    kMangaZoomMaxPercent,
  );

  /// 观看偏好快照（打开书时从 [AppModel] 读一次，随文档注入 WebView）。
  /// 与 [_zoomPercent] 不同，这三项没有页内切换入口，只在设置里改。
  int _zoomSensitivity = kMangaZoomSensitivityDefault;

  /// 用户选的翻页动画（全局 `manga_page_animation`）；实际播放的是按墨水屏 /
  /// 系统「减弱动态效果」降级后的 [_effectivePageAnimation]。
  MangaPageAnimation _pageAnimation = kMangaPageAnimationDefault;
  PageTurnAnimationSpeed _pageAnimationSpeed = PageTurnAnimationSpeed.normal;
  bool _pageTurnFollowDrag = kMangaPageTurnFollowDragDefault;

  /// 漫画「滑动翻页灵敏度」（全局 `manga_swipe_page_turn_sensitivity`，R721ZgWVSB）：
  /// 缩放手势 JS 与卷页控制器的提交阈值，见 [mangaSwipeThresholds]。
  double _swipeSensitivity = kMangaSwipePageTurnSensitivityDefault;

  // 卷页翻页（manga_fushi/page_curl.part.dart）：首次用到时创建，覆盖层按这个
  // key 量视口尺寸。
  PageCurlController? _pageCurl;

  /// 当前这次 JS 转发的卷页手势（`onPageCurlDrag` start → end / cancel）。
  PageCurlDrag? _pageCurlDrag;
  final GlobalKey _pageCurlOverlayKey = GlobalKey(
    debugLabel: 'manga_page_curl_overlay',
  );

  /// [pageTurnMotionEnabledOf]（墨水屏主题 / 系统「减弱动态效果」；阅读器自身的
  /// 墨水屏开关在 [_effectivePageAnimation] 里另判，它随偏好变而非依赖变），在
  /// [didChangeDependencies] 里跟随系统设置变化。
  bool _motionEnabled = true;

  /// 点击翻页与热区布局只认解析后的 [_readerPreferences]（全局「点击翻页」开关已由
  /// `AppModel.mangaReaderPreferences` 折进 `tapZones == disabled`，本书覆盖压过
  /// 全局）。以前开书时另读一遍全局开关、改设置时又只看偏好，两条路口径不一致
  /// （manga-19）。
  bool get _tapZonePaging =>
      _readerPreferences.tapZones != MangaTapZonePreset.disabled;
  MangaTapZoneLayout get _tapZoneLayout =>
      switch (_readerPreferences.tapZones) {
        MangaTapZonePreset.defaultZones => MangaTapZoneLayout.defaultZones,
        MangaTapZonePreset.lShaped => MangaTapZoneLayout.lShaped,
        MangaTapZonePreset.kindle => MangaTapZoneLayout.kindle,
        MangaTapZonePreset.edge => MangaTapZoneLayout.edge,
        MangaTapZonePreset.rightAndLeft => MangaTapZoneLayout.leftRight,
        MangaTapZonePreset.disabled => MangaTapZoneLayout.disabled,
        MangaTapZonePreset.topBottom => MangaTapZoneLayout.topBottom,
      };
  MangaBackground get _background =>
      MangaBackgroundKey.fromKey(_readerPreferences.background);

  /// 双页配对偏移（0/1）与宽页独占；两者都只影响 [_buildSpreadsFor] 的配对。
  int _spreadOffset = 1;
  bool _widePageSolo = true;

  /// 双页配对锚点（页索引，-1 = 无；见 [buildMangaSpreads] 的 `anchorPage`）。
  /// 会话状态、按卷：换卷 / 换章（[_loadLocalPayload]）清掉。由两处设定：
  /// 单页→双页（旋转 / 切双页）时取当前聚焦页做一对的前页；在宽页之后的段里
  /// 拨「错开一页」时取当前对的前页，让偏移作用到眼前这一段（反馈 haetN22fJI）。
  int _spreadAnchorPage = -1;

  /// 「显示识别范围」（BUG-2481）：把 OCR 块框画出来。会话内状态，不落偏好——
  /// 它是检查识别质量用的，不是阅读姿势。
  bool _showOcrBoxes = false;

  /// 最近一次实际生效的布局（由 [_buildSpreadsFor] 记账），didChangeMetrics
  /// 只在解析结果真变时才重建 spread 序列，避免键盘弹出等无关 metrics 抖动。
  MangaPageLayout _pageLayout = MangaPageLayout.single;

  /// 当前生效的双页铰链缝（逻辑像素，[fushiHingeGutterPx]）；与 [_pageLayout] 同时
  /// 在 [_buildSpreadsFor] 定下，窗口文档按它给两页之间留缝。
  double _spreadGutterPx = 0;

  /// 按当前折叠状态与布局解析铰链缝：只有双页才有「两页之间」。WebView 铺满窗口，
  /// 两页以窗口中线为界居中排列。
  double _resolveSpreadGutter(MangaPageLayout layout) {
    if (layout != MangaPageLayout.double) return 0;
    return fushiHingeGutterPx(
      fold: FushiFoldState.of(context),
      contentCenterX: MediaQuery.sizeOf(context).width / 2,
    );
  }

  int _currentSpread = 0;
  int _currentPage = 0;
  double _currentFraction = 0;
  Timer? _progressDebounce;

  /// 「跳转回退」历史（[_MangaJumpBack]）：非连续跳转前压出发点。
  final JumpHistory<MangaJumpPoint> _jumpHistory = JumpHistory<MangaJumpPoint>(
    isSamePlace: MangaJumpPoint.isSamePlace,
  );

  /// 正在执行返回 / 前进：期间的跳转不再入栈。
  bool _jumpHistoryRestoring = false;

  /// 「跳转记录」三项设置（顶栏图标 / 刻度 / 自动隐藏）：只在这三项变化时通知，
  /// 据此重建 chrome，设置一改图标与刻度立刻跟上。
  ///
  /// 首次用到才建；[dispose] 只释放建过的那份。用 `late final` 时，没走到顶栏就
  /// 退出的页面（如加载失败的错误态）会在 dispose 里**首次**求值，在已停用的
  /// element 上读 AppModel（同 video_fushi_page 的修法）。
  JumpHistoryPrefsListenable get _jumpHistoryPrefs =>
      _jumpHistoryPrefsOrNull ??= JumpHistoryPrefsListenable.fromRepository(
        appModelNoUpdate.prefsRepo,
      )..addListener(_markMangaJumpHistoryDirty);
  JumpHistoryPrefsListenable? _jumpHistoryPrefsOrNull;

  /// 顶栏跳转图标的自动隐藏计时（时长取 [_jumpHistoryPrefs]；到时只藏图标，
  /// 历史 / 面板 / 刻度照旧）。到点通知时重建 chrome。同样首次用到才建。
  JumpHistoryAutoHide get _jumpHistoryAutoHide =>
      _jumpHistoryAutoHideOrNull ??= JumpHistoryAutoHide(
        prefs: _jumpHistoryPrefs,
      )..addListener(_markMangaJumpHistoryDirty);
  JumpHistoryAutoHide? _jumpHistoryAutoHideOrNull;

  /// 跳转历史 / 图标显隐变了：重建 chrome（setState 只能在 State 成员里调，扩展
  /// [_MangaJumpBack] 经此）。
  void _markMangaJumpHistoryDirty() {
    if (mounted) setState(() {});
  }

  int _lastSavedPage = -1;
  double _lastSavedFraction = -1;

  /// 页码指示器专用（避免 webtoon 滚动高频 setState 重建整棵 Stack/WebView）。
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(0);

  /// 当前稳定文档里物化了 OCR 字符节点的 spread 集合。所有图片页始终留在同一份
  /// lazy-loaded 文档里；这里只跟踪受控的密集命中层。
  Set<int> _loadedSpreads = <int>{};

  /// 屏上那份窗口文档及其装载时的导航输入：改设置时据此判断文档是否真的变了，
  /// 没变就不重载（manga-13，见 [MangaWindowDocumentSnapshot]）。
  final MangaWindowDocumentSnapshot _loadedDocument =
      MangaWindowDocumentSnapshot();

  /// 首次文档加载守卫。之后所有翻页只移动稳定 strip 并替换当前 OCR 层；所有输入
  /// 仍经 [_turnQueue] 串行化，避免快速反向操作交叠 DOM 更新。
  bool _navigating = false;
  final MangaTurnQueue _turnQueue = MangaTurnQueue();

  /// 长按 ← / → 连发翻页的节流（反馈 uz_2m0E_Eu ②）：等上一页翻页动画落定才放行
  /// 下一次自动重复。
  final MangaHeldTurnGate _heldTurnGate = MangaHeldTurnGate();

  /// 翻页 / 换窗卡顿诊断（BUG-3623）：一步超过 [_kTurnStallLogAfter] 还没返回就
  /// 记一条日志（卡在哪个 await + 闸门状态），**只记录不干预**。翻页队列是串行的，
  /// 任何一步永不返回都会让之后所有滚轮 / 点击 / 滑动翻页静默失效直到重进，
  /// 而那种挂起不抛异常、不进 error_log，此前无从定位。
  String _turnStage = 'idle';
  static const Duration _kTurnStallLogAfter = Duration(seconds: 5);

  void _logTurnStall(String what, String stage) {
    ErrorLogService.instance.log(
      'MangaFushiPage.turnStall',
      StateError(
        '$what pending >${_kTurnStallLogAfter.inSeconds}s: stage=$stage '
        'spread=$_currentSpread/${_spreads.length} navigating=$_navigating '
        'switchingChapter=$_switchingChapter '
        'pendingDelta=${_turnQueue.pendingDelta} '
        'draining=${_turnQueue.isDraining} mode=${_mode.name}',
      ),
      StackTrace.current,
    );
  }

  /// 当前在飞窗口加载的收尾信号与排队等它的重装请求数（[_loadInitialWindow]）。
  Completer<void>? _windowLoadDone;
  int _windowLoadWaiters = 0;

  /// 每装一次页会话（开书 / 换章）取一个新代次，编进页图 URL
  /// （[MangaFushiPage.mangaImageUrl]）。代次取自进程级计数器而不是每个阅读器各数
  /// 各的：后者每次新开阅读器都从 1 起，退出再开另一卷时代次与上一卷相同。
  int _pageSessionGeneration = 0;
  static int _pageSessionGenerationCounter = 0;

  /// 当前页会话的卷作用域（[MangaFushiPage.mangaPageScope]），随 [_imagesDir] 定。
  String? _pageScope;

  /// 低清页 AI 超分（偏好 `aiUpscale` 开着、本地章才有）。状态在 Rust 引擎里，这里只是命令入口。
  MangaUpscaleController? _upscale;

  /// 窗口文档加载的所有权闸门：generation 与 ready 锁只能经它读写，迟到的旧回调
  /// 不能解开新窗口的锁（BUG-1170），页面销毁时在飞加载被显式放弃（BUG-1171）。
  final MangaWindowLoadGate _windowGate = MangaWindowLoadGate();

  /// 本地页图按显示尺寸降采样（BUG-4704，见 [MangaPageFitter]）：页面 JS 在页图 URL
  /// 上挂 `fit=<像素宽>`，拦截器经它交出同宽高比的显示尺寸 JPEG。
  final MangaPageFitter _pageFitter = MangaPageFitter();

  /// renderer 死亡处置（救命动作 = 下面 [InAppWebView.onRenderProcessGone] 传了
  /// 非 null 回调，否则 Android 会连坐杀掉整个 app）。
  ///
  /// 抢救三件事，缺一都会在重建后出错：
  /// - `_flushPosition()`：600ms debounce（[_recordProgress]）里还没落盘的页码；
  /// - `_windowGate.abandon()`：renderer 死时若有 `loadData` 在飞，它的 ready 锁
  ///   永远等不到 `onLoadStop`，会挂满 10s 超时再从 `unawaited` 调用点抛未捕获
  ///   异步异常（BUG-1171 同源），并且 `_navigating` 会卡 true 让重建后的
  ///   `_loadInitialWindow()` 直接早退成白屏；
  /// - `_controller = null`：报废的 controller 上 `evaluateJavascript` 只会抛。
  ///
  /// 重建安全性：恢复锚是 `_currentSpread` / `_currentFraction`，它们由 JS 的
  /// `onMangaScroll` / `onMangaTurn` 实时更新，永远是**当前真实位置**，不是进入
  /// 本章时的快照 —— 所以重建后 `onWebViewCreated → _loadInitialWindow() →
  /// _markWindowReady()` 把同一个 spread 重新应用回去，不会写回退的进度。
  late final WebViewDeathGuard _webViewDeathGuard = WebViewDeathGuard(
    surface: 'manga_reader',
    flushBeforeRebuild: () async {
      _releaseWebView();
      await _flushPosition();
    },
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  /// WebView 离开组件树时交还它的 controller 与在飞的加载锁（renderer 死亡、
  /// 「本章未下载」、加载失败三条路都走这里）。`_controller` 只在 WebView 挂着时
  /// 非 null：换章重装（[_presentPayload]）据此判断是在现有文档上重装，还是等
  /// 重新挂上的 WebView 由 `onWebViewCreated` 装首窗——拿已销毁的 controller
  /// 去 `loadData` 要么抛、要么空等满 10 秒超时（BUG-2884）。
  void _releaseWebView() {
    _windowGate.abandon();
    _loadedDocument.invalidate();
    _controller = null;
  }

  /// 当前章离场的**唯一**结算点：换章装载（[_presentPayload]）、换去的章未下载
  /// （[_openShelfChapter] 的回落态）、装载失败（[_presentLoadFailure]）三条「换掉 /
  /// 清空屏上这一章」的路径都先经这里，再动 `_payload` / 页状态。
  ///
  /// 顺序是契约：结算回调 [_creditPages] 按**此刻的** `_payload` 把页号换算成字数 /
  /// 页数——先换 payload（或置空）再结算，旧章末页要么按新章换算错、要么换算出 0，
  /// 永久漏记。此刻时钟还在走：页内遮挡（加载失败 / 本章未下载）在随后的 `setState`
  /// 里才停表。首次打开没有当前单元，两步都是 no-op。
  void _settleLeavingChapter() {
    _readLedger
      ..leave()
      ..reset();
  }

  /// 正文装不出来（书行缺失 / manga.json 缺失 / 卡片定位页越界 / 书架在线条目开章
  /// 抛错）的唯一落点：先结算离开的旧章（换章失败时屏上还挂着上一章，末页不能漏记），
  /// 再释放 WebView、置失败态。[row] 非空时一并挂上（错误页要书名）。
  void _presentLoadFailure({EpubBookRow? row}) {
    _settleLeavingChapter();
    _releaseWebView();
    setState(() {
      if (row != null) _bookRow = row;
      _loadFailed = true;
    });
  }

  /// 旧选区 payload 的制卡卡图回退：当前 spread 首页图的绝对文件路径。新 payload
  /// 会以 [_miningPageIndex] 精确定位 OCR 命中的页，不能用此值覆盖。
  String? _currentPageImagePath;

  /// 最近一次非空 OCR 选区所在的精确页及其卡图。页码非 null 而路径为 null 表示
  /// 精确页不可用，此时宁可不附图，也不能静默回退到双页 spread 的另一页。
  int? _miningPageIndex;

  /// 最近一次 OCR 选区那句话的文本矩形（相对原页图的 0..1，见
  /// [mangaSentenceGroupNormalizedRect]）及其所在页。制卡裁切的预选 / 自动裁到分镜都
  /// 从它出发；页码与 [_miningPageIndex] 对不上时视为没有。
  ({int pageIndex, Rect rect})? _miningTextRect;

  /// 最近一次 OCR 选区那句话的 OCR 块下标（同 [_miningTextRect] 的那次分组，见
  /// [mangaSentenceGroupBlockIndices]）及其所在页。制卡取漫画有声成品的句子音频用
  /// （[resolveMangaMiningAudioClip]）；页码与 [_miningPageIndex] 对不上时视为没有。
  ({int pageIndex, List<int> blocks})? _miningSentenceBlocks;
  String? _miningChapterId;
  String? _miningPageImagePath;
  int _miningPageGeneration = 0;

  /// 连续模式下 JS 报告的视口页（窗口就绪时按它补挂 OCR 框）；分页模式为 null。
  List<int>? _viewportOcrPages;

  /// 进入即整卷识别（[_maybeStartVolumeOcr]）：任务本体归 app 级注册表，阅读器
  /// 只负责「开书时排上」+ 观察（HUD 进度、逐页热替换、取消）。
  ///
  /// [_volumeOcrScheduledDirs]：本页实例已自动排过的目录。取消 / 失败后不再自动
  /// 重排（否则用户点了取消，下一次设置变更又把它排回去）；换书重进页面才重来。
  final Set<String> _volumeOcrScheduledDirs = <String>{};
  bool _volumeOcrStarting = false;

  /// 本卷的任务排在同书上一章之后、还没轮到（顶栏显示「排队中」）。
  bool _volumeOcrQueued = false;

  /// 注册表任务集合变化的订阅（[_syncVolumeOcrJob]）。
  StreamSubscription<void>? _ocrRegistryChanges;

  /// 自动排任务时没有可用引擎：顶栏挂一颗琥珀色胶囊说明原因。
  bool _volumeOcrNoEngine = false;

  /// 本进程内用户在哪个引擎偏好下拒绝过 Google Lens 自动上传：同一偏好下不再每开
  /// 一卷都弹同意框。[_maybeStartVolumeOcr] 一旦看到偏好变了（设置面板换走引擎）就
  /// 清掉，换回 Lens 时重新问；重启 app 也重新问。拒绝期间顶栏给「识别本卷」，用户
  /// 不必重启就能主动识别。
  static String? _lensAutoOcrDeclinedFor;

  bool get _lensAutoOcrDeclined =>
      _lensAutoOcrDeclinedFor != null &&
      _lensAutoOcrDeclinedFor == appModel.mangaOcrEnginePreference;

  /// 本卷是否已经被整卷流程识别过（mokuro 导入 / 整卷 OCR / 下载自动 OCR）。
  ///
  /// 只有整卷流程**跑完**才把带文字块的结果写进 manga.json（中途取消 / 退出只留
  /// 逐页缓存）。所以开书时磁盘上的 payload 带 OCR 元数据或任何非空文字块 = 整卷
  /// 识别过，其中剩下的空页是真空白（扉页、纯图页），不再自动排任务——引擎是
  /// Google Lens 时那等于把整本书的空白页上传一遍。没跑完的卷下次进入会续跑，
  /// 已缓存的页直接命中。
  bool _volumeOcrSettled = false;

  /// 本卷已由本地引擎识别过，但结果是只缺行几何的旧版（BUG-2813：多列气泡里点字
  /// 会命中别的列）。开书时自动排一次本地整卷任务，逐页只补几何、文字不重认；
  /// 只交给本地引擎，偏好解析到别的引擎就不动它（不会因此上传 Lens）。只凭元数据
  /// 判定，是**候选**：排之前还要确认当前本地模型真能原地升级
  /// （[_localEngineCanRelayout]）。
  bool _volumeOcrRelayoutCandidate = false;

  /// 裁白边读像素失败已记过日志（见 `onMangaImageTransformUnavailable`）。
  bool _imageTransformFailureLogged = false;

  bool _wholeVolumeOcrRunning = false;
  int _wholeVolumeOcrDone = 0;
  int _wholeVolumeOcrTotal = 0;

  /// 远程引擎还在上传页图（计数是已上传页数，不是已识别页数，BUG-3605）。
  bool _wholeVolumeOcrUploading = false;

  /// 在线直读章的边看边识别（[MangaStreamPageOcr]）；只在直读章、自动触发时有。
  MangaStreamPageOcr? _streamOcr;

  /// Dual-screen companion (claim, snapshot, panel commands); idle while the
  /// companion is not up.
  late final MangaCompanionHook _companion = MangaCompanionHook(
    reader: _MangaCompanionReader(this),
  );

  /// Controller lookup mode adapter (S6, hold L1 / Select; see
  /// `manga_fushi/controller_lookup.part.dart`).
  _MangaControllerLookupTarget? _controllerLookupTarget;
  bool _streamOcrStarting = false;

  /// 漫画朗读（read_aloud.part.dart）：宿主实现、页文字等待者与会话。
  late final _MangaReadAloudSupport _readAloud = _MangaReadAloudSupport(
    this,
    rebuild: () {
      if (mounted) setState(() {});
    },
  );
  bool _streamOcrBusy = false;

  /// 直读识别失败只提示一次（离线 / 源坏了时逐页失败会刷屏）。
  bool _streamOcrFailureNotified = false;

  /// 本次打开阅读器已弹过系统 OCR 引导（BUG-4705）：直读逐页 / 整卷两条路径都
  /// 可能报同一个设备级原因，弹一次就够。
  bool _systemOcrSetupShown = false;

  /// 本次整卷 OCR 实际生效的推理加速状态（BUG-1163：降级必须看得见）。
  MangaOcrAcceleration? _wholeVolumeOcrAcceleration;

  /// 降级提示只弹一次，避免逐页事件刷屏。
  bool _wholeVolumeOcrDegradeNotified = false;

  /// 整卷 OCR 任务归 app 级注册表所有（BUG-2449）；本页只观察。
  /// [_wholeVolumeOcrSubscription] 是观察者订阅，取消它不影响底层任务。
  late final MangaOcrJobRegistry _ocrRegistry;
  MangaOcrRunningJob? _observedOcrJob;
  StreamSubscription<void>? _wholeVolumeOcrSubscription;
  String? _debugOcrHitOrientation;
  String? _debugOcrHitCharacter;
  String? _debugOcrSelectedText;

  /// 最近一次查词的句子与词在句中偏移，喂制卡（[AnkiMiningContext]）。
  String _lastSentence = '';
  int _lastSentenceOffset = 0;

  /// 漫画同一页会混排竖排对白、横排拟声/标题，不能像 EPUB 一样从整页设置
  /// 推导。每次 OCR 命中都从 payload 更新，根弹窗据此左右/上下避让。
  bool _popupVerticalWriting = false;

  @override
  bool get popupVerticalWriting => _popupVerticalWriting;

  /// v92：本页唯一的阅读时钟兼累计器（时长 / OCR 字数 / 页数同一段同一 uid），同
  /// EPUB / PDF 侧。页面不再持有任何会话时长 / 字数 / 页数字段。（守卫
  /// manga_stats_dwell_guard_test 钉死旧的会话累计器 / 停留门形态不得回潮。）
  StudyClock? _studyClock;

  /// 学习计时门（与 PDF 阅读器共用一份判据，[StudyClockRunGate]）：在前台（BUG-892
  /// 切屏暂停）且没被根导航上的路由压住（整页 / 对话框 / 侧板 / 菜单，BUG-3994：此前
  /// 本页只看生命周期，开着整页 SRS / 设置 / 反馈中心也照计）才走。
  late final StudyClockRunGate _studyClockGate = StudyClockRunGate.forClock(
    () => _studyClock,
  );

  /// 计时「开始方式」（与小说共用偏好 `stats_reading_clock_start_mode` 与同一个
  /// [ReaderStudyClockStartGate]）：打开这一卷时定初值——手动 / 翻页后开始 = 先暂停，
  /// 打开即开始 = 照旧。暂停旗的**唯一持有者**是它：[_studyClockGate] 的
  /// `manualPause` 只是它的镜像，所有翻转（手动键 / 快捷键 / 统计侧栏 / 首次翻页
  /// 自动起表）都先改它再推进门。会话内改设置不影响已打开的这一卷。
  late final ReaderStudyClockStartGate _studyClockStartGate;

  /// 空闲门分钟数的订阅源（建时钟时挂上、dispose 摘掉）：设置里改「阅读空闲门」
  /// 运行中即生效，不必重开这一卷（同小说 BUG-2213）。
  PreferencesRepository? _idleTimeoutPrefs;

  /// 页内遮挡（非路由，[StudyCoverTracker] 看不见）的唯一喂点：「屏上没有可读正文」
  /// 的两个旗（[_loadFailed] / [_chapterNotDownloaded]）只在 `setState` 里改，所以在
  /// 这里按 [mangaStudyContentAbsent] 对齐一次即覆盖全部写点，不必逐处记得喂门。
  /// 结论没变时 [StudyClockRunGate.setLocallyCovered] 是 no-op。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _studyClockGate.setLocallyCovered(
      mangaStudyContentAbsent(
        loadFailed: _loadFailed,
        chapterNotDownloaded: _chapterNotDownloaded,
      ),
    );
  }

  /// 「读过」判据的唯一账本（2026-09-06 裁定，三域共用，见
  /// `docs/plans/2026-09-06-read-unit-ledger.md`）：**翻走即计 + 会话覆盖并集**。
  /// 单元 = 页号半开区间——webtoon `[page, page+1)`、spread 模式按当前 entry 覆盖的
  /// 页（单页 `[p, p+1)`、双页 `[p, p+2)`）。离开单元那一刻把其中本会话未覆盖的页
  /// 交给 [_creditPages]；没有停留门（BUG-1761 的 1.5s 到达停留裁定已推翻）、
  /// 没有存档预置（重开这卷续读，存档页是当前单元，翻走时计一次）。
  late final ReadUnitLedger _readLedger = ReadUnitLedger(
    onCredit: _creditPages,
    onRetract: _retractPages,
  );

  /// 不改位置的阅读输入（所有者拍板：缩放 / 平移 / 双击缩放算在读）：只喂空闲门。
  /// 放大后盯着一个跨页拖来拖去、超过空闲阈值也不停表。页内手势由 JS 节流后经
  /// `onMangaUserActivity` 进来（[kMangaActivityReportIntervalMs]），键盘平移在
  /// [_executeReaderInputAction] 里直接调。与 [_noteVisiblePages] 共用同一个
  /// `touch()`，不另立判据。
  void _noteReaderActivity() {
    _studyClock?.touch();
  }

  /// 位置落定：喂空闲门（翻页 / 页内滚动 = 用户输入）并把当前可见页交给账本。
  /// 与当前单元相同的重复落定（webtoon 页内滚动）在账本里是 no-op。
  ///
  /// 先过「开始方式门」再进账本（[arriveReadUnitThroughStartGate]，与小说同一判据）：
  /// 「翻页后开始」下首次向前翻页那一刻先起表、再 arrive，刚翻走的那页才落进新开的段。
  /// 回翻（起点变小）不算；换章（[_settleLeavingChapter] 清了当前单元）与卡片来源
  /// 回看转正常阅读（`reset`）后的第一次落定没有上一单元，也不算。
  void _noteVisiblePages() {
    if (_sourceReviewActive) return;
    _studyClock?.touch();
    final (int start, int end) = _visiblePageRange();
    final bool autoStarted = arriveReadUnitThroughStartGate(
      gate: _studyClockStartGate,
      ledger: _readLedger,
      start: start,
      end: end,
      onAutoStart: () => _studyClockGate.setManualPause(false),
    );
    // 控制条计时键随暂停旗换图标。
    if (autoStarted && mounted) setState(() {});
  }

  /// 当前可见页的页号半开区间：spread 模式取当前 entry 的页（升序、连续），
  /// webtoon 只有真正成为「当前页」的那页。
  (int, int) _visiblePageRange() {
    final bool isWebtoon = _mode.isContinuous;
    if (!isWebtoon && _currentSpread >= 0 && _currentSpread < _spreads.length) {
      final List<int> pages = _spreads[_currentSpread].pageIndices;
      return (pages.first, pages.last + 1);
    }
    return (_currentPage, _currentPage + 1);
  }

  // 密集 OCR 命中层只保留当前 spread；图片页本身全部留在稳定的 lazy strip。
  static const int _kWindowRadius = 0;

  /// 漫画正文的键盘焦点节点（本页唯一持有者）。
  final FocusNode _focusNode = FocusNode(debugLabel: 'mangaKeyboard');

  /// 本页键盘焦点的单一所有者：所有回收走它，判据集中在 [_canOwnMangaFocus]。
  ///
  /// 统一前漫画页**一处焦点回收都没有**（视频页 29 处、阅读器页 28 处），而它同样
  /// 把正文交给原生 WebView 渲染——桌面上用户在漫画 WebView 里点/拖一次，OS 焦点
  /// 就归了 WebView2，整页 `autofocus: true` 只在首帧生效、之后再没有任何路径把
  /// 焦点要回来，方向键翻页从此失效且**无自愈**。
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _focusNode,
    canOwn: _canOwnMangaFocus,
  );

  /// 「漫画正文此刻应当持有键盘」的统一判据。
  bool _canOwnMangaFocus(FocusReclaimCause cause) {
    if (!mounted) return false;
    // 任何原因都不能夺走压在本页上面的路由（设置侧边弹窗 / 章节列表 / 看图）的
    // 焦点：设置面板每改一项都会整窗重载 → contentReady，早先只有 appResumed
    // 查这一条，于是焦点被收回正文、面板里的 Esc 与方向键全部失效。词典弹窗是
    // 原生 WebView 而非路由，不受此限。
    final ModalRoute<Object?>? owner = ModalRoute.of(context);
    if (owner != null && !owner.isCurrent) return false;
    switch (cause) {
      // 与阅读器**相反**：阅读器在词典弹窗可见时让位（弹窗自持焦点，BUG-136），
      // 漫画不能让——[MangaFushiPage.inputActionForShortcut] 规定弹窗可见时左右键
      // 仍要「关弹窗并翻页」、Escape 要关弹窗，这些键必须抵达 [_handleReaderKey]。
      // 词典弹窗是纯原生 WebView、没有 Flutter 焦点节点，不主动收回就全部落空。
      case FocusReclaimCause.popupRendered:
        return isDictionaryShown;
      case FocusReclaimCause.gesture:
      case FocusReclaimCause.popupDismissed:
      case FocusReclaimCause.contentReady:
      case FocusReclaimCause.overlayClosed:
      case FocusReclaimCause.surfaceRemounted:
      // 本页顶部 chrome（页码 + 阅读模式切换）是常驻的，不参与焦点遍历，
      // 显隐后重新确认焦点仍在正文即可。
      case FocusReclaimCause.chromeToggled:
        return true;
      // 回前台是全局生命周期回调，本页上方可能压着全屏看图路由 / 对话框；
      // 此时抢焦点会夺走它们的键盘（Never break userspace）。
      case FocusReclaimCause.appResumed:
        return true;
    }
  }

  @override
  void initState() {
    super.initState();
    _ocrRegistry = ref.read(mangaOcrJobRegistryProvider);
    _ocrRegistryChanges = _ocrRegistry.changes.listen(
      (_) => _syncVolumeOcrJob(),
    );
    _pageNotifier.addListener(_onReaderPageChanged);
    _panelNavigationPrefs = appModelNoUpdate.prefsRepo
      ..addListener(_onPanelNavigationPrefChanged);
    _panelNavigationWasOn = appModelNoUpdate.mangaPanelNavigation;
    _attachControllerLookup();
    _volumeKeyPagingController = MangaVolumeKeyPagingController(
      onPrevious: () => _executeReaderInputAction(
        MangaReaderInputAction.previous,
        source: _MangaReaderInputSource.volumeKey,
      ),
      onNext: () => _executeReaderInputAction(
        MangaReaderInputAction.next,
        source: _MangaReaderInputSource.volumeKey,
      ),
    );
    _chrome.addListener(_onChromeChanged);
    _studyClockStartGate = ReaderStudyClockStartGate(
      appModelNoUpdate.readerStudyClockStartMode,
    );
    _studyClockGate.setManualPause(_studyClockStartGate.manualPause);
    WidgetsBinding.instance.addObserver(this);
    // 桌面控制通道（`fushi_cli reader ...`）的遥控面；dispose 注销。
    readerSessionRemotes.register(_sessionRemote);
    if (Platform.isWindows || Platform.isLinux) {
      windowManager.addListener(this);
    }
    if (desktopWindowFullscreenSupported) {
      unawaited(_readInitialFullscreenState());
    }
    // 进程退出兜底：把未落盘的页码 + 学习段 flush 掉（与 EPUB/PDF 阅读器同纪律）。
    ExitFlushRegistry.instance.register(_flushForExit);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadBook());
    // TODO-2936：应用「漫画」媒体类型 / 本书 book 级的 Profile 绑定（与 EPUB/
    // 视频阅读器同范式：非致命、与开书链并行；漫画的 bookKey 就是 Profile 的
    // book 级 entryKey，见 book_format_convert.dart 的身份说明）。
    unawaited(_resolveAndApplyMangaProfile());
  }

  /// 解析并应用 Profile 绑定（逐叶子：作品 > 'manga' 媒体类型 > 语言 > 默认组合）。
  ///
  /// 漫画与 EPUB 共用 `epub_books` 表，语言取该行的 `language` 列。**注意当前它
  /// 对漫画基本恒为 NULL**：`manga_importer` 的插入不带 language（CBZ / 图片包
  /// 没有任何语言声明可读，PDF 也没有稳定的 `dc:language` 对应物），只有用户手动
  /// 指定过的行才有值。通道在此接通，值有没有是数据侧的事——恒 NULL 时语言级整级
  /// 跳过，行为与接通前逐字节一致。
  Future<void> _resolveAndApplyMangaProfile() async {
    String? languageTag;
    try {
      languageTag = (await appModel.database.getEpubBook(
        widget.bookKey,
      ))?.language;
    } catch (e, st) {
      debugPrint('[MangaFushi] 读内容语言失败（非致命，退回媒体类型绑定）: $e\n$st');
    }
    await ref
        .read(profileViewModelProvider.notifier)
        .enterWorkSession(
          owner: this,
          bookUid: widget.bookKey,
          languageTag: languageTag,
          mediaType: ProfileMediaKind.manga,
        );
  }

  SourceReviewSession? _sourceReviewSession;
  bool _reviewContinued = false;
  bool _sourceLocatorApplied = false;
  bool _disposedDuringSourceReview = false;
  bool get _sourceReviewActive =>
      _disposedDuringSourceReview ||
      (_sourceReviewSession?.isReview ??
          (widget.sourceReview != null && !_reviewContinued));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _studyClockGate.attach(ModalRoute.of(context));
    _syncCompanionClaim();
    // 系统「减弱动态效果」/ 墨水屏主题切换要立即传到 WebView（翻页动画降成无）。
    final bool motionEnabled = pageTurnMotionEnabledOf(context, eink: false);
    if (motionEnabled != _motionEnabled) {
      _motionEnabled = motionEnabled;
      unawaited(_pushPageAnimationToJs());
    }
    final SourceReviewSession? session = SourceReviewScope.maybeOf(context);
    if (identical(session, _sourceReviewSession)) return;
    _sourceReviewSession?.removeListener(_onSourceReviewChanged);
    _sourceReviewSession = session;
    session?.addListener(_onSourceReviewChanged);
  }

  void _onSourceReviewChanged() {
    if (!mounted || _sourceReviewActive || _reviewContinued) return;
    _reviewContinued = true;
    _progressDebounce?.cancel();
    _readLedger.reset();
    if (_bookRow != null && _payload != null) {
      _ensureStudyClock(appModel.database);
      _noteVisiblePages();
    }
    _lastSavedPage = -1;
    unawaited(_continueSourceReading());
    setState(() {});
  }

  /// 来源回看结束、转为正常阅读：把正在看的这一章记成书架的当前章，再落一次进度。两步各自是
  /// 一次导航边界（[guardMangaChapterNavigation]）：章已被源刷新移出章表时选章失败、给提示，
  /// 进度照样落。
  Future<void> _continueSourceReading() async {
    final OnlineMangaLibraryService? service = _shelfLibraryService;
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (service != null &&
        entry != null &&
        _shelfChapterIndex >= 0 &&
        _shelfChapterIndex < entry.chapters.length) {
      final String chapterKey = entry.chapters[_shelfChapterIndex].key;
      await guardMangaChapterNavigation(
        'continueSourceReading',
        () => service.selectChapter(
          bookKey: widget.bookKey,
          entry: entry,
          chapterKey: chapterKey,
        ),
        mounted: () => mounted,
      );
    }
    await guardMangaChapterNavigation(
      'continueSourceReading.flush',
      _flushPosition,
      mounted: () => mounted,
    );
  }

  @override
  void dispose() {
    unawaited(_progressSession?.close());
    unawaited(_chapterSession?.close());
    _pageFitter.dispose();
    _upscale?.dispose();
    _upscale = null;
    _menuDismiss.detach();
    _readAloud.dispose();
    // 反馈 kEFPY4cuKZ：离开这部作品 = 撤掉它的作品级配置覆盖层。
    WorkProfileScope.instance.leave(this);
    _pageCurlDrag = null;
    _pageCurl?.dispose();
    _pageCurl = null;
    _panelNavigationPrefs?.removeListener(_onPanelNavigationPrefChanged);
    _panelNavigationPrefs = null;
    _panelGeneration++;
    _panelPrewarmer.dispose();
    _panelCursor.reset();
    _panelResults.clear();
    // ONNX session 每本书新建一份（模型 9 MB 级），不关就是每开一本书泄漏一份。
    // dispose 是同步的，这里只能 fire-and-forget，失败不该阻断关书。还在建的那份
    // 落地后由槽自己关掉。
    unawaited(
      _panelDetectorSlot.close().catchError((Object error, StackTrace stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.panelDetectorClose',
          error,
          stack,
        );
      }),
    );
    readerSessionRemotes.unregister(_sessionRemote);
    _detachControllerLookup();
    _companion.dispose();
    _disposedDuringSourceReview = _sourceReviewActive;
    _sourceReviewSession?.removeListener(_onSourceReviewChanged);
    if (Platform.isWindows || Platform.isLinux) {
      windowManager.removeListener(this);
    }
    if (_ownsWindowFullscreen) {
      _ownsWindowFullscreen = false;
      unawaited(_restoreOwnedFullscreenAfterDispose());
    }
    // 交还音量键所有权：必须早于其它拆栈，且无条件执行。
    _volumeKeyPagingController.dispose();
    ExitFlushRegistry.instance.unregister(_flushForExit);
    WidgetsBinding.instance.removeObserver(this);
    // 加载中的窗口必须以明确状态收尾：否则 _loadInitialWindow 会挂满 10s 超时，
    // 再从 unawaited 调用点抛出未捕获异步异常（BUG-1171）。
    _windowGate.abandon();
    _loadedDocument.invalidate();
    _progressDebounce?.cancel();
    unawaited(_downloadWatch?.cancel());
    _downloadWatch = null;
    _dictionaryTurnDismissTimer?.cancel();
    _jumpHistoryAutoHideOrNull?.dispose();
    _jumpHistoryPrefsOrNull?.dispose();
    // BUG-2449：这里只是不再观察；整卷 OCR 任务归注册表所有，退出页面照跑。
    unawaited(_wholeVolumeOcrSubscription?.cancel());
    _wholeVolumeOcrSubscription = null;
    _observedOcrJob = null;
    unawaited(_ocrRegistryChanges?.cancel());
    _ocrRegistryChanges = null;
    _closeStreamOcr();
    final MangaReaderSession? pageSession = _pageSession;
    _pageSession = null;
    // 在线 OCR 靠这个会话取页图：任务还在跑就由注册表在任务结束时关。
    if (pageSession != null && !_sessionHeldByOcrJob(pageSession)) {
      unawaited(_closePageSession(pageSession));
    }
    // 崩溃 / 异常拆栈的兜底（正常退出走 onSourcePagePop 的 await 路径）：dispose
    // 是同步的，这里**一笔 DB 写都不许发起**——无人 await 的事务与随后的
    // `db.close()` 互等。关书不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），
    // detach 只停表，攒下的写和最后的位置一起交给退出汇合点统一 await。
    // 时钟为空 = 本页从没开始计时，整段跳过。
    _studyClockGate.dispose();
    _idleTimeoutPrefs?.removeListener(_syncStudyClockIdleTimeout);
    _idleTimeoutPrefs = null;
    _studyClock?.detach();
    ExitFlushRegistry.instance.defer(_flushPosition);
    // 异常拆栈兜底（正常退出已在 onSourcePagePop 收掉）：只推已排队的进度，
    // 不 await 网络。
    _closeKavitaMangaSync();
    _pageNotifier.dispose();
    _chrome
      ..removeListener(_onChromeChanged)
      ..dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onChromeChanged() {
    if (mounted) setState(() {});
  }

  /// 固定态下正文 WebView 顶部让出的高度（0 = 全出血）。所有 JS→Flutter 的
  /// 视口坐标（查词选区 / 右键菜单锚点）都加这个偏移；顶栏自己按同一个
  /// `MediaQuery.padding.top` 画，两边同源。
  double get _chromeTopInset => mangaChromeTopInset(
    floating: _chromeFloating,
    chromeVisible: _chromeVisible,
    statusBarInset: MediaQuery.paddingOf(context).top,
  );

  /// 固定态下正文 WebView 底部让出的高度（0 = 全出血）。与 [_chromeTopInset] 同源
  /// 同构。只有一页的书没有滑块，但底部悬浮工具栏照画，让位量不变（滑块那一行
  /// 留空，工具栏不跳位）。
  double get _chromeBottomInset => mangaChromeBottomInset(
    floating: _chromeFloating,
    chromeVisible: _chromeVisible,
    contentReady: _chromeContentReady,
    gestureInset: MediaQuery.paddingOf(context).bottom,
  );

  /// 悬浮态：正文中央空白点击在「唤出」与「收起」间切换（EPUB 阅读器同款，用户
  /// 2026-09-14 拍板的统一口径：**点击是唯一的开关**，鼠标移动不唤出、唤出后也不
  /// 自动收起，移动端单击同为开 / 关）。固定态 / 界面已隐藏（M 键）时仍是 no-op。
  void _toggleFloatingChrome() {
    if (!_chromeFloating || !_chromeVisible) return;
    if (_chrome.transientVisible) {
      _chrome.hideTransient();
    } else {
      _chrome.showTransient();
    }
  }

  /// 「滚动收起界面」（JS `onMangaReaderHide`）：落点见 [mangaScrollHideEffect]——
  /// 悬浮态只收临时底栏，不碰 M 键的持久隐藏（反馈 Yh8ukM6J_i）。
  void _onReaderScrollHide(bool hide) {
    switch (mangaScrollHideEffect(
      floating: _chromeFloating,
      chromeVisible: _chromeVisible,
      hide: hide,
    )) {
      case MangaScrollHideEffect.none:
        return;
      case MangaScrollHideEffect.hideTransient:
        _chrome.hideTransient();
      case MangaScrollHideEffect.togglePersistent:
        _toggleMangaChrome();
    }
  }

  Future<void> _readInitialFullscreenState() async {
    final bool? fullscreen = await readDesktopWindowFullscreen();
    if (!mounted || fullscreen == null || fullscreen == _isWindowFullscreen) {
      return;
    }
    setState(() => _isWindowFullscreen = fullscreen);
  }

  Future<void> _changeMangaFullscreen({bool? requested}) async {
    if (!desktopWindowFullscreenSupported || _fullscreenTransitioning) return;
    _fullscreenTransitioning = true;
    try {
      final bool fullscreen =
          requested ??
          !((await readDesktopWindowFullscreen()) ?? _isWindowFullscreen);
      if (!mounted) return;
      // Claim ownership before the native transition starts. If the route is
      // removed while the platform call is in flight, dispose can still issue
      // the matching exit instead of leaking a borderless fullscreen window.
      if (fullscreen) {
        _ownsWindowFullscreen = true;
      }
      final bool? applied = await setDesktopWindowFullscreen(fullscreen);
      if (!mounted) {
        if (fullscreen && _ownsWindowFullscreen) {
          _ownsWindowFullscreen = false;
          await _restoreOwnedFullscreenAfterDispose();
        }
        return;
      }
      if (applied == null) {
        if (fullscreen) _ownsWindowFullscreen = false;
        return;
      }
      _ownsWindowFullscreen = applied;
      if (_isWindowFullscreen != applied) {
        setState(() => _isWindowFullscreen = applied);
      }
    } finally {
      _fullscreenTransitioning = false;
    }
  }

  Future<void> _setMangaFullscreen(bool fullscreen) =>
      _changeMangaFullscreen(requested: fullscreen);

  Future<void> _toggleMangaFullscreen() => _changeMangaFullscreen();

  /// 「返回上一级」在漫画页的一级：全屏中先退全屏，返回 true 吞掉这次返回。
  ///
  /// 判据不再只认 [_ownsWindowFullscreen]（「这次全屏是我进的」）：用户用快捷键
  /// （默认 F11）进的全屏不会置那个标志，可他眼里那和按全屏按钮进的是同一个全屏，
  /// Esc 都该先把它退掉，而不是连人带全屏一起退出漫画。所有权标志仍然保留——它管的是
  /// 另一件事（页面在 native 往返途中被拆掉时由谁负责把全屏还回去）。
  ///
  /// 非全屏时只多读一次窗口状态，随后照常退页。
  Future<bool> _exitOwnedFullscreenBeforePop() async {
    if (!_ownsWindowFullscreen &&
        (await readDesktopWindowFullscreen()) != true) {
      return false;
    }
    if (!mounted) return false;
    await _setMangaFullscreen(false);
    return true;
  }

  Future<void> _restoreOwnedFullscreenAfterDispose() async {
    await setDesktopWindowFullscreen(false);
  }

  @override
  void onWindowEnterFullScreen() {
    if (!mounted || _isWindowFullscreen) return;
    setState(() => _isWindowFullscreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    _ownsWindowFullscreen = false;
    if (!mounted || !_isWindowFullscreen) return;
    setState(() => _isWindowFullscreen = false);
  }

  Future<void> _closePageSession(MangaReaderSession session) async {
    await session.close();
  }

  bool _sessionHeldByOcrJob(MangaReaderSession session) =>
      _ocrRegistry.running(widget.bookKey)?.ownsSession(session) ?? false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 朗读是音频播放，按「画面是否可见」暂停（inactive 不停），与学习计时的
    // 判据不同，不能并进下面的分支。
    _readAloud.onAppLifecycleChanged(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      // 切屏 / 进后台自动暂停阅读计时（BUG-892）：stop 先结算部分窗口再封段落库。
      _studyClockGate.setLifecycleStopped(true);
      unawaited(_flushPosition());
    } else if (state == AppLifecycleState.resumed) {
      // BUG-892 同款纪律：start() 只重锚 tick 起点并开新段，后台时长不会被计入。
      // 仍被路由盖着时不续表（BUG-3994）。
      _studyClockGate.setLifecycleStopped(false);
      // OS 层焦点丢失后 Flutter 不保证归还到原节点：切窗回来若不收回，翻页键全死。
      _focusOwnership.reclaim(FocusReclaimCause.appResumed);
    }
  }

  @override
  Future<void> onSourcePagePop() async {
    // 有声漫画退出即停（默认）/ 后台续播（可选），与小说阅读器同一开关。放在第一个
    // await 之前：书架迷你条从首帧就见空会话，不闪播放条（TODO-831）。
    _readAloud.stopAudioUnlessBackground('MangaFushiPage.popStopAudio');
    if (_ownsWindowFullscreen) {
      await _setMangaFullscreen(false);
    }
    // 关书不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），只落盘 + 停表。
    // 返回书架的正常路径：await 落盘，保证书架 recency/进度立刻正确。
    await _flushPosition();
    await _studyClock?.stop();
    // Kavita：位置已落库并转发，这里限时 flush 后释放（不 await 网络）。
    _closeKavitaMangaSync();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // 旋转/窗口尺寸变化：自动布局可能在单页↔双页间翻转。didChangeMetrics 触发时
    // MediaQuery 可能尚未反映新尺寸，推迟到帧后再解析；只有解析结果真变才重建。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_applySpreadLayoutIfChanged());
    });
  }

  /// 若视口/偏好解析出的布局与当前生效布局不同，重建 spread 序列并保持当前页。
  Future<void> _applySpreadLayoutIfChanged() async {
    final MokuroPayload? payload = _payload;
    if (payload == null || _mode != MangaReadingMode.spread) return;
    final MangaPageLayout layout = _resolveLayout(_mode);
    // 横屏双页时半开 / 展平不改变单双页，但铰链缝变了也要重挂文档。
    if (layout == _pageLayout &&
        _resolveSpreadGutter(layout) == _spreadGutterPx) {
      return;
    }
    await _rebuildSpreadsPreservingPage(payload);
  }

  /// 以新布局重建 spread 序列：保持当前 spread 首页所在页，重挂窗口文档并
  /// 落一次进度（sectionIndex 仍是 spread 首页页码，语义不变）。
  Future<void> _rebuildSpreadsPreservingPage(MokuroPayload payload) async {
    final int currentPage = MangaFushiPage.firstPageOfSpread(
      _spreads,
      _currentSpread,
    );
    // 单页→双页（旋转 / 切双页）：以此刻聚焦的那页定位配对，它做一对的前页
    // （阅读方向上先读的那侧：右开本在右、左开本在左），而不是按全卷奇偶把它
    // 配到后页、画面跳成「上一页 + 这页」（反馈 haetN22fJI）。
    if (_pageLayout == MangaPageLayout.single &&
        _resolveLayout(_mode) == MangaPageLayout.double) {
      _spreadAnchorPage = mangaSpreadAnchorLeading(
        currentPage,
        pageCount: payload.images.length,
        spreadOffset: _spreadOffset,
        soloPages: _soloPagesFor(payload),
      );
    }
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, _mode);
    // 同一页换单元边界（单页↔双页）不是翻页：下一次 arrive 只替换边界、不结算。
    _readLedger.rebaseOnNextArrive();
    setState(() {
      _spreads = spreads;
      _currentSpread = MangaFushiPage.spreadIndexForPage(spreads, currentPage);
      _currentPage = MangaFushiPage.firstPageOfSpread(spreads, _currentSpread);
    });
    _pageNotifier.value = _currentPage;
    await _loadInitialWindow();
    _updateCurrentPageImagePath();
    _recordProgress();
  }

  /// 页内菜单切换布局偏好（自动/单页/双页；运行时状态，不落库）。
  Future<void> _setSpreadPreference(MangaSpreadPreference preference) async {
    if (preference == _spreadPreference) return;
    setState(() => _spreadPreference = preference);
    unawaited(appModel.setMangaSpreadPreference(preference.key));
    final MokuroPayload? payload = _payload;
    if (payload == null || _mode != MangaReadingMode.spread) return;
    if (_resolveLayout(_mode) != _pageLayout) {
      await _rebuildSpreadsPreservingPage(payload);
    }
  }

  // ── 加载 / 恢复 ───────────────────────────────────────────────────────

  Future<void> _loadBook() async {
    final FushiDatabase db = appModel.database;
    final EpubBookRow? row = await db.getEpubBook(widget.bookKey);
    if (!mounted) return;
    if (row == null) {
      // 书架行不存在：以前静默置失败，反馈里只有「打不开」而日志空白（PcMiHjNbaB）。
      ErrorLogService.instance.log(
        'MangaFushiPage.load',
        StateError('manga shelf row missing: bookKey=${widget.bookKey}'),
        StackTrace.current,
      );
      _presentLoadFailure();
      return;
    }
    _bookmarkBookUid = row.uid.isEmpty ? null : row.uid;
    unawaited(_reloadBookmarks());
    final OnlineMangaLibraryEntry? onlineEntry =
        OnlineMangaLibraryEntry.tryParse(row.sourceMetadata);
    if (onlineEntry != null) {
      await _loadOnlineBookFromShelf(row, onlineEntry);
      return;
    }
    // 存储契约（与 PDF 同构）：extractDir/epubPath 指向 manga.json；页图在
    // 同目录的 images/ 下（manga.json 里的 url 是 images/ 内正斜杠相对路径）。
    await _loadLocalPayload(
      row: row,
      mangaJsonPath: p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        row.epubPath,
      ),
      initialPage: widget.initialPage,
    );
  }

  /// 从一份本地 `manga.json + images/` 装载正文。
  ///
  /// 本地导入卷与**已下载的在线章**共用这一条：后者的章目录就是同一个形状
  /// （设计稿 2026-09-12 §2.1），阅读器不再有第二条「在线」装载路径。[row] 是要挂到
  /// [_bookRow] 上的行——在线章传的是 `extractDir` 改成章目录的副本，整卷 OCR
  /// 接回、缓存恢复、卡图路径都据此定位。
  ///
  /// [initialPage] 非空 = 调用方已定好起始页（在线章按它那一章的进度算好）；null = 本地
  /// 卷，按它唯一那一章（[kLocalVolumeChapterKey]）的进度恢复。
  ///
  /// [preparsed]：调用方已读并解析过这份 `manga.json`（已下载判据的产物），直接用，
  /// 不再读盘解析第二遍。
  Future<void> _loadLocalPayload({
    required EpubBookRow row,
    required String mangaJsonPath,
    int? initialPage,
    MokuroPayload? preparsed,
  }) async {
    // 锚点是页索引，只对当前这一卷有效。
    _spreadAnchorPage = -1;
    // 朗读的页号同理：换章 / 重载正文即停。
    _readAloud._onChapterReset();
    final File jsonFile = File(mangaJsonPath);
    if (preparsed == null && !jsonFile.existsSync()) {
      ErrorLogService.instance.log(
        'MangaFushiPage.load',
        StateError(
          'manga.json missing: bookKey=${row.bookKey} '
          'extractDir=${rootRegistry.tryResolveNullable(row.extractDir)} '
          'path=$mangaJsonPath',
        ),
        StackTrace.current,
      );
      _presentLoadFailure(row: row);
      return;
    }
    final String imagesDir = p.join(p.dirname(mangaJsonPath), 'images');

    // 大书的 manga.json 解析下放 isolate（不卡 UI）；与 OCR 任务登记处共用同一个
    // 顶层函数（闭包只捕获字符串，恒可发送，见 manga_json_writeback.dart）。
    MokuroPayload payload =
        preparsed ?? await parseMangaJsonOffUi(await jsonFile.readAsString());
    // 由 PDF 转来、还没提取过文字层的卷（加这一步之前导入的）：开书时补一次。
    // 判据先看内存里的版本号，只有确实要补才碰 PDFium。
    if (payload.pdfTextLayerVersion == null &&
        File(
          p.join(p.dirname(mangaJsonPath), PdfImporter.kPdfFileName),
        ).existsSync()) {
      payload =
          await MangaPdfTextLayer.ensure(p.dirname(mangaJsonPath)) ?? payload;
    }
    if (!mounted) return;
    await _presentPayload(
      row: row,
      payload: payload,
      imagesDir: imagesDir,
      openSession: (List<String> relativePagePaths) => LocalMangaPageProvider(
        imagesRoot: Directory(imagesDir),
        relativePaths: relativePagePaths,
      ).open(),
      initialPage: initialPage,
    );
  }

  /// 把一份已解析的 [payload] 装进阅读器：偏好 / 覆盖 / 阅读模式 / 进度恢复 / 页会话
  /// 挂接。本地卷、已下载的在线章（[_loadLocalPayload]）与在线直读章
  /// （[_openStreamingChapter]）共用这一条，只有页会话来源不同。
  ///
  /// [streaming] = 在线直读：阅读器内不触发、不接回任何 OCR（设计稿 2026-09-12
  /// §1.2 / §1.3 仍有效；OCR 只对下载完成的章在阅读器外起）。
  Future<void> _presentPayload({
    required EpubBookRow row,
    required MokuroPayload payload,
    required String imagesDir,
    required Future<MangaReaderSession> Function(List<String> relativePagePaths)
    openSession,
    int? initialPage,
    bool streaming = false,
  }) async {
    final FushiDatabase db = appModel.database;
    _spreadPreference = MangaSpreadPreferenceKey.fromKey(
      appModel.mangaSpreadPreference,
    );
    _spreadDirection = appModel.mangaReadingDirection == 'ltr' ? 'ltr' : 'rtl';
    _zoomPercent = appModel.mangaZoomPercent.clamp(
      kMangaZoomMinPercent,
      kMangaZoomMaxPercent,
    );
    _zoomSensitivity = appModel.mangaZoomSensitivity.clamp(
      kMangaZoomSensitivityMin,
      kMangaZoomSensitivityMax,
    );
    _readPageTurnPreferences();
    _widePageSolo = appModel.mangaWidePageSolo;
    _chromeFloating = appModel.mangaChromeFloating;
    _applyVolumeKeyPaging(appModel.mangaVolumeKeyPaging);
    MangaReaderPreferences readerPreferences = appModel.mangaReaderPreferences;
    // 这本书的覆盖里是否**显式**定过阅读模式（含「自动」）：定过就压过旧列。
    bool readerOverrideHasMode = false;
    bool hasFullscreenOverride = false;
    bool hasKeepScreenOnOverride = false;
    if (row.uid.isNotEmpty) {
      try {
        final MangaReaderOverrideRow? override = await db
            .getMangaReaderOverride(row.uid);
        if (override != null && !override.deleted) {
          final Object? decoded = jsonDecode(override.overridesJson);
          if (decoded is Map) {
            hasFullscreenOverride = decoded['fullscreen'] is bool;
            hasKeepScreenOnOverride = decoded['keepScreenOn'] is bool;
            readerOverrideHasMode =
                decoded.containsKey('mode') || decoded.containsKey('autoMode');
            readerPreferences = MangaReaderPreferences.resolve(
              readerPreferences,
              decoded.cast<String, Object?>(),
            );
          }
        }
      } on Object catch (error, stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.readerOverride',
          error,
          stack,
        );
      }
    }
    _readerPreferences = readerPreferences;
    // 全局值是默认，本书覆盖（快捷设置「错开一页」）压过它。
    _spreadOffset = readerPreferences.spreadOffset >= 1 ? 1 : 0;
    try {
      // 没有本书覆盖时不碰 wakelock：openMedia 已按全局「保持屏幕常亮」设好，漫画
      // 默认值（true）不能把用户全局关掉的常亮再打开。
      if (hasKeepScreenOnOverride) {
        // 永不抛错：wakelock 失败（Linux 无 ScreenSaver D-Bus 服务）不能连带跳过下面的全屏恢复。
        await setScreenWakelock(
          enable: readerPreferences.keepScreenOn,
          source: 'manga restore',
        );
      }
      if (hasFullscreenOverride && desktopWindowFullscreenSupported) {
        await _setMangaFullscreen(readerPreferences.fullscreen);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.restoreDevicePreferences',
        error,
        stack,
      );
    }
    if (!mounted) return;
    _showOcrBoxes = readerPreferences.showOcrBoxes;
    _spreadDirection = readerPreferences.direction == 'ltr' ? 'ltr' : 'rtl';
    _zoomPercent = readerPreferences.zoomStart.clamp(
      kMangaZoomMinPercent,
      kMangaZoomMaxPercent,
    );
    _applyVolumeKeyPaging(
      readerPreferences.volumeKeys,
      invertDirection: readerPreferences.invertVolumeKeys,
    );

    // 阅读模式优先级：每作品覆盖 > 旧列 `epub_books.manga_reading_mode` > 全局
    // （autoMode 时按页图长宽比中位数自动判定）。
    //
    // 旧列不能排在覆盖之前：v112 迁移恰恰给「用过旧模式切换按钮」的书写了覆盖行，
    // 若旧列压制覆盖，用户在新面板里选 pagedVertical / webtoonGaps 会写进覆盖却
    // 仍按旧列的 spread/webtoon 渲染——设置看起来没生效。旧列保留为回退，降级回
    // 旧版本照样能读。
    final MangaReadingMode mode = MangaFushiPage.resolveReaderMode(
      preferences: readerPreferences,
      payload: payload,
      hasModeOverride: readerOverrideHasMode,
      legacyMode: row.mangaReadingMode,
    );
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, mode);
    final List<String> relativePagePaths = payload.images
        .map(
          (MokuroImage image) =>
              MangaFushiPage.mangaImageRelativePath(image.url),
        )
        .toList(growable: false);
    final MangaReaderSession localPageSession = await openSession(
      relativePagePaths,
    );
    if (!mounted) {
      await localPageSession.close();
      return;
    }

    // 恢复进度：sectionIndex = 0-based 页码；webtoon 的页内 fraction 从 charOffset
    // （千分比 0..1000）换算回来。键 = 书行 uid（行在手直接取）。
    _bookUid = row.uid.isEmpty ? null : row.uid;
    int restoredPage = 0;
    double restoredFraction = 0;
    // 单章作品的书级进度（它唯一那一章的状态）既是恢复来源，也是进度会话的基线（指定
    // 起始页时同样要读：会话得知道库里原本是什么，才能裁决之后的写入与外部落地）。
    // 章节式作品没有书级进度，起始页由开章方按那一章的状态带来（[initialPage]）。
    final String? bookUid = _bookUid;
    final BookProgressShape shape = row.progressShape;
    final bool bookLevel = bookUid != null && shape.hasBookLevel;
    ReaderPosition? saved;
    if (bookLevel) {
      try {
        saved = await ReaderProgressStore(db).findByBookUid(bookUid);
      } catch (e, stack) {
        ErrorLogService.instance.log('MangaFushiPage.restore', e, stack);
      }
      if (!mounted) return;
    }
    _openProgressSession(db, bookLevel ? bookUid : null, shape, saved);
    if (initialPage != null) {
      restoredPage = initialPage.clamp(
        0,
        math.max(0, payload.images.length - 1),
      );
    } else if (saved != null &&
        saved.sectionIndex >= 0 &&
        saved.sectionIndex < payload.images.length) {
      restoredPage = saved.sectionIndex;
      if (mode.isContinuous) {
        restoredFraction = MangaFushiPage.charOffsetToWebtoonFraction(
          saved.charOffset,
        );
      }
    }
    if (!_sourceLocatorApplied && widget.sourceReview?.pageIndex != null) {
      restoredPage = widget.sourceReview!.pageIndex!;
      if (restoredPage >= payload.images.length) {
        await localPageSession.close();
        if (!mounted) return;
        _presentLoadFailure();
        return;
      }
      restoredFraction = 0;
      _sourceLocatorApplied = true;
    }

    _ensureStudyClock(db);
    // 同一 State 内换章 = 页号坐标系重用（新章页号从 0 起）：先结算离开的旧章
    // 末页（翻走即计），再清并集；首次打开是 no-op。
    _settleLeavingChapter();

    final int restoredSpread = MangaFushiPage.restoreSpreadFromProgress(
      spreads,
      restoredPage,
    );
    final MangaReaderSession? previousLocalPageSession = _pageSession;
    // 换章：上一章直读识别的页图目录随会话一起关，识别器先停。
    _closeStreamOcr();
    _viewportOcrPages = null;
    _volumeOcrQueued = false;
    _volumeOcrNoEngine = false;
    _pageSession = localPageSession;
    _pageSessionGeneration = ++_pageSessionGenerationCounter;
    _pageScope = MangaFushiPage.mangaPageScope(imagesDir);
    _syncUpscale(force: true);
    _localPageIndices = <String, int>{
      for (int index = 0; index < relativePagePaths.length; index++)
        _localPageKey(relativePagePaths[index]): index,
    };
    if (previousLocalPageSession != null &&
        !_sessionHeldByOcrJob(previousLocalPageSession)) {
      unawaited(previousLocalPageSession.close());
    }
    unawaited(_downloadWatch?.cancel());
    _downloadWatch = null;
    setState(() {
      _bookRow = row;
      _imagesDir = imagesDir;
      _payload = payload;
      // PDF 文字层块不算识别结果（见 mangaVolumeOcrSettled）。
      _volumeOcrSettled = mangaVolumeOcrSettled(payload);
      _volumeOcrRelayoutCandidate = isMangaOcrRelayoutCandidate(payload.ocr);
      _mode = mode;
      _spreads = spreads;
      _currentSpread = restoredSpread;
      _currentPage = MangaFushiPage.firstPageOfSpread(spreads, restoredSpread);
      _currentFraction = restoredFraction;
      _lastSavedPage = saved != null ? restoredPage : -1;
      _lastSavedFraction = saved != null ? restoredFraction : -1;
      _chapterNotDownloaded = false;
      _streamingChapter = streaming;
      _loadFailed = false;
    });
    _resetPanelNavigation();
    _prewarmPanels();
    _pageNotifier.value = _currentPage;
    // A chapter switch can land on the same page index (no notifier event).
    _syncCompanionClaim();
    _companion.publishNow();
    // 首屏页成为当前单元：开书直接停在恢复位置时不会再有 _recordProgress，
    // 翻走时才入账（存档页不预置，续读也计一次）。
    _noteVisiblePages();
    // 本卷的漫画有声正在后台播（退出阅读器继续听、再回来）：接回当宿主。
    _readAloud.attachActiveAudio();
    // 换章 = 同一个 WebView 换正文。首次打开由 onWebViewCreated 装首窗；换章时
    // WebView 一直挂在树上、那条回调不会再来，必须在这里按新 payload 重装窗口
    // 文档——否则屏上留着旧章文档，只有页码 / OCR 层跟着变成新章（跨章后「只有
    // 第一页更新了」）。调用方（换章落末页）随后在新文档上 translate，所以要 await。
    if (_controller != null) await _loadInitialWindow();
    if (!mounted) return;
    // 在线直读章没有章目录可供整卷 OCR 读写：缓存恢复、任务接回、整卷识别全部
    // 跳过，改由页级识别从读者当前页起边看边识别。
    if (streaming) {
      unawaited(_maybeStartStreamingOcr());
      return;
    }
    // A cancelled/background task intentionally does not replace manga.json,
    // but every atomic page cache is already safe to use. Restore those pages
    // after the first paint so opening a large book stays fast and both local
    // ONNX and Lens results remain queryable across reader restarts.
    unawaited(
      _recoverIncrementalOcrCache(
        rootRegistry.localPathOrEmpty(row.extractDir),
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath),
        payload,
      ),
    );
    _reattachRunningOcrJob(rootRegistry.localPathOrEmpty(row.extractDir));
    unawaited(_maybeStartVolumeOcr());
  }

  Future<void> _loadOnlineBookFromShelf(
    EpubBookRow row,
    OnlineMangaLibraryEntry entry,
  ) async {
    try {
      final OnlineMangaLibraryService service = appModel
          .onlineMangaLibraryService(entry.runtime);
      // 书签跳转按章键点名：章下标会随源更新漂移，按键找；找不到就当没点名，
      // 起始页也作废（它属于那一章）。
      final String? requestedKey = widget.initialChapterKey;
      final int keyedIndex = requestedKey == null
          ? -1
          : entry.indexOfChapterKey(requestedKey);
      final int? explicitPage = requestedKey != null && keyedIndex < 0
          ? null
          : widget.initialPage;
      int chapterIndex = mangaReaderOpenChapterIndex(
        entry,
        await appModel.database.getMangaChapterStates(row.uid),
        requested: keyedIndex >= 0 ? keyedIndex : widget.initialChapterIndex,
        target: MangaResumeTargetKey.fromKey(appModel.mangaResumeTarget),
      );
      if (!_sourceLocatorApplied &&
          widget.sourceReview != null &&
          widget.sourceReview!.chapterId == null) {
        throw const MangaOpenException(
          'The card source has no chapter identity',
        );
      }
      if (!_sourceLocatorApplied && widget.sourceReview?.chapterId != null) {
        chapterIndex = entry.chapters.indexWhere(
          (OnlineMangaChapter chapter) =>
              chapter.key == widget.sourceReview!.chapterId,
        );
      }
      if (chapterIndex < 0) {
        throw const MangaOpenException('The manga has no chapters');
      }
      // 一次性目录迁移：旧条目从 `<runtimeRoot>/library` / `fushi_books` 搬进
      // 下载根 `<下载根>/manga/<bookKey>`，章目录才有地方落。
      row = await service.ensureBookDirectory(row);
      if (_sourceReviewActive) {
        entry = entry.copyWith(currentChapterIndex: chapterIndex);
      } else if (entry.currentChapterIndex != chapterIndex) {
        entry = await service.selectChapter(
          bookKey: row.bookKey,
          entry: entry,
          chapterKey: entry.chapters[chapterIndex].key,
        );
        chapterIndex = entry.currentChapterIndex!;
      }
      await _openShelfChapter(
        row: row,
        service: service,
        entry: entry,
        chapterIndex: chapterIndex,
        explicitInitialPage: explicitPage,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.loadOnlineShelf',
        error,
        stack,
      );
      if (mounted) _presentLoadFailure(row: row);
    }
  }

  /// 打开书架条目的第 [chapterIndex] 章。
  ///
  /// 首次进入和「换章」共用这一条路径，所以换章不会走出任何首次进入没走过的
  /// 分支——OCR 接回、进度恢复全部一致。
  ///
  /// 已下载的章（判据只问 [isChapterDownloaded]）从章目录按本地卷装载；未下载的章
  /// 在线直读（[_openStreamingChapter]，2026-09-26 用户撤回设计稿 §1.1「必须先下载
  /// 再读」）。直读失败（源不可用 / 页表为空 / 首屏页取不到）才退到「本章未下载」态，
  /// 由用户入队或换章，下载表一变就复核。
  ///
  /// [landOnLastPage]：往回翻进上一章时直接以末页作为**起始页**装载（BUG-3222）。
  /// 此前是按章级进度（多半是第 0 页）装好、首帧画出来之后再 `_jumpToPage`
  /// 翻到末页——用户先看到上一章开头闪一下，再看到它滑到末尾。页数在装载前
  /// 未知，所以用 [kMangaLandOnLastPage] 这个「越界即末页」的页码交给装载链，
  /// 由已知页数的那一层（[_presentPayload] / 直读落点）钳到末页。
  Future<void> _openShelfChapter({
    required EpubBookRow row,
    required OnlineMangaLibraryService service,
    required OnlineMangaLibraryEntry entry,
    required int chapterIndex,
    bool landOnLastPage = false,
    int? explicitInitialPage,
  }) async {
    final OnlineMangaChapter chapter = entry.chapters[chapterIndex];
    _shelfLibraryService = service;
    _shelfEntry = entry;
    _shelfChapterIndex = chapterIndex;
    _edgeToastShown = false;
    final Directory chapterDir = mangaChapterDirectory(
      rootRegistry.localPathOrEmpty(row.extractDir),
      chapter.key,
    );
    // 判据解析出的 payload 直接交给装载（manga-4）：判「已下载」本来就要读并
    // 解析整份 manga.json，装载再读一遍是同一份字节的第二次解析。
    final MokuroPayload? downloadedPayload = await readDownloadedChapterPayload(
      chapterDir,
      parse: parseMangaJsonOffUi,
    );
    final bool downloaded = downloadedPayload != null;
    // 每章进度：切回读过一半的旧章要落回原页，而不是从头开始（v88 前
    // selectChapter 会把唯一那行 reader_positions 清零，上一章位置永久丢失）。
    //
    // 书架在线章**一律显式给页码**（读到一半给 lastPage，其余给 0），不能留
    // null：`_loadLocalPayload` 在 `initialPage == null` 时会回落到整本**唯一
    // 那行** `reader_positions`，而那一行装的是**上一章**读到哪。读完第 3 话第
    // 20 页 → 自动换到未读的第 4 话 → 第 4 话从第 20 页开始，整章整章跳过内容。
    // 每章进度的真相源是 `manga_chapter_states`；书级那行只服务单章 / 本地条目。
    //
    // Kavita 条目：读章进度前先与服务器对账（可能改写本章进度，下面照常按章进度
    // 落页）。非 Kavita 直接返回；离线 / 超时放行，永不抛错、不卡开章。
    final int? kavitaAdoptedPage = await _attachKavitaMangaSync(
      row,
      entry,
      chapter,
    );
    // 章会话先于起始页的读取开：基线是开章此刻库里那一行，之后落进来的更新都按裁决
    // 处理（先读起始页再开会话，夹在中间的落地会被当成本机翻过页）。
    await _openChapterSession(row, chapter.key);
    if (!mounted) return;
    int initialPage = landOnLastPage ? kMangaLandOnLastPage : 0;
    if (explicitInitialPage != null) {
      // 调用方点名的页（首次装载）：不再按章级进度挑页。
      initialPage = explicitInitialPage;
    } else if (!landOnLastPage &&
        kavitaAdoptedPage != null &&
        !isKavitaChapterFinished(
          page: kavitaAdoptedPage,
          totalPages: switch (chapter.raw['pages']) {
            final int pages => pages,
            _ => 0,
          },
        )) {
      // 刚采用了服务器进度（别的设备读到这一页）：就从这一页开始。本地章若标着
      // 已读，章级续读点会算成 0（重读语义），把刚采用的页吞掉。
      initialPage = kavitaAdoptedPage;
    } else if (!landOnLastPage && row.uid.isNotEmpty) {
      final MangaChapterStateRow? state = await appModel.database
          .getMangaChapterState(bookUid: row.uid, chapterKey: chapter.key);
      // 读完过的章怎么开由「重新打开时」偏好决定：跳过读完的章节（furthest）=
      // 从头看（「重读」是明确意图）；最后阅读位置 = 落回上次停下的那一页，停在
      // 末尾才从头。
      initialPage = resolveMangaChapterResumePoint(
        state,
        target: MangaResumeTargetKey.fromKey(appModel.mangaResumeTarget),
      );
    }
    _kavitaLandingPage = initialPage == kMangaLandOnLastPage
        ? null
        : initialPage;
    if (!mounted) return;
    if (!downloaded) {
      if (await _openStreamingChapter(
        row: row,
        service: service,
        entry: entry,
        chapter: chapter,
        chapterDir: chapterDir,
        initialPage: initialPage,
      )) {
        _chapterSessionReady = mounted && _payload != null;
        return;
      }
      if (!mounted) return;
      _detachWholeVolumeOcrObserver();
      // 换章 = 翻走旧章末页：下面 `_payload` 置空前先结算（见 [_settleLeavingChapter]）。
      _settleLeavingChapter();
      _releaseWebView();
      setState(() {
        _bookRow = row;
        // 换章直读失败时这里还挂着旧章正文：清掉，免得旧页码被当成新章进度落库。
        _payload = null;
        _readAloud._onChapterReset();
        _volumeOcrQueued = false;
        _volumeOcrNoEngine = false;
        _chapterNotDownloaded = true;
      });
      _watchDownloadsForCurrentChapter();
      return;
    }
    // 换章：先不再观察旧章的整卷任务（任务本身照跑），装好新章后按目录接回。
    _detachWholeVolumeOcrObserver();
    final File mangaJson = mangaChapterJsonFile(chapterDir);
    await _loadLocalPayload(
      row: row.copyWith(
        epubPath: p.basename(mangaJson.path),
        extractDir: Value<StoredPath?>(rootRegistry.toStored(chapterDir.path)),
      ),
      mangaJsonPath: mangaJson.path,
      initialPage: initialPage,
      preparsed: downloadedPayload,
    );
    _chapterSessionReady = mounted && _payload != null;
  }

  /// 在线直读 [chapter]：解析页表 → 开 [OnlineMangaReaderSession] → 先取落点页量
  /// 尺寸 → 占位几何的 payload 交给 [_presentPayload]。
  ///
  /// 返回 false = 直读不成（已记日志、已 toast），调用方退到「本章未下载」态；
  /// 页面已卸载时返回 true（调用方什么都不用再做）。
  Future<bool> _openStreamingChapter({
    required EpubBookRow row,
    required OnlineMangaLibraryService service,
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
    required Directory chapterDir,
    required int initialPage,
  }) async {
    OnlineMangaReaderSession? pendingSession;
    try {
      final OnlineMangaRuntimeAdapter adapter = service.adapter;
      final List<OnlineMangaPageRef> pages = await adapter.resolveChapterPages(
        entry: entry,
        chapter: chapter,
      );
      if (pages.isEmpty) {
        throw const MangaOpenException('The chapter has no pages');
      }
      if (!mounted) return true;
      final OnlineMangaPageCancellable? cancellable =
          adapter is OnlineMangaPageCancellable
          ? adapter as OnlineMangaPageCancellable
          : null;
      final OnlineMangaChapterPageRefs pageRefs = OnlineMangaChapterPageRefs(
        adapter: adapter,
        entry: entry,
        chapter: chapter,
        pages: pages,
      );
      late final OnlineMangaReaderSession session;
      session = await OnlineMangaReaderSession.open(
        cacheRoot: Directory(
          AppStorageArea.mangaStreamCacheTemp.pathUnder(
            appModel.temporaryDirectory.path,
          ),
        ),
        bookKey: row.bookKey,
        chapterKey: chapter.key,
        pageIdentities: <String>[
          for (int index = 0; index < pages.length; index++)
            'online\u001f${row.bookKey}\u001f${chapter.key}\u001f$index'
                '\u001f${pages[index].sourceUrl ?? ''}',
        ],
        // 取页引用可能随运行时重启整份作废（桌面 sidecar 装 / 更新 / 卸扩展即重启，
        // BUG-4917）：经页表持有者取，失效时它重解析换新引用；身份串上面已定，不变。
        fetchPage: pageRefs.fetch,
        cancelPages: cancellable == null
            ? null
            : (Iterable<int> indices) => cancellable.cancelChapterPages(
                <OnlineMangaPageRef>[for (final int i in indices) pageRefs[i]],
              ),
        onPageMeasured: (int index, int width, int height) =>
            _onStreamingPageMeasured(session, index, width, height),
      );
      pendingSession = session;
      // 先取落点页：源不可用就在这里失败、退回「本章未下载」态，不留一屏坏图；
      // 顺带拿它的真实比例当全章占位几何（比固定竖版比例更接近，自动阅读模式的
      // 长宽比判定也据此）。其余页的真实尺寸在取到时回写（JS 侧图片 load 时自校正）。
      final int landing = initialPage.clamp(0, pages.length - 1);
      final MangaPageBytes first = await session.page(landing);
      if (!mounted) {
        await session.close();
        return true;
      }
      final MokuroSize placeholder = first.hasDimensions
          ? MokuroSize(first.width!.toDouble(), first.height!.toDouble())
          : const MokuroSize(1000, 1414);
      final MokuroPayload payload = MokuroPayload(
        images: <MokuroImage>[
          for (int index = 0; index < pages.length; index++)
            MokuroImage(
              url: MangaFushiPage.streamingPageUrl(
                p.basename(chapterDir.path),
                index,
              ),
              size: placeholder,
              blocks: const <MokuroBlock>[],
            ),
        ],
      );
      // 换章：先不再观察旧章的整卷任务（任务本身照跑）。
      _detachWholeVolumeOcrObserver();
      // 交出去之后会话归阅读器管（_presentPayload 挂上或自己关），这里不再关。
      pendingSession = null;
      await _presentPayload(
        row: row.copyWith(
          epubPath: p.basename(mangaChapterJsonFile(chapterDir).path),
          extractDir: Value<StoredPath?>(
            rootRegistry.toStored(chapterDir.path),
          ),
        ),
        payload: payload,
        imagesDir: session.directory.path,
        openSession: (List<String> _) async => session,
        initialPage: initialPage,
        streaming: true,
      );
      return true;
    } on Exception catch (error, stack) {
      await pendingSession?.close();
      ErrorLogService.instance.log(
        'MangaFushiPage.openStreamingChapter',
        error,
        stack,
      );
      if (mounted) {
        FushiToast.show(
          // 原始异常已进上面的错误日志；toast 只给归一后的短句。
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
      return false;
    }
  }

  /// 直读页取到真实尺寸：回写内存里的 payload，之后重建窗口 / 单双页判定按真值走。
  /// 不重建 spread——JS 侧图片 load 时已自行校正页框比例。
  void _onStreamingPageMeasured(
    OnlineMangaReaderSession session,
    int index,
    int width,
    int height,
  ) {
    final MokuroPayload? payload = _payload;
    if (!mounted ||
        !_streamingChapter ||
        !identical(session, _pageSession) ||
        payload == null ||
        index < 0 ||
        index >= payload.images.length) {
      return;
    }
    final MokuroImage previous = payload.images[index];
    if (previous.size.width == width && previous.size.height == height) {
      return;
    }
    final List<MokuroImage> images = List<MokuroImage>.of(payload.images);
    images[index] = MokuroImage(
      url: previous.url,
      size: MokuroSize(width.toDouble(), height.toDouble()),
      blocks: previous.blocks,
    );
    _payload = MokuroPayload(images: images, ocr: payload.ocr);
  }

  /// 「本章未下载」态：把当前章交给下载服务。
  Future<void> _enqueueCurrentChapterDownload() async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null ||
        _shelfChapterIndex < 0 ||
        _shelfChapterIndex >= entry.chapters.length) {
      return;
    }
    try {
      await appModel.mangaDownloadService.enqueueChapter(
        entry: entry,
        chapter: entry.chapters[_shelfChapterIndex],
        autoOcr: false,
      );
      if (mounted) FushiToast.show(msg: t.manga_chapter_download_queued);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.enqueue', error, stack);
      if (mounted) {
        FushiToast.show(msg: '$error', severity: ToastSeverity.error);
      }
    }
  }

  /// 「本章未下载」态下盯着下载表：本章下完就自动装载，用户不用退出重进。
  void _watchDownloadsForCurrentChapter() {
    if (_downloadWatch != null) return;
    _downloadWatch = appModel.mangaDownloadService.watchJobs().listen(
      (_) => unawaited(_reloadIfCurrentChapterArrived()),
      onError: (Object error, StackTrace stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.watchDownloads',
          error,
          stack,
        );
      },
    );
  }

  /// 下载表每变一次就试一次：同一章同一种失败只提示一次（[_arrivedReloadNotice]），日志每次照记。
  Future<void> _reloadIfCurrentChapterArrived() => guardMangaChapterNavigation(
    'reloadArrivedChapter',
    _reloadIfCurrentChapterArrivedUnguarded,
    mounted: () => mounted,
    notice: _arrivedReloadNotice,
    noticeScope: _shelfChapterKey ?? '',
    // 这一章装上了（不再是「本章未下载」态）：之前记下的失败作废，以后它再失败照常提示。
    succeeded: () => mounted && !_chapterNotDownloaded,
  );

  final MangaNavigationNoticeOnce _arrivedReloadNotice =
      MangaNavigationNoticeOnce();

  Future<void> _reloadIfCurrentChapterArrivedUnguarded() async {
    final OnlineMangaLibraryService? service = _shelfLibraryService;
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _bookRow;
    final String? chapterKey = _shelfChapterKey;
    if (!mounted ||
        !_chapterNotDownloaded ||
        _switchingChapter ||
        service == null ||
        entry == null ||
        row == null ||
        chapterKey == null) {
      return;
    }
    if (!await isChapterDownloaded(
      rootRegistry.localPathOrEmpty(row.extractDir),
      chapterKey,
    )) {
      return;
    }
    if (!mounted || !_chapterNotDownloaded) return;
    await _openShelfChapter(
      row: row,
      service: service,
      entry: entry,
      chapterIndex: _shelfChapterIndex,
    );
  }

  /// 当前本地模型能否从本卷记录的旧版逐页缓存原地只补行几何（BUG-2813）：整卷
  /// 任务的缓存签名（与 [_recoverIncrementalOcrCache] 同一个解析入口）必须推得出
  /// 本卷 manga.json 记录的旧签名。解析失败按「不能」处理——宁可不自动升级，也不
  /// 能排出一次用户没要求的整卷重认。
  Future<bool> _localEngineCanRelayout(String directory) async {
    try {
      final String? signature = await resolveMangaOcrEngineSignature(
        ref.read(mangaOcrServiceProvider),
      );
      if (signature == null) return false;
      return isMangaOcrRelayoutPending(
        _payload?.ocr,
        localEngineSignature: signature,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.relayoutCheck',
        error,
        stack,
      );
      return false;
    }
  }

  Future<void> _recoverIncrementalOcrCache(
    String managedDirectory,
    String mangaJsonPath,
    MokuroPayload loadedPayload,
  ) async {
    try {
      final String? localSignature = await resolveMangaOcrEngineSignature(
        ref.read(mangaOcrServiceProvider),
      );
      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: managedDirectory,
        basePayload: loadedPayload,
        mangaJsonPath: mangaJsonPath,
        localEngineSignature: localSignature,
      );
      final MokuroPayload? current = _payload;
      if (!mounted ||
          recovery.recoveredPageIndices.isEmpty ||
          current == null ||
          current.images.length != recovery.payload.images.length ||
          _bookRow?.extractDir !=
              rootRegistry.toStoredNullable(managedDirectory)) {
        return;
      }
      final List<MokuroImage> merged = List<MokuroImage>.of(current.images);
      for (final int pageIndex in recovery.recoveredPageIndices) {
        final MokuroImage recovered = recovery.payload.images[pageIndex];
        final MokuroImage existing = merged[pageIndex];
        if (existing.blocks.isNotEmpty) continue;
        merged[pageIndex] = MokuroImage(
          url: existing.url,
          size: recovered.size,
          blocks: recovered.blocks,
        );
      }
      final MokuroPayload recoveredPayload = MokuroPayload(
        images: merged,
        ocr: recovery.payload.ocr ?? current.ocr,
      );
      setState(() => _payload = recoveredPayload);
      // 补回的页改变了本卷 OCR：在播的成品对不上就停（不带错位下标高亮）。
      _readAloud._recheckAudioAgainstOcr();

      final Set<int> visiblePages = <int>{
        for (final int spreadIndex in _loadedSpreads)
          if (spreadIndex >= 0 && spreadIndex < _spreads.length)
            ..._spreads[spreadIndex].pageIndices,
      };
      for (final int pageIndex in recovery.recoveredPageIndices) {
        if (visiblePages.contains(pageIndex)) {
          await _replacePageOcrOverlay(
            pageIndex,
            recoveredPayload.images[pageIndex],
          );
        }
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.recoverIncrementalOcrCache',
        error,
        stack,
      );
    }
  }

  /// 当前视口是否横屏（宽 > 高）。自动布局的唯一判据。
  bool get _viewportIsLandscape {
    final Size size = MediaQuery.sizeOf(context);
    return size.width > size.height;
  }

  /// 解析当前应生效的页布局：webtoon 恒单页（竖滚流布局与双页互斥）；spread 按
  /// 偏好 + 视口横竖（[resolveMangaPageLayout] 纯函数）。
  MangaPageLayout _resolveLayout(MangaReadingMode mode) {
    if (mode.isContinuous) {
      return MangaPageLayout.single;
    }
    return resolveMangaPageLayout(
      preference: _spreadPreference,
      isLandscape: _viewportIsLandscape,
      // 折叠姿态变化与窗口尺寸变化同走 didChangeMetrics → _applySpreadLayoutIfChanged。
      bookPosture: FushiFoldState.of(context).hasSpine,
    );
  }

  /// 每页是否宽页（见开き），按 mokuro 已给的原始像素尺寸判定，不解码图片。
  /// 关闭「宽页独占」偏好时返回空表 = 全部按普通页配对。
  List<bool> _soloPagesFor(MokuroPayload payload) {
    if (!_widePageSolo) return const <bool>[];
    return <bool>[
      for (final MokuroImage image in payload.images)
        isMangaWidePage(width: image.size.width, height: image.size.height),
    ];
  }

  /// 构建 spread 序列。webtoon 每页独立；spread 模式按解析出的布局配对（双页
  /// 两两配对，奇数尾页独占；RTL 左右排序由覆盖层 direction:rtl 落实——DOM 序
  /// 前一页序在右，符合日漫右开本）。
  ///
  /// [MangaSpreadEntry] 的两条偏移来源：`spreadOffset` 是「封面算不算第 0 页」
  /// （各家扫描不统一，选错整卷左右页全反，默认 1 = 日漫惯例封面独占）；宽页表
  /// 让见开き页独占一屏并顺带把其后页序重新对齐。
  List<MangaSpreadEntry> _buildSpreadsFor(
    MokuroPayload payload,
    MangaReadingMode mode,
  ) {
    final MangaPageLayout layout = _resolveLayout(mode);
    _pageLayout = layout;
    _spreadGutterPx = _resolveSpreadGutter(layout);
    return buildMangaSpreads(
      payload.images.length,
      soloPages: _soloPagesFor(payload),
      layout: layout,
      spreadOffset: _spreadOffset,
      anchorPage: _spreadAnchorPage,
    );
  }

  /// 拨「错开一页」前调用：当前页落在宽页之后、还没有锚点的段里时，偏移本来
  /// 作用不到这一段（只管首段与锚点段），先把「当前对的前页」记成锚点——
  /// 按旧偏移它与现状一致，偏移一翻，这一段就跟着错开。
  void _anchorSpreadShiftAtCurrentPage() {
    final MokuroPayload? payload = _payload;
    if (payload == null || _pageLayout != MangaPageLayout.double) return;
    final int page = MangaFushiPage.firstPageOfSpread(_spreads, _currentSpread);
    final List<bool> solo = _soloPagesFor(payload);
    final int pageCount = payload.images.length;
    final (int, int)? run = mangaSpreadRunOf(page, pageCount, solo);
    if (run == null || run.$1 == 0) return;
    if (_spreadAnchorPage >= run.$1 && _spreadAnchorPage < run.$2) return;
    _spreadAnchorPage = mangaSpreadAnchorLeading(
      page,
      pageCount: pageCount,
      spreadOffset: _spreadOffset,
      soloPages: solo,
    );
  }

  // ── 拦截器（manga.local）──────────────────────────────────────────────

  static WebResourceResponse _notFound(String reason) {
    debugPrint('[MangaFushi] 404: $reason');
    return WebResourceResponse(
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
      data: Uint8List(0),
    );
  }

  static WebResourceResponse _forbidden(String reason) {
    debugPrint('[MangaFushi] 403: $reason');
    return WebResourceResponse(
      contentType: 'text/plain',
      statusCode: 403,
      reasonPhrase: 'Forbidden',
      headers: <String, String>{'Access-Control-Allow-Origin': '*'},
      data: Uint8List(0),
    );
  }

  Future<WebResourceResponse?> _interceptRequest(WebUri url) async {
    if (url.host != MangaFushiPage.kMangaHost) return null;
    final String path = url.path;
    if (!path.startsWith('/img/')) return _notFound('unknown path: $path');
    final String? decodedRelative = MangaFushiPage.decodeMangaImagePath(
      path.substring('/img/'.length),
    );
    if (decodedRelative == null) return _notFound('bad encoding: $path');
    final MangaReaderSession? pageSession = _pageSession;
    final int? pageIndex = _localPageIndices[_localPageKey(decodedRelative)];
    if (pageSession != null && pageIndex != null) {
      try {
        final int? fitWidth = mangaFitWidthOf(url);
        MangaPageBytes? page;
        Future<Uint8List> loadSource() async =>
            (page ??= await pageSession.page(pageIndex)).bytes;
        // 低清页 AI 超分：URL 带 `sr=` 且结果还在缓存里就以超分图为源（要 `fit=` 的照常按显示宽度
        // 缩放）；结果被淘汰了退回原图并不让 WebView 缓存，重新排队。
        final String? srTag = url.queryParameters[kMangaUpscaleQueryParam];
        final String? srPath = srTag == null
            ? null
            : _upscaleCachedPath(pageIndex, srTag);
        if (srPath != null) {
          final Uint8List? srBytes = await _readUpscaled(srPath);
          if (srBytes != null) {
            final Uint8List? srFitted = await _fitPageBytes(
              '$_pageSessionGeneration|$pageIndex|$kMangaUpscaleQueryParam=$srTag',
              fitWidth,
              () async => srBytes,
              quality: mangaFitQualityOf(url),
              pageIndex: pageIndex,
            );
            return WebResourceResponse(
              contentType: 'image/jpeg',
              statusCode: 200,
              reasonPhrase: 'OK',
              headers: <String, String>{
                'Access-Control-Allow-Origin': '*',
                'Cache-Control': 'private, max-age=3600',
              },
              data: srFitted ?? srBytes,
            );
          }
        }
        _noteUpscaleDemand(pageIndex, fitWidth, loadSource);
        final Uint8List? fitted = await _fitPageBytes(
          '$_pageSessionGeneration|$pageIndex',
          fitWidth,
          loadSource,
          pageIndex: pageIndex,
          quality: mangaFitQualityOf(url),
        );
        return WebResourceResponse(
          contentType: fitted != null
              ? 'image/jpeg'
              : (page ??= await pageSession.page(pageIndex)).contentType,
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: <String, String>{
            'Access-Control-Allow-Origin': '*',
            'Cache-Control': srTag == null
                ? 'private, max-age=3600'
                : 'no-store',
          },
          data: fitted ?? await loadSource(),
        );
      } on Object catch (error, stackTrace) {
        ErrorLogService.instance.log('MangaFushiPage.page', error, stackTrace);
        return WebResourceResponse(
          contentType: 'text/plain',
          statusCode: 502,
          reasonPhrase: 'Bad Gateway',
          data: Uint8List(0),
        );
      }
    }
    final String? imagesDir = _imagesDir;
    if (imagesDir == null) {
      return _notFound('imagesDir not ready: ${url.path}');
    }
    final String? filePath = MangaFushiPage.resolveMangaResource(
      imagesDir,
      decodedRelative,
    );
    if (filePath == null) {
      // 区分穿越（403）与缺文件（404）：与上面同一条穿越守卫，越界即穿越企图。
      if (MangaStorage.pageFileCandidate(imagesDir, decodedRelative) == null) {
        return _forbidden('path traversal blocked: $decodedRelative');
      }
      return _notFound('resource not found: $decodedRelative');
    }
    final Uint8List? fitted = await _fitPageBytes(
      p.join(imagesDir, decodedRelative),
      mangaFitWidthOf(url),
      () => File(filePath).readAsBytes(),
      pageIndex: pageIndex,
      quality: mangaFitQualityOf(url),
    );
    return WebResourceResponse(
      contentType: fitted != null ? 'image/jpeg' : _mangaMimeForPath(filePath),
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: <String, String>{
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'max-age=3600',
      },
      data: fitted ?? await File(filePath).readAsBytes(),
    );
  }

  /// 读超分结果文件；读的瞬间被 LRU 淘汰了返回 null（调用方退回原图）。
  Future<Uint8List?> _readUpscaled(String path) async {
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// 页图在 [fitWidth] 档的降采样 JPEG（BUG-4704）；URL 没要、不值得缩、或转码
  /// 失败都返回 null，由调用方交出原图——降采样只是省内存，任何失败都不能让页白掉。
  /// [key] 是页在本页面内的稳定身份（LRU 键），[loadSource] 只在未命中时读原图。
  /// [quality] 是页图 URL 上的画质档（`fq=`），决定读头分流与转码的判据并分开缓存。
  /// [pageIndex] 已知时，这一页在转码队列出队那一刻若在屏上（当前跨页），就插到
  /// 预热邻页之前（manga-6）；它也给文字感知 Gamma 校正取本页 OCR 文字框（取当下的
  /// [_payload]，后台 OCR 补框后页面 JS 会换 `tb=` 重取）。页号不明时按无框处理（整页 sRGB）。
  Future<Uint8List?> _fitPageBytes(
    String key,
    int? fitWidth,
    Future<Uint8List> Function() loadSource, {
    required MangaFitQuality quality,
    int? pageIndex,
  }) async {
    if (fitWidth == null) return null;
    final List<MokuroImage>? images = _payload?.images;
    final Float32List? textBoxes =
        quality == MangaFitQuality.enhancedTextGamma &&
            images != null &&
            pageIndex != null &&
            pageIndex >= 0 &&
            pageIndex < images.length
        ? mangaTextBoxesOf(images[pageIndex])
        : null;
    try {
      return await _pageFitter.fit(
        key,
        fitWidth,
        loadSource,
        quality: quality,
        textBoxes: textBoxes,
        urgent: pageIndex == null ? null : () => _pageOnScreen(pageIndex),
      );
    } on Object catch (error, stackTrace) {
      ErrorLogService.instance.log('MangaFushiPage.fitPage', error, stackTrace);
      return null;
    }
  }

  /// [pageIndex] 是否属于屏上的当前跨页（条漫里每个跨页单元就是一页）。
  bool _pageOnScreen(int pageIndex) {
    final int spread = _currentSpread;
    if (spread < 0 || spread >= _spreads.length) return false;
    return _spreads[spread].pageIndices.contains(pageIndex);
  }

  Future<CustomSchemeResponse?> _loadMangaCustomScheme(
    WebResourceRequest request,
  ) async {
    if (request.url.scheme != MangaFushiPage.kMangaResourceScheme) {
      return null;
    }
    final WebResourceResponse? response = await _interceptRequest(request.url);
    if (response == null) return null;
    return CustomSchemeResponse(
      data: response.data ?? Uint8List(0),
      contentType: response.contentType ?? 'application/octet-stream',
      contentEncoding: response.contentEncoding ?? 'binary',
    );
  }

  static String _localPageKey(String path) =>
      p.normalize(path.replaceAll(r'\', '/')).replaceAll(r'\', '/');

  static String _mangaMimeForPath(String path) {
    final String ext = p.extension(path).toLowerCase();
    switch (ext) {
      case '.png':
        return 'image/png';
      case '.webp':
        return 'image/webp';
      case '.gif':
        return 'image/gif';
      case '.avif':
        // WebView（WebView2 / Android WebView / WKWebView iOS 16+）自己解 AVIF，
        // 但标成 image/jpeg 时部分内核按声明类型拒绝渲染。
        return 'image/avif';
      case '.jpg':
      case '.jpeg':
      default:
        return 'image/jpeg';
    }
  }

  // ── 单文档窗口化 ─────────────────────────────────────────────────────

  /// 生成当前窗口文档 HTML。
  ///
  /// spread（loadData-per-window）：只物化 [_currentSpread] 附近窗口内的 spread，
  /// flex-row + overflow:hidden 视口 + translateX 到当前 spread；翻出窗口才重
  /// loadData。webtoon：**整本**一次性渲染进单文档（窗口化只是 spread 的优化），
  /// 靠文档竖滚翻页，滚动绝不重载（否则在手指下抹掉重建/抢滚）。
  ///
  /// 纯函数：文档只由 [navigation]（装载那一刻的导航输入）与当前设置 / 页序状态
  /// 决定，不写任何状态——改设置时要拿装载时的 [navigation] 重建一份比对
  /// （[MangaWindowDocumentSnapshot]），不能有副作用。
  ({String document, Set<int> keptSpreads}) _buildWindowDocument(
    String inlineSelectionJs, {
    required MangaWindowNavigation navigation,
  }) {
    // 气泡浮层 / 逐格读状态不在这里改：落点由调用方传入，消费与复位只在真正
    // 装载新文档的路径上做（[_resetBubbleStateForNewDocument]）。
    final MokuroPayload payload = _payload!;
    final bool isWebtoon = _mode.isContinuous;

    final List<int> keptSpreads = MangaFushiPage.mangaWindowRange(
      spreadCount: _spreads.length,
      current: navigation.currentSpread,
      // Continuous mode keeps the immediately adjacent pages queryable while
      // they enter the viewport; spread mode only needs the visible spread.
      radius: isWebtoon ? 1 : _kWindowRadius,
    );
    final Set<int> keptPages = <int>{
      for (final int s in keptSpreads) ..._spreads[s].pageIndices,
    };
    final List<MokuroImage> pages = <MokuroImage>[];
    final List<String> imgSrcs = <String>[];
    final List<int> pageSpreadIndices = <int>[];
    final List<int> pagesPerSpread = <int>[];
    final List<int> pageNumbers = <int>[];
    for (int page = 0; page < payload.images.length; page++) {
      if (page < 0 || page >= payload.images.length) continue;
      final MokuroImage image = payload.images[page];
      pages.add(image);
      imgSrcs.add(
        MangaFushiPage.mangaImageUrl(
          image.url,
          useCustomScheme: webViewUsesCustomSchemeTransport,
          version: _pageSessionGeneration,
          scope: _pageScope,
          upscaleTag: _upscaleTagIfCached(page),
        ),
      );
      final int spreadIndex = MangaFushiPage.spreadIndexForPage(_spreads, page);
      pageSpreadIndices.add(spreadIndex);
      pagesPerSpread.add(
        spreadIndex >= 0 && spreadIndex < _spreads.length
            ? _spreads[spreadIndex].pageIndices.length
            : 1,
      );
      // 真实整卷页码（data-page，补扫模式回传的 pageIndex 语义）。
      pageNumbers.add(page);
    }
    final String document = mangaWindowDocument(
      pages,
      imgSrcs,
      mode: _mode,
      readerPreferences: _readerPreferences,
      hoverKey: ReaderFushiSource.instance.hoverLookupModifier.jsEventFlag,
      readingModeLabel: switch (_mode) {
        MangaReadingMode.spread => t.manga_reading_mode_spread,
        MangaReadingMode.pagedVertical => t.manga_reading_mode_vertical,
        MangaReadingMode.webtoon => t.manga_reading_mode_webtoon,
        MangaReadingMode.webtoonGaps => t.manga_reading_mode_gaps,
      },
      spreadDirection: _spreadDirection,
      spreadGutterPx: _spreadGutterPx,
      zoomPercent: navigation.zoomPercent,
      // 静止倍率 = 设置里的默认缩放；会话里捏出来的放大不算（BUG-3633）。
      restZoomPercent: _restZoomPercent,
      inlineSelectionJs: inlineSelectionJs,
      pageSpreadIndices: pageSpreadIndices,
      pagesPerSpread: pagesPerSpread,
      pageNumbers: pageNumbers,
      currentSpread: navigation.currentSpread,
      restoreFraction: isWebtoon ? navigation.restoreFraction : 0,
      enableMouseTextSelection:
          Platform.isLinux || Platform.isWindows || Platform.isMacOS,
      documentGeneration: navigation.documentGeneration,
      ocrPageIndices: keptPages,
      zoomSensitivity: _zoomSensitivity,
      pageAnimation: _effectivePageAnimation,
      pageAnimationSpeed: _pageAnimationSpeed,
      followDrag: _pageTurnFollowDrag,
      swipeSensitivity: _swipeSensitivity,
      tapZonePaging: _tapZonePaging,
      tapZoneLayout: _tapZoneLayout,
      backgroundCss: _backgroundCssValue,
      // 缩放方式 / 长条边距 / 反转 / 裁边 / 宽页处理 / 识别范围这些视觉项由
      // mangaWindowDocument 直接从 readerPreferences 取（传了 readerPreferences 时
      // 同名参数一律被它覆盖），这里不再逐项传镜像（manga-19）。
      // 这个值是**双击判定窗口**（`isDouble = now - lastTapT <= DBL_MS`），不是动画
      // 时长——关掉「双击缩放动画」不该把双击手势本身废掉（传 0 会被 clamp 成
      // 100ms，常人两击根本打不进这个窗口）。动画开关走 animateDoubleTap，JS 侧的
      // 注释也是这么写的。
      doubleTapAnimationMs: 300,
      // 在线直读章的 payload 尺寸是占位值（真尺寸要等页图到了才知道），只有本地卷 /
      // 已下载章的 manga.json 尺寸可信，降采样只对它们开（BUG-4704）。
      fitImagesToDisplay: _pageSession is! OnlineMangaReaderSession,
      // 气泡放大浮层：展开走 spatial default、收起走 effects default；减弱动态效果
      // 时归零（墨水屏在脚本里按阅读器偏好另判）。
      bubbleZoomOpenMs: fushiMotionDuration(
        context,
        FushiMotion.medium,
      ).inMilliseconds,
      bubbleZoomCloseMs: fushiMotionDuration(
        context,
        FushiMotion.short,
      ).inMilliseconds,
      // 浮层角上按钮（「×」收起 / 「⤢」逐格读）跟随设计系统：Apple 毛玻璃 / MD3 容器。
      bubbleZoomAppleStyle: isGlassDesign(context),
      bubbleZoomCloseLabel: t.manga_bubble_zoom_close,
      textStripLayout: _textStripLayout,
      bubbleFocusLabel: t.manga_bubble_focus_enter,
      bubbleFocusResume: navigation.bubbleFocusResume,
      textStripEmptyLabel: t.manga_reader_bubble_text_strip_empty,
    );
    return (document: document, keptSpreads: keptSpreads.toSet());
  }

  /// 当前的导航输入（装载新窗口文档时用）。
  MangaWindowNavigation _currentWindowNavigation(int documentGeneration) =>
      MangaWindowNavigation(
        documentGeneration: documentGeneration,
        currentSpread: _currentSpread,
        restoreFraction: _currentFraction,
        zoomPercent: _zoomPercent,
        bubbleFocusResume: _bubbleFocusResume ?? '',
      );

  /// 阅读器底色（[MangaBackground]）解析成一个 Flutter 颜色。
  ///
  /// `theme` 档取 `colorScheme.surface` 而不是 `scaffoldBackgroundColor`：后者在
  /// 部分主题下是纯白/纯黑的极值，与「跟随主题」想要的中性面色不是一回事。
  Color get _backgroundColor {
    if (_readerPreferences.einkMode) return Colors.white;
    final String? fixed = _background.fixedCss;
    switch (fixed) {
      case '#000':
        return Colors.black;
      case '#fff':
        return Colors.white;
      case '#2b2b2b':
        return const Color(0xFF2B2B2B);
      default:
        return _themedMangaBackground;
    }
  }

  /// 「跟随主题」档的漫画底色：M3E 阅读配色的 [FushiReaderPalette.mangaBackground]
  /// （neutral 95 / 4——比小说纸色压一档，页图四周更沉、不抢画面，仍与 app 表面
  /// 同一色相家族）。Scaffold 与 WebView 文档底色都从这里取，保证同源。
  Color get _themedMangaBackground {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // 全局墨水屏：表面已塌成纯黑白，不再派生带色调的中性灰（会被抖动）。
    if (isEinkTheme(context)) return scheme.surface;
    return fushiReaderPaletteFor(scheme, scheme.brightness).mangaBackground;
  }

  /// 桌面自绘顶栏该跟的颜色＝本页最顶上一排像素。2026-10 重设计后顶栏是离页顶
  /// [kMangaChromeTopGap] 的浮动胶囊，最顶一排恒是页面底色——除非回看横幅在顶
  /// （固定态顶栏收起时它贴页顶）。
  FushiTitleBarColors _desktopTitleBarColors(BuildContext context) {
    final Color background = _backgroundColor;
    // 固定态顶栏可见时横幅贴在让出的区域下沿，最顶一排仍是底色；其余情况横幅
    // 贴页顶（悬浮胶囊浮在它上面、不占最顶一排）。
    if (_sourceReviewSession != null && _chromeTopInset == 0) {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      return (
        background: scheme.secondaryContainer,
        foreground: scheme.onSecondaryContainer,
      );
    }
    return fushiTitleBarColorsOn(background);
  }

  /// 同一个底色给 WebView 文档用的 CSS 值。两处**必须**同源：页图是
  /// `object-fit:contain`，非等比视口下页图四周露出的就是 body 底色，而 Scaffold
  /// 底色透过 WebView 之外的区域（顶栏让位的条、底栏）露出——两者不一致会在正文
  /// 边界切出一条色差带。
  String get _backgroundCssValue {
    if (_readerPreferences.einkMode) return '#fff';
    final String? fixed = _background.fixedCss;
    if (fixed != null) return fixed;
    final Color c = _themedMangaBackground;
    final int r = (c.r * 255.0).round().clamp(0, 255);
    final int g = (c.g * 255.0).round().clamp(0, 255);
    final int b = (c.b * 255.0).round().clamp(0, 255);
    return 'rgb($r,$g,$b)';
  }

  /// （重）加载当前 spread 的窗口文档。设置在飞守卫，让并发翻页不能交叠 loadData；
  /// `_loadedSpreads`（建完文档即同步赋值）只在本次成功后生效，
  /// 失败回滚为旧文档的集合（否则 translateX 目标缺失、transform 归 0）。
  Future<void> _loadInitialWindow() async {
    // 在飞的加载装的是它发起那一刻的 payload / spread 快照。后到的重装请求（换章、
    // 改设置）不能直接丢掉——丢了屏上就停在旧文档——等它收尾再按当前状态重装。
    while (_navigating) {
      final Completer<void>? inFlight = _windowLoadDone;
      if (inFlight == null) return;
      _windowLoadWaiters++;
      try {
        await inFlight.future;
      } finally {
        _windowLoadWaiters--;
      }
      if (!mounted) return;
    }
    if (_payload == null || _controller == null) return;
    _navigating = true;
    final Completer<void> done = _windowLoadDone = Completer<void>();
    final Set<int> previousLoaded = Set<int>.of(_loadedSpreads);
    final MangaWindowLoadTicket ticket = _windowGate.begin();
    String loadStage = 'buildDocument';
    final Timer stall = Timer(
      _kTurnStallLogAfter,
      () => _logTurnStall('window load', loadStage),
    );
    // 从这里起屏上文档不再确知（装载失败 / 被放弃时也不能拿旧快照判定「没变」）。
    _loadedDocument.invalidate();
    try {
      loadStage = 'loadData';
      final MangaWindowNavigation navigation = _currentWindowNavigation(
        ticket.generation,
      );
      final ({String document, Set<int> keptSpreads}) built =
          _buildWindowDocument(
            ReaderSelectionScripts.source(),
            navigation: navigation,
          );
      final String doc = built.document;
      _loadedSpreads = built.keptSpreads;
      // 要换掉的旧文档里的放大浮层 / 逐格读随之作废；落点已随导航输入交给新文档。
      _resetBubbleStateForNewDocument(navigation.bubbleFocusResume);
      await _controller!.loadData(
        data: doc,
        baseUrl: WebUri('https://${MangaFushiPage.kMangaHost}/'),
        mimeType: 'text/html',
        encoding: 'utf-8',
      );
      // WebView2's loadData Future only confirms navigation was accepted. The
      // old document can remain visible for another event-loop turn (or a
      // stale onLoadStop can arrive), so keep navigation locked until the
      // loaded document proves it owns this exact generation.
      loadStage = 'awaitDocumentGeneration';
      final MangaWindowLoadOutcome outcome = await ticket.outcome.timeout(
        const Duration(seconds: 10),
      );
      if (outcome == MangaWindowLoadOutcome.abandoned) {
        // 页面已在加载途中销毁（dispose 显式收尾）：不再碰 State，也不把它当
        // 失败上抛——调用方全是 unawaited，抛出等于未捕获异步异常（BUG-1171）。
        return;
      }
      _loadedDocument.record(doc, navigation);
      // 首窗图作为制卡卡图（ERRATA C2）；在 _spreads/_currentSpread 定型后解析。
      _updateCurrentPageImagePath();
    } catch (_) {
      _loadedSpreads = previousLoaded;
      rethrow;
    } finally {
      stall.cancel();
      _windowGate.finish(ticket);
      _navigating = false;
      done.complete();
      // 有重装在排队时不 drain：排着的翻页要落在重装后的新文档上，由那次重装
      // 收尾时再放行。
      if (mounted && _spreads.isNotEmpty && _windowLoadWaiters == 0) {
        unawaited(
          _turnQueue.drain(
            // 与章边界那条 drain 同口径：换章期间排队的 step 直接丢掉。
            canApply: () => mounted && !_navigating && !_switchingChapter,
            applyStep: _applyMangaTurnStep,
          ),
        );
      }
    }
  }

  // ── 翻页导航 ─────────────────────────────────────────────────────────

  /// 分镜检测器（模型已下载才有）。**不看**「分镜导航」开关与阅读模式：制卡裁切只看
  /// 模型是否可用，导航与条漫的门控在各自调用方（[_tryPanelTurn] / [_miningPanels]）。
  Future<PanelDetector?> _ensurePanelDetector() async {
    final PanelDetector? existing = _panelDetectorSlot.current;
    if (existing != null) return existing;
    if (_panelModelUnavailableRevision == mangaPanelModelRevision) return null;
    final int revision = mangaPanelModelRevision;
    final MangaPanelDetectorFactory? factory = mangaPanelDetectorFactory;
    if (factory == null) {
      _panelStatus = PanelDetectionStatus.unavailable;
      return null;
    }
    try {
      // 并发调用方共用同一次创建；页面在建 session 期间被关掉时，槽在落地那一刻
      // 把它关掉（不然就是一份永不释放的 ONNX session）。
      final PanelDetector? detector = await _panelDetectorSlot.obtain(factory);
      if (!mounted) return null;
      // 用发起时的修订号：创建期间下载完模型推进了修订号的话，下一次照常重试。
      _panelModelUnavailableRevision = detector == null ? revision : null;
      _panelStatus = detector == null
          ? PanelDetectionStatus.unavailable
          : PanelDetectionStatus.ready;
      return detector;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.panelDetector',
        error,
        stack,
      );
      _panelStatus = PanelDetectionStatus.failed;
      return null;
    }
  }

  Future<PanelDetectionResult> _detectPanels(int pageIndex) async {
    final PanelDetectionResult? cached = _panelResults[pageIndex];
    if (cached != null) return cached;
    final PanelDetector? detector = await _ensurePanelDetector();
    if (detector == null) {
      return const PanelDetectionResult.unavailable('panel model unavailable');
    }
    final MangaReaderSession? session = _pageSession;
    if (session == null || pageIndex < 0 || pageIndex >= session.pageCount) {
      return const PanelDetectionResult.unavailable('page unavailable');
    }
    final int generation = _panelGeneration;
    try {
      // 整页 JPEG 解码 + 640×640 letterbox 都是纯 Dart 的同步大循环：一张
      // 2000×3000 的页在 UI isolate 上会把翻页卡住数百毫秒（移动端更久）。
      // 送进后台 isolate 的是编码字节、回来的是 ~4.9 MB 的 Float32List，比把
      // 解码后 24 MB 的 `img.Image` 搬回来还便宜。detector 缓存命中时
      // `detectPrepared` 根本不会调这个闭包，翻回读过的页一次解码都不做。
      final PanelDetectionResult result = await detector.detectPrepared(
        pageKey: session.cacheIdentity(pageIndex),
        direction: _spreadDirection == 'rtl'
            ? PanelReadingDirection.rtl
            : PanelReadingDirection.ltr,
        prepare: () async {
          final MangaPageBytes page = await session.page(pageIndex);
          return runIsolateWithRoots(
            () => preprocessPanelPageBytes(page.bytes),
          );
        },
      );
      if (mounted && generation == _panelGeneration) {
        // 抛错得来的失败（读页 / 推理途中异常）不进会话缓存，下次翻分镜重试；
        // 检测器那一层同样不缓存它（gap-mangamisc-7）。
        if (!result.retryable) _panelResults[pageIndex] = result;
        _panelStatus = result.status;
      }
      return result;
    } on Exception catch (error, stack) {
      // 只接读页 / 检测途中的业务失败。`preprocessPanelPageBytes` 用的 fushi_compute 是硬依赖，
      // 它的加载失败（[Error]，跨 `compute` 原样带回）不是「这页切不出分镜」，原样上抛。
      ErrorLogService.instance.log('MangaFushiPage.detectPanels', error, stack);
      return PanelDetectionResult(
        status: PanelDetectionStatus.failed,
        panels: const <PanelRect>[],
        error: '$error',
      );
    }
  }

  Future<List<MangaPanelEntry>> _panelEntriesForSpread(int spread) async {
    if (spread < 0 || spread >= _spreads.length) {
      return const <MangaPanelEntry>[];
    }
    final List<({int pageIndex, List<PanelRect> panels})> pages =
        <({int pageIndex, List<PanelRect> panels})>[];
    for (final int pageIndex in _spreads[spread].pageIndices) {
      final PanelDetectionResult result = await _detectPanels(pageIndex);
      if (result.usable) {
        pages.add((pageIndex: pageIndex, panels: result.panels));
      }
    }
    return mergeSpreadPanelEntries(
      pages,
      direction: _spreadDirection == 'rtl'
          ? PanelReadingDirection.rtl
          : PanelReadingDirection.ltr,
    );
  }

  Future<bool> _tryPanelTurn(bool forward) async {
    if (!appModel.mangaPanelNavigation || _mode.isWebtoon) {
      return false;
    }
    final int generation = _panelGeneration;
    final List<MangaPanelEntry> entries = await _panelEntriesForSpread(
      _currentSpread,
    );
    // A mode/page/direction change invalidates the asynchronous detection. Let
    // this input take the normal page-turn path instead of swallowing it.
    if (!mounted || generation != _panelGeneration) return false;
    final MangaPanelEntry? entry = _panelCursor.moveEntries(
      entries,
      forward: forward,
    );
    if (entry == null) {
      _panelCursor.reset();
      return false;
    }
    await _controller?.evaluateJavascript(
      source: mangaFocusPanelJavascript(entry.pageIndex, entry.panel),
    );
    if (mounted) setState(() {});
    return true;
  }

  /// 落到一个跨页就在后台把它的分镜检测好（manga-21）：此前检测懒到按下翻页键
  /// 才做，第一次按键要等「建检测器 + 读页 + 预处理 + 推理」整条链。只在分镜导航
  /// 开着、且不是条漫时做（与 [_tryPanelTurn] 同一判据）；结果照常经
  /// [_detectPanels] 进 `_panelResults`，换章 / 换模式推进 `_panelGeneration` 后
  /// 迟到的结果自动作废。同时只有一个预热在飞，见 [MangaPanelPrewarmer]。
  void _prewarmPanels() => _panelPrewarmer.request();

  /// 分镜导航开关的偏好订阅（开关可在阅读中从设置里打开）。
  PreferencesRepository? _panelNavigationPrefs;
  bool _panelNavigationWasOn = false;

  /// 分镜导航从关到开：当场预热当前跨页，不等下一次翻页再懒检测。值没变的偏好
  /// 通知（别的键）不动；关掉时不用清，[_panelPrewarmTarget] 自己会拒绝。
  void _onPanelNavigationPrefChanged() {
    final bool on = appModelNoUpdate.mangaPanelNavigation;
    final bool turnedOn = on && !_panelNavigationWasOn;
    _panelNavigationWasOn = on;
    if (turnedOn && mounted) _prewarmPanels();
  }

  /// 预热目标：当前代际下的当前跨页；开关关着 / 条漫 / 页面已卸载时不预热。
  ({int generation, int spread})? _panelPrewarmTarget() {
    if (!mounted || !appModel.mangaPanelNavigation || _mode.isWebtoon) {
      return null;
    }
    return (generation: _panelGeneration, spread: _currentSpread);
  }

  void _resetPanelNavigation() {
    _panelGeneration++;
    _panelCursor.reset();
    _panelResults.clear();
    _panelStatus = null;
  }

  /// 按 [dir] 推进当前 spread（'next' = 页序 +1 / 'prev' = -1，clamp 到书范围）。
  /// 新 spread 仍在已加载窗口内 → 只 JS translateX；越出 → 围绕它重 loadData 新窗口。
  /// 同步更新制卡卡图（ERRATA C2）并记进度。
  Future<void> _onMangaTurn(String dir) async {
    if (_spreads.isEmpty) return;
    // 换章装载期间的翻页输入一律丢弃（BUG-3221）。此前这里照常 enqueue：
    // canApply 只是让 drain 暂停，pendingDelta 却一直在累加——用户嫌换章卡、
    // 多滑了几下，新章一装好这些积攒的步数就被逐页消费，「加载完后它还真给
    // 往后翻几页」。这些输入是对着旧章 / 加载画面发的，对新章没有意义。
    if (_switchingChapter) return;
    final int delta = dir == 'next' ? 1 : -1;
    await _turnQueue.enqueue(
      delta,
      maxMagnitude: _spreads.length,
      // 换章期间必须停止 drain：换章是在 applyStep 里 await 的，队列里剩下的
      // step 会在新章上继续消费。长按翻页撞到章尾时，那意味着一次按键连跳好几
      // 章。换章开始时队列被清空（[_switchToChapter]），换章期间的输入在上面
      // 就被丢掉，这里只负责暂停 drain。
      canApply: () => mounted && !_navigating && !_switchingChapter,
      applyStep: _applyMangaTurnStep,
    );
  }

  Future<void> _applyMangaTurnStep(int delta) async {
    _noteHeldTurnStarted();
    final Timer stall = Timer(
      _kTurnStallLogAfter,
      () => _logTurnStall('turn step (delta=$delta)', _turnStage),
    );
    try {
      await _applyMangaTurnStepStages(delta);
    } finally {
      stall.cancel();
      _turnStage = 'idle';
    }
  }

  Future<void> _applyMangaTurnStepStages(
    int delta, {
    bool allowCurl = true,
  }) async {
    if (_readerPreferences.splitWidePages && !_mode.isContinuous) {
      final InAppWebViewController? controller = _controller;
      final MangaReaderSession? session = _pageSession;
      final int spread = _currentSpread;
      _turnStage = 'turnWithinPage';
      final Object? consumed = await controller?.evaluateJavascript(
        source:
            '(window.__mangaTurnWithinPage && '
            'window.__mangaTurnWithinPage(${delta > 0})) ? 1 : 0;',
      );
      // This runs inside the existing serialized turn queue. A half-page turn
      // consumes the step once; a replaced session must not receive its tail.
      if (!mounted ||
          !identical(controller, _controller) ||
          !identical(session, _pageSession) ||
          spread != _currentSpread ||
          _navigating ||
          _switchingChapter) {
        return;
      }
      if (MangaWindowGeneration.parse(consumed) == 1) return;
    }
    _turnStage = 'panelTurn';
    if (await _tryPanelTurn(delta > 0)) {
      return;
    }
    final int target = (_currentSpread + delta)
        .clamp(0, _spreads.length - 1)
        .toInt();
    if (target == _currentSpread) {
      // 到头了。v88 前这里就是死钳位直接 return——于是在线漫画读完最后一页就
      // 走不动了，既不翻章也没有任何提示，配合「书架永远开同一章」构成了
      // 「加入书架后只能看第一章」。现在到头 = 换章信号。
      _turnStage = 'chapterEdge';
      await _onReachedChapterEdge(delta);
      return;
    }
    // 卷页：Flutter 覆盖层播动画，提交那一刻才走 [_commitMangaSpread] 记账。
    if (allowCurl && _mangaCurlEnabled) {
      _turnStage = 'curl';
      await _mangaCurlTurn(forward: delta > 0);
      return;
    }
    await _commitMangaSpread(target);
  }

  /// 落到相邻跨页并记账（翻页一步的尾段；卷页提交也走这里）。卷页预览
  /// （`__mangaCurlPreview`）只挪了 strip 的像素位置、没改 CURRENT，所以翻页副作用
  /// （闪屏 / 换页复位缩放 / 重试失败页）在这里的 `__mangaApplyTranslate` 跑且只跑一次。
  Future<void> _commitMangaSpread(int target) async {
    _currentSpread = target;
    _panelCursor.reset();
    _turnStage = 'applyTranslate';
    await _controller?.evaluateJavascript(
      source: mangaApplyTranslateInvocation(target),
    );
    _noteEinkPageTurn();
    _turnStage = 'replaceOcr';
    await _replaceSpreadOcr(target);
    _updateCurrentPageImagePath();
    _recordProgress();
    _prewarmPanels();
  }

  /// 墨水屏「每 N 页全刷」的计数入口（`EinkFullRefreshController.notePageTurn`）。
  /// 只在读者真翻了一页时调：分页落到相邻跨页（[_commitMangaSpread]）、条漫按键
  /// 一步（[_jumpToPageAnchor]）、条漫滚动顶页换了（[_onMangaScroll]）、翻页撞章
  /// 边界换章后新窗口就绪。开章 / 切单双页 / 切布局 / 跳页给 `_pageNotifier` 赋值
  /// 但不是翻页，不计。
  void _noteEinkPageTurn() {
    appModel.einkFullRefresh.notePageTurn();
  }

  // ── 换章 ───────────────────────────────────────────────────────────

  /// 阅读顺序上的相邻章（源按新→旧，方向见 [kMangaNextChapterStep]），按本书
  /// 生效的「跳过已读 / 跳过重复章节」过滤；没有可去的章返回 null。
  Future<int?> _adjacentChapterIndex({required bool forward}) async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _bookRow;
    if (entry == null) return null;
    final MangaReaderPreferences prefs = _readerPreferences;
    Set<String> readKeys = const <String>{};
    if (prefs.skipRead && row != null && row.uid.isNotEmpty) {
      final Map<String, MangaChapterStateRow> states = await appModel.database
          .getMangaChapterStates(row.uid);
      readKeys = <String>{
        for (final MapEntry<String, MangaChapterStateRow> e in states.entries)
          if (e.value.readAt != null) e.key,
      };
    }
    return resolveAdjacentMangaChapter(
      chapters: entry.chapters,
      currentIndex: _shelfChapterIndex,
      forward: forward,
      readChapterKeys: readKeys,
      skipRead: prefs.skipRead,
      skipDuplicate: prefs.skipDuplicate,
    );
  }

  /// 预下载下一话（对齐 Mihon「预下载」）：读在线章过了约 2/3（短章一进来就
  /// 算），且下一话没下载、没在队列里，就把它排进下载队列——连续阅读不必在每个
  /// 章节边界停下来等下载。每章每会话只判一次；本地书与来源回看会话不参与。
  ///
  /// 只有当前章本身是已下载章时才往后预下载（与 Mihon 同口径）：在线直读
  /// （[_streamingChapter]）的用户选的就是不下载，读到哪就把下一话持久化下到
  /// 哪会悄悄累积流量与存储、并与直读会话一起对源站翻倍并发（所有者 2026-09-26
  /// 拍板）。
  Future<void> _maybePrefetchNextChapter() async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _bookRow;
    final String? chapterKey = _shelfChapterKey;
    final int pageCount = _payload?.images.length ?? 0;
    if (entry == null ||
        row == null ||
        chapterKey == null ||
        _chapterNotDownloaded ||
        _streamingChapter ||
        _switchingChapter ||
        _sourceReviewActive ||
        !_readerPreferences.downloadAhead ||
        _prefetchCheckedChapterKeys.contains(chapterKey) ||
        !shouldPrefetchNextMangaChapter(
          currentPage: _currentPage,
          pageCount: pageCount,
        )) {
      return;
    }
    _prefetchCheckedChapterKeys.add(chapterKey);
    try {
      final int? target = await _adjacentChapterIndex(forward: true);
      if (target == null || !mounted) return;
      final OnlineMangaChapter next = entry.chapters[target];
      // 锁定章入队必败（要登录购买），预下载不替用户去撞。
      if (next.locked) return;
      if (await isChapterDownloaded(
        await onlineMangaBookDirectory(appModel.database, row.bookKey),
        next.key,
      )) {
        return;
      }
      // 已有任务行就不动：排队 / 下载中本来就会下完；失败 / 已取消是用户看得见
      // 的状态，后台静默重排会把「我取消了」悄悄推翻。
      final MangaDownloadJobRow? job = (await appModel.mangaDownloadService
          .jobsForBook(row.bookKey))[next.key];
      if (job != null && job.status != MangaDownloadJobStatus.done) return;
      if (!mounted) return;
      await appModel.mangaDownloadService.enqueueChapter(
        entry: entry,
        chapter: next,
        autoOcr: false,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.prefetchNextChapter',
        error,
        stack,
      );
    }
  }

  /// 读到当前章的边界（[delta] > 0 = 想往后翻）。
  ///
  /// 失败时清空翻页队列：长按 / 连滑撞到章边界时队列里还攒着步数，它们都冲着这次失败的换章去，
  /// 留着就是每一步再撞一次边界、再失败一次、再弹一次错（换章成功时 [_switchToChapter] 同样清队列）。
  Future<void> _onReachedChapterEdge(int delta) => guardMangaChapterNavigation(
    'chapterEdge',
    () => _onReachedChapterEdgeUnguarded(delta),
    mounted: () => mounted,
    onFailure: _turnQueue.clear,
  );

  Future<void> _onReachedChapterEdgeUnguarded(int delta) async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null || _switchingChapter) return;
    final bool forward = delta > 0;
    if (forward) {
      // 翻到最后一页 = 这一章读完了。先落已读标记再考虑换章：即使没有下一章
      // （追到最新话），「读完了」也必须记上，否则作品页永远显示未读。
      await _markCurrentChapterRead();
    }
    final int? target = await _adjacentChapterIndex(forward: forward);
    if (target == null) {
      // 一章只提示一次。队列会把长按攒下的 pendingDelta 一步步喂进来，每一步都
      // 撞在同一个边界上——不去重就是一串一模一样的 toast 糊住屏幕。
      if (mounted && !_edgeToastShown) {
        _edgeToastShown = true;
        FushiToast.show(
          msg: forward
              ? t.manga_series_last_chapter_reached
              : t.manga_series_first_chapter_reached,
        );
      }
      return;
    }
    // 换章后的这一页等新窗口就绪再计（见 [_einkTurnPendingOnWindowReady]）。
    _einkTurnPendingOnWindowReady = true;
    await _switchToChapter(target, landOnLastPage: !forward);
  }

  /// 切到第 [index] 章。
  ///
  /// [landOnLastPage]：往回翻时应该落在上一章的**最后**一页，否则「往回翻一页」
  /// 会诡异地跳到上一章开头。
  ///
  /// [initialPage]：书签跳转点名的落页（0 起，越界钳到末页）；与 [landOnLastPage]
  /// 互斥，非空时优先。
  Future<void> _switchToChapter(
    int index, {
    bool landOnLastPage = false,
    int? initialPage,
  }) async {
    final OnlineMangaLibraryService? service = _shelfLibraryService;
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _bookRow;
    if (service == null ||
        entry == null ||
        row == null ||
        _switchingChapter ||
        index < 0 ||
        index >= entry.chapters.length) {
      return;
    }
    setState(() {
      _switchingChapter = true;
      _switchingChapterTarget = index;
      // 换章也是换页（反馈 8HxGrnNy3x）：新章文档以默认缩放打开，不带上一章
      // 捏出来的放大。条漫的缩放属于整条长图，保留。
      if (_mode.isPaged) _zoomPercent = _restZoomPercent;
    });
    // 换章前排队的剩余步（长按 / 连滑撞到章尾时攒下的）属于旧章，丢掉，否则
    // 新章一装好就被继续消费成「自己往后翻几页」（BUG-3221）。
    _turnQueue.clear();
    _heldTurnGate.reset();
    try {
      // 目标章下没下载都能换：已下载从章目录读，未下载在线直读（2026-09-26 用户
      // 撤回设计稿 §1.1），分流在 [_openShelfChapter] 里只做一次。
      // 注意 [_bookRow] 在读章时指向**章目录**副本，书根要按 bookKey 从库里的行取。
      final String bookDir = await onlineMangaBookDirectory(
        appModel.database,
        row.bookKey,
      );
      // 换章前把当前章的进度落库，否则「翻到下一章再翻回来」会丢掉刚读的位置。
      await _saveCurrentChapterState();
      final OnlineMangaLibraryEntry selected = _sourceReviewActive
          ? entry.copyWith(currentChapterIndex: index)
          : await service.selectChapter(
              bookKey: row.bookKey,
              entry: entry,
              chapterKey: entry.chapters[index].key,
            );
      // 选章按 key 写回、交回库里最新的章表（gap-mangamisc-1）：下标以它为准。
      await _openShelfChapter(
        row: row.copyWith(
          extractDir: Value<StoredPath?>(rootRegistry.toStored(bookDir)),
        ),
        service: service,
        entry: selected,
        chapterIndex: selected.currentChapterIndex ?? index,
        landOnLastPage: initialPage == null && landOnLastPage,
        explicitInitialPage: initialPage,
      );
      // 末页是装载时的起始页，不再「装好再跳」（BUG-3222）；这里只把落点记成
      // 本章进度（与翻页同一条路径）。直读失败退到「本章未下载」态时没有正文。
      if ((landOnLastPage || initialPage != null) &&
          mounted &&
          !_chapterNotDownloaded) {
        _recordProgress();
      }
    } on Exception catch (error, stack) {
      _einkTurnPendingOnWindowReady = false;
      reportMangaChapterNavigationFailure(
        'switchChapter',
        error,
        stack,
        mounted: mounted,
      );
    } finally {
      if (mounted) setState(() => _switchingChapter = false);
    }
  }

  /// 把当前页码写进 `manga_chapter_states`。
  Future<void> _saveCurrentChapterState({int? readAt}) async {
    if (_sourceReviewActive) return;
    final EpubBookRow? row = _bookRow;
    final String? chapterKey = _shelfChapterKey;
    // 没装载正文（「本章未下载」态）就没有进度可写：写一行 lastPage 0 会把这章
    // 的 updatedAt 推到最新，让作品页「继续阅读」误落到一章没读过的上面。
    if (row == null ||
        chapterKey == null ||
        row.uid.isEmpty ||
        _payload == null) {
      return;
    }
    final bool saved = await _commitProgress(
      bookUid: row.uid,
      page: _currentPage,
      fraction: _currentFraction,
      pageCount: _payload?.images.length,
      readAt: readAt,
    );
    if (saved) _reportKavitaMangaPage(chapterKey, _currentPage);
  }

  Future<void> _markCurrentChapterRead() async {
    await _saveCurrentChapterState(
      readAt: DateTime.now().millisecondsSinceEpoch,
    );
    _reportTracking(reachedEnd: true);
  }

  /// Keep one spread worth of precise OCR hit targets in the stable manga
  /// document. All page images stay in the same lazy-loaded strip, so changing
  /// spreads never destroys the WebView document (and therefore never creates
  /// a keyboard-input gap). Dense magazines remain bounded because character
  /// nodes from the previous spread are removed before the new ones are added.
  Future<void> _replaceSpreadOcr(int spreadIndex) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null ||
        spreadIndex < 0 ||
        spreadIndex >= _spreads.length) {
      return;
    }
    final Set<int> spreadIndices = MangaFushiPage.mangaWindowRange(
      spreadCount: _spreads.length,
      current: spreadIndex,
      radius: _mode.isContinuous ? 1 : _kWindowRadius,
    ).toSet();
    final Set<int> pageIndices = <int>{
      for (final int index in spreadIndices) ..._spreads[index].pageIndices,
    };
    final Map<String, String> htmlByPage = <String, String>{
      for (final int pageIndex in pageIndices)
        if (pageIndex >= 0 && pageIndex < _payload!.images.length)
          '$pageIndex': mangaOcrBoxesHtml(_payload!.images[pageIndex]),
    };
    await controller.evaluateJavascript(
      source:
          '''
(function(){
  var keep = new Set(${jsonEncode(pageIndices.toList())});
  var htmlByPage = ${jsonEncode(htmlByPage)};
  // OCR 层要换：气泡放大浮层里是旧 OCR 的克隆，先收起。
  if (window.__mangaBubbleZoomClose) window.__mangaBubbleZoomClose();
  document.querySelectorAll('.manga-page').forEach(function(page){
    var index = Number(page.getAttribute('data-page'));
    if (!keep.has(index)) {
      if (page.getAttribute('data-ocr-loaded') === '1') {
        page.querySelectorAll('.ocr-box').forEach(function(node){ node.remove(); });
        page.setAttribute('data-ocr-loaded', '0');
      }
      return;
    }
    if (page.getAttribute('data-ocr-loaded') === '1') return;
    (page.querySelector('.manga-source') || page).insertAdjacentHTML('beforeend', htmlByPage[String(index)] || '');
    page.setAttribute('data-ocr-loaded', '1');
  });
  if (window.__mangaTextStripRefresh) window.__mangaTextStripRefresh();
  ${_readAloud.reapplyJs}
})();
''',
    );
    _loadedSpreads = spreadIndices;
  }

  Future<void> _jumpToPageAnchor(String dir) async {
    if (_spreads.isEmpty || _navigating) return;
    final int delta = dir == 'next' ? 1 : -1;
    final int target = (_currentSpread + delta)
        .clamp(0, _spreads.length - 1)
        .toInt();
    if (target == _currentSpread) return;
    _noteHeldTurnStarted();
    _currentSpread = target;
    _currentFraction = 0;
    await _controller?.evaluateJavascript(
      source:
          'window.__mangaScrollToSpread && '
          'window.__mangaScrollToSpread($target, 0);',
    );
    _noteEinkPageTurn();
    await _replaceSpreadOcr(target);
    _updateCurrentPageImagePath();
    _recordProgress();
  }

  /// 桌面键盘翻页（webtoon 交 WebView 原生竖滚，方向键一律 ignored）。
  ///
  /// - KeyRepeatEvent（按住）只放给可连发的动作（[_heldInputVerdict]）：翻页连发但
  ///   等上一页动画落定（反馈 uz_2m0E_Eu ②），平移 / 切句照常连发，其余丢弃。
  /// - 查词弹窗显示时，左右键关闭弹窗并翻页，Escape 只关闭弹窗；避免原生词典
  ///   WebView 持焦后把翻页键吞掉或让 Escape 落到外层退书。
  KeyEventResult _handleReaderKey(FocusNode node, KeyEvent event) {
    // 长按连发的放行判据与 WebView 持焦那条键桥（navigationKeyBridgeScript 回传
    // e.repeat）共用 [_heldInputVerdict]，两条输入路径手感一致。
    final bool repeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !repeat) {
      return KeyEventResult.ignored;
    }
    // 逐格读的 Tab / Shift+Tab：翻页后焦点被收回 Flutter（onMangaTurn 的 reclaim），
    // 这里不接，Tab 会落到焦点遍历把焦点挪到顶栏按钮上。
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final int? tabStep = MangaFushiPage.bubbleFocusTabStep(
      event.logicalKey,
      focusActive: _bubbleFocusActive,
      shift: keyboard.isShiftPressed,
      control: keyboard.isControlPressed,
      alt: keyboard.isAltPressed,
      meta: keyboard.isMetaPressed,
    );
    if (tabStep != null) {
      _stepBubbleFocusClosingDictionary(tabStep);
      return KeyEventResult.handled;
    }
    final MangaReaderInputAction? action = _resolveMangaKeyAction(
      event.logicalKey,
      activeModifierKeys(),
      physicalKey: event.physicalKey,
    );
    if (action == null) return KeyEventResult.ignored;
    if (repeat) {
      switch (_heldInputVerdict(action)) {
        case _MangaHeldInputVerdict.notRepeatable:
          return KeyEventResult.ignored;
        case _MangaHeldInputVerdict.throttled:
          // 吞掉而不是 ignored：冒泡上去会被全局方向键焦点导航当成移焦。
          return KeyEventResult.handled;
        case _MangaHeldInputVerdict.accept:
          break;
      }
    }
    _executeReaderInputAction(action, source: _MangaReaderInputSource.flutter);
    return KeyEventResult.handled;
  }

  /// 长按（OS 自动重复）的这一次 [action] 怎么处理（反馈 uz_2m0E_Eu ②，与小说
  /// `isRepeatableReaderKeyboardShortcut` 同一份白名单语义）：
  ///  * 平移、有声上一句 / 下一句 → 照常连发；
  ///  * 翻页（上一页 / 下一页）→ 连发，但只在没有翻页在飞、上一页翻页动画已落定时
  ///    放行（[MangaHeldTurnGate]），否则丢掉这一次——不进翻页队列攒步数；
  ///  * 其余（关词典 / 返回 / 书签 / 全屏 …）→ 一次一按，不连发。
  _MangaHeldInputVerdict _heldInputVerdict(MangaReaderInputAction action) {
    if (_panStepFor(action) != null) return _MangaHeldInputVerdict.accept;
    switch (action) {
      case MangaReaderInputAction.readAloudNext:
      case MangaReaderInputAction.readAloudPrevious:
        return _MangaHeldInputVerdict.accept;
      case MangaReaderInputAction.next:
      case MangaReaderInputAction.previous:
        return _heldTurnGate.acceptsHeldTurn(
              now: DateTime.now(),
              turnInFlight:
                  !_turnQueue.isIdle || _navigating || _switchingChapter,
            )
            ? _MangaHeldInputVerdict.accept
            : _MangaHeldInputVerdict.throttled;
      default:
        return _MangaHeldInputVerdict.notRepeatable;
    }
  }

  /// 一步翻页开始执行：记下这一步的动画落定时刻，长按连发据此节流。
  void _noteHeldTurnStarted() {
    _heldTurnGate.noteTurnStarted(
      now: DateTime.now(),
      animation: pageTurnAnimationDuration(
        _effectivePageAnimation,
        _pageAnimationSpeed,
      ),
    );
  }

  MangaReaderInputAction? _lastReaderInputAction;

  /// 页内气泡放大浮层是否开着（JS `onMangaBubbleZoom` 回报；换文档时清零）。
  bool _bubbleZoomOpen = false;

  /// 收起气泡放大浮层（Esc）。先在 Dart 侧置否：JS 的 close 回报是异步的，
  /// 紧跟着的第二下 Esc 不能再被当成「收浮层」吞掉。
  void _closeBubbleZoom() {
    _bubbleZoomOpen = false;
    unawaited(
      _controller
              ?.evaluateJavascript(
                source:
                    'window.__mangaBubbleZoomClose && '
                    'window.__mangaBubbleZoomClose();',
              )
              .catchError((Object e, StackTrace stack) {
                ErrorLogService.instance.log(
                  'MangaFushiPage.bubbleZoomClose',
                  e,
                  stack,
                );
                return null;
              }) ??
          Future<void>.value(),
    );
  }

  /// JS `onMangaBubbleZoom(state, retract)`：记下浮层开合；`retract` = 双击气泡时
  /// 第一击已经发起的查词要撤回（[clearDictionaryResult] 推进查词代号，在途结果作废）。
  void _onMangaBubbleZoom(List<dynamic> args) {
    if (args.isEmpty) return;
    _bubbleZoomOpen = args[0] == 'open';
    final bool retract = args.length > 1 && args[1] == true;
    if (retract && mounted) clearDictionaryResult();
  }

  /// 逐格读（气泡聚焦）是否开着、当前气泡序号与本屏总数（JS `onMangaBubbleFocus`
  /// 回报；换文档时按 [_bubbleFocusResume] 决定是否接着聚焦）。
  bool _bubbleFocusActive = false;
  int _bubbleFocusIndex = -1;
  int _bubbleFocusTotal = 0;

  /// 逐格读走到跨页尽头、交给翻页时脚本记下的落点（'first' / 'last'）。翻页若是
  /// 换窗重建文档，新文档靠它接着聚焦；同窗翻页由脚本自己接，回报后清掉。
  String? _bubbleFocusResume;

  void _runBubbleFocusJs(String source) {
    unawaited(
      _controller?.evaluateJavascript(source: source).catchError((
            Object e,
            StackTrace stack,
          ) {
            ErrorLogService.instance.log(
              'MangaFushiPage.bubbleFocus',
              e,
              stack,
            );
            return null;
          }) ??
          Future<void>.value(),
    );
  }

  void _stepBubbleFocus(int step) {
    _runBubbleFocusJs(
      'window.__mangaFocusStep && window.__mangaFocusStep($step);',
    );
  }

  /// 键盘跳气泡（← → / Tab）：查词弹窗开着时先关掉，再换气泡。
  void _stepBubbleFocusClosingDictionary(int step) {
    if (isDictionaryShown) clearDictionaryResult();
    _stepBubbleFocus(step);
  }

  /// 换文档时收尾气泡浮层与逐格读的 Dart 侧状态（只在真正装载新文档时调，
  /// [_buildWindowDocument] 保持纯函数）：新文档里没有放大浮层；逐格读只在
  /// 「跨页尽头交给翻页」留下落点 [focusResume] 时由新文档接着聚焦，否则退出。
  void _resetBubbleStateForNewDocument(String focusResume) {
    _bubbleZoomOpen = false;
    _bubbleFocusResume = null;
    if (focusResume.isEmpty && _bubbleFocusActive) {
      if (mounted) {
        setState(() => _bubbleFocusActive = false);
      } else {
        _bubbleFocusActive = false;
      }
    }
  }

  void _exitBubbleFocus() {
    if (isDictionaryShown) clearDictionaryResult();
    _runBubbleFocusJs('window.__mangaFocusExit && window.__mangaFocusExit();');
  }

  /// JS `onMangaBubbleFocus(state, index, total, pendingEdge)`：state 为
  /// enter / state / turn / exit。
  void _onMangaBubbleFocus(List<dynamic> args) {
    if (args.isEmpty || !mounted) return;
    final String state = '${args[0]}';
    final int index = args.length > 1 && args[1] is num
        ? (args[1] as num).toInt()
        : -1;
    final int total = args.length > 2 && args[2] is num
        ? (args[2] as num).toInt()
        : 0;
    final String edge = args.length > 3 ? '${args[3]}' : '';
    setState(() {
      _bubbleFocusActive = state != 'exit';
      _bubbleFocusResume = state == 'turn' && edge.isNotEmpty ? edge : null;
      if (state != 'turn') {
        _bubbleFocusIndex = index;
        _bubbleFocusTotal = total;
      }
    });
  }

  /// 文字条 / 台词栏的版式：桌面右侧台词栏，触屏底部文字条。
  MangaTextStripLayout get _textStripLayout => isDesktopPlatform
      ? MangaTextStripLayout.panel
      : MangaTextStripLayout.strip;

  /// 顶栏「台词文字条」开关：与 [_toggleOcrBoxes] 同样写本书覆盖，再重建文档
  /// （页面要给文字条 / 台词栏让出边距）。
  Future<void> _toggleTextStrip() async {
    final bool next = !_readerPreferences.bubbleTextStrip;
    setState(() {
      _readerPreferences = _readerPreferences.copyWithJson(<String, Object?>{
        'bubbleTextStrip': next,
      });
    });
    final EpubBookRow? row = _bookRow;
    if (row != null && row.uid.isNotEmpty) {
      await _patchReaderOverride(row.uid, <String, Object?>{
        'bubbleTextStrip': next,
      });
    }
    if (!mounted) return;
    await _loadInitialWindow();
  }

  _MangaReaderInputSource? _lastReaderInputSource;
  DateTime? _lastReaderInputAt;
  Timer? _dictionaryTurnDismissTimer;

  /// 是否已接管音量键。
  ///
  /// [VolumeKeyChannel] 是**进程级单例**，EPUB 阅读器也会往同一个 handler 槽里写
  /// （`audiobook.part.dart` 的 `_setupVolumeKeyHandlers` 无条件覆盖）。漫画页接管后
  /// 必须在 dispose 里交还——清 handler 并关掉原生拦截，否则退出漫画后音量键继续被
  /// `MainActivity.dispatchKeyEvent` 吞掉，用户调不动系统音量（BUG-196 的老坑）。
  late final MangaVolumeKeyPagingController _volumeKeyPagingController;

  void _applyVolumeKeyPaging(bool enabled, {bool invertDirection = false}) {
    // 只有 Android 侧 dispatchKeyEvent 会转发音量键；其它平台连通道都没有。
    _volumeKeyPagingController.apply(
      enabled: enabled,
      platformSupported: Platform.isAndroid,
      invertDirection: invertDirection,
    );
  }

  /// 平移动作 → 传给 `window.__mangaPanBy` 的**视口比例**步长；非平移动作返回 null。
  ///
  /// 符号按「视野怎么动」给（与滚动条直觉一致，JS 侧再翻成内容位移）：
  /// dx>0 视野右移，dy>0 视野下移。
  static Offset? _panStepFor(MangaReaderInputAction action) {
    const double s = kMangaPanStepFraction;
    return switch (action) {
      MangaReaderInputAction.panLeft => const Offset(-s, 0),
      MangaReaderInputAction.panRight => const Offset(s, 0),
      MangaReaderInputAction.panUp => const Offset(0, -s),
      MangaReaderInputAction.panDown => const Offset(0, s),
      _ => null,
    };
  }

  void _executeReaderInputAction(
    MangaReaderInputAction action, {
    required _MangaReaderInputSource source,
  }) {
    if (action == MangaReaderInputAction.toggleFullscreen) {
      unawaited(_toggleMangaFullscreen());
      return;
    }
    // 平移在这里就地返回：它不翻页、不关词典、也不该被翻页的跨源去抖吃掉（按住
    // 方向键连续挪画面是正常操作，而翻页去抖正是为了压掉连发）。
    final Offset? panStep = _panStepFor(action);
    if (panStep != null) {
      _noteReaderActivity();
      unawaited(
        _controller?.evaluateJavascript(
              source:
                  'window.__mangaPanBy && '
                  'window.__mangaPanBy(${panStep.dx}, ${panStep.dy});',
            ) ??
            Future<void>.value(),
      );
      return;
    }
    // BUG-1888：切换界面与平移同理就地返回——它不翻页、不关词典，也不该被翻页的
    // 跨源去抖吃掉（那道去抖压的是「同一次翻页被 Flutter 与 WebView 桥各报一次」，
    // 与本动作无关）。
    if (action == MangaReaderInputAction.toggleChrome) {
      _toggleMangaChrome();
      return;
    }
    // 统计 / 计时与控制条按钮同一入口；回看态（卡片来源隔离会话）不建时钟，按钮
    // 本就不渲染，快捷键同样不响应。
    if (action == MangaReaderInputAction.openStatistics) {
      if (!_sourceReviewActive) unawaited(_openMangaStatistics());
      return;
    }
    if (action == MangaReaderInputAction.toggleStudyClock) {
      if (!_sourceReviewActive) _toggleStudyClockManualPause();
      return;
    }
    // 书签与书签面板「当前页」一行同一入口：屏上已有书签就删、没有就加。没有书架身份
    // （`_bookmarkBookUid == null`）时顶栏书签键本就不渲染，`_toggleBookmarkHere`
    // 同样直接返回。
    if (action == MangaReaderInputAction.toggleBookmark) {
      unawaited(_toggleBookmarkHere(_bookmarkOnScreen()));
      return;
    }
    if (action == MangaReaderInputAction.toggleBubbleFocus) {
      _runBubbleFocusJs(
        'window.__mangaFocusToggle && window.__mangaFocusToggle();',
      );
      return;
    }
    if (action == MangaReaderInputAction.readAloudPlayPause ||
        action == MangaReaderInputAction.readAloudPrevious ||
        action == MangaReaderInputAction.readAloudNext) {
      _readAloud.onShortcut(action);
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastReaderInputAction == action &&
        _lastReaderInputSource != source &&
        _lastReaderInputAt != null &&
        now.difference(_lastReaderInputAt!) <
            const Duration(milliseconds: 60)) {
      return;
    }
    _lastReaderInputAction = action;
    _lastReaderInputSource = source;
    _lastReaderInputAt = now;
    // 气泡放大浮层开着：关词典 / 返回键（默认都是 Esc）先收浮层，不退书。
    if (_bubbleZoomOpen &&
        (action == MangaReaderInputAction.dismissDictionary ||
            action == MangaReaderInputAction.backOrExit)) {
      _dictionaryTurnDismissTimer?.cancel();
      if (isDictionaryShown) clearDictionaryResult();
      _closeBubbleZoom();
      return;
    }
    // 逐格读中：← → 换气泡（到头自动翻页），返回键（Esc）退出逐格读而不退书。
    // 关词典那一级（弹窗开着时的 Esc）照常先关弹窗。
    if (_bubbleFocusActive) {
      final int? step = switch (action) {
        MangaReaderInputAction.next => 1,
        MangaReaderInputAction.previous => -1,
        _ => null,
      };
      if (step != null) {
        _stepBubbleFocusClosingDictionary(step);
        return;
      }
      if (action == MangaReaderInputAction.backOrExit) {
        _exitBubbleFocus();
        return;
      }
    }
    if (action == MangaReaderInputAction.dismissDictionary) {
      _dictionaryTurnDismissTimer?.cancel();
      clearDictionaryResult();
      return;
    }
    if (action == MangaReaderInputAction.backOrExit) {
      // 退出漫画：走 maybePop 让本页 [PopScope] 闸门照常跑（落库 / 收尾），与顶栏
      // 返回按钮同一条路，不直接 pop。
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    if (isDictionaryShown) {
      // Keep the native dictionary WebView focused through a key burst. Removing
      // it on the first arrow creates a short HWND focus hand-off in which the
      // immediately following real key can be lost. The page turn is queued
      // now; only the visual popup dismissal waits for the burst to settle.
      _dictionaryTurnDismissTimer?.cancel();
      _dictionaryTurnDismissTimer = Timer(
        const Duration(milliseconds: 180),
        () {
          if (mounted) clearDictionaryResult();
        },
      );
    }
    final String turn = action == MangaReaderInputAction.next ? 'next' : 'prev';
    unawaited(
      _mode.isContinuous ? _jumpToPageAnchor(turn) : _onMangaTurn(turn),
    );
  }

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.manga;

  /// 漫画在弹窗可见时**仍要**处理翻页与关词典：左右键关弹窗并翻页、关词典键只关
  /// 弹窗。旧桥把这三个键硬编码成 `ArrowLeft/ArrowRight/Escape`，用户改键后弹窗
  /// 持焦的路径仍按老键位响应；现在 token 表由注册表当前绑定导出，改键自动跟随。
  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions =>
      const <ShortcutAction>{
        ShortcutAction.mangaPageForward,
        ShortcutAction.mangaPageBackward,
        ShortcutAction.mangaDismissDict,
        // 「返回上一级」（默认 Esc）：弹窗持焦时也要能关弹窗。它在 universal scope，
        // [resolveDictionaryPopupInputToken] 会在 manga 未命中后回落到 universal。
        ShortcutAction.globalBack,
        ShortcutAction.globalToggleFullscreen,
      };

  static const Set<ShortcutAction> _kPopupPageTurnActions = <ShortcutAction>{
    ShortcutAction.mangaPageForward,
    ShortcutAction.mangaPageBackward,
  };

  /// 弹窗持焦时交回宿主的键：翻页动作**只交回裸 ← / →**（BUG-5364，与小说同一套
  /// [withPopupArrowPageTurnKeys]）。翻页动作的其余键位（PageDown / ↓ / ↑ / 空格）
  /// 留给弹窗滚动释义——此前整组翻页键位都被截走，弹窗里这些键一按就关弹窗翻页。
  /// 鼠标翻页键照旧交回（[dictionaryPopupForwardedActions] 仍含翻页动作，鼠标那条
  /// 落地判据不变）。
  @override
  DictionaryPopupInputSpec get dictionaryPopupInputSpec =>
      dictionaryPopupInputSpecArrowPageTurn(
        registry: appModel.shortcutRegistry,
        surface: ShortcutSurface.manga,
        forwardedActions: dictionaryPopupForwardedActions,
        pageTurnActions: _kPopupPageTurnActions,
      );

  @override
  bool onDictionaryPopupInputToken(String token) {
    // 鼠标 token 不参与「跨页方向校正」（那是方向键专属语义），交回基类按注册表
    // 动作直接执行（关词典）。
    if (MouseBinding.deserialize(token) != null) {
      return super.onDictionaryPopupInputToken(token);
    }
    return _handleNativeNavigationKey(token);
  }

  /// 词典弹窗渲染完成（指针唤出路径）：把 Flutter 焦点收回正文。
  ///
  /// 弹窗是纯原生 WebView，指针唤出它时 OS 焦点落在弹窗上。漫画在弹窗可见时
  /// **仍要**处理左右键（关弹窗并翻页）与 Escape（关弹窗），不收回这些键就全部
  /// 落空——弹窗层的宿主按键转发（`onHostInputToken` / `dictionaryPopupKeyToken`）
  /// 只覆盖弹窗自己收到的键，覆盖不了「焦点悬空」的情况。
  @override
  void onDictionaryPopupRendered(int index) {
    super.onDictionaryPopupRendered(index);
    _readerLookupOpen = true;
    unawaited(_syncAutoScrollPause());
    _focusOwnership.reclaim(FocusReclaimCause.popupRendered);
  }

  /// 查词会按住朗读 / 漫画有声（[_MangaReadAloudSupport.lookupOpened]）：制卡后
  /// 「关闭弹窗、不续播」先撤掉那份标记，随后 [onAllPopupsDismissed] 就不恢复播放。
  @override
  void dropLookupPauseMark() => _readAloud.dropLookupPauseMark();

  /// 整条查词弹窗栈关闭：键盘所有权无条件回到正文，否则用户被困死（收不到任何键）。
  /// BUG-2554：同时清掉覆盖层里的被查词高亮（fire-and-forget，半销毁 WebView 上
  /// eval 抛也不能阻断焦点归还）。
  @override
  void onAllPopupsDismissed() {
    super.onAllPopupsDismissed();
    _readerLookupOpen = false;
    unawaited(_syncAutoScrollPause());
    _readAloud.lookupClosed(MangaLookupSource.page, resume: true);
    _focusOwnership.reclaim(FocusReclaimCause.popupDismissed);
    unawaited(_clearMangaSelectionHighlight());
  }

  Future<void> _clearMangaSelectionHighlight() async {
    try {
      await _controller?.evaluateJavascript(
        source: ReaderSelectionScripts.clearInvocation(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.clearHighlight', e, stack);
    }
  }

  /// BUG-2554：查词后把命中的字符 Range 放进 CSS Highlight（覆盖层文档里有对应的
  /// `::highlight(fushi-selection)` 规则）。与阅读器 `_highlightAndShowPopup` 同一
  /// 解耦范式：弹窗先显示，高亮异步一跳后落地；count<=0（无词典结果）不画。
  Future<void> _highlightMangaSelection(int highlightCount) async {
    final InAppWebViewController? controller = _controller;
    if (highlightCount <= 0 || controller == null) return;
    try {
      await controller.evaluateJavascript(
        source: ReaderSelectionScripts.highlightInvocation(highlightCount),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.highlight', e, stack);
    }
  }

  /// 注册表解析 → 跨页方向校正 → 上下文门控。键盘路径与 WebView 桥回传路径共用，
  /// 保证「改键」对两条路径同时生效（否则改了键，WebView 持焦时又变回默认键位）。
  ///
  /// [physicalKey] 只由 Flutter 键盘路径传入（BUG-2948：macOS 上 Shift+/ 的逻辑键是
  /// `question`，由注册表按物理键收拢）；WebView 桥回传的是按 DOM `code` 拼的注册表
  /// token，本就是表内键名，不需要。
  MangaReaderInputAction? _resolveMangaKeyAction(
    LogicalKeyboardKey key,
    Set<ModifierKey> modifiers, {
    PhysicalKeyboardKey? physicalKey,
  }) {
    final FushiShortcutRegistry registry = appModel.shortcutRegistry;
    // 分派计划 [ShortcutSurface.manga]：manga → 「返回上一级」（universal，默认
    // Esc）→ global。本页专属键永远优先；跨页方向校正只作用于翻页动作，globalBack
    // 原样穿过。
    final ShortcutAction? bound = registry.resolve(
      ShortcutSurface.manga,
      KeyboardShortcutInput(
        key,
        modifiers: modifiers,
        physicalKey: physicalKey,
      ),
    );
    final ShortcutAction? corrected =
        resolveMangaArrowPageTurn(
          key: key,
          modifiers: modifiers,
          rtl: _spreadDirection == 'rtl',
          boundAction: bound,
          reverse: appModel.mangaReverseArrowPageTurn,
        ) ??
        bound;
    // 有声在场：裸空格 / 左右键默认改作播放暂停 / 上下句（与有声书同一惯例）。
    final ShortcutAction? audio = resolveMangaAudioKeyTakeover(
      key: key,
      modifiers: modifiers,
      pageAction: corrected,
      audioActive: _readAloud.active,
      dictionaryShown: isDictionaryShown,
    );
    return MangaFushiPage.inputActionForShortcut(
      action: audio ?? corrected,
      crossPageStep:
          key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight,
      dictionaryShown: isDictionaryShown,
      mode: _mode,
    );
  }

  /// 手柄按钮 → 本页输入动作（桌面轮询 [GamepadButtonIntent] 与 Android 原生
  /// gameButton* 键事件汇合到同一入口，与阅读器 `_handleGamepadButton` 同构）。
  ///
  /// 解析阶梯与键盘路径一致：manga scope 优先，未命中兜底 universal（「返回上一
  /// 级」，默认手柄 B）——所以手柄 B 走的是与 Esc 相同的两级阶梯（弹窗可见先关
  /// 弹窗、没弹窗才退出漫画），而不是 GamepadService 的全局 maybePop 兜底直接退页。
  /// D-pad 左/右经 [resolveMangaDpadPageTurn] 按跨页方向（日漫默认 rtl）校正。
  ///
  /// 手柄翻页键一律**跨页步进**语义（crossPageStep: true）：手柄没有原生滚动路径，
  /// webtoon 模式下也该用锚点跳页；弹窗可见时关弹窗并翻页。
  ///
  /// 解析经 [resolveSurfaceGamepadButton] 按分派计划（[ShortcutSurface.manga]）走：
  /// 查词弹窗可见时覆盖层在层表里的位置由计划决定，命中弹窗动作就地在弹窗上执行完，
  /// `ranOnPopup` 为 true（页面不再执行）。
  ({MangaReaderInputAction? action, bool ranOnPopup})
  _resolveMangaGamepadAction(GamepadButton button) {
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          appModel.shortcutRegistry,
          ShortcutSurface.manga,
          button,
        );
    if (hit != null && hit.ranOnPopup) {
      return (action: null, ranOnPopup: true);
    }
    final ShortcutAction? bound = hit?.action;
    final ShortcutAction? corrected =
        resolveMangaDpadPageTurn(
          button: button,
          rtl: _spreadDirection == 'rtl',
          boundAction: bound,
        ) ??
        bound;
    return (
      action: MangaFushiPage.inputActionForShortcut(
        action: corrected,
        crossPageStep: true,
        dictionaryShown: isDictionaryShown,
        mode: _mode,
      ),
      ranOnPopup: false,
    );
  }

  /// 消费一枚手柄按钮；false 交回 GamepadService 的兜底（A=激活、dpad=移焦）。
  bool _handleGamepadButton(GamepadButton button) {
    final ({MangaReaderInputAction? action, bool ranOnPopup}) resolved =
        _resolveMangaGamepadAction(button);
    if (resolved.ranOnPopup) return true;
    final MangaReaderInputAction? action = resolved.action;
    if (action == null) return false;
    _executeReaderInputAction(action, source: _MangaReaderInputSource.gamepad);
    return true;
  }

  /// 鼠标按钮 → 本页动作。与 [_resolveMangaKeyAction] 共用同一个上下文门控
  /// [MangaFushiPage.inputActionForShortcut]，所以「弹窗可见时让位 / webtoon 纵向让位
  /// 原生滚动」两条既有语义对鼠标一并成立。
  ///
  /// `crossPageStep: false`：跨页步进语义是**方向键专属**（左右方向键要按 rtl 校正
  /// 朝向），鼠标按钮没有方向可言，与空格/PageDown 这类前进键同类。
  MangaReaderInputAction? _resolveMangaMouseAction(int button) {
    final ShortcutAction? bound = resolveMouseBindingActionForButton(
      registry: appModel.shortcutRegistry,
      button: button,
      surface: ShortcutSurface.manga,
    );
    return MangaFushiPage.inputActionForShortcut(
      action: bound,
      crossPageStep: false,
      dictionaryShown: isDictionaryShown,
      mode: _mode,
    );
  }

  /// 漫画页 Flutter 侧的鼠标绑定入口（挂在 build 的页面根 [Listener] 上）。
  void _handleMangaPointerDown(PointerDownEvent event) {
    // BUG-2031 审查②：两条腿的互斥必须是**构造性**的，不能只门控一侧。
    //
    // 原先只有 JS 那条腿带 [hostOwnsWebViewPointerInput] 门控，本 Flutter 腿是**无条件
    // 挂载**的，注释却写着「两条路按平台互斥」。那个判据是从查词弹窗那边提上来的——
    // 弹窗在 Android 上是独立 Activity，确实在 Flutter 命中树之外；但本页正文的 WebView
    // 是**树内 platform view**，祖先 [Listener] 照样收得到指针（同一条「opaque 只排除
    // 兄弟、不排除祖先」的事实）。于是非 Windows 上同一次按下可能被 Flutter 腿与 JS 腿
    // 各执行一次，而 JS 腿没有 pointer id、无法参与认领协议。
    //
    // 补上这道门后，任一平台恒只有一条腿活着。代价是非 Windows 上**页面外壳**（正文
    // WebView 之外）的鼠标绑定不生效——那恰是本轮之前的行为（本页当时根本没有 Flutter
    // 侧鼠标腿），故不是回归；正文区照常由 JS 腿覆盖完整阶梯。
    if (!hostOwnsWebViewPointerInput) return;
    final int? button = domMouseButtonFromPointerButtons(event.buttons);
    if (button == null) return;
    final MangaReaderInputAction? action = _resolveMangaMouseAction(button);
    if (action == null) return;
    dispatchClaimedMouseAction(
      event,
      () {
        _executeReaderInputAction(
          action,
          source: _MangaReaderInputSource.mouse,
        );
        return true;
      },
      onHeldRepeat: () =>
          mounted &&
          _runHeldMouseRepeat(action, source: _MangaReaderInputSource.mouse),
    );
  }

  /// 鼠标键按住的一次连发（Flutter 指针腿与 WebView 鼠标桥共用）：与键盘长按同一个
  /// [_heldInputVerdict]——平移 / 上一句下一句照常连发，翻页等上一页动画落定才放行，
  /// 其余动作一次一按。返回 false = 这个动作不连发，调用方据此停掉连发。
  bool _runHeldMouseRepeat(
    MangaReaderInputAction action, {
    required _MangaReaderInputSource source,
  }) {
    switch (_heldInputVerdict(action)) {
      case _MangaHeldInputVerdict.notRepeatable:
        return false;
      case _MangaHeldInputVerdict.throttled:
        return true;
      case _MangaHeldInputVerdict.accept:
        _executeReaderInputAction(action, source: source);
        return true;
    }
  }

  /// 返回**本次是否真的执行了**动作。BUG-2031：查词弹窗 barrier 那条路要靠这个
  /// 回答决定要不要向 `MouseBindingDispatch` 认领这次鼠标按下。
  ///
  /// [repeat] = 翻页键桥回传的 `e.repeat`（长按的自动重复），按 [_heldInputVerdict]
  /// 与 Flutter 持焦路径同一判据放行 / 节流 / 丢弃。
  bool _handleNativeNavigationKey(String key, {bool repeat = false}) {
    // 鼠标桥回传的是 `Mouse<n>`（与键盘 token 取值域天然不相交：
    // `InputBinding.deserialize('Mouse3')` 与 `MouseBinding.deserialize('Escape')`
    // 都是 null），故先试鼠标、再试键盘，不需要额外的类型标记位。与查词弹窗桥
    // [resolveDictionaryPopupInputToken] 同一范式。
    final MouseBinding? mouse = MouseBinding.deserialize(key);
    if (mouse != null) {
      final MangaReaderInputAction? mouseAction = _resolveMangaMouseAction(
        mouse.button,
      );
      if (mouseAction == null) return false;
      // 鼠标桥的按住连发（`webViewMouseHoldRepeatScript`）：返回 false 让页内停掉连发。
      if (repeat) {
        return _runHeldMouseRepeat(
          mouseAction,
          source: _MangaReaderInputSource.nativeWebView,
        );
      }
      _executeReaderInputAction(
        mouseAction,
        source: _MangaReaderInputSource.nativeWebView,
      );
      return true;
    }
    // token 按 [InputBinding.serialize] 解析：正文 WebView 的桥发裸 `event.key`
    // （`ArrowLeft`），弹窗桥发注册表 token（可能是任意键名、可能带修饰键前缀），
    // 两者都能被同一个 deserialize 吃下——旧的三分支 switch 只认硬编码的方向键与
    // Escape，用户把翻页/关词典改绑到别的键后，WebView 持焦的这条路径就整个失效。
    // 用 [InputBinding.fromBridgeToken]（deserialize 的超集）：命令键桥按
    // [InputBinding.bridgeToken] 生成键表，小键盘键回传的是 DOM code（`Numpad1`）
    // 而不是持久化 token `#<keyId>`。
    // `Esc` 是旧浏览器对 Escape 的别名，不在注册表键名表里，单独归一。
    final InputBinding? binding = key == 'Esc'
        ? const InputBinding(key: LogicalKeyboardKey.escape)
        : InputBinding.fromBridgeToken(key);
    if (binding == null) return false;
    final MangaReaderInputAction? action = _resolveMangaKeyAction(
      binding.key,
      binding.modifiers,
    );
    if (action == null) return false;
    if (repeat) {
      switch (_heldInputVerdict(action)) {
        case _MangaHeldInputVerdict.notRepeatable:
          return false;
        case _MangaHeldInputVerdict.throttled:
          return true;
        case _MangaHeldInputVerdict.accept:
          break;
      }
    }
    _executeReaderInputAction(
      action,
      source: _MangaReaderInputSource.nativeWebView,
    );
    return true;
  }

  @override
  void onDismissBarrierPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final MangaReaderInputAction? action = MangaFushiPage.wheelInputAction(
      event.scrollDelta,
    );
    if (action == null) return;
    clearDictionaryResult();
    final String turn = action == MangaReaderInputAction.next ? 'next' : 'prev';
    unawaited(
      _mode.isContinuous ? _jumpToPageAnchor(turn) : _onMangaTurn(turn),
    );
  }

  /// webtoon 滚动报告：从 JS 量得的视口更新页内 fraction + 当前页/spread。
  /// 整本单文档，滚动**绝不**重载——只更新进度与制卡卡图。[fraction] 是视口顶
  /// 所在页的**页内**归一化偏移（与 `__mangaScrollToSpread` 恢复口径一致）。
  Future<void> _onMangaScroll(String payloadJson) async {
    if (!_mode.isContinuous || _spreads.isEmpty) return;
    final Object? decoded = jsonDecode(payloadJson);
    if (decoded is! Map) return;
    final Object? visible = decoded['visiblePages'];
    _viewportOcrPages = visible is List
        ? visible.whereType<num>().map((num page) => page.toInt()).toList()
        : null;
    final double fraction = (decoded['fraction'] as num?)?.toDouble() ?? 0;
    final int topSpread =
        ((decoded['topPage'] as num?)?.toInt() ?? _currentSpread)
            .clamp(0, _spreads.length - 1)
            .toInt();
    _currentFraction = fraction.clamp(0.0, 1.0);
    final bool spreadChanged = topSpread != _currentSpread;
    _currentSpread = topSpread;
    if (spreadChanged) {
      _noteEinkPageTurn();
      await _replaceSpreadOcr(topSpread);
      _updateCurrentPageImagePath();
    }
    _recordProgress();
  }

  /// 解析当前 spread 首页图的绝对文件路径，作为 Anki 卡图（ERRATA C2——
  /// [onMineFromPopup] 经 [_currentPageImagePath] 读回）。加载/翻页/滚动/切模式
  /// 全路径调用；缺文件/解析失败置 null（卡图省略而非坏引用）。
  void _updateCurrentPageImagePath() {
    final MokuroPayload? payload = _payload;
    final String? imagesDir = _imagesDir;
    if (payload == null || imagesDir == null || _spreads.isEmpty) {
      _currentPageImagePath = null;
      return;
    }
    final int page = MangaFushiPage.firstPageOfSpread(_spreads, _currentSpread);
    if (page < 0 || page >= payload.images.length) {
      _currentPageImagePath = null;
      return;
    }
    // 在线直读章还没取到的页 → null，制卡时再经 [_currentMangaPageFile] 现取。
    _currentPageImagePath = MangaFushiPage.cachedMangaPageImage(
      payload,
      imagesDir,
      _pageSession,
      page,
    );
  }

  /// 视口里的页（连续模式按 JS 报告的视口，分页模式按当前 entry）。窗口就绪时据此
  /// 补挂已有的 OCR 框。
  List<int> _visibleOverlayPages() {
    final MokuroPayload? payload = _payload;
    if (payload == null) return <int>[];
    final (int start, int end) = _visiblePageRange();
    final Iterable<int> pages = _mode.isContinuous && _viewportOcrPages != null
        ? _viewportOcrPages!
        : <int>[for (int page = start; page < end; page++) page];
    return pages
        .where((int page) => page >= 0 && page < payload.images.length)
        .toList();
  }

  /// 顶栏「识别本卷」：只在手动模式、本卷还没识别过、也没有任务在跑 / 排队时出现。
  bool get _showManualVolumeOcrAction =>
      !_noChapterOcr &&
      (_readerPreferences.ocrTrigger == 'manual' || _lensAutoOcrDeclined) &&
      !_volumeOcrSettled &&
      !_wholeVolumeOcrRunning &&
      !_volumeOcrQueued;

  /// 当前章没有可供 OCR 读写的章目录：「本章未下载」态，或在线直读章（OCR 只对
  /// 下载完成的章在阅读器外起，设计稿 2026-09-12 §1.2 / §1.3）。
  bool get _noChapterOcr => _chapterNotDownloaded || _streamingChapter;

  /// 顶栏「重新识别本卷」：本卷已识别过、也没有任务在跑 / 排队时出现。自动路径对
  /// 已识别的卷永不重排（不重送 Lens），换引擎重跑 / 识别质量不满意只能从这里来。
  bool get _showRerunVolumeOcrAction =>
      !_noChapterOcr &&
      _volumeOcrSettled &&
      !_wholeVolumeOcrRunning &&
      !_volumeOcrQueued;

  /// 打开整卷 OCR 向导（可选引擎，含外部 mokuro / 已配对主机），整卷重跑本卷 / 本章
  /// 并把任务交给注册表；完成后由既有的观察链（[_syncVolumeOcrJob]）热替换正文。
  Future<void> _rerunVolumeOcr() async {
    final EpubBookRow? row = _bookRow;
    if (!mounted || row == null || _payload == null || _noChapterOcr) {
      return;
    }
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    final MangaOcrBackgroundJob? job = await MangaModule.openBookOcr(
      context: context,
      db: appModel.database,
      book: row,
      startPage: _currentPage,
      onlyMissing: false,
    );
    if (job == null || !mounted) return;
    unawaited(
      _ocrRegistry.enqueue(
        job: job,
        mangaJsonPath: p.join(directory, row.epubPath),
      ),
    );
    _syncVolumeOcrJob();
  }

  /// 注册表任务集合变化（起了 / 结束了 / 入队了 / 轮到了）：刷新「排队中」胶囊，
  /// 并在本卷的任务开跑时接上观察——排在同书上一章之后的任务、作品页或下载钩子
  /// 排的任务都从这里接回，不依赖是谁排的。
  void _syncVolumeOcrJob() {
    final EpubBookRow? row = _bookRow;
    if (!mounted || row == null || _payload == null || _noChapterOcr) {
      return;
    }
    final bool queued = _ocrRegistry
        .queuedDirectories(widget.bookKey)
        .any(
          (String directory) => p.equals(
            directory,
            rootRegistry.localPathOrEmpty(row.extractDir),
          ),
        );
    if (queued != _volumeOcrQueued) setState(() => _volumeOcrQueued = queued);
    if (_observedOcrJob == null) {
      _reattachRunningOcrJob(rootRegistry.localPathOrEmpty(row.extractDir));
    }
    // 排队的任务被放弃 / 结束了又没接上新任务：朗读等的页文字不会再来。
    _readAloud._settleOrphanWaiters();
  }

  /// 进入即整卷识别：本卷 / 本章还没识别过就排一个整卷任务，从当前页开始跑。
  ///
  /// 开书完成、设置面板改了引擎 / 触发方式时各调一次；[userInitiated] 是手动模式
  /// 下顶栏的「识别本卷」。自动路径在本页实例里对同一目录只排一次（用户取消 / 任务
  /// 失败后不会被下一次设置变更悄悄排回去）；没有可用引擎不记账，下完模型再调就会排。
  Future<void> _maybeStartVolumeOcr({bool userInitiated = false}) async {
    // 直读章没有整卷任务可排，走页级的边看边识别（设置面板改了触发方式 / 引擎
    // 时也经这里进来）。
    if (_streamingChapter && !userInitiated) {
      unawaited(_maybeStartStreamingOcr());
      return;
    }
    final EpubBookRow? row = _bookRow;
    if (!mounted ||
        row == null ||
        _payload == null ||
        _loadFailed ||
        _noChapterOcr ||
        _sourceReviewActive ||
        (_volumeOcrSettled && !_volumeOcrRelayoutCandidate) ||
        _volumeOcrStarting) {
      return;
    }
    // 已识别、只缺行几何的本地卷：只补几何，不是新的一次识别——不看触发方式，
    // 也不接受除本地引擎之外的任何引擎（BUG-2813）。
    final bool relayout = _volumeOcrSettled && _volumeOcrRelayoutCandidate;
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    if (relayout) {
      final bool canRelayout = await _localEngineCanRelayout(directory);
      if (!mounted) return;
      if (!canRelayout) {
        // 当前本地模型推不出这份旧缓存（换了本地模型或模型文件）：排下去就是一次
        // 整卷重新识别而不是升级，自动路径什么都不做，本页也不再为它排。
        setState(() => _volumeOcrRelayoutCandidate = false);
        return;
      }
    }
    final String enginePreference = appModel.mangaOcrEnginePreference;
    if (_lensAutoOcrDeclinedFor != null &&
        _lensAutoOcrDeclinedFor != enginePreference) {
      _lensAutoOcrDeclinedFor = null;
    }
    if (!userInitiated &&
        ((!relayout && _readerPreferences.ocrTrigger == 'manual') ||
            _volumeOcrScheduledDirs.contains(directory))) {
      return;
    }
    _volumeOcrStarting = true;
    try {
      final MangaReaderVolumeOcrOutcome outcome =
          await startMangaReaderVolumeOcr(
            bookKey: widget.bookKey,
            imageDirPath: directory,
            mangaJsonPath: p.join(directory, row.epubPath),
            volumeTitle: _volumeDisplayTitle,
            startPage: _currentPage,
            engines:
                widget.ocrEnginesOverride ??
                MangaOcrWizardEngines.resolve(
                  context: context,
                  db: appModel.database,
                ),
            registry: _ocrRegistry,
            preference: MangaOcrEnginePreferenceKey.fromKey(enginePreference),
            lensLanguage: appModel.mangaOcrLensLanguage,
            requiredEngine: relayout ? MangaOcrEngineId.localOnnx : null,
            confirmLensUpload: () async {
              if (!userInitiated && _lensAutoOcrDeclined) return false;
              if (!mounted) return false;
              final bool accepted =
                  await (widget.lensDisclosureOverride ??
                      ensureGoogleLensDisclosure)(context);
              if (!accepted && !userInitiated) {
                _lensAutoOcrDeclinedFor = enginePreference;
              }
              return accepted;
            },
          );
      if (!mounted ||
          _noChapterOcr ||
          _bookRow == null ||
          !p.equals(
            rootRegistry.localPathOrEmpty(_bookRow!.extractDir),
            directory,
          )) {
        return;
      }
      switch (outcome) {
        case MangaReaderVolumeOcrQueued():
        case MangaReaderVolumeOcrAlreadyScheduled():
          _volumeOcrScheduledDirs.add(directory);
          if (_volumeOcrNoEngine) setState(() => _volumeOcrNoEngine = false);
          _syncVolumeOcrJob();
        case MangaReaderVolumeOcrNotApplicable():
          // 行几何升级只交给本地引擎；偏好已换成别的引擎就保持原样。
          _volumeOcrScheduledDirs.add(directory);
        case MangaReaderVolumeOcrNoEngine() when relayout:
          // 本地模型被删了：旧结果照常可用，不挂「没有引擎」胶囊。
          _volumeOcrScheduledDirs.add(directory);
        case MangaReaderVolumeOcrNoEngine():
          if (userInitiated) {
            FushiToast.show(
              msg: t.manga_reader_ocr_unavailable,
              severity: ToastSeverity.error,
            );
          }
          setState(() => _volumeOcrNoEngine = true);
          _readAloud._failWaiters(MangaPageTextUnavailableReason.noEngine);
        case MangaReaderVolumeOcrLensDeclined():
          // 刷新顶栏：拒绝后「识别本卷」要出现。
          setState(() {});
          _readAloud._failWaiters(MangaPageTextUnavailableReason.lensDeclined);
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.autoVolumeOcr',
        error,
        stack,
      );
      _readAloud._failWaiters(MangaPageTextUnavailableReason.failed);
    } finally {
      _volumeOcrStarting = false;
      // 探测引擎 / 等授权期间换了章：上面因目录不符直接返回，而新章那次调用又被
      // _volumeOcrStarting 挡掉了——这里替新章补排一次（按目录去重，不会循环）。
      final EpubBookRow? now = _bookRow;
      if (mounted &&
          now != null &&
          !p.equals(rootRegistry.localPathOrEmpty(now.extractDir), directory)) {
        unawaited(_maybeStartVolumeOcr());
      }
    }
  }

  /// 重进一本正在跑整卷 OCR 的书 / 章：接回注册表里的任务，HUD 从当前进度接着显示。
  ///
  /// 只接目录一致的任务：在线书按章各有章目录（`chapters/<digest>`），A 章的任务
  /// 不能把结果热替换到 B 章的页上。
  void _reattachRunningOcrJob(String imageRoot) {
    final MangaOcrRunningJob? running = _ocrRegistry.running(widget.bookKey);
    if (running == null) return;
    if (p.equals(running.job.managedDirectory, imageRoot)) {
      _observeWholeVolumeOcrJob(running);
    }
  }

  void _detachWholeVolumeOcrObserver() {
    unawaited(_wholeVolumeOcrSubscription?.cancel());
    _wholeVolumeOcrSubscription = null;
    _observedOcrJob = null;
    _readAloud._failWaiters(MangaPageTextUnavailableReason.cancelled);
    if (mounted && _wholeVolumeOcrRunning) {
      setState(() => _wholeVolumeOcrRunning = false);
    }
  }

  /// 让在跑的整卷任务（默认是正在观察的那个）改道到阅读器第 [pageIndex] 页。
  ///
  /// 交给任务的是这页的页身份（[mangaPageId]），不是页号：任务按自己枚举的目录
  /// 编页号，与本卷页表不一定一一对应（反馈 -5BJ11GqOk）。
  void _focusVolumeOcrOn(int pageIndex, {MangaOcrRunningJob? job}) {
    final MangaOcrRunningJob? target = job ?? _observedOcrJob;
    final MokuroPayload? payload = _payload;
    if (target == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return;
    }
    target.focusPage(mangaPageId(payload.images[pageIndex].url));
  }

  /// 读者翻页：在跑的整卷任务改道到这页。起点只在开跑时定一次，而手机上本地
  /// 模型一页几十秒、读者翻得比识别快，不改道的话翻到的页永远还没轮到，体感就是
  /// 「要等整卷识别完才能查词」。
  void _onReaderPageChanged() {
    _focusVolumeOcrOn(_pageNotifier.value);
    _streamOcr?.focus(_pageNotifier.value);
    _companion.publishNow();
    _controllerLookupTarget?.onPageChanged();
    _readAloud.onPageChanged(_pageNotifier.value);
  }

  /// 在线直读章的边看边识别：从读者当前页起识别眼前这页与后面几页，识别完一页
  /// 热替换一页（[MangaStreamPageOcr]）。手动触发模式下不自动识别；
  /// [userInitiated]（漫画朗读要这页的文字）不受触发方式限制。
  Future<void> _maybeStartStreamingOcr({bool userInitiated = false}) async {
    final MangaReaderSession? session = _pageSession;
    if (!mounted ||
        !_streamingChapter ||
        session is! OnlineMangaReaderSession ||
        _streamOcr != null ||
        _streamOcrStarting ||
        _sourceReviewActive ||
        (!userInitiated && _readerPreferences.ocrTrigger == 'manual')) {
      return;
    }
    final String enginePreference = appModel.mangaOcrEnginePreference;
    if (_lensAutoOcrDeclinedFor != null &&
        _lensAutoOcrDeclinedFor != enginePreference) {
      _lensAutoOcrDeclinedFor = null;
    }
    _streamOcrStarting = true;
    MangaStreamOcrSetup? setup;
    try {
      setup = await prepareMangaStreamOcr(
        imageDirPath: session.directory.path,
        engines:
            widget.ocrEnginesOverride ??
            MangaOcrWizardEngines.resolve(
              context: context,
              db: appModel.database,
            ),
        preference: MangaOcrEnginePreferenceKey.fromKey(enginePreference),
        lensLanguage: appModel.mangaOcrLensLanguage,
        confirmLensUpload: () async {
          if ((!userInitiated && _lensAutoOcrDeclined) || !mounted) {
            return false;
          }
          final bool accepted =
              await (widget.lensDisclosureOverride ??
                  ensureGoogleLensDisclosure)(context);
          if (!accepted && !userInitiated) {
            _lensAutoOcrDeclinedFor = enginePreference;
          }
          return accepted;
        },
      );
      // 引擎探测 / 等授权期间换了章或退出了：这个会话已经不是当前的。
      if (!mounted || !identical(_pageSession, session) || session.isClosed) {
        if (setup is MangaStreamOcrReady) {
          unawaited(setup.recognizer.close());
        }
        return;
      }
      switch (setup) {
        case MangaStreamOcrReady(
          :final MangaOcrEngineId engine,
          :final MangaStreamPageRecognizer recognizer,
          :final MangaStreamAiRefinement? ai,
        ):
          if (_volumeOcrNoEngine) setState(() => _volumeOcrNoEngine = false);
          final MangaStreamPageOcr ocr = MangaStreamPageOcr(
            pageCount: session.pageCount,
            pageFile: session.localFile,
            recognizer: recognizer,
            ai: ai,
            onAiError: (Object error, StackTrace stack) => ErrorLogService
                .instance
                .log('MangaFushiPage.streamOcrAi', error, stack),
            onPage: _applyStreamOcrPage,
            onPageFailed: _readAloud._pageTextFailed,
            onBusyChanged: (bool busy) {
              if (mounted && _streamOcrBusy != busy) {
                setState(() => _streamOcrBusy = busy);
              }
            },
            onError: (Object error, StackTrace stack) =>
                _onStreamOcrError(engine, error, stack),
          );
          _streamOcr = ocr;
          ocr.focus(_currentPage);
          // 启动期间登记的朗读等待者（当时识别器还不存在）：逐页按需识别，
          // 保证每一页都有结局，而不是只靠读者窗口碰巧覆盖到。
          for (final int page in _readAloud.waitingPages.toList()) {
            ocr.request(page);
          }
        case MangaStreamOcrNoEngine():
          setState(() => _volumeOcrNoEngine = true);
          _readAloud._failWaiters(MangaPageTextUnavailableReason.noEngine);
        case MangaStreamOcrLensDeclined():
          _readAloud._failWaiters(MangaPageTextUnavailableReason.lensDeclined);
        case MangaStreamOcrUnsupported():
          _readAloud._failWaiters(MangaPageTextUnavailableReason.failed);
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.streamOcr', error, stack);
      _readAloud._failWaiters(MangaPageTextUnavailableReason.failed);
    } finally {
      _streamOcrStarting = false;
      // 探测引擎 / 等授权期间换了章：新章那次调用被 _streamOcrStarting 挡掉了，
      // 这里替它补一次（新章不是直读章时直接返回）。
      if (mounted && !identical(_pageSession, session)) {
        unawaited(_maybeStartStreamingOcr());
      }
    }
  }

  /// 直读页识别完：只换这一页的文字层，不重建 WebView 文档、不打断阅读。
  void _applyStreamOcrPage(int pageIndex, MokuroImage page) {
    final MokuroPayload? current = _payload;
    if (!mounted ||
        !_streamingChapter ||
        current == null ||
        pageIndex < 0 ||
        pageIndex >= current.images.length) {
      return;
    }
    _putRecognizedPage(pageIndex, page);
  }

  /// Hot-swaps one page's recognised text into the payload and its overlay
  /// without rebuilding the WebView document (streaming page OCR, the
  /// companion's "OCR this page").
  void _putRecognizedPage(int pageIndex, MokuroImage page) {
    final MokuroPayload? current = _payload;
    if (current == null ||
        pageIndex < 0 ||
        pageIndex >= current.images.length) {
      return;
    }
    final MokuroImage existing = current.images[pageIndex];
    // url 保留直读占位那份（WebView 按它取图）；尺寸取识别时的真实像素，框坐标
    // 就在这个坐标系里。
    final MokuroImage merged = MokuroImage(
      url: existing.url,
      size: page.size,
      blocks: page.blocks,
    );
    final List<MokuroImage> images = List<MokuroImage>.of(current.images);
    images[pageIndex] = merged;
    setState(() {
      _payload = MokuroPayload(images: images, ocr: current.ocr);
    });
    _readAloud._pageTextArrived(pageIndex, merged);
    unawaited(_replacePageOcrOverlay(pageIndex, merged));
    _companion.publishNow();
  }

  void _onStreamOcrError(
    MangaOcrEngineId engine,
    Object error,
    StackTrace stack,
  ) {
    ErrorLogService.instance.log('MangaFushiPage.streamOcrPage', error, stack);
    if (!mounted || _streamOcrFailureNotified) return;
    _streamOcrFailureNotified = true;
    if (_showSystemOcrSetupFor(engine, error)) return;
    FushiToast.show(
      msg: '${t.manga_ocr_wizard_failed}: ${mangaOcrRunErrorMessage(error)}',
      severity: ToastSeverity.error,
    );
  }

  /// 系统 OCR 因「没有可用模型 / Play 服务」失败（BUG-4705）：弹本地化的引导弹窗
  /// （说明缺什么、能修的给修复入口、修不了的指向本机模型），不把原始异常
  /// `SystemOcrUnavailableException(model_unavailable)` 糊进 toast。返回 true = 已
  /// 由弹窗接管提示，调用方不必再弹 toast。
  bool _showSystemOcrSetupFor(MangaOcrEngineId engine, Object error) {
    if (!isSystemOcrModelUnavailableFailure(engine, error)) return false;
    if (_systemOcrSetupShown) return true;
    _systemOcrSetupShown = true;
    unawaited(
      showSystemOcrSetupDialog(
        context,
        language: appModel.mangaOcrLensLanguage,
        setup: widget.systemOcrSetupOverride ?? const MethodChannelSystemOcr(),
      ),
    );
    return true;
  }

  void _closeStreamOcr() {
    final MangaStreamPageOcr? ocr = _streamOcr;
    _streamOcr = null;
    _streamOcrBusy = false;
    if (ocr != null) unawaited(ocr.close());
    _readAloud._failWaiters(MangaPageTextUnavailableReason.cancelled);
  }

  /// 观察注册表里的任务：进度态、逐页热替换、完成刷新都从这里来。
  void _observeWholeVolumeOcrJob(MangaOcrRunningJob running) {
    if (identical(_observedOcrJob, running)) return;
    unawaited(_wholeVolumeOcrSubscription?.cancel());
    _observedOcrJob = running;
    // 接回的可能是下载钩子 / 作品页从第一页排的任务：先让它从读者眼前这页跑。
    _focusVolumeOcrOn(_currentPage, job: running);
    final MangaOcrBackgroundEvent? snapshot = running.lastEvent;
    setState(() {
      _wholeVolumeOcrRunning = true;
      _wholeVolumeOcrDone = snapshot?.pagesDone ?? 0;
      _wholeVolumeOcrTotal = snapshot?.pagesTotal ?? 0;
      _wholeVolumeOcrUploading = snapshot?.uploading ?? false;
      _wholeVolumeOcrAcceleration = null;
      _wholeVolumeOcrDegradeNotified = false;
    });
    _wholeVolumeOcrSubscription = running.events
        .asyncMap(_handleWholeVolumeOcrEvent)
        .listen(
          (_) {},
          onError: (Object error, StackTrace stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.wholeVolumeOcr',
              error,
              stack,
            );
            _readAloud._failWaiters(MangaPageTextUnavailableReason.failed);
            if (!mounted) return;
            setState(() => _wholeVolumeOcrRunning = false);
            if (_showSystemOcrSetupFor(running.job.engine, error)) return;
            FushiToast.show(
              msg:
                  '${t.manga_ocr_wizard_failed}: '
                  '${mangaOcrRunErrorMessage(error)}',
              severity: ToastSeverity.error,
            );
          },
          onDone: () {
            _wholeVolumeOcrSubscription = null;
            _observedOcrJob = null;
            _readAloud._settleOrphanWaiters();
            if (mounted && _wholeVolumeOcrRunning) {
              setState(() => _wholeVolumeOcrRunning = false);
            }
          },
        );
  }

  Future<void> _handleWholeVolumeOcrEvent(MangaOcrBackgroundEvent event) async {
    if (!mounted) return;
    _observeWholeVolumeOcrAcceleration(event.acceleration);
    if (event.finished) {
      await _finishWholeVolumeOcr(event);
      return;
    }
    setState(() {
      _wholeVolumeOcrDone = event.pagesDone;
      _wholeVolumeOcrTotal = event.pagesTotal;
      _wholeVolumeOcrUploading = event.uploading;
    });
    final MokuroImage? page = event.page;
    final MokuroPayload? current = _payload;
    if (page == null || current == null) return;
    // 按页身份对回本卷的页：event.pageIndex 是任务自己枚举目录得到的页号，目录里
    // 多一张不在页表里的图时与阅读器页号错开，按它写会把框挂到邻页（反馈
    // -5BJ11GqOk）。不在页表里的图（任务多识别的那张）没有可挂的页。
    final int? pageIndex = mangaPageIndexOf(
      current.images.map((MokuroImage image) => image.url),
      mangaPageId(page.url),
    );
    if (pageIndex == null) return;
    final List<MokuroImage> images = List<MokuroImage>.of(current.images);
    // 逐页进度只带 OCR 块：保留这页的 PDF 文字层（与落盘时同一合并规则）。
    final MokuroImage merged = preservePdfTextLayerPage(
      current.images[pageIndex],
      page,
    );
    images[pageIndex] = merged;
    setState(() {
      _payload = MokuroPayload(images: images, ocr: current.ocr);
    });
    _readAloud._pageTextArrived(pageIndex, merged);
    await _replacePageOcrOverlay(pageIndex, merged);
  }

  /// 记录并（首次）提示本次任务真正生效的执行后端。
  ///
  /// BUG-1163：GPU EP 被插件拒绝时实现会静默重建 CPU 会话；不提示的话用户在
  /// 整卷 OCR 上只会觉得「怎么这么慢」，无从判断自己根本没在用 GPU。
  void _observeWholeVolumeOcrAcceleration(MangaOcrAcceleration? acceleration) {
    if (acceleration == null) return;
    if (identical(acceleration, _wholeVolumeOcrAcceleration)) return;
    setState(() => _wholeVolumeOcrAcceleration = acceleration);
    if (!acceleration.degraded || _wholeVolumeOcrDegradeNotified) return;
    _wholeVolumeOcrDegradeNotified = true;
    FushiToast.show(
      msg: t.manga_ocr_acceleration_degraded(
        engine: acceleration.label,
        reason: acceleration.degradeReasons.join('; '),
      ),
      severity: ToastSeverity.warning,
    );
  }

  /// 当前 WebView 窗口文档里已挂上 OCR 框的页（[_replaceSpreadOcr] 维护的窗口）。
  Set<int> _loadedPageIndices() => <int>{
    for (final int spread in _loadedSpreads)
      if (spread >= 0 && spread < _spreads.length)
        ..._spreads[spread].pageIndices,
  };

  Future<void> _replacePageOcrOverlay(int pageIndex, MokuroImage page) async {
    final String boxes = mangaOcrBoxesHtml(page);
    final String textBoxSig = mangaTextBoxSignature(mangaTextBoxesOf(page));
    await _controller?.evaluateJavascript(
      source:
          'window.__mangaReplaceOcr && '
          'window.__mangaReplaceOcr($pageIndex, ${jsonEncode(boxes)}, '
          '${jsonEncode(textBoxSig)});',
    );
    _upscaleAfterOcrChange(pageIndex);
  }

  Future<void> _finishWholeVolumeOcr(MangaOcrBackgroundEvent event) async {
    // 落盘已由注册表在转发 finished 之前完成（BUG-2449）；这里只刷新本页显示。
    final MokuroPayload? payload = _observedOcrJob?.result;
    if (payload == null || !mounted) return;
    setState(() {
      _payload = payload;
      _volumeOcrSettled = true;
      _volumeOcrRelayoutCandidate = isMangaOcrRelayoutCandidate(payload.ocr);
      _wholeVolumeOcrDone = event.pagesTotal;
      _wholeVolumeOcrTotal = event.pagesTotal;
      _wholeVolumeOcrUploading = false;
      _wholeVolumeOcrRunning = false;
    });
    _readAloud._volumeSettled(payload);
    for (final int pageIndex in _loadedPageIndices()) {
      if (pageIndex >= 0 && pageIndex < payload.images.length) {
        await _replacePageOcrOverlay(pageIndex, payload.images[pageIndex]);
      }
    }
    // 整卷 OCR 只是就地重写已入库书的 manga.json，没有发生任何导入：这里必须用
    // OCR 语义的文案，不能复用向导的「漫画已导入」（用户在阅读器里跑完 OCR 却看到
    // 「导入已完成」）。
    FushiToast.show(msg: t.manga_ocr_done, severity: ToastSeverity.success);
  }

  /// HUD 取消按钮：这是用户**真停**任务的入口（区别于退出页面的仅不再观察）。
  void _cancelWholeVolumeOcr() {
    // 用户真停了：本页实例里不再自动把这一卷排回去（重开这卷才会续跑）。
    final String? directory = rootRegistry.tryResolveNullable(
      _bookRow?.extractDir,
    );
    if (directory != null) _volumeOcrScheduledDirs.add(directory);
    unawaited(_ocrRegistry.cancel(widget.bookKey));
    unawaited(_wholeVolumeOcrSubscription?.cancel());
    _wholeVolumeOcrSubscription = null;
    _observedOcrJob = null;
    _readAloud._failWaiters(MangaPageTextUnavailableReason.cancelled);
    if (mounted) {
      setState(() {
        _wholeVolumeOcrRunning = false;
        _wholeVolumeOcrDone = 0;
        _wholeVolumeOcrTotal = 0;
        _wholeVolumeOcrUploading = false;
      });
    }
  }

  // ── 查词（L7）────────────────────────────────────────────────────────

  /// 注册**全工程唯一**的 `onTextSelected` Dart handler（ERRATA H2）。触发它的
  /// pointerup 监听内嵌且仅存在于 [mangaWindowDocument]（L3），本方法绝不注册第二个
  /// pointerup。payload 解码成 [ReaderSelectionData] 转发 [processMangaSelection]，
  /// 镜像 reader_fushi 的现代形态（webview.part.dart）。
  void _registerSelectionHandlers(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'onTextSelected',
      callback: (List<dynamic> args) async {
        if (args.isEmpty) return;
        try {
          final Map<String, dynamic> payload =
              jsonDecode(args[0] as String) as Map<String, dynamic>;
          final ReaderSelectionData data = ReaderSelectionData.fromJson(
            payload,
          );
          if (kDebugMode && mounted) {
            setState(() => _debugOcrSelectedText = data.text);
          }
          await processMangaSelection(
            data,
            controllerLookup: payload['controllerLookup'],
          );
        } catch (e, stack) {
          ErrorLogService.instance.log('MangaFushi.onTextSelected', e, stack);
          debugPrint('[MangaFushi] onTextSelected error: $e');
        }
      },
    );
  }

  /// Capture the exact OCR page for subsequent mining. Local imports resolve
  /// synchronously; online chapters materialise that one page through the
  /// session cache. A generation guard prevents a slow old selection from
  /// overwriting a newer click.
  Future<void> _selectPageForMining(int? pageIndex) async {
    final int generation = ++_miningPageGeneration;
    _miningPageIndex = pageIndex;
    _miningChapterId = _shelfChapterKey;
    _miningPageImagePath = null;
    if (pageIndex == null) return;

    final MokuroPayload? payload = _payload;
    final String? imagesDir = _imagesDir;
    if (payload == null ||
        imagesDir == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return;
    }

    final String? local = MangaFushiPage.resolveMangaPageImage(
      payload,
      imagesDir,
      pageIndex,
    );
    if (local != null) {
      _miningPageImagePath = local;
      return;
    }

    final MangaReaderSession? session = _pageSession;
    if (session == null || pageIndex >= session.pageCount) return;
    try {
      final File? file = await session.localFile(pageIndex);
      if (!mounted || generation != _miningPageGeneration) return;
      _miningPageImagePath = file != null && await file.exists()
          ? file.path
          : null;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.selectedCardImage',
        error,
        stack,
      );
    }
  }

  /// 处理 OCR 文字命中后的选词 payload：记录所在句子（喂制卡/收藏）并在选区矩形上开查词
  /// 弹窗。词/句/矩形契约由纯函数 [dispatchMangaSelection] 承担（可单测）。
  ///
  /// [controllerLookup] 是手柄查词模式盖在 payload 上的令牌（点按 / 悬停为 null）：
  /// 认领到对应请求时，查询词截到它的右端上限，查完把高亮长度（无结果 / 去了副屏
  /// = 0）交回给模式。
  Future<void> processMangaSelection(
    ReaderSelectionData data, {
    Object? controllerLookup,
  }) async {
    final _MangaControllerLookupRequest? request = _controllerLookupTarget
        ?.takeRequest(controllerLookup);
    int matched = 0;
    try {
      matched = await _processMangaSelection(
        data,
        maxQueryGraphemes: request?.maxGraphemes,
        measureMatch: request != null,
      );
    } finally {
      request?.complete(matched);
    }
  }

  /// [processMangaSelection] 的本体；返回命中高亮长度（字素数），没查 / 无结果时为 0。
  /// 路由去副屏（副屏不回报命中长度）时，[measureMatch]（手柄查词模式）为 true 就在
  /// 本机按同一查询量出命中长度（[measureLookupMatchGraphemes]），否则 0。
  Future<int> _processMangaSelection(
    ReaderSelectionData data, {
    int? maxQueryGraphemes,
    bool measureMatch = false,
  }) async {
    if (!mounted) return 0;
    int matched = 0;
    _miningTextRect = _sentenceRectOf(data);
    _miningSentenceBlocks = _sentenceBlocksOf(data);
    // 查后从句首重播要知道查的是哪句（弹窗或副屏随后打开时认领，BUG-5024）。
    _readAloud.noteLookupSentence(_miningSentenceBlocks);
    final Size screen = MediaQuery.of(context).size;
    await dispatchMangaSelection(
      data,
      fallbackScreen: Size(screen.width, screen.height - _chromeTopInset),
      viewportOrigin: Offset(0, _chromeTopInset),
      maxQueryGraphemes: maxQueryGraphemes,
      selectPageForMining: _selectPageForMining,
      // 弹窗栈与 WebView 同是全出血 sibling（见 build 里的「屏幕尺寸 Stack」），
      // 坐标空间就是整屏 [screen]。
      chooseAnchor: (Rect groupRect, Rect? glyphRect, bool verticalWriting) =>
          choosePopupAnchor(
            preferred: groupRect,
            fallback: glyphRect,
            screen: screen,
            verticalWriting: verticalWriting,
          ),
      setSentence: (String sentence) {
        // TODO-956 下限兜底：句子派生不出时退回词本身，绝不让收藏/制卡拿到空句。
        final String resolved =
            ReaderSelectionScripts.resolveCurrentSentenceText(
              sentence,
              data.text,
            );
        _lastSentence = resolved;
        _lastSentenceOffset = data.sentenceOffset;
        appModel.currentMediaSource?.setCurrentSentence(
          selection: FushiTextSelection(text: resolved),
        );
      },
      search: (String term, Rect selectionRect, bool verticalWriting) async {
        // Dual-screen: the companion's Lookup tab shows it when it is up.
        if (await routeCompanionLookup(text: term, sentence: _lastSentence)) {
          if (measureMatch && mounted) {
            matched = await measureLookupMatchGraphemes(appModel, term);
          }
          return;
        }
        if (!mounted) return;
        // 查词时暂停在发起这一刻同步按住（与小说阅读器 `_pauseForLookup` 同一时点）：
        // 不等弹窗报「渲染完成」——热槽复用 / 渲染超时兜底 / 无结果占位都不报或报得
        // 很晚，播放会一直响到关弹窗（反馈 WrLFAXNkSw）。路由到副屏的查词由副屏那边
        // 的 companion 来源按住，这里只管页内弹窗；关弹窗仍由 [onAllPopupsDismissed]
        // 放手。
        _readAloud.lookupOpened(MangaLookupSource.page);
        _popupVerticalWriting = verticalWriting;
        prunePopupStack(0);
        final int highlightCount = await searchDictionaryResult(
          searchTerm: term,
          selectionRect: selectionRect,
          // Shift 悬停扫过 OCR 字时 JS 回传 fromHover，记成悬停查词。
          origin: data.fromHover ? LookupOrigin.hover : LookupOrigin.explicit,
        );
        matched = lookupMatchedGraphemes(term, highlightCount);
        if (!mounted) return;
        unawaited(_highlightMangaSelection(highlightCount));
      },
    );
    return matched;
  }

  /// 选区那句话在原页图上的归一化矩形：组号映射回该页 OCR 块求并集（同一次分组，
  /// 见 [mangaSentenceGroupBlockIndices]）。旧 payload / 无 OCR 时为 null。
  ({int pageIndex, Rect rect})? _sentenceRectOf(ReaderSelectionData data) {
    final int? pageIndex = data.mangaPageIndex;
    final int? group = data.mangaSentenceGroup;
    final MokuroPayload? payload = _payload;
    if (pageIndex == null ||
        group == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return null;
    }
    final Rect? rect = mangaSentenceGroupNormalizedRect(
      payload.images[pageIndex],
      group,
    );
    return rect == null ? null : (pageIndex: pageIndex, rect: rect);
  }

  /// 选区那句话的 OCR 块下标（与 [_sentenceRectOf] 同一次分组）。旧 payload / 无 OCR /
  /// 组号映射不到块时为 null。
  ({int pageIndex, List<int> blocks})? _sentenceBlocksOf(
    ReaderSelectionData data,
  ) {
    final int? pageIndex = data.mangaPageIndex;
    final int? group = data.mangaSentenceGroup;
    final MokuroPayload? payload = _payload;
    if (pageIndex == null ||
        group == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return null;
    }
    final List<int> blocks = mangaSentenceGroupBlockIndices(
      payload.images[pageIndex],
      group,
    );
    return blocks.isEmpty ? null : (pageIndex: pageIndex, blocks: blocks);
  }

  /// 制卡句子音频：本卷登记过漫画有声成品、清单仍对得上本卷当前 OCR、查词句子的块落
  /// 在某一句里时，从那一句的音频裁出（[resolveMangaMiningAudioClip]），写进新临时目录。
  /// 其余情况（含在线直读章、裁片失败）返回 null，卡片照常做、不带句子音频——句子音频
  /// 不做 TTS 兜底（BUG-172）。参数都是调用方在第一个 await 前定格的快照。
  ///
  /// 句子音频跟随播放音量（d7mXlstcv9，与有声书卡同一开关同一套换算）：[liveVolume]
  /// 是本卷正在朗读时播放器的音量；没在朗读时取本卷记住的有声音量（下次起播就是它，
  /// 所听即所得）。开关关 → 原始电平。
  Future<({String path, Directory dir})?> _mangaSentenceAudio({
    required MokuroPayload? payload,
    required int pageIndex,
    required List<int> blocks,
    required double? liveVolume,
  }) async {
    if (payload == null) return null;
    Directory? dir;
    try {
      final MangaMiningAudioClip? clip = resolveMangaMiningAudioClip(
        registration: await loadMangaAudio(appModel.database, widget.bookKey),
        payload: payload,
        pageIndex: pageIndex,
        blocks: blocks,
        headPadMs: appModel.miningAudioHeadPadMs,
        tailPadMs: appModel.miningAudioTailPadMs,
      );
      if (clip == null || !await File(clip.inputPath).exists()) return null;
      dir = await createScratchTemp('fushi_manga_sentence_audio_');
      final MiningMediaCompression compression = MiningMediaCompression.resolve(
        imageTier: appModel.miningImageQuality,
        audioTier: appModel.miningAudioQuality,
      );
      final bool followVolume = appModel.miningAudioFollowPlaybackVolume;
      final double? gainDb = audiobookMiningClipGainDb(
        followPlayback: followVolume,
        volume: followVolume
            ? liveVolume ??
                  await AudiobookRepository(
                    appModel.database,
                  ).readVolume(widget.bookKey)
            : null,
        curve: audiobookPlaybackVolumeCurve,
      );
      String? failure;
      final String? path = await TtsChannel.instance.extractAudioSegment(
        inputPath: clip.inputPath,
        startMs: clip.range.startMs,
        endMs: clip.range.endMs,
        outputPath: p.join(
          dir.path,
          'sentence.${immersionMiningAudioExtension()}',
        ),
        audioChannels: compression.audioChannels,
        audioBitrate: compression.audioBitrate,
        gainDb: gainDb,
        onFailure: (String summary) => failure = summary,
      );
      if (path == null) {
        ErrorLogService.instance.logDiagnostic(
          'MangaFushiPage.miningSentenceAudio',
          'sentence audio export failed: ${failure ?? 'unknown'}',
        );
        unawaited(_deleteTempDir(dir));
        return null;
      }
      return (path: path, dir: dir);
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.miningSentenceAudio',
        error,
        stack,
      );
      if (dir != null) unawaited(_deleteTempDir(dir));
      return null;
    }
  }

  // ── 制卡（L7）────────────────────────────────────────────────────────

  /// 「高级制卡」对话框的漫画图片分区：原页图 + 裁切预选。漫画没有句子音频 / 视频图。
  /// 只在知道查词命中的是哪一页时提供（旧 payload 不知道页，裁了也对不上）。
  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async {
    final int? pageIndex = _miningPageIndex;
    final MangaReaderSession? session = _pageSession;
    if (pageIndex == null ||
        session == null ||
        pageIndex < 0 ||
        pageIndex >= session.pageCount) {
      return AdvancedMiningSections.none;
    }
    final ({int pageIndex, Rect rect})? text = _miningTextRect;
    final Rect? textRect = text != null && text.pageIndex == pageIndex
        ? text.rect
        : null;
    final bool panelModelAvailable = await _ensurePanelDetector() != null;
    if (!mounted) return AdvancedMiningSections.none;

    // 预览与预选共用一次取页（在线章节可能要走网络 / 会话缓存）。
    Future<Uint8List?>? pageBytes;
    Future<Uint8List?> loadPage() =>
        pageBytes ??= _loadMiningPageBytes(session, pageIndex);

    Future<MangaCropSuggestions?> loadSuggestions() async {
      final Uint8List? bytes = await loadPage();
      if (bytes == null || !mounted) return null;
      final ({int width, int height})? size = await mangaPageOrientedSizeAsync(
        bytes,
      );
      if (size == null || !mounted) return null;
      final List<Rect> panels = await _miningPanels(pageIndex);
      return computeMangaCropSuggestions(
        pageIndex: pageIndex,
        pageSize: Size(size.width.toDouble(), size.height.toDouble()),
        panels: panels,
        textRect: textRect,
      );
    }

    return AdvancedMiningSections(
      mangaImage: AdvancedMiningMangaImageSection(
        loadPage: loadPage,
        loadSuggestions: loadSuggestions,
        panelModelAvailable: panelModelAvailable,
        // 下载完成由 downloadMangaPanelModel 推进模型修订号，本页的「不可用」缓存随之
        // 失效（见 [_panelModelUnavailableRevision]），紧接着的预选就能用上分镜。
        downloadPanelModel: kMangaPanelModelManifest.isVerified
            ? () => downloadMangaPanelModel()
            : null,
        panelModelSizeBytes: kMangaPanelModelManifest.bytes,
      ),
    );
  }

  Future<Uint8List?> _loadMiningPageBytes(
    MangaReaderSession session,
    int pageIndex,
  ) async {
    try {
      return (await session.page(pageIndex)).bytes;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.advancedMiningPage',
        error,
        stack,
      );
      return null;
    }
  }

  /// 制卡页 [pageIndex] 是否条漫长条（按 mokuro 给的原始像素尺寸，见
  /// [isMangaStripPage]）。看的是页面形状而不是阅读模式：普通漫画用 webtoon 模式
  /// 读时每页仍有分镜格，照样可以裁到分镜。没有 payload / 页越界 → false。
  bool _isStripPage(int pageIndex) {
    final MokuroPayload? payload = _payload;
    if (payload == null || pageIndex < 0) return false;
    if (pageIndex >= payload.images.length) return false;
    final MokuroSize size = payload.images[pageIndex].size;
    return isMangaStripPage(width: size.width, height: size.height);
  }

  /// 制卡用的分镜（归一化 [Rect]，阅读顺序）。条漫长条页没有分镜格；模型不可用 /
  /// 检测失败时为空——调用方据此退回文本外扩（对话框）或整页（一键制卡）。
  Future<List<Rect>> _miningPanels(int pageIndex) async {
    if (_isStripPage(pageIndex)) return const <Rect>[];
    if (await _ensurePanelDetector() == null) return const <Rect>[];
    final PanelDetectionResult result = await _detectPanels(pageIndex);
    if (!result.usable) return const <Rect>[];
    return result.panels.map(mangaPanelToRect).toList(growable: false);
  }

  /// 一键制卡「默认裁到所在分镜」：这句话所在分镜；没有文本位置 / 模型不可用 /
  /// 检测无命中一律 null（整页）。不按文本外扩去裁——自动裁错比不裁更糟。
  Future<Rect?> _autoPanelCropRect(int pageIndex, Rect? textRect) async {
    if (textRect == null) return null;
    final List<Rect> panels = await _miningPanels(pageIndex);
    return mangaContainingPanel(panels, textRect);
  }

  /// 从原页图（[pageImage] 文件，不是屏幕渲染）裁出 [crop]，按制卡图片质量档缩放编码，
  /// 写进一个新临时目录。解码失败（如 AVIF）/ 读写失败返回 null，调用方用整页原图。
  Future<({String path, Directory dir})?> _writeCroppedCover(
    String pageImage,
    Rect crop, {
    List<MiningMosaicRegion> mosaic = const <MiningMosaicRegion>[],
  }) async {
    Directory? dir;
    try {
      final Uint8List bytes = await File(pageImage).readAsBytes();
      final MiningMediaCompression compression = MiningMediaCompression.resolve(
        imageTier: appModel.miningImageQuality,
        audioTier: appModel.miningAudioQuality,
      );
      final MangaPageCropResult? cropped = await cropMangaPageAsync(
        bytes,
        left: crop.left,
        top: crop.top,
        right: crop.right,
        bottom: crop.bottom,
        maxLongEdge: compression.screenshotMaxLongEdge,
        quality: compression.screenshotQuality,
        mosaic: mosaic,
      );
      if (cropped == null) {
        ErrorLogService.instance.logDiagnostic(
          'MangaFushiPage.cropCover',
          'page image not decodable (${p.extension(pageImage)}), '
              'using whole page',
        );
        return null;
      }
      dir = await createScratchTemp('fushi_manga_crop_');
      // 扩展名跟着真实编码走：两个 Anki 后端都按扩展名推导媒体类型。
      final File out = File(p.join(dir.path, 'card.${cropped.extension}'));
      await out.writeAsBytes(cropped.bytes, flush: true);
      return (path: out.path, dir: dir);
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.cropCover', error, stack);
      if (dir != null) unawaited(_deleteTempDir(dir));
      return null;
    }
  }

  Future<void> _deleteTempDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.cropCleanup', error, stack);
    }
  }

  /// 查词弹窗里点「+」制卡。句子 = 最近一次查词的框内句（气泡即句子）；卡图 =
  /// **本次 OCR 命中页的文件路径**（旧 payload 才回退当前 spread 首页），直接传路径
  /// 经 [AnkiMiningContext.coverPath] 走 `{book-cover}`/`{card-image}` 通道。句子音频
  /// 只在本卷有漫画有声成品且命中这句时给（[_mangaSentenceAudio]），否则为 null。
  @override
  Future<MinePopupResult> onMineFromPopup(Map<String, String> fields) =>
      _mineFromPopup(fields);

  /// 新制与覆写（[overwriteNoteId] 非空，点 ✓ 选「覆盖这张」）共用这一条：句子、卡图
  /// （裁切 / 打码 / NSFW 模糊）、句子音频、出处链接都按同一份口径算，只有最后一步
  /// 分到 `mineEntry` / `updateMinedNote`。BUG-4933：此前覆写落到基类的空实现，点了
  /// 「覆盖」什么也不写、也不报错。覆写不计入制卡统计 / 历史，也不给「撤销」（撤销 =
  /// 删卡，会把被覆写的旧卡一并删掉）。
  Future<MinePopupResult> _mineFromPopup(
    Map<String, String> fields, {
    int? overwriteNoteId,
  }) async {
    // 本次请求的「高级制卡」覆盖项、制卡页与句子矩形都在第一个 await 之前同步读齐：
    // 制卡排队期间用户可能已经点了别的字，页面状态会被新选区改写。
    final MiningRequestOverrides? overrides = MiningRequestOverrides.readFrom(
      fields,
    );
    final int? miningPageIndex = _miningPageIndex;
    final ({int pageIndex, Rect rect})? miningText = _miningTextRect;
    final Rect? miningTextRect =
        miningText != null && miningText.pageIndex == miningPageIndex
        ? miningText.rect
        : null;
    final ({int pageIndex, List<int> blocks})? miningBlocks =
        _miningSentenceBlocks;
    final List<int>? miningSentenceBlocks =
        miningBlocks != null && miningBlocks.pageIndex == miningPageIndex
        ? miningBlocks.blocks
        : null;
    // 句子音频跟随播放音量：本卷正在朗读时的播放器音量，同样在第一个 await 前定格。
    final MangaAudioPlaybackDriver? readAloudAudio = _readAloud.audio;
    final double? miningAudioVolume =
        readAloudAudio != null &&
            !readAloudAudio.isDisposed &&
            readAloudAudio.bookKey == widget.bookKey
        ? readAloudAudio.volume
        : null;
    // 在线直读章不取成品音频（与 OCR「未下载不识别」一致）。
    final MokuroPayload? miningPayload = _streamingChapter ? null : _payload;
    final MangaCardImagePlan imagePlan = resolveMangaCardImagePlan(
      overrides: overrides,
      miningPageIndex: miningPageIndex,
      cropToPanelByDefault: appModel.mangaMiningCropToPanel,
      stripPage: miningPageIndex != null && _isStripPage(miningPageIndex),
    );
    final String? planDiagnostic = imagePlan.diagnostic;
    if (planDiagnostic != null) {
      ErrorLogService.instance.logDiagnostic(
        'MangaFushiPage.miningCrop',
        planDiagnostic,
      );
    }
    Directory? cropTempDir;
    Directory? sentenceAudioTempDir;
    final BaseAnkiRepository repo = ref.read(ankiRepositoryProvider);
    final SourceReviewSession? reviewSession = _sourceReviewSession;
    final String? bookUid = _bookUid;
    final String? title = _bookRow?.title;
    final int sentenceOffset = _lastSentenceOffset;
    final String rawPayloadJson = jsonEncode(fields);
    final CardSourceLink? sourceLink = bookUid == null
        ? null
        : CardSourceLink(
            kind: CardSourceKind.manga,
            uid: bookUid,
            bookKey: widget.bookKey,
            sourceId:
                reviewSession?.link.sourceId ?? CardSourceLink.newSourceId(),
            pageIndex: _miningPageIndex ?? _currentPage,
            chapterId: _miningPageIndex == null
                ? _shelfChapterKey
                : _miningChapterId,
          );
    try {
      final String sentence = _lastSentence.isNotEmpty
          ? _lastSentence
          : (fields['sentence'] ?? '');

      String? coverPath;
      String? pageImage = _miningPageIndex == null
          ? _currentPageImagePath
          : _miningPageImagePath;
      // 在线直读：翻页那一刻当前页可能还没落进会话缓存，制卡时现取一次。
      if (pageImage == null && _miningPageIndex == null && _streamingChapter) {
        pageImage = (await _currentMangaPageFile())?.path;
      }
      if (imagePlan.kind != MangaCardImageKind.omit &&
          pageImage != null &&
          File(pageImage).existsSync()) {
        // mokuro 页图自带合法图片扩展名；仅无扩展名的裁剪输出需要补 .png（M2）。
        coverPath = await ensureMangaCoverPng(pageImage);
        final Rect? cropRect = switch (imagePlan.kind) {
          MangaCardImageKind.crop => imagePlan.crop,
          MangaCardImageKind.autoPanel => await _autoPanelCropRect(
            miningPageIndex!,
            miningTextRect,
          ),
          MangaCardImageKind.wholePage || MangaCardImageKind.omit => null,
        };
        if (cropRect != null) {
          // 从原图裁；任何一步失败都保留上面的整页原图，不让裁切弄丢卡图。
          // 例外：用户打了码——失败就不要卡图，绝不把没打码的整页送进卡片。
          final ({String path, Directory dir})? cropped =
              await _writeCroppedCover(
                pageImage,
                cropRect,
                mosaic: imagePlan.mosaic,
              );
          if (cropped != null) {
            coverPath = cropped.path;
            cropTempDir = cropped.dir;
          } else if (imagePlan.mosaic.isNotEmpty) {
            coverPath = null;
            ErrorLogService.instance.logDiagnostic(
              'MangaFushiPage.miningMosaic',
              'mosaic failed, card image omitted',
            );
          }
        }
      }

      // NSFW 漫画 +「制卡图片也模糊」：页图 / 裁切图换成模糊副本（失败则不带图）。
      coverPath = await resolveNsfwCardImagePath(
        db: appModel.database,
        path: coverPath,
        blurCardImages: appModel.prefsRepo.blurNsfwCardImages,
        kind: TagHostKind.epub,
        entryKey: widget.bookKey,
      );
      // 句子音频：漫画有声成品里命中这句的那一句（设计 §3）；「高级制卡」选了不要音频
      // 就不取。
      String? sentenceAudioPath;
      if (miningPageIndex != null &&
          miningSentenceBlocks != null &&
          !(overrides?.omitAudio ?? false)) {
        final ({String path, Directory dir})? audio = await _mangaSentenceAudio(
          payload: miningPayload,
          pageIndex: miningPageIndex,
          blocks: miningSentenceBlocks,
          liveVolume: miningAudioVolume,
        );
        sentenceAudioPath = audio?.path;
        sentenceAudioTempDir = audio?.dir;
      }
      final AnkiMiningContext miningContext = AnkiMiningContext(
        sentence: sentence,
        documentTitle: title,
        coverPath: coverPath,
        sentenceAudioPath: sentenceAudioPath,
        sentenceOffset: sentenceOffset,
        sourceLink: sourceLink,
        source: AnkiMiningSource.manga,
        bookTitleTag: appModel.autoAddBookNameToTags
            ? BaseAnkiRepository.sanitizeTitleTag(title)
            : null,
      );

      FushiToast.showMine(
        msg: t.card_mining_pending,
        status: MineToastStatus.pending,
        term: fields['expression'],
        reading: fields['reading'],
      );
      final MineOutcome outcome = reviewSession != null
          ? await runWithLookupPopupHidden(
              () => reviewSession.mine(
                rawPayloadJson: rawPayloadJson,
                context: miningContext,
              ),
            )
          : overwriteNoteId != null
          ? await repo.updateMinedNote(
              noteId: overwriteNoteId,
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            )
          : await repo.mineEntry(
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            );
      final described = describeMineOutcome(
        outcome,
        overwrite: reviewSession != null || overwriteNoteId != null,
      );
      if (described.record && reviewSession == null) {
        unawaited(_recordMinedCount());
        unawaited(
          _recordMinedSentence(
            fields: fields,
            sentence: sentence,
            title: title,
            // 在线章的页码离开章身份没有意义（制卡历史没有章 key 列），只给本地卷记页。
            pageIndex: sourceLink?.chapterId == null
                ? sourceLink?.pageIndex
                : null,
            noteId: outcome.noteId,
          ),
        );
      }
      if (described.success) {
        FushiToast.showMine(
          msg: described.message,
          status: described.status,
          detail: described.detail,
          term: fields['expression'],
          reading: fields['reading'],
          // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
          action: reviewSession != null || overwriteNoteId != null
              ? null
              : mineResultToastAction(repo, outcome),
        );
        return MinePopupResult.mined(outcome);
      }
      // BUG-1908/1915：重复 ≠ 没制成，见 MinePopupResult.duplicate；
      // 失败结局一律经 .failed(outcome) 这一个入口，别在各表面散写判据。
      // 失败原因交给弹窗就地说，不另弹 toast（见 MinePopupResult.message）。
      return MinePopupResult.failed(outcome, message: described.message);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.onMineFromPopup', e, stack);
      return const MinePopupResult();
    } finally {
      // 后端在 mineEntry / 审阅草稿落地时已把卡图读走（草稿库自己拷一份），临时裁图
      // 到这里就没人要了；与阅读器句子音频临时目录同一处理。
      final Directory? dir = cropTempDir;
      if (dir != null) unawaited(_deleteTempDir(dir));
      final Directory? audioDir = sentenceAudioTempDir;
      if (audioDir != null) unawaited(_deleteTempDir(audioDir));
    }
  }

  /// 制卡历史（收藏夹「制卡」行，可跳回原页）。来源 `manga`，出处 = bookKey + 页码。
  Future<void> _recordMinedSentence({
    required Map<String, String> fields,
    required String sentence,
    required String? title,
    required int? pageIndex,
    required int? noteId,
  }) async {
    try {
      await appModel.database.addMinedSentence(
        source: kFavoriteSentenceSourceManga,
        dateKey: FushiDatabase.statDateKeyOf(DateTime.now()),
        expression: fields['expression'] ?? '',
        reading: fields['reading'] ?? '',
        glossary: fields['glossary'] ?? '',
        sentence: sentence,
        // 落库快照取 raw 标题（与阅读器同一身份红线），展示端按 bookKey 过门面。
        documentTitle: title,
        bookKey: widget.bookKey,
        pageIndex: pageIndex,
        noteId: noteId,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.recordMinedSentence',
        e,
        stack,
      );
    }
  }

  Future<void> _recordMinedCount() async {
    // P4 写侧收敛：走 DB 复合入口（同事务全局汇总 + per-book 计数），并补上此前
    // 漏写的书身份（旧代码只写全局 addMiningCount，per-book 恒漏 → 恒等式单边偏差）。
    final ({String? bookKey, String? title})? identity = lookupBookIdentity;
    try {
      await appModel.database.recordMiningEvent(
        bookKey: identity?.bookKey,
        title: identity?.title ?? '',
        sourceType: kStatSourceBook,
        at: DateTime.now(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.recordMined', e, stack);
    }
  }

  @override
  Future<MinePopupResult> onMinedCardActionFromPopup(
    Map<String, String> fields, {
    bool openChooser = false,
  }) => _sourceReviewSession != null
      ? onMineFromPopup(fields)
      : super.onMinedCardActionFromPopup(fields, openChooser: openChooser);

  @override
  Future<MinePopupResult> onUpdateFromPopup(
    int noteId,
    Map<String, String> fields,
  ) async {
    if (_sourceReviewSession != null) return onMineFromPopup(fields);
    return _mineFromPopup(fields, overwriteNoteId: noteId);
  }

  // ── 阅读模式覆盖 ─────────────────────────────────────────────────────

  /// 页内切换 spread/webtoon，并把用户覆盖写进 `EpubBooks.mangaReadingMode`
  /// （之后开书恒用覆盖值，不再自动判定）。跨布局保当前页。
  /// 切换识别范围显示：当前文档直接改 body class，之后重建的文档由
  /// [_buildWindowDocument] 按状态带上 class。
  Future<void> _toggleOcrBoxes() async {
    final bool next = !_showOcrBoxes;
    setState(() {
      _showOcrBoxes = next;
      _readerPreferences = _readerPreferences.copyWithJson(<String, Object?>{
        'showOcrBoxes': next,
      });
    });
    final EpubBookRow? row = _bookRow;
    if (row != null && row.uid.isNotEmpty) {
      await _patchReaderOverride(row.uid, <String, Object?>{
        'showOcrBoxes': next,
      });
    }
    if (!mounted) return;
    try {
      await _controller?.evaluateJavascript(
        source:
            "document.body.classList.toggle('ocr-boxes-visible', ${next ? 'true' : 'false'});",
      );
    } catch (_) {
      // WebView 还没就绪 / 已报废：下一份文档会按状态带上 class。
    }
  }

  Future<void> _toggleReadingMode() async {
    final MokuroPayload? payload = _payload;
    if (_bookRow == null || payload == null) return;
    final MangaReadingMode next = MangaFushiPage.toggleMangaMode(_mode);
    final int currentPage = MangaFushiPage.firstPageOfSpread(
      _spreads,
      _currentSpread,
    );
    final FushiDatabase db = appModel.database;
    try {
      await (db.update(
        db.epubBooks,
      )..where(($EpubBooksTable t) => t.bookKey.equals(widget.bookKey))).write(
        EpubBooksCompanion(
          mangaReadingMode: Value<String?>(MangaFushiPage.modeToDbString(next)),
        ),
      );
      if (_bookRow!.uid.isNotEmpty) {
        // 局部改动走 patch：整行替换会把该书其余覆盖全抹掉，并经 LWW 同步给对端。
        await db.patchMangaReaderOverride(_bookRow!.uid, <String, Object?>{
          'mode': next.storageKey,
          'autoMode': false,
        });
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.toggleMode', e, stack);
    }
    if (!mounted) return;
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, next);
    // 同一页换单元边界（spread↔webtoon）不是翻页：只替换当前单元边界、不结算。
    _readLedger.rebaseOnNextArrive();
    setState(() {
      _mode = next;
      _spreads = spreads;
      _currentSpread = MangaFushiPage.spreadIndexForPage(spreads, currentPage);
      _currentPage = currentPage;
      _currentFraction = 0;
    });
    _resetPanelNavigation();
    _pageNotifier.value = _currentPage;
    _noteVisiblePages();
    await _loadInitialWindow();
    // 布局变化会换掉当前 spread 背后的页（ERRATA C2）。
    _updateCurrentPageImagePath();
    // 换了模式就换了跨页配对：新代际下的当前跨页当场预热（条漫由门控拒绝）。
    _prewarmPanels();
    FushiToast.show(
      msg: next == MangaReadingMode.webtoon
          ? t.manga_reading_mode_webtoon
          : t.manga_reading_mode_spread,
    );
  }

  // ── 页码进度持久化 ───────────────────────────────────────────────────

  void _recordProgress() {
    // 唯一收口：本方法写 _pageNotifier 并新建 debounce Timer，两者都在 dispose
    // 里被释放/取消。所有调用点都在若干 await 之后（翻页/滚动/窗口就绪），迟到的
    // 回调必须在这里被挡掉，否则 ValueNotifier used after being disposed，并留下
    // dispose 之后才触发的泄漏定时器（BUG-1171）。
    if (!mounted) return;
    final (int page, double fraction) = MangaFushiPage.mangaProgressForSpread(
      _spreads,
      _currentSpread,
      webtoonFraction: _currentFraction,
      isWebtoon: _mode.isContinuous,
    );
    _currentPage = page;
    _pageNotifier.value = page;
    _noteVisiblePages();
    _upscaleAround(page);
    unawaited(_maybePrefetchNextChapter());
    // 600ms debounce：连续翻页/滚动只落最后一次。
    _progressDebounce?.cancel();
    _progressDebounce = Timer(const Duration(milliseconds: 600), () {
      unawaited(_persistPosition(page, fraction));
    });
  }

  /// [_readLedger] 的结算回调：[fresh] 是刚离开的单元里本会话首次覆盖的页号子区间
  /// （并集去重后），展开成页号按 OCR 文本计字数、按页计页数，记进时钟当前段。
  void _creditPages(List<(int, int)> fresh) {
    final MokuroPayload? payload = _payload;
    if (payload == null) return;
    final List<int> pageIndices = <int>[
      for (final (int start, int end) in fresh)
        for (int page = start; page < end; page++) page,
    ];
    final ({int chars, int pages}) added = mangaStatsForPages(
      payload,
      pageIndices,
    );
    // v92：字数 / 页数直接记进当前打开段（与时长同一 uid 同一行）。
    _studyClock?.addChars(added.chars);
    _studyClock?.addPages(added.pages);
  }

  /// [_readLedger] 的撤回回调（回翻）：[retracted] 是不再位于当前位置之前的页号
  /// 子区间，按同一换算扣出时钟（会话级夹 0 由 `StudyClock` 保证）。
  void _retractPages(List<(int, int)> retracted) {
    final MokuroPayload? payload = _payload;
    if (payload == null) return;
    final List<int> pageIndices = <int>[
      for (final (int start, int end) in retracted)
        for (int page = start; page < end; page++) page,
    ];
    final ({int chars, int pages}) removed = mangaStatsForPages(
      payload,
      pageIndices,
    );
    _studyClock?.retractChars(removed.chars);
    _studyClock?.retractPages(removed.pages);
  }

  /// v92：建好并启动本页唯一的阅读时钟（幂等）。空闲门 + 生命周期前台门只对
  /// 阅读面生效（用户拍板：视频以播放态为准）。
  void _ensureStudyClock(FushiDatabase db) {
    if (_sourceReviewActive) return;
    _studyClock ??= StudyClock(
      database: db,
      mediaKind: kActivityMediaBook,
      mediaKey: widget.bookKey,
      title: _bookRow?.title ?? widget.bookKey,
      format: BookFormat.manga.dbValue,
      idleTimeout: appModel.readingIdleTimeout,
      onWriteError: (Object e, StackTrace st) =>
          ErrorLogService.instance.log('StudyClock.write(manga)', e, st),
      deferWrite: ExitFlushRegistry.instance.defer,
    );
    _idleTimeoutPrefs ??= appModelNoUpdate.prefsRepo
      ..addListener(_syncStudyClockIdleTimeout);
    // 建表时已在后台 / 已被盖住就不起表（BUG-3994）。
    _studyClockGate.sync();
  }

  /// 偏好变了：把空闲门分钟数重新喂给时钟（值没变时是无副作用的赋值）。直接读
  /// 订阅源本身，不经 context（监听可能在本页 element 停用之后、dispose 之前到达）。
  void _syncStudyClockIdleTimeout() {
    final PreferencesRepository? prefs = _idleTimeoutPrefs;
    if (prefs == null) return;
    _studyClock?.idleTimeout = Duration(
      minutes: prefs.readingIdleTimeoutMinutes,
    );
  }

  void _openProgressSession(
    FushiDatabase db,
    String? bookUid,
    BookProgressShape shape,
    ReaderPosition? opened,
  ) {
    unawaited(_progressSession?.close());
    if (bookUid == null || shape is! MangaVolumeProgress) {
      _progressSession = null;
      _progressVolumeChapterKey = null;
      return;
    }
    _progressVolumeChapterKey = shape.chapterKey;
    _progressSession = ReaderProgressStore(db).openSession(
      bookUid,
      opened: opened,
      anchorOf: (ReaderPosition row) => _progressAnchor(
        MangaFushiPage.charOffsetToWebtoonFraction(row.charOffset),
      ),
      onExternalLanding: _onExternalLanding,
    );
  }

  /// 别的写者落到本书的位置：按进度仓的同一条裁决，没翻过（还停在会话最后看见的那
  /// 一页）就跟过去；翻过就保持，下一次落库按同一规则胜出。会话只给单章作品开，载荷
  /// 就是整本，书级位置的页码就是载荷里的页码。来源回看态不跳（基线不动，没翻过的位置
  /// 照样让位给外部落地）。
  void _onExternalLanding(ReaderPosition landed) {
    final ReaderProgressSession? session = _progressSession;
    if (session == null || !mounted || _sourceReviewActive) return;
    final ReaderSessionVerdict verdict = session.reconcile(
      landed,
      sectionIndex: _currentPage,
      normCharOffset: 0,
      charAnchor: _progressAnchor(_currentFraction),
    );
    if (verdict != ReaderSessionVerdict.keepCurrent) return;
    final int pageCount = _payload?.images.length ?? 0;
    if (landed.sectionIndex < 0 || landed.sectionIndex >= pageCount) return;
    final double fraction = _mode.isContinuous
        ? MangaFushiPage.charOffsetToWebtoonFraction(landed.charOffset)
        : 0;
    session.follow(landed);
    _lastSavedPage = landed.sectionIndex;
    _lastSavedFraction = fraction;
    unawaited(_jumpToPage(landed.sectionIndex + 1, fraction: fraction));
  }

  /// 开章：章节式作品给 [chapterKey] 开章会话（基线 = 库里现行那一行），单章作品不开
  /// （它的进度归书级会话 [_progressSession]）。换章先关上一章的会话。
  Future<void> _openChapterSession(EpubBookRow row, String chapterKey) async {
    unawaited(_chapterSession?.close());
    _chapterSession = null;
    _chapterSessionReady = false;
    if (row.uid.isEmpty || row.progressShape is! MangaChapteredProgress) return;
    final MangaProgressStore store = MangaProgressStore(appModel.database);
    MangaChapterProgress? opened;
    try {
      opened = await store.chapter(bookUid: row.uid, chapterKey: chapterKey);
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.openChapter', e, stack);
    }
    if (!mounted) return;
    _chapterSession = store.openChapterSession(
      bookUid: row.uid,
      chapterKey: chapterKey,
      opened: opened,
      fractionOf: (int stored) =>
          _chapterFraction(MangaFushiPage.charOffsetToWebtoonFraction(stored)),
      onExternalLanding: _onChapterLanding,
    );
  }

  /// 章状态的偏移列在当前模式下的值：webtoon / 连续模式是页内滚动千分比，翻页恒 0。落库
  /// 与外部落地的裁决用同一个函数（库里的行经会话按它换到这里）。
  int _chapterFraction(double fraction) => _mode.isContinuous
      ? MangaFushiPage.webtoonFractionToCharOffset(fraction)
      : 0;

  /// 别的写者落到当前章的状态：按章状态仓的同一条裁决，没翻过（还停在会话最后看见的
  /// 那一页）就跟过去；翻过就保持，下一次落库按同一规则胜出。载荷还没呈现、来源回看态
  /// 不跳（基线不动，没翻过的位置照样让位给外部落地）。
  void _onChapterLanding(MangaChapterProgress landed) {
    final MangaChapterSession? session = _chapterSession;
    if (session == null ||
        !mounted ||
        !_chapterSessionReady ||
        _sourceReviewActive) {
      return;
    }
    final ReaderSessionVerdict verdict = session.reconcile(
      landed,
      page: _currentPage,
      fraction: _chapterFraction(_currentFraction),
    );
    if (verdict != ReaderSessionVerdict.keepCurrent) return;
    final int pageCount = _payload?.images.length ?? 0;
    if (landed.page < 0 || landed.page >= pageCount) return;
    final double fraction = _mode.isContinuous
        ? MangaFushiPage.charOffsetToWebtoonFraction(landed.fraction)
        : 0;
    session.follow(landed);
    _lastSavedPage = landed.page;
    _lastSavedFraction = fraction;
    unawaited(_jumpToPage(landed.page + 1, fraction: fraction));
  }

  /// 这一页上的精确锚：webtoon / 连续模式是页内滚动千分比（同一张长图里滚动只体现在
  /// 这里，分数坐标恒 0），翻页模式恒 0。落库与外部落地的裁决用同一个完整位置；库里的
  /// 行经会话的 anchorOf 按同一个函数换到这里（无锚行 = 页首 = 千分比 0），与恢复时
  /// 跳到的位置一致。
  ReaderCharAnchor _progressAnchor(double fraction) => ReaderCharAnchor.exact(
    _mode.isContinuous
        ? MangaFushiPage.webtoonFractionToCharOffset(fraction)
        : 0,
  );

  /// 落一次进度，返回位置是否在位（写进去了，或库里本来就是）。每本书只有一条写路径：
  ///
  /// - 单章作品：经书级进度仓的会话（裁决 + 落地广播，BUG-5655），篇幅 / 读完标记作为
  ///   附带写入随同一事务落那一章；被裁决挡下（外部落地更新、本页没翻过）时一并不写。
  /// - 章节式作品：当前章经章状态仓的章会话（[_chapterSession]，裁决 + 落地广播）；被
  ///   裁决挡下（外部落地更新、本章没翻过）时不写。没有当前章的会话（章下标越界）不写。
  ///
  /// 进度口径：页码 0 起；webtoon 记页内滚动千分比（0..1000），恢复时换算回 fraction；
  /// 翻页记 0（页首）。-1 只由「重置阅读状态」写（书架据此认「未读」，
  /// [isPageBasedResetPosition]），阅读器从不写它。[readAt] 只在读完时传。
  Future<bool> _commitProgress({
    required String bookUid,
    required int page,
    required double fraction,
    int? pageCount,
    int? readAt,
  }) async {
    final FushiDatabase db = appModel.database;
    final ReaderProgressSession? session = _progressSession;
    final String? volumeChapterKey = _progressVolumeChapterKey;
    if (session != null && volumeChapterKey != null) {
      final ReaderProgressOutcome outcome = await session.commit(
        sectionIndex: page,
        normCharOffset: 0,
        charAnchor: _progressAnchor(fraction),
        alongside: () => db.updateMangaChapterExtent(
          bookUid: bookUid,
          chapterKey: volumeChapterKey,
          pageCount: pageCount,
          readAt: readAt,
        ),
      );
      return outcome.inPlace;
    }
    final MangaChapterSession? chapterSession = _chapterSession;
    // 会话那一章的载荷还没呈现：屏上的页码还属于上一章，不是这一章的位置。
    if (chapterSession == null ||
        !_chapterSessionReady ||
        chapterSession.bookUid != bookUid ||
        chapterSession.chapterKey != _shelfChapterKey) {
      return false;
    }
    final MangaChapterCommitOutcome outcome = await chapterSession.commit(
      page: page,
      fraction: _chapterFraction(fraction),
      pageCount: pageCount,
      readAt: readAt,
    );
    return outcome.inPlace;
  }

  Future<void> _persistPosition(int page, double fraction) async {
    if (_sourceReviewActive) return;
    _lastSavedPage = page;
    _lastSavedFraction = fraction;
    final FushiDatabase db = appModel.database;
    final bool isWebtoon = _mode.isContinuous;
    // v82：uid 缺失 = 库里没有这本书的持久行（内存兜底行不算），位置与「已读完」
    // 都无处可落，整段跳过——不拿 bookKey / 现造 uid 兜底写孤儿行。
    final String? bookUid = _bookUid;
    if (bookUid == null) return;
    // 翻到最后一页 → 幂等写「已读完」（判据用总页数；双页展开看整屏，见
    // [MangaFushiPage.spreadReachesLastPage]）。
    final int pageCount = _payload?.images.length ?? 0;
    final bool atLastPage = MangaFushiPage.spreadReachesLastPage(
      isWebtoon ? const <MangaSpreadEntry>[] : _spreads,
      page,
      pageCount,
    );
    bool chapterSaved = false;
    try {
      chapterSaved = await _commitProgress(
        bookUid: bookUid,
        page: page,
        fraction: fraction,
        pageCount: pageCount > 0 ? pageCount : null,
        readAt: atLastPage ? DateTime.now().millisecondsSinceEpoch : null,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage._persistPosition', e, stack);
    }
    // 「末页」是**当前载荷**的末页：本地卷一个载荷就是整本，书架在线条目一个载荷
    // 只是一章。整本「读完」只在读到阅读顺序上的最后一话时才成立
    // （[mangaChapterCompletesSeries]，BUG-4356）；其余章的末页只写上面的章级 readAt。
    final OnlineMangaLibraryEntry? shelfEntry = _shelfEntry;
    final bool completesBook =
        atLastPage &&
        (shelfEntry == null ||
            mangaChapterCompletesSeries(
              chapters: shelfEntry.chapters,
              chapterIndex: _shelfChapterIndex,
            ));
    if (completesBook) {
      try {
        await db.markEpubBookCompletedIfUnset(widget.bookKey, DateTime.now());
      } catch (e, stack) {
        ErrorLogService.instance.log('MangaFushiPage.markCompleted', e, stack);
      }
    }
    final String? shelfChapterKey = _shelfChapterKey;
    if (shelfChapterKey != null && chapterSaved) {
      _reportKavitaMangaPage(shelfChapterKey, page);
    }
    _reportTracking(reachedEnd: atLastPage);
  }

  /// What this reading session already told tracking: `open`, and one
  /// `end:<chapter>` per chapter (or `end:` for a local volume) reached.
  final Set<String> _trackingReported = <String>{};

  /// Tells tracking about the read state after a page save: once when reading
  /// starts (a local volume N then counts N-1 volumes as read) and once per
  /// chapter or volume end reached. Tracking reads the state itself.
  void _reportTracking({required bool reachedEnd}) {
    final String key = reachedEnd ? 'end:${_shelfChapterKey ?? ''}' : 'open';
    if (!_trackingReported.add(key)) return;
    // Reaching an end also counts as having started.
    _trackingReported.add('open');
    appModel.reportPagedBookTrackingProgress(widget.bookKey);
  }

  /// 进程退出 / 退后台的统一 flush（[ExitFlushRegistry]）：只落位置。退出不是翻走，
  /// 站着的那页不结算（`ReadUnitLedger` 类文档）；学习段由时钟 stop / detach 写穿。
  Future<void> _flushForExit() async {
    await _flushPosition();
  }

  Future<void> _flushPosition() async {
    _progressDebounce?.cancel();
    if (_bookRow == null || _payload == null) return;
    if (_currentPage != _lastSavedPage ||
        (_mode.isContinuous && _currentFraction != _lastSavedFraction)) {
      await _persistPosition(_currentPage, _currentFraction);
    }
    await _flushReadingStats();
  }

  /// 把「上一次 tick 到现在」的部分窗口结算并落库（不停表）。时长 / OCR 字数 / 页数
  /// 三个量纲在同一段同一行、绝对值写回：落库失败由时钟在下个 tick 重写，没有任何
  /// 计数器可清、也没有任何东西能重复累加。页数仍然绝不塞进字数口径。
  Future<void> _flushReadingStats() async {
    // 回看态（卡片来源隔离会话）不建时钟（[_ensureStudyClock]），这里自然是空操作，
    // 不需要也不许再加早退分支。
    await _studyClock?.flushNow();
  }

  Future<void> _setSpreadDirection(String direction) async {
    final String normalized = direction == 'ltr' ? 'ltr' : 'rtl';
    if ((_pendingSpreadDirection ?? _spreadDirection) == normalized) return;
    final EpubBookRow? row = _bookRow;
    if (row == null || row.uid.isEmpty) return;
    _pendingSpreadDirection = normalized;
    try {
      if (!await _patchReaderOverride(row.uid, <String, Object?>{
        'direction': normalized,
      })) {
        return;
      }
      if (!mounted) return;
      _resetPanelNavigation();
      await _reapplyReaderPreferences();
    } finally {
      // 只有最后一次点击负责清空：更早的那次收尾时在途值已是后来者的。
      if (_pendingSpreadDirection == normalized) _pendingSpreadDirection = null;
    }
  }

  /// 读出本书现有覆盖、并入 [patch] 后写回。覆盖行损坏（非对象 JSON）按空覆盖
  /// 处理而不是抛——顶栏按钮走 `unawaited`，抛出去就是未处理的异步异常。
  /// 写库失败记日志并提示，返回 false 让调用方别再按新值重排。
  Future<bool> _patchReaderOverride(
    String uid,
    Map<String, Object?> patch,
  ) async {
    try {
      final MangaReaderOverrideRow? saved = await appModel.database
          .getMangaReaderOverride(uid);
      Map<String, Object?> values = <String, Object?>{};
      if (saved != null && !saved.deleted) {
        final Object? decoded = jsonDecode(saved.overridesJson);
        if (decoded is Map) values = decoded.cast<String, Object?>();
      }
      await appModel.database.setMangaReaderOverride(uid, <String, Object?>{
        ...values,
        ...patch,
      });
      return true;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.patchReaderOverride',
        error,
        stack,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.manga_reader_save_failed)),
        );
      }
      return false;
    }
  }

  /// 页内缩放（右键菜单 ± / 捏合 / 滚轮 / 双击）只是本次阅读的会话状态。
  ///
  /// BUG-2782：此前它们都回写「默认缩放」偏好（`manga_zoom_percent`），笔记本
  /// 触控板随手一捏就把 110% 钉成以后每本漫画的起始缩放，「适应屏幕」看起来
  /// 装不下整页。默认缩放只归设置项写。
  Future<void> _setZoomPercent(int value) async {
    final int normalized = value.clamp(
      kMangaZoomMinPercent,
      kMangaZoomMaxPercent,
    );
    if (_zoomPercent == normalized) return;
    setState(() => _zoomPercent = normalized);
    await _controller?.evaluateJavascript(
      source:
          'window.__mangaSetZoom && '
          'window.__mangaSetZoom($normalized);',
    );
  }

  /// 实际播放的翻页动画：墨水屏 / 系统「减弱动态效果」一律无（规则只在
  /// [effectivePageTurnAnimation] 写一次）。
  MangaPageAnimation get _effectivePageAnimation => effectivePageTurnAnimation(
    _pageAnimation,
    motionEnabled: _motionEnabled && !_readerPreferences.einkMode,
  );

  /// 从全局偏好读翻页动画三项（效果 / 速度 / 跟手）。
  void _readPageTurnPreferences() {
    _pageAnimation = mangaPageAnimationFromKey(appModel.mangaPageAnimation);
    _pageAnimationSpeed = PageTurnAnimationSpeed.fromKey(
      appModel.mangaPageAnimationSpeed,
    );
    _pageTurnFollowDrag = appModel.mangaPageTurnFollowDrag;
    _swipeSensitivity = appModel.mangaSwipePageTurnSensitivity;
  }

  /// 把当前生效的翻页动画与滑动翻页阈值推给已加载的文档（不重建 WebView 文档）。
  /// 窗口重载时文档生成器直接读同一组字段，两条路径同源。
  Future<void> _pushPageAnimationToJs() async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    final MangaPageAnimation effective = _effectivePageAnimation;
    try {
      await controller.evaluateJavascript(
        source:
            'window.__mangaSetPageAnimation && '
            "window.__mangaSetPageAnimation('${effective.key}', "
            '${_pageAnimationSpeed.durationMs}, $_pageTurnFollowDrag);'
            'window.__mangaSetSwipeThresholds && '
            'window.__mangaSetSwipeThresholds('
            '${mangaSwipeThresholdsJs(mangaSwipeThresholds(_swipeSensitivity))});',
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.pushPageAnimation',
        error,
        stack,
      );
    }
  }

  /// 阅读器面板改了翻页设置（动画三项 + 滑动灵敏度）：写全局偏好，立即推给当前文档。
  Future<void> _setPageTurnSettings(MangaPageTurnSettings value) async {
    await appModel.setMangaPageAnimation(value.animation.key);
    await appModel.setMangaPageAnimationSpeed(value.speed.key);
    await appModel.setMangaPageTurnFollowDrag(value.followDrag);
    await appModel.setMangaSwipePageTurnSensitivity(value.swipeSensitivity);
    if (!mounted) return;
    setState(() {
      _pageAnimation = value.animation;
      _pageAnimationSpeed = value.speed;
      _pageTurnFollowDrag = value.followDrag;
      _swipeSensitivity = normalizeMangaSwipePageTurnSensitivity(
        value.swipeSensitivity,
      );
    });
    await _pushPageAnimationToJs();
  }

  /// [fraction]：webtoon 的页内归一化偏移（只有「跳转回退」落回原处时非 0）。
  Future<void> _jumpToPage(int oneBasedPage, {double fraction = 0}) async {
    final MokuroPayload? payload = _payload;
    if (payload == null || payload.images.isEmpty) return;
    final int page = (oneBasedPage - 1).clamp(0, payload.images.length - 1);
    final int target = MangaFushiPage.spreadIndexForPage(_spreads, page);
    final double offset = _mode.isContinuous ? fraction.clamp(0.0, 1.0) : 0;
    _resetPanelNavigation();
    _currentSpread = target;
    _currentFraction = offset;
    if (_mode.isContinuous) {
      await _controller?.evaluateJavascript(
        source:
            'window.__mangaScrollToSpread && '
            'window.__mangaScrollToSpread($target, $offset);',
      );
      await _replaceSpreadOcr(target);
    } else {
      await _controller?.evaluateJavascript(
        source:
            'window.__mangaApplyTranslate && '
            'window.__mangaApplyTranslate($target);',
      );
      await _replaceSpreadOcr(target);
    }
    _updateCurrentPageImagePath();
    _recordProgress();
    _prewarmPanels();
  }

  /// 阅读器里的章节选择器。
  ///
  /// 列表复用作品页那一份 [MangaChapterList]：两处对「已读怎么显示、当前章怎么
  /// 高亮、排序默认哪个方向」的答案必须一致，各写一份必然漂移。
  Future<void> _showChapterPicker() => guardMangaChapterNavigation(
    'chapterPicker',
    _showChapterPickerUnguarded,
    mounted: () => mounted,
  );

  Future<void> _showChapterPickerUnguarded() async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final EpubBookRow? row = _bookRow;
    if (entry == null || row == null) return;
    final Map<String, MangaChapterStateRow> states = row.uid.isEmpty
        ? const <String, MangaChapterStateRow>{}
        : await appModel.database.getMangaChapterStates(row.uid);
    final Set<String> downloaded = await downloadedChapterKeys(
      await onlineMangaBookDirectory(appModel.database, row.bookKey),
      entry.chapters.map((OnlineMangaChapter chapter) => chapter.key),
    );
    if (!mounted) return;
    // 左侧侧栏（对齐 Mihon / Mangatan 的章节抽屉）；设置面板固定在右侧，两者
    // 不抢同一条边。
    final int? target = await showReaderSideSheet<int>(
      context: context,
      side: ReaderSideSheetSide.left,
      builder: (BuildContext sheetContext) => MangaChapterDrawer(
        entry: entry,
        states: states,
        currentChapterKey: _shelfChapterKey,
        downloadedChapterKeys: downloaded,
        initialNewestFirst: appModel.mangaChapterListNewestFirst,
        onNewestFirstChanged: (bool value) =>
            unawaited(appModel.setMangaChapterListNewestFirst(value)),
        onClose: () => Navigator.of(sheetContext).pop(),
        onChapterTap: (OnlineMangaChapter chapter) => Navigator.of(
          sheetContext,
        ).pop(entry.indexOfChapterKey(chapter.key)),
      ),
    );
    if (target != null && target >= 0) {
      if (target != _shelfChapterIndex) {
        _recordMangaJumpDeparture(source: JumpSource.chapter);
      }
      await _switchToChapter(target);
    }
  }

  /// 集成测试探针：在正文 WebView 里跑一段脚本（BUG-2813 点字命中取证）。
  @visibleForTesting
  Future<Object?> debugEvaluateJavascript(String source) async =>
      _controller?.evaluateJavascript(source: source);

  /// 集成测试探针：经 DevTools 协议给正文 WebView 投真实输入（`Input.dispatchMouseEvent`
  /// 走 Chromium 的输入管线，页面收到的是真 pointer 事件，不是脚本合成的）。
  @visibleForTesting
  Future<Object?> debugCallDevToolsProtocolMethod(
    String method,
    Map<String, dynamic> parameters,
  ) async => _controller?.callDevToolsProtocolMethod(
    methodName: method,
    parameters: parameters,
  );

  /// 集成测试取证：抓取正文 WebView 的实际渲染像素。
  @visibleForTesting
  Future<Uint8List?> debugCaptureWebView() async =>
      _controller?.takeScreenshot();

  @visibleForTesting
  Future<Object?> debugReaderDomSnapshot() async =>
      _controller?.evaluateJavascript(
        source: """
    JSON.stringify({
      filter: document.querySelector('.manga-source img') ? getComputedStyle(document.querySelector('.manga-source img')).filter : null,
      direction: document.querySelector('.manga-spread') ? getComputedStyle(document.querySelector('.manga-spread')).direction : null,
      page: document.querySelector('.manga-page')?.getAttribute('data-page'),
      source: document.querySelector('.manga-source')?.style.transform
    })
  """,
      );

  /// 播放卡按钮提示里括注的快捷键（`暂停 (K)`）：桌面才挂，取各动作的第一个键盘
  /// 绑定，跟着用户在快捷键设置里的改动走。
  MangaPlaybackKeyHints get _readAloudKeyHints {
    String? keyOf(ShortcutAction action) {
      if (!isDesktopPlatform) return null;
      final List<InputBinding> keys = appModel.shortcutRegistry
          .bindingsFor(action)
          .keyboardBindings;
      return keys.isEmpty ? null : keys.first.displayLabel;
    }

    return MangaPlaybackKeyHints(
      playPause: keyOf(ShortcutAction.mangaAudioPlayPause),
      previous: keyOf(ShortcutAction.mangaAudioPreviousLine),
      next: keyOf(ShortcutAction.mangaAudioNextLine),
    );
  }

  Future<void> _syncAutoScrollPause() async {
    if (!mounted) return;
    await _controller?.evaluateJavascript(
      source:
          'window.__mangaPauseAutoScroll && window.__mangaPauseAutoScroll(${_readerSettingsOpen || _readerLookupOpen});',
    );
  }

  Future<void> _showReaderSettings() async {
    final EpubBookRow? row = _bookRow;
    if (row == null || row.uid.isEmpty || !mounted) return;
    Map<String, Object?> override = <String, Object?>{};
    try {
      final MangaReaderOverrideRow? saved = await appModel.database
          .getMangaReaderOverride(row.uid);
      if (saved != null && !saved.deleted) {
        final Object? decoded = jsonDecode(saved.overridesJson);
        if (decoded is Map) override = decoded.cast<String, Object?>();
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.readerSettingsLoad',
        error,
        stack,
      );
    }
    if (!mounted) return;
    _readerSettingsOpen = true;
    await _syncAutoScrollPause();
    try {
      if (!mounted) return;
      await showMangaReaderSettingsSheet(
        context: context,
        pageTurn: MangaPageTurnSettings(
          animation: _pageAnimation,
          speed: _pageAnimationSpeed,
          followDrag: _pageTurnFollowDrag,
          swipeSensitivity: _swipeSensitivity,
        ),
        onPageTurnChanged: _setPageTurnSettings,
        onEditToolbarLayout: () => unawaited(_showControlLayoutEditor()),
        globalDefaults: appModel.mangaReaderPreferences
            .copyWithJson(<String, Object?>{
              if (desktopWindowFullscreenSupported)
                'fullscreen': _isWindowFullscreen,
              'keepScreenOn': ReaderFushiSource.instance.keepScreenAwake,
            }),
        overrides: override,
        onChanged: (Map<String, Object?> value) async {
          // 只有落库失败才抛给面板（面板据此回滚）。落库已成功时重应用出错
          // 不能再抛：面板会回滚成旧值，而库里已是新值，下次开书两边对不上。
          await appModel.database.setMangaReaderOverride(row.uid, value);
          try {
            await _reapplyReaderPreferences();
          } on Exception catch (error, stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.readerSettingsApply',
              error,
              stack,
            );
          }
        },
        // 面板切到「全局」时的写入：稀疏补丁合进**偏好里的**全局默认（不是上面
        // 那份叠了窗口全屏 / 常亮运行态的副本），再按本书覆盖重应用。
        // 「保持屏幕常亮」的全局值就是阅读器全局偏好 keep_screen_awake（上面
        // 副本里填的也是它），分流写过去（反馈 lIoB_rGP7l）。
        onGlobalChanged: (Map<String, Object?> patch) async {
          final ({Map<String, Object?> mangaPatch, bool? keepScreenAwake})
          split = splitMangaGlobalPatch(patch);
          final bool? keepScreenAwake = split.keepScreenAwake;
          if (keepScreenAwake != null) {
            await ReaderFushiSource.instance.setKeepScreenAwake(
              keepScreenAwake,
            );
          }
          if (split.mangaPatch.isNotEmpty) {
            await appModel.setMangaReaderPreferences(
              appModel.mangaReaderPreferences.copyWithJson(split.mangaPatch),
            );
          }
          try {
            await _reapplyReaderPreferences();
          } on Exception catch (error, stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.readerSettingsApply',
              error,
              stack,
            );
          }
        },
        ocrSettings: Consumer(
          builder: (BuildContext context, WidgetRef ocrRef, Widget? child) =>
              MangaOcrSettingsSection(
                presentation: MangaOcrSettingsPresentation.readerPanel,
                service: ocrRef.watch(mangaOcrServiceProvider),
                enginePreferenceGetter: () => appModel.mangaOcrEnginePreference,
                enginePreferenceSetter: (String value) async {
                  await appModel.setMangaOcrEnginePreference(value);
                  unawaited(_maybeStartVolumeOcr());
                },
                parallelTasksGetter: () => appModel.mangaOcrParallelTasks,
                parallelTasksSetter: appModel.setMangaOcrParallelTasks,
                ignoreFuriganaGetter: () => appModel.mangaOcrIgnoreFurigana,
                ignoreFuriganaSetter: appModel.setMangaOcrIgnoreFurigana,
                localModelGetter: () => appModel.mangaOcrLocalModel,
                localModelSetter: appModel.setMangaOcrLocalModel,
                lensLanguageGetter: () => appModel.mangaOcrLensLanguage,
                lensLanguageSetter: appModel.setMangaOcrLensLanguage,
                pairedHostModelGetter: () => appModel.mangaOcrPairedHostModel,
                pairedHostModelSetter: appModel.setMangaOcrPairedHostModel,
                // AI 档位面板按 aiModeGetter 是否为 null 自我门控：AI 模块关掉时不传。
                aiModeGetter: isAiModuleEnabled(appModel.moduleVisibility)
                    ? () => appModel.mangaOcrAiMode
                    : null,
                aiModeSetter: appModel.setMangaOcrAiMode,
                aiProviderReady: () => mangaAiOcrProviderReady(appModel),
                openAiSettings: pushAiSettingsPage,
                remoteRunner: createInterconnectMangaOcrRunner(
                  appModel,
                  appModel.database,
                ),
              ),
        ),
        supportedDeviceKeys: <String>{
          if (Platform.isAndroid ||
              Platform.isIOS ||
              desktopWindowFullscreenSupported)
            'fullscreen',
          'keepScreenOn',
          if (Platform.isAndroid) 'invertVolumeKeys',
        },
      );
    } finally {
      _readerSettingsOpen = false;
      await _syncAutoScrollPause();
    }
    if (mounted) unawaited(_maybeStartVolumeOcr());
  }

  /// 重新读这本书的每作品覆盖、与全局默认合并后应用到当前会话。
  ///
  /// 只动「改完即可见」的视觉/手势字段；阅读模式变化会连带重建单元边界（与顶栏
  /// 切换同一条路径）。
  Future<void> _reapplyReaderPreferences() async {
    final EpubBookRow? row = _bookRow;
    final MokuroPayload? payload = _payload;
    if (row == null || payload == null || !mounted) return;
    MangaReaderPreferences prefs = appModel.mangaReaderPreferences;
    bool hasModeOverride = false;
    bool hasFullscreenOverride = false;
    bool hasKeepScreenOnOverride = false;
    if (row.uid.isNotEmpty) {
      try {
        final MangaReaderOverrideRow? override = await appModel.database
            .getMangaReaderOverride(row.uid);
        if (override != null && !override.deleted) {
          final Object? decoded = jsonDecode(override.overridesJson);
          if (decoded is Map) {
            final Map<String, Object?> map = decoded.cast<String, Object?>();
            hasFullscreenOverride = map['fullscreen'] is bool;
            hasKeepScreenOnOverride = map['keepScreenOn'] is bool;
            hasModeOverride =
                map.containsKey('mode') || map.containsKey('autoMode');
            prefs = MangaReaderPreferences.resolve(prefs, map);
          }
        }
      } on Object catch (error, stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.reapplyReaderPreferences',
          error,
          stack,
        );
      }
    }
    if (!mounted) return;
    final MangaReadingMode nextMode = MangaFushiPage.resolveReaderMode(
      preferences: prefs,
      payload: payload,
      hasModeOverride: hasModeOverride,
      legacyMode: row.mangaReadingMode,
    );
    final int currentPage = MangaFushiPage.firstPageOfSpread(
      _spreads,
      _currentSpread,
    );
    // 与开书（[_loadLocalPayload]）同一口径：桌面窗口全屏只听本书显式覆盖；没有
    // 覆盖（含「恢复默认」清掉覆盖）时窗口保持现状，不拿全局默认去强切全屏。
    final bool fullscreenChanged = desktopWindowFullscreenSupported
        ? hasFullscreenOverride && prefs.fullscreen != _isWindowFullscreen
        : prefs.fullscreen != _readerPreferences.fullscreen;
    // 跨页偏移（封面算不算第 0 页）改了也要重排 spread 序列：它和阅读模式一样
    // 决定页序配对（快捷设置「错开一页」立即生效）。
    final int nextSpreadOffset = prefs.spreadOffset >= 1 ? 1 : 0;
    final bool modeChanged =
        nextMode != _mode || nextSpreadOffset != _spreadOffset;
    _spreadOffset = nextSpreadOffset;
    final List<MangaSpreadEntry> spreads = modeChanged
        ? _buildSpreadsFor(payload, nextMode)
        : _spreads;
    if (modeChanged) _readLedger.rebaseOnNextArrive();
    // 会话缩放（捏合 / 滚轮）与默认缩放是两份状态（BUG-2782）：只有默认缩放
    // 本身被改了才跟过去，改背景、点击区这类无关项不能把缩放跳回默认值。
    // 缩放方式也算相关项（BUG-2845）：选「适应屏幕」就是要整页重新适配，
    // 会话里捏出来的放大不能留着把页面继续裁掉。
    final bool resetSessionZoom =
        prefs.zoomStart != _readerPreferences.zoomStart ||
        prefs.scaleType != _readerPreferences.scaleType;
    setState(() {
      _readerPreferences = prefs;
      _showOcrBoxes = prefs.showOcrBoxes;
      // 翻页动画只认全局 `manga_page_animation`（animateTransitions 是它的旧投影，
      // 作品覆盖里残留的旧值不再生效）；墨水屏的降级在 _effectivePageAnimation。
      _readPageTurnPreferences();
      _spreadDirection = prefs.direction == 'ltr' ? 'ltr' : 'rtl';
      if (resetSessionZoom) {
        _zoomPercent = prefs.zoomStart.clamp(
          kMangaZoomMinPercent,
          kMangaZoomMaxPercent,
        );
      }
      if (modeChanged) {
        _mode = nextMode;
        _spreads = spreads;
        _currentSpread = MangaFushiPage.spreadIndexForPage(
          spreads,
          currentPage,
        );
        _currentPage = currentPage;
        _currentFraction = 0;
      }
    });
    _applyVolumeKeyPaging(
      prefs.volumeKeys,
      invertDirection: prefs.invertVolumeKeys,
    );
    _syncUpscale();
    try {
      // 保持亮屏同理：没有本书覆盖时回到全局「保持屏幕常亮」（openMedia 的口径）。
      await setScreenWakelock(
        enable: hasKeepScreenOnOverride
            ? prefs.keepScreenOn
            : ReaderFushiSource.instance.keepScreenAwake,
        source: 'manga settings',
      );
      if (fullscreenChanged) {
        if (desktopWindowFullscreenSupported) {
          await _setMangaFullscreen(prefs.fullscreen);
        } else if (Platform.isAndroid || Platform.isIOS) {
          await SystemChrome.setEnabledSystemUIMode(
            prefs.fullscreen
                ? SystemUiMode.immersiveSticky
                : SystemUiMode.edgeToEdge,
          );
        }
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.devicePreferences',
        error,
        stack,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.manga_reader_save_failed)),
        );
      }
    }

    // 上面每个 await 期间页面都可能已被关掉（顶栏方向按钮是 unawaited 调进来的）。
    if (!mounted) return;
    if (modeChanged) {
      // 跨页配对变了：分镜光标指着旧跨页的条目，与 [_toggleReadingMode] 同样作废。
      _resetPanelNavigation();
      _pageNotifier.value = _currentPage;
      _noteVisiblePages();
      await _loadInitialWindow();
      if (!mounted) return;
      _updateCurrentPageImagePath();
    } else if (_documentStaleAfterSettingsChange()) {
      // 视觉项（缩放模式 / 裁边 / 长条边距 / 反转 / tapZone / 背景）都编进窗口
      // 文档，重新加载当前窗口即生效。
      await _loadInitialWindow();
      if (!mounted) return;
    }
    // 模式 / 方向 / 跨页偏移改了都可能换掉当前跨页：当场预热（已检测过的页走缓存，
    // 门控拒绝条漫与关着的分镜导航），不等下一次翻页再懒检测。
    _prewarmPanels();
    // 不 await：触发方式切回「进入即识别」时可能要弹 Google Lens 告知框，那不该挂
    // 在设置面板的保存链上（保存期间面板锁输入）。
    unawaited(_maybeStartVolumeOcr());
    await _syncAutoScrollPause();
  }

  /// 设置变更后屏上文档是否需要重载（manga-13）。常亮、音量键、全屏、自动识别
  /// 触发方式这类不进文档的项改了，文档逐字不变，不再整份重载、重取页图。
  /// 有装载在飞时一律重载：在飞那份是按发起时的旧设置建的。
  bool _documentStaleAfterSettingsChange() {
    if (_navigating || _payload == null) return true;
    final String inlineSelectionJs = ReaderSelectionScripts.source();
    return !_loadedDocument.matches(
      (MangaWindowNavigation navigation) => _buildWindowDocument(
        inlineSelectionJs,
        navigation: navigation,
      ).document,
    );
  }

  Future<void> _showPageJumpDialog() async {
    final int total = _payload?.images.length ?? 0;
    if (total <= 0) return;
    final int? page = await showMangaPageJumpDialog(
      context,
      currentPage: _currentPage + 1,
      total: total,
    );
    if (page != null) {
      _recordMangaJumpDeparture(
        source: JumpSource.pageDialog,
        targetPage: page - 1,
      );
      await _jumpToPage(page);
    }
  }

  // ── 2026-10 重设计的 chrome 入口（页面一览 / 快捷设置 / 章节按钮 / 章末卡片）──

  /// 第 [pageIndex] 页的本地缩略图（拖动气泡 / 页面一览）。只认已经在盘上的页图
  /// （本地卷 / 已下载章 / 在线直读会话已缓存的页）：本函数同步、不发请求，取不到
  /// 就返回 null，调用方画页码占位；页面一览要预览没取到的页另经
  /// [OnlineMangaThumbnailPrefetcher] 走页会话预取，落盘后这里就能取到。
  ImageProvider? _pageThumbnail(int pageIndex) {
    final MokuroPayload? payload = _payload;
    final String? imagesDir = _imagesDir;
    if (payload == null || imagesDir == null) return null;
    final String? path = MangaFushiPage.cachedMangaPageImage(
      payload,
      imagesDir,
      _pageSession,
      pageIndex,
    );
    if (path == null || !File(path).existsSync()) return null;
    // 页图可能是 AVIF：走本地封面统一入口（AVIF 交原生内核，其余仍是 ResizeImage）。
    return resizedFileImage(File(path), width: 240);
  }

  /// 当前屏上的页（双页 spread 两页都算），页面一览里高亮它们。
  Set<int> _currentScreenPages() {
    final int page = _pageNotifier.value;
    final int spreadIndex = MangaFushiPage.spreadIndexForPage(_spreads, page);
    if (spreadIndex >= 0 && spreadIndex < _spreads.length) {
      return _spreads[spreadIndex].pageIndices.toSet();
    }
    return <int>{page};
  }

  /// 换章装载中的加载指示（BUG-3221），显示正在换去的那一章的章名。
  Widget _buildChapterSwitchingOverlay() {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final int? target = _switchingChapterTarget;
    return MangaChapterSwitchingOverlay(
      visible: _switchingChapter,
      label: t.manga_chapter_switching_loading,
      chapterName:
          entry != null &&
              target != null &&
              target >= 0 &&
              target < entry.chapters.length
          ? mangaChapterDisplayName(entry.chapters[target])
          : null,
    );
  }

  Future<void> _showPageGrid() async {
    final int total = _payload?.images.length ?? 0;
    if (total <= 0 || !mounted) return;
    // 在线直读章：还没取到的页经阅读器自己的页会话预取（同一份缓存 / 管线 / 并发
    // 上限），整章都能预览；本地卷 / 已下载章页图本就在盘上，不需要。
    final MangaReaderSession? session = _pageSession;
    final OnlineMangaThumbnailPrefetcher? prefetcher =
        session is OnlineMangaReaderSession && !session.isClosed
        ? OnlineMangaThumbnailPrefetcher(session)
        : null;
    final int? page;
    try {
      page = await showMangaPageGridSheet(
        context: context,
        pageCount: total,
        currentPages: _currentScreenPages(),
        thumbnail: _pageThumbnail,
        prefetcher: prefetcher,
      );
    } finally {
      // 只停不 dispose：面板退场动画期间格子还挂着监听，卸载时自己摘；停了之后
      // 不再发新请求，排队的已撤，留下的只有已在飞、落盘后照样给阅读用的页。
      prefetcher?.stop();
    }
    if (page != null && mounted) {
      _recordMangaJumpDeparture(source: JumpSource.gallery, targetPage: page);
      await _jumpToPage(page + 1);
    }
  }

  /// 快捷设置面板：阅读方向 / 单双页 / 缩放 / 底色 / 亮度。写入与「全部设置」
  /// 同一份本书覆盖（[_patchReaderOverride]）并同样重应用；方向单独走
  /// [_setSpreadDirection]（与顶栏方向按钮同一执行体，连点不丢）。
  Future<void> _showQuickSettings() async {
    final EpubBookRow? row = _bookRow;
    if (row == null || row.uid.isEmpty || !mounted) return;
    _readerSettingsOpen = true;
    await _syncAutoScrollPause();
    bool openAll = false;
    try {
      if (!mounted) return;
      openAll =
          await showMangaReaderQuickSettingsSheet(
            context: context,
            preferences: _readerPreferences,
            currentMode: _mode,
            spreadPreference: _spreadPreference,
            onSpreadPreferenceChanged: (MangaSpreadPreference value) =>
                unawaited(_setSpreadPreference(value)),
            onPatch: (Map<String, Object?> patch) async {
              if (patch.length == 1 && patch['direction'] is String) {
                await _setSpreadDirection(patch['direction']! as String);
                return;
              }
              if (patch.containsKey('spreadOffset')) {
                _anchorSpreadShiftAtCurrentPage();
              }
              if (!await _patchReaderOverride(row.uid, patch)) {
                throw StateError('manga reader override not saved');
              }
              if (!mounted) return;
              try {
                await _reapplyReaderPreferences();
              } on Exception catch (error, stack) {
                ErrorLogService.instance.log(
                  'MangaFushiPage.quickSettingsApply',
                  error,
                  stack,
                );
              }
            },
          ) ??
          false;
    } finally {
      _readerSettingsOpen = false;
      await _syncAutoScrollPause();
    }
    if (openAll && mounted) await _showReaderSettings();
  }

  /// 底栏上一章 / 下一章：与翻过章节边界同一判据（[_adjacentChapterIndex]，
  /// 尊重「跳过已读 / 重复」），但**不**记已读——按钮是跳转，不是读完。
  Future<void> _goToAdjacentChapter({required bool forward}) =>
      guardMangaChapterNavigation(
        'adjacentChapter',
        () => _goToAdjacentChapterUnguarded(forward: forward),
        mounted: () => mounted,
      );

  Future<void> _goToAdjacentChapterUnguarded({required bool forward}) async {
    if (_shelfEntry == null || _switchingChapter) return;
    final int? target = await _adjacentChapterIndex(forward: forward);
    if (!mounted) return;
    if (target == null) {
      FushiToast.show(
        msg: forward
            ? t.manga_series_last_chapter_reached
            : t.manga_series_first_chapter_reached,
      );
      return;
    }
    _recordMangaJumpDeparture(source: JumpSource.chapter);
    await _switchToChapter(target);
  }

  Future<File?> _currentMangaPageFile() async {
    final String? known = _currentPageImagePath;
    if (known != null && await File(known).exists()) return File(known);
    return _mangaPageFileAt(_currentPage);
  }

  /// 整卷 0-based 页码 [pageIndex]（与 JS 的 `data-page` 同一口径）对应的页图文件：
  /// 本地卷按 manga.json 解析，在线直读章取会话缓存里已下载的那份。
  Future<File?> _mangaPageFileAt(int pageIndex) async {
    final MokuroPayload? payload = _payload;
    final String? imagesDir = _imagesDir;
    if (payload == null || imagesDir == null || payload.images.isEmpty) {
      return null;
    }
    final int page = pageIndex.clamp(0, payload.images.length - 1);
    final String? path = MangaFushiPage.resolveMangaPageImage(
      payload,
      imagesDir,
      page,
    );
    if (path != null) return File(path);
    final MangaReaderSession? session = _pageSession;
    if (session == null || page >= session.pageCount) return null;
    return session.localFile(page);
  }

  /// 右键菜单的图片动作（保存 / 分享 / 复制）：与小说正文、插图册、缩放看图
  /// 同一份动作本体（image_actions_sheet.dart 的 [runImageAction]；保存 =
  /// 手机写系统相册、桌面另存为）。这里只负责把落点那一页解析成文件。
  /// 触屏长按页图（JS `onMangaPageLongPress`，payload 带被按住那页的 `data-page`）：
  /// 弹与小说正文 / 歌词插图同一个图片动作面板，作用于那一页而不是当前跨页。
  Future<void> _onMangaPageLongPress(String payloadJson) async {
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    final MokuroPayload? payload = _payload;
    if (decoded is! Map || payload == null || !mounted) return;
    // 与右键菜单同一口径：越界页号不得被 _mangaPageFileAt 夹到首 / 末页拿错图。
    final int? pageIndex = MangaFushiPage.mangaHitPageIndex(
      decoded,
      payload.images.length,
    );
    if (pageIndex == null) return;
    final _MangaOcrCopyTexts texts = _ocrCopyTextsAt(decoded);
    fushiLiftHaptic(context);
    final _MangaHitSentence? playFrom = _playFromTargetAt(decoded);
    final _MangaHitSentence? audioLine = await _audioLineTargetAt(decoded);
    if (!mounted) return;
    final File? file = await _mangaPageFileAt(pageIndex);
    if (!mounted) return;
    if (file == null || !await file.exists()) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    final String? sentence = texts.sentence;
    final String? pageText = texts.page;
    await showImageActionsSheet(
      context,
      file: file,
      extraActions: <ImageSheetExtraAction>[
        // 触屏上「跳到这句播放」的入口（桌面另有中键，见 [_onMangaPointerSeek]）：
        // 与小说有声书长按选区操作条的「从本句播放」同名同义。
        if (playFrom != null)
          ImageSheetExtraAction(
            id: 'manga_play_from_sentence',
            icon: FushiIcons.playCircle,
            label: t.play_from_cue,
            run: () async {
              _readAloud.playFromSentence(playFrom);
            },
          ),
        if (sentence != null)
          ImageSheetExtraAction(
            id: 'manga_copy_text',
            icon: FushiIcons.copy,
            label: t.manga_ocr_copy_text,
            run: () => _copyOcrText(sentence),
          ),
        if (pageText != null)
          ImageSheetExtraAction(
            id: 'manga_copy_page_text',
            icon: FushiIcons.copy,
            label: t.manga_ocr_copy_page_text,
            run: () => _copyOcrText(pageText),
          ),
        if (audioLine != null)
          ImageSheetExtraAction(
            id: 'manga_edit_audio_line',
            icon: FushiIcons.voice,
            label: t.manga_audio_line_edit,
            run: () => _editAudioLine(audioLine),
          ),
      ],
    );
  }

  /// 长按 / 右键落点那句（命中文本块的句子分组）的 OCR 块；没点中文本块为 null。
  _MangaHitSentence? _hitSentenceAt(Map<dynamic, dynamic> hit) {
    final MokuroPayload? payload = _payload;
    final int? pageIndex = payload == null
        ? null
        : MangaFushiPage.mangaHitPageIndex(hit, payload.images.length);
    final Object? group = hit['group'];
    if (payload == null || pageIndex == null || group is! num) return null;
    final List<int> blocks = mangaSentenceGroupBlockIndices(
      payload.images[pageIndex],
      group.toInt(),
    );
    return blocks.isEmpty ? null : (pageIndex: pageIndex, blocks: blocks);
  }

  /// 落点那句能「从此句播放」时返回它（右键菜单 / 长按面板据此列这一项）：点中了
  /// 气泡，且成品音频 / 现场朗读正在进行、接得上这句（[_MangaReadAloudSupport.canPlayFromSentence]）。
  _MangaHitSentence? _playFromTargetAt(Map<dynamic, dynamic> hit) {
    final _MangaHitSentence? target = _hitSentenceAt(hit);
    if (target == null || !_readAloud.canPlayFromSentence(target)) return null;
    return target;
  }

  /// 页内 JS 的非左键、非右键按下（`onMangaPointerSeek`，payload 同右键菜单的落点
  /// `{page, group}`）：按键绑的是有声书的「跳到点击句」（默认中键，与小说阅读器、
  /// 歌词页同一个绑定 [isSeekToClickedSentenceButton]）就从点中那句播。
  ///
  /// 漫画页自己的鼠标绑定优先：同一个键在 manga / universal / global 阶梯上绑了别的
  /// 动作时（由 Flutter 侧 [_handleMangaPointerDown] 或鼠标桥执行），这里让位，不让
  /// 一次按下既翻页又跳句（[MangaFushiPage.seekToClickedLineClaimsButton]）。
  void _onMangaPointerSeek(int button, String payloadJson) {
    if (!MangaFushiPage.seekToClickedLineClaimsButton(
      appModel.shortcutRegistry,
      button,
    )) {
      return;
    }
    // 非左键按下已把 OS 键盘焦点交给原生 WebView（BUG-4718 同族），收回来。
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    if (decoded is! Map || !mounted) return;
    final _MangaHitSentence? target = _hitSentenceAt(decoded);
    if (target == null) return;
    _readAloud.playFromSentence(target);
  }

  /// 落点那句在这卷有声漫画演出稿里时返回它（菜单 / 长按面板据此列「编辑这句配音」，
  /// 拍板 bnAC_eferQ）；没点中气泡、没有演出稿、旧版只读时为 null。
  Future<_MangaHitSentence?> _audioLineTargetAt(
    Map<dynamic, dynamic> hit,
  ) async {
    final _MangaHitSentence? target = _hitSentenceAt(hit);
    if (target == null || appModel.database.writeGate.isReadonly) {
      return null;
    }
    final bool known = await mangaAudioHasLineAt(
      appModel,
      bookKey: widget.bookKey,
      page: target.pageIndex,
      blocks: target.blocks,
    );
    return known ? target : null;
  }

  /// 就地改这一句配音（不离开阅读页）；改动影响读法且这句已生成过时只重生成这一句。
  Future<void> _editAudioLine(_MangaHitSentence target) =>
      editMangaAudioLineInPlace(
        context,
        host: appModel,
        bookKey: widget.bookKey,
        page: target.pageIndex,
        blocks: target.blocks,
      );

  /// 长按 / 右键落点的可复制 OCR 文本（反馈 hjUlprxxKI：把漫画 OCR / mokuro 文本
  /// 复制出去，例如贴进 AI 聊天问意思）。JS 只回传落点页号 `page` 与命中文本块的
  /// 句子分组号 `group`（overlay 的 `_ocrHitPayload`）；文本真值在 Dart 侧从该页
  /// OCR 块算（与查词 / 制卡 / 朗读同一次分组）：[_MangaOcrCopyTexts.sentence] 是
  /// 点中那句的整句，[_MangaOcrCopyTexts.page] 是整页按阅读顺序一行一句。
  /// 没有对应文字的项为 null，菜单 / 面板就不列它。
  _MangaOcrCopyTexts _ocrCopyTextsAt(Map<dynamic, dynamic> hit) {
    final MokuroPayload? payload = _payload;
    final int? pageIndex = payload == null
        ? null
        : MangaFushiPage.mangaHitPageIndex(hit, payload.images.length);
    if (payload == null || pageIndex == null) {
      return (sentence: null, page: null);
    }
    final MokuroImage image = payload.images[pageIndex];
    final Object? rawGroup = hit['group'];
    return (
      sentence: rawGroup is num
          ? mangaSentenceGroupCopyText(image, rawGroup.toInt())
          : null,
      page: mangaPageCopyText(image, rightToLeft: _spreadDirection == 'rtl'),
    );
  }

  Future<void> _copyOcrText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) FushiToast.show(msg: t.copied_to_clipboard);
  }

  /// 右键菜单的图片动作作用于右键落点那一页 [pageIndex]（与长按面板同一口径），
  /// 不是当前跨页的主页：双页跨页右键左页，复制出来的必须是左页（反馈 NfaXdQeLyD）。
  Future<void> _runMangaPageImageAction(
    ImageAction action,
    int pageIndex,
  ) async {
    final File? file = await _mangaPageFileAt(pageIndex);
    if (file == null || !await file.exists()) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await runImageAction(action, file);
  }

  Future<void> _setMangaPageAsCover(int pageIndex) async {
    final File? source = await _mangaPageFileAt(pageIndex);
    final EpubBookRow? row = _bookRow;
    if (source == null || row == null || !await source.exists()) return;
    final String relative = p
        .relative(
          source.path,
          from: rootRegistry.tryResolveNullable(row.extractDir),
        )
        .replaceAll('\\', '/');
    await (appModel.database.update(appModel.database.epubBooks)
          ..where((t) => t.uid.equals(row.uid)))
        .write(EpubBooksCompanion(coverPath: Value<String?>(relative)));
    if (mounted) FushiToast.show(msg: t.manga_page_set_cover);
  }

  Future<void> _showReaderContextMenu(String payloadJson) async {
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    if (decoded is! Map || !mounted) return;
    final _MangaOcrCopyTexts ocrTexts = _ocrCopyTextsAt(decoded);
    final _MangaHitSentence? playFrom = _playFromTargetAt(decoded);
    final _MangaHitSentence? audioLine = await _audioLineTargetAt(decoded);
    if (!mounted) return;
    // 图片项（复制 / 分享 / 保存 / 设为封面）绑右键落点那一页；没落在页上就不列，
    // 不回落当前页（跨页时当前页只是两页之一）。
    final int? hitPage = MangaFushiPage.mangaHitPageIndex(
      decoded,
      _payload?.images.length ?? 0,
    );
    final double x = (decoded['x'] as num?)?.toDouble() ?? 0;
    // JS clientY 是 WebView 视口坐标；固定态顶栏让位时 WebView 顶部不在屏幕 0。
    final double y =
        ((decoded['y'] as num?)?.toDouble() ?? 0) + _chromeTopInset;
    // BUG-1438（与 BUG-129/261/381/781 同族）：JS 报的 clientX/clientY 是 **真实屏幕
    // 坐标**——漫画页整棵子树被 FushiAppUiScaleNeutralizer 中和回净缩放=1（见
    // manga_fushi_source.dart），WebView 全出血铺满真实视口。但 showMenu 的
    // RelativeRect 落在根 Navigator 的 Overlay 坐标系，而该 Overlay 在全局
    // FushiAppUiScale 的 FittedBox 之内（**缩放画布**空间，尺寸 = 真实视口 / scale）。
    //
    // 修复前把真实坐标直接当画布坐标喂进去，菜单实际渲染在「点击点 × scale」：
    // 界面大小 125% 时右键点在 (800,600) 菜单跑到 (1000,750)，越靠右下偏得越远；
    // 调小到 50% 则菜单缩向左上角。同理 MediaQuery.of(context).size 在中和层内是
    // **真实视口**尺寸（比 overlay.size 大 scale 倍），当作 RelativeRect 的 right/bottom
    // 会让贴边翻转判断一起失准。
    //
    // 修法与同族一致：不读 scale 数值逆算（自动模式下生效 scale ≠ appModel.appUiScale），
    // 而用 Overlay 的 RenderBox 沿真实渲染变换链把锚点映射到 Overlay 本地坐标——中间的
    // FittedBox 缩放被 render transform 自动吸收，对任意 scale 自洽；scale=1 时变换为
    // 单位阵，逐像素等价（向后兼容）。边界同步改用 overlay.size。
    final RenderBox overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final Offset anchor = overlay.globalToLocal(Offset(x, y));
    final _MangaContextAction? action =
        await showFushiMenu<_MangaContextAction>(
          context: context,
          position: RelativeRect.fromRect(
            Rect.fromLTWH(anchor.dx, anchor.dy, 1, 1),
            Offset.zero & overlay.size,
          ),
          items: <PopupMenuEntry<_MangaContextAction>>[
            // 有声漫画 / 朗读进行中右键点在气泡上：从这句播（反馈 RCsvzByem-，与小说
            // 有声书的「从本句播放」同名同义）。
            if (playFrom != null)
              PopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.playFromSentence,
                child: Text(t.play_from_cue),
              ),
            // 右键点在 OCR 文本块上才有「复制文字」；本页有 OCR 文字就有「复制本页
            // 文字」（反馈 hjUlprxxKI）。
            if (ocrTexts.sentence != null)
              PopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.copyText,
                child: Text(t.manga_ocr_copy_text),
              ),
            if (ocrTexts.page != null)
              PopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.copyPageText,
                child: Text(t.manga_ocr_copy_page_text),
              ),
            // 右键点在已进演出稿的气泡上：就地改这句配音（拍板 bnAC_eferQ）。
            if (audioLine != null)
              PopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.editAudioLine,
                child: Text(t.manga_audio_line_edit),
              ),
            if (playFrom != null ||
                ocrTexts.sentence != null ||
                ocrTexts.page != null ||
                audioLine != null)
              const PopupMenuDivider(),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.previous,
              child: Text(t.manga_previous_page),
            ),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.next,
              child: Text(t.manga_next_page),
            ),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.jump,
              child: Text(t.manga_jump_to_page),
            ),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.direction,
              child: Text(
                _spreadDirection == 'rtl'
                    ? t.manga_direction_ltr
                    : t.manga_direction_rtl,
              ),
            ),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.zoomIn,
              enabled: _zoomPercent < kMangaZoomMaxPercent,
              child: Text('${t.manga_zoom} + ($_zoomPercent%)'),
            ),
            PopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.zoomOut,
              enabled: _zoomPercent > kMangaZoomMinPercent,
              child: Text('${t.manga_zoom} − ($_zoomPercent%)'),
            ),
            // 图片动作按平台列（与长按图片面板同一判据 [imageActionsFor]）。
            if (hitPage != null) ...<PopupMenuEntry<_MangaContextAction>>[
              for (final ImageAction imageAction in imageActionsFor(
                defaultTargetPlatformForImageSave(),
              ))
                PopupMenuItem<_MangaContextAction>(
                  value: _MangaContextAction.forImageAction(imageAction),
                  child: Text(imageActionLabel(imageAction)),
                ),
              PopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.setCover,
                child: Text(t.manga_page_set_cover),
              ),
            ],
          ],
        );
    if (!mounted || action == null) return;
    switch (action) {
      case _MangaContextAction.playFromSentence:
        if (playFrom != null) _readAloud.playFromSentence(playFrom);
        return;
      case _MangaContextAction.copyText:
        final String? sentence = ocrTexts.sentence;
        if (sentence != null) await _copyOcrText(sentence);
        return;
      case _MangaContextAction.copyPageText:
        final String? pageText = ocrTexts.page;
        if (pageText != null) await _copyOcrText(pageText);
        return;
      case _MangaContextAction.editAudioLine:
        if (audioLine != null) await _editAudioLine(audioLine);
        return;
      case _MangaContextAction.previous:
        await (_mode.isContinuous
            ? _jumpToPageAnchor('prev')
            : _onMangaTurn('prev'));
        return;
      case _MangaContextAction.next:
        await (_mode.isContinuous
            ? _jumpToPageAnchor('next')
            : _onMangaTurn('next'));
        return;
      case _MangaContextAction.jump:
        await _showPageJumpDialog();
        return;
      case _MangaContextAction.direction:
        await _setSpreadDirection(_spreadDirection == 'rtl' ? 'ltr' : 'rtl');
        return;
      case _MangaContextAction.zoomIn:
        await _setZoomPercent(_zoomPercent + 10);
        return;
      case _MangaContextAction.zoomOut:
        await _setZoomPercent(_zoomPercent - 10);
        return;
      case _MangaContextAction.copyImage:
      case _MangaContextAction.shareImage:
      case _MangaContextAction.saveImage:
        if (hitPage != null) {
          await _runMangaPageImageAction(action.imageAction!, hitPage);
        }
        return;
      case _MangaContextAction.setCover:
        if (hitPage != null) await _setMangaPageAsCover(hitPage);
        return;
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // 漫画页是**窗口全屏的合法宿主**之一：全屏键（默认 F11）只在小说 / 漫画 / 视频里
    // 能进入全屏，靠的就是下面那层 [WindowFullscreenHost] 声明。用局部变量而不是把
    // 整棵树往里缩一级，纯粹是为了不给这个文件制造一次全量重缩进的 diff。
    final Widget page = PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        // Cache the navigator before either async cleanup step; this callback
        // must not read BuildContext after an await.
        final NavigatorState navigator = Navigator.of(context);
        // Fullscreen is a presentation layer above the reader route. Back/Esc
        // leaves that layer first and keeps the current WebView/page intact.
        if (await _exitOwnedFullscreenBeforePop()) return;
        if (!mounted) return;
        // 上面那次 await 期间外部导航（长按图标快捷方式 / 卡片来源回跳）可能已经
        // 经 closeActive 收页；也可能连按两次返回。退出流程只许跑一遍。
        if (!claimSourceExit()) return;
        // BUG-2119 口径（视频页 / 小说页 / PDF 页同此）：**退出不等落库**。
        // onWillPop 是位置 flush + closeMedia 两笔 drift 写，而一条 SQLITE_BUSY 后
        // 未 reset 的写语句能让整条连接上每次 COMMIT 都抛错（2026-09-04 真机）；
        // 旧写法 `await onWillPop(); navigator.pop();` 一旦挂在那个 await 上就再也
        // pop 不了：`canPop: false` 已经关掉了 iOS 的侧滑返回，iOS 又没有系统返回
        // 键，页内的返回按钮按下去也没反应，用户只能杀进程重开。
        exitAfterPersist(
          persist: onWillPop,
          exit: () => navigator.pop(),
          onPersistError: (Object error, StackTrace stack) => ErrorLogService
              .instance
              .log('MangaFushi.exitFlush', error, stack),
        );
      },
      child: Scaffold(
        // 底色跟随「漫画 · 底色」偏好；与 WebView 文档的 html,body 同源
        // （[_backgroundCssValue]），否则正文边界会切出一条色差带。
        backgroundColor: _backgroundColor,
        resizeToAvoidBottomInset: false,
        // 屏幕尺寸 Stack：WebView 以 scale 1.0、inset 0 渲染，buildDictionary() 是
        // 全出血 sibling，calcPopupPosition 才能把 JS getClientRects 视口坐标直接
        // 当屏幕坐标（弹窗坐标契约）。buildDictionary() 绝不嵌进有 padding/偏移/
        // 滚动的子树。
        // 键盘兜底必须包住正文、chrome 和词典弹层。旧结构只包正文 WebView，
        // 词典 WebView 获得焦点后变成 sibling，左右键/Escape 不再经过本处理器。
        //
        // 手柄同理：桌面轮询路径把 GamepadButtonIntent 派给 primaryFocus 所在
        // 子树的 Actions，Android 的 gameButton* 键事件经全局 wrapper 转成同一
        // Intent——Actions 必须是正文 WebView 与词典弹层的共同祖先，词典 WebView
        // 持焦时手柄键才仍经过本页（先关弹窗再退页的两级阶梯，而非全局 maybePop）。
        body: Actions(
          actions: <Type, Action<Intent>>{
            GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
              onInvoke: (GamepadButtonIntent intent) =>
                  _handleGamepadButton(intent.button),
            ),
          },
          child: Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: _handleReaderKey,
            // 鼠标通道与键盘/手柄挂在同一层，作用域同样是「正文 WebView + chrome +
            // 词典弹层」的共同祖先。`translucent` 让本层自己占住命中（默认
            // deferToChild 在空白区收不到按下）；[Listener] 不进手势竞技场也不消费
            // 事件，下层 WebView / 弹层照常收到同一次按下。
            //
            // ⚠️ 本 Listener 只覆盖**指针归 Flutter 的**那部分：原生 WebView（正文页图
            // 与 OCR 文本层）在 Windows 之外会把指针整个吃掉，那片区域由页内 JS 的鼠标
            // 桥回传（见注入处）。两条路按平台互斥，不会重复触发。
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handleMangaPointerDown,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 固定态顶栏让位：WebView 顶部下移，JS 视口坐标经
                  // [_chromeTopInset] 换算回屏幕坐标（选区 / 右键菜单两处）。
                  Positioned.fill(
                    top: _chromeTopInset,
                    bottom: _chromeBottomInset,
                    child: _buildBody(),
                  ),
                  // 卷页覆盖层（与 WebView 同框，不吃指针）。
                  if (_mangaCurlEnabled)
                    Positioned.fill(
                      top: _chromeTopInset,
                      bottom: _chromeBottomInset,
                      child: _buildMangaCurlOverlay(),
                    ),
                  // 全局悬浮球的场景按钮（零尺寸，见 [_buildMangaFloatingBallScene]）。
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 0,
                    height: 0,
                    child: _buildMangaFloatingBallScene(),
                  ),
                  if (_sourceReviewSession
                      case final SourceReviewSession session)
                    Positioned(
                      // 固定态顶栏占布局高（含状态栏），横幅贴它下沿；悬浮态
                      // 顶栏不占位，横幅自己让出状态栏。
                      top: _chromeTopInset,
                      left: 0,
                      right: 0,
                      // 横幅自己带 SafeArea（状态栏 + 横屏刘海），外面不能再套一层
                      // SafeArea：外层先把左右 padding 扣掉，刘海那一侧就成了横幅底色
                      // 以外的空白条（BUG-4733）。固定态顶栏已让出状态栏，这里只摘掉
                      // 顶部 padding，免得横幅再让一遍。
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: _chromeTopInset > 0,
                        child: SourceReviewBanner(
                          runHidden: runWithLookupPopupHidden,
                          session: session,
                          onReturn: () =>
                              unawaited(Navigator.of(context).maybePop()),
                        ),
                      ),
                    ),
                  // OCR 进度浮标 + 报错提示：顶栏下沿的右上角，不随顶栏收起
                  // （查词弹窗盖在它们上面）。
                  _buildOcrStatusCorner(),
                  // 顶栏 = 返回键 + 标题/页码 + 动作组。
                  //
                  // 返回键是本页**唯一**的出口，它的可见性只能由用户意图
                  // （[_chromeVisible]）决定，绝不能再挂内容状态门控。
                  //
                  // 旧条件是 `_bookRow != null && !_loadFailed && _chromeVisible`：
                  // 加载失败或一直没就绪时，正文区只剩一行「找不到书籍文件」，而
                  // 这颗按钮**跟着一起消失**。漫画正文是原生 WebView、空白点击已被
                  // 翻页占用，页内没有第二条退出通道；iOS 又没有系统返回键，
                  // `PopScope(canPop: false)` 还顺手关掉了侧滑返回——三者叠加的结果
                  // 是用户只能杀进程。出口不是内容的一部分，不随内容存亡。
                  //
                  // 所以栏本体只受 [_chromeVisible]（固定态）/ 加悬浮唤出态门控；
                  // 内容门控只落在栏里的**动作组**上（[_buildTopChrome]）：没有正文
                  // 时页码 / 布局 / 缩放全无意义，栏只剩返回键。
                  //
                  // 2026-10 重设计：栏是浮动胶囊，显隐经 [MangaChromeReveal] 做
                  // fade + slide（顶部向上退、底部向下退），退场播完才卸载。
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: MangaChromeReveal(
                      // 正文就绪前后各是一个 Reveal：悬浮态加载中无条件画栏
                      // （出口），书一就绪就该**立即**收起，而不是对着首屏页图
                      // 播一段退场；之后的显隐（中央点击 / M 键）才走动效。
                      key: ValueKey<bool>(_chromeContentReady),
                      visible: mangaChromeBarPainted(
                        floating: _chromeFloating,
                        chromeVisible: _chromeVisible,
                        transientVisible: _chrome.transientVisible,
                        contentReady: _chromeActionsEnabled,
                      ),
                      // 翻页只写 _pageNotifier、不 setState：书签键的实心 / 空心要跟页走，
                      // 所以 chrome 随页码重建（动作表是轻量值对象）。
                      child: ValueListenableBuilder<int>(
                        valueListenable: _pageNotifier,
                        builder: (BuildContext _, int _, Widget? _) =>
                            _buildTopChrome(),
                      ),
                    ),
                  ),
                  // 换章装载中：正文上盖一层加载指示（BUG-3221）。章末不再弹「下一章」
                  // 卡片——翻过末页本来就直接换章，卡片只是多余的一步（用户反馈）；
                  // 换章真正缺的是「正在加载」的反馈，否则用户以为没翻动、会多滑。
                  Positioned.fill(child: _buildChapterSwitchingOverlay()),
                  // 底部 chrome = 页码滑块胶囊 + M3E 悬浮工具栏（按钮组 + FAB）。
                  // 可见性与顶栏同判据（同一条 chrome），但额外要求有正文——没有
                  // 页就没有可跳的页，工具栏动作也无意义。
                  //
                  // 滑块单独 ExcludeFocus（见 [_buildBottomChrome]）：Slider 是可
                  // Tab 到的焦点节点，拿到焦点后左右方向键被它自己的 Shortcuts
                  // 吃掉、到不了 _handleReaderKey（docs/agent/focus-ownership.md）；
                  // 鼠标/触摸拖动不经焦点，功能不受影响。工具栏按钮与顶栏按钮一样
                  // 可 Tab 遍历（Enter 确认），方向键照常冒泡到本页翻页。
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: MangaChromeReveal(
                      fromTop: false,
                      visible:
                          _chromeActionsEnabled &&
                          mangaChromeBarPainted(
                            floating: _chromeFloating,
                            chromeVisible: _chromeVisible,
                            transientVisible: _chrome.transientVisible,
                            contentReady: _chromeActionsEnabled,
                          ),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _pageNotifier,
                        builder: (BuildContext _, int _, Widget? _) =>
                            _buildBottomChrome(),
                      ),
                    ),
                  ),
                  // 逐格读底部浮条（触屏）：‹ 序号 › ✕。桌面走键盘 / 滚轮，不出浮条。
                  // 文字条开着时让到它上方。
                  if (!isDesktopPlatform)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom:
                          MediaQuery.paddingOf(context).bottom +
                          mangaTextStripReserve(
                            _readerPreferences,
                            _textStripLayout,
                          ).bottom +
                          kMangaChromeBottomGap,
                      child: MangaChromeReveal(
                        fromTop: false,
                        visible: _bubbleFocusActive,
                        child: Center(
                          child: MangaBubbleFocusBar(
                            index: _bubbleFocusIndex,
                            total: _bubbleFocusTotal,
                            rtl: _spreadDirection == 'rtl',
                            onStep: _stepBubbleFocus,
                            onExit: _exitBubbleFocus,
                          ),
                        ),
                      ),
                    ),
                  // 隐藏界面时角落常驻页码：全出血阅读下唯一的进度可见性。
                  if (!_chromeVisible &&
                      _chromeContentReady &&
                      _readerPreferences.showPageNumber)
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: SafeArea(
                        child: MangaHiddenPageBadge(
                          pageListenable: _pageNotifier,
                          label: _pageLabel,
                        ),
                      ),
                    ),
                  // BUG-1888：隐藏态唯一的唤回入口（理由见 [_chromeVisible]）。
                  // 与返回键同理不挂内容门控——否则「隐藏界面后内容加载失败」会把
                  // 唤回按钮一并抹掉，连带返回键再也叫不回来。
                  if (!_chromeVisible)
                    Positioned(
                      top: 0,
                      right: 0,
                      child: SafeArea(
                        child: Opacity(
                          opacity: 0.35,
                          child: FushiIconButtonControl(
                            key: const ValueKey<String>(
                              'manga_chrome_show_button',
                            ),
                            tooltip: t.manga_interface_show,
                            iconSize: 20,
                            color: Colors.white,
                            icon: const FushiIcon(Icons.visibility_outlined),
                            onPressed: _toggleMangaChrome,
                          ),
                        ),
                      ),
                    ),
                  // 查词弹窗层：必须在同一个键盘 Focus 子树里，否则原生词典
                  // WebView 持焦后会吞掉翻页键。
                  //
                  // 必须是本 Stack 的**最后一个**孩子（反馈 8HcJchWAcr）：弹窗是模态
                  // 浮层，它的全屏 dismiss barrier 要盖住 chrome——此前 chrome 排在
                  // 弹窗之后，弹窗开着时点底栏按钮直接打开快捷设置 / 页面网格。iOS 上
                  // 后果更重：弹窗是带圆角裁剪的平台视图，engine 把排在它**之后**的
                  // Flutter 内容（chrome、由 chrome 打开的面板）并进**这一个**平台视图
                  // 的 overlay 层，再按它的圆角形状裁剪（`flow/view_slicer.cc`
                  // SliceViews 对 j<=i 的平台视图取并集挂到第 i 个视图上 +
                  // `FlutterPlatformViewsController.mm` ApplyNonRectClipToOverlayCanvas），
                  // 弹窗外的 chrome 整块消失、只在弹窗圆角矩形里露出来。弹窗排最后，
                  // chrome 只叠在正文 WebView（无非矩形裁剪）之上，弹窗之后没有 Flutter
                  // 内容。守卫：test/pages/manga_fushi_page_test.dart。
                  Positioned.fill(
                    key: const ValueKey<String>('manga_dictionary_host'),
                    child: buildDictionary(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // 桌面自绘顶栏挂在 Navigator 外只认根主题 surface；漫画页最顶上一排可能是
    // 顶栏（固定 / 悬浮暗条）、回看横幅或「漫画 · 底色」（黑 / 白 / 灰），都
    // 与 surface 不同源，不上报就在页顶切出一条异色带。零布局。
    return WindowFullscreenHost(
      child: FushiTitleBarColorScope(
        colors: _desktopTitleBarColors(context),
        // 顶栏（固定 / 悬浮唤出）画着时沉浸标题行跟着浮出：唤出工具栏即可拖窗口 /
        // 点窗口按钮（BUG-4115，与视频页控制条、EPUB 阅读器同一套）；栏收起时
        // 标题行照旧隐去，页图顶端照常点。判据与顶栏的 [MangaChromeReveal] 同源。
        child: FushiTitleBarRevealScope(
          revealed: mangaChromeBarPainted(
            floating: _chromeFloating,
            chromeVisible: _chromeVisible,
            transientVisible: _chrome.transientVisible,
            contentReady: _chromeActionsEnabled,
          ),
          child: page,
        ),
      ),
    );
  }

  /// BUG-1888：切换界面可见性。移动端联动系统栏——隐藏界面即进入沉浸式全屏；
  /// 桌面的窗口级全屏走全局 F11（[ShortcutAction.globalToggleFullscreen]），
  /// 与本页无关，两者可叠加使用。
  void _toggleMangaChrome() {
    setState(() {
      _chromeVisible = !_chromeVisible;
    });
    _applyMangaImmersiveMode();
  }

  /// 移动端系统栏跟随界面可见性：隐藏 → immersiveSticky（连状态栏/导航栏一起
  /// 收掉，边缘滑动可临时唤出）；显示 → 回到 edgeToEdge，与 [AppModel.openMedia]
  /// 打开媒体后的常规形态一致。桌面无系统栏概念，直接返回。
  void _applyMangaImmersiveMode() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    SystemChrome.setEnabledSystemUIMode(
      _chromeVisible ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
      overlays: _chromeVisible
          ? SystemUiOverlay.values
          : const <SystemUiOverlay>[],
    );
  }

  /// 正文是否就绪（与界面可见性无关）。加载失败 / 本章未下载都算没有正文。
  ///
  /// 单独拆出来是因为隐藏态（[_chromeVisible] == false）下仍要画页码角标，而
  /// [_chromeActionsEnabled] 把可见性也算了进去，在隐藏态恒假。
  bool get _chromeContentReady =>
      _bookRow != null && !_loadFailed && !_chapterNotDownloaded;

  /// 顶栏动作是否有意义：没有正文（加载失败 / 本章未下载）时只剩返回键。
  bool get _chromeActionsEnabled => _chromeContentReady && _chromeVisible;

  /// 整卷标题（OCR 任务名等）：书架在线条目 = `作品 · 章`；本地卷 = 书名。
  String get _volumeDisplayTitle {
    final String? series = _chromeSubtitle;
    return series == null ? _chromeTitle : '$series · $_chromeTitle';
  }

  /// 栏主标题：书架在线条目 = 章节名；本地卷 = 书名。
  String get _chromeTitle {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry != null &&
        _shelfChapterIndex >= 0 &&
        _shelfChapterIndex < entry.chapters.length) {
      return mangaChapterDisplayName(entry.chapters[_shelfChapterIndex]);
    }
    return _bookRow?.title ?? '';
  }

  /// 栏副标题（第二行）：书架在线条目 = 作品名；本地卷没有第二行。
  String? get _chromeSubtitle {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry != null &&
        _shelfChapterIndex >= 0 &&
        _shelfChapterIndex < entry.chapters.length) {
      return entry.series.title;
    }
    return null;
  }

  /// 这一帧的 chrome 排布：哪些动作在顶部胶囊 / 底部工具栏 / 「更多」。顶栏与
  /// 底栏各算一次（纯函数、动作表是轻量值对象），两边读到的是同一份结论。
  MangaChromePlan _chromePlan() {
    final bool ready = _chromeActionsEnabled;
    // Apple 没有 FAB：识别框开关是布局里的一颗普通按钮（[_chromeActionGroups]），
    // 不再另占 FAB 宽。
    return planMangaChrome(
      width: MediaQuery.sizeOf(context).width,
      groups: ready ? _chromeActionGroups() : const <List<MangaChromeAction>>[],
      hasFab: ready && !isGlassDesign(context),
    );
  }

  /// 识别框开关的字形（FAB 与 Apple 工具栏按钮共用）：开 = 实心。
  IconData get _ocrBoxesIcon =>
      _showOcrBoxes ? Icons.highlight_alt : Icons.highlight_alt_outlined;

  /// 识别框开关（查词的入口）作为工具栏动作：Apple 下替代 FAB。优先级最高，
  /// 工具栏放不下时最后才降到右上角。与 FAB / 快捷键 / 悬浮球同一执行体。
  MangaChromeAction _ocrBoxesToggleAction({
    MangaChromeSlot slot = MangaChromeSlot.toolbar,
  }) => MangaChromeAction(
    key: const ValueKey<String>('manga_ocr_boxes_toggle'),
    icon: _ocrBoxesIcon,
    label: t.manga_ocr_boxes_toggle,
    slot: slot,
    priority: MangaControlItem.ocrBoxes.foldPriority,
    active: _showOcrBoxes,
    onPressed: () => unawaited(_toggleOcrBoxes()),
  );

  Widget _buildTopChrome() {
    final bool ready = _chromeActionsEnabled;
    final MangaChromePlan plan = _chromePlan();
    return MangaReaderTopBar(
      key: const ValueKey<String>('manga_reader_top_bar'),
      title: ready ? _chromeTitle : '',
      subtitle: ready ? _chromeSubtitle : null,
      floating: _chromeFloating,
      backTooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onBack: () => Navigator.of(context).maybePop(),
      // 点标题 = 打开导航（与小说阅读器同口径）：书架在线条目是章节目录，本地卷
      // 没有「章」，给页面一览。
      onTitleTap: !ready
          ? null
          : _shelfEntry != null
          ? (_switchingChapter ? null : () => unawaited(_showChapterPicker()))
          : () => unawaited(_showPageGrid()),
      titleTooltip: _shelfEntry != null
          ? t.manga_series_chapters_action
          : t.manga_reader_page_grid,
      status: ready ? _buildChromeStatus() : null,
      actions: plan.top,
      overflowActions: <MangaChromeAction>[
        if (_mangaJumpHistoryMenuAction() case final MangaChromeAction a) a,
        ...plan.overflow,
      ],
      jumpItems: _mangaJumpToolbarItems(),
    );
  }

  /// 底部 chrome：页码滑块胶囊（整卷 1 页时不画）叠在悬浮工具栏 + FAB 上方。
  Widget _buildBottomChrome() {
    final MangaChromePlan plan = _chromePlan();
    return MangaReaderBottomChrome(
      key: const ValueKey<String>('manga_reader_bottom_chrome'),
      slider: ExcludeFocus(
        child: MangaReaderBottomBar(
          key: const ValueKey<String>('manga_reader_bottom_bar'),
          pageCount: _payload?.images.length ?? 0,
          pageListenable: _pageNotifier,
          currentPage: () => _pageNotifier.value,
          rtl: _spreadDirection == 'rtl',
          onPageCommitted: (int pageIndex) {
            _recordMangaJumpDeparture(
              source: JumpSource.progressBar,
              targetPage: pageIndex,
            );
            unawaited(_jumpToPage(pageIndex + 1));
          },
          onPageTap: () => unawaited(_showPageJumpDialog()),
          pageTapTooltip: t.manga_jump_to_page,
          onPreviousChapter: _shelfEntry == null
              ? null
              : () => unawaited(_goToAdjacentChapter(forward: false)),
          onNextChapter: _shelfEntry == null
              ? null
              : () => unawaited(_goToAdjacentChapter(forward: true)),
          previousChapterTooltip: t.manga_series_previous_chapter,
          nextChapterTooltip: t.manga_series_next_chapter,
          pagePreview: _pageThumbnail,
          bubbleLabel: _pageLabelFor,
          jumpMarks: _mangaJumpMarks(),
        ),
      ),
      toolbar:
          _buildPlaybackBar(plan) ??
          MangaReaderToolbar(
            groups: plan.toolbar,
            // FAB = 本页主操作：识别框开关（查词的入口）。开 = 圆角方、关 = 圆，按
            // M3E 弹簧形状变形；与快捷键 / 悬浮球同一执行体。Apple 无 FAB，开关
            // 在工具栏里（[_ocrBoxesToggleAction]）。
            fab: isGlassDesign(context)
                ? null
                : KeyedSubtree(
                    key: const ValueKey<String>('manga_ocr_boxes_toggle'),
                    child: FushiToolbarFab(
                      icon: _ocrBoxesIcon,
                      tooltip: t.manga_ocr_boxes_toggle,
                      rounded: _showOcrBoxes,
                      morphing: true,
                      onPressed: () => unawaited(_toggleOcrBoxes()),
                    ),
                  ),
          ),
    );
  }

  /// 朗读 / 有声播放期间替换底栏工具栏那一行的播放条（与小说阅读器的有声书播放条
  /// 同一思路，用户 2026-11-21）；没在播放时为 null（照常画工具栏）。
  ///
  /// 播放条与工具栏同高、坐在同一个槽里，所以固定态正文让位高度不变、悬浮态照旧浮在
  /// 页图上并跟着底栏一起收起——画面不会因为开始播放被挤上去，也不会在收起界面后
  /// 还留一块浮层。底栏原有按钮并进播放条中段（[_playbackBarMiddle]）。
  Widget? _buildPlaybackBar(MangaChromePlan plan) {
    final MangaAudioPlaybackDriver? audio = _readAloud.audio;
    if (audio != null) {
      return MangaAudioPlaybackBar(
        key: ValueKey<MangaAudioPlaybackDriver>(audio),
        driver: audio,
        keyHints: _readAloudKeyHints,
        onStop: _readAloud.stopAudio,
        onExportClip: () => unawaited(_readAloud.exportClip()),
        exportingClip: _readAloud.clipExporting,
        middle: _playbackBarMiddle(plan),
      );
    }
    final MangaReadAloudController? readAloud = _readAloud.controller;
    if (readAloud != null && readAloud.isActive) {
      return MangaReadAloudBar(
        key: ValueKey<MangaReadAloudController>(readAloud),
        controller: readAloud,
        keyHints: _readAloudKeyHints,
        onVoice: () => unawaited(_readAloud.switchVoice()),
        middle: _playbackBarMiddle(plan),
      );
    }
    return null;
  }

  /// 播放条中段：底栏工具栏原有的按钮（同一份动作表、同一执行体），MD3 下再补上
  /// 识别框开关（平时是工具栏旁的 FAB；Apple 下它本来就在动作表里）。
  Widget? _playbackBarMiddle(MangaChromePlan plan) {
    final List<MangaChromeAction> actions = <MangaChromeAction>[
      for (final List<MangaChromeAction> g in plan.toolbar) ...g,
      if (!isGlassDesign(context) && _chromeActionsEnabled)
        _ocrBoxesToggleAction(),
    ];
    if (actions.isEmpty) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final MangaChromeAction a in actions)
          FushiIconButton(
            key: a.key,
            icon: a.icon,
            tooltip: a.label,
            padTouchTarget: true,
            busy: a.busy,
            selected: a.active && !a.busy,
            enabled: a.onPressed != null,
            onTap: a.onPressed,
          ),
      ],
    );
  }

  /// 页码胶囊文案：双页 spread 显示区间（如 `3-4 / 40`），单页原样。
  String? _pageLabel() {
    final int pageCount = _payload?.images.length ?? 0;
    if (pageCount <= 0) return null;
    return _pageLabelFor(_pageNotifier.value);
  }

  /// 任意 0-based 页号的读数（滑块拖动气泡用）：落在双页 spread 里时给区间。
  String _pageLabelFor(int page) {
    final int pageCount = _payload?.images.length ?? 0;
    final int spreadIndex = MangaFushiPage.spreadIndexForPage(_spreads, page);
    final MangaSpreadEntry? entry =
        (spreadIndex >= 0 && spreadIndex < _spreads.length)
        ? _spreads[spreadIndex]
        : null;
    return (entry != null && entry.isSpread)
        ? '${entry.pageIndices.first + 1}-'
              '${entry.pageIndices.last + 1} / $pageCount'
        : '${page + 1} / $pageCount';
  }

  /// 右上角 OCR 角落：进度浮标与报错提示是两个**独立**的部件，各自进出场。
  ///
  /// 进度浮标按偏好 `ocrProgressBadge` 完整 / 贴边 / 隐藏（反馈 IpdWk54b_G）；报错
  /// 提示（没有可用引擎）不看这项——隐藏的是进度，报错照样要看得见。整卷 / 边看边
  /// 识别的失败另走 [FushiToast]，同样不经过进度浮标。
  Widget _buildOcrStatusCorner() {
    final MangaOcrProgressBadgeStyle style =
        _readerPreferences.ocrProgressBadge;
    final Widget? badge = _buildOcrProgressBadge(
      docked: style == MangaOcrProgressBadgeStyle.edge,
    );
    final Widget? error = _buildOcrErrorNotice();
    const double inset = kMangaChromeEdgeInset + 4;
    final EdgeInsets badgePadding = style == MangaOcrProgressBadgeStyle.edge
        ? EdgeInsets.only(right: MediaQuery.paddingOf(context).right)
        : EdgeInsets.only(left: inset, right: inset);
    return Positioned(
      top: MediaQuery.paddingOf(context).top + kMangaChromeBarHeight,
      left: 0,
      right: 0,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          _ocrCornerSwitcher(
            style == MangaOcrProgressBadgeStyle.hidden ? null : badge,
            badgePadding,
          ),
          _ocrCornerSwitcher(
            error,
            EdgeInsets.only(
              left: inset,
              right: inset,
              top: badge != null && style != MangaOcrProgressBadgeStyle.hidden
                  ? 6
                  : 0,
            ),
          ),
        ],
      ),
    );
  }

  /// 角落部件的进出场：淡入淡出 + 纵向展开（另一颗随之平滑让位），时长走动效
  /// token（减弱动态效果 / 墨水屏归零）。
  Widget _ocrCornerSwitcher(Widget? child, EdgeInsets padding) {
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      reverseDuration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: Alignment.topRight,
        children: <Widget>[...previous, if (current != null) current],
      ),
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FadeTransition(
            opacity: animation,
            child: SizeTransition(
              sizeFactor: animation,
              axisAlignment: -1,
              child: child,
            ),
          ),
      child: child == null
          ? const SizedBox.shrink(
              key: ValueKey<String>('manga_ocr_corner_empty'),
            )
          : Padding(
              key: ValueKey<Key?>(child.key),
              padding: padding,
              child: child,
            ),
    );
  }

  /// OCR 进度浮标：整卷任务进度 `OCR 12/40 · DirectML`（BUG-1163：当前真正生效的
  /// 推理后端常驻显示，降级时琥珀色）/ 边看边识别中 / 排队中。只管进度；报错见
  /// [_buildOcrErrorNotice]。[docked] = 贴边形态。与顶栏可见性无关——隐藏界面时
  /// 进度也要看得见。
  Widget? _buildOcrProgressBadge({required bool docked}) {
    if (!_chromeContentReady) return null;
    if (_wholeVolumeOcrRunning) {
      final MangaOcrAcceleration? accel = _wholeVolumeOcrAcceleration;
      // 远程引擎先上传再识别，两段各自从 0 数到总页数：上传段换成上传文案，
      // 免得同一条「OCR x/y」走完又从 0 再走一遍（BUG-3605）。
      final String progress = _wholeVolumeOcrTotal <= 0
          ? 'OCR · ${t.manga_ocr_wizard_running}'
          : _wholeVolumeOcrUploading
          ? 'OCR · ${t.manga_remote_ocr_uploading(done: _wholeVolumeOcrDone, total: _wholeVolumeOcrTotal)}'
          : 'OCR $_wholeVolumeOcrDone/$_wholeVolumeOcrTotal';
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_ocr_acceleration_label'),
        text: accel == null ? progress : '$progress · ${accel.label}',
        shortText: _wholeVolumeOcrTotal > 0
            ? '$_wholeVolumeOcrDone/$_wholeVolumeOcrTotal'
            : null,
        warning: accel?.degraded ?? false,
        progress: _wholeVolumeOcrTotal > 0
            ? _wholeVolumeOcrDone / _wholeVolumeOcrTotal
            : null,
        docked: docked,
      );
    }
    if (_streamOcrBusy) {
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_stream_ocr_badge'),
        text: 'OCR · ${t.manga_ocr_wizard_running}',
        docked: docked,
      );
    }
    if (_volumeOcrQueued) {
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_ocr_queued_badge'),
        text: 'OCR · ${t.manga_reader_ocr_queued}',
        shortText: 'OCR',
        busy: false,
        docked: docked,
      );
    }
    return null;
  }

  /// OCR 报错提示：自动识别找不到可用引擎时常驻（直到改了引擎 / 排上任务）。与
  /// 进度浮标互不依附，进度浮标隐藏 / 贴边时它照样完整显示。
  Widget? _buildOcrErrorNotice() {
    if (!_chromeContentReady) return null;
    if (_volumeOcrNoEngine &&
        !_volumeOcrSettled &&
        _readerPreferences.ocrTrigger != 'manual') {
      return MangaOcrErrorNotice(
        key: const ValueKey<String>('manga_ocr_no_engine_notice'),
        text: t.manga_reader_ocr_unavailable_short,
      );
    }
    return null;
  }

  /// 页码右侧的状态胶囊：分镜导航状态；debug 下再挂一颗命中信息胶囊。
  Widget? _buildChromeStatus() {
    final List<Widget> chips = <Widget>[];
    // 与 _ensurePanelDetector / _tryPanelTurn 同一判据：pagedVertical 也走分页
    // 几何、分镜导航对它照常工作，chip 只认 spread 会让那个模式下有导航没状态。
    if (appModel.mangaPanelNavigation && _mode.isPaged) {
      final PanelDetectionStatus? status = _panelStatus;
      if (status != null) {
        final String label = switch (status) {
          PanelDetectionStatus.ready =>
            _panelCursor.index >= 0
                ? t.manga_panel_index(index: '${_panelCursor.index + 1}')
                : t.manga_panel_navigation,
          PanelDetectionStatus.empty => t.manga_panel_none,
          PanelDetectionStatus.unavailable => t.manga_panel_model_unavailable,
          PanelDetectionStatus.failed => t.manga_panel_detect_failed,
        };
        chips.add(
          MangaChromeStatusChip(
            key: const ValueKey<String>('manga_panel_status'),
            text: label,
            warning:
                status == PanelDetectionStatus.failed ||
                status == PanelDetectionStatus.unavailable,
          ),
        );
      }
    }
    if (kDebugMode && _debugOcrHitOrientation != null) {
      chips.add(
        MangaChromeStatusChip(
          key: const ValueKey<String>('manga_ocr_hit_debug'),
          text:
              '${_debugOcrHitOrientation == 'vertical' ? '竖排' : '横排'}'
              ' · ${_debugOcrHitCharacter ?? ''}'
              ' · ${_debugOcrSelectedText ?? ''}'
              ' · $_zoomPercent%',
        ),
      );
    }
    if (chips.isEmpty) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < chips.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(width: 6),
          chips[i],
        ],
      ],
    );
  }

  /// 当前窗口宽度下生效的工具栏布局（< [kMangaControlCompactWidth] 用窄窗那份）。
  /// 布局编辑器写偏好后本页 setState，下一帧即按新布局排。
  MangaControlLayout get _controlLayout => appModel.mangaControlLayoutFor(
    compact: MediaQuery.sizeOf(context).width < kMangaControlCompactWidth,
  );

  /// chrome 全部动作，按用户的工具栏布局（[MangaControlLayout]）声明：底部工具栏、
  /// 右上角、「更多」三组，组内顺序 = 布局里的顺序。每颗带固定的收起优先级
  /// [MangaControlItem.foldPriority]（越大越晚收起）：
  ///
  ///  * 底部纯图标工具栏放不下时按优先级从低到高降到右上角；
  ///  * 右上角默认全部平铺，放不下才从尾部收进「⋯」；
  ///  * 「更多」里的恒在「⋯」里。
  ///
  /// 出厂布局下声明顺序与优先级都与布局化之前写死的那张表一致（视觉等价）。
  /// 对当前书不适用的按钮（本地卷的章节目录、非手动触发的识别本卷、Material 下的
  /// 识别框开关……）在这里返回 null、不渲染，但仍留在布局里。
  ///
  /// Material 下识别框开关是底部 FAB（[_buildBottomChrome]），不在这张表里。
  List<List<MangaChromeAction>> _chromeActionGroups() {
    final MangaControlLayout layout = _controlLayout;
    List<MangaChromeAction> group(MangaControlSlot from, MangaChromeSlot to) =>
        <MangaChromeAction>[
          for (final MangaControlItem item in layout.itemsIn(from))
            if (_chromeActionFor(item, to) case final MangaChromeAction a) a,
        ];
    return <List<MangaChromeAction>>[
      group(MangaControlSlot.toolbar, MangaChromeSlot.toolbar),
      group(MangaControlSlot.top, MangaChromeSlot.top),
      group(MangaControlSlot.overflow, MangaChromeSlot.overflow),
    ];
  }

  /// 布局里的一颗按钮 → chrome 动作；不适用于当前书 / 运行态时返回 null。
  MangaChromeAction? _chromeActionFor(
    MangaControlItem item,
    MangaChromeSlot slot,
  ) {
    final int priority = item.foldPriority;
    switch (item) {
      case MangaControlItem.chapters:
        // 章节目录：只有书架里的在线条目才有「章」。本地卷（一卷一条目、
        // 无章节）和源浏览预览（没有书架身份）都不显示，免得给出一个点开
        // 必然是空的入口。
        if (_shelfEntry == null) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_chapters'),
          icon: Icons.list_alt_outlined,
          label: t.manga_series_chapters_action,
          slot: slot,
          priority: priority,
          onPressed: _switchingChapter
              ? null
              : () => unawaited(_showChapterPicker()),
        );
      case MangaControlItem.pageGrid:
        // 页面一览：全部页缩略图网格，点一页跳过去。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_page_grid_button'),
          icon: Icons.grid_view_rounded,
          label: t.manga_reader_page_grid,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_showPageGrid()),
        );
      case MangaControlItem.readingMode:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_mode_toggle_button'),
          icon: _mode.isContinuous
              ? Icons.view_day_outlined
              : Icons.auto_stories_outlined,
          label: t.manga_mode_toggle,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_toggleReadingMode()),
        );
      case MangaControlItem.spreadPreference:
        // 布局偏好（自动/单页/双页）循环切换：只对 spread 模式有意义，webtoon
        // 恒单页。
        if (_mode != MangaReadingMode.spread) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_spread_preference_button'),
          icon: _spreadPreferenceIcon,
          label: '${t.spread_mode}: $_spreadPreferenceLabel',
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_cycleSpreadPreference()),
        );
      case MangaControlItem.direction:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_direction_button'),
          icon: _spreadDirection == 'rtl'
              ? Icons.arrow_back
              : Icons.arrow_forward,
          label: _spreadDirection == 'rtl'
              ? t.manga_direction_rtl
              : t.manga_direction_ltr,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(
            _setSpreadDirection(
              (_pendingSpreadDirection ?? _spreadDirection) == 'rtl'
                  ? 'ltr'
                  : 'rtl',
            ),
          ),
        );
      case MangaControlItem.quickSettings:
        // 快捷设置（方向 / 单双页 / 缩放 / 底色 / 亮度）；底部有「全部设置」。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_quick_settings_button'),
          icon: Icons.tune_rounded,
          label: t.manga_reader_quick_settings,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_showQuickSettings()),
        );
      case MangaControlItem.readAloud:
        final bool reading = _readAloud.active;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_read_aloud_button'),
          icon: reading
              ? FushiIcons.filled(FushiIcons.voice)
              : FushiIcons.voice,
          label: reading ? t.manga_read_aloud_stop : t.manga_read_aloud_start,
          slot: slot,
          priority: priority,
          active: reading,
          onPressed: () => unawaited(_readAloud.toggle()),
        );
      case MangaControlItem.textStrip:
        if (_sourceReviewActive) return null;
        final bool stripOn = _readerPreferences.bubbleTextStrip;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_text_strip_button'),
          icon: stripOn
              ? FushiIcons.filled(FushiIcons.subtitles)
              : FushiIcons.subtitles,
          label: t.manga_reader_bubble_text_strip,
          slot: slot,
          priority: priority,
          active: stripOn,
          onPressed: () => unawaited(_toggleTextStrip()),
        );
      case MangaControlItem.ocrBoxes:
        // Apple 没有 FAB：识别框开关是一颗普通开关按钮（开 = 强调色字形，
        // [FushiFloatingToolbar] 的 Apple 选中态）。Material 下它是 FAB。
        if (!isGlassDesign(context)) return null;
        return _ocrBoxesToggleAction(slot: slot);
      case MangaControlItem.ocrCancel:
        // 整卷 OCR 运行时给一个取消入口（真停任务；本页不会再自动排回去）。
        if (!_wholeVolumeOcrRunning) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_ocr_cancel_button'),
          icon: Icons.stop_circle_outlined,
          label: t.dialog_cancel,
          slot: slot,
          priority: priority,
          onPressed: _cancelWholeVolumeOcr,
        );
      case MangaControlItem.fullscreen:
        if (!desktopWindowFullscreenSupported) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_fullscreen_button'),
          icon: _isWindowFullscreen
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          label: t.shortcut_action_global_toggle_fullscreen,
          slot: slot,
          priority: priority,
          // The method itself serializes native transitions. Keeping the
          // button enabled avoids rebuilding it as permanently disabled
          // when the final state update occurs before the transition's
          // finally block clears its guard.
          onPressed: () => unawaited(_toggleMangaFullscreen()),
        );
      case MangaControlItem.bookmarks:
        // 书签：要有持久书行（在线源预览没有书身份）。当前屏已有书签 = 实心 +
        // 选中底。
        if (_bookmarkBookUid == null) return null;
        final bool marked = _bookmarkOnScreen() != null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_bookmarks_button'),
          icon: marked ? FushiIcons.bookmark : FushiIcons.bookmarkAdd,
          label: t.manga_reader_bookmarks,
          slot: slot,
          priority: priority,
          active: marked,
          onPressed: () => unawaited(_showBookmarks()),
        );
      case MangaControlItem.settings:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_settings_button'),
          icon: Icons.settings_outlined,
          label: t.manga_reader_settings,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_showReaderSettings()),
        );
      case MangaControlItem.ocrVolume:
        // 默认进入即整卷识别；只有触发方式设成「手动」时才给这个入口。
        if (!_showManualVolumeOcrAction) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_ocr_volume_button'),
          icon: Icons.document_scanner_outlined,
          label: t.manga_reader_ocr_volume,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_maybeStartVolumeOcr(userInitiated: true)),
        );
      case MangaControlItem.backToStart:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_start_button'),
          icon: _mode.isContinuous || _mode == MangaReadingMode.pagedVertical
              ? Icons.vertical_align_top
              : (_spreadDirection == 'rtl'
                    ? Icons.last_page
                    : Icons.first_page),
          label: t.manga_reader_back_to_start,
          slot: slot,
          priority: priority,
          onPressed: () {
            _recordMangaJumpDeparture(
              source: JumpSource.restart,
              targetPage: 0,
            );
            unawaited(_jumpToPage(1));
          },
        );
      case MangaControlItem.ocrRerun:
        if (!_showRerunVolumeOcrAction) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_ocr_rerun_button'),
          icon: Icons.document_scanner_outlined,
          label: t.manga_reader_ocr_rerun,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_rerunVolumeOcr()),
        );
      case MangaControlItem.hideChrome:
        // BUG-1888：隐藏界面。与快捷键（默认 M / 手柄 Y）同一个执行体。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_chrome_hide_button'),
          icon: Icons.visibility_off_outlined,
          label: t.manga_interface_hide,
          slot: slot,
          priority: priority,
          onPressed: _toggleMangaChrome,
        );
      case MangaControlItem.statistics:
        // 回看态（卡片来源隔离会话）不建时钟，没有可看的会话统计。
        if (_sourceReviewActive) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_statistics_button'),
          icon: FushiIcons.statistics,
          label: t.reading_statistics,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(_openMangaStatistics()),
        );
      case MangaControlItem.studyTimer:
        if (_sourceReviewActive) return null;
        // 图标 / 文案按手动暂停旗换，文案是「按下去会怎样」（同小说计时键）。
        final bool paused = _studyClockGate.manualPause;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_study_timer_button'),
          icon: paused ? FushiIcons.timerOff : FushiIcons.timer,
          label: paused
              ? t.reader_stats_clock_resume
              : t.reader_stats_clock_pause,
          slot: slot,
          priority: priority,
          onPressed: _toggleStudyClockManualPause,
        );
    }
  }

  // ── 学习计时 / 统计侧栏（对齐小说阅读器 chrome.part 的同名入口）──────────────

  /// 手动暂停 / 继续学习计时：旗归 [_studyClockGate]（统一判据，切后台期间点「继续」
  /// 只清旗、回前台再起表）。setState 让控制条计时键换图标；统计侧栏按秒采样
  /// `sessionTotals().active` 自己跟上。
  ///
  /// 先翻 [_studyClockStartGate]（同时结束「等首次翻页」：用户已亲手决定，之后翻页
  /// 不再替他起表），再把结论推进 [_studyClockGate]。
  void _toggleStudyClockManualPause() {
    setState(
      () => _studyClockGate.setManualPause(
        _studyClockStartGate.toggleManualPause(),
      ),
    );
  }

  /// 会话累计读口：账只在 [StudyClock] 一本（v92），时钟未建时零值 + 未计时。
  StudySessionTotals _mangaSessionTotals() =>
      _studyClock?.sessionTotals() ?? (durationMs: 0, chars: 0, active: false);

  /// 统计侧栏位置读口（见 [mangaStatsPosition]）。
  ReaderPositionSnapshot _mangaStatsPositionSnapshot() {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    return mangaStatsPosition(
      currentPage: _currentPage,
      pageCount: _payload?.images.length ?? 0,
      chapterIndex: entry == null ? -1 : _shelfChapterIndex,
      chapterCount: entry?.chapters.length ?? 0,
    );
  }

  /// 本书今日 / 累计：只经统一事实面 `loadStatFacts`（统计域 v92 读取纪律），身份
  /// 与时钟的 `mediaKey` 同为 `widget.bookKey`。
  Future<ReaderBookStatTotals> _loadMangaBookStatTotals() async {
    final StatFacts facts = await loadStatFacts(
      appModel.database,
      activityLimit: 0,
      includeCounters: true,
      scope: StatFactsScope.media(
        mediaKind: kActivityMediaBook,
        mediaKey: widget.bookKey,
        title: _bookRow?.title,
      ),
    );
    return summarizeReaderBookStats(
      facts.dailyBooks,
      counters: facts.counters.lookupCounters,
      bookKey: widget.bookKey,
      title: _bookRow?.title,
      now: DateTime.now(),
    );
  }

  /// 控制条「统计」：右侧侧栏（窄屏底部升起）——实时秒表 + 暂停键 / 本次页数与页时 /
  /// 本章页与章序 / 今日 / 本书累计 / 预计读完 / 打开完整记录。
  ///
  /// 侧栏不遮正文（小说同款），路由构造时就声明豁免学习计时，开着照常计时；其余
  /// 侧板 / 对话框仍由 [StudyCoverTracker] 判成「被盖住」停表。
  Future<void> _openMangaStatistics() async {
    if (!mounted || _sourceReviewActive) return;
    final ValueNotifier<bool> transparent = ValueNotifier<bool>(true);
    bool openFullRecords = false;
    try {
      await showReaderSideSheet<void>(
        context: context,
        side: ReaderSideSheetSide.right,
        bottomSheetWhenCompact: true,
        studyClockTransparentWhen: transparent,
        builder: (BuildContext sheetContext) => ReaderStatisticsSheet(
          media: ReaderStatsMedia.manga,
          bookTitle: _shelfEntry?.series.title ?? _bookRow?.title ?? '',
          sessionTotals: _mangaSessionTotals,
          sessionPages: () => _studyClock?.sessionPages ?? 0,
          loadBookTotals: _loadMangaBookStatTotals,
          progress: _mangaStatsPositionSnapshot,
          onTogglePause: _toggleStudyClockManualPause,
          onOpenFullRecords: () {
            openFullRecords = true;
            Navigator.of(sheetContext).maybePop();
          },
        ),
      );
    } finally {
      // 路由出栈时观察器已同步退订（didPop 先于这里的 await 恢复）。
      transparent.dispose();
    }
    if (openFullRecords && mounted) await _openStatisticsCenter();
  }

  /// 统计侧栏「打开完整记录」→ 统计中心（阅读 tab）。全页路由压住正文，由
  /// [StudyCoverTracker] 自动停表，回来续表。
  Future<void> _openStatisticsCenter() async {
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            const StatisticsCenterPage(initialTab: StatsCenterTab.reading),
      ),
    );
  }

  /// 打开工具栏布局编辑器（阅读设置面板里的入口）。写偏好后本页 setState，
  /// chrome 下一帧按新布局排，编辑器开着也能看到实时变化。
  Future<void> _showControlLayoutEditor() async {
    if (!mounted) return;
    await showMangaControlLayoutEditorSheet(
      context: context,
      read: (bool compact) => appModel.mangaControlLayoutFor(compact: compact),
      write: (bool compact, MangaControlLayout layout) async {
        await appModel.setMangaControlLayoutFor(
          compact: compact,
          layout: layout,
        );
        if (mounted) setState(() {});
      },
    );
  }

  // ── 书签（按页；复用 Bookmarks 表，见 manga_reader_bookmarks.dart）──────────

  /// 重读本书书签（顶栏书签键的实心 / 空心据此判定）。
  Future<void> _reloadBookmarks() async {
    final String? bookUid = _bookmarkBookUid;
    if (bookUid == null) return;
    try {
      final List<Bookmark> items = await BookmarkRepository(
        appModel.database,
      ).getBookmarks(bookUid);
      if (!mounted) return;
      setState(() => _bookmarks = items);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.loadBookmarks',
        error,
        stack,
      );
    }
  }

  /// 当前屏上的书签（同章、页码落在可见页范围；双页两页都算）。
  Bookmark? _bookmarkOnScreen([List<Bookmark>? bookmarks]) {
    if (_payload == null) return null;
    final (int start, int end) = _visiblePageRange();
    return mangaBookmarkOnScreen(
      bookmarks ?? _bookmarks,
      chapterKey: _shelfChapterKey,
      startPage: start,
      endPage: end,
    );
  }

  /// 书签所在章的章名（在线条目按章键查；查不到 / 本地卷 null）。
  String? _bookmarkChapterName(String? chapterKey) {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    if (entry == null || chapterKey == null) return null;
    final int index = entry.indexOfChapterKey(chapterKey);
    if (index < 0) return null;
    return mangaChapterDisplayName(entry.chapters[index]);
  }

  /// 当前屏没有书签就加一条（当前页 = 双页时 spread 第一页），有就移除。
  Future<void> _toggleBookmarkHere(Bookmark? existing) async {
    final String? bookUid = _bookmarkBookUid;
    if (bookUid == null || _payload == null) return;
    final BookmarkRepository repo = BookmarkRepository(appModel.database);
    try {
      if (existing != null) {
        final int? id = existing.id;
        if (id != null) await repo.removeBookmarkById(id);
        FushiToast.show(msg: t.reader_bookmark_removed);
      } else {
        final String? chapterKey = _shelfChapterKey;
        final int page = _currentPage;
        await repo.addBookmark(
          bookUid,
          Bookmark(
            sectionIndex: page,
            normCharOffset: 0,
            label: mangaBookmarkStoredLabel(
              page: page,
              chapterName: _bookmarkChapterName(chapterKey),
            ),
            createdAt: DateTime.now(),
            bookUid: bookUid,
            bookTitle: _shelfEntry?.series.title ?? _bookRow?.title,
            chapterKey: chapterKey,
          ),
        );
        FushiToast.show(
          msg: t.reader_bookmark_added,
          severity: ToastSeverity.success,
        );
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.toggleBookmark',
        error,
        stack,
      );
    }
    await _reloadBookmarks();
  }

  /// 书签面板：只列本书的书签（在线条目其它章的也列出）。
  Future<void> _showBookmarks() async {
    final String? bookUid = _bookmarkBookUid;
    if (bookUid == null || !mounted) return;
    final BookmarkRepository repo = BookmarkRepository(appModel.database);
    await showMangaBookmarkSheet(
      context: context,
      load: () async {
        await _reloadBookmarks();
        return _bookmarks;
      },
      onScreen: _bookmarkOnScreen,
      toggleCurrent: _toggleBookmarkHere,
      onDelete: (Bookmark bookmark) async {
        final int? id = bookmark.id;
        if (id == null) return;
        try {
          await repo.removeBookmarkById(id);
        } on Object catch (error, stack) {
          ErrorLogService.instance.log(
            'MangaFushiPage.removeBookmark',
            error,
            stack,
          );
        }
      },
      onSelect: (Bookmark bookmark) => unawaited(_jumpToBookmark(bookmark)),
      titleOf: (Bookmark bookmark) => mangaBookmarkTitle(
        bookmark,
        chapterName: _bookmarkChapterName(bookmark.chapterKey),
      ),
      // 缩略图只给当前章的书签：其它章的页图不在当前 payload 里。
      thumbnailOf: (Bookmark bookmark) =>
          bookmark.chapterKey == _shelfChapterKey
          ? _pageThumbnail(bookmark.sectionIndex)
          : null,
    );
  }

  /// 跳到书签：同章（或本地卷）跳页；在线其它章先存当前章进度再换章落页（
  /// [_switchToChapter] 内部先 `_saveCurrentChapterState`）；章已不在列表里给
  /// 提示、不跳。
  Future<void> _jumpToBookmark(Bookmark bookmark) =>
      guardMangaChapterNavigation(
        'bookmarkJump',
        () => _jumpToBookmarkUnguarded(bookmark),
        mounted: () => mounted,
      );

  Future<void> _jumpToBookmarkUnguarded(Bookmark bookmark) async {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final MangaBookmarkJump jump = resolveMangaBookmarkJump(
      bookmark,
      currentChapterKey: _shelfChapterKey,
      chapterKeys: entry?.chapters
          .map((OnlineMangaChapter chapter) => chapter.key)
          .toList(growable: false),
    );
    switch (jump.kind) {
      case MangaBookmarkJumpKind.currentChapter:
        await _jumpToPage(jump.page + 1);
      case MangaBookmarkJumpKind.otherChapter:
        await _switchToChapter(jump.chapterIndex!, initialPage: jump.page);
      case MangaBookmarkJumpKind.chapterMissing:
        FushiToast.show(
          msg: t.manga_reader_bookmark_chapter_missing,
          severity: ToastSeverity.warning,
        );
    }
  }

  /// 全局悬浮球（docs/specs/2026-09-28-floating-ball.md）的漫画场景按钮：上 / 下
  /// 一页、识别框开关、整卷 OCR（手动 / 重跑，与顶栏同条件）、章节目录（仅书架在线
  /// 条目）。翻页走与键盘 / 手柄同一个 [_executeReaderInputAction]；其余与顶栏
  /// 同名按钮同一执行体。正文没就绪时不给按钮（与顶栏动作组同一判据）。
  ///
  /// 键是 [kMangaFloatingBallButtons] 里的 id；显示哪几颗由 设置 → 悬浮球 → 漫画
  /// 决定。应用内悬浮球关闭时宿主不渲染，这里无条件挂载也无副作用。
  /// 悬浮球「AI」取的当前页面上下文（漫画页）。
  Map<String, Object?> _mangaAiContext() {
    final int total = _spreads.length;
    return <String, Object?>{
      'itemKind': 'manga',
      'itemId': _bookUid ?? _bookmarkBookUid ?? widget.bookKey,
      'itemTitle': _bookRow?.title,
      'position': total > 0
          ? 'page ${_currentPage + 1} · spread ${_currentSpread + 1}/$total'
          : 'page ${_currentPage + 1}',
    };
  }

  Widget _buildMangaFloatingBallScene() {
    if (!_chromeActionsEnabled) {
      return FloatingBallScene(
        scope: FloatingBallScope.manga,
        aiContext: _mangaAiContext,
        actions: const <String, ReaderHeaderAction>{},
      );
    }
    // 图标跟文字走（上一页 ‹ / 下一页 ›），不按右→左翻页镜像：球是一列竖排的
    // 「图标 + 文字」，与页面左右没有空间对应，镜像后成了「上一页 ›」，用户
    // 当成画反了（BUG-3365 截图）。
    return FloatingBallScene(
      scope: FloatingBallScope.manga,
      aiContext: _mangaAiContext,
      actions: <String, ReaderHeaderAction>{
        'previous': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_previous'),
          icon: Icons.chevron_left,
          label: t.shortcut_action_manga_page_backward,
          onPressed: () => _executeReaderInputAction(
            MangaReaderInputAction.previous,
            source: _MangaReaderInputSource.floatingBall,
          ),
        ),
        'next': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_next'),
          icon: Icons.chevron_right,
          label: t.shortcut_action_manga_page_forward,
          onPressed: () => _executeReaderInputAction(
            MangaReaderInputAction.next,
            source: _MangaReaderInputSource.floatingBall,
          ),
        ),
        'ocr_boxes': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_ocr_boxes'),
          icon: _showOcrBoxes
              ? Icons.highlight_alt
              : Icons.highlight_alt_outlined,
          label: t.manga_ocr_boxes_toggle,
          onPressed: () => unawaited(_toggleOcrBoxes()),
        ),
        if (_showManualVolumeOcrAction)
          'ocr_volume': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_volume'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_volume,
            onPressed: () =>
                unawaited(_maybeStartVolumeOcr(userInitiated: true)),
          ),
        if (_showRerunVolumeOcrAction)
          'ocr_rerun': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_rerun'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_rerun,
            onPressed: () => unawaited(_rerunVolumeOcr()),
          ),
        if (_shelfEntry != null)
          'chapters': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_chapters'),
            icon: Icons.list_alt_outlined,
            label: t.manga_series_chapters_action,
            onPressed: _switchingChapter
                ? null
                : () => unawaited(_showChapterPicker()),
          ),
      },
    );
  }

  IconData get _spreadPreferenceIcon {
    switch (_spreadPreference) {
      case MangaSpreadPreference.auto:
        return Icons.auto_awesome_motion_outlined;
      case MangaSpreadPreference.single:
        return Icons.crop_portrait_outlined;
      case MangaSpreadPreference.double:
        return Icons.menu_book_outlined;
    }
  }

  String get _spreadPreferenceLabel {
    switch (_spreadPreference) {
      case MangaSpreadPreference.auto:
        return t.spread_auto;
      case MangaSpreadPreference.single:
        return t.spread_off;
      case MangaSpreadPreference.double:
        return t.spread_on;
    }
  }

  /// 自动 → 单页 → 双页 → 自动。三态用一颗按钮循环，比弹菜单少一次点击，
  /// 且能折进溢出菜单（菜单里没法再套菜单）。
  Future<void> _cycleSpreadPreference() {
    final MangaSpreadPreference next = switch (_spreadPreference) {
      MangaSpreadPreference.auto => MangaSpreadPreference.single,
      MangaSpreadPreference.single => MangaSpreadPreference.double,
      MangaSpreadPreference.double => MangaSpreadPreference.auto,
    };
    return _setSpreadPreference(next);
  }

  Widget _buildBody() {
    if (_loadFailed) {
      return Center(
        child: Text(
          t.book_file_not_found,
          style: const TextStyle(color: Colors.white70),
        ),
      );
    }
    if (_chapterNotDownloaded) return _buildChapterNotDownloaded();
    if (_bookRow == null || _imagesDir == null || _payload == null) {
      return const FushiLoadingView();
    }
    // 平台无关的「内容已加载」标记：非 Linux 是原生 WebView，Linux 是无后端占位
    // （`manga_webview` key 仅存在于前者，随宿主平台变化）。加载成功的普适可观察
    // 契约挂这里，widget 测试三端（含 Linux CI）一致命中，不再依赖平台门控的
    // WebView key。
    return KeyedSubtree(
      key: const ValueKey<String>('manga_content_ready'),
      child: KeyedSubtree(key: _webViewHostKey, child: _buildWebView()),
    );
  }

  /// barrier 全局坐标 → WebView 局部（CSS）坐标；WebView 不在树上 / 未布局时返回
  /// null（调用方退回默认「点空白关栈」）。逻辑像素与 CSS 像素同尺度，不乘 DPR，
  /// 与阅读器 `onDismissBarrierTap` 同口径。
  Offset? _webViewLocalFromGlobal(Offset globalPos) {
    final RenderObject? obj = _webViewHostKey.currentContext
        ?.findRenderObject();
    if (obj is! RenderBox || !obj.attached || !obj.hasSize) return null;
    return obj.globalToLocal(globalPos);
  }

  /// BUG-2553：弹窗开着时点 barrier 不再一律清栈，而是把点击转发到覆盖层选字：
  ///   • 命中新字（'hit'）→ JS fire onTextSelected → [processMangaSelection] 里
  ///     `prunePopupStack(0)` 复用热槽无缝换词，与阅读器/fushi.moe 同交互；
  ///   • 再点同一个字（'same'，JS 已按开关语义清掉选区）或点空白（'miss'）→ 关栈。
  /// WebView 不可用时退回默认清栈（不应发生：barrier 在屏说明 WebView 也在树上）。
  @override
  void onDismissBarrierTap(Offset globalPos) {
    final Offset? local = _webViewLocalFromGlobal(globalPos);
    final InAppWebViewController? controller = _controller;
    if (local == null || controller == null) {
      clearDictionaryResult();
      return;
    }
    unawaited(_forwardBarrierTap(controller, local));
  }

  Future<void> _forwardBarrierTap(
    InAppWebViewController controller,
    Offset local,
  ) async {
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source:
            'window.__mangaBarrierTapAt ? '
            'window.__mangaBarrierTapAt(${local.dx}, ${local.dy}) : "miss"',
      );
    } catch (e, stack) {
      // 半销毁 WebView 上 evaluateJavascript 会抛（BUG-005 同根因）：按旧语义关栈。
      ErrorLogService.instance.log('MangaFushiPage.barrierTap', e, stack);
    }
    if (!mounted) return;
    if (MangaFushiPage.barrierTapClosesPopup(raw)) clearDictionaryResult();
  }

  /// 桌面 Shift 悬停连查：弹窗一开 barrier 就挡住了 WebView DOM 自己的 mousemove
  /// 监听，这里是唯一还能接 hover 的入口。8px 平方阈值与阅读器一致，避免每像素抖动
  /// 都 eval 一次。悬停路径命中同一个字由 JS 短路（不重复 fire）。
  @override
  void onDismissBarrierHover(PointerHoverEvent event) {
    if (!_readerPreferences.lookupOnHover &&
        !ReaderFushiSource.instance.hoverLookupModifier.isPressed()) {
      _barrierHoverLastDx = -1;
      _barrierHoverLastDy = -1;
      return;
    }
    final double dx = event.position.dx - _barrierHoverLastDx;
    final double dy = event.position.dy - _barrierHoverLastDy;
    if (_barrierHoverLastDx >= 0 && dx * dx + dy * dy < 16) return;
    _barrierHoverLastDx = event.position.dx;
    _barrierHoverLastDy = event.position.dy;
    final Offset? local = _webViewLocalFromGlobal(event.position);
    final InAppWebViewController? controller = _controller;
    if (local == null || controller == null) return;
    unawaited(
      controller
          .evaluateJavascript(
            source:
                'window.__mangaBarrierHoverAt && '
                'window.__mangaBarrierHoverAt(${local.dx}, ${local.dy});',
          )
          .catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.barrierHover',
              e,
              stack,
            );
            return null;
          }),
    );
  }

  /// 「本章未下载」态：未下载的章在线直读失败时的退路（入队 / 换章）。
  ///
  /// 两个出口：把本章交给下载队列（下完自动装载）、换到别的章。返回键由外层
  /// 无条件提供，这里不再画第二个。
  Widget _buildChapterNotDownloaded() {
    final OnlineMangaLibraryEntry? entry = _shelfEntry;
    final String chapterName =
        entry != null &&
            _shelfChapterIndex >= 0 &&
            _shelfChapterIndex < entry.chapters.length
        ? entry.chapters[_shelfChapterIndex].name
        : '';
    // 本态恒画在黑底阅读区上：Apple 浅色 app 的主按钮是黑色强调色，压在黑底上
    // 直接隐形，整块换成恒深色档主题（MD3 / 深色 app 原样，结构不变）。
    return FushiAppleDarkTier(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const FushiIcon(
                Icons.cloud_download_outlined,
                size: 48,
                color: Colors.white70,
              ),
              const SizedBox(height: 12),
              Text(
                t.manga_chapter_not_downloaded,
                key: const ValueKey<String>('manga_chapter_not_downloaded'),
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              if (chapterName.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  chapterName,
                  style: const TextStyle(color: Colors.white54),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  // 按运行时的下载合规门（Kavita 在 iOS 只直读不下载）。
                  if (_shelfEntry == null ||
                      onlineMangaChapterDownloadsAvailable(
                        _shelfEntry!.runtime,
                      ))
                    FushiFilledButton.icon(
                      key: const ValueKey<String>(
                        'manga_reader_enqueue_download',
                      ),
                      onPressed: () =>
                          unawaited(_enqueueCurrentChapterDownload()),
                      icon: const FushiIcon(Icons.download),
                      label: Text(t.manga_chapter_download_action),
                    ),
                  FushiOutlinedButton.icon(
                    key: const ValueKey<String>('manga_reader_pick_chapter'),
                    onPressed: _switchingChapter
                        ? null
                        : () => unawaited(_showChapterPicker()),
                    icon: const FushiIcon(Icons.list_alt_outlined),
                    label: Text(t.manga_series_chapters_action),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 构造原生 WebView（widget 测试宿主的加载早退路径永不触达这里）。
  Widget _buildWebView() {
    // 重建 key 挂在 WebView **之上**：`manga_webview` 这个 ValueKey 是集成测试
    // finder 的锚点，不能随代次变化。
    return KeyedSubtree(
      key: _webViewDeathGuard.rebuildKey,
      child: _buildWebViewSurface(),
    );
  }

  Widget _buildWebViewSurface() {
    return InAppWebView(
      key: const ValueKey<String>('manga_webview'),
      // 反馈 P2jQzOBBag（iOS 分页模式双击缩放几乎总是先弹控制层）：漫画的全部手势
      // 都在页内 JS 里判（manga_overlay_html.dart 的双击窗口按 DOM pointer 事件的
      // 时间算），Flutter 侧不挂任何会与它竞争的识别器。iOS 引擎默认的 eager 策略
      // 却给平台视图装一个 delaysTouchesBegan/Ended 的延迟识别器，WKWebView 派发
      // DOM 触摸事件的识别器必须等它失败——也就是等 Flutter 手势竞技场裁决、
      // acceptGesture 经平台通道回到原生——才收得到这次触摸。第二击的 pointerdown
      // 因此晚到（竞技场到松手才裁决时与 pointerup 一起到），挂起的空白单击先发出，
      // 悬浮栏被切出来。这里让触摸直接进 WebView：上游这个选项的实现按旧类名找
      // 识别器、早已是空操作，pub-cache 覆盖补丁把它映射到 doNotBlockGesture（见
      // ci/patches/hosted/flutter_inappwebview_ios-1.1.2/PATCHES.md）；盖在 WebView
      // 上的 Flutter 层（查词 barrier、悬浮栏、对话框）仍由引擎的同步命中测试拦住。
      // 只作用于 iOS。
      preventGestureDelay: kMangaWebViewPreventGestureDelay,
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        WebViewMenuDismissBridge.userScript,
      ]),
      initialSettings: InAppWebViewSettings(
        verticalScrollBarEnabled: false,
        horizontalScrollBarEnabled: false,
        scrollbarFadingEnabled: false,
        databaseEnabled: false,
        domStorageEnabled: false,
        useShouldInterceptRequest: true,
        resourceCustomSchemes: const <String>[
          MangaFushiPage.kMangaResourceScheme,
        ],
        transparentBackground: true,
        // BUG-3356 同款：WKWebView 的 `allowsBackForwardNavigationGestures` 在
        // inappwebview 里默认 true，屏幕边缘横滑是 WebView 自己的历史前进 / 后退。
        // spread 模式每越出窗口就重新 `loadData` 一份窗口文档，历史里堆着旧窗口，
        // 侧滑会把画面退回旧 spread 窗口（宿主的 `_currentSpread` 却没动）。翻页 / 跨章
        // 完全由宿主拥有，WebView 历史不对应任何阅读动作，关掉。只作用于 iOS / macOS。
        allowsBackForwardNavigationGestures: false,
      ),
      onWebViewCreated: (InAppWebViewController controller) {
        // 新建的 WebView 里还没有任何文档。
        _loadedDocument.invalidate();
        _controller = controller;
        notifyPopupBodyWebViewChanged();
        // ERRATA H2/C1：唯一的 onTextSelected 注册点。
        _registerSelectionHandlers(controller);
        // 空白 tap 本身是 no-op；但指针已让原生 WebView 夺走 OS 焦点，焦点回收
        // 必须做，否则此后方向键翻页全部失效。
        controller.addJavaScriptHandler(
          handlerName: 'onTapEmpty',
          callback: (List<dynamic> _) {
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            _toggleFloatingChrome();
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaBubbleZoom',
          callback: _onMangaBubbleZoom,
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaBubbleFocus',
          callback: _onMangaBubbleFocus,
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaReaderHide',
          callback: (List<dynamic> args) {
            if (!mounted ||
                _readerSettingsOpen ||
                args.isEmpty ||
                args.first is! bool) {
              return;
            }
            _onReaderScrollHide(args.first as bool);
          },
        );
        // 裁白边要读像素；跨域无 CORS 的页图读不了，JS 侧保持原尺寸显示（安全
        // 降级），这里只负责留痕，否则「开了裁边却没裁」无从排查。每本书记一次。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaImageTransformUnavailable',
          callback: (List<dynamic> args) {
            if (_imageTransformFailureLogged) return;
            _imageTransformFailureLogged = true;
            ErrorLogService.instance.log(
              'MangaFushiPage.imageTransformUnavailable',
              StateError(
                'crop borders unavailable: '
                '${args.isEmpty ? 'unknown' : args.first}',
              ),
              StackTrace.current,
            );
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaOcrHitDebug',
          callback: (List<dynamic> args) {
            if (!kDebugMode || args.isEmpty || args[0] is! String) return;
            try {
              final Map<String, dynamic> data =
                  jsonDecode(args[0] as String) as Map<String, dynamic>;
              if (!mounted) return;
              setState(() {
                _debugOcrHitOrientation = data['orientation']?.toString() ?? '';
                _debugOcrHitCharacter = data['text']?.toString() ?? '';
              });
            } catch (_) {
              // Debug-only evidence must never affect lookup.
            }
          },
        );
        // 翻页：JS 手势机报方向（'next'/'prev'，页序语义），Dart 推进 spread。
        // 卷页跟手（JS 手势转发手指位置，manga_fushi/page_curl.part.dart）。
        controller.addJavaScriptHandler(
          handlerName: 'onPageCurlDrag',
          callback: (List<dynamic> args) => _onMangaPageCurlDrag(args),
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaTurn',
          callback: (List<dynamic> args) {
            if (args.isEmpty) return null;
            // 手势/滚轮翻页经原生 WebView 触发，指针已夺焦：翻完把键盘收回，
            // 否则「滑一下之后方向键就不灵了」（与阅读器 BUG-136 同源）。
            _focusOwnership.reclaim(FocusReclaimCause.gesture);
            // 返回 Future：桥在它完成后才答复 JS 的 callHandler Promise。横滑跟手
            // 松手后靠这个答复判断「Dart 换没换页」，没换才回弹（BUG-3219）。
            // 还要等进行中的那一轮 drain：连滑时本次 enqueue 会立即返回，步数要等
            // 那一轮才消费（见 [MangaTurnQueue.whenIdle]）。
            return _onMangaTurn(
              args[0] as String,
            ).then((void _) => _turnQueue.whenIdle);
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaNavigationKey',
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return;
            _handleNativeNavigationKey(
              args[0] as String,
              repeat: args.length > 1 && args[1] == true,
            );
          },
        );
        // 平移桥（第二座，允许连发）。回调与翻页桥同一个——token 一律走
        // InputBinding.deserialize + 注册表解析，动作由绑定决定而不是由桥决定。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaPanKey',
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return;
            _handleNativeNavigationKey(args[0] as String);
          },
        );
        // 命令键桥（第四座，键表按当前绑定生成）。回调同样汇进
        // [_handleNativeNavigationKey]，动作由绑定决定。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaCommandKey',
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return;
            _handleNativeNavigationKey(args[0] as String);
          },
        );
        // 鼠标桥（第三座，只在指针归 WebView 的平台安装）。回调同样汇进
        // [_handleNativeNavigationKey]——它按 token 先试 MouseBinding 再试
        // InputBinding，动作由绑定决定而不是由桥决定。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaMouseButton',
          // 回传布尔值：页内鼠标桥的按住连发据此决定继续还是停（false = 不连发）。
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return false;
            return _handleNativeNavigationKey(
              args[0] as String,
              repeat: args.length > 1 && args[1] == true,
            );
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'onMangaContextMenu',
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return;
            // BUG-2111：页内 JS 那一路仍然硬判 `e.button === 2`，因为漫画的右键还兼着
            // 「缩放态下按住拖拽平移」（rightDrag），换键会牵连那半边。所以归属判据补在
            // 这里：右键若已经被别的漫画动作占用，菜单让位——否则一次右键既翻页又弹菜单，
            // 正是本 bug 在漫画页的形态。判据与 Flutter 那二十余处入口是同一个函数。
            if (!contextMenuButtonNumberMatches(
              registry: appModel.shortcutRegistry,
              button: 2,
              surface: ShortcutSurface.manga,
            )) {
              return;
            }
            unawaited(_showReaderContextMenu(args[0] as String));
          },
        );
        // 非左键、非右键按下（中键 / 侧键）带落点回传：「跳到点击句」只有页内 JS
        // 拿得到点在哪句上，所以它恒走这条路，各平台都装（与小说阅读器的
        // `onPointerSeek` 同构）；是不是这个动作由 [_onMangaPointerSeek] 按绑定判。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaPointerSeek',
          callback: (List<dynamic> args) {
            if (args.length < 2 || args[1] is! String) return;
            final int button = (args[0] as num?)?.toInt() ?? -1;
            if (button < 0) return;
            _onMangaPointerSeek(button, args[1] as String);
          },
        );
        _menuDismiss.attach(controller);
        // 触屏长按页图：与右键菜单同一条 JS 桥，但只在触摸主触点上触发（鼠标
        // 仍走上面的右键菜单）。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaPageLongPress',
          callback: (List<dynamic> args) {
            if (args.isEmpty || args[0] is! String) return;
            unawaited(_onMangaPageLongPress(args[0] as String));
          },
        );
        controller.addJavaScriptHandler(
          // 只同步会话状态，不写默认缩放偏好（BUG-2782）。
          handlerName: 'onMangaZoomChanged',
          callback: (List<dynamic> args) {
            if (args.isEmpty) return;
            final int? value = switch (args[0]) {
              final num number => number.round(),
              final String text => int.tryParse(text),
              _ => null,
            };
            if (value == null) return;
            final int normalized = value.clamp(
              kMangaZoomMinPercent,
              kMangaZoomMaxPercent,
            );
            if (_zoomPercent == normalized) return;
            // 捏合 / Ctrl+滚轮每一步都回报一次：倍率只是下次重建窗口文档的初值和
            // 右键菜单（打开时现读）的文案，release 下没有任何 build 消费者，直接
            // 赋值即可，不为每一步重建整个阅读页。只有 debug 命中胶囊显示倍率。
            _zoomPercent = normalized;
            if (kDebugMode && mounted) setState(() {});
          },
        );
        // 页内指针 / 滚轮输入（捏合缩放、拖动平移、双击缩放…，JS 侧已节流）：只喂
        // 学习计时空闲门，见 [_noteReaderActivity]。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaUserActivity',
          callback: (List<dynamic> _) => _noteReaderActivity(),
        );
        // webtoon 滚动报告：更新 fraction/页码（绝不重载）。
        controller.addJavaScriptHandler(
          handlerName: 'onMangaScroll',
          callback: (List<dynamic> args) {
            if (args.isEmpty) return;
            unawaited(_onMangaScroll(args[0] as String));
          },
        );
        // 窗口文档就绪（BUG-5495）：文档脚本跑完就发，不等页图。onLoadStop 要等
        // load 事件——首屏 ±1 跨页的 eager 页图经 shouldInterceptRequest 逐张取完、
        // 按显示宽度转码完才到；Android 上这一段常常超过 5～10 秒，导航锁一直挂着，
        // 翻页全被挡住。就绪收尾只碰 DOM（键桥、平移、OCR 命中层），不需要页图。
        controller.addJavaScriptHandler(
          handlerName: kMangaDocumentReadyHandler,
          callback: (List<dynamic> _) async {
            await _markWindowReady(controller);
            await _syncAutoScrollPause();
          },
        );
        unawaited(_loadInitialWindow());
      },
      shouldInterceptRequest:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _interceptRequest(request.url),
      onLoadResourceWithCustomScheme:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _loadMangaCustomScheme(request),
      onReceivedError:
          (
            InAppWebViewController controller,
            WebResourceRequest request,
            WebResourceError error,
          ) async {
            if (!(request.isForMainFrame ?? false)) return;
            // Windows WebView2 对未解析虚拟域的主帧导航报错，即使 shouldInterceptRequest
            // 已提供文档。视作加载完成（镜像 reader_fushi 的同款处理）。
            if (Platform.isWindows &&
                request.url.host == MangaFushiPage.kMangaHost) {
              unawaited(_markWindowReady(controller));
            }
          },
      // 就绪信号的兜底路：文档脚本发的 onMangaDocumentReady 没到时（桥没在文档
      // 脚本执行前注入）由 load 事件之后的它收尾；已被认领的这一代它直接跳过。
      onLoadStop: (InAppWebViewController controller, WebUri? url) async {
        await _markWindowReady(controller);
        await _syncAutoScrollPause();
      },
      // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_webViewDeathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _webViewDeathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
  }

  /// 当前窗口加载完成：记录当前页位置（onLoadStop 与 Windows 的
  /// onReceivedError-as-success 分支共用）。
  Future<void> _markWindowReady(InAppWebViewController controller) async {
    if (!mounted) return;
    Object? rawGeneration;
    try {
      rawGeneration = await controller.evaluateJavascript(
        source: 'window.__mangaDocumentGeneration',
      );
    } catch (_) {
      return;
    }
    // 入口闸门（BUG-1153）：这份文档必须自证就是当前 generation。
    if (!MangaWindowGeneration.isCurrent(
      rawGeneration,
      _windowGate.generation,
    )) {
      return;
    }
    // 但入口比一次远远不够（BUG-1170）：下面三个 await 期间窗口可能被换掉
    // （10s 超时放弃旧窗口 → 新一轮 begin() 递增 generation 并换新锁），迟到的旧
    // 回调会解开**新**窗口的锁，导航锁被错误解除，WebView 还在加载旧内容就被判定
    // 就绪。所以这里取本次加载的凭据，每个 await 之后再复问一次归属。
    //
    // 两路就绪信号（文档脚本的 onMangaDocumentReady、load 事件后的 onLoadStop，
    // BUG-5495）各会进来一次：只有先认领到的那路往下做，另一路在这里停手。
    final MangaWindowLoadTicket? ticket = _windowGate.claimReady(
      MangaWindowGeneration.parse(rawGeneration),
    );
    if (ticket == null) {
      return;
    }
    try {
      await _applyWindowReady(controller, ticket);
    } finally {
      // 中途抛错没收尾：交还认领，让另一路信号还能把这一代文档收尾。
      _windowGate.releaseReadyClaim(ticket);
    }
  }

  /// [_markWindowReady] 认领到 [ticket] 之后的收尾：装键桥 / 鼠标桥、把视口落到
  /// 当前跨页、补 OCR，最后解开导航锁。每个 await 之后复问归属（BUG-1170）。
  Future<void> _applyWindowReady(
    InAppWebViewController controller,
    MangaWindowLoadTicket ticket,
  ) async {
    await controller.evaluateJavascript(
      source: MangaFushiPage.navigationKeyBridgeScript,
    );
    if (!mounted || !_windowGate.owns(ticket)) {
      return;
    }
    await controller.evaluateJavascript(
      source: MangaFushiPage.panKeyBridgeScript,
    );
    if (!mounted || !_windowGate.owns(ticket)) {
      return;
    }
    // 命令键桥：键表按当前绑定实时生成，改键后换窗即生效（与鼠标桥同理）。
    await controller.evaluateJavascript(
      source: MangaFushiPage.commandKeyBridgeScript(
        MangaFushiPage.commandKeyBridgeTokens(appModel.shortcutRegistry),
      ),
    );
    if (!mounted || !_windowGate.owns(ticket)) {
      return;
    }
    // 鼠标桥：只在**指针归 WebView** 的平台装。Windows 上指针先到 Flutter，页面根
    // [Listener]（[_handleMangaPointerDown]）已经接住，再装一份就会双触发。
    // 按钮表按当前绑定实时生成，改绑后换窗即生效。
    if (!hostOwnsWebViewPointerInput) {
      await controller.evaluateJavascript(
        source: MangaFushiPage.mouseBridgeScript(
          MangaFushiPage.mouseBridgeButtons(appModel.shortcutRegistry),
        ),
      );
      if (!mounted || !_windowGate.owns(ticket)) {
        return;
      }
    }
    if (_mode.isContinuous) {
      await controller.evaluateJavascript(
        source:
            'window.__mangaScrollToSpread && '
            'window.__mangaScrollToSpread($_currentSpread, $_currentFraction);',
      );
    } else {
      await controller.evaluateJavascript(
        source:
            'window.__mangaApplyTranslate && '
            'window.__mangaApplyTranslate($_currentSpread);',
      );
    }
    if (!mounted || !_windowGate.owns(ticket)) {
      return;
    }
    // OCR may have completed after loadData captured the payload but before
    // this generation became ready. Reconcile only the current viewport so
    // those results cannot disappear until the next page turn.
    final Object? visiblePages = await controller.evaluateJavascript(
      source: 'window.__mangaVisiblePages && window.__mangaVisiblePages();',
    );
    if (!mounted || !_windowGate.owns(ticket)) return;
    if (_mode.isContinuous && visiblePages is List) {
      _viewportOcrPages = visiblePages
          .whereType<num>()
          .map((num page) => page.toInt())
          .toList();
    }
    for (final int pageIndex in _visibleOverlayPages()) {
      final MokuroImage page = _payload!.images[pageIndex];
      if (page.blocks.isNotEmpty) await _replacePageOcrOverlay(pageIndex, page);
      if (!mounted || !_windowGate.owns(ticket)) return;
    }
    _windowGate.complete(ticket, MangaWindowLoadOutcome.ready);
    if (_einkTurnPendingOnWindowReady) {
      _einkTurnPendingOnWindowReady = false;
      _noteEinkPageTurn();
    }
    _recordProgress();
    // 正文就绪的确定性落焦：整页 autofocus 会抢在 WebView 内容就绪之前，焦点落在
    // 表面层；换窗（翻到下一个加载窗口）同样会重挂平台视图。这里在每个就绪落点
    // 补一次，让首开/换窗后第一次按方向键就作用在漫画上。
    _focusOwnership.reclaim(FocusReclaimCause.contentReady);
  }
}

/// 漫画阅读页对桌面控制通道（`fushi_cli reader ...`）的遥控实现：翻页走
/// [_MangaFushiPageState._executeReaderInputAction]（翻页键 / 悬浮球同一入口，含
/// webtoon 锚点跳页与跨话翻页），跳页走页码跳转的 `_jumpToPage`，切话走章节列表
/// 的 `_switchToChapter`。正文没装好时快照为 null、动作为 no-op。
class _MangaPageSessionRemote implements ReaderSessionRemote {
  _MangaPageSessionRemote(this._state);

  final _MangaFushiPageState _state;

  MokuroPayload? get _payload => _state.mounted ? _state._payload : null;

  @override
  ReaderSessionSnapshot? snapshot() {
    final MokuroPayload? payload = _payload;
    if (payload == null) return null;
    final OnlineMangaLibraryEntry? entry = _state._shelfEntry;
    final bool online = entry != null && _state._shelfChapterIndex >= 0;
    return ReaderSessionSnapshot(
      kind: ReaderSessionKind.manga,
      bookKey: _state.widget.bookKey,
      title: _state._bookRow?.title,
      contentReady: !_state._switchingChapter,
      pageIndex: _state._currentPage,
      pageCount: payload.images.length,
      chapterIndex: online ? _state._shelfChapterIndex : null,
      chapterCount: online ? entry.chapters.length : null,
    );
  }

  @override
  Future<void> turnPage({required bool forward}) async {
    if (_payload == null) return;
    _state._executeReaderInputAction(
      forward ? MangaReaderInputAction.next : MangaReaderInputAction.previous,
      source: _MangaReaderInputSource.remote,
    );
  }

  @override
  Future<bool> goToPage(int pageIndex) async {
    final MokuroPayload? payload = _payload;
    if (payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return false;
    }
    _state._recordMangaJumpDeparture(
      source: JumpSource.remote,
      targetPage: pageIndex,
    );
    await _state._jumpToPage(pageIndex + 1);
    return true;
  }

  @override
  Future<bool> goToChapter(int chapterIndex, {double progress = 0}) async {
    final OnlineMangaLibraryEntry? entry = _state._shelfEntry;
    if (_payload == null ||
        entry == null ||
        chapterIndex < 0 ||
        chapterIndex >= entry.chapters.length) {
      return false;
    }
    if (chapterIndex != _state._shelfChapterIndex) {
      _state._recordMangaJumpDeparture(source: JumpSource.remote);
    }
    await _state._switchToChapter(chapterIndex);
    return _state.mounted && _state._shelfChapterIndex == chapterIndex;
  }

  @override
  Future<bool> goToBookPercent(double percent) async => false;
}
