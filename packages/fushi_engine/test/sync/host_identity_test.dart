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

  group('hostIdentityAdoptions', () {
    test('a legacy row learning its hostId is one adoption', () {
      final HostIdentityBook<_Row> before = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a/', token: 't'),
        const _Row('http://b', token: 't'),
      ], fallbackToken: null);
      final HostIdentityBook<_Row> after = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a/', hostId: 'H', token: 't'),
        const _Row('http://b', token: 't'),
      ], fallbackToken: null);
      final List<({CredentialScopeIdentity from, HostIdIdentity to})> got =
          hostIdentityAdoptions(before, after);
      expect(got, hasLength(1));
      expect(got.single.from.key, 'http://a');
      expect(got.single.from.credentialTag, HostIdentity.credentialTagOf('t'));
      expect(got.single.to.hostId, 'H');
    });

    test('nothing changes, nothing adopted', () {
      final HostIdentityBook<_Row> book = HostIdentityBook<_Row>(<_Row>[
        const _Row('http://a', hostId: 'H', token: 't'),
      ], fallbackToken: null);
      expect(hostIdentityAdoptions(book, book), isEmpty);
    });
  });
}
