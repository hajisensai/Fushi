// tests-for-changes: tool/cloud_session/*
// What a cloud session leaves for the owner's machine
// (tool/cloud_handoff.dart): only the operations there are, each done once,
// and the session reads what came of it. The mailbox is a real bare
// repository.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/cloud_handoff.dart';
import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_launch.dart' show schedDartExecutable;
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_session_queue.dart';
import '../../tool/sched/sched_work.dart';

const String _desk = 'd20261225x0123abcd';
const String _other = 'd20261225xffffffff';
const String _fushi = 'hajisensai/Fushi';

/// The owner's scheduler, which says what the test tells it to.
class _Shared implements SchedClient, SchedJobHandle {
  final StreamController<SchedJobEvent> stream =
      StreamController<SchedJobEvent>();
  int submitted = 0;
  bool cancelled = false;
  @override
  DateTime? since;
  @override
  bool get handedOver => false;
  @override
  Stream<SchedJobEvent> get events => stream.stream;
  @override
  SchedJobHandle submit(SchedJobRequest r) {
    submitted++;
    return this;
  }

  @override
  void cancel() => cancelled = true;
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fails the first fetch of what is asked for, once [when] has come.
class _Flaky extends CloudBox {
  _Flaky(this.when, {required super.repo, required super.remote})
    : super(scratch: Directory(repo).parent);
  final Future<void> when;
  int failed = 0;
  @override
  Future<Map<String, String>> fetch(String branch) async {
    if (failed == 0 && branch.endsWith('-ask')) {
      failed++;
      await when;
      throw CloudBoxError('git fetch failed (128): transient');
    }
    return super.fetch(branch);
  }
}

void main() {
  late Directory tmp;
  late String mailbox;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cloud_handoff_test');
    mailbox = '${tmp.path}/mailbox.git';
    expect(
      Process.runSync('git', <String>[
        'init',
        '--quiet',
        '--bare',
        mailbox,
      ]).exitCode,
      0,
    );
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A git just ended still holds a file (Windows).
    }
  });

  String gitAt(String at, List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      at,
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@localhost',
      ...args,
    ]);
    expect(r.exitCode, 0, reason: '${args.join(' ')}: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  CloudBox box(String name) =>
      CloudBox(repo: '${tmp.path}/$name.git', remote: mailbox, scratch: tmp);
  HandoffClient session(String desk) =>
      HandoffClient(box: box(desk), desk: desk);
  HandoffServer owner(HandoffDo act) => HandoffServer(
    box: box('owner'),
    records: Directory('${tmp.path}/asks'),
    act: act,
    log: (_) {},
    poll: const Duration(milliseconds: 50),
  );
  const HandoffOutcome done = (state: 'done', note: 'ok');

  test('留下的事做一次，两边都看得到结果；再来一轮不重做', () async {
    final HandoffClient a = session(_desk);
    final HandoffClient b = session(_other);
    await a.ask('gate', <String>[_fushi, '12']);
    await a.ask('delete-branch', <String>[_fushi, 'claude/x']);
    await b.ask('feedback', <String>['bug', 'T', 'text']);
    expect((await a.status()).map((s) => s.$2), <Object?>[null, null]);
    final List<String> did = <String>[];
    Future<HandoffOutcome> act(HandoffAsk ask) async {
      did.add(ask.op);
      return done;
    }

    await owner(act).serve();
    expect(did..sort(), <String>['delete-branch', 'feedback', 'gate']);
    expect((await a.status()).map((s) => s.$2), <Object?>[done, done]);
    expect((await b.status()).single.$2, done);
    await owner(act).serve();
    expect(did, hasLength(3));
  });

  // 发版前可能要先跑半小时的静态检查，和门一样不能挡住等着回答的反馈命令。
  for (final (String op, List<String> args) in <(String, List<String>)>[
    ('gate', <String>[_fushi, '12']),
    ('release', <String>[_fushi, 'beta']),
  ]) {
    test('$op 在跑的时候，别的事照样做', () async {
      final HandoffClient a = session(_desk);
      await a.ask(op, args);
      final Completer<void> between = Completer<void>();
      await owner((HandoffAsk ask) async {
        if (ask.op == op) {
          expect((await a.status()).single.$2?.state, 'running');
          await a.ask('feedback', <String>['other', 'T', 'text']);
          await between.future.timeout(const Duration(seconds: 60));
        } else {
          between.complete();
        }
        return done;
      }).serve();
      expect((await a.status()).map((s) => s.$2), <Object?>[done, done]);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('处理反馈：命令由单子拼，写的字只进文件；结果全文取得回来', () {
    final String sha = 'a' * 40;
    final Map<String, List<String>> args = <String, List<String>>{
      'feedback-queue': <String>[],
      'feedback-show': <String>['abcdefgh'],
      'feedback-summarize': <String>['abcdefgh', 'words'],
      'feedback-reply': <String>['abcdefgh', 'words'],
      'feedback-status': <String>['abcdefgh', 'resolved', 'words'],
      'feedback-fixed': <String>['abcdefgh', sha, 'no-app'],
      'decision-list': <String>[],
      'decision-show': <String>['pr5045a'],
      'decision-add': <String>['words'],
      'decision-note': <String>['pr5045a', 'words'],
      'decision-close': <String>['pr5045a', 'words'],
      'sched-health': <String>['words'],
    };
    expect(args.keys, unorderedEquals(kHandoffDesk.keys));
    for (final MapEntry<String, List<String>> e in args.entries) {
      expect(handoffRefusal(e.key, e.value), isNull, reason: e.key);
      final List<String> texts = <String>[];
      final List<String> run = handoffDeskCommand(e.key, e.value, (String t) {
        texts.add(t);
        return 'FILE';
      });
      expect(run.first, startsWith('scripts/'));
      expect(run.join(' '), isNot(contains('@')), reason: e.key);
      expect(run, isNot(contains('words')), reason: e.key);
      expect(texts, e.value.where((String a) => a == 'words'));
    }
    expect(
      handoffDeskCommand('feedback-fixed', args['feedback-fixed']!, (_) => ''),
      <String>[
        'scripts/feedback.mjs',
        'fixed',
        'abcdefgh',
        '--sha',
        sha,
        '--no-app',
      ],
    );
    expect(
      handoffDeskCommand('feedback-fixed', <String>[
        'abcdefgh',
        sha,
        'app',
      ], (_) => ''),
      isNot(contains('--no-app')),
    );
  });

  test('处理反馈时本机多留一会儿，下一步不用再等一轮', () async {
    final HandoffClient a = session(_desk);
    final String first = await a.ask('feedback-queue', <String>[]);
    late String second;
    final Future<void> served = HandoffServer(
      box: box('owner'),
      records: Directory('${tmp.path}/asks'),
      act: (HandoffAsk ask) async => (state: 'done', note: 'of ${ask.op}'),
      log: (_) {},
      poll: const Duration(milliseconds: 50),
      linger: const Duration(seconds: 15),
    ).serve();
    while (await a.outcome(first) == null) {}
    second = await a.ask('feedback-show', <String>['abcdefgh']);
    await served;
    expect((await a.outcome(second))?.note, 'of feedback-show');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('说自己在；还有作业的结果没送到时不收工', () async {
    // Its session's result, left by a process that ended before it could
    // send it.
    const String job = 'claude/cloud-$_desk-job-0123456789abcdef';
    final CloudBox own = box('owner');
    await own.publish('$job-result', <String, String>{
      'accepted': await own.store('claim'),
    });
    final Directory jobs = Directory('${tmp.path}/jobs')..createSync();
    File('${jobs.path}/0123456789abcdef.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'prefix': job,
        'claim': 'claim',
        'atMs': DateTime.now().millisecondsSinceEpoch,
        'submitted': true,
        'answer': const SessionAnswer().encode(),
      }),
    );
    final SessionQueue queue = SessionQueue(
      own,
      () => throw StateError('nothing to submit'),
      (_) {},
      records: jobs,
    );
    await HandoffServer(
      box: own,
      records: Directory('${tmp.path}/asks'),
      act: (HandoffAsk _) async => done,
      log: (_) {},
      poll: const Duration(milliseconds: 50),
      queue: queue,
    ).serve();
    expect(queue.busy, isFalse);
    final CloudBox theirs = box('session');
    expect((await theirs.fetch('$job-result')).keys, <String>['result.json']);
    final Object? beat = jsonDecode(
      await theirs.read(
        (await theirs.fetch(kSessionBeatBranch))[kCloudStateFile]!,
      ),
    );
    expect((beat! as Map<String, Object?>)['protocol'], kSessionProtocol);
  });

  test('本地文件一时用不了、作业记录坏了：服务照跑，坏记录清掉', () async {
    final Directory jobs = Directory('${tmp.path}/jobs')..createSync();
    final File bad = File('${jobs.path}/0123.json')
      ..writeAsBytesSync(<int>[0xff, 0xfe, 0, 1]);
    final _HeldBox own = _HeldBox(
      repo: '${tmp.path}/held.git',
      remote: mailbox,
      scratch: tmp,
    );
    final List<String> said = <String>[];
    final SessionQueue queue = SessionQueue(
      own,
      () => throw StateError('nothing to submit'),
      said.add,
      records: jobs,
    );
    await HandoffServer(
      box: own,
      records: Directory('${tmp.path}/asks'),
      act: (HandoffAsk _) async => done,
      log: (_) {},
      poll: const Duration(milliseconds: 50),
      queue: queue,
    ).serve();
    expect(own.held, isTrue);
    expect(said.single, contains('sharing violation'));
    expect(bad.existsSync(), isFalse);
    expect(queue.busy, isFalse);
  });

  group('会话的作业在跑', () {
    late _Shared shared;
    late SessionJob job;
    final List<SchedJobEvent> said = <SchedJobEvent>[];

    /// A job of a session, on its way to the owner's machine.
    Future<SessionQueue> submitted(CloudBox own) async {
      shared = _Shared();
      said.clear();
      final SessionQueue queue = SessionQueue(
        own,
        () async => shared,
        (_) {},
        records: Directory('${tmp.path}/jobs'),
      );
      await queue.beat();
      final CloudBox theirs = box('source');
      job = SessionJob(
        (box: mailbox, desk: _desk),
        SchedJobRequest(
          kind: SchedJobKind.test,
          label: 't',
          cwd: tmp.path,
          worktreeRoot: null,
          units: const <SchedUnit>[
            SchedUnit(id: 1, path: 'test/x_test.dart', weightMs: 3600000),
          ],
          work: const SchedTestWork(package: 'fushi'),
          localBookMb: 512,
          localCapMb: 8192,
          worktreeExclusive: false,
          snapshot: SchedSnapshot(
            repoRoot: theirs.repo,
            commit: 'c',
            base: 'c',
            tree: (await theirs.git(<String>[
              'mktree',
            ], input: '100644 blob ${await theirs.store('x')}\tf\n')).trim(),
          ),
        ),
        const <String>{'codex-1'},
        timing: const SessionTiming(poll: Duration(milliseconds: 100)),
        records: Directory('${tmp.path}/sent'),
      );
      job.events.listen(said.add);
      while (!(await own.tips()).keys.any((String b) => b.contains('-job-'))) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return queue;
    }

    Future<void> until(bool Function() ready) async {
      final Stopwatch wall = Stopwatch()..start();
      while (!ready()) {
        if (wall.elapsed.inSeconds > 40) fail('timeout: $said');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    HandoffServer serving(CloudBox own, SessionQueue queue, HandoffDo act) =>
        HandoffServer(
          box: own,
          records: Directory('${tmp.path}/asks'),
          act: act,
          log: (_) {},
          poll: const Duration(milliseconds: 100),
          queue: queue,
        );

    test('第一眼就有一次 git 失败：作业照常跑完，留的事也照做', () async {
      final Completer<void> running = Completer<void>();
      final _Flaky own = _Flaky(
        running.future,
        repo: '${tmp.path}/owner.git',
        remote: mailbox,
      );
      final SessionQueue queue = await submitted(own);
      await session(_desk).ask('delete-branch', <String>[_fushi, 'claude/x']);
      await session(_other).ask('delete-branch', <String>[_fushi, 'claude/y']);
      final List<String> did = <String>[];
      final Future<void> served = serving(own, queue, (HandoffAsk a) async {
        did.add(a.args.last);
        return done;
      }).serve();
      await until(() => shared.submitted == 1);
      running.complete();
      await until(() => did.length == 2);
      expect(own.failed, 1);
      expect(queue.busy, isTrue);
      shared.stream.add(const SchedJobDone());
      await served;
      await until(() => said.any((SchedJobEvent e) => e is SchedJobDone));
      expect(shared.submitted, 1);
      expect(said.whereType<SchedJobEnded>(), isEmpty);
    });

    test('留的事卡住：照样受理、照样取消', () async {
      await session(_desk).ask('delete-branch', <String>[_fushi, 'claude/x']);
      final Completer<void> stuck = Completer<void>();
      final Completer<void> begun = Completer<void>();
      final CloudBox own = box('owner');
      // Hangs before there is any job.
      final SessionQueue queue = SessionQueue(
        own,
        () async => shared,
        (_) {},
        records: Directory('${tmp.path}/jobs'),
      );
      final Future<void> served = serving(own, queue, (_) async {
        begun.complete();
        await stuck.future;
        return done;
      }).serve();
      await begun.future;
      await submitted(own);
      await until(() => shared.submitted == 1);
      job.cancel();
      await until(() => shared.cancelled);
      stuck.complete();
      await served;
      expect((await session(_desk).status()).single.$2, done);
    });
    // 每条都跑好几轮真 git，里面单次就肯等 40 秒，不能比它先到点。
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('结果没推出去：下一轮再推；等的一方断一阵也接着等', () async {
    final HandoffClient a = session(_desk);
    // Of its own: [a] is at its repository all the time.
    final HandoffClient watch = HandoffClient(box: box('watch'), desk: _desk);
    final String id = await a.ask('delete-branch', <String>[
      _fushi,
      'claude/x',
    ]);
    final Directory away = Directory('$mailbox.away');
    final Future<HandoffOutcome?> answer = a.answer(
      id,
      within: const Duration(seconds: 40),
      every: const Duration(milliseconds: 50),
    );
    await owner((_) async {
      Directory(mailbox).renameSync(away.path);
      return done;
    }).serve();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    away.renameSync(mailbox);
    expect((await watch.status()).single.$2, isNot(done));
    await owner((_) => fail('again')).serve();
    expect(await answer, done);
    expect((await watch.status()).single.$2, done);
  });

  test('一条命令到时限还不回来就结束它', () async {
    final File script = File('${tmp.path}/hangs.dart')
      ..writeAsStringSync(
        "import 'dart:io'; void main() => sleep(const Duration(minutes: 2));",
      );
    final Stopwatch wall = Stopwatch()..start();
    await expectLater(
      handoffProcess(schedDartExecutable(), <String>[
        script.path,
      ], within: const Duration(seconds: 1)),
      throwsA(isA<TimeoutException>()),
    );
    expect(wall.elapsed, lessThan(const Duration(seconds: 30)));
    expect(
      '${(await handoffProcess('git', <String>['--version'], within: const Duration(minutes: 1))).stdout}',
      startsWith('git version'),
    );
  });

  test('做到一半电脑停了：说失败，不重做', () async {
    final HandoffClient a = session(_desk);
    final String id = await a.ask('gate', <String>[_fushi, '12']);
    File('${tmp.path}/asks/$_desk/$id.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{"state":"running","note":""}');
    await owner((_) => fail('again')).serve();
    expect((await a.status()).single.$2?.state, 'failed');
  });

  test('单子以外的一律不做：本机自己再查一遍，不信信箱里写的', () async {
    for (final (String op, List<String> args) in <(String, List<String>)>[
      ('run', <String>['rm -rf /']),
      ('merge', <String>[_fushi, '12']),
      ('gate', <String>[_fushi, '12 --no-status']),
      ('gate', <String>['someone/else', '12']),
      ('gate', <String>['12']),
      ('itest', <String>[_fushi, '12']),
      ('itest', <String>[_fushi, '12', 'test/x_test.dart']),
      ('release', <String>[_fushi, 'debug']),
      ('release', <String>[_fushi, 'beta', 'v9.9.9']),
      ('release', <String>['hajisensai/fushi-layout', 'beta']),
      ('release', <String>['beta']),
      ('release', <String>[_fushi, 'beta', '--force']),
      ('release', <String>[_fushi, 'beta', '6216', 'develop']),
      ('release', <String>[_fushi, 'resume-debug', '6216']),
      ('delete-branch', <String>[_fushi, 'develop']),
      ('delete-branch', <String>[_fushi, 'claude/../develop']),
      ('feedback', <String>['bug', '', 'x']),
      ('feedback-show', <String>['--local-id']),
      ('feedback-show', <String>['abcdefgh', '--video']),
      ('feedback-status', <String>['abcdefgh', 'gone', 'text']),
      ('feedback-fixed', <String>['abcdefgh', 'main', 'app']),
      ('feedback-reply', <String>['abcdefgh', ' ']),
      ('decision-verdict', <String>['x', 'do']),
    ]) {
      expect(handoffRefusal(op, args), isNotNull, reason: '$op $args');
      await expectLater(
        session(_desk).ask(op, args),
        throwsFormatException,
        reason: '$op $args',
      );
    }
    final CloudBox raw = box('raw');
    await raw.publish(cloudAskBranch(_desk), <String, String>{
      '0123456789abcdef.json': await raw.store(
        jsonEncode(<String, Object?>{
          'op': 'run',
          'args': <String>['x'],
          'atMs': DateTime.now().millisecondsSinceEpoch,
        }),
      ),
    });
    await owner((_) => fail('done')).serve();
    expect((await session(_desk).status()).single.$2?.state, 'refused');
  });

  test('只删合进去之后没再动过的分支', () {
    const String tip = '0123456789012345678901234567890123456789';
    Object? pulls(List<(String, String)> of) => jsonDecode(
      jsonEncode(<Object?>[
        for (final (String state, String head) in of)
          <String, String>{'state': state, 'headRefOid': head},
      ]),
    );
    expect(
      handoffKeepBranch(pulls(<(String, String)>[('MERGED', tip)]), tip: tip),
      isNull,
    );
    for (final List<(String, String)> of in <List<(String, String)>>[
      <(String, String)>[],
      <(String, String)>[('CLOSED', tip)],
      <(String, String)>[('MERGED', 'f' * 40)],
      <(String, String)>[('MERGED', tip), ('OPEN', tip)],
    ]) {
      expect(handoffKeepBranch(pulls(of), tip: tip), isNotNull, reason: '$of');
    }
  });

  test('代跑门、真 app 测试和发版各要主人点名，默认谁也不做，点了一样不带出另一样', () {
    for (final Object? none in <Object?>[
      null,
      <String, Object?>{},
      <String, Object?>{'gates': true, 'itests': true},
      <String, Object?>{'gates': _fushi, 'itests': _fushi},
      <String, Object?>{
        'repos': <String, String>{'fushi-layout': 'D:/x'},
      },
    ]) {
      for (final String op in kHandoffOwnerAllows.keys) {
        expect(handoffOff(op, _fushi, none), isNotNull, reason: '$op $none');
      }
    }
    for (final (String op, String key, String other)
        in <(String, String, String)>[
          ('gate', 'gates', 'itest'),
          ('itest', 'itests', 'release'),
          ('release', 'releases', 'gate'),
        ]) {
      final Map<String, Object?> one = <String, Object?>{
        key: <String>[_fushi],
      };
      expect(handoffOff(op, _fushi, one), isNull);
      expect(handoffOff(op, 'hajisensai/fushi-layout', one), isNotNull);
      expect(handoffOff(other, _fushi, one), contains('"${other}s"'));
    }
    expect(handoffOff('delete-branch', _fushi, null), isNull);
    for (final String channel in <String>['beta', 'formal', 'resume-debug']) {
      expect(handoffRefusal('release', <String>[_fushi, channel]), isNull);
      if (channel == 'resume-debug') continue;
      expect(
        handoffRefusal('release', <String>[
          _fushi,
          channel,
          '6216',
          '#6190',
          'a1b2c3d',
          'a' * 40,
        ]),
        isNull,
      );
    }
  });

  test('跑 PR 代码前先看它是谁的：fork、名单外、已关的都不跑；放行的只有看过的那个提交', () async {
    final String head = 'a' * 40;
    Future<({String? no, String head})> judge({
      String from = _fushi,
      String author = 'hajisensai',
      String state = 'open',
      String base = 'develop',
      Object? sha,
    }) => handoffJudge(_fushi, '7', (List<String> args) async {
      final String path = args.last;
      if (path == 'repos/$_fushi/pulls/7') {
        return jsonEncode(<String, Object?>{
          'state': state,
          'user': <String, String>{'login': author},
          'labels': <Object?>[],
          'base': <String, String>{'ref': base},
          'head': <String, Object?>{
            'sha': sha ?? head,
            'repo': <String, String>{'full_name': from},
          },
        });
      }
      // The list is develop's, whatever the pull request says.
      expect(path, endsWith('?ref=develop'));
      return File('../.github/workflows/pr-merge-gate.yml').readAsStringSync();
    });
    expect(await judge(), (no: null, head: head));
    expect((await judge(from: 'else/Fushi')).no, isNotNull);
    expect((await judge(author: 'stranger')).no, isNotNull);
    expect((await judge(state: 'closed')).no, isNotNull);
    expect((await judge(base: 'main')).no, isNotNull);
    expect((await judge(sha: '--upload-pack=x')).no, isNotNull);
  });

  test('fushi-layout 的门只认它主干上的名单，读不出就谁也不许', () {
    expect(
      handoffGateAuthors(
        "export const ALLOWED_AUTHORS = Object.freeze(['a-b', 'C1']);\n"
        "export const DENIED = Object.freeze(['x[bot]']);",
      ),
      <String>['a-b', 'C1'],
    );
    expect(handoffGateAuthors('export const OTHER = 1;'), isNull);
  });

  test('别的仓库的门从它的主干跑，不碰人家正在改的检出', () async {
    final String root = '${tmp.path}/layout';
    gitAt(tmp.path, <String>['init', '--quiet', '-b', 'main', root]);
    gitAt(root, <String>['remote', 'add', 'origin', mailbox]);
    final File gate = File('$root/gate')..writeAsStringSync('1');
    gitAt(root, <String>['add', 'gate']);
    gitAt(root, <String>['commit', '--quiet', '-m', 'a']);
    gitAt(root, <String>['push', '--quiet', 'origin', 'main']);
    gitAt(root, <String>['checkout', '--quiet', '-b', 'work']);
    gate.writeAsStringSync('half done');

    final String at = '${tmp.path}/state/fushi-layout';
    expect(await handoffMainCheckout(root, at), at);
    expect(File('$at/gate').readAsStringSync(), '1');

    final String other = '${tmp.path}/other';
    gitAt(tmp.path, <String>['clone', '--quiet', '-b', 'main', mailbox, other]);
    File('$other/gate').writeAsStringSync('2');
    gitAt(other, <String>['commit', '--quiet', '-am', 'b']);
    gitAt(other, <String>['push', '--quiet', 'origin', 'main']);
    await handoffMainCheckout(root, at);
    expect(File('$at/gate').readAsStringSync(), '2');
    expect(gate.readAsStringSync(), 'half done');
    expect(gitAt(root, <String>['branch', '--show-current']), 'work');
  });

  test('在哪个仓库里敲的，就是哪个仓库的事', () {
    expect(handoffRepoOf('https://github.com/hajisensai/fushi.git\n'), _fushi);
    expect(
      handoffRepoOf('http://proxy@127.0.0.1:1/git/hajisensai/fushi-layout'),
      'hajisensai/fushi-layout',
    );
    expect(handoffRepoOf('https://github.com/else/fushi'), isNull);
  });
}

/// Its first file is held by someone else.
class _HeldBox extends CloudBox {
  _HeldBox({
    required super.repo,
    required super.remote,
    required super.scratch,
  });

  bool held = false;

  @override
  Future<String> store(String text) async {
    if (!held) {
      held = true;
      throw const FileSystemException('sharing violation');
    }
    return super.store(text);
  }
}
