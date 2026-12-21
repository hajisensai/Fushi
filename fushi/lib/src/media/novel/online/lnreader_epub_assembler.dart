import 'dart:typed_data';

import 'package:fushi_audio/fushi_audio_core.dart'
    show
        EpubBuilder,
        EpubManifestItem,
        EpubPackage,
        EpubTocEntry,
        kEpubXhtmlMediaType;

/// EPUB 里的一张图片（封面或章节插图）。
typedef LnReaderEpubImage = ({
  String fileName,
  Uint8List bytes,
  String mediaType,
});

/// 解压树里的目录三件套：`OEBPS/content.opf`、`OEBPS/toc.ncx`、`OEBPS/nav.xhtml`
/// 的全文。
typedef LnReaderPackageDocuments = ({String opf, String ncx, String nav});

/// 一章：标题 + 规整好的 XHTML 片段（`<body>` 内部）+ 它引用的图片。
typedef LnReaderEpubChapter = ({
  String title,
  String xhtmlBody,
  List<LnReaderEpubImage> images,
});

/// 把 LNReader 抓下来的章节打成 EPUB 3。
///
/// 写包走共享的 [EpubBuilder.assemblePackage]（与 `TextToEpub` / 有声书 / ッツ
/// 重建同一个 OPF / NCX / nav 生成器）；这里只决定网文的形态：章节标题进目录、
/// 封面、章内插图跟在引入它的那一章后面进 manifest。
///
/// 下载好的书解压后会被 [retitleChapter] / [appendChapter] 就地补丁，它们按
/// [EpubBuilder] 的行模板定位，所以章节一律是 `chapter-<n>.xhtml`、目录点
/// `nav-<n>`，与历史产物逐行一致。
class LnReaderEpubAssembler {
  const LnReaderEpubAssembler._();

  static Uint8List build({
    required String title,
    required String languageTag,
    required String identifier,
    required List<LnReaderEpubChapter> chapters,
    String? author,
    String? description,
    LnReaderEpubImage? cover,
    DateTime? modified,
  }) {
    final List<EpubManifestItem> manifest = <EpubManifestItem>[];
    final List<EpubTocEntry> toc = <EpubTocEntry>[];
    final Set<String> imageNames = <String>{};

    if (cover != null) {
      final String coverName = 'images/${cover.fileName}';
      imageNames.add(coverName);
      manifest.add(
        EpubManifestItem(
          id: 'cover-image',
          href: coverName,
          mediaType: cover.mediaType,
          bytes: cover.bytes,
          properties: 'cover-image',
        ),
      );
    }

    for (int i = 0; i < chapters.length; i++) {
      final LnReaderEpubChapter chapter = chapters[i];
      final int n = i + 1;
      final String chapterTitle = _chapterTitle(n, chapter.title);
      manifest.add(
        EpubManifestItem.xhtml(
          id: _chapterId(n),
          href: _chapterHref(n),
          xhtml: chapterXhtml(
            title: chapterTitle,
            body: chapter.xhtmlBody,
            languageTag: languageTag,
          ),
        ),
      );
      toc.add(EpubTocEntry(title: chapterTitle, href: _chapterHref(n)));
      for (final LnReaderEpubImage image in chapter.images) {
        if (!imageNames.add(image.fileName)) continue;
        manifest.add(
          EpubManifestItem(
            id: 'img-${imageNames.length}',
            href: image.fileName,
            mediaType: image.mediaType,
            bytes: image.bytes,
          ),
        );
      }
    }

    return EpubBuilder.assemblePackage(
      EpubPackage(
        identifier: identifier,
        title: title,
        languageTag: languageTag,
        author: author,
        description: description,
        manifest: manifest,
        spine: <String>[
          for (int n = 1; n <= chapters.length; n++) _chapterId(n),
        ],
        toc: toc,
        modified: modified,
      ),
    );
  }

  // 目录三件套里与章节有关的行。[build] 与就地补丁（[retitleChapter] /
  // [appendChapter]）共用 [EpubBuilder] 的同一份行模板，补丁才能按行定位、不会与
  // 装配格式漂移。
  static String _chapterTitle(int n, String title) =>
      title.trim().isEmpty ? '$n' : title.trim();
  static String _chapterId(int n) => 'chapter-$n';
  static String _chapterHref(int n) => 'chapter-$n.xhtml';
  static String _manifestItem(int n) => EpubBuilder.manifestItemLine(
    id: _chapterId(n),
    href: _chapterHref(n),
    mediaType: kEpubXhtmlMediaType,
  );
  static String _spineItem(int n) => EpubBuilder.spineItemLine(_chapterId(n));
  static String _navItem(int n, String title) =>
      EpubBuilder.navItemLine(_chapterHref(n), title);
  static String _ncxLabel(int n, String title) =>
      EpubBuilder.ncxLabelLines(n, title);
  static String _ncxPoint(int n, String title) =>
      EpubBuilder.ncxPointLines(n, _chapterHref(n), title);
  static const String _navManifestItem = EpubBuilder.navManifestItemPrefix;
  static const String _spineEnd = EpubBuilder.spineEnd;
  static const String _navMapEnd = EpubBuilder.navMapEnd;
  static const String _navListEnd = EpubBuilder.navListEnd;

  /// 本装配器产出、已解压的书：把第 [number] 章（1 基）在目录（nav + NCX）里的
  /// 标题换成 [title]。网页小说书末尾的「下一章」占位取回正文后用它把占位标题
  /// 换成章名（与整本重建时写进目录的一致）。目录里没有这一章（不是本装配器的
  /// 格式）抛 [FormatException]。
  static LnReaderPackageDocuments retitleChapter(
    LnReaderPackageDocuments docs, {
    required int number,
    required String title,
  }) {
    final String chapterTitle = _chapterTitle(number, title);
    final RegExp navLine = RegExp(
      '      <li><a href="chapter-$number\\.xhtml">[^<]*</a></li>\n',
    );
    final RegExp ncxLabel = RegExp(
      '    <navPoint id="nav-$number" playOrder="$number">\n'
      '      <navLabel><text>[^<]*</text></navLabel>\n',
    );
    if (!navLine.hasMatch(docs.nav) || !ncxLabel.hasMatch(docs.ncx)) {
      throw FormatException('chapter $number is not in the table of contents');
    }
    return (
      opf: docs.opf,
      nav: docs.nav.replaceFirstMapped(
        navLine,
        (_) => _navItem(number, chapterTitle),
      ),
      ncx: docs.ncx.replaceFirstMapped(
        ncxLabel,
        (_) => _ncxLabel(number, chapterTitle),
      ),
    );
  }

  /// 本装配器产出、已解压的书：在 manifest / spine / nav / NCX 末尾追加第
  /// [number] 章（1 基，文件 `chapter-<number>.xhtml`），目录标题 [title]。
  /// 每一处已有这一章时那一处原样不动（补丁可重放：三个文件是分开落盘的，上一次
  /// 写完 nav / NCX、还没写 OPF 就被杀时，重取再走一遍不得在目录里重复加项）。
  /// 找不到插入点（不是本装配器的格式）抛 [FormatException]。
  static LnReaderPackageDocuments appendChapter(
    LnReaderPackageDocuments docs, {
    required int number,
    required String title,
  }) {
    final String chapterTitle = _chapterTitle(number, title);
    String appendOnce(
      String text, {
      required String present,
      required String anchor,
      required String line,
    }) {
      if (text.contains(present)) return text;
      final int at = text.lastIndexOf(anchor);
      if (at < 0) {
        throw FormatException('no "${anchor.trim()}" to append chapter to');
      }
      return text.replaceRange(at, at, line);
    }

    return (
      opf: appendOnce(
        appendOnce(
          docs.opf,
          present: _spineItem(number),
          anchor: _spineEnd,
          line: _spineItem(number),
        ),
        present: _manifestItem(number),
        anchor: _navManifestItem,
        line: _manifestItem(number),
      ),
      ncx: appendOnce(
        docs.ncx,
        present: '<navPoint id="nav-$number" ',
        anchor: _navMapEnd,
        line: _ncxPoint(number, chapterTitle),
      ),
      nav: appendOnce(
        docs.nav,
        present: '<li><a href="chapter-$number.xhtml">',
        anchor: _navListEnd,
        line: _navItem(number, chapterTitle),
      ),
    );
  }

  /// 单章 XHTML。插件正文自带标题（Syosetu 给 `<h1>`、Kakuyomu 给 `<h2>`）时
  /// 不再补一个，否则每章开头标题重复两遍。
  static String chapterXhtml({
    required String title,
    required String body,
    required String languageTag,
  }) {
    final String esc = EpubBuilder.escXml(title);
    final String lang = EpubBuilder.escXml(languageTag);
    final String head = body.length > 400 ? body.substring(0, 400) : body;
    final bool hasHeading = RegExp(r'<h[1-3][\s>]').hasMatch(head);
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="$lang"'
        ' lang="$lang">\n'
        '<head><meta charset="utf-8"/><title>$esc</title></head>\n'
        '<body>\n'
        '<section>\n'
        '${hasHeading ? '' : '<h2>$esc</h2>\n'}'
        '$body\n'
        '</section>\n'
        '</body>\n'
        '</html>\n';
  }
}

/// 按文件头魔数判图片类型；认不出返回 null（调用方丢弃这张图）。
String? sniffLnReaderImageMediaType(Uint8List bytes) {
  bool startsWith(List<int> magic, [int offset = 0]) {
    if (bytes.length < offset + magic.length) return false;
    for (int i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (startsWith(<int>[0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (startsWith(<int>[0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (startsWith(<int>[0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (startsWith(<int>[0x52, 0x49, 0x46, 0x46]) &&
      startsWith(<int>[0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  return null;
}
