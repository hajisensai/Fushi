import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/render/tts_unvoiced.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:test/test.dart';

void main() {
  group('TtsVoiceBreaker', () {
    test('按声音分别计连败：别的声音成功不清零挂掉的那个', () {
      final TtsVoiceBreaker breaker = TtsVoiceBreaker(threshold: 3);
      expect(breaker.recordFailure('dead'), isFalse);
      breaker.recordSuccess('alive');
      expect(breaker.recordFailure('dead'), isFalse);
      breaker.recordSuccess('alive');
      expect(breaker.recordFailure('dead'), isTrue);
    });

    test('这个声音自己成功一句就清零', () {
      final TtsVoiceBreaker breaker = TtsVoiceBreaker(threshold: 2);
      expect(breaker.recordFailure('a'), isFalse);
      breaker.recordSuccess('a');
      expect(breaker.streakOf('a'), 0);
      expect(breaker.recordFailure('a'), isFalse);
      expect(breaker.recordFailure('a'), isTrue);
    });
  });

  test('ttsFailureIsPerLine 只认一句级的引擎失败', () {
    expect(
      ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.network)),
      isTrue,
    );
    expect(
      ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.unauthorized)),
      isFalse,
    );
    expect(ttsFailureIsPerLine(StateError('bug')), isFalse);
  });

  test('ttsMostlyUnvoiced：一句都没配上，或至少熔断线句数且没配上的更多', () {
    expect(
      ttsMostlyUnvoiced(failed: kTtsUnvoicedAbortStreak, voiced: 0),
      isTrue,
    );
    expect(
      ttsMostlyUnvoiced(failed: kTtsUnvoicedAbortStreak - 1, voiced: 1),
      isFalse,
    );
    expect(ttsMostlyUnvoiced(failed: 1, voiced: 0), isTrue);
    expect(ttsMostlyUnvoiced(failed: 0, voiced: 0), isFalse);
    expect(ttsNothingVoiced(failed: 3, voiced: 0), isTrue);
    expect(ttsNothingVoiced(failed: 30, voiced: 1), isFalse);
    expect(ttsNothingVoiced(failed: 0, voiced: 0), isFalse);
    expect(ttsMostlyUnvoiced(failed: 20, voiced: 20), isFalse);
    expect(ttsMostlyUnvoiced(failed: 21, voiced: 20), isTrue);
  });

  test('ttsUnvoicedCauses 按（声音, 失败码）分组，句数多的在前、结果稳定', () {
    expect(
      ttsUnvoicedCauses(<({String? voice, String code})>[
        (voice: 'b', code: 'tts_network'),
        (voice: 'a', code: 'tts_rejected'),
        (voice: 'b', code: 'tts_network'),
        (voice: null, code: 'clip_source_missing'),
        (voice: 'a', code: 'tts_network'),
      ]),
      <TtsUnvoicedCause>[
        const TtsUnvoicedCause(voice: 'b', code: 'tts_network', lines: 2),
        const TtsUnvoicedCause(
          voice: null,
          code: 'clip_source_missing',
          lines: 1,
        ),
        const TtsUnvoicedCause(voice: 'a', code: 'tts_network', lines: 1),
        const TtsUnvoicedCause(voice: 'a', code: 'tts_rejected', lines: 1),
      ],
    );
  });

  test('ttsLedgerUnvoicedCauses 取每句最近一次失败；账本没记的算 internal', () {
    final CastVoicingLedger ledger = CastVoicingLedger();
    ledger
      ..recordFailure(
        lineId: 'p0b0',
        text: 'x',
        voice: 'a',
        code: 'tts_network',
      )
      ..recordFailure(
        lineId: 'p0b0',
        text: 'x',
        voice: 'b',
        code: 'tts_serverError',
      );
    expect(
      ttsLedgerUnvoicedCauses(ledger, <String>['p0b0', 'p1b0']),
      <TtsUnvoicedCause>[
        const TtsUnvoicedCause(voice: null, code: 'internal', lines: 1),
        const TtsUnvoicedCause(voice: 'b', code: 'tts_serverError', lines: 1),
      ],
    );
  });

  test('任务清单记下没配上的来由（往返）；旧清单没有这一项', () {
    final TtsRenderJob job = TtsRenderJob(
      id: 'j',
      bookKey: 'k',
      title: 't',
      presetId: 'p',
      sections: const <int>[],
      verify: false,
      createdAt: 1,
      updatedAt: 1,
      unvoicedCauses: const <TtsUnvoicedCause>[
        TtsUnvoicedCause(voice: 'dead', code: 'tts_serverError', lines: 12),
        TtsUnvoicedCause(voice: null, code: 'clip_source_missing', lines: 1),
      ],
    )..unvoiced = 13;
    final TtsRenderJob back = TtsRenderJob.fromJson(job.toJson());
    expect(back.unvoiced, 13);
    expect(back.unvoicedCauses, job.unvoicedCauses);
    final Map<String, Object?> legacy = job.toJson()..remove('unvoicedBy');
    expect(TtsRenderJob.fromJson(legacy).unvoicedCauses, isEmpty);
  });
}
