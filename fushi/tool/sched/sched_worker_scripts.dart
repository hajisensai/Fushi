// The dist workers' installed files (tool/dist_test/worker_files.txt: the
// shim, slot.sh, the list) as the scheduler sees them
// (docs/specs/2026-10-24-distributed-unit-tests.md §7.2 自动更新).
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

/// Reads develop's worker-files version ([schedFetchOfficialScriptsVersion]
/// for a real daemon); throws when it cannot.
typedef SchedOfficialScriptsFn = Future<String> Function();

/// How often the daemon reads develop's version.
const Duration kSchedScriptsCheckEvery = Duration(hours: 1);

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
      '${lastAsk == null ? '' : ', last asked: $lastAsk'}';
}

/// Reads develop's worker-files version where a worker's `update` would
/// fetch it: a shallow, blob-less bare clone in a temp directory under
/// [tempParent] (a few MB of trees, then the few files), removed
/// afterwards. Throws [StateError] saying what failed.
///
/// Git runs as worker_shim.sh sgit runs it: of [environment] (this
/// process's by default) only PATH, what Windows needs to open a socket and
/// the proxy variables (http_proxy, https_proxy, all_proxy, no_proxy, any
/// case) -- no GIT_* variable picks a repository, config or object store,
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
Future<String> schedFetchOfficialScriptsVersion({
  required Directory tempParent,
  Map<String, String>? environment,
  List<String> gitCommand = const <String>['git'],
}) async {
  final Map<String, String> from = environment ?? Platform.environment;
  final Map<String, String> env = <String, String>{
    for (final MapEntry<String, String> e in from.entries)
      if (const <String>{
        'PATH',
        'SYSTEMROOT',
        'WINDIR',
        'TEMP',
        'TMP',
        'HTTP_PROXY',
        'HTTPS_PROXY',
        'ALL_PROXY',
        'NO_PROXY',
      }.contains(e.key.toUpperCase()))
        e.key: e.value,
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
    final Map<String, List<int>> files = <String, List<int>>{
      for (final ({String source, String installed}) e in parseWorkerFiles(
        manifest,
      ))
        e.source: await show(e.source),
    };
    return workerScriptsVersion(manifest, (String s) => files[s]!);
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Git's read-only pack files on Windows; the next run's temp name
      // differs, and the state dir is ours.
    }
  }
}
