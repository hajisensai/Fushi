// tests-for-changes: .github/workflows/*
// tool/analyze.dart: an analyze as the analyzer without plugins and then the
// fushi_lints rules on their own reads like the one run it replaces, and a
// step that did not finish is never a clean result.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/analyze_two_step.dart';
import '../../tool/test_flow/heavy_analyze_path.dart'
    show heavyAnalyzePluginKey;
import '../../tool/test_flow/heavy_analyze_split.dart';
import '../../tool/test_flow/lints_host_store.dart';

HeavyAnalyzeIssue _issue(
  String severity, {
  String file = 'lib/a.dart',
  int line = 1,
  String code = 'c',
}) => HeavyAnalyzeIssue(
  severity: severity,
  message: 'm',
  file: file,
  line: line,
  column: 2,
  code: code,
);

String _same(String path) => path;

void main() {
  TwoStepAnalyze flutter([List<String> args = const <String>[]]) =>
      TwoStepAnalyze.parse(<String>['flutter', 'analyze', ...args])!;
  TwoStepAnalyze dart([List<String> args = const <String>[]]) =>
      TwoStepAnalyze.parse(<String>['dart', 'analyze', ...args])!;

  group('which commands', () {
    test('step one is the typed command without plugins', () {
      expect(
        flutter(<String>[
          '--no-pub',
          '--no-fatal-infos',
          'lib',
          'test',
        ]).analyzerArgs,
        <String>[
          'analyze',
          '--no-plugins',
          '--no-pub',
          '--no-fatal-infos',
          'lib',
          'test',
        ],
      );
      expect(dart(<String>['lib']).analyzerArgs, <String>[
        'analyze',
        '--no-plugins',
        '--format=json',
        'lib',
      ]);
      expect(flutter(<String>['--no-pub', 'lib']).paths, <String>['lib']);
      expect(
        twoStepAnalyzeCommand(
          <String>[r'C:\sdk\bin\flutter.bat', 'analyze', 'lib'],
          checkout: 'D:/r',
          dart: 'dart.exe',
        ),
        <String>[
          'dart.exe',
          'D:/r/fushi/tool/analyze.dart',
          '--',
          r'C:\sdk\bin\flutter.bat',
          'analyze',
          'lib',
        ],
      );
    });

    test('anything with another output runs as typed', () {
      for (final List<String> c in <List<String>>[
        <String>['flutter', 'analyze', '--watch'],
        <String>['flutter', 'analyze', '--plugins'],
        <String>['flutter', 'analyze', '--write=x'],
        <String>['dart', 'analyze', '--format=machine'],
        <String>['dart', 'analyze', '--no-pub'],
        <String>['flutter', 'test'],
        <String>['gradlew', 'analyze'],
        <String>['flutter'],
      ]) {
        expect(TwoStepAnalyze.parse(c), isNull, reason: '$c');
      }
    });
  });

  test('exit codes are the typed analyzer\'s', () {
    int f(List<String> args, String severity) =>
        flutter(args).exitCodeOf(<HeavyAnalyzeIssue>[_issue(severity)]);
    int d(List<String> args, String severity) =>
        dart(args).exitCodeOf(<HeavyAnalyzeIssue>[_issue(severity)]);
    expect(flutter().exitCodeOf(const <HeavyAnalyzeIssue>[]), 0);
    expect(
      <int>[f(const <String>[], 'error'), f(const <String>[], 'warning')],
      <int>[1, 1],
    );
    expect(f(const <String>[], 'info'), 1);
    expect(f(<String>['--no-fatal-infos'], 'info'), 0);
    expect(f(<String>['--no-fatal-warnings'], 'warning'), 0);
    expect(f(<String>['--no-fatal-warnings'], 'error'), 1);
    expect(
      <int>[
        for (final String s in <String>['error', 'warning', 'info'])
          d(const <String>[], s),
      ],
      <int>[3, 2, 0],
    );
    expect(d(<String>['--fatal-infos'], 'info'), 1);
  });

  group('output', () {
    test('flutter: reads back as one flutter analyze', () {
      final List<HeavyAnalyzeIssue> issues = <HeavyAnalyzeIssue>[
        _issue('warning', file: 'lib/b.dart'),
        _issue('info', line: 9),
        _issue('warning', line: 3, code: 'fushi_rule'),
      ];
      final List<String> out = flutter().render(
        issues,
        windows: true,
        seconds: '1.0',
      );
      expect(out, <String>[
        '',
        r'warning - m - lib\a.dart:3:2 - fushi_rule',
        r'   info - m - lib\a.dart:9:2 - c',
        r'warning - m - lib\b.dart:1:2 - c',
        '',
        '3 issues found. (ran in 1.0s)',
      ]);
      expect(flutterAnalyzeIssues(1, out), hasLength(3));
      expect(
        flutter().render(
          const <HeavyAnalyzeIssue>[],
          windows: false,
          seconds: '1.0',
        ),
        <String>['No issues found! (ran in 1.0s)'],
      );
    });

    test('dart: severity first, its own line form', () {
      expect(
        dart().render(
          <HeavyAnalyzeIssue>[_issue('info'), _issue('error', line: 7)],
          windows: false,
          seconds: '1.0',
        ),
        <String>[
          '',
          '  error • lib/a.dart:7:2 • m • c',
          '   info • lib/a.dart:1:2 • m • c',
          '',
          '2 issues found.',
        ],
      );
    });
  });

  group('step one without a verdict', () {
    test('flutter: no summary, or one that disagrees with its lines', () {
      const String line = 'warning - m - lib/a.dart:1:2 - c';
      expect(flutterAnalyzeIssues(1, <String>[line]), isNull);
      expect(
        flutterAnalyzeIssues(1, <String>[line, '2 issues found. (ran in 1s)']),
        isNull,
      );
      expect(flutterAnalyzeIssues(255, const <String>[]), isNull);
      expect(
        flutterAnalyzeIssues(0, <String>['No issues found! (ran in 1s)']),
        isEmpty,
      );
    });

    test('dart: the server failed, or no JSON', () {
      const String clean = '{"version":1,"diagnostics":[]}';
      expect(dartAnalyzeIssues(0, clean, relative: _same), isEmpty);
      expect(dartAnalyzeIssues(4, clean, relative: _same), isNull);
      expect(dartAnalyzeIssues(1, 'usage: ...', relative: _same), isNull);
      expect(
        dartAnalyzeIssues(
          2,
          'pub said something\n{"version":1,"diagnostics":[{"code":"c",'
          '"severity":"WARNING","type":"LINT","location":{"file":"lib/a.dart",'
          '"range":{"start":{"offset":0,"line":3,"column":4},'
          '"end":{"offset":0,"line":3,"column":5}}},'
          '"problemMessage":"M.","correctionMessage":"Fix."}]}',
          relative: _same,
        )!.single.render(windows: false),
        'warning • M. Fix. • lib/a.dart:3:4 • c',
      );
    });
  });

  test('a rule\'s issue reads as the analyzer prints it', () {
    const String report =
        '{"analyzed":7,"issues":[{"severity":"warning","code":"fushi_x",'
        '"message":"Don\'t.","correction":"Do.\\nThis.","file":"lib/a.dart",'
        '"line":3,"column":4}]}';
    final ({int analyzed, List<HeavyAnalyzeIssue> issues}) f = pluginRuleIssues(
      report,
      forFlutter: true,
      relative: _same,
    );
    expect(f.analyzed, 7);
    expect(f.issues.single.message, "Don't. Do. This");
    expect(
      pluginRuleIssues(
        report,
        forFlutter: false,
        relative: _same,
      ).issues.single.message,
      "Don't. Do. This.",
    );
  });

  group('the compiled rules', () {
    late Directory tmp;
    late String checkout;
    late List<List<String>> ran;
    int compileExit = 0;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_lints_host_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      checkout = '${tmp.path}/checkout'.replaceAll(r'\', '/');
      ran = <List<String>>[];
      compileExit = 0;
      File('$checkout/packages/fushi_lints/lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// one\n');
      File('$checkout/fushi/analysis_options.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'plugins:\n  fushi_lints:\n    path: ../packages/fushi_lints\n',
        );
    });

    Future<LintsHost> host() => lintsHost(
      checkout: checkout,
      dart: 'dart',
      log: (String _) {},
      store: '${tmp.path}/store',
      run: (String exe, List<String> args, String cwd) async {
        ran.add(args);
        if (args.first == 'compile') {
          if (compileExit != 0) return ProcessResult(0, compileExit, '', 'no');
          File(args.last).writeAsStringSync('exe');
        }
        return ProcessResult(0, 0, '', '');
      },
    );

    test('compiled once per plugin source, from any checkout', () async {
      final LintsHost first = await host();
      expect(File(first.executable!).existsSync(), isTrue);
      expect(first.executable, contains(heavyAnalyzePluginKey(checkout)!));
      expect(ran.map((List<String> a) => a.first), <String>['pub', 'compile']);
      expect(ran.first, contains('--enforce-lockfile'));

      ran.clear();
      expect((await host()).executable, first.executable);
      expect(ran, isEmpty);

      File(
        '$checkout/packages/fushi_lints/lib/main.dart',
      ).writeAsStringSync('// two\n');
      expect((await host()).executable, isNot(first.executable));
      expect(ran, hasLength(2));
    });

    test('a failed compile leaves no entry behind and says why', () async {
      compileExit = 254;
      final LintsHost none = await host();
      expect(none.executable, isNull);
      expect(none.why, contains('does not compile'));
      expect(Directory('${tmp.path}/store').listSync(), isEmpty);
    });
  });

  // Every analyze this repository runs for itself takes the two steps: one
  // that does not costs the machine it runs on both analyses at once.
  test('CI and the local entry points all go through tool/analyze.dart', () {
    final RegExp analyze = RegExp(
      r'(?:^|[\s;&|(])(?:flutter|dart)\s+analyze\b(?!.*--no-plugins)',
    );
    int seen = 0;
    final List<String> bare = <String>[];
    for (final File f in Directory(
      '../.github/workflows',
    ).listSync().whereType<File>().where((File f) => f.path.endsWith('.yml'))) {
      for (final String raw in f.readAsLinesSync()) {
        final String line = raw.trim();
        if (line.startsWith('#') ||
            line.startsWith('echo') ||
            RegExp(r'^(- )?name:').hasMatch(line) ||
            !analyze.hasMatch(line)) {
          continue;
        }
        seen++;
        if (!line.contains('tool/analyze.dart -- ')) {
          bare.add('${f.uri.pathSegments.last}: $line');
        }
      }
    }
    expect(seen, greaterThanOrEqualTo(4), reason: 'the scan finds none');
    expect(bare, isEmpty);
    for (final String entry in <String>[
      'tool/heavy.dart',
      'tool/dist_test.dart',
    ]) {
      expect(
        File(entry).readAsStringSync(),
        contains('twoStepAnalyzeCommand('),
        reason: entry,
      );
    }
    expect(
      RegExp(
        r'kTwoStepAnalyzeScript',
      ).allMatches(File('tool/pre_push_check.dart').readAsStringSync()),
      hasLength(3),
      reason: 'its import and both of its analyzes',
    );
  });
}
