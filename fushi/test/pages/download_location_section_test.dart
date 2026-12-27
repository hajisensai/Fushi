/// 「下载位置」分组跟着 torrent 设置区改的后端 / 分类重建：两区是并列的 const 兄弟，
/// 谁也带不动谁。
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

class _DownloadCenter extends DownloadCenterHost {
  _DownloadCenter(super.context, this._root);

  final String _root;

  @override
  bool get supportsEmbeddedTorrent => true;

  @override
  String get downloadSaveRoot => _root;

  @override
  Future<DownloadLayout> currentDownloadLayout() async =>
      DownloadLayout(root: _root, legacyRoots: const <String>[]);
}

class _AppModel extends AppModel {
  _AppModel(this._root) : super(testPlatformServices());

  final String _root;

  @override
  DownloadCenterHost createDownloadCenter() => _DownloadCenter(this, _root);
}

void main() {
  testWidgets('改下载后端 / 分类后 torrent 那行的有无与路径当场跟上', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'fushi_download_location',
    );
    const MethodChannel pathProvider = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProvider,
      (MethodCall call) async => root.path,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProvider,
        null,
      );
      root.deleteSync(recursive: true);
    });
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setQbConnectionConfig(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendEmbedded,
        category: 'cat-a',
      ),
    );
    final AppModel appModel = _AppModel(root.path)
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: TranslationProvider(
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: DownloadLocationSection()),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.download_location_domain_torrent), findsOneWidget);
    expect(find.textContaining('cat-a'), findsOneWidget);

    await appModel.downloadCenter.full.setQbConnectionConfig(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendEmbedded,
        category: 'cat-b',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('cat-b'), findsOneWidget);

    await appModel.downloadCenter.full.setQbConnectionConfig(
      const QbConnectionConfig(
        backend: QbConnectionConfig.backendQbittorrent,
        category: 'cat-b',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.download_location_domain_torrent), findsNothing);
  });
}
