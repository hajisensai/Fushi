import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/ai_failure_text.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/providers/custom_http_tts_provider.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/openai_compatible_tts_provider.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

TtsRenderJob _job({
  String presetId = 'p',
  TtsRenderJobStatus status = TtsRenderJobStatus.running,
  TtsRenderJobPhase? phase,
  int done = 0,
  int total = 0,
  String? error,
  String? errorDetail,
}) => TtsRenderJob(
  id: 'j',
  bookKey: 'b',
  title: 'T',
  presetId: presetId,
  sections: const <int>[],
  verify: false,
  createdAt: 0,
  updatedAt: 0,
  status: status,
  phase: phase,
  done: done,
  total: total,
  error: error,
  errorDetail: errorDetail,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('在线声音与「改用本机声音」的候选互补；选了在线模板的自定义 HTTP 算在线', () {
    const TtsVoicePreset manual = TtsVoicePreset(
      id: 'manual',
      providerId: CustomHttpTtsDescriptor.providerId,
      name: 'manual',
    );
    final List<TtsVoicePreset> presets = <TtsVoicePreset>[
      const TtsVoicePreset(
        id: 'edge',
        providerId: EdgeTtsDescriptor.providerId,
        name: 'edge',
      ),
      const TtsVoicePreset(
        id: 'template',
        providerId: CustomHttpTtsDescriptor.providerId,
        name: 'template',
        params: <String, String>{
          CustomHttpTtsDescriptor.templateKey: 'xiaomi_mimo',
        },
      ),
      manual,
    ];
    TtsVoiceCheck check(TtsVoicePreset p) {
      final TtsProviderDescriptor descriptor =
          p.providerId == EdgeTtsDescriptor.providerId
          ? const EdgeTtsDescriptor()
          : const CustomHttpTtsDescriptor();
      return TtsVoiceCheck(
        preset: p,
        descriptor: descriptor,
        problems: descriptor.validate(p),
      );
    }

    List<String> ids(List<TtsVoicePreset> voices) => <String>[
      for (final TtsVoicePreset p in voices) p.id,
    ];
    expect(
      ids(
        ttsStudioOnlineVoices(
          ids: const <String>{'edge', 'template', 'manual'},
          presets: presets,
          check: check,
        ),
      ),
      <String>['edge', 'template'],
    );
    expect(ids(ttsStudioLocalVoices(presets: presets, check: check)), <String>[
      'manual',
    ]);
  });

  group('TtsStudioVoiceSelection', () {
    TtsVoicePreset voice(String id) =>
        TtsVoicePreset(id: id, providerId: 'edge', name: id);
    List<TtsVoicePreset> voices(String ids) => <TtsVoicePreset>[
      for (final String id in ids.split('')) voice(id),
    ];
    TtsStudioVoiceSelection selected(String id) => TtsStudioVoiceSelection(
      presets: voices('abc'),
      preferredPresetId: id,
      activePresetId: 'c',
    );

    test('deleting the voice falls back, undoing brings it back', () {
      final TtsStudioVoiceSelection s = selected('a');
      expect(s.resolve(presets: voices('bc'), activePresetId: 'c'), isTrue);
      expect(s.id, 'c');
      expect(s.resolve(presets: voices('bc'), activePresetId: 'b'), isFalse);
      expect(s.resolve(presets: voices('abc'), activePresetId: 'c'), isTrue);
      expect(s.id, 'a');
    });

    test('a voice picked in between wins over the restored one', () {
      final TtsStudioVoiceSelection s = selected('a')
        ..resolve(presets: voices('bc'), activePresetId: 'c')
        ..pick('b');
      expect(s.resolve(presets: voices('abc'), activePresetId: 'c'), isFalse);
      expect(s.id, 'b');
    });

    test('deleting the only voice and undoing', () {
      final TtsStudioVoiceSelection s = TtsStudioVoiceSelection(
        presets: voices('a'),
        preferredPresetId: 'gone',
        activePresetId: null,
      );
      expect(s.id, 'a');
      s.resolve(presets: const <TtsVoicePreset>[], activePresetId: null);
      expect(s.id, isNull);
      s.resolve(presets: voices('ba'), activePresetId: null);
      expect(s.id, 'a');
    });
  });

  group('ttsRenderFailureText', () {
    test('maps studio failure codes', () {
      expect(
        ttsRenderFailureText('voice_missing'),
        t.audiobook_studio_failure_voice_missing,
      );
      expect(
        ttsRenderFailureText('voice_unavailable'),
        t.audiobook_studio_failure_voice_unavailable,
      );
      expect(
        ttsRenderFailureText('book_missing'),
        t.audiobook_studio_failure_book_missing,
      );
      expect(
        ttsRenderFailureText('encode_failed'),
        t.audiobook_studio_failure_encode_failed,
      );
      expect(
        ttsRenderFailureText('internal'),
        t.audiobook_studio_failure_internal,
      );
      expect(
        ttsRenderFailureText('voice_incomplete'),
        t.audiobook_tts_voice_incomplete,
      );
      expect(ttsRenderFailureText('empty_book'), t.audiobook_tts_empty_book);
    });

    test('maps tts_<code> to the TTS failure text', () {
      expect(
        ttsRenderFailureText('tts_network'),
        ttsFailureText(const TtsFailure(TtsFailureCode.network)),
      );
      expect(
        ttsRenderFailureText('tts_rateLimited'),
        ttsFailureText(const TtsFailure(TtsFailureCode.rateLimited)),
      );
    });

    test('unknown codes fall back to internal', () {
      expect(
        ttsRenderFailureText('tts_nope'),
        t.audiobook_studio_failure_internal,
      );
      expect(ttsRenderFailureText('???'), t.audiobook_studio_failure_internal);
      expect(ttsRenderFailureText(null), t.audiobook_studio_failure_internal);
    });
  });

  group('ttsRenderJobStatusText', () {
    test('running phases carry progress', () {
      expect(
        ttsRenderJobStatusText(_job(phase: TtsRenderJobPhase.planning)),
        t.audiobook_studio_phase_planning,
      );
      expect(
        ttsRenderJobStatusText(
          _job(phase: TtsRenderJobPhase.synthesizing, done: 3, total: 10),
        ),
        t.audiobook_studio_phase_synthesizing(done: 3, total: 10),
      );
      expect(
        ttsRenderJobStatusText(
          _job(phase: TtsRenderJobPhase.encoding, done: 1, total: 4),
        ),
        t.audiobook_studio_phase_encoding(done: 1, total: 4),
      );
      expect(
        ttsRenderJobStatusText(
          _job(phase: TtsRenderJobPhase.verifying, done: 2, total: 4),
        ),
        t.audiobook_studio_phase_verifying(done: 2, total: 4),
      );
      expect(
        ttsRenderJobStatusText(_job(phase: TtsRenderJobPhase.importing)),
        t.audiobook_studio_phase_importing,
      );
    });

    test('terminal and queued states', () {
      expect(
        ttsRenderJobStatusText(_job(status: TtsRenderJobStatus.queued)),
        t.audiobook_studio_status_queued,
      );
      expect(
        ttsRenderJobStatusText(_job(status: TtsRenderJobStatus.done)),
        t.audiobook_studio_status_done,
      );
      expect(
        ttsRenderJobStatusText(_job(status: TtsRenderJobStatus.cancelled)),
        t.audiobook_studio_status_cancelled,
      );
      expect(
        ttsRenderJobStatusText(
          _job(status: TtsRenderJobStatus.failed, error: 'encode_failed'),
        ),
        t.audiobook_studio_status_failed(
          reason: t.audiobook_studio_failure_encode_failed,
        ),
      );
    });
  });

  test('ttsRenderJobProgress', () {
    expect(ttsRenderJobProgress(_job()), isNull);
    expect(
      ttsRenderJobProgress(
        _job(phase: TtsRenderJobPhase.synthesizing, done: 5, total: 20),
      ),
      0.25,
    );
    expect(ttsRenderJobProgress(_job(status: TtsRenderJobStatus.done)), 1);
    expect(
      ttsRenderJobProgress(_job(status: TtsRenderJobStatus.queued)),
      isNull,
    );
  });

  group('cast helpers', () {
    test('ttsCastAnnotateFailureText', () {
      expect(
        ttsCastAnnotateFailureText(const TtsCastAnnotateFailure('cancelled')),
        isNull,
      );
      expect(
        ttsCastAnnotateFailureText(
          const TtsCastAnnotateFailure('no_ai_provider'),
        ),
        t.audiobook_studio_cast_no_ai,
      );
      expect(
        ttsCastAnnotateFailureText(
          const TtsCastAnnotateFailure(
            'bad_output',
            'roster, section 6: no usable entries',
            '[{"op":"update"',
          ),
        ),
        t.audiobook_studio_cast_failure_bad_output_reason(
          reason: 'roster, section 6: no usable entries',
        ),
      );
      expect(
        ttsCastAnnotateFailureText(
          const TtsCastAnnotateFailure('ai_failed', 'rate_limited'),
        ),
        t.audiobook_studio_cast_failed(reason: aiFailureText('rate_limited')),
      );
      // BUG-5469：拆到最小仍被截断 → 提示调低推理强度，不是「模型没有返回内容」。
      expect(
        ttsCastAnnotateFailureText(
          const TtsCastAnnotateFailure(
            kTtsCastFailureOutputLimit,
            'lines, section 3: 7 sentences',
          ),
        ),
        t.audiobook_studio_cast_failure_output_limit,
      );
      expect(
        ttsCastAnnotateFailureText(
          const TtsCastAnnotateFailure('ai_failed', 'output_limit'),
        ),
        t.audiobook_studio_cast_failed(reason: t.ai_error_output_limit),
      );
      expect(
        ttsCastAnnotateFailureText(const TtsCastAnnotateFailure('ai_failed')),
        t.audiobook_studio_cast_failed(
          reason: t.audiobook_studio_failure_internal,
        ),
      );
    });

    test('ttsCastAnnotatedCount counts only the given chapters', () {
      final TtsCast cast = TtsCast(annotatedSections: <int>{1, 3, 9});
      expect(ttsCastAnnotatedCount(cast, <int>[1, 2, 3]), 2);
      expect(ttsCastAnnotatedCount(cast, <int>[]), 0);
    });

    test('ttsCastIsReviewLine: quoted or already cast', () {
      TtsPlanSentence s(String text, int matchStart) => TtsPlanSentence(
        section: 2,
        href: 'c.xhtml',
        text: text,
        spokenText: text,
        matchStart: matchStart,
        matchEnd: matchStart + text.length,
        studyStart: 0,
        studyEnd: 0,
      );
      final TtsCast cast = TtsCast()..setUserSpeaker(2, 40, 'A');
      expect(ttsCastIsReviewLine(cast, s('「おはよう」', 0)), isTrue);
      expect(ttsCastIsReviewLine(cast, s('地の文。', 10)), isFalse);
      expect(ttsCastIsReviewLine(cast, s('地の文。', 40)), isTrue);
    });
  });

  group('cast roster / review helpers', () {
    test('ttsCastAnnotateProgressText distinguishes phases', () {
      expect(
        ttsCastAnnotateProgressText(kTtsCastPhaseRoster, 1, 4),
        t.audiobook_studio_cast_phase_roster(done: 1, total: 4),
      );
      expect(
        ttsCastAnnotateProgressText(kTtsCastPhaseLines, 2, 4),
        t.audiobook_studio_cast_progress(done: 2, total: 4),
      );
      expect(
        ttsCastAnnotateProgressText(null, 0, 0),
        t.audiobook_studio_cast_progress(done: 0, total: 0),
      );
    });

    test('unknown count and character rows include roster-only names', () {
      final TtsCast cast =
          TtsCast(
              roster: <String, TtsCastCharacter>{
                'A': const TtsCastCharacter(name: 'A'),
                'C': const TtsCastCharacter(name: 'C'),
              },
            )
            ..setUserSpeaker(0, 0, 'A')
            ..setUserSpeaker(0, 5, 'A')
            ..setUserSpeaker(0, 9, 'B')
            ..setUserSpeaker(0, 12, kTtsUnknown);
      final List<({String speaker, int count})> speakers = cast.speakers();
      expect(ttsCastUnknownCount(speakers), 1);
      expect(
        ttsCastCharacterRows(cast, speakers),
        <({String speaker, int count})>[
          (speaker: 'A', count: 2),
          (speaker: 'B', count: 1),
          (speaker: 'C', count: 0),
        ],
      );
    });

    test('ttsCastCharacterTraits', () {
      expect(ttsCastCharacterTraits(null), isNull);
      expect(ttsCastCharacterTraits(const TtsCastCharacter(name: 'X')), isNull);
      expect(
        ttsCastCharacterTraits(
          const TtsCastCharacter(
            name: 'X',
            gender: 'female',
            age: 'teen',
            aliases: <String>['x1', 'x2'],
            description: ' cheerful ',
          ),
        ),
        <String>[
          t.audiobook_studio_cast_gender_female,
          t.audiobook_studio_cast_age_teen,
          t.audiobook_studio_cast_aliases(names: 'x1、x2'),
          'cheerful',
        ].join(' · '),
      );
    });

    test('ttsCastLineSubtitle shows confidence and evidence for llm lines', () {
      expect(ttsCastLineSubtitle(null), t.audiobook_studio_cast_narrator);
      expect(
        ttsCastLineSubtitle(
          const TtsCastLine(
            speaker: kTtsUnknown,
            source: TtsCastSource.llm,
            confidence: 0.42,
            evidence: TtsCastEvidence.implicit,
          ),
        ),
        <String>[
          t.audiobook_studio_cast_unknown,
          t.audiobook_studio_cast_confidence(pct: 42),
          t.audiobook_studio_cast_evidence_implicit,
        ].join(' · '),
      );
      expect(
        ttsCastLineSubtitle(
          const TtsCastLine(
            speaker: 'A',
            source: TtsCastSource.user,
            confidence: 0.1,
          ),
        ),
        'A',
      );
    });

    test('review-only filter keeps only lines needing review', () {
      TtsPlanSentence s(int matchStart) => TtsPlanSentence(
        section: 1,
        href: 'c.xhtml',
        text: '「x」',
        spokenText: '「x」',
        matchStart: matchStart,
        matchEnd: matchStart + 1,
        studyStart: 0,
        studyEnd: 0,
      );
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          ttsLineKey(1, 0): const TtsCastLine(
            speaker: 'A',
            source: TtsCastSource.llm,
            confidence: 0.3,
          ),
          ttsLineKey(1, 10): const TtsCastLine(
            speaker: 'A',
            source: TtsCastSource.llm,
            confidence: 0.95,
            evidence: TtsCastEvidence.explicit,
          ),
        },
      );
      expect(ttsCastIsReviewLine(cast, s(0), reviewOnly: true), isTrue);
      expect(ttsCastIsReviewLine(cast, s(10), reviewOnly: true), isFalse);
      expect(ttsCastIsReviewLine(cast, s(20), reviewOnly: true), isFalse);
      expect(ttsCastIsReviewLine(cast, s(20)), isTrue);
    });
  });

  group('render options / export helpers', () {
    test('pause preset labels', () {
      expect(
        ttsPausePresetLabel(TtsPausePreset.none),
        t.audiobook_studio_pause_none,
      );
      expect(
        ttsPausePresetLabel(TtsPausePreset.literary),
        t.audiobook_studio_pause_literary,
      );
    });

    test('export failure text and file name', () {
      expect(
        ttsAudiobookExportFailureText('export_unsupported'),
        t.audiobook_studio_export_unsupported,
      );
      expect(
        ttsAudiobookExportFailureText('export_unsupported', ' muxer ipod '),
        '${t.audiobook_studio_export_unsupported}\nmuxer ipod',
      );
      expect(
        ttsAudiobookExportFailureText('export_failed', 'ffmpeg exit 1'),
        t.audiobook_studio_export_failed(reason: 'ffmpeg exit 1'),
      );
      expect(
        ttsAudiobookExportFailureText('export_failed'),
        t.audiobook_studio_export_failed(
          reason: t.audiobook_studio_failure_internal,
        ),
      );
      expect(ttsAudiobookExportFileName('a/b: c?'), 'a_b_ c_.m4b');
      expect(ttsAudiobookExportFileName('  '), 'audiobook.m4b');
    });
  });

  group('unsupportedParameter & delivery instructions helpers', () {
    test('ttsRenderFailureText and job status forward errorDetail safely', () {
      expect(
        ttsRenderFailureText('tts_unsupportedParameter'),
        t.audiobook_tts_failure_unsupported_parameter,
      );
      expect(
        ttsRenderFailureText('tts_unsupportedParameter', 'instructions'),
        t.audiobook_tts_failure_unsupported_parameter_named(
          param: 'instructions',
        ),
      );
      expect(
        ttsRenderJobStatusText(
          _job(
            status: TtsRenderJobStatus.failed,
            error: 'tts_unsupportedParameter',
            errorDetail: 'instructions',
          ),
        ),
        t.audiobook_studio_status_failed(
          reason: t.audiobook_tts_failure_unsupported_parameter_named(
            param: 'instructions',
          ),
        ),
      );
    });

    test('ttsChoiceLabel formats OpenAI delivery_instructions choices', () {
      expect(
        ttsChoiceLabel(
          OpenAiCompatibleTtsDescriptor.providerId,
          OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey,
          OpenAiCompatibleTtsDescriptor.deliveryAuto,
        ),
        t.audiobook_tts_param_delivery_instructions_auto,
      );
      expect(
        ttsChoiceLabel(
          OpenAiCompatibleTtsDescriptor.providerId,
          OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey,
          OpenAiCompatibleTtsDescriptor.deliveryOn,
        ),
        t.audiobook_tts_param_delivery_instructions_on,
      );
      expect(
        ttsChoiceLabel(
          OpenAiCompatibleTtsDescriptor.providerId,
          OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey,
          OpenAiCompatibleTtsDescriptor.deliveryOff,
        ),
        t.audiobook_tts_param_delivery_instructions_off,
      );
    });

    test(
      'ttsPresetsNeedingDeliveryOff collects referenced and sibling OpenAI presets',
      () {
        TtsVoicePreset openAi(
          String id, {
          String endpoint = 'http://127.0.0.1:8000/v1',
          String delivery = OpenAiCompatibleTtsDescriptor.deliveryAuto,
        }) => TtsVoicePreset(
          id: id,
          providerId: OpenAiCompatibleTtsDescriptor.providerId,
          name: id,
          params: <String, String>{
            OpenAiCompatibleTtsDescriptor.endpointKey: endpoint,
            OpenAiCompatibleTtsDescriptor.voiceKey: id,
            OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey: delivery,
          },
        );

        final List<TtsVoicePreset> allPresets = <TtsVoicePreset>[
          openAi('main'),
          openAi(
            'sibling_same_host',
            endpoint: 'http://127.0.0.1:8000',
            delivery: OpenAiCompatibleTtsDescriptor.deliveryOn,
          ),
          openAi(
            'already_off',
            endpoint: 'http://127.0.0.1:8000',
            delivery: OpenAiCompatibleTtsDescriptor.deliveryOff,
          ),
          openAi('other_host', endpoint: 'http://127.0.0.1:9000/v1'),
          openAi('cast_other_host', endpoint: 'http://127.0.0.1:9001/v1'),
          const TtsVoicePreset(
            id: 'edge',
            providerId: 'edge_tts',
            name: 'edge',
          ),
        ];
        final TtsCast cast = TtsCast(
          voices: <String, String>{'Hero': 'cast_other_host'},
        );
        final SeriesCastProfile series = SeriesCastProfile(
          seriesKey: 's1',
          voices: CastVoiceAssignment(),
        );

        final List<TtsVoicePreset> targets = ttsPresetsNeedingDeliveryOff(
          job: _job(
            presetId: 'main',
            status: TtsRenderJobStatus.failed,
            error: 'tts_unsupportedParameter',
            errorDetail: 'instructions',
          ),
          allPresets: allPresets,
          cast: cast,
          series: series,
        );
        expect(targets.map((TtsVoicePreset p) => p.id), <String>[
          'main',
          'sibling_same_host',
          'cast_other_host',
        ]);

        // 非 instructions 参数报错或非 failed 状态，不显示关闭按钮。
        expect(
          ttsPresetsNeedingDeliveryOff(
            job: _job(
              presetId: 'main',
              status: TtsRenderJobStatus.failed,
              error: 'tts_unsupportedParameter',
              errorDetail: 'voice',
            ),
            allPresets: allPresets,
            cast: cast,
            series: series,
          ),
          isEmpty,
        );
        expect(
          ttsPresetsNeedingDeliveryOff(
            job: _job(presetId: 'main', status: TtsRenderJobStatus.done),
            allPresets: allPresets,
            cast: cast,
            series: series,
          ),
          isEmpty,
        );
      },
    );
  });
}
