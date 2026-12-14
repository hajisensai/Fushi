// 互联网络检测的数据与判定：网卡归类（复用 host 地址集的分类）、MAC / 随机 MAC、出口
// 回显与 UPnP 应答解析、「换成新地址」的建议与落库纯函数、各项结论与需要处理的项数。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart';
import 'package:fushi/src/sync/interconnect_network_probe.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';

class _Nic implements NetworkInterface {
  _Nic(this.name, List<String> ips)
    : addresses = <InterfaceAddress>[
        for (final String ip in ips) _Addr(InternetAddress(ip)),
      ];

  @override
  final String name;

  // Dart 3.13 起 `NetworkInterface.addresses` 是 `List<InterfaceAddress>`。
  @override
  final List<InterfaceAddress> addresses;

  @override
  int get index => 0;
}

class _Addr implements InterfaceAddress {
  _Addr(this._a);

  final InternetAddress _a;

  @override
  int get prefixLength => _a.type == InternetAddressType.IPv4 ? 24 : 64;

  @override
  InternetAddress? get broadcast => null;

  @override
  InternetAddressType get type => _a.type;

  @override
  String get address => _a.address;

  @override
  String get host => _a.host;

  @override
  Uint8List get rawAddress => _a.rawAddress;

  @override
  bool get isLoopback => _a.isLoopback;

  @override
  bool get isLinkLocal => _a.isLinkLocal;

  @override
  bool get isMulticast => _a.isMulticast;

  @override
  Future<InternetAddress> reverse() => _a.reverse();
}

const String _pin = 'aa:bb:cc';

FushiClientUrl _row(
  String url, {
  String? hostId = 'desk',
  bool learned = false,
  String? fp = _pin,
  String? kind,
}) => FushiClientUrl(
  url: url,
  hostId: hostId,
  learned: learned,
  fingerprintSha256: fp,
  token: 'tok',
  deviceName: 'Desk',
  addressKind: kind,
);

InterconnectAddressCheck _ok(FushiClientUrl r, [int ms = 5]) =>
    InterconnectAddressCheck(
      row: r,
      reachable: true,
      latency: Duration(milliseconds: ms),
    );

InterconnectAddressCheck _dead(FushiClientUrl r) => InterconnectAddressCheck(
  row: r,
  reachable: false,
  failure: InterconnectAddressFailure.timeout,
);

InterconnectNetworkReport _report({
  List<InterconnectPeerCheck> peers = const <InterconnectPeerCheck>[],
  InterconnectLocalNetwork local = const InterconnectLocalNetwork(),
  InterconnectMacInfo? mac,
  bool macReadable = false,
  InterconnectPublicIpResult v4 = const InterconnectPublicIpResult.unknown(
    'test',
  ),
  InterconnectPublicIpResult v6 = const InterconnectPublicIpResult.unknown(
    'test',
  ),
  String? upnp,
  InterconnectP2pState p2p = InterconnectP2pState.available,
  bool hosting = false,
}) => InterconnectNetworkReport(
  checkedAt: DateTime(2026, 12, 10),
  elapsed: const Duration(seconds: 1),
  peers: peers,
  local: local,
  mac: mac,
  macReadable: macReadable,
  publicV4: v4,
  publicV6: v6,
  upnpExternalV4: upnp,
  p2p: p2p,
  hosting: hosting,
  port: 8766,
);

void main() {
  group('summarizeInterconnectLocalNetwork', () {
    test('按 host 地址集同一分类归好，并补链路本地 v6 与蜂窝网卡上的大内网地址', () {
      final InterconnectLocalNetwork n = summarizeInterconnectLocalNetwork(
        <NetworkInterface>[
          _Nic('WLAN', <String>[
            '192.168.1.23',
            'fe80::1',
            'fd00::23',
            '240e:1::23',
          ]),
          _Nic('Tailscale', <String>['100.101.1.2']),
          _Nic('rmnet_data0', <String>['100.71.3.4']),
          _Nic('vEthernet (WSL)', <String>['172.20.0.1', 'fe80::2']),
          _Nic('lo', <String>['127.0.0.1']),
          _Nic('ppp0', <String>['203.0.113.5']),
        ],
      );
      expect(n.lanV4.map((InterconnectLocalAddress a) => a.ip), <String>[
        '192.168.1.23',
      ]);
      expect(n.lanV4.single.interfaceName, 'WLAN');
      expect(n.linkLocalV6.single.ip, 'fe80::1', reason: '本机网桥上的不算');
      expect(n.ulaV6.single.ip, 'fd00::23');
      expect(n.globalV6.single.ip, '240e:1::23');
      expect(n.overlay.single.ip, '100.101.1.2');
      expect(n.cgnatV4.single.ip, '100.71.3.4');
      expect(n.publicV4.single.ip, '203.0.113.5');
    });

    test('非蜂窝网卡上的 100.64/10 仍按组网地址算（不误报大内网）', () {
      final InterconnectLocalNetwork n = summarizeInterconnectLocalNetwork(
        <NetworkInterface>[
          _Nic('tun0', <String>['100.64.0.9']),
        ],
      );
      expect(n.cgnatV4, isEmpty);
      expect(n.overlay.single.ip, '100.64.0.9');
    });
  });

  group('MAC', () {
    test('规范化 / 本地管理位', () {
      expect(normalizeMacAddress('3c-22-fb-01-02-03'), '3C:22:FB:01:02:03');
      expect(normalizeMacAddress('00-00-00-00-00-00'), isNull);
      expect(normalizeMacAddress('nope'), isNull);
      expect(isLocallyAdministeredMac('3C:22:FB:01:02:03'), isFalse);
      expect(isLocallyAdministeredMac('3E:22:FB:01:02:03'), isTrue);
      expect(isLocallyAdministeredMac('da:a1:19:00:00:01'), isTrue);
    });

    test('getmac CSV：连接名 → MAC，没有物理地址的行跳过', () {
      const String out =
          '"WLAN","Intel(R) Wi-Fi 6 AX201","3C-22-FB-01-02-03","\\Device\\Tcpip_{A}"\r\n'
          '"以太网","Realtek","N/A","Media disconnected"\r\n'
          '"Bluetooth","BT","3C-22-FB-01-02-04","Media disconnected"\r\n';
      expect(parseWindowsGetmacCsv(out), <String, String>{
        'WLAN': '3C:22:FB:01:02:03',
        'Bluetooth': '3C:22:FB:01:02:04',
      });
    });

    test('ifconfig 的 ether 行', () {
      const String out =
          'en0: flags=8863<UP> mtu 1500\n'
          '\toptions=6460<TSO4>\n'
          '\tether 5a:11:22:33:44:55\n'
          '\tinet 192.168.1.9 netmask 0xffffff00\n';
      expect(parseIfconfigEther(out), '5A:11:22:33:44:55');
      expect(parseIfconfigEther('lo0: flags'), isNull);
    });
  });

  group('出口回显 / UPnP 解析', () {
    test('回显只认对应族的合法地址', () {
      const String v4 = '{"ip":"203.0.113.7","family":4}';
      expect(
        parseInterconnectIpEcho(v4, InterconnectIpFamily.v4),
        '203.0.113.7',
      );
      expect(parseInterconnectIpEcho(v4, InterconnectIpFamily.v6), isNull);
      expect(
        parseInterconnectIpEcho(
          '{"ip":"2001:db8::1","family":6}',
          InterconnectIpFamily.v6,
        ),
        '2001:db8::1',
      );
      expect(
        parseInterconnectIpEcho('<html>', InterconnectIpFamily.v4),
        isNull,
      );
      expect(
        parseInterconnectIpEcho('{"ip":3}', InterconnectIpFamily.v4),
        isNull,
      );
    });

    test('SSDP LOCATION、设备描述里的 WAN 服务、外网地址', () {
      expect(
        parseSsdpLocation(
          'HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\n'
          'Location: http://192.168.1.1:5000/rootDesc.xml\r\n\r\n',
        ),
        Uri.parse('http://192.168.1.1:5000/rootDesc.xml'),
      );
      const String desc = '''
<root><device><serviceList>
<service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType><controlURL>/ctl/L3F</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
<controlURL>/ctl/IPConn</controlURL></service>
</serviceList></device></root>''';
      final ({Uri control, String serviceType})? wan = parseUpnpWanService(
        desc,
        Uri.parse('http://192.168.1.1:5000/rootDesc.xml'),
      );
      expect(wan?.control, Uri.parse('http://192.168.1.1:5000/ctl/IPConn'));
      expect(
        wan?.serviceType,
        'urn:schemas-upnp-org:service:WANIPConnection:1',
      );
      expect(
        parseUpnpExternalIp(
          '<s:Envelope><s:Body><u:GetExternalIPAddressResponse>'
          '<NewExternalIPAddress>100.71.3.4</NewExternalIPAddress>'
          '</u:GetExternalIPAddressResponse></s:Body></s:Envelope>',
        ),
        '100.71.3.4',
      );
      expect(isNonPublicIpv4('100.71.3.4'), isTrue);
      expect(isNonPublicIpv4('10.0.0.1'), isTrue);
      expect(isNonPublicIpv4('203.0.113.7'), isFalse);
    });
  });

  group('换成新地址', () {
    final FushiClientUrl dead = _row('https://192.168.1.40:8766');
    final FushiClientUrl p2p = _row('p2p://node', learned: true, kind: 'p2p');

    Future<InterconnectRelocationSuggestion?> find({
      required List<FushiClientUrl> group,
      required List<InterconnectAddressCheck> checks,
      List<FushiClientUrl>? all,
      List<FushiDevice> devices = const <FushiDevice>[],
      bool candidateOk = true,
      List<(String, String?)>? probed,
    }) => findInterconnectRelocation(
      group: group,
      checks: checks,
      all: all ?? group,
      lookup: (String hostId) async => devices,
      pinger: (FushiClientUrl r, String? hostId) async {
        probed?.add((r.url, r.fingerprintSha256));
        return InterconnectAddressCheck(row: r, reachable: candidateOk);
      },
    );

    FushiDevice device(String host, {bool tls = true, String id = 'desk'}) =>
        FushiDevice(
          name: 'Desk',
          host: host,
          port: 8766,
          deviceId: id,
          tlsEnabled: tls,
        );

    test('手输地址不通、局域网找到同 ID 新地址并用本组钉扎指纹核对通过 → 建议', () async {
      final List<(String, String?)> probed = <(String, String?)>[];
      final InterconnectRelocationSuggestion? s = await find(
        group: <FushiClientUrl>[dead, p2p],
        checks: <InterconnectAddressCheck>[_dead(dead), _ok(p2p)],
        devices: <FushiDevice>[
          device('192.168.1.57'),
          device('192.168.1.99', id: 'other'),
        ],
        probed: probed,
      );
      expect(s?.deadRow.url, dead.url);
      expect(s?.newUrl, 'https://192.168.1.57:8766');
      expect(s?.verified.learned, isFalse);
      expect(s?.verified.token, 'tok');
      expect(probed, <(String, String?)>[('https://192.168.1.57:8766', _pin)]);
    });

    test('核对不通 / 只有 learned 地址不通 / 新 URL 已归别的 host → 不建议', () async {
      expect(
        await find(
          group: <FushiClientUrl>[dead],
          checks: <InterconnectAddressCheck>[_dead(dead)],
          devices: <FushiDevice>[device('192.168.1.57')],
          candidateOk: false,
        ),
        isNull,
      );
      final FushiClientUrl learned = _row(
        'https://192.168.1.41:8766',
        learned: true,
      );
      expect(
        await find(
          group: <FushiClientUrl>[learned],
          checks: <InterconnectAddressCheck>[_dead(learned)],
          devices: <FushiDevice>[device('192.168.1.57')],
        ),
        isNull,
        reason: 'learned 地址由选路的重新定位自动处理',
      );
      expect(
        await find(
          group: <FushiClientUrl>[dead],
          checks: <InterconnectAddressCheck>[_dead(dead)],
          all: <FushiClientUrl>[
            dead,
            _row('https://192.168.1.57:8766', hostId: 'nas'),
          ],
          devices: <FushiDevice>[device('192.168.1.57')],
        ),
        isNull,
      );
    });

    test('明文新地址只替换本来就是明文的手输地址；https 新地址要求组里有钉扎指纹', () async {
      final FushiClientUrl plainDead = _row(
        'http://192.168.1.40:8766',
        fp: null,
      );
      expect(
        (await find(
          group: <FushiClientUrl>[plainDead],
          checks: <InterconnectAddressCheck>[_dead(plainDead)],
          devices: <FushiDevice>[device('192.168.1.57', tls: false)],
        ))?.newUrl,
        'http://192.168.1.57:8766',
      );
      expect(
        await find(
          group: <FushiClientUrl>[dead],
          checks: <InterconnectAddressCheck>[_dead(dead)],
          devices: <FushiDevice>[device('192.168.1.57', tls: false)],
        ),
        isNull,
        reason: 'https 行不降级成明文',
      );
      expect(
        await find(
          group: <FushiClientUrl>[plainDead],
          checks: <InterconnectAddressCheck>[_dead(plainDead)],
          devices: <FushiDevice>[device('192.168.1.57')],
        ),
        isNull,
        reason: '没有钉扎指纹就无法证明 https 新地址的身份',
      );
    });

    test('replaceInterconnectManualAddress：原位替换、并掉同 URL 的 learned 行、守归属', () {
      final FushiClientUrl learnedNew = _row(
        'https://192.168.1.57:8766',
        learned: true,
        kind: 'lan',
      );
      final FushiClientUrl other = _row('https://10.0.0.2:8766', hostId: 'nas');
      final FushiClientUrl verified = _row('https://192.168.1.57:8766');
      final List<FushiClientUrl> out = replaceInterconnectManualAddress(
        <FushiClientUrl>[other, dead, learnedNew, p2p],
        deadUrl: dead.url,
        verified: verified,
      );
      expect(out.map((FushiClientUrl u) => u.url), <String>[
        other.url,
        'https://192.168.1.57:8766',
        p2p.url,
      ]);
      expect(out[1].learned, isFalse);
      expect(out[1].token, 'tok');
      expect(out[1].hostId, 'desk');

      final List<FushiClientUrl> list = <FushiClientUrl>[dead];
      expect(
        identical(
          replaceInterconnectManualAddress(
            list,
            deadUrl: 'https://gone',
            verified: verified,
          ),
          list,
        ),
        isTrue,
      );
      final List<FushiClientUrl> owned = <FushiClientUrl>[
        dead,
        _row('https://192.168.1.57:8766', hostId: 'nas'),
      ];
      expect(
        identical(
          replaceInterconnectManualAddress(
            owned,
            deadUrl: dead.url,
            verified: verified,
          ),
          owned,
        ),
        isTrue,
      );
    });
  });

  group('结论', () {
    final InterconnectLocalNetwork lanOnly = InterconnectLocalNetwork(
      lanV4: <InterconnectLocalAddress>[
        InterconnectLocalAddress(
          interfaceName: 'WLAN',
          address: InternetAddress('192.168.1.23'),
        ),
      ],
      linkLocalV6: <InterconnectLocalAddress>[
        InterconnectLocalAddress(
          interfaceName: 'WLAN',
          address: InternetAddress('fe80::1'),
        ),
      ],
    );

    test('公网 IPv4：路由器 WAN 口是大内网 / 是出口 / 没开 UPnP', () {
      const InterconnectPublicIpResult egress = InterconnectPublicIpResult(
        InterconnectPublicIpStatus.ok,
        ip: '203.0.113.7',
      );
      expect(
        _report(local: lanOnly, v4: egress, upnp: '100.71.3.4').v4Verdict,
        InterconnectPublicV4Verdict.carrierNat,
      );
      expect(
        _report(local: lanOnly, v4: egress, upnp: '203.0.113.7').v4Verdict,
        InterconnectPublicV4Verdict.routerPublic,
      );
      expect(
        _report(local: lanOnly, v4: egress).v4Verdict,
        InterconnectPublicV4Verdict.behindRouter,
      );
      expect(
        _report(local: lanOnly).v4Verdict,
        InterconnectPublicV4Verdict.unknown,
      );
    });

    test('IPv6：只有本地地址 / 有全局但连不出去 / 正常', () {
      expect(
        _report(local: lanOnly).v6Verdict,
        InterconnectV6Verdict.localOnly,
      );
      final InterconnectLocalNetwork v6 = InterconnectLocalNetwork(
        globalV6: <InterconnectLocalAddress>[
          InterconnectLocalAddress(
            interfaceName: 'WLAN',
            address: InternetAddress('240e::1'),
          ),
        ],
      );
      expect(
        _report(
          local: v6,
          v6: const InterconnectPublicIpResult(
            InterconnectPublicIpStatus.noRoute,
          ),
        ).v6Verdict,
        InterconnectV6Verdict.globalNoRoute,
      );
      expect(_report(local: v6).v6Verdict, InterconnectV6Verdict.global);
    });

    test('随机 MAC 只在读得到 MAC 时判断', () {
      const InterconnectMacInfo random = InterconnectMacInfo(
        interfaceName: 'WLAN',
        mac: '3E:22:FB:01:02:03',
      );
      expect(
        _report(mac: random, macReadable: true).macVerdict,
        InterconnectMacVerdict.randomized,
      );
      expect(
        _report(macReadable: false).macVerdict,
        InterconnectMacVerdict.unreadable,
      );
    });

    test('在外面能否连回家：主机看本机；客户端看配对设备的地址种类与本机 P2P', () {
      expect(
        _report(local: lanOnly, hosting: true).remoteVerdict,
        InterconnectRemoteVerdict.p2p,
      );
      expect(
        _report(
          local: lanOnly,
          hosting: true,
          p2p: InterconnectP2pState.unavailable,
        ).remoteVerdict,
        InterconnectRemoteVerdict.no,
      );
      final FushiClientUrl tunnel = _row('p2p://n', learned: true, kind: 'p2p');
      final InterconnectPeerCheck peer = InterconnectPeerCheck(
        name: 'Desk',
        rows: <FushiClientUrl>[tunnel],
        addresses: <InterconnectAddressCheck>[_ok(tunnel)],
      );
      expect(
        _report(peers: <InterconnectPeerCheck>[peer]).remoteVerdict,
        InterconnectRemoteVerdict.p2p,
      );
      expect(_report().remoteVerdict, InterconnectRemoteVerdict.unknown);
    });

    test('需要处理的项数 = 红 + 黄', () {
      final FushiClientUrl d = _row('https://192.168.1.40:8766');
      final InterconnectPeerCheck deadPeer = InterconnectPeerCheck(
        name: 'Desk',
        rows: <FushiClientUrl>[d],
        addresses: <InterconnectAddressCheck>[_dead(d)],
      );
      // 设备不通（红）+ IPv6 只有本地地址（红）+ 客户端没有远程路径（红）。
      expect(
        _report(
          local: lanOnly,
          peers: <InterconnectPeerCheck>[deadPeer],
        ).issueCount,
        3,
      );
    });
  });

  test('runInterconnectNetworkCheck：按 host 分组逐地址探测，带出建议与本机各项', () async {
    final FushiClientUrl dead = _row('https://192.168.1.40:8766');
    final FushiClientUrl mac = _row(
      'https://[fd00::12]:8766',
      hostId: 'mac',
      learned: true,
      kind: 'lanV6',
    );
    final InterconnectNetworkReport r = await runInterconnectNetworkCheck(
      InterconnectNetworkCheckDeps(
        readPeers: () async => <FushiClientUrl>[dead, mac],
        isHosting: () async => true,
        readPort: () async => 8766,
        readLocalNetwork: () async => const InterconnectLocalNetwork(),
        readMac: (String _) async => null,
        macReadable: () => false,
        probePublicIp: (InterconnectIpFamily f) async =>
            const InterconnectPublicIpResult.unknown('test'),
        queryUpnp: () async => null,
        probeP2p: () async => InterconnectP2pState.available,
        pinger: (FushiClientUrl row, String? hostId) async =>
            row.url == dead.url
            ? _dead(row)
            : InterconnectAddressCheck(
                row: row,
                reachable: true,
                latency: const Duration(milliseconds: 12),
              ),
        lanLookup: (String hostId) async => <FushiDevice>[
          if (hostId == 'desk')
            FushiDevice(
              name: 'Desk',
              host: '192.168.1.57',
              port: 8766,
              deviceId: 'desk',
              tlsEnabled: true,
            ),
        ],
      ),
    );
    expect(r.peers, hasLength(2));
    expect(r.peers.first.tone, InterconnectCheckTone.error);
    expect(r.peers.first.suggestion?.newUrl, 'https://192.168.1.57:8766');
    expect(r.peers.last.best?.latency, const Duration(milliseconds: 12));
    expect(r.peerOwning('https://[fd00::12]:8766')?.name, 'Desk');
    expect(r.hosting, isTrue);
    expect(r.port, 8766);
  });
}
