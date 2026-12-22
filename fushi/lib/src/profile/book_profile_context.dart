import 'package:fushi_audio/fushi_audio.dart'
    show
        AudiobookRepository,
        AudiobookSessionRecord,
        BookTextBinding,
        StandaloneSrtTextBinding;
import 'package:fushi_core/fushi_core.dart'
    show
        BookFormat,
        EpubBookRow,
        FushiDatabase,
        MediaKind,
        ProfileMediaKind,
        VideoBookRow,
        declaredBookContentLanguage,
        declaredContentLanguage,
        declaredSrtBookContentLanguage;

/// 视频播放器和只拿到作品键的组合操作共用。远端播放缺本地行时仍走视频层。
///
/// 语言取这一集自己的，没有则继承所在作品的默认内容语言（[declaredContentLanguage]）；
/// [collectionId] 是正以哪个合集打开它（同在几个合集时用这个的）。
Future<({ProfileMediaKind mediaType, String? languageTag})>
resolveVideoProfileContext(
  FushiDatabase db,
  String bookUid, {
  int? collectionId,
}) async => (
  mediaType: ProfileMediaKind.video,
  languageTag: await declaredContentLanguage(
    db,
    MediaKind.video,
    bookUid,
    own: (await db.getVideoBookByBookUid(bookUid))?.language,
    preferredCollectionId: collectionId,
  ),
);

/// 组合操作接受视频和书籍的裸作品键。先判视频身份，避免落入无有声书记录时的 EPUB 默认值。
Future<({ProfileMediaKind mediaType, String? languageTag})>
resolveWorkProfileContext(FushiDatabase db, String bookKey) async {
  final VideoBookRow? video = await db.getVideoBookByBookUid(bookKey);
  if (video != null) return resolveVideoProfileContext(db, bookKey);
  return resolveBookProfileContext(db, bookKey);
}

/// 一本书（`book_key`）参与组合解析的媒体类型与内容语言：阅读器开书时进作品会话、书架上的
/// 「作品配置」看生效值都用这一份判据，两处对同一本书解析出同样的绑定层。
///
/// * 媒体类型：正文书行的格式是漫画（`epub_books.format`，库操作判种类的同一列），或调用方
///   [manga] 声明是漫画（在线漫画书架条目）时是漫画；否则按有声书的单一身份
///   （[AudiobookRepository.resolveReaderBook]，v183 I1）看正文绑定，不看「哪张表有行」：
///   没有有声书身份是 EPUB，独立字幕书（[StandaloneSrtTextBinding]）是字幕书，挂在正文书上的
///   （[BookTextBinding]，含只剩配对行的 EPUB 有声书）是有声书。
/// * 内容语言：`audiobooks` 表没有 language 列——读同一身份字幕书行的 language，没有时取正文
///   书的，两行都没写时继承所在作品的默认内容语言。拿不到就是 null（语言层整层跳过，绝不拿全局默认内容语言来填）。
Future<({ProfileMediaKind mediaType, String? languageTag})>
resolveBookProfileContext(
  FushiDatabase db,
  String bookKey, {
  bool manga = false,
}) async {
  final AudiobookSessionRecord? record = await AudiobookRepository(
    db,
  ).resolveReaderBook(bookKey);
  final EpubBookRow? epubRow = await db.getEpubBook(bookKey);
  final String? languageTag = switch (record?.srtBook) {
    null => await declaredBookContentLanguage(db, bookKey),
    final srt =>
      srt.language ??
          epubRow?.language ??
          await declaredSrtBookContentLanguage(db, srt.uid) ??
          await declaredBookContentLanguage(db, bookKey),
  };
  if (manga ||
      (epubRow != null &&
          BookFormat.parseOrEpub(epubRow.format) == BookFormat.manga)) {
    return (mediaType: ProfileMediaKind.manga, languageTag: languageTag);
  }
  final ProfileMediaKind mediaType = switch (record?.identity.binding) {
    null => ProfileMediaKind.epub,
    StandaloneSrtTextBinding() => ProfileMediaKind.srtbook,
    BookTextBinding() => ProfileMediaKind.audiobook,
  };
  return (mediaType: mediaType, languageTag: languageTag);
}
