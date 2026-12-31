/// What the pubspecs of a checkout declare for the asset bundle, as questions
/// about its tree (suite_inputs.dart). `flutter test` makes the bundle before it
/// runs anything and fails every suite when a declared file is not there
/// (flutter_tools asset.dart); no test process sees that.
library;

import 'package:yaml/yaml.dart' show YamlList, YamlMap, loadYaml;

/// What one pubspec declares; paths as written there.
class DeclaredAssets {
  const DeclaredAssets({
    this.files = const <String>{},
    this.dirs = const <String>{},
    this.compiled = const <String>{},
    this.licenses = const <String>{},
    this.programs = const <String>{},
  });

  /// Assets and fonts named one by one.
  final Set<String> files;

  /// Directories of assets, without the slash at the end.
  final Set<String> dirs;

  /// Those whose content the bundle is made from: shaders, assets with a
  /// transformer.
  final Set<String> compiled;
  final Set<String> licenses;

  /// The packages of the transformers.
  final Set<String> programs;

  /// Reads the pubspec [text]. Throws what the yaml reader throws, and
  /// [FormatException] for an entry of a kind this does not know.
  factory DeclaredAssets.parse(String text) {
    final Object? spec = loadYaml(text);
    final Object? flutter = spec is YamlMap ? spec['flutter'] : null;
    if (flutter is! YamlMap) return const DeclaredAssets();
    final Set<String> files = <String>{};
    final Set<String> dirs = <String>{};
    final Set<String> compiled = <String>{};
    final Set<String> licenses = <String>{};
    final Set<String> programs = <String>{};

    List<Object?> list(Object? v, String what) => switch (v) {
      null => const <Object?>[],
      YamlList() => v.toList(),
      _ => throw FormatException('flutter.$what is no list'),
    };
    void asset(Object? e, {required bool shader}) {
      final String path = switch (e) {
        String() => e,
        {'path': final String p} => p,
        _ => throw FormatException('an asset without a path: $e'),
      };
      final String at = Uri.decodeFull(path);
      if (at.endsWith('/')) {
        dirs.add(at.substring(0, at.length - 1));
      } else {
        files.add(at);
      }
      final List<Object?> by = e is YamlMap
          ? list(e['transformers'], 'transformers')
          : const <Object?>[];
      if (shader || by.isNotEmpty) {
        compiled.add(at.endsWith('/') ? at.substring(0, at.length - 1) : at);
      }
      for (final Object? t in by) {
        if (t case {'package': final String name}) programs.add(name);
      }
    }

    for (final Object? e in list(flutter['assets'], 'assets')) {
      asset(e, shader: false);
    }
    for (final Object? e in list(flutter['shaders'], 'shaders')) {
      asset(e, shader: true);
    }
    for (final Object? c in list(
      flutter['deferred-components'],
      'deferred-components',
    )) {
      if (c is! YamlMap) continue;
      for (final Object? e in list(c['assets'], 'assets')) {
        asset(e, shader: false);
      }
    }
    for (final Object? family in list(flutter['fonts'], 'fonts')) {
      if (family is! YamlMap) continue;
      for (final Object? f in list(family['fonts'], 'fonts')) {
        if (f case {'asset': final String a}) files.add(Uri.decodeFull(a));
      }
    }
    for (final Object? l in list(flutter['licenses'], 'licenses')) {
      if (l is String) licenses.add(l);
    }
    return DeclaredAssets(
      files: files,
      dirs: dirs,
      compiled: compiled,
      licenses: licenses,
      programs: programs,
    );
  }
}
