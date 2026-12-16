import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'package:fushi_core/scratch_root.dart';
import 'package:fushi_core/src/utils/process_start_stamp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import 'support/compiled_script.dart';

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

  /// 本进程锁住的会话目录（[scratchSessionDirectory] 给的是它里面的工作子目录）。
  String ownSession() => p.join(sessionsRoot(), scratchSessionName());

  /// 会话 [session] 的工作子目录。
  String workOf(String session) => p.join(session, kProcessDirectoryWorkName);

  /// 造一个「别的进程留下的」会话：目录里一个文件，没人锁着；旁边一个旧布局留下的
  /// 锁文件（跟着会话一起删）。
  String deadSession(String name) {
    final Directory dir = Directory(p.join(sessionsRoot(), name))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'leftover.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(sessionsRoot(), '$name.lock')).createSync();
    return dir.path;
  }

  /// 会话 [name] 在会话根下的全部条目名（会话目录、认领中的临时名、残留）。
  List<String> entriesOf(String name) => <String>[
    for (final FileSystemEntity e in Directory(sessionsRoot()).listSync())
      if (p.basename(e.path) == name || p.basename(e.path).startsWith('$name.'))
        p.basename(e.path),
  ]..sort();

  /// [path] 这个目录此刻被锁着（试锁拿不到、目录又还在）；拿得到就随手放掉。
  bool lockedHere(String path) {
    final ProcessDirectoryLock? probe = tryLockProcessDirectory(path);
    if (probe != null) {
      probe.release();
      return false;
    }
    return Directory(path).existsSync();
  }

  group('Linux 上专属临时根的位置（不在多用户共享的 /tmp 里）', () {
    test('XDG_CACHE_HOME 优先，其次 ~/.cache，最后 XDG_RUNTIME_DIR', () {
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_CACHE_HOME': '/x/cache',
          'HOME': '/home/a',
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/x/cache/fushi_scratch',
      );
      expect(
        linuxScratchRootPath(const <String, String>{
          'HOME': '/home/a',
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/home/a/.cache/fushi_scratch',
      );
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_RUNTIME_DIR': '/run/user/1000',
        }),
        '/run/user/1000/fushi_scratch',
      );
    });

    test('相对路径的值无效（XDG 规范）', () {
      expect(
        linuxScratchRootPath(const <String, String>{
          'XDG_CACHE_HOME': 'relative/cache',
          'HOME': '/home/a',
        }),
        '/home/a/.cache/fushi_scratch',
      );
    });

    test('三个都没有就抛：不退回 /tmp 下别人可以抢建的固定名', () {
      expect(
        () => linuxScratchRootPath(const <String, String>{'HOME': ''}),
        throwsA(isA<FileSystemException>()),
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
      expect(await runIsolateWithRoots(scratchSessionName), name);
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

    test('认领之后：会话目录被本进程锁着，没有认领中的临时名', () {
      claimScratchSession();
      final Directory own = scratchSessionDirectory();
      expect(own.path, workOf(ownSession()));
      expect(own.existsSync(), isTrue);
      expect(lockedHere(ownSession()), isTrue);
      // 在途文件放在工作子目录里：它本身没人锁着（见下面 BUG-6007 的用例）。
      expect(lockedHere(own.path), isFalse);
      expect(entriesOf(scratchSessionName()), <String>[scratchSessionName()]);
      // 同一个进程再认领不会多挂一个。
      claimScratchSession();
      expect(entriesOf(scratchSessionName()), <String>[scratchSessionName()]);
    });

    test('目录锁按打开的文件对象记：本进程另开句柄试锁拿不到，试完也不会把锁放掉', () {
      claimScratchSession();
      final String own = p.join(sessionsRoot(), scratchSessionName());
      for (int i = 0; i < 2; i++) {
        // dart:io 的 fcntl 记录锁做不到这两点：同一个进程再锁总是成功，关掉试锁的
        // 句柄还会把原来那把放掉。
        expect(tryLockProcessDirectory(own), isNull);
      }
    });

    test('没认领就用会话目录：自己先认领，没有「没人持锁」的共用目录', () {
      final Directory own = scratchSessionDirectory();
      expect(own.path, workOf(ownSession()));
      expect(lockedHere(ownSession()), isTrue);
      scratchSessionDirectory();
      expect(
        Directory(
          sessionsRoot(),
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        <String>[scratchSessionName()],
      );
    });

    test('后台 isolate 用会话目录：同一个会话，本进程已经持锁就不另挂', () async {
      claimScratchSession();
      final String root = scratch.path;
      final String background = await runIsolateWithRoots(() {
        debugScratchRootOverride = Directory(root);
        return scratchSessionDirectory().path;
      });
      expect(background, scratchSessionDirectory().path);
      expect(entriesOf(scratchSessionName()), <String>[scratchSessionName()]);
      expect(lockedHere(p.dirname(background)), isTrue);
    });

    test('测试换临时根（含设回 null）：旧根上的锁放掉，旧根删得掉', () {
      final Directory other = Directory(p.join(tmp.path, 'other'));
      debugScratchRootOverride = other;
      createScratchTempSync('job_');
      final String otherSession = p.join(
        other.path,
        kScratchSessionsDirectoryName,
        scratchSessionName(),
      );
      expect(lockedHere(otherSession), isTrue);
      debugScratchRootOverride = scratch;
      expect(lockedHere(otherSession), isFalse);
      // 句柄已关：Windows 上整根删得掉。
      other.deleteSync(recursive: true);
      // 设回同一个根不放锁。
      claimScratchSession();
      debugScratchRootOverride = scratch;
      expect(lockedHere(p.join(sessionsRoot(), scratchSessionName())), isTrue);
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

    // 用例体里不判平台：dist_test 的排布器（tool/test_flow/dist_plan.dart）见到平台判断
    // 就把整个文件只排到那个平台上，POSIX 路径就没人跑了。按平台不同的断言拆成带
    // `testOn:` 的单条用例。
    test('第三方删会话目录：删掉后再取会重新认领、仍被锁着', () {
      claimScratchSession();
      final String own = ownSession();
      File(
        p.join(scratchSessionDirectory().path, 'inflight.bin'),
      ).writeAsBytesSync(<int>[1]);
      try {
        Directory(own).deleteSync(recursive: true);
      } on FileSystemException {
        // Windows：锁着的目录不共享删除（下一条用例单独钉住）。
      }
      expect(scratchSessionDirectory().path, workOf(own));
      expect(Directory(workOf(own)).existsSync(), isTrue);
      expect(lockedHere(own), isTrue);
      expect(entriesOf(scratchSessionName()), <String>[scratchSessionName()]);
    });

    test('Windows：锁着的会话目录删不掉', () {
      claimScratchSession();
      final String own = ownSession();
      expect(
        () => Directory(own).deleteSync(recursive: true),
        throwsA(isA<FileSystemException>()),
        reason: '锁着的目录不共享删除',
      );
      expect(Directory(own).existsSync(), isTrue);
    }, testOn: 'windows');

    test('POSIX：第三方能整个删掉会话目录（所以持有方要按锁身份核对）', () {
      claimScratchSession();
      final String own = ownSession();
      Directory(own).deleteSync(recursive: true);
      expect(Directory(own).existsSync(), isFalse);
    }, testOn: '!windows');

    // BUG-6007：在途文件以前直接放在锁住的会话目录里。Windows 上锁句柄带 DELETE、不共享
    // 删除，改名 / 拷入时系统按 FILE_ADD_FILE、只共享读写打开目标的父目录就撞上它报
    // errno 32——互联主机读 v4/meta.json（File.copy 进会话目录）、截帧封面发布（会话目录里
    // 改名）恒失败。
    test('在途文件的目录里拷入、改名、拷出都成（全平台）', () async {
      claimScratchSession();
      final Directory work = scratchSessionDirectory();
      final File source = File(p.join(tmp.path, 'meta.json'))
        ..writeAsStringSync('{"v":4}');
      final File copied = await source.copy(p.join(work.path, 'fushi_srs2_1'));
      final File renamed = await copied.rename(p.join(work.path, 'cover.jpg'));
      expect(await renamed.readAsString(), '{"v":4}');
      final File staged = File(p.join(tmp.path, 'staged.jpg'))
        ..writeAsStringSync('x');
      await staged.rename(p.join(work.path, 'moved.jpg'));
      await renamed.rename(p.join(tmp.path, 'published.jpg'));
      expect(File(p.join(tmp.path, 'published.jpg')).existsSync(), isTrue);
    });

    test('Windows：改名目标父目录那样的打开（FILE_ADD_FILE、只共享读写）撞锁住的会话目录，'
        '不撞在途文件的工作子目录', () {
      claimScratchSession();
      final Directory work = scratchSessionDirectory();
      expect(
        _openLikeRenameTarget(ownSession()),
        32,
        reason: '锁句柄带 DELETE 不共享删除：不共享删除的数据访问打开都撞（这就是在途文件不能直接放在这里的原因）',
      );
      expect(_openLikeRenameTarget(work.path), 0);
    }, testOn: 'windows');

    test('判定：自己的在用；没人锁着的目录、只剩临时名的、旧布局的残留文件都已死', () {
      claimScratchSession();
      createScratchTempSync('job_');
      deadSession('p999999991-x');
      Directory(p.join(sessionsRoot(), 'p999999992-x')).createSync();
      Directory(p.join(sessionsRoot(), 'p999999993-x.abc.claim')).createSync();
      File(p.join(sessionsRoot(), 'p999999990-x.lock')).createSync();
      // 同一个 pid、不同启动时刻：上一个用过这个 pid 的进程，不是自己。
      deadSession('p$pid-old');

      final Map<String, ScratchSession> sessions = <String, ScratchSession>{
        for (final ScratchSession s in scratchSessionsSync(scratch)) s.name: s,
      };
      expect(sessions.keys.toSet(), <String>{
        scratchSessionName(),
        'p999999990-x',
        'p999999991-x',
        'p999999992-x',
        'p999999993-x',
        'p$pid-old',
      });
      expect(sessions[scratchSessionName()]!.inUse, isTrue);
      for (final String dead in <String>[
        'p999999990-x',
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
      // 只看不删：试锁拿到的随手放掉，目录还在、也没人锁着。
      expect(lockedHere(p.join(sessionsRoot(), 'p999999991-x')), isFalse);
    });

    test('回收只动已死的会话：目录与残留一起没，自己的原样且仍锁着', () {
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
        <String>[scratchSessionName()],
      );
      expect(mine.existsSync(), isTrue);
      expect(lockedHere(ownSession()), isTrue);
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

    test('会话目录或认领中的临时名有人锁着就按在用算、不删（全平台：锁按文件对象记）', () {
      final String dir = deadSession('p999999997-x');
      final String claimDir = p.join(sessionsRoot(), 'p999999998-x.k.claim');
      Directory(claimDir).createSync();
      final ProcessDirectoryLock lock = tryLockProcessDirectory(dir)!;
      final ProcessDirectoryLock claim = tryLockProcessDirectory(claimDir)!;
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

    group('目录锁本身', () {
      test('认领：最终名字下的目录一出现就锁着；名字被占返回 null', () {
        final String parent = p.join(tmp.path, 'locks');
        final ProcessDirectoryLock lock = claimProcessDirectory(
          parent,
          'held',
        )!;
        try {
          expect(lock.lockedPath, p.join(parent, 'held'));
          expect(lockedHere(lock.lockedPath), isTrue);
          // 工作子目录随认领一起建好，没人锁着。
          expect(lock.workDirectory()!.path, workOf(lock.lockedPath));
          expect(lockedHere(workOf(lock.lockedPath)), isFalse);
          // 没有留下认领中的临时名。
          expect(
            Directory(
              parent,
            ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
            <String>['held'],
          );
          expect(claimProcessDirectory(parent, 'held'), isNull);
          File(p.join(parent, 'file')).createSync();
          expect(claimProcessDirectory(parent, 'file'), isNull);
        } finally {
          lock.release();
        }
        expect(lockedHere(p.join(parent, 'held')), isFalse);
      });

      test('不是目录、不在的路径试锁都是 null', () {
        final File file = File(p.join(tmp.path, 'plain'))..createSync();
        expect(tryLockProcessDirectory(file.path), isNull);
        expect(tryLockProcessDirectory(p.join(tmp.path, 'missing')), isNull);
      });

      test('持着锁删掉非空目录（Windows 走持锁句柄），删完锁也放了', () {
        final ProcessDirectoryLock lock = claimProcessDirectory(
          tmp.path,
          'doomed',
        )!;
        final String work = lock.workDirectory()!.path;
        Directory(p.join(work, 'a', 'b')).createSync(recursive: true);
        File(p.join(work, 'a', 'b', 'x.bin')).writeAsBytesSync(<int>[1]);
        File(p.join(work, 'y.bin')).writeAsBytesSync(<int>[2]);
        final String path = lock.lockedPath;
        lock.deleteAndRelease();
        expect(lock.held, isFalse);
        expect(Directory(path).existsSync(), isFalse);
      });
    });

    group('别的进程（真的子进程，全平台）', () {
      // 子进程脚本在 setUpAll 里编成 kernel 快照一次（见 support/compiled_script.dart）。
      final CompiledDartScript child = compiledDartScript(
        'test/support/scratch_session_child.dart',
      );
      Future<({Process process, String session, Stream<String> lines})> spawn(
        String mode,
      ) async {
        final Process process = await child.start(<String>[scratch.path, mode]);
        final Future<String> stderrText = process.stderr
            .transform(utf8.decoder)
            .join();
        final Stream<String> lines = process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .asBroadcastStream();
        final String session = await lines.first.timeout(
          const Duration(minutes: 2),
          onTimeout: () async =>
              throw StateError('子进程没报会话名：${await stderrText}'),
        );
        return (process: process, session: session, lines: lines);
      }

      Future<String> command(
        Process process,
        Stream<String> lines,
        String line,
      ) async {
        final Future<String> reply = lines.first.timeout(
          const Duration(minutes: 1),
        );
        process.stdin.writeln(line);
        await process.stdin.flush();
        return reply;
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
          final (:Process process, :String session, :Stream<String> lines) =
              await spawn(mode);
          final String dir = p.join(sessionsRoot(), session);
          try {
            expect(session, isNot(scratchSessionName()));
            expect(File(p.join(workOf(dir), 'work.bin')).existsSync(), isTrue);
            // 一个进程一个会话目录，不论几个 isolate 用过会话；没有残留的临时名。
            expect(entriesOf(session), <String>[session]);
            expect(lockedHere(dir), isTrue);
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

      // 复审发现：以前判活要靠锁文件的名字在盘上，第三方（Storage Sense、清理工具、
      // POSIX unlink、Android 清除缓存）删掉它，别的进程的清扫就把活会话整个删掉。
      test('第三方删活会话：别的进程的清扫不删它，持有方再用时仍是唯一的、锁着的会话', () async {
        final (:Process process, :String session, :Stream<String> lines) =
            await spawn('claim');
        final String dir = p.join(sessionsRoot(), session);
        try {
          // 第三方的删除：Windows 上删得掉里面的文件、删不掉锁着的目录；POSIX 上整个删掉。
          try {
            Directory(dir).deleteSync(recursive: true);
          } on FileSystemException {
            // Windows：目录本身被锁着。
          }
          // 别的进程（这里）的清扫：不回收活会话。
          expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
          // 持有方照常再用会话：同一个目录，仍被它锁着，只有一个会话、没有临时名残留。
          expect(
            await command(process, lines, 'touch again.bin'),
            'ok ${workOf(dir)}',
          );
          expect(File(p.join(workOf(dir), 'again.bin')).existsSync(), isTrue);
          expect(entriesOf(session), <String>[session]);
          expect(lockedHere(dir), isTrue);
          expect(reclaimDeadScratchSessionsSync(scratch), isEmpty);
          expect(File(p.join(workOf(dir), 'again.bin')).existsSync(), isTrue);
        } finally {
          await exitChild(process);
        }
        expect(reclaimDeadScratchSessionsSync(scratch), <String>[dir]);
      }, timeout: const Timeout(Duration(minutes: 3)));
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

/// Windows：按 `IopOpenLinkOrRenameTarget` 打开改名目标父目录的方式（`FILE_ADD_FILE |
/// SYNCHRONIZE`、只共享读写、`FILE_FLAG_BACKUP_SEMANTICS`）打开 [directory]；成功返回 0，
/// 失败返回 `GetLastError()`。
int _openLikeRenameTarget(String directory) {
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
  createFile = kernel32
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  final int Function() getLastError = kernel32
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');
  final int Function(int) closeHandle = kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  const int fileAddFile = 0x2;
  const int synchronize = 0x100000;
  const int shareReadWrite = 0x1 | 0x2;
  const int openExisting = 3;
  const int backupSemantics = 0x02000000;
  final Pointer<Utf16> name = directory.toNativeUtf16();
  try {
    final int handle = createFile(
      name,
      fileAddFile | synchronize,
      shareReadWrite,
      nullptr,
      openExisting,
      backupSemantics,
      0,
    );
    if (handle == -1) return getLastError();
    closeHandle(handle);
    return 0;
  } finally {
    malloc.free(name);
  }
}
