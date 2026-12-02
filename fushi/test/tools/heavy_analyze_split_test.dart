import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_analyze_split.dart';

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
    });
    tearDown(() => app.deleteSync(recursive: true));

    test('cover every Dart file the whole run analyzes, each once, a new '
        'directory included without listing it', () {
      final Map<String, List<String>> parts = heavyAnalyzeParts(app.path)!;
      final List<String> all = <String>[
        for (final List<String> p in parts.values) ...p,
      ];
      expect(all.toSet().length, all.length, reason: 'no path twice');
      expect(
        all.toSet(),
        <String>{
          'lib/main.dart',
          'lib/src/media',
          'lib/src/pages',
          'lib/src/models',
          'lib/src/brand_new',
          'test/media',
          'test/tools',
          'test/new_area',
          'test/top_test.dart',
          'integration_test',
          'tool',
          'hook',
        },
        reason:
            'excluded build output / platform runners / hidden directories '
            'and directories without Dart are left out',
      );
      expect(parts['lib-media'], <String>['lib/src/media']);
      expect(parts['lib-rest'], containsAll(<String>['lib/src/brand_new']));
      expect(parts['test-rest'], containsAll(<String>['test/new_area']));
      expect(parts['tool'], containsAll(<String>['tool', 'test/tools']));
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
        (part: 'lib', exitCode: 1, lines: <String>['noise', a, b]),
        (part: 'test', exitCode: 1, lines: <String>[b, c]),
        (part: 'tool', exitCode: 0, lines: <String>['No issues found!']),
      ]);
      expect(v.exitCode, 1);
      expect(v.missing, isNull);
      expect(v.issues.map((HeavyAnalyzeIssue i) => i.severity), <String>[
        'error',
        'warning',
        'info',
      ], reason: 'same place: errors first; then by file');
      expect(v.render(windows: false, seconds: '9.0'), <String>[
        '',
        '  error • Undefined name • lib/src/media/a.dart:9:1 • '
            'undefined_identifier',
        'warning • Dead code • lib/src/media/a.dart:9:1 • dead_code',
        '   info • Prefer single quotes • test/x_test.dart:1:1 • '
            'prefer_single_quotes',
        '',
        '3 issues found. (ran in 9.0s)',
      ]);
    });

    test('all green: green, flutter analyze\'s line', () {
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (part: 'lib', exitCode: 0, lines: <String>[]),
        (part: 'test', exitCode: 0, lines: <String>[]),
      ]);
      expect(v.exitCode, 0);
      expect(v.render(windows: true, seconds: '1.5'), <String>[
        'No issues found! (ran in 1.5s)',
      ]);
    });

    test('a part with no verdict (gave up in the queue, killed) is the '
        'result: nothing is said about what it holds', () {
      final HeavyAnalyzeVerdict v = mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
        (part: 'lib', exitCode: 1, lines: <String>[a]),
        (part: 'test', exitCode: 75, lines: <String>['gives up now']),
      ]);
      expect(v.exitCode, 75);
      expect(v.missing, (part: 'test', exitCode: 75));
      expect(v.issues, hasLength(1));
      expect(
        v.render(windows: false, seconds: '2.0').last,
        'Analyze incomplete: part test came to no verdict (exit 75); '
        '1 issue found in the parts that ran. (ran in 2.0s)',
      );
      final HeavyAnalyzeVerdict none =
          mergeHeavyAnalyze(<HeavyAnalyzePartResult>[
            (part: 'lib', exitCode: 0, lines: <String>[]),
            (part: 'test', exitCode: 75, lines: <String>[]),
          ]);
      expect(
        none.render(windows: true, seconds: '1.0'),
        isNot(contains(startsWith('No issues found'))),
        reason: 'nothing green is said of a part nobody analyzed',
      );
    });
  });
}
