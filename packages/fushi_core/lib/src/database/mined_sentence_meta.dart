/// 制卡历史的瘦投影：`mined_sentences` 除 `glossary` 外的列。
///
/// `glossary` 是整份释义 HTML（每条平均 86 KB，1000 条约 84 MB），只有导出、导入 Fushi
/// 复习、桌面小组件画释义时才要。列表、统计、迁移一律用本类型——它没有 `glossary` 字段，
/// 要释义就得明说去读整行（`FushiDatabase.getAllMinedSentences`）。
class MinedSentenceMeta {
  const MinedSentenceMeta({
    required this.id,
    required this.expression,
    required this.reading,
    required this.sentence,
    required this.source,
    required this.dateKey,
    required this.createdAt,
    this.documentTitle,
    this.chapterLabel,
    this.bookKey,
    this.sectionIndex,
    this.normCharOffset,
    this.normCharLength,
    this.positionMs,
    this.durationMs,
    this.pageIndex,
    this.noteId,
    this.ankiCollection,
  });

  final int id;
  final String expression;
  final String reading;
  final String sentence;

  /// 出处来源（`kFavoriteSentenceSource*` 值域）。
  final String source;
  final String? documentTitle;
  final String? chapterLabel;

  /// 出处身份，按 [source] 分域（书 = bookKey、视频 = bookUid……，见 `MinedSentences`）。
  final String? bookKey;
  final int? sectionIndex;
  final int? normCharOffset;
  final int? normCharLength;
  final int? positionMs;
  final int? durationMs;
  final int? pageIndex;
  final int? noteId;
  final String? ankiCollection;
  final String dateKey;

  /// 制卡时刻（毫秒）。时间先后只看它，不看 [id]：备份合并进来的旧行拿到的是新 id。
  final int createdAt;
}
