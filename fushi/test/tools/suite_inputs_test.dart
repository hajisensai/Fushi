// tests-for-changes: fushi/test/tools/**
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/test_flow/dart_directives.dart';
import '../../tool/test_flow/suite_inputs.dart';
import '../../tool/test_flow/suite_reads.dart';
import '../../tool/tests_for_changes.dart' show relativeImportClosure;
import '../helpers/suite_checkout.dart';

/// 每问一次指纹都要读一遍检出的 git 索引，合在一个文件里要三分钟。
enum SuiteInputsPart {
  /// 编进套件的东西。
  compiled,

  /// 套件跑的时候看过的文件、目录与资产包。
  looks,

  /// 看过却不在的、自己做出来的、git 列出来的。
  made,
}

/// 编进套件的东西。
void main() => suiteInputsTests(SuiteInputsPart.compiled);

/// 一份测试的绿结果依赖哪些输入（suite_inputs.dart）：编译进去的、运行时看过的。
/// 漏一个就是假绿，所以每类输入各改一次，看答案变不变；无关改动不许变。
void suiteInputsTests(SuiteInputsPart part) {
  late Directory tmp;
  late SuiteCheckout c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('suite_inputs_test_');
    c = SuiteCheckout(tmp);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  if (part == SuiteInputsPart.compiled) {
    group('compiled', () {
      Future<String> key([String suite = 'test/a_test.dart']) async {
        final SuiteInputs i = await c.inputs();
        return '${i.compiled(i.rootsOf('fushi', suite))} ${i.common}';
      }

      Future<void> changes(
        void Function() edit, {
        bool changed = true,
        String suite = 'test/a_test.dart',
      }) async {
        final String before = await key(suite);
        edit();
        expect(await key(suite), changed ? isNot(before) : before);
      }

      test(
        'the suite, a dependency of a dependency, the configuration',
        () async {
          await changes(() => c.write('fushi/test/a_test.dart', '// other\n'));
          await changes(
            () => c.write(
              'packages/eng/lib/src/deep.dart',
              'const int deep = 2;',
            ),
            suite: 'test/a_test.dart',
            changed: false, // a_test no longer imports it
          );
          c.write('fushi/test/a_test.dart', "import 'package:eng/eng.dart';\n");
          await changes(
            () => c.write(
              'packages/eng/lib/src/deep.dart',
              'const int deep = 3;',
            ),
          );
          await changes(() => c.write('fushi/test/helper.dart', '// edited'));
        },
      );

      test(
        'a branch of a conditional import this platform does not take',
        () async {
          c.write('fushi/test/web.dart', '1');
          c.write(
            'fushi/test/a_test.dart',
            "import 'helper.dart' if (dart.library.js_interop) 'web.dart';\n",
          );
          await changes(() => c.write('fushi/test/web.dart', '2'));
        },
      );

      test('a part, and an edit inside an import cycle', () async {
        c.write('fushi/test/p.dart', '1');
        c.write(
          'fushi/test/x.dart',
          "import 'a_test.dart';\nimport 'y.dart';\n",
        );
        c.write('fushi/test/y.dart', "import 'x.dart';\npart 'p.dart';\n");
        c.write('fushi/test/a_test.dart', "import 'x.dart';\n");
        await changes(() => c.write('fushi/test/p.dart', '2'));
      });

      test('a file that was missing appears', () async {
        c.write('fushi/test/a_test.dart', "import 'later.dart';\n");
        await changes(() => c.write('fushi/test/later.dart', '1'));
      });

      test('a configuration nearer to the suite; then only that one', () async {
        c.write('fushi/test/deep/c_test.dart', 'void main() {}\n');
        await changes(
          () =>
              c.write('fushi/test/deep/flutter_test_config.dart', '// near\n'),
          suite: 'test/deep/c_test.dart',
        );
        await changes(
          () => c.write('fushi/test/helper.dart', '// far\n'),
          suite: 'test/deep/c_test.dart',
          changed: false,
        );
      });

      test('lock file, pubspec, SDK version, patches', () async {
        await changes(() => c.write('pubspec.lock', 'packages: {}\n'));
        await changes(
          () => c.write('packages/eng/pubspec.yaml', 'name: eng\n#'),
        );
        await changes(() => c.write('fushi/.fvmrc', '{"flutter":"1"}'));
        await changes(() => c.write('ci/patches/x.patch', 'x'));
        await changes(() => c.write('fushi/dart_test.yaml', 'tags:\n'));
      });

      test('a hook of the app, and what it imports', () async {
        c.write('fushi/hook/build.dart', "import '../tool/hook_help.dart';\n");
        await changes(() => c.write('fushi/tool/hook_help.dart', '1'));
        await changes(() => c.write('fushi/tool/hook_help.dart', '2'));
      });

      test('a hook of a package nobody says the inputs of: no key', () async {
        c.write('packages/eng/hook/build.dart', '// builds native/x.c\n');
        await expectLater(
          key(),
          throwsA(
            isA<SuiteUnkeyed>().having(
              (SuiteUnkeyed u) => u.what,
              'what',
              contains('packages/eng/hook'),
            ),
          ),
        );
      });

      test('a package with a resolution of its own: its sources too', () async {
        c
          ..write('packages/alone/pubspec.yaml', 'name: alone\n')
          ..write('packages/alone/pubspec.lock', 'packages:\n')
          ..write('packages/alone/lib/alone.dart', "export 'src/in.dart';\n")
          ..write('packages/alone/lib/src/in.dart', 'const int n = 1;\n')
          ..write(
            'packages/alone/test/a_test.dart',
            "import 'package:alone/alone.dart';\n",
          );
        Future<String> of() async {
          final SuiteInputs i = await c.inputs();
          return i.compiled(i.rootsOf('packages/alone', 'test/a_test.dart'));
        }

        final String before = await of();
        c.write('packages/alone/lib/src/in.dart', 'const int n = 2;\n');
        expect(await of(), isNot(before));
      });

      // The bundle is made before any test runs: without one of these there is no
      // green suite, whatever it reads.
      // 一种资源一条用例：每看一次要开好几个 git，全放一条里在慢的机器上跑不进时限。
      group('what a pubspec names', () {
        const List<String> named = <String>[
          'fushi/assets/one.txt',
          'fushi/assets/deep/x.txt',
          'fushi/assets/2.0x/scaled.png',
          'fushi/shaders/a.frag',
          'fushi/assets/f.ttf',
          'packages/eng/lib/data/of_eng.txt',
          'packages/eng/data/own.txt',
          'packages/eng/L2',
        ];

        setUp(() {
          c.write('fushi/pubspec.yaml', '''
name: fushi
flutter:
  assets:
    - assets/one.txt
    - path: assets/deep/
      platforms: [linux]
    - assets/scaled.png
    - packages/eng/data/of_eng.txt
  shaders:
    - shaders/a.frag
  fonts:
    - family: F
      fonts:
        - asset: assets/f.ttf
''');
          c.write(
            'packages/eng/pubspec.yaml',
            'name: eng\nflutter:\n  assets: [data/own.txt]\n  licenses: [L2]\n',
          );
          for (final String f in named) {
            c.write(f, '1');
          }
        });

        for (final String f in named) {
          test('$f is gone', () => changes(() => c.delete(f)));
        }

        test(
          'a file in a declared directory or a resolution variant is gone while '
          'siblings stay',
          () async {
            c.write('fushi/assets/deep/y.txt', '2');
            await changes(() => c.delete('fushi/assets/deep/y.txt'));

            c.write('fushi/assets/2.0x/one.txt', '2x');
            await changes(() => c.delete('fushi/assets/2.0x/one.txt'));

            c.write('fushi/assets/deep/2.0x/x.txt', '2x');
            await changes(() => c.delete('fushi/assets/deep/2.0x/x.txt'));

            c.write('fushi/assets/3.0x/scaled.png', '3x');
            await changes(() => c.delete('fushi/assets/3.0x/scaled.png'));
          },
        );

        // What is in them only whoever reads it depends on; not so a shader.
        test('an asset is edited', () async {
          await changes(
            () => c.write('fushi/assets/one.txt', 'edited'),
            changed: false,
          );
        });
        test('a shader is edited, or what it may include', () async {
          await changes(() => c.write('fushi/shaders/a.frag', 'edited'));
          await changes(() => c.write('fushi/shaders/included.glsl', '1'));
        });
      });

      test('assets nobody can read off a pubspec: no key', () async {
        c.write('fushi/pubspec.yaml', 'flutter:\n  assets: [{no_path: 1}]\n');
        expect(key(), throwsA(isA<SuiteUnkeyed>()));
      });

      test('imports after an annotation that compares', () async {
        c.write('fushi/test/late.dart', '1');
        c.write(
          'fushi/test/a_test.dart',
          '@Timeout(Duration(seconds: 2 > 1 ? 30 : 60))\nlibrary;\n'
              "import 'late.dart';\nvoid main() {}\n",
        );
        await changes(() => c.write('fushi/test/late.dart', '2'));
      });

      test('a file whose imports cannot be told, itself or below: no key', () {
        for (final String text in <String>[
          "@Tags(<String>['a'\nlibrary;\nimport 'x.dart';\n",
          "import 'file:///somewhere/x.dart';\n",
          "import '../../../outside.dart';\n",
          "import 'a%62.dart';\n",
          r"import 'a\x62.dart';",
        ]) {
          c.write('fushi/test/helper.dart', text);
          expect(key(), throwsA(isA<SuiteUnkeyed>()), reason: text);
        }
      });

      test('nothing unrelated', () async {
        await changes(() {
          c.write('docs/note.md', 'y');
          c.write('fushi/lib/app.dart', 'const int app = 2;\n');
          c.write('fushi/test/b_test.dart', '// b\n');
          c.write('fushi/test/new_test.dart', '// new\n');
        }, changed: false);
      });

      test('an untracked source nobody knows the origin of: no key', () async {
        c.write('fushi/test/a_test.dart', "import 'made/x.dart';\n");
        c.write('fushi/test/made/x.dart', '1');
        expect(key(), throwsA(isA<SuiteUnkeyed>()));
      });

      test('a generated source is what it is generated from', () async {
        c.write(
          'fushi/test/a_test.dart',
          "import 'package:fushi/i18n/strings.g.dart';\n",
        );
        c.write('fushi/lib/i18n/strings.g.dart', '1');
        c.write('fushi/i18n_src/a/en.json', '{}');
        await changes(() => c.write('fushi/i18n_src/a/en.json', '{"a":"b"}'));
        await changes(
          () => c.write('fushi/lib/i18n/strings.g.dart', 'const int a = 2;'),
          changed: false,
        );
        // What it imports it does not say itself.
        c.write('fushi/lib/i18n/strings.g.dart', "import '../app.dart';\n");
        await changes(
          () => c.write('fushi/lib/app.dart', 'const int app = 9;'),
        );
      });
    });
  }

  group('observed', () {
    /// Whether a suite with these looks still holds after [edit].
    Future<bool> holds(
      SuiteReads reads,
      void Function() edit, {
      void Function()? before,
    }) async {
      before?.call();
      final SuiteInputs i = await c.inputs();
      // It ran against the bundle its tree makes.
      if (reads.looks.values.any(
        (Set<String> p) => p.any((String s) => s.contains('/unit_test_assets')),
      )) {
        reads.bundleFiles.addAll(madeBundle(i));
      }
      final SuiteObservation o = i.observe(reads);
      expect((await c.inputs()).holds(o), isTrue, reason: 'unchanged');
      edit();
      return (await c.inputs()).holds(o);
    }

    if (part == SuiteInputsPart.looks) {
      test('a file it read, or asked the size of', () async {
        for (final SuiteLook l in <SuiteLook>[
          SuiteLook.read,
          SuiteLook.asked,
        ]) {
          final SuiteReads r = suiteLooks(
            looks: <SuiteLook, List<String>>{
              l: <String>['docs/note.md'],
            },
          );
          c.write('docs/note.md', 'x');
          expect(await holds(r, () => c.write('docs/note.md', 'y')), isFalse);
        }
      });

      test('a directory it scanned: a file edited, added, removed', () async {
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.listed: <String>['fushi/assets'],
            SuiteLook.read: <String>[
              'fushi/assets/one.txt',
              'fushi/assets/two.txt',
            ],
          },
        );
        expect(
          await holds(r, () => c.write('fushi/assets/one.txt', '!')),
          false,
        );
        expect(await holds(r, () => c.write('docs/note.md', 'z')), isTrue);
        final SuiteReads names = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.listed: <String>['fushi/assets'],
          },
        );
        expect(
          await holds(names, () => c.write('fushi/assets/one.txt', '?')),
          isTrue,
          reason: 'only the names were looked at',
        );
        expect(
          await holds(names, () => c.write('fushi/assets/three.txt', '3')),
          isFalse,
        );
        expect(
          await holds(names, () => c.delete('fushi/assets/two.txt')),
          isFalse,
        );
      });

      test('a path that was not there, a directory that was', () async {
        final SuiteReads gone = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.missing: <String>['fushi/assets/none.txt'],
          },
        );
        expect(
          await holds(gone, () => c.write('fushi/assets/none.txt', '1')),
          isFalse,
        );
        final SuiteReads there = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.directory: <String>['docs'],
          },
        );
        expect(await holds(there, () => c.delete('docs/note.md')), isFalse);
      });

      test('an untracked file at a path it found missing', () async {
        final SuiteReads gone = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.missing: <String>['fushi/made/x'],
          },
        );
        expect(await holds(gone, () => c.write('fushi/made/x', '1')), isFalse);
      });

      test('a bundled asset is its source', () async {
        c.write(
          'fushi/pubspec.yaml',
          'name: fushi\nflutter:\n  assets: [assets/]\n',
        );
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.read: <String>[
              'fushi/build/unit_test_assets/assets/one.txt',
            ],
          },
        );
        expect(
          await holds(r, () => c.write('fushi/assets/one.txt', 'n')),
          false,
        );
        expect(
          await holds(r, () => c.write('fushi/assets/two.txt', 'n')),
          true,
        );
      });

      test(
        'a bundled asset declared by both app and dependency takes the app file',
        () async {
          c.write(
            'fushi/pubspec.yaml',
            'name: fushi\nflutter:\n  assets: [packages/eng/own/o.txt]\n',
          );
          c.write(
            'packages/eng/pubspec.yaml',
            'name: eng\nflutter:\n  assets: [own/]\n',
          );
          c.write('fushi/packages/eng/own/o.txt', 'from-app');
          c.write('packages/eng/own/o.txt', 'from-eng');
          final SuiteReads r = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>[
                'fushi/build/unit_test_assets/packages/eng/own/o.txt',
              ],
            },
          );
          expect(
            await holds(
              r,
              () => c.write('fushi/packages/eng/own/o.txt', 'from-app-edited'),
            ),
            isFalse,
            reason: 'app file wins in flutter_tools, so editing it invalidates',
          );
          expect(
            await holds(
              r,
              () => c.write('packages/eng/own/o.txt', 'from-eng-edited'),
            ),
            isTrue,
            reason: 'shadowed dependency file does not enter the bundle',
          );
        },
      );

      test('of the bundle: a listing, the manifest, the licenses', () async {
        c.write(
          'fushi/pubspec.yaml',
          'name: fushi\nflutter:\n  uses-material-design: true\n'
              '  assets: [assets/]\n',
        );
        Future<bool> after(SuiteLook l, String path, void Function() edit) =>
            holds(
              suiteLooks(
                looks: <SuiteLook, List<String>>{
                  l: <String>['fushi/build/unit_test_assets/$path'],
                },
              ),
              edit,
            );
        expect(
          await after(
            SuiteLook.listed,
            'assets',
            () => c.write('fushi/assets/new1.txt', '1'),
          ),
          isFalse,
        );
        expect(
          await after(
            SuiteLook.read,
            'AssetManifest.bin',
            () => c.write('fushi/assets/new2.txt', '1'),
          ),
          isFalse,
        );
        expect(
          await after(
            SuiteLook.read,
            'NOTICES.Z',
            () => c.write('packages/eng/LICENSE', '1'),
          ),
          isFalse,
        );
        expect(
          await after(
            SuiteLook.read,
            'fonts/MaterialIcons-Regular.otf',
            () => c.write('docs/note.md', 'zz'),
          ),
          isTrue,
        );
      });
    }

    if (part == SuiteInputsPart.made) {
      // What the bundle has is worked out from the tree, so what it does not have
      // is as well: `rootBundle.load` that fails is an answer a new file changes.
      group('of the bundle, not there', () {
        setUp(() {
          c.write('fushi/pubspec.yaml', '''
name: fushi
flutter:
  assets:
    - assets/
    - pics/one.png
    - packages/eng/data/
''');
          c.write(
            'packages/eng/pubspec.yaml',
            'name: eng\nflutter:\n  assets: [own/]\n',
          );
          c.write('fushi/pics/one.png', '1');
          c.write('packages/eng/lib/data/x.txt', '1');
          c.write('packages/eng/own/x.txt', '1');
        });

        Future<bool> after(String asked, String added, {SuiteLook? look}) =>
            holds(
              suiteLooks(
                looks: <SuiteLook, List<String>>{
                  look ?? SuiteLook.missing: <String>[
                    'fushi/build/unit_test_assets/$asked',
                  ],
                },
              ),
              () => c.write(added, 'new'),
            );

        test('a file comes into a directory a pubspec names', () async {
          expect(
            await after('assets/en.json', 'fushi/assets/en.json'),
            isFalse,
          );
          expect(
            await after('assets/a%20b.txt', 'fushi/assets/a b.txt'),
            false,
          );
          expect(
            await after(
              'packages/eng/data/en.json',
              'packages/eng/lib/data/en.json',
            ),
            isFalse,
          );
          expect(
            await after('packages/eng/own/en.json', 'packages/eng/own/en.json'),
            isFalse,
          );
          // Above it nothing was, either.
          expect(await after('pics/3.0x', 'fushi/pics/3.0x/one.png'), isFalse);
        });

        test('an ignored file comes there', () async {
          expect(
            await after('assets/strings.g.dart', 'fushi/assets/strings.g.dart'),
            isFalse,
          );
        });

        test('a file no pubspec puts there changes nothing', () async {
          expect(await after('assets/sub/x', 'fushi/assets/sub/x'), isTrue);
          expect(await after('pics/two.png', 'fushi/pics/two.png'), isTrue);
          expect(await after('assets/none.txt', 'docs/none.txt'), isTrue);
        });

        test('a variant of a file named alone, for who read the manifest or '
            'listed the directory', () async {
          for (final (SuiteLook l, String p) in <(SuiteLook, String)>[
            (SuiteLook.read, 'AssetManifest.bin'),
            (SuiteLook.listed, 'pics'),
          ]) {
            expect(await after(p, 'fushi/pics/3.0x/one.png', look: l), isFalse);
            expect(
              await holds(
                suiteLooks(
                  looks: <SuiteLook, List<String>>{
                    l: <String>['fushi/build/unit_test_assets/$p'],
                  },
                ),
                () => c.delete('fushi/pics/3.0x/one.png'),
              ),
              isFalse,
            );
            expect(
              await after(p, 'fushi/pics/3.0x/two.png', look: l),
              isTrue,
              reason: 'of no file named',
            );
            c.delete('fushi/pics/3.0x/two.png');
          }
        });

        test(
          'something that is there: the record is not of this tree',
          () async {
            final SuiteInputs i = await c.inputs();
            for (final String a in <String>[
              'assets/one.txt',
              'AssetManifest.bin',
            ]) {
              expect(
                () => i.observe(
                  suiteLooks(
                    looks: <SuiteLook, List<String>>{
                      SuiteLook.missing: <String>[
                        'fushi/build/unit_test_assets/$a',
                      ],
                    },
                  ),
                ),
                throwsA(isA<SuiteUnkeyed>()),
                reason: a,
              );
            }
          },
        );

        test('stale AssetManifest.bin on disk after deleting an asset refuses to '
            'record a green observation', () async {
          c.write('fushi/pubspec.yaml', '''
name: fushi
flutter:
  assets:
    - assets/
    - pics/one.png
    - packages/eng/data/
  fonts:
    - family: F
      fonts:
        - asset: fonts/f.ttf
''');
          c.write(
            'packages/eng/pubspec.yaml',
            'name: eng\nflutter:\n  assets: [own/]\n  fonts:\n'
                '    - family: EngF\n      fonts:\n        - asset: fonts/g.ttf\n',
          );
          c.write('fushi/pics/2.0x/one.png', '2x');
          c.write('fushi/fonts/f.ttf', 'font');
          c.write('packages/eng/lib/data/y.txt', 'y');
          c.write('packages/eng/own/p.txt', 'p');
          c.write('packages/eng/fonts/g.ttf', 'font');

          final Map<String, List<String>> fullManifest = <String, List<String>>{
            'assets/one.txt': <String>['assets/one.txt'],
            'assets/two.txt': <String>['assets/two.txt'],
            'pics/one.png': <String>['pics/one.png', 'pics/2.0x/one.png'],
            'packages/eng/data/x.txt': <String>['packages/eng/data/x.txt'],
            'packages/eng/data/y.txt': <String>['packages/eng/data/y.txt'],
            'fonts/f.ttf': <String>['fonts/f.ttf'],
            'packages/eng/own/x.txt': <String>['packages/eng/own/x.txt'],
            'packages/eng/own/p.txt': <String>['packages/eng/own/p.txt'],
            'packages/eng/fonts/g.ttf': <String>['packages/eng/fonts/g.ttf'],
          };
          const String fullFonts =
              '[{"family":"F","fonts":[{"asset":"fonts/f.ttf"}]},'
              '{"family":"packages/eng/EngF","fonts":[{"asset":"packages/eng/fonts/g.ttf"}]}]';
          c.writeAssetManifest(fullManifest);
          c.write('fushi/build/unit_test_assets/FontManifest.json', fullFonts);

          // As recorded where it ran: the disk, as it is when asked.
          SuiteReads ran(SuiteReads r) =>
              r..bundleFiles.addAll(c.bundleOnDisk());

          final SuiteReads readManifest = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>[
                'fushi/build/unit_test_assets/AssetManifest.bin',
              ],
            },
          );
          final SuiteReads readFonts = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>[
                'fushi/build/unit_test_assets/FontManifest.json',
              ],
            },
          );
          final SuiteReads listAssets = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.listed: <String>['fushi/build/unit_test_assets/assets'],
            },
          );
          final SuiteReads unrelated = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>['docs/note.md'],
            },
          );

          // Matches disk before any deletion: observing succeeds.
          final SuiteInputs fresh = await c.inputs();
          expect(fresh.observe(ran(readManifest)).questions, <String>[
            'i:fushi',
          ]);
          expect(fresh.observe(ran(readFonts)).questions, isEmpty);
          expect(fresh.observe(ran(listAssets)).questions, <String>[
            'a:fushi/build/unit_test_assets/assets',
          ]);

          // Deleting a file in a declared directory, a variant, a package asset
          // directory file, or a dependency's own asset directory file leaves
          // flutter_tools's old AssetManifest.bin on disk: refuse to record.
          for (final String deleted in <String>[
            'fushi/assets/two.txt',
            'fushi/pics/2.0x/one.png',
            'packages/eng/lib/data/y.txt',
            'packages/eng/own/p.txt',
          ]) {
            final String saved = File('${c.path}/$deleted').readAsStringSync();
            c.delete(deleted);
            final SuiteInputs stale = await c.inputs();
            expect(
              () => stale.observe(ran(readManifest)),
              throwsA(isA<SuiteUnkeyed>()),
              reason: 'read AssetManifest.bin after deleting $deleted',
            );
            expect(
              () => stale.observe(ran(listAssets)),
              throwsA(isA<SuiteUnkeyed>()),
              reason: 'list unit_test_assets/assets after deleting $deleted',
            );
            // A suite that never looked at the bundle is unaffected.
            expect(stale.observe(ran(unrelated)).questions, <String>[
              'b:docs/note.md',
            ]);
            c.write(deleted, saved);
          }

          // Removing a font from a dependency pubspec leaves both
          // AssetManifest.bin and FontManifest.json stale on disk.
          c.write(
            'packages/eng/pubspec.yaml',
            'name: eng\nflutter:\n  assets: [own/]\n',
          );
          final SuiteInputs staleFonts = await c.inputs();
          expect(
            () => staleFonts.observe(ran(readManifest)),
            throwsA(isA<SuiteUnkeyed>()),
            reason: 'read AssetManifest.bin after removing dependency font',
          );
          expect(
            () => staleFonts.observe(ran(readFonts)),
            throwsA(isA<SuiteUnkeyed>()),
            reason: 'read FontManifest.json after removing dependency font',
          );

          // Outside-package assets/fonts in manifests do not cause false
          // rejections, while corrupt manifests and whole-run helpers fail
          // closed.
          c.write(
            '.dart_tool/package_config.json',
            jsonEncode(<String, Object?>{
              'configVersion': 2,
              'packages': <Object?>[
                <String, String>{
                  'name': 'fushi',
                  'rootUri': '../fushi',
                  'packageUri': 'lib/',
                },
                <String, String>{
                  'name': 'eng',
                  'rootUri': '../packages/eng',
                  'packageUri': 'lib/',
                },
                <String, String>{
                  'name': 'cupertino_icons',
                  'rootUri': 'file:///pub-cache/cupertino_icons',
                  'packageUri': 'lib/',
                },
              ],
            }),
          );
          final Map<String, List<String>> withOutside = <String, List<String>>{
            for (final MapEntry<String, List<String>> e in fullManifest.entries)
              if (e.key != 'packages/eng/fonts/g.ttf') e.key: e.value,
            'packages/cupertino_icons/assets/CupertinoIcons.ttf': <String>[
              'packages/cupertino_icons/assets/CupertinoIcons.ttf',
            ],
          };
          c.writeAssetManifest(withOutside);
          c.write(
            'fushi/build/unit_test_assets/FontManifest.json',
            '[{"family":"F","fonts":[{"asset":"fonts/f.ttf"}]},'
                '{"family":"packages/cupertino_icons/CupertinoIcons",'
                '"fonts":[{"asset":"packages/cupertino_icons/assets/CupertinoIcons.ttf"}]}]',
          );
          final SuiteInputs okWithOutside = await c.inputs();
          expect(checkoutHasUnitTestBundle(c.path, 'fushi'), isTrue);
          expect(checkoutBundleMismatch(okWithOutside, 'fushi'), isNull);
          expect(okWithOutside.observe(ran(readManifest)).questions, <String>[
            'i:fushi',
          ]);
          expect(okWithOutside.observe(ran(readFonts)).questions, isEmpty);

          // What a record says is what the bundle was where it ran, on whatever
          // machine: this disk is never asked instead.
          const String fontsLine =
              '[{"family":"F","fonts":'
              '[{"asset":"fonts/f.ttf"}]}]';
          SuiteReads recorded(
            Map<String, List<String>>? manifest,
          ) => parseSuiteReads(
            'P\t1\tfushi/build/unit_test_assets/AssetManifest.bin\n'
            'L\tsuite.reads\n'
            'R\t1\n'
            'B\tfushi\tAssetManifest.bin\t'
            '${manifest == null ? '-' : base64.encode(encodeTestAssetManifestBin(manifest))}\n'
            'B\tfushi\tFontManifest.json\t'
            '${base64.encode(utf8.encode(fontsLine))}\n',
          ).single;
          final Matcher stale = throwsA(
            isA<SuiteUnkeyed>().having(
              (SuiteUnkeyed u) => u.kind,
              'kind',
              kSuiteUnkeyedStaleBundle,
            ),
          );
          // An older bundle there, a right one here.
          expect(checkoutBundleMismatch(okWithOutside, 'fushi'), isNull);
          expect(() => okWithOutside.observe(recorded(fullManifest)), stale);
          // The other way round.
          c.writeAssetManifest(fullManifest);
          expect(checkoutBundleMismatch(okWithOutside, 'fushi'), isNotNull);
          expect(
            okWithOutside.observe(recorded(withOutside)).questions,
            <String>['i:fushi'],
          );
          // Not there, or two that disagree.
          expect(() => okWithOutside.observe(recorded(null)), stale);
          expect(
            () => okWithOutside.observe(
              recorded(withOutside)..addAll(recorded(fullManifest)),
            ),
            stale,
          );
        });

        test('a green of this machine goes by the bundle on this disk, one of '
            'another machine never', () async {
          c.write(
            'fushi/pubspec.yaml',
            'name: fushi\nflutter:\n  assets: [assets/]\n',
          );
          c.write('packages/eng/pubspec.yaml', 'name: eng\n');
          Future<String?> why({
            required bool ranHere,
            bool recordedStale = false,
            String? package = 'fushi',
            String? root,
          }) => greenBundleProblem(
            root: c.path,
            package: package,
            ranHere: ranHere,
            recordedStale: recordedStale,
            inputs: () async => SuiteInputs.openCheckout(
              root ?? c.path,
              (await c.inputs()).content.tree,
            ),
          );
          // None was made here yet.
          expect(await why(ranHere: true), isNull);
          c.writeAssetManifest(<String, List<String>>{
            for (final String n in <String>['one', 'two'])
              'assets/$n.txt': <String>['assets/$n.txt'],
          });
          // However the root is spelled: git and dart:io answer with `\` on
          // Windows, and there every package was outside the checkout.
          for (final String root in <String>[
            c.path,
            '${c.path}/',
            '${c.path}/.',
            if (Platform.isWindows) c.path.replaceAll('/', r'\'),
          ]) {
            expect(await why(ranHere: true, root: root), isNull, reason: root);
          }
          c.delete('fushi/assets/two.txt');
          // `dart test` has no bundle; another machine has its own.
          expect(await why(ranHere: true, package: null), isNull);
          expect(await why(ranHere: false), isNull);
          expect(await why(ranHere: false, recordedStale: true), isNotNull);
          expect(await why(ranHere: true), contains('two.txt'));
        });

        test('a stale bundle is made older than the pubspec, which has '
            'flutter_tools make it anew', () async {
          final File manifest = File(
            '${c.path}/fushi/build/unit_test_assets/AssetManifest.bin',
          );
          final File pubspec = File('${c.path}/fushi/pubspec.yaml');
          final File lock = File('${c.path}/pubspec.lock');
          c.write(
            'fushi/pubspec.yaml',
            'name: fushi\nflutter:\n  assets: [assets/]\n',
          );
          c.write('packages/eng/pubspec.yaml', 'name: eng\n');
          void made(List<String> names) {
            c.writeAssetManifest(<String, List<String>>{
              for (final String n in names)
                'assets/$n.txt': <String>['assets/$n.txt'],
            });
            manifest.setLastModifiedSync(
              DateTime.now().add(const Duration(seconds: 5)),
            );
          }

          bool anew() =>
              pubspec.lastModifiedSync().isAfter(manifest.lastModifiedSync());

          made(<String>['one', 'two']);
          expect(renewStaleBundle(await c.inputs(), 'fushi'), isNull);
          expect(anew(), isFalse);
          c.delete('fushi/assets/two.txt');
          expect(renewStaleBundle(await c.inputs(), 'fushi'), isNotNull);
          expect(anew(), isTrue);
          // Another version of a package outside the checkout.
          made(<String>['one']);
          expect(renewStaleBundle(await c.inputs(), 'fushi'), isNull);
          lock.setLastModifiedSync(
            DateTime.now().add(const Duration(minutes: 1)),
          );
          expect(
            renewStaleBundle(await c.inputs(), 'fushi'),
            contains('pubspec.lock'),
          );
          expect(anew(), isTrue);
          // One that cannot be worked out is no reason to make it again.
          lock.setLastModifiedSync(DateTime.utc(2000));
          made(<String>['one']);
          expect(renewStaleBundle(null, 'fushi'), isNotNull);
          expect(anew(), isFalse);
        });

        test('a record that does not bring the bundle it looked into is not '
            'made up for by the one on this disk', () async {
          final SuiteInputs i = await c.inputs();
          madeBundle(i).forEach(
            (String at, Uint8List? bytes) => c.writeBytes(
              at.replaceFirst('/', '/build/unit_test_assets/'),
              bytes!,
            ),
          );
          expect(checkoutBundleMismatch(i, 'fushi'), isNull);
          final SuiteReads bare = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>[
                'fushi/build/unit_test_assets/AssetManifest.bin',
              ],
            },
          );
          expect(
            () => i.observe(bare),
            throwsA(
              isA<SuiteUnkeyed>().having(
                (SuiteUnkeyed u) => u.kind,
                'kind',
                kSuiteUnkeyedStaleBundle,
              ),
            ),
          );
          expect(
            i.observe(bare..bundleFiles.addAll(c.bundleOnDisk())).questions,
            <String>['i:fushi'],
          );
        });
      });

      test('a generated file that was not there: what makes it, and that it is '
          'not there still', () async {
        c.write('fushi/i18n_src/a/en.json', '{}');
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.missing: <String>['fushi/lib/i18n/strings.g.dart'],
          },
        );
        expect(
          await holds(
            r,
            () => c.write('fushi/i18n_src/a/en.json', '{"a":"b"}'),
          ),
          isFalse,
        );
        expect(
          await holds(r, () => c.write('fushi/lib/i18n/strings.g.dart', '1')),
          isFalse,
        );
        expect(
          () async => (await c.inputs()).observe(
            suiteLooks(
              looks: <SuiteLook, List<String>>{
                SuiteLook.missing: <String>['native/nobody/prebuilt/x.so'],
              },
            ),
          ),
          throwsA(isA<SuiteUnkeyed>()),
        );
      });

      test('an untracked file it saw before it made it anew', () async {
        final SuiteInputs i = await c.inputs();
        for (final String saw in <String>['fushi/made/x', 'fushi/made/x/y']) {
          expect(
            () => i.observe(
              suiteLooks(
                looks: <SuiteLook, List<String>>{
                  SuiteLook.read: <String>[saw],
                  SuiteLook.made: <String>['fushi/made/x'],
                  SuiteLook.found: <String>[saw],
                },
              ),
            ),
            throwsA(isA<SuiteUnkeyed>()),
            reason: saw,
          );
        }
      });

      group('what the runner left in the checkout and makes anew', () {
        // As a recorded `dart test` of a package with build hooks says it.
        const List<String> renewed = <String>[
          '.dart_tool/hooks_runner/sqlite3/6b4e/output.json',
          '.dart_tool/native_assets.yaml',
          '.dart_tool/dartdev/bin/test/bin/test.dart.snapshot',
          '.dart_tool/dartdev/tmp/tmpABC/out.dill',
          'packages/eng/.dart_tool/test/incremental_kernel.Ly9AZGFydD0z',
          'packages/eng/build/native_assets/linux/libsqlite3.so',
        ];

        SuiteReads looks(String path, List<SuiteLook> how) => suiteLooks(
          looks: <SuiteLook, List<String>>{
            for (final SuiteLook l in how) l: <String>[path],
          },
        );

        test('it was there, and was made again', () async {
          final SuiteInputs i = await c.inputs();
          for (final String path in renewed) {
            final SuiteObservation o = i.observe(
              looks(path, <SuiteLook>[
                SuiteLook.read,
                SuiteLook.made,
                SuiteLook.found,
              ]),
            );
            expect(o.questions, isEmpty, reason: path);
          }
        });

        test('a cold checkout and a warm one answer alike', () async {
          final SuiteReads cold = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.missing: renewed,
              SuiteLook.made: renewed,
              SuiteLook.read: renewed,
            },
          );
          expect(
            await holds(cold, () {
              for (final String path in renewed) {
                c.write(path, 'of a run here');
              }
            }),
            isTrue,
          );
        });

        test(
          'one that was not there and nobody made: that it is not',
          () async {
            const String path = 'packages/eng/.dart_tool/native_assets.yaml';
            expect(
              await holds(
                looks(path, <SuiteLook>[SuiteLook.missing]),
                () => c.write(path, 'x'),
              ),
              isFalse,
            );
          },
        );

        test('of a resolution no key has: its lock file', () async {
          c
            ..write('tool/own/pubspec.yaml', 'name: own\n')
            ..write('tool/own/pubspec.lock', 'packages:\n');
          expect(
            await holds(
              looks(
                'tool/own/.dart_tool/hooks_runner/x/output.json',
                <SuiteLook>[SuiteLook.read],
              ),
              () => c.write('tool/own/pubspec.lock', 'packages: {}\n'),
            ),
            isFalse,
          );
        });

        test('what nobody knows, or is made of sources here: none', () async {
          final SuiteInputs i = await c.inputs();
          for (final String path in <String>[
            '.dart_tool/dartdev/bin/eng/bin/tool.dart.snapshot',
            'packages/eng/.dart_tool/test/something_new',
            'packages/eng/.dart_tool/new_product',
            'packages/eng/build/new_product',
            'packages/eng/build/test_cache/build/x.cache.dill.track.dill',
          ]) {
            expect(
              () => i.observe(looks(path, <SuiteLook>[SuiteLook.read])),
              throwsA(
                isA<SuiteUnkeyed>().having(
                  (SuiteUnkeyed u) => u.what,
                  'what',
                  startsWith(path),
                ),
              ),
            );
          }
        });

        test('a library a suite reads and then builds again: none', () async {
          c.addCrates();
          final SuiteInputs i = await c.inputs();
          expect(
            () => i.observe(
              looks('native/fushi_rwkv/prebuilt/linux-x64/x.so', <SuiteLook>[
                SuiteLook.read,
                SuiteLook.made,
                SuiteLook.found,
              ]),
            ),
            throwsA(isA<SuiteUnkeyed>()),
          );
        });
      });

      test('a vendored binary is what its manifest says', () async {
        void manifest(String hash) => c.write(
          'tool/vendored_binaries.json',
          jsonEncode(<String, Object?>{
            'files': <Object?>[
              <String, String>{
                'path': 'third_party/k/libs/k.aar',
                'sha256': hash,
              },
            ],
          }),
        );
        for (final String path in <String>[
          'third_party/k/libs/k.aar',
          'third_party/k/libs',
        ]) {
          expect(
            await holds(
              suiteLooks(
                looks: <SuiteLook, List<String>>{
                  SuiteLook.asked: <String>[path],
                },
              ),
              () => manifest('2'),
              before: () => manifest('1'),
            ),
            isFalse,
            reason: path,
          );
        }
      });

      test('a bundled asset of no known source is no observation', () async {
        final SuiteInputs i = await c.inputs();
        for (final String a in <String>[
          'assets/by_hand.bin',
          'packages/eng/none.txt',
          'packages/nobody/x.txt',
        ]) {
          expect(
            () => i.observe(
              suiteLooks(
                looks: <SuiteLook, List<String>>{
                  SuiteLook.read: <String>['fushi/build/unit_test_assets/$a'],
                },
                bundle: madeBundle(i),
              ),
            ),
            throwsA(
              isA<SuiteUnkeyed>().having(
                (SuiteUnkeyed u) => u.kind,
                'kind',
                isNot(kSuiteUnkeyedStaleBundle),
              ),
            ),
            reason: a,
          );
        }
      });

      test('a native library: the crate and every crate it links', () async {
        c.addCrates();
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.read: <String>[
              'native/fushi_rwkv/prebuilt/linux-x64/libfushi_rwkv.so',
            ],
          },
        );
        // With the cache of a real run: native_crates.py is asked again only for
        // a tree where what it reads is another. And each tree is opened once:
        // every opening starts half a dozen processes, and out of the tester of
        // a whole shard, gigabytes large by then, a start is slow.
        final Directory beside = Directory.systemTemp.createTempSync(
          'suite_inputs_cache_',
        );
        addTearDown(() => beside.deleteSync(recursive: true));
        final File cache = File('${beside.path}/edges.json');
        final SuiteObservation o = (await c.inputs(
          edgeCache: cache,
        )).observe(r);
        Future<bool> still() async =>
            (await c.inputs(edgeCache: cache)).holds(o);
        for (final String f in <String>[
          'native/fushi_rwkv/src/lib.rs',
          'native/core/src/lib.rs',
          'native/deep/src/lib.rs',
          'native/crates.json',
          'tool/native_crates.py',
          'rust-toolchain.toml',
        ]) {
          final File on = File('${c.path}/$f');
          final String? was = on.existsSync() ? on.readAsStringSync() : null;
          c.write(f, '${was ?? ''}\n');
          expect(await still(), isFalse, reason: f);
          was == null ? c.delete(f) : c.write(f, was);
        }
        // All as it was, and an edit of a crate it does not link.
        c.write('native/other/src/lib.rs', '2');
        expect(await still(), isTrue);
      });

      test('git by an index that is not the tree', () async {
        final SuiteReads names = suiteLooks(git: <String>['ls-files']);
        final SuiteReads content = suiteLooks(git: <String>['ls-files -s']);
        final SuiteObservation n = (await c.inputs()).observe(names);
        final SuiteObservation x = (await c.inputs()).observe(content);
        // Edited, not added: the same names, another content.
        c.write('docs/note.md', 'not added');
        final SuiteInputs edited = await c.inputs(add: false);
        expect(edited.holds(n), isTrue);
        expect(edited.holds(x), isFalse);
        expect(() => edited.observe(content), throwsA(isA<SuiteUnkeyed>()));
        // A new file: here git does not name it, where the tree is a commit it
        // does.
        c.write('docs/new.md', '1');
        final SuiteInputs grown = await c.inputs(add: false);
        expect(grown.holds(n), isFalse);
        expect(() => grown.observe(names), throwsA(isA<SuiteUnkeyed>()));
      });

      test('git that reads what the files hold', () async {
        for (final String a in <String>[
          'grep --cached guard',
          'ls-files -sz',
          'ls-files --format=%(objectname)',
        ]) {
          c.write('docs/note.md', 'x');
          expect(
            await holds(
              suiteLooks(git: <String>[a]),
              () => c.write('docs/note.md', a),
            ),
            isFalse,
            reason: a,
          );
        }
      });

      test('a directory it moved: all that was in it', () async {
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.whole: <String>['fushi/assets'],
            SuiteLook.made: <String>['fushi/made/assets'],
            SuiteLook.read: <String>['fushi/made/assets/one.txt'],
          },
        );
        expect(
          await holds(r, () => c.write('fushi/assets/one.txt', 'm')),
          false,
        );
      });

      test('what it made nothing was there before', () async {
        final SuiteReads r = suiteLooks(
          looks: <SuiteLook, List<String>>{
            SuiteLook.missing: <String>['fushi/later.txt'],
            SuiteLook.made: <String>['fushi/later.txt'],
          },
        );
        expect(await holds(r, () => c.write('fushi/later.txt', '1')), isFalse);
        expect(
          () async => (await c.inputs()).observe(
            suiteLooks(
              looks: <SuiteLook, List<String>>{
                SuiteLook.made: <String>['.git/made'],
              },
            ),
          ),
          throwsA(isA<SuiteUnkeyed>()),
        );
      });

      test('git: the names it listed; its history never', () async {
        final SuiteReads ls = suiteLooks(git: <String>['ls-files']);
        expect(await holds(ls, () => c.write('docs/new.md', '1')), isFalse);
        for (final String a in <String>[
          'log -1',
          'rev-parse HEAD',
          'show HEAD:docs/note.md',
          'status --porcelain',
          'blame docs/note.md',
          'grep guard HEAD',
          'config user.name',
          'ls-files --with-tree=HEAD',
        ]) {
          expect(
            () async =>
                (await c.inputs()).observe(suiteLooks(git: <String>[a])),
            throwsA(isA<SuiteUnkeyed>()),
            reason: a,
          );
        }
      });

      test('what cannot be asked again is no observation', () async {
        final SuiteInputs i = await c.inputs();
        for (final SuiteReads r in <SuiteReads>[
          suiteLooks(lost: <String>['a static binary']),
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>['fushi/made/by-hand.bin'],
            },
          ),
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>['.git/HEAD'],
            },
          ),
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.missing: <String>['docs/note.md'],
            },
          ),
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.missing: <String>['.git/MERGE_HEAD'],
            },
          ),
        ]) {
          expect(() => i.observe(r), throwsA(isA<SuiteUnkeyed>()));
        }
      });

      test(
        'its own files are no inputs, but that they were not there; a tracked '
        'one it wrote over is',
        () async {
          final SuiteReads r = suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.made: <String>['fushi/made/out', 'docs/note.md'],
              SuiteLook.read: <String>['fushi/made/out/x', 'docs/note.md'],
            },
          );
          expect(await holds(r, () => c.write('docs/note.md', 'w')), isFalse);
          expect(
            (await c.inputs()).observe(r).questions,
            unorderedEquals(<String>['b:docs/note.md', 'm:fushi/made/out']),
          );
        },
      );

      test(
        'CheckoutContent normalizes root paths (backslashes, trailing slash, '
        'dot segments) so openCheckout sees the same workspace packages',
        () async {
          CheckoutContent contentOf(String root) => CheckoutContent(
            root: root,
            tree: 't',
            files: const <String, String>{},
            dirs: const <String, String>{'.': 't'},
          );
          expect(contentOf(r'C:\work\Fushi').root, 'C:/work/Fushi');
          expect(contentOf(r'C:\work\Fushi\').root, 'C:/work/Fushi');
          expect(contentOf(r'C:\work\a\..\Fushi').root, 'C:/work/Fushi');
          expect(contentOf(r'C:\').root, 'C:/');
          expect(
            contentOf(r'\\server\share\repo\').root,
            '//server/share/repo',
          );
          expect(contentOf('/tmp/a/../repo/').root, '/tmp/repo');
          expect(contentOf('/').root, '/');
          expect(contentOf('').root, '');

          final String tree = c.tree();
          final SuiteInputs clean = (await SuiteInputs.openCheckout(
            c.path,
            tree,
          ))!;
          expect(
            clean.workspacePackages.keys,
            containsAll(<String>['fushi', 'eng']),
          );
          for (final String spelling in <String>['${c.path}/', '${c.path}/.']) {
            final SuiteInputs other = (await SuiteInputs.openCheckout(
              spelling,
              tree,
            ))!;
            expect(
              other.workspacePackages,
              clean.workspacePackages,
              reason: spelling,
            );
            expect(other.common, clean.common, reason: spelling);
            expect(
              other.compiled(other.rootsOf('fushi', 'test/a_test.dart')),
              clean.compiled(clean.rootsOf('fushi', 'test/a_test.dart')),
              reason: spelling,
            );
          }
        },
      );

      test('changedBetween reports the specific files that differed', () async {
        // Untracked missing path that appeared while running.
        final SuiteInputs beforeMissing = await c.inputs();
        final SuiteObservation missingObs = beforeMissing.observe(
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.missing: <String>['fushi/made/later.txt'],
            },
          ),
        );
        c.write('fushi/made/later.txt', '1');
        final SuiteInputs afterMissing = await c.inputs();
        expect(
          beforeMissing.changedBetween(
            afterMissing,
            package: 'fushi',
            suite: 'test/a_test.dart',
            observation: missingObs,
          ),
          <String>['fushi/made/later.txt'],
        );
        c.delete('fushi/made/later.txt');

        // Bundled asset edited while running.
        c.write(
          'fushi/pubspec.yaml',
          'name: fushi\nflutter:\n  assets: [assets/]\n',
        );
        final SuiteInputs beforeAsset = await c.inputs();
        final SuiteObservation assetObs = beforeAsset.observe(
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>[
                'fushi/build/unit_test_assets/assets/one.txt',
              ],
            },
            bundle: madeBundle(beforeAsset),
          ),
        );
        c.write('fushi/assets/one.txt', 'changed');
        final SuiteInputs afterAsset = await c.inputs();
        expect(
          beforeAsset.changedBetween(
            afterAsset,
            package: 'fushi',
            suite: 'test/a_test.dart',
            observation: assetObs,
          ),
          <String>['fushi/assets/one.txt'],
        );
      });
    }
  });

  if (part == SuiteInputsPart.compiled) {
    // The suites of this directory run without the app's defaults
    // (flutter_test_config.dart beside this file): they do not compile the app
    // with every test of a script. One that uses the app installs them itself.
    test('a suite here that uses the app installs its suite-wide defaults', () {
      final Directory repo = Directory.current.parent;
      String? read(String rel) {
        final File f = File('${repo.path}/$rel');
        return f.existsSync() ? f.readAsStringSync() : null;
      }

      int using = 0;
      final List<String> bare = <String>[];
      for (final File f in Directory(
        'test/tools',
      ).listSync(recursive: true).whereType<File>()) {
        final String rel = 'fushi/${f.path.replaceAll(r'\', '/')}';
        if (!rel.endsWith('_test.dart')) continue;
        final Set<String> files = relativeImportClosure(rel, read).toSet();
        final bool app = files.any(
          (String p) =>
              p.startsWith('fushi/lib/') ||
              dartDirectiveUris(
                read(p) ?? '',
              ).uris.any((String u) => u.startsWith('package:fushi/')),
        );
        if (!app) continue;
        using++;
        if (!files.contains('fushi/test/flutter_test_config.dart') ||
            !read(rel)!.contains('app_defaults.testExecutable(')) {
          bare.add(rel);
        }
      }
      expect(bare, isEmpty, reason: '见 test/tools/flutter_test_config.dart');
      expect(using, greaterThan(0), reason: '一份都没认出来：识别塌了');
    });
  }
}
