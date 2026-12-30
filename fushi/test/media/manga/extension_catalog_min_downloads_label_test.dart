import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-3140：扩展页「最低下载量」筛选的首档（门槛 0 = 不筛）借用了语言筛选的
/// `mihon_extension_language_all`，显示成「全部语言」。首档必须是下载量自己的
/// 「不限」（`mihon_extension_min_downloads_any`）。
void main() {
  for (final AppLocale locale in <AppLocale>[AppLocale.en, AppLocale.zhCn]) {
    testWidgets('最低下载量首档显示「不限」而不是「全部语言」（${locale.languageTag}）', (
      WidgetTester tester,
    ) async {
      LocaleSettings.setLocale(locale);
      final Directory root = Directory.systemTemp.createTempSync(
        'fushi-min-downloads-',
      );
      final FushiDatabase database = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final MihonManager manager = MihonManager(
        database: database,
        rootDirectory: root,
        runtime: _StubRuntime(),
      );
      addTearDown(() async {
        manager.dispose();
        await database.close();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await database.upsertMangaExtensionStore(
          MangaExtensionStoresCompanion.insert(
            indexUrl: 'https://repo.example/index.json',
            name: 'Repo',
            format: MihonStoreFormat.currentJson.name,
            signingKey: const Value<String?>('aabb'),
          ),
        );
        await manager.ensureLocalReady();
      });
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: MihonExtensionsPage(manager: manager)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('mihon_extension_min_downloads')),
      );
      await tester.pumpAndSettle();
      final Finder any = find.byKey(
        const ValueKey<String>('mihon_extension_min_downloads_0'),
      );
      expect(
        find.descendant(
          of: any,
          matching: find.text(t.mihon_extension_min_downloads_any),
        ),
        findsOneWidget,
      );
      expect(find.text('≥ 50'), findsOneWidget);
    });
  }
}

class _StubRuntime extends Fake implements MihonRuntime {
  @override
  Future<void> dispose() async {}
}
