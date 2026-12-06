import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';

/// 行为测试（TODO-855）：warm-reuse 弹窗只在 profile/pref 真正变化时刷新 prefCache。
///
/// [AppModel.refreshPrefCacheIfChanged] 是 :popup 进程每次外查词的热路径决策点：
/// 先做一次廉价的单行 `prefs_version` DB 读，仅当版本与上次对账的水位不同才整表重读
/// （`PrefsCore.reloadIfVersionChanged`，发一次 `crossProcess` 的「偏好快照替换」）。
/// 本测试数这个事件，断言「无变化 0 次重载、版本变化恰 1 次重载」。
class _RecordingAppModel extends AppModel {
  _RecordingAppModel() : super(testPlatformServices());

  int refreshCount = 0;

  void countReloadsOf(PrefsCore core) {
    core.addSnapshotListener((PrefsSnapshotReplaced event) {
      if (event.cause == PrefsSnapshotCause.crossProcess) refreshCount++;
    });
  }
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  // AppModel 的 DefaultCacheManager 字段在构造时就异步打开缓存目录，会经
  // path_provider 平台通道；单测里没有插件实现，mock 一个临时目录即可。
  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_path_provider',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late _RecordingAppModel appModel;

  setUp(() async {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    appModel = _RecordingAppModel();
    appModel.wireLocalAudioForTesting(
      prefsRepo: prefs,
      databaseDirectory: Directory.systemTemp.createTempSync('todo855'),
    );
    appModel.countReloadsOf(prefs.core);
  });

  tearDown(() async {
    prefs.dispose();
    await db.close();
  });

  test('装载即对账：刚装载完的第一次检查不重载', () async {
    expect(appModel.refreshCount, 0);
    expect(await appModel.prefsRepo.refreshFromDbIfChanged(), isFalse);
    // 水位在 loadFromDb 里就对齐了（以前是 -1 未对账，第一次必白重载一遍）。
    expect(appModel.refreshCount, 0);
  });

  test('no profile/pref change -> zero further refreshes', () async {
    await appModel.prefsRepo.refreshFromDbIfChanged(); // 已对账 -> 0
    expect(appModel.refreshCount, 0);

    // Several lookups with NOTHING changed in the DB: no extra reloads.
    await appModel.prefsRepo.refreshFromDbIfChanged();
    await appModel.prefsRepo.refreshFromDbIfChanged();
    await appModel.prefsRepo.refreshFromDbIfChanged();
    expect(
      appModel.refreshCount,
      0,
      reason: 'warm-reuse lookups must not reload when prefs are unchanged',
    );
  });

  test('a prefs_version bump triggers exactly one refresh', () async {
    await appModel.prefsRepo.refreshFromDbIfChanged(); // 已对账 -> 0
    expect(appModel.refreshCount, 0);

    // Simulate the MAIN app mutating a preference (bumps prefs_version in DB).
    await prefs.setPref('font_size', '24');

    await appModel.prefsRepo.refreshFromDbIfChanged();
    expect(
      appModel.refreshCount,
      1,
      reason: 'a real pref change must trigger exactly one reload',
    );

    // Still no further change -> no further reload.
    await appModel.prefsRepo.refreshFromDbIfChanged();
    expect(appModel.refreshCount, 1);
  });

  test('a profile-switch-style direct DB version bump is detected', () async {
    await appModel.prefsRepo.refreshFromDbIfChanged(); // 已对账 -> 0
    expect(appModel.refreshCount, 0);

    // applyProfile writes the version straight to the DB row (not via prefs).
    await db.setPref(PreferencesRepository.prefsVersionKey, '5');

    await appModel.prefsRepo.refreshFromDbIfChanged();
    expect(
      appModel.refreshCount,
      1,
      reason: 'profile switch (direct DB version bump) must be detected',
    );
  });

  // The bump now lives in FushiDatabase.setPref, so writers that bypass
  // PreferencesRepository (ThemeNotifier, MediaSource) also signal the popup.
  // Both notifiers write through _db.setPref, exactly as simulated below.

  test(
    'a theme / app_ui_scale change (ThemeNotifier path) triggers one refresh',
    () async {
      await appModel.prefsRepo.refreshFromDbIfChanged(); // 已对账 -> 0
      expect(appModel.refreshCount, 0);

      // ThemeNotifier._set / _seedAppUiScale write straight through _db.setPref;
      // previously this bypassed the bump and the warm-reuse popup stayed on the
      // old theme / UI scale (the regression this fix closes).
      await db.setPref('app_ui_scale', PrefCodec.encode(1.25));

      await appModel.prefsRepo.refreshFromDbIfChanged();
      expect(
        appModel.refreshCount,
        1,
        reason: 'theme/app_ui_scale change must reload the warm-reuse cache',
      );

      await appModel.prefsRepo.refreshFromDbIfChanged();
      expect(
        appModel.refreshCount,
        1,
        reason: 'no further change -> no further reload',
      );
    },
  );

  test(
    'a per-source font-size change (MediaSource path) triggers one refresh',
    () async {
      await appModel.prefsRepo.refreshFromDbIfChanged(); // 已对账 -> 0
      expect(appModel.refreshCount, 0);

      // MediaSource.setPreference writes a namespaced key straight through
      // _db.setPref (e.g. reader/lyrics font size); it must bump too.
      await db.setPref('src:reader_fushi:font_size', PrefCodec.encode(22));

      await appModel.prefsRepo.refreshFromDbIfChanged();
      expect(
        appModel.refreshCount,
        1,
        reason: 'source font-size change must reload the warm-reuse cache',
      );
    },
  );
}
