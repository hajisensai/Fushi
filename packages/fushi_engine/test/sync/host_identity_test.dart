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

_Row _withToken(_Row r, String c) => _Row(
  r.url,
  hostId: r.hostId,
  fingerprintSha256: r.fingerprintSha256,
  token: c,
);

void main() {
  group('HostIdentity.of', () {
    test('row with its own hostId is that host', () {
      const _Row row = _Row('https://a:1/', hostId: 'H', token: 't');
      final HostIdentity? id = HostIdentity.of(row, <_Row>[
        row,
      ], fallbackToken: null);
      expect(id, const HostIdentity.hostId('H'));
      expect(id!.key, 'H');
      expect(id.baselineTag, syncRemoteTag('fushiServer\nH'));
    });

    test('empty hostId counts as none', () {
      const _Row row = _Row('http://a:1/', hostId: '  ', token: 't');
      final HostIdentity? id = HostIdentity.of(row, <_Row>[
        row,
      ], fallbackToken: null);
      expect(id, isA<CredentialScopeIdentity>());
      expect(id!.key, 'http://a:1');
    });

    test('legacy row claims the host that shares its credential', () {
      const _Row anchor = _Row('https://lan:1', hostId: 'H', token: 't');
      const _Row ddns = _Row('http://ddns:1', token: 't');
      final HostIdentity? id = HostIdentity.of(ddns, <_Row>[
        anchor,
        ddns,
      ], fallbackToken: null);
      expect(id, const HostIdentity.hostId('H'));
    });

    test('pinned fingerprints decide before credentials', () {
      const _Row anchor = _Row(
        'https://lan:1',
        hostId: 'H',
        fingerprintSha256: 'aa',
        token: 't',
      );
      const _Row other = _Row(
        'https://x:1',
        fingerprintSha256: 'bb',
        token: 't',
      );
      final HostIdentity? id = HostIdentity.of(other, <_Row>[
        anchor,
        other,
      ], fallbackToken: null);
      expect(id, isA<CredentialScopeIdentity>());
    });

    test('ambiguous claim falls back to the credential scope', () {
      const _Row a = _Row('https://a', hostId: 'A');
      const _Row b = _Row('https://b', hostId: 'B');
      const _Row legacy = _Row('http://c');
      final HostIdentity? id = HostIdentity.of(legacy, <_Row>[
        a,
        b,
        legacy,
      ], fallbackToken: 'g');
      expect(id, isA<CredentialScopeIdentity>());
      expect(id!.baselineTag, HostIdentity.credentialTagOf('g'));
    });

    test('legacy addresses with one credential share one key', () {
      const _Row first = _Row('http://first/', token: 't');
      const _Row second = _Row('http://second', token: 't');
      final List<_Row> rows = <_Row>[first, second];
      final HostIdentity? a = HostIdentity.of(first, rows, fallbackToken: null);
      final HostIdentity? b = HostIdentity.of(
        second,
        rows,
        fallbackToken: null,
      );
      expect(a, b);
      expect(a!.key, 'http://first');
      expect(b!.key, 'http://first');
    });

    test('no hostId and no credential has no identity', () {
      const _Row row = _Row('http://a');
      expect(HostIdentity.of(row, <_Row>[row], fallbackToken: null), isNull);
    });

    test('address-derived keys are recognised', () {
      expect(HostIdentity.isAddressDerivedKey('http://a'), isTrue);
      expect(HostIdentity.isAddressDerivedKey('5f3c-host-id'), isFalse);
    });
  });

  group('HostIdentityBook', () {
    test('predecessor tags are the credential scopes of the members', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('https://lan', hostId: 'H', token: 't1'),
        const _Row('http://ddns', token: 't1'),
        const _Row('http://other', token: 'x'),
      ], fallbackToken: null);
      expect(
        book.predecessorBaselineTags(const HostIdentity.hostId('H')),
        <String>[HostIdentity.credentialTagOf('t1')],
      );
      expect(book.hosts, hasLength(2));
    });
  });

  group('canonical key', () {
    test('is the smallest address key, independent of list order', () {
      const _Row b = _Row('http://b/', token: 't');
      const _Row a = _Row('http://a', token: 't');
      for (final List<_Row> rows in <List<_Row>>[
        <_Row>[b, a],
        <_Row>[a, b],
      ]) {
        final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(
          rows,
          fallbackToken: null,
        );
        expect(book.identityOf(b)!.key, 'http://a');
        expect(book.identityOf(a)!.key, 'http://a');
      }
    });

    test('claimed rows do not take part in the scope key', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row(
          'https://lan',
          hostId: 'H',
          fingerprintSha256: 'f',
          token: 't',
        ),
        const _Row('http://a-ddns', fingerprintSha256: 'f', token: 't'),
      ], fallbackToken: null);
      expect(book.hosts, <HostIdentity>[const HostIdentity.hostId('H')]);
    });
  });

  group('legacyKeysOf', () {
    test('every no-hostId member contributes its raw url and address key', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('https://lan', hostId: 'H', token: 't'),
        const _Row('http://ddns/', token: 't'),
        const _Row('http://wan', token: 't'),
      ], fallbackToken: null);
      expect(book.legacyKeysOf(const HostIdentity.hostId('H')), <String>{
        'http://ddns/',
        'http://ddns',
        'http://wan',
      });
    });

    test('excludes the scope key itself', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 't'),
        const _Row('http://b/', token: 't'),
      ], fallbackToken: null);
      final HostIdentity id = book.hosts.single;
      expect(book.legacyKeysOf(id), <String>{'http://b/', 'http://b'});
    });
  });

  group('canonicalKeyOf', () {
    test('a live key maps to itself', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', hostId: 'H', token: 't'),
        const _Row('http://b', token: 'u'),
      ], fallbackToken: null);
      expect(book.canonicalKeyOf('H'), 'H');
      expect(book.canonicalKeyOf('http://b'), 'http://b');
    });

    test('an alias maps to the canonical key of its host', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('https://lan', hostId: 'H', token: 't'),
        const _Row('http://ddns/', token: 't'),
        const _Row('http://b', token: 'u'),
        const _Row('http://a', token: 'u'),
      ], fallbackToken: null);
      expect(book.canonicalKeyOf('http://ddns/'), 'H');
      expect(book.canonicalKeyOf('http://ddns'), 'H');
      expect(book.canonicalKeyOf('http://b'), 'http://a');
    });

    test('the pseudo id a row had before learning its hostId maps to it', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a/', hostId: 'H', token: 't'),
      ], fallbackToken: null);
      expect(book.canonicalKeyOf('http://a'), 'H');
      expect(book.canonicalKeyOf('http://a/'), 'H');
    });

    test('a forgotten host has no canonical key', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', hostId: 'H', token: 't'),
      ], fallbackToken: null);
      expect(book.canonicalKeyOf('G'), isNull);
      expect(book.canonicalKeyOf('http://gone'), isNull);
    });
  });

  group('hostKeyMerges', () {
    test('load: aliases of a claimed legacy row merge into the hostId', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('https://lan', hostId: 'H', token: 't'),
        const _Row('http://ddns', token: 't'),
      ], fallbackToken: null);
      final List<HostKeyMerge> got = hostKeyMerges(book);
      expect(got, hasLength(1));
      expect(got.single.into, const HostIdentity.hostId('H'));
      expect(got.single.keys, <String>{'http://ddns'});
      expect(got.single.baselineTags, <String>{
        HostIdentity.credentialTagOf('t'),
      });
    });

    test('load: second legacy address merges into the scope key', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://b', token: 't'),
        const _Row('http://a', token: 't'),
      ], fallbackToken: null);
      final List<HostKeyMerge> got = hostKeyMerges(book);
      expect(got.single.into.key, 'http://a');
      expect(got.single.keys, <String>{'http://b'});
      expect(got.single.baselineTags, isEmpty);
    });

    test('learning a hostId merges the old scope key and tag', () {
      final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a/', token: 't'),
      ], fallbackToken: null);
      final HostIdentityBook<_Row> after = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a/', hostId: 'H', token: 't'),
      ], fallbackToken: null);
      final List<HostKeyMerge> got = hostKeyMerges(after, before: before);
      expect(got.single.into, const HostIdentity.hostId('H'));
      expect(got.single.keys, <String>{'http://a', 'http://a/'});
      expect(got.single.baselineTags, <String>{
        HostIdentity.credentialTagOf('t'),
      });
    });

    test('deleting the canonical address merges it into the new key', () {
      final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 't'),
        const _Row('http://b', token: 't'),
      ], fallbackToken: null);
      final HostIdentityBook<_Row> after = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://b', token: 't'),
      ], fallbackToken: null);
      final List<HostKeyMerge> got = hostKeyMerges(after, before: before);
      expect(got.single.into.key, 'http://b');
      expect(got.single.keys, <String>{'http://a'});
    });

    test('rows landing on two hosts are not merged', () {
      final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 't'),
        const _Row('http://b', token: 't'),
      ], fallbackToken: null);
      final HostIdentityBook<_Row> after = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', token: 'x'),
        const _Row('http://b', token: 'y'),
      ], fallbackToken: null);
      expect(hostKeyMerges(after, before: before), isEmpty);
    });

    test('pairing a second host does not pull the old host into it', () {
      // 老配置：一台 host M1，两条明文老地址，行内没有凭据，靠全局键 T1 鉴权。用链接
      // 配对另一台 host X（hostId Hx、https 带指纹、行内 T2），全局键随之改成 T2。
      const List<_Row> before = <_Row>[
        _Row('http://192.168.1.10:8765'),
        _Row('http://m1.ddns.net:8765'),
      ];
      // 配对前先记下 X 的地址（还没有 hostId、借着全局键 T1），签发时锚点补标 Hx。
      const _Row xAdded = _Row(
        'https://192.168.1.20:8766',
        fingerprintSha256: 'aa:bb',
      );
      const _Row x = _Row(
        'https://192.168.1.20:8766',
        hostId: 'Hx',
        fingerprintSha256: 'aa:bb',
      );
      final List<_Row> after = issueHostCredential<_Row>(
        HostIdentityBook<_Row>(<_Row>[...before, xAdded], fallbackToken: 'T1'),
        <_Row>[...before, x],
        anchor: 2,
        credential: 'T2',
        reportedHostId: 'Hx',
        anchorDetached: false,
        withCredential: _withToken,
      ).rows;
      expect(after.map((_Row r) => r.token), <String?>['T1', 'T1', 'T2']);
      final HostIdentityBook<_Row> a = HostIdentityBook<_Row>(
        after,
        fallbackToken: 'T2',
      );
      final HostIdentityBook<_Row> b = HostIdentityBook<_Row>(
        before,
        fallbackToken: 'T1',
      );
      // M1 的两行身份不变：仍是 T1 的凭据作用域，没被认领成 Hx。
      expect(a.identityOf(after[0]), b.identityOf(before[0]));
      expect(a.identityOf(after[1]), b.identityOf(before[1]));
      final String t1 = HostIdentity.credentialTagOf('T1');
      for (final HostKeyMerge m in hostKeyMerges(a, before: b)) {
        if (m.into != const HostIdentity.hostId('Hx')) continue;
        // Hx 只收它自己所用凭据（T2）的前任槽。
        expect(m.keys, isEmpty, reason: '$m');
        expect(m.baselineTags, <String>{
          HostIdentity.credentialTagOf('T2'),
        }, reason: '$m');
        expect(m.baselineTags, isNot(contains(t1)), reason: '$m');
      }
    });

    test('a scope that vanished only because its credential drifted is not '
        'merged', () {
      // 不经实体化、全局键直接漂到另一台 host 的凭据：老行按凭据相等被认领成 Hx，但
      // 这不是身份证据——B 的键与基线槽不得并进 Hx。
      const List<_Row> before = <_Row>[_Row('http://m1:8765')];
      const List<_Row> after = <_Row>[
        _Row('http://m1:8765'),
        _Row(
          'https://x:8766',
          hostId: 'Hx',
          fingerprintSha256: 'aa',
          token: 'T2',
        ),
      ];
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(after, fallbackToken: 'T2'),
        before: HostIdentityBook<_Row>(before, fallbackToken: 'T1'),
      );
      for (final HostKeyMerge m in got) {
        expect(
          m.baselineTags,
          isNot(contains(HostIdentity.credentialTagOf('T1'))),
        );
      }
    });

    test('the same url re-paired with a new credential is not merged', () {
      // 同一 URL 换了凭据、学到 hostId（重新配对，可能已是另一台机器）：URL 不是 host
      // 身份，旧作用域的键与基线槽不并进新 hostId。
      final List<HostKeyMerge> got = hostKeyMerges(
        HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', hostId: 'H', token: 'new'),
        ], fallbackToken: null),
        before: HostIdentityBook<_Row>(<_Row>[
          const _Row('http://a', token: 'old'),
        ], fallbackToken: null),
      );
      for (final HostKeyMerge m in got) {
        expect(m.keys, isNot(contains('http://a')));
        expect(
          m.baselineTags,
          isNot(contains(HostIdentity.credentialTagOf('old'))),
        );
      }
    });

    test('pinning leaves rows with their own credential untouched', () {
      const List<_Row> rows = <_Row>[_Row('http://a', token: 'own')];
      expect(
        identical(
          issueHostCredential<_Row>(
            HostIdentityBook<_Row>(rows, fallbackToken: 'g'),
            rows,
            anchor: null,
            credential: 'h',
            reportedHostId: null,
            anchorDetached: false,
            withCredential: _withToken,
          ).rows,
          rows,
        ),
        isTrue,
      );
      const List<_Row> bare = <_Row>[_Row('http://b')];
      expect(
        identical(
          issueHostCredential<_Row>(
            HostIdentityBook<_Row>(bare, fallbackToken: 'g'),
            bare,
            anchor: null,
            credential: 'g',
            reportedHostId: null,
            anchorDetached: false,
            withCredential: _withToken,
          ).rows,
          bare,
        ),
        isTrue,
      );
    });

    test('re-pairing a host moves its claimed fallback rows along', () {
      // S1：LAN 行带 hostId H、行内 T1；WAN 是手填地址、行内凭据为空、靠全局键 T1
      // （凭据相等被认领成 H）。经 LAN 重配拿到 T2：WAN 也换 T2，身份仍是 H。
      const List<_Row> before = <_Row>[
        _Row(
          'https://lan:8766',
          hostId: 'H',
          fingerprintSha256: 'aa',
          token: 'T1',
        ),
        _Row('http://wan.ddns:8765'),
      ];
      final HostIdentityBook<_Row> b = HostIdentityBook<_Row>(
        before,
        fallbackToken: 'T1',
      );
      expect(b.identityOf(before[1]), const HostIdentity.hostId('H'));
      final List<_Row> after = issueHostCredential<_Row>(
        b,
        before,
        anchor: 0,
        credential: 'T2',
        reportedHostId: 'H',
        anchorDetached: false,
        withCredential: _withToken,
      ).rows;
      expect(after.map((_Row r) => r.token), <String?>['T2', 'T2']);
      final HostIdentityBook<_Row> a = HostIdentityBook<_Row>(
        after,
        fallbackToken: 'T2',
      );
      expect(a.identityOf(after[1]), const HostIdentity.hostId('H'));
      expect(a.hosts, <HostIdentity>[const HostIdentity.hostId('H')]);
    });

    test('re-pairing through a borrowed legacy row only moves that row', () {
      // S2：两条老地址都只借全局键 S，谁也没有行内凭据。经 LAN 重配拿到 hostId H 与 T2。
      // 这份数据与「先记下新 host 的地址再配对」（上面 pairing a second host）一模一样，
      // 判不出 WAN 是不是同一台：LAN 归 H，WAN 实体化 S、仍按 S 归一台，状态跟着 S 的
      // 作用域走（规范键换成 WAN），不并给 H。
      const List<_Row> before = <_Row>[
        _Row('http://a-lan:8765'),
        _Row('http://b-wan:8765'),
      ];
      final HostIdentityBook<_Row> b = HostIdentityBook<_Row>(
        before,
        fallbackToken: 'S',
      );
      final HostCredentialIssue<_Row> issue = issueHostCredential<_Row>(
        b,
        <_Row>[const _Row('http://a-lan:8765', hostId: 'H'), before[1]],
        anchor: 0,
        credential: 'T2',
        reportedHostId: 'H',
        anchorDetached: false,
        withCredential: _withToken,
      );
      expect(issue.reissued, isNull);
      expect(issue.rows.map((_Row r) => r.token), <String?>['T2', 'S']);
      final HostIdentityBook<_Row> a = HostIdentityBook<_Row>(
        issue.rows,
        fallbackToken: 'T2',
      );
      final HostIdentity scope = b.identityOf(before[0])!;
      expect(a.identityOf(issue.rows[1]), scope);
      final List<HostKeyMerge> merges = hostKeyMerges(
        a,
        before: b,
        reissued: issue.reissued,
      );
      for (final HostKeyMerge m in merges) {
        if (m.into == const HostIdentity.hostId('H')) {
          expect(m.keys, isNot(contains('http://a-lan:8765')), reason: '$m');
          expect(m.baselineTags, isNot(contains(scope.baselineTag)));
        }
      }
      expect(
        merges.singleWhere((HostKeyMerge m) => m.into == scope).keys,
        contains('http://a-lan:8765'),
      );
    });

    test('re-pairing through a row with its own credential moves its scope '
        'along', () {
      // 锚点带着行内凭据 old（host 签发给它的），另一条老地址借全局键 old：同一个作用域。
      // 经锚点重配拿到 H 与 T2：两条都换 T2、都归 H，作用域的键与基线槽并进 H。
      const List<_Row> before = <_Row>[
        _Row('http://a-lan:8765', token: 'old'),
        _Row('http://b-wan:8765'),
      ];
      final HostIdentityBook<_Row> b = HostIdentityBook<_Row>(
        before,
        fallbackToken: 'old',
      );
      final HostIdentity scope = b.identityOf(before[0])!;
      final HostCredentialIssue<_Row> issue = issueHostCredential<_Row>(
        b,
        <_Row>[
          const _Row('http://a-lan:8765', hostId: 'H', token: 'old'),
          before[1],
        ],
        anchor: 0,
        credential: 'T2',
        reportedHostId: 'H',
        anchorDetached: false,
        withCredential: _withToken,
      );
      expect(issue.reissued, scope);
      expect(issue.rows.map((_Row r) => r.token), <String?>['T2', 'T2']);
      final HostIdentityBook<_Row> a = HostIdentityBook<_Row>(
        issue.rows,
        fallbackToken: 'T2',
      );
      const HostIdentity h = HostIdentity.hostId('H');
      expect(a.hosts, <HostIdentity>[h]);
      final List<HostKeyMerge> merges = hostKeyMerges(
        a,
        before: b,
        reissued: issue.reissued,
      );
      expect(merges.map((HostKeyMerge m) => m.into), <HostIdentity>[h]);
      expect(merges.single.keys, contains('http://a-lan:8765'));
      expect(merges.single.baselineTags, contains(scope.baselineTag));
      // 没有签发的认定，同样的前后两本账不并（凭据换了不算证据）。
      expect(
        hostKeyMerges(a, before: b),
        everyElement(
          isA<HostKeyMerge>().having(
            (HostKeyMerge m) => m.baselineTags,
            'baselineTags',
            isNot(contains(scope.baselineTag)),
          ),
        ),
      );
    });

    test('a borrowed anchor does not pull in the owner of the credential', () {
      // BUG-1550：A 已配对（行内 ta），B 是刚记下、借全局键 ta 的地址。配对 B（v1 没报
      // hostId）：只有 B 换 tb，A 不动。
      const List<_Row> before = <_Row>[
        _Row('http://peer-a:8765', token: 'ta'),
        _Row('http://peer-b:8765'),
      ];
      final HostCredentialIssue<_Row> issue = issueHostCredential<_Row>(
        HostIdentityBook<_Row>(before, fallbackToken: 'ta'),
        before,
        anchor: 1,
        credential: 'tb',
        reportedHostId: null,
        anchorDetached: false,
        withCredential: _withToken,
      );
      expect(issue.reissued, isNull);
      expect(issue.rows.map((_Row r) => r.token), <String?>['ta', 'tb']);
    });

    test('a borrowed anchor confirmed by the reported hostId reissues its '
        'host', () {
      // S1 经 WAN 重配：WAN 借全局键 T1、按凭据相等被认领成 H，host 这次自报的也是 H。
      const List<_Row> before = <_Row>[
        _Row(
          'https://lan:8766',
          hostId: 'H',
          fingerprintSha256: 'aa',
          token: 'T1',
        ),
        _Row('http://wan.ddns:8765'),
      ];
      final HostCredentialIssue<_Row> issue = issueHostCredential<_Row>(
        HostIdentityBook<_Row>(before, fallbackToken: 'T1'),
        before,
        anchor: 1,
        credential: 'T2',
        reportedHostId: 'H',
        anchorDetached: false,
        withCredential: _withToken,
      );
      expect(issue.rows.map((_Row r) => r.token), <String?>['T2', 'T2']);
    });

    test('a detached anchor does not reissue its former host', () {
      const List<_Row> before = <_Row>[
        _Row('https://x:1', hostId: 'Hold', token: 'old'),
        _Row('https://y:1', hostId: 'Hold', token: 'old'),
      ];
      final List<_Row> after = issueHostCredential<_Row>(
        HostIdentityBook<_Row>(before, fallbackToken: null),
        <_Row>[const _Row('https://x:1', hostId: 'Hnew'), before[1]],
        anchor: 0,
        credential: 'new',
        reportedHostId: 'Hnew',
        anchorDetached: true,
        withCredential: _withToken,
      ).rows;
      expect(after.map((_Row r) => r.token), <String?>['new', 'old']);
    });

    test('an anchor claimed by another hostId does not reissue that host', () {
      // 锚点写入前凭凭据被认领成 H1，host 这次自报的却是 H2（认领判据不成立）：H1 的行
      // 不换凭据，只实体化。
      const List<_Row> before = <_Row>[
        _Row('https://h1:1', hostId: 'H1', fingerprintSha256: 'aa', token: 'g'),
        _Row('http://anchor:1'),
      ];
      final List<_Row> after = issueHostCredential<_Row>(
        HostIdentityBook<_Row>(before, fallbackToken: 'g'),
        before,
        anchor: 1,
        credential: 'new',
        reportedHostId: 'H2',
        anchorDetached: false,
        withCredential: _withToken,
      ).rows;
      expect(after.map((_Row r) => r.token), <String?>['g', 'new']);
    });

    test('live keys are never merged away', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', hostId: 'H', token: 't'),
      ], fallbackToken: null);
      for (final List<HostKeyMerge> got in <List<HostKeyMerge>>[
        hostKeyMerges(book, before: book),
        hostKeyMerges(book),
      ]) {
        // 前任凭据槽每次都列出（归并是幂等的空操作），键不列。
        expect(got.single.keys, isEmpty);
        expect(got.single.baselineTags, <String>{
          HostIdentity.credentialTagOf('t'),
        });
      }
    });
  });
}
