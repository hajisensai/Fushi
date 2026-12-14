// BUG（private-torrent-tracker-injection）：私有种子（BEP 27 info.private=1）
// 绝不能被追加外部 tracker——追加即把 PT 种子泄露到公网。判据只在原生
// `ht_add_trackers` 写一次；本文件用真实 DLL 验它：
//   * 私有 .torrent → 拒绝、tracker 列表不变；
//   * 公开 .torrent → 照常追加；
//   * 元数据未到的磁链 → 不先加（挂起），元数据到达后公开种子才补上。
//
// 库路径解析同冒烟测试：FUSHI_TORRENT_LIB 指向 DLL；缺库整组 skip。
// 数据面全本地确定性（LocalSeedRig），零外网。

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_torrent/fushi_torrent.dart';
import 'package:fushi_torrent/testing.dart';
import 'package:test/test.dart';

String? _resolveLibPath() {
  final String? env = Platform.environment['FUSHI_TORRENT_LIB'];
  if (env != null && env.isNotEmpty) {
    return File(env).existsSync() ? env : null;
  }
  return null;
}

Future<void> _pollUntil(
  bool Function() done, {
  required Duration timeout,
  required String what,
  void Function()? onTick,
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsed > timeout) fail('timeout waiting for $what');
    onTick?.call();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// 跳过 [bytes] 中从 [at] 开始的一个 bencode 值，返回它之后的偏移。
int _skipBencode(Uint8List bytes, int at) {
  final int c = bytes[at];
  if (c == 0x69) {
    // i<int>e
    int i = at + 1;
    while (bytes[i] != 0x65) {
      i++;
    }
    return i + 1;
  }
  if (c == 0x6c || c == 0x64) {
    // l...e / d...e
    int i = at + 1;
    while (bytes[i] != 0x65) {
      i = _skipBencode(bytes, i);
    }
    return i + 1;
  }
  // <len>:<bytes>
  int colon = at;
  while (bytes[colon] != 0x3a) {
    colon++;
  }
  final int len = int.parse(String.fromCharCodes(bytes.sublist(at, colon)));
  return colon + 1 + len;
}

/// 把 .torrent 的 info 字典改成私有（追加 `7:privatei1e`）。make_torrent 产出
/// 的 info 键是 length / name / piece length / pieces，`private` 按字典序排在
/// 最后，直接插在 info 字典的结束符前即保持规范序。infohash 随之改变。
Uint8List _makePrivate(Uint8List torrent) {
  const String infoKey = '4:info';
  final String ascii = String.fromCharCodes(torrent);
  final int keyAt = ascii.indexOf(infoKey);
  if (keyAt < 0) throw StateError('no info dict');
  final int infoStart = keyAt + infoKey.length;
  final int infoEnd = _skipBencode(torrent, infoStart); // 指向 'e' 之后
  final String body = String.fromCharCodes(torrent.sublist(infoStart, infoEnd));
  if (body.contains('7:private')) throw StateError('already private');
  return Uint8List.fromList(<int>[
    ...torrent.sublist(0, infoEnd - 1),
    ...'7:privatei1e'.codeUnits,
    ...torrent.sublist(infoEnd - 1),
  ]);
}

const String _publicTracker = 'udp://tracker.example.invalid:1337/announce';

void main() {
  final String? explicit = _resolveLibPath();

  EmbeddedTorrentEngine? tryOpen() {
    try {
      return EmbeddedTorrentEngine.open(libraryPath: explicit);
    } on ArgumentError {
      return null;
    }
  }

  final EmbeddedTorrentEngine? engine = tryOpen();
  final String? skip = engine == null
      ? 'fushi_torrent_ffi native lib not built'
      : null;

  late Directory tempDir;
  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('ft_private_trackers_');
  });
  tearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上 libtorrent 句柄可能晚一步释放；残留临时目录不影响结论。
    }
  });

  EmbeddedTorrentSession openSession() {
    final EmbeddedTorrentSession? s = EmbeddedTorrentSession.open(
      engine!,
      listenInterfaces: '127.0.0.1:0',
      enableDht: false,
    );
    if (s == null) throw StateError('cannot open session');
    addTearDown(s.close);
    return s;
  }

  List<String> trackerUrls(EmbeddedTorrentSession s, String id) =>
      (s.torrentTrackers(id) ?? const <FtTrackerInfo>[])
          .map((FtTrackerInfo t) => t.url)
          .toList();

  test(
    '私有 .torrent：追加 tracker 一律拒绝，列表不变，快照标 isPrivate',
    () async {
      final EmbeddedTorrentSession session = openSession();
      final LocalSeedRig rig = await LocalSeedRig.start(
        engine: engine!,
        workDir: tempDir,
        contentBytes: 64 * 1024,
      );
      addTearDown(rig.dispose);
      final File privateTorrent = File('${tempDir.path}/private.torrent')
        ..writeAsBytesSync(
          _makePrivate(File(rig.torrentPath).readAsBytesSync()),
        );
      final Directory saveDir = Directory('${tempDir.path}/dl')..createSync();
      final FtAddResult added = session.addTorrentFile(
        privateTorrent.path,
        savePath: saveDir.path,
      );
      expect(added.ok, isTrue, reason: '${added.error}');
      final String id = added.id!;
      expect(id, isNot(rig.infoHash), reason: '改 private 后 infohash 必变');

      expect(
        session.listTorrents().singleWhere((FtTorrentStatus t) => t.id == id),
        isA<FtTorrentStatus>()
            .having((FtTorrentStatus t) => t.hasMetadata, 'hasMetadata', isTrue)
            .having((FtTorrentStatus t) => t.isPrivate, 'isPrivate', isTrue),
      );
      final List<String> before = trackerUrls(session, id);

      expect(
        session.addTrackers(id, <String>[_publicTracker]),
        FtAddTrackersResult.privateTorrent,
      );
      expect(trackerUrls(session, id), before);
      expect(trackerUrls(session, id), isNot(contains(_publicTracker)));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    '公开 .torrent：照常追加（对照组，证明拒绝只针对私有）',
    () async {
      final EmbeddedTorrentSession session = openSession();
      final LocalSeedRig rig = await LocalSeedRig.start(
        engine: engine!,
        workDir: tempDir,
        contentBytes: 64 * 1024,
      );
      addTearDown(rig.dispose);
      final Directory saveDir = Directory('${tempDir.path}/dl')..createSync();
      final FtAddResult added = session.addTorrentFile(
        rig.torrentPath,
        savePath: saveDir.path,
      );
      expect(added.ok, isTrue);
      final String id = added.id!;
      expect(
        session.listTorrents().single.isPrivate,
        isFalse,
        reason: '公开种子不得被误判成私有',
      );
      expect(
        session.addTrackers(id, <String>[_publicTracker]),
        FtAddTrackersResult.added,
      );
      expect(trackerUrls(session, id), contains(_publicTracker));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    '元数据未到的磁链：不先加（挂起），元数据到达后公开种子才补上',
    () async {
      final LocalSeedRig rig = await LocalSeedRig.start(
        engine: engine!,
        workDir: tempDir,
        contentBytes: 256 * 1024,
      );
      addTearDown(rig.dispose);
      final EmbeddedTorrentSession leecher = openSession();
      final FtAddResult added = leecher.addMagnet(
        rig.magnetUri,
        savePath: '${tempDir.path}/dl',
      );
      expect(added.ok, isTrue, reason: '${added.error}');
      final String id = added.id!;
      expect(leecher.listTorrents().single.hasMetadata, isFalse);

      expect(
        leecher.addTrackers(id, <String>[_publicTracker]),
        FtAddTrackersResult.deferredUntilMetadata,
      );
      expect(
        trackerUrls(leecher, id),
        isNot(contains(_publicTracker)),
        reason: '尚不知是否私有时绝不能先加——加了就已 announce 出去',
      );

      await _pollUntil(
        () => leecher.listTorrents().single.hasMetadata,
        timeout: const Duration(seconds: 30),
        what: 'metadata from local seeder',
        onTick: () =>
            leecher.connectPeer(rig.infoHash, '127.0.0.1', rig.seederPort),
      );
      // listTorrents 会结算挂起的追加；元数据已到且非私有 → 补上。
      await _pollUntil(
        () => trackerUrls(leecher, id).contains(_publicTracker),
        timeout: const Duration(seconds: 10),
        what: 'deferred tracker to be appended',
        onTick: leecher.listTorrents,
      );
      expect(leecher.listTorrents().single.isPrivate, isFalse);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
