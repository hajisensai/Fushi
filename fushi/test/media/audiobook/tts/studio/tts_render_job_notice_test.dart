import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

TtsRenderJob _job(
  TtsRenderJobStatus status, {
  int unvoiced = 0,
  String? error,
  String? errorDetail,
  List<TtsUnvoicedCause> causes = const <TtsUnvoicedCause>[],
}) => TtsRenderJob(
  id: 'j',
  bookKey: 'k',
  title: 'サンプル漫画 1',
  presetId: 'v',
  sections: const <int>[],
  verify: false,
  createdAt: 1,
  updatedAt: 1,
  kind: TtsRenderJobKind.manga,
  status: status,
  error: error,
  errorDetail: errorDetail,
  unvoicedCauses: causes,
)..unvoiced = unvoiced;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  final String Function(String?) label = ttsVoiceLabeler(const <TtsVoicePreset>[
    TtsVoicePreset(id: 'irodori', providerId: 'irodori', name: '本机 Irodori'),
    TtsVoicePreset(id: 'blank', providerId: 'edge', name: ' '),
  ]);

  test('声音 id → 显示名：没名字 / 找不到时显示 id，非合成句显示 —', () {
    expect(label('irodori'), '本机 Irodori');
    expect(label('blank'), 'blank');
    expect(label('gone'), 'gone');
    expect(label(null), '—');
  });

  test('完成但有静音占位：状态与提示都说出来，带最主要的来由', () {
    final TtsRenderJob job = _job(
      TtsRenderJobStatus.done,
      unvoiced: 730,
      causes: const <TtsUnvoicedCause>[
        TtsUnvoicedCause(voice: 'irodori', code: 'tts_serverError', lines: 700),
        TtsUnvoicedCause(voice: null, code: 'clip_source_missing', lines: 30),
      ],
    );
    expect(ttsRenderJobStatusText(job), '已完成，但有 730 句是静音占位');
    final ({String message, bool error})? notice = ttsRenderJobOutcomeNotice(
      job,
      label,
    );
    expect(notice, isNotNull);
    expect(notice!.error, isFalse);
    expect(
      notice.message,
      startsWith('サンプル漫画 1：已完成，但有 730 句是静音占位 · 本机 Irodori：700 句 · '),
    );
  });

  test('因某个声音一直失败而停下：失败提示，说明旧音频保留', () {
    final ({String message, bool error})? notice = ttsRenderJobOutcomeNotice(
      _job(
        TtsRenderJobStatus.failed,
        error: 'voice_failing',
        errorDetail: 'irodori',
        causes: const <TtsUnvoicedCause>[
          TtsUnvoicedCause(voice: 'irodori', code: 'tts_network', lines: 12),
        ],
      ),
      label,
    );
    expect(notice!.error, isTrue);
    expect(notice.message, contains('原有音频保留'));
    expect(notice.message, contains('本机 Irodori：12 句'));
  });

  test('干净完成、取消、还没结束都不提示', () {
    for (final TtsRenderJobStatus s in <TtsRenderJobStatus>[
      TtsRenderJobStatus.done,
      TtsRenderJobStatus.cancelled,
      TtsRenderJobStatus.running,
      TtsRenderJobStatus.queued,
    ]) {
      expect(ttsRenderJobOutcomeNotice(_job(s), label), isNull, reason: '$s');
    }
  });
}
