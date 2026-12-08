// tests-for-changes: tools/browser-extension/** fushi/** packages/**
// Re-using merge gate results (tool/test_flow/local_gate_reuse.dart): a result
// answers for a new head only when what it read is the same; and the input
// sets the keys are built from still cover what the items really read.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/sched/sched_dist_job.dart' show schedDiscoverSuites;
import '../../tool/test_flow/local_gate_baseline.dart';
import '../../tool/test_flow/local_gate_reuse.dart';
import '../../tool/tests_for_changes.dart' show RepoFs;

const String _tree = '''
100644 blob 1111111111111111111111111111111111111111\tdocs/bugs/BUG-1-x.md
100644 blob 2222222222222222222222222222222222222222\tfushi/lib/a.dart
100644 blob 3333333333333333333333333333333333333333\tfushi/pubspec.yaml
100644 blob 4444444444444444444444444444444444444444\ttools/browser-extension/x.js
100644 blob 5555555555555555555555555555555555555555\tREADME.md
100644 blob 6666666666666666666666666666666666666666\tfushi/assets/notes.md
''';

String _with(String path, String oid) => _tree
    .split('\n')
    .map(
      (String l) =>
          l.endsWith('\t$path') ? '100644 blob ${oid * 40}\t$path' : l,
    )
    .join('\n');

/// [path] (`/`-separated) with `.` / `..` segments resolved.
String _normalize(String path) {
  final List<String> out = <String>[];
  for (final String s in path.split('/')) {
    if (s == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else if (s != '.' && s.isNotEmpty) {
      out.add(s);
    }
  }
  return '${path.startsWith('/') ? '/' : ''}${out.join('/')}';
}

String _key(String item, String tree, {String toolchain = 'dart 3'}) =>
    gateItemKey(item: item, lsTree: tree, toolchain: toolchain);

void main() {
  group('inputs', () {
    test('documentation paths', () {
      for (final String p in <String>[
        'docs/bugs/BUG-1-x.md',
        '.github/workflows/main.yml',
        '.claude/agents/worker.md',
        'README.md',
        'CLAUDE.md',
      ]) {
        expect(isGateDocsPath(p), isTrue, reason: p);
      }
      for (final String p in <String>[
        'fushi/assets/notes.md',
        'packages/fushi_core/README.md',
        'fushi/lib/a.dart',
        'tool/bug.dart',
      ]) {
        expect(isGateDocsPath(p), isFalse, reason: p);
      }
    });

    test('a BUG note changes no keyed item; a Dart change changes analyze '
        'and format, not the extension', () {
      final String docs = _with('docs/bugs/BUG-1-x.md', 'a');
      final String code = _with('fushi/lib/a.dart', 'b');
      final String asset = _with('fushi/assets/notes.md', 'c');
      for (final String item in kGateKeyedItems) {
        expect(_key(item, docs), _key(item, _tree), reason: item);
      }
      expect(_key('analyze', code), isNot(_key('analyze', _tree)));
      expect(_key('format', code), isNot(_key('format', _tree)));
      expect(_key('browser-extension', code), _key('browser-extension', _tree));
      // The analyzer reads asset files (asset_does_not_exist).
      expect(_key('analyze', asset), isNot(_key('analyze', _tree)));
      expect(
        _key('browser-extension', _with('tools/browser-extension/x.js', 'd')),
        isNot(_key('browser-extension', _tree)),
      );
    });

    test('the toolchain is part of the key', () {
      expect(
        _key('format', _tree, toolchain: 'dart 3.10'),
        isNot(_key('format', _tree, toolchain: 'dart 3.11')),
      );
    });
  });

  group('records', () {
    GateRecord rec(
      String sha,
      String mb,
      Map<String, GateItemRecord> items, {
      int minute = 0,
      String gateCode = 'g',
    }) => GateRecord(
      sha: sha,
      mergeBase: mb,
      at: DateTime.utc(2026, 12, 8, 0, minute),
      items: items,
      gateCode: gateCode,
    );
    const GateRed old = GateRed(
      item: 'tests',
      subject: 'test/r_test.dart',
      detail: 'test: r',
      kind: GateRedKind.preexisting,
      why: '',
      node: 'local',
    );

    test('only records of the same gate code are read', () {
      final Directory dir = Directory.systemTemp.createTempSync('gate_rec_');
      addTearDown(() => dir.deleteSync(recursive: true));
      const Map<String, GateItemRecord> items = <String, GateItemRecord>{
        'analyze': GateItemRecord(ok: true, summary: 's', key: 'k'),
      };
      writeGateRecord(dir, rec('a' * 40, 'm' * 40, items, gateCode: 'old'));
      writeGateRecord(dir, rec('b' * 40, 'm' * 40, items));
      expect(
        readGateRecords(dir, gateCode: 'g').map((GateRecord r) => r.sha),
        <String>['b' * 40],
      );
      expect(
        readGateRecords(dir, gateCode: 'old').map((GateRecord r) => r.sha),
        <String>['a' * 40],
      );
    });

    test('the gate code hash covers what the entry reaches by relative '
        'import, by content, wherever it is', () {
      String hashOf(Directory d) => gateCodeHash(File('${d.path}/gate.dart'));
      Directory tree(String lib) {
        final Directory d = Directory.systemTemp.createTempSync('gate_code_');
        addTearDown(() => d.deleteSync(recursive: true));
        File('${d.path}/gate.dart').writeAsStringSync(
          "import 'dart:io';\nimport 'flow/judge.dart';\nvoid main() {}\n",
        );
        File('${d.path}/flow/judge.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync("export '../shared.dart';\n$lib\n");
        File('${d.path}/shared.dart').writeAsStringSync('// shared\n');
        File('${d.path}/unrelated.dart').writeAsStringSync('// other\n');
        return d;
      }

      final Directory a = tree('bool judge() => true;');
      final Directory b = tree('bool judge() => true;');
      final Directory c = tree('bool judge() => false;');
      expect(hashOf(a), hashOf(b));
      expect(hashOf(a), isNot(hashOf(c)));
      // A file reached through an export counts; one not reached does not.
      final String before = hashOf(a);
      File('${a.path}/unrelated.dart').writeAsStringSync('// changed\n');
      expect(hashOf(a), before);
      File('${a.path}/shared.dart').writeAsStringSync('// changed\n');
      expect(hashOf(a), isNot(before));
      // The real gate's closure reaches its judging code.
      expect(gateCodeHash(File('tool/local_gate.dart')), hasLength(64));
    });

    test('round trip through the record directory, newest first', () {
      final Directory dir = Directory.systemTemp.createTempSync('gate_rec_');
      addTearDown(() => dir.deleteSync(recursive: true));
      writeGateRecord(
        dir,
        rec('a' * 40, 'm' * 40, <String, GateItemRecord>{
          'analyze': const GateItemRecord(ok: true, summary: 's', key: 'k'),
        }),
      );
      writeGateRecord(
        dir,
        rec('b' * 40, 'm' * 40, <String, GateItemRecord>{
          'tests': const GateItemRecord(
            ok: true,
            summary: 't',
            suites: <String, String>{'test/r_test.dart': kSuitePreexisting},
            reds: <GateRed>[old],
          ),
          'packages': const GateItemRecord(
            ok: true,
            summary: 'p',
            packages: <String, GateItemRecord>{
              'packages/x': GateItemRecord(
                ok: true,
                summary: 'x',
                suites: <String, String>{'test/x_test.dart': kSuitePass},
              ),
            },
          ),
        }, minute: 1),
      );
      final List<GateRecord> all = readGateRecords(dir, gateCode: 'g');
      expect(all.map((GateRecord r) => r.sha.substring(0, 1)), <String>[
        'b',
        'a',
      ]);
      expect(all.first.items['tests']!.reds.single.subject, old.subject);
      expect(all.first.items['tests']!.reds.single.node, 'local');
      expect(
        all.first.items['packages']!.packages['packages/x']!.suites,
        <String, String>{'test/x_test.dart': kSuitePass},
      );
    });

    test('by key: green with the same key; not red, not another key, and a '
        'result with pre-existing reds only for the same merge base', () {
      final List<GateRecord> records = <GateRecord>[
        rec('r' * 40, 'm' * 40, <String, GateItemRecord>{
          'analyze': const GateItemRecord(ok: false, summary: '', key: 'k'),
        }, minute: 3),
        rec('o' * 40, 'm' * 40, <String, GateItemRecord>{
          'analyze': const GateItemRecord(
            ok: true,
            summary: '',
            key: 'k',
            reds: <GateRed>[old],
          ),
        }, minute: 2),
        rec('g' * 40, 'n' * 40, <String, GateItemRecord>{
          'analyze': const GateItemRecord(ok: true, summary: '', key: 'k'),
        }, minute: 1),
      ];
      expect(
        reusableByKey(records, 'analyze', 'k', mergeBase: 'm' * 40)?.sha,
        'o' * 40,
      );
      expect(
        reusableByKey(records, 'analyze', 'k', mergeBase: 'x' * 40)?.sha,
        'g' * 40,
      );
      expect(
        reusableByKey(records, 'analyze', 'other', mergeBase: 'm' * 40),
        isNull,
      );
    });

    test('suites: hit when only documentation changed and the change selects '
        'none of them', () {
      final Map<String, String> got = reusableSuites(
        selected: <String>[
          'test/a_test.dart',
          'test/bugs_guard_test.dart',
          'test/r_test.dart',
          'test/red_test.dart',
          'test/l_test.dart',
          'test/new_test.dart',
        ],
        prior: <String, String>{
          'test/a_test.dart': kSuitePass,
          'test/bugs_guard_test.dart': kSuitePass,
          'test/r_test.dart': kSuitePreexisting,
          'test/red_test.dart': kSuiteRed,
          'test/l_test.dart': kSuiteLeftToCi,
        },
        priorMergeBase: 'm',
        mergeBase: 'm',
        changedSince: <String>['docs/bugs/BUG-1-x.md'],
        affected: <String>{'test/bugs_guard_test.dart'},
      );
      expect(got, <String, String>{
        'test/a_test.dart': kSuitePass,
        'test/r_test.dart': kSuitePreexisting,
        'test/l_test.dart': kSuiteLeftToCi,
      });
    });

    test('suites: miss on any non-documentation change; a pre-existing red '
        'only for the same merge base', () {
      final Map<String, String> prior = <String, String>{
        'test/a_test.dart': kSuitePass,
        'test/r_test.dart': kSuitePreexisting,
      };
      expect(
        reusableSuites(
          selected: prior.keys,
          prior: prior,
          priorMergeBase: 'm',
          mergeBase: 'm',
          changedSince: <String>['docs/x.md', 'fushi/lib/a.dart'],
          affected: const <String>{},
        ),
        isEmpty,
      );
      expect(
        reusableSuites(
          selected: prior.keys,
          prior: prior,
          priorMergeBase: 'm',
          mergeBase: 'n',
          changedSince: const <String>[],
          affected: const <String>{},
        ),
        <String, String>{'test/a_test.dart': kSuitePass},
      );
    });

    test('a package re-run covers its every suite, not the recorded ones: '
        'suites without a fair run are run, never counted as reused', () {
      // packages/fushi_cli: 40 suites; 30 ran green, 6 were infrastructure
      // failures (ssh 255), 2 handed back unplaceable, 2 never reached
      // batches.jsonl (dist_test crashed). Then a docs-only commit.
      final Directory pkg = Directory.systemTemp.createTempSync('lg_pkg_');
      addTearDown(() => pkg.deleteSync(recursive: true));
      final List<String> names = <String>[
        for (int i = 0; i < 40; i++)
          i.isEven ? 'test/s${i}_test.dart' : 'test/sub/s${i}_test.dart',
      ];
      for (final String n in names) {
        File('${pkg.path}/$n')
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}\n');
      }
      File('${pkg.path}/test/helper.dart').writeAsStringSync('');
      final List<String> all = schedDiscoverSuites(pkg.path, const <String>[
        'test',
      ]).keys.toList();
      expect(all, hasLength(40));
      final GateDistRun head = GateDistRun(
        suites: <String, GateSuiteRun>{
          for (final String s in all.take(30))
            s: GateSuiteRun(suite: s, node: 'self-linux', ok: true),
        },
        reruns: const <String, List<GateSuiteRun>>{},
        noFairRun: all.skip(30).take(6).toSet(),
        leftToCi: const <String>{},
        unplaceable: all.skip(36).take(2).toSet(),
      );
      // The record as the gate writes it, through its JSON.
      final GateItemRecord was = GateItemRecord.fromJson(
        jsonDecode(
              jsonEncode(
                GateItemRecord(
                  ok: false,
                  summary: '',
                  suites: gateSuiteStatuses(head, const <String, String>{}),
                ).toJson(),
              ),
            )
            as Map<String, Object?>,
      );
      expect(was.suites, hasLength(30));

      final ({Map<String, String> reused, List<String> run}) plan =
          planGateSuites(
            all: all,
            prior: was.suites,
            priorMergeBase: 'm',
            mergeBase: 'm',
            changedSince: const <String>['docs/bugs/BUG-1-x.md'],
            affected: const <String>{},
          );
      expect(plan.reused.keys, all.take(30));
      expect(plan.run, all.skip(30));

      // The same commit again (nothing changed since): still those 10.
      expect(
        planGateSuites(
          all: all,
          prior: was.suites,
          priorMergeBase: 'm',
          mergeBase: 'm',
          changedSince: const <String>[],
          affected: const <String>{},
        ).run,
        all.skip(30),
      );
      // No usable record: everything runs.
      expect(
        planGateSuites(
          all: all,
          prior: null,
          priorMergeBase: '',
          mergeBase: 'm',
          changedSince: const <String>[],
          affected: const <String>{},
        ).run,
        all,
      );
    });
  });

  group('package inputs', () {
    test('a package re-runs for its own files, any code, or a doc its '
        'sources name', () {
      final Directory root = Directory.systemTemp.createTempSync('gate_pkg_');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final String f in <String>[
        'fushi/pubspec.yaml',
        'docs/agent/gaps.md',
        'docs/other.md',
        'native/x/Cargo.toml',
        'packages/p/pubspec.yaml',
        'packages/q/pubspec.yaml',
        'packages/r/pubspec.yaml',
        'packages/s/pubspec.yaml',
        'packages/t/pubspec.yaml',
      ]) {
        File('${root.path}/$f')
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
      }
      File('${root.path}/packages/p/test/g_test.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("const String doc = '../../docs/agent/gaps.md';\n");
      final RepoFs fs = RepoFs(root);
      expect(
        packageReadsChanged('packages/p', <String>['docs/agent/gaps.md'], fs),
        isTrue,
      );
      expect(
        packageReadsChanged('packages/p', <String>['docs/other.md'], fs),
        isFalse,
      );
      expect(
        packageReadsChanged('packages/p', <String>[
          'packages/p/lib/a.dart',
        ], fs),
        isTrue,
      );
      expect(
        packageReadsChanged('packages/p', <String>['fushi/lib/a.dart'], fs),
        isTrue,
      );
    });
  });

  group('the input sets still cover what the items read', () {
    // Test cwd is fushi/.
    final String repo = Directory.current.parent.path.replaceAll(r'\', '/');

    test('nothing the app or a package compiles reaches a documentation '
        'path (so analyze may leave them out)', () {
      final List<String> offenders = <String>[];
      final RegExp reach = RegExp(
        r'''(?:import|export|part)\s+['"][^'"]*\.\./(?:docs|\.github|\.claude)/|path:\s*\S*\.\./(?:docs|\.github|\.claude)/|^\s*-\s*\S*\.\./(?:docs|\.github|\.claude)/''',
        multiLine: true,
      );
      int scanned = 0;
      for (final String top in <String>['fushi', 'packages']) {
        for (final FileSystemEntity e in Directory(
          '$repo/$top',
        ).listSync(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          final String p = e.path.replaceAll(r'\', '/');
          if (p.contains('/.dart_tool/') ||
              p.contains('/build/') ||
              p.contains('/node_modules/')) {
            continue;
          }
          if (!p.endsWith('.dart') && !p.endsWith('/pubspec.yaml')) continue;
          scanned++;
          if (reach.hasMatch(e.readAsStringSync())) offenders.add(p);
        }
      }
      expect(scanned, greaterThan(1000));
      expect(
        offenders,
        isEmpty,
        reason:
            'these compile / declare a path under docs/, .github/ or '
            '.claude/; local_gate_reuse.dart isGateDocsPath leaves those out '
            'of the analyze key, so a change there would re-use a stale '
            'analyze result',
      );
    });

    test('the extension suites and mirror script read nothing outside the '
        'browser-extension inputs', () {
      final Directory ext = Directory('$repo/tools/browser-extension');
      final RegExp rel = RegExp(r'''['"`]((?:\.\./)+[^'"`\s]+)['"`]''');
      final List<String> outside = <String>[];
      final List<File> sources = <File>[
        for (final FileSystemEntity e in ext.listSync())
          if (e is File && e.path.endsWith('.test.js')) e,
        File('${ext.path}/scripts/sync-mirrors.mjs'),
      ];
      expect(sources.length, greaterThan(3));
      for (final File f in sources) {
        final String dir = f.parent.path.replaceAll(r'\', '/');
        for (final RegExpMatch m in rel.allMatches(f.readAsStringSync())) {
          final String target = _normalize('$dir/${m.group(1)}');
          if (!target.startsWith(repo)) continue;
          final String inRepo = target.substring(repo.length + 1);
          if (!File(target).existsSync() && !Directory(target).existsSync()) {
            continue;
          }
          if (!gateItemReads('browser-extension', inRepo) &&
              !gateItemReads('browser-extension', '$inRepo/')) {
            outside.add('${f.path}: $inRepo');
          }
        }
      }
      expect(
        outside,
        isEmpty,
        reason:
            'add these to kBrowserExtensionInputs (local_gate_reuse.dart), '
            'or the extension result is re-used after they change',
      );
    });
  });
}
