/// 把已有的制卡历史（`mined_sentences` 表）批量导入 Fushi 复习（计划 PR3a）。
///
/// - 每条历史记录变成一条 Lapis 笔记（Expression / ExpressionReading / MainDefinition /
///   Sentence / MiscInfo），归入**当前 profile** 的默认牌组；
/// - 出处按 source 转：书 = bookKey + sectionIndex + 字符偏移；视频 / 音乐 = 媒体身份 +
///   时间区间（v132 起 position_ms / duration_ms）；漫画 = 作品 + 页；游戏 = 游戏 id；
/// - 去重：guid 由记录**内容**派生（制卡时刻 + 词形 + 读音），重复导入不会重复建卡，
///   同一份历史经同步到了别的设备、在那边再导入一次，也会落到同一条笔记上；
/// - 筛选：可选按语言、起止时间、来源过滤，并支持不写库的预览统计（[previewMinedSentencesImport]），
///   不带筛选时与全量导入行为完全一致。
library;

import 'dart:convert';
import 'dart:math' show min;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show normalizeSrsMinedImportLanguages, normalizeSrsMinedImportSources;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/models/content_language.dart'
    show phoneticScriptLanguageOf;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalLanguage, resolveStudyGoalLanguage;
import 'package:fushi_srs/fushi_srs.dart';

/// 一批导入多少条历史。
const int _kImportBatchRows = 64;

/// 制卡历史导入的筛选条件。全部为空 = 导入全部历史（既有行为不变）。
class SrsMinedHistoryFilter {
  const SrsMinedHistoryFilter({
    this.languages = const <String>[],
    this.sinceMs,
    this.untilMs,
    this.sources = const <String>[],
  });

  /// 不加任何筛选。
  static const SrsMinedHistoryFilter all = SrsMinedHistoryFilter();

  /// 目标语言标签列表（BCP-47，如 `ja`、`en`、`zh`、`zh-Hans`）；空 = 不限语言。
  final List<String> languages;

  /// 起始制卡时刻（含，Unix 毫秒时间戳）；null = 不限起点。
  final int? sinceMs;

  /// 截止制卡时刻（含，Unix 毫秒时间戳）；null = 不限终点。
  final int? untilMs;

  /// 来源白名单（`SentenceSourceKind.dbValue`）；空 = 不限来源。
  final List<String> sources;

  bool get isEmpty =>
      languages.isEmpty &&
      sinceMs == null &&
      untilMs == null &&
      sources.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    if (languages.isNotEmpty) 'languages': languages,
    if (sinceMs != null) 'sinceMs': sinceMs,
    if (untilMs != null) 'untilMs': untilMs,
    if (sources.isNotEmpty) 'sources': sources,
  };
}

/// 制卡历史导入的预览结果（只统计，不写入复习库）。
class SrsMinedHistoryImportPreview {
  const SrsMinedHistoryImportPreview({
    required this.total,
    required this.matched,
    required this.excluded,
    required this.wouldImport,
    required this.skipped,
  });

  /// 制卡历史总条数。
  final int total;

  /// 符合筛选条件的条数（`wouldImport + skipped`）。
  final int matched;

  /// 因不符合筛选条件被排除的条数（`total - matched`）。
  final int excluded;

  /// 预计新建的笔记条数。
  final int wouldImport;

  /// 匹配筛选条件但会跳过的条数（已导入过 / 词形为空 / 历史内同 guid 重复）。
  final int skipped;
}

/// 导入结果。
class SrsMinedHistoryImportResult {
  const SrsMinedHistoryImportResult({
    required this.imported,
    required this.skipped,
    this.total,
    this.matched,
    this.excluded,
  });

  /// 新建的笔记数。
  final int imported;

  /// 已导入过 / 词形为空而跳过的记录数。
  final int skipped;

  /// 制卡历史总条数。
  final int? total;

  /// 符合筛选条件的条数。
  final int? matched;

  /// 因不符合筛选条件被排除的条数。
  final int? excluded;
}

/// Anki guid 字母表（与 fushi_srs `newNoteGuid` 同一套 base91）。
const String _guidAlphabet =
    'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#\$%&()*+,-./:;<=>?@[]^_`{|}~';

/// 一条制卡历史的确定性 guid（10 位 base91，取内容 sha1 的前 10 字节映射）。
String srsMinedSentenceGuid(MinedSentenceRow row) {
  final List<int> digest = sha1
      .convert(
        utf8.encode(
          'minedSentence:${row.createdAt}:${row.expression}:${row.reading}',
        ),
      )
      .bytes;
  return String.fromCharCodes(<int>[
    for (int i = 0; i < 10; i++)
      _guidAlphabet.codeUnitAt(digest[i] % _guidAlphabet.length),
  ]);
}

/// 一条制卡历史的出处。
SrsSourceRef srsSourceRefForMinedSentence(MinedSentenceRow row) {
  final String? title = (row.documentTitle?.trim().isEmpty ?? true)
      ? null
      : row.documentTitle!.trim();
  final String? key = (row.bookKey?.isEmpty ?? true) ? null : row.bookKey;
  if (key != null) {
    switch (row.source) {
      case 'video':
      case 'music':
        final int start = row.positionMs ?? 0;
        final int? length = row.durationMs;
        return SrsSourceRef.media(
          kind: row.source == 'video'
              ? SrsSourceKind.video
              : SrsSourceKind.music,
          mediaKey: key,
          startMs: start,
          endMs: length == null ? null : start + length,
          title: title,
        );
      case 'manga':
        return SrsSourceRef.manga(
          mangaKey: key,
          chapterKey: row.chapterLabel ?? '',
          page: row.pageIndex ?? 0,
          title: title,
        );
      case 'game':
        return SrsSourceRef(SrsSourceKind.game, <String, Object?>{
          'gameId': key,
          if (title != null) 'title': title,
        });
      case 'book':
      case 'audiobook':
      case 'lyrics':
        return SrsSourceRef.book(
          bookKey: key,
          sectionIndex: row.sectionIndex ?? 0,
          charStart: row.normCharOffset ?? 0,
          charLength: row.normCharLength,
          title: title,
        );
    }
  }
  return SrsSourceRef(SrsSourceKind.manual, <String, Object?>{
    if (title != null) 'title': title,
  });
}

/// 预览把符合 [filter] 的制卡历史导入 [store] 的条数统计（不写入复习库）。
Future<SrsMinedHistoryImportPreview> previewMinedSentencesImport({
  required FushiDatabase db,
  required SrsDbStore store,
  SrsMinedHistoryFilter filter = SrsMinedHistoryFilter.all,
}) async {
  final ({int total, List<MinedSentenceRow> matched}) selected =
      await _selectMinedRows(db, filter);
  final List<MinedSentenceRow> rows = selected.matched;
  int wouldImport = 0;
  int skipped = 0;
  final Set<String> seen = <String>{};
  for (int i = 0; i < rows.length; i += _kImportBatchRows) {
    final ({List<(MinedSentenceRow, String)> wanted, int skipped}) batch =
        await _partitionImportBatch(
          rows.sublist(i, min(i + _kImportBatchRows, rows.length)),
          store,
          seen,
        );
    wouldImport += batch.wanted.length;
    skipped += batch.skipped;
  }
  return SrsMinedHistoryImportPreview(
    total: selected.total,
    matched: rows.length,
    excluded: selected.total - rows.length,
    wouldImport: wouldImport,
    skipped: skipped,
  );
}

/// 导入制卡历史（制卡时刻先后）到 [store] 的默认牌组；[filter] 为空时导入全部历史。
Future<SrsMinedHistoryImportResult> importMinedSentencesIntoSrs({
  required FushiDatabase db,
  required SrsDbStore store,
  SrsMinedHistoryFilter filter = SrsMinedHistoryFilter.all,
  String Function(String profileUid, String fieldKey) lapisFieldId =
      srsLapisFieldId,
}) => UninterruptibleTaskRegistry.instance.run(
  UninterruptibleTaskKind.deckImport,
  () => _importMinedSentencesIntoSrs(
    db: db,
    store: store,
    filter: filter,
    lapisFieldId: lapisFieldId,
  ),
);

Future<SrsMinedHistoryImportResult> _importMinedSentencesIntoSrs({
  required FushiDatabase db,
  required SrsDbStore store,
  required SrsMinedHistoryFilter filter,
  required String Function(String profileUid, String fieldKey) lapisFieldId,
}) async {
  final ({int total, List<MinedSentenceRow> matched}) selected =
      await _selectMinedRows(db, filter);
  final List<MinedSentenceRow> rows = selected.matched;
  String field(String key) => lapisFieldId(store.profileUid, key);
  int imported = 0;
  int skipped = 0;
  final Set<String> seen = <String>{};
  // 查重、取释义、建卡逐批做（释义一条约 86 KB，只取真要建卡的）：查重不能整段先做完，
  // 导入期间同步进来的笔记会被当成没有。
  for (int i = 0; i < rows.length; i += _kImportBatchRows) {
    final ({List<(MinedSentenceRow, String)> wanted, int skipped}) batch =
        await _partitionImportBatch(
          rows.sublist(i, min(i + _kImportBatchRows, rows.length)),
          store,
          seen,
        );
    skipped += batch.skipped;
    final List<(MinedSentenceRow, String)> wanted = batch.wanted;
    if (wanted.isEmpty) continue;
    final Set<int> ids = <int>{
      for (final (MinedSentenceRow row, _) in wanted) row.id,
    };
    final (Set<int> present, Map<int, String> glossaries) = await db
        .transaction(
          () async => (
            await db.existingMinedSentenceIds(ids),
            await db.minedGlossariesOf(ids),
          ),
        );
    for (final (MinedSentenceRow row, String guid) in wanted) {
      // 导入期间被删掉（或超额修剪掉）的历史：释义已经没了，不建一张空释义的卡。
      if (!present.contains(row.id)) {
        skipped++;
        continue;
      }
      await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        guid: guid,
        createdAt: row.createdAt,
        fieldsById: <String, String>{
          field('Expression'): row.expression,
          field('ExpressionReading'): row.reading,
          field('MainDefinition'): glossaries[row.id] ?? '',
          field('Sentence'): row.sentence,
          field('MiscInfo'): row.documentTitle ?? '',
        },
        source: srsSourceRefForMinedSentence(row),
      );
      imported++;
    }
  }
  return SrsMinedHistoryImportResult(
    imported: imported,
    skipped: skipped,
    total: selected.total,
    matched: rows.length,
    excluded: selected.total - rows.length,
  );
}

Future<({List<(MinedSentenceRow, String)> wanted, int skipped})>
_partitionImportBatch(
  List<MinedSentenceRow> batch,
  SrsDbStore store,
  Set<String> seen,
) async {
  final List<(MinedSentenceRow, String)> wanted =
      <(MinedSentenceRow, String)>[];
  int skipped = 0;
  for (final MinedSentenceRow row in batch) {
    if (row.expression.trim().isEmpty) {
      skipped++;
      continue;
    }
    final String guid = srsMinedSentenceGuid(row);
    // 同时刻、同词形的重复历史派生出同一个 guid，只建一条。
    if (!seen.add(guid) || await store.noteIdByGuid(guid) != null) {
      skipped++;
      continue;
    }
    wanted.add((row, guid));
  }
  return (wanted: wanted, skipped: skipped);
}

class _CompiledMinedFilter {
  const _CompiledMinedFilter({
    required this.languages,
    required this.sinceMs,
    required this.untilMs,
    required this.sources,
  });

  final List<StudyGoalLanguage> languages;
  final int? sinceMs;
  final int? untilMs;
  final Set<String> sources;

  bool get isEmpty =>
      languages.isEmpty &&
      sinceMs == null &&
      untilMs == null &&
      sources.isEmpty;
}

_CompiledMinedFilter _compileFilter(SrsMinedHistoryFilter filter) {
  final int? sinceMs = filter.sinceMs;
  final int? untilMs = filter.untilMs;
  if (sinceMs != null && sinceMs < 0) {
    throw ArgumentError.value(sinceMs, 'sinceMs', 'must be >= 0');
  }
  if (untilMs != null && untilMs < 0) {
    throw ArgumentError.value(untilMs, 'untilMs', 'must be >= 0');
  }
  if (sinceMs != null && untilMs != null && sinceMs > untilMs) {
    throw ArgumentError('sinceMs ($sinceMs) must be <= untilMs ($untilMs)');
  }
  final List<String> normalizedLanguages;
  final List<String> normalizedSources;
  try {
    normalizedLanguages = normalizeSrsMinedImportLanguages(
      filter.languages,
      name: 'languages',
    );
    normalizedSources = normalizeSrsMinedImportSources(
      filter.sources,
      name: 'sources',
    );
  } on FormatException catch (e) {
    throw ArgumentError(e.message);
  }
  return _CompiledMinedFilter(
    languages: <StudyGoalLanguage>[
      for (final String tag in normalizedLanguages)
        resolveStudyGoalLanguage(tag)!,
    ],
    sinceMs: sinceMs,
    untilMs: untilMs,
    sources: normalizedSources.toSet(),
  );
}

/// 按时间升序读出制卡历史并按 [filter] 筛选；不带任何筛选时零额外查表。
Future<({int total, List<MinedSentenceRow> matched})> _selectMinedRows(
  FushiDatabase db,
  SrsMinedHistoryFilter filter,
) async {
  final _CompiledMinedFilter compiled = _compileFilter(filter);
  final List<MinedSentenceRow> all =
      await (db.select(db.minedSentences)
            ..orderBy(<OrderClauseGenerator<$MinedSentencesTable>>[
              ($MinedSentencesTable t) => OrderingTerm.asc(t.createdAt),
            ]))
          .get();
  if (compiled.isEmpty) {
    return (total: all.length, matched: all);
  }
  final _MinedMediaLanguages? mediaLanguages = compiled.languages.isEmpty
      ? null
      : await _loadMinedMediaLanguages(db);
  final List<MinedSentenceRow> matched = <MinedSentenceRow>[
    for (final MinedSentenceRow row in all)
      if (_rowMatchesFilter(row, compiled, mediaLanguages)) row,
  ];
  return (total: all.length, matched: matched);
}

bool _rowMatchesFilter(
  MinedSentenceRow row,
  _CompiledMinedFilter filter,
  _MinedMediaLanguages? mediaLanguages,
) {
  if (filter.sinceMs != null && row.createdAt < filter.sinceMs!) return false;
  if (filter.untilMs != null && row.createdAt > filter.untilMs!) return false;
  if (filter.sources.isNotEmpty && !filter.sources.contains(row.source)) {
    return false;
  }
  if (filter.languages.isNotEmpty) {
    final StudyGoalLanguage? rowLang = _resolveMinedSentenceLanguage(
      row,
      mediaLanguages!,
    );
    if (rowLang == null) return false;
    if (!filter.languages.any(
      (StudyGoalLanguage target) => target.includes(rowLang),
    )) {
      return false;
    }
  }
  return true;
}

/// 按媒体域分开存的「出处键 → 声明语言」（单集优先，其次合集默认语言），避免不同域键碰撞。
class _MinedMediaLanguages {
  const _MinedMediaLanguages({
    required this.epub,
    required this.srtByUid,
    required this.srtByBookKey,
    required this.video,
    required this.game,
  });

  final Map<String, String> epub;
  final Map<String, String> srtByUid;
  final Map<String, String> srtByBookKey;
  final Map<String, String> video;
  final Map<String, String> game;
}

Future<_MinedMediaLanguages> _loadMinedMediaLanguages(FushiDatabase db) async {
  final Map<String, String> epub = <String, String>{};
  final Map<String, String> srtByUid = <String, String>{};
  final Map<String, String> srtByBookKey = <String, String>{};
  final Map<String, String> video = <String, String>{};
  final Map<String, String> game = <String, String>{};

  void putValid(Map<String, String> target, String? key, String? lang) {
    if (key == null || key.isEmpty) return;
    if (resolveStudyGoalLanguage(lang) == null) return;
    target.putIfAbsent(key, () => lang!.trim());
  }

  final List<TypedResult> epubRows =
      await (db.selectOnly(db.epubBooks)
            ..addColumns(<Expression<Object>>[
              db.epubBooks.bookKey,
              db.epubBooks.language,
            ])
            ..where(db.epubBooks.language.isNotNull()))
          .get();
  for (final TypedResult r in epubRows) {
    putValid(epub, r.read(db.epubBooks.bookKey), r.read(db.epubBooks.language));
  }
  final WorkContentLanguages epubWorks = await WorkContentLanguages.load(
    db,
    MediaKind.epub,
  );
  for (final String key in epubWorks.entryKeys) {
    putValid(epub, key, epubWorks.inheritedFor(key));
  }

  final List<TypedResult> srtRows =
      await (db.selectOnly(db.srtBooks)
            ..addColumns(<Expression<Object>>[
              db.srtBooks.uid,
              db.srtBooks.bookKey,
              db.srtBooks.language,
            ])
            ..orderBy(<OrderingTerm>[OrderingTerm.asc(db.srtBooks.id)]))
          .get();
  final WorkContentLanguages srtWorks = await WorkContentLanguages.load(
    db,
    MediaKind.srt,
  );
  for (final TypedResult r in srtRows) {
    final String? uid = r.read(db.srtBooks.uid);
    final String? bookKey = r.read(db.srtBooks.bookKey);
    final String? own = r.read(db.srtBooks.language);
    final String? effective = resolveStudyGoalLanguage(own) != null
        ? own
        : (uid == null ? null : srtWorks.inheritedFor(uid));
    putValid(srtByUid, uid, effective);
    putValid(srtByBookKey, bookKey, effective);
  }
  for (final String key in srtWorks.entryKeys) {
    putValid(srtByUid, key, srtWorks.inheritedFor(key));
  }

  final List<TypedResult> videoRows =
      await (db.selectOnly(db.videoBooks)
            ..addColumns(<Expression<Object>>[
              db.videoBooks.bookUid,
              db.videoBooks.language,
            ])
            ..where(db.videoBooks.language.isNotNull()))
          .get();
  for (final TypedResult r in videoRows) {
    putValid(
      video,
      r.read(db.videoBooks.bookUid),
      r.read(db.videoBooks.language),
    );
  }
  final WorkContentLanguages videoWorks = await WorkContentLanguages.load(
    db,
    MediaKind.video,
  );
  for (final String key in videoWorks.entryKeys) {
    putValid(video, key, videoWorks.inheritedFor(key));
  }

  final List<TypedResult> gameRows =
      await (db.selectOnly(db.galgames)
            ..addColumns(<Expression<Object>>[
              db.galgames.id,
              db.galgames.language,
            ])
            ..where(db.galgames.language.isNotNull()))
          .get();
  for (final TypedResult r in gameRows) {
    putValid(game, r.read(db.galgames.id), r.read(db.galgames.language));
  }
  final WorkContentLanguages gameWorks = await WorkContentLanguages.load(
    db,
    MediaKind.game,
  );
  for (final String key in gameWorks.entryKeys) {
    putValid(game, key, gameWorks.inheritedFor(key));
  }

  return _MinedMediaLanguages(
    epub: epub,
    srtByUid: srtByUid,
    srtByBookKey: srtByBookKey,
    video: video,
    game: game,
  );
}

/// 判定一条制卡历史的语言：
/// 1. 出处媒体显式声明 / 所在合集继承的内容语言（最高优先级真值）；
/// 2. 无媒体语言时（独立查词 / 音乐 / 网页 / 未标注媒体），仅按唯一表音文字
///    （假名 → `ja`、谚文 → `ko`，[phoneticScriptLanguageOf]）判断；
/// 3. 仍无法确定返回 null（绝不用全局默认语言硬凑，避免跨语言误导入）。
StudyGoalLanguage? _resolveMinedSentenceLanguage(
  MinedSentenceRow row,
  _MinedMediaLanguages media,
) {
  final String? key = (row.bookKey?.isEmpty ?? true) ? null : row.bookKey;
  if (key != null) {
    final String? declared = switch (row.source) {
      'book' || 'manga' || 'audiobook' || 'lyrics' =>
        media.epub[key] ?? media.srtByUid[key] ?? media.srtByBookKey[key],
      'video' => media.video[key],
      'game' => media.game[key],
      _ => null,
    };
    final StudyGoalLanguage? fromMedia = resolveStudyGoalLanguage(declared);
    if (fromMedia != null) return fromMedia;
  }
  for (final String text in <String>[
    row.expression,
    row.reading,
    row.sentence,
  ]) {
    final String? scriptLang = phoneticScriptLanguageOf(text);
    if (scriptLang != null) return resolveStudyGoalLanguage(scriptLang);
  }
  return null;
}
