// dist_test.dart's command line: only test options a batch takes reach
// every node's `flutter test` (heavy_offload.dart parseDistTestArgs); the
// options removed with the 2026-11-30 scheduler are refused with a note.

import 'package:test/test.dart';

import '../../tool/dist_test.dart';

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
}
