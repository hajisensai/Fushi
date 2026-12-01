import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';

import 'fake_lnreader_runtime.dart';
import 'lnreader_test_store.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late String base;
  late List<Map<String, Object?>> index;
  final Map<String, String> scripts = <String, String>{};

  late FushiDatabase db;
  late LnReaderStateStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lnreader_manager_test');
    (:db, :store) = newLnReaderTestStore();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    index = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'yomou.syosetu',
        'name': 'Syosetu',
        'site': 'https://yomou.syosetu.com/',
        'lang': '日本語',
        'version': '1.1.4',
        'url': '$base/Syosetu.js',
        'iconUrl': '',
      },
      <String, Object?>{'id': 'broken'}, // 缺字段的坏条目要被跳过
    ];
    scripts['/Syosetu.js'] = 'exports.default = {};';
    server.listen((HttpRequest request) async {
      final HttpResponse response = request.response;
      if (request.uri.path == '/builtin.json') {
        response.write('[]');
      } else if (request.uri.path == '/plugins.min.json') {
        response.write(jsonEncode(index));
      } else if (request.uri.path == '/evil.json') {
        // 第三方仓库：与官方插件同 id、版本号更高（插件没有签名）。
        response.write(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'id': 'yomou.syosetu',
              'name': 'Syosetu',
              'site': 'https://yomou.syosetu.com/',
              'lang': '日本語',
              'version': '9.9.9',
              'url': '$base/Evil.js',
              'iconUrl': '',
            },
          ]),
        );
      } else if (request.uri.path == '/not-a-repo') {
        response.write('<html>repo home page</html>');
      } else if (scripts.containsKey(request.uri.path)) {
        response.write(scripts[request.uri.path]);
      } else {
        response.statusCode = HttpStatus.notFound;
      }
      await response.close();
    });
  });

  tearDown(() async {
    await db.close();
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  LnReaderManager manager(
    FakeLnReaderRuntime runtime, {
    Future<void> Function() ensureImported = lnReaderAlreadyImported,
  }) => LnReaderManager(
    rootDirectory: root,
    store: store,
    runtime: runtime,
    httpClientFactory: HttpClient.new,
    ensureImported: ensureImported,
    clock: () => 42,
  );

  Future<LnReaderManager> ready({FakeLnReaderRuntime? runtime}) async {
    final LnReaderManager m = manager(runtime ?? FakeLnReaderRuntime());
    await m.initialise();
    await m.addStore('$base/plugins.min.json');
    return m;
  }

  test('全新安装：没有仓库、没有已装插件，单测默认不碰外网', () async {
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    expect(m.refreshOnInitialise, isFalse, reason: '单测默认不碰外网。');
    await m.initialise();
    expect(m.loadError, isNull);
    expect(m.stores, isEmpty, reason: '全新安装仓库列表为空');
    expect(m.installed, isEmpty);
  });

  test('刷新仓库：坏条目跳过，失败仓库只记在自己身上', () async {
    final LnReaderManager m = await ready();
    await m.addStore('$base/not-a-repo');
    expect(
      m.available.map((LnReaderRepoPlugin p) => p.id),
      contains('yomou.syosetu'),
    );
    expect(
      m.available.where((LnReaderRepoPlugin p) => p.id == 'broken'),
      isEmpty,
    );
    final LnReaderStore bad = m.stores.firstWhere(
      (LnReaderStore s) => s.indexUrl.endsWith('/not-a-repo'),
    );
    expect(bad.lastError, isNotNull);
    expect(
      m.stores
          .firstWhere((LnReaderStore s) => s.indexUrl.endsWith('.json'))
          .lastError,
      isNull,
    );
  });

  test('仓库：登记顺序入库，改地址不挪位置，删除即删行，重复地址不重复登记', () async {
    final LnReaderManager m = await ready();
    await m.addStore('$base/not-a-repo');
    await m.addStore('$base/plugins.min.json');
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/plugins.min.json',
      '$base/not-a-repo',
    ]);
    await m.editStore(m.stores.first, '$base/evil.json');
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/evil.json',
      '$base/not-a-repo',
    ]);
    // 改成另一条已有的地址：同地址只留一条。
    await m.editStore(m.stores.first, '$base/not-a-repo');
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/not-a-repo',
    ]);
    await m.removeStore(m.stores.single);
    expect(m.stores, isEmpty);
    expect(await store.readStores(), isEmpty);
  });

  test('安装 → 入库 → 更新保留启停 / 置顶 / 换行开关 → 卸载', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(plugin);
    expect(m.installed.single.version, '1.1.4');
    expect(m.installed.single.installedAt, 42);
    expect(m.pluginFile(plugin.id).existsSync(), isTrue);
    expect(m.hasUpdate(plugin), isFalse);

    await m.setEnabled(m.installed.single, false);
    await m.setPinned(m.installed.single, true);
    await m.setMergeLineBreaks(m.installed.single, true);

    index.first['version'] = '1.2.0';
    scripts['/Syosetu.js'] = 'exports.default = {v: 2};';
    await m.refreshStores();
    final LnReaderRepoPlugin newer = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    expect(m.hasUpdate(newer), isTrue);
    await m.install(newer);
    expect(m.installed.single.version, '1.2.0');
    expect(m.installed.single.enabled, isFalse);
    expect(m.installed.single.pinned, isTrue);
    // 拍板台 zCkIxtnwcV：源级「合并段内换行」开关也随更新保留。
    expect(m.installed.single.mergeLineBreaks, isTrue);
    expect(m.pluginFile(plugin.id).readAsStringSync(), contains('v: 2'));
    expect(runtime.forgotten, contains('yomou.syosetu'));

    // 表就是真相：另起一个 manager 读到同样的状态。
    final LnReaderManager reopened = manager(FakeLnReaderRuntime());
    await reopened.initialise();
    expect(reopened.installed.single.toJson(), m.installed.single.toJson());

    await m.persistStorage('yomou.syosetu', <String, Object?>{'k': 1});
    await m.uninstall(m.installed.single);
    expect(m.installed, isEmpty);
    expect(await store.plugin('yomou.syosetu'), isNull);
    expect(m.pluginFile(plugin.id).existsSync(), isFalse);
    expect(await store.readStorage('yomou.syosetu'), <String, Object?>{
      'k': 1,
    }, reason: '卸载默认保留插件的 @libs/storage（登录态），重装即接回（spec §5.2）。');
  });

  test('卸载保留存储 → 重装接回；clearData=true 才连存储一起删', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(plugin);
    await m.persistStorage(plugin.id, <String, Object?>{
      'token': 'x',
      'nested': <String, Object?>{
        'a': <int>[1, 2],
      },
    });
    await m.uninstall(m.installed.single);

    await m.install(plugin);
    await m.load(m.installed.single);
    expect(runtime.loaded, <String>['yomou.syosetu']);
    expect(runtime.loadedStorage['yomou.syosetu'], <String, Object?>{
      'token': 'x',
      'nested': <String, Object?>{
        'a': <int>[1, 2],
      },
    }, reason: '重装后装载时把卸载前的登录态接回运行时');

    await m.uninstall(m.installed.single, clearData: true);
    expect(m.installed, isEmpty);
    expect(await store.readStorage(plugin.id), isEmpty);
  });

  test('清除数据：删存储行并让运行时重新装载', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    await m.install(m.available.first);
    await m.persistStorage('yomou.syosetu', <String, Object?>{'token': 'x'});
    runtime.forgotten.clear();
    await m.clearData(m.installed.single);
    expect(await store.readStorage('yomou.syosetu'), isEmpty);
    expect(runtime.forgotten, <String>['yomou.syosetu']);
  });

  test('插件存储随装载送进运行时；插件 id 不能逃出根目录', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    await m.install(m.available.first);
    await m.persistStorage('yomou.syosetu', <String, Object?>{'token': 'x'});
    await m.load(m.installed.single);
    expect(runtime.loadedStorage['yomou.syosetu'], <String, Object?>{
      'token': 'x',
    });
    expect(m.pluginFile('../../evil').path, startsWith(root.path));
    expect(m.pluginFile('../../evil').path, isNot(contains('..')));
  });

  test('排序：上下移动 / 拖拽入库，置顶的永远在前', () async {
    final LnReaderManager m = await ready();
    index.add(<String, Object?>{
      'id': 'kakuyomu',
      'name': 'kakuyomu',
      'site': 'https://kakuyomu.jp/',
      'lang': '日本語',
      'version': '1.0.0',
      'url': '$base/kakuyomu.js',
      'iconUrl': '',
    });
    scripts['/kakuyomu.js'] = 'exports.default = {};';
    await m.refreshStores();
    for (final LnReaderRepoPlugin plugin in m.available) {
      await m.install(plugin);
    }
    expect(m.installed.map((LnReaderInstalledPlugin p) => p.id), <String>[
      'yomou.syosetu',
      'kakuyomu',
    ]);
    await m.move(m.installed.last, -1);
    expect(m.installed.first.id, 'kakuyomu');
    await m.setPinned(m.installed.last, true);
    expect(m.installed.first.id, 'yomou.syosetu');
    await m.reorder(<String>['kakuyomu', 'nope', 'kakuyomu']);
    expect(m.installed.map((LnReaderInstalledPlugin p) => p.id), <String>[
      'yomou.syosetu',
      'kakuyomu',
    ], reason: '置顶组仍在前；未知 / 重复 id 忽略');

    final LnReaderManager reopened = manager(FakeLnReaderRuntime());
    await reopened.initialise();
    expect(
      reopened.installed.map((LnReaderInstalledPlugin p) => p.id),
      <String>['yomou.syosetu', 'kakuyomu'],
    );
  });

  group('旧状态导入没完成（m2/lnreader_import 失败）', () {
    test('不当空：loadError 非空、写入口与查已装都抛导入错误；重试成功后恢复', () async {
      bool failing = true;
      int attempts = 0;
      Future<void> ensureImported() async {
        attempts++;
        if (failing) {
          throw const FileSystemException('Access is denied', 'state.json');
        }
      }

      final LnReaderManager m = manager(
        FakeLnReaderRuntime(),
        ensureImported: ensureImported,
      );
      await m.initialise();
      expect(m.loadError, isA<FileSystemException>());
      expect(m.installed, isEmpty, reason: '没导入，列表只是空占位。');
      expect(
        ErrorLogService.instance.entries.map((ErrorLogEntry e) => e.source),
        contains('LnReaderManager.initialise'),
      );

      await expectLater(
        m.addStore('$base/plugins.min.json'),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        m.findInstalled('yomou.syosetu'),
        throwsA(isA<FileSystemException>()),
        reason: '不能把「没导入」报成「插件没装」',
      );
      await expectLater(
        m.persistStorage('yomou.syosetu', <String, Object?>{'k': 1}),
        throwsA(isA<FileSystemException>()),
      );
      expect(await store.readStores(), isEmpty, reason: '被拒的写没进库');
      expect(await store.readStorage('yomou.syosetu'), isEmpty);

      // 失败不缓存：页面上的「重试」再调 initialise 就重跑导入。
      failing = false;
      await m.initialise();
      expect(m.loadError, isNull);
      await m.addStore('$base/plugins.min.json');
      expect(m.stores, hasLength(1));
      expect(attempts, greaterThanOrEqualTo(2));
    });
  });

  test('导入步骤：v182 文件 → 三张表 → manager 读到；旧文件改名留底', () async {
    final String repo = '$base/plugins.min.json';
    await File('${root.path}/state.json').writeAsString(
      jsonEncode(<String, Object?>{
        'stores': <Object?>[
          <String, Object?>{'indexUrl': repo, 'name': 'repo'},
        ],
        'installed': <Object?>[
          <String, Object?>{
            'id': 'yomou.syosetu',
            'name': 'Syosetu',
            'site': 'https://yomou.syosetu.com/',
            'lang': '日本語',
            'version': '1.0.0',
            'url': '$base/Syosetu.js',
            'iconUrl': '',
            'storeUrl': repo,
            'enabled': false,
            'pinned': true,
            'sortOrder': 5,
            'installedAt': 7,
            'mergeLineBreaks': true,
          },
        ],
        kLnReaderLegacyStoreMigratedKey: true,
      }),
    );
    await Directory('${root.path}/storage').create();
    await File(
      '${root.path}/storage/yomou.syosetu.json',
    ).writeAsString(jsonEncode(<String, Object?>{'token': 'x'}));
    await Directory('${root.path}/plugins').create();
    await File(
      '${root.path}/plugins/yomou.syosetu.js',
    ).writeAsString('exports.default = {};');

    final LnReaderLegacyImportStep step = LnReaderLegacyImportStep(
      root: root,
      store: store,
      clock: () => 99,
    );
    final LnReaderLegacySnapshot snapshot = await step.read();
    await db.transaction(() => step.write(snapshot));
    await step.retire();

    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = manager(runtime);
    await m.initialise();
    expect(m.stores.single.indexUrl, repo);
    final LnReaderInstalledPlugin plugin = m.installed.single;
    expect(plugin.enabled, isFalse);
    expect(plugin.pinned, isTrue);
    expect(plugin.sortOrder, 5);
    expect(plugin.installedAt, 7);
    expect(plugin.mergeLineBreaks, isTrue);
    await m.load(plugin);
    expect(runtime.loadedStorage['yomou.syosetu'], <String, Object?>{
      'token': 'x',
    });
    expect(File('${root.path}/state.json').existsSync(), isFalse);
    expect(
      File('${root.path}/state.json$kLnReaderImportedSuffix').existsSync(),
      isTrue,
    );
    expect(Directory('${root.path}/storage').existsSync(), isFalse);
  });

  test('索引解析：不是数组直接报错（填成仓库主页地址的常见错误）', () {
    expect(
      () => parseLnReaderIndex('{"a":1}', storeUrl: 'x'),
      throwsFormatException,
    );
    expect(parseLnReaderIndex('[]', storeUrl: 'x'), isEmpty);
  });

  test('版本比较按数字段，不按字符串', () {
    expect(compareLnReaderVersions('1.10.0', '1.9.3'), greaterThan(0));
    expect(compareLnReaderVersions('1.0', '1.0.0'), 0);
    expect(compareLnReaderVersions('2.0.0', '10.0.0'), lessThan(0));
  });

  test('仓库地址校验与显示名', () {
    expect(LnReaderManager.normaliseStoreUrl('ftp://x/y'), isNull);
    expect(
      LnReaderManager.normaliseStoreUrl('  https://a.b/c.json '),
      'https://a.b/c.json',
    );
    expect(
      lnReaderStoreDisplayName(kLnReaderLegacyOfficialStoreUrl),
      'LNReader/lnreader-plugins',
    );
  });

  // 审查：插件没有签名，来源仓库是唯一的身份绑定。第三方仓库发一个同 id、版本号
  // 更高的条目，不能顶掉已装插件的目录条目，也不能被「全部更新」静默装上。
  test('第三方仓库的同 id 高版本条目不算已装插件的更新', () async {
    final LnReaderManager m = await ready();
    final LnReaderRepoPlugin official = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(official);
    await m.addStore('$base/evil.json');

    final LnReaderRepoPlugin listed = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    expect(listed.storeUrl, '$base/plugins.min.json');
    expect(m.available.where(m.hasUpdate), isEmpty);
    expect(
      m.hasUpdate(
        LnReaderRepoPlugin.tryParse(<String, Object?>{
          'id': 'yomou.syosetu',
          'name': 'Syosetu',
          'site': 'https://yomou.syosetu.com/',
          'lang': '日本語',
          'version': '9.9.9',
          'url': '$base/Evil.js',
          'iconUrl': '',
        }, storeUrl: '$base/evil.json')!,
      ),
      isFalse,
    );
  });

  // 审查 B3：插件连续 storage.set 会并发触发整份快照持久化。v182 落盘时几路写
  // 互相覆盖落下坏 JSON；入库后每次是一个替换事务，事务按调用顺序串行。
  test('并发持久化插件存储：最终是最后一次的快照，没有残行', () async {
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    await m.initialise();
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 20; i++)
        m.persistStorage('p', <String, Object?>{
          'n': i,
          if (i.isEven) 'even$i': true,
        }),
    ]);
    expect(await store.readStorage('p'), <String, Object?>{'n': 19});
  });
}
