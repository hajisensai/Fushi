import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart' show syncRemoteTag;
import 'package:test/test.dart';

final class _Row implements HostAddressFacts {
  const _Row(this.url, {this.hostId, this.fingerprintSha256, this.token});

  @override
  final String url;
  @override
  final String? hostId;
  @override
  final String? fingerprintSha256;
  @override
  final String? token;
}

_Row _rewrite(_Row r, {required String credential, String? hostId}) => _Row(
  r.url,
  hostId: hostId ?? r.hostId,
  fingerprintSha256: r.fingerprintSha256,
  token: credential,
);

_Row _withHostId(_Row r, String hostId) => _Row(
  r.url,
  hostId: hostId,
  fingerprintSha256: r.fingerprintSha256,
  token: r.token,
);

HostCredentialIssue<_Row> _issue(
  List<_Row> before,
  List<_Row> rows, {
  required int? anchor,
  required String credential,
  String? reportedHostId,
  bool anchorDetached = false,
  IssuedCredentialEvidence? evidence,
}) => issueHostCredential<_Row>(
  HostIdentityBook<_Row>(before),
  rows,
  anchor: anchor,
  credential: credential,
  reportedHostId: reportedHostId,
  anchorDetached: anchorDetached,
  evidence: evidence,
  rewrite: _rewrite,
);

void main() {
  group('HostIdentity.of', () {
    test('row with its own hostId is that host', () {
      const _Row row = _Row('https://a:1/', hostId: 'H', token: 't');
      final HostIdentity? id = HostIdentity.of(row, <_Row>[row]);
      expect(id, const HostIdentity.hostId('H'));
      expect(id!.key, 'H');
      expect(id.baselineTag, syncRemoteTag('fushiServer\nH'));
    });

    test('empty hostId counts as none', () {
      const _Row row = _Row('http://a:1/', hostId: '  ', token: 't');
      final HostIdentity? id = HostIdentity.of(row, <_Row>[row]);
      expect(id, isA<CredentialScopeIdentity>());
      expect(id!.key, 'http://a:1');
    });

    test('a legacy row is not claimed at read time (only row facts count)', () {
      // 认领由写口实体化成行上 hostId（materializeHostClaims）；读侧不临时认领。
      const _Row anchor = _Row('https://lan:1', hostId: 'H', token: 't');
      const _Row ddns = _Row('http://ddns:1', token: 't');
      final HostIdentity? id = HostIdentity.of(ddns, <_Row>[anchor, ddns]);
      expect(id, isA<CredentialScopeIdentity>());
      expect(id!.baselineTag, HostIdentity.credentialTagOf('t'));
    });

    test('legacy addresses with one credential share one key', () {
      const _Row first = _Row('http://first/', token: 't');
      const _Row second = _Row('http://second', token: 't');
      final List<_Row> rows = <_Row>[first, second];
      final HostIdentity? a = HostIdentity.of(first, rows);
      final HostIdentity? b = HostIdentity.of(second, rows);
      expect(a, b);
      expect(a!.key, 'http://first');
      expect(b!.key, 'http://first');
    });

    test('no hostId and no credential has no identity', () {
      const _Row row = _Row('http://a');
      expect(HostIdentity.of(row, <_Row>[row]), isNull);
      expect(hostAddressCredential(const _Row('http://a', token: '')), isNull);
    });

    test('address-derived keys are recognised', () {
      expect(HostIdentity.isAddressDerivedKey('http://a'), isTrue);
      expect(HostIdentity.isAddressDerivedKey('5f3c-host-id'), isFalse);
    });
  });

  group('materializeHostClaims', () {
    test('a legacy row sharing the row credential of one host gets its id', () {
      const List<_Row> rows = <_Row>[
        _Row('https://lan:1', hostId: 'H', token: 't'),
        _Row('http://ddns:1', token: 't'),
        _Row('http://other:1', token: 'x'),
      ];
      final List<_Row> out = materializeHostClaims(
        rows,
        withHostId: _withHostId,
      );
      expect(out.map((_Row r) => r.hostId), <String?>['H', 'H', null]);
      // 删除按行上 hostId：实体化之后这一行就是那台 host 的成员。
      expect(
        HostIdentityBook<_Row>(out).membersOf(const HostIdentity.hostId('H')),
        hasLength(2),
      );
    });

    test('pinned fingerprints decide before credentials', () {
      const List<_Row> rows = <_Row>[
        _Row('https://lan:1', hostId: 'H', fingerprintSha256: 'aa', token: 't'),
        _Row('https://x:1', fingerprintSha256: 'bb', token: 't'),
        _Row('https://ddns:1', fingerprintSha256: 'AA', token: 'other'),
      ];
      final List<_Row> out = materializeHostClaims(
        rows,
        withHostId: _withHostId,
      );
      expect(out.map((_Row r) => r.hostId), <String?>['H', null, 'H']);
    });

    test('ambiguous or evidence-free rows are left alone (same instance)', () {
      const List<_Row> rows = <_Row>[
        _Row('https://a', hostId: 'A', token: 't'),
        _Row('https://b', hostId: 'B', token: 't'),
        _Row('http://c', token: 't'),
        _Row('http://d'),
      ];
      expect(
        identical(materializeHostClaims(rows, withHostId: _withHostId), rows),
        isTrue,
      );
    });
  });

  group('HostIdentityBook', () {
    test('predecessor tags are the credential scopes of the members', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('https://lan', hostId: 'H', token: 't1'),
        const _Row('http://ddns', hostId: 'H', token: 't0'),
        const _Row('http://other', token: 'x'),
      ]);
      expect(
        book.predecessorBaselineTags(const HostIdentity.hostId('H')).toSet(),
        <String>{
          HostIdentity.credentialTagOf('t1'),
          HostIdentity.credentialTagOf('t0'),
        },
      );
      expect(book.hosts, hasLength(2));
    });

    test('canonical key is the smallest address key, independent of order', () {
      const _Row b = _Row('http://b/', token: 't');
      const _Row a = _Row('http://a', token: 't');
      for (final List<_Row> rows in <List<_Row>>[
        <_Row>[b, a],
        <_Row>[a, b],
      ]) {
        final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(rows);
        expect(book.identityOf(b)!.key, 'http://a');
        expect(book.identityOf(a)!.key, 'http://a');
      }
    });

    test('legacyKeysOf: every no-hostId member contributes url and key', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 't'),
        const _Row('http://b/', token: 't'),
      ]);
      final HostIdentity id = book.hosts.single;
      expect(book.legacyKeysOf(id), <String>{'http://b/', 'http://b'});
    });

    test(
      'canonicalKeyOf maps live keys, aliases and pre-hostId pseudo ids',
      () {
        final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
          const _Row('http://h/', hostId: 'H', token: 't'),
          const _Row('http://b', token: 'u'),
          const _Row('http://a', token: 'u'),
        ]);
        expect(book.canonicalKeyOf('H'), 'H');
        expect(book.canonicalKeyOf('http://b'), 'http://a');
        expect(book.canonicalKeyOf('http://h'), 'H');
        expect(book.canonicalKeyOf('G'), isNull);
        expect(book.canonicalKeyOf('http://gone'), isNull);
      },
    );
  });

  group('hostKeyMerges', () {
    test('load: second legacy address merges into the scope key', () {
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('http://b', token: 't'),
          const _Row('http://a', token: 't'),
        ]),
      );
      expect(got.single.into.key, 'http://a');
      expect(got.single.keys, <String>{'http://b'});
      expect(got.single.baselineTags, isEmpty);
    });

    test('load: explicit aliases of a materialized claim merge into it', () {
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('https://lan', hostId: 'H', token: 't'),
          const _Row('http://ddns/', hostId: 'H', token: 't'),
        ]),
        aliases: <HostIdentity, Set<String>>{
          const HostIdentity.hostId('H'): <String>{
            'http://ddns/',
            'http://ddns',
          },
        },
      );
      expect(got.single.into, const HostIdentity.hostId('H'));
      expect(got.single.keys, <String>{'http://ddns/', 'http://ddns'});
    });

    test('learning a hostId merges the old scope key and tag', () {
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a/', hostId: 'H', token: 't'),
        ]),
        before: HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a/', token: 't'),
        ]),
      );
      expect(got.single.into, const HostIdentity.hostId('H'));
      expect(got.single.keys, <String>{'http://a', 'http://a/'});
      expect(got.single.baselineTags, <String>{
        HostIdentity.credentialTagOf('t'),
      });
    });

    test('deleting the canonical address merges it into the new key', () {
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[const _Row('http://b', token: 't')]),
        before: HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', token: 't'),
          const _Row('http://b', token: 't'),
        ]),
      );
      expect(got.single.into.key, 'http://b');
      expect(got.single.keys, <String>{'http://a'});
    });

    test('rows landing on two hosts are not merged', () {
      expect(
        hostKeyMerges(
          HostIdentityBook<_Row>(<_Row>[
            const _Row('http://a', token: 'x'),
            const _Row('http://b', token: 'y'),
          ]),
          before: HostIdentityBook<_Row>(<_Row>[
            const _Row('http://a', token: 't'),
            const _Row('http://b', token: 't'),
          ]),
        ),
        isEmpty,
      );
    });

    test('the same url re-paired with a new credential is not merged', () {
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', hostId: 'H', token: 'new'),
        ]),
        before: HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', token: 'old'),
        ]),
      );
      for (final HostKeyMerge m in got) {
        expect(m.keys, isNot(contains('http://a')));
        expect(
          m.baselineTags,
          isNot(contains(HostIdentity.credentialTagOf('old'))),
        );
      }
    });

    test('a proven scope merges although every credential changed', () {
      final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 'old'),
      ]);
      final CredentialScopeIdentity was =
          before.hosts.single as CredentialScopeIdentity;
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', hostId: 'H', token: 'new'),
        ]),
        before: before,
        proven: <CredentialScopeIdentity>{was},
      );
      expect(got.single.into, const HostIdentity.hostId('H'));
      expect(got.single.keys, contains('http://a'));
      expect(
        got.single.baselineTags,
        contains(HostIdentity.credentialTagOf('old')),
      );
    });

    test('live keys are never merged away', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', hostId: 'H', token: 't'),
      ]);
      for (final List<HostKeyMerge> got in <List<HostKeyMerge>>[
        hostKeyMerges(book, before: book),
        hostKeyMerges(book),
      ]) {
        expect(got.single.keys, isEmpty);
        expect(got.single.baselineTags, <String>{
          HostIdentity.credentialTagOf('t'),
        });
      }
    });
  });

  group('issueHostCredential', () {
    // M1 有两条只有凭据作用域的老地址（升级前配对、从没学到 hostId），都带 S。
    const List<_Row> m1 = <_Row>[
      _Row('http://192.168.1.5:8765', token: 'S'),
      _Row('http://m1.ddns.net:8765', token: 'S'),
    ];

    test(
      'without evidence the old scope stays apart (DHCP: anchor is now X)',
      () {
        // 192.168.1.5 被 DHCP 改分给 X，经它配对：X 报 Hx、签发 Tx，取证失败。
        final HostCredentialIssue<_Row> got = _issue(
          m1,
          <_Row>[_withHostId(m1[0], 'Hx'), m1[1]],
          anchor: 0,
          credential: 'Tx',
          reportedHostId: 'Hx',
        );
        expect(got.rows.map((_Row r) => r.token), <String?>['Tx', 'S']);
        expect(got.rows.map((_Row r) => r.hostId), <String?>['Hx', null]);
        expect(got.provenScopes, isEmpty);
        final HostIdentityBook<_Row> after = HostIdentityBook<_Row>(got.rows);
        for (final HostKeyMerge m in hostKeyMerges(
          after,
          before: HostIdentityBook<_Row>(m1),
          proven: got.provenScopes,
        )) {
          expect(
            m.baselineTags,
            isNot(contains(HostIdentity.credentialTagOf('S'))),
          );
        }
      },
    );

    test(
      'with evidence the whole old scope is reissued and joins the host',
      () {
        // 真重配同一台 M1：host 证明了自己是 S 的签发者（BUG-5758）。
        final HostCredentialIssue<_Row> got = _issue(
          m1,
          <_Row>[_withHostId(m1[0], 'H1'), m1[1]],
          anchor: 0,
          credential: 'T',
          reportedHostId: 'H1',
          evidence: const IssuedCredentialEvidence('S'),
        );
        expect(got.rows.map((_Row r) => r.token), <String?>['T', 'T']);
        expect(got.rows.map((_Row r) => r.hostId), <String?>['H1', 'H1']);
        final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(m1);
        expect(got.provenScopes, <HostIdentity>{before.identityOf(m1[0])!});
        final List<HostKeyMerge> merges = hostKeyMerges(
          HostIdentityBook<_Row>(got.rows),
          before: before,
          proven: got.provenScopes,
        );
        expect(merges.single.into, const HostIdentity.hostId('H1'));
        expect(merges.single.keys, contains('http://192.168.1.5:8765'));
        expect(merges.single.keys, contains('http://m1.ddns.net:8765'));
        expect(
          merges.single.baselineTags,
          contains(HostIdentity.credentialTagOf('S')),
        );
      },
    );

    test('evidence for another credential than the anchor had is ignored', () {
      final HostCredentialIssue<_Row> got = _issue(
        m1,
        m1,
        anchor: 0,
        credential: 'T',
        evidence: const IssuedCredentialEvidence('not-S'),
      );
      expect(got.rows.map((_Row r) => r.token), <String?>['T', 'S']);
      expect(got.provenScopes, isEmpty);
    });

    test('evidence on an old host without hostId moves the scope to the new '
        'credential', () {
      final HostCredentialIssue<_Row> got = _issue(
        m1,
        m1,
        anchor: 1,
        credential: 'T',
        evidence: const IssuedCredentialEvidence('S'),
      );
      expect(got.rows.map((_Row r) => r.token), <String?>['T', 'T']);
      expect(got.rows.map((_Row r) => r.hostId), <String?>[null, null]);
      expect(got.provenScopes, hasLength(1));
    });

    test('a detached anchor does not use evidence nor reissue its former '
        'host', () {
      const List<_Row> before = <_Row>[
        _Row('https://x:1', hostId: 'Hold', token: 'old'),
        _Row('https://y:1', hostId: 'Hold', token: 'old'),
      ];
      final HostCredentialIssue<_Row> got = _issue(
        before,
        <_Row>[const _Row('https://x:1', hostId: 'Hnew'), before[1]],
        anchor: 0,
        credential: 'new',
        reportedHostId: 'Hnew',
        anchorDetached: true,
        evidence: const IssuedCredentialEvidence('old'),
      );
      expect(got.rows.map((_Row r) => r.token), <String?>['new', 'old']);
      expect(got.provenScopes, isEmpty);
    });

    test('a host re-paired through any address reissues all its rows', () {
      const List<_Row> before = <_Row>[
        _Row(
          'https://lan:8766',
          hostId: 'H',
          fingerprintSha256: 'aa',
          token: 'T1',
        ),
        _Row('http://wan:8765', hostId: 'H', token: 'T1'),
        _Row('http://other:1', token: 'O'),
      ];
      final HostCredentialIssue<_Row> got = _issue(
        before,
        before,
        anchor: 1,
        credential: 'T2',
        reportedHostId: 'H',
      );
      expect(got.rows.map((_Row r) => r.token), <String?>['T2', 'T2', 'O']);
    });

    test('an anchor of another hostId does not reissue that host', () {
      const List<_Row> before = <_Row>[
        _Row('https://h1:1', hostId: 'H1', token: 'g'),
        _Row('http://anchor:1', hostId: 'H1', token: 'g'),
      ];
      final HostCredentialIssue<_Row> got = _issue(
        before,
        <_Row>[before[0], const _Row('http://anchor:1', token: 'g')],
        anchor: 1,
        credential: 'new',
        reportedHostId: 'H2',
        anchorDetached: true,
      );
      expect(got.rows.map((_Row r) => r.token), <String?>['g', 'new']);
    });

    test('nothing to change keeps the same instance', () {
      const List<_Row> rows = <_Row>[_Row('http://a', token: 'own')];
      expect(
        identical(_issue(rows, rows, anchor: null, credential: 'h').rows, rows),
        isTrue,
      );
      expect(
        identical(_issue(rows, rows, anchor: 0, credential: 'own').rows, rows),
        isTrue,
      );
    });
  });
}
