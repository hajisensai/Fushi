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

  test('两个占位符在字段映射候选里、不是弃用别名', () {
    for (final String wire in <String>[
      '{primary-subtitle}',
      '{secondary-subtitle}',
    ]) {
      expect(AnkiHandlebarOptions.coreOptions, contains(wire));
      expect(AnkiHandlebarOptions.deprecatedAliases, isNot(contains(wire)));
    }
  });
}
