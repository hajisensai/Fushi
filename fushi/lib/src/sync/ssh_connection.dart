import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:fushi_core/fushi_core.dart';

/// 已信任的 SSH 主机密钥：`<前缀><host>:<port>` → 指纹。一台服务器一行，SFTP 同步与
/// SFTP 媒体来源共用；设备本地偏好，不随备份 / 设置同步走（别的设备该自己首次信任）。
const String kSshKnownHostPrefPrefix = 'ssh_known_host|';

String _endpoint(String host, int port) => '${host.toLowerCase()}:$port';

/// 服务器的主机密钥与首次连接时记下的不一致：服务器换过密钥，或有人在冒充它。
class SshHostKeyChangedException implements Exception {
  const SshHostKeyChangedException({
    required this.host,
    required this.port,
    required this.trusted,
    required this.offered,
  });

  final String host;
  final int port;

  /// 记下的指纹。
  final String trusted;

  /// 这次对方给出的指纹。
  final String offered;

  @override
  String toString() =>
      'SSH host key of $host:$port changed: trusted $trusted, got $offered';
}

/// 本次运行里被拒的主机密钥（`host:port` → 拒绝原因），重新信任后移除。扫描等后台流程只
/// 留下一句错误文本，用户手动重扫之后靠它拿到要确认的指纹。
final Map<String, SshHostKeyChangedException> _refused =
    <String, SshHostKeyChangedException>{};

SshHostKeyChangedException? refusedSshHostKey(String host, int port) =>
    _refused[_endpoint(host, port)];

Future<String?> trustedSshHostKey(FushiDatabase db, String host, int port) =>
    db.getPref('$kSshKnownHostPrefPrefix${_endpoint(host, port)}');

/// 信任 [host]:[port] 的主机密钥 [fingerprint]，覆盖以前记下的。
Future<void> trustSshHostKey(
  FushiDatabase db,
  String host,
  int port,
  String fingerprint,
) async {
  await db.setPref(
    '$kSshKnownHostPrefPrefix${_endpoint(host, port)}',
    fingerprint,
  );
  _refused.remove(_endpoint(host, port));
}

/// 建立并登录一条 SSH 连接。本仓所有 SSH 连接都从这里来，主机密钥校验不会漏掉。
///
/// 首次连上的服务器记下密钥指纹；之后指纹不一致就在发送任何凭据**之前**断开，抛
/// [SshHostKeyChangedException]——后台同步 / 扫描也一样拒绝，是否改信新密钥只由用户在
/// 界面上确认（`confirmTrustSshHostKey`）。
Future<SSHClient> connectSsh({
  required FushiDatabase db,
  required String host,
  required int port,
  required String username,
  String? password,
  List<SSHKeyPair>? identities,
}) async {
  final String? trusted = await trustedSshHostKey(db, host, port);
  String? offered;
  _refused.remove(_endpoint(host, port));
  final SSHClient client = SSHClient(
    await SSHSocket.connect(host, port),
    username: username,
    onPasswordRequest: password == null ? null : () => password,
    identities: identities,
    onVerifyHostKey: (String type, Uint8List md5) {
      offered = _formatFingerprint(md5);
      return trusted == null || trusted == offered;
    },
  );
  try {
    await client.authenticated;
    if (trusted == null) await trustSshHostKey(db, host, port, offered!);
    return client;
  } catch (_) {
    client.close();
    final String? got = offered;
    if (trusted != null && got != null && got != trusted) {
      throw _refused[_endpoint(host, port)] = SshHostKeyChangedException(
        host: host,
        port: port,
        trusted: trusted,
        offered: got,
      );
    }
    rethrow;
  }
}

/// 与 `ssh-keygen -l -E md5` 的写法一致，用户可以直接对照。dartssh2 只给 MD5；要冒充得
/// 造出与原密钥同 MD5 的另一把密钥（第二原像），MD5 在这一点上仍然够用。
String _formatFingerprint(Uint8List md5) =>
    'MD5:${md5.map((int b) => b.toRadixString(16).padLeft(2, '0')).join(':')}';
