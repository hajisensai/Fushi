/// srs 域：复习卡模板的可视化布局与字段说明（声明在
/// `packages/fushi_cli/lib/src/ops/specs/srs_model_ops.dart` 的 `layout` / `updateLayout`）。
///
/// 外部 AI 完成「AI 设计卡片模板」用：提交的布局与应用内 AI 的回复同一结构、同一校验
/// （[aiSrsTemplateSuggestionFromJson]），编译与落库同模板编辑器（[srsReplaceVisualSide]、
/// `saveTemplateEdits`）。手写或手改过的一面不会被静默换掉：没有明确同意就 409。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_anki/fushi_anki_core.dart'
    show templateIdsToNames, templateNamesToIds;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_models.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_template_duplicates.dart'
    show srsTemplatesWithSameFront;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/ai/ai_rejected_value.dart';
import 'package:fushi/src/ai/ai_srs_template_assistant.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/srs/srs_visual_template.dart';

List<FushiOp> buildSrsLayoutOps(OpContext context) =>
    buildSrsLayoutOpsFor(srsCtlDeps(context));

List<FushiOp> buildSrsLayoutOpsFor(SrsCtlDeps deps) {
  final SrsCtlHost host = deps.host;
  return <FushiOp>[
    SrsModelOps.layout.bind(
      availability: deps.moduleGate,
      handler: (OpArgs args) async {
        final SrsDbStore store = (await srsCtlOpen(host, args)).store;
        final SrsNoteTypeView type = await _noteType(store, args);
        final String? name = args.text(SrsModelOps.template);
        return _layoutJson(type, <SrsTemplateDef>[
          if (name == null) ...type.templates else _template(type, name),
        ]);
      },
    ),
    SrsModelOps.updateLayout.bind(
      availability: deps.moduleGate,
      handler: (OpArgs args) async {
        final SrsDbStore store = (await srsCtlOpen(host, args)).store;
        if (args.boolean(SrsModelOps.dryRun) ?? false) {
          return <String, Object?>{
            ...(await _plan(store, args)).json,
            'dryRun': true,
          };
        }
        // 读现状、校验与写入在同一把写锁里。
        final (Map<String, Object?> written, SrsEditUndo undo) = await store
            .undoable(() async {
              final _LayoutPlan plan = await _plan(store, args);
              if (plan.replacesCode.isNotEmpty &&
                  !(args.boolean(SrsModelOps.replaceCode) ?? false)) {
                throw CtlFailure.conflict(
                  '${plan.replacesCode.join(' / ')} 是手写或手改过的 HTML，换成可视化布局会丢掉它；'
                  '先问用户，同意后带 ${SrsModelOps.replaceCode.name}=true '
                  '（现有内容见 ${SrsModelOps.templates.id}）',
                );
              }
              await store.saveTemplateEdits(
                plan.type.id,
                plan.template.id,
                front: plan.front,
                back: plan.back,
                fieldDescriptions: plan.fieldDescriptions,
              );
              final SrsNoteTypeView now = (await store.noteType(plan.type.id))!;
              return <String, Object?>{
                ...plan.json,
                'revision': _revision(
                  now,
                  now.templates.singleWhere(
                    (SrsTemplateDef t) => t.id == plan.template.id,
                  ),
                ),
              };
            });
        srsCtlUndo[args] = undo;
        return written;
      },
      undo: srsCtlEditUndo(
        host,
        ownedFields: const <String>{
          'notetype.tmplDef/*',
          'notetype.${SrsFieldKeys.fieldDescriptionPrefix}*',
        },
        show: (CtlCall call, Object? result) => <String, Object?>{
          if (result is Map) ...<String, Object?>{
            'name': result['modelName'],
            'template': result['template'],
          },
        },
        describe: (Map<String, Object?> p) =>
            '改了 ${p['name']} 的卡片布局（${p['template']}）',
      ),
    ),
  ];
}

Future<SrsNoteTypeView> _noteType(SrsDbStore store, OpArgs args) async {
  final SrsNoteTypeView type;
  try {
    type = await srsRequireModel(
      store,
      args.requiredText(SrsModelOps.modelName),
    );
  } on SrsModelError catch (e) {
    throw CtlFailure.notFound(e.message);
  }
  // 模板正文里按字段名引用：重名时换回字段 id 会认错字段。
  if (<String>{for (final SrsFieldDef f in type.fields) f.name}.length !=
      type.fields.length) {
    throw CtlFailure.rejected('笔记类型「${type.name}」有重名字段，先在字段页改名');
  }
  return type;
}

SrsTemplateDef _template(SrsNoteTypeView type, String? name) {
  final List<SrsTemplateDef> hits = name == null
      ? type.templates
      : <SrsTemplateDef>[
          for (final SrsTemplateDef t in type.templates)
            if (t.name == name) t,
        ];
  if (hits.length == 1) return hits.single;
  final String names = <String>[
    for (final SrsTemplateDef t in type.templates) t.name,
  ].join(' / ');
  if (name == null) {
    throw CtlFailure.badRequest('有多个模板，用 template 指定一个：$names');
  }
  throw hits.isEmpty
      ? CtlFailure.notFound('没有模板「$name」（有：$names）')
      : CtlFailure.rejected('有多个模板都叫「$name」，先在模板页改名');
}

/// 一面现在的样子。`edited` 时块还给出来（能看出原先的布局），但要说明它已经不代表卡面。
Map<String, Object?> _sideJson(String template, SrsVisualCompileContext ctx) {
  final SrsVisualSideState side = srsReadVisualSide(template, ctx);
  final bool code = srsSideHoldsCode(template, ctx);
  return <String, Object?>{
    'state': side.isVisual
        ? (code ? 'edited' : 'visual')
        : (code ? 'code' : 'empty'),
    if (side.blocks case final List<SrsVisualBlock> blocks)
      'blocks': aiSrsBlocksJson(blocks),
  };
}

Map<String, Object?> _layoutJson(
  SrsNoteTypeView type,
  List<SrsTemplateDef> templates,
) {
  final SrsVisualCompileContext ctx = SrsVisualCompileContext.of(type);
  List<String> names(List<Enum> values) => <String>[
    for (final Enum e in values) e.name,
  ];
  return <String, Object?>{
    'modelName': type.name,
    'isCloze': type.isCloze,
    'fields': <Object?>[
      for (final SrsFieldDef f in type.fields)
        <String, Object?>{
          ...AiSrsFieldBrief.of(f).toJson(),
          // meaning 可能是内置说明；这一项只有用户写过的才有。
          if (f.description.isNotEmpty) 'description': f.description,
        },
    ],
    'templates': <Object?>[
      for (final SrsTemplateDef t in templates)
        <String, Object?>{
          'name': t.name,
          'revision': _revision(type, t),
          'front': _sideJson(
            templateIdsToNames(t.front, ctx.fieldNameById),
            ctx,
          ),
          'back': _sideJson(templateIdsToNames(t.back, ctx.fieldNameById), ctx),
        },
    ],
    'options': <String, Object?>{
      'kind': names(SrsVisualBlockKind.values),
      'size': names(SrsVisualSize.values),
      'align': names(SrsVisualAlign.values),
      'tone': names(SrsVisualTone.values),
      'filter': names(<SrsVisualFilter>[
        for (final SrsVisualFilter f in SrsVisualFilter.values)
          if (type.isCloze || f != SrsVisualFilter.cloze) f,
      ]),
      'spacing': names(SrsVisualSpacing.values),
      'imageSize': names(SrsVisualImageSize.values),
      'color': '#rrggbb',
      'flags': const <String>[
        'bold',
        'italic',
        'boxed',
        'hideWhenEmpty',
        'masked',
      ],
      'maxTextLength': kAiSrsTextMax,
      'maxLabelLength': kAiSrsLabelMax,
    },
  };
}

/// 一个模板现在的指纹：写布局会动到的一切（两面的正文、各字段的说明），加上布局引用的字段
/// 与笔记类型是不是填空。
String _revision(SrsNoteTypeView type, SrsTemplateDef template) => sha1
    .convert(
      utf8.encode(
        jsonEncode(<Object?>[
          type.isCloze,
          template.id,
          template.front,
          template.back,
          for (final SrsFieldDef f in type.fields)
            <String>[f.id, f.name, f.description],
        ]),
      ),
    )
    .toString()
    .substring(0, 16);

/// 一次写入要做的事：校验过的布局，编译成存储形态；没变的项为 null / 空。
class _LayoutPlan {
  const _LayoutPlan({
    required this.type,
    required this.template,
    required this.front,
    required this.back,
    required this.fieldDescriptions,
    required this.replacesCode,
    required this.json,
  });

  final SrsNoteTypeView type;
  final SrsTemplateDef template;
  final String? front;
  final String? back;
  final Map<String, String> fieldDescriptions;

  /// 会丢掉手写代码的面（`front` / `back`）。
  final List<String> replacesCode;
  final Map<String, Object?> json;
}

Future<_LayoutPlan> _plan(SrsDbStore store, OpArgs args) async {
  final SrsNoteTypeView type = await _noteType(store, args);
  final SrsTemplateDef template = _template(
    type,
    args.text(SrsModelOps.template),
  );
  // 真写入时这里在写锁里：对的是要被换掉的那一份。
  if (args.requiredText(SrsModelOps.revision) != _revision(type, template)) {
    throw CtlFailure.conflict(
      '模板「${template.name}」或字段说明在读取之后改过，没有写；'
      '重新读取（${SrsModelOps.layout.id}）再改',
    );
  }
  final SrsVisualCompileContext ctx = SrsVisualCompileContext.of(type);
  final String front = templateIdsToNames(template.front, ctx.fieldNameById);
  final String back = templateIdsToNames(template.back, ctx.fieldNameById);
  final Map<String, Object?> layout = args.object(SrsModelOps.layoutValue)!;
  final AiSrsTemplateSuggestion s = aiSrsTemplateSuggestionFromJson(
    layout,
    fields: type.fields,
    isCloze: type.isCloze,
    current: <SrsVisualBlock>[
      ...?srsReadVisualSide(front, ctx).blocks,
      ...?srsReadVisualSide(back, ctx).blocks,
    ],
  );
  final List<Object?> rejected = <Object?>[
    for (final AiRejectedValue r in s.rejected) r.toJson(),
  ];
  // 给了一面却整面不能用：不能只写剩下的就当成功。
  final List<String> unusable = <String>[
    if (layout['front'] != null && s.front == null) 'front',
    if (layout['back'] != null && s.back == null) 'back',
  ];
  if (s.isEmpty || unusable.isNotEmpty) {
    throw CtlFailure.badRequest(
      unusable.isEmpty
          ? '没有可写的内容：front / back / fieldDescriptions 至少给一项能用的；$rejected'
          : '${unusable.join(' / ')} 没有一块能用，什么都没写：$rejected',
    );
  }

  final Map<String, String> idByName = <String, String>{
    for (final SrsFieldDef f in type.fields) f.name: f.id,
  };
  String? compiled(
    List<SrsVisualBlock>? blocks,
    String now,
    String stored, {
    required bool back,
  }) {
    if (blocks == null) return null;
    final String next = templateNamesToIds(
      srsReplaceVisualSide(now, blocks, ctx, back: back),
      idByName,
    );
    return next == stored ? null : next;
  }

  final String? nextFront = compiled(
    s.front,
    front,
    template.front,
    back: false,
  );
  final String? nextBack = compiled(s.back, back, template.back, back: true);
  try {
    srsCheckTemplateRenders(
      type,
      template,
      front: nextFront ?? template.front,
      back: nextBack ?? template.back,
    );
  } on SrsModelError catch (e) {
    throw CtlFailure.badRequest('这份布局渲染不出来：${e.message}');
  }
  final Map<String, String> descriptions = <String, String>{
    for (final MapEntry<String, String> e in s.fieldDescriptions.entries)
      if (type.fieldById(e.key)?.description != e.value) e.key: e.value,
  };
  final List<String> replacesCode = <String>[
    if (nextFront != null && srsSideHoldsCode(front, ctx)) 'front',
    if (nextBack != null && srsSideHoldsCode(back, ctx)) 'back',
  ];
  final List<SrsTemplateDef> sameFront = nextFront == null
      ? const <SrsTemplateDef>[]
      : srsTemplatesWithSameFront(type, template.id, front: nextFront);
  return _LayoutPlan(
    type: type,
    template: template,
    front: nextFront,
    back: nextBack,
    fieldDescriptions: descriptions,
    replacesCode: replacesCode,
    json: <String, Object?>{
      'modelName': type.name,
      'template': template.name,
      'changed': <String>[
        if (nextFront != null) 'front',
        if (nextBack != null) 'back',
        if (descriptions.isNotEmpty) 'fieldDescriptions',
      ],
      'layout': <String, Object?>{
        if (s.front case final List<SrsVisualBlock> b)
          'front': aiSrsBlocksJson(b),
        if (s.back case final List<SrsVisualBlock> b)
          'back': aiSrsBlocksJson(b),
        if (s.fieldDescriptions.isNotEmpty)
          'fieldDescriptions': s.fieldDescriptions,
      },
      'rejected': rejected,
      if (replacesCode.isNotEmpty) 'replacesCode': replacesCode,
      // 正面与别的模板完全相同 = 每条笔记出两张一样的卡，模板编辑器保存前也会提醒。
      if (sameFront.isNotEmpty)
        'sameFrontAs': <String>[
          for (final SrsTemplateDef t in sameFront) t.name,
        ],
    },
  );
}
