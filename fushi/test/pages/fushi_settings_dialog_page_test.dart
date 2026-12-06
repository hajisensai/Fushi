import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/fushi_settings_page.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/memory_prefs.dart';

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets('reader settings dialog fits a compact desktop window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 420);
    addTearDown(tester.view.reset);

    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final ThemeNotifier themeNotifier =
        ThemeNotifier(db, () => const TextTheme())
          ..loadFromPrefsSnapshot(<String, String>{
            'design_system': PrefCodec.encode('material'),
            'app_theme_key': PrefCodec.encode('system-theme'),
            'brightness_mode': PrefCodec.encode('system'),
            'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
          });
    // 阅读器快捷设置里已有在 visible/value 里读偏好的条目（查词瞬时滚动步长），
    // 生产路径对话框只在 initialise() 之后打开、偏好必已就绪；夹具同样装上。
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final Directory tmpDir = Directory.systemTemp.createTempSync(
      'fushi_settings_dialog_',
    );
    final AppModel appModel = _SettingsDialogTestAppModel()
      ..themeNotifier = themeNotifier
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tmpDir,
      );
    addTearDown(() async {
      themeNotifier.dispose();
      await db.close();
      tmpDir.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: const FushiSettingsDialogPage(),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    // 弹窗标题必须可见。正文里阅读器按钮布局编辑器的「设置」芯片同文案，但在
    // 360x420 的视口外（只在 ListView 缓存区里建出来），所以按可命中过滤。
    expect(find.text(t.reader_settings_section).hitTestable(), findsOneWidget);
    expect(find.text(t.dialog_close), findsOneWidget);
  });
}

class _SettingsDialogTestAppModel extends AppModel {
  _SettingsDialogTestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _SettingsDialogTestAppModelTheme();
  }

  double _popupMaxWidth = 400;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _SettingsDialogTestAppModelPrefs
            ? prefsRepo
            : _SettingsDialogTestAppModelPrefs(prefsRepo, this),
      );
}

/// [_SettingsDialogTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _SettingsDialogTestAppModelPrefs extends PreferencesRepository {
  _SettingsDialogTestAppModelPrefs(super.base, this._app) : super.sharing();

  final _SettingsDialogTestAppModel _app;

  @override
  double get popupMaxWidth => _app._popupMaxWidth;

  @override
  double get dictionaryFontSize => 16;

  @override
  void setPopupMaxWidth(double width) {
    _app._popupMaxWidth = width;
  }

  // 阅读器底栏反转开关（reader 快捷面板里）读 appModel；本 double 未初始化
  // prefsRepo，故显式后备，避免渲染该开关时 prefsRepo 空指针。
  @override
  bool get reverseReaderBottomBar => false;

  // 2026-09-13 阅读器 chrome 重做：快捷面板里多了按钮布局编辑器，同样读 prefsRepo。
  @override
  ReaderControlLayout get readerControlLayout => ReaderControlLayout.defaults;
}

/// [_SettingsDialogTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _SettingsDialogTestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}
