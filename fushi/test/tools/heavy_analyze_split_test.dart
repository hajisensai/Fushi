import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_analyze_split.dart';
import '../../tool/test_flow/heavy_exit_codes.dart';
import '../../tool/test_flow/heavy_result_cache.dart';

void main() {
  group('heavyAnalyzeParts', () {
    late Directory app;
    setUp(() {
      app = Directory.systemTemp.createTempSync('analyze_parts_');
      void file(String rel) =>
          File('${app.path}/$rel')..createSync(recursive: true);
      file('lib/main.dart');
      file('lib/src/media/a.dart');
      file('lib/src/pages/b.dart');
      file('lib/src/models/c.dart');
      file('lib/src/brand_new/d.dart');
      file('lib/i18n/strings.i18n.json');
      file('test/media/a_test.dart');
      file('test/tools/t_test.dart');
      file('test/new_area/n_test.dart');
      file('test/top_test.dart');
      file('integration_test/i_itest.dart');
      file('tool/x.dart');
      file('hook/build.dart');
      file('build/gen/y.dart');
      file('android/app/z.dart');
      file('.dart_tool/q.dart');
      file('assets/readme.txt');
      file('pubspec.yaml');
      File('${app.path}/analysis_options.yaml').writeAsStringSync('''
include: package:flutter_lints/flutter.yaml

analyzer:
  exclude:
    - '**.g.dart'
    - build/**
    - "android/**"  # the runner
  errors:
    unused_element: warning
linter:
  rules:
    - ios/**
''');
    });
    tearDown(() => app.deleteSync(recursive: true));

    test('one part per top-level directory that holds Dart, never a list '
        'of paths: each path is a context root with its own driver and '
        'plugin build (BUG-5787); a new directory comes without listing', () {
      expect(
        heavyAnalyzeParts(app.path),
        <String>['hook', 'integration_test', 'lib', 'test', 'tool'],
        reason:
            'excluded build output / platform runners / hidden '
            'directories and directories without Dart are left out',
      );
    });

    test('Dart files at the top of the package: only one root of all of it '
        'covers them, so it is analyzed whole', () {
      File('${app.path}/loose.dart').createSync();
      expect(heavyAnalyzeParts(app.path), isNull);
    });

    test('this app: its parts are single directories', () {
      final List<String> parts = heavyAnalyzeParts(Directory.current.path)!;
      expect(parts, containsAll(<String>['lib', 'test', 'tool']));
      expect(parts.where((String p) => p.contains('/')), isEmpty);
    });

    test('the directories excluded as a whole come from the package\'s '
        'analysis_options.yaml, the file the analyzer reads', () {
      expect(heavyAnalyzeExcludedDirs(app.path), <String>{'build', 'android'});
      expect(heavyAnalyzeExcludedDirs(Directory.current.path), <String>{
        'build',
        'android',
        'ios',
        'web',
        'windows',
        'macos',
        'linux',
      }, reason: 'fushi/analysis_options.yaml');
    });

    test('not the app: null', () {
      expect(heavyAnalyzeParts('${app.path}/tool'), isNull);
    });
  });

  group('HeavyAnalyzeIssue', () {
    test('reads both hosts\' lines, ANSI colour and messages with dashes', () {
      final HeavyAnalyzeIssue? w = HeavyAnalyzeIssue.parse(
        '   info - Unused import: \'a - b\' - lib\\src\\x.dart:3:8 - '
        'unused_import',
      );
      final HeavyAnalyzeIssue? l = HeavyAnalyzeIssue.parse(
        '   info • Unused import: \'a - b\' • lib/src/x.dart:3:8 • '
        'unused_import',
      );
      expect(w, isNotNull);
      expect(w, l, reason: 'one issue whichever host printed it');
      expect(w!.message, "Unused import: 'a - b'");
      expect(w.file, 'lib/src/x.dart');
      expect(
        HeavyAnalyzeIssue.parse(
          '\x1B[31merror\x1B[0m • Undefined name • test/a.dart:1:2 • '
          'undefined_identifier',
        )?.severity,
        'error',
      );
      expect(HeavyAnalyzeIssue.parse('Analyzing fushi...'), isNull);
      expect(HeavyAnalyzeIssue.parse('2 issues found. (ran in 3.0s)'), isNull);
      expect(
        l!.render(windows: true),
        "   info - Unused import: 'a - b' - lib\\src\\x.dart:3:8 - "
        'unused_import',
      );
      expect(
        l.render(windows: false),
        "   info • Unused import: 'a - b' • lib/src/x.dart:3:8 • "
        'unused_import',
      );
    });
  });

  group('mergeHeavyAnalyze', () {
    const String a =
        'warning • Dead code • lib/src/media/a.dart:9:1 • dead_code';
    const String b =
        '   info • Prefer single quotes • test/x_test.dart:1:1 • '
        'prefer_single_quotes';
    const String c =
        '  error • Undefined name • lib/src/media/a.dart:9:1 • '
        'undefined_identifier';

    test('one list without duplicates in flutter analyze\'s order; any part '
        'red makes it red', () {
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (
          part: 'lib',
          exitCode: 1,
          lines: <String>['noise', a, b, '2 issues found. (ran in 1.0s)'],
        ),
        (
          part: 'test',
          exitCode: 1,
          lines: <String>[b, c, '2 issues found. (ran in 2.0s)'],
        ),
        (
          part: 'tool',
          exitCode: 0,
          lines: <String>['No issues found! (ran in 1.0s)'],
        ),
      ]);
      expect(v.exitCode, 1);
      expect(v.missing, isNull);
      expect(v.issues.map((HeavyAnalyzeIssue i) => i.severity), <String>[
        'error',
        'warning',
        'info',
      ], reason: 'same place: errors first; then by file');
      expect(
        v.render(windows: false, seconds: '9.0', analyzing: 'fushi'),
        <String>[
          'Analyzing fushi...',
          '',
          '  error • Undefined name • lib/src/media/a.dart:9:1 • '
              'undefined_identifier',
          'warning • Dead code • lib/src/media/a.dart:9:1 • dead_code',
          '   info • Prefer single quotes • test/x_test.dart:1:1 • '
              'prefer_single_quotes',
          '',
          '3 issues found. (ran in 9.0s)',
        ],
      );
    });

    test('all green: green, flutter analyze\'s line', () {
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (part: 'lib', exitCode: 0, lines: <String>['No issues found!']),
        (
          part: 'test',
          exitCode: 0,
          lines: <String>[
            'heavy: CACHED PASS -- `flutter analyze --no-pub` already exited 0',
          ],
        ),
      ]);
      expect(v.exitCode, 0);
      expect(
        v.render(windows: true, seconds: '1.5', analyzing: 'fushi'),
        <String>['Analyzing fushi...', 'No issues found! (ran in 1.5s)'],
      );
    });

    test('a part answered from the cache keeps the issues its remembered '
        'run listed (a green run with non-fatal infos): the merged output '
        'reads as one whole run\'s', () {
      // What the part printed: heavy's repeat of the remembered output
      // (heavy_result_cache.dart heavyRememberedOutput keeps issue lines).
      final String remembered = heavyRememberedOutput(<String>[
        'Analyzing test...',
        b,
        for (int i = 0; i < 40; i++) 'progress $i',
        '1 issue found. (ran in 3.0s)',
      ], keep: heavyAnalyzeIssueLine);
      expect(remembered.split('\n'), contains(b));
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (part: 'lib', exitCode: 0, lines: <String>['No issues found!']),
        (
          part: 'test',
          exitCode: 0,
          lines: <String>[
            'heavy: --- output of the remembered run (last lines) ---',
            ...remembered.split('\n'),
            'heavy: ---',
            'heavy: CACHED PASS -- `dart analyze` already exited 0',
          ],
        ),
      ]);
      expect(v.exitCode, 0);
      expect(v.missing, isNull);
      expect(
        v.render(windows: false, seconds: '2.0', analyzing: 'fushi'),
        <String>[
          'Analyzing fushi...',
          '',
          b,
          '',
          '1 issue found. (ran in 2.0s)',
        ],
      );
    });

    test('a part whose tree changed (73) or went away (74) under it is no '
        'verdict, whatever it printed', () {
      for (final int code in <int>[kHeavyTreeChangedExit, kHeavyTreeGoneExit]) {
        for (final List<String> lines in <List<String>>[
          <String>['No issues found!'],
          <String>[a, '1 issue found.'],
          <String>['heavy: CACHED PASS -- `flutter analyze` already exited 0'],
        ]) {
          final HeavyAnalyzePartResult r = (
            part: 'test',
            exitCode: code,
            lines: lines,
          );
          expect(
            heavyAnalyzePartConcluded(r, lines.contains(a) ? 1 : 0),
            isFalse,
            reason: '$code $lines',
          );
          final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(
            <HeavyAnalyzePartResult>[
              (part: 'lib', exitCode: 0, lines: <String>['No issues found!']),
              r,
            ],
          );
          expect(v.exitCode, code, reason: '$code $lines');
          expect(v.missing, (part: 'test', exitCode: code));
        }
      }
    });

    test('a part with no verdict (gave up in the queue, killed) is the '
        'result: nothing is said about what it holds', () {
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (part: 'lib', exitCode: 1, lines: <String>[a, '1 issue found.']),
        (part: 'test', exitCode: 75, lines: <String>['gives up now']),
      ]);
      expect(v.exitCode, 75);
      expect(v.missing, (part: 'test', exitCode: 75));
      expect(v.issues, hasLength(1));
      expect(
        v.render(windows: false, seconds: '2.0', analyzing: 'fushi').last,
        'Analyze incomplete: part test came to no verdict (exit 75); '
        '1 issue found in the parts that ran. (ran in 2.0s)',
      );
      final HeavyAnalyzeVerdict none = mergeHeavyAnalyze(
        <HeavyAnalyzePartResult>[
          (part: 'lib', exitCode: 0, lines: <String>['No issues found!']),
          (part: 'test', exitCode: 75, lines: <String>[]),
        ],
      );
      expect(
        none.render(windows: true, seconds: '1.0', analyzing: 'fushi'),
        isNot(contains(startsWith('No issues found'))),
        reason: 'nothing green is said of a part nobody analyzed',
      );
    });

    test('a part counts only with its analyzer\'s own summary, agreeing '
        'with its issue lines: a red exit with no issues and no summary '
        '(heavy could not start it, a tool error) is no verdict, never '
        '"No issues found!"', () {
      HeavyAnalyzeVerdict one(int code, List<String> lines) =>
          mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
            (part: 'lib', exitCode: 0, lines: <String>['No issues found!']),
            (part: 'test', exitCode: code, lines: lines),
          ]);
      for (final (int code, List<String> lines) in <(int, List<String>)>[
        (1, <String>['heavy: cannot start flutter']),
        (1, <String>['No issues found!']),
        (1, <String>[a, '2 issues found.']),
        (0, <String>[]),
        (1, <String>['Oops; flutter has exited unexpectedly']),
      ]) {
        final HeavyAnalyzeVerdict v = one(code, lines);
        expect(v.missing?.part, 'test', reason: '$code $lines');
        expect(v.exitCode, 1, reason: '$code $lines');
        expect(
          v.render(windows: false, seconds: '1.0', analyzing: 'fushi').last,
          startsWith('Analyze incomplete: part test'),
          reason: '$code $lines',
        );
      }
      expect(one(1, <String>[a, '1 issue found.']).missing, isNull);
      expect(one(1, <String>[a, '1 issue found.']).exitCode, 1);
    });
  });
}
