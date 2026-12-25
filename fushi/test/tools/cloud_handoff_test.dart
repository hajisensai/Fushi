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
import '../../tool/sched/sched_cloud_box.dart';

const String _desk = 'd20261225x0123abcd';
const String _other = 'd20261225xffffffff';
const String _fushi = 'hajisensai/Fushi';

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

  test('门在跑的时候，别的事照样做', () async {
    final HandoffClient a = session(_desk);
    await a.ask('gate', <String>[_fushi, '12']);
    final Completer<void> between = Completer<void>();
    await owner((HandoffAsk ask) async {
      if (ask.op == 'gate') {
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

  test('代跑门要主人点名，默认谁也不跑', () {
    for (final Object? none in <Object?>[
      null,
      <String, Object?>{},
      <String, Object?>{'gates': true},
      <String, Object?>{
        'repos': <String, String>{'fushi-layout': 'D:/x'},
      },
    ]) {
      expect(handoffGateOff(_fushi, handoffGates(none)), isNotNull);
    }
    final Set<String> one = handoffGates(<String, Object?>{
      'gates': <String>[_fushi],
    });
    expect(handoffGateOff(_fushi, one), isNull);
    expect(handoffGateOff('hajisensai/fushi-layout', one), isNotNull);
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
    String git(String at, List<String> args) {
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

    final String root = '${tmp.path}/layout';
    git(tmp.path, <String>['init', '--quiet', '-b', 'main', root]);
    git(root, <String>['remote', 'add', 'origin', mailbox]);
    final File gate = File('$root/gate')..writeAsStringSync('1');
    git(root, <String>['add', 'gate']);
    git(root, <String>['commit', '--quiet', '-m', 'a']);
    git(root, <String>['push', '--quiet', 'origin', 'main']);
    git(root, <String>['checkout', '--quiet', '-b', 'work']);
    gate.writeAsStringSync('half done');

    final String at = '${tmp.path}/state/fushi-layout';
    expect(await handoffMainCheckout(root, at), at);
    expect(File('$at/gate').readAsStringSync(), '1');

    final String other = '${tmp.path}/other';
    git(tmp.path, <String>['clone', '--quiet', '-b', 'main', mailbox, other]);
    File('$other/gate').writeAsStringSync('2');
    git(other, <String>['commit', '--quiet', '-am', 'b']);
    git(other, <String>['push', '--quiet', 'origin', 'main']);
    await handoffMainCheckout(root, at);
    expect(File('$at/gate').readAsStringSync(), '2');
    expect(gate.readAsStringSync(), 'half done');
    expect(git(root, <String>['branch', '--show-current']), 'work');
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
