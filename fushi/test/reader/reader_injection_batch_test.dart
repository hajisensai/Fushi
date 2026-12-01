import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';

/// 装章那一次注入的分段与成败回读。段在 JS 里真执行（含「引擎 install 抛错时其余段
/// 照常、失败经 onInjectionSegmentFailed 回报」）的行为测试在
/// test/js/reader_engine_injection.test.mjs，用的是本类产出的同一个外壳（夹具对拍）。
void main() {
  group('ReaderInjectionBatch.script', () {
    test('each segment is its own try/catch unit, in insertion order', () {
      final String script =
          ReaderInjectionBatch(<ReaderInjectionSegment, String>{
            ReaderInjectionSegment.engine: 'ENGINE_SRC',
            ReaderInjectionSegment.audiobookBridge: 'BRIDGE_SRC',
            ReaderInjectionSegment.highlightBridge: 'HL_SRC',
          }).script;
      final int engine = script.indexOf('ENGINE_SRC');
      final int bridge = script.indexOf('BRIDGE_SRC');
      final int hl = script.indexOf('HL_SRC');
      expect(engine, greaterThan(0));
      expect(bridge, greaterThan(engine));
      expect(hl, greaterThan(bridge));
      expect('try { (function(deferred) {'.allMatches(script).length, 3);
      expect(script, contains('})(deferredFor("engine")); ok["engine"]'));
      expect(script, contains('catch (e) { fail("engine", e); }'));
      expect(script, contains('ok["audiobookBridge"] = true;'));
      expect(script, contains(kReaderInjectionSegmentFailedHandler));
      expect(script.trimRight(), endsWith('return JSON.stringify(ok);\n})()'));
    });
  });

  group('ReaderInjectionResult.parse', () {
    test('reads the per-segment outcome from the JSON text', () {
      final ReaderInjectionResult result = ReaderInjectionResult.parse(
        '{"engine":true,"boot":false,"audiobookBridge":true}',
      );
      expect(result.succeeded(ReaderInjectionSegment.engine), isTrue);
      expect(result.succeeded(ReaderInjectionSegment.boot), isFalse);
      expect(result.succeeded(ReaderInjectionSegment.audiobookBridge), isTrue);
      expect(result.succeeded(ReaderInjectionSegment.highlightBridge), isFalse);
    });

    test('accepts an already decoded map', () {
      final ReaderInjectionResult result = ReaderInjectionResult.parse(
        <String, Object?>{'audiobookBridge': true},
      );
      expect(result.succeeded(ReaderInjectionSegment.audiobookBridge), isTrue);
    });

    test('anything unreadable counts as not succeeded (no commit)', () {
      for (final Object? raw in <Object?>[
        null,
        '',
        'not json',
        '[]',
        '{"audiobookBridge":"true"}',
        '{"audiobookBridge":1}',
      ]) {
        expect(
          ReaderInjectionResult.parse(
            raw,
          ).succeeded(ReaderInjectionSegment.audiobookBridge),
          isFalse,
          reason: '$raw',
        );
      }
    });
  });

  test('wire names round-trip and are unique', () {
    final Set<String> names = <String>{};
    for (final ReaderInjectionSegment segment
        in ReaderInjectionSegment.values) {
      expect(names.add(segment.wireName), isTrue);
      expect(ReaderInjectionSegment.fromWireName(segment.wireName), segment);
    }
    expect(ReaderInjectionSegment.fromWireName('nope'), isNull);
  });
}
