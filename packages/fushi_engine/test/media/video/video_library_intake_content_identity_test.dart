// 用户手动选的单个视频按内容认身份（[VideoContentIdentity]）与选择器临时副本
// （[TransientVideoCopy]）的入库规则。
//
// 起因：iOS 导入模式与安卓降级时选择器交来的是每次路径都不同的临时副本，按路径认身份
// 时「又选了同一个文件」永远认不出，每选一次就多一行。
//
// 钉子：
// - 路径认不出、库里有同一份内容（整文件哈希相同）且文件还在 → 复用那一行，临时副本
//   不收进持久目录、落库后删掉；
// - 同大小不同内容 → 新建，行上存的是收进持久目录后的路径，指纹记在新路径上；
// - 同一份内容的旧行文件已不在 → 改指到收进持久目录后的副本，进度留在原 uid；
// - 同一份内容的旧行所在存储不在线（SD 卡没装上 / 盘没插）→ 不认、不改指，另建；
//   与「在线而文件不在 → 改指」「文件还在 → 复用」三态一起钉住；
// - 旧行只记了采样指纹（后台还没升级到整文件哈希）→ 两边各整份算一次再认；
// - 旧行存的就是易失的选择器路径（iOS 导入模式 `tmp/<文件名>`，同名每次同一路径）时
//   重选同一份内容：改指到持久副本，不当「多余副本」删掉；内容对不上时不认那一行；
// - 来源扫描的路径身份不按内容合并：同一份内容放两处是两行；
// - 内容身份只给本机文件，远端引用拿它直接报错。
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

File _write(String path, List<int> bytes) => File(path)
  ..createSync(recursive: true)
  ..writeAsBytesSync(bytes);

/// 纯 Dart 的整文件哈希（生产实现走原生库，单测里不装）。
Future<VideoContentFingerprint?> _dartFullHash(String path) async {
  final File file = File(path);
  if (!await file.exists()) return null;
  final FileStat stat = await file.stat();
  return VideoContentFingerprint(
    sizeBytes: stat.size,
    modifiedAtMs: stat.modified.millisecondsSinceEpoch,
    value: 'sha256:${sha256.convert(await file.readAsBytes())}',
  );
}

/// 一个所在存储卷不在线的绝对路径：Windows 取一个不存在的盘符，POSIX 取安卓 SD 卡
/// 挂载容器下一个不存在的卷号（卷根判据 `videoStorageVolumeRoot`）。
String _offlineVolumePath() {
  if (Platform.isWindows) {
    for (int c = 'Z'.codeUnitAt(0); c >= 'D'.codeUnitAt(0); c--) {
      final String drive = '${String.fromCharCode(c)}:\\';
      if (!Directory(drive).existsSync()) {
        return '${drive}Movies\\movie.mkv';
      }
    }
    fail('no free drive letter to stand for an offline volume');
  }
  const String path = '/storage/FUSHI-0FF1/Movies/movie.mkv';
  expect(Directory('/storage/FUSHI-0FF1').existsSync(), isFalse);
  return path;
}

/// 行上存的路径在本机的形态（测试库没有登记受管根，全是外部路径）。
String _local(StoredPath? path) => rootRegistry.localPathOrEmpty(path);

void main() {
  late FushiDatabase db;
  late Directory temp;
  late Directory copies;

  VideoLibraryIntake intake() => VideoLibraryIntake(
    db,
    contentProbe: VideoContentProbe(fullOf: _dartFullHash),
  );

  LocalVideoFileAdmission admission(
    String path, {
    VideoIdentity identity = const VideoContentIdentity(),
    TransientVideoCopy? transientCopy,
  }) => LocalVideoFileAdmission(
    path: path,
    identity: identity,
    transientCopy: transientCopy,
    prepare: videoRowDraft(
      VideoRowDraft(title: p.basenameWithoutExtension(path)),
    ),
  );

  /// 模拟导入对话框的 `adoptPickedVideoCopy`：按 uid 挪进持久目录，记下被调了几次。
  final List<String> adoptedUids = <String>[];
  TransientVideoCopy pickedCopy(String path) => TransientVideoCopy(
    adopt: (String uid) async {
      adoptedUids.add(uid);
      final String target = p.join(
        copies.path,
        uid.replaceAll('/', '_'),
        p.basename(path),
      );
      Directory(p.dirname(target)).createSync(recursive: true);
      return (await File(path).rename(target)).path;
    },
  );

  Future<VideoAdmitted> admitOne(LocalVideoFileAdmission item) async =>
      (await intake().admitLocalFiles(
        <LocalVideoFileAdmission>[item],
        atomicity: VideoAdmissionAtomicity.allOrNothing,
      )).single.admittedOrThrow;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = await Directory.systemTemp.createTemp('fushi-video-content-id-');
    copies = Directory(p.join(temp.path, 'picked_copies'))..createSync();
    adoptedUids.clear();
  });

  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  test('又选了同一个文件（路径不同的临时副本）：复用已在库的行，副本删掉、不收进持久目录', () async {
    final List<int> bytes = List<int>.generate(4096, (int i) => i % 251);
    final String first = _write(
      p.join(temp.path, 'cache', 'pick1', 'ep01.mkv'),
      bytes,
    ).path;
    final VideoAdmitted created = await admitOne(
      admission(first, transientCopy: pickedCopy(first)),
    );
    expect(created.kind, VideoAdmissionKind.created);
    final String stored = _local(
      (await db.getVideoBookByBookUid(created.bookUid))!.videoPath,
    );
    expect(p.isWithin(copies.path, stored), isTrue);
    expect(File(first).existsSync(), isFalse);

    final String second = _write(
      p.join(temp.path, 'cache', 'pick2', 'ep01.mkv'),
      bytes,
    ).path;
    final VideoAdmitted again = await admitOne(
      admission(second, transientCopy: pickedCopy(second)),
    );

    expect(again.kind, VideoAdmissionKind.reused);
    expect(again.bookUid, created.bookUid);
    expect(again.videoPath, stored, reason: '调用方之后要碰的是行上那份文件');
    expect(await db.allVideoBooks(), hasLength(1));
    expect(adoptedUids, <String>[created.bookUid]);
    expect(File(second).existsSync(), isFalse, reason: '多余的临时副本要删掉');
    expect(File(stored).existsSync(), isTrue);
  });

  test('同大小不同内容：新建一行，行上存持久目录里的路径，指纹记在那里', () async {
    final String existing = _write(
      p.join(temp.path, 'lib', 'ep01.mkv'),
      List<int>.filled(4096, 1),
    ).path;
    final VideoAdmitted first = await admitOne(admission(existing));

    final String picked = _write(
      p.join(temp.path, 'cache', 'pick', 'ep01.mkv'),
      List<int>.filled(4096, 2),
    ).path;
    final VideoAdmitted other = await admitOne(
      admission(picked, transientCopy: pickedCopy(picked)),
    );

    expect(other.kind, VideoAdmissionKind.created);
    expect(other.bookUid, isNot(first.bookUid));
    final VideoBookRow row = (await db.getVideoBookByBookUid(other.bookUid))!;
    expect(p.isWithin(copies.path, _local(row.videoPath)), isTrue);
    expect(adoptedUids, <String>[other.bookUid]);
    final VideoContentFingerprintRow? fp = (await db
        .allVideoContentFingerprints())[other.bookUid];
    expect(fp, isNotNull);
    expect(fp!.fileSizeBytes, 4096);
  });

  test('同一份内容的旧行文件已不在：改指到收进持久目录的副本，进度留在原 uid', () async {
    final List<int> bytes = List<int>.generate(2048, (int i) => (i * 7) % 256);
    final String gone = _write(
      p.join(temp.path, 'old', 'movie.mkv'),
      bytes,
    ).path;
    final VideoAdmitted created = await admitOne(admission(gone));
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(created.bookUid), positionMs: 9000, at: 1);
    File(gone).deleteSync();

    final String picked = _write(
      p.join(temp.path, 'cache', 'pick', 'renamed.mkv'),
      bytes,
    ).path;
    final VideoAdmitted moved = await admitOne(
      admission(picked, transientCopy: pickedCopy(picked)),
    );

    expect(moved.kind, VideoAdmissionKind.moved);
    expect(moved.bookUid, created.bookUid);
    final List<VideoBookRow> rows = await db.allVideoBooks();
    expect(rows, hasLength(1));
    expect(p.isWithin(copies.path, _local(rows.single.videoPath)), isTrue);
    expect(rows.single.lastPositionMs, 9000);
    expect(adoptedUids, <String>[created.bookUid]);
  });

  group('同一份内容的旧行文件三态（判据 videoRowFilePresence）', () {
    final List<int> bytes = List<int>.generate(3072, (int i) => (i * 11) % 256);

    /// 在库里放一行记着 [bytes] 整文件 SHA-256 指纹的行，再把它的路径改到 [rowPath]。
    Future<String> seedRow(String rowPath) async {
      final String real = _write(
        p.join(temp.path, 'seed', 'movie.mkv'),
        bytes,
      ).path;
      final VideoAdmitted created = await admitOne(admission(real));
      final VideoContentFingerprintRow fp = (await db
          .allVideoContentFingerprints())[created.bookUid]!;
      expect(isFullVideoContentHash(fp.fingerprint), isTrue);
      await (db.update(db.videoBooks)
            ..where(($VideoBooksTable t) => t.bookUid.equals(created.bookUid)))
          .write(
            VideoBooksCompanion(
              videoPath: Value<StoredPath?>(rootRegistry.toStored(rowPath)),
            ),
          );
      if (rowPath != real) File(real).deleteSync();
      return created.bookUid;
    }

    Future<VideoAdmitted> pickSameContent() async {
      final String picked = _write(
        p.join(temp.path, 'cache', 'pick', 'movie.mkv'),
        bytes,
      ).path;
      return admitOne(admission(picked, transientCopy: pickedCopy(picked)));
    }

    test('存储不在线（SD 卡没装上 / 盘没插）：不认、不改指，另建一行', () async {
      final String offline = _offlineVolumePath();
      final String uid = await seedRow(offline);

      final VideoAdmitted picked = await pickSameContent();

      expect(picked.kind, VideoAdmissionKind.created);
      expect(picked.bookUid, isNot(uid));
      expect(
        _local((await db.getVideoBookByBookUid(uid))!.videoPath),
        offline,
        reason: '盘回来时旧行仍要指着它',
      );
      expect(await db.allVideoBooks(), hasLength(2));
    });

    test('存储在线、文件不在：改指到这次的文件', () async {
      final String gone = p.join(temp.path, 'old', 'movie.mkv');
      final String uid = await seedRow(gone);

      final VideoAdmitted picked = await pickSameContent();

      expect(picked.kind, VideoAdmissionKind.moved);
      expect(picked.bookUid, uid);
      final VideoBookRow row = (await db.getVideoBookByBookUid(uid))!;
      expect(p.isWithin(copies.path, _local(row.videoPath)), isTrue);
      expect(await db.allVideoBooks(), hasLength(1));
    });

    test('文件还在：复用那一行，旧路径不动', () async {
      final String kept = _write(
        p.join(temp.path, 'lib', 'movie.mkv'),
        bytes,
      ).path;
      final String uid = await seedRow(kept);

      final VideoAdmitted picked = await pickSameContent();

      expect(picked.kind, VideoAdmissionKind.reused);
      expect(picked.bookUid, uid);
      expect(_local((await db.getVideoBookByBookUid(uid))!.videoPath), kept);
      expect(await db.allVideoBooks(), hasLength(1));
    });
  });

  test('旧行只记了采样指纹：两边各整份算一次，相同才复用', () async {
    // ≥128 KiB 的文件入库记的是采样指纹（osh:）。
    final List<int> bytes = List<int>.generate(200 * 1024, (int i) => i % 253);
    final String existing = _write(
      p.join(temp.path, 'lib', 'big.mkv'),
      bytes,
    ).path;
    final VideoAdmitted created = await admitOne(admission(existing));
    final VideoContentFingerprintRow fp = (await db
        .allVideoContentFingerprints())[created.bookUid]!;
    expect(isFullVideoContentHash(fp.fingerprint), isFalse);

    final String same = _write(
      p.join(temp.path, 'cache', 'pick', 'big.mkv'),
      bytes,
    ).path;
    expect(
      (await admitOne(
        admission(same, transientCopy: pickedCopy(same)),
      )).bookUid,
      created.bookUid,
    );

    // 首尾 64 KiB 相同、中间不同：采样指纹撞上，整文件哈希不同 → 新建。
    final List<int> middle = List<int>.of(bytes)..[100 * 1024] ^= 0xff;
    final String lookalike = _write(
      p.join(temp.path, 'cache', 'pick2', 'big.mkv'),
      middle,
    ).path;
    final VideoAdmitted other = await admitOne(
      admission(lookalike, transientCopy: pickedCopy(lookalike)),
    );
    expect(other.kind, VideoAdmissionKind.created);
    expect(other.bookUid, isNot(created.bookUid));
  });

  test('旧行存的就是易失的选择器路径，重选同一文件（副本落回同一路径）：改指到持久副本，文件不删', () async {
    final List<int> bytes = List<int>.generate(4096, (int i) => i % 241);
    // iOS 导入模式：副本固定在 tmp/<文件名>；2026-11-09 前的导入把这个路径原样落了库。
    final String tmpPath = p.join(temp.path, 'tmp', 'foo.mkv');
    _write(tmpPath, bytes);
    final VideoAdmitted legacy = await admitOne(
      admission(tmpPath, identity: const VideoPathIdentity()),
    );
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(legacy.bookUid), positionMs: 4200, at: 1);

    // 再选同一个文件：选择器先删旧副本再把新副本挪到同一路径。
    File(tmpPath).deleteSync();
    _write(tmpPath, bytes);
    final VideoAdmitted again = await admitOne(
      admission(tmpPath, transientCopy: pickedCopy(tmpPath)),
    );

    expect(again.kind, VideoAdmissionKind.moved);
    expect(again.bookUid, legacy.bookUid);
    final VideoBookRow row = (await db.getVideoBookByBookUid(legacy.bookUid))!;
    expect(_local(row.videoPath), again.videoPath);
    expect(p.isWithin(copies.path, _local(row.videoPath)), isTrue);
    expect(
      File(_local(row.videoPath)).existsSync(),
      isTrue,
      reason: '行上的文件不能被当成多余副本删掉',
    );
    expect(row.lastPositionMs, 4200);
    expect(await db.allVideoBooks(), hasLength(1));
  });

  test('易失路径上换成了同名的另一个文件：不认那一行，另建', () async {
    final String tmpPath = p.join(temp.path, 'tmp', 'foo.mkv');
    _write(tmpPath, List<int>.filled(4096, 7));
    final VideoAdmitted legacy = await admitOne(
      admission(tmpPath, identity: const VideoPathIdentity()),
    );

    File(tmpPath).deleteSync();
    _write(tmpPath, List<int>.filled(8192, 9));
    final VideoAdmitted picked = await admitOne(
      admission(tmpPath, transientCopy: pickedCopy(tmpPath)),
    );

    expect(picked.kind, VideoAdmissionKind.created);
    expect(picked.bookUid, isNot(legacy.bookUid));
    expect(p.isWithin(copies.path, picked.videoPath), isTrue);
    expect(File(picked.videoPath).existsSync(), isTrue);
    expect(
      _local((await db.getVideoBookByBookUid(legacy.bookUid))!.videoPath),
      tmpPath,
      reason: '别的内容不改指旧行',
    );
  });

  test('来源扫描的路径身份不按内容合并：同一份内容放两处是两行', () async {
    final List<int> bytes = List<int>.filled(1024, 9);
    final String a = _write(p.join(temp.path, 'A', 'x.mkv'), bytes).path;
    final String b = _write(p.join(temp.path, 'B', 'y.mkv'), bytes).path;
    final List<VideoAdmissionOutcome> outcomes = await intake()
        .admitLocalFiles(<LocalVideoFileAdmission>[
          admission(a, identity: const VideoPathIdentity()),
          admission(b, identity: const VideoPathIdentity()),
        ]);
    expect(
      outcomes.map((VideoAdmissionOutcome o) => o.admittedOrThrow.kind),
      <VideoAdmissionKind>[
        VideoAdmissionKind.created,
        VideoAdmissionKind.created,
      ],
    );
    expect(await db.allVideoBooks(), hasLength(2));
  });

  test('内容身份只给本机文件：远端引用拿它报错', () async {
    final List<VideoAdmissionOutcome> outcomes = await intake()
        .admitRemoteReferences(<RemoteVideoReferenceAdmission>[
          RemoteVideoReferenceAdmission(
            path: 'https://example.invalid/a.m3u8',
            identity: const VideoContentIdentity(),
            prepare: videoRowDraft(const VideoRowDraft(title: 'a')),
          ),
        ]);
    expect(
      () => outcomes.single.admittedOrThrow,
      throwsA(isA<ArgumentError>()),
    );
  });
}
