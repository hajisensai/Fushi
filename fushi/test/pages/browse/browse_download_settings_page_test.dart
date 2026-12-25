import 'package:drift/drift.dart' hide isNull, Column;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/browse/browse_download_settings_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../helpers/memory_prefs.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_platform_services.dart';
import '../../helpers/theme_fixture.dart';
import '../../support/fake_qb_connection_config_pref.dart';
import 'browse_shell_harness.dart';

class _App extends AppModel {
  _App() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _Prefs ? prefsRepo : _Prefs(prefsRepo),
      );
}

class _Prefs extends PreferencesRepository with FakeQbConnectionConfigPref {
  _Prefs(super.base) : super.sharing();

  @override
  QbConnectionConfig? get fakeQbConnectionConfig =>
      const QbConnectionConfig(backend: QbConnectionConfig.backendEmbedded);
}

/// 下载设置页：左侧分类 + 右侧一条滚动，三种外观宽窄都排得下、每个分类都在。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final BrowseSkin skin in BrowseSkin.values) {
    for (final Size size in <Size>[kBrowseWide, kBrowseNarrow]) {
      testWidgets('${skin.name} ${size.width.toInt()}：分类齐全，点分类滚到那一节', (
        WidgetTester tester,
      ) async {
        final FushiDatabase db = FushiDatabase.forTesting(
          DatabaseConnection(NativeDatabase.memory()),
        );
        final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme())
          ..loadFromPrefsSnapshot(<String, String>{
            'design_system': PrefCodec.encode('material'),
          });
        addTearDown(() async {
          theme.dispose();
          await db.close();
        });
        final _App app = _App()..themeNotifier = theme;
        await wireMemoryPrefs(app, tester: tester, db: db);
        await pumpBrowseShell(
          tester,
          ProviderScope(
            overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
            child: withShortcutScope(const BrowseDownloadSettingsPage()),
          ),
          skin: skin,
          size: size,
        );
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);

        for (final DownloadSettingsCategory category
            in DownloadSettingsCategory.values) {
          expect(
            find.byKey(
              ValueKey<String>('download-settings-${category.name}'),
              skipOffstage: false,
            ),
            findsOneWidget,
            reason: category.name,
          );
        }

        // Apple 的分类是分段，段上没有逐项 key（分段由 browse_rail_test 覆盖）。
        if (skin != BrowseSkin.apple) {
          final Finder location = find.byKey(
            const ValueKey<String>('download-settings-location'),
            skipOffstage: false,
          );
          final double before = tester.getTopLeft(location).dy;
          // 窄屏的分类是一条横滑，先滑到那一项。
          final Finder item = find.byKey(
            const ValueKey<String>('browse-download-settings-rail-location'),
          );
          await tester.ensureVisible(item);
          await tester.pump();
          await tester.tap(item);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(tester.getTopLeft(location).dy, lessThan(before));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
