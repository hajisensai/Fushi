import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show QueryRow, Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart'
    show QbConnectionConfig;
import 'package:fushi_engine/media/torrent/download_save_root.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_layout_step.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// libtorrent `write_resume_data_buf` 形态的最小 resume 字典（键按字节序，`save_path` 是绝对路径）。
Uint8List _resume(String savePath) {
  final BytesBuilder b = BytesBuilder();
  void str(List<int> bytes) => b
    ..add(ascii.encode('${bytes.length}:'))
    ..add(bytes);
  b.add(ascii.encode('d'));
  str(ascii.encode('file-format'));
  str(ascii.encode('libtorrent resume file'));
  str(ascii.encode('file-version'));
  b.add(ascii.encode('i1e'));
  str(ascii.encode('info-hash'));
  str(List<int>.generate(20, (int i) => i));
  str(ascii.encode('save_path'));
  str(utf8.encode(savePath));
  b.add(ascii.encode('e'));
  return b.toBytes();
}

/// v183 宿主步骤 `d2/layout_server`：v182 服务端的数据目录布局搬到与 app 相同的布局，库里跟着
/// 改的是本地音频库清单与落在被搬目录里的来源根，库外跟着改的是内置引擎 resume 里的绝对
/// `save_path`（第 3 批 D2-server）。
void main() {
  late Directory tmp;
  late ServerPaths paths;
  late FushiDatabase db;

  String data(String rel) =>
      p.joinAll(<String>[paths.dataDir, ...rel.split('/')]);

  void write(String rel, String content) {
    File(data(rel))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String read(String rel) => File(data(rel)).readAsStringSync();
  bool exists(String rel) =>
      FileSystemEntity.typeSync(data(rel)) != FileSystemEntityType.notFound;

  FushiDatabase open({MigrationFaultInjector? faults}) => FushiDatabase(
    paths.support.path,
    hostContext: DatabaseHostContext.forTests(
      prefRegistry: kFushiServerPrefRegistry,
      faults: faults,
    ),
  );

  void writeBytes(String rel, Uint8List bytes) {
    File(data(rel))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  String? savePathOf(String rel) =>
      readFastResumeSavePath(File(data(rel)).readAsBytesSync());

  /// [qbittorrent]：服务端配置可能用过外接 qBittorrent（`mayUseExternalQbittorrent`）。
  HostStepRunner runner(
    FushiDatabase db, {
    MigrationFaultInjector? faults,
    bool qbittorrent = true,
  }) => HostStepRunner(
    db: db,
    side: HostStepSide.server,
    steps: <HostStep>[
      ServerLayoutStep(paths, db, externalQbittorrentConfigured: qbittorrent),
    ],
    faults: faults,
  );

  /// v182 服务端留下的布局（各子系统一份代表性文件）。
  Future<int> seedV182Layout() async {
    write('interconnect/sync-data/fushi-data/x.json', 'webdav');
    write('interconnect/sync-tls/cert.pem', 'cert');
    write('interconnect/video_fingerprints.json', '{}');
    write('interconnect/manga_ocr_jobs/j1/page.png', 'png');
    write('support/dictionaries/JMdict/blobs.bin', 'dict');
    write('support/manual_torrents/a.torrent', 'torrent');
    // 内置引擎的 resume：一个落在 v182 下载落盘根里，一个是用户自选的外部根（不动）。
    writeBytes(
      'support/torrent/resume/abc.resume',
      _resume(data('documents/downloads/anime')),
    );
    writeBytes(
      'support/torrent/resume/ext.resume',
      _resume(p.join(tmp.path, 'nas', 'anime')),
    );
    write('support/torrent/peer_leases.json', '[]');
    write('documents/downloads/Show/e1.mkv', 'video');
    write('support/local_audio_123.db', 'audio');
    write('support/local_audio_123.db-wal', 'wal');
    write('tmp/content_hash_cache.json', '{"h":1}');
    write('tmp/fushidicts/filter.bin', 'cache');
    write('tmp/graphic_sub_tracks/t.sup', 'cache');
    write('tmp/screen_ocr/s.png', 'cache');
    // v183 `d2/preferences` 之后的形态：内部副本已是 support 根下的逻辑路径；外部引用不动。
    await db.putPrefRowUnstamped(
      'local_audio_dbs',
      PrefCodec.encode(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'path': 'fushi-root://support/local_audio_123.db',
            'displayName': 'A',
            'enabled': true,
          },
          <String, Object?>{
            'path': 'fushi-ext:/mnt/audio/other.db',
            'displayName': 'B',
            'enabled': true,
          },
        ]),
      ),
    );
    return db.insertMediaSource(
      MediaSourcesCompanion(
        label: const Value('fushi_server downloads'),
        mediaKind: const Value('video'),
        transport: const Value('local'),
        rootPath: Value(data('documents/downloads')),
        recursive: const Value(true),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('server_layout_step_');
    paths = ServerPaths(p.join(tmp.path, 'data'));
    await paths.ensureLayout();
    rootRegistry.reset();
    rootRegistry.registerRoots(serverStorageRoots(paths));
    db = open();
  });

  tearDown(() async {
    await db.close();
    rootRegistry.reset();
    tmp.deleteSync(recursive: true);
  });

  test('旧布局整体搬到与 app 相同的落点，库里的清单与来源根跟着改', () async {
    final int sourceId = await seedV182Layout();

    final HostStepReport report = await runner(db).run();
    expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);

    expect(read('support/sync-data/fushi-data/x.json'), 'webdav');
    expect(read('support/sync-tls/cert.pem'), 'cert');
    expect(read('support/video_fingerprints.json'), '{}');
    expect(read('support/manga_ocr_jobs/j1/page.png'), 'png');
    expect(read('documents/dictionaryResources/JMdict/blobs.bin'), 'dict');
    expect(read('documents/manual_torrents/a.torrent'), 'torrent');
    // resume 跟着目录搬走，save_path 改到新的下载落盘根，下载列表按新根照样认得出这个种子；
    // 外部根原样。
    expect(
      savePathOf('documents/anime_downloads/resume/abc.resume'),
      p.join(paths.downloads.path, 'anime'),
    );
    expect(
      TorrentSaveRoots(active: paths.downloads.path).ownsCategoryPath(
        savePathOf('documents/anime_downloads/resume/abc.resume')!,
        'anime',
      ),
      isTrue,
    );
    expect(
      savePathOf('documents/anime_downloads/resume/ext.resume'),
      p.join(tmp.path, 'nas', 'anime'),
    );
    expect(read('documents/anime_downloads/peer_leases.json'), '[]');
    expect(read('documents/anime_downloads/content/Show/e1.mkv'), 'video');
    expect(read('support/local_audio/local_audio_123.db'), 'audio');
    expect(read('support/local_audio/local_audio_123.db-wal'), 'wal');
    expect(read('cache/content_hash_cache.json'), '{"h":1}');
    for (final String gone in <String>[
      'interconnect',
      'support/dictionaries',
      'support/manual_torrents',
      'support/torrent',
      'documents/downloads',
      'support/local_audio_123.db',
      'tmp/content_hash_cache.json',
      'tmp/fushidicts',
      'tmp/graphic_sub_tracks',
      'tmp/screen_ocr',
    ]) {
      expect(exists(gone), isFalse, reason: gone);
    }

    // 落点与登记表逐字节一致（运行期从这里取路径）。
    expect(
      paths.dictionaryResources.path,
      data('documents/dictionaryResources'),
    );
    expect(paths.downloads.path, data('documents/anime_downloads/content'));
    expect(paths.syncData.path, paths.support.path);

    final String raw = (await db.getPref('local_audio_dbs'))!;
    final List<Object?> entries =
        jsonDecode(PrefCodec.decode<Object?>(raw, null)! as String)
            as List<Object?>;
    expect(
      entries.map((Object? e) => (e! as Map<String, Object?>)['path']),
      <String>[
        'fushi-root://support/local_audio/local_audio_123.db',
        'fushi-ext:/mnt/audio/other.db',
      ],
    );
    final MediaSourceRow source = (await db.getAllMediaSources()).singleWhere(
      (MediaSourceRow r) => r.id == sourceId,
    );
    expect(source.rootPath, paths.downloads.path);
  });

  test('解不开的本地发音库登记行原样留着，计数进账本 detail', () async {
    await seedV182Layout();
    await db.customStatement(
      'INSERT OR IGNORE INTO profiles (id, name, uid, created_at, updated_at) '
      "VALUES (77, 'Layout', '0193a000-0000-7000-8000-0000000000aa', 0, 0)",
    );
    await db.customStatement(
      'INSERT INTO profile_settings (profile_id, category, key, value) '
      "VALUES (77, 'pref', 'local_audio_dbs', 'j:[not json')",
    );

    final ServerLayoutStep s = ServerLayoutStep(
      paths,
      db,
      externalQbittorrentConfigured: true,
    );
    await s.prepare();
    final Map<String, Object?> detail = await db.transaction(() => s.apply(db));
    await s.finish();

    expect(detail['localAudioEntriesRewritten'], 1);
    expect(detail['localAudioEntriesUndecodable'], 1);
    expect(
      await db
          .customSelect(
            'SELECT value FROM profile_settings '
            "WHERE key = 'local_audio_dbs'",
          )
          .map((QueryRow r) => r.read<String>('value'))
          .getSingle(),
      'j:[not json',
    );
  });

  test('改库提交后、搬文件前崩溃：下次启动只补搬，库不再改', () async {
    await seedV182Layout();
    final FushiDatabase crashing = open();
    await expectLater(
      runner(crashing, faults: _CrashAfterCommit()).run(),
      throwsA(isA<_InjectedCrash>()),
    );
    await crashing.close();
    expect(read('support/dictionaries/JMdict/blobs.bin'), 'dict');

    final HostStepReport report = await runner(db).run();
    expect(report.alreadyDone, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(read('documents/dictionaryResources/JMdict/blobs.bin'), 'dict');
    expect(read('documents/anime_downloads/content/Show/e1.mkv'), 'video');
    expect(exists('interconnect'), isFalse);
    expect(
      savePathOf('documents/anime_downloads/resume/abc.resume'),
      p.join(paths.downloads.path, 'anime'),
    );
  });

  test('目录已搬、resume 还没改写时崩溃：下次启动的收尾补改，再跑一次是空操作', () async {
    await seedV182Layout();
    await runner(db).run();
    // 模拟「搬完目录、改写 resume 之前」崩溃：新落点的 resume 仍记着旧下载落盘根。
    writeBytes(
      'documents/anime_downloads/resume/abc.resume',
      _resume(data('documents/downloads/anime')),
    );

    final HostStepReport again = await runner(db).run();
    expect(again.alreadyDone, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    final Uint8List rebased = File(
      data('documents/anime_downloads/resume/abc.resume'),
    ).readAsBytesSync();
    expect(
      readFastResumeSavePath(rebased),
      p.join(paths.downloads.path, 'anime'),
    );

    await runner(db).run();
    expect(
      File(
        data('documents/anime_downloads/resume/abc.resume'),
      ).readAsBytesSync(),
      orderedEquals(rebased),
    );
    expect(exists('documents/downloads'), isFalse);
  });

  /// v182 留下的一条下载任务记录（保存根是 v182 下载落盘根本身，d2 段之后存成
  /// `fushi-root://downloads/`），[files] 是种子内原始相对路径。
  Future<void> seedJob(
    String jobId, {
    required String backendKind,
    List<String> files = const <String>[],
  }) async {
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: jobId,
        resourceProvider: 'nyaa:test',
        selectedResourceId: jobId,
        mediaKind: 'tv',
        title: jobId,
        backendKind: backendKind,
        fingerprint: 'fp',
        torrentHash: Value<String?>('hash-$jobId'),
        observedSavePath: Value<StoredPath?>(
          StoredPath.inRoot(StorageRootId.downloads, ''),
        ),
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    for (final String rel in files) {
      await db.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          originalRelativePath: rel,
          currentRelativePath: rel,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
    }
  }

  Future<void> expectRefused({
    bool qbittorrent = true,
    List<String> jobTorrents = const <String>[],
    List<String> leaseTorrents = const <String>[],
  }) => expectLater(
    runner(db, qbittorrent: qbittorrent).run(),
    throwsA(
      isA<ServerLayoutExternalTorrentClientException>()
          .having(
            (ServerLayoutExternalTorrentClientException e) => e.source,
            'source',
            data('documents/downloads'),
          )
          .having(
            (ServerLayoutExternalTorrentClientException e) => e.target,
            'target',
            paths.downloads.path,
          )
          .having(
            (ServerLayoutExternalTorrentClientException e) => e.jobTorrents,
            'jobTorrents',
            jobTorrents,
          )
          .having(
            (ServerLayoutExternalTorrentClientException e) => e.leaseTorrents,
            'leaseTorrents',
            leaseTorrents,
          ),
    ),
  );

  /// v182 的远程租约文件（v2 形态）。
  void writeLeases(List<String> hashes) => write(
    'support/torrent/peer_leases.json',
    jsonEncode(<String, Object?>{
      'leases': <Map<String, Object?>>[
        for (final String hash in hashes)
          <String, Object?>{'hash': hash, 'owner': 'peer', 'createdAt': 1},
      ],
    }),
  );

  test(
    'v182 记录里有交给 qBittorrent 的种子、载荷还在旧下载落盘根：改库之前拒绝，什么都不搬（与本次解析的后端无关）',
    () async {
      await seedV182Layout();
      await seedJob(
        'qb',
        backendKind: QbConnectionConfig.backendQbittorrent,
        files: <String>['Show/e1.mkv'],
      );

      // 任务行的 backend_kind 本身就是归属证据：配置里现在没有 qB 也照样拦。
      await expectRefused(qbittorrent: false, jobTorrents: <String>['hash-qb']);
      expect(read('documents/downloads/Show/e1.mkv'), 'video');
      expect(read('support/dictionaries/JMdict/blobs.bin'), 'dict');
      expect(
        await MigrationSegmentLedger.isRecorded(
          db,
          V183HostStepId.d2LayoutServer.id,
        ),
        isFalse,
      );

      // 管理员在 qBittorrent 里把种子移走后重启：旧根里别的（内置引擎时期的）文件照搬。
      write('documents/downloads/Other/e2.mkv', 'embedded');
      File(data('documents/downloads/Show/e1.mkv')).deleteSync();
      final HostStepReport report = await runner(db).run();
      expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
      expect(
        read('documents/anime_downloads/content/Other/e2.mkv'),
        'embedded',
      );
      expect(exists('documents/downloads'), isFalse);
    },
  );

  test('qBittorrent 任务还在下载（没有文件行）、保存根在旧下载落盘根：拒绝；旧根清空后放行', () async {
    await seedV182Layout();
    await seedJob('qb', backendKind: QbConnectionConfig.backendQbittorrent);

    await expectRefused(jobTorrents: <String>['hash-qb']);

    File(data('documents/downloads/Show/e1.mkv')).deleteSync();
    final HostStepReport report = await runner(db).run();
    expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
  });

  test('v182 的种子都归内置引擎（任务行 + 有 resume 的远程租约）：照搬，不拦', () async {
    await seedV182Layout();
    await seedJob(
      'emb',
      backendKind: QbConnectionConfig.backendEmbedded,
      files: <String>['Show/e1.mkv'],
    );
    write(
      'support/torrent/peer_leases.json',
      jsonEncode(<String, Object?>{
        'leases': <Map<String, Object?>>[
          <String, Object?>{'hash': 'abc', 'owner': 'peer', 'createdAt': 1},
        ],
      }),
    );

    final HostStepReport report = await runner(db).run();
    expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(read('documents/anime_downloads/content/Show/e1.mkv'), 'video');
  });

  test(
    '配了外接 qBittorrent、远程租约没有对应的内置引擎 resume（可能经 qBittorrent 加的）、旧根里还有文件：拒绝，点名租约与租约文件',
    () async {
      await seedV182Layout();
      writeLeases(<String>['abc', 'viaqb']);

      await expectRefused(leaseTorrents: <String>['viaqb']);
      expect(read('documents/downloads/Show/e1.mkv'), 'video');
      try {
        await runner(db).run();
        fail('should refuse');
      } on ServerLayoutExternalTorrentClientException catch (e) {
        expect(e.leaseFile, data('support/torrent/peer_leases.json'));
        // 处置说明点名种子、租约文件，并给出「qB 里没有的是悬空租约、删掉」这条出路。
        expect(e.toString(), contains('viaqb'));
        expect(
          e.toString(),
          contains(data('support/torrent/peer_leases.json')),
        );
        expect(e.toString(), contains('stale leases'));
      }

      // 管理员确认 qBittorrent 里没有 viaqb、从租约文件里删掉后重启：照搬。
      writeLeases(<String>['abc']);
      final HostStepReport report = await runner(db).run();
      expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    },
  );

  test(
    'BUG-6244：只用内置引擎的服务端，悬空租约（resume 被挪走 / 摘种失败遗留）+ 旧根里内置引擎的数据：照常迁移',
    () async {
      await seedV182Layout();
      // 一颗有 resume 的远程种子 + 多颗 resume 已不在的悬空租约；没有任何下载任务行。
      writeLeases(<String>['abc', 'gone1', 'gone2', 'gone3']);
      write('documents/downloads/Audiobook Collection/a.m4b', 'audio');
      write('documents/downloads/.abc.parts', 'parts');

      final HostStepReport report = await runner(db, qbittorrent: false).run();

      expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
      expect(read('documents/anime_downloads/content/Show/e1.mkv'), 'video');
      expect(
        read('documents/anime_downloads/content/Audiobook Collection/a.m4b'),
        'audio',
      );
      expect(read('documents/anime_downloads/content/.abc.parts'), 'parts');
      expect(exists('documents/downloads'), isFalse);
      // 租约文件原样搬走（清理归运行期的租约存储），内置引擎 resume 改到新落点。
      expect(
        (jsonDecode(read('documents/anime_downloads/peer_leases.json'))
            as Map<String, Object?>)['leases'],
        hasLength(4),
      );
      expect(
        savePathOf('documents/anime_downloads/resume/abc.resume'),
        data('documents/anime_downloads/content/anime'),
      );
    },
  );

  test('mayUseExternalQbittorrent：显式内置引擎或没配 qB 地址时为 false', () {
    final ServerConfig base = ServerConfig.defaults(dataDir: tmp.path);
    ServerConfig with_(String engine, String? url) =>
        base.copyWith(torrentEngine: engine, qbittorrentUrl: url);
    expect(
      with_(
        ServerConfig.torrentEngineEmbedded,
        'http://qb:8080',
      ).mayUseExternalQbittorrent,
      isFalse,
    );
    expect(
      with_(ServerConfig.torrentEngineAuto, null).mayUseExternalQbittorrent,
      isFalse,
    );
    expect(
      with_(ServerConfig.torrentEngineAuto, '  ').mayUseExternalQbittorrent,
      isFalse,
    );
    expect(
      with_(
        ServerConfig.torrentEngineAuto,
        'http://qb:8080',
      ).mayUseExternalQbittorrent,
      isTrue,
    );
    expect(
      with_(
        ServerConfig.torrentEngineQbittorrent,
        'http://qb:8080',
      ).mayUseExternalQbittorrent,
      isTrue,
    );
  });

  test('qBittorrent 任务的载荷已不在旧根（只剩内置引擎时期的文件）：照搬，不拦', () async {
    await seedV182Layout();
    await seedJob(
      'qb',
      backendKind: QbConnectionConfig.backendQbittorrent,
      files: <String>['Moved/e9.mkv'],
    );

    final HostStepReport report = await runner(db).run();
    expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(read('documents/anime_downloads/content/Show/e1.mkv'), 'video');
  });

  test('新布局里已有同名的不同东西：改库之前拒绝，源与账本都不动', () async {
    await seedV182Layout();
    write('documents/dictionaryResources/JMdict/blobs.bin', 'other');

    await expectLater(
      runner(db).run(),
      throwsA(isA<ServerLayoutConflictException>()),
    );
    expect(read('support/dictionaries/JMdict/blobs.bin'), 'dict');
    expect(
      await MigrationSegmentLedger.isRecorded(
        db,
        V183HostStepId.d2LayoutServer.id,
      ),
      isFalse,
    );
  });

  test('新装（没有旧布局）：照样记账，什么也不搬', () async {
    final HostStepReport report = await runner(db).run();
    expect(report.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(Directory(paths.dictionaryResources.path).existsSync(), isTrue);
    expect(exists('interconnect'), isFalse);
  });

  test('迁移判根用 v182 布局：旧下载目录就是 downloads 根', () {
    final StorageRootTable v182 = serverV182MigrationRoots(paths.dataDir);
    expect(v182.pathOf(StorageRootId.downloads), data('documents/downloads'));
    expect(v182.pathOf(StorageRootId.scratch), isNull);
    final StorageRootTable windows = serverV182MigrationRoots(r'D:\fushi\data');
    expect(
      windows.pathOf(StorageRootId.downloads),
      r'D:\fushi\data\documents\downloads',
    );
    expect(
      serverStorageRoots(paths).pathOf(StorageRootId.downloads),
      paths.area(EngineStorageArea.downloadSaveRoot).path,
    );
  });

  test('开本机库升级的根表带受管区域（D3 回填要判区域），备份包内库不带', () async {
    final StorageRootTable live = await serverDatabaseHostContext(
      paths,
    ).resolveRoots();
    expect(live.managedAreas.areas, kServerStorageAreas.managedAreas.areas);
    expect(live.managedAreas.areas, isNotEmpty);
    final StorageRootTable blob = await serverBackupBlobHostContext(
      paths.dataDir,
    ).resolveRoots();
    expect(blob.managedAreas.areas, isEmpty);
  });
}

final class _InjectedCrash implements Exception {}

final class _CrashAfterCommit implements MigrationFaultInjector {
  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == MigrationFaultPoint.hostStepAfterCommit) {
      throw _InjectedCrash();
    }
  }
}
