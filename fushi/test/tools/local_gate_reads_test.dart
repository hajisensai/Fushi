// tests-for-changes: tools/browser-extension/** test/js/** fushi/i18n_src/** fushi/lib/src/models/theme_notifier.dart fushi/lib/src/utils/popup_theme_css.dart
// The browser-extension gate result is keyed by what its node processes were
// seen to read (tool/test_flow/local_gate_reads.dart): a change to any file
// the run read -- wherever it is -- runs it again, with no input list to keep.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/local_gate_reads.dart';
import '../../tool/test_flow/local_gate_reuse.dart';

const String _lsTree = '''
100644 blob 1111111111111111111111111111111111111111\ttools/browser-extension/a.test.js
100644 blob 2222222222222222222222222222222222222222\tfushi/lib/src/models/theme_notifier.dart
100644 blob 3333333333333333333333333333333333333333\tfushi/lib/i18n/strings.i18n.json
100644 blob 4444444444444444444444444444444444444444\tfushi/lib/a.dart
100644 blob 5555555555555555555555555555555555555555\tdocs/x.md
''';

String _with(String path, String oid) => const LineSplitter()
    .convert(_lsTree)
    .map(
      (String l) =>
          l.endsWith('\t$path') ? '100644 blob ${oid * 40}\t$path' : l,
    )
    .join('\n');

String _plus(String path) => '${_lsTree}100644 blob ${'9' * 40}\t$path\n';

final GateReads _reads = GateReads(
  paths: <String>[
    'fushi/lib/src/models/theme_notifier.dart',
    'fushi/lib/i18n',
    'fushi/lib/missing.dart',
  ],
  trees: const <String>[],
);

String _key(String lsTree, {GateReads? reads, String toolchain = 'node 24'}) =>
    gateObservedKey(
      item: 'browser-extension',
      tree: GateTree.parse(lsTree),
      toolchain: toolchain,
      reads: reads ?? _reads,
      version: kLocalGateRecordVersion,
    );

GateRecord _record(GateItemRecord item, {String mergeBase = 'm'}) => GateRecord(
  sha: 'a' * 40,
  mergeBase: mergeBase,
  at: DateTime(2026, 12, 9),
  items: <String, GateItemRecord>{'browser-extension': item},
  gateCode: 'g',
);

void main() {
  group('tree state', () {
    test('a file, a directory and an absent path', () {
      final GateTree t = GateTree.parse(_lsTree);
      expect(t.stateOf('fushi/lib/a.dart'), 'f 100644 blob ${'4' * 40}');
      expect(t.stateOf('fushi/lib'), 'd a.dart|i18n/|src/');
      expect(t.stateOf('.'), 'd docs/|fushi/|tools/');
      expect(t.stateOf('fushi/lib/missing.dart'), '-');
      expect(t.has('fushi/lib/i18n'), isTrue);
      expect(t.has('fushi/lib/missing.dart'), isFalse);
    });
  });

  group('observed key', () {
    test('changes exactly when something the run read changes', () {
      final String base = _key(_lsTree);
      // Read files outside the extension tree (BUG: theme_notifier.dart was
      // in no input list and its change re-used a stale result).
      expect(
        _key(_with('fushi/lib/src/models/theme_notifier.dart', 'b')),
        isNot(base),
      );
      // A listed directory gains a file.
      expect(_key(_plus('fushi/lib/i18n/strings_xx.i18n.json')), isNot(base));
      // A probed path that was absent appears.
      expect(_key(_plus('fushi/lib/missing.dart')), isNot(base));
      // The tree the gate enumerates the suites from, read or not.
      expect(
        _key(_with('tools/browser-extension/a.test.js', 'c')),
        isNot(base),
      );
      // BUG-6498: the JS manifest, suites and fixtures are gate inputs
      // even if no process from the reusable checks opened them.
      expect(_key(_plus('test/js/package.json')), isNot(base));
      expect(_key(_plus('test/js/new.test.mjs')), isNot(base));
      expect(_key(_plus('test/js/fixtures/case.js')), isNot(base));
      // Nothing the run read.
      expect(_key(_with('fushi/lib/a.dart', 'd')), base);
      expect(_key(_with('docs/x.md', 'e')), base);
      expect(_key(_lsTree, toolchain: 'node 22'), isNot(base));
    });

    test('a recursively read tree is keyed by every file under it', () {
      final GateReads r = GateReads(
        paths: const <String>[],
        trees: <String>['fushi/lib'],
      );
      final String base = _key(_lsTree, reads: r);
      expect(
        _key(_with('fushi/lib/i18n/strings.i18n.json', 'f'), reads: r),
        isNot(base),
      );
      expect(_key(_with('docs/x.md', 'f'), reads: r), base);
    });
  });

  group('re-use', () {
    final String key = _key(_lsTree);

    test('answers when the observed reads are unchanged at the head', () {
      final List<GateRecord> records = <GateRecord>[
        _record(
          GateItemRecord(ok: true, summary: 's', key: key, reads: _reads),
        ),
      ];
      GateRecord? reuse(String lsTree) => reusableByReads(
        records,
        'browser-extension',
        tree: GateTree.parse(lsTree),
        toolchain: 'node 24',
        mergeBase: 'm',
      );
      expect(reuse(_with('fushi/lib/a.dart', 'd')), isNotNull);
      expect(
        reuse(_with('fushi/lib/src/models/theme_notifier.dart', 'b')),
        isNull,
      );
    });

    test('a record without observed reads never answers', () {
      for (final GateItemRecord i in <GateItemRecord>[
        GateItemRecord(ok: true, summary: 's', key: key),
        GateItemRecord(ok: true, summary: 's', reads: _reads),
        GateItemRecord(ok: false, summary: 's', key: key, reads: _reads),
      ]) {
        expect(
          reusableByReads(
            <GateRecord>[_record(i)],
            'browser-extension',
            tree: GateTree.parse(_lsTree),
            toolchain: 'node 24',
            mergeBase: 'm',
          ),
          isNull,
        );
      }
    });

    test('the reads survive the record file', () {
      final GateItemRecord i = GateItemRecord(
        ok: true,
        summary: 's',
        key: key,
        reads: _reads,
      );
      final GateItemRecord back = GateItemRecord.fromJson(
        jsonDecode(jsonEncode(i.toJson())) as Map<String, Object?>,
      );
      expect(back.reads!.paths, _reads.paths);
      expect(back.key, key);
    });
  });

  group('collecting', () {
    late Directory tmp;
    late Directory out;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gate_reads_');
      out = Directory('${tmp.path}/obs/reads')..createSync(recursive: true);
      Directory('${tmp.path}/wt').createSync();
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    GateReadsResult collect() => collectGateReads(
      dir: Directory('${tmp.path}/obs'),
      workdir: '${tmp.path}/wt',
      tree: GateTree.parse(_lsTree),
    );

    test('every started process reported: its reads', () {
      File('${out.path}/1.start').writeAsStringSync('');
      File(
        '${out.path}/1.reads',
      ).writeAsStringSync('p\tfushi/lib/i18n\nt\tfushi/lib\n');
      final GateReadsResult r = collect();
      expect(r.blind, isNull);
      expect(r.reads!.paths, <String>['fushi/lib/i18n']);
      expect(r.reads!.trees, <String>['fushi/lib']);
    });

    test('a process that never reported, or saw only part: no reads', () {
      File('${out.path}/1.start').writeAsStringSync('');
      File('${out.path}/1.reads').writeAsStringSync('p\tfushi/lib/i18n\n');
      File('${out.path}/2.start').writeAsStringSync('');
      expect(collect().reads, isNull);
      File('${out.path}/2.reads').writeAsStringSync('!\tno hooks\n');
      expect(collect().blind, 'no hooks');
      Directory(out.path).deleteSync(recursive: true);
      Directory(out.path).createSync();
      expect(collect().reads, isNull, reason: 'no process at all');
    });

    test('a read of a path the commit does not track but the worktree has: '
        'no reads', () {
      File('${tmp.path}/wt/generated.g.dart').writeAsStringSync('x');
      File('${out.path}/1.start').writeAsStringSync('');
      File(
        '${out.path}/1.reads',
      ).writeAsStringSync('p\tgenerated.g.dart\np\tfushi/lib/missing.dart\n');
      final GateReadsResult r = collect();
      expect(r.reads, isNull);
      expect(r.blind, contains('generated.g.dart'));
    });
  });

  group('recorder on the real suites', () {
    final String repo = Directory.current.parent.path.replaceAll(r'\', '/');
    final ProcessResult node = Process.runSync('node', <String>[
      '-e',
      'process.stdout.write(String(typeof require("node:module").registerHooks))',
    ]);
    final bool usable = node.exitCode == 0 && '${node.stdout}' == 'function';

    test(
      'sees what the extension reads outside its own tree, however the '
      'path is built',
      () {
        final Directory obs = Directory.systemTemp.createTempSync(
          'gate_reads_real_',
        );
        addTearDown(() => obs.deleteSync(recursive: true));
        final Map<String, String> env = gateReadRecorderEnv(
          dir: obs,
          root: repo,
        );
        final ProcessResult mirror = Process.runSync(
          'node',
          <String>[
            'tools/browser-extension/scripts/sync-mirrors.mjs',
            '--check',
          ],
          workingDirectory: repo,
          environment: env,
        );
        final ProcessResult tests = Process.runSync(
          'node',
          <String>['--test', 'theme-palette.test.js', 'i18n.test.js'],
          workingDirectory: '$repo/tools/browser-extension',
          environment: env,
        );
        // Their verdicts are the gate's business; only what they read counts.
        expect(mirror.exitCode, isNot(127));
        expect(tests.exitCode, isNot(127));
        final GateTree tree = GateTree.parse(
          '${Process.runSync('git', <String>['ls-tree', '-r', '--full-tree', 'HEAD'], workingDirectory: repo).stdout}',
        );
        final GateReadsResult r = collectGateReads(
          dir: obs,
          workdir: repo,
          tree: tree,
        );
        expect(r.blind, isNull);
        // The four inputs the hand-written list missed.
        expect(
          r.reads!.paths,
          containsAll(<String>[
            'fushi/i18n_src',
            'fushi/lib/src/models/theme_notifier.dart',
            'fushi/lib/src/utils/popup_theme_css.dart',
            'packages/fushi_server/lib/src/admin/web_kit.g.dart',
            'tools/browser-extension/theme-palette.test.js',
          ]),
        );
        // ...and so a change to one of them changes the key.
        final String key = gateObservedKey(
          item: 'browser-extension',
          tree: tree,
          toolchain: 't',
          reads: r.reads!,
          version: kLocalGateRecordVersion,
        );
        const String path = 'fushi/lib/src/models/theme_notifier.dart';
        final String changed = const LineSplitter()
            .convert(
              '${Process.runSync('git', <String>['ls-tree', '-r', '--full-tree', 'HEAD'], workingDirectory: repo).stdout}',
            )
            .map(
              (String l) =>
                  l.endsWith('\t$path') ? '100644 blob ${'0' * 40}\t$path' : l,
            )
            .join('\n');
        expect(
          gateObservedKey(
            item: 'browser-extension',
            tree: GateTree.parse(changed),
            toolchain: 't',
            reads: r.reads!,
            version: kLocalGateRecordVersion,
          ),
          isNot(key),
        );
      },
      skip: usable ? false : 'needs node with module.registerHooks',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}
