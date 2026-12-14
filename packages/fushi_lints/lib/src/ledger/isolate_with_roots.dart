import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_isolate_with_roots` 的账。规则说明见 `lib/src/rules/isolate_with_roots.dart`。
///
/// 作用域是 app 与依赖闭包里含 fushi_core 的全部仓库包的**整个包目录**（lib / bin / test /
/// tool / integration_test，名单只在 `scratch_root_reach.dart` 一处，由
/// fushi/test/storage/scratch_root_guard_test.dart 与各包 pubspec 对齐、要求都挂了本插件）：
/// 只有这些代码能走到 fushi_core 的根注册表。依赖闭包里没有 fushi_core 的包（fushi_srs、
/// fushi_web_core、fushi_p2p、fushi_compute……）连 `rootRegistry` 这个名字都看不见，自己的
/// 后台计算不会撞上「子 isolate 没登记根」；哪个包的依赖闭包里多了 fushi_core，上面那条守卫
/// 就红，逼着它进名单，本规则随之管到它。
///
/// 没有存量豁免（BUG-5814 一次迁完）；[uncounted] 只有起 isolate 的入口本身，以及一个
/// 在 pub 解析之前就要跑、import 不到 fushi_core 的引导脚本。
abstract final class IsolateWithRoots {
  static const String ruleName = 'fushi_isolate_with_roots';

  /// `dart:isolate` 的 `Isolate.run`。
  static const String isolateRun = 'Isolate.run';

  /// `dart:isolate` 的 `Isolate.spawn`。
  static const String isolateSpawn = 'Isolate.spawn';

  /// `dart:isolate` 的 `Isolate.spawnUri`。
  static const String isolateSpawnUri = 'Isolate.spawnUri';

  /// Flutter foundation 的 `compute`。
  static const String compute = 'compute';

  /// 零依赖包 `fushi_isolate_reply` 的 `runIsolateJob`（按任务 worker + 共享回信信封）：它自己
  /// 不认识根登记，起的 isolate 同样是裸的；带根入口是 fushi_core 的 `runIsolateJobWithRoots`。
  static const String runIsolateJob = 'runIsolateJob';

  /// `Isolate.run` / `compute` / `runIsolateJob` 的入口（`runIsolateWithRoots` /
  /// `computeWithRoots` / `runIsolateJobWithRoots`）。
  static const String runEntry =
      'packages/fushi_core/lib/src/storage/root_registry.dart';

  /// `Isolate.spawn` 的入口（`spawnOwnedIsolate` / `spawnJobScopedIsolate`）。
  static const String spawnEntry =
      'packages/fushi_core/lib/src/utils/owned_isolate.dart';

  /// 依赖解析之前就跑的引导脚本（ci/apply-patches.sh 在第一次 pub get 之前调它）：
  /// 只许 import `dart:` 库，够不着 fushi_core；它只扫目录，不碰库与路径列。
  static const String prePubBootstrap = 'fushi/tool/patched_pub.dart';

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/',
      for (final String package in ScratchRootReach.packages)
        'packages/$package/',
    ],
    kinds: <String>{
      isolateRun,
      isolateSpawn,
      isolateSpawnUri,
      compute,
      runIsolateJob,
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      // ALLOWANCES-END
    ],
    uncounted: <String, List<String>>{
      isolateRun: <String>[runEntry, prePubBootstrap],
      isolateSpawn: <String>[spawnEntry],
      runIsolateJob: <String>[runEntry],
    },
  );
}
