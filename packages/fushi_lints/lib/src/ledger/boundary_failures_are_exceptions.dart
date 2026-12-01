import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_boundary_failures_are_exceptions` 的账。规则说明见
/// `lib/src/rules/boundary_failures_are_exceptions.dart`（BUG-5657）。
///
/// 存量是 2026-12-01 纳入时按「从 `on Exception` 错误边界按调用图可达」盘点出来的：每处是
/// 边界 `try` 体里的一次访问 / 抛出 / 强转，它（或它调到的本仓库代码）会以运行期 `Error`
/// 失败、穿过边界。只减不增，逐批清零（BUG-5711）：把下游的运行期失败改抛领域 `Exception`、
/// 真正的编程错误改抛 fushi_failures 的 `InvariantError` / `ContractError`、原生调用的失败状态码
/// 经各原生库的单一映射翻成失败类型、把不可信数据的解码收进类型化解析层（形状不符抛
/// `FormatException`），数字就降。纳入时 457 处 / 105 文件；PR #4738 第二批（偏好类型化读取、
/// 失败分类声明类型、显式抛出定性、fushi_compute 状态码映射）后 app 200 处。
abstract final class BoundaryFailures {
  static const String ruleName = 'fushi_boundary_failures_are_exceptions';

  /// 边界放过去的运行期 `Error`。
  static const String runtimeError = 'runtime-error';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance('fushi/lib/main.dart', runtimeError, 2, 'BUG-5711 存量，逐批清零'),
    Allowance('fushi/lib/popup_main.dart', runtimeError, 1, 'BUG-5711 存量，逐批清零'),
    Allowance(
      'fushi/lib/src/anki/anki_view_model.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/creator/enhancements/local_audio_enhancement.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/floating_ball/app_floating_ball_host.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/lookup/gal_hook_text_overlay_controller.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/lookup/global_lookup_controller.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/lookup/overlay_bridge_handlers.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/acquisition/media_acquisition_backends.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/tts/studio/tts_series_run.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/tts/studio/tts_studio_page.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/favorites/favorite_batch_mining_runner.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/manga/library/manga_series_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/manga/reader/manga_fushi/read_aloud.part.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/manga/reader/manga_fushi_page.dart',
      runtimeError,
      11,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/music/lyrics/music_lyrics_service.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/panorama/panorama_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/media/source_library/source_library_scanner.dart',
      runtimeError,
      5,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/mining/cross_app_audio/cross_app_audio_preview.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/models/app_model.dart',
      runtimeError,
      5,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/models/theme_notifier.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/audiobookshelf/audiobookshelf_item_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/custom_fonts_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/dictionary_popup_webview.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/download_actions.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/floating_dict_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_dashboard_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_video_page.dart',
      runtimeError,
      8,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/manual_download_task_dialog.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_discovery_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/migration_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/onboarding_wizard_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
      runtimeError,
      5,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
      runtimeError,
      4,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/seamless.part.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/tts.part.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/webview.part.dart',
      runtimeError,
      9,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_history/remote.part.dart',
      runtimeError,
      4,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reading_statistics_page.dart',
      runtimeError,
      6,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_anki_migration_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_browse_inspector.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_browse_page.dart',
      runtimeError,
      7,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_browse_preview.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_browse_views.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_card_appearance_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_card_face.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_change_note_type_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_conflicts_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_deck_settings_page.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_edit_history_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_field_editors.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_field_info_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_history_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_legacy_lapis_migration_page.dart',
      runtimeError,
      4,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_note_editor_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_note_type_editor_page.dart',
      runtimeError,
      7,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_note_types_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_review_page.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_template_editor_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs_statistics_page.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/statistics_center_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/web_source.part.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi_page.dart',
      runtimeError,
      7,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/platform/widget_snapshot_source.dart',
      runtimeError,
      5,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/second_screen/panel/companion_panel_app.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/srs/donation/srs_donation_page.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_app_runtime.dart',
      runtimeError,
      3,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_change_note_type.dart',
      runtimeError,
      2,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_import_entry.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/sync/sync_settings_schema/interconnect.part.dart',
      runtimeError,
      4,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/web_browser/tab_view/features/web_comic_feature.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'fushi/lib/src/web_browser/tab_view/features/web_novel_feature.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/manga_sync_package.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'packages/fushi_server/lib/src/admin/admin_api.dart',
      runtimeError,
      1,
      'BUG-5711 存量，逐批清零',
    ),
    Allowance(
      'packages/fushi_server/lib/src/commands/media_server_commands.dart',
      runtimeError,
      5,
      'BUG-5711 存量，逐批清零',
    ),
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与挂了本插件、依赖闭包里有 fushi_core 的全部包（名单见 scratch_root_reach.dart）。
    scope: ScratchRootReach.scope,
    kinds: <String>{runtimeError},
    allowances: exemptions,
    uncounted: const <String, List<String>>{},
  );
}
