import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 拍板卡 w64VNcTngq ①：Yomitan 同名的 `{url}` / `{url-plain}`。
void main() {
  const AnkiMiningPayload payload = AnkiMiningPayload(
    expression: '言葉',
    matched: '言葉',
  );
  String render(String template, String? url) => AnkiHandlebarRenderer.render(
    template,
    payload,
    AnkiMiningContext(sentence: '', documentTitle: '題', sourceUrl: url),
  );

  test('{url} 是文字为网址本身的链接，{url-plain} 只有网址', () {
    const String url = 'https://example.com/watch?v=1&t=2';
    expect(
      render('{url}', url),
      '<a href="https://example.com/watch?v=1&amp;t=2">'
      'https://example.com/watch?v=1&amp;t=2</a>',
    );
    expect(render('{url-plain}', url), 'https://example.com/watch?v=1&amp;t=2');
  });

  test('没有网页来源、或不是 http(s)：两个都是空串，不往卡面写可执行链接', () {
    for (final String? url in <String?>[
      null,
      '',
      'javascript:alert(1)',
      'file:///etc/passwd',
      'https:///no-host',
    ]) {
      expect(render('{url}', url), '', reason: '$url');
      expect(render('{url-plain}', url), '', reason: '$url');
    }
  });

  test('网址要到制卡那一刻才知道：映射了它的字段在高级制卡里不预填空值', () {
    expect(AnkiNoteComposer.isLateBoundTemplate('{url}'), isTrue);
    expect(AnkiNoteComposer.isLateBoundTemplate('来源 {url-plain}'), isTrue);
  });
}
