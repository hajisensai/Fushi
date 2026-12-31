import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_health.dart';

// What the scheduler finds wrong with itself: each rule once when it is so, over
// when it is over, and nothing of a machine that is only busy.
void main() {
  late _Scene s;
  setUp(() => s = _Scene());

  group('每条规则：该报的报一次，好了就结束', () {
    test('推快照反复卡死', () {
      for (int i = 0; i < 4; i++) {
        s.health.pushed('cloud', stalled: true);
        s.run(minutes: 2);
      }
      expect(s.open, isEmpty, reason: '四次还不算');
      for (int i = 0; i < 60; i++) {
        s.health.pushed('cloud', stalled: true);
        s.run(minutes: 1);
      }
      expect(s.open, <String>['push-stuck cloud']);
      expect(s.health.episodes.single.count, greaterThan(50));
      // 推得进去了，但一小时内的卡死还多：还没好。
      s.health.pushed('cloud', stalled: false);
      s.run(minutes: 10);
      expect(s.open, hasLength(1));
      s.run(minutes: 60);
      expect(s.open, isEmpty);
      expect(s.health.episodes, hasLength(1));
    });

    test('没有再推成功过，就不算好', () {
      for (int i = 0; i < 6; i++) {
        s.health.pushed('cloud', stalled: true);
      }
      s.run(minutes: 180);
      expect(s.open, <String>['push-stuck cloud']);
      s.run(minutes: 24 * 60);
      expect(s.open, isEmpty, reason: '一天没有新证据');
    });

    test('有活在等，云机一直没到位；到位了就好', () {
      s.clouds = <SchedHealthCloud>[
        _cloud(why: 'cloud-3: the CLI did not answer'),
      ];
      s.run(minutes: 29);
      expect(s.open, isEmpty);
      s.run(minutes: 5);
      expect(s.open, <String>['cloud-out cloud']);
      expect(
        s.health.episodes.single.facts['why'],
        'cloud-3: the CLI did not answer',
      );
      // 活做完了不等于机器好了。
      s.clouds = <SchedHealthCloud>[_cloud(why: 'x', wanted: false)];
      s.run(minutes: 60);
      expect(s.open, hasLength(1));
      s.clouds = <SchedHealthCloud>[_cloud(up: 1)];
      s.run(minutes: 1);
      expect(s.open, isEmpty);
    });

    test('叫了好几台都没来：别的还在也报，带着会话号', () {
      s.clouds = <SchedHealthCloud>[
        _cloud(
          up: 4,
          noShows: <String?>['https://claude.ai/code/session_1a', null],
        ),
      ];
      s.run(minutes: 5);
      expect(s.open, isEmpty);
      s.clouds = <SchedHealthCloud>[
        _cloud(
          up: 4,
          noShows: <String?>[
            'https://claude.ai/code/session_1a',
            null,
            for (int i = 0; i < 9; i++) 'https://claude.ai/code/session_2$i',
          ],
        ),
      ];
      s.run(minutes: 5);
      expect(s.open, <String>['cloud-no-show cloud']);
      expect(s.health.episodes.single.count, 11);
      expect(s.health.episodes.single.facts, <String, Object?>{
        'up': 4,
        'sessions': 'session_1a session_20 session_21',
      });
      s.clouds = <SchedHealthCloud>[_cloud(up: 4)];
      s.run(minutes: 61);
      expect(s.open, isEmpty);
    });

    test('排队过久：远超预计，或两小时没有动静', () {
      s.waiting = <SchedHealthJob>[_job(etaMinutes: 5)];
      s.run(minutes: 34);
      expect(s.open, isEmpty);
      s.run(minutes: 5);
      expect(s.open, <String>['queue-stuck test']);
      s.waiting = <SchedHealthJob>[];
      s.run(minutes: 11);
      expect(s.open, isEmpty);

      s.waiting = <SchedHealthJob>[_job(id: 'b')];
      s.run(minutes: 119);
      expect(s.open, isEmpty);
      s.run(minutes: 3);
      expect(s.open, <String>['queue-stuck test']);
    });

    test('预计要等两小时以上，持续半小时', () {
      for (int i = 0; i < 7; i++) {
        s.health.predicted(const Duration(minutes: 129));
        s.run(minutes: 5);
      }
      expect(s.open, <String>['queue-long queue']);
      expect(s.health.episodes.single.facts['minutes'], 129);
      s.run(minutes: 45);
      expect(s.open, isEmpty);
    });

    test('一份跑得太久', () {
      s.running = <SchedHealthTask>[_task(estMinutes: 10)];
      s.run(minutes: 39);
      expect(s.open, isEmpty);
      s.run(minutes: 3);
      expect(s.open, <String>['task-slow cloud']);
      s.running = <SchedHealthTask>[];
      s.run(minutes: 31);
      expect(s.open, isEmpty);
    });

    test('做完的几份都远超预计（48 秒的测试来回 7 分多钟）', () {
      void ended(int ms) => s.health.ended('cloud', estMs: 48000, tookMs: ms);
      ended(440000);
      ended(440000);
      s.run(minutes: 1);
      expect(s.open, isEmpty, reason: '一两份可能是首次编译');
      ended(440000);
      s.run(minutes: 1);
      expect(s.open, <String>['task-slow cloud']);
      for (int i = 0; i < 8; i++) {
        ended(60000);
      }
      s.run(minutes: 31);
      expect(s.open, isEmpty);
    });

    test('槽被占着没有活：本机五分钟，别处半小时', () {
      s.running = <SchedHealthTask>[
        _task(id: 'l', node: 'local', idle: true),
        _task(id: 'r', idle: true),
      ];
      s.run(minutes: 6);
      expect(s.open, <String>['slot-idle local']);
      s.run(minutes: 26);
      expect(s.open, <String>['slot-idle local', 'slot-idle cloud']);
      s.running = <SchedHealthTask>[_task(id: 'l', node: 'local')];
      s.run(minutes: 11);
      expect(s.open, isEmpty);
    });

    test('没跑过却记成失败；自己出错', () {
      for (int i = 0; i < 3; i++) {
        s.health
          ..phantom('cloud')
          ..error();
      }
      s.run(minutes: 1);
      expect(s.open, <String>['phantom-failure cloud', 'daemon-error daemon']);
      s.run(minutes: 181);
      expect(s.open, isEmpty);
    });
  });

  group('正常的忙碌不报', () {
    test('一大批活排着，一份接一份在动', () {
      for (int i = 0; i < 40; i++) {
        s
          ..waiting = <SchedHealthJob>[
            _job(id: 'big', step: i, etaMinutes: 240 - 6 * i, gate: true),
            _job(id: 'n$i', etaMinutes: 10),
          ]
          ..running = <SchedHealthTask>[_task(id: 't$i', estMinutes: 5)]
          ..run(minutes: 6);
        s.health
          ..ended('cloud', estMs: 300000, tookMs: 360000)
          ..pushed('cloud', stalled: i % 10 == 0);
      }
      expect(s.health.episodes, isEmpty);
    });

    test('预测有几分钟虚高（2026-12-31 07:19 到 07:22）', () {
      for (int i = 0; i < 6; i++) {
        s.health.predicted(const Duration(minutes: 567));
        s.run(minutes: 1);
      }
      s.run(minutes: 60);
      s.health.predicted(const Duration(minutes: 200));
      s.run(minutes: 60);
      expect(s.health.episodes, isEmpty);
    });

    test('没有活在等、备用没轮到、没说坏：云机不在不算事', () {
      s.clouds = <SchedHealthCloud>[
        _cloud(why: 'x', wanted: false),
        _cloud(name: 'codex'),
      ];
      s.run(minutes: 600);
      expect(s.health.episodes, isEmpty);
    });

    test('机器睡了一夜，没有谁等了八小时', () {
      s
        ..waiting = <SchedHealthJob>[_job(etaMinutes: 5)]
        ..running = <SchedHealthTask>[
          _task(estMinutes: 5),
          _task(id: 'l', node: 'local', idle: true),
        ]
        ..clouds = <SchedHealthCloud>[_cloud(why: 'x')]
        ..run(minutes: 3);
      s.now += const Duration(hours: 8).inMilliseconds;
      s.run(minutes: 1);
      expect(s.health.episodes, isEmpty);
    });
  });

  group('health.json', () {
    late Directory dir;
    Object? boot = 'one';
    setUp(() {
      dir = Directory.systemTemp.createTempSync('sched_health_test');
      boot = 'one';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    SchedHealthFile file([
      Map<String, String> env = const <String, String>{},
    ]) =>
        SchedHealthFile(dir, environment: env, generation: 1, boot: () => boot);
    Map<String, Object?> read() =>
        jsonDecode(File('${dir.path}/health.json').readAsStringSync())
            as Map<String, Object?>;
    const SchedHealthSight none = (
      clouds: <SchedHealthCloud>[],
      waiting: <SchedHealthJob>[],
      running: <SchedHealthTask>[],
    );
    List<String> rules(SchedHealth h) => <String>[
      for (final SchedHealthEpisode e in h.episodes) e.rule,
    ];

    /// One start at minute [at]; it dies unless [stops].
    SchedHealth life(int at, {bool stops = false}) {
      final SchedHealthFile f = file();
      final int now = at * 60000;
      final SchedHealth h = f.open(now)..tick(now, none);
      f.write(h, now, stopped: stops ? 'idle' : null);
      return h;
    }

    test('一小时死两次算崩溃，好好停下的、随机器重启的不算', () {
      life(0);
      expect(rules(life(10)), isEmpty);
      expect(rules(life(20)), <String>['daemon-crash']);
      File('${dir.path}/health.json').deleteSync();
      for (int i = 0; i < 5; i++) {
        life(i * 5, stops: true);
      }
      expect(rules(life(30)), isEmpty);
      File('${dir.path}/health.json').deleteSync();
      for (int i = 0; i < 5; i++) {
        boot = 'boot $i';
        expect(rules(life(i * 5)), isEmpty);
      }
    });

    test('一小时起八次算反复重启', () {
      for (int i = 0; i < 7; i++) {
        expect(rules(life(i * 5, stops: true)), isEmpty);
      }
      expect(rules(life(40, stops: true)), <String>['daemon-restarts']);
    });

    test('下一个接着上一个的记，坏掉的文件当没有', () {
      final SchedHealthFile f = file();
      final SchedHealth h = f.open(0);
      for (int i = 0; i < 6; i++) {
        h.pushed('cloud', stalled: true);
      }
      h.tick(1000, none);
      f.write(h, 1000, stopped: 'retired');
      final Object? source = read()['source'];
      final SchedHealthFile g = file(<String, String>{
        'CLAUDE_CODE_REMOTE': 'true',
      });
      final SchedHealth next = g.open(2000);
      expect(next.episodes.single.endedMs, isNull);
      expect(next.tick(3000, none), isFalse, reason: '还是那一件，没有新开');
      next.pushed('cloud', stalled: false);
      expect(next.tick(4000, none), isTrue);
      expect(next.episodes.single.endedMs, 4000);
      g.write(next, 4000);
      expect(read()['source'], source);
      expect(read()['scope'], 'session');
      expect(read()['stopped'], isNull);

      File('${dir.path}/health.json').writeAsStringSync('{"v":');
      expect(file().open(5000).episodes, isEmpty);
    });

    test('写出去的话里没有地址、路径和像密钥的东西', () {
      expect(
        schedHealthPlain(
          'cloud-3: https://h.example/x?token=abc said 401 for me@example.com '
          'in /home/someone/repo and C:\\Users\\Some One\\x; '
          'key ${'k3y' * 12}',
        ),
        'cloud-3: <url> said 401 for <address> in <path> and <path>; key <...>',
      );
    });

    test('开机号', () {
      expect(schedSameBoot(1000000, 1050000), isTrue);
      expect(schedSameBoot(1000000, 9000000), isFalse);
      expect(schedSameBoot('a', 'b'), isFalse);
      expect(schedSameBoot(schedMachineBoot(), schedMachineBoot()), isTrue);
    });
  });

  test('只有会话机器由调度器自己送，脚本来自装好的那份', () {
    final Directory dir = Directory.systemTemp.createTempSync('health_send');
    addTearDown(() => dir.deleteSync(recursive: true));
    SchedHealthSend? of(Map<String, String> env) =>
        schedHealthSend(env, stateDir: dir);
    expect(of(<String, String>{'FUSHI_CLOUD_BASE': dir.path}), isNull);
    expect(of(<String, String>{'CLAUDE_CODE_REMOTE': 'true'}), isNull);
    final SchedHealthSend? send = of(<String, String>{
      'CLAUDE_CODE_REMOTE': 'true',
      'FUSHI_CLOUD_BASE': dir.path,
    });
    expect(send!(), completion(isFalse), reason: '那份里还没有脚本');
  });

  test('规则与上报端的标题一一对应', () {
    final String script = File(
      '../services/leaderboard/scripts/sched_health.mjs',
    ).readAsStringSync();
    final Set<String> there = RegExp(
      r"^  '([a-z-]+)': \[",
      multiLine: true,
    ).allMatches(script).map((RegExpMatch m) => m[1]!).toSet();
    expect(there, <String>{
      for (final SchedHealthRule r in SchedHealthRule.values) r.wire,
      'daemon-hung',
      'actions-backlog',
    });
  });
}

/// A scheduler's day, half a minute at a time.
class _Scene {
  int now = 0;
  final SchedHealth health = SchedHealth(nowMs: 0);
  List<SchedHealthCloud> clouds = <SchedHealthCloud>[];
  List<SchedHealthJob> waiting = <SchedHealthJob>[];
  List<SchedHealthTask> running = <SchedHealthTask>[];

  void run({required int minutes}) {
    for (int i = 0; i < minutes * 2; i++) {
      now += kSchedHealthEvery.inMilliseconds;
      health.tick(now, (clouds: clouds, waiting: waiting, running: running));
    }
  }

  List<String> get open => <String>[
    for (final SchedHealthEpisode e in health.episodes)
      if (e.endedMs == null) '${e.rule} ${e.target}',
  ];
}

SchedHealthCloud _cloud({
  String name = 'cloud',
  int up = 0,
  bool wanted = true,
  String? why,
  List<String?> noShows = const <String?>[],
}) => (
  name: name,
  up: up,
  machines: 16,
  wanted: wanted,
  why: why,
  noShows: noShows,
);

SchedHealthJob _job({
  String id = 'a',
  int step = 0,
  int? etaMinutes,
  bool gate = false,
}) => (
  id: id,
  kind: 'test',
  gate: gate,
  step: step,
  etaMs: etaMinutes == null ? null : etaMinutes * 60000,
);

SchedHealthTask _task({
  String id = 't',
  String node = 'cloud',
  int estMinutes = 1,
  bool idle = false,
}) => (id: id, node: node, kind: 'test', estMs: estMinutes * 60000, idle: idle);
