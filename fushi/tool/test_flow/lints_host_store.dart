// The compiled packages/fushi_lints/tool/run_rules.dart of this machine: one
// executable per content of the plugin (and Dart SDK), shared by every
// checkout. Compiling it takes about 40 s; run from source it analyzes four
// times slower.

import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'heavy_analyze_path.dart' show heavyAnalyzePluginKey;

/// [executable], or [why] there is none.
class LintsHost {
  const LintsHost.at(String this.executable) : why = null;
  const LintsHost.none(String this.why) : executable = null;

  final String? executable;
  final String? why;
}

/// Entries kept besides the one in use: other branches' plugins.
const int kLintsHostKept = 8;

/// Next to the Flutter SDK store (tool/flutter_sdk_store.dart);
/// FUSHI_LINTS_HOST_STORE names another place.
String defaultLintsHostStore(Map<String, String> env) {
  if (env['FUSHI_LINTS_HOST_STORE'] case final String own when own.isNotEmpty) {
    return own.replaceAll(r'\', '/');
  }
  if (env['LOCALAPPDATA'] case final String local
      when Platform.isWindows && local.isNotEmpty) {
    return '$local/fushi/lints-host'.replaceAll(r'\', '/');
  }
  return '${env['HOME']}/.cache/fushi/lints-host';
}

/// The executable for [checkout]'s plugin source, compiled with [dart] when
/// no checkout on this machine compiled the same source before. An entry is
/// built aside and renamed into place, so a half-built one is never found.
Future<LintsHost> lintsHost({
  required String checkout,
  required String dart,
  required void Function(String line) log,
  String? store,
  Future<ProcessResult> Function(String exe, List<String> args, String cwd)?
  run,
}) async {
  final Future<ProcessResult> Function(String, List<String>, String) exec =
      run ??
      (String exe, List<String> args, String cwd) =>
          Process.run(exe, args, workingDirectory: cwd);
  final String? plugin = heavyAnalyzePluginKey(checkout);
  if (plugin == null) {
    return LintsHost.none('$checkout mounts no analyzer plugin');
  }
  final String key =
      '$plugin-${sha256.convert(Platform.version.codeUnits).toString().substring(0, 8)}';
  final Directory root = Directory(
    store ?? defaultLintsHostStore(Platform.environment),
  );
  final Directory entry = Directory('${root.path}/$key');
  const String name = 'run_rules.exe';
  final File made = File('${entry.path}/$name');
  if (made.existsSync()) {
    try {
      made.setLastModifiedSync(DateTime.now());
    } on FileSystemException {
      // In use by another analyze; that one marked it used.
    }
    return LintsHost.at(made.path);
  }

  final Stopwatch sw = Stopwatch()..start();
  final String package = '$checkout/packages/fushi_lints';
  // Its packages are not in the workspace's resolution
  // (tool/pub_get_standalone.sh); a checkout where nothing resolved them yet
  // (CI) does it here, from the committed lock file.
  final ProcessResult got = await exec(dart, <String>[
    'pub',
    'get',
    '--enforce-lockfile',
  ], package);
  if (got.exitCode != 0) {
    return LintsHost.none(
      'pub get in $package failed\n${got.stdout}${got.stderr}',
    );
  }
  final Directory aside = Directory('${entry.path}.tmp-$pid')
    ..createSync(recursive: true);
  try {
    final ProcessResult r = await exec(dart, <String>[
      'compile',
      'exe',
      'tool/run_rules.dart',
      '-o',
      '${aside.path}/$name',
    ], package);
    if (r.exitCode != 0) {
      return LintsHost.none('it does not compile\n${r.stdout}${r.stderr}');
    }
    try {
      aside.renameSync(entry.path);
    } on FileSystemException {
      // Another analyze put the same entry there first.
      if (!made.existsSync()) rethrow;
    }
  } finally {
    if (aside.existsSync()) aside.deleteSync(recursive: true);
  }
  log(
    'compiled the fushi_lints rules in ${sw.elapsed.inSeconds} s '
    '(${made.path})',
  );
  _prune(root, keep: entry);
  return LintsHost.at(made.path);
}

void _prune(Directory root, {required Directory keep}) {
  final List<(DateTime, Directory)> old =
      <(DateTime, Directory)>[
        for (final Directory d in root.listSync().whereType<Directory>())
          if (d.path.replaceAll(r'\', '/') != keep.path.replaceAll(r'\', '/'))
            if (File('${d.path}/run_rules.exe') case final File f
                when f.existsSync())
              (f.lastModifiedSync(), d),
      ]..sort(
        ((DateTime, Directory) a, (DateTime, Directory) b) =>
            b.$1.compareTo(a.$1),
      );
  for (final (DateTime _, Directory d) in old.skip(kLintsHostKept)) {
    try {
      d.deleteSync(recursive: true);
    } on FileSystemException {
      // Running somewhere; a later prune takes it.
    }
  }
}
