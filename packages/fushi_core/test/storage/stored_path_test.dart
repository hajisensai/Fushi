import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// [StoredPath] 的文本形态是持久化格式：四种形态往返无损，不认识的形态抛错、不猜。
void main() {
  test('四种形态往返', () {
    final List<StoredPath> values = <StoredPath>[
      StoredPath.inRoot(StorageRootId.documents, 'fushi_books/a b/c.epub'),
      StoredPath.inRoot(StorageRootId.support, ''),
      StoredPath.inSource(42, 'Season 1/ep01.mkv'),
      StoredPath.external(r'D:\Media\x.mkv'),
      StoredPath.uri('content://com.android.externalstorage/tree/x'),
      StoredPath.uri('https://example.com/a?b=1'),
    ];
    for (final StoredPath value in values) {
      expect(StoredPath.parse(value.encode()), value, reason: value.encode());
    }
    expect(
      StoredPath.inRoot(StorageRootId.documents, 'a/b').encode(),
      'fushi-root://documents/a/b',
    );
    expect(StoredPath.inSource(7, '').encode(), 'fushi-src://7/');
    expect(StoredPath.external('/x').encode(), 'fushi-ext:/x');
  });

  test('非法 rel 在构造期拒绝', () {
    for (final String rel in <String>['/a', 'a//b', 'a/./b', '../a', r'a\b']) {
      expect(
        () => StoredPath.inRoot(StorageRootId.documents, rel),
        throwsArgumentError,
        reason: rel,
      );
    }
    expect(() => StoredPath.inSource(0, 'a'), throwsArgumentError);
    expect(() => StoredPath.external(''), throwsArgumentError);
    expect(() => StoredPath.uri('/abs/path'), throwsArgumentError);
    expect(
      () => StoredPath.uri('fushi-root://documents/a'),
      throwsArgumentError,
    );
  });

  test('不认识的形态抛 FormatException', () {
    for (final String stored in <String>[
      '/abs/path',
      r'C:\x',
      'fushi-root://nope/a',
      'fushi-root://documents',
      'fushi-src://abc/a',
      'fushi-src://007/a',
      'fushi-other:x',
    ]) {
      expect(
        () => StoredPath.parse(stored),
        throwsFormatException,
        reason: stored,
      );
    }
  });

  test('转换器往返', () {
    const StoredPathConverter converter = StoredPathConverter();
    final StoredPath value = StoredPath.inRoot(StorageRootId.temp, 'x');
    expect(converter.fromSql(converter.toSql(value)), value);
  });
}
