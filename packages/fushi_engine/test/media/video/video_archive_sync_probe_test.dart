/// 归档标记落到条目时怎么看原件（`video_archive_sync.dart`）：
///
/// - 网络盘零同步文件调用，等网络盘时不占同步状态锁（host 的两条并入路径都钉）；卷不答复按
///   「不知道」处理、不判；等的期间本机又做了决定，不覆盖它；
/// - 没有来源归属的条目按受管存储根 / 存储卷判，不拿 `/`（盘根）当根——安卓上它列不出来。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/media_path_probe.dart';
import 'package:fushi_engine/media/video/video_archive_sync.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/host_test_assembly.dart';

const String _uid = 'video/movie';

/// 假网络盘 [root]：同步文件调用记账并抛错；异步调用等 [gate] 放闸，再答真实文件系统的事实。
class _SlowMount {
  _SlowMount(this.root);

  final String root;
  final Completer<void> gate = Completer<void>();
  final Completer<void> asked = Completer<void>();
  final List<String> syncCalls = <String>[];

  bool owns(String path) => p.equals(path, root) || p.isWithin(root, path);

  Future<void> wait() {
    if (!asked.isCompleted) asked.complete();
    return gate.future;
  }

  Never sync(String what) {
    syncCalls.add(what);
    throw StateError('同步文件调用：$what');
  }

  Future<T> run<T>(Future<T> Function() body) {
    final Zone outer = Zone.current;
    return IOOverrides.runZoned<Future<T>>(
      body,
      createFile: (String path) {
        final File real = outer.run(() => File(path));
        return owns(path) ? _SlowFile(real, this) : real;
      },
      createDirectory: (String path) {
        final Directory real = outer.run(() => Directory(path));
        return owns(path) ? _SlowDirectory(real, this) : real;
      },
    );
  }
}

class _SlowFile implements File {
  _SlowFile(this._real, this._mount);

  final File _real;
  final _SlowMount _mount;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() async {
    await _mount.wait();
    return _real.exists();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      _mount.sync('File.${invocation.memberName} $path');
}

class _SlowDirectory implements Directory {
  _SlowDirectory(this._real, this._mount);

  final Directory _real;
  final _SlowMount _mount;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() async {
    await _mount.wait();
    return _real.exists();
  }

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _real.list(recursive: recursive, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      _mount.sync('Directory.${invocation.memberName} $path');
}

/// 列不出来的目录（安卓上的 `/`）。
class _UnlistableDirectory implements Directory {
  _UnlistableDirectory(this.path);

  @override
  final String path;

  Never _denied() => throw FileSystemException(
    'Directory listing failed',
    path,
    const OSError('Permission denied', 13),
  );

  @override
  bool existsSync() => true;

  @override
  Future<bool> exists() async => true;

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => _denied();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    _denied();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<T> _withUnlistableDriveRoot<T>(String under, Future<T> Function() body) {
  final Zone outer = Zone.current;
  final String root = p.rootPrefix(under);
  return IOOverrides.runZoned<Future<T>>(
    body,
    createDirectory: (String path) => p.equals(path, root)
        ? _UnlistableDirectory(path)
        : outer.run(() => Directory(path)),
  );
}

void main() {
  late Directory temp;
  late FushiDatabase db;

  setUp(() async {
    debugOverrideMediaPathExists(null);
    temp = await Directory.systemTemp.createTemp('fushi-archive-probe-');
  });

  tearDown(() async {
    await db.close();
    debugOverrideMediaPathExists(null);
    rootRegistry.reset();
    await temp.delete(recursive: true);
  });

  /// 本机有一条视频（原件 [file] 不在盘上，除非测试自己写），并收到了一条归档标记。
  Future<void> openWithMark(File file, {bool mark = true}) async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: _uid,
        title: 'movie',
        videoPath: rootRegistry.toStored(file.path),
      ),
    );
    if (!mark) return;
    await applyVideoArchiveMarkManifest(db, _mark());
  }

  Future<int?> archivedAt() async =>
      (await db.getVideoBookByBookUid(_uid))!.archivedAt;

  /// 假网络盘上的片库：里面还有别的文件，免得被当成空挂载点。
  File shareFile() {
    File(p.join(temp.path, 'share', 'other.mkv'))
      ..createSync(recursive: true)
      ..writeAsStringSync('o');
    return File(p.join(temp.path, 'share', 'movie.mkv'));
  }

  test('网络盘：零同步文件调用；等它答复时 isolate 照常处理别的事，答复后落标记', () async {
    final File file = shareFile();
    await openWithMark(file);
    final _SlowMount mount = _SlowMount(p.dirname(file.path));
    await mount.run(() async {
      final Future<int> settling = settleVideoArchiveMarks(db);
      await mount.asked.future.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      expect(await archivedAt(), isNull);
      mount.gate.complete();
      expect(await settling, 1);
    });
    expect(await archivedAt(), 42);
    expect(mount.syncCalls, isEmpty);
  });

  test('原盘在网络盘上：列码流同样零同步调用、不占住 isolate；没了就落标记', () async {
    final String root = p.join(temp.path, 'share', 'Movie');
    final File playlist = File(p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls'))
      ..createSync(recursive: true);
    Directory(p.join(root, 'BDMV', 'STREAM')).createSync();
    await openWithMark(playlist);
    final _SlowMount mount = _SlowMount(p.join(temp.path, 'share'));
    await mount.run(() async {
      final Future<int> settling = settleVideoArchiveMarks(db);
      await mount.asked.future.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      expect(await archivedAt(), isNull);
      mount.gate.complete();
      expect(await settling, 1);
    });
    expect(await archivedAt(), 42);
    expect(mount.syncCalls, isEmpty);
  });

  test('卷一直不答复：这一轮不判，恢复后下一轮照常落', () async {
    final File file = shareFile();
    await openWithMark(file);
    final Completer<bool> stat = Completer<bool>();
    debugOverrideMediaPathExists((String _) => stat.future);
    expect(await settleVideoArchiveMarks(db), 0);
    expect(await archivedAt(), isNull);
    stat.complete(false);
    await pumpEventQueue();
    expect(await settleVideoArchiveMarks(db), 1);
    expect(await archivedAt(), 42);
  });

  test('等网络盘期间本机又做了决定：不覆盖', () async {
    final File file = shareFile();
    await openWithMark(file);
    final _SlowMount mount = _SlowMount(p.dirname(file.path));
    await mount.run(() async {
      final Future<int> settling = settleVideoArchiveMarks(db);
      await mount.asked.future.timeout(const Duration(seconds: 1));
      await db.markVideoBooksArchived(<String>[_uid], 7);
      await db.clearVideoBooksArchived(<String>[_uid]);
      mount.gate.complete();
      expect(await settling, 0);
    });
    expect(await archivedAt(), isNull);
  });

  for (final (String name, Future<void> Function(LocalLibraryHostService) push)
      in <(String, Future<void> Function(LocalLibraryHostService))>[
        (
          '对象接口',
          (LocalLibraryHostService host) =>
              host.syncState.mergeVideoArchiveMarkManifest(_mark()),
        ),
        (
          'POST 报文体',
          (LocalLibraryHostService host) => host.syncState.mergeManifestBody(
            kVideoArchiveMarksManifestKind,
            utf8.encode(_mark().canonicalJson()),
          ),
        ),
      ]) {
    test('host 收标记（$name）：等网络盘时不占同步状态锁', () async {
      final File file = shareFile();
      await openWithMark(file, mark: false);
      int held = 0;
      int taken = 0;
      final LocalLibraryHostService host = partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: temp,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        runSyncStateExclusive: (Future<void> Function() body) async {
          held++;
          taken++;
          try {
            await body();
          } finally {
            held--;
          }
        },
      );
      final _SlowMount mount = _SlowMount(p.dirname(file.path));
      await mount.run(() async {
        final Future<void> pushing = push(host);
        await Future.any(<Future<void>>[mount.asked.future, pushing]);
        expect(mount.asked.isCompleted, isTrue);
        expect(taken, 1);
        expect(held, 0, reason: '探测在锁外：别的同步端点不跟着排队');
        mount.gate.complete();
        await pushing;
      });
      expect(await archivedAt(), 42);
      expect(mount.syncCalls, isEmpty);
    });
  }

  test('没有来源归属、在 app 自己的目录里：盘根列不出来也判得出原件没了', () async {
    final String documents = p.join(temp.path, 'documents');
    rootRegistry.registerRoots(
      StorageRootTable(
        <StorageRootId, String>{StorageRootId.documents: documents},
        managedAreas: ManagedAreaTable(const <ManagedArea>[
          ManagedArea(
            'remote_videos',
            StorageRootId.documents,
            'remote_videos',
          ),
        ]),
      ),
    );
    // 下载区里只有这一部，删掉后目录是空的：app 自己的目录不是挂载点，照样判得出。
    final File file = File(p.join(documents, 'remote_videos', 'movie.mkv'));
    file.parent.createSync(recursive: true);
    await openWithMark(file);
    await _withUnlistableDriveRoot(
      temp.path,
      () async => expect(await settleVideoArchiveMarks(db), 1),
    );
    expect(await archivedAt(), 42);
  });

  test('没有来源归属的外部路径：不要求列出 `/`', () async {
    final File file = shareFile();
    await openWithMark(file);
    await _withUnlistableDriveRoot(
      temp.path,
      () async => expect(await settleVideoArchiveMarks(db), 1),
    );
  }, testOn: 'posix');

  test('原件在哪块存储：来源根 > 受管根 / 别的来源根 > 存储卷', () {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    expect(videoOriginalStorage('/storage/1A2B-3C4D/Movies/a.mkv'), (
      root: '/storage/1A2B-3C4D',
      appOwned: false,
    ));
    expect(videoOriginalStorage('/storage/emulated/0/Movies/a.mkv'), (
      root: '/storage/emulated/0',
      appOwned: false,
    ));
    expect(videoOriginalStorage('Movies/a.mkv'), isNull);
    rootRegistry
      ..registerDatabaseRoots(
        const DatabaseDefinedRoots(sources: <int, String>{7: '/nas/anime'}),
      )
      ..registerRoots(
        StorageRootTable(const <StorageRootId, String>{
          StorageRootId.documents: '/data/user/0/app/files',
        }),
      );
    expect(videoOriginalStorage('/nas/anime/s1/a.mkv')!.root, '/nas/anime');
    expect(videoOriginalStorage('/data/user/0/app/files/x/a.mkv'), (
      root: '/data/user/0/app/files',
      appOwned: false,
    ));
  });

  test('目录探测：有东西 / 空 / 不在 / 列不出来；与卷上的文件同一个卡住标记', () async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    shareFile();
    final String share = p.join(temp.path, 'share');
    final Directory empty = Directory(p.join(temp.path, 'empty'))..createSync();
    expect(await probeMediaDirectory(share), MediaDirectoryState.populated);
    expect(await probeMediaDirectory(empty.path), MediaDirectoryState.empty);
    expect(
      await probeMediaDirectory(p.join(temp.path, 'none')),
      MediaDirectoryState.missing,
    );
    await _withUnlistableDriveRoot(
      temp.path,
      () async => expect(
        await probeMediaDirectory(p.rootPrefix(temp.path)),
        MediaDirectoryState.unavailable,
      ),
    );

    final Completer<bool> stat = Completer<bool>();
    debugOverrideMediaPathExists((String _) => stat.future);
    expect(
      await probeMediaPath(
        '/mnt/nas/a.mkv',
        timeout: const Duration(milliseconds: 1),
      ),
      MediaPathPresence.unavailable,
    );
    expect(
      await probeMediaDirectory('/mnt/nas'),
      MediaDirectoryState.unavailable,
      reason: '卷根目录与卷上的文件同一个卷键',
    );
    stat.complete(false);
  });
}

VideoArchiveMarkManifest _mark() => VideoArchiveMarkManifest(
  marks: <VideoArchiveMarkEntry>[
    VideoArchiveMarkEntry(
      key: _uid,
      archivedAtMs: 42,
      markedAtMs: DateTime.now().millisecondsSinceEpoch,
    ),
  ],
);
