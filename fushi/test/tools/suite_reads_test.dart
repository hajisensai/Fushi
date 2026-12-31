@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_reads.dart';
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

  Future<SuiteReads> record(String script) async {
    final SuiteReadsRecorder? r = await SuiteReadsRecorder.begin(
      c.path,
      dart: false,
    );
    if (r == null) fail('this machine cannot record (no C compiler?)');
    final ProcessResult ran = await Process.run(
      'bash',
      <String>['-c', script],
      workingDirectory: '${c.path}/fushi',
      environment: <String, String>{
        ...r.environment,
        // As a flutter_tester sets it for all it starts.
        'FUSHI_READS_LOG': '${r.environment['FUSHI_READS_DIR']}/suite.reads',
      },
    );
    expect(ran.exitCode, 0, reason: '${ran.stderr}');
    final SuiteReads all = SuiteReads();
    splitSuiteReads(await r.finish()).reads.forEach(all.addAll);
    return all;
  }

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
      for (final String lost in <String>[
        'wordexp_t w; wordexp("../docs/*", &w, 0);',
        'dlmopen(LM_ID_NEWLM, "libm.so.6", RTLD_NOW);',
        'syscall(SYS_chdir, "../docs");',
        'posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a); '
            'posix_spawn_file_actions_addopen(&a, 0, "../docs/note.md", 0, 0);',
        'posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a); '
            'posix_spawn_file_actions_addchdir_np(&a, "../docs");',
        'clearenv(); return system("cat ../docs/note.md > /dev/null");',
      ])
        lost: (SuiteReads r) => expect(r.lost, isNotEmpty),
    };
    for (final MapEntry<String, void Function(SuiteReads)> e in of.entries) {
      final SuiteReads r = await record(program(e.key));
      printOnFailure('${e.key}: lost ${r.lost}');
      e.value(r);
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
