import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/backup/server_backup.dart';
import 'package:fushi_server/src/commands/backup_commands.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'command_harness.dart';
import 'support/fake_rwkv.dart';

void _write(String path, String content) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);
}

Set<String> _zipNames(File zip) {
  final InputFileStream input = InputFileStream(zip.path);
  try {
    return ZipDecoder()
        .decodeBuffer(input)
        .files
        .map((ArchiveFile f) => f.name)
        .toSet();
  } finally {
    input.closeSync();
  }
}

/// 手造一个备份包（测还原的拒绝路径）。
File _craftZip(String path, Map<String, String> entries) {
  final Archive a = Archive();
  entries.forEach((String name, String content) {
    final List<int> bytes = utf8.encode(content);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return File(path)..writeAsBytesSync(ZipEncoder().encode(a)!);
}

String _manifest({int schema = 1, bool documents = true}) =>
    jsonEncode(<String, Object?>{
      'format': kServerBackupFormat,
      'formatVersion': 1,
      'createdAt': DateTime.utc(2026).toIso8601String(),
      'schemaVersion': schema,
      'includesDocuments': documents,
      'hasConfig': false,
    });

/// 把 [zip] 的 manifest 改成格式 [formatVersion] 另存到 [path]（造「旧版写的包」：格式 3 之前的
/// manifest 没有 `sourceDataDir`）。[config] 给了就换掉包里的配置文件。
File _withFormatVersion(
  File zip,
  int formatVersion,
  String path, {
  String? config,
}) {
  final InputFileStream input = InputFileStream(zip.path);
  final Archive out = Archive();
  try {
    for (final ArchiveFile f in ZipDecoder().decodeBuffer(input).files) {
      List<int> bytes = f.content as List<int>;
      if (f.name == 'manifest.json') {
        final Map<String, Object?> m =
            jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
        bytes = utf8.encode(
          jsonEncode(<String, Object?>{
            for (final MapEntry<String, Object?> e in m.entries)
              if (formatVersion >= 3 || e.key != 'sourceDataDir')
                e.key: e.value,
            'formatVersion': formatVersion,
          }),
        );
      } else if (f.name == 'config/fushi_server.yaml' && config != null) {
        bytes = utf8.encode(config);
      }
      out.addFile(ArchiveFile(f.name, bytes.length, bytes));
    }
  } finally {
    input.closeSync();
  }
  return File(path)..writeAsBytesSync(ZipEncoder().encode(out)!);
}

/// 把 [zip] 原样另存到 [path]，再加上 [extra] 这些条目（造「包里多了不该有的东西」）。
File _withExtraEntries(File zip, String path, Map<String, String> extra) {
  final InputFileStream input = InputFileStream(zip.path);
  final Archive out = Archive();
  try {
    for (final ArchiveFile f in ZipDecoder().decodeBuffer(input).files) {
      final List<int> bytes = f.content as List<int>;
      out.addFile(ArchiveFile(f.name, bytes.length, bytes));
    }
  } finally {
    input.closeSync();
  }
  extra.forEach((String name, String content) {
    final List<int> bytes = utf8.encode(content);
    out.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return File(path)..writeAsBytesSync(ZipEncoder().encode(out)!);
}

/// libtorrent `write_resume_data_buf` 形态的最小 resume 字典（`save_path` 是绝对路径）。
Uint8List _resume(String savePath) {
  final BytesBuilder b = BytesBuilder();
  void str(List<int> bytes) => b
    ..add(ascii.encode('${bytes.length}:'))
    ..add(bytes);
  b.add(ascii.encode('d'));
  str(ascii.encode('file-format'));
  str(ascii.encode('libtorrent resume file'));
  str(ascii.encode('info-hash'));
  str(List<int>.generate(20, (int i) => i));
  str(ascii.encode('save_path'));
  str(utf8.encode(savePath));
  b.add(ascii.encode('e'));
  return b.toBytes();
}

void main() {
  group('backup create / restore（CLI）', () {
    late CommandHarness h;
    late BackupModule module;

    setUp(() async {
      h = await CommandHarness.create();
      module = BackupModule();
    });
    tearDown(() => h.dispose());

    String data(String rel) => p.join(h.dataDir, rel);

    Future<void> setPref(String value) async {
      final FushiDatabase db = h.openDb();
      await (await ServerPrefs.open(db)).setRaw('backup_test_marker', value);
      await db.close();
    }

    Future<String?> getPref() async {
      final FushiDatabase db = h.openDb();
      final String? v = await (await ServerPrefs.open(
        db,
      )).getRaw('backup_test_marker');
      await db.close();
      return v;
    }

    test('往返：数据库、数据目录文件、配置原样回来，旧数据挪到旁边', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      // 第一次跑建好库与布局。
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      await out.delete();
      await setPref('before');
      _write(data('documents/dictionaryResources/d.txt'), 'dict');
      _write(data('documents/fushi_books/b.txt'), 'book');
      _write(data('logs/x.log'), 'log');
      _write(data('fushi_server.lock.owner'), 'stale owner');
      _write(
        data(
          'support/restore_points/20261125-000000-000-fushi-pre_update/fushi.db',
        ),
        'copy',
      );

      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          out.path,
          '--json',
        ]),
        0,
        reason: h.err.toString(),
      );
      final Set<String> names = _zipNames(out);
      expect(names, contains('manifest.json'));
      expect(names, contains('config/fushi_server.yaml'));
      expect(names, contains('data/support/fushi.db'));
      expect(names, contains('data/documents/dictionaryResources/d.txt'));
      expect(names, contains('data/documents/fushi_books/b.txt'));
      expect(names.where((String n) => n.startsWith('data/logs/')), isEmpty);
      // 更新前还原点是本机库的整份副本，不进备份包。
      expect(
        names.where((String n) => n.contains('/restore_points/')),
        isEmpty,
      );
      expect(names, isNot(contains('data/fushi_server.lock')));
      expect(names, isNot(contains('data/fushi_server.lock.owner')));
      expect(names.where((String n) => n.endsWith('-wal')), isEmpty);

      // 备份之后改动，再还原。
      await setPref('after');
      _write(data('backups/fushi_server-auto-20261125-040000.zip'), 'auto');
      File(data('documents/dictionaryResources/d.txt')).deleteSync();
      final String originalConfig = h.configFile.readAsStringSync();
      final ServerConfig cfg = await ServerConfig.load(h.configFile);
      await cfg.copyWith(deviceName: 'changed').save(h.configFile);

      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          out.path,
          '--yes',
          '--json',
        ]),
        0,
        reason: h.err.toString(),
      );
      expect(await getPref(), 'before');
      expect(
        File(data('documents/dictionaryResources/d.txt')).readAsStringSync(),
        'dict',
      );
      expect(
        File(data('documents/fushi_books/b.txt')).readAsStringSync(),
        'book',
      );
      expect(h.configFile.readAsStringSync(), originalConfig);
      final Map<String, Object?> r = h.json();
      final Directory previous = Directory(r['previousData']! as String);
      expect(
        File(p.join(previous.path, 'logs', 'x.log')).existsSync(),
        isTrue,
        reason: '旧数据整体保留（含不进备份的日志）',
      );
      expect(
        File(r['previousConfig']! as String).readAsStringSync(),
        contains('changed'),
      );
      if (!Platform.isWindows) {
        expect(
          File(r['previousConfig']! as String).statSync().mode & 0x1ff,
          0x180,
          reason: '旧配置里也有 admin_token / 密码，只给属主读',
        );
      }
      // 备份目录不在包里：留在原处（第 4B 期），还原之后自动 / 手动 / 更新前备份照样都在。
      expect(
        File(
          data('backups/fushi_server-auto-20261125-040000.zip'),
        ).readAsStringSync(),
        'auto',
      );
      expect(Directory(p.join(previous.path, 'backups')).existsSync(), isFalse);
      await previous.delete(recursive: true);
    });

    test('--no-documents 跳过 documents/', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      _write(data('documents/fushi_books/b.txt'), 'book');
      _write(data('documents/anime_downloads/content/Show/e1.mkv'), 'video');
      // documents 根下的状态（v182 时在 support 根里、一直随包）照样带上。
      _write(data('documents/dictionaryResources/JMdict/blobs.bin'), 'dict');
      _write(data('documents/manual_torrents/a.torrent'), 'torrent');
      _write(data('documents/anime_downloads/resume/h.resume'), 'resume');
      _write(data('documents/anime_downloads/peer_leases.json'), '[]');
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          out.path,
          '--no-documents',
          '--force',
        ]),
        0,
      );
      expect(
        _zipNames(out).where((String n) => n.startsWith('data/documents/')),
        unorderedEquals(<String>[
          'data/documents/dictionaryResources/JMdict/blobs.bin',
          'data/documents/manual_torrents/a.torrent',
          'data/documents/anime_downloads/resume/h.resume',
          'data/documents/anime_downloads/peer_leases.json',
        ]),
      );
      expect(readServerBackupManifest(out).includesDocuments, isFalse);
    });

    test('已配对设备复制来的自动备份（设备备份收件箱）不进整机备份，互联其余数据照进', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      _write(
        data(
          'support/sync-data/fushi-data/__backups__/0123456789abcdef/'
          '20261125-040000-000-fushi-scheduled/backup.zip',
        ),
        'device copy',
      );
      _write(data('support/sync-data/fushi-data/progress.json'), '{}');
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          out.path,
          '--force',
        ]),
        0,
        reason: h.err.toString(),
      );
      final Set<String> names = _zipNames(out);
      expect(
        names,
        contains('data/support/sync-data/fushi-data/progress.json'),
      );
      expect(names.where((String n) => n.contains('/__backups__/')), isEmpty);
    });

    test('还原不含 documents/ 的备份：现有 documents/ 与设备备份收件箱都留在数据目录里', () async {
      const String inboxCopy =
          'support/sync-data/fushi-data/__backups__/0123456789abcdef/'
          '20261125-040000-000-fushi-scheduled/backup.zip';
      final File out = File(p.join(h.tmp.path, 'auto.zip'));
      // 第一次跑建好库与布局。
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          p.join(h.tmp.path, 'warm.zip'),
        ]),
        0,
      );
      _write(data('documents/fushi_books/b.txt'), 'book');
      const String dictionary = 'documents/dictionaryResources/d.txt';
      const String resume = 'documents/anime_downloads/resume/a.resume';
      const String lease = 'documents/anime_downloads/peer_leases.json';
      const String video = 'documents/anime_downloads/content/show.mkv';
      _write(data(dictionary), 'packed dict');
      _write(data(lease), '[]');
      _write(data('support/sync-data/fushi-data/progress.json'), 'v1');
      await setPref('before');
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          out.path,
          '--no-documents',
        ]),
        0,
        reason: h.err.toString(),
      );
      // 备份之后：又下了一本书、设备又复制来一份备份、互联其余数据变了。
      await setPref('after');
      _write(data('documents/fushi_books/new.txt'), 'new book');
      // 来自包和现场两边的状态项都参与换入，下载内容原地保留。
      _write(data(dictionary), 'live dict');
      File(data(lease)).deleteSync();
      _write(data(resume), 'new resume');
      _write(data(video), 'keep');
      _write(data(inboxCopy), 'device copy');
      _write(data('support/sync-data/fushi-data/progress.json'), 'v2');

      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          out.path,
          '--yes',
          '--json',
        ]),
        0,
        reason: h.err.toString(),
      );
      final Map<String, Object?> r = h.json();
      expect(r['includesDocuments'], isFalse);
      expect(r['keptDocuments'], isTrue);
      expect(r['keptDeviceBackups'], isTrue);
      expect(await getPref(), 'before');
      expect(
        File(data('documents/fushi_books/b.txt')).readAsStringSync(),
        'book',
      );
      expect(
        File(data('documents/fushi_books/new.txt')).readAsStringSync(),
        'new book',
        reason: '包里没有 documents/：现有文档库原地不动',
      );
      expect(File(data(inboxCopy)).readAsStringSync(), 'device copy');
      expect(
        File(
          data('support/sync-data/fushi-data/progress.json'),
        ).readAsStringSync(),
        'v1',
        reason: '互联其余数据照常按包还原',
      );
      final Directory previous = Directory(r['previousData']! as String);
      expect(File(data(dictionary)).readAsStringSync(), 'packed dict');
      expect(File(data(lease)).readAsStringSync(), '[]');
      expect(File(data(resume)).existsSync(), isFalse);
      expect(File(data(video)).readAsStringSync(), 'keep');
      expect(
        File(p.join(previous.path, dictionary)).readAsStringSync(),
        'live dict',
      );
      expect(
        File(p.join(previous.path, resume)).readAsStringSync(),
        'new resume',
      );
      expect(File(p.join(previous.path, video)).existsSync(), isFalse);
      // 文档库不挪；previous/documents/ 里只可能有逐项换下来的随包状态目录（词典、.torrent、续传）。
      expect(
        Directory(
          p.join(previous.path, 'documents', 'fushi_books'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(previous.path, 'support/sync-data/fushi-data/progress.json'),
        ).readAsStringSync(),
        'v2',
      );
      expect(
        Directory(
          p.join(previous.path, 'support/sync-data/fushi-data/__backups__'),
        ).existsSync(),
        isFalse,
      );

      // 文本输出也说清楚。
      h.out.clear();
      await previous.delete(recursive: true);
      expect(
        await h.run(module, <String>['backup', 'restore', out.path, '--yes']),
        0,
        reason: h.err.toString(),
      );
      expect(h.out.toString(), contains('stays in place'));
      expect(h.out.toString(), contains('paired devices'));
      for (final FileSystemEntity e in h.tmp.listSync()) {
        if (p.basename(e.path).contains('pre-restore')) {
          await e.delete(recursive: true);
        }
      }
    });

    test('还原中途失败：设备备份收件箱搬回原处，数据原样不动', () async {
      const String inboxCopy =
          'support/sync-data/fushi-data/__backups__/0123456789abcdef/'
          '20261125-040000-000-fushi-scheduled/backup.zip';
      // 先写进包的那份互联数据（'packed'），包是真的（develop 起还原先打开暂存的数据库，假库过不了那一步）。
      const String torrent = 'documents/manual_torrents/example.torrent';
      const String lease = 'documents/anime_downloads/peer_leases.json';
      const String video = 'documents/anime_downloads/content/show.mkv';
      _write(data(torrent), 'packed torrent');
      _write(data(lease), '[]');
      _write(data('support/sync-data/fushi-data/progress.json'), 'packed');
      final File warm = File(p.join(h.tmp.path, 'warm.zip'));
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '--no-documents',
          '-o',
          warm.path,
        ]),
        0,
        reason: h.err.toString(),
      );
      _write(data(inboxCopy), 'device copy');
      _write(data('support/sync-data/fushi-data/progress.json'), 'live');
      _write(data(torrent), 'live torrent');
      File(data(lease)).deleteSync();
      _write(data(video), 'video');
      _write(data('backups/keep.txt'), 'keep');
      await setPref('keep');
      // 包里多塞一个 data/backups/：换进来时撞上原地留着的 backups/，换到一半失败、回滚。
      final File clash = _withExtraEntries(
        warm,
        p.join(h.tmp.path, 'clash.zip'),
        <String, String>{'data/backups/other.txt': 'x'},
      );
      expect(
        await h.run(module, <String>['backup', 'restore', clash.path, '--yes']),
        65,
      );
      expect(h.err.toString(), contains('original data recovered'));
      expect(File(data(inboxCopy)).readAsStringSync(), 'device copy');
      expect(
        File(
          data('support/sync-data/fushi-data/progress.json'),
        ).readAsStringSync(),
        'live',
      );
      expect(File(data('backups/keep.txt')).readAsStringSync(), 'keep');
      expect(File(data(torrent)).readAsStringSync(), 'live torrent');
      expect(File(data(lease)).existsSync(), isFalse);
      expect(File(data(video)).readAsStringSync(), 'video');
      expect(await getPref(), 'keep');
      expect(
        h.tmp.listSync().where(
          (FileSystemEntity e) =>
              p.basename(e.path).contains('pre-restore') ||
              p.basename(e.path).contains('.restore-'),
        ),
        isEmpty,
      );
    });

    test(
      '还原到另一个 data_dir：落在源数据目录里的来源根与 resume 的 save_path 跟着换；格式 2 的包先按源布局迁移',
      () async {
        final ServerPaths source = ServerPaths(h.dataDir);
        await source.ensureLayout();
        File(p.join(source.torrentResume.path, 'abc.resume'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(_resume(p.join(source.downloads.path, 'anime')));
        File(
          p.join(source.torrentResume.path, 'ext.resume'),
        ).writeAsBytesSync(_resume(p.join(h.tmp.path, 'nas', 'anime')));
        final FushiDatabase db = h.openDb();
        final int inside = await db.insertMediaSource(
          MediaSourcesCompanion(
            label: const Value('fushi_server downloads'),
            mediaKind: const Value('video'),
            transport: const Value('local'),
            rootPath: Value(source.downloads.path),
            recursive: const Value(true),
            createdAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
        final int outside = await db.insertMediaSource(
          MediaSourcesCompanion(
            label: const Value('nas'),
            mediaKind: const Value('video'),
            transport: const Value('local'),
            rootPath: Value(p.join(h.tmp.path, 'nas')),
            recursive: const Value(true),
            createdAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
        await db.close();
        final File out = File(p.join(h.tmp.path, 'b.zip'));
        expect(
          await h.run(module, <String>['backup', 'create', '-o', out.path]),
          0,
          reason: h.err.toString(),
        );
        expect(readServerBackupManifest(out).formatVersion, 3);
        expect(readServerBackupManifest(out).sourceDataDir, h.dataDir);

        for (final int formatVersion in <int>[3, 2]) {
          final File pkg = formatVersion == 3
              ? out
              : _withFormatVersion(out, 2, p.join(h.tmp.path, 'v2.zip'));
          final String target = p.join(h.tmp.path, 'moved-$formatVersion');
          final List<String> blobSources = <String>[];
          await restoreServerBackup(
            backup: pkg,
            dataDir: target,
            configFile: null,
            backupBlobHostContext: (String sourceDataDir) {
              blobSources.add(sourceDataDir);
              return DatabaseHostContext.forTests(
                prefRegistry: kFushiServerPrefRegistry,
              );
            },
          );
          expect(blobSources, <String>[h.dataDir], reason: '包内配置记的源 data_dir');
          final FushiDatabase restored = FushiDatabase(
            p.join(target, 'support'),
          );
          final Map<int, String> roots = <int, String>{
            for (final MediaSourceRow r in await restored.getAllMediaSources())
              r.id: r.rootPath,
          };
          await restored.close();
          expect(roots[inside], ServerPaths(target).downloads.path);
          expect(roots[outside], p.join(h.tmp.path, 'nas'));
          String? savePath(String name) => readFastResumeSavePath(
            File(
              p.join(ServerPaths(target).torrentResume.path, name),
            ).readAsBytesSync(),
          );
          expect(
            savePath('abc.resume'),
            p.join(ServerPaths(target).downloads.path, 'anime'),
            reason: '格式 $formatVersion：resume 的 save_path 换到本机',
          );
          expect(savePath('ext.resume'), p.join(h.tmp.path, 'nas', 'anime'));
        }
      },
    );

    test('格式 2 的包配置里 data_dir 是相对路径：认不出源路径就拒绝，给出源路径后照常还原', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
        reason: h.err.toString(),
      );
      final File v2 = _withFormatVersion(
        out,
        2,
        p.join(h.tmp.path, 'v2-relative.zip'),
        config: 'data_dir: "data"\n',
      );
      final String target = p.join(h.tmp.path, 'elsewhere');
      DatabaseHostContext blob(String sourceDataDir) =>
          DatabaseHostContext.forTests(prefRegistry: kFushiServerPrefRegistry);

      await expectLater(
        restoreServerBackup(
          backup: v2,
          dataDir: target,
          configFile: null,
          backupBlobHostContext: blob,
        ),
        throwsA(isA<ServerBackupException>()),
      );
      expect(Directory(target).existsSync(), isFalse, reason: '拒绝时什么都不动');

      final List<String> sources = <String>[];
      await restoreServerBackup(
        backup: v2,
        dataDir: target,
        configFile: null,
        sourceDataDir: h.dataDir,
        backupBlobHostContext: (String sourceDataDir) {
          sources.add(sourceDataDir);
          return blob(sourceDataDir);
        },
      );
      expect(sources, <String>[h.dataDir]);
    });

    test('格式 3 的 manifest 缺源 data_dir：判坏包', () {
      final File bad = _craftZip(
        p.join(h.tmp.path, 'v3-no-source.zip'),
        <String, String>{
          'manifest.json': jsonEncode(<String, Object?>{
            'format': kServerBackupFormat,
            'formatVersion': 3,
            'createdAt': DateTime.utc(2026).toIso8601String(),
            'schemaVersion': 1,
            'includesDocuments': true,
            'hasConfig': false,
          }),
        },
      );
      expect(
        () => readServerBackupManifest(bad),
        throwsA(isA<ServerBackupException>()),
      );
    });

    test('没加 --yes 不还原；输出不能放进数据目录', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      expect(await h.run(module, <String>['backup', 'restore', out.path]), 64);
      expect(
        await h.run(module, <String>[
          'backup',
          'create',
          '-o',
          data('inside.zip'),
        ]),
        64,
      );
      expect(File(data('inside.zip')).existsSync(), isFalse);
    });

    test('包里 schema 比本版本新 / 有越界路径 → 拒绝，数据不动', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      await setPref('keep');

      final File newer = _craftZip(
        p.join(h.tmp.path, 'newer.zip'),
        <String, String>{
          'manifest.json': _manifest(schema: 99999),
          'data/support/fushi.db': 'x',
        },
      );
      expect(
        await h.run(module, <String>['backup', 'restore', newer.path, '--yes']),
        65,
      );
      expect(h.err.toString(), contains('schema'));

      final File slip =
          _craftZip(p.join(h.tmp.path, 'slip.zip'), <String, String>{
            'manifest.json': _manifest(),
            'data/support/fushi.db': 'x',
            'data/../../evil.txt': 'x',
          });
      expect(
        await h.run(module, <String>['backup', 'restore', slip.path, '--yes']),
        65,
      );
      expect(File(p.join(h.tmp.path, 'evil.txt')).existsSync(), isFalse);

      final File notBackup = _craftZip(
        p.join(h.tmp.path, 'other.zip'),
        <String, String>{'hello.txt': 'x'},
      );
      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          notBackup.path,
          '--yes',
        ]),
        65,
      );

      expect(await getPref(), 'keep');
      expect(
        h.tmp.listSync().where(
          (FileSystemEntity e) => p.basename(e.path).contains('pre-restore'),
        ),
        isEmpty,
      );
    });

    test('包里数据库不是 SQLite / 配置无效 → 换数据之前拒绝，数据与配置都不动', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      await setPref('keep');
      final String config = h.configFile.readAsStringSync();

      final File garbageDb = _craftZip(
        p.join(h.tmp.path, 'garbage.zip'),
        <String, String>{
          'manifest.json': _manifest(),
          'data/support/fushi.db': 'not a database',
        },
      );
      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          garbageDb.path,
          '--yes',
        ]),
        65,
      );
      expect(h.err.toString(), contains('SQLite'));

      final File badConfig = _craftZip(
        p.join(h.tmp.path, 'bad_config.zip'),
        <String, String>{
          'manifest.json': _manifest(),
          'data/support/fushi.db': 'SQLite format 3\u0000rest',
          // libraries[0] 没有 path：ServerConfig.parse 抛 FormatException。
          'config/fushi_server.yaml': 'libraries:\n  - kind: video\n',
        },
      );
      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          badConfig.path,
          '--yes',
        ]),
        65,
      );
      expect(h.err.toString(), contains('config file'));

      expect(await getPref(), 'keep');
      expect(h.configFile.readAsStringSync(), config);
      expect(
        h.tmp.listSync().where(
          (FileSystemEntity e) =>
              p.basename(e.path).contains('pre-restore') ||
              p.basename(e.path).contains('.restore-'),
        ),
        isEmpty,
      );
    });

    test('凭据权限：备份包 0600，属主专用文件还原后仍是 0600', () async {
      final File out = File(p.join(h.tmp.path, 'b.zip'));
      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
      );
      await out.delete();
      final String secret = data('support/interconnect_client/peers.json');
      _write(secret, '{"token":"t"}');
      expect((await Process.run('chmod', <String>['600', secret])).exitCode, 0);
      _write(data('documents/dictionaryResources/d.txt'), 'dict');

      expect(
        await h.run(module, <String>['backup', 'create', '-o', out.path]),
        0,
        reason: h.err.toString(),
      );
      expect(out.statSync().mode & 0x1FF, 0x180, reason: '备份包只给属主读写');

      File(secret).deleteSync();
      expect(
        await h.run(module, <String>[
          'backup',
          'restore',
          out.path,
          '--yes',
          '--json',
        ]),
        0,
        reason: h.err.toString(),
      );
      expect(File(secret).readAsStringSync(), '{"token":"t"}');
      expect(File(secret).statSync().mode & 0x1FF, 0x180);
      // 普通文件不被收紧（还是按 umask）。
      expect(
        File(data('documents/dictionaryResources/d.txt')).statSync().mode &
            0x3F,
        isNot(0),
      );
      await Directory(
        h.json()['previousData']! as String,
      ).delete(recursive: true);
    }, testOn: '!windows');
  });

  test(
    'serverLibraryReplacedAt：更早版本留在旁边的 pre-restore 目录也认，取最新的，过保留期为 null',
    () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'replaced_at_',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final String data = p.join(root.path, 'data');
      expect(await serverLibraryReplacedAt(data), isNull);
      for (final String name in <String>[
        'data.pre-restore-20260101-010203',
        'data.pre-restore-20260301-040506',
        'data.pre-restore-junk',
        'other.pre-restore-20270101-000000',
      ]) {
        Directory(p.join(root.path, name)).createSync();
      }
      expect(
        await serverLibraryReplacedAt(data, now: DateTime(2026, 3, 2)),
        DateTime(2026, 3, 1, 4, 5, 6),
      );
      expect(
        await serverLibraryReplacedAt(data, now: DateTime(2026, 5)),
        isNull,
      );
      // 升级后又还原过：两处都有，取最新的那次。
      for (final String name in <String>['20260301-040507-2', 'junk']) {
        Directory(
          p.join(data, 'pre-restore', name),
        ).createSync(recursive: true);
      }
      expect(
        await serverLibraryReplacedAt(data, now: DateTime(2026, 3, 2)),
        DateTime(2026, 3, 1, 4, 5, 7),
      );
    },
  );

  group('admin API /api/admin/backups', () {
    late Directory tmp;
    late FushiDatabase db;
    late AdminApi api;
    late String dataDir;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('fushi_admin_backup_');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
      final ServerConfig config = ServerConfig.defaults(
        dataDir: p.join(tmp.path, 'data'),
      ).copyWith(adminToken: 'tok');
      await config.save(configFile);
      dataDir = config.dataDir;
      final ServerPrefs prefs = await ServerPrefs.open(db);
      final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
      final ServerPaths paths = ServerPaths(config.dataDir);
      await paths.ensureLayout();
      api = AdminApi(
        AdminContext(
          config: config,
          configFile: configFile,
          paths: paths,
          log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
          db: db,
          identity: identity,
          host: HeadlessHost(
            srsRwkvHttpClient: noNetworkHttpClient,
            config: config,
            paths: paths,
            db: db,
            prefs: prefs,
            identity: identity,
          ),
          startedAt: DateTime.now(),
        ),
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    Future<shelf.Response> call(String method, String path, [Object? body]) =>
        api.handle(
          shelf.Request(
            method,
            Uri.parse('http://localhost/api/admin/$path'),
            body: body == null ? null : jsonEncode(body),
          ),
        );

    Future<Map<String, dynamic>> json(shelf.Response r) async =>
        Map<String, dynamic>.from(jsonDecode(await r.readAsString()) as Map);

    test('后台生成 → 列出 → 下载 → 删除；生成中再开回 409', () async {
      _write(p.join(dataDir, 'documents', 'big.bin'), 'media');
      final shelf.Response started = await call(
        'POST',
        'backups',
        <String, Object?>{'documents': false},
      );
      expect(started.statusCode, 202);
      final String name = (await json(started))['name'] as String;
      expect((await call('POST', 'backups')).statusCode, 409);
      await api.backups.pending;

      final Map<String, dynamic> list = await json(
        await call('GET', 'backups'),
      );
      expect(list['running'], isNull);
      expect(list['lastError'], isNull);
      expect((list['items'] as List<dynamic>).single['name'], name);

      final shelf.Response download = await call('GET', 'backups/$name');
      expect(download.statusCode, 200);
      final File got = File(p.join(tmp.path, 'got.zip'))
        ..writeAsBytesSync(
          await download.read().expand((List<int> c) => c).toList(),
        );
      final Set<String> names = _zipNames(got);
      expect(names, contains('data/support/fushi.db'));
      expect(names, contains('config/fushi_server.yaml'));
      expect(
        names.where((String n) => n.startsWith('data/documents/')),
        isEmpty,
      );
      expect(
        names.where((String n) => n.startsWith('data/backups/')),
        isEmpty,
        reason: '备份不把备份目录自己装进去',
      );

      expect((await call('DELETE', 'backups/$name')).statusCode, 200);
      expect(
        ((await json(await call('GET', 'backups')))['items'] as List<dynamic>),
        isEmpty,
      );
    });

    test('只认备份文件名：越界 / 其它文件一律 404', () async {
      _write(p.join(dataDir, 'backups', 'notes.txt'), 'x');
      expect((await call('GET', 'backups/notes.txt')).statusCode, 404);
      expect(
        (await call(
          'GET',
          'backups/${Uri.encodeComponent('../fushi_server.yaml')}',
        )).statusCode,
        404,
      );
      expect((await call('DELETE', 'backups/notes.txt')).statusCode, 404);
      expect(
        File(p.join(dataDir, 'backups', 'notes.txt')).existsSync(),
        isTrue,
      );
    });
  });
}
