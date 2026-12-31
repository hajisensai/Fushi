import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// 在 [srcDir] 写出一份合法的 mokuro 样本（含 sibling 图片），返回 .mokuro 路径。
String _writeValidSample(
  String srcDir, {
  required String title,
  String basename = 'vol1',
}) {
  Directory(srcDir).createSync(recursive: true);
  final Directory images = Directory(p.join(srcDir, 'images'))
    ..createSync(recursive: true);
  File(p.join(images.path, 'p001.jpg')).writeAsBytesSync(<int>[1, 2, 3]);
  File(p.join(images.path, 'p002.jpg')).writeAsBytesSync(<int>[4, 5, 6]);
  final Map<String, Object?> payload = <String, Object?>{
    'version': '0.2.0',
    'title': title,
    'pages': <Object?>[
      <String, Object?>{
        'img_width': 1200,
        'img_height': 1700,
        'img_path': 'images/p001.jpg',
        'blocks': <Object?>[
          <String, Object?>{
            'box': <int>[10, 20, 110, 220],
            'vertical': true,
            'font_size': 32,
            'lines': <String>['一行目', '二行目'],
          },
        ],
      },
      <String, Object?>{
        'img_width': 1200,
        'img_height': 1700,
        'img_path': 'images/p002.jpg',
        'blocks': <Object?>[],
      },
    ],
  };
  final String mokuroPath = p.join(srcDir, '$basename.mokuro');
  File(mokuroPath).writeAsStringSync(jsonEncode(payload));
  return mokuroPath;
}

/// 写出一份**卷子目录布局**（mokuro 惯例 B / BUG-1830 复现体）样本：`img_path` 是裸
/// 文件名，页图躺在与 `.mokuro` 同名的子目录里。返回 `.mokuro` 路径。
///
/// 与 [_writeValidSample]（惯例 A：`img_path` 自带 `images/` 前缀，图与 `.mokuro` 同级）
/// 的差别**只有布局**，页数、字段、字节写法刻意保持一致——两个 helper 的产物必须都能
/// 导入，任何一个失败都说明页图根解析退回了单一惯例的硬编码。
String _writeVolumeSubdirSample(
  String srcDir, {
  required String title,
  String volume = 'DLRAW_VOL01',
  String pagePrefix = 'DLRAW.TO_',
}) {
  Directory(srcDir).createSync(recursive: true);
  final Directory pages = Directory(p.join(srcDir, volume))
    ..createSync(recursive: true);
  File(
    p.join(pages.path, '${pagePrefix}00001.jpeg'),
  ).writeAsBytesSync(<int>[11, 12, 13]);
  File(
    p.join(pages.path, '${pagePrefix}00002.jpeg'),
  ).writeAsBytesSync(<int>[14, 15, 16]);
  final Map<String, Object?> payload = <String, Object?>{
    'version': '0.2.0',
    'title': title,
    'pages': <Object?>[
      <String, Object?>{
        'img_width': 1200,
        'img_height': 1700,
        'img_path': '${pagePrefix}00001.jpeg',
        'blocks': <Object?>[],
      },
      <String, Object?>{
        'img_width': 1200,
        'img_height': 1700,
        'img_path': '${pagePrefix}00002.jpeg',
        'blocks': <Object?>[],
      },
    ],
  };
  final String mokuroPath = p.join(srcDir, '$volume.mokuro');
  File(mokuroPath).writeAsStringSync(jsonEncode(payload));
  return mokuroPath;
}

Map<String, Object?> _readMangaJson(String extractDir) =>
    jsonDecode(
          File(
            p.join(extractDir, MangaStorage.kMangaJsonFileName),
          ).readAsStringSync(),
        )
        as Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory appDocDir;
  late Directory srcRoot;
  late FushiDatabase db;

  setUp(() async {
    appDocDir = await Directory.systemTemp.createTemp('manga_importer_app');
    srcRoot = await Directory.systemTemp.createTemp('manga_importer_src');
    EpubStorage.debugBaseDirectoryOverride = appDocDir.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    for (final Directory d in <Directory>[appDocDir, srcRoot]) {
      if (d.existsSync()) await d.delete(recursive: true);
    }
  });

  test(
    'importFromMokuroPath stages an EpubBooks(manga) row + on-disk dir',
    () async {
      final String mokuro = _writeValidSample(
        p.join(srcRoot.path, 'a'),
        title: 'vol1',
      );

      final String bookKey = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: mokuro,
      );

      final EpubBookRow? row = await db.getEpubBook(bookKey);
      expect(row, isNotNull);
      expect(row!.format, 'manga');
      expect(row.title, 'vol1');
      expect(row.chapterCount, 2);
      expect(row.epubPath, 'manga.json');
      expect(row.chaptersJson, '[]');
      // 导入时阅读模式留空 = 跟随阅读器自动判定。
      expect(row.mangaReadingMode, isNull);
      // 封面 = 第一页页图相对路径。
      expect(row.coverPath, 'images/p001.jpg');
      // extractDir 指向真实 bookKey 目录，磁盘上有 images + manga.json。
      expect(
        p.basename(rootRegistry.localPathOrEmpty(row.extractDir)),
        bookKey,
      );
      expect(
        File(
          p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'manga.json'),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          p.join(
            rootRegistry.localPathOrEmpty(row.extractDir),
            'images',
            'p001.jpg',
          ),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          p.join(
            rootRegistry.localPathOrEmpty(row.extractDir),
            'images',
            'p002.jpg',
          ),
        ).existsSync(),
        isTrue,
      );
    },
  );

  group('page transfer into the book directory', () {
    // 压缩包 / 栅格化导入的页图先落在自建暂存目录，再进书目录。此前一律拷贝，
    // 4 GiB 的包磁盘峰值是「原包 + 暂存 4 GiB + 书目录 4 GiB」；暂存目录是自己的、
    // 导完即删，页图直接移动（同卷 rename）。用户自己的目录仍只拷不动。
    late Directory staging;
    late String bookDir;
    final List<int> first = <int>[1, 2, 3];
    final List<int> second = <int>[4, 5, 6, 7];

    setUp(() {
      staging = Directory(p.join(srcRoot.path, 'staging'))..createSync();
      File(p.join(staging.path, '1.jpg')).writeAsBytesSync(first);
      File(p.join(staging.path, '2.jpg')).writeAsBytesSync(second);
      bookDir = p.join(appDocDir.path, 'book');
    });

    MokuroPayload payloadOf(List<String> urls) => MokuroPayload(
      images: <MokuroImage>[
        for (final String url in urls)
          MokuroImage(
            url: url,
            size: const MokuroSize(10, 20),
            blocks: const <MokuroBlock>[],
          ),
      ],
    );

    Future<void> transfer(
      MokuroPayload payload,
      MangaPageSource pageSource,
    ) async {
      await MangaImporter.copyMangaArtifacts(
        srcDir: staging,
        payload: payload,
        destRels: MangaImporter.planMangaDestRels(
          srcDir: staging,
          payload: payload,
        ),
        bookDir: bookDir,
        pageSource: pageSource,
      );
    }

    test('disposable staging pages are moved, byte-for-byte', () async {
      await transfer(
        payloadOf(<String>['1.jpg', '2.jpg']),
        MangaPageSource.disposable,
      );
      expect(File(p.join(bookDir, 'images', '1.jpg')).readAsBytesSync(), first);
      expect(
        File(p.join(bookDir, 'images', '2.jpg')).readAsBytesSync(),
        second,
      );
      expect(
        File(p.join(staging.path, '1.jpg')).existsSync(),
        isFalse,
        reason: 'moved, not copied: the staging copy is gone',
      );
      expect(File(p.join(staging.path, '2.jpg')).existsSync(), isFalse);
    });

    test('borrowed (user) folders are copied and left untouched', () async {
      await transfer(
        payloadOf(<String>['1.jpg', '2.jpg']),
        MangaPageSource.borrowed,
      );
      expect(File(p.join(bookDir, 'images', '1.jpg')).readAsBytesSync(), first);
      expect(File(p.join(staging.path, '1.jpg')).readAsBytesSync(), first);
      expect(File(p.join(staging.path, '2.jpg')).readAsBytesSync(), second);
    });

    test(
      'a source page referenced twice still lands twice when moving',
      () async {
        await transfer(
          payloadOf(<String>['1.jpg', '1.jpg', '2.jpg']),
          MangaPageSource.disposable,
        );
        final List<String> pages =
            Directory(p.join(bookDir, 'images'))
                .listSync()
                .whereType<File>()
                .map((File f) => p.basename(f.path))
                .toList()
              ..sort();
        expect(pages, hasLength(3));
        for (final String name in pages) {
          final List<int> bytes = File(
            p.join(bookDir, 'images', name),
          ).readAsBytesSync();
          expect(bytes, anyOf(equals(first), equals(second)), reason: name);
        }
      },
    );

    test(
      'moving replaces a previous build of the same page (rebuild)',
      () async {
        final File stale = File(p.join(bookDir, 'images', '1.jpg'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(<int>[9, 9, 9, 9, 9]);
        await transfer(
          payloadOf(<String>['1.jpg']),
          MangaPageSource.disposable,
        );
        expect(stale.readAsBytesSync(), first);
      },
    );

    test('importFromImageFolder defaults to copying the user folder', () async {
      final Uint8List png = Uint8List.fromList(
        img.encodePng(img.Image(width: 12, height: 18)),
      );
      final Directory user = Directory(p.join(srcRoot.path, 'user'))
        ..createSync();
      File(p.join(user.path, '001.png')).writeAsBytesSync(png);

      await MangaImporter.importFromImageFolder(
        db: db,
        imageDirPath: user.path,
        title: 'user folder',
      );
      expect(File(p.join(user.path, '001.png')).readAsBytesSync(), png);
    });
  });

  test(
    'image folder imports immediately readable empty-OCR manga in natural order',
    () async {
      final Directory source = Directory(p.join(srcRoot.path, 'raw'))
        ..createSync(recursive: true);
      for (final String name in <String>['10.png', '2.png', '1.png']) {
        File(
          p.join(source.path, name),
        ).writeAsBytesSync(img.encodePng(img.Image(width: 80, height: 120)));
      }

      final String bookKey = await MangaImporter.importFromImageFolder(
        db: db,
        imageDirPath: source.path,
        title: 'Raw Manga',
      );
      final EpubBookRow row = (await db.getEpubBook(bookKey))!;
      final Map<String, Object?> json = _readMangaJson(
        rootRegistry.localPathOrEmpty(row.extractDir),
      );
      final List<Object?> pages = json['pages']! as List<Object?>;
      expect(
        pages.map((Object? page) => (page! as Map)['url']).toList(),
        <String>['images/1.png', 'images/2.png', 'images/10.png'],
      );
      expect(
        pages.every(
          (Object? page) => ((page! as Map)['blocks'] as List).isEmpty,
        ),
        isTrue,
      );
      expect(row.format, 'manga');
      expect(row.coverPath, 'images/1.png');
    },
  );

  test('rollback on bad JSON: no orphan row, no orphan dir', () async {
    final Directory srcDir = Directory(p.join(srcRoot.path, 'bad'))
      ..createSync(recursive: true);
    Directory(p.join(srcDir.path, 'images')).createSync(recursive: true);
    File(p.join(srcDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    final String mokuro = p.join(srcDir.path, 'bad.mokuro');
    File(mokuro).writeAsStringSync('{ this is not json');

    await expectLater(
      MangaImporter.importFromMokuroPath(db: db, mokuroPath: mokuro),
      throwsA(isA<Object>()),
    );

    expect(await db.getAllEpubBooks(), isEmpty);
    // 无残留书目录。
    final Directory booksRoot = Directory(
      p.join(appDocDir.path, 'fushi_books'),
    );
    final bool hasResidual =
        booksRoot.existsSync() &&
        booksRoot.listSync().whereType<Directory>().isNotEmpty;
    expect(
      hasResidual,
      isFalse,
      reason: 'failed import must not leave any manga directory',
    );
  });

  test(
    'same-basename pages in different subdirs do not alias (ERRATA H2)',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'multivol'))
        ..createSync(recursive: true);
      Directory(p.join(srcDir.path, 'vol1')).createSync(recursive: true);
      Directory(p.join(srcDir.path, 'vol2')).createSync(recursive: true);
      File(
        p.join(srcDir.path, 'vol1', 'p001.jpg'),
      ).writeAsBytesSync(<int>[1, 1]);
      File(
        p.join(srcDir.path, 'vol2', 'p001.jpg'),
      ).writeAsBytesSync(<int>[2, 2]);
      final Map<String, Object?> payload = <String, Object?>{
        'version': '0.2.0',
        'title': 'multivol',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'vol1/p001.jpg',
            'blocks': <Object?>[],
          },
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'vol2/p001.jpg',
            'blocks': <Object?>[],
          },
        ],
      };
      final String mokuro = p.join(srcDir.path, 'multivol.mokuro');
      File(mokuro).writeAsStringSync(jsonEncode(payload));

      final String bookKey = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: mokuro,
      );
      final EpubBookRow row = (await db.getEpubBook(bookKey))!;

      final File f1 = File(
        p.join(
          rootRegistry.localPathOrEmpty(row.extractDir),
          'images',
          'vol1',
          'p001.jpg',
        ),
      );
      final File f2 = File(
        p.join(
          rootRegistry.localPathOrEmpty(row.extractDir),
          'images',
          'vol2',
          'p001.jpg',
        ),
      );
      expect(f1.existsSync(), isTrue, reason: 'vol1 页应独立落盘');
      expect(f2.existsSync(), isTrue, reason: 'vol2 页应独立落盘');
      expect(f1.readAsBytesSync(), <int>[1, 1]);
      expect(f2.readAsBytesSync(), <int>[2, 2]);

      final List<Object?> pages =
          _readMangaJson(rootRegistry.localPathOrEmpty(row.extractDir))['pages']
              as List<Object?>;
      final String u0 = (pages[0] as Map<String, Object?>)['url'] as String;
      final String u1 = (pages[1] as Map<String, Object?>)['url'] as String;
      expect(u0, isNot(u1), reason: '两页 url 必须各自独立，不能 alias 到同一图');
      expect(u0.split('/').contains('vol1'), isTrue);
      expect(u1.split('/').contains('vol2'), isTrue);
    },
  );

  test(
    'manga.json urls use forward slashes (portable), never backslashes',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'slashtest'))
        ..createSync(recursive: true);
      Directory(p.join(srcDir.path, 'sub')).createSync(recursive: true);
      File(p.join(srcDir.path, 'sub', 'p001.jpg')).writeAsBytesSync(<int>[1]);
      final Map<String, Object?> payload = <String, Object?>{
        'version': '0.2.0',
        'title': 'slashtest',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'sub/p001.jpg',
            'blocks': <Object?>[],
          },
        ],
      };
      final String mokuro = p.join(srcDir.path, 'slashtest.mokuro');
      File(mokuro).writeAsStringSync(jsonEncode(payload));

      final String bookKey = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: mokuro,
      );
      final EpubBookRow row = (await db.getEpubBook(bookKey))!;
      final String u0 =
          ((_readMangaJson(
                        rootRegistry.localPathOrEmpty(row.extractDir),
                      )['pages']
                      as List<Object?>)[0]
                  as Map<String, Object?>)['url']
              as String;
      expect(
        u0,
        'images/sub/p001.jpg',
        reason: 'url 必须是正斜杠相对路径，含 images/ 前缀 + 保留子目录',
      );
      expect(u0.contains('\\'), isFalse, reason: 'url 绝不能含反斜杠（不可移植）');
      expect(
        File(
          p.join(
            rootRegistry.localPathOrEmpty(row.extractDir),
            'images',
            'sub',
            'p001.jpg',
          ),
        ).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'colliding sanitized paths get unique dest (no alias, ERRATA H2/LOW)',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'collide'))
        ..createSync(recursive: true);
      Directory(p.join(srcDir.path, 'images')).createSync(recursive: true);
      File(
        p.join(srcDir.path, 'images', 'a.jpg'),
      ).writeAsBytesSync(<int>[1, 1]);
      File(p.join(srcDir.path, 'a.jpg')).writeAsBytesSync(<int>[2, 2]);
      final Map<String, Object?> payload = <String, Object?>{
        'version': '0.2.0',
        'title': 'collide',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'images/a.jpg',
            'blocks': <Object?>[],
          },
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'a.jpg',
            'blocks': <Object?>[],
          },
        ],
      };
      final String mokuro = p.join(srcDir.path, 'collide.mokuro');
      File(mokuro).writeAsStringSync(jsonEncode(payload));

      final String bookKey = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: mokuro,
      );
      final EpubBookRow row = (await db.getEpubBook(bookKey))!;
      final List<Object?> pages =
          _readMangaJson(rootRegistry.localPathOrEmpty(row.extractDir))['pages']
              as List<Object?>;
      final String u0 = (pages[0] as Map<String, Object?>)['url'] as String;
      final String u1 = (pages[1] as Map<String, Object?>)['url'] as String;
      expect(u0, isNot(u1), reason: 'sanitize 碰撞的两页 url 必须去重不 alias');
      final File f0 = File(
        p.joinAll(<String>[
          rootRegistry.localPathOrEmpty(row.extractDir),
          ...u0.split('/'),
        ]),
      );
      final File f1 = File(
        p.joinAll(<String>[
          rootRegistry.localPathOrEmpty(row.extractDir),
          ...u1.split('/'),
        ]),
      );
      expect(f0.existsSync(), isTrue);
      expect(f1.existsSync(), isTrue);
      expect(f0.readAsBytesSync(), <int>[1, 1]);
      expect(f1.readAsBytesSync(), <int>[2, 2]);
    },
  );

  test(
    'duplicate title gets numeric suffix bookKey, never overwrites',
    () async {
      final String first = _writeValidSample(
        p.join(srcRoot.path, 'one'),
        title: 'dupe',
      );
      final String second = _writeValidSample(
        p.join(srcRoot.path, 'two'),
        title: 'dupe',
      );

      final String key1 = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: first,
      );
      final String key2 = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: second,
      );

      expect(key1, isNot(key2));
      final EpubBookRow r1 = (await db.getEpubBook(key1))!;
      final EpubBookRow r2 = (await db.getEpubBook(key2))!;
      expect(r1.title, 'dupe');
      expect(r2.title, 'dupe (2)');
      expect((await db.getAllEpubBooks()).length, 2);
    },
  );

  test(
    'title/volume are combined so each volume gets a unique identity',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'series'))
        ..createSync(recursive: true);
      Directory(p.join(srcDir.path, 'images')).createSync(recursive: true);
      File(
        p.join(srcDir.path, 'images', 'p001.jpg'),
      ).writeAsBytesSync(<int>[1]);
      final Map<String, Object?> payload = <String, Object?>{
        'version': '0.2.0',
        'title': 'My Series',
        'volume': 'Vol.1',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'images/p001.jpg',
            'blocks': <Object?>[],
          },
        ],
      };
      final String mokuro = p.join(srcDir.path, 'anything.mokuro');
      File(mokuro).writeAsStringSync(jsonEncode(payload));

      final String bookKey = await MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: mokuro,
      );
      final EpubBookRow row = (await db.getEpubBook(bookKey))!;
      expect(row.title, 'My Series Vol.1');
    },
  );

  test('explicit title overrides the mokuro-derived title', () async {
    final String mokuro = _writeValidSample(
      p.join(srcRoot.path, 'x'),
      title: 'ignored',
    );

    final String bookKey = await MangaImporter.importFromMokuroPath(
      db: db,
      mokuroPath: mokuro,
      title: 'User Chosen Title',
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    expect(row.title, 'User Chosen Title');
  });

  test('rejects path traversal in img_path (no row, no dir)', () async {
    final Directory srcDir = Directory(p.join(srcRoot.path, 'evil'))
      ..createSync(recursive: true);
    Directory(p.join(srcDir.path, 'images')).createSync(recursive: true);
    File(p.join(srcDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    final Map<String, Object?> payload = <String, Object?>{
      'version': '0.2.0',
      'title': 'evil',
      'pages': <Object?>[
        <String, Object?>{
          'img_width': 1200,
          'img_height': 1700,
          'img_path': '../../etc/passwd',
          'blocks': <Object?>[],
        },
      ],
    };
    final String mokuro = p.join(srcDir.path, 'evil.mokuro');
    File(mokuro).writeAsStringSync(jsonEncode(payload));

    await expectLater(
      MangaImporter.importFromMokuroPath(db: db, mokuroPath: mokuro),
      throwsA(isA<MangaImportException>()),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test(
    'missing page image gives a readable error and no partial import',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'missing'))
        ..createSync(recursive: true);
      // images/ dir exists (passes canImport) but the referenced page file does not.
      Directory(p.join(srcDir.path, 'images')).createSync(recursive: true);
      File(
        p.join(srcDir.path, 'images', 'p001.jpg'),
      ).writeAsBytesSync(<int>[1]);
      final Map<String, Object?> payload = <String, Object?>{
        'version': '0.2.0',
        'title': 'missing',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'images/p001.jpg',
            'blocks': <Object?>[],
          },
          <String, Object?>{
            'img_width': 1200,
            'img_height': 1700,
            'img_path': 'images/does_not_exist.jpg',
            'blocks': <Object?>[],
          },
        ],
      };
      final String mokuro = p.join(srcDir.path, 'missing.mokuro');
      File(mokuro).writeAsStringSync(jsonEncode(payload));

      await expectLater(
        MangaImporter.importFromMokuroPath(db: db, mokuroPath: mokuro),
        throwsA(isA<MangaImportException>()),
      );
      expect(await db.getAllEpubBooks(), isEmpty);
    },
  );

  test(
    'not-a-manga-folder (.mokuro with no sibling images) is rejected',
    () async {
      final Directory srcDir = Directory(p.join(srcRoot.path, 'nofolder'))
        ..createSync(recursive: true);
      final String mokuro = p.join(srcDir.path, 'x.mokuro');
      File(mokuro).writeAsStringSync('{"pages":[]}');

      await expectLater(
        MangaImporter.importFromMokuroPath(db: db, mokuroPath: mokuro),
        throwsA(isA<MangaImportException>()),
      );
    },
  );

  test(
    'user cancelling the duplicate dialog bubbles as cancellation',
    () async {
      final String first = _writeValidSample(
        p.join(srcRoot.path, 'c1'),
        title: 'same',
      );
      final String second = _writeValidSample(
        p.join(srcRoot.path, 'c2'),
        title: 'same',
      );

      await MangaImporter.importFromMokuroPath(db: db, mokuroPath: first);

      await expectLater(
        MangaImporter.importFromMokuroPath(
          db: db,
          mokuroPath: second,
          policy: DuplicatePolicy.ask(
            (String _) async => DuplicateChoice.cancel,
          ),
        ),
        throwsA(isA<DuplicateImportCancelledException>()),
      );
      // 取消后不落第二本。
      expect((await db.getAllEpubBooks()).length, 1);
    },
  );

  // ── BUG-1830：mokuro 的两种 img_path 惯例必须都能导入 ────────────────────
  // 之前页图根被硬编码成「`.mokuro` 同级」，卷子目录布局（裸 img_path）解析成
  // `<父目录>/<裸文件名>`，必然 `Missing manga page image`；而准入判定会往下探一层
  // 子目录、把这种布局判为「可导入」——门放行、执行必失败。

  test('卷子目录布局（裸 img_path）从 <卷名>/ 解析页图并成功导入', () async {
    final String mokuro = _writeVolumeSubdirSample(
      p.join(srcRoot.path, 'dlraw'),
      title: 'DLRAW Vol.1',
    );

    final String bookKey = await MangaImporter.importFromMokuroPath(
      db: db,
      mokuroPath: mokuro,
    );

    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    expect(row.format, 'manga');
    expect(row.chapterCount, 2);
    // 裸 img_path → destRel 只加 `images/` 前缀，不再带卷名一层。
    expect(row.coverPath, 'images/DLRAW.TO_00001.jpeg');
    final File cover = File(
      p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        'images',
        'DLRAW.TO_00001.jpeg',
      ),
    );
    expect(cover.existsSync(), isTrue);
    // 字节来自卷子目录里的真页图（不是同名空壳/别处文件）。
    expect(cover.readAsBytesSync(), <int>[11, 12, 13]);
    expect(
      File(
        p.join(
          rootRegistry.localPathOrEmpty(row.extractDir),
          'images',
          'DLRAW.TO_00002.jpeg',
        ),
      ).readAsBytesSync(),
      <int>[14, 15, 16],
    );
    final Map<String, Object?> json = _readMangaJson(
      rootRegistry.localPathOrEmpty(row.extractDir),
    );
    expect(
      (json['pages']! as List<Object?>)
          .map((Object? page) => (page! as Map)['url'])
          .toList(),
      <String>['images/DLRAW.TO_00001.jpeg', 'images/DLRAW.TO_00002.jpeg'],
    );
  });

  test('准入判定放行的卷子目录布局，执行也必须真能导入（门与执行不再两义）', () async {
    final String mokuro = _writeVolumeSubdirSample(
      p.join(srcRoot.path, 'gate'),
      title: 'Gate Vol.1',
    );

    // 门：探到一层子目录里有页图 → 放行（这一步一直是 true，从来不是 bug 所在）。
    expect(mangaImportCanImport(<String>[mokuro]), isTrue);
    // 执行：以前在这里抛 Missing manga page image，现在必须落库。
    final String bookKey = await MangaImporter.importFromMokuroPath(
      db: db,
      mokuroPath: mokuro,
    );
    expect((await db.getEpubBook(bookKey))!.format, 'manga');
  });

  test('卷子目录只绑自己那一卷，不会误取同批另一卷的同名页图', () async {
    // 一个批量目录里两卷共存，页名都叫 001.jpg（不带卷前缀的常见命名）。
    final Directory batch = Directory(p.join(srcRoot.path, 'batch'))
      ..createSync(recursive: true);
    for (final (String vol, List<int> bytes) in <(String, List<int>)>[
      ('A', <int>[1, 1, 1]),
      ('B', <int>[2, 2, 2]),
    ]) {
      Directory(p.join(batch.path, vol)).createSync(recursive: true);
      File(p.join(batch.path, vol, '001.jpg')).writeAsBytesSync(bytes);
      File(p.join(batch.path, '$vol.mokuro')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'Series $vol',
          'pages': <Object?>[
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': '001.jpg',
              'blocks': <Object?>[],
            },
          ],
        }),
      );
    }

    final String bookKey = await MangaImporter.importFromMokuroPath(
      db: db,
      mokuroPath: p.join(batch.path, 'A.mokuro'),
    );

    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    expect(
      File(
        p.join(
          rootRegistry.localPathOrEmpty(row.extractDir),
          'images',
          '001.jpg',
        ),
      ).readAsBytesSync(),
      <int>[1, 1, 1],
      reason: '候选根只有「就地」与「<卷名>/」两个，绝不能扫到 B/ 去',
    );
  });

  test('两种布局都不成立时，错误文案指名道姓列出搜过的目录', () async {
    final Directory srcDir = Directory(p.join(srcRoot.path, 'nowhere'))
      ..createSync(recursive: true);
    // 同级有一张不相干的图 → 准入判定仍放行，逼真复现「门放行」的前提。
    File(p.join(srcDir.path, 'cover.jpg')).writeAsBytesSync(<int>[9]);
    final String mokuro = p.join(srcDir.path, 'Vol9.mokuro');
    File(mokuro).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': '0.2.0',
        'title': 'Vol9',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 800,
            'img_height': 1200,
            'img_path': 'p001.jpg',
            'blocks': <Object?>[],
          },
        ],
      }),
    );

    expect(mangaImportCanImport(<String>[mokuro]), isTrue);
    await expectLater(
      MangaImporter.importFromMokuroPath(db: db, mokuroPath: mokuro),
      throwsA(
        isA<MangaImportException>().having(
          (MangaImportException e) => e.message,
          'message',
          allOf(
            contains('p001.jpg'),
            contains(srcDir.path),
            contains(p.join(srcDir.path, 'Vol9')),
          ),
        ),
      ),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  // 反馈 Wn0wo9OTVe：archive.org 老扫描多是 TIFF，阅读器（WebView）与封面（Flutter codec）
  // 都不认。导入时转成 PNG 落盘，manga.json 的 url / 封面都指向 PNG，像素无损。
  test('TIFF pages are transcoded to lossless PNG on import', () async {
    final Directory source = Directory(p.join(srcRoot.path, 'scan'))
      ..createSync(recursive: true);
    final img.Image gray = img.Image(width: 30, height: 50, numChannels: 1);
    for (final img.Pixel px in gray) {
      px.r = (px.x * 7 + px.y) % 256;
    }
    final img.Image rgb = img.Image(width: 40, height: 20);
    for (final img.Pixel px in rgb) {
      px
        ..r = px.x * 5
        ..g = px.y * 9
        ..b = 77;
    }
    File(p.join(source.path, '1.tif')).writeAsBytesSync(img.encodeTiff(gray));
    File(p.join(source.path, '2.TIFF')).writeAsBytesSync(img.encodeTiff(rgb));
    // 与 1.tif 转码后同名：去重后两页都在，互不覆盖。
    File(
      p.join(source.path, '1.png'),
    ).writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));

    final String bookKey = await MangaImporter.importFromImageFolder(
      db: db,
      imageDirPath: source.path,
      title: 'TIFF Scan',
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final List<Map<Object?, Object?>> pages =
        (_readMangaJson(rootRegistry.localPathOrEmpty(row.extractDir))['pages']!
                as List<Object?>)
            .cast<Map<Object?, Object?>>();
    final List<String> urls = pages
        .map((Map<Object?, Object?> page) => page['url']! as String)
        .toList();
    expect(urls, hasLength(3));
    expect(urls.every((String u) => u.endsWith('.png')), isTrue);
    expect(urls.toSet(), hasLength(3));
    expect(row.coverPath, urls.first);
    expect(
      Directory(rootRegistry.localPathOrEmpty(row.extractDir))
          .listSync(recursive: true)
          .whereType<File>()
          .where(
            (File f) => p.extension(f.path).toLowerCase().startsWith('.tif'),
          ),
      isEmpty,
    );

    Map<Object?, Object?> pageFrom(String sourceName) => pages.firstWhere(
      (Map<Object?, Object?> page) =>
          (page['url']! as String) != 'images/1.png' &&
          p.basenameWithoutExtension(page['url']! as String).toLowerCase() ==
              p.basenameWithoutExtension(sourceName).toLowerCase(),
    );
    img.Image decodedPage(Map<Object?, Object?> page) => img.decodePng(
      MangaStorage.destFile(
        rootRegistry.localPathOrEmpty(row.extractDir),
        page['url']! as String,
      ).readAsBytesSync(),
    )!;

    final Map<Object?, Object?> grayPage = pages.firstWhere(
      (Map<Object?, Object?> page) =>
          (page['img_width'] ?? page['width']) == 30,
    );
    final img.Image grayOut = decodedPage(grayPage);
    expect(grayOut.numChannels, 1);
    expect((grayOut.width, grayOut.height), (30, 50));
    expect(grayOut.getPixel(13, 29).r, (13 * 7 + 29) % 256);

    final img.Image rgbOut = decodedPage(pageFrom('2.TIFF'));
    expect((rgbOut.width, rgbOut.height), (40, 20));
    final img.Pixel probe = rgbOut.getPixel(11, 3);
    expect(<num>[probe.r, probe.g, probe.b], <num>[55, 27, 77]);
  });

  // 反馈 KeGIyJaGBm：JPEG XL 页（无损、有损、带透明、动画、坏文件）。夹具与原生解码测试共用。
  File jxlFixture(String name) => File(
    p.join('..', 'native', 'fushi_compute', 'testdata', 'jxl', '$name.jxl'),
  );

  test('JPEG XL pages are transcoded to PNG on import', () async {
    final Directory source = Directory(p.join(srcRoot.path, 'jxl'))
      ..createSync(recursive: true);
    const Map<String, ({int width, int height, int channels})> fixtures =
        <String, ({int width, int height, int channels})>{
          'gray_lossless': (width: 37, height: 53, channels: 1),
          'rgb_lossy_container': (width: 96, height: 64, channels: 3),
          'rgba_lossless': (width: 20, height: 10, channels: 4),
          'animation': (width: 16, height: 16, channels: 3),
        };
    for (final String name in fixtures.keys) {
      jxlFixture(name).copySync(p.join(source.path, '$name.jxl'));
    }
    final String bookKey = await MangaImporter.importFromImageFolder(
      db: db,
      imageDirPath: source.path,
      title: 'JXL Scan',
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
    final List<Map<Object?, Object?>> pages =
        (_readMangaJson(dir)['pages']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
    expect(pages, hasLength(fixtures.length));
    for (final Map<Object?, Object?> page in pages) {
      final String url = page['url']! as String;
      expect(p.extension(url), '.png');
      final ({int width, int height, int channels}) want =
          fixtures[p.basenameWithoutExtension(url)]!;
      final img.Image out = img.decodePng(
        MangaStorage.destFile(dir, url).readAsBytesSync(),
      )!;
      expect((out.width, out.height), (want.width, want.height));
      expect(out.numChannels, want.channels, reason: url);
      expect(page['img_width'] ?? page['width'], want.width);
    }
  });

  test('a damaged JPEG XL page fails the import instead of a blank page', () {
    final Directory source = Directory(p.join(srcRoot.path, 'jxl_bad'))
      ..createSync(recursive: true);
    final Uint8List bytes = jxlFixture('gray_lossless').readAsBytesSync();
    File(
      p.join(source.path, '1.jxl'),
    ).writeAsBytesSync(Uint8List.sublistView(bytes, 0, bytes.length ~/ 2));
    return expectLater(
      MangaImporter.importFromImageFolder(
        db: db,
        imageDirPath: source.path,
        title: 'Bad JXL',
      ),
      throwsA(isA<MangaImportException>()),
    );
  });
}
