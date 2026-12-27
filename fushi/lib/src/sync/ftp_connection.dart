import 'package:ftpconnect/ftpconnect.dart';

/// 登录用的用户名 / 密码：只有主机是必填的，用户名为空就是匿名 FTP（`anonymous` + 空
/// 密码），只要用户名不要密码的服务器也照办（BUG-1016）。
({String user, String pass}) ftpLoginCredentials(
  String? username,
  String? password,
) => (
  user: username == null || username.isEmpty ? 'anonymous' : username,
  pass: password ?? '',
);

/// 建立并登录一条 FTP 连接，返回连接与登录目录。本仓所有 FTP 连接都从这里来，传输模式
/// 不会漏设：协议默认是 ASCII，服务器会改写换行（传坏二进制），`SIZE` 也不是真实字节数。
///
/// 连不上 / 登录被拒抛 [FTPConnectException]。
Future<({FTPConnect client, String home})> connectFtp({
  required String host,
  required int port,
  required String? username,
  required String? password,
  required bool useTls,
  int timeoutSeconds = 30,
}) async {
  final ({String user, String pass}) login = ftpLoginCredentials(
    username,
    password,
  );
  final FTPConnect client = FTPConnect(
    host,
    port: port,
    user: login.user,
    pass: login.pass,
    securityType: useTls ? SecurityType.ftps : SecurityType.ftp,
    timeout: timeoutSeconds,
  );
  if (!await client.connect()) {
    throw FTPConnectException('FTP authentication failed');
  }
  await client.setTransferType(TransferType.binary);
  return (client: client, home: await _loginDirectory(client));
}

/// 登录目录；服务器不支持 PWD 时按根目录算。
Future<String> _loginDirectory(FTPConnect client) async {
  final String raw;
  try {
    raw = await client.currentDirectory();
  } catch (_) {
    return '/';
  }
  String dir = raw.trim();
  if (dir.length >= 2 && dir.startsWith('"') && dir.endsWith('"')) {
    dir = dir.substring(1, dir.length - 1);
  }
  dir = dir.replaceAll(RegExp(r'/+$'), '');
  return dir.isEmpty ? '/' : dir;
}
