// Which files the build hooks of a package's dependencies would download on
// this host before `dart test` / `flutter test` starts, and whether they are
// there. dart:io only: heavy.dart asks this before every test run.
//
// Why: `dart test` runs the hooks of everything the package in the working
// directory depends on. pdfium_dart's and sqlite3's fetch a library from
// GitHub with no time limit (`http.Client().get`, `HttpClient().getUrl`), and
// hooks_runner's limit covers only its lock, so a stalled connection is a
// `dart test` that says "Running build hooks" and nothing more. BUG-6921.
//
// Tests: test/tools/worktree_seed_hook_fetch_test.dart.

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

/// One library a hook wants at [rel] under the hooks' shared root
/// (hook_downloads.dart `hookSharedRoot`).
class HookNeed {
  const HookNeed({required this.rel, required this.url, this.member});

  final String rel;
  final Uri url;

  /// The library's name inside the `.tgz` at [url]; null = [url] is it.
  final String? member;
}

/// The packages whose hooks download, by the package that has the hook.
const List<String> kDownloadingHooks = <String>['pdfium_dart', 'sqlite3'];

/// What `dart test` in [packageDir] of the checkout [root] would download
/// here and does not find. Empty when the workspace is not resolved, the
/// package reaches no such hook, or a hook changed so that its file cannot be
/// told from here (then it downloads by itself, as before).
List<HookNeed> missingHookDownloads({
  required String root,
  required String packageDir,
  Abi? abi,
}) {
  final Map<String, Object?>? graph = _json(
    '$root/.dart_tool/package_graph.json',
  );
  final Map<String, Object?>? config = _json(
    '$root/.dart_tool/package_config.json',
  );
  final String? package = _packageName(packageDir);
  if (graph == null || config == null || package == null) {
    return const <HookNeed>[];
  }
  final Set<String> reached = _reached(graph, package);
  final List<HookNeed> out = <HookNeed>[];
  for (final String hook in kDownloadingHooks) {
    if (!reached.contains(hook)) continue;
    final String? dir = _packageRoot(config, hook, root);
    if (dir == null) continue;
    final HookNeed? need = switch (hook) {
      'pdfium_dart' => _pdfium(dir, abi ?? Abi.current()),
      _ => _sqlite(dir, abi ?? Abi.current()),
    };
    if (need == null) continue;
    final File at = File('$root/.dart_tool/hooks_runner/shared/${need.rel}');
    if (!at.existsSync() || at.lengthSync() == 0) out.add(need);
  }
  return out;
}

Map<String, Object?>? _json(String path) {
  final File f = File(path);
  if (!f.existsSync()) return null;
  final Object? j = jsonDecode(f.readAsStringSync());
  return j is Map<String, Object?> ? j : null;
}

String? _packageName(String dir) {
  final File f = File('$dir/pubspec.yaml');
  if (!f.existsSync()) return null;
  return RegExp(
    r'^name:\s*(\w+)',
    multiLine: true,
  ).firstMatch(f.readAsStringSync())?.group(1);
}

/// As hooks_runner's plan: dev dependencies of the package itself only.
Set<String> _reached(Map<String, Object?> graph, String package) {
  final Map<String, Map<String, Object?>> byName =
      <String, Map<String, Object?>>{
        for (final Object? p in graph['packages']! as List<Object?>)
          (p! as Map<String, Object?>)['name']! as String:
              p as Map<String, Object?>,
      };
  final Set<String> seen = <String>{};
  final List<String> todo = <String>[package];
  while (todo.isNotEmpty) {
    final String name = todo.removeLast();
    if (!seen.add(name)) continue;
    for (final String field in <String>[
      'dependencies',
      if (name == package) 'devDependencies',
    ]) {
      todo.addAll(
        ((byName[name]?[field] as List<Object?>?) ?? const <Object?>[])
            .cast<String>(),
      );
    }
  }
  return seen;
}

String? _packageRoot(Map<String, Object?> config, String name, String root) {
  for (final Object? p in config['packages']! as List<Object?>) {
    final Map<String, Object?> package = p! as Map<String, Object?>;
    if (package['name'] != name) continue;
    final Uri uri = Directory(
      '$root/.dart_tool',
    ).absolute.uri.resolve('${package['rootUri']}/');
    return uri.toFilePath();
  }
  return null;
}

/// (os, architecture) as sqlite3 spells them; null off the desktop hosts.
(String, String)? _host(Abi abi) => switch (abi) {
  Abi.linuxX64 => ('linux', 'x64'),
  Abi.linuxArm64 => ('linux', 'arm64'),
  Abi.macosX64 => ('macos', 'x64'),
  Abi.macosArm64 => ('macos', 'arm64'),
  Abi.windowsX64 => ('windows', 'x64'),
  Abi.windowsArm64 => ('windows', 'arm64'),
  _ => null,
};

HookNeed? _pdfium(String dir, Abi abi) {
  final File hook = File('$dir/hook/build.dart');
  final (String, String)? host = _host(abi);
  if (host == null || !hook.existsSync()) return null;
  final String? release = RegExp(
    r"_pdfiumRelease = '([^']+)'",
  ).firstMatch(hook.readAsStringSync())?.group(1);
  if (release == null) return null;
  final (String os, String member) = switch (host.$1) {
    'windows' => ('win', 'bin/pdfium.dll'),
    'macos' => ('mac', 'lib/libpdfium.dylib'),
    _ => ('linux', 'lib/libpdfium.so'),
  };
  return HookNeed(
    rel:
        'pdfium_dart/build/${release.replaceAll('%2F', '_')}/$os-${host.$2}/'
        '${member.split('/').last}',
    url: Uri.parse(
      'https://github.com/bblanchon/pdfium-binaries/releases/download/'
      '$release/pdfium-$os-${host.$2}.tgz',
    ),
    member: member,
  );
}

HookNeed? _sqlite(String dir, Abi abi) {
  final File hashes = File('$dir/lib/src/hook/asset_hashes.dart');
  final (String, String)? host = _host(abi);
  if (host == null || !hashes.existsSync()) return null;
  final String text = hashes.readAsStringSync();
  final (String prefix, String suffix) = switch (host.$1) {
    'windows' => ('', '.dll'),
    'macos' => ('lib', '.dylib'),
    _ => ('lib', '.so'),
  };
  final String asset = '${prefix}sqlite3.${host.$2}.${host.$1}$suffix';
  final String? tag = RegExp(
    r"releaseTag = '([^']+)'",
  ).firstMatch(text)?.group(1);
  final String? sha = RegExp(
    "'${RegExp.escape(asset)}': '([0-9a-f]{64})'",
  ).firstMatch(text)?.group(1);
  if (tag == null || sha == null) return null;
  return HookNeed(
    rel:
        'sqlite3/build/download-${sha.substring(0, 8)}/'
        '${prefix}sqlite3$suffix',
    url: Uri.parse(
      'https://github.com/simolus3/sqlite3.dart/releases/download/$tag/$asset',
    ),
  );
}

/// `dart <this>`: fetches what [missingHookDownloads] found.
List<String> hookFetchCommand({
  required String root,
  required String packageDir,
}) => <String>[
  '$root/fushi/tool/worktree_seed.dart',
  'hooks',
  '--repo',
  root,
  '--fetch',
  packageDir,
];
