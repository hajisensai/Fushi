// Prints every workflow that runs on each push to a pull request, with its
// jobs and `run:` steps as tool/test_flow/ci_workflows.dart reads them: what
// pre_push_ci_gates.dart has to account for.
//
//   dart tool/test_flow/ci_workflows_dump.dart        (from fushi/)
import 'dart:io';

import 'ci_workflows.dart';

void main() {
  final Map<String, CiWorkflow> all = readCiWorkflows(
    Directory.current.parent.path,
  );
  for (final CiWorkflow w in all.values) {
    if (!w.runsOnEveryPush) continue;
    stdout.writeln(
      '${w.file}  paths=${w.paths?.length ?? '-'} '
      'paths-ignore=${w.pathsIgnore?.length ?? '-'}',
    );
    for (final CiJob j in w.jobs) {
      stdout.writeln('  ${j.id}');
      for (final CiStep s in j.steps) {
        stdout.writeln('    ${s.name}');
      }
    }
  }
}
