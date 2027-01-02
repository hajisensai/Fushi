// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/git_hooks/**

// Who gives the scheduler its number (BUG-7093): develop after the merge
// (tool/sched_generation.dart --settle), never a branch
// (tool/git_hooks/sched_generation_guard.sh). In a repository of its own, with
// a scheduler of a few files.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/test_flow/git_bash.dart'
    show findGitBash, kGitBashUnavailableReason;
import '../../tool/test_flow/sched_since_this.dart';

void main() {
  final String? bash = findGitBash();
  final Object? bashSkip = bash == null ? kGitBashUnavailableReason : null;
  late Directory repo;
  final String hooks = Directory(
    '../tool/git_hooks',
  ).absolute.path.replaceAll(r'\', '/');
  const String protocol = 'fushi/tool/sched/sched_protocol.dart';
  const String record = 'fushi/tool/$kSchedGenerationFile';

  String tool() => '${repo.path}/fushi/tool';

  void write(String rel, String text) => File('${repo.path}/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  String read(String rel) => File('${repo.path}/$rel').readAsStringSync();

  String git(List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      repo.path,
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@localhost',
      ...args,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return '${r.stdout}'.trim();
  }

  void commit(String message) {
    git(<String>['add', '-A']);
    git(<String>['commit', '--quiet', '--no-verify', '-m', message]);
  }

  void develop() =>
      git(<String>['update-ref', 'refs/remotes/origin/develop', 'HEAD']);

  /// What the hook says of the index; null: it lets it pass.
  String? refused() {
    final ProcessResult r = Process.runSync(bash!, <String>[
      '$hooks/sched_generation_guard.sh',
    ], workingDirectory: repo.path);
    return r.exitCode == 0 ? null : '${r.stderr}';
  }

  /// sched_generation.dart on it: its exit code.
  int generation([List<String> args = const <String>[]]) {
    final ProcessResult r = Process.runSync(schedDartExecutable(), <String>[
      'tool/sched_generation.dart',
      ...args,
      tool(),
    ]);
    expect('${r.stderr}', isEmpty);
    return r.exitCode;
  }

  SchedReleased recorded() => schedParseGenerationRecord(read(record))!;

  /// The code and the record both say [n].
  void expectNumber(int n, {String? reason}) {
    expect(
      read(protocol),
      contains('const int kSchedGeneration = $n;'),
      reason: reason,
    );
    expect(recorded().generation, n, reason: reason);
  }

  setUp(() {
    repo = Directory.systemTemp.createTempSync('sched_generation_guard');
    git(<String>['init', '-q', '-b', 'develop']);
    write('fushi/tool/sched.dart', "import 'other.dart';\nvoid main() {}\n");
    write('fushi/tool/other.dart', 'const int a = 1;\n');
    write('fushi/tool/dist_test/worker_slot.sh', '# slot\nexit 0\n');
    write(protocol, 'const int kSchedGeneration = 7;\n');
    write(
      record,
      jsonEncode(<String, Object?>{
        'generation': 7,
        'behaviourHash': schedBehaviourHash(tool()),
      }),
    );
    commit('1');
    develop();
  });
  tearDown(() => repo.deleteSync(recursive: true));

  test('develop gives a changed scheduler the next number, everywhere it '
      'stands; an unchanged one keeps its own', () {
    expect(generation(), 0);
    expect(generation(<String>['--settle']), 0);
    expect(git(<String>['status', '--porcelain']), isEmpty);
    write('fushi/tool/other.dart', '// why\nconst int a =   1;\n');
    expect(generation(<String>['--settle']), 0);
    expectNumber(7, reason: 'the same behaviour');

    write(
      'fushi/tool/sched_since_this.dart',
      'const int kSchedSinceThis = 1 << 30;\n',
    );
    write(
      'fushi/tool/other.dart',
      "import 'sched_since_this.dart';\n\n"
          '/// kSchedSinceThis is for what is new.\n'
          'const int kSchedNewGeneration = kSchedSinceThis;\n'
          'const List<int> all = <int>[3, kSchedSinceThis];\n',
    );
    expect(generation(), 1);
    expectNumber(7, reason: 'asked only');
    expect(generation(<String>['--settle']), 0);
    expectNumber(8);
    expect(recorded().behaviourHash, schedBehaviourHash(tool()));
    expect(
      read('fushi/tool/other.dart'),
      '\n/// kSchedSinceThis is for what is new.\n'
      'const int kSchedNewGeneration = 8;\n'
      'const List<int> all = <int>[3, 8];\n',
    );
    expect(
      read('fushi/tool/sched_since_this.dart'),
      contains('kSchedSinceThis = 1 << 30'),
    );
    expect(generation(), 0);
  });

  test('the scheduler as it is now still compiles with its next number', () {
    expect(kSchedSameCode, kSchedSinceThis);
    final String from = Directory('tool').absolute.path.replaceAll(r'\', '/');
    for (final String path in <String>[
      ...schedSourceFiles(from),
      for (final String r in kSchedResourceFiles) '$from/$r',
      '$from/$kSchedGenerationFile',
      '$from/test_flow/sched_since_this.dart',
    ]) {
      write(
        'fushi/tool/${path.substring(from.length + 1)}',
        File(path).readAsStringSync(),
      );
    }
    // Something new in it, as a branch writes it.
    write(
      'fushi/tool/sched/sched_new.dart',
      "import '../test_flow/sched_since_this.dart';\n\n"
          'const int kSchedNewGeneration = kSchedSinceThis;\n',
    );
    // And in the protocol, whose import has to outlive the number: taken out
    // on develop, the next branch to say kSchedSinceThis there merges without
    // a conflict and does not compile.
    final String before = read(protocol);
    write(
      protocol,
      '$before\nconst int kSchedFreshGeneration = kSchedSinceThis;\n',
    );
    expect(generation(<String>['--settle']), 0);
    final int next = recorded().generation;
    expect(read(protocol), contains('kSchedFreshGeneration = $next;'));
    expect(
      read(protocol),
      contains("import '../test_flow/sched_since_this.dart';"),
    );
    expect(next, greaterThan(kSchedGeneration));
    expectNumber(next);
    expect(
      read('fushi/tool/sched/sched_new.dart'),
      contains('kSchedNewGeneration = $next;'),
    );
    write(
      'fushi/tool/main.dart',
      "import 'sched.dart' as sched;\nimport 'sched/sched_new.dart' as fresh;\n"
          'void main() => <Object>[sched.main, fresh.kSchedNewGeneration];\n',
    );
    final ProcessResult r = Process.runSync(schedDartExecutable(), <String>[
      'compile',
      'kernel',
      '--packages=${schedPackageConfigOf('tool').path}',
      '-o',
      '${repo.path}/out.dill',
      '${tool()}/main.dart',
    ]);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('two branches that change the scheduler at once: both merge as they '
      'are, and the second gets the number after the first', () {
    for (final (String branch, String file) in <(String, String)>[
      ('a', 'fushi/tool/sched/a.dart'),
      ('b', 'fushi/tool/sched/b.dart'),
    ]) {
      git(<String>[
        'checkout',
        '-q',
        '-b',
        branch,
        'refs/remotes/origin/develop',
      ]);
      write(file, 'const int x = 1;\n');
      git(<String>['add', '-A']);
      expect(refused(), isNull);
      commit(branch);
    }
    git(<String>['checkout', '-q', 'develop']);
    for (final (String branch, int next) in <(String, int)>[
      ('a', 8),
      ('b', 9),
    ]) {
      git(<String>['merge', '-q', '--no-ff', '--no-edit', branch]);
      expect(generation(<String>['--settle']), 0);
      commit('settle $next');
      expectNumber(next);
    }
  }, skip: bashSkip);

  test('a number somebody wrote by hand is not given again', () {
    write(protocol, 'const int kSchedGeneration = 12;\n');
    write('fushi/tool/other.dart', 'const int a = 2;\n');
    expect(generation(<String>['--settle']), 0);
    expectNumber(13);
  });

  test('a branch that writes a number is refused, one that merges it from '
      'develop is not', () {
    write('fushi/tool/other.dart', 'const int a = 2;\n');
    git(<String>['add', '-A']);
    expect(refused(), isNull, reason: 'its number comes after the merge');
    commit('2');
    git(<String>['branch', 'mine']);

    write(protocol, 'const int kSchedGeneration = 8;\n');
    expect(refused(), isNull, reason: 'not staged');
    git(<String>['add', '-A']);
    expect(
      refused(),
      allOf(contains('$protocol says 8'), contains('kSchedSinceThis')),
    );
    git(<String>['checkout', '-q', 'HEAD', '--', protocol]);
    write(record, '{"generation": 8, "behaviourHash": "x"}');
    git(<String>['add', '-A']);
    expect(refused(), contains('$record says 8'));

    // develop settled: what the merge brings is its number.
    git(<String>['checkout', '-q', 'HEAD', '--', record]);
    expect(generation(<String>['--settle']), 0);
    commit('settle');
    develop();
    git(<String>['checkout', '-q', 'mine']);
    git(<String>['merge', '-q', '--no-commit', '--no-ff', 'develop']);
    expect(refused(), isNull);
    // Back to an older one: the daemon of the newer would never go.
    git(<String>['commit', '--quiet', '--no-verify', '-m', 'merged']);
    write(protocol, 'const int kSchedGeneration = 7;\n');
    git(<String>['add', '-A']);
    expect(refused(), contains('says 7'));
  }, skip: bashSkip);

  test('merged and not numbered yet, or never: known by being develop\'s '
      'code, until it has changes of its own', () {
    write('fushi/tool/other.dart', 'const int a = 2;\n');
    commit('merged');
    develop();
    write('fushi/lib/app.dart', 'void main() {}\n');
    commit('a branch with other work');
    expect(schedMergedUnchanged(tool()), isTrue);
    write('fushi/tool/sched/new.dart', 'const int b = 1;\n');
    expect(schedMergedUnchanged(tool()), isFalse);
    File('${tool()}/sched/new.dart').deleteSync();
    write('fushi/tool/other.dart', 'const int a = 3;\n');
    expect(schedMergedUnchanged(tool()), isFalse);
    commit('its own scheduler');
    expect(schedMergedUnchanged(tool()), isFalse);
    git(<String>['update-ref', '-d', 'refs/remotes/origin/develop']);
    expect(schedMergedUnchanged(tool()), isFalse);
  });

  test('the hooks that are installed already run it, and develop settles '
      'after every merge that touches the tools', () {
    expect(
      File('$hooks/secret_guard.sh').readAsStringSync(),
      contains('sched_generation_guard.sh'),
    );
    final String workflow = File(
      '../.github/workflows/sched-generation-settle.yml',
    ).readAsStringSync();
    expect(workflow, contains("branches: ['develop']"));
    expect(workflow, contains("'fushi/tool/**'"));
    expect(workflow, contains('fushi/tool/sched_generation.dart --settle'));
  });
}
