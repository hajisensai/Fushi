import 'audiobook_model.dart' show AudioCue;

/// EPUB 有声书配对 srt_books 行的 uid 前缀；配对行一族的 uid 都以它开头。
const String _kEpubBackedSrtBookUidPrefix = 'srtbook_epub_';

/// EPUB 有声书配对 srt_books 行的稳定派生 uid `srtbook_epub_<bookKey>`（TODO-894）。
///
/// 同 bookKey 恒定 → 写入路径（`writeEpubBackedSrtBook`）经 upsert-on-uid 幂等；
/// 独立字幕书的 uid 是 `srtbook_<timestamp_ms>`，两者不相交。
///
/// 只用来**铸**新配对行的 uid。「这行是不是配对行」不能拿 `uid ==
/// epubBackedSrtBookUid(bookKey)` 判：从互联对端下载的有声书沿用对端的 uid
/// `srtbook_epub_<对端 bookKey>`，落在本机 bookKey 下（BUG-5830），两边 key 不同时
/// 那个等式不成立。判据一律走 [srtBookIsEpubPairedHalf]。
String epubBackedSrtBookUid(String bookKey) =>
    '$_kEpubBackedSrtBookUidPrefix$bookKey';

/// [uid] 是不是配对行一族（由 [epubBackedSrtBookUid] 铸出，**任何** bookKey 的）。
///
/// 前缀是这行的出身：只有 `writeEpubBackedSrtBook` 铸这种 uid，互联下载原样沿用
/// 对端铸的那个。独立字幕书的 uid（`srtbook_<ms>`）永远不在这一族里。
bool isEpubBackedSrtBookUid(String uid) =>
    uid.startsWith(_kEpubBackedSrtBookUidPrefix);

/// 「这条 srt_books 行是一本真书（用户自己的 EPUB）的有声书半边，而不是独立字幕书」
/// 的**唯一**判据（BUG-5830）。重建正文的负向闸门、「添加书籍文件」、「转成纯字幕书」、
/// 互联清单的独立字幕书判定、孤儿配对行修复都从这里派生，不另写 uid 比较。
///
/// 配对按 bookKey，不按 uid 形态（与删除级联 `deleteAudiobookAndPairedSrtBooks`
/// 同一条规则）：
/// - [ownedByAudiobookRow]：同 bookKey 有一行带对齐字幕的 `audiobooks`
///   （`AudiobookRowPairing.ownsPairedSrtBooks`）——它拥有这个 bookKey 下的全部
///   srt 行，那本书的正文就是它对齐的那本 EPUB。
/// - 没有这样的 `audiobooks` 行时（脏行愈合后的合法状态、删有声书漏下的孤儿），
///   退回这行自己的出身：uid 在配对行一族里（[isEpubBackedSrtBookUid]，不论铸它时的
///   bookKey 是本机的还是对端的）。
///
/// bookKey 为空的行没有正文，恒为 false。
bool srtBookIsEpubPairedHalf({
  required String uid,
  required String bookKey,
  required bool ownedByAudiobookRow,
}) =>
    bookKey.isNotEmpty && (ownedByAudiobookRow || isEpubBackedSrtBookUid(uid));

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
