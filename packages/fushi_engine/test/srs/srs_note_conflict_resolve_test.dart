// BUG-5551（反馈 mvf7Wfz8Q-）：同一份 Anki 数据在两台设备各导入一次，一台读到了媒体、把引用改写成内容寻址名，
// 一台没读到、保留原名 → 每条带媒体的笔记都成了「两台设备同时改了这个字段」。这类伪冲突自动消解；真冲突不动；
// 另有「整批采用某一台设备的版本」与「一台设备删除、另一台同时修改」的整批裁决（拍板 d6njR3G6zE；BUG-5881：已删笔记
// 遗留的字段冲突不算待裁决，内核判据）。
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show SrsCardCacheRow, SrsNoteCacheRow;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_note_conflict_resolve.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'support/srs_fake_engine.dart';
import 'support/srs_legacy_fixtures.dart';
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-000000000001';

void main() {
  int t = DateTime.utc(2026, 11, 26, 12).millisecondsSinceEpoch;
  late SrsMemoryLocationStore loc;
  late Directory tmp;

  Future<SrsDbStore> device(String id) async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsTrustedClock clock = SrsTrustedClock(
      wallClockMs: () => t,
      bootClockMs: () => t,
    );
    return SrsDbStore.open(
      core: storage.core,
      profileUid: kProfile,
      deviceId: id,
      engine: const SrsFakeEngine(),
      trustedClock: clock,
    );
  }

  Future<void> syncAll(List<SrsDbStore> stores) async {
    for (int round = 0; round < 3; round++) {
      for (final SrsDbStore s in stores) {
        await srsSync2Round(
          host: s,
          location: loc,
          locationId: 'test',
          nowMs: () => t,
        );
      }
    }
  }

  SrsMediaStore mediaOf(String device) =>
      SrsMediaStore(Directory('${tmp.path}/$device'));

  final String sentence = srsLapisFieldId(kProfile, 'Sentence');
  final String key = SrsFieldKeys.noteField(sentence);

  Map<String, String> lapis(String expr) => <String, String>{
    srsLapisFieldId(kProfile, 'Expression'): expr,
    sentence: '',
    srsLapisFieldId(kProfile, 'ExpressionReading'): '',
  };

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() async {
    t = DateTime.utc(2026, 11, 26, 12).millisecondsSinceEpoch;
    loc = SrsMemoryLocationStore();
    tmp = await Directory.systemTemp.createTemp('fushi_note_conflict_');
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄晚释放：留给系统清理。
    }
  });

  const String orig = '無用_ムヨー_0_NHK-2016-260118.mp3';
  final Uint8List audio = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
  final String hashed = SrsMediaStore.contentName(orig, audio);

  group('srsMediaRefsSubsume', () {
    bool Function(String) only(Set<String> files) =>
        (String n) => files.contains(n);

    test('只差断掉的原名 ↔ 本机有的内容寻址名：有文件的一边包含另一边', () {
      expect(
        srsMediaRefsSubsume(
          resolved: '前 [sound:$hashed] 後 <img src="$hashed">',
          dangling: '前 [sound:$orig] 後 <img src="$orig">',
          exists: only(<String>{hashed}),
        ),
        isTrue,
      );
    });

    test('文字不同 / 原名文件本机就有 / 内容寻址文件本机没有 / 扩展名不符 / 两边都是内容寻址名：都不算', () {
      final bool Function(String) onlyHashed = only(<String>{hashed});
      expect(
        srsMediaRefsSubsume(
          resolved: 'A [sound:$hashed]',
          dangling: 'B [sound:$orig]',
          exists: onlyHashed,
        ),
        isFalse,
        reason: '文字不同是真冲突',
      );
      expect(
        srsMediaRefsSubsume(
          resolved: '[sound:$hashed]',
          dangling: '[sound:$orig]',
          exists: only(<String>{hashed, orig}),
        ),
        isFalse,
        reason: '原名文件本机就有：不是断掉的引用',
      );
      expect(
        srsMediaRefsSubsume(
          resolved: '[sound:$hashed]',
          dangling: '[sound:$orig]',
          exists: only(const <String>{}),
        ),
        isFalse,
        reason: '内容寻址文件本机也没有：不往另一个断掉的引用上改',
      );
      final String wrongExt = hashed.replaceAll('.mp3', '.ogg');
      expect(
        srsMediaRefsSubsume(
          resolved: '[sound:$wrongExt]',
          dangling: '[sound:$orig]',
          exists: only(<String>{wrongExt}),
        ),
        isFalse,
        reason: '扩展名对不上，不可能是这个文件存进来的名字',
      );
      final String other = SrsMediaStore.contentName(
        orig,
        Uint8List.fromList(<int>[9]),
      );
      expect(
        srsMediaRefsSubsume(
          resolved: '[sound:$hashed]',
          dangling: '[sound:$other]',
          exists: onlyHashed,
        ),
        isFalse,
        reason: '两边都是内容寻址名 = 两个不同的文件',
      );
      expect(
        srsMediaRefsSubsume(
          resolved: '[sound:$hashed][sound:$other]',
          dangling: '[sound:$orig][sound:$orig]',
          exists: only(<String>{hashed, other}),
        ),
        isFalse,
        reason: '同一个原名对应了两个不同的内容寻址名',
      );
    });
  });

  test('两台设备各导入一次、一台没读到媒体：伪冲突在有文件的设备上自动消解，同步后两边都不再待裁决', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    final String noteId = await a.createNote(
      noteTypeId: a.lapisNoteTypeId,
      fieldsById: lapis('無用'),
    );
    await syncAll(<SrsDbStore>[a, b]);
    // a 导入时没读到媒体：引用保留原名；b 读到了：改写成内容寻址名。两边并发。
    await a.updateNote(
      noteId,
      fieldsById: <String, String>{sentence: '例 [sound:$orig]'},
    );
    t += 1000;
    await b.updateNote(
      noteId,
      fieldsById: <String, String>{sentence: '例 [sound:$hashed]'},
    );
    await syncAll(<SrsDbStore>[a, b]);
    expect(
      (await a.notesPendingDecision()).single.id,
      noteId,
      reason: '前提：修复前这就是用户看到的「等你决定的笔记」',
    );
    final SrsMediaStore mediaB = mediaOf('b');
    expect(await mediaB.store(orig, audio), hashed);

    // a 本机两个文件都没有：判不了，不动。
    expect(await srsReconcileMediaRefConflicts(a, mediaOf('a')), 0);
    expect(await a.notesPendingDecision(), hasLength(1));

    expect(await srsReconcileMediaRefConflicts(b, mediaB), 1);
    expect(await b.notesPendingDecision(), isEmpty);
    await syncAll(<SrsDbStore>[a, b]);
    expect(await a.notesPendingDecision(), isEmpty);
    expect((await a.note(noteId))!.field(sentence), '例 [sound:$hashed]');
    expect(
      (await a.note(noteId))!.edits[key]!.conflicted,
      isFalse,
      reason: '消解记录在因果上覆盖了两边',
    );
  });

  test('真冲突（文字不同）不自动消解；整批采用某一台设备的版本', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    final List<String> notes = <String>[
      for (int i = 0; i < 3; i++)
        await a.createNote(
          noteTypeId: a.lapisNoteTypeId,
          fieldsById: lapis('語$i'),
        ),
    ];
    await syncAll(<SrsDbStore>[a, b]);
    for (final String n in notes) {
      await a.updateNote(
        n,
        fieldsById: <String, String>{sentence: 'A の例文 [sound:$orig]'},
      );
    }
    t += 1000;
    for (final String n in notes) {
      await b.updateNote(
        n,
        fieldsById: <String, String>{sentence: 'B の例文 [sound:$hashed]'},
      );
    }
    await syncAll(<SrsDbStore>[a, b]);
    final SrsMediaStore mediaB = mediaOf('b');
    await mediaB.store(orig, audio);
    expect(await srsReconcileMediaRefConflicts(b, mediaB), 0, reason: '文字不同');
    final List<String> pending = <String>[
      for (final SrsNoteCacheRow row in await b.notesPendingDecision()) row.id,
    ];
    expect(pending.toSet(), notes.toSet());

    final Map<String, int> writers = await srsNoteConflictWriters(b, pending);
    expect(writers.values, everyElement(3));
    expect(writers, hasLength(2));
    final String writerA = (await b.note(notes.first))!.edits[key]!.live
        .firstWhere((SrsFieldEdit e) => '${e.value}'.startsWith('A'))
        .dot
        .writerId;
    expect(await srsAdoptNoteConflictSide(b, pending, writerA), 3);
    await syncAll(<SrsDbStore>[a, b]);
    for (final SrsDbStore s in <SrsDbStore>[a, b]) {
      expect(await s.notesPendingDecision(), isEmpty);
      for (final String n in notes) {
        expect((await s.note(n))!.field(sentence), 'A の例文 [sound:$orig]');
      }
    }
  });

  // 拍板 d6njR3G6zE：「一台设备删除了这条笔记，另一台同时修改了它」整批保留（恢复，卡片与复习记录一并回来）/
  // 整批以删除为准；排序字段为空的这类笔记标题退到笔记内容（冲突中心不再整列「—」）。
  group('删除与并发修改', () {
    /// 两台设备：A 制 [n] 条笔记并各复习一次，同步；两边离线各改一次例句（字段冲突），同步。
    Future<(SrsDbStore, SrsDbStore, List<String>)> fieldConflicts(int n) async {
      final SrsDbStore a = await device('a');
      final SrsDbStore b = await device('b');
      final List<String> notes = <String>[
        for (int i = 0; i < n; i++)
          await a.createNote(
            noteTypeId: a.lapisNoteTypeId,
            fieldsById: lapis('語$i'),
          ),
      ];
      for (final String id in notes) {
        await a.answer((await a.cardsOfNote(id)).first.id, 3);
      }
      await syncAll(<SrsDbStore>[a, b]);
      t += 1000;
      for (final String id in notes) {
        await a.updateNote(id, fieldsById: <String, String>{sentence: 'A$id'});
        await b.updateNote(id, fieldsById: <String, String>{sentence: 'B$id'});
      }
      await syncAll(<SrsDbStore>[a, b]);
      t += 1000;
      return (a, b, notes);
    }

    test('BUG-5881：带字段冲突的笔记被看过两边修改的设备删掉，不再待裁决；恢复后字段冲突照旧', () async {
      final (SrsDbStore a, SrsDbStore b, List<String> notes) =
          await fieldConflicts(2);
      expect(
        (await b.notesPendingDecision()).map((SrsNoteCacheRow r) => r.id),
        unorderedEquals(notes),
        reason: '前提：字段冲突待裁决',
      );
      for (final String id in notes) {
        await b.deleteNote(id);
      }
      expect(await b.notesPendingDecision(), isEmpty, reason: '删除就是最后的决定');
      expect(
        await srsResolveNoteDeleteConflicts(b, notes, delete: true),
        0,
        reason: '没有要裁决的删除',
      );
      // 同步之后照旧（A 还没信任 B，B 的删除在 A 上不执行，与本条无关）。
      await syncAll(<SrsDbStore>[a, b]);
      expect(await b.notesPendingDecision(), isEmpty);
      for (final String id in notes) {
        expect((await b.note(id))!.deletedAt, isNotNull);
        await b.restoreNote(id);
      }
      final List<SrsNoteCacheRow> back = await b.notesPendingDecision();
      expect(back.map((SrsNoteCacheRow r) => r.id), unorderedEquals(notes));
      expect(back.where(srsIsNoteDeleteConflict), isEmpty);
      for (final String id in notes) {
        expect(
          (await b.note(id))!.edits[key]!.conflicted,
          isTrue,
          reason: '字段冲突没被落定，恢复后仍等用户决定',
        );
      }
    });

    /// 真正的「一台设备删除了这条笔记，另一台设备同时修改了它」：新代把与修改并发的删除扣住（冲突中心另一节），
    /// 「已删 + 待裁决」只剩带旧戳的记录（v2 同步之前的事件，迁移 / 旧备份读入进来的不参与扣住）。A 制 [n] 条笔记并
    /// 各复习一次，导出成 v1 事件，再加两台旧设备各一条互不相见的修改：一台改例句、一台删除；读进一台新设备 B。
    /// [blankSort] = 排序字段（Expression）为空。
    Future<(SrsDbStore, List<String>)> deletedWhileEdited(
      int n, {
      bool blankSort = false,
    }) async {
      final SrsDbStore a = await device('a');
      final List<String> notes = <String>[
        for (int i = 0; i < n; i++)
          await a.createNote(
            noteTypeId: a.lapisNoteTypeId,
            fieldsById: lapis(blankSort ? '' : '語$i'),
          ),
      ];
      for (final String id in notes) {
        await a.answer((await a.cardsOfNote(id)).first.id, 3);
      }
      final File jsonl = File('${tmp.path}/legacy_events.jsonl');
      await srsWriteLegacyConcurrentEvents(
        a.core,
        kProfile,
        jsonl,
        <String, List<(SrsEntityKind, String, String, Object?)>>{
          'legacy-edit': <(SrsEntityKind, String, String, Object?)>[
            for (final String id in notes)
              (SrsEntityKind.note, id, key, 'A$id'),
          ],
          'legacy-delete': <(SrsEntityKind, String, String, Object?)>[
            for (final String id in notes)
              (SrsEntityKind.note, id, SrsFieldKeys.deleted, t),
          ],
        },
        nowMs: t,
      );
      final SrsDbStore b = await device('b');
      final Directory scratch = Directory('${tmp.path}/scratch')
        ..createSync(recursive: true);
      await b.sync2LegacyEventsImport(
        path: jsonl.path,
        scratch: scratch.path,
        backupProfile: kProfile,
        confirmed: true,
      );
      final List<SrsNoteCacheRow> pending = await b.notesPendingDecision();
      expect(pending.map((SrsNoteCacheRow r) => r.id).toSet(), notes.toSet());
      expect(pending.every(srsIsNoteDeleteConflict), isTrue, reason: '前提');
      return (b, notes);
    }

    test('操作目录批量裁决仅作用于待决删除，重复调用幂等，删除与保留都能按凭据撤销', () async {
      final (SrsDbStore b, List<String> notes) = await deletedWhileEdited(3);
      final SrsCtlHost host = SrsCtlHost(
        open: (String? _) async => SrsCtlTarget(b),
      );
      final OpInvoker invoker = OpInvoker(
        OpCatalog.build(srsCtlRoutes(host), srsCtlOpDescriptions(host)),
      );
      Future<OpInvocation> decide(Map<String, Object?> args) => invoker.invoke(
        SrsPendingOps.resolve.id,
        args,
        caller: OpCaller.model,
        captureUndo: true,
      );
      for (final Map<String, Object?> args in <Map<String, Object?>>[
        <String, Object?>{'decision': 'delete'},
        <String, Object?>{'decision': 'keep', 'all': true, 'notes': notes},
        <String, Object?>{'decision': 'bad', 'all': true},
      ]) {
        await expectLater(decide(args), throwsA(isA<CtlFailure>()));
      }
      final Map<String, Object?> selected = <String, Object?>{
        'decision': 'delete',
        'notes': <String>[notes.first, notes.first, 'missing'],
      };
      final OpInvocation d = await decide(selected);
      expect(d.result, <String, Object?>{
        'decision': 'delete',
        'resolved': 1,
        'skipped': 1,
      });
      expect(((await decide(selected)).result! as Map)['resolved'], 0);
      expect((await b.notesPendingDecision()), hasLength(2));
      final OpInvocation k = await decide(<String, Object?>{
        'decision': 'keep',
        'all': true,
      });
      expect((k.result! as Map)['resolved'], 2);
      expect(await b.notesPendingDecision(), isEmpty);
      expect((await b.note(notes.first))!.deletedAt, isNotNull);
      expect((await b.note(notes.last))!.deletedAt, isNull);
      for (final OpInvocation action in <OpInvocation>[k, d]) {
        final OpUndoOutcome outcome = await action.op.undo!.revert(
          action.undo!.payload,
        );
        expect(outcome.status, OpUndoStatus.done);
      }
      expect((await b.note(notes.first))!.deletedAt, isNull);
      expect((await b.note(notes.last))!.deletedAt, isNotNull);
    });

    test('全部保留：恢复笔记，卡片重新可见、复习记录还在，不再待裁决', () async {
      final (SrsDbStore b, List<String> notes) = await deletedWhileEdited(3);
      expect(await srsResolveNoteDeleteConflicts(b, notes, delete: false), 3);
      expect(await b.notesPendingDecision(), isEmpty);
      for (final String id in notes) {
        final SrsNoteView note = (await b.note(id))!;
        expect(note.deletedAt, isNull);
        expect(note.field(sentence), 'A$id');
        final SrsCardCacheRow card = (await b.cardsOfNote(id)).first;
        expect(card.hidden, isFalse);
        expect(card.reps, 1, reason: '复习记录随笔记回来');
      }
      expect(
        await srsResolveNoteDeleteConflicts(b, notes, delete: false),
        0,
        reason: '已处理的不再写（列表过时也不重复处理）',
      );
    });

    test('全部以删除为准：仍删除，不再待裁决（同一毫秒、同值的删除也落库）', () async {
      // 时钟不动：新写的删除与旧设备那条同值——它是裁决，不是空写（内核 `write_is_noop`）。
      final (SrsDbStore b, List<String> notes) = await deletedWhileEdited(2);
      expect(await srsResolveNoteDeleteConflicts(b, notes, delete: true), 2);
      expect(await b.notesPendingDecision(), isEmpty);
      for (final String id in notes) {
        expect((await b.note(id))!.deletedAt, isNotNull);
        expect(
          (await b.cardsOfNote(id)).every((SrsCardCacheRow c) => c.hidden),
          isTrue,
        );
      }
    });

    test('排序字段为空：人读名退到笔记内容，不是空', () async {
      final (SrsDbStore b, List<String> notes) = await deletedWhileEdited(
        2,
        blankSort: true,
      );
      final List<SrsNoteCacheRow> pending = await b.notesPendingDecision();
      expect(pending.map((SrsNoteCacheRow r) => r.sortField), everyElement(''));
      final ({Map<String, String> cards, Map<String, String> notes}) labels =
          await b.sortLabelsOf(
            noteIds: notes,
            cardIds: <String>[(await b.cardsOfNote(notes.first)).first.id],
          );
      for (final String id in notes) {
        expect(labels.notes[id], 'A$id');
      }
      expect(labels.cards.values.single, labels.notes[notes.first]);
    });
  });
}
