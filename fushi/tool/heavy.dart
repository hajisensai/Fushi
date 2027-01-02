// Runs one heavy command through the machine's scheduler (tool/sched/,
// docs/specs/2026-11-30-compute-scheduler-redesign.md):
//
//   dart tool/heavy.dart [--wait-max-min=0] [--max-minutes=120]
//                        [--cap-mb=N] [--check-only] [--no-cache]
//                        -- <command...>
//   dart tool/heavy.dart --status          the scheduler's live view
//   dart tool/heavy.dart --stats[=days]    how long runs queued and ran,
//                                          and how busy each node was
//   dart tool/heavy.dart --replay[=days]   the recorded local runs queued
//                                          again by the scheduler's policy
//
//   e.g. dart tool/heavy.dart -- flutter test test/foo_test.dart --no-pub
//        dart tool/heavy.dart -- flutter analyze --no-pub
//        dart tool/heavy.dart -- .\gradlew.bat :app:assembleRelease
//
// It is a client of the resident scheduler (tool/sched.dart, started by the
// first client and gone after 30 idle minutes): the scheduler alone decides
// when and where the work runs. heavy.dart only says what it is.
//
//   * A command other machines may run (test_flow/heavy_offload.dart: a
//     `flutter test` of the app from fushi/ -- `--coverage` included --, a
//     `flutter test` / `dart test` of a package from packages/<name>/, a
//     `flutter analyze` / `dart analyze` from fushi/ or packages/<name>/
//     over paths inside fushi/ and packages/*/, with --check-only a compile
//     check `flutter build apk|appbundle|windows|macos` from fushi/ or `gradlew
//     :app:assemble*` from fushi/android/) is submitted as a scheduler job
//     when a dist worker config exists (FUSHI_DIST_CONFIG, else
//     fushi/tool/dist_test/workers.local.json): a test run is split into
//     suite batches the scheduler places on any node, this machine included
//     (sched/sched_dist_job.dart runSchedTestJob; its output and last line
//     are dist_test's: `DIST TEST VERDICT: ...`, run.log and batches.jsonl
//     under .codex-test/dist/<runId>/); an analyze or a compile check is one
//     task (runSchedSingleJob: `DIST ANALYZE: ...` / `DIST BUILD: ...` when
//     it ran elsewhere; placed here it runs as below). A compile check red
//     elsewhere is built here once more (that machine's toolchain may be the
//     cause).
//   * Everything else -- and a test run with a project variable set that the
//     tests read (`*_WRITE`, a real library's path: heavyEnvReadHere), which
//     would not reach another machine -- runs here once the scheduler grants a local
//     lease (a slot whose memory booking fits the 3/4-of-RAM budget next to
//     the others'; the same command from the same directory submitted again
//     while it queues takes the queued one's place). It runs at below-normal
//     priority under a memory ceiling (a Windows Job Object), with whatever
//     it leaves behind killed when it ends; a `flutter test` without its own
//     --concurrency gets a default of 4; a worktree-exclusive run (a test, a
//     build) also holds this checkout's worktree lock while it runs.
//
// --broad="<reason>" (or FUSHI_HEAVY_BROAD): more tests than the change is
// about, or an analyze of the whole app. Only on an integ/ branch, develop or a
// detached commit; refused on any other (test_flow/heavy_scope.dart).
//
// --urgent="<reason>" (or FUSHI_SCHED_URGENT): a repair or a speed-up others
// wait for goes before every other job, within a share of the machine's time
// (test_flow/heavy_urgent.dart; a change to these tools says so by itself).
//
// `dart run test:test ...`, `dart pub run test ...` and the like become the
// `dart test ...` they are; a test file run by dart itself (`dart
// test/a_test.dart`) is booked as a test and run as typed
// (test_flow/heavy_dart_test.dart).
//
// A bare flutter / dart is resolved like the other repo tools (FUSHI_FLUTTER,
// the checkout's Flutter SDK entry -- built / reused first by
// flutter_sdk_store.dart --, FLUTTER_ROOT, the SDK running this script, PATH)
// and refused before
// queueing when that SDK is not the fushi/.fvmrc version
// (test_flow/heavy_sdk_check.dart); a command whose executable does not
// exist is refused before queueing as well (test_flow/heavy_command_check.dart).
//
// Exit code: the command's (or the job's verdict); 2 for a mismatched SDK;
// 64 for a usage error; 69 when the native libraries do not match the source
// and cannot be made to; 71 (kSchedUnavailableExit) when the scheduler
// cannot be reached or started, or went away twice for this run (it is
// connected to again and the run resubmitted once; the run never silently
// starts here instead); 75 when an explicit --wait-max-min ran out before
// admission, or the scheduler already predicts it will (a `gives up now`
// line); 76 (kHeavyIdleExit) when nothing the command started here used any
// CPU time for 30 minutes (hung); 78 (kHeavyCallerGoneExit) when whoever
// started it is gone -- on Windows, the console it was started from no
// longer exists (a stopped tool call): a queued run leaves the queue, one
// running here is killed with its tree, a job with batches elsewhere ends and
// the scheduler stops them (it sees the connection close); 79 when the same
// command was submitted again from this directory and took this run's place
// in the queue; 124 when --max-minutes cut it off; 127 for a command that
// cannot start; 130 after Ctrl-C of a scheduler job. CI / FUSHI_HEAVY=off
// run the command directly: nothing is contacted or started.
//
// A command that runs here from inside fushi/ and compiles the app (flutter
// analyze / test / build / run, dart analyze / test / run / <script>.dart,
// gradlew) first gets the untracked lib/i18n/strings.g.dart regenerated by
// tool/gen_i18n.dart with the command's own SDK (stamped: a hash and exit
// when nothing changed); a failed generation fails the run with its exit code.
// A flutter / dart analyze from there then gets the untracked Flutter GPU
// shader bundles built by tool/gen_shader_bundles.dart (pubspec.yaml lists
// them as assets, and analyze runs no build hook).
// A gradlew run from fushi/android/ then gets `flutter build apk --config-only`
// first (as a remote node's build does), so gradle does not compile a
// release against the debug plugin registration pub get / flutter test left.
//
// On Windows a `flutter analyze` / `dart analyze` that runs here goes from
// its light slot's fixed junction to the checkout (<state dir>/analyze-<slot>,
// test_flow/heavy_analyze_path.dart), where the analysis server's path-keyed
// cache is warm; paths it prints are written back as the checkout's.
// FUSHI_HEAVY_ANALYZE_VIA=off runs it from the real path.
//
// A test / analyze that exited 0 is remembered by content (the working
// tree's git tree object, the resolved command, the directory relative to the
// checkout; test_flow/heavy_result_cache.dart): the same command on the same
// content -- in this worktree or any other -- prints `CACHED PASS` with the
// remembered run's last lines and exits 0 without queueing. Red runs, builds,
// --coverage / --update-goldens never come from it; --no-cache,
// FUSHI_HEAVY_CACHE=off, CI and FUSHI_HEAVY=off skip it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'disk/lasting_output.dart' show withLastingOutput;
import 'disk_room.dart' show HeavyRoom;
import 'flutter_sdk_store.dart'
    show FlutterSdkStoreEnv, FlutterSdkStoreException, ensureCheckoutSdk;
import 'sched/sched_client.dart';
import 'sched/sched_compile.dart' show kSchedCompileThreadsEnv;
import 'sched/sched_session_queue.dart' show sessionMailbox;
import 'sched/sched_dist_job.dart';
import 'sched/sched_entry.dart';
import 'sched/sched_jobserver.dart' show schedHandOnJobserver;
import 'sched/sched_launch.dart' show schedStateDir;
import 'sched/sched_local_task.dart';
import 'sched/sched_model.dart' show SchedJobKind, kSchedLocalNode;
import 'sched/sched_remote_nodes.dart' show schedNodeHealthNow;
import 'sched/sched_stats.dart';
import 'sched/sched_work.dart'
    show SchedAnalyzeWork, SchedGuestWork, SchedTestWork, SchedWork;
import 'test_flow/bounded_log.dart';
import 'test_flow/checkouts_now.dart';
import 'test_flow/analyze_two_step.dart' show twoStepAnalyzeCommand;
import 'test_flow/dist_plan.dart' show DistAnalyze, kDistAppPackage;
import 'test_flow/heavy_analyze_label.dart';
import 'test_flow/heavy_analyze_path.dart';
import 'test_flow/heavy_analyze_split.dart';
import 'test_flow/heavy_android_key.dart';
import 'test_flow/heavy_aside.dart';
import 'test_flow/heavy_budget.dart';
import 'test_flow/heavy_compile.dart';
import 'test_flow/heavy_exit_codes.dart';
import 'test_flow/heavy_guest.dart';
import 'test_flow/heavy_guest_snapshot.dart';
import 'test_flow/heavy_project_review.dart';
import 'test_flow/heavy_command_check.dart';
import 'test_flow/heavy_dart_test.dart';
import 'test_flow/dist_node_fault.dart' show kDistNodeFaultsFile;
import 'test_flow/heavy_history.dart';
import 'test_flow/heavy_i18n.dart';
import 'test_flow/heavy_job.dart';
import 'test_flow/heavy_offload.dart';
import 'test_flow/heavy_replay.dart';
import 'test_flow/heavy_result_cache.dart';
import 'test_flow/heavy_workspace_run.dart';
import 'test_flow/heavy_sdk_check.dart';
import 'test_flow/heavy_test_closure.dart' show testTargetsOf;
import 'test_flow/heavy_scope.dart';
import 'test_flow/heavy_urgent.dart';
import 'test_flow/host_native_libs.dart';
import 'test_flow/light_client.dart';
import 'test_flow/step_processes.dart';
import 'test_flow/suite_load_stall.dart';
import 'test_flow/dist_plan.dart' show DistUnit;
import 'test_flow/suite_inputs.dart'
    show SuiteInputs, greenBundleProblem, kSuiteEdgesFile;
import 'test_flow/suite_results.dart';
import 'test_flow/test_entry.dart';
import 'worktree_seed/hook_needs.dart';

/// Its output may go to a file on a disk that is full, of all runs the one that
/// makes room there.
Future<void> main(List<String> args) {
  becomeLightClient('heavy', args);
  return withLastingOutput(() => _main(args));
}

Future<void> _main(List<String> args) async {
  if (args.firstOrNull == kHeavyAside) {
    return runHeavyAside(args.sublist(1));
  }
  // Only arguments before the first separator belong to this client.
  final int sep = args.indexOf('--');
  final List<String> outerOwn = sep == -1 ? args : args.sublist(0, sep);
  if (outerOwn.contains('--status')) {
    heavyBroadStatus(
      heavyStateDir(),
      now: DateTime.now(),
    ).forEach(stdout.writeln);
    checkoutsNow(Directory.current.path).forEach(stdout.writeln);
    exit(await schedPrintStatus(out: stdout.writeln));
  }
  if (outerOwn.isNotEmpty && outerOwn.first.startsWith('--stats')) {
    return _stats(_intArg(outerOwn, '--stats=') ?? 7);
  }
  if (outerOwn.isNotEmpty && outerOwn.first.startsWith('--replay')) {
    return _replay(_intArg(outerOwn, '--replay=') ?? 7);
  }
  if (sep < 0 || sep == args.length - 1) {
    stderr.writeln(
      'usage: dart tool/heavy.dart [options] -- <command...>\n'
      '       dart tool/heavy.dart --status\n'
      '       dart tool/heavy.dart --stats[=days]\n'
      '       dart tool/heavy.dart --replay[=days]',
    );
    exit(kHeavyUsageExit);
  }
  // From here to the moment the command runs somewhere is what it queued.
  final Stopwatch total = Stopwatch()..start();
  // Whether the caller is still there: its console, read now (only a run
  // started with one is watched; test_flow/heavy_job.dart).
  final HeavyCallerWatch caller = HeavyCallerWatch.forThisProcess();
  // A checkout of another registered repository (heavy_guest.dart), by what
  // the command is about, not by where it was typed. Nothing below that gets
  // a checkout of this repository ready is for it, nor for any other
  // directory that is none of this repository's.
  // Machine admission alone never grants upload permission. Only the
  // installed agent runner enables review of an unregistered workspace.
  final bool workspace = outerOwn.contains('--workspace');
  final List<String> typed = args.sublist(sep + 1);
  // A hand-written heavy.dart invocation wrapped again by a hook
  // (`node heavy_exec.mjs ...`) or by another heavy.dart client: peel off the
  // redundant scheduler layer(s) so SDK check, booking, caching and offload
  // all see the real command. Keep `--project-local` / `--workspace` intact
  // so they never bypass local-only pinning.
  final HeavyUnwrappedCommand unwrapped = workspace
      ? HeavyUnwrappedCommand(command: typed)
      : unwrapHeavyCommand(typed);
  final bool peel =
      unwrapped.unwrapped && !unwrapped.projectLocal && !unwrapped.workspace;
  final List<String> own = peel
      ? mergeHeavyOwnOptions(outerOwn, unwrapped.ownOptions)
      : outerOwn;
  final List<String> peeled = peel ? unwrapped.command : typed;
  if (peel) {
    stderr.writeln(
      'heavy: unwrapped ${unwrapped.wrappers.join(' -> ')}: '
      '`${peeled.join(' ')}`',
    );
  }
  // `dart run test:test x` and the like are `dart test x`: from here on that
  // is the command, for every decision below (test_flow/heavy_dart_test.dart).
  // Another project's runs exactly as typed.
  final List<String> original = workspace
      ? peeled
      : heavyCanonicalCommand(peeled);
  if (!identical(original, peeled)) {
    stderr.writeln('heavy: `${peeled.join(' ')}` is `${original.join(' ')}`');
  }
  final HeavyProjectReview? review =
      workspace && own.contains('--review-project')
      ? heavyReviewProject(
          original,
          cwd: Directory.current.path,
          environment: Platform.environment,
          stateDir: heavyStateDir(),
          workersConfig: heavyOffloadConfig(
            Platform.environment,
            File.fromUri(Platform.script).parent.parent.path,
          ),
          mayAsk: true,
          checkOnly: own.contains('--check-only'),
        )
      : null;
  if (review?.notice case final r?) {
    stderr.writeln('heavy: ${heavyProjectNotice(r)}');
    // A shell expansion may have hidden the real checkout at PreToolUse.
    // This message is for the agent reading the tool's output.
    stderr.writeln(
      'heavy: 请把这个选择转给当前对话的用户。只有明确选择后才用同一 heavy_exec.mjs '
      '--projects allow|local|later ${r.code}，不要替用户决定或重跑本次任务。',
    );
  }
  final HeavyGuestTarget? guest = workspace
      ? review?.approved
      : heavyGuestTarget(original, cwd: Directory.current.path);
  final String? around = !workspace && guest == null
      ? locateCheckoutRoot()
      : null;
  final String? checkout = around != null && heavyIsOwnCheckout(around)
      ? around
      : null;
  // Before anything is written: on a disk with nothing left the next step fails
  // (disk_room.dart).
  final HeavyRoom? room = HeavyRoom.forRun(
    checkout: checkout,
    log: stderr.writeln,
  );
  await room?.clear();
  // This checkout's Flutter SDK entry first (flutter_sdk_store.dart: the
  // installed SDK + this checkout's patch set, content-addressed; a no-op
  // when the recorded one is current): a bare flutter / dart below resolves
  // to it, and a checkout / merge may have changed ci/patches since.
  if (checkout != null &&
      File('$checkout/fushi/tool/flutter_sdk_store.dart').existsSync()) {
    try {
      await ensureCheckoutSdk(FlutterSdkStoreEnv.fromEnvironment(checkout));
    } on FlutterSdkStoreException catch (e) {
      stderr.writeln('heavy: Flutter SDK entry: ${e.message}');
      exit(kHeavyCannotStartExit);
    } on FileSystemException {
      // Of a full disk, say that.
      final String? full = await room?.refusal(
        what: heavyRunLabel(original),
        build: false,
      );
      if (full == null) rethrow;
      stderr.writeln(full);
      exit(kHeavyHopelessExit);
    }
  }
  final HeavySdkCheck sdk = checkHeavyCommandSdk(
    original,
    pinned: checkout == null ? null : readPinnedFlutterVersion(checkout),
  );
  if (sdk.error != null) {
    stderr.writeln(sdk.error);
    exit(kHeavySdkMismatchExit);
  }
  final List<String> asTyped = workspace || guest != null
      ? sdk.command
      : withDefaultTestConcurrency(sdk.command);
  final List<HeavyHistoryEntry> recent = readHeavyHistory(
    heavyStateDir(),
    since: DateTime.now().subtract(kHeavyMeasuredWindow),
  );
  // One that no other machine may take: nothing but this one's history says
  // how long it is (_guest asks its own).
  final String? localRun = workspace && guest == null
      ? heavyWorkspaceRunOf(asTyped, cwd: Directory.current.absolute.path)
      : null;
  final String? scriptScope = localRun == null
      ? null
      : heavyScriptTestScope(asTyped);
  final HeavyNeed classified = localRun != null
      ? heavyWorkspaceNeed(
          scriptTest: scriptScope != null,
          takes: heavyRunTakes(recent, localRun),
        )
      : workspace
      ? heavyNeedFor(HeavyKind.guest)
      : guest == null
      ? heavyNeedOf(asTyped)
      : guest.script != null
      ? kHeavyGuestScriptNeed
      : heavyNeedFor(HeavyKind.guest);
  final HeavyGuestCommand? operation = guest == null || guest.script != null
      ? null
      : heavyGuestCommand(
          asTyped,
          guest,
          environment: Platform.environment,
          checkOnly: own.contains('--check-only'),
        );
  final _TestPlan? testPlan;
  try {
    testPlan = classified.kind == HeavyKind.test ? _testPlan(asTyped) : null;
  } on TestEntryMismatch catch (e) {
    stderr.writeln('heavy: ${e.message}');
    exit(kHeavyUsageExit);
  }
  // What runs here: the command under the runner of the package it was
  // started in (test_flow/test_entry.dart: by its pubspec, the same rule as
  // the remote nodes and CI). The other machines get the command as typed
  // and apply that rule themselves.
  final List<String> command = testPlan?.local ?? asTyped;
  // A command whose executable is not there fails now, not after the queue
  // (test_flow/heavy_command_check.dart).
  final HeavyCommandCheck starts = checkHeavyCommandStarts(
    command,
    cwd: Directory.current.absolute.path,
    environment: Platform.environment,
    isWindows: Platform.isWindows,
    fileExists: (String p) => File(p).existsSync(),
    resolveWindows: workspace || guest != null,
  );
  if (starts.error != null) {
    stderr.writeln(starts.error);
    exit(kHeavyCannotStartExit);
  }
  final int? capOverride = _intArg(own, '--cap-mb=');
  if (own.any((String arg) => arg.startsWith('--cap-mb=')) &&
      (capOverride == null || capOverride <= 0)) {
    stderr.writeln('heavy: --cap-mb must be a positive integer');
    exit(kHeavyUsageExit);
  }
  // Why it goes before all others, if it does (test_flow/heavy_urgent.dart).
  // The checkout is asked last, once it is known that something will queue.
  final String? Function({required bool automatic}) urgentWhy;
  try {
    final String? option = heavyUrgentOption(own);
    urgentWhy = ({required bool automatic}) => heavyUrgentWhy(
      option: option,
      environment: Platform.environment,
      checkout: checkout,
      automatic: automatic,
    );
    urgentWhy(automatic: false);
  } on FormatException catch (e) {
    stderr.writeln('heavy: ${e.message}');
    exit(kHeavyUsageExit);
  }
  // What the kind (a test: what it compiles, heavy_budget.dart testBookMb)
  // books by itself, and what runs of that class peaked at on this machine
  // when enough of them are on record (heavy_history.dart
  // heavyMeasuredBookMb). An explicit --cap-mb books what it asks for, held
  // to this machine's whole budget (heavyLocalBook).
  final int staticMb = testPlan?.bookMb ?? classified.bookedMb;
  final int? cpuAsk = localRun == null
      ? null
      : heavyCpuAsk(
          asTyped,
          cwd: Directory.current.absolute.path,
          cores: Platform.numberOfProcessors,
        );
  // A test runner of scripts compiles nothing: all of its processor time is its
  // own, and measured as that.
  final HeavyCompile? compile = cpuAsk != null
      ? null
      : heavyCompileOf(
          command,
          classified.kind,
          exists: (String p) => File(p).existsSync(),
        );
  // An analyze books by what it analyzes (heavy_offload.dart
  // heavyAnalyzeScope): a part of a split whole-app analyze is not the
  // whole run.
  final String cwdHere = Directory.current.absolute.path.replaceAll(r'\', '/');
  final String? memScope = testPlan != null
      ? testPlan.memScope
      : classified.kind == HeavyKind.analyze
      ? heavyAnalyzeScope(
          sdk.command,
          where: checkout == null ? null : heavyOffloadWhere(cwdHere, checkout),
          cwd: cwdHere,
          exists: (String p) =>
              FileSystemEntity.typeSync('$cwdHere/$p') !=
              FileSystemEntityType.notFound,
        )
      : operation != null
      ? SchedGuestWork(
          repo: guest!.repo.id,
          dir: guest.dir,
          verb: operation.verb,
          args: operation.args,
        ).memScope
      // A coordinator's peak is that of every library it had built at once.
      : classified.kind == HeavyKind.native
      ? compile?.name
      : scriptScope;
  final HeavyLocalBook book = heavyLocalBook(
    recent,
    kind: classified.kind.name,
    scope: memScope,
    staticMb: staticMb,
    kindCapMb: classified.capMb,
    limitMb: heavyBudgetMb(readMemorySnapshot()),
    now: DateTime.now(),
    explicitCapMb: capOverride,
  );
  if (book.why case final String why) stderr.writeln('heavy: $why');
  // The kind's ceiling goes to the scheduler (what a batch books and is
  // held to on another machine); here the command's own job holds it to
  // book.capMb, this machine's whole limit (heavy_budget.dart
  // heavyLocalCeilingMb) -- this process stays outside that ceiling
  // (BUG-5877).
  final HeavyNeed need = HeavyNeed(
    kind: classified.kind,
    capMb: capOverride ?? classified.capMb,
    // What it starts books its own (tool/compile_slot.py).
    bookMb: compile == HeavyCompile.coordinator ? 0 : book.bookMb,
    worktreeExclusive: classified.worktreeExclusive,
    light: classified.light,
  );
  final int waitMax = _intArg(own, '--wait-max-min=') ?? 0;
  final int maxMinutes =
      _intArg(own, '--max-minutes=') ?? (guest?.script == null ? 120 : 0);

  // A test / analyze that already went green on this exact content answers
  // from that run: no queue, no slot (test_flow/heavy_result_cache.dart).
  // A part of a split analyze says which (heavy_analyze_split.dart): in
  // --status and the scheduler's lines they are otherwise all alike.
  final String? part = Platform.environment[kHeavyAnalyzePartEnv];
  final String label = workspace
      ? heavyWorkspaceLabel(command)
      : classified.kind == HeavyKind.analyze
      ? heavyAnalyzeLabel(command, part: part)
      : operation != null
      ? heavyGuestLabel(guest!, operation)
      : heavyRunLabel(command);
  // Tests started without the runner the repository knows: exit 0 does not
  // say that any ran, so a green one is not remembered for the next caller.
  final bool uncounted = !workspace && heavyDartTestOf(asTyped) != null;
  if (uncounted && classified.kind == HeavyKind.test) {
    stderr.writeln(
      'heavy: running it as typed, without the test runner: its exit code '
      'does not say how many tests ran (`dart test <file>` / `flutter test '
      '<file>` do), and a green one is not remembered',
    );
  }
  final ({String key, String tree})? cache = uncounted
      ? null
      : await _resultCacheKey(
          kind: classified.kind,
          argv: sdk.command,
          own: own,
          checkout: checkout,
        );
  final String? cacheKey = cache?.key;
  if (cacheKey != null) {
    final HeavyCachedResult? hit = readHeavyResult(
      heavyStateDir(),
      cacheKey,
      now: DateTime.now(),
    );
    if (hit != null) {
      stdout.writeln(hit.describe(DateTime.now()));
      _noteCacheHit(label, hit.ranS);
      exit(kHeavyOkExit);
    }
  }

  // A run that would fill the disk fails halfway, and every other one with it:
  // do not start without room.
  final String? full = await room?.refusal(
    what: label,
    build: const <HeavyKind>{
      HeavyKind.build,
      HeavyKind.native,
    }.contains(classified.kind),
  );
  if (full != null) {
    stderr.writeln(full);
    exit(kHeavyHopelessExit);
  }

  // A change in progress runs its own tests (test_flow/heavy_scope.dart).
  final String? refused = await _refusedScope(
    classified.kind,
    asTyped,
    own: own,
    checkout: checkout,
  );
  if (refused != null) {
    stderr.writeln('heavy: $refused');
    exit(kHeavyUsageExit);
  }

  final String? urgent = heavyLeaseSkipReason(Platform.environment) != null
      ? null
      : urgentWhy(
          automatic:
              classified.kind != HeavyKind.test ||
              testTargetsOf(asTyped) != null,
        );
  if (urgent != null) stderr.writeln('heavy: urgent: $urgent');
  final _Heavy run = _Heavy(
    urgent: urgent,
    total: total,
    caller: caller,
    own: own,
    checkout: checkout,
    guest: guest,
    guestCommand: operation,
    sdkCommand: sdk.command,
    command: command,
    executable: starts.executable,
    classified: classified,
    staticMb: staticMb,
    capOverride: capOverride,
    need: need,
    // A tool that caps its own commands is not capped as a whole: it is
    // the one watching them (heavy_budget.dart capsItsOwnCommands).
    commandCapMb: classified.capsItsOwnCommands ? null : book.capMb,
    // BUG-6156: on the existing wire this flag makes the client's local
    // booking authoritative. An explicit limit has the same precedence as
    // a measured booking (heavyLocalBook, which also holds it to this
    // machine's budget). Only the actual step peak goes into the journal.
    bookMeasured: compile == HeavyCompile.coordinator || book.authoritative,
    compile: compile,
    memScope: memScope,
    // The same command at the same place keeps the same cores busy, a test
    // runner of scripts there as many as its other runs, or all it will start
    // ([heavyCpuAsk]); another test run as its kind does.
    cpuKey: cpuAsk != null
        ? heavyWorkspaceRunOf(<String>[
            'processors',
            heavyWorkspaceLabel(asTyped),
          ], cwd: Directory.current.absolute.path)
        : localRun ?? '${classified.kind.name}:${memScope ?? ''}',
    cpuMilli: cpuAsk,
    localRun: localRun,
    remoteTestMemScope: testPlan?.remoteMemScope,
    waitMax: waitMax > 0 ? Duration(minutes: waitMax) : null,
    maxMinutes: maxMinutes,
    label: label,
    cacheKey: cacheKey,
    startTree: cache?.tree,
    typical: heavyTypicalRuns(recent),
  );
  // Joined before anything runs: everything this process starts lives in
  // this Job (below-normal priority, whatever is left killed when this
  // process ends). It has no memory ceiling: the command is held to the
  // run's ceiling in a job of its own (_LocalRun, the scheduler job's local
  // batches), and this process -- which records the verdict, the peak and
  // the history line -- stays outside it (test_flow/heavy_job.dart
  // joinHeavyJob, BUG-5877). A whole-app analyze goes out as its parts,
  // each a heavy run of its own (test_flow/heavy_analyze_split.dart): if
  // this process is ended, closing the Job ends every part with it,
  // instead of leaving them queued and booked as orphans.
  final HeavyOffload? offload = run._offloadPlan();
  if (cache != null && offload is HeavyOffloadTest) {
    final int? answered = await run._recall(offload, cache.tree);
    if (answered != null) exit(answered);
  }
  final List<String>? parts = await run._analyzeParts(offload);
  run.job = joinHeavyJob(log: (String l) => stderr.writeln(l));
  if (parts != null) {
    exit(await run.settle(await run._splitAnalyze(parts)));
  }
  exit(await run.settle(await run.run(offload)));
}

/// One heavy.dart run.
class _Heavy {
  _Heavy({
    required this.urgent,
    required this.total,
    required this.caller,
    required this.own,
    required this.checkout,
    required this.guest,
    required this.guestCommand,
    required this.sdkCommand,
    required this.command,
    required this.executable,
    required this.classified,
    required this.staticMb,
    required this.capOverride,
    required this.need,
    required this.commandCapMb,
    required this.bookMeasured,
    required this.compile,
    required this.memScope,
    required this.cpuKey,
    required this.cpuMilli,
    required this.localRun,
    required this.remoteTestMemScope,
    required this.waitMax,
    required this.maxMinutes,
    required this.label,
    required this.cacheKey,
    required this.startTree,
    required this.typical,
  }) : runKey = heavyRunKey(
         cwd: Directory.current.absolute.path,
         argv: sdkCommand,
       );

  /// Why it goes before all others (heavyUrgentWhy); null: it does not.
  final String? urgent;
  final Stopwatch total;
  final HeavyCallerWatch caller;
  final List<String> own;
  final String? checkout;

  /// Another repository's checkout it is about, and its operation there
  /// (null: a script).
  final HeavyGuestTarget? guest;
  final HeavyGuestCommand? guestCommand;

  /// The command as typed (resolved executable): what other machines get.
  final List<String> sdkCommand;

  /// What runs here.
  final List<String> command;
  final String executable;
  final HeavyNeed classified;
  final int staticMb;
  final int? capOverride;
  final HeavyNeed need;

  /// The memory ceiling of the command's own job on this machine ([need]'s
  /// kind ceiling is for the other machines): heavy_history.dart
  /// heavyLocalBook. Null for a tool that caps its own commands
  /// (heavy_budget.dart capsItsOwnCommands). This process is never under
  /// it (test_flow/heavy_job.dart joinHeavyJob).
  final int? commandCapMb;

  /// The scheduler must use the supplied local booking (measured here or
  /// explicitly set by --cap-mb) instead of estimating it again by kind.
  final bool bookMeasured;

  /// How it compiles (test_flow/heavy_compile.dart); null: not at all.
  final HeavyCompile? compile;

  /// What part of its kind this run is, for memory (heavy_offload.dart
  /// heavyAnalyzeScope); null: the kind as a whole.
  final String? memScope;

  /// SchedLeaseRequest.cpuKey and .cpuMilli.
  final String cpuKey;
  final int? cpuMilli;

  /// [HeavyHistoryEntry.run].
  final String? localRun;

  /// A test's memory class on another node (heavy_budget.dart testMemScope
  /// with its -j only, not this machine's concurrency); null: not a test.
  final String? remoteTestMemScope;
  final Duration? waitMax;
  final int maxMinutes;
  final String label;
  final String? cacheKey;

  /// The working tree's object when the run started (the tree [cacheKey]
  /// is of); checked again when it ends ([settle]).
  final String? startTree;

  /// The green this run would remember, held until [settle] has checked
  /// the tree it ran on is still the one it started on.
  HeavyCachedResult? _green;

  /// Whether any of [_green]'s run was on this machine: what the disk of this
  /// checkout has then counts.
  bool _ranHere = false;

  /// Whether the run reads what `flutter test` bundles. `dart test` does not.
  bool get _usesAssetBundle =>
      classified.kind == HeavyKind.test && heavyReadsAssetBundle(sdkCommand);

  /// The suites of this run that need not run, and what it adds to them; null:
  /// they all run and nothing is remembered but the whole ([_recall]).
  SuiteMemory? _memory;

  /// This process's Job Object, joined once it is known the run is not
  /// split into parts (main).
  HeavyJob? job;
  final Map<String, Duration> typical;

  /// The same command from the same directory is one run: submitted again
  /// while it still queues, it takes the queued one's place.
  final String runKey;

  String get _cwd => Directory.current.absolute.path;

  Future<int> run(HeavyOffload? offload) async {
    final SchedEntry entry;
    try {
      entry = await SchedEntry.open(
        'heavy $label',
        log: (String l) => stderr.writeln(l),
        compiles: compile?.waits ?? false,
      );
    } on SchedUnavailable catch (e) {
      stderr.writeln('heavy: $e; not running $label');
      return kSchedUnavailableExit;
    }
    // One compile of a bigger run stays where that is.
    final bool step =
        entry.off == null && heavyLeaseSkipReason(Platform.environment) != null;
    try {
      return switch (step ? null : offload) {
        final HeavyOffloadTest t => await _offloadTest(entry, t),
        final HeavyOffloadAnalyze a => await _single(entry, a),
        final HeavyOffloadBuild b => await _single(entry, b),
        final HeavyOffloadNative n => await _single(entry, n),
        null when guestCommand != null => await _guest(
          entry,
          guest!,
          guestCommand!,
        ),
        null => await _local(entry),
      };
    } finally {
      await entry.close();
    }
  }

  /// How the command may go to the other machines
  /// (test_flow/heavy_offload.dart), or null when it runs here (not
  /// offloadable, a variable of this machine, no worker config, scheduler
  /// off). There is no switch for it: the command says it all.
  HeavyOffload? _offloadPlan() {
    final String? root = checkout;
    final Map<String, String> env = Platform.environment;
    if (root == null || heavyLeaseSkipReason(env) != null) return null;
    if (own.any((String a) => a == '--here' || a.startsWith('--here='))) {
      stderr.writeln(
        'heavy: --here does nothing any more: the scheduler picks the machine',
      );
    }
    final String cwd = _cwd.replaceAll(r'\', '/');
    final String? where = heavyOffloadWhere(cwd, root);
    if (where == null) return null;
    // Planned from the command as typed: the default --concurrency is this
    // machine's, while an explicit -j caps the other machines too.
    final HeavyOffload? plan = planHeavyOffload(
      sdkCommand,
      where: where,
      cwd: cwd,
      checkOnly: own.contains('--check-only'),
      exists: (String p) =>
          FileSystemEntity.typeSync('$cwd/$p') != FileSystemEntityType.notFound,
      missing: (String path) {
        stderr.writeln('heavy: not run: there is no $path in $cwd');
        exit(kHeavyUsageExit);
      },
      envReadHere: () =>
          heavyEnvReadHere(env, (String name) => heavySourcesRead(root, name)),
      whyHere: (String reason) {
        _hereWhy = reason;
        stderr.writeln(
          'heavy: no other machine can run this one ($reason); it runs here',
        );
      },
    );
    if (plan == null) return null;
    final String appDir =
        '${Directory(root).absolute.path.replaceAll(r'\', '/')}/fushi';
    if (heavyOffloadConfig(env, appDir) == null) {
      final String? named = env['FUSHI_DIST_CONFIG'];
      if (named != null && named.isNotEmpty) {
        stderr.writeln(
          'heavy: FUSHI_DIST_CONFIG=$named does not exist; running it here',
        );
      }
      return null;
    }
    return plan;
  }

  /// Why [_offloadPlan] kept a test / analyze / compile check here.
  String? _hereWhy;

  String get _repoRoot =>
      Directory(checkout!).absolute.path.replaceAll(r'\', '/');

  /// The parts a whole-app `flutter analyze` goes out as
  /// (test_flow/heavy_analyze_split.dart), or null when this run is not
  /// one: [offload] an analyze of fushi/ itself with no paths, by flutter,
  /// FUSHI_HEAVY_ANALYZE_SPLIT not `off`, and the scheduler naming another
  /// machine that could run at least one part (sched_client.dart
  /// placeable: its feasibility, memory measured on each node included).
  /// A run that stays here (no other machine could take any part)
  /// is not split: each part resolves nearly the whole app, so all of them
  /// here take far more than the one whole run (review of #4794: the
  /// config listing remote workers decided it before).
  Future<List<String>?> _analyzeParts(HeavyOffload? offload) async {
    if (offload is! HeavyOffloadAnalyze) return null;
    final DistAnalyze a = offload.analyze;
    if (a.tool != 'flutter' ||
        a.dir != kDistAppPackage ||
        a.paths.isNotEmpty ||
        Platform.environment['FUSHI_HEAVY_ANALYZE_SPLIT'] == 'off') {
      return null;
    }
    final String app = '$_repoRoot/$kDistAppPackage';
    final List<String>? parts = heavyAnalyzeParts(app);
    if (parts == null || parts.length < 2) return null;
    final List<SchedWork> works = <SchedWork>[];
    for (final String part in parts) {
      final DistAnalyze? w = heavyAnalyzePartWork(
        a,
        part,
        exists: (String p) =>
            FileSystemEntity.typeSync('$app/$p') !=
            FileSystemEntityType.notFound,
      );
      if (w == null) return null;
      works.add(SchedAnalyzeWork.of(w));
    }
    final SchedEntry entry;
    try {
      entry = await SchedEntry.open(
        'heavy $label (where its parts could run)',
        log: (String l) => stderr.writeln(l),
      );
    } on SchedUnavailable {
      return null;
    }
    final List<Set<String>> where;
    try {
      where = await entry.client.placeable(
        SchedPlaceableRequest(
          kind: SchedJobKind.analyze,
          works: works,
          capMb: need.capMb,
          flutterVersion: readFvmrcFlutterVersion(_repoRoot),
        ),
      );
    } on SchedFailed catch (e) {
      stderr.writeln(
        'heavy: cannot ask the scheduler where the parts could run ($e); '
        'analyzing the app whole',
      );
      return null;
    } finally {
      await entry.close();
    }
    if (where.every((Set<String> n) => n.isEmpty)) {
      stderr.writeln(
        'heavy: no other machine could run any part of this whole-app '
        'analyze; it runs whole (its ${parts.length} parts would each '
        'resolve nearly the whole app here)',
      );
      return null;
    }
    stderr.writeln(
      'heavy: other machines that could run its parts: '
      '${<String>[for (int i = 0; i < parts.length; i++) '${parts[i]}: ${where[i].isEmpty ? 'none' : (where[i].toList()..sort()).join(',')}'].join('; ')}',
    );
    return parts;
  }

  /// Runs [parts] side by side, each as `heavy.dart <own options> --
  /// <this command> <its directory>` from here (a heavy run of its own: queued,
  /// placed on any machine it fits, cached, recorded), and prints the one
  /// verdict flutter analyze would have printed (mergeHeavyAnalyze). What
  /// the parts say meanwhile goes to stderr, each line led by its part.
  Future<int> _splitAnalyze(List<String> parts) async {
    stderr.writeln(
      'heavy: this whole-app analyze goes out as ${parts.length} parts, side '
      'by side (test_flow/heavy_analyze_split.dart; '
      'FUSHI_HEAVY_ANALYZE_SPLIT=off runs it whole): '
      '${parts.join(', ')}',
    );
    final Stopwatch sw = Stopwatch()..start();
    final List<String> self = selfCommand();
    // Each part a heavy run of its own, tied to all it starts
    // (test_flow/step_processes.dart).
    final StepProcesses steps = StepProcesses();
    Future<HeavyAnalyzePartResult> one(String part) async {
      final Process p = await steps.start(
        self.first,
        <String>[...self.skip(1), ...own, '--', ...sdkCommand, part],
        environment: <String, String>{
          'FUSHI_HEAVY_ANALYZE_SPLIT': 'off',
          kHeavyAnalyzePartEnv: part,
        },
      );
      final List<String> lines = <String>[];
      void take(String l) {
        lines.add(l);
        if (HeavyAnalyzeIssue.parse(l) == null) stderr.writeln('[$part] $l');
      }

      final Future<void> o = p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .forEach(take);
      final Future<void> e = p.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .forEach(take);
      final int code = await p.exitCode;
      // What it left behind first: a leftover holding the pipes would keep
      // them open.
      await steps.end(p);
      await Future.wait(<Future<void>>[o, e]);
      stderr.writeln('[$part] exit $code');
      return (part: part, exitCode: code, lines: lines);
    }

    final List<HeavyAnalyzePartResult> results;
    try {
      results = await Future.wait(<Future<HeavyAnalyzePartResult>>[
        for (final String part in parts) one(part),
      ]);
    } finally {
      await steps.close();
    }
    sw.stop();
    final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(results);
    final List<String> out = v.render(
      windows: Platform.isWindows,
      seconds: (sw.elapsedMilliseconds / 1000).toStringAsFixed(1),
      analyzing: kDistAppPackage,
    );
    out.forEach(stdout.writeln);
    final ({String part, int exitCode})? missing = v.missing;
    if (missing != null) {
      stderr.writeln(
        'heavy: part ${missing.part} came to no verdict (exit '
        '${missing.exitCode}): the analyze is not complete',
      );
    }
    _remember(
      HeavyRanWhere.elsewhere,
      v.exitCode,
      ran: sw.elapsed,
      // The verdict as printed, issue lines and all: a hit repeats it.
      tail: heavyRememberedOutput(out, keep: heavyAnalyzeIssueLine),
    );
    return v.exitCode;
  }

  Duration? get _maxRun =>
      maxMinutes > 0 ? Duration(minutes: maxMinutes) : null;

  /// One line per finished run in the state directory (heavy.dart --stats).
  void _record(
    HeavyRanWhere where,
    Duration queued,
    int code, {
    int? peakMb,
    Duration? ran,
    Duration? cpu,
  }) {
    appendHeavyHistory(
      heavyStateDir(),
      HeavyHistoryEntry(
        at: DateTime.now(),
        kind: classified.kind.name,
        label: label,
        where: where,
        queued: queued,
        ran: ran ?? total.elapsed - queued,
        exitCode: code,
        bookMb: need.bookedMb,
        // The class the peak is a sample of; a --cap-mb run is of none.
        staticMb:
            capOverride == null &&
                kHeavyMeasuredKinds.contains(classified.kind.name)
            ? staticMb
            : null,
        peakMb: peakMb,
        capMb: commandCapMb,
        cwd: checkout ?? guest?.root,
        scope: memScope,
        run: localRun,
        cpu: cpu,
        hereWhy: _hereWhy,
      ),
    );
  }

  /// Holds a green run of a cacheable command for [settle] to remember.
  /// [onThisDisk]: some of it ran on this machine, whatever [where] calls it.
  void _remember(
    HeavyRanWhere where,
    int code, {
    required Duration ran,
    String tail = '',
    bool? onThisDisk,
  }) {
    if (cacheKey == null || code != 0) return;
    _ranHere = onThisDisk ?? where == HeavyRanWhere.here;
    _green = HeavyCachedResult(
      at: DateTime.now(),
      label: command.join(' '),
      ranS: ran.inSeconds,
      where: where.name,
      checkout: checkout ?? '',
      tail: tail,
    );
  }

  /// The exit code of a run that ended with [code], once what became of
  /// its tree is known (heavy_result_cache.dart heavyTreeAfterRun): the
  /// checkout gone fails it, a green on a tree that changed under it is no
  /// verdict, and only a green on the very tree it started on is
  /// remembered. Every run that ran ends here (main).
  Future<int> settle(int code) async {
    final String? root = checkout;
    if (root == null) return code;
    final bool exists =
        Directory(root).existsSync() &&
        FileSystemEntity.typeSync('$root/.git') !=
            FileSystemEntityType.notFound;
    final String? before = startTree;
    final String? after = !exists || before == null
        ? null
        : await heavyWorkingTree(
            root,
            scratch: Directory(
              '${heavyStateDir().path}/$kHeavyResultDir/index',
            ),
          );
    final HeavyTreeAfterRun t = heavyTreeAfterRun(
      before: before,
      after: after,
      exists: exists,
    );
    final int settled = heavySettledExit(code, t);
    switch (t) {
      case HeavyTreeAfterRun.gone:
        stderr.writeln(
          'heavy: the checkout $root is gone (removed while $label ran): '
          'whatever it said, this run failed -> exit $settled',
        );
      case HeavyTreeAfterRun.changed:
        final List<String> files = after == null || before == null
            ? const <String>[]
            : await heavyChangedFiles(root, before, after);
        final String changed = files.isEmpty
            ? ''
            : '; changed: ${formatHeavyChangedFiles(files)}';
        stderr.writeln(
          'heavy: the working tree changed while $label ran '
          '(${after == null ? 'it can no longer be fingerprinted' : 'tree $before at the start, $after at the end$changed'}): '
          '${code == kHeavyOkExit ? 'its green is no verdict and is not remembered -> exit $settled' : 'its red may come from the edits'}',
        );
      case HeavyTreeAfterRun.same:
      case HeavyTreeAfterRun.unchecked:
        break;
    }
    SuiteInputs? settledInputs = _memory?.inputs;
    Future<SuiteInputs?> of(String tree) async {
      if (settledInputs?.content.tree == tree) return settledInputs;
      return settledInputs = await SuiteInputs.openCheckout(
        _repoRoot,
        tree,
        edgeCache: _suiteEdges,
      );
    }

    bool staleBundle = false;
    if (_memory case final SuiteMemory memory) {
      final bool same = t == HeavyTreeAfterRun.same;
      if (same || (t == HeavyTreeAfterRun.changed && after != null)) {
        final SuiteInputs? started = memory.inputs ?? await of(memory.tree);
        // Each suite whose own inputs are what they were.
        final SuiteInputs? now = same ? null : await of(after!);
        if (same || now != null) memory.remember(before: started, after: now);
        staleBundle = memory.sawStaleBundle;
      }
    }
    final HeavyCachedResult? green = _green;
    final String? key = cacheKey;
    if (green != null && key != null && heavyMayRemember(t)) {
      final String? bundleWhy = await greenBundleProblem(
        root: _repoRoot,
        package: before != null && _usesAssetBundle
            ? _memory?.package ?? heavyCwdInCheckout(_cwd, root)
            : null,
        ranHere: _ranHere,
        recordedStale: staleBundle,
        inputs: () => of(before!),
      );
      if (bundleWhy != null) {
        stderr.writeln(
          'heavy: green result not cached ($bundleWhy); the next flutter test '
          'here makes the bundle anew',
        );
      } else {
        writeHeavyResult(heavyStateDir(), key, green, now: DateTime.now());
      }
    }
    return settled;
  }

  // ------------------------------------------------------ scheduler jobs

  /// While a scheduler job runs: the caller gone ends it with
  /// [kHeavyCallerGoneExit], Ctrl-C with 130. Leaving closes the
  /// connection (the scheduler stops the job's batches elsewhere), calls off
  /// what is in a mailbox (step_processes.dart endToolNow), and the Job
  /// Object ends the batches here.
  ({Timer? watch, StreamSubscription<ProcessSignal> ctrlC}) _watchJob() {
    void leave(int code, String why) {
      stderr.writeln(why);
      _record(HeavyRanWhere.here, Duration.zero, code);
      // This job's local batches too: their process groups (POSIX) do not
      // die with this process.
      unawaited(endToolNow(code));
    }

    return (
      watch: !caller.watching
          ? null
          : Timer.periodic(kHeavyCallerCheckEvery, (Timer t) {
              if (!caller.gone()) return;
              t.cancel();
              leave(
                kHeavyCallerGoneExit,
                '$kHeavyCallerGoneText; ending $label',
              );
            }),
      ctrlC: ProcessSignal.sigint.watch().listen(
        (_) =>
            leave(kHeavyInterruptedExit, 'heavy: interrupted; ending $label'),
      ),
    );
  }

  File get _suiteEdges => File('${heavyStateDir().path}/$kSuiteEdgesFile');

  /// Asks which suites of [t] have a green that holds on [tree], the working
  /// tree (test_flow/suite_results.dart); the exit code when all of them do.
  Future<int?> _recall(HeavyOffloadTest t, String tree) async {
    if (t.coverageOut != null || !suiteResultsApply(t.flutterArgs)) return null;
    try {
      final List<DistUnit> units = (await planTestAside(
        _testSpec(t, outputDir: null, noLocal: false),
      )).units;
      final SuiteMemory? memory = await recallAside(
        root: _repoRoot,
        tree: tree,
        edgeCache: _suiteEdges,
        store: Directory('${heavyStateDir().path}/$kSuiteResultDir'),
        package: t.package,
        flutterArgs: t.flutterArgs,
        units: units,
        log: (String l) => stderr.writeln('heavy: $l'),
      );
      if (memory == null) return null;
      final Map<String, SuiteGreen> greens = memory.lookUp(units);
      _memory = memory;
      if (units.isEmpty || greens.length < units.length) return null;
      stdout.writeln(rememberedVerdict(greens));
      _noteCacheHit(
        label,
        greens.values.fold<int>(0, (int ms, SuiteGreen g) => ms + g.ms) ~/ 1000,
      );
      return kHeavyOkExit;
    } on SchedPlanError {
      // The run says it.
      return null;
    } on Object catch (e) {
      stderr.writeln('heavy: every suite runs, none is looked up ($e)');
      return null;
    }
  }

  SchedTestJobSpec _testSpec(
    HeavyOffloadTest t, {
    required String? outputDir,
    required bool noLocal,
  }) => SchedTestJobSpec(
    repoRoot: _repoRoot,
    package: t.package,
    paths: t.paths.isEmpty ? const <String>['test'] : t.paths,
    flutterArgs: t.flutterArgs,
    concurrency: t.concurrency,
    coverage: t.coverageOut != null,
    coverageOut: t.coverageOut,
    remoteAllowed: true,
    noLocal: noLocal,
    localBookMb: need.bookedMb,
    localBookMeasured: bookMeasured,
    localCapMb: need.capMb,
    label: label,
    runKey: runKey,
    waitMax: waitMax,
    maxRun: _maxRun,
    outputDir: outputDir,
    memScope: remoteTestMemScope,
    urgent: urgent,
  );

  Future<int> _offloadTest(SchedEntry entry, HeavyOffloadTest t) async {
    // The local batches compile the app against this tree's patched packages
    // and strings.g.dart (_localTreeReady). The native libraries are the
    // local executor's own first step (sched_local_runner.dart prepare).
    final int gen = await _localTreeReady(hookDownloads: false);
    if (gen != 0) return gen;
    // What the build hooks here cannot download, another machine may have:
    // the run goes there, and none of it here, where it would hang.
    final int hooks = await _hookDownloads(_repoRoot);
    if (hooks != 0 && !await _runsElsewhere(entry, t)) return hooks;
    final String runId = schedRunId();
    final Directory out = Directory('$_repoRoot/.codex-test/dist/$runId');
    stderr.writeln(
      'heavy: submitting this test run to the scheduler as a job other '
      'machines ${hooks == 0 ? 'may share' : 'run; not this one'} '
      '(dist_test.dart ${t.distArgs.join(' ')})',
    );
    final ({Timer? watch, StreamSubscription<ProcessSignal> ctrlC}) w =
        _watchJob();
    final Stopwatch sw = Stopwatch()..start();
    final int code = await entry.runJob(
      (SchedClient client) => runSchedTestJob(
        client,
        _testSpec(t, outputDir: out.path, noLocal: hooks != 0),
        platforms: distWorkerPlatforms(
          heavyOffloadConfig(Platform.environment, '$_repoRoot/fushi'),
        ),
        faults: File('${heavyStateDir().path}/$kDistNodeFaultsFile'),
        memory: _memory,
      ),
    );
    w.watch?.cancel();
    await w.ctrlC.cancel();
    final _JobOutcome o = _JobOutcome.read(out, sw.elapsed);
    _record(o.where, o.queued, code, ran: sw.elapsed - o.queued);
    // A green made of other runs' is found suite by suite again, for as long as
    // each of them holds.
    if (_memory?.partly != true) {
      _remember(
        o.where,
        code,
        ran: sw.elapsed - o.queued,
        tail: o.tail,
        onThisDisk: o.anyHere,
      );
    }
    return code;
  }

  /// Whether another machine could run [t] at all, free or not.
  Future<bool> _runsElsewhere(SchedEntry entry, HeavyOffloadTest t) async {
    if (entry.off != null) return false;
    try {
      final Set<String> nodes = (await entry.client.placeable(
        SchedPlaceableRequest(
          kind: SchedJobKind.test,
          works: <SchedWork>[
            SchedTestWork(
              package: t.package,
              flutterArgs: t.flutterArgs,
              concurrency: t.concurrency,
              coverage: t.coverageOut != null,
              memScope: remoteTestMemScope,
            ),
          ],
          capMb: need.capMb,
          flutterVersion: readFvmrcFlutterVersion(_repoRoot),
        ),
      )).single;
      stderr.writeln(
        'heavy: ${nodes.isEmpty ? 'no other machine could run it either' : 'left to the other machines (${(nodes.toList()..sort()).join(', ')})'}',
      );
      return nodes.isNotEmpty;
    } on SchedFailed catch (e) {
      stderr.writeln('heavy: cannot ask where else it could run ($e)');
      return false;
    }
  }

  Future<int> _single(SchedEntry entry, HeavyOffload o) async {
    // Native work goes out only to a machine that is free now: none is
    // waited for, not even with the snapshot it would need.
    Set<String>? nativeNodes;
    // Only the owner knows the shared pool's free native slots.
    if (o is HeavyOffloadNative &&
        sessionMailbox(Platform.environment['FUSHI_DIST_CONFIG']) == null) {
      Set<String> free = const <String>{};
      try {
        free = (await entry.client.placeable(
          SchedPlaceableRequest(
            kind: SchedJobKind.native,
            works: <SchedWork>[o.work],
            capMb: need.capMb,
            flutterVersion: readFvmrcFlutterVersion(_repoRoot),
          ),
        )).single;
      } on SchedFailed catch (e) {
        stderr.writeln('heavy: cannot ask for a cloud machine ($e)');
      }
      if (free.isEmpty) return _local(entry);
      // The snapshot takes time. If those cloud slots fill up meanwhile,
      // fall back here, never expand the job to other SSH workers.
      nativeNodes = <String>{kSchedLocalNode, ...free};
    }
    stderr.writeln(
      'heavy: submitting this ${o.kind.name} to the scheduler; another '
      'machine may run it (${o is HeavyOffloadNative ? o.work.label : 'dist_test.dart ${o.distArgs.join(' ')}'})',
    );
    final ({Timer? watch, StreamSubscription<ProcessSignal> ctrlC}) w =
        _watchJob();
    final String runId = schedRunId();
    final Directory out = Directory('$_repoRoot/.codex-test/dist/$runId');
    final Stopwatch sw = Stopwatch()..start();
    bool ranHere = false;
    final int code = await entry.runJob(
      (SchedClient client) => runSchedSingleJob(
        client,
        SchedSingleJobSpec(
          kind: switch (o.kind) {
            HeavyOffloadKind.build => SchedJobKind.build,
            HeavyOffloadKind.native => SchedJobKind.native,
            HeavyOffloadKind.analyze ||
            HeavyOffloadKind.test => SchedJobKind.analyze,
          },
          repoRoot: _repoRoot,
          cwd: _cwd,
          label: label,
          work: switch (o) {
            final HeavyOffloadAnalyze a => a.work,
            final HeavyOffloadBuild b => b.work,
            final HeavyOffloadNative n => n.work,
            HeavyOffloadTest() => null,
          },
          remoteAllowed: true,
          nodes: nativeNodes,
          localBookMb: need.bookedMb,
          localBookMeasured: bookMeasured,
          localCapMb: need.capMb,
          light: need.light,
          runKey: runKey,
          waitMax: waitMax,
          maxRun: _maxRun,
          weightMs:
              (typical[classified.kind.name] ?? const Duration(minutes: 1))
                  .inMilliseconds,
          outputDir: out.path,
          urgent: urgent,
        ),
        runHere: (SchedRunLocal grant, SchedLocalTask task) async {
          // Its own watch: the command is killed here, the history written
          // by the run itself.
          w.watch?.cancel();
          // A stop from the scheduler reaches the task in every phase
          // (sched_local_task.dart): here before and after preparing, and
          // the command itself through _LocalRun.kill.
          task.enter(SchedLocalPhase.preparing);
          final int prep = await _prepareHere();
          if (prep != 0) return prep;
          ranHere = true;
          final _LocalRun r = _LocalRun(this);
          task.running(() async => r.kill());
          return r.run(
            slot: grant.slot,
            environment: grant.childEnvironment,
            waited: sw.elapsed,
            skipReason: entry.off,
            // The job's local task holds the worktree lock for a
            // worktree-exclusive run (sched_dist_job.dart) and says so in
            // the grant's environment.
            holdsWorktree:
                grant.childEnvironment[kHeavyWorktreeLockEnv] != null,
          );
        },
      ),
    );
    w.watch?.cancel();
    await w.ctrlC.cancel();
    if (!ranHere) {
      _record(HeavyRanWhere.elsewhere, Duration.zero, code, ran: sw.elapsed);
      _remember(
        HeavyRanWhere.elsewhere,
        code,
        ran: sw.elapsed,
        tail: _JobOutcome.rememberedOf(
          out,
          keep: o is HeavyOffloadAnalyze ? heavyAnalyzeIssueLine : null,
        ),
      );
    }
    return code;
  }

  /// Work of another repository: a job other machines may take, unless this
  /// one would be done with it before they have the snapshot.
  Future<int> _guest(
    SchedEntry entry,
    HeavyGuestTarget t,
    HeavyGuestCommand operation,
  ) async {
    if (entry.off != null) return _local(entry);
    final Directory state = Directory('${heavyStateDir().path}/guest');
    final List<HeavyGuestRun> runs = readHeavyGuestRuns(state);
    final ({HeavyGuestHeat heat, int ms}) est = heavyGuestEstimate(
      t,
      operation,
      command: command,
      environment: Platform.environment,
      cwd: _cwd,
      runs: runs,
    );
    final bool hot = est.ms <= kHeavyGuestHotMs;
    final SchedGuestWork work = SchedGuestWork(
      repo: t.repo.id,
      dir: t.dir,
      verb: operation.verb,
      args: operation.args,
    );
    String? here = operation.here;
    if (here == null && hot) {
      final String why = operation.usesCargo
          ? 'warm target/ (${est.heat.name})'
          : 'recent runs here';
      here = '$why, about ${(est.ms / 1000).ceil()} s';
    }
    final String? config = heavyOffloadConfig(
      Platform.environment,
      File.fromUri(Platform.script).parent.parent.path,
    );
    if (here == null && config == null) {
      here = 'no workers config';
    }
    if (here == null) {
      try {
        work.request('0' * 40);
      } on FormatException catch (e) {
        here = e.message;
      }
    }
    final String project = t.repo.profile == null
        ? '${t.repo.id} (${t.root})'
        : t.repo.id;
    stderr.writeln(
      here == null
          ? 'heavy: $project: a cloud machine may run this '
                '(${est.heat.name} here, about ${(est.ms / 60000).ceil()} min)'
          : 'heavy: $project: on this machine: $here',
    );
    final ({Timer? watch, StreamSubscription<ProcessSignal> ctrlC}) w =
        _watchJob();
    final Directory out = heavyGuestRunDir(state, t.repo.id, schedRunId());
    final Stopwatch sw = Stopwatch()..start();
    bool ranHere = false;
    final int code = await entry.runJob(
      (SchedClient client) => runSchedSingleJob(
        client,
        SchedSingleJobSpec(
          kind: SchedJobKind.guest,
          repoRoot: t.root,
          cwd: _cwd,
          label: label,
          work: work,
          remoteAllowed: here == null,
          localBookMb: need.bookedMb,
          localBookMeasured: bookMeasured,
          localCapMb: need.capMb,
          light: hot,
          runKey: runKey,
          waitMax: waitMax,
          maxRun: _maxRun,
          weightMs: est.ms,
          outputDir: out.path,
          urgent: urgent,
        ),
        source: (String root, void Function(String line) log) =>
            heavyGuestSource(root, t.repo, state, log, workersConfig: config),
        runHere: (SchedRunLocal grant, SchedLocalTask task) async {
          w.watch?.cancel();
          ranHere = true;
          final _LocalRun r = _LocalRun(this);
          task.running(() async => r.kill());
          final int at = DateTime.now().millisecondsSinceEpoch;
          final int code = await r.run(
            slot: grant.slot,
            environment: grant.childEnvironment,
            waited: sw.elapsed,
            skipReason: null,
            holdsWorktree: false,
          );
          final Duration? ran = r.ran;
          if (code == 0 && ran != null) {
            appendHeavyGuestRun(state, (
              atMs: at,
              repo: t.repo.id,
              root: t.root,
              build: heavyGuestBuildKey(t, operation),
              filtered: operation.filtered,
              heat: est.heat,
              ms: ran.inMilliseconds,
            ));
          }
          return code;
        },
      ),
    );
    w.watch?.cancel();
    await w.ctrlC.cancel();
    if (!ranHere) {
      _record(HeavyRanWhere.elsewhere, Duration.zero, code, ran: sw.elapsed);
    }
    return code;
  }

  // ------------------------------------------------------- local lease

  Future<int> _local(SchedEntry entry) async {
    final int prep = await _prepareHere();
    if (prep != 0) return prep;
    final SchedHeld lease;
    String? lastQueued;
    try {
      // The lease, and for a run that writes this checkout's build/ its
      // worktree lock (holdHeavyWorktreeForRun, test_flow/heavy_job.dart).
      lease = await entry.holdHere(
        SchedLeaseRequest(
          kind: need.kind,
          label: label,
          cwd: _cwd,
          worktreeRoot: checkout ?? guest?.root,
          bookMb: need.bookedMb,
          bookMeasured: bookMeasured,
          capMb: need.capMb,
          light: need.light,
          worktreeExclusive: need.worktreeExclusive,
          runKey: runKey,
          waitMax: heavyRemainingWait(waitMax, _nativeLockWaited),
          urgent: urgent,
          compile: compile,
          cpuKey: cpuKey,
          cpuMilli: cpuMilli,
        ),
        onQueue: (SchedQueued q) {
          final String line =
              'heavy: queued: ${q.ahead} ahead'
              '${q.eta == null ? '' : ', about ${(q.eta!.inSeconds / 60).ceil()} min'}'
              '${q.why == null ? '' : ' (${q.why})'}';
          if (line != lastQueued) stderr.writeln(line);
          lastQueued = line;
        },
        callerGone: caller.watching ? caller.gone : null,
      );
    } on HeavyCallerGone {
      // Nobody waits for it: it leaves the queue now instead of starting
      // its command into a dead console once admitted.
      _record(HeavyRanWhere.here, total.elapsed, kHeavyCallerGoneExit);
      stderr.writeln(
        '$kHeavyCallerGoneText; leaving the queue. Not running it.',
      );
      return kHeavyCallerGoneExit;
    } on SchedSuperseded catch (e) {
      stderr.writeln('heavy: $e. Not running it here.');
      return kHeavySupersededExit;
    } on SchedHopeless catch (e) {
      stderr.writeln('heavy: $label $e');
      return kHeavyHopelessExit;
    } on HeavyWaitTimeout catch (e) {
      stderr.writeln(e.message);
      return kHeavyHopelessExit;
    } on SchedUnavailable catch (e) {
      stderr.writeln('heavy: $e; not running $label');
      return kSchedUnavailableExit;
    }
    final _LocalRun r = _LocalRun(this);
    int? code;
    int? peak;
    Duration? cpu;
    try {
      code = await r.run(
        slot: lease.slot,
        environment: lease.childEnvironment,
        waited: lease.waited,
        skipReason: lease.skipReason,
        holdsWorktree: lease.holdsWorktreeLock,
      );
      peak = r.peakMb;
      cpu = r.cpu;
      return code;
    } finally {
      await lease.release(exitCode: code, peakMb: peak, ran: r.ran, cpu: cpu);
    }
  }

  /// What the worktree lock took in the native library check: --wait-max-min
  /// bounds this wait and the queue together.
  Duration _nativeLockWaited = Duration.zero;

  /// Runs here: everything the command needs on this machine before it may
  /// start (strings.g.dart, the native libraries, the shader bundles, the
  /// Android check key, the gradle plugin registration). 0, or the code to
  /// exit with.
  Future<int> _prepareHere() async {
    final String? root = checkout;
    // Native work builds what the rest here checks: preparing it would run it
    // (native_libs.* comes back here), and it reads no Dart.
    if (root == null || classified.kind == HeavyKind.native) return 0;
    final int gen = await _localTreeReady();
    if (gen != 0) return gen;

    // Unless it cannot load or package the prebuilt native libraries (an
    // analyze, a mobile / web build), they must be what this source builds
    // first, or a test runs the old Rust code -- a false red, or a
    // regression hidden as green (test_flow/host_native_libs.dart). Before
    // the queue: a build must not hold a memory slot, and the swap itself
    // waits for this checkout's worktree lock, bounded as the queue is.
    if (!heavyCommandSkipsHostNativeLibs(command, classified.kind)) {
      final HostNativeLibsResult native;
      try {
        native = await ensureHostNativeLibs(
          repoRoot: root,
          prepare: runHostNativeStreamed,
          waitMax: waitMax,
        );
      } on HeavyWaitTimeout catch (e) {
        stderr.writeln(e.message);
        return kHeavyHopelessExit;
      }
      if (!native.ok) {
        stderr.writeln('heavy: ${native.message}');
        return kHeavyNativeLibsExit;
      }
      if (native.prepared) stderr.writeln('heavy: ${native.message}');
      _nativeLockWaited = native.lockWaited;
    }

    // The analyzer checks that every pubspec asset exists, and the Flutter
    // GPU shader bundles are hook output that analyze never builds
    // (tool/gen_shader_bundles.dart).
    if (heavyCommandAnalyzesApp(
      command,
      cwd: _cwd,
      checkout: root,
      isWindows: Platform.isWindows,
    )) {
      final int gen = await _genShaderBundles(command, root);
      if (gen != 0) {
        stderr.writeln(
          'heavy: fushi/tool/gen_shader_bundles.dart failed (exit $gen); not '
          'running $label without the shader bundles pubspec.yaml lists',
        );
        return gen;
      }
    }

    // A release build of the app needs android/key.properties; without the
    // real key, sign with this machine's reusable check key instead of
    // having every agent make (and delete) a throwaway one
    // (test_flow/heavy_android_key.dart).
    if (heavyCommandSignsAndroidRelease(
      command,
      cwd: _cwd,
      checkout: root,
      isWindows: Platform.isWindows,
    )) {
      final Map<String, String> env = Platform.environment;
      final String? home = env['USERPROFILE'] ?? env['HOME'];
      if (home != null) {
        final String keytool = heavyKeytool(
          env: env,
          isWindows: Platform.isWindows,
        );
        final String? note = await heavyEnsureAndroidCheckKey(
          androidDir: '$root/fushi/android',
          home: home,
          keytool: (List<String> args) async {
            try {
              final ProcessResult r = await Process.run(keytool, args);
              return r.exitCode;
            } on ProcessException {
              return kHeavyCannotStartExit;
            }
          },
        );
        if (note != null) stderr.writeln('heavy: $note');
      }
    }

    // A gradle build of the app reads the plugin registration and
    // local.properties the Flutter tool last wrote -- after `flutter pub
    // get` / `flutter test` that is the debug variant with the
    // dev_dependencies, and a release compile then fails on
    // GeneratedPluginRegistrant.java. Have them written afresh first, as a
    // remote node's build does (test_flow/heavy_i18n.dart
    // heavyCommandIsAppGradle).
    if (heavyCommandIsAppGradle(
      command,
      cwd: _cwd,
      checkout: root,
      isWindows: Platform.isWindows,
    )) {
      final int config = await _gradleConfig(root);
      if (config != 0) {
        stderr.writeln(
          'heavy: `flutter build apk --config-only` failed (exit $config); not '
          'running $label against a stale plugin registration',
        );
        return config;
      }
    }
    return 0;
  }

  /// The untracked parts of this tree a local run builds on, brought to the
  /// checked-out source: the patched third-party packages (path overrides on
  /// links under .dart_tool/fushi_patched/, fushi/tool/patched_pub.dart -- a
  /// checkout / merge may have changed ci/patches) and strings.g.dart
  /// (test_flow/heavy_i18n.dart). Both are no-ops when already current. 0,
  /// or [kHeavyCannotStartExit]: a failed step's own code is not passed
  /// through, since 1 would read as a red verdict of the command that never
  /// started.
  ///
  /// [hookDownloads]: also what the build hooks here download; off for a run
  /// that other machines may do without them ([_offloadTest]).
  Future<int> _localTreeReady({bool hookDownloads = true}) async {
    final String? root = checkout;
    if (root == null) return 0;
    if (File('$root/fushi/tool/patched_pub.dart').existsSync()) {
      final int link = await _linkPatchedPub(command, root);
      if (link != 0) {
        stderr.writeln(
          'heavy: fushi/tool/patched_pub.dart link failed (exit $link); not '
          'running $label against stale patched packages',
        );
        return kHeavyCannotStartExit;
      }
    }
    final int hooks = hookDownloads ? await _hookDownloads(root) : 0;
    return hooks != 0 ? hooks : _i18nIfNeeded(root);
  }

  /// The libraries the build hooks in front of a test run download with no
  /// time limit (worktree_seed/hook_needs.dart), from the machine cache, a
  /// sibling worktree or the network with one. Before the queue: a stalled
  /// connection must not hold a memory slot. CI and workers prepare their
  /// own. 0, or [kHeavyCannotStartExit].
  Future<int> _hookDownloads(String root) async {
    if (classified.kind != HeavyKind.test ||
        !heavyRunsBuildHooks(command) ||
        heavyLeaseSkipReason(Platform.environment) != null ||
        missingHookDownloads(root: root, packageDir: _cwd).isEmpty) {
      return 0;
    }
    final int code = await _toStderr(
      heavyI18nDart(
        command,
        checkout: root,
        fallback: selfDart,
        isWindows: Platform.isWindows,
      ),
      hookFetchCommand(root: root, packageDir: _cwd),
    );
    if (code == 0) return 0;
    stderr.writeln(
      'heavy: not running $label here: its build hooks would wait for the '
      'download that just failed',
    );
    return kHeavyCannotStartExit;
  }

  /// strings.g.dart is not tracked, so a checkout / merge since the last run
  /// may have deleted or outdated it (test_flow/heavy_i18n.dart). 0, or
  /// [kHeavyCannotStartExit].
  Future<int> _i18nIfNeeded(String root) async {
    if (!heavyCommandNeedsI18n(
      command,
      cwd: _cwd,
      checkout: root,
      isWindows: Platform.isWindows,
    )) {
      return 0;
    }
    final int gen = await _genI18n(command, root);
    if (gen == 0) return 0;
    stderr.writeln(
      'heavy: fushi/tool/gen_i18n.dart failed (exit $gen); not running '
      '$label against a missing / stale lib/i18n/strings.g.dart',
    );
    return kHeavyCannotStartExit;
  }
}

/// The command run here once the scheduler granted it a local slot (or the
/// scheduler is off): the run's own guards, history line and last line.
class _LocalRun {
  _LocalRun(this.h);

  final _Heavy h;

  /// The process of the current attempt (a test run cut off on a stalled
  /// suite load gets a second one, below).
  Process? _p;

  /// Every attempt's process, tied to all it starts
  /// (test_flow/step_processes.dart): ended whole when it exits, is cut off
  /// or killed, and held to the run's ceiling in a job of its own -- the
  /// peak this run reports is that job's, this process not in it.
  late final StepProcesses _steps = StepProcesses(capMb: h.commandCapMb);
  int? peakMb;
  Duration? ran;

  /// The processor time of all it ran, when the OS says.
  Duration? cpu;

  /// Set by [kill]: no attempt starts after it, one starting is killed.
  bool _killed = false;

  /// Stops the command (the scheduler took the task back), also when it
  /// has not started yet.
  void kill() {
    _killed = true;
    final Process? p = _p;
    if (p != null) unawaited(_steps.end(p));
  }

  Future<int> run({
    required int? slot,
    required Map<String, String> environment,
    required Duration waited,
    required String? skipReason,
    required bool holdsWorktree,
  }) async {
    final Duration queued = h.total.elapsed;

    // Admitted after its caller went (between two polls): not started.
    if (await h.caller.settle()) {
      h._record(HeavyRanWhere.here, queued, kHeavyCallerGoneExit);
      stderr.writeln('$kHeavyCallerGoneText. Not running it.');
      return kHeavyCallerGoneExit;
    }

    return _run(
      slot: slot,
      environment: environment,
      waited: waited,
      skipReason: skipReason,
      queued: queued,
      holdsWorktree: holdsWorktree,
    );
  }

  Future<int> _run({
    required int? slot,
    required Map<String, String> environment,
    required Duration waited,
    required String? skipReason,
    required Duration queued,
    required bool holdsWorktree,
  }) async {
    final String label = h.label;
    final List<String> command = h.command;
    final String? checkout = h.checkout;
    // This process's Job Object: everything it started (the guard's CPU
    // time); the command's peak is its own job's (_steps).
    final HeavyJob? job = h.job;
    // The libraries were made to match before the queue, but another entry
    // point of this checkout may have swapped them while this run waited.
    // Now that the worktree lock is held nothing can any more: check once
    // more (read-only when they match), prepare again or refuse when not.
    if (checkout != null &&
        !heavyCommandSkipsHostNativeLibs(command, h.classified.kind)) {
      final HostNativeLibsResult? native = await recheckHostNativeLibsAdmitted(
        holdsWorktreeLock: holdsWorktree,
        repoRoot: checkout,
      );
      if (native != null) {
        if (!native.ok) {
          stderr.writeln('heavy: ${native.message}');
          return kHeavyNativeLibsExit;
        }
        if (native.prepared) stderr.writeln('heavy: ${native.message}');
      }
    }

    // An analyze here runs from its slot's fixed junction to this checkout,
    // where the analysis server's path-keyed cache is warm
    // (test_flow/heavy_analyze_path.dart); the scheduler keeps the slot ours.
    // It runs in two steps, the plugin after the analyzer
    // (test_flow/analyze_two_step.dart); one that cannot runs as typed.
    final List<String>? twoStep =
        h.classified.kind == HeavyKind.analyze && checkout != null
        ? twoStepAnalyzeCommand(
            <String>[h.executable, ...command.skip(1)],
            checkout: checkout,
            dart: heavyI18nDart(
              command,
              checkout: checkout,
              fallback: selfDart,
              isWindows: Platform.isWindows,
            ),
          )
        : null;
    final int? threads = int.tryParse(
      environment[kSchedCompileThreadsEnv] ??
          environment['CMAKE_BUILD_PARALLEL_LEVEL'] ??
          '',
    );
    final List<String> typed = <String>[h.executable, ...command.skip(1)];
    final List<String> argv =
        twoStep ?? (threads == null ? typed : heavyCompileArgv(typed, threads));
    final HeavyAnalyzeVia? via = openHeavyAnalyzeVia(
      planHeavyAnalyzeVia(
        kind: h.classified.kind,
        isWindows: Platform.isWindows,
        slot: slot,
        checkout: checkout,
        cwd: Directory.current.absolute.path,
        stateDir: heavyStateDir().path,
        environment: Platform.environment,
        // Only the analysis server compiles a plugin by the path it is at.
        pluginKey:
            twoStep == null &&
                h.classified.kind == HeavyKind.analyze &&
                checkout != null
            ? heavyAnalyzePluginKey(checkout)
            : null,
      ),
      log: (String l) => stderr.writeln(l),
    );

    // Of a grant that is a compile itself. A build that shares goes through
    // gradle, which passes on no open files.
    final Map<String, String> compileEnv =
        environment.containsKey(kSchedCompileThreadsEnv)
        ? schedHandOnJobserver(environment)
        : environment;
    // What this process had run before, a build of the native libraries or a
    // look at git, is none of the command's.
    final Duration? cpuBefore = endedChildrenCpuTime();
    final Stopwatch ranSw = Stopwatch()..start();
    // A cacheable run whose output goes to a pipe (an agent's tool call) is
    // teed, so a later cache hit can repeat its last lines (test count,
    // "No issues found"). On a terminal it keeps the live reporter.
    // An analyze is always kept, issue lines and all: a hit must list what
    // the run listed (heavyRememberedOutput), and its output has no live
    // reporter to lose.
    final bool analyze = h.classified.kind == HeavyKind.analyze;
    final HeavyOutputTail? tail =
        h.cacheKey != null && (analyze || (via == null && !stdout.hasTerminal))
        ? HeavyOutputTail(keep: analyze ? heavyAnalyzeIssueLine : null)
        : null;
    bool cut = false;
    final Timer? limit = h.maxMinutes <= 0
        ? null
        : Timer(Duration(minutes: h.maxMinutes), () {
            cut = true;
            stderr.writeln(
              'heavy: $label still running after ${h.maxMinutes} min; '
              'killing it',
            );
            kill();
          });
    // The run's guard (test_flow/heavy_job.dart HeavyRunGuard): the caller
    // went while it runs (nobody reads the result) -- watched with or
    // without a slot, so also under FUSHI_HEAVY=off / CI / a nested grant --
    // or, holding a slot, the command's whole tree used no CPU time for
    // kHeavyIdleLimit (hung). The command is killed here so the run still
    // gets its history line; the Job's kill-on-close only fires once this
    // process ends, and off / CI have no Job at all.
    bool callerLeft = false;
    bool idleCut = false;
    final HeavyRunGuard guard = HeavyRunGuard(
      label: label,
      callerGone: h.caller.watching ? h.caller.gone : null,
      // A gate may wait for WSL or for its own lock: neither is this tree's.
      // Nor is a compiler thread that what it starts waits for.
      cpuTime:
          slot == null ||
              h.guest?.script != null ||
              h.compile == HeavyCompile.coordinator
          ? null
          : job?.cpuTime,
      onLost: (HeavyRunLoss why) {
        stderr.writeln('heavy: $label: ${heavyRunLossText(why)}');
        switch (why) {
          case HeavyRunLoss.callerGone:
            callerLeft = true;
          case HeavyRunLoss.idle:
            idleCut = true;
        }
        kill();
      },
    );
    // A test run is followed through the runner's own JSON events
    // (`--file-reporter`, next to whatever reporter the caller asked for):
    // when no event comes for kSuiteLoadStallLimit while a suite is loading,
    // the run is ended, the suite named, and the command run once more
    // (test_flow/suite_load_stall.dart).
    final bool watchLoad =
        h.classified.kind == HeavyKind.test &&
        typedTestRunnerOf(command) != null &&
        loadsSuitesOneByOne(command) &&
        !command.any((String a) => a.startsWith('--file-reporter'));
    int exited = 0;
    try {
      for (int attempt = 1; ; attempt++) {
        final File? report = watchLoad
            ? File('${heavyStateDir().path}/load-watch/$pid-$attempt.jsonl')
            : null;
        report?.parent.createSync(recursive: true);
        if (_killed) {
          stderr.writeln('heavy: $label: stopped by the scheduler');
          return kHeavyRedExit;
        }
        final Process p;
        try {
          p = _p = await _steps.start(
            argv.first,
            <String>[
              ...argv.skip(1),
              if (report != null) ...<String>[
                '--file-reporter',
                'json:${report.path}',
              ],
            ],
            workingDirectory: via?.cwd,
            // Native programs consume argv directly. Only a real Windows
            // batch file (or a legacy shell command) needs cmd.exe.
            shellOnWindows: heavyNeedsWindowsShell(argv.first),
            // Through a junction: piped, to write its paths back as this
            // checkout's.
            mode: via == null && tail == null
                ? ProcessStartMode.inheritStdio
                : ProcessStartMode.normal,
            environment: compileEnv,
          );
        } on ProcessException catch (e) {
          stderr.writeln('heavy: cannot start ${command.first}: ${e.message}');
          return kHeavyCannotStartExit;
        }
        // Stopped while it was being started.
        if (_killed) unawaited(_steps.end(p));
        late final SuiteLoadGuard? loadGuard;
        loadGuard = report == null
            ? null
            : SuiteLoadGuard(
                onStall: (List<String> suites) {
                  stderr.writeln(
                    'heavy: $label: '
                    '${loadStallMessage(suites, kSuiteLoadStallLimit, again: attempt > 1, lostCompiler: loadGuard!.lostCompiler)}',
                  );
                  unawaited(_steps.end(p));
                },
                onHung: (List<String> tests) => stderr.writeln(
                  'heavy: $label: '
                  '${testHungMessage(tests, kTestHungLimit, endTestersUnder(p.pid))}',
                ),
                cpuTime: _steps.cpuTime ?? job?.cpuTime,
                compiler: compilerWatchOf(p.pid, kills: readCgroupOomKills),
              );
        final JsonReportTail? follow = report == null
            ? null
            : (JsonReportTail(report, loadGuard!)..start());
        final Future<void>? piped = via != null
            ? forwardHeavyAnalyzeOutput(p, via, onLine: tail?.addLine)
            : tail != null
            ? Future.wait(<Future<void>>[
                p.stdout.forEach((List<int> d) {
                  stdout.add(d);
                  tail.add(d);
                }),
                p.stderr.forEach((List<int> d) {
                  stderr.add(d);
                  tail.add(d);
                }),
              ])
            : null;
        if (tail != null) p.stdin.close();
        exited = await p.exitCode;
        // What it left behind (a flutter_tester its flutter tool outlived)
        // ends with it, and lets go of the pipes.
        await _steps.end(p);
        await piped;
        follow?.close();
        if (loadGuard?.stalledSuites == null ||
            attempt > 1 ||
            cut ||
            callerLeft ||
            idleCut) {
          break;
        }
      }
    } finally {
      guard.stop();
      limit?.cancel();
      await _steps.close();
      closeHeavyAnalyzeVia(via, log: (String l) => stderr.writeln(l));
    }
    ranSw.stop();
    ran = ranSw.elapsed;
    // Ended by itself before the next check came: a command that failed
    // because its console was gone (a grandchild started into it) is the
    // caller's going too, not a red run.
    if (!callerLeft &&
        !idleCut &&
        !cut &&
        exited != 0 &&
        await h.caller.settle()) {
      callerLeft = true;
    }
    final int code = callerLeft
        ? kHeavyCallerGoneExit
        : idleCut
        ? kHeavyIdleExit
        : exited;
    final int? peak = peakMb = _steps.peakMb();
    cpu = cpuBefore == null
        ? _steps.cpuTime?.call()
        : switch (endedChildrenCpuTime()) {
            final Duration now => now - cpuBefore,
            null => null,
          };
    final int? cap = h.commandCapMb;
    h._record(
      HeavyRanWhere.here,
      queued,
      cut ? 124 : code,
      peakMb: peak,
      ran: ranSw.elapsed,
      cpu: cpu,
    );
    if (!cut) {
      h._remember(
        HeavyRanWhere.here,
        code,
        ran: ranSw.elapsed,
        tail: tail?.text ?? '',
      );
    }
    stderr.writeln(
      'heavy: $label -> exit $code'
      '${skipReason != null ? ' (no lease: $skipReason)' : ', slot $slot'}'
      ', waited ${waited.inSeconds} s, ran ${ranSw.elapsed.inSeconds} s'
      '${peak == null ? '' : ', peak $peak MB'}'
      '${peak != null && cap != null ? ' of $cap MB cap' : ''}',
    );
    if (peak != null && cap != null && heavyCapHit(peak, cap)) {
      stderr.writeln(
        'heavy: MEMORY CAP HIT -- failures in this run can come '
        'from the $cap MB ceiling, not from the code. Narrow the '
        'run (fewer files, lower --concurrency) or raise --cap-mb.',
      );
    }
    return cut ? 124 : code;
  }
}

/// Where a scheduler test job ran and how long its first batch waited, from
/// the batches.jsonl it wrote; [tail] is the end of its run.log (what a
/// cache hit repeats).
class _JobOutcome {
  const _JobOutcome(
    this.where,
    this.queued,
    this.tail, {
    required this.anyHere,
  });

  /// [HeavyRanWhere.elsewhere] when any batch ran there.
  final HeavyRanWhere where;

  /// Whether any batch ran here, others elsewhere or not.
  final bool anyHere;
  final Duration queued;
  final String tail;

  static _JobOutcome read(Directory dir, Duration took) {
    final DateTime end = DateTime.now();
    final DateTime begun = end.subtract(took);
    DateTime? first;
    bool elsewhere = false;
    bool here = false;
    try {
      for (final String line in File(
        '${dir.path}/batches.jsonl',
      ).readAsLinesSync()) {
        final Object? j = jsonDecode(line);
        if (j is! Map<String, Object?>) continue;
        if (j['node'] == kSchedLocalNode) {
          here = true;
        } else {
          elsewhere = true;
        }
        final DateTime? start = DateTime.tryParse('${j['start']}');
        if (start != null && (first == null || start.isBefore(first))) {
          first = start;
        }
      }
    } on Object {
      // No batch ran (not admitted, refused): nothing queued on record.
    }
    final String tail = rememberedOf(dir);
    Duration queued = first == null ? Duration.zero : first.difference(begun);
    if (queued.isNegative) queued = Duration.zero;
    if (queued > took) queued = took;
    return _JobOutcome(
      elsewhere ? HeavyRanWhere.elsewhere : HeavyRanWhere.here,
      queued,
      tail,
      // Nothing on record: where it ran is not known.
      anyHere: here || !elsewhere,
    );
  }

  /// What a cache hit of the job written to [dir] repeats: its run.log as
  /// heavyRememberedOutput keeps it ([keep]: the lines kept whole).
  static String rememberedOf(
    Directory dir, {
    bool Function(String line)? keep,
  }) {
    try {
      return heavyRememberedOutput(
        File('${dir.path}/run.log').readAsLinesSync(),
        keep: keep,
      );
    } on Object {
      // Bookkeeping only.
      return '';
    }
  }
}

/// Runs `fushi/tool/patched_pub.dart link` (a no-op when the links already
/// match ci/patches) with the SDK of [command]; its exit code. Output goes to
/// stderr so an analyze's stdout stays the analyzer's.
Future<int> _linkPatchedPub(List<String> command, String checkout) async {
  final String dart = heavyI18nDart(
    command,
    checkout: checkout,
    fallback: selfDart,
    isWindows: Platform.isWindows,
  );
  return _toStderr(dart, <String>[
    '$checkout/fushi/tool/patched_pub.dart',
    'link',
    '--repo=$checkout',
  ]);
}

/// Runs [exe] with [args] as a step of its own
/// (test_flow/step_processes.dart), its output to stderr; its exit code.
Future<int> _toStderr(String exe, List<String> args) =>
    inStepProcesses((StepProcesses steps) async {
      try {
        final Process p = await steps.start(exe, args);
        final Future<void> out = p.stdout.forEach(stderr.add);
        final Future<void> err = p.stderr.forEach(stderr.add);
        final int code = await p.exitCode;
        // What it left behind first: a leftover holding the pipes would
        // keep them open.
        await steps.end(p);
        await Future.wait(<Future<void>>[out, err]);
        return code;
      } on ProcessException catch (e) {
        stderr.writeln('heavy: cannot start $exe: ${e.message}');
        return kHeavyCannotStartExit;
      }
    });

/// Runs [exe] with [args] and inherited stdio as a step of its own
/// (test_flow/step_processes.dart); its exit code.
Future<int> _inherited(
  String exe,
  List<String> args, {
  String? workingDirectory,
  bool shellOnWindows = false,
}) => inStepProcesses((StepProcesses steps) async {
  try {
    final Process p = await steps.start(
      exe,
      args,
      workingDirectory: workingDirectory,
      shellOnWindows: shellOnWindows,
      mode: ProcessStartMode.inheritStdio,
    );
    return await p.exitCode;
  } on ProcessException catch (e) {
    stderr.writeln('heavy: cannot start $exe: ${e.message}');
    return kHeavyCannotStartExit;
  }
});

/// Runs fushi/tool/gen_i18n.dart (stamped: a no-op when nothing changed) with
/// the SDK of [command]; its exit code.
Future<int> _genI18n(List<String> command, String checkout) async {
  final String dart = heavyI18nDart(
    command,
    checkout: checkout,
    fallback: selfDart,
    isWindows: Platform.isWindows,
  );
  return _inherited(dart, <String>['$checkout/fushi/tool/gen_i18n.dart']);
}

/// Runs fushi/tool/gen_shader_bundles.dart (the app's own build hook) with
/// the SDK of [command] -- impellerc is looked up next to that dart; its exit
/// code. Its output goes to stderr so an analyze's stdout stays the
/// analyzer's.
Future<int> _genShaderBundles(List<String> command, String checkout) async {
  final String dart = heavyI18nDart(
    command,
    checkout: checkout,
    fallback: selfDart,
    isWindows: Platform.isWindows,
  );
  return _toStderr(dart, <String>[
    '$checkout/fushi/tool/gen_shader_bundles.dart',
  ]);
}

/// Runs `flutter build apk --config-only` in `<checkout>/fushi` (the Flutter
/// tool rewrites local.properties and, for the release mode `build apk`
/// defaults to, the plugin registration); its exit code. Not `--no-pub`:
/// the tool regenerates the plugin registration only on a run that does its
/// pub step (FlutterCommand.regeneratePlatformSpecificToolingIfApplicable
/// returns early when !shouldRunPub), so with `--no-pub` the debug one
/// stays. The pub step is a no-op when the lockfile is already resolved.
Future<int> _gradleConfig(String checkout) async {
  final String flutter = heavyGradleConfigFlutter(
    checkout: checkout,
    isWindows: Platform.isWindows,
  );
  return _inherited(
    flutter,
    <String>['build', 'apk', '--config-only'],
    workingDirectory: '$checkout/fushi',
    shellOnWindows: true,
  );
}

/// `--stats[=days]`: how long the runs of the last [days] days queued and
/// ran, and how many went to another machine (test_flow/heavy_history.dart);
/// then how busy each scheduler node was (sched/sched_stats.dart, from the
/// scheduler's tasks.jsonl).
void _stats(int days) {
  final DateTime since = DateTime.now().subtract(Duration(days: days));
  stdout
    ..write(
      renderHeavyStats(
        readHeavyHistory(heavyStateDir(), since: since),
        days: days,
      ),
    )
    ..write(
      renderSchedNodeStats(
        readSchedTasks(
          File('${schedStateDir().path}/tasks.jsonl'),
          since: since,
        ),
        since: since,
        until: DateTime.now(),
        health: schedNodeHealthNow(
          Directory('${heavyStateDir().path}/remote-nodes'),
          nowUs: DateTime.now().microsecondsSinceEpoch,
        ),
      ),
    );
}

/// `--replay[=days]`: the local runs of the last [days] days queued again by
/// the scheduler's own placement policy (test_flow/heavy_replay.dart says
/// what a replay leaves out).
void _replay(int days) {
  final List<HeavyHistoryEntry> entries = readHeavyHistory(
    heavyStateDir(),
    since: DateTime.now().subtract(Duration(days: days)),
  );
  if (entries.isEmpty) {
    stdout.writeln('heavy: no finished run recorded in the last $days day(s)');
    return;
  }
  final MemorySnapshot? m = readMemorySnapshot();
  final int slots = heavySlotCount(m);
  final int? budget = heavyBudgetMb(m);
  stdout.write(
    renderHeavyReplay(
      entries,
      replayHeavyHistory(
        entries,
        slots: slots,
        budgetMb: budget,
        // What heavy.dart books today: the measured class where enough
        // runs are on record.
        books: heavyReplayMeasuredBooks(entries),
        cores: Platform.numberOfProcessors,
      ),
      days: days,
      slots: slots,
      budgetMb: budget,
    ),
  );
}

/// How a test command runs here and what it books.
typedef _TestPlan = ({
  int bookMb,
  List<String> local,
  String memScope,
  String remoteMemScope,
});

/// What a test [command] books (its import closure and tester count,
/// heavy_budget.dart testBookMb) and the command that runs here: [command]
/// under the runner of the package it was started in (test_entry.dart
/// testCommandFor, which throws [TestEntryMismatch] for a command that
/// runner cannot take). Whole-directory runs, unreadable targets and a
/// failing closure walk book the ceiling.
_TestPlan _testPlan(List<String> command) {
  final List<String>? targets = testTargetsOf(command);
  int? closureFiles;
  if (targets != null) {
    try {
      // v4: v3 files hold only the first branch of a conditional import.
      closureFiles = closureFilesAside(
        targets,
        edgeCache: File('${heavyStateDir().path}/closure-edges-v4.json'),
      );
    } on Object catch (e) {
      stderr.writeln(
        'heavy: import closure not measured ($e); booking the ceiling',
      );
    }
  }
  final List<String> local = testCommandFor(Directory.current.path, command);
  if (!identical(local, command)) {
    stderr.writeln(
      'heavy: this is a pure Dart package; running it as dart test, like '
      'the remote nodes and CI',
    );
  }
  // A test file run by dart itself, or by a tool around `dart test`, is one
  // VM as `dart test` is.
  final bool flutter =
      typedTestRunnerOf(local) != TestRunner.dart &&
      heavyDartTestOf(local) == null;
  final int concurrency = testConcurrencyOf(command) ?? kDefaultTestConcurrency;
  final int testers = targets == null
      ? concurrency
      : (targets.length < concurrency ? targets.length : concurrency);
  return (
    bookMb: testBookMb(
      closureFiles: closureFiles,
      testers: testers,
      flutter: flutter,
    ),
    local: local,
    // Its memory class here: the same inputs as its booking.
    memScope: testMemScope(
      closureFiles: closureFiles,
      testers: testers,
      flutter: flutter,
    ),
    // On another node: its batches run that node's concurrency unless -j
    // fixes it.
    remoteMemScope: testMemScope(
      closureFiles: closureFiles,
      testers: testConcurrencyOf(command),
      flutter: flutter,
    ),
  );
}

int? _intArg(List<String> args, String prefix) {
  for (final String a in args) {
    if (a.startsWith(prefix)) return int.tryParse(a.substring(prefix.length));
  }
  return null;
}

/// The result-cache key of this run and the working tree it is of, or null when it is not cacheable or the
/// content cannot be fingerprinted (test_flow/heavy_result_cache.dart).
Future<({String key, String tree})?> _resultCacheKey({
  required HeavyKind kind,
  required List<String> argv,
  required List<String> own,
  required String? checkout,
}) async {
  if (checkout == null) return null;
  if (!heavyResultCacheable(
    kind: kind,
    argv: argv,
    own: own,
    environment: Platform.environment,
    leaseSkipReason: heavyLeaseSkipReason(Platform.environment),
  )) {
    return null;
  }
  final String? rel = heavyCwdInCheckout(
    Directory.current.absolute.path,
    checkout,
  );
  if (rel == null) return null;
  final String? tree = await heavyWorkingTree(
    checkout,
    scratch: Directory('${heavyStateDir().path}/$kHeavyResultDir/index'),
  );
  if (tree == null) return null;
  return (
    key: heavyResultKey(
      tree: tree,
      argv: argv,
      cwdInCheckout: rel,
      environment: Platform.environment,
    ),
    tree: tree,
  );
}

/// One line per cache hit next to the history (what the cache saved).
void _noteCacheHit(String label, int savedS) {
  try {
    final Directory dir = heavyStateDir()..createSync(recursive: true);
    appendBoundedLog(
      File('${dir.path}/cache_hits.jsonl'),
      '${jsonEncode(<String, Object>{'at': DateTime.now().toUtc().toIso8601String(), 'label': label, 'savedS': savedS, 'cwd': Directory.current.absolute.path})}\n',
    );
  } on Object {
    // Bookkeeping only.
  }
}

/// Why [argv] is more than this checkout's change is about, or null
/// (test_flow/heavy_scope.dart heavyScopeCheck). Ends the process for a
/// `--broad` without a reason.
Future<String?> _refusedScope(
  HeavyKind kind,
  List<String> argv, {
  required List<String> own,
  required String? checkout,
}) async {
  if (checkout == null ||
      (kind != HeavyKind.test && kind != HeavyKind.analyze)) {
    return null;
  }
  final bool test = kind == HeavyKind.test;
  final String verb = test ? 'test' : 'analyze';
  // A script of the repository's own that is a test run by what it starts.
  if (!argv.skip(1).any((String a) => a.toLowerCase() == verb)) return null;
  try {
    return await heavyScopeCheck(
      root: checkout,
      cwd: Directory.current.absolute.path,
      kind: test ? HeavyScopeKind.test : HeavyScopeKind.analyze,
      targets: heavyTargets(argv, verb),
      broad: heavyBroadReason(own, Platform.environment),
      environment: Platform.environment,
      stateDir: heavyStateDir(),
    );
  } on FormatException catch (e) {
    return e.message;
  }
}
