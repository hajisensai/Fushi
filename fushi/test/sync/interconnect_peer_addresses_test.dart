import 'dart:convert';
import 'package:fushi_engine/sync/host_identity.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_lan_relocation.dart';
import 'package:fushi/src/sync/interconnect_p2p_app.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_p2p.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:http/http.dart' as http;

import 'temp_dir_cleanup.dart';
import '../support/app_host_test_assembly.dart';

/// 互联「对端 = 同一 hostId 的一组地址」（docs/specs/2026-09-28-interconnect-remote-reach.md
/// §1/§2）：分组、组内并发裁决、学习合并、身份核对。
HostIdentityBook<FushiClientUrl> _book(List<FushiClientUrl> rows) =>
    HostIdentityBook<FushiClientUrl>(rows, fallbackToken: null);

void main() {
  FushiClientUrl url(String u, {String? host, bool learned = false}) =>
      FushiClientUrl(url: u, hostId: host, learned: learned);

  setUp(resetInterconnectRaceCache);

  group('groupInterconnectPeers / representatives', () {
    test('老条目（无 hostId）各自成组，顺序不变', () {
      final List<List<FushiClientUrl>> groups = groupInterconnectPeers(
        <FushiClientUrl>[url('http://a:1'), url('http://b:1')],
      );
      expect(groups.map((List<FushiClientUrl> g) => g.single.url), <String>[
        'http://a:1',
        'http://b:1',
      ]);
    });

    test('同 hostId 归一组，按首次出现排组', () {
      final List<List<FushiClientUrl>> groups =
          groupInterconnectPeers(<FushiClientUrl>[
            url('http://a1:1', host: 'A'),
            url('http://b:1'),
            url('http://a2:1', host: 'A'),
          ]);
      expect(groups, hasLength(2));
      expect(groups[0].map((FushiClientUrl u) => u.url), <String>[
        'http://a1:1',
        'http://a2:1',
      ]);
    });

    test('身份代表取组内第一条手输条目（learned 会随 host 换 IP 被删）', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[
        url('http://192.168.1.5:1', host: 'A', learned: true),
        url('https://home.example', host: 'A'),
      ];
      expect(
        interconnectPeerRepresentatives(_book(list)).single.url,
        'https://home.example',
      );
      expect(
        interconnectPeerRepresentativeOf(
          _book(list),
          'http://192.168.1.5:1',
        )?.url,
        'https://home.example',
      );
      expect(
        interconnectPeerRepresentativeOf(_book(list), 'http://x:1'),
        isNull,
      );
    });
  });

  group('raceInterconnectHostAddresses', () {
    test('高优先级成功即胜出，即便低优先级先回', () async {
      final Completer<bool> high = Completer<bool>();
      final Completer<bool> low = Completer<bool>();
      final Future<FushiClientUrl?> result = raceInterconnectHostAddresses(
        <FushiClientUrl>[url('http://lan:1'), url('http://v6:1')],
        probe: (FushiClientUrl c, String? _) =>
            c.url == 'http://lan:1' ? high.future : low.future,
        grace: const Duration(seconds: 30),
      );
      low.complete(true);
      high.complete(true);
      expect((await result)?.url, 'http://lan:1');
    });

    test('高优先级迟迟不回：低优先级成功后只再等宽限期', () async {
      final Stopwatch sw = Stopwatch()..start();
      final FushiClientUrl? winner = await raceInterconnectHostAddresses(
        <FushiClientUrl>[url('http://lan:1'), url('http://v6:1')],
        probe: (FushiClientUrl c, String? _) => c.url == 'http://lan:1'
            ? Completer<bool>()
                  .future // 永不返回（死地址还在等超时）
            : Future<bool>.value(true),
        grace: const Duration(milliseconds: 20),
      );
      expect(winner?.url, 'http://v6:1');
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('高优先级失败：立即采用下一个成功者', () async {
      final FushiClientUrl? winner = await raceInterconnectHostAddresses(
        <FushiClientUrl>[url('http://lan:1'), url('http://v6:1')],
        probe: (FushiClientUrl c, String? _) =>
            Future<bool>.value(c.url == 'http://v6:1'),
        grace: const Duration(seconds: 30),
      );
      expect(winner?.url, 'http://v6:1');
    });

    test('全部失败 → null；探测抛异常按失败处理', () async {
      final FushiClientUrl? winner = await raceInterconnectHostAddresses(
        <FushiClientUrl>[url('http://a:1'), url('http://b:1')],
        probe: (FushiClientUrl c, String? _) => c.url == 'http://a:1'
            ? Future<bool>.value(false)
            : Future<bool>.error(const SocketException('boom')),
      );
      expect(winner, isNull);
    });
  });

  group('rankInterconnectCandidates', () {
    test('单地址组（含全部老条目）原样、不探测', () async {
      int probes = 0;
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        <FushiClientUrl>[url('http://a:1'), url('http://b:1')],
        probe: (FushiClientUrl c, String? _) async {
          probes++;
          return true;
        },
      );
      expect(ranked.map((FushiClientUrl u) => u.url), <String>[
        'http://a:1',
        'http://b:1',
      ]);
      expect(probes, 0);
    });

    test('组内可达者排到组首、组间顺序保持；结果缓存复用', () async {
      int probes = 0;
      Future<bool> probe(FushiClientUrl c, String? hostId) async {
        probes++;
        expect(hostId, 'A');
        return c.url == 'http://v6:1';
      }

      final List<FushiClientUrl> list = <FushiClientUrl>[
        url('http://lan:1', host: 'A'),
        url('http://other:1'),
        url('http://v6:1', host: 'A', learned: true),
      ];
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        list,
        probe: probe,
      );
      // lan:1 是明文、核对没通过：扣下（V-B4），不再当后备候选。
      expect(ranked.map((FushiClientUrl u) => u.url), <String>[
        'http://v6:1',
        'http://other:1',
      ]);
      expect(probes, 2);

      await rankInterconnectCandidates(list, probe: probe);
      expect(probes, 2, reason: '30 秒内复用上次胜出地址');
    });

    test('命中缓存不续期：TTL 从真正选路那次算起，到期重选', () async {
      DateTime clock = DateTime(2026, 11, 10, 12);
      int probes = 0;
      Future<bool> probe(FushiClientUrl c, String? hostId) async {
        probes++;
        return c.url == 'http://v6:1';
      }

      final List<FushiClientUrl> list = <FushiClientUrl>[
        url('http://lan:1', host: 'A'),
        url('http://v6:1', host: 'A', learned: true),
      ];
      Future<void> rank() =>
          rankInterconnectCandidates(list, probe: probe, now: () => clock);

      await rank();
      expect(probes, 2);
      clock = clock.add(const Duration(seconds: 20));
      await rank();
      expect(probes, 2, reason: '20 秒：命中缓存');
      clock = clock.add(const Duration(seconds: 20));
      await rank();
      expect(probes, 4, reason: '距真正选路 40 秒：缓存已过期必须重选，命中不得把 TTL 续上');
    });
  });

  group('原生库 fushi_p2p 加载不了：选路把错误抛给调用方，不当成「没有 p2p 候选」', () {
    final String p2pUrl = 'p2p://${'b' * 64}';
    tearDown(() => setInterconnectP2pResolver(null));

    void installBrokenLibrary() {
      setInterconnectP2pResolver(
        (FushiClientUrl c) async => throw NativeLibraryUnavailableError(
          'fushi_p2p',
          'cannot load fushi_p2p',
          attempts: const <String>['fushi_p2p.dll: not found'],
        ),
      );
    }

    test('直连全死、要建隧道时：抛 NativeLibraryUnavailableError', () async {
      installBrokenLibrary();
      await expectLater(
        rankInterconnectCandidates(<FushiClientUrl>[
          url('http://lan:1', host: 'H'),
          url(p2pUrl, host: 'H', learned: true),
        ], probe: (FushiClientUrl c, String? hostId) async => false),
        throwsA(isA<NativeLibraryUnavailableError>()),
      );
    });

    test('只有一条 p2p 地址的组（不探测、直接换转发口）：同样抛', () async {
      installBrokenLibrary();
      await expectLater(
        rankInterconnectCandidates(<FushiClientUrl>[
          url(p2pUrl, host: 'H', learned: true),
        ], probe: (FushiClientUrl c, String? hostId) async => true),
        throwsA(isA<NativeLibraryUnavailableError>()),
      );
    });
  });

  group('V-B4：明文地址拿凭据前必须当场核对 hostId', () {
    final String p2pUrl = 'p2p://${'a' * 64}';
    tearDown(() => setInterconnectP2pResolver(null));

    List<String> urlsOf(List<FushiClientUrl> list) =>
        list.map((FushiClientUrl u) => u.url).toList();

    test('单条明文组核对失败：扣下，不原样返回', () async {
      final ({List<FushiClientUrl> ranked, int withheld}) result =
          await rankInterconnectCandidatesDetailed(<FushiClientUrl>[
            url('http://lan:1', host: 'H'),
          ], probe: (FushiClientUrl c, String? hostId) async => false);
      expect(result.ranked, isEmpty);
      expect(result.withheld, 1);
    });

    test('明文核对失败、https 钉扎成功：只留 https', () async {
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        <FushiClientUrl>[
          url('http://lan:1', host: 'H'),
          const FushiClientUrl(
            url: 'https://wan:1',
            hostId: 'H',
            fingerprintSha256: 'ab',
          ),
        ],
        probe: (FushiClientUrl c, String? hostId) async =>
            c.url == 'https://wan:1',
      );
      expect(urlsOf(ranked), <String>['https://wan:1']);
    });

    test('单条明文组核对通过：保留', () async {
      final ({List<FushiClientUrl> ranked, int withheld}) result =
          await rankInterconnectCandidatesDetailed(<FushiClientUrl>[
            url('http://lan:1', host: 'H'),
          ], probe: (FushiClientUrl c, String? hostId) async => hostId == 'H');
      expect(urlsOf(result.ranked), <String>['http://lan:1']);
      expect(result.withheld, 0);
    });

    test('缓存窗口内沿用本轮核对通过的明文地址集', () async {
      bool lanOk = true;
      int probes = 0;
      Future<bool> probe(FushiClientUrl c, String? hostId) async {
        probes++;
        if (c.url == 'http://lan:1') {
          // LAN 稍后才回、但在宽限期内：仍按优先级胜出，VPN 也已核对通过。
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return lanOk;
        }
        return true;
      }

      final List<FushiClientUrl> list = <FushiClientUrl>[
        url('http://lan:1', host: 'H'),
        url('http://vpn:1', host: 'H'),
      ];
      expect(
        urlsOf(await rankInterconnectCandidates(list, probe: probe)),
        <String>['http://lan:1', 'http://vpn:1'],
      );
      lanOk = false;
      final List<String> second = urlsOf(
        await rankInterconnectCandidates(list, probe: probe),
      );
      expect(probes, 2, reason: '30 秒内命中缓存，不再探测');
      expect(second, contains('http://vpn:1'));
    });

    test('死明文 LAN + P2P 隧道：转发口在竞速与缓存命中时都保留', () async {
      // 真实装配路径：转发口由（假）端点开出，反查映射随口登记在 engine。
      final InterconnectP2pNode node = InterconnectP2pNode.forTesting(
        _FakeP2pPort(),
        'self',
      );
      final InterconnectP2pRuntime runtime = InterconnectP2pRuntime(
        loadSecret: () async => null,
        saveSecret: (String _) async {},
        loadRelayUrls: () async => const <String>[],
      )..debugInstall(node);
      bindInterconnectP2pClient(runtime);
      addTearDown(() async {
        await node.close();
        debugResetAppInterconnectP2p();
      });
      Future<bool> probe(FushiClientUrl c, String? hostId) async =>
          c.url == 'http://127.0.0.1:5001';
      final List<FushiClientUrl> list = <FushiClientUrl>[
        url('http://lan:1', host: 'H'),
        url(p2pUrl, host: 'H'),
      ];

      final ({List<FushiClientUrl> ranked, int withheld}) first =
          await rankInterconnectCandidatesDetailed(list, probe: probe);
      expect(urlsOf(first.ranked), <String>['http://127.0.0.1:5001']);
      expect(first.withheld, 1);
      expect(interconnectPersistedUrl('http://127.0.0.1:5001'), p2pUrl);

      final ({List<FushiClientUrl> ranked, int withheld}) cached =
          await rankInterconnectCandidatesDetailed(list, probe: probe);
      expect(urlsOf(cached.ranked), <String>['http://127.0.0.1:5001']);
      expect(cached.withheld, 1);
    });

    test('老条目（无 hostId）语义不变：不探测、不扣', () async {
      int probes = 0;
      final ({List<FushiClientUrl> ranked, int withheld}) result =
          await rankInterconnectCandidatesDetailed(
            <FushiClientUrl>[url('http://old:1')],
            probe: (FushiClientUrl c, String? hostId) async {
              probes++;
              return false;
            },
          );
      expect(urlsOf(result.ranked), <String>['http://old:1']);
      expect(result.withheld, 0);
      expect(probes, 0);
    });
  });

  // BUG-5068（反馈 MDzxg3SNQc）：电脑改连手机热点后，手机存着的地址全是旧网段的，
  // 选路只拨存量地址 → 全超时 → No reachable。存量直连全不通时必须先按 hostId 在
  // 局域网上重新定位，核对身份后选中并学到新地址。
  group('局域网重新定位（BUG-5068）', () {
    const String fp = 'AA:BB:CC';
    const String hotspot = 'https://192.168.43.10:38765';
    final List<FushiClientUrl> stale = <FushiClientUrl>[
      const FushiClientUrl(
        url: 'https://192.168.31.36:38765',
        hostId: 'H',
        fingerprintSha256: fp,
        token: 'tok',
        deviceName: 'Desk PC',
      ),
      const FushiClientUrl(
        url: 'https://172.19.83.237:38765',
        hostId: 'H',
        fingerprintSha256: fp,
        token: 'tok',
        learned: true,
      ),
    ];

    tearDown(setInterconnectLanRelocation);

    test('存量全失效 + mDNS 给出新地址：选中它、带本组指纹核对、落库学到', () async {
      final List<String> asked = <String>[];
      final List<FushiClientUrl> persisted = <FushiClientUrl>[];
      setInterconnectLanRelocation(
        relocator: (String hostId) async {
          asked.add(hostId);
          return <String>[hotspot];
        },
        sink: (FushiClientUrl v) async => persisted.add(v),
      );
      final List<(String, String?, String?)> probed =
          <(String, String?, String?)>[];
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        stale,
        probe: (FushiClientUrl c, String? hostId) async {
          probed.add((c.url, hostId, c.fingerprintSha256));
          return c.url == hotspot && hostId == 'H';
        },
      );
      expect(asked, <String>['H']);
      expect(ranked.first.url, hotspot);
      expect(probed.where((e) => e.$1 == hotspot).single, (
        hotspot,
        'H',
        fp,
      ), reason: '新地址必须用本组钉扎的指纹 + hostId 去核对');
      final FushiClientUrl learned = persisted.single;
      expect(learned.url, hotspot);
      expect(learned.hostId, 'H');
      expect(learned.token, 'tok');
      expect(learned.fingerprintSha256, fp);
      expect(learned.learned, isTrue);

      final List<FushiClientUrl> merged = mergeRelocatedInterconnectAddress(
        stale,
        learned,
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        'https://192.168.31.36:38765',
        'https://172.19.83.237:38765',
        hotspot,
      ]);
      expect(
        interconnectPeerRepresentatives(_book(merged)).single.url,
        stale.first.url,
      );
    });

    test('应答方 hostId 不符：不选、不学', () async {
      final List<FushiClientUrl> persisted = <FushiClientUrl>[];
      setInterconnectLanRelocation(
        relocator: (String hostId) async => <String>[hotspot],
        sink: (FushiClientUrl v) async => persisted.add(v),
      );
      // 热点地址上应答的是另一台 Fushi host（自报 OTHER）。
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        stale,
        probe: (FushiClientUrl c, String? hostId) async =>
            c.url == hotspot && hostId == 'OTHER',
      );
      expect(ranked.map((FushiClientUrl u) => u.url), isNot(contains(hotspot)));
      expect(persisted, isEmpty);
    });

    test('存量地址还通：不浏览局域网', () async {
      int asked = 0;
      setInterconnectLanRelocation(
        relocator: (String hostId) async {
          asked++;
          return <String>[hotspot];
        },
      );
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        stale,
        probe: (FushiClientUrl c, String? hostId) async =>
            c.url == stale.first.url,
      );
      expect(ranked.first.url, stale.first.url);
      expect(asked, 0);
    });

    test('单条 https 组也会被探测：唯一旧地址失效时照样重新定位', () async {
      setInterconnectLanRelocation(
        relocator: (String hostId) async => <String>[hotspot],
      );
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        <FushiClientUrl>[stale.first],
        probe: (FushiClientUrl c, String? hostId) async => c.url == hotspot,
      );
      expect(ranked.first.url, hotspot);
    });

    test('明文 host（组里没有钉扎指纹）不重新定位；mDNS 给的明文地址不用', () async {
      int asked = 0;
      setInterconnectLanRelocation(
        relocator: (String hostId) async {
          asked++;
          return <String>['http://192.168.43.10:38765'];
        },
      );
      final ({List<FushiClientUrl> ranked, int withheld}) plain =
          await rankInterconnectCandidatesDetailed(<FushiClientUrl>[
            url('http://192.168.31.36:38765', host: 'P'),
          ], probe: (FushiClientUrl c, String? hostId) async => false);
      expect(asked, 0, reason: '没有可证明身份的指纹，不去找');
      expect(plain.ranked, isEmpty);

      resetInterconnectRaceCache();
      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        stale,
        probe: (FushiClientUrl c, String? hostId) async =>
            c.url.startsWith('http://'),
      );
      expect(asked, 1);
      expect(
        ranked.map((FushiClientUrl u) => u.url),
        isNot(contains('http://192.168.43.10:38765')),
        reason: '明文地址不学也不拿凭据',
      );
    });

    test('mergeRelocatedInterconnectAddress 守地址归属闸', () {
      const FushiClientUrl verified = FushiClientUrl(
        url: hotspot,
        hostId: 'H',
        fingerprintSha256: fp,
        token: 'tok',
        learned: true,
      );
      // URL 已在列表里（归另一台 host）：一律不动。
      final List<FushiClientUrl> owned = <FushiClientUrl>[
        ...stale,
        const FushiClientUrl(url: hotspot, hostId: 'OTHER', token: 'x'),
      ];
      expect(
        identical(mergeRelocatedInterconnectAddress(owned, verified), owned),
        isTrue,
      );
      // 这台 host 已被删掉：不加回来。
      final List<FushiClientUrl> gone = <FushiClientUrl>[
        url('https://a:1', host: 'Z'),
      ];
      expect(
        identical(mergeRelocatedInterconnectAddress(gone, verified), gone),
        isTrue,
      );
      // 组里钉的是另一张证书：不并入。
      final List<FushiClientUrl> otherCert = <FushiClientUrl>[
        stale.first.copyWith(fingerprintSha256: 'DD:EE'),
      ];
      expect(
        identical(
          mergeRelocatedInterconnectAddress(otherCert, verified),
          otherCert,
        ),
        isTrue,
      );
      // token 取组里此刻那一份（中途重新配对换过）。
      final List<FushiClientUrl> rotated = <FushiClientUrl>[
        stale.first.copyWith(token: 'new-tok'),
      ];
      expect(
        mergeRelocatedInterconnectAddress(rotated, verified).last.token,
        'new-tok',
      );
    });
  });

  group('mergeLearnedHostAddresses', () {
    const List<InterconnectHostAddress> published = <InterconnectHostAddress>[
      InterconnectHostAddress(
        url: 'https://192.168.1.5:38765',
        kind: InterconnectAddressKind.lan,
      ),
      InterconnectHostAddress(
        url: 'https://[2408::5]:38765',
        kind: InterconnectAddressKind.ipv6,
      ),
      InterconnectHostAddress(url: _p2pNode, kind: InterconnectAddressKind.p2p),
    ];

    test('锚点标 hostId；新地址按优先级插入，继承 token 与指纹；p2p 默认不收', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          const FushiClientUrl(
            url: 'https://home.example',
            token: 'T',
            fingerprintSha256: 'aa:bb',
          ),
          url('http://other:1'),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: published,
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        'https://192.168.1.5:38765',
        'https://[2408::5]:38765',
        'https://home.example',
        'http://other:1',
      ]);
      expect(merged[2].hostId, 'A');
      expect(merged[2].learned, isFalse);
      expect(merged[0].learned, isTrue);
      expect(merged[0].token, 'T');
      expect(merged[0].fingerprintSha256, 'aa:bb');
      expect(merged[0].addressKind, 'lan');
      expect(merged[3].hostId, isNull, reason: '别的 host 不受影响');
    });

    // IPv6 隐私扩展：同一 /64 下的轮换临时地址只学一条，且沿用已有那条。
    const List<InterconnectHostAddress> rotating = <InterconnectHostAddress>[
      InterconnectHostAddress(
        url: 'https://[2408:821b:9a33:8900:a0dd:9f4f:3182:af78]:38765',
        kind: InterconnectAddressKind.ipv6,
      ),
      InterconnectHostAddress(
        url: 'https://[2408:821b:9a33:8900:7cbb:3de6:be5e:8b48]:38765',
        kind: InterconnectAddressKind.ipv6,
      ),
      InterconnectHostAddress(
        url: 'https://[2408:821b:9a33:8900:619b:53b8:b632:f11]:38765',
        kind: InterconnectAddressKind.ipv6,
      ),
      InterconnectHostAddress(
        url: 'https://[2408:821b:9a33:8901::1]:38765',
        kind: InterconnectAddressKind.ipv6,
      ),
    ];

    test('同 /64 前缀的轮换 IPv6 只学一条（不同前缀各留一条）', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[url('https://home.example')],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: rotating,
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        'https://[2408:821b:9a33:8900:a0dd:9f4f:3182:af78]:38765',
        'https://[2408:821b:9a33:8901::1]:38765',
        'https://home.example',
      ]);
    });

    test('已堆积的同前缀 learned 地址收敛成一条，且沿用列表里已有的那条', () {
      FushiClientUrl learnedAt(int i) => FushiClientUrl(
        url: rotating[i].url,
        hostId: 'A',
        learned: true,
        addressKind: 'ipv6',
      );
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          learnedAt(2),
          learnedAt(0),
          learnedAt(1),
          url('https://home.example', host: 'A'),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: rotating.sublist(0, 3),
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        rotating[2].url,
        'https://home.example',
      ]);
      // 再刷一次不翻来覆去。
      expect(
        mergeLearnedHostAddresses(
          merged,
          anchorUrl: 'https://home.example',
          hostId: 'A',
          addresses: rotating.sublist(0, 3),
        ).map((FushiClientUrl u) => u.url),
        merged.map((FushiClientUrl u) => u.url),
      );
    });

    test('collapseRotatingIpv6Addresses 不动 IPv4 / 域名 / p2p，端口不同不合并', () {
      const List<InterconnectHostAddress> mixed = <InterconnectHostAddress>[
        InterconnectHostAddress(
          url: 'https://192.168.1.5:38765',
          kind: InterconnectAddressKind.lan,
        ),
        InterconnectHostAddress(
          url: 'https://[2408::5]:38765',
          kind: InterconnectAddressKind.ipv6,
        ),
        InterconnectHostAddress(
          url: 'https://[2408::6]:38766',
          kind: InterconnectAddressKind.ipv6,
        ),
        InterconnectHostAddress(
          url: 'https://home.example',
          kind: InterconnectAddressKind.public,
        ),
        InterconnectHostAddress(
          url: _p2pNode,
          kind: InterconnectAddressKind.p2p,
        ),
      ];
      expect(collapseRotatingIpv6Addresses(mixed), mixed);
    });

    test('明文 http 地址一律不学（学到的 LAN 地址换网可能是别人的机器）', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[url('https://home.example')],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[
          InterconnectHostAddress(
            url: 'http://192.168.1.5:38765',
            kind: InterconnectAddressKind.lan,
          ),
          InterconnectHostAddress(
            url: 'http://[2408::5]:38765',
            kind: InterconnectAddressKind.ipv6,
          ),
        ],
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        'https://home.example',
      ]);
    });

    test('host 不再公布的 learned 地址被删；手输条目永不删', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          url('https://10.0.0.9:38765', host: 'A', learned: true),
          url('http://192.168.9.9:38765', host: 'A'),
          url('https://home.example', host: 'A'),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[],
      );
      expect(merged.map((FushiClientUrl u) => u.url), <String>[
        'http://192.168.9.9:38765',
        'https://home.example',
      ]);
    });

    test('手输的同一地址被 host 公布且证书指纹相同 → 归入该组（不重复添加）', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          const FushiClientUrl(
            url: 'https://192.168.1.5:38765',
            fingerprintSha256: 'AA:BB',
          ),
          const FushiClientUrl(
            url: 'https://home.example',
            fingerprintSha256: 'aa:bb',
          ),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: published.take(1).toList(),
      );
      expect(merged, hasLength(2));
      expect(merged[0].hostId, 'A');
      expect(merged[0].learned, isFalse);
    });

    // C6：手输行只因 URL 恰好出现在公布集里就被收编，会把 A 的 token 写给那个
    // URL 上实际应答的另一台机器。收编只认证书指纹（与锚点并组同一判据）。
    test('C6：明文手输行被公布 → 不收编，hostId / token 保持原样', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          const FushiClientUrl(url: 'http://192.168.1.5:38765', token: 'b'),
          const FushiClientUrl(
            url: 'https://home.example',
            fingerprintSha256: 'aa:bb',
            hostId: 'A',
            token: 'a',
          ),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[
          InterconnectHostAddress(
            url: 'http://192.168.1.5:38765',
            kind: InterconnectAddressKind.lan,
          ),
        ],
      );
      final FushiClientUrl manual = merged.firstWhere(
        (FushiClientUrl u) => u.url == 'http://192.168.1.5:38765',
      );
      expect(manual.hostId, isNull);
      expect(manual.token, 'b');
    });

    test('C6：https 手输行指纹与锚点不同 / 未钉扎 → 不收编', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          const FushiClientUrl(
            url: 'https://192.168.1.5:38765',
            fingerprintSha256: 'cc:dd',
            token: 'b',
          ),
          const FushiClientUrl(url: 'https://[2408::5]:38765', token: 'c'),
          const FushiClientUrl(
            url: 'https://home.example',
            fingerprintSha256: 'aa:bb',
            token: 'a',
          ),
        ],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: published.take(2).toList(),
      );
      expect(merged, hasLength(3));
      expect(merged[0].hostId, isNull);
      expect(merged[0].token, 'b');
      expect(merged[1].hostId, isNull);
      expect(merged[1].token, 'c');
    });

    test('已配对的别台 host 自报真 host 的 hostId：不并组、不删真 host 的地址（审查 B1）', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[
        const FushiClientUrl(
          url: 'https://a.example',
          token: 'TA',
          fingerprintSha256: 'aa:aa',
          hostId: 'A',
        ),
        const FushiClientUrl(
          url: 'https://10.0.0.5:38765',
          token: 'TA',
          fingerprintSha256: 'aa:aa',
          hostId: 'A',
          learned: true,
        ),
        const FushiClientUrl(
          url: 'https://m.example',
          token: 'TM',
          fingerprintSha256: 'mm:mm',
        ),
      ];
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        list,
        anchorUrl: 'https://m.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[
          InterconnectHostAddress(
            url: 'https://evil.example:38765',
            kind: InterconnectAddressKind.public,
          ),
        ],
      );
      expect(merged, same(list));
    });

    test('明文锚点不能并入已有的组（链接走 http 配对，指纹只是链接声明，审查 B2）', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[
        const FushiClientUrl(
          url: 'https://a.example',
          fingerprintSha256: 'aa:aa',
          hostId: 'A',
        ),
        const FushiClientUrl(url: 'http://attacker:38765'),
      ];
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        list,
        anchorUrl: 'http://attacker:38765',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[],
      );
      expect(merged, same(list));
    });

    test('同一张证书的新地址可以加入已有的组', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[
          const FushiClientUrl(
            url: 'https://a.example',
            fingerprintSha256: 'aa:aa',
            hostId: 'A',
          ),
          const FushiClientUrl(
            url: 'https://a2.example',
            fingerprintSha256: 'AA:AA',
          ),
        ],
        anchorUrl: 'https://a2.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[],
      );
      expect(merged[1].hostId, 'A');
    });

    test('锚点已属别的 hostId：拒绝换组', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[
        const FushiClientUrl(
          url: 'https://b.example',
          fingerprintSha256: 'bb:bb',
          hostId: 'B',
        ),
      ];
      expect(
        mergeLearnedHostAddresses(
          list,
          anchorUrl: 'https://b.example',
          hostId: 'A',
          addresses: const <InterconnectHostAddress>[],
        ),
        same(list),
      );
    });

    test('锚点已被删 → 原样返回', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[url('http://x:1')];
      expect(
        mergeLearnedHostAddresses(
          list,
          anchorUrl: 'http://gone:1',
          hostId: 'A',
          addresses: published,
        ),
        same(list),
      );
    });

    test('开启 P2P 能力后收 p2p 地址，排在最后', () {
      setInterconnectAcceptsP2pAddresses(true);
      addTearDown(() => setInterconnectAcceptsP2pAddresses(false));
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[url('https://home.example')],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: published,
      );
      expect(merged.last.url, _p2pNode);
    });

    test('组网私网段按 host 标注的种类排在物理 LAN 之后', () {
      final List<FushiClientUrl> merged = mergeLearnedHostAddresses(
        <FushiClientUrl>[url('https://home.example')],
        anchorUrl: 'https://home.example',
        hostId: 'A',
        addresses: const <InterconnectHostAddress>[
          InterconnectHostAddress(
            url: 'https://10.147.17.3:1',
            kind: InterconnectAddressKind.overlay,
          ),
          InterconnectHostAddress(
            url: 'https://192.168.1.5:1',
            kind: InterconnectAddressKind.lan,
          ),
        ],
      );
      expect(merged.map((FushiClientUrl u) => u.url).take(2), <String>[
        'https://192.168.1.5:1',
        'https://10.147.17.3:1',
      ]);
    });
  });

  group('真 host 端到端', () {
    late Directory dir;
    late FushiSyncServer server;
    late FushiDatabase db;
    late SyncRepository repo;
    late String fingerprint;

    Future<void> startHost({
      required bool tls,
      String? hostId = 'HOST-1',
    }) async {
      dir = await Directory.systemTemp.createTemp('fushi_peer_addr_test');
      SecurityContext? ctx;
      if (tls) {
        final FushiTlsIdentity id = await FushiTlsIdentityStore(
          dataDir: dir.path,
        ).loadOrCreate();
        fingerprint = id.fingerprintSha256;
        ctx = SecurityContext()
          ..useCertificateChainBytes(utf8.encode(id.certificatePem))
          ..usePrivateKeyBytes(utf8.encode(id.privateKeyPem));
      }
      server = partialSyncServer(
        syncDataDir: dir.path,
        port: 0,
        token: 'shared-token',
        allowLan: true,
        securityContext: ctx,
        hostFingerprint: tls ? fingerprint : null,

        hostId: hostId,
        publicUrlsProvider: (() async => <String>[
          'https://home.example',
          'http://plain.example',
        ]),
        interfaceLister: () async => <NetworkInterface>[
          _FakeNic('Ethernet', <InternetAddress>[
            InternetAddress('192.168.77.5'),
            InternetAddress('2408:8207::5'),
          ]),
          _FakeNic('docker0', <InternetAddress>[InternetAddress('172.17.0.1')]),
        ],
      );
      await server.start();
      db = FushiDatabase.forTestingDirectory(dir.path);
      repo = SyncRepository(db);
      InterconnectAddressLearner.resetForTest();
    }

    tearDown(() async {
      await server.stop();
      await db.close();
      await cleanupTempDir(dir);
    });

    test('ping 身份核对：hostId 相符才算可达', () async {
      await startHost(tls: false);
      final FushiClientUrl self = FushiClientUrl(
        url: 'http://127.0.0.1:${server.port}',
      );
      expect(await defaultInterconnectAddressProbe(self, 'HOST-1'), isTrue);
      expect(
        await defaultInterconnectAddressProbe(self, 'SOMEONE-ELSE'),
        isFalse,
      );
      expect(await defaultInterconnectAddressProbe(self, null), isTrue);
    });

    test('TLS host：经钉扎锚点学到 https 地址集，明文地址不公布', () async {
      await startHost(tls: true);
      final String anchor = 'https://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(
          url: anchor,
          token: 'shared-token',
          fingerprintSha256: fingerprint,
        ),
      ]);
      final int revisionBefore = SyncRepository.fushiClientUrlsRevision.value;

      final bool changed = await InterconnectAddressLearner(
        repo,
      ).refresh((await repo.getFushiClientUrls()).single);

      expect(changed, isTrue);
      final List<FushiClientUrl> urls = await repo.getFushiClientUrls();
      final int port = server.port;
      expect(urls.map((FushiClientUrl u) => u.url), <String>[
        'https://192.168.77.5:$port',
        'https://[2408:8207::5]:$port',
        anchor,
        'https://home.example',
      ], reason: 'http://plain.example 与 docker 网桥都不公布');
      expect(urls.every((FushiClientUrl u) => u.hostId == 'HOST-1'), isTrue);
      expect(
        urls
            .firstWhere((FushiClientUrl u) => u.url.contains('77.5'))
            .fingerprintSha256,
        fingerprint,
        reason: '同一张自签证书，learned 地址照样钉扎',
      );
      expect(urls.where((FushiClientUrl u) => !u.learned).single.url, anchor);
      expect(
        SyncRepository.fushiClientUrlsRevision.value,
        greaterThan(revisionBefore),
        reason: '设置页靠这个广播重载，否则下次编辑会覆盖学到的地址',
      );
      expect(interconnectPeerRepresentatives(_book(urls)).single.url, anchor);

      // 再学一次：无变化、不写盘。
      expect(
        await InterconnectAddressLearner(
          repo,
        ).refresh(urls.firstWhere((FushiClientUrl u) => u.url == anchor)),
        isFalse,
      );
    });

    // BUG-5068 端到端：真 TLS host + 真钉扎 ping，存量地址全死，局域网重新定位给出
    // host 现在的地址 → 选中并经 [mergeRelocatedInterconnectAddress] 落库。
    test('存量地址全死：重新定位到的地址经真钉扎 ping 核对后选中并落库', () async {
      await startHost(tls: true);
      final String live = 'https://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(
          url: 'https://127.0.0.1:1',
          hostId: 'HOST-1',
          token: 'shared-token',
          fingerprintSha256: fingerprint,
        ),
      ]);
      // 走 app 启动时的同一个装配（真 sink：经仓库串行写链落库）。
      installInterconnectLanRelocation(
        repo,
        (String hostId) async =>
            hostId == 'HOST-1' ? <String>[live] : <String>[],
      );
      addTearDown(setInterconnectLanRelocation);

      final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
        await repo.getFushiClientUrls(),
      );
      expect(ranked.first.url, live);
      final List<FushiClientUrl> urls = await repo.getFushiClientUrls();
      final FushiClientUrl learned = urls.firstWhere(
        (FushiClientUrl u) => u.url == live,
      );
      expect(learned.hostId, 'HOST-1');
      expect(learned.learned, isTrue);
      expect(learned.token, 'shared-token');
      expect(learned.fingerprintSha256, fingerprint);
    });

    test('重新定位到的地址 hostId 或证书对不上：不选、不落库', () async {
      await startHost(tls: true);
      final String live = 'https://127.0.0.1:${server.port}';
      installInterconnectLanRelocation(
        repo,
        (String hostId) async => <String>[live],
      );
      addTearDown(setInterconnectLanRelocation);

      // 同一张证书、但组是另一台 host（HOST-2）：ping 回报的 hostId 不符。
      // 组是 HOST-1、但钉的是另一张证书：钉扎握手不过。
      for (final FushiClientUrl row in <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://127.0.0.1:1',
          hostId: 'HOST-2',
          token: 'shared-token',
          fingerprintSha256: fingerprint,
        ),
        const FushiClientUrl(
          url: 'https://127.0.0.1:1',
          hostId: 'HOST-1',
          token: 'shared-token',
          fingerprintSha256:
              '00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:'
              '00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00',
        ),
      ]) {
        resetInterconnectRaceCache();
        await repo.setFushiClientUrls(<FushiClientUrl>[row]);
        final List<FushiClientUrl> ranked = await rankInterconnectCandidates(
          await repo.getFushiClientUrls(),
        );
        expect(
          ranked.map((FushiClientUrl u) => u.url),
          isNot(contains(live)),
          reason: '${row.hostId} / ${row.fingerprintSha256}',
        );
        expect(
          (await repo.getFushiClientUrls()).map((FushiClientUrl u) => u.url),
          <String>['https://127.0.0.1:1'],
        );
      }
    });

    test('明文 host：不公布明文地址；明文锚点根本不学', () async {
      await startHost(tls: false);
      final http.Response resp = await http.get(
        Uri.parse('http://127.0.0.1:${server.port}/api/host/addresses'),
        headers: <String, String>{
          'Authorization':
              'Basic ${base64Encode(utf8.encode('hibiki:shared-token'))}',
        },
      );
      expect(resp.statusCode, 200);
      final List<dynamic> addresses =
          (jsonDecode(resp.body) as Map<String, dynamic>)['addresses']
              as List<dynamic>;
      expect(
        addresses.map((dynamic a) => (a as Map<String, dynamic>)['url']),
        <String>['https://home.example'],
        reason: '网卡上的明文地址与 http 公网地址都不公布',
      );

      final String anchor = 'http://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: anchor, token: 'shared-token'),
      ]);
      expect(
        await InterconnectAddressLearner(
          repo,
        ).refresh((await repo.getFushiClientUrls()).single),
        isFalse,
        reason: '明文锚点背后可能是冒名者，它公布的地址集会带着 token 落库',
      );
      expect((await repo.getFushiClientUrls()).single.hostId, isNull);
    });

    test('无 token 的请求拿不到地址集（端点需鉴权）', () async {
      await startHost(tls: false);
      final HttpClient client = HttpClient();
      addTearDown(client.close);
      final HttpClientResponse resp = await (await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/api/host/addresses'),
      )).close();
      await resp.drain<void>();
      expect(resp.statusCode, 401);
    });

    test('没有 hostId 的 host 不公布地址集（404，client 不学）', () async {
      await startHost(tls: true, hostId: null);
      final String anchor = 'https://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(
          url: anchor,
          token: 'shared-token',
          fingerprintSha256: fingerprint,
        ),
      ]);
      expect(
        await InterconnectAddressLearner(
          repo,
        ).refresh((await repo.getFushiClientUrls()).single),
        isFalse,
      );
      expect((await repo.getFushiClientUrls()).single.hostId, isNull);
    });
  });
}

class _FakeNic implements NetworkInterface {
  _FakeNic(this.name, List<InternetAddress> addresses)
    : addresses = <InterfaceAddress>[
        for (final InternetAddress a in addresses) _FakeInterfaceAddress(a),
      ];

  @override
  final String name;

  // Dart 3.13 起 `NetworkInterface.addresses` 是 `List<InterfaceAddress>`。
  @override
  final List<InterfaceAddress> addresses;

  @override
  int get index => 0;
}

class _FakeInterfaceAddress implements InterfaceAddress {
  _FakeInterfaceAddress(this._address);

  final InternetAddress _address;

  @override
  int get prefixLength => _address.type == InternetAddressType.IPv4 ? 24 : 64;

  @override
  InternetAddress? get broadcast => null;

  @override
  InternetAddressType get type => _address.type;

  @override
  String get address => _address.address;

  @override
  String get host => _address.host;

  @override
  Uint8List get rawAddress => _address.rawAddress;

  @override
  bool get isLoopback => _address.isLoopback;

  @override
  bool get isLinkLocal => _address.isLinkLocal;

  @override
  bool get isMulticast => _address.isMulticast;

  @override
  Future<InternetAddress> reverse() => _address.reverse();
}

/// 假 iroh 端点：转发口从 5001 起依次分配。
final class _FakeP2pPort implements InterconnectP2pEndpointPort {
  int _next = 5001;

  @override
  int clientForward(
    String nodeId, {
    List<String> directAddrs = const <String>[],
    String? relayUrl,
  }) => _next++;

  @override
  bool stopForward(int port) => true;

  @override
  FushiP2pConnStatus status(String nodeId) => throw UnimplementedError();

  @override
  FushiP2pInfo info() => throw UnimplementedError();

  @override
  void hostListen(int port) {}

  @override
  void hostStop() {}

  @override
  String? hostPeer(int port) => null;

  @override
  bool networkChange() => false;

  @override
  Future<void> closeAsync() async {}
}

/// 合法 p2p 地址（iroh 口径的 64 位 hex NodeId）。
const String _p2pNode =
    'p2p://0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
