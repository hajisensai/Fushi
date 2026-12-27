import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// BUG-6481：恢复备份时进程被杀留下的半截文件，以前被「同名已存在」永远跳过。
void main() {
  late Directory root;
  late String support;
  late Uint8List library;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('torn_restore_');
    support = p.join(root.path, 'support');
    Directory(support).createSync();
    registerTestStorageRoots(
      documents: p.join(root.path, 'documents'),
      support: support,
    );
    final String made = p.join(root.path, 'made.db');
    final sqlite.Database db = sqlite.sqlite3.open(made)
      ..execute(
        'CREATE TABLE entries '
        '(expression TEXT, reading TEXT, file TEXT, source TEXT)',
      )
      ..execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)')
      ..execute("INSERT INTO entries VALUES ('猫','ねこ','c.mp3','nhk16')");
    for (int i = 0; i < 32; i++) {
      db.execute("INSERT INTO android VALUES ('c$i', 's', randomblob(4096))");
    }
    db.dispose();
    library = File(made).readAsBytesSync();
  });

  tearDown(() async {
    registerVolumeFreeBytes(null);
    restoreEmptyTestStorageRoots();
    await cleanupTempDir(root);
  });

  /// 一份真实的备份，外加 [extra]（包内路径 → 内容）。
  Future<String> backupWith(Map<String, List<int>> extra) async {
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: appPrefsTestHostContext(),
    );
    final String base = p.join(root.path, 'base.zip');
    await BackupService(
      db: db,
      dbDirectory: p.join(root.path, 'source'),
      appVersion: '1.0.0',
    ).createBackup(
      base,
      categories: <BackupCategory>{
        BackupCategory.localAudio,
        BackupCategory.games,
      },
    );
    await db.close();
    final Archive archive = ZipDecoder().decodeBytes(
      File(base).readAsBytesSync(),
    );
    for (final MapEntry<String, List<int>> e in extra.entries) {
      archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
    }
    final String zip = p.join(root.path, 'full.zip');
    File(zip).writeAsBytesSync(ZipEncoder().encode(archive)!);
    return zip;
  }

  Future<void> seedDevice() async {
    final FushiDatabase db = FushiDatabase(
      support,
      hostContext: appPrefsTestHostContext(),
    );
    await db.getAllPrefs();
    await db.close();
  }

  File audio(int id) =>
      File(p.join(support, 'local_audio', 'local_audio_$id.db'));
  File put(File f, List<int> bytes) => f
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);
  void expectNoStaging() => expect(
    Directory(p.join(support, 'local_audio.import-tmp')).existsSync(),
    isFalse,
  );

  test('merge import repairs a torn library and keeps a usable one', () async {
    await seedDevice();
    put(audio(1), library.sublist(0, library.length ~/ 3));
    final sqlite.Database indexed = sqlite.sqlite3.open(
      put(audio(2), library).path,
    )..execute('CREATE INDEX own ON entries(expression)');
    indexed.dispose();
    final List<int> own = audio(2).readAsBytesSync();
    // 上次恢复中途被杀留下的暂存。
    put(
      File(p.join(support, 'local_audio.import-tmp', 'local_audio_9.db')),
      <int>[1],
    );

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: support,
      zipPath: await backupWith(<String, List<int>>{
        for (final int id in <int>[1, 2, 3])
          'localAudio/local_audio_$id.db': library,
        // 本机保留 2 号库时，包里那份的日志不能落到它旁边。
        'localAudio/local_audio_2.db-wal': <int>[1, 2, 3],
      }),
    );

    expect(audio(1).readAsBytesSync(), library);
    expect(audio(2).readAsBytesSync(), own);
    expect(File('${audio(2).path}-wal').existsSync(), isFalse);
    expect(audio(3).readAsBytesSync(), library);
    expectNoStaging();
  });

  test(
    'a damaged library in the package never replaces a usable one',
    () async {
      await seedDevice();
      put(audio(1), library);
      await BackupRestoreService.restoreBackup(
        dbDirectory: support,
        zipPath: await backupWith(<String, List<int>>{
          'localAudio/local_audio_1.db': library.sublist(
            0,
            library.length ~/ 3,
          ),
        }),
      );
      expect(
        probeLocalAudioLibrary(audio(1).path).health,
        LocalAudioLibraryHealth.usable,
      );
      expectNoStaging();
    },
  );

  for (final bool merge in <bool>[true, false]) {
    test('no room for the libraries: refused before anything changes '
        '(merge=$merge)', () async {
      await seedDevice();
      final String zip = await backupWith(<String, List<int>>{
        'localAudio/local_audio_1.db': library,
      });
      registerVolumeFreeBytes((String _) => 1024);
      final Future<void> restore = merge
          ? BackupRestoreService.mergeRestoreBackup(
              dbDirectory: support,
              zipPath: zip,
            )
          : BackupRestoreService.restoreBackup(
              dbDirectory: support,
              zipPath: zip,
            );
      await expectLater(restore, throwsA(isA<NotEnoughSpaceException>()));
      expect(audio(1).existsSync(), isFalse);
      expect(
        Directory(
          support,
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        isNot(contains(contains('pending'))),
      );
    });
  }

  test(
    'merge import completes torn tree files, keeps the device own',
    () async {
      await seedDevice();
      final Uint8List full = Uint8List.fromList(<int>[
        for (int i = 0; i < 3 << 20; i++) (i * 31 + (i >> 8)) & 0xff,
      ]);
      const BackupArchiveTree tree = BackupArchiveTree.gameCovers;
      final String dir = tree.directoryIn(backupTreeRoots(support))!;
      final File torn = put(
        File(p.join(dir, 'torn.jpg')),
        full.sublist(0, 2 << 20),
      );
      final File own = put(File(p.join(dir, 'own.jpg')), <int>[9, 9, 9]);
      await BackupRestoreService.mergeRestoreBackup(
        dbDirectory: support,
        zipPath: await backupWith(<String, List<int>>{
          for (final String n in <String>['torn', 'own', 'new'])
            '${tree.prefix}/$n.jpg': full,
        }),
      );
      expect(torn.readAsBytesSync(), full);
      expect(own.readAsBytesSync(), <int>[9, 9, 9]);
      expect(File(p.join(dir, 'new.jpg')).readAsBytesSync(), full);
      expect(Directory(dir).listSync(), hasLength(3));
    },
  );
}
