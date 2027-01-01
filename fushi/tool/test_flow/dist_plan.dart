/// Planning for `tool/dist_test.dart`: which suites must run where, and how
/// they are packed into batches that workers pull from a shared queue.
///
/// Design: docs/specs/2026-10-24-distributed-unit-tests.md (sections 3 and 4).
library;

import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'test_entry.dart';

/// Host platforms a worker can be. A `Platform.isX` check pins a suite to
/// Windows / macOS only (a Linux-gated branch self-skips elsewhere and still
/// reports its tests); a `@TestOn` selector pins it to every platform the
/// selector admits, Linux included: package:test does not load the suite
/// anywhere else, so a placement there would execute nothing. A placement
/// that needs a platform no worker of the config has is never queued and is
/// reported as such ([distNoWorker]). A Linux worker also takes the unpinned
/// suites, analyze and Android compile checks.
enum DistPlatform { windows, macos, linux }

/// The platform of the machine this runs on: this machine's node.
DistPlatform distHostPlatform() => Platform.isWindows
    ? DistPlatform.windows
    : Platform.isMacOS
    ? DistPlatform.macos
    : DistPlatform.linux;

/// Platforms a manual pin (dist_affinity.json) may name: a Linux pin would
/// strand its suite in every config without a Linux worker.
const Set<DistPlatform> kDistPinnablePlatforms = <DistPlatform>{
  DistPlatform.windows,
  DistPlatform.macos,
};

/// RmGetList may be denied in an SSH session even on a healthy Windows node.
const String kDistRestartManager = 'windows-rm';

/// Capabilities only a worker's owner can vouch for (real local fixtures,
/// the golden reference platform, a device for integration tests): a test
/// asks for them with a tag, a node has them when its workers.local.json
/// entry lists them.
const Set<String> kDistConfiguredCapabilities = <String>{
  'golden',
  'realdata',
  kDistItestCapability,
  kDistRestartManager,
};

/// How a node finds out it has a host executable (the scheduler daemon's
/// probe: sched_daemon.dart for this machine, worker_slot.sh `exes` for a
/// remote one).
enum DistExeProbe {
  /// One of [DistHostExecutable.programs] is a command on PATH.
  onPath,

  /// A Chrome of [kDistChromeCandidates] (or CHROME_PATH) that really
  /// renders headless: installed is not enough, on a Mac reached over ssh
  /// without a graphical session it crashes at start (2026-11, wight-mac).
  headlessChrome,

  /// A native program reads through a directory link (junction) this very
  /// session made: a session that enforces Windows' RedirectionGuard makes
  /// them and refuses to follow them (errno 448, BUG-5805).
  dirLink,

  /// CryptProtectData works for this account in this session: one logged in
  /// over ssh with a key has no master key at hand.
  dpapi,

  /// This account may query WMI (Win32_Process): a standard account in a
  /// network logon is denied it.
  wmi;

  /// What stands for the probe in a worker_slot.sh `exes` argument where
  /// the program names of [onPath] stand. The ones added since `:chrome` are
  /// names no program has: a slot.sh older than them looks for a command of
  /// that name, finds none and reports the rest -- a new form it would refuse
  /// together with the whole request, and the node would have no capability
  /// at all.
  String get wire => switch (this) {
    DistExeProbe.onPath => '',
    DistExeProbe.headlessChrome => ':chrome',
    DistExeProbe.dirLink => '.dir-link',
    DistExeProbe.dpapi => '.dpapi',
    DistExeProbe.wmi => '.wmi',
  };
}

/// Where a headless Chrome is looked for: the same list as the browser
/// harness (tool/reader_pitch_headless/cdp_client.mjs resolveChrome) and
/// worker_slot.sh `exes` (dist_host_exe_guard_test.dart keeps them equal).
const List<String> kDistChromeCandidates = <String>[
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/usr/bin/google-chrome',
  '/usr/bin/google-chrome-stable',
  '/usr/bin/chromium',
  '/usr/bin/chromium-browser',
];

/// Something of the host that some tests use and not every worker has: a
/// program, or what the system lets the worker's session do (follow its own
/// directory links, seal with DPAPI, ask WMI). A test file needs
/// [capability] when its code uses it (see [distHostExecutablesStarted]); a
/// node has it when its probe found it.
class DistHostExecutable {
  const DistHostExecutable({
    required this.capability,
    this.programs = const <String>{},
    this.probe = DistExeProbe.onPath,
    this.helpers = const <String>{},
    this.markers = const <List<String>>[],
    this.scriptText = const <String>{},
    this.directOnly = false,
    this.viaScripts = true,
    this.onlyOn,
    this.since = 0,
    this.faults = const <String>[],
  });

  /// The capability (and test tag) name.
  final String capability;

  /// The program names as a test writes them in code (string literals):
  /// together with a process launch in the same file they mean the file
  /// starts it. [DistExeProbe.onPath]: the node has the capability when
  /// any of them is a command on its PATH.
  final Set<String> programs;

  final DistExeProbe probe;

  /// Test helper libraries (import paths, matched at the end of an import
  /// URI) that start the program for whoever imports them.
  final Set<String> helpers;

  /// Other code that uses it, each a token sequence: `'text'` is a string
  /// literal with that text, `'*text*'` one containing it (in a file that
  /// starts processes: a script handed to a shell), anything else a word or
  /// punctuation character.
  final List<List<String>> markers;

  /// Text inside a string literal that uses it wherever the literal is run:
  /// JavaScript a test hands to the plugin engine, in its own process, so
  /// that no launch in the file gives it away.
  final Set<String> scriptText;

  /// Its name in a file that starts processes says nothing: only a launch
  /// that names it first (`Process.run('x', ...)`) does. For a name that
  /// stands beside others that would do (`['python3', 'python']`), or that
  /// tests write as data -- the commands heavy.dart judges, a worker request
  /// -- where asking for it would leave a suite pinned to macOS without a
  /// node (no Mac here has cargo).
  final bool directOnly;

  /// A shell script that starts it makes the suite that runs the script need
  /// it. Not cargo: tests name the build scripts, none runs one.
  final bool viaScripts;

  /// The one platform whose nodes can lack it: a node of any other has it
  /// without being asked (a Mac follows its links), so a worker too old to be
  /// asked is left out only where the question is open. Null: every node is
  /// asked.
  final DistPlatform? onlyOn;

  /// The scheduler generation (sched_protocol.dart kSchedGeneration) that
  /// first probes for it: an older daemon finds it on no node, so a client
  /// does not ask it of one (sched_protocol.dart schedUnitsKnownTo).
  final int since;

  /// What a test's error says when the node lacked it after all (regular
  /// expressions): the system's own words, which no test of ours writes
  /// about its subject. A red batch whose every error says one is the
  /// node's, once (sched_exes.dart SchedNodeFaultScan).
  final List<String> faults;

  /// Whether a node of [platform] has it without being asked.
  bool impliedOn(DistPlatform platform) => onlyOn != null && onlyOn != platform;
}

/// The capability a whole native test suite asks for (sched_work.dart
/// SchedNativeWork).
const String kDistCargo = 'cargo';

/// Toolchains used to reproduce guest operations on a cloud worker. Keep
/// these separate from [kDistHostExecutables]: they are neither requirements
/// of a Dart test that mentions a program nor promises about a local build
/// directory. For example, ctest here can consume an existing build made
/// with Visual Studio. The worker must build from scratch with Unix Makefiles.
const Map<String, Set<String>> kDistGuestToolchains = <String, Set<String>>{
  'go': <String>{'go'},
  'dotnet': <String>{'dotnet-sdk'},
  'cmake': <String>{'cmake', 'c-cpp'},
  'cmake-test': <String>{'cmake', 'c-cpp', 'ctest'},
  'gradle': <String>{'gradle', 'jdk'},
  'gradlew': <String>{'jdk'},
};

/// Distinct probe results in the existing exes line. In particular a
/// pre-83 worker's jdk (javac) is no proof it can launch the wrapper.
String distGuestToolTag(String tool) => 'guest-$tool';

final Set<String> kDistGuestToolTags = <String>{
  for (final Set<String> tools in kDistGuestToolchains.values)
    for (final String tool in tools) distGuestToolTag(tool),
};

/// Every host executable a test may need. The class of tests this keeps
/// right: a suite that starts one is sent only to nodes whose probe found
/// it (2026-11-30: a node script test started node on wight-mac, which has
/// none, and failed there only). dist_host_exe_guard_test.dart keeps the
/// registry complete: every program a test starts by name is either here or
/// in [kDistBaselinePrograms].
const List<DistHostExecutable> kDistHostExecutables = <DistHostExecutable>[
  DistHostExecutable(
    capability: kDistCargo,
    programs: <String>{'cargo'},
    directOnly: true,
    viaScripts: false,
  ),
  DistHostExecutable(
    capability: 'node',
    programs: <String>{'node', 'node.exe', 'nodejs'},
    helpers: <String>{'helpers/node_runtime.dart'},
  ),
  DistHostExecutable(
    capability: 'ffmpeg',
    programs: <String>{'ffmpeg', 'ffmpeg.exe', 'ffprobe', 'ffprobe.exe'},
    helpers: <String>{'helpers/unified_ffmpeg.dart'},
  ),
  DistHostExecutable(
    capability: 'python',
    programs: <String>{'python', 'python3', 'python.exe'},
    helpers: <String>{'helpers/native_registry.dart'},
  ),
  // By that very name: Windows' installer has `python` only, and a script
  // that says python3 does not try the other (BUG-6497, wight-win).
  DistHostExecutable(
    capability: 'python3',
    programs: <String>{'python3'},
    directOnly: true,
    since: 69,
  ),
  // The suites that compile the app's Java sources: `java` is started from
  // the same JDK, so the compiler alone tells whether it is there.
  DistHostExecutable(
    capability: 'jdk',
    programs: <String>{'javac'},
    viaScripts: false,
    since: 72,
    // A Mac's stand-in for the compiler it lacks.
    faults: <String>[r'Unable to locate a Java Runtime'],
  ),
  // The suite of the recorder of reads (suite_reads.sh) builds programs of its
  // own and lists what a library exports.
  DistHostExecutable(
    capability: 'cc',
    programs: <String>{'cc'},
    directOnly: true,
    viaScripts: false,
    since: 94,
  ),
  DistHostExecutable(
    capability: 'cxx',
    programs: <String>{'c++'},
    directOnly: true,
    viaScripts: false,
    since: 113,
  ),
  DistHostExecutable(
    capability: 'nm',
    programs: <String>{'nm'},
    directOnly: true,
    viaScripts: false,
    since: 94,
  ),
  DistHostExecutable(
    capability: 'dbus-daemon',
    programs: <String>{'dbus-daemon'},
  ),
  DistHostExecutable(
    capability: 'xdg-dbus-proxy',
    programs: <String>{'xdg-dbus-proxy'},
  ),
  DistHostExecutable(
    capability: 'chrome',
    programs: <String>{'chrome', 'chrome.exe', 'chromium', 'google-chrome'},
    probe: DistExeProbe.headlessChrome,
    markers: <List<String>>[
      <String>["'CHROME_EXECUTABLE'"],
      <String>['chromeAvailableVia'],
      <String>['needsChrome', ':', 'true'],
    ],
  ),
  DistHostExecutable(
    capability: 'dir-links',
    probe: DistExeProbe.dirLink,
    onlyOn: DistPlatform.windows,
    since: 69,
    markers: <List<String>>[
      <String>["'mklink'"],
      <String>["'*mklink *'"],
      <String>['Link', '('],
      <String>['Link', '.', 'fromUri', '('],
    ],
    faults: <String>[
      r'errno\s*[=:]?\s*448\b',
      // The system's words alone, where the code reports them its own way.
      '不受信任的装入点',
      'untrusted mount point',
    ],
  ),
  DistHostExecutable(
    capability: 'dpapi',
    probe: DistExeProbe.dpapi,
    onlyOn: DistPlatform.windows,
    since: 69,
    markers: <List<String>>[
      <String>['WindowsSecureStorageFile', '('],
      <String>["'CryptProtectData'"],
      // The plugin engine's vault seals its key with it when a plugin first
      // stores a credential (native/fushi_music/src/plugin/vault.rs): called
      // directly, or by the plugins a real engine runs.
      <String>['MusicPluginNativeAsync', '.', 'vault', '('],
      <String>['SharedTrackingPluginEngine', '('],
    ],
    scriptText: <String>{'fushi.credentials.set('},
    faults: <String>[r'\bCryptProtectData failed\b', '系统拒绝保护凭据密钥'],
  ),
  DistHostExecutable(
    capability: 'wmi',
    probe: DistExeProbe.wmi,
    onlyOn: DistPlatform.windows,
    since: 69,
    markers: <List<String>>[
      <String>['processTable', '('],
      <String>["'*Get-CimInstance *'"],
    ],
  ),
];

/// What [unit] needs of the host ([needs], capabilities) that a node of
/// [platform] with [has] lacks: the one place that knows a capability is
/// implied off its own platform ([DistHostExecutable.onlyOn]).
Set<String> distLacking(
  Set<String> needs, {
  required Set<String> has,
  required DistPlatform platform,
}) => <String>{
  for (final String c in needs)
    if (!has.contains(c) &&
        !kDistHostExecutables.any(
          (DistHostExecutable e) => e.capability == c && e.impliedOn(platform),
        ))
      c,
};

/// Programs tests start by name that every worker of the platform the test
/// runs them on has (the toolchain and the OS's own tools): no capability.
/// A shell's own commands count as the OS's tools: `echo` is cmd's and sh's
/// builtin and /bin/echo, wherever a test runs it (with runInShell on
/// Windows; step_processes_test.dart, 2026-12-04).
const Set<String> kDistBaselinePrograms = <String>{
  'attrib',
  'bash',
  'chmod',
  'cmd',
  'cmd.exe',
  'conhost.exe',
  'dart',
  'echo',
  'explorer',
  'flutter',
  'git',
  'grep',
  'kill',
  'pgrep',
  'pkill',
  'powershell',
  'powershell.exe',
  'ps',
  'sh',
  'tar',
  'taskkill',
  'taskkill.exe',
  'tasklist',
  'where',
  'which',
};

/// The capability tags a test can carry: the configured ones and one per
/// host executable (a tag is still honoured for a launch the scan cannot
/// see).
final Set<String> kDistCapabilityTags = <String>{
  ...kDistConfiguredCapabilities,
  for (final DistHostExecutable e in kDistHostExecutables) e.capability,
};

/// The tag of a suite whose own tester takes several GB (a guard that
/// parses the whole repo's sources into syntax trees), declared in
/// dart_test.yaml. Not a capability -- any node runs it -- but its memory
/// weight ([SuiteRequirement.memHeavy], [kDistMemHeavySuiteMb]): batches
/// are cut so that no more of them than the node's ceiling holds run in
/// one `flutter test` (sched_policy.dart schedMemHeavyMost). BUG-5993: five
/// such guards in one `--concurrency=5` batch took it past the 12 GB
/// ceiling on self-mac every time, since a batch was booked by its size
/// alone.
const String kDistMemHeavyTag = 'mem-heavy';

/// What one [kDistMemHeavyTag] suite adds to its batch while it runs, in
/// MB (BUG-5993, self-mac 2026-12-07..09: a batch holding one of the five
/// whole-repo AST guards peaked at 7-9 GB, against ~3.5 GB of flutter_tools
/// and light testers: 4-5.5 GB each).
const int kDistMemHeavySuiteMb = 5120;

/// What a test batch takes with no [kDistMemHeavyTag] suite in it, in MB:
/// flutter_tools and its frontend (~3.3 GB, heavy_budget.dart) and the
/// light testers beside it.
const int kDistTestBatchBaseMb = 4096;

/// Where one suite has to run, derived from its source text.
class SuiteRequirement {
  const SuiteRequirement({
    this.platforms = const <DistPlatform>{},
    this.linuxForMac = false,
    this.linuxLoads = true,
    this.capabilities = const <String>{},
    this.memHeavy = false,
  });

  /// Empty: once, on any worker. Otherwise once on *each* listed platform
  /// (a suite gated on both Windows and macOS is run on both).
  final Set<DistPlatform> platforms;

  /// macOS is in [platforms] only for tests that Linux runs just as well
  /// (`skip: Platform.isWindows`): one run on either will do. Kept to macOS,
  /// such a suite waited for the one Mac beside idle Linux machines, and a
  /// shard run in GitHub's place, which is Linux, was lost for it (BUG-6901).
  final bool linuxForMac;

  /// The file's own `@TestOn` lets a Linux machine load it: CI's Linux shards
  /// run it there, and the tests that need another platform skip.
  final bool linuxLoads;

  /// Every one of these must be among the worker's capabilities.
  final Set<String> capabilities;

  /// The suite carries [kDistMemHeavyTag]: its tester alone takes
  /// [kDistMemHeavySuiteMb].
  final bool memHeavy;
}

/// Reads the platform gates and capability tags out of a test file.
///
/// Static: a `Platform.isWindows` in the code outside a test's own gate
/// pins the whole file to Windows, which over-pins a little but never lets
/// a Windows-only branch be silently skipped on a Mac.
///
/// A test's own gate pins per test, never the whole file to the platform it
/// names (2026-12-02: dist_worker_watch_test's
/// `skip: Platform.isWindows ? 'no process group memory in Git Bash' : null`
/// pinned the file to Windows, where exactly those tests skip, so the Linux
/// / macOS memory sampler had no run anywhere but CI's Linux): `testOn:` by
/// its selector, `skip:` by where its value is falsy, evaluated for each
/// host platform ([distTestGates]). Either pins to the Windows / macOS the
/// test runs on when it does not run on every platform; where only Windows is
/// left out, Linux does for macOS ([SuiteRequirement.linuxForMac]). A `skip:` this
/// cannot evaluate keeps the old rule for the platform checks in it
/// (dist_platform_gate_guard_test.dart keeps those from appearing).
///
/// A check that only spells a program's name or a PATH the host's way pins to
/// nothing ([_hostSpellingChecks]), and neither does one that keeps something
/// from running on the platform it names ([_idleSideChecks]).
///
/// Only code counts, never the text of a string or a comment (2026-11-30:
/// sched_dist_job_test writes a fixture file containing a Linux test-on
/// annotation and was pinned to Linux by it): the source is tokenized
/// ([_dartTokens]); `@TestOn` / `@Tags` count only as the file's leading
/// annotations (the library's, where package:test reads them), `tags:` and
/// `testOn:` only as named arguments in code, `Platform.isX` only as code
/// (an interpolation inside a string is code). A test's own `testOn:` gates
/// like a platform check: it pins to the Windows / macOS its selector
/// admits when it does not admit every platform.
///
/// [scripts]: what the repo's shell scripts need, by path in the repo
/// ([distScriptCapabilities]): a suite that starts a shell and names one
/// needs what the script needs, which its own code does not show (BUG-6497:
/// update_manifest_publish_race_test, whose script calls python3).
///
/// [entries]: what the declarations it imports need, by name
/// ([DistEntryScan.reachedFrom]): a suite that names one needs that too.
SuiteRequirement scanSuiteRequirement(
  String source, {
  Map<String, Set<String>> scripts = const <String, Set<String>>{},
  Map<String, Set<String>> entries = const <String, Set<String>>{},
}) {
  final List<_Tok> toks = _dartTokens(source);
  final Set<DistPlatform> platforms = <DistPlatform>{};
  final List<_Gate> gates = _testGates(toks);
  // The platform checks a gate was evaluated from pin by the gate only.
  final Set<int> gated = <int>{
    for (final _Gate g in gates)
      if (g.admits != null) ...g.used,
    // A check whose value is the same on every worker platform cannot tell
    // the platforms apart, so it pins to none of them (BUG-5917).
    ..._platformInvariantChecks(toks),
    // Nor can one that only spells how this host names the same thing.
    ..._hostSpellingChecks(toks),
    // Nor one its platform does nothing under.
    ..._idleSideChecks(toks),
  };
  for (int i = 0; i + 2 < toks.length; i++) {
    if (gated.contains(i)) continue;
    if (toks[i].isWord('Platform') && toks[i + 1].isPunct('.')) {
      final _Tok what = toks[i + 2];
      if (what.isWord('isWindows')) platforms.add(DistPlatform.windows);
      if (what.isWord('isMacOS')) platforms.add(DistPlatform.macos);
    }
    // `Platform.operatingSystem == 'windows'` is the same check written
    // another way; `!= 'windows'` pins like `!Platform.isWindows` does: the
    // platform compared with is where the code differs (2026-12-03, review
    // nit of #4821).
    final ({String os, bool not, int from, int to})? cmp = _osCompared(toks, i);
    if (cmp != null && !gated.contains(cmp.from)) {
      final DistPlatform? p = _platformNamed(cmp.os);
      if (p != null && kDistPinnablePlatforms.contains(p)) platforms.add(p);
    }
  }
  bool macItself = platforms.contains(DistPlatform.macos);
  for (final _Gate g in gates) {
    final Set<DistPlatform>? one = g.admits;
    if (one != null && one.length < DistPlatform.values.length) {
      macItself |=
          one.contains(DistPlatform.macos) && !one.contains(DistPlatform.linux);
      platforms.addAll(one.where(kDistPinnablePlatforms.contains));
    }
  }
  final List<(String, List<_Tok>)> annotations = _leadingAnnotations(toks);
  // Every selector has to admit the platform (a file carries one, on its
  // library): where one does not, nothing of the file is loaded.
  Set<DistPlatform>? admitted;
  for (final String selector in _testOnSelectors(annotations)) {
    final Set<DistPlatform> one = platformsAdmittedBy(selector);
    admitted = admitted == null ? one : admitted.intersection(one);
  }
  if (admitted != null &&
      admitted.isNotEmpty &&
      admitted.length < DistPlatform.values.length) {
    // The selector decides where the file loads at all; a platform check in
    // the body only narrows it among those.
    final Set<DistPlatform> narrowed = platforms.intersection(admitted);
    platforms
      ..clear()
      ..addAll(narrowed.isEmpty ? admitted : narrowed);
  }
  final Set<String> capabilities = <String>{};
  bool memHeavy = false;
  void addTags(Iterable<_Tok> value) {
    for (final _Tok t in value) {
      final String? tag = t.string;
      if (tag != null && kDistCapabilityTags.contains(tag)) {
        capabilities.add(tag);
      }
      if (tag == kDistMemHeavyTag) memHeavy = true;
    }
  }

  for (final (String name, List<_Tok> args) in annotations) {
    if (name == 'Tags') addTags(args);
  }
  for (int i = 0; i + 2 < toks.length; i++) {
    if (!toks[i].isWord('tags') || !toks[i + 1].isPunct(':')) continue;
    // `tags: 'x'`, `tags: ['x', 'y']`, `tags: const <String>['x']`.
    int j = i + 2;
    if (toks[j].isWord('const')) j++;
    if (j < toks.length && toks[j].isPunct('<')) {
      while (j < toks.length && !toks[j].isPunct('>')) {
        j++;
      }
      j++;
    }
    if (j >= toks.length) continue;
    if (toks[j].string != null) {
      addTags(<_Tok>[toks[j]]);
    } else if (toks[j].isPunct('[')) {
      final List<_Tok> list = <_Tok>[];
      for (j++; j < toks.length && !toks[j].isPunct(']'); j++) {
        list.add(toks[j]);
      }
      addTags(list);
    }
  }
  capabilities
    ..addAll(_hostExecutablesStarted(toks, scripts: scripts))
    ..addAll(_needsOfNames(toks, entries));
  return SuiteRequirement(
    platforms: platforms,
    linuxForMac:
        !macItself &&
        platforms.contains(DistPlatform.macos) &&
        !platforms.contains(DistPlatform.linux) &&
        (admitted == null || admitted.contains(DistPlatform.linux)),
    linuxLoads: admitted == null || admitted.contains(DistPlatform.linux),
    capabilities: capabilities,
    memHeavy: memHeavy,
  );
}

/// One test's own platform gate: a `testOn:` or a `skip:` named argument,
/// the tokens it was read from ([used]: its value and the initializers it
/// was resolved through), and the host platforms the test runs on by it --
/// null where this cannot read it to the end.
class _Gate {
  const _Gate(this.used, this.admits, this.text);

  final Set<int> used;
  final Set<DistPlatform>? admits;
  final String text;
}

/// A test's own platform gate as [distTestGates] reports it: the argument's
/// value as written, and where the test runs.
typedef DistTestGate = ({String text, Set<DistPlatform>? admits});

/// Every `testOn:` and `skip:` named argument of the tests in [source], one
/// each (2026-12-02 review of #4821: only the ones with a `Platform.isX`
/// right in the value used to be reported, so a condition one name away --
/// a function, a variable set from a variable -- was no gate, and pinned
/// the whole file). A name in the value is read through its initializer in
/// the file, transitively, when it has exactly one ([_definitions]).
/// [DistTestGate.admits] is where the test can run (for some value of the
/// rest of the expression): every platform for a value that does not
/// depend on the host; null where it does but cannot be read to the end --
/// a function or getter of the file with a platform check, a name with
/// several definitions one of which has one, a `skip:` value that does not
/// parse ([_SkipEval]), a `testOn:` that is not one string. Such a gate
/// pins nothing per test and keeps the file-level rule for its platform
/// checks; dist_platform_gate_guard_test.dart keeps those out.
List<DistTestGate> distTestGates(String source) => <DistTestGate>[
  for (final _Gate g in _testGates(_dartTokens(source)))
    (text: g.text, admits: g.admits),
];

/// The token range of the value after [from] (an argument's or an
/// initializer's): up to the `,` / `;` / closing bracket that ends it.
int _valueEnd(List<_Tok> toks, int from) {
  int depth = 0;
  int end = from;
  for (; end < toks.length; end++) {
    final _Tok t = toks[end];
    if (t.isPunct('(') || t.isPunct('[') || t.isPunct('{')) depth++;
    if (t.isPunct(')') || t.isPunct(']') || t.isPunct('}')) {
      if (depth == 0) break;
      depth--;
    }
    if (depth == 0 && (t.isPunct(',') || t.isPunct(';'))) break;
  }
  return end;
}

/// Every value each name of [toks] is given (`<type> name = value;`,
/// `final name = value;`, a later `name = value;`; not `x.name = ...`, `==`
/// or `=>`), by name: the token ranges of the values.
Map<String, List<(int, int)>> _definitions(List<_Tok> toks) {
  final Map<String, List<(int, int)>> out = <String, List<(int, int)>>{};
  for (int i = 0; i + 2 < toks.length; i++) {
    final _Tok name = toks[i];
    if (name.string != null || name.punct || !toks[i + 1].isPunct('=')) {
      continue;
    }
    if (toks[i + 2].isPunct('=') || toks[i + 2].isPunct('>')) continue;
    if (i > 0 &&
        (toks[i - 1].isPunct('.') ||
            toks[i - 1].isPunct('=') ||
            toks[i - 1].isPunct('!'))) {
      continue;
    }
    (out[name.text] ??= <(int, int)>[]).add((i + 2, _valueEnd(toks, i + 2)));
  }
  return out;
}

/// A host platform check at [i]: `Platform.isX`, or `Platform.operatingSystem`
/// (compared with a name, [_osCompared]; any other use of it is a check this
/// cannot read).
bool _isPlatformCheck(List<_Tok> toks, int i) =>
    i + 2 < toks.length &&
    toks[i].isWord('Platform') &&
    toks[i + 1].isPunct('.') &&
    (toks[i + 2].text.startsWith('is') ||
        toks[i + 2].isWord('operatingSystem'));

/// The platform `Platform.operatingSystem` at [i] is compared with, and
/// whether it is `!=`, and the token range of the comparison:
/// `Platform.operatingSystem == 'windows'` (or the other way round);
/// null when [i] is no such comparison.
({String os, bool not, int from, int to})? _osCompared(List<_Tok> toks, int i) {
  bool os(int k) =>
      k >= 0 &&
      k + 2 < toks.length &&
      toks[k].isWord('Platform') &&
      toks[k + 1].isPunct('.') &&
      toks[k + 2].isWord('operatingSystem');
  bool eq(int k) =>
      k >= 0 &&
      k + 1 < toks.length &&
      (toks[k].isPunct('=') || toks[k].isPunct('!')) &&
      toks[k + 1].isPunct('=');
  if (os(i) && eq(i + 3) && i + 5 < toks.length) {
    final String? name = toks[i + 5].string;
    if (name != null) {
      return (os: name, not: toks[i + 3].isPunct('!'), from: i, to: i + 6);
    }
  }
  // `'windows' == Platform.operatingSystem`.
  if (toks[i].string != null && eq(i + 1) && os(i + 3)) {
    return (
      os: toks[i].string!,
      not: toks[i + 1].isPunct('!'),
      from: i,
      to: i + 6,
    );
  }
  return null;
}

/// The token indices (of the `Platform` word) of platform checks whose value
/// is the same on every [DistPlatform]: a `||` chain of `Platform.isX` that
/// names every worker platform (`isWindows || isLinux || isMacOS`, maybe with
/// mobile ones: true on every worker), and its negation, an `&&` chain of
/// `!Platform.isX` naming all of them (false on every worker).
///
/// BUG-5917 (2026-12-07): onnx_desktop_ffi_backend_guard_test's
/// `desktop = isWindows || isLinux || isMacOS` pinned the file to macOS,
/// where the result is the same as on Windows / Linux; with no Mac free,
/// every PR's local gate stalled on it and went red with 597 / 598 run.
Set<int> _platformInvariantChecks(List<_Tok> toks) {
  // `Platform.isX` at [i] (after an optional `!` when [negated]): the
  // platform named and the index after it, or null.
  ({String name, int from, int next})? term(int i, {required bool negated}) {
    int j = i;
    if (negated) {
      if (j >= toks.length || !toks[j].isPunct('!')) return null;
      j++;
    }
    if (j + 2 >= toks.length ||
        !toks[j].isWord('Platform') ||
        !toks[j + 1].isPunct('.')) {
      return null;
    }
    final String name = toks[j + 2].text;
    if (!name.startsWith('is') || toks[j + 2].punct) return null;
    return (name: name, from: j, next: j + 3);
  }

  bool joiner(int i, String c) =>
      i + 1 < toks.length && toks[i].isPunct(c) && toks[i + 1].isPunct(c);

  const Map<String, DistPlatform> named = <String, DistPlatform>{
    'isWindows': DistPlatform.windows,
    'isMacOS': DistPlatform.macos,
    'isLinux': DistPlatform.linux,
  };
  final Set<int> out = <int>{};
  for (final (bool negated, String op) in <(bool, String)>[
    (false, '|'),
    (true, '&'),
  ]) {
    int i = 0;
    while (i < toks.length) {
      final ({String name, int from, int next})? first = term(
        i,
        negated: negated,
      );
      if (first == null) {
        i++;
        continue;
      }
      final List<int> words = <int>[first.from];
      final Set<DistPlatform> covered = <DistPlatform>{
        if (named[first.name] != null) named[first.name]!,
      };
      int k = first.next;
      while (joiner(k, op)) {
        final ({String name, int from, int next})? more = term(
          k + 2,
          negated: negated,
        );
        if (more == null) break;
        words.add(more.from);
        final DistPlatform? p = named[more.name];
        if (p != null) covered.add(p);
        k = more.next;
      }
      // `&&` binds tighter than `||`: an `||` chain with an `&&` (or a `!`)
      // against either end only has part of a term (`a && isW || isL ...`
      // is `(a && isW) || ...`, not the same everywhere).
      final bool bound =
          !negated &&
          ((first.from > 0 && toks[first.from - 1].isPunct('!')) ||
              (first.from > 1 && joiner(first.from - 2, '&')) ||
              joiner(k, '&'));
      if (!bound && covered.length == DistPlatform.values.length) {
        out.addAll(words);
      }
      i = k > i ? k : i + 1;
    }
  }
  return out;
}

/// The token indices (of the `Platform` word) of platform checks that only
/// spell how the host names one and the same thing for a launch, so that the
/// suite does and asserts the same on every platform:
///
/// - `runInShell: Platform.isWindows`;
/// - `Platform.isWindows ? 'node.exe' : 'node'`, lists of such names and
///   `'$sdk/bin/dart${Platform.isWindows ? '.exe' : ''}'`: every literal of
///   both arms is the same program once `.exe` is taken off;
/// - `Platform.isWindows ? ';' : ':'`, the separator of a PATH.
///
/// 2026-12-25: this file-name spelling alone tied some 120 suites that run
/// popup.js / reader scripts in node to Windows, and a merge gate waited for
/// the one machine that runs those. Anything else an arm holds (a path, an
/// error code, a call, a matcher) is a difference in what is tested and pins
/// as before; so does a choice written inside an `expect(...)`, which says
/// what the code under test answers here.
Set<int> _hostSpellingChecks(List<_Tok> toks) {
  const Set<String> hosts = <String>{'isWindows', 'isMacOS', 'isLinux'};
  bool check(int i) =>
      i + 2 < toks.length &&
      toks[i].isWord('Platform') &&
      toks[i + 1].isPunct('.') &&
      hosts.contains(toks[i + 2].text);

  // The literals of the arm at [i] into [names], the checks it is itself
  // chosen by into [used]; the index after it, or null for any other arm.
  int? arm(int i, List<String> names, List<int> used) {
    if (i >= toks.length) return null;
    final int from = toks[i].isPunct('!') ? i + 1 : i;
    if (check(from)) {
      if (from + 3 >= toks.length || !toks[from + 3].isPunct('?')) return null;
      final int? then = arm(from + 4, names, used);
      if (then == null || then >= toks.length || !toks[then].isPunct(':')) {
        return null;
      }
      used.add(from);
      return arm(then + 1, names, used);
    }
    if (toks[i].string case final String one) {
      names.add(one);
      return i + 1;
    }
    int k = toks[i].isWord('const') ? i + 1 : i;
    if (k + 2 < toks.length &&
        toks[k].isPunct('<') &&
        toks[k + 1].isWord('String') &&
        toks[k + 2].isPunct('>')) {
      k += 3;
    }
    if (k >= toks.length || !toks[k].isPunct('[')) return null;
    for (k++; k < toks.length && !toks[k].isPunct(']'); k++) {
      if (toks[k].string case final String one) {
        names.add(one);
      } else if (!toks[k].isPunct(',')) {
        return null;
      }
    }
    return k + 1;
  }

  bool sameThing(List<String> names) {
    if (names.toSet().difference(const <String>{';', ':'}).isEmpty) {
      return names.length == 2;
    }
    String program(String s) {
      final String last = s.split(RegExp(r'[/\\]')).last;
      return last.endsWith('.exe') ? last.substring(0, last.length - 4) : last;
    }

    return names.any((String s) => s.endsWith('.exe')) &&
        names.map(program).toSet().length == 1;
  }

  // Inside the parentheses of an `expect(` of the same statement.
  bool asserted(int i) {
    int depth = 0;
    for (int k = i - 1; k > 0; k--) {
      final _Tok t = toks[k];
      if (t.isPunct(')') || t.isPunct(']') || t.isPunct('}')) depth++;
      if (t.isPunct('(') || t.isPunct('[') || t.isPunct('{')) {
        if (depth > 0) {
          depth--;
        } else if (t.isPunct('(') && toks[k - 1].text.startsWith('expect')) {
          return true;
        }
      }
      if (depth == 0 && t.isPunct(';')) return false;
    }
    return false;
  }

  final Set<int> out = <int>{};
  for (int i = 0; i < toks.length; i++) {
    if (!check(i) || out.contains(i)) continue;
    if (i > 1 &&
        toks[i - 1].isPunct(':') &&
        toks[i - 2].isWord('runInShell') &&
        i + 3 < toks.length &&
        (toks[i + 3].isPunct(',') || toks[i + 3].isPunct(')'))) {
      out.add(i);
      continue;
    }
    final int start = i > 0 && toks[i - 1].isPunct('!') ? i - 1 : i;
    // The whole condition: not the tail of `a && Platform.isWindows ? ...`.
    if (start > 0 &&
        (toks[start - 1].isPunct('&') || toks[start - 1].isPunct('|'))) {
      continue;
    }
    final List<String> names = <String>[];
    final List<int> used = <int>[];
    final int? end = arm(start, names, used);
    if (end == null || !sameThing(names) || asserted(i)) continue;
    // Both arms are the value itself, not the start of a longer expression.
    if (end < toks.length &&
        !(toks[end].punct && ',;)]}'.contains(toks[end].text))) {
      continue;
    }
    out.addAll(used);
  }
  return out;
}

/// The token indices (of the `Platform` word) of platform checks that only
/// keep something from running on the platform they name, so that a run there
/// is the one that shows least:
///
/// - `if (!Platform.isWindows) ...` with no `else` and nothing in it that
///   leaves (`return`, `throw`, ...): the others do the same and that on top;
/// - `if (Platform.isWindows) return;`: the rest of the test is the others'.
///
/// 2026-12-25: a `chmod +x` or a file mode checked off Windows pinned the file
/// to Windows, the one place where neither ran.
Set<int> _idleSideChecks(List<_Tok> toks) {
  const Set<String> leaves = <String>{
    'return',
    'break',
    'continue',
    'throw',
    'rethrow',
    'fail',
    'markTestSkipped',
  };
  final Set<int> out = <int>{};
  for (int i = 0; i + 6 < toks.length; i++) {
    if (!toks[i].isWord('if') || !toks[i + 1].isPunct('(')) continue;
    final bool not = toks[i + 2].isPunct('!');
    final int at = not ? i + 3 : i + 2;
    if (at + 4 >= toks.length ||
        !_isPlatformCheck(toks, at) ||
        !toks[at + 2].text.startsWith('is') ||
        !toks[at + 3].isPunct(')')) {
      continue;
    }
    final int from = at + 4;
    final bool block = toks[from].isPunct('{');
    final int end = block ? _closing(toks, from) : _valueEnd(toks, from);
    if (end < 0 || end >= toks.length) continue;
    // Past the `}` or the `;`; an element of a collection ends at its comma
    // or bracket, and an `else` of one stands inside the value just read.
    final int next = block || toks[end].isPunct(';') ? end + 1 : end;
    if (next < toks.length && toks[next].isWord('else')) continue;
    final List<_Tok> body = toks.sublist(block ? from + 1 : from, end);
    if (not) {
      if (!body.any(
        (_Tok t) => t.isWord('else') || leaves.any((String w) => t.isWord(w)),
      )) {
        out.add(at);
      }
    } else if (body.isNotEmpty &&
        body.first.isWord('return') &&
        (body.length == 1 || body.length == 2 && body[1].isPunct(';'))) {
      out.add(at);
    }
  }
  return out;
}

/// The host [os] names (`Platform.operatingSystem`).
DistPlatform? _platformNamed(String os) => switch (os) {
  'windows' => DistPlatform.windows,
  'macos' => DistPlatform.macos,
  'linux' => DistPlatform.linux,
  _ => null,
};

/// The index of the bracket closing the one at [open], or -1.
int _closing(List<_Tok> toks, int open) {
  int depth = 0;
  for (int k = open; k < toks.length; k++) {
    final _Tok t = toks[k];
    if (t.isPunct('(') || t.isPunct('[') || t.isPunct('{')) depth++;
    if (t.isPunct(')') || t.isPunct(']') || t.isPunct('}')) {
      depth--;
      if (depth == 0) return k;
    }
  }
  return -1;
}

/// The names of [toks] whose value depends on the host platform: functions
/// and getters whose body has a `Platform.isX` check or names one of these,
/// and names one of whose values ([defs]) does.
Set<String> _platformNames(
  List<_Tok> toks,
  Map<String, List<(int, int)>> defs,
) {
  // name -> the token ranges of its bodies / values.
  final Map<String, List<(int, int)>> bodies = <String, List<(int, int)>>{
    for (final MapEntry<String, List<(int, int)>> e in defs.entries)
      e.key: <(int, int)>[...e.value],
  };
  for (int i = 0; i + 1 < toks.length; i++) {
    final _Tok name = toks[i];
    if (name.string != null || name.punct) continue;
    int k = i + 1;
    if (toks[k].isPunct('(')) {
      k = _closing(toks, k);
      if (k < 0) continue;
      k++;
    } else if (!(i > 0 && toks[i - 1].isWord('get'))) {
      continue;
    }
    while (k < toks.length &&
        (toks[k].isWord('async') || toks[k].isWord('sync'))) {
      k++;
    }
    if (k + 1 < toks.length &&
        toks[k].isPunct('=') &&
        toks[k + 1].isPunct('>')) {
      (bodies[name.text] ??= <(int, int)>[]).add((
        k + 2,
        _valueEnd(toks, k + 2),
      ));
    } else if (k < toks.length && toks[k].isPunct('{')) {
      final int end = _closing(toks, k);
      if (end > k) (bodies[name.text] ??= <(int, int)>[]).add((k + 1, end));
    }
  }
  final Set<String> out = <String>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, List<(int, int)>> e in bodies.entries) {
      if (out.contains(e.key)) continue;
      final bool depends = e.value.any(((int, int) r) {
        for (int k = r.$1; k < r.$2; k++) {
          if (_isPlatformCheck(toks, k)) return true;
          final _Tok t = toks[k];
          if (t.string == null &&
              !t.punct &&
              t.text != e.key &&
              out.contains(t.text)) {
            return true;
          }
        }
        return false;
      });
      if (depends) {
        out.add(e.key);
        grew = true;
      }
    }
  }
  return out;
}

/// The tokens [from] .. [end] with every name that has exactly one value in
/// [defs] replaced by that value, in brackets, transitively; the source
/// tokens read go into [used]. Null where a name that depends on the host
/// ([platform]) cannot be read that way: a function or getter, a name with
/// several values, a value that names itself. With [every], each name
/// with exactly one value is read through, not only the host's (a
/// `testOn:` has to end up one string).
List<_Tok>? _resolved(
  List<_Tok> toks,
  int from,
  int end,
  Map<String, List<(int, int)>> defs,
  Set<String> platform,
  Set<int> used,
  Set<String> reading, {
  bool every = false,
}) {
  final List<_Tok> out = <_Tok>[];
  for (int j = from; j < end; j++) {
    final _Tok t = toks[j];
    used.add(j);
    // `c.w` / `C.w` / `c?.w` where some declaration `w` of the file (a
    // field, a getter, a method) depends on the host: which one this is
    // cannot be read from the tokens (2026-12-02, second review of #4821:
    // `skip: c.w ? ...` with `final bool w = Platform.isWindows;` in a
    // class pinned the file to Windows and no guard saw it).
    if (j > 0 &&
        toks[j - 1].isPunct('.') &&
        t.string == null &&
        !t.punct &&
        !(j > 1 && toks[j - 2].isWord('Platform')) &&
        platform.contains(t.text)) {
      return null;
    }
    final bool name =
        t.string == null &&
        !t.punct &&
        !(j > 0 && toks[j - 1].isPunct('.')) &&
        !t.isWord('Platform');
    final List<(int, int)>? values = defs[t.text];
    final bool host = name && platform.contains(t.text);
    if (!name ||
        !host &&
            !(every &&
                values != null &&
                values.length == 1 &&
                !reading.contains(t.text))) {
      out.add(t);
      continue;
    }
    final bool call = j + 1 < end && toks[j + 1].isPunct('(');
    if (values == null ||
        values.length != 1 ||
        call ||
        reading.contains(t.text)) {
      return null;
    }
    final List<_Tok>? inner = _resolved(
      toks,
      values.single.$1,
      values.single.$2,
      defs,
      platform,
      used,
      <String>{...reading, t.text},
      every: every,
    );
    if (inner == null) return null;
    out
      ..add(const _Tok.punct('('))
      ..addAll(inner)
      ..add(const _Tok.punct(')'));
  }
  return out;
}

List<_Gate> _testGates(List<_Tok> toks) {
  final List<_Gate> out = <_Gate>[];
  final Map<String, List<(int, int)>> defs = _definitions(toks);
  final Set<String> platform = _platformNames(toks, defs);
  for (int i = 0; i + 2 < toks.length; i++) {
    final bool testOn = toks[i].isWord('testOn');
    if (!(testOn || toks[i].isWord('skip')) || !toks[i + 1].isPunct(':')) {
      continue;
    }
    // `cond ? skip : x` is no named argument.
    if (i > 0 && toks[i - 1].isPunct('?')) continue;
    final int from = i + 2;
    final int end = _valueEnd(toks, from);
    final String text = toks
        .sublist(from, end)
        .map((_Tok t) => t.string == null ? t.text : "'${t.string}'")
        .join(' ');
    final Set<int> used = <int>{};
    List<_Tok>? value = _resolved(
      toks,
      from,
      end,
      defs,
      platform,
      used,
      const <String>{},
      every: testOn,
    );
    if (value == null) {
      out.add(_Gate(used, null, text));
      continue;
    }
    if (testOn) {
      while (value!.length > 2 &&
          value.first.isPunct('(') &&
          value.last.isPunct(')')) {
        value = value.sublist(1, value.length - 1);
      }
      final String? selector = value.length == 1 ? value.single.string : null;
      out.add(
        _Gate(
          used,
          selector == null ? null : platformsAdmittedBy(selector),
          text,
        ),
      );
      continue;
    }
    final List<_Tok> v = value;
    if (!<int>[
      for (int j = 0; j < v.length; j++) j,
    ].any((int j) => _isPlatformCheck(v, j))) {
      // Not the host's to decide: runs (or skips) on every platform alike.
      out.add(_Gate(used, DistPlatform.values.toSet(), text));
      continue;
    }
    Set<DistPlatform>? admits = <DistPlatform>{};
    for (final DistPlatform p in DistPlatform.values) {
      final Set<bool>? can = _SkipEval(v, p).run();
      if (can == null) {
        admits = null;
        break;
      }
      if (can.contains(false)) admits!.add(p);
    }
    out.add(_Gate(used, admits, text));
  }
  return out;
}

/// Evaluates a `skip:` value on host [_host] to the values it can have
/// there: true where the test is skipped (a reason string, `true`), false
/// where it runs (`null`, `false`). What is not a platform check, a literal
/// or one of `! && || ? : ( )` -- a variable, a call, a comparison -- may be
/// either; `a ?? b` is a where a is set. Null when the value does not
/// parse as that.
class _SkipEval {
  _SkipEval(this._t, this._host);

  final List<_Tok> _t;
  final DistPlatform _host;
  int _i = 0;

  static const Set<bool> _either = <bool>{true, false};

  Set<bool>? run() {
    try {
      final Set<bool> v = _ternary();
      return _i == _t.length ? v : null;
    } on FormatException {
      return null;
    }
  }

  bool _at(String punct, [int ahead = 0]) =>
      _i + ahead < _t.length && _t[_i + ahead].isPunct(punct);

  bool get _atOperator =>
      _i >= _t.length ||
      _at('?') ||
      _at(':') ||
      _at(')') ||
      (_at('|') && _at('|', 1)) ||
      (_at('&') && _at('&', 1));

  Set<bool> _ternary() {
    final Set<bool> c = _ifNull();
    if (!_at('?')) return c;
    _i++;
    final Set<bool> a = _ternary();
    if (!_at(':')) throw const FormatException('no :');
    _i++;
    final Set<bool> b = _ternary();
    return <bool>{if (c.contains(true)) ...a, if (c.contains(false)) ...b};
  }

  /// `a ?? b`: a where it is set (a reason), else b.
  Set<bool> _ifNull() {
    Set<bool> v = _or();
    while (_at('?') && _at('?', 1)) {
      _i += 2;
      final Set<bool> r = _or();
      v = <bool>{if (v.contains(true)) true, if (v.contains(false)) ...r};
    }
    return v;
  }

  Set<bool> _or() {
    Set<bool> v = _and();
    while (_at('|') && _at('|', 1)) {
      _i += 2;
      final Set<bool> r = _and();
      v = <bool>{
        for (final bool x in v)
          for (final bool y in r) x || y,
      };
    }
    return v;
  }

  Set<bool> _and() {
    Set<bool> v = _unary();
    while (_at('&') && _at('&', 1)) {
      _i += 2;
      final Set<bool> r = _unary();
      v = <bool>{
        for (final bool x in v)
          for (final bool y in r) x && y,
      };
    }
    return v;
  }

  Set<bool> _unary() {
    if (_at('!') && !_at('=', 1)) {
      _i++;
      return <bool>{for (final bool x in _unary()) !x};
    }
    if (_at('(')) {
      _i++;
      final Set<bool> v = _ternary();
      if (!_at(')')) throw const FormatException('no )');
      _i++;
      return _atOperator ? v : _rest();
    }
    if (_i >= _t.length) throw const FormatException('end');
    final _Tok t = _t[_i];
    // Before the literals: `'windows' == Platform.operatingSystem` starts
    // with one.
    final ({String os, bool not, int from, int to})? cmp = _osCompared(_t, _i);
    if (cmp != null) {
      final bool on = (_platformNamed(cmp.os) == _host) != cmp.not;
      _i = cmp.to;
      return _atOperator ? <bool>{on} : _rest();
    }
    final Set<bool>? known = t.string != null
        ? const <bool>{true}
        : t.isWord('null') || t.isWord('false')
        ? const <bool>{false}
        : t.isWord('true')
        ? const <bool>{true}
        : null;
    if (known != null) {
      _i++;
      return _atOperator ? known : _rest();
    }
    if (t.isWord('Platform') &&
        _at('.', 1) &&
        _i + 2 < _t.length &&
        _t[_i + 2].isWord('operatingSystem')) {
      throw const FormatException('operatingSystem not compared to a name');
    }
    if (t.isWord('Platform') && _at('.', 1) && _i + 2 < _t.length) {
      final bool? on = switch (_t[_i + 2].text) {
        'isWindows' => _host == DistPlatform.windows,
        'isMacOS' => _host == DistPlatform.macos,
        'isLinux' => _host == DistPlatform.linux,
        'isAndroid' || 'isIOS' || 'isFuchsia' => false,
        _ => null,
      };
      if (on != null) {
        _i += 3;
        return _atOperator ? <bool>{on} : _rest();
      }
    }
    return _rest();
  }

  /// Anything else, up to the next operator outside brackets: either.
  Set<bool> _rest() {
    int depth = 0;
    final int from = _i;
    for (; _i < _t.length; _i++) {
      final _Tok t = _t[_i];
      if (depth == 0 && _atOperator) break;
      if (t.isPunct('(') || t.isPunct('[') || t.isPunct('{')) depth++;
      if (t.isPunct(')') || t.isPunct(']') || t.isPunct('}')) depth--;
    }
    if (_i == from) throw const FormatException('empty operand');
    return _either;
  }
}

/// The host executables ([kDistHostExecutables], by capability) the code
/// of a Dart file starts: a program name of one as a string literal in a
/// file that starts processes (`Process.start` / `run` / `runSync`), an
/// import of one of its [DistHostExecutable.helpers], or one of its
/// [DistHostExecutable.markers] or [DistHostExecutable.scriptText]. Only code counts, as in
/// [scanSuiteRequirement] (which adds these to a suite's requirement): a
/// name in a comment or inside a longer string does not.
///
/// By name rather than by the first argument of the call on purpose: tests
/// pick the program into a variable first (`for (name in ['node.exe',
/// 'node'])`, `nodeExe = ...`), and a requirement that is not seen sends the
/// suite to a node without the program, where it fails or skips there only.
Set<String> distHostExecutablesStarted(String source) =>
    _hostExecutablesStarted(_dartTokens(source));

/// Like [distHostExecutablesStarted], by program name only (no helper
/// import, no marker): what a helper library must be registered for in
/// [DistHostExecutable.helpers] (dist_host_exe_guard_test.dart).
Set<String> distHostExecutablesNamed(String source) =>
    _hostExecutablesStarted(_dartTokens(source), byNameOnly: true);

/// The programs [source]'s code starts by a string literal written as the
/// first argument of `Process.start` / `run` / `runSync` (the last path
/// segment of it): what dist_host_exe_guard_test.dart checks against
/// [kDistHostExecutables] and [kDistBaselinePrograms].
Set<String> distProgramsStartedByName(String source) {
  final List<_Tok> toks = _dartTokens(source);
  final Set<String> out = <String>{};
  for (int i = 0; i + 4 < toks.length; i++) {
    if (!_isProcessLaunch(toks, i)) continue;
    final String? program = toks[i + 4].string;
    if (program == null || program.isEmpty) continue;
    out.add(program.split(RegExp(r'[/\\]')).last);
  }
  return out;
}

/// A direct child process launch, including a computed executable. The
/// Linux CI batch planner uses this only for placement, never selection.
bool distSuiteStartsProcess(String source) {
  if (!source.contains('Process')) return false;
  final List<_Tok> toks = _dartTokens(source);
  for (int i = 0; i < toks.length; i++) {
    if (_isProcessLaunch(toks, i)) return true;
  }
  return false;
}

/// What a suite keeps busy beside its own tester, and so which suites it shares
/// a batch with.
enum SuiteLoad {
  /// Nothing.
  tester,

  /// Processes it waits for: the tester is idle while they run.
  processes,

  /// A browser, which answers by the clock: page timers, frames, a real click.
  browser;

  /// The places of how many testers a batch of these takes, so that while it
  /// runs no more cores are asked for than there are.
  ///
  /// Measured on four cores (2027-01-01): a tester keeps 1.0 to 1.3 of them
  /// busy, and the 68 browser suites with their browsers 0.6 on average, but 1.3
  /// for one time in ten, and all through the longest (one page script that
  /// computes). Beside three testers that is 5 cores; beside two it is 4.
  int get testers => this == browser ? 2 : 1;
}

/// What the suite [source] keeps busy beside its tester. A launch through a
/// helper counts where the scheduler knows it too: the browser by the
/// capability, which decides what machine a suite may go to
/// (shard_browser_suites_guard_test.dart: no browser suite goes without).
SuiteLoad distSuiteLoad(String source) =>
    scanSuiteRequirement(source).capabilities.contains('chrome')
    ? SuiteLoad.browser
    : distSuiteStartsProcess(source)
    ? SuiteLoad.processes
    : SuiteLoad.tester;

/// `Process . start|run|runSync (` at [i].
bool _isProcessLaunch(List<_Tok> toks, int i) =>
    i + 3 < toks.length &&
    toks[i].isWord('Process') &&
    toks[i + 1].isPunct('.') &&
    (toks[i + 2].isWord('start') ||
        toks[i + 2].isWord('run') ||
        toks[i + 2].isWord('runSync')) &&
    toks[i + 3].isPunct('(');

/// Words after which `[` opens a list literal rather than an index.
const Set<String> _kListAfter = <String>{
  'await',
  'case',
  'const',
  'else',
  'final',
  'in',
  'return',
  'var',
  'yield',
};

/// The string literal at [i] is a key, not a value that could name a
/// program: a map key (`{'node': ...}`, `, 'node': ...`), a switch case
/// (`case 'node':`) or an index (`row['node']`). (2026-11-30:
/// sched_dist_job_test reads `batch['node']` and starts git.)
bool _isLookupKey(List<_Tok> toks, int i) {
  final _Tok? before = i > 0 ? toks[i - 1] : null;
  final _Tok? after = i + 1 < toks.length ? toks[i + 1] : null;
  if (after != null && after.isPunct(':')) {
    return before != null &&
        (before.isPunct('{') || before.isPunct(',') || before.isWord('case'));
  }
  if (before != null &&
      before.isPunct('[') &&
      after != null &&
      after.isPunct(']') &&
      i > 1) {
    final _Tok owner = toks[i - 2];
    return owner.isPunct(')') ||
        owner.isPunct(']') ||
        owner.isPunct('!') ||
        (owner.string == null &&
            !owner.punct &&
            !_kListAfter.contains(owner.text));
  }
  return false;
}

/// Plain expected values cannot be launch arguments (BUG-6883).
/// Keep the actual value and any computed matcher input: either can
/// invoke a program, including via a helper accepting a name.
Set<int> _literalExpectations(List<_Tok> toks) {
  const Set<String> matchers = <String>{
    'contains',
    'containsAll',
    'containsAllInOrder',
    'equals',
    'orderedEquals',
    'unorderedEquals',
  };
  final Set<int> out = <int>{};
  for (int i = 0; i + 2 < toks.length; i++) {
    if (!(toks[i].isWord('expect') || toks[i].isWord('expectLater')) ||
        !toks[i + 1].isPunct('(')) {
      continue;
    }
    final int comma = _valueEnd(toks, i + 2);
    if (comma >= toks.length || !toks[comma].isPunct(',')) continue;
    int from = comma + 1;
    int end = _valueEnd(toks, from);
    if (from + 2 < end &&
        matchers.contains(toks[from].text) &&
        toks[from + 1].isPunct('(') &&
        _closing(toks, from + 1) == end - 1) {
      from += 2;
      end--;
    }
    if (from >= end) continue;
    if (from + 1 == end && toks[from].string != null) {
      out.add(from);
      continue;
    }
    if (toks[from].isWord('const')) from++;
    if (from + 2 < end &&
        toks[from].isPunct('<') &&
        toks[from + 1].isWord('String') &&
        toks[from + 2].isPunct('>')) {
      from += 3;
    }
    if (from + 1 >= end ||
        !(toks[from].isPunct('[') || toks[from].isPunct('{')) ||
        _closing(toks, from) != end - 1) {
      continue;
    }
    if (toks
        .getRange(from + 1, end - 1)
        .every((_Tok t) => t.string != null || t.isPunct(','))) {
      for (int k = from + 1; k < end - 1; k++) {
        if (toks[k].string != null) out.add(k);
      }
    }
  }
  return out;
}

/// The command words of a shell script line: after its start, a separator or
/// a word that takes a command, past variable assignments.
final RegExp _shellCommand = RegExp(
  r'(?:^|[;|&(`{]|\b(?:then|do|else|elif|if|while|until|exec|env|nohup|xargs)\s|!\s)'
  r'\s*(?:[A-Za-z_]\w*=[^\s(`]*\s+)*"?([\w.+/$-]+)"?(?=$|[\s;|&)<>`])',
);

/// A script [line] runs: `bash x.sh`, `source x.sh`, `. x.sh`.
final RegExp _shellScript = RegExp(
  r"""(?:\b(?:bash|sh|source)|^\s*\.)\s+["']?([^\s"';|&]*\.sh)\b""",
);

Set<String> _needsOfNames(List<_Tok> toks, Map<String, Set<String>> entries) =>
    <String>{
      if (entries.isNotEmpty)
        for (final _Tok t in toks)
          if (t.string == null && !t.punct) ...?entries[t.text],
    };

/// What the declarations a suite imports need of the host's session (the
/// [DistHostExecutable.onlyOn] entries: follow a link it makes, seal with
/// DPAPI, ask WMI), read from their own code: a suite that never writes the
/// word needs it all the same when it calls a function that does (BUG-6861:
/// openHeavyAnalyzeVia makes a junction; a refused vault swallowed by the code
/// under test left no error to tell by).
///
/// Through the declarations of the suite's helpers (Dart under a `test/`)
/// as far as they go; of anything else only what one file's declarations do
/// themselves or through each other. Further would reach the whole app from
/// any page and tie every widget test to the machines that have all three.
class DistEntryScan {
  /// [read]: a file's text by its path in the repo, null when there is none.
  DistEntryScan(this._read);

  final String? Function(String path) _read;
  final Map<String, Map<String, Set<String>>> _of =
      <String, Map<String, Set<String>>>{};

  static final RegExp _import = RegExp(
    r'''^\s*(import|export)\s+['"]([^'"]+\.dart)['"]''',
    multiLine: true,
  );

  static const String _table = 'fushi/tool/test_flow/dist_plan.dart';

  /// Nothing without one of these can need any (most of the repo).
  static final RegExp _maybe = RegExp(
    r'\bLink\b|mklink|CryptProtectData|WindowsSecureStorageFile|Win32_|'
    r'processTable|credentials\.set|TrackingPluginEngine|MusicPluginNative',
  );

  /// The names the imports of [path] (in the repo) bring that need
  /// something, and what.
  Map<String, Set<String>> reachedFrom(String path, String source) =>
      _reached(path, source, <String>{path});

  Map<String, Set<String>> _reached(
    String path,
    String source,
    Set<String> above, {
    bool exportsOnly = false,
  }) {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final RegExpMatch m in _import.allMatches(source)) {
      if (exportsOnly && m[1] != 'export') continue;
      final String? file = _resolve(path, m[2]!);
      if (file == null || above.contains(file)) continue;
      _declared(file, <String>{...above, file}).forEach((
        String name,
        Set<String> caps,
      ) {
        (out[name] ??= <String>{}).addAll(caps);
      });
    }
    return out;
  }

  Map<String, Set<String>> _declared(String path, Set<String> above) {
    final Map<String, Set<String>>? known = _of[path];
    if (known != null) return known;
    // This file names the words it looks for: data, not a use.
    final String? source = path == _table ? null : _read(path);
    if (source == null) return _of[path] = const <String, Set<String>>{};
    final bool helper = path.startsWith('test/') || path.contains('/test/');
    final Map<String, Set<String>> from = _reached(
      path,
      source,
      above,
      exportsOnly: !helper,
    );
    final Map<String, Set<String>> own = <String, Set<String>>{};
    if (_maybe.hasMatch(source) || (helper && from.isNotEmpty)) {
      final List<(String, List<_Tok>)> all = _declarations(_dartTokens(source));
      for (final (String name, List<_Tok> toks) in all) {
        final Set<String> caps = <String>{
          ..._sessionNeeds(toks),
          if (helper) ..._needsOfNames(toks, from),
        };
        if (caps.isNotEmpty) (own[name] ??= <String>{}).addAll(caps);
      }
      // Through each other, until nothing is added.
      for (bool more = own.isNotEmpty; more;) {
        more = false;
        for (final (String name, List<_Tok> toks) in all) {
          final Set<String> caps = _needsOfNames(toks, own);
          final Set<String> has = own[name] ?? const <String>{};
          if (caps.difference(has).isEmpty) continue;
          own[name] = <String>{...has, ...caps};
          more = true;
        }
      }
    }
    // What it exports is imported with it.
    final Map<String, Set<String>> out = <String, Set<String>>{
      if (!helper) ...from,
      ...own,
    };
    // Below a helper that is imported back an answer is only as complete as
    // what stood above it: kept when a suite itself imports the file.
    return above.length == 2 || from.isEmpty ? _of[path] = out : out;
  }

  /// The file [uri], imported by [from], is in the repo; null for one that
  /// is not ours.
  static String? _resolve(String from, String uri) {
    if (uri.startsWith('dart:')) return null;
    if (uri.startsWith('package:')) {
      final int slash = uri.indexOf('/');
      if (slash < 0) return null;
      final String package = uri.substring('package:'.length, slash);
      final String rest = uri.substring(slash + 1);
      if (package == 'fushi') return 'fushi/lib/$rest';
      return package.startsWith('fushi_')
          ? 'packages/$package/lib/$rest'
          : null;
    }
    return Uri.parse(from).resolve(uri).path.replaceFirst(RegExp('^/'), '');
  }
}

/// What the code of one declaration needs of the session. Not every `Link(`:
/// reading or deleting one is no matter of following it, making one is.
Set<String> _sessionNeeds(List<_Tok> toks) {
  final Set<String> out = <String>{
    for (final String c in _hostExecutablesStarted(toks))
      if (c != 'dir-links' &&
          kDistHostExecutables.any(
            (DistHostExecutable e) => e.capability == c && e.onlyOn != null,
          ))
        c,
  };
  final Set<String> links = <String>{};
  bool makes(int i) =>
      i + 1 < toks.length &&
      toks[i].isPunct('.') &&
      (toks[i + 1].isWord('create') || toks[i + 1].isWord('createSync'));
  for (int i = 0; i < toks.length; i++) {
    if (toks[i].string case final String s
        when s == 'mklink' || s.contains('mklink ')) {
      out.add('dir-links');
    }
    if (links.contains(toks[i].text) && makes(i + 1)) out.add('dir-links');
    if (!toks[i].isWord('Link') ||
        i + 1 >= toks.length ||
        !toks[i + 1].isPunct('(')) {
      continue;
    }
    if (i > 1 && toks[i - 1].isPunct('=')) links.add(toks[i - 2].text);
    int depth = 0;
    for (int j = i + 1; j < toks.length; j++) {
      if (toks[j].isPunct('(')) depth++;
      if (toks[j].isPunct(')') && --depth == 0) {
        if (makes(j + 1)) out.add('dir-links');
        break;
      }
    }
  }
  return out;
}

/// The top-level declarations of a library: each one's name and tokens.
List<(String, List<_Tok>)> _declarations(List<_Tok> toks) {
  final List<(String, List<_Tok>)> out = <(String, List<_Tok>)>[];
  int start = 0;
  int depth = 0;
  String? name;
  for (int i = 0; i < toks.length; i++) {
    final _Tok t = toks[i];
    if (depth == 0 && name == null && i > start) {
      final _Tok before = toks[i - 1];
      final bool word = before.string == null && !before.punct;
      if (word &&
          const <String>{
            'class',
            'mixin',
            'enum',
            'extension',
            'get',
          }.contains(before.text) &&
          t.string == null &&
          !t.punct) {
        if (t.text != 'class') name = t.text;
      } else if ((t.isPunct('(') || t.isPunct('=') || t.isPunct('<')) &&
          word &&
          before.text != 'Function' &&
          !(i > 1 && toks[i - 2].isPunct('@'))) {
        // `Future<void> f(`: the name is the word before the parenthesis;
        // before `<` only when the type parameters lead to one.
        if (!t.isPunct('<') || _typeParametersOfFunction(toks, i)) {
          name = before.text;
        }
      }
    }
    if (t.isPunct('(') || t.isPunct('[') || t.isPunct('{')) depth++;
    if (t.isPunct(')') || t.isPunct(']') || t.isPunct('}')) depth--;
    if (depth == 0 && (t.isPunct(';') || t.isPunct('}'))) {
      if (name != null) out.add((name, toks.sublist(start, i + 1)));
      start = i + 1;
      name = null;
    }
  }
  return out;
}

/// Whether the `<` at [i] opens the type parameters of a function: the
/// matching `>` stands right before its `(`.
bool _typeParametersOfFunction(List<_Tok> toks, int i) {
  int depth = 0;
  for (int j = i; j < toks.length; j++) {
    if (toks[j].isPunct('<')) depth++;
    if (toks[j].isPunct('>') && --depth == 0) {
      return j + 1 < toks.length && toks[j + 1].isPunct('(');
    }
    if (toks[j].isPunct(';') || toks[j].isPunct('{')) return false;
  }
  return false;
}

/// The host executables ([kDistHostExecutables], by capability) each of
/// [scripts] (shell source by path in the repo) cannot do without: what it
/// starts by name, itself or through another of them it runs. A program it
/// looks for first (`command -v x`, a call whose output it throws away) is
/// one it copes without, and so are the scripts it runs after that.
Map<String, Set<String>> distScriptCapabilities(Map<String, String> scripts) {
  final Map<String, ({Set<String> starts, Set<String> looksFor})> commands =
      <String, ({Set<String> starts, Set<String> looksFor})>{
        for (final MapEntry<String, String> e in scripts.entries)
          e.key: _shellCommands(e.value),
      };
  Set<String> programs(String path, Set<String> seen) => <String>{
    if (seen.add(path))
      for (final String c in commands[path]!.starts)
        if (c.endsWith('.sh')) ...<String>{
          if (_scriptNamed(c, scripts.keys) case final String other)
            ...programs(other, seen).difference(commands[path]!.looksFor),
        } else if (!commands[path]!.looksFor.contains(c))
          c,
  };
  return <String, Set<String>>{
    for (final String path in scripts.keys)
      path: <String>{
        for (final DistHostExecutable e in kDistHostExecutables)
          if (e.viaScripts &&
              programs(path, <String>{}).any(e.programs.contains))
            e.capability,
      },
  };
}

/// What [source] starts -- programs by last path segment, scripts (`….sh`)
/// as written -- and the programs it looks for with `command -v`.
({Set<String> starts, Set<String> looksFor}) _shellCommands(String source) {
  final Set<String> out = <String>{};
  final Set<String> lookedFor = <String>{};
  for (String line in const LineSplitter().convert(source)) {
    line = line.replaceFirst(RegExp(r'(^|\s)#.*$'), '');
    for (final RegExpMatch m in _shellScript.allMatches(line)) {
      out.add(m.group(1)!);
    }
    for (final RegExpMatch m in RegExp(
      r'\bcommand -v ([\w.+-]+)',
    ).allMatches(line)) {
      lookedFor.add(m.group(1)!);
    }
    if (RegExp(r'>\s*/dev/null\s+2>&1').hasMatch(line)) continue;
    for (final RegExpMatch m in _shellCommand.allMatches(line)) {
      out.add(m.group(1)!.split('/').last);
    }
  }
  return (starts: out, looksFor: lookedFor);
}

/// The one of [paths] that [written] (a path as code writes it: from another
/// directory, behind a variable) names, or null when none or several could
/// be meant.
String? _scriptNamed(String written, Iterable<String> paths) {
  final List<String> parts = written.split(RegExp(r'[/\\]'));
  final String tail = parts
      .sublist(
        1 +
            parts.lastIndexWhere(
              (String p) => p.isEmpty || p.startsWith('.') || p.contains(r'$'),
              parts.length - 2,
            ),
      )
      .join('/');
  final List<String> hits = <String>[
    for (final String p in paths)
      if (p == tail || p.endsWith('/$tail')) p,
  ];
  return hits.length == 1 ? hits.single : null;
}

Set<String> _hostExecutablesStarted(
  List<_Tok> toks, {
  bool byNameOnly = false,
  Map<String, Set<String>> scripts = const <String, Set<String>>{},
}) {
  bool launches = false;
  bool shell = false;
  final Set<String> started = <String>{};
  final Set<String> strings = <String>{};
  final Set<int> expected = _literalExpectations(toks);
  final List<String> imports = <String>[];
  for (int i = 0; i < toks.length; i++) {
    final _Tok t = toks[i];
    if (_isProcessLaunch(toks, i)) {
      launches = true;
      if (i + 4 < toks.length) started.add(toks[i + 4].string ?? '');
    }
    final String? s = t.string;
    if (s == 'sh' ||
        s == 'bash' ||
        (s == null && !t.punct && t.text.toLowerCase().contains('bash'))) {
      shell = true;
    }
    if (s != null && !expected.contains(i) && !_isLookupKey(toks, i)) {
      strings.add(s);
    }
    if ((t.isWord('import') || t.isWord('export')) &&
        i + 1 < toks.length &&
        toks[i + 1].string != null) {
      imports.add(toks[i + 1].string!);
    }
  }
  bool matches(List<String> marker) {
    for (int i = 0; i + marker.length <= toks.length; i++) {
      bool all = true;
      for (int k = 0; k < marker.length && all; k++) {
        final String m = marker[k];
        final _Tok t = toks[i + k];
        all = m.length >= 4 && m.startsWith("'*") && m.endsWith("*'")
            ? launches &&
                  (t.string?.contains(m.substring(2, m.length - 2)) ?? false)
            : m.length >= 2 && m.startsWith("'") && m.endsWith("'")
            ? t.string == m.substring(1, m.length - 1)
            : t.string == null && t.text == m;
      }
      if (all) return true;
    }
    return false;
  }

  return <String>{
    for (final DistHostExecutable e in kDistHostExecutables)
      if ((launches &&
              e.programs.any((e.directOnly ? started : strings).contains)) ||
          (!byNameOnly &&
              (imports.any((String uri) => e.helpers.any(uri.endsWith)) ||
                  e.markers.any(matches) ||
                  strings.any((String s) => e.scriptText.any(s.contains)))))
        e.capability,
    // A script it hands to a shell; one it only reads needs nothing.
    if (launches && shell && !byNameOnly)
      for (final String s in strings)
        if (s.endsWith('.sh')) ...?scripts[_scriptNamed(s, scripts.keys)],
  };
}

/// The tags of a test file's library: every string of its leading `@Tags`
/// annotations (package:test reads the tags of the whole file there), not
/// only the capability ones [scanSuiteRequirement] keeps.
Set<String> distSuiteLibraryTags(String source) => <String>{
  for (final (String name, List<_Tok> args) in _leadingAnnotations(
    _dartTokens(source),
  ))
    if (name == 'Tags')
      for (final _Tok t in args)
        if (t.string != null) t.string!,
};

/// `flutter test` / `dart test` options that select tests by name or tag.
const Set<String> _kTestFilterOptions = <String>{
  '--name',
  '-n',
  '--plain-name',
  '--tags',
  '-t',
  '--exclude-tags',
  '-x',
};

/// Whether [testArgs] select tests by name or tag, so a suite (and with it a
/// batch) may legitimately run none of its tests.
bool distTestFilterActive(List<String> testArgs) => testArgs.any((String a) {
  final int eq = a.indexOf('=');
  return _kTestFilterOptions.contains(eq < 0 ? a : a.substring(0, eq));
});

/// The tags `--exclude-tags` / `-x` in [testArgs] exclude (`a,b`, the
/// option repeated, `--exclude-tags=a`). A value that is a boolean selector
/// (`a && b`, `!a`) excludes no tag here: only a plain list says for certain
/// that a tag drops every test carrying it.
Set<String> distExcludedTags(List<String> testArgs) {
  final Set<String> out = <String>{};
  void add(String value) {
    final List<String> tags = <String>[
      for (final String t in value.split(',')) t.trim(),
    ];
    if (tags.every((String t) => RegExp(r'^[A-Za-z_][\w-]*$').hasMatch(t))) {
      out.addAll(tags);
    }
  }

  for (int i = 0; i < testArgs.length; i++) {
    final String a = testArgs[i];
    if ((a == '--exclude-tags' || a == '-x') && i + 1 < testArgs.length) {
      add(testArgs[++i]);
    } else if (a.startsWith('--exclude-tags=')) {
      add(a.substring('--exclude-tags='.length));
    }
  }
  return out;
}

/// Whether excluding [excluded] leaves nothing of the suite [source] to run:
/// its library carries one of them, so every test of it is excluded and
/// `flutter test` reports no event for it at all. Such a suite is not
/// planned (sched_dist_job.dart) and is in no CI unit (suite_timings.dart
/// [appTestFilePartition]): 2026-12-09 the full gate placed the two golden
/// suites under `--exclude-tags golden`, they ran nothing, and "produced no
/// events" made their batch -- and with it a whole unit -- red.
bool distSuiteExcludedWhole(String source, Set<String> excluded) =>
    excluded.isNotEmpty &&
    source.contains('@Tags') &&
    distSuiteLibraryTags(source).any(excluded.contains);

/// The `@TestOn` selectors of a test file: those of its leading (library)
/// annotations, never text in a string or a comment.
List<String> distSuiteTestOn(String source) =>
    _testOnSelectors(_leadingAnnotations(_dartTokens(source)));

List<String> _testOnSelectors(List<(String, List<_Tok>)> annotations) =>
    <String>[
      for (final (String name, List<_Tok> args) in annotations)
        if (name == 'TestOn' && args.isNotEmpty && args.first.string != null)
          args.first.string!,
    ];

/// One token of Dart source: a word (identifier, keyword, number), a
/// punctuation character, or a string literal ([string]: its text without
/// the interpolations, adjacent literals joined; the interpolations' code
/// is tokenized like the rest).
class _Tok {
  const _Tok.word(this.text) : string = null, punct = false;
  const _Tok.punct(this.text) : string = null, punct = true;
  const _Tok.string(String this.string) : text = '', punct = false;

  final String text;
  final String? string;
  final bool punct;

  bool isWord(String name) => string == null && !punct && text == name;
  bool isPunct(String c) => punct && text == c;
}

/// The file's leading annotations (before anything else: the library's):
/// name and the tokens of its arguments, outermost parentheses removed.
List<(String, List<_Tok>)> _leadingAnnotations(List<_Tok> toks) {
  final List<(String, List<_Tok>)> out = <(String, List<_Tok>)>[];
  int i = 0;
  while (i + 1 < toks.length &&
      toks[i].isPunct('@') &&
      toks[i + 1].string == null &&
      !toks[i + 1].punct) {
    String name = toks[i + 1].text;
    i += 2;
    while (i + 1 < toks.length && toks[i].isPunct('.')) {
      name = toks[i + 1].text;
      i += 2;
    }
    final List<_Tok> args = <_Tok>[];
    if (i < toks.length && toks[i].isPunct('(')) {
      int depth = 0;
      for (; i < toks.length; i++) {
        final _Tok t = toks[i];
        if (t.isPunct('(')) depth++;
        if (t.isPunct(')')) depth--;
        if (depth == 0) {
          i++;
          break;
        }
        if (!(depth == 1 && t.isPunct('('))) args.add(t);
      }
    }
    out.add((name, args));
  }
  return out;
}

bool _isWordStart(int c) =>
    (c >= 0x41 && c <= 0x5a) ||
    (c >= 0x61 && c <= 0x7a) ||
    c == 0x5f ||
    c == 0x24;

bool _isWordPart(int c) => _isWordStart(c) || (c >= 0x30 && c <= 0x39);

/// Tokenizes Dart source well enough to tell code from strings and
/// comments: `//` and nested `/* */` comments are dropped; string literals
/// (raw or not, single or triple quoted) become one [_Tok.string] each,
/// their `$name` / `${...}` interpolations tokenized as code.
List<_Tok> _dartTokens(String src) {
  final List<_Tok> out = <_Tok>[];
  _lexInto(src, 0, out, untilBrace: false);
  final List<_Tok> joined = <_Tok>[];
  for (final _Tok t in out) {
    final String? s = t.string;
    final String? last = joined.isEmpty ? null : joined.last.string;
    if (s != null && last != null) {
      joined.last = _Tok.string(last + s);
    } else {
      joined.add(t);
    }
  }
  return joined;
}

/// Lexes [s] from [start] into [out]; with [untilBrace], stops after the
/// `}` that closes an interpolation. Returns the index after what it read.
int _lexInto(String s, int start, List<_Tok> out, {required bool untilBrace}) {
  int i = start;
  int depth = 0;
  final int n = s.length;
  while (i < n) {
    final int c = s.codeUnitAt(i);
    final int next = i + 1 < n ? s.codeUnitAt(i + 1) : -1;
    if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
      i++;
    } else if (c == 0x2f && next == 0x2f) {
      final int eol = s.indexOf('\n', i);
      i = eol < 0 ? n : eol + 1;
    } else if (c == 0x2f && next == 0x2a) {
      int nest = 0;
      while (i < n) {
        if (s.startsWith('/*', i)) {
          nest++;
          i += 2;
        } else if (s.startsWith('*/', i)) {
          nest--;
          i += 2;
          if (nest == 0) break;
        } else {
          i++;
        }
      }
    } else if (c == 0x27 || c == 0x22) {
      i = _lexString(s, i, raw: false, out: out);
    } else if ((c == 0x72 || c == 0x52) &&
        (next == 0x27 || next == 0x22) &&
        (i == 0 || !_isWordPart(s.codeUnitAt(i - 1)))) {
      i = _lexString(s, i + 1, raw: true, out: out);
    } else if (_isWordPart(c)) {
      final int from = i;
      while (i < n && _isWordPart(s.codeUnitAt(i))) {
        i++;
      }
      out.add(_Tok.word(s.substring(from, i)));
    } else {
      if (untilBrace) {
        if (c == 0x7b) depth++;
        if (c == 0x7d) {
          if (depth == 0) return i + 1;
          depth--;
        }
      }
      out.add(_Tok.punct(String.fromCharCode(c)));
      i++;
    }
  }
  return i;
}

/// Lexes the string literal whose opening quote is at [q] into [out]: its
/// text, then the tokens of its interpolations. Returns the index after the
/// closing quote (the line end for an unterminated single-line literal).
int _lexString(String s, int q, {required bool raw, required List<_Tok> out}) {
  final String quote = s[q];
  final String close = s.startsWith(quote * 3, q) ? quote * 3 : quote;
  final bool triple = close.length == 3;
  int i = q + close.length;
  final StringBuffer text = StringBuffer();
  final List<_Tok> code = <_Tok>[];
  final int n = s.length;
  while (i < n) {
    if (s.startsWith(close, i)) {
      i += close.length;
      break;
    }
    final int c = s.codeUnitAt(i);
    final int next = i + 1 < n ? s.codeUnitAt(i + 1) : -1;
    if (!triple && c == 0x0a) break;
    if (!raw && c == 0x5c && next >= 0) {
      text.write(s.substring(i, i + 2));
      i += 2;
    } else if (!raw && c == 0x24 && next == 0x7b) {
      i = _lexInto(s, i + 2, code, untilBrace: true);
    } else if (!raw && c == 0x24 && _isWordStart(next) && next != 0x24) {
      final int from = i + 1;
      i = from;
      while (i < n && _isWordPart(s.codeUnitAt(i)) && s.codeUnitAt(i) != 0x24) {
        i++;
      }
      code.add(_Tok.word(s.substring(from, i)));
    } else {
      text.writeCharCode(c);
      i++;
    }
  }
  out.add(_Tok.string(text.toString()));
  out.addAll(code);
  return i;
}

final RegExp _selectorToken = RegExp(r'[A-Za-z][A-Za-z0-9-]*|&&|\|\||[!()?:]');

/// The host platforms a package:test platform selector (`@TestOn`) admits.
///
/// Evaluates the selector's boolean expression (`!`, `&&`, `||`, `?:`,
/// parentheses) once per platform, with the VM variables package:test defines
/// (`vm`, `windows`, `mac-os`, `linux`, `posix`); browser / mobile variables
/// are false on every worker. A selector that does not parse admits every
/// platform: the runner reports its own error where the suite loads.
Set<DistPlatform> platformsAdmittedBy(String selector) {
  final List<String> tokens = <String>[
    for (final RegExpMatch m in _selectorToken.allMatches(selector))
      m.group(0)!,
  ];
  final String rest = selector
      .replaceAll(_selectorToken, '')
      .replaceAll(RegExp(r'\s'), '');
  if (tokens.isEmpty || rest.isNotEmpty) return DistPlatform.values.toSet();
  try {
    return <DistPlatform>{
      for (final DistPlatform p in DistPlatform.values)
        if (_SelectorEval(tokens, p).run()) p,
    };
  } on FormatException {
    return DistPlatform.values.toSet();
  }
}

class _SelectorEval {
  _SelectorEval(this._tokens, this._platform);

  final List<String> _tokens;
  final DistPlatform _platform;
  int _at = 0;

  bool run() {
    final bool value = _conditional();
    if (_at != _tokens.length) throw const FormatException('trailing tokens');
    return value;
  }

  String? get _peek => _at < _tokens.length ? _tokens[_at] : null;

  void _expect(String token) {
    if (_peek != token) throw FormatException('expected $token');
    _at++;
  }

  bool _conditional() {
    final bool condition = _or();
    if (_peek != '?') return condition;
    _at++;
    final bool then = _conditional();
    _expect(':');
    final bool otherwise = _conditional();
    return condition ? then : otherwise;
  }

  bool _or() {
    bool value = _and();
    while (_peek == '||') {
      _at++;
      final bool right = _and();
      value = value || right;
    }
    return value;
  }

  bool _and() {
    bool value = _unary();
    while (_peek == '&&') {
      _at++;
      final bool right = _unary();
      value = value && right;
    }
    return value;
  }

  bool _unary() {
    final String? token = _peek;
    if (token == null) throw const FormatException('unexpected end');
    _at++;
    switch (token) {
      case '!':
        return !_unary();
      case '(':
        final bool value = _conditional();
        _expect(')');
        return value;
      case 'vm':
        return true;
      case 'windows':
        return _platform == DistPlatform.windows;
      case 'mac-os':
        return _platform == DistPlatform.macos;
      case 'linux':
        return _platform == DistPlatform.linux;
      case 'posix':
        return _platform != DistPlatform.windows;
    }
    if (RegExp(r'^[A-Za-z]').hasMatch(token)) return false;
    throw FormatException('unexpected $token');
  }
}

/// A placement no worker of the config can run.
class DistNoWorker {
  const DistNoWorker(this.unit, {required this.leftToCi});

  /// The one rule of what becomes of [unit] when nothing runs it:
  /// [noConfiguredNode] says the config has no node with the unit's own
  /// platform / capabilities at all (sched_policy.dart
  /// schedNoConfiguredNode), and only then is a Linux suite left to CI. A
  /// node that exists but was unavailable to the run (left out by
  /// `--workers`, no snapshot for remote nodes, another Flutter, failed it)
  /// makes the suite not run.
  factory DistNoWorker.forUnit(
    DistUnit unit, {
    required bool noConfiguredNode,
  }) => DistNoWorker(
    unit,
    leftToCi:
        noConfiguredNode &&
        (unit.platforms?.contains(DistPlatform.linux) ?? false),
  );

  final DistUnit unit;

  /// It needs a Linux host and the config has none: CI runs every suite on
  /// Linux, so the run goes on without it (reported, not red). A placement
  /// that needs Windows / macOS, or a capability nobody declared, has no
  /// other place to run and counts as not run.
  final bool leftToCi;

  String get line =>
      '${unit.path} needs ${unit.label}: no worker can run it'
      '${leftToCi ? ' (left to CI, which runs on Linux)' : ''}';
}

/// The placements of [units] that none of the config's workers may run
/// ([anyEligible]), with what becomes of each; [configPlatforms] are the host
/// platforms the config has a worker for.
List<DistNoWorker> distNoWorker(
  Iterable<DistUnit> units, {
  required bool Function(DistUnit unit) anyEligible,
  required Set<DistPlatform> configPlatforms,
}) => <DistNoWorker>[
  for (final DistUnit u in units)
    if (!anyEligible(u))
      DistNoWorker.forUnit(
        u,
        noConfiguredNode:
            u.platforms != null &&
            u.platforms!.intersection(configPlatforms).isEmpty,
      ),
];

/// The checked-in manual pins, relative to `fushi/`: suites whose host
/// dependence sits in lib code (a `Platform.isMacOS` branch under test), which
/// [scanSuiteRequirement] cannot see in the test file.
const String kDistAffinityPath = 'tool/test_flow/dist_affinity.json';

/// Reads `{"pins": {path: {"platforms": [...], "reason": "..."}}}`; every pin
/// must name at least one platform and give a reason.
Map<String, Set<DistPlatform>> readDistAffinity(String text) {
  final Object? decoded = jsonDecode(text);
  final Object? pins = decoded is Map<String, Object?> ? decoded['pins'] : null;
  if (pins is! Map<String, Object?>) {
    throw const FormatException('expected {"pins": {path: {...}}}');
  }
  return <String, Set<DistPlatform>>{
    for (final MapEntry<String, Object?> e in pins.entries)
      e.key: _pinPlatforms(e.key, e.value),
  };
}

Set<DistPlatform> _pinPlatforms(String path, Object? pin) {
  if (pin is! Map<String, Object?> ||
      pin['platforms'] is! List<Object?> ||
      pin['reason'] is! String ||
      (pin['reason']! as String).trim().isEmpty) {
    throw FormatException('$path: needs "platforms" and a "reason"');
  }
  final Set<DistPlatform> platforms = <DistPlatform>{
    for (final Object? p in pin['platforms']! as List<Object?>)
      kDistPinnablePlatforms.firstWhere(
        (DistPlatform d) => d.name == p,
        orElse: () => throw FormatException('$path: unknown platform "$p"'),
      ),
  };
  if (platforms.isEmpty) throw FormatException('$path: empty "platforms"');
  return platforms;
}

/// [scanned] with a manual pin's platforms in place of the scanned ones.
SuiteRequirement applyDistPin(
  SuiteRequirement scanned,
  Set<DistPlatform>? pin,
) => pin == null
    ? scanned
    : SuiteRequirement(
        platforms: pin,
        linuxLoads: scanned.linuxLoads,
        capabilities: scanned.capabilities,
        memHeavy: scanned.memHeavy,
      );

/// [own] as a shard on GitHub runs the suite: once, on Linux, whatever other
/// platform its tests ask for, and without what only a machine's owner can
/// vouch for. The tests that need either skip there, and here too.
SuiteRequirement distAsHosted(SuiteRequirement own) => SuiteRequirement(
  platforms: const <DistPlatform>{DistPlatform.linux},
  capabilities: own.capabilities.difference(kDistConfiguredCapabilities),
  memHeavy: own.memHeavy,
);

/// Cost model of one suite inside a `flutter test` process, in "weight"
/// milliseconds: its CI-measured run time plus what every suite costs besides
/// (compile, loading, starting the tester), which the CI table leaves out. Only
/// the *shape* of the cost matters; each worker's measured speed factor (wall ms
/// per weight ms, [DistSpeed]) scales it to that machine.
///
/// The shape is right when a batch of a hundred small suites and one of three
/// large ones come out at the same factor. 216 batches of the cloud machines of
/// 2026-12-30 and 31 (tests of the app and its tools): by 1.5 s, once measured on
/// an M4 Mac, the factor went from 0.36 for few suites to 0.77 for many, so the
/// last batches, many small suites, took twice what they were cut for and the
/// whole round waited for one of them. By 4 s every size came out at 0.27 to
/// 0.38, with the smallest error (3 to 5 s fit about as well).
const int kDistSuiteOverheadMs = 4000;

/// One suite placed once: a suite pinned to two platforms is two units.
class DistUnit {
  const DistUnit({
    required this.path,
    required this.weightMs,
    this.platform,
    this.linuxToo = false,
    this.linuxLoads = true,
    this.capabilities = const <String>{},
    this.memHeavy = false,
    this.guessed = false,
  });

  /// Suite path relative to `fushi/` (`test/...`).
  final String path;
  final int weightMs;

  /// Null: any platform.
  final DistPlatform? platform;

  /// A Linux machine may take it in [platform]'s place
  /// ([SuiteRequirement.linuxForMac]).
  final bool linuxToo;

  /// [SuiteRequirement.linuxLoads].
  final bool linuxLoads;

  /// What is left of it for a Linux machine where no machine of [platform]
  /// exists: its tests that need none. Null when a Linux machine may take it
  /// anyway, or does not load the file.
  DistUnit? get onLinuxInstead =>
      !linuxLoads || (platforms?.contains(DistPlatform.linux) ?? true)
      ? null
      : DistUnit(
          path: path,
          weightMs: weightMs,
          platform: DistPlatform.linux,
          capabilities: capabilities.difference(kDistConfiguredCapabilities),
          memHeavy: memHeavy,
          guessed: guessed,
        );

  /// Where it may run; null: anywhere.
  Set<DistPlatform>? get platforms => platform == null
      ? null
      : <DistPlatform>{platform!, if (linuxToo) DistPlatform.linux};
  final Set<String> capabilities;

  /// [SuiteRequirement.memHeavy].
  final bool memHeavy;

  /// [weightMs] is an estimate, not the suite's own measured time.
  final bool guessed;

  bool get pinned => platform != null || capabilities.isNotEmpty;

  bool eligibleFor(DistPlatform workerPlatform, Set<String> workerCaps) =>
      (platforms?.contains(workerPlatform) ?? true) &&
      workerCaps.containsAll(capabilities);

  String get label => <String>[
    linuxToo ? 'posix' : platform?.name ?? 'any',
    ...(capabilities.toList()..sort()),
  ].join('+');
}

/// Every placement of every suite in [weights] (path → CI-measured ms, or
/// an estimate for those in [guessed]).
List<DistUnit> distUnits({
  required Map<String, int> weights,
  Set<String> guessed = const <String>{},
  required Map<String, SuiteRequirement> requirements,
}) => <DistUnit>[
  for (final String path in weights.keys)
    for (final DistPlatform? platform
        in (requirements[path]?.platforms.isEmpty ?? true)
            ? <DistPlatform?>[null]
            : (requirements[path]!.platforms.toList()
                ..sort((DistPlatform a, DistPlatform b) => a.index - b.index)))
      DistUnit(
        path: path,
        weightMs: weights[path]! + kDistSuiteOverheadMs,
        platform: platform,
        linuxToo:
            platform == DistPlatform.macos &&
            (requirements[path]?.linuxForMac ?? false),
        linuxLoads: requirements[path]?.linuxLoads ?? true,
        capabilities: requirements[path]?.capabilities ?? const <String>{},
        memHeavy: requirements[path]?.memHeavy ?? false,
        guessed: guessed.contains(path),
      ),
];

/// What one worker runs in one `flutter test` process.
class DistBatch {
  DistBatch({required this.id, required this.units});

  final int id;
  final List<DistUnit> units;

  /// Suite paths, sorted.
  late final List<String> files = <String>[
    for (final DistUnit u in units) u.path,
  ]..sort();

  late final int weightMs = units.fold<int>(
    0,
    (int s, DistUnit u) => s + u.weightMs,
  );

  /// e.g. `any:110 windows:4 any+chrome:1`.
  String get label {
    final Map<String, int> counts = <String, int>{};
    for (final DistUnit u in units) {
      counts[u.label] = (counts[u.label] ?? 0) + 1;
    }
    return <String>[
      for (final String k in counts.keys.toList()..sort()) '$k:${counts[k]}',
    ].join(' ');
  }
}

/// The work no batch has taken yet. Units are kept heaviest first, so big
/// suites go out early and the end of the run is made of small ones.
class DistSuiteQueue {
  DistSuiteQueue(Iterable<DistUnit> units)
    : _units = units.toList()..sort(_heaviestFirst);

  final List<DistUnit> _units;
  int _nextId = 1;

  static int _heaviestFirst(DistUnit a, DistUnit b) {
    final int byWeight = b.weightMs.compareTo(a.weightMs);
    return byWeight != 0 ? byWeight : a.path.compareTo(b.path);
  }

  List<DistUnit> get remaining => List<DistUnit>.unmodifiable(_units);

  bool get isEmpty => _units.isEmpty;

  int remainingMs(bool Function(DistUnit unit) eligible) => _units
      .where(eligible)
      .fold<int>(0, (int s, DistUnit u) => s + u.weightMs);

  /// Takes up to [budgetMs] of weight (always at least one unit) of what
  /// [eligible] allows: units only some workers can run first, so a pinned
  /// suite is not left behind work anyone could have taken; heaviest first
  /// within each. Null when nothing is eligible.
  DistBatch? take({
    required bool Function(DistUnit unit) eligible,
    required int budgetMs,
  }) {
    final List<DistUnit> mine = <DistUnit>[
      for (final DistUnit u in _units)
        if (eligible(u) && u.pinned) u,
      for (final DistUnit u in _units)
        if (eligible(u) && !u.pinned) u,
    ];
    if (mine.isEmpty) return null;
    final List<DistUnit> taken = <DistUnit>[];
    int used = 0;
    for (final DistUnit u in mine) {
      if (taken.isNotEmpty && used + u.weightMs > budgetMs) continue;
      taken.add(u);
      used += u.weightMs;
      if (used >= budgetMs) break;
    }
    for (final DistUnit u in taken) {
      _units.remove(u);
    }
    return DistBatch(id: _nextId++, units: taken);
  }

  /// Puts a batch that did not get a fair run back (another worker may take
  /// it, split differently).
  void giveBack(DistBatch batch) {
    _units
      ..addAll(batch.units)
      ..sort(_heaviestFirst);
  }

  /// Units already given back once after an infrastructure failure.
  final Set<DistUnit> _retried = Set<DistUnit>.identity();

  /// After an infrastructure failure (ssh drop, timeout): puts [batch] back
  /// and returns true when none of its units had that second chance yet;
  /// false when one had (a suite that hangs every time is then reported, not
  /// retried until every worker is dropped). Kept per unit, not per batch:
  /// a given-back batch is cut up again into new batches.
  bool retryAfterInfra(DistBatch batch) {
    if (batch.units.any(_retried.contains)) return false;
    _retried.addAll(batch.units);
    giveBack(batch);
    return true;
  }
}

/// A worker's measured speed: wall milliseconds per weight millisecond, an
/// exponential moving average over the batches it finished ([kDistSpeedAlpha]
/// on the newest). Before the first one it is [prior].
///
/// Not a cumulative mean: the queue hands out heavy suites first and small ones
/// last, and the per-suite overhead a machine really pays shows up mostly in the
/// small ones, so the ratio drifts during a run (M4 Mac: 0.26 → 0.67). The
/// cumulative mean lagged so far behind that a "4 minute" batch ran 768 s.
class DistSpeed {
  DistSpeed({this.prior = 1.0});

  final double prior;
  double? _factor;
  int _atMs = 0;

  bool get measured => _factor != null;

  double get factor => _factor ?? prior;

  /// [factor] as it still holds at [nowMs]: without a new batch it goes half
  /// of the way to [toward] in every [kDistSpeedHalfLife]. A machine that was
  /// slow once is given small batches, and those are too short to be
  /// measured by: it would be slow for ever.
  double factorAt(int nowMs, {double? toward}) {
    final double? f = _factor;
    final double to = toward ?? prior;
    if (f == null) return to;
    final int age = nowMs - _atMs;
    if (age <= 0) return f;
    return to +
        (f - to) * math.pow(0.5, age / kDistSpeedHalfLife.inMilliseconds);
  }

  /// Takes in a batch of [weightMs] that took [wallMs], over at [atMs]. Which batches say
  /// something about a machine at all: sched_work.dart schedSpeedSampleMs.
  void record({required int wallMs, required int weightMs, int atMs = 0}) {
    if (weightMs <= 0) return;
    final double ratio = wallMs / weightMs;
    final double? previous = _factor == null ? null : factorAt(atMs);
    _atMs = atMs;
    _factor = previous == null
        ? ratio
        : kDistSpeedAlpha * ratio + (1 - kDistSpeedAlpha) * previous;
  }
}

/// What `flutter test --coverage` costs a test process on top of its tests:
/// the collector asks the VM for a `forceCompile` source report of every
/// loaded library of the app (2185 for one small suite) and the flutter tool
/// merges it, at 100% of one core (2026-10-30: 9.5 min on the coordinator,
/// 7.3 min on the M4 Mac, past the 10 min a batch used to get). Paid by the
/// first suite of a process only: later ones reuse its coverable-line cache
/// ([kDistCoverageConcurrency]). Twice the slowest measurement.
const Duration kDistCoverageProcessCost = Duration(minutes: 20);

/// `flutter test --concurrency` of a coverage batch. The tool merges each
/// suite's report in its one main isolate, and a suite whose collection
/// starts before the first one's is done still finds the cache empty and
/// pays the whole cost again (measured on the Mac, 2026-10-30: two suites
/// one at a time 7.5 min, the second in 2 s; two at once over 10 min). One
/// at a time, only the first suite pays.
const int kDistCoverageConcurrency = 1;

/// How long a measured speed takes to lose half of its say ([DistSpeed]).
const Duration kDistSpeedHalfLife = Duration(minutes: 30);

/// Weight of the newest batch in [DistSpeed]'s moving average.
const double kDistSpeedAlpha = 0.6;

const Duration kDistMinBatchWall = Duration(seconds: 20);
const Duration kDistMaxBatchWall = Duration(minutes: 4);
const Duration kDistProbeWall = Duration(minutes: 1);

/// How much weight a worker takes next (guided self-scheduling): half of its
/// share of what it can still run, its share being its speed over the summed
/// speed of the live workers. Clamped so one batch lasts between
/// [minWall] (a process start costs seconds) and [maxWall] (bounded loss when
/// a machine drops out); a worker with no measurement yet takes a
/// [probeWall] batch first.
///
/// With [coverage] every test process pays [kDistCoverageProcessCost] up
/// front, so a worker takes its whole share at once, uncapped.
int distChunkBudgetMs({
  required int remainingEligibleMs,
  required DistSpeed speed,
  required double liveSpeedSum,
  bool coverage = false,
  Duration minWall = kDistMinBatchWall,
  Duration maxWall = kDistMaxBatchWall,
  Duration probeWall = kDistProbeWall,
}) {
  final double factor = speed.factor;
  final double share = liveSpeedSum <= 0 ? 1 : (1 / factor) / liveSpeedSum;
  if (coverage) {
    final double lo = minWall.inMilliseconds / factor;
    final double whole = remainingEligibleMs * share;
    return (whole < lo ? lo : whole).round();
  }
  final double wanted = remainingEligibleMs * share / 2;
  final Duration cap = speed.measured ? maxWall : probeWall;
  final double lo = minWall.inMilliseconds / factor;
  final double hi = cap.inMilliseconds / factor;
  return wanted.clamp(lo, hi < lo ? lo : hi).round();
}

/// Splits [files] into consecutive chunks of at most [maxChars] path
/// characters (plus one separator each); a single over-long path gets a chunk
/// of its own.
List<List<String>> splitByPathChars(List<String> files, int maxChars) {
  final List<List<String>> chunks = <List<String>>[];
  List<String> current = <String>[];
  int used = 0;
  for (final String f in files) {
    if (current.isNotEmpty && used + f.length + 1 > maxChars) {
      chunks.add(current);
      current = <String>[];
      used = 0;
    }
    current.add(f);
    used += f.length + 1;
  }
  if (current.isNotEmpty) chunks.add(current);
  return chunks;
}

/// Test file paths accepted on the wire to a worker. Anything else (spaces,
/// `..`, shell metacharacters, absolute paths) is rejected before it is put
/// on a remote command line or stdin.
final RegExp kDistTestPathPattern = RegExp(
  r'^test/[A-Za-z0-9_./-]+_test\.dart$',
);

bool isSafeDistTestPath(String path) =>
    (kDistTestPathPattern.hasMatch(path) ||
        kDistItestPathPattern.hasMatch(path)) &&
    !path.split('/').contains('..');

/// A path an analyze job may name, relative to the checkout root: a dist
/// package directory ([isDistPackageDir]) or a file / directory inside it,
/// every segment plain (letters, digits, `_.-`, not starting with `.` or
/// `-`: no `..`, no hidden directory, nothing a shell reads). The one form
/// on the wire; worker_analyze.sh checks the same pattern before it runs.
final RegExp kDistAnalyzeRepoPathPattern = RegExp(
  r'^(fushi|packages/[a-z0-9_]+)(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$',
);

bool isSafeDistAnalyzeRepoPath(String path) =>
    kDistAnalyzeRepoPathPattern.hasMatch(path);

/// The analyzers an analyze job may run: what was typed, `flutter analyze`
/// or `dart analyze`. Both run the same analysis server of the same SDK, so
/// the diagnostics are the same; they differ in their defaults (flutter:
/// infos and warnings fatal, exit 1; dart: warnings fatal, infos not,
/// exit 3 / 2 / 1 by severity) -- which is why a job runs the analyzer that
/// was typed, never one picked by the package: its exit code is then the
/// one this machine would have given.
const List<String> kDistAnalyzeTools = <String>['flutter', 'dart'];

/// The memory scope of an analyze in [dir] of [paths] (checkout-relative):
/// [dir] for the whole package, else [dir] and a hash of the sorted paths.
/// What an analyze takes is what the libraries its files reach take, so an
/// analyze of a few directories is measured apart from the whole package
/// (2026-12-02: 1.4 GB against 14 GB on self-linux) and each set of paths
/// apart from another (sched_model.dart schedMemKey; heavy_history.dart
/// HeavyHistoryEntry.scope). The tool does not count: flutter and dart
/// analyze run the same analysis server.
String distAnalyzeScope(String dir, List<String> paths) {
  if (paths.isEmpty) return dir;
  // FNV-1a, 32 bits: stable across runs and machines, short in a log line.
  int h = 0x811c9dc5;
  final List<String> sorted = List<String>.of(paths)..sort();
  for (final int b in utf8.encode(sorted.join('\n'))) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return '$dir:${h.toRadixString(16).padLeft(8, '0')}';
}

/// The scope that encloses [scope] ([distAnalyzeScope]): for the analyze of
/// some paths of a package, the whole package's; null for a whole package
/// (its parent is the kind itself). What a scope never measured books by
/// first (sched_model.dart schedMemKeyChain; heavy.dart): 2026-12-02 the
/// parts of a split analyze booked a fixed 8 GB and took 11-16 GB, while
/// the whole package's runs had been measured all along.
String? distAnalyzeScopeParent(String scope) {
  final RegExpMatch? m = RegExp(r'^(.+):[0-9a-f]{8}$').firstMatch(scope);
  return m?.group(1);
}

/// An analyze job: `[tool] analyze [options] [paths]` run from [dir], the
/// same command as typed there. One analyzer run however many packages the
/// paths touch (in the workspace each package is its own analysis context
/// either way), so the output and the exit code are the ones a run here
/// gives.
class DistAnalyze {
  const DistAnalyze({
    required this.tool,
    required this.dir,
    required this.options,
    required this.paths,
  });

  /// `flutter` or `dart` ([kDistAnalyzeTools]).
  final String tool;

  /// Where it runs, relative to the checkout root: `fushi` or
  /// `packages/<name>` ([isDistPackageDir]).
  final String dir;

  /// Of [kDistAnalyzeOptions], as typed.
  final List<String> options;

  /// Relative to the checkout root ([isSafeDistAnalyzeRepoPath]); empty:
  /// [dir] itself, as a bare `analyze` there.
  final List<String> paths;

  /// What its memory is measured and booked under, apart from other
  /// analyzes ([distAnalyzeScope]).
  String get memScope => distAnalyzeScope(dir, paths);

  /// [paths] as they are passed to the analyzer in [dir]
  /// ([distAnalyzeRelative]; worker_analyze.sh turns them the same way).
  List<String> get dirPaths => <String>[
    for (final String p in paths) distAnalyzeRelative(dir, p),
  ];

  /// The command as it runs in [dir] (without the `--no-pub` a remote
  /// `flutter analyze` gets).
  List<String> get command => <String>[
    tool,
    'analyze',
    ...options,
    ...dirPaths,
  ];
}

/// [path] (relative to the checkout root) relative to [dir]: `.` for [dir]
/// itself, the rest below it, else through `..`.
String distAnalyzeRelative(String dir, String path) {
  if (path == dir) return '.';
  if (path.startsWith('$dir/')) return path.substring(dir.length + 1);
  return '${'../' * dir.split('/').length}$path';
}

/// [parseDistAnalyze]'s answer.
sealed class DistAnalyzeParse {
  const DistAnalyzeParse();
}

/// No analyze job can carry the command: [reason] says why.
final class DistAnalyzeRejected extends DistAnalyzeParse {
  const DistAnalyzeRejected(this.reason);

  final String reason;
}

/// The job.
final class DistAnalyzeJob extends DistAnalyzeParse {
  const DistAnalyzeJob(this.analyze);

  final DistAnalyze analyze;
}

/// `[tool] analyze [args]` typed in [dir] (relative to the checkout root) as
/// an analyze job: the one place that decides what an analyze job takes,
/// for heavy.dart (heavy_offload.dart) and dist_test.dart --analyze.
/// [exists] says whether a path, relative to [dir] as typed, exists here.
/// Options: [kDistAnalyzeOptions]; `--no-pub` is dropped for flutter (a
/// remote `flutter analyze` always runs with it) and refused for dart
/// (`dart analyze` has no such option). Paths: relative (`\` or `/`), they
/// may climb out of [dir] (`../packages/<name>/lib`) as long as they land
/// in a dist package of the checkout.
DistAnalyzeParse parseDistAnalyze({
  required String tool,
  required String dir,
  required List<String> args,
  required bool Function(String path) exists,
}) {
  if (!kDistAnalyzeTools.contains(tool)) {
    return DistAnalyzeRejected('$tool analyze is not an analyzer a job runs');
  }
  if (!isDistPackageDir(dir)) {
    return DistAnalyzeRejected(
      'it runs in ${dir.isEmpty ? 'the checkout root' : dir}, not in fushi/ '
      'or packages/<name>/',
    );
  }
  final List<String> options = <String>[];
  final List<String> paths = <String>[];
  for (final String a in args) {
    if (a == '--no-pub') {
      if (tool == 'dart') {
        return const DistAnalyzeRejected('dart analyze has no --no-pub');
      }
      continue;
    }
    if (kDistAnalyzeOptions.contains(a)) {
      options.add(a);
      continue;
    }
    if (a.startsWith('-')) {
      return DistAnalyzeRejected(
        'option $a is not one the workers pass on '
        '(${kDistAnalyzeOptions.join(' ')})',
      );
    }
    final String? path = _distAnalyzeRepoPath(dir, a);
    if (path == null) {
      return DistAnalyzeRejected(
        'path $a is not a plain relative path inside fushi/ or '
        'packages/<name>/ (no absolute path, hidden directory, space or '
        'shell character)',
      );
    }
    if (!exists(distAnalyzeRelative(dir, path))) {
      return DistAnalyzeRejected('path $a does not exist');
    }
    paths.add(path);
  }
  return DistAnalyzeJob(
    DistAnalyze(tool: tool, dir: dir, options: options, paths: paths),
  );
}

/// [raw] (relative to [dir]) relative to the checkout root, or null when
/// it is absolute, leaves the checkout, or is no [isSafeDistAnalyzeRepoPath].
String? _distAnalyzeRepoPath(String dir, String raw) {
  final String p = raw.replaceAll(r'\', '/');
  if (p.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(p)) return null;
  if (!RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(p)) return null;
  final List<String> out = dir.split('/');
  for (final String seg in p.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isEmpty) return null;
      out.removeLast();
      continue;
    }
    out.add(seg);
  }
  final String path = out.join('/');
  return isSafeDistAnalyzeRepoPath(path) ? path : null;
}

/// The analyze options an analyze job passes on (the shim and
/// worker_analyze.sh accept these and nothing else); `flutter analyze` and
/// `dart analyze` both take them.
const List<String> kDistAnalyzeOptions = <String>[
  '--fatal-infos',
  '--no-fatal-infos',
  '--fatal-warnings',
  '--no-fatal-warnings',
];

/// A remote `flutter analyze` taking longer is killed (a full one takes a
/// few minutes).
const Duration kDistAnalyzeTimeout = Duration(minutes: 30);

/// The directory (relative to the repo root) whose test/ a run covers: the
/// app, or a workspace package (`dist_test.dart --package=packages/<name>`).
const String kDistAppPackage = 'fushi';

final RegExp _distPackageDir = RegExp(r'^packages/[a-z0-9_]+$');

bool isDistPackageDir(String dir) =>
    dir == kDistAppPackage || _distPackageDir.hasMatch(dir);

/// The flutter test option that tells worker_run.sh which package a batch
/// belongs to (`--fushi-package=<name under packages/>`). A plain
/// `--name=value`, so every shim passes it on unchanged; worker_run.sh takes
/// it off again before the test runner starts.
const String kDistPackageOption = '--fushi-package';

/// The runner of the package with this pubspec, by the one rule every entry
/// shares (test_entry.dart): `flutter` when it depends on the Flutter SDK,
/// `dart` for a pure Dart package. worker_run.sh decides the same way.
String distTestRunnerOf(String pubspec) => testRunnerOfPubspec(pubspec).name;

/// What a machine needs to compile-check a [DistBuild]; worker_shim.sh's
/// `hello` lists the ones it has (`build=android,windows`).
enum DistToolchain { android, windows, macos }

/// A compile check `dist_test.dart --build` hands to another machine
/// (tool/heavy.dart --check-only): the build runs there and only its log and
/// exit code come back, never what it built. worker_build.sh accepts exactly
/// what [distBuildOf] produces.
class DistBuild {
  const DistBuild({
    required this.tool,
    required this.args,
    required this.toolchain,
  });

  /// `flutter` (`flutter build <target>`, run in fushi/) or `gradle`
  /// (`gradlew <tasks>`, run in fushi/android/).
  final String tool;

  /// flutter: the target, then its options; gradle: the tasks, then
  /// `-Ptarget-platform=`.
  final List<String> args;
  final DistToolchain toolchain;

  /// The words after `build <slot>` in the shim request (and after
  /// worker_build.sh).
  List<String> get request => <String>[tool, ...args];

  String get label => request.join(' ');

  /// Android builds run on any host; desktop builds only on their own.
  bool runsOn(DistPlatform platform) => switch (toolchain) {
    DistToolchain.android => true,
    DistToolchain.windows => platform == DistPlatform.windows,
    DistToolchain.macos => platform == DistPlatform.macos,
  };
}

final RegExp _androidTargetPlatforms = RegExp(
  r'^android-(arm|arm64|x64)(,android-(arm|arm64|x64))*$',
);
final RegExp _gradleTask = RegExp(
  r'^(:app:)?(assemble|bundle)(Debug|Profile|Release)$',
);

/// [command] (the executable first, any path or `.bat`) as a compile check
/// another machine may run, or null when it has to stay here: an unknown
/// target or option, iOS (needs this machine's signing), a macOS build that
/// is not `--debug` (only that one signs to run locally anywhere), and
/// anything carrying values out (`--dart-define`, `-t`, `--obfuscate`, ...).
DistBuild? distBuildOf(List<String> command) {
  if (command.length < 2) return null;
  final String exe = command.first
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase();
  if (exe == 'flutter' || exe == 'flutter.bat') {
    if (command.length < 3 || command[1] != 'build') return null;
    return _flutterBuild(command[2], command.sublist(3));
  }
  if (exe == 'gradlew' || exe == 'gradlew.bat') {
    return _gradleBuild(command.sublist(1));
  }
  return null;
}

DistBuild? _flutterBuild(String target, List<String> rest) {
  final DistToolchain toolchain;
  switch (target) {
    case 'apk':
    case 'appbundle':
      toolchain = DistToolchain.android;
    case 'windows':
      toolchain = DistToolchain.windows;
    case 'macos':
      toolchain = DistToolchain.macos;
    default:
      return null;
  }
  String? mode;
  final List<String> flags = <String>[];
  String? platforms;
  for (int i = 0; i < rest.length; i++) {
    final String a = rest[i];
    if (a == '--no-pub') continue;
    if (a == '--debug' || a == '--profile' || a == '--release') {
      mode = a;
    } else if (a == '--tree-shake-icons' || a == '--no-tree-shake-icons') {
      flags.add(a);
    } else if (a == '--split-per-abi' && target == 'apk') {
      flags.add(a);
    } else if ((a == '--target-platform' ||
            a.startsWith('--target-platform=')) &&
        toolchain == DistToolchain.android) {
      platforms = a.contains('=')
          ? a.substring(a.indexOf('=') + 1)
          : (i + 1 < rest.length ? rest[++i] : null);
      if (platforms == null || !_androidTargetPlatforms.hasMatch(platforms)) {
        return null;
      }
    } else {
      return null;
    }
  }
  if (toolchain == DistToolchain.macos && mode != '--debug') return null;
  return DistBuild(
    tool: 'flutter',
    args: <String>[
      target,
      ?mode,
      ...flags,
      if (platforms != null) '--target-platform=$platforms',
    ],
    toolchain: toolchain,
  );
}

DistBuild? _gradleBuild(List<String> rest) {
  final List<String> tasks = <String>[];
  String? platforms;
  for (final String a in rest) {
    if (_gradleTask.hasMatch(a)) {
      tasks.add(a);
    } else if (a.startsWith('-Ptarget-platform=')) {
      platforms = a.substring('-Ptarget-platform='.length);
      if (!_androidTargetPlatforms.hasMatch(platforms)) return null;
    } else {
      return null;
    }
  }
  if (tasks.isEmpty) return null;
  return DistBuild(
    tool: 'gradle',
    args: <String>[
      ...tasks,
      if (platforms != null) '-Ptarget-platform=$platforms',
    ],
    toolchain: DistToolchain.android,
  );
}

/// A remote compile check taking longer is killed (a cold Android release
/// build with its Rust libraries takes well over half an hour).
const Duration kDistBuildTimeout = Duration(minutes: 90);

/// worker_build.sh: the machine lacks part of the toolchain (SDK, NDK, JDK,
/// cargo-ndk, Visual Studio, Xcode); nothing was built. Not a red build: the
/// coordinator tries the next machine.
const int kDistToolchainMissing = 78;

/// Integration test files (`dist_test.dart --itest`): the real app, built and
/// launched on a desktop.
final RegExp kDistItestPathPattern = RegExp(
  r'^integration_test/[A-Za-z0-9_./-]+_test\.dart$',
);

bool isDistItestPath(String path) => path.startsWith('integration_test/');

/// The capability every integration test unit carries: a worker runs them
/// only when its config lists it (its owner agreed to the app being built
/// and launched there, off-screen, under an isolated data root).
const String kDistItestCapability = 'itest';

/// Which integration tests are distributed, and on which desktop platforms
/// (relative to `fushi/`). A list and not a scan: most of integration_test/
/// are probes that need real discs, games, devices or `--dart-define`d
/// files, and nothing in a file says which.
const String kDistItestManifestPath = 'tool/test_flow/dist_itests.json';

/// Model cost of one integration test file: one launch of the app built
/// once per run (start-up plus the test, 10-40 s measured), not a build.
const int kDistItestWeightMs = 40000;

/// Platforms an integration test (dist_itests.json) may name: every desktop
/// the app is built for. Each is a unit of its own, so one without a worker
/// is reported not run beside the others' results.
const Set<DistPlatform> kDistItestPlatforms = <DistPlatform>{
  DistPlatform.windows,
  DistPlatform.macos,
  DistPlatform.linux,
};

/// The generated entry every distributed integration test is built into
/// (tool/dist_test/itest_entry.sh; git-ignored).
const String kDistItestEntryPath = 'integration_test/.dist/entry.dart';

/// Reads `{"itests": {path: {"platforms": [...]}}}`; every entry names at
/// least one platform and an `integration_test/..._test.dart` path.
Map<String, Set<DistPlatform>> readDistItests(String text) {
  final Object? decoded = jsonDecode(text);
  final Object? itests = decoded is Map<String, Object?>
      ? decoded['itests']
      : null;
  if (itests is! Map<String, Object?>) {
    throw const FormatException('expected {"itests": {path: {...}}}');
  }
  final Map<String, Set<DistPlatform>> out = <String, Set<DistPlatform>>{};
  for (final MapEntry<String, Object?> e in itests.entries) {
    if (!isSafeDistTestPath(e.key) || !isDistItestPath(e.key)) {
      throw FormatException('${e.key}: not an integration_test/*_test.dart');
    }
    final Object? entry = e.value;
    if (entry is! Map<String, Object?> ||
        entry['platforms'] is! List<Object?>) {
      throw FormatException('${e.key}: needs "platforms"');
    }
    final Set<DistPlatform> platforms = <DistPlatform>{
      for (final Object? p in entry['platforms']! as List<Object?>)
        kDistItestPlatforms.firstWhere(
          (DistPlatform d) => d.name == p,
          orElse: () =>
              throw FormatException('${e.key}: unknown platform "$p"'),
        ),
    };
    if (platforms.isEmpty) throw FormatException('${e.key}: empty "platforms"');
    out[e.key] = platforms;
  }
  return out;
}

/// One unit per (integration test, platform): each one is about the app on
/// that platform, so it runs on every platform the manifest lists.
/// [weights] holds measured ms where known.
List<DistUnit> distItestUnits(
  Map<String, Set<DistPlatform>> manifest, {
  Map<String, int> weights = const <String, int>{},
}) => <DistUnit>[
  for (final String path in manifest.keys)
    for (final DistPlatform platform
        in manifest[path]!.toList()
          ..sort((DistPlatform a, DistPlatform b) => a.index - b.index))
      DistUnit(
        path: path,
        weightMs: weights[path] ?? kDistItestWeightMs,
        platform: platform,
        capabilities: const <String>{kDistItestCapability},
      ),
];

/// The worker to re-run a red [unit] on for classification: one that may run
/// it and sits on a different machine than [redMachine] (another slot of the
/// same machine shares its disk, memory and load, so it would not tell a
/// machine-local false red from a real one). Faster machines first ([order]
/// is the caller's preference). Null when there is no such worker.
T? pickRerunTarget<T>(
  DistUnit unit, {
  required String redMachine,
  required List<T> order,
  required String Function(T worker) machineOf,
  required bool Function(T worker, DistUnit unit) eligible,
}) {
  for (final T w in order) {
    if (machineOf(w) != redMachine && eligible(w, unit)) return w;
  }
  return null;
}
