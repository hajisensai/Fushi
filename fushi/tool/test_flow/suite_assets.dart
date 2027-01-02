/// The asset bundle `flutter test` makes before it runs anything, worked out
/// from a tree (suite_inputs.dart): what is in it under which name, and from
/// which file. The rules are those of the one that makes it, flutter_tools
/// `lib/src/asset.dart` (ManifestAssetBundle.build and what it calls), said here
/// once; suite_bundle_test.dart runs that class on the same files and compares.
///
/// Every question about the bundle is answered from here, for an asset that is
/// in it and for one that is not alike: what a tree does not have is then as
/// much of an answer as what it has.
library;

import 'package:yaml/yaml.dart' show YamlList, YamlMap, loadYaml;

enum AssetKind { asset, shader, font }

/// One entry of an asset's `transformers:` list (`AssetTransformerEntry`).
typedef AssetTransformer = ({String package, List<String> args});

bool _sameTransformers(List<AssetTransformer> a, List<AssetTransformer> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i].package != b[i].package) return false;
    final List<String> argsA = a[i].args;
    final List<String> argsB = b[i].args;
    if (argsA.length != argsB.length) return false;
    for (int j = 0; j < argsA.length; j++) {
      if (argsA[j] != argsB[j]) return false;
    }
  }
  return true;
}

/// One entry of a pubspec's `flutter:` section.
class DeclaredAsset {
  const DeclaredAsset(
    this.uri,
    this.kind, {
    this.transformers = const <AssetTransformer>[],
    this.deferred = false,
  });

  /// As the Flutter tool reads it; a directory ends with a slash.
  final Uri uri;
  final AssetKind kind;

  /// The transformer chain applied to this asset.
  final List<AssetTransformer> transformers;

  /// Whether its content goes through a program on the way.
  bool get transformed => transformers.isNotEmpty;

  /// Of a deferred component: in the bundle of the package itself only.
  final bool deferred;

  bool get directory => uri.path.endsWith('/');

  /// Whether the bundle is made of its content, rather than of a copy.
  bool get compiled => kind == AssetKind.shader || transformed;
}

/// What one pubspec declares.
class DeclaredAssets {
  const DeclaredAssets({
    this.assets = const <DeclaredAsset>[],
    this.licenses = const <String>[],
    this.programs = const <String>{},
    this.material = false,
  });

  final List<DeclaredAsset> assets;
  final List<String> licenses;

  /// The packages of the transformers.
  final Set<String> programs;

  /// `uses-material-design`.
  final bool material;

  /// Reads the pubspec [text]. Throws what the yaml reader throws, and
  /// [FormatException] for an entry of a kind this does not know.
  factory DeclaredAssets.parse(String text) {
    final Object? spec = loadYaml(text);
    final Object? flutter = spec is YamlMap ? spec['flutter'] : null;
    if (flutter is! YamlMap) return const DeclaredAssets();
    final List<DeclaredAsset> assets = <DeclaredAsset>[];
    final Set<String> programs = <String>{};

    List<Object?> list(Object? v, String what) => switch (v) {
      null => const <Object?>[],
      YamlList() => v.toList(),
      _ => throw FormatException('flutter.$what is no list'),
    };
    void add(Object? e, AssetKind kind, {bool deferred = false}) {
      final Uri uri = switch (e) {
        String() when e.isNotEmpty => Uri.parse(e),
        {'path': final String p} when p.isNotEmpty => Uri(
          pathSegments: p.split('/'),
        ),
        _ => throw FormatException('an asset without a path: $e'),
      };
      if (uri.hasScheme || uri.path.startsWith('/')) {
        throw FormatException('an asset that is no relative path: $uri');
      }
      // Which of them are in the bundle the run's --flavor says.
      if (e is YamlMap && e['flavors'] != null) {
        throw FormatException('an asset of some flavors: $uri');
      }
      final List<Object?> by = e is YamlMap
          ? list(e['transformers'], 'transformers')
          : const <Object?>[];
      final List<AssetTransformer> transformers = <AssetTransformer>[];
      for (final Object? t in by) {
        if (t case {'package': final String name} when name.isNotEmpty) {
          programs.add(name);
          final List<String> args = <String>[
            for (final Object? a in list(t['args'], 'args'))
              if (a is String)
                a
              else
                throw FormatException(
                  'a transformer arg that is no string: $a',
                ),
          ];
          transformers.add((package: name, args: args));
        } else {
          throw FormatException('a transformer without a package: $t');
        }
      }
      assets.add(
        DeclaredAsset(
          uri,
          kind,
          transformers: transformers,
          deferred: deferred,
        ),
      );
    }

    for (final Object? e in list(flutter['assets'], 'assets')) {
      add(e, AssetKind.asset);
    }
    for (final Object? e in list(flutter['shaders'], 'shaders')) {
      add(e, AssetKind.shader);
    }
    for (final Object? family in list(flutter['fonts'], 'fonts')) {
      if (family is! YamlMap || family['family'] == null) continue;
      for (final Object? f in list(family['fonts'], 'fonts')) {
        if (f case {'asset': final String a}) {
          assets.add(DeclaredAsset(Uri.parse(a), AssetKind.font));
        }
      }
    }
    for (final Object? c in list(
      flutter['deferred-components'],
      'deferred-components',
    )) {
      if (c is! YamlMap) continue;
      for (final Object? e in list(c['assets'], 'assets')) {
        add(e, AssetKind.asset, deferred: true);
      }
    }
    return DeclaredAssets(
      assets: assets,
      licenses: <String>[
        for (final Object? l in list(flutter['licenses'], 'licenses'))
          if (l is String) l,
      ],
      programs: programs,
      material: flutter['uses-material-design'] == true,
    );
  }
}

/// A file or directory [declared] puts into the bundle.
class PlacedAsset {
  const PlacedAsset(
    this.declared, {
    this.name = '',
    this.source,
    this.variants = const <String, String>{},
    this.outside = false,
  });

  final DeclaredAsset declared;

  /// Its name in the bundle, percent-encoded as it is on disk there; empty for
  /// a directory, whose files follow.
  final String name;

  /// Its file or directory in the checkout; null when there is none.
  final String? source;

  /// Everything put there for it, itself first: name in the bundle -> file. The
  /// asset manifest lists them under [name].
  final Map<String, String> variants;

  /// Whether it is of a package outside the checkout.
  final bool outside;

  /// Whether a bundle can be made with it. (A directory that is not there the
  /// tool only reports.)
  bool get usable =>
      outside || declared.directory || source != null || variants.isNotEmpty;

  /// Where the declaration leads, as one line.
  String get state =>
      '${declared.uri} ${outside ? 'outside' : source ?? (variants.isEmpty ? 'missing' : 'variants only')}';
}

/// The bundle of one package.
class PlannedBundle {
  PlannedBundle(Iterable<PlacedAsset> placed) {
    // Matches flutter_tools `ManifestAssetBundle._setIfConfigurationChanged`:
    // first entry wins for each bundle path unless a later entry has a
    // different transformer chain.
    final Map<String, List<AssetTransformer>> configs =
        <String, List<AssetTransformer>>{};
    for (final PlacedAsset p in placed) {
      if (p.name.isEmpty || p.outside) continue;
      final List<AssetTransformer> config = p.declared.transformers;
      for (final MapEntry<String, String> v in p.variants.entries) {
        final List<AssetTransformer>? existing = configs[v.key];
        if (existing == null || !_sameTransformers(existing, config)) {
          files[v.key] = v.value;
          configs[v.key] = config;
        }
      }
      // Matches `_createAssetManifest`: later duplicate entries overwrite the
      // manifest variant list for the same entry path.
      manifest[p.name] = p.variants.keys.toList();
    }
    for (final String f in files.keys) {
      String at = f;
      while (at.isNotEmpty) {
        final int slash = at.lastIndexOf('/');
        final String up = slash < 0 ? '' : at.substring(0, slash);
        (names[up] ??= <String>{}).add(at.substring(slash + 1));
        at = up;
      }
    }
  }

  /// Name in the bundle -> file of the checkout.
  final Map<String, String> files = <String, String>{};

  /// What AssetManifest.bin says: asset -> its variants, by name in the bundle.
  final Map<String, List<String>> manifest = <String, List<String>>{};

  /// Directory of the bundle (empty: itself) -> the names in it.
  final Map<String, Set<String>> names = <String, Set<String>>{};
}

/// The names a bundle has from the SDK. [material]: `uses-material-design`.
Set<String> sdkAssets({required bool material}) => <String>{
  if (material) ...const <String>{'fonts', 'fonts/MaterialIcons-Regular.otf'},
  'shaders',
  'shaders/ink_sparkle.frag',
  'shaders/stretch_effect.frag',
};

/// asset.dart `_assetVariantDirectoryRegExp`: it need not match the whole name.
final RegExp _variantDirectory = RegExp(r'/?(\d+(\.\d*)?)x$');

String _encoded(Iterable<String> segments) => Uri(pathSegments: segments).path;

/// The rules, over the files of one tree.
class BundleRules {
  const BundleRules({
    required this.isFile,
    required this.isDirectory,
    required this.namesIn,
    required this.libOf,
    required this.isOutside,
  });

  final bool Function(String path) isFile;
  final bool Function(String path) isDirectory;
  final List<String> Function(String directory) namesIn;

  /// The lib directory of a package in the checkout.
  final String? Function(String package) libOf;
  final bool Function(String package) isOutside;

  /// What [declared], the pubspec in [root], puts into a bundle. [dependency]:
  /// the package's name when the bundle is another's.
  List<PlacedAsset> place(
    String root,
    DeclaredAssets declared, {
    String? dependency,
  }) => <PlacedAsset>[
    for (final DeclaredAsset a in declared.assets)
      if (dependency != null && a.deferred)
        ...const <PlacedAsset>[]
      else if (a.directory)
        ..._folder(root, a, dependency)
      else
        _file(root, a, a.uri.pathSegments, dependency),
  ];

  /// The path of [segments] in [root]. One that leaves it is nothing a bundle
  /// has a name for.
  static String _in(String root, Iterable<String> segments) {
    final List<String> out = <String>[];
    for (final String s in segments) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        if (out.isEmpty) {
          throw FormatException(
            'an asset outside $root: ${segments.join('/')}',
          );
        }
        out.removeLast();
      } else {
        out.add(s);
      }
    }
    return <String>[root, ...out].join('/');
  }

  /// `_parseAssetsFromFolder`: the files in it, not those further down.
  Iterable<PlacedAsset> _folder(
    String root,
    DeclaredAsset a,
    String? dependency,
  ) sync* {
    final List<String> s = a.uri.pathSegments;
    String at = _in(root, s);
    List<String> prefix = const <String>[];
    String base = root;
    if (s.length >= 2 &&
        s.first == 'packages' &&
        s[1].isNotEmpty &&
        !isDirectory(at)) {
      if (isOutside(s[1])) {
        yield PlacedAsset(a, outside: true);
        return;
      }
      final String? lib = libOf(s[1]);
      if (lib == null) {
        yield PlacedAsset(a);
        return;
      }
      prefix = <String>['packages', s[1]];
      base = lib;
      at = _in(lib, s.skip(2));
    }
    final bool there = isDirectory(at);
    yield PlacedAsset(a, source: there ? at : null);
    if (!there) return;
    for (final String n in namesIn(at)) {
      if (!isFile('$at/$n')) continue;
      yield _file(root, a, <String>[
        ...prefix,
        ...'$at/$n'.substring(base.length + 1).split('/'),
      ], dependency);
    }
  }

  /// `_parseAssetFromFile`, `_resolveAsset`; a font has no variants.
  PlacedAsset _file(
    String root,
    DeclaredAsset a,
    List<String> segments,
    String? dependency,
  ) {
    String base = root;
    List<String> prefix = dependency == null
        ? const <String>[]
        : <String>['packages', dependency];
    List<String> relative = segments;
    if (segments.length > 1 &&
        segments.first == 'packages' &&
        !isFile(_in(root, segments))) {
      if (isOutside(segments[1])) return PlacedAsset(a, outside: true);
      if (libOf(segments[1]) case final String lib) {
        base = lib;
        prefix = segments.sublist(0, 2);
        relative = segments.sublist(2);
      }
    }
    final String at = _in(base, relative);
    String named(String path) => _encoded(<String>[
      ...prefix,
      ...path.substring(base.length + 1).split('/'),
    ]);
    return PlacedAsset(
      a,
      name: named(at),
      source: isFile(at) ? at : null,
      variants: <String, String>{
        if (isFile(at)) named(at): at,
        if (a.kind != AssetKind.font)
          for (final String v in _variantsOf(at)) named(v): v,
      },
    );
  }

  /// `_AssetDirectoryCache.variantsFor`, but for the file itself.
  Iterable<String> _variantsOf(String path) sync* {
    final int slash = path.lastIndexOf('/');
    final String directory = path.substring(0, slash);
    final String name = path.substring(slash + 1);
    for (final String d in namesIn(directory)) {
      final String at = '$directory/$d';
      if (_variantDirectory.hasMatch(d) &&
          isDirectory(at) &&
          namesIn(at).contains(name) &&
          isFile('$at/$name')) {
        yield '$at/$name';
      }
    }
  }
}
