/// 让 AI 按一句话生成 / 修改复习卡片的可视化布局，或给字段写说明。
///
/// 与其它样式助手同一条边界：AI 只产出**配置**——两面的块列表（[SrsVisualBlock]）与字段
/// 说明文字；产物只进模板编辑器草稿，用户看过预览、点保存才落库。
///
/// 本地校验（模型说什么都不直接信）：
/// - 字段块只能引用这个笔记类型**已有**的字段（按 id，或容忍按字段名）；引用不到的块丢弃。
/// - 种类 / 字号 / 对齐 / 颜色 / 显示方式只认固定枚举，认不出的取默认值。
/// - 「正面内容」块只允许出现在背面；填空显示方式只给填空类型。
/// - 文字、小标题、说明去掉 HTML 标签并截断（编译时还会再转义一次）。
/// - 某一面校验后一个块都不剩 → 这一面不改（返回 null），不让 AI 把一面清空。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_reply_json.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/ai/ai_rejected_value.dart';
import 'package:fushi/src/srs/srs_field_catalog.dart';
import 'package:fushi/src/srs/srs_visual_template.dart';

/// 文字块 / 小标题 / 字段说明的长度上限（字符）。
const int kAiSrsTextMax = 200;
const int kAiSrsLabelMax = 40;

/// AI 给出的一组修改。
class AiSrsTemplateSuggestion {
  const AiSrsTemplateSuggestion({
    this.front,
    this.back,
    this.fieldDescriptions = const <String, String>{},
    this.explanation = '',
    this.rejected = const <AiRejectedValue>[],
  });

  /// 正面的新块；null = 正面不改。
  final List<SrsVisualBlock>? front;

  /// 背面的新块；null = 背面不改。
  final List<SrsVisualBlock>? back;

  /// fieldId → 新说明（只含已有字段）。
  final Map<String, String> fieldDescriptions;

  /// AI 的一句话说明，直接显示给用户。
  final String explanation;

  /// 没被采用的值与原因。
  final List<AiRejectedValue> rejected;

  bool get isEmpty =>
      front == null && back == null && fieldDescriptions.isEmpty;
}

/// 提示词里的一个字段。
class AiSrsFieldBrief {
  const AiSrsFieldBrief({
    required this.id,
    required this.name,
    this.meaning = '',
    this.sample = '',
  });

  factory AiSrsFieldBrief.of(SrsFieldDef field, {String sample = ''}) =>
      AiSrsFieldBrief(
        id: field.id,
        name: field.name,
        meaning: srsFieldDisplayDescription(field),
        sample: sample,
      );

  final String id;
  final String name;

  /// 字段说明（用户写的或内置说明）。
  final String meaning;

  /// 一条示例内容（已去标签、截断）。
  final String sample;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    if (meaning.isNotEmpty) 'meaning': meaning,
    if (sample.isNotEmpty) 'sample': sample,
  };
}

/// 去掉 HTML 标签、折叠空白、截断。
String aiSrsPlainText(String raw, int max) {
  final String s = raw
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll(RegExp(r'[{}]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return s.length <= max ? s : s.substring(0, max);
}

String _enumList(List<Enum> values) =>
    values.map((Enum e) => '"${e.name}"').join(', ');

/// 系统提示（布局 + 说明）。枚举清单从代码推导，与解析器认的值同源。
String buildAiSrsTemplateSystemPrompt({required bool isCloze}) =>
    '''
You design flashcard layouts for the Fushi review app (Anki-compatible note
types). You never write HTML or CSS: you emit a list of layout blocks for the
front side and the back side, and the app compiles them.

Block object keys:
- "kind": one of ${_enumList(SrsVisualBlockKind.values)}
  - "field": shows one note field (requires "field": the field id from the list)
  - "text": a fixed short text (requires "text", plain text only)
  - "divider": a horizontal line
  - "frontSide": repeats the whole front side; BACK SIDE ONLY
- "size": ${_enumList(SrsVisualSize.values)} (display = huge headword, small = notes)
- "align": ${_enumList(SrsVisualAlign.values)}
- "bold": true/false
- "italic": true/false
- "color": optional custom text colour "#rrggbb" (overrides accent tone)
- "tone": ${_enumList(SrsVisualTone.values)} (accent = theme colour)
- "filter" (field blocks): ${_enumList(SrsVisualFilter.values)}
  - furigana: field holds 漢字[かな] markup, show readings above kanji
  - kanji / kana: show only kanji / only the reading of such markup
  - hint: collapsed until tapped
  - cloze: ${isCloze ? 'use for the cloze text field (the first field) on BOTH sides; on the back it reveals the answer, so do not rely on frontSide' : 'NOT available for this note type'}
- "label": optional small caption above a field block (max $kAiSrsLabelMax chars)
- "boxed": true/false, puts the block on a subtle tinted box
- "hideWhenEmpty": true/false (default true)
- "spacing": ${_enumList(SrsVisualSpacing.values)} (space above and below)
- "imageSize" (field blocks): ${_enumList(SrsVisualImageSize.values)} (width of images in the field)
- "masked" (field blocks, FRONT SIDE ONLY): true blanks out the bold words of
  the field (the mined target word, marked with <b>) as ［…］, e.g. a sentence
  field for a fill-in-the-blank card. The front then only makes a card when
  that field is not empty. Put the full field on the back.

Rules:
- The front must test recall: do not put the answer (meaning, reading) on the
  front unless the user asks for it.
- Fields that are switches or raw data (meaning says so) are usually not shown.
- Only reference field ids that exist in the field list.

Answer with a single JSON object and nothing else:
{"explanation": "...", "front": [blocks], "back": [blocks], "fieldDescriptions": {"<field id>": "..."}}
- Omit "front" or "back" to keep that side unchanged.
- "fieldDescriptions" is optional: short, plain explanations of what a field
  holds and where it appears (max $kAiSrsTextMax chars each), only when asked
  or when a field has no meaning yet.
- "explanation" and all descriptions/labels/texts must be written in the same
  language the user wrote in.
''';

/// 用户侧提示：请求 + 字段清单 + 当前布局（让模型做相对修改）。
String buildAiSrsTemplateUserPrompt({
  required String request,
  required String noteTypeName,
  required List<AiSrsFieldBrief> fields,
  required List<SrsVisualBlock>? currentFront,
  required List<SrsVisualBlock>? currentBack,
}) {
  final StringBuffer b = StringBuffer()
    ..writeln('Request: $request')
    ..writeln('Note type: $noteTypeName')
    ..writeln(
      'Fields: ${jsonEncode(<Map<String, Object?>>[for (final AiSrsFieldBrief f in fields) f.toJson()])}',
    );
  if (currentFront != null) {
    b.writeln('Current front: ${jsonEncode(aiSrsBlocksJson(currentFront))}');
  }
  if (currentBack != null) {
    b.writeln('Current back: ${jsonEncode(aiSrsBlocksJson(currentBack))}');
  }
  return b.toString();
}

/// 一面的块写成与回复相同的可读键名（不是持久化的短键）：喂给模型、外部 AI 读布局都用它，
/// 原样写回得到同样的块。
List<Map<String, Object?>> aiSrsBlocksJson(
  List<SrsVisualBlock> blocks,
) => <Map<String, Object?>>[
  for (final SrsVisualBlock x in blocks)
    <String, Object?>{
      'kind': x.kind.name,
      if (x.fieldId != null) 'field': x.fieldId,
      if (x.text.isNotEmpty) 'text': x.text,
      if (x.label.isNotEmpty) 'label': x.label,
      'size': x.size.name,
      'align': x.align.name,
      if (x.bold) 'bold': true,
      if (x.italic) 'italic': true,
      if (x.color != null) 'color': x.color,
      if (x.tone != SrsVisualTone.normal) 'tone': x.tone.name,
      if (x.filter != SrsVisualFilter.plain) 'filter': x.filter.name,
      if (x.boxed) 'boxed': true,
      if (!x.hideWhenEmpty) 'hideWhenEmpty': false,
      if (x.spacing != SrsVisualSpacing.normal) 'spacing': x.spacing.name,
      if (x.imageSize != SrsVisualImageSize.auto) 'imageSize': x.imageSize.name,
      if (x.masked) 'masked': true,
    },
];

T? _enumFrom<T extends Enum>(List<T> values, Object? raw) {
  if (raw is! String) return null;
  final String folded = raw.trim().toLowerCase().replaceAll(
    RegExp(r'[-_\s]'),
    '',
  );
  for (final T v in values) {
    if (v.name.toLowerCase() == folded) return v;
  }
  return null;
}

bool? _bool(Object? raw) => raw is bool
    ? raw
    : raw is String
    ? raw.trim().toLowerCase() == 'true'
    : null;

/// 校验一面。[back] 决定「正面内容」块是否合法；全部丢光返回 null。没采用的值记进 [rejected]。
/// [keptTexts]：现有布局里的文字与小标题，原样送回来的不再清理（用户自己写的换行、花括号、
/// 超长文字不因 AI 改了别的块而变样）。
List<SrsVisualBlock>? _parseSide(
  Object? raw, {
  required bool back,
  required bool isCloze,
  required List<SrsFieldDef> fields,
  required Set<String> keptTexts,
  required List<AiRejectedValue> rejected,
}) {
  final String side = back ? 'back' : 'front';
  if (raw is! List) {
    if (raw != null) {
      rejected.add(AiRejectedValue(side, AiRejectReason.wrongType, raw));
    }
    return null;
  }
  String plain(String s, int max) =>
      keptTexts.contains(s) ? s : aiSrsPlainText(s, max);
  final Map<String, String> idByLowerName = <String, String>{
    for (final SrsFieldDef f in fields) f.name.toLowerCase(): f.id,
  };
  final Set<String> ids = <String>{for (final SrsFieldDef f in fields) f.id};
  final List<SrsVisualBlock> out = <SrsVisualBlock>[];
  for (final (int i, Object? item) in raw.indexed) {
    void reject(AiRejectReason reason, {String? key, Object? value}) =>
        rejected.add(
          AiRejectedValue(
            '$side[$i]${key == null ? '' : '.$key'}',
            reason,
            value,
          ),
        );
    if (item is! Map) {
      reject(AiRejectReason.wrongType, value: item);
      continue;
    }
    T pick<T extends Enum>(String key, List<T> values, T fallback) {
      final Object? given = item[key];
      final T? value = _enumFrom(values, given);
      if (value == null && given != null) {
        reject(AiRejectReason.unknownValue, key: key, value: given);
      }
      return value ?? fallback;
    }

    final SrsVisualBlockKind? kind = _enumFrom(
      SrsVisualBlockKind.values,
      item['kind'],
    );
    if (kind == null) {
      reject(AiRejectReason.unknownValue, key: 'kind', value: item['kind']);
      continue;
    }
    if (kind == SrsVisualBlockKind.frontSide && !back) {
      reject(AiRejectReason.notAllowedHere, key: 'kind', value: item['kind']);
      continue;
    }
    String? fieldId;
    if (kind == SrsVisualBlockKind.field) {
      final Object? f = item['field'];
      fieldId = f is! String
          ? null
          : ids.contains(f)
          ? f
          : idByLowerName[f.trim().toLowerCase()];
      if (fieldId == null) {
        reject(AiRejectReason.unknownField, key: 'field', value: f);
        continue;
      }
    }
    final String text = item['text'] is String
        ? plain(item['text'] as String, kAiSrsTextMax)
        : '';
    if (kind == SrsVisualBlockKind.text && text.isEmpty) {
      reject(AiRejectReason.empty, key: 'text', value: item['text']);
      continue;
    }
    SrsVisualFilter filter = pick(
      'filter',
      SrsVisualFilter.values,
      SrsVisualFilter.plain,
    );
    if (filter == SrsVisualFilter.cloze && !isCloze) {
      reject(
        AiRejectReason.notAllowedHere,
        key: 'filter',
        value: item['filter'],
      );
      filter = SrsVisualFilter.plain;
    }
    // 只认 #rgb / #rrggbb，其余（含可能逃出 CSS 声明的字符）丢弃。
    final String? color = srsVisualColorOrNull(item['color']);
    if (color == null && item['color'] != null) {
      reject(AiRejectReason.unknownValue, key: 'color', value: item['color']);
    }
    // 挖空只在正面的字段块上有意义（背面挖空 = 答案永远看不到）。
    final bool maskable = !back && kind == SrsVisualBlockKind.field;
    final bool masked = _bool(item['masked']) ?? false;
    if (masked && !maskable) {
      reject(AiRejectReason.notAllowedHere, key: 'masked', value: true);
    }
    out.add(
      SrsVisualBlock(
        id: '',
        kind: kind,
        fieldId: fieldId,
        text: text,
        label: item['label'] is String
            ? plain(item['label'] as String, kAiSrsLabelMax)
            : '',
        size: pick('size', SrsVisualSize.values, SrsVisualSize.body),
        align: pick('align', SrsVisualAlign.values, SrsVisualAlign.center),
        bold: _bool(item['bold']) ?? false,
        italic: _bool(item['italic']) ?? false,
        color: color,
        tone: pick('tone', SrsVisualTone.values, SrsVisualTone.normal),
        filter: filter,
        boxed: _bool(item['boxed']) ?? false,
        hideWhenEmpty: _bool(item['hideWhenEmpty']) ?? true,
        spacing: pick(
          'spacing',
          SrsVisualSpacing.values,
          SrsVisualSpacing.normal,
        ),
        imageSize: pick(
          'imageSize',
          SrsVisualImageSize.values,
          SrsVisualImageSize.auto,
        ),
        masked: maskable && masked,
      ),
    );
  }
  // 填空类型两面都得有填空块：正面没有就不出卡，背面没有（只靠「正面内容」）答案永远不
  // 出现。缺了就在开头补一个（填空字段 = 第一个字段，与模板编辑器的插入字段同口径）。
  if (isCloze &&
      fields.isNotEmpty &&
      out.isNotEmpty &&
      !out.any((SrsVisualBlock x) => x.filter == SrsVisualFilter.cloze)) {
    out.insert(
      0,
      SrsVisualBlock(
        id: '',
        kind: SrsVisualBlockKind.field,
        fieldId: fields.first.id,
        filter: SrsVisualFilter.cloze,
        size: SrsVisualSize.title,
        hideWhenEmpty: false,
      ),
    );
  }
  // 正面至少要有一个字段块：只剩文字 / 分隔线的正面每张卡都一样，等于没法复习。
  if (!back &&
      !out.any((SrsVisualBlock x) => x.kind == SrsVisualBlockKind.field)) {
    rejected.add(AiRejectedValue(side, AiRejectReason.noFieldBlock));
    return null;
  }
  if (out.isEmpty) {
    rejected.add(AiRejectedValue(side, AiRejectReason.empty));
    return null;
  }
  return srsRenumberVisualBlocks(out);
}

/// 解析模型回复。解析不出结构返回空建议。[current]：现有两面的块（见 [_parseSide] 的
/// `keptTexts`）。
AiSrsTemplateSuggestion parseAiSrsTemplateSuggestion(
  String reply, {
  required List<SrsFieldDef> fields,
  required bool isCloze,
  Iterable<SrsVisualBlock> current = const <SrsVisualBlock>[],
}) {
  final Map<String, Object?>? decoded = decodeAiJsonObject(reply);
  return decoded == null
      ? const AiSrsTemplateSuggestion()
      : aiSrsTemplateSuggestionFromJson(
          decoded,
          fields: fields,
          isCloze: isCloze,
          current: current,
        );
}

/// 校验一份布局（模型回复解出来的 JSON，或外部 AI 经操作提交的同一结构）。
AiSrsTemplateSuggestion aiSrsTemplateSuggestionFromJson(
  Map<String, Object?> decoded, {
  required List<SrsFieldDef> fields,
  required bool isCloze,
  Iterable<SrsVisualBlock> current = const <SrsVisualBlock>[],
}) {
  final List<AiRejectedValue> rejected = <AiRejectedValue>[];
  final Set<String> keptTexts = <String>{
    for (final SrsVisualBlock b in current) ...<String>[b.text, b.label],
  };
  final Set<String> ids = <String>{for (final SrsFieldDef f in fields) f.id};
  final Map<String, String> descriptions = <String, String>{};
  final Object? rawDesc = decoded['fieldDescriptions'];
  if (rawDesc != null && rawDesc is! Map) {
    rejected.add(
      AiRejectedValue('fieldDescriptions', AiRejectReason.wrongType, rawDesc),
    );
  }
  if (rawDesc is Map) {
    for (final MapEntry<Object?, Object?> e in rawDesc.entries) {
      String? id = e.key is String ? e.key as String : null;
      if (id != null && !ids.contains(id)) {
        id = fields
            .where((SrsFieldDef f) => f.name.toLowerCase() == id!.toLowerCase())
            .firstOrNull
            ?.id;
      }
      final Object? v = e.value;
      final String text = v is String ? aiSrsPlainText(v, kAiSrsTextMax) : '';
      if (id == null || text.isEmpty) {
        rejected.add(
          AiRejectedValue(
            'fieldDescriptions.${e.key}',
            id == null ? AiRejectReason.unknownField : AiRejectReason.empty,
            v,
          ),
        );
        continue;
      }
      descriptions[id] = text;
    }
  }
  final Object? explanation = decoded['explanation'];
  return AiSrsTemplateSuggestion(
    front: _parseSide(
      decoded['front'],
      back: false,
      isCloze: isCloze,
      fields: fields,
      keptTexts: keptTexts,
      rejected: rejected,
    ),
    back: _parseSide(
      decoded['back'],
      back: true,
      isCloze: isCloze,
      fields: fields,
      keptTexts: keptTexts,
      rejected: rejected,
    ),
    fieldDescriptions: Map<String, String>.unmodifiable(descriptions),
    explanation: explanation is String ? aiSrsPlainText(explanation, 400) : '',
    rejected: rejected,
  );
}

/// 跑一次。失败原样抛 [AiChatFailure]（文案已脱敏），由 UI 转成提示。
Future<AiSrsTemplateSuggestion> requestAiSrsTemplate({
  required AiChatClient client,
  required AiProviderConfig provider,
  required String request,
  required SrsNoteTypeView noteType,
  Map<String, String> sampleByFieldId = const <String, String>{},
  List<SrsVisualBlock>? currentFront,
  List<SrsVisualBlock>? currentBack,
}) async {
  final String reply = await client.complete(
    provider: provider,
    messages: <AiChatMessage>[
      AiChatMessage.system(
        buildAiSrsTemplateSystemPrompt(isCloze: noteType.isCloze),
      ),
      AiChatMessage.user(
        buildAiSrsTemplateUserPrompt(
          request: request,
          noteTypeName: noteType.name,
          fields: <AiSrsFieldBrief>[
            for (final SrsFieldDef f in noteType.fields)
              AiSrsFieldBrief.of(
                f,
                sample: aiSrsPlainText(sampleByFieldId[f.id] ?? '', 80),
              ),
          ],
          currentFront: currentFront,
          currentBack: currentBack,
        ),
      ),
    ],
  );
  return parseAiSrsTemplateSuggestion(
    reply,
    fields: noteType.fields,
    isCloze: noteType.isCloze,
    current: <SrsVisualBlock>[...?currentFront, ...?currentBack],
  );
}
