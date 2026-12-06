import 'package:fushi_audio/fushi_audio.dart'
    show
        AudiobookRepository,
        AudiobookSessionRecord,
        BookTextBinding,
        StandaloneSrtTextBinding;
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, ProfileMediaKind;

/// 一本书（`book_key`）参与组合解析的媒体类型与内容语言：阅读器开书时进作品会话、书架上的
/// 「作品配置」看生效值都用这一份判据，两处对同一本书解析出同样的绑定层。
///
/// * 媒体类型：[manga] 为 true（漫画阅读器 / 漫画书架）时是漫画；否则按有声书的单一身份
///   （[AudiobookRepository.resolveReaderBook]，v183 I1）看正文绑定，不看「哪张表有行」：
///   没有有声书身份是 EPUB，独立字幕书（[StandaloneSrtTextBinding]）是字幕书，挂在正文书上的
///   （[BookTextBinding]，含只剩配对行的 EPUB 有声书）是有声书。
/// * 内容语言：`audiobooks` 表没有 language 列——读同一身份字幕书行的 language，没有时取正文
///   书的。拿不到就是 null（语言层整层跳过，绝不拿全局默认内容语言来填）。
Future<({ProfileMediaKind mediaType, String? languageTag})>
resolveBookProfileContext(
  FushiDatabase db,
  String bookKey, {
  bool manga = false,
}) async {
  final AudiobookSessionRecord? record = await AudiobookRepository(
    db,
  ).resolveReaderBook(bookKey);
  final String? languageTag =
      record?.srtBook?.language ?? (await db.getEpubBook(bookKey))?.language;
  if (manga) {
    return (mediaType: ProfileMediaKind.manga, languageTag: languageTag);
  }
  final ProfileMediaKind mediaType = switch (record?.identity.binding) {
    null => ProfileMediaKind.epub,
    StandaloneSrtTextBinding() => ProfileMediaKind.srtbook,
    BookTextBinding() => ProfileMediaKind.audiobook,
  };
  return (mediaType: mediaType, languageTag: languageTag);
}
