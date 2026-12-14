import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_window.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../../support/host_test_assembly.dart';

/// 限时远程调试（拍板台 Q-VhIhw-1v）：分页、窗口到点强制关、收件箱、互联端点的门。
RemoteDebugLogRecord _rec(int seq, {String message = 'm'}) =>
    RemoteDebugLogRecord(
      seq: seq,
      at: DateTime.utc(2026, 12, 6, 10, 0, seq),
      kind: RemoteDebugLogKind.error,
      source: 'src$seq',
      message: message,
    );

/// 可拨的时钟 + 手动触发的定时器。
final class _Clock {
  DateTime now = DateTime.utc(2026, 12, 6, 10);
  final List<(Duration, void Function())> timers =
      <(Duration, void Function())>[];

  Timer timer(Duration d, void Function() cb) {
    timers.add((d, cb));
    return _NoopTimer();
  }
}

final class _NoopTimer implements Timer {
  bool _active = true;

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}

final class _Host implements RemoteDebugHost {
  _Host(this.window, this.records);

  @override
  final RemoteDebugWindow window;

  final List<RemoteDebugLogRecord> records;

  @override
  final RemoteDebugInbox inbox = RemoteDebugInbox();

  @override
  RemoteDebugLogPage readLog({
    required int after,
    String? clientEpoch,
    int? limit,
  }) => pageRemoteDebugLog(
    records,
    epoch: 'e1',
    latestSeq: records.isEmpty ? 0 : records.last.seq,
    after: after,
    clientEpoch: clientEpoch,
    limit: limit,
  );

  @override
  Future<Map<String, Object?>> status() async => <String, Object?>{
    'platform': 'test',
    kRemoteDebugExpiresAtKey: 'host must not win',
  };
}

void main() {
  group('pageRemoteDebugLog', () {
    test('按序号合成一条时间线，游标与「中间丢了几条」', () {
      // 序号 3、4 已被环挤掉。
      final List<RemoteDebugLogRecord> kept = <RemoteDebugLogRecord>[
        _rec(5),
        _rec(1),
        _rec(2),
        _rec(6),
      ];
      final RemoteDebugLogPage first = pageRemoteDebugLog(
        kept,
        epoch: 'e',
        latestSeq: 6,
        after: 0,
      );
      expect(first.records.map((RemoteDebugLogRecord r) => r.seq), <int>[
        1,
        2,
        5,
        6,
      ]);
      expect(first.next, 6);
      expect(first.dropped, 2);
      expect(first.more, isFalse);

      final RemoteDebugLogPage again = pageRemoteDebugLog(
        kept,
        epoch: 'e',
        latestSeq: 6,
        after: first.next,
        clientEpoch: 'e',
      );
      expect(again.records, isEmpty);
      expect(again.next, 6);
      expect(again.dropped, 0);
    });

    test('limit 截断时 more = true，接着拉拿到剩下的', () {
      final List<RemoteDebugLogRecord> kept = <RemoteDebugLogRecord>[
        for (int i = 1; i <= 5; i++) _rec(i),
      ];
      final RemoteDebugLogPage p1 = pageRemoteDebugLog(
        kept,
        epoch: 'e',
        latestSeq: 5,
        after: 0,
        limit: 2,
      );
      expect(p1.records.length, 2);
      expect(p1.more, isTrue);
      expect(p1.dropped, 0);
      final RemoteDebugLogPage p2 = pageRemoteDebugLog(
        kept,
        epoch: 'e',
        latestSeq: 5,
        after: p1.next,
        clientEpoch: 'e',
        limit: 2,
      );
      expect(p2.records.map((RemoteDebugLogRecord r) => r.seq), <int>[3, 4]);
    });

    test('对端重启（epoch 变了）时游标作废、从头给', () {
      final RemoteDebugLogPage p = pageRemoteDebugLog(
        <RemoteDebugLogRecord>[_rec(1), _rec(2)],
        epoch: 'new',
        latestSeq: 2,
        after: 50,
        clientEpoch: 'old',
      );
      expect(p.records.length, 2);
      expect(p.epoch, 'new');
    });

    test('全被挤掉：next 跟到最新序号，dropped 报全部', () {
      final RemoteDebugLogPage p = pageRemoteDebugLog(
        const <RemoteDebugLogRecord>[],
        epoch: 'e',
        latestSeq: 9,
        after: 4,
        clientEpoch: 'e',
      );
      expect(p.next, 9);
      expect(p.dropped, 5);
    });

    test('线上形状往返；超长正文截尾；坏记录丢掉', () {
      final RemoteDebugLogRecord long = _rec(
        1,
        message: 'x' * (kRemoteDebugMessageMaxChars + 50),
      );
      expect(long.message.length, kRemoteDebugMessageMaxChars + 1);
      final Map<String, Object?> json = RemoteDebugLogPage(
        epoch: 'e',
        records: <RemoteDebugLogRecord>[long],
        next: 1,
        dropped: 0,
        more: false,
      ).toJson();
      (json['records']! as List<Object?>).add(<String, Object?>{'seq': 'bad'});
      final RemoteDebugLogPage back = RemoteDebugLogPage.fromJson(
        jsonDecode(jsonEncode(json)),
      )!;
      expect(back.records.single.seq, 1);
      expect(back.records.single.message, long.message);
    });
  });

  group('RemoteDebugWindow', () {
    test('默认关；打开夹到上下限；到点即关（不等定时器）', () {
      final _Clock clock = _Clock();
      final RemoteDebugWindow w = RemoteDebugWindow(
        now: () => clock.now,
        timer: clock.timer,
      );
      expect(w.isOpen, isFalse);
      w.open(const Duration(days: 3));
      expect(w.expiresAt, clock.now.add(kRemoteDebugMaxWindow));
      w.open(Duration.zero);
      expect(w.expiresAt, clock.now.add(kRemoteDebugMinWindow));

      w.open(const Duration(hours: 1));
      clock.now = clock.now.add(const Duration(minutes: 59));
      expect(w.isOpen, isTrue);
      clock.now = clock.now.add(const Duration(minutes: 1));
      expect(w.isOpen, isFalse, reason: '到点那一刻起就是关，定时器还没跑也一样');
      expect(w.expiresAt, isNull);
    });

    test('定时器到点落成关并通知；手动关也通知', () async {
      final _Clock clock = _Clock();
      final RemoteDebugWindow w = RemoteDebugWindow(
        now: () => clock.now,
        timer: clock.timer,
      );
      final List<bool> events = <bool>[];
      w.changes.listen((RemoteDebugWindowState s) => events.add(s.isOpen));
      w.open(const Duration(hours: 2));
      clock.timers.last.$2();
      expect(w.isOpen, isFalse);
      w.open(const Duration(hours: 2));
      w.close();
      w.close();
      expect(events, <bool>[true, false, true, false]);
      await w.dispose();
    });
  });

  group('RemoteDebugInbox', () {
    int ids = 0;
    RemoteDebugInbox inbox({int cap = 3, int peers = 2}) => RemoteDebugInbox(
      maxRecordsPerPeer: cap,
      maxPeers: peers,
      newId: () => 'id${ids++}'.padRight(16, '0'),
    );

    RemoteDebugPushBatch batch(
      String epoch,
      List<int> seqs, {
      String device = 'phone',
      int dropped = 0,
    }) => RemoteDebugPushBatch(
      epoch: epoch,
      device: device,
      status: const <String, Object?>{},
      records: <RemoteDebugLogRecord>[for (final int s in seqs) _rec(s)],
      dropped: dropped,
    );

    test('重编序号、同一 epoch 的重发去重、环有界', () {
      final RemoteDebugInbox box = inbox();
      final RemoteDebugPeerFeed f = box.accept(
        'peerA',
        batch('e1', <int>[1, 2]),
      );
      box.accept('peerA', batch('e1', <int>[2, 3], dropped: 4));
      expect(f.recordCount, 3);
      expect(f.droppedAtSource, 4);
      // 推送方重启：序号从 1 再来，旧记录不丢、新记录照收。
      box.accept('peerA', batch('e2', <int>[1]));
      final RemoteDebugLogPage page = f.read(after: 0);
      expect(page.records.map((RemoteDebugLogRecord r) => r.seq), <int>[
        2,
        3,
        4,
      ]);
      expect(page.records.map((RemoteDebugLogRecord r) => r.source), <String>[
        'src2',
        'src3',
        'src1',
      ]);
      expect(page.dropped, 1, reason: '环只留 3 条，第 1 条被挤掉');
    });

    test('按设备分开；超过台数上限挤掉最久没推的；对外只给短 id', () {
      final RemoteDebugInbox box = inbox();
      final RemoteDebugPeerFeed a = box.accept('peerA', batch('e', <int>[1]));
      box.accept('peerB', batch('e', <int>[1], device: 'tablet'));
      box.accept('peerC', batch('e', <int>[1], device: 'pc'));
      expect(box.peers.length, 2);
      expect(box.byId(a.id), isNull);
      for (final Map<String, Object?> s in box.summaryJson()) {
        expect(s.values.whereType<String>(), isNot(contains('peerB')));
      }
    });

    test('坏批次回 null', () {
      expect(RemoteDebugPushBatch.fromJson(<String, Object?>{}), isNull);
      expect(
        RemoteDebugPushBatch.fromJson(<String, Object?>{
          'epoch': 'e',
          'records': List<Object?>.filled(kRemoteDebugPageMax + 1, null),
        }),
        isNull,
      );
    });
  });

  group('互联端点', () {
    late Directory tmp;
    late FushiSyncServer server;
    late RemoteDebugWindow window;
    late _Host host;
    const String peer = 'peer-token';

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('fushi_remote_debug_test');
      window = RemoteDebugWindow();
      host = _Host(window, <RemoteDebugLogRecord>[_rec(1), _rec(2)]);
      server = partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: 'shared-token',
        pairedPeerTokensProvider: () async => <String>{peer},
        remoteDebug: host,
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      await window.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Map<String, String> auth(String token) => <String, String>{
      'Authorization': 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
    };

    Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

    Future<Map<String, Object?>> caps() async =>
        (jsonDecode(
                  (await http.get(
                    url('/api/capabilities'),
                    headers: auth(peer),
                  )).body,
                )
                as Map)
            .cast<String, Object?>();

    test('窗口关着：拉日志 404 not_available，能力位 feed=false', () async {
      final http.Response r = await http.get(
        url('/api/debug/logs'),
        headers: auth(peer),
      );
      expect(r.statusCode, 404);
      expect(r.body, InterconnectDenial.notAvailable.body);
      expect((await caps())[kRemoteDebugCapability], <String, Object?>{
        'feed': false,
        'inbox': true,
      });
    });

    test('窗口开着：已配对设备可拉；共享口令 403；关掉立刻 404', () async {
      window.open(const Duration(hours: 1));
      final http.Response shared = await http.get(
        url('/api/debug/logs'),
        headers: auth('shared-token'),
      );
      expect(shared.statusCode, 403);
      expect(shared.body, InterconnectDenial.pairedPeerRequired.body);

      final http.Response logs = await http.get(
        url('/api/debug/logs?after=1&epoch=e1'),
        headers: auth(peer),
      );
      expect(logs.statusCode, 200);
      final RemoteDebugLogPage page = RemoteDebugLogPage.fromJson(
        jsonDecode(logs.body),
      )!;
      expect(page.records.map((RemoteDebugLogRecord r) => r.seq), <int>[2]);

      final http.Response status = await http.get(
        url('/api/debug/status'),
        headers: auth(peer),
      );
      final Map<String, Object?> s = (jsonDecode(status.body) as Map)
          .cast<String, Object?>();
      expect(s['platform'], 'test');
      expect(
        s[kRemoteDebugExpiresAtKey],
        window.expiresAt!.toUtc().toIso8601String(),
      );
      expect(s[kRemoteDebugEpochKey], 'e1');
      expect(
        (await caps())[kRemoteDebugCapability],
        containsPair('feed', true),
      );

      window.close();
      expect(
        (await http.get(
          url('/api/debug/status'),
          headers: auth(peer),
        )).statusCode,
        404,
      );
    });

    test('收件箱：已配对设备推进来，按设备存；窗口关着也收', () async {
      final http.Response r = await http.post(
        url('/api/debug/inbox'),
        headers: <String, String>{
          ...auth(peer),
          'Content-Type': 'application/json',
        },
        body: jsonEncode(
          RemoteDebugPushBatch(
            epoch: 'p1',
            device: 'Pixel',
            status: const <String, Object?>{'platform': 'android'},
            records: <RemoteDebugLogRecord>[_rec(7)],
            dropped: 0,
          ).toJson(),
        ),
      );
      expect(r.statusCode, 200, reason: r.body);
      final RemoteDebugPeerFeed feed = host.inbox.peers.single;
      expect(feed.device, 'Pixel');
      expect(feed.read(after: 0).records.single.source, 'src7');

      final http.Response shared = await http.post(
        url('/api/debug/inbox'),
        headers: <String, String>{
          ...auth('shared-token'),
          'Content-Type': 'application/json',
        },
        body: '{}',
      );
      expect(shared.statusCode, 403);

      final http.Response bad = await http.post(
        url('/api/debug/inbox'),
        headers: <String, String>{
          ...auth(peer),
          'Content-Type': 'application/json',
        },
        body: jsonEncode(<String, Object?>{'epoch': 'p1'}),
      );
      expect(bad.statusCode, 400);
    });

    test('宿主没接：能力位不出现，路径仍归模块回 404', () async {
      final FushiSyncServer bare = partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: 'shared-token',
        pairedPeerTokensProvider: () async => <String>{peer},
      );
      await bare.start();
      addTearDown(bare.stop);
      final Uri base = Uri.parse('http://127.0.0.1:${bare.port}');
      final Map<String, Object?> c =
          (jsonDecode(
                    (await http.get(
                      base.resolve('/api/capabilities'),
                      headers: auth(peer),
                    )).body,
                  )
                  as Map)
              .cast<String, Object?>();
      expect(c.containsKey(kRemoteDebugCapability), isFalse);
      final http.Response r = await http.post(
        base.resolve('/api/debug/inbox'),
        headers: auth(peer),
        body: '{}',
      );
      expect(r.statusCode, 404);
      expect(r.body, InterconnectDenial.notAvailable.body);
    });
  });
}
