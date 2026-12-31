// The commit hook that keeps sched/sched_generation.json with the scheduler
// (tool/git_hooks/sched_generation_guard.sh, BUG-7010): in a repository of its
// own, with a scheduler of two files.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_source.dart';

void main() {
  late Directory repo;
  final String hooks = Directory(
    '../tool/git_hooks',
  ).absolute.path.replaceAll(r'\', '/');

  void write(String rel, String text) => File('${repo.path}/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  String git(List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      repo.path,
      ...args,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return '${r.stdout}'.trim();
  }

  String record({int generation = 7}) =>
      '{"generation": $generation, '
      '"behaviourHash": "${schedBehaviourHash('${repo.path}/fushi/tool')}"}';

  /// What the hook says of the index; null: it lets it pass.
  String? refused() {
    final ProcessResult r = Process.runSync('bash', <String>[
      '$hooks/sched_generation_guard.sh',
    ], workingDirectory: repo.path);
    return r.exitCode == 0 ? null : '${r.stderr}';
  }

  setUp(() {
    repo = Directory.systemTemp.createTempSync('sched_generation_guard');
    git(<String>['init', '-q']);
    write('fushi/tool/sched.dart', "import 'other.dart';\nvoid main() {}\n");
    write('fushi/tool/other.dart', 'const int a = 1;\n');
    write('fushi/tool/dist_test/worker_slot.sh', '# slot\nexit 0\n');
    write(
      'fushi/tool/sched/sched_protocol.dart',
      'const int kSchedGeneration = 7;\n',
    );
    write('fushi/tool/$kSchedGenerationFile', record());
    git(<String>['add', '-A']);
    git(<String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@localhost',
      'commit',
      '--quiet',
      '--no-verify',
      '-m',
      '1',
    ]);
  });
  tearDown(() => repo.deleteSync(recursive: true));

  test('a change of the scheduler without its record is refused, and the new '
      'record is named', () {
    expect(refused(), isNull);
    write('fushi/tool/other.dart', 'const int a = 2;\n');
    expect(refused(), isNull, reason: 'not staged');
    git(<String>['add', '-A']);
    expect(
      refused(),
      allOf(
        contains(schedBehaviourHash('${repo.path}/fushi/tool')),
        contains('sched_generation.dart --write'),
      ),
    );
    // In the working tree only: it would not be committed.
    write('fushi/tool/$kSchedGenerationFile', record());
    expect(refused(), isNotNull);
    git(<String>['add', '-A']);
    expect(refused(), isNull);
  });

  test('a new number without its record is refused, a comment and what is no '
      'part of the scheduler are not', () {
    write('fushi/tool/other.dart', '// why\nconst int a = 1;\n');
    write('fushi/tool/i18n_sync.dart', 'void main() {}\n');
    git(<String>['add', '-A']);
    expect(refused(), isNull);
    write(
      'fushi/tool/sched/sched_protocol.dart',
      'const int kSchedGeneration = 8;\n',
    );
    write('fushi/tool/$kSchedGenerationFile', record());
    git(<String>['add', '-A']);
    expect(refused(), contains('"generation": 8'));
  });

  test('the hooks that are installed already run it', () {
    expect(
      File('$hooks/secret_guard.sh').readAsStringSync(),
      contains('sched_generation_guard.sh'),
    );
  });
}
