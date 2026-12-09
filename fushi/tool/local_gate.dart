// tests-for-changes: tools/browser-extension/*
// The local merge gate: the stable part of the PR fast gate, run on this
// machine's scheduler (tool/sched/, dist_test.dart: the local / self-linux /
// self-mac / wight-win nodes) instead of the GitHub-hosted runners, and
// reported on the commit as `local-gate/<item>` commit statuses. The develop
// ruleset requires those statuses (docs/agent/rules-detail.md "合并走集成 PR").
//
//   cd fushi
//   dart tool/local_gate.dart --pr=5002          # a pull request's head commit
//   dart tool/local_gate.dart --ref=integ/1207   # a branch / commit (base:
//                                                # origin/develop, --base=)
//   dart tool/local_gate.dart --pr=5002 --dry-run    # plan only, no statuses
//   dart tool/local_gate.dart --pr=5002 --only=analyze,tests
//   options: --repo=owner/name (hajisensai/Fushi), --workdir=DIR (the throwaway
//   worktree; default <checkout parent>/fushi-wt/local-gate-<sha>), --keep
//   (leave it), --no-status (run, report nothing to GitHub), --keep-hosted
//   (do not cancel the hosted runs once green)
//
// The develop ruleset requires one status, `gate`, and either side may set it:
// this tool when every item is green, or main.yml's `gate-status` job when the
// hosted fast gate is green -- whichever finishes first (a ruleset cannot say
// "A or B", so both write the same context). Both only ever write `gate` =
// success: a pending or failure from the slower side would overwrite the
// faster side's green. The per-item detail lives in `local-gate/<item>` (and
// in the hosted jobs). Once green here, the commit's hosted runs still queued
// or running on that branch (older pushes included) are cancelled to free the
// hosted queue.
//
// Why local (2026-12-07): the hosted runners queued PR jobs for hours (median
// ~6 h that day) and "CI red cannot merge" would have waited on that queue.
// Why not a self-hosted Actions runner instead: the repository is public, so a
// fork PR's workflow would execute arbitrary code on this machine. Here only
// someone with push rights decides which commit runs (for a fork PR: after it
// is allowed to merge at all, see "合并 PR 看作者").
//
// Items (each one status; the hosted main.yml still runs everything as a
// reference, it no longer blocks the merge):
//   format             bash tool/dart_format.sh check (dart-format.yml)
//   browser-extension  mirror check + node:test suites (main.yml browser-extension)
//   analyze            full `flutter analyze` of fushi/ (dist_test --analyze)
//   tests              when the hosted run of the commit is a full run (the
//                      same rule as main.yml plan, [hostedFullReason]): the
//                      full suite's work units, shared with the hosted
//                      shards (see "Units" below). Otherwise the fast gate's
//                      test selection (pre_push_check --list
//                      --app-tests-only, the same as main.yml affected-tests)
//                      plus the directory-enumerating guards
//                      (tests_for_changes --scope-guards), on dist_test
//   packages           dist_test --package= for each changed workspace package
//                      that has tests (packages/fushi_server: server-gate.yml)
//
// Units (2026-12-09; test_flow/unit_status.dart has the design): a full run
// splits fushi/test into the n file shards of main.yml's unit-tests matrix,
// partitioned by one pinned timing table. Shard i is the unit
// `unit-tests/<i>-of-<n>`, done when that status is success for the
// partition's digest. The hosted shard skips a done unit and posts its own
// green; this tool takes the units from the highest index down (the hosted
// shards that are already running last), re-reads the statuses before each,
// runs the unit's file list on dist_test with gate priority, and posts
// success when it is green -- never failure: a red unit stays with whoever
// ran it. The tests item is green when every unit is success for one digest.
// Why "when the hosted run is full" and not "always for integ PRs": `gate`
// must mean the same whichever side sets it. The hosted side sets it after
// the fast gate when plan says fast, after every unit when plan says full; a
// local gate that asked for less on a full commit would let it merge on the
// weaker check, one that always ran units would make integ PRs whose hosted
// run is fast wait on 160 suite-minutes nobody else needs.
//
// A verdict is the exit code AND the number that actually ran: a test item in
// which nothing ran is a failure, never a pass. Exit code: 0 every item green,
// 1 some item red, 64 usage, 70 could not set up the commit, 77 not permitted.
//
// Who may be merged ("合并 PR 看作者", 拍板 infra-pr-merge-gate-prt-policy):
// with --pr the PR author must be on the merge allowlist (ALLOWED_AUTHORS in
// .github/workflows/pr-merge-gate.yml, read from the base ref) or the PR must
// carry the `merge-approved` label; otherwise nothing runs and the exit is 77.
// --ref only takes a commit already on an origin branch. main.yml's
// merge-permission job applies the same rule before ci-required /
// gate-status, so `gate` -- the one required status -- is never set for a PR
// that may not be merged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_flow/git_bash.dart';
import 'test_flow/unit_status.dart';

const String kLocalGateDefaultRepo = 'hajisensai/Fushi';
const String kLocalGateContextPrefix = 'local-gate/';

/// The one status the develop ruleset requires (see the file header).
const String kGateContext = 'gate';

/// Every item, in the order they report. The ruleset requires all of them.
const List<String> kLocalGateItems = <String>[
  'format',
  'browser-extension',
  'analyze',
  'tests',
  'packages',
];

/// GitHub truncates nothing for us: a status description over 140 characters
/// is a 422.
const int kStatusDescriptionMax = 140;

const String _usage =
    'usage: dart tool/local_gate.dart (--pr=<N> | --ref=<ref>) [--base=<ref>] '
    '[--repo=owner/name] [--only=format,browser-extension,analyze,tests,packages] '
    '[--workdir=DIR] [--keep] [--dry-run] [--no-status] [--keep-hosted]';

/// The command line.
class LocalGateOptions {
  const LocalGateOptions({
    this.pr,
    this.ref,
    this.base,
    this.repo = kLocalGateDefaultRepo,
    this.items = kLocalGateItems,
    this.workdir,
    this.keep = false,
    this.dryRun = false,
    this.postStatus = true,
    this.cancelHosted = true,
  });

  /// Throws [FormatException] for anything it does not take.
  factory LocalGateOptions.parse(List<String> args) {
    int? pr;
    String? ref;
    String? base;
    String repo = kLocalGateDefaultRepo;
    List<String> items = kLocalGateItems;
    String? workdir;
    bool keep = false;
    bool dryRun = false;
    bool postStatus = true;
    bool cancelHosted = true;
    for (int i = 0; i < args.length; i++) {
      final String a = args[i];
      String value(String name) {
        if (a.startsWith('$name=')) return a.substring(name.length + 1);
        if (a == name && i + 1 < args.length) return args[++i];
        throw FormatException('$name needs a value');
      }

      if (a == '--pr' || a.startsWith('--pr=')) {
        final String v = value('--pr');
        pr = int.tryParse(v);
        if (pr == null || pr <= 0) {
          throw FormatException('--pr takes a pull request number, not "$v"');
        }
      } else if (a == '--ref' || a.startsWith('--ref=')) {
        ref = value('--ref');
      } else if (a == '--base' || a.startsWith('--base=')) {
        base = value('--base');
      } else if (a == '--repo' || a.startsWith('--repo=')) {
        repo = value('--repo');
        if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(repo)) {
          throw FormatException('--repo takes owner/name, not "$repo"');
        }
      } else if (a == '--only' || a.startsWith('--only=')) {
        final List<String> wanted = value('--only')
            .split(',')
            .map((String s) => s.trim())
            .where((String s) => s.isNotEmpty)
            .toList();
        final List<String> unknown = <String>[
          for (final String s in wanted)
            if (!kLocalGateItems.contains(s)) s,
        ];
        if (wanted.isEmpty || unknown.isNotEmpty) {
          throw FormatException(
            '--only takes items of ${kLocalGateItems.join(',')}'
            '${unknown.isEmpty ? '' : ' (unknown: ${unknown.join(',')})'}',
          );
        }
        items = <String>[
          for (final String s in kLocalGateItems)
            if (wanted.contains(s)) s,
        ];
      } else if (a == '--workdir' || a.startsWith('--workdir=')) {
        workdir = value('--workdir');
      } else if (a == '--keep') {
        keep = true;
      } else if (a == '--dry-run') {
        dryRun = true;
      } else if (a == '--no-status') {
        postStatus = false;
      } else if (a == '--keep-hosted') {
        cancelHosted = false;
      } else {
        throw FormatException('unknown argument "$a"');
      }
    }
    if ((pr == null) == (ref == null)) {
      throw const FormatException('give exactly one of --pr=<N> / --ref=<ref>');
    }
    return LocalGateOptions(
      pr: pr,
      ref: ref,
      base: base,
      repo: repo,
      items: items,
      workdir: workdir,
      keep: keep,
      dryRun: dryRun,
      postStatus: postStatus,
      cancelHosted: cancelHosted,
    );
  }

  final int? pr;
  final String? ref;
  final String? base;
  final String repo;
  final List<String> items;
  final String? workdir;
  final bool keep;
  final bool dryRun;
  final bool postStatus;

  /// Cancel the hosted runs of the branch once every item is green.
  final bool cancelHosted;
}

/// The merge allowlist's single source of truth: `ALLOWED_AUTHORS` in this
/// workflow (pinned by fushi/test/tools/pr_merge_gate_allowlist_guard_test.dart).
/// Read from the PR's *base* ref, never from the PR's own head: a PR must not be
/// able to put its author on the list.
const String kMergeAllowlistWorkflow = '.github/workflows/pr-merge-gate.yml';

/// The one way past the allowlist: a user with write access labels the PR.
const String kMergeApprovalLabel = 'merge-approved';

/// Exit code when the PR's author may not be merged (EX_NOPERM).
const int kLocalGateNotPermitted = 77;

/// The logins in `ALLOWED_AUTHORS: '<a> <b>'` of [workflowYaml]; null when the
/// line is missing (the caller must treat that as "nobody is allowed").
List<String>? parseMergeAllowlist(String workflowYaml) {
  final RegExpMatch? m = RegExp(
    r"ALLOWED_AUTHORS:\s*'([^']*)'",
  ).firstMatch(workflowYaml);
  if (m == null) return null;
  return m
      .group(1)!
      .split(RegExp(r'\s+'))
      .where((String s) => s.isNotEmpty)
      .toList();
}

/// Whether a PR by [author] carrying [labels] may get `gate` (and so be merged):
/// the author is on [allowlist] (GitHub logins compare case-insensitively), or
/// the PR carries [kMergeApprovalLabel]. Returns null when permitted, else the
/// reason. Same rule as pr-merge-gate.yml's author-allowlist job and main.yml's
/// gate-status job ("合并 PR 看作者").
String? mergeNotPermittedReason({
  required String author,
  required List<String> labels,
  required List<String>? allowlist,
}) {
  final String a = author.toLowerCase();
  if (allowlist != null && allowlist.any((String s) => s.toLowerCase() == a)) {
    return null;
  }
  if (labels.contains(kMergeApprovalLabel)) return null;
  return allowlist == null
      ? 'no ALLOWED_AUTHORS in $kMergeAllowlistWorkflow on the base ref, and no '
            "'$kMergeApprovalLabel' label"
      : "PR author '$author' is not on the merge allowlist "
            "(${allowlist.join(' ')}) and the PR has no '$kMergeApprovalLabel' "
            'label: a user with write access must review it and add the label';
}

/// A commit status state (the subset this tool posts).
enum GateState { pending, success, failure, error }

/// [description] cut to what the statuses API accepts.
String clipStatusDescription(String description) {
  final String oneLine = description.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (oneLine.length <= kStatusDescriptionMax) return oneLine;
  return '${oneLine.substring(0, kStatusDescriptionMax - 1)}…';
}

/// The `gh` arguments that set the `local-gate/<item>` status of [sha].
List<String> statusCommand({
  required String repo,
  required String sha,
  required String item,
  required GateState state,
  required String description,
  String? targetUrl,
}) {
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
    throw ArgumentError.value(sha, 'sha', 'a full 40-hex commit id');
  }
  if (!kLocalGateItems.contains(item)) {
    throw ArgumentError.value(item, 'item', 'not a local gate item');
  }
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=${state.name}',
    '-f',
    'context=$kLocalGateContextPrefix$item',
    '-f',
    'description=${clipStatusDescription(description)}',
    if (targetUrl != null) ...<String>['-f', 'target_url=$targetUrl'],
  ];
}

/// The `gh` arguments that set the ruleset's `gate` status of [sha] to
/// success. There is deliberately no state parameter: `gate` is only ever
/// written green (see the file header).
List<String> gateStatusCommand({
  required String repo,
  required String sha,
  required String description,
}) {
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
    throw ArgumentError.value(sha, 'sha', 'a full 40-hex commit id');
  }
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=success',
    '-f',
    'context=$kGateContext',
    '-f',
    'description=${clipStatusDescription('local: $description')}',
  ];
}

/// The hosted runs to cancel once the local gate is green: every run of
/// [branch] (any commit: older pushes are stale anyway) that has not completed.
/// [runs] is `gh run list --json databaseId,status,headBranch`.
List<int> hostedRunsToCancel(List<Map<String, dynamic>> runs, String branch) =>
    <int>[
      for (final Map<String, dynamic> r in runs)
        if (r['headBranch'] == branch && r['status'] != 'completed')
          r['databaseId'] as int,
    ];

/// One item's verdict.
class GateVerdict {
  const GateVerdict(this.ok, this.summary);
  const GateVerdict.pass(this.summary) : ok = true;
  const GateVerdict.fail(this.summary) : ok = false;

  final bool ok;
  final String summary;

  @override
  String toString() => '${ok ? 'PASS' : 'FAIL'}: $summary';
}

String? _lastLineStarting(String output, String prefix) {
  String? hit;
  for (final String line in const LineSplitter().convert(output)) {
    if (line.startsWith(prefix)) hit = line;
  }
  return hit;
}

/// dist_test.dart's tests verdict: exit 0, `DIST TEST VERDICT: PASSED` and at
/// least one test ran.
GateVerdict judgeDistTest(int exitCode, String output) {
  final String? line = _lastLineStarting(output, 'DIST TEST VERDICT:');
  if (line == null) {
    return GateVerdict.fail('no DIST TEST VERDICT line (exit $exitCode)');
  }
  final RegExpMatch? ran = RegExp(r'(\d+) tests ran').firstMatch(line);
  final int tests = ran == null ? 0 : int.parse(ran.group(1)!);
  final String verdict = line.substring('DIST TEST VERDICT:'.length).trim();
  if (exitCode != 0 || !verdict.startsWith('PASSED')) {
    return GateVerdict.fail('exit $exitCode: $verdict');
  }
  if (tests == 0) return const GateVerdict.fail('0 tests ran');
  final RegExpMatch? suites = RegExp(r'(\d+) of (\d+) suites').firstMatch(line);
  final RegExpMatch? left = RegExp(
    r'(\d+) suite\(s\) not run here',
  ).firstMatch(line);
  return GateVerdict.pass(
    '$tests tests passed'
    '${suites == null ? '' : ' in ${suites.group(1)}/${suites.group(2)} suites'}'
    '${left == null ? '' : ', ${left.group(1)} suite(s) no node can run'}',
  );
}

/// dist_test.dart --analyze's verdict: exit 0 and `DIST ANALYZE: ... -> exit 0`.
GateVerdict judgeDistAnalyze(int exitCode, String output) {
  final String? line = _lastLineStarting(output, 'DIST ANALYZE:');
  final RegExpMatch? issues = RegExp(
    r'^(\d+) issues? found',
    multiLine: true,
  ).firstMatch(output);
  if (line == null) {
    // Placed on this machine, dist_test runs the analyze itself and prints
    // no DIST ANALYZE line: the analyzer's own summary and the exit code.
    if (exitCode == 0 &&
        RegExp(r'^No issues found!', multiLine: true).hasMatch(output)) {
      return GateVerdict.pass('flutter analyze clean (ran here)');
    }
    return GateVerdict.fail(
      issues == null
          ? 'no analyzer verdict (exit $exitCode)'
          : 'exit $exitCode, ${issues.group(1)} issue(s) (ran here)',
    );
  }
  final String verdict = line.substring('DIST ANALYZE:'.length).trim();
  if (exitCode != 0 || !RegExp(r'-> exit 0\s*$').hasMatch(line)) {
    return GateVerdict.fail(
      'exit $exitCode${issues == null ? '' : ', ${issues.group(1)} issue(s)'}: $verdict',
    );
  }
  return GateVerdict.pass('flutter analyze clean ($verdict)');
}

/// `node --test`'s verdict: exit 0 and at least one test ran.
GateVerdict judgeNodeTests(int exitCode, String output) {
  final RegExpMatch? tests = RegExp(
    r'^(?:ℹ|#) tests (\d+)\s*$',
    multiLine: true,
  ).firstMatch(output);
  final int n = tests == null ? 0 : int.parse(tests.group(1)!);
  if (exitCode != 0) return GateVerdict.fail('node --test exit $exitCode');
  if (n == 0) return const GateVerdict.fail('0 node tests ran');
  return GateVerdict.pass('$n node tests passed');
}

/// The test files of `pre_push_check.dart --list`, relative to `fushi/`. It
/// prints them repo-relative (`  fushi/test/x_test.dart  [why]`); a bare
/// `test/...` is taken as already relative.
///
/// BUG-5916 (2026-12-07): this only matched the bare form, so every listed
/// test was dropped and the tests item ran the scope guards alone -- the
/// path / import-selected tests the hosted affected-tests runs (and that were
/// red on develop) never ran here. [prePushListCount] cross-checks the count.
List<String> parsePrePushList(String output) => <String>[
  for (final RegExpMatch m in RegExp(
    r'^\s+(?:fushi/)?(test/\S+_test\.dart)\s+\[',
    multiLine: true,
  ).allMatches(output))
    m.group(1)!,
];

/// The count `pre_push_check.dart --list` announces (`  app tests: N = ...`),
/// or null when the line is missing.
int? prePushListCount(String output) {
  final RegExpMatch? m = RegExp(
    r'^\s*app tests: (\d+)\b',
    multiLine: true,
  ).firstMatch(output);
  return m == null ? null : int.parse(m.group(1)!);
}

/// The selection is only trusted when every announced test was parsed: a
/// format drift must turn the item red, not silently shrink what it runs.
String? prePushListMismatch(String output) {
  final int? announced = prePushListCount(output);
  final int parsed = parsePrePushList(output).toSet().length;
  if (announced == null) {
    // Its one legitimate count-less output: no change against the base.
    if (parsed == 0 && output.contains('nothing to check')) return null;
    return 'pre_push_check --list printed no app tests count';
  }
  if (announced != parsed) {
    return 'pre_push_check --list announced $announced app tests, '
        'parsed $parsed';
  }
  return null;
}

/// A plain path list (one per line, as tests_for_changes prints it).
List<String> parsePathList(String output) => <String>[
  for (final String line in const LineSplitter().convert(output))
    if (line.trim().isNotEmpty && !line.trimLeft().startsWith('#')) line.trim(),
];

/// The workspace packages whose tests the change needs: `packages/<name>` of a
/// changed file, without fushi_server (server-gate.yml) and without packages
/// that have no tests ([hasTests]).
List<String> changedPackages(
  Iterable<String> changed,
  bool Function(String package) hasTests,
) {
  final Set<String> out = <String>{};
  for (final String path in changed) {
    final RegExpMatch? m = RegExp(r'^packages/([^/]+)/').firstMatch(path);
    if (m == null || m.group(1) == 'fushi_server') continue;
    final String package = 'packages/${m.group(1)}';
    if (hasTests(package)) out.add(package);
  }
  return out.toList()..sort();
}

// ---- units of the full suite ----------------------------------------------

/// How many units the local gate runs at once: the next unit starts while the
/// previous one's last suites finish on one node, instead of the other nodes
/// idling through that tail.
const int kLocalGateUnitConcurrency = 2;

/// The regular expression main.yml's plan matches changed files against to
/// decide a full run (`pattern='^(...)'` of its "Decide fast gate vs full
/// suite" step), or null when the step or the line is missing. Read from the
/// gated commit's own main.yml: that is the file its hosted run uses.
RegExp? parseFullSuitePattern(String mainWorkflow) {
  final int step = mainWorkflow.indexOf(
    '- name: Decide fast gate vs full suite',
  );
  if (step < 0) return null;
  final RegExpMatch? m = RegExp(
    r"^\s*pattern='([^']+)'\s*$",
    multiLine: true,
  ).firstMatch(mainWorkflow.substring(step));
  if (m == null) return null;
  try {
    return RegExp(m.group(1)!);
  } on FormatException {
    return null;
  }
}

/// Why main.yml's plan runs the full suite on this commit, or null when it
/// runs the fast gate. The same rule, in the same order, as plan's "Decide
/// fast gate vs full suite" step: not a pull request (`--ref`: the hosted
/// equivalent is a workflow_dispatch), a base other than develop, a fork PR,
/// the `full-ci` label, an empty or possibly truncated change list, or a
/// changed file matching [pattern] (null: the pattern could not be read --
/// fail safe, full).
String? hostedFullReason({
  required bool pullRequest,
  required String? baseRef,
  required bool fork,
  required List<String> labels,
  required List<String> changed,
  required RegExp? pattern,
}) {
  if (!pullRequest) return 'not a pull request (the hosted run is a dispatch)';
  if (baseRef != 'develop') return 'base branch is $baseRef';
  if (fork) return 'fork PR';
  if (labels.contains('full-ci')) return 'full-ci label';
  if (changed.isEmpty) return 'empty changed-file list';
  if (changed.length >= 3000) return 'changed-file list may be truncated';
  if (pattern == null) return "main.yml plan's full-suite pattern not found";
  for (final String path in changed) {
    if (pattern.hasMatch(path)) return 'changed $path';
  }
  return null;
}

/// The units of `0..total-1` the hosted run is running right now: its
/// `unit-tests (<i>/<total>)` check runs that are in progress. [checkRuns]
/// are `{name, status}` objects of the commit's check runs.
Set<int> hostedRunningUnits(List<Map<String, dynamic>> checkRuns, int total) {
  final RegExp name = RegExp(r'^unit-tests \((\d+)/(\d+)\)$');
  return <int>{
    for (final Map<String, dynamic> r in checkRuns)
      if (r['status'] == 'in_progress')
        if (name.firstMatch('${r['name']}') case final RegExpMatch m)
          if (int.parse(m.group(2)!) == total && int.parse(m.group(1)!) < total)
            int.parse(m.group(1)!),
  };
}

/// The order the local gate takes units in: from the highest index down --
/// when the hosted matrix is short of runners its shards start from index 0
/// up, so the two sides work from opposite ends -- and the units a hosted
/// shard is running right now last: they are probably done by the time the
/// rest is, and the statuses are re-read before each unit.
List<int> unitClaimOrder(int total, Set<int> hostedRunning) => <int>[
  for (int i = total - 1; i >= 0; i--)
    if (!hostedRunning.contains(i)) i,
  for (int i = total - 1; i >= 0; i--)
    if (hostedRunning.contains(i)) i,
];

/// A unit's dist_test verdict: [judgeDistTest] and, beyond it, every one of
/// the unit's [files] suites ran -- a unit posted green must be whole, so
/// suites no node here could run (left to CI) make it red, for the hosted
/// shard to run.
GateVerdict judgeUnitRun(int exitCode, String output, {required int files}) {
  final GateVerdict v = judgeDistTest(exitCode, output);
  if (!v.ok) return v;
  final String line = _lastLineStarting(output, 'DIST TEST VERDICT:')!;
  final RegExpMatch? left = RegExp(
    r'(\d+) suite\(s\) not run here',
  ).firstMatch(line);
  if (left != null && int.parse(left.group(1)!) > 0) {
    return GateVerdict.fail(
      '${left.group(1)} suite(s) no node here can run; the unit is not whole',
    );
  }
  final RegExpMatch? suites = RegExp(r'(\d+) of (\d+) suites').firstMatch(line);
  if (suites == null ||
      int.parse(suites.group(1)!) != files ||
      int.parse(suites.group(2)!) != files) {
    return GateVerdict.fail(
      'ran ${suites == null ? '?' : '${suites.group(1)} of ${suites.group(2)}'} '
      'suites, the unit has $files',
    );
  }
  return v;
}

// ---- running --------------------------------------------------------------

class _Ran {
  const _Ran(this.exitCode, this.output);
  final int exitCode;
  final String output;
}

/// Runs [exe] in [cwd], output to [log] and returned (stdout + stderr).
///
/// A plain `Process.start`, not a StepProcesses job: the commands here are
/// supervisors of their own (dist_test / heavy put themselves in a Job
/// Object and spawn the scheduler daemon outside every job), and inside a
/// step job both dist_test clients of a gate run died mid-run (BUG-5918;
/// step_processes_guard_test.dart lists this site).
Future<_Ran> _run(
  String exe,
  List<String> args, {
  required String cwd,
  required File log,
  String? stdinText,
  Map<String, String>? environment,
}) async {
  final IOSink sink = log.openWrite(mode: FileMode.append);
  sink.writeln('\$ $exe ${args.join(' ')}   (in $cwd)');
  final StringBuffer out = StringBuffer();
  final Process p;
  try {
    // BUG-5918: not a step job (see above).
    p = await Process.start(
      exe,
      args,
      workingDirectory: cwd,
      environment: environment,
    );
  } on ProcessException catch (e) {
    sink.writeln('could not start: $e');
    await sink.close();
    return _Ran(127, 'could not start $exe: $e');
  }
  void take(String s) {
    out.write(s);
    sink.write(s);
  }

  final Future<void> a = p.stdout.transform(utf8.decoder).forEach(take);
  final Future<void> b = p.stderr.transform(utf8.decoder).forEach(take);
  if (stdinText != null) p.stdin.write(stdinText);
  await p.stdin.close();
  final int code = await p.exitCode;
  await Future.wait(<Future<void>>[a, b]);
  sink.writeln('-> exit $code');
  await sink.close();
  return _Ran(code, out.toString());
}

String _git(String cwd, List<String> args) {
  final ProcessResult r = Process.runSync('git', args, workingDirectory: cwd);
  if (r.exitCode != 0) {
    throw ProcessException('git', args, '${r.stderr}'.trim(), r.exitCode);
  }
  return '${r.stdout}'.trim();
}

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return;
  }
  final LocalGateOptions o;
  try {
    o = LocalGateOptions.parse(args);
  } on FormatException catch (e) {
    stderr.writeln('local_gate: ${e.message}\n$_usage');
    exitCode = 64;
    return;
  }
  exitCode = await _gate(o);
}

Future<int> _gate(LocalGateOptions o) async {
  final String here = Directory.current.path;
  final String root = _git(here, <String>['rev-parse', '--show-toplevel']);

  // ---- which commit, against what --------------------------------------
  String sha;
  String base;
  String? branch;
  // What main.yml's plan decides from (hostedFullReason).
  String? prBase;
  bool fork = false;
  List<String> labels = <String>[];
  if (o.pr != null) {
    final ProcessResult view = Process.runSync('gh', <String>[
      'pr',
      'view',
      '${o.pr}',
      '--repo',
      o.repo,
      '--json',
      'headRefOid,baseRefName,headRefName,state,author,labels,isCrossRepository',
    ]);
    if (view.exitCode != 0) {
      stderr.writeln('local_gate: gh pr view ${o.pr}: ${view.stderr}');
      return 70;
    }
    final Map<String, dynamic> pr =
        jsonDecode('${view.stdout}') as Map<String, dynamic>;
    sha = pr['headRefOid'] as String;
    branch = pr['headRefName'] as String?;
    prBase = pr['baseRefName'] as String?;
    fork = pr['isCrossRepository'] == true;
    labels = <String>[
      for (final Object? l in (pr['labels'] as List<dynamic>? ?? <dynamic>[]))
        if (l is Map<String, dynamic>) '${l['name']}',
    ];
    base = o.base ?? 'origin/${pr['baseRefName']}';
    _git(root, <String>[
      'fetch',
      '--quiet',
      'origin',
      'refs/pull/${o.pr}/head',
      '+refs/heads/${pr['baseRefName']}:refs/remotes/origin/${pr['baseRefName']}',
    ]);
    final String fetched = _git(root, <String>['rev-parse', 'FETCH_HEAD']);
    if (fetched != sha) {
      stderr.writeln(
        'local_gate: PR #${o.pr} moved while fetching ($sha -> $fetched); run again',
      );
      return 70;
    }
    // Who may be merged is checked before anything of the PR runs here: a
    // non-allowlisted PR's code is not executed on this machine, and it never
    // gets `gate` (the ruleset's one required status) without the approval
    // label. The allowlist is read from the base ref, not from the PR.
    final ProcessResult listed = Process.runSync('git', <String>[
      'show',
      'origin/${pr['baseRefName']}:$kMergeAllowlistWorkflow',
    ], workingDirectory: root);
    final String? denied = mergeNotPermittedReason(
      author:
          ((pr['author'] as Map<String, dynamic>?)?['login'] as String?) ?? '',
      labels: labels,
      allowlist: listed.exitCode == 0
          ? parseMergeAllowlist('${listed.stdout}')
          : null,
    );
    if (denied != null) {
      stderr.writeln(
        'local_gate: PR #${o.pr} is not permitted to merge: $denied',
      );
      return kLocalGateNotPermitted;
    }
  } else {
    _git(root, <String>['fetch', '--quiet', 'origin']);
    sha = _git(root, <String>['rev-parse', '${o.ref}^{commit}']);
    // Only a commit already on an origin branch (pushed by someone with write
    // access) may be gated by ref; anything else -- a fork PR's head fetched
    // from refs/pull/N/head, say -- goes through --pr and its author check.
    final String onOrigin = _git(root, <String>[
      'branch',
      '--remotes',
      '--contains',
      sha,
      '--list',
      'origin/*',
    ]);
    if (onOrigin.isEmpty) {
      stderr.writeln(
        'local_gate: $sha is on no origin branch; gate a pull request with '
        '--pr=<N> (the PR author is checked against the merge allowlist)',
      );
      return kLocalGateNotPermitted;
    }
    final String ref = o.ref!.replaceFirst(
      RegExp(r'^(refs/heads/|origin/)'),
      '',
    );
    if (Process.runSync('git', <String>[
          'rev-parse',
          '--verify',
          '--quiet',
          'refs/remotes/origin/$ref',
        ], workingDirectory: root).exitCode ==
        0) {
      branch = ref;
    }
    base = o.base ?? 'origin/develop';
  }
  final String mergeBase = _git(root, <String>['merge-base', base, sha]);
  final List<String> changed = parsePathList(
    _git(root, <String>['diff', '--name-only', mergeBase, sha]),
  );

  final String commonDir = _git(root, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  final String mainCheckout = Directory(commonDir).parent.path;
  final String workdir =
      o.workdir ??
      '${Directory(mainCheckout).parent.path}/fushi-wt/local-gate-${sha.substring(0, 12)}';
  final Directory logs = Directory(
    '${Directory.systemTemp.path}/fushi-local-gate/${sha.substring(0, 12)}',
  )..createSync(recursive: true);

  // Full suite as shared units, or the fast selection: the decision of the
  // commit's hosted run (see "Units" in the file header).
  final ProcessResult workflowAtSha = Process.runSync('git', <String>[
    'show',
    '$sha:.github/workflows/main.yml',
  ], workingDirectory: root);
  final String mainWorkflow = workflowAtSha.exitCode == 0
      ? '${workflowAtSha.stdout}'
      : '';
  String? fullReason = hostedFullReason(
    pullRequest: o.pr != null,
    baseRef: prBase,
    fork: fork,
    labels: labels,
    changed: changed,
    pattern: parseFullSuitePattern(mainWorkflow),
  );
  final int? unitTotal = parseUnitShardCount(mainWorkflow);
  final bool unitsSupported =
      unitTotal != null &&
      Process.runSync('git', <String>[
            'cat-file',
            '-e',
            '$sha:fushi/tool/unit_status_ci.dart',
          ], workingDirectory: root).exitCode ==
          0;
  if (fullReason == null && unitsSupported) {
    // The hosted plan pins the table only on a full run (main.yml unit-plan).
    final List<CommitStatus>? statuses = _readStatuses(o.repo, sha);
    if (statuses != null && pinnedTable(statuses) != null) {
      fullReason = 'the hosted run pinned $kUnitTableContext (a full run)';
    }
  }
  final int? units = fullReason != null && unitsSupported ? unitTotal : null;

  stdout.writeln(
    'local_gate: ${o.pr != null ? 'PR #${o.pr} ' : '${o.ref} '}$sha '
    'vs $base (merge base ${mergeBase.substring(0, 12)}), '
    '${changed.length} changed file(s); items: ${o.items.join(', ')}',
  );
  stdout.writeln(
    units != null
        ? '  tests: the full suite as $units units shared with the hosted shards ($fullReason)'
        : fullReason != null
        ? '  tests: the fast selection; the hosted run is full ($fullReason) but this commit predates units'
        : '  tests: the fast selection (the hosted run is the fast gate)',
  );
  stdout.writeln('  worktree $workdir, logs ${logs.path}');
  if (o.dryRun) return 0;

  Future<void> report(String item, GateState state, String description) async {
    stdout.writeln('  [$item] ${state.name}: $description');
    if (!o.postStatus) return;
    final ProcessResult r = await Process.run(
      'gh',
      statusCommand(
        repo: o.repo,
        sha: sha,
        item: item,
        state: state,
        description: description,
      ),
    );
    if (r.exitCode != 0) {
      stderr.writeln('  [$item] could not post the status: ${r.stderr}');
    }
  }

  for (final String item in o.items) {
    await report(item, GateState.pending, 'running on the local scheduler');
  }

  // ---- the throwaway worktree ---------------------------------------------
  final Stopwatch wall = Stopwatch()..start();
  if (Directory(workdir).existsSync()) {
    Process.runSync('git', <String>[
      'worktree',
      'remove',
      '--force',
      workdir,
    ], workingDirectory: root);
  }
  final File setupLog = File('${logs.path}/setup.log');
  if (setupLog.existsSync()) setupLog.deleteSync();
  _Ran setup = await _run(
    'git',
    <String>['worktree', 'add', '--detach', workdir, sha],
    cwd: root,
    log: setupLog,
  );
  if (setup.exitCode == 0) {
    setup = Platform.isWindows
        ? await _run(
            'powershell',
            <String>[
              '-NoProfile',
              '-ExecutionPolicy',
              'Bypass',
              '-File',
              'tool/setup_worktree.ps1',
            ],
            cwd: workdir,
            log: setupLog,
          )
        : await _run(
            resolveBash(),
            <String>['tool/bootstrap.sh'],
            cwd: workdir,
            log: setupLog,
          );
  }
  if (setup.exitCode == 0) {
    setup = await _run(
      Platform.resolvedExecutable,
      <String>['tool/gen_i18n.dart'],
      cwd: '$workdir/fushi',
      log: setupLog,
    );
  }
  if (setup.exitCode != 0) {
    for (final String item in o.items) {
      await report(
        item,
        GateState.error,
        'could not set up the commit (exit ${setup.exitCode}); see setup.log',
      );
    }
    stderr.writeln('local_gate: setup failed, ${setupLog.path}');
    return 70;
  }

  final String dart = Platform.resolvedExecutable;
  final String app = '$workdir/fushi';
  final Map<String, GateVerdict> verdicts = <String, GateVerdict>{};

  Future<void> item(
    String name,
    Future<GateVerdict> Function(File) body,
  ) async {
    if (!o.items.contains(name)) return;
    final Stopwatch t = Stopwatch()..start();
    final File log = File('${logs.path}/$name.log');
    if (log.existsSync()) log.deleteSync();
    GateVerdict v;
    try {
      v = await body(log);
    } on Object catch (e) {
      v = GateVerdict.fail('local_gate error: $e');
    }
    verdicts[name] = v;
    await report(
      name,
      v.ok ? GateState.success : GateState.failure,
      '${v.summary} (${t.elapsed.inMinutes}m${t.elapsed.inSeconds % 60}s)',
    );
  }

  // Cheap and local first, then the scheduler's work side by side.
  await item('format', (File log) async {
    final _Ran r = await _run(
      resolveBash(),
      <String>['tool/dart_format.sh', 'check'],
      cwd: workdir,
      log: log,
    );
    return r.exitCode == 0
        ? const GateVerdict.pass('every owned Dart file is formatted')
        : GateVerdict.fail('dart_format.sh check exit ${r.exitCode}');
  });
  await item('browser-extension', (File log) async {
    final _Ran mirror = await _run(
      'node',
      <String>['tools/browser-extension/scripts/sync-mirrors.mjs', '--check'],
      cwd: workdir,
      log: log,
    );
    if (mirror.exitCode != 0) {
      return GateVerdict.fail('mirror check exit ${mirror.exitCode}');
    }
    final List<String> suites =
        Directory('$workdir/tools/browser-extension')
            .listSync()
            .whereType<File>()
            .map((File f) => f.uri.pathSegments.last)
            .where((String n) => n.endsWith('.test.js'))
            .toList()
          ..sort();
    final _Ran tests = await _run(
      'node',
      <String>['--test', ...suites],
      cwd: '$workdir/tools/browser-extension',
      log: log,
    );
    return judgeNodeTests(tests.exitCode, tests.output);
  });
  await Future.wait(<Future<void>>[
    item('analyze', (File log) async {
      final _Ran r = await _run(
        dart,
        <String>[
          'tool/dist_test.dart',
          '--priority=gate',
          '--analyze',
          // The run's logs outlive the throwaway worktree.
          '--output-dir=${logs.path}/dist-analyze',
        ],
        cwd: app,
        log: log,
      );
      return judgeDistAnalyze(r.exitCode, r.output);
    }),
    item('tests', (File log) async {
      if (units != null) {
        return _runUnits(
          o: o,
          sha: sha,
          total: units,
          app: app,
          dart: dart,
          logs: logs,
          log: log,
        );
      }
      final _Ran selected = await _run(
        dart,
        <String>[
          'tool/pre_push_check.dart',
          '--base=$mergeBase',
          '--list',
          '--app-tests-only',
          '--hub-limit=1000000',
        ],
        cwd: app,
        log: log,
      );
      if (selected.exitCode != 0) {
        return GateVerdict.fail(
          'pre_push_check --list exit ${selected.exitCode}',
        );
      }
      final String? mismatch = prePushListMismatch(selected.output);
      if (mismatch != null) return GateVerdict.fail(mismatch);
      final _Ran scoped = await _run(
        dart,
        <String>['tool/tests_for_changes.dart', '--scope-guards'],
        cwd: app,
        log: log,
      );
      if (scoped.exitCode != 0) {
        return GateVerdict.fail(
          'tests_for_changes --scope-guards exit ${scoped.exitCode}',
        );
      }
      final List<String> files = <String>{
        ...parsePrePushList(selected.output),
        ...parsePathList(scoped.output),
      }.toList()..sort();
      if (files.isEmpty) return const GateVerdict.fail('no test selected');
      final File list = File('${logs.path}/tests.txt')
        ..writeAsStringSync('${files.join('\n')}\n');
      final _Ran r = await _run(
        dart,
        <String>[
          'tool/dist_test.dart',
          '--priority=gate',
          '--files-from=${list.path}',
          '--output-dir=${logs.path}/dist-tests',
          '--exclude-tags',
          'golden',
        ],
        cwd: app,
        log: log,
      );
      return judgeDistTest(r.exitCode, r.output);
    }),
    item('packages', (File log) async {
      final List<String> packages = changedPackages(
        changed,
        (String p) => Directory('$workdir/$p/test').existsSync(),
      );
      if (packages.isEmpty) {
        return const GateVerdict.pass(
          'no workspace package with tests changed',
        );
      }
      final List<String> passed = <String>[];
      for (final String p in packages) {
        final _Ran r = await _run(
          dart,
          <String>[
            'tool/dist_test.dart',
            '--priority=gate',
            '--package=$p',
            '--output-dir=${logs.path}/dist-${p.replaceAll('/', '-')}',
          ],
          cwd: app,
          log: log,
        );
        final GateVerdict v = judgeDistTest(r.exitCode, r.output);
        if (!v.ok) return GateVerdict.fail('$p: ${v.summary}');
        passed.add('${p.substring('packages/'.length)} ${v.summary}');
      }
      return GateVerdict.pass(passed.join('; '));
    }),
  ]);

  if (!o.keep) {
    Process.runSync('git', <String>[
      'worktree',
      'remove',
      '--force',
      workdir,
    ], workingDirectory: root);
  }
  final bool green = o.items.every((String i) => verdicts[i]?.ok ?? false);
  // `gate` only when the whole gate ran: an --only subset is not the gate.
  final bool whole = o.items.length == kLocalGateItems.length;
  if (green && whole && o.postStatus) {
    final ProcessResult r = await Process.run(
      'gh',
      gateStatusCommand(
        repo: o.repo,
        sha: sha,
        description:
            'every local-gate item green in '
            '${wall.elapsed.inMinutes}m${wall.elapsed.inSeconds % 60}s',
      ),
    );
    stdout.writeln(
      r.exitCode == 0
          ? '  [gate] success (local)'
          : '  [gate] could not post: ${r.stderr}',
    );
    if (o.cancelHosted && branch != null) {
      final ProcessResult list = await Process.run('gh', <String>[
        'run',
        'list',
        '--repo',
        o.repo,
        '--branch',
        branch,
        '--limit',
        '200',
        '--json',
        'databaseId,status,headBranch',
      ]);
      if (list.exitCode == 0) {
        final List<int> ids = hostedRunsToCancel(
          (jsonDecode('${list.stdout}') as List<dynamic>)
              .cast<Map<String, dynamic>>(),
          branch,
        );
        for (final int id in ids) {
          await Process.run('gh', <String>[
            'run',
            'cancel',
            '$id',
            '--repo',
            o.repo,
          ]);
        }
        stdout.writeln(
          '  cancelled ${ids.length} hosted run(s) of $branch still queued / running',
        );
      }
    }
  }
  stdout.writeln(
    'LOCAL GATE: ${green ? 'PASSED' : 'FAILED'} - $sha in '
    '${wall.elapsed.inMinutes}m${wall.elapsed.inSeconds % 60}s; '
    '${o.items.map((String i) => '$i ${verdicts[i]?.ok ?? false ? 'ok' : 'red'}').join(', ')}',
  );
  return green ? 0 : 1;
}

/// Every status of [sha], or null when gh cannot list them (the caller must
/// then treat no unit as green and pin nothing).
List<CommitStatus>? _readStatuses(String repo, String sha) {
  final ProcessResult r = Process.runSync(
    'gh',
    statusListCommand(repo: repo, sha: sha),
  );
  if (r.exitCode != 0) {
    stderr.writeln('  [units] could not list the statuses: ${r.stderr}');
    return null;
  }
  try {
    return parseStatusLines('${r.stdout}');
  } on FormatException catch (e) {
    stderr.writeln('  [units] unreadable statuses: ${e.message}');
    return null;
  }
}

/// The tests item on a full run: the units of the full suite, shared with the
/// hosted shards (see "Units" in the file header).
Future<GateVerdict> _runUnits({
  required LocalGateOptions o,
  required String sha,
  required int total,
  required String app,
  required String dart,
  required Directory logs,
  required File log,
}) async {
  Future<String?> gh(List<String> args) async {
    final ProcessResult r = await Process.run('gh', args);
    log.writeAsStringSync(
      '\$ gh ${args.join(' ')}\n${r.stdout}${r.stderr}-> exit ${r.exitCode}\n',
      mode: FileMode.append,
    );
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  // ---- the timing table: the pinned one, else pin the newest pick ---------
  final List<CommitStatus>? first = _readStatuses(o.repo, sha);
  if (first == null) {
    return const GateVerdict.fail('could not read the commit statuses');
  }
  final String table;
  final String? pinned = pinnedTable(first);
  if (pinned != null) {
    table = pinned;
  } else {
    final File out = File('${logs.path}/pick.out');
    if (out.existsSync()) out.deleteSync();
    final _Ran pick = await _run(
      resolveBash(),
      <String>['tool/test_flow/suite_timings_ci.sh', 'pick'],
      cwd: app,
      log: log,
      environment: <String, String>{
        'GITHUB_OUTPUT': out.path.replaceAll(r'\', '/'),
        'GITHUB_REPOSITORY': o.repo,
      },
    );
    final RegExpMatch? picked = out.existsSync()
        ? RegExp(
            r'^artifact=(\d*)\s*$',
            multiLine: true,
          ).firstMatch(out.readAsStringSync())
        : null;
    if (pick.exitCode != 0 || picked == null) {
      return GateVerdict.fail('suite_timings_ci.sh pick exit ${pick.exitCode}');
    }
    final String pickedLabel = tableLabel(picked.group(1));
    List<CommitStatus> after = first;
    if (o.postStatus) {
      await gh(
        tablePinCommand(
          repo: o.repo,
          sha: sha,
          table: pickedLabel,
          by: 'local',
        ),
      );
      // Re-read: a hosted plan that pinned first wins (pinnedTable: oldest).
      after = _readStatuses(o.repo, sha) ?? first;
    }
    table = pinnedTable(after) ?? pickedLabel;
  }
  String? tablePath;
  final String artifact = tableArtifactId(table)!;
  if (artifact.isNotEmpty) {
    final String? runId = (await gh(<String>[
      'api',
      'repos/${o.repo}/actions/artifacts/$artifact',
      '--jq',
      '.workflow_run.id',
    ]))?.trim();
    final Directory dir = Directory('${logs.path}/suite-timings');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    if (runId == null ||
        runId.isEmpty ||
        await gh(<String>[
              'run',
              'download',
              runId,
              '--repo',
              o.repo,
              '--name',
              'suite-timings',
              '--dir',
              dir.path,
            ]) ==
            null ||
        !File('${dir.path}/suite_timings.json').existsSync()) {
      return GateVerdict.fail('could not download the pinned table $table');
    }
    tablePath = '${dir.path}/suite_timings.json';
  }

  // ---- the partition, by the commit's own code (as its hosted shards) ----
  final _Ran part = await _run(
    dart,
    <String>[
      'tool/unit_status_ci.dart',
      'partition',
      '--total=$total',
      if (tablePath != null) '--suite-timings=$tablePath',
    ],
    cwd: app,
    log: File('${logs.path}/units-partition.log'),
  );
  final String json = const LineSplitter()
      .convert(part.output)
      .lastWhere((String l) => l.startsWith('{'), orElse: () => '');
  if (part.exitCode != 0 || json.isEmpty) {
    return GateVerdict.fail('unit_status_ci partition exit ${part.exitCode}');
  }
  final Map<String, dynamic> parsed = jsonDecode(json) as Map<String, dynamic>;
  final String digest = parsed['digest'] as String;
  final List<List<String>> shards = <List<String>>[
    for (final Object? s in parsed['shards'] as List<dynamic>)
      (s as List<dynamic>).cast<String>(),
  ];
  if (shards.length != total) {
    return GateVerdict.fail(
      'partition has ${shards.length} shards, not $total',
    );
  }
  stdout.writeln('  [units] $total units, table $table, digest $digest');

  // ---- claim, run, post ---------------------------------------------------
  final String? checkRuns = await gh(<String>[
    'api',
    '--paginate',
    'repos/${o.repo}/commits/$sha/check-runs?per_page=100',
    '--jq',
    '.check_runs[] | {name, status} | @json',
  ]);
  final Set<int> hostedRunning = checkRuns == null
      ? <int>{}
      : hostedRunningUnits(<Map<String, dynamic>>[
          for (final String l in const LineSplitter().convert(checkRuns))
            if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, dynamic>,
        ], total);
  final List<int> queue = unitClaimOrder(total, hostedRunning);
  final List<int> ranHere = <int>[];
  final List<int> greenElsewhere = <int>[];
  final Map<int, String> red = <int, String>{};

  Future<void> worker() async {
    while (queue.isNotEmpty) {
      final int i = queue.removeAt(0);
      final List<CommitStatus>? now = _readStatuses(o.repo, sha);
      if (now != null &&
          unitGreen(now, index: i, total: total, digest: digest)) {
        greenElsewhere.add(i);
        stdout.writeln('  [units] ${unitContext(i, total)} already green');
        continue;
      }
      stdout.writeln(
        '  [units] ${unitContext(i, total)}: running ${shards[i].length} suites'
        '${hostedRunning.contains(i) ? ' (the hosted shard is running it too)' : ''}',
      );
      final File list = File('${logs.path}/unit-$i-of-$total.txt')
        ..writeAsStringSync('${shards[i].join('\n')}\n');
      final _Ran r = await _run(
        dart,
        <String>[
          'tool/dist_test.dart',
          '--priority=gate',
          '--files-from=${list.path}',
          '--output-dir=${logs.path}/dist-unit-$i-of-$total',
          '--exclude-tags',
          kUnitExcludeTags,
        ],
        cwd: app,
        log: File('${logs.path}/unit-$i-of-$total.log'),
      );
      final GateVerdict v = judgeUnitRun(
        r.exitCode,
        r.output,
        files: shards[i].length,
      );
      stdout.writeln('  [units] ${unitContext(i, total)}: $v');
      if (!v.ok) {
        // Never written to the unit's status: the hosted shard may green it.
        red[i] = v.summary;
        continue;
      }
      ranHere.add(i);
      if (o.postStatus) {
        await gh(
          unitStatusCommand(
            repo: o.repo,
            sha: sha,
            index: i,
            total: total,
            description: unitDescription(
              digest: digest,
              table: table,
              by: 'local',
              detail: v.summary,
            ),
          ),
        );
      }
    }
  }

  await Future.wait(<Future<void>>[
    for (int w = 0; w < kLocalGateUnitConcurrency; w++) worker(),
  ]);

  // ---- the verdict: every unit success for one digest --------------------
  final List<CommitStatus> last =
      _readStatuses(o.repo, sha) ?? <CommitStatus>[];
  final String? covering = fullyGreenDigest(last, total: total, prefer: digest);
  // With statuses posted, only what GitHub shows counts (a post that failed
  // is not a green unit); with --no-status, the units run green here count.
  final bool countLocal = !o.postStatus;
  final List<int> missing = <int>[
    for (int i = 0; i < total; i++)
      if (!(countLocal && ranHere.contains(i)) &&
          !unitGreen(last, index: i, total: total, digest: digest))
        i,
  ];
  ranHere.sort();
  greenElsewhere.sort();
  final String who =
      'ran here: ${ranHere.isEmpty ? '-' : ranHere.join(',')}; '
      'green elsewhere: ${greenElsewhere.isEmpty ? '-' : greenElsewhere.join(',')}';
  if (covering != null || (countLocal && missing.isEmpty)) {
    return GateVerdict.pass(
      '$total/$total units green (digest ${covering ?? digest}; $who)',
    );
  }
  return GateVerdict.fail(
    '${total - missing.length}/$total units green (digest $digest; $who); '
    'not green: ${missing.map((int i) => '$i${red[i] == null ? '' : ' (${red[i]})'}').join(', ')}',
  );
}
