/// 互联资产包上传/导出临时文件名与逻辑身份解耦回归测试：
///
/// 根因：`FushiSyncServer._serveAssetPackage` 的 `PUT` 分支曾直接拿 URL 解码后的原始
/// 资产 id 拼接临时文件路径（`p.join(tmpDir.path, '$id$tempExtension')`）；在 Windows 上，
/// 书名/词典名/资产名一旦含 `?` `:` `*` `"` `<` `>` `|` 或保留设备名（如 `CON`），
/// `tmp.openWrite()` 立即触发 `OS Error 123` 并以 HTTP 500 失败（如 `ネトゲの嫁は女の子じゃないと思った? Lv.7`）。
/// 同类写法也存在于 `exportBook` / `exportDictionary` / `exportAudiobook` 的导出临时文件。
///
/// 本套件在纯 Dart 引擎层端到端验证：
/// 1. 四域 PUT（books / dictionaries / localaudio / audiobooks）对 Windows 非法字符与保留名
///    均落盘到独占临时目录下的固定安全文件名 `upload.<ext>`，HTTP 200 且不向 Zone 泄漏异常；
/// 2. 经真实 `LocalLibraryHostService` + `EpubImporter.importFromPath`（含无 `<dc:title>`
///    回退文件名分支）与 `importMangaPackageFile` 推送含 `?` / `:` 的书名时，正确入库、
///    保留原始 `title`、且 `bookKey = sanitizeTtuFilename(title)` 不被二次编码成 `%253F`；
/// 3. `exportBook` / `exportDictionary` / `exportAudiobook` / `exportAudiobookSubtitles`
///    均写出固定安全临时名并保留扩展名。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

/// 构造一个最小可解析 EPUB 字节流；[dcTitle] 为 null 时故意省略 `<dc:title>` 以触发
/// `EpubImporter` 的 `fileName` 标题回退分支。
Uint8List _minimalEpubBytes({String? dcTitle}) {
  final Archive archive = Archive();
  void addText(String name, String text) {
    final List<int> bytes = utf8.encode(text);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  addText('mimetype', 'application/epub+zip');
  addText(
    'META-INF/container.xml',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles>'
        '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
        '</rootfiles>'
        '</container>',
  );
  final String titleTag = dcTitle == null
      ? ''
      : '<dc:title>${const HtmlEscape().convert(dcTitle)}</dc:title>';
  addText(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '$titleTag'
        '<dc:language>ja</dc:language>'
        '</metadata>'
        '<manifest>'
        '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest>'
        '<spine><itemref idref="ch1"/></spine>'
        '</package>',
  );
  addText(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml">'
        '<body><p>本文テスト</p></body>'
        '</html>',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

/// 构造一个最小合法漫画同步包（zip 根含 `manga.json` + 1 张最小 PNG 页图）。
Uint8List _minimalMangaPackageBytes() {
  // 1x1 透明 PNG
  const List<int> png1x1 = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
    0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
    0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ];
  final Archive archive = Archive();
  final List<int> manifest = utf8.encode(
    jsonEncode(<String, Object?>{
      'pages': <Object?>[
        <String, Object?>{
          'url': 'pages/001.png',
          'width': 1,
          'height': 1,
          'blocks': <Object?>[],
        },
      ],
    }),
  );
  archive.addFile(ArchiveFile(kMangaPackageMarker, manifest.length, manifest));
  archive.addFile(ArchiveFile('pages/001.png', png1x1.length, png1x1));
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

class _RecordingAssetHost implements FushiLibraryHostService {
  final List<({String domain, String tempBasename, String? identity})> imports =
      <({String domain, String tempBasename, String? identity})>[];

  @override
  Future<void> importDictionary(File packageFile) async {
    imports.add((
      domain: 'dict',
      tempBasename: p.basename(packageFile.path),
      identity: null,
    ));
  }

  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) async {
    imports.add((
      domain: 'book',
      tempBasename: p.basename(epubFile.path),
      identity: title,
    ));
  }

  @override
  Future<void> importLocalAudio(File packageFile) async {
    imports.add((
      domain: 'localaudio',
      tempBasename: p.basename(packageFile.path),
      identity: null,
    ));
  }

  @override
  Future<void> importAudiobook(
    File packageFile, {
    String? bookKeyOverride,
  }) async {
    imports.add((
      domain: 'audiobook',
      tempBasename: p.basename(packageFile.path),
      identity: bookKeyOverride,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  const String token = 'upload-temp-filename-token';
  String authHeader() => 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

  test('四域 PUT 对含 Windows 非法字符与保留名的资产 id 一律落固定安全临时名', () async {
    final Directory work = Directory.systemTemp.createTempSync(
      'fushi_upload_safe_all_',
    );
    final _RecordingAssetHost host = _RecordingAssetHost();
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: p.join(work.path, 'srv'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: host,
    );
    await server.start();
    addTearDown(() async {
      await server.stop();
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    final List<({String route, String id, String expectedExt, String domain})>
    cases = <({String route, String id, String expectedExt, String domain})>[
      (
        route: 'books',
        id: 'ネトゲの嫁は女の子じゃないと思った? Lv.7',
        expectedExt: 'upload.epub',
        domain: 'book',
      ),
      (
        route: 'dictionaries',
        id: 'JMdict: JP?EN *v2*',
        expectedExt: 'upload.fushidict',
        domain: 'dict',
      ),
      (
        route: 'localaudio',
        id: 'Forvo: Audio? <JP>',
        expectedExt: 'upload.localaudio',
        domain: 'localaudio',
      ),
      (
        route: 'audiobooks',
        id: 'ネトゲの嫁は女の子じゃないと思った? Lv.7',
        expectedExt: 'upload.audiobook',
        domain: 'audiobook',
      ),
      (route: 'books', id: 'CON', expectedExt: 'upload.epub', domain: 'book'),
    ];

    final List<Object> uncaught = <Object>[];
    await runZonedGuarded(() async {
      final HttpClient client = HttpClient();
      try {
        for (final c in cases) {
          final HttpClientRequest req = await client.putUrl(
            Uri.parse(
              'http://127.0.0.1:${server.port}/api/library/${c.route}/'
              '${Uri.encodeComponent(c.id)}',
            ),
          );
          req.headers.set('authorization', authHeader());
          req.add(utf8.encode('PAYLOAD:${c.id}'));
          final HttpClientResponse res = await req.close();
          final String body = await res.transform(utf8.decoder).join();
          expect(
            res.statusCode,
            200,
            reason: '${c.route}/${c.id} failed: $body',
          );
        }
      } finally {
        client.close();
      }
    }, (Object e, StackTrace _) => uncaught.add(e));

    expect(uncaught, isEmpty);
    expect(host.imports, hasLength(cases.length));
    for (int i = 0; i < cases.length; i++) {
      expect(host.imports[i].domain, cases[i].domain);
      expect(host.imports[i].tempBasename, cases[i].expectedExt);
    }
    expect(host.imports[0].identity, 'ネトゲの嫁は女の子じゃないと思った? Lv.7');
    expect(host.imports[3].identity, 'ネトゲの嫁は女の子じゃないと思った? Lv.7');
    expect(host.imports[4].identity, 'CON');
  });

  group('LocalLibraryHostService + 真实导入/导出链路对含 `?` `:` 书名的端到端回归', () {
    late Directory work;
    late FushiDatabase db;
    late LocalLibraryHostService libSvc;
    late FushiSyncServer server;
    late String base;

    setUp(() async {
      work = Directory.systemTemp.createTempSync('fushi_book_special_e2e_');
      EpubStorage.debugBaseDirectoryOverride = p.join(work.path, 'books_root');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      libSvc = partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: Directory(p.join(work.path, 'dicts'))
          ..createSync(recursive: true),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        // 与 sync_host_assembly.dart / headless_host.dart 同形生产导入装配。
        importBookFromFile: (File bookFile, {String? title}) async {
          final String resolvedTitle = (title != null && title.isNotEmpty)
              ? title
              : p.basenameWithoutExtension(bookFile.path);
          if (await isMangaPackage(bookFile)) {
            return importMangaPackageFile(
              db: db,
              file: bookFile,
              title: resolvedTitle,
            );
          }
          return EpubImporter.importFromPath(
            db: db,
            filePath: bookFile.path,
            fileName: '$resolvedTitle.epub',
          );
        },
        audioDatabaseRoot: Directory(p.join(work.path, 'audiobooks'))
          ..createSync(recursive: true),
      );
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'srv'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      base = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await server.stop();
      await db.close();
      EpubStorage.debugBaseDirectoryOverride = null;
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    Future<({int status, String body})> putBook(
      String title,
      Uint8List bytes,
    ) async {
      final HttpClient client = HttpClient();
      try {
        final HttpClientRequest req = await client.putUrl(
          Uri.parse('$base/api/library/books/${Uri.encodeComponent(title)}'),
        );
        req.headers.set('authorization', authHeader());
        req.add(bytes);
        final HttpClientResponse res = await req.close();
        final String body = await res.transform(utf8.decoder).join();
        return (status: res.statusCode, body: body);
      } finally {
        client.close();
      }
    }

    test(
      '推送含半角问号的 EPUB（有 dc:title 与无 dc:title 回退）均正确入库且不二次编码 bookKey',
      () async {
        const String withMeta = 'ネトゲの嫁は女の子じゃないと思った? Lv.7';
        const String fallbackOnly = 'ネトゲの嫁は女の子じゃないと思った? Lv.24 DLC(1)';

        final r1 = await putBook(
          withMeta,
          _minimalEpubBytes(dcTitle: withMeta),
        );
        expect(r1.status, 200, reason: r1.body);

        final r2 = await putBook(
          fallbackOnly,
          _minimalEpubBytes(dcTitle: null),
        );
        expect(r2.status, 200, reason: r2.body);

        final List<EpubBookRow> rows = await db.getAllEpubBooks();
        final Map<String, EpubBookRow> byTitle = <String, EpubBookRow>{
          for (final EpubBookRow r in rows) r.title: r,
        };
        expect(byTitle.keys, containsAll(<String>[withMeta, fallbackOnly]));
        expect(byTitle[withMeta]!.bookKey, sanitizeTtuFilename(withMeta));
        expect(
          byTitle[fallbackOnly]!.bookKey,
          sanitizeTtuFilename(fallbackOnly),
          reason: '无 dc:title 的 EPUB 应回退到原始 URL 书名而非固定临时名 upload，也不得二次编码 %3F',
        );
        expect(byTitle[fallbackOnly]!.bookKey, isNot(contains('%253F')));

        // 导出回包也应使用安全临时名并保留 `.epub` 扩展名。
        final File exported = await libSvc.exportBook(withMeta);
        addTearDown(() {
          if (exported.parent.existsSync()) {
            exported.parent.deleteSync(recursive: true);
          }
        });
        expect(p.basename(exported.path), 'book.epub');
        expect(await exported.length(), greaterThan(0));
      },
    );

    test('推送含半角问号与冒号的漫画包正确保留原始标题且 bookKey 不被二次编码', () async {
      const String mangaTitle = 'ネトゲの嫁は女の子じゃないと思った?: Vol.1';
      final r = await putBook(mangaTitle, _minimalMangaPackageBytes());
      expect(r.status, 200, reason: r.body);

      final List<EpubBookRow> rows = await db.getAllEpubBooks();
      expect(rows, hasLength(1));
      expect(rows.single.title, mangaTitle);
      expect(rows.single.bookKey, sanitizeTtuFilename(mangaTitle));
      expect(rows.single.bookKey, isNot(contains('%253F')));
      expect(rows.single.bookKey, isNot(contains('%253A')));

      final File exported = await libSvc.exportBook(mangaTitle);
      addTearDown(() {
        if (exported.parent.existsSync()) {
          exported.parent.deleteSync(recursive: true);
        }
      });
      expect(p.basename(exported.path), 'book.epub');
    });

    test('exportDictionary 对含冒号/问号词典名写出固定安全临时名 dictionary.fushidict', () async {
      const String dictName = 'JMdict: Test?';
      await db.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: dictName,
          formatKey: 'yomichan',
          order: 0,
        ),
      );
      final File exported = await libSvc.exportDictionary(dictName);
      addTearDown(() {
        if (exported.parent.existsSync()) {
          exported.parent.deleteSync(recursive: true);
        }
      });
      expect(p.basename(exported.path), 'dictionary.fushidict');
      expect(await exported.length(), greaterThan(0));
    });

    test(
      'exportAudiobook / exportAudiobookSubtitles 写出固定安全临时名并保留扩展名',
      () async {
        const String uid = 'srt_special_test';
        final Directory audioDir = Directory(p.join(work.path, uid))
          ..createSync(recursive: true);
        final File track = File(p.join(audioDir.path, 'voice.mp3'))
          ..writeAsStringSync('a');
        final File subs = File(p.join(audioDir.path, 'subs.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
        await db.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: uid,
            title: 'Audio? Book',
            audioRoot: Value<StoredPath?>(StoredPath.external(audioDir.path)),
            audioPathsJson: Value<List<StoredPath>?>(<StoredPath>[
              StoredPath.external(track.path),
            ]),
            srtPath: StoredPath.external(subs.path),
            importedAt: 1,
            bookKey: const Value<String>(''),
          ),
        );
        final File audioPkg = await libSvc.exportAudiobook(uid);
        final File subsPkg = await libSvc.audiobooks.exportAudiobookSubtitles(
          uid,
        );
        addTearDown(() {
          if (audioPkg.parent.existsSync()) {
            audioPkg.parent.deleteSync(recursive: true);
          }
          if (subsPkg.parent.existsSync()) {
            subsPkg.parent.deleteSync(recursive: true);
          }
        });
        expect(p.basename(audioPkg.path), 'audiobook.fushiaudio');
        expect(p.basename(subsPkg.path), 'subtitles.fushisubs');
      },
    );
  });
}
