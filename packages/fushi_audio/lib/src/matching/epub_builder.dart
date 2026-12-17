import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart'
    show epubLanguageAttributes, epubOpfLanguage, htmlLanguageTag;

/// Shared EPUB 3 assembly infrastructure.
///
/// Single source of truth for the EPUB container pieces that are identical
/// regardless of how chapter bodies are produced: the ZIP packer ([EpubZip]),
/// the OCF/OPF/NCX/nav XML generators and XML escaping.
///
/// Used by [CuesToEpub] (cue spans) and the app-side `TextToEpub`
/// (plain text / HTML / Markdown); both render their own chapter XHTML and
/// hand the finished strings to [assemble].
class EpubBuilder {
  /// Packs [chapterXhtmls] plus all container metadata into EPUB bytes.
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
  }) {
    final EpubZip zip = EpubZip();
    final int chapterCount = chapterXhtmls.length;

    // mimetype MUST be the first entry and stored (no compression) per EPUB spec.
    zip.addStored('mimetype', utf8.encode('application/epub+zip'));

    zip.addDeflated('META-INF/container.xml', utf8.encode(containerXml()));
    zip.addDeflated(
      'OEBPS/content.opf',
      utf8.encode(
        contentOpf(
          title: title,
          author: author,
          chapterCount: chapterCount,
          uidPrefix: uidPrefix,
          language: language,
        ),
      ),
    );
    zip.addDeflated(
      'OEBPS/toc.ncx',
      utf8.encode(
        tocNcx(
          title: title,
          chapterCount: chapterCount,
          chapterTitles: chapterTitles,
        ),
      ),
    );
    zip.addDeflated(
      'OEBPS/nav.xhtml',
      utf8.encode(
        navXhtml(
          title: title,
          chapterCount: chapterCount,
          chapterTitles: chapterTitles,
          language: language,
        ),
      ),
    );

    for (int i = 0; i < chapterCount; i++) {
      zip.addDeflated(
        'OEBPS/chapter-${i + 1}.xhtml',
        utf8.encode(chapterXhtmls[i]),
      );
    }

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

  /// Root-element language attributes for a generated XHTML document
  /// (` xml:lang="…" lang="…"`, leading space); empty when [language] is
  /// unknown. One spelling for every generator.
  static String languageAttributes(String? language) =>
      epubLanguageAttributes(language);

  static String contentOpf({
    required String title,
    required int chapterCount,
    required String uidPrefix,
    required String? language,
    String? author,
  }) {
    final String authorTag = (author != null && author.isNotEmpty)
        ? '\n    <dc:creator>${escXml(author)}</dc:creator>'
        : '';
    final String now = DateTime.now().toUtc().toIso8601String().replaceFirst(
      RegExp(r'\.\d+Z$'),
      'Z',
    );

    final StringBuffer manifest = StringBuffer();
    final StringBuffer spine = StringBuffer();
    for (int i = 1; i <= chapterCount; i++) {
      manifest.write(
        '    <item id="chapter-$i" href="chapter-$i.xhtml"'
        ' media-type="application/xhtml+xml"/>\n',
      );
      spine.write('    <itemref idref="chapter-$i"/>\n');
    }

    final String uid = '$uidPrefix${DateTime.now().millisecondsSinceEpoch}';
    final String? tag = htmlLanguageTag(language);
    final String packageLang = tag == null ? '' : ' xml:lang="$tag"';
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0"\n'
        '         unique-identifier="uid"$packageLang>\n'
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '    <dc:identifier id="uid">$uid</dc:identifier>\n'
        '    <dc:title>${escXml(title)}</dc:title>$authorTag\n'
        '    <dc:language>${epubOpfLanguage(language)}</dc:language>\n'
        '    <meta property="dcterms:modified">$now</meta>\n'
        '  </metadata>\n'
        '  <manifest>\n'
        '$manifest'
        '    <item id="nav" href="nav.xhtml"'
        ' media-type="application/xhtml+xml" properties="nav"/>\n'
        '    <item id="ncx" href="toc.ncx"'
        ' media-type="application/x-dtbncx+xml"/>\n'
        '  </manifest>\n'
        '  <spine toc="ncx">\n'
        '$spine'
        '  </spine>\n'
        '</package>\n';
  }

  static String tocNcx({
    required String title,
    required int chapterCount,
    List<String>? chapterTitles,
  }) {
    final StringBuffer navPoints = StringBuffer();
    for (int i = 1; i <= chapterCount; i++) {
      navPoints.write(
        '  <navPoint id="chapter-$i" playOrder="$i">\n'
        '    <navLabel><text>${escXml(_chapterTitle(chapterTitles, i))}</text></navLabel>\n'
        '    <content src="chapter-$i.xhtml"/>\n'
        '  </navPoint>\n',
      );
    }
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN"'
        ' "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">\n'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"'
        ' version="2005-1">\n'
        '  <head>\n'
        '    <meta name="dtb:uid" content="fushi-toc"/>\n'
        '    <meta name="dtb:depth" content="1"/>\n'
        '  </head>\n'
        '  <docTitle><text>${escXml(title)}</text></docTitle>\n'
        '  <navMap>\n'
        '$navPoints'
        '  </navMap>\n'
        '</ncx>\n';
  }

  static String navXhtml({
    required String title,
    required int chapterCount,
    required String? language,
    List<String>? chapterTitles,
  }) {
    final StringBuffer items = StringBuffer();
    for (int i = 1; i <= chapterCount; i++) {
      items.write(
        '      <li><a href="chapter-$i.xhtml">'
        '${escXml(_chapterTitle(chapterTitles, i))}</a></li>\n',
      );
    }
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml"'
        ' xmlns:epub="http://www.idpf.org/2007/ops"${languageAttributes(language)}>\n'
        '<head><meta charset="utf-8"/><title>${escXml(title)}</title></head>\n'
        '<body>\n'
        '  <nav epub:type="toc" id="toc">\n'
        '    <ol>\n'
        '$items'
        '    </ol>\n'
        '  </nav>\n'
        '</body>\n'
        '</html>\n';
  }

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
