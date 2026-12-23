import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_content_language_action.dart';
import 'package:fushi/src/media/collections/collection_context_dialog.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart'
    show DialogListAction;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// 合集菜单「内容语言」：设整部作品的默认语言，再打开勾着它，选「自动」清掉。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('合集菜单设 / 清作品默认语言', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int id = await db.createMediaCollection('S');
    final MediaCollectionRow collection = (await db.getMediaCollectionById(
      id,
    ))!;
    int changed = 0;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext ctx) => TextButton(
                onPressed: () => showCollectionContextDialog(
                  context: ctx,
                  db: db,
                  collection: collection,
                  onOpenDetail: () {},
                  onChanged: () {},
                  extraListActions: <DialogListAction>[
                    DialogListAction(
                      label: t.book_language_action,
                      icon: Icons.translate,
                      onPressed: () => pickCollectionContentLanguage(
                        context: ctx,
                        db: db,
                        collectionId: collection.id,
                        onChanged: () => changed++,
                      ),
                    ),
                  ],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> pick(String label) async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(t.book_language_action));
      await tester.tap(find.text(t.book_language_action));
      await tester.pumpAndSettle();
      expect(
        find.text(t.collection_content_language_description),
        findsOneWidget,
      );
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await pick('日本語 (ja)');
    expect((await db.getMediaCollectionById(id))!.contentLanguage, 'ja');
    await pick(t.dict_language_auto);
    final MediaCollectionRow cleared = (await db.getMediaCollectionById(id))!;
    expect(cleared.contentLanguage, isNull);
    expect(cleared.contentLanguageUpdatedAt, isNotNull);
    expect(changed, 2);
  });

  testWidgets('批量：取消不写也不收尾；所选当前值一致时勾着它；写完报数', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int id = await db.createMediaCollection('S');
    await db.updateMediaCollectionContentLanguage(id, 'ja');
    String? item = 'ja';
    int done = 0;
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navKey;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navKey,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext ctx) => TextButton(
                onPressed: () => showBatchContentLanguagePicker(
                  context: ctx,
                  db: db,
                  collectionIds: <int>[id],
                  items: <BatchContentLanguageItem>[
                    (
                      read: () async => item,
                      write: (String? tag) async => item = tag,
                    ),
                  ],
                  onDone: () => done++,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> open() async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(
      tester
          .widget<FushiListItem>(
            find.ancestor(
              of: find.text('日本語 (ja)'),
              matching: find.byType(FushiListItem),
            ),
          )
          .selected,
      isTrue,
    );
    await tester.ensureVisible(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(item, 'ja');
    expect(done, 0);

    await open();
    await tester.ensureVisible(find.text('한국어 (ko)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('한국어 (ko)'));
    await tester.pumpAndSettle();
    expect(item, 'ko');
    expect((await db.getMediaCollectionById(id))!.contentLanguage, 'ko');
    expect(done, 1);
    expect(find.text(t.book_language_batch_done(n: 2)), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
