import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import 'test_platform_services.dart';
import 'theme_fixture.dart';

/// 阅读设置面板测试的宿主：内存库、真实偏好仓库与主题服务、真实 [ReaderSettings]，
/// 装配与生产根作用域同形。
Future<void> pumpReaderSettingsHost(
  WidgetTester tester, {
  required Widget Function(BuildContext context, WidgetRef ref) builder,
  Size surface = const Size(460, 1400),
  List<ThemeExtension<dynamic>> extensions = const <ThemeExtension<dynamic>>[],
  double textScale = 1,
}) async {
  await tester.binding.setSurfaceSize(surface);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('light'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  await tester.runAsync(prefsRepo.loadFromDb);
  final Directory dir = Directory.systemTemp.createTempSync('fushi_rsp_');
  final AppModel model = AppModel(testPlatformServices())
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: dir)
    ..wireDatabaseForTesting(db)
    ..themeNotifier = theme;
  final ReaderSettings? previous = ReaderFushiSource.readerSettings;
  ReaderFushiSource.readerSettings = ReaderSettings(db)
    ..applyPrefsSnapshot(const <String, String>{});
  MediaSource.setDatabase(db);
  addTearDown(() async {
    ReaderFushiSource.readerSettings = previous;
    MediaSource.clearDatabase(db);
    theme.dispose();
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        platformServicesProvider.overrideWithValue(testPlatformServices()),
        appProvider.overrideWith((Ref ref) => model),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true, extensions: extensions),
        builder: (BuildContext context, Widget? child) =>
            LegacyDesignCompatibility(
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
            ),
        home: Scaffold(
          body: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) =>
                builder(context, ref),
          ),
        ),
      ),
    ),
  );
}
