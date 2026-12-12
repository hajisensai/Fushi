import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/host_identity.dart'
    show IssuedCredentialEvidence;
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';

/// 53NT7G_tSO：host 按设备只认一份 per-peer token（重新配对即作废旧的）。经某一条
/// 地址重新配对后，同一台 host 的其余地址（内网 / 外网 / IPv6）必须拿到新 token，
/// 否则一律 401——用户看到的就是「内网和外网 token 不同，且无法单独配置」。
const String _fp = 'aa:bb:cc';

FushiClientUrl _lan({String? token = 'old'}) => FushiClientUrl(
  url: 'https://192.168.1.30:38765',
  fingerprintSha256: _fp,
  hostId: 'host-1',
  token: token,
);

List<FushiClientUrl> _issue(
  List<FushiClientUrl> list, {
  required String url,
  required String token,
  String? hostId,
  bool reassignOwner = false,
  IssuedCredentialEvidence? evidence,
}) => applyIssuedInterconnectToken(
  list,
  url: url,
  token: token,
  hostId: hostId,
  reassignOwner: reassignOwner,
  evidence: evidence,
).rows;

void main() {
  group('applyIssuedInterconnectToken', () {
    test('新 token 落到同一台 host 的全部地址', () {
      final List<FushiClientUrl> out = _issue(
        <FushiClientUrl>[
          _lan(),
          const FushiClientUrl(
            url: 'https://[fd00::1]:38765',
            fingerprintSha256: _fp,
            hostId: 'host-1',
            token: 'old',
            learned: true,
          ),
          const FushiClientUrl(
            url: 'https://other:38765',
            hostId: 'host-2',
            token: 'other-token',
          ),
        ],
        url: 'https://192.168.1.30:38765',
        token: 'new',
        // 签发方必须证明自己就是这一行的归属 host（不报 hostId 会撞地址归属闸，
        // 见下方「V-A2」组）。
        hostId: 'host-1',
      );
      expect(out.map((FushiClientUrl u) => u.token), <String?>[
        'new',
        'new',
        'other-token',
      ]);
    });

    test('手动补的外网地址：指纹相同 → 归入该 host 组，整组换新 token', () {
      final List<FushiClientUrl> out = _issue(
        <FushiClientUrl>[
          _lan(),
          const FushiClientUrl(
            url: 'https://my.example.cn:38765',
            fingerprintSha256: _fp,
          ),
        ],
        url: 'https://my.example.cn:38765',
        token: 'new',
        hostId: 'host-1',
      );
      expect(out[1].hostId, 'host-1');
      expect(out.map((FushiClientUrl u) => u.token), <String?>['new', 'new']);
    });

    test('指纹对不上（冒充的 hostId）→ 不归组，只改配对的那一行', () {
      final List<FushiClientUrl> out = _issue(
        <FushiClientUrl>[
          _lan(),
          const FushiClientUrl(
            url: 'https://evil:38765',
            fingerprintSha256: 'ff:ff:ff',
          ),
        ],
        url: 'https://evil:38765',
        token: 'evil-token',
        hostId: 'host-1',
      );
      expect(out[1].hostId, isNull);
      expect(out[0].token, 'old', reason: '绝不能把 token 改到另一台机器的地址上');
      expect(out[1].token, 'evil-token');
    });

    test('url 不在列表里 → 原样返回', () {
      final List<FushiClientUrl> list = <FushiClientUrl>[_lan()];
      expect(_issue(list, url: 'https://x:1', token: 't'), same(list));
    });
  });

  // V-A2：同一个 URL 上应答的已经换成另一台 host（B）时，经它配对拿到的 token
  // 绝不能写进 A 的整组；只有用户确认「作为新设备配对」才让这一行脱离 A。
  group('V-A2 地址归属闸', () {
    const String plain = 'http://10.0.0.5:38765';
    const String aHttps = 'https://a.example';
    List<FushiClientUrl> rows() => const <FushiClientUrl>[
      FushiClientUrl(url: plain, hostId: 'A', token: 'a'),
      FushiClientUrl(
        url: aHttps,
        hostId: 'A',
        fingerprintSha256: 'ff:ff',
        token: 'a',
      ),
    ];

    test('签发方 hostId 不同 → 抛归属冲突，列表一行都不改', () {
      final List<FushiClientUrl> list = rows();
      expect(
        () => _issue(list, url: plain, token: 'b', hostId: 'B'),
        throwsA(
          isA<InterconnectAddressOwnerConflict>()
              .having(
                (InterconnectAddressOwnerConflict e) => e.ownerHostId,
                'ownerHostId',
                'A',
              )
              .having(
                (InterconnectAddressOwnerConflict e) => e.incomingHostId,
                'incomingHostId',
                'B',
              ),
        ),
      );
      expect(list.map((FushiClientUrl u) => u.token), <String?>['a', 'a']);
    });

    test('v1 签发方没报 hostId → 同样冲突', () {
      expect(
        () => _issue(rows(), url: plain, token: 'b'),
        throwsA(isA<InterconnectAddressOwnerConflict>()),
      );
    });

    test('确认改归属：这一行改归 B 拿新 token，A 的其余地址不动', () {
      final List<FushiClientUrl> out = _issue(
        rows(),
        url: plain,
        token: 'b',
        hostId: 'B',
        reassignOwner: true,
      );
      expect(out, hasLength(2));
      expect(out[0].url, plain);
      expect(out[0].hostId, 'B');
      expect(out[0].token, 'b');
      expect(out[0].learned, isFalse);
      expect(out[1].url, aHttps);
      expect(out[1].hostId, 'A');
      expect(out[1].token, 'a');
      // 不变式：列表里每个 URL 恰好一行。
      expect(
        out.map((FushiClientUrl u) => u.url).toSet(),
        hasLength(out.length),
      );
    });

    test('冲突判定：同 hostId / 行无 hostId / 不在列表 → 不冲突', () {
      expect(
        interconnectAddressOwnerConflict(rows(), plain, incomingHostId: 'A'),
        isNull,
      );
      expect(
        interconnectAddressOwnerConflict(const <FushiClientUrl>[
          FushiClientUrl(url: plain),
        ], plain),
        isNull,
      );
      expect(interconnectAddressOwnerConflict(rows(), 'https://x:1'), isNull);
      expect(
        interconnectAddressOwnerConflict(
          rows(),
          plain,
          incomingHostId: 'B',
        )?.hostId,
        'A',
      );
    });
  });

  test('SyncRepository.setFushiClientTokenForUrl 按 host 同步 token', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    final SyncRepository repo = SyncRepository(db);
    await repo.setFushiClientUrls(<FushiClientUrl>[
      _lan(),
      const FushiClientUrl(
        url: 'https://my.example.cn:38765',
        fingerprintSha256: _fp,
      ),
    ]);
    await repo.setFushiClientTokenForUrl(
      'https://my.example.cn:38765',
      'new',
      hostId: 'host-1',
    );
    final List<FushiClientUrl> stored = await repo.getFushiClientUrls();
    expect(stored.map((FushiClientUrl u) => u.token), <String?>['new', 'new']);
  });

  // 拍板台 design-b5-host-repair-evidence / BUG-5758：只有凭据作用域的老 host（两条老
  // 地址都带 S、从没学到 hostId），经其中一条重配。
  group('重配只有凭据作用域的老 host', () {
    const List<FushiClientUrl> m1 = <FushiClientUrl>[
      FushiClientUrl(url: 'http://192.168.1.5:8765', token: 'S'),
      FushiClientUrl(url: 'http://m1.ddns.net:8765', token: 'S'),
    ];

    test('host 证明了自己是 S 的签发者 → 其余老地址一起换新、写上 hostId', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await repo.setFushiClientUrls(m1);
      await repo.setFushiClientTokenForUrl(
        'http://192.168.1.5:8765',
        'T',
        hostId: 'H1',
        evidence: const IssuedCredentialEvidence('S'),
      );
      final List<FushiClientUrl> stored = await repo.getFushiClientUrls();
      expect(stored.map((FushiClientUrl u) => u.token), <String?>['T', 'T']);
      expect(stored.map((FushiClientUrl u) => u.hostId), <String?>['H1', 'H1']);
      // 删除按行上 hostId：删这台 host 的任一行，被证明的老地址一起删（pr4751a）。
      expect(
        withoutInterconnectHost(stored, url: 'http://192.168.1.5:8765'),
        isEmpty,
      );
    });

    test('取证失败（DHCP 改分给了另一台 X）→ 其余老地址保留 S、不并组', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await repo.setFushiClientUrls(m1);
      await repo.setFushiClientTokenForUrl(
        'http://192.168.1.5:8765',
        'Tx',
        hostId: 'Hx',
      );
      final List<FushiClientUrl> stored = await repo.getFushiClientUrls();
      expect(stored.map((FushiClientUrl u) => u.token), <String?>['Tx', 'S']);
      expect(stored.map((FushiClientUrl u) => u.hostId), <String?>['Hx', null]);
      // 没证据的老地址仍可单删，删 X 不连带它。
      expect(
        withoutInterconnectHost(
          stored,
          url: 'http://192.168.1.5:8765',
        ).map((FushiClientUrl u) => u.url),
        <String>['http://m1.ddns.net:8765'],
      );
    });

    test('地址改归另一台（用户确认作为新设备）时不用证据', () {
      const List<FushiClientUrl> owned = <FushiClientUrl>[
        FushiClientUrl(url: 'http://a:1', hostId: 'A', token: 'S'),
        FushiClientUrl(url: 'http://b:1', token: 'S'),
      ];
      final List<FushiClientUrl> out = _issue(
        owned,
        url: 'http://a:1',
        token: 'T',
        hostId: 'B',
        reassignOwner: true,
        evidence: const IssuedCredentialEvidence('S'),
      );
      expect(out.map((FushiClientUrl u) => u.token), <String?>['T', 'S']);
    });
  });

  test('地址学习：锚点（刚用自己的 token 鉴权成功）把同组旧 token 换新', () {
    final List<FushiClientUrl> out = mergeLearnedHostAddresses(
      <FushiClientUrl>[
        _lan(),
        const FushiClientUrl(
          url: 'https://my.example.cn:38765',
          fingerprintSha256: _fp,
          hostId: 'host-1',
          token: 'fresh',
        ),
      ],
      anchorUrl: 'https://my.example.cn:38765',
      hostId: 'host-1',
      addresses: const <InterconnectHostAddress>[],
    );
    expect(out.map((FushiClientUrl u) => u.token), <String?>['fresh', 'fresh']);
  });

  group('interconnectTestFailureReason', () {
    test('凭据被拒 → 说重新配对，而不是「连接失败」', () {
      expect(
        interconnectTestFailureReason(
          SyncAuthError(
            'Authentication failed',
            kind: SyncAuthFailureKind.pairingRejected,
          ),
          hasPinnedCertificate: true,
        ),
        t.sync_err_pairing_rejected,
      );
    });

    test('没记录证书的 https 地址自签校验失败 → 指向这一行的重新配对', () {
      final SyncBackendError e = SyncBackendError(
        'Connection failed: ${const HandshakeException('Handshake error in '
        'client (OS Error: CERTIFICATE_VERIFY_FAILED: self signed '
        'certificate)')}',
      );
      expect(
        interconnectTestFailureReason(e, hasPinnedCertificate: false),
        t.interconnect_peer_certificate_unpinned,
      );
      expect(
        interconnectTestFailureReason(e, hasPinnedCertificate: true),
        t.sync_pair_tls_failed,
      );
    });
  });
}
