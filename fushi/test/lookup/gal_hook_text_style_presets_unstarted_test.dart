import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/models/preferences_repository.dart';

/// 浮窗控制器只在启动时按游戏模块门 start 一次：本次启动后才打开游戏模块（或启动链
/// 失败）时它没启动，但「样式方案」页照样可见。方案簿必须照样读到已存值、写穿偏好，
/// 不能只认 `_appModel` 而让页面一直空簿、存方案静默丢掉（与台词 TTS 设置同一类）。
void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late GalHookSessionController session;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    session = GalHookSessionController(isWindows: true);
  });

  tearDown(() async {
    await session.close();
    await db.close();
  });

  test('未启动的浮窗：接上偏好后方案簿可读可写，落到偏好', () async {
    final GalHookTextOverlayController controller =
        GalHookTextOverlayController.test(session: session);

    // 没有任何偏好来源：漏接线要响，不静默丢。
    expect(controller.stylePresetBook, GalHookTextStylePresetBook.empty);
    await expectLater(controller.saveStylePreset('A'), throwsStateError);

    await prefs.setGalHookTextFontSize(42);
    controller.attachStylePresetPreferences(prefs);
    await controller.saveStylePreset('A');

    final GalHookTextStylePresetBook stored = GalHookTextStylePresetBook.decode(
      prefs.get(kGalHookTextStylePresetsPref),
    );
    expect(stored.presets.map((GalHookTextStylePreset p) => p.name), <String>[
      'A',
    ]);
    expect(stored.activeId, stored.presets.single.id);
    expect(stored.presets.single.style.fontSize, 42);
    // 没有游戏在跑：不绑任何游戏。
    expect(stored.games, isEmpty);
    expect(controller.stylePresetBook, stored);

    await controller.renameStylePreset(stored.presets.single.id, 'B');
    expect(controller.stylePresetBook.presets.single.name, 'B');
    await controller.releaseStylePreset();
    expect(controller.stylePresetBook.activeId, isNull);
    await controller.deleteStylePreset(stored.presets.single.id);
    expect(prefs.get(kGalHookTextStylePresetsPref), '');
  });
}
