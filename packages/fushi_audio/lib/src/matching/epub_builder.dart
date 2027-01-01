import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart'
    show epubLanguageAttributes, epubOpfLanguage, htmlLanguageTag;

/// One file in an EPUB package's manifest (relative to `OEBPS/`).
///
/// Spine documents are manifest items too (media type
/// `application/xhtml+xml`); the spine lists them by [id]. The manifest is
/// written in list order, so callers that interleave a chapter with the images
/// it introduces keep that order in the OPF.
class EpubManifestItem {
  const EpubManifestItem({
    required this.id,
    required this.href,
    required this.mediaType,
    required this.bytes,
    this.properties,
    this.compress = false,
  });

  /// An XHTML spine document (deflated: text compresses well).
  factory EpubManifestItem.xhtml({
    required String id,
    required String href,
    required String xhtml,
  }) => EpubManifestItem(
    id: id,
    href: href,
    mediaType: kEpubXhtmlMediaType,
    bytes: Uint8List.fromList(utf8.encode(xhtml)),
    compress: true,
  );

  final String id;

  /// Path relative to `OEBPS/`, unescaped (it is XML-escaped when written).
  final String href;
  final String mediaType;
  final Uint8List bytes;

  /// OPF `properties` (`cover-image`, `svg`, …).
  final String? properties;

  /// Deflate this entry. Images are already compressed; deflating them again
  /// only costs CPU, so they are stored.
  final bool compress;

  bool get isCoverImage =>
      properties?.split(' ').contains('cover-image') ?? false;
}

/// One table-of-contents entry (nav + NCX), in reading order.
class EpubTocEntry {
  const EpubTocEntry({
    required this.title,
    required this.href,
    this.children = const <EpubTocEntry>[],
  });

  final String title;

  /// Target relative to `OEBPS/` (may carry a `#fragment`), unescaped.
  final String href;

  /// Nested entries (the chapters of a volume), in reading order.
  final List<EpubTocEntry> children;
}

/// Everything [EpubBuilder.assemblePackage] needs to write an EPUB 3.
class EpubPackage {
  const EpubPackage({
    required this.identifier,
    required this.title,
    required this.languageTag,
    required this.manifest,
    required this.spine,
    required this.toc,
    this.author,
    this.description,
    this.pageProgressionDirection,
    this.modified,
    this.metadata = const <String, String>{},
  });

  /// `dc:identifier` and the NCX `dtb:uid`.
  final String identifier;
  final String title;

  /// The book's content language (BCP 47). null, `und` or anything that is not
  /// a language tag = unknown: `dc:language` is `und` and no document carries a
  /// `lang`, so the reader falls back to the default content language.
  /// Spine documents must carry the same value ([EpubBuilder.languageAttributes]).
  final String? languageTag;
  final List<EpubManifestItem> manifest;

  /// Manifest ids in reading order.
  final List<String> spine;

  /// Empty = one entry pointing at the first spine document, titled [title]
  /// (EPUB 3 requires the nav `<ol>` to have at least one item).
  final List<EpubTocEntry> toc;
  final String? author;
  final String? description;

  /// `rtl` for right-to-left (vertical Japanese) books; null = unspecified.
  final String? pageProgressionDirection;

  /// `dcterms:modified`; null = now. Tests pass a fixed value.
  final DateTime? modified;

  /// Extra `<meta name="…" content="…"/>` entries (other readers ignore names
  /// they do not know).
  final Map<String, String> metadata;
}

const String kEpubXhtmlMediaType = 'application/xhtml+xml';

/// Shared EPUB 3 assembly infrastructure.
///
/// Single source of truth for writing an EPUB container: the ZIP packer
/// ([EpubZip]), the OCF / OPF / NCX / nav documents and XML escaping. Every
/// generator of books goes through [assemblePackage] (directly, or via
/// [assemble] for plain numbered chapters):
///
/// - [CuesToEpub] (cue spans) and the app-side `TextToEpub` (plain text /
///   HTML / Markdown) through [assemble];
/// - `LnReaderEpubAssembler` (online / web novels: titled TOC, cover, images);
/// - `rebuildTtuBookAsEpub` (books restored from a ッツ export).
///
/// **The per-item line templates are a persisted format.** Downloaded web
/// novels are patched in place after extraction (`LnReaderEpubAssembler.
/// retitleChapter` / `appendChapter` locate lines with these exact templates),
/// so [manifestItemLine], [spineItemLine], [navItemLine], [ncxPointLines] and
/// the anchor constants must not change shape: books already on disk would stop
/// accepting new chapters.
class EpubBuilder {
  const EpubBuilder._();

  /// Packs [chapterXhtmls] (`chapter-N.xhtml`) plus all container metadata
  /// into EPUB bytes.
  ///
  /// [uidPrefix] is embedded verbatim before the timestamp in the
  /// `dc:identifier` (e.g. `'fushi-'`, `'fushi-text-'`; books generated before
  /// the Hibiki → Fushi rename carry `'hibiki-'` / `'hibiki-text-'`). Nothing
  /// matches on the prefix (the importer only reads ISBNs out of
  /// `dc:identifier`), it just marks where the generated book came from.
  ///
  /// [chapterTitles] (index-aligned with [chapterXhtmls]) label the table of
  /// contents; null = "Chapter N".
  ///
  /// [language] is the book's content language (BCP 47) and is required: it
  /// becomes the OPF `dc:language` (which the importer stores as the book's
  /// language, the reader's font chain / lookup language / `lang` all follow
  /// it). null = genuinely unknown → `dc:language` is `und` and the documents
  /// carry no `lang`, so the reader falls back to the default content language.
  /// Callers resolve it with `resolveGeneratedBookLanguage`; the chapter
  /// XHTMLs must carry the same value ([languageAttributes]).
  static Uint8List assemble({
    required String title,
    required List<String> chapterXhtmls,
    required String uidPrefix,
    required String? language,
    String? author,
    List<String>? chapterTitles,
    Map<String, String> metadata = const <String, String>{},
  }) {
    final int count = chapterXhtmls.length;
    return assemblePackage(
      EpubPackage(
        identifier: '$uidPrefix${DateTime.now().millisecondsSinceEpoch}',
        title: title,
        languageTag: language,
        author: author,
        metadata: metadata,
        manifest: <EpubManifestItem>[
          for (int i = 1; i <= count; i++)
            EpubManifestItem.xhtml(
              id: 'chapter-$i',
              href: 'chapter-$i.xhtml',
              xhtml: chapterXhtmls[i - 1],
            ),
        ],
        spine: <String>[for (int i = 1; i <= count; i++) 'chapter-$i'],
        toc: <EpubTocEntry>[
          for (int i = 1; i <= count; i++)
            EpubTocEntry(
              title: _chapterTitle(chapterTitles, i),
              href: 'chapter-$i.xhtml',
            ),
        ],
      ),
    );
  }

  /// Root-element language attributes for a generated XHTML document
  /// (` xml:lang="…" lang="…"`, leading space); empty when [language] is
  /// unknown. One spelling for every generator.
  static String languageAttributes(String? language) =>
      epubLanguageAttributes(language);

  /// Writes [package] as EPUB 3 bytes: `mimetype` (stored, first), the OCF
  /// container, every manifest item under `OEBPS/`, then `content.opf`,
  /// `toc.ncx` and `nav.xhtml`.
  static Uint8List assemblePackage(EpubPackage package) {
    final Set<String> ids = <String>{'nav', 'ncx'};
    for (final EpubManifestItem item in package.manifest) {
      if (!ids.add(item.id)) {
        throw FormatException('Duplicate EPUB manifest item id: ${item.id}');
      }
    }
    final Set<String> manifestIds = <String>{
      for (final EpubManifestItem item in package.manifest) item.id,
    };
    for (final String idref in package.spine) {
      if (!manifestIds.contains(idref)) {
        throw FormatException('EPUB spine item missing from manifest: $idref');
      }
    }
    if (package.spine.isEmpty) {
      throw const FormatException('EPUB spine must not be empty');
    }

    final List<EpubTocEntry> toc = package.toc.isNotEmpty
        ? package.toc
        : <EpubTocEntry>[
            EpubTocEntry(
              title: package.title,
              href: package.manifest
                  .firstWhere(
                    (EpubManifestItem i) => i.id == package.spine.first,
                  )
                  .href,
            ),
          ];

    final EpubZip zip = EpubZip();
    // mimetype MUST be the first entry and stored (no compression) per EPUB spec.
    zip.addStored('mimetype', utf8.encode('application/epub+zip'));
    zip.addDeflated('META-INF/container.xml', utf8.encode(containerXml()));
    for (final EpubManifestItem item in package.manifest) {
      final String name = 'OEBPS/${item.href}';
      if (item.compress) {
        zip.addDeflated(name, item.bytes);
      } else {
        zip.addStored(name, item.bytes);
      }
    }
    zip.addDeflated('OEBPS/content.opf', utf8.encode(contentOpf(package)));
    zip.addDeflated(
      'OEBPS/toc.ncx',
      utf8.encode(
        tocNcx(identifier: package.identifier, title: package.title, toc: toc),
      ),
    );
    zip.addDeflated(
      'OEBPS/nav.xhtml',
      utf8.encode(
        navXhtml(
          title: package.title,
          languageTag: package.languageTag,
          toc: toc,
        ),
      ),
    );
    return zip.build();
  }

  // ── XML / XHTML generators ────────────────────────────────────────────────

  static String containerXml() =>
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<container version="1.0"'
      ' xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
      '  <rootfiles>\n'
      '    <rootfile full-path="OEBPS/content.opf"'
      ' media-type="application/oebps-package+xml"/>\n'
      '  </rootfiles>\n'
      '</container>\n';

  static String contentOpf(EpubPackage package) {
    final String? lang = htmlLanguageTag(package.languageTag);
    final String packageLang = lang == null ? '' : ' xml:lang="$lang"';
    final String modified = (package.modified ?? DateTime.now())
        .toUtc()
        .toIso8601String()
        .replaceFirst(RegExp(r'\.\d+Z$'), 'Z');
    final String? author = package.author?.trim();
    final String? description = package.description?.trim();
    final String authorTag = author != null && author.isNotEmpty
        ? '    <dc:creator>${escXml(author)}</dc:creator>\n'
        : '';
    final String descriptionTag = description != null && description.isNotEmpty
        ? '    <dc:description>${escXml(description)}</dc:description>\n'
        : '';
    final EpubManifestItem? cover = package.manifest
        .where((EpubManifestItem i) => i.isCoverImage)
        .firstOrNull;
    // EPUB 2 readers find the cover through this meta; EPUB 3 through the
    // manifest property.
    final String coverMeta = cover != null
        ? '    <meta name="cover" content="${escXml(cover.id)}"/>\n'
        : '';
    final String extraMeta = <String>[
      for (final MapEntry<String, String> e in package.metadata.entries)
        '    <meta name="${escXml(e.key)}" content="${escXml(e.value)}"/>\n',
    ].join();
    final String direction = package.pageProgressionDirection != null
        ? ' page-progression-direction='
              '"${escXml(package.pageProgressionDirection!)}"'
        : '';
    final StringBuffer manifest = StringBuffer();
    for (final EpubManifestItem item in package.manifest) {
      manifest.write(
        manifestItemLine(
          id: item.id,
          href: item.href,
          mediaType: item.mediaType,
          properties: item.properties,
        ),
      );
    }
    final StringBuffer spine = StringBuffer();
    for (final String idref in package.spine) {
      spine.write(spineItemLine(idref));
    }
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0"'
        ' unique-identifier="uid"$packageLang>\n'
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '    <dc:identifier id="uid">${escXml(package.identifier)}'
        '</dc:identifier>\n'
        '    <dc:title>${escXml(package.title)}</dc:title>\n'
        '$authorTag$descriptionTag'
        '    <dc:language>${epubOpfLanguage(package.languageTag)}</dc:language>\n'
        '    <meta property="dcterms:modified">$modified</meta>\n'
        '$coverMeta$extraMeta'
        '  </metadata>\n'
        '  <manifest>\n'
        '$manifest'
        '$navManifestItemPrefix'
        ' media-type="application/xhtml+xml" properties="nav"/>\n'
        '    <item id="ncx" href="toc.ncx"'
        ' media-type="application/x-dtbncx+xml"/>\n'
        '  </manifest>\n'
        '  <spine toc="ncx"$direction>\n'
        '$spine'
        '$spineEnd'
        '</package>\n';
  }

  static String tocNcx({
    required String identifier,
    required String title,
    required List<EpubTocEntry> toc,
  }) {
    final StringBuffer points = StringBuffer();
    int playOrder = 0;
    int depth = 1;
    void writePoints(List<EpubTocEntry> entries, int level) {
      if (level > depth) depth = level;
      for (final EpubTocEntry entry in entries) {
        final String point = ncxPointLines(
          ++playOrder,
          entry.href,
          entry.title,
        );
        if (entry.children.isEmpty) {
          points.write(point);
          continue;
        }
        points.write(point.substring(0, point.length - _ncxPointEnd.length));
        writePoints(entry.children, level + 1);
        points.write(_ncxPointEnd);
      }
    }

    writePoints(toc, 1);
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n'
        '  <head>\n'
        '    <meta name="dtb:uid" content="${escXml(identifier)}"/>\n'
        '    <meta name="dtb:depth" content="$depth"/>\n'
        '  </head>\n'
        '  <docTitle><text>${escXml(title)}</text></docTitle>\n'
        '  <navMap>\n'
        '$points'
        '$navMapEnd'
        '</ncx>\n';
  }

  static String navXhtml({
    required String title,
    required String? languageTag,
    required List<EpubTocEntry> toc,
  }) {
    final StringBuffer items = StringBuffer();
    void writeItems(List<EpubTocEntry> entries) {
      for (final EpubTocEntry entry in entries) {
        final String item = navItemLine(entry.href, entry.title);
        if (entry.children.isEmpty) {
          items.write(item);
          continue;
        }
        items.write(item.substring(0, item.length - _navItemEnd.length));
        items.write('\n        <ol>\n');
        writeItems(entry.children);
        items.write('        </ol>\n      $_navItemEnd');
      }
    }

    writeItems(toc);
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml"'
        ' xmlns:epub="http://www.idpf.org/2007/ops"'
        '${languageAttributes(languageTag)}>\n'
        '<head><meta charset="utf-8"/><title>${escXml(title)}</title></head>\n'
        '<body>\n'
        '  <nav epub:type="toc" id="toc">\n'
        '    <ol>\n'
        '$items'
        '$navListEnd'
        '  </nav>\n'
        '</body>\n'
        '</html>\n';
  }

  // ── Line templates (persisted format, see the class doc) ─────────────────

  static String manifestItemLine({
    required String id,
    required String href,
    required String mediaType,
    String? properties,
  }) =>
      '    <item id="${escXml(id)}" href="${escXml(href)}"'
      ' media-type="${escXml(mediaType)}"'
      '${properties != null ? ' properties="${escXml(properties)}"' : ''}/>\n';

  static String spineItemLine(String idref) =>
      '    <itemref idref="${escXml(idref)}"/>\n';

  static String navItemLine(String href, String title) =>
      '      <li><a href="${escXml(href)}">${escXml(title)}</a>$_navItemEnd';

  static const String _navItemEnd = '</li>\n';

  /// Opening of the [playOrder]-th NCX point up to its label (the part a
  /// retitle replaces).
  static String ncxLabelLines(int playOrder, String title) =>
      '    <navPoint id="nav-$playOrder" playOrder="$playOrder">\n'
      '      <navLabel><text>${escXml(title)}</text></navLabel>\n';

  static String ncxPointLines(int playOrder, String href, String title) =>
      '${ncxLabelLines(playOrder, title)}'
      '      <content src="${escXml(href)}"/>\n'
      '$_ncxPointEnd';

  static const String _ncxPointEnd = '    </navPoint>\n';

  /// The nav item opens with this; new manifest items are inserted before it.
  static const String navManifestItemPrefix =
      '    <item id="nav" href="nav.xhtml"';
  static const String spineEnd = '  </spine>\n';
  static const String navMapEnd = '  </navMap>\n';
  static const String navListEnd = '    </ol>\n';

  /// Title of the 1-based chapter [number]: [titles] entry, else "Chapter N".
  static String _chapterTitle(List<String>? titles, int number) =>
      titles != null && number - 1 < titles.length
      ? titles[number - 1]
      : 'Chapter $number';

  // ── XML escaping ──────────────────────────────────────────────────────────

  static String escXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

// ── Self-contained ZIP builder ───────────────────────────────────────────────
//
// Implements just enough of the ZIP spec (PKZIP 2.0, APPNOTE.TXT) for EPUB:
//   • STORE  (method 0) for mimetype (required by EPUB spec)
//   • DEFLATE (method 8) for all other files
//
// Uses dart:io ZLibCodec with raw=true for raw DEFLATE output.

class EpubZip {
  final List<_ZipEntry> _entries = [];

  void addStored(String name, List<int> data) => _entries.add(
    _ZipEntry(name: name, data: Uint8List.fromList(data), store: true),
  );

  void addDeflated(String name, List<int> data) => _entries.add(
    _ZipEntry(name: name, data: Uint8List.fromList(data), store: false),
  );

  Uint8List build() {
    final buf = BytesBuilder(copy: false);
    final List<_LocalRecord> locals = [];

    for (final entry in _entries) {
      final int localOffset = buf.length;

      final Uint8List nameBytes = Uint8List.fromList(utf8.encode(entry.name));
      final int crc = ffcCrc32(entry.data);

      Uint8List compressed;
      int method;
      if (entry.store) {
        compressed = entry.data;
        method = 0; // STORE
      } else {
        // raw DEFLATE (wbits = -15)
        compressed = Uint8List.fromList(
          ZLibCodec(raw: true).encode(entry.data),
        );
        method = 8; // DEFLATE
      }

      // Local file header (signature 0x04034b50)
      buf.add(_le32(0x04034b50));
      buf.add(_le16(20)); // version needed: 2.0
      buf.add(_le16(0)); // general purpose bit flag
      buf.add(_le16(method));
      buf.add(_le16(0)); // last mod time
      buf.add(_le16(0)); // last mod date
      buf.add(_le32(crc));
      buf.add(_le32(compressed.length));
      buf.add(_le32(entry.data.length));
      buf.add(_le16(nameBytes.length));
      buf.add(_le16(0)); // extra field length
      buf.add(nameBytes);
      buf.add(compressed);

      locals.add(
        _LocalRecord(
          nameBytes: nameBytes,
          method: method,
          crc: crc,
          compressedSize: compressed.length,
          uncompressedSize: entry.data.length,
          localOffset: localOffset,
        ),
      );
    }

    // Central directory
    final int cdOffset = buf.length;
    for (final rec in locals) {
      buf.add(_le32(0x02014b50)); // central directory signature
      buf.add(_le16(20)); // version made by
      buf.add(_le16(20)); // version needed
      buf.add(_le16(0)); // general purpose bit flag
      buf.add(_le16(rec.method));
      buf.add(_le16(0)); // last mod time
      buf.add(_le16(0)); // last mod date
      buf.add(_le32(rec.crc));
      buf.add(_le32(rec.compressedSize));
      buf.add(_le32(rec.uncompressedSize));
      buf.add(_le16(rec.nameBytes.length));
      buf.add(_le16(0)); // extra field length
      buf.add(_le16(0)); // file comment length
      buf.add(_le16(0)); // disk number start
      buf.add(_le16(0)); // internal file attributes
      buf.add(_le32(0)); // external file attributes
      buf.add(_le32(rec.localOffset));
      buf.add(rec.nameBytes);
    }
    final int cdSize = buf.length - cdOffset;

    // End of central directory record
    buf.add(_le32(0x06054b50)); // signature
    buf.add(_le16(0)); // disk number
    buf.add(_le16(0)); // disk with start of central directory
    buf.add(_le16(locals.length)); // entries on this disk
    buf.add(_le16(locals.length)); // total entries
    buf.add(_le32(cdSize));
    buf.add(_le32(cdOffset));
    buf.add(_le16(0)); // comment length

    return buf.toBytes();
  }

  // ── Little-endian helpers ─────────────────────────────────────────────────

  static Uint8List _le16(int v) =>
      Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

  static Uint8List _le32(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
}

class _ZipEntry {
  _ZipEntry({required this.name, required this.data, required this.store});
  final String name;
  final Uint8List data;
  final bool store;
}

class _LocalRecord {
  _LocalRecord({
    required this.nameBytes,
    required this.method,
    required this.crc,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localOffset,
  });
  final Uint8List nameBytes;
  final int method;
  final int crc;
  final int compressedSize;
  final int uncompressedSize;
  final int localOffset;
}
