import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/migration_v183/support/fixture_sql.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// 第 3 批 D2-backup：上一个正式版（v182，备份格式 1）在**另一台设备**上导出的包，导进本机。
///
/// 包内库存的是源设备（Windows，documents = `C:\Users\fx\Documents\Fushi`）的绝对路径；
/// 旧版靠五个 rebaser 按「源根前缀 → 本机根」改写，现在改成：包内库按清单记的源设备根做
/// v183（路径变逻辑路径，`fushi-root://` 换设备原样解析）、随包视频只改引用它的值、
/// `fushi-src://` 的来源 id 换成本机库的。fixture 是 `fushi_core` v183 迁移夹具同一份。
///
/// 第 3 批各段落齐前生产开库上下文拒绝升级真实 v182 库（`Batch3IncompleteError`），包内库
/// 用测试开库上下文（未落地的段按空操作）开，根表与旧容器提示仍是生产的
/// （[BackupRestoreService.debugBackupBlobHostContext]）。
final File _v182Fixture = File(
  p.join(
    '..',
    'packages',
    'fushi_core',
    'test',
    'fixtures',
    'v182_release.sql',
  ),
);

const String _srcDocuments = r'C:\Users\fx\Documents\Fushi';
const String _packedEpisode = r'D:\Media\Anime\Show\S01E02.mkv';
const String _packedEpisodeRel = 'v-src-playlist/1-S01E02.mkv';

void main() {
  late Directory tmp;
  late String dstDocuments;
  late String dstSupport;
  late String dstVideos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_backup_v1_');
    dstDocuments = p.join(tmp.path, 'dst', 'documents');
    dstSupport = p.join(tmp.path, 'dst', 'support');
    dstVideos = p.join(dstDocuments, 'videos');
    Directory(dstSupport).createSync(recursive: true);
    Directory(dstVideos).createSync(recursive: true);
    registerTestStorageRoots(documents: dstDocuments, support: dstSupport);
    BackupRestoreService.debugBackupBlobHostContext =
        (StorageRootTable roots) => DatabaseHostContext.forTests(
          resolveRoots: () async => roots,
          prefRegistry: kFushiPrefRegistry,
          legacyHints: AppDatabaseHostContexts.backupBlobLegacyHints,
        );
  });

  tearDown(() async {
    BackupRestoreService.debugBackupBlobHostContext = null;
    restoreEmptyTestStorageRoots();
    await cleanupTempDir(tmp);
  });

  /// v182 发版库 + 格式 1 清单（记源设备的书库根、随包视频的源绝对路径）+ 那一集视频文件；
  /// [localAudio] 是随包的本地发音库副本（`localAudio/<名>` → 内容）。
  String buildFormat1Pack({
    Map<String, String> localAudio = const <String, String>{},
  }) {
    final Directory srcDir = Directory(p.join(tmp.path, 'src'))..createSync();
    final String dbPath = p.join(srcDir.path, fushiDatabaseFileName);
    final sqlite.Database db = sqlite.sqlite3.open(dbPath);
    try {
      loadDump(db, _v182Fixture.readAsStringSync());
      db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      db.close();
    }
    final String meta = jsonEncode(
      BackupMeta(
        appVersion: '3.4.2',
        schemaVersion: 182,
        createdAt: DateTime.utc(2026, 11, 1),
        bookCount: 0,
        statsCount: 0,
        formatVersion: 1,
        // 跨包名迁移踩过的形态：清单记的书库根是改名前的旧目录名，行里的前缀是新名。格式 1
        // 只拿它推出 documents（父目录），行照样落到 fushi-root://documents/…。
        booksRoot: '$_srcDocuments\\hoshi_books',
        videoFiles: const <String, String>{_packedEpisode: _packedEpisodeRel},
      ).toJson(),
    );
    final String zipPath = p.join(tmp.path, 'v182.zip');
    final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
    enc.addFile(File(dbPath), fushiDatabaseFileName);
    final List<int> metaBytes = utf8.encode(meta);
    enc.addArchiveFile(
      ArchiveFile('backup_meta.json', metaBytes.length, metaBytes),
    );
    final List<int> video = utf8.encode('EPISODE-2');
    enc.addArchiveFile(
      ArchiveFile('videos/$_packedEpisodeRel', video.length, video),
    );
    for (final MapEntry<String, String> e in localAudio.entries) {
      final List<int> bytes = utf8.encode(e.value);
      enc.addArchiveFile(
        ArchiveFile('localAudio/${e.key}', bytes.length, bytes),
      );
    }
    enc.close();
    return zipPath;
  }

  /// 本机的活库（当前 schema）。[sources] 依次登记成本地来源（id 从 1 起）。
  Future<void> createLiveDb(List<(String, String)> sources) async {
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      // 首条语句建库（开库是惰性的）。
      await live.customSelect('SELECT 1').get();
      for (final (String kind, String root) in sources) {
        await live.customStatement(
          'INSERT INTO media_sources '
          '(label, media_kind, transport, root_path, created_at) '
          "VALUES (?, ?, 'local', ?, 0)",
          <Object?>[kind, kind, root],
        );
      }
    } finally {
      await live.close();
    }
  }

  Map<String, Object?> rawRow(String sql, [List<Object?> args = const []]) {
    final sqlite.Database db = sqlite.sqlite3.open(
      p.join(dstSupport, fushiDatabaseFileName),
      mode: sqlite.OpenMode.readOnly,
    );
    try {
      final sqlite.ResultSet rs = db.select(sql, args);
      expect(rs, hasLength(1), reason: sql);
      return Map<String, Object?>.from(rs.first);
    } finally {
      db.close();
    }
  }

  String landedEpisode() => p.join(dstVideos, 'v-src-playlist', '1-S01E02.mkv');

  /// 本机库里偏好 [key] 的值（去掉 `PrefCodec` 标签的 JSON 列表）里每条的 `path`（没有的为
  /// null）。
  List<String?> prefPaths(String key) {
    final String raw =
        rawRow('SELECT value FROM preferences WHERE key = ?', <Object?>[
              key,
            ])['value']!
            as String;
    return <String?>[
      for (final Object? e
          in jsonDecode(raw.substring(raw.indexOf(':') + 1)) as List<Object?>)
        (e! as Map<String, Object?>)['path'] as String?,
    ];
  }

  /// v182 本地发音库登记（fixture：源设备 support 顶层的副本 + 一个引用模式的外部库）导进来
  /// 之后：包里带着的副本解进库目录，登记按 v182 → v183 同一份换算指到库目录里的它；外部库
  /// 原样。清单没记源设备 support 根，副本值先落成 `fushi-ext:`，靠按名规则认出来。
  Future<void> expectLocalAudioLanded() async {
    const String copy = 'local_audio_1700000000000.db';
    final String landed = p.join(dstSupport, 'local_audio', copy);
    expect(File(landed).readAsStringSync(), 'FORVO');
    expect(File(p.join(dstSupport, copy)).existsSync(), isFalse);
    const String inLibrary = 'fushi-root://support/local_audio/$copy';
    expect(prefPaths('local_audio_dbs'), <String>[
      inLibrary,
      r'fushi-ext:F:\Audio\nhk.db',
    ]);
    expect(prefPaths('audio_source_configs'), <String?>[inLibrary, null]);
    expect(rootRegistry.resolve(StoredPath.parse(inLibrary)), landed);
  }

  test('合并导入：documents 下的值按源设备根落成 fushi-root（本机原样解析）；随包视频改到落点；'
      'fushi-src 的来源 id 换成本机的', () async {
    final String zip = buildFormat1Pack();
    // 本机：id 1 是一个**别的**文件夹（包内库的来源 1 = D:\Media\Anime，原样搬进来就挂到它上
    // 面），id 2 与包内库的来源 7 是同一个文件夹。
    await createLiveDb(<(String, String)>[
      ('book', r'D:\Books'),
      ('video', r'D:\Media\Anime\Movies'),
    ]);

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    expect(File(landedEpisode()).readAsStringSync(), 'EPISODE-2');
    final Map<String, Object?> video = rawRow(
      'SELECT video_path, cover_path, playlist_json FROM video_books '
      'WHERE book_uid = ?',
      <Object?>['v-src-playlist'],
    );
    final StoredPath landed = rootRegistry.toStored(landedEpisode());
    expect(landed, isA<RootedPath>(), reason: '落点在本机 documents 下，按受管根存');
    expect(video['video_path'], landed.encode(), reason: '随包视频改到落点');
    expect(
      video['cover_path'],
      'fushi-root://documents/video_covers/v-src-playlist.jpg',
      reason: '源设备 documents 下的值落成逻辑路径，不改写就能在本机解析',
    );
    expect(
      rootRegistry.resolve(StoredPath.parse(video['cover_path']! as String)),
      p.join(dstDocuments, 'video_covers', 'v-src-playlist.jpg'),
    );

    final List<String> episodes = <String>[
      for (final Object? e
          in jsonDecode(video['playlist_json']! as String) as List<Object?>)
        (e! as Map<String, Object?>)['path']! as String,
    ];
    expect(episodes, <String>[
      landed.encode(),
      // 包内库的来源 1（D:\Media\Anime）本机没有：落 fushi-ext 原样保留绝对路径，
      // 而不是 fushi-src://1/…（那会解析到本机来源 1 = D:\Books 下）。
      r'fushi-ext:D:\Media\Anime\Show\S01E03.mkv',
      // 包内库的来源 7 与本机来源 2 是同一个文件夹：换成本机 id。
      'fushi-src://2/movie.mkv',
    ]);

    final Map<String, Object?> book = rawRow(
      'SELECT extract_dir FROM epub_books WHERE book_key = ?',
      <Object?>['b-win-epub'],
    );
    expect(
      book['extract_dir'],
      'fushi-root://documents/books/b-win-epub/extracted',
    );
  });

  test('覆盖导入：包内库先按源设备根迁好再换进主库；本机回灌的设备本地行的 fushi-src 换成新库的'
      '来源', () async {
    final String zip = buildFormat1Pack();
    await createLiveDb(<(String, String)>[('video', r'E:\MyVideos')]);
    // 设备本地表（覆盖导入从 bak 回灌）：本机来源 1 下的一份探测缓存。
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      await live.customStatement(
        'INSERT INTO video_file_specs (file_path, file_size_bytes, '
        'file_modified_at, probed_at, probe_version) '
        "VALUES ('fushi-src://1/a.mkv', 1, 1, 1, 1)",
      );
    } finally {
      await live.close();
    }

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    expect(
      File(
        AppStorageArea.restoreSourceDatabase.pathUnder(dstSupport),
      ).existsSync(),
      isFalse,
      reason: '暂存的包内库已改名换进主库',
    );
    expect(File(landedEpisode()).readAsStringSync(), 'EPISODE-2');
    final Map<String, Object?> video = rawRow(
      'SELECT video_path, cover_path, playlist_json FROM video_books '
      'WHERE book_uid = ?',
      <Object?>['v-src-playlist'],
    );
    expect(
      video['video_path'],
      rootRegistry.toStored(landedEpisode()).encode(),
    );
    // BUG-5807：包内库按**源设备**根迁（`_migrateBackupBlob`），不是换进主库之后按本机根开库
    // 才迁——按本机根判，源设备 documents（[_srcDocuments]）下的值只会落成 fushi-ext:。
    expect(
      video['cover_path'],
      'fushi-root://documents/video_covers/v-src-playlist.jpg',
    );
    expect(
      rawRow('SELECT extract_dir FROM epub_books WHERE book_key = ?', <Object?>[
        'b-win-epub',
      ])['extract_dir'],
      'fushi-root://documents/books/b-win-epub/extracted',
    );
    final List<String> episodes = <String>[
      for (final Object? e
          in jsonDecode(video['playlist_json']! as String) as List<Object?>)
        (e! as Map<String, Object?>)['path']! as String,
    ];
    // 覆盖导入连来源表一起换成备份的：包内库的来源 id 原样有效。
    expect(episodes.skip(1), <String>[
      'fushi-src://1/Show/S01E03.mkv',
      'fushi-src://7/movie.mkv',
    ]);
    expect(
      rawRow('SELECT root_path FROM media_sources WHERE id = 1')['root_path'],
      r'D:\Media\Anime',
    );

    // 本机的 E:\MyVideos 不在新库的来源里：回灌的行落 fushi-ext，而不是挂到新库的来源 1
    // （D:\Media\Anime）下。
    expect(
      rawRow('SELECT file_path FROM video_file_specs')['file_path'],
      r'fushi-ext:E:\MyVideos\a.mkv',
    );
  });

  test('覆盖导入（不导入设置）：从本机回灌的路径类偏好里的 fushi-src 换成换进来的库的形态，'
      '解析到原文件', () async {
    final String zip = buildFormat1Pack();
    // 本机来源 1 是一个真实文件夹；包内库的来源 1 是 D:\Media\Anime。原样拷回来的
    // `fushi-src://1/…` 会静默解析到 D:\Media\Anime 下。
    final String localLib = p.join(tmp.path, 'LocalLib');
    final String subtitle = p.join(localLib, 'subs', 'a.srt');
    File(subtitle)
      ..createSync(recursive: true)
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    await createLiveDb(<(String, String)>[('video', localLib)]);
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      // 设置层的路径类偏好（`video_remote_subtitle`：远端视频手选字幕），库内形态。
      await live.customStatement(
        'INSERT INTO preferences (key, value, updated_at) VALUES (?, ?, 0)',
        <Object?>[
          'video_remote_subtitle',
          PrefCodec.encode(
            jsonEncode(<String, String>{'b1': 'fushi-src://1/subs/a.srt'}),
          ),
        ],
      );
    } finally {
      await live.close();
    }

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
      importSettings: false,
    );

    final String raw =
        rawRow('SELECT value FROM preferences WHERE key = ?', <Object?>[
              'video_remote_subtitle',
            ])['value']!
            as String;
    final String stored =
        (jsonDecode(PrefCodec.decode<String>(raw, ''))
                as Map<String, Object?>)['b1']!
            as String;
    expect(
      stored,
      isNot(startsWith('fushi-src://1/')),
      reason: r'换进来的库的来源 1 是 D:\Media\Anime，不是本机的 LocalLib',
    );
    final FushiDatabase after = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      final StoredPathMapper mapper = buildStoredPathMapper(
        rootRegistry.hostRoots,
        await readDatabaseDefinedRoots(after),
      );
      expect(
        p.equals(mapper.resolve(StoredPath.parse(stored)), subtitle),
        isTrue,
        reason: stored,
      );
    } finally {
      await after.close();
    }
    expect(
      File(AppStorageArea.restoreLocalLayer.pathUnder(dstSupport)).existsSync(),
      isFalse,
      reason: '回灌副本在成功收尾时删掉',
    );
    expect(
      File(BackupRestoreService.overwriteSnapshotPath(dstSupport)).existsSync(),
      isTrue,
      reason: 'pre-restore.bak 本体原样留作覆盖前快照',
    );
  });

  test('合并导入 v182 包：本地发音库副本解进库目录，登记换到库目录（按名认副本）', () async {
    final String zip = buildFormat1Pack(
      localAudio: const <String, String>{
        'local_audio_1700000000000.db': 'FORVO',
      },
    );
    await createLiveDb(const <(String, String)>[]);

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    await expectLocalAudioLanded();
  });

  test('覆盖导入 v182 包：本地发音库副本解进库目录，登记换到库目录（按名认副本）', () async {
    final String zip = buildFormat1Pack(
      localAudio: const <String, String>{
        'local_audio_1700000000000.db': 'FORVO',
      },
    );
    await createLiveDb(const <(String, String)>[]);

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    await expectLocalAudioLanded();
  });

  test('格式 2 清单里越界的包内路径：动任何文件之前整包拒绝', () async {
    final Directory srcDir = Directory(p.join(tmp.path, 'src2'))..createSync();
    final FushiDatabase src = FushiDatabase.forTestingDirectory(srcDir.path);
    await src.customSelect('SELECT 1').get();
    await src.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    await src.close();
    final List<int> meta = utf8.encode(
      jsonEncode(
        BackupMeta(
          appVersion: '4.0.0',
          schemaVersion: kFushiDbSchemaVersion,
          createdAt: DateTime.utc(2026, 12, 3),
          bookCount: 0,
          statsCount: 0,
          externalFiles: const <String, String>{
            'fushi-ext:/x/a.mp4': 'videos/../../evil.mp4',
          },
        ).toJson(),
      ),
    );
    final String zipPath = p.join(tmp.path, 'escape.zip');
    final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
    enc.addFile(
      File(p.join(srcDir.path, fushiDatabaseFileName)),
      fushiDatabaseFileName,
    );
    enc.addArchiveFile(ArchiveFile('backup_meta.json', meta.length, meta));
    enc.close();
    await createLiveDb(const <(String, String)>[]);
    final List<int> before = File(
      p.join(dstSupport, fushiDatabaseFileName),
    ).readAsBytesSync();

    await expectLater(
      BackupRestoreService.restoreBackup(
        dbDirectory: dstSupport,
        zipPath: zipPath,
      ),
      throwsA(isA<FormatException>()),
    );
    expect(
      File(p.join(dstSupport, fushiDatabaseFileName)).readAsBytesSync(),
      before,
    );
    expect(
      File(
        AppStorageArea.restoreSourceDatabase.pathUnder(dstSupport),
      ).existsSync(),
      isFalse,
    );
  });

  test('合并预览：格式比本版新的包返回 null（同一道门），格式 1 的包照常预览', () async {
    await createLiveDb(const <(String, String)>[]);
    final String format1 = buildFormat1Pack();
    // 同一个包内库，清单换成更新的格式号。
    final Archive archive = ZipDecoder().decodeBytes(
      File(format1).readAsBytesSync(),
    );
    final String newerZip = p.join(tmp.path, 'newer-preview.zip');
    final ZipFileEncoder enc = ZipFileEncoder()..create(newerZip);
    for (final ArchiveFile f in archive.files) {
      if (f.name == 'backup_meta.json') {
        final Map<String, dynamic> json =
            jsonDecode(utf8.decode(f.content as List<int>))
                as Map<String, dynamic>;
        json['formatVersion'] = kBackupFormatVersion + 1;
        final List<int> bytes = utf8.encode(jsonEncode(json));
        enc.addArchiveFile(ArchiveFile(f.name, bytes.length, bytes));
      } else {
        final List<int> bytes = f.content as List<int>;
        enc.addArchiveFile(ArchiveFile(f.name, bytes.length, bytes));
      }
    }
    enc.close();

    final FushiDatabase live = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      expect(
        await BackupRestoreService.previewMergeRestore(
          liveDb: live,
          dbDirectory: dstSupport,
          zipPath: newerZip,
        ),
        isNull,
      );
      expect(
        await BackupRestoreService.previewMergeRestore(
          liveDb: live,
          dbDirectory: dstSupport,
          zipPath: format1,
        ),
        isNotNull,
      );
    } finally {
      await live.close();
    }
  });

  test('格式比本版新的包：动任何文件之前拒绝', () async {
    final String zipPath = p.join(tmp.path, 'newer.zip');
    final List<int> meta = utf8.encode(
      jsonEncode(<String, Object?>{
        'appVersion': '9.0.0',
        'schemaVersion': kFushiDbSchemaVersion,
        'formatVersion': kBackupFormatVersion + 1,
        'createdAt': DateTime.utc(2027).toIso8601String(),
      }),
    );
    final List<int> fakeDb = utf8.encode('not read');
    final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
    enc.addArchiveFile(ArchiveFile('backup_meta.json', meta.length, meta));
    enc.addArchiveFile(
      ArchiveFile(fushiDatabaseFileName, fakeDb.length, fakeDb),
    );
    enc.close();
    await createLiveDb(const <(String, String)>[]);
    final List<int> before = File(
      p.join(dstSupport, fushiDatabaseFileName),
    ).readAsBytesSync();

    await expectLater(
      BackupRestoreService.restoreBackup(
        dbDirectory: dstSupport,
        zipPath: zipPath,
      ),
      throwsA(isA<UnsupportedBackupFormatException>()),
    );
    await expectLater(
      BackupRestoreService.mergeRestoreBackup(
        dbDirectory: dstSupport,
        zipPath: zipPath,
      ),
      throwsA(isA<UnsupportedBackupFormatException>()),
    );
    expect(
      File(p.join(dstSupport, fushiDatabaseFileName)).readAsBytesSync(),
      before,
    );
  });
}
