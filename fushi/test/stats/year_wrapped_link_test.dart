import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/incoming_fushi_link.dart';
import 'package:fushi/src/stats/wrapped/year_wrapped_link.dart';

String _link(String year, String back) =>
    'fushi://wrapped?year=$year&return=${Uri.encodeComponent(back)}';

void main() {
  final DateTime now = DateTime(2026, 12, 3);

  YearWrappedLink? parse(String url) => YearWrappedLink.tryParse(url, now: now);

  test('官网与镜像地址原样回跳，去掉 query / 片段', () {
    expect(
      parse(_link('2025', 'https://fushi.moe/wrapped/?lang=ja#d=old')),
      YearWrappedLink(
        year: 2025,
        returnUri: Uri.parse('https://fushi.moe/wrapped/'),
      ),
    );
    expect(
      parse(
        _link('2026', 'https://hajisensai.github.io/fushi.moe/wrapped/'),
      )!.returnUri,
      Uri.parse('https://hajisensai.github.io/fushi.moe/wrapped/'),
    );
    expect(
      parse(
        _link('2026', 'http://127.0.0.1:8765/wrapped/index.html'),
      )!.returnUri,
      YearWrappedLink.defaultReturn,
      reason: '回环地址也只认 /wrapped/ 结尾',
    );
    expect(
      parse(_link('2026', 'http://127.0.0.1:8765/wrapped/'))!.returnUri,
      Uri.parse('http://127.0.0.1:8765/wrapped/'),
    );
  });

  test('白名单外的回跳地址回落到官网正式地址', () {
    for (final String back in <String>[
      'https://evil.example/wrapped/',
      'https://fushi.moe.evil.example/wrapped/',
      'https://fushi.moe/other/',
      'https://fushi.moe:8443/wrapped/',
      'https://user:pw@fushi.moe/wrapped/',
      'http://fushi.moe/wrapped/',
      'http://192.168.1.2/wrapped/',
      'javascript:alert(1)//wrapped/',
      'file:///C:/wrapped/',
    ]) {
      expect(
        parse(_link('2025', back))!.returnUri,
        YearWrappedLink.defaultReturn,
        reason: back,
      );
    }
    expect(parse('fushi://wrapped')!.returnUri, YearWrappedLink.defaultReturn);
  });

  test('年份缺省 / 越界取今年', () {
    expect(parse('fushi://wrapped')!.year, 2026);
    expect(parse('fushi://wrapped?year=2027')!.year, 2026);
    expect(parse('fushi://wrapped?year=1999')!.year, 2026);
    expect(parse('fushi://wrapped?year=abc')!.year, 2026);
    expect(parse('fushi://WRAPPED?year=2024')!.year, 2024);
  });

  test('别的 scheme / host 不认；分类器归到 wrapped', () {
    expect(parse('https://fushi.moe/wrapped/'), isNull);
    expect(parse('fushi://leaderboard/user/abc'), isNull);
    expect(
      FushiIncomingLink.classify(_link('2025', 'https://fushi.moe/wrapped/')),
      isA<WrappedIncomingLink>(),
    );
  });
}
