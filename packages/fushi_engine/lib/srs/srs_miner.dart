/// 挖词目标「Fushi 复习」的落卡核心（app 与无头服务端共用）：一次制卡写进 [SrsDbStore]。
///
/// [SrsMiner] 的字段渲染与 Anki 三个后端是同一套 [AnkiNoteComposer]（`renderMediaPayload` →
/// `buildMinedFields`），映射固定用 Lapis 的默认映射，按 [srsLapisFieldId] 换成 SRS 的 fieldId；媒体（单词音频、
/// 句子音频、截图 / 封面、词典图片）存进 [SrsMediaStore]，字段里的引用换成存储后的内容哈希文件名。查重用 SRS 的
/// 词状态（词形 + 读音，同形异读不算重复）。app 侧的装饰层（`SrsMiningAnkiRepository`）在 app 的 srs_mining.dart。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_canonical_ids.dart';
import 'package:fushi_engine/srs/srs_core_workers.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;

/// 制卡上下文 → 笔记出处（拿不到定位时为 manual）。
///
/// 书 / 有声书 / 视频 / 在线视频带上 [AnkiMiningContext.seriesTitle]（系列 / 合集名）：出处按「系列 → 集」两级
/// 分组（反馈 MCJLSBR5Wg），定位字段不受影响。漫画的作品身份（mangaKey）本身就是系列、章节是下一级，不另带。
SrsSourceRef srsSourceRefFromMiningContext(
  AnkiMiningContext context, {
  String? sourceLanguage,
}) {
  final SrsSourceRef original = _miningOrigin(context);
  final String code =
      sourceLanguage?.trim().toLowerCase().split(RegExp('[-_]')).first ?? '';
  if (code == 'und' || !RegExp(r'^[a-z]{2,3}$').hasMatch(code)) return original;
  return SrsSourceRef(original.kind, <String, Object?>{
    ...original.data,
    'sourceLanguage': code,
  });
}

SrsSourceRef _miningOrigin(AnkiMiningContext context) {
  final CardSourceLink? link = context.sourceLink;
  final String? title = (context.documentTitle?.trim().isEmpty ?? true)
      ? null
      : context.documentTitle!.trim();
  final String? series = context.seriesTitle;
  if (link != null) {
    switch (link.kind) {
      case CardSourceKind.book:
        final String bookKey = link.bookKey ?? link.uid;
        if (link.chapterIndex == null &&
            link.charOffset == null &&
            link.startMs != null) {
          // 有声书时间轴（没有正文定位）。
          return SrsSourceRef.media(
            kind: SrsSourceKind.audiobook,
            mediaKey: bookKey,
            startMs: link.startMs!,
            endMs: link.endMs,
            title: title,
            seriesTitle: series,
          );
        }
        return SrsSourceRef.book(
          bookKey: bookKey,
          sectionIndex: link.chapterIndex ?? 0,
          charStart: link.charOffset ?? 0,
          charLength: link.charLength,
          title: title,
          seriesTitle: series,
        );
      case CardSourceKind.manga:
        return SrsSourceRef.manga(
          mangaKey: link.bookKey ?? link.uid,
          chapterKey: link.chapterId ?? '${link.chapterIndex ?? 0}',
          page: link.pageIndex ?? 0,
          title: title,
        );
      case CardSourceKind.video:
        final int start = context.clipStartMs ?? link.startMs ?? 0;
        final int? end = context.clipEndMs ?? link.endMs;
        final SrsSourceRef? online = _onlineVideoRef(
          link.uid,
          start,
          end,
          title,
          series,
        );
        if (online != null) return online;
        return SrsSourceRef.media(
          kind: SrsSourceKind.video,
          // 指纹（整文件 sha256）跨设备稳定；旧链接没有时退回库 uid。
          mediaKey: link.fingerprint ?? link.uid,
          startMs: start,
          endMs: end,
          title: title,
          seriesTitle: series,
        );
      case CardSourceKind.game:
        return SrsSourceRef(SrsSourceKind.game, <String, Object?>{
          'gameId': link.uid,
          if (title != null) 'title': title,
        });
      case CardSourceKind.music:
        return SrsSourceRef.media(
          kind: SrsSourceKind.music,
          mediaKey: link.uid,
          startMs: context.clipStartMs ?? link.startMs ?? 0,
          endMs: context.clipEndMs ?? link.endMs,
          title: title,
        );
    }
  }
  // 外部网页（app 内浏览器制卡）：没有库内定位时按网址记出处。
  final Uri? webUrl = AnkiHandlebarRenderer.webSourceUrlOf(context.sourceUrl);
  if (webUrl != null) {
    return SrsSourceRef.web(webUrl.toString(), title: title);
  }
  if (context.source == AnkiMiningSource.game) {
    return SrsSourceRef(SrsSourceKind.game, <String, Object?>{
      if (title != null) 'title': title,
    });
  }
  return SrsSourceRef(SrsSourceKind.manual, <String, Object?>{
    if (title != null) 'title': title,
  });
}

/// Aniyomi 在线视频的库 uid：`anime-source:<扩展包>:<源 id>:<源内集 URL>`。
SrsSourceRef? _onlineVideoRef(
  String uid,
  int start,
  int? end,
  String? title,
  String? series,
) {
  const String prefix = 'anime-source:';
  if (!uid.startsWith(prefix)) return null;
  final List<String> parts = uid.substring(prefix.length).split(':');
  if (parts.length < 3) return null;
  return SrsSourceRef.onlineVideo(
    sourceId: '${parts[0]}:${parts[1]}',
    // 作品 URL 不在集 uid 里；集 URL 本身就是源内稳定身份。
    animeUrl: '',
    episodeUrl: parts.sublist(2).join(':'),
    startMs: start,
    endMs: end,
    title: title,
    seriesTitle: series,
  );
}

/// [SrsMiningDestination] 解析后真正落地的牌组 / 笔记类型。
class SrsResolvedMiningDestination {
  const SrsResolvedMiningDestination({
    required this.deckId,
    required this.deckName,
    required this.noteType,
    required this.deckFellBack,
    required this.noteTypeFellBack,
    this.destination,
    this.requestedNoteTypeFallback,
  });

  final String deckId;
  final String? deckName;

  /// 解析时用的落点（ID 已换成规范 ID，见 [resolveSrsMiningDestination]）；字段映射按它的键查。null = 调用方
  /// 自己造的结果（测试 / 远端），按原样的偏好查。
  final SrsMiningDestination? destination;

  /// null = 内置 Lapis。
  final SrsNoteTypeView? noteType;

  /// 偏好里选的牌组 / 笔记类型已被删除（或不可用），回落到默认牌组 / Lapis。
  final bool deckFellBack;
  final bool noteTypeFellBack;

  /// 这一次的制卡方案点名了笔记类型（`requestedNoteTypeName`），但这个库里没有（或没有字段、
  /// 做不出卡），卡落在了偏好的笔记类型上：为点名的那个名字，否则 null。制卡结果据此报
  /// [MineOutcome.noteTypeFallback]——与 Anki 后端的 `AnkiSettings.noteTypeFallbackFor` 同一语义。
  final String? requestedNoteTypeFallback;

  bool get usesLapis => noteType == null;
}

/// 把偏好解析成落地位置：选中的牌组 / 笔记类型不存在（被删）时回落默认牌组 / Lapis。
/// 没有字段的笔记类型做不出卡，同样回落 Lapis。
///
/// 偏好里存的 ID 先向内核换成规范 ID（G9-6，srs_canonical_ids.dart）：补盐 / 并入之后旧的成员 ID 在牌组树里查不到，
/// 不换的话用户选的牌组会被当成「已删除」回落默认。归一不到的（真删了）原样，照旧回落。
///
/// [requestedDeckName]：「高级制卡」为这一张卡选的牌组（[MiningRequestOverrides.deckName]，
/// 复习牌组的「父::子」全名，对话框列的就是全名）。按全名在现存牌组里命中就用它，
/// 不改偏好；命中不了（对端发来的名字 / 牌组刚被改名删掉）回落偏好里的牌组，不新建
/// 牌组——与 Anki 后端 `resolveTargetDeck` 同口径（反馈 0h0e_6fqhY：此前 SRS 路径
/// 完全不读这个覆写，对话框里的牌组选择是摆设）。
Future<SrsResolvedMiningDestination> resolveSrsMiningDestination(
  SrsDbStore store,
  SrsMiningDestination stored, {
  String? requestedDeckName,
  String? requestedNoteTypeName,
}) async {
  final SrsMiningDestination destination =
      await srsCanonicalizeMiningDestination(
        stored,
        srsStoreCanonicalIds(store),
      );
  final SrsDeckTree tree = await store.deckTree();
  final String requested = requestedDeckName?.trim() ?? '';
  final String? requestedId = requested.isEmpty
      ? null
      : tree.decks
            .map((SrsDeckView d) => d.id)
            .where((String id) => tree.fullName(id) == requested)
            .firstOrNull;
  final bool wantsDeck = destination.deckId.isNotEmpty;
  final bool deckExists = wantsDeck && tree[destination.deckId] != null;
  final String deckId =
      requestedId ?? (deckExists ? destination.deckId : store.defaultDeckId);

  SrsNoteTypeView? noteType;
  bool noteTypeFellBack = false;
  // 这一次的制卡方案点名的笔记类型（拍板台 b1JDe8McbS，按名字，与卡组覆盖同一纪律：
  // 找不到 / 已删就照偏好走，不新建）。
  final String requestedType = requestedNoteTypeName?.trim() ?? '';
  String? requestedTypeId;
  if (requestedType.isNotEmpty) {
    for (final SrsNoteTypeView v in await store.noteTypes()) {
      if (v.name == requestedType && v.deletedAt == null) {
        requestedTypeId = v.id;
        break;
      }
    }
  }
  // 从没选过（空串）= 内置 Fushi 卡片（2026-10-16 起的默认）；用户明确选过的（含 Lapis）原样。
  final bool chosen =
      requestedTypeId != null || destination.noteTypeId.isNotEmpty;
  final String typeId =
      requestedTypeId ??
      (destination.noteTypeId.isNotEmpty
          ? destination.noteTypeId
          : store.fushiCardNoteTypeId);
  if (typeId != store.lapisNoteTypeId) {
    final SrsNoteTypeView? view = await store.noteType(typeId);
    if (view != null && view.deletedAt == null && view.fields.isNotEmpty) {
      noteType = view;
    } else {
      // 内置 Fushi 卡片缺席（内置记录尚未播种）不算「选的被删了」，静默回落 Lapis。
      noteTypeFellBack = chosen;
    }
  }
  // 点名的类型这里没有，或有但做不出卡（没有字段 → 回落了 Lapis）。点名的就是 Lapis 不算。
  final bool requestedTypeUsed =
      requestedTypeId != null &&
      (requestedTypeId == store.lapisNoteTypeId ||
          noteType?.id == requestedTypeId);
  return SrsResolvedMiningDestination(
    deckId: deckId,
    deckName: tree[deckId] == null ? null : tree.fullName(deckId),
    noteType: noteType,
    deckFellBack: requestedId == null && wantsDeck && !deckExists,
    noteTypeFellBack: noteTypeFellBack,
    destination: destination,
    requestedNoteTypeFallback: requestedType.isEmpty || requestedTypeUsed
        ? null
        : requestedType,
  );
}

/// [type]（null / 与 [store] 的 Lapis 同 id = 内置 Lapis）制卡时实际用的字段映射（fieldId → 制卡
/// 占位符）。内置类型（Lapis、Fushi 卡片）固定用各自的默认映射（按字段键定位，不受改名影响）；
/// 其它类型用按类型存的映射，按 [canonical]（已换成规范 ID 的落点）的键查。制卡与制卡方案编辑器
/// （[srsMiningSchemeFieldsFor]）共用这一处。
Map<String, String> srsMiningMappingFor(
  SrsDbStore store,
  SrsNoteTypeView? type,
  SrsMiningDestination canonical,
) => type == null || type.id == store.lapisNoteTypeId
    ? srsMiningFieldMappingsFor(
        builtinKey: kSrsBuiltinLapisKey,
        profileUid: store.profileUid,
      )
    : srsMiningFieldMappingsFor(
        type: type,
        builtinKey: type.builtinKey,
        profileUid: store.profileUid,
        stored: canonical.fieldMappingsByType[type.id],
      );

/// [type] 的 fieldId → 字段名，给共享渲染里**按字段名**判定的规则用（制卡位置落
/// MiscInfo，[AnkiNoteComposer.charPositionTargetField]），也是制卡方案按字段名换模板
/// （[MiningRequestOverrides.applyFieldTemplates]）与卡型开关（[applyCardType]、制卡方案
/// 编辑器的卡型选项）的名字口径：SRS 的映射键是 fieldId，不换回名字就永远匹配不上。
///
/// 给这个类型的**全部**字段：内置类型（Lapis、Fushi 卡片）按模板的字段清单
/// （[AnkiNoteTypeTemplate.fields]，与播种同源，见 `srsBuiltinNoteTypeIn`）给字段键（`MiscInfo` /
/// `Source`，不受用户改名影响）；其它类型给字段名。不能用出厂映射的键代替字段清单——出厂映射
/// 故意不含 `IsAudioCard` / `IsSentenceCard` / `IsClickCard` 等开关（BUG-6273：制卡按钮选不到听力卡）。
Map<String, String> srsMiningFieldNamesFor(
  SrsDbStore store,
  SrsNoteTypeView? type,
) {
  final bool lapis = type == null || type.id == store.lapisNoteTypeId;
  final SrsBuiltinNoteTypeSpec? builtin = srsBuiltinNoteTypeSpec(
    lapis ? kSrsBuiltinLapisKey : type.builtinKey,
  );
  if (builtin != null) {
    return <String, String>{
      for (final String fieldKey in builtin.template.fields)
        srsBuiltinFieldId(store.profileUid, builtin.key, fieldKey): fieldKey,
    };
  }
  return <String, String>{
    for (final SrsFieldDef f in type!.fields) f.id: f.name,
  };
}

/// 制卡方案编辑器（拍板台 b1JDe8McbS）列给 [type] 的字段：方案里按这个名字记模板，
/// [template] 是不覆盖时制卡继承的模板。与制卡同一份名字 / 映射口径，按字段顺序。
List<({String name, String template})> srsMiningSchemeFieldsFor(
  SrsDbStore store,
  SrsNoteTypeView? type,
  SrsMiningDestination canonical,
) {
  final Map<String, String> mapping = srsMiningMappingFor(
    store,
    type,
    canonical,
  );
  return <({String name, String template})>[
    for (final MapEntry<String, String> e in srsMiningFieldNamesFor(
      store,
      type,
    ).entries)
      (name: e.value, template: mapping[e.key] ?? ''),
  ];
}

/// 非 Lapis 笔记类型实际生效的字段映射（fieldId → 模板）：用户映射过的字段用用户的
/// （映射成空串 = 明确不填）；没映射过的按字段名猜（[srsGuessFieldMapping]：Lapis
/// 同名字段沿用 Lapis 默认模板，常见的「Front / Word / 单词」「Back / 意味」等
/// 同义名对到对应的制卡内容槽）；猜不到的留空。
///
/// 此前只认与 Lapis **完全同名**的字段，自建的「正面 / 背面」「Front / Back」类型
/// 设为挖词目标后所有字段都是「未映射」，不配置就制出空卡（截图巡检）。猜测只是
/// 默认值、不落库：用户在设置里改过的映射一律优先。
Map<String, String> srsEffectiveFieldMappings(
  SrsNoteTypeView noteType,
  Map<String, String>? stored,
) => <String, String>{
  for (final SrsFieldDef f in noteType.fields)
    f.id: stored?[f.id] ?? srsGuessFieldMapping(f.name) ?? '',
};

/// 制卡时字段实际用的映射（fieldId → 制卡占位符）：内置类型（[builtinKey] 非空）固定用各自的
/// 默认映射（按字段键定位，不受改名影响）；其它类型走 [srsEffectiveFieldMappings]。
/// 制卡与字段说明页（「制卡时自动填入什么」）共用这一处。
Map<String, String> srsMiningFieldMappingsFor({
  SrsNoteTypeView? type,
  required String? builtinKey,
  required String profileUid,
  Map<String, String>? stored,
}) {
  final SrsBuiltinNoteTypeSpec? builtin = srsBuiltinNoteTypeSpec(builtinKey);
  if (builtin != null) {
    return <String, String>{
      for (final MapEntry<String, String> e
          in builtin.defaultFieldMappings.entries)
        srsBuiltinFieldId(profileUid, builtin.key, e.key): e.value,
    };
  }
  return type == null
      ? const <String, String>{}
      : srsEffectiveFieldMappings(type, stored);
}

/// 按字段名猜一个制卡内容槽：经唯一的字段角色启发表（[fieldRoleFor]，只认 [FieldRoleConsumer.reviewMiningGuess] 的范围：Lapis / Fushi 卡片同名
/// 字段与常见同义名，大小写 / 分隔符不敏感）认出角色，取它的默认占位符。猜不到返回 null。
String? srsGuessFieldMapping(String fieldName) => fieldRoleFor(
  fieldName,
  FieldRoleConsumer.reviewMiningGuess,
)?.defaultMapping;

/// 必须映射的字段：第一个字段（为空时制卡被拒，与 Anki 同规则）+ 任一卡片模板
/// **正面**直接引用的字段（`{{字段}}` / `{{kanji:字段}}`；只出现在 `{{#字段}}`
/// 条件段里的不算）——正面为空的卡片不会生成，那张卡就白建了。
Set<String> srsRequiredFieldIds(SrsNoteTypeView noteType) {
  final List<SrsFieldDef> fields = noteType.fields;
  if (fields.isEmpty) return const <String>{};
  final Map<String, String> idByName = <String, String>{
    for (final SrsFieldDef f in fields) f.name: f.id,
  };
  final Set<String> out = <String>{fields.first.id};
  final RegExp ref = RegExp(r'\{\{([^{}#^/!][^{}]*)\}\}');
  for (final SrsTemplateDef tpl in noteType.templates) {
    for (final RegExpMatch m in ref.allMatches(tpl.front)) {
      final String raw = m.group(1)!.trim();
      final String name = raw.substring(raw.lastIndexOf(':') + 1).trim();
      final String? id = idByName[name];
      if (id != null) out.add(id);
    }
  }
  return out;
}

// Lazy per-isolate state. The job captures only the glossary strings.
final GlossaryRuleCache _miningRules = GlossaryRuleCache();

Future<MiningGlossaries> _prepareGlossaries(
  int address,
  String? libraryPath,
  MiningGlossaries input,
) => SrsCoreWorkers.of(libraryPath).run<MiningGlossaries>(
  address,
  (SrsCore _) => slimMiningGlossaries(input, rules: _miningRules),
  lane: SrsCoreLane.glossary,
);

/// 一次制卡落进 Fushi 复习（见文件头）。永不抛：失败一律变成 [MineOutcome]。
class SrsMiner with AnkiNoteComposer {
  SrsMiner({
    required this.store,
    required this.media,
    this.destination = const SrsMiningDestination(),
  });

  final SrsDbStore store;
  final SrsMediaStore media;
  final SrsMiningDestination destination;

  /// [destination] 换成规范 ID（G9-6，一条 `canonical_ids`）：字段映射按笔记类型的**规范** ID 查，偏好里还是成员
  /// ID 时（作品级覆盖层、别的配置的视图、开库归一之前、`bindingChanged` 之后还没重归一）也查得到。每个要查映射的
  /// 入口（制卡、覆写、取字段、按类型列映射）现问一次，不缓存在实例上。
  Future<SrsMiningDestination> _canonicalDestination() =>
      srsCanonicalizeMiningDestination(
        destination,
        srsStoreCanonicalIds(store),
      );

  /// 这个词（词形 + 读音）SRS 里有没有卡。读音为空时按词形匹配。
  Future<bool> isDuplicate(String expression, String reading) async {
    if (expression.trim().isEmpty) return false;
    final Map<String, SrsTermStatus> hit = await store.lookupTermStatus(
      <SrsTermQuery>[
        SrsTermQuery(expression, reading.trim().isEmpty ? null : reading),
      ],
    );
    return hit.isNotEmpty;
  }

  /// 同词（词形 + 读音，口径同 [isDuplicate]）的全部现存笔记，新建的在前。
  Future<List<SrsNoteCacheRow>> matchingNotes(
    String expression,
    String reading,
  ) async {
    if (expression.trim().isEmpty) return const <SrsNoteCacheRow>[];
    final SrsTermQuery q = SrsTermQuery(
      expression,
      reading.trim().isEmpty ? null : reading,
    );
    final String key = q.termKey;
    if (key.isEmpty) return const <SrsNoteCacheRow>[];
    final List<SrsNoteCacheRow> rows = await store.noteRows(<String, Object?>{
      'termKey': key,
      'alive': true,
    });
    final String rk = q.readingKey;
    return rows
        .where(
          (SrsNoteCacheRow n) =>
              rk.isEmpty || n.readingKey.isEmpty || n.readingKey == rk,
        )
        .toList()
      ..sort(
        (SrsNoteCacheRow a, SrsNoteCacheRow b) =>
            b.createdAt.compareTo(a.createdAt),
      );
  }

  /// 一条现存笔记及其笔记类型（不存在 / 已删为 null）。
  /// 覆写成功提示里的牌组名：笔记的首选牌组（[SrsNoteView.deckId]）；首选牌组为空或已删（卡片早挪到别的牌组）时
  /// 取它的卡片实际所在的牌组（按 cloze 序号、卡片 ID 取第一张能认出牌组的卡）。都认不出给 null，提示走不带牌组名的
  /// 文案（反馈 OGj5irRpo7：以前认不出首选牌组就显示「卡片已覆盖到『』」）。
  Future<String?> _landedDeckName(String noteId, String? preferred) async {
    final SrsDeckTree tree = await store.deckTree();
    if (preferred != null && tree[preferred] != null) {
      return tree.fullName(preferred);
    }
    final List<SrsCardCacheRow> cards =
        <SrsCardCacheRow>[...await store.cardsOfNote(noteId)]
          ..sort((SrsCardCacheRow a, SrsCardCacheRow b) {
            final int byOrd = a.clozeOrd.compareTo(b.clozeOrd);
            return byOrd != 0 ? byOrd : a.id.compareTo(b.id);
          });
    for (final SrsCardCacheRow c in cards) {
      if (tree[c.deckId] != null) return tree.fullName(c.deckId);
    }
    return null;
  }

  Future<(SrsNoteView, SrsNoteTypeView)?> _live(String noteId) async {
    final SrsNoteView? note = await store.note(noteId);
    if (note == null || note.deletedAt != null) return null;
    final SrsNoteTypeView? type = await store.noteType(note.noteTypeId);
    if (type == null) return null;
    return (note, type);
  }

  /// 现存笔记的字段（字段名 → 值）；不存在 / 已删为 null。
  ///
  /// 释义样式去重的引用行展开回内联 `<style>`：调用方（制卡回填出处卡片的乐观并发检查）
  /// 拿到的与它写进来的逐字节相同。
  Future<Map<String, String>?> fieldsByName(String noteId) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) return null;
    final (SrsNoteView note, SrsNoteTypeView type) = live;
    return <String, String>{
      for (final SrsFieldDef f in type.fields)
        f.name: await store.expandStyles(note.field(f.id)),
    };
  }

  /// 现存笔记的笔记类型 / 牌组 / 标签；不存在 / 已删为 null。
  Future<MinedNoteMeta?> noteMeta(String noteId) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) return null;
    final (SrsNoteView note, SrsNoteTypeView type) = live;
    final SrsDeckTree tree = await store.deckTree();
    return MinedNoteMeta(
      noteTypeName: type.name,
      deckNames: <String>{
        for (final SrsCardCacheRow c in await store.cardsOfNote(noteId))
          if (tree[c.deckId] != null) tree.fullName(c.deckId),
      }.toList()..sort(),
      tags: note.tags,
    );
  }

  /// 按字段名写一条现存笔记的部分字段（未给出的字段、标签、排程都不动）。
  Future<void> writeFieldsByName(
    String noteId,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) {
      throw const AnkiSourceNoteException('Fushi review note not found');
    }
    final Map<String, String> idByName = <String, String>{
      for (final SrsFieldDef f in live.$2.fields) f.name: f.id,
    };
    for (final String name in fields.keys) {
      if (!idByName.containsKey(name)) {
        throw AnkiSourceNoteException('Fushi review note has no field "$name"');
      }
    }
    await store.updateNote(
      noteId,
      fieldsById: <String, String>{
        for (final MapEntry<String, String> e in fields.entries)
          idByName[e.key]!: e.value,
      },
      tags: nsfwCover && !ankiTagsMarkNsfw(live.$1.tags)
          ? <String>[...live.$1.tags, kAnkiNsfwTag]
          : null,
    );
  }

  /// 字段里出现 [sourceId] 的现存笔记（只是候选：调用方再解析 href 确认身份）。
  Future<List<String>> sourceNoteCandidates(String sourceId) async {
    final List<String> out = <String>[];
    for (final String id in await store.sourceNoteCandidates(sourceId)) {
      if (await _live(id) != null) out.add(id);
    }
    return out;
  }

  bool _isLapis(SrsNoteTypeView? type) =>
      type == null || type.id == store.lapisNoteTypeId;

  /// [type] 对外的笔记类型名：内置 Lapis 一律叫 [LapisNoteType.modelName]（与
  /// [_renderFor] 交给渲染的名字同一口径），其余用它自己的名字。
  String _noteTypeNameOf(SrsNoteTypeView type) =>
      _isLapis(type) ? LapisNoteType.modelName : type.name;

  /// 现存笔记的笔记类型名（覆写字段选择按它记，反馈 nWWjBp3Clo）；不存在 / 已删为 null。
  Future<String?> noteTypeNameOf(String noteId) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    return live == null ? null : _noteTypeNameOf(live.$2);
  }

  /// 按笔记类型查制卡时实际用的字段映射（fieldId → 制卡占位符，同 [_mappingFor]）：先把落点换成规范 ID（一次），
  /// 返回的查表函数可对多个类型反复用。
  Future<Map<String, String> Function(SrsNoteTypeView type)>
  miningFieldMappingLookup() async {
    final SrsMiningDestination canonical = await _canonicalDestination();
    return (SrsNoteTypeView type) => _mappingFor(type, canonical);
  }

  /// 笔记类型 → 渲染用的字段映射（键 = fieldId）。内置类型（Lapis、Fushi 卡片）固定用
  /// 各自的默认映射（按字段键定位，不受改名影响）；其它类型用按类型存的映射，按 [canonical]
  /// （已换成规范 ID 的落点，[_canonicalDestination]）的键查。
  Map<String, String> _mappingFor(
    SrsNoteTypeView? type,
    SrsMiningDestination canonical,
  ) => srsMiningMappingFor(store, type, canonical);

  Map<String, String> _fieldNamesFor(SrsNoteTypeView? type) =>
      srsMiningFieldNamesFor(store, type);

  /// 这一次制卡实际用的字段映射（键 = fieldId）。渲染（[_renderFor]）与「这张卡要哪些媒体」
  /// 的预判（[effectiveFieldMappings] / [fieldMappingsOfNote]）共用这一处，两边不会各算各的：出厂 / 用户映射依次叠设置卡型、按钮字段模板、
  /// 按钮卡型（[MiningRequestOverrides.effectiveMapping]，与 Anki 后端同一实现）。卡型开关不在
  /// 内置类型的出厂映射里，所以「键 → 字段名」用 [_fieldNamesFor]（这个类型的全部字段）。
  Map<String, String> _effectiveMappingFor(
    SrsNoteTypeView? noteType,
    SrsMiningDestination canonical,
    AnkiSettings settings,
    MiningRequestOverrides? overrides,
  ) => MiningRequestOverrides.effectiveMapping(
    _mappingFor(noteType, canonical),
    overrides: overrides,
    settingsCardType: settings.cardType,
    fieldNameOfKey: _fieldNamesFor(noteType),
  );

  /// 同一套渲染（媒体存进 [media]，字段键 = fieldId）。[mapping] 是这一次的实际映射
  /// （[_effectiveMappingFor]）。标签、紧凑释义等其余设置沿用用户的制卡设置。
  Future<RenderedMinedFields> _renderFor({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    required SrsNoteTypeView? noteType,
    required Map<String, String> mapping,
    bool keepEmpty = false,
  }) => _render(
    settings: settings.copyWith(
      fieldMappings: mapping,
      selectedNoteTypeName: _isLapis(noteType)
          ? LapisNoteType.modelName
          : noteType!.name,
    ),
    payload: payload,
    context: context,
    keepEmpty: keepEmpty,
    fieldNames: _fieldNamesFor(noteType),
  );

  static MineOutcome? _parse(
    String rawPayloadJson,
    void Function(AnkiMiningPayload) onPayload,
  ) {
    try {
      onPayload(
        AnkiMiningPayload.fromJson(
          Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map),
        ),
      );
      return null;
    } catch (e, stack) {
      return MineOutcome.failure(
        'Invalid card data (payload parse failed): $e',
        error: e,
        stackTrace: stack,
      );
    }
  }

  /// 这张卡将落进的牌组全名（与 [mine] 同一套解析：「高级制卡」覆写 → 偏好 → 默认牌组）。
  /// 后台制卡入队时给提示用；解析不出名字（载荷坏了 / 牌组树里没有）为空串。
  Future<String> destinationDeckName(String rawPayloadJson) async {
    String? requested;
    _parse(
      rawPayloadJson,
      (AnkiMiningPayload p) => requested = p.overrides?.deckName,
    );
    return await targetDeckName(requested) ?? '';
  }

  /// 点名 [requested]（null = 不点名）时卡落进的牌组全名；牌组树里没有时为 null。
  Future<String?> targetDeckName(String? requested) async =>
      (await resolveSrsMiningDestination(
        store,
        destination,
        requestedDeckName: requested,
      )).deckName;

  /// 这张卡将落进的笔记类型实际用的字段映射（与 [mine] 同一套解析：「高级制卡」选的笔记类型
  /// → 偏好 → 内置 Lapis，再叠设置卡型与这一次的字段模板 / 卡型，见 [_effectiveMappingFor]）。键 = fieldId，值 = 模板。制卡入口据此判断
  /// 有没有字段要句子音频等媒体——复习有自己的按类型映射，与 Anki 的映射无关。
  Future<Map<String, String>> effectiveFieldMappings(
    AnkiSettings settings,
    MiningRequestOverrides? overrides,
  ) async {
    final SrsResolvedMiningDestination target =
        await resolveSrsMiningDestination(
          store,
          destination,
          requestedDeckName: overrides?.deckName,
          requestedNoteTypeName: overrides?.noteTypeName,
        );
    final SrsMiningDestination canonical =
        target.destination ?? await _canonicalDestination();
    return _effectiveMappingFor(
      target.noteType,
      canonical,
      settings,
      overrides,
    );
  }

  /// 新建一张卡时各字段会填什么（[AnkiNoteComposer.previewCardFields]）：落点、映射与 [_mine] 同一套
  /// 解析，只渲染，不落卡、不存媒体。
  Future<List<MinedFieldPreview>> previewCard({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
  }) async {
    final MiningRequestOverrides? overrides = payload.overrides;
    final SrsResolvedMiningDestination target =
        await resolveSrsMiningDestination(
          store,
          destination,
          requestedDeckName: overrides?.deckName,
          requestedNoteTypeName: overrides?.noteTypeName,
        );
    return previewCardFields(
      preparedGlossaries: await _offloadedGlossaries(payload),
      settings: settings.copyWith(
        fieldMappings: _effectiveMappingFor(
          target.noteType,
          target.destination ?? await _canonicalDestination(),
          settings,
          overrides,
        ),
      ),
      payload: payload,
      context: context,
      fieldNames: _fieldNamesFor(target.noteType),
    );
  }

  /// 现存笔记 [noteId] 被覆写（[overwrite]）/ 出处改卡（[prepareFieldsFor]）时实际用的
  /// 字段映射：按**它自己的**笔记类型解析，与那两处渲染同一套（内置 Lapis 用内置映射），
  /// 与当前制卡落点选了哪种类型无关。不存在 / 已删为 null。
  Future<Map<String, String>?> fieldMappingsOfNote(
    String noteId,
    AnkiSettings settings,
    MiningRequestOverrides? overrides,
  ) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) return null;
    final SrsNoteTypeView type = live.$2;
    return _effectiveMappingFor(
      _isLapis(type) ? null : type,
      await _canonicalDestination(),
      settings,
      overrides,
    );
  }

  Future<MineOutcome> mine({
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    try {
      return await _mine(settings, rawPayloadJson, context);
    } on Exception catch (e, stack) {
      return MineOutcome.failure(
        'Fushi review: $e',
        error: e,
        stackTrace: stack,
      );
    }
  }

  Future<MineOutcome> _mine(
    AnkiSettings settings,
    String rawPayloadJson,
    AnkiMiningContext context,
  ) async {
    late final AnkiMiningPayload payload;
    final MineOutcome? invalid = _parse(
      rawPayloadJson,
      (AnkiMiningPayload p) => payload = p,
    );
    if (invalid != null) return invalid;
    final bool allowDuplicate = settings.allowDupes || payload.allowDuplicate;
    if (!allowDuplicate &&
        await isDuplicate(payload.expression, payload.reading)) {
      return const MineOutcome.duplicate();
    }

    final SrsResolvedMiningDestination target =
        await resolveSrsMiningDestination(
          store,
          destination,
          requestedDeckName: payload.overrides?.deckName,
          requestedNoteTypeName: payload.overrides?.noteTypeName,
        );
    final SrsMiningDestination canonical =
        target.destination ?? await _canonicalDestination();
    final SrsNoteTypeView? noteType = target.noteType;
    final Map<String, String> mapping = _effectiveMappingFor(
      noteType,
      canonical,
      settings,
      payload.overrides,
    );
    final RenderedMinedFields rendered = await _renderFor(
      settings: settings,
      payload: payload,
      context: context,
      noteType: noteType,
      mapping: mapping,
    );
    final Map<String, String> fieldsById = <String, String>{
      for (final MapEntry<String, String> e in rendered.fields.entries)
        if (mapping.containsKey(e.key) && e.value.isNotEmpty) e.key: e.value,
    };
    // 与 Anki 同一条规则：第一字段为空的笔记不建。
    final String firstFieldId = noteType == null
        ? srsLapisFieldId(store.profileUid, 'Expression')
        : noteType.fields.first.id;
    final String firstFieldName = noteType == null
        ? 'Expression'
        : noteType.fields.first.name;
    if ((fieldsById[firstFieldId] ?? '').trim().isEmpty) {
      return MineOutcome.failure(
        'The first field "$firstFieldName" is empty; refusing to create the card.',
        errorCode: AnkiErrorCode.firstFieldEmpty,
      );
    }
    final String noteId = await store.createNote(
      noteTypeId: noteType?.id ?? store.lapisNoteTypeId,
      fieldsById: fieldsById,
      deckId: target.deckId,
      tags: await newNoteTags(
        settings,
        context,
        nsfwCover: payload.overrides?.blurImage == true,
      ),
      source: srsSourceRefFromMiningContext(
        context,
        sourceLanguage: payload.sourceLanguage,
      ),
    );
    return MineOutcome.success(
      // 笔记句柄（收藏 = 复习，id 与 AnkiConnect 兼容端点同一个数字派生）：弹窗据此进
      // 「可覆写」态，覆写 / 打开时由 [SrsDbStore.noteIdForAnkiNumericId] 换回笔记 id。
      note: AnkiNoteHandle(
        collection: AnkiNoteHandle.fushiReviewCollection,
        noteId: SrsIds.ankiNumericId(noteId),
      ),
      deckName: target.deckName,
      audioWarning: rendered.audioWarning,
      noteTypeFallback: target.requestedNoteTypeFallback,
    );
  }

  /// 覆写一条现存笔记：按**它自己的**笔记类型用同一套渲染重写全部字段（没映射到的
  /// 字段写空，与 Anki 覆写同口径，BUG-2606），标签只增不减，牌组与排程不动。
  ///
  /// 反馈 nWWjBp3Clo：用户给这种笔记类型选了「只覆写这些字段」
  /// （[AnkiSettings.overwriteFieldsFor]）时只写选中的字段，其余字段原样保留。
  Future<MineOutcome> overwrite({
    required String noteId,
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    try {
      final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
      if (live == null) {
        return MineOutcome.failure(
          'Fushi review: the card to overwrite no longer exists.',
        );
      }
      final (SrsNoteView note, SrsNoteTypeView type) = live;
      // 反馈 u1ikGj0ams：这种笔记类型选了「追加语境」时不覆写，写进下一个空编号槽；
      // 「覆写哪些字段」只管覆写，此时不参与。
      final bool append = settings.appendsContextFor(_noteTypeNameOf(type));
      final Set<String>? onlyFields = append
          ? null
          : settings.overwriteFieldsFor(_noteTypeNameOf(type));
      // 拍板 lt2wobUYfE：一个字段都没勾就不渲染、不写，直接拒绝。
      final MineOutcome? noneSelected = rejectNoOverwriteFieldsSelectedOutcome(
        onlyFields,
      );
      if (noneSelected != null) return noneSelected;
      late final AnkiMiningPayload payload;
      final MineOutcome? invalid = _parse(
        rawPayloadJson,
        (AnkiMiningPayload p) => payload = p,
      );
      if (invalid != null) return invalid;
      final RenderedMinedFields rendered = await _renderFor(
        settings: settings,
        payload: payload,
        context: context,
        noteType: _isLapis(type) ? null : type,
        mapping: _effectiveMappingFor(
          _isLapis(type) ? null : type,
          await _canonicalDestination(),
          settings,
          payload.overrides,
        ),
        keepEmpty: true,
      );
      final Map<String, String> fields;
      if (append) {
        // 槽按字段**名**认（`Sentence1` / `Sentence2`），这里的渲染与写入都按字段 id：
        // 换成名字去算，再换回 id 写。
        final Map<String, String> idByName = <String, String>{
          for (final SrsFieldDef f in type.fields) f.name: f.id,
        };
        switch (planAppendContext(
          existingFields: <String, String>{
            for (final SrsFieldDef f in type.fields) f.name: note.field(f.id),
          },
          rendered: <String, String>{
            for (final SrsFieldDef f in type.fields)
              if (rendered.fields[f.id] case final String value) f.name: value,
          },
        )) {
          case final AnkiAppendContextRejected rejected:
            return rejected.toOutcome();
          case AnkiAppendContextWrite(fields: final Map<String, String> slot):
            fields = <String, String>{
              for (final MapEntry<String, String> e in slot.entries)
                idByName[e.key]!: e.value,
            };
        }
      } else {
        fields = <String, String>{
          for (final SrsFieldDef f in type.fields)
            if (onlyFields == null || onlyFields.contains(f.name))
              f.id: rendered.fields[f.id] ?? '',
        };
      }
      if (fields.values.every((String v) => v.trim().isEmpty)) {
        return onlyFields == null
            ? MineOutcome.failure(
                'All fields are empty — refusing to clear an existing card.',
                errorCode: AnkiErrorCode.allFieldsEmpty,
              )
            : MineOutcome.failure(
                'The fields chosen for overwriting are all empty for this '
                'card — nothing was changed.',
                errorCode: AnkiErrorCode.overwriteFieldsEmpty,
              );
      }
      await store.updateNote(
        noteId,
        fieldsById: fields,
        tags: <String>{
          ...note.tags,
          ...buildNoteTagsForContext(
            settings.noteTags,
            settings,
            context,
            nsfwCover: payload.overrides?.blurImage == true,
          ),
        }.toList(),
      );
      // 追加语境不换笔记的出处：笔记级出处只有一个，仍是原来那份语境的。
      if (!append &&
          (context.sourceLink != null ||
              AnkiHandlebarRenderer.webSourceUrlOf(context.sourceUrl) !=
                  null)) {
        await store.editFields(SrsEntityKind.note, noteId, <String, Object?>{
          SrsFieldKeys.noteSource: srsSourceRefFromMiningContext(
            context,
            sourceLanguage: payload.sourceLanguage,
          ).toJson(),
        });
      }
      return MineOutcome.success(
        note: AnkiNoteHandle(
          collection: AnkiNoteHandle.fushiReviewCollection,
          noteId: SrsIds.ankiNumericId(noteId),
        ),
        deckName: await _landedDeckName(noteId, note.deckId),
        audioWarning: rendered.audioWarning,
      );
    } on NativeLibraryUnavailableError {
      // fushi_fsrs / fushi_compute（笔记的数字 id 走 SrsIds.ankiNumericId）都是硬依赖：加载不了是
      // 部署缺陷，不换成「这张没制成」。
      rethrow;
    } catch (e, stack) {
      return MineOutcome.failure(
        'Fushi review: $e',
        error: e,
        stackTrace: stack,
      );
    }
  }

  /// 「回到出处改卡」的候选字段（字段名 → 渲染值），按 [noteId] 这条笔记自己的类型
  /// 渲染。不建卡、不改卡；媒体先存进 [media]。
  Future<Map<String, String>> prepareFieldsFor({
    required String noteId,
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) throw StateError('Fushi review note not found');
    final SrsNoteTypeView type = live.$2;
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(
      Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map),
    );
    final RenderedMinedFields rendered = await _renderFor(
      settings: settings,
      payload: payload,
      context: context,
      noteType: _isLapis(type) ? null : type,
      mapping: _effectiveMappingFor(
        _isLapis(type) ? null : type,
        await _canonicalDestination(),
        settings,
        payload.overrides,
      ),
      keepEmpty: true,
    );
    if (rendered.audioWarning != null) throw StateError(rendered.audioWarning!);
    return <String, String>{
      for (final SrsFieldDef f in type.fields)
        if (rendered.fields.containsKey(f.id)) f.name: rendered.fields[f.id]!,
    };
  }

  /// 只渲染 [noteId] 这条笔记的主释义字段（字段名 → 值），按它自己的笔记类型
  /// （拍板 b3m0LAqu-p，见 `runMainDefinitionSwap`）。不改卡；词典图片先存进 [media]。
  Future<Map<String, String>> renderMainDefinition({
    required String noteId,
    required AnkiSettings settings,
    required MainDefinitionRequest request,
  }) async {
    final (SrsNoteView, SrsNoteTypeView)? live = await _live(noteId);
    if (live == null) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.noteGone,
      );
    }
    final SrsNoteTypeView type = live.$2;
    final SrsNoteTypeView? noteType = _isLapis(type) ? null : type;
    final (:Map<String, String> mapping, :AnkiMiningPayload payload) = request
        .plan(
          _effectiveMappingFor(
            noteType,
            await _canonicalDestination(),
            settings,
            request.overrides,
          ),
        );
    final RenderedMinedFields rendered = await _renderFor(
      settings: settings,
      payload: payload,
      context: MainDefinitionRequest.context,
      noteType: noteType,
      mapping: mapping,
      keepEmpty: true,
    );
    return <String, String>{
      for (final SrsFieldDef f in type.fields)
        if (rendered.fields[f.id] case final String value) f.name: value,
    };
  }

  /// 单词音频引用（`data:` URI / 本地路径 / 公网 URL，即 `resolveLookupAudioUrl` 解析出、
  /// 制卡载荷 `audio` 里带的那种）落成文件、存进 SRS 媒体：成功给存储名（字段里写
  /// `[sound:<名>]`），下载非 200 / 网络错误给可见失败原因，空引用 / 本地文件缺失为 none。
  /// 制卡（[_render]）与「补全单词音频」（srs_word_audio_backfill.dart）共用这一处。
  Future<AudioFetchOutcome> storeWordAudio(String ref) async {
    if (ref.isEmpty) return const AudioFetchOutcome.none();
    final AnkiLocalAudio local = await materializeAnkiWordAudio(
      ref,
      httpFailureReason: audioFetchHttpFailureReason,
      errorReason: audioFetchErrorReason,
    );
    final String? failure = local.failureReason;
    if (failure != null) return AudioFetchOutcome.failed(failure);
    final File? file = local.file;
    if (file == null) return const AudioFetchOutcome.none();
    final String? name = await _storeMediaFile(file.path);
    return name == null
        ? const AudioFetchOutcome.none()
        : AudioFetchOutcome.stored(name);
  }

  /// 本地文件存进 SRS 媒体（文件不存在 / 读不了时为 null）。
  Future<String?> _storeMediaFile(String path) async {
    try {
      return await media.storeFile(File(path), name: p.basename(path));
    } on FileSystemException {
      return null;
    }
  }

  /// 大段释义的样式裁剪放到后台做；小卡返回 null，由渲染就地裁剪（不值得起 isolate）。
  Future<MiningGlossaries?> _offloadedGlossaries(
    AnkiMiningPayload payload,
  ) async {
    final MiningGlossaries input = (
      combined: payload.glossary,
      first: payload.glossaryFirst,
      singles: payload.singleGlossaries,
    );
    final int chars =
        input.combined.length +
        input.first.length +
        input.singles.values.fold<int>(
          0,
          (int total, String html) => total + html.length,
        );
    return chars < 32768
        ? null
        : _prepareGlossaries(store.core.address, store.core.libraryPath, input);
  }

  /// 与 Anki 同步客户端同一形状：四路媒体并发准备，交给 [renderMediaPayload] 统一渲染。
  Future<RenderedMinedFields> _render({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    required Map<String, String> fieldNames,
    bool keepEmpty = false,
  }) async {
    Future<String?> addFile(String path) => _storeMediaFile(path);

    Future<String?> dictionaryMedia(DictionaryMedia m) async {
      final String name = ankiDictionaryMediaCacheFilename(
        m.dictionary,
        m.path,
      );
      return addFile(
        '${ankiDictionaryMediaCacheDirPath()}${Platform.pathSeparator}$name',
      );
    }

    // Overlap CSS parsing with the four media requests.
    final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
      context.coverPath != null
          ? addFile(context.coverPath!)
          : Future<String?>.value(),
      context.sentenceAudioPath != null && !context.synchronizedVideo
          ? addFile(context.sentenceAudioPath!)
          : Future<String?>.value(),
      storeWordAudio(payload.audio),
      buildDictionaryMediaTags(payload.dictionaryMedia, dictionaryMedia),
      _offloadedGlossaries(payload),
    ]);
    final String? cover = results[0] as String?;
    final String? sentenceAudio = results[1] as String?;
    final AudioFetchOutcome audio = results[2]! as AudioFetchOutcome;
    return renderMediaPayload(
      preparedGlossaries: results[4] as MiningGlossaries?,
      settings: settings,
      payload: payload,
      context: context,
      coverRef: cover != null ? coverMediaRef(cover) : null,
      sentenceAudioRef: sentenceAudio != null ? '[sound:$sentenceAudio]' : null,
      processedAudio: audio.ref != null ? '[sound:${audio.ref}]' : '',
      dictionaryMediaTags: results[3]! as Map<String, String>,
      audioWarning: audio.failureReason,
      keepEmpty: keepEmpty,
      fieldNames: fieldNames,
    );
  }
}
