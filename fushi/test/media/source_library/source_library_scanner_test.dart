// TODO-817 M1b SourceLibraryScanner + sourceId backfill tests:
//  (1) planScanFromFileList pure: classifies epub/video/srt from a
//      SourceFileEntry list, associates same-stem subtitle sidecar, no IO.
//  (2) SourceLibraryScanner.scan over a real temp dir (video kind): inserts video
//      rows with sourceId + parses sidecar cues + writes updateMediaSourceScanResult.
//  (3) SourceLibraryScanner.scan over a real temp dir (book kind): imports EPUB via
//      the real isolate, epub_books.sourceId backfilled.
//  (4) sourceId backfill is opt-in: video rows / EpubImporter without sourceId
//      leave the column NULL (backward compatible).

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_charset_detector_platform_interface/decoding_result.dart';
import 'package:flutter_charset_detector_platform_interface/flutter_charset_detector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/platform_charset_detector.dart';
import 'package:image/image.dart' as img;
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribeResult;
import 'package:fushi/src/media/source_library/source_folder_access.dart'
    show sourceConfigValueForBookmark;
import 'package:fushi_engine/media/source_library/source_entry_store.dart'
    show SourceEntryIndex, SourceEntryStore;
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/utils/archive/archive_unpacker.dart'
    show ArchiveNativeExtractOptions, ArchiveUnpacker;
import 'package:fushi_compute/fushi_compute.dart'
    show
        FfcArchiveEncryption,
        FfcArchiveException,
        FfcArchiveFailure,
        FfcArchiveFormat,
        FfcArchiveInfo;
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_audio/fushi_audio.dart' show platformCharsetDecoder;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/source_guard.dart';
import '../../../../packages/fushi_engine/test/support/minimal_rar5.dart';

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

SourceFileEntry _file(String path, {int size = 1}) => SourceFileEntry(
  name: p.basename(path),
  path: path,
  isDirectory: false,
  sizeBytes: size,
);

SourceFileEntry _dir(String path) =>
    SourceFileEntry(name: p.basename(path), path: path, isDirectory: true);

Uint8List _encodeArchive(List<ArchiveFile> files) {
  final Archive archive = Archive();
  for (final ArchiveFile f in files) {
    archive.addFile(f);
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

ArchiveFile _textFile(String name, String content) {
  final List<int> bytes = utf8.encode(content);
  return ArchiveFile(name, bytes.length, bytes);
}

const String _containerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

String _contentOpf(String title) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
    'unique-identifier="book-id">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:title>$title</dc:title></metadata>'
    '<manifest><item id="chapter" href="chapter.xhtml" '
    'media-type="application/xhtml+xml"/></manifest>'
    '<spine><itemref idref="chapter"/></spine></package>';

const String _chapterXhtml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C</title></head>'
    '<body><p>Hello world.</p></body></html>';

void _writeEpub(String path, String title) {
  final Uint8List bytes = _encodeArchive(<ArchiveFile>[
    _textFile('META-INF/container.xml', _containerXml),
    _textFile('OEBPS/content.opf', _contentOpf(title)),
    _textFile('OEBPS/chapter.xhtml', _chapterXhtml),
  ]);
  File(path).writeAsBytesSync(bytes);
}

/// 只有 container + OPF、spine 为空的「书」：只读元数据（标题预判）能读出来，整本解析
/// 一定失败（`EPUB spine contains no readable chapters`）。[title] 为 null 时不写
/// `dc:title`。
void _writeOpfOnlyEpub(String path, {String? title}) {
  final String opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="book-id">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '${title == null ? '' : '<dc:title>$title</dc:title>'}</metadata>'
      '<manifest></manifest><spine></spine></package>';
  File(path).writeAsBytesSync(
    _encodeArchive(<ArchiveFile>[
      _textFile('META-INF/container.xml', _containerXml),
      _textFile('OEBPS/content.opf', opf),
    ]),
  );
}

const String _srt = '1\n00:00:01,000 --> 00:00:02,000\nhello\n';

/// 在 [dir] 写出一份最小合法 mokuro 卷（`.mokuro` + `images/` 页图），返回
/// `.mokuro` 路径。样式对齐 manga_importer_test 的 `_writeValidSample`：页图用
/// 任意字节即可（mokuro 导入只拷贝字节、不解码图片）。
String _writeMokuro(String dir, {required String title}) {
  Directory(dir).createSync(recursive: true);
  final Directory images = Directory(p.join(dir, 'images'))
    ..createSync(recursive: true);
  File(p.join(images.path, 'p001.jpg')).writeAsBytesSync(<int>[1, 2, 3]);
  final Map<String, Object?> payload = <String, Object?>{
    'version': '0.2.0',
    'title': title,
    'pages': <Object?>[
      <String, Object?>{
        'img_width': 800,
        'img_height': 1200,
        'img_path': 'images/p001.jpg',
        'blocks': <Object?>[],
      },
    ],
  };
  final String mokuroPath = p.join(dir, '$title.mokuro');
  File(mokuroPath).writeAsStringSync(jsonEncode(payload));
  return mokuroPath;
}

void _writeMangaPage(String dir, String name) {
  Directory(dir).createSync(recursive: true);
  File(
    p.join(dir, name),
  ).writeAsBytesSync(img.encodePng(img.Image(width: 20, height: 40)));
}

/// 归档解包点的测试替身：探测一律报「不加密的 RAR」，真要解包时先跑 [onExtract]
/// （用例借它记下「轮到这一卷时」库里的状态），再按坏包失败。
ArchiveUnpacker _hookedUnpacker(Future<void> Function() onExtract) {
  return ArchiveUnpacker(
    probe: (String archivePath) async => const FfcArchiveInfo(
      format: FfcArchiveFormat.rar,
      encryption: FfcArchiveEncryption.none,
      entryCount: 1,
      unpackedSize: 1,
      fingerprint: '',
    ),
    nativeExtract:
        (
          String archivePath,
          String destDir,
          ArchiveNativeExtractOptions options,
        ) async {
          await onExtract();
          throw FfcArchiveException(FfcArchiveFailure.corrupt, archivePath, -3);
        },
  );
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  group('planScanFromFileList (pure)', () {
    test('.pdf 也是一本书：此前整批被静默跳过', () {
      // kScanBookExtensions 只有 'epub' 时，目录里的每份 PDF 既不进 plan.books
      // 也不报错，看起来像扫描漏读了文件（用户实报）。
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/scan.pdf'),
        _file('/lib/book.epub'),
      ]);

      expect(
        plan.books.map((ScanBookItem b) => b.bookPath),
        containsAll(<String>['/lib/scan.pdf', '/lib/book.epub']),
      );
      final ScanBookItem pdf = plan.books.firstWhere(
        (ScanBookItem b) => b.isPdf,
      );
      expect(pdf.bookPath, '/lib/scan.pdf');
      expect(
        plan.books.firstWhere((ScanBookItem b) => !b.isPdf).bookPath,
        '/lib/book.epub',
      );
    });

    test('PDF 旁边有同名字幕+音频也不挂有声书（PDF 行没有可对齐的正文）', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/scan.pdf'),
        _file('/lib/scan.srt'),
        _file('/lib/scan.mp3'),
      ]);

      final ScanBookItem pdf = plan.books.single;
      expect(pdf.isPdf, isTrue);
      expect(
        pdf.isAudiobook,
        isFalse,
        reason: '对齐拿 EPUB 章节正文与字幕逐句配，PDF 的 chaptersJson 是 []',
      );
    });

    test('classifies epub / video; subtitle attaches as video sidecar', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/movie.mp4'),
        _file('/lib/movie.srt'),
        _file('/lib/notes.txt'),
        _dir('/lib/season1'),
      ];

      final ScanPlan plan = planScanFromFileList(files);

      expect(plan.books, hasLength(1));
      expect(plan.books.single.bookPath, '/lib/book.epub');
      // No sidecar audio -> plain EPUB (not an audiobook).
      expect(plan.books.single.isAudiobook, isFalse);
      expect(plan.videos, hasLength(1));
      expect(plan.videos.single.videoPath, '/lib/movie.mp4');
      // Same-stem srt attaches to the video; .txt is ignored, dir skipped.
      // subtitlePath is the ORIGINAL sidecar entry path (TODO-1274: looked
      // up from the entries, not rebuilt via p.join, so remote forward-slash
      // paths survive on a Windows host).
      expect(plan.videos.single.subtitlePath, '/lib/movie.srt');
    });

    test('video sidecar uses the player rule (pickSidecar) ranked by the '
        'host subtitle language: Movie.Eng.mkv owns Movie.Eng.srt, '
        'clip.ja.srt attaches unless another language is preferred', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/Movie.Eng.mkv'),
        _file('/lib/Movie.Eng.srt'),
        _file('/lib/Movie.srt'),
        _file('/lib/clip.mkv'),
        _file('/lib/clip.ja.srt'),
      ];
      Map<String, String?> byVideo(String language) => <String, String?>{
        for (final ScanVideoItem v in planScanFromFileList(
          files,
          subtitleLanguage: language,
        ).videos)
          v.videoPath: v.subtitlePath,
      };
      for (final String language in <String>['', 'ja']) {
        expect(
          byVideo(language)['/lib/Movie.Eng.mkv'],
          '/lib/Movie.Eng.srt',
          reason: language,
        );
        expect(
          byVideo(language)['/lib/clip.mkv'],
          '/lib/clip.ja.srt',
          reason: language,
        );
      }
      expect(byVideo('en')['/lib/clip.mkv'], isNull);
    });

    test('video source: pure audio is collected for the music library, '
        'never planned as a video (QAondMh4M5)', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/v/Drama CD/01 - Track.flac'),
        _file('/v/Drama CD/02 - Track.MP3'),
        _file('/v/Drama CD/02 - Track.lrc'),
        _file('/v/Drama CD/cover.jpg'),
        _file('/v/Show/ep01.mkv'),
        _file('/v/Show/ep01.mp4'),
      ], collectPureAudio: true);

      expect(plan.videos.map((ScanVideoItem v) => v.videoPath), <String>[
        '/v/Show/ep01.mkv',
        '/v/Show/ep01.mp4',
      ]);
      expect(plan.pureAudioPaths, <String>[
        '/v/Drama CD/01 - Track.flac',
        '/v/Drama CD/02 - Track.MP3',
      ]);
      expect(plan.books, isEmpty);
    });

    test('video source: every format the music scanner reads is handed to '
        'music, including m4b / ac3 / ape / dsf (was dropped from both '
        'libraries)', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/v/Books/novel.m4b'),
        _file('/v/Drama/surround.ac3'),
        _file('/v/Drama/plus.ec3'),
        _file('/v/Hi-Res/01.ape'),
        _file('/v/Hi-Res/02.dsf'),
        _file('/v/Hi-Res/03.tta'),
        _file('/v/Radio/news.mp2'),
      ], collectPureAudio: true);
      expect(plan.videos, isEmpty);
      expect(plan.pureAudioPaths, hasLength(7));
    });

    test('book source keeps audio as EPUB sidecar only, never as videos', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/book.srt'),
        _file('/lib/book.mp3'),
        _file('/lib/ost.flac'),
      ]);

      expect(plan.videos, isEmpty);
      expect(
        plan.pureAudioPaths,
        isEmpty,
        reason: 'collectPureAudio defaults off: book sources unchanged',
      );
      expect(plan.books.single.audioPaths, <String>['/lib/book.mp3']);
    });

    test('video without a same-name subtitle has null subtitlePath', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/ep1.mkv'),
        _file('/lib/other.srt'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      expect(plan.videos.single.subtitlePath, isNull);
    });

    test('sidecar association is scoped per directory', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/a/show.mkv'),
        _file('/b/show.srt'), // same stem but different dir -> not associated
      ];
      final ScanPlan plan = planScanFromFileList(files);
      expect(plan.videos.single.videoPath, '/a/show.mkv');
      expect(plan.videos.single.subtitlePath, isNull);
    });

    test('empty input yields empty plan; no IO', () {
      final ScanPlan plan = planScanFromFileList(const <SourceFileEntry>[]);
      expect(plan.books, isEmpty);
      expect(plan.videos, isEmpty);
      expect(plan.playlists, isEmpty);
      expect(plan.mangas, isEmpty);
      expect(plan.mangaArchives, isEmpty);
    });

    // 漫画扫描根：.mokuro 分类进 mangas，不混进 books/videos/playlists；未提供
    // mangaRootPath 时保持通用分类器不猜目录语义。
    test('.mokuro classifies as manga; page images are not planned', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/vol1.mokuro'),
        _file('/lib/images/p001.jpg'),
        _file('/lib/book.epub'),
        _file('/lib/movie.mp4'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      expect(
        plan.mangas.map((ScanMangaItem i) => i.mokuroPath).toList(),
        <String>['/lib/vol1.mokuro'],
      );
      // 既有分类零变化：EPUB/视频照旧，页图不出现在任何清单。
      expect(plan.books.single.bookPath, '/lib/book.epub');
      expect(plan.videos.single.videoPath, '/lib/movie.mp4');
      expect(plan.playlists, isEmpty);
      expect(plan.mangaFolders, isEmpty);
    });

    test('漫画来源：所有单文件载体（含 .cbz / .zip / .epub / .pdf）都计划成卷', () {
      // 用户实报：`D:/MangaFushi/Veil/Veil（1）….zip` 扫描显示 0 卷——旧白名单只有
      // rar / cbr / cb7。
      final String root = p.join('lib');
      final List<String> volumes = <String>[
        p.join(root, 'Veil', 'Veil（1）オレンジの体温.zip'),
        p.join(root, 'Veil', 'Veil（2）凪いだノワール.cbz'),
        p.join(root, 'a.rar'),
        p.join(root, 'b.cbr'),
        p.join(root, 'c.cb7'),
        p.join(root, 'd.epub'),
        p.join(root, 'e.PDF'),
      ];
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        for (final String v in volumes) _file(v),
      ], mangaRootPath: root);

      expect(
        plan.mangaArchives
            .map((ScanMangaArchiveItem item) => item.archivePath)
            .toSet(),
        volumes.toSet(),
      );
      expect(
        plan.books,
        isEmpty,
        reason: '漫画来源里的 epub / pdf 是漫画卷，不能落进书籍清单后被丢掉',
      );
      expect(plan.mangaFolders, isEmpty);
    });

    test('载体表与手动导入同源（kMangaCarrierFileExtensions 去掉 .mokuro）', () {
      expect(kScanMangaCarrierExtensions, <String>{
        'cbz',
        'zip',
        'rar',
        'cbr',
        'cb7',
        'epub',
        'mobi',
        'azw',
        'azw3',
        'pdf',
      });
    });

    test('书籍来源不受漫画载体影响：epub / pdf 仍是书，压缩包不计划', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/kindle.azw3'),
        _file('/lib/scan.pdf'),
        _file('/lib/vol1.cbz'),
        _file('/lib/vol2.rar'),
      ]);

      expect(plan.books.map((ScanBookItem b) => b.bookPath), <String>[
        '/lib/book.epub',
        '/lib/kindle.azw3',
        '/lib/scan.pdf',
      ]);
      expect(plan.mangaArchives, isEmpty);
    });

    test('包旁同名 .mokuro 归那个压缩包卷（含 RAR/CBR/CB7），不再另算一卷', () {
      final String root = p.join('lib');
      final String cbz = p.join(root, 'vol1.cbz');
      final String zip = p.join(root, 'vol2.zip');
      final String rar = p.join(root, 'vol3.rar');
      final String cb7 = p.join(root, 'vol4.cb7');
      final String pdf = p.join(root, 'vol5.pdf');
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file(cbz),
        _file(p.join(root, 'vol1.mokuro')),
        _file(zip),
        _file(p.join(root, 'vol2.zip.mokuro')),
        // BUG-2018：原生解包分支（RAR/CBR/CB7）同样读旁挂 sidecar。
        _file(rar),
        _file(p.join(root, 'vol3.mokuro')),
        _file(cb7),
        _file(p.join(root, 'vol4.cb7.mokuro')),
        // PDF 栅格化路径不读 sidecar，旁挂 mokuro 照旧独立成卷。
        _file(pdf),
        _file(p.join(root, 'vol5.mokuro')),
      ], mangaRootPath: root);

      expect(plan.mangaArchives, <ScanMangaArchiveItem>[
        ScanMangaArchiveItem(
          archivePath: cbz,
          mokuroSidecarPath: p.join(root, 'vol1.mokuro'),
        ),
        ScanMangaArchiveItem(
          archivePath: zip,
          mokuroSidecarPath: p.join(root, 'vol2.zip.mokuro'),
        ),
        ScanMangaArchiveItem(
          archivePath: rar,
          mokuroSidecarPath: p.join(root, 'vol3.mokuro'),
        ),
        ScanMangaArchiveItem(
          archivePath: cb7,
          mokuroSidecarPath: p.join(root, 'vol4.cb7.mokuro'),
        ),
        ScanMangaArchiveItem(archivePath: pdf),
      ]);
      expect(plan.mangas.map((ScanMangaItem m) => m.mokuroPath), <String>[
        p.join(root, 'vol5.mokuro'),
      ]);
    });

    test('与压缩包卷同目录的散图（封面）不再计划成一卷裸图', () {
      final String root = p.join('lib', 'Veil');
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file(p.join(root, 'cover.jpg')),
        _file(p.join(root, 'Veil (1).cbz')),
        _file(p.join(root, 'Veil (2).cbz')),
      ], mangaRootPath: root);

      expect(plan.mangaArchives, hasLength(2));
      expect(plan.mangaFolders, isEmpty, reason: '只有一张封面的「漫画」是垃圾条目');
    });

    test('纯页图扫描根本身作为一卷', () {
      final String root = p.join('library', 'volume-01');
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file(p.join(root, '001.jpg')),
        _file(p.join(root, 'chapter', '002.png')),
      ], mangaRootPath: root);

      expect(plan.mangaFolders, <ScanMangaFolderItem>[
        ScanMangaFolderItem(folderPath: root),
      ]);
    });

    test('选择页图卷的上级目录时，每个直接子目录各计划成一本', () {
      final String root = p.join('library', 'series');
      final String volume1 = p.join(root, 'volume-01');
      final String volume2 = p.join(root, 'volume-02');
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file(p.join(volume2, 'images', '001.webp')),
        _file(p.join(volume1, '001.jpg')),
        _file(p.join(volume1, 'notes.txt')),
      ], mangaRootPath: root);

      expect(
        plan.mangaFolders.map((ScanMangaFolderItem i) => i.folderPath),
        <String>[volume1, volume2],
      );
    });

    test('mokuro 所在目录树的页图不再重复计划成裸图卷', () {
      final String root = p.join('library', 'series');
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file(p.join(root, 'volume-01.mokuro')),
        _file(p.join(root, 'images', '001.jpg')),
      ], mangaRootPath: root);

      expect(plan.mangas, hasLength(1));
      expect(plan.mangaFolders, isEmpty);
    });

    // TODO-1237: .m3u8/.m3u manifests classify as PLAYLISTS (multi-episode),
    // reusing the drag-drop kDragPlaylistExtensions whitelist. They must NOT be
    // silently ignored (the reported bug) nor mis-classified as single videos.
    test('m3u8 / m3u manifests classify as playlists, not videos', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/series.m3u8'),
        _file('/lib/other.m3u'),
        _file('/lib/movie.mp4'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      expect(
        plan.playlists.map((ScanPlaylistItem i) => i.playlistPath).toList(),
        <String>['/lib/series.m3u8', '/lib/other.m3u'],
        reason: 'both m3u8 and m3u land in playlists',
      );
      // The single .mp4 stays a video; the manifests are not double-counted.
      expect(
        plan.videos.map((ScanVideoItem i) => i.videoPath).toList(),
        <String>['/lib/movie.mp4'],
      );
    });

    // TODO-946: a book with a same-stem sidecar subtitle AND audio becomes an
    // audiobook item (subtitle = alignment source, audio attached).
    test('EPUB + same-stem srt + mp3 -> audiobook book item', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/book.srt'),
        _file('/lib/book.mp3'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      expect(plan.books, hasLength(1));
      final ScanBookItem b = plan.books.single;
      expect(b.bookPath, '/lib/book.epub');
      expect(b.subtitlePath, '/lib/book.srt');
      expect(b.audioPaths, <String>['/lib/book.mp3']);
      expect(b.isAudiobook, isTrue);
    });

    test('EPUB + srt but no audio -> plain book (not audiobook)', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/book.srt'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      final ScanBookItem b = plan.books.single;
      expect(b.subtitlePath, '/lib/book.srt');
      expect(b.audioPaths, isEmpty);
      expect(
        b.isAudiobook,
        isFalse,
        reason: 'audio is required to import as an audiobook',
      );
    });

    test('EPUB + mp3 but no subtitle -> plain book (audio needs subtitle)', () {
      final List<SourceFileEntry> files = <SourceFileEntry>[
        _file('/lib/book.epub'),
        _file('/lib/book.mp3'),
      ];
      final ScanPlan plan = planScanFromFileList(files);
      final ScanBookItem b = plan.books.single;
      expect(b.subtitlePath, isNull);
      // Audio is collected, but without a subtitle it cannot align -> plain EPUB.
      expect(
        b.isAudiobook,
        isFalse,
        reason: 'audio must be paired with a subtitle (sidecar semantics)',
      );
    });

    test(
      'multi-part audio (book + book 01 / book-02) attaches to the book',
      () {
        final List<SourceFileEntry> files = <SourceFileEntry>[
          _file('/lib/book.epub'),
          _file('/lib/book.srt'),
          _file('/lib/book 01.mp3'),
          _file('/lib/book-02.mp3'),
        ];
        final ScanPlan plan = planScanFromFileList(files);
        final ScanBookItem b = plan.books.single;
        expect(b.audioPaths, hasLength(2));
        expect(b.isAudiobook, isTrue);
      },
    );
  });

  group('sourceId backfill is opt-in (backward compatible)', () {
    test('upsertVideoBook without sourceId leaves the column NULL', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);

      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/manual'),
          title: const Value('Manual'),
          videoPath: Value(rootRegistry.toStored('/m/manual.mp4')),
          importedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );

      final VideoBookRow? row = await repo.getByBookUid('video/manual');
      expect(row, isNotNull);
      expect(row!.sourceId, isNull);
    });

    test('upsertVideoBook with sourceId backfills the column', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Vids',
          mediaKind: 'video',
          rootPath: '/srv/vids',
          createdAt: 1000,
        ),
      );

      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/scanned'),
          title: const Value('Scanned'),
          videoPath: Value(rootRegistry.toStored('/srv/vids/scanned.mp4')),
          importedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ).copyWith(sourceId: Value<int?>(sid)),
      );

      final VideoBookRow? row = await repo.getByBookUid('video/scanned');
      expect(row!.sourceId, sid);
    });
  });

  group('SourceLibraryScanner.scan (real temp dir)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m1b_scanner_');
    });
    tearDown(() {
      try {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    // Tz04dfBf2f：扫描根不存在 / 读不到（iOS 沙盒外未授权路径、盘没挂上）时以前
    // listFiles 回空列表，来源记成「0 个媒体、无错误」，用户看不出是读不到。
    for (final String kind in <String>['book', 'video', 'manga']) {
      test(
        '$kind source: unreadable root records lastScanError, not 0 silently',
        () async {
          final FushiDatabase db = _memDb();
          addTearDown(db.close);
          final String missing = p.join(tmp.path, 'not-mounted');
          final int sid = await db.insertMediaSource(
            MediaSourcesCompanion.insert(
              label: 'Gone',
              mediaKind: kind,
              rootPath: missing,
              createdAt: 1000,
            ),
          );
          final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

          final SourceScanSummary summary = await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source);

          expect(summary.succeeded, isFalse);
          expect(summary.importedMediaCount, 0);
          final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
          expect(after.lastScanError, contains('not accessible'));
          expect(after.lastScanError, contains(missing));
        },
      );
    }

    test(
      'video source rescan with no audio left still reconciles: the music '
      'source it registered for a deleted folder is retired (v145)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        Directory(p.join(tmp.path, 'Show')).createSync();
        File(p.join(tmp.path, 'Show', 'ep01.mp4')).writeAsStringSync('fake');
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        // 以前扫到的广播剧目录（已被用户删掉）自动登记的音乐来源。
        final int auto = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Drama CD',
            mediaKind: 'music',
            rootPath: normalizeSourceRootPath(
              p.join(tmp.path, 'Drama CD'),
              transport: 'local',
            ),
            createdAt: 1000,
            autoOwnerSourceId: Value<int?>(sid),
          ),
        );
        final List<Set<int>> retired = <Set<int>>[];

        final SourceScanSummary summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
          musicAudioIntake: MusicAudioIntake(
            db,
            retireSources: (Set<int> ids) async => retired.add(ids),
          ),
        ).scan((await db.getMediaSourceById(sid))!);

        expect(summary.error, isNull);
        expect(retired, <Set<int>>[
          <int>{auto},
        ]);
      },
    );

    test('video source: pure audio goes to the music library, not the video '
        'library (QAondMh4M5)', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      Directory(p.join(tmp.path, 'Show')).createSync();
      Directory(
        p.join(tmp.path, 'Drama CD', 'Disc 1'),
      ).createSync(recursive: true);
      File(p.join(tmp.path, 'Show', 'ep01.mp4')).writeAsStringSync('fake');
      File(p.join(tmp.path, 'Show', 'ep01.flac')).writeAsStringSync('fake');
      File(
        p.join(tmp.path, 'Drama CD', 'Disc 1', '01.flac'),
      ).writeAsStringSync('fake');
      File(p.join(tmp.path, 'Drama CD', '02.mp3')).writeAsStringSync('fake');
      // BUG-6425：抓轨清单不应让整张 CD 被当作视频的外挂音轨。
      File(
        p.join(tmp.path, 'Drama CD', 'Disc 1', 'CD.m3u'),
      ).writeAsStringSync('01.flac\n../02.mp3\n');
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Vids',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final List<({String rootPath, bool recursive})> registered =
          <({String rootPath, bool recursive})>[];
      await db.setPref('music_adopt_discovered', 'always');

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
        musicAudioIntake: MusicAudioIntake(
          db,
          registerSource:
              ({
                required String rootPath,
                required bool recursive,
                required int ownerSourceId,
              }) async {
                registered.add((rootPath: rootPath, recursive: recursive));
                return null;
              },
        ),
      ).scan((await db.getMediaSourceById(sid))!);

      expect(summary.error, isNull);
      final List<VideoBookRow> videos = await VideoBookRepository(db).listAll();
      expect(
        videos.map(
          (VideoBookRow v) => rootRegistry.resolveNullable(v.videoPath),
        ),
        <String>[p.join(tmp.path, 'Show', 'ep01.mp4')],
        reason: 'no audio file becomes a video row',
      );
      // 广播剧目录整棵登记成一个递归音乐来源；与视频同目录的 ep01.flac（外挂音轨）不收。
      expect(registered, <({String rootPath, bool recursive})>[
        (rootPath: p.join(tmp.path, 'Drama CD'), recursive: true),
      ]);
    });

    test(
      'video source: inserts videos with sourceId + cues + scan result',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);

        // movie.mp4 + same-stem movie.srt -> one video with parsed cues.
        File(p.join(tmp.path, 'movie.mp4')).writeAsStringSync('fake-mp4');
        File(p.join(tmp.path, 'movie.srt')).writeAsStringSync(_srt);

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        final SourceScanSummary summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);

        final List<VideoBookRow> videos = await repo.listAll();
        expect(videos, hasLength(1));
        expect(
          videos.single.sourceId,
          sid,
          reason: 'scanned video must be backfilled with its source id',
        );
        expect(
          rootRegistry.resolveNullable(videos.single.videoPath),
          p.join(tmp.path, 'movie.mp4'),
        );
        expect(
          localSubtitleSourceText(videos.single.subtitleSource),
          p.join(tmp.path, 'movie.srt'),
        );
        // Sidecar srt was parsed into cues.
        final List<AudioCueRow> cues = await db.getCuesForBook(
          videos.single.bookUid,
        );
        expect(cues, isNotEmpty);

        // Scan result written back.
        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(after.mediaCount, 1);
        expect(after.lastScannedAt, isNotNull);
        expect(after.lastScanError, isNull);
        expect(summary.sourceId, sid);
        expect(summary.succeeded, isTrue);
        expect(
          summary.discoveredPaths,
          contains(p.join(tmp.path, 'movie.mp4')),
        );
        expect(summary.createdVideoUids, <String>[videos.single.bookUid]);
        expect(summary.reusedVideoUids, isEmpty);
        expect(summary.createdCollectionIds, isEmpty);
      },
    );

    test('video source of only an album folder: no video rows, the source root '
        'becomes one music source (QAondMh4M5)', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);

      final Directory album = Directory(p.join(tmp.path, 'OST Vol.1 (2010)'))
        ..createSync();
      File(
        p.join(album.path, '01 - One more tea.flac'),
      ).writeAsStringSync('fake-flac');
      File(
        p.join(album.path, '02 - Tostada.flac'),
      ).writeAsStringSync('fake-flac');
      File(p.join(album.path, 'cover.jpg')).writeAsStringSync('not-a-video');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Music',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      final List<({String rootPath, bool recursive})> registered =
          <({String rootPath, bool recursive})>[];
      await db.setPref('music_adopt_discovered', 'always');

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
        musicAudioIntake: MusicAudioIntake(
          db,
          registerSource:
              ({
                required String rootPath,
                required bool recursive,
                required int ownerSourceId,
              }) async {
                registered.add((rootPath: rootPath, recursive: recursive));
                return null;
              },
        ),
      ).scan(source);

      expect(await repo.listAll(), isEmpty);
      expect(summary.succeeded, isTrue);
      expect(
        summary.discoveredPaths,
        isNot(contains(p.join(album.path, '01 - One more tea.flac'))),
      );
      expect(registered, <({String rootPath, bool recursive})>[
        (rootPath: p.normalize(tmp.path), recursive: true),
      ]);
    });

    test(
      'maintenance lease blocks the real video scanner before any IO',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);
        File(p.join(tmp.path, 'blocked.mp4')).writeAsStringSync('fake-mp4');
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Blocked videos',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
        final VideoScrapeOperationLease lease =
            VideoScrapeOperationGate.tryEnterMaintenance()!;
        addTearDown(lease.release);

        final SourceScanSummary summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);

        expect(summary.succeeded, isFalse);
        // 类型化原因给程序认，`error` 是本地化文案（测试里是基准语言）。
        expect(summary.blocked, SourceScanBlock.videoScrapeMaintenance);
        expect(summary.error, isNotEmpty);
        expect(summary.error, isNot(contains('正在清理')));
        expect(summary.discoveredPaths, isEmpty);
        expect(await repo.listAll(), isEmpty);
        expect(await db.getAllVideoMetadataWorks(), isEmpty);
      },
    );

    test('nested episodic videos form one additive, stable playlist', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);
      final Directory season = Directory(p.join(tmp.path, 'nested', 'season1'))
        ..createSync(recursive: true);
      final File episode1 = File(p.join(season.path, 'Show S01E01.mkv'))
        ..writeAsBytesSync(<int>[0]);
      File(p.join(season.path, 'Show S01E02.mkv')).writeAsBytesSync(<int>[0]);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Shows',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      final SourceScanSummary firstSummary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);
      expect(await repo.listAll(), hasLength(2));
      final List<MediaCollectionRow> firstCollections = await db
          .getAllMediaCollections();
      expect(firstCollections, hasLength(1));
      final int collectionId = firstCollections.single.id;
      expect(firstCollections.single.name, 'Show');
      expect(firstSummary.createdVideoUids, hasLength(2));
      expect(firstSummary.createdCollectionIds, <int>[collectionId]);
      final List<String> firstTitles = <String>[];
      for (final MediaCollectionItemRow member in await db.getCollectionItems(
        collectionId,
      )) {
        firstTitles.add((await repo.getByBookUid(member.entryKey))!.title);
      }
      expect(firstTitles, <String>['Show S01E01', 'Show S01E02']);

      // 加 E03 只扩展既有合集；随后磁盘暂缺 E01 也不删除旧行或解绑旧成员。
      File(p.join(season.path, 'Show S01E03.mkv')).writeAsBytesSync(<int>[0]);
      source = (await db.getMediaSourceById(sid))!;
      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      expect(await repo.listAll(), hasLength(3));
      expect(await db.getAllMediaCollections(), hasLength(1));
      expect(await db.getCollectionItems(collectionId), hasLength(3));
      expect((await db.getMediaSourceById(sid))!.mediaCount, 1);

      episode1.deleteSync();
      source = (await db.getMediaSourceById(sid))!;
      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      expect(await repo.listAll(), hasLength(3), reason: '暂缺磁盘文件不得破坏观看进度与用户资料');
      final List<MediaCollectionItemRow> members = await db.getCollectionItems(
        collectionId,
      );
      expect(members, hasLength(3), reason: '暂缺旧分集仍保留合集成员关系');
      final List<String> titles = <String>[];
      for (final MediaCollectionItemRow member in members) {
        titles.add((await repo.getByBookUid(member.entryKey))!.title);
      }
      expect(titles, <String>['Show S01E01', 'Show S01E02', 'Show S01E03']);
      expect((await db.getMediaSourceById(sid))!.mediaCount, 0);
      for (final VideoBookRow row in await repo.listAll()) {
        expect(row.sourceId, sid);
      }
    });

    testWidgets('book source: imports EPUB with sourceId + scan result', (
      WidgetTester tester,
    ) async {
      final Directory pp = Directory.systemTemp.createTempSync(
        'm1b_scanner_pp_',
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        try {
          if (pp.existsSync()) pp.deleteSync(recursive: true);
        } catch (_) {}
      });

      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      _writeEpub(p.join(tmp.path, 'novel.epub'), 'ScannerNovel');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      // EpubImporter.importFromPath runs on a real isolate (compute); drive it
      // inside runAsync so the real event loop progresses.
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'ScannerNovel');
      expect(
        books.single.sourceId,
        sid,
        reason: 'scanned book must be backfilled with its source id',
      );

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1);
      expect(after.lastScannedAt, isNotNull);
      expect(after.lastScanError, isNull);
    });
  });

  // ── BUG-443: folder-scan book dedup (no silent X (2) re-import) ──────
  // Manual single-file import asks / auto-suffixes; a batch folder scan must NOT
  // re-import an already-imported same-title book as "X (2)". _importBooks passes
  // DuplicatePolicy.skip() -> EpubImporter throws DuplicateImportCancelledException on
  // a sanitizeTtuFilename key collision, which the scanner catches and skips.
  group('SourceLibraryScanner.scan book dedup (BUG-443)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('bug443_scan_');
      pp = Directory.systemTemp.createTempSync('bug443_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      // EpubStorage caches the base dir in a process-global static; pin it to
      // this test's pp so a prior test's (now-deleted) cached base can't leak.
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('re-scanning an already-imported title imports no duplicate', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      _writeEpub(p.join(tmp.path, 'dup.epub'), 'DupNovel');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      // First scan imports the book.
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      expect(await db.getAllEpubBooks(), hasLength(1));

      // Second scan of the SAME folder must NOT import a second copy / "X (2)".
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(
        books,
        hasLength(1),
        reason: 'folder re-scan must dedup by title key, not create X (2)',
      );
      expect(books.single.title, 'DupNovel');
      expect(
        books.where((EpubBookRow b) => b.title.contains('(2)')),
        isEmpty,
        reason: 'no silent X (2) duplicate from folder scan',
      );
      // mediaCount reflects only the newly-inserted (0 on the dedup re-scan).
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(
        after.mediaCount,
        0,
        reason: 'second scan inserted nothing (all duplicates skipped)',
      );
      expect(after.lastScanError, isNull);
    });

    testWidgets('a new title still imports while the duplicate is skipped', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // Pre-import "DupNovel" manually.
      _writeEpub(p.join(tmp.path, 'dup.epub'), 'DupNovel');
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      expect(await db.getAllEpubBooks(), hasLength(1));

      // Add a brand-new book to the folder, re-scan.
      _writeEpub(p.join(tmp.path, 'fresh.epub'), 'FreshNovel');
      source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(
        books,
        hasLength(2),
        reason: 'new title imports; duplicate skipped',
      );
      expect(books.map((EpubBookRow b) => b.title).toSet(), <String>{
        'DupNovel',
        'FreshNovel',
      });
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(
        after.mediaCount,
        1,
        reason: 'only the one new book counted on the second scan',
      );
    });

    testWidgets('two same-title EPUBs in one scan import only one', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // Two different filenames but the SAME embedded title -> same identity key.
      _writeEpub(p.join(tmp.path, 'a.epub'), 'SameTitle');
      _writeEpub(p.join(tmp.path, 'b.epub'), 'SameTitle');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(
        books,
        hasLength(1),
        reason: 'same-batch duplicate title imports once, no X (2)',
      );
      expect(books.single.title, 'SameTitle');
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1);
    });

    // novel-6：重扫时已入库的书此前每本都整本解压、解析、计数后才因重名丢弃。下面三条
    // 用「只有真去开包才会失败」的书文件钉住「不再开包」：没有这次修复时导入器解析
    // 坏包 → 逐本失败汇总进 lastScanError。
    testWidgets('novel-6 重扫：索引命中且内容指纹没变 → 不再开包（坏包也不报错）', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'known.epub');
      _writeEpub(path, 'KnownNovel');
      final DateTime fixed = DateTime(2020, 1, 1, 12);
      File(path).setLastModifiedSync(fixed);
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      final List<EpubBookRow> first = await db.getAllEpubBooks();
      expect(first, hasLength(1));
      final SourceEntryIndex index = await SourceEntryIndex.load(
        db,
        sid,
        SourceLibraryKind.book,
      );
      expect(index.uidOf('known.epub'), first.single.uid);
      expect(index.signatureOf('known.epub'), isNotNull);

      // 同样长度的垃圾字节 + 原修改时刻：指纹不变。真去开包必然失败。
      final int length = File(path).lengthSync();
      File(path).writeAsBytesSync(List<int>.filled(length, 0x41));
      File(path).setLastModifiedSync(fixed);
      source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull, reason: '已入库的书不应再被开包解析');
      expect(after.mediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(1));
    });

    testWidgets('novel-6 同路径的原件指纹和书名同时变化 → 只标记，仍指向原书', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'slot.epub');
      _writeEpub(path, 'FirstNovel');
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      final EpubBookRow before = (await db.getAllEpubBooks()).single;
      _writeEpub(path, 'SecondNovelWithALongerTitle');
      File(path).setLastModifiedSync(DateTime(2021, 6, 1));
      source = (await db.getMediaSourceById(sid))!;
      final SourceScanSummary summary = (await tester.runAsync(
        () => SourceLibraryScanner(db, transcribeAudiobook: null).scan(source),
      ))!;
      expect(summary.error, isNull);
      expect(summary.sourceChangedBookCount, 1);
      final EpubBookRow after = (await db.getAllEpubBooks()).single;
      expect(after.uid, before.uid);
      expect(after.title, 'FirstNovel');
      final SourceEntryIndex index = await SourceEntryIndex.load(
        db,
        sid,
        SourceLibraryKind.book,
      );
      expect(index.uidOf('slot.epub'), before.uid);
      expect(index.isChanged('slot.epub'), isTrue);
    });

    testWidgets('novel-6 标题预判：dc:title / 回退文件名撞上库里的书 → 不开包按重复跳过', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      // 库里已有手动导入的两本书（无来源）。
      for (final String title in <String>['TakenNovel', 'TakenNovel2']) {
        final String manual = p.join(pp.path, '$title-manual.epub');
        _writeEpub(manual, title);
        await tester.runAsync(() async {
          await EpubImporter.importFromPath(
            db: db,
            filePath: manual,
            fileName: '$title-manual.epub',
          );
        });
      }
      // 来源里的书只有 OPF 元数据、没有任何可读章节：真去解析必然失败。
      _writeOpfOnlyEpub(p.join(tmp.path, 'taken.epub'), title: 'TakenNovel');
      // 没写 dc:title：导入器回退文件名，预判同口径。
      _writeOpfOnlyEpub(p.join(tmp.path, 'TakenNovel2.epub'));
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull, reason: '撞名的书不应被开包解析');
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(2));
      expect(
        books.every((EpubBookRow b) => b.sourceId == null),
        isTrue,
        reason: '手动导入的同名书不被来源认领',
      );
      expect(
        (await SourceEntryIndex.load(db, sid, SourceLibraryKind.book)).isEmpty,
        isTrue,
        reason: '别处来的同名书不进本来源的索引',
      );
    });
  });

  // ── TODO-1237: video-source folder scan imports m3u8/m3u playlists ─────
  // A .m3u8 manifest sitting in a scanned video source folder must import as a
  // PLAYLIST VideoBook (playlistJson carrying the parsed episodes), NOT be
  // ignored (the reported bug) and NOT be mis-imported as a single video.
  // Reuses parseM3u8 + VideoLibraryIntake, the same persistence as the manual
  // "playlist" button and the drag-drop importNewPlaylist path.
  group('SourceLibraryScanner.scan video playlist (TODO-1237)', () {
    late Directory root;
    late Directory tmp;
    setUp(() {
      root = Directory.systemTemp.createTempSync('todo1237_scan_');
      tmp = Directory(p.join(root.path, 'lists'))..createSync();
    });
    tearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 真文件放到扫描目录外，确保只有清单会把它们带入视频库。
    void episodes(Directory dir) {
      for (final String name in <String>['ep1.mp4', 'ep2.mp4']) {
        File(p.join(dir.path, name)).writeAsStringSync(name);
      }
    }

    test('BUG-6425 首导和重扫只新增可用视频，文件恢复后按原名补入', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);
      final File list = File(p.join(tmp.path, 'list.m3u8'));
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Playlist',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      Future<void> scan() async {
        final SourceScanSummary result = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);
        expect(result.error, isNull);
      }

      File(p.join(root.path, 'track.FLAC')).writeAsStringSync('audio');
      list.writeAsStringSync('../missing.mkv\n../track.FLAC\n');
      await scan();
      expect(await repo.listAll(), isEmpty);
      expect(await db.getAllMediaCollections(), isEmpty);
      expect(await db.getRecentActivityEvents(limit: 10), isEmpty);

      episodes(root);
      list.writeAsStringSync(
        '#EXTM3U\n../missing.mkv\n../track.FLAC\n#EXTINF:-1,First\n../ep1.mp4\n',
      );
      await scan();
      final MediaCollectionRow collection =
          (await db.getAllMediaCollections()).single;
      final VideoBookRow first = (await repo.listAll()).single;
      expect(first.title, 'First');
      Future<List<String>> members() async => (await db.getCollectionItems(
        collection.id,
      )).map((MediaCollectionItemRow r) => r.entryKey).toList();
      expect(await members(), <String>[first.bookUid]);

      list.writeAsStringSync(
        '../ep1.mp4\n../ep2.mp4\n../missing.mkv\n../track.FLAC\n',
      );
      await scan();
      expect(await members(), <String>[first.bookUid, 'video/ep2']);
      expect(await repo.listAll(), hasLength(2));

      final File recovered = File(p.join(root.path, 'missing.mkv'));
      recovered.writeAsStringSync('recovered');
      await scan();
      await scan();
      expect(await members(), <String>[
        first.bookUid,
        'video/ep2',
        'video/missing',
      ]);
      expect(await repo.listAll(), hasLength(3));
      expect(await db.getRecentActivityEvents(limit: 10), hasLength(1));
    });

    test('m3u8 manifest imports as N per-episode rows + a playlist collection '
        '(统一合集 Phase 2)', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);

      // A 2-episode m3u8; relative paths resolve against the manifest's dir.
      episodes(root);
      File(p.join(tmp.path, 'series.m3u8')).writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
../ep1.mp4
#EXTINF:-1,Episode 2
../ep2.mp4
''');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Vids',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

      // 拆集：2 条独立 per-episode VideoBooks 行（uid=video/<集文件名>），各自 videoPath，
      // 都不再写 playlistJson，都回填 sourceId。
      final List<VideoBookRow> videos = await repo.listAll();
      expect(videos, hasLength(2), reason: '2 集拆成 2 条独立 VideoBooks 行');
      final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
        for (final VideoBookRow r in videos) r.bookUid: r,
      };
      expect(byUid.keys.toSet(), <String>{'video/ep1', 'video/ep2'});
      for (final VideoBookRow r in videos) {
        expect(r.sourceId, sid, reason: 'scanned episodes backfilled sourceId');
        expect(r.playlistJson, isNull, reason: '拆集后不再写 playlistJson');
      }
      expect(
        rootRegistry.resolveNullable(byUid['video/ep1']!.videoPath),
        p.normalize(p.join(root.path, 'ep1.mp4')),
      );

      // playlist 合集：type=playlist，名=m3u8 basename，成员按序 = 各集 uid。
      final List<MediaCollectionRow> collections = await db
          .getAllMediaCollections();
      expect(collections, hasLength(1));
      final MediaCollectionRow playlist = collections.single;
      expect(playlist.collectionType, 'playlist');
      expect(playlist.name, 'series');
      final List<MediaCollectionItemRow> members = await db.getCollectionItems(
        playlist.id,
      );
      expect(
        members.map((MediaCollectionItemRow m) => m.entryKey).toList(),
        <String>['video/ep1', 'video/ep2'],
      );

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1, reason: '1 个 playlist 合集导入');
      expect(after.lastScanError, isNull);

      // BUG-1351：扫描首导的新 playlist 合集要落 1 条 added 活动事件（整本一条，
      // title=合集名、mediaKey=首集 uid），喂首页 Activity 时间轴。
      final List<ActivityEventRow> events = await db.getRecentActivityEvents(
        limit: 10,
      );
      expect(events, hasLength(1), reason: '首导 1 个 playlist 合集 = 1 条 added 事件');
      expect(events.single.eventType, 'added');
      expect(events.single.mediaType, 'video');
      expect(events.single.title, 'series');
      expect(events.single.mediaKey, 'video/ep1');
    });

    test('BUG-1739 已删除的 m3u8 playlist 合集重扫不复活', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      episodes(root);
      File(p.join(tmp.path, 'series.m3u8')).writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
../ep1.mp4
#EXTINF:-1,Episode 2
../ep2.mp4
''');
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Vids',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      final MediaCollectionRow playlist =
          (await db.getAllMediaCollections()).single;

      // 用户删除合集后清单文件仍留在扫描根：重扫必须尊重删除墓碑，不得由
      // admitSplitPlaylist 的 createMediaCollection 把删除静默撤销。
      await db.deleteMediaCollection(playlist.id);
      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      expect(
        await db.getAllMediaCollections(),
        isEmpty,
        reason: '重扫不得复活用户删除的 playlist 合集',
      );
    });

    test('实体分集同时被同名 m3u8 引用时复用路径，不建重复视频或合集', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);
      File(p.join(tmp.path, 'Show S01E01.mkv')).writeAsBytesSync(<int>[0]);
      File(p.join(tmp.path, 'Show S01E02.mkv')).writeAsBytesSync(<int>[0]);
      File(p.join(tmp.path, 'Show.m3u8')).writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
Show S01E01.mkv
#EXTINF:-1,Episode 2
Show S01E02.mkv
''');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Shows',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

      expect(
        await repo.listAll(),
        hasLength(2),
        reason: '清单必须复用文件夹扫描已入库的同物理路径',
      );
      final List<MediaCollectionRow> collections = await db
          .getAllMediaCollections();
      expect(collections, hasLength(1));
      expect(collections.single.name, 'Show');
      expect(await db.getCollectionItems(collections.single.id), hasLength(2));
    });

    test(
      'empty / comment-only m3u8 imports nothing (skipped, no error)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);

        // Only the header -> parseM3u8 yields no entries -> nothing inserted.
        File(p.join(tmp.path, 'empty.m3u8')).writeAsStringSync('''
#EXTM3U
''');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

        expect(
          await repo.listAll(),
          isEmpty,
          reason: 'an empty manifest must not create an orphan VideoBook',
        );
        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(after.mediaCount, 0);
        expect(after.lastScanError, isNull);
      },
    );

    // TODO-1237 ②: re-scanning the same video folder must NOT create `X (2)`
    // duplicates — already-imported single videos are skipped (path dedup),
    // mirroring _importBooks' skip policy (BUG-443).
    test(
      're-scan skips already-imported single videos (no X (2) dup)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);

        // Two standalone videos (empty files: cover extraction just yields null,
        // dedup is path-based, not content-based).
        File(p.join(tmp.path, 'A.mp4')).writeAsBytesSync(<int>[0]);
        File(p.join(tmp.path, 'B.mkv')).writeAsBytesSync(<int>[0]);

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        expect(await repo.listAll(), hasLength(2));

        // Second scan of the unchanged folder: every file already imported.
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        final List<VideoBookRow> after = await repo.listAll();
        expect(
          after,
          hasLength(2),
          reason: 're-scan must import nothing new (dedup), not X (2) rows',
        );
        expect(
          after.map((VideoBookRow r) => r.bookUid).toSet(),
          hasLength(2),
          reason: 'no suffixed duplicate book_uid',
        );
        final SourceLibraryRow afterSrc = (await db.getMediaSourceById(sid))!;
        expect(
          afterSrc.mediaCount,
          0,
          reason: 'second scan reports 0 newly-imported media',
        );

        // BUG-1351 边界：散装单视频扫描保持静默（首扫可达数百文件，逐条 emit 才是
        // 刷屏）——added 活动事件只给 playlist 合集首导。
        expect(
          await db.getRecentActivityEvents(limit: 10),
          isEmpty,
          reason: '散装文件扫描不 emit added 事件',
        );
      },
    );

    // TODO-1237 ②: re-scanning a folder whose only manifest is a playlist must
    // not duplicate the playlist VideoBook either.
    test(
      're-scan skips already-imported m3u8 playlist (no duplicate)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);

        episodes(root);
        File(p.join(tmp.path, 'series.m3u8')).writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
../ep1.mp4
#EXTINF:-1,Episode 2
../ep2.mp4
''');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        expect(await repo.listAll(), hasLength(2)); // 2 集拆成 2 行

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        expect(
          await repo.listAll(),
          hasLength(2),
          reason: 're-scan must not duplicate the split episode rows',
        );
        // 同名 playlist 合集仍只有一个（未重复建）。
        expect(
          (await db.getAllMediaCollections()).where(
            (MediaCollectionRow c) => c.collectionType == 'playlist',
          ),
          hasLength(1),
        );
        final SourceLibraryRow afterSrc = (await db.getMediaSourceById(sid))!;
        expect(
          afterSrc.mediaCount,
          0,
          reason: 'second scan reports 0 newly-imported playlists',
        );

        // BUG-1351：重扫走 reconcile 分支，不重复 emit added 事件——仍只有首导那 1 条。
        expect(
          await db.getRecentActivityEvents(limit: 10),
          hasLength(1),
          reason: '重扫不重复记 added 活动事件',
        );
      },
    );

    // TODO-1237 ②: the user's real bug — a manifest whose EPISODE PATHS change
    // between scans (they edited relative paths into absolute ones) must still
    // dedup by the STABLE m3u8 identity, NOT by the volatile first-episode path.
    // The old first-episode-path key produced an `X (2)` duplicate here.
    test(
      're-scan after manifest episode paths change: identity dedup, no X (2)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);

        final Directory original = Directory(p.join(root.path, 'sub_a'))
          ..createSync();
        episodes(original);
        final File manifest = File(p.join(tmp.path, 'series.m3u8'));
        manifest.writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
../sub_a/ep1.mp4
#EXTINF:-1,Episode 2
../sub_a/ep2.mp4
''');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Vids',
            mediaKind: 'video',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        final List<VideoBookRow> first = await repo.listAll();
        expect(first, hasLength(2)); // 2 集拆成 2 行
        final Map<String, String> firstPathByUid = <String, String>{
          for (final VideoBookRow r in first)
            r.bookUid: rootRegistry.localPathOrEmpty(r.videoPath),
        };

        for (final File file in original.listSync().whereType<File>()) {
          file.deleteSync();
        }
        // The user edits the manifest so every episode path differs (here a
        // different subdirectory), changing the resolved first-episode path. The
        // playlist collection identity (its basename-derived name) is unchanged.
        manifest.writeAsStringSync('''
#EXTM3U
#EXTINF:-1,Episode 1
../sub_b/ep1.mp4
#EXTINF:-1,Episode 2
../sub_b/ep2.mp4
''');

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        final List<VideoBookRow> after = await repo.listAll();
        expect(
          after,
          hasLength(2),
          reason:
              'name dedup: same m3u8 basename => skip even though episode '
              'paths changed (a path-only key would make X (2) duplicates)',
        );
        expect(
          after.where((VideoBookRow r) => r.bookUid.contains('(2)')),
          isEmpty,
          reason: 'no suffixed duplicate book_uid',
        );
        // The surviving rows are the ORIGINAL import (skip, not overwrite): paths
        // still point at sub_a, not the edited sub_b.
        expect(
          <String, String>{
            for (final VideoBookRow r in after)
              r.bookUid: rootRegistry.localPathOrEmpty(r.videoPath),
          },
          firstPathByUid,
          reason: 're-scan skips (does not rewrite) the already-imported rows',
        );
        final SourceLibraryRow afterSrc = (await db.getMediaSourceById(sid))!;
        expect(
          afterSrc.mediaCount,
          0,
          reason: 'second scan imported nothing new',
        );
      },
    );
  });

  // Source guard: _importBooks must keep the BUG-443 dedup wiring so a future
  // edit can't silently drop it and re-introduce X (2) folder-scan duplicates.
  test('source guard: _importBooks requests DuplicatePolicy.skip (BUG-443)', () {
    final String src = File(
      '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart',
    ).readAsStringSync();
    // 旧锚点是 `skipIfExists: true`；三态收敛成单参 DuplicatePolicy 后换成
    // `DuplicatePolicy.skip()`。守的仍是同一件事：批量扫描必须向导入器要「静默跳过」，
    // 而不是加后缀（否则复扫一次就多一批 `X (2)`）。
    expect(
      src.contains('DuplicatePolicy.skip()'),
      isTrue,
      reason: '_importBooks must request silent dedup from the importer',
    );
    expect(
      src.contains('DuplicateImportCancelledException'),
      isTrue,
      reason: '_importBooks must catch+skip the duplicate-cancel signal',
    );
    // TODO-1237 ②: the physical-path re-scan dedup (no X (2) single-video
    // folder-scan duplicates) now lives in the single video intake's path
    // identity (behaviour pinned by packages/fushi_engine/test/media/video/
    // video_library_intake_test.dart). Guard the wiring: the scan admits through
    // the intake with the default path identity, never a Fresh identity.
    expect(
      src.contains('intake.admitLocalFiles('),
      isTrue,
      reason: 'single-video scan must admit local files through the intake',
    );
    expect(
      src.contains('intake.admitRemoteReferences('),
      isTrue,
      reason: 'network sources admit stream-in-place references via the intake',
    );
    expect(
      src.contains('FreshVideoIdentity'),
      isFalse,
      reason: 'a re-scan must reuse already-imported paths, not add new rows',
    );
    // TODO-1237 ② / 统一合集 Phase 2 / BUG-830: _importPlaylists keys on the
    // STABLE playlist COLLECTION name (m3u8 basename). First import splits into
    // per-episode rows + a collection; a re-scan of an ALREADY-imported manifest
    // RECONCILES its members to the current manifest (add/remove diff) instead of
    // suffixing an X (2) duplicate. Guard the name-keyed collection map + the
    // reconcile wiring so a future edit can neither regress to a volatile
    // first-episode-path key nor drop the member-sync that BUG-830 restored.
    expect(
      src.contains('existingPlaylistIds[collectionName]'),
      isTrue,
      reason: 'playlist scan must key dedup by stable collection name',
    );
    expect(
      src.contains('reconcileSplitPlaylist('),
      isTrue,
      reason:
          'a re-scanned existing playlist must reconcile members to the '
          'current manifest (BUG-830), not silently skip',
    );
    expect(
      src.contains('admitSplitPlaylist('),
      isTrue,
      reason: 'playlist scan must split into per-episode rows + a collection',
    );
  });

  // TODO-1284: the duplicate-skip branch must still attach a sidecar srt+audio
  // added after first import. Guard the attach helper wiring so a future edit
  // can't collapse the catch back to a bare skip that drops the new subtitle.
  test('source guard: duplicate-skip attaches sidecar audiobook (TODO-1284)', () {
    final String src = File(
      '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart',
    ).readAsStringSync();
    // 新导入与重复跳过两条分支共用同一个挂载 helper（z398R0ndAw 起不再各写一份）。
    expect(
      src.contains('_attachAudiobook('),
      isTrue,
      reason: 'the duplicate-skip branch must call the sidecar-attach helper',
    );
    expect(
      src.contains('alignAndPersistAudiobook'),
      isTrue,
      reason: 'the attach helper must align+persist the newly-added sidecar',
    );
  });

  // ── TODO-817 M1c T5: subtitle charset detection via copyToLocal ────────────
  // A real Shift-JIS .srt (Japanese cue) must decode correctly. These bytes
  // (こんにちは = 82 b1 82 f1 82 c9 82 bf 82 cd) are INVALID UTF-8, so the
  // scanner's readTextWithEncoding path falls back to the charset detector. If
  // the scanner used fs.readText (plain utf8.decode) instead, decoding would
  // throw, the scan would record lastScanError and parse zero cues -> RED. This
  // guards M1b TODO② (copyToLocal + readTextWithEncoding) from regressing back to
  // a UTF-8-only read. CharsetDetector.autoDecode is a native method channel
  // unavailable in headless flutter test, so we override its platform interface
  // with a Dart fake that decodes the known SJIS fixture. The plugin only runs
  // when installed into fushi_audio's `platformCharsetDecoder` hook (main.dart
  // does this on android / ios), so the test writes it into the hook directly.
  group('SourceLibraryScanner.scan subtitle charset (SJIS)', () {
    late Directory tmp;
    late CharsetDetectorPlatform original;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m1c_sjis_');
      original = CharsetDetectorPlatform.instance;
      CharsetDetectorPlatform.instance = _FakeSjisCharsetDetector();
      // 测试宿主是桌面：`installPlatformCharsetDetector()` 在这里不装插件，
      // 直接把插件实现写进装配点，走替身。
      platformCharsetDecoder = pluginCharsetDecode;
    });
    tearDown(() {
      platformCharsetDecoder = null;
      CharsetDetectorPlatform.instance = original;
      try {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('Shift-JIS subtitle decodes to Japanese cue text', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // SRT with a Japanese cue encoded as Shift-JIS bytes (invalid UTF-8).
      final List<int> sjis = <int>[];
      sjis.addAll('1\n00:00:01,000 --> 00:00:02,000\n'.codeUnits);
      // こんにちは in Shift-JIS / CP932.
      sjis.addAll(<int>[
        0x82,
        0xb1,
        0x82,
        0xf1,
        0x82,
        0xc9,
        0x82,
        0xbf,
        0x82,
        0xcd,
      ]);
      sjis.add(0x0a);
      File(p.join(tmp.path, 'movie.mp4')).writeAsStringSync('fake-mp4');
      File(p.join(tmp.path, 'movie.srt')).writeAsBytesSync(sjis);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Vids',
          mediaKind: 'video',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

      // Scan succeeded (no error) and the SJIS cue decoded to Japanese.
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(
        after.lastScanError,
        isNull,
        reason:
            'SJIS subtitle must decode via readTextWithEncoding fallback, '
            'not throw on a UTF-8-only read',
      );
      final VideoBookRepository repo = VideoBookRepository(db);
      final List<VideoBookRow> videos = await repo.listAll();
      expect(videos, hasLength(1));
      final List<AudioCueRow> cues = await db.getCuesForBook(
        videos.single.bookUid,
      );
      expect(cues, isNotEmpty);
      expect(
        cues.first.cueText,
        contains('こんにちは'),
        reason:
            'cue text must be the decoded Japanese, proving the scanner '
            'routed through readTextWithEncoding (SJIS), not fs.readText',
      );
    });
  });

  // ── TODO-946: manage-sources book scan auto-attaches sibling audio ─────────
  // An EPUB with a same-stem .srt AND .mp3 in the same folder must import as an
  // AUDIOBOOK (paired Audiobooks row + cues + paired SrtBook), not a plain text
  // EPUB. Reuses the non-UI alignAndPersistAudiobook service extracted from the
  // import dialog. An EPUB with no sidecar audio must stay a plain EPUB (no
  // Audiobooks row) — proving the routing is gated on a sibling audio.
  group('SourceLibraryScanner.scan book sidecar audio (TODO-946)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('todo946_scan_');
      pp = Directory.systemTemp.createTempSync('todo946_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('book.epub + book.srt + book.mp3 -> audiobook (cues + SrtBook)', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      _writeEpub(p.join(tmp.path, 'book.epub'), 'AudiobookNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      // A fake mp3: the alignment service only copies the bytes + runs the text
      // matcher; it never decodes the audio, so raw bytes are sufficient.
      File(p.join(tmp.path, 'book.mp3')).writeAsStringSync('fake-mp3-bytes');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      final String bookKey = books.single.bookKey;
      expect(books.single.sourceId, sid);

      // The sibling audio promoted this book to an audiobook.
      final AudiobookRow? ab = await db.getAudiobookByBookKey(bookKey);
      expect(
        ab,
        isNotNull,
        reason: 'sibling srt + mp3 must auto-import as an audiobook',
      );
      expect(
        ab!.audioPathsJson,
        isNotNull,
        reason: 'the sibling audio must be persisted onto the audiobook',
      );

      // Cues parsed from the sidecar srt are stored under the bookKey.
      final List<AudioCueRow> cues = await db.getCuesForBook(bookKey);
      expect(
        cues,
        isNotEmpty,
        reason: 'the sidecar subtitle must be parsed into cues',
      );

      // TODO-894 paired SrtBook row written so sync push can find it.
      final SrtBookRow? srtBook = await db.getSrtBookByBookKey(bookKey);
      expect(
        srtBook,
        isNotNull,
        reason: 'epub-backed audiobook needs a paired srt_books row',
      );

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1);
      expect(after.lastScanError, isNull);
    });

    testWidgets('book.epub with NO sibling audio stays a plain EPUB', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // EPUB + same-stem srt but NO audio -> must stay a plain text EPUB.
      _writeEpub(p.join(tmp.path, 'plain.epub'), 'PlainNovel');
      File(p.join(tmp.path, 'plain.srt')).writeAsStringSync(_srt);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      final AudiobookRow? ab = await db.getAudiobookByBookKey(
        books.single.bookKey,
      );
      expect(
        ab,
        isNull,
        reason: 'no sibling audio -> plain EPUB, no audiobook promotion',
      );
    });
  });

  // ── TODO-1284: re-scan attaches a sidecar srt+audio ADDED after first import ─
  // A book first imported as a plain EPUB (no sibling srt/audio yet) must be
  // promoted to an audiobook on a later re-scan once the same-stem .srt + .mp3
  // appear next to it. Before the fix, _importBooks caught the duplicate-title
  // skip and returned without ever calling alignAndPersistAudiobook, so the
  // newly-added subtitle/audio were silently ignored (the user's report: "这个
  // 刷新应该附加上"). Attach is gated on the book having no audiobook yet, so a
  // repeat re-scan is idempotent and never re-runs the matcher.
  group('SourceLibraryScanner.scan re-scan sidecar attach (TODO-1284)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('todo1284_scan_');
      pp = Directory.systemTemp.createTempSync('todo1284_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'srt+mp3 added after first import -> re-scan promotes to audiobook',
      (WidgetTester tester) async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        // First scan: only the EPUB is present -> imports as a plain text EPUB.
        _writeEpub(p.join(tmp.path, 'book.epub'), 'RescanNovel');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Books',
            mediaKind: 'book',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source);
        });

        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(books, hasLength(1));
        final String bookKey = books.single.bookKey;
        expect(
          await db.getAudiobookByBookKey(bookKey),
          isNull,
          reason: 'no sidecar yet -> plain EPUB after first scan',
        );

        // The user drops a same-stem .srt + .mp3 next to the book, then hits
        // "重新扫描" (re-scan).
        File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
        File(p.join(tmp.path, 'book.mp3')).writeAsStringSync('fake-mp3-bytes');

        source = (await db.getMediaSourceById(sid))!;
        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source);
        });

        // Same book row (no X (2) duplicate), now promoted to an audiobook.
        final List<EpubBookRow> after = await db.getAllEpubBooks();
        expect(
          after,
          hasLength(1),
          reason: 're-scan must not create a duplicate book row',
        );
        final AudiobookRow? ab = await db.getAudiobookByBookKey(bookKey);
        expect(
          ab,
          isNotNull,
          reason:
              're-scan must promote the existing book to an audiobook '
              'once the sidecar srt+audio appear',
        );
        expect(
          ab!.audioPathsJson,
          isNotNull,
          reason: 'the newly-added sibling audio must be persisted',
        );

        final List<AudioCueRow> cues = await db.getCuesForBook(bookKey);
        expect(
          cues,
          isNotEmpty,
          reason: 'the newly-added sidecar subtitle must be parsed into cues',
        );
        final SrtBookRow? srtBook = await db.getSrtBookByBookKey(bookKey);
        expect(
          srtBook,
          isNotNull,
          reason: 'epub-backed audiobook needs a paired srt_books row',
        );

        // Re-scan inserted no NEW book, so mediaCount reflects zero new inserts.
        final SourceLibraryRow scanned = (await db.getMediaSourceById(sid))!;
        expect(
          scanned.mediaCount,
          0,
          reason:
              'attaching an audiobook to an existing book is not a new '
              'media insert',
        );
        expect(scanned.lastScanError, isNull);
      },
    );

    testWidgets('a third re-scan is idempotent (already-attached audiobook)', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // Book + sidecar srt + mp3 all present up front -> first scan already an
      // audiobook. A second scan must stay green and not duplicate anything.
      _writeEpub(p.join(tmp.path, 'book.epub'), 'IdempotentNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      File(p.join(tmp.path, 'book.mp3')).writeAsStringSync('fake-mp3-bytes');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );

      for (int i = 0; i < 2; i++) {
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source);
        });
      }

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(
        books,
        hasLength(1),
        reason: 'repeat scans keep a single book row',
      );
      final AudiobookRow? ab = await db.getAudiobookByBookKey(
        books.single.bookKey,
      );
      expect(ab, isNotNull);
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull);
    });
  });

  // ── 漫画扫描根（mediaKind='manga'）：mokuro / 纯页图目录经 MangaImporter 落库 ──
  // ── 反馈 z398R0ndAw：书架文件夹导入时一并导入有声书音频和字幕 ─────────────
  // R1（同名 sidecar）原样保留；R2 同名子目录（含分碟）、R3 卷号、R4 独卷目录在
  // 规划期配，R5 按 EPUB 元数据标题在导入后统一配；同一份音频被两本书认领时都不配。
  group('planScanFromFileList book ↔ audiobook pairing (z398R0ndAw)', () {
    ScanBookItem bookAt(ScanPlan plan, String path) =>
        plan.books.singleWhere((ScanBookItem b) => b.bookPath == path);

    test('★ 布局 C：X.epub + X/CD1 + X/CD2（分碟同名音轨按碟序）', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/X.epub'),
        _file('/lib/X/CD2/01.mp3'),
        _file('/lib/X/CD1/02.mp3'),
        _file('/lib/X/CD1/01.mp3'),
        _file('/lib/X/X.srt'),
      ]);
      final ScanBookItem b = bookAt(plan, '/lib/X.epub');
      expect(b.audioPaths, <String>[
        '/lib/X/CD1/01.mp3',
        '/lib/X/CD1/02.mp3',
        '/lib/X/CD2/01.mp3',
      ]);
      expect(b.subtitlePath, '/lib/X/X.srt');
      expect(b.isAudiobook, isTrue);
    });

    test('★ 布局 D：独卷目录，音频名对不上书名也全归这本书', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/Book/Book.epub'),
        _file('/lib/Book/track02.mp3'),
        _file('/lib/Book/track01.mp3'),
        _file('/lib/Book/Book.ja.srt'),
      ]);
      final ScanBookItem b = bookAt(plan, '/lib/Book/Book.epub');
      expect(b.audioPaths, <String>[
        '/lib/Book/track01.mp3',
        '/lib/Book/track02.mp3',
      ]);
      expect(b.subtitlePath, '/lib/Book/Book.ja.srt');
      expect(b.isAudiobook, isTrue);
    });

    test('★ 布局 E：多卷书 + 按卷号命名的目录，一卷一份', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/s/Series 1.epub'),
        _file('/s/Series 2.epub'),
        _file('/s/Vol.1/01.mp3'),
        _file('/s/Vol.2/01.mp3'),
        _file('/s/Vol.2/02.mp3'),
      ]);
      expect(bookAt(plan, '/s/Series 1.epub').audioPaths, <String>[
        '/s/Vol.1/01.mp3',
      ]);
      expect(bookAt(plan, '/s/Series 2.epub').audioPaths, <String>[
        '/s/Vol.2/01.mp3',
        '/s/Vol.2/02.mp3',
      ]);
      expect(bookAt(plan, '/s/Series 1.epub').hasAudioWithoutSubtitle, isTrue);
    });

    test('★ 歧义：两本书认领同一份音频 → 都不配，进 ambiguous', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/X.epub'),
        _file('/lib/X/Extra.epub'),
        _file('/lib/X/01.mp3'),
      ]);
      expect(bookAt(plan, '/lib/X.epub').audioPaths, isEmpty);
      expect(bookAt(plan, '/lib/X/Extra.epub').audioPaths, isEmpty);
      expect(plan.ambiguousAudiobookBookPaths, <String>[
        '/lib/X.epub',
        '/lib/X/Extra.epub',
      ]);
    });

    test('回归：布局 A / B（R1）的结果与只跑 R1 时逐字相同', () {
      final List<SourceFileEntry> r1Only = <SourceFileEntry>[
        _file('/lib/a.epub'),
        _file('/lib/a.srt'),
        _file('/lib/a.mp3'),
        _file('/lib/b.epub'),
        _file('/lib/b.srt'),
        _file('/lib/b 01.mp3'),
        _file('/lib/b-02.mp3'),
      ];
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        ...r1Only,
        // 多出的无关音频（不属于任何规则）不改变 R1 的结果。
        _file('/lib/bgm/theme.mp3'),
      ]);
      expect(plan.books, <ScanBookItem>[
        const ScanBookItem(
          bookPath: '/lib/a.epub',
          subtitlePath: '/lib/a.srt',
          audioPaths: <String>['/lib/a.mp3'],
        ),
        const ScanBookItem(
          bookPath: '/lib/b.epub',
          subtitlePath: '/lib/b.srt',
          audioPaths: <String>['/lib/b 01.mp3', '/lib/b-02.mp3'],
        ),
      ]);
      expect(plan.ambiguousAudiobookBookPaths, isEmpty);
    });

    test('回归：PDF 不配；.mp4 不当音频；Book.en.srt 不挂', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/p/doc.pdf'),
        _file('/p/narration.mp3'),
        _file('/v/Book/Book.epub'),
        _file('/v/Book/movie.mp4'),
        _file('/e/Book.epub'),
        _file('/e/Book/01.mp3'),
        _file('/e/Book.en.srt'),
      ]);
      expect(bookAt(plan, '/p/doc.pdf').audioPaths, isEmpty);
      expect(bookAt(plan, '/v/Book/Book.epub').audioPaths, isEmpty);
      final ScanBookItem en = bookAt(plan, '/e/Book.epub');
      expect(en.audioPaths, <String>['/e/Book/01.mp3']);
      expect(en.subtitlePath, isNull, reason: '别的语言的字幕不自动挂');
      expect(en.hasAudioWithoutSubtitle, isTrue);
    });

    test('视频来源不配书的有声书（音频归音乐库）', () {
      final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
        _file('/lib/Book/Book.epub'),
        _file('/lib/Book/01.mp3'),
      ], collectPureAudio: true);
      expect(plan.books.single.audioPaths, isEmpty);
    });
  });

  group('SourceLibraryScanner.scan folder-import audiobooks (z398R0ndAw)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('z398_scan_');
      pp = Directory.systemTemp.createTempSync('z398_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    Future<SourceLibraryRow> bookSource(
      FushiDatabase db, {
      String? bookmark,
    }) async {
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: 'book',
          rootPath: tmp.path,
          createdAt: 1000,
          configJson: sourceConfigValueForBookmark(bookmark),
        ),
      );
      return (await db.getMediaSourceById(sid))!;
    }

    /// `Book.epub` + 同名子目录 `Book/01.mp3`、`Book/02.mp3`，没有字幕。
    void writeAudioOnlyBook() {
      _writeEpub(p.join(tmp.path, 'Book.epub'), 'AudioOnly');
      final Directory folder = Directory(p.join(tmp.path, 'Book'))
        ..createSync();
      File(p.join(folder.path, '01.mp3')).writeAsStringSync('a');
      File(p.join(folder.path, '02.mp3')).writeAsStringSync('b');
    }

    testWidgets('★ 有音频没字幕、本地来源：端口收到 bookKey，queued == 1', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      writeAudioOnlyBook();
      final _FakeTranscribePort port = _FakeTranscribePort();
      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: port.call,
        ).scan(await bookSource(db));
      });
      final String bookKey = (await db.getAllEpubBooks()).single.bookKey;
      expect(port.calls, hasLength(1));
      expect(port.calls.single.bookKey, bookKey);
      expect(port.calls.single.audioPaths, <String>[
        p.join(tmp.path, 'Book', '01.mp3'),
        p.join(tmp.path, 'Book', '02.mp3'),
      ]);
      expect(summary.audiobookTranscribeQueuedCount, 1);
      expect(summary.audiobookMissingSubtitleCount, 0);
      expect(summary.error, isNull);
    });

    testWidgets('★ 端口为 null：计入缺字幕 missing == 1', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      writeAudioOnlyBook();
      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(await bookSource(db));
      });
      expect(summary.audiobookMissingSubtitleCount, 1);
      expect(summary.audiobookTranscribeQueuedCount, 0);
    });

    testWidgets('iOS 书签来源：端口永不调用，计入缺字幕', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      writeAudioOnlyBook();
      final _FakeTranscribePort port = _FakeTranscribePort();
      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: port.call,
        ).scan(await bookSource(db, bookmark: 'ios-bookmark'));
      });
      expect(port.calls, isEmpty);
      expect(summary.audiobookMissingSubtitleCount, 1);
    });

    testWidgets('已挂过有声书的书重扫：端口不调用', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      writeAudioOnlyBook();
      final File srt = File(p.join(tmp.path, 'Book', 'Book.srt'))
        ..writeAsStringSync(_srt);
      final SourceLibraryRow source = await bookSource(db);
      final _FakeTranscribePort port = _FakeTranscribePort();
      late SourceScanSummary first;
      await tester.runAsync(() async {
        first = await SourceLibraryScanner(
          db,
          transcribeAudiobook: port.call,
        ).scan(source);
      });
      expect(first.attachedAudiobookCount, 1);
      // 字幕挪走后重扫：书已挂有声书，不再排转录、也不算缺字幕。
      srt.deleteSync();
      late SourceScanSummary again;
      await tester.runAsync(() async {
        again = await SourceLibraryScanner(
          db,
          transcribeAudiobook: port.call,
        ).scan((await db.getMediaSourceById(source.id))!);
      });
      expect(port.calls, isEmpty);
      expect(again.audiobookMissingSubtitleCount, 0);
      expect(again.attachedAudiobookCount, 0);
    });

    testWidgets('★ R5 新导入：文件名对不上、EPUB 标题对得上同目录的有声书目录', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'vol01.epub'), '春の物語');
      final Directory folder = Directory(p.join(tmp.path, '春の物語'))
        ..createSync();
      File(p.join(folder.path, '01.mp3')).writeAsStringSync('a');
      File(p.join(folder.path, 'story.srt')).writeAsStringSync(_srt);
      // 另一本书让 R4（独卷目录）不成立，只能靠 R5。
      _writeEpub(p.join(tmp.path, 'other.epub'), 'Other');
      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(await bookSource(db));
      });
      final EpubBookRow book = (await db.getAllEpubBooks()).singleWhere(
        (EpubBookRow b) => b.title == '春の物語',
      );
      expect(await db.getAudiobookByBookKey(book.bookKey), isNotNull);
      expect(summary.attachedAudiobookCount, 1);
    });

    testWidgets('★ R5 重复跳过分支：书先按纯 EPUB 导入，后放进有声书目录再重扫', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'vol01.epub'), '春の物語');
      _writeEpub(p.join(tmp.path, 'other.epub'), 'Other');
      final SourceLibraryRow source = await bookSource(db);
      await tester.runAsync(() async {
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      });
      final EpubBookRow book = (await db.getAllEpubBooks()).singleWhere(
        (EpubBookRow b) => b.title == '春の物語',
      );
      expect(await db.getAudiobookByBookKey(book.bookKey), isNull);

      final Directory folder = Directory(p.join(tmp.path, '春の物語'))
        ..createSync();
      File(p.join(folder.path, '01.mp3')).writeAsStringSync('a');
      File(p.join(folder.path, 'story.srt')).writeAsStringSync(_srt);
      late SourceScanSummary again;
      await tester.runAsync(() async {
        again = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan((await db.getMediaSourceById(source.id))!);
      });
      expect(await db.getAllEpubBooks(), hasLength(2));
      expect(await db.getAudiobookByBookKey(book.bookKey), isNotNull);
      expect(again.attachedAudiobookCount, 1);
    });
  });

  group('SourceLibraryScanner.scan manga source', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('manga_scan_');
      pp = Directory.systemTemp.createTempSync('manga_scan_pp_');
      // MangaStorage.bookDirectory 复用 EpubStorage；钉住本测试的书目录根
      // （进程级静态缓存，防前一个测试已删除的缓存根泄漏，同 BUG-443 组）。
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'manga source: imports .mokuro volume with sourceId + scan result',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        _writeMokuro(tmp.path, title: 'ScanVolume');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Manga',
            mediaKind: 'manga',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(books, hasLength(1));
        expect(
          books.single.format,
          'manga',
          reason: 'mokuro 卷落 EpubBooks format=manga（第三种书）',
        );
        expect(books.single.title, 'ScanVolume');
        expect(
          books.single.sourceId,
          sid,
          reason: 'scanned manga must be backfilled with its source id',
        );

        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(after.mediaCount, 1);
        expect(after.lastScannedAt, isNotNull);
        expect(after.lastScanError, isNull);

        // DAO 计数分支：manga 源按 epub_books(format='manga') 反向 COUNT。
        expect(await db.countMediaBySourceId(sid, SourceLibraryKind.manga), 1);
      },
    );

    test('纯页图文件夹本身可扫描成漫画并回填 sourceId', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeMangaPage(tmp.path, '001.png');
      _writeMangaPage(p.join(tmp.path, 'chapter'), '002.jpg');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga images',
          mediaKind: 'manga',
          rootPath: tmp.path,
          recursive: const Value(true),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 1);
      expect(summary.discoveredPaths, <String>[tmp.path]);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      expect(book.title, p.basename(tmp.path));
      expect(book.format, BookFormat.manga.dbValue);
      expect(book.chapterCount, 2);
      expect(book.sourceId, sid);
    });

    test('RAR 漫画包可扫描导入并回填 sourceId', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final List<int> png = img.encodePng(img.Image(width: 20, height: 40));
      final File rar = File(
        p.join(tmp.path, 'volume-03.rar'),
      )..writeAsBytesSync(buildStoredRar5(<String, List<int>>{'001.png': png}));

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'RAR manga',
          mediaKind: 'manga',
          rootPath: tmp.path,
          recursive: const Value(true),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 1);
      expect(summary.discoveredPaths, <String>[rar.path]);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      expect(book.title, 'volume-03');
      expect(book.format, BookFormat.manga.dbValue);
      expect(book.sourceId, sid);
    });

    // 反馈 n4KC1azJvw（manga-series-volume-folders-flattened）：`库根/系列/卷N/页图`
    // 以前整个系列导成一本 ~2000 页的漫画。
    group('系列目录/卷目录', () {
      Future<SourceLibraryRow> seriesSource(FushiDatabase db) async {
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Manga series',
            mediaKind: 'manga',
            rootPath: tmp.path,
            recursive: const Value(true),
            createdAt: 1000,
          ),
        );
        return (await db.getMediaSourceById(sid))!;
      }

      void writeSeries() {
        for (final String v in <String>['Vol01', 'Vol02', 'Vol03']) {
          _writeMangaPage(p.join(tmp.path, 'ONE PIECE', v), '001.png');
          _writeMangaPage(p.join(tmp.path, 'ONE PIECE', v), '002.png');
        }
      }

      Future<List<String>> collectionTitles(
        FushiDatabase db,
        MediaCollectionRow collection,
      ) async {
        final Map<String, String> titleByUid = <String, String>{
          for (final EpubBookRow b in await db.getAllEpubBooks())
            b.uid: b.title,
        };
        return <String>[
          for (final MediaCollectionItemRow i in await db.getCollectionItems(
            collection.id,
          ))
            titleByUid[i.entryKey] ?? '?${i.entryKey}',
        ];
      }

      test('真实临时目录 → 入库 3 卷，且同在系列合集「ONE PIECE」里', () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        writeSeries();
        final SourceLibraryRow source = await seriesSource(db);

        final SourceScanSummary summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);

        expect(summary.error, isNull);
        expect(summary.importedMediaCount, 3);
        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(books.map((EpubBookRow b) => b.title).toList()..sort(), <String>[
          'ONE PIECE Vol01',
          'ONE PIECE Vol02',
          'ONE PIECE Vol03',
        ]);
        for (final EpubBookRow b in books) {
          expect(b.chapterCount, 2, reason: '${b.title} 只含自己那一卷的页');
          expect(b.sourceId, source.id);
        }
        final List<MediaCollectionRow> collections = await db
            .getAllMediaCollections();
        expect(collections, hasLength(1));
        expect(collections.single.name, 'ONE PIECE');
        expect(collections.single.collectionType, 'playlist');
        expect(await collectionTitles(db, collections.single), <String>[
          'ONE PIECE Vol01',
          'ONE PIECE Vol02',
          'ONE PIECE Vol03',
        ]);

        // 重扫幂等：不新增书、不重复建合集。
        final SourceScanSummary again = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);
        expect(again.importedMediaCount, 0);
        expect(await db.getAllEpubBooks(), hasLength(3));
        expect(await db.getAllMediaCollections(), hasLength(1));
      });

      test('旧版导成的整本合订本：重扫后被分卷取代，不留重复', () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        writeSeries();
        final SourceLibraryRow source = await seriesSource(db);
        // 复现旧版扫描的落库结果：整个系列目录一本、标题 = 目录名、索引登记
        // `ONE PIECE` → 这本书。
        final String oldKey = await MangaImporter.importFromImageFolder(
          db: db,
          imageDirPath: p.join(tmp.path, 'ONE PIECE'),
          title: 'ONE PIECE',
          sourceId: source.id,
          policy: const DuplicatePolicy.skip(),
        );
        final EpubBookRow oldBook = (await db.getEpubBook(oldKey))!;
        expect(oldBook.chapterCount, 6);
        final SourceEntryIndex index = await SourceEntryIndex.load(
          db,
          source.id,
          SourceLibraryKind.manga,
        );
        index.put('ONE PIECE', oldBook.uid);
        await index.save(db);

        final SourceScanSummary summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source);

        expect(summary.error, isNull);
        expect(summary.importedMediaCount, 3);
        expect(
          await db.getEpubBook(oldKey),
          isNull,
          reason: '合订本被分卷取代；留着就是同一批页在书架上两份',
        );
        expect(
          (await db.getAllEpubBooks()).map((EpubBookRow b) => b.title).toList()
            ..sort(),
          <String>['ONE PIECE Vol01', 'ONE PIECE Vol02', 'ONE PIECE Vol03'],
        );
        final SourceEntryIndex after = await SourceEntryIndex.load(
          db,
          source.id,
          SourceLibraryKind.manga,
        );
        expect(after.uidOf('ONE PIECE'), isNull);
        expect(after.entries.keys.toSet(), <String>{
          'ONE PIECE/Vol01',
          'ONE PIECE/Vol02',
          'ONE PIECE/Vol03',
        });
        final List<MediaCollectionRow> collections = await db
            .getAllMediaCollections();
        expect(collections, hasLength(1));
        expect(await collectionTitles(db, collections.single), hasLength(3));
      });

      test('旧合订本没被索引认领时也按「本来源 + 目录名」认出并取代', () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        writeSeries();
        final SourceLibraryRow source = await seriesSource(db);
        final String oldKey = await MangaImporter.importFromImageFolder(
          db: db,
          imageDirPath: p.join(tmp.path, 'ONE PIECE'),
          title: 'ONE PIECE',
          sourceId: source.id,
          policy: const DuplicatePolicy.skip(),
        );

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

        expect(await db.getEpubBook(oldKey), isNull);
        expect(await db.getAllEpubBooks(), hasLength(3));
      });

      test('同名的手动导入（无来源）不是本来源的合订本：不删', () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        writeSeries();
        final SourceLibraryRow source = await seriesSource(db);
        final String manualKey = await MangaImporter.importFromImageFolder(
          db: db,
          imageDirPath: p.join(tmp.path, 'ONE PIECE'),
          title: 'ONE PIECE',
          policy: const DuplicatePolicy.skip(),
        );

        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

        expect(await db.getEpubBook(manualKey), isNotNull);
        expect(await db.getAllEpubBooks(), hasLength(4));
      });
    });

    ArchiveFile pngEntry(String name, {int width = 20, int height = 40}) {
      final List<int> png = img.encodePng(
        img.Image(width: width, height: height),
      );
      return ArchiveFile(name, png.length, png);
    }

    Uint8List pagesZip(List<String> names) => _encodeArchive(<ArchiveFile>[
      for (final String name in names) pngEntry(name),
    ]);

    Future<SourceLibraryRow> mangaSource(FushiDatabase db) async {
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga',
          mediaKind: 'manga',
          rootPath: tmp.path,
          recursive: const Value(true),
          createdAt: 1000,
        ),
      );
      return (await db.getMediaSourceById(sid))!;
    }

    test('用户实报布局：系列目录下的 .zip / .cbz 卷逐卷入库（此前 0 卷）', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory series = Directory(p.join(tmp.path, 'Veil'))
        ..createSync();
      final File zip = File(p.join(series.path, 'Veil（1）オレンジの体温.zip'))
        ..writeAsBytesSync(pagesZip(<String>['001.png', '002.png']));
      final File cbz = File(p.join(series.path, 'Veil（2）凪いだノワール.cbz'))
        ..writeAsBytesSync(pagesZip(<String>['001.png']));
      // 系列目录里的封面图不能被当成一卷只有一页的漫画。
      _writeMangaPage(series.path, 'cover.jpg');
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 2);
      expect(summary.discoveredPaths.toSet(), <String>{zip.path, cbz.path});
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books.map((EpubBookRow b) => b.title).toSet(), <String>{
        'Veil（1）オレンジの体温',
        'Veil（2）凪いだノワール',
      });
      expect(books.every((EpubBookRow b) => b.sourceId == source.id), isTrue);
      expect(
        books.every((EpubBookRow b) => b.format == BookFormat.manga.dbValue),
        isTrue,
      );

      // 重扫静默去重。
      final SourceScanSummary again = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan((await db.getMediaSourceById(source.id))!);
      expect(again.error, isNull);
      expect(again.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(2));
    });

    test('重扫已在库的单文件卷不再开包（标题预检先于解压）', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final File cbz = File(p.join(tmp.path, 'vol-1.cbz'))
        ..writeAsBytesSync(pagesZip(<String>['001.png', '002.png']));
      final SourceLibraryRow source = await mangaSource(db);
      expect(
        (await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source)).importedMediaCount,
        1,
      );

      // 大小与修改时间不变 = 没换过内容，把字节换成打不开的：只要重扫还去开包（此前
      // 每次重扫都整包解压到临时目录、解压完才由导入器判重复），这里就会冒出一条导入失败。
      final DateTime modified = cbz.lastModifiedSync();
      cbz
        ..writeAsBytesSync(List<int>.filled(cbz.lengthSync(), 1))
        ..setLastModifiedSync(modified);
      final SourceScanSummary again = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan((await db.getMediaSourceById(source.id))!);

      expect(again.error, isNull);
      expect(again.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(1));
    });

    test('同一来源下同名的 Vol 1.cbz（不同系列目录）是两卷：都入库，重扫不再导入', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      for (final String series in <String>['SeriesA', 'SeriesB']) {
        File(p.join(tmp.path, series, 'Vol 1.cbz'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(pagesZip(<String>['001.png']));
      }
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary first = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(first.error, isNull);
      expect(
        first.importedMediaCount,
        2,
        reason: '此前只按标题判重复，SeriesB 的第 1 卷被静默跳过',
      );
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(2));
      expect(books.map((EpubBookRow b) => b.title), contains('Vol 1'));
      expect(books.every((EpubBookRow b) => b.sourceId == source.id), isTrue);

      final SourceScanSummary again = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan((await db.getMediaSourceById(source.id))!);
      expect(again.error, isNull);
      expect(again.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(2));
    });

    // BUG-4833：索引此前只在整轮扫描的 finally 里落盘。进程在扫描中途被杀（移动端
    // 切后台被回收、远端首扫被打断）索引就没了；下一轮 SeriesA 认领 `Vol 1`，SeriesB
    // 的同名卷被判成「被本来源另一个在场文件占着」，再导一份 `Vol 1 (3)`。
    test('索引逐卷落盘：扫到第三卷时进程被杀，重扫仍是两本、不出 Vol 1 (3)', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      for (final String series in <String>['SeriesA', 'SeriesB']) {
        File(p.join(tmp.path, series, 'Vol 1.cbz'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(pagesZip(<String>['001.png']));
      }
      // 第三卷走归档解包点（探测是测试替身）：轮到它时前两卷已经导完，这一刻就是「进程被杀」
      // 的时间点——记下此时库里**已经落盘**的索引。
      File(p.join(tmp.path, 'SeriesC', 'Vol 9.rar'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(<int>[0x52, 0x61, 0x72, 0x21]);
      final SourceLibraryRow source = await mangaSource(db);
      final SourceEntryStore store = SourceEntryStore(db);
      bool killed = false;
      // 「被杀那一刻」库里已落盘的成员行。
      List<SourceEntryRow>? indexAtKill;
      final MangaSevenZipExtractor extractor = MangaSevenZipExtractor(
        unpacker: _hookedUnpacker(() async {
          if (!killed) {
            killed = true;
            indexAtKill = await store.entriesOf(source.id);
          }
        }),
      );

      await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
        mangaSevenZipExtractor: extractor,
      ).scan(source);

      expect(killed, isTrue);
      // 逐卷落盘只写这一卷的成员行（与来源大小无关），不等整轮扫描的 finally。
      expect(indexAtKill, hasLength(2), reason: '前两卷导完时成员行必须已经在库里，各一行');
      expect(
        (await db.getAllEpubBooks()).map((EpubBookRow b) => b.title).toSet(),
        <String>{'Vol 1', 'Vol 1 (2)'},
      );

      // 还原成「被杀那一刻」的落盘状态，再扫一遍。
      await store.write(
        source.id,
        deletes: <String>[
          for (final SourceEntryRow e in await store.entriesOf(source.id))
            e.relPath,
        ],
      );
      await store.write(
        source.id,
        upserts: <SourceEntriesCompanion>[
          for (final SourceEntryRow e in indexAtKill!) e.toCompanion(true),
        ],
      );
      File(p.join(tmp.path, 'SeriesC', 'Vol 9.rar')).deleteSync();
      final SourceScanSummary again = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan((await db.getMediaSourceById(source.id))!);

      expect(again.error, isNull);
      expect(again.importedMediaCount, 0);
      expect(
        (await db.getAllEpubBooks()).map((EpubBookRow b) => b.title).toSet(),
        <String>{'Vol 1', 'Vol 1 (2)'},
        reason: '索引丢了才会再导出一份 Vol 1 (3)',
      );
    });

    // 认领（已在库的卷记回成员表）丢了能原样重做，不逐卷落盘——收尾时一次写回。
    test('成员行丢失后重扫：认领不逐卷落盘，整轮结束时一次写回', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      for (final String rel in <String>[
        'SeriesA/Vol 1.cbz',
        'SeriesB/Vol 2.cbz',
      ]) {
        File(p.joinAll(<String>[tmp.path, ...rel.split('/')]))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(pagesZip(<String>['001.png']));
      }
      final SourceLibraryRow source = await mangaSource(db);
      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
      expect(await db.getAllEpubBooks(), hasLength(2));
      final SourceEntryStore store = SourceEntryStore(db);
      final List<SourceEntryRow> before = await store.entriesOf(source.id);
      expect(before, hasLength(2));

      // 成员行丢了；第三卷走归档解包点（探测是测试替身），轮到它时前两卷已经认领完。
      await store.write(
        source.id,
        deletes: <String>[for (final SourceEntryRow e in before) e.relPath],
      );
      File(p.join(tmp.path, 'SeriesC', 'Vol 9.rar'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(<int>[0x52, 0x61, 0x72, 0x21]);
      bool reached = false;
      List<SourceEntryRow>? indexAfterClaims;
      final MangaSevenZipExtractor extractor = MangaSevenZipExtractor(
        unpacker: _hookedUnpacker(() async {
          if (!reached) {
            reached = true;
            indexAfterClaims = await store.entriesOf(source.id);
          }
        }),
      );

      final SourceScanSummary again = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
        mangaSevenZipExtractor: extractor,
      ).scan((await db.getMediaSourceById(source.id))!);

      expect(reached, isTrue);
      expect(indexAfterClaims, isEmpty, reason: '两卷认领期间不该有任何一次成员行写入');
      expect(again.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(2), reason: '认领，不重导');
      expect(
        (await SourceEntryIndex.load(
          db,
          source.id,
          SourceLibraryKind.manga,
        )).uids,
        hasLength(2),
        reason: '认领的两卷随整轮收尾的保存写回',
      );
    });

    test('手动导入的同名漫画不被来源抢走：来源卷按重复跳过、手动那本仍无来源', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory manual = Directory(
        p.join(tmp.path, '..', '${p.basename(tmp.path)}_manual', 'Vol 1'),
      )..createSync(recursive: true);
      addTearDown(() => manual.parent.deleteSync(recursive: true));
      File(
        p.join(manual.path, '001.png'),
      ).writeAsBytesSync(img.encodePng(img.Image(width: 20, height: 40)));
      await MangaImporter.importFromImageFolder(
        db: db,
        imageDirPath: manual.path,
        title: 'Vol 1',
      );
      File(
        p.join(tmp.path, 'Vol 1.cbz'),
      ).writeAsBytesSync(pagesZip(<String>['001.png']));
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 0);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      expect(book.sourceId, isNull, reason: '手动导入的书不能被某个来源认领走');
    });

    test('判过「不是漫画」的 .zip 内容不变就不再开包；内容变了才重判', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Uint8List dict = _encodeArchive(<ArchiveFile>[
        _textFile('index.json', '{"title":"d","revision":"1"}'),
        _textFile('term_bank_1.json', '[]'),
      ]);
      final Uint8List pages = pagesZip(<String>['001.png']);
      // 尾部补零让两份字节数相同（EOCD 从尾部回扫，尾随填充不影响读包）。换内容后
      // 字节数与修改时刻都还原 → 指纹不变 → 不该重判。
      final int size = dict.length > pages.length ? dict.length : pages.length;
      List<int> padded(Uint8List bytes) => <int>[
        ...bytes,
        ...List<int>.filled(size - bytes.length, 0),
      ];
      final File zip = File(p.join(tmp.path, 'vol.zip'))
        ..writeAsBytesSync(padded(dict));
      final DateTime mtime = DateTime(2026, 1, 2, 3, 4, 5);
      zip.setLastModifiedSync(mtime);
      final SourceLibraryRow source = await mangaSource(db);
      Future<SourceScanSummary> rescan() async => SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan((await db.getMediaSourceById(source.id))!);

      final SourceScanSummary first = await rescan();
      expect(first.error, isNull);
      expect(first.importedMediaCount, 0);

      zip.writeAsBytesSync(padded(pages));
      zip.setLastModifiedSync(mtime);
      final SourceScanSummary second = await rescan();
      expect(second.error, isNull);
      expect(second.importedMediaCount, 0, reason: '指纹没变就不该再开包重判');

      zip.setLastModifiedSync(mtime.add(const Duration(minutes: 1)));
      final SourceScanSummary third = await rescan();
      expect(third.error, isNull);
      expect(third.importedMediaCount, 1, reason: '文件被换过（修改时刻变了）必须重判');
    });

    test('载体定性不在调用方 isolate 上同步开包（只经后台 isolate 入口）', () {
      // 注释（含块注释与行尾注释）里提到被禁调用不算违规。
      final String src = maskComments(
        File(
          p.join(
            '..',
            'packages',
            'fushi_engine',
            'lib',
            'media',
            'library_scan',
            'source_library_scanner.dart',
          ),
        ).readAsStringSync(),
      );
      // 直接调用与 tear-off（`isImageArchive: MangaArchiveImporter.looks…`）都算。
      expect(
        src,
        isNot(contains('MangaArchiveImporter.looksLikeImageArchive')),
        reason: '同步判定会在 UI isolate 上整本解析文字 EPUB',
      );
      expect(src, contains('looksLikeImageArchiveInBackground('));
    });

    test('漫画来源里的词典 .zip / 文字 .epub 不是漫画：跳过且不算错误', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      // 带插图的 Yomitan 词典包：有图片但一票否决。
      File(p.join(tmp.path, 'dict.zip')).writeAsBytesSync(
        _encodeArchive(<ArchiveFile>[
          _textFile('index.json', '{"title":"d","revision":"1"}'),
          _textFile('term_bank_1.json', '[]'),
          pngEntry('img/a.png', width: 4, height: 4),
        ]),
      );
      _writeEpub(p.join(tmp.path, 'novel.epub'), 'Novel');
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), isEmpty);
    });

    test('一卷坏包不中断其余卷：好卷照常入库，错误汇总指名坏卷', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      File(
        p.join(tmp.path, 'a-broken.cbz'),
      ).writeAsBytesSync(<int>[1, 2, 3, 4, 5]);
      File(
        p.join(tmp.path, 'b-good.cbz'),
      ).writeAsBytesSync(pagesZip(<String>['001.png']));
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.importedMediaCount, 1, reason: '排在坏包后面的卷此前会整批丢掉');
      expect((await db.getAllEpubBooks()).single.title, 'b-good');
      expect(summary.error, contains('1 failed'));
      expect(summary.error, contains('a-broken.cbz'));
      final SourceLibraryRow after = (await db.getMediaSourceById(source.id))!;
      expect(after.mediaCount, 1);
      expect(after.lastScanError, summary.error);
    });

    test('cbz + 包旁 .mokuro sidecar 只入库一卷', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      File(
        p.join(tmp.path, 'vol.cbz'),
      ).writeAsBytesSync(pagesZip(<String>['p001.png']));
      File(p.join(tmp.path, 'vol.mokuro')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'SidecarVolume',
          'pages': <Object?>[
            <String, Object?>{
              'img_width': 20,
              'img_height': 40,
              'img_path': 'p001.png',
              'blocks': <Object?>[],
            },
          ],
        }),
      );
      final SourceLibraryRow source = await mangaSource(db);

      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);

      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 1);
      expect(
        await db.getAllEpubBooks(),
        hasLength(1),
        reason: 'sidecar 是包的文字层，不是第二卷',
      );
    });

    test('选择上级目录可逐卷导入纯页图子目录，重扫静默去重', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory volume1 = Directory(p.join(tmp.path, 'volume-01'));
      final Directory volume2 = Directory(p.join(tmp.path, 'volume-02'));
      _writeMangaPage(volume1.path, '001.png');
      _writeMangaPage(p.join(volume1.path, 'chapter'), '002.png');
      _writeMangaPage(volume2.path, '001.png');

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga parent',
          mediaKind: 'manga',
          rootPath: tmp.path,
          recursive: const Value(true),
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      final SourceScanSummary first = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);
      expect(first.error, isNull);
      expect(first.importedMediaCount, 2);
      expect(first.discoveredPaths, <String>[volume1.path, volume2.path]);
      expect(
        (await db.getAllEpubBooks()).map((EpubBookRow b) => b.title).toList()
          ..sort(),
        <String>['volume-01', 'volume-02'],
      );

      source = (await db.getMediaSourceById(sid))!;
      final SourceScanSummary second = await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source);
      expect(second.error, isNull);
      expect(second.importedMediaCount, 0);
      expect(await db.getAllEpubBooks(), hasLength(2));
    });

    test(
      're-scan skips the already-imported volume (silent dedup, 0 new)',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        _writeMokuro(tmp.path, title: 'RescanVolume');

        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Manga',
            mediaKind: 'manga',
            rootPath: tmp.path,
            createdAt: 1000,
          ),
        );

        // 第一遍导入。
        SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);
        expect(await db.getAllEpubBooks(), hasLength(1));

        // 第二遍重扫：同标题身份 key 命中 -> 静默跳过，不产生 X (2)、不算错误。
        source = (await db.getMediaSourceById(sid))!;
        await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(
          books,
          hasLength(1),
          reason: 'manga re-scan must dedup by title key, not create X (2)',
        );
        expect(books.single.title, 'RescanVolume');
        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(
          after.mediaCount,
          0,
          reason: 'second scan inserted nothing (duplicate skipped)',
        );
        expect(after.lastScanError, isNull);
      },
    );

    test('empty folder: 0 media, no error', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga',
          mediaKind: 'manga',
          rootPath: tmp.path,
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

      expect(await db.getAllEpubBooks(), isEmpty);
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 0);
      expect(after.lastScanError, isNull);
    });

    test('non-local transport with empty remote listing scans clean', () async {
      // 网络 manga 源已放开（整卷下载导入，见 scanner_network_test 的正向用例）；
      // 这里只钉「空远端目录 → 0 媒体、无错误」的边界。
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga',
          mediaKind: 'manga',
          rootPath: '/srv/manga',
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await SourceLibraryScanner(
        db,
        transcribeAudiobook: null,
      ).scan(source, fs: _FakeRemoteFs());

      expect(await db.getAllEpubBooks(), isEmpty);
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull);
      expect(after.mediaCount, 0);
    });
  });

  // 漫画扫描守卫：manifest 与纯页图目录都复用既有 importer，并显式用 skip 策略
  // 保证后台重扫不产生重复副本。
  test('source guard: manga scan reuses importers with silent dedup', () {
    final String src = File(
      '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart',
    ).readAsStringSync();
    expect(
      src.contains('MangaImporter.importFromMokuroPath'),
      isTrue,
      reason: 'mokuro 扫描必须复用既有导入链',
    );
    expect(
      src.contains('MangaImporter.importFromImageFolder'),
      isTrue,
      reason: '纯页图扫描必须复用既有目录导入链',
    );
    expect(
      src.contains('MangaArchiveImporter.importArchive'),
      isTrue,
      reason: '单文件卷扫描必须复用既有压缩包导入链',
    );
    expect(
      src.contains('classifyImportCarrier('),
      isTrue,
      reason: '单文件卷的载体身份必须与手动导入同一份判据',
    );
    // 书籍导入经常量 `_scanBookDuplicatePolicy`：跳过策略，且不让导入器就地恢复
    // （能否拿这份原件重建由扫描按归属判，UXtYShn4Yj / BUG-5608）。
    expect(
      src.contains(
            'const DuplicatePolicy _scanBookDuplicatePolicy = '
            'DuplicatePolicy.skip(',
          ) &&
          src.contains('policy: _scanBookDuplicatePolicy'),
      isTrue,
      reason: '后台扫描必须静默去重，不能重扫生成 X (2)',
    );
  });
}

/// Fake [CharsetDetectorPlatform] for headless tests: decodes the known
/// Shift-JIS SRT fixture (ASCII bytes 1:1, the こんにちは SJIS run -> Japanese).
/// Only used as the fallback when utf8.decode throws on the SJIS bytes.
class _FakeSjisCharsetDetector extends CharsetDetectorPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<DecodingResult> autoDecode(Uint8List bytes) async {
    final StringBuffer out = StringBuffer();
    int i = 0;
    while (i < bytes.length) {
      final int b = bytes[i];
      if (b < 0x80) {
        out.writeCharCode(b);
        i += 1;
        continue;
      }
      // Shift-JIS double-byte lead (0x81-0x9F or 0xE0-0xFC).
      if (i + 1 < bytes.length) {
        final int lo = bytes[i + 1];
        final String? ch = _sjisPair(b, lo);
        if (ch != null) {
          out.write(ch);
          i += 2;
          continue;
        }
      }
      i += 1; // skip unknown byte
    }
    return DecodingResult.fromJson(<String, dynamic>{
      'charset': 'Shift_JIS',
      'string': out.toString(),
    });
  }

  /// Minimal SJIS->Unicode table for the fixture's こんにちは.
  String? _sjisPair(int hi, int lo) {
    const Map<int, String> table = <int, String>{
      0x82b1: 'こ',
      0x82f1: 'ん',
      0x82c9: 'に',
      0x82bf: 'ち',
      0x82cd: 'は',
    };
    return table[(hi << 8) | lo];
  }
}

/// 非 local 传输的空假文件系统：远端目录列出来是空的，读/下载不应被走到。
/// 书架文件夹导入的转录端口替身：记录每次调用，恒回 queued。
class _FakeTranscribePort {
  final List<({String bookKey, List<String> audioPaths, String title})> calls =
      <({String bookKey, List<String> audioPaths, String title})>[];

  Future<BookAudiobookTranscribeResult> call({
    required String bookKey,
    required List<String> audioPaths,
    required String title,
  }) async {
    calls.add((bookKey: bookKey, audioPaths: audioPaths, title: title));
    return BookAudiobookTranscribeResult.queued;
  }
}

class _FakeRemoteFs implements SourceFileSystem {
  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => const <SourceFileEntry>[];

  @override
  Future<List<String>> listSiblingNames(String filePath) async =>
      const <String>[];

  @override
  Future<String> readText(String filePath) async =>
      throw StateError('unexpected readText on rejected remote fs');

  @override
  Future<String> copyToLocal(String filePath, String destDir) async =>
      throw StateError('unexpected copyToLocal on rejected remote fs');
}
