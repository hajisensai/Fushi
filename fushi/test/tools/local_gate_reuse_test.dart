// tests-for-changes: tools/browser-extension/** fushi/**/*.dart packages/**/*.dart fushi/pubspec.yaml packages/*/pubspec.yaml
// Re-using merge gate results (tool/test_flow/local_gate_reuse.dart): a result
// answers for a new head only when what it read is the same; and the input
// sets the keys are built from still cover what the items really read.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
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
    }) => GateRecord(
      sha: sha,
      mergeBase: mb,
      at: DateTime.utc(2026, 12, 8, 0, minute),
      items: items,
    );
    const GateRed old = GateRed(
      item: 'tests',
      subject: 'test/r_test.dart',
      detail: 'test: r',
      kind: GateRedKind.preexisting,
      why: '',
      node: 'local',
    );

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
      final List<GateRecord> all = readGateRecords(dir);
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
