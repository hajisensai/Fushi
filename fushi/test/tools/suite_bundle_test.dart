// tests-for-changes: fushi/test/tools/**
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_assets.dart';
import '../../tool/test_flow/suite_inputs.dart';
import '../helpers/flutter_bundle_producer.dart';
import '../helpers/suite_checkout.dart';

/// suite_assets.dart 的规则拿 flutter_tools 自己的打包类核对：同一份文件，两边各算一遍，
/// 加文件、删文件、坏登记都要一致。（真仓库那份在 suite_inputs_checkout_test.dart。）
void main() {
  const String pubspec = '''
name: fushi
flutter:
  uses-material-design: true
  assets:
    - assets/one.txt
    - assets/dir/
    - path: assets/linux/
      platforms: [linux]
    - assets/pics/a.png
    - assets/scaled_only.png
    - packages/eng/data/of_eng.txt
    - packages/eng/more/
    - packages/here/x.txt
  shaders:
    - shaders/a.frag
  fonts:
    - family: F
      fonts:
        - asset: assets/f.ttf
        - asset: packages/eng/data/g.ttf
''';
  const List<String> files = <String>[
    'fushi/assets/one.txt',
    'fushi/assets/dir/a b#c.txt',
    'fushi/assets/dir/sub/not_in.txt',
    'fushi/assets/linux/x',
    'fushi/assets/pics/a.png',
    'fushi/assets/2.0x/scaled_only.png',
    'fushi/packages/here/x.txt',
    'fushi/shaders/a.frag',
    'fushi/assets/f.ttf',
    'packages/eng/lib/data/of_eng.txt',
    'packages/eng/lib/data/g.ttf',
    'packages/eng/lib/more/m.txt',
    'packages/eng/own/o.txt',
    'packages/eng/own/deep/no.txt',
  ];

  // What one tree has more or less than the one above.
  final Map<String, void Function(SuiteCheckout c)> states =
      <String, void Function(SuiteCheckout c)>{
        'as it is': (SuiteCheckout c) {},
        for (final String added in <String>[
          'fushi/assets/dir/new.txt',
          'fushi/assets/dir/3.0x/a b#c.txt',
          'fushi/assets/dir/3.0x/of_nothing.txt',
          'fushi/assets/3.0x/one.txt',
          'fushi/assets/pics/2x/a.png',
          'fushi/assets/pics/img1.5x/a.png',
          'fushi/assets/pics/x/a.png',
          'fushi/assets/pics/3.0x/b.png',
          'fushi/assets/3.0x/f.ttf',
          'fushi/assets/scaled_only.png',
          'fushi/shaders/2.0x/a.frag',
          'fushi/assets/nobody/names.txt',
          'fushi/packages/eng/data/of_eng.txt',
          'fushi/packages/eng/more/in_app.txt',
          'packages/eng/lib/more/n.txt',
          'packages/eng/lib/more/2.0x/m.txt',
          'packages/eng/lib/data/2.0x/of_eng.txt',
          'packages/eng/own/p.txt',
          'packages/eng/own/4x/o.txt',
          'packages/eng/data/of_eng.txt',
        ])
          'added $added': (SuiteCheckout c) => c.write(added, '1'),
        for (final String gone in files)
          'without $gone': (SuiteCheckout c) => c.delete(gone),
      };

  test('what is in the bundle: as flutter_tools has it', () async {
    final Directory tmp = Directory(
      Directory.systemTemp
          .createTempSync('suite_bundle_')
          .resolveSymbolicLinksSync(),
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    final List<SuiteCheckout> all = <SuiteCheckout>[];
    for (final void Function(SuiteCheckout c) edit in states.values) {
      final SuiteCheckout c = SuiteCheckout(
        Directory('${tmp.path}/${all.length}')..createSync(),
      );
      c.write('fushi/pubspec.yaml', pubspec);
      c.write(
        'packages/eng/pubspec.yaml',
        'name: eng\nflutter:\n  assets: [own/]\n  licenses: [L2]\n',
      );
      c.write('packages/eng/L2', '1');
      for (final String f in files) {
        c.write(f, '1');
      }
      edit(c);
      all.add(c);
    }
    final List<ProducedBundle> theirs =
        produceBundles(tmp, <({String project, String packageConfig})>[
          for (final SuiteCheckout c in all)
            (
              project: '${c.path}/fushi',
              packageConfig: '${c.path}/.dart_tool/package_config.json',
            ),
        ]);
    final Set<String> digests = <String>{};
    final List<String> differ = <String>[];
    int failed = 0;
    int staleChecked = 0;
    final List<int> baseManifestBytes = theirs.first.manifestBytes!;
    for (int n = 0; n < all.length; n++) {
      final String state = states.keys.elementAt(n);
      final SuiteInputs i = await all[n].inputs();
      final bool ours = <PlacedAsset>[
        ...i.placedAssets('fushi'),
        ...i.placedAssets('packages/eng'),
      ].every((PlacedAsset a) => a.usable);
      if (ours != (theirs[n].exit == 0)) {
        differ.add('$state: ours $ours, the tool ends ${theirs[n].exit}');
      }
      if (theirs[n].exit != 0) {
        failed++;
        // It fails every suite: that is in the key.
        digests.add(i.common);
        continue;
      }
      differ.addAll(
        bundleDifferences(
          i,
          all[n].path,
          'fushi',
          theirs[n],
        ).map((String d) => '$state: $d'),
      );
      expect(
        theirs[n].entries.keys,
        containsAll(
          sdkAssets(material: true).where((String a) => a.contains('/')),
        ),
      );
      // Every valid deletion of a bundled asset makes the pre-deletion
      // flutter_tools AssetManifest.bin stale on disk.
      if (state.startsWith('without ') &&
          i.bundleOf('fushi').manifest.length < theirs.first.manifest.length) {
        staleChecked++;
        all[n].writeBytes(
          'fushi/build/unit_test_assets/AssetManifest.bin',
          baseManifestBytes,
        );
        if (checkoutBundleMismatch(i, 'fushi') == null) {
          differ.add('$state: stale AssetManifest.bin was not detected');
        }
      }
    }
    expect(differ, isEmpty);
    expect(staleChecked, greaterThanOrEqualTo(4));
    expect(failed, greaterThan(5));
    // One key for all that fail would be none.
    expect(digests, hasLength(failed));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('duplicate asset names: as flutter_tools has it', () async {
    final Directory tmp = Directory(
      Directory.systemTemp
          .createTempSync('suite_bundle_dup_')
          .resolveSymbolicLinksSync(),
    );
    addTearDown(() => tmp.deleteSync(recursive: true));

    final List<
      ({
        String name,
        String appPubspec,
        String engPubspec,
        Map<String, String> files,
      })
    >
    cases =
        <
          ({
            String name,
            String appPubspec,
            String engPubspec,
            Map<String, String> files,
          })
        >[
          (
            name: 'app local vs dep',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: 'name: eng\nflutter:\n  assets: [own/]\n',
            files: <String, String>{
              'fushi/packages/eng/own/o.txt': 'from-app',
              'packages/eng/own/o.txt': 'from-eng',
            },
          ),
          (
            name: 'app package lib vs dep',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: 'name: eng\nflutter:\n  assets: [own/]\n',
            files: <String, String>{
              'packages/eng/lib/own/o.txt': 'from-eng-lib',
              'packages/eng/own/o.txt': 'from-eng',
            },
          ),
          (
            name: 'variants: dep adds 2.0x',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: 'name: eng\nflutter:\n  assets: [own/]\n',
            files: <String, String>{
              'fushi/packages/eng/own/o.txt': 'from-app',
              'packages/eng/own/o.txt': 'from-eng',
              'packages/eng/own/2.0x/o.txt': 'from-eng-2x',
            },
          ),
          (
            name: 'variants: app has 2.0x',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: 'name: eng\nflutter:\n  assets: [own/]\n',
            files: <String, String>{
              'fushi/packages/eng/own/o.txt': 'from-app',
              'fushi/packages/eng/own/2.0x/o.txt': 'from-app-2x',
              'packages/eng/own/o.txt': 'from-eng',
            },
          ),
          (
            name: 'variants: both have 2.0x',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: 'name: eng\nflutter:\n  assets: [own/]\n',
            files: <String, String>{
              'fushi/packages/eng/own/o.txt': 'from-app',
              'fushi/packages/eng/own/2.0x/o.txt': 'from-app-2x',
              'packages/eng/own/o.txt': 'from-eng',
              'packages/eng/own/2.0x/o.txt': 'from-eng-2x',
            },
          ),
          (
            name: 'fonts and shaders',
            appPubspec: '''
name: fushi
flutter:
  assets:
    - assets/f.ttf
  shaders:
    - packages/eng/own/s.frag
  fonts:
    - family: F
      fonts:
        - asset: assets/f.ttf
        - asset: packages/eng/own/g.ttf
''',
            engPubspec: '''
name: eng
flutter:
  shaders:
    - own/s.frag
  fonts:
    - family: G
      fonts:
        - asset: own/g.ttf
''',
            files: <String, String>{
              'fushi/assets/f.ttf': 'app-f',
              'fushi/assets/2.0x/f.ttf': 'app-f-2x',
              'fushi/packages/eng/own/s.frag': 'app-s',
              'packages/eng/own/s.frag': 'eng-s',
              'fushi/packages/eng/own/g.ttf': 'app-g',
              'packages/eng/own/g.ttf': 'eng-g',
            },
          ),
          (
            name: 'different transformers override',
            appPubspec:
                'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
            engPubspec: '''
name: eng
flutter:
  assets:
    - path: own/o.txt
      transformers:
        - package: eng
''',
            files: <String, String>{
              'fushi/packages/eng/own/o.txt': 'from-app',
              'packages/eng/own/o.txt': 'from-eng',
            },
          ),
        ];

    final List<SuiteCheckout> all = <SuiteCheckout>[];
    for (int idx = 0; idx < cases.length; idx++) {
      final SuiteCheckout c = SuiteCheckout(
        Directory('${tmp.path}/$idx')..createSync(),
      );
      c.write('fushi/pubspec.yaml', cases[idx].appPubspec);
      c.write('packages/eng/pubspec.yaml', cases[idx].engPubspec);
      cases[idx].files.forEach(c.write);
      all.add(c);
    }
    final List<ProducedBundle> theirs =
        produceBundles(tmp, <({String project, String packageConfig})>[
          for (final SuiteCheckout c in all)
            (
              project: '${c.path}/fushi',
              packageConfig: '${c.path}/.dart_tool/package_config.json',
            ),
        ]);
    final List<String> differ = <String>[];
    for (int idx = 0; idx < cases.length; idx++) {
      final String label = cases[idx].name;
      expect(theirs[idx].exit, 0, reason: label);
      final SuiteInputs i = await all[idx].inputs();
      differ.addAll(
        bundleDifferences(
          i,
          all[idx].path,
          'fushi',
          theirs[idx],
        ).map((String d) => '$label: $d'),
      );
    }
    expect(differ, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
