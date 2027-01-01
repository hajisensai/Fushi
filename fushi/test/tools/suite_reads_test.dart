@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_git.dart' show gitTold;
import '../../tool/test_flow/suite_reads.dart';
import '../helpers/sdk_dart_executable.dart';
import '../helpers/suite_checkout.dart';

/// 真起进程验证记录器（suite_reads.c / suite_reads.sh）：读、问、列、找不到、自建，
/// 子进程、清空环境的子进程与 git 都要看得见。看漏一个就是假绿。
void main() {
  late Directory tmp;
  late SuiteCheckout c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('suite_reads_test_');
    c = SuiteCheckout(tmp);
    for (final String f in <String>['suite_reads.sh', 'suite_reads.c']) {
      c.write(
        'fushi/tool/test_flow/$f',
        File('tool/test_flow/$f').readAsStringSync(),
      );
    }
    c.write('README.md', 'x');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A C program made of [body], which has `argc` and `argv`.
  String program(String body) {
    final String at = '${tmp.path}/bin_${body.hashCode}';
    File('$at.c').writeAsStringSync('''
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ipc.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wordexp.h>
extern char **environ;
int main(int argc, char **argv) {
$body
  return 0;
}
''');
    final ProcessResult r = Process.runSync('cc', <String>[
      '-O2',
      '-D_FORTIFY_SOURCE=2',
      '-o',
      at,
      '$at.c',
    ]);
    if (r.exitCode != 0) fail('${r.stderr}');
    return at;
  }

  /// What each of [scripts] looked at, in their order: one recorder (which is
  /// compiled) for all of them, a log for each.
  Future<List<SuiteReads>> recordEach(List<String> scripts) async {
    final SuiteReadsRecorder? r = await SuiteReadsRecorder.begin(
      c.path,
      dart: false,
    );
    if (r == null) {
      // A test that timed out runs on behind its tearDown.
      fail(
        tmp.existsSync()
            ? 'this machine cannot record (no C compiler?)'
            : 'this test is over already (timed out?): its checkout is gone',
      );
    }
    final String dir = r.environment['FUSHI_READS_DIR']!;
    String log(int i) => 'suite_${'$i'.padLeft(3, '0')}.reads';
    // Each is started from here: a recorded process hands its own log on to all
    // it starts.
    for (final (int i, String script) in scripts.indexed) {
      final ProcessResult ran = await Process.run(
        'bash',
        <String>['-c', script],
        workingDirectory: '${c.path}/fushi',
        environment: <String, String>{
          ...r.environment,
          // As a flutter_tester sets it for all it starts.
          'FUSHI_READS_LOG': '$dir/${log(i)}',
        },
      );
      expect(ran.exitCode, 0, reason: '$script: ${ran.stderr}');
    }
    for (int i = 0; i < scripts.length; i++) {
      expect(File('$dir/${log(i)}').existsSync(), isTrue, reason: scripts[i]);
    }
    // `collect` takes them in the order of their names.
    final List<SuiteReads> reads = splitSuiteReads(await r.finish()).reads;
    expect(reads, hasLength(scripts.length));
    return reads;
  }

  Future<SuiteReads> record(String script) async =>
      (await recordEach(<String>[script])).single;

  test('each kind of look', () async {
    final SuiteReads r = await record(
      'cat assets/one.txt; ls ../docs; test -e assets/none.txt; '
      'test -f assets/two.txt; mkdir build; echo x > build/out; true',
    );
    expect(r.lost, isEmpty);
    expect(r.of(SuiteLook.read), contains('fushi/assets/one.txt'));
    expect(r.of(SuiteLook.listed), contains('docs'));
    expect(r.of(SuiteLook.missing), contains('fushi/assets/none.txt'));
    expect(r.of(SuiteLook.asked), contains('fushi/assets/two.txt'));
    expect(
      r.of(SuiteLook.made),
      containsAll(<String>['fushi/build', 'fushi/build/out']),
    );
  });

  test(
    'a child of a child, and one started with an empty environment',
    () async {
      final SuiteReads r = await record(
        "bash -c 'bash -c \"cat assets/one.txt\"'; "
        'env -i /bin/cat assets/two.txt; ln -s ../docs/note.md link; cat link',
      );
      expect(r.lost, isEmpty);
      expect(
        r.of(SuiteLook.read),
        containsAll(<String>[
          'fushi/assets/one.txt',
          'fushi/assets/two.txt',
          'docs/note.md',
        ]),
      );
    },
  );

  test(
    'git on the checkout: its arguments; on another repository none',
    () async {
      expect(
        (await record('git ls-files > /dev/null')).git,
        contains(contains('ls-files')),
      );
      expect(
        (await record(
          'd=\$(mktemp -d); git init -q "\$d"; git -C "\$d" status > /dev/null; '
          'rm -rf "\$d"',
        )).git,
        isEmpty,
      );
    },
  );

  // `<link>/..` is beside what the link leads to, not beside the link.
  group('a link', () {
    setUp(() {
      c.write('a/in.txt', 'z');
      c.write('a/b/x', '1');
      Link('${tmp.path}_deep').createSync('${c.path}/a/b');
      Link('${tmp.path}_docs').createSync('${c.path}/docs');
      Link('${c.path}/fushi/dl').createSync('../docs');
    });
    tearDown(() {
      Link('${tmp.path}_deep').deleteSync();
      Link('${tmp.path}_docs').deleteSync();
    });

    test('outside the checkout, and .. behind it', () async {
      final SuiteReads r = await record('cat ${tmp.path}_deep/../in.txt');
      expect(r.lost, isEmpty);
      expect(r.of(SuiteLook.read), contains('a/in.txt'));
    });

    test('outside, to something that is not there', () async {
      final SuiteReads r = await record(
        'test -e ${tmp.path}_docs/none.md; '
        'cat ${tmp.path}_docs/gone/x.md 2> /dev/null; '
        'test -e ${tmp.path}_deep/../../later; true',
      );
      expect(r.lost, isEmpty);
      expect(
        r.of(SuiteLook.missing),
        containsAll(<String>['docs/none.md', 'docs/gone/x.md', 'later']),
      );
    });

    test('of the checkout: where it leads is an input as well', () async {
      final SuiteReads r = await record(
        'cat dl/note.md dl/../a/in.txt; ls dl/',
      );
      expect(r.lost, isEmpty);
      expect(r.of(SuiteLook.asked), contains('fushi/dl'));
      expect(
        r.of(SuiteLook.read),
        containsAll(<String>['docs/note.md', 'a/in.txt']),
      );
      expect(r.of(SuiteLook.listed), contains('docs'));
    });

    test('that leads nowhere, or in a circle', () async {
      Link('${c.path}/fushi/dead').createSync('../docs/dead.md');
      Link('${c.path}/fushi/round').createSync('round');
      final SuiteReads dead = await record('cat dead 2> /dev/null; true');
      expect(dead.of(SuiteLook.asked), contains('fushi/dead'));
      expect(dead.of(SuiteLook.missing), contains('docs/dead.md'));
      expect((await record('cat round 2> /dev/null; true')).lost, isNotEmpty);
    });

    test('for the Dart runtime too', () async {
      c.write(
        'fushi/look.dart',
        "import 'dart:io';\nvoid main() {\n"
            "  File('${tmp.path}_deep/../in.txt').readAsStringSync();\n"
            "  File('${tmp.path}_docs/none.md').existsSync();\n"
            "  Directory('dl').listSync();\n}\n",
      );
      final SuiteReads r = await record(
        '${Platform.resolvedExecutable.endsWith('flutter_tester') ? 'dart' : Platform.resolvedExecutable} look.dart',
      );
      expect(r.lost, isEmpty);
      expect(r.of(SuiteLook.read), contains('a/in.txt'));
      expect(r.of(SuiteLook.missing), contains('docs/none.md'));
      expect(r.of(SuiteLook.listed), contains('docs'));
    });
  });

  test('a file where a directory was wanted', () async {
    final SuiteReads r = await record(
      'cat assets/one.txt/x 2> /dev/null; ls assets/one.txt/ 2> /dev/null; true',
    );
    expect(r.of(SuiteLook.asked), contains('fushi/assets/one.txt'));
    expect(r.of(SuiteLook.missing), isEmpty);
  });

  test('a directory moved, a file taken away', () async {
    final SuiteReads r = await record(
      'mv assets/../../docs made; rm made/note.md',
    );
    expect(r.of(SuiteLook.whole), contains('docs'));
    expect(r.of(SuiteLook.made), contains('fushi/made'));
    expect(r.of(SuiteLook.asked), contains('fushi/made/note.md'));
  });

  // Whose it was, the order of the log says; what comes back is sorted.
  test('what was there before the suite made it anew', () async {
    c.write('fushi/made/x', '1');
    c.write('fushi/made/dir/y', '1');
    final SuiteReads r = await record(
      'cat made/x > /dev/null; rm made/x; echo 2 > made/x; '
      'cat made/dir/y > /dev/null; rm -r made/dir; mkdir made/dir; '
      'echo 2 > made/dir/y; '
      'mkdir made/own; echo 1 > made/own/z; cat made/own/z > /dev/null; '
      'rm made/own/z; echo 2 > made/own/z',
    );
    expect(r.lost, isEmpty);
    expect(
      r.of(SuiteLook.found),
      containsAll(<String>['fushi/made/x', 'fushi/made/dir/y']),
    );
    expect(
      r.of(SuiteLook.found).where((String p) => p.contains('own')),
      isEmpty,
    );
  });

  test('git with more in its environment than there is room for', () async {
    // The last name, which there was no room for, is one that nobody knows.
    final SuiteReads r = await record(
      'env \$(for i in \$(seq 100 249); do echo "GIT_CONFIG_KEY_\$i=x"; done) '
      'GIT_${'X' * 400}=1 git ls-files > /dev/null',
    );
    expect(r.git, isNotEmpty);
    expect(r.git.where((String a) => gitTold(a) != null), isEmpty);
  });

  /// What a Dart program records that `dart test` would be: the first process.
  Future<SuiteReads> recordDart(String main) async {
    final SuiteReadsRecorder r = (await SuiteReadsRecorder.begin(
      c.path,
      dart: true,
    ))!;
    c.write('fushi/root.dart', "import 'dart:io';\n$main");
    r.started();
    final ProcessResult ran = await Process.run(
      sdkDartExecutable(),
      <String>['root.dart'],
      workingDirectory: '${c.path}/fushi',
      // Without what this very run is recorded by: with its log set, the
      // program is no first process.
      includeParentEnvironment: false,
      environment: <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (!e.key.startsWith('FUSHI_READS_')) e.key: e.value,
        ...r.environment,
      },
    );
    expect(ran.exitCode, 0, reason: '${ran.stdout}${ran.stderr}');
    final SuiteReads all = SuiteReads();
    splitSuiteReads(await r.finish()).reads.forEach(all.addAll);
    expect(all.lost, isEmpty);
    return all;
  }

  // The compiler of a `dart test` reads the imports, which the key has. It is
  // told by what it is: a word among its arguments anybody's has.
  // ci/patches/flutter-sdk 0006 (BUG-7027): the test files of a run share one
  // kernel, and the process is told which of them it runs.
  test('which suite a flutter_tester of a shared kernel runs', () async {
    final String tester = '${tmp.path}/flutter_tester';
    File(
      program('  close(open("assets/one.txt", O_RDONLY));'),
    ).renameSync(tester);
    final Directory shared = Directory('${tmp.path}/shared')..createSync();
    final Directory alone = Directory('${tmp.path}/alone')..createSync();
    String of(String name) =>
        "import 'file://${c.path}/fushi/test/${name}_test.dart' as test;\n";
    File('${shared.path}/listener.dart').writeAsStringSync(
      "import 'listener_0.dart' as test_0;\n"
      "import 'listener_1.dart' as test_1;\n",
    );
    File('${shared.path}/listener_0.dart').writeAsStringSync(of('a'));
    File('${shared.path}/listener_1.dart').writeAsStringSync(of('b'));
    File('${alone.path}/listener.dart').writeAsStringSync(of('c'));

    Future<Iterable<String>> suites(Directory kernel, String? entry) async {
      final SuiteReadsRecorder r = (await SuiteReadsRecorder.begin(
        c.path,
        dart: false,
      ))!;
      final ProcessResult ran = await Process.run(
        tester,
        <String>['--non-interactive', '${kernel.path}/listener.dart.dill'],
        workingDirectory: '${c.path}/fushi',
        environment: <String, String>{
          ...r.environment,
          // This test's own process may be recorded: not a child of it.
          'FUSHI_READS_LOG': '',
          'FUSHI_FLUTTER_TEST_ENTRY': ?entry,
        },
      );
      expect(ran.exitCode, 0, reason: '${ran.stderr}');
      return splitSuiteReads(
        await r.finish(),
      ).reads.expand((SuiteReads s) => s.suites);
    }

    expect((await suites(shared, '0')).single, endsWith('test/a_test.dart'));
    expect((await suites(shared, '1')).single, endsWith('test/b_test.dart'));
    // A kernel of one test, started by a suite that has the variable itself.
    expect((await suites(alone, '1')).single, endsWith('test/c_test.dart'));
  });

  test('only the SDK\'s own frontend_server is left out', () async {
    final String sdk = File(
      sdkDartExecutable(),
    ).parent.parent.resolveSymbolicLinksSync();
    final String snapshot =
        '$sdk/bin/snapshots/frontend_server_aot.dart.snapshot';
    expect(File(snapshot).existsSync(), isTrue);
    final Directory out = Directory.systemTemp.createTempSync(
      'suite_reads_fe_',
    );
    addTearDown(() => out.deleteSync(recursive: true));
    // Named as the compiler is, and none.
    File('${out.path}/frontend_server_aot.dart.snapshot').writeAsStringSync(
      "import 'dart:io';\n"
      "void main() => File('../docs/by_copy.md').readAsStringSync();\n",
    );
    c.write('docs/by_copy.md', 'x');
    c.write('docs/by_grep.md', 'frontend_server');
    c.write('docs/by_eval.md', 'x');
    c.write('fushi/compiled.dart', 'void main() {}\n');
    final SuiteReads r = await recordDart('''
Future<void> main() async {
  Future<void> run(String p, List<String> a) async {
    final ProcessResult r = await Process.run(p, a);
    if (r.exitCode != 0) throw StateError('\$p \$a: \${r.stdout}\${r.stderr}');
  }

  await run('grep', <String>['-c', 'frontend_server', '../docs/by_grep.md']);
  await run('bash', <String>['-c', 'cat "\\\$1"', '$snapshot', '../docs/by_eval.md']);
  await run(r'${sdkDartExecutable()}', <String>['${out.path}/frontend_server_aot.dart.snapshot']);
  await run('$sdk/bin/dartaotruntime', <String>[
    '$snapshot', '--sdk-root', '$sdk/', '--platform=$sdk/lib/_internal/vm_platform.dill',
    '--output-dill=${out.path}/out.dill', 'compiled.dart',
  ]);
}
''');
    expect(File('${out.path}/out.dill').existsSync(), isTrue);
    expect(
      r.of(SuiteLook.read),
      containsAll(<String>[
        'fushi/root.dart',
        'docs/by_grep.md',
        'docs/by_eval.md',
        'docs/by_copy.md',
      ]),
    );
    expect(r.of(SuiteLook.read), isNot(contains('fushi/compiled.dart')));
  });

  test('entries of the C library that go another way', () async {
    final Map<String, void Function(SuiteReads)>
    of = <String, void Function(SuiteReads)>{
      'chdir("../docs"); fclose(fopen("note.md", "r"));': (SuiteReads r) {
        expect(r.of(SuiteLook.directory), contains('docs'));
        expect(r.of(SuiteLook.read), contains('docs/note.md'));
      },
      'return chdir("nowhere") == 0;': (SuiteReads r) =>
          expect(r.of(SuiteLook.missing), contains('fushi/nowhere')),
      'struct dirent **l; scandirat(AT_FDCWD, "../docs", &l, 0, 0);':
          (SuiteReads r) => expect(r.of(SuiteLook.listed), contains('docs')),
      'char b[4096]; if (!realpath("../docs/note.md", b)) return 1;':
          (SuiteReads r) =>
              expect(r.of(SuiteLook.asked), contains('docs/note.md')),
      'char b[99 * (argc + 1)]; '
              'if (readlink("none", b, 99 * argc) >= 0) return 1;':
          (SuiteReads r) =>
              expect(r.of(SuiteLook.missing), contains('fushi/none')),
      'if (ftok("../docs/note.md", 1) < 0) return 1;': (SuiteReads r) =>
          expect(r.of(SuiteLook.asked), contains('docs/note.md')),
      'int fd = syscall(SYS_openat, AT_FDCWD, "../docs/note.md", 0); '
          'if (fd < 0) return 1;': (SuiteReads r) =>
          expect(r.of(SuiteLook.read), contains('docs/note.md')),
      // openat2: by number, and by the name the C library has since 2.43.
      'unsigned long long how[3] = {0, 0, 0}; if (syscall(SYS_openat2, '
              'AT_FDCWD, "../docs/note.md", how, sizeof how) < 0) return 1;':
          (SuiteReads r) {
            expect(r.of(SuiteLook.read), contains('docs/note.md'));
            expect(r.lost, isEmpty);
          },
      'unsigned long long how[3] = {0, 0, 0}; '
              'int (*f)(int, const char *, void *, size_t) = '
              'dlsym(RTLD_DEFAULT, "openat2"); '
              'if (!f || f(AT_FDCWD, "none", how, sizeof how) >= 0) return 1;':
          (SuiteReads r) =>
              expect(r.of(SuiteLook.missing), contains('fushi/none')),
      for (final String lost in <String>[
        'wordexp_t w; wordexp("../docs/*", &w, 0);',
        'dlmopen(LM_ID_NEWLM, "libm.so.6", RTLD_NOW);',
        'syscall(SYS_chdir, "../docs");',
        // Beneath the directory it starts from (RESOLVE_BENEATH).
        'unsigned long long how[3] = {0, 0, 8}; '
            'syscall(SYS_openat2, AT_FDCWD, "root.dart", how, sizeof how);',
        'posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a); '
            'posix_spawn_file_actions_addopen(&a, 0, "../docs/note.md", 0, 0);',
        'posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a); '
            'posix_spawn_file_actions_addchdir_np(&a, "../docs");',
        'clearenv(); return system("cat ../docs/note.md > /dev/null");',
      ])
        lost: (SuiteReads r) => expect(r.lost, isNotEmpty),
    };
    // One program for all of them: compiling it and the recorder anew for every
    // entry took longer than a test may on a busy machine.
    final String at = program(
      <String>[
        'switch (atoi(argv[1])) {',
        for (final (int i, String body) in of.keys.indexed)
          'case $i: { $body } break;',
        '}',
      ].join('\n'),
    );
    final List<SuiteReads> reads = await recordEach(<String>[
      for (int i = 0; i < of.length; i++) '$at $i',
    ]);
    for (final (int i, MapEntry<String, void Function(SuiteReads)> e)
        in of.entries.indexed) {
      printOnFailure('${e.key}: lost ${reads[i].lost}');
      e.value(reads[i]);
    }
  });

  test('a program that makes its system calls itself', () async {
    // As Go's linker marks what it makes, linked against the C library or not.
    final String at = '${tmp.path}/go';
    File('$at.c').writeAsStringSync(
      '__attribute__((section(".note.go.buildid"), used, aligned(4))) '
      'static const struct { int n, d, t; char name[4], id[4]; } note = '
      '{4, 4, 4, "Go", "id"};\nint main(void) { return 0; }\n',
    );
    expect(Process.runSync('cc', <String>['-o', at, '$at.c']).exitCode, 0);
    expect((await record(at)).lost, isNotEmpty);
  });

  // What a new C library brings, or what was forgotten here.
  test('every function of the C library that takes a path is followed', () {
    const Map<String, String> others = <String, String>{
      'tempnam': 'a name nothing has',
      'getfsfile': '/etc/fstab, by a mount point',
      'getfsspec': '/etc/fstab, by a device',
      'la_objsearch': 'an auditor defines it',
      'fsopen': 'the name of a kind of file system',
      'iconv_open': 'a character set',
      'memfd_create': 'a name for no file',
      'shm_open': '/dev/shm',
      'shm_unlink': '/dev/shm',
      'mq_open': 'a queue of the kernel',
      'mq_unlink': 'a queue of the kernel',
      'sem_open': '/dev/shm',
      'sem_unlink': '/dev/shm',
      'glob_pattern_p': 'reads the text only',
      'fnmatch': 'reads the text only',
      // The C library's own users of these do not come through here either.
      '_IO_file_fopen': 'takes an open FILE',
    };
    // `__name` is the name of many things: users, hosts, variables, symbols.
    final RegExp notPaths = RegExp(
      r'^(get(pw|gr|sp|sg|host|net|proto|serv|rpc|alias)\w*|getaddrinfo|'
      r'(secure_|un)?(get|set)env|(set|get)(host|domain)name|setlogin|logwtmp|'
      r'dlv?sym|envz_\w+|f(get|set|remove)xattr|rexec(_af)?|la_\w+|'
      r'pthread_setname_np|getopt|(_*dc?n?gettext)|textdomain|bind_textdomain_codeset)$',
    );
    final String so = '${tmp.path}/reads.so';
    final ProcessResult built = Process.runSync('cc', <String>[
      '-shared',
      '-fPIC',
      '-o',
      so,
      'tool/test_flow/suite_reads.c',
      '-ldl',
      '-lpthread',
    ]);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    Set<String> symbols(String of) =>
        '${Process.runSync('nm', <String>['-D', '--defined-only', of]).stdout}'
            .split('\n')
            .where((String l) => l.isNotEmpty)
            .map((String l) => l.split(' ').last.split('@').first)
            .toSet();
    final Set<String> ours = symbols(so);
    final String headers = <String>[
      for (final String h
          in 'unistd stdio stdlib fcntl dirent ftw fts glob wordexp spawn dlfcn '
                  'link utime mntent utmp utmpx pwd grp shadow gshadow nl_types '
                  'iconv libintl locale fstab libgen aliases netdb semaphore '
                  'mqueue envz fnmatch sched pthread sys/acct sys/fanotify '
                  'sys/inotify sys/ipc sys/mman sys/mount sys/quota sys/socket '
                  'sys/stat sys/statfs sys/statvfs sys/swap sys/time sys/un '
                  'sys/vfs sys/wait sys/xattr sys/pidfd'
              .split(' '))
        '#if __has_include(<$h.h>)\n#include <$h.h>\n#endif',
    ].join('\n');
    File('${tmp.path}/all.c').writeAsStringSync('$headers\n');
    final String text =
        '${Process.runSync('cc', <String>['-D_GNU_SOURCE', '-E', '-P', '${tmp.path}/all.c']).stdout}'
            .replaceAll(RegExp(r'\s+'), ' ');
    final RegExp path = RegExp(
      r'const char ?\* ?(?:__restrict )?__\w*'
      r'(?:file|path|dir|from|to|old|new|name|pattern)\w*',
    );
    final Set<String> taking = <String>{
      for (final RegExpMatch m in RegExp(
        r'\b(\w+) ?\(((?:[^()]|\([^()]*\))*)\)[^;{}]*;',
      ).allMatches(text))
        if (path.hasMatch(m.group(2)!)) m.group(1)!,
    };
    expect(taking.length, greaterThan(100));
    expect(
      taking
          .where(
            (String f) =>
                !ours.contains(f) &&
                !others.containsKey(f) &&
                !notPaths.hasMatch(f),
          )
          .toList(),
      isEmpty,
    );
    // Its other names for them: `__open`, `__realpath_chk` ...
    final String libc =
        '${Process.runSync('bash', <String>['-c', 'ldd ${Platform.resolvedExecutable} | grep -o "/[^ ]*libc\\.so\\.6"']).stdout}'
            .trim();
    final Set<String> all = symbols(libc);
    expect(all, contains('__realpath_chk'));
    expect(
      all
          .where(
            (String f) =>
                f.startsWith('_') &&
                !ours.contains(f) &&
                ours.contains(
                  f
                      .replaceFirst(RegExp(r'^_+(IO_|libc_)?'), '')
                      .replaceFirst(RegExp(r'_(chk|2)$'), ''),
                ),
          )
          .toList(),
      isEmpty,
    );
  });

  test('a `dart test` whose record is not there', () async {
    final SuiteReadsRecorder r = (await SuiteReadsRecorder.begin(
      c.path,
      dart: true,
    ))!;
    final Directory logs = Directory(r.environment['FUSHI_READS_DIR']!);
    File(
      '${logs.path}/dart-1-1.reads',
    ).writeAsStringSync('R\t${c.path}/README.md\n');
    r
      ..started()
      ..started();
    final List<SuiteReads> reads = splitSuiteReads(await r.finish()).reads;
    expect(
      reads.expand((SuiteReads e) => e.lost),
      contains('1 log(s) of 2 run(s)'),
    );
  });

  test('a record cut off on the way is none', () {
    final String line = suiteReadsLine('P\t1\ta\nL\tx\nR\t1\n');
    expect(
      splitSuiteReads(<String>[line, '{"type":"done"}']).reads,
      hasLength(1),
    );
    final ({List<String> lines, List<SuiteReads> reads}) cut = splitSuiteReads(
      <String>[line.substring(0, line.length - 9), '{"type":"done"}'],
    );
    expect(cut.reads, isEmpty);
    expect(cut.lines, <String>['{"type":"done"}']);
  });
}
