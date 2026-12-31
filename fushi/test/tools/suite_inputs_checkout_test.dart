// tests-for-changes: **
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_inputs.dart';

/// The rules of suite_inputs.dart that say again what somebody else decides
/// (what a library is built from, what a bundle needs, what the translations
/// are made of), held to the ones who decide it, on this very checkout.
void main() {
  late SuiteInputs i;
  setUpAll(() async {
    final String root = Directory.current.parent.path.replaceAll(r'\', '/');
    final ProcessResult t = Process.runSync('git', <String>[
      'ls-files',
      '-s',
      '-z',
    ], workingDirectory: root);
    // The index as a tree listing: what is checked needs no more.
    final List<String> files = '${t.stdout}'
        .split('\x00')
        .where((String l) => l.isNotEmpty)
        .toList();
    final Map<String, String> dirs = <String, String>{'.': '.'};
    final Map<String, String> blobs = <String, String>{};
    for (final String l in files) {
      final int tab = l.indexOf('\t');
      final List<String> head = l.substring(0, tab).split(' ');
      final String path = l.substring(tab + 1);
      blobs[path] = '${head[0]} ${head[1]}';
      for (
        int s = path.lastIndexOf('/');
        s > 0 && dirs[path.substring(0, s)] == null;
        s = path.lastIndexOf('/', s - 1)
      ) {
        dirs[path.substring(0, s)] = path.substring(0, s);
      }
    }
    i = (await SuiteInputs.of(
      CheckoutContent(root: root, tree: '.', files: blobs, dirs: dirs),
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
