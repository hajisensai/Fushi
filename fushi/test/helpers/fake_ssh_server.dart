// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/src/algorithm/ssh_cipher_type.dart';
import 'package:dartssh2/src/algorithm/ssh_kex_type.dart';
import 'package:dartssh2/src/algorithm/ssh_mac_type.dart';
import 'package:dartssh2/src/hostkey/hostkey_ed25519.dart';
import 'package:dartssh2/src/kex/kex_x25519.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/message/msg_kex.dart';
import 'package:dartssh2/src/message/msg_kex_ecdh.dart';
import 'package:dartssh2/src/message/msg_service.dart';
import 'package:dartssh2/src/ssh_kex_utils.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:dartssh2/src/ssh_packet.dart';
import 'package:dartssh2/src/utils/cipher_ext.dart';
import 'package:dartssh2/src/utils/int.dart';
import 'package:pinenacl/ed25519.dart' show SigningKey;

/// 真握手的最小 SSH 服务端（curve25519 + ed25519 + aes128-ctr + hmac-sha2-256）：走完
/// 密钥交换、收密码、放行登录、确认开频道，之后不再应答。测主机密钥校验用。
class FakeSshServer {
  FakeSshServer._(this._server) {
    _server.listen((Socket s) => _Connection(this, s));
  }

  final ServerSocket _server;
  SigningKey _hostKey = SigningKey.generate();

  /// 收到过的密码：密钥不被信任时一条都不该有。
  final List<String> passwords = <String>[];

  static Future<FakeSshServer> start() async =>
      FakeSshServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  int get port => _server.port;

  /// 换一把主机密钥（重装过的服务器 / 冒充者）。
  void rotateHostKey() => _hostKey = SigningKey.generate();

  Future<void> close() => _server.close();
}

class _Connection {
  _Connection(this._owner, this._socket) : _hostKey = _owner._hostKey {
    _socket.done.ignore(); // 客户端拒绝密钥时直接断开。
    _socket.write('$_version\r\n');
    _kexInit = SSH_Message_KexInit(
      kexAlgorithms: <String>[SSHKexType.x25519.name],
      serverHostKeyAlgorithms: const <String>['ssh-ed25519'],
      encryptionClientToServer: <String>[_cipher.name],
      encryptionServerToClient: <String>[_cipher.name],
      macClientToServer: <String>[_mac.name],
      macServerToClient: <String>[_mac.name],
      compressionClientToServer: const <String>['none'],
      compressionServerToClient: const <String>['none'],
      firstKexPacketFollows: false,
    ).encode();
    _send(_kexInit);
    _socket.listen(_onData, onError: (Object _) {});
  }

  static const String _version = 'SSH-2.0-FakeServer';
  static const SSHCipherType _cipher = SSHCipherType.aes128ctr;
  static const SSHMacType _mac = SSHMacType.hmacSha256;

  final FakeSshServer _owner;
  final Socket _socket;
  final SigningKey _hostKey;
  late final Uint8List _kexInit;

  final List<int> _buffer = <int>[];
  String? _clientVersion;
  late Uint8List _clientKexInit;

  int _sent = 0;
  Uint8List Function(SSHDeriveKeyType type, int size)? _derive;
  Uint8List Function(Uint8List packet)? _seal;

  /// 解一块密文 / 核对并丢掉 MAC（客户端发来的包）。
  Uint8List Function(Uint8List block)? _open;
  final List<int> _plain = <int>[];

  void _send(Uint8List payload) {
    final Uint8List packet = SSHPacket.pack(
      payload,
      align: _seal == null ? SSHPacket.minAlign : _cipher.blockSize,
    );
    _socket.add(_seal == null ? packet : _seal!(packet));
    _sent++;
  }

  void _onData(Uint8List data) {
    _buffer.addAll(data);
    if (_clientVersion == null) {
      final int end = _buffer.indexOf(10);
      if (end < 0) return;
      _clientVersion = ascii.decode(_buffer.sublist(0, end)).trim();
      _buffer.removeRange(0, end + 1);
    }
    for (Uint8List? p = _nextPacket(); p != null; p = _nextPacket()) {
      _onMessage(p);
    }
  }

  Uint8List? _nextPacket() {
    if (_open == null) {
      _plain.addAll(_buffer);
      _buffer.clear();
    } else {
      // 只解当前这一包的块：后面跟着的 MAC 不是密文。
      while (_buffer.length >= _cipher.blockSize &&
          (_plain.length < 4 || _plain.length < _packetSize)) {
        _plain.addAll(
          _open!(Uint8List.fromList(_buffer.sublist(0, _cipher.blockSize))),
        );
        _buffer.removeRange(0, _cipher.blockSize);
      }
    }
    if (_plain.length < 5 || _plain.length < _packetSize) return null;
    if (_open != null) {
      if (_buffer.length < _mac.keySize) return null;
      _buffer.removeRange(0, _mac.keySize);
    }
    final int size = _packetSize;
    final Uint8List payload = Uint8List.fromList(
      _plain.sublist(5, size - _plain[4]),
    );
    _plain.removeRange(0, size);
    if (payload[0] == SSH_Message_NewKeys.messageId) {
      // 之后的字节是密文，退回去等解密。
      _buffer.insertAll(0, _plain);
      _plain.clear();
    }
    return payload;
  }

  int get _packetSize =>
      4 + SSHPacket.readPacketLength(Uint8List.fromList(_plain.sublist(0, 4)));

  void _onMessage(Uint8List payload) {
    switch (payload[0]) {
      case SSH_Message_KexInit.messageId:
        _clientKexInit = payload;
      case SSH_Message_KexECDH_Init.messageId:
        _exchangeKeys(SSH_Message_KexECDH_Init.decode(payload).ecdhPublicKey);
      case SSH_Message_NewKeys.messageId:
        final cipher = _cipher.createCipher(
          _derive!(SSHDeriveKeyType.clientKey, _cipher.keySize),
          _derive!(SSHDeriveKeyType.clientIV, _cipher.ivSize),
          forEncryption: false,
        );
        _open = cipher.processAll;
      case 5: // SERVICE_REQUEST
        _send(SSH_Message_Service_Accept('ssh-userauth').encode());
      case 50: // USERAUTH_REQUEST
        _authenticate(SSHMessageReader(payload)..skip(1));
      case SSH_Message_Channel_Open.messageId:
        _send(
          SSH_Message_Channel_Confirmation(
            recipientChannel: SSH_Message_Channel_Open.decode(
              payload,
            ).senderChannel,
            senderChannel: 0,
            initialWindowSize: 1 << 20,
            maximumPacketSize: 1 << 15,
            data: Uint8List(0),
          ).encode(),
        );
      case SSH_Message_Channel_Request.messageId: // 只会是打开 sftp 子系统。
        _send(SSH_Message_Channel_Success(recipientChannel: 0).encode());
      case SSH_Message_Channel_Data.messageId: // SFTP INIT → VERSION 3。
        _send(
          SSH_Message_Channel_Data(
            recipientChannel: 0,
            data: Uint8List.fromList(<int>[0, 0, 0, 5, 2, 0, 0, 0, 3]),
          ).encode(),
        );
    }
  }

  void _exchangeKeys(Uint8List clientPublicKey) {
    final SSHKexX25519 kex = SSHKexX25519();
    final Uint8List secret = SSHKexUtils.encodeMpintSecret(
      kex.computeSecret(clientPublicKey),
    );
    final Uint8List hostKey = SSHEd25519PublicKey(
      Uint8List.fromList(_hostKey.verifyKey),
    ).encode();
    final Uint8List hash = SSHKexUtils.computeExchangeHash(
      digest: SSHKexType.x25519.createDigest(),
      clientVersion: _clientVersion!,
      serverVersion: _version,
      clientKexInit: _clientKexInit,
      serverKexInit: _kexInit,
      hostKey: hostKey,
      clientPublicKey: clientPublicKey,
      serverPublicKey: kex.publicKey,
      encodedSecret: secret,
    );
    // 与 dartssh2 的 encode 字段顺序不同：按 RFC 5656，主机公钥在前。
    final SSHMessageWriter reply = SSHMessageWriter()
      ..writeUint8(SSH_Message_KexECDH_Reply.messageId)
      ..writeString(hostKey)
      ..writeString(kex.publicKey)
      ..writeString(
        SSHEd25519Signature(
          Uint8List.fromList(_hostKey.sign(hash).signature),
        ).encode(),
      );
    _send(reply.takeBytes());
    _send(SSH_Message_NewKeys().encode());
    _derive = (SSHDeriveKeyType type, int size) => SSHKexUtils.deriveKey(
      digest: SSHKexType.x25519.createDigest(),
      encodedSecret: secret,
      exchangeHash: hash,
      keyType: type,
      sessionId: hash,
      keySize: size,
    );
    final cipher = _cipher.createCipher(
      _derive!(SSHDeriveKeyType.serverKey, _cipher.keySize),
      _derive!(SSHDeriveKeyType.serverIV, _cipher.ivSize),
      forEncryption: true,
    );
    final mac = _mac.createMac(
      _derive!(SSHDeriveKeyType.serverMacKey, _mac.keySize),
    );
    _seal = (Uint8List packet) {
      mac
        ..updateAll(_sent.toUint32())
        ..updateAll(packet);
      return Uint8List.fromList(<int>[
        ...cipher.processAll(packet),
        ...mac.finish(),
      ]);
    };
  }

  void _authenticate(SSHMessageReader request) {
    request
      ..readUtf8() // 用户名
      ..readUtf8(); // 服务名
    if (request.readUtf8() != 'password') {
      _send(
        (SSHMessageWriter()
              ..writeUint8(51)
              ..writeNameList(const <String>['password'])
              ..writeBool(false))
            .takeBytes(),
      );
      return;
    }
    request.readBool();
    _owner.passwords.add(request.readUtf8());
    _send(Uint8List.fromList(<int>[52])); // USERAUTH_SUCCESS
  }
}
