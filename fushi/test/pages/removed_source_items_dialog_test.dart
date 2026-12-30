// 来源页「已移除的条目」（反馈 XuYRmdvJOi）：菜单里有入口；对话框列出移除过的条目，单条恢复
// 与全部恢复都撤掉标记。Material 与 Apple 两套各跑一遍。
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/media_sources_view.dart';
import 'package:fushi/src/pages/implementations/removed_source_items_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

void main() {
  late FushiDatabase db;
  late int source;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    source = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Books',
        mediaKind: 'book',
        rootPath: '/nowhere/Books',
        createdAt: 1,
      ),
    );
    for (final String rel in <String>['a.epub', 'b.epub', 'c.epub']) {
      await db
          .into(db.sourceEntries)
          .insert(
            SourceEntriesCompanion.insert(
              sourceId: source,
              relPath: rel,
              entryRole: kSourceEntryDismissedRole,
              mediaType: 'book',
              mediaUid: Value<String?>(rel),
              firstMissingAt: const Value<int?>(5),
            ),
          );
    }
  });
  tearDown(() => db.close());

  final TargetPlatformVariant platforms = TargetPlatformVariant(
    <TargetPlatform>{TargetPlatform.android, TargetPlatform.iOS},
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('单条恢复、全部恢复', (WidgetTester tester) async {
    bool? restored;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => unawaited(
                showRemovedSourceItemsDialog(
                  context: context,
                  database: db,
                  sourceId: source,
                ).then((bool v) => restored = v),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(find.text(t.media_source_removed_description), findsOneWidget);
    expect(find.text('a'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('media-source-removed-restore-a.epub')),
    );
    await settle(tester);
    expect(find.text('a'), findsNothing);
    expect(await db.dismissedSourceEntries(source), hasLength(2));

    await tester.tap(find.text(t.media_source_removed_restore_all));
    await settle(tester);
    expect(find.text(t.media_source_removed_empty), findsOneWidget);
    expect(await db.dismissedSourceEntries(source), isEmpty);

    await tester.tap(find.text(t.dialog_close));
    await settle(tester);
    expect(restored, isTrue);
  }, variant: platforms);

  testWidgets('来源行菜单里有入口', (WidgetTester tester) async {
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(420, 800)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: MediaSourcesView(kind: SourceLibraryKind.book),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(ValueKey<String>('media_source_menu_$source')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('media_source_removed_items_$source')),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey<String>('media-source-removed-dialog')),
      findsOneWidget,
    );
  }, variant: platforms);
}
