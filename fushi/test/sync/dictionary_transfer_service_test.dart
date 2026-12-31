/// 按 host 推送 / 下载单本词典（[DictionaryTransferService]）。
///
/// 两台真实 [FushiSyncServer]（各带 [LocalLibraryHostService] + 真库 + 真资源目录）
/// 同时配对在本机：请求只能打到选中的那一台；选中的那台连不上就报错，绝不改投另一台。
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/dictionary_transfer_service.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<void> _seedDictionary(
  FushiDatabase db,
  Directory dictRoot,
  String name,
) async {
  await db.upsertDictionaryMeta(
    DictionaryMetadataCompanion.insert(
      name: name,
      formatKey: 'yomichan',
      order: 0,
      type: const Value('term'),
      metadataJson: const Value('{}'),
      hiddenLanguagesJson: const Value('[]'),
      collapsedLanguagesJson: const Value('[]'),
    ),
  );
  final Directory dir = Directory(p.join(dictRoot.path, name))
    ..createSync(recursive: true);
  // 装载必需的三组文件都在（kDictionaryRequiredFileGroups）：同步按文件判「本机有没有这本」。
  File(p.join(dir.path, 'index.json')).writeAsStringSync('{}');
  File(p.join(dir.path, 'blobs.bin')).writeAsBytesSync(<int>[1, 2, 3]);
  File(p.join(dir.path, 'key.index')).writeAsBytesSync(<int>[4, 5]);
}

Future<Set<String>> _names(FushiDatabase db) async => <String>{
  for (final DictionaryMetaRow r in await db.getAllDictionaryMetadata()) r.name,
};

/// 一台测试 host：真库 + 真资源目录 + 真同步服务器。
class _Host {
  _Host._(this.db, this.dictRoot, this.server);

  final FushiDatabase db;
  final Directory dictRoot;
  final FushiSyncServer server;

  String get url => 'http://127.0.0.1:${server.port}';

  static Future<_Host> start(Directory work, String id, String token) async {
    final FushiDatabase db = _memDb();
    final Directory dictRoot = Directory(p.join(work.path, '${id}_dicts'))
      ..createSync();
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: p.join(work.path, '${id}_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: dictRoot,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      ),
    );
    await server.start();
    return _Host._(db, dictRoot, server);
  }

  Future<void> stop() async {
    await server.stop();
    await db.close();
  }
}

/// 转发到真 host 的薄代理，但把词典包 GET（`/api/library/dictionaries/<名>/…`）
/// 一律回 404：模拟 host 在「列表确认有」和「取包」之间删掉了这本词典。
Future<HttpServer> _startPackage404Proxy(String upstream) async {
  final HttpServer proxy = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final HttpClient client = HttpClient()..autoUncompress = false;
  proxy.listen((HttpRequest req) async {
    final String path = req.uri.path;
    if (req.method == 'GET' &&
        path.startsWith('/api/library/dictionaries/') &&
        path.length > '/api/library/dictionaries/'.length) {
      await req.drain<void>();
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final HttpClientRequest out = await client.openUrl(
      req.method,
      Uri.parse('$upstream${req.uri}'),
    );
    req.headers.forEach((String name, List<String> values) {
      if (name == 'host' || name == 'content-length') return;
      for (final String v in values) {
        out.headers.add(name, v);
      }
    });
    await out.addStream(req);
    final HttpClientResponse res = await out.close();
    req.response.statusCode = res.statusCode;
    res.headers.forEach((String name, List<String> values) {
      if (name == 'transfer-encoding' || name == 'content-length') return;
      for (final String v in values) {
        req.response.headers.add(name, v);
      }
    });
    await req.response.addStream(res);
    await req.response.close();
  });
  return proxy;
}

void main() {
  // V-B4：带 hostId 的明文地址拿凭据前要当场 ping 核对；这里的对端是 MockClient / 本机
  // 假服务，把身份核对视为通过（选路本身由 interconnect_peer_addresses 的测试覆盖）。
  setUp(() {
    resetInterconnectRaceCache();
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
  });
  tearDown(() {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
  });
  late Directory work;
  late _Host hostA;
  late _Host hostB;
  late FushiDatabase local;
  late Directory localDictRoot;
  late Directory tmp;

  /// 每次探测的地址（按 host 归类断言「另一台从没被碰过」）。
  late List<String> probed;

  /// 探测时视为连不上的地址。
  late Set<String> down;

  late List<SyncRunReport> postRuns;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('dict_transfer_');
    hostA = await _Host.start(work, 'a', 'token-a');
    hostB = await _Host.start(work, 'b', 'token-b');
    local = _memDb();
    localDictRoot = Directory(p.join(work.path, 'local_dicts'))..createSync();
    tmp = Directory(p.join(work.path, 'tmp'))..createSync();
    probed = <String>[];
    down = <String>{};
    postRuns = <SyncRunReport>[];
    await SyncRepository(local).setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(
        url: hostA.url,
        hostId: 'host-a',
        token: 'token-a',
        deviceName: 'A',
      ),
      FushiClientUrl(
        url: hostB.url,
        hostId: 'host-b',
        token: 'token-b',
        deviceName: 'B',
      ),
    ]);
  });

  tearDown(() async {
    await hostA.stop();
    await hostB.stop();
    await local.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  DictionaryTransferService service() => DictionaryTransferService(
    db: local,
    dictionaryResourceRoot: localDictRoot,
    tempDir: tmp,
    onPostRun: (SyncRunReport r) async => postRuns.add(r),
    backendFor: (String hostId) => InterconnectSyncBackend.scopedToHost(
      hostId,
      probe: (String url, String token) async {
        probed.add(url);
        return !down.contains(url);
      },
    ),
  );

  bool touched(_Host host) => probed.any((String u) => u.startsWith(host.url));

  group('host-scoped session', () {
    test('push goes only to the chosen host', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');

      final DictionaryTransferResult result = await service().pushToHost(
        'host-b',
        'JMdict',
      );

      expect(result, isA<DictionaryTransferDone>());
      expect(await _names(hostB.db), contains('JMdict'));
      expect(await _names(hostA.db), isNot(contains('JMdict')));
      expect(touched(hostA), isFalse, reason: 'host A must never be probed');
      // 推完对账：host-b 的目录行有了这本 → 管理页这一行翻成「两者」。
      final List<RemoteDictionaryMetaRow> catalog = await local
          .getAllRemoteDictionaryMetadata();
      expect(
        catalog.map((RemoteDictionaryMetaRow r) => '${r.hostId}/${r.name}'),
        contains('host-b/JMdict'),
      );
      expect(
        catalog.where((RemoteDictionaryMetaRow r) => r.hostId == 'host-a'),
        isEmpty,
      );
    });

    test('unreachable chosen host fails without falling back', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');
      down.add(hostA.url);

      final DictionaryTransferResult result = await service().pushToHost(
        'host-a',
        'JMdict',
      );

      expect(result, isA<DictionaryTransferFailed>());
      expect(
        (result as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.unreachable,
      );
      expect(touched(hostB), isFalse, reason: 'no fallback to host B');
      expect(await _names(hostB.db), isNot(contains('JMdict')));
      expect(await _names(hostA.db), isNot(contains('JMdict')));
    });

    test('host that is not paired reports notPaired', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');

      final DictionaryTransferResult result = await service().pushToHost(
        'host-z',
        'JMdict',
      );

      expect(
        (result as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.notPaired,
      );
      expect(probed, isEmpty);
    });

    test('rejected pairing token reports unauthorized', () async {
      await SyncRepository(local).setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: hostA.url, hostId: 'host-a', token: 'wrong'),
        FushiClientUrl(url: hostB.url, hostId: 'host-b', token: 'token-b'),
      ]);
      await _seedDictionary(hostA.db, hostA.dictRoot, '明镜');

      final DictionaryTransferResult result = await service().downloadFromHost(
        'host-a',
        '明镜',
      );

      expect(
        (result as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.unauthorized,
      );
      expect(await _names(local), isNot(contains('明镜')));
    });
  });

  group('download', () {
    test(
      'imports from the chosen host and runs the post-import hook',
      () async {
        await _seedDictionary(hostA.db, hostA.dictRoot, '明镜');
        await _seedDictionary(hostB.db, hostB.dictRoot, 'Other');
        final List<DictionaryTransferStage> stages =
            <DictionaryTransferStage>[];

        final DictionaryTransferResult result = await service()
            .downloadFromHost(
              'host-a',
              '明镜',
              onProgress: (DictionaryTransferProgress p) => stages.add(p.stage),
            );

        expect(result, isA<DictionaryTransferDone>());
        expect(await _names(local), <String>{'明镜'});
        expect(touched(hostB), isFalse);
        expect(stages, contains(DictionaryTransferStage.importing));
        expect(postRuns, hasLength(1));
        expect(postRuns.single.dictionariesImported, 1);
        expect(postRuns.single.errors, isEmpty);
        final List<RemoteDictionaryMetaRow> catalog = await local
            .getAllRemoteDictionaryMetadata();
        expect(
          catalog.map((RemoteDictionaryMetaRow r) => '${r.hostId}/${r.name}'),
          <String>['host-a/明镜'],
        );
      },
    );

    test('same-name local dictionary means already installed', () async {
      await _seedDictionary(hostA.db, hostA.dictRoot, 'JMdict');
      await _seedDictionary(local, localDictRoot, 'JMdict');
      final DateTime installedAt = File(
        p.join(localDictRoot.path, 'JMdict', 'blobs.bin'),
      ).lastModifiedSync();

      final DictionaryTransferResult result = await service().downloadFromHost(
        'host-a',
        'JMdict',
      );

      expect(result, isA<DictionaryTransferAlreadyPresent>());
      // 要问过那台 host 才知道它的是不是新版；一样就什么也不下、不导入。
      expect(touched(hostB), isFalse);
      expect(postRuns.single.dictionariesImported, 0);
      expect(
        File(
          p.join(localDictRoot.path, 'JMdict', 'blobs.bin'),
        ).lastModifiedSync(),
        installedAt,
      );
    });

    // 反馈 ujt4V8GdT8：本机登记着、文件被删了（外部书库整树被删）——以前按元数据判「已装」，
    // 直接回 AlreadyPresent，host 上明明有却拉不回来。
    test('local dictionary whose files are gone is restored from the host, '
        'keeping local order / switches / rename', () async {
      await _seedDictionary(hostA.db, hostA.dictRoot, 'JMdict');
      await _seedDictionary(local, localDictRoot, 'JMdict');
      await local.applyDictionaryMetaProfileColumns(
        name: 'JMdict',
        order: 5,
        hiddenLanguagesJson: '["ja"]',
        collapsedLanguagesJson: '["ja"]',
        expandedLanguagesJson: '[]',
        languageOverride: 'ja',
        metadataJson: '{"kanjiHidden":"true"}',
      );
      await (local.update(
        local.dictionaryMetadata,
      )..where(($DictionaryMetadataTable t) => t.name.equals('JMdict'))).write(
        const DictionaryMetadataCompanion(displayName: Value<String?>('辞書')),
      );
      Directory(
        p.join(localDictRoot.path, 'JMdict'),
      ).deleteSync(recursive: true);

      final DictionaryTransferResult result = await service().downloadFromHost(
        'host-a',
        'JMdict',
      );

      expect(result, isA<DictionaryTransferDone>());
      expect(
        File(p.join(localDictRoot.path, 'JMdict', 'key.index')).existsSync(),
        isTrue,
        reason: '文件拉回来了',
      );
      final DictionaryMetaRow row =
          (await local.getAllDictionaryMetadata()).single;
      expect(row.order, 5, reason: '恢复不是新装：顺序照旧');
      expect(row.hiddenLanguagesJson, '["ja"]', reason: '开关照旧');
      expect(row.collapsedLanguagesJson, '["ja"]');
      expect(row.languageOverride, 'ja');
      expect(row.displayName, '辞書', reason: '改名照旧');
      expect(row.metadataJson, contains('"kanjiHidden":"true"'));
      expect(postRuns.single.dictionariesImported, 1);
    });

    test(
      'host deleting it between list and fetch (package 404) is notFound',
      () async {
        await _seedDictionary(hostA.db, hostA.dictRoot, 'Gone');
        final HttpServer proxy = await _startPackage404Proxy(hostA.url);
        addTearDown(() => proxy.close(force: true));
        // 后台 isolate 下载路径也要把 404 的类型原样带回（不匹配文案）。
        InterconnectSyncBackend.debugIsolateUnpinnedDownloads = true;
        addTearDown(
          () => InterconnectSyncBackend.debugIsolateUnpinnedDownloads = false,
        );
        await SyncRepository(local).setFushiClientUrls(<FushiClientUrl>[
          FushiClientUrl(
            url: 'http://127.0.0.1:${proxy.port}',
            hostId: 'host-a',
            token: 'token-a',
            deviceName: 'A',
          ),
        ]);

        final DictionaryTransferResult result = await service()
            .downloadFromHost('host-a', 'Gone');

        expect(result, isA<DictionaryTransferFailed>());
        expect(
          (result as DictionaryTransferFailed).kind,
          DictionaryTransferFailureKind.notFound,
        );
        expect(await _names(local), isEmpty);
      },
    );

    test('dictionary missing on the host reports notFound', () async {
      final DictionaryTransferResult result = await service().downloadFromHost(
        'host-a',
        'Nope',
      );

      expect(
        (result as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.notFound,
      );
      expect(await _names(local), isEmpty);
    });
  });

  group('push', () {
    test('host that already has it reports alreadyPresent', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');
      await _seedDictionary(hostA.db, hostA.dictRoot, 'JMdict');

      final DictionaryTransferResult result = await service().pushToHost(
        'host-a',
        'JMdict',
      );

      expect(result, isA<DictionaryTransferAlreadyPresent>());
      expect(postRuns.single.dictionariesExported, 0);
    });

    // 文件丢了的那本只剩元数据：推出去是空包（对端会装上一本坏词典），当本机没有。
    test('local dictionary whose files are gone is not pushed', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');
      Directory(
        p.join(localDictRoot.path, 'JMdict'),
      ).deleteSync(recursive: true);

      final DictionaryTransferResult result = await service().pushToHost(
        'host-a',
        'JMdict',
      );

      expect(
        (result as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.notFound,
      );
      expect(await _names(hostA.db), isNot(contains('JMdict')));
    });

    test('a second transfer while one runs reports busy', () async {
      await _seedDictionary(local, localDictRoot, 'JMdict');
      final DictionaryTransferService s = service();

      final Future<DictionaryTransferResult> first = s.pushToHost(
        'host-a',
        'JMdict',
      );
      final DictionaryTransferResult second = await s.pushToHost(
        'host-b',
        'JMdict',
      );

      expect(
        (second as DictionaryTransferFailed).kind,
        DictionaryTransferFailureKind.busy,
      );
      expect(await first, isA<DictionaryTransferDone>());
      expect(await _names(hostB.db), isNot(contains('JMdict')));
    });
  });

  group('classifyDictionaryTransferError', () {
    test('disk full is outOfDisk', () {
      expect(
        classifyDictionaryTransferError(
          const FileSystemException(
            'write failed',
            '/x',
            OSError('No space left on device', 28),
          ),
        ),
        DictionaryTransferFailureKind.outOfDisk,
      );
    });

    test('other file errors stay generic', () {
      expect(
        classifyDictionaryTransferError(
          const FileSystemException('denied', '/x', OSError('Access', 5)),
        ),
        DictionaryTransferFailureKind.failed,
      );
    });
  });
}
