import 'package:fushi_engine/sync/library_item_address.dart';
import 'package:test/test.dart';

/// 反馈 39Tv_85pG7：名字与地址分开的唯一实现。
void main() {
  const String slashTitle = '【12/12 第一卷发售！】雪と桜';

  test('普通名字的地址与旧版本逐字节相同', () {
    for (final String title in <String>[
      '吾輩は猫である',
      'Wait... What',
      'What?',
      '100% C# & more',
      '~tilde',
    ]) {
      expect(LibraryItemAddress.isPlain(title), isTrue, reason: title);
      expect(
        LibraryItemAddress.plainSegment(title),
        Uri.encodeComponent(title),
      );
      expect(LibraryItemAddress.segmentText(title), title);
      expect(LibraryItemAddress.idOf(title), title);
    }
  });

  test('不能当一个路径段的名字：不透明标识只含 URL 安全字符，且可还原', () {
    for (final String title in <String>[
      slashTitle,
      r'back\slash',
      '..',
      '.',
      'x/cover',
      'x/progress',
      '~id1.abc',
      '😀/𠮷',
    ]) {
      expect(LibraryItemAddress.isPlain(title), isFalse, reason: title);
      final String token = LibraryItemAddress.segmentText(title);
      expect(token, matches(RegExp(r'^[A-Za-z0-9._~-]+$')), reason: title);
      expect(Uri.encodeComponent(token), token);
      expect(LibraryItemAddress.idOf(token), title);
    }
  });

  test('恰好以前缀开头、但不是合法标识的书名仍是书名', () {
    for (final String title in <String>[
      '~id1.',
      '~id1.上',
      '~id1.A',
      '~id1.=',
    ]) {
      expect(LibraryItemAddress.isOpaque(title), isFalse, reason: title);
      expect(LibraryItemAddress.idOf(title), title);
    }
  });

  test('老 client 的 %2F 在解码前换成不透明标识，子路径保留', () {
    final String token = LibraryItemAddress.encodeOpaque(slashTitle);
    final String encoded = Uri.encodeComponent(slashTitle);
    expect(encoded, contains('%2F'));
    for (final String tail in <String>['', '/cover', '/progress']) {
      expect(
        LibraryItemAddress.canonicalize('/api/library/books/$encoded$tail'),
        '/api/library/books/$token$tail',
      );
    }
    expect(
      LibraryItemAddress.canonicalize('/api/library/localaudio/a%2fb'),
      '/api/library/localaudio/${LibraryItemAddress.encodeOpaque('a/b')}',
    );
  });

  test('穿越写法、别的集合、不含斜杠的路径原样不动', () {
    for (final String path in <String>[
      '/api/library/books/%2e%2e%2fevil',
      '/api/library/books/..%2F..%5Cevil',
      '/api/library/books/a%2Fb%5Cc',
      '/api/library/books/${Uri.encodeComponent('吾輩')}',
      '/api/library/books',
      '/api/library/dictionaries/a%2Fb',
      '/api/library/videos/video%2Fx/cover',
      '/fushi-sync/a%2Fb',
    ]) {
      expect(LibraryItemAddress.canonicalize(path), path);
    }
  });

  test('视频 id 的层级逐段编码，# 与 ? 不会截断地址', () {
    expect(
      LibraryItemAddress.videoPath('video/C# 入門?'),
      'video/${Uri.encodeComponent('C# 入門?')}',
    );
  });
}
