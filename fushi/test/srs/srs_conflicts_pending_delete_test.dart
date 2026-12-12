// 拍板 d6njR3G6zE：冲突中心「等你决定的笔记」里「一台设备删除了这条笔记，另一台设备同时修改了它」的条目能批量处理
// （全部保留 = 恢复笔记；全部以删除为准 = 二次确认后删除），标题不再显示「—」（排序字段为空时退到笔记内容）。
// 新代把与修改并发的删除扣住（冲突中心另一节「扣住的删除」），这类条目只来自带旧戳的记录（v2 同步之前的事件，迁移 /
// 旧备份读入进来的），夹具从旧备份读入造（`srsWriteLegacyConcurrentEvents`）；两台设备各改同一字段、再被看过两边的
// 设备删掉的笔记不在这里（BUG-5881，内核判据）。MD3 与 Apple 两套设计系统各 pump 一次；数据库读写一律放 tester.runAsync。
import 'dart:io';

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
import 'package:fushi_srs/fushi_srs.dart' show SrsEntityKind, SrsFieldKeys;
import 'package:material_ui/material_ui.dart';

import '../../../packages/fushi_engine/test/srs/support/srs_legacy_fixtures.dart';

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

/// [n] 条笔记（排序字段 Expression 为空）由 A 制好，导出成 v1 事件，再加两台旧设备各一条互不相见的修改：一台改例句、
/// 一台删除；读进一台新设备 B → B 上每条都是「已删除 + 待裁决」，缓存行的排序字段为空。
Future<(List<FushiDatabase>, SrsDbStore, List<String>)> _open(
  WidgetTester tester,
  int n,
) => _io(tester, () async {
  final (FushiDatabase dbA, SrsDbStore a) = await openSrsTestStore(
    deviceId: 'a',
  );
  final List<String> notes = <String>[
    for (int i = 0; i < n; i++)
      await a.createNote(
        noteTypeId: a.lapisNoteTypeId,
        fieldsById: <String, String>{_expression: ''},
      ),
  ];
  final Directory tmp = await Directory.systemTemp.createTemp(
    'fushi_pending_delete_',
  );
  addTearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄晚释放：留给系统清理。
    }
  });
  final File jsonl = File('${tmp.path}/legacy_events.jsonl');
  final int now = a.now().$1;
  await srsWriteLegacyConcurrentEvents(
    a.core,
    kSrsTestProfile,
    jsonl,
    <String, List<(SrsEntityKind, String, String, Object?)>>{
      'legacy-edit': <(SrsEntityKind, String, String, Object?)>[
        for (int i = 0; i < n; i++)
          (
            SrsEntityKind.note,
            notes[i],
            SrsFieldKeys.noteField(_sentence),
            'A 猫$i',
          ),
      ],
      'legacy-delete': <(SrsEntityKind, String, String, Object?)>[
        for (final String id in notes)
          (SrsEntityKind.note, id, SrsFieldKeys.deleted, now),
      ],
    },
    nowMs: now,
  );
  final (FushiDatabase dbB, SrsDbStore b) = await openSrsTestStore(
    deviceId: 'b',
  );
  final Directory scratch = Directory('${tmp.path}/scratch')..createSync();
  await b.sync2LegacyEventsImport(
    path: jsonl.path,
    scratch: scratch.path,
    backupProfile: kSrsTestProfile,
    confirmed: true,
  );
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
    testWidgets('[$ds] 全选再排除一条：只裁决选中项，撤销只影响本次写入', (WidgetTester tester) async {
      final (List<FushiDatabase> dbs, SrsDbStore b, List<String> notes) =
          await _open(tester, 2);
      await _pump(tester, b, apple: apple);
      Finder control(String id) =>
          find.byKey(ValueKey<String>('srs-pending-$id'));
      await _pumpUntil(tester, control('select-all'));
      await tester.tap(control('select-all'));
      await _pumpUntil(tester, control('keep'));
      await tester.tap(control('select-${notes.last}'));
      await tester.pump();
      await tester.tap(control('keep'));
      await _pumpUntil(tester, control('undo'));
      expect((await _io(tester, () => b.note(notes.first)))!.deletedAt, isNull);
      expect((await _io(tester, b.notesPendingDecision)).single.id, notes.last);
      expect(
        control('undo').hitTestable(),
        findsOneWidget,
        reason: '撤销按钮不能被浮动页头遮住',
      );
      await tester.tap(control('undo'));
      await pumpRealUntil(
        tester,
        () => control('undo').evaluate().isEmpty,
        what: 'undo pending',
      );
      expect(
        (await _io(tester, () => b.note(notes.first)))!.deletedAt,
        isNotNull,
      );
      expect((await _io(tester, b.notesPendingDecision)).single.id, notes.last);
      await _close(tester, dbs);
    });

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
      expect(find.text('A 猫0'), findsOneWidget);
      expect(find.text('A 猫1'), findsOneWidget);
      expect(find.text(t.srs_note_delete_conflict), findsNWidgets(2));

      await _bulk(tester, t.srs_conflicts_bulk_pending_delete_apply(n: 2));
      // 以删除为准不可逆：二次确认，确认框正文就是所选那一项。
      expect(
        find.text(t.srs_conflicts_bulk_confirm_title(n: 2)),
        findsOneWidget,
      );
      await tester.tap(find.text(t.dialog_ok));
      await _pumpUntil(tester, find.text(t.srs_conflicts_empty));
      expect(
        find.byKey(const ValueKey<String>('srs-pending-undo')).hitTestable(),
        findsOneWidget,
        reason: '处理完全部条目后撤销仍可用',
      );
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
    await _pumpUntil(tester, find.text(t.srs_conflicts_empty));
    expect(await _io(tester, b.notesPendingDecision), isEmpty);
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
