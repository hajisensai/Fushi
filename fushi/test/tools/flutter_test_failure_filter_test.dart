import 'dart:convert';

import 'package:test/test.dart';

import '../../tool/flutter_test_failures.dart' show packageCiDefaults;
import '../../tool/test_flow/flutter_test_failure_filter.dart';

void main() {
  test('only prepared Linux CI shards default to no-pub', () {
    List<String> args(
      List<String> flags, {
      bool hosted = true,
      bool shard = true,
    }) => packageCiDefaults(
      linuxActions: hosted,
      processors: 4,
      directory: '/repo/fushi',
      arguments: flags,
      appShard: shard,
    );
    const List<String> flags = <String>[
      '--experimental-faster-testing',
      '--concurrency=1',
    ];
    expect(args(flags), <String>['--no-pub', ...flags]);
    expect(args(flags, hosted: false), same(flags));
    expect(args(flags, shard: false), same(flags));
    for (final String pub in <String>['--pub', '--no-pub']) {
      expect(args(<String>[pub, ...flags]), <String>[pub, ...flags]);
    }
  });

  test('engine defaults apply only to full four-core Linux Actions runs', () {
    List<String> defaults({
      bool hosted = true,
      int cores = 4,
      String dir = '/checkout/packages/fushi_engine',
      List<String> args = const <String>[],
    }) => packageCiDefaults(
      linuxActions: hosted,
      processors: cores,
      directory: dir,
      arguments: args,
    );

    expect(defaults(), <String>['--concurrency=4']);
    expect(defaults(hosted: false), isEmpty);
    for (final int n in <int>[1, 2, 8, 16]) {
      expect(defaults(cores: n), isEmpty);
    }
    expect(defaults(dir: '/checkout/packages/fushi_server'), isEmpty);
    expect(defaults(dir: '/checkout/fushi'), isEmpty);
    for (final String arg in <String>[
      '--concurrency=1',
      '-j2',
      'test/foo_test.dart',
    ]) {
      expect(defaults(args: <String>[arg]), <String>[arg]);
    }
  });

  group('flutter test failure filter', () {
    test('renders only error events and omits passing tests', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"suite","suite":{"id":0,"path":"test/pass_test.dart"}}',
        '{"type":"testStart","test":{"id":1,"name":"passing test","suiteID":0}}',
        '{"type":"testDone","testID":1,"result":"success"}',
        '{"type":"suite","suite":{"id":1,"path":"test/fail_test.dart"}}',
        '{"type":"testStart","test":{"id":2,"name":"failing test","suiteID":1}}',
        '{"type":"error","testID":2,"error":"Expected: true\\n  Actual: false","stackTrace":"package:test/fail_test.dart 10:3","isFailure":true}',
        '{"type":"testDone","testID":2,"result":"failure"}',
        '{"type":"done","success":false}',
      ]);

      final String rendered = renderFlutterTestFailureSummary(
        summary,
        logPath: '.codex-test/flutter-test/run.jsonl',
        stderrLogPath: '.codex-test/flutter-test/stderr.log',
      );

      expect(rendered, contains('failing test'));
      expect(rendered, contains('test/fail_test.dart'));
      expect(rendered, contains('Expected: true'));
      expect(rendered, contains('.codex-test/flutter-test/run.jsonl'));
      expect(rendered, contains('.codex-test/flutter-test/stderr.log'));
      expect(rendered, isNot(contains('passing test')));
      expect(rendered, isNot(contains('test/pass_test.dart')));
    });

    test('renders a load error without a test id', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"error","error":"Failed to load test file","stackTrace":"loader.dart 1:1"}',
        '{"type":"done","success":false}',
      ]);

      final String rendered = renderFlutterTestFailureSummary(summary);

      expect(rendered, contains('<load error>'));
      expect(rendered, contains('Failed to load test file'));
    });

    test('caps very large failure output but keeps the log path', () {
      final StringBuffer longError = StringBuffer();
      for (int i = 0; i < 80; i++) {
        longError.writeln('line $i');
      }
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"testStart","test":{"id":1,"name":"large failure"}}',
        '{"type":"error","testID":1,"error":${jsonEncode(longError.toString())},"stackTrace":"","isFailure":true}',
        '{"type":"done","success":false}',
      ]);

      final String rendered = renderFlutterTestFailureSummary(
        summary,
        logPath: '.codex-test/flutter-test/full.jsonl',
        maxMessageLines: 3,
      );

      expect(rendered, contains('line 0'));
      expect(rendered, contains('line 2'));
      expect(rendered, isNot(contains('line 20')));
      expect(rendered, contains('omitted'));
      expect(rendered, contains('.codex-test/flutter-test/full.jsonl'));
    });
  });

  group('zero-test runs must never look green (BUG-1157)', () {
    test('a run that never emitted a done event fails', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(
        const <String>[],
      );

      expect(summary.success, isNull);
      expect(summary.testsCompleted, 0);
      expect(summary.hasFailures, isTrue);
      expect(summary.failureReason(), contains('never reported a result'));
      expect(
        resolveFlutterTestVerdictFailure(flutterExitCode: 0, summary: summary),
        isNotNull,
      );
    });

    test('a successful done event with zero tests still fails', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"start","protocolVersion":"0.1.1"}',
        '{"type":"done","success":true}',
      ]);

      expect(summary.success, isTrue);
      expect(summary.testsCompleted, 0);
      expect(summary.hasFailures, isTrue);
      expect(summary.failureReason(), contains('Only 0 test(s) ran'));
      expect(
        resolveFlutterTestVerdictFailure(flutterExitCode: 0, summary: summary),
        contains('Only 0 test(s) ran'),
      );
    });

    test('synthetic loading tests do not count as executed tests', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"suite","suite":{"id":0,"path":"test/a_test.dart"}}',
        '{"type":"testStart","test":{"id":1,"name":"loading test/a_test.dart","suiteID":0}}',
        '{"type":"testDone","testID":1,"result":"success","hidden":true}',
        '{"type":"done","success":true}',
      ]);

      expect(summary.testsCompleted, 0);
      expect(summary.hasFailures, isTrue);
    });

    test('a real passing run is green and reports its test count', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"suite","suite":{"id":0,"path":"test/a_test.dart"}}',
        '{"type":"testStart","test":{"id":1,"name":"loading test/a_test.dart","suiteID":0}}',
        '{"type":"testDone","testID":1,"result":"success","hidden":true}',
        '{"type":"testStart","test":{"id":2,"name":"real test","suiteID":0}}',
        '{"type":"testDone","testID":2,"result":"success","hidden":false}',
        '{"type":"done","success":true}',
      ]);

      expect(summary.testsCompleted, 1);
      expect(summary.hasFailures, isFalse);
      expect(summary.failureReason(), isNull);
      expect(
        resolveFlutterTestVerdictFailure(flutterExitCode: 0, summary: summary),
        isNull,
      );
    });

    test('a non-zero flutter exit code always fails the verdict', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"testStart","test":{"id":1,"name":"real test"}}',
        '{"type":"testDone","testID":1,"result":"success","hidden":false}',
        '{"type":"done","success":true}',
      ]);

      expect(summary.hasFailures, isFalse);
      expect(
        resolveFlutterTestVerdictFailure(flutterExitCode: 1, summary: summary),
        contains('flutter test exited with 1'),
      );
    });

    test('a widget-test failure carries its printed exception dump', () {
      // flutter_test reports widget failures as the content-free
      // "Test failed. See exception logs above." and dumps the real exception
      // through `print` events. Dropping those made every widget-test red on
      // CI unreadable: the summary named the test and explained nothing.
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"suite","suite":{"id":0,"path":"test/pages/manga_test.dart"}}',
        '{"type":"testStart","test":{"id":1,"name":"loads the book","suiteID":0}}',
        '{"type":"print","testID":1,"message":"══╡ EXCEPTION CAUGHT BY WIDGETS ╞══"}',
        '{"type":"print","testID":1,"message":"MissingPluginException(No implementation found for method isFullScreen)"}',
        '{"type":"error","testID":1,"error":"Test failed. See exception logs above.","stackTrace":""}',
        '{"type":"testDone","testID":1,"result":"failure"}',
        '{"type":"done","success":false}',
      ]);

      expect(summary.errors.single.printedOutput, hasLength(2));

      final String rendered = renderFlutterTestFailureSummary(summary);
      expect(rendered, contains('loads the book'));
      expect(rendered, contains('--- test output ---'));
      expect(rendered, contains('MissingPluginException'));
    });

    test('print events from passing tests never reach the summary', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"testStart","test":{"id":1,"name":"chatty pass","suiteID":0}}',
        '{"type":"print","testID":1,"message":"noise from a green test"}',
        '{"type":"testDone","testID":1,"result":"success"}',
        '{"type":"testStart","test":{"id":2,"name":"the failure","suiteID":0}}',
        '{"type":"error","testID":2,"error":"boom","stackTrace":""}',
        '{"type":"testDone","testID":2,"result":"failure"}',
        '{"type":"done","success":false}',
      ]);

      final String rendered = renderFlutterTestFailureSummary(summary);
      expect(rendered, contains('the failure'));
      expect(rendered, isNot(contains('noise from a green test')));
    });

    test('print output is tail-limited so the dump survives a chatty test', () {
      // The dump lands at the moment of failure, i.e. at the END of the test's
      // output. A head-limited window would show 24 lines of setup logging and
      // omit the one thing worth reading.
      final List<String> events = <String>[
        '{"type":"testStart","test":{"id":1,"name":"chatty failure","suiteID":0}}',
        for (int i = 0; i < 60; i++)
          '{"type":"print","testID":1,"message":"setup line $i"}',
        '{"type":"print","testID":1,"message":"THE ACTUAL EXCEPTION"}',
        '{"type":"error","testID":1,"error":"Test failed. See exception logs above.","stackTrace":""}',
        '{"type":"testDone","testID":1,"result":"failure"}',
        '{"type":"done","success":false}',
      ];

      final String rendered = renderFlutterTestFailureSummary(
        parseFlutterTestJsonEvents(events),
      );

      expect(rendered, contains('THE ACTUAL EXCEPTION'));
      expect(rendered, contains('omitted'));
      expect(rendered, isNot(contains('setup line 0')));
    });

    test('the exception is there however much the test prints after it', () {
      final String dump = <String>[
        '══╡ EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK ╞══════════',
        'The following TestFailure was thrown running a test:',
        'Expected: <4>',
        for (int i = 0; i < 40; i++) 'a long actual $i',
        '',
        'When the exception was thrown, this was the stack:',
        '#0      fail (package:matcher/expect.dart:1:1)',
        '#1      main.<anonymous closure> (the_test.dart:7:5)',
        '═' * 100,
      ].join('\n');
      final List<String> events = <String>[
        '{"type":"testStart","test":{"id":1,"name":"goes on","suiteID":0}}',
        for (int i = 0; i < 60; i++)
          '{"type":"print","testID":1,"message":"setup line $i"}',
        '{"type":"print","testID":1,"message":${jsonEncode(dump)}}',
        '{"type":"error","testID":1,"error":"Test failed. See exception logs above.","stackTrace":""}',
        for (int i = 0; i < 60; i++)
          '{"type":"print","testID":1,"message":"later line $i"}',
        '{"type":"testDone","testID":1,"result":"failure"}',
        '{"type":"done","success":false}',
      ];

      final String rendered = renderFlutterTestFailureSummary(
        parseFlutterTestJsonEvents(events),
      );

      expect(rendered, contains('--- exception ---'));
      expect(rendered, contains('Expected: <4>'));
      expect(rendered, contains('the_test.dart:7:5'));
      expect(rendered, isNot(contains('setup line')));
      expect(rendered, contains('later line 59'));
    });

    test('minimumTests can pin a baseline so a shrunken run fails', () {
      final FlutterTestRunSummary summary = parseFlutterTestJsonEvents(<String>[
        '{"type":"testStart","test":{"id":1,"name":"real test"}}',
        '{"type":"testDone","testID":1,"result":"success","hidden":false}',
        '{"type":"done","success":true}',
      ]);

      expect(summary.hasFailuresFor(minimumTests: 1), isFalse);
      expect(summary.hasFailuresFor(minimumTests: 100), isTrue);
      expect(
        summary.failureReason(minimumTests: 100),
        contains('expected at least 100'),
      );
    });
  });

  group('FlutterTestRunSummary.merge (batched shard)', () {
    FlutterTestRunSummary run(
      bool? success,
      int tests, [
      List<FlutterTestErrorEvent> errors = const <FlutterTestErrorEvent>[],
    ]) => FlutterTestRunSummary(
      errors: errors,
      success: success,
      testsCompleted: tests,
    );
    const FlutterTestErrorEvent boom = FlutterTestErrorEvent(
      testName: 't',
      suitePath: 'test/a_test.dart',
      error: 'boom',
      stackTrace: '',
    );

    test('green only when every batch reported success', () {
      final FlutterTestRunSummary merged = FlutterTestRunSummary.merge(
        <FlutterTestRunSummary>[run(true, 10), run(true, 5)],
      );
      expect(merged.success, isTrue);
      expect(merged.testsCompleted, 15);
      expect(merged.failureReason(), isNull);
    });

    test('a failed batch fails the shard and keeps its errors', () {
      final FlutterTestRunSummary merged = FlutterTestRunSummary.merge(
        <FlutterTestRunSummary>[
          run(true, 10),
          run(false, 5, <FlutterTestErrorEvent>[boom]),
        ],
      );
      expect(merged.success, isFalse);
      expect(merged.errors, <FlutterTestErrorEvent>[boom]);
    });

    test(
      'a batch that died without a verdict makes the shard verdict-less',
      () {
        final FlutterTestRunSummary merged = FlutterTestRunSummary.merge(
          <FlutterTestRunSummary>[run(false, 10), run(null, 3), run(true, 7)],
        );
        expect(merged.success, isNull);
        expect(merged.failureReason(), contains('never reported a result'));
      },
    );

    test('no batches is not a pass', () {
      expect(
        FlutterTestRunSummary.merge(<FlutterTestRunSummary>[]).success,
        isFalse,
      );
    });
  });
}
