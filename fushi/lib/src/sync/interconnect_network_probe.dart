/// 互联「网络检测」的本机侧探测：网卡地址归类、本机 MAC（桌面）、公网出口 IP
/// 回显、路由器 UPnP 报的 WAN 口地址。
///
/// - 网卡归类复用 `interconnect_host_addresses.dart` 的 [classifyInterconnectAddress]
///   （host 公布地址集用的同一套判据），这里只在它之上补「链路本地 IPv6」「蜂窝网卡上
///   的运营商大内网地址」两类它刻意不公布的地址。
/// - 公网出口回显访问 Fushi 自己的服务（[kInterconnectIpEchoBaseUrl] 的 `/v1/ip`，只回显
///   来源 IP；服务自身不落库、不写日志，但托管平台的请求日志会记调用方 IP）；分别「只解析 A」「只解析 AAAA」后直连同一主机名
///   （TLS SNI 与证书校验仍按主机名），所以 IPv4 / IPv6 各测一次不需要额外的主机名。
///   只在用户打开检测页 / 点重测时调用。
/// - MAC 只有桌面读得到（Windows `getmac`、macOS `ifconfig`、Linux sysfs）；Android 10+
///   与 iOS 给 app 的是固定假值，不读、也不假装判断随机 MAC。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/leaderboard/leaderboard_endpoint.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:meta/meta.dart';

/// 网卡上的一条地址。
@immutable
class InterconnectLocalAddress {
  const InterconnectLocalAddress({
    required this.interfaceName,
    required this.address,
  });

  final String interfaceName;
  final InternetAddress address;

  String get ip => address.address;

  @override
  bool operator ==(Object other) =>
      other is InterconnectLocalAddress &&
      other.interfaceName == interfaceName &&
      other.address == address;

  @override
  int get hashCode => Object.hash(interfaceName, address);
}

/// 蜂窝网卡名特征（小写子串）：Android `rmnet*` / 联发科 `ccmni*` / iOS `pdp_ip*` /
/// 桌面 `wwan*`。这类网卡上的 100.64/10 是运营商大内网（CGNAT）直接发给本机的
/// 地址；别的网卡上的 100.64/10 按 [classifyInterconnectAddress] 当组网地址。
const List<String> _cellularInterfaceHints = <String>[
  'rmnet',
  'ccmni',
  'pdp_ip',
  'wwan',
];

bool _isCellularInterface(String name) {
  final String lower = name.toLowerCase();
  return _cellularInterfaceHints.any(lower.contains);
}

bool _isCgnatV4(InternetAddress a) {
  if (a.type != InternetAddressType.IPv4) return false;
  final List<int> raw = a.rawAddress;
  return raw[0] == 100 && raw[1] >= 64 && raw[1] <= 127;
}

/// 本机网卡地址按互联关心的几类归好。
@immutable
class InterconnectLocalNetwork {
  const InterconnectLocalNetwork({
    this.lanV4 = const <InterconnectLocalAddress>[],
    this.publicV4 = const <InterconnectLocalAddress>[],
    this.cgnatV4 = const <InterconnectLocalAddress>[],
    this.overlay = const <InterconnectLocalAddress>[],
    this.globalV6 = const <InterconnectLocalAddress>[],
    this.ulaV6 = const <InterconnectLocalAddress>[],
    this.linkLocalV6 = const <InterconnectLocalAddress>[],
  });

  /// 私网 IPv4（192.168 / 10 / 172.16-31），非组网网卡。
  final List<InterconnectLocalAddress> lanV4;

  /// 网卡上直接挂着的公网 IPv4（拨号在本机 / VPS）。
  final List<InterconnectLocalAddress> publicV4;

  /// 蜂窝网卡上的 100.64/10：运营商大内网直接发给本机。
  final List<InterconnectLocalAddress> cgnatV4;

  /// 虚拟组网（Tailscale / ZeroTier …）地址。
  final List<InterconnectLocalAddress> overlay;

  /// 全局单播 IPv6（2000::/3）。
  final List<InterconnectLocalAddress> globalV6;

  /// 唯一本地 IPv6（fc00::/7）。
  final List<InterconnectLocalAddress> ulaV6;

  /// 链路本地 IPv6（fe80::/10）。
  final List<InterconnectLocalAddress> linkLocalV6;

  bool get hasGlobalV6 => globalV6.isNotEmpty;
}

/// 把网卡快照归类（纯函数）。本机网桥（Docker / Hyper-V …）与回环一律不算。
InterconnectLocalNetwork summarizeInterconnectLocalNetwork(
  List<NetworkInterface> interfaces,
) {
  final List<InterconnectLocalAddress> lanV4 = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> publicV4 = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> cgnatV4 = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> overlay = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> globalV6 = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> ulaV6 = <InterconnectLocalAddress>[];
  final List<InterconnectLocalAddress> linkLocalV6 =
      <InterconnectLocalAddress>[];
  for (final NetworkInterface nic in interfaces) {
    if (isInterconnectHostOnlyInterface(nic.name)) continue;
    for (final InternetAddress a in nic.addresses) {
      if (a.isLoopback) continue;
      final InterconnectLocalAddress entry = InterconnectLocalAddress(
        interfaceName: nic.name,
        address: a,
      );
      if (a.isLinkLocal) {
        if (a.type == InternetAddressType.IPv6) linkLocalV6.add(entry);
        continue;
      }
      if (_isCgnatV4(a) &&
          _isCellularInterface(nic.name) &&
          !isInterconnectOverlayInterface(nic.name)) {
        cgnatV4.add(entry);
        continue;
      }
      switch (classifyInterconnectAddress(nic.name, a)) {
        case InterconnectAddressKind.lan:
          lanV4.add(entry);
        case InterconnectAddressKind.lanV6:
          ulaV6.add(entry);
        case InterconnectAddressKind.ipv6:
          globalV6.add(entry);
        case InterconnectAddressKind.overlay:
          overlay.add(entry);
        case InterconnectAddressKind.public:
          if (a.type == InternetAddressType.IPv4) publicV4.add(entry);
        case InterconnectAddressKind.p2p:
        case null:
          break;
      }
    }
  }
  return InterconnectLocalNetwork(
    lanV4: lanV4,
    publicV4: publicV4,
    cgnatV4: cgnatV4,
    overlay: overlay,
    globalV6: globalV6,
    ulaV6: ulaV6,
    linkLocalV6: linkLocalV6,
  );
}

/// 读本机网卡并归类；枚举失败（沙箱 / 权限）→ 空。
Future<InterconnectLocalNetwork> readInterconnectLocalNetwork() async {
  try {
    return summarizeInterconnectLocalNetwork(
      await NetworkInterface.list(includeLinkLocal: true),
    );
  } on SocketException {
    return const InterconnectLocalNetwork();
  }
}

// ───────────────────────────── MAC ─────────────────────────────

/// 一张网卡的 MAC。
@immutable
class InterconnectMacInfo {
  const InterconnectMacInfo({required this.interfaceName, required this.mac});

  final String interfaceName;

  /// `AA:BB:CC:DD:EE:FF`（大写、冒号分隔）。
  final String mac;

  /// 本地管理位（首字节 bit1）置位：系统按网络随机生成的「私有地址」都是这类。
  bool get locallyAdministered => isLocallyAdministeredMac(mac);
}

/// 规范化 MAC（`-` / `:` 分隔、大小写不限）→ `AA:BB:CC:DD:EE:FF`；格式不对 → null。
String? normalizeMacAddress(String raw) {
  final String hex = raw.trim().replaceAll(RegExp('[-:.]'), '');
  if (!RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(hex)) return null;
  final String upper = hex.toUpperCase();
  if (upper == '000000000000') return null;
  return <String>[
    for (int i = 0; i < 12; i += 2) upper.substring(i, i + 2),
  ].join(':');
}

/// MAC 首字节的本地管理位（IEEE 802 U/L 位）是否置位。格式不对 → false。
bool isLocallyAdministeredMac(String mac) {
  final String? normalized = normalizeMacAddress(mac);
  if (normalized == null) return false;
  return (int.parse(normalized.substring(0, 2), radix: 16) & 0x02) != 0;
}

/// 解析 `getmac /v /fo csv /nh` 的输出：连接名 → MAC（没有物理地址的行跳过）。
/// Windows 上 [NetworkInterface.name] 就是连接名（「WLAN」「以太网」）。
Map<String, String> parseWindowsGetmacCsv(String output) {
  final Map<String, String> out = <String, String>{};
  for (final String line in const LineSplitter().convert(output)) {
    final List<String> cells = <String>[
      for (final RegExpMatch m in RegExp(r'"([^"]*)"').allMatches(line))
        m.group(1)!,
    ];
    if (cells.length < 3) continue;
    final String? mac = normalizeMacAddress(cells[2]);
    if (mac != null) out[cells[0]] = mac;
  }
  return out;
}

/// 解析 macOS `ifconfig <网卡>` 输出里的 `ether xx:xx:...` 行。
String? parseIfconfigEther(String output) {
  final RegExpMatch? m = RegExp(
    r'^\s*ether\s+([0-9a-fA-F:]{17})',
    multiLine: true,
  ).firstMatch(output);
  return m == null ? null : normalizeMacAddress(m.group(1)!);
}

/// 这个平台能不能读到网卡的真实 MAC（桌面能；Android 10+ / iOS 不给）。
bool get interconnectMacReadable =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 读 [interfaceName] 的 MAC（读不到 / 移动端 → null）。
Future<InterconnectMacInfo?> readInterconnectInterfaceMac(
  String interfaceName,
) async {
  try {
    String? mac;
    if (Platform.isWindows) {
      final ProcessResult r = await Process.run('getmac', const <String>[
        '/v',
        '/fo',
        'csv',
        '/nh',
      ]).timeout(const Duration(seconds: 5));
      if (r.exitCode == 0) {
        mac = parseWindowsGetmacCsv(r.stdout as String)[interfaceName];
      }
    } else if (Platform.isMacOS) {
      final ProcessResult r = await Process.run('/sbin/ifconfig', <String>[
        interfaceName,
      ]).timeout(const Duration(seconds: 5));
      if (r.exitCode == 0) mac = parseIfconfigEther(r.stdout as String);
    } else if (Platform.isLinux) {
      final File f = File('/sys/class/net/$interfaceName/address');
      if (f.existsSync()) mac = normalizeMacAddress(await f.readAsString());
    }
    if (mac == null) return null;
    return InterconnectMacInfo(interfaceName: interfaceName, mac: mac);
  } on Object {
    // 命令不存在 / 超时 / 沙箱拒绝：当作读不到，界面照样给教程。
    return null;
  }
}

// ───────────────────────────── 公网出口回显 ─────────────────────────────

/// 回显服务的地址（排行榜服务同一个 Worker，`GET /v1/ip`）。
const String kInterconnectIpEchoBaseUrl = kLeaderboardDefaultBaseUrl;

/// 经哪一族协议测出口。
enum InterconnectIpFamily { v4, v6 }

/// 一次出口回显的结局。
enum InterconnectPublicIpStatus {
  /// 回显到了出口地址。
  ok,

  /// 本机这一族连不出去（没有路由 / 连接被拒 / 超时）。
  noRoute,

  /// 判断不了（服务器没有这一族的 DNS 记录、离线、服务异常）。
  unknown,
}

@immutable
class InterconnectPublicIpResult {
  const InterconnectPublicIpResult(this.status, {this.ip, this.detail});

  const InterconnectPublicIpResult.unknown(String this.detail)
    : status = InterconnectPublicIpStatus.unknown,
      ip = null;

  final InterconnectPublicIpStatus status;
  final String? ip;

  /// 没回显到出口时的具体原因（DNS 没有这一族记录 / 连接被拒 / TLS 握手失败 / HTTP
  /// 状态码 / 应答畸形……的原文），界面照原样显示在对应行里，并写进诊断日志；回显到了
  /// 为 null。
  final String? detail;
}

/// 解析 `/v1/ip` 的应答体（`{"ip": "...", "family": 4|6}`）；不对 → null。
String? parseInterconnectIpEcho(String body, InterconnectIpFamily family) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final Object? ip = decoded['ip'];
  if (ip is! String) return null;
  final InternetAddress? parsed = InternetAddress.tryParse(ip);
  if (parsed == null) return null;
  final InternetAddressType want = family == InterconnectIpFamily.v4
      ? InternetAddressType.IPv4
      : InternetAddressType.IPv6;
  return parsed.type == want ? parsed.address : null;
}

/// 经 [family] 访问回显服务拿本机出口 IP。只解析这一族的记录并直连它（`findProxy`
/// 钉死 DIRECT：要的是本机真实出口，经代理测到的是代理的出口），TLS 仍按主机名校验、
/// 信任根走全应用唯一的 [createTrustedHttpClient]（随包 Mozilla 根，BUG-5994）。
///
/// 失败一律带原因返回（[InterconnectPublicIpResult.detail]）并写诊断：连不上 / 超时
/// 是「这一族没有出口」（[InterconnectPublicIpStatus.noRoute]），其余（DNS、TLS、HTTP、
/// 应答畸形）是「判断不了」（[InterconnectPublicIpStatus.unknown]）。
Future<InterconnectPublicIpResult> probeInterconnectPublicIp(
  InterconnectIpFamily family, {
  String baseUrl = kInterconnectIpEchoBaseUrl,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final InterconnectPublicIpResult result = await _probePublicIp(
    family,
    Uri.parse(baseUrl).resolve('/v1/ip'),
    timeout,
  );
  final String? detail = result.detail;
  if (detail != null) {
    engineLog.logDiagnostic('InterconnectPublicIp:${family.name}', detail);
  }
  return result;
}

Future<InterconnectPublicIpResult> _probePublicIp(
  InterconnectIpFamily family,
  Uri uri,
  Duration timeout,
) async {
  final List<InternetAddress> targets;
  try {
    targets = await InternetAddress.lookup(
      uri.host,
      type: family == InterconnectIpFamily.v4
          ? InternetAddressType.IPv4
          : InternetAddressType.IPv6,
    ).timeout(timeout);
  } on SocketException catch (e) {
    // 主机名没有这一族的记录 / 离线：判断不了，不能说成「没有出口」。
    return InterconnectPublicIpResult.unknown('DNS ${uri.host}: ${e.message}');
  } on TimeoutException {
    return InterconnectPublicIpResult.unknown('DNS ${uri.host}: timeout');
  }
  if (targets.isEmpty) {
    return InterconnectPublicIpResult.unknown('DNS ${uri.host}: no record');
  }
  final InternetAddress target = targets.first;
  final HttpClient io = createTrustedHttpClient()
    ..connectionTimeout = timeout
    ..findProxy = ((Uri _) => 'DIRECT')
    ..connectionFactory = (Uri url, String? proxyHost, int? proxyPort) async {
      final Future<Socket> socket = Socket.connect(
        target,
        url.port,
        timeout: timeout,
      ).then<Socket>((Socket raw) => SecureSocket.secure(raw, host: url.host));
      return ConnectionTask.fromSocket<Socket>(socket, () {});
    };
  try {
    final HttpClientRequest request = await io.getUrl(uri).timeout(timeout);
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(timeout);
    if (response.statusCode != 200) {
      return InterconnectPublicIpResult.unknown(
        'HTTP ${response.statusCode} from ${target.address}',
      );
    }
    final String? ip = parseInterconnectIpEcho(body, family);
    return ip == null
        ? InterconnectPublicIpResult.unknown('malformed echo body')
        : InterconnectPublicIpResult(InterconnectPublicIpStatus.ok, ip: ip);
  } on SocketException catch (e) {
    return InterconnectPublicIpResult(
      InterconnectPublicIpStatus.noRoute,
      detail: '${target.address}: ${e.message}',
    );
  } on TimeoutException {
    return InterconnectPublicIpResult(
      InterconnectPublicIpStatus.noRoute,
      detail: '${target.address}: timeout',
    );
  } on TlsException catch (e) {
    // 证书校验失败（中间人 / 证书异常）：判断不了，原因原样给出。
    return InterconnectPublicIpResult.unknown('TLS ${uri.host}: ${e.message}');
  } on HttpException catch (e) {
    return InterconnectPublicIpResult.unknown('HTTP ${uri.host}: ${e.message}');
  } on FormatException catch (e) {
    return InterconnectPublicIpResult.unknown('echo body: ${e.message}');
  } finally {
    io.close(force: true);
  }
}

// ───────────────────────────── UPnP WAN 口地址 ─────────────────────────────

/// SSDP 应答里的 `LOCATION:` 头（设备描述 XML 地址）。
Uri? parseSsdpLocation(String response) {
  final RegExpMatch? m = RegExp(
    r'^location:\s*(\S+)\s*$',
    multiLine: true,
    caseSensitive: false,
  ).firstMatch(response);
  return m == null ? null : Uri.tryParse(m.group(1)!);
}

/// 从网关设备描述 XML 里找 WANIPConnection / WANPPPConnection 服务的控制地址与
/// 服务类型（相对地址按 `URLBase` 或描述地址解析）。
({Uri control, String serviceType})? parseUpnpWanService(
  String xml,
  Uri location,
) {
  final RegExpMatch? base = RegExp(
    r'<URLBase>\s*([^<]+?)\s*</URLBase>',
    caseSensitive: false,
  ).firstMatch(xml);
  final Uri root = base == null
      ? location
      : (Uri.tryParse(base.group(1)!) ?? location);
  for (final RegExpMatch service in RegExp(
    r'<service>(.*?)</service>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(xml)) {
    final String body = service.group(1)!;
    final String? type = RegExp(
      r'<serviceType>\s*([^<]+?)\s*</serviceType>',
      caseSensitive: false,
    ).firstMatch(body)?.group(1);
    if (type == null ||
        !(type.contains(':WANIPConnection:') ||
            type.contains(':WANPPPConnection:'))) {
      continue;
    }
    final String? control = RegExp(
      r'<controlURL>\s*([^<]+?)\s*</controlURL>',
      caseSensitive: false,
    ).firstMatch(body)?.group(1);
    if (control == null) continue;
    return (control: root.resolve(control), serviceType: type);
  }
  return null;
}

/// `GetExternalIPAddress` SOAP 应答里的 `NewExternalIPAddress`（不是 IPv4 → null）。
String? parseUpnpExternalIp(String xml) {
  final String? raw = RegExp(
    r'<NewExternalIPAddress>\s*([^<]*?)\s*</NewExternalIPAddress>',
    caseSensitive: false,
  ).firstMatch(xml)?.group(1);
  if (raw == null) return null;
  final InternetAddress? a = InternetAddress.tryParse(raw);
  return a != null && a.type == InternetAddressType.IPv4 ? a.address : null;
}

/// 这个平台能不能发 SSDP 组播（iOS 要组播 entitlement，本 app 没申请）。
bool get interconnectUpnpSupported => !Platform.isIOS;

/// 向局域网里的路由器问它 WAN 口的 IPv4（UPnP IGD）。路由器没开 UPnP / 不应答 /
/// 平台不支持 → null。只发局域网组播与路由器本身的 HTTP 请求，不出局域网。
Future<String?> queryUpnpExternalIpv4({
  Duration timeout = const Duration(milliseconds: 2500),
}) async {
  if (!interconnectUpnpSupported) return null;
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final RawDatagramSocket s = socket;
    final Completer<Uri?> found = Completer<Uri?>();
    final StreamSubscription<RawSocketEvent> sub = s.listen((RawSocketEvent e) {
      if (e != RawSocketEvent.read) return;
      final Datagram? d = s.receive();
      if (d == null || found.isCompleted) return;
      final Uri? location = parseSsdpLocation(
        latin1.decode(d.data, allowInvalid: true),
      );
      if (location != null) found.complete(location);
    });
    for (final String st in const <String>[
      'urn:schemas-upnp-org:device:InternetGatewayDevice:1',
      'urn:schemas-upnp-org:service:WANIPConnection:1',
      'urn:schemas-upnp-org:service:WANPPPConnection:1',
    ]) {
      s.send(
        latin1.encode(
          'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: $st\r\n\r\n',
        ),
        InternetAddress('239.255.255.250'),
        1900,
      );
    }
    final Uri? location = await found.future.timeout(
      timeout,
      onTimeout: () => null,
    );
    await sub.cancel();
    if (location == null) return null;
    // 目标恒为局域网里的路由器（SSDP 应答的 LOCATION），钉死 DIRECT：走用户代理会把
    // 内网请求送到代理出口、到不了路由器。
    final http.Client client = IOClient(
      createTrustedHttpClient()..findProxy = ((Uri _) => 'DIRECT'),
    );
    try {
      final http.Response desc = await client
          .get(location)
          .timeout(const Duration(seconds: 3));
      if (desc.statusCode != 200) return null;
      final ({Uri control, String serviceType})? wan = parseUpnpWanService(
        desc.body,
        location,
      );
      if (wan == null) return null;
      final http.Response soap = await client
          .post(
            wan.control,
            headers: <String, String>{
              'Content-Type': 'text/xml; charset="utf-8"',
              'SOAPAction': '"${wan.serviceType}#GetExternalIPAddress"',
            },
            body:
                '<?xml version="1.0"?>'
                '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
                's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
                '<s:Body><u:GetExternalIPAddress xmlns:u="${wan.serviceType}"/>'
                '</s:Body></s:Envelope>',
          )
          .timeout(const Duration(seconds: 3));
      if (soap.statusCode != 200) return null;
      return parseUpnpExternalIp(soap.body);
    } finally {
      client.close();
    }
  } on Object catch (e) {
    // 组播被拦 / 路由器应答畸形：当作没开 UPnP（判定上按「判断不了路由器是不是大内网」
    // 处理），原因写诊断。
    engineLog.logDiagnostic('InterconnectUpnp', e);
    return null;
  } finally {
    socket?.close();
  }
}

/// IPv4 是否属于「不能从公网直接进来」的段：私网（10 / 172.16-31 / 192.168）或
/// 运营商大内网（100.64/10）。路由器 WAN 口拿到这类地址 = 上面还有一层 NAT。
bool isNonPublicIpv4(String ip) {
  final InternetAddress? a = InternetAddress.tryParse(ip);
  if (a == null || a.type != InternetAddressType.IPv4) return false;
  final List<int> r = a.rawAddress;
  return r[0] == 10 ||
      (r[0] == 172 && r[1] >= 16 && r[1] <= 31) ||
      (r[0] == 192 && r[1] == 168) ||
      (r[0] == 100 && r[1] >= 64 && r[1] <= 127);
}
