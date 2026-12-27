import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 走真实落卡渲染路径（`renderMediaPayload` → `withMediaRefs` → 渲染器）的最小 repo，
/// 与 `handlebar_clip_timestamp_test.dart` 同一 harness：只测渲染器照不到「落卡时重建
/// context 漏抄新字段」这一类回归。
class _RenderPathRepo extends BaseAnkiRepository {
  @override
  Future<AnkiFetchResult> fetchConfiguration() => throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => throw UnimplementedError();

  @override
  Future<bool> isDuplicate(String expression, String reading) =>
      throw UnimplementedError();

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) =>
      throw UnimplementedError();

  @override
  Future<bool> createDeck(String name) => throw UnimplementedError();

  RenderedMinedFields renderFor({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
  }) => renderMediaPayload(
    settings: settings,
    payload: payload,
    context: context,
    coverRef: null,
    sentenceAudioRef: null,
    processedAudio: '',
    dictionaryMediaTags: const <String, String>{},
  );
}

/// 反馈 di6Ket2Np7：主字幕、副字幕分别映射到 Anki 字段（`{primary-subtitle}` /
/// `{secondary-subtitle}`）。
void main() {
  const AnkiMiningPayload payload = AnkiMiningPayload(
    expression: '言葉',
    matched: '言葉',
  );
  const SubtitleTrackTexts tracks = SubtitleTrackTexts(
    primary: 'これは言葉です。',
    secondary: '这是词语。',
  );

  String render(String template, AnkiMiningContext context) =>
      AnkiHandlebarRenderer.render(template, payload, context);

  group('渲染', () {
    test('主 / 副字幕原文各自渲染，查的词在原文里加粗', () {
      const AnkiMiningContext context = AnkiMiningContext(
        sentence: 'これは言葉です。',
        subtitleTracks: tracks,
      );
      expect(render('{primary-subtitle}', context), 'これは<b>言葉</b>です。');
      expect(render('{secondary-subtitle}', context), '这是词语。');
    });

    test('主副交换（在副字幕上查词）时加粗落在副字幕原文上', () {
      const AnkiMiningContext context = AnkiMiningContext(
        sentence: 'これは言葉です。',
        subtitleTracks: SubtitleTrackTexts(
          primary: '这是词语。',
          secondary: 'これは言葉です。',
        ),
      );
      expect(render('{primary-subtitle}', context), '这是词语。');
      expect(render('{secondary-subtitle}', context), 'これは<b>言葉</b>です。');
    });

    test('没有字幕流的来源（书 / 漫画）→ 空串，不回落到例句', () {
      const AnkiMiningContext context = AnkiMiningContext(sentence: '本の文。');
      expect(render('{primary-subtitle}', context), '');
      expect(render('{secondary-subtitle}', context), '');
    });

    test('只开了一条流时另一条为空串', () {
      const AnkiMiningContext context = AnkiMiningContext(
        sentence: 's',
        subtitleTracks: SubtitleTrackTexts(secondary: '只有副字幕'),
      );
      expect(render('{primary-subtitle}', context), '');
      expect(render('{secondary-subtitle}', context), '只有副字幕');
    });
  });

  group('落卡路径', () {
    test('renderMediaPayload 重建 context 后两个字段照样有值', () {
      final RenderedMinedFields out = _RenderPathRepo().renderFor(
        settings: AnkiSettings(
          fieldMappings: <String, String>{
            'Expression': '{expression}',
            'Sentence': '{secondary-subtitle}',
            'Translation': '{primary-subtitle}',
          },
        ),
        payload: payload,
        context: const AnkiMiningContext(
          sentence: 'これは言葉です。',
          subtitleTracks: tracks,
        ),
      );
      expect(out.fields['Translation'], 'これは<b>言葉</b>です。');
      expect(out.fields['Sentence'], '这是词语。');
    });

    test('withSourceLink / withMediaRefs 都带上字幕原文', () {
      const AnkiMiningContext context = AnkiMiningContext(
        sentence: 's',
        subtitleTracks: tracks,
      );
      expect(context.withSourceLink(null).subtitleTracks, tracks);
      expect(
        context
            .withMediaRefs(coverRef: null, sentenceAudioRef: null)
            .subtitleTracks,
        tracks,
      );
    });
  });

  group('SubtitleTrackTexts wire', () {
    test('round-trip；空的一侧省略', () {
      expect(SubtitleTrackTexts.fromJson(tracks.toJson()), tracks);
      expect(
        const SubtitleTrackTexts(secondary: 'x').toJson(),
        <String, String>{'secondary': 'x'},
      );
    });

    test('老 payload 没有这个键 / 坏值 / 两侧皆空 → null', () {
      expect(SubtitleTrackTexts.fromJson(null), isNull);
      expect(SubtitleTrackTexts.fromJson('bad'), isNull);
      expect(SubtitleTrackTexts.fromJson(<String, Object?>{}), isNull);
      expect(
        SubtitleTrackTexts.fromJson(<String, Object?>{
          'primary': '',
          'secondary': 3,
        }),
        isNull,
      );
    });
  });

  group('{subtitle-timings}', () {
    const List<SubtitleCueTiming> cues = <SubtitleCueTiming>[
      SubtitleCueTiming(text: '前の文', startMs: 8000, endMs: 9500),
      SubtitleCueTiming(text: '一行目', startMs: 9800, endMs: 11000),
      SubtitleCueTiming(text: 'A & <b>\n"二"', startMs: 11250, endMs: 12600),
      SubtitleCueTiming(text: '次の文', startMs: 13000, endMs: 14000),
    ];

    test('相对片段开头的秒数，裁到片段内，片段外的句子不写', () {
      final String json = AnkiHandlebarRenderer.encodeSubtitleTimings(
        cues,
        clipStartMs: 10000,
        clipEndMs: 12500,
      );
      expect(jsonDecode(json), <Object>[
        <String, Object>{'text': '一行目', 'start': 0, 'end': 1},
        <String, Object>{'text': 'A & <b>\n"二"', 'start': 1.25, 'end': 2.5},
      ]);
      // 字段值是 HTML：文本里的标签字符不能裸露。
      expect(json, isNot(matches(RegExp('[<>&]'))));
    });

    test('没有片段 / 没有字幕 → 空串', () {
      expect(
        AnkiHandlebarRenderer.encodeSubtitleTimings(
          cues,
          clipStartMs: 0,
          clipEndMs: 0,
        ),
        '',
      );
      expect(
        AnkiHandlebarRenderer.encodeSubtitleTimings(
          const <SubtitleCueTiming>[],
          clipStartMs: 0,
          clipEndMs: 9000,
        ),
        '',
      );
    });

    test('落卡路径（重建 context 后）原样写进字段；是落卡时才有值的占位符', () {
      const String json = '[{"text":"一行目","start":0.0,"end":1.0}]';
      const AnkiMiningContext context = AnkiMiningContext(
        sentence: '一行目',
        subtitleTimings: json,
      );
      final RenderedMinedFields out = _RenderPathRepo().renderFor(
        settings: AnkiSettings(
          fieldMappings: <String, String>{'Timings': '{subtitle-timings}'},
        ),
        payload: payload,
        context: context,
      );
      expect(out.fields['Timings'], json);
      expect(context.withSourceLink(null).subtitleTimings, json);
      expect(
        AnkiNoteComposer.isLateBoundTemplate('{subtitle-timings}'),
        isTrue,
      );
    });

    test('wire：逐句时间往返；坏条目跳过；withoutCues 只留原文', () {
      const SubtitleTrackTexts t = SubtitleTrackTexts(primary: 'p', cues: cues);
      expect(
        SubtitleTrackTexts.fromJson(jsonDecode(jsonEncode(t.toJson()))),
        t,
      );
      expect(t.withoutCues, const SubtitleTrackTexts(primary: 'p'));
      expect(const SubtitleTrackTexts(cues: cues).withoutCues, isNull);
      expect(
        SubtitleCueTiming.listFromJson(<Object?>[
          <String, Object?>{'text': 'a', 'startMs': 1, 'endMs': 2.4},
          <String, Object?>{'text': 'a', 'startMs': 2, 'endMs': 2},
          <String, Object?>{'text': 3, 'startMs': 1, 'endMs': 2},
          'x',
        ]),
        const <SubtitleCueTiming>[
          SubtitleCueTiming(text: 'a', startMs: 1, endMs: 2),
        ],
      );
    });
  });

  test('占位符在字段映射候选里、不是弃用别名', () {
    for (final String wire in <String>[
      '{primary-subtitle}',
      '{secondary-subtitle}',
      '{subtitle-timings}',
    ]) {
      expect(AnkiHandlebarOptions.coreOptions, contains(wire));
      expect(AnkiHandlebarOptions.deprecatedAliases, isNot(contains(wire)));
    }
  });
}
