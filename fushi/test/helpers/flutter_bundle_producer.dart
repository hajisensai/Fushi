import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../tool/test_flow/suite_assets.dart'
    show PlannedBundle, decodeAssetManifestBin;
import '../../tool/test_flow/suite_inputs.dart' show SuiteInputs;
import 'sdk_dart_executable.dart';

/// What flutter_tools itself puts into a test run's asset bundle: the exit code
/// of the build, name in the bundle -> file (absolute, `/`; null for one the
/// tool writes), the asset manifest, asset -> its variants, and the raw
/// `AssetManifest.bin` / `FontManifest.json` bytes/text it wrote.
typedef ProducedBundle = ({
  int exit,
  Map<String, String?> entries,
  Map<String, List<String>> manifest,
  Uint8List? manifestBytes,
  String? fontManifest,
});

/// Runs ManifestAssetBundle of the SDK these tests run on, as `flutter test`
/// does (commands/test.dart `_buildTestAsset`), in each of [projects]. One
/// process for all: starting it is what takes the time. [scratch] is for its
/// program; [packageConfig] is where each project's package_config.json is.
List<ProducedBundle> produceBundles(
  Directory scratch,
  List<({String project, String packageConfig})> projects,
) {
  final String dart = sdkDartExecutable();
  final String flutter = p.normalize(p.join(p.dirname(dart), '../../../..'));
  final File program = File('${scratch.path}/produce_bundles.dart')
    ..writeAsStringSync(_program);
  final ProcessResult r = Process.runSync(
    dart,
    <String>[
      '--packages=${p.join(flutter, 'packages/flutter_tools/.dart_tool/package_config.json')}',
      program.path,
      flutter,
      for (final ({String project, String packageConfig}) e
          in projects) ...<String>[e.project, e.packageConfig],
    ],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final List<ProducedBundle> out = <ProducedBundle>[
    for (final String l in const LineSplitter().convert('${r.stdout}'))
      if (l.startsWith('@@'))
        if (jsonDecode(l.substring(2)) case {
          'exit': final int exit,
          'entries': final Map<String, Object?> entries,
          'manifest': final Map<String, Object?> manifest,
          'manifestBytes': final String? manifestB64,
          'fontManifest': final String? fontManifest,
        })
          (
            exit: exit,
            entries: entries.map(
              (String k, Object? v) => MapEntry<String, String?>(
                k,
                (v as String?)?.replaceAll(r'\', '/'),
              ),
            ),
            manifest: manifest.map(
              (String k, Object? v) => MapEntry<String, List<String>>(
                k,
                (v! as List<Object?>).cast<String>().toList(),
              ),
            ),
            manifestBytes: manifestB64 == null
                ? null
                : Uint8List.fromList(base64.decode(manifestB64)),
            fontManifest: fontManifest,
          ),
  ];
  if (r.exitCode != 0 || out.length != projects.length) {
    throw StateError('flutter_tools: ${r.exitCode}\n${r.stdout}\n${r.stderr}');
  }
  return out;
}

/// How the bundle suite_inputs.dart works out for the package in [package]
/// differs from the one flutter_tools made of the same files; empty when it does
/// not. [root] is the checkout.
List<String> bundleDifferences(
  SuiteInputs i,
  String root,
  String package,
  ProducedBundle theirs,
) {
  final PlannedBundle ours = i.bundleOf(package);
  final String rawPrefix = '${root.replaceAll(r'\', '/')}/';
  final String resolvedPrefix =
      '${Directory(root).resolveSymbolicLinksSync().replaceAll(r'\', '/')}/';
  String? relOf(String at) {
    if (at.startsWith(rawPrefix)) return at.substring(rawPrefix.length);
    if (at.startsWith(resolvedPrefix)) {
      return at.substring(resolvedPrefix.length);
    }
    return null;
  }

  // Of the checkout; the rest is the SDK's and other packages'.
  final Map<String, String> files = <String, String>{
    for (final MapEntry<String, String?> e in theirs.entries.entries)
      if (e.value case final String at)
        if (!at.contains('/.dart_tool/'))
          if (relOf(at) case final String rel) e.key: rel,
  };
  final Map<String, String> manifest = <String, String>{
    for (final String k in ours.manifest.keys)
      Uri.decodeFull(k):
          '${ours.manifest[k]!.map(Uri.decodeFull).toList()..sort()}',
  };
  final List<String> diffs = <String>[
    for (final String k in <String>{...files.keys, ...ours.files.keys})
      if (files[k] != ours.files[k])
        '$k: ${ours.files[k]}, the tool has ${files[k]}',
    for (final String k in manifest.keys)
      if ('${theirs.manifest[k]?..sort()}' != manifest[k])
        'manifest $k: ${manifest[k]}, the tool has ${theirs.manifest[k]}',
    for (final String k in theirs.manifest.keys)
      if (!manifest.containsKey(k) &&
          theirs.manifest[k]!.any(
            (String v) =>
                files.containsKey(v) || files.containsKey(Uri.encodeFull(v)),
          ))
        'manifest $k: not ours',
  ];
  if (theirs.manifestBytes case final Uint8List raw) {
    final Map<String, List<String>> decoded = decodeAssetManifestBin(raw);
    final Set<String> outsidePkgs = <String>{
      for (final String k in theirs.manifest.keys)
        if (!manifest.containsKey(k) && k.startsWith('packages/'))
          k.split('/')[1],
    };
    if (ours.manifestMismatch(decoded, isOutside: outsidePkgs.contains)
        case final String why) {
      diffs.add('AssetManifest.bin decoder: $why');
    }
  }
  if (theirs.fontManifest case final String fonts) {
    final Set<String> outsidePkgs = <String>{
      for (final String k in theirs.manifest.keys)
        if (!manifest.containsKey(k) && k.startsWith('packages/'))
          k.split('/')[1],
    };
    if (ours.fontManifestMismatch(fonts, isOutside: outsidePkgs.contains)
        case final String why) {
      diffs.add('FontManifest.json: $why');
    }
  }
  return diffs;
}

/// Against the SDK's own packages, so no file of ours.
const String _program = r'''
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context_runner.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/globals.dart' as globals;
import 'package:standard_message_codec/standard_message_codec.dart';

Future<void> main(List<String> args) => runInContext(() async {
  Cache.flutterRoot = args.first;
  for (int i = 1; i < args.length; i += 2) {
    Directory.current = args[i];
    final ManifestAssetBundle b = ManifestAssetBundle(
      logger: globals.logger,
      fileSystem: globals.fs,
      platform: globals.platform,
      flutterRoot: args.first,
    );
    final int exit = await b.build(
      packageConfigPath: args[i + 1],
      targetPlatform: TargetPlatform.tester,
      includeAssetsFromDevDependencies: true,
    );
    Object? manifest = <String, Object?>{};
    String? manifestBytes;
    if (b.entries['AssetManifest.bin'] case final AssetBundleEntry m) {
      final List<int> bytes = await m.content.contentsAsBytes();
      manifestBytes = base64.encode(bytes);
      manifest = <String, Object?>{
        for (final MapEntry<Object?, Object?> e
            in (const StandardMessageCodec().decodeMessage(
              ByteData.sublistView(Uint8List.fromList(bytes)),
            ) as Map<Object?, Object?>).entries)
          e.key as String: <Object?>[
            for (final Object? v in e.value as List<Object?>)
              (v as Map<Object?, Object?>)['asset'],
          ],
      };
    }
    String? fontManifest;
    if (b.entries['FontManifest.json'] case final AssetBundleEntry f) {
      fontManifest = utf8.decode(await f.content.contentsAsBytes());
    }
    stdout.writeln('@@' + jsonEncode(<String, Object?>{
      'exit': exit,
      'manifest': manifest,
      'manifestBytes': manifestBytes,
      'fontManifest': fontManifest,
      'entries': <String, Object?>{
        for (final MapEntry<String, AssetBundleEntry> e in b.entries.entries)
          e.key: switch (e.value.content) {
            final DevFSFileContent f => f.file.absolute.path,
            _ => null,
          },
      },
    }));
  }
});
''';
