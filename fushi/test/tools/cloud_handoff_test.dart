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

  test('在哪个仓库里敲的，就是哪个仓库的事', () {
    expect(handoffRepoOf('https://github.com/hajisensai/fushi.git\n'), _fushi);
    expect(
      handoffRepoOf('http://proxy@127.0.0.1:1/git/hajisensai/fushi-layout'),
      'hajisensai/fushi-layout',
    );
    expect(handoffRepoOf('https://github.com/else/fushi'), isNull);
  });
}
