// Whether sched/sched_generation.json records the scheduler that is there:
//
//   dart fushi/tool/sched_generation.dart [--write] [<tool directory>]
//
// 0: it does. 1: it does not; says what it has to be, and --write writes it.
//
// A checkout whose code and record disagree is no released one: every new
// checkout then ran a scheduler of its own, without the cloud machines
// (2026-12-31, after #6127). sched_protocol_test.dart says the same, for
// whoever runs it; tool/git_hooks/sched_generation_guard.sh asks here before
// each commit that touches fushi/tool.
import 'dart:convert';
import 'dart:io';

import 'sched/sched_source.dart';

/// `const int kSchedGeneration = 102;` in the file it stands in.
const String _generationFile = 'sched/sched_protocol.dart';

void main(List<String> args) {
  final bool write = args.contains('--write');
  final List<String> dirs = <String>[
    for (final String a in args)
      if (!a.startsWith('--')) a,
  ];
  final String tool = dirs.isEmpty
      ? File.fromUri(Platform.script).parent.path
      : dirs.single;
  final int generation = int.parse(
    RegExp(
      r'^const int kSchedGeneration = (\d+);',
      multiLine: true,
    ).firstMatch(File('$tool/$_generationFile').readAsStringSync())![1]!,
  );
  final String hash = schedBehaviourHash(tool);
  final String now =
      '{\n  "generation": $generation,\n  "behaviourHash": "$hash"\n}\n';
  final File record = File('$tool/$kSchedGenerationFile');
  Object? was;
  try {
    was = jsonDecode(record.readAsStringSync());
  } on Object catch (e) {
    // A merge not resolved, too.
    was = e;
  }
  if (was case {
    'generation': final int g,
    'behaviourHash': final String h,
  } when g == generation && h == hash) {
    return;
  }
  if (write) {
    record.writeAsStringSync(now);
    stdout.write(now);
    return;
  }
  stderr.writeln(
    'scheduler generation: fushi/tool/$kSchedGenerationFile does not record '
    'this scheduler.\n'
    'recorded: $was\n'
    'has to be:\n$now'
    'If the scheduler behaves differently now, first raise kSchedGeneration '
    'in fushi/tool/$_generationFile above the one on develop; a move or a '
    'rename keeps it. Then:\n'
    '  dart fushi/tool/sched_generation.dart --write\n'
    '  git add fushi/tool/$kSchedGenerationFile',
  );
  exitCode = 1;
}
