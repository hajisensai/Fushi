import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:path/path.dart' as p;

/// Test fixture: a ッツ Ebook Reader book in its export / cloud-folder shape,
/// modelled on a real `ttu-reader-export-*.zip` (dbVersion 6):
///
/// - each spine document inlined as `<div id="ttu-<id>"><div
///   class="ttu-book-html-wrapper <html classes>"><div
///   class="ttu-book-body-wrapper <body classes>">…`;
/// - images as `data:image/gif;ttu:<blob path>;base64,<1×1 gif>` pointing at
///   `blobs/<path>` in the bookdata zip;
/// - external links prefixed with `#`, in-book links as `#<element id>`;
/// - the section table: labelled sections start a TOC entry (`characters`
///   covers its children), children name it in `parentChapter`, empty
///   sections have `charactersWeight` 1.
const String kTtuPlaceholderGif =
    'R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==';

String ttuBlob(String path) =>
    'data:image/gif;ttu:$path;base64,$kTtuPlaceholderGif';

/// Body text of each fixture section; character counts follow ッツ's rule
/// (kana / kanji count, punctuation does not).
const String kTtuChapter1 = '吾輩は猫である名前はまだ無い'; // 14
const String kTtuChapter1b = 'どこで生れたかとんと見当がつかぬ'; // 16
const String kTtuChapter2 = '何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している'; // 35

String _section(
  String id,
  String htmlClasses,
  String bodyClasses,
  String body,
) =>
    '<div id="ttu-$id"><div class="ttu-book-html-wrapper $htmlClasses">'
    '<div class="ttu-book-body-wrapper $bodyClasses">$body</div></div></div>';

/// staticdata.json of the fixture book: a cover page (svg image), a TOC
/// entry "第一章" with two sections (the second empty but for an image), and
/// "第二章" with a cross-document link and an external link.
Map<String, Object?> ttuStaticData(String title) => <String, Object?>{
  'title': title,
  'styleSheet':
      'body { margin: 0 }\n.cover { background: url(${ttuBlob('images/bg.png')}) }',
  'elementHtml': <String>[
    _section(
      'titlepage',
      'ttu-no-text',
      'ttu-no-text',
      '<div><svg xmlns="http://www.w3.org/2000/svg" '
          'xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 10">'
          '<image width="10" height="10" xlink:href="${ttuBlob('cover1.jpeg')}" '
          'href="${ttuBlob('cover1.jpeg')}"></image></svg></div>',
    ),
    _section(
      'p-001',
      'vrtl',
      'p-text',
      '<h2 id="ch1">第一章</h2><p>$kTtuChapter1、<ruby>猫<rt>ねこ</rt></ruby></p>',
    ),
    _section(
      'p-002',
      'vrtl',
      'p-text',
      '<p>$kTtuChapter1b。</p><p><img src="${ttuBlob('images/a.png')}" alt=""/></p>',
    ),
    _section(
      'p-003',
      'vrtl',
      'p-text',
      '<h2>第二章</h2><p id="note">$kTtuChapter2。'
          '<a href="#ch1">戻る</a> <a href="#http://example.com/x">site</a> '
          '<a href="#note">here</a></p>',
    ),
  ].join(),
  'sections': <Map<String, Object?>>[
    <String, Object?>{
      'reference': 'ttu-titlepage',
      'charactersWeight': 1,
      'label': 'Preface',
      'startCharacter': 0,
      'characters': 0,
    },
    <String, Object?>{
      'reference': 'ttu-p-001',
      'charactersWeight': 18, // 吾輩…無い (14) + 第一章 (3) + 猫 (1)
      'label': '第一章',
      'startCharacter': 0,
      'characters': 34,
    },
    <String, Object?>{
      'reference': 'ttu-p-002',
      'charactersWeight': 16,
      'parentChapter': 'ttu-p-001',
    },
    <String, Object?>{
      'reference': 'ttu-p-003',
      'charactersWeight': 48, // 第二章 (3) + 35 + 戻る (2) + site (4) + here (4)
      'label': '第二章',
      'startCharacter': 34,
      'characters': 48,
    },
  ],
};

/// Total characters of the fixture book in ッツ units.
const int kTtuFixtureCharacters = 82;

/// Start of section p-003 (第二章) in ッツ units.
const int kTtuChapter2Start = 34;

Uint8List _png(int seed) => Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, seed, //
]);

/// `bookdata_*.zip` bytes for [title].
Uint8List ttuBookDataZip(String title) {
  final Archive archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
  add('staticdata.json', utf8.encode(jsonEncode(ttuStaticData(title))));
  add('blobs/cover1.jpeg', <int>[0xFF, 0xD8, 0xFF, 1]);
  add('blobs/images/a.png', _png(2));
  add('blobs/images/bg.png', _png(3));
  add('cover.jpeg', <int>[0xFF, 0xD8, 0xFF, 1]);
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

/// One fixture book's files, keyed by path inside the export (folder =
/// `sanitizeTtuFilename(title)`).
Map<String, Object> ttuBookEntries(
  String title, {
  bool withBookData = true,
  int? exploredCharCount,
  int bookmarkAt = 1771795267434,
  List<Map<String, Object?>> statistics = const <Map<String, Object?>>[],
  ({double positionSec, int modifiedAt})? audioBook,
  String version = '1_6',
}) {
  final String dir = sanitizeTtuFilename(title);
  return <String, Object>{
    if (withBookData)
      '$dir/bookdata_${version}_${kTtuFixtureCharacters}_1771172877483_1772485990330.zip':
          ttuBookDataZip(title),
    '$dir/cover_$version.jpeg': <int>[0xFF, 0xD8, 0xFF, 1],
    if (exploredCharCount != null)
      '$dir/progress_${version}_${bookmarkAt}_0.5.json': <String, Object?>{
        'dataId': 3,
        'exploredCharCount': exploredCharCount,
        'progress': exploredCharCount / kTtuFixtureCharacters,
        'lastBookmarkModified': bookmarkAt,
      },
    if (statistics.isNotEmpty)
      '$dir/statistics_${version}_1771795267432_0_0_0_0_0_0_0_0_0_0_0_0_2026-02-23.json':
          statistics,
    if (audioBook != null)
      '$dir/audioBook_${version}_${audioBook.modifiedAt}_${audioBook.positionSec}.json':
          <String, Object?>{
            'title': title,
            'playbackPosition': audioBook.positionSec,
            'lastAudioBookModified': audioBook.modifiedAt,
          },
  };
}

/// A ッツ daily statistics record.
Map<String, Object?> ttuDay(
  String title,
  String dateKey, {
  required int chars,
  required int seconds,
  required int modified,
  bool completed = false,
}) => <String, Object?>{
  'title': title,
  'dateKey': dateKey,
  'charactersRead': chars,
  'readingTime': seconds,
  'minReadingSpeed': 0,
  'altMinReadingSpeed': 0,
  'lastReadingSpeed': 0,
  'maxReadingSpeed': 0,
  'lastStatisticModified': modified,
  if (completed) 'completedBook': 1,
  if (completed)
    'completedData': <String, Object?>{
      'dateKey': dateKey,
      'lastStatisticModified': modified,
      'charactersRead': chars,
      'finishDate': 'na',
    },
};

List<int> _bytesOf(Object value) => switch (value) {
  final List<int> raw => raw,
  final String text => utf8.encode(text),
  _ => utf8.encode(jsonEncode(value)),
};

/// Writes [entries] as a zip (an export) at [path].
File writeTtuExportZip(String path, Map<String, Object> entries) {
  final Archive archive = Archive();
  for (final MapEntry<String, Object> e in entries.entries) {
    final List<int> bytes = _bytesOf(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return File(path)..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

/// Writes [entries] as a folder tree (a downloaded cloud folder) at [root].
Directory writeTtuExportFolder(String root, Map<String, Object> entries) {
  for (final MapEntry<String, Object> e in entries.entries) {
    final File file = File(p.join(root, e.key));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(_bytesOf(e.value));
  }
  return Directory(root);
}
