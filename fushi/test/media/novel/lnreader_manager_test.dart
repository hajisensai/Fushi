import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi_engine/utils/net/extension_store_url.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

import 'fake_lnreader_runtime.dart';

/// 存在、但读不出来的文件（占用 / 权限 / 磁盘错误）。锁文件、改权限在各平台
/// 表现不一，所以经 [IOOverrides] 换掉这一个路径的 [File]。
class _UnreadableFile implements File {
  _UnreadableFile(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<Uint8List> readAsBytes() async =>
      throw FileSystemException('Access is denied', path);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async =>
      throw FileSystemException('Access is denied', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'unreadable file: ${invocation.memberName} must not be called',
  );
}

/// 写不进去的文件（磁盘满 / 占用）：只有写入失败，其余照常。
class _UnwritableFile implements File {
  _UnwritableFile(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async => throw FileSystemException('No space left on device', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'unwritable file: ${invocation.memberName} must not be called',
  );
}

/// 删不掉的文件（被杀软 / 索引器占着）：只有删除失败，其余照常。
class _UndeletableFile implements File {
  _UndeletableFile(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException('The process cannot access the file', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'undeletable file: ${invocation.memberName} must not be called',
  );
}

/// 在 [body] 里，名字以 [suffix] 结尾的文件在 [unreadable] 返回 true 时读不出来。
Future<T> _withUnreadable<T>(
  String suffix,
  bool Function() unreadable,
  Future<T> Function() body,
) => IOOverrides.runZoned<Future<T>>(
  body,
  createFile: (String path) {
    final File real = Zone.root.run<File>(() => File(path));
    return path.endsWith(suffix) && unreadable() ? _UnreadableFile(real) : real;
  },
);

const String _installedState =
    '{"stores":[{"indexUrl":"https://repo.example/plugins.min.json",'
    '"name":"repo"}],"installed":[{"id":"yomou.syosetu","name":"Syosetu",'
    '"site":"https://yomou.syosetu.com/","lang":"日本語","version":"1.0.0",'
    '"url":"","iconUrl":"","storeUrl":"https://repo.example/plugins.min.json",'
    '"enabled":true,"pinned":false,"sortOrder":0,"installedAt":0}],'
    '"legacyBuiltinStoreMigrated":true}';

void main() {
  late Directory root;
  late HttpServer server;
  late String base;
  late List<Map<String, Object?>> index;
  final Map<String, String> scripts = <String, String>{};

  /// 非 null 时，请求 [gatedPath] 的响应等它完成再发（制造「进行中」窗口）。
  Completer<void>? gate;
  String? gatedPath;
  late List<String> requested;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lnreader_manager_test');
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
    gate = null;
    gatedPath = null;
    requested = <String>[];
    server.listen((HttpRequest request) async {
      final HttpResponse response = request.response;
      requested.add(request.uri.path);
      if (request.uri.path == gatedPath) await gate?.future;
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
      } else if (request.uri.path == '/second.json') {
        response.write(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'id': 'second.plugin',
              'name': 'Second',
              'site': 'https://second.example/',
              'lang': 'English',
              'version': '1.0.0',
              'url': '$base/Second.js',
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
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  LnReaderManager manager(FakeLnReaderRuntime runtime) => LnReaderManager(
    rootDirectory: root,
    runtime: runtime,
    httpClientFactory: HttpClient.new,
    legacyBuiltinStoreUrl: '$base/builtin.json',
    clock: () => 42,
  );

  Future<LnReaderManager> ready({FakeLnReaderRuntime? runtime}) async {
    final LnReaderManager m = manager(runtime ?? FakeLnReaderRuntime());
    await m.initialise();
    await m.addStore('$base/plugins.min.json', allowInsecure: true);
    return m;
  }

  test('生产不内置任何仓库；旧内置地址只留作迁移判据', () async {
    final LnReaderManager m = LnReaderManager(
      rootDirectory: root,
      runtime: FakeLnReaderRuntime(),
      httpClientFactory: HttpClient.new,
    );
    expect(m.legacyBuiltinStoreUrl, kLnReaderLegacyOfficialStoreUrl);
    expect(m.refreshOnInitialise, isFalse, reason: '单测默认不碰外网。');
    await m.initialise();
    expect(m.stores, isEmpty, reason: '全新安装仓库列表为空');
    expect(
      File('${root.path}/state.json').existsSync(),
      isFalse,
      reason: '全新安装不为迁移标记单独写盘',
    );
  });

  String installedJson(String id, String storeUrl) =>
      jsonEncode(<String, Object?>{
        'id': id,
        'name': id,
        'site': 'https://$id.example/',
        'lang': '日本語',
        'version': '1.0.0',
        'url': '$storeUrl/$id.js',
        'iconUrl': '',
        'storeUrl': storeUrl,
        'enabled': true,
        'pinned': false,
        'sortOrder': 0,
        'installedAt': 0,
      });

  test('迁移：装过旧内置仓库插件的存量用户得到一条普通、可删的仓库记录，删后不回来', () async {
    final String legacy = '$base/builtin.json';
    // 旧版本的 state.json：内置仓库不落盘，只有已装插件记着来源。
    await File('${root.path}/state.json').writeAsString(
      '{"stores":[{"indexUrl":"$base/plugins.min.json","name":"x"}],'
      '"installed":[${installedJson('syosetu', legacy)}]}',
    );
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    await m.initialise();
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      legacy,
      '$base/plugins.min.json',
    ]);
    final Map<String, Object?> state =
        jsonDecode(await File('${root.path}/state.json').readAsString())
            as Map<String, Object?>;
    expect(state[kLnReaderLegacyStoreMigratedKey], isTrue);
    expect(
      (state['stores'] as List<Object?>).map(
        (Object? e) => (e as Map<String, Object?>)['indexUrl'],
      ),
      contains(legacy),
      reason: '迁移后它是落盘的普通仓库，不再是运行时合成项',
    );

    // 可以像普通仓库一样改地址 / 删除。
    await m.removeStore(m.stores.first.indexUrl);
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/plugins.min.json',
    ]);

    // 插件仍装着，但迁移只做一次：重启不会把删掉的仓库塞回来。
    final LnReaderManager reopened = manager(FakeLnReaderRuntime());
    await reopened.initialise();
    expect(reopened.installed.single.storeUrl, legacy);
    expect(reopened.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/plugins.min.json',
    ]);
  });

  test('迁移：迁移后的旧内置仓库照常刷新，已装插件能检查更新', () async {
    final String legacy = '$base/plugins.min.json';
    await File('${root.path}/state.json').writeAsString(
      '{"stores":[],"installed":[${installedJson('yomou.syosetu', legacy)}]}',
    );
    // 用 plugins.min.json 充当旧内置地址，目录里有同 id 的 1.1.4。
    final LnReaderManager migrating = LnReaderManager(
      rootDirectory: root,
      runtime: FakeLnReaderRuntime(),
      httpClientFactory: HttpClient.new,
      legacyBuiltinStoreUrl: legacy,
    );
    await migrating.initialise();
    await migrating.refreshStores();
    final LnReaderRepoPlugin entry = migrating.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    expect(migrating.hasUpdate(entry), isTrue);
  });

  test('迁移：从没用过旧内置仓库的用户不会凭空多出它', () async {
    await File('${root.path}/state.json').writeAsString(
      '{"stores":[{"indexUrl":"$base/plugins.min.json","name":"x"}],'
      '"installed":[${installedJson('kakuyomu', '$base/plugins.min.json')}]}',
    );
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    await m.initialise();
    expect(m.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      '$base/plugins.min.json',
    ]);
    final Map<String, Object?> state =
        jsonDecode(await File('${root.path}/state.json').readAsString())
            as Map<String, Object?>;
    expect(state[kLnReaderLegacyStoreMigratedKey], isTrue);
  });

  test('迁移判据（纯函数）', () {
    const String legacy = 'https://legacy.example/plugins.min.json';
    const LnReaderStore other = LnReaderStore(
      indexUrl: 'https://other.example/i.json',
      name: 'other',
    );
    final LnReaderInstalledPlugin fromLegacy =
        LnReaderInstalledPlugin.tryFromJson(
          jsonDecode(installedJson('a', legacy)),
        )!;
    final LnReaderInstalledPlugin fromOther =
        LnReaderInstalledPlugin.tryFromJson(
          jsonDecode(installedJson('b', other.indexUrl)),
        )!;
    List<String> urls(List<LnReaderStore> stores) =>
        stores.map((LnReaderStore s) => s.indexUrl).toList();

    expect(
      urls(
        migrateLegacyBuiltinLnReaderStore(
          stores: const <LnReaderStore>[other],
          installed: <LnReaderInstalledPlugin>[fromOther, fromLegacy],
          legacyUrl: legacy,
          migrated: false,
        ),
      ),
      <String>[legacy, other.indexUrl],
    );
    expect(
      urls(
        migrateLegacyBuiltinLnReaderStore(
          stores: const <LnReaderStore>[other],
          installed: <LnReaderInstalledPlugin>[fromOther],
          legacyUrl: legacy,
          migrated: false,
        ),
      ),
      <String>[other.indexUrl],
    );
    expect(
      urls(
        migrateLegacyBuiltinLnReaderStore(
          stores: const <LnReaderStore>[other],
          installed: <LnReaderInstalledPlugin>[fromLegacy],
          legacyUrl: legacy,
          migrated: true,
        ),
      ),
      <String>[other.indexUrl],
      reason: '已迁移过：用户删掉后不再补回',
    );
    expect(
      urls(
        migrateLegacyBuiltinLnReaderStore(
          stores: const <LnReaderStore>[
            other,
            LnReaderStore(indexUrl: legacy, name: 'LNReader'),
          ],
          installed: <LnReaderInstalledPlugin>[fromLegacy],
          legacyUrl: legacy,
          migrated: false,
        ),
      ),
      <String>[other.indexUrl, legacy],
      reason: '用户已自己加过同地址：不重复、不改顺序',
    );
  });

  test('刷新仓库：坏条目跳过，失败仓库只记在自己身上', () async {
    final LnReaderManager m = await ready();
    await m.addStore('$base/not-a-repo', allowInsecure: true);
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
  });

  test('安装 → 落盘 → 更新保留启停 / 置顶 → 卸载清干净', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(plugin);
    expect(m.installed.single.version, '1.1.4');
    expect(m.pluginFile(plugin.id).existsSync(), isTrue);
    expect(m.hasUpdate(plugin), isFalse);

    await m.setExtensionEnabled(m.installed.single, false);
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

    await m.persistStorage('yomou.syosetu', <String, Object?>{'k': 1});
    await m.uninstallExtension(m.installed.single);
    expect(m.installed, isEmpty);
    expect(m.pluginFile(plugin.id).existsSync(), isFalse);
    expect(
      File('${root.path}/storage/yomou.syosetu.json').existsSync(),
      isTrue,
      reason: '卸载默认保留插件的 @libs/storage（登录态），重装即接回（spec §5.2）。',
    );
  });

  test('卸载保留存储 → 重装接回；clearData=true 才连存储一起删', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(plugin);
    await m.persistStorage(plugin.id, <String, Object?>{'token': 'x'});
    await m.uninstallExtension(m.installed.single);
    final File storage = File('${root.path}/storage/yomou.syosetu.json');
    expect(storage.existsSync(), isTrue);

    await m.install(plugin);
    await m.load(m.installed.single);
    expect(runtime.loaded, <String>['yomou.syosetu']);
    expect(runtime.loadedStorage['yomou.syosetu'], <String, Object?>{
      'token': 'x',
    }, reason: '重装后装载时把卸载前的登录态接回运行时');

    await m.uninstallExtension(m.installed.single, clearData: true);
    expect(m.installed, isEmpty);
    expect(storage.existsSync(), isFalse);
  });

  // 与 Mihon 落库后收尾同一类（第 6 轮复审）：状态落盘后删插件代码文件抛了，
  // 曾跳过用户要的「清除数据」，登录态 / token 留在盘上，调用方还收到卸载失败。
  test('卸载时插件代码文件删不掉：仍按 clearData 删存储，不报卸载失败', () async {
    final LnReaderManager m = await ready();
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    await m.install(plugin);
    await m.persistStorage(plugin.id, <String, Object?>{'token': 'x'});
    final File storage = File('${root.path}/storage/yomou.syosetu.json');
    expect(storage.existsSync(), isTrue);
    final int loggedBefore = ErrorLogService.instance.entries.length;

    await IOOverrides.runZoned<Future<void>>(
      () => m.uninstallExtension(m.installed.single, clearData: true),
      createFile: (String path) {
        final File real = Zone.root.run<File>(() => File(path));
        return path.endsWith('yomou.syosetu.js')
            ? _UndeletableFile(real)
            : real;
      },
    );

    expect(m.installed, isEmpty);
    expect(storage.existsSync(), isFalse, reason: '清除数据不能被代码文件拖住');
    expect(
      ErrorLogService.instance.entries
          .skip(loggedBefore)
          .map((ErrorLogEntry e) => e.source),
      contains(contains('LnReaderManager.pluginCode')),
    );
  });

  test('插件存储随装载送进运行时；插件 id 不能逃出根目录', () async {
    final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
    final LnReaderManager m = await ready(runtime: runtime);
    await m.install(m.available.first);
    await m.persistStorage('yomou.syosetu', <String, Object?>{'token': 'x'});
    await m.load(m.installed.single);
    expect(runtime.loaded, <String>['yomou.syosetu']);
    expect(m.pluginFile('../../evil').path, startsWith(root.path));
    expect(m.pluginFile('../../evil').path, isNot(contains('..')));
  });

  test('排序：重排持久化，置顶的永远在前', () async {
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
    await m.reorder(<String>['kakuyomu', 'yomou.syosetu']);
    expect(m.installed.first.id, 'kakuyomu');
    await m.setPinned(m.installed.last, true);
    expect(m.installed.first.id, 'yomou.syosetu');

    final LnReaderManager reopened = manager(FakeLnReaderRuntime());
    await reopened.initialise();
    expect(
      reopened.installed.map((LnReaderInstalledPlugin p) => p.id),
      <String>['yomou.syosetu', 'kakuyomu'],
    );
  });

  test('坏 state.json 不拖垮功能：按空状态起', () async {
    await File('${root.path}/state.json').writeAsString('{not json');
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    await m.initialise();
    expect(m.installed, isEmpty);
    expect(m.stores, isEmpty);
  });

  group('BUG-4830 读失败不当空', () {
    test('state.json 读不出来：不进「已加载」、改动被拒、盘上原样；能读了就恢复', () async {
      final File state = File('${root.path}/state.json');
      await state.writeAsString(_installedState);
      bool unreadable = true;
      await _withUnreadable('state.json', () => unreadable, () async {
        final LnReaderManager m = manager(FakeLnReaderRuntime());
        await m.initialise();
        expect(m.loadError, isA<FileSystemException>());
        expect(m.installed, isEmpty, reason: '没读到真相，列表只是空占位。');
        expect(
          ErrorLogService.instance.entries.map((ErrorLogEntry e) => e.source),
          contains('LnReaderManager.initialise'),
        );

        // 修复前：内存里的空状态在这一步整份写回，已装插件与仓库全丢。
        await expectLater(
          m.addStore('$base/plugins.min.json', allowInsecure: true),
          throwsA(isA<FileSystemException>()),
        );
        await expectLater(m.ensureReady(), throwsA(isA<FileSystemException>()));
        expect(await state.readAsString(), _installedState);

        // 失败不缓存：一次瞬时 IO 错误之后，下一次调用重读。
        unreadable = false;
        await m.initialise();
        expect(m.loadError, isNull);
        expect(m.installed.single.id, 'yomou.syosetu');
        expect(
          m.stores.single.indexUrl,
          'https://repo.example/plugins.min.json',
        );
        await m.setPinned(m.installed.single, true);
        expect(
          (jsonDecode(await state.readAsString())
              as Map<String, Object?>)['installed'],
          hasLength(1),
        );
      });
    });

    test('读到之后迁移标记写盘失败：重试只补写标记，不重读盘把内存盖回去', () async {
      // 旧版本的 state.json：没有迁移标记，initialise 读完要补写一次。
      final String legacyState = _installedState.replaceFirst(
        ',"legacyBuiltinStoreMigrated":true',
        '',
      );
      expect(legacyState, isNot(contains('legacyBuiltinStoreMigrated')));
      final File state = File('${root.path}/state.json');
      await state.writeAsString(legacyState);
      bool diskFull = true;
      await IOOverrides.runZoned<Future<void>>(
        () async {
          final LnReaderManager m = manager(FakeLnReaderRuntime());
          await m.initialise();
          expect(m.installed.single.id, 'yomou.syosetu');
          expect(m.loadError, isNull, reason: '读到了：stateError 只表示没读到。');
          expect(await state.readAsString(), legacyState);
          expect(
            ErrorLogService.instance.entries.map((ErrorLogEntry e) => e.source),
            contains('LnReaderManager.initialise'),
            reason: '写盘失败不无痕。',
          );
          // 读到之后内存就是真相，改动不被拒。
          await expectLater(m.ensureReady(), completes);

          // 盘上的文件此后与内存不同（等价于「用户改动的写盘还在路上」）。修复
          // 前：失败后的下一次 initialise 整份重读，把内存换回盘上的内容。
          diskFull = false;
          await state.writeAsString('{"stores":[],"installed":[]}');
          await m.initialise();
          expect(
            m.installed.single.id,
            'yomou.syosetu',
            reason: '重试不重读：内存里的状态不被盘上的旧文件盖掉。',
          );
          final Map<String, Object?> written =
              jsonDecode(await state.readAsString()) as Map<String, Object?>;
          expect(written[kLnReaderLegacyStoreMigratedKey], isTrue);
          expect(written['installed'], hasLength(1));
        },
        createFile: (String path) {
          final File real = Zone.root.run<File>(() => File(path));
          return path.endsWith('.part') && diskFull
              ? _UnwritableFile(real)
              : real;
        },
      );
    });

    test('state.json 是坏 JSON：按空起，但原文件先改名留底', () async {
      final File state = File('${root.path}/state.json');
      for (final String broken in <String>['{"installed":[{"id":"x"', '[]']) {
        await state.writeAsString(broken);
        final LnReaderManager m = manager(FakeLnReaderRuntime());
        await m.initialise();
        expect(m.loadError, isNull);
        expect(m.installed, isEmpty);
        final File backup = File('${root.path}/state.json.corrupt-42');
        expect(await backup.readAsString(), broken, reason: '原文件留底，不被覆盖。');
        expect(state.existsSync(), isFalse);

        await m.addStore('$base/plugins.min.json', allowInsecure: true);
        expect(state.existsSync(), isTrue);
        expect(await backup.readAsString(), broken);
        await state.delete();
        await backup.delete();
      }
    });

    test('插件存储读不出来：这次装载失败，插件不会带着空存储起来', () async {
      final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
      final LnReaderManager m = await ready(runtime: runtime);
      await m.install(m.available.first);
      await m.persistStorage('yomou.syosetu', <String, Object?>{'token': 'x'});
      final File storage = File('${root.path}/storage/yomou.syosetu.json');

      await _withUnreadable('yomou.syosetu.json', () => true, () async {
        await expectLater(
          m.load(m.installed.single),
          throwsA(isA<FileSystemException>()),
        );
      });
      expect(runtime.loaded, isEmpty);
      expect(await storage.readAsString(), '{"token":"x"}');

      await m.load(m.installed.single);
      expect(runtime.loadedStorage['yomou.syosetu'], <String, Object?>{
        'token': 'x',
      });
    });

    test('插件存储是坏 JSON：留底后按空装载；清除数据连留底一起删', () async {
      final FakeLnReaderRuntime runtime = FakeLnReaderRuntime();
      final LnReaderManager m = await ready(runtime: runtime);
      await m.install(m.available.first);
      final File storage = File('${root.path}/storage/yomou.syosetu.json');
      await storage.create(recursive: true);
      await storage.writeAsString('{"token":"x"');
      final File backup = File('${storage.path}.corrupt-42');

      await m.load(m.installed.single);
      expect(runtime.loadedStorage['yomou.syosetu'], isEmpty);
      expect(await backup.readAsString(), '{"token":"x"');

      // 另一个插件（id `yomou.syosetu.json.corrupt-x`）的存储文件：文件名以本插件
      // 的留底前缀开头，但不是留底。
      final File neighbour = File('${storage.path}.corrupt-x.json');
      await neighbour.writeAsString('{"token":"other"}');

      await m.clearData(m.installed.single);
      expect(backup.existsSync(), isFalse, reason: '留底里是同一份登录态。');
      expect(
        await neighbour.readAsString(),
        '{"token":"other"}',
        reason: '只比前缀会把别的插件的登录态一起删掉。',
      );
      expect(storage.existsSync(), isFalse);
    });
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

  test('仓库地址走共用判据：归一化全角句点、明文 http 要显式同意', () async {
    final LnReaderManager m = await ready();
    await expectLater(
      m.addStore('ftp://x/y'),
      throwsA(isA<ExtensionStoreUrlException>()),
    );
    await expectLater(
      m.addStore('$base/plugins.min.json'),
      throwsA(
        isA<ExtensionStoreUrlException>().having(
          (ExtensionStoreUrlException e) => e.problem,
          'problem',
          ExtensionStoreUrlProblem.insecure,
        ),
      ),
    );
    expect(
      checkExtensionStoreUrl(
        '  https://a。b/c.json ',
        allowInsecure: false,
      ).uri.toString(),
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
    await m.addStore('$base/evil.json', allowInsecure: true);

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

  // 复审 medium：进行中的刷新以前遍历开始那一刻的仓库表、结束时整份覆盖回去；
  // 共享在途 future 后，addStore 末尾的 await 还会直接拿到这轮旧结果。
  test('刷新进行中加仓库：新仓库不被冲掉，等待者拿到的目录里有它的插件', () async {
    final LnReaderManager m = await ready();
    gate = Completer<void>();
    gatedPath = '/plugins.min.json';
    requested.clear();
    final Future<void> inFlight = m.refreshStores();
    // 等旧那一轮真的卡在请求上。
    while (!requested.contains('/plugins.min.json')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final Future<void> added = m.addStore(
      '$base/second.json',
      allowInsecure: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gate!.complete();
    await Future.wait(<Future<void>>[inFlight, added]);

    expect(
      m.stores.map((LnReaderStore store) => store.indexUrl),
      containsAll(<String>['$base/plugins.min.json', '$base/second.json']),
    );
    expect(
      m.available.map((LnReaderRepoPlugin p) => p.id),
      containsAll(<String>['yomou.syosetu', 'second.plugin']),
    );
    // 落盘的仓库表同样有它（下一次 _writeState 不会把它丢掉）。
    final LnReaderManager reopened = manager(FakeLnReaderRuntime());
    await reopened.initialise();
    expect(
      reopened.stores.map((LnReaderStore store) => store.indexUrl),
      contains('$base/second.json'),
    );
  });

  // 复审 medium：明文同意只继承自来源仓库；https 仓库里列的 http 插件地址不能经
  // 明文下载（插件 JS 没有签名，下载即执行）。
  test('https 仓库里的 http 插件地址被拒，一个字节都不下', () async {
    final LnReaderManager m = await ready();
    final LnReaderRepoPlugin smuggled =
        LnReaderRepoPlugin.tryParse(<String, Object?>{
          'id': 'smuggled',
          'name': 'Smuggled',
          'site': 'https://smuggled.example/',
          'lang': 'English',
          'version': '1.0.0',
          'url': '$base/Syosetu.js',
          'iconUrl': '',
        }, storeUrl: 'https://repo.example/plugins.min.json')!;
    requested.clear();
    await expectLater(
      m.install(smuggled),
      throwsA(
        isA<ExtensionStoreUrlException>().having(
          (ExtensionStoreUrlException e) => e.problem,
          'problem',
          ExtensionStoreUrlProblem.insecure,
        ),
      ),
    );
    expect(requested, isEmpty);
    expect(m.installedById('smuggled'), isNull);
    expect(m.isExtensionBusy('smuggled'), isFalse);
  });

  test('安装 / 卸载原子地占住插件：被占时抛 ExtensionBusyException，批量记跳过', () async {
    final LnReaderManager m = await ready();
    final LnReaderRepoPlugin plugin = m.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );
    gate = Completer<void>();
    gatedPath = '/Syosetu.js';
    final Future<void> first = m.install(plugin);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(m.isExtensionBusy(plugin.id), isTrue);
    await expectLater(
      m.install(plugin),
      throwsA(isA<ExtensionBusyException>()),
    );
    gate!.complete();
    await first;
    expect(m.isExtensionBusy(plugin.id), isFalse);

    // 卸载同样占用：进行中的卸载期间再卸 / 再装都被拒。
    final LnReaderInstalledPlugin installed = m.installed.single;
    final Future<void> removing = m.uninstallExtension(installed);
    await expectLater(
      m.uninstallExtension(installed),
      throwsA(isA<ExtensionBusyException>()),
    );
    await removing;
    expect(m.installed, isEmpty);
    expect(m.isExtensionBusy(plugin.id), isFalse);
  });

  // 审查 B3：插件连续 storage.set、用户快速连点都会并发触发整份快照写盘。共用一个
  // `.part` 时几路写互相覆盖 / rename，落下坏 JSON，读取时被当空状态——整份丢失。
  test('并发写同一文件：最终 JSON 完好且是最后一次写入', () async {
    final LnReaderManager m = manager(FakeLnReaderRuntime());
    await m.initialise();
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 20; i++)
        m.persistStorage('p', <String, Object?>{'n': i, 'pad': 'x' * 4096}),
    ]);
    final File file = File('${root.path}/storage/p.json');
    final Object? decoded = jsonDecode(await file.readAsString());
    expect((decoded! as Map)['n'], 19);
    expect(
      Directory(
        '${root.path}/storage',
      ).listSync().where((FileSystemEntity e) => e.path.endsWith('.part')),
      isEmpty,
    );
  });
}
