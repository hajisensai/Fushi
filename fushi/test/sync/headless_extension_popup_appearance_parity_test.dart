// BUG-5905：浏览器扩展直连无头服务端时，查词弹窗的 `theme` 由引擎的
// `PrefExtensionPopupAppearance` 下发（服务端没有 Flutter ColorScheme，只给主题身份 + 尺寸盒）。
// 本测试把它与 app 自己的 `AppModel.browserExtensionThemeColors` 放在**同一份偏好**上逐键对比：
// 服务端下发的每个键 app 都有、且值相同（成品色除外，那由扩展按同一算法派生），偏好键改名 /
// 默认值漂移 / 格式漂移任何一处都会转红。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/sync/fushi_extension_api_core.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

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
  late ThemeNotifier themeNotifier;
  late AppModel appModel;

  setUp(() async {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    // app 出厂主题：system-theme（测试环境没有系统强调色 → 回落缺省种子）。
    themeNotifier = ThemeNotifier(db, () => const TextTheme())
      ..loadFromPrefsSnapshot(<String, String>{
        'design_system': PrefCodec.encode('material'),
        'brightness_mode': PrefCodec.encode('light'),
      });
    appModel = AppModel(testPlatformServices())
      ..themeNotifier = themeNotifier
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(
        prefsRepo: prefs,
        databaseDirectory: Directory.systemTemp.createTempSync(
          'fushi_headless_ext_theme',
        ),
      );
    // 初始化完成的形态：词典仓库随会话建好并装载（弹窗显示偏好读词典列表，装载前读抛）。
    await appModel.dictRepo.loadFromDb();
  });

  tearDown(() async {
    themeNotifier.dispose();
    prefs.dispose();
    await db.close();
  });

  /// 服务端下发的键 ⊆ app 下发的键，且同值（[skip] 里的键只比「都有」）。
  void expectServerMatchesApp(String scheme) {
    final Map<String, String> app = appModel.browserExtensionHost
        .browserExtensionThemeColors(scheme);
    final Map<String, String> server = PrefExtensionPopupAppearance(
      prefs,
      locale: () => 'en',
    ).themeVars(scheme);
    for (final MapEntry<String, String> e in server.entries) {
      expect(app.containsKey(e.key), isTrue, reason: 'app 没有 ${e.key}');
      // 系统取色标记：app 出厂是 system-theme（'1'），服务端声明的是它无强调色时回落的
      // 那套种子方案（'0'）——同一种子 / 变体派生出同一套颜色（theme-palette.js derive）。
      if (e.key == '--fushi-theme-system') continue;
      expect(app[e.key], e.value, reason: e.key);
    }
    expect(server.containsKey('--background-color'), isFalse);
  }

  test('出厂偏好：服务端与 app 的弹窗盒 / 缩放 / 列数 / 圆角 / 主题身份逐键一致', () {
    expectServerMatchesApp('light');
    expectServerMatchesApp('dark');
  });

  test('改过字号 / 列数 / 纯黑 / 扩展弹窗尺寸后仍逐键一致（偏好键与默认值同源）', () async {
    await prefs.setPref('dictionary_entry_font_size', 21.0);
    await prefs.setPopupDictionaryColumns(2);
    await themeNotifier.setPureBlackDark(true);
    await prefs.setPref(kPrefPureBlackDark, true);
    expectServerMatchesApp('dark');
    // 服务端回写弹窗尺寸（拖即解锁 + 夹取）后，app 读同一份偏好得到同一尺寸。
    await writeExtensionPopupSize(prefs, 700.6, 9000);
    expect(prefs.extensionPopupIndependentSize, isTrue);
    expect(
      PopupDictionaryEntry.extensionPopupEffectiveSizeIn(prefs),
      readExtensionPopupEffectiveSize(prefs),
    );
    expectServerMatchesApp('light');
  });

  test('共享常量与 app 同值', () {
    expect(kCustomThemeDefaultSeed, kFushiDefaultThemeSeedArgb);
    expect(kFushiDefaultSchemeVariant.name, kFushiDefaultSchemeVariantName);
    expect(FushiRadii.cardValue, kFushiCardRadius);
    expect(FushiExtensionApiCore.popupSizePath, kExtensionPopupSizePath);
  });
}
