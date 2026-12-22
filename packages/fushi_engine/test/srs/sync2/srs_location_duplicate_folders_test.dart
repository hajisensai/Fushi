// 云盘位置的同名文件夹（PR #2768 审查）：Google Drive 允许同名文件夹、`ensureFolder` 是「先查后建」不原子。
// - 同一后端上不同的位置实例（一轮同步 / 发段前的媒体上传 / 完整媒体对账 / 后台旧根迁移各建一个）并发往同一个新目录写：
//   每级文件夹只建一次（按后端身份进程内单飞，包装每次新建一层时按里层认）；
// - 已经建重了的（别的设备 / 旧版本）：列目录取并集、读 / 查 / 删 / 覆盖写在每一个里找，对象不会因为落进第二个同名
//   文件夹就对所有读者不可见。
// - 同名文件（BUG-6300）：两台设备并发首写同一个名字会在同一个文件夹里留下两份；覆盖写与删除要把它们全删掉，
//   不然「不查重直接建」之后旧内容还在、按名读可能读到它。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart'
    show kSrsProfileInfoName, srsPublishProfileInfo, srsWriteJoinHint;
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart' show kSrs4Root;
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:test/test.dart';

void main() {
  late _DriveLikeStore drive;

  setUp(() => drive = _DriveLikeStore());

  SrsAssetLocationStore location(SyncAssetStore store, {Object? identity}) =>
      SrsAssetLocationStore(
        store: store,
        profileUid: 'p',
        backendIdentity: identity,
      );

  Uint8List bytes(int v) => Uint8List.fromList(<int>[v]);

  group('并发建目录：同一后端上每级文件夹只建一次', () {
    test('不同实例并发写进同一个新前缀目录', () async {
      final List<SrsAssetLocationStore> locs = <SrsAssetLocationStore>[
        for (int i = 0; i < 4; i++) location(drive),
      ];
      await Future.wait(<Future<void>>[
        for (int i = 0; i < 4; i++) locs[i].putNew('media/ab/ab$i', bytes(i)),
      ]);
      expect(drive.foldersNamed('v3'), 1);
      expect(drive.foldersNamed('media'), 1);
      expect(drive.foldersNamed('ab'), 1);
      expect(
        (await location(
          drive,
        ).list('media/ab')).map((SrsLocationEntry e) => e.name),
        unorderedEquals(<String>['ab0', 'ab1', 'ab2', 'ab3']),
      );
    });

    test('每次新包一层的后端（防扫盘混淆）：按传入的后端身份（里层）单飞', () async {
      await Future.wait(<Future<void>>[
        for (int i = 0; i < 3; i++)
          location(
            _Wrapper(drive),
            identity: drive,
          ).putNew('media/cd/cd$i', bytes(i)),
      ]);
      expect(drive.foldersNamed('media'), 1);
      expect(drive.foldersNamed('cd'), 1);
    });
  });

  group('已经建重了的同名文件夹：读写都看全部', () {
    late String first;
    late String second;

    setUp(() async {
      // 别的设备 / 旧版本留下两个 `media/ab/`：各有一个对象，`z` 两边都有一份旧的。
      final String ns = drive.rawFolder(_DriveLikeStore.rootId, 'fushi-srs');
      final String profile = drive.rawFolder(ns, 'p');
      final String v3 = drive.rawFolder(profile, 'v3');
      final String media = drive.rawFolder(v3, 'media');
      first = drive.rawFolder(media, 'ab');
      second = drive.rawFolder(media, 'ab');
      drive.rawFile(first, 'x', <int>[1]);
      drive.rawFile(second, 'y', <int>[2]);
      drive.rawFile(first, 'z', <int>[3]);
      drive.rawFile(second, 'z', <int>[4]);
    });

    test('列目录取并集；同名子文件夹只列一次', () async {
      expect(
        (await location(
          drive,
        ).list('media/ab')).map((SrsLocationEntry e) => e.name),
        unorderedEquals(<String>['x', 'y', 'z']),
      );
      final List<SrsLocationEntry> prefixes = await location(
        drive,
      ).list('media');
      expect(prefixes.map((SrsLocationEntry e) => e.name), <String>['ab']);
    });

    test('第二个文件夹里的对象读得到、查得到', () async {
      expect(await location(drive).get('media/ab/y'), <int>[2]);
      expect(await location(drive).exists('media/ab/y'), isTrue);
      final File dst = File(
        '${Directory.systemTemp.path}/srs_dup_${DateTime.now().microsecondsSinceEpoch}',
      );
      addTearDown(() {
        if (dst.existsSync()) dst.deleteSync();
      });
      expect(await location(drive).getFile('media/ab/y', dst), isTrue);
      expect(dst.readAsBytesSync(), <int>[2]);
    });

    test('putNew 在任一同名文件夹里已有就不再写', () async {
      await location(drive).putNew('media/ab/y', bytes(9));
      expect(drive.filesNamed('y'), 1);
    });

    test('删：每个同名文件夹里的那份都删掉（列过 / 没列过都一样）', () async {
      await location(drive).delete('media/ab/z');
      expect(drive.filesNamed('z'), 0);
      drive.rawFile(first, 'z', <int>[3]);
      drive.rawFile(second, 'z', <int>[4]);
      final SrsAssetLocationStore listed = location(drive);
      await listed.list('media/ab');
      await listed.delete('media/ab/z');
      expect(drive.filesNamed('z'), 0);
    });

    test('覆盖写：别的同名文件夹里的旧份也删，读回新内容', () async {
      await location(drive).put('media/ab/z', bytes(7));
      expect(drive.filesNamed('z'), 1);
      expect(await location(drive).get('media/ab/z'), <int>[7]);
    });
  });

  group('同一个文件夹里有同名文件（BUG-6300）', () {
    late String v3;

    setUp(() {
      final String ns = drive.rawFolder(_DriveLikeStore.rootId, 'fushi-srs');
      v3 = drive.rawFolder(drive.rawFolder(ns, 'p'), 'v3');
      drive.rawFile(v3, 'meta.json', <int>[1]);
      drive.rawFile(v3, 'meta.json', <int>[2]);
    });

    for (final bool listedFirst in <bool>[false, true]) {
      final String when = listedFirst ? '列过目录' : '没列过目录';

      test('覆盖写（$when）：旧的全删掉，只剩一份新内容', () async {
        final SrsAssetLocationStore loc = location(drive);
        if (listedFirst) await loc.list('');
        await loc.put('meta.json', bytes(9));
        expect(drive.filesNamed('meta.json'), 1);
        expect(await location(drive).get('meta.json'), <int>[9]);
      });

      test('删（$when）：一份不留', () async {
        final SrsAssetLocationStore loc = location(drive);
        if (listedFirst) await loc.list('');
        await loc.delete('meta.json');
        expect(drive.filesNamed('meta.json'), 0);
        expect(await location(drive).exists('meta.json'), isFalse);
      });
    }

    test('列目录之后别的设备又写了一份同名的：覆盖写照样删掉它', () async {
      final SrsAssetLocationStore loc = location(drive);
      await loc.list('');
      drive.rawFile(v3, 'meta.json', <int>[3]);
      await loc.put('meta.json', bytes(9));
      expect(drive.filesNamed('meta.json'), 1);
      expect(await location(drive).get('meta.json'), <int>[9]);
    });

    test('读失败过一次（网络抖动）：之后的写不把它当成不在而新建出副本', () async {
      final SrsAssetLocationStore loc = location(drive);
      drive.rawFile(v3, 'obj', <int>[5]);
      await loc.list('');
      drive.failNextDownload = true;
      expect(await loc.get('meta.json'), isNotNull);
      await loc.putNew('obj', bytes(5));
      expect(drive.filesNamed('obj'), 1);
      await loc.put('meta.json', bytes(9));
      expect(drive.filesNamed('meta.json'), 1);
    });

    test('删到一半失败：之后的写照样先清掉剩下的旧份', () async {
      final SrsAssetLocationStore loc = location(drive);
      await loc.list('');
      drive.failNextDelete = true;
      await expectLater(loc.delete('meta.json'), throwsA(isA<StateError>()));
      await loc.put('meta.json', bytes(9));
      expect(drive.filesNamed('meta.json'), 1);
      expect(await location(drive).get('meta.json'), <int>[9]);
    });

    test('Profile 说明文件 / 并入提示 / 离开通知：重写与撤掉都清掉全部同名旧份', () async {
      final String ns = await drive.ensureNamespace('fushi-srs');
      final String p = await drive.ensureFolder(ns, 'p');
      final String v4 = drive.rawFolder(p, kSrs4Root);
      final String devices = drive.rawFolder(v4, 'devices');
      final String self = drive.rawFolder(devices, 'self');
      drive.rawFolder(devices, 'peer');
      for (int i = 0; i < 2; i++) {
        drive.rawFile(self, kSrsProfileInfoName, <int>[i]);
      }

      await srsPublishProfileInfo(
        drive,
        profileUid: 'p',
        dir: 'p',
        writerId: 'self',
        name: 'Main',
        hasNotes: true,
      );
      expect(drive.filesNamed(kSrsProfileInfoName), 1);

      for (int i = 0; i < 2; i++) {
        await srsWriteJoinHint(
          drive,
          targetDir: 'p',
          collection: 'c',
          dir: 'q',
        );
        drive.duplicateFiles();
      }
      await srsWriteJoinHint(drive, targetDir: 'p', collection: 'c', dir: 'q');
      expect(
        drive.nodes.values.where((_Node n) => n.name.endsWith('c.json')),
        hasLength(1),
      );

      expect(drive.filesNamed(kSrsProfileInfoName), greaterThan(1));
      final SrsProfileDeparture leaving = SrsProfileDeparture(
        dir: 'p',
        device: 'self',
        deviceName: 'Pixel 9',
        profileName: 'Main',
        at: 1,
      );
      final String notice = '$kSrsLeaveNoticePrefix${leaving.device}.json';
      drive.rawFile(p, notice, <int>[1]);
      drive.rawFile(p, notice, <int>[2]);
      expect(await srsWriteLeaveNotice(drive, leaving), isTrue);
      expect(drive.filesNamed(notice), 1);
      expect(drive.filesNamed(kSrsProfileInfoName), 0);
    });
  });

  group('集合根这两级（<profileUid> / <folder>）建重了：同样看全部', () {
    late String ns;
    late String profileA;
    late String profileB;

    setUp(() {
      // 两台设备首次同步并发：各建了一个 `p/`，其中一个下面又并发建了两个 `v3/`。
      ns = drive.rawFolder(_DriveLikeStore.rootId, 'fushi-srs');
      profileA = drive.rawFolder(ns, 'p');
      profileB = drive.rawFolder(ns, 'p');
      final String v3a = drive.rawFolder(profileA, 'v3');
      final String v3b1 = drive.rawFolder(profileB, 'v3');
      final String v3b2 = drive.rawFolder(profileB, 'v3');
      drive.rawFile(v3a, 'head-a', <int>[1]);
      drive.rawFile(v3b1, 'head-b', <int>[2]);
      final String segs = drive.rawFolder(v3b2, 'segs');
      drive.rawFile(segs, 's1', <int>[3]);
    });

    test('列集合根取三个根的并集；每个根里的对象读得到', () async {
      expect(
        (await location(drive).list('')).map((SrsLocationEntry e) => e.name),
        unorderedEquals(<String>['head-a', 'head-b', 'segs']),
      );
      expect(await location(drive).get('head-a'), <int>[1]);
      expect(await location(drive).get('head-b'), <int>[2]);
      expect(await location(drive).get('segs/s1'), <int>[3]);
      expect(await location(drive).exists('segs/s1'), isTrue);
    });

    test('不再建新的根；删在每个根里找', () async {
      await location(drive).put('head-c', bytes(4));
      expect(drive.foldersNamed('p'), 2);
      expect(drive.foldersNamed('v3'), 3);
      expect(await location(drive).get('head-c'), <int>[4]);
      await location(drive).delete('head-b');
      expect(drive.filesNamed('head-b'), 0);
    });

    test('写目标与后端列目录的顺序无关：不同顺序的读者写进同一个根', () async {
      await location(drive).put('w1', bytes(5));
      drive.reverseListings = true;
      await location(drive).put('w2', bytes(6));
      String parentOf(String name) => drive.nodes.values
          .singleWhere((_Node n) => !n.isFolder && n.name == name)
          .parent;
      expect(parentOf('w1'), parentOf('w2'));
    });
  });
}

class _Node {
  _Node(this.parent, this.name, {this.isFolder = false, this.bytes});

  final String parent;
  final String name;
  final bool isFolder;
  final List<int>? bytes;
}

/// Google Drive 的语义：同名文件夹 / 同名文件可以并存；`ensureFolder` 先查后建（中间有一次网络往返），不原子。
class _DriveLikeStore implements SyncAssetStore, SyncAssetCreateStore {
  static const String rootId = 'root';
  final Map<String, _Node> nodes = <String, _Node>{};
  int _next = 0;

  /// 列目录 / 按名找文件夹倒序返回（Drive `files.list` 不带 orderBy 时顺序不确定）。
  bool reverseListings = false;

  /// 下一次下载 / 删除失败一回（网络抖动）。
  bool failNextDownload = false;
  bool failNextDelete = false;

  String _add(_Node n) {
    final String id = 'n${_next++}';
    nodes[id] = n;
    return id;
  }

  String rawFolder(String parent, String name) =>
      _add(_Node(parent, name, isFolder: true));

  String rawFile(String parent, String name, List<int> content) =>
      _add(_Node(parent, name, bytes: content));

  /// 给每个现有文件再造一份同名副本。
  void duplicateFiles() {
    for (final _Node n in nodes.values.toList()) {
      if (!n.isFolder) rawFile(n.parent, n.name, n.bytes!);
    }
  }

  int foldersNamed(String name) =>
      nodes.values.where((_Node n) => n.isFolder && n.name == name).length;

  int filesNamed(String name) =>
      nodes.values.where((_Node n) => !n.isFolder && n.name == name).length;

  @override
  Future<String> ensureNamespace(String name) => ensureFolder(rootId, name);

  @override
  Future<String> ensureFolder(String parentId, String name) async {
    final List<String> found = <String>[
      for (final MapEntry<String, _Node> e in nodes.entries)
        if (e.value.parent == parentId &&
            e.value.isFolder &&
            e.value.name == name)
          e.key,
    ];
    if (found.isNotEmpty) {
      return reverseListings ? found.last : found.first;
    }
    // 查完到建之间的网络往返：并发的调用都看到「没有」，各建一个。
    await Future<void>.delayed(const Duration(milliseconds: 2));
    return rawFolder(parentId, name);
  }

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    final List<AssetEntry> out = <AssetEntry>[
      for (final MapEntry<String, _Node> e in nodes.entries)
        if (e.value.parent == namespaceId)
          AssetEntry(
            id: e.key,
            name: e.value.name,
            isFolder: e.value.isFolder,
            sizeBytes: e.value.bytes?.length,
          ),
    ];
    return reverseListings ? out.reversed.toList() : out;
  }

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    for (final MapEntry<String, _Node> e in nodes.entries) {
      if (e.value.parent == namespaceId &&
          !e.value.isFolder &&
          e.value.name == name) {
        return AssetEntry(
          id: e.key,
          name: name,
          sizeBytes: e.value.bytes?.length,
        );
      }
    }
    return null;
  }

  @override
  Future<List<AssetEntry>> findAssets(String namespaceId, String name) async =>
      <AssetEntry>[
        for (final AssetEntry e in await listChildren(namespaceId))
          if (!e.isFolder && e.name == name) e,
      ];

  /// 先按名查，查到就更新那一份（Drive 后端的写法），没有才新建。
  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    final List<int> content = await file.readAsBytes();
    final AssetEntry? existing = await findAsset(namespaceId, name);
    if (existing == null) {
      rawFile(namespaceId, name, content);
    } else {
      nodes[existing.id] = _Node(namespaceId, name, bytes: content);
    }
  }

  @override
  Future<void> createAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) async {
    rawFile(namespaceId, name, await file.readAsBytes());
  }

  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  }) async {
    if (failNextDownload) {
      failNextDownload = false;
      throw StateError('network');
    }
    final _Node? n = nodes[assetId];
    if (n == null || n.isFolder) throw StateError('no asset $assetId');
    await destination.writeAsBytes(n.bytes!, flush: true);
  }

  @override
  Future<Uint8List?> getBytesAsset(String assetId) async =>
      throw UnimplementedError();
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => throw UnimplementedError();
  @override
  Future<Object?> getJsonAsset(String assetId) =>
      throw UnimplementedError('getJsonAsset');

  @override
  Future<void> putJsonAsset(
    String namespaceId,
    String name,
    Object? json,
  ) async {
    rawFile(namespaceId, name, utf8.encode(jsonEncode(json)));
  }

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {
    if (failNextDelete) {
      failNextDelete = false;
      throw StateError('network');
    }
    nodes.remove(id);
  }
}

/// 每次新建的一层包装（同防扫盘混淆：`ensureFolder` 原样透传）。
class _Wrapper implements SyncAssetStore {
  _Wrapper(this.inner);

  final SyncAssetStore inner;

  @override
  Future<String> ensureNamespace(String name) => inner.ensureNamespace(name);
  @override
  Future<String> ensureFolder(String parentId, String name) =>
      inner.ensureFolder(parentId, name);
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      inner.listChildren(namespaceId);
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) =>
      inner.findAsset(namespaceId, name);
  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) => inner.putAsset(namespaceId, name, file, onProgress: onProgress);
  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  }) => inner.getAsset(assetId, destination, onProgress: onProgress);
  @override
  Future<Uint8List?> getBytesAsset(String assetId) =>
      inner.getBytesAsset(assetId);
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => inner.putBytesAsset(namespaceId, name, bytes);
  @override
  Future<Object?> getJsonAsset(String assetId) => inner.getJsonAsset(assetId);
  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      inner.putJsonAsset(namespaceId, name, json);
  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      inner.deleteAsset(id, isFolder: isFolder);
}
