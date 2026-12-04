import 'audiobook_model.dart' show AudioCue;

/// EPUB 有声书配对 srt_books 行的稳定派生 uid `srtbook_epub_<bookKey>`（TODO-894）。
///
/// 同 bookKey 恒定 → 写入路径（`writeEpubBackedSrtBook`）经 upsert-on-uid 幂等；
/// 独立字幕书的 uid 是 `srtbook_<timestamp_ms>`，两者不相交。「这行是不是本机写下的
/// EPUB 配对行」的判据（重建正文的负向闸门、添加书籍文件、转纯字幕书、孤儿配对行
/// 修复）都从这里派生，不另抄前缀。
String epubBackedSrtBookUid(String bookKey) => 'srtbook_epub_$bookKey';

/// 独立 SRT 有声书元数据。
///
/// 不依赖 EPUB，由 SRT 字幕文件 + 音频目录共同构成一本"书"。
/// 对应的 [AudioCue] 存放在同一数据库，[AudioCue.bookUid] = [uid]，
/// [AudioCue.chapterHref] = `srt://default`（单章节策略）。
class SrtBook {
  int? id;

  /// 书的唯一标识，格式 `srtbook_<timestamp_ms>`。
  late String uid;

  /// 书名（用户可编辑，默认取自 SRT 文件名）。
  late String title;

  /// 作者（可选）。
  String? author;

  /// 音频文件目录（本地绝对路径）。folder 模式下非 null，files 模式下为 null。
  String? audioRoot;

  /// 手动选择的音频文件路径列表。files 模式下非 null，folder 模式下为 null。
  List<String>? audioPaths;

  /// SRT 文件路径（本地绝对路径）。
  late String srtPath;

  /// 封面图片路径（可选，本地绝对路径）。
  String? coverPath;

  /// 导入时间戳（milliseconds since epoch），用于书架排序。
  late int importedAt;

  /// 关联的 EpubBooks.bookKey（空串表示 standalone SRT，不依赖 EPUB）。
  String bookKey = '';

  /// 内容语言（BCP-47）。SRT 文件本身不声明语言，只能由用户在卡菜单里指定；
  /// null = 未指定 → 跟全局默认内容语言。standalone 书开场时读它决定正文字体链
  /// （配对书的正文由 EpubBooks 行承载，语言记在那边）。
  String? language;
}
