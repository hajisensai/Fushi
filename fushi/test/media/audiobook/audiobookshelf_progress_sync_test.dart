// 流式书与 Audiobookshelf 的进度同步：续播规则（服务器明显更靠前且没在播才跳）、
// 播放中定时同步与暂停立即同步、在播时长按增量记账、离线 / 会话被清掉时退回直接写
// 进度、结束时写最后位置并关会话；以及任何网络失败都不外溢。
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/audiobook/remote/audiobookshelf_progress_sync.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show BestKnownPositionMs;
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// 两条轨：[0,100s) [100s,300s)。
const List<RemoteAudioTrack> _tracks = <RemoteAudioTrack>[
  RemoteAudioTrack(ino: '10', startOffsetMs: 0, durationMs: 100000),
  RemoteAudioTrack(ino: '11', startOffsetMs: 100000, durationMs: 200000),
];

RemoteAudioBinding _binding({
  String? episodeId,
  int updatedAt = 0,
  int? localProgressAt,
  int? serverProgressAt,
  int? progressSyncedAt,
}) => RemoteAudioBinding(
  srtBookUid: 'srtbook_1',
  provider: RemoteAudioBinding.providerAudiobookshelf,
  serverConfigId: 'srv',
  itemId: 'item_1',
  episodeId: episodeId,
  tracks: _tracks,
  createdAt: 0,
  updatedAt: updatedAt,
  localProgressAt: localProgressAt,
  serverProgressAt: serverProgressAt,
  progressSyncedAt: progressSyncedAt,
);

/// 假播放器：测试直接改位置 / 播放状态，再触发监听。
class _FakeHost {
  bool playing = false;
  int fileIndex = 0;
  int positionMs = 0;
  final List<VoidCallback> listeners = <VoidCallback>[];
  final List<(int, int)> restores = <(int, int)>[];

  /// 模拟服务器记的时长比本机实际解码出来的长：restoreTo 越界抛错。
  bool restoreThrows = false;

  /// 非空 = 续播跳转要等它（可以用错误完成）。
  Completer<void>? restoreGate;

  RemotePlaybackHost get host => RemotePlaybackHost(
    isPlaying: () => playing,
    filePosition: () => BestKnownPositionMs(positionMs, fileIndex: fileIndex),
    restoreTo: (int i, int ms) async {
      if (restoreThrows) throw RangeError.range(ms, 0, 1);
      await restoreGate?.future;
      restores.add((i, ms));
      fileIndex = i;
      positionMs = ms;
    },
    addListener: listeners.add,
    removeListener: listeners.remove,
  );

  void notify() {
    for (final VoidCallback l in List<VoidCallback>.of(listeners)) {
      l();
    }
  }
}

class _Call {
  _Call(this.method, this.path, this.body);
  final String method;
  final String path;
  final Map<String, Object?> body;
}

/// 记录请求的假服务器；[playSession] / [syncStatus] 可按用例改。
class _FakeServer {
  final List<_Call> calls = <_Call>[];
  double serverPosition = 0;
  int syncStatus = 200;
  bool startPlayFails = false;
  bool patchFails = false;

  /// 非空 = 服务器上有这条进度记录（GET /me/progress 应答它）。
  Map<String, Object?>? storedProgress;

  /// 非空 = 服务器的时钟（与本机时钟无关）：会话同步 / 关闭 / 直接写进度成功时，
  /// 像真服务器一样把这条进度记录改成推上来的位置、`lastUpdate` 取服务器此刻。
  int Function()? serverNow;

  /// 断网：任何请求都失败。
  bool offline = false;

  void _record(Map<String, Object?> body) {
    final int Function()? now = serverNow;
    if (now == null) return;
    storedProgress = <String, Object?>{
      'currentTime': body['currentTime'],
      'duration': body['duration'],
      'lastUpdate': now(),
    };
  }

  /// 非空 = 读进度 / 会话同步要等它放行（模拟请求在途）。
  Completer<void>? progressGate;
  Completer<void>? syncGate;

  /// 非空 = 开会话要等它放行。
  Completer<void>? playGate;

  /// 关掉的会话之后再同步回 404（真服务器的行为）。
  bool closedSessionsGone = false;

  List<_Call> to(String suffix) =>
      calls.where((c) => c.path.endsWith(suffix)).toList();

  Future<http.Response> handle(http.Request request) async {
    if (offline) return http.Response('offline', 503);
    Map<String, Object?> body = const <String, Object?>{};
    if (request.body.isNotEmpty) {
      body = jsonDecode(request.body) as Map<String, Object?>;
    }
    // 读进度（GET）单独应答：这里没有「服务器进度记录」，续播退回会话给的位置。
    if (request.method == 'GET' && request.url.path.contains('/me/progress/')) {
      await progressGate?.future;
      final Map<String, Object?>? stored = storedProgress;
      if (stored == null) return http.Response('not found', 404);
      return http.Response(
        jsonEncode(stored),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
    calls.add(_Call(request.method, request.url.path, body));
    if (request.url.path.contains('/play')) {
      await playGate?.future;
      if (startPlayFails) return http.Response('down', 503);
      return http.Response(
        jsonEncode(<String, Object?>{
          'id': 'sess_1',
          'libraryItemId': 'item_1',
          'duration': 300,
          'currentTime': serverPosition,
          'audioTracks': <Object?>[
            <String, Object?>{'ino': '10', 'duration': 100, 'startOffset': 0},
            <String, Object?>{'ino': '11', 'duration': 200, 'startOffset': 100},
          ],
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
    if (request.url.path.contains('/session/')) {
      if (request.url.path.endsWith('/sync')) {
        await syncGate?.future;
        if (closedSessionsGone && to('/close').isNotEmpty) {
          return http.Response('gone', 404);
        }
      }
      if (syncStatus == 200) _record(body);
      return http.Response(syncStatus == 200 ? 'OK' : 'x', syncStatus);
    }
    if (request.url.path.contains('/me/progress/')) {
      if (patchFails) return http.Response('x', 500);
      _record(body);
      return http.Response('OK', 200);
    }
    return http.Response('not found', 404);
  }
}

AudiobookshelfApi _api(_FakeServer server) => AudiobookshelfApi(
  serverUrl: Uri.parse('https://abs.example.com'),
  providerId: 'abs-test',
  tokens: const AudiobookshelfTokens(accessToken: 'a'),
  client: MockClient(server.handle),
);

void main() {
  late _FakeServer server;
  late _FakeHost player;
  late DateTime clock;
  late List<String> errors;
  late AudiobookshelfProgressSync sync;
  VoidCallback? tick;

  AudiobookshelfProgressSync build({
    String? episodeId,
    RemoteAudioBinding? binding,
    AudiobookshelfApi? api,
  }) => AudiobookshelfProgressSync(
    api: api ?? _api(server),
    binding: binding ?? _binding(episodeId: episodeId),
    deviceId: () async => 'dev-1',
    now: () => clock,
    timerFactory: (Duration interval, void Function() onTick) {
      tick = onTick;
      return Timer(const Duration(days: 1), () {});
    },
    onError: (String what, Object e) => errors.add(what),
  );

  setUp(() {
    server = _FakeServer();
    player = _FakeHost();
    clock = DateTime(2026, 1, 1, 12);
    errors = <String>[];
    tick = null;
    sync = build();
  });

  tearDown(() async => sync.close());

  void advance(int seconds) => clock = clock.add(Duration(seconds: seconds));

  test('定时同步还在路上时暂停：暂停那一刻的位置紧接着补发，不等下一次定时', () async {
    await sync.attach(player.host);
    player.playing = true;
    player.notify();
    advance(30);
    player.positionMs = 30000;
    server.syncGate = Completer<void>();
    tick!();
    await pumpEventQueue();
    expect(server.to('/sync'), hasLength(1));

    // 请求在途：再听 10 秒后暂停。
    advance(10);
    player.positionMs = 40000;
    tick!();
    player.playing = false;
    player.notify();
    server.syncGate!.complete();
    server.syncGate = null;
    await pumpEventQueue();
    expect(server.to('/sync'), hasLength(2));
    expect(server.to('/sync').last.body['currentTime'], 40);
    expect(server.to('/sync').last.body['timeListened'], 10);
  });

  test('关书后才失败的旧同步（会话已被关掉 → 404）不再直接写旧位置', () {
    fakeAsync((FakeAsync async) {
      server.closedSessionsGone = true;
      unawaited(sync.attach(player.host));
      async.flushMicrotasks();
      player.playing = true;
      player.notify();
      advance(30);
      player.positionMs = 30000;
      final Completer<void> hung = server.syncGate = Completer<void>();
      tick!();
      async.flushMicrotasks();

      player.positionMs = 60000;
      unawaited(sync.close());
      async.elapse(const Duration(seconds: 9));
      expect(server.to('/close').single.body['currentTime'], 60);

      hung.complete();
      async.flushMicrotasks();
      expect(
        server.calls.where((_Call c) => c.path.contains('/me/progress/')),
        isEmpty,
        reason: '30 秒是旧位置，会盖掉关书时写的 60 秒',
      );
    });
  });

  group('旧会话被接手：时长交给新会话，旧会话只关不写位置', () {
    /// 关会话的请求（空请求体 = 只关、不写位置）。
    Iterable<_Call> closedOnly() =>
        server.to('/close').where((_Call c) => c.body.isEmpty);
    double reported() => server.calls.fold(
      0,
      (double sum, _Call c) =>
          sum + ((c.body['timeListened'] as num?)?.toDouble() ?? 0),
    );

    void listen(int seconds) {
      player.playing = true;
      player.notify();
      advance(seconds);
      player.positionMs += seconds * 1000;
    }

    test('开会话挂住就关书、又重开听了下去', () async {
      final AudiobookshelfApi api = _api(server);
      final Completer<void> hung = server.playGate = Completer<void>();
      final AudiobookshelfProgressSync old = build(api: api);
      final Future<void> oldAttach = old.attach(player.host);
      await pumpEventQueue();
      listen(20);
      await old.close();

      server
        ..playGate = null
        ..serverPosition = 20;
      final AudiobookshelfProgressSync fresh = build(api: api);
      await fresh.attach(player.host);
      hung.complete();
      await oldAttach;
      await pumpEventQueue();
      expect(closedOnly(), hasLength(1), reason: '旧会话要关掉，不留在服务器上闲置');
      expect(server.to('/close'), hasLength(1));

      listen(10);
      await fresh.close();
      final _Call last = server.to('/close').last;
      expect(last.body['currentTime'], 30);
      expect(reported(), 30, reason: '旧会话的 20 秒随新会话报上去，只算一次');
    });

    for (final bool lands in <bool>[true, false]) {
      test('关书等在途同步时重开，那次同步${lands ? '成功' : '失败'}：时长只算一次', () {
        fakeAsync((FakeAsync async) {
          final AudiobookshelfApi api = _api(server);
          final AudiobookshelfProgressSync old = build(api: api);
          unawaited(old.attach(player.host));
          async.flushMicrotasks();
          listen(30);
          final Completer<void> hung = server.syncGate = Completer<void>();
          tick!();
          async.flushMicrotasks();
          listen(5);
          unawaited(old.close());
          async.flushMicrotasks();

          server.serverPosition = 35;
          final AudiobookshelfProgressSync fresh = build(api: api);
          unawaited(fresh.attach(player.host));
          async.elapse(const Duration(seconds: 9)); // 关书不再等在途同步
          expect(server.to('/close'), isEmpty);

          if (!lands) server.syncStatus = 500;
          server.syncGate = null;
          hung.complete();
          async.flushMicrotasks();
          server.syncStatus = 200;
          expect(closedOnly(), hasLength(1));

          listen(10);
          unawaited(fresh.close());
          async.flushMicrotasks();
          final _Call last = server.to('/close').last;
          expect(last.body['currentTime'], 45);
          expect(last.body['timeListened'], lands ? 15 : 45);
        });
      });
    }

    test('关书已报过时长，旧续播跳转在重开后才失败：不再报第二次', () async {
      final AudiobookshelfApi api = _api(server);
      server.serverPosition = 150;
      final Completer<void> jump = player.restoreGate = Completer<void>();
      final AudiobookshelfProgressSync old = build(api: api);
      final Future<void> oldAttach = old.attach(player.host);
      await pumpEventQueue();
      listen(20);
      await old.close();
      expect(reported(), 20);

      player.restoreGate = null;
      server.serverPosition = 20;
      final AudiobookshelfProgressSync fresh = build(api: api);
      await fresh.attach(player.host);
      jump.completeError(RangeError.range(1, 0, 1));
      await oldAttach;
      await pumpEventQueue();
      listen(10);
      await fresh.close();
      expect(reported(), 30);
    });

    test('关书那次上报失败：时长留给下次打开', () async {
      final AudiobookshelfApi api = _api(server);
      final AudiobookshelfProgressSync old = build(api: api);
      await old.attach(player.host);
      listen(20);
      server.syncStatus = 500;
      await old.close();
      server
        ..syncStatus = 200
        ..serverPosition = 20;
      final AudiobookshelfProgressSync fresh = build(api: api);
      await fresh.attach(player.host);
      listen(10);
      await fresh.close();
      expect(server.to('/close').last.body['timeListened'], 30);
    });

    test('关书没等到在途同步、那次随后成功：时长只算一次', () {
      fakeAsync((FakeAsync async) {
        unawaited(sync.attach(player.host));
        async.flushMicrotasks();
        listen(30);
        final Completer<void> hung = server.syncGate = Completer<void>();
        tick!();
        async.flushMicrotasks();
        listen(5);
        unawaited(sync.close());
        async.elapse(const Duration(seconds: 9));
        hung.complete();
        async.flushMicrotasks();
        expect(server.to('/close'), hasLength(1));
        expect(reported(), 35);
      });
    });

    test('新会话暂停着没动：不为旧会话的时长去推位置，关书时才带上', () async {
      final AudiobookshelfApi api = _api(server);
      final Completer<void> hung = server.playGate = Completer<void>();
      final AudiobookshelfProgressSync old = build(api: api);
      final Future<void> oldAttach = old.attach(player.host);
      await pumpEventQueue();
      listen(20);
      await old.close();
      player.playing = false;
      server.playGate = null;
      server.serverPosition = 20;
      final AudiobookshelfProgressSync fresh = build(api: api);
      await fresh.attach(player.host);
      tick!(); // 接上来的第一次同步记下起点。
      await pumpEventQueue();
      final int before = server.to('/sync').length;
      hung.complete();
      await oldAttach;
      await pumpEventQueue();
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync'), hasLength(before));
      await fresh.close();
      expect(server.to('/close').last.body['timeListened'], 20);
    });
  });

  group('续播', () {
    test('服务器明显更靠前且没在播 → 跳到那个位置（跨轨换算）', () async {
      server.serverPosition = 150; // 第 2 轨内 50s
      await sync.attach(player.host);
      expect(player.restores, <(int, int)>[(1, 50000)]);
      expect(sync.hasSession, isTrue);
    });

    test('服务器被改回更早的位置（别的设备）→ 也跳过去', () async {
      server.serverPosition = 20;
      player.fileIndex = 1;
      player.positionMs = 30000; // 绝对 130s
      await sync.attach(player.host);
      expect(player.restores, <(int, int)>[(0, 20000)]);
    });

    test('差距在阈值内 → 不跳', () async {
      server.serverPosition = 12;
      player.positionMs = 10000;
      await sync.attach(player.host);
      expect(player.restores, isEmpty);
    });

    test('刚开书就在播 → 窗口内照样按服务器续播', () async {
      server.serverPosition = 250;
      player.playing = true;
      await sync.attach(player.host);
      expect(player.restores, <(int, int)>[(1, 150000)]);
    });

    test('已经听了很久才查到服务器位置 → 不抢用户的播放，不跳', () async {
      server.serverPosition = 250;
      player.playing = true;
      final Future<void> attaching = sync.attach(player.host);
      clock = clock.add(const Duration(minutes: 5));
      await attaching;
      expect(player.restores, isEmpty);
    });

    test('播客单集：会话走 /play/:episodeId', () async {
      await sync.close();
      sync = build(episodeId: 'ep_9');
      await sync.attach(player.host);
      expect(server.to('/play/ep_9'), hasLength(1));
      final Map<String, Object?> body = server.calls.first.body;
      expect((body['deviceInfo'] as Map)['deviceId'], 'dev-1');
    });

    test('locate：边界与越界', () {
      expect(AudiobookshelfProgressSync.locate(_tracks, 0), (
        fileIndex: 0,
        positionMs: 0,
      ));
      expect(AudiobookshelfProgressSync.locate(_tracks, 100), (
        fileIndex: 1,
        positionMs: 0,
      ));
      expect(AudiobookshelfProgressSync.locate(_tracks, 999), (
        fileIndex: 1,
        positionMs: 200000,
      ));
      expect(
        AudiobookshelfProgressSync.locate(const <RemoteAudioTrack>[], 5),
        isNull,
      );
    });
  });

  group('定期与暂停同步', () {
    test('播放中：定时器触发 → 会话同步，位置是全书绝对秒数，时长是增量', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.fileIndex = 1;
      player.positionMs = 20000; // 绝对 120s
      player.notify(); // 开始播放
      advance(30);
      tick!();
      await pumpEventQueue();

      final _Call call = server.to('/sync').single;
      expect(call.path, '/api/session/sess_1/sync');
      expect(call.body['currentTime'], 120);
      expect(call.body['timeListened'], 30);
      expect(call.body['duration'], 300);
    });

    test('时长是自上次同步的增量，不是累计', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(30);
      player.positionMs = 30000;
      tick!();
      await pumpEventQueue();
      advance(30);
      player.positionMs = 60000;
      tick!();
      await pumpEventQueue();

      final List<_Call> syncs = server.to('/sync');
      expect(syncs.map((c) => c.body['timeListened']), <Object?>[30, 30]);
      expect(syncs.map((c) => c.body['currentTime']), <Object?>[30, 60]);
    });

    test('暂停的那一刻立即同步，并带上刚听的时长', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(12);
      player.positionMs = 12000;
      player.playing = false;
      player.notify();
      await pumpEventQueue();

      final _Call call = server.to('/sync').single;
      expect(call.body['timeListened'], 12);
      expect(call.body['currentTime'], 12);
    });

    test('没在听、位置也没动 → 不发无意义的请求', () async {
      await sync.attach(player.host);
      player.positionMs = 5000;
      advance(30);
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync'), hasLength(1), reason: '第一次：位置从未同步过');
      advance(30);
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync'), hasLength(1), reason: '没动就不再发');
    });
  });

  group('故障退路', () {
    test('开不了会话（离线）→ 直接写进度，不抛', () async {
      server.startPlayFails = true;
      await sync.attach(player.host);
      expect(sync.hasSession, isFalse);
      expect(errors, <String>['startPlay']);

      player.positionMs = 40000;
      advance(30);
      tick!();
      await pumpEventQueue();
      final _Call patch = server.to('/me/progress/item_1').single;
      expect(patch.method, 'PATCH');
      expect(patch.body['currentTime'], 40);
      expect(patch.body['duration'], 300);
    });

    test('会话被服务器清掉（404）→ 本次改用直接写进度，之后都走它', () async {
      await sync.attach(player.host);
      server.syncStatus = 404;
      player.positionMs = 30000;
      advance(30);
      tick!();
      await pumpEventQueue();
      expect(sync.hasSession, isFalse);
      expect(server.to('/me/progress/item_1'), hasLength(1));

      player.positionMs = 60000;
      advance(30);
      tick!();
      await pumpEventQueue();
      expect(server.to('/me/progress/item_1'), hasLength(2));
      expect(server.to('/sync'), hasLength(1), reason: '不再撞已失效的会话');
    });

    test('同步失败不外溢，且同一串连续失败只报一次', () async {
      await sync.attach(player.host);
      server.syncStatus = 500;
      for (int i = 1; i <= 3; i++) {
        player.positionMs = i * 10000;
        advance(30);
        tick!();
        await pumpEventQueue();
      }
      expect(errors, <String>['sync']);
    });

    test('失败的那段时长不丢：下次成功时一并带上', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      server.syncStatus = 500;
      advance(30);
      player.positionMs = 30000;
      tick!();
      await pumpEventQueue();
      server.syncStatus = 200;
      advance(30);
      player.positionMs = 60000;
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync').last.body['timeListened'], 60);
    });
  });

  group('离线听过的位置', () {
    test('同步发不出去也记下本机写入时间；没听过的挂机不记', () async {
      final List<int> stamps = <int>[];
      final AudiobookshelfProgressSync s = AudiobookshelfProgressSync(
        api: _api(server),
        binding: _binding(),
        deviceId: () async => 'dev-1',
        now: () => clock,
        timerFactory: (Duration interval, void Function() onTick) {
          tick = onTick;
          return Timer(const Duration(days: 1), () {});
        },
        onError: (String what, Object e) => errors.add(what),
        onPushed: (int ms) async => stamps.add(ms),
      );
      addTearDown(s.close);
      server.startPlayFails = true;
      server.patchFails = true;
      await s.attach(player.host);

      // 暂停挂机：不算本机写过。
      advance(30);
      tick!();
      await pumpEventQueue();
      expect(stamps, isEmpty);

      // 离线听了一段：写失败，但时间戳照记。
      player.playing = true;
      player.notify();
      advance(30);
      player.positionMs = 30000;
      tick!();
      await pumpEventQueue();
      expect(errors, contains('startPlay'));
      expect(stamps, <int>[clock.millisecondsSinceEpoch]);
    });
  });

  group('结束', () {
    test('close：写最后位置并关会话，之后不再同步', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(8);
      player.positionMs = 8000;
      await sync.close();

      final _Call close = server.to('/close').single;
      expect(close.path, '/api/session/sess_1/close');
      expect(close.body['currentTime'], 8);
      expect(close.body['timeListened'], 8);
      expect(sync.hasSession, isFalse);

      advance(60);
      player.notify();
      await pumpEventQueue();
      expect(server.to('/sync'), isEmpty);
    });

    test('close 幂等，且没会话时退回直接写进度', () async {
      server.startPlayFails = true;
      await sync.attach(player.host);
      player.positionMs = 7000;
      await sync.close();
      await sync.close();
      expect(server.to('/me/progress/item_1'), hasLength(1));
      expect(server.to('/close'), isEmpty);
    });

    test('开会话途中就 close：补关刚开出来的服务器会话，不留孤儿', () async {
      final Completer<void> gate = Completer<void>();
      final AudiobookshelfApi api = AudiobookshelfApi(
        serverUrl: Uri.parse('https://abs.example.com'),
        providerId: 'abs-test',
        tokens: const AudiobookshelfTokens(accessToken: 'a'),
        client: MockClient((http.Request r) async {
          if (r.url.path.contains('/play')) await gate.future;
          return server.handle(r);
        }),
      );
      final AudiobookshelfProgressSync slow = AudiobookshelfProgressSync(
        api: api,
        binding: _binding(),
        deviceId: () async => 'dev-1',
        timerFactory: (_, __) => Timer(const Duration(days: 1), () {}),
      );
      final Future<void> attaching = slow.attach(player.host);
      await pumpEventQueue();
      await slow.close();
      gate.complete();
      await attaching;
      await pumpEventQueue();
      expect(server.to('/close'), hasLength(1), reason: '这个会话没人认领，要补关');
      expect(slow.hasSession, isFalse);
    });

    test('开会话途中就 close：补关带关书那一刻的位置，且不先拿旧位置 PATCH', () async {
      final Completer<void> gate = Completer<void>();
      final AudiobookshelfApi api = AudiobookshelfApi(
        serverUrl: Uri.parse('https://abs.example.com'),
        providerId: 'abs-test',
        tokens: const AudiobookshelfTokens(accessToken: 'a'),
        client: MockClient((http.Request r) async {
          if (r.url.path.contains('/play')) await gate.future;
          return server.handle(r);
        }),
      );
      server.serverPosition = 10;
      final AudiobookshelfProgressSync slow = AudiobookshelfProgressSync(
        api: api,
        binding: _binding(),
        deviceId: () async => 'dev-1',
        timerFactory: (_, __) => Timer(const Duration(days: 1), () {}),
      );
      final Future<void> attaching = slow.attach(player.host);
      await pumpEventQueue();
      player.fileIndex = 1;
      player.positionMs = 42000; // 全书 142s
      await slow.close();
      expect(server.calls.where((c) => c.method == 'PATCH'), isEmpty);
      gate.complete();
      await attaching;
      await pumpEventQueue();
      final _Call close = server.to('/close').single;
      expect(close.body['currentTime'], 142, reason: '不能用会话里服务器的旧位置 10');
    });
  });

  group('续播判定期间的竞态', () {
    test('重切字幕刷新了 updatedAt：不算本机后听的，照样按服务器新进度续播', () async {
      // 绑定刚因重切字幕被改过（updatedAt = 现在），但本机从没写过进度。
      sync = build(binding: _binding(updatedAt: clock.millisecondsSinceEpoch));
      server.storedProgress = <String, Object?>{
        'currentTime': 150,
        'duration': 300,
        'lastUpdate': clock
            .subtract(const Duration(hours: 1))
            .millisecondsSinceEpoch,
      };
      await sync.attach(player.host);
      expect(player.restores, <(int, int)>[(1, 50000)]);
    });

    test('本机开书前确实后听过（localProgressAt 新于服务器很多）→ 不跳', () async {
      sync = build(
        binding: _binding(localProgressAt: clock.millisecondsSinceEpoch),
      );
      server.storedProgress = <String, Object?>{
        'currentTime': 150,
        'duration': 300,
        'lastUpdate': clock
            .subtract(const Duration(hours: 1))
            .millisecondsSinceEpoch,
      };
      await sync.attach(player.host);
      expect(player.restores, isEmpty);
    });

    test('读服务器进度途中暂停：不推旧位置，判定完照样跳到服务器位置', () async {
      server.progressGate = Completer<void>();
      server.storedProgress = <String, Object?>{
        'currentTime': 150,
        'duration': 300,
        'lastUpdate': clock.millisecondsSinceEpoch,
      };
      final Future<void> attaching = sync.attach(player.host);
      await pumpEventQueue();
      player.playing = true;
      player.notify();
      advance(3);
      player.positionMs = 3000;
      player.playing = false;
      player.notify(); // 暂停：平时会立即同步
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync'), isEmpty);
      expect(server.calls.where((c) => c.method == 'PATCH'), isEmpty);
      server.progressGate!.complete();
      await attaching;
      expect(player.restores, <(int, int)>[(1, 50000)]);
    });

    test('暂停后再播的复查：跳转失败只记日志，不成未处理异常', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(10);
      player.positionMs = 10000;
      player.playing = false;
      player.notify(); // 暂停同步 → 记下本机位置 10s
      await pumpEventQueue();
      server.storedProgress = <String, Object?>{
        'currentTime': 250,
        'duration': 300,
        'lastUpdate': clock.millisecondsSinceEpoch,
      };
      player.restoreThrows = true;
      advance(120);
      player.playing = true;
      player.notify(); // 暂停够久 → 复查服务器
      await pumpEventQueue();
      expect(errors, contains('recheck'));
    });
  });

  group('时钟偏差：两边各用各的时钟判断谁动过', () {
    // 落库的三个进度时刻（模拟 remote_audio_bindings 那一行）。
    int? localAt;
    int? serverAt;
    int? syncedAt;

    setUp(() {
      localAt = null;
      serverAt = null;
      syncedAt = null;
    });

    AudiobookshelfProgressSync open() => AudiobookshelfProgressSync(
      api: _api(server),
      binding: _binding(
        localProgressAt: localAt,
        serverProgressAt: serverAt,
        progressSyncedAt: syncedAt,
      ),
      deviceId: () async => 'dev-1',
      now: () => clock,
      timerFactory: (Duration interval, void Function() onTick) {
        tick = onTick;
        return Timer(const Duration(days: 1), () {});
      },
      onError: (String what, Object e) => errors.add(what),
      onPushed: (int ms) async => localAt = ms,
      onSynced: (int server, int local) async {
        serverAt = server;
        syncedAt = local;
      },
    );

    /// 本机从当前位置往后听 [seconds] 秒再暂停：暂停那一刻立即同步。
    Future<void> listen(int seconds) async {
      player.playing = true;
      player.notify();
      advance(seconds);
      player.positionMs += seconds * 1000;
      player.playing = false;
      player.notify();
      await pumpEventQueue();
    }

    test('推送成功后读回服务器那条：记下服务器时钟的 lastUpdate 与本机采样时刻', () async {
      server.serverNow = () =>
          clock.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch;
      final AudiobookshelfProgressSync s = open();
      await s.attach(player.host);
      await listen(30);
      expect(server.storedProgress!['currentTime'], 30);
      expect(serverAt, server.serverNow!(), reason: '基线是服务器时钟，不是本机时钟');
      expect(syncedAt, clock.millisecondsSinceEpoch);
      expect(localAt, syncedAt, reason: '推上去的就是这次采样，本机没有未推的进度');
      await s.close();
    });

    test('推送与读回之间别的设备又写了：位置对不上，不当基线', () async {
      server.serverNow = () => clock.millisecondsSinceEpoch;
      final AudiobookshelfProgressSync s = AudiobookshelfProgressSync(
        api: AudiobookshelfApi(
          serverUrl: Uri.parse('https://abs.example.com'),
          providerId: 'abs-test',
          tokens: const AudiobookshelfTokens(accessToken: 'a'),
          client: MockClient((http.Request r) async {
            final http.Response response = await server.handle(r);
            if (r.url.path.endsWith('/sync')) {
              // 我们刚推完，别的设备紧接着写了 200s。
              server.storedProgress = <String, Object?>{
                'currentTime': 200,
                'duration': 300,
                'lastUpdate': clock.millisecondsSinceEpoch + 1,
              };
            }
            return response;
          }),
        ),
        binding: _binding(),
        deviceId: () async => 'dev-1',
        now: () => clock,
        timerFactory: (Duration interval, void Function() onTick) {
          tick = onTick;
          return Timer(const Duration(days: 1), () {});
        },
        onSynced: (int server, int local) async {
          serverAt = server;
          syncedAt = local;
        },
      );
      await s.attach(player.host);
      await listen(30);
      expect(server.to('/sync'), hasLength(1));
      expect(serverAt, isNull);
      expect(syncedAt, isNull);
      await s.close();
    });

    test('本机时钟快 10 分钟：别的设备刚写的新进度照样跳过去', () async {
      // 服务器时钟 = 本机时钟 - 10 分钟。
      server.serverNow = () =>
          clock.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch;
      final AudiobookshelfProgressSync first = open();
      await first.attach(player.host);
      await listen(30);
      await first.close();
      expect(serverAt, isNotNull);

      // 一分钟后另一台设备听到了 150s。
      advance(60);
      server.storedProgress = <String, Object?>{
        'currentTime': 150,
        'duration': 300,
        'lastUpdate': server.serverNow!(),
      };
      // 旧判定（跨时钟比）会把它当成「比本机最后一次写入旧 5 分钟以上」而忽略：
      expect(
        (server.storedProgress!['lastUpdate']! as int) <
            localAt! - kAudiobookshelfClockSkewTolerance.inMilliseconds,
        isTrue,
      );

      advance(60);
      player.restores.clear();
      final AudiobookshelfProgressSync second = open();
      await second.attach(player.host);
      expect(player.restores, <(int, int)>[(1, 50000)]);
      await second.close();
    });

    test('本机时钟慢 10 分钟：离线听过的进度不被服务器上自己的旧记录盖掉', () async {
      // 服务器时钟 = 本机时钟 + 10 分钟。
      server.serverNow = () =>
          clock.add(const Duration(minutes: 10)).millisecondsSinceEpoch;
      final AudiobookshelfProgressSync first = open();
      await first.attach(player.host);
      await listen(30);
      await first.close();
      final int baseline = serverAt!;

      // 断网听了一分钟：只记得下本机写入时间。
      advance(60);
      server.offline = true;
      final AudiobookshelfProgressSync offline = open();
      await offline.attach(player.host);
      await listen(60);
      await offline.close();
      expect(player.positionMs, 90000);
      expect(localAt! > syncedAt!, isTrue, reason: '本机有没推上去的进度');
      expect(serverAt, baseline);

      // 回到网上再开书：服务器上还是自己 30s 那条。
      advance(60);
      server.offline = false;
      expect(server.storedProgress!['currentTime'], 30);
      // 旧判定（服务器 lastUpdate 不比本机写入旧 5 分钟以上 → 以服务器为准）会跳回 30s：
      expect(
        (server.storedProgress!['lastUpdate']! as int) <
            localAt! - kAudiobookshelfClockSkewTolerance.inMilliseconds,
        isFalse,
      );
      player.restores.clear();
      final AudiobookshelfProgressSync back = open();
      await back.attach(player.host);
      expect(player.restores, isEmpty);
      await back.close();
      expect(server.storedProgress!['currentTime'], 90, reason: '关书时把本机位置推上去');
    });

    test('两边都动过（冲突）：退回按时刻比的既有规则', () async {
      // 上次对齐后本机又听过（localAt > syncedAt），服务器也被写过（lastUpdate > 基线）。
      syncedAt = clock
          .subtract(const Duration(hours: 2))
          .millisecondsSinceEpoch;
      serverAt = clock
          .subtract(const Duration(hours: 2))
          .millisecondsSinceEpoch;
      localAt = clock.millisecondsSinceEpoch;
      server.storedProgress = <String, Object?>{
        'currentTime': 150,
        'duration': 300,
        'lastUpdate': clock
            .subtract(const Duration(hours: 1))
            .millisecondsSinceEpoch,
      };
      final AudiobookshelfProgressSync s = open();
      await s.attach(player.host);
      expect(player.restores, isEmpty, reason: '服务器那条比本机写入旧得多');
      await s.close();
    });
  });

  group('收听时长记账', () {
    test('同步在途期间新攒的时长不被清掉，下次带上', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(30);
      player.positionMs = 30000;
      server.syncGate = Completer<void>();
      tick!(); // 发出 30s，在途
      await pumpEventQueue();
      advance(10);
      player.positionMs = 40000;
      player.playing = false;
      player.notify(); // 在途期间又听了 10s 才暂停
      server.syncGate!.complete();
      server.syncGate = null;
      await pumpEventQueue();
      tick!();
      await pumpEventQueue();
      expect(server.to('/sync').map((c) => c.body['timeListened']), <Object?>[
        30,
        10,
      ]);
    });

    test('close 等在途同步落定，同一段时长不算两次', () async {
      await sync.attach(player.host);
      player.playing = true;
      player.notify();
      advance(30);
      player.positionMs = 30000;
      server.syncGate = Completer<void>();
      tick!();
      await pumpEventQueue();
      final Future<void> closing = sync.close();
      await pumpEventQueue();
      server.syncGate!.complete();
      await closing;
      expect(server.to('/sync').single.body['timeListened'], 30);
      expect(server.to('/close').single.body['timeListened'], 0);
    });
  });
}
