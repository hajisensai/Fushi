// 浏览器扩展「主题：跟随 / 浅色 / 深色」设置：查词请求体带 `colorScheme` 时，
// `BrowserExtensionHost.browserExtensionThemeColors` 按请求的明暗（而非 app 当前明暗）生成
// `--md-*` 等变量，并在 `--fushi-color-scheme` 回显实际采用的明暗；缺省跟随 app。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_anki/fushi_anki.dart' show AnkiSettings;
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi/src/profile/profile_settings_view.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  // AppModel 构造时 DefaultCacheManager 经 path_provider 平台通道，单测 mock 掉。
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
    themeNotifier = ThemeNotifier(db, () => const TextTheme())
      ..loadFromPrefsSnapshot(<String, String>{
        'design_system': PrefCodec.encode('material'),
        'app_theme_key': PrefCodec.encode('system-theme'),
        'brightness_mode': PrefCodec.encode('light'),
        'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
      });
    appModel = AppModel(testPlatformServices())
      ..themeNotifier = themeNotifier
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(
        prefsRepo: prefs,
        databaseDirectory: Directory.systemTemp.createTempSync(
          'fushi_ext_theme',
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

  test('缺省跟随 app 当前明暗（浅色 app → light）', () {
    expect(themeNotifier.isDarkMode, isFalse);
    final Map<String, String> vars = appModel.browserExtensionHost
        .browserExtensionThemeColors(null);
    expect(vars['--fushi-color-scheme'], 'light');
  });

  test("请求 'dark' 时按深色生成：回显 dark 且 --md-* 与浅色不同", () {
    final Map<String, String> light = appModel.browserExtensionHost
        .browserExtensionThemeColors('light');
    final Map<String, String> dark = appModel.browserExtensionHost
        .browserExtensionThemeColors('dark');
    expect(light['--fushi-color-scheme'], 'light');
    expect(dark['--fushi-color-scheme'], 'dark');
    // 同一 seed 的明暗 scheme 至少在 surface / on-surface 上不同。
    expect(
      dark['--md-surface-container'],
      isNot(light['--md-surface-container']),
    );
    expect(dark['--md-on-surface'], isNot(light['--md-on-surface']));
    expect(dark['--text-color'], isNot(light['--text-color']));
    expect(dark['--background-color'], isNot(light['--background-color']));
    // 显式 light 与「跟随（app 当前是浅色）」逐项一致：显式选项不是另一套色。
    expect(
      light,
      appModel.browserExtensionHost.browserExtensionThemeColors(null),
    );
  });

  test('扩展所选配置独立下发全部显示偏好，不污染当前配置', () {
    final Map<String, String> snapshot = <String, String>{
      'deduplicate_pitch_accents': PrefCodec.encode(false),
      'harmonic_frequency': PrefCodec.encode(false),
      'show_expression_tags': PrefCodec.encode(true),
      'collapse_dictionaries': PrefCodec.encode(false),
      'popup_compact_glossaries': PrefCodec.encode(true),
      'popup_auto_expand_dictionaries': PrefCodec.encode(0),
      'src:reader_fushi:lookup_audio_volume': PrefCodec.encode(35),
    };
    final ProfileSettingsView view = ProfileSettingsView(
      profileId: 2,
      profileName: 'extension',
      prefsMap: snapshot,
      prefs: PreferencesRepository.readOnlySnapshot(db, snapshot),
      ankiSettings: const AnkiSettings(),
      dictionaries: <Dictionary>[
        Dictionary(
          name: 'JMdict',
          formatKey: 'yomichan',
          order: 0,
          expandedLanguages: <String>['ja'],
        ),
      ],
    );
    final Map<String, String> live = appModel.browserExtensionHost
        .browserExtensionThemeColors(null);
    final Map<String, String> selected = appModel.browserExtensionHost
        .browserExtensionThemeColorsForView(view, null);
    for (final MapEntry<String, (String, String)> c
        in <String, (String, String)>{
          '--fushi-dedup-pitch': ('1', '0'),
          '--fushi-harmonic-frequency': ('1', '0'),
          '--fushi-expression-tags': ('0', '1'),
          '--fushi-collapse-dicts': ('1', '0'),
          '--fushi-compact-glossaries': ('0', '1'),
          '--fushi-auto-expand-rows': ('1', '0'),
          // 反馈 X28C4x4Enr：查词音量（0..1）。
          '--fushi-lookup-audio-volume': ('1.00', '0.35'),
          '--fushi-collapsed-dicts': ('[]', '[]'),
          '--fushi-expanded-dicts': ('[]', '["JMdict"]'),
          '--fushi-kanji-collapsed-dicts': ('[]', '[]'),
          '--fushi-kanji-expanded-dicts': ('[]', '[]'),
        }.entries) {
      expect((live[c.key], selected[c.key]), c.value, reason: c.key);
    }
    expect(
      appModel.browserExtensionHost.browserExtensionThemeColors(null),
      live,
    );
  });
}
