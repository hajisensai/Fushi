import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_install.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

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

  group('requiredEngine', () {
    final ReaderEngineScript engine = ReaderEngineBundle.script(
      ReaderViewMode.vn,
    );

    test('asks the document before the first segment, only when given', () {
      const Map<ReaderInjectionSegment, String> segments =
          <ReaderInjectionSegment, String>{ReaderInjectionSegment.boot: 'BOOT'};
      final String guarded = ReaderInjectionBatch(
        segments,
        requiredEngine: engine,
      ).script;
      final int asked = guarded.indexOf(
        'if (window.__fushiEngineId !== "${engine.id}") return ',
      );
      expect(asked, isNonNegative);
      expect(asked, lessThan(guarded.indexOf('try {')));
      expect(
        ReaderInjectionBatch(segments).script,
        isNot(contains('__fushiEngineId')),
      );
    });

    Future<ReaderEngineInstallOutcome> inject(
      List<Object?> replies, {
      required List<String> sent,
      bool current = true,
      List<bool>? missing,
    }) async => (await injectReaderChapterEngine(
      bridge: 'BRIDGE',
      engine: engine,
      segments: const <ReaderInjectionSegment, String>{
        ReaderInjectionSegment.boot: 'BOOT',
      },
      evaluate: (String script) async {
        sent.add(script);
        return replies[sent.length - 1];
      },
      isCurrent: () => current,
      onEngineMissing: ({required bool referenced}) => missing?.add(referenced),
    )).outcome;

    test('engine in place: one round trip without its source', () async {
      final List<String> sent = <String>[];
      expect(
        await inject(<Object?>['{"bridge":true,"boot":true}'], sent: sent),
        ReaderEngineInstallOutcome.installed,
      );
      expect(sent.single, isNot(contains(engine.source)));
      expect(
        sent.single.indexOf('BRIDGE'),
        lessThan(sent.single.indexOf('BOOT')),
      );
    });

    test('engine missing: sent again with its source, before boot', () async {
      final List<String> sent = <String>[];
      final List<bool> missing = <bool>[];
      expect(
        await inject(
          <Object?>[
            '{"engineMissing":true,"engineReferenced":false}',
            '{"bridge":true,"engine":true,"boot":true}',
          ],
          sent: sent,
          missing: missing,
        ),
        ReaderEngineInstallOutcome.installed,
      );
      expect(missing, <bool>[false]);
      expect(sent, hasLength(2));
      final int source = sent.last.indexOf(engine.source);
      expect(source, greaterThan(sent.last.indexOf('BRIDGE')));
      expect(source, lessThan(sent.last.indexOf('BOOT')));
    });

    test('a failed second attempt is failed, never retried', () async {
      for (final Object? reply in <Object?>[
        null,
        '{"bridge":true,"boot":true}',
        '{"bridge":true,"engine":false,"boot":false}',
        '{"engineMissing":true}',
      ]) {
        final List<String> sent = <String>[];
        expect(
          await inject(<Object?>['{"engineMissing":true}', reply], sent: sent),
          ReaderEngineInstallOutcome.failed,
          reason: '$reply',
        );
        expect(sent, hasLength(2));
      }
    });

    test(
      'an unreadable first reply is failed, a stale one superseded',
      () async {
        final List<String> sent = <String>[];
        expect(
          await inject(<Object?>[null], sent: sent),
          ReaderEngineInstallOutcome.failed,
        );
        expect(
          await inject(
            <Object?>['{"engineMissing":true}'],
            sent: sent..clear(),
            current: false,
          ),
          ReaderEngineInstallOutcome.superseded,
        );
        expect(sent, hasLength(1));
      },
    );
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
