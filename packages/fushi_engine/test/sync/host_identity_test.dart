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
