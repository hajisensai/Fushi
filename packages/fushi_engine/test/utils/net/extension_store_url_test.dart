import 'package:fushi_engine/utils/net/extension_store_url.dart';
import 'package:test/test.dart';

void main() {
  test('全角句点 / 表意句号 / 首尾空白归一化后才解析', () {
    final ExtensionStoreUrlCheck check = checkExtensionStoreUrl(
      '  https://raw．githubusercontent。com/a/index.min.json ',
      allowInsecure: false,
    );
    expect(check.problem, isNull);
    expect(
      check.uri.toString(),
      'https://raw.githubusercontent.com/a/index.min.json',
    );
  });

  test('明文 http 只有显式同意才放行', () {
    expect(
      checkExtensionStoreUrl('http://a.b/i.json', allowInsecure: false).problem,
      ExtensionStoreUrlProblem.insecure,
    );
    expect(
      checkExtensionStoreUrl('http://a.b/i.json', allowInsecure: true).uri,
      Uri.parse('http://a.b/i.json'),
    );
    expect(isInsecureExtensionStoreUrl(' http://a.b/i.json'), isTrue);
    expect(isInsecureExtensionStoreUrl('https://a.b/i.json'), isFalse);
  });

  test('非 http(s) 与没有 host 的地址判无效', () {
    for (final String raw in <String>['ftp://x/y', 'not a url', '/rel/path']) {
      expect(
        checkExtensionStoreUrl(raw, allowInsecure: true).problem,
        ExtensionStoreUrlProblem.invalid,
        reason: raw,
      );
    }
    expect(
      () => requireExtensionStoreUrl('ftp://x/y', allowInsecure: true),
      throwsA(isA<ExtensionStoreUrlException>()),
    );
  });
}
