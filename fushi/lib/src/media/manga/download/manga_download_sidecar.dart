import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';

/// 取一话的 OCR 侧车文本；没有就返回 null。
typedef MangaDownloadSidecarFetcher =
    Future<String?> Function(
      OnlineMangaLibraryEntry entry,
      OnlineMangaChapter chapter,
    );
