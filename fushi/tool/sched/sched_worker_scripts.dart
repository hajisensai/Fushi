// The dist workers' installed files (tool/dist_test/worker_files.txt: the
// shim, slot.sh, the job scripts a step runs, the list) as the scheduler
// sees them (docs/specs/2026-10-24-distributed-unit-tests.md §7.2 自动更新).
//
// One source for every worker: the official repository's develop. A shim
// worker installs them from there itself (`update`, or its owner's
// worker_setup); a trusted worker gets the copy the daemon read from there
// ([schedFetchOfficialScripts], kept under the daemon's state directory
// across restarts) installed under ~/.fushi-dist/scripts/<version>. No
// worker ever runs the scripts of the snapshot a run pushed (2026-12-02: an
// old snapshot had no memory sampler, a branch could change the scheduler's
// protocol for whoever ran it).
//
// A shim worker reports in hello which version of them it has
// (`scripts_version`, worker_shim.sh scripts_version_of), where it got them
// (`scripts_from`), whether its owner allows `update` (`auto_update`) and why
// its last update failed (`update_error`). The daemon learns which version
// the official repository's develop branch has -- the one source a worker
// updates from -- by the same partial fetch the shim does, at most once an
// hour, and asks a worker that is behind and allows it for `update` (at most
// every kSchedScriptsUpdateEvery). The request names nothing: where the
// worker fetches from is fixed in its shim.
//
// The version is the git object id of the "<installed name> <git blob id>"
// lines, one per worker_files.txt entry in its order; worker_shim.sh computes
// it with `git hash-object`, [workerScriptsVersion] with the same rules.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;

/// Where a worker's `update` fetches from (worker_shim.sh UPDATE_URL /
/// UPDATE_BRANCH / UPDATE_DIR); the daemon reads develop's version there.
const String kWorkerScriptsUrl = 'https://github.com/hajisensai/Fushi';
const String kWorkerScriptsBranch = 'develop';
const String kWorkerScriptsDir = 'fushi/tool/dist_test';
const String kWorkerFilesManifest = 'worker_files.txt';

/// Reads develop's worker files ([schedFetchOfficialScripts] for a real
/// daemon); throws when it cannot.
typedef SchedOfficialScriptsFn = Future<SchedWorkerFiles> Function();

/// What of its environment git gets when the worker files are read from
/// develop, here and in worker_shim.sh safe_git (GIT_ENV_KEEP / GIT_ENV_PROXY;
/// sched_worker_scripts_test.dart holds the two together), each in any case
/// (the shim also takes the proxy variables from the owner's prepare.env).
/// Nothing else: no GIT_* variable, no home.
const List<String> kWorkerGitEnvKeep = <String>[
  'PATH',
  'SYSTEMROOT',
  'WINDIR',
  'TEMP',
  'TMP',
];
const List<String> kWorkerGitEnvProxy = <String>[
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'ALL_PROXY',
  'NO_PROXY',
];

/// Of [from], what git may see ([kWorkerGitEnvKeep], [kWorkerGitEnvProxy]
/// in any case).
Map<String, String> workerGitEnvironment(Map<String, String> from) =>
    <String, String>{
      for (final MapEntry<String, String> e in from.entries)
        if (kWorkerGitEnvKeep.contains(e.key.toUpperCase()) ||
            kWorkerGitEnvProxy.contains(e.key.toUpperCase()))
          e.key: e.value,
    };

/// A set of worker files: their [version] ([workerScriptsVersion]) and the
/// bytes of each by its installed name (worker_files.txt), the list itself
/// as `files.txt`.
class SchedWorkerFiles {
  const SchedWorkerFiles({
    required this.version,
    this.files = const <String, List<int>>{},
  });

  final String version;
  final Map<String, List<int>> files;

  static const String _current = 'current';

  /// Keeps them under [dir] (`<version>/<name>`, then `current` naming the
  /// version), so a daemon started without the network still has the last
  /// set it read.
  void save(Directory dir) {
    final Directory to = Directory('${dir.path}/$version');
    if (!File('${to.path}/.complete').existsSync()) {
      to.createSync(recursive: true);
      for (final MapEntry<String, List<int>> f in files.entries) {
        File('${to.path}/${f.key}').writeAsBytesSync(f.value, flush: true);
      }
      File('${to.path}/.complete').writeAsStringSync('');
    }
    final File tmp = File('${dir.path}/$_current.$pid.tmp')
      ..writeAsStringSync(version, flush: true);
    tmp.renameSync('${dir.path}/$_current');
  }

  /// The set [save] kept last under [dir], null when there is none (or it
  /// does not add up to its version).
  static SchedWorkerFiles? load(Directory dir) {
    try {
      final String version = File(
        '${dir.path}/$_current',
      ).readAsStringSync().trim();
      final Directory from = Directory('${dir.path}/$version');
      if (!File('${from.path}/.complete').existsSync()) return null;
      final Map<String, List<int>> files = <String, List<int>>{
        for (final FileSystemEntity e in from.listSync())
          if (e is File && !e.path.endsWith('.complete'))
            e.uri.pathSegments.last: e.readAsBytesSync(),
      };
      final List<int>? list = files['files.txt'];
      if (list == null) return null;
      final Map<String, String> sourceOf = <String, String>{
        for (final ({String source, String installed}) e in parseWorkerFiles(
          utf8.decode(list),
        ))
          e.source: e.installed,
      };
      final String got = workerScriptsVersion(
        utf8.decode(list),
        (String source) => files[sourceOf[source]]!,
      );
      return got == version
          ? SchedWorkerFiles(version: version, files: files)
          : null;
    } on Object {
      return null;
    }
  }
}

/// How often the daemon reads develop's version.
const Duration kSchedScriptsCheckEvery = Duration(hours: 1);

/// How often it tries again while it has no worker files at all (a trusted
/// worker runs nothing without them).
const Duration kSchedScriptsRetryEvery = Duration(minutes: 5);

/// How often the daemon asks one worker to update (the worker itself goes
/// to the repository at most every 10 minutes, worker_shim.sh
/// UPDATE_EVERY_S).
const Duration kSchedScriptsUpdateEvery = Duration(minutes: 30);

/// The git blob id of [bytes] (`git hash-object --no-filters`).
String gitBlobId(List<int> bytes) => sha1.convert(<int>[
  ...utf8.encode('blob ${bytes.length}\x00'),
  ...bytes,
]).toString();

/// The `(source, installed)` entries of worker_files.txt [text], by the
/// rule worker_shim.sh manifest_entries applies (a test holds the two
/// together): lines end at LF and a trailing CR goes; words are separated by
/// spaces / tabs; a line with no word, or whose first word starts with `#`,
/// is skipped; any other line is exactly two words, a source (a
/// worker_*.sh|txt file of fushi/tool/dist_test) and an installed name
/// (`shim` or a plain <name>.sh|txt). Throws [FormatException] on anything
/// else.
List<({String source, String installed})> parseWorkerFiles(String text) {
  final RegExp source = RegExp(r'^worker_[a-z_]+\.(sh|txt)$');
  final RegExp installed = RegExp(r'^(shim|[a-z][a-z_]*\.(sh|txt))$');
  final List<({String source, String installed})> out =
      <({String source, String installed})>[];
  final List<String> lines = text.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  for (final String raw in lines) {
    final String line = raw.endsWith('\r')
        ? raw.substring(0, raw.length - 1)
        : raw;
    final List<String> words = line
        .split(RegExp(r'[ \t]+'))
        .where((String w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty || words.first.startsWith('#')) continue;
    if (words.length != 2 ||
        !source.hasMatch(words[0]) ||
        !installed.hasMatch(words[1])) {
      throw FormatException('not a worker file entry: $line');
    }
    out.add((source: words[0], installed: words[1]));
  }
  return out;
}

/// The version of the worker files [manifest] lists, [read] giving each
/// source file's bytes.
String workerScriptsVersion(
  String manifest,
  List<int> Function(String source) read,
) {
  final StringBuffer lines = StringBuffer();
  for (final ({String source, String installed}) e in parseWorkerFiles(
    manifest,
  )) {
    lines.write('${e.installed} ${gitBlobId(read(e.source))}\n');
  }
  return gitBlobId(utf8.encode(lines.toString()));
}

/// What a shim worker's hello says of its installed files.
class SchedWorkerScripts {
  const SchedWorkerScripts({
    this.version,
    this.from,
    this.autoUpdate = false,
    this.updateError,
    this.prepareEnvIgnored,
  });

  /// From hello lines; a shim older than auto-update says none of them.
  factory SchedWorkerScripts.fromHello(Map<String, String> hello) {
    String? word(String key) => switch (hello[key]) {
      final String v when v.isNotEmpty => v,
      _ => null,
    };
    return SchedWorkerScripts(
      version: word('scripts_version'),
      from: word('scripts_from'),
      autoUpdate: hello['auto_update'] == 'yes',
      updateError: word('update_error'),
      prepareEnvIgnored: word('prepare_env_ignored'),
    );
  }

  /// Null: installed by a worker_setup older than worker_files.txt (no
  /// version, no `update`).
  final String? version;

  /// The develop commit they came from, or `setup <commit>`.
  final String? from;

  /// The owner's AUTO_UPDATE=1.
  final bool autoUpdate;

  /// Why the worker's last update failed (it kept the files it had).
  final String? updateError;

  /// The owner's prepare.env lines the shim ignores (`line 3, line 7`: not
  /// KEY=value), null when none.
  final String? prepareEnvIgnored;
}

/// Whether the daemon should ask the worker to update: its owner allows
/// it, it has a version and develop's differs.
bool schedScriptsWantUpdate(SchedWorkerScripts? s, String? official) =>
    s != null &&
    s.autoUpdate &&
    s.version != null &&
    official != null &&
    s.version != official;

String _short(String id) => id.length > 10 ? id.substring(0, 10) : id;

/// The status line's word on a worker's installed files: version, behind
/// develop or not, auto-update on or off and what the owner has to do.
/// Empty for a node that reports none (a trusted worker: the daemon sends
/// it the scripts each time).
String schedScriptsStatus(
  SchedWorkerScripts? s, {
  required String? official,
  required String? officialWhy,
  String? lastAsk,
}) {
  if (s == null) return '';
  const String rerun = 'its owner has to rerun worker_setup --auto-update';
  final String? v = s.version;
  if (v == null) {
    return 'scripts predate auto-update ($rerun)';
  }
  final String auto = s.autoUpdate ? 'auto-update on' : 'auto-update off';
  final String state;
  if (official == null) {
    state = 'develop\'s version unknown (${officialWhy ?? 'not checked'})';
  } else if (official == v) {
    state = 'current';
  } else {
    state =
        'behind develop ${_short(official)}'
        '${s.autoUpdate ? '' : ' ($rerun, or update it by hand)'}';
  }
  return 'scripts ${_short(v)} $state, $auto'
      '${s.updateError == null ? '' : ', last update failed: ${s.updateError}'}'
      '${s.prepareEnvIgnored == null ? '' : ', prepare.env ignores ${s.prepareEnvIgnored} (not KEY=value)'}'
      '${lastAsk == null ? '' : ', last asked: $lastAsk'}';
}

/// Reads develop's worker files where a worker's `update` would fetch
/// them: a shallow, blob-less bare clone in a temp directory under
/// [tempParent] (a few MB of trees, then the few files), removed
/// afterwards. Throws [StateError] saying what failed.
///
/// Git runs as worker_shim.sh safe_git runs it: of [environment] (this
/// process's by default) only [workerGitEnvironment] -- PATH, what Windows
/// needs to open a socket and the proxy variables in any case; no GIT_*
/// variable picks a repository, config or object store,
/// and no config file is read: GIT_CONFIG_NOSYSTEM, GIT_CONFIG_GLOBAL is the
/// empty /dev/null (Git for Windows reads it as NUL), and HOME / the Windows
/// profile variables are not passed (a git too old for GIT_CONFIG_GLOBAL
/// finds no ~/.gitconfig). A config file could otherwise outrank the
/// command line (protocol.file.allow=always over -c protocol.allow=never,
/// url.<x>.insteadOf). Only https, no credential asked for or stored, the
/// repository named with --git-dir.
///
/// [gitCommand] is the git to run (tests put one in front that points the
/// fixed URL at a local server; nothing else may).
Future<SchedWorkerFiles> schedFetchOfficialScripts({
  required Directory tempParent,
  Map<String, String>? environment,
  List<String> gitCommand = const <String>['git'],
}) async {
  final Map<String, String> env = <String, String>{
    ...workerGitEnvironment(environment ?? Platform.environment),
    'GIT_CONFIG_NOSYSTEM': '1',
    'GIT_CONFIG_GLOBAL': '/dev/null',
    'GIT_TERMINAL_PROMPT': '0',
  };
  tempParent.createSync(recursive: true);
  final Directory tmp = tempParent.createTempSync('worker-scripts-');
  try {
    final String repo = '${tmp.path}/repo';
    Future<ProcessResult> git(List<String> args) => Process.run(
      gitCommand.first,
      <String>[
        ...gitCommand.skip(1),
        '-c',
        'protocol.allow=never',
        '-c',
        'protocol.https.allow=always',
        '-c',
        'credential.helper=',
        '-c',
        'http.lowSpeedLimit=1000',
        '-c',
        'http.lowSpeedTime=60',
        ...args,
      ],
      environment: env,
      includeParentEnvironment: false,
      stdoutEncoding: null,
    );
    // A shallow clone into `repo`, a new directory under the createTempSync
    // dir above (never a developer's clone). The verb and the depth flag stay
    // on one line: the shallow-fetch guard reviews this exact line
    // (fushi/test/tools/shallow_fetch_guard.dart reviewedLines).
    // dart format off
    final ProcessResult clone = await git(<String>[
      'clone', '--quiet', '--bare', '--depth', '1', '--filter=blob:none',
      '--single-branch', '--branch', kWorkerScriptsBranch,
      kWorkerScriptsUrl, repo,
    ]);
    // dart format on
    if (clone.exitCode != 0) {
      throw StateError(
        'fetching $kWorkerScriptsUrl $kWorkerScriptsBranch failed: '
        '${'${clone.stderr}'.trim().split('\n').last}',
      );
    }
    Future<List<int>> show(String name) async {
      final ProcessResult r = await git(<String>[
        '--git-dir=$repo',
        'show',
        'HEAD:$kWorkerScriptsDir/$name',
      ]);
      if (r.exitCode != 0) {
        throw StateError(
          '$kWorkerScriptsBranch has no $kWorkerScriptsDir/$name',
        );
      }
      return r.stdout as List<int>;
    }

    final String manifest = utf8.decode(await show(kWorkerFilesManifest));
    final List<({String source, String installed})> entries = parseWorkerFiles(
      manifest,
    );
    final Map<String, List<int>> files = <String, List<int>>{
      for (final ({String source, String installed}) e in entries)
        e.source: await show(e.source),
    };
    return SchedWorkerFiles(
      version: workerScriptsVersion(manifest, (String s) => files[s]!),
      files: <String, List<int>>{
        for (final ({String source, String installed}) e in entries)
          e.installed: files[e.source]!,
      },
    );
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Git's read-only pack files on Windows; the next run's temp name
      // differs, and the state dir is ours.
    }
  }
}

/// develop's worker files as a daemon has them: the last set it read (or
/// kept from an earlier run), and why it has none or could not read them
/// again. Trusted workers are given [files] (sched_remote_ssh.dart).
class SchedWorkerFilesBox {
  SchedWorkerFilesBox({this.files, this.why});

  SchedWorkerFiles? files;
  String? why;

  /// What the remotes are given ([SchedWorkerFilesBox] as a function).
  ({SchedWorkerFiles? files, String? why}) read() => (files: files, why: why);
}
