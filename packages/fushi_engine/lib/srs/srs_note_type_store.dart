/// 笔记类型管理与「更改笔记类型」的存储层操作（[SrsDbStore] 的扩展）。
///
/// 全部写操作经 [SrsDbStore.writeEdits] 写成修改记录（铁律 H），随批次同步、按项合并：
/// - 笔记类型的名字 / CSS / 词条字段各是一个字段键；每个字段定义、每个模板定义各是一个字段键
///   （`fieldDef/<id>`、`tmplDef/<id>`），两台设备离线各加一个字段，合并后两个都在。
/// - 删字段 / 删模板 / 删笔记类型都是软删除（定义上标 deleted / 行上写 deleted），复习历史不动；
///   删模板后它的卡在查询层隐藏（生成门），模板恢复时同一 cardId 带着历史回来。
/// - 加模板不写任何卡片行：各设备刷新缓存时按 (noteId, templateId, clozeOrd) 确定性生成同一张卡。
/// - 更改笔记类型：见 fushi_srs 的 note_type_ops.dart。
///
/// 内置类型（Lapis、Fushi 卡片）：允许改名、改模板 / CSS、加字段 / 模板、改字段名与顺序；**不允许删除笔记类型，
/// 也不允许删除它的内置字段**（挖词与词状态按内置 fieldId 写入 / 读取，删了会让新挖的词落进看不见的字段）。
library;

import 'dart:math' show min;

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_canonical_ids.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

/// 新建笔记类型的起点（Anki「添加笔记类型」里的基础类型）。
enum SrsStockNoteType {
  /// 问答（Front / Back，一张卡）。
  basic,

  /// 问答 + 反向卡（两张卡）。
  basicReversed,

  /// 填空（Text / Back Extra）。
  cloze,
}

/// 新建笔记类型的默认 CSS（Anki 默认样式去掉写死的黑字白底：卡面配色跟随 app 主题）。
const String kSrsDefaultNoteTypeCss =
    '.card {\n'
    '  font-family: arial;\n'
    '  font-size: 20px;\n'
    '  line-height: 1.5;\n'
    '  text-align: center;\n'
    '}\n';

const String _kClozeCss =
    '.cloze {\n'
    '  font-weight: bold;\n'
    '  color: blue;\n'
    '}\n'
    '.nightMode .cloze {\n'
    '  color: lightblue;\n'
    '}\n';

/// 一次「更改笔记类型」的预演结果（页面据此显示会删掉几张卡）。只有计数：预演只读卡片缓存的几列，
/// 不物化笔记、不攒逐条的字段值（BUG-5940：整批计划在一万多条笔记上把 Dart 堆撑到几 GB）；
/// 真正的写入由内核逐条算（[SrsNoteTypeStoreOps.storeChangeNoteType] → [SrsDbStore.writeRetype]）。
class SrsNoteTypeChangePreview {
  const SrsNoteTypeChangePreview({
    required this.from,
    required this.to,
    required this.linkedCards,
    required this.droppedCards,
  });

  final SrsNoteTypeView from;
  final SrsNoteTypeView to;

  /// 继承复习历史的卡。
  final int linkedCards;

  /// 换类型后不再出现的卡（原本可见、没有映射到新模板）。
  final int droppedCards;
}

extension SrsNoteTypeStoreOps on SrsDbStore {
  /// 内置字段（内置类型 Lapis / Fushi 卡片的代码默认字段）：不能删。
  bool isBuiltinField(SrsNoteTypeView t, String fieldId) =>
      srsBuiltinNoteTypeForKey(
        profileUid,
        t.builtinKey,
      )?.fields.any((SrsFieldDef f) => f.id == fieldId) ??
      false;

  /// 内置笔记类型不能删。
  bool canDeleteNoteType(SrsNoteTypeView t) => t.builtinKey == null;

  // ------------------------------------------------------------------ 查询

  /// 每个笔记类型的笔记数（未删除的笔记；按笔记**当前**类型计）。SQLite 侧分组计数（走
  /// idx_srs_notes_cache_type），不把笔记缓存行读回来逐行数。
  Future<Map<String, int>> noteCountsByType() async {
    final SrsColumns c = await readNoteTypeCounts();
    final SrsStringColumn t = c.strings('t');
    final SrsIntColumn n = c.ints('c');
    return <String, int>{for (int i = 0; i < c.rows; i++) t[i]: n[i]};
  }

  /// 某笔记类型下的笔记（未删除），按落库顺序。走 idx_srs_notes_cache_type、只读 id 列；
  /// [limit] 给了就只取前几条（取样本预览用）。
  Future<List<String>> storeNoteIdsOfType(
    String noteTypeId, {
    int? limit,
  }) async {
    return (await noteColumns(
      const <String>['id'],
      <String, Object?>{'typeId': noteTypeId, 'alive': true, 'limit': ?limit},
    )).strings('id').toList();
  }

  /// 这个字段里有内容的笔记数（删字段前的提示用）。只读这一个字段键的修改记录（[noteFieldKeyValues]），不物化
  /// 笔记（BUG-5651：以前把这个类型的全部笔记连同全部修改记录读进来，只为看一个字段空不空）。字段值口径同物化
  /// 视图：寄存器值是字符串取它，否则是空串。
  Future<int> notesWithFieldContent(String noteTypeId, String fieldId) async {
    int n = 0;
    for (final Object? v in (await noteFieldKeyValues(
      await noteIdsOfType(noteTypeId),
      SrsFieldKeys.noteField(fieldId),
    )).values) {
      if (v is String && v.trim().isNotEmpty) n++;
    }
    return n;
  }

  /// 一组笔记各自的卡片缓存行（按 noteId 分块一次读；没有卡的笔记映射到空表）。
  Future<Map<String, List<SrsCardCacheRow>>> cardsOfNotes(
    Iterable<String> noteIds,
  ) async {
    final List<String> ids = noteIds.toSet().toList();
    final Map<String, List<SrsCardCacheRow>> out =
        <String, List<SrsCardCacheRow>>{
          for (final String id in ids) id: <SrsCardCacheRow>[],
        };
    for (int i = 0; i < ids.length; i += 500) {
      final List<String> chunk = ids.sublist(
        i,
        i + 500 > ids.length ? ids.length : i + 500,
      );
      for (final SrsCardCacheRow c in await cardRowsWhere(<String, Object?>{
        'notes': chunk,
      })) {
        out[c.noteId]!.add(c);
      }
    }
    return out;
  }

  /// 这个模板现在可见的卡数（删模板前的提示用：删了这些卡就不再出现）。
  Future<int> visibleCardsOfTemplate(String templateId) async =>
      (await cardColumnsWhere(
        const <String>['id'],
        <String, Object?>{
          'templates': <String>[templateId],
          'visibleOnly': true,
        },
      )).rows;

  // ------------------------------------------------------------------ 新建 / 删除

  /// 返回内核落下的规范 ID（回包 `entityWrites`，[writeEdits] 的 `onRecords`）。
  Future<String> _writeNewType(SrsNewNoteType nt) async {
    String landed = nt.id;
    await writeEdits(
      onRecords: (List<String> ids) => landed = ids.single,
      <SrsEditSpec>[
        SrsEditSpec(SrsEntityKind.noteType, nt.id, SrsFieldKeys.name, nt.name),
        for (final SrsFieldDef f in nt.fields)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.fieldDef(f.id),
            f.toValue(),
          ),
        // 克隆带过来的字段说明（独立键，见 [SrsFieldKeys.fieldDescription]）。
        for (final SrsFieldDef f in nt.fields)
          if (f.description.isNotEmpty)
            SrsEditSpec(
              SrsEntityKind.noteType,
              nt.id,
              SrsFieldKeys.fieldDescription(f.id),
              f.description,
            ),
        for (final SrsTemplateDef tpl in nt.templates)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.templateDef(tpl.id),
            tpl.toValue(),
          ),
        SrsEditSpec(SrsEntityKind.noteType, nt.id, SrsFieldKeys.css, nt.css),
        if (nt.termFieldId != null)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.termField,
            nt.termFieldId,
          ),
        if (nt.freqFieldId != null)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.freqField,
            nt.freqFieldId,
          ),
        if (nt.sortFieldId != null)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.sortField,
            nt.sortFieldId,
          ),
        if (nt.browseFieldIds != null)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.browseFields,
            nt.browseFieldIds,
          ),
        // 复制笔记类型时带上运行时媒体别名（BUG-5950）：模板照抄，脚本拼的原名也得能解析。
        if (nt.mediaAliases.isNotEmpty)
          SrsEditSpec(
            SrsEntityKind.noteType,
            nt.id,
            SrsFieldKeys.mediaAliases,
            nt.mediaAliases.toWire(),
          ),
      ],
      records: <SrsEntityRecord>[nt.record],
    );
    return landed;
  }

  /// 新建一个基础笔记类型。
  Future<String> createStockNoteType(SrsStockNoteType stock, String name) {
    final (int nowMs, _) = now();
    const String answer = '{{FrontSide}}\n\n<hr id=answer>\n\n';
    final SrsNewNoteType nt = switch (stock) {
      SrsStockNoteType.basic => srsBuildNoteType(
        profileUid: profileUid,
        name: name,
        kind: SrsNoteTypeKind.standard,
        fieldNames: const <String>['Front', 'Back'],
        templates: const <SrsTemplateSpec>[
          SrsTemplateSpec(
            name: 'Card 1',
            front: '{{Front}}',
            back: '$answer{{Back}}',
          ),
        ],
        css: kSrsDefaultNoteTypeCss,
        namesToIds: templateNamesToIds,
        createdAt: nowMs,
        termFieldName: 'Front',
      ),
      SrsStockNoteType.basicReversed => srsBuildNoteType(
        profileUid: profileUid,
        name: name,
        kind: SrsNoteTypeKind.standard,
        fieldNames: const <String>['Front', 'Back'],
        templates: const <SrsTemplateSpec>[
          SrsTemplateSpec(
            name: 'Card 1',
            front: '{{Front}}',
            back: '$answer{{Back}}',
          ),
          SrsTemplateSpec(
            name: 'Card 2',
            front: '{{Back}}',
            back: '$answer{{Front}}',
          ),
        ],
        css: kSrsDefaultNoteTypeCss,
        namesToIds: templateNamesToIds,
        createdAt: nowMs,
        termFieldName: 'Front',
      ),
      SrsStockNoteType.cloze => srsBuildNoteType(
        profileUid: profileUid,
        name: name,
        kind: SrsNoteTypeKind.cloze,
        fieldNames: const <String>['Text', 'Back Extra'],
        templates: const <SrsTemplateSpec>[
          SrsTemplateSpec(
            name: 'Cloze',
            front: '{{cloze:Text}}',
            back: '{{cloze:Text}}<br>\n{{Back Extra}}',
          ),
        ],
        css: '$kSrsDefaultNoteTypeCss$_kClozeCss',
        namesToIds: templateNamesToIds,
        createdAt: nowMs,
      ),
    };
    return _writeNewType(nt);
  }

  /// 克隆一个已有笔记类型（字段 / 模板 / CSS 原样，ID 全新）。
  Future<String> cloneNoteType(String sourceId, String name) async {
    final SrsNoteTypeView src = await _requireType(sourceId);
    final (int nowMs, _) = now();
    return _writeNewType(
      srsCloneNoteType(
        profileUid: profileUid,
        source: src,
        name: name,
        createdAt: nowMs,
      ),
    );
  }

  Future<void> renameNoteType(String id, String name) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(SrsEntityKind.noteType, id, SrsFieldKeys.name, name.trim()),
      ]);

  /// 删除笔记类型与它的全部笔记（软删除，Anki 的语义）。内置类型抛 [StateError]。
  Future<void> deleteNoteType(String id) => runExclusive(() async {
    final SrsNoteTypeView t = await _requireType(id);
    if (!canDeleteNoteType(t)) {
      throw StateError('built-in note type cannot be deleted');
    }
    final (int nowMs, _) = now();
    await writeEdits(<SrsEditSpec>[
      for (final String n in await noteIdsOfType(id))
        SrsEditSpec(SrsEntityKind.note, n, SrsFieldKeys.deleted, nowMs),
      SrsEditSpec(SrsEntityKind.noteType, id, SrsFieldKeys.deleted, nowMs),
    ]);
  });

  // ------------------------------------------------------------------ 字段

  /// 加字段（放在最后）。旧笔记里没有这个 fieldId，读出来是空值，不回填。
  Future<String> addField(String noteTypeId, String name) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final ({String id, int ankiNum}) nid = srsNewFieldId(noteTypeId);
    final int ord = t.fields.isEmpty ? 0 : t.fields.last.ord + 1;
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.fieldDef(nid.id),
        SrsFieldDef(
          id: nid.id,
          name: name.trim(),
          ord: ord,
          ankiNum: nid.ankiNum,
        ).toValue(),
      ),
    ]);
    return nid.id;
  }

  /// 字段改名：只改字段定义这一项；模板正文按 fieldId 引用，一个字都不动。
  Future<void> renameField(
    String noteTypeId,
    String fieldId,
    String name,
  ) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final SrsFieldDef? f = t.fieldById(fieldId);
    if (f == null) throw ArgumentError.value(fieldId, 'fieldId');
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.fieldDef(fieldId),
        f.copyWith(name: name.trim()).toValue(),
      ),
    ]);
  }

  /// 删字段：定义标删除，模板里对它的引用一起去掉（rslib 同语义）；笔记里残留的值读时忽略。
  /// 最后一个字段、内置字段不能删（抛 [StateError]）。
  ///
  /// [prepareTemplate]：剥引用之前先对每个模板做一次改写（app 用它把可视化模板里引用该字段
  /// 的块整块去掉、重编，免得剥完引用留下小标题 / 外框空壳）。它在校验通过**之后**、基于
  /// 这次读到的同一份笔记类型调用，结果与字段删除标记同在一次 [writeEdits] 里落库：
  /// 校验失败时什么都不写，不会出现「模板改了、字段还在」。返回 null = 这个模板不改写。
  Future<void> deleteField(
    String noteTypeId,
    String fieldId, {
    SrsTemplateDef? Function(SrsNoteTypeView type, SrsTemplateDef tpl)?
    prepareTemplate,
  }) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final SrsFieldDef? f = t.fieldById(fieldId);
    if (f == null) throw ArgumentError.value(fieldId, 'fieldId');
    if (t.fields.length <= 1) {
      throw StateError('a note type needs at least one field');
    }
    if (isBuiltinField(t, fieldId)) {
      throw StateError('built-in field cannot be deleted');
    }
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.fieldDef(fieldId),
        f.copyWith(deleted: true).toValue(),
      ),
      for (final SrsTemplateDef tpl in t.templates)
        if (_templateAfterFieldDelete(t, tpl, fieldId, prepareTemplate)
            case final SrsTemplateDef next)
          SrsEditSpec(
            SrsEntityKind.noteType,
            noteTypeId,
            SrsFieldKeys.templateDef(tpl.id),
            next.toValue(),
          ),
      if (t.termFieldId == fieldId)
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.termField,
          null,
        ),
      if (t.freqFieldId == fieldId)
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.freqField,
          null,
        ),
      if (t.sortFieldId == fieldId)
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.sortField,
          null,
        ),
      // 删的是最后一个选中的副字段：回到自动（null），不写空列表——空列表是「不显示副字段」。
      if (t.browseFieldIds?.contains(fieldId) ?? false)
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.browseFields,
          switch (<String>[
            for (final String id in t.browseFieldIds!)
              if (id != fieldId) id,
          ]) {
            final List<String> rest when rest.isNotEmpty => rest,
            _ => null,
          },
        ),
    ]);
  }

  /// 删字段后这个模板的新定义；没变返回 null（不写记录）。
  static SrsTemplateDef? _templateAfterFieldDelete(
    SrsNoteTypeView type,
    SrsTemplateDef tpl,
    String fieldId,
    SrsTemplateDef? Function(SrsNoteTypeView type, SrsTemplateDef tpl)?
    prepareTemplate,
  ) {
    final SrsTemplateDef prepared = prepareTemplate?.call(type, tpl) ?? tpl;
    final String front = srsRemoveFieldRefs(prepared.front, fieldId);
    final String back = srsRemoveFieldRefs(prepared.back, fieldId);
    if (front == tpl.front && back == tpl.back) return null;
    return tpl.copyWith(front: front, back: back);
  }

  /// 字段调序：只给 ord 真变了的字段写记录。
  Future<void> reorderFields(String noteTypeId, List<String> fieldIds) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    await writeEdits(<SrsEditSpec>[
      for (final SrsFieldDef f in srsReorderFields(t.fields, fieldIds))
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.fieldDef(f.id),
          f.toValue(),
        ),
    ]);
  }

  /// 词条字段（词状态查询按它建索引）；null = 不参与词状态。
  Future<void> setTermField(String noteTypeId, String? fieldId) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.termField,
          fieldId,
        ),
      ]);

  /// 词频序字段（新卡按词频出卡读它）；null = 清掉显式设置，回到按字段名 `FreqSort` 认。
  Future<void> setFreqField(String noteTypeId, String? fieldId) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.freqField,
          fieldId,
        ),
      ]);

  /// 排序字段（浏览页主字段、「排序字段」排序列、笔记缓存 `sort_field`）；null = 清掉显式设置，回到第一个字段。
  Future<void> setSortField(String noteTypeId, String? fieldId) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.sortField,
          fieldId,
        ),
      ]);

  /// 浏览预览的副字段（按字段顺序显示，最多 [srsBrowseFieldsMax] 个）；null = 回到自动。
  Future<void> setBrowseFields(String noteTypeId, List<String>? fieldIds) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.browseFields,
          fieldIds,
        ),
      ]);

  Future<void> setCss(String noteTypeId, String css) =>
      writeEdits(<SrsEditSpec>[
        SrsEditSpec(SrsEntityKind.noteType, noteTypeId, SrsFieldKeys.css, css),
      ]);

  // ------------------------------------------------------------------ 模板

  /// 加模板（正文是 fieldId 引用形式）。已有笔记的新卡由各设备按需确定性生成。
  Future<String> addTemplate(
    String noteTypeId, {
    required String name,
    required String front,
    required String back,
  }) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    if (t.isCloze) {
      throw InvariantError('cloze note types have exactly one template');
    }
    final ({String id, int ankiNum}) nid = srsNewTemplateId(noteTypeId);
    final int ord = t.templates.isEmpty ? 0 : t.templates.last.ord + 1;
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.templateDef(nid.id),
        SrsTemplateDef(
          id: nid.id,
          name: name.trim(),
          ord: ord,
          front: front,
          back: back,
          ankiNum: nid.ankiNum,
        ).toValue(),
      ),
    ]);
    return nid.id;
  }

  /// 改模板的名字 / 正面 / 背面（正文是 fieldId 引用形式）。
  Future<void> updateTemplate(
    String noteTypeId,
    String templateId, {
    String? name,
    String? front,
    String? back,
  }) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final SrsTemplateDef? tpl = t.templates
        .where((SrsTemplateDef x) => x.id == templateId)
        .firstOrNull;
    if (tpl == null) throw ArgumentError.value(templateId, 'templateId');
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.templateDef(templateId),
        tpl.copyWith(name: name?.trim(), front: front, back: back).toValue(),
      ),
    ]);
  }

  /// 删模板：定义标删除，它的卡在查询层隐藏（复习历史保留）。最后一个模板不能删。
  Future<void> deleteTemplate(String noteTypeId, String templateId) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final SrsTemplateDef? tpl = t.templates
        .where((SrsTemplateDef x) => x.id == templateId)
        .firstOrNull;
    if (tpl == null) throw ArgumentError.value(templateId, 'templateId');
    if (t.templates.length <= 1) {
      throw StateError('a note type needs at least one template');
    }
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.templateDef(templateId),
        tpl.copyWith(deleted: true).toValue(),
      ),
    ]);
  }

  Future<void> reorderTemplates(
    String noteTypeId,
    List<String> templateIds,
  ) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    await writeEdits(<SrsEditSpec>[
      for (final SrsTemplateDef tpl in srsReorderTemplates(
        t.templates,
        templateIds,
      ))
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.templateDef(tpl.id),
          tpl.toValue(),
        ),
    ]);
  }

  // ------------------------------------------------------------------ 更改笔记类型

  /// 预演一次更改笔记类型（不写库）：会有几张卡接走旧卡的复习历史、几张卡不再出现。卡的去向只看卡片
  /// （[srsPlanCardLinks]），所以按块（[chunk] 条笔记）只读笔记缓存的类型列与卡片缓存的几列，不物化笔记——
  /// 以前每次预演都把这批笔记连同全部修改记录物化一遍、再留着整批计划，页面上每改一次映射再来一遍，
  /// 一万多条笔记时内存涨到几 GB 后闪退（BUG-5940）。笔记不是同一个类型时抛 [ArgumentError]。
  Future<SrsNoteTypeChangePreview> storePreviewNoteTypeChange({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> templateMap,
    @visibleForTesting int chunk = _kNoteTypeChangeChunk,
  }) async {
    final SrsNoteTypeView from = await storeSourceTypeOf(noteIds);
    final SrsNoteTypeView to = await _requireType(targetTypeId);
    final List<String> ids = noteIds.toSet().toList();
    int linked = 0;
    int dropped = 0;
    for (int at = 0; at < ids.length; at += chunk) {
      final SrsColumns c = await cardColumnsWhere(
        const <String>['id', 'note_id', 'template_id', 'cloze_ord', 'hidden'],
        <String, Object?>{
          'notes': ids.sublist(at, min(at + chunk, ids.length)),
        },
      );
      final SrsStringColumn id = c.strings('id');
      final SrsStringColumn note = c.strings('note_id');
      final SrsStringColumn template = c.strings('template_id');
      final SrsIntColumn clozeOrd = c.ints('cloze_ord');
      final SrsIntColumn hidden = c.ints('hidden');
      final Map<String, List<SrsExistingCard>> byNote =
          <String, List<SrsExistingCard>>{};
      for (int i = 0; i < c.rows; i++) {
        (byNote[note[i]] ??= <SrsExistingCard>[]).add(
          SrsExistingCard(
            cardId: id[i],
            templateId: template[i],
            clozeOrd: clozeOrd[i],
            hidden: hidden.flag(i),
          ),
        );
      }
      for (final MapEntry<String, List<SrsExistingCard>> e in byNote.entries) {
        final SrsCardLinkPlan p = srsPlanCardLinks(
          noteId: e.key,
          from: from,
          to: to,
          templateMap: templateMap,
          existingCards: e.value,
        );
        linked += p.links.length;
        dropped += p.dropped.length;
      }
    }
    return SrsNoteTypeChangePreview(
      from: from,
      to: to,
      linkedCards: linked,
      droppedCards: dropped,
    );
  }

  /// 执行更改笔记类型：还原点与全部笔记的类型键、字段值、新卡的前身链接同一条内核命令、一笔写完。
  /// 逐条笔记读现值、算、写都在内核里（[SrsDbStore.writeRetype]，与 [srsPlanNoteTypeChange] 逐条同口径），
  /// Dart 只给类型层面的计划，不物化这批笔记、不攒逐条修改记录（BUG-5940，同 BUG-5176 的旧 Lapis 迁移）。
  /// 复习日志一条不改；新卡的历史 = 自己 + 前身卡的日志（见 [SrsDbStore.history]）。
  /// 认源类型与写入在同一个独占区里；内核再逐条核对笔记确是源类型，不是就整笔回滚。
  Future<void> storeChangeNoteType({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> fieldMap,
    required Map<String, String?> templateMap,
  }) => runExclusive(() async {
    final SrsNoteTypeView from = await storeSourceTypeOf(noteIds);
    final SrsNoteTypeView to = await _requireType(targetTypeId);
    if (from.id == to.id) return;
    await writeRetype(
      SrsRetypePlan(
        noteIds: noteIds.toSet().toList(),
        from: from,
        to: to,
        fieldMap: fieldMap,
        templateMap: templateMap,
      ),
      checkpoint: (name: to.name, reason: 'note_type'),
    );
  });

  /// [SrsCollection.sourceTypeOf] 的本机实现：按块（[chunk] 条）只读笔记缓存的 ID 与类型两列，不物化笔记（BUG-5940）。
  Future<SrsNoteTypeView> storeSourceTypeOf(
    List<String> noteIds, {
    @visibleForTesting int chunk = _kNoteTypeChangeChunk,
  }) async {
    if (noteIds.isEmpty) throw ArgumentError('no notes');
    final List<String> ids = noteIds.toSet().toList();
    // 缓存行里是规范 ID（`notes` 读不回显别名表）：没对上的 ID 才问一次规范 ID（同步并过来的别名成员，少见）。
    final Set<String> found = <String>{};
    String? typeId;
    for (int at = 0; at < ids.length; at += chunk) {
      final SrsColumns c = await noteColumns(
        const <String>['id', 'note_type_id'],
        <String, Object?>{'ids': ids.sublist(at, min(at + chunk, ids.length))},
      );
      final SrsStringColumn id = c.strings('id');
      final SrsStringColumn type = c.strings('note_type_id');
      for (int i = 0; i < c.rows; i++) {
        found.add(id[i]);
        if (typeId != null && typeId != type[i]) {
          throw ArgumentError('notes have different note types');
        }
        typeId = type[i];
      }
    }
    final List<String> unmatched = <String>[
      for (final String id in ids)
        if (!found.contains(id)) id,
    ];
    final Map<String, String> canon = await srsCanonicalIdMap(
      unmatched,
      canonicalIds,
    );
    for (final String id in unmatched) {
      if (!found.contains(canon[id])) {
        throw ArgumentError.value(id, 'noteId', 'not found');
      }
    }
    final SrsNoteTypeView? t = await noteType(typeId!);
    if (t == null) throw ArgumentError.value(typeId, 'noteTypeId');
    return t;
  }
}

/// 预演 / 认源类型一块读几条笔记的缓存行（SQLite IN 列表的上限内）。
const int _kNoteTypeChangeChunk = 500;

/// 笔记类型上复习会话可达的那几个流程（模板编辑器保存、字段说明）：只用
/// [SrsCollection] 的成员，所以本机库与远程库同一份实现。结构编辑（加删字段 / 模板、建删类型）在
/// [SrsNoteTypeStoreOps]，只在本机库上开。
extension SrsNoteTypeSessionOps on SrsCollection {
  Future<SrsNoteTypeView> _requireType(String id) async {
    final SrsNoteTypeView? t = await noteType(id);
    if (t == null || t.deletedAt != null) {
      throw ArgumentError.value(id, 'noteTypeId', 'note type not found');
    }
    return t;
  }

  /// 改字段说明：写独立的说明键（[SrsFieldKeys.fieldDescription]），不动字段定义。
  /// 说明没变时不写记录；清空写空串（与「从没写过」可区分，导入不会把它复活）。
  Future<void> setFieldDescription(
    String noteTypeId,
    String fieldId,
    String description,
  ) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final SrsFieldDef? f = t.fieldById(fieldId);
    if (f == null) throw ArgumentError.value(fieldId, 'fieldId');
    final String next = description.trim();
    if (next == f.description) return;
    await writeEdits(<SrsEditSpec>[
      SrsEditSpec(
        SrsEntityKind.noteType,
        noteTypeId,
        SrsFieldKeys.fieldDescription(fieldId),
        next,
      ),
    ]);
  }

  /// 模板编辑器的一次保存：模板正文、类型 CSS、若干字段说明合成**一次** [writeEdits]（一个事务、
  /// 一次缓存刷新）。以前三类各写一次，每次各刷新一遍缓存。没变的项不写（[front] / [back] / [css]
  /// 为 null = 不改；字段说明与现值相同、或字段已不存在的跳过）。返回是否写了记录。
  Future<bool> saveTemplateEdits(
    String noteTypeId,
    String templateId, {
    String? front,
    String? back,
    String? css,
    Map<String, String> fieldDescriptions = const <String, String>{},
  }) async {
    final SrsNoteTypeView t = await _requireType(noteTypeId);
    final List<SrsEditSpec> edits = <SrsEditSpec>[];
    if (front != null || back != null) {
      final SrsTemplateDef? tpl = t.templates
          .where((SrsTemplateDef x) => x.id == templateId)
          .firstOrNull;
      if (tpl == null) throw ArgumentError.value(templateId, 'templateId');
      edits.add(
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.templateDef(templateId),
          tpl.copyWith(front: front, back: back).toValue(),
        ),
      );
    }
    if (css != null && css != t.css) {
      edits.add(
        SrsEditSpec(SrsEntityKind.noteType, noteTypeId, SrsFieldKeys.css, css),
      );
    }
    for (final MapEntry<String, String> e in fieldDescriptions.entries) {
      final SrsFieldDef? f = t.fieldById(e.key);
      final String next = e.value.trim();
      if (f == null || next == f.description) continue;
      edits.add(
        SrsEditSpec(
          SrsEntityKind.noteType,
          noteTypeId,
          SrsFieldKeys.fieldDescription(e.key),
          next,
        ),
      );
    }
    if (edits.isEmpty) return false;
    await writeEdits(edits);
    return true;
  }
}
