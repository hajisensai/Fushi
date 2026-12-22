// 复习域里 #5155 新加的三个可撤销写操作在字段级条件撤销（C6）下的往返：
// - `srs.conflict.pending.resolve`：批量裁决「已删除 + 待裁决」的笔记，只拥有笔记的删除态；
// - `srs.deck.order.update`：改牌组的出卡顺序设置；
// - `srs.model.styling.update` / `srs.model.templates.update`：改笔记类型的 CSS / 模板，
//   分别只拥有 notetype 的 css 与 tmplDef/<模板 id>。
// 每个操作：执行 → 撤销 → 回到执行前（done）；执行后用户又改过拥有的字段 → 撤销不覆盖（superseded）。
// 撤销载荷先过一遍 JSON 往返（与持久化进 ai_agent_actions 同口径）。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

import '../../../packages/fushi_engine/test/srs/support/srs_legacy_fixtures.dart';
import '../srs/srs_test_support.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('复习操作不应访问 ref（依赖经 debugOverrideSrsCtlDeps 注入）');
}

/// 一个 store 上的操作目录与调用器（同 op_undo_srs_test.dart）。
class _Ops {
  _Ops(SrsDbStore store) {
    final OpContext context = OpContext(ref: _UnusedRef());
    debugOverrideSrsCtlDeps(
      context,
      SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
    );
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
    invoker = OpInvoker(catalog);
  }

  late final OpCatalog catalog;
  late final OpInvoker invoker;

  Future<OpUndoRecord> run(String id, Map<String, Object?> args) async {
    final OpInvocation done = await invoker.invoke(
      id,
      args,
      caller: OpCaller.model,
      captureUndo: true,
    );
    expect(done.undo, isNotNull, reason: '$id 应返回撤销载荷');
    return done.undo!;
  }

  Future<OpUndoStatus> undo(String id, OpUndoRecord record) async {
    final Map<String, Object?> payload =
        jsonDecode(jsonEncode(record.payload)) as Map<String, Object?>;
    return (await catalog[id]!.undo!.revert(payload)).status;
  }
}

/// 设备 A 建笔记，旧戳记录里同时有修改与删除；读进新设备 B → B 上这条是「已删除 + 待裁决」。
Future<(SrsDbStore, String)> _pendingDelete() async {
  final (FushiDatabase dbA, SrsDbStore a) = await openSrsTestStore(
    deviceId: 'a',
  );
  addTearDown(dbA.close);
  final String expression = srsLapisFieldId(kSrsTestProfile, 'Expression');
  final String sentence = srsLapisFieldId(kSrsTestProfile, 'Sentence');
  final String note = await a.createNote(
    noteTypeId: a.lapisNoteTypeId,
    fieldsById: <String, String>{expression: '猫'},
  );
  final Directory tmp = await Directory.systemTemp.createTemp(
    'fushi_pending_undo_',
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
        (SrsEntityKind.note, note, SrsFieldKeys.noteField(sentence), 'A 猫'),
      ],
      'legacy-delete': <(SrsEntityKind, String, String, Object?)>[
        (SrsEntityKind.note, note, SrsFieldKeys.deleted, now),
      ],
    },
    nowMs: now,
  );
  final (FushiDatabase dbB, SrsDbStore b) = await openSrsTestStore(
    deviceId: 'b',
  );
  addTearDown(dbB.close);
  final Directory scratch = Directory('${tmp.path}/scratch')..createSync();
  await b.sync2LegacyEventsImport(
    path: jsonl.path,
    scratch: scratch.path,
    backupProfile: kSrsTestProfile,
    confirmed: true,
  );
  expect((await b.notesPendingDecision()).single.id, note);
  return (b, note);
}

Future<SrsNoteTypeView> _lapis(SrsDbStore store) async =>
    (await store.noteType(store.lapisNoteTypeId))!;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('srs.conflict.pending.resolve', () {
    test('保留 → 撤销 → 笔记回到已删除', () async {
      final (SrsDbStore b, String note) = await _pendingDelete();
      final _Ops ops = _Ops(b);
      final OpUndoRecord record = await ops.run(
        'srs.conflict.pending.resolve',
        <String, Object?>{'decision': 'keep', 'all': true},
      );
      expect((await b.note(note))!.deletedAt, isNull);
      expect(
        await ops.undo('srs.conflict.pending.resolve', record),
        OpUndoStatus.done,
      );
      expect((await b.note(note))!.deletedAt, isNotNull);
    });

    test('保留后用户又删了这条 → superseded，不覆盖用户的删除', () async {
      final (SrsDbStore b, String note) = await _pendingDelete();
      final _Ops ops = _Ops(b);
      final OpUndoRecord record = await ops.run(
        'srs.conflict.pending.resolve',
        <String, Object?>{
          'decision': 'keep',
          'notes': <String>[note],
        },
      );
      await b.deleteNote(note);
      final int? userDeletedAt = (await b.note(note))!.deletedAt;
      expect(userDeletedAt, isNotNull);
      expect(
        await ops.undo('srs.conflict.pending.resolve', record),
        OpUndoStatus.superseded,
      );
      expect((await b.note(note))!.deletedAt, userDeletedAt);
    });
  });

  group('srs.deck.order.update', () {
    test('改新卡顺序 → 撤销 → 原值；之后用户又改过 → superseded', () async {
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
      addTearDown(db.close);
      Future<SrsNewCardOrder> current() async =>
          (await store.deckTree())[store.defaultDeckId]!.newCardOrder;
      final _Ops ops = _Ops(store);
      final Map<String, Object?> args = <String, Object?>{
        'deck': store.defaultDeckId,
        'newOrder': SrsNewCardOrder.frequencyWaiting.wire,
      };
      final OpUndoRecord record = await ops.run('srs.deck.order.update', args);
      expect(await current(), SrsNewCardOrder.frequencyWaiting);
      expect(
        await ops.undo('srs.deck.order.update', record),
        OpUndoStatus.done,
      );
      expect(await current(), SrsNewCardOrder.frequency);

      final OpUndoRecord again = await ops.run('srs.deck.order.update', args);
      await store.editField(
        SrsEntityKind.deck,
        store.defaultDeckId,
        SrsFieldKeys.deckNewOrder,
        SrsNewCardOrder.position.wire,
      );
      expect(
        await ops.undo('srs.deck.order.update', again),
        OpUndoStatus.superseded,
      );
      expect(await current(), SrsNewCardOrder.position);
    });
  });

  group('srs.model.styling.update', () {
    test('改 CSS → 撤销 → 原 CSS；之后用户又改过 → superseded', () async {
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
      addTearDown(db.close);
      final SrsNoteTypeView before = await _lapis(store);
      final _Ops ops = _Ops(store);
      final OpUndoRecord record = await ops.run(
        'srs.model.styling.update',
        <String, Object?>{
          'model': <String, Object?>{
            'name': before.name,
            'css': '.card { color: red; }',
          },
        },
      );
      expect((await _lapis(store)).css, '.card { color: red; }');
      expect(
        await ops.undo('srs.model.styling.update', record),
        OpUndoStatus.done,
      );
      expect((await _lapis(store)).css, before.css);

      final OpUndoRecord again = await ops.run(
        'srs.model.styling.update',
        <String, Object?>{
          'model': <String, Object?>{
            'name': before.name,
            'css': '.card { color: blue; }',
          },
        },
      );
      await store.writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          before.id,
          SrsFieldKeys.css,
          '.card { color: green; }',
        ),
      ]);
      expect(
        await ops.undo('srs.model.styling.update', again),
        OpUndoStatus.superseded,
      );
      expect((await _lapis(store)).css, '.card { color: green; }');
    });
  });

  group('srs.model.templates.update', () {
    test('改正面 → 撤销 → 原模板；之后用户又改过 → superseded', () async {
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
      addTearDown(db.close);
      final SrsNoteTypeView before = await _lapis(store);
      final SrsTemplateDef tpl = before.templates.first;
      final _Ops ops = _Ops(store);
      Future<OpUndoRecord> setFront(String front) =>
          ops.run('srs.model.templates.update', <String, Object?>{
            'model': <String, Object?>{
              'name': before.name,
              'templates': <String, Object?>{
                tpl.name: <String, String>{'Front': front},
              },
            },
          });
      SrsTemplateDef current(SrsNoteTypeView t) =>
          t.templates.singleWhere((SrsTemplateDef d) => d.id == tpl.id);

      final OpUndoRecord record = await setFront('{{Expression}}!');
      expect(current(await _lapis(store)).front, isNot(tpl.front));
      expect(
        await ops.undo('srs.model.templates.update', record),
        OpUndoStatus.done,
      );
      expect(current(await _lapis(store)).front, tpl.front);

      final OpUndoRecord again = await setFront('{{Expression}}?');
      final SrsTemplateDef edited = current(await _lapis(store));
      final SrsTemplateDef mine = edited.copyWith(back: '${edited.back}<hr>');
      await store.writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          before.id,
          SrsFieldKeys.templateDef(tpl.id),
          mine.toValue(),
        ),
      ]);
      expect(
        await ops.undo('srs.model.templates.update', again),
        OpUndoStatus.superseded,
      );
      expect(current(await _lapis(store)).back, mine.back);
    });
  });
}
