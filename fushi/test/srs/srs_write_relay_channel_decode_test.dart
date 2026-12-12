// BUG-5657：复习写入转交的跨进程消息形状不符是运行期失败，抛 Exception（SrsWriteRelayException /
// FormatException），不以 TypeError 穿过调用方 `on Exception` 的错误边界。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_write_relay.dart' show SrsWriteRelayException;
import 'package:fushi/src/srs/srs_write_relay_channel.dart';

void main() {
  test('JSON 对象串解成 Map', () {
    expect(
      decodeSrsWriteRelayMessage('{"ok":true,"n":1}', what: 'reply'),
      <String, Object?>{'ok': true, 'n': 1},
    );
  });

  test('不是字符串：SrsWriteRelayException', () {
    expect(
      () => decodeSrsWriteRelayMessage(42, what: 'execute request'),
      throwsA(isA<SrsWriteRelayException>()),
    );
    expect(
      () => decodeSrsWriteRelayMessage(null, what: 'execute request'),
      throwsA(isA<SrsWriteRelayException>()),
    );
  });

  test('不是 JSON 对象：SrsWriteRelayException', () {
    for (final String raw in <String>['[1,2]', '"text"', '3', 'null']) {
      expect(
        () => decodeSrsWriteRelayMessage(raw, what: 'reply'),
        throwsA(isA<SrsWriteRelayException>()),
        reason: raw,
      );
    }
  });

  test('不是 JSON：FormatException（Exception，不是 Error）', () {
    expect(
      () => decodeSrsWriteRelayMessage('{not json', what: 'reply'),
      throwsA(isA<FormatException>()),
    );
  });
}
