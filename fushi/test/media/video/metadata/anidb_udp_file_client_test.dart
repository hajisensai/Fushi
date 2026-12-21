import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';

const String _hash = '0123456789abcdef0123456789abcdef';
const AnidbUdpConfig _config = AnidbUdpConfig(
  username: 'test_user',
  password: 'a&b+=日本語',
  apiKey: 'udp-key',
  clientName: 'testclient',
  clientVersion: 1,
);
const String _salt = 's4lt';
// fid|aid|eid|other eps|deprecated|state|romaji|kanji|english|epno|ep|ep romaji|ep kanji
const String _file =
    '100|200|300|||0|TV Series|Romaji|日本語|English|S01|Special|Tokubetsu|特別';

/// In-memory transport. ENCRYPT handshakes are answered here (209 + [_salt])
/// and kept out of [packets] so tests read the business traffic only;
/// [encrypts] / [encryptedPackets] record the handshake and whether each
/// business packet went out under a session cipher.
class _Fake implements AnidbUdpTransport {
  _Fake(this.respond, {this.encryptReply});
  final String Function(String packet, String tag) respond;
  final String Function(String tag)? encryptReply;
  final List<String> packets = [];
  final List<String> encrypts = [];
  final List<bool> encryptedPackets = [];
  bool closed = false;
  @override
  AnidbUdpCipher? cipher;
  @override
  void cancelPending() {}
  @override
  Future<void> send(String packet) async {
    packets.add(packet);
    encryptedPackets.add(cipher != null);
  }

  @override
  Future<String> exchange(String packet, String tag, Duration timeout) async {
    if (packet.startsWith('ENCRYPT ')) {
      encrypts.add(packet);
      expect(cipher, isNull, reason: 'ENCRYPT itself goes out in plaintext');
      return encryptReply?.call(tag) ?? '$tag 209 $_salt ENCRYPTION ENABLED';
    }
    packets.add(packet);
    encryptedPackets.add(cipher != null);
    return respond(packet, tag);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// Fixture-side sender: `send` returning 0 is would-block (routine on Windows),
/// so wait for [RawSocketEvent.write] and resend, keeping datagram order.
class _FixtureSender {
  _FixtureSender(this.socket);
  final RawDatagramSocket socket;
  Completer<void>? _writable;
  Future<void> _tail = Future<void>.value();

  /// Returns true when [event] was a write event consumed by this sender.
  bool onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.write) return false;
    final Completer<void>? writable = _writable;
    _writable = null;
    writable?.complete();
    return true;
  }

  void send(List<int> bytes, InternetAddress address, int port) {
    _tail = _tail.then((_) async {
      while (true) {
        final int sent = socket.send(bytes, address, port);
        if (sent != 0) {
          expect(sent, bytes.length, reason: 'UDP send is all-or-nothing');
          return;
        }
        final Completer<void> writable = _writable ??= Completer<void>();
        socket.writeEventsEnabled = true;
        await writable.future;
      }
    });
  }

  Future<void> get flushed => _tail;
}

/// Delegates to a real loopback socket but reports would-block (0) for the
/// first [blockedSends] sends, like Windows does when the send buffer is full.
class _WouldBlockSocket extends Stream<RawSocketEvent>
    implements RawDatagramSocket {
  _WouldBlockSocket(this.inner, {required this.blockedSends});
  final RawDatagramSocket inner;
  int blockedSends;
  int sendCalls = 0;
  int writeEventsSinceBlock = 0;
  final List<int> writeEventsBeforeEachSend = [];

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    _onData = onData;
    return inner.listen(
      _deliver,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  void Function(RawSocketEvent)? _onData;
  bool _simulatedBlock = false;

  void _deliver(RawSocketEvent event) {
    if (event == RawSocketEvent.write) writeEventsSinceBlock++;
    _onData?.call(event);
  }

  @override
  int send(List<int> buffer, InternetAddress address, int port) {
    sendCalls++;
    writeEventsBeforeEachSend.add(writeEventsSinceBlock);
    if (blockedSends > 0) {
      blockedSends--;
      _simulatedBlock = true;
      writeEventsSinceBlock = 0;
      return 0;
    }
    return inner.send(buffer, address, port);
  }

  @override
  Datagram? receive() => inner.receive();

  @override
  bool get writeEventsEnabled => inner.writeEventsEnabled;

  @override
  set writeEventsEnabled(bool value) {
    // 模拟的阻塞没有发生系统调用，内核并未经历不可写到可写的转换。
    // 在调用方显式订阅后给它对应的一次可写事件；真正的 send 仍走系统事件。
    if (_simulatedBlock && value) {
      _simulatedBlock = false;
      scheduleMicrotask(() => _deliver(RawSocketEvent.write));
    } else {
      inner.writeEventsEnabled = value;
    }
  }

  @override
  bool get readEventsEnabled => inner.readEventsEnabled;

  @override
  set readEventsEnabled(bool value) => inner.readEventsEnabled = value;

  @override
  int get port => inner.port;

  @override
  InternetAddress get address => inner.address;

  @override
  void close() => inner.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _normal(String packet, String tag) {
  if (packet.startsWith('ENCRYPT ')) {
    return '$tag 209 $_salt ENCRYPTION ENABLED';
  }
  if (packet.startsWith('AUTH ')) return '$tag 200 Ab12 LOGIN ACCEPTED';
  if (packet.startsWith('LOGOUT ')) return '$tag 203 LOGGED OUT';
  return '$tag 220 FILE\n$_file';
}

void main() {
  test('configuration is checked before creating a socket', () async {
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: const AnidbUdpConfig(
        username: '',
        password: '',
        apiKey: '',
        clientName: '',
        clientVersion: 0,
      ),
      transportFactory: (_) async => throw StateError('must not connect'),
    );
    await expectLater(
      client.lookup(size: 123, ed2k: _hash),
      throwsA(
        isA<AnidbUdpException>().having(
          (e) => e.reason,
          'reason',
          AnidbUdpFailure.unavailable,
        ),
      ),
    );
    await client.close();
  });

  test(
    'AUTH uses official HTML entities and FILE mask has exact ordered fields',
    () async {
      final _Fake fake = _Fake(_normal);
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      final AnidbFileIdentity? match = await client.lookup(
        size: 123,
        ed2k: _hash.toUpperCase(),
      );
      expect(fake.packets[0], contains('pass=a&amp;b+=日本語&protover=3'));
      expect(fake.packets[0], contains('enc=UTF-8&comp=0'));
      expect(
        fake.packets[1],
        contains(
          'FILE size=123&ed2k=$_hash&fmask=6700000000&amask=10e0f000&s=Ab12',
        ),
      );
      expect(match?.fileId, 100);
      expect(match?.animeId, 200);
      expect(match?.episodeId, 300);
      expect(match?.episodeNumber, 'S01');
      expect(match?.kanjiTitle, '日本語');
      expect(match?.episodeKanjiTitle, '特別');
      expect(await client.lookup(size: 123, ed2k: _hash), same(match));
      expect(fake.packets.length, 2);
      await client.close();
      expect(fake.packets.last, startsWith('LOGOUT s=Ab12'));
      expect(fake.closed, true);
    },
  );

  test('concurrent lookups share AUTH and cache the same hash', () async {
    final _Fake fake = _Fake(_normal);
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
    );
    await Future.wait([
      client.lookup(size: 123, ed2k: _hash),
      client.lookup(size: 123, ed2k: _hash),
    ]);
    expect(fake.packets.length, 2);
    await client.close();
  });

  test('320 is a cached miss, not an anime identity', () async {
    final _Fake fake = _Fake(
      (packet, tag) => packet.startsWith('FILE ')
          ? '$tag 320 NO SUCH FILE'
          : _normal(packet, tag),
    );
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
    );
    expect(await client.lookup(size: 123, ed2k: _hash), null);
    expect(await client.lookup(size: 123, ed2k: _hash), null);
    expect(fake.packets.length, 2);
    await client.close();
  });

  test(
    '201 records the client update notification and accepts tagged data',
    () async {
      final _Fake fake = _Fake(
        (packet, tag) => packet.startsWith('AUTH ')
            ? '$tag 201 Ab12 LOGIN ACCEPTED - NEW VERSION AVAILABLE'
            : packet.startsWith('FILE ')
            ? '$tag 220 FILE\n$tag $_file|future-field'
            : _normal(packet, tag),
      );
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      expect((await client.lookup(size: 123, ed2k: _hash))?.fileId, 100);
      expect(client.clientUpdateAvailable, true);
      await client.close();
    },
  );

  // BUG-2586：客户端与协调器同寿命，AniDB 虚拟连接 35 分钟无数据即失效——下一批
  // 第一条 FILE 落在死会话上会回 506，之前直接报「会话失败」把整个文件判成识别
  // 失败。要求：清会话、重新 AUTH、同一条 FILE 重发一次；第二次仍拒才抛。
  // 505 ILLEGAL INPUT OR ACCESS DENIED 按 Shoko 当会话无效处理（重登重发一次）。
  for (final int expired in [501, 505, 506]) {
    test(
      '$expired on FILE re-authenticates once and resends the same FILE',
      () async {
        int auths = 0;
        int files = 0;
        final _Fake fake = _Fake((packet, tag) {
          if (packet.startsWith('AUTH ')) {
            auths++;
            return '$tag 200 Sess$auths LOGIN ACCEPTED';
          }
          if (packet.startsWith('FILE ')) {
            files++;
            return files == 1
                ? '$tag $expired LOGIN FIRST'
                : _normal(packet, tag);
          }
          return _normal(packet, tag);
        });
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        final AnidbFileIdentity? match = await client.lookup(
          size: 123,
          ed2k: _hash,
        );
        expect(match?.fileId, 100);
        expect(auths, 2);
        expect(files, 2);
        expect(fake.packets[1], contains('&s=Sess1'));
        expect(fake.packets[3], contains('&s=Sess2'), reason: '重发要带新会话');
        await client.close();
        expect(fake.packets.last, startsWith('LOGOUT s=Sess2'));
      },
    );
  }

  test(
    'a second session rejection on FILE is a session failure, not a loop',
    () async {
      int auths = 0;
      final _Fake fake = _Fake((packet, tag) {
        if (packet.startsWith('AUTH ')) {
          auths++;
          return '$tag 200 Sess$auths LOGIN ACCEPTED';
        }
        if (packet.startsWith('FILE ')) return '$tag 506 INVALID SESSION';
        return _normal(packet, tag);
      });
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      await expectLater(
        client.lookup(size: 123, ed2k: _hash),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.session,
          ),
        ),
      );
      expect(auths, 2);
      expect(fake.packets.where((p) => p.startsWith('FILE ')).length, 2);
      await client.close();
    },
  );

  // BUG-2586（对齐 Shoko）：一个丢包不再让整个进程的 AniDB 请求停 30 分钟——
  // 同一 tag 的报文原样重发一次，第二次仍无应答才算超时。
  test(
    'a lost reply is resent once with the same tag before timing out',
    () async {
      int files = 0;
      final _Fake fake = _Fake((packet, tag) {
        if (packet.startsWith('FILE ')) {
          files++;
          if (files == 1) throw TimeoutException('lost');
        }
        return _normal(packet, tag);
      });
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      expect((await client.lookup(size: 123, ed2k: _hash))?.fileId, 100);
      expect(files, 2);
      expect(fake.packets[1], fake.packets[2], reason: '重发必须是同一报文同一 tag');
      await client.close();
    },
  );

  test('two lost replies surface as timeout without a third send', () async {
    int files = 0;
    final _Fake fake = _Fake((packet, tag) {
      if (packet.startsWith('FILE ')) {
        files++;
        throw TimeoutException('lost');
      }
      return _normal(packet, tag);
    });
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
    );
    await expectLater(
      client.lookup(size: 123, ed2k: _hash),
      throwsA(
        isA<AnidbUdpException>().having(
          (e) => e.reason,
          'reason',
          AnidbUdpFailure.timeout,
        ),
      ),
    );
    expect(files, 2);
    await client.close();
  });

  for (final MapEntry<int, AnidbUdpFailure> error in {
    500: AnidbUdpFailure.authentication,
    503: AnidbUdpFailure.clientOutdated,
    504: AnidbUdpFailure.clientBanned,
    506: AnidbUdpFailure.session,
    598: AnidbUdpFailure.session,
    555: AnidbUdpFailure.banned,
    601: AnidbUdpFailure.maintenance,
  }.entries) {
    test(
      '${error.key} is classified without exposing server text or retrying',
      () async {
        final _Fake fake = _Fake(
          (packet, tag) =>
              '${error.key == 601 ? '' : '$tag '}${error.key} secret-echo',
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        await expectLater(
          client.lookup(size: 123, ed2k: _hash),
          throwsA(
            isA<AnidbUdpException>()
                .having((e) => e.reason, 'reason', error.value)
                .having(
                  (e) => e.toString(),
                  'redacted',
                  isNot(contains('secret-echo')),
                ),
          ),
        );
        expect(fake.packets.length, 1);
        await client.close();
      },
    );
  }

  test('idle session is logged out after [idleLogout] and re-authenticated '
      'on the next request (Shoko 5 min idle logout)', () async {
    int auths = 0;
    final _Fake fake = _Fake((packet, tag) {
      if (packet.startsWith('AUTH ')) auths++;
      return _normal(packet, tag);
    });
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
      idleLogout: const Duration(milliseconds: 40),
    );
    expect((await client.lookup(size: 1, ed2k: _hash))?.fileId, 100);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(fake.packets.last, startsWith('LOGOUT s=Ab12'));
    expect((await client.lookup(size: 2, ed2k: _hash))?.fileId, 100);
    expect(auths, 2, reason: '空闲登出后下一条请求重新 AUTH');
    await client.close();
    expect(fake.packets.where((p) => p.startsWith('LOGOUT ')).length, 2);
  });

  for (final String response in [
    'wrong 200 Ab12 LOGIN ACCEPTED',
    'f1 200 a&b LOGIN ACCEPTED',
    'f1 200 LOGIN ACCEPTED',
  ]) {
    test('rejects malformed AUTH $response', () async {
      final _Fake fake = _Fake((_, __) => response);
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      await expectLater(
        client.lookup(size: 123, ed2k: _hash),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.malformedResponse,
          ),
        ),
      );
      await client.close();
    });
  }

  test('FILE rejects truncated or shifted fields', () async {
    final _Fake fake = _Fake(
      (packet, tag) => packet.startsWith('FILE ')
          ? '$tag 220 FILE\n100|200|300|||0|Romaji|Japanese|English|invalid|x|y|z'
          : _normal(packet, tag),
    );
    final AnidbUdpFileClient client = AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
    );
    await expectLater(
      client.lookup(size: 123, ed2k: _hash),
      throwsA(
        isA<AnidbUdpException>().having(
          (e) => e.reason,
          'reason',
          AnidbUdpFailure.malformedResponse,
        ),
      ),
    );
    await client.close();
  });

  test(
    'real UDP verifies tags, cancels receive and hands closing port to next client',
    () async {
      final RawDatagramSocket server = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final RawDatagramSocket reservation = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int localPort = reservation.port;
      reservation.close();
      final List<String> packets = [];
      final List<List<int>> wire = [];
      final List<int> ports = [];
      final Completer<void> logoutSeen = Completer<void>();
      final Completer<void> unansweredFileSeen = Completer<void>();
      final _FixtureSender sender = _FixtureSender(server);
      // AniDB side of the ENCRYPT session: same derivation, real AES (FFI).
      AnidbUdpCipher? session;
      final StreamSubscription<RawSocketEvent> subscription = server.listen((
        event,
      ) {
        if (sender.onEvent(event)) return;
        if (event != RawSocketEvent.read) return;
        while (true) {
          final Datagram? datagram = server.receive();
          if (datagram == null) break;
          wire.add(datagram.data);
          final AnidbUdpCipher? active = session;
          final String packet = active == null
              ? utf8.decode(datagram.data)
              : active.decrypt(datagram.data)!;
          packets.add(packet);
          ports.add(datagram.port);
          if (packet.startsWith('LOGOUT ')) {
            session = null;
            if (!logoutSeen.isCompleted) logoutSeen.complete();
            continue; // No acknowledgement: close must still finish.
          }
          if (packet.startsWith('FILE size=124&')) {
            unansweredFileSeen.complete();
            continue;
          }
          final String tag = RegExp(r'&tag=(\w+)$').firstMatch(packet)![1]!;
          // Stale first, then the current reply: the sender keeps the order.
          sender.send(
            utf8.encode('stale 200 Zzzz LOGIN ACCEPTED'),
            datagram.address,
            datagram.port,
          );
          final String reply = _normal(packet, tag);
          if (packet.startsWith('ENCRYPT ')) {
            // The 209 reply is still plaintext; encryption starts after it.
            sender.send(utf8.encode(reply), datagram.address, datagram.port);
            session = AnidbUdpCipher.derive(_config.apiKey, _salt);
            continue;
          }
          sender.send(
            active == null ? utf8.encode(reply) : active.encrypt(reply),
            datagram.address,
            datagram.port,
          );
        }
      });
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: AnidbUdpConfig(
          username: _config.username,
          password: _config.password,
          apiKey: _config.apiKey,
          clientName: _config.clientName,
          clientVersion: 1,
          host: '127.0.0.1',
          port: server.port,
          localPort: localPort,
        ),
      );
      final AnidbUdpFileClient replacement = AnidbUdpFileClient(
        config: client.config,
      );
      try {
        expect(
          (await client.lookup(size: 123, ed2k: _hash))?.episodeNumber,
          'S01',
        );
        final Future<void> cancelledLookup = expectLater(
          client.lookup(size: 124, ed2k: _hash),
          throwsA(
            isA<AnidbUdpException>().having(
              (e) => e.reason,
              'cancelled',
              AnidbUdpFailure.closed,
            ),
          ),
        );
        await unansweredFileSeen.future;
        final Stopwatch closingTime = Stopwatch()..start();
        final Future<void> closing = client.close();
        // Deliberately start the new coordinator before awaiting old close.
        final Future<AnidbFileIdentity?> nextMatch = replacement.lookup(
          size: 123,
          ed2k: _hash,
        );
        await closing;
        await cancelledLookup;
        expect(closingTime.elapsed, lessThan(const Duration(seconds: 7)));
        await logoutSeen.future.timeout(const Duration(seconds: 1));
        expect((await nextMatch)?.fileId, 100);
        expect(packets.map((p) => p.split(' ').first), [
          'ENCRYPT',
          'AUTH',
          'FILE',
          'FILE',
          'LOGOUT',
          'ENCRYPT',
          'AUTH',
          'FILE',
        ]);
        expect(ports.toSet(), {localPort});
        expect(packets.first, 'ENCRYPT user=test_user&type=1&tag=f1');
        expect(packets[1], contains('日本語'));
        // Only ENCRYPT crosses the wire in plaintext; the password never does.
        final List<int> password = utf8.encode('a&amp;b+=日本語');
        for (int i = 0; i < wire.length; i++) {
          final String asText = latin1.decode(wire[i]);
          expect(
            asText.contains(latin1.decode(password)),
            isFalse,
            reason: 'datagram $i leaks the password',
          );
          if (!packets[i].startsWith('ENCRYPT ')) {
            expect(wire[i].length % 16, 0, reason: 'datagram $i is AES');
          }
        }
        await sender.flushed;
      } finally {
        await client.close();
        await replacement.close();
        server.close();
        await subscription.cancel();
      }
    },
  );

  test('send returning 0 (would-block) waits for writability, then resends '
      'and receives the reply', () async {
    final RawDatagramSocket server = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final _FixtureSender sender = _FixtureSender(server);
    final List<String> received = [];
    final Completer<void> logoutSeen = Completer<void>();
    final StreamSubscription<RawSocketEvent> subscription = server.listen((
      event,
    ) {
      if (sender.onEvent(event)) return;
      if (event != RawSocketEvent.read) return;
      while (true) {
        final Datagram? datagram = server.receive();
        if (datagram == null) break;
        final String packet = utf8.decode(datagram.data);
        received.add(packet);
        if (packet.startsWith('LOGOUT ') && !logoutSeen.isCompleted) {
          logoutSeen.complete();
        }
        final String tag = RegExp(r'&tag=(\w+)$').firstMatch(packet)![1]!;
        sender.send(
          utf8.encode(_normal(packet, tag)),
          datagram.address,
          datagram.port,
        );
      }
    });
    final _WouldBlockSocket socket = _WouldBlockSocket(
      await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
      blockedSends: 2,
    );
    final AnidbUdpTransport transport = AnidbDatagramTransport.forSocket(
      socket,
      InternetAddress.loopbackIPv4,
      server.port,
    );
    try {
      final String reply = await transport.exchange(
        'AUTH user=u&tag=t1',
        't1',
        const Duration(seconds: 5),
      );
      expect(reply, 't1 200 Ab12 LOGIN ACCEPTED');
      expect(received, ['AUTH user=u&tag=t1']);
      expect(socket.sendCalls, 3, reason: 'two would-block sends, one real');
      // Every resend followed a write event, never a blind retry.
      expect(
        socket.writeEventsBeforeEachSend.skip(1),
        everyElement(greaterThanOrEqualTo(1)),
      );

      // Fire-and-forget sends (LOGOUT) take the same would-block path.
      socket.blockedSends = 1;
      await transport.send('LOGOUT s=Ab12&tag=t2');
      expect(socket.sendCalls, 5);
      expect(socket.writeEventsBeforeEachSend.last, greaterThanOrEqualTo(1));
      await logoutSeen.future.timeout(const Duration(seconds: 5));
      expect(received.last, 'LOGOUT s=Ab12&tag=t2');
      await sender.flushed;
    } finally {
      await transport.close();
      server.close();
      await subscription.cancel();
    }
  });

  group('shared rate gate: timeout is not a ban (BUG-2592, Shoko parity)', () {
    int nowMs = 0;
    final List<Duration> slept = <Duration>[];
    setUp(() {
      nowMs = 0;
      slept.clear();
      AnidbUdpFileClient.resetSharedState(
        clockMs: () => nowMs,
        sleep: (Duration d) async {
          slept.add(d);
          nowMs += d.inMilliseconds;
        },
      );
    });
    tearDown(AnidbUdpFileClient.resetSharedState);

    /// [silentFiles] 为 true 时 FILE 全部丢包（AUTH 正常应答）。
    AnidbUdpFileClient gated(_Fake fake) => AnidbUdpFileClient(
      config: _config,
      transportFactory: (_) async => fake,
      sharedRateGate: true,
    );

    /// FILE 丢包（[silent] 为真时）；[allSilent] 时 AUTH 也丢——模拟整条链路
    /// 静默，而不是「AUTH 通、FILE 不通」这种半通状态。
    _Fake silentFiles(
      List<int> files, {
      bool Function()? silent,
      bool allSilent = false,
    }) => _Fake(
      (packet, tag) {
        if (packet.startsWith('FILE ')) files.add(nowMs);
        if (allSilent || packet.startsWith('FILE ')) {
          if (silent?.call() ?? true) throw TimeoutException('lost');
        }
        return _normal(packet, tag);
      },
      // 整条链路静默时 ENCRYPT 握手同样收不到应答。
      encryptReply: allSilent
          ? (tag) {
              if (silent?.call() ?? true) throw TimeoutException('lost');
              return _normal('ENCRYPT ', tag);
            }
          : null,
    );

    test('two silent datagrams fail one file, then back off 30 s instead of '
        'banning for 90 min', () async {
      final List<int> files = <int>[];
      bool silent = true;
      final AnidbUdpFileClient client = gated(
        silentFiles(files, silent: () => silent),
      );
      await expectLater(
        client.lookup(size: 1, ed2k: _hash),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.timeout,
          ),
        ),
      );
      expect(files.length, 2);
      expect(
        AnidbUdpFileClient.sharedBlockRemaining,
        const Duration(seconds: 30),
      );
      // 退避窗口内：不发包，报 backoff 而不是「限流或维护」。
      await expectLater(
        client.lookup(size: 2, ed2k: _hash),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.backoff,
          ),
        ),
      );
      expect(files.length, 2);
      // 30 s 后恢复发送；一旦收到应答，退避计数归零。
      nowMs += 30000;
      silent = false;
      expect((await client.lookup(size: 3, ed2k: _hash))?.fileId, 100);
      expect(AnidbUdpFileClient.sharedBlockRemaining, Duration.zero);
      silent = true;
      await expectLater(
        client.lookup(size: 4, ed2k: _hash),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.timeout,
          ),
        ),
      );
      expect(
        AnidbUdpFileClient.sharedBlockRemaining,
        const Duration(seconds: 30),
        reason: '中间有过应答，退避从 30 s 重新起算',
      );
      await client.close();
    });

    test('consecutive silent rounds double the backoff up to 10 min', () async {
      final List<int> files = <int>[];
      final AnidbUdpFileClient client = gated(
        silentFiles(files, allSilent: true),
      );
      final List<int> expectedSeconds = <int>[30, 60, 120, 240, 480, 600, 600];
      for (final int seconds in expectedSeconds) {
        await expectLater(
          client.lookup(size: seconds, ed2k: _hash),
          throwsA(
            isA<AnidbUdpException>().having(
              (e) => e.reason,
              'reason',
              AnidbUdpFailure.timeout,
            ),
          ),
        );
        expect(
          AnidbUdpFileClient.sharedBlockRemaining,
          Duration(seconds: seconds),
        );
        nowMs += seconds * 1000;
      }
      await client.close();
    });

    test(
      'AUTH that times out twice rebuilds the socket and logs in once more '
      'before backing off (Shoko LoginWithFallbacks/ForceReconnection)',
      () async {
        int connects = 0;
        int auths = 0;
        final List<_Fake> transports = <_Fake>[];
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          sharedRateGate: true,
          transportFactory: (_) async {
            connects++;
            final _Fake fake = _Fake((packet, tag) {
              if (packet.startsWith('AUTH ')) {
                auths++;
                // 第一条 socket 上的 AUTH 全部丢包；重建后正常。
                if (connects == 1) throw TimeoutException('lost');
              }
              return _normal(packet, tag);
            });
            transports.add(fake);
            return fake;
          },
        );
        expect((await client.lookup(size: 1, ed2k: _hash))?.fileId, 100);
        expect(connects, 2, reason: '双超时后重建 socket');
        expect(transports.first.closed, isTrue);
        expect(auths, 3, reason: '旧 socket 两次 + 新 socket 一次');
        expect(
          AnidbUdpFileClient.sharedBlockRemaining,
          Duration.zero,
          reason: '登录第一轮超时不进退避',
        );
        await client.close();
      },
    );

    test('rate limiter: 2 s per packet, 6 s once active for over 10 s, reset '
        'after 120 s idle (Shoko UDPRateLimiter)', () async {
      final AnidbUdpFileClient client = gated(_Fake(_normal));
      // ENCRYPT + AUTH + 7 FILE：前 6 次等待 2 s（活跃 0→12 s），之后 6 s。
      for (int i = 1; i <= 7; i++) {
        await client.lookup(size: i, ed2k: _hash);
      }
      expect(slept.map((Duration d) => d.inMilliseconds).toList(), <int>[
        2000,
        2000,
        2000,
        2000,
        2000,
        2000,
        6000,
        6000,
      ]);
      // 空闲 130 s 后回到短间隔：本包不等，下一包等 2 s。
      slept.clear();
      nowMs += 130000;
      await client.lookup(size: 8, ed2k: _hash);
      await client.lookup(size: 9, ed2k: _hash);
      expect(slept.map((Duration d) => d.inMilliseconds).toList(), <int>[2000]);
      await client.close();
    });

    test('555 bans every client for 90 min; 602 backs off 5 min', () async {
      for (final (int code, AnidbUdpFailure reason, Duration block) in [
        (555, AnidbUdpFailure.banned, const Duration(minutes: 90)),
        (602, AnidbUdpFailure.maintenance, const Duration(minutes: 5)),
      ]) {
        AnidbUdpFileClient.resetSharedState(
          clockMs: () => nowMs,
          sleep: (Duration d) async {},
        );
        final _Fake fake = _Fake(
          (packet, tag) => packet.startsWith('FILE ')
              ? '$tag $code SERVER SAYS'
              : _normal(packet, tag),
        );
        final AnidbUdpFileClient client = gated(fake);
        await expectLater(
          client.lookup(size: 1, ed2k: _hash),
          throwsA(
            isA<AnidbUdpException>().having((e) => e.reason, 'reason', reason),
          ),
        );
        expect(AnidbUdpFileClient.sharedBlockRemaining, block);
        // 另一个客户端（另一个协调器）在窗口内同样不发包。
        final _Fake other = _Fake(_normal);
        final AnidbUdpFileClient replacement = gated(other);
        await expectLater(
          replacement.lookup(size: 2, ed2k: _hash),
          throwsA(
            isA<AnidbUdpException>().having((e) => e.reason, 'reason', reason),
          ),
        );
        expect(other.packets, isEmpty);
        nowMs += block.inMilliseconds;
        expect((await replacement.lookup(size: 2, ed2k: _hash))?.fileId, 100);
        await client.close();
        await replacement.close();
      }
    });
  });

  group('verifyLogin (settings test button, BUG-2581)', () {
    test('sends exactly AUTH then LOGOUT on close, never FILE', () async {
      final _Fake fake = _Fake(_normal);
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      await client.verifyLogin();
      expect(client.clientUpdateAvailable, isFalse);
      await client.close();
      expect(fake.packets.map((p) => p.split(' ').first), ['AUTH', 'LOGOUT']);
      expect(fake.packets.first, contains('user=test_user'));
      expect(fake.packets.first, contains('client=testclient'));
      expect(fake.packets.last, contains('s=Ab12'));
      expect(fake.closed, isTrue);
    });

    test('201 reports a newer client version but still logs in', () async {
      final _Fake fake = _Fake(
        (String packet, String tag) =>
            '$tag 201 Cd34 LOGIN ACCEPTED - NEW VERSION AVAILABLE',
      );
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      await client.verifyLogin();
      expect(client.clientUpdateAvailable, isTrue);
      await client.close();
    });

    test('500 surfaces as authentication and no LOGOUT is sent', () async {
      final _Fake fake = _Fake(
        (String packet, String tag) => '$tag 500 LOGIN FAILED',
      );
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      await expectLater(
        client.verifyLogin(),
        throwsA(
          isA<AnidbUdpException>()
              .having((e) => e.reason, 'reason', AnidbUdpFailure.authentication)
              .having((e) => e.code, 'code', 500),
        ),
      );
      await client.close();
      expect(fake.packets.map((p) => p.split(' ').first), ['AUTH']);
    });

    test('incomplete configuration is rejected before any socket', () async {
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: const AnidbUdpConfig(
          username: 'test_user',
          password: '',
          apiKey: 'udp-key',
          clientName: 'testclient',
          clientVersion: 1,
        ),
        transportFactory: (_) async => throw StateError('must not connect'),
      );
      await expectLater(
        client.verifyLogin(),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.unavailable,
          ),
        ),
      );
      await client.close();
    });
  });

  group(
    'FILE xref columns (Shoko fmask 0x67: other episodes / deprecated / state)',
    () {
      test(
        'a single-episode file has no other episodes and state flags decode',
        () {
          final AnidbFileIdentity identity = AnidbUdpFileClient.parseFileReply(
            '100|200|300|||5|TV Series|Romaji|日本語|English|01|Ep|Ep r|Ep k',
          );
          expect(identity.episodeId, 300);
          expect(identity.otherEpisodes, isEmpty);
          expect(identity.isDeprecated, isFalse);
          expect(identity.crcMatches, isTrue, reason: 'bit 1 = CRCMatch');
          expect(identity.fileVersion, 2, reason: 'bit 4 = IsV2');
          expect(identity.animeType, 'TV Series');
          expect(identity.isMovieType, isFalse);
        },
      );

      test('eid list with percentages → primary + other episodes', () {
        final AnidbFileIdentity identity = AnidbUdpFileClient.parseFileReply(
          "100|200|300,50'301,50|||0|Movie|R|K|E|01|Ep|Ep r|Ep k",
        );
        expect(identity.episodeId, 300);
        expect(identity.otherEpisodes, <AnidbEpisodeShare>[
          const AnidbEpisodeShare(episodeId: 301, percentage: 50),
        ]);
        expect(
          identity.isMovieType,
          isTrue,
          reason: 'amask byte1 bit4 = anime type',
        );
      });

      test('other episodes column in both Shoko formats, deduplicated', () {
        final AnidbFileIdentity format1 = AnidbUdpFileClient.parseFileReply(
          "100|200|300|301'50'302'50||0|OVA|R|K|E|01|Ep|Ep r|Ep k",
        );
        expect(format1.otherEpisodes, <AnidbEpisodeShare>[
          const AnidbEpisodeShare(episodeId: 301, percentage: 50),
          const AnidbEpisodeShare(episodeId: 302, percentage: 50),
        ]);
        final AnidbFileIdentity format2 = AnidbUdpFileClient.parseFileReply(
          "100|200|300'301|301,50'303,100||0|OVA|R|K|E|01|Ep|Ep r|Ep k",
        );
        expect(format2.otherEpisodes, <AnidbEpisodeShare>[
          const AnidbEpisodeShare(episodeId: 301, percentage: 50),
          const AnidbEpisodeShare(episodeId: 303, percentage: 100),
        ], reason: 'eid 列表里的 301 均分 50%，other eps 里同一 eid 不重复');
      });

      test(
        'deprecated flag and CRC error surface, unknown state → null CRC',
        () {
          final AnidbFileIdentity deprecated =
              AnidbUdpFileClient.parseFileReply(
                '100|200|300||1|2|Web|R|K|E|01|Ep|Ep r|Ep k',
              );
          expect(deprecated.isDeprecated, isTrue);
          expect(deprecated.crcMatches, isFalse);
          final AnidbFileIdentity unknown = AnidbUdpFileClient.parseFileReply(
            '100|200|300||0|0||R|K|E|01|Ep|Ep r|Ep k',
          );
          expect(unknown.crcMatches, isNull);
          expect(unknown.fileVersion, 1);
        },
      );

      test(
        'an unparseable other-episodes column does not void the identity',
        () {
          final AnidbFileIdentity identity = AnidbUdpFileClient.parseFileReply(
            '100|200|300|garbage||0|Other|R|K|E|01|Ep|Ep r|Ep k',
          );
          expect(identity.episodeId, 300);
          expect(identity.otherEpisodes, isEmpty);
        },
      );
    },
  );

  group(
    'EPISODE (Shoko `RequestGetEpisode`: air date for episode linking)',
    () {
      // wiki: eid|aid|length|rating|votes|epno|eng|romaji|kanji|aired|type
      const String episode =
          '313835|19079|24|850|12|04|The Calamity|Kajin|禍進|1777075200|1';

      test('240 parses eid/aid/epno and aired as a UTC day', () async {
        final _Fake fake = _Fake(
          (packet, tag) => packet.startsWith('EPISODE ')
              ? '$tag 240 EPISODE\n$episode'
              : _normal(packet, tag),
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        final AnidbEpisodeInfo? info = await client.episode(episodeId: 313835);
        expect(info, isNotNull);
        expect(info!.episodeId, 313835);
        expect(info.animeId, 19079);
        expect(info.episodeNumber, '04');
        expect(info.airedAt, DateTime.utc(2026, 4, 25));
        // 三语集名也留下（一文件多集里「其余集」的标题只有 EPISODE 能给）。
        expect(info.englishTitle, 'The Calamity');
        expect(info.romajiTitle, 'Kajin');
        expect(info.kanjiTitle, '禍進');
        final String request = fake.packets.firstWhere(
          (p) => p.startsWith('EPISODE '),
        );
        expect(request, contains('eid=313835'));
        expect(request, contains('s=Ab12'));
        // 同一 eid 第二次不再上网。
        await client.episode(episodeId: 313835);
        expect(fake.packets.where((p) => p.startsWith('EPISODE ')).length, 1);
        await client.close();
      });

      test('340 NO SUCH EPISODE is null, not an error', () async {
        final _Fake fake = _Fake(
          (packet, tag) => packet.startsWith('EPISODE ')
              ? '$tag 340 NO SUCH EPISODE'
              : _normal(packet, tag),
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        expect(await client.episode(episodeId: 1), isNull);
        await client.close();
      });

      test('aired = 0 (unknown) yields a null air date', () async {
        final _Fake fake = _Fake(
          (packet, tag) => packet.startsWith('EPISODE ')
              ? '$tag 240 EPISODE\n313835|19079|24|0|0|04||||0|1'
              : _normal(packet, tag),
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        final AnidbEpisodeInfo? info = await client.episode(episodeId: 313835);
        expect(info?.airedAt, isNull);
        expect(info?.episodeNumber, '04');
        await client.close();
      });

      test('rejects truncated or non-numeric fields', () async {
        final _Fake fake = _Fake(
          (packet, tag) => packet.startsWith('EPISODE ')
              ? '$tag 240 EPISODE\n313835|19079|24|850|12|04|x|y'
              : _normal(packet, tag),
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        await expectLater(
          client.episode(episodeId: 313835),
          throwsA(
            isA<AnidbUdpException>().having(
              (e) => e.reason,
              'reason',
              AnidbUdpFailure.malformedResponse,
            ),
          ),
        );
        await client.close();
      });

      test(
        'an expired session re-authenticates once and resends EPISODE',
        () async {
          int episodeCalls = 0;
          final _Fake fake = _Fake((packet, tag) {
            if (packet.startsWith('EPISODE ')) {
              episodeCalls++;
              return episodeCalls == 1
                  ? '$tag 506 INVALID SESSION'
                  : '$tag 240 EPISODE\n$episode';
            }
            return _normal(packet, tag);
          });
          final AnidbUdpFileClient client = AnidbUdpFileClient(
            config: _config,
            transportFactory: (_) async => fake,
          );
          final AnidbEpisodeInfo? info = await client.episode(
            episodeId: 313835,
          );
          expect(info?.airedAt, DateTime.utc(2026, 4, 25));
          expect(fake.packets.where((p) => p.startsWith('AUTH ')).length, 2);
          expect(episodeCalls, 2);
          await client.close();
        },
      );
    },
  );

  group('ENCRYPT session (UDP login is never plaintext)', () {
    test(
      'ENCRYPT precedes AUTH; AUTH and everything after are encrypted',
      () async {
        final _Fake fake = _Fake(_normal);
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        await client.lookup(size: 123, ed2k: _hash);
        await client.close();
        expect(fake.encrypts, ['ENCRYPT user=test_user&type=1&tag=f1']);
        expect(fake.encrypts.single, isNot(contains('udp-key')));
        expect(fake.packets.map((p) => p.split(' ').first), [
          'AUTH',
          'FILE',
          'LOGOUT',
        ]);
        expect(fake.encryptedPackets, everyElement(isTrue));
      },
    );

    test('a lost session re-negotiates ENCRYPT before the next AUTH', () async {
      int auths = 0;
      final _Fake fake = _Fake((packet, tag) {
        if (packet.startsWith('AUTH ')) {
          auths++;
          return '$tag 200 Ses$auths LOGIN ACCEPTED';
        }
        if (packet.startsWith('FILE ') && packet.contains('s=Ses1')) {
          return '$tag 506 INVALID SESSION';
        }
        return _normal(packet, tag);
      });
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: _config,
        transportFactory: (_) async => fake,
      );
      expect((await client.lookup(size: 123, ed2k: _hash))?.fileId, 100);
      await client.close();
      expect(fake.encrypts, hasLength(2));
      expect(auths, 2);
    });

    test(
      '309 (no UDP API key on AniDB) is terminal and never sends AUTH',
      () async {
        final _Fake fake = _Fake(
          _normal,
          encryptReply: (tag) => '$tag 309 API PASSWORD NOT DEFINED',
        );
        final AnidbUdpFileClient client = AnidbUdpFileClient(
          config: _config,
          transportFactory: (_) async => fake,
        );
        final Matcher encryption = throwsA(
          isA<AnidbUdpException>()
              .having((e) => e.reason, 'reason', AnidbUdpFailure.encryption)
              .having((e) => e.code, 'code', 309),
        );
        await expectLater(client.verifyLogin(), encryption);
        await expectLater(client.lookup(size: 123, ed2k: _hash), encryption);
        await client.close();
        expect(fake.encrypts, hasLength(1), reason: 'terminal: no retry');
        expect(fake.packets, isEmpty);
      },
    );

    test('missing UDP API key is unavailable before any socket', () async {
      final AnidbUdpFileClient client = AnidbUdpFileClient(
        config: const AnidbUdpConfig(
          username: 'test_user',
          password: 'pw',
          apiKey: '',
          clientName: 'testclient',
          clientVersion: 1,
        ),
        transportFactory: (_) async => throw StateError('must not connect'),
      );
      await expectLater(
        client.verifyLogin(),
        throwsA(
          isA<AnidbUdpException>().having(
            (e) => e.reason,
            'reason',
            AnidbUdpFailure.unavailable,
          ),
        ),
      );
      await client.close();
    });

    test('cipher round-trips UTF-8 and rejects foreign ciphertext', () {
      final AnidbUdpCipher cipher = AnidbUdpCipher.derive('udp-key', _salt);
      for (final String text in <String>['', 'AUTH 日本語', 'x' * 16, 'y' * 33]) {
        final List<int> sealed = cipher.encrypt(text);
        expect(sealed.length % 16, 0);
        expect(sealed.length, greaterThan(utf8.encode(text).length));
        expect(cipher.decrypt(sealed), text);
      }
      final AnidbUdpCipher other = AnidbUdpCipher.derive('wrong-key', _salt);
      expect(
        other.decrypt(cipher.encrypt('f1 200 Ab12 LOGIN ACCEPTED')),
        isNull,
      );
      expect(cipher.decrypt(utf8.encode('f1 200 plain')), isNull);
    });

    test(
      'undecryptable AniDB reply under a cipher fails fast as encryption',
      () async {
        final RawDatagramSocket server = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final _FixtureSender sender = _FixtureSender(server);
        final AnidbUdpCipher wrong = AnidbUdpCipher.derive('wrong-key', _salt);
        final StreamSubscription<RawSocketEvent> subscription = server.listen((
          event,
        ) {
          if (sender.onEvent(event)) return;
          if (event != RawSocketEvent.read) return;
          while (true) {
            final Datagram? datagram = server.receive();
            if (datagram == null) break;
            sender.send(
              wrong.encrypt('t1 200 Ab12 LOGIN ACCEPTED'),
              datagram.address,
              datagram.port,
            );
          }
        });
        final AnidbUdpTransport transport = AnidbDatagramTransport.forSocket(
          await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
          InternetAddress.loopbackIPv4,
          server.port,
        )..cipher = AnidbUdpCipher.derive('udp-key', _salt);
        try {
          await expectLater(
            transport.exchange(
              'AUTH user=u&tag=t1',
              't1',
              const Duration(seconds: 5),
            ),
            throwsA(
              isA<AnidbUdpException>().having(
                (e) => e.reason,
                'reason',
                AnidbUdpFailure.encryption,
              ),
            ),
          );
          await sender.flushed;
        } finally {
          await transport.close();
          server.close();
          await subscription.cancel();
        }
      },
    );

    test('a late reply to an earlier tag under the right key is skipped, not '
        'mistaken for a key mismatch (pr3541)', () async {
      final AnidbUdpCipher session = AnidbUdpCipher.derive('udp-key', _salt);
      // The previous FILE timed out twice; AniDB answers it only now, sealed
      // with the same session key, right before the current reply.
      final List<int> stale = session.encrypt('t1 320 NO SUCH FILE');
      // Precondition: ciphertext is not UTF-8, so a plaintext re-read of it
      // would come back empty-handed (the old misclassification path).
      expect(() => utf8.decode(stale), throwsFormatException);
      final RawDatagramSocket server = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final _FixtureSender sender = _FixtureSender(server);
      final StreamSubscription<RawSocketEvent> subscription = server.listen((
        event,
      ) {
        if (sender.onEvent(event)) return;
        if (event != RawSocketEvent.read) return;
        while (true) {
          final Datagram? datagram = server.receive();
          if (datagram == null) break;
          final String packet = session.decrypt(datagram.data)!;
          final String tag = RegExp(r'&tag=(\w+)$').firstMatch(packet)![1]!;
          sender.send(stale, datagram.address, datagram.port);
          sender.send(
            session.encrypt('$tag 220 FILE\n$_file'),
            datagram.address,
            datagram.port,
          );
        }
      });
      final AnidbUdpTransport transport = AnidbDatagramTransport.forSocket(
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        InternetAddress.loopbackIPv4,
        server.port,
      )..cipher = session;
      try {
        for (final String tag in <String>['t2', 't3']) {
          expect(
            await transport.exchange(
              'FILE size=123&ed2k=$_hash&s=Ab12&tag=$tag',
              tag,
              const Duration(seconds: 5),
            ),
            '$tag 220 FILE\n$_file',
            reason: 'the transport stays usable after skipping the stale reply',
          );
        }
        await sender.flushed;
      } finally {
        await transport.close();
        server.close();
        await subscription.cancel();
      }
    });
  });
}
