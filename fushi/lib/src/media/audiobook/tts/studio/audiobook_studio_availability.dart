import 'package:fushi_core/fushi_core.dart' show BookFormat, isPairedSrtBookRow;

/// 「有声书工作室」入口能不能露出：唯一判据（BUG-5827）。
///
/// 书架书卡、顶替书卡的有声书卡、阅读器的听书入口与阅读器有声书面板共用这一个函数，
/// 不各写一份——以前阅读器只在**没挂**有声书时（听书入口）给工作室，挂上音频后
/// 有声书面板没有这一项，书架有声书卡的菜单也没有，工作室就够不到了；而工作室本身
/// 是为已有音频的书设计的（替换提醒、「重新生成所选」、补未配音句子、导出）。
///
/// * [format]：书的格式。工作室只认 EPUB 正文（[BookFormat.supportsAudiobookStudio]）；
///   null（书架上没有这本书的行）= 不能。
/// * [listeningEnabled]：「听书」模块开着。
/// * [bookKey]：书的 bookKey；空串（没有书行的纯字幕书）= 不能。
/// * [subtitleBookUid]：这本书的音频 / 正文来自哪一行 `srt_books`（没有就 null）。
///   配对行（I1 单一判据 [isPairedSrtBookRow]：按 `srtbook_epub_` 前缀判，含从对端
///   下载、uid 仍是对端键的配对行）正文就是用户自己的书，可以进；其它字幕书行的正文
///   是从字幕（cue）生成的——拿 TTS 给转写稿配音再把真实录音换掉没有意义，而且工作室
///   入库会给同一个 bookKey 再写一条配对行，不给。不比 `uid == srtbook_epub_<bookKey>`
///   （I1 已删掉的 uid 形状比较）。
bool audiobookStudioAvailable({
  required BookFormat? format,
  required bool listeningEnabled,
  required String bookKey,
  String? subtitleBookUid,
}) =>
    listeningEnabled &&
    (format?.supportsAudiobookStudio ?? false) &&
    bookKey.isNotEmpty &&
    (subtitleBookUid == null ||
        isPairedSrtBookRow(uid: subtitleBookUid, bookKey: bookKey));
