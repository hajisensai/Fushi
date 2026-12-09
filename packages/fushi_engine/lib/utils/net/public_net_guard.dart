/// 替**不可信 URL** 发出站请求时的 SSRF 防护（只连公网地址）：AI 联网搜索抓结果页
/// （`ai/web_search.dart`）、复习卡面替导入模板代取远程音频（`fushi` 的
/// `srs_card_remote_audio.dart`）共用这一份。地址来自第三方内容（搜索结果、卡片模板脚本），
/// 不能让它把请求引到本机 / 局域网 / 自定义协议上：
///
/// * 只接受 http / https；本机 / 内网的主机名与 IP 字面量直接拒（[isPublicNetUrl]）；
/// * 域名先解析，解析出的**每个**地址都要是公网地址（[isPublicNetAddress]，
///   IPv4-mapped IPv6 还原成 IPv4 再判，`0.0.0.0` / `::` 一律拒）——[isPublicNetTarget]；
/// * 重定向不交给 HTTP 栈自动跟：调用方手动逐跳跟、每一跳都重新过 [isPublicNetTarget]；
/// * 建连时按已校验的地址连（[publicNetPinnedConnectionFactory]），解析与建连之间被
///   DNS rebinding 换成内网地址也连不过去。走应用代理时同样钉死：客户端不让 HTTP 栈
///   去问代理（那样代理拿到的是主机名，会在它那头重新解析），而是自己向代理发
///   `CONNECT <已校验的 IP>:<端口>`，https 再在隧道上按原主机名做 TLS（SNI 与证书校验
///   不变）。代理收到的只有校验过的公网 IP，没有可以被重新解析的名字。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/utils/net/app_proxy.dart'
    show appManualProxyBasicCredentials, resolveAppProxyDirective;

/// 代理隧道响应头（`HTTP/1.1 200 …` 到空行）的字节上限。
const int kPublicNetMaxProxyResponseHeaderBytes = 8 * 1024;

/// 某个 URL 此刻该走的出口，`HttpClient.findProxy` 指令格式（`DIRECT` /
/// `PROXY host:port` / `PROXY user:pass@host:port`，`;` 分隔取第一条）。生产用
/// [resolveAppProxyDirective]（应用代理设置），测试注入。
typedef PublicNetProxyDirective = String Function(Uri url);

/// 主机名 → 地址（生产用 [InternetAddress.lookup]；测试注入）。
typedef PublicNetHostResolver =
    Future<List<InternetAddress>> Function(String host);

/// 地址判据（生产用 [isPublicNetAddress]；测试可放行回环上的假服务）。
typedef PublicNetAddressPolicy = bool Function(InternetAddress address);

/// 系统 DNS（[PublicNetHostResolver] 的生产实现）。
Future<List<InternetAddress>> systemPublicNetLookup(String host) =>
    InternetAddress.lookup(host);

/// 不可信 URL 能不能连（只看 URL 本身，不解析域名）：只要 http / https，拒绝 localhost /
/// `.local` / `.internal` 与 [isAllowed]（缺省 [isPublicNetAddress]）不认的 IP 字面量。
bool isPublicNetUrl(
  Uri url, {
  PublicNetAddressPolicy isAllowed = isPublicNetAddress,
}) {
  if (url.scheme != 'https' && url.scheme != 'http') return false;
  final String host = url.host.toLowerCase();
  if (host.isEmpty || host == 'localhost' || host.endsWith('.localhost')) {
    return false;
  }
  if (host.endsWith('.local') || host.endsWith('.internal')) return false;
  final InternetAddress? ip = _ipLiteral(host);
  return ip == null || isAllowed(ip);
}

/// [isPublicNetUrl] 再加域名解析：解析出的每个地址都得过 [isAllowed]（解析失败 /
/// 没有地址也拒）。手动跟重定向时每一跳都过它。
Future<bool> isPublicNetTarget(
  Uri url, {
  required PublicNetHostResolver resolve,
  PublicNetAddressPolicy isAllowed = isPublicNetAddress,
}) async {
  if (!isPublicNetUrl(url, isAllowed: isAllowed)) return false;
  if (_ipLiteral(url.host) != null) return true;
  final List<InternetAddress> addresses;
  try {
    addresses = await resolve(url.host);
  } on SocketException {
    return false;
  }
  return addresses.isNotEmpty && addresses.every(isAllowed);
}

InternetAddress? _ipLiteral(String host) => InternetAddress.tryParse(
  host.startsWith('[') && host.endsWith(']')
      ? host.substring(1, host.length - 1)
      : host,
);

/// 地址是不是可以让不可信 URL 去连的公网单播地址。拒绝：未指定（`0.0.0.0/8`、`::`）、
/// 回环、私网（10/8、172.16/12、192.168/16）、CGNAT 100.64/10、链路本地、组播 /
/// 保留（≥ 224.0.0.0、`ff00::/8`）、IPv6 唯一本地 `fc00::/7`；IPv4-mapped IPv6
/// （`::ffff:a.b.c.d`）按其中的 IPv4 判，`::/96` 其余形式（`::`、`::1`、已废弃的
/// IPv4-compatible）一律拒。
bool isPublicNetAddress(InternetAddress address) {
  final List<int> b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) return _isPublicIpv4(b);
  if (address.type != InternetAddressType.IPv6 || b.length != 16) return false;
  final bool zeroPrefix = b.sublist(0, 10).every((int x) => x == 0);
  if (zeroPrefix && b[10] == 0xff && b[11] == 0xff) {
    return _isPublicIpv4(b.sublist(12));
  }
  if (zeroPrefix && b[10] == 0 && b[11] == 0) return false;
  if (b[0] == 0xff) return false; // 组播
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return false; // fe80::/10
  if ((b[0] & 0xfe) == 0xfc) return false; // fc00::/7
  return true;
}

bool _isPublicIpv4(List<int> b) =>
    !(b[0] == 0 ||
        b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 169 && b[1] == 254) ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 100 && b[1] >= 64 && b[1] <= 127) ||
        b[0] >= 224);

/// 应用代理设置给 [url] 的出口（[PublicNetProxyDirective] 的生产实现）。
String appPublicNetProxyDirective(Uri url) => resolveAppProxyDirective(url);

/// 把 [client] 改装成连不可信 URL 用的：`findProxy` 恒为 `DIRECT`，走不走代理由
/// [publicNetPinnedConnectionFactory] 自己按 [proxyDirective] 决定并自己建隧道。交给
/// HTTP 栈去连代理的话，它会把**主机名**发给代理（`CONNECT host:443` /
/// `GET http://host/…`），代理那头重新解析，本机的地址校验就成了只管一次的前置检查。
void pinPublicNetConnections(
  HttpClient client, {
  required PublicNetHostResolver resolveHost,
  required PublicNetProxyDirective proxyDirective,
}) {
  client
    ..findProxy = ((Uri _) => 'DIRECT')
    ..connectionFactory = publicNetPinnedConnectionFactory(
      resolveHost,
      proxyDirective: proxyDirective,
    );
}

/// 连不可信 URL 的客户端的建连函数：自己解析主机名、要求全部地址是公网地址，再**按校验过的地址**
/// 建连，解析与建连之间被 DNS rebinding 换地址也连不到内网。
///
/// * [proxyDirective] 给 `DIRECT`：直连那个 IP（https 用 [SecureSocket]，证书仍按原
///   主机名校验——lookup 出来的 [InternetAddress] 带着原主机名）；
/// * 给 `PROXY host:port`：连代理，发 `CONNECT <IP>:<端口>`（手填代理的 Basic 凭据照
///   应用代理设置带上），2xx 后 https 在隧道上按原主机名做 TLS，http 直接在隧道上发
///   请求。代理只拿到校验过的 IP。
///
/// 只能装在 `findProxy` 恒为 `DIRECT` 的客户端上（[pinPublicNetConnections]）：
/// HTTP 栈要是自己选了代理（`proxyHost` 非 null），隧道会用主机名去建，这里直接拒。
Future<ConnectionTask<Socket>> Function(
  Uri url,
  String? proxyHost,
  int? proxyPort,
)
publicNetPinnedConnectionFactory(
  PublicNetHostResolver resolve, {
  PublicNetProxyDirective proxyDirective = appPublicNetProxyDirective,
}) => (Uri url, String? proxyHost, int? proxyPort) async {
  if (proxyHost != null) {
    throw StateError(
      'public net: pinned client must use findProxy DIRECT; '
      'proxying is done by the pinned connection factory',
    );
  }
  final InternetAddress? literal = _ipLiteral(url.host);
  final List<InternetAddress> addresses = literal != null
      ? <InternetAddress>[literal]
      : await resolve(url.host);
  if (!isPublicNetUrl(url) ||
      addresses.isEmpty ||
      !addresses.every(isPublicNetAddress)) {
    throw SocketException(
      'public net: refused connection to non-public address',
      address: addresses.isEmpty ? null : addresses.first,
    );
  }
  final InternetAddress target = addresses.first;
  final _PinnedProxy? proxy = _parseProxyDirective(proxyDirective(url));
  if (proxy == null) {
    return url.scheme == 'https'
        ? SecureSocket.startConnect(target, url.port)
        : Socket.startConnect(target, url.port);
  }
  Socket? opened;
  bool cancelled = false;
  final Future<Socket> socket = _openPinnedProxyTunnel(
    proxy: proxy,
    target: target,
    url: url,
    onConnected: (Socket s) {
      opened = s;
      if (cancelled) s.destroy();
    },
  );
  return ConnectionTask.fromSocket(socket, () {
    cancelled = true;
    opened?.destroy();
  });
};

/// findProxy 指令里的一个代理。
class _PinnedProxy {
  const _PinnedProxy(this.host, this.port, this.credentials);

  final String host;
  final int port;
  final ({String username, String password})? credentials;
}

/// 指令 → 代理；第一条是 `DIRECT` → null。认不出的指令抛 [SocketException]（不悄悄
/// 改成直连：那会绕过用户的代理设置）。
_PinnedProxy? _parseProxyDirective(String directive) {
  final String first = directive.split(';').first.trim();
  if (first.toUpperCase() == 'DIRECT') return null;
  if (!first.toUpperCase().startsWith('PROXY ')) {
    throw SocketException('public net: unsupported proxy directive "$first"');
  }
  String spec = first.substring('PROXY '.length).trim();
  ({String username, String password})? credentials;
  final int at = spec.lastIndexOf('@');
  if (at >= 0) {
    final String userInfo = spec.substring(0, at);
    spec = spec.substring(at + 1);
    final int sep = userInfo.indexOf(':');
    credentials = sep < 0
        ? (username: userInfo, password: '')
        : (
            username: userInfo.substring(0, sep),
            password: userInfo.substring(sep + 1),
          );
  }
  final int colon = spec.lastIndexOf(':');
  final int? port = colon < 0 ? null : int.tryParse(spec.substring(colon + 1));
  String host = colon < 0 ? spec : spec.substring(0, colon);
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.isEmpty || port == null || port < 1 || port > 65535) {
    throw SocketException('public net: bad proxy directive "$first"');
  }
  return _PinnedProxy(
    host,
    port,
    credentials ?? appManualProxyBasicCredentials(host, port),
  );
}

/// 连 [proxy]，建一条到 [target]（已校验的 IP）的 `CONNECT` 隧道；https 在隧道上按
/// [url] 的主机名做 TLS（与 `dart:_http` 自己建代理隧道的做法一致）。
Future<Socket> _openPinnedProxyTunnel({
  required _PinnedProxy proxy,
  required InternetAddress target,
  required Uri url,
  required void Function(Socket socket) onConnected,
}) async {
  final Socket socket = await Socket.connect(proxy.host, proxy.port);
  onConnected(socket);
  try {
    final String authority = target.type == InternetAddressType.IPv6
        ? '[${target.address}]:${url.port}'
        : '${target.address}:${url.port}';
    final StringBuffer request = StringBuffer()
      ..write('CONNECT $authority HTTP/1.1\r\n')
      ..write('Host: $authority\r\n');
    final ({String username, String password})? credentials = proxy.credentials;
    if (credentials != null) {
      final String token = base64Encode(
        utf8.encode('${credentials.username}:${credentials.password}'),
      );
      request.write('Proxy-Authorization: Basic $token\r\n');
    }
    request.write('\r\n');
    socket.add(utf8.encode(request.toString()));
    // 这条（已暂停的）订阅交给上层接着读隧道（[_TunneledSocket]；https 由 TLS 接管原
    // 连接），不能在这里 cancel：cancel 会关掉连接的读方向。连接由 HTTP 栈关。
    // ignore: cancel_subscriptions
    final StreamSubscription<Uint8List> subscription = await _awaitProxyTunnel(
      socket,
    );
    if (url.scheme == 'https') {
      return await SecureSocket.secure(socket, host: url.host);
    }
    return _TunneledSocket(socket, subscription);
  } catch (_) {
    socket.destroy();
    rethrow;
  }
}

/// 读代理对 `CONNECT` 的响应头：2xx → 暂停读并交回订阅（隧道里此后的字节归上层）；
/// 别的状态 / 头太长 / 头后面跟了多余字节（隧道没开就送数据，协议错）/ 连接断开 →
/// 抛 [SocketException]。
Future<StreamSubscription<Uint8List>> _awaitProxyTunnel(Socket socket) {
  final Completer<StreamSubscription<Uint8List>> done =
      Completer<StreamSubscription<Uint8List>>();
  final BytesBuilder header = BytesBuilder(copy: false);
  late final StreamSubscription<Uint8List> subscription;
  void fail(String message) {
    // 隧道没建成：这条连接作废（调用方随后 destroy），订阅不再交给任何人。
    unawaited(subscription.cancel());
    if (!done.isCompleted) done.completeError(SocketException(message));
  }

  subscription = socket.listen(
    (Uint8List chunk) {
      if (done.isCompleted) return;
      header.add(chunk);
      final Uint8List bytes = header.toBytes();
      final int end = _headerEnd(bytes);
      if (end < 0) {
        if (bytes.length > kPublicNetMaxProxyResponseHeaderBytes) {
          fail('public net: proxy tunnel response header too large');
        }
        return;
      }
      if (end != bytes.length) {
        fail('public net: proxy sent data before the tunnel was established');
        return;
      }
      final String text = latin1.decode(bytes);
      final String statusLine = text.substring(0, text.indexOf('\r\n'));
      final RegExpMatch? m = RegExp(
        r'^HTTP/1\.[01] (\d{3})',
      ).firstMatch(statusLine);
      final int status = m == null ? 0 : int.parse(m.group(1)!);
      if (status < 200 || status > 299) {
        fail('public net: proxy refused tunnel ($statusLine)');
        return;
      }
      subscription.pause();
      done.complete(subscription);
    },
    onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    },
    onDone: () {
      if (!done.isCompleted) {
        done.completeError(
          const SocketException(
            'public net: proxy closed the connection before the tunnel opened',
          ),
        );
      }
    },
  );
  return done.future;
}

/// 响应头结束（`\r\n\r\n` 之后）的下标；没有 → -1。
int _headerEnd(Uint8List bytes) {
  for (int i = 3; i < bytes.length; i++) {
    if (bytes[i] == 10 &&
        bytes[i - 1] == 13 &&
        bytes[i - 2] == 10 &&
        bytes[i - 3] == 13) {
      return i + 1;
    }
  }
  return -1;
}

/// 明文 http 走代理隧道时交给 HTTP 栈的 [Socket]：读侧接着用读隧道响应时那个（已暂停
/// 的）订阅——[Socket] 是单订阅流，读过响应头就不能再 `listen` 一次；写侧与选项原样
/// 委托给底下的连接。（https 不需要它：[SecureSocket.secure] 直接接管原连接。）
final class _TunneledSocket extends Stream<Uint8List> implements Socket {
  _TunneledSocket(this._inner, this._subscription);

  final Socket _inner;
  StreamSubscription<Uint8List>? _subscription;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final StreamSubscription<Uint8List>? subscription = _subscription;
    if (subscription == null) {
      throw StateError('Stream has already been listened to.');
    }
    _subscription = null;
    subscription
      ..onData(onData)
      ..onError((Object error, StackTrace stack) {
        if (cancelOnError ?? false) unawaited(subscription.cancel());
        if (onError is void Function(Object, StackTrace)) {
          onError(error, stack);
        } else if (onError is void Function(Object)) {
          onError(error);
        } else {
          Zone.current.handleUncaughtError(error, stack);
        }
      })
      ..onDone(onDone)
      ..resume();
    return subscription;
  }

  @override
  Encoding get encoding => _inner.encoding;

  @override
  set encoding(Encoding value) => _inner.encoding = value;

  @override
  void add(List<int> data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) => _inner.addStream(stream);

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> get done => _inner.done;

  @override
  Future<void> flush() => _inner.flush();

  @override
  void write(Object? object) => _inner.write(object);

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _inner.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => _inner.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => _inner.writeln(object);

  @override
  InternetAddress get address => _inner.address;

  @override
  int get port => _inner.port;

  @override
  InternetAddress get remoteAddress => _inner.remoteAddress;

  @override
  int get remotePort => _inner.remotePort;

  @override
  void destroy() => _inner.destroy();

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _inner.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) => _inner.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _inner.setRawOption(option);
}
