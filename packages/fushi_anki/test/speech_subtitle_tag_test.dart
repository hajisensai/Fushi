import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 只为调到 `@protected` 的 [BaseAnkiRepository.newNoteTags]。
class _TagRepository extends BaseAnkiRepository {
  Future<List<String>> newTags(
    AnkiSettings settings,
    AnkiMiningContext context,
  ) => newNoteTags(settings, context);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const AnkiMiningContext speech = AnkiMiningContext(
    sentence: 's',
    speechSubtitle: true,
  );
  const AnkiSettings base = AnkiSettings(
    tags: 'mine',
    tagIncludeHibiki: false,
    tagIncludeCategory: false,
  );

  test('开着且来自识别字幕才打；默认关', () async {
    final _TagRepository repo = _TagRepository();
    final AnkiSettings on = base.copyWith(tagSpeechSubtitle: true);
    expect(await repo.newTags(base, speech), <String>['mine']);
    expect(await repo.newTags(on, speech), <String>[
      'mine',
      kDefaultSpeechSubtitleTag,
    ]);
    expect(
      await repo.newTags(on, const AnkiMiningContext(sentence: 's')),
      <String>['mine'],
    );
  });

  test('标签名可改；空白回到默认；中间的空格不会拆成两个标签', () async {
    final _TagRepository repo = _TagRepository();
    AnkiSettings named(String name) =>
        base.copyWith(tagSpeechSubtitle: true, speechSubtitleTag: name);
    expect(await repo.newTags(named('听写'), speech), <String>['mine', '听写']);
    expect(await repo.newTags(named('  '), speech), <String>[
      'mine',
      kDefaultSpeechSubtitleTag,
    ]);
    expect((await repo.newTags(named('auto subs'), speech)).length, 2);
  });

  test('来源跟着 context 的两种复制走', () {
    expect(speech.withSourceLink(null).speechSubtitle, isTrue);
    expect(
      speech
          .withMediaRefs(coverRef: null, sentenceAudioRef: null)
          .speechSubtitle,
      isTrue,
    );
  });

  test('设置 JSON 往返；旧数据缺键时关、用默认名', () {
    final AnkiSettings back = AnkiSettings.fromJson(
      const AnkiSettings(
        tagSpeechSubtitle: true,
        speechSubtitleTag: 'x',
      ).toJson(),
    );
    expect((back.tagSpeechSubtitle, back.speechSubtitleTag), (true, 'x'));
    final AnkiSettings old = AnkiSettings.fromJson(<String, dynamic>{});
    expect(
      (old.tagSpeechSubtitle, old.speechSubtitleTag),
      (false, kDefaultSpeechSubtitleTag),
    );
  });
}
