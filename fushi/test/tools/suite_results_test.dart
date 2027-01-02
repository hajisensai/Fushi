import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/disk/products.dart' show kDiskKeptState;
import '../../tool/test_flow/dist_plan.dart' show DistUnit;
import '../../tool/test_flow/dist_results.dart';
import '../../tool/test_flow/heavy_aside.dart' show recallAside;
import '../../tool/test_flow/suite_inputs.dart'
    show SuiteInputs, kSuiteEdgesFile;
import '../../tool/test_flow/suite_reads.dart';
import '../../tool/test_flow/suite_results.dart';
import '../helpers/suite_checkout.dart';

/// 逐份绿结果缓存（suite_results.dart）：什么记、什么不记、什么时候答。
void main() {
  late Directory tmp;
  late SuiteCheckout c;
  late Directory store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('suite_results_test_');
    c = SuiteCheckout(Directory('${tmp.path}/repo')..createSync());
    store = Directory('${tmp.path}/store');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  const String a = 'test/a_test.dart';
  const String b = 'test/b_test.dart';

  /// A batch of a and b: [results] by suite, one letter a test (`+` passed,
  /// `~` skipped, `-` failed).
  DistBatchResult batch(Map<String, String> results, {String? infraError}) {
    final List<String> lines = <String>['{"type":"start"}'];
    int id = 0;
    int suite = 0;
    results.forEach((String path, String tests) {
      suite++;
      lines.add(
        '{"type":"suite","suite":{"id":$suite,"path":"/n/fushi/$path"}}',
      );
      for (final String t in tests.split('')) {
        id++;
        lines.add(
          '{"type":"testStart","time":0,"test":{"id":$id,"name":"t$id","suiteID":$suite}}',
        );
        if (t == '-') {
          lines.add('{"type":"error","testID":$id,"error":"no"}');
        }
        lines.add(
          '{"type":"testDone","time":500,"testID":$id,"hidden":false,'
          '"skipped":${t == '~'},"result":"${t == '-' ? 'failure' : 'success'}"}',
        );
      }
    });
    final bool red = results.values.any((String t) => t.contains('-'));
    lines.add('{"type":"done","success":${!red}}');
    return DistBatchResult(
      batchId: 1,
      worker: 'n',
      files: results.keys.toList(),
      exitCode: red ? 1 : 0,
      lines: lines,
      elapsed: const Duration(seconds: 1),
      infraError: infraError,
    );
  }

  List<SuiteReads> looks(List<String> of) => <SuiteReads>[
    for (final String s in of)
      suiteLooks(
        suite: '/n/fushi/$s',
        looks: <SuiteLook, List<String>>{
          SuiteLook.read: <String>['docs/note.md'],
        },
      ),
  ];

  /// Runs [results] and remembers; returns which of a and b are answered for
  /// after [edit].
  Future<Set<String>> after(
    Map<String, String> results, {
    List<SuiteReads>? reads,
    void Function(SuiteMemory m)? how,
    void Function()? edit,
    bool complete = true,
    List<String> args = const <String>[],
    List<String> argsAfter = const <String>[],
    Map<String, String> envAfter = const <String, String>{},
    DateTime? now,
  }) async {
    final SuiteMemory m = await c.memory(store, flutterArgs: args);
    m.lookUp(<DistUnit>[suiteUnit(a), suiteUnit(b)]);
    final DistBatchResult r = batch(results);
    final Set<String> red = failedSuitesOf(r).toSet();
    red.forEach(m.red);
    m.passedIn(r, <String>[
      for (final String f in r.files)
        if (!red.contains(f)) f,
    ], reads ?? looks(results.keys.toList()));
    how?.call(m);
    m
      ..complete = complete
      ..remember();
    edit?.call();
    return (await c.memory(
      store,
      flutterArgs: argsAfter,
      environment: envAfter,
    )).lookUp(<DistUnit>[suiteUnit(a), suiteUnit(b)], now: now).keys.toSet();
  }

  test('green suites are answered for, with their counts', () async {
    expect(await after(<String, String>{a: '++~', b: '+'}), <String>{a, b});
    final SuiteGreen g = (await c.memory(
      store,
    )).lookUp(<DistUnit>[suiteUnit(a)])[a]!;
    expect((g.tests, g.skipped, g.ms, g.node), (3, 1, 1500, 'n'));
  });

  test('asked for by another process: answers and remembers the same, with the '
      'inputs opened again afterwards; not what changed meanwhile', () async {
    final List<DistUnit> units = <DistUnit>[suiteUnit(a), suiteUnit(b)];
    Future<SuiteMemory> asked() async {
      final SuiteMemory other = await c.memory(store);
      return SuiteMemory.recalled(
        SuiteRecall.fromJson(
          jsonDecode(jsonEncode(other.recall(units).toJson()))
              as Map<String, Object?>,
        ),
        units: units,
        tree: other.tree,
        store: SuiteResultStore(store),
        package: 'fushi',
        flutterArgs: const <String>[],
      );
    }

    void passes(SuiteMemory m, String suite) => m
      ..passedIn(batch(<String, String>{suite: '+'}), <String>[
        suite,
      ], looks(<String>[suite]))
      ..complete = true;

    final SuiteMemory first = await asked();
    expect(first.lookUp(units), isEmpty);
    expect(first.inputs, isNull);
    passes(first, a);
    first.remember();
    expect((await asked()).lookUp(units), isEmpty, reason: 'no inputs');
    first.remember(before: await c.inputs());
    final SuiteMemory second = await asked();
    expect(second.lookUp(units).keys, <String>[a]);
    expect(second.partly, isTrue);

    passes(second, b);
    c.write('fushi/$b', '// not what was asked for');
    second.remember(before: await c.inputs());
    expect((await asked()).lookUp(units).keys, <String>[a]);
  });

  test('an edit takes only the suites it touches', () async {
    expect(
      await after(<String, String>{
        a: '+',
        b: '+',
      }, edit: () => c.write('packages/eng/lib/src/deep.dart', '// new')),
      <String>{b},
    );
    expect(
      await after(<String, String>{
        a: '+',
        b: '+',
      }, edit: () => c.write('docs/note.md', 'both read it')),
      isEmpty,
    );
    expect(
      await after(<String, String>{
        a: '+',
        b: '+',
      }, edit: () => c.write('fushi/lib/app.dart', 'neither does')),
      <String>{a, b},
    );
  });

  test('what they were before is found again', () async {
    expect(await after(<String, String>{b: '+'}), <String>{b});
    c.write('fushi/test/b_test.dart', '// edited\n');
    expect(
      await after(<String, String>{
        b: '+',
      }, edit: () => c.write('fushi/test/b_test.dart', 'void main() {}\n')),
      <String>{b},
    );
  });

  test('red, only skipped, without a record: not remembered', () async {
    expect(await after(<String, String>{a: '+-', b: '+'}), <String>{b});
    expect(await after(<String, String>{a: '~~', b: '+'}), <String>{b});
    store.deleteSync(recursive: true);
    expect(
      await after(<String, String>{a: '+'}, reads: <SuiteReads>[]),
      isEmpty,
    );
    // b has one and a does not: a's was lost.
    expect(
      await after(<String, String>{a: '+', b: '+'}, reads: looks(<String>[b])),
      <String>{b},
    );
  });

  test('red on another try, a run ended early, another tree: not', () async {
    expect(
      await after(<String, String>{a: '+'}, how: (SuiteMemory m) => m.red(a)),
      isEmpty,
    );
    expect(await after(<String, String>{a: '+'}, complete: false), isEmpty);
    expect(
      await after(<String, String>{
        a: '+',
      }, how: (SuiteMemory m) => m.drop('x')),
      isEmpty,
    );
  });

  test('what a process nobody could place looked at is everyone\'s', () async {
    expect(
      await after(
        <String, String>{a: '+', b: '+'},
        reads: <SuiteReads>[
          ...looks(<String>[a, b]),
          suiteLooks(
            looks: <SuiteLook, List<String>>{
              SuiteLook.read: <String>['fushi/assets/one.txt'],
            },
          ),
        ],
        edit: () => c.write('fushi/assets/one.txt', 'new'),
      ),
      isEmpty,
    );
  });

  test('other options or variables are other runs', () async {
    expect(
      await after(
        <String, String>{a: '+'},
        args: <String>['--timeout=90s'],
        argsAfter: <String>['--timeout=30s'],
      ),
      isEmpty,
    );
    expect(
      await after(
        <String, String>{a: '+'},
        envAfter: <String, String>{'FUSHI_SOMETHING': '1'},
      ),
      isEmpty,
    );
    expect(suiteResultsApply(<String>['--name=x']), isFalse);
    expect(suiteResultsApply(<String>['--tags=x']), isFalse);
    expect(suiteResultsApply(<String>['--timeout=90s']), isTrue);
  });

  test('a suite placed twice is never answered for', () async {
    await after(<String, String>{a: '+'});
    expect(
      (await c.memory(store)).lookUp(<DistUnit>[suiteUnit(a), suiteUnit(a)]),
      isEmpty,
    );
  });

  test('recalled green is still remembered when the checkout root is spelled '
      'with a trailing slash, dot segment, or native separators', () async {
    final List<DistUnit> units = <DistUnit>[suiteUnit(a)];
    for (final String spelling in <String>[
      '${c.path}/',
      '${c.path}/.',
      if (Platform.isWindows) c.path.replaceAll('/', r'\'),
    ]) {
      if (store.existsSync()) store.deleteSync(recursive: true);
      final SuiteMemory other = await c.memory(store);
      final List<String> logs = <String>[];
      final SuiteMemory recalled = SuiteMemory.recalled(
        SuiteRecall.fromJson(
          jsonDecode(jsonEncode(other.recall(units).toJson()))
              as Map<String, Object?>,
        ),
        units: units,
        tree: other.tree,
        store: SuiteResultStore(store),
        package: 'fushi',
        flutterArgs: const <String>[],
        log: logs.add,
      );
      recalled
        ..passedIn(batch(<String, String>{a: '+'}), <String>[
          a,
        ], looks(<String>[a]))
        ..complete = true;
      final SuiteInputs? reopened = await SuiteInputs.openCheckout(
        spelling,
        recalled.tree,
      );
      expect(reopened, isNotNull, reason: spelling);
      recalled.remember(before: reopened);
      expect(
        logs.join('\n'),
        isNot(contains('changed while it ran')),
        reason: 'spelling=$spelling logs=$logs',
      );
      expect((await c.memory(store)).lookUp(units).keys, <String>[
        a,
      ], reason: 'spelling=$spelling logs=$logs');
    }
  });

  test(
    'changed while it ran lists the changed file names instead of leaving them blank',
    () async {
      Future<String> runAndEdit(
        void Function() edit, {
        List<SuiteReads>? reads,
      }) async {
        if (store.existsSync()) store.deleteSync(recursive: true);
        final List<String> logs = <String>[];
        final SuiteMemory m = await c.memory(store, log: logs.add);
        m.lookUp(<DistUnit>[suiteUnit(a)]);
        m.passedIn(batch(<String, String>{a: '+'}), <String>[
          a,
        ], reads ?? looks(<String>[a]));
        edit();
        m
          ..complete = true
          ..remember(after: await c.inputs());
        return logs.join('\n');
      }

      // Direct compiled file edited.
      final String direct = await runAndEdit(
        () => c.write('fushi/$a', '// edited\n'),
      );
      expect(direct, contains('not remembered, changed while it ran'));
      expect(direct, contains('fushi/$a'));
      expect(direct, isNot(contains('$a: )')));

      // Restore a_test.dart and edit a transitive compiled dependency.
      c.write('fushi/$a', "import 'package:eng/eng.dart';\n");
      final String transitive = await runAndEdit(
        () =>
            c.write('packages/eng/lib/src/deep.dart', 'const int deep = 2;\n'),
      );
      expect(transitive, contains('not remembered, changed while it ran'));
      expect(transitive, contains('packages/eng/lib/src/deep.dart'));

      // Runtime-read file edited.
      final String runtimeRead = await runAndEdit(
        () => c.write('docs/note.md', 'changed at runtime'),
      );
      expect(runtimeRead, contains('not remembered, changed while it ran'));
      expect(runtimeRead, contains('docs/note.md'));

      // File added in a listed directory.
      final String listed = await runAndEdit(
        () => c.write('fushi/assets/three.txt', '3'),
        reads: <SuiteReads>[
          suiteLooks(
            suite: '/n/fushi/$a',
            looks: <SuiteLook, List<String>>{
              SuiteLook.listed: <String>['fushi/assets'],
            },
          ),
        ],
      );
      expect(listed, contains('not remembered, changed while it ran'));
      expect(listed, contains('fushi/assets/three.txt'));

      // Common input changed (patch file under ci/patches).
      final String common = await runAndEdit(
        () => c.write('ci/patches/x.patch', 'patch'),
      );
      expect(common, contains('not remembered, changed while it ran'));
      expect(common, contains('ci/patches/x.patch'));

      // Recalled key mismatch (package_config.json changed between recall and remember).
      final List<DistUnit> units = <DistUnit>[suiteUnit(a)];
      final SuiteMemory other = await c.memory(store);
      final List<String> recallLogs = <String>[];
      final SuiteMemory recalled = SuiteMemory.recalled(
        SuiteRecall.fromJson(
          jsonDecode(jsonEncode(other.recall(units).toJson()))
              as Map<String, Object?>,
        ),
        units: units,
        tree: other.tree,
        store: SuiteResultStore(store),
        package: 'fushi',
        flutterArgs: const <String>[],
        log: recallLogs.add,
      );
      recalled
        ..passedIn(batch(<String, String>{a: '+'}), <String>[
          a,
        ], looks(<String>[a]))
        ..complete = true;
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
          ],
        }),
      );
      recalled.remember(
        before: await SuiteInputs.openCheckout(c.path, recalled.tree),
      );
      final String recallLog = recallLogs.join('\n');
      expect(recallLog, contains('not remembered, changed while it ran'));
      expect(recallLog, contains('.dart_tool/package_config.json'));
      expect(recallLog, isNot(contains('$a: )')));
    },
  );

  test('edited while it ran: only the suites whose inputs stayed', () async {
    final SuiteMemory m = await c.memory(store);
    m.lookUp(<DistUnit>[suiteUnit(a), suiteUnit(b)]);
    m.passedIn(batch(<String, String>{a: '+', b: '+'}), <String>[
      a,
      b,
    ], looks(<String>[a, b]));
    c.write('fushi/test/a_test.dart', '// edited meanwhile\n');
    m
      ..complete = true
      ..remember(after: await c.inputs());
    c.write('fushi/test/a_test.dart', "import 'package:eng/eng.dart';\n");
    expect(
      (await c.memory(
        store,
      )).lookUp(<DistUnit>[suiteUnit(a), suiteUnit(b)]).keys,
      <String>[b],
    );
  });

  test(
    'old and damaged entries answer nothing; writers do not collide',
    () async {
      expect(
        await after(<String, String>{
          a: '+',
        }, now: DateTime.now().add(kSuiteResultTtl + const Duration(hours: 1))),
        isEmpty,
      );
      for (final File f in store.listSync().whereType<File>()) {
        f.writeAsBytesSync(f.readAsBytesSync().take(20).toList());
      }
      expect((await c.memory(store)).lookUp(<DistUnit>[suiteUnit(a)]), isEmpty);
      // The same green twice, over the damaged one.
      await after(<String, String>{a: '+'});
      expect(await after(<String, String>{a: '+'}), <String>{a});
      expect(store.listSync(), hasLength(1));
    },
  );

  test('the directory stays within its bounds, least used first', () {
    expect(
      kDiskKeptState.keys,
      containsAll(<String>[kSuiteResultDir, kSuiteEdgesFile]),
    );
    store.createSync();
    final DateTime now = DateTime.now();
    for (int i = 0; i < 10; i++) {
      File('${store.path}/k$i.d')
        ..writeAsBytesSync(List<int>.filled(100, 0))
        ..setLastModifiedSync(now.subtract(Duration(hours: i)));
    }
    File('${store.path}/old.d')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(now.subtract(const Duration(days: 8)));
    File('${store.path}/k.d.1.tmp')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(now.subtract(const Duration(hours: 2)));
    SuiteResultStore(store).sweep(now: now, maxBytes: 800);
    expect(
      <String>{
        for (final FileSystemEntity f in store.listSync())
          f.uri.pathSegments.last,
      },
      <String>{for (int i = 0; i < 6; i++) 'k$i.d'},
    );
  });

  test('deleting a file in a declared asset directory with a stale '
      'AssetManifest.bin on disk never pollutes another worktree\'s green '
      'cache', () async {
    const String pubspec = 'name: fushi\nflutter:\n  assets: [assets/]\n';
    c.write('fushi/pubspec.yaml', pubspec);
    // Stale manifest written before fushi/assets/two.txt was deleted.
    c.writeAssetManifest(<String, List<String>>{
      'assets/one.txt': <String>['assets/one.txt'],
      'assets/two.txt': <String>['assets/two.txt'],
    });
    c.delete('fushi/assets/two.txt');

    final SuiteMemory staleRun = await c.memory(store);
    staleRun.lookUp(<DistUnit>[suiteUnit(a)]);
    staleRun.passedIn(
      batch(<String, String>{a: '+'}),
      <String>[a],
      <SuiteReads>[
        suiteLooks(
          suite: '/n/fushi/$a',
          looks: <SuiteLook, List<String>>{
            SuiteLook.read: <String>[
              'fushi/build/unit_test_assets/AssetManifest.bin',
            ],
          },
          bundle: c.bundleOnDisk(),
        ),
      ],
    );
    staleRun
      ..complete = true
      ..remember();
    expect(staleRun.sawStaleBundle, isTrue);

    // Asked before the next run: that one does not start on it again.
    bool anew() =>
        File('${c.path}/fushi/pubspec.yaml').lastModifiedSync().isAfter(
          File(
            '${c.path}/fushi/build/unit_test_assets/AssetManifest.bin',
          ).lastModifiedSync(),
        );
    expect(anew(), isFalse);
    await recallAside(
      root: c.path,
      tree: staleRun.tree,
      edgeCache: File('${tmp.path}/edges.json'),
      store: store,
      package: 'fushi',
      flutterArgs: const <String>[],
      units: <DistUnit>[suiteUnit(a)],
      log: (_) {},
    );
    expect(anew(), isTrue);

    // A second worktree on the exact same tree (without two.txt, clean disk)
    // must NOT inherit the stale-manifest green.
    final SuiteCheckout other = SuiteCheckout(
      Directory('${tmp.path}/other')..createSync(),
    );
    other.write('fushi/pubspec.yaml', pubspec);
    other.delete('fushi/assets/two.txt');
    expect(
      (await other.memory(store)).lookUp(<DistUnit>[suiteUnit(a)]),
      isEmpty,
    );

    // Once AssetManifest.bin on disk is rebuilt to match the current files,
    // remembering succeeds and the other worktree reuses the green.
    c.writeAssetManifest(<String, List<String>>{
      'assets/one.txt': <String>['assets/one.txt'],
    });
    final SuiteMemory freshRun = await c.memory(store);
    freshRun.lookUp(<DistUnit>[suiteUnit(a)]);
    freshRun.passedIn(
      batch(<String, String>{a: '+'}),
      <String>[a],
      <SuiteReads>[
        suiteLooks(
          suite: '/n/fushi/$a',
          looks: <SuiteLook, List<String>>{
            SuiteLook.read: <String>[
              'fushi/build/unit_test_assets/AssetManifest.bin',
            ],
          },
          bundle: c.bundleOnDisk(),
        ),
      ],
    );
    freshRun
      ..complete = true
      ..remember();
    expect(freshRun.sawStaleBundle, isFalse);
    expect(
      (await other.memory(store)).lookUp(<DistUnit>[suiteUnit(a)]).keys,
      <String>[a],
    );
  });
}
