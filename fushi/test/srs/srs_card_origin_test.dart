// BUG-5640：卡面的源（外壳 / 媒体 / 字体所在）与规范地址的换算。Linux 的卡面挂在本机回环服务上
// 自己的一段 `http://127.0.0.1:<端口>/<令牌>`，供给逻辑只认 `https://srs.local/…`。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';

void main() {
  final SrsCardOrigin loopback = SrsCardOrigin.loopback(
    port: 41234,
    token: 'a1b2',
  );

  test('三种源的媒体前缀、外壳与字体地址', () {
    expect(
      SrsCardOrigin.interceptHttps.mediaPrefix,
      'https://srs.local/media/',
    );
    expect(
      SrsCardOrigin.customScheme.mediaPrefix,
      'fushi-srs://srs.local/media/',
    );
    expect(loopback.mediaPrefix, 'http://127.0.0.1:41234/a1b2/media/');
    expect(loopback.shellUrl, loopback.mediaPrefix);
    expect(
      loopback.fontUrl('C:/fonts/a b.ttf'),
      'http://127.0.0.1:41234/a1b2$kSrsFontPath'
      '${Uri.encodeComponent('C:/fonts/a b.ttf')}',
    );
    expect(SrsCardOrigin.interceptHttps.isCustomScheme, isFalse);
    expect(SrsCardOrigin.customScheme.isCustomScheme, isTrue);
    expect(loopback.isCustomScheme, isFalse);
  });

  test('本源下的地址换成规范地址，路径 / 查询 / 片段原样保留', () {
    expect(
      loopback.canonical(Uri.parse('${loopback.mediaPrefix}a%20b.png')),
      Uri.parse('https://srs.local/media/a%20b.png'),
    );
    expect(
      loopback.canonical(Uri.parse('${loopback.mediaPrefix}?x=1#t')),
      Uri.parse('https://srs.local/media/?x=1#t'),
    );
    expect(
      SrsCardOrigin.customScheme.canonical(
        Uri.parse('fushi-srs://srs.local/media/x.mp3'),
      ),
      Uri.parse('https://srs.local/media/x.mp3'),
    );
    expect(
      srsMediaNameFromUrl(
        loopback.canonical(Uri.parse('${loopback.mediaPrefix}_100%25.png'))!,
      ),
      '_100%.png',
    );
  });

  test('别的源、别的令牌、前缀相似的令牌都不算本源', () {
    for (final String url in <String>[
      'http://127.0.0.1:41234/a1b2x/media/a.png',
      'http://127.0.0.1:41234/zzzz/media/a.png',
      'http://127.0.0.1:41235/a1b2/media/a.png',
      'http://localhost:41234/a1b2/media/a.png',
      'https://srs.local/media/a.png',
      'http://127.0.0.1:41234/a1b2',
    ]) {
      expect(loopback.canonical(Uri.parse(url)), isNull, reason: url);
      expect(loopback.canonicalString(url), url, reason: url);
    }
    expect(
      SrsCardOrigin.interceptHttps.canonical(
        Uri.parse('https://srs.localhost/media/a.png'),
      ),
      isNull,
    );
  });

  test('canonicalString：点图交来的页内地址换回 srs.local，data: 等原样', () {
    expect(
      loopback.canonicalString('${loopback.mediaPrefix}_m.webp'),
      'https://srs.local/media/_m.webp',
    );
    expect(
      loopback.canonicalString('data:image/png;base64,AA'),
      'data:image/png;base64,AA',
    );
  });

  test('外壳判据：只有本源的媒体前缀本身（fragment 不论）', () {
    expect(loopback.isShellUrl(Uri.parse(loopback.shellUrl)), isTrue);
    expect(loopback.isShellUrl(Uri.parse('${loopback.shellUrl}#x')), isTrue);
    expect(
      loopback.isShellUrl(Uri.parse('${loopback.shellUrl}a.png')),
      isFalse,
    );
    expect(loopback.isShellUrl(Uri.parse('${loopback.shellUrl}?q=1')), isFalse);
    expect(
      loopback.isShellUrl(Uri.parse(SrsCardOrigin.interceptHttps.shellUrl)),
      isFalse,
    );
  });

  test('相等按根与传输', () {
    expect(SrsCardOrigin.loopback(port: 41234, token: 'a1b2'), loopback);
    expect(
      SrsCardOrigin.loopback(port: 41234, token: 'a1b3') == loopback,
      isFalse,
    );
  });
}
