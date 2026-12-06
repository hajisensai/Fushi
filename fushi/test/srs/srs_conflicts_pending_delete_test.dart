// 拍板 d6njR3G6zE：冲突中心「等你决定的笔记」里「一台设备删除了这条笔记，另一台设备同时修改了它」的条目能批量处理
// （全部保留 = 恢复笔记；全部以删除为准 = 二次确认后删除，遗留的字段冲突一并落定），标题不再显示「—」（排序字段为空时
// 退到笔记内容）。两台真实 v2 副本经内存位置同步；MD3 与 Apple 两套设计系统各 pump 一次；数据库读写一律放 tester.runAsync。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/srs/srs_conflicts_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_conflict_resolve.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';

Future<T> _io<T>(WidgetTester tester, Future<T> Function() body) async =>
    (await tester.runAsync(body)) as T;

Future<void> _settle(WidgetTester tester, {int rounds = 20}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 等 [finder] 出现：只看界面状态（数据库读写在真实 IO 上，经 [pumpRealUntil] 让出），
/// 不按轮数封顶；出现后再冲几轮尾活。
Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  await pumpRealUntil(
    tester,
    () => finder.evaluate().isNotEmpty,
    what: 'waiting for $finder',
    realStep: const Duration(milliseconds: 20),
    pumpStep: const Duration(milliseconds: 50),
  );
  await _settle(tester, rounds: 4);
}

final String _expression = srsLapisFieldId(kSrsTestProfile, 'Expression');
final String _sentence = srsLapisFieldId(kSrsTestProfile, 'Sentence');

/// 两台设备、[n] 条笔记（排序字段 Expression 为空）：两边离线各改一次例句（字段冲突），同步后 B 把它们删掉 → B 上每条
/// 都是「已删除 + 待裁决」，缓存行的排序字段为空。
Future<(List<FushiDatabase>, SrsDbStore, List<String>)> _open(
  WidgetTester tester,
  int n,
) => _io(tester, () async {
  final (FushiDatabase dbA, SrsDbStore a) = await openSrsTestStore(
    deviceId: 'a',
  );
  final (FushiDatabase dbB, SrsDbStore b) = await openSrsTestStore(
    deviceId: 'b',
  );
  final SrsMemoryLocationStore location = SrsMemoryLocationStore();
  Future<void> syncAll() async {
    for (int r = 0; r < 2; r++) {
      for (final SrsDbStore s in <SrsDbStore>[a, b]) {
        await srsSync2Round(
          host: s,
          location: location,
          locationId: 'test',
          nowMs: () => s.now().$1,
        );
      }
    }
  }

  final List<String> notes = <String>[
    for (int i = 0; i < n; i++)
      await a.createNote(
        noteTypeId: a.lapisNoteTypeId,
        fieldsById: <String, String>{_expression: ''},
      ),
  ];
  await syncAll();
  for (int i = 0; i < n; i++) {
    await a.updateNote(
      notes[i],
      fieldsById: <String, String>{_sentence: 'A 猫$i'},
    );
    await b.updateNote(
      notes[i],
      fieldsById: <String, String>{_sentence: 'B 猫$i'},
    );
  }
  await syncAll();
  for (final String id in notes) {
    await b.deleteNote(id);
  }
  return (<FushiDatabase>[dbA, dbB], b, notes);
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
          home: const SrsConflictsPage(),
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _close(WidgetTester tester, List<FushiDatabase> dbs) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  await _io(tester, () async {
    for (final FushiDatabase db in dbs) {
      await db.close();
    }
  });
}

/// 打开「批量处理」，点 [label] 那一项。
Future<void> _bulk(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const ValueKey<String>('srs_conflicts_bulk')));
  await _pumpUntil(tester, find.text(label));
  await tester.tap(find.text(label));
  await _settle(tester, rounds: 6);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';
    testWidgets('[$ds] 一台删除、一台修改：标题取笔记内容；全部以删除为准要再确认，确认后清空', (
      WidgetTester tester,
    ) async {
      final (List<FushiDatabase> dbs, SrsDbStore b, List<String> notes) =
          await _open(tester, 2);
      final List<SrsNoteCacheRow> before = await _io(
        tester,
        b.notesPendingDecision,
      );
      expect(before, hasLength(2), reason: '前提：两条都待裁决');
      expect(before.every(srsIsNoteDeleteConflict), isTrue);
      expect(before.map((SrsNoteCacheRow r) => r.sortField), everyElement(''));

      await _pump(tester, b, apple: apple);
      await _pumpUntil(tester, find.text(t.srs_conflicts_pending_notes));
      expect(find.text('—'), findsNothing, reason: '排序字段为空也不显示「—」');
      expect(find.textContaining(RegExp(r'^[AB] 猫0$')), findsOneWidget);
      expect(find.textContaining(RegExp(r'^[AB] 猫1$')), findsOneWidget);
      expect(find.text(t.srs_note_delete_conflict), findsNWidgets(2));

      await _bulk(tester, t.srs_conflicts_bulk_pending_delete_apply(n: 2));
      // 以删除为准不可逆：二次确认，确认框正文就是所选那一项。
      expect(
        find.text(t.srs_conflicts_bulk_confirm_title(n: 2)),
        findsOneWidget,
      );
      await tester.tap(find.text(t.dialog_ok));
      await _pumpUntil(tester, find.text(t.srs_conflicts_empty));
      expect(await _io(tester, b.notesPendingDecision), isEmpty);
      for (final String id in notes) {
        expect((await _io(tester, () => b.note(id)))!.deletedAt, isNotNull);
      }
      await _close(tester, dbs);
    });
  }

  testWidgets('[MD3] 全部保留：不弹确认、恢复笔记，卡片重新可见', (WidgetTester tester) async {
    final (List<FushiDatabase> dbs, SrsDbStore b, List<String> notes) =
        await _open(tester, 2);
    await _pump(tester, b, apple: false);
    await _pumpUntil(tester, find.text(t.srs_conflicts_pending_notes));
    await _bulk(tester, t.srs_conflicts_bulk_pending_delete_keep(n: 2));
    expect(find.text(t.srs_conflicts_bulk_confirm_title(n: 2)), findsNothing);
    await _pumpUntil(tester, find.text(t.srs_note_field_conflict));
    expect(find.text(t.srs_note_delete_conflict), findsNothing);
    for (final String id in notes) {
      expect((await _io(tester, () => b.note(id)))!.deletedAt, isNull);
      expect(
        (await _io(tester, () => b.cardsOfNote(id))).first.hidden,
        isFalse,
      );
    }
    await _close(tester, dbs);
  });
}
