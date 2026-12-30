// The one place under fushi/tool that names the `gh` executable
// (test/tools/local_gate_status_test.dart keeps it the only one), and the
// repository the merge gate works on. A file of its own so the scheduler
// daemon's automatic gate claims (sched/sched_auto_gate.dart) can list pull
// requests without taking the gate's status book into the daemon's sources.

import 'dart:convert';
import 'dart:io';

/// The repository the merge gate reads pull requests of and writes statuses
/// to, unless told otherwise (`local_gate.dart --repo=`, the workers
/// config's `autoGate.repo`).
const String kLocalGateDefaultRepo = 'hajisensai/Fushi';

/// Runs `gh` with [args], its stdout / stderr decoded as UTF-8 -- always, on
/// every platform. The default ([systemEncoding]) is the ANSI code page on
/// Windows (GBK here), which mangles any non-ASCII byte in the JSON gh
/// returns (a status description with `…` broke `jsonDecode` and the gate
/// crashed before writing `gate`). Every gh call under fushi/tool goes
/// through this or [runGhSync]; local_gate_status_test keeps it that way.
/// [by] runs it instead of [Process.run] (with a time limit); it decodes the
/// same.
Future<ProcessResult> runGh(
  List<String> args, {
  Future<ProcessResult> Function(String executable, List<String> args)? by,
}) =>
    by?.call('gh', args) ??
    Process.run('gh', args, stdoutEncoding: utf8, stderrEncoding: utf8);

/// [runGh], synchronously.
ProcessResult runGhSync(List<String> args) =>
    Process.runSync('gh', args, stdoutEncoding: utf8, stderrEncoding: utf8);
