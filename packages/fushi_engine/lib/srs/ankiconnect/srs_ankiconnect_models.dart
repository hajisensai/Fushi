import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

/// AnkiConnect 与操作目录共用。对外只用字段名，保存继续使用稳定的字段 ID。
class SrsModelError implements Exception {
  const SrsModelError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 按名字取笔记类型（先精确，再不分大小写）；没有或不唯一抛 [SrsModelError]。
Future<SrsNoteTypeView> srsRequireModel(SrsDbStore store, String name) async {
  final List<SrsNoteTypeView> types = await store.noteTypes();
  final Iterable<SrsNoteTypeView> exact = types.where(
    (SrsNoteTypeView t) => t.name == name,
  );
  final SrsNoteTypeView? type =
      (exact.isNotEmpty
              ? exact
              : types.where(
                  (SrsNoteTypeView t) =>
                      t.name.toLowerCase() == name.toLowerCase(),
                ))
          .singleOrNull;
  if (type == null) {
    throw SrsModelError('model was not found or ambiguous: $name');
  }
  return type;
}

Future<Map<String, Object?>> srsReadModel(
  SrsDbStore store,
  String name, {
  required bool styling,
}) async {
  final SrsNoteTypeView t = await srsRequireModel(store, name);
  if (styling) return <String, Object?>{'css': t.css};
  final Map<String, String> fields = <String, String>{
    for (final SrsFieldDef field in t.fields) field.id: field.name,
  };
  final Map<String, Object?> templates = <String, Object?>{};
  for (final SrsTemplateDef tpl in t.templates) {
    if (templates.containsKey(tpl.name)) {
      throw SrsModelError('ambiguous template: ${tpl.name}');
    }
    templates[tpl.name] = <String, String>{
      'Front': templateIdsToNames(tpl.front, fields),
      'Back': templateIdsToNames(tpl.back, fields),
    };
  }
  return templates;
}

/// 模板两面（存储形态，`{{fld:<id>}}` 引用）能不能渲染；写法有错抛 [SrsModelError]。落库前查，
/// 坏模板写进去整类卡片都打不开。
void srsCheckTemplateRenders(
  SrsNoteTypeView type,
  SrsTemplateDef template, {
  required String front,
  required String back,
}) {
  final Map<String, String> names = <String, String>{
    for (final SrsFieldDef field in type.fields) field.id: field.name,
  };
  try {
    renderAnkiCard(
      questionTemplate: templateIdsToNames(front, names),
      answerTemplate: templateIdsToNames(back, names),
      noteFields: <String, String>{
        for (final String name in names.values) name: 'value',
      },
      cardOrd: type.isCloze ? 0 : template.ord,
      isCloze: type.isCloze,
    );
  } on AnkiTemplateError catch (error) {
    throw SrsModelError(error.message);
  }
}

/// 先验证整个请求，再在读模型时持有的同一写锁内一次写完。只替换传入的面，
/// 不变更模板身份、序号、字段、卡片或模板执行权限。
Future<SrsEditUndo> srsUpdateModel(
  SrsDbStore store,
  Map<String, Object?> model, {
  required bool styling,
}) async {
  final Object? name = model['name'];
  if (name is! String || name.trim().isEmpty) {
    throw const SrsModelError('model.name is required');
  }
  final (_, SrsEditUndo undo) = await store.undoable(() async {
    final SrsNoteTypeView type = await srsRequireModel(store, name);
    final List<SrsEditSpec> edits = <SrsEditSpec>[];
    if (styling) {
      final Object? css = model['css'];
      if (css is! String) {
        throw const SrsModelError('model.css must be a string');
      }
      if (css != type.css) {
        edits.add(
          SrsEditSpec(SrsEntityKind.noteType, type.id, SrsFieldKeys.css, css),
        );
      }
    } else {
      final Object? templates = model['templates'];
      if (templates is! Map || templates.isEmpty) {
        throw const SrsModelError('model.templates must be a non-empty object');
      }
      final Map<String, String> fields = <String, String>{
        for (final SrsFieldDef field in type.fields) field.name: field.id,
      };
      if (fields.length != type.fields.length) {
        throw const SrsModelError('ambiguous field names');
      }
      for (final MapEntry<Object?, Object?> e in templates.entries) {
        final SrsTemplateDef? tpl = type.templates
            .where((SrsTemplateDef t) => t.name == e.key)
            .singleOrNull;
        if (tpl == null) {
          throw SrsModelError('unknown or ambiguous template: ${e.key}');
        }
        final Object? sides = e.value;
        if (sides is! Map ||
            sides.isEmpty ||
            sides.keys.any((Object? k) => k != 'Front' && k != 'Back')) {
          throw const SrsModelError('expected Front or Back');
        }
        String side(String key, String original) {
          if (!sides.containsKey(key)) return original;
          final Object? value = sides[key];
          if (value is! String) throw SrsModelError('$key must be a string');
          return templateNamesToIds(value, fields);
        }

        final String front = side('Front', tpl.front);
        final String back = side('Back', tpl.back);
        if (front == tpl.front && back == tpl.back) continue;
        srsCheckTemplateRenders(type, tpl, front: front, back: back);
        edits.add(
          SrsEditSpec(
            SrsEntityKind.noteType,
            type.id,
            SrsFieldKeys.templateDef(tpl.id),
            tpl.copyWith(front: front, back: back).toValue(),
          ),
        );
      }
    }
    if (edits.isNotEmpty) await store.writeEdits(edits);
  });
  return undo;
}
