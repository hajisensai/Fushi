import 'package:test/test.dart';

import '../../tool/test_flow/suite_assets.dart';

/// 资产包规则单元测试（suite_assets.dart）：同名资产与 flutter_tools 一致采用
/// 先到先得（first-wins，除非 transformers 配置不同）。
void main() {
  BundleRules rulesFor(
    Set<String> files, {
    Map<String, String> libs = const <String, String>{
      'eng': 'packages/eng/lib',
    },
  }) {
    final Set<String> dirs = <String>{};
    final Map<String, Set<String>> entries = <String, Set<String>>{};
    for (final String f in files) {
      String at = f;
      while (at.contains('/')) {
        final int slash = at.lastIndexOf('/');
        final String dir = at.substring(0, slash);
        dirs.add(dir);
        (entries[dir] ??= <String>{}).add(at.substring(slash + 1));
        at = dir;
      }
    }
    return BundleRules(
      isFile: files.contains,
      isDirectory: dirs.contains,
      namesIn: (String dir) => (entries[dir]?.toList() ?? <String>[])..sort(),
      libOf: (String pkg) => libs[pkg],
      isOutside: (String pkg) => !libs.containsKey(pkg),
    );
  }

  test('a directory is looked through for variants once, however many files '
      'of it a pubspec names', () {
    final Set<String> files = <String>{
      for (int i = 0; i < 40; i++) 'fushi/assets/$i.png',
      'fushi/assets/2.0x/7.png',
      'fushi/assets/notes/7.png',
    };
    final BundleRules real = rulesFor(files);
    final Map<String, int> asked = <String, int>{};
    final BundleRules counted = BundleRules(
      isFile: real.isFile,
      isDirectory: real.isDirectory,
      namesIn: (String dir) {
        asked[dir] = (asked[dir] ?? 0) + 1;
        return real.namesIn(dir);
      },
      libOf: real.libOf,
      isOutside: real.isOutside,
    );
    final List<PlacedAsset> placed = counted.place(
      'fushi',
      DeclaredAssets(
        assets: <DeclaredAsset>[
          DeclaredAsset(Uri.parse('assets/'), AssetKind.asset),
        ],
      ),
    );
    expect(placed, hasLength(41));
    expect(
      placed.singleWhere((PlacedAsset p) => p.name == 'assets/7.png').variants,
      <String, String>{
        'assets/7.png': 'fushi/assets/7.png',
        'assets/2.0x/7.png': 'fushi/assets/2.0x/7.png',
      },
    );
    // Once for its files, once for its variants.
    expect(asked['fushi/assets'], 2);
  });

  group('PlannedBundle duplicate asset names', () {
    test('first entry wins for the same bundle name', () {
      const String key = 'packages/eng/own/o.txt';
      final DeclaredAsset appDecl = DeclaredAsset(
        Uri.parse(key),
        AssetKind.asset,
      );
      final DeclaredAsset depDecl = DeclaredAsset(
        Uri.parse('own/o.txt'),
        AssetKind.asset,
      );

      final PlannedBundle bundle = PlannedBundle(<PlacedAsset>[
        PlacedAsset(
          appDecl,
          name: key,
          source: 'fushi/$key',
          variants: const <String, String>{key: 'fushi/packages/eng/own/o.txt'},
        ),
        PlacedAsset(
          depDecl,
          name: key,
          source: 'packages/eng/own/o.txt',
          variants: const <String, String>{key: 'packages/eng/own/o.txt'},
        ),
      ]);

      expect(bundle.files[key], 'fushi/packages/eng/own/o.txt');
      expect(bundle.manifest[key], const <String>[key]);
      expect(bundle.names['packages/eng/own'], const <String>{'o.txt'});
    });

    test(
      'app asset beats dependency asset via BundleRules (local and package lib)',
      () {
        final DeclaredAssets app = DeclaredAssets.parse('''
name: fushi
flutter:
  assets:
    - packages/eng/own/o.txt
''');
        final DeclaredAssets eng = DeclaredAssets.parse('''
name: eng
flutter:
  assets:
    - own/
''');

        // Case 1: app has local fushi/packages/eng/own/o.txt
        final BundleRules localRules = rulesFor(<String>{
          'fushi/packages/eng/own/o.txt',
          'packages/eng/own/o.txt',
        });
        final PlannedBundle localBundle = PlannedBundle(<PlacedAsset>[
          ...localRules.place('fushi', app),
          ...localRules.place('packages/eng', eng, dependency: 'eng'),
        ]);
        expect(
          localBundle.files['packages/eng/own/o.txt'],
          'fushi/packages/eng/own/o.txt',
        );

        // Case 2: app resolves to packages/eng/lib/own/o.txt
        final BundleRules libRules = rulesFor(<String>{
          'packages/eng/lib/own/o.txt',
          'packages/eng/own/o.txt',
        });
        final PlannedBundle libBundle = PlannedBundle(<PlacedAsset>[
          ...libRules.place('fushi', app),
          ...libRules.place('packages/eng', eng, dependency: 'eng'),
        ]);
        expect(
          libBundle.files['packages/eng/own/o.txt'],
          'packages/eng/lib/own/o.txt',
        );
      },
    );

    test('variants resolve first-wins per bundle path while manifest matches '
        'flutter_tools', () {
      final DeclaredAssets app = DeclaredAssets.parse('''
name: fushi
flutter:
  assets:
    - packages/eng/own/o.txt
''');
      final DeclaredAssets eng = DeclaredAssets.parse('''
name: eng
flutter:
  assets:
    - own/
''');

      // Both have 1x and 2.0x: app wins both.
      final BundleRules both = rulesFor(<String>{
        'fushi/packages/eng/own/o.txt',
        'fushi/packages/eng/own/2.0x/o.txt',
        'packages/eng/own/o.txt',
        'packages/eng/own/2.0x/o.txt',
      });
      final PlannedBundle bothBundle = PlannedBundle(<PlacedAsset>[
        ...both.place('fushi', app),
        ...both.place('packages/eng', eng, dependency: 'eng'),
      ]);
      expect(
        bothBundle.files['packages/eng/own/o.txt'],
        'fushi/packages/eng/own/o.txt',
      );
      expect(
        bothBundle.files['packages/eng/own/2.0x/o.txt'],
        'fushi/packages/eng/own/2.0x/o.txt',
      );

      // App has only 1x, dep has 1x + 2.0x: 1x from app, 2.0x from dep.
      final BundleRules dep2x = rulesFor(<String>{
        'fushi/packages/eng/own/o.txt',
        'packages/eng/own/o.txt',
        'packages/eng/own/2.0x/o.txt',
      });
      final PlannedBundle dep2xBundle = PlannedBundle(<PlacedAsset>[
        ...dep2x.place('fushi', app),
        ...dep2x.place('packages/eng', eng, dependency: 'eng'),
      ]);
      expect(
        dep2xBundle.files['packages/eng/own/o.txt'],
        'fushi/packages/eng/own/o.txt',
      );
      expect(
        dep2xBundle.files['packages/eng/own/2.0x/o.txt'],
        'packages/eng/own/2.0x/o.txt',
      );
      expect(
        dep2xBundle.manifest['packages/eng/own/o.txt'],
        unorderedEquals(<String>[
          'packages/eng/own/o.txt',
          'packages/eng/own/2.0x/o.txt',
        ]),
      );

      // App has 1x + 2.0x, dep has only 1x: both from app; manifest keeps
      // later entry per flutter_tools _createAssetManifest.
      final BundleRules app2x = rulesFor(<String>{
        'fushi/packages/eng/own/o.txt',
        'fushi/packages/eng/own/2.0x/o.txt',
        'packages/eng/own/o.txt',
      });
      final PlannedBundle app2xBundle = PlannedBundle(<PlacedAsset>[
        ...app2x.place('fushi', app),
        ...app2x.place('packages/eng', eng, dependency: 'eng'),
      ]);
      expect(
        app2xBundle.files['packages/eng/own/o.txt'],
        'fushi/packages/eng/own/o.txt',
      );
      expect(
        app2xBundle.files['packages/eng/own/2.0x/o.txt'],
        'fushi/packages/eng/own/2.0x/o.txt',
      );
      expect(app2xBundle.manifest['packages/eng/own/o.txt'], const <String>[
        'packages/eng/own/o.txt',
      ]);

      // App resolves to package lib with only 2.0x (no 1x file there), dep has
      // 1x + 2.0x: 2.0x wins from app's package lib, 1x comes from dep.
      final BundleRules app2xOnly = rulesFor(<String>{
        'packages/eng/lib/own/2.0x/o.txt',
        'packages/eng/own/o.txt',
        'packages/eng/own/2.0x/o.txt',
      });
      final PlannedBundle app2xOnlyBundle = PlannedBundle(<PlacedAsset>[
        ...app2xOnly.place('fushi', app),
        ...app2xOnly.place('packages/eng', eng, dependency: 'eng'),
      ]);
      expect(
        app2xOnlyBundle.files['packages/eng/own/o.txt'],
        'packages/eng/own/o.txt',
      );
      expect(
        app2xOnlyBundle.files['packages/eng/own/2.0x/o.txt'],
        'packages/eng/lib/own/2.0x/o.txt',
      );
    });

    test('fonts and shaders also follow first-wins', () {
      final DeclaredAssets app = DeclaredAssets.parse('''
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
''');
      final DeclaredAssets eng = DeclaredAssets.parse('''
name: eng
flutter:
  shaders:
    - own/s.frag
  fonts:
    - family: G
      fonts:
        - asset: own/g.ttf
''');
      final BundleRules rules = rulesFor(<String>{
        'fushi/assets/f.ttf',
        'fushi/assets/2.0x/f.ttf',
        'fushi/packages/eng/own/s.frag',
        'packages/eng/own/s.frag',
        'fushi/packages/eng/own/g.ttf',
        'packages/eng/own/g.ttf',
      });
      final PlannedBundle bundle = PlannedBundle(<PlacedAsset>[
        ...rules.place('fushi', app),
        ...rules.place('packages/eng', eng, dependency: 'eng'),
      ]);

      expect(
        bundle.files['packages/eng/own/s.frag'],
        'fushi/packages/eng/own/s.frag',
      );
      expect(
        bundle.files['packages/eng/own/g.ttf'],
        'fushi/packages/eng/own/g.ttf',
      );
      expect(bundle.files['assets/f.ttf'], 'fushi/assets/f.ttf');
      expect(bundle.files['assets/2.0x/f.ttf'], 'fushi/assets/2.0x/f.ttf');
      // Same-pubspec fonts entry overrides manifest entry as in flutter_tools.
      expect(bundle.manifest['assets/f.ttf'], const <String>['assets/f.ttf']);
    });

    test('transformers: identical chain keeps first, different chain overrides '
        '(flutter_tools _setIfConfigurationChanged)', () {
      final DeclaredAssets appPlain = DeclaredAssets.parse('''
name: fushi
flutter:
  assets:
    - packages/eng/own/o.txt
''');
      final DeclaredAssets appTransformed = DeclaredAssets.parse('''
name: fushi
flutter:
  assets:
    - path: packages/eng/own/o.txt
      transformers:
        - package: eng
          args: [--flag]
''');
      final DeclaredAssets engSame = DeclaredAssets.parse('''
name: eng
flutter:
  assets:
    - path: own/o.txt
      transformers:
        - package: eng
          args: [--flag]
''');
      final DeclaredAssets engDifferentArgs = DeclaredAssets.parse('''
name: eng
flutter:
  assets:
    - path: own/o.txt
      transformers:
        - package: eng
          args: [--other]
''');
      final BundleRules rules = rulesFor(<String>{
        'fushi/packages/eng/own/o.txt',
        'packages/eng/own/o.txt',
      });

      // Same non-empty transformers -> first wins.
      final PlannedBundle same = PlannedBundle(<PlacedAsset>[
        ...rules.place('fushi', appTransformed),
        ...rules.place('packages/eng', engSame, dependency: 'eng'),
      ]);
      expect(
        same.files['packages/eng/own/o.txt'],
        'fushi/packages/eng/own/o.txt',
      );

      // Plain vs transformed -> different configuration, later overrides.
      final PlannedBundle plainVsTransformed = PlannedBundle(<PlacedAsset>[
        ...rules.place('fushi', appPlain),
        ...rules.place('packages/eng', engSame, dependency: 'eng'),
      ]);
      expect(
        plainVsTransformed.files['packages/eng/own/o.txt'],
        'packages/eng/own/o.txt',
      );

      // Different transformer args -> later overrides.
      final PlannedBundle diffArgs = PlannedBundle(<PlacedAsset>[
        ...rules.place('fushi', appTransformed),
        ...rules.place('packages/eng', engDifferentArgs, dependency: 'eng'),
      ]);
      expect(
        diffArgs.files['packages/eng/own/o.txt'],
        'packages/eng/own/o.txt',
      );
    });
  });
}
