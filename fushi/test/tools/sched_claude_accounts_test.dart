// The account that starts a worker is separate from the mailbox it serves.
// All requests in this file go to a simulated HTTP transport.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_claude_accounts.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_cloud_standing.dart';
import '../../tool/sched/sched_model.dart' show SchedCloudProvider;
import '../../tool/sched/sched_remote_cloud.dart';
import '../../tool/sched/sched_remote_claims.dart';
import '../../tool/sched/sched_worker_config.dart' show DistWorkerConfig;

void main() {
  late Directory root;
  late DateTime now;
  late List<String> calls;
  late List<String> log;
  late Map<String, Object?> first;
  late Map<String, Object?> second;
  late Future<int?> Function(Uri url, String token) post;
  String? reply;
  Map<String, Object?> pair(String id) => <String, Object?>{
    'fireUrl': 'https://api.anthropic.com/v1/claude_code/routines/$id/fire',
    'tokenFile': '${root.path}/$id.secret',
  };
  Map<String, Object?> config({bool both = true, int machines = 2}) =>
      <String, Object?>{
        'box': 'https://github.com/example/private-test.git',
        'machines': machines,
        ...first,
        if (both) 'accounts': <Object?>[second],
      };
  void configure(SchedClaudeAccounts p, {bool both = true}) =>
      p.configure(SchedCloudConfig.fromJson(config(both: both)).accounts);
  SchedClaudeAccounts create({bool both = true}) {
    final SchedClaudeAccounts p = SchedClaudeAccounts(
      Directory('${root.path}/state'),
      clock: () => now,
      post: (Uri u, String token) async {
        calls.add(u.pathSegments[3]);
        return (code: await post(u, token), body: reply);
      },
    );
    configure(p, both: both);
    return p;
  }

  Future<bool> fire(SchedClaudeAccounts p, {bool Function()? current}) =>
      p.fire(current: current ?? () => true, log: log.add);
  setUp(() {
    now = DateTime.utc(2026, 12, 26, 12);
    root = Directory.systemTemp.createTempSync('claude_pool_');
    first = pair('primary');
    second = pair('secondary');
    File(first['tokenFile']! as String).writeAsStringSync('secret-A');
    File(second['tokenFile']! as String).writeAsStringSync('secret-B');
    calls = <String>[];
    log = <String>[];
    reply = null;
    post = (Uri url, String token) async => token == 'secret-A' ? 403 : 200;
  });
  tearDown(() {
    root.deleteSync(recursive: true);
  });

  test(
    'legacy pair and one shared mailbox; reject duplicate and unsafe destinations',
    () {
      expect(
        SchedCloudConfig.fromJson(config(both: false)).accounts,
        hasLength(1),
      );
      final SchedCloudConfig c = SchedCloudConfig.fromJson(config());
      expect(c.machines, 2);
      expect(
        SchedCloudConfig.fromJson(<String, Object?>{
          ...config(),
          'accounts': 'invalid',
        }, bad: log.add).accounts,
        hasLength(1),
      );
      expect(c.accounts, hasLength(2));
      for (final Object? invalid in <Object?>[
        first,
        null,
        <String, Object?>{...second, 'tokenFile': first['tokenFile']},
        <String, Object?>{...second, 'fireUrl': 'https://example.invalid/fire'},
        <String, Object?>{
          ...second,
          'fireUrl': 'https://api.anthropic.com:5555/v1/key/fire',
        },
        <String, Object?>{...second, 'tokenFile': 'relative'},
      ]) {
        final Map<String, Object?> bad = <String, Object?>{
          ...config(),
          'accounts': <Object?>[invalid],
        };
        expect(() => SchedCloudConfig.fromJson(bad), throwsA(anything));
        expect(
          SchedCloudConfig.fromJson(bad, bad: log.add).accounts,
          hasLength(1),
        );
      }
      expect(log.join(' '), isNot(contains('primary.secret')));
    },
  );

  test(
    '403 switches once, persists through restart and retries the renewed account only on demand',
    () async {
      SchedClaudeAccounts p = create();
      expect(await fire(p), isTrue);
      expect(calls, <String>['primary', 'secondary']);
      expect(p.blocked, isNull);
      expect(p.summary, contains('#1 HTTP 403'));
      expect(p.summary, contains('#2 accepted'));
      now = now.add(const Duration(minutes: 19, seconds: 59));
      p = create();
      expect(await fire(p), isTrue);
      expect(calls.last, 'secondary');
      now = now.add(const Duration(seconds: 1));
      expect(calls, hasLength(3), reason: 'no automatic paid probe while idle');
      post = (Uri url, String token) async => 200;
      expect(await fire(p), isTrue);
      expect(calls, <String>['primary', 'secondary', 'secondary', 'primary']);
      expect(p.summary, isNot(contains('403')));
      expect(create().summary, isNot(contains('403')));
      final String text = <String>[
        ...log,
        p.summary,
        for (final File f in p.dir.listSync().whereType<File>())
          f.readAsStringSync(),
      ].join(' ');
      for (final String sensitive in <String>[
        'secret-A',
        'secret-B',
        'anthropic.com',
        root.path,
        'primary.secret',
      ]) {
        expect(text, isNot(contains(sensitive)));
      }
    },
  );

  test(
    'all accounts blocked recover independently; changing the order never clears the other cooldown',
    () async {
      post = (Uri u, String t) async => t == 'secret-A' ? 401 : 403;
      final SchedClaudeAccounts p = create();
      expect(await fire(p), isFalse);
      expect(p.blocked, isNotNull);
      expect(await fire(p), isFalse);
      expect(calls, hasLength(2));
      p.configure(
        SchedCloudConfig.fromJson(<String, Object?>{
          ...config(),
          ...second,
          'accounts': <Object?>[first],
        }).accounts,
      );
      expect(p.blocked, isNotNull);
      now = now.add(const Duration(minutes: 20));
      expect(p.blocked, isNull);
      expect(await fire(p), isFalse);
      expect(calls, <String>['primary', 'secondary', 'secondary']);
      now = now.add(const Duration(hours: 5, minutes: 40));
      configure(p);
      post = (Uri u, String t) async => 200;
      expect(await fire(p), isTrue);
      expect(calls.last, 'primary');
    },
  );

  test(
    'why every account is refused stays the same while it lasts, so the outage turns once per refusal',
    () async {
      final SchedCloudStandings standings = SchedCloudStandings(root);
      final SchedClaudeAccounts p = create(both: false);
      bool see() => standings.see(SchedCloudProvider.claude, <SchedCloudSight>[
        (
          node: 'cloud-1',
          healthy: false,
          there: false,
          arriving: false,
          askable: p.blocked == null,
          missed: switch (p.blocked) {
            final blocked? => (
              atMs: blocked.atMs,
              why: blocked.why,
              kind: SchedCloudMiss.unasked,
            ),
            null => null,
          },
        ),
      ], nowMs: now.millisecondsSinceEpoch);
      SchedCloudOutage? outage() =>
          standings.of(SchedCloudProvider.claude).outage;
      int turnsUntilDue() {
        int turns = 0;
        final Set<String> whys = <String>{};
        final Set<String> summaries = <String>{};
        while (p.blocked != null) {
          whys.add(p.blocked!.why);
          summaries.add(p.summary);
          if (see()) turns++;
          now = now.add(const Duration(seconds: 30));
        }
        expect(whys, hasLength(1), reason: '$whys');
        expect(summaries, hasLength(20), reason: 'the status counts down');
        return turns;
      }

      expect(await fire(p), isFalse);
      expect(turnsUntilDue(), 1);
      final SchedCloudOutage began = outage()!;
      expect(began.why, contains('#1 HTTP 403'));
      expect(await fire(p), isFalse);
      expect(turnsUntilDue(), 0, reason: 'refused again, the same way');
      expect(outage(), began);
      post = (Uri u, String t) async => 429;
      expect(await fire(p), isFalse);
      expect(turnsUntilDue(), 1, reason: 'refused for another reason');
      expect(outage()!.sinceMs, began.sinceMs);
      expect(outage()!.why, contains('#1 HTTP 429'));
    },
  );

  test(
    'a missing primary token never disables a second account; a new file ends only its own cooldown',
    () async {
      final File file = File(first['tokenFile']! as String)..deleteSync();
      final SchedClaudeAccounts p = create();
      expect(await fire(p), isTrue);
      expect(calls, <String>['secondary']);
      expect(p.summary, contains('token unavailable'));
      file.writeAsStringSync('fresh');
      expect(await fire(p), isTrue);
      expect(calls, <String>['secondary', 'primary']);
    },
  );

  test(
    'one recovery probe for simultaneous requests; each live offer gets one successful trigger',
    () async {
      final Completer<int> response = Completer<int>();
      post = (Uri url, String token) async =>
          token == 'secret-A' ? response.future : 200;
      final SchedClaudeAccounts p = create();
      bool alive = true;
      final List<Future<bool>> jobs = <Future<bool>>[
        for (int i = 0; i < 16; i++) fire(p, current: () => i != 15 || alive),
      ];
      expect(calls, <String>['primary']);
      alive = false;
      response.complete(403);
      final List<bool> results = await Future.wait(jobs);
      expect(results.where((bool accepted) => accepted), hasLength(15));
      expect(calls.where((String a) => a == 'primary'), hasLength(1));
      expect(calls.where((String a) => a == 'secondary'), hasLength(15));
    },
  );

  test('an ambiguous response never issues a duplicate request', () async {
    for (final int? answer in <int?>[null, 408, 503]) {
      calls.clear();
      post = (Uri url, String token) async => answer;
      final SchedClaudeAccounts p = create();
      expect(await fire(p), isTrue);
      expect(calls, <String>['primary']);
      post = (Uri url, String token) async => 200;
      expect(await fire(p), isTrue);
      expect(calls, <String>[
        'primary',
        'secondary',
      ], reason: 'only a separate offer may use the other account');
      now = now.add(const Duration(minutes: 20));
    }
    calls.clear();
    post = (Uri url, String token) async =>
        throw const SocketException('synthetic');
    expect(await fire(create()), isTrue);
    expect(calls, <String>['primary']);
  });

  test(
    'reconfigure an existing worker and grow the pool without splitting its cooldown or retiring the slot',
    () async {
      final File workers = File('${root.path}/workers.json')
        ..writeAsStringSync('{"workers":[]}');
      final File cloud = File(schedCloudConfigPath(workers.path));
      final SchedClaudeAccounts accounts = create(both: false);
      final SchedRemoteClaims claims = SchedRemoteClaims(
        Directory('${root.path}/claims'),
        owner: 'test',
      );
      List<CloudSchedRemote> read(int n) {
        cloud.writeAsStringSync(jsonEncode(config(both: n > 1, machines: n)));
        return <CloudSchedRemote>[
          for (final e in createCloudRemotes(
            workers.path,
            stateDir: root,
            slotScript: '',
            workerFiles: () => (files: null, why: 'test'),
            claims: claims,
            log: log.add,
            claudeAccounts: accounts,
          ))
            e.make() as CloudSchedRemote,
        ];
      }

      final CloudSchedRemote old = read(1).single;
      expect(await fire(old.accounts!), isFalse);
      expect(old.askable, isFalse);
      final List<CloudSchedRemote> added = read(2);
      expect(added, hasLength(2));
      expect(added.last.accounts, same(old.accounts));
      expect(old.askable, isTrue);
      expect(await fire(old.accounts!), isTrue);
      expect(calls, <String>['primary', 'secondary']);
      for (final CloudSchedRemote n in <CloudSchedRemote>[old, ...added]) {
        await n.close();
      }
    },
  );

  test(
    'one published offer survives a refusal; all refusals release the offer and never reserve a slot',
    () async {
      final SchedClaudeAccounts pool = create(both: false);
      final _TestLink link = _TestLink(root);
      final CloudSchedRemote node = CloudSchedRemote(
        link: link,
        accounts: pool,
        make: (DistWorkerConfig c) => throw StateError('no worker'),
        forget: (DistWorkerConfig c) {},
        record: File('${root.path}/asked.json'),
        arrivals: SchedCloudArrivals(File('${root.path}/arrivals.json')),
        changed: () => DateTime(2020),
        clock: () => now,
      );
      addTearDown(node.close);
      Future<void> want() {
        final Completer<void> done = Completer<void>();
        node.wanted(
          const Duration(minutes: 20),
          log: (String msg) {
            log.add(msg);
            if (msg.startsWith('asked for') ||
                msg.startsWith('no cloud machine')) {
              done.complete();
            }
          },
        );
        return done.future;
      }

      await want();
      expect(
        (node.coming, node.askable, link.offers, link.withdrawals),
        (false, false, 1, 1),
      );
      expect(node.missed!.why, contains('403'));
      configure(pool);
      expect(node.askable, isTrue);
      await want();
      expect(
        (node.coming, node.askable, link.offers, link.withdrawals),
        (true, false, 2, 1),
      );
      expect(calls, <String>['primary', 'secondary']);
      expect(node.missed, isNull);
    },
  );

  test(
    'an older success cannot override a newer subscription refusal',
    () async {
      final SchedClaudeAccounts p = create();
      post = (Uri uri, String token) async => 200;
      expect(await fire(p), isTrue);
      final Completer<int> earlier = Completer<int>();
      post = (Uri uri, String token) async => earlier.future;
      final Future<bool> delayed = fire(p);
      post = (Uri uri, String token) async => token == 'secret-A' ? 403 : 200;
      expect(await fire(p), isTrue);
      earlier.complete(200);
      expect(await delayed, isTrue);
      expect(p.summary, contains('#1 HTTP 403'));
      expect(await fire(p), isTrue);
      expect(calls.last, 'secondary');
      expect(create().summary, contains('#1 HTTP 403'));
    },
  );

  test(
    'cancelling a slot while its offer is being published never sends the POST',
    () async {
      final _TestLink link = _TestLink(root);
      final Completer<void> posted = Completer<void>();
      link.release = Completer<void>();
      link.entered = posted;
      final CloudSchedRemote node = CloudSchedRemote(
        link: link,
        accounts: create(),
        make: (DistWorkerConfig c) => throw StateError('no worker'),
        forget: (DistWorkerConfig c) {},
        record: File('${root.path}/slot.json'),
        arrivals: SchedCloudArrivals(File('${root.path}/arrivals.json')),
        changed: () => DateTime(2020),
        clock: () => now,
      );
      node.wanted(const Duration(minutes: 10), log: log.add);
      await posted.future;
      await node.close();
      link.release!.complete();
      await link.completed.future;
      expect(calls, isEmpty);
    },
  );

  test('one that is asked for says which session was to be it', () async {
    // 2026-12-31 twelve triggers in a row were accepted and not one machine
    // came; why, only the page of its session says, and nobody knew which.
    const String session =
        'https://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ';
    post = (Uri url, String token) async => 200;
    CloudSchedRemote make(int k) {
      final CloudSchedRemote node = CloudSchedRemote(
        link: _TestLink(root),
        accounts: create(both: false),
        make: (DistWorkerConfig c) => throw StateError('no worker'),
        forget: (DistWorkerConfig c) {},
        record: File('${root.path}/asked-$k.json'),
        arrivals: SchedCloudArrivals(File('${root.path}/arrivals.json')),
        changed: () => DateTime(2020),
        clock: () => now,
      );
      addTearDown(node.close);
      return node;
    }

    Future<String> ask(int k) async {
      final CloudSchedRemote node = make(k);
      node.wanted(const Duration(minutes: 30), log: log.add);
      await pumpEventQueue();
      // On record: the scheduler that takes over from this one says it too.
      return (await make(k).probe()).why ?? '';
    }

    reply = jsonEncode(<String, Object?>{
      'type': 'routine_fire',
      'claude_code_session_url': session,
    });
    expect(await ask(1), endsWith('not here yet'));
    final DateTime asked = now;
    now = now.add(kSchedCloudArrival);
    final String late = (await make(1).probe()).why ?? '';
    expect(late, contains('did not come in 10 min'));
    expect(late, endsWith(session));
    now = asked;
    expect(log.join('\n'), contains('trigger accepted ($session)'));
    // Whatever else is answered there is not passed on.
    for (final String? other in <String?>[
      null,
      '',
      'no json',
      '[]',
      '{"claude_code_session_url":"https://example.invalid/session_1"}',
      '{"claude_code_session_url":"$session\\nmore"}',
    ]) {
      expect(schedClaudeSession(other), isNull, reason: '$other');
    }
    // However the link and the id are written.
    for (final (Map<String, Object?> said, String link)
        in <(Map<String, Object?>, String)>[
          (
            <String, Object?>{'claude_code_session_url': '$session?m=0'},
            '$session?m=0',
          ),
          (
            <String, Object?>{
              'claude_code_session_url': 'https://claude.com/code/cse-1_a',
            },
            'https://claude.com/code/cse-1_a',
          ),
          (
            <String, Object?>{
              'claude_code_session_id': 'cse_0123-4567',
              'claude_code_session_url': 'https://claude.ai.invalid/cse_1',
            },
            'https://claude.ai/code/cse_0123-4567',
          ),
        ]) {
      expect(schedClaudeSession(jsonEncode(said)), link);
    }
    // What it was like is said, not what it said.
    expect(
      schedClaudeShape(
        '{"claude_code_session_id":"cse_secret","url":"https://a.invalid/x/secret?t=1","n":1}',
      ),
      '{claude_code_session_id: cse..., 10 long; '
      'url: link to a.invalid, 2 parts, 30 long, with a query; n: int}',
    );
    reply = 'no json';
    log.clear();
    final String silent = await ask(2);
    expect(silent, contains('asked for at'));
    now = now.add(kSchedCloudArrival);
    expect((await make(2).probe()).why, endsWith('its session is not known'));
  });

  test('previous generation owner records for 403 become retryable', () async {
    final File record = File('${root.path}/old.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'askedMs': now.millisecondsSinceEpoch,
          'tries': 1,
          'owner': true,
          'why': 'the trigger answered 403',
        }),
      );
    final CloudSchedRemote node = CloudSchedRemote(
      link: _TestLink(root),
      accounts: create(),
      make: (DistWorkerConfig c) => throw StateError('no worker'),
      forget: (DistWorkerConfig c) {},
      record: record,
      arrivals: SchedCloudArrivals(File('${root.path}/arrivals.json')),
      changed: () => DateTime(2020),
      clock: () => now,
    );
    addTearDown(node.close);
    expect(node.missed!.kind, SchedCloudMiss.passes);
    now = now.add(const Duration(minutes: 20));
    expect(
      schedCloudProbeDue(
        <SchedCloudMissed>[node.missed!],
        answeredMs: 0,
        nowMs: now.millisecondsSinceEpoch,
      ),
      isTrue,
    );
  });
}

class _TestLink extends CloudLink {
  _TestLink(Directory tmp)
    : super(
        machine: 1,
        box: CloudBox(
          repo: '${tmp.path}/box.git',
          remote: 'not-used',
          scratch: tmp,
        ),
      );
  int offers = 0;
  int withdrawals = 0;
  Completer<void>? entered, release;
  final Completer<void> completed = Completer<void>();
  @override
  Future<void> look() async {}
  @override
  Future<bool> offer({
    void Function(Map<int, CloudWanted> others)? asked,
  }) async {
    offers++;
    entered?.complete();
    if (release != null) {
      await release!.future;
      completed.complete();
    }
    return true;
  }

  @override
  Future<void> withdraw() async {
    withdrawals++;
  }
}
