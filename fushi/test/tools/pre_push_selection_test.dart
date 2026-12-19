import 'package:test/test.dart';

import '../../tool/test_flow/pre_push_batches.dart';
import '../../tool/test_flow/pre_push_selection.dart';
import '../../tool/test_flow/test_file_shards.dart';

void main() {
  test('balance the Linux tail without losing targets or exceeding caps', () {
    final List<String> files = List<String>.generate(
      801,
      (int i) => 'test/feature/submodule/application_widget_${i}_test.dart',
    );
    for (final bool linux in <bool>[true, false]) {
      final List<List<String>> batches = appTestBatches(
        files,
        linux: linux,
        maxFiles: 400,
      );
      expect(batches.expand((List<String> b) => b), orderedEquals(files));
      if (linux) {
        expect(batches.map((List<String> b) => b.length), <int>[267, 267, 267]);
      } else {
        expect(
          batches.every((List<String> b) => b.join(' ').length <= 7500),
          isTrue,
        );
      }
    }
    expect(appTestBatches(<String>[], linux: true, maxFiles: 400), isEmpty);
  });

  test(
    'only large Linux CI batches share a kernel, always excluding goldens',
    () {
      for (final bool linux in <bool>[true, false]) {
        for (final bool ci in <bool>[true, false]) {
          for (final int files in <int>[1, 12, 57, 58, 400]) {
            final bool shared = linux && ci && files >= 58;
            final ({int concurrency, List<String> args}) execution =
                appTestExecution(
                  linux: linux,
                  sharedKernel: ci,
                  concurrency: 4,
                  files: files,
                );
            expect(execution.concurrency, shared ? 1 : 4);
            expect(execution.args, <String>[
              '--exclude-tags',
              'golden',
              if (shared) '--experimental-faster-testing',
            ]);
          }
        }
      }
    },
  );

  group('Linux affected tests with whole-tree guards', () {
    final List<String> files = List<String>.generate(
      141,
      (i) => 'test/t${i}_test.dart',
    );
    List<AppTestRun> plan({
      bool linux = true,
      bool ci = true,
      int jobs = 4,
      int maxFiles = 400,
      Set<int> heavy = const <int>{22, 28, 29, 69, 74},
      Set<int> missing = const <int>{},
    }) => planAppTestRuns(
      files,
      linux: linux,
      appTestsOnly: ci,
      maxFiles: maxFiles,
      concurrency: jobs,
      testSources: <String, String>{
        for (int i = 0; i < files.length; i++)
          if (!missing.contains(i))
            'fushi/${files[i]}': heavy.contains(i)
                ? "@Tags(<String>['mem-heavy'])\nlibrary;\nvoid main() {}"
                : '// mem-heavy in a comment\nvoid main() {}',
      },
    );

    test('cover every target once and free each heavy tester', () {
      final List<AppTestRun> runs = plan();
      expect(runs.map((r) => r.files.length), <int>[136, 5]);
      expect(runs.map((r) => r.concurrency), <int>[2, 1]);
      expect(runs.last.files, <String>[
        for (final i in <int>[22, 28, 29, 69, 74]) files[i],
      ]);
      expect(runs.expand((r) => r.files), unorderedEquals(files));
      for (final run in runs) {
        expect(run.args, <String>['--exclude-tags', 'golden']);
      }
      expect(plan(jobs: 1).every((r) => r.concurrency == 1), isTrue);
    });

    test(
      'single or zero tagged mem-heavy suites still avoid shared tester on Linux CI',
      () {
        final List<AppTestRun> singleHeavy = plan(heavy: const <int>{0});
        expect(singleHeavy.map((r) => r.files.length), <int>[140, 1]);
        expect(singleHeavy.map((r) => r.concurrency), <int>[2, 1]);
        expect(singleHeavy.last.files, <String>[files[0]]);
        expect(singleHeavy.expand((r) => r.files), unorderedEquals(files));
        for (final run in singleHeavy) {
          expect(run.args, <String>['--exclude-tags', 'golden']);
        }

        final List<AppTestRun> noHeavy = plan(heavy: const <int>{});
        expect(noHeavy.single.files, files);
        expect(noHeavy.single.concurrency, 2);
        expect(noHeavy.single.args, <String>['--exclude-tags', 'golden']);
      },
    );

    test('unchanged outside Linux CI', () {
      for (final run in plan(linux: false)) {
        expect(run.concurrency, 4);
      }
      expect(plan(ci: false).single.concurrency, 4);
    });

    test('missing sources are isolated, chunks stay bounded and nonempty', () {
      final runs = plan(
        heavy: const <int>{},
        missing: const <int>{0, 1},
        maxFiles: 2,
      );
      expect(runs.first.files, files.take(2));
      expect(runs.first.concurrency, 1);
      expect(
        runs.every((r) => r.files.isNotEmpty && r.files.length <= 2),
        isTrue,
      );
      expect(runs.expand((r) => r.files), unorderedEquals(files));
    });
  });

  group('shardAppTests', () {
    test('partitions every affected file once balanced by suite timings', () {
      final List<String> files = <String>[
        'fushi/test/a_test.dart',
        'fushi/test/b_test.dart',
        'fushi/test/c_test.dart',
        'fushi/test/d_test.dart',
        'fushi/test/e_test.dart',
      ];
      final Map<String, int> timings = <String, int>{
        'test/a_test.dart': 60000,
        'test/b_test.dart': 50000,
        'test/c_test.dart': 40000,
        'test/d_test.dart': 20000,
        // test/e_test.dart missing -> default weight
      };
      final List<List<String>> shards = <List<String>>[
        for (int i = 0; i < 3; i++)
          shardAppTests(files, TestFileShard(i, 3), timings: timings),
      ];
      // Heaviest three land on separate shards.
      expect(shards[0], contains('fushi/test/a_test.dart'));
      expect(shards[1], contains('fushi/test/b_test.dart'));
      expect(shards[2], contains('fushi/test/c_test.dart'));
      expect(shards.expand((List<String> s) => s), unorderedEquals(files));
      expect(shards.expand((List<String> s) => s).toSet().length, files.length);
    });

    test('handles empty input and fewer files than shards', () {
      expect(
        shardAppTests(const <String>[], const TestFileShard(0, 3)),
        isEmpty,
      );
      final List<String> one = <String>['fushi/test/only_test.dart'];
      expect(shardAppTests(one, const TestFileShard(0, 3)), one);
      expect(shardAppTests(one, const TestFileShard(1, 3)), isEmpty);
      expect(shardAppTests(one, const TestFileShard(2, 3)), isEmpty);
    });
  });

  group('importKeysForChange', () {
    const Map<String, String> names = <String, String>{
      'fushi_core': 'fushi_core',
    };

    test('app and package libraries map to their package: URI', () {
      expect(
        importKeysForChange('fushi/lib/src/a/b.dart', packageNames: names),
        <String>{'package:fushi/src/a/b.dart'},
      );
      expect(
        importKeysForChange(
          'packages/fushi_core/lib/src/db.dart',
          packageNames: names,
        ),
        <String>{'package:fushi_core/src/db.dart'},
      );
      expect(importKeysForChange('native/x.cpp', packageNames: names), isEmpty);
    });

    test('a part maps to the library that owns it', () {
      expect(
        importKeysForChange(
          'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
          packageNames: names,
          partOwner: '../reader_fushi_page.dart',
        ),
        <String>{
          'package:fushi/src/pages/implementations/reader_fushi_page.dart',
        },
      );
    });

    test('partOfTarget reads the part-of URI', () {
      expect(partOfTarget("// x\npart of '../owner.dart';\n"), '../owner.dart');
      expect(partOfTarget("library x;\nimport 'a.dart';\n"), isNull);
    });
  });

  group('directImpactTests', () {
    final Map<String, String> sources = <String, String>{
      'fushi/test/a/imports_b_test.dart': "import 'package:fushi/src/b.dart';",
      'fushi/test/a/unrelated_test.dart': "import 'package:fushi/src/z.dart';",
      'fushi/test/a/uses_helper_test.dart': "import '../helpers/fake_x.dart';",
      'fushi/test/c/widget_test.dart': '',
      'fushi/test/d/b_test.dart': '',
    };

    test('importers, changed tests, helper users and same-name tests', () {
      final Set<String> out = directImpactTests(
        changed: <String>[
          'fushi/lib/src/b.dart',
          'fushi/test/c/widget_test.dart',
          'fushi/test/helpers/fake_x.dart',
        ],
        testSources: sources,
        importKeys: <String>{'package:fushi/src/b.dart'},
      );
      expect(out, <String>{
        'fushi/test/a/imports_b_test.dart',
        'fushi/test/c/widget_test.dart',
        'fushi/test/a/uses_helper_test.dart',
        'fushi/test/d/b_test.dart',
      });
    });

    test('a deleted test file is not selected', () {
      expect(
        directImpactTests(
          changed: <String>['fushi/test/gone_test.dart'],
          testSources: sources,
          importKeys: <String>{},
        ),
        isEmpty,
      );
    });
  });

  test('changedTestablePackages mirrors the CI package-loop skip list', () {
    expect(
      changedTestablePackages(<String>[
        'packages/fushi_core/lib/a.dart',
        'packages/fushi_torrent/lib/b.dart',
        'packages/gamepads_windows/c.cc',
        'fushi/lib/x.dart',
      ]),
      <String>{'fushi_core'},
    );
  });

  test('touchesJsSuites', () {
    expect(touchesJsSuites(<String>['fushi/lib/a.dart']), isFalse);
    expect(touchesJsSuites(<String>['fushi/assets/popup/popup.js']), isTrue);
    expect(
      touchesJsSuites(<String>['tools/browser-extension/content.js']),
      isTrue,
    );
  });

  test('chunkByCommandLength keeps every path, each batch under the limit', () {
    final List<String> paths = <String>[
      for (int i = 0; i < 300; i++) 'test/some/dir/file_number_${i}_test.dart',
    ];
    final List<List<String>> batches = chunkByCommandLength(
      paths,
      maxChars: 1000,
    );
    expect(batches.expand((List<String> b) => b).toList(), paths);
    for (final List<String> b in batches) {
      expect(b.join(' ').length, lessThanOrEqualTo(1000));
    }
  });

  test('chunkByCommandLength maxFiles caps each batch, order kept', () {
    final List<String> paths = <String>[
      for (int i = 0; i < 65; i++) 't/f${i}_test.dart',
    ];
    final List<List<String>> batches = chunkByCommandLength(
      paths,
      maxFiles: 20,
    );
    expect(batches.map((List<String> b) => b.length), <int>[20, 20, 20, 5]);
    expect(batches.expand((List<String> b) => b).toList(), paths);
    // 0 = no file cap (the old behaviour): one batch under the char limit.
    expect(chunkByCommandLength(paths), hasLength(1));
  });

  test(
    'descendantPids: whole subtree, deepest first, root excluded, no loops',
    () {
      // 10 -> 11 -> 13 ; 10 -> 12 ; 20 unrelated ; 30 <-> 31 cycle under 11.
      final List<(int, int)> table = <(int, int)>[
        (10, 1),
        (11, 10),
        (12, 10),
        (13, 11),
        (20, 1),
        (30, 11),
        (31, 30),
        (30, 31),
      ];
      final List<int> got = descendantPids(10, table);
      expect(got.toSet(), <int>{11, 12, 13, 30, 31});
      expect(got.indexOf(13), lessThan(got.indexOf(11)));
      expect(got, isNot(contains(10)));
      expect(descendantPids(20, table), isEmpty);
    },
  );

  group('budgetTrigger (default selection)', () {
    bool isDir(String p) => !p.endsWith('.dart');
    int files(String p) => p == 'native/small' ? 12 : 900;

    bool hit(String changed, String ref) => budgetTrigger(
      changed,
      ref,
      isDirectory: isDir,
      dirFileCount: files,
      maxDirFiles: 60,
    );

    test('exact file reference triggers', () {
      expect(hit('fushi/lib/src/a.dart', 'fushi/lib/src/a.dart'), isTrue);
    });

    test(
      'a sibling in the same directory does NOT trigger (wide mode only)',
      () {
        expect(hit('fushi/lib/src/b.dart', 'fushi/lib/src/a.dart'), isFalse);
      },
    );

    test('a small directory reference triggers, a large one does not', () {
      expect(hit('native/small/x.cpp', 'native/small'), isTrue);
      expect(hit('fushi/lib/src/pages/p.dart', 'fushi/lib/src'), isFalse);
      expect(hit('native/smallish/x.cpp', 'native/small'), isFalse);
    });
  });

  test(
    'batched URI lookup agrees with literal matching, including duplicates',
    () {
      final Set<String> keys = <String>{
        for (int i = 0; i < 100; i++) 'package:demo/section_$i.dart',
        'package:demo/with"quote.dart',
        'not-a-package',
      };
      final Map<String, String> sources = <String, String>{
        'test1': List<String>.filled(
          4,
          "import 'package:demo/section_1.dart'; ",
        ).join(),
        'test2': 'export "package:demo/section_12.dart";',
        'test3': "import 'package:demo/section_12.dart';",
        'test4': "prefix 'package:demo/section_3.dart.extra'",
        'test5': 'package:demo/section_9.dart',
        'test6': "/* 'package:demo/with\"quote.dart' */",
        'test7': "import 'not-a-package';",
        'test8': "// 'package:demo/section_8.dart\"",
        'test9': "// 'package:demo/section_8.dart'",
      };
      bool mentions(String text, String key) =>
          text.contains("'$key'") || text.contains('"$key"');
      for (final int limit in <int>[0, 1, 2, sources.length, 1000000]) {
        final Set<String> hubs = keys
            .where(
              (String k) =>
                  sources.values
                      .where((String text) => mentions(text, k))
                      .length >
                  limit,
            )
            .toSet();
        final ({Set<String> kept, Set<String> hubs}) split = splitHubImportKeys(
          keys,
          sources,
          hubLimit: limit,
        );
        final ({Set<String> tests, Set<String> hubs}) impact =
            indexedImpactTests(
              changed: const <String>[],
              testSources: sources,
              importKeys: keys,
              hubLimit: limit,
            );
        expect(impact.hubs, hubs);
        expect(
          impact.tests,
          directImpactTests(
            changed: const <String>[],
            testSources: sources,
            importKeys: split.kept,
          ),
        );
        expect(split.hubs, hubs);
        expect(split.kept, keys.difference(hubs));
        expect(
          directImpactTests(
            changed: const <String>[],
            testSources: sources,
            importKeys: split.kept,
          ),
          sources.keys
              .where(
                (String path) =>
                    split.kept.any((String k) => mentions(sources[path]!, k)),
              )
              .toSet(),
        );
      }
    },
  );

  test('splitHubImportKeys keeps rare imports and drops hubs', () {
    final Map<String, String> sources = <String, String>{
      for (int i = 0; i < 50; i++)
        't$i':
            "import 'package:fushi/hub.dart';"
            "${i == 0 ? "import 'package:fushi/rare.dart';" : ''}",
    };
    final ({Set<String> kept, Set<String> hubs}) r = splitHubImportKeys(
      <String>{'package:fushi/hub.dart', 'package:fushi/rare.dart'},
      sources,
      hubLimit: 40,
    );
    expect(r.kept, <String>{'package:fushi/rare.dart'});
    expect(r.hubs, <String>{'package:fushi/hub.dart'});
  });
}
