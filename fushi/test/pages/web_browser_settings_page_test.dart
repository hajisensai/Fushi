import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/sync/sync_repository.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/web_browser/web_browser_settings_page.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_web_browser.dart';
import 'package:fushi/src/settings/settings_schema_web_browser_extension.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_storage.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_storage_provider.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_strings.dart';
import 'package:fushi/src/web_browser/web_browser_prefs.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 统一「浏览器设置」：浏览器本身 + 浏览器扩展各组。扩展各组的键名 / 缺省值以扩展为准，
/// 改值写进 app 内浏览器的扩展存储（页内脚本读的同一份）；宽屏双栏、窄屏下钻。
void main() {
  late Map<String, String> en;

  setUpAll(() {
    LocaleSettings.setLocale(AppLocale.en);
    en = parseWebBrowserExtensionEnglishLocale(
      File('assets/browser_extension/locales/en.js').readAsStringSync(),
    );
  });

  setUp(() => WebBrowserExtensionStrings.instance.debugSet(en));
  tearDown(WebBrowserExtensionStrings.instance.debugReset);

  Future<AppModel> appModelFor(FushiDatabase db) async {
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final Directory tempDir = Directory.systemTemp.createTempSync(
      'fushi_web_browser_settings_',
    );
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    return _TestAppModel()
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tempDir,
      )
      ..wireDatabaseForTesting(db);
  }

  Future<AppModel> pumpPage(
    WidgetTester tester, {
    required Size size,
    WebBrowserSettingsGroup? group,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    final AppModel appModel = await appModelFor(db);
    final ThemeNotifier themeNotifier =
        ThemeNotifier(db, () => const TextTheme())
          ..loadFromPrefsSnapshot(<String, String>{
            'design_system': PrefCodec.encode('auto'),
            'app_theme_key': PrefCodec.encode('system-theme'),
            'brightness_mode': PrefCodec.encode('system'),
            'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
          });
    appModel.themeNotifier = themeNotifier;
    addTearDown(themeNotifier.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              platform: TargetPlatform.android,
            ),
            home: WebBrowserSettingsPage(initialGroup: group),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    return appModel;
  }

  WebBrowserExtensionStorage storageOf(WidgetTester tester) =>
      ProviderScope.containerOf(
        tester.element(find.byType(WebBrowserSettingsPage)),
      ).read(webBrowserExtensionStorageProvider);

  Map<String, Object?> stored(AppModel appModel) {
    final Object? raw = appModel.prefsRepo.getPref(
      kWebBrowserExtensionStoragePref,
      defaultValue: '',
    );
    return raw is String && raw.isNotEmpty
        ? jsonDecode(raw) as Map<String, Object?>
        : <String, Object?>{};
  }

  testWidgets('「下拉刷新」开关（反馈 wegu0vewts）：只在手机显示，读写设备本地偏好', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = await pumpPage(
      tester,
      size: const Size(1280, 900),
    );
    final SettingsSwitchItem item = buildWebBrowserSection().items
        .whereType<SettingsSwitchItem>()
        .singleWhere(
          (SettingsSwitchItem i) =>
              i.id == 'system.web_browser_pull_to_refresh',
        );
    final SettingsContext c = SettingsContext(
      context: tester.element(find.byType(WebBrowserSettingsPage)),
      ref: tester.element(find.byType(WebBrowserSettingsPage)) as WidgetRef,
      readerSource: ReaderFushiSource.instance,
      refresh: () {},
    );

    expect(item.visible!(c), isMobilePlatform);
    expect(item.defaultValue, kWebBrowserPullToRefreshDefault);
    expect(item.value(c), isTrue);

    await item.onChanged(c, false);
    expect(appModel.prefsRepo.getPref(kWebBrowserPullToRefreshPref), isFalse);
    expect(item.value(c), isFalse);

    await item.onChanged(c, true);
    expect(item.value(c), isTrue);
  });

  testWidgets('网页全屏两个开关：默认开、读写设备本地偏好；自动转横屏只在手机显示', (WidgetTester tester) async {
    final AppModel appModel = await pumpPage(
      tester,
      size: const Size(1280, 900),
    );
    SettingsSwitchItem item(String id) => buildWebBrowserSection().items
        .whereType<SettingsSwitchItem>()
        .singleWhere((SettingsSwitchItem i) => i.id == id);
    final SettingsContext c = SettingsContext(
      context: tester.element(find.byType(WebBrowserSettingsPage)),
      ref: tester.element(find.byType(WebBrowserSettingsPage)) as WidgetRef,
      readerSource: ReaderFushiSource.instance,
      refresh: () {},
    );

    final SettingsSwitchItem takeover = item(
      'system.web_browser_fullscreen_takeover',
    );
    expect(takeover.visible, isNull, reason: '五端都接管');
    expect(takeover.value(c), isTrue);
    await takeover.onChanged(c, false);
    expect(
      appModel.prefsRepo.getPref(kWebBrowserFullscreenTakeoverPref),
      isFalse,
    );
    expect(takeover.value(c), isFalse);

    final SettingsSwitchItem rotate = item(
      'system.web_browser_fullscreen_auto_rotate',
    );
    expect(rotate.visible!(c), isMobilePlatform);
    expect(rotate.value(c), isTrue);
    await rotate.onChanged(c, false);
    expect(
      appModel.prefsRepo.getPref(kWebBrowserFullscreenAutoRotatePref),
      isFalse,
    );
    expect(
      SyncRepository.deviceLocalPrefKeys.keys,
      containsAll(<String>[
        kWebBrowserFullscreenTakeoverPref,
        kWebBrowserFullscreenAutoRotatePref,
      ]),
      reason: '设备本地，不进备份 / 同步',
    );
  });

  testWidgets('改扩展设置：写穿扩展存储并发出变更（打开着的标签页据此收到 onChanged）', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = await pumpPage(
      tester,
      size: const Size(1280, 900),
      group: WebBrowserSettingsGroup.subtitle,
    );
    final List<Map<String, WebBrowserExtensionStorageChange>> changes =
        <Map<String, WebBrowserExtensionStorageChange>>[];
    final WebBrowserExtensionStorage storage = storageOf(tester);
    final StreamSubscription<Map<String, WebBrowserExtensionStorageChange>>
    sub = storage.changes.listen(changes.add);
    addTearDown(sub.cancel);

    final Finder row = find.text(en['opt_subtitleReplaceNative_title']!);
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(stored(appModel)['subtitleReplaceNative'], isTrue);
    expect(changes, hasLength(1));
    expect(changes.single['subtitleReplaceNative']!.newValue, isTrue);
    expect(changes.single['subtitleReplaceNative']!.hadOld, isFalse);

    // 外部写入（页内脚本 / 播放器菜单）：设置页就地重画成新值。
    await tester.runAsync(
      () => storage.set(<String, Object?>{'subtitleReplaceNative': false}),
    );
    await tester.pump();
    final Switch toggle = tester.widget<Switch>(
      find.descendant(
        of: find.ancestor(of: row, matching: find.byType(Row)).first,
        matching: find.byType(Switch),
      ),
    );
    expect(toggle.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('防剧透模糊：旧开关存的 true 显示成「两者」，存字符串后跟着变', (WidgetTester tester) async {
    await pumpPage(
      tester,
      size: const Size(1280, 2400),
      group: WebBrowserSettingsGroup.subtitle,
    );
    final WebBrowserExtensionStorage storage = storageOf(tester);
    expect(find.text(en['opt_subtitleOverlayBlur_title']!), findsOneWidget);
    expect(
      find.text(en['opt_subtitleOverlayBlur_option_none']!),
      findsOneWidget,
    );
    for (final (Object value, String option) in <(Object, String)>[
      (true, 'both'),
      ('secondary', 'secondary'),
    ]) {
      await tester.runAsync(
        () => storage.set(<String, Object?>{'subtitleOverlayBlur': value}),
      );
      await tester.pump();
      expect(
        find.text(en['opt_subtitleOverlayBlur_option_$option']!),
        findsOneWidget,
        reason: '$value',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏：左侧分组导航 + 右侧当前组，切组只换右栏', (WidgetTester tester) async {
    await pumpPage(tester, size: const Size(1280, 900));

    expect(
      find.byKey(const ValueKey<String>('web_browser_settings.nav')),
      findsOneWidget,
    );
    // 默认落在「通用」：浏览器本身的行在右栏。
    expect(find.text(t.web_browser_tab_style), findsOneWidget);
    // 扩展各组都在左栏（文案来自扩展字典）。
    for (final String key in <String>[
      'opt_group_lookup',
      'opt_group_subtitle',
      'opt_group_subtitle_style',
      'opt_group_appearance',
      'opt_group_shortcut',
      'opt_group_advanced',
    ]) {
      expect(find.text(en[key]!), findsOneWidget, reason: key);
    }

    await tester.tap(find.text(en['opt_group_subtitle_style']!));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.text(t.web_browser_tab_style), findsNothing);
    expect(
      find.textContaining(en['opt_subtitleStyleFontScale_title']!),
      findsWidgets,
    );
    // 导航仍在：是换右栏，不是推新页。
    expect(
      find.byKey(const ValueKey<String>('web_browser_settings.nav')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏：分组总览列表，点一组下钻到它的设置页', (WidgetTester tester) async {
    await pumpPage(tester, size: const Size(400, 860));

    expect(
      find.byKey(const ValueKey<String>('web_browser_settings.nav')),
      findsNothing,
    );
    expect(find.text(t.web_browser_tab_style), findsNothing);
    final Finder subtitles = find.text(en['opt_group_subtitle']!);
    expect(subtitles, findsOneWidget);

    await tester.tap(subtitles);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.text(en['opt_subtitleReplaceNative_title']!), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('扩展取值与扩展源码一致', () {
    const String root = '../tools/browser-extension';

    test('开关缺省值 = 描述表 toggles；没搬的项都登记了原因', () {
      // 缺省值来自 settings-manifest.js 生成的 const 表（与扩展 options.js 同一份，生成表与
      // 描述表一致由 web_browser_extension_settings_manifest_test 守）。
      const Map<String, bool> defaults = kWebBrowserExtensionToggleDefaults;
      expect(defaults, isNotEmpty);
      final Map<String, bool?> ours = <String, bool?>{};
      final Set<String> covered = <String>{};
      for (final WebBrowserExtensionSettingsGroup g
          in WebBrowserExtensionSettingsGroup.values) {
        for (final SettingsSection s in g.destination().sections) {
          for (final SettingsItem item in s.items) {
            final String key = item.id.replaceFirst(
              'web_browser.extension.',
              '',
            );
            covered.add(key);
            if (item is SettingsSwitchItem) ours[key] = item.defaultValue;
          }
        }
      }
      for (final MapEntry<String, bool?> e in ours.entries) {
        if (!defaults.containsKey(e.key)) continue;
        // 复合开关（覆盖层 × 总门）没有单一缺省值。
        if (e.key == kWebBrowserExtensionOverlayKey) continue;
        expect(e.value, defaults[e.key], reason: e.key);
      }
      final String omitted = kWebBrowserExtensionOmittedSettings.keys.join(' ');
      for (final String key in defaults.keys) {
        expect(
          covered.contains(key) || omitted.contains(key),
          isTrue,
          reason: '扩展设置 $key 既没搬进 app 也没登记不搬的原因',
        );
      }
    });

    test('配色预设 = 扩展 theme-palette.js', () {
      final String palette = File('$root/theme-palette.js').readAsStringSync();
      for (final (String key, String label)
          in kWebBrowserExtensionPalettePresets) {
        expect(palette, contains("key: '$key'"), reason: key);
        expect(palette, contains("labelKey: '$label'"), reason: label);
      }
    });

    test('快捷键开关缺省：裸键 E（按住倍速）默认关，旧总开关 true 也不带开', () {
      expect(webBrowserShortcutEnabledDefault('hold-speed', null), isFalse);
      expect(webBrowserShortcutEnabledDefault('hold-speed', true), isFalse);
      expect(webBrowserShortcutEnabledDefault('seek-back', null), isTrue);
      expect(webBrowserShortcutEnabledDefault('seek-back', false), isFalse);
      expect(webBrowserShortcutEnabledDefault('seek-back', true), isTrue);
    });

    test('字幕样式：规整与扩展同律，回到全默认即删键', () async {
      final _MemoryPrefs prefs = _MemoryPrefs();
      final WebBrowserExtensionStorage storage = WebBrowserExtensionStorage(
        prefs: prefs,
      );
      addTearDown(storage.dispose);
      expect(
        normalizeWebBrowserSubtitleStyle(<String, Object?>{
          'fontScale': 999,
          'boxWidth': 7,
          'boxHeight': 0,
          'fontWeight': 640,
          'textColor': 'ABC',
          'shadow': 'weird',
        }),
        containsPair('fontScale', 300),
      );
      final Map<String, Object> n = normalizeWebBrowserSubtitleStyle(
        <String, Object?>{'boxWidth': 7, 'fontWeight': 640, 'textColor': 'ABC'},
      );
      expect(n['boxWidth'], 20);
      expect(n['fontWeight'], 600);
      expect(n['textColor'], '#aabbcc');
      // 反馈 0wkJImhZUp：描边粗细取 0.5 步长并夹进 [0, 8]；颜色与其它颜色字段同一规整。
      final Map<String, Object> o = normalizeWebBrowserSubtitleStyle(
        <String, Object?>{'outlineWidth': 2.3, 'outlineColor': 'F00'},
      );
      expect(o['outlineWidth'], 2.5);
      expect(o['outlineColor'], '#ff0000');
      expect(
        normalizeWebBrowserSubtitleStyle(<String, Object?>{
          'outlineWidth': 99,
        })['outlineWidth'],
        8,
      );
      expect(normalizeWebBrowserSubtitleStyle(null)['outlineWidth'], 0);

      await writeWebBrowserSubtitleStyleField(storage, 'fontScale', 150);
      expect(
        (storage.get(<String>['subtitleStyle'])['subtitleStyle']!
            as Map)['fontScale'],
        150,
      );
      await writeWebBrowserSubtitleStyleField(storage, 'fontScale', 100);
      expect(storage.get(<String>['subtitleStyle']), isEmpty);
    });

    test('快捷键：录入组合按扩展格式存，改回默认即删项', () async {
      final _MemoryPrefs prefs = _MemoryPrefs();
      final WebBrowserExtensionStorage storage = WebBrowserExtensionStorage(
        prefs: prefs,
      );
      addTearDown(storage.dispose);
      final String combo = webBrowserShortcutComboFromKey(
        PhysicalKeyboardKey.keyJ,
        ctrl: true,
        alt: false,
        shift: true,
      );
      expect(combo, 'Ctrl+Shift+KeyJ');
      expect(formatWebBrowserShortcutCombo(combo), 'Ctrl+Shift+J');
      expect(
        formatWebBrowserShortcutCombo('Ctrl+Shift+BracketLeft'),
        'Ctrl+Shift+[',
      );
      await writeWebBrowserShortcutCombo(storage, 'copy-cue', combo);
      expect(storage.get(<String>['videoShortcutKeys']), <String, Object?>{
        'videoShortcutKeys': <String, Object?>{'copy-cue': 'Ctrl+Shift+KeyJ'},
      });
      expect(
        resolveWebBrowserShortcutCombos(
          storage.get(<String>['videoShortcutKeys'])['videoShortcutKeys'],
        )['copy-cue'],
        'Ctrl+Shift+KeyJ',
      );
      await writeWebBrowserShortcutCombo(
        storage,
        'copy-cue',
        'Ctrl+Shift+KeyZ',
      );
      expect(storage.get(<String>['videoShortcutKeys']), isEmpty);
    });
  });
}

class _MemoryPrefs implements PrefStore {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices());

  @override
  Locale get appLocale => const Locale('en', 'US');
}
