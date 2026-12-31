import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_model_manifest.dart';
import 'package:fushi_server/src/backup/server_backup.dart';
import 'package:fushi_server/src/backup/server_restore_swap.dart';
import 'package:fushi_server/src/commands/backup_commands.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

/// 像普通用户那样列目录：属主没有读权限就拒绝。测试以 root 跑时（容器里）权限位拦不住真的列目录，
/// 「读不了的目录」按权限位判才在哪儿都成立。
List<FileSystemEntity> _listAsOwner(Directory dir) {
  const int ownerRead = 0x100;
  if (FileStat.statSync(dir.path).mode & ownerRead == 0) {
    throw FileSystemException('Permission denied', dir.path);
  }
  return dir.listSync(followLinks: false);
}

/// 整机备份 / 还原在几种常见部署下的缺口（BUG-6858）：受管区域是目录链接、`data_dir` 是挂载点、
/// 大量 0600 文件、还原后装回旧版、下载来的模型。
void main() {
  late CommandHarness h;
  const BackupModule module = BackupModule();

  setUp(() async => h = await CommandHarness.create());
  tearDown(() => h.dispose());

  String data(String rel) => p.joinAll(<String>[h.dataDir, ...rel.split('/')]);
  String outside(String rel) =>
      p.joinAll(<String>[h.tmp.path, 'big disk', ...rel.split('/')]);

  void write(String path, String content) => File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);

  /// 占 [bytes] 字节的文件（不真写内容）。
  void sized(String path, int bytes) {
    final RandomAccessFile f = (File(
      path,
    )..parent.createSync(recursive: true)).openSync(mode: FileMode.write);
    f
      ..truncateSync(bytes)
      ..closeSync();
  }

  String text(String path) => File(path).readAsStringSync();

  Future<Map<String, Object?>> ok(List<String> args) async {
    expect(
      await h.run(module, <String>['backup', ...args, '--json']),
      0,
      reason: '${h.err}',
    );
    return h.json();
  }

  Future<File> create({
    String name = 'b.zip',
    List<String> args = const <String>[],
  }) async {
    final File out = File(p.join(h.tmp.path, name));
    await ok(<String>['create', '-o', out.path, '--force', ...args]);
    return out;
  }

  Future<Map<String, Object?>> restore(File zip) =>
      ok(<String>['restore', zip.path, '--yes']);

  Map<String, Uint8List> entries(File zip) {
    final InputFileStream input = InputFileStream(zip.path);
    try {
      return <String, Uint8List>{
        for (final ArchiveFile f in ZipDecoder().decodeBuffer(input).files)
          f.name: Uint8List.fromList(f.content as List<int>),
      };
    } finally {
      input.closeSync();
    }
  }

  File rezip(String name, Map<String, List<int>> entries) {
    final Archive out = Archive();
    entries.forEach(
      (String entry, List<int> bytes) =>
          out.addFile(ArchiveFile(entry, bytes.length, bytes)),
    );
    return File(p.join(h.tmp.path, name))
      ..writeAsBytesSync(ZipEncoder().encode(out)!);
  }

  Future<void> setPref(String value) async {
    final FushiDatabase db = h.openDb();
    await (await ServerPrefs.open(db)).setRaw('marker', value);
    await db.close();
  }

  Future<String?> getPref() async {
    final FushiDatabase db = h.openDb();
    final String? v = await (await ServerPrefs.open(db)).getRaw('marker');
    await db.close();
    return v;
  }

  /// 把 [rel] 换成指向 [target] 的目录链接（原有内容先挪过去）。
  void linkOut(String rel, String target) {
    Directory(p.dirname(target)).createSync(recursive: true);
    Directory(data(rel)).existsSync()
        ? Directory(data(rel)).renameSync(target)
        : Directory(target).createSync(recursive: true);
    Link(data(rel)).createSync(target, recursive: true);
  }

  Map<String, String> tree(String root) => <String, String>{
    for (final FileSystemEntity e in Directory(
      root,
    ).listSync(recursive: true, followLinks: false))
      if (e is File) p.relative(e.path, from: root): e.readAsStringSync(),
  };

  /// 数据目录里的全部东西（二进制文件只看大小；锁与日志每条命令都会动，不算）。
  Map<String, String> treeOf(String root) => <String, String>{
    for (final FileSystemEntity e in Directory(
      root,
    ).listSync(recursive: true, followLinks: false))
      if (!<String>[
        'logs',
        'fushi_server.lock',
        'fushi_server.lock.owner',
      ].contains(p.split(p.relative(e.path, from: root)).first))
        p.relative(e.path, from: root): switch (e) {
          Link() => 'link ${e.targetSync()}',
          File() => 'file ${e.lengthSync()}',
          _ => 'dir',
        },
  };

  group('受管区域是目录链接', () {
    test('documents/ 整个链到别处：内容进包、清单照实', () async {
      await create();
      linkOut('documents', outside('docs'));
      write(data('documents/fushi_books/b.txt'), 'book');
      final File zip = await create();
      expect(
        entries(zip)['data/documents/fushi_books/b.txt'],
        utf8.encode('book'),
      );
      final ServerBackupManifest m = readServerBackupManifest(zip);
      expect(m.includesDocuments, isTrue);
      expect(m.skippedLinks, isEmpty);
      // 空间估算与「没变化就跳过」的指纹读的是同一份清单。
      expect(
        serverBackupSourceFiles(h.dataDir, includeDocuments: true),
        contains(data('documents/fushi_books/b.txt')),
      );
      // 备份写进链接指向的目录，下一份就会把它也打进去。
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          outside('docs/b.zip'),
        ]),
        64,
      );
    });

    test('区域里面的链接照跟；绕回自己、就是备份目录、断了的、不归本程序管的都不跟、都报出来', () async {
      await create();
      write(outside('one book/c.txt'), 'chapter');
      write(outside('films/film.mkv'), 'huge');
      write(data('backups/old.zip'), 'older backup');
      Directory(data('documents/fushi_books')).createSync(recursive: true);
      final Map<String, String> links = <String, String>{
        'documents/fushi_books/moved': outside('one book'),
        'documents/fushi_books/loop': data('documents'),
        'documents/fushi_books/up': h.tmp.path,
        'documents/fushi_books/gone': outside('unmounted'),
        'documents/fushi_books/backups': data('backups'),
        'films': outside('films'),
        'documents/my films': outside('films'),
      };
      links.forEach((String at, String to) => Link(data(at)).createSync(to));

      final File zip = await create();
      expect(
        entries(zip).keys.where(
          (String n) =>
              n.startsWith('data/documents/fushi_books/') ||
              n.contains('film') ||
              n.contains('old.zip'),
        ),
        <String>['data/documents/fushi_books/moved/c.txt'],
      );
      expect(readServerBackupManifest(zip).skippedLinks, <String>[
        'documents/fushi_books/backups',
        'documents/fushi_books/gone',
        'documents/fushi_books/loop',
        'documents/fushi_books/up',
        'documents/my films',
        'films',
      ]);
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          zip.path,
          '--force',
        ]),
        0,
      );
      expect(h.out.toString(), contains('documents/fushi_books/gone'));
    });

    test('还原带 documents/ 的包：落成真实目录，链接那头的东西一样不动', () async {
      await create();
      await setPref('before');
      linkOut('documents', outside('docs'));
      write(data('documents/fushi_books/b.txt'), 'book');
      final File zip = await create();
      write(data('documents/fushi_books/b.txt'), 'changed');
      write(outside('docs/family photos/a.jpg'), 'not ours');
      final Map<String, String> target = tree(outside('docs'));

      final Map<String, Object?> r = await restore(zip);
      expect(await getPref(), 'before');
      expect(FileSystemEntity.isLinkSync(data('documents')), isFalse);
      expect(text(data('documents/fushi_books/b.txt')), 'book');
      expect(tree(outside('docs')), target);
      expect((r['replacedLinks']! as Map<Object?, Object?>).keys, <String>[
        'documents',
      ]);
      expect(
        Link(p.join(r['previousData']! as String, 'documents')).targetSync(),
        outside('docs'),
      );
    });

    test('还原不带 documents/ 的包：链接留着，只换里面随包的状态目录', () async {
      await create();
      linkOut('documents', outside('docs'));
      write(data('documents/fushi_books/b.txt'), 'book');
      write(data('documents/dictionaryResources/d.txt'), 'packed dict');
      final File zip = await create(args: <String>['--no-documents']);
      expect(
        entries(zip).keys,
        contains('data/documents/dictionaryResources/d.txt'),
      );
      expect(
        entries(zip).keys,
        isNot(contains('data/documents/fushi_books/b.txt')),
      );
      write(data('documents/dictionaryResources/d.txt'), 'live dict');
      write(outside('docs/family photos/a.jpg'), 'not ours');

      final Map<String, Object?> r = await restore(zip);
      expect(Link(data('documents')).targetSync(), outside('docs'));
      expect(r['replacedLinks'], isEmpty);
      expect(tree(outside('docs')), <String, String>{
        p.join('fushi_books', 'b.txt'): 'book',
        p.join('dictionaryResources', 'd.txt'): 'packed dict',
        p.join('family photos', 'a.jpg'): 'not ours',
      });
      expect(
        text(
          p.join(
            r['previousData']! as String,
            'documents',
            'dictionaryResources',
            'd.txt',
          ),
        ),
        'live dict',
      );
    });

    test('documents/ 链到的盘没挂上：清单写不含 documents，还原时不去动它', () async {
      await create();
      Directory(data('documents')).deleteSync(recursive: true);
      Link(data('documents')).createSync(outside('unmounted'));
      final FushiDatabase db = h.openDb();
      final File zip = await createServerBackup(
        db: db,
        dataDir: h.dataDir,
        configFile: null,
        output: File(p.join(h.tmp.path, 'broken.zip')),
      );
      await db.close();
      final ServerBackupManifest m = readServerBackupManifest(zip);
      expect(m.includesDocuments, isFalse);
      expect(m.skippedLinks, <String>['documents']);
      Directory(outside('unmounted')).createSync(recursive: true);
      write(outside('unmounted/fushi_books/b.txt'), 'book');
      await restore(zip);
      expect(text(data('documents/fushi_books/b.txt')), 'book');
    });

    // 小盘放数据目录、大盘放大块内容：两边链到同一块盘的上下级目录。
    for (final String excluded in <String>['backups', 'cache', 'logs', 'tmp']) {
      test('$excluded/ 链到的目录里面放着 documents/：照常进包、还原回来', () async {
        await create();
        linkOut(excluded, outside('fushi'));
        linkOut('documents', outside('fushi/documents'));
        write(data('documents/fushi_books/b.txt'), 'book');
        write(data('documents/dictionaryResources/d.txt'), 'dict');
        write(data('$excluded/scratch.txt'), 'not data');
        final File zip = await create();
        expect(
          entries(zip).keys.where((String n) => n.endsWith('.txt')),
          unorderedEquals(<String>[
            'data/documents/fushi_books/b.txt',
            'data/documents/dictionaryResources/d.txt',
          ]),
        );
        final ServerBackupManifest m = readServerBackupManifest(zip);
        expect(m.includesDocuments, isTrue);
        expect(m.skippedLinks, isEmpty);

        final File state = await create(args: <String>['--no-documents']);
        await restore(state);
        expect(text(data('documents/dictionaryResources/d.txt')), 'dict');
        expect(text(data('documents/fushi_books/b.txt')), 'book');
      });
    }

    test('documents/ 链到的就是备份目录：不跟，清单写不含 documents', () async {
      await create();
      write(data('backups/old.zip'), 'older backup');
      Directory(data('documents')).deleteSync(recursive: true);
      Link(data('documents')).createSync(data('backups'));
      final FushiDatabase db = h.openDb();
      final File zip = await createServerBackup(
        db: db,
        dataDir: h.dataDir,
        configFile: null,
        output: File(p.join(h.tmp.path, 'b.zip')),
      );
      await db.close();
      final ServerBackupManifest m = readServerBackupManifest(zip);
      expect(m.includesDocuments, isFalse);
      expect(m.skippedLinks, <String>['documents']);
      expect(
        entries(zip).keys.where((String n) => n.contains('old.zip')),
        isEmpty,
      );
    });
  });

  // 大盘直接挂在受管区域上、或受管区域链到大盘的根：盘根有 root 专属的 lost+found。
  group('受管区域就是一块卷的根：操作系统的目录不进包、还原不碰', () {
    /// 普通用户读不了的 lost+found。还原会把它挪走，权限由 [CommandHarness.dispose] 恢复。
    void osDir(String at) {
      final String dir = p.join(at, 'lost+found');
      write(p.join(dir, 'os.txt'), 'not ours');
      Process.runSync('chmod', <String>['000', dir]);
    }

    for (final (String at, bool link) in <(String, bool)>[
      ('documents', true),
      ('documents', false),
      ('documents/fushi_books', true),
      ('documents/fushi_books/one book', true),
      ('documents/fushi_books/one book', false),
      ('documents/dictionaryResources', true),
      ('documents/anime_downloads', true),
      ('documents/anime_downloads', false),
      ('support/sync-data', true),
    ]) {
      test('$at${link ? ' 链到盘根' : ' 自己就是盘根'}', () async {
        await create();
        if (link) linkOut(at, outside('disk'));
        write(data('$at/f.txt'), 'data');
        osDir(data(at));
        for (final bool documents in <bool>[true, false]) {
          final FushiDatabase db = h.openDb();
          final File zip = await createServerBackup(
            db: db,
            dataDir: h.dataDir,
            configFile: h.configFile,
            output: File(p.join(h.tmp.path, 'b.zip')),
            includeDocuments: documents,
            list: _listAsOwner,
          );
          await db.close();
          expect(
            entries(zip).keys.where((String n) => n.contains('lost+found')),
            isEmpty,
          );
          if (documents) {
            expect(entries(zip).keys, contains('data/$at/f.txt'));
            expect(readServerBackupManifest(zip).includesDocuments, isTrue);
          } else {
            await restore(zip);
          }
          expect(readServerBackupManifest(zip).skippedLinks, isEmpty);
        }
      }, testOn: '!windows');
    }

    test('还原前算空间时也不去读它', () async {
      await create();
      linkOut('documents/dictionaryResources', outside('disk'));
      final File zip = await create(args: <String>['--no-documents']);
      osDir(outside('disk'));
      await restoreServerBackup(
        backup: zip,
        dataDir: h.dataDir,
        configFile: null,
        freeBytes: (_) => 1 << 40,
        volumeId: (String path) => path.contains('dictionaryResources') ? 2 : 1,
      );
    }, testOn: '!windows');

    test('别处同名的目录是用户的：照常进包', () async {
      await create();
      const String at = 'documents/fushi_books/a book/lost+found/c.txt';
      write(data(at), 'chapter');
      expect(entries(await create()).keys, contains('data/$at'));
    });
  });

  group('设备收件箱在链接那头', () {
    const String inbox = 'support/sync-data/fushi-data/__backups__';

    for (final String at in <String>['support', 'support/sync-data']) {
      test('$at 是链接：拷一份过来，原件不动，输出说清在哪', () async {
        await create();
        final File zip = await create();
        linkOut(at, outside('disk'));
        write(data('$inbox/phone/a.zip'), 'device copy');
        final String original = Directory(
          data(inbox),
        ).resolveSymbolicLinksSync();
        final Map<String, String> target = treeOf(outside('disk'));

        final Map<String, Object?> r = await restore(zip);
        expect(text(data('$inbox/phone/a.zip')), 'device copy');
        expect(FileSystemEntity.isLinkSync(data(at)), isFalse);
        expect(treeOf(outside('disk')), target);
        expect(r['deviceBackupsCopiedFrom'], original);

        // 把旧的那份放回去，收件箱还在里面。
        final String old = p.join(r['previousData']! as String, 'support');
        Directory(data('support')).deleteSync(recursive: true);
        FileSystemEntity.isLinkSync(old)
            ? Link(old).renameSync(data('support'))
            : Directory(old).renameSync(data('support'));
        expect(text(data('$inbox/phone/a.zip')), 'device copy');

        expect(
          await h.run(module, <String>['backup', 'restore', zip.path, '--yes']),
          0,
        );
        expect(h.out.toString(), contains('the originals are still in'));
        expect(h.out.toString(), contains(original));
        expect(h.out.toString(), isNot(contains('were not moved')));
      });
    }

    test('收件箱自己也是链接：新数据里照样链到原处', () async {
      await create();
      final File zip = await create();
      linkOut('support/sync-data', outside('disk'));
      write(outside('phones/a.zip'), 'device copy');
      Directory(p.dirname(data(inbox))).createSync(recursive: true);
      Link(data(inbox)).createSync('../../phones');
      final Map<String, Object?> r = await restore(zip);
      expect(text(data('$inbox/a.zip')), 'device copy');
      expect(
        Link(outside('disk/fushi-data/__backups__')).targetSync(),
        '../../phones',
      );
      expect(r['deviceBackupsCopiedFrom'], isNull);
    }, testOn: '!windows');

    test('不在链接那头：照旧随新数据搬，不留第二份', () async {
      await create();
      final File zip = await create();
      write(data('$inbox/phone/a.zip'), 'device copy');
      final Map<String, Object?> r = await restore(zip);
      expect(text(data('$inbox/phone/a.zip')), 'device copy');
      expect(r['deviceBackupsCopiedFrom'], isNull);
      expect(
        Directory(
          p.joinAll(<String>[
            r['previousData']! as String,
            ...inbox.split('/'),
          ]),
        ).existsSync(),
        isFalse,
      );
    });

    test('换到一半失败：撤回后原件还在，数据目录里不多东西', () async {
      await create();
      final File zip = await create();
      linkOut('support/sync-data', outside('disk'));
      write(data('$inbox/phone/a.zip'), 'device copy');
      final Map<String, String> before = treeOf(h.dataDir);
      final Map<String, String> target = treeOf(outside('disk'));
      debugBeforeServerRestoreRename = (String from, String to) {
        if (p.equals(to, data('support')) && from.contains('restore-staging')) {
          throw FileSystemException('no', to);
        }
      };
      addTearDown(() => debugBeforeServerRestoreRename = null);
      expect(
        await h.run(module, <String>['backup', 'restore', zip.path, '--yes']),
        65,
      );
      expect(treeOf(h.dataDir), before);
      expect(treeOf(outside('disk')), target);
    });

    test('拷过来要占的空间事先算进去（同一块盘也算）；链接没跟进去的不拷、不算', () async {
      await create();
      final File zip = await create();
      linkOut('support/sync-data', outside('disk'));
      sized(data('$inbox/phone/a.zip'), 90 << 20);
      Future<void> restoreInto(File zip, int free) => restoreServerBackup(
        backup: zip,
        dataDir: h.dataDir,
        configFile: null,
        freeBytes: (_) => free,
        volumeId: (_) => 1,
      );
      const int free = kBackupSpaceMarginBytes + (60 << 20);
      await expectLater(
        restoreInto(zip, free),
        throwsA(isA<ServerBackupException>()),
      );
      final Map<String, Uint8List> packed = entries(zip);
      await restoreInto(
        rezip('skipped.zip', <String, List<int>>{
          ...packed,
          'manifest.json': utf8.encode(
            jsonEncode(<String, Object?>{
              ...jsonDecode(utf8.decode(packed['manifest.json']!))
                  as Map<String, Object?>,
              'skippedLinks': <String>['support/sync-data'],
            }),
          ),
        }),
        free,
      );
      expect(Link(data('support/sync-data')).targetSync(), outside('disk'));
    });
  });

  group('备份时没跟进去的链接：还原时现场那份原样留着', () {
    /// 备份那一刻 [rel] 链到的盘没挂上；挂好之后里面有 `f.txt`。直接调备份函数：断着这几个链接时
    /// 命令行在建目录那一步就起不来，但 serve 在跑时拔掉盘照样会备份。
    Future<File> packWithout(String rel, {bool includeDocuments = true}) async {
      final String disk = outside('disk');
      if (Directory(data(rel)).existsSync()) {
        Directory(data(rel)).deleteSync(recursive: true);
      }
      Link(data(rel)).createSync(disk, recursive: true);
      final FushiDatabase db = h.openDb();
      final File zip = await createServerBackup(
        db: db,
        dataDir: h.dataDir,
        configFile: null,
        output: File(p.join(h.tmp.path, 'b.zip')),
        includeDocuments: includeDocuments,
      );
      await db.close();
      expect(readServerBackupManifest(zip).skippedLinks, <String>[rel]);
      write(p.join(disk, 'f.txt'), 'on the disk');
      return zip;
    }

    for (final (String rel, bool includeDocuments) in <(String, bool)>[
      ('documents/fushi_books', true),
      ('documents/dictionaryResources', true),
      ('documents/dictionaryResources', false),
      ('support/sync-data', true),
    ]) {
      test('$rel${includeDocuments ? '' : '，不带 documents/ 的包'}', () async {
        await create();
        write(data('documents/covers/c.txt'), 'cover');
        final File zip = await packWithout(
          rel,
          includeDocuments: includeDocuments,
        );
        final Map<String, Object?> r = await restore(zip);
        expect(Link(data(rel)).targetSync(), outside('disk'));
        expect(text(data('$rel/f.txt')), 'on the disk');
        expect(text(data('documents/covers/c.txt')), 'cover');
        expect(r['replacedLinks'], isEmpty);
        expect(
          await h.run(module, <String>['backup', 'restore', zip.path, '--yes']),
          0,
        );
        expect(h.out.toString(), isNot(contains('real folder')));
        expect(Link(data(rel)).targetSync(), outside('disk'));
      });
    }

    test('盘换成了数据目录里的真实目录：同样留着', () async {
      await create();
      final File zip = await packWithout('documents/fushi_books');
      Link(data('documents/fushi_books')).deleteSync();
      write(data('documents/fushi_books/f.txt'), 'copied back');
      await restore(zip);
      expect(text(data('documents/fushi_books/f.txt')), 'copied back');
    });

    test('外面一层是跟进去了的链接：新的真实目录里照样有它，链接那头不动', () async {
      await create();
      linkOut('documents', outside('docs'));
      write(data('documents/covers/c.txt'), 'cover');
      Link(data('documents/fushi_books')).createSync('../disk');
      final File zip = await create();
      expect(readServerBackupManifest(zip).skippedLinks, <String>[
        'documents/fushi_books',
      ]);
      write(outside('disk/f.txt'), 'on the disk');
      final Map<String, Object?> r = await restore(zip);
      expect(FileSystemEntity.isLinkSync(data('documents')), isFalse);
      expect(text(data('documents/covers/c.txt')), 'cover');
      expect(text(data('documents/fushi_books/f.txt')), 'on the disk');
      expect(Link(outside('docs/fushi_books')).targetSync(), '../disk');
      expect((r['replacedLinks']! as Map<Object?, Object?>).keys, <String>[
        'documents',
      ]);
    });

    test('设备收件箱在没跟进去的链接里、外面一层又是跟进去了的链接：一份都不丢', () async {
      await create();
      const String link = 'support/sync-data/fushi-data';
      linkOut('support/sync-data', outside('sync-data'));
      final File zip = await packWithout(link);
      write(outside('disk/__backups__/phone.zip'), 'device copy');
      await restore(zip);
      expect(text(data('$link/__backups__/phone.zip')), 'device copy');
      expect(text(outside('disk/__backups__/phone.zip')), 'device copy');
    });

    test('documents/ 整个没进包：里面的词典也不动', () async {
      await create();
      final File zip = await packWithout('documents');
      write(outside('disk/dictionaryResources/d.txt'), 'dict');
      await restore(zip);
      expect(text(data('documents/dictionaryResources/d.txt')), 'dict');
    });

    test('清单里写着数据目录外面的路径：不理会', () async {
      await create();
      final File zip = await create();
      write(outside('f.txt'), 'not ours');
      final Map<String, Uint8List> packed = entries(zip);
      final File forged = rezip('forged.zip', <String, List<int>>{
        ...packed,
        'manifest.json': utf8.encode(
          jsonEncode(<String, Object?>{
            ...jsonDecode(utf8.decode(packed['manifest.json']!))
                as Map<String, Object?>,
            'skippedLinks': <String>[
              '../big disk',
              outside(''),
              '',
              '.',
              'backups',
              'support/../../big disk',
            ],
          }),
        ),
      });
      await restore(forged);
      expect(text(outside('f.txt')), 'not ours');
      expect(File(data('support/fushi.db')).existsSync(), isTrue);
    });

    test('原来的链接在包里没有内容：不说它变成了真实目录', () async {
      await create();
      linkOut('documents/fushi_books', outside('empty'));
      final Map<String, Object?> r = await restore(await create());
      expect(r['replacedLinks'], isEmpty);
    });
  });

  group('动手之前先查', () {
    /// 让 [mounts]（相对数据目录）挪起来像挂载点；[code] 是系统报的错。
    void mounted(List<String> mounts, int code) {
      debugBeforeServerRestoreRename = (String from, String to) {
        if (mounts.any((String m) => p.equals(data(m), from)) &&
            !p.equals(p.dirname(from), p.dirname(to))) {
          throw FileSystemException('Rename failed', from, OSError('', code));
        }
      };
      addTearDown(() => debugBeforeServerRestoreRename = null);
    }

    for (final (String mount, int code) in <(String, int)>[
      ('documents', 18), // macOS：EXDEV
      ('documents', 16), // Linux：EBUSY
      ('documents/fushi_books', 16),
      ('support', 16),
    ]) {
      test('$mount 自己是挂载点（errno $code）：拒绝，说清是哪个、怎么办，什么都不动', () async {
        await create();
        write(data('documents/fushi_books/b.txt'), 'book');
        final File zip = await create();
        final Map<String, String> before = treeOf(h.dataDir);
        mounted(<String>[mount], code);
        expect(
          await h.run(module, <String>['backup', 'restore', zip.path, '--yes']),
          65,
        );
        expect(h.err.toString(), contains('${data(mount)} is itself a mount'));
        expect(h.err.toString(), contains('Unmount'));
        expect(treeOf(h.dataDir), before);
      });
    }

    test('documents/ 是挂载点、包里不带它：照常还原，只换里面的状态目录', () async {
      await create();
      write(data('documents/fushi_books/b.txt'), 'book');
      write(data('documents/dictionaryResources/d.txt'), 'packed');
      final File zip = await create(args: <String>['--no-documents']);
      write(data('documents/dictionaryResources/d.txt'), 'live');
      mounted(<String>['documents'], 18);
      await restore(zip);
      expect(text(data('documents/fushi_books/b.txt')), 'book');
      expect(text(data('documents/dictionaryResources/d.txt')), 'packed');
    }, testOn: '!windows');

    Future<void> restoreWith(
      File zip, {
      required int Function(String path) free,
      int Function(String path)? volume,
    }) => restoreServerBackup(
      backup: zip,
      dataDir: h.dataDir,
      configFile: null,
      freeBytes: free,
      volumeId: volume ?? (_) => 1,
    );
    Matcher refused(String about) => throwsA(
      isA<ServerBackupException>().having(
        (ServerBackupException e) => e.message,
        'message',
        allOf(contains('Not enough free space'), contains(about)),
      ),
    );

    test('整包解开放不下：动手之前就拒绝；刚好够就照常还原', () async {
      await create();
      sized(data('documents/fushi_books/b.bin'), 3 << 20);
      final File zip = await create();
      final int needed =
          entries(zip).entries
              .where(
                (MapEntry<String, Uint8List> e) => e.key.startsWith('data/'),
              )
              .fold(
                0,
                (int n, MapEntry<String, Uint8List> e) => n + e.value.length,
              ) +
          kBackupSpaceMarginBytes;
      final Map<String, String> before = treeOf(h.dataDir);
      await expectLater(
        restoreWith(zip, free: (_) => needed - 1),
        refused(h.dataDir),
      );
      expect(treeOf(h.dataDir), before);
      await restoreWith(zip, free: (_) => needed);
    });

    test('状态目录在另一块盘上：旧的拷过来、新的拷过去，两边都要算', () async {
      await create();
      linkOut('documents', outside('docs'));
      sized(data('documents/dictionaryResources/d.bin'), 1 << 20);
      final File zip = await create(args: <String>['--no-documents']);
      sized(data('documents/dictionaryResources/d.bin'), 9 << 20);
      sized(data('documents/fushi_books/b.bin'), 90 << 20);
      bool far(String path) => p.isWithin(
        Directory(outside('')).resolveSymbolicLinksSync(),
        Directory(path).resolveSymbolicLinksSync(),
      );
      int volume(String path) => far(path) ? 2 : 1;
      // 新包约 1 MB + 库；旧词典 9 MB 要拷到数据目录所在的盘。
      await expectLater(
        restoreWith(
          zip,
          free: (String path) =>
              far(path) ? 1 << 40 : kBackupSpaceMarginBytes + (8 << 20),
          volume: volume,
        ),
        refused(h.dataDir),
      );
      await expectLater(
        restoreWith(
          zip,
          free: (String path) => far(path) ? kBackupSpaceMarginBytes : 1 << 40,
          volume: volume,
        ),
        refused(data('documents/dictionaryResources')),
      );
      await restoreWith(
        zip,
        free: (_) => kBackupSpaceMarginBytes + (30 << 20),
        volume: volume,
      );
    });

    test('解包时才写满（查不到可用空间的平台）：报还原没动过数据，不抛出命令之外', () async {
      await create();
      final File zip = await create();
      final Map<String, Uint8List> packed = entries(zip);
      // 同一个名字既是文件又是目录：解到第二个时写不下去。
      final File bad = rezip('bad.zip', <String, List<int>>{
        ...packed,
        'data/x': utf8.encode('file'),
        'data/x/y': utf8.encode('below a file'),
      });
      final Map<String, String> before = treeOf(h.dataDir);
      expect(
        await h.run(module, <String>['backup', 'restore', bad.path, '--yes']),
        65,
      );
      expect(h.err.toString(), contains('left as it was'));
      expect(treeOf(h.dataDir), before);
    });
  });

  group('暂存与旧数据都在 data_dir 里', () {
    test('上级目录不可写（data_dir 是挂载点时同理）也还原得了，上级目录里不多东西', () async {
      await create();
      await setPref('before');
      final String parent = p.join(h.tmp.path, 'parent');
      final String target = p.join(parent, 'data');
      Directory(target).createSync(recursive: true);
      final File zip = await create();
      Process.runSync('chmod', <String>['555', parent]);
      try {
        final ServerRestoreResult r = await restoreServerBackup(
          backup: zip,
          dataDir: target,
          configFile: null,
        );
        expect(r.previousData, isNull);
        write(p.join(target, 'support', 'mine.txt'), 'x');
        final ServerRestoreResult again = await restoreServerBackup(
          backup: zip,
          dataDir: target,
          configFile: null,
          now: DateTime(2026, 1, 2, 3, 4, 5),
        );
        expect(
          again.previousData!.path,
          p.join(target, 'pre-restore', '20260102-030405'),
        );
        expect(
          File(
            p.join(again.previousData!.path, 'support', 'mine.txt'),
          ).existsSync(),
          isTrue,
        );
        expect(Directory(parent).listSync(), hasLength(1));
        expect(
          Directory(p.join(target, 'restore-staging')).existsSync(),
          isFalse,
        );
      } finally {
        Process.runSync('chmod', <String>['755', parent]);
      }
    }, testOn: '!windows');

    test('卷根目录里操作系统的 lost+found（读不了、挪不动）：备份跳过，还原留在原处', () async {
      await create();
      final Directory os = Directory(data('lost+found'))..createSync();
      Process.runSync('chmod', <String>['000', os.path]);
      try {
        final File zip = await create();
        await restore(zip);
        expect(os.existsSync(), isTrue);
      } finally {
        Process.runSync('chmod', <String>['755', os.path]);
      }
    }, testOn: '!windows');

    test('历次旧数据不进备份、再次还原时原地不动；更早版本留在旁边的旧目录也不碰', () async {
      await create();
      final Directory beside = Directory(
        '${h.dataDir}.pre-restore-20250101-000000',
      )..createSync();
      write(
        p.join(beside.path, 'support', 'fushi.db'),
        'older version kept it',
      );
      final File zip = await create();
      final String first = (await restore(zip))['previousData']! as String;
      final File second = await create(name: 'second.zip');
      expect(
        entries(second).keys.where((String n) => n.contains('pre-restore')),
        isEmpty,
      );
      expect(
        serverBackupSourceFiles(
          h.dataDir,
          includeDocuments: true,
        ).where((String f) => f.contains('pre-restore')),
        isEmpty,
      );
      final Map<String, Object?> r = await ok(<String>[
        'restore',
        second.path,
        '--yes',
      ]);
      expect(r['previousData'], isNot(first));
      expect(File(p.join(first, 'support', 'fushi.db')).existsSync(), isTrue);
      expect(beside.listSync(), hasLength(1));

      // 回到旧版后，旧版做的备份会把 pre-restore/ 打进来：还原时不认，也不挡还原。
      final File fromOld = rezip('old.zip', <String, List<int>>{
        ...entries(second),
        'data/pre-restore/x/support/fushi.db': utf8.encode('x'),
      });
      await restore(fromOld);
      expect(File(p.join(first, 'support', 'fushi.db')).existsSync(), isTrue);
      expect(Directory(data('pre-restore/x')).existsSync(), isFalse);
    });

    // BUG-6440-managed-sweep-deletes-user-files × BUG-6858-server-backup-restore-gaps：回收器靠「库是什么时候被换掉的」放过原地留下的文件，旧数据换了位置也要认得出来。
    test('不带文档库的备份还原后：还原之前就在的文件不被当孤儿收走，之后的孤儿照收', () async {
      await create();
      final File zip = await create(args: <String>['--no-documents']);
      File cover(String name, Duration age) {
        final File f = File(data('documents/video_covers/$name.jpg'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(name);
        return f..setLastModifiedSync(DateTime.now().subtract(age));
      }

      final File before = cover('before', const Duration(hours: 3));
      final DateTime now = DateTime.now().subtract(const Duration(hours: 2));
      final DateTime at = now.copyWith(millisecond: 0, microsecond: 0);
      expect(await serverLibraryReplacedAt(h.dataDir), isNull);
      // 同一秒还原两次：第二份旧数据的目录名带序号，一样认。
      Directory? kept;
      for (int i = 0; i < 2; i++) {
        final ServerRestoreResult r = await restoreServerBackup(
          backup: zip,
          dataDir: h.dataDir,
          configFile: h.configFile,
          now: now,
        );
        expect(r.keptDocuments, isTrue);
        await kept?.delete(recursive: true);
        kept = r.previousData;
        expect(await serverLibraryReplacedAt(h.dataDir), at, reason: '$i');
      }
      expect(p.basename(kept!.path), endsWith('-2'));

      final File after = cover('after', const Duration(minutes: 90));
      Future<void> sweep() async {
        final ExitCode code = await withServerRuntime(h.configFile, false, (
          ServerRuntime rt,
        ) async {
          await rt.managedFiles.reconcile();
          await rt.managedFiles.runPass();
          return kExitOk;
        }, io: CommandIo(out: h.out, err: h.err));
        expect(code, 0, reason: '${h.err}');
      }

      await sweep();
      expect(before.existsSync(), isTrue, reason: '还原之前就在盘上，旧库还指着它');
      expect(after.existsSync(), isFalse, reason: '还原之后才写下的孤儿');

      // 用户删掉换下来的旧数据：没有库再指着它，照常收。
      await kept.delete(recursive: true);
      expect(await serverLibraryReplacedAt(h.dataDir), isNull);
      await sweep();
      expect(before.existsSync(), isFalse);
    });

    test('换到一半进程没了：下一条命令先挪回原样再开库，不会在空位置上建新库', () async {
      await create();
      await setPref('mine');
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(h.dataDir, 's1');
      await swap.move(data('support'), p.join(swap.previousPath, 'support'));
      write(p.join(swap.stagedData, 'documents', 'x.txt'), 'half');

      await create();
      expect(await getPref(), 'mine');
      expect(Directory(data('restore-staging')).existsSync(), isFalse);
      expect(Directory(data('pre-restore')).existsSync(), isFalse);

      // 直接再跑一次 restore 也一样：先收尾，再从完整的数据目录重新开始。
      final File zip = await create();
      final ServerRestoreSwap again = ServerRestoreSwap.begin(h.dataDir, 's2');
      await again.move(data('support'), p.join(again.previousPath, 'support'));
      final Map<String, Object?> r = await restore(zip);
      expect(await getPref(), 'mine');
      expect(
        File(
          p.join(r['previousData']! as String, 'support', 'fushi.db'),
        ).existsSync(),
        isTrue,
      );
    });

    test('收尾做不到（原位又有了别的东西）：拒绝启动，什么都不建', () async {
      await create();
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(h.dataDir, 's1');
      await swap.move(data('support'), p.join(swap.previousPath, 'support'));
      write(data('support/other.txt'), 'someone else');
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          p.join(h.tmp.path, 'n.zip'),
        ]),
        1,
      );
      expect(h.err.toString(), contains('interrupted'));
      expect(Directory(data('support')).listSync(), hasLength(1));
      expect(
        File(p.join(swap.previousPath, 'support', 'fushi.db')).existsSync(),
        isTrue,
      );
    });
  });

  test(
    '大量 0600 文件：权限分批恢复，不超过命令行长度上限',
    () async {
      await create();
      final String dir = data('support/leaderboard');
      Directory(dir).createSync(recursive: true);
      // 路径总长约 3 MB：超过 Linux（2 MB）与 macOS（1 MB）一条命令的上限。
      for (int i = 0; i < 11000; i++) {
        File(p.join(dir, '$i-${'n' * 200}')).writeAsBytesSync(const <int>[1]);
      }
      Process.runSync('chmod', <String>['-R', 'go-rwx', dir]);
      final File zip = await create();
      await restore(zip);
      final List<FileSystemEntity> restored = Directory(dir).listSync();
      expect(restored, hasLength(11000));
      expect(
        <int>{
          for (final FileSystemEntity e in restored) e.statSync().mode & 0x1FF,
        },
        <int>{0x180},
      );
    },
    testOn: '!windows',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('原地还原不升级包里的数据库（装回旧版还打得开）；还原到别处照旧升级', () async {
    final File zip = await create();
    final Map<String, Uint8List> packed = entries(zip);
    // SQLite 头里的 user_version（偏移 60，大端）改小一版，manifest 改成格式 2：旧版写的包。
    final Uint8List db = Uint8List.fromList(packed['data/support/fushi.db']!);
    ByteData.sublistView(db).setUint32(60, kFushiDbSchemaVersion - 1);
    for (final int format in <int>[2, 3]) {
      final File old = rezip('old-$format.zip', <String, List<int>>{
        ...packed,
        'data/support/fushi.db': db,
        'manifest.json': utf8.encode(
          jsonEncode(
            <String, Object?>{
              ...jsonDecode(utf8.decode(packed['manifest.json']!))
                  as Map<String, Object?>,
              'formatVersion': format,
              'schemaVersion': kFushiDbSchemaVersion - 1,
            }..removeWhere(
              (String k, _) => format == 2 && k == 'sourceDataDir',
            ),
          ),
        ),
      });
      await restore(old);
      expect(
        File(data('support/fushi.db')).readAsBytesSync(),
        db,
        reason: '格式 $format',
      );
    }
    // 还原完直接用本版启动：照常升级。
    final Uint8List upgraded = entries(
      await create(name: 'after.zip'),
    )['data/support/fushi.db']!;
    expect(ByteData.sublistView(upgraded).getUint32(60), kFushiDbSchemaVersion);

    final String elsewhere = p.join(h.tmp.path, 'elsewhere');
    await restoreServerBackup(
      backup: File(p.join(h.tmp.path, 'old-3.zip')),
      dataDir: elsewhere,
      configFile: null,
    );
    expect(
      ByteData.sublistView(
        File(p.join(elsewhere, 'support', 'fushi.db')).readAsBytesSync(),
      ).getUint32(60),
      kFushiDbSchemaVersion,
    );
  });

  group('下载来的模型', () {
    final asr.AsrModelPack pack = asr.kAsrModelPacks.first;
    final List<asr.AsrModelFile> asrFiles = pack.files.toList()
      ..sort(
        (asr.AsrModelFile a, asr.AsrModelFile b) =>
            a.expectedBytes.compareTo(b.expectedBytes),
      );
    const MangaOcrLocalModel ocr = kDefaultMangaOcrLocalModel;
    final MangaOcrModelFile ocrFile = ocr.manifest.reduce(
      (MangaOcrModelFile a, MangaOcrModelFile b) =>
          a.expectedBytes < b.expectedBytes ? a : b,
    );
    final asr.AudioCppRuntimePack runtime = asr.kAudioCppRuntimePacks.first;

    final String asrDir = 'support/asr_models/${pack.id}';
    final String downloadedAsr = '$asrDir/${asrFiles.first.fileName}';
    final String downloadedOcr =
        'support/ocr_models/${ocr.modelsDirectoryName}/${ocrFile.fileName}';
    final String runtimeDir = 'support/asr_runtimes/${runtime.directoryName}';
    final List<String> omitted = <String>[
      downloadedAsr,
      downloadedOcr,
      runtimeDir,
    ]..sort();

    /// 用户自己放的：清单里没有的文件名、同名但大小对不上、自定义槽、没有完成标记的运行库目录。
    final Map<String, String> own = <String, String>{
      '$asrDir/my-finetune.onnx': 'mine',
      '$asrDir/${asrFiles.last.fileName}': 'mine, same name',
      '$asrDir/hand-made.fp16.onnx': 'mine, no conversion record',
      'support/asr_models/my-pack/model.onnx': 'mine',
      'support/ocr_models/custom/$kCustomMangaOcrRecFileName': 'imported',
      'support/asr_runtimes/${asr.kAudioCppRuntimePacks.last.directoryName}/my-cli':
          'mine',
    };

    void seedModels() {
      sized(data(downloadedAsr), asrFiles.first.expectedBytes);
      sized(data(downloadedOcr), ocrFile.expectedBytes);
      write(data('$downloadedAsr.part'), 'half');
      write(data('$asrDir/encoder.fp16.onnx'), 'derived');
      write(data('$asrDir/encoder.fp16.onnx.meta.json'), '{}');
      write(data('$runtimeDir/${runtime.executableName}'), 'cli');
      write(data('$runtimeDir/lib.so'), 'lib');
      write(
        data('$runtimeDir/.audiocpp-installed.json'),
        jsonEncode(<String, Object?>{
          'version': asr.kAudioCppVersion,
          'archives': <String>[
            for (final asr.AudioCppDownloadFile a in runtime.archives) a.sha256,
          ],
        }),
      );
      own.forEach((String rel, String content) => write(data(rel), content));
      write(data('support/epub_image_index/i.bin'), 'cache');
    }

    test('手动与自动备份同一口径：下载来的不进包、记进清单；用户自己放的照进', () async {
      await create();
      seedModels();
      final File manual = await create();
      final String auto = (await ok(<String>['run']))['name']! as String;
      for (final File zip in <File>[manual, File(data('backups/$auto'))]) {
        final Map<String, Uint8List> packed = entries(zip);
        expect(
          <String>[
            for (final String n in packed.keys)
              if (n.contains('_models/') ||
                  n.contains('_runtimes/') ||
                  n.contains('epub_image_index'))
                n,
          ],
          unorderedEquals(<String>[
            for (final String rel in own.keys) 'data/$rel',
            'data/$asrDir/encoder.fp16.onnx.meta.json',
          ]),
          reason: zip.path,
        );
        expect(readServerBackupManifest(zip).omittedModels, omitted);
      }
      expect(
        serverBackupSizeEstimate(h.dataDir, includeDocuments: true).total,
        lessThan(
          asrFiles.first.expectedBytes + ocrFile.expectedBytes + (1 << 22),
        ),
      );
    });

    test('原地还原：现有的下载模型接着用；还原到新机器：缺什么报什么', () async {
      await create();
      seedModels();
      final File zip = await create();
      write(data('$asrDir/my-finetune.onnx'), 'changed');

      final Map<String, Object?> r = await restore(zip);
      expect(r['missingModels'], isEmpty);
      expect(
        File(data(downloadedAsr)).lengthSync(),
        asrFiles.first.expectedBytes,
      );
      expect(File(data(downloadedOcr)).lengthSync(), ocrFile.expectedBytes);
      expect(text(data('$runtimeDir/lib.so')), 'lib');
      own.forEach(
        (String rel, String content) => expect(text(data(rel)), content),
      );
      expect(
        text(
          p.join(
            r['previousData']! as String,
            'support/asr_models/${pack.id}/my-finetune.onnx',
          ),
        ),
        'changed',
      );

      final String elsewhere = p.join(h.tmp.path, 'new machine');
      final ServerRestoreResult fresh = await restoreServerBackup(
        backup: zip,
        dataDir: elsewhere,
        configFile: null,
      );
      expect(fresh.missingModels, omitted);
      // 清单说没有的，模型管理那边看到的也是「没下载」。
      expect(
        asr.AsrModelStore(
          Directory(p.join(elsewhere, 'support', 'asr_models', pack.id)),
          pack,
        ).fileFor(asrFiles.first.role).existsSync(),
        isFalse,
      );
    });

    test('还原失败：搬进暂存的模型放回原处', () async {
      await create();
      seedModels();
      write(data('backups/keep.txt'), 'keep');
      final File zip = await create();
      final Map<String, int> before = <String, int>{
        for (final FileSystemEntity e in Directory(
          data('support'),
        ).listSync(recursive: true))
          if (e is File && !e.path.contains('fushi.db')) e.path: e.lengthSync(),
      };
      final File clash = rezip('clash.zip', <String, List<int>>{
        ...entries(zip),
        'data/backups/other.txt': utf8.encode('x'),
      });
      expect(
        await h.run(module, <String>['backup', 'restore', clash.path, '--yes']),
        65,
      );
      expect(<String, int>{
        for (final FileSystemEntity e in Directory(
          data('support'),
        ).listSync(recursive: true))
          if (e is File && !e.path.contains('fushi.db')) e.path: e.lengthSync(),
      }, before);
    });

    test('模型目录链到共用的盘：不从那头搬东西走', () async {
      await create();
      seedModels();
      linkOut('support/asr_models', outside('shared models'));
      final File zip = await create();
      expect(entries(zip).keys, contains('data/$asrDir/my-finetune.onnx'));
      final Map<String, int> shared = <String, int>{
        for (final FileSystemEntity e in Directory(
          outside('shared models'),
        ).listSync(recursive: true))
          if (e is File) e.path: e.lengthSync(),
      };
      final Map<String, Object?> r = await restore(zip);
      expect(<String, int>{
        for (final FileSystemEntity e in Directory(
          outside('shared models'),
        ).listSync(recursive: true))
          if (e is File) e.path: e.lengthSync(),
      }, shared);
      expect(r['missingModels'], <String>[downloadedAsr]);
      expect((r['replacedLinks']! as Map<Object?, Object?>).keys, <String>[
        'support/asr_models',
      ]);
    });

    test('链接那头只有下载来的模型：链接原样留着用', () async {
      await create();
      linkOut('support/asr_models', outside('shared models'));
      sized(data(downloadedAsr), asrFiles.first.expectedBytes);
      final Map<String, Object?> r = await restore(await create());
      expect(
        Link(data('support/asr_models')).targetSync(),
        outside('shared models'),
      );
      expect(
        File(data(downloadedAsr)).lengthSync(),
        asrFiles.first.expectedBytes,
      );
      expect(r['replacedLinks'], isEmpty);
      expect(r['missingModels'], isEmpty);
    });

    test('更早的包（模型还进包）：照原样还原', () async {
      await create();
      final File zip = await create();
      final List<int> packed = List<int>.filled(
        asrFiles.first.expectedBytes,
        7,
      );
      final File old = rezip('with-models.zip', <String, List<int>>{
        ...entries(zip),
        'data/$downloadedAsr': packed,
      });
      sized(data(downloadedAsr), asrFiles.first.expectedBytes);
      final Map<String, Object?> r = await restore(old);
      expect(File(data(downloadedAsr)).readAsBytesSync(), packed);
      expect(r['missingModels'], isEmpty);
    });
  });
}
