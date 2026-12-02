import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

// 两条形状边界（fushi_failures）：不可信数据取值失败 → FormatException（边界接住、给错误态）；
// 本进程契约应答取值失败 → InvariantError（编程错误，穿过 on Exception 边界）。
void main() {
  group('parseUntrusted', () {
    test('cast / index / positional failures become FormatException', () {
      expect(
        () => parseUntrusted<Object?, String>(
          'doc',
          <String, Object?>{'k': 1},
          (Object? j) {
            return (j! as Map<String, Object?>)['k']! as String;
          },
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseUntrusted<Object?, Object?>(
          'doc',
          <Object?>[],
          (Object? j) => (j! as List<Object?>)[3],
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('parseContract', () {
    test('well-formed replies decode as usual', () {
      expect(
        parseContract<Object?, int>('srs reply', <String, Object?>{
          'n': 3,
        }, (Object? r) => (r! as Map<String, Object?>)['n']! as int),
        3,
      );
    });

    test('shape mismatches are programming errors, never Exceptions', () {
      for (final Object? Function(Object? r) parse
          in <Object? Function(Object?)>[
            (Object? r) => (r! as Map<String, Object?>)['n']! as String,
            (Object? r) => (r! as List<Object?>)[5],
            (Object? r) => (r as dynamic).nope,
          ]) {
        expect(
          () => parseContract<Object?, Object?>('srs reply', <String, Object?>{
            'n': 3,
          }, parse),
          throwsA(
            isA<InvariantError>().having(
              (InvariantError e) => e.message,
              'message',
              contains('srs reply'),
            ),
          ),
        );
      }
    });
  });
}
