// dist_test.dart's command line: only test options a batch takes reach
// every node's `flutter test` (heavy_offload.dart parseDistTestArgs); the
// options removed with the 2026-11-30 scheduler are refused with a note.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/dist_test.dart';
import '../../tool/sched/sched_proc.dart' show kLocalMaxCommandChars;
import '../../tool/test_flow/dist_plan.dart' show splitByPathChars;
import '../../tool/test_flow/path_list_file.dart';

void main() {
  DistTestOptions parse(List<String> args, {bool dartPackage = false}) =>
      DistTestOptions.parse(args, dartTests: (String _) => dartPackage);

  test('removed options are refused with what replaced them', () {
    for (final String arg in <String>[
      '--config=D:/fushi-dist/workers.local.json',
      '--config',
      '--offload',
      '--offload-claim',
      '--busy-retries=2',
    ]) {
      expect(
        () => parse(<String>[arg, 'test/a_test.dart']),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('removed with the 2026-11-30 scheduler'),
          ),
        ),
        reason: arg,
      );
    }
    expect(kDistTestRemovedOptions.keys, <String>[
      '--config',
      '--offload',
      '--offload-claim',
      '--busy-retries',
    ]);
  });

  test('--as-hosted is a choice of its own, never one of the batches', () {
    final DistTestOptions o = parse(<String>[
      '--as-hosted',
      'test/a_test.dart',
    ]);
    expect(o.asHosted, isTrue);
    expect(o.flutterArgs, isEmpty);
    expect(parse(<String>['test/a_test.dart']).asHosted, isFalse);
  });

  test('unknown flags are refused, not passed to every batch', () {
    for (final List<String> args in <List<String>>[
      <String>['--no-such-flag', 'test/a'],
      <String>['--update-goldens'],
      <String>['--coverage-path', 'x.info'],
      <String>['--analyze', '--write'],
      <String>['--analyze', '--no-such-flag', 'lib'],
    ]) {
      expect(() => parse(args), throwsFormatException, reason: args.join(' '));
    }
    // A pure Dart package's batches run dart test: flutter-only flags fail.
    expect(
      () => parse(<String>[
        '--package=packages/fushi_engine',
        '--experimental-faster-testing',
      ], dartPackage: true),
      throwsFormatException,
    );
  });

  test(
    'test options, values and paths are split as flutter test reads them',
    () {
      final DistTestOptions o = parse(<String>[
        '--exclude-tags',
        'golden',
        'test/reader',
        '--experimental-faster-testing',
        '-j',
        '3',
        r'test\b_test.dart',
        '--no-pub',
      ]);
      expect(o.flutterArgs, <String>[
        '--exclude-tags=golden',
        '--experimental-faster-testing',
      ]);
      expect(o.paths, <String>['test/reader', 'test/b_test.dart']);
      expect(o.concurrency, 3);
      expect(parse(<String>['--concurrency=2', '-j', '5']).concurrency, 2);

      final DistTestOptions a = parse(<String>[
        '--analyze',
        '--fatal-infos',
        'lib',
        '--no-pub',
      ]);
      expect(a.flutterArgs, <String>['--fatal-infos']);
      expect(a.paths, <String>['lib']);
      expect(a.analyzeJob!.paths, <String>['fushi/lib']);
      expect(a.analyzeJob!.tool, 'flutter');

      final DistTestOptions d = DistTestOptions.parse(
        <String>[
          '--analyze',
          '--analyzer=dart',
          '--package=packages/fushi_engine',
          r'..\..\fushi\lib',
          'lib',
        ],
        dartTests: (String _) => true,
        analyzePathExists: (String package, String path) =>
            package == 'packages/fushi_engine' &&
            <String>{'../../fushi/lib', 'lib'}.contains(path),
      );
      expect(d.analyzeJob!.tool, 'dart');
      expect(d.analyzeJob!.dir, 'packages/fushi_engine');
      expect(d.analyzeJob!.paths, <String>[
        'fushi/lib',
        'packages/fushi_engine/lib',
      ]);
      expect(d.paths, <String>['../../fushi/lib', 'lib']);
      expect(
        () => parse(<String>['--analyzer=dart', 'test/a_test.dart']),
        throwsFormatException,
        reason: '--analyzer goes with --analyze',
      );

      final DistTestOptions b = parse(<String>[
        '--build',
        '--',
        'flutter',
        'build',
        'apk',
        '--some-build-flag',
      ]);
      expect(b.buildCommand, <String>[
        'flutter',
        'build',
        'apk',
        '--some-build-flag',
      ]);
    },
  );

  group('--files-from (a list too long for a Windows command line)', () {
    // ~580 paths of the merge batch (2026-12-06) were ~30 000 characters;
    // cmd.exe behind dart.bat / flutter.bat stops at 8191.
    final List<String> hundreds = <String>[
      for (int i = 0; i < 600; i++)
        'test/some/fairly/deep/directory_$i/a_rather_long_guard_name_test.dart',
    ];

    test('reads hundreds of paths that would never fit a command line', () {
      expect(hundreds.join(' ').length, greaterThan(8191 * 4));
      final DistTestOptions o = DistTestOptions.parse(
        <String>['--files-from=list.txt', 'test/extra_test.dart', '-j', '2'],
        dartTests: (String _) => false,
        readPathList: (String v) {
          expect(v, 'list.txt');
          return hundreds;
        },
      );
      expect(o.paths, <String>['test/extra_test.dart', ...hundreds]);
      expect(o.concurrency, 2);
    });

    test('every local flutter test below it stays under cmd.exe\'s limit', () {
      // sched_local_runner.dart starts one `flutter test` (flutter.bat) per
      // chunk; the rest of its command line (SDK path, options) is far below
      // the headroom left here.
      expect(kLocalMaxCommandChars, lessThanOrEqualTo(8191 - 2000));
      final List<List<String>> chunks = splitByPathChars(
        hundreds,
        kLocalMaxCommandChars,
      );
      expect(chunks.length, greaterThan(1));
      expect(chunks.expand((List<String> c) => c), hundreds);
      for (final List<String> c in chunks) {
        expect(c.join(' ').length, lessThanOrEqualTo(kLocalMaxCommandChars));
      }
    });

    test('a list file: CRLF, blank lines, comments, backslashes', () {
      final Directory dir = Directory.systemTemp.createTempSync('files_from');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File f = File('${dir.path}/list.txt')
        ..writeAsStringSync(
          '# merge batch\r\ntest/a_test.dart\r\n\r\n  test\\b\\c_test.dart  \r\n',
        );
      expect(readPathListOption(f.path), <String>[
        'test/a_test.dart',
        'test/b/c_test.dart',
      ]);
      expect(
        readPathListOption('-', readStdin: () => 'test/s_test.dart\n'),
        <String>['test/s_test.dart'],
      );
      expect(
        () => readPathListOption('${dir.path}/missing.txt'),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('cannot read it'),
          ),
        ),
      );
    });

    test('an empty list is refused, never "no paths" = all of test/', () {
      for (final String text in <String>['', '\n\n', '# only\r\n']) {
        expect(
          () => parsePathList(text, source: 'x'),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains('lists no path'),
            ),
          ),
          reason: text,
        );
      }
      expect(
        () =>
            parsePathList('test/a_test.dart\n--update-goldens\n', source: 'x'),
        throwsFormatException,
      );
      expect(() => readPathListOption(''), throwsFormatException);
    });

    test('goes with test runs only', () {
      for (final List<String> args in <List<String>>[
        <String>['--analyze', '--files-from=l.txt'],
        <String>['--files-from=l.txt', '--build', '--', 'flutter', 'build'],
      ]) {
        expect(
          () => DistTestOptions.parse(
            args,
            dartTests: (String _) => false,
            analyzePathExists: (String _, String _) => true,
            readPathList: (String _) => <String>['test/a_test.dart'],
          ),
          throwsFormatException,
          reason: args.join(' '),
        );
      }
    });
  });
}
