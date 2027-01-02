import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../tool/test_flow/dist_plan.dart' show DistUnit;
import '../../tool/test_flow/suite_assets.dart'
    show PlannedBundle, PlannedFont, PlannedFontAsset;
import '../../tool/test_flow/suite_inputs.dart';
import '../../tool/test_flow/suite_reads.dart';
import '../../tool/test_flow/suite_results.dart';

/// A small checkout for the tests of the per-suite result cache: an app with
/// a suite, a package it uses, and git to say which tree it is.
class SuiteCheckout {
  SuiteCheckout(this.root) {
    write(
      '.gitignore',
      '.dart_tool/\nbuild/\nstrings.g.dart\nmade/\nprebuilt/\n',
    );
    write(
      '.dart_tool/package_config.json',
      jsonEncode(<String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          for (final (String, String) p in <(String, String)>[
            ('fushi', '../fushi'),
            ('eng', '../packages/eng'),
          ])
            <String, String>{
              'name': p.$1,
              'rootUri': p.$2,
              'packageUri': 'lib/',
            },
        ],
      }),
    );
    write(
      '.dart_tool/package_graph.json',
      jsonEncode(<String, Object?>{
        'configVersion': 1,
        'roots': <String>['fushi', 'eng'],
        'packages': <Object?>[
          <String, Object?>{
            'name': 'fushi',
            'dependencies': <String>[],
            'devDependencies': <String>['eng'],
          },
          <String, Object?>{'name': 'eng', 'dependencies': <String>[]},
        ],
      }),
    );
    write('pubspec.lock', 'packages:\n');
    write('fushi/pubspec.yaml', 'name: fushi\n');
    write('packages/eng/pubspec.yaml', 'name: eng\n');
    write('packages/eng/lib/eng.dart', "export 'src/deep.dart';\n");
    write('packages/eng/lib/src/deep.dart', 'const int deep = 1;\n');
    write('fushi/lib/app.dart', 'const int app = 1;\n');
    write('fushi/test/flutter_test_config.dart', "import 'helper.dart';\n");
    write('fushi/test/helper.dart', 'const int help = 1;\n');
    write('fushi/test/a_test.dart', "import 'package:eng/eng.dart';\n");
    write('fushi/test/b_test.dart', 'void main() {}\n');
    write('fushi/assets/one.txt', '1');
    write('fushi/assets/two.txt', '2');
    write('docs/note.md', 'x');
    _git(<String>['init', '-q']);
  }

  final Directory root;

  String get path => root.path.replaceAll(r'\', '/');

  void write(String rel, String text) => File('$path/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  void writeBytes(String rel, List<int> bytes) => File('$path/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  /// Writes a StandardMessageCodec `AssetManifest.bin` (same wire format as
  /// flutter_tools `ManifestAssetBundle._createAssetManifestBinary`) for
  /// [package] (e.g. `fushi`), and a FontManifest.json without fonts, which it
  /// always writes as well.
  void writeAssetManifest(
    Map<String, List<String>> manifest, {
    String package = 'fushi',
  }) {
    writeBytes(
      '$package/build/unit_test_assets/AssetManifest.bin',
      encodeTestAssetManifestBin(manifest),
    );
    write('$package/build/unit_test_assets/FontManifest.json', '[]');
  }

  /// The manifests of the bundle on this disk, as suite_reads.sh `collect`
  /// brings them along.
  Map<String, Uint8List?> bundleOnDisk([
    String package = 'fushi',
  ]) => <String, Uint8List?>{
    for (final String name in const <String>[
      'AssetManifest.bin',
      'FontManifest.json',
    ])
      if (File('$path/$package/build/unit_test_assets/$name') case final File f)
        '$package/$name': f.existsSync() ? f.readAsBytesSync() : null,
  };

  /// The native crates' registry with one crate that links `native/core`, and
  /// the script that says what it is built from.
  void addCrates() {
    write(
      'tool/native_crates.py',
      File('../tool/native_crates.py').readAsStringSync(),
    );
    final Map<String, Object?> real =
        jsonDecode(File('../native/crates.json').readAsStringSync())
            as Map<String, Object?>;
    write(
      'native/crates.json',
      jsonEncode(<String, Object?>{
        ...real,
        'crates': <Object?>[
          (real['crates']! as List<Object?>).firstWhere(
            (Object? c) => (c! as Map<String, Object?>)['name'] == 'fushi_rwkv',
          ),
        ],
      }),
    );
    write(
      'native/fushi_rwkv/Cargo.toml',
      '[dependencies]\ncore = { path = "../core" }\n',
    );
    write(
      'native/core/Cargo.toml',
      '[dependencies]\ndeep = { path = "../deep" }\n',
    );
    write('native/core/src/lib.rs', '// 1\n');
    write('native/deep/Cargo.toml', '');
    write('native/deep/src/lib.rs', '// 1\n');
    write('native/other/src/lib.rs', '// 1\n');
  }

  void delete(String rel) => File('$path/$rel').deleteSync();

  String _git(List<String> args, [Map<String, String>? environment]) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      path,
      ...args,
    ], environment: environment);
    if (r.exitCode != 0) throw StateError('git $args: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  /// The tree object of what is there now.
  String tree() {
    _git(<String>['add', '-A']);
    return _git(<String>['write-tree']);
  }

  /// Its inputs. [add]: whether git's index is brought to what is there.
  /// [edgeCache]: a file outside the checkout that remembers between openings,
  /// as the one of a real run does.
  Future<SuiteInputs> inputs({bool add = true, File? edgeCache}) async {
    if (add) {
      return (await SuiteInputs.openCheckout(
        path,
        tree(),
        edgeCache: edgeCache,
      ))!;
    }
    // As heavyWorkingTree does it: another index, this one left alone.
    final Map<String, String> other = <String, String>{
      'GIT_INDEX_FILE': '$path/.git/other-index',
    };
    _git(<String>['add', '-A'], other);
    return (await SuiteInputs.openCheckout(
      path,
      _git(<String>['write-tree'], other),
    ))!;
  }

  /// The memory of a run that starts now.
  Future<SuiteMemory> memory(
    Directory store, {
    String package = 'fushi',
    List<String> flutterArgs = const <String>[],
    Map<String, String> environment = const <String, String>{},
    void Function(String line)? log,
  }) async => SuiteMemory(
    inputs: await inputs(),
    store: SuiteResultStore(store),
    package: package,
    flutterArgs: flutterArgs,
    environment: environment,
    log: log,
  );
}

DistUnit suiteUnit(String path) => DistUnit(path: path, weightMs: 1);

/// A record of these looks; [suite] is the one it is of.
SuiteReads suiteLooks({
  String? suite,
  Map<SuiteLook, List<String>> looks = const <SuiteLook, List<String>>{},
  List<String> git = const <String>[],
  List<String> lost = const <String>[],
  Map<String, Uint8List?> bundle = const <String, Uint8List?>{},
}) {
  final SuiteReads r = SuiteReads()..bundleFiles.addAll(bundle);
  if (suite != null) r.suites.add(suite);
  looks.forEach((SuiteLook l, List<String> p) => r.looks[l] = p.toSet());
  r.git.addAll(git);
  r.lost.addAll(lost);
  return r;
}

/// The manifests of the bundle the tree of [i] makes for [package].
Map<String, Uint8List?> madeBundle(SuiteInputs i, [String package = 'fushi']) {
  final PlannedBundle b = i.bundleOf(package);
  return <String, Uint8List?>{
    '$package/AssetManifest.bin':
        encodeTestAssetManifestBin(<String, List<String>>{
          for (final MapEntry<String, List<String>> e in b.manifest.entries)
            Uri.decodeFull(e.key): e.value.map(Uri.decodeFull).toList(),
        }),
    '$package/FontManifest.json': utf8.encode(
      jsonEncode(<Object?>[
        for (final PlannedFont f in b.fonts)
          <String, Object?>{
            'family': f.family,
            'fonts': <Object?>[
              for (final PlannedFontAsset a in f.fonts)
                <String, Object?>{
                  'asset': a.asset,
                  'weight': ?a.weight,
                  'style': ?a.style,
                },
            ],
          },
      ]),
    ),
  };
}

/// [text] of suite_reads.sh `collect` as the line it comes back in.
String suiteReadsLine(String text) => jsonEncode(<String, Object?>{
  'type': kSuiteReadsEvent,
  'data': base64.encode(gzip.encode(utf8.encode(text))),
});

final RegExp _testVariantDpr = RegExp(r'\d+(?:\.\d*)?x$');

/// Encodes [manifest] (`asset -> variants`) in Flutter's StandardMessageCodec
/// binary format, matching flutter_tools `_createAssetManifestBinary`.
Uint8List encodeTestAssetManifestBin(Map<String, List<String>> manifest) {
  final BytesBuilder out = BytesBuilder(copy: false);
  final ByteData scratch = ByteData(8);

  void writeSize(int n) {
    if (n < 254) {
      out.addByte(n);
    } else if (n <= 0xffff) {
      out.addByte(254);
      scratch.setUint16(0, n, Endian.host);
      out.add(scratch.buffer.asUint8List(0, 2));
    } else {
      out.addByte(255);
      scratch.setUint32(0, n, Endian.host);
      out.add(scratch.buffer.asUint8List(0, 4));
    }
  }

  void writeString(String s) {
    final List<int> bytes = utf8.encode(s);
    out.addByte(7);
    writeSize(bytes.length);
    out.add(bytes);
  }

  void writeFloat64(double d) {
    out.addByte(6);
    final int mod = out.length % 8;
    if (mod != 0) {
      for (int i = 0; i < 8 - mod; i++) {
        out.addByte(0);
      }
    }
    scratch.setFloat64(0, d, Endian.host);
    out.add(scratch.buffer.asUint8List(0, 8));
  }

  double? parseDpr(String key) {
    final List<String> segs = Uri.parse(key).pathSegments;
    if (segs.length <= 1) return null;
    final String? dpr = _testVariantDpr.stringMatch(segs[segs.length - 2]);
    return dpr == null ? null : double.parse(dpr.substring(0, dpr.length - 1));
  }

  out.addByte(13);
  writeSize(manifest.length);
  manifest.forEach((String key, List<String> variants) {
    writeString(key);
    out.addByte(12);
    writeSize(variants.length);
    for (final String variant in variants) {
      final double? dpr = parseDpr(variant);
      out.addByte(13);
      writeSize(dpr == null ? 1 : 2);
      writeString('asset');
      writeString(variant);
      if (dpr != null) {
        writeString('dpr');
        writeFloat64(dpr);
      }
    }
  });
  return out.takeBytes();
}
