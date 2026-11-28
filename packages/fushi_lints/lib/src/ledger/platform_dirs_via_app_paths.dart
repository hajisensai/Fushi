import 'ledger.dart';

/// `fushi_platform_dirs_via_app_paths` 的账。规则说明见
/// `lib/src/rules/platform_dirs_via_app_paths.dart`。
///
/// 豁免表是 2026-11-28 迁移时 `fushi/lib` 的现存直连点，按「文件 × 具体函数」
/// 计数（棘轮：只减不增，迁完一处就把数字调小，归零删行）。
abstract final class PlatformDirs {
  static const String ruleName = 'fushi_platform_dirs_via_app_paths';

  static const String _legacy = '存量直连（2026-11-28 迁入 lint 时盘点），待改经 AppPaths';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/diagnostics/storage_footprint_log.dart',
      'getApplicationDocumentsDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/audiobook_storage_platform.dart',
      'getApplicationDocumentsDirectory',
      1,
      'fushi_audio 包不能 import app 层 AppPaths：平台兜底以 ??= 装进包内单一解析点，不覆盖 AppPaths 注入',
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/book_import_dialog.dart',
      'getTemporaryDirectory',
      2,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/media/favorites/favorite_batch_mining_runner.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/anki_settings_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/kavita/kavita_book_series_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_sources_view.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_anki_migration_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_history_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_remote_review_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/advanced_mining.part.dart',
      'getTemporaryDirectory',
      2,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/clip_export.part.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
      'getTemporaryDirectory',
      6,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_fushi_page.dart',
      'getTemporaryDirectory',
      3,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/platform/desktop/desktop_directory_service.dart',
      'getApplicationDocumentsDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/platform/desktop/desktop_directory_service.dart',
      'getDownloadsDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/srs/donation/srs_donation_flow.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/srs/srs_import_entry.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/srs/srs_storage_host.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getApplicationCacheDirectory',
      1,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getApplicationDocumentsDirectory',
      11,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getApplicationSupportDirectory',
      1,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getExternalStorageDirectory',
      3,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getLibraryDirectory',
      2,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/app_paths.dart',
      'getTemporaryDirectory',
      1,
      '唯一入口本身',
    ),
    Allowance(
      'fushi/lib/src/storage/legacy_support_dir_migration.dart',
      'getApplicationSupportDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/sync/sync_settings_schema/backup.part.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/sync/sync_settings_schema/data_root.part.dart',
      'getApplicationDocumentsDirectory',
      2,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/utils/misc/collection_exporter.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/utils/misc/fushi_share.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/utils/misc/log_exporter.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/utils/misc/tts_channel.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/web_browser/tab_view/web_browser_downloader.dart',
      'getDownloadsDirectory',
      1,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/web_browser/tab_view/web_browser_downloader.dart',
      'getTemporaryDirectory',
      1,
      _legacy,
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 只管 app：四个无头服务端闭包包连 import path_provider 都不许
    // （fushi_pure_dart_package_imports）；fushi_platform / fushi_anki 这些
    // Flutter 插件包没有挂 fushi_lints，自有平台目录解析点。
    scope: <String>['fushi/lib/'],
    // path_provider 的任何顶层函数都算，不可枚举。
    kinds: null,
    allowances: exemptions,
  );
}
