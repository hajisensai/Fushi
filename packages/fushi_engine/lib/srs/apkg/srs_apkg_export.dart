/// 导出 Anki 旧格式 .apkg（collection.anki21 + JSON 媒体清单，Anki 全版本都能导入），
/// 外加未压缩 JSON 条目 `fushi-ext`（完整 Fushi 日志、牌组设置、笔记出处），回导时无损恢复。
///
/// 身份：笔记类型 id = ankiNum，字段 / 模板 id = 各自 ankiNum（没有就不写，回导走按名字回退，ID 不变），
/// guid 原样，笔记 / 卡片 / 牌组数字 id = SrsIds.ankiNumericId。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/srs/apkg/srs_anki_package.dart'
    show srsFushiExtEntry;
import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:fushi_engine/srs/apkg/srs_revlog_dataset.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_store_background.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';

/// 导出范围内的媒体文件读取（没有返回 null，不进包）。
typedef SrsMediaLoad = Future<Uint8List?> Function(String name);

/// 导出时导出的日志种类（导入锚点 / 移交是 Fushi 内部事件，只进 fushi-ext）。
const Set<String> _revlogKinds = <String>{
  SrsLogKind.review,
  SrsLogKind.manual,
  SrsLogKind.reschedule,
};

const String _latexPre =
    '\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n'
    '\\usepackage[utf8]{inputenc}\n\\usepackage{amssymb,amsmath}\n'
    '\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n';

const String _schema11 = '''
CREATE TABLE col (id integer PRIMARY KEY, crt integer NOT NULL, mod integer NOT NULL,
  scm integer NOT NULL, ver integer NOT NULL, dty integer NOT NULL, usn integer NOT NULL,
  ls integer NOT NULL, conf text NOT NULL, models text NOT NULL, decks text NOT NULL,
  dconf text NOT NULL, tags text NOT NULL);
CREATE TABLE notes (id integer PRIMARY KEY, guid text NOT NULL, mid integer NOT NULL,
  mod integer NOT NULL, usn integer NOT NULL, tags text NOT NULL, flds text NOT NULL,
  sfld integer NOT NULL, csum integer NOT NULL, flags integer NOT NULL, data text NOT NULL);
CREATE TABLE cards (id integer PRIMARY KEY, nid integer NOT NULL, did integer NOT NULL,
  ord integer NOT NULL, mod integer NOT NULL, usn integer NOT NULL, type integer NOT NULL,
  queue integer NOT NULL, due integer NOT NULL, ivl integer NOT NULL, factor integer NOT NULL,
  reps integer NOT NULL, lapses integer NOT NULL, left integer NOT NULL, odue integer NOT NULL,
  odid integer NOT NULL, flags integer NOT NULL, data text NOT NULL);
CREATE TABLE revlog (id integer PRIMARY KEY, cid integer NOT NULL, usn integer NOT NULL,
  ease integer NOT NULL, ivl integer NOT NULL, lastIvl integer NOT NULL, factor integer NOT NULL,
  time integer NOT NULL, type integer NOT NULL);
CREATE TABLE graves (usn integer NOT NULL, oid integer NOT NULL, type integer NOT NULL);
CREATE INDEX ix_notes_usn ON notes (usn);
CREATE INDEX ix_cards_usn ON cards (usn);
CREATE INDEX ix_revlog_usn ON revlog (usn);
CREATE INDEX ix_cards_nid ON cards (nid);
CREATE INDEX ix_cards_sched ON cards (did, queue, due);
CREATE INDEX ix_revlog_cid ON revlog (cid);
CREATE INDEX ix_notes_csum ON notes (csum);
''';

/// 导出 [deckId] 子树（null = 全部）里的笔记为 .apkg 字节。
///
/// 一条笔记只要有一张卡在范围内就整条导出（含它在范围外的卡，Anki 的笔记不能拆）。
/// [options] 决定带不带学习进度 / 牌组预设、附不附带 fushi-ext（见 [SrsAnkiExportOptions]）。
///
/// 内部先流式写进临时文件（见 [exportAnkiPackageFile]），最后读回一份；能直接给文件的调用方
/// 用 [exportAnkiPackageFile]，整包一份也不进内存。
Future<Uint8List> exportAnkiPackage({
  required SrsDbStore store,
  String? deckId,
  SrsMediaLoad? loadMedia,
  SrsAnkiExportOptions options = const SrsAnkiExportOptions(),
}) async {
  final Directory tmp = await createScratchTemp('fushi_apkg_');
  try {
    final File out = File('${tmp.path}${Platform.pathSeparator}out.apkg');
    await exportAnkiPackageFile(
      store: store,
      file: out,
      deckId: deckId,
      loadMedia: loadMedia,
      options: options,
    );
    return await out.readAsBytes();
  } finally {
    await _deleteQuietly(tmp);
  }
}

/// 同 [exportAnkiPackage]，写到文件：zip 条目边生成边写盘——集合 SQLite 从临时文件分块原生
/// deflate、媒体一个读一个写、fushi-ext 的日志边遍历边写临时文件，整包从不整份放进内存（以前
/// 全部条目先进 [Archive]，`ZipEncoder.encode` 出整包，再 `Uint8List.fromList` 复制一份才落盘）。
///
/// 先写 `<file>.part`，成功后改名：失败不留半截包、也不覆盖已有的同名文件。
Future<void> exportAnkiPackageFile({
  required SrsDbStore store,
  required File file,
  String? deckId,
  SrsMediaLoad? loadMedia,
  SrsAnkiExportOptions options = const SrsAnkiExportOptions(),
}) async {
  final File part = File('${file.path}.part');
  try {
    await _Exporter(
      store,
      options,
    ).run(part, deckId: deckId, loadMedia: loadMedia);
    await part.rename(file.path);
  } on Object {
    if (part.existsSync()) await _deleteQuietly(part);
    rethrow;
  }
}

/// 当前 profile 的 Anki 研究数据集（`.revlog`，`anki.stats.Dataset`；复习历史捐赠用，见
/// srs_donation_export.dart），连同 `Dataset` 放不下的逐条附加信息（来源、翻面前用时）与日界。数字 id 与各列取值和
/// .apkg 导出同一份 Fushi→Anki 映射；范围与过滤见 [_Exporter.dataset]。整库读：产品代码在后台 isolate 里调。
Future<SrsRevlogDatasetExport> buildSrsRevlogDataset(SrsDbStore store) =>
    _Exporter(
      store,
      const SrsAnkiExportOptions(ankiCompatible: true),
    ).dataset();

/// 同 [exportAnkiPackageFile]，整个导出（读库、建集合 SQLite、压缩、拷媒体）在一次性后台 isolate 里跑
/// （[srsRunWithStoreInBackground]），UI isolate 只等结果。产品代码一律走这里。
///
/// 媒体读取器（闭包）发不过去：给 [mediaDirectory]（[SrsMediaStore.root] 的路径），后台按它重建
/// [SrsMediaStore]；null = 不带媒体。
Future<void> exportAnkiPackageFileInBackground({
  required SrsDbStore store,
  required File file,
  String? deckId,
  String? mediaDirectory,
  SrsAnkiExportOptions options = const SrsAnkiExportOptions(),
}) => srsRunWithStoreInBackground<void>(
  store,
  _exportInBackground(file.path, deckId, mediaDirectory, options),
  debugName: 'srs-apkg-export',
);

/// [exportAnkiPackageFileInBackground] 的后台一半（顶层函数：闭包只捕获可发送的值）。
Future<void> Function(SrsDbStore) _exportInBackground(
  String path,
  String? deckId,
  String? mediaDirectory,
  SrsAnkiExportOptions options,
) => (SrsDbStore store) {
  final SrsMediaStore? media = mediaDirectory == null
      ? null
      : SrsMediaStore(Directory(mediaDirectory));
  return exportAnkiPackageFile(
    store: store,
    file: File(path),
    deckId: deckId,
    loadMedia: media?.load,
    options: options,
  );
};

Future<void> _deleteQuietly(FileSystemEntity e) async {
  try {
    await e.delete(recursive: true);
  } on FileSystemException {
    // 句柄晚释放：留给系统清理临时目录。
  }
}

/// fushi-ext 的 JSON 边生成边写进 [path]：`logs` 数组逐条追加，攒满一块才落盘（导出时日志
/// 是全部条目里最大的一份，不再整份放进内存再 `jsonEncode`）。字节与
/// `jsonEncode(<format, version, profileUid, logs, …>)` 相同。
class _ExtWriter {
  _ExtWriter(String path, Map<String, Object?> head)
    : _raf = File(path).openSync(mode: FileMode.write) {
    final String h = jsonEncode(head);
    _buf
      ..write(h.substring(0, h.length - 1))
      ..write(',"logs":[');
  }

  static const int _flushChars = 1 << 20;

  final RandomAccessFile _raf;
  final StringBuffer _buf = StringBuffer();
  bool _firstLog = true;

  void addLog(Map<String, Object?> log) {
    if (!_firstLog) _buf.write(',');
    _firstLog = false;
    _buf.write(jsonEncode(log));
    if (_buf.length >= _flushChars) _flush();
  }

  /// 收尾：`logs` 之后的键按 [tail] 的顺序写完、关文件。
  void finish(Map<String, Object?> tail) {
    _buf.write(']');
    for (final MapEntry<String, Object?> e in tail.entries) {
      _buf
        ..write(',')
        ..write(jsonEncode(e.key))
        ..write(':')
        ..write(jsonEncode(e.value));
    }
    _buf.write('}');
    _flush();
    _raf.closeSync();
  }

  void abort() {
    try {
      _raf.closeSync();
    } on FileSystemException {
      // 已关。
    }
  }

  void _flush() {
    _raf.writeFromSync(utf8.encode(_buf.toString()));
    _buf.clear();
  }
}

class _ExportCard {
  _ExportCard(this.row, this.history);

  final SrsCardCacheRow row;
  final SrsCardHistory history;
}

/// 导出范围（[_Exporter._collect] 的结果）：.apkg 与研究数据集共用这一份范围判据。
class _Scope {
  _Scope({
    required this.tree,
    required this.day,
    required this.nowMs,
    required this.today,
    required this.notes,
    required this.states,
    required this.types,
    required this.cardsOf,
    required this.usedDecks,
    required this.minDueDay,
  });

  final SrsDeckTree tree;
  final SrsDayContext day;
  final int nowMs;
  final int today;

  /// 进包的笔记，按创建时刻（再按 ID）排序。
  final List<String> notes;
  final Map<String, SrsNoteState> states;

  /// 进包笔记的类型（类型已不在的笔记没有条目，写包时跳过）。
  final Map<String, SrsNoteTypeView> types;
  final Map<String, List<_ExportCard>> cardsOf;

  /// 进包卡片所在的牌组及其全部祖先，外加默认牌组。
  final Set<String> usedDecks;
  final int minDueDay;
}

/// 一行 Anki revlog（.apkg 的 revlog 表与研究数据集的 `RevlogEntry` 同一份映射）。
class _RevlogRow {
  const _RevlogRow({
    required this.logId,
    required this.id,
    required this.cid,
    required this.ease,
    required this.ivl,
    required this.lastIvl,
    required this.factor,
    required this.time,
    required this.type,
    required this.origin,
    required this.questionMs,
  });

  /// 原生日志 ID。
  final String logId;
  final int id;
  final int cid;
  final int ease;
  final int ivl;
  final int lastIvl;
  final int factor;
  final int time;
  final int type;

  /// [SrsReviewLog.origin]（研究数据集的附加列，.apkg 不用）。
  final String origin;

  /// [SrsReviewLog.questionMs]（同上）。
  final int? questionMs;
}

/// 研究数据集里一条 revlog 的附加信息（`Dataset` 放不下的）：来源与翻面前用时。
final class SrsRevlogExtra {
  const SrsRevlogExtra({
    required this.id,
    required this.origin,
    required this.questionMs,
  });

  /// 与 `.revlog` 里同一条 `RevlogEntry.id`。
  final int id;

  /// [SrsReviewLog.origin]：`fushi`（在 Fushi 作答）/ `anki`（从 Anki 导入）/ 以后的其他值。
  final String origin;

  /// 翻面前用时（ms）；没记的是 null。
  final int? questionMs;
}

/// 研究数据集里一张卡（`dataset.cards` 的一行）来自哪张 Fushi 卡：捐赠内容（srs_donation_content.dart）按它取卡上的
/// 词、判牌组排除、把查词事件里的卡 ID 换成同一套数字 id，不另算一遍映射。
final class SrsRevlogCardSource {
  const SrsRevlogCardSource({
    required this.id,
    required this.cardId,
    required this.noteId,
    required this.deckId,
  });

  /// 与 `dataset.cards` 同一行的 `CardEntry.id`（[SrsIds.ankiNumericId] of [cardId]）。
  final int id;

  /// Fushi 卡 ID。
  final String cardId;

  /// Fushi 笔记 ID。
  final String noteId;

  /// 卡片所在的 Fushi 牌组（牌组已不在的归默认牌组，同 `CardEntry.deck_id` 的来源）。
  final String deckId;
}

/// [buildSrsRevlogDataset] 的结果：标准 `Dataset`，外加与 `dataset.revlogs` 逐条对齐（同序、同 id）的附加信息与日界，
/// 以及与 `dataset.cards` 逐行对齐的卡片来源。
final class SrsRevlogDatasetExport {
  const SrsRevlogDatasetExport({
    required this.dataset,
    required this.extras,
    required this.cardSources,
    required this.utcOffsetMin,
    required this.rolloverHour,
  });

  final AnkiDataset dataset;

  /// 与 `dataset.revlogs` 同长、同序。
  final List<SrsRevlogExtra> extras;

  /// 与 `dataset.cards` 同长、同序（按 id 升序）。
  final List<SrsRevlogCardSource> cardSources;

  /// 导出时的 UTC 偏移（分钟，东正）与「次日开始」小时（[SrsDayContext]）。
  final int utcOffsetMin;
  final int rolloverHour;
}

class _Exporter {
  _Exporter(this.store, this.options);

  final SrsDbStore store;
  final SrsAnkiExportOptions options;

  /// 这张卡有没有 [SrsLogKind.review] 复习日志（研究数据集只收有复习的笔记）。
  static bool _hasReview(SrsCardHistory h) =>
      h.effective.any((SrsReviewLog l) => l.kind == SrsLogKind.review);

  int _ankiDeckId(String id) =>
      id == store.defaultDeckId ? 1 : SrsIds.ankiNumericId(id);

  /// 卡片所在牌组（牌组已不在的归默认牌组）。
  String _deckOf(SrsDeckTree tree, SrsCardCacheRow c) =>
      tree[c.deckId] == null ? store.defaultDeckId : c.deckId;

  /// 牌组的 Anki 预设 id（dconf / `DeckEntry.preset_id`）：不带预设时所有牌组共用 Anki 默认预设 1。
  int _confIdOf(SrsDeckTree tree, String id) {
    if (!options.withDeckConfigs) return 1;
    final SrsDeckView? self = tree[id];
    if (self == null) return _ankiDeckId(id);
    final SrsDeckView owner = tree.paramsOwner(id);
    // 记忆参数随父牌组，日上限与最大间隔各自独立。只有 Anki 能表示的三项
    // 也相同时才能共享同一个预设，否则子牌组的限制会被父牌组替换。
    final bool same =
        self.newPerDay == owner.newPerDay &&
        self.maxIntervalDays == owner.maxIntervalDays &&
        srsAnkiReviewsPerDayOf(self) == srsAnkiReviewsPerDayOf(owner);
    return _ankiDeckId(same ? owner.id : id);
  }

  /// cards.ord / `CardEntry.template_idx`；模板已删的卡是 null（不进包）。
  static int? _ankiOrd(SrsNoteTypeView t, SrsCardCacheRow c) {
    final int tplPos = t.templates.indexWhere(
      (SrsTemplateDef x) => x.id == c.templateId,
    );
    if (tplPos < 0) return null;
    return t.isCloze ? max(0, c.clozeOrd - 1) : tplPos;
  }

  /// 导出范围：[deckId] 子树（null = 全部）里有可见卡的未删笔记；[reviewedOnly] 时只留至少一张（模板还在的）
  /// 卡有 [SrsLogKind.review] 日志的笔记。
  Future<_Scope> _collect({String? deckId, required bool reviewedOnly}) async {
    final SrsDeckTree tree = await store.deckTree();
    final SrsDayContext day = await store.dayContext();
    final (int nowMs, _) = store.now();
    final int today = day.dayIndexOf(nowMs);
    final Set<String>? scope = deckId == null
        ? null
        : tree.subtree(deckId).toSet();

    // 范围内的笔记。
    final List<SrsCardCacheRow> all = await store.cardRowsWhere(
      const <String, Object?>{},
    );
    final Set<String> noteIds = <String>{
      for (final SrsCardCacheRow c in all)
        if (!c.hidden && (scope == null || scope.contains(c.deckId))) c.noteId,
    };
    // 卡片历史按块一次预读；卡按笔记先分好组（以前每条笔记各查三次、每张卡各查四五次，每条笔记还把全部卡片行
    // 过滤一遍——平方级，BUG-3543）。第一趟（范围、类型、牌组、crt）只要类型 / 删除 / 创建时刻：读笔记缓存行；
    // 字段正文到写笔记行时才按块读视图、写完即丢（BUG-6013：以前整个范围的视图连同修改记录一次收齐）。
    final Map<String, SrsNoteState> states = await store.noteStates(noteIds);
    final List<String> notes = <String>[
      for (final String id in noteIds)
        if (states[id] case final SrsNoteState n when n.deletedAt == null) id,
    ];
    notes.sort((String a, String b) {
      final int c = states[a]!.createdAt.compareTo(states[b]!.createdAt);
      return c != 0 ? c : a.compareTo(b);
    });

    final Map<String, List<SrsCardCacheRow>> visibleCardsOf =
        <String, List<SrsCardCacheRow>>{};
    for (final SrsCardCacheRow c in all) {
      if (!c.hidden) (visibleCardsOf[c.noteId] ??= <SrsCardCacheRow>[]).add(c);
    }
    final Map<String, SrsCardHistory> histories = await store
        .histories(<String>[
          for (final String n in notes)
            for (final SrsCardCacheRow c
                in visibleCardsOf[n] ?? const <SrsCardCacheRow>[])
              c.id,
        ]);
    final Map<String, SrsNoteTypeView> types = <String, SrsNoteTypeView>{};
    final Map<String, List<_ExportCard>> cardsOf =
        <String, List<_ExportCard>>{};
    final Set<String> usedDecks = <String>{store.defaultDeckId};
    int minDueDay = today;
    final Set<String> unreviewed = <String>{};
    for (final String n in notes) {
      final String typeId = states[n]!.noteTypeId;
      final SrsNoteTypeView? t = types[typeId] ?? await store.noteType(typeId);
      if (t == null) continue;
      if (reviewedOnly &&
          !(visibleCardsOf[n] ?? const <SrsCardCacheRow>[]).any(
            (SrsCardCacheRow c) =>
                _hasReview(histories[c.id]!) && _ankiOrd(t, c) != null,
          )) {
        unreviewed.add(n);
        continue;
      }
      types[typeId] = t;
      final List<_ExportCard> cs = <_ExportCard>[];
      for (final SrsCardCacheRow c
          in visibleCardsOf[n] ?? const <SrsCardCacheRow>[]) {
        final SrsCardHistory h = histories[c.id]!;
        cs.add(_ExportCard(c, h));
        String? d = _deckOf(tree, c);
        while (d != null) {
          usedDecks.add(d);
          d = tree.parentOf(d);
        }
        final int? due = h.state.dueDay;
        if (options.withScheduling &&
            h.state.queue == SrsQueue.review &&
            due != null) {
          minDueDay = min(minDueDay, due);
        }
      }
      cardsOf[n] = cs;
    }
    if (unreviewed.isNotEmpty) {
      notes.removeWhere(unreviewed.contains);
    }
    return _Scope(
      tree: tree,
      day: day,
      nowMs: nowMs,
      today: today,
      notes: notes,
      states: states,
      types: types,
      cardsOf: cardsOf,
      usedDecks: usedDecks,
      minDueDay: minDueDay,
    );
  }

  /// [queue]（日志与它在包里归的卡）→ revlog 行，按 revlog id 升序。
  ///
  /// revlog id = 原生日志 occurredAt；撞号按 (时刻, 日志 ID) 排序依次 +1 ms。`lastIvl` 是同一张卡上一行的
  /// `ivl`（只在 [queue] 里算）。[fullDuration] 时 `time` 写真实用时（研究数据集，训练要用），否则同 Anki
  /// 截到 60 s（kSrsMaxAnswerDurationMs，与导入判等价同一封顶）。
  List<_RevlogRow> _revlogRows(
    List<(SrsReviewLog, int)> queue, {
    required bool fullDuration,
  }) {
    queue.sort(((SrsReviewLog, int) a, (SrsReviewLog, int) b) {
      final int c = a.$1.occurredAt.compareTo(b.$1.occurredAt);
      return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
    });
    final Set<int> used = <int>{};
    final Map<int, int> lastIvl = <int, int>{};
    final List<_RevlogRow> rows = <_RevlogRow>[];
    for (final (SrsReviewLog l, int cid) in queue) {
      int id = l.occurredAt;
      while (used.contains(id)) {
        id++;
      }
      used.add(id);
      final int ivl = _revlogIvl(l);
      final SrsScheduleResult? r = l.result;
      rows.add(
        _RevlogRow(
          logId: l.id,
          id: id,
          cid: cid,
          ease: _revlogEase(l),
          ivl: ivl,
          lastIvl: lastIvl[cid] ?? 0,
          factor: r == null || (r.queue == SrsQueue.newCard && r.reps == 0)
              ? 0
              : (r.ease ?? 2500),
          time: fullDuration
              ? l.durationMs
              : min(l.durationMs, kSrsMaxAnswerDurationMs),
          type: SrsReviewType.toAnki(l.reviewType),
          origin: l.origin,
          questionMs: l.questionMs,
        ),
      );
      lastIvl[cid] = ivl;
    }
    return rows;
  }

  /// Anki 研究数据集（`.revlog`，同 Anki `Collection::export_dataset`）。
  ///
  /// 卡片 / 牌组 / revlog 的数字 id 与各列取值和 .apkg 导出同一份映射（[_collect] / [_ankiOrd] /
  /// [_confIdOf] / [_revlogRows]）。范围：当前 profile 全部牌组里至少一张卡有 [SrsLogKind.review] 日志的笔记，
  /// 这些笔记的全部可见卡（模板已删的除外）都进 `cards`；revlog 只取 [SrsLogKind.review]（不含手动改期 /
  /// 重排，Fushi 内部事件也不进），用时不截断，再按 Anki 的数据集口径过滤
  /// `(ease between 1 and 4) or (ease = 0 and factor = 0)`、按 (cid, id) 排序；`usn` 恒 0。牌组是进包卡片的牌组及其
  /// 祖先（加默认牌组），`parent_id` 是直接父牌组（顶层 0）；`next_day_at` 是「今天」之后那一天的开始时刻（秒）。
  Future<SrsRevlogDatasetExport> dataset() async {
    final _Scope sc = await _collect(reviewedOnly: true);
    final List<(AnkiCardEntry, SrsRevlogCardSource)> cards =
        <(AnkiCardEntry, SrsRevlogCardSource)>[];
    final List<(SrsReviewLog, int)> queue = <(SrsReviewLog, int)>[];
    for (final String n in sc.notes) {
      final SrsNoteTypeView? t = sc.types[sc.states[n]!.noteTypeId];
      if (t == null) continue;
      final int nid = SrsIds.ankiNumericId(n);
      for (final _ExportCard ec in sc.cardsOf[n] ?? const <_ExportCard>[]) {
        final int? ord = _ankiOrd(t, ec.row);
        if (ord == null) continue;
        final int cid = SrsIds.ankiNumericId(ec.row.id);
        final String deck = _deckOf(sc.tree, ec.row);
        cards.add((
          AnkiCardEntry(
            id: cid,
            noteId: nid,
            deckId: _ankiDeckId(deck),
            templateIdx: ord,
            notetypeId: t.ankiNum,
          ),
          SrsRevlogCardSource(
            id: cid,
            cardId: ec.row.id,
            noteId: n,
            deckId: deck,
          ),
        ));
        for (final SrsReviewLog l in ec.history.effective) {
          if (l.kind == SrsLogKind.review) queue.add((l, cid));
        }
      }
    }
    final List<_RevlogRow> rows =
        <_RevlogRow>[
          for (final _RevlogRow r in _revlogRows(queue, fullDuration: true))
            if ((r.ease >= 1 && r.ease <= 4) || (r.ease == 0 && r.factor == 0))
              r,
        ]..sort((_RevlogRow a, _RevlogRow b) {
          final int c = a.cid.compareTo(b.cid);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
    final List<AnkiRevlogEntry> revlogs = <AnkiRevlogEntry>[
      for (final _RevlogRow r in rows)
        AnkiRevlogEntry(
          id: r.id,
          cid: r.cid,
          buttonChosen: r.ease,
          interval: r.ivl,
          lastInterval: r.lastIvl,
          easeFactor: r.factor,
          takenMillis: r.time,
          reviewKind: r.type,
        ),
    ];
    cards.sort(
      (
        (AnkiCardEntry, SrsRevlogCardSource) a,
        (AnkiCardEntry, SrsRevlogCardSource) b,
      ) => a.$1.id.compareTo(b.$1.id),
    );
    final List<AnkiDeckEntry> decks = <AnkiDeckEntry>[
      for (final String id in sc.usedDecks)
        AnkiDeckEntry(
          id: _ankiDeckId(id),
          parentId: switch (sc.tree[id] == null ? null : sc.tree.parentOf(id)) {
            final String p => _ankiDeckId(p),
            null => 0,
          },
          presetId: _confIdOf(sc.tree, id),
        ),
    ]..sort((AnkiDeckEntry a, AnkiDeckEntry b) => a.id.compareTo(b.id));
    return SrsRevlogDatasetExport(
      dataset: AnkiDataset(
        revlogs: revlogs,
        cards: <AnkiCardEntry>[for (final (AnkiCardEntry c, _) in cards) c],
        decks: decks,
        nextDayAt: sc.day.dayStartMs(sc.today + 1) ~/ 1000,
      ),
      extras: <SrsRevlogExtra>[
        for (final _RevlogRow r in rows)
          SrsRevlogExtra(id: r.id, origin: r.origin, questionMs: r.questionMs),
      ],
      cardSources: <SrsRevlogCardSource>[
        for (final (_, SrsRevlogCardSource src) in cards) src,
      ],
      utcOffsetMin: sc.day.utcOffsetMin,
      rolloverHour: sc.day.rolloverHour,
    );
  }

  Future<void> run(File out, {String? deckId, SrsMediaLoad? loadMedia}) async {
    final _Scope sc = await _collect(deckId: deckId, reviewedOnly: false);
    final SrsDeckTree tree = sc.tree;
    final SrsDayContext day = sc.day;
    final int nowMs = sc.nowMs;
    final List<String> notes = sc.notes;
    final Map<String, SrsNoteState> states = sc.states;
    final Map<String, SrsNoteTypeView> types = sc.types;
    final Map<String, List<_ExportCard>> cardsOf = sc.cardsOf;
    final Set<String> usedDecks = sc.usedDecks;
    // crt 取最早到期日之前：review 卡的 due（相对 crt 的天数）恒非负。
    final int crtDay = sc.minDueDay;
    final int crtSecs = day.dayStartMs(crtDay) ~/ 1000;
    final int nowSecs = nowMs ~/ 1000;

    final Directory tmp = await createScratchTemp('fushi_apkg_');
    final File dbFile = File('${tmp.path}${Platform.pathSeparator}c.anki21');
    // 兼容 Anki：只写 Anki 认识的条目，不附带 fushi-ext（日志也就不必写）。
    final File? extFile = options.ankiCompatible
        ? null
        : File('${tmp.path}${Platform.pathSeparator}fushi-ext.json');
    final _ExtWriter? ext = extFile == null
        ? null
        : _ExtWriter(extFile.path, <String, Object?>{
            'format': srsFushiExtFormat,
            'version': srsFushiExtVersion,
            'profileUid': store.profileUid,
          });
    final Database db = sqlite3.open(dbFile.path);
    // 包内媒体：导出名 → 本机媒体库里的文件名。字段引用的是本机名，两边相同；模板 / CSS 引用的按
    // [_planTemplateMedia] 定的名字导出（原名 / 下划线开头，BUG-5958）；笔记类型的媒体别名
    // （[SrsNoteTypeView.mediaAliases]）另把本机文件按原下划线名再放一份，卡面脚本在运行时拼出的名字到 Anki 里
    // 照样找得到（BUG-5950）。
    final Map<String, String> mediaRefs = <String, String>{};
    // 定名时已读出的本机媒体（本机名 → 字节，null = 本机没有），写包时不再读一遍。
    final Map<String, Uint8List?> loaded = <String, Uint8List?>{};
    try {
      db.execute(_schema11);
      final PreparedStatement insNote = db.prepare(
        'INSERT INTO notes VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      );
      final PreparedStatement insCard = db.prepare(
        'INSERT INTO cards VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      );
      final PreparedStatement insRev = db.prepare(
        'INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)',
      );
      final Map<String, int> revlogIds = <String, int>{};
      final Map<String, int> extLogCards = <String, int>{};
      final Map<String, Object?> extNotes = <String, Object?>{};
      // 笔记数字 id 是 ankiNumericId 派生的，不是创建时刻：创建时刻另记，回导时恢复。
      final Map<String, int> extCreatedAt = <String, int>{};
      final List<(SrsReviewLog, int)> revlogQueue = <(SrsReviewLog, int)>[];
      int newPos = 0;
      try {
        db.execute('BEGIN');
        // 按创建时刻的顺序逐块读视图写笔记行（[SrsNoteViewChunks.forEachNoteViews]），一次只持有一块。
        await store.forEachNoteViews(notes, (
          Map<String, SrsNoteView?> chunk,
        ) async {
          for (final SrsNoteView? n in chunk.values) {
            // 两趟之间被彻底清除的笔记（没有视图了）不写。
            if (n == null) continue;
            final SrsNoteTypeView? t = types[states[n.id]!.noteTypeId];
            if (t == null) continue;
            // 释义样式去重的引用行展开回内联 `<style>`：导出包自包含，AnkiDroid / AnkiMobile
            // 不必认识 `<link>`、也不必带共享样式文件（Fushi 回导时会重新去重）。
            final List<String> values = <String>[
              for (final SrsFieldDef f in t.fields)
                await store.expandStyles(n.field(f.id)),
            ];
            for (final String v in values) {
              _addMediaRefs(mediaRefs, srsMediaRefsIn(v));
            }
            final String sort = values.isEmpty
                ? ''
                : ankiStripHtml(values.first).trim();
            final int nid = SrsIds.ankiNumericId(n.id);
            insNote.execute(<Object?>[
              nid,
              n.guid,
              t.ankiNum,
              nowSecs,
              -1,
              n.tags.isEmpty ? '' : ' ${n.tags.join(' ')} ',
              values.join('\x1f'),
              sort,
              _checksum(sort),
              0,
              '',
            ]);
            if (n.source != null) extNotes[n.guid] = n.source!.toJson();
            extCreatedAt[n.guid] = n.createdAt;
            for (final _ExportCard ec
                in cardsOf[n.id] ?? const <_ExportCard>[]) {
              final SrsCardCacheRow c = ec.row;
              final int? ord = _ankiOrd(t, c);
              if (ord == null) continue;
              final int cid = SrsIds.ankiNumericId(c.id);
              final SrsScheduleResult s = ec.history.state;
              final String deck = _deckOf(tree, c);
              // 不带学习进度：一律作为新卡（按出卡顺序排位）、去掉暂停，同 Anki「不含学习
              // 进度」导出。
              final bool asNew = !options.withScheduling;
              final List<Object?> sched = asNew
                  ? <Object?>[0, 0, newPos, 0]
                  : _cardSchedule(s, crtDay: crtDay, newPos: newPos);
              if (asNew || s.queue == SrsQueue.newCard) newPos++;
              insCard.execute(<Object?>[
                cid,
                nid,
                _ankiDeckId(deck),
                ord,
                nowSecs,
                -1,
                sched[0], // type
                c.suspended && !asNew ? -1 : sched[1], // queue
                sched[2], // due
                asNew ? 0 : s.scheduledDays,
                sched[3], // factor
                asNew ? 0 : s.reps,
                asNew ? 0 : s.lapses,
                0,
                0,
                0,
                c.flag,
                '',
              ]);
              if (asNew) continue;
              for (final SrsReviewLog l in ec.history.all) {
                ext?.addLog(l.toJson());
                // 「更改笔记类型」继承来的前身卡日志：记下它在包里归哪张卡，回导时跟到这张卡上。
                if (l.cardId != c.id) extLogCards[l.id] = cid;
              }
              for (final SrsReviewLog l in ec.history.effective) {
                if (_revlogKinds.contains(l.kind)) {
                  revlogQueue.add((l, cid));
                }
              }
            }
          }
        });

        for (final _RevlogRow r in _revlogRows(
          revlogQueue,
          fullDuration: false,
        )) {
          revlogIds[r.logId] = r.id;
          insRev.execute(<Object?>[
            r.id,
            r.cid,
            -1,
            r.ease,
            r.ivl,
            r.lastIvl,
            r.factor,
            r.time,
            r.type,
          ]);
        }

        // 字段引用都已进 [mediaRefs]（它们的名字不能改），模板 / CSS 引用的再在剩下的名字里定名。
        final Map<String, Map<String, String>> templateRenames =
            loadMedia == null
            ? const <String, Map<String, String>>{}
            : await _planTemplateMedia(
                types.values,
                mediaRefs,
                loaded,
                loadMedia,
              );
        final Map<String, Object?> models = <String, Object?>{
          for (final SrsNoteTypeView t in types.values)
            '${t.ankiNum}': _modelJson(
              t,
              nowSecs,
              mediaRefs,
              templateRenames[t.id] ?? const <String, String>{},
            ),
        };
        final (Map<String, Object?> decks, Map<String, Object?> dconf) =
            _decksJson(tree, usedDecks, nowSecs);
        db.execute(
          'INSERT INTO col VALUES (1,?,?,?,11,0,0,0,?,?,?,?,?)',
          <Object?>[
            crtSecs,
            nowMs,
            nowMs,
            jsonEncode(<String, Object?>{
              'activeDecks': <int>[1],
              'curDeck': 1,
              'newSpread': 0,
              'collapseTime': 1200,
              'timeLim': 0,
              'estTimes': true,
              'dueCounts': true,
              'curModel': null,
              'nextPos': newPos + 1,
              'sortType': 'noteFld',
              'sortBackwards': false,
              'addToCur': true,
              'schedVer': 2,
              'rollover': day.rolloverHour,
              'creationOffset': -day.utcOffsetMin,
              'localOffset': -day.utcOffsetMin,
              'fsrs': true,
            }),
            jsonEncode(models),
            jsonEncode(decks),
            jsonEncode(dconf),
            '{}',
          ],
        );
        db.execute('COMMIT');
      } finally {
        insNote.close();
        insCard.close();
        insRev.close();
      }

      ext?.finish(<String, Object?>{
        'revlogIds': revlogIds,
        if (extLogCards.isNotEmpty) 'logCards': extLogCards,
        'notes': extNotes,
        'noteCreatedAt': extCreatedAt,
        'decks': <Map<String, Object?>>[
          for (final String d in usedDecks)
            if (options.withDeckConfigs && tree[d] != null)
              <String, Object?>{
                'name': tree.fullName(d),
                'values': <String, Object?>{
                  // 主上限仍为缺省时也要保留原值，否则回导会把 Anki 的合并上限
                  // （或仅限分钟时的 9999）误当成主上限。
                  if (tree[d]!.edits[SrsFieldKeys.deckLimits] == null)
                    SrsFieldKeys.deckLimits: <String, int>{
                      'new': tree[d]!.newPerDay,
                      'review': tree[d]!.reviewsPerDay,
                    },
                  for (final String k in srsFushiExtDeckKeys)
                    if (tree[d]!.edits[k] != null) k: tree[d]!.edits.value(k),
                },
              },
        ],
      });
    } on Object {
      ext?.abort();
      db.close();
      await _deleteQuietly(tmp);
      rethrow;
    }
    db.close();

    // 条目逐个写进 zip 文件：集合与 fushi-ext 从临时文件分块原生 deflate，媒体读一个写一个。
    final ZipFileEncoder zip = ZipFileEncoder()..create(out.path);
    try {
      addFileNativeDeflate(zip, dbFile, 'collection.anki21');
      final Map<String, String> mediaJson = <String, String>{};
      if (loadMedia != null) {
        int i = 0;
        for (final String name in mediaRefs.keys.toList()..sort()) {
          final String stored = mediaRefs[name]!;
          final Uint8List? b = loaded.containsKey(stored)
              ? loaded[stored]
              : await loadMedia(stored);
          if (b == null) continue;
          zip.addArchiveFile(nativeDeflatedArchiveFile('$i', b));
          mediaJson['$i'] = name;
          i++;
        }
      }
      zip.addArchiveFile(
        nativeDeflatedArchiveFile('media', utf8.encode(jsonEncode(mediaJson))),
      );
      if (extFile != null) addFileNativeDeflate(zip, extFile, srsFushiExtEntry);
    } finally {
      zip.closeSync();
      await _deleteQuietly(tmp);
    }
  }

  /// revlog.ease：kind=review 的行写真实评分（含 Anki 导入的筛选牌组复习 type 3，评分 1–4 是真复习），
  /// 其余（手动改期 / 重排 / 无评分）写 0——Anki 与训练端都按 ease 0 认手动改期。普通导出与捐赠包同一条规则。
  int _revlogEase(SrsReviewLog l) =>
      l.kind == SrsLogKind.review ? (l.rating ?? 0) : 0;

  /// [type, queue, due, factor]
  List<Object?> _cardSchedule(
    SrsScheduleResult s, {
    required int crtDay,
    required int newPos,
  }) => switch (s.queue) {
    SrsQueue.newCard => <Object?>[0, 0, newPos, 0],
    SrsQueue.learning => <Object?>[
      1,
      1,
      (s.dueAt ?? 0) ~/ 1000,
      s.ease ?? 2500,
    ],
    SrsQueue.relearning => <Object?>[
      3,
      1,
      (s.dueAt ?? 0) ~/ 1000,
      s.ease ?? 2500,
    ],
    SrsQueue.review => <Object?>[
      2,
      2,
      (s.dueDay ?? crtDay) - crtDay,
      s.ease ?? 2500,
    ],
  };

  /// revlog.ivl：复习间隔天数；学习步是负的秒数。
  static int _revlogIvl(SrsReviewLog l) {
    final SrsScheduleResult? r = l.result;
    if (r == null) return 0;
    switch (r.queue) {
      case SrsQueue.review:
        return r.scheduledDays;
      case SrsQueue.learning:
      case SrsQueue.relearning:
        final int? at = r.dueAt;
        if (at == null) return 0;
        return -max(1, (at - l.occurredAt) ~/ 1000);
      case SrsQueue.newCard:
        return 0;
    }
  }

  /// Anki 的 csum：去 HTML 后首字段 SHA-1 的前 8 个十六进制位。
  static int _checksum(String text) => int.parse(
    sha1.convert(utf8.encode(text)).toString().substring(0, 8),
    radix: 16,
  );

  /// 引用到的本机媒体：导出名就是本机名。
  static void _addMediaRefs(Map<String, String> media, Iterable<String> refs) {
    for (final String r in refs) {
      media.putIfAbsent(r, () => r);
    }
  }

  /// 笔记类型 [t] 的媒体别名里下划线开头的原名：本机文件按原名再导出一份（卡面脚本运行时拼出的名字在 Anki
  /// 里找得到；模板 / CSS 静态引用的也在这里先占住原名）。两个笔记类型把同一个原名指向内容不同的文件时先到的
  /// 算数（Anki 的媒体目录是平的，一个名字只能有一份），记日志；静态引用的那一方由 [_planTemplateMedia] 另起名。
  /// 不以下划线开头的原名不按原名放：Anki「检查媒体」会把只被模板 / CSS 引用的这种文件列成未使用。
  static void _addMediaAliases(Map<String, String> media, SrsNoteTypeView t) {
    for (final MapEntry<String, String> e in t.mediaAliases.asMap.entries) {
      if (!e.key.startsWith('_')) continue;
      final String? had = media[e.key];
      if (had == null) {
        media[e.key] = e.value;
      } else if (had != e.value) {
        engineLog.logDiagnostic(
          'SrsApkgExport',
          'media alias ${e.key} of note type ${t.id} -> ${e.value} '
              'conflicts with $had already exported under that name; kept the first',
        );
      }
    }
  }

  /// 模板 / CSS 引用的媒体在包里叫什么（BUG-5958）：笔记类型 id → 「本机名 → 导出名」（同名的不列），选中的名字
  /// 同时登记进 [media]（导出名 → 本机名）。调用前 [media] 里已是字段引用（名字不能改）。
  ///
  /// Anki「检查媒体」只数笔记字段里的引用，模板 / CSS 引用的文件不以下划线开头就算「未使用」（rslib
  /// media/check.rs）；Anki 导出也只带模板 / CSS 里下划线开头的文件（rslib text.rs
  /// `extract_underscored_references`）。所以导出名依次取：
  /// 1. 别名表里的原名（导入时记下的，[SrsMediaAliases]；不以下划线开头的原名前面补 `_`）；
  /// 2. 本机名本身以下划线开头就用它，否则 `_` + 本机名（Fushi 里建的笔记类型、本修复以前导入的牌组）；
  /// 已被内容不同的文件占了就退到下一个，再退到 `_<k>_<本机名>`。
  ///
  /// 只改本机确有其文件的引用（[loadMedia] 读得到，读到的存进 [loaded]）：模板里的 `{{字段}}`、脚本里碰巧长得
  /// 像文件名的字符串不动。没给 [loadMedia]（不带媒体）时不调用。
  Future<Map<String, Map<String, String>>> _planTemplateMedia(
    Iterable<SrsNoteTypeView> types,
    Map<String, String> media,
    Map<String, Uint8List?> loaded,
    SrsMediaLoad loadMedia,
  ) async {
    // 运行时别名改不了模板（名字是脚本拼的），先占原名；静态引用改得了，让它们后定。
    for (final SrsNoteTypeView t in types) {
      _addMediaAliases(media, t);
    }
    final Map<String, Map<String, String>> out =
        <String, Map<String, String>>{};
    for (final SrsNoteTypeView t in types) {
      final Map<String, String> original = _exportNamesOf(t.mediaAliases);
      bool known(String n) =>
          original.containsKey(n) || SrsMediaStore.isContentName(n);
      final List<String> refs = <String>{
        for (final String text in <String>[
          for (final SrsTemplateDef tpl in t.templates) ...<String>[
            tpl.front,
            tpl.back,
          ],
          t.css,
        ]) ...<String>{
          ...srsMediaRefsIn(text, includeStatic: true),
          ...srsStaticMediaTokensIn(text, known),
        },
      }.toList()..sort();
      final Map<String, String> renames = <String, String>{};
      for (final String stored in refs) {
        if (!_isRenamableRef(stored)) {
          media.putIfAbsent(stored, () => stored);
          continue;
        }
        if (!loaded.containsKey(stored)) {
          loaded[stored] = await loadMedia(stored);
        }
        if (loaded[stored] == null) {
          media.putIfAbsent(stored, () => stored);
          continue;
        }
        final String name = _claimExportName(media, stored, <String>[
          ?original[stored],
          stored.startsWith('_') ? stored : '_$stored',
        ]);
        if (name != stored) renames[stored] = name;
      }
      if (renames.isNotEmpty) out[t.id] = renames;
    }
    return out;
  }

  /// 别名表 [a] 反过来：本机名 → 导出名（原名；不以下划线开头的补 `_`）。几个原名指向同一份文件时取下划线开头的、
  /// 再按原名序取第一个（内容相同，引用全改成这一个即可；其余下划线原名照样由 [_addMediaAliases] 放进包）。
  /// 放进引号 / `url()` 里不安全的原名（[_isSafeExportName]）不用。
  static Map<String, String> _exportNamesOf(SrsMediaAliases a) {
    final Map<String, String> out = <String, String>{};
    for (final bool underscored in <bool>[true, false]) {
      for (final MapEntry<String, String> e in a.asMap.entries) {
        if (e.key.startsWith('_') != underscored) continue;
        final String name = underscored ? e.key : '_${e.key}';
        if (_isSafeExportName(name)) out.putIfAbsent(e.value, () => name);
      }
    }
    return out;
  }

  /// 依次试 [candidates]（不安全的跳过），第一个没被别的文件占的给 [stored]；都占了就 `_<k>_<本机名>`。都不行
  /// （本机名本身就放不进引用）= 不改名。
  static String _claimExportName(
    Map<String, String> media,
    String stored,
    List<String> candidates,
  ) {
    bool take(String name) {
      if (!_isSafeExportName(name)) return false;
      final String? had = media[name];
      if (had != null && had != stored) return false;
      media[name] = stored;
      return true;
    }

    for (final String c in candidates) {
      if (take(c)) return c;
    }
    for (int k = 2; k < media.length + 3; k++) {
      final String c = '_${k}_$stored';
      if (take(c)) return c;
    }
    media.putIfAbsent(stored, () => stored);
    return stored;
  }

  /// 模板 / CSS 里的这个引用能不能改名：名字合规（[srsIsMediaAliasName]）、不是 `{{字段}}` 占位。
  static bool _isRenamableRef(String name) =>
      srsIsMediaAliasName(name) && !name.contains('{') && !name.contains('}');

  /// 能原样放进模板 / CSS 引用（引号、`url()`、属性值）且导入时按同一个名字读回来的导出名：合规、以下划线开头、
  /// 不含空白与 `"'()%&<>[]{}#?\`（这些要转义或会被当成 URL 的一部分，[srsRewriteMediaRefs] 不转义）。
  static bool _isSafeExportName(String name) {
    if (!name.startsWith('_') || !srsIsMediaAliasName(name)) return false;
    for (final int c in name.codeUnits) {
      if (c <= 0x20 || _unsafeInRef.contains(c)) return false;
    }
    return true;
  }

  static final Set<int> _unsafeInRef = r'''"'()%&<>[]{}#?\'''.codeUnits.toSet();

  /// [renames]：模板 / CSS 引用的本机名 → 导出名（[_planTemplateMedia]）。
  Map<String, Object?> _modelJson(
    SrsNoteTypeView t,
    int nowSecs,
    Map<String, String> mediaRefs,
    Map<String, String> renames,
  ) {
    final Map<String, String> idToName = <String, String>{
      for (final SrsFieldDef f in t.fields) f.id: f.name,
    };
    final List<Map<String, Object?>> tmpls = <Map<String, Object?>>[];
    for (int i = 0; i < t.templates.length; i++) {
      final SrsTemplateDef tpl = t.templates[i];
      final String q = srsRewriteMediaRefs(
        templateIdsToNames(tpl.front, idToName),
        renames,
        anyStatic: true,
      );
      final String a = srsRewriteMediaRefs(
        templateIdsToNames(tpl.back, idToName),
        renames,
        anyStatic: true,
      );
      _addMediaRefs(mediaRefs, srsMediaRefsIn(q, includeStatic: true));
      _addMediaRefs(mediaRefs, srsMediaRefsIn(a, includeStatic: true));
      tmpls.add(<String, Object?>{
        'name': tpl.name,
        'ord': i,
        'qfmt': q,
        'afmt': a,
        'bqfmt': '',
        'bafmt': '',
        'did': null,
        'bfont': '',
        'bsize': 0,
        if (tpl.ankiNum != null) 'id': tpl.ankiNum,
      });
    }
    final String css = srsRewriteMediaRefs(t.css, renames, anyStatic: true);
    _addMediaRefs(mediaRefs, srsMediaRefsIn(css, includeStatic: true));
    final List<int> allOrds = <int>[
      for (int i = 0; i < t.fields.length; i++) i,
    ];
    return <String, Object?>{
      'id': t.ankiNum,
      'name': t.name,
      'type': t.isCloze ? 1 : 0,
      'mod': nowSecs,
      'usn': -1,
      'sortf': switch (t.fields.indexWhere(
        (SrsFieldDef f) => f.id == t.effectiveSortFieldId,
      )) {
        final int i when i > 0 => i,
        _ => 0,
      },
      'did': 1,
      'tmpls': tmpls,
      'flds': <Map<String, Object?>>[
        for (int i = 0; i < t.fields.length; i++)
          <String, Object?>{
            'name': t.fields[i].name,
            'ord': i,
            'sticky': false,
            'rtl': false,
            'font': 'Arial',
            'size': 20,
            'description': t.fields[i].description,
            'plainText': false,
            'collapsed': false,
            'excludeFromSearch': false,
            if (t.fields[i].ankiNum != null) 'id': t.fields[i].ankiNum,
          },
      ],
      'css': css,
      'latexPre': _latexPre,
      'latexPost': '\\end{document}',
      'latexsvg': false,
      'req': <Object?>[
        for (int i = 0; i < t.templates.length; i++)
          <Object?>[i, 'any', allOrds],
      ],
    };
  }

  (Map<String, Object?>, Map<String, Object?>) _decksJson(
    SrsDeckTree tree,
    Set<String> used,
    int nowSecs,
  ) {
    final Map<String, Object?> decks = <String, Object?>{};
    final Map<String, Object?> dconf = <String, Object?>{};
    for (final String id in used) {
      final SrsDeckView? d = tree[id];
      final String name = id == store.defaultDeckId || d == null
          ? 'Default'
          : tree.fullName(id);
      final String ownerId = d == null ? id : tree.paramsOwner(id).id;
      // 不带牌组预设：所有牌组共用 Anki 的默认预设（id 1，全部取默认值）。
      final int confId = _confIdOf(tree, id);
      decks['${_ankiDeckId(id)}'] = <String, Object?>{
        'id': _ankiDeckId(id),
        'mod': nowSecs,
        'name': name,
        'usn': -1,
        'lrnToday': <int>[0, 0],
        'revToday': <int>[0, 0],
        'newToday': <int>[0, 0],
        'timeToday': <int>[0, 0],
        'collapsed': d?.collapsed ?? false,
        'browserCollapsed': false,
        'desc': '',
        'dyn': 0,
        'conf': confId,
        'extendNew': 0,
        'extendRev': 0,
      };
      if (!dconf.containsKey('$confId')) {
        dconf['$confId'] = options.withDeckConfigs
            ? _dconfJson(
                confId,
                tree[ownerId],
                d,
                confId == _ankiDeckId(ownerId)
                    ? tree[ownerId]?.name ?? 'Default'
                    : name,
                nowSecs,
              )
            : _dconfJson(confId, null, null, 'Default', nowSecs);
      }
    }
    return (decks, dconf);
  }

  Map<String, Object?> _dconfJson(
    int id,
    SrsDeckView? owner,
    SrsDeckView? self,
    String name,
    int nowSecs,
  ) {
    final SrsDeckView? o = owner ?? self;
    final List<double> fsrs6 = o?.fsrs6?.params ?? const <double>[];
    return <String, Object?>{
      'id': id,
      'mod': nowSecs,
      'name': name,
      'usn': -1,
      'maxTaken': 60,
      'autoplay': o?.autoplayAudio ?? true,
      'timer': 0,
      'replayq': o?.replayQuestionAudio ?? true,
      'new': <String, Object?>{
        'bury': false,
        'delays':
            o?.learnStepsFor(o.localAlgorithm) ?? SrsDeckView.defaultLearnSteps,
        'initialFactor': 2500,
        'ints': <int>[1, 4, 0],
        'order': 1,
        'perDay': self?.newPerDay ?? 20,
      },
      'rev': <String, Object?>{
        'bury': false,
        'ease4': 1.3,
        'ivlFct': 1.0,
        'maxIvl': self?.maxIntervalDays ?? 36500,
        'perDay': srsAnkiReviewsPerDayOf(self),
        'hardFactor': 1.2,
      },
      'lapse': <String, Object?>{
        'delays':
            o?.relearnStepsFor(o.localAlgorithm) ??
            SrsDeckView.defaultRelearnSteps,
        'leechAction': 1,
        'leechFails': 8,
        'minInt': 1,
        'mult': 0.0,
      },
      'dyn': false,
      // 出卡顺序按 Fushi 实际生效的写（srs_apkg_common.dart 的映射）：own 祖先按 RWKV 排程时复习顺序固定按
      // 可提取度。已知问题（这次不改）：newSortOrder / newGatherPriority 恒写 0，与 Fushi 的新卡顺序不对应
      // （Fushi 之间导入导出走 fushi-ext 的 newOrder 原值）。
      'newMix': srsAnkiNewMixOf(o?.newCardMix ?? SrsNewCardMix.afterReviews),
      'newPerDayMinimum': 0,
      'interdayLearningMix': 0,
      'reviewOrder': srsAnkiReviewOrderOf(
        o == null || o.localAlgorithm.usesRwkv
            ? SrsReviewCardOrder.retrievability
            : o.reviewCardOrder,
      ),
      'newSortOrder': 0,
      'newGatherPriority': 0,
      'buryInterdayLearning': false,
      'fsrsWeights': <double>[],
      'fsrsParams5': <double>[],
      // 只写 FSRS-6 参数组；FSRS-7 参数 Anki 主线不认，不写。
      'fsrsParams6': fsrs6.length == SrsAlgorithm.fsrs6.paramCount
          ? fsrs6
          : <double>[],
      // Anki RWKV fork 认这个键（导入时读的就是它）；Anki 主线忽略。
      if (o?.localAlgorithm == SrsAlgorithm.rwkv) 'rwkvReviewEnabled': true,
      'desiredRetention': o?.desiredRetention ?? 0.9,
      'ignoreRevlogsBeforeDate': '',
      'easyDaysPercentages': <double>[1, 1, 1, 1, 1, 1, 1],
      'stopTimerOnAnswer': false,
      'secondsToShowQuestion': 0.0,
      'secondsToShowAnswer': 0.0,
      'questionAction': 0,
      'answerAction': 0,
      'waitForAudio': true,
      'sm2Retention': 0.9,
      'weightSearch': '',
    };
  }
}
