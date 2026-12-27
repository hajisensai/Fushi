import 'ledger.dart';
import 'scratch_root_reach.dart';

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

  /// app 各平台根库的 `main` 共用的入口体（`package:fushi/app_main.dart` 的 `runFushiApp`）：
  /// 它按 [mainKind] 受查，转调它的 `main` 因此算已认领。
  static const String appMainPath = 'app_main.dart';
  static const String appMain = 'runFushiApp';

  /// 别处（各包的 `bin/`、`lib/`）的入口必须调的认领。
  static const String claimLibrary =
      'package:fushi_core/src/utils/scratch_root.dart';
  static const String claim = 'claimScratchSession';

  /// app 代码的作用域前缀：这里的入口走 [appInstaller]。
  static const String appScope = ScratchRootReach.appScope;

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与碰得到专属临时根的全部包（lib 与 bin），名单与对齐守卫见
    // scratch_root_reach.dart。
    scope: ScratchRootReach.scope,
    kinds: <String>{entryPointKind, mainKind},
    allowances: const <Allowance>[],
  );
}
