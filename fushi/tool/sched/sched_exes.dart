// Which host executables a node has (node, ffmpeg, python, a headless
// Chrome ...): measured by the node's probe, never typed into the workers
// config. The registry is tool/test_flow/dist_plan.dart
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
/// for a PATH lookup, `<capability>=:chrome` for a headless Chrome.
List<String> schedExeProbeSpecs() => <String>[
  for (final DistHostExecutable e in kDistHostExecutables)
    switch (e.probe) {
      DistExeProbe.onPath =>
        '${e.capability}=${(e.programs.toList()..sort()).join(',')}',
      DistExeProbe.headlessChrome => '${e.capability}=:chrome',
    },
];

/// The value of an `exes=` probe line, or null when the node did not send
/// one (it could not say: none of them counts). A [shim] knows no verb for
/// what [kDistCargo] is asked for (sched_work.dart SchedNativeWork).
Set<String>? schedExesOf(String? line, {bool shim = false}) {
  if (line == null) return null;
  final Set<String> known = <String>{
    for (final DistHostExecutable e in kDistHostExecutables) e.capability,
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
    if (!kDistHostExecutables.any((DistHostExecutable e) => e.capability == c))
      c,
};

/// Finds this machine's host executables: a program of an onPath entry on
/// [path] (PATH; on Windows also with each PATHEXT extension), a Chrome of
/// [kDistChromeCandidates] (or CHROME_PATH) that renders about:blank
/// headless within [chromeTimeout].
Future<Set<String>> schedProbeLocalExecutables({
  Map<String, String>? environment,
  Duration chromeTimeout = const Duration(seconds: 20),
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final Set<String> found = <String>{};
  for (final DistHostExecutable e in kDistHostExecutables) {
    final bool has = switch (e.probe) {
      DistExeProbe.onPath => e.programs.any(
        (String p) => schedOnPath(p, env) != null,
      ),
      DistExeProbe.headlessChrome => await _headlessChrome(env, chromeTimeout),
    };
    if (has) found.add(e.capability);
  }
  return found;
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
      if (f.existsSync()) return f.path;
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
