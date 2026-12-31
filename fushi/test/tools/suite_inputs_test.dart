// tests-for-changes: fushi/test/tools/**
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dart_directives.dart';
import '../../tool/test_flow/suite_inputs.dart';
import '../../tool/test_flow/suite_reads.dart';
import '../../tool/tests_for_changes.dart' show relativeImportClosure;
import '../helpers/suite_checkout.dart';

/// 一份测试的绿结果依赖哪些输入（suite_inputs.dart）：编译进去的、运行时看过的。
/// 漏一个就是假绿，所以每类输入各改一次，看答案变不变；无关改动不许变。
void main() {
  late Directory tmp;
  late SuiteCheckout c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('suite_inputs_test_');
    c = SuiteCheckout(tmp);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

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
          () =>
              c.write('packages/eng/lib/src/deep.dart', 'const int deep = 2;'),
          suite: 'test/a_test.dart',
          changed: false, // a_test no longer imports it
        );
        c.write('fushi/test/a_test.dart', "import 'package:eng/eng.dart';\n");
        await changes(
          () =>
              c.write('packages/eng/lib/src/deep.dart', 'const int deep = 3;'),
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
      c.write('fushi/test/x.dart', "import 'a_test.dart';\nimport 'y.dart';\n");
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
        () => c.write('fushi/test/deep/flutter_test_config.dart', '// near\n'),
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
      await changes(() => c.write('packages/eng/pubspec.yaml', 'name: eng\n#'));
      await changes(() => c.write('fushi/.fvmrc', '{"flutter":"1"}'));
      await changes(() => c.write('ci/patches/x.patch', 'x'));
      await changes(() => c.write('fushi/dart_test.yaml', 'tags:\n'));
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
        () => c.write('fushi/lib/i18n/strings.g.dart', 'made again'),
        changed: false,
      );
    });
  });

  group('observed', () {
    /// Whether a suite with these looks still holds after [edit].
    Future<bool> holds(
      SuiteReads reads,
      void Function() edit, {
      void Function()? before,
    }) async {
      before?.call();
      final SuiteObservation o = (await c.inputs()).observe(reads);
      expect((await c.inputs()).holds(o), isTrue, reason: 'unchanged');
      edit();
      return (await c.inputs()).holds(o);
    }

    test('a file it read, or asked the size of', () async {
      for (final SuiteLook l in <SuiteLook>[SuiteLook.read, SuiteLook.asked]) {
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
      expect(await holds(r, () => c.write('fushi/assets/one.txt', '!')), false);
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
      final SuiteReads r = suiteLooks(
        looks: <SuiteLook, List<String>>{
          SuiteLook.read: <String>[
            'fushi/build/unit_test_assets/assets/one.txt',
          ],
        },
      );
      expect(await holds(r, () => c.write('fushi/assets/one.txt', 'n')), false);
      expect(await holds(r, () => c.write('fushi/assets/two.txt', 'n')), true);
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
      ]) {
        expect(
          () async => (await c.inputs()).observe(suiteLooks(git: <String>[a])),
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
      ]) {
        expect(() => i.observe(r), throwsA(isA<SuiteUnkeyed>()));
      }
    });

    test(
      'its own files are no inputs; a tracked one it wrote over is',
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
          isNot(contains(contains('made'))),
        );
      },
    );
  });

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
