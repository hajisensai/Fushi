import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/scratch_root.dart';
import 'package:fushi_core/src/utils/process_start_stamp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/dart_executable.dart';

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

  /// 造一个「别的进程留下的」会话：目录里一个文件 + 一个没人持着的进程锁文件。
  String deadSession(String name) {
    final Directory dir = Directory(p.join(sessionsRoot(), name))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'leftover.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(sessionsRoot(), '$name.lock')).createSync();
    return dir.path;
  }

  /// 会话 [name] 的锁文件（进程锁与认领中的临时名）的文件名。
  List<String> lockFilesOf(String name) => <String>[
    for (final FileSystemEntity e in Directory(sessionsRoot()).listSync())
      if (e is File &&
          p.basename(e.path).startsWith('$name.') &&
          (e.path.endsWith('.lock') || e.path.endsWith('.claim')))
        p.basename(e.path),
  ];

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
    test('会话名 = p<pid>-<启动时刻>，任何 isolate 里都一样', () async {
      final String name = scratchSessionName();
      expect(name, startsWith('p$pid-'));
      expect(name, scratchSessionName());
      expect(await Isolate.run(scratchSessionName), name);
    });

    test('/proc/self/stat 的 starttime：进程名里带空格和括号也取对', () {
      expect(
        parseProcStatStartTime(
          '1234 (a (b) c) S 1 1234 1234 0 -1 4194560 100 0 0 0 1 2 0 0 20 0 '
          '1 0 987654 12345678 300',
        ),
        987654,
      );
      expect(() => parseProcStatStartTime('garbage'), throwsFormatException);
    });

    test('认领之后：会话目录、一把进程锁，没有认领中的临时名', () {
      claimScratchSession();
      final Directory own = scratchSessionDirectory();
      expect(own.path, p.join(sessionsRoot(), scratchSessionName()));
      expect(own.existsSync(), isTrue);
      expect(lockFilesOf(scratchSessionName()), <String>[
        '${scratchSessionName()}.lock',
      ]);
      // 同一个进程再认领不会多挂一把。
      claimScratchSession();
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
    });

    test('进程锁按打开的文件对象记：本进程另开句柄试锁拿不到，试完也不会把锁放掉', () {
      claimScratchSession();
      final String lock = p.join(
        sessionsRoot(),
        '${scratchSessionName()}.lock',
      );
      for (int i = 0; i < 2; i++) {
        // dart:io 的 fcntl 记录锁做不到这两点：同一个进程再锁总是成功，关掉试锁的
        // 句柄还会把原来那把放掉。
        expect(tryLockProcessFile(lock, create: false), isNull);
      }
    });

    test('没认领就用会话目录：自己先认领，没有「没人持锁」的共用目录', () {
      final Directory own = scratchSessionDirectory();
      expect(own.path, p.join(sessionsRoot(), scratchSessionName()));
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
      scratchSessionDirectory();
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
      expect(
        Directory(sessionsRoot()).listSync().whereType<Directory>().map(
          (Directory d) => p.basename(d.path),
        ),
        <String>[scratchSessionName()],
      );
    });

    test('后台 isolate 用会话目录：同一个会话，本进程已经持锁就不另挂', () async {
      claimScratchSession();
      final String root = scratch.path;
      final String background = await Isolate.run(() {
        debugScratchRootOverride = Directory(root);
        return scratchSessionDirectory().path;
      });
      expect(background, scratchSessionDirectory().path);
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
    });

    test('测试换临时根（含设回 null）：旧根上的进程锁放掉、文件删掉，旧根删得掉', () {
      final Directory other = Directory(p.join(tmp.path, 'other'));
      debugScratchRootOverride = other;
      createScratchTempSync('job_');
      final String otherSessions = p.join(
        other.path,
        kScratchSessionsDirectoryName,
      );
      expect(
        Directory(
          otherSessions,
        ).listSync().where((FileSystemEntity e) => e.path.endsWith('.lock')),
        hasLength(1),
      );
      debugScratchRootOverride = scratch;
      expect(
        Directory(
          otherSessions,
        ).listSync().where((FileSystemEntity e) => e.path.endsWith('.lock')),
        isEmpty,
      );
      // 句柄已关：Windows 上整根删得掉。
      other.deleteSync(recursive: true);
      // 设回同一个根不放锁。
      claimScratchSession();
      debugScratchRootOverride = scratch;
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
      expect(
        tryLockProcessFile(
          p.join(sessionsRoot(), '${scratchSessionName()}.lock'),
          create: false,
        ),
        isNull,
      );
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

    test('判定：自己的在用；锁没人持着的、只剩目录的、只剩临时名的都已死', () {
      claimScratchSession();
      createScratchTempSync('job_');
      deadSession('p999999991-x');
      Directory(p.join(sessionsRoot(), 'p999999992-x')).createSync();
      File(p.join(sessionsRoot(), 'p999999993-x.abc.claim')).createSync();
      // 同一个 pid、不同启动时刻：上一个用过这个 pid 的进程，不是自己。
      deadSession('p$pid-old');

      final Map<String, ScratchSession> sessions = <String, ScratchSession>{
        for (final ScratchSession s in scratchSessionsSync(scratch)) s.name: s,
      };
      expect(sessions.keys.toSet(), <String>{
        scratchSessionName(),
        'p999999991-x',
        'p999999992-x',
        'p999999993-x',
        'p$pid-old',
      });
      expect(sessions[scratchSessionName()]!.inUse, isTrue);
      for (final String dead in <String>[
        'p999999991-x',
        'p999999992-x',
        'p999999993-x',
        'p$pid-old',
      ]) {
        expect(sessions[dead]!.inUse, isFalse, reason: dead);
      }
      expect(sessions['p999999991-x']!.paths, <String>[
        p.join(sessionsRoot(), 'p999999991-x'),
        p.join(sessionsRoot(), 'p999999991-x.lock'),
      ]);
      // 只看不删：试锁拿到的随手放掉，锁文件还在。
      expect(
        File(p.join(sessionsRoot(), 'p999999991-x.lock')).existsSync(),
        isTrue,
      );
    });

    test('回收只动已死的会话：目录与锁文件一起没，自己的原样', () {
      claimScratchSession();
      final Directory mine = createScratchTempSync('job_');
      final String dead = deadSession('p999999994-x');
      final String recycled = deadSession('p$pid-old');

      final List<String> failures = <String>[];
      expect(
        reclaimDeadScratchSessionsSync(scratch, failures: failures)..sort(),
        <String>[recycled, dead]..sort(),
      );
      expect(failures, isEmpty);
      expect(
        Directory(
          sessionsRoot(),
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        everyElement(startsWith(scratchSessionName())),
      );
      expect(mine.existsSync(), isTrue);
      expect(lockFilesOf(scratchSessionName()), hasLength(1));
      // 再跑一次什么都不剩。
      expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
    });

    test('only：只回收点名的那一个', () {
      final String a = deadSession('p999999995-x');
      final String b = deadSession('p999999996-x');
      expect(
        reclaimDeadScratchSessionsSync(scratch, only: <String>{'p999999995-x'}),
        <String>[a],
      );
      expect(Directory(b).existsSync(), isTrue);
    });

    test('锁或认领中的临时名有人持着就按在用算、不删（全平台：锁按文件对象记）', () {
      final String dir = deadSession('p999999997-x');
      File(p.join(sessionsRoot(), 'p999999998-x.k.claim')).createSync();
      final ProcessFileLock lock = tryLockProcessFile(
        p.join(sessionsRoot(), 'p999999997-x.lock'),
        create: false,
      )!;
      final ProcessFileLock claim = tryLockProcessFile(
        p.join(sessionsRoot(), 'p999999998-x.k.claim'),
        create: false,
      )!;
      try {
        expect(
          scratchSessionsSync(scratch).every((ScratchSession s) => s.inUse),
          isTrue,
        );
        expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
        expect(Directory(dir).existsSync(), isTrue);
      } finally {
        lock.release();
        claim.release();
      }
      // 放掉之后就是已死的。
      expect(reclaimDeadScratchSessionsSync(scratch), hasLength(2));
      expect(Directory(sessionsRoot()).listSync(), isEmpty);
    });

    test('还没有任何会话时是空表', () {
      expect(scratchSessionsSync(scratch), isEmpty);
      expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
    });

    group('别的进程（真的子进程，全平台）', () {
      Future<({Process process, String session})> spawn(String mode) async {
        final Process process = await Process.start(dartExecutable(), <String>[
          'test/support/scratch_session_child.dart',
          scratch.path,
          mode,
        ]);
        final Future<String> stderrText = process.stderr
            .transform(utf8.decoder)
            .join();
        final String session = await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(
              const Duration(minutes: 2),
              onTimeout: () async =>
                  throw StateError('子进程没报会话名：${await stderrText}'),
            );
        return (process: process, session: session);
      }

      Future<void> exitChild(Process process) async {
        await process.stdin.close();
        expect(await process.exitCode, 0);
      }

      for (final (String mode, String label) in <(String, String)>[
        ('claim', '根 isolate 认领了'),
        ('lazy', '没认领、直接用会话目录'),
        // 复审发现：认领它的 isolate 退出后，锁不能跟着没了（同一个进程还在往会话里写）。
        ('isolate', '认领发生在已经退出的后台 isolate 里'),
      ]) {
        test('$label的子进程：活着时在用、回收不动；退出后已死、回收掉', () async {
          final (:Process process, :String session) = await spawn(mode);
          final String dir = p.join(sessionsRoot(), session);
          try {
            expect(session, isNot(scratchSessionName()));
            expect(File(p.join(dir, 'work.bin')).existsSync(), isTrue);
            // 一个进程一把锁，不论几个 isolate 用过会话。
            expect(lockFilesOf(session), <String>['$session.lock']);
            expect(
              scratchSessionsSync(
                scratch,
              ).singleWhere((ScratchSession s) => s.name == session).inUse,
              isTrue,
            );
            expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
            expect(Directory(dir).existsSync(), isTrue);
          } finally {
            await exitChild(process);
          }
          // 进程一退出内核就放锁：没有假活会话。
          expect(
            scratchSessionsSync(
              scratch,
            ).singleWhere((ScratchSession s) => s.name == session).inUse,
            isFalse,
          );
          expect(reclaimDeadScratchSessionsSync(scratch), <String>[dir]);
          expect(Directory(sessionsRoot()).listSync(), isEmpty);
        }, timeout: const Timeout(Duration(minutes: 3)));
      }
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
