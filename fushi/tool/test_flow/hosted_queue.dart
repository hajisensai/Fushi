// Scope the signal to the exact output directory. Older checkouts ignore
// it, and nested dist_test invocations do not inherit an early stop.
// Scoped to the unit directory freshly created by dist_test.
const kHostedYieldReason = 'hosted shard started its tests';
const kHostedStartedFile = '.hosted-tests-started';
// A full merge gate needs proof of success, not just a started runner.
const kGreenUnitOutputEnv = 'FUSHI_GATE_GREEN_UNIT_OUTPUT';
const kGreenUnitFile = '.unit-already-green';
// This separate stop signal never counts as a completed shard.
const kMovedUnitFile = '.unit-pr-moved';
const kMovedUnitReason = 'pull request moved to a different commit';

/// Left by a dist_test run in its output directory once at most one in
/// [kHandedOutShare] of its suites still waits for a machine: the gate starts
/// the next unit then, not when the last re-run of this one is in (BUG-7126).
const String kHandedOutFile = '.suites-handed-out';
const int kHandedOutShare = 10;
const kGreenUnitReason = 'matching unit already passed on this commit';

bool isGreenWatchUnit(String? outputDir, Map<String, String> env) =>
    outputDir != null &&
    outputDir.isNotEmpty &&
    env[kGreenUnitOutputEnv] == outputDir &&
    !isAssistedUnit(outputDir, env);

const kAssistOutputEnv = 'FUSHI_HOSTED_ASSIST_OUTPUT';

bool isAssistedUnit(String? outputDir, Map<String, String> env) =>
    outputDir != null &&
    outputDir.isNotEmpty &&
    env[kAssistOutputEnv] == outputDir;

// The single job and its two matrix replacements in main.yml. A queue
// hint never authorizes posting a result or choosing a timing table.
const _hostedLibraryJobs = <String>{
  'host-test-libs',
  'host-test-libs (rust)',
  'host-test-libs (audit-cpp)',
};

/// One observation of Actions jobs before the unit matrix is created.
/// Feed only checks for the current head, with lower-case REST statuses.
class LibraryQueue {
  final _queued = <String>{};
  bool _beforeMatrix = true;

  void add(String name, Object? status, Object? conclusion) {
    // A PR edit may leave a skipped run with unexpanded matrix labels.
    if (status == 'completed' &&
        conclusion == 'skipped' &&
        (_hostedLibraryJobs.contains(name) || name.contains(r'${{'))) {
      return;
    }
    if (name.startsWith('unit-tests') || name.startsWith('affected-tests')) {
      _beforeMatrix = false;
    }
    if (_hostedLibraryJobs.contains(name) &&
        (status != 'queued' || !_queued.add(name))) {
      _beforeMatrix = false;
    }
  }

  Set<String> get jobs {
    if (!_beforeMatrix ||
        (_queued.contains('host-test-libs') && _queued.length > 1)) {
      return const {};
    }
    return _queued;
  }
}
