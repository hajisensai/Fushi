// BUG-6813：冒充者可以不做密钥交换，直接发明文的 SERVICE_ACCEPT / USERAUTH_SUCCESS。
// dartssh2 2.x 会当真——前者骗出明文密码，后者让一条没验证过的明文连接当成登录成功，
// 主机密钥校验从头到尾没有执行。这里用裸 socket 扮演这种服务端：不借用被测库的任何内部
// 实现，换库版本也照样能测。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi_core/fushi_core.dart';

const int _msgKexInit = 20;

/// 一个未加密的 SSH 包（RFC 4253 §6）。
Uint8List _clearPacket(List<int> payload) {
  int padding = 8 - (payload.length + 5) % 8;
  if (padding < 4) padding += 8;
  final BytesBuilder out = BytesBuilder()
    ..add(
      (ByteData(
        4,
      )..setUint32(0, 1 + payload.length + padding)).buffer.asUint8List(),
    )
    ..addByte(padding)
    ..add(payload)
    ..add(Uint8List(padding));
  return out.takeBytes();
}

/// 应答 TCP、报上版本号，紧接着发一个明文的 [payload]，从不做密钥交换。
class _ImpostorServer {
  _ImpostorServer._(this._server, this._payload) {
    _server.listen(_serve);
  }

  static Future<_ImpostorServer> start(List<int> payload) async =>
      _ImpostorServer._(
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
        payload,
      );

  final ServerSocket _server;
  final List<int> _payload;

  /// 客户端发来的全部字节。
  final BytesBuilder received = BytesBuilder();

  int get port => _server.port;

  Future<void> close() => _server.close();

  void _serve(Socket socket) {
    socket.done.ignore();
    socket
      ..write('SSH-2.0-Impostor\r\n')
      ..add(_clearPacket(_payload));
    socket.listen((Uint8List data) {
      received.add(data);
      // 客户端对那个包有了反应（KEXINIT 是开场白，不算），戏就演完了。
      if (clearMessages.any((int id) => id != _msgKexInit)) socket.destroy();
    }, onError: (Object _) {});
  }

  /// 收到的明文消息号。
  List<int> get clearMessages {
    final Uint8List bytes = received.toBytes();
    final List<int> ids = <int>[];
    int at = bytes.indexOf(10) + 1;
    if (at == 0) return ids;
    while (at + 6 <= bytes.length) {
      final int size = ByteData.sublistView(bytes, at).getUint32(0);
      ids.add(bytes[at + 5]);
      at += 4 + size;
    }
    return ids;
  }
}

void main() {
  const String password = 'correct horse battery staple';
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  });

  final Map<String, List<int>> impostors = <String, List<int>>{
    'SERVICE_ACCEPT': <int>[6, 0, 0, 0, 12, ...ascii.encode('ssh-userauth')],
    'USERAUTH_SUCCESS': <int>[52],
  };
  for (final MapEntry<String, List<int>> impostor in impostors.entries) {
    for (final String? trusted in <String?>[null, 'SHA256:known']) {
      final String state = trusted == null ? '首次连接' : '已信任过这台服务器';
      test('密钥交换前收到明文 ${impostor.key}（$state）：连不上，密码不出门', () async {
        final _ImpostorServer server = await _ImpostorServer.start(
          impostor.value,
        );
        addTearDown(server.close);
        if (trusted != null) {
          await trustSshHostKey(db, '127.0.0.1', server.port, trusted);
        }

        await expectLater(
          connectSsh(
            db: db,
            host: '127.0.0.1',
            port: server.port,
            username: 'u',
            password: password,
          ).timeout(const Duration(seconds: 20)),
          throwsA(isNot(isA<TimeoutException>())),
        );

        expect(
          latin1.decode(server.received.toBytes()),
          isNot(contains(password)),
        );
        // 5 = SERVICE_REQUEST，50 起是登录与频道消息：验过主机密钥之前一条都不该发。
        expect(
          server.clearMessages.where((int id) => id == 5 || id >= 50),
          isEmpty,
        );
        expect(await trustedSshHostKey(db, '127.0.0.1', server.port), trusted);
      });
    }
  }
}
