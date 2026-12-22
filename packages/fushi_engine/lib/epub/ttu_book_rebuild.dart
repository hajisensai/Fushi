import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show EpubBuilder, EpubManifestItem, EpubPackage, EpubTocEntry;
import 'package:fushi_core/fushi_core.dart' show mimeTypeForFilePath;
import 'package:fushi_engine/epub/xhtml_tree.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;

/// One entry of a ッツ book's `sections` table: one spine document of the
/// original EPUB, in reading order.
///
/// ッツ keys each section by `ttu-<manifest id>` ([reference]). Sections that
/// start a table-of-contents entry carry [label], [startCharacter] and
/// [characters] (the whole entry, its child sections included); the sections
/// that follow inside the same entry name it in [parentChapter].
/// [charactersWeight] is the section's own character count, floored at 1.
class TtuBookSection {
  const TtuBookSection({
    required this.reference,
    required this.charactersWeight,
    this.label,
    this.parentChapter,
    this.characters,
    this.startCharacter,
  });

  factory TtuBookSection.fromJson(Map<String, dynamic> json) => TtuBookSection(
    reference: json['reference'] is String ? json['reference'] as String : '',
    charactersWeight: (json['charactersWeight'] as num?)?.toInt() ?? 0,
    label: json['label'] is String ? json['label'] as String : null,
    parentChapter: json['parentChapter'] is String
        ? json['parentChapter'] as String
        : null,
    characters: (json['characters'] as num?)?.toInt(),
    startCharacter: (json['startCharacter'] as num?)?.toInt(),
  );

  final String reference;
  final int charactersWeight;
  final String? label;
  final String? parentChapter;
  final int? characters;
  final int? startCharacter;
}

/// A ッツ `bookdata_*.zip`: `staticdata.json` (title, the original book's
/// combined CSS, all spine documents concatenated into one HTML string, the
/// section table) plus the images under `blobs/`.
class TtuBookData {
  const TtuBookData({
    required this.title,
    required this.styleSheet,
    required this.elementHtml,
    required this.sections,
    required this.blobs,
    this.cover,
  });

  final String title;
  final String styleSheet;
  final String elementHtml;
  final List<TtuBookSection> sections;

  /// Blob bytes keyed by the path ッツ references them with
  /// (`images/00001.jpeg`, `cover1.jpeg`).
  final Map<String, Uint8List> blobs;

  /// `cover.<ext>` at the zip root, if any: name and bytes.
  final ({String name, Uint8List bytes})? cover;

  /// Total character count in ッツ units (what `exploredCharCount` counts).
  int get characterCount => computeTtuSectionCharacters(
    sections,
  ).fold(0, (int sum, ({int start, int count}) s) => sum + s.count);
}

/// The bookdata zip is not a ッツ book (no readable `staticdata.json`).
class TtuBookDataFormatException implements Exception {
  const TtuBookDataFormatException(this.message);

  final String message;

  @override
  String toString() => 'TtuBookDataFormatException($message)';
}

/// Reads a `bookdata_*.zip` held in memory.
TtuBookData readTtuBookDataZip(Uint8List zipBytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zipBytes);
  } on Exception catch (e) {
    throw TtuBookDataFormatException('not a zip archive: $e');
  }
  ArchiveFile? staticData;
  final Map<String, Uint8List> blobs = <String, Uint8List>{};
  ({String name, Uint8List bytes})? cover;
  for (final ArchiveFile file in archive.files) {
    if (!file.isFile) continue;
    final String name = file.name.replaceAll('\\', '/');
    if (name == 'staticdata.json') {
      staticData = file;
    } else if (name.startsWith('blobs/')) {
      blobs[name.substring('blobs/'.length)] = _bytesOf(file);
    } else if (!name.contains('/') &&
        p.posix.basenameWithoutExtension(name) == 'cover') {
      cover = (name: name, bytes: _bytesOf(file));
    }
  }
  if (staticData == null) {
    throw const TtuBookDataFormatException('missing staticdata.json');
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(_bytesOf(staticData), allowMalformed: true));
  } on FormatException catch (e) {
    throw TtuBookDataFormatException('invalid staticdata.json: ${e.message}');
  }
  if (json is! Map || json['elementHtml'] is! String) {
    throw const TtuBookDataFormatException('staticdata.json has no book html');
  }
  final Object? sections = json['sections'];
  return TtuBookData(
    title: json['title'] is String ? json['title'] as String : '',
    styleSheet: json['styleSheet'] is String
        ? json['styleSheet'] as String
        : '',
    elementHtml: json['elementHtml'] as String,
    sections: <TtuBookSection>[
      if (sections is List)
        for (final Object? s in sections)
          if (s is Map) TtuBookSection.fromJson(Map<String, dynamic>.from(s)),
    ],
    blobs: blobs,
    cover: cover,
  );
}

Uint8List _bytesOf(ArchiveFile file) {
  final Object content = file.content as Object;
  return content is Uint8List
      ? content
      : Uint8List.fromList(content as List<int>);
}

/// Each section's own character count and start offset in ッツ units, index
/// aligned with [sections].
///
/// The section's own count is its `charactersWeight`, except that ッツ floors
/// the weight of an empty section at 1: when a table-of-contents entry's
/// weights add up to more than its recorded `characters`, the 1s are those
/// floors and count as 0. Offsets are cumulative from the first section, which
/// is how ッツ's `exploredCharCount` counts.
List<({int start, int count})> computeTtuSectionCharacters(
  List<TtuBookSection> sections,
) {
  final List<int> counts = <int>[
    for (final TtuBookSection s in sections)
      s.charactersWeight < 0 ? 0 : s.charactersWeight,
  ];
  for (int i = 0; i < sections.length; i++) {
    final int? total = sections[i].characters;
    if (sections[i].label == null || total == null) continue;
    final List<int> group = <int>[i];
    for (int j = i + 1; j < sections.length; j++) {
      if (sections[j].parentChapter != sections[i].reference) break;
      group.add(j);
    }
    final int sum = group.fold(0, (int a, int k) => a + counts[k]);
    if (sum <= total) continue;
    for (final int k in group) {
      if (counts[k] == 1) counts[k] = 0;
    }
  }
  final List<({int start, int count})> out = <({int start, int count})>[];
  int start = 0;
  for (final int count in counts) {
    out.add((start: start, count: count));
    start += count;
  }
  return out;
}

/// One rebuilt spine document.
class TtuRebuiltSection {
  const TtuRebuiltSection({
    required this.reference,
    required this.manifestId,
    required this.href,
    required this.startCharacter,
    required this.characters,
  });

  /// ッツ's `ttu-<id>` key.
  final String reference;

  /// The original EPUB's manifest id (the [reference] without `ttu-`).
  final String manifestId;

  /// Path from the EPUB root (`OEBPS/text/<id>.xhtml`), as Fushi's importer
  /// records chapter hrefs.
  final String href;

  /// Offset of this section in ッツ character units.
  final int startCharacter;
  final int characters;
}

class TtuRebuiltBook {
  const TtuRebuiltBook({
    required this.epub,
    required this.sections,
    required this.problems,
  });

  final Uint8List epub;

  /// The spine, index aligned with the rebuilt EPUB's chapters.
  final List<TtuRebuiltSection> sections;

  /// Non-fatal issues (missing section html, unresolved images).
  final List<String> problems;

  int get characterCount => sections.isEmpty
      ? 0
      : sections.last.startCharacter + sections.last.characters;
}

/// `data:image/gif;ttu:<blob path>;base64,<1×1 placeholder>`: how ッツ points an
/// image at a blob after inlining the book.
final RegExp _ttuBlobUrl = RegExp(
  r'data:[^;,"\s]*;ttu:([^;,"\s)]+);base64,[A-Za-z0-9+/=]*',
);

/// The direction classes ッツ records on each document. Not every original
/// stylesheet defines them, so the rebuilt one always does (a duplicate of an
/// existing rule is harmless).
const String _kDirectionCss = '''

/* Writing direction recorded by ッツ for each document. */
html.vrtl {
  -epub-writing-mode: vertical-rl;
  -webkit-writing-mode: vertical-rl;
  writing-mode: vertical-rl;
}
html.hltr {
  -epub-writing-mode: horizontal-tb;
  -webkit-writing-mode: horizontal-tb;
  writing-mode: horizontal-tb;
}
''';

const String _kSvgNs = 'http://www.w3.org/2000/svg';
const String _kXlinkNs = 'http://www.w3.org/1999/xlink';

/// Writes a ッツ book back out as an EPUB 3.
///
/// ッツ keeps no copy of the original EPUB: it stores every spine document
/// inlined into one HTML string, each wrapped as
/// `<div id="ttu-<id>"><div class="ttu-book-html-wrapper <html classes>">
/// <div class="ttu-book-body-wrapper <body classes>">…`, with images replaced
/// by blob placeholders and the original CSS untouched. This undoes that: one
/// XHTML document per section (original manifest id, `<html>` / `<body>`
/// classes restored so the CSS applies as before), blobs written back as
/// resources, in-book links pointed at the right document, `#http…` links
/// (ッツ prefixes external links with `#`) restored, a table of contents from
/// the labelled sections and `page-progression-direction="rtl"` for vertical
/// books.
///
/// ッツ exports no book language either: the original `dc:language` is lost, and
/// ッツ is used for more than Japanese. [language] is whatever the caller knows
/// ([BookLanguageEvidence.none] for a plain export); the text decides the rest
/// ([resolveGeneratedBookLanguage]), and an undecidable book stays unknown.
TtuRebuiltBook rebuildTtuBookAsEpub(
  TtuBookData data, {
  required String identifier,
  required BookLanguageEvidence language,
  DateTime? modified,
}) {
  final List<String> problems = <String>[];
  final dom.DocumentFragment fragment = html_parser.parseFragment(
    data.elementHtml,
  );
  final Map<String, dom.Element> sectionDivs = <String, dom.Element>{
    for (final dom.Element e in fragment.children)
      if (e.id.isNotEmpty) e.id: e,
  };

  final List<({int start, int count})> characters = computeTtuSectionCharacters(
    data.sections,
  );
  final Set<String> usedIds = <String>{'nav', 'ncx', 'css', 'cover-image'};
  final List<_Section> sections = <_Section>[];
  for (int i = 0; i < data.sections.length; i++) {
    final TtuBookSection section = data.sections[i];
    final dom.Element? div = sectionDivs[section.reference];
    if (div == null) {
      problems.add('section ${section.reference}: no html');
      continue;
    }
    final String manifestId = section.reference.startsWith('ttu-')
        ? section.reference.substring(4)
        : section.reference;
    final String id = _uniqueNcName(manifestId, usedIds);
    sections.add(
      _Section(
        source: section,
        manifestId: manifestId,
        id: id,
        fileName: '$id.xhtml',
        div: div,
        characters: characters[i],
      ),
    );
  }
  if (sections.isEmpty) {
    throw const TtuBookDataFormatException('no section html');
  }

  // Which document every in-book link target lives in.
  final Map<String, _Section> sectionOfReference = <String, _Section>{
    for (final _Section s in sections) s.source.reference: s,
  };
  final Map<String, _Section> sectionOfElementId = <String, _Section>{};
  for (final _Section s in sections) {
    for (final dom.Element e in s.div.querySelectorAll('[id]')) {
      sectionOfElementId.putIfAbsent(e.id, () => s);
    }
  }

  final String? languageTag = resolveGeneratedBookLanguage(
    language,
    // Lazy: the resolver stops reading once it has a large enough sample.
    sampleText: sections.expand(
      (_Section s) => xhtmlReadableText(<XhtmlNode>[?xhtmlNodeFromDom(s.div)]),
    ),
  );
  final _Resources resources = _Resources(data.blobs);
  final String bookTitle = data.title.trim();
  final List<EpubManifestItem> manifest = <EpubManifestItem>[];
  final List<EpubTocEntry> toc = <EpubTocEntry>[];
  int verticalChars = 0;
  int horizontalChars = 0;
  String? currentLabel;
  for (final _Section s in sections) {
    final ({
      dom.Element body,
      List<String> htmlClasses,
      List<String> bodyClasses,
    })
    unwrapped = _unwrap(s.div);
    // ッツ marks each document's writing direction on the html wrapper. Weigh
    // by characters: image-only front matter is often horizontal.
    if (unwrapped.htmlClasses.contains('vrtl')) {
      verticalChars += s.characters.count;
    } else if (unwrapped.htmlClasses.contains('hltr')) {
      horizontalChars += s.characters.count;
    }
    for (final dom.Element e in unwrapped.body.querySelectorAll('*')) {
      _rewriteAttributes(
        e,
        current: s,
        resources: resources,
        sectionOfReference: sectionOfReference,
        sectionOfElementId: sectionOfElementId,
      );
    }
    _ensureForeignNamespaces(unwrapped.body);
    if (s.source.label != null) currentLabel = s.source.label;
    final String title = (s.source.label ?? currentLabel ?? bookTitle).trim();
    manifest.add(
      EpubManifestItem.xhtml(
        id: s.id,
        href: '$_kContentDir/${s.fileName}',
        xhtml: _documentXhtml(
          title: title.isEmpty ? bookTitle : title,
          languageTag: languageTag,
          htmlClasses: unwrapped.htmlClasses,
          bodyClasses: unwrapped.bodyClasses,
          body: <XhtmlNode>[
            for (final dom.Node n in unwrapped.body.nodes) ?xhtmlNodeFromDom(n),
          ].map((XhtmlNode n) => n.html).join(),
        ),
      ),
    );
    final String? label = s.source.label?.trim();
    if (label != null && label.isNotEmpty) {
      toc.add(EpubTocEntry(title: label, href: '$_kContentDir/${s.fileName}'));
    }
  }

  {
    final String css =
        '${data.styleSheet.replaceAllMapped(_ttuBlobUrl, (Match m) => resources.hrefFor(m[1]!) ?? m[1]!)}'
        '$_kDirectionCss';
    manifest.add(
      EpubManifestItem(
        id: 'css',
        href: '$_kContentDir/$_kStyleSheet',
        mediaType: 'text/css',
        bytes: Uint8List.fromList(utf8.encode(css)),
        compress: true,
      ),
    );
  }
  final ({String name, Uint8List bytes})? cover = data.cover;
  if (cover != null) {
    manifest.add(
      EpubManifestItem(
        id: 'cover-image',
        href: '$_kContentDir/images/${cover.name}',
        mediaType: mimeTypeForFilePath(cover.name, fallback: 'image/jpeg'),
        bytes: cover.bytes,
        properties: 'cover-image',
      ),
    );
  }
  manifest.addAll(resources.items);
  problems.addAll(resources.problems);

  final Uint8List epub = EpubBuilder.assemblePackage(
    EpubPackage(
      identifier: identifier,
      title: bookTitle,
      languageTag: languageTag,
      manifest: manifest,
      spine: <String>[for (final _Section s in sections) s.id],
      toc: toc,
      pageProgressionDirection: verticalChars > horizontalChars
          ? 'rtl'
          : (horizontalChars > verticalChars ? 'ltr' : null),
      modified: modified,
    ),
  );
  return TtuRebuiltBook(
    epub: epub,
    sections: <TtuRebuiltSection>[
      for (final _Section s in sections)
        TtuRebuiltSection(
          reference: s.source.reference,
          manifestId: s.manifestId,
          href: 'OEBPS/$_kContentDir/${s.fileName}',
          startCharacter: s.characters.start,
          characters: s.characters.count,
        ),
    ],
    problems: problems,
  );
}

class _Section {
  _Section({
    required this.source,
    required this.manifestId,
    required this.id,
    required this.fileName,
    required this.div,
    required this.characters,
  });

  final TtuBookSection source;
  final String manifestId;
  final String id;
  final String fileName;
  final dom.Element div;
  final ({int start, int count}) characters;
}

/// Folder (under `OEBPS/`) holding every rebuilt file: the chapters, the style
/// sheet and `images/`. One folder keeps every reference inside the book a
/// plain relative path with no `..` segment.
const String _kContentDir = 'text';

/// The one style sheet every chapter links (ッツ keeps the book's CSS as one
/// string), next to the chapters in [_kContentDir].
const String _kStyleSheet = 'book.css';

/// Blobs referenced by the book, written back under `text/images/` with safe,
/// unique file names (blob paths are ッツ-internal and may contain anything).
class _Resources {
  _Resources(this._blobs);

  final Map<String, Uint8List> _blobs;
  final Map<String, String> _hrefByPath = <String, String>{};
  final List<EpubManifestItem> items = <EpubManifestItem>[];
  final List<String> problems = <String>[];

  /// `images/<name>` (relative to [_kContentDir], where the chapters and the
  /// style sheet live) for blob [path]; null when the export lacks it.
  String? hrefFor(String path) {
    final String? known = _hrefByPath[path];
    if (known != null) return known;
    final Uint8List? bytes = _blobs[path];
    if (bytes == null) {
      problems.add('missing image $path');
      return null;
    }
    final int n = items.length + 1;
    final String ext = p.posix.extension(path).toLowerCase();
    final String safeExt = RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext)
        ? ext
        : '';
    final String href = 'images/blob-$n$safeExt';
    _hrefByPath[path] = href;
    items.add(
      EpubManifestItem(
        id: 'blob-$n',
        href: '$_kContentDir/$href',
        mediaType: mimeTypeForFilePath(path, fallback: 'image/jpeg'),
        bytes: bytes,
      ),
    );
    return href;
  }
}

/// The section's body element and the original `<html>` / `<body>` classes
/// (ッツ's own `ttu-*` classes dropped). Sections without ッツ's wrappers use
/// the section div itself.
({dom.Element body, List<String> htmlClasses, List<String> bodyClasses})
_unwrap(dom.Element div) {
  List<String> classesOf(dom.Element? e) => <String>[
    if (e != null)
      for (final String c in e.classes)
        if (!c.startsWith('ttu-')) c,
  ];
  dom.Element? childWithClass(dom.Element parent, String cls) {
    for (final dom.Element c in parent.children) {
      if (c.classes.contains(cls)) return c;
    }
    return null;
  }

  final dom.Element? htmlWrapper = childWithClass(div, 'ttu-book-html-wrapper');
  final dom.Element? bodyWrapper = htmlWrapper == null
      ? null
      : childWithClass(htmlWrapper, 'ttu-book-body-wrapper');
  return (
    body: bodyWrapper ?? htmlWrapper ?? div,
    htmlClasses: classesOf(htmlWrapper),
    bodyClasses: classesOf(bodyWrapper),
  );
}

void _rewriteAttributes(
  dom.Element e, {
  required _Section current,
  required _Resources resources,
  required Map<String, _Section> sectionOfReference,
  required Map<String, _Section> sectionOfElementId,
}) {
  for (final MapEntry<Object, String> a in e.attributes.entries.toList()) {
    final String name = a.key.toString();
    final String value = a.value;
    if (name == 'src' ||
        name == 'href' ||
        name == 'xlink:href' ||
        name == 'poster') {
      final Match? blob = _ttuBlobUrl.firstMatch(value);
      if (blob != null) {
        final String? href = resources.hrefFor(blob[1]!);
        if (href != null) e.attributes[a.key] = href;
        continue;
      }
    }
    if ((name == 'href' || name == 'xlink:href') && value.startsWith('#')) {
      e.attributes[a.key] = _rewriteFragmentLink(
        value.substring(1),
        current: current,
        sectionOfReference: sectionOfReference,
        sectionOfElementId: sectionOfElementId,
      );
    }
    if (name == 'style' && _ttuBlobUrl.hasMatch(value)) {
      e.attributes[a.key] = value.replaceAllMapped(
        _ttuBlobUrl,
        (Match m) => resources.hrefFor(m[1]!) ?? m[1]!,
      );
    }
  }
}

String _rewriteFragmentLink(
  String target, {
  required _Section current,
  required Map<String, _Section> sectionOfReference,
  required Map<String, _Section> sectionOfElementId,
}) {
  final String lower = target.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('mailto:')) {
    return target;
  }
  final _Section? whole = sectionOfReference[target];
  if (whole != null) return whole.fileName;
  final _Section? holder = sectionOfElementId[target];
  if (holder == null || identical(holder, current)) return '#$target';
  return '${holder.fileName}#$target';
}

/// An inline `<svg>` / `<math>` must declare its namespace in XHTML (in HTML
/// the parser implies it); add the declarations the source left out.
void _ensureForeignNamespaces(dom.Element root) {
  for (final dom.Element e in root.querySelectorAll('*')) {
    if (e.namespaceUri != _kSvgNs || e.localName != 'svg') continue;
    e.attributes.putIfAbsent('xmlns', () => _kSvgNs);
    final bool usesXlink = <dom.Element>[e, ...e.querySelectorAll('*')].any(
      (dom.Element d) => d.attributes.keys.any(
        (Object k) => k.toString().startsWith('xlink:'),
      ),
    );
    if (usesXlink &&
        !e.attributes.keys.any((Object k) => k.toString() == 'xmlns:xlink')) {
      e.attributes['xmlns:xlink'] = _kXlinkNs;
    }
  }
}

String _documentXhtml({
  required String title,
  required String? languageTag,
  required List<String> htmlClasses,
  required List<String> bodyClasses,
  required String body,
}) {
  String classAttr(List<String> classes) => classes.isEmpty
      ? ''
      : ' class="${EpubBuilder.escXml(classes.join(' '))}"';
  return '<?xml version="1.0" encoding="utf-8"?>\n'
      '<!DOCTYPE html>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml"'
      ' xmlns:epub="http://www.idpf.org/2007/ops"'
      '${EpubBuilder.languageAttributes(languageTag)}'
      '${classAttr(htmlClasses)}>\n'
      '<head>\n'
      '<meta charset="utf-8"/>\n'
      '<title>${EpubBuilder.escXml(title)}</title>\n'
      '<link rel="stylesheet" type="text/css" href="$_kStyleSheet"/>\n'
      '</head>\n'
      '<body${classAttr(bodyClasses)}>\n'
      '$body\n'
      '</body>\n'
      '</html>\n';
}

/// [raw] as an XML NCName (OPF ids must be), unique within [used].
String _uniqueNcName(String raw, Set<String> used) {
  String base = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (base.isEmpty || !RegExp(r'^[A-Za-z_]').hasMatch(base)) base = 's_$base';
  String id = base;
  for (int n = 2; !used.add(id); n++) {
    id = '$base-$n';
  }
  return id;
}
