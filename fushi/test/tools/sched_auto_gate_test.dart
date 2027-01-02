// tests-for-changes: fushi/tool/sched/**
// tests-for-changes: fushi/tool/local_gate.dart
// tests-for-changes: fushi/tool/test_flow/local_gate_lock.dart
// tests-for-changes: fushi/tool/test_flow/merge_permission.dart
//
// The shared scheduler daemon's automatic gate claims
// (tool/sched/sched_auto_gate.dart): which open pull requests get a local
// gate run started for them, at which priority, when a run is ended, and
// what the daemon does around it. GitHub, git and the gate processes are
// fakes; nothing here lists a real pull request or starts a gate.
// The fork boundary has a file of its own
// (sched_auto_gate_fork_guard_test.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_auto_gate.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_launch.dart'
    show
        SchedReleasedSource,
        SchedScope,
        kSchedScopeEnv,
        kSchedScopeTest,
        schedDartExecutable,
        schedScope;
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart' show kSchedGeneration;
import '../../tool/sched/sched_remote.dart' show SchedRemoteEntry;
import '../../tool/sched/sched_remote_cloud.dart' show SchedCloudSigned;
import '../../tool/test_flow/local_gate_lock.dart';
import '../../tool/test_flow/local_gate_conclusion.dart';

const List<String> _allow = <String>['hajisensai', 'W1ght'];

String _sha(int n) => n.toRadixString(16).padLeft(40, '0');

AutoGatePr _pr(
  int number, {
  String? sha,
  String head = 'fix/thing',
  String base = 'develop',
  String author = 'hajisensai',
  List<String> labels = const <String>[],
  bool draft = false,
  bool fork = false,
  bool gateGreen = false,
  Set<String> queued = const <String>{},
}) => AutoGatePr(
  number: number,
  sha: sha ?? _sha(number),
  headRef: head,
  baseRef: base,
  author: author,
  labels: labels,
  draft: draft,
  fork: fork,
  gateGreen: gateGreen,
  queuedUnits: queued,
);

/// What `gh pr list --json` answers for [prs].
String _listJson(List<AutoGatePr> prs) => jsonEncode(<Object?>[
  for (final AutoGatePr p in prs)
    <String, Object?>{
      'number': p.number,
      'headRefOid': p.sha,
      'headRefName': p.headRef,
      'baseRefName': p.baseRef,
      'author': <String, Object?>{'login': p.author},
      'labels': <Object?>[
        for (final String l in p.labels) <String, Object?>{'name': l},
      ],
      'isDraft': p.draft,
      'isCrossRepository': p.fork,
      'statusCheckRollup': <Object?>[
        <String, Object?>{'__typename': 'CheckRun', 'name': 'analyze'},
        for (final String name in p.queuedUnits)
          <String, Object?>{
            '__typename': 'CheckRun',
            'name': name,
            'status': 'QUEUED',
          },
        if (p.gateGreen)
          <String, Object?>{
            '__typename': 'StatusContext',
            'context': 'gate',
            'state': 'SUCCESS',
          },
      ],
    },
]);

AutoGatePlan _plan(
  List<AutoGatePr> open, {
  List<AutoGateClaim> running = const <AutoGateClaim>[],
  bool idle = true,
  String? Function(String sha)? settled,
  List<String>? allowlist = _allow,
  int maxRunning = kAutoGateMaxRunning,
}) => autoGatePlan(
  open: open,
  running: running,
  base: 'develop',
  allowlist: allowlist,
  settled: settled ?? (String _) => null,
  idleCapacity: idle,
  maxRunning: maxRunning,
);

List<int> _numbers(List<AutoGateClaim> claims) => <int>[
  for (final AutoGateClaim c in claims) c.pr.number,
];

/// A fake world for [SchedAutoGate]: the open pull requests, the started
/// runs (ended by completing [exits]) and the killed pids.
class _World {
  _World(this.tmp);
  final Directory tmp;

  List<AutoGatePr> open = <AutoGatePr>[];
  Error? listError;
  int lists = 0;
  bool idle = true;

  /// The daemon's own answer, when a daemon drives the gate.
  bool Function()? idleFn;

  /// The environment the daemon gave for the runs, when a daemon drives it.
  Map<String, String>? environment;
  int nowUs = 1000000000;
  final List<String> logs = <String>[];
  final List<AutoGateClaim> started = <AutoGateClaim>[];
  final Map<int, Completer<int>> exits = <int, Completer<int>>{};
  final List<int> killed = <int>[];

  /// The develop commit whose full run waits, and how often that was asked.
  String? release;
  SchedCloudSigned? looked;
  int releaseAsked = 0;

  String get common => '${tmp.path}/common';

  AutoGateConfig config({int pollSeconds = 120, int maxRunning = 2}) =>
      AutoGateConfig(
        checkout: tmp.path.replaceAll(r'\', '/'),
        pollEvery: Duration(seconds: pollSeconds),
        maxRunning: maxRunning,
      );

  SchedAutoGate gate() => SchedAutoGate(
    logDir: Directory('${tmp.path}/logs'),
    idleCapacity: () => idleFn?.call() ?? idle,
    log: logs.add,
    list: (AutoGateConfig _) async {
      lists++;
      if (listError != null) throw listError!;
      return _listJson(open);
    },
    allowlist: (AutoGateConfig _) async => _allow,
    release: (AutoGateConfig _) async {
      releaseAsked++;
      return (sha: release, cloud: looked);
    },
    launch: (AutoGateConfig _, AutoGateClaim claim, File _) async {
      started.add(claim);
      final int pid = 5000 + started.length;
      exits[pid] = Completer<int>();
      return AutoGateChild(pid, exits[pid]!.future);
    },
    kill: (int pid) {
      killed.add(pid);
      // What ending the process tree does to the run.
      if (!exits[pid]!.isCompleted) exits[pid]!.complete(-1);
    },
    commonDir: (String _) => common,
    nowUs: () => nowUs,
  );

  void advance(Duration d) => nowUs += d.inMicroseconds;

  /// Puts a local_gate.dart into the checkout ([config]) and returns its
  /// gate code, as a run there would compute it.
  String gateCode() {
    final File gate = File('${tmp.path}/fushi/tool/local_gate.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}\n');
    return gateCodeHash(gate);
  }

  /// A gate record of [sha] with results for [items], by [gateCode]: the
  /// fields readGateConclusion reads, as local_gate_reuse.dart
  /// writeGateRecord writes them (local_gate_reuse_test pins that the two
  /// agree; this file stays off the gate's judging code, as the daemon does).
  void record(String sha, List<String> items, {required String gateCode}) {
    final Directory dir = gateRecordsDir(common)..createSync(recursive: true);
    File('${dir.path}/$sha.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'v': kLocalGateRecordVersion,
        'gateCode': gateCode,
        'sha': sha,
        'mergeBase': _sha(999),
        'at': DateTime.now().toUtc().toIso8601String(),
        'items': <String, Object?>{
          for (final String i in items)
            i: <String, Object?>{'ok': true, 'summary': 'ok'},
        },
      }),
    );
  }

  /// The run of [pid] ends with [code]; lets the gate take note.
  Future<void> end(int pid, int code) async {
    exits[pid]!.complete(code);
    await pumpEventQueue();
  }
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sched_auto_gate'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A handle still closing on Windows.
    }
  });

  group('the workers config switch', () {
    Directory checkout() {
      final Directory d = Directory('${tmp.path}/repo')..createSync();
      Directory('${d.path}/.git').createSync();
      File('${d.path}/fushi/tool/local_gate.dart').createSync(recursive: true);
      return d;
    }

    test('assistance is a separate explicit switch, never a full gate', () {
      final String path = checkout().path;
      AutoGateConfig read(Object? enabled, {bool both = false}) =>
          AutoGateConfig.read(<String, Object?>{
            'autoAssist': <String, Object?>{
              'checkout': path,
              'enabled': enabled,
            },
            if (both) 'autoGate': <String, Object?>{'enabled': true},
          }, configPath: '/etc/workers.json');
      for (final Object? value in <Object?>[null, false, 'true', 1]) {
        expect(read(value).enabled, isFalse);
      }
      expect(read(true, both: true).enabled, isFalse);
      final AutoGateConfig c = read(true);
      expect(c.enabled, isTrue);
      expect(c.assistOnly, isTrue);
      expect(
        autoGateCommand(c, AutoGateClaim(_pr(1), SchedPriority.normal)),
        contains('--assist-hosted'),
      );
      expect(
        () => autoGateCommand(
          c,
          AutoGateClaim(_pr(1, fork: true), SchedPriority.normal),
        ),
        throwsStateError,
      );
    });

    test('no "autoGate" object: off, and it says where it looked', () {
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'workers': <Object?>[],
      }, configPath: '/etc/workers.json');
      expect(c.enabled, isFalse);
      expect(c.why, 'no "autoGate" in /etc/workers.json');
    });

    test('cloud machines turn assistance on, unless the config says '
        'something itself', () {
      final Directory repo = checkout();
      AutoGateConfig read(Map<String, Object?> json, {bool cloud = true}) =>
          AutoGateConfig.read(
            json,
            configPath: '${repo.path}/fushi/tool/dist_test/workers.local.json',
            cloudCounts: cloud,
            assistRuns: 3,
          );
      final AutoGateConfig on = read(<String, Object?>{});
      expect(on.enabled, isTrue, reason: on.why);
      expect(on.assistOnly, isTrue);
      expect(on.maxRunning, 3, reason: 'as many as the machines are for');
      expect(
        read(<String, Object?>{
          'autoAssist': <String, Object?>{'enabled': true, 'maxRunning': 1},
        }).maxRunning,
        1,
      );
      expect(
        read(<String, Object?>{'autoGate': <String, Object?>{}}).maxRunning,
        kAutoGateMaxRunning,
      );
      expect(read(<String, Object?>{}, cloud: false).enabled, isFalse);
      expect(
        read(<String, Object?>{
          'autoAssist': <String, Object?>{'enabled': false},
        }).enabled,
        isFalse,
      );
      expect(
        read(<String, Object?>{'autoGate': <String, Object?>{}}).assistOnly,
        isFalse,
      );
    });

    test('"enabled": false switches the whole thing off', () {
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'autoGate': <String, Object?>{
          'enabled': false,
          'checkout': checkout().path,
        },
      }, configPath: '/etc/workers.json');
      expect(c.enabled, isFalse);
      expect(c.why, contains('"autoGate.enabled" is false'));
    });

    test('on with a named checkout; defaults for the rest', () {
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'autoGate': <String, Object?>{'checkout': checkout().path},
      }, configPath: '/etc/workers.json');
      expect(c.enabled, isTrue, reason: c.why);
      expect(c.checkout, checkout().path.replaceAll(r'\', '/'));
      expect(c.repo, 'hajisensai/Fushi');
      expect(c.base, 'develop');
      expect(c.pollEvery, kAutoGatePollEvery);
      expect(c.maxRunning, kAutoGateMaxRunning);
    });

    test('the checkout defaults to the one the config file is in', () {
      final Directory repo = checkout();
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'autoGate': <String, Object?>{},
      }, configPath: '${repo.path}/fushi/tool/dist_test/workers.local.json');
      expect(c.enabled, isTrue, reason: c.why);
      expect(c.checkout, repo.absolute.path.replaceAll(r'\', '/'));
    });

    test('a config in no checkout must name one', () {
      final Directory bare = Directory('${tmp.path}/bare')..createSync();
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'autoGate': <String, Object?>{},
      }, configPath: '${bare.path}/workers.json');
      // (The temp directory itself may sit inside some checkout on a
      // developer machine; then there is no local_gate.dart in it.)
      expect(c.enabled, isFalse);
    });

    test('what it cannot use turns it off, never throws', () {
      final String repo = checkout().path;
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{'checkout': 'relative/path'},
        <String, Object?>{'checkout': 7},
        <String, Object?>{'checkout': '${tmp.path}/nowhere'},
        <String, Object?>{'checkout': repo, 'repo': 'not a repo'},
        <String, Object?>{'checkout': repo, 'base': 'a b'},
        <String, Object?>{'checkout': repo, 'pollSeconds': 'often'},
        <String, Object?>{'checkout': repo, 'maxRunning': 1.5},
      ]) {
        final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
          'autoGate': bad,
        }, configPath: '/etc/workers.json');
        expect(c.enabled, isFalse, reason: '$bad');
        expect(c.why, isNotEmpty);
      }
      expect(
        AutoGateConfig.read(<String, Object?>{
          'autoGate': 'yes',
        }, configPath: '/etc/workers.json').enabled,
        isFalse,
      );
    });

    test('the poll interval has a floor, the run count a range', () {
      final AutoGateConfig c = AutoGateConfig.read(<String, Object?>{
        'autoGate': <String, Object?>{
          'checkout': checkout().path,
          'pollSeconds': 1,
          'maxRunning': 99,
        },
      }, configPath: '/etc/workers.json');
      expect(c.pollEvery, kAutoGatePollMin);
      expect(c.maxRunning, 4);
    });
  });

  group('what gh says about a pull request', () {
    test('a list entry is read whole', () {
      final List<AutoGatePr> prs = AutoGatePr.parseList(
        _listJson(<AutoGatePr>[
          _pr(
            7,
            head: 'integ/2026-12-14',
            author: 'W1ght',
            labels: <String>['merge-approved'],
            gateGreen: true,
          ),
        ]),
      );
      expect(prs, hasLength(1));
      final AutoGatePr p = prs.single;
      expect(p.number, 7);
      expect(p.sha, _sha(7));
      expect(p.headRef, 'integ/2026-12-14');
      expect(p.baseRef, 'develop');
      expect(p.author, 'W1ght');
      expect(p.labels, <String>['merge-approved']);
      expect(p.draft, isFalse);
      expect(p.fork, isFalse);
      expect(p.gateGreen, isTrue);
      expect(p.integ, isTrue);
    });

    test('gate counts only as the status context "gate" = success', () {
      AutoGatePr read(List<Object?> rollup) =>
          AutoGatePr.fromJson(<String, Object?>{
            'number': 1,
            'headRefOid': _sha(1),
            'isDraft': false,
            'isCrossRepository': false,
            'statusCheckRollup': rollup,
          })!;
      expect(read(<Object?>[]).gateGreen, isFalse);
      expect(
        read(<Object?>[
          <String, Object?>{'context': 'gate', 'state': 'PENDING'},
        ]).gateGreen,
        isFalse,
      );
      expect(
        read(<Object?>[
          <String, Object?>{'context': 'local-gate/tests', 'state': 'SUCCESS'},
          <String, Object?>{'name': 'gate', 'conclusion': 'SUCCESS'},
        ]).gateGreen,
        isFalse,
        reason: 'a check run that happens to be named gate is not the status',
      );
      expect(
        read(<Object?>[
          <String, Object?>{'context': 'gate', 'state': 'SUCCESS'},
        ]).gateGreen,
        isTrue,
      );
    });

    test('an entry without a number or a full head commit is dropped', () {
      expect(AutoGatePr.fromJson(<String, Object?>{'number': 3}), isNull);
      expect(
        AutoGatePr.fromJson(<String, Object?>{
          'number': 3,
          'headRefOid': 'abc',
        }),
        isNull,
      );
      expect(AutoGatePr.fromJson('nonsense'), isNull);
      expect(() => AutoGatePr.parseList('{}'), throwsFormatException);
    });
  });

  group('which pull requests are claimed', () {
    test('an allowlisted author\'s in-repo PR into develop is', () {
      expect(
        autoGateSkipReason(_pr(1), base: 'develop', allowlist: _allow),
        isNull,
      );
      expect(
        autoGateSkipReason(
          _pr(1, author: 'w1ght'),
          base: 'develop',
          allowlist: _allow,
        ),
        isNull,
        reason: 'GitHub logins compare case-insensitively',
      );
    });

    test('an outside author is not, unless the PR carries merge-approved', () {
      expect(
        autoGateSkipReason(
          _pr(1, author: 'somebody'),
          base: 'develop',
          allowlist: _allow,
        ),
        contains('not on the merge allowlist'),
      );
      expect(
        autoGateSkipReason(
          _pr(1, author: 'somebody', labels: <String>['merge-approved']),
          base: 'develop',
          allowlist: _allow,
        ),
        isNull,
      );
      expect(
        autoGateSkipReason(_pr(1), base: 'develop', allowlist: null),
        isNotNull,
        reason: 'an unreadable allowlist has nobody on it',
      );
    });

    test('a draft is not', () {
      expect(
        autoGateSkipReason(
          _pr(1, draft: true),
          base: 'develop',
          allowlist: _allow,
        ),
        'a draft',
      );
      expect(
        autoGateSkipReason(
          _pr(1, draft: true),
          base: 'develop',
          allowlist: _allow,
          assist: true,
        ),
        isNull,
        reason: 'its queued hosted shards may be run for it',
      );
      for (final AutoGatePr pr in <AutoGatePr>[
        _pr(1, draft: true, fork: true),
        _pr(1, draft: true, author: 'external'),
      ]) {
        expect(
          autoGateSkipReason(
            pr,
            base: 'develop',
            allowlist: _allow,
            assist: true,
          ),
          isNotNull,
        );
      }
    });

    test('a head that already has gate = success is not', () {
      expect(
        autoGateSkipReason(
          _pr(1, gateGreen: true),
          base: 'develop',
          allowlist: _allow,
        ),
        'gate is success already',
      );
    });

    test('a PR into another branch is not (a stacked PR)', () {
      expect(
        autoGateSkipReason(
          _pr(1, base: 'feat/base'),
          base: 'develop',
          allowlist: _allow,
        ),
        'targets feat/base, not develop',
      );
    });
  });

  group('one poll\'s plan', () {
    test('integ/* runs at gate priority, anything else at normal', () {
      final AutoGatePlan integ = _plan(<AutoGatePr>[
        _pr(1, head: 'integ/2026-12-14'),
      ]);
      expect(integ.start.single.priority, SchedPriority.gate);
      final AutoGatePlan plain = _plan(<AutoGatePr>[_pr(2)]);
      expect(plain.start.single.priority, SchedPriority.normal);
    });

    test('an ordinary PR starts only with an idle slot', () {
      final AutoGatePlan busy = _plan(<AutoGatePr>[_pr(2)], idle: false);
      expect(busy.start, isEmpty);
      expect(busy.waiting.single.number, 2);
      // An integration PR does not wait for one.
      final AutoGatePlan integ = _plan(<AutoGatePr>[
        _pr(1, head: 'integ/x'),
      ], idle: false);
      expect(_numbers(integ.start), <int>[1]);
    });

    test('ordinary PRs go one at a time, the newest first', () {
      final AutoGatePlan p = _plan(<AutoGatePr>[_pr(2), _pr(9), _pr(5)]);
      expect(_numbers(p.start), <int>[9]);
      expect(
        <int>[for (final AutoGatePr w in p.waiting) w.number],
        <int>[5, 2],
      );
      // Nor beside a run already going.
      final AutoGatePlan beside = _plan(
        <AutoGatePr>[_pr(2), _pr(9)],
        running: <AutoGateClaim>[AutoGateClaim(_pr(9), SchedPriority.normal)],
      );
      expect(beside.start, isEmpty);
    });

    test('integration PRs come first and fill up to maxRunning', () {
      final AutoGatePlan p = _plan(<AutoGatePr>[
        _pr(9),
        _pr(3, head: 'integ/a'),
        _pr(4, head: 'integ/b'),
        _pr(5, head: 'integ/c'),
      ]);
      expect(_numbers(p.start), <int>[5, 4]);
      expect(
        p.start.every((AutoGateClaim c) => c.priority == SchedPriority.gate),
        isTrue,
      );
      expect(
        <int>[for (final AutoGatePr w in p.waiting) w.number],
        <int>[3, 9],
      );
    });

    test('a head this machine already knows is not started again', () {
      final AutoGatePlan p = _plan(<AutoGatePr>[
        _pr(1),
        _pr(2),
      ], settled: (String sha) => sha == _sha(2) ? 'on record' : null);
      expect(_numbers(p.start), <int>[1]);
      expect(p.skipped, <int, String>{2: 'on record'});
    });

    test('a head whose run is going is neither restarted nor ended', () {
      final AutoGateClaim going = AutoGateClaim(
        _pr(1, head: 'integ/a'),
        SchedPriority.gate,
      );
      final AutoGatePlan p = _plan(
        <AutoGatePr>[_pr(1, head: 'integ/a')],
        running: <AutoGateClaim>[going],
      );
      expect(p.start, isEmpty);
      expect(p.cancel, isEmpty);
      expect(p.skipped, isEmpty);
    });

    test('a new push ends the run of the old head and claims the new', () {
      final AutoGateClaim old = AutoGateClaim(
        _pr(1, head: 'integ/a', sha: _sha(100)),
        SchedPriority.gate,
      );
      final AutoGatePlan p = _plan(
        <AutoGatePr>[_pr(1, head: 'integ/a', sha: _sha(101))],
        running: <AutoGateClaim>[old],
      );
      expect(p.cancel.keys.single, same(old));
      expect(p.cancel.values.single, contains('a new push'));
      expect(p.start.single.pr.sha, _sha(101));
    });

    test('a PR that is closed ends its run', () {
      final AutoGateClaim old = AutoGateClaim(_pr(1), SchedPriority.normal);
      final AutoGatePlan p = _plan(
        <AutoGatePr>[_pr(2)],
        running: <AutoGateClaim>[old],
      );
      expect(p.cancel.values.single, 'the pull request is no longer open');
      // The slot it frees is used at once.
      expect(_numbers(p.start), <int>[2]);
    });

    test('two PRs of one head commit get one run', () {
      final AutoGatePlan p = _plan(<AutoGatePr>[
        _pr(1, sha: _sha(50), head: 'integ/a'),
        _pr(2, sha: _sha(50), head: 'integ/b'),
      ]);
      expect(p.start, hasLength(1));
      expect(p.skipped.values.single, 'another pull request has this head');
    });

    test('skipped PRs take no room', () {
      final AutoGatePlan p = _plan(<AutoGatePr>[
        _pr(9, draft: true),
        _pr(8, author: 'somebody'),
        _pr(7, gateGreen: true),
        _pr(6),
      ]);
      expect(_numbers(p.start), <int>[6]);
      expect(p.skipped.keys, unorderedEquals(<int>[9, 8, 7]));
    });
  });

  group('the claim ledger', () {
    late AutoGateLedger ledger;
    setUp(() => ledger = AutoGateLedger(Directory('${tmp.path}/claims')));

    test('assistance that ended green may be repeated, a few times', () {
      for (int i = 1; i <= kAutoAssistMaxStarts; i++) {
        expect(ledger.read(_sha(1))?.settled(assist: true), isNull);
        ledger.noteStart(1, _sha(1));
        ledger.noteEnd(_sha(1), 0, cancelled: false);
        expect(ledger.read(_sha(1))!.settled(), isNotNull);
      }
      expect(ledger.read(_sha(1))!.settled(assist: true), isNotNull);
      ledger.noteStart(1, _sha(2));
      ledger.noteEnd(_sha(2), 1, cancelled: false);
      expect(ledger.read(_sha(2))!.settled(assist: true), isNotNull);
    });

    test('a head that came out red is settled: never claimed again', () {
      ledger.noteStart(1, _sha(1));
      expect(ledger.read(_sha(1))!.settled(), isNull, reason: 'still going');
      ledger.noteEnd(_sha(1), 1, cancelled: false);
      expect(
        ledger.read(_sha(1))!.settled(),
        'claimed before: local_gate exited 1',
      );
      // Read back by another instance (the next daemon).
      expect(
        AutoGateLedger(
          Directory('${tmp.path}/claims'),
        ).read(_sha(1))!.settled(),
        isNotNull,
      );
    });

    test('green, not permitted and status-not-written are settled too', () {
      for (final int code in <int>[0, 74, 77, 64]) {
        ledger
          ..noteStart(code, _sha(code))
          ..noteEnd(_sha(code), code, cancelled: false);
        expect(ledger.read(_sha(code))!.settled(), isNotNull, reason: '$code');
      }
    });

    test('a run that could not set the commit up is repeated once', () {
      ledger
        ..noteStart(1, _sha(1))
        ..noteEnd(_sha(1), kAutoGateExitSetup, cancelled: false);
      expect(ledger.read(_sha(1))!.settled(), isNull);
      ledger
        ..noteStart(1, _sha(1))
        ..noteEnd(_sha(1), kAutoGateExitSetup, cancelled: false);
      expect(
        ledger.read(_sha(1))!.settled(),
        'started 2 times without a conclusion',
      );
    });

    test('a run ended from here is no conclusion', () {
      ledger
        ..noteStart(1, _sha(1))
        ..noteEnd(_sha(1), -1, cancelled: true);
      expect(ledger.read(_sha(1))!.settled(), isNull);
    });

    test('a run refused because another holds the lock was no start', () {
      for (int i = 0; i < 5; i++) {
        ledger
          ..noteStart(1, _sha(1))
          ..noteEnd(_sha(1), kAutoGateExitBusy, cancelled: false);
      }
      expect(ledger.read(_sha(1))!.starts, 0);
      expect(ledger.read(_sha(1))!.settled(), isNull);
    });

    test('a start nobody saw end (the daemon died) is repeated once', () {
      ledger.noteStart(1, _sha(1));
      expect(ledger.read(_sha(1))!.settled(), isNull);
      ledger.noteStart(1, _sha(1));
      expect(ledger.read(_sha(1))!.settled(), isNotNull);
    });
  });

  group('the poller', () {
    late _World w;
    setUp(() => w = _World(tmp));

    const String unit = 'unit-tests (2/6)';
    AutoGateConfig assist() =>
        AutoGateConfig(checkout: tmp.path, assistOnly: true);

    test('only a complete launched matrix ends speculative work', () {
      final Map<String, dynamic> raw =
          (jsonDecode(_listJson(<AutoGatePr>[_pr(1)])) as List).single
              as Map<String, dynamic>;
      AutoGatePr read(List<String> statuses) {
        raw['statusCheckRollup'] = <Object?>[
          for (final (int i, String status) in statuses.indexed)
            <String, String>{
              '__typename': 'CheckRun',
              'name': 'unit-tests ($i/2)',
              'status': status,
            },
        ];
        return AutoGatePr.fromJson(raw)!;
      }

      final claim = AutoGateClaim(_pr(1), SchedPriority.normal);
      bool stops(List<String> statuses, {bool full = false}) => autoGatePlan(
        open: [read(statuses)],
        running: [claim],
        base: 'develop',
        allowlist: _allow,
        settled: (_) => null,
        idleCapacity: true,
        previousQueue: full ? null : {},
      ).cancel.containsKey(claim);
      expect(stops([]), isFalse);
      expect(stops(['IN_PROGRESS']), isFalse);
      expect(stops(['IN_PROGRESS', 'QUEUED']), isFalse);
      expect(stops(['IN_PROGRESS', 'WAITING']), isFalse);
      expect(stops(['IN_PROGRESS', 'COMPLETED']), isTrue);
      expect(stops(['IN_PROGRESS', 'COMPLETED'], full: true), isFalse);
    });

    test(
      'only a successful plan and queued dependency hint before matrix creation',
      () {
        final raw =
            (jsonDecode(_listJson([_pr(1)])) as List).single
                as Map<String, dynamic>;
        const host = 'host-test-libs';
        Map<String, String> check(
          String name,
          String status, [
          String? conclusion,
        ]) => {
          '__typename': 'CheckRun',
          'name': name,
          'status': status,
          if (conclusion != null) 'conclusion': conclusion,
        };
        final checks = [check(host, 'QUEUED')];
        raw['statusCheckRollup'] = checks;
        expect(AutoGatePr.fromJson(raw)!.queuedUnits, isEmpty);
        checks.addAll([
          check('plan', 'COMPLETED', 'SUCCESS'),
          check(host, 'COMPLETED', 'SKIPPED'),
          check(r'unit-tests (${{ matrix.shard }})', 'COMPLETED', 'SKIPPED'),
        ]);
        expect(AutoGatePr.fromJson(raw)!.queuedUnits, {host});
        checks.add(check(unit, 'IN_PROGRESS'));
        expect(AutoGatePr.fromJson(raw)!.queuedUnits, isEmpty);
      },
    );

    test('with the libraries cached the fast gate queues at once: every '
        'shared job is a hint, of a full run only its units', () {
      final Map<String, dynamic> raw =
          (jsonDecode(_listJson(<AutoGatePr>[_pr(1)])) as List).single
              as Map<String, dynamic>;
      Set<String> hints(Map<String, String> checks) {
        raw['statusCheckRollup'] = <Object?>[
          <String, String>{
            '__typename': 'CheckRun',
            'name': 'plan',
            'status': 'COMPLETED',
            'conclusion': 'SUCCESS',
          },
          for (final MapEntry<String, String> e in checks.entries)
            <String, String>{
              '__typename': 'CheckRun',
              'name': e.key,
              'status': e.value,
              if (e.value == 'COMPLETED') 'conclusion': 'SKIPPED',
            },
        ];
        return AutoGatePr.fromJson(raw)!.queuedUnits;
      }

      const Map<String, String> fast = <String, String>{
        'host-test-libs': 'COMPLETED',
        r'unit-tests (${{ matrix.shard }})': 'COMPLETED',
        'affected-tests (0/6)': 'IN_PROGRESS',
        'affected-tests (1/6)': 'QUEUED',
        'package-tests (rest)': 'QUEUED',
        'browser-extension': 'QUEUED',
        'build (analysis) / build': 'QUEUED',
      };
      expect(hints(fast), <String>{
        'affected-tests (1/6)',
        'package-tests (rest)',
        'browser-extension',
      });
      expect(hints(<String, String>{...fast, unit: 'QUEUED'}), <String>{unit});
      expect(hints(<String, String>{...fast, unit: 'IN_PROGRESS'}), isEmpty);
    });

    test('only unambiguous queued checks for a valid shard are hints', () {
      final Map<String, dynamic> raw =
          (jsonDecode(_listJson(<AutoGatePr>[_pr(1)])) as List).single
              as Map<String, dynamic>;
      raw['statusCheckRollup'] = <Object?>[
        for (final String name in <String>[
          unit,
          'unit-tests (6/6)',
          'unit-tests (1/0)',
          'affected-tests (1/3)',
          'unit-tests (3/6)',
        ])
          <String, String>{
            '__typename': 'CheckRun',
            'name': name,
            'status': 'QUEUED',
          },
        <String, String>{
          '__typename': 'CheckRun',
          'name': 'unit-tests (3/6)',
          'status': 'IN_PROGRESS',
        },
        <String, String>{'name': 'unit-tests (4/6)', 'status': 'QUEUED'},
      ];
      expect(AutoGatePr.fromJson(raw)!.queuedUnits, <String>{unit});
    });

    test(
      'assistance waits for sustained demand and idle capacity even for integ',
      () async {
        final SchedAutoGate g = w.gate()..configure(assist());
        expect(g.statusLines().first, contains('assist only'));
        w.open = <AutoGatePr>[
          _pr(1, queued: {unit}),
        ];
        await g.debugPoll();
        w.open = <AutoGatePr>[
          _pr(1, queued: {'unit-tests (1/6)'}),
        ];
        await g.debugPoll();
        w.open = <AutoGatePr>[
          _pr(1, head: 'integ/a', sha: _sha(77), queued: {unit}),
          _pr(2, queued: {unit}),
        ];
        await g.debugPoll();
        expect(w.started, isEmpty);
        w.idle = false;
        await g.debugPoll();
        expect(w.started, isEmpty);
        w.idle = true;
        await g.debugPoll();
        expect(_numbers(w.started), <int>[1]);
        expect(w.started.single.priority, SchedPriority.normal);
        await w.end(5001, 0);
        expect(AutoGateLedger.of(w.common).read(_sha(77)), isNull);
        expect(
          AutoGateLedger.of(
            w.common,
            assistOnly: true,
          ).read(_sha(77))!.settled(assist: true),
          isNull,
          reason: 'only nothing queued any more: more of it may be later',
        );
        w.open = <AutoGatePr>[
          _pr(2, queued: {unit}),
        ];
        await g.debugPoll();
        expect(_numbers(w.started), <int>[1, 2], reason: 'one start a poll');
        w.open = <AutoGatePr>[_pr(2, gateGreen: true)];
        await g.debugPoll();
        expect(w.killed, <int>[5002]);
        await pumpEventQueue();
      },
    );

    test(
      'failed listing breaks continuity and a mode change isolates claim records',
      () async {
        final SchedAutoGate g = w.gate()..configure(assist());
        w.open = <AutoGatePr>[
          _pr(1, queued: {unit}),
          _pr(2, fork: true, queued: {unit}),
          _pr(3, draft: true, queued: {unit}),
          _pr(4, author: 'external', queued: {unit}),
        ];
        await g.debugPoll();
        w.listError = StateError('offline');
        await g.debugPoll();
        w.listError = null;
        await g.debugPoll();
        expect(w.started, isEmpty);
        await g.debugPoll();
        expect(_numbers(w.started), <int>[3], reason: 'a draft too');
        await g.debugPoll();
        expect(_numbers(w.started), <int>[3, 1], reason: 'one start a poll');
        g.configure(w.config());
        await pumpEventQueue();
        expect(w.killed, <int>[5001, 5002]);
        expect(AutoGateLedger.of(w.common).read(_sha(1)), isNull);
        expect(
          AutoGateLedger.of(
            w.common,
            assistOnly: true,
          ).read(_sha(1))!.cancelled,
          isTrue,
        );
        await g.debugPoll();
        expect(_numbers(w.started), <int>[3, 1, 1]);
      },
    );

    test('the full run develop waits with: after every pull request, one at '
        'a time, not again once it is settled', () async {
      final SchedAutoGate g = w.gate()..configure(assist());
      w.release = _sha(900);
      w.open = <AutoGatePr>[
        _pr(1, queued: <String>{unit}),
      ];
      await g.debugPoll();
      // Seen queued once only: nothing of a pull request starts yet.
      expect(w.started.single.release, isTrue);
      expect(w.started.single.pr.sha, _sha(900));
      expect(g.running, isEmpty, reason: 'no pull request to end it by');
      expect(g.keepsAlive, isTrue);
      expect(g.statusLines().join(), contains('release.yml of develop'));
      await g.debugPoll();
      expect(w.started.map((AutoGateClaim c) => c.release), <bool>[
        true,
        false,
      ]);
      await g.debugPoll();
      expect(w.started, hasLength(2));
      w.exits[5001]!.complete(1);
      await pumpEventQueue();
      w.open = <AutoGatePr>[];
      await g.debugPoll();
      expect(w.started, hasLength(2), reason: 'one shard of it was red');
      w.release = _sha(901);
      w.idle = false;
      final int asked = w.releaseAsked;
      await g.debugPoll();
      expect(w.releaseAsked, asked);
      w.idle = true;
      await g.debugPoll();
      expect(w.started.last.pr.sha, _sha(901));
      g.configure(const AutoGateConfig.off('test'));
      expect(w.killed, contains(5003));
    });

    test('what a look at the mailbox said is logged once and stays in the '
        'status until the next look', () async {
      const String why = 'the mailbox of cloud-1 has a session in it';
      final SchedAutoGate g = w.gate()..configure(assist());
      w.looked = (nodes: const <String>{}, refused: why);
      await g.debugPoll();
      w.looked = null;
      await g.debugPoll();
      expect(w.logs.where((String l) => l.contains(why)), hasLength(1));
      expect(g.statusLines().join(), contains(why));
      w.looked = (nodes: const <String>{'cloud-1'}, refused: null);
      await g.debugPoll();
      expect(g.statusLines().join(), isNot(contains(why)));
    });

    test('a whole merge gate daemon, or one that retires, runs none', () async {
      w.release = _sha(900);
      final SchedAutoGate full = w.gate()..configure(w.config());
      await full.debugPoll();
      final SchedAutoGate old = w.gate()
        ..configure(assist())
        ..retire();
      await old.debugPoll();
      expect(w.releaseAsked, 0);
      expect(w.started, isEmpty);
    });

    test('off: nothing is listed', () async {
      final SchedAutoGate g = w.gate();
      g.tick();
      await pumpEventQueue();
      expect(w.lists, 0);
      expect(g.keepsAlive, isFalse);
      expect(g.statusLines().single, startsWith('auto-gate: off -- '));
    });

    test('claims a head once: polls after it start nothing more', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      expect(g.keepsAlive, isTrue);
      g.tick();
      await pumpEventQueue();
      expect(_numbers(w.started), <int>[1]);
      expect(w.started.single.priority, SchedPriority.gate);
      // Not due yet: no second listing.
      g.tick();
      await pumpEventQueue();
      expect(w.lists, 1);
      w.advance(const Duration(minutes: 3));
      g.tick();
      await pumpEventQueue();
      expect(w.lists, 2);
      expect(w.started, hasLength(1), reason: 'its run is going');
    });

    test('a head that came out red is not run again, by this daemon or the '
        'next', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      await w.end(5001, 1);
      expect(g.running, isEmpty);
      await g.debugPoll();
      await g.debugPoll();
      expect(w.started, hasLength(1));
      final SchedAutoGate next = w.gate()..configure(w.config());
      await next.debugPoll();
      expect(w.started, hasLength(1));
    });

    test('a head with a whole gate record of this gate code (a run by '
        'hand) is not claimed', () async {
      final String code = w.gateCode();
      w.record(_sha(1), kLocalGateItems, gateCode: code);
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a'), _pr(2, head: 'integ/b')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      expect(_numbers(w.started), <int>[2]);
    });

    test('a record that concludes nothing about gate does not stop a claim: '
        'an --only run\'s, or one of other gate code', () async {
      final String code = w.gateCode();
      // `--only=analyze` by hand: posts no gate.
      w.record(_sha(1), <String>['analyze'], gateCode: code);
      // A whole run judged by other gate code: local_gate re-uses none of it.
      w.record(_sha(2), kLocalGateItems, gateCode: 'other-gate-code');
      // Garbage.
      File(
        '${gateRecordsDir(w.common).path}/${_sha(3)}.json',
      ).writeAsStringSync('{}');
      w.open = <AutoGatePr>[
        _pr(1, head: 'integ/a'),
        _pr(2, head: 'integ/b'),
        _pr(3, head: 'integ/c'),
      ];
      final SchedAutoGate g = w.gate()..configure(w.config(maxRunning: 3));
      await g.debugPoll();
      expect(_numbers(w.started), <int>[3, 2, 1]);
    });

    test('no readable local_gate.dart in the checkout: no record concludes '
        'anything', () async {
      w.record(_sha(1), kLocalGateItems, gateCode: 'whatever');
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      expect(_numbers(w.started), <int>[1]);
    });

    test('a head whose gate is going elsewhere (its lock is held) is not '
        'claimed', () async {
      final Directory locks = gateLocksDir(w.common)
        ..createSync(recursive: true);
      expect(gateRunLockHeld(locks, _sha(1)), isFalse, reason: 'no file');
      File('${locks.path}/${_sha(1)}.lock').createSync();
      expect(gateRunLockHeld(locks, _sha(1)), isFalse, reason: 'nobody holds');
      final File script = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(_holdScript);
      final Process holder = await Process.start(
        schedDartExecutable(),
        <String>[script.path, '${locks.path}/${_sha(1)}.lock'],
      );
      addTearDown(() async {
        holder.kill();
        await holder.exitCode;
      });
      await holder.stdout
          .transform(utf8.decoder)
          .firstWhere((String l) => l.contains('locked'))
          .timeout(const Duration(seconds: 90));
      expect(gateRunLockHeld(locks, _sha(1)), isTrue);
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      expect(w.started, isEmpty);
      // Looking did not take it over: the holder still has it.
      expect(gateRunLockHeld(locks, _sha(1)), isTrue);
    });

    test(
      'a new push ends the old head\'s run and starts the new head\'s',
      () async {
        w.open = <AutoGatePr>[_pr(1, head: 'integ/a', sha: _sha(100))];
        final SchedAutoGate g = w.gate()..configure(w.config());
        await g.debugPoll();
        expect(w.killed, isEmpty);
        w.open = <AutoGatePr>[_pr(1, head: 'integ/a', sha: _sha(101))];
        await g.debugPoll();
        await pumpEventQueue();
        expect(w.killed, <int>[5001]);
        expect(
          <String>[for (final AutoGateClaim c in w.started) c.pr.sha],
          <String>[_sha(100), _sha(101)],
        );
        expect(
          <String>[for (final AutoGateClaim c in g.running) c.pr.sha],
          <String>[_sha(101)],
        );
        // The ended run is no conclusion about the old head.
        expect(AutoGateLedger.of(w.common).read(_sha(100))!.settled(), isNull);
      },
    );

    test('a closed PR\'s run is ended', () async {
      w.open = <AutoGatePr>[_pr(1)];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      w.open = <AutoGatePr>[];
      await g.debugPoll();
      await pumpEventQueue();
      expect(w.killed, <int>[5001]);
      expect(g.running, isEmpty);
    });

    test('an ordinary PR waits for an idle slot, then starts at normal '
        'priority', () async {
      w
        ..open = <AutoGatePr>[_pr(4), _pr(3)]
        ..idle = false;
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      expect(w.started, isEmpty);
      expect(
        g.statusLines().last,
        '  auto-gate waiting for an idle slot: #4 #3',
      );
      w.idle = true;
      await g.debugPoll();
      expect(_numbers(w.started), <int>[4]);
      expect(w.started.single.priority, SchedPriority.normal);
    });

    test('GitHub out of reach: backs off, says so once, recovers', () async {
      w
        ..open = <AutoGatePr>[_pr(1, head: 'integ/a')]
        ..listError = StateError('gh pr list exited 1: connection reset');
      final SchedAutoGate g = w.gate()..configure(w.config(pollSeconds: 60));
      w.logs.clear();
      for (int i = 0; i < 15; i++) {
        g.tick();
        await pumpEventQueue();
        w.advance(kAutoGateBackoffMax);
      }
      expect(w.lists, 15);
      expect(
        w.logs.where((String l) => l.contains('cannot list pull requests')),
        hasLength(1),
        reason: 'one line per outage, not one per poll',
      );
      expect(w.started, isEmpty);
      expect(g.statusLines().first, contains('GitHub out of reach'));
      expect(g.statusLines().first, contains('15 poll(s) failed'));
      expect(g.statusLines().first, contains('connection reset'));
      // Back: one line, and the claim happens.
      w.listError = null;
      g.tick();
      await pumpEventQueue();
      expect(
        w.logs.where((String l) => l.contains('reachable again')),
        hasLength(1),
      );
      expect(_numbers(w.started), <int>[1]);
      expect(g.statusLines().first, contains('last poll 0 s ago: 1 open'));
    });

    test(
      'the backoff doubles from the poll interval up to the ceiling',
      () async {
        w.listError = StateError('offline');
        final SchedAutoGate g = w.gate()..configure(w.config(pollSeconds: 60));
        final List<int> waits = <int>[];
        for (int i = 0; i < 7; i++) {
          g.tick();
          await pumpEventQueue();
          final int lists = w.lists;
          int waited = 0;
          while (w.lists == lists) {
            w.advance(const Duration(seconds: 30));
            waited += 30;
            g.tick();
            await pumpEventQueue();
          }
          waits.add(waited);
        }
        expect(waits, <int>[60, 120, 240, 480, 960, 1800, 1800]);
      },
    );

    test(
      'switched off: the runs going are ended and nothing is listed',
      () async {
        w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
        final SchedAutoGate g = w.gate()..configure(w.config());
        await g.debugPoll();
        g.configure(const AutoGateConfig.off('"autoGate.enabled" is false'));
        await pumpEventQueue();
        expect(w.killed, <int>[5001]);
        expect(g.keepsAlive, isFalse);
        final int lists = w.lists;
        w.advance(const Duration(hours: 1));
        g.tick();
        await pumpEventQueue();
        expect(w.lists, lists);
        expect(g.statusLines(), <String>[
          'auto-gate: off -- "autoGate.enabled" is false',
        ]);
      },
    );

    test('the same config again changes nothing (no run is ended)', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      g.configure(w.config());
      await pumpEventQueue();
      expect(w.killed, isEmpty);
      expect(g.running, hasLength(1));
    });

    test('the daemon stopping ends its runs; the next daemon claims the head '
        'again', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      g.close('shutting down');
      await pumpEventQueue();
      expect(w.killed, <int>[5001]);
      expect(g.keepsAlive, isFalse);
      final SchedAutoGate next = w.gate()..configure(w.config());
      await next.debugPoll();
      expect(w.started, hasLength(2));
    });

    test('a retiring daemon starts nothing more and lets its runs finish; '
        'it stays until they are done', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      await g.debugPoll();
      g.retire();
      expect(g.keepsAlive, isTrue, reason: 'a run of its own is going');
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a'), _pr(2, head: 'integ/b')];
      await g.debugPoll();
      expect(_numbers(w.started), <int>[1], reason: 'nothing new');
      expect(w.killed, isEmpty, reason: 'the run is left to finish');
      expect(g.statusLines().first, startsWith('auto-gate: retiring'));
      await w.end(5001, 0);
      expect(g.keepsAlive, isFalse);
      // Its end is a conclusion like any other: not one of the starts that
      // came to nothing.
      expect(AutoGateLedger.of(w.common).read(_sha(1))!.settled(), isNotNull);
    });

    test(
      'a retiring daemon still ends a run whose PR got a new push',
      () async {
        w.open = <AutoGatePr>[_pr(1, head: 'integ/a', sha: _sha(100))];
        final SchedAutoGate g = w.gate()..configure(w.config());
        await g.debugPoll();
        g.retire();
        w.open = <AutoGatePr>[_pr(1, head: 'integ/a', sha: _sha(101))];
        w.advance(const Duration(minutes: 3));
        g.tick();
        await pumpEventQueue();
        expect(w.killed, <int>[5001]);
        expect(
          w.started,
          hasLength(1),
          reason:
              'the new head is the next '
              'daemon\'s',
        );
        expect(g.keepsAlive, isFalse);
        // Nothing left to watch: no more polls.
        final int lists = w.lists;
        w.advance(const Duration(minutes: 3));
        g.tick();
        await pumpEventQueue();
        expect(w.lists, lists);
      },
    );

    test('the status lines name what runs', () async {
      w.open = <AutoGatePr>[_pr(1, head: 'integ/a')];
      final SchedAutoGate g = w.gate()..configure(w.config());
      expect(
        g.statusLines().single,
        'auto-gate: on -- hajisensai/Fushi into develop, every 120 s; not '
        'polled yet',
      );
      await g.debugPoll();
      w.advance(const Duration(minutes: 5));
      final List<String> lines = g.statusLines();
      expect(
        lines.first,
        'auto-gate: on -- hajisensai/Fushi into develop, every 120 s; last '
        'poll 5 min ago: 1 open, 1 running, 0 waiting',
      );
      expect(
        lines[1],
        startsWith(
          '  auto-gate running: PR #1 integ/a 0000000000 (gate priority, '
          '5 min, log ',
        ),
      );
    });
  });

  group('the gate process', () {
    test('runs local_gate.dart for the PR by number, in the checkout', () {
      final AutoGateConfig c = AutoGateConfig(checkout: '/src/Fushi');
      expect(
        autoGateCommand(c, AutoGateClaim(_pr(5202), SchedPriority.gate)),
        <String>[
          'tool/local_gate.dart',
          '--pr=5202',
          '--repo=hajisensai/Fushi',
        ],
      );
    });

    test('the full run of develop is named by nothing but the option', () {
      expect(
        autoGateCommand(
          AutoGateConfig(checkout: '/src/Fushi', assistOnly: true),
          AutoGateClaim.release(_sha(1)),
        ),
        <String>[
          'tool/local_gate.dart',
          '--assist-release',
          '--repo=hajisensai/Fushi',
        ],
      );
    });

    test('its environment: what the daemon was started with, without a '
        'scheduler scope; an ordinary PR lowers the gate to normal '
        'priority', () {
      final Map<String, String> daemon = <String, String>{
        'PATH': '/bin',
        kSchedScopeEnv: 'shared',
        kLocalGatePriorityEnv: 'normal',
      };
      final Map<String, String> integ = autoGateEnvironment(
        daemon,
        SchedPriority.gate,
      );
      expect(integ, <String, String>{'PATH': '/bin'});
      expect(localGatePriority(integ), SchedPriority.gate);
      final Map<String, String> plain = autoGateEnvironment(
        daemon,
        SchedPriority.normal,
      );
      expect(plain[kLocalGatePriorityEnv], 'normal');
      expect(plain.containsKey(kSchedScopeEnv), isFalse);
      expect(localGatePriority(plain), SchedPriority.normal);
    });

    test('nothing but "normal" lowers a gate run', () {
      expect(localGatePriority(<String, String>{}), SchedPriority.gate);
      for (final String v in <String>['gate', 'high', '', 'NORMAL']) {
        expect(
          localGatePriority(<String, String>{kLocalGatePriorityEnv: v}),
          SchedPriority.gate,
          reason: '"$v"',
        );
      }
    });
  });

  group('in the daemon', () {
    final List<SchedDaemon> daemons = <SchedDaemon>[];
    tearDown(() async {
      for (final SchedDaemon d in daemons) {
        await d.stop();
      }
      daemons.clear();
    });

    Future<SchedDaemon> start({
      required bool shared,
      required _World w,
      Duration idleExit = const Duration(minutes: 30),
      String? config,
      Map<String, String>? environment,
    }) async {
      final SchedDaemon d = SchedDaemon(
        stateDir: Directory('${tmp.path}/sched'),
        heavyDir: tmp,
        environment:
            environment ??
            <String, String>{
              'FUSHI_HEAVY_DIR': tmp.path,
              'FUSHI_DIST_CONFIG': ?config,
            },
        remotes: (String _) => const <SchedRemoteEntry>[],
        localExecutables: () async => const <String>{},
        localSlots: 1,
        budgetUnlimited: true,
        drivesRemotes: shared,
        idleExit: idleExit,
        scanEvery: const Duration(milliseconds: 20),
        stepProcessesWhy: () => null,
        autoGate:
            ({
              required Directory logDir,
              required bool Function() idleCapacity,
              required void Function(String line) log,
              required Map<String, String> environment,
            }) {
              w.idleFn = idleCapacity;
              w.environment = environment;
              return w.gate();
            },
      );
      await d.start();
      daemons.add(d);
      return d;
    }

    String configWith(Map<String, Object?>? autoGate) {
      final Directory repo = Directory('${tmp.path}/repo')..createSync();
      Directory('${repo.path}/.git').createSync();
      File(
        '${repo.path}/fushi/tool/local_gate.dart',
      ).createSync(recursive: true);
      final File f = File('${tmp.path}/workers.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'workers': <Object?>[],
            'autoGate': ?(autoGate == null
                ? null
                : <String, Object?>{'checkout': repo.path, ...autoGate}),
          }),
        );
      return f.path;
    }

    test(
      'a private daemon claims nothing and shows no auto-gate line',
      () async {
        final _World w = _World(tmp)..open = <AutoGatePr>[_pr(1)];
        final SchedDaemon d = await start(
          shared: false,
          w: w,
          config: configWith(<String, Object?>{}),
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(d.autoGate, isNull);
        expect(w.lists, 0);
        expect(
          d.statusLines().where((String l) => l.contains('auto-gate')),
          isEmpty,
        );
      },
    );

    test(
      'the shared daemon polls from its tick and shows it in --status',
      () async {
        // An ordinary PR: started because the daemon itself says a slot is
        // idle (nothing queued, nothing running).
        final _World w = _World(tmp)..open = <AutoGatePr>[_pr(1)];
        final SchedDaemon d = await start(
          shared: true,
          w: w,
          config: configWith(<String, Object?>{}),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(w.lists, 1);
        expect(_numbers(w.started), <int>[1]);
        expect(w.started.single.priority, SchedPriority.normal);
        expect(
          d.statusLines().where((String l) => l.startsWith('auto-gate: on')),
          hasLength(1),
        );
        expect(
          d.statusLines().where((String l) => l.contains('auto-gate running')),
          hasLength(1),
        );
        await d.stop();
        expect(w.killed, <int>[
          5001,
        ], reason: 'a stopping daemon ends its runs');
      },
    );

    test('a gate run starts from the environment the daemon was started '
        'with: a gated PR\'s unreleased scheduler gets a private daemon, '
        'never this shared one', () async {
      final _World w = _World(tmp);
      // As a launcher starts the machine's daemon (sched.dart serve): no
      // FUSHI_HEAVY_DIR of its own; a released `ensure` forced the scope.
      final Map<String, String> started = <String, String>{
        'PATH': '/bin',
        kSchedScopeEnv: 'shared',
        'FUSHI_DIST_CONFIG': configWith(<String, Object?>{}),
      };
      final SchedDaemon d = await start(
        shared: true,
        w: w,
        environment: started,
      );
      // The daemon names its state for itself ...
      expect(d.env['FUSHI_HEAVY_DIR'], tmp.path);
      // ... and none of that reaches what it starts for a PR.
      expect(w.environment, started);
      final Map<String, String> run = autoGateEnvironment(
        w.environment!,
        SchedPriority.gate,
      );
      expect(run.containsKey('FUSHI_HEAVY_DIR'), isFalse);
      // The gated checkout's scheduler is not the released one: its
      // dist_test runs get a private daemon.
      SchedScope scopeOf(Map<String, String> env) => schedScope(
        environment: env,
        toolDir: '${tmp.path}/pr/fushi/tool',
        released: (String _) => <SchedReleasedSource>[
          (
            record: (generation: kSchedGeneration, behaviourHash: 'released'),
            toolDir: '',
          ),
        ],
        behaviourHash: (String _) => 'the-pr-s-own',
      );
      expect(scopeOf(run).shared, isFalse, reason: scopeOf(run).why);
      // Even if a caller passed d.env (with FUSHI_HEAVY_DIR) or the test
      // opt-in, autoGateEnvironment strips kSchedScopeEnv and FUSHI_HEAVY_DIR
      // alone no longer lets an unreleased PR take over the shared daemon.
      expect(
        scopeOf(autoGateEnvironment(d.env, SchedPriority.gate)).shared,
        isFalse,
      );
      expect(
        scopeOf(
          autoGateEnvironment(<String, String>{
            ...d.env,
            kSchedScopeEnv: kSchedScopeTest,
          }, SchedPriority.gate),
        ).shared,
        isFalse,
      );
    });

    test('without "autoGate" the shared daemon shows it off and still exits '
        'when idle', () async {
      final _World w = _World(tmp);
      final SchedDaemon d = await start(
        shared: true,
        w: w,
        config: configWith(null),
        idleExit: const Duration(milliseconds: 100),
      );
      expect(
        d.statusLines().where((String l) => l.startsWith('auto-gate: off')),
        hasLength(1),
      );
      await d.done.timeout(const Duration(seconds: 20));
      expect(w.lists, 0);
    });

    test('with it on the shared daemon does not exit when idle; switched off '
        'in the config it does', () async {
      final _World w = _World(tmp);
      final String config = configWith(<String, Object?>{});
      final SchedDaemon d = await start(
        shared: true,
        w: w,
        config: config,
        idleExit: const Duration(milliseconds: 100),
      );
      bool done = false;
      unawaited(d.done.then((_) => done = true));
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(done, isFalse);
      // The file changes: read on the next tick (its mtime must differ).
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      File(config).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[],
          'autoGate': <String, Object?>{'enabled': false},
        }),
      );
      await d.done.timeout(const Duration(seconds: 20));
      expect(
        w.logs.where((String l) => l.startsWith('auto-gate: off')),
        isNotEmpty,
      );
    });
  });
}

const String _holdScript = '''
import 'dart:io';

void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append);
  f.lockSync(FileLock.exclusive, 0, 1);
  stdout.writeln('locked');
  stdin.listen((_) {}, onDone: () {
    f.closeSync();
    exit(0);
  });
}
''';
