// 拍板 1CJ-08rDtS（选 b）：「已删除的笔记」页。单条恢复与撤销、多选恢复、永久删除要先确认；MD3 与 Apple 各 pump 一次。
// 数据库读写一律放 tester.runAsync。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deleted_notes_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_retained_copy.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';

Future<T> _io<T>(WidgetTester tester, Future<T> Function() body) async =>
    (await tester.runAsync(body)) as T;

Finder _key(String id) => find.byKey(ValueKey<String>('srs-trash-$id'));

Future<void> _until(
  WidgetTester tester,
  bool Function() done,
  String what,
) async {
  // 对话框与行的进出场要推进时钟才走完。
  await pumpRealUntil(
    tester,
    done,
    what: what,
    pumpStep: const Duration(milliseconds: 50),
  );
  await tester.pump(const Duration(seconds: 1));
}

/// 三条笔记，前两条已删除。
Future<(FushiDatabase, SrsDbStore, List<String>)> _open(WidgetTester tester) =>
    _io(tester, () async {
      final (FushiDatabase db, SrsDbStore s) = await openSrsTestStore();
      final List<String> notes = <String>[
        for (final String w in <String>['猫', '犬', '鳥'])
          await s.createNote(
            noteTypeId: s.lapisNoteTypeId,
            fieldsById: <String, String>{
              srsLapisFieldId(kSrsTestProfile, 'Expression'): w,
            },
          ),
      ];
      await s.deleteNote(notes[0]);
      await s.deleteNote(notes[1]);
      return (db, s, notes);
    });

Future<void> _pump(
  WidgetTester tester,
  SrsDbStore store, {
  required bool apple,
}) async {
  tester.view.physicalSize = const Size(1100, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => AppModel(testPlatformServices())),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsMediaStoreProvider.overrideWith((Ref ref) async => null),
        srsRetainedCopyProvider.overrideWith((Ref ref) async => null),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: const SrsDeletedNotesPage(),
        ),
      ),
    ),
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';
    testWidgets('[$ds] 单条恢复、撤销、多选恢复；永久删除先确认，取消不动', (WidgetTester tester) async {
      final (FushiDatabase db, SrsDbStore s, List<String> notes) = await _open(
        tester,
      );
      bool shown(String id) => _key(id).evaluate().isNotEmpty;
      Future<int?> deletedAt(int i) async =>
          (await _io(tester, () => s.note(notes[i])))?.deletedAt;

      await _pump(tester, s, apple: apple);
      await _until(tester, () => shown(notes[0]), 'list');
      expect(shown(notes[1]), isTrue);
      expect(shown(notes[2]), isFalse, reason: '没删除的不列');
      expect(find.text('猫'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 单条恢复 → 行消失、可撤销 → 撤销后回到清单。
      await tester.tap(_key('restore-${notes[0]}'));
      await _until(tester, () => !shown(notes[0]), 'restored');
      expect(await deletedAt(0), isNull);
      expect(_key('undo').hitTestable(), findsOneWidget);
      await tester.tap(_key('undo'));
      await _until(tester, () => shown(notes[0]), 'undone');
      expect(await deletedAt(0), isNotNull);

      // 选中一条永久删除：取消不动，确认后清掉，只剩另一条。
      await tester.tap(_key('select-${notes[0]}'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_key('purge-selected'));
      final Finder title = find.text(t.srs_trash_purge_title(n: 1));
      await _until(tester, () => title.evaluate().isNotEmpty, 'confirm');
      await tester.tap(find.text(t.dialog_cancel));
      await _until(tester, () => title.evaluate().isEmpty, 'cancelled');
      expect(shown(notes[0]), isTrue);
      await tester.tap(_key('purge-selected'));
      await _until(tester, () => title.evaluate().isNotEmpty, 'confirm again');
      await tester.tap(find.text(t.srs_trash_purge).last);
      await _until(tester, () => !shown(notes[0]), 'purged');
      expect(
        (await _io(tester, () => s.trash())).entries.single.noteId,
        notes[1],
      );

      // 全选恢复 → 空态说明保留多久。
      await tester.tap(_key('select-all'));
      // 都已经读进来了：不等真的读写（不进 runAsync），按钮当场就能点。
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(shown('restore-selected'), isTrue);
      await tester.tap(_key('restore-selected'));
      await _until(
        tester,
        () => find.text(t.srs_trash_empty).evaluate().isNotEmpty,
        'empty',
      );
      expect(await deletedAt(1), isNull);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await _io(tester, db.close);
    });
  }
}
