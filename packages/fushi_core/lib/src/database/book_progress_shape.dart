/// 一本书的「书级进度」落在哪里（设计 §3.9 L1 漫画进度单表）。
///
/// 书级进度（第几章 / 第几页、时刻）是阅读器、书架、继续阅读、互联与云同步、host 端点
/// 共用的一个概念，但它的真相源因书而异：
///
/// - 文字书 / PDF / 字幕书等：`reader_positions` 那一行。
/// - 漫画一律以 `manga_chapter_states` 为唯一真相源（v183 起 `reader_positions` 里没有
///   漫画行，写入口拒收漫画书）：
///   - **单章作品**（本地卷、互联单卷）：整本就是一章，书级进度 = 那一章的状态的无损投影
///     （页码 ↔ `sectionIndex`，页内千分比 ↔ `charOffset`）；
///   - **章节式作品**（Mihon / Kavita / 网页漫画书架条目、互联章节式条目）：进度只在各章
///     上，没有书级进度——此前 `reader_positions` 里那一行只是「上一章读到哪」的派生副本
///     （BUG-1924），同步它会把 A 章的页码落到 B 章（BUG-5352）。
///
/// 判定只看 `epub_books.format` 与 `source_metadata` 里的在线漫画描述符，**本文件是唯一
/// 判据**：v183 迁移（`l1/manga`）、库层的书级读写、引擎的 `MangaProgressStore`、host 端点、
/// app 的同步与书架都经 [BookProgressShape.of]，不各自解析描述符。
library;

import 'dart:convert';

import 'database.dart';

/// 本地卷（以及没有源内章节身份的单章作品）那唯一一章在 `manga_chapter_states` 里的
/// `chapter_key`（§10.1 第 1 条拍板）。
///
/// 不会与源内章节身份撞：Mihon 的章 key 是章 URL、Aidoku 是源给的 key、互联单卷是对端
/// bookKey、Kavita 是章 id，都不以 `fushi:` 开头。
///
/// ⚠️ 已写进用户库（v183 迁移落下的行、此后本地卷的每次阅读），**永不可改**。
const String kLocalVolumeChapterKey = 'fushi:volume';

/// 在线漫画描述符的类型标记（`OnlineMangaLibraryEntry.marker`，写进用户库，冻结）。
const String _kOnlineMangaMarker = 'hibiki-online-manga';

/// 描述符认得的版本（`OnlineMangaLibraryEntry.version` / `previousVersion`）。
const Set<int> _kOnlineMangaVersions = <int>{2, 3};

/// 只有 Mihon 的 v1 旧描述符（`OnlineMangaLibraryEntry.legacyMihonMarker`，冻结）。
const String _kLegacyMihonMarker = 'hibiki-mihon';

/// 互联运行时在描述符里的 wire 值（`OnlineMangaRuntimeKind.interconnect`，冻结）。
const String _kInterconnectRuntime = 'interconnect';

/// 描述符认得的全部运行时 wire 值（`OnlineMangaRuntimeKind`，冻结）；别的值整条描述符
/// 无效（`OnlineMangaRuntimeKind.fromWire` 返回 null）。
const Set<String> _kOnlineMangaRuntimes = <String>{
  'mihon',
  'aidoku',
  _kInterconnectRuntime,
  'web',
  'kavita',
};

/// 互联条目「对端是章节式作品」的标记（`series.raw['chaptered']`，冻结名）。
const String _kChapteredFlag = 'chaptered';

/// 一本书的书级进度形态（见库文档）。
sealed class BookProgressShape {
  const BookProgressShape();

  /// 按 `epub_books` 行的两列判定。[format] 是 `epub_books.format` 落库串。
  ///
  /// 描述符读不懂（null / 坏 JSON / 别的类型标记 / 缺必填位）的漫画按本地卷处理——与
  /// `OnlineMangaLibraryEntry.tryParse` 返回 null 时书架把它当本地书一致（两边的「有效
  /// 描述符」判据逐条对齐，守卫见 app 的 `book_progress_shape_parity_test.dart`）。
  static BookProgressShape of({
    required String format,
    required String? sourceMetadata,
  }) {
    if (format != 'manga') return const TextBookProgress();
    final _Descriptor? descriptor = _Descriptor.tryParse(sourceMetadata);
    if (descriptor == null) {
      return const MangaVolumeProgress(kLocalVolumeChapterKey);
    }
    if (descriptor.runtime == _kInterconnectRuntime &&
        !descriptor.chaptered &&
        descriptor.seriesKey.isNotEmpty) {
      // 互联单卷：唯一一章的 key 是对端 bookKey（`InterconnectMangaCatalog.chapterFor`，
      // 已进用户库的章状态 / 书签 / 章节下载目录，冻结）。
      return MangaVolumeProgress(descriptor.seriesKey);
    }
    return const MangaChapteredProgress();
  }

  /// 这本书有没有书级进度（[MangaChapteredProgress] 没有）。
  bool get hasBookLevel;
}

/// 书级进度在 `reader_positions`：文字书、PDF、字幕书等一切非漫画。
final class TextBookProgress extends BookProgressShape {
  /// 无状态。
  const TextBookProgress();

  @override
  bool get hasBookLevel => true;
}

/// 单章漫画：书级进度 = [chapterKey] 那一章的状态。
final class MangaVolumeProgress extends BookProgressShape {
  /// 见字段。
  const MangaVolumeProgress(this.chapterKey);

  /// 唯一一章在 `manga_chapter_states` 里的 key：本地卷 [kLocalVolumeChapterKey]，
  /// 互联单卷是对端 bookKey。
  final String chapterKey;

  @override
  bool get hasBookLevel => true;

  @override
  bool operator ==(Object other) =>
      other is MangaVolumeProgress && other.chapterKey == chapterKey;

  @override
  int get hashCode => chapterKey.hashCode;

  @override
  String toString() => 'MangaVolumeProgress($chapterKey)';
}

/// 章节式漫画：进度只在各章上，没有书级进度。
final class MangaChapteredProgress extends BookProgressShape {
  /// 无状态。
  const MangaChapteredProgress();

  @override
  bool get hasBookLevel => false;
}

/// 一本书的书级进度（[BookProgressShape.hasBookLevel] 的书才有）。
///
/// 文字书就是 `reader_positions` 那一行；单章漫画是那一章状态的逐位投影：`sectionIndex`
/// = `last_page`（0-based 页码），`normCharOffset` 恒 0，`charOffset` = `last_fraction`
/// （webtoon 页内千分比；翻页 0；-1 = 「重置阅读状态」写回的开头），`updatedAt` 同名。
/// 与 v182 及以前漫画写进 `reader_positions` 的值同口径，所以互联 / 云的书级 wire 一字
/// 不变。
final class BookPosition {
  /// 见字段。
  const BookPosition({
    required this.bookUid,
    required this.sectionIndex,
    required this.normCharOffset,
    required this.charOffset,
    required this.updatedAt,
  });

  /// 书稳定身份（`epub_books.uid`；非 epub 域沿用其既有稳定键）。
  final String bookUid;

  /// 文字书：章下标；漫画：0-based 页码。
  final int sectionIndex;

  /// 文字书：章内 0–10000 比例；漫画恒 0。
  final int normCharOffset;

  /// 文字书：章内精确字符偏移，-1 = 无；漫画：webtoon 页内千分比（翻页 0，-1 = 重置
  /// 写回的开头）。
  final int charOffset;

  /// 进度时刻（毫秒）。
  final int updatedAt;

  @override
  bool operator ==(Object other) =>
      other is BookPosition &&
      other.bookUid == bookUid &&
      other.sectionIndex == sectionIndex &&
      other.normCharOffset == normCharOffset &&
      other.charOffset == charOffset &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode =>
      Object.hash(bookUid, sectionIndex, normCharOffset, charOffset, updatedAt);

  @override
  String toString() =>
      'BookPosition($bookUid, $sectionIndex, $normCharOffset, $charOffset, '
      '$updatedAt)';
}

/// 描述符里判形态要用的几位。字段名与 `OnlineMangaLibraryEntry.toJson` /
/// `OnlineMangaSeries.toJson` 同一份冻结 wire。
final class _Descriptor {
  const _Descriptor({
    required this.runtime,
    required this.seriesKey,
    required this.chaptered,
  });

  final String runtime;
  final String seriesKey;
  final bool chaptered;

  static _Descriptor? tryParse(String? value) {
    if (value == null || value.isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    final Object? type = decoded['type'];
    final Object? version = decoded['version'];
    final Object? chapters = decoded['chapters'];
    if (chapters is! List<Object?>) return null;
    if (type == _kLegacyMihonMarker && version == 1) {
      // v1 只有 Mihon：章节式。作品 url 为空时整条描述符无效（`fromLegacyMihonJson`）。
      final Object? manga = decoded['manga'];
      if (manga is! Map<String, Object?>) return null;
      final String url = manga['url']?.toString() ?? '';
      if (url.isEmpty) return null;
      return _Descriptor(runtime: 'mihon', seriesKey: url, chaptered: true);
    }
    if (type != _kOnlineMangaMarker ||
        version is! num ||
        !_kOnlineMangaVersions.contains(version.toInt())) {
      return null;
    }
    final Object? runtime = decoded['runtime'];
    final Object? series = decoded['series'];
    if (runtime is! String ||
        !_kOnlineMangaRuntimes.contains(runtime) ||
        series is! Map<String, Object?>) {
      return null;
    }
    // 作品 key 为空时整条描述符无效（`OnlineMangaSeries.fromJson`），书按本地书处理。
    final String seriesKey = series['key']?.toString() ?? '';
    if (seriesKey.isEmpty) return null;
    final Object? raw = series['raw'];
    return _Descriptor(
      runtime: runtime,
      seriesKey: seriesKey,
      chaptered: raw is Map<String, Object?> && raw[_kChapteredFlag] == true,
    );
  }
}

/// 书行上的 [BookProgressShape]（判据见 [BookProgressShape.of]）。
extension EpubBookProgressShape on EpubBookRow {
  /// 这本书的书级进度形态。
  BookProgressShape get progressShape =>
      BookProgressShape.of(format: format, sourceMetadata: sourceMetadata);
}
