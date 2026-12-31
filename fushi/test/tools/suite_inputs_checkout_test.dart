// tests-for-changes: **
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_result_cache.dart' show heavyWorkingTree;
import '../../tool/test_flow/suite_assets.dart';
import '../../tool/test_flow/suite_inputs.dart';
import '../helpers/flutter_bundle_producer.dart';

/// The rules of suite_inputs.dart that say again what somebody else decides
/// (what a library is built from, what a bundle needs, what the translations
/// are made of), held to the ones who decide it, on this very checkout.
void main() {
  late SuiteInputs i;
  setUpAll(() async {
    final String root = Directory.current.parent.path.replaceAll(r'\', '/');
    final Directory tmp = Directory.systemTemp.createTempSync('suite_tree_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    // What is there now, added or not: flutter_tools below looks at the disk.
    final String? tree = await heavyWorkingTree(root, scratch: tmp);
    final ProcessResult listing = await Process.run(
      'git',
      <String>['ls-tree', '-r', '-t', '-z', '--full-tree', tree!],
      workingDirectory: root,
      stdoutEncoding: utf8,
    );
    i = (await SuiteInputs.of(
      CheckoutContent.parse('${listing.stdout}', root: root, tree: tree),
    ))!;
  });

  test('each crate: what native_crates.py keys it by', () {
    final List<String> crates = <String>[
      for (final Object? c
          in (jsonDecode(File('../native/crates.json').readAsStringSync())
                  as Map<String, Object?>)['crates']!
              as List<Object?>)
        (c! as Map<String, Object?>)['name']! as String,
    ];
    expect(crates, contains('fushi_compute'));
    final DerivedFrom from = kDerivedFiles
        .singleWhere(
          (({RegExp path, DerivedFrom from}) d) =>
              d.path.hasMatch('native/x/prebuilt'),
        )
        .from;
    for (final String c in crates) {
      final ProcessResult r = Process.runSync('python3', <String>[
        '../tool/native_crates.py',
        'paths',
        c,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final Set<String> theirs = '${r.stdout}'
          .split('\n')
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty)
          .toSet();
      final Set<String> ours = from(i, 'native/$c/prebuilt/x.so')
          .map((String q) => q.substring(2))
          .toSet()
          .difference(<String>{
            'native/crates.json',
            'tool/native_crates.py',
            'rust-toolchain.toml',
            '.cargo',
          });
      expect(ours, theirs, reason: c);
    }
  });

  test('the bundle: every file the pubspecs name is a question', () {
    final String yaml = File('pubspec.yaml').readAsStringSync();
    final Iterable<String> named = RegExp(
      r'^\s+- (?:asset: |path: )?((?:assets|shaders)/\S+)$',
      multiLine: true,
    ).allMatches(yaml).map((RegExpMatch m) => m.group(1)!);
    expect(named.length, greaterThan(20));
    final String all = i.common;
    for (final String n in named) {
      final String path = 'fushi/${n.replaceFirst(RegExp(r'/$'), '')}';
      final Map<String, String> files = <String, String>{
        for (final MapEntry<String, String> e in i.content.files.entries)
          if (e.key != path && !e.key.startsWith('$path/')) e.key: e.value,
      };
      final Map<String, String> dirs = <String, String>{
        for (final MapEntry<String, String> e in i.content.dirs.entries)
          if (e.key != path) e.key: e.value,
      };
      expect(
        i
            .on(CheckoutContent(root: '', tree: '', files: files, dirs: dirs))
            .common,
        isNot(all),
        reason: n,
      );
    }
  });

  test('the bundle: what flutter_tools puts there', () {
    final Directory tmp = Directory.systemTemp.createTempSync('suite_bundle_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final String root = i.content.root;
    final ProducedBundle theirs =
        produceBundles(tmp, <({String project, String packageConfig})>[
          (
            project: '$root/fushi',
            packageConfig: '$root/.dart_tool/package_config.json',
          ),
        ]).single;
    expect(theirs.exit, 0);
    expect(i.bundleOf('fushi').files.length, greaterThan(100));
    expect(bundleDifferences(i, root, 'fushi', theirs), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the bundle: a file that comes to one the pubspecs name is one', () {
    // The tree with [path] in it, with the directory it is in.
    SuiteInputs plus(String path) => i.on(
      CheckoutContent(
        root: '/nowhere',
        tree: '',
        files: <String, String>{...i.content.files, path: '100644 new'},
        dirs: <String, String>{
          ...i.content.dirs,
          path.substring(0, path.lastIndexOf('/')): 'new',
        },
      ),
    );
    int dirs = 0;
    int alone = 0;
    for (final PlacedAsset a in i.placedAssets('fushi')) {
      final String? at = a.source;
      if (at == null) continue;
      // The files of a directory follow it, by name.
      if (a.declared.directory && a.name.isNotEmpty) continue;
      if (a.declared.directory) {
        dirs++;
        final String q =
            'a:fushi/build/unit_test_assets/${at.substring('fushi/'.length)}/new.json';
        expect(i.answer(q), '-', reason: at);
        expect(plus('$at/new.json').answer(q), isNot('-'), reason: at);
      } else if (a.declared.kind != AssetKind.font && i.content.has(at)) {
        alone++;
        final int slash = at.lastIndexOf('/');
        final String variant =
            '${at.substring(0, slash)}/3.0x${at.substring(slash)}';
        expect(
          plus(variant).answer('i:fushi'),
          isNot(i.answer('i:fushi')),
          reason: at,
        );
      }
    }
    expect(dirs, greaterThan(15));
    expect(alone, greaterThan(5));
  });

  test('strings.g.dart: what gen_i18n.dart hashes', () {
    final String gen = File('tool/gen_i18n.dart').readAsStringSync();
    final String body = gen.substring(gen.indexOf('String inputsHash('));
    final String list = body.substring(
      body.indexOf('final List<String> files'),
      body.indexOf('];'),
    );
    // Only the shared list, the source tree, and the graph of --entry, which
    // no test runs with.
    expect(
      list
          .split('\n')
          .skip(1)
          .map((String l) => l.trim())
          .where((String l) => l.isNotEmpty),
      <String>[
        '...kI18nGeneratorInputs,',
        "if (keep != null) 'tool/import_graph.dart',",
        '...sources,',
      ],
    );
  });
}
