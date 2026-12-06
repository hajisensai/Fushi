// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;

/// BUG-4940（反馈 IlyjkPUvJx）：安卓 app 外查词 / 悬浮字幕查词的在线 TTS 兜底
/// （Edge、Google 翻译等预设）永远没声音。
///
/// 根因：引擎宿主装配（`enginePaths` / `engineLog` …）只在 `main()` 里装，而
/// Android `:popup` / `:second_screen` 的副 FlutterEngine 跑的是 `popupMain` /
/// `secondScreenMain`，从不执行 `main()`；Dart 全局按 isolate 隔离，那边的
/// `enginePaths` 是 `UninstalledEnginePaths`，`TtsServices.cache()` 取数据根即抛
/// StateError，被归一化成「语音服务返回的音频无效」。系统语音不经缓存，所以只有在线
/// 预设坏。`flutter_test_config.dart` 全局装了这些装配，单测里永远看不到未装状态，
/// 只能用源码扫描钉住「每个入口都自己装」。
void main() {
  // 「每个入口都在 runApp 之前调 installEntryPointHostBindings()」由 analyzer 规则
  // fushi_process_entry_claims_scratch_session 按机制枚举入口（全部 `fushi/lib/**`
  // 里的 `@pragma('vm:entry-point')` 顶层函数与 `main`，按解析出的元素认调用）来守；
  // 这里只钉规则管不到的：单个包的装配不绕过它、它装的东西对、它第一件事就是认领。

  test('the two package binding installers are only called through '
      'installEntryPointHostBindings (or the test config)', () {
    final List<String> offenders = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (path.endsWith('lib/src/engine_bindings.dart')) continue;
      final String src = e.readAsStringSync();
      for (final String call in <String>[
        'installEngineHostBindings();',
        'installAsrHostBindings();',
      ]) {
        if (src.contains(call)) offenders.add('$path: $call');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '入口直接调了单个包的装配：改调 installEntryPointHostBindings()，'
          '免得新入口只装了一半（BUG-4940）。',
    );
  });

  test('installEntryPointHostBindings first makes this process hold its '
      'scratch session lock', () {
    final Directory tmp = Directory.systemTemp.createTempSync('entry_claim_');
    debugScratchRootOverride = Directory(p.join(tmp.path, 'scratch'));
    // 引擎装配一个 isolate 只能装一次（flutter_test_config 已经装过）：先卸下，测完装回。
    resetEngineBindings();
    addTearDown(() {
      debugReleaseScratchSession();
      debugScratchRootOverride = null;
      tmp.deleteSync(recursive: true);
      resetEngineBindings();
      installEngineHostBindings();
    });

    installEntryPointHostBindings();

    final String sessions = scratchSessionsRootPath(
      debugScratchRootOverride!.path,
    );
    expect(
      Directory(
        sessions,
      ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
      <String>[scratchSessionName()],
    );
    // 会话目录本身真的被锁着（另开句柄试锁拿不到），不是只有目录在。
    expect(
      tryLockProcessDirectory(p.join(sessions, scratchSessionName())),
      isNull,
    );
    expect(scratchSessionsSync(debugScratchRootOverride!).single.inUse, isTrue);
  });

  test('installEntryPointHostBindings wires the engine data root and log '
      'sink to the app implementations', () {
    resetEngineBindings();
    addTearDown(() {
      resetEngineBindings();
      installEngineHostBindings();
    });
    expect(enginePaths, isA<UninstalledEnginePaths>());
    expect(engineLog, isA<StderrEngineLogSink>());

    installEntryPointHostBindings();

    expect(isEngineInstalled, isTrue);
    expect(enginePaths, isA<AppPathsEngineBridge>());
    expect(identical(engineLog, ErrorLogService.instance), isTrue);
  });

  test('the engine bindings install once per isolate: a second install throws '
      'instead of silently replacing the first', () {
    // flutter_test_config 已经装过一次。两处入口各装各的、后装的悄悄顶掉先装的，
    // 正是装配漂移的来源（审计 engine-global-host-bindings）。
    expect(isEngineInstalled, isTrue);
    expect(installEngineHostBindings, throwsStateError);
    expect(() => installEngine(appEngineHostBindings()), throwsStateError);
  });
}
