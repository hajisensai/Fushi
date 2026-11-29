import 'dart:io';

import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Directory scratch;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('scratch_root_test_');
    scratch = Directory(p.join(tmp.path, 'scratch'));
    debugScratchRootOverride = scratch;
  });
  tearDown(() {
    debugReleaseScratchSession();
    debugScratchRootOverride = null;
    tmp.deleteSync(recursive: true);
  });

  String sessionsRoot() => p.join(scratch.path, kScratchSessionsDirectoryName);

  /// 造一个「别的进程留下的」会话：目录里一个文件 + 锁文件（没人持锁）。
  String deadSession(String name) {
    final Directory dir = Directory(p.join(sessionsRoot(), name))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'leftover.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(sessionsRoot(), '$name.lock')).createSync();
    return dir.path;
  }

  group('Linux 上专属临时根的位置（不在多用户共享的 /tmp 里）', () {
    test('XDG_CACHE_HOME 优先，其次 ~/.cache，最后 XDG_RUNTIME_DIR', () {
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_CACHE_HOME': '/x/cache',
          'HOME': '/home/a',
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/x/cache/fushi/scratch',
      );
      expect(
        linuxScratchRootPath(const <String, String>{
          'HOME': '/home/a',
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/home/a/.cache/fushi/scratch',
      );
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/run/user/1000/fushi/scratch',
      );
    });

    test('相对路径的值无效（XDG 规范）', () {
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_CACHE_HOME': 'relative/cache',
          'HOME': '/home/a',
        }),
        '/home/a/.cache/fushi/scratch',
      );
    });

    test('三个都没有就抛：不退回 /tmp 下别人可以抢建的固定名', () {
      expect(
        () => linuxScratchRootPath(const <String, String>{'HOME': ''}),
        throwsStateError,
      );
    });
  });

  test('scratchRootDirectory 保证存在，被清掉之后再取会重建', () {
    final Directory root = scratchRootDirectory();
    expect(root.existsSync(), isTrue);
    root.deleteSync(recursive: true);
    expect(scratchRootDirectory().existsSync(), isTrue);
  });

  group('进程会话', () {
    test('没认领的进程用共用目录，认领之后用自己的 p<pid>', () {
      expect(
        scratchSessionDirectory().path,
        p.join(sessionsRoot(), kUnclaimedScratchSessionName),
      );
      claimScratchSession();
      final Directory own = scratchSessionDirectory();
      expect(own.path, p.join(sessionsRoot(), 'p$pid'));
      expect(own.existsSync(), isTrue);
      expect(File(p.join(sessionsRoot(), 'p$pid.lock')).existsSync(), isTrue);
    });

    test('一次性工作目录建在本进程的会话目录下', () async {
      claimScratchSession();
      final Directory a = await createScratchTemp('job_');
      final Directory b = createScratchTempSync('job_');
      for (final Directory d in <Directory>[a, b]) {
        expect(p.equals(d.parent.path, scratchSessionDirectory().path), isTrue);
        expect(p.basename(d.path), startsWith('job_'));
        expect(d.existsSync(), isTrue);
      }
      expect(a.path, isNot(b.path));
    });

    test('会话目录被清掉之后再取会重建', () {
      claimScratchSession();
      scratchSessionDirectory().deleteSync(recursive: true);
      expect(scratchSessionDirectory().existsSync(), isTrue);
    });

    test('判定在用：自己的、没有锁文件的；判定已死：锁拿得到的', () {
      claimScratchSession();
      createScratchTempSync('job_');
      scratchSessionDirectory(); // 自己的
      Directory(
        p.join(sessionsRoot(), kUnclaimedScratchSessionName),
      ).createSync();
      deadSession('p999999991');
      // 只剩锁文件（目录回收到一半）也是一个会话。
      File(p.join(sessionsRoot(), 'p999999992.lock')).createSync();

      final Map<String, ScratchSession> sessions = <String, ScratchSession>{
        for (final ScratchSession s in scratchSessionsSync(scratch)) s.name: s,
      };
      expect(sessions.keys.toSet(), <String>{
        'p$pid',
        kUnclaimedScratchSessionName,
        'p999999991',
        'p999999992',
      });
      expect(sessions['p$pid']!.inUse, isTrue);
      expect(sessions[kUnclaimedScratchSessionName]!.inUse, isTrue);
      expect(sessions[kUnclaimedScratchSessionName]!.lockFile, isNull);
      expect(sessions['p999999991']!.inUse, isFalse);
      expect(sessions['p999999991']!.paths, <String>[
        p.join(sessionsRoot(), 'p999999991'),
        p.join(sessionsRoot(), 'p999999991.lock'),
      ]);
      expect(sessions['p999999992']!.inUse, isFalse);
    });

    test(
      '别的句柄持着锁的会话按在用算',
      () {
        final String dir = deadSession('p999999993');
        final RandomAccessFile holder = File(
          p.join(sessionsRoot(), 'p999999993.lock'),
        ).openSync(mode: FileMode.write)..lockSync(FileLock.exclusive);
        try {
          final ScratchSession session = scratchSessionsSync(
            scratch,
          ).singleWhere((ScratchSession s) => s.name == 'p999999993');
          expect(session.inUse, isTrue);
          expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
          expect(Directory(dir).existsSync(), isTrue);
        } finally {
          holder.closeSync();
        }
      },
      // POSIX 的记录锁按进程记：同一个进程里再锁一次总是成功，这条只能在锁按句柄记的
      // Windows 上用一个进程演出来。
      testOn: 'windows',
    );

    test('回收只动已死的会话：目录与锁文件一起没，活着的与共用的原样', () {
      claimScratchSession();
      final Directory mine = createScratchTempSync('job_');
      final Directory shared = Directory(
        p.join(sessionsRoot(), kUnclaimedScratchSessionName, 'x'),
      )..createSync(recursive: true);
      final String dead = deadSession('p999999994');

      final List<String> failures = <String>[];
      expect(
        reclaimDeadScratchSessionsSync(scratch, failures: failures),
        <String>[dead],
      );
      expect(failures, isEmpty);
      expect(Directory(dead).existsSync(), isFalse);
      expect(
        File(p.join(sessionsRoot(), 'p999999994.lock')).existsSync(),
        isFalse,
      );
      expect(mine.existsSync(), isTrue);
      expect(shared.existsSync(), isTrue);
      expect(File(p.join(sessionsRoot(), 'p$pid.lock')).existsSync(), isTrue);
      // 再跑一次什么都不剩。
      expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
    });

    test('还没有任何会话时是空表', () {
      expect(scratchSessionsSync(scratch), isEmpty);
      expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
    });
  });

  group('旧共享临时目录里的残留', () {
    test('只认名字在清单里、且带 fushi / hibiki 字样的直接子项（目录与文件）', () {
      final Directory legacy = Directory(p.join(tmp.path, 'legacy'))
        ..createSync();
      final Directory root = Directory(
        p.join(legacy.path, kScratchRootDirectoryName),
      )..createSync();
      for (final String name in <String>[
        'fushi_word_audio',
        'hibiki_old',
        'import_staging',
        'fushi_unlisted',
      ]) {
        Directory(p.join(legacy.path, name)).createSync();
      }
      File(p.join(legacy.path, 'fushi_a_file'))
        ..createSync()
        ..writeAsStringSync('x');
      // 专属临时根里的同名目录是现役的。
      Directory(p.join(root.path, 'fushi_word_audio')).createSync();

      final List<FileSystemEntity> found = legacySharedTempLeftovers(
        legacyRoots: <Directory>[legacy, legacy],
        names: <String>[
          'fushi_word_audio',
          'hibiki_old',
          'import_staging',
          'fushi_a_file',
          'fushi_missing',
          kScratchRootDirectoryName,
        ],
        scratchRoot: root,
      );
      expect(
        <String>{for (final FileSystemEntity e in found) p.basename(e.path)},
        <String>{'fushi_word_audio', 'hibiki_old', 'fushi_a_file'},
      );
      expect(found.length, 3, reason: '同一个根给两遍不重复列');
      expect(
        found.singleWhere(
          (FileSystemEntity e) => p.basename(e.path) == 'fushi_a_file',
        ),
        isA<File>(),
      );
      expect(
        found.every(
          (FileSystemEntity e) => p.equals(e.parent.path, legacy.path),
        ),
        isTrue,
      );
    });

    test('专属临时根就是那个目录时（移动端 / 测试根）什么都不算残留', () {
      Directory(p.join(tmp.path, 'fushi_word_audio')).createSync();
      expect(
        legacySharedTempLeftovers(
          legacyRoots: <Directory>[tmp],
          names: <String>['fushi_word_audio'],
          scratchRoot: tmp,
        ),
        isEmpty,
      );
    });

    test(
      '符号链接不动（不是 Fushi 建的形状）',
      () {
        final Directory legacy = Directory(p.join(tmp.path, 'legacy'))
          ..createSync();
        final Directory target = Directory(p.join(tmp.path, 'elsewhere'))
          ..createSync();
        Link(p.join(legacy.path, 'fushi_word_audio')).createSync(target.path);
        expect(
          legacySharedTempLeftovers(
            legacyRoots: <Directory>[legacy],
            names: <String>['fushi_word_audio'],
            scratchRoot: scratch,
          ),
          isEmpty,
        );
      },
      // Windows 上建符号链接要开发者模式 / 管理员。
      testOn: '!windows',
    );
  });
}
