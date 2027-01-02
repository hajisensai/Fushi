// Which runs ask the scheduler to go first ([SchedPriority.urgent],
// sched/sched_urgent.dart), and why. heavy.dart, dist_test.dart and the tools
// that take a lease of their own ask [heavyUrgentWhy]; there is no urgent run
// without a reason, which the scheduler shows (--status) and logs.
//
//  - Said: `--urgent=<reason>` of heavy.dart / dist_test.dart, or the variable
//    [kSchedUrgentEnv] for everything a shell runs: a bug fix or a speed-up
//    others wait for.
//  - By itself: a checkout whose change is mostly to the tools everybody's
//    runs go through ([kHeavyToolingPaths]). A large branch that touches a
//    few of them is not one.
import 'dart:convert';
import 'dart:io';

import '../sched/sched_launch.dart' show kSchedReleasedRef;
import '../sched/sched_model.dart' show kSchedPriorityEnv;
import 'git_changed_paths.dart';

/// The reason a run is urgent. A variable of its own and not a value of
/// [kSchedPriorityEnv]: that one a tool that predates the class refuses, and
/// its presence says a merge gate checks which cloud machines may run it.
const String kSchedUrgentEnv = 'FUSHI_SCHED_URGENT';
const String kSchedUrgentOption = '--urgent';

/// The scheduler, what runs heavy work on this machine, the test distribution
/// and what makes builds faster, as path prefixes. The one list of them. Of the
/// hooks those that send heavy work to the scheduler or wait for it: which
/// model a subagent has or who hears of a red CI makes no run faster.
const List<String> kHeavyToolingPaths = <String>[
  'fushi/tool/sched/',
  'fushi/tool/sched.dart',
  'fushi/tool/test_flow/',
  'fushi/tool/heavy',
  'fushi/tool/gen_heavy_commands.dart',
  'fushi/tool/dist_test',
  'fushi/tool/local_gate.dart',
  'fushi/tool/pre_push_check.dart',
  'fushi/tool/flutter_test_failures.dart',
  'fushi/tool/tests_for_changes.dart',
  'tool/claude_hooks/command_hook',
  'tool/claude_hooks/foreground_wait',
  'tool/claude_hooks/heavy_',
  'tool/claude_hooks/hook_settings',
  'tool/claude_hooks/install_heavy_hooks',
  'tool/claude_hooks/require_heavy_lease',
  'tool/claude_hooks/shell_segments',
  'tool/claude_hooks/static_path',
  'tool/claude_hooks/subagent_hold_stop',
  'tool/claude_hooks/subagent_wait_slice',
  'tool/cloud_session/',
  'tool/cloud_units/',
  'tool/cloud_worker/',
  'tool/heavy_enter',
  'tool/rust_test.sh',
];

/// What comes with a change of any kind and says nothing of what it is about.
const List<String> _accompanying = <String>[
  'docs/',
  '.claude/agents/',
  'CLAUDE.md',
  'fushi/test/tools/',
];

/// The tests of the hooks and of tool/cloud_*, all in one directory.
bool _accompanies(String path) =>
    _under(_accompanying, path) ||
    (path.startsWith('tool/claude_hooks/') && path.endsWith('.test.mjs'));

bool _under(List<String> prefixes, String path) =>
    prefixes.any(path.startsWith);

/// Why a change of [changed] (repository paths) is urgent by itself, or null:
/// more than half of what it changes, docs and the tools' own tests aside, is
/// under [kHeavyToolingPaths].
String? heavyToolingWhy(Iterable<String> changed) {
  final Set<String> counted = <String>{
    for (final String p in changed)
      if (!_accompanies(p)) p,
  };
  final int tooling = counted
      .where((String p) => _under(kHeavyToolingPaths, p))
      .length;
  return tooling * 2 > counted.length
      ? 'automatic: $tooling of ${counted.length} changed file(s) are the '
            "scheduler's and the test tools'"
      : null;
}

/// [heavyToolingWhy] of what [root] changed since it left develop, committed
/// or not; null when git cannot say.
///
/// Asked on every submission: first only for the tools' own files, a fraction
/// of a second that ends it for nearly every checkout, and for all of it only
/// where one of them changed. A checkout whose only such files are not yet
/// tracked is not found.
String? heavyCheckoutUrgentWhy(String root) {
  try {
    final ProcessResult base = Process.runSync(
      'git',
      <String>['merge-base', kSchedReleasedRef, 'HEAD'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (base.exitCode != 0) return null;
    final String from = '${base.stdout}'.trim();
    if (gitChangedPathsBetween(root, from, null, kHeavyToolingPaths).isEmpty) {
      return null;
    }
    return heavyToolingWhy(<String>[
      ...gitChangedPathsBetween(root, from),
      ...gitUntrackedPaths(root),
    ]);
  } on ProcessException {
    return null;
  }
}

/// The reason in [text], on one line and not endless. Throws a
/// [FormatException] for what is none (nothing, `1`, `yes`): [source] is where
/// it was said.
String heavyUrgentReason(String text, String source) {
  final String said = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (said.runes.length < 4 || said.toLowerCase() == 'true') {
    throw FormatException(
      '$source needs a reason others can read in --status: '
      '$kSchedUrgentOption="unblocks every test run: ..."',
    );
  }
  return said.runes.length <= _reasonMost
      ? said
      : '${String.fromCharCodes(said.runes.take(_reasonMost))}...';
}

const int _reasonMost = 160;

/// Whether [arg] is [kSchedUrgentOption], with a reason or (an error) without.
bool isUrgentOption(String arg) =>
    arg == kSchedUrgentOption || arg.startsWith('$kSchedUrgentOption=');

/// What [args] say with [kSchedUrgentOption]; null: nothing. Throws a
/// [FormatException] without a reason.
String? heavyUrgentOption(Iterable<String> args) {
  final String? arg = args.where(isUrgentOption).lastOrNull;
  if (arg == null) return null;
  final int eq = arg.indexOf('=');
  return heavyUrgentReason(
    eq < 0 ? '' : arg.substring(eq + 1),
    kSchedUrgentOption,
  );
}

/// Why this run is urgent, or null: what was said ([option], else the
/// variable), else what [checkout] changes ([heavyCheckoutUrgentWhy]), asked
/// only when [automatic]. Never one that has a class already
/// ([kSchedPriorityEnv]): what a merge gate starts is the gate's, wherever it
/// was started from.
String? heavyUrgentWhy({
  String? option,
  required Map<String, String> environment,
  required String? checkout,
  bool automatic = true,
  String? Function(String root) ofCheckout = heavyCheckoutUrgentWhy,
}) {
  if (option != null) return option;
  if (environment.containsKey(kSchedPriorityEnv)) return null;
  final String said = environment[kSchedUrgentEnv] ?? '';
  if (said.isNotEmpty) return heavyUrgentReason(said, kSchedUrgentEnv);
  return automatic && checkout != null ? ofCheckout(checkout) : null;
}

/// Whether a test run of [paths] is a targeted one, of files it names: all of
/// a directory is never urgent by itself.
bool heavyTestsNamed(List<String> paths) =>
    paths.isNotEmpty && paths.every((String p) => p.endsWith('.dart'));
