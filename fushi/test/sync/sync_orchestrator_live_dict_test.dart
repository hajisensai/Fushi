/// Task 5：orchestrator 分流集成测试。
///
/// 用例 A：互联（InterconnectSyncBackend）走 live 路径——调用 host 的
///   /api/library/dictionaries 端点，绝不创建 __dictionaries__ 文件夹。
/// 用例 B：非 FushiClient 后端（FakeSyncBackend）仍走 staged 路径——
///   仍会调用 ensureNamespace(__dictionaries__)。
///
/// 词典名使用真实 CJK 名（「明镜」），覆盖 server URI 解码路径。
/// server 端双重解码 bug 已在 fushi_sync_server.dart 修复（去掉
/// _handleLibraryDictionaries 里多余的 Uri.decodeComponent 调用）。
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'fake_asset_store.dart';
import '../support/app_host_test_assembly.dart';

// ── helpers ──────────────────────────────────────────────────────────────────

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 在 [db] + [dictRoot] 里建一个名为 [name] 的合法词典（元数据 + 资源文件）。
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

/// 构造并认证一个 [InterconnectSyncBackend]，fake probe 总返回 true。
///
/// 配对列表写在本机库 [db] 里（与 orchestrator 同一个库，同生产）：按 host 记账的状态
/// （词典目录行等）经配对账本核对 host 键（`SyncRepository.updateHostKeyedState`），配对
/// 不在这个库里就对不上任何一台 host。
Future<InterconnectSyncBackend> _buildClientBackend({
  required FushiDatabase db,
  required String base,
  required String token,
}) async {
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.applyManualFushiClientToken(token);
  final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
    (String u, String t) async => true,
  );
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

/// 用 [backend] 构造只开 syncDictionary 的 orchestrator。
SyncOrchestrator _orchestrator(
  FushiDatabase db,
  SyncRemote backend,
  Directory dictRoot,
  Directory tmp,
) => SyncOrchestrator(
  db: db,
  backend: backend,
  dictionaryResourceRoot: dictRoot,
  audioDatabaseRoot: tmp,
  tempDir: tmp,
  enabled: const <SyncToggle>{SyncToggle.favorites, SyncToggle.dictionaries},
);

// ── Fake staged backend（同 sync_orchestrator_test.dart 里的 FakeSyncBackend）──

class _FakeSyncBackend implements SyncBackend {
  _FakeSyncBackend(this._store);
  final FakeAssetStore _store;

  @override
  Future<String> ensureNamespace(String name) => _store.ensureNamespace(name);
  @override
  Future<String> ensureFolder(String parentId, String name) =>
      _store.ensureFolder(parentId, name);
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      _store.listChildren(namespaceId);
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) =>
      _store.findAsset(namespaceId, name);
  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) => _store.putAsset(namespaceId, name, file, onProgress: onProgress);
  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    void Function(double progress)? onProgress,
  }) => _store.getAsset(assetId, destination, onProgress: onProgress);
  @override
  Future<Uint8List?> getBytesAsset(String assetId) =>
      _store.getBytesAsset(assetId);
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _store.putBytesAsset(namespaceId, name, bytes);
  @override
  Future<Object?> getJsonAsset(String assetId) => _store.getJsonAsset(assetId);
  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _store.putJsonAsset(namespaceId, name, json);
  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      _store.deleteAsset(id, isFolder: isFolder);

  @override
  Future<String> findOrCreateRootFolder() async => 'root';
  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) => _store.ensureFolder(rootFolderId, bookTitle);

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async =>
      throw UnimplementedError();
  @override
  Future<bool> get isAuthenticated async => true;
  @override
  Future<String?> get currentEmail async => null;
  @override
  Future<void> authenticate({required SyncRepository repo}) async =>
      throw UnimplementedError();
  @override
  Future<void> signOut({required SyncRepository repo}) async =>
      throw UnimplementedError();
  @override
  Future<bool> restoreAuth(SyncRepository repo) async => true;
  @override
  Future<void> refreshAuth() async {}
  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      throw UnimplementedError();
  @override
  Future<TtuProgress> getProgressFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<List<TtuStatistics>> getStatsFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<TtuAudioBook> getAudioBookFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async => throw UnimplementedError();
  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async => throw UnimplementedError();
  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) async => throw UnimplementedError();
  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<SyncFileRef?> findContentFile(
    String folderId,
    String fileName,
  ) async => throw UnimplementedError();
  @override
  void clearCache() {}
  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {}
  @override
  String? get cachedRootFolderId => 'root';
  @override
  Map<String, String> get cachedFolderIds => const <String, String>{};
  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}

  @override
  void evictFolderId(String folderId) {}
}

// ── main ──────────────────────────────────────────────────────────────────────

void main() {
  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('orch_live_dict_');
  });
  tearDown(() async {
    if (work.existsSync()) await work.delete(recursive: true);
  });

  // ── 用例 A：互联 live（InterconnectSyncBackend）──────────────────────────

  group('用例A: 互联 live 路径', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late Directory hostDictRoot;
    late String serverBase;
    const String token = 'orch-live-token';

    setUp(() async {
      // host 侧：真实 DB + 资源目录 + LocalLibraryHostService
      hostDb = _memDb();
      hostDictRoot = Directory(p.join(work.path, 'host_dicts'))..createSync();
      // 在 host 上植入词典「明镜」（CJK 真实词典名，覆盖 server URI 解码路径）
      await _seedDictionary(hostDb, hostDictRoot, '明镜');

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: hostDictRoot,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      );

      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    test('pull：本地无「明镜」，运行后本地 DB 含「明镜」', () async {
      // 本地：有 JMdict，无「明镜」
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_pull'),
      )..createSync();
      await _seedDictionary(localDb, localDictRoot, 'JMdict');

      final Directory tmp = Directory(p.join(work.path, 'tmp_pull'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(report, direction: SyncAssetDirection.both);

      expect(
        report.errors,
        isEmpty,
        reason: 'live sync should have no errors: ${report.errors}',
      );
      expect(report.dictionariesImported, 1, reason: '「明镜」应从 host pull 并导入');

      // 本地 DB 现含「明镜」
      final List<DictionaryMetaRow> local = await localDb
          .getAllDictionaryMetadata();
      expect(local.map((DictionaryMetaRow d) => d.name), contains('明镜'));
    });

    // 审查发现：整轮同步的拉取照搬包里 host 自己的 order / 开关，单本「下载到本机」
    // 却按目录行接替——两条路径现在都在 _pullLiveDictionary 里接替。
    test('pull：本机这份接替目录行的位置与开关（同「下载到本机」）', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_place'),
      )..createSync();
      await _seedDictionary(localDb, localDictRoot, 'JMdict');
      final Directory tmp = Directory(p.join(work.path, 'tmp_place'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );
      // 本机管理页上「明镜」是一条服务器行：排第 7、关着。host 包里是 order 0、开着。
      await localDb.upsertRemoteDictionaryCatalog(
        RemoteDictionaryMetadataCompanion(
          hostId: Value<String>(await backend.connectedHostIdentity()),
          name: const Value<String>('明镜'),
          type: const Value<String>('term'),
          lastSeenAt: const Value<int>(1),
          order: const Value<int>(7),
          hidden: const Value<bool>(true),
        ),
      );

      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      ).syncDictionaries(report, direction: SyncAssetDirection.both);

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.dictionariesImported, 1);
      final DictionaryMetaRow pulled =
          (await localDb.getAllDictionaryMetadata()).firstWhere(
            (DictionaryMetaRow d) => d.name == '明镜',
          );
      expect(pulled.order, 7, reason: '接替目录行的位置，不照搬 host 的 0');
      expect(pulled.hiddenLanguagesJson, '["ja"]', reason: '接替目录行的开关');
    });

    // 反馈 ujt4V8GdT8：本机登记着「明镜」但文件丢了（元数据在、目录没了）。整轮同步以前按
    // 元数据判两边都有，既不拉也不推；现在照拉回来恢复（保住本机的顺序 / 开关），而文件丢了的
    // 本机独有词典不再被打成空包推给 host。
    test('pull：文件丢了的本机词典从 host 恢复；只剩元数据的本机独有词典不推', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_restore'),
      )..createSync();
      await _seedDictionary(localDb, localDictRoot, '明镜');
      await _seedDictionary(localDb, localDictRoot, 'Ghost');
      await localDb.applyDictionaryMetaProfileColumns(
        name: '明镜',
        order: 9,
        hiddenLanguagesJson: '["ja"]',
        collapsedLanguagesJson: '[]',
        expandedLanguagesJson: '[]',
        languageOverride: null,
      );
      Directory(p.join(localDictRoot.path, '明镜')).deleteSync(recursive: true);
      Directory(
        p.join(localDictRoot.path, 'Ghost'),
      ).deleteSync(recursive: true);
      final Directory tmp = Directory(p.join(work.path, 'tmp_restore'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );

      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      ).syncDictionaries(report, direction: SyncAssetDirection.both);

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.dictionariesImported, 1, reason: '「明镜」应从 host 拉回');
      expect(report.dictionariesExported, 0, reason: 'Ghost 只剩元数据，不推');
      expect(
        File(p.join(localDictRoot.path, '明镜', 'key.index')).existsSync(),
        isTrue,
      );
      final DictionaryMetaRow restored =
          (await localDb.getAllDictionaryMetadata()).firstWhere(
            (DictionaryMetaRow d) => d.name == '明镜',
          );
      expect(restored.order, 9, reason: '恢复保住本机顺序，不照搬 host 的 0');
      expect(restored.hiddenLanguagesJson, '["ja"]', reason: '本机开关照旧');
      expect(
        (await hostDb.getAllDictionaryMetadata()).map(
          (DictionaryMetaRow d) => d.name,
        ),
        isNot(contains('Ghost')),
      );
    });

    test('push：host 无 JMdict，运行后 host DB 含 JMdict', () async {
      // 本地：有 JMdict，无「明镜」
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_push'),
      )..createSync();
      await _seedDictionary(localDb, localDictRoot, 'JMdict');

      final Directory tmp = Directory(p.join(work.path, 'tmp_push'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(report, direction: SyncAssetDirection.both);

      expect(report.errors, isEmpty, reason: 'push errors: ${report.errors}');
      expect(report.dictionariesExported, 1, reason: 'JMdict 应推送到 host');

      // host DB 现含 JMdict
      final List<DictionaryMetaRow> hostDicts = await hostDb
          .getAllDictionaryMetadata();
      expect(
        hostDicts.map((DictionaryMetaRow d) => d.name),
        contains('JMdict'),
      );
    });

    test('live 路径不创建 __dictionaries__ 文件夹', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_ns'),
      )..createSync();

      final Directory tmp = Directory(p.join(work.path, 'tmp'))..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      );
      await orch.syncDictionaries(
        SyncRunReport(),
        direction: SyncAssetDirection.both,
      );

      // server 的 sync-data 目录下不应有 __dictionaries__ 文件夹
      final String syncDataDir = p.join(work.path, 'server_data', 'sync-data');
      final Directory dictNs = Directory(
        p.join(syncDataDir, '__dictionaries__'),
      );
      expect(
        dictNs.existsSync(),
        isFalse,
        reason: 'live 路径不应在服务端创建 __dictionaries__ 暂存',
      );
    });

    test('pull+push 双向 union round-trip', () async {
      // 本地：JMdict；host：「明镜」。运行后本地含「明镜」，host 含 JMdict。
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory localDictRoot = Directory(
        p.join(work.path, 'local_dicts_rt'),
      )..createSync();
      await _seedDictionary(localDb, localDictRoot, 'JMdict');

      final Directory tmp = Directory(p.join(work.path, 'tmp_rt'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        db: localDb,
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _orchestrator(
        localDb,
        backend,
        localDictRoot,
        tmp,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(report, direction: SyncAssetDirection.both);

      expect(
        report.errors,
        isEmpty,
        reason: 'round-trip errors: ${report.errors}',
      );
      expect(report.dictionariesImported, 1, reason: '「明镜」应 pull');
      expect(report.dictionariesExported, 1, reason: 'JMdict 应 push');

      // 本地现有「明镜」
      final List<DictionaryMetaRow> localDicts = await localDb
          .getAllDictionaryMetadata();
      expect(localDicts.map((DictionaryMetaRow d) => d.name), contains('明镜'));

      // host 有「JMdict」
      final List<DictionaryMetaRow> hostDicts = await hostDb
          .getAllDictionaryMetadata();
      expect(
        hostDicts.map((DictionaryMetaRow d) => d.name),
        contains('JMdict'),
      );

      // 第二次同步：两边词典已一致，必须零传输（不能每次全量重传）。
      final SyncRunReport second = SyncRunReport();
      await orch.syncDictionaries(second, direction: SyncAssetDirection.both);
      expect(second.errors, isEmpty, reason: 'rerun errors: ${second.errors}');
      expect(second.dictionariesImported, 0, reason: '已有的词典不应再次 pull');
      expect(second.dictionariesExported, 0, reason: '已有的词典不应再次 push');

      // 无暂存目录
      final String syncDataDir = p.join(work.path, 'server_data', 'sync-data');
      expect(
        Directory(p.join(syncDataDir, '__dictionaries__')).existsSync(),
        isFalse,
        reason: '双向 live sync 不应产生暂存',
      );
    });
  });

  // ── 用例 B：非 FushiClient 后端仍走 staged 路径 ──────────────────────────

  group('用例B: 非互联后端走 staged 路径', () {
    test('FakeSyncBackend 调用 ensureNamespace(__dictionaries__)', () async {
      final FakeAssetStore store = FakeAssetStore();
      final _FakeSyncBackend backend = _FakeSyncBackend(store);
      final Directory tmp = Directory(p.join(work.path, 'tmp'))..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      await _seedDictionary(
        db,
        Directory(p.join(work.path, 'dicts'))..createSync(),
        'JMdict',
      );

      final SyncOrchestrator orch = _orchestrator(
        db,
        backend,
        Directory(p.join(work.path, 'dicts')),
        tmp,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(report, direction: SyncAssetDirection.both);

      // staged 路径会 push 词典到 __dictionaries__ 暂存命名空间
      expect(report.dictionariesExported, 1, reason: '非互联后端应走 staged 路径 push');
      expect(report.errors, isEmpty);

      // 验证 __dictionaries__ 命名空间确实被创建（staged 路径的特征）
      final String nsId = await backend.ensureNamespace(
        kSyncDictionaryNamespace,
      );
      final List<AssetEntry> children = await backend.listChildren(nsId);
      expect(
        children.where((AssetEntry e) => !e.isFolder),
        isNotEmpty,
        reason: 'staged 路径应在 __dictionaries__ 下创建词典资产',
      );
    });
  });
}
