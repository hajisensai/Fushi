import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:fushi_core/fushi_core.dart';

/// 已信任的 SSH 主机密钥：`<前缀><host>:<port>` → 指纹
/// （`SHA256:…`，与 `ssh-keygen -l` 的写法一致）。一台服务器一行，SFTP 同步与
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

/// 对端没走完密钥交换就声称登录成功：主机密钥没验过，这条连接不能用。
class SshHostKeyNotVerifiedException extends SSHHostkeyError
    implements Exception {
  SshHostKeyNotVerifiedException() : super('Server skipped the key exchange');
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

/// 握手、登录、打开 SFTP 各自最多等多久：对端应答了 TCP 却一直不往下走时，不能把同步锁永远占住。
const Duration _handshakeStepTimeout = Duration(seconds: 30);

const SSHAlgorithms _modernAlgorithms = SSHAlgorithms();

/// dartssh2 默认算法，末尾补上它 4.0 起不再默认提供的旧算法：老 NAS / 路由器只有这些，
/// 之前连得上的服务器升级后还得连得上。排在最后，只有对方别的都不会时才协商到。
final SSHAlgorithms _algorithms = SSHAlgorithms(
  kex: <SSHKexType>[
    ..._modernAlgorithms.kex,
    SSHKexType.dh14Sha1,
    SSHKexType.dhGexSha1,
    SSHKexType.dh1Sha1,
  ],
  hostkey: <SSHHostkeyType>[
    ..._modernAlgorithms.hostkey,
    SSHHostkeyType.rsaSha1,
  ],
  cipher: <SSHCipherType>[
    ..._modernAlgorithms.cipher,
    SSHCipherType.aes128cbc,
    SSHCipherType.aes256cbc,
  ],
  mac: <SSHMacType>[..._modernAlgorithms.mac, SSHMacType.hmacMd5],
);

/// 建立并登录一条 SSH 连接。本仓所有 SSH 连接都从这里来（SFTP 经
/// [connectSftp]），主机密钥校验不会漏掉。
///
/// 首次连上的服务器记下密钥指纹；之后指纹不一致就在发送任何凭据**之前**断开，抛
/// [SshHostKeyChangedException]——后台同步 / 扫描也一样拒绝，是否改信新密钥只由用户在
/// 界面上确认（`confirmTrustSshHostKey`）。
///
/// 返回的连接一定验过主机密钥：密钥交换完成之前的登录类消息由 dartssh2 拒收（2.x 不拒，会把密码
/// 明文发出去），
/// 万一它没有调用校验回调就报告登录成功，这里也不交出连接。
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
    algorithms: _algorithms,
    handshakeTimeout: _handshakeStepTimeout,
    authTimeout: _handshakeStepTimeout,
    onPasswordRequest: password == null ? null : () => password,
    identities: identities,
    onVerifyHostKey: (String type, Uint8List fingerprint) {
      offered = utf8.decode(fingerprint);
      return trusted == null || trusted == offered;
    },
  );
  try {
    await client.authenticated;
    final String? verified = offered;
    if (verified == null) {
      throw SshHostKeyNotVerifiedException();
    }
    if (trusted == null) await trustSshHostKey(db, host, port, verified);
    return client;
  } catch (_) {
    unawaited(client.close());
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

/// 建立一条 SSH 连接并在上面打开 SFTP。返回时服务器已应答 SFTP 握手——只会登录、不提供
/// SFTP 的服务器在这里就报错，不会让第一次读写一直等下去。
Future<({SSHClient ssh, SftpClient sftp})> connectSftp({
  required FushiDatabase db,
  required String host,
  required int port,
  required String username,
  String? password,
  List<SSHKeyPair>? identities,
}) async {
  final SSHClient ssh = await connectSsh(
    db: db,
    host: host,
    port: port,
    username: username,
    password: password,
    identities: identities,
  );
  try {
    final SftpClient sftp = await ssh.sftp();
    await sftp.handshake.timeout(_handshakeStepTimeout);
    return (ssh: ssh, sftp: sftp);
  } catch (_) {
    unawaited(ssh.close());
    rethrow;
  }
}
