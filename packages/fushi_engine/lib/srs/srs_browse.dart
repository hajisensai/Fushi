/// 卡片浏览（对齐 Anki 浏览器）：Anki 搜索语法筛选 + 排序 + 卡片 / 笔记两种模式。
///
/// 浏览页的数据常驻原生会话（[SrsBrowseSession] → native/fushi_fsrs/src/store/browse.rs）：搜索语料与
/// 列数据在 Rust 里、随写入增量更新，筛选与排序在 Rust 里做，Dart 只取命中行的分页。AnkiConnect 兼容层的
/// findNotes / findCards / 查重用同一个会话（[srsBrowseContext]）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show parseContract;
import 'package:fushi_anki/fushi_anki_core.dart' show FushiCardFields;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

/// Anki 搜索里的字面量：通配符（`*` `_` `\`）与语法字符（`"` `:`）全部转义。
String _searchLiteral(String text) =>
    text.replaceAllMapped(RegExp(r'[\\*_":]'), (Match m) => '\\${m.group(0)}');

/// 「不用记语法」的按字段搜索：在 [field] 字段里包含 [text]（不区分大小写、去 HTML 比较），
/// 生成等价的 Anki 查询 `"字段:*文本*"`。[text] 为空返回空串（= 全部）。
String srsFieldContainsQuery(String field, String text) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty) return '';
  return '"${_searchLiteral(field)}:*${_searchLiteral(trimmed)}*"';
}

/// 「浏览此牌组的卡片」的查询：`deck:"全名"`（Anki 语义，含子牌组）。牌组名里的通配符
/// （`*` `_`）、反斜杠与引号转义成字面量；层级分隔符 `::` 在引号内照原样保留。
String srsDeckQuery(String deckFullName) =>
    'deck:"${deckFullName.replaceAllMapped(RegExp(r'[\\*_"]'), (Match m) => '\\${m.group(0)}')}"';

/// 「只看这个出处」的查询：[sourceKey] 为 null（没有出处的那一组）是 `src:none`，否则 `src:"键"`（引号、反斜杠、
/// 通配符转义成字面量；内核按键整值相等比较）。键见 [SrsBrowseRow.sourceKey]。
String srsSourceQuery(String? sourceKey) => sourceKey == null
    ? 'src:none'
    : 'src:"${sourceKey.replaceAllMapped(RegExp(r'[\\*_"]'), (Match m) => '\\${m.group(0)}')}"';

/// 列表模式：一行一张卡 / 一行一条笔记。
enum SrsBrowseMode { cards, notes }

/// 排序列（`name` 是浏览会话命令里的列名，native/fushi_fsrs/src/store/browse.rs `Column`）。
enum SrsBrowseSortColumn {
  /// 排序字段（笔记类型的第一个字段）。
  sortField,

  /// 指定字段（[SrsBrowseSort.fieldName]）。
  field,

  /// 到期。
  due,

  /// 新建时间（笔记创建时刻）。
  created,

  /// 修改时间（笔记最后改动 / 卡片最后复习，取较晚者）。
  modified,

  /// 间隔。
  interval,

  /// FSRS 难度。
  difficulty,

  /// 保持率（此刻的 FSRS 可提取度，[SrsBrowseRow.retention]；没有的排最后）。笔记模式取该笔记各卡的平均。
  retention,

  /// 复习次数。
  reps,

  /// 遗忘次数。
  lapses,

  /// 牌组名。
  deck,

  /// 笔记类型名。
  noteType,

  /// 出处键（[SrsBrowseRow.sourceKey]；没有出处的排最后）：表格按出处分组用。
  source,

  /// 新卡位置（[SrsBrowseRow.position]）：升序就是按位置出新卡的顺序（没排过的接在后面、按添加先后）；不是新卡的
  /// 排最后。
  position;

  /// 第一次选这一列时用的方向：位置从前往后看，其余沿用当前方向。
  bool initialAscending({required bool current}) =>
      this == position ? true : current;
}

/// 排序设置。
class SrsBrowseSort {
  const SrsBrowseSort({
    this.column = SrsBrowseSortColumn.created,
    this.ascending = false,
    this.fieldName,
  });

  final SrsBrowseSortColumn column;
  final bool ascending;

  /// [SrsBrowseSortColumn.field] 时按哪个字段（名字不区分大小写；笔记类型没有这个字段的排在最后）。
  final String? fieldName;

  SrsBrowseSort copyWith({
    SrsBrowseSortColumn? column,
    bool? ascending,
    String? fieldName,
  }) => SrsBrowseSort(
    column: column ?? this.column,
    ascending: ascending ?? this.ascending,
    fieldName: fieldName ?? this.fieldName,
  );

  @override
  bool operator ==(Object other) =>
      other is SrsBrowseSort &&
      other.column == column &&
      other.ascending == ascending &&
      other.fieldName == fieldName;

  @override
  int get hashCode => Object.hash(column, ascending, fieldName);
}

/// 全部笔记类型的字段名（去重不区分大小写，按笔记类型、字段顺序）——「按字段搜索 / 排序」的下拉选项。
List<String> srsBrowseFieldNames(List<SrsNoteTypeView> noteTypes) {
  final Set<String> seen = <String>{};
  final List<String> out = <String>[];
  for (final SrsNoteTypeView t in noteTypes) {
    for (final SrsFieldDef f in t.fields) {
      if (seen.add(f.name.toLowerCase())) out.add(f.name);
    }
  }
  return out;
}

/// 一行主卡的到期状态（[SrsBrowseRow.due]）。浏览页的到期列、状态标签与检查器的「下次复习」都按它穷举分支：
/// 「没有到期天数」不再是一个 null，按 RWKV 回忆率排队的复习卡有自己的分支，不会被当成今天到期。
sealed class SrsBrowseDue {
  const SrsBrowseDue();
}

/// 没有到期：新卡，或这一行的卡在取行之前已被删掉。
final class SrsBrowseDueNone extends SrsBrowseDue {
  const SrsBrowseDueNone();
}

/// 按到期日排队（FSRS 复习卡、学习 / 重学卡；RWKV 不可用时的 RWKV 牌组也是）：[days] = 距今天的天数，
/// ≤ 0 = 今天到期或已逾期（Anki 浏览器的「到期」列口径）。
final class SrsBrowseDueInDays extends SrsBrowseDue {
  const SrsBrowseDueInDays(this.days);
  final int days;
}

/// 按 RWKV-Instant 此刻回忆率排队的复习卡：没有到期日；[dueNow] = RWKV 此刻会出它（回忆率到今天结束会降到
/// 目标保留率以下，与 `is:due` / 复习页同口径），否则要等回忆率降下来。
final class SrsBrowseDueByRecall extends SrsBrowseDue {
  const SrsBrowseDueByRecall({required this.dueNow});
  final bool dueNow;
}

/// 浏览列表的一行（列表 / 预览要显示的列）。卡片模式是一张卡；笔记模式是一条笔记，主卡 [cardId] 是命中
/// 搜索的第一张，[cardCount] 是该笔记的全部可见卡数。
class SrsBrowseRow {
  const SrsBrowseRow({
    required this.cardId,
    required this.noteId,
    required this.sortText,
    required this.deckName,
    required this.deckId,
    required this.noteTypeName,
    required this.templateName,
    required this.templateCount,
    required this.queue,
    required this.due,
    required this.flag,
    required this.isSuspended,
    required this.isBuried,
    required this.hasPendingDecision,
    required this.cardCount,
    required this.tags,
    required this.reps,
    required this.lapses,
    required this.intervalDays,
    required this.difficulty,
    required this.retention,
    required this.addedAt,
    required this.modifiedAt,
    required this.lastReviewAt,
    required this.fieldPreview,
    required this.fieldPreviewNames,
    required this.imageRef,
    required this.audioRef,
    required this.sourceKey,
    required this.sourceKind,
    required this.sourceData,
    this.position,
  });

  final String cardId;
  final String noteId;

  /// 排序字段（笔记类型的 [SrsNoteTypeView.effectiveSortFieldId]，没设时第一个字段）去 HTML、trim 后的文本。
  final String sortText;
  final String deckName;
  final String deckId;
  final String noteTypeName;

  /// 主卡的模板名（模板被删了为空串）。
  final String templateName;

  /// 这一行笔记类型现有的模板（卡片类型）数。> 1 时同一条笔记在卡片模式下有多行（每个卡片类型一张卡），
  /// 浏览页在卡片行上标出 [templateName]（[showsTemplateName]）。
  final int templateCount;

  /// 卡片行要不要标出卡片类型名：笔记类型有多个模板、且主卡的模板还在。
  bool get showsTemplateName => templateCount > 1 && templateName.isNotEmpty;

  /// 主卡的队列；null = 这一行的卡在取行之前已被删掉（列表下次刷新时消失）。
  final SrsQueue? queue;

  /// 主卡的到期状态：显示一律按它穷举（[SrsBrowseDueByRecall] 不是「今天到期」）。
  final SrsBrowseDue due;

  /// 到期天数（Anki 浏览器的「到期」列口径）；null = 没有到期日（新卡 / 按此刻回忆率排队的复习卡）。
  /// 只给要裸天数的出口（ctl JSON）；显示用 [due]。
  int? get dueInDays => switch (due) {
    SrsBrowseDueInDays(:final int days) => days,
    SrsBrowseDueNone() || SrsBrowseDueByRecall() => null,
  };
  final int flag;
  final bool isSuspended;
  final bool isBuried;

  /// 笔记有内容类待裁决。
  final bool hasPendingDecision;
  final int cardCount;
  final List<String> tags;

  /// 主卡的复习 / 遗忘次数。
  final int reps;
  final int lapses;

  /// 主卡当前间隔（天）；新卡 null（学习中的卡为 0）。按 RWKV 回忆率排队的复习卡也是 null：存下的间隔是 FSRS
  /// 排的，RWKV 不按它出卡（[SrsBrowseDueByRecall]）。
  final int? intervalDays;

  /// 主卡的 FSRS 难度（内核口径 1..10；显示成百分比用 `(d - 1) / 9`）；没有记忆状态 null。
  final double? difficulty;

  /// 主卡此刻的可提取度（0..1）：FSRS 遗忘曲线（卡所在牌组排程配置的记忆算法与参数）× 距上次复习的天数。
  /// 新卡、没有稳定度或没有上次复习时刻 null。按 RWKV 回忆率排队的复习卡（[due] 是 [SrsBrowseDueByRecall]）给 RWKV
  /// 此刻的回忆率（浏览内核按需向库要，按 RWKV 日志版本 + 1 分钟时间桶缓存，见 `SrsDbStore.browseCommand`；与统计页
  /// 同一来源，决定它出不出的是这个数），RWKV 打不了分时 null。
  final double? retention;

  /// 笔记添加时刻（毫秒）。
  final int addedAt;

  /// 笔记内容最后改动时刻（毫秒；各寄存器生效记录的最大物理时刻，不早于 [addedAt]，不含作答）。
  final int modifiedAt;

  /// 主卡上次复习时刻（毫秒）；没复习过 null。
  final int? lastReviewAt;

  /// 副字段摘要：笔记类型选的浏览副字段（[SrsNoteTypeView.browseFieldIds]）里非空的那几个；没选时排序字段
  /// （[SrsNoteTypeView.effectiveSortFieldId]）之外、按字段顺序的前两个非空字段。各是纯文本（去 HTML 与
  /// `[sound:…]`、trim，各截到 120 个字符）；不足两个就少给。
  final List<String> fieldPreview;

  /// [fieldPreview] 每一项来自的字段名（同长度、同顺序）：表格原地改这两列时按名字写回。
  final List<String> fieldPreviewNames;

  /// 笔记字段里（按字段顺序）第一个 `<img src>` / `[sound:…]` 的媒体文件名；没有 null。
  final String? imageRef;
  final String? audioRef;

  /// 出处分组键：`<kind>:<作品身份>`（不含章节 / 位置），身份取不到时退回 `<kind>`（规则见
  /// docs/specs/2026-11-04-srs-browser-redesign.md §2.1）；没有出处 null。「只看这一作」用 [srsSourceQuery]。
  final String? sourceKey;

  /// 出处种类（`SrsSourceKind` 的值）；没有出处 null。
  final String? sourceKind;

  /// 出处原始 JSON（`SrsSourceRef.toJson()` 的形状：`{kind, ...data}`）；没有出处 null。用 [source] 解析。
  final String? sourceData;

  /// 主卡在新卡队列里的位置（卡片修改记录 `newPos`，同 Anki 新卡的 `due`）；从没排过、或已不是新卡 null。
  final int? position;

  /// [sourceData] 解析成的出处（解析不了 null）。
  SrsSourceRef? get source => _decodeSource(sourceData);

  bool get isNew => queue == SrsQueue.newCard;
  bool get gone => queue == null;
}

/// 批量操作的目标（[SrsBrowseResult.targets]）。
class SrsBrowseTargets {
  const SrsBrowseTargets({
    required this.cardIds,
    required this.noteIds,
    required this.allSuspended,
    required this.allBuried,
    required this.flags,
    required this.deckIds,
  });

  /// 目标行的全部卡（笔记模式展开成该笔记的全部可见卡），按列表顺序。
  final List<String> cardIds;
  final List<String> noteIds;
  final bool allSuspended;
  final bool allBuried;
  final Set<int> flags;
  final Set<String> deckIds;

  bool get isEmpty => cardIds.isEmpty && noteIds.isEmpty;
}

SrsSourceRef? _decodeSource(String? raw) {
  if (raw == null) return null;
  try {
    return SrsSourceRef.fromJson(jsonDecode(raw));
  } on FormatException {
    return null;
  }
}

/// 出处视图的一组（[SrsBrowseResult.sources]）：结果里出处键相同的行。
///
/// 出处带系列（`SrsSourceRef.seriesTitle`，反馈 MCJLSBR5Wg）时这一组是整个系列（[key] 是系列键 `<kind>::<系列名>`，
/// [seriesTitle] 是系列名），[children] 是系列下按集（作品键）分的第二级，口径与组相同（集的 [children] 为空）。
class SrsBrowseSourceGroup {
  const SrsBrowseSourceGroup({
    required this.key,
    required this.kind,
    required this.data,
    required this.count,
    required this.due,
    required this.preview,
    required this.latestAddedAt,
    required this.deckIds,
    this.seriesTitle,
    this.children = const <SrsBrowseSourceGroup>[],
  });

  /// 出处键（[SrsBrowseRow.sourceKey]）；null = 没有出处的那一组（总在最后）。
  final String? key;

  /// 出处种类；没有出处的组 null。
  final String? kind;

  /// 组里最近添加的那条笔记的出处原始 JSON（取标题 / 封面用；同一作品各卡的章节 / 位置不同，这里只是代表）。
  final String? data;

  /// 组里的行数（卡片模式 = 卡数，笔记模式 = 笔记数）。
  final int count;

  /// 组里今天到期的行数（该行有一张卡到期就算，口径同 `is:due`）。
  final int due;

  /// 组里前几行（≤ 8）在结果里的行号（升序，可直接 [SrsBrowseResult.rows] / [SrsBrowseResult.rowAt]）。
  final List<int> preview;

  /// 组里笔记添加时刻的最大值（毫秒）；组按它降序排。
  final int latestAddedAt;

  /// 组里各行的卡所在的牌组 id（去重，首次出现的顺序）：「只复习这一作」据此定复习的牌组范围。
  final List<String> deckIds;

  /// [data] 解析成的出处（解析不了 / 没有 null）。
  SrsSourceRef? get source => _decodeSource(data);

  /// 系列名：这一组是一个系列时非 null（[children] 是它的各集）。
  final String? seriesTitle;

  /// 系列下的各集（按集标题自然序，`第2話` < `第10話`，作品键兜底；内核 store/browse.rs `cmp_episode`）；
  /// 不是系列的组为空。「只看这一集」用集的 [key]
  /// （[srsSourceQuery]，内核 `src:` 同时认系列键与作品键）。
  final List<SrsBrowseSourceGroup> children;

  bool get isSeries => seriesTitle != null;
}

/// 浏览结果一次取的行数。
const int kSrsBrowsePage = 200;

/// 一次查询的结果：行留在原生会话里（native/fushi_fsrs/src/store/browse.rs），这里按页取、取过的缓存。
/// 会话在这次查询之后又被别的查询换掉时取行会失败（[SrsBrowseResultGone]），调用方重新查询。
class SrsBrowseResult {
  SrsBrowseResult._(this._session, this.gen, this.length, this.mode);

  final SrsBrowseSession _session;

  /// 原生侧的结果代号。
  final int gen;
  final int length;
  final SrsBrowseMode mode;
  final Map<int, SrsBrowseRow> _rows = <int, SrsBrowseRow>{};
  final Map<int, Future<void>> _loading = <int, Future<void>>{};

  /// 已取到的第 [index] 行；还没取时 null（用 [ensure] 取）。
  SrsBrowseRow? rowAt(int index) => _rows[index];

  /// 行 id：卡片模式是主卡 id，笔记模式是笔记 id。
  String idOf(SrsBrowseRow row) =>
      mode == SrsBrowseMode.cards ? row.cardId : row.noteId;

  /// 取好 [from]..[to] 覆盖的那几页。
  Future<void> ensure(int from, int to) async {
    final int a = (from < 0 ? 0 : from) ~/ kSrsBrowsePage;
    final int last = to > length ? length : to;
    if (last <= 0) return;
    final int b = (last - 1) ~/ kSrsBrowsePage;
    await Future.wait(<Future<void>>[for (int p = a; p <= b; p++) _page(p)]);
  }

  Future<void> _page(int p) {
    if (_rows.containsKey(p * kSrsBrowsePage)) return Future<void>.value();
    return _loading[p] ??= () async {
      try {
        final int from = p * kSrsBrowsePage;
        final int to = from + kSrsBrowsePage > length
            ? length
            : from + kSrsBrowsePage;
        final List<SrsBrowseRow> rows = await _session._rows(gen, from, to);
        for (int i = 0; i < rows.length; i++) {
          _rows[from + i] = rows[i];
        }
      } finally {
        _loading.remove(p);
      }
    }();
  }

  /// 第 [from]..[to] 行（取不到的先取）。
  Future<List<SrsBrowseRow>> rows(int from, int to) async {
    final int end = to > length ? length : to;
    await ensure(from, end);
    return <SrsBrowseRow>[for (int i = from; i < end; i++) _rows[i]!];
  }

  /// 全部行（测试 / 控制通道这类要整份结果的地方用；浏览页按页取）。
  Future<List<SrsBrowseRow>> all() => rows(0, length);

  /// 丢掉取过的行（写入之后重新取可见的那几行）。
  void invalidateRows() => _rows.clear();

  /// 第 [from]..[to] 行的行 id（[to] 省略 = 到末尾）。
  Future<List<String>> ids([int from = 0, int? to]) =>
      _session._ids(gen, from, to ?? length);

  /// [ids] 各在第几行（不在结果里 = -1）。
  Future<List<int>> indicesOf(List<String> ids) => ids.isEmpty
      ? Future<List<int>>.value(const <int>[])
      : _session._find(gen, ids);

  /// [rowIds] 那几行的批量操作目标（按列表顺序展开）。
  Future<SrsBrowseTargets> targets(Iterable<String> rowIds) =>
      _session._targets(gen, rowIds.toList());

  /// 按出处分组（出处视图）：一条命令算完整份结果。组按 [SrsBrowseSourceGroup.latestAddedAt] 降序，没有出处的
  /// 一组（`key == null`）放最后；空结果是空表。
  Future<List<SrsBrowseSourceGroup>> sources() => _session._sources(gen);
}

/// 结果已被原生会话换掉（又查询过一次、或会话重建了）：重新查询。
class SrsBrowseResultGone implements Exception {
  const SrsBrowseResultGone(this.reason);

  final String reason;

  @override
  String toString() => 'SrsBrowseResultGone: $reason';
}

/// 浏览会话查询的上下文：笔记类型（字段、别名、模板）、牌组有效全名与是否按 RWKV 回忆率排队、此刻与日界、
/// RWKV 此刻会出的卡（[rwkvInstant] 为假时不带：`is:due` 照存下的到期日，AnkiConnect 的口径）。只与笔记类型 /
/// 牌组数有关（RWKV 那份与它的到期卡数有关）。**不带** RWKV 此刻的回忆率：那份由浏览内核在真用到保持率时按需向库
/// 要（[SrsCollection.browseCommand]，BUG-5999），取上下文不打分。影响原生语料结构的部分（笔记类型、牌组名与排队方式）两种口径
/// 相同，浏览页与 AnkiConnect 交替查询不会让语料重建。
Future<Map<String, Object?>> srsBrowseContext(
  SrsCollection store, {
  bool rwkvInstant = true,
}) async {
  final List<SrsNoteTypeView> types = await store.noteTypes();
  final SrsDeckTree tree = await store.deckTree();
  final SrsDayContext day = await store.dayContext();
  final (int nowMs, _) = store.now();
  final Set<String>? instant = rwkvInstant
      ? await store.instantDueCardIds()
      : null;
  bool recall(String deckId) =>
      (!rwkvInstant || instant != null) && store.instantActiveFor(tree, deckId);
  // 牌组已不存在的卡归默认牌组（与排程配置同一判据）：显示为默认牌组、`deck:Default` 能筛到（BUG-3617）。
  const String missing = '\u0000';
  return <String, Object?>{
    'now': nowMs,
    'utcOff': day.utcOffsetMin,
    'rollover': day.rolloverHour,
    'types': <Object?>[
      for (final SrsNoteTypeView t in types)
        <String, Object?>{
          'id': t.id,
          'name': t.name,
          'cloze': t.isCloze,
          'deleted': t.deletedAt != null,
          'sort': ?t.effectiveSortFieldId,
          'preview': ?t.browseFieldIds,
          'fields': <Object?>[
            for (final SrsFieldDef f in t.fields)
              <Object?>[
                f.id,
                f.name,
                if (t.builtinKey == kSrsBuiltinFushiCardKey)
                  FushiCardFields.aliasOf(f.name),
              ],
          ],
          'tpls': <Object?>[
            for (final SrsTemplateDef p in t.templates)
              <Object?>[p.id, p.name, p.ord],
          ],
        },
    ],
    'decks': <String, Object?>{
      for (final SrsDeckView d in tree.decks)
        d.id: <Object?>[
          tree.effectiveDeckNameOf(d.id, fallback: store.defaultDeckId),
          recall(d.id),
        ],
    },
    'fallback': <Object?>[
      tree.effectiveDeckNameOf(missing, fallback: store.defaultDeckId),
      recall(missing),
    ],
    ...srsBrowseModels(tree, store.defaultDeckId),
    if (instant != null) 'instant': instant.toList(),
  };
}

/// 保持率（`retention` 列 / `prop:r`）用的 FSRS 模型：`models` = `[[记忆算法, 参数]…]`（去重；参数空 = 内核用该
/// 算法的默认参数），`deckModels` = 牌组 id → 下标，不在里面的牌组用 `fallbackModel`（归默认牌组，同排程配置）。
/// 不进语料结构：参数变了不重建语料。
Map<String, Object?> srsBrowseModels(SrsDeckTree tree, String defaultDeckId) {
  final List<Object?> models = <Object?>[];
  final Map<String, int> index = <String, int>{};
  int modelOf(String deckId) {
    final String id = tree.effectiveDeckOf(deckId, fallback: defaultDeckId);
    final SrsSchedulingConfig config = tree[id] == null
        ? const SrsSchedulingConfig()
        : tree.schedulingConfig(id);
    final SrsAlgorithm alg = config.algorithm.memoryAlgorithm;
    final List<double> params = config.params.length == alg.paramCount
        ? config.params
        : const <double>[];
    return index.putIfAbsent('${alg.wire}|${params.join(',')}', () {
      models.add(<Object?>[alg.wire, params]);
      return models.length - 1;
    });
  }

  return <String, Object?>{
    'deckModels': <String, Object?>{
      for (final SrsDeckView d in tree.decks) d.id: modelOf(d.id),
    },
    'fallbackModel': modelOf('\u0000'),
    'models': models,
  };
}

/// 浏览会话查询（`browse_query` / `anki_find`）的回答：求值出错（查询不合法 / 内核不可用）时抛
/// [SrsSearchUnsupported]，否则原样交回。
Map<String, Object?> srsBrowseCheckResult(
  Map<String, Object?> r,
  String query,
) {
  if (r['error'] case final Object error) {
    // 内核回包（契约数据）：`at` 不是字符串是两侧代码不一致。
    final String at = parseContract(
      'browse_query error position',
      r['at'],
      (Object? v) => (v as String?) ?? '',
    );
    throw SrsSearchUnsupported(
      at.isEmpty ? query : at,
      '$error',
      r['kind'] == 'syntax'
          ? SrsSearchErrorKind.syntax
          : SrsSearchErrorKind.unavailable,
    );
  }
  return r;
}

/// 一个浏览页的会话：搜索语料与列数据常驻原生侧（按 profile，随写入增量更新），这里只发查询、取行。
///
/// 一次查询 = 一条命令（筛选 + 排序在 Rust 里做完，只回行数）；取一页行 = 一条命令（列式）。字段原文、
/// 笔记最后改动时刻只在查询 / 按字段排序真用到时由原生侧从修改记录读一次，之后常驻。页面关掉时 [close]
/// 释放原生侧内存。
class SrsBrowseSession {
  SrsBrowseSession(this.store) : _owner = 'page:${_owners++}';

  final SrsCollection store;

  static int _owners = 0;

  /// 本页面实例在原生会话上的持有者名：会话与 AnkiConnect 共用，[close] 只注销自己，最后一个持有者注销才释放。
  final String _owner;

  /// 最近一次查询的结果（[query] 的 `since`：没有写入、条件没变时原生侧直接回同一份）。
  SrsBrowseResult? _last;

  /// 按 Anki 搜索语法筛选、排序。查询不合法 / 不支持 / 内核不可用时抛 [SrsSearchUnsupported]。
  /// [reuse]：条件与上次相同且之后没有写入时直接给回上次的结果（[SrsBrowseResult] 同一个对象，行缓存保留）。
  Future<SrsBrowseResult> query({
    String query = '',
    SrsBrowseSort sort = const SrsBrowseSort(),
    SrsBrowseMode mode = SrsBrowseMode.cards,
    bool reuse = false,
  }) async {
    final SrsSearchNode node = parseAnkiSearch(query);
    final SrsBrowseResult? last = _last;
    final Map<String, Object?> r = srsBrowseCheckResult(
      (await store.browseCommand(SrsKernelOp.browseQuery, <String, Object?>{
        'owner': _owner,
        ...await srsBrowseContext(store),
        if (node is! SrsSearchAll) 'node': srsSearchNodeJson(node),
        'sort': <String, Object?>{
          'col': sort.column.name,
          'asc': sort.ascending,
          'field': ?sort.fieldName,
        },
        'mode': mode.name,
        if (reuse && last != null && last.mode == mode) 'since': last.gen,
      })).map,
      query,
    );
    if (r['same'] == true && last != null && last.gen == r['gen']) {
      return last;
    }
    return _last = SrsBrowseResult._(
      this,
      r['gen']! as int,
      r['count']! as int,
      mode,
    );
  }

  /// 一次算几条查询各自的命中数（快捷视图 / 积木面板的「将筛出 N 张」）：与 [query] 同口径（同一会话、同一
  /// 上下文），[mode] 为笔记模式时数笔记。解析不了 / 不支持的查询、求值报语法错误的那一条给 -1，不影响其它；
  /// 内核不可用照样抛。不留查询结果（不挤掉 [query] 的结果）。
  Future<List<int>> counts(
    List<String> queries, {
    SrsBrowseMode mode = SrsBrowseMode.cards,
  }) async {
    if (queries.isEmpty) return const <int>[];
    final List<Object?> nodes = <Object?>[];
    for (final String q in queries) {
      try {
        final SrsSearchNode node = parseAnkiSearch(q);
        nodes.add(node is SrsSearchAll ? null : srsSearchNodeJson(node));
      } on SrsSearchUnsupported catch (e) {
        if (e.kind == SrsSearchErrorKind.unavailable) rethrow;
        nodes.add(false);
      }
    }
    final Map<String, Object?> r = (await _command(
      SrsKernelOp.browseCounts,
      <String, Object?>{
        ...await srsBrowseContext(store),
        'nodes': nodes,
        'mode': mode.name,
      },
    )).map;
    return <int>[
      for (final Object? c in r['counts']! as List<Object?>) c! as int,
    ];
  }

  /// 出处组 [sourceKey]（作品或系列）此刻的全部笔记（「只复习这一作」，[SrsCustomStudy.notes]）。与出处视图同一份
  /// 分组；不受页面此刻的筛选影响。
  Future<List<String>> noteIdsOfSource(String sourceKey) async => (await query(
    query: srsSourceQuery(sourceKey),
    mode: SrsBrowseMode.notes,
  )).ids();

  /// 注销本页面对原生会话的持有；没有别的持有者（AnkiConnect、别的页面）时会话随之释放（字段文本可达几百 MB），
  /// 之后再 [query] 会重新建。库已经关了（页面 dispose 时发出的
  /// 关闭排在关库之后）就什么都不用做：会话住在内核里，随内核一起释放了。
  Future<void> close() async {
    _last = null;
    if (store.isClosed) return;
    try {
      await store.browseCommand(SrsKernelOp.browseClose, <String, Object?>{
        'owner': _owner,
      });
    } on SrsCoreClosedException {
      // 检查之后、命令到达之前关的库：同上，会话已随内核释放。
    }
  }

  Future<SrsSync2Result> _command(
    SrsKernelOp op, [
    Map<String, Object?> request = const <String, Object?>{},
  ]) async {
    try {
      return await store.browseCommand(op, <String, Object?>{
        ...request,
        'owner': _owner,
      });
    } on Object catch (e) {
      if ('$e'.contains('browse: result') ||
          '$e'.contains('browse: no session')) {
        throw SrsBrowseResultGone('$e');
      }
      rethrow;
    }
  }

  Future<List<SrsBrowseRow>> _rows(int gen, int from, int to) async {
    final SrsSync2Result r = await _command(
      SrsKernelOp.browseRows,
      <String, Object?>{'gen': gen, 'from': from, 'to': to},
    );
    final List<Object?> s = r.map['s']! as List<Object?>;
    Uint8List file(String name) =>
        r.files.firstWhere(((String, Uint8List) f) => f.$1 == name).$2;
    final ByteData ints = ByteData.sublistView(file('rows.i64'));
    final ByteData floats = ByteData.sublistView(file('rows.f64'));
    const int width = 11;
    const int fwidth = 2;
    const int none = -0x8000000000000000;
    return <SrsBrowseRow>[
      for (int i = 0; i < s.length; i++)
        () {
          final List<Object?> t = s[i]! as List<Object?>;
          int at(int k) => ints.getInt64((i * width + k) * 8, Endian.little);
          int? opt(int k) {
            final int v = at(k);
            return v == none ? null : v;
          }

          double? real(int k) {
            final double v = floats.getFloat64(
              (i * fwidth + k) * 8,
              Endian.little,
            );
            return v.isNaN ? null : v;
          }

          final int q = at(0);
          final int due = at(1);
          final int bits = at(3);
          return SrsBrowseRow(
            cardId: t[0]! as String,
            noteId: t[1]! as String,
            sortText: t[2]! as String,
            deckName: t[3]! as String,
            noteTypeName: t[4]! as String,
            deckId: t[5]! as String,
            templateName: t[6]! as String,
            templateCount: t[15]! as int,
            queue: q < 0 ? null : SrsQueue.values[q],
            // 位 8 = 按 RWKV 回忆率排队（没有到期天数），位 16 = 其中 RWKV 此刻会出（内核 `browse.rs` rows）。
            due: bits & 8 != 0
                ? SrsBrowseDueByRecall(dueNow: bits & 16 != 0)
                : due == none
                ? const SrsBrowseDueNone()
                : SrsBrowseDueInDays(due),
            flag: at(2),
            isSuspended: bits & 1 != 0,
            isBuried: bits & 2 != 0,
            hasPendingDecision: bits & 4 != 0,
            cardCount: at(4),
            tags: <String>[
              for (final Object? tag in t[7]! as List<Object?>) tag! as String,
            ],
            reps: at(5),
            lapses: at(6),
            intervalDays: opt(7),
            addedAt: at(8),
            modifiedAt: at(9),
            lastReviewAt: opt(10),
            difficulty: real(0),
            retention: real(1),
            fieldPreview: <String>[
              for (final Object? f in t[8]! as List<Object?>) f! as String,
            ],
            fieldPreviewNames: <String>[
              for (final Object? f in t[14]! as List<Object?>) f! as String,
            ],
            imageRef: t[9] as String?,
            audioRef: t[10] as String?,
            sourceKey: t[11] as String?,
            sourceKind: t[12] as String?,
            sourceData: t[13] as String?,
            // 远程复习的旧主机不给这一项。
            position: t.length > 16 ? t[16] as int? : null,
          );
        }(),
    ];
  }

  Future<List<SrsBrowseSourceGroup>> _sources(int gen) async {
    final Map<String, Object?> r = (await _command(
      SrsKernelOp.browseSources,
      <String, Object?>{'gen': gen},
    )).map;
    return <SrsBrowseSourceGroup>[
      for (final Object? g in r['groups']! as List<Object?>) _sourceGroupOf(g),
    ];
  }

  /// 内核 `browse_sources` 的一组 / 一集（store/browse.rs `Session::sources`）。
  static SrsBrowseSourceGroup _sourceGroupOf(Object? g) {
    final Map<String, Object?> m = (g! as Map).cast<String, Object?>();
    return SrsBrowseSourceGroup(
      key: m['key'] as String?,
      kind: m['kind'] as String?,
      data: m['data'] as String?,
      count: m['count']! as int,
      due: m['due']! as int,
      preview: <int>[
        for (final Object? i in m['preview']! as List<Object?>) i! as int,
      ],
      latestAddedAt: m['latestAddedAt']! as int,
      deckIds: <String>[
        for (final Object? d in m['decks']! as List<Object?>) d! as String,
      ],
      seriesTitle: m['series'] as String?,
      children: <SrsBrowseSourceGroup>[
        for (final Object? c
            in (m['children'] as List<Object?>?) ?? const <Object?>[])
          _sourceGroupOf(c),
      ],
    );
  }

  Future<List<String>> _ids(int gen, int from, int to) async {
    final SrsSync2Result r = await _command(
      SrsKernelOp.browseIds,
      <String, Object?>{'gen': gen, 'from': from, 'to': to},
    );
    return <String>[
      for (final Object? id in r.map['ids']! as List<Object?>) id! as String,
    ];
  }

  Future<List<int>> _find(int gen, List<String> ids) async {
    final SrsSync2Result r = await _command(
      SrsKernelOp.browseIds,
      <String, Object?>{'gen': gen, 'find': ids},
    );
    return <int>[
      for (final Object? i in r.map['at']! as List<Object?>) i! as int,
    ];
  }

  Future<SrsBrowseTargets> _targets(int gen, List<String> ids) async {
    if (ids.isEmpty) {
      return const SrsBrowseTargets(
        cardIds: <String>[],
        noteIds: <String>[],
        allSuspended: true,
        allBuried: true,
        flags: <int>{},
        deckIds: <String>{},
      );
    }
    final Map<String, Object?> r = (await _command(
      SrsKernelOp.browseTargets,
      <String, Object?>{'gen': gen, 'ids': ids},
    )).map;
    List<String> strings(String k) => <String>[
      for (final Object? v in r[k]! as List<Object?>) v! as String,
    ];
    return SrsBrowseTargets(
      cardIds: strings('cards'),
      noteIds: strings('notes'),
      allSuspended: r['allSuspended']! as bool,
      allBuried: r['allBuried']! as bool,
      flags: <int>{
        for (final Object? f in r['flags']! as List<Object?>) f! as int,
      },
      deckIds: strings('decks').toSet(),
    );
  }
}
