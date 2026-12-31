// `srs.model.layout` / `srs.model.layout.update`：真库，经操作目录以模型身份调用。
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_srs_layout_routes.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/srs/srs_visual_template.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show templateIdsToNames, templateNamesToIds;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

import '../srs/srs_test_support.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late SrsDbStore store;
  late OpCatalog catalog;
  late SrsNoteTypeView before;
  late SrsTemplateDef tpl;

  setUp(() async {
    final (FushiDatabase db, SrsDbStore s) = await openSrsTestStore();
    addTearDown(db.close);
    store = s;
    catalog = OpCatalog(
      buildSrsLayoutOpsFor(
        SrsCtlDeps(
          store: () async => store,
          gates: OpGates.fake(moduleOn: (ModuleId _) => true),
        ),
      ),
    );
    before = (await store.noteType(store.lapisNoteTypeId))!;
    tpl = before.templates.first;
  });

  Future<SrsNoteTypeView> type() async =>
      (await store.noteType(store.lapisNoteTypeId))!;
  Future<SrsTemplateDef> current() async => (await type()).templates
      .singleWhere((SrsTemplateDef t) => t.id == tpl.id);

  Future<OpInvocation> run(String id, Map<String, Object?> args) =>
      OpInvoker(catalog).invoke(
        id,
        <String, Object?>{'modelName': before.name, ...args},
        caller: OpCaller.model,
        captureUndo: true,
      );
  Future<Map<String, Object?>> read() async =>
      (await run('srs.model.layout', <String, Object?>{
            'template': tpl.name,
          })).result!
          as Map<String, Object?>;
  Future<Map<String, Object?>> readTemplate() async =>
      ((await read())['templates']! as List<Object?>).single!
          as Map<String, Object?>;
  Future<Map<String, Object?>> side(String which) async =>
      (await readTemplate())[which]! as Map<String, Object?>;
  Future<OpInvocation> write(
    Map<String, Object?> layout, {
    bool replaceCode = false,
    bool dryRun = false,
    String? template,
    String? modelName,
    Object? revision,
  }) async => run('srs.model.layout.update', <String, Object?>{
    'template': template ?? tpl.name,
    // 不另给就是「刚读完就写」。
    'revision': revision ?? (await readTemplate())['revision'],
    'modelName': ?modelName,
    'layout': layout,
    if (replaceCode) 'replaceCode': true,
    if (dryRun) 'dryRun': true,
  });
  Future<OpUndoOutcome> undo(OpInvocation done) =>
      catalog['srs.model.layout.update']!.undo!.revert(
        jsonDecode(jsonEncode(done.undo!.payload)) as Map<String, Object?>,
      );
  Matcher failure(int status, [String text = '']) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.message, 'message', contains(text)),
  );

  List<Map<String, Object?>> front(String field) => <Map<String, Object?>>[
    <String, Object?>{
      'kind': 'field',
      'field': field,
      'size': 'display',
      'align': 'center',
      'spacing': 'loose',
      'color': '#ff8800',
    },
  ];

  test('手写模板：读说明是 code；写要明确同意，否则 409 且不动；同意后写入，撤销放回原文', () async {
    expect(await side('front'), <String, Object?>{'state': 'code'});
    final String field = before.fields.first.id;
    await expectLater(
      write(<String, Object?>{'front': front(field)}),
      failure(409, 'replaceCode'),
    );
    expect((await current()).front, tpl.front);

    final OpInvocation done = await write(<String, Object?>{
      'front': front(field),
      'fieldDescriptions': <String, Object?>{field: '要记的词'},
    }, replaceCode: true);
    final Map<String, Object?> result = done.result! as Map<String, Object?>;
    expect(result['changed'], <String>['front', 'fieldDescriptions']);
    expect(result['rejected'], isEmpty);
    expect((await type()).fieldById(field)!.description, '要记的词');
    final Map<String, Object?> now = await side('front');
    expect(now['state'], 'visual');
    expect((now['blocks']! as List<Object?>).single, front(field).single);
    expect((await current()).back, tpl.back, reason: '没给的一面不动');

    expect((await undo(done)).status, OpUndoStatus.done);
    expect((await current()).front, tpl.front);
    expect(
      (await type()).fieldById(field)!.description,
      before.fields.first.description,
    );
  });

  test('写后用户又改了模板 → superseded，不覆盖', () async {
    final OpInvocation done = await write(<String, Object?>{
      'front': front(before.fields.first.id),
    }, replaceCode: true);
    final String mine = '${(await current()).front}<hr>';
    await store.saveTemplateEdits(before.id, tpl.id, front: mine);
    expect((await undo(done)).status, OpUndoStatus.superseded);
    expect((await current()).front, mine);
    // 块还读得出来，但如实说明已经不代表卡面；再写同样要同意。
    expect((await side('front'))['state'], 'edited');
    await expectLater(
      write(<String, Object?>{'front': front(before.fields.last.id)}),
      failure(409),
    );
    expect((await current()).front, mine);
  });

  test('读完之后用户改过模板或字段说明 → 409、不动用户的；没带 revision 400', () async {
    final String field = before.fields.first.id;
    final Object? read = (await readTemplate())['revision'];
    final String mine = '${tpl.front}<hr>';
    await store.saveTemplateEdits(before.id, tpl.id, front: mine);
    // 用户同意过换掉的是读到的那份手写代码，不是后来的。
    for (final bool dryRun in <bool>[true, false]) {
      await expectLater(
        write(
          <String, Object?>{'front': front(field)},
          revision: read,
          replaceCode: true,
          dryRun: dryRun,
        ),
        failure(409),
      );
    }
    expect((await current()).front, mine);

    final Object? again = (await readTemplate())['revision'];
    expect(again, isNot(read));
    await store.saveTemplateEdits(
      before.id,
      tpl.id,
      fieldDescriptions: <String, String>{field: '我写的说明'},
    );
    await expectLater(
      write(<String, Object?>{
        'fieldDescriptions': <String, Object?>{field: 'AI 写的'},
      }, revision: again),
      failure(409),
    );
    expect((await type()).fieldById(field)!.description, '我写的说明');

    await expectLater(
      run('srs.model.layout.update', <String, Object?>{
        'template': tpl.name,
        'layout': <String, Object?>{'front': front(field)},
      }),
      failure(400),
    );
    // 写完给出新的 revision，接着写不用重读。
    final OpInvocation done = await write(<String, Object?>{
      'front': front(field),
    }, replaceCode: true);
    final Object? next = (done.result! as Map<String, Object?>)['revision'];
    expect(next, (await readTemplate())['revision']);
  });

  test('可视化的一面不用同意就能换；同样的内容再写不产生改动', () async {
    await write(<String, Object?>{
      'front': front(before.fields.first.id),
    }, replaceCode: true);
    final OpInvocation same = await write(<String, Object?>{
      'front': front(before.fields.first.id),
    });
    expect((same.result! as Map<String, Object?>)['changed'], isEmpty);
    await write(<String, Object?>{'front': front(before.fields[1].id)});
    expect((await side('front'))['blocks'], front(before.fields[1].id));
  });

  test('不能用的值逐处报告；整面没有能用的块就什么都不写', () async {
    final String field = before.fields.first.id;
    final OpInvocation dry = await write(<String, Object?>{
      'front': <Object?>[
        <String, Object?>{'kind': 'field', 'field': field, 'size': 'huge'},
        <String, Object?>{'kind': 'field', 'field': 'nope'},
      ],
    }, dryRun: true);
    final Map<String, Object?> result = dry.result! as Map<String, Object?>;
    expect(result['rejected'], <Object?>[
      <String, Object?>{
        'path': 'front[0].size',
        'reason': 'unknown_value',
        'value': 'huge',
      },
      <String, Object?>{
        'path': 'front[1].field',
        'reason': 'unknown_field',
        'value': 'nope',
      },
    ]);
    expect(result['replacesCode'], <String>['front']);
    expect((await current()).front, tpl.front, reason: 'dryRun 不写');

    await expectLater(
      write(<String, Object?>{
        'front': <Object?>[
          <String, Object?>{'kind': 'field', 'field': 'nope'},
        ],
        'fieldDescriptions': <String, Object?>{field: 'x'},
      }, replaceCode: true),
      failure(400, 'unknown_field'),
    );
    expect(
      (await type()).fieldById(field)!.description,
      before.fields.first.description,
    );
    await expectLater(write(<String, Object?>{}), failure(400));
  });

  test('找不到笔记类型 / 模板 404', () async {
    final Map<String, Object?> layout = <String, Object?>{
      'front': front(before.fields.first.id),
    };
    await expectLater(write(layout, modelName: 'nope'), failure(404));
    await expectLater(write(layout, template: 'nope'), failure(404));
  });

  test('原样写回读到的布局不改内容：长文字与花括号也不变', () async {
    final SrsVisualCompileContext ctx = SrsVisualCompileContext.of(before);
    final String long = '{注意} ${'长' * 400}';
    await write(<String, Object?>{
      'front': front(before.fields.first.id),
    }, replaceCode: true);
    // 用户在可视化编辑器里自己写的文字不受 AI 文本上限约束。
    final String compiled = srsCompileVisualSide(<SrsVisualBlock>[
      SrsVisualBlock(
        id: 'b1',
        kind: SrsVisualBlockKind.field,
        fieldId: before.fields.first.id,
      ),
      SrsVisualBlock(id: 'b2', kind: SrsVisualBlockKind.text, text: long),
    ], ctx);
    await store.saveTemplateEdits(
      before.id,
      tpl.id,
      front: templateNamesToIds(compiled, <String, String>{
        for (final SrsFieldDef f in before.fields) f.name: f.id,
      }),
    );
    final Map<String, Object?> now = await side('front');
    expect(now['state'], 'visual');
    final OpInvocation done = await write(<String, Object?>{
      'front': now['blocks'],
    });
    expect((done.result! as Map<String, Object?>)['changed'], isEmpty);
    final String kept = templateIdsToNames(
      (await current()).front,
      ctx.fieldNameById,
    );
    expect(srsReadVisualSide(kept, ctx).blocks!.last.text, long);
  });
}
