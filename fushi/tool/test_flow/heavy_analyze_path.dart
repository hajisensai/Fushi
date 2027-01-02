// Where tool/heavy.dart runs a `flutter analyze` / `dart analyze` that runs
// on this machine (Windows only): from a fixed path per light slot,
// `<state dir>/analyze-<slot>`, a directory junction pointed at the checkout
// for the length of the run.
//
// Why: the analysis server's on-disk cache (%LOCALAPPDATA%/.dartServer/
// .analysis-driver, shared machine-wide) keys its diagnostics by each file's
// absolute path, so the first analyze in a fresh worktree recomputes them even
// when an identical tree was analyzed minutes before. The workers of
// tool/dist_test.dart analyze in fixed directories and stay warm. The server
// does not resolve the junction back to the real path, so a run through
// analyze-<slot> finds what the slot's previous run (any worktree, mostly the
// same code) left under the same paths (measured 2026-11-20, see
// docs/agent/heavy-lease.md). It is an alias, not a copy: the run reads the
// checkout itself (working tree, untracked files, generated strings.g.dart).
//
// The junction's name also carries the content of the analyzer plugins the
// checkout declares ([heavyAnalyzePluginKey]): `analyze-<slot>-<key>`. The
// server builds each plugin once per plugin path (%LOCALAPPDATA%/.dartServer/
// .plugin_manager/<key>/bin/plugin.aot) and decides whether that build is
// stale by the modification times of the plugin's sources (depfile.txt).
// Through one junction every worktree's plugin had the same path, and a
// worktree whose files are older than the last build reused another
// commit's plugin -- its rules and ledgers -- and reported what that commit
// would (BUG-5777: an analyze of 30c5e924ba reported
// ctl_data_routes.dart:578 fushi_preferences_via_prefs_core, which its own
// ledger exempts). Keyed by the plugin's content, the same plugin source
// shares one path (and one build) and different source never does, while
// the analysis cache stays warm across worktrees whose plugins are alike.
//
// The slot lock is held for the whole run, so two analyzes never share one
// junction. Re-pointing deletes only the junction itself (Link.deleteSync
// removes the reparse point, never what it points at); anything at the path
// that is not a link is left alone and the run goes from the real path.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'heavy_budget.dart' show HeavyKind;

/// Set to `off` to run analyze from the real path.
const String kHeavyAnalyzeViaEnv = 'FUSHI_HEAVY_ANALYZE_VIA';

/// A local analyze run from its slot's junction instead of [checkout].
class HeavyAnalyzeVia {
  const HeavyAnalyzeVia({
    required this.link,
    required this.checkout,
    required this.cwd,
  });

  /// The junction: `<state dir>/analyze-<slot>[-<plugin key>]`.
  final String link;

  /// The checkout root the junction points at.
  final String checkout;

  /// The command's working directory, under [link] (the same place relative
  /// to the checkout as where heavy was started).
  final String cwd;
}

String _cleanSlashes(String p) {
  final String forward = p.replaceAll(r'\', '/');
  final bool unc = forward.startsWith('//');
  final String collapsed = forward
      .replaceAll(RegExp(r'/+'), '/')
      .replaceFirst(RegExp(r'/+$'), '');
  return unc ? '/$collapsed' : collapsed;
}

String _norm(String p, bool isWindows) {
  final String s = _cleanSlashes(p);
  return isWindows ? s.toLowerCase() : s;
}

/// Strips trailing path separators while keeping a bare drive root (`C:\` or
/// `C:/`) or POSIX `/` intact. A trailing backslash on Windows would both
/// make `FileSystemEntity.typeSync` follow a junction and escape the closing
/// quote when Dart quotes a path containing spaces for `cmd /c mklink`.
String _trimTrailingSep(String path) {
  final String trimmed = path.replaceFirst(RegExp(r'[\\/]+$'), '');
  if (trimmed.isEmpty) return path.isEmpty ? '' : path[0];
  if (RegExp(r'^[A-Za-z]:$').hasMatch(trimmed)) {
    return '$trimmed${path.contains(r'\') ? r'\' : '/'}';
  }
  return trimmed;
}

/// Formats [path] for Windows `cmd` / `mklink`: backslashes, collapsed
/// internal separators (preserving UNC `\\`), and no trailing backslash except
/// on a bare drive root (`C:\`).
String heavyAnalyzeWinPath(String path) {
  final String back = path.replaceAll('/', r'\');
  final bool unc = back.startsWith(r'\\');
  final String collapsed = back.replaceAll(RegExp(r'\\+'), r'\');
  final String restored = unc ? '\\$collapsed' : collapsed;
  return _trimTrailingSep(restored);
}

/// The `cmd` arguments that create a directory junction from [link] to
/// [target]. `/d` disables `cmd.exe` AutoRun registry commands that may fail
/// or pollute output on individual Windows nodes.
List<String> heavyAnalyzeMklinkArgs(String link, String target) => <String>[
  '/d',
  '/c',
  'mklink',
  '/J',
  heavyAnalyzeWinPath(link),
  heavyAnalyzeWinPath(target),
];

/// The junction path of light slot [slot] in [stateDir], for a checkout
/// whose analyzer plugins are [pluginKey] ([heavyAnalyzePluginKey]).
String heavyAnalyzeLinkPath(String stateDir, int slot, {String? pluginKey}) =>
    '${_cleanSlashes(stateDir)}'
    '/analyze-$slot${pluginKey == null ? '' : '-$pluginKey'}';

/// The analyzer plugin directories [checkout] declares: every `path:` under
/// `plugins:` of the analysis_options.yaml of `fushi/` and of each
/// `packages/<name>/` (the directories an analyze runs in), resolved, the
/// ones that exist, sorted. That is the plugins and what
/// `dependency_overrides:` swaps into them (BUG-6161): both are code the
/// plugin isolate is compiled from.
List<String> heavyAnalyzePluginDirs(String checkout, {bool? isWindows}) {
  final bool win = isWindows ?? Platform.isWindows;
  final String root = _cleanSlashes(checkout);
  final List<String> packages = <String>['$root/fushi'];
  final Directory pk = Directory('$root/packages');
  if (pk.existsSync()) {
    for (final FileSystemEntity e in pk.listSync()) {
      if (e is Directory) packages.add(e.path.replaceAll(r'\', '/'));
    }
  }
  final Map<String, String> out = <String, String>{};
  for (final String dir in packages) {
    final File options = File('$dir/analysis_options.yaml');
    if (!options.existsSync()) continue;
    bool inPlugins = false;
    for (final String raw in options.readAsLinesSync()) {
      final String line = raw.replaceFirst(RegExp(r'\s+#.*$'), '');
      if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
      final int indent = line.length - line.trimLeft().length;
      if (indent == 0) {
        inPlugins = line.trim() == 'plugins:';
        continue;
      }
      if (!inPlugins) continue;
      final RegExpMatch? m = RegExp(
        r'''^path:\s*['"]?([^'"]+?)['"]?$''',
      ).firstMatch(line.trim());
      if (m == null) continue;
      final String rel = m[1]!.replaceAll(r'\', '/');
      final String abs = Directory(
        rel.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(rel)
            ? rel
            : '$dir/$rel',
      ).absolute.uri.normalizePath().toFilePath().replaceAll(r'\', '/');
      if (Directory(abs).existsSync()) {
        final String clean = _cleanSlashes(abs);
        out.putIfAbsent(win ? clean.toLowerCase() : clean, () => clean);
      }
    }
  }
  return out.values.toList()..sort();
}

/// The content of [checkout]'s analyzer plugins ([heavyAnalyzePluginDirs]):
/// every file under them but hidden directories (.dart_tool) and build/,
/// by path relative to the plugin and content; 10 hex digits. Null when the
/// checkout declares none.
String? heavyAnalyzePluginKey(String checkout) {
  final List<String> dirs = heavyAnalyzePluginDirs(checkout);
  if (dirs.isEmpty) return null;
  final List<int> bytes = <int>[];
  for (final String dir in dirs) {
    final List<File> files = <File>[];
    void walk(Directory d) {
      for (final FileSystemEntity e in d.listSync(followLinks: false)) {
        final String name = e.uri.pathSegments.lastWhere(
          (String s) => s.isNotEmpty,
        );
        if (name.startsWith('.') || name == 'build') continue;
        if (e is Directory) {
          walk(e);
        } else if (e is File) {
          files.add(e);
        }
      }
    }

    walk(Directory(dir));
    final List<(String, File)> named = <(String, File)>[
      for (final File f in files)
        (f.path.replaceAll(r'\', '/').substring(dir.length), f),
    ]..sort(((String, File) a, (String, File) b) => a.$1.compareTo(b.$1));
    bytes.addAll(utf8.encode('plugin ${dir.split('/').last}\n'));
    for (final (String rel, File f) in named) {
      bytes.addAll(utf8.encode('file $rel\n'));
      bytes.addAll(f.readAsBytesSync());
      bytes.add(0);
    }
  }
  return sha256.convert(bytes).toString().substring(0, 10);
}

/// How an analyze admitted to [slot] runs from its slot's junction, or null
/// when it runs where it was started: not Windows, not an analyze, no slot
/// (lease skipped: CI / FUSHI_HEAVY=off), no checkout, [cwd] outside the
/// checkout, already started through a junction of [stateDir], or
/// [kHeavyAnalyzeViaEnv]=off.
HeavyAnalyzeVia? planHeavyAnalyzeVia({
  required HeavyKind kind,
  required bool isWindows,
  required int? slot,
  required String? checkout,
  required String cwd,
  required String stateDir,
  required Map<String, String> environment,
  String? pluginKey,
}) {
  if (!isWindows || kind != HeavyKind.analyze) return null;
  if (slot == null || checkout == null) return null;
  if ((environment[kHeavyAnalyzeViaEnv] ?? '').toLowerCase() == 'off') {
    return null;
  }
  final String root = _norm(checkout, isWindows);
  final String here = _norm(cwd, isWindows);
  if (here != root && !here.startsWith('$root/')) return null;
  // Started from a junction already (or from inside the state dir): pointing
  // a junction at itself or at a sibling junction is never wanted.
  final String state = _norm(stateDir, isWindows);
  if (root == state || root.startsWith('$state/')) return null;
  final String link = heavyAnalyzeLinkPath(
    stateDir,
    slot,
    pluginKey: pluginKey,
  );
  final String cleanCheckout = _cleanSlashes(checkout);
  final String cleanCwd = _cleanSlashes(cwd);
  final String rel = cleanCwd.substring(cleanCheckout.length);
  return HeavyAnalyzeVia(link: link, checkout: cleanCheckout, cwd: '$link$rel');
}

/// Points the junction [link] at [target]: an existing link there is deleted
/// first (the link only: never anything under its target). Throws a
/// [FileSystemException] when [link] exists and is not a link, leaving it as
/// it is.
void pointHeavyAnalyzeLink(
  String link,
  String target, {
  void Function(String link)? removeExisting,
  void Function(String link)? ensureParent,
  ProcessResult Function(List<String> args)? runMklink,
  void Function(String link)? verifyReadable,
  void Function(String link)? deleteLink,
}) {
  final String cleanLink = _trimTrailingSep(link);
  (removeExisting ?? removeHeavyAnalyzeLink)(cleanLink);
  (ensureParent ??
      (String path) =>
          Directory(path).parent.createSync(recursive: true))(cleanLink);
  // A junction, explicitly: dart:io's Link.create makes a directory symlink
  // where the account may (developer mode), and only the junction was
  // measured to keep the analysis server on the alias path.
  final ProcessResult r =
      (runMklink ?? (List<String> args) => Process.runSync('cmd', args))(
        heavyAnalyzeMklinkArgs(cleanLink, target),
      );
  if (r.exitCode != 0) {
    throw FileSystemException(
      'mklink /J failed (exit ${r.exitCode}): '
      '${'${r.stdout}${r.stderr}'.trim()}',
      cleanLink,
    );
  }
  // The analyze goes through the junction as a process this one starts, and
  // those inherit this process's RedirectionGuard: under it (an OpenSSH
  // session, a parent that opted in) a junction a non-admin account made is
  // refused with errno 448 (BUG-5805). What this process cannot go through,
  // the run could not either: then no junction, the run goes from the real
  // path.
  try {
    (verifyReadable ?? (String path) => Directory(path).listSync())(cleanLink);
  } on FileSystemException catch (e) {
    try {
      (deleteLink ?? (String path) => Link(path).deleteSync())(cleanLink);
    } on FileSystemException {
      // Keep the original traversal error (e.g. errno 448) visible.
    }
    throw FileSystemException(
      'this process may not go through the junction it made',
      cleanLink,
      e.osError,
    );
  }
}

/// Deletes the junction [link] if there is one, never what it points at.
/// Throws a [FileSystemException] when [link] exists and is not a link.
void removeHeavyAnalyzeLink(String link) {
  final String cleanLink = _trimTrailingSep(link);
  final FileSystemEntityType t = FileSystemEntity.typeSync(
    cleanLink,
    followLinks: false,
  );
  if (t == FileSystemEntityType.notFound) return;
  if (t != FileSystemEntityType.link) {
    throw FileSystemException(
      'exists and is not a junction; heavy does not touch it',
      cleanLink,
    );
  }
  // Removes the reparse point itself; the target directory is not followed.
  Link(cleanLink).deleteSync();
}

/// [plan] with its junction in place, or null (and why, through [log]) when
/// the junction cannot be made: the run then goes from the real path, which
/// gives the same result, only without the warm cache.
HeavyAnalyzeVia? openHeavyAnalyzeVia(
  HeavyAnalyzeVia? plan, {
  required void Function(String line) log,
  void Function(String link, String target)? pointLink,
}) {
  if (plan == null) return null;
  try {
    (pointLink ?? pointHeavyAnalyzeLink)(plan.link, plan.checkout);
  } on FileSystemException catch (e) {
    log(
      'heavy: cannot point ${plan.link} at ${plan.checkout} '
      '(${e.message}${e.osError != null ? ': ${e.osError}' : ''}); '
      'analyzing from the real path, without the warm cache',
    );
    return null;
  }
  return plan;
}

/// Removes [via]'s junction after the run (the cache is keyed by the path
/// string, not by the junction being there, so nothing warm is lost).
void closeHeavyAnalyzeVia(
  HeavyAnalyzeVia? via, {
  required void Function(String line) log,
}) {
  if (via == null) return;
  try {
    removeHeavyAnalyzeLink(via.link);
  } on FileSystemException catch (e) {
    log('heavy: could not remove ${via.link}: ${e.message}');
  }
}

/// [text] with [via]'s junction path (either slash, any case) written as the
/// checkout path, so what the run prints points into the worktree.
String unaliasHeavyAnalyzeOutput(String text, HeavyAnalyzeVia via) {
  final String pattern = via.link
      .split(RegExp(r'[\\/]+'))
      .where((String s) => s.isNotEmpty)
      .map(RegExp.escape)
      .join(r'[\\/]+');
  final String checkoutBackslash = via.checkout.replaceAll('/', r'\');
  // Not the start of a longer name (analyze-100 in analyze-1000).
  return text.replaceAllMapped(
    RegExp('$pattern(?![\\w.-])', caseSensitive: false),
    (Match m) {
      // Keep the separator style the tool printed.
      return m[0]!.contains(r'\') ? checkoutBackslash : via.checkout;
    },
  );
}

/// Copies [p]'s stdout / stderr to this process's, line by line through
/// [unaliasHeavyAnalyzeOutput], each line also to [onLine] (what a cache
/// hit repeats, heavy_result_cache.dart HeavyOutputTail); completes when both
/// streams are drained.
Future<void> forwardHeavyAnalyzeOutput(
  Process p,
  HeavyAnalyzeVia via, {
  void Function(String line)? onLine,
}) {
  Future<void> pipe(Stream<List<int>> from, IOSink to) => from
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((String line) {
        final String own = unaliasHeavyAnalyzeOutput(line, via);
        to.writeln(own);
        onLine?.call(own);
      });
  return Future.wait(<Future<void>>[
    pipe(p.stdout, stdout),
    pipe(p.stderr, stderr),
  ]).then((_) {});
}
