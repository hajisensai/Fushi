// Pre-push check: the parts of CI a local run can reproduce cheaply, in one
// command, so that "it passed locally" means "CI will not turn red on it".
//
//   dart tool/pre_push_check.dart [--base=<ref>] [--list] [--quick|--wide]
//                                     [--skip-analyze] [--parallel]
//                                     [--concurrency=4] [--batch-size=20]
//                                     [--gate=1] [--gate-timeout-min=0]
//                                     [--no-lease] [--max-minutes=90]
//                                     [--allow-flutter-mismatch]
//                                     [--app-tests-only] [--hub-limit=40]
//                                     [--files <paths...> | --files-from=<list>]
//
// Also the PR fast gate (main.yml's affected-tests job, 2026-11-18): there it
// runs with --gate=0 --skip-analyze --app-tests-only and --hub-limit lifted,
// because a PR to develop no longer runs the sharded suite (that runs on
// develop after the merge, and on demand). The selection below is therefore
// what stands between a PR and develop: a rule dropped here is dropped there.
//
// Resource budget (2026-09-30: three agents running this at once took a 32 GB
// machine down to ~1 GB free; one run was 4-6 GB because `flutter test` ran at
// the default concurrency -- a dozen flutter_testers on 16 cores -- alongside a
// full `flutter analyze`, and load-induced 30 s timeouts then failed the verdict):
//   * tests run with --concurrency=4, in batches of at most --batch-size files;
//   * analyze runs after the tests, not alongside (--parallel restores the old
//     overlap for a machine nobody else is using);
//   * every `flutter test` batch and every analyze holds the machine-wide
//     heavy-run lease (the machine's scheduler, tool/sched/, shared with
//     tool/heavy.dart and flutter_test_failures.dart): a slot whose memory
//     booking fits next to the others', and the worktree's build/ to itself. Steps queue
//     first come, first served until admitted; only an explicit
//     --gate-timeout-min=N fails a step not admitted in time. The old
//     process-counting gate ran "anyway" and raced, which is how the machine
//     ran out of memory. --gate=0 turns the lease off;
//   * the tool runs in a Windows Job Object: below-normal priority, and its
//     whole process tree dies with it -- no memory ceiling on the tool
//     itself (heavy_job.dart joinHeavyJob, BUG-5877: inside its steps'
//     ceiling it was starved by them). --gate=0 drops the job too;
//     --no-lease (for a caller that schedules runs itself, such as
//     mac-offload's slots) drops the lease and the steps' ceilings but keeps
//     the priority and the kill-on-exit;
//   * every step's processes are its own (test_flow/step_processes.dart: a
//     nested Job Object on Windows with the step's ceiling -- this machine's
//     limit, heavy_job.dart heavyLocalJobCapMb; a process group on
//     macOS / Linux), and whatever they leave behind is
//     ended when they exit and before the next step starts (2026-11-29: the
//     full analyze ran under the test ceiling, died on it, and its orphaned
//     analysis server sat in the job through the next two analyzes).
//     Every subprocess starts through _spawn, which puts it there;
//   * --max-minutes (0 disables) caps the time the tool's own subprocesses run
//     (gate waits excluded): past it the running subprocess trees are killed and
//     the verdict is FAILED. A session that dies mid-run leaves this tool behind;
//     without the cap it kept starting new batches for hours.
//
// Why (upstream 2026-09-20..30): agents ran `flutter analyze` + hand-picked tests
// before pushing, yet CI went red. analyze failed once in 10 days; of the 36 PRs
// whose CI caught a regression they introduced, 15 were red only on source-scan
// guards and 3 on guards plus other tests. Those guards name the files they
// scan by path literal (tool/tests_for_changes.dart derives them), or scan whole
// trees (each declares its scan scope with `// tests-for-changes: <glob>`; the
// rules used to run a hand-kept batch of them only AFTER merging). This tool
// runs, in order:
//   0. toolchain: the local Flutter must be the version CI installs (fushi/.fvmrc);
//   1. app tests: the tests whose declared scan scope the change touches +
//      path-literal-triggered tests
//      (tests_for_changes, Dart trees included) + tests importing a changed
//      library / helper + changed test files -- first, because the guards are
//      where the regressions were caught;
//   2. tests of changed packages (as main.yml's package loop / server-gate);
//   3. the JS suites when JS / assets / the extension changed;
//   4. full `flutter analyze` in fushi/ (analyzing only changed files misses
//      callers broken by an API change), plus `dart analyze` of the pure-Dart
//      packages CI analyzes separately when they changed.
//   5. the other gates CI runs on every push, each when the workflow's own
//      path filter says the change triggers it: Rust / Dart format, the
//      history and shallow-fetch guards, the Claude hook and tool/ Python
//      tests, the release policy, the fushi_lints gate, the leaderboard
//      worker's tests, the goldens, the quick profile tests of the changed
//      native libraries. They run the command lines of the workflow step
//      itself, in the step's directory and environment
//      (test_flow/pre_push_ci_gates.dart is the ledger of which CI step is
//      which local step and which stay on CI and why;
//      test/tools/pre_push_ci_gate_parity_guard_test.dart fails when a
//      workflow gains a job or a step that is not in it). 2026-11-29: Rust
//      format was red on develop because nothing here ran it.
// The order above is the reading order; a run starts the cheap gates of 5
// first. Which gates run is decided in one place
// (test_flow/pre_push_gate_plan.dart: scheduledGates / runGates) and every
// step is started from there.
// Every Flutter test batch is judged by exit code AND executed count (BUG-1157).
// A batch that stops while a suite is loading is ended after minutes, the
// suite named, and what had not finished is run once more
// (test_flow/suite_load_stall.dart).
// The full sharded suite still runs on CI; this is the cheap, high-yield subset.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ci_config_candidates.dart' show selectCiConfigGuards;
import 'sched/sched_client.dart';
import 'sched/sched_entry.dart';
import 'test_flow/ci_workflows.dart';
import 'test_flow/flutter_sdk_executables.dart';
import 'test_flow/git_changed_paths.dart';
import 'test_flow/flutter_test_failure_filter.dart';
import 'test_flow/heavy_budget.dart';
import 'test_flow/heavy_history.dart';
import 'test_flow/heavy_job.dart';
import 'test_flow/heavy_sdk_check.dart' show readPinnedFlutterVersion;
import 'test_flow/host_native_libs.dart';
import 'test_flow/pre_push_ci_gates.dart';
import 'test_flow/pre_push_gate_plan.dart';
import 'test_flow/pre_push_batches.dart';
import 'test_flow/pre_push_selection.dart';
import 'test_flow/step_processes.dart';
import 'test_flow/suite_load_stall.dart';
import 'test_flow/suite_timings.dart' show kSuiteTimingsPath, readSuiteTimings;
import 'test_flow/test_entry.dart';
import 'test_flow/test_file_shards.dart' show TestFileShard;
import 'tests_for_changes.dart'
    show
        RepoFs,
        TestTriggerFace,
        buildReferenceIndex,
        changeTriggersReference,
        extractRepoPathReferences,
        globToRegExp,
        locateRepoRoot,
        normalizeChangedPath;

class _Step {
  _Step(this.name, this.ok, this.detail, this.elapsed);
  final String name;
  final bool ok;
  final String detail;
  final Duration elapsed;
}

/// The machine-wide heavy-run lease (the scheduler, sched/sched_entry.dart) around every
/// Flutter test batch and analyze: a free slot and, for test batches, this
/// worktree's build/ to itself. Steps queue until admitted; only with an
/// explicit --gate-timeout-min=N does a step that is never admitted fail (it
/// is not run "anyway": that is what took the machine down); --gate=0 and
/// --no-lease turn the lease off.
class _Leases {
  _Leases({required this.enabled, required this.waitMax, required this.root});

  final bool enabled;
  final Duration? waitMax;
  final String root;
  final List<String> notes = <String>[];

  /// Set when a step was not admitted: the machine is busy, so the remaining
  /// steps are not queued for another --gate-timeout-min each (that is hours).
  bool _refused = false;

  /// What the native libraries step waited for the worktree lock: the first
  /// lease after it gets only what is left of [waitMax] (one limit for both
  /// waits, as tool/heavy.dart does).
  Duration _carried = Duration.zero;

  /// Records [waited] (an earlier wait of this run) against the next lease.
  void carryWait(Duration waited) => _carried += waited;

  /// Runs one step under the lease of its [kind] with processes of its own
  /// (test_flow/step_processes.dart), which [body] hands to every process it
  /// starts ([_spawn]): the step has its kind's memory ceiling -- an analyze
  /// 16 GB, a test batch 12 GB -- and whatever it leaves behind (an analysis
  /// server orphaned by a crashed `flutter analyze`, a lingering
  /// flutter_tester) is ended before the next step starts. The steps of a
  /// lane run strictly one after another, so the budget books one of them at
  /// a time.
  Future<(bool, String)> run(
    HeavyKind kind,
    String what,
    Future<(bool, String)> Function(StepProcesses steps) body,
  ) async {
    if (!enabled) return inStepProcesses(body);
    if (_refused) {
      return (false, 'not run: an earlier step was not admitted');
    }
    final HeavyNeed need = heavyNeedFor(kind);
    final String label = 'pre-push $what';
    final Duration? limit = heavyRemainingWait(waitMax, _carried);
    _carried = Duration.zero;
    // One connection per step: this tool ends by setting exitCode, and an
    // open connection would keep it alive.
    final SchedEntry entry;
    try {
      entry = await SchedEntry.open(
        label,
        log: (String l) => stdout.writeln('   $l'),
      );
    } on SchedUnavailable catch (e) {
      _refused = true;
      notes.add('$what not run: $e');
      return (false, 'not run: $e (see gate notes)');
    }
    final SchedHeld lease;
    try {
      lease = await entry.holdHere(
        SchedLeaseRequest(
          kind: kind,
          label: label,
          cwd: root,
          worktreeRoot: root,
          bookMb: need.bookedMb,
          capMb: need.capMb,
          light: need.light,
          worktreeExclusive: need.worktreeExclusive,
          waitMax: limit,
          via: kHeavyViaPrePush,
        ),
        log: (String l) => stdout.writeln('   $l'),
      );
    } on Object catch (e) {
      await entry.close();
      final String? why = switch (e) {
        SchedHopeless() || HeavyWaitTimeout() => '$e',
        SchedUnavailable() => '$e',
        _ => null,
      };
      if (why == null) rethrow;
      _refused = true;
      notes.add('$what not admitted: $why');
      return (
        false,
        e is SchedUnavailable
            ? 'not run: $e (see gate notes)'
            : 'not run: not admitted, the machine had no room within '
                  '${waitMax?.inMinutes} min (see gate notes)',
      );
    }
    if (lease.skipReason != null && notes.isEmpty) {
      notes.add('no lease taken (${lease.skipReason})');
    }
    if (lease.waited.inSeconds >= 30) {
      notes.add('$what waited ${lease.waited.inMinutes} min for the machine');
    }
    final Stopwatch held = Stopwatch()..start();
    // The step's ceiling, on the step's own job: this machine's limit, not
    // the kind's number (heavy_job.dart heavyLocalJobCapMb, BUG-5862). This
    // tool is never under it (heavy_job.dart joinHeavyJob, BUG-5877); CI /
    // FUSHI_HEAVY=off get no ceiling (HeavyStepJob.open).
    final StepProcesses steps = StepProcesses(
      capMb: heavyLocalJobCapMb(need.capMb),
    );
    // A step that throws counts as failed in the history line.
    int exitCode = 1;
    try {
      // A test batch loads the prebuilt native libraries: made to match
      // before the gates, but another entry point of this checkout may have
      // swapped them while the batch queued. Its lease holds the worktree
      // lock from here on: check again, prepare again when they do not
      // match, fail the step when they cannot be (as heavy.dart does once
      // admitted, the same function).
      if (kind == HeavyKind.test) {
        final HostNativeLibsResult? native =
            await recheckHostNativeLibsAdmitted(
              holdsWorktreeLock: lease.holdsWorktreeLock,
              repoRoot: root,
              log: (String l) => stdout.writeln('   $l'),
            );
        if (native != null && !native.ok) return (false, native.message);
        if (native != null && native.prepared) {
          notes.add('$what: ${native.message}');
        }
      }
      final (bool, String) result = await body(steps);
      exitCode = result.$1 ? 0 : 1;
      return result;
    } finally {
      // What the step left behind ends before the next step starts.
      await steps.close();
      // The step's own peak; the tool-wide one is a high-water mark over
      // every step so far and said nothing about this one.
      final int? peak = steps.peakMb();
      await lease.release(exitCode: exitCode, peakMb: peak, ran: held.elapsed);
      await entry.close();
      // A holder of the machine-wide queue like a heavy.dart run: one
      // history line (heavy.dart --stats / --replay); none without a slot.
      if (lease.slot != null) {
        appendHeavyHistory(
          heavyStateDir(),
          heavyHolderEntry(
            via: kHeavyViaPrePush,
            need: need,
            label: label,
            cwd: root,
            queued: lease.waited,
            ran: held.elapsed,
            exitCode: exitCode,
            peakMb: peak,
          ),
        );
      }
      final int? cap = steps.capMb;
      if (peak != null && cap != null && heavyCapHit(peak, cap)) {
        notes.add(
          'MEMORY CAP HIT during $what ($peak of $cap MB): its '
          'failures can come from the ceiling, not from the code',
        );
      }
    }
  }
}

/// --max-minutes: the time the tool's own subprocesses run, gate waits
/// excluded. Past the limit the running subprocesses are ended with all they
/// started ([StepProcesses.end]) and no further step starts.
class _Budget {
  _Budget(this.limit);

  final Duration limit;
  final Stopwatch _active = Stopwatch();
  final Map<Process, StepProcesses> _running = <Process, StepProcesses>{};
  Timer? _timer;
  bool exceeded = false;
  int killed = 0;

  /// Registers [p], started through [steps], waits for its exit code and
  /// ends what it left behind.
  Future<int> run(StepProcesses steps, Process p) async {
    _running[p] = steps;
    if (_running.length == 1) _active.start();
    if (limit > Duration.zero) {
      _timer ??= Timer.periodic(const Duration(seconds: 15), (_) => _check());
    }
    try {
      return await p.exitCode;
    } finally {
      _running.remove(p);
      if (_running.isEmpty) _active.stop();
      await steps.end(p);
    }
  }

  void _check() {
    if (exceeded || _active.elapsed <= limit) return;
    exceeded = true;
    stdout.writeln(
      '   budget: subprocesses have run '
      '${_active.elapsed.inMinutes} min > ${limit.inMinutes}; killing them',
    );
    for (final MapEntry<Process, StepProcesses> r
        in _running.entries.toList()) {
      killed++;
      unawaited(r.value.end(r.key));
    }
  }

  void dispose() => _timer?.cancel();
}

/// The run's budget; main replaces it with the --max-minutes one.
_Budget _budget = _Budget(Duration.zero);

Future<void> main(List<String> args) async {
  final RepoFs fs = RepoFs(locateRepoRoot(Directory.current));
  final String root = fs.root.path;
  final bool listOnly = args.contains('--list');
  final bool skipAnalyze = args.contains('--skip-analyze');
  final bool parallel = args.contains('--parallel');
  final bool allowMismatch = args.contains('--allow-flutter-mismatch');
  final int concurrency = _intArg(args, '--concurrency=', 4);
  final int batchSize = _intArg(args, '--batch-size=', 20);
  final bool noLease = args.contains('--no-lease');
  final _Leases gate = _Leases(
    enabled: !noLease && _intArg(args, '--gate=', 1) > 0,
    waitMax: _intArg(args, '--gate-timeout-min=', 0) > 0
        ? Duration(minutes: _intArg(args, '--gate-timeout-min=', 0))
        : null,
    root: root,
  );
  // A typical run is 3-15 minutes of subprocess time.
  _budget = _Budget(Duration(minutes: _intArg(args, '--max-minutes=', 90)));
  String? base;
  List<String>? explicitFiles;
  TestFileShard? fileShard;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a.startsWith('--base=')) base = a.substring('--base='.length);
    if (a.startsWith('--file-shard=')) {
      final String raw = a.substring('--file-shard='.length);
      fileShard = TestFileShard.tryParse(raw);
      if (fileShard == null) {
        _fail('invalid --file-shard=$raw (expected <index>/<total>, 0-based)');
      }
    }
    if (a.startsWith('--files-from=')) {
      // One path per line; for change sets too long for a command line.
      explicitFiles = File(a.substring('--files-from='.length))
          .readAsLinesSync()
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty)
          .toList();
    }
    if (a == '--files') {
      explicitFiles = args.sublist(i + 1);
      break;
    }
  }

  // ---- changed files ------------------------------------------------------
  final List<String> changed =
      (explicitFiles ?? _changedFromGit(root, base))
          .map((String raw) => normalizeChangedPath(raw, fs))
          .toSet()
          .toList()
        ..sort();
  if (changed.isEmpty) {
    stdout.writeln(
      'pre-push: no changed files against the merge base; nothing to check.',
    );
    return;
  }

  // ---- CI gates a local run reproduces -------------------------------------
  // Each is due when the workflow that owns it would start for these files
  // (test_flow/pre_push_ci_gates.dart; the workflows' own path filters).
  // --app-tests-only: the caller is CI's affected-tests job, where every
  // other gate is a job of its own. Share compilation on the Linux runner.
  final bool appTestsOnly = args.contains('--app-tests-only');
  final Map<String, CiWorkflow> workflows = readCiWorkflows(root);
  final Set<LocalGate> due = appTestsOnly
      ? <LocalGate>{}
      : localGatesDue(changed, workflows);

  // ---- selection ----------------------------------------------------------
  final Map<String, String> testSources = <String, String>{};
  final Map<String, TestTriggerFace> index = buildReferenceIndex(
    fs,
    onTest: (String path, String source) => testSources[path] = source,
  );
  // Budget mode (default) keeps the local run to a few minutes; --wide uses
  // tests_for_changes' full rule (siblings + any-size directories, all import
  // hubs), which on real PRs selected 600-1500 test files.
  final bool wide = args.contains('--wide');
  // --quick: guards only (scan scope + exact path + via-helper + changed tests), no
  // import expansion -- for iterating; run the default mode before pushing.
  final bool quick = args.contains('--quick');
  final int maxDirFiles = _intArg(args, '--max-dir-files=', 60);
  final int hubLimit = _intArg(args, '--hub-limit=', 40);
  final Map<String, int> dirFiles = <String, int>{};
  int dirFileCount(String rel) => dirFiles.putIfAbsent(
    rel,
    () => Directory(
      '$root/$rel',
    ).listSync(recursive: true, followLinks: false).whereType<File>().length,
  );
  bool triggers(String c, String ref) => wide
      ? changeTriggersReference(c, ref, fs)
      : budgetTrigger(
          c,
          ref,
          isDirectory: fs.isDirectory,
          dirFileCount: dirFileCount,
          maxDirFiles: maxDirFiles,
        );
  // Path literals go through the budget rule; a declared scan scope
  // (`// tests-for-changes: <glob>` in the test or a helper it imports
  // relatively) always triggers: that is how a directory-enumerating guard is
  // selected whatever tree it scans. Which guards must declare is enforced by
  // test/tools/scan_scope_declaration_guard_test.dart (2026-12-02: the
  // hand-kept batch table in docs/agent/fast-workflow.md missed
  // regex_declaration_body_guard_test, which scans test/, so a PR that only
  // added a test file did not select it).
  final Map<String, Set<String>> byPath = <String, Set<String>>{};
  final Map<String, Set<String>> byScope = <String, Set<String>>{};
  final Map<String, bool> triggeredScopes = <String, bool>{};
  for (final MapEntry<String, TestTriggerFace> e in index.entries) {
    final Set<String> refs = e.value.triggeringPaths;
    for (final String c in changed) {
      for (final String ref in refs) {
        if (triggers(c, ref)) {
          byPath.putIfAbsent(e.key, () => <String>{}).add(ref);
        }
      }
    }
    for (final String g in e.value.declaredGlobs) {
      if (triggeredScopes.putIfAbsent(
        g,
        () => changed.any(globToRegExp(g).hasMatch),
      )) {
        byScope.putIfAbsent(e.key, () => <String>{}).add(g);
      }
    }
  }
  final int scopeDeclared = index.values
      .where((TestTriggerFace f) => f.declaredGlobs.isNotEmpty)
      .length;
  if (scopeDeclared < 100) {
    _fail(
      'only $scopeDeclared test files declare a scan scope '
      '(`// tests-for-changes:`, expected several hundred): the declaration '
      'parser or the import closure broke',
    );
  }
  final Map<String, String> packageNames = _packageNames(root);
  final Set<String> importKeys = <String>{
    for (final String c in changed)
      ...importKeysForChange(
        c,
        packageNames: packageNames,
        partOwner: File('$root/$c').existsSync() && c.endsWith('.dart')
            ? partOfTarget(File('$root/$c').readAsStringSync())
            : null,
      ),
  };
  final ({Set<String> tests, Set<String> hubs}) impact = indexedImpactTests(
    changed: changed,
    testSources: testSources,
    importKeys: quick ? <String>{} : importKeys,
    hubLimit: wide ? testSources.length : hubLimit,
  );
  final Set<String> byImport = impact.tests;
  // One hop through shared test helpers: many guards read their target via a
  // corpus helper (e.g. test/pages/video_fushi_page_source_corpus.dart), so the
  // path literal lives in the helper, not the test, and tests_for_changes'
  // per-test index cannot see it (replay of 36 regression PRs missed
  // video_orientation_fullscreen_guard_test this way).
  final Set<String> triggeredHelpers = <String>{};
  for (final FileSystemEntity e in Directory(
    '$root/fushi/test',
  ).listSync(recursive: true, followLinks: false)) {
    final String path = e.path.replaceAll('\\', '/');
    if (e is! File || !path.endsWith('.dart') || path.endsWith('_test.dart')) {
      continue;
    }
    final Set<String> refs = extractRepoPathReferences(
      e.readAsStringSync(),
      fs,
    );
    if (changed.any((String c) => refs.any((String r) => triggers(c, r)))) {
      triggeredHelpers.add(path.split('/').last);
    }
  }
  final Set<String> byHelper = <String>{
    for (final MapEntry<String, String> t in testSources.entries)
      if (triggeredHelpers.any(
        (String h) => t.value.contains("/$h'") || t.value.contains("'$h'"),
      ))
        t.key,
  };

  // ci-config-gate's guard tests: the app tests its step greps for (the
  // pattern is read from the step, so there is one copy of it).
  final Set<String> byCiConfig = <String>{};
  if (due.contains(LocalGate.ciConfigGuardTests)) {
    final RegExp? pattern = ciConfigGuardPattern(workflows);
    if (pattern == null) {
      _fail('ci-config-gate.yml: no `grep -rlE` pattern in its guard step');
    }
    byCiConfig.addAll(
      selectCiConfigGuards(
        root,
        testSources.keys.where(
          (String path) => pattern.hasMatch(testSources[path]!),
        ),
        testSources,
      ),
    );
    if (byCiConfig.length < 40) {
      _fail(
        'ci-config-gate guard enumeration found ${byCiConfig.length} test '
        'files (the workflow itself fails under 40)',
      );
    }
  }
  final List<String> allAppTests = <String>{
    ...byScope.keys.where(testSources.containsKey),
    ...byPath.keys.where(testSources.containsKey),
    ...byHelper,
    ...byImport,
    ...byCiConfig,
  }.toList()..sort();
  final List<String> appTests = fileShard == null
      ? allAppTests
      : shardAppTests(
          allAppTests,
          fileShard,
          timings: readSuiteTimings(File('$root/fushi/$kSuiteTimingsPath')),
        );
  final List<String> packages = appTestsOnly
      ? <String>[]
      : (changedTestablePackages(changed)
            .where(
              (String p) => Directory('$root/packages/$p/test').existsSync(),
            )
            .toList()
          ..sort());
  final Set<String> changedPackages = changedTestablePackages(changed);
  final List<String> analyzePackages = changedPackages.isEmpty
      ? <String>[]
      : (changedPackages
            .where(_separatelyAnalyzedPackages(root).contains)
            .toList()
          ..sort());
  final bool js = !appTestsOnly && touchesJsSuites(changed);
  final Set<LocalGate> scheduled = scheduledGates(
    due,
    OwnSelection(
      appTests: appTests.isNotEmpty,
      packageTests: packages.isNotEmpty,
      packageAnalyze: analyzePackages.isNotEmpty,
      jsSuites: js,
      analyze: !skipAnalyze,
    ),
  );

  stdout
    ..writeln(
      'pre-push: ${changed.length} changed file(s), '
      '${quick
          ? 'QUICK (guards only; run without --quick before pushing)'
          : wide
          ? 'wide selection'
          : 'budget selection (--wide for everything)'}',
    )
    ..writeln(
      '  app tests: ${appTests.length}'
      '${fileShard == null ? '' : ' (shard ${fileShard.index}/${fileShard.total} of ${allAppTests.length})'}'
      ' = ${byScope.length} scan-scope + ${byPath.length} path-literal'
      ' + ${byHelper.length} via-helper'
      ' + ${byImport.length} import-impact'
      ' + ${byCiConfig.length} ci-config guards '
      '(deduplicated)',
    )
    ..writeln(
      '  gates this run executes (test_flow/pre_push_gate_plan.dart): '
      '${scheduled.isEmpty ? '-' : scheduled.map((LocalGate g) => g.name).join(', ')}',
    )
    ..writeln(
      impact.hubs.isEmpty
          ? '  import hubs skipped: -'
          : '  import hubs skipped (imported by >$hubLimit tests; the sharded CI '
                'suite covers their importers): ${impact.hubs.join(', ')}',
    )
    ..writeln(
      '  package tests: ${packages.isEmpty ? '-' : packages.join(', ')}',
    )
    ..writeln(
      '  separate dart analyze: '
      '${analyzePackages.isEmpty ? '-' : analyzePackages.join(', ')}',
    )
    ..writeln('  JS suites: ${js ? 'yes' : 'no'}')
    // ~3 s per test file measured on a machine shared by several agents
    // (69 files 218 s, 110 files 334 s); analyze ~2-3 min on an idle machine.
    ..writeln(
      '  estimated: ~${(appTests.length * 3 / 60).ceil()} min app tests '
      '(at most $concurrency concurrent, batches of <=$batchSize)'
      '${skipAnalyze
          ? ''
          : parallel
          ? ', analyze alongside'
          : ' + ~3 min analyze after them'}'
      '${gate.enabled ? '; each step waits for a machine-wide heavy-run slot (dart tool/heavy.dart --status)' : ''}',
    );
  if (listOnly) {
    for (final String t in appTests) {
      final List<String> why = <String>[
        if (byScope.containsKey(t)) 'scope',
        if (byPath.containsKey(t)) 'path',
        if (byHelper.contains(t)) 'helper',
        if (byImport.contains(t)) 'import',
        if (byCiConfig.contains(t)) 'ci-config',
      ];
      stdout.writeln('  $t  [${why.join(',')}]');
    }
    return;
  }

  // ---- run ----------------------------------------------------------------
  // Below-normal priority and no flutter_tester outliving this tool (one
  // held build/native_assets/windows/sqlite3.dll for the next run). No
  // memory ceiling on the tool: each step has its own (_Gate.run).
  if (gate.enabled || noLease) {
    _toolJob = joinHeavyJob(log: stdout.writeln);
  }
  final String flutter = FlutterSdkExecutables.current().flutter();
  final String dart = Platform.resolvedExecutable;
  final List<_Step> steps = <_Step>[];

  steps.add(
    await _timed('toolchain', () async {
      final String? ci = readPinnedFlutterVersion(root);
      final String? local = _localFlutterVersion(flutter);
      if (ci == null || local == null) {
        return (false, 'could not read versions (CI: $ci, local: $local)');
      }
      if (ci != local && !allowMismatch) {
        return (
          false,
          'local Flutter $local != CI $ci: analyzer / lints differ between them. '
              'Run this tool with the $ci SDK\'s dart (it uses the flutter next to it).',
        );
      }
      return (true, 'Flutter $local (CI $ci)');
    }),
  );
  if (!steps.last.ok) return _report(steps);

  // The tests below load the prebuilt native libraries: they must be what
  // this source builds, or the run judges the old Rust code -- a false red
  // (2026-11-30: an SRS kernel change against an older fushi_fsrs.dll), or a
  // regression hidden as green. Prepared when they do not match; no tests
  // run when they cannot be (test_flow/host_native_libs.dart).
  if (scheduled.any(loadsHostNativeLibs)) {
    steps.add(
      await _timed('native libraries', () async {
        // The wait for the worktree lock is bounded as a gate's lease is
        // (--gate-timeout-min); past it the step fails like a lease that was
        // not admitted.
        try {
          final HostNativeLibsResult native = await ensureHostNativeLibs(
            repoRoot: root,
            prepare: runHostNativeStreamed,
            waitMax: gate.waitMax,
          );
          gate.carryWait(native.lockWaited);
          return (native.ok, native.message);
        } on HeavyWaitTimeout catch (e) {
          return (false, e.message);
        }
      }),
    );
    if (!steps.last.ok) return _report(steps);
  }

  // Every step below is one gate of [scheduled], started by runGates
  // (test_flow/pre_push_gate_plan.dart) and by nothing else: the cheap gates
  // first, then the tests, then analyze. Analyze and tests are independent,
  // but each costs 1.5-4 GB: by default the analyze lane starts only after
  // the test lane (measured sequentially: analyze 135 s + 69 test files
  // 218 s). --parallel overlaps them on an idle machine.

  /// The CI steps of [g]: those of the workflows this change starts when the
  /// gate follows a workflow, all of them for a gate of the tool's own
  /// selection.
  List<CiGateStep> ciSteps(LocalGate g) =>
      ciStepsOf(g, workflows, changed: due.contains(g) ? changed : null);

  /// What a gate supplies for the variables CI computes; null with the
  /// reason when it cannot.
  ({Map<String, String>? env, String? missing}) providedEnv(LocalGate g) {
    final Map<String, String> out = <String, String>{};
    for (final String name in providedEnvOf(g)) {
      switch (name) {
        case 'BASE_SHA':
          // CI compares against the pull request's base.
          final String? forkPoint = _mergeBase(root, base);
          if (forkPoint == null) {
            return (env: null, missing: 'no merge base to compare with');
          }
          out[name] = forkPoint;
        default:
          return (env: null, missing: 'nothing here provides $name');
      }
    }
    return (env: out, missing: null);
  }

  /// A gate whose CI steps are nothing but commands: runs each step's own
  /// command lines (read from the workflow), in the step's directory and
  /// environment, each to the end.
  Future<List<_Step>> ciCommandGate(LocalGate g) async {
    final List<CiGateStep> ci = ciSteps(g);
    if (ci.isEmpty) {
      return <_Step>[
        await _timed(g.name, () async => (false, 'no CI step found for $g')),
      ];
    }
    final HeavyKind? leased = leaseKindOf(g);
    final List<_Step> out = <_Step>[];
    for (final CiGateStep s in ci) {
      Future<(bool, String)> body(StepProcesses steps) async {
        final String? no = ciStepNotReproducible(
          s.step,
          provided: providedEnvOf(g),
        );
        if (no != null) return (false, 'cannot run this CI step here: $no');
        final ({Map<String, String>? env, String? missing}) provided =
            providedEnv(g);
        if (provided.env == null) return (false, provided.missing!);
        final String cwd = localDirOfCiStep(s.step, root);
        final String? only = s.coverage.onlyWithout;
        if (only != null && Directory('$cwd/$only').existsSync()) {
          return (true, 'not needed: $only is there');
        }
        final Map<String, String> env = localEnvOfCiStep(
          s.step,
          provided: provided.env!,
        );
        for (final String line in s.step.commands) {
          stdout.writeln('   \$ $line');
          final List<String>? argv = localArgvOfCiCommand(line, cwd, env: env);
          if (argv == null) {
            return (false, 'cannot run this CI command here: $line');
          }
          final int code = await _stream(
            argv.first,
            argv.sublist(1),
            cwd,
            env: env,
            steps: steps,
          );
          if (code != 0) return (false, 'exit $code: $line');
        }
        return (true, '${s.step.commands.length} command(s)');
      }

      final String name = '${s.step.name} [${s.workflow}]';
      out.add(
        await _timed(
          name,
          () => leased == null
              ? inStepProcesses(body)
              : gate.run(leased, name, (StepProcesses steps) => body(steps)),
        ),
      );
    }
    return out;
  }

  /// A gate whose CI step is one `flutter test ...` / `flutter analyze ...`
  /// line: the same arguments, under the lease, with this tool's verdict.
  Future<List<_Step>> ciFlutterGate(LocalGate g) async {
    final List<CiGateStep> ci = ciSteps(g);
    if (ci.isEmpty) {
      return <_Step>[
        await _timed(g.name, () async => (false, 'no CI step found for $g')),
      ];
    }
    final List<_Step> out = <_Step>[];
    for (final CiGateStep s in ci) {
      final String name = '${s.step.name} [${s.workflow}]';
      final String cwd = localDirOfCiStep(s.step, root);
      final String? line = s.step.commands.length == 1
          ? s.step.commands.single
          : null;
      final List<String>? test = line == null
          ? null
          : flutterArgsOfCiCommand(line, 'test');
      final List<String>? analyze = line == null
          ? null
          : flutterArgsOfCiCommand(line, 'analyze');
      final String? no = ciStepNotReproducible(s.step);
      out.add(
        await _timed(name, () {
          if (no != null || (test == null && analyze == null)) {
            return Future<(bool, String)>.value((
              false,
              'cannot run this CI step here: '
                  '${no ?? 'it is not one `flutter test` / `flutter analyze` line'}',
            ));
          }
          if (s.coverage.hostBound && !ciJobRunsOnThisHost(s.job.runsOn)) {
            // The verdict is the job's host's (the goldens' reference
            // images): another host has none to give.
            return Future<(bool, String)>.value((
              true,
              'skipped: CI runs this on ${s.job.runsOn}',
            ));
          }
          stdout.writeln('   \$ $line');
          // --no-pub: the worktree is bootstrapped; resolving the whole
          // workspace again on every run only costs time.
          if (analyze != null) {
            return gate.run(HeavyKind.analyze, name, (
              StepProcesses steps,
            ) async {
              final int code = await _stream(
                flutter,
                <String>['analyze', '--no-pub', ...analyze],
                cwd,
                steps: steps,
              );
              return (code == 0, 'exit $code');
            });
          }
          return gate.run(
            HeavyKind.test,
            name,
            (StepProcesses steps) => _flutterTests(
              flutter,
              cwd,
              const <String>[],
              '$root/.codex-test/pre-push/${g.name}',
              concurrency,
              ciArgs: test!.where((String a) => a != '--no-pub').toList(),
              steps: steps,
            ),
          );
        }),
      );
    }
    return out;
  }

  Future<List<_Step>> appTestSteps() async {
    final List<_Step> out = <_Step>[];
    final List<AppTestRun> batches = planAppTestRuns(
      appTests.map((String t) => t.substring('fushi/'.length)).toList(),
      maxFiles: batchSize,
      linux: Platform.isLinux,
      appTestsOnly: appTestsOnly,
      concurrency: concurrency,
      testSources: testSources,
    );
    for (int i = 0; i < batches.length; i++) {
      final AppTestRun execution = batches[i];
      out.add(
        await _timed(
          'app tests ${i + 1}/${batches.length} (${execution.files.length} files, jobs=${execution.concurrency})',
          () => gate.run(
            HeavyKind.test,
            'app test batch ${i + 1}/${batches.length}',
            (StepProcesses steps) => _flutterTests(
              flutter,
              '$root/fushi',
              execution.files,
              '$root/.codex-test/pre-push/app-$i',
              execution.concurrency,
              ciArgs: execution.args,
              steps: steps,
            ),
          ),
        ),
      );
    }
    return out;
  }

  /// The CI steps that fetch an input the package tests load
  /// ([GateCoverage.provisionsPackageTests]): their command lines, as written
  /// in the workflow, from the step's directory and environment.
  Future<List<_Step>> provisionSteps() async {
    final List<_Step> out = <_Step>[];
    for (final CiGateStep s in ciStepsOf(LocalGate.packageTests, workflows)) {
      if (!s.coverage.provisionsPackageTests) continue;
      out.add(
        await _timed(
          '${s.step.name} [${s.workflow}]',
          () => inStepProcesses((StepProcesses steps) async {
            final String? no = ciStepNotReproducible(
              s.step,
              conditionIsLocalSelection: true,
            );
            if (no != null) return (false, 'cannot run this CI step here: $no');
            final String cwd = localDirOfCiStep(s.step, root);
            final Map<String, String> env = localEnvOfCiStep(s.step);
            for (final String line in s.step.commands) {
              stdout.writeln('   \$ $line');
              final List<String>? argv = localArgvOfCiCommand(
                line,
                cwd,
                env: env,
              );
              if (argv == null) {
                return (false, 'cannot run this CI command here: $line');
              }
              final int code = await _stream(
                argv.first,
                argv.sublist(1),
                cwd,
                env: env,
                steps: steps,
              );
              if (code != 0) return (false, 'exit $code: $line');
            }
            return (true, '${s.step.commands.length} command(s)');
          }),
        ),
      );
    }
    return out;
  }

  Future<List<_Step>> packageTestSteps() async {
    // As the CI job: the inputs first (a red one is its own verdict; the
    // packages that do not load it are still tested), then each package.
    final List<_Step> out = await provisionSteps();
    for (final String p in packages) {
      out.add(
        await _timed(
          'package tests (packages/$p)',
          () => gate.run(
            HeavyKind.test,
            'packages/$p tests',
            (StepProcesses steps) => _flutterTests(
              flutter,
              '$root/packages/$p',
              const <String>[],
              '$root/.codex-test/pre-push/pkg-$p',
              concurrency,
              steps: steps,
            ),
          ),
        ),
      );
    }
    return out;
  }

  // 一次 dart analyze 带上全部包：每起一次分析服务都要重新加载整个 pub workspace
  // 和 fushi_lints 插件（实测每包约 5 分钟），逐包起是 CI 上 build job 超时的根因。
  Future<List<_Step>> packageAnalyzeSteps() async => <_Step>[
    if (analyzePackages.isNotEmpty)
      await _timed(
        'dart analyze (${analyzePackages.map((String p) => 'packages/$p').join(' ')})',
        () => gate.run(HeavyKind.analyze, 'packages analyze', (
          StepProcesses steps,
        ) async {
          final int code = await _stream(
            dart,
            <String>[
              'analyze',
              for (final String p in analyzePackages) 'packages/$p',
            ],
            root,
            steps: steps,
          );
          return (code == 0, 'exit $code');
        }),
      ),
  ];

  /// The one way a gate turns into steps.
  Future<List<_Step>> runGate(LocalGate g) => switch (runOf(g)) {
    GateRun.ciCommands => ciCommandGate(g),
    GateRun.ciFlutterCommand => ciFlutterGate(g),
    GateRun.ownTargets => switch (g) {
      LocalGate.appTests => appTestSteps(),
      LocalGate.packageTests => packageTestSteps(),
      LocalGate.packageAnalyze => packageAnalyzeSteps(),
      _ => throw StateError('$g picks its own targets but has no selection'),
    },
    GateRun.inSelection => throw StateError('$g is not a step'),
  };

  steps.addAll(await runGates(scheduled, parallel: parallel, run: runGate));
  _report(steps, gateNotes: gate.notes);
}

int _intArg(List<String> args, String prefix, int fallback) {
  for (final String a in args) {
    if (a.startsWith(prefix)) {
      return int.tryParse(a.substring(prefix.length)) ?? fallback;
    }
  }
  return fallback;
}

Future<_Step> _timed(
  String name,
  Future<(bool, String)> Function() body,
) async {
  stdout.writeln('\n== $name');
  if (_budget.exceeded) {
    stdout.writeln('   -> FAILED: not run (--max-minutes budget exceeded)');
    return _Step(name, false, 'not run: budget exceeded', Duration.zero);
  }
  final Stopwatch sw = Stopwatch()..start();
  final (bool ok, String detail) = await body();
  sw.stop();
  stdout.writeln(
    '   -> ${ok ? 'OK' : 'FAILED'}: $detail (${sw.elapsed.inSeconds}s)',
  );
  return _Step(name, ok, detail, sw.elapsed);
}

/// The tool's Job Object (null where there is none: other hosts, CI).
HeavyJob? _toolJob;

/// One test process run to its end.
typedef _TestAttempt = ({
  int code,
  List<String> lines,
  SuiteLoadWatch watch,

  /// The suites it was cut off on while they loaded; null when it was not.
  List<String>? stalled,
});

/// Runs [argv] (a `flutter test --reporter json ...` in [cwd]) under the
/// runner of that package (test_flow/test_entry.dart), with the load-stall
/// watch on its events (test_flow/suite_load_stall.dart).
Future<_TestAttempt> _testAttempt(
  String cwd,
  List<String> argv,
  String logBase,
  StepProcesses steps,
) async {
  final List<String> command = testCommandFor(cwd, argv);
  final Process p = await _spawn(command.first, command.sublist(1), cwd, steps);
  final SuiteLoadGuard guard = SuiteLoadGuard(
    enabled: loadsSuitesOneByOne(command),
    onStall: (List<String> suites) => unawaited(steps.end(p)),
    // The step's own tree where it has a job (with --parallel the tool's
    // also holds the analyze lane, whose CPU would pass for the load's).
    cpuTime: steps.cpuTime ?? _toolJob?.cpuTime,
  );
  final List<String> lines = <String>[];
  final IOSink log = File('$logBase.jsonl').openWrite();
  final IOSink err = File('$logBase.stderr.log').openWrite();
  const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
  final Future<void> out = p.stdout
      .transform(decoder)
      .transform(const LineSplitter())
      .forEach((String l) {
        lines.add(l);
        log.writeln(l);
        guard.watch.addLine(l);
      });
  final Future<void> errDone = p.stderr.transform(decoder).forEach((String c) {
    err.write(c);
    stderr.write(c);
  });
  // Ended with what it left behind first: a leftover holding the pipes
  // would keep them open.
  final int code = await _budget.run(steps, p);
  await Future.wait(<Future<void>>[out, errDone]);
  guard.stop();
  await log.close();
  await err.close();
  return (
    code: code,
    lines: lines,
    watch: guard.watch,
    stalled: guard.stalledSuites,
  );
}

/// Runs the tests of [files] (none: the package's whole test/, or what
/// [ciArgs] -- the arguments of a CI step's own `flutter test` -- select)
/// with the JSON reporter and applies the shared verdict rule. A run cut off on a stalled
/// suite load is retried once: the suites that had not finished when [files]
/// names them, else the whole command.
Future<(bool, String)> _flutterTests(
  String flutter,
  String cwd,
  List<String> files,
  String logBase,
  int concurrency, {
  List<String>? ciArgs,
  required StepProcesses steps,
}) async {
  Directory(File(logBase).parent.path).createSync(recursive: true);
  List<String> argvFor(List<String> targets) => <String>[
    flutter,
    'test',
    '--no-pub',
    '--reporter',
    'json',
    // The goldens are a gate of their own (the CI step's arguments select
    // them); everything else leaves them out, as CI's test jobs do.
    ...ciArgs ?? const <String>['--exclude-tags', 'golden'],
    // The default is one flutter_tester per core (a dozen+ on the agents'
    // 16-core machine, 150-450 MB each); 4 keeps a run near 2 GB.
    '--concurrency=$concurrency',
    ...targets,
  ];
  String log = logBase;
  final _TestAttempt first;
  _TestAttempt last;
  FlutterTestRunSummary summary;
  try {
    first = await _testAttempt(cwd, argvFor(files), log, steps);
    last = first;
    summary = parseFlutterTestJsonEvents(first.lines);
    if (first.stalled != null && !_budget.exceeded) {
      stdout.writeln(
        '   ${loadStallMessage(first.stalled!, kSuiteLoadStallLimit)}',
      );
      final List<String>? rerun = rerunAfterLoadStall(
        files,
        first.watch.finished,
      );
      log = '$logBase.retry';
      last = await _testAttempt(cwd, argvFor(rerun ?? files), log, steps);
      if (last.stalled != null) {
        return (
          false,
          loadStallMessage(last.stalled!, kSuiteLoadStallLimit, again: true),
        );
      }
      final FlutterTestRunSummary retry = parseFlutterTestJsonEvents(
        last.lines,
      );
      summary = rerun == null
          ? retry
          : mergeAfterLoadStall(first.watch.finishedLines(first.lines), retry);
    }
  } on TestEntryMismatch catch (e) {
    return (false, e.message);
  }
  if (_budget.exceeded) {
    // Not a compile failure or a red test: this batch was cut off.
    return (
      false,
      'killed by the --max-minutes budget after '
          '${summary.testsCompleted} test(s)',
    );
  }
  final String? failure = resolveFlutterTestVerdictFailure(
    flutterExitCode: last.code,
    summary: summary,
  );
  if (failure != null) {
    stderr.writeln(
      renderFlutterTestFailureSummary(
        summary,
        logPath: '$log.jsonl',
        stderrLogPath: '$log.stderr.log',
      ),
    );
    return (false, failure);
  }
  return (
    true,
    '${summary.testsCompleted} tests passed'
        '${first.stalled == null ? '' : ' (after one load-stall retry of ${first.stalled!.join(', ')})'}',
  );
}

/// The one place this tool starts a process: one of [steps]
/// (test_flow/step_processes.dart), so the step's memory ceiling covers it
/// and nothing it starts outlives the step.
Future<Process> _spawn(
  String exe,
  List<String> args,
  String cwd,
  StepProcesses steps, {
  ProcessStartMode mode = ProcessStartMode.normal,
  Map<String, String>? env,
}) => steps.start(
  exe,
  args,
  workingDirectory: cwd,
  environment: env,
  shellOnWindows: true,
  mode: mode,
);

Future<int> _stream(
  String exe,
  List<String> args,
  String cwd, {
  required StepProcesses steps,
  Map<String, String>? env,
}) async => _budget.run(
  steps,
  await _spawn(
    exe,
    args,
    cwd,
    steps,
    mode: ProcessStartMode.inheritStdio,
    env: env,
  ),
);

/// The commit this branch forked from [base] (default upstream/develop, else
/// origin/develop); null when there is none.
String? _mergeBase(String root, String? base) {
  String? ref = base;
  if (ref == null) {
    for (final String candidate in <String>[
      'upstream/develop',
      'origin/develop',
    ]) {
      final ProcessResult r = Process.runSync('git', <String>[
        'rev-parse',
        '--verify',
        '--quiet',
        candidate,
      ], workingDirectory: root);
      if (r.exitCode == 0) {
        ref = candidate;
        break;
      }
    }
  }
  if (ref == null) return null;
  final ProcessResult mb = Process.runSync('git', <String>[
    'merge-base',
    'HEAD',
    ref,
  ], workingDirectory: root);
  return mb.exitCode == 0 ? (mb.stdout as String).trim() : null;
}

void _report(List<_Step> steps, {List<String> gateNotes = const <String>[]}) {
  _budget.dispose();
  final bool ok = !_budget.exceeded && steps.every((_Step s) => s.ok);
  stdout.writeln('\n==== pre-push summary');
  for (final _Step s in steps) {
    stdout.writeln(
      '  ${s.ok ? 'OK    ' : 'FAILED'}  ${s.name}  '
      '(${s.elapsed.inSeconds}s)  ${s.ok ? '' : s.detail}',
    );
  }
  for (final String n in gateNotes) {
    stdout.writeln('  gate: $n');
  }
  if (_budget.exceeded) {
    stdout.writeln(
      '  budget: subprocess time exceeded '
      '${_budget.limit.inMinutes} min (--max-minutes); killed '
      '${_budget.killed} process tree(s)',
    );
  }
  stdout.writeln(
    ok
        ? 'PRE-PUSH VERDICT: PASSED'
        : 'PRE-PUSH VERDICT: FAILED - fix the steps above before pushing',
  );
  exitCode = ok ? 0 : 1;
}

/// The packages CI analyzes on their own, listed by the command CI lists them
/// with ([kListLintMountsArgs]).
Set<String> _separatelyAnalyzedPackages(String root) {
  final ProcessResult r = Process.runSync(
    Platform.resolvedExecutable,
    kListLintMountsArgs,
    workingDirectory: root,
  );
  if (r.exitCode != 0) {
    _fail(
      'listing the fushi_lints mounts failed (exit ${r.exitCode}): '
      'dart ${kListLintMountsArgs.join(' ')}\n${r.stderr}',
    );
  }
  final Set<String> packages = separatelyAnalyzedPackagesOf('${r.stdout}');
  if (packages.isEmpty) {
    _fail('dart ${kListLintMountsArgs.join(' ')} listed no package');
  }
  return packages;
}

Never _fail(String message) {
  stderr.writeln('pre-push: $message');
  exit(2);
}

/// Changed files since the merge base with [base] (default upstream/develop,
/// else origin/develop), plus uncommitted and untracked files. The merge base
/// matters: diffing against a moving develop would count other people's
/// merges as "my changes" (tests_for_changes.dart hit exactly that).
List<String> _changedFromGit(String root, String? base) {
  final String? mergeBase = _mergeBase(root, base);
  if (mergeBase == null) {
    _fail(
      'no merge base with ${base ?? 'upstream/develop or origin/develop'} '
      '(give --base=<ref>)',
    );
  }
  final List<String> diff;
  try {
    diff = gitChangedPathsBetween(root, mergeBase);
  } on ProcessException catch (e) {
    _fail('git diff against the merge base $mergeBase failed: ${e.message}');
  }
  final ProcessResult untracked = Process.runSync('git', <String>[
    'ls-files',
    '--others',
    '--exclude-standard',
  ], workingDirectory: root);
  return <String>[
    ...diff,
    ...(untracked.stdout as String).split(RegExp(r'\r?\n')),
  ].map((String s) => s.trim()).where((String s) => s.isNotEmpty).toList();
}

Map<String, String> _packageNames(String root) {
  final Map<String, String> out = <String, String>{};
  final Directory dir = Directory('$root/packages');
  if (!dir.existsSync()) return out;
  for (final Directory d in dir.listSync().whereType<Directory>()) {
    final File pubspec = File('${d.path}/pubspec.yaml');
    if (!pubspec.existsSync()) continue;
    final Match? m = RegExp(
      r'^name:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());
    if (m != null) {
      out[d.uri.pathSegments.where((String s) => s.isNotEmpty).last] = m.group(
        1,
      )!;
    }
  }
  return out;
}

String? _localFlutterVersion(String flutter) {
  final ProcessResult r = Process.runSync(flutter, <String>[
    '--version',
    '--machine',
  ], runInShell: Platform.isWindows);
  if (r.exitCode != 0) return null;
  final String out = r.stdout as String;
  final int brace = out.indexOf('{');
  if (brace < 0) return null;
  try {
    final Object? json = jsonDecode(out.substring(brace));
    return json is Map ? json['frameworkVersion'] as String? : null;
  } on FormatException {
    return null;
  }
}
