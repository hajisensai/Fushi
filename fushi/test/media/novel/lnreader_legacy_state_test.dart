import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:path/path.dart' as p;

import 'lnreader_test_store.dart';

/// 第 3 批 M2b：v182 留在 `<数据根>/lnreader/` 的 JSON 状态 → 导入快照。
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lnreader_legacy_state');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  const String legacy = 'https://legacy.example/plugins.min.json';
  const String other = 'https://other.example/i.json';

  Map<String, Object?> installed(
    String id,
    String storeUrl, {
    int sortOrder = 0,
    bool pinned = false,
    bool enabled = true,
    bool mergeLineBreaks = false,
  }) => <String, Object?>{
    'id': id,
    'name': 'name-$id',
    'site': 'https://$id.example/',
    'lang': '日本語',
    'version': '1.0.0',
    'url': '$storeUrl/$id.js',
    'iconUrl': 'https://$id.example/icon.png',
    'storeUrl': storeUrl,
    'enabled': enabled,
    'pinned': pinned,
    'sortOrder': sortOrder,
    'installedAt': 1700000000000 + sortOrder,
    'mergeLineBreaks': mergeLineBreaks,
  };

  Future<void> writeState(Object? state) =>
      File(p.join(root.path, 'state.json')).writeAsString(jsonEncode(state));

  Future<void> writeStorage(String name, String contents) async {
    final File file = File(p.join(root.path, 'storage', name));
    await file.parent.create(recursive: true);
    await file.writeAsString(contents);
  }

  test('没有任何旧文件：空快照（全新安装 / 没用过小说源）', () async {
    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);
    expect(snapshot.isEmpty, isTrue);
    expect(snapshot.unreadable, isEmpty);
  });

  test('v182 形态逐字段读出：仓库顺序、插件全字段、存储按插件 id 归位', () async {
    await writeState(<String, Object?>{
      'stores': <Object?>[
        <String, Object?>{'indexUrl': other, 'name': 'other'},
        <String, Object?>{'indexUrl': legacy, 'name': 'LNReader'},
        // 重复仓库只留第一条。
        <String, Object?>{'indexUrl': other, 'name': 'dup'},
        // 坏条目跳过，记进 unreadable。
        <String, Object?>{'name': 'no url'},
      ],
      'installed': <Object?>[
        installed(
          'yomou.syosetu',
          legacy,
          sortOrder: 3,
          pinned: true,
          enabled: false,
          mergeLineBreaks: true,
        ),
        installed('kakuyomu', other, sortOrder: 1),
        installed('kakuyomu', other, sortOrder: 9),
      ],
      kLnReaderLegacyStoreMigratedKey: true,
    });
    await writeStorage(
      'yomou.syosetu.json',
      jsonEncode(<String, Object?>{
        'token': 'abc',
        'nested': <String, Object?>{'n': 1},
      }),
    );
    // 已卸载、保留了登录态的插件（卸载默认留存储）。
    await writeStorage('gone.json', jsonEncode(<String, Object?>{'k': true}));
    // v182 的坏文件留底与写到一半的临时文件都不是存储。
    await writeStorage('kakuyomu.json.corrupt-1700000000000', '{"x":1}');
    await writeStorage('kakuyomu.json.3.part', '{"x":1}');
    await writeStorage('kakuyomu.json.part', '{"x":1}');

    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);

    expect(snapshot.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      other,
      legacy,
    ]);
    expect(snapshot.stores.first.name, 'other');
    expect(snapshot.plugins.map((LnReaderInstalledPlugin p) => p.id), <String>[
      'yomou.syosetu',
      'kakuyomu',
    ]);
    final LnReaderInstalledPlugin yomou = snapshot.plugins.first;
    expect(
      lnReaderLegacyPluginJson(yomou),
      installed(
        'yomou.syosetu',
        legacy,
        sortOrder: 3,
        pinned: true,
        enabled: false,
        mergeLineBreaks: true,
      ),
    );
    expect(snapshot.plugins.last.sortOrder, 1, reason: '重复 id 只留第一条');
    expect(
      snapshot.storage.keys,
      unorderedEquals(<String>['yomou.syosetu', 'gone']),
    );
    expect(snapshot.storage['yomou.syosetu'], <String, String>{
      'token': '"abc"',
      'nested': '{"n":1}',
    });
    expect(snapshot.unreadable, <String>['state.json:stores[3]']);
    expect(snapshot.toDetail(), <String, Object?>{
      'stores': 2,
      'plugins': 2,
      'storagePlugins': 2,
      'storageKeys': 3,
      'unreadable': <String>['state.json:stores[3]'],
      // 卸载后保留的存储没有插件登记可反查，按安全名导入（重装时认领）。
      'storageWithoutPlugin': <String>['gone'],
    });
  });

  test('state.json 是对象但项 / 字段类型不对：不抛，记进 unreadable，其余照导', () async {
    await writeState(<String, Object?>{
      'stores': <Object?>[
        <String, Object?>{'indexUrl': other, 'name': 7},
        'not an object',
        <String, Object?>{'indexUrl': 42},
      ],
      'installed': <Object?>[
        <String, Object?>{
          ...installed('kakuyomu', other),
          'sortOrder': '3',
          'installedAt': <Object?>[],
          'enabled': 'no',
          'name': 1,
        },
        <String, Object?>{...installed('x', other), 'id': 5},
        installed('syosetu', other, sortOrder: 2),
      ],
      kLnReaderLegacyStoreMigratedKey: 'yes',
    });

    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(
      root,
      legacyBuiltinStoreUrl: legacy,
    );

    expect(snapshot.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      other,
    ]);
    expect(snapshot.stores.single.name, '');
    expect(snapshot.plugins.map((LnReaderInstalledPlugin p) => p.id), <String>[
      'kakuyomu',
      'syosetu',
    ]);
    final LnReaderInstalledPlugin kakuyomu = snapshot.plugins.first;
    expect(kakuyomu.sortOrder, 0, reason: '类型不对的字段按缺省值导入');
    expect(kakuyomu.installedAt, 0);
    expect(kakuyomu.enabled, isTrue);
    expect(kakuyomu.name, '');
    expect(kakuyomu.storeUrl, other, reason: '类型对的字段照导');
    expect(snapshot.plugins.last.sortOrder, 2);
    expect(snapshot.unreadable, <String>[
      'state.json:stores[0].name',
      'state.json:stores[1]',
      'state.json:stores[2]',
      'state.json:installed[0].name',
      'state.json:installed[0].enabled',
      'state.json:installed[0].sortOrder',
      'state.json:installed[0].installedAt',
      'state.json:installed[1]',
      'state.json:$kLnReaderLegacyStoreMigratedKey',
    ]);
  });

  test('溢出成无穷大的数字（1e400）：两处都不抛 Error，记进 unreadable，其余照导', () async {
    // `jsonEncode` 不接受无穷大，这里只能手写原文。
    await File(p.join(root.path, 'state.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'stores': <Object?>[],
        'installed': <Object?>[installed('kakuyomu', other, sortOrder: 4)],
        kLnReaderLegacyStoreMigratedKey: true,
      }).replaceFirst('"sortOrder":4', '"sortOrder":1e400'),
    );
    await writeStorage(
      'kakuyomu.json',
      '{"token":"abc","big":-1e400,"nested":{"n":[1,1e400]},"ok":1e300}',
    );

    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);

    final LnReaderInstalledPlugin kakuyomu = snapshot.plugins.single;
    expect(kakuyomu.sortOrder, 0, reason: '非有限数按缺省值导入');
    expect(kakuyomu.installedAt, 1700000000004, reason: '同一项其余字段照导');
    expect(snapshot.storage, <String, Map<String, String>>{
      'kakuyomu': <String, String>{'token': '"abc"', 'ok': '1e+300'},
    });
    expect(snapshot.unreadable, <String>[
      'state.json:installed[0].sortOrder',
      'storage/kakuyomu.json:big',
      'storage/kakuyomu.json:nested',
    ]);
  });

  test('v182 存储目录文件名的唯一判据：本体 / 坏文件留底 / 写盘残留，安全名按最后一个 .json 切', () {
    LnReaderLegacyStorageFile? parse(String name) =>
        parseLnReaderLegacyStorageFileName(name);
    ({String stem, LnReaderLegacyStorageFileKind kind})? of(String name) {
      final LnReaderLegacyStorageFile? file = parse(name);
      return file == null ? null : (stem: file.stem, kind: file.kind);
    }

    expect(of('yomou.syosetu.json'), (
      stem: 'yomou.syosetu',
      kind: LnReaderLegacyStorageFileKind.live,
    ));
    expect(of('yomou.syosetu.json.corrupt-1700000000000'), (
      stem: 'yomou.syosetu',
      kind: LnReaderLegacyStorageFileKind.corruptBackup,
    ));
    expect(of('yomou.syosetu.json.3.part'), (
      stem: 'yomou.syosetu',
      kind: LnReaderLegacyStorageFileKind.partialWrite,
    ));
    expect(of('yomou.syosetu.json.part'), (
      stem: 'yomou.syosetu',
      kind: LnReaderLegacyStorageFileKind.partialWrite,
    ));
    // 安全名以别的插件安全名为前缀的插件：归它自己。
    expect(of('a.json.corrupt-x.json'), (
      stem: 'a.json.corrupt-x',
      kind: LnReaderLegacyStorageFileKind.live,
    ));
    expect(of('a.json.3.json.1.part'), (
      stem: 'a.json.3',
      kind: LnReaderLegacyStorageFileKind.partialWrite,
    ));
    for (final String name in <String>[
      '.json',
      'a.json.corrupt-x',
      'a.json.x.part',
      'a.json.1234-abcd-0.tmp',
      'a.txt',
    ]) {
      expect(parse(name), isNull, reason: name);
    }
  });

  test('state.json 的 stores / installed 不是数组：不抛，记进 unreadable', () async {
    await writeState(<String, Object?>{
      'stores': <String, Object?>{'indexUrl': other},
      'installed': 'kakuyomu',
    });
    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);
    expect(snapshot.stores, isEmpty);
    expect(snapshot.plugins, isEmpty);
    expect(snapshot.unreadable, <String>[
      'state.json:stores',
      'state.json:installed',
    ]);
  });

  test('存储文件名是安全名：按已装插件反查回原 id', () async {
    await writeState(<String, Object?>{
      'stores': <Object?>[],
      'installed': <Object?>[installed('ja/site:1', other)],
      kLnReaderLegacyStoreMigratedKey: true,
    });
    expect(lnReaderPluginFileStem('ja/site:1'), 'ja_site_1');
    await writeStorage('ja_site_1.json', jsonEncode(<String, Object?>{'a': 1}));

    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);
    expect(snapshot.storage.keys, <String>['ja/site:1']);
  });

  test('旧内置仓库：缺迁移标记且装过它的插件 → 导入成一条普通仓库，排第一', () async {
    await writeState(<String, Object?>{
      'stores': <Object?>[
        <String, Object?>{'indexUrl': other, 'name': 'other'},
      ],
      'installed': <Object?>[installed('syosetu', legacy)],
    });
    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(
      root,
      legacyBuiltinStoreUrl: legacy,
    );
    expect(snapshot.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      legacy,
      other,
    ]);
  });

  test('旧内置仓库：已迁移过（用户删掉了）或没装过它的插件 → 不补', () async {
    await writeState(<String, Object?>{
      'stores': <Object?>[],
      'installed': <Object?>[installed('syosetu', legacy)],
      kLnReaderLegacyStoreMigratedKey: true,
    });
    expect(
      (await readLnReaderLegacyState(
        root,
        legacyBuiltinStoreUrl: legacy,
      )).stores,
      isEmpty,
    );
    await writeState(<String, Object?>{
      'stores': <Object?>[],
      'installed': <Object?>[installed('kakuyomu', other)],
    });
    expect(
      (await readLnReaderLegacyState(
        root,
        legacyBuiltinStoreUrl: legacy,
      )).stores,
      isEmpty,
    );
  });

  test('坏 JSON 不拖垮导入：记进 unreadable，其余照导', () async {
    await File(p.join(root.path, 'state.json')).writeAsString('{not json');
    await writeStorage('a.json', '[1, 2]');
    await writeStorage('b.json', jsonEncode(<String, Object?>{'k': 'v'}));
    final LnReaderLegacySnapshot snapshot = await readLnReaderLegacyState(root);
    expect(snapshot.stores, isEmpty);
    expect(snapshot.plugins, isEmpty);
    expect(snapshot.storage, <String, Map<String, String>>{
      'b': <String, String>{'k': '"v"'},
    });
    expect(snapshot.unreadable, <String>['state.json', 'storage/a.json']);
  });

  test('读不出来（IO 失败）就抛：步骤不完成，下次启动重跑', () async {
    await writeState(<String, Object?>{'stores': <Object?>[]});
    await IOOverrides.runZoned<Future<void>>(
      () => expectLater(
        readLnReaderLegacyState(root),
        throwsA(isA<FileSystemException>()),
      ),
      createFile: (String path) {
        final File real = Zone.root.run<File>(() => File(path));
        return path.endsWith('state.json') ? _UnreadableFile(real) : real;
      },
    );
  });

  test('改名留底：state.json / storage 改成 *.imported-v183，原名不再存在', () async {
    await writeState(<String, Object?>{'stores': <Object?>[]});
    await writeStorage('a.json', '{}');
    await Directory(p.join(root.path, 'plugins')).create();
    await File(p.join(root.path, 'cookies.json')).writeAsString('[]');

    await retireLnReaderLegacyFiles(root);

    expect(File(p.join(root.path, 'state.json')).existsSync(), isFalse);
    expect(Directory(p.join(root.path, 'storage')).existsSync(), isFalse);
    expect(
      File(
        p.join(root.path, 'state.json$kLnReaderImportedSuffix'),
      ).existsSync(),
      isTrue,
    );
    expect(
      File(
        p.join(root.path, 'storage$kLnReaderImportedSuffix', 'a.json'),
      ).existsSync(),
      isTrue,
    );
    expect(
      Directory(p.join(root.path, 'plugins')).existsSync(),
      isTrue,
      reason: '插件源码留在盘上',
    );
    expect(File(p.join(root.path, 'cookies.json')).existsSync(), isTrue);

    // 没有旧文件时是空操作。
    await retireLnReaderLegacyFiles(root);
  });
}

/// 存在、但读不出来的文件（占用 / 权限 / 磁盘错误）。
class _UnreadableFile implements File {
  _UnreadableFile(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<Uint8List> readAsBytes() async =>
      throw FileSystemException('Access is denied', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'unreadable file: ${invocation.memberName} must not be called',
  );
}
