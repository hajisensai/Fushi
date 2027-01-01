@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/flutter_test_failure_filter.dart';
import '../../tool/test_flow/hung_tests.dart';
import '../../tool/test_flow/step_processes.dart' show kStepTermGrace;

Map<String, Object?> _suite(int id, String file) => <String, Object?>{
  'type': 'suite',
  'suite': <String, Object?>{'id': id, 'path': '/w/fushi/test/$file'},
  'time': 0,
};
Map<String, Object?> _group(int suite, int count) => <String, Object?>{
  'type': 'group',
  'group': <String, Object?>{
    'id': suite + 50,
    'suiteID': suite,
    'parentID': null,
    'testCount': count,
  },
  'time': 1,
};
Map<String, Object?> _start(int id, int suite, String name, int s) =>
    <String, Object?>{
      'type': 'testStart',
      'test': <String, Object?>{'id': id, 'name': name, 'suiteID': suite},
      'time': s * 1000,
    };
Map<String, Object?> _done(int id, String result, int s) => <String, Object?>{
  'type': 'testDone',
  'testID': id,
  'result': result,
  'hidden': false,
  'skipped': false,
  'time': s * 1000,
};

List<String> _lines(List<Map<String, Object?>> events) => <String>[
  '{"type":"start","time":0}',
  ...events.map(jsonEncode),
];

const String _ended = 'timed out after 10 min and was killed';

void main() {
  test('the suite that hung is red by name, those that ended count, the others '
      'run again (2027-01-01: three machines, ten minutes each)', () {
    final TimedOutBatch b = TimedOutBatch.of(
      _ended,
      <String>[
        'test/hangs_test.dart',
        'test/ended_test.dart',
        'test/beside_test.dart',
        'test/never_test.dart',
      ],
      _lines(<Map<String, Object?>>[
        _suite(0, 'hangs_test.dart'),
        _group(0, 2),
        _start(1, 0, 'waits', 35),
        _suite(1, 'ended_test.dart'),
        _group(1, 1),
        _start(2, 1, 'works', 36),
        _done(2, 'success', 40),
        _suite(2, 'beside_test.dart'),
        _group(2, 3),
        _start(3, 2, 'just began', 590),
        // Flutter was ended: what ran then ends as an error.
        _done(1, 'error', 609),
        _done(3, 'error', 609),
        <String, Object?>{'type': 'done', 'success': false, 'time': 609001},
      ]),
    )!;
    expect(b.hung, <String, String>{'test/hangs_test.dart': 'waits'});
    expect(b.decided, <String>['test/ended_test.dart']);
    expect(b.rest, <String>['test/beside_test.dart', 'test/never_test.dart']);
    expect(b.green, isFalse);
    final FlutterTestRunSummary s = parseFlutterTestJsonEvents(b.lines);
    expect(s.success, isFalse);
    expect(s.errors.single.testName, 'waits');
    expect('${s.errors.single.error}', contains('still running after 574 s'));
  });

  test('without one that hung, those that ended are green', () {
    final TimedOutBatch b = TimedOutBatch.of(
      _ended,
      <String>['test/ended_test.dart', 'test/never_test.dart'],
      _lines(<Map<String, Object?>>[
        _suite(0, 'ended_test.dart'),
        _group(0, 1),
        _start(1, 0, 'works', 36),
        _done(1, 'success', 40),
        <String, Object?>{'type': 'done', 'success': false, 'time': 609000},
      ]),
    )!;
    expect(b.green, isTrue);
    expect(b.rest, <String>['test/never_test.dart']);
    expect(parseFlutterTestJsonEvents(b.lines).success, isTrue);
  });

  test('what was ended may take its whole grace to go: the one that hung is '
      'still named, those beside it are no red', () {
    for (final int took in <int>[0, 3, 5, 8, 10]) {
      final TimedOutBatch b = TimedOutBatch.of(
        _ended,
        <String>['test/hangs_test.dart', 'test/beside_test.dart'],
        _lines(<Map<String, Object?>>[
          _suite(0, 'hangs_test.dart'),
          _start(1, 0, 'waits', 35),
          _suite(1, 'beside_test.dart'),
          _start(2, 1, 'just began', 590),
          _done(1, 'error', 600),
          _done(2, 'error', 600),
          <String, Object?>{
            'type': 'done',
            'success': false,
            'time': (600 + took) * 1000,
          },
        ]),
      )!;
      expect(b.hung.keys, <String>['test/hangs_test.dart'], reason: '$took s');
      expect(b.decided, isEmpty, reason: '$took s');
      expect(b.rest, <String>['test/beside_test.dart'], reason: '$took s');
    }
  });

  test('a red of long before the end stays one', () {
    final TimedOutBatch b = TimedOutBatch.of(
      _ended,
      <String>['test/red_test.dart'],
      _lines(<Map<String, Object?>>[
        _suite(0, 'red_test.dart'),
        _start(1, 0, 'is wrong', 35),
        _done(1, 'failure', 36),
        <String, Object?>{'type': 'done', 'success': false, 'time': 600000},
      ]),
    )!;
    expect(b.decided, <String>['test/red_test.dart']);
    expect(b.green, isFalse);
  });

  test('the worker\'s grace is the one of its script', () {
    final List<int> said = <int>[
      for (final RegExpMatch m in RegExp(
        r'WP_KILL_GRACE:-(\d+)',
      ).allMatches(File('tool/dist_test/worker_proc.sh').readAsStringSync()))
        int.parse(m[1]!),
    ];
    expect(said, <int>[kWorkerTermGrace.inSeconds]);
    expect(kBatchEnding, greaterThan(kWorkerTermGrace));
    expect(kBatchEnding, greaterThan(kStepTermGrace));
  });

  test('a test nobody reports the end of hangs just the same', () {
    final TimedOutBatch b = TimedOutBatch.of(
      _ended,
      <String>['test/hangs_test.dart'],
      _lines(<Map<String, Object?>>[
        _suite(0, 'hangs_test.dart'),
        _group(0, 1),
        _start(1, 0, 'waits', 35),
        <String, Object?>{
          'type': 'print',
          'testID': 1,
          'message': '',
          'time': 400000,
        },
      ]),
    )!;
    expect(b.hung.keys, <String>['test/hangs_test.dart']);
    expect(b.rest, isEmpty);
  });

  test('no verdict without one: another end, a slow load, short tests', () {
    List<String> of(String name, int since) => _lines(<Map<String, Object?>>[
      _suite(0, 'a_test.dart'),
      _start(1, 0, name, since),
      _done(1, 'error', 609),
    ]);
    const List<String> files = <String>['test/a_test.dart'];
    expect(TimedOutBatch.of('printed nothing', files, of('w', 1)), isNull);
    expect(TimedOutBatch.of(null, files, of('w', 1)), isNull);
    expect(TimedOutBatch.of(_ended, files, of('loading /w/a', 1)), isNull);
    expect(TimedOutBatch.of(_ended, files, of('w', 500)), isNull);
    expect(TimedOutBatch.of(_ended, files, const <String>[]), isNull);
  });
}
