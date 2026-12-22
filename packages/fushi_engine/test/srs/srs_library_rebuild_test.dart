// 复习库安全重建的编排（srs_library_rebuild.dart，拍板 pr5320-ask / pr5320-ask2），真内核、真文件夹：每个启用的位置都按自己的
// 用途从位置上读回来核对过才切换；断在哪一步原库都还在、再跑一次接着来；旧主机 / 离线位置不切；两台设备同时重建最后落在
// 同一个库里；旧位置目录一个字节都不动。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_fushisrs.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_runner.dart';
import 'package:fushi_engine/srs/sync2/srs_location_siblings.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/sync/local_directory_asset_store.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/srs_fake_engine.dart';
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000e1';

/// 写满 [budget] 次之后每次写都断网。
class _FlakyStore extends LocalDirectoryAssetStore {
  _FlakyStore(super.root, this.budget);

  int budget;
  int writes = 0;

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) async {
    if (writes >= budget) throw const SocketException('connection lost');
    writes++;
    await super.putAsset(namespaceId, name, file, onProgress: onProgress);
  }
}

/// 段「传成功」了，存下来的却是坏的。
class _CorruptingStore extends LocalDirectoryAssetStore {
  _CorruptingStore(super.root);

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) async {
    await super.putAsset(namespaceId, name, file, onProgress: onProgress);
    if (name.startsWith('seg-')) {
      final File f = File(p.join(namespaceId, name));
      final List<int> bytes = f.readAsBytesSync();
      bytes[bytes.length ~/ 2] ^= 0xff;
      f.writeAsBytesSync(bytes);
    }
  }
}

/// 不报大小的后端（契约允许 [AssetEntry.sizeBytes] 为 null）。
class _NoSizeStore extends LocalDirectoryAssetStore {
  _NoSizeStore(super.root);

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    final AssetEntry? e = await super.findAsset(namespaceId, name);
    return e == null
        ? null
        : AssetEntry(id: e.id, name: e.name, isFolder: e.isFolder);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory tmp;
  int t = 0;

  setUp(() {
    t = DateTime.utc(2026, 12, 22, 9).millisecondsSinceEpoch;
    tmp = Directory.systemTemp.createTempSync('srs_library_rebuild_');
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄滞后（Windows）：留给系统清理。
    }
  });

  Future<SrsDbStore> device(String id) async {
    final SrsStorage st = await openTestSrsStorage();
    st.core.sync2(SrsKernelOp.identity, <String, Object?>{
      'profile': kProfile,
      'now': t,
    });
    return SrsDbStore.open(
      core: st.core,
      profileUid: kProfile,
      deviceId: id,
      engine: const SrsFakeEngine(),
      trustedClock: SrsTrustedClock(wallClockMs: () => t, bootClockMs: () => t),
    );
  }

  Future<String> addNote(SrsDbStore s, String text, {String picture = ''}) {
    t += 1000;
    return s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(s.profileUid, 'Expression'): text,
        if (picture.isNotEmpty)
          srsLapisFieldId(s.profileUid, 'Picture'): '<img src="$picture">',
      },
    );
  }

  Directory dirOf(String name) =>
      Directory(p.join(tmp.path, name))..createSync(recursive: true);

  SrsFolderLocation folder(
    String name, {
    bool sync = true,
    bool media = true,
  }) => SrsFolderLocation(
    id: name,
    path: dirOf(name).path,
    sync: sync,
    media: media,
  );

  Future<void> syncOnce(
    SrsDbStore s,
    SrsFolderLocation loc, {
    Directory? mediaRoot,
    SrsLocationKey? key,
  }) async {
    t += 1000;
    final SrsFolderSyncReport r = await srsSyncFolderLocation(
      location: loc,
      store: s,
      mediaRoot: mediaRoot,
      key: key,
    );
    expect(r.crypto?.error, isNull);
  }

  SrsLibraryRebuild job(
    SrsDbStore s,
    List<SrsRebuildLocation> locations, {
    Directory? mediaRoot,
  }) {
    t += 1000;
    return SrsLibraryRebuild(
      store: s,
      locations: locations,
      mediaRoot: mediaRoot,
      profileName: 'Default',
      tempDir: tmp,
    );
  }

  SrsRebuildLocation over(SrsFolderLocation loc, SyncAssetStore store) =>
      SrsRebuildLocation(
        id: loc.locationId,
        media: false,
        open: () async => SrsLocationBackend(store),
      );

  Map<String, String> filesUnder(Directory d) => <String, String>{
    if (d.existsSync())
      for (final FileSystemEntity e in d.listSync(recursive: true))
        if (e is File)
          p.relative(e.path, from: d.path): srsMediaSha256(e.readAsBytesSync()),
  };
  Directory legacyOf(SrsFolderLocation loc) =>
      Directory(p.join(loc.path, kSrsSync2Namespace));
  List<File> manifests(SrsFolderLocation loc) => <File>[
    for (final String path in filesUnder(
      Directory(p.join(loc.path, kSrsRebuiltNamespace)),
    ).keys)
      if (p.basename(path) == kSrsRebuildManifestName)
        File(p.join(loc.path, kSrsRebuiltNamespace, path)),
  ];
  Future<int> notes(SrsDbStore s) => s.userNoteCount();
  Future<String> collection(SrsDbStore s) async =>
      (await srsRebuildState(s)).own.collection;

  /// 位置上找到了就跟过去（用户确认之后的那一步）；返回跟没跟。
  Future<bool> followIfFound(SrsDbStore s, SrsFolderLocation loc) async {
    final SrsRebuildManifest? m = await srsFindRebuild(
      LocalDirectoryAssetStore(Directory(loc.path)),
      s,
      await srsRebuildState(s),
    );
    if (m == null) return false;
    Future<SrsRebuildOutcome> go([String? code]) => job(s, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).receive(m, reviewed: code);
    SrsRebuildOutcome r = await go();
    // 对方是本机还没确认的设备：看过再换。
    if (r is SrsRebuildReview) {
      expect(r.losesContent, isFalse);
      r = await go(r.code);
    }
    expect(r, isA<SrsRebuildSwitched>());
    return true;
  }

  test('同步位置与只做媒体的位置各按用途读回来核对之后切换；旧目录不动，清单在，之后照常同步，能换回', () async {
    final SrsDbStore a = await device('a');
    final Directory media = dirOf('media-a');
    File(p.join(media.path, 'cat.png')).writeAsBytesSync(<int>[1, 2, 3]);
    await addNote(a, '猫', picture: 'cat.png');
    await addNote(a, '犬');
    final SrsFolderLocation both = folder('both');
    final SrsFolderLocation mirror = folder('mirror', sync: false);
    await syncOnce(a, both, mediaRoot: media);
    await syncOnce(a, mirror, mediaRoot: media);
    final String before = await collection(a);
    final Map<String, String> oldBoth = filesUnder(legacyOf(both));
    final Map<String, String> oldMirror = filesUnder(legacyOf(mirror));

    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(both),
      SrsRebuildLocation.folder(mirror),
    ], mediaRoot: media).rebuild();
    expect(r, isA<SrsRebuildSwitched>(), reason: '$r');
    final SrsRebuildSwitched done = r as SrsRebuildSwitched;
    expect(done.retained, before);
    expect(await collection(a), done.manifest.collection);
    expect(await collection(a), isNot(before));
    expect(await notes(a), 2);
    expect(filesUnder(legacyOf(both)), oldBoth);
    expect(filesUnder(legacyOf(mirror)), oldMirror);
    final String sha = srsMediaSha256(<int>[1, 2, 3]);
    for (final SrsFolderLocation l in <SrsFolderLocation>[both, mirror]) {
      expect(manifests(l), hasLength(1), reason: l.id);
      expect(
        filesUnder(
          Directory(p.join(l.path, kSrsRebuiltNamespace)),
        ).values.where((String v) => v == sha),
        hasLength(1),
        reason: '${l.id}: the media is there under the rebuilt library',
      );
    }

    // 之后的一轮写进新目录，旧目录仍然不动。
    await addNote(a, '鳥');
    await syncOnce(a, both, mediaRoot: media);
    expect(filesUnder(legacyOf(both)), oldBoth);

    await srsRevertRebuild(a, srsRebuildTargetOf(a), before);
    expect(await collection(a), before);
    expect(await notes(a), 2, reason: '旧库停在切换那一刻');
  });

  test('互联主机没声明支持：什么都不写、不建暂存、不切换', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation host = folder('host', media: false);
    await syncOnce(a, host);
    final String before = await collection(a);
    final Map<String, String> files = filesUnder(Directory(host.path));
    final SrsRebuildLocation old = SrsRebuildLocation(
      id: host.locationId,
      open: () async =>
          SrsLocationBackend(LocalDirectoryAssetStore(Directory(host.path))),
      hostSupportsRebuild: () async => false,
    );
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      old,
    ]).rebuild();
    expect(
      (r as SrsRebuildWaiting).blocked.single.reason,
      SrsRebuildBlock.hostTooOld,
    );
    expect(await collection(a), before);
    expect((await srsRebuildState(a)).stagingUid, isNull);
    expect(filesUnder(Directory(host.path)), files);
  });

  test('有一个位置离线就不切，原库照常用；它回来之后把期间的改动补上再切', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation cloud = folder('cloud', media: false);
    final SrsFolderLocation usb = folder('usb', media: false);
    await syncOnce(a, cloud);
    await syncOnce(a, usb);
    final String before = await collection(a);
    final Directory gone = Directory(usb.path).renameSync('${usb.path}-out');
    final List<SrsRebuildLocation> locations = <SrsRebuildLocation>[
      SrsRebuildLocation.folder(cloud),
      SrsRebuildLocation.folder(usb),
    ];
    final SrsRebuildOutcome r = await job(a, locations).rebuild();
    final SrsRebuildBlocked b = (r as SrsRebuildWaiting).blocked.single;
    expect(b.reason, SrsRebuildBlock.offline);
    expect(b.location.id, usb.locationId);
    expect(await collection(a), before);
    await addNote(a, '犬');
    expect(await notes(a), 2);
    gone.renameSync(usb.path);
    expect(await job(a, locations).rebuild(), isA<SrsRebuildSwitched>());
    expect(await notes(a), 2);
    expect(manifests(usb), hasLength(1));
  });

  test('传到任何一步断网都停在原库，再跑一次接着做完；没切换之前没有清单', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final String before = await collection(a);
    String? staged;
    int cut = 0;
    while (true) {
      final _FlakyStore flaky = _FlakyStore(Directory(loc.path), 1);
      final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
        over(loc, flaky),
      ]).rebuild();
      if (r is SrsRebuildSwitched) break;
      cut++;
      expect(cut, lessThan(30), reason: 'every run makes progress');
      expect(
        (r as SrsRebuildWaiting).blocked.single.reason,
        SrsRebuildBlock.offline,
      );
      expect(await collection(a), before);
      expect(await notes(a), 1);
      expect(manifests(loc), isEmpty);
      final String? now = (await srsRebuildState(a)).stagingUid;
      expect(now, isNotNull);
      staged ??= now;
      expect(now, staged);
    }
    expect(cut, greaterThan(2), reason: 'the cut points were really hit');
    expect(await notes(a), 1);
    // 切换之后清单没写成也没关系：从持久状态补。
    await srsPublishOwnRebuild(
      LocalDirectoryAssetStore(Directory(loc.path)),
      a,
    );
    expect(manifests(loc), hasLength(1));
  });

  test('位置说传成功了、读回来却是坏的：不切换', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final String before = await collection(a);
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      over(loc, _CorruptingStore(Directory(loc.path))),
    ]).rebuild();
    expect(
      (r as SrsRebuildWaiting).blocked.single.reason,
      SrsRebuildBlock.notVerified,
    );
    expect(await collection(a), before);
    expect(manifests(loc), isEmpty);
  });

  test('另一台设备发现之后跟过去：本机独有的先报数，确认才换；不写 Join，两边继续同步', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    for (final SrsDbStore s in <SrsDbStore>[a, b, a, b]) {
      await syncOnce(s, loc);
    }
    expect(await notes(b), 1);
    await addNote(b, '只在 b');
    final List<SrsRebuildLocation> locations = <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ];
    expect(await job(a, locations).rebuild(), isA<SrsRebuildSwitched>());

    // b 也想重建：改成跟 a 的，不另建一份。
    final SrsRebuildOutcome f = await job(b, locations).rebuild();
    final SrsRebuildManifest m = (f as SrsRebuildFollow).manifest;
    expect(m.notes, 1);
    final String before = await collection(b);
    final SrsRebuildOutcome miss = await job(b, locations).receive(m);
    expect((miss as SrsRebuildReview).missing['notes'], 1);
    expect(miss.untrusted, isEmpty);
    expect(await collection(b), before);
    expect(await notes(b), 2);
    final SrsRebuildOutcome ok = await job(
      b,
      locations,
    ).receive(m, reviewed: miss.code);
    expect((ok as SrsRebuildSwitched).retained, before);
    expect(await collection(b), await collection(a));
    expect(await notes(b), 1);
    expect(
      (await b.sync2Command(SrsKernelOp.collectionInfo)).map['joins'],
      isEmpty,
    );
    await addNote(b, '鳥');
    for (final SrsDbStore s in <SrsDbStore>[b, a]) {
      await syncOnce(s, loc);
    }
    expect(await notes(a), 2);
    // 找不到更新的了。
    expect(await followIfFound(a, loc), isFalse);
    expect(await followIfFound(b, loc), isFalse);
  });

  test('待确认的设备重建的库：里面它的删除照样扣着，读回来核对得过；看过才换；陌生人签的不拦本机自己重建', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    await addNote(b, '犬');
    final SrsFolderLocation loc = folder('cloud', media: false);
    for (final SrsDbStore s in <SrsDbStore>[a, b, a, b]) {
      await syncOnce(s, loc);
    }
    final List<SrsRebuildLocation> locations = <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ];
    // a 与 b 的库都不空：互相待确认。
    expect(await job(a, locations).rebuild(), isA<SrsRebuildSwitched>());
    final SrsRebuildManifest m = (await srsFindRebuild(
      LocalDirectoryAssetStore(Directory(loc.path)),
      b,
      await srsRebuildState(b),
    ))!;
    expect(m.authorTrusted, isFalse);
    final SrsRebuildOutcome r = await job(b, locations).receive(m);
    expect((r as SrsRebuildReview).untrusted.single.trust, 'pending');
    final SrsRebuildOutcome done = await job(
      b,
      locations,
    ).receive(m, reviewed: r.code);
    expect(done, isA<SrsRebuildSwitched>());
    // 正文改过一个字的清单当没有。
    final File file = manifests(loc).single;
    file.writeAsStringSync(
      file.readAsStringSync().replaceFirst('notes', 'nodes'),
    );
    expect(
      await srsVerifyRebuilds(
        b,
        await srsListRebuilds(LocalDirectoryAssetStore(Directory(loc.path))),
      ),
      isEmpty,
    );
  });

  test('两台设备同时重建：最后都在同一个库里', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    for (final SrsDbStore s in <SrsDbStore>[a, b, a, b]) {
      await syncOnce(s, loc);
    }
    final List<SrsRebuildLocation> locations = <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ];
    final List<SrsRebuildOutcome> both = await Future.wait(
      <Future<SrsRebuildOutcome>>[
        job(a, locations).rebuild(),
        job(b, locations).rebuild(),
      ],
    );
    expect(both.whereType<SrsRebuildSwitched>(), isNotEmpty, reason: '$both');
    int follows = 0;
    for (int i = 0; i < 2; i++) {
      for (final SrsDbStore s in <SrsDbStore>[a, b]) {
        if (await followIfFound(s, loc)) follows++;
      }
    }
    expect(follows, 1);
    expect(await collection(a), await collection(b));
    expect(await notes(a), 1);
    expect(await notes(b), 1);
  });

  /// [loc] 上全部重建目录里有没有哪个文件里明着出现 [text]。
  bool leaked(SrsFolderLocation loc, String text) {
    final Directory d = Directory(p.join(loc.path, kSrsRebuiltNamespace));
    final List<int> needle = utf8.encode(text);
    bool has(List<int> b) {
      for (int i = 0; i + needle.length <= b.length; i++) {
        int j = 0;
        while (j < needle.length && b[i + j] == needle[j]) {
          j++;
        }
        if (j == needle.length) return true;
      }
      return false;
    }

    return d.existsSync() &&
        d
            .listSync(recursive: true)
            .whereType<File>()
            .any((File f) => has(f.readAsBytesSync()));
  }

  /// 没有密钥地重建 [loc]：必须以「缺密钥」拦下，新命名空间里一个字节都没有。
  Future<void> expectNeedsKey(SrsDbStore s, SrsFolderLocation loc) async {
    final SrsRebuildOutcome r = await job(s, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    expect(
      (r as SrsRebuildWaiting).blocked.single.reason,
      SrsRebuildBlock.needsKey,
      reason: '${r.blocked}',
    );
    expect(
      filesUnder(Directory(p.join(loc.path, kSrsRebuiltNamespace))),
      isEmpty,
    );
    expect(leaked(loc, '猫'), isFalse);
  }

  Future<SrsLocationKey> passphrase(SrsDbStore s) =>
      srsDeriveLocationKey(s, 'pass', pendingEnable: true);

  test('本机没记过、位置上却已经加密（别的设备刚开的）：拦下，不写明文', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(b, loc);
    await syncOnce(a, loc);
    await syncOnce(b, loc);
    await syncOnce(a, loc, key: await passphrase(a));
    expect((await srsLocationSealed(b, loc.locationId)).sealed, isFalse);
    await expectNeedsKey(b, loc);
    // 看到了就记住：之后 kdf 从位置上消失也不当明文。
    expect((await srsLocationSealed(b, loc.locationId)).sealed, isTrue);
  });

  test('加密位置的 kdf 被别的版本整份重写丢了：靠段头认出来，照样拦下', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(b, loc);
    await syncOnce(a, loc, key: await passphrase(a));
    final Directory v4 = srsFolderNewRoot(
      loc,
      (await srsRebuildState(a)).own.dir,
    );
    final File meta = File(p.join(v4.path, 'meta.json'));
    final Map<String, Object?> m =
        (jsonDecode(meta.readAsStringSync()) as Map<String, Object?>)
          ..remove('kdf');
    meta.writeAsStringSync(jsonEncode(m));
    await expectNeedsKey(b, loc);
  });

  test('刚加的位置上本机这份库还没去过、别的库在那里是加密的：拦下', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    final Directory other = Directory(
      p.join(loc.path, kSrsSync2Namespace, 'someone-else', 'v4'),
    )..createSync(recursive: true);
    File(p.join(other.path, 'meta.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{'kdf': <String, Object?>{}}),
    );
    await expectNeedsKey(a, loc);
  });

  test('位置上的 meta 读不出：说不清加不加密，拦下', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final Directory v4 = srsFolderNewRoot(
      loc,
      (await srsRebuildState(a)).own.dir,
    );
    File(p.join(v4.path, 'meta.json')).writeAsStringSync('{');
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    expect(
      (r as SrsRebuildWaiting).blocked.single.reason,
      SrsRebuildBlock.notVerified,
    );
    expect(leaked(loc, '猫'), isFalse);
  });

  /// 重建 [loc] 停在「对不上」、说得出原因，新命名空间里一个字节都没有。
  Future<void> expectStopped(SrsDbStore s, SrsFolderLocation loc) async {
    final SrsRebuildOutcome r = await job(s, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    final SrsRebuildBlocked b = (r as SrsRebuildWaiting).blocked.single;
    expect(b.reason, SrsRebuildBlock.notVerified, reason: '$b');
    expect(b.detail, isNotEmpty);
    expect(
      filesUnder(Directory(p.join(loc.path, kSrsRebuiltNamespace))),
      isEmpty,
    );
  }

  test('位置上的加密标记类型不对：停下并说明，不崩、不写，平时同步也不写', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final Directory v4 = srsFolderNewRoot(
      loc,
      (await srsRebuildState(a)).own.dir,
    );
    final File meta = File(p.join(v4.path, 'meta.json'));
    final Map<String, Object?> good =
        jsonDecode(meta.readAsStringSync()) as Map<String, Object?>;
    for (final Map<String, Object?> bad in <Map<String, Object?>>[
      <String, Object?>{...good, 'minReader': '4'},
      <String, Object?>{
        ...good,
        'minReader': <Object?>[4],
      },
    ]) {
      meta.writeAsStringSync(jsonEncode(bad));
      final Map<String, String> before = filesUnder(Directory(loc.path));
      await expectStopped(a, loc);
      await addNote(a, '犬$t');
      final SrsFolderSyncReport r = await srsSyncFolderLocation(
        location: loc,
        store: a,
      );
      expect(r.crypto?.error, kSrsSync2MetaUnavailable);
      expect(filesUnder(Directory(loc.path)), before);
    }
    // 加密参数类型不对：声明了加密，照缺密钥拦下。
    for (final Object kdf in <Object>[
      'x',
      <Object?>[1],
      <String, Object?>{'salt': 5, 'check': 7},
    ]) {
      meta.writeAsStringSync(
        jsonEncode(<String, Object?>{...good, 'kdf': kdf}),
      );
      final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
        SrsRebuildLocation.folder(loc),
      ]).rebuild();
      expect(
        (r as SrsRebuildWaiting).blocked.single.reason,
        SrsRebuildBlock.needsKey,
        reason: '$kdf ${r.blocked}',
      );
    }
    expect(leaked(loc, '猫'), isFalse);
  });

  test('本机记着的加密参数坏了：说不清该信哪把钥匙，停下并说明，什么都不写', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    final SrsLocationKey key = await passphrase(a);
    await a.sync2Command(SrsKernelOp.locationSeal, <String, Object?>{
      'location': loc.locationId,
      'now': t,
      'kdf': <String, Object?>{...key.kdf.toJson(), 'check': 7},
    });
    await expectLater(
      srsLocationSealed(a, loc.locationId),
      throwsFormatException,
    );
    await expectStopped(a, loc);
    expect(filesUnder(Directory(loc.path)), isEmpty);
  });

  test('位置上放着坏的清单：当没有，不崩；本机照样能重建', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final SrsCollectionRef own = (await srsRebuildState(a)).own;
    String signed(Object? body) => jsonEncode(<String, Object?>{
      'v': 1,
      'body': jsonEncode(body),
      'key': '00',
      'sig': '00',
    });
    int i = 0;
    for (final String content in <String>[
      '',
      '{',
      '[]',
      '7',
      jsonEncode(<String, Object?>{'body': 1, 'key': 2, 'sig': 3}),
      jsonEncode(<String, Object?>{'body': '{', 'key': '', 'sig': ''}),
      signed(<Object?>[]),
      signed(<String, Object?>{'collection': 5, 'dir': 6, 'supersedes': 7}),
      // 形状都对、签名是假的：取代的正是本机这份库。
      'forged',
    ]) {
      final String dir = '${kSrsRebuiltDirPrefix}bad${i++}';
      final Directory d = Directory(p.join(loc.path, kSrsRebuiltNamespace, dir))
        ..createSync(recursive: true);
      File(p.join(d.path, kSrsRebuildManifestName)).writeAsStringSync(
        content != 'forged'
            ? content
            : signed(<String, Object?>{
                'collection': dir.substring(kSrsRebuiltDirPrefix.length),
                'dir': dir,
                'supersedes': srsCollectionRefsJson(<SrsCollectionRef>[own]),
              }),
      );
    }
    expect(
      await srsFindRebuild(
        LocalDirectoryAssetStore(Directory(loc.path)),
        a,
        await srsRebuildState(a),
      ),
      isNull,
    );
    expect(
      await job(a, <SrsRebuildLocation>[
        SrsRebuildLocation.folder(loc),
      ]).rebuild(),
      isA<SrsRebuildSwitched>(),
    );
    expect(await notes(a), 1);
  });

  test('重建完成之后密钥没了：平时同步也不往新目录写明文', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    final SrsLocationKey key = await passphrase(a);
    await syncOnce(a, loc, key: key);
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc, key: key.enabled()),
    ]).rebuild();
    expect(r, isA<SrsRebuildSwitched>(), reason: '$r');
    // 换到一个从没同步过重建库的位置目录：meta 也没有，只剩本机的记忆。
    Directory(
      p.join(loc.path, kSrsRebuiltNamespace),
    ).deleteSync(recursive: true);
    await addNote(a, '泄漏');
    final SrsFolderSyncReport s = await srsSyncFolderLocation(
      location: loc,
      store: a,
    );
    expect(s.crypto?.error, isNotNull);
    expect(leaked(loc, '泄漏'), isFalse);
  });

  test('别的库在这里只剩密封的段、或有内容却没有 meta：都不当明文', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc, key: await passphrase(a));
    final Directory v4 = srsFolderNewRoot(
      loc,
      (await srsRebuildState(a)).own.dir,
    );
    final LocalDirectoryAssetStore store = LocalDirectoryAssetStore(
      Directory(loc.path),
    );
    final File meta = File(p.join(v4.path, 'meta.json'));
    final Map<String, Object?> m =
        jsonDecode(meta.readAsStringSync()) as Map<String, Object?>;
    expect((await srsSiblingSeal(store)).kdf, isNotNull);
    meta.writeAsStringSync(jsonEncode(m..remove('kdf')));
    expect((await srsSiblingSeal(store)).sealed, isTrue);
    await expectNeedsKey(b, loc);
    meta.deleteSync();
    expect((await srsSiblingSeal(store)).sealed, isTrue);
    for (final File f
        in v4.listSync(recursive: true).whereType<File>().toList()) {
      if (f.path.endsWith('.bin')) f.writeAsBytesSync(<int>[1, 2, 3]);
    }
    final ({bool sealed, SrsKdf? kdf, String? unreadable}) r =
        await srsSiblingSeal(store);
    expect(r.sealed, isFalse);
    expect(r.unreadable, isNotNull);
    expect(
      ((await job(b, <SrsRebuildLocation>[
                SrsRebuildLocation.folder(loc),
              ]).rebuild())
              as SrsRebuildWaiting)
          .blocked
          .single
          .reason,
      SrsRebuildBlock.notVerified,
    );
    v4.deleteSync(recursive: true);
    expect((await srsSiblingSeal(store)).unreadable, isNotNull);
  });

  test('媒体清单说明不了加不加密：只有它和明文段照常，认不出的文件仍拦下', () async {
    final SrsMemoryLocationStore root = SrsMemoryLocationStore();
    Uint8List file(String magic) =>
        Uint8List.fromList(<int>[...latin1.encode(magic), 1, 0, 0, 0]);
    await root.put('meta.json', utf8.encode('{"v":4}'));
    await root.put('devices/d1/seg-000000000001-a.bin', file('FSG4'));
    await root.put('devices/d1/mf-000000000001-b.bin', file('FMF4'));
    expect((await srsRootSeal(root)).seal, SrsRootSeal.plain);
    await root.put('devices/d1/mf-000000000002-c.bin', file('XXXX'));
    expect((await srsRootSeal(root)).seal, SrsRootSeal.unknown);
  });

  test('明文位置照常：别的库都看得清', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final ({bool sealed, SrsKdf? kdf, String? unreadable}) r =
        await srsSiblingSeal(LocalDirectoryAssetStore(Directory(loc.path)));
    expect(r, (sealed: false, kdf: null, unreadable: null));
  });

  test('重建之后新加一个位置、旧库在那里是加密的而本机没见过：不建明文根', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation shared = folder('shared', media: false);
    final SrsFolderLocation other = folder('other', media: false);
    await syncOnce(b, shared);
    await syncOnce(a, shared);
    await syncOnce(b, shared);
    await syncOnce(a, other, key: await passphrase(a));
    final SrsRebuildOutcome r = await job(b, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(shared),
    ]).rebuild();
    expect(r, isA<SrsRebuildSwitched>(), reason: '$r');
    final SrsFolderSyncReport s = await srsSyncFolderLocation(
      location: other,
      store: b,
    );
    expect(s.crypto?.error, kSrsSync2NeedsKey);
    expect(s.crypto?.kdf, isNotNull);
    expect(leaked(other, '猫'), isFalse);
  });

  test('卡片引用、哪里都没有原文的媒体：照样切换，报出缺哪几个', () async {
    final SrsDbStore a = await device('a');
    final Directory media = dirOf('media-a');
    final File gone = File(p.join(media.path, 'gone.png'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    await addNote(a, '猫', picture: 'gone.png');
    final SrsFolderLocation loc = folder('cloud');
    await syncOnce(a, loc, mediaRoot: media);
    gone.deleteSync();
    final Directory v4 = srsFolderNewRoot(
      loc,
      (await srsRebuildState(a)).own.dir,
    );
    Directory(p.join(v4.path, kSrsMediaFolder)).deleteSync(recursive: true);
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ], mediaRoot: media).rebuild();
    expect((r as SrsRebuildSwitched).missingMedia, <String>['gone.png']);
  });

  test('过大的清单不读：后端不报大小时按真的收到的字节判', () async {
    final Directory d = dirOf('cloud');
    final _NoSizeStore store = _NoSizeStore(d);
    const String c = '0193a1b2-0000-7000-8000-0000000000aa';
    const String dir = '$kSrsRebuiltDirPrefix$c';
    File(p.join(d.path, kSrsRebuiltNamespace, dir, kSrsRebuildManifestName))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          ...SrsRebuildManifest.fileJson((
            body: jsonEncode(
              const SrsRebuildManifest(
                collection: c,
                dir: dir,
                supersedes: <SrsCollectionRef>[(collection: 'x', dir: 'x')],
              ).toJson(),
            ),
            key: '00',
            sig: '00',
          )),
          'padding': 'x' * (kSrsLocationJsonMaxBytes + 1),
        }),
      );
    expect(await srsListRebuilds(store), isEmpty);
  });

  test('删掉保留的旧库；删之前的彻底清除能一并清掉旧库里的', () async {
    final SrsDbStore a = await device('a');
    final String secret = await addNote(a, '猫');
    await addNote(a, '犬');
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    expect((r as SrsRebuildSwitched).missingMedia, isEmpty);
    expect(
      (await srsPurgeNotesNow(a, <String>[
        secret,
      ], kept: SrsPurgeKept.leave)).keptLibraries,
      1,
    );
    expect(
      (await srsPurgeNotesNow(a, <String>[
        secret,
      ], kept: SrsPurgeKept.clear)).keptLibraries,
      0,
    );
    expect(await a.purgeAllLookups(kept: SrsPurgeKept.leave), (
      cleared: 0,
      keptLibraries: 1,
    ));
    expect(await a.purgeAllLookups(kept: SrsPurgeKept.clear), (
      cleared: 0,
      keptLibraries: 0,
    ));
    final SrsRebuildState s = await srsRebuildState(a);
    expect(s.retained.single.notes, 1);
    expect(s.retained.single.revertable, isTrue);
    expect(
      await srsDiscardRetained(a, srsRebuildTargetOf(a), <String>[r.retained]),
      1,
    );
    expect((await srsRebuildState(a)).retained, isEmpty);
  });

  test('加密的位置：新目录同样加密，没有密钥不做', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final Directory media = dirOf('media-a');
    File(p.join(media.path, 'cat.png')).writeAsBytesSync(<int>[9, 8, 7]);
    await addNote(a, '犬', picture: 'cat.png');
    final SrsFolderLocation loc = folder('cloud');
    final SrsLocationKey enable = await srsDeriveLocationKey(
      a,
      'pass',
      pendingEnable: true,
    );
    await syncOnce(a, loc, mediaRoot: media, key: enable);
    final SrsLocationKey key = SrsLocationKey(
      keyHex: enable.keyHex,
      kdf: enable.kdf,
    );
    final SrsRebuildOutcome no = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ], mediaRoot: media).rebuild();
    expect(
      (no as SrsRebuildWaiting).blocked.single.reason,
      SrsRebuildBlock.needsKey,
    );
    final SrsRebuildOutcome r = await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc, key: key),
    ], mediaRoot: media).rebuild();
    expect(r, isA<SrsRebuildSwitched>(), reason: '$r');
    final Map<String, String> files = filesUnder(
      Directory(p.join(loc.path, kSrsRebuiltNamespace)),
    );
    expect(
      files.keys.where(
        (String f) => p.split(f).contains(kSrsSealedMediaFolder),
      ),
      hasLength(1),
    );
    expect(files.values, isNot(contains(srsMediaSha256(<int>[9, 8, 7]))));
    await syncOnce(a, loc, mediaRoot: media, key: key);
  });

  test('换回旧库之后：自己签的清单不再请他回去，照样能再重建', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    final SyncAssetStore store = LocalDirectoryAssetStore(Directory(loc.path));
    await syncOnce(a, loc);
    final String old = await collection(a);
    Future<SrsRebuildSwitched> rebuild() async =>
        await job(a, <SrsRebuildLocation>[
              SrsRebuildLocation.folder(loc),
            ]).rebuild()
            as SrsRebuildSwitched;
    final SrsRebuildSwitched first = await rebuild();
    await srsRevertRebuild(a, srsRebuildTargetOf(a), old);
    expect(await collection(a), old);
    await syncOnce(a, loc);
    expect(await srsFindRebuild(store, a, await srsRebuildState(a)), isNull);
    // 删掉那份新库也不等于又想要它。
    await srsDiscardRetained(a, srsRebuildTargetOf(a), <String>[
      first.manifest.collection,
    ]);
    expect(await srsFindRebuild(store, a, await srsRebuildState(a)), isNull);
    final SrsRebuildSwitched second = await rebuild();
    expect(second.manifest.collection, isNot(first.manifest.collection));
    expect(<String>[
      for (final SrsCollectionRef r in second.manifest.supersedes) r.collection,
    ], containsAll(<String>[old, first.manifest.collection]));
  });

  test('保留的重建库里有清除没见过的新内容：报条数，看过才换回去，只换不清；同步之后再看过才清', () async {
    for (final bool clear in <bool>[false, true]) {
      final SrsFolderLocation at = folder('cloud-$clear', media: false);
      final SrsDbStore a = await device('a$clear');
      final SrsDbStore b = await device('b$clear');
      final String note = await addNote(a, '猫');
      for (final SrsDbStore s in <SrsDbStore>[a, b, a, b]) {
        await syncOnce(s, at);
      }
      await a.sync2Trust(b.sync2Device!, trust: true);
      final String old = await collection(a);
      final SrsRebuildSwitched done =
          await job(a, <SrsRebuildLocation>[
                SrsRebuildLocation.folder(at),
              ]).rebuild()
              as SrsRebuildSwitched;
      t += 1000;
      await a.updateNote(
        note,
        fieldsById: <String, String>{
          srsLapisFieldId(a.profileUid, 'Expression'): '猫が新しい',
        },
      );
      await srsRevertRebuild(a, srsRebuildTargetOf(a), old);
      // 还在旧库里的 b 清掉它，同步过来。
      t += 1000;
      final int left = await b.sync2PurgeMany(SrsEntityKind.note, <String>[
        note,
      ], kept: SrsPurgeKept.leave);
      expect(left, 0, reason: 'b 没换过库，没有保留的旧库');
      for (final SrsDbStore s in <SrsDbStore>[b, a, b, a]) {
        await syncOnce(s, at);
      }
      final SrsRetainedLibrary kept = (await srsRebuildState(
        a,
      )).retained.single;
      expect(kept.pending, greaterThan(0));
      final SrsRebuildTarget here = srsRebuildTargetOf(a);
      await expectLater(
        srsRevertRebuild(a, here, done.manifest.collection),
        throwsA(isA<SrsRebuildPending>()),
      );
      expect(await collection(a), old);
      await srsRevertRebuild(a, here, kept.collection, reviewed: kept.review);
      final SrsRebuildState seen = await srsRebuildState(a);
      expect(seen.pending, kept.pending);
      expect(seen.review, isNotNull);
      final SrsRebuildTarget now = srsRebuildTargetOf(a);
      // 位置打不开（或一个都没有）：什么都不清，照旧等着。
      for (final List<SrsRebuildLocation> none in <List<SrsRebuildLocation>>[
        <SrsRebuildLocation>[],
        <SrsRebuildLocation>[
          SrsRebuildLocation(
            id: at.locationId,
            media: false,
            open: () async => throw const SocketException('offline'),
          ),
        ],
      ]) {
        await expectLater(
          job(a, none).clearPending(reviewed: seen.review),
          throwsA(isA<SrsRebuildUnsynced>()),
        );
        expect((await srsRebuildState(a)).review, seen.review);
      }
      if (!clear) {
        await expectLater(
          srsKeepPending(a, now, reviewed: 'other'),
          throwsA(isA<SrsRebuildPending>()),
        );
        expect(
          await srsKeepPending(a, now, reviewed: seen.review!),
          seen.pending,
        );
      } else {
        final SrsLibraryRebuild j = job(a, <SrsRebuildLocation>[
          SrsRebuildLocation.folder(at),
        ]);
        String? review;
        await expectLater(
          j.clearPending(),
          throwsA(
            isA<SrsRebuildPending>().having(
              (SrsRebuildPending e) => review = e.review,
              'review',
              isNotNull,
            ),
          ),
        );
        expect(await j.clearPending(reviewed: review), seen.pending);
      }
      expect((await srsRebuildState(a)).pending, 0);
      expect(await collection(a), done.manifest.collection);
    }
  });

  test('收到一半点「接着做」：接着收那一份，不另建一份', () async {
    final SrsDbStore a = await device('a');
    final SrsDbStore b = await device('b');
    await addNote(a, '猫');
    final SrsFolderLocation loc = folder('cloud', media: false);
    for (final SrsDbStore s in <SrsDbStore>[a, b, a, b]) {
      await syncOnce(s, loc);
    }
    final SrsRebuildSwitched done =
        await job(a, <SrsRebuildLocation>[
              SrsRebuildLocation.folder(loc),
            ]).rebuild()
            as SrsRebuildSwitched;
    final LocalDirectoryAssetStore store = LocalDirectoryAssetStore(
      Directory(loc.path),
    );
    final SrsRebuildManifest m = (await srsFindRebuild(
      store,
      b,
      await srsRebuildState(b),
    ))!;
    // 传不上去：停在一半。
    final SrsRebuildOutcome stopped = await job(b, <SrsRebuildLocation>[
      over(loc, _FlakyStore(Directory(loc.path), 0)),
    ]).receive(m);
    expect(stopped, isA<SrsRebuildWaiting>());
    final SrsRebuildState half = await srsRebuildState(b);
    expect(half.receiving, isTrue);
    expect(half.offer!.collection, done.manifest.collection);
    final SrsRebuildOutcome r = await job(b, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    expect(r, isA<SrsRebuildSwitched>());
    expect(await collection(b), done.manifest.collection);
  });

  test('一份重建之前导出的备份：导回现在的库报得出原因', () async {
    final SrsDbStore a = await device('a');
    await addNote(a, '猫');
    final File backup = File(p.join(tmp.path, 'old.fushisrs'));
    await srsExportFushiSrs(a, backup);
    final SrsFolderLocation loc = folder('cloud', media: false);
    await syncOnce(a, loc);
    await job(a, <SrsRebuildLocation>[
      SrsRebuildLocation.folder(loc),
    ]).rebuild();
    await expectLater(
      srsImportFushiSrs(a, backup, confirmForeign: (_) async => true),
      throwsA(isA<SrsReplacedLibraryException>()),
    );
    expect(await notes(a), 1);
  });

  group('发现与关联', () {
    SrsRebuildManifest m(String c, List<String> replaces) => SrsRebuildManifest(
      collection: c,
      dir: '$kSrsRebuiltDirPrefix$c',
      supersedes: <SrsCollectionRef>[
        for (final String r in replaces) (collection: r, dir: r),
      ],
    );
    String? pick(
      List<SrsRebuildManifest> found,
      SrsCollectionRef own, [
      Map<String, String> replaced = const <String, String>{},
    ]) => srsPickRebuild(found, own: own, ownReplaced: replaced)?.collection;

    test('只跟取代了本机这份库的，跟最新一代', () {
      const SrsCollectionRef own = (collection: 'old', dir: 'old');
      expect(
        pick(<SrsRebuildManifest>[
          m('a', <String>['x']),
        ], own),
        isNull,
      );
      expect(
        pick(<SrsRebuildManifest>[
          m('a', <String>['old']),
          m('b', <String>['old', 'a']),
        ], own),
        'b',
      );
      expect(
        pick(<SrsRebuildManifest>[
          m('b', <String>['old']),
          m('a', <String>['old']),
        ], own),
        'a',
      );
    });

    test('同时重建的两份：大的跟小的，小的不动；离开过的不再回去', () {
      final List<SrsRebuildManifest> found = <SrsRebuildManifest>[
        m('a', <String>['old']),
        m('b', <String>['old']),
      ];
      const SrsCollectionRef a = (collection: 'a', dir: 'r1-a');
      const SrsCollectionRef b = (collection: 'b', dir: 'r1-b');
      expect(pick(found, b, <String, String>{'old': 'b'}), 'a');
      expect(pick(found, a, <String, String>{'old': 'a'}), isNull);
      expect(pick(found, a, <String, String>{'old': 'b', 'b': 'a'}), isNull);
    });

    test('清单对不上目录名 / 自己取代自己都不认', () {
      Map<String, Object?> file(SrsRebuildManifest m) =>
          SrsRebuildManifest.fileJson((
            body: jsonEncode(m.toJson()),
            key: 'k',
            sig: 's',
          ));
      final Map<String, Object?> j = file(m('a', <String>['old']));
      expect(SrsRebuildManifest.parse(j, 'r1-a').collection, 'a');
      expect(() => SrsRebuildManifest.parse(j, 'r1-b'), throwsFormatException);
      expect(
        () => SrsRebuildManifest.parse(file(m('a', <String>['a'])), 'r1-a'),
        throwsFormatException,
      );
    });

    SrsProfileLinkDecision decide(
      List<SrsRemoteProfile> remote, {
      String own = 'mine',
      bool hasNotes = false,
    }) => srsDecideProfileLink(
      localUid: own,
      localName: 'Default',
      deviceId: 'me',
      localHasNotes: hasNotes,
      localProfileCount: 1,
      remote: remote,
      ownCollection: 'c-$own',
    );
    SrsRemoteProfile remote(
      String dir, {
      SrsRebuildManifest? rebuild,
      String name = 'Default',
    }) => SrsRemoteProfile(
      uid: dir,
      writers: <String>['v2:$dir'],
      names: <String>{name},
      hasNotes: true,
      collection: rebuild?.collection ?? dir,
      rebuild: rebuild,
    );

    test('空设备：清单说取代了别的候选时，全部候选交给用户选，不自动采用', () {
      List<String> offered(SrsProfileLinkDecision d) => <String>[
        for (final SrsRemoteProfile r in (d as SrsProfileLinkChoose).candidates)
          r.uid,
      ];
      expect(
        offered(
          decide(<SrsRemoteProfile>[
            remote('old'),
            remote('r1-a', rebuild: m('a', <String>['old'])),
          ]),
        ),
        <String>['old', 'r1-a'],
      );
      // 假清单配上与本机同名的说明文件：真库名字不同也照样在候选里。
      expect(
        offered(
          decide(<SrsRemoteProfile>[
            remote('old', name: '日本語'),
            remote('r1-a', rebuild: m('a', <String>['old'])),
          ]),
        ),
        <String>['old', 'r1-a'],
      );
      // 没有取代谁在这里的：答案唯一，照旧自动采用。
      expect(
        (decide(<SrsRemoteProfile>[
                  remote('r1-a', rebuild: m('a', <String>['gone'])),
                ])
                as SrsProfileLinkAdopt)
            .uid,
        'r1-a',
      );
    });

    test('还没切换的重建库（没有清单）不是候选；两代之间不并入', () {
      expect(
        decide(<SrsRemoteProfile>[remote('r1-a')]),
        isA<SrsProfileLinkKeep>(),
      );
      expect(
        decide(<SrsRemoteProfile>[
          remote('r1-a', rebuild: m('a', <String>['other'])),
        ], hasNotes: true),
        isA<SrsProfileLinkKeep>(),
      );
      expect(
        decide(<SrsRemoteProfile>[remote('old')], own: 'r1-z', hasNotes: true),
        isA<SrsProfileLinkKeep>(),
      );
    });
  });
}
