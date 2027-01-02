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

import 'dart:convert';
import 'dart:typed_data';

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

/// One font asset entry inside a pubspec's `flutter.fonts` family.
class DeclaredFontAsset {
  const DeclaredFontAsset(this.uri, {this.weight, this.style});

  final Uri uri;
  final int? weight;
  final String? style;
}

/// One family in a pubspec's `flutter.fonts` section.
class DeclaredFont {
  const DeclaredFont(this.family, this.fonts);

  final String family;
  final List<DeclaredFontAsset> fonts;
}

/// One resolved font entry in `FontManifest.json`.
class PlannedFontAsset {
  const PlannedFontAsset(this.asset, {this.weight, this.style});

  final String asset;
  final int? weight;
  final String? style;

  String get key => '$asset|${weight ?? ''}|${style ?? ''}';
}

/// One resolved font family in `FontManifest.json`.
class PlannedFont {
  const PlannedFont(this.family, this.fonts);

  final String family;
  final List<PlannedFontAsset> fonts;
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
    this.fonts = const <DeclaredFont>[],
    this.licenses = const <String>[],
    this.programs = const <String>{},
    this.material = false,
  });

  final List<DeclaredAsset> assets;
  final List<DeclaredFont> fonts;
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
    final List<DeclaredFont> fonts = <DeclaredFont>[];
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
      if (family is! YamlMap || family['family'] is! String) continue;
      final String familyName = family['family'] as String;
      final List<DeclaredFontAsset> familyFonts = <DeclaredFontAsset>[];
      for (final Object? f in list(family['fonts'], 'fonts')) {
        if (f case {'asset': final String a}) {
          final Uri uri = Uri.parse(a);
          assets.add(DeclaredAsset(uri, AssetKind.font));
          final Object? w = f is YamlMap ? f['weight'] : null;
          final Object? s = f is YamlMap ? f['style'] : null;
          familyFonts.add(
            DeclaredFontAsset(
              uri,
              weight: w is int ? w : null,
              style: s is String ? s : null,
            ),
          );
        }
      }
      if (familyFonts.isNotEmpty) {
        fonts.add(DeclaredFont(familyName, familyFonts));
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
      fonts: fonts,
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

  /// Where the declaration leads, as one line (including resolution variants).
  String get state {
    if (outside) return '${declared.uri} outside';
    final String base =
        source ?? (variants.isEmpty ? 'missing' : 'variants only');
    final List<String> extra =
        variants.values.where((String v) => v != source).toList()..sort();
    return extra.isEmpty
        ? '${declared.uri} $base'
        : '${declared.uri} $base (${extra.join(', ')})';
  }
}

/// The bundle of one package.
class PlannedBundle {
  PlannedBundle(
    Iterable<PlacedAsset> placed, {
    List<PlannedFont> fonts = const <PlannedFont>[],
  }) : fonts = List<PlannedFont>.unmodifiable(fonts) {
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

  /// What FontManifest.json says for in-checkout packages (and MaterialIcons).
  final List<PlannedFont> fonts;

  /// Why [diskManifest] (decoded from `AssetManifest.bin`) disagrees with this
  /// planned bundle, or null when they agree. Assets of packages [isOutside]
  /// accepts are ignored unless this bundle also declares them.
  String? manifestMismatch(
    Map<String, List<String>> diskManifest, {
    required bool Function(String package) isOutside,
  }) {
    final Map<String, List<String>> expected = <String, List<String>>{
      for (final MapEntry<String, List<String>> e in manifest.entries)
        Uri.decodeFull(e.key): e.value.map(Uri.decodeFull).toList()..sort(),
    };
    bool outsidePath(String decoded) {
      final List<String> s = decoded.split('/');
      return s.length >= 2 && s.first == 'packages' && isOutside(s[1]);
    }

    for (final MapEntry<String, List<String>> e in expected.entries) {
      final List<String>? actual = diskManifest[e.key];
      if (actual == null) return 'AssetManifest.bin misses ${e.key}';
      final List<String> sorted = actual.toList()..sort();
      if (!_sameStrings(sorted, e.value)) {
        return 'AssetManifest.bin disagrees on ${e.key}';
      }
    }
    for (final MapEntry<String, List<String>> e in diskManifest.entries) {
      if (expected.containsKey(e.key)) continue;
      if (outsidePath(e.key) && e.value.every(outsidePath)) continue;
      return 'AssetManifest.bin still lists ${e.key}';
    }
    return null;
  }

  /// Why [diskJson] (`FontManifest.json`) disagrees with [fonts], or null when
  /// they agree. Families of packages [isOutside] accepts are ignored unless
  /// this bundle also declares them.
  String? fontManifestMismatch(
    String diskJson, {
    required bool Function(String package) isOutside,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(diskJson);
    } on FormatException catch (e) {
      return 'FontManifest.json is unreadable: ${e.message}';
    }
    if (decoded is! List<Object?>) {
      return 'FontManifest.json is not a JSON list';
    }
    final Map<String, List<String>> expected = <String, List<String>>{};
    for (final PlannedFont f in fonts) {
      (expected[f.family] ??= <String>[]).addAll(
        f.fonts.map((PlannedFontAsset a) => a.key),
      );
    }
    for (final List<String> entries in expected.values) {
      entries.sort();
    }
    bool outsideFamily(String family) {
      final List<String> s = family.split('/');
      return s.length >= 3 && s.first == 'packages' && isOutside(s[1]);
    }

    final Map<String, List<String>> actual = <String, List<String>>{};
    for (final Object? entry in decoded) {
      if (entry is! Map<String, Object?>) {
        return 'FontManifest.json has a non-object family entry';
      }
      final Object? family = entry['family'];
      final Object? list = entry['fonts'];
      if (family is! String || list is! List<Object?>) {
        return 'FontManifest.json has an invalid family entry';
      }
      if (!expected.containsKey(family) && outsideFamily(family)) continue;
      final List<String> target = actual[family] ??= <String>[];
      for (final Object? item in list) {
        if (item is! Map<String, Object?> || item['asset'] is! String) {
          return 'FontManifest.json has an invalid font asset in $family';
        }
        final Object? weight = item['weight'];
        final Object? style = item['style'];
        target.add(
          PlannedFontAsset(
            item['asset']! as String,
            weight: weight is int ? weight : null,
            style: style is String ? style : null,
          ).key,
        );
      }
    }
    for (final List<String> entries in actual.values) {
      entries.sort();
    }
    for (final MapEntry<String, List<String>> e in expected.entries) {
      final List<String>? got = actual[e.key];
      if (got == null) return 'FontManifest.json misses ${e.key}';
      if (!_sameStrings(got, e.value)) {
        return 'FontManifest.json disagrees on ${e.key}';
      }
    }
    for (final String family in actual.keys) {
      if (!expected.containsKey(family)) {
        return 'FontManifest.json still lists $family';
      }
    }
    return null;
  }
}

bool _sameStrings(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Decodes Flutter's `AssetManifest.bin` (StandardMessageCodec wire format,
/// `flutter_tools/lib/src/asset.dart:_createAssetManifestBinary`) into
/// `asset -> variants`. Throws [FormatException] when malformed.
Map<String, List<String>> decodeAssetManifestBin(Uint8List bytes) {
  final _StandardMessageReader reader = _StandardMessageReader(bytes);
  final Object? root = reader.readValue();
  if (reader.hasRemaining) {
    throw const FormatException('trailing bytes in AssetManifest.bin');
  }
  if (root is! Map<Object?, Object?>) {
    throw const FormatException('AssetManifest.bin root is not a map');
  }
  final Map<String, List<String>> out = <String, List<String>>{};
  for (final MapEntry<Object?, Object?> e in root.entries) {
    if (e.key is! String || e.value is! List<Object?>) {
      throw const FormatException('invalid AssetManifest.bin entry');
    }
    final List<String> variants = <String>[];
    for (final Object? item in e.value! as List<Object?>) {
      if (item is! Map<Object?, Object?> || item['asset'] is! String) {
        throw const FormatException('invalid AssetManifest.bin variant');
      }
      variants.add(item['asset']! as String);
    }
    out[e.key! as String] = variants;
  }
  return out;
}

class _StandardMessageReader {
  _StandardMessageReader(Uint8List bytes)
    : _data = ByteData.sublistView(bytes),
      _bytes = bytes;

  final ByteData _data;
  final Uint8List _bytes;
  int _pos = 0;

  bool get hasRemaining => _pos < _data.lengthInBytes;

  void _need(int n) {
    if (n < 0 || _pos + n > _data.lengthInBytes) {
      throw const FormatException('truncated AssetManifest.bin');
    }
  }

  void _align(int alignment) {
    final int mod = _pos % alignment;
    if (mod != 0) {
      final int pad = alignment - mod;
      _need(pad);
      _pos += pad;
    }
  }

  int _readUint8() {
    _need(1);
    return _data.getUint8(_pos++);
  }

  int _readSize() {
    final int value = _readUint8();
    if (value < 254) return value;
    if (value == 254) {
      _need(2);
      final int n = _data.getUint16(_pos, Endian.host);
      _pos += 2;
      return n;
    }
    _need(4);
    final int n = _data.getUint32(_pos, Endian.host);
    _pos += 4;
    return n;
  }

  Object? readValue() {
    final int tag = _readUint8();
    switch (tag) {
      case 0:
        return null;
      case 1:
        return true;
      case 2:
        return false;
      case 3:
        _need(4);
        final int v = _data.getInt32(_pos, Endian.host);
        _pos += 4;
        return v;
      case 4:
        _need(8);
        final int v = _data.getInt64(_pos, Endian.host);
        _pos += 8;
        return v;
      case 5:
      case 7:
        final int len = _readSize();
        _need(len);
        final String s = utf8.decode(
          Uint8List.sublistView(_bytes, _pos, _pos + len),
        );
        _pos += len;
        return s;
      case 6:
        _align(8);
        _need(8);
        final double v = _data.getFloat64(_pos, Endian.host);
        _pos += 8;
        return v;
      case 8:
        final int len = _readSize();
        _need(len);
        final Uint8List v = Uint8List.sublistView(_bytes, _pos, _pos + len);
        _pos += len;
        return v;
      case 9:
      case 14:
        final int len = _readSize();
        _align(4);
        _need(len * 4);
        _pos += len * 4;
        return null;
      case 10:
      case 11:
        final int len = _readSize();
        _align(8);
        _need(len * 8);
        _pos += len * 8;
        return null;
      case 12:
        final int len = _readSize();
        return <Object?>[for (int i = 0; i < len; i++) readValue()];
      case 13:
        final int len = _readSize();
        return <Object?, Object?>{
          for (int i = 0; i < len; i++) readValue(): readValue(),
        };
      default:
        throw FormatException('unknown StandardMessageCodec tag $tag');
    }
  }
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
  BundleRules({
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

  /// What [declared], the pubspec in [root], puts into `FontManifest.json`.
  /// Mirrors flutter_tools `asset.dart` `_parseFonts` / `_parsePackageFonts`.
  List<PlannedFont> placeFonts(
    String root,
    DeclaredAssets declared, {
    String? dependency,
  }) {
    final List<PlannedFont> out = <PlannedFont>[];
    if (dependency == null && declared.material) {
      out.add(
        const PlannedFont('MaterialIcons', <PlannedFontAsset>[
          PlannedFontAsset('fonts/MaterialIcons-Regular.otf'),
        ]),
      );
    }
    for (final DeclaredFont font in declared.fonts) {
      if (dependency == null) {
        out.add(
          PlannedFont(font.family, <PlannedFontAsset>[
            for (final DeclaredFontAsset a in font.fonts)
              PlannedFontAsset(a.uri.path, weight: a.weight, style: a.style),
          ]),
        );
        continue;
      }
      out.add(
        PlannedFont('packages/$dependency/${font.family}', <PlannedFontAsset>[
          for (final DeclaredFontAsset a in font.fonts)
            PlannedFontAsset(
              a.uri.pathSegments.isNotEmpty &&
                      a.uri.pathSegments.first == 'packages' &&
                      !isFile(_in(root, a.uri.pathSegments))
                  ? a.uri.path
                  : Uri(
                      pathSegments: <String>[
                        'packages',
                        dependency,
                        ...a.uri.pathSegments,
                      ],
                    ).path,
              weight: a.weight,
              style: a.style,
            ),
        ]),
      );
    }
    return out;
  }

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
    for (final String at in _variantDirectoriesIn(directory)) {
      if (namesIn(at).contains(name) && isFile('$at/$name')) yield '$at/$name';
    }
  }

  /// The directories in [directory] that hold variants. Asked once for every
  /// file in it, of the one tree these rules are over: matching each of its
  /// names again for each of its files was 70% of a whole checkout's bundle.
  List<String> _variantDirectoriesIn(String directory) =>
      _variantDirectories[directory] ??= <String>[
        for (final String d in namesIn(directory))
          if (_variantDirectory.hasMatch(d) && isDirectory('$directory/$d'))
            '$directory/$d',
      ];
  final Map<String, List<String>> _variantDirectories =
      <String, List<String>>{};
}
