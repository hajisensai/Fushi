import 'ledger.dart';

/// `fushi_process_entry_claims_scratch_session` 的账。规则说明见
/// `lib/src/rules/process_entry_claims_scratch_session.dart`。没有豁免。
abstract final class ProcessEntries {
  static const String ruleName = 'fushi_process_entry_claims_scratch_session';

  /// `@pragma('vm:entry-point')` 的顶层函数（engine / 插件起的根 isolate 入口）。
  static const String entryPointKind = 'vm:entry-point';

  /// 进程的 `main`：app 的 `fushi/lib/**`（`flutter run -t` 可以指任何一个）与各包
  /// `bin/` 下的。
  static const String mainKind = 'main';

  /// app 的入口必须调的宿主装配（它第一件事就是认领会话）：声明在 app 包自己的
  /// `lib/` 下这个位置（`package:fushi/src/engine_bindings.dart`）。
  static const String appInstallerPath = 'src/engine_bindings.dart';
  static const String appInstaller = 'installEntryPointHostBindings';

  /// 别处（各包的 `bin/`、`lib/`）的入口必须调的认领。
  static const String claimLibrary =
      'package:fushi_core/src/utils/scratch_root.dart';
  static const String claim = 'claimScratchSession';

  /// app 代码的作用域前缀：这里的入口走 [appInstaller]。
  static const String appScope = 'fushi/lib/';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与挂了本插件的四个包（lib 与 bin）。没挂插件的包里的进程入口由
    // fushi/test/storage/scratch_root_guard_test.dart 对齐：能碰到专属临时根的包
    // （依赖闭包里有 fushi_core）必须挂了插件。
    scope: <String>[
      appScope,
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_core/lib/',
      'packages/fushi_audio/lib/',
    ],
    kinds: <String>{entryPointKind, mainKind},
    allowances: <Allowance>[],
  );
}
