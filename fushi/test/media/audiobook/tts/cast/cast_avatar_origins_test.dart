import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cast_origins'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 解压好的一本最小 EPUB。
  String epub(String name, String text) {
    final Directory root = Directory(p.join(tmp.path, name));
    void write(String path, String content) => File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    write(
      'META-INF/container.xml',
      '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="book.opf"/></rootfiles></container>',
    );
    write(
      'book.opf',
      '<package xmlns="http://www.idpf.org/2007/opf"><metadata/><manifest>'
          '<item id="c" href="c.xhtml" media-type="application/xhtml+xml"/>'
          '</manifest><spine><itemref idref="c"/></spine></package>',
    );
    write(
      'c.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>$text</p></body>'
          '</html>',
    );
    return root.path;
  }

  test('EPUB 的内容标识只看正文，与解压在哪里无关', () {
    final String? a = epubCastOriginContent(epub('a', '本文'));
    expect(a, startsWith('epub:'));
    expect(epubCastOriginContent(epub('b', '本文')), a);
    expect(epubCastOriginContent(epub('c', '別の本文')), isNot(a));
  });

  test('没有识别块的漫画卷没有内容标识', () {
    expect(mangaCastOriginContent(blocks: 0, signature: 'content:x'), isNull);
    expect(
      mangaCastOriginContent(blocks: 2, signature: 'content:x'),
      'content:x',
    );
  });
}
