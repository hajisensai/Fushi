import 'ledger.dart';

/// `fushi_platform_dirs_via_app_paths` 的账。规则说明见
/// `lib/src/rules/platform_dirs_via_app_paths.dart`。
///
/// 豁免表是 2026-11-28 迁移时 `fushi/lib` 的现存 `path_provider` 直连点，按
/// 「文件 × 具体函数」计数（棘轮：只减不增，迁完一处就把数字调小，归零删行）。
/// `getTemporaryDirectory` 的存量已清零（在途文件经 `AppPaths.sessionTempDirectory()`
/// 落进本进程的会话目录），只剩 `AppPaths` 自己那一处。
/// `Directory.systemTemp`（[systemTempKind]）没有豁免：只有 [uncounted] 里的入口
/// 文件可以用。
abstract final class PlatformDirs {
  static const String ruleName = 'fushi_platform_dirs_via_app_paths';

  /// `dart:io` 的 `Directory.systemTemp` 这一类命中的 kind。
  static const String systemTempKind = 'Directory.systemTemp';

  /// 全仓唯一可以用 `Directory.systemTemp` 的文件：专属临时根的定义处。
  static const String systemTempEntry =
      'packages/fushi_core/lib/src/utils/scratch_root.dart';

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
      'fushi/lib/src/sync/sync_settings_schema/data_root.part.dart',
      'getApplicationDocumentsDirectory',
      2,
      _legacy,
    ),
    Allowance(
      'fushi/lib/src/web_browser/tab_view/web_browser_downloader.dart',
      'getDownloadsDirectory',
      1,
      _legacy,
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与挂了本插件的四个无头服务端闭包包。`path_provider` 那一半在闭包包里本来
    // 就 import 不到（fushi_pure_dart_package_imports），管它们是为了
    // `Directory.systemTemp`。fushi_platform / fushi_anki 这些 Flutter 插件包没有挂
    // fushi_lints：`path_provider` 它们自有解析点，`Directory.systemTemp` 由
    // fushi/test/storage/scratch_root_guard_test.dart 按源码兜住（全部包零容忍）。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_audio/lib/',
    ],
    // path_provider 的任何顶层函数都算，不可枚举。
    kinds: null,
    allowances: exemptions,
    uncounted: <String, List<String>>{
      systemTempKind: <String>[systemTempEntry],
    },
  );
}
