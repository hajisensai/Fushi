// BUG-6013：成批动作不再整批物化笔记。
//
// 机制：`SrsCollection.notes(ids)` 以前按块读、却把每块收进同一张表，任意大的选区一次收齐全部笔记视图（每条
// 字段正文 + 整段修改记录，几十 KB）——浏览器全选一万多条删除 / 改标签（撤销录制）、批量改字段 / 查找替换、删字段
// 前的计数、导出、文本导入、AnkiConnect 批量动作都这样，内存涨到几 GB。修后 `notes()` 只收一块
// （SrsNoteIdChunk，至多 kSrsNoteViewsMax 个 ID，只能由 split / one 得到——整个选区一次物化在类型上写不出来），成批
// 读者走 `forEachNoteViews`（按块、用完即丢）或 `noteStates`（只读笔记缓存行）。
//
// 这里在跨过一块的选区（kSrsNoteViewsMax + 37 条笔记）上跑每个成批动作，钉住 Dart 侧单次物化的笔记数
// （srsDebugMaxNotesPerRead）：只要标签 / 删除 / 类型的路径为 0，要正文的路径不超过一块；结果照旧正确。
import 'dart:io';
import 'dart:math';

import 'package:fushi_anki/fushi_anki_core.dart' show CardType;
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_handler.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/apkg/srs_import_report.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_batch_edit.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/text/srs_text_import.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine;
import 'support/srs_test_storage.dart';

const String kUid = '01928c3e-0000-7000-8000-0000000b5651';

/// 跨过 `notes()` 一块的选区。
const int kNotes = kSrsNoteViewsMax + 37;

late Directory _tmp;

Future<SrsDbStore> _open() async {
  _tmp = Directory.systemTemp.createTempSync('srs_5651_');
  final Directory tmp = _tmp;
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄晚释放。
    }
  });
  final TestSrs srs = openTestSrsIn(tmp.path);
  int t = 1780272000000;
  return SrsDbStore.open(
    core: srs.core,
    profileUid: kUid,
    deviceId: 'dev',
    engine: const FakeFsrsEngine(),
    trustedClock: SrsTrustedClock(
      wallClockMs: () => t++,
      bootClockMs: () => 1780272000000,
    ),
    fallbackRolloverHour: () => 4,
  );
}

void main() {
  late SrsDbStore s;
  late SrsNoteTypeView lapis;
  late List<String> ids;
  late String expression;
  late String meaning;

  /// 跑 [body]，返回其间单次 `notes()` 物化的最多笔记数。
  Future<int> maxRead(Future<void> Function() body) async {
    srsDebugMaxNotesPerRead = 0;
    await body();
    return srsDebugMaxNotesPerRead;
  }

  Future<List<String>> cardIds() async => <String>[
    for (final List<SrsCardCacheRow> cs in (await s.cardsOfNotes(ids)).values)
      for (final SrsCardCacheRow c in cs) c.id,
  ];

  setUp(() async {
    s = await _open();
    lapis = (await s.noteType(s.lapisNoteTypeId))!;
    expression = srsFieldByName(lapis, 'Expression')!.id;
    meaning = srsFieldByName(lapis, 'MainDefinition')!.id;
    for (int i = 0; i < kNotes; i += 100) {
      await s.importDrafts(<SrsEventDraft>[
        for (int j = i; j < min(i + 100, kNotes); j++)
          ...s.newNoteDrafts(
            noteTypeId: lapis.id,
            fieldsById: <String, String>{
              expression: '語$j',
              // 一半笔记的释义有内容（删字段前的计数）。
              if (j.isEven) meaning: '意味 $j',
            },
            guid: 'b-$j',
            tags: <String>['keep', 'old'],
          ),
      ]);
    }
    ids = await s.noteIdsOfType(lapis.id);
    expect(ids, hasLength(kNotes));
  });

  test(
    'notes() 只收一块：split 去重保序切成至多 kSrsNoteViewsMax 的块；forEachNoteViews 按块读完整个选区',
    () async {
      final List<SrsNoteIdChunk> chunks = SrsNoteIdChunk.split(<String>[
        ...ids,
        ids.first,
      ]);
      expect(
        <int>[for (final SrsNoteIdChunk c in chunks) c.ids.length],
        <int>[kSrsNoteViewsMax, kNotes - kSrsNoteViewsMax],
      );
      expect(<String>[for (final SrsNoteIdChunk c in chunks) ...c.ids], ids);
      expect(SrsNoteIdChunk.split(const <String>[]), isEmpty);
      expect(
        SrsNoteIdChunk.split(ids, size: 7).map((SrsNoteIdChunk c) => c.ids),
        everyElement(hasLength(lessThanOrEqualTo(7))),
      );
      expect(
        () => SrsNoteIdChunk.split(ids, size: kSrsNoteViewsMax + 1),
        throwsRangeError,
      );
      expect(() => SrsNoteIdChunk.split(ids, size: 0), throwsRangeError);
      expect(() => chunks.first.ids.add('x'), throwsUnsupportedError);
      expect(
        await maxRead(() async {
          final Map<String, SrsNoteView?> first = await s.notes(chunks.first);
          expect(first.keys, chunks.first.ids);
        }),
        kSrsNoteViewsMax,
      );
      expect(
        (await s.notes(SrsNoteIdChunk.one(ids.last)))[ids.last]?.id,
        ids.last,
      );
      final List<String> seen = <String>[];
      expect(
        await maxRead(
          () => s.forEachNoteViews(ids, (Map<String, SrsNoteView?> chunk) {
            expect(chunk.length, lessThanOrEqualTo(kSrsNoteViewsMax));
            seen.addAll(chunk.keys);
          }),
        ),
        kSrsNoteViewsMax,
      );
      expect(seen, ids);
    },
  );

  test('noteStates 与 notes() 同口径，不物化笔记；不存在的 ID 不出现', () async {
    final Map<String, SrsNoteState> states = <String, SrsNoteState>{};
    expect(
      await maxRead(() async => states.addAll(await s.noteStates(ids))),
      0,
    );
    expect(states.keys.toSet(), ids.toSet());
    // 没有缓存行的 ID 按身份记录对规范 ID；不存在的（没有身份记录）直接不出现，不为它读视图。
    expect(
      await maxRead(() async {
        expect(
          (await s.noteStates(<String>[...ids, 'no-such-note'])).keys.toSet(),
          ids.toSet(),
        );
      }),
      0,
    );
    await s.forEachNoteViews(ids, (Map<String, SrsNoteView?> chunk) {
      for (final MapEntry<String, SrsNoteView?> e in chunk.entries) {
        final SrsNoteView v = e.value!;
        final SrsNoteState st = states[e.key]!;
        expect(st.noteTypeId, v.noteTypeId);
        expect(st.tags, v.tags);
        expect(st.deletedAt, v.deletedAt);
        expect(st.createdAt, v.createdAt);
      }
    });
  });

  test('浏览器批量改标签 / 删除 / 卡片批量：录制撤销与撤销都不物化笔记', () async {
    late SrsBatchOutcome tags;
    expect(
      await maxRead(() async {
        tags = await srsBatchEditTags(
          s,
          ids,
          add: <String>['new'],
          remove: <String>['OLD'],
        );
      }),
      0,
    );
    expect(tags.changed, kNotes);
    expect(
      (await s.noteStates(
        ids,
      )).values.every((SrsNoteState n) => n.tags.join(' ') == 'keep new'),
      isTrue,
    );
    expect(await maxRead(() => tags.revert!(s)), 0);
    expect(
      (await s.noteStates(
        ids,
      )).values.every((SrsNoteState n) => n.tags.join(' ') == 'keep old'),
      isTrue,
    );

    final List<String> cards = await cardIds();
    expect(cards.length, greaterThanOrEqualTo(kNotes));
    for (final Future<SrsBatchOutcome> Function() batch
        in <Future<SrsBatchOutcome> Function()>[
          () => srsBatchSetSuspended(s, cards, suspended: true),
          () => srsBatchSetBuried(s, cards, buried: true),
          () => srsBatchSetFlag(s, cards, 3),
        ]) {
      late SrsBatchOutcome out;
      expect(await maxRead(() async => out = await batch()), 0);
      expect(out.changed, cards.length);
      expect(await maxRead(() => out.revert!(s)), 0);
    }
    expect(
      (await s.cardRows(cards)).every(
        (SrsCardCacheRow c) =>
            !c.suspended && c.buriedUntilDay == null && c.flag == 0,
      ),
      isTrue,
    );

    late SrsBatchOutcome deleted;
    expect(
      await maxRead(() async => deleted = await srsBatchDeleteNotes(s, ids)),
      0,
    );
    expect(deleted.changed, kNotes);
    expect(
      (await s.noteStates(
        ids,
      )).values.every((SrsNoteState n) => n.deletedAt != null),
      isTrue,
    );
    expect(await maxRead(() => deleted.revert!(s)), 0);
    expect(
      (await s.noteStates(
        ids,
      )).values.every((SrsNoteState n) => n.deletedAt == null),
      isTrue,
    );
  });

  test('批量设卡型 / 设字段 / 查找替换：按块读视图，结果与撤销照旧', () async {
    late SrsNoteFieldPlan plan;
    expect(
      await maxRead(
        () async => plan = await srsPlanCardType(s, ids, CardType.sentence),
      ),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
    expect(plan.noteCount, kNotes);
    final SrsNoteFieldApplied applied = await srsApplyNoteFieldPlan(s, plan);
    expect(applied.noteCount, kNotes);
    expect(applied.conflicts, 0);

    expect(
      await maxRead(
        () async =>
            plan = await srsPlanSetField(s, ids, 'MainDefinition', '新しい'),
      ),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
    expect(plan.noteCount, kNotes);
    await srsApplyNoteFieldPlan(s, plan);

    expect(
      await maxRead(
        () async => plan = await srsPlanFindReplace(
          s,
          ids,
          find: r'語(\d+)',
          replace: r'単語$1',
          regex: true,
        ),
      ),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
    expect(plan.noteCount, kNotes);
    final SrsNoteFieldApplied replaced = await srsApplyNoteFieldPlan(s, plan);
    expect(await maxRead(() => replaced.outcome.revert!(s)), 0);
    await s.forEachNoteViews(ids, (Map<String, SrsNoteView?> chunk) {
      for (final SrsNoteView? n in chunk.values) {
        expect(n!.field(expression), startsWith('語'));
        expect(n.field(meaning), '新しい');
      }
    });
  });

  test('删字段前的计数只读这一个字段键', () async {
    late int n;
    expect(
      await maxRead(
        () async => n = await s.notesWithFieldContent(lapis.id, meaning),
      ),
      0,
    );
    expect(n, (kNotes + 1) ~/ 2);
  });

  test('按词频重排的取卡只读点名的字段；Anki 包导出、捐赠预览按块读视图', () async {
    final String deckName = (await s.deckTree()).fullName(s.defaultDeckId);
    late List<SrsNewCardEntry> entries;
    expect(
      await maxRead(
        () async => entries = await s.newCardsInDeck(
          deckName,
          fieldsOf: (SrsNoteTypeView t) => <String, String?>{
            'Expression': expression,
            'Meaning': meaning,
            'None': null,
          },
        ),
      ),
      0,
    );
    expect(entries.map((SrsNewCardEntry e) => e.noteId).toSet(), ids.toSet());
    expect(entries.first.fields['Expression'], startsWith('語'));
    // 与物化视图逐条同值；没写过的字段、没有对应字段的角色都是空串。
    final Map<String, Map<String, String>> fieldsByNote =
        <String, Map<String, String>>{
          for (final SrsNewCardEntry e in entries) e.noteId: e.fields,
        };
    await s.forEachNoteViews(ids, (Map<String, SrsNoteView?> chunk) {
      for (final MapEntry<String, SrsNoteView?> e in chunk.entries) {
        expect(fieldsByNote[e.key], <String, String>{
          'Expression': e.value!.field(expression),
          'Meaning': e.value!.field(meaning),
          'None': '',
        });
      }
    });

    expect(
      await maxRead(
        () => exportAnkiPackageFile(
          store: s,
          file: File('${_tmp.path}/out.apkg'),
        ),
      ),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
    expect(File('${_tmp.path}/out.apkg').lengthSync(), greaterThan(0));

    expect(
      await maxRead(() => previewSrsDonation(store: s)),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
  });

  test('文本导入按 GUID 更新整个选区：不物化笔记', () async {
    final File f = File('${_tmp.path}/notes.txt');
    await f.writeAsString(
      <String>[for (int j = 0; j < kNotes; j++) '語$j\t更新 $j\tb-$j'].join('\n'),
    );
    final SrsTextFile file = await parseSrsTextFile(f.path);
    late SrsImportReport report;
    expect(
      await maxRead(
        () async => report = await runSrsTextImport(
          store: s,
          file: file,
          options: SrsTextImportOptions(
            noteTypeId: lapis.id,
            deckId: s.defaultDeckId,
            fieldColumns: const <int>[1, 2],
            guidColumn: 3,
          ),
        ),
      ),
      0,
    );
    expect(report.notesUpdated, kNotes);
    expect(report.notesAdded, 0);
  });

  test('AnkiConnect addTags / removeTags 不物化笔记，cardsInfo 按块读', () async {
    final SrsAnkiConnectHandler ac = SrsAnkiConnectHandler(
      store: () async => s,
      instanceId: 'inst',
    );
    final List<int> nums = <int>[
      for (final String id in ids) SrsIds.ankiNumericId(id),
    ];
    Future<Object?> call(String action, Map<String, Object?> params) async {
      final Map<String, Object?> r =
          await ac.handle(<String, Object?>{
                'action': action,
                'version': 6,
                'params': params,
              })
              as Map<String, Object?>;
      expect(r['error'], isNull);
      return r['result'];
    }

    expect(
      await maxRead(
        () => call('addTags', <String, Object?>{'notes': nums, 'tags': 'ac'}),
      ),
      0,
    );
    expect(
      (await s.noteStates(
        ids,
      )).values.every((SrsNoteState n) => n.tags.contains('ac')),
      isTrue,
    );
    expect(
      await maxRead(
        () =>
            call('removeTags', <String, Object?>{'notes': nums, 'tags': 'ac'}),
      ),
      0,
    );
    final List<int> cards = <int>[
      for (final String c in await cardIds()) SrsIds.ankiNumericId(c),
    ];
    late Object? info;
    expect(
      await maxRead(
        () async =>
            info = await call('cardsInfo', <String, Object?>{'cards': cards}),
      ),
      lessThanOrEqualTo(kSrsNoteViewsMax),
    );
    expect(info, hasLength(cards.length));
    expect(
      (info! as List<Object?>).every(
        (Object? c) => (c! as Map<Object?, Object?>)['cardId'] != null,
      ),
      isTrue,
    );
  });

  test('浏览页撤销栈至多 kSrsBatchUndoLimit 步（同 Anki），压满后丢最老的', () async {
    final SrsBatchUndoStack stack = SrsBatchUndoStack();
    final List<int> undone = <int>[];
    SrsBatchRevert step(int i) => (SrsCollection _) async {
      undone.add(i);
      return SrsBatchRevertResult.edits(SrsEditUndoResult.none);
    };
    stack.push(null);
    expect(stack.isEmpty, isTrue);
    for (int i = 0; i <= kSrsBatchUndoLimit; i++) {
      stack.push(step(i));
    }
    expect(stack.length, kSrsBatchUndoLimit);
    while (!stack.isEmpty) {
      await stack.pop()(s);
    }
    expect(undone, <int>[for (int i = kSrsBatchUndoLimit; i >= 1; i--) i]);
  });
}
