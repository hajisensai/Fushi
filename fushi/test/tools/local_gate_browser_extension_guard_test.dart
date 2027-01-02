// tests-for-changes: .github/workflows/main.yml tools/browser-extension/** tools/popup/** test/js/**
// BUG-6498: the commands actually dispatched by the local merge gate must
// cover every run step in ../.github/workflows/main.yml's browser-extension.
// Its pre-push counterpart has a separate runner and cannot prove this.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/local_gate_reads.dart';
import '../../tool/test_flow/local_gate_reuse.dart';

/// The names of the files of [dir] ending in [suffix], as a shell sorts them.
List<String> _testsIn(Directory dir, String suffix) =>
    dir
        .listSync()
        .whereType<File>()
        .map((File f) => f.uri.pathSegments.last)
        .where((String n) => n.endsWith(suffix))
        .toList()
      ..sort();

void main() {
  final String root = Directory.current.parent.path.replaceAll(r'\', '/');
  late Directory logs;
  late List<String> commands;
  late List<GateRecord> prior;
  late int installExit;
  late int jsExit;
  late int jsCount;
  late String observedPath;

  setUp(() {
    logs = Directory.systemTemp.createTempSync('local_gate_browser_');
    commands = <String>[];
    prior = <GateRecord>[];
    installExit = 0;
    jsExit = 0;
    jsCount = 7;
    observedPath = 'tools/popup/build-popup.test.mjs';
  });
  tearDown(() => logs.deleteSync(recursive: true));

  // Record real dispatch (including cwd and the recorder boundary) without
  // using the network or needing npm on a Flutter test worker.
  Future<GateVerdict> run() => runBrowserExtensionGate(
    workdir: root,
    log: File('${logs.path}/browser.log'),
    tree: GateTree.parse(
      '100644 blob ${'1' * 40}\ttest/js/package.json\n'
      '100644 blob ${'2' * 40}\ttools/popup/build-popup.test.mjs\n',
    ),
    nodeToolchain: 'node 24',
    records: prior,
    mergeBase: 'm',
    runner:
        (
          String exe,
          List<String> args,
          String cwd,
          Map<String, String>? env,
        ) async {
          final String dir = cwd == root ? '.' : cwd.substring(root.length + 1);
          final String program = exe == 'npm.cmd' ? 'npm' : exe;
          commands.add('$dir: $program ${args.join(' ')}');
          if (dir == 'test/js') {
            expect(env?['FUSHI_GATE_READS_DIR'], isNull);
            if (program == 'npm') {
              expect(env?['npm_config_ignore_scripts'], 'true');
              return (exitCode: installExit, output: '');
            }
            return (exitCode: jsExit, output: '# tests $jsCount\n');
          }
          final String out = env!['FUSHI_GATE_READS_DIR']!;
          File('$out/1.start').writeAsStringSync('');
          File('$out/1.reads').writeAsStringSync('p\t$observedPath\n');
          return (exitCode: 0, output: '# tests 2\n');
        },
  );

  test(
    'the local commands cover every hosted check in its own directory',
    () async {
      final CiJob job = readCiWorkflows(
        root,
      )['main.yml']!.jobs.singleWhere((CiJob j) => j.id == 'browser-extension');
      final List<String> hosted = <String>[];
      for (final CiStep step in job.steps) {
        // Asks whether this very run already did it (test_flow/shared_jobs.dart).
        if (step.id == 'reuse') continue;
        final String dir = step.workingDirectory ?? '.';
        for (String command in step.commands) {
          if (command == 'npm test') {
            final package =
                jsonDecode(File('$root/$dir/package.json').readAsStringSync())
                    as Map<String, dynamic>;
            final scripts = package['scripts'] as Map<String, dynamic>;
            expect(scripts, isNot(contains('pretest')));
            expect(scripts, isNot(contains('posttest')));
            command = scripts['test'] as String;
          } else if (command.startsWith('node --test ') &&
              command.contains('*')) {
            // The local gate also has to work without a glob-expanding shell.
            final List<String> tests = switch ('$dir: $command') {
              'tools/browser-extension: node --test *.test.js' => _testsIn(
                Directory('../tools/browser-extension'),
                '.test.js',
              ),
              '.: node --test tools/popup/*.test.mjs' => <String>[
                for (final String name in _testsIn(
                  Directory('../tools/popup'),
                  '.test.mjs',
                ))
                  'tools/popup/$name',
              ],
              final String other => fail('which files does this run: $other'),
            };
            expect(tests, isNotEmpty);
            command = 'node --test ${tests.join(' ')}';
          }
          hosted.add('$dir: $command');
        }
      }
      final GateVerdict result = await run();
      expect(result.state, GateState.success);
      expect(result.summary, contains('test/js: 7 node tests passed'));
      expect(result.key, isNotNull);
      expect(commands, hosted);
    },
  );

  test(
    'a cache hit reuses only the observations, never a previous jsdom green',
    () async {
      final GateVerdict fresh = await run();
      prior.add(
        GateRecord(
          sha: 'a' * 40,
          mergeBase: 'm',
          at: DateTime(2026),
          gateCode: 'g',
          items: <String, GateItemRecord>{
            'browser-extension': fresh.toRecord(),
          },
        ),
      );
      commands.clear();
      final GateVerdict cached = await run();
      expect(cached.ok, isTrue);
      expect(cached.key, fresh.key);
      expect(cached.reads!.paths, fresh.reads!.paths);
      expect(commands, <String>[
        'test/js: npm install',
        'test/js: node --test',
      ]);
      jsExit = 1;
      commands.clear();
      final GateVerdict red = await run();
      expect(commands, <String>[
        'test/js: npm install',
        'test/js: node --test',
      ]);
      expect(red.state, GateState.failure);
      expect(red.key, isNull);
      expect(red.summary, contains('test/js: node --test exit 1'));
    },
  );

  test(
    'a failed install leaves an error without running tests or recording a red',
    () async {
      installExit = 127;
      final GateVerdict error = await run();
      expect(commands.last, 'test/js: npm install');
      expect(error.state, GateState.error);
      expect(error.ok, isFalse);
      expect(error.summary, contains('did not run: npm install exit 127'));
      expect(error.key, isNull);
      expect(error.reds, isEmpty);
      final GateRecord earlier = GateRecord(
        sha: 'b' * 40,
        mergeBase: 'm',
        at: DateTime(2026),
        gateCode: 'g',
        items: <String, GateItemRecord>{
          for (final String item in kLocalGateItems)
            item: const GateVerdict.pass('earlier').toRecord(),
        },
      );
      final Map<String, GateItemRecord> kept = recordedGateItems(
        earlier,
        <String, GateVerdict>{
          'browser-extension': error,
          'format': const GateVerdict.pass('new'),
        },
      );
      expect(kept, isNot(contains('browser-extension')));
      expect(kept['format']!.summary, 'new');
      expect(kept['tests']!.summary, 'earlier');
    },
  );

  test('a read outside the commit still prevents extension reuse', () async {
    // Present on disk but absent from the fixture's tree.
    observedPath = 'tools/browser-extension/scripts/sync-mirrors.mjs';
    final GateVerdict result = await run();
    expect(result.ok, isTrue);
    expect(result.key, isNull);
    expect(result.reads, isNull);
    expect(commands.last, 'test/js: node --test');
  });

  test('a successful jsdom process running zero tests cannot pass', () async {
    jsCount = 0;
    final GateVerdict result = await run();
    expect(result.state, GateState.failure);
    expect(result.summary, contains('0 node tests ran'));
  });

  test('only remaining Node checks need no Flutter bootstrap', () {
    expect(gateNeedsBootstrap(<String>['browser-extension']), isFalse);
    for (final String item in kLocalGateItems.where(
      (String i) => i != 'browser-extension',
    )) {
      expect(gateNeedsBootstrap(<String>['browser-extension', item]), isTrue);
    }
  });
}
