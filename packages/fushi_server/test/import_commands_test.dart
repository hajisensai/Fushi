/// `import epub|manga|text|auto` 与 `books backfill-isbn` 的端到端契约：临时数据目录 +
/// 真 FushiDatabase，命令跑完重新打开库核对落库行。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/commands/import_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';
import 'minimal_pdf.dart';

/// 1×1 PNG。
final List<int> _kPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  late CommandHarness h;
  late ImportCommands module;

  setUp(() async {
    h = await CommandHarness.create();
    module = ImportCommands();
  });

  tearDown(() => h.dispose());

  Future<List<EpubBookRow>> books() async {
    final FushiDatabase db = h.openDb();
    try {
      return await db.getAllEpubBooks();
    } finally {
      await db.close();
    }
  }

  group('import epub', () {
    test('导入一本 EPUB：books 表多一行，--json 报 imported 与 bookKey', () async {
      final String epub = p.join(h.tmp.path, 'in', 'a.epub');
      writeTestEpub(epub, '吾輩は猫である');

      expect(
        await h.run(module, <String>['import', 'epub', epub, '--json']),
        0,
        reason: '${h.err}',
      );
      final Map<String, Object?> json = h.json();
      expect(json['imported'], 1);
      expect(json['skipped'], 0);
      expect(json['failed'], 0);
      final List<Object?> items = json['items']! as List<Object?>;
      final Map<Object?, Object?> item = items.single! as Map<Object?, Object?>;
      expect(item['status'], 'imported');
      expect(item['domain'], 'book');
      expect(item['path'], epub);

      final List<EpubBookRow> rows = await books();
      expect(rows, hasLength(1));
      expect(rows.single.title, '吾輩は猫である');
      expect((item['bookKeys']! as List<Object?>).single, rows.single.bookKey);
      expect(rows.single.format, BookFormat.epub.dbValue);
      // 命令行导入 = 手动导入：不属于任何库根，不会被库根对账回收。
      expect(rows.single.sourceId, isNull);
    });

    test('Kindle 书与 EPUB 同一个子命令；import auto 按内容分书 / 漫画', () async {
      String sample(String name) => p.normalize(
        p.absolute(
          '..',
          '..',
          'native',
          'fushi_compute',
          'testdata',
          'kindle',
          name,
        ),
      );
      expect(
        await h.run(module, <String>[
          'import',
          'epub',
          sample('novel_kf8.azw3'),
        ]),
        0,
        reason: '${h.err}',
      );
      expect((await books()).single.title, '試験の本');
      expect(
        (await routeAutoImport(sample('novel_kf7.mobi'))).kind,
        AutoImportKind.novel,
      );
      expect(
        (await routeAutoImport(sample('comic_joint.mobi'))).kind,
        AutoImportKind.mangaLocal,
      );
    });

    test('同名再导一次按 DuplicatePolicy.skip() 跳过：不报错、不出副本', () async {
      final String epub = p.join(h.tmp.path, 'a.epub');
      writeTestEpub(epub, 'Same');
      expect(await h.run(module, <String>['import', 'epub', epub]), 0);
      expect(
        await h.run(module, <String>['import', 'epub', epub, '--json']),
        0,
      );
      expect(h.json()['skipped'], 1);
      expect(h.json()['imported'], 0);
      expect(await books(), hasLength(1));
    });

    test('目录输入递归收全部 .epub', () async {
      final String dir = p.join(h.tmp.path, 'lib');
      writeTestEpub(p.join(dir, 'a.epub'), 'A');
      writeTestEpub(p.join(dir, 'sub', 'b.epub'), 'B');
      expect(await h.run(module, <String>['import', 'epub', dir, '--json']), 0);
      expect(h.json()['imported'], 2);
      expect((await books()).map((EpubBookRow b) => b.title).toSet(), <String>{
        'A',
        'B',
      });
    });

    test('坏 EPUB 记 failed、退出码是「部分成功」，不影响同批其它书', () async {
      final String good = p.join(h.tmp.path, 'good.epub');
      final String bad = p.join(h.tmp.path, 'bad.epub');
      writeTestEpub(good, 'Good');
      File(bad).writeAsStringSync('not a zip');
      expect(
        await h.run(module, <String>['import', 'epub', bad, good, '--json']),
        kExitPartial,
      );
      expect(h.json()['imported'], 1);
      expect(h.json()['failed'], 1);
      expect((await books()).single.title, 'Good');
    });

    test('找不到输入 → 66，什么都不导', () async {
      final String good = p.join(h.tmp.path, 'good.epub');
      writeTestEpub(good, 'Good');
      expect(
        await h.run(module, <String>[
          'import',
          'epub',
          good,
          p.join(h.tmp.path, 'nope.epub'),
        ]),
        66,
      );
      expect(h.err.toString(), contains('nope.epub'));
      expect(
        Directory(h.dataDir).existsSync(),
        isFalse,
        reason: '输入校验在打开数据目录之前',
      );
    });

    test('用法错误 → 64：缺子命令 / 缺路径 / 不是 .epub', () async {
      expect(await h.run(module, <String>['import']), 64);
      expect(await h.run(module, <String>['import', 'epub']), 64);
      final File txt = File(p.join(h.tmp.path, 'a.txt'))
        ..writeAsStringSync('x');
      expect(await h.run(module, <String>['import', 'epub', txt.path]), 64);
    });

    test('缺配置文件 → 66', () async {
      final CommandHarness bare = await CommandHarness.create(
        withConfig: false,
      );
      try {
        final String epub = p.join(bare.tmp.path, 'a.epub');
        writeTestEpub(epub, 'A');
        expect(
          await bare.run(ImportCommands(), <String>['import', 'epub', epub]),
          66,
        );
      } finally {
        await bare.dispose();
      }
    });
  });

  group('import text', () {
    test('--title 生效，入库为 EPUB', () async {
      final File txt = File(p.join(h.tmp.path, 'novel.txt'))
        ..writeAsStringSync('第一章\n本文。\n');
      expect(
        await h.run(module, <String>[
          'import',
          'text',
          txt.path,
          '--title',
          '自定义书名',
          '--json',
        ]),
        0,
        reason: '${h.err}',
      );
      expect(h.json()['imported'], 1);
      final EpubBookRow row = (await books()).single;
      expect(row.title, '自定义书名');
    });

    test('缺省标题取文件名；--title 配多个输入 → 64；不支持的扩展名 → 64', () async {
      final File a = File(p.join(h.tmp.path, 'a.md'))..writeAsStringSync('# A');
      final File b = File(p.join(h.tmp.path, 'b.md'))..writeAsStringSync('# B');
      expect(
        await h.run(module, <String>[
          'import',
          'text',
          a.path,
          b.path,
          '--title',
          'x',
        ]),
        64,
      );
      final File bin = File(p.join(h.tmp.path, 'x.bin'))
        ..writeAsBytesSync(<int>[0]);
      expect(await h.run(module, <String>['import', 'text', bin.path]), 64);
      expect(await h.run(module, <String>['import', 'text', a.path]), 0);
      expect((await books()).single.title, 'a');
    });
  });

  group('import manga', () {
    test('mokuro 卷目录 → 一行漫画', () async {
      final String vol = p.join(h.tmp.path, 'manga', 'Vol1');
      writeTestMokuro(vol, 'Vol1');
      expect(
        await h.run(module, <String>[
          'import',
          'manga',
          p.dirname(vol),
          '--json',
        ]),
        0,
        reason: '${h.err}',
      );
      expect(h.json()['imported'], 1);
      final EpubBookRow row = (await books()).single;
      expect(row.format, BookFormat.manga.dbValue);
      expect(row.title, 'Vol1');
    });

    test('单个 .mokuro 文件 + --title', () async {
      final String vol = p.join(h.tmp.path, 'Vol2');
      writeTestMokuro(vol, 'Vol2');
      expect(
        await h.run(module, <String>[
          'import',
          'manga',
          p.join(vol, 'Vol2.mokuro'),
          '--title',
          '第二卷',
        ]),
        0,
      );
      expect((await books()).single.title, '第二卷');
    });

    test('不是漫画卷的文件记 failed → 1', () async {
      final File txt = File(p.join(h.tmp.path, 'a.txt'))
        ..writeAsStringSync('x');
      expect(
        await h.run(module, <String>['import', 'manga', txt.path, '--json']),
        1,
      );
      expect(h.json()['failed'], 1);
    });
  });

  group('import auto', () {
    test('混合输入按域分派：EPUB 进书、mokuro 目录进漫画', () async {
      final String epub = p.join(h.tmp.path, 'a.epub');
      writeTestEpub(epub, 'Auto Book');
      final String vol = p.join(h.tmp.path, 'm', 'AutoVol');
      writeTestMokuro(vol, 'AutoVol');
      expect(
        await h.run(module, <String>['import', 'auto', epub, vol, '--json']),
        0,
        reason: '${h.err}',
      );
      final List<Object?> items = h.json()['items']! as List<Object?>;
      expect(
        <Object?>[
          for (final Object? i in items)
            (i! as Map<Object?, Object?>)['domain'],
        ],
        <Object?>['book', 'manga'],
      );
      final Map<String, String> formats = <String, String>{
        for (final EpubBookRow b in await books()) b.title: b.format,
      };
      expect(formats, <String, String>{
        'Auto Book': 'epub',
        'AutoVol': 'manga',
      });
    });

    test('认不出的文件记 failed（unknown）', () async {
      final File f = File(p.join(h.tmp.path, 'x.bin'))
        ..writeAsBytesSync(<int>[0]);
      expect(
        await h.run(module, <String>['import', 'auto', f.path, '--json']),
        1,
      );
      final Map<Object?, Object?> item =
          (h.json()['items']! as List<Object?>).single!
              as Map<Object?, Object?>;
      expect(item['domain'], 'unknown');
      expect(item['error'], contains('.bin'));
    });

    test(
      '坏 PDF 在服务端如实报 documentUnreadable（文档打不开），不按 unsupportedOnThisHost 挡',
      () async {
        final File pdf = File(p.join(h.tmp.path, 'a.pdf'))
          ..writeAsStringSync('%PDF-1.4');
        expect(
          await h.run(module, <String>['import', 'auto', pdf.path, '--json']),
          1,
        );
        final Map<Object?, Object?> item =
            (h.json()['items']! as List<Object?>).single!
                as Map<Object?, Object?>;
        expect(item['error'], startsWith('documentUnreadable'));
      },
    );

    test('真 PDF 在服务端经引擎 PdfImporter 入库（format=pdf）', () async {
      final File pdf = File(p.join(h.tmp.path, 'scan.pdf'))
        ..writeAsBytesSync(minimalOnePagePdf());
      expect(
        await h.run(module, <String>['import', 'auto', pdf.path, '--json']),
        0,
      );
      final List<EpubBookRow> rows = await books();
      expect(rows, hasLength(1));
      expect(rows.single.format, BookFormat.pdf.dbValue);
    });
  });

  // BUG-6850：一包多本里有坏书时，其余照样入库、逐本报结果。
  group('import auto 一包多本', () {
    List<(String, Object?)> itemsOf() => <(String, Object?)>[
      for (final Object? i in h.json()['items']! as List<Object?>)
        (
          p.basename('${(i! as Map<Object?, Object?>)['path']}'),
          (i as Map<Object?, Object?>)['status'],
        ),
    ];

    test('目录里中间一本 EPUB 坏了：后面的照样入库，退出码 11；重跑其余按重复跳过', () async {
      final String dir = p.join(h.tmp.path, 'lib');
      for (final String name in <String>['1', '2', '4', '5']) {
        writeTestEpub(p.join(dir, '$name.epub'), 'Book $name');
      }
      File(p.join(dir, '3.epub')).writeAsStringSync('not a zip');

      expect(
        await h.run(module, <String>['import', 'auto', dir, '--json']),
        kExitPartial,
        reason: '${h.err}',
      );
      expect(h.json()['imported'], 4);
      expect(h.json()['failed'], 1);
      expect(itemsOf(), <(String, Object?)>[
        ('1.epub', 'imported'),
        ('2.epub', 'imported'),
        ('3.epub', 'failed'),
        ('4.epub', 'imported'),
        ('5.epub', 'imported'),
      ]);
      final List<EpubBookRow> rows = await books();
      expect(rows.map((EpubBookRow b) => b.title).toSet(), <String>{
        'Book 1',
        'Book 2',
        'Book 4',
        'Book 5',
      });
      expect(<Object?>{
        for (final Object? i in h.json()['items']! as List<Object?>)
          ...(i! as Map<Object?, Object?>)['bookKeys']! as List<Object?>,
      }, rows.map((EpubBookRow b) => b.bookKey).toSet());

      expect(
        await h.run(module, <String>['import', 'auto', dir, '--json']),
        kExitPartial,
      );
      expect(h.json()['skipped'], 4);
      expect(h.json()['failed'], 1);
      expect(await books(), hasLength(4));
    });

    // archive 按乱掉的偏移切缓冲，抛的是 RangeError（Error），逐本的 `on Exception` 接不住。
    for (final String command in <String>['auto', 'epub']) {
      test('import $command：EPUB 的 zip 中央目录缺一段，按坏文件报，后面的照样入库', () async {
        final String dir = p.join(h.tmp.path, 'lib');
        for (final String name in <String>['1', '2', '4', '5']) {
          writeTestEpub(p.join(dir, '$name.epub'), 'Book $name');
        }
        final File bad = File(p.join(dir, '3.epub'));
        writeTestEpub(
          bad.path,
          'Book 3',
          body: List<String>.generate(500, (int i) => 'w$i').join(' '),
        );
        final List<int> bytes = bad.readAsBytesSync();
        // 尾记录 22 字节，往前是最后一条中央目录记录。
        final int cut = bytes.length - 83;
        bad.writeAsBytesSync(<int>[
          ...bytes.sublist(0, cut),
          ...bytes.sublist(cut + 16),
        ]);

        expect(
          await h.run(module, <String>['import', command, dir, '--json']),
          kExitPartial,
          reason: '${h.err}',
        );
        expect(itemsOf(), <(String, Object?)>[
          ('1.epub', 'imported'),
          ('2.epub', 'imported'),
          ('3.epub', 'failed'),
          ('4.epub', 'imported'),
          ('5.epub', 'imported'),
        ]);
        // 稳定原因码（与坏 PDF、坏漫画包、app 同一个）在前，具体坏在哪里跟在后面。
        expect(
          ((h.json()['items']! as List<Object?>)[2]!
              as Map<String, Object?>)['error'],
          startsWith('documentUnreadable: Corrupt zip directory'),
        );
        expect(await books(), hasLength(4));
      });
    }

    test('漫画目录里一卷图包坏了：其余卷照样入库', () async {
      final String dir = p.join(h.tmp.path, 'vols');
      Directory(dir).createSync();
      File(p.join(dir, 'a.cbz')).writeAsStringSync('not a zip');
      final Archive archive = Archive()
        ..addFile(ArchiveFile('001.png', _kPng.length, _kPng));
      File(
        p.join(dir, 'b.cbz'),
      ).writeAsBytesSync(ZipEncoder().encode(archive)!);
      expect(
        await h.run(module, <String>['import', 'auto', dir, '--json']),
        kExitPartial,
        reason: '${h.err}',
      );
      expect(itemsOf(), <(String, Object?)>[
        ('a.cbz', 'failed'),
        ('b.cbz', 'imported'),
      ]);
      expect((await books()).single.format, BookFormat.manga.dbValue);
    });

    test('漫画图包的 zip 中央目录缺一段：同样按坏文件报，其余卷照样入库', () async {
      final String dir = p.join(h.tmp.path, 'vols');
      Directory(dir).createSync();
      final Archive archive = Archive();
      for (int i = 0; i < 4; i++) {
        archive.addFile(ArchiveFile('00$i.png', _kPng.length, _kPng));
      }
      final List<int> good = ZipEncoder().encode(archive)!;
      File(p.join(dir, 'b.cbz')).writeAsBytesSync(good);
      // 尾记录 22 字节 + 最后一条中央目录记录 53 字节：从那条记录中间挖掉一段。
      final int cut = good.length - 22 - 53 + 8;
      final List<int> gapped = <int>[
        ...good.sublist(0, cut),
        ...good.sublist(cut + 16),
      ];
      expect(() => ZipDecoder().decodeBytes(gapped), throwsRangeError);
      File(p.join(dir, 'a.cbz')).writeAsBytesSync(gapped);
      expect(
        await h.run(module, <String>['import', 'auto', dir, '--json']),
        kExitPartial,
        reason: '${h.err}',
      );
      expect(itemsOf(), <(String, Object?)>[
        ('a.cbz', 'failed'),
        ('b.cbz', 'imported'),
      ]);
    });

    test('全坏：退出码 1；整包级的失败仍是输入自己一条', () async {
      final String dir = p.join(h.tmp.path, 'bad');
      Directory(dir).createSync();
      File(p.join(dir, 'a.epub')).writeAsStringSync('x');
      File(p.join(dir, 'b.epub')).writeAsStringSync('x');
      expect(await h.run(module, <String>['import', 'auto', dir, '--json']), 1);
      expect(h.json()['failed'], 2);

      final File zip = File(p.join(h.tmp.path, 'broken.zip'))
        ..writeAsStringSync('not a zip');
      expect(
        await h.run(module, <String>['import', 'auto', zip.path, '--json']),
        1,
      );
      expect(itemsOf(), <(String, Object?)>[('broken.zip', 'failed')]);
    });
  });

  group('routeAutoImport', () {
    test('单文件按扩展名', () async {
      File touch(String name) =>
          File(p.join(h.tmp.path, name))..writeAsStringSync('x');
      expect(
        (await routeAutoImport(touch('a.txt').path)).kind,
        AutoImportKind.novel,
      );
      expect(
        (await routeAutoImport(touch('a.cbz').path)).kind,
        AutoImportKind.mangaArchive,
      );
      expect(
        (await routeAutoImport(touch('v.mokuro').path)).kind,
        AutoImportKind.mangaLocal,
      );
      expect(
        (await routeAutoImport(touch('a.mp3').path)).kind,
        AutoImportKind.audiobook,
      );
      expect(
        (await routeAutoImport(touch('a.xyz').path)).kind,
        AutoImportKind.unsupported,
      );
      // 分卷包：第一卷当整个包交执行器解开，后续卷不单独导入。
      expect(
        (await routeAutoImport(touch('合集.7z.001').path)).kind,
        AutoImportKind.novel,
      );
      expect(
        (await routeAutoImport(touch('合集.7z.002').path)).kind,
        AutoImportKind.unsupported,
      );
      final String epub = p.join(h.tmp.path, 'b.epub');
      writeTestEpub(epub, 'B');
      expect((await routeAutoImport(epub)).kind, AutoImportKind.novel);
    });

    test('目录按内容：音频 → 有声书；mokuro → 漫画；EPUB + 封面图 → 书；纯页图 → 漫画', () async {
      Directory dir(String name, Map<String, List<int>> files) {
        final Directory d = Directory(p.join(h.tmp.path, name))
          ..createSync(recursive: true);
        files.forEach((String rel, List<int> bytes) {
          File(p.join(d.path, rel))
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        });
        return d;
      }

      final AutoImportRoute audio = (await routeAutoImport(
        dir('ab', <String, List<int>>{
          'b.txt': <int>[1],
          'b.srt': <int>[1],
          '01.mp3': <int>[1],
        }).path,
      ));
      expect(audio.kind, AutoImportKind.audiobook);
      expect(audio.files, hasLength(3));
      final String vol = p.join(h.tmp.path, 'mk');
      writeTestMokuro(vol, 'V');
      expect((await routeAutoImport(vol)).kind, AutoImportKind.mangaLocal);
      expect(
        (await routeAutoImport(
          dir('nv', <String, List<int>>{
            'a.txt': <int>[1],
            'cover.jpg': <int>[1],
          }).path,
        )).kind,
        AutoImportKind.novel,
      );
      expect(
        (await routeAutoImport(
          dir('pg', <String, List<int>>{
            '001.jpg': <int>[1],
            '002.jpg': <int>[1],
          }).path,
        )).kind,
        AutoImportKind.mangaLocal,
      );
      expect(
        (await routeAutoImport(dir('empty', <String, List<int>>{}).path)).kind,
        AutoImportKind.unsupported,
      );
    });
  });

  test('books backfill-isbn --json', () async {
    expect(
      await h.run(module, <String>['books', 'backfill-isbn', '--json']),
      0,
    );
    expect(h.json(), <String, Object?>{'written': 0});
    expect(await h.run(module, <String>['books']), 64);
  });
}
