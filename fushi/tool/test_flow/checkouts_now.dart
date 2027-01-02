// What this repository's checkouts are at besides the scheduler's work, for
// `heavy.dart --status`: setups going on (setup_steps.dart) and local gates
// (local_gate_lock.dart). Both run for minutes before anything of theirs is in
// the scheduler's queue.
import 'dart:convert';
import 'dart:io';

import 'local_gate_lock.dart' show gateLocksDir, gatesNow;
import 'setup_steps.dart' show setupsNow;

/// The lines for the repository [cwd] is in; none outside one.
List<String> checkoutsNow(String cwd, {DateTime? now}) {
  List<String> git(List<String> args) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: cwd,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return r.exitCode == 0
        ? const LineSplitter().convert('${r.stdout}')
        : const <String>[];
  }

  try {
    final String? common = git(const <String>[
      'rev-parse',
      '--path-format=absolute',
      '--git-common-dir',
    ]).firstOrNull;
    if (common == null) return const <String>[];
    const String worktree = 'worktree ';
    return <String>[
      ...setupsNow(<String>[
        for (final String line in git(const <String>[
          'worktree',
          'list',
          '--porcelain',
        ]))
          if (line.startsWith(worktree)) line.substring(worktree.length),
      ], now: now),
      ...gatesNow(gateLocksDir(common), now: now),
    ];
  } on ProcessException {
    return const <String>[]; // no git here
  }
}
