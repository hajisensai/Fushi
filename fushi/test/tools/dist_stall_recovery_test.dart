import 'dart:convert';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_results.dart';
import '../../tool/test_flow/dist_stall_recovery.dart';

const List<String> files = <String>[
  'test/a.dart',
  'test/b.dart',
  'test/c.dart',
];
const String stall = 'suite load stalled (test/b.dart) and was killed';
List<String> stream() => <String>[
  '{"type":"start"}',
  '{"type":"suite","suite":{"id":0,"path":"/project/test/a.dart"}}',
  '{"type":"group","group":{"suiteID":0,"parentID":null,"testCount":1}}',
  '{"type":"testStart","test":{"id":10,"suiteID":0,"name":"a"}}',
  '{"type":"testDone","testID":10,"result":"success","hidden":false,"skipped":false}',
  '{"type":"suite","suite":{"id":1,"path":"test/b.dart"}}',
  '{"type":"testStart","test":{"id":11,"suiteID":1,"name":"loading test/b.dart"}}',
  '{"type":"error","testID":11,"error":"cannot close","isFailure":false}',
];

DistBatchResult batch(
  List<String> lines, {
  String? infra = stall,
  int code = 1,
  List<String> paths = files,
}) => DistBatchResult(
  batchId: 1,
  worker: 'local',
  files: paths,
  exitCode: code,
  elapsed: const Duration(seconds: 24),
  lines: lines,
  infraError: infra,
);

DistBatchResult retry(
  String path, {
  bool done = true,
  bool green = true,
  int code = 0,
}) => batch(
  <String>[
    '{"type":"start"}',
    jsonEncode({
      'type': 'suite',
      'suite': {'path': path, 'id': 0},
    }),
    '{"type":"testStart","test":{"id":5,"suiteID":0,"name":"works"}}',
    '{"type":"testDone","testID":5,"result":"success","hidden":false,"skipped":false}',
    if (done) jsonEncode({'type': 'done', 'success': green}),
  ],
  infra: null,
  code: code,
  paths: <String>[path],
);

/// [stream] as a run that went on without b.dart, whose process died.
List<String> goneStream({
  String why = 'Connection closed before test suite loaded.',
}) => <String>[
  ...stream()..removeLast(),
  jsonEncode(<String, Object?>{
    'type': 'error',
    'testID': 11,
    'error': 'Failed to load "/project/test/b.dart": $why',
    'isFailure': false,
  }),
  '{"type":"testDone","testID":11,"result":"error","hidden":false,"skipped":false}',
  '{"type":"suite","suite":{"id":2,"path":"test/c.dart"}}',
  '{"type":"group","group":{"suiteID":2,"parentID":null,"testCount":1}}',
  '{"type":"testStart","test":{"id":12,"suiteID":2,"name":"c"}}',
  '{"type":"testDone","testID":12,"result":"success","hidden":false,"skipped":false}',
  '{"type":"done","success":false}',
];

void main() {
  test('a suite whose process died before it loaded is no verdict: only it is '
      'run again; one that does not compile, or a red beside it, is red', () {
    final DistBatchResult gone = batch(goneStream(), infra: null);
    expect(gone.infraError, startsWith(kTesterGonePrefix));
    expect(gone.failure, gone.infraError, reason: 'still no green');
    final StallRecovery plan = StallRecovery.plan(gone)!;
    expect(files.where(plan.needsRetry), <String>['test/b.dart']);
    expect(plan.returned(files[1], retry(files[1]))!.files, <String>[
      files[0],
      files[2],
    ]);

    final DistBatchResult broken = batch(
      goneStream(why: 'Compilation failed for testPath=/project/test/b.dart'),
      infra: null,
    );
    expect(broken.infraError, isNull);
    expect(broken.failure, isNotNull);
    expect(failedSuitesOf(broken), <String>['test/b.dart']);

    final DistBatchResult beside = batch(<String>[
      for (final String l in goneStream())
        if (l.contains('"testDone","testID":12')) ...<String>[
          '{"type":"error","testID":12,"error":"Expected: 1","isFailure":true}',
          '{"type":"testDone","testID":12,"result":"failure","hidden":false,"skipped":false}',
        ] else
          l,
    ], infra: null);
    expect(beside.infraError, isNull);
    expect(failedSuitesOf(beside), containsAll(<String>[files[1], files[2]]));
  });
  test(
    'partial log alone is red; every retry must finish before it can contribute',
    () {
      final DistBatchResult first = batch(stream());
      expect(first.failure, isNotNull);
      final StallRecovery plan = StallRecovery.plan(first)!;
      expect(files.where(plan.needsRetry), files.skip(1));
      expect(plan.returned(files[2], retry(files[2])), isNull);
      final RecoveredSuites part = plan.returned(files[1], retry(files[1]))!;
      expect(part.files, <String>[files.first]);
      expect(part.tests, 1);
      expect(plan.returned(files[1], retry(files[1])), isNull);
    },
  );
  test('no credit for truncated, failed or mismatched retries', () {
    for (final DistBatchResult r in <DistBatchResult>[
      retry(files[1], done: false),
      retry(files[1], green: false),
      retry(files[1], code: 1),
      retry(files[2]),
    ]) {
      final StallRecovery plan = StallRecovery.plan(batch(stream()))!;
      expect(plan.returned(files[1], r), isNull);
      expect(plan.returned(files[2], retry(files[2])), isNull);
    }
  });
  test(
    'ambiguous evidence, duplicate starts, skipped only and test failures do not earn credit',
    () {
      for (final List<String> events in <List<String>>[
        stream()..removeAt(2),
        stream()..removeAt(4),
        stream()..add(stream()[4]),
        stream()..add('{"type":"start"}'),
        stream()..add('{"type":"done","success":true}'),
        stream()..add('{'),
        stream()..add('{"type":"error","testID":10,"isFailure":true}'),
        stream()..add('{"type":"error","testID":11,"isFailure":true}'),
        stream()..add(
          '{"type":"testStart","test":{"id":22,"suiteID":0,"name":"(tearDownAll)"}}',
        ),
        stream()..[2] = stream()[2].replaceAll('Count":1', 'Count":2'),
        stream()
          ..[4] = stream()[4].replaceAll('skipped":false', 'skipped":true'),
        stream()..[4] = stream()[4].replaceAll('success', 'failure'),
      ]) {
        expect(
          StallRecovery.plan(batch(events)),
          isNull,
          reason: events.join('\n'),
        );
      }
      expect(
        StallRecovery.plan(batch(stream(), infra: 'connection lost')),
        isNull,
      );
      expect(
        StallRecovery.plan(
          batch(stream(), paths: <String>[...files, files[0]]),
        ),
        isNull,
      );
    },
  );
}
