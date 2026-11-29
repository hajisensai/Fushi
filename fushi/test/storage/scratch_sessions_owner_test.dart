import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/settings/storage_owners.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

/// 专属临时根下的进程会话在存储页上的样子（D5）：按会话拆开，在用的只读、不进一键清
/// 缓存；已死的可删，而且删的时候在锁里重新判一次死活。
void main() {
  late Directory tmp;
  late Directory scratch;
  late Directory docs;
  late Directory support;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('scratch_sessions_owner_');
    scratch = Directory(p.join(tmp.path, 'scratch'))..createSync();
    docs = Directory(p.join(tmp.path, 'docs'))..createSync();
    support = Directory(p.join(tmp.path, 'support'))..createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String relative, int bytes) => File(p.join(scratch.path, relative))
    ..createSync(recursive: true)
    ..writeAsBytesSync(List<int>.filled(bytes, 0));

  const String sessions = kScratchSessionsDirectoryName;

  StorageUsageService service() => StorageUsageService(
    documentsRoot: () async => docs,
    supportRoot: () async => support,
    cacheRoots: () async => <Directory>[scratch],
    documentsRootIsFushiOwned: () async => true,
    isolateRunner: <R>(R Function() computation) async => computation(),
  );

  ScratchSessionsOwner owner() => ScratchSessionsOwner(
    scratchRoot: () => scratch.path,
    run: <R>(R Function() computation) async => computation(),
  );

  StorageOwners owners() => StorageOwners(
    areaOwners: <StorageAreaOwner>[owner()],
    files: const StorageFilesOwner(),
  );

  Future<Map<String, StorageEntryUsage>> cacheEntries(
    StorageUsageService s,
  ) async => <String, StorageEntryUsage>{
    for (final StorageEntryUsage e in (await s.report(
      owners: owners(),
    )).category(StorageCategoryId.cache).entries)
      e.label: e,
  };

  test('按会话拆开：在用的只读，已死的可删；会话根不再作为一整项出现', () async {
    write('fushi_word_audio/a.mp3', 20);
    write('$sessions/$kUnclaimedScratchSessionName/f', 5);
    write('$sessions/p999999951/vol.cbz', 11);
    write('$sessions/p999999951.lock', 0);

    final StorageUsageService s = service();
    final StorageUsageReport report = await s.report(owners: owners());
    final Map<String, StorageEntryUsage> entries = <String, StorageEntryUsage>{
      for (final StorageEntryUsage e
          in report.category(StorageCategoryId.cache).entries)
        e.label: e,
    };
    expect(entries.keys.toSet(), <String>{
      'scratch/fushi_word_audio',
      '$sessions/$kUnclaimedScratchSessionName',
      '$sessions/p999999951',
    });
    expect(report.category(StorageCategoryId.cache).bytes, 36);

    final StorageEntryUsage shared =
        entries['$sessions/$kUnclaimedScratchSessionName']!;
    expect(shared.deletability, StorageEntryDeletability.no);
    expect(shared.bytes, 5);

    final StorageEntryUsage dead = entries['$sessions/p999999951']!;
    expect(dead.bytes, 11);
    // 可删，但不进一键清缓存（那条路径裸删路径、不看锁）。
    expect(dead.deletability, StorageEntryDeletability.confirm);
    expect(dead.wireKind, ScratchSessionsOwner.kWireKind);
    // 登记的固定名缓存照旧是纯缓存。
    expect(
      entries['scratch/fushi_word_audio']!.deletability,
      StorageEntryDeletability.cacheBulk,
    );
  });

  test('删已死的会话：目录与锁文件一起没，别的会话原样，报告跟着变', () async {
    write('$sessions/$kUnclaimedScratchSessionName/f', 5);
    write('$sessions/p999999952/vol.cbz', 11);
    write('$sessions/p999999952.lock', 0);
    final StorageUsageService s = service();
    final StorageEntryUsage dead = (await cacheEntries(
      s,
    ))['$sessions/p999999952']!;

    final StorageEntryDeleteOutcome outcome = await s.deleteEntry(dead);
    expect(outcome.failure, isNull);
    expect(
      Directory(p.join(scratch.path, sessions, 'p999999952')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(scratch.path, sessions, 'p999999952.lock')).existsSync(),
      isFalse,
    );
    expect(
      File(
        p.join(scratch.path, sessions, kUnclaimedScratchSessionName, 'f'),
      ).existsSync(),
      isTrue,
    );
    expect(
      (await s.report(
        owners: owners(),
        freshness: StorageUsageFreshness.reuse,
      )).category(StorageCategoryId.cache).bytes,
      5,
    );
  });

  test(
    '报告出来之后会话又被认领走了：删的时候在锁里重新判，不删',
    () async {
      write('$sessions/p999999953/vol.cbz', 11);
      write('$sessions/p999999953.lock', 0);
      final StorageUsageService s = service();
      final StorageEntryUsage dead = (await cacheEntries(
        s,
      ))['$sessions/p999999953']!;
      expect(dead.deletable, isTrue);

      // 同一个 pid 的新进程认领了这个会话。
      final RandomAccessFile holder = File(
        p.join(scratch.path, sessions, 'p999999953.lock'),
      ).openSync(mode: FileMode.write)..lockSync(FileLock.exclusive);
      try {
        final StorageEntryDeleteOutcome outcome = await s.deleteEntry(dead);
        expect(outcome.failure, isNotNull);
        expect(
          File(
            p.join(scratch.path, sessions, 'p999999953', 'vol.cbz'),
          ).existsSync(),
          isTrue,
        );
      } finally {
        holder.closeSync();
      }
    },
    // POSIX 的记录锁按进程记，同一个进程里演不出「别的进程持着锁」。
    testOn: 'windows',
  );
}
