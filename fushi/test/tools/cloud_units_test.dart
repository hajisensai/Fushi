// tests-for-changes: .github/workflows/main.yml
// tests-for-changes: tool/cloud_units/*
//
// Claude cloud machines sharing the full unit-test suite
// (tool/test_flow/cloud_units.dart, tool/cloud_units_fire.dart,
// tool/cloud_units.dart): how many are asked for, what they take, whose code
// they run, and that they run what the hosted shard runs.

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/cloud_units.dart';
import '../../tool/cloud_units_fire.dart';
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/cloud_units.dart';
import '../../tool/test_flow/hosted_units.dart';
import '../../tool/test_flow/unit_status.dart';

const String _sha = '0123456789abcdef0123456789abcdef01234567';

Map<String, dynamic> _check(
  String name,
  String status, {
  String? conclusion,
  String sha = _sha,
}) => <String, dynamic>{
  'name': name,
  'status': status,
  'conclusion': conclusion,
  'head_sha': sha,
  'app': 'github-actions',
};

void main() {
  group('how many machines', () {
    int count(int minutes, {int units = 9, int max = 4}) => cloudMachineCount(
      queueWait: Duration(minutes: minutes),
      units: units,
      max: max,
    );

    test('none on a short queue, one more per further five minutes', () {
      expect(<int>[0, 4, 5, 9, 10, 15, 20, 90].map(count), <int>[
        0,
        0,
        1,
        1,
        2,
        3,
        4,
        4,
      ]);
    });

    test('never more than the units there are to take', () {
      expect(count(90, max: 20), 8, reason: 'unit 0 stays hosted');
      expect(count(90, units: 1), 0);
      expect(count(90, units: 0), 0);
      expect(count(90, max: 0), 0, reason: 'CLOUD_UNITS_MAX=0 switches it off');
    });
  });

  group('claim order', () {
    test('lanes start apart and each covers every unit but 0', () {
      for (int machines = 1; machines <= 8; machines++) {
        final List<List<int>> orders = <List<int>>[
          for (int k = 0; k < machines; k++)
            cloudClaimOrder(9, CloudLane(k, machines)),
        ];
        for (final List<int> o in orders) {
          expect(o.toSet(), <int>{1, 2, 3, 4, 5, 6, 7, 8});
          expect(o, hasLength(8));
        }
        expect(
          orders.map((List<int> o) => o.first).toSet(),
          hasLength(machines),
        );
      }
    });

    test('own units first, then the next lane\'s', () {
      expect(cloudClaimOrder(9, const CloudLane(1, 3)), <int>[
        2, 5, 8, //
        3, 6, //
        1, 4, 7,
      ]);
    });

    test('machines started together claim different units', () async {
      final List<int> firsts = <int>[
        for (int k = 0; k < 4; k++)
          (await LocalUnitQueue(
            total: 9,
            digest: '0123456789abcdef',
            queuedOnly: true,
            order: (int n, Set<int> _) => cloudClaimOrder(n, CloudLane(k, 4)),
            readStatuses: () async => <CommitStatus>[],
            readPlacement: () async => (
              running: <int>{},
              queued: <int>{for (int i = 0; i < 9; i++) i},
            ),
          ).claim())!.index,
      ];
      expect(firsts.toSet(), hasLength(4));
    });

    test('only a queued unit is claimed, and never unit 0', () async {
      final LocalUnitQueue q = LocalUnitQueue(
        total: 9,
        digest: '0123456789abcdef',
        queuedOnly: true,
        order: (int n, Set<int> _) => cloudClaimOrder(n, const CloudLane(0, 1)),
        readStatuses: () async => <CommitStatus>[],
        readPlacement: () async => (running: <int>{1, 2}, queued: <int>{0, 7}),
      );
      expect((await q.claim())?.index, 7);
      expect(await q.claim(), isNull);
    });
  });

  test('lane parsing', () {
    expect('${CloudLane.tryParse('2/4')}', '2/4');
    for (final String bad in <String>['', '4/4', '1', '-1/2', '0/0', '1/2;x']) {
      expect(CloudLane.tryParse(bad), isNull, reason: bad);
    }
  });

  group('phase', () {
    CloudPhase phase(List<Map<String, dynamic>> checks) =>
        cloudPhase(checks, _sha, queued: queuedHostedUnits(checks, _sha, 9));

    test('waits while plan or the host libraries are not through', () {
      expect(
        phase(<Map<String, dynamic>>[_check('plan', 'in_progress')]),
        CloudPhase.wait,
      );
      expect(
        phase(<Map<String, dynamic>>[
          _check('plan', 'completed', conclusion: 'success'),
          _check('host-test-libs (rust)', 'queued'),
        ]),
        CloudPhase.wait,
      );
    });

    test('claims a queued shard, not shard 0 alone', () {
      final Map<String, dynamic> plan = _check(
        'plan',
        'completed',
        conclusion: 'success',
      );
      expect(
        phase(<Map<String, dynamic>>[
          plan,
          _check('unit-tests (3/9)', 'queued'),
        ]),
        CloudPhase.claim,
      );
      expect(
        phase(<Map<String, dynamic>>[
          plan,
          _check('unit-tests (0/9)', 'queued'),
        ]),
        CloudPhase.done,
      );
    });

    test('is done when every shard started, or there is no full suite', () {
      expect(
        phase(<Map<String, dynamic>>[
          _check('plan', 'completed'),
          _check('unit-tests (3/9)', 'in_progress'),
        ]),
        CloudPhase.done,
      );
      expect(
        phase(<Map<String, dynamic>>[
          _check('plan', 'completed'),
          _check(
            r'unit-tests (${{ matrix.shard }}/${{ strategy.job-total }})',
            'completed',
            conclusion: 'skipped',
          ),
        ]),
        CloudPhase.done,
      );
      expect(phase(<Map<String, dynamic>>[]), CloudPhase.done);
    });

    test('another commit\'s checks say nothing', () {
      expect(
        phase(<Map<String, dynamic>>[
          _check('unit-tests (3/9)', 'queued', sha: 'f' * 40),
        ]),
        CloudPhase.done,
      );
    });
  });

  group('whose code runs', () {
    Map<String, dynamic> pull({
      String head = 'hajisensai/fushi',
      String base = 'develop',
      String state = 'open',
      String author = 'hajisensai',
      List<String> labels = const <String>[],
    }) => <String, dynamic>{
      'state': state,
      'user': <String, dynamic>{'login': author},
      'labels': <dynamic>[
        for (final String l in labels) <String, dynamic>{'name': l},
      ],
      'head': <String, dynamic>{
        'repo': <String, dynamic>{'full_name': head},
      },
      'base': <String, dynamic>{'ref': base},
    };
    String? refusal(Map<String, dynamic> p) => cloudUnitsRefusal(
      p,
      repo: 'hajisensai/Fushi',
      allowlist: <String>['hajisensai', 'W1ght'],
    );

    test('an allowed author\'s branch in this repository', () {
      expect(refusal(pull()), isNull);
      expect(
        refusal(pull(author: 'x', labels: <String>['merge-approved'])),
        isNull,
      );
      expect(refusal(pull(author: 'x')), isNotNull);
      expect(refusal(pull(state: 'closed')), isNotNull);
      expect(refusal(pull(base: 'main')), isNotNull);
    });

    test('never a fork, whatever else is true of it', () {
      for (final String author in <String>['hajisensai', 'W1ght', 'x']) {
        expect(
          refusal(
            pull(
              head: 'x/fushi',
              author: author,
              labels: <String>['merge-approved'],
            ),
          ),
          contains('head branch'),
        );
      }
      // A deleted fork has no head repository.
      final Map<String, dynamic> gone = pull();
      (gone['head'] as Map<String, dynamic>)['repo'] = null;
      expect(refusal(gone), contains('head branch'));
    });
  });

  group('asking for machines', () {
    const String url =
        'https://api.anthropic.com/v1/claude_code/routines/trig_01Ab/fire';
    final String workflow = File(
      '../.github/workflows/main.yml',
    ).readAsStringSync();

    Future<(String, List<String>)> fire({
      required int waited,
      Map<String, String> env = const <String, String>{},
      List<int> answers = const <int>[],
    }) async {
      final List<String> sent = <String>[];
      final DateTime now = DateTime.utc(2026, 12, 23, 9);
      final String result = await fireCloudUnits(
        env: <String, String>{
          'CLOUD_UNITS_FIRE_URL': url,
          'CLOUD_UNITS_FIRE_TOKEN': 't',
          'PR_NUMBER': '7',
          'GITHUB_REPOSITORY': 'o/r',
          'GITHUB_RUN_ID': '1',
          ...env,
        },
        workflow: workflow,
        now: now,
        gh: (List<String> args) async => ProcessResult(
          0,
          0,
          '${now.subtract(Duration(minutes: waited)).toIso8601String()}\n',
          '',
        ),
        post: (Uri u, String token, String text) async {
          expect('$u', url);
          expect(token, 't');
          sent.add(text);
          return (
            status: sent.length <= answers.length
                ? answers[sent.length - 1]
                : 200,
            body: '',
          );
        },
      );
      return (result, sent);
    }

    test('one start per machine, each with its own lane', () async {
      final (String result, List<String> sent) = await fire(waited: 16);
      expect(sent, <String>['pr=7 lane=0/3', 'pr=7 lane=1/3', 'pr=7 lane=2/3']);
      expect(result, contains('started 3'));
    });

    test('nothing without a queue, a trigger, a PR or a budget', () async {
      expect((await fire(waited: 2)).$2, isEmpty);
      for (final Map<String, String> env in <Map<String, String>>[
        <String, String>{'CLOUD_UNITS_FIRE_URL': ''},
        <String, String>{'CLOUD_UNITS_FIRE_TOKEN': ''},
        <String, String>{'PR_NUMBER': ''},
        <String, String>{'CLOUD_UNITS_MAX': '0'},
      ]) {
        expect((await fire(waited: 60, env: env)).$2, isEmpty, reason: '$env');
      }
    });

    test('a refused start is not tried again', () async {
      final (String result, List<String> sent) = await fire(
        waited: 30,
        answers: <int>[200, 429],
      );
      expect(sent, hasLength(2));
      expect(result, 'started 1 of 4, then HTTP 429');
    });

    test('the token only goes to a trigger of the Claude API', () {
      expect(isCloudFireUrl(Uri.parse(url)), isTrue);
      for (final String bad in <String>[
        'http://api.anthropic.com/v1/claude_code/routines/trig_01Ab/fire',
        'https://api.anthropic.com.evil.example/v1/claude_code/routines/trig_01Ab/fire',
        'https://x@api.anthropic.com/v1/claude_code/routines/trig_01Ab/fire',
        'https://api.anthropic.com/v1/messages',
      ]) {
        expect(isCloudFireUrl(Uri.parse(bad)), isFalse, reason: bad);
      }
    });
  });

  test('the host libraries of a run: the whole one, plus the split half', () {
    Map<String, dynamic> a(int id, String name, {bool expired = false}) =>
        <String, dynamic>{'id': id, 'name': name, 'expired': expired};
    expect(hostLibsArtifacts(<Map<String, dynamic>>[a(1, 'x')]), isNull);
    expect(
      hostLibsArtifacts(<Map<String, dynamic>>[
        a(3, kHostLibsArtifact),
        a(5, kHostLibsArtifact),
        a(9, kHostLibsArtifact, expired: true),
      ]),
      <int>[5],
    );
    expect(
      hostLibsArtifacts(<Map<String, dynamic>>[
        a(3, kHostLibsArtifact),
        a(4, '$kHostLibsArtifact$kHostLibsSplitSuffix'),
      ]),
      <int>[4, 3],
    );
  });

  test('the command line takes only what it knows', () {
    final CloudUnitsOptions o = CloudUnitsOptions.parse(<String>[
      '--pr=12',
      '--lane=1/3',
    ]);
    expect((o.pr, '${o.lane}'), (12, '1/3'));
    for (final List<String> bad in <List<String>>[
      <String>[],
      <String>['--pr=0'],
      <String>['--pr=1;id'],
      <String>['--pr=1', '--pr=2'],
      <String>['--pr=1', '--lane=3/3'],
      <String>['--pr=1', '--units=3'],
      <String>['--measure', '--ref=x'],
      <String>['--push'],
    ]) {
      expect(
        () => CloudUnitsOptions.parse(bad),
        throwsFormatException,
        reason: '$bad',
      );
    }
  });

  test('a cloud machine runs the very command of the hosted shard', () {
    final CiJob job = parseCiWorkflow(
      'main.yml',
      File('../.github/workflows/main.yml').readAsStringSync(),
    ).jobs.singleWhere((CiJob j) => j.id == 'unit-tests');
    final String line = job.sequence
        .singleWhere((CiStep s) => s.id == 'tests')
        .script
        .singleWhere((String l) => l.contains('flutter_test_failures.dart'))
        .trim();
    expect(
      line,
      'dart ${cloudUnitCommand(index: 1, total: 9, timings: 'T').join(' ')}'
          .replaceFirst(
            '--file-shard=1/9',
            r'--file-shard=${{ matrix.shard }}/${{ strategy.job-total }}',
          )
          .replaceFirst(
            '--suite-timings=T',
            r'--suite-timings="$RUNNER_TEMP/suite-timings/suite_timings.json"',
          ),
    );
  });
}
