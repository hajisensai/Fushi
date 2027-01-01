/// 字幕书正文重建时要处理的书内锚点表登记（`fushi_engine` 的
/// `media/audiobook/subtitle_body_anchor_remap.dart` 按它逐表迁移）。
///
/// 放在数据库目录：这里登记的是「哪些表存书内锚点」这一条 schema 事实，表名只在定义处
/// 写一次；迁移代码只引用枚举项，读写一律经登记的数据库方法 / 仓库，不拿表名拼 SQL。
/// 守卫 `subtitle_body_anchor_table_registry_test.dart` 拿它和真实 schema 对齐。
library;

/// 存「章 + 章内偏移」书内锚点、要随字幕书正文重建按句子迁移的表。每一项在
/// `remapBookBodyAnchors` 的 `switch` 里有自己的处理器（穷尽，漏了编译不过）。
enum SubtitleBodyAnchorTable {
  /// 阅读位置（键 = 正文 `epub_books.uid`；0..10000 章内分数 + 精确学习单位偏移）。经书级
  /// 进度仓 `ReaderProgressStore` 的 `RelocatedProgressWrite` 落库（单一写者）。
  readerPositions('reader_positions'),

  /// 书签（键 = 正文 uid；同阅读位置的两套坐标；页码是旧章的，迁移后清空）。
  bookmarks('bookmarks'),

  /// 收藏句 / 高亮（键 = 正文 bookKey；学习单位偏移 + 长度；书域来源）。锚点是跨设备内容
  /// 键的一部分，经 `FavoriteSentenceRepository.relocateAnchor` 连墓碑一起改。
  favoriteSentences('favorite_sentences'),

  /// 收藏词的原句锚点（键 = 正文 bookKey；`sourceType = book`；设备本地）。
  favoriteWords('favorite_words'),

  /// 制卡历史（键 = 正文 bookKey；书域来源；学习单位偏移 + 长度）。
  minedSentences('mined_sentences'),

  /// TTS 朗读断点（键 = 正文 bookKey；章列名是 `section`；句首是**可匹配字符**偏移，不是
  /// 学习单位）。
  ttsResumePoints('tts_resume_points');

  const SubtitleBodyAnchorTable(this.sqlName);

  /// 库里的表名。
  final String sqlName;
}

/// 有章列（`section_index` / `section`）、但**不**随字幕书正文重建迁移的表，及原因。
const Map<String, String> kSubtitleBodyAnchorTablesNotRemapped =
    <String, String>{
      'progress_only_books':
          '互联 host 上「只存进度」的书：只给不在本机书库里的书（典型是 .mokuro 漫画卷）记'
          '进度，字幕书的正文一定在书库里，不会有这里的行',
    };
