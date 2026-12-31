/// 词典更新跨设备（反馈 ZHr8nhs8vF）：云盘与互联两条通道上，新版换掉旧版、旧版退场，
/// 用户自己的词典与设置不动。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:path/path.dart' as p;

import '../support/app_host_test_assembly.dart';
import 'fake_asset_store.dart';
import 'sync_orchestrator_test.dart' show FakeSyncBackend;

const String _ns = '__dictionaries__';

/// 一台设备：自己的库与词典目录。
class _Device {
  _Device(this.root, this.db);

  static _Device create(Directory work, String name) {
    final Directory root = Directory(p.join(work.path, name))..createSync();
    Directory(p.join(root.path, 'tmp')).createSync();
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return _Device(root, db);
  }

  final Directory root;
  final FushiDatabase db;
  int reloads = 0;

  Directory get dictionaries =>
      Directory(p.join(root.path, 'dictionaries'))..createSync();
  Directory get tmp => Directory(p.join(root.path, 'tmp'));

  /// 装上 [name]；[replacing] 是被它换掉的那本（本机更新走的就是同一条安装 + 记录）。
  Future<void> install(
    String name, {
    required String revision,
    String author = 'publisher',
    String? replacing,
    int order = 0,
    String hidden = '[]',
    String? displayName,
  }) async {
    final Map<String, DictionaryMetaRow> before = await rows();
    final DictionaryEdition incoming = DictionaryEdition(
      name: name,
      revision: revision,
    );
    final List<DictionaryEdition> replaced = <DictionaryEdition>[
      if (before[replacing] case final DictionaryMetaRow row)
        await DictionaryEdition.readInstalled(row, dictionaries),
    ];
    final String? lineage = incoming.replacing(replaced).supersedesMetadata;
    await DictionaryInstall.run(
      root: dictionaries,
      name: name,
      previous: replacing,
      publish: (Directory destination) async {
        destination.createSync();
        File(p.join(destination.path, 'index.json')).writeAsStringSync(
          jsonEncodeIndex(name: name, revision: revision, author: author),
        );
        File(
          p.join(destination.path, 'blobs.bin'),
        ).writeAsStringSync('$name $revision $author');
        File(p.join(destination.path, 'key.index')).writeAsStringSync('k');
        File(
          p.join(destination.path, 'only-in-$revision.txt'),
        ).writeAsStringSync('x');
      },
      commit: (String stamp, void Function() committed) async {
        if (replacing != null && replacing != name) {
          await db.deleteDictionaryMeta(replacing);
        }
        await db.upsertDictionaryMeta(
          DictionaryMetadataCompanion.insert(
            name: name,
            formatKey: 'yomichan',
            order: order,
            metadataJson: Value<String>(
              jsonEncodeMetadata(<String, String>{
                'revision': revision,
                kDictSupersedesKey: ?lineage,
                DictionaryInstall.stampKey: stamp,
              }),
            ),
            hiddenLanguagesJson: Value<String>(hidden),
            displayName: Value<String?>(displayName),
          ),
        );
        committed();
      },
      flushCommits: db.flushCommitsToDisk,
    );
  }

  Future<Map<String, DictionaryMetaRow>> rows() async =>
      <String, DictionaryMetaRow>{
        for (final DictionaryMetaRow r in await db.getAllDictionaryMetadata())
          r.name: r,
      };

  /// 词典名 → 记录文件的内容（磁盘上真有的那些）。
  Map<String, String> get installed => <String, String>{
    for (final FileSystemEntity e in dictionaries.listSync())
      if (e is Directory)
        p.basename(e.path): File(
          p.join(e.path, 'blobs.bin'),
        ).readAsStringSync(),
  };

  Future<SyncRunReport> sync(
    SyncRemote backend, [
    SyncAssetDirection direction = SyncAssetDirection.both,
  ]) async {
    final SyncRunReport report = SyncRunReport();
    await SyncOrchestrator(
      db: db,
      backend: backend,
      dictionaryResourceRoot: dictionaries,
      audioDatabaseRoot: tmp,
      tempDir: tmp,
      enabled: const <SyncToggle>{SyncToggle.dictionaries},
      onDictionaryReplaced: () async => reloads++,
    ).syncDictionaries(report, direction: direction);
    return report;
  }
}

String jsonEncodeIndex({
  required String name,
  required String revision,
  required String author,
}) => jsonEncodeMetadata(<String, String>{
  'title': name,
  'revision': revision,
  'author': author,
});

String jsonEncodeMetadata(Map<String, String> map) => jsonEncode(map);

void main() {
  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('dict_edition_sync_');
  });
  tearDown(() async => work.delete(recursive: true));

  group('云盘', () {
    late FakeAssetStore store;
    late FakeSyncBackend cloud;

    setUp(() {
      store = FakeAssetStore();
      cloud = FakeSyncBackend(store);
    });

    Future<List<String>> cloudPackages() async => <String>[
      for (final AssetEntry e in await store.listChildren(_ns))
        if (e.name.endsWith('.fushidict')) e.name,
    ]..sort();

    Future<int> markerCount() async => <String>[
      for (final AssetEntry e in await store.listChildren(_ns))
        if (!e.name.endsWith('.fushidict')) e.name,
    ].length;

    test('改名更新：云端旧版退场，另一台换新并留住自己的设置', () async {
      final _Device one = _Device.create(work, 'one');
      final _Device two = _Device.create(work, 'two');
      await one.install('JMdict [1]', revision: '1');
      await one.sync(cloud);
      await two.sync(cloud);
      await two.db.upsertDictionaryMeta(
        (await two.rows())['JMdict [1]']!
            .toCompanion(false)
            .copyWith(
              order: const Value<int>(7),
              hiddenLanguagesJson: const Value<String>('["ja"]'),
              displayName: const Value<String?>('我的词典'),
            ),
      );

      await one.install('JMdict [2]', revision: '2', replacing: 'JMdict [1]');
      final SyncRunReport push = await one.sync(cloud);
      expect(push.errors, isEmpty);
      expect(await cloudPackages(), <String>['JMdict [2].fushidict']);
      expect(await markerCount(), 1);

      final SyncRunReport pull = await two.sync(cloud);
      expect(pull.errors, isEmpty);
      expect(pull.dictionariesImported, 1);
      expect(pull.dictionariesExported, 0, reason: '旧版不许推回去');
      expect(two.installed.keys, <String>['JMdict [2]']);
      expect(two.reloads, 1);
      final DictionaryMetaRow row = (await two.rows())['JMdict [2]']!;
      expect((await two.rows()).keys, <String>['JMdict [2]']);
      expect(row.order, 7);
      expect(row.hiddenLanguagesJson, '["ja"]');
      expect(row.displayName, '我的词典');

      final SyncRunReport again = await two.sync(cloud);
      expect(again.dictionariesImported + again.dictionariesExported, 0);
      expect(again.dictionariesUndecided, isEmpty);
    });

    test('名字不变的新版盖掉云端旧版，另一台整本换掉、不留旧文件', () async {
      final _Device one = _Device.create(work, 'one');
      final _Device two = _Device.create(work, 'two');
      await one.install('Kenkyusha', revision: 'alpha');
      await one.sync(cloud);
      await two.sync(cloud);

      await one.install('Kenkyusha', revision: 'beta', replacing: 'Kenkyusha');
      expect((await one.sync(cloud)).dictionariesExported, 1);
      expect(await markerCount(), 1);

      expect((await two.sync(cloud)).dictionariesImported, 1);
      expect(two.installed['Kenkyusha'], 'Kenkyusha beta publisher');
      expect(
        File(
          p.join(two.dictionaries.path, 'Kenkyusha', 'only-in-alpha.txt'),
        ).existsSync(),
        isFalse,
      );
    });

    test('中间跳过几版的离线设备直接换到最新', () async {
      final _Device one = _Device.create(work, 'one');
      final _Device two = _Device.create(work, 'two');
      await one.install('D [1]', revision: '1');
      await one.sync(cloud);
      await two.sync(cloud);
      await one.install('D [2]', revision: '2', replacing: 'D [1]');
      await one.sync(cloud);
      await one.install('D [3]', revision: '3', replacing: 'D [2]');
      await one.sync(cloud);
      expect(await cloudPackages(), <String>['D [3].fushidict']);
      await two.sync(cloud);
      expect(two.installed.keys, <String>['D [3]']);
    });

    test('名字与版本号撞上、但是用户自己导入的另一本：不删', () async {
      final _Device one = _Device.create(work, 'one');
      final _Device two = _Device.create(work, 'two');
      await one.install('D [1]', revision: '1');
      await one.install('D [2]', revision: '2', replacing: 'D [1]');
      await one.sync(cloud);
      await two.install('D [1]', revision: '1', author: 'me');

      final SyncRunReport pull = await two.sync(
        cloud,
        SyncAssetDirection.download,
      );
      expect(pull.errors, isEmpty);
      expect(two.installed.keys.toSet(), <String>{'D [1]', 'D [2]'});
      expect(two.installed['D [1]'], 'D [1] 1 me');
    });

    test('版本号相同内容不同：两边都不动，报给用户', () async {
      final _Device one = _Device.create(work, 'one');
      final _Device two = _Device.create(work, 'two');
      await one.install('D', revision: '1');
      await one.sync(cloud);
      await two.install('D', revision: '1', author: 'me');
      final SyncRunReport report = await two.sync(cloud);
      expect(report.dictionariesUndecided, <String>['D']);
      expect(report.dictionariesImported + report.dictionariesExported, 0);
      expect(two.installed['D'], 'D 1 me');
    });

    test('老版本传的包没有旁注：更新过的那本读包认出旧版并换掉', () async {
      final _Device one = _Device.create(work, 'one');
      await one.install('D', revision: '1');
      await one.sync(cloud);
      for (final AssetEntry e in await store.listChildren(_ns)) {
        if (!e.name.endsWith('.fushidict')) await store.deleteAsset(e.id);
      }
      await one.install('D', revision: '2', replacing: 'D');
      final SyncRunReport report = await one.sync(cloud);
      expect(report.errors, isEmpty);
      expect(report.dictionariesExported, 1);
      final _Device two = _Device.create(work, 'two');
      await two.sync(cloud);
      expect(two.installed['D'], 'D 2 publisher');
    });

    test('只下载时不删云端的旧版', () async {
      final _Device one = _Device.create(work, 'one');
      await one.install('D [1]', revision: '1');
      await one.sync(cloud);
      await one.install('D [2]', revision: '2', replacing: 'D [1]');
      await one.sync(cloud, SyncAssetDirection.download);
      expect(await cloudPackages(), <String>['D [1].fushidict']);
      expect(one.installed.keys, <String>['D [2]'], reason: '旧版不许拉回来');
    });
  });

  group('互联', () {
    late _Device host;
    late FushiSyncServer server;
    late int hostReloads;

    setUp(() async {
      host = _Device.create(work, 'host');
      hostReloads = 0;
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: 'edition-token',
        allowLan: false,
        libraryService: partialLibraryHost(
          database: () => host.db,
          dictionaryResourceRoot: host.dictionaries,
          refreshDictionaryCache: () async => hostReloads++,
          runExclusive: (Future<void> Function() body) => body(),
        ),
      );
      await server.start();
    });
    tearDown(() => server.stop());

    Future<SyncRemote> connect(_Device device) async {
      final SyncRepository repo = SyncRepository(device.db);
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'http://127.0.0.1:${server.port}', enabled: true),
      ]);
      await repo.applyManualFushiClientToken('edition-token');
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => true,
      );
      await backend.restoreAuth(repo);
      await backend.authenticate(repo: repo);
      return backend;
    }

    test('推新版：host 换掉旧版并留住自己的设置；再推一次什么都不做', () async {
      final _Device client = _Device.create(work, 'client');
      final SyncRemote backend = await connect(client);
      await client.install('D [1]', revision: '1');
      await client.install('S', revision: '1');
      await client.sync(backend);
      await host.db.upsertDictionaryMeta(
        (await host.rows())['D [1]']!
            .toCompanion(false)
            .copyWith(order: const Value<int>(9)),
      );

      await client.install('D [2]', revision: '2', replacing: 'D [1]');
      await client.install('S', revision: '2', replacing: 'S');
      final SyncRunReport push = await client.sync(backend);
      expect(push.errors, isEmpty);
      expect(push.dictionariesExported, 2);
      expect(push.dictionariesImported, 0);
      expect(host.installed, <String, String>{
        'D [2]': 'D [2] 2 publisher',
        'S': 'S 2 publisher',
      });
      expect((await host.rows())['D [2]']!.order, 9);
      expect(hostReloads, greaterThan(0));

      final SyncRunReport again = await client.sync(backend);
      expect(again.dictionariesImported + again.dictionariesExported, 0);
    });

    test('host 更新了：client 换新、旧版不留', () async {
      final _Device client = _Device.create(work, 'client');
      final SyncRemote backend = await connect(client);
      await host.install('D [1]', revision: '1');
      await client.sync(backend);
      await host.install('D [2]', revision: '2', replacing: 'D [1]');
      final SyncRunReport pull = await client.sync(backend);
      expect(pull.errors, isEmpty);
      expect(client.installed.keys, <String>['D [2]']);
      expect(client.reloads, 1);
    });
  });

  test('空包不能换掉一本好的；失败时旧本原样在', () async {
    final _Device one = _Device.create(work, 'one');
    final _Device two = _Device.create(work, 'two');
    await one.install('D', revision: '2');
    await Directory(p.join(one.dictionaries.path, 'D')).delete(recursive: true);
    final File empty = await SyncAssetPackageService(db: one.db)
        .exportDictionaryPackage(
          dictionaryName: 'D',
          dictionaryResourceRoot: one.dictionaries,
          outputFile: File(p.join(work.path, 'empty.fushidict')),
        );
    await two.install('D', revision: '1');
    await expectLater(
      SyncAssetPackageService(db: two.db).importDictionaryPackage(
        packageFile: empty,
        dictionaryResourceRoot: two.dictionaries,
      ),
      throwsFormatException,
    );
    expect(two.installed, <String, String>{'D': 'D 1 publisher'});
    expect(
      DictionaryEdition.fromMetadata(
        'D',
        (await two.rows())['D']!.metadataJson,
      ).revision,
      '1',
    );
  });
}
