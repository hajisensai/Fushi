// Which host executables a node has (node, ffmpeg, python, a headless
// Chrome ...) and what the system lets its session do (follow its own
// directory links, DPAPI, WMI): measured by the node's probe, never typed
// into the workers config. The registry is tool/test_flow/dist_plan.dart
// kDistHostExecutables (the same one the test scan derives a suite's
// requirement from); this machine is probed here when the daemon starts, a
// remote node by worker_slot.sh `exes` with the arguments of
// [schedExeProbeSpecs] (sched_remote_ssh.dart probe).
//
// A node's capabilities = what its probe found + the configured
// capabilities of its workers.local.json entry (dist_plan.dart
// kDistConfiguredCapabilities: golden, realdata, itest). A host executable
// listed in the config is ignored (older configs list ffmpeg / chrome by
// hand): installed is what counts, and a hand-typed `chrome` once sent
// headless Chrome suites to a Mac where it cannot start.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test_flow/dist_plan.dart';
import '../test_flow/suite_load_stall.dart' show killProcessTree;

/// The arguments of worker_slot.sh `exes`: `<capability>=<program>,...`
/// for a PATH lookup, else `<capability>=<probe>` ([DistExeProbe.wire]).
/// Only a cloud worker probes guest toolchains. These probes must never
/// delay a local daemon's startup or a regular SSH worker's hello.
List<String> schedExeProbeSpecs({bool cloud = false}) => <String>[
  for (final DistHostExecutable e in kDistHostExecutables)
    switch (e.probe) {
      DistExeProbe.onPath =>
        '${e.capability}=${(e.programs.toList()..sort()).join(',')}',
      _ => '${e.capability}=${e.probe.wire}',
    },
  if (cloud)
    for (final String tag in kDistGuestToolTags) '$tag=.$tag',
];

/// The PowerShell commands that ask Windows what this session may do: exit 0
/// is yes. worker_slot.sh runs the same ones.
const Map<DistExeProbe, String> kSchedWindowsProbes = <DistExeProbe, String>{
  DistExeProbe.dpapi:
      'Add-Type -AssemblyName System.Security -ErrorAction Stop; '
      '[void][Security.Cryptography.ProtectedData]::Protect([byte[]](1), '
      r'$null, [Security.Cryptography.DataProtectionScope]::CurrentUser)',
  DistExeProbe.wmi:
      'if (-not (Get-CimInstance Win32_Process -ErrorAction Stop)) { exit 1 }',
};

/// The value of an `exes=` probe line, or null when the node did not send
/// one (it could not say: none of them counts). A [shim] knows no verb for
/// what [kDistCargo] is asked for (sched_work.dart SchedNativeWork).
Set<String>? schedExesOf(String? line, {bool shim = false}) {
  if (line == null) return null;
  final Set<String> known = <String>{
    for (final DistHostExecutable e in kDistHostExecutables) e.capability,
    if (!shim) ...kDistGuestToolTags,
  };
  return <String>{
    for (final String c in line.split(','))
      if (known.contains(c.trim()) && !(shim && c.trim() == kDistCargo))
        c.trim(),
  };
}

/// [configured] without the host executables (see the file comment).
Set<String> schedConfiguredCaps(Iterable<String> configured) => <String>{
  for (final String c in configured)
    if (!kDistGuestToolTags.contains(c) &&
        !kDistHostExecutables.any((DistHostExecutable e) => e.capability == c))
      c,
};

/// Finds this machine's host executables: a program of an onPath entry on
/// [path] (PATH; on Windows also with each PATHEXT extension), a Chrome of
/// [kDistChromeCandidates] (or CHROME_PATH) that renders about:blank
/// headless within [chromeTimeout], and on Windows what this session may do
/// (elsewhere it is not asked: [DistHostExecutable.onlyOn]).
Future<Set<String>> schedProbeLocalExecutables({
  Map<String, String>? environment,
  Duration chromeTimeout = const Duration(seconds: 20),
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final Set<String> found = <String>{};
  for (final DistHostExecutable e in kDistHostExecutables) {
    final bool has = switch (e.probe) {
      DistExeProbe.onPath => e.programs.any(
        (String p) => _runnable(p, schedOnPath(p, env)),
      ),
      DistExeProbe.headlessChrome => await _headlessChrome(env, chromeTimeout),
      DistExeProbe.dirLink => Platform.isWindows && _followsDirLink(),
      DistExeProbe.dpapi || DistExeProbe.wmi =>
        Platform.isWindows && await _windowsSays(kSchedWindowsProbes[e.probe]!),
    };
    if (has) found.add(e.capability);
  }
  return found;
}

/// [path] is there and starts. Windows puts stand-ins that only open the
/// Store under WindowsApps, beside programs that do come from there; every
/// Mac has a /usr/bin/javac that only says there is no Java (BUG-6871).
bool _runnable(String program, String? path) {
  if (path == null) return false;
  final bool javac = program == 'javac';
  if (!javac && !_isStoreAlias(path)) return true;
  try {
    return Process.runSync(path, <String>[
          javac ? '-version' : '--version',
        ]).exitCode ==
        0;
  } on ProcessException {
    return false;
  }
}

bool _isStoreAlias(String path) =>
    Platform.isWindows && path.toLowerCase().contains(r'\windowsapps\');

/// A junction this process makes can be read through by it.
bool _followsDirLink() {
  final Directory dir = Directory.systemTemp.createTempSync('fushi-link-');
  final Link via = Link('${dir.path}/via');
  try {
    final Directory to = Directory('${dir.path}/to')..createSync();
    File('${to.path}/f').writeAsStringSync('');
    via.createSync(to.path);
    return File('${via.path}/f').existsSync();
  } on FileSystemException {
    return false;
  } finally {
    // The link first, so the delete cannot go through it.
    for (final FileSystemEntity e in <FileSystemEntity>[via, dir]) {
      try {
        e.deleteSync(recursive: e is Directory);
      } on FileSystemException {
        // The temp dir is the OS's.
      }
    }
  }
}

Future<bool> _windowsSays(String command) async {
  try {
    final Process p = await Process.start('powershell.exe', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      command,
    ]);
    unawaited(p.stdout.drain<void>());
    unawaited(p.stderr.drain<void>());
    unawaited(p.stdin.close());
    return await p.exitCode.timeout(
          const Duration(seconds: 20),
          onTimeout: () {
            p.kill();
            return -1;
          },
        ) ==
        0;
  } on ProcessException {
    return false;
  }
}

/// What the events of one test batch (`--reporter json` lines) say of the
/// node it ran on: every error of it is the system refusing what a test
/// needed ([DistHostExecutable.faults], a program the shell did not find),
/// none is a test's own. Such a batch is moved to another node once, and
/// judged by what it does there -- a red that is the code's comes back.
class SchedNodeFaultScan {
  SchedNodeFaultScan(this.platform);

  final DistPlatform platform;
  final Set<String> _lacks = <String>{};
  String? _said;
  bool _own = false;

  static final Map<String, List<RegExp>> _faults = <String, List<RegExp>>{
    for (final DistHostExecutable e in kDistHostExecutables)
      e.capability: <RegExp>[
        for (final String f in e.faults) RegExp(f),
        if (e.probe == DistExeProbe.onPath)
          for (final String p in e.programs)
            // bash, then dash / zsh.
            RegExp('\\b${RegExp.escape(p)}: (command )?not found'),
      ],
  };

  void add(String line) {
    if (_own || !line.contains('"error"')) return;
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (event is! Map || event['type'] != 'error') return;
    final String text = '${event['error']}';
    final Set<String> of = <String>{
      for (final DistHostExecutable e in kDistHostExecutables)
        if (!e.impliedOn(platform) &&
            _faults[e.capability]!.any((RegExp f) => f.hasMatch(text)))
          e.capability,
    };
    if (of.isEmpty) {
      _own = true;
      return;
    }
    _lacks.addAll(of);
    _said ??= text
        .split('\n')
        .firstWhere(
          (String l) => _faults.values.any(
            (List<RegExp> fs) => fs.any((RegExp f) => f.hasMatch(l)),
          ),
          orElse: () => text,
        );
  }

  /// The capabilities the node lacks by it; empty when the batch is no
  /// evidence against the node.
  Set<String> get lacks => _own ? const <String>{} : _lacks;

  /// The first error's line that says so.
  String get said => _said ?? '';
}

/// Where [program] is on PATH of [env], or null.
String? schedOnPath(String program, Map<String, String> env) {
  String? value(String key) {
    for (final MapEntry<String, String> e in env.entries) {
      if (e.key.toUpperCase() == key) return e.value;
    }
    return null;
  }

  final bool windows = Platform.isWindows;
  final List<String> exts = windows && !program.contains('.')
      ? <String>[
          for (final String x in (value('PATHEXT') ?? '.EXE;.CMD;.BAT').split(
            ';',
          ))
            if (x.isNotEmpty) x.toLowerCase(),
        ]
      : const <String>[''];
  for (final String dir in (value('PATH') ?? '').split(windows ? ';' : ':')) {
    if (dir.isEmpty) continue;
    for (final String x in exts) {
      final File f = File('$dir${Platform.pathSeparator}$program$x');
      // An alias under WindowsApps does not "exist": no such file behind it.
      if (f.existsSync() ||
          (_isStoreAlias(f.path) &&
              FileSystemEntity.typeSync(f.path, followLinks: false) !=
                  FileSystemEntityType.notFound)) {
        return f.path;
      }
    }
  }
  return null;
}

Future<bool> _headlessChrome(Map<String, String> env, Duration limit) async {
  final String? fromEnv = env['CHROME_PATH'];
  for (final String c in <String>[
    if (fromEnv != null && fromEnv.isNotEmpty) fromEnv,
    ...kDistChromeCandidates,
  ]) {
    if (!File(c).existsSync()) continue;
    final Directory profile = Directory.systemTemp.createTempSync(
      'fushi-chrome-probe-',
    );
    try {
      final Process p = await Process.start(c, <String>[
        '--headless=new',
        // worker_cache.sh chrome_clones: 被杀的 Chrome 会在 macOS 上留下自身副本。
        '--disable-features=MacAppCodeSignClone',
        // 提权（管理员）shell 下 Windows Chrome 会降权自重启、原进程立即 exit 0
        // 且不出 DOM，探测会把可用的 Chrome 误判成不可用（BUG-5891）。
        '--do-not-de-elevate',
        '--disable-gpu',
        '--no-sandbox',
        '--user-data-dir=${profile.path}',
        '--dump-dom',
        'about:blank',
      ]);
      final Future<String> out = p.stdout.transform(utf8.decoder).join();
      unawaited(p.stderr.drain<void>());
      final int code = await p.exitCode.timeout(
        limit,
        onTimeout: () {
          // Chrome starts renderer / GPU children: the whole tree goes.
          killProcessTree(p.pid);
          return -1;
        },
      );
      if (code == 0 && (await out).contains('<html')) return true;
    } on ProcessException {
      // Not startable: try the next candidate.
    } finally {
      try {
        profile.deleteSync(recursive: true);
      } on FileSystemException {
        // Chrome may still hold a file a moment; the temp dir is the OS's.
      }
    }
  }
  return false;
}
