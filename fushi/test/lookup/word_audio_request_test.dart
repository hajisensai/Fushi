import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show
        WordAudioChoiceRef,
        WordAudioRequest,
        dictionaryLanguagesByName,
        wordAudioTtsLanguageTagFor;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show Dictionary, DictionaryEntry;

/// BUG-5946：单词音频请求（[WordAudioRequest]）的唯一解析点，与 TTS 兜底按词条词典
/// 选系统语音语言（[wordAudioTtsLanguageTagFor]）。
void main() {
  group('WordAudioRequest.fromJson（桥 / HTTP / 副屏消息的唯一解析点）', () {
    test('popup.js wordAudioRequestOf 的完整形状', () {
      expect(
        WordAudioRequest.fromJson(<String, Object?>{
          'expression': '搶',
          'reading': 'qiǎng',
          'matched': '搶',
          'dictionary': '萌典',
        }),
        const WordAudioRequest(
          expression: '搶',
          reading: 'qiǎng',
          matched: '搶',
          dictionaryName: '萌典',
        ),
      );
    });

    test('旧客户端只带词头 / 读音：其余字段为空串', () {
      final WordAudioRequest request = WordAudioRequest.fromJson(
        <dynamic, dynamic>{'expression': '猫', 'reading': 'ねこ'},
      );
      expect(request.matched, '');
      expect(request.dictionaryName, '');
      expect(request.isEmpty, isFalse);
    });

    test('不是 Map / 空词头：空请求', () {
      expect(WordAudioRequest.fromJson(null).isEmpty, isTrue);
      expect(WordAudioRequest.fromJson('{"expression":"猫"}').isEmpty, isTrue);
      expect(
        WordAudioRequest.fromJson(<String, Object?>{
          'expression': '  ',
        }).isEmpty,
        isTrue,
      );
    });

    test('toJson 与 fromJson 往返不丢字段（HTTP / 副屏链路）', () {
      const WordAudioRequest request = WordAudioRequest(
        expression: 'quite a/the something',
        reading: '',
        matched: 'quite some',
        dictionaryName: 'Oxford',
      );
      expect(request.toJson(), isNot(contains(WordAudioRequest.choiceKey)));
      for (final WordAudioRequest r in <WordAudioRequest>[
        request,
        request.withChoice(
          const WordAudioChoiceRef(
            sourceIndex: 2,
            variant: 'bob',
            variantIndex: 1,
          ),
        ),
      ]) {
        expect(
          WordAudioRequest.fromJson(jsonDecode(jsonEncode(r.toJson()))),
          r,
        );
      }
    });

    test('选中的发音：下标缺失 / 为负不算身份', () {
      WordAudioChoiceRef? choice(Object? raw) => WordAudioRequest.fromJson(
        <String, Object?>{'expression': '猫', 'audioChoice': raw},
      ).choice;
      expect(choice(null), isNull);
      expect(choice(<String, String>{'variant': 'bob'}), isNull);
      expect(choice(<String, String>{'sourceIndex': '-1'}), isNull);
      expect(
        choice(<String, String>{'sourceIndex': '0'}),
        const WordAudioChoiceRef(sourceIndex: 0),
      );
    });
  });

  group('WordAudioRequest.fromEntry', () {
    test('词头 / 读音 / 词典 / extra 里的命中原文', () {
      final WordAudioRequest request = WordAudioRequest.fromEntry(
        DictionaryEntry(
          word: 'quite a/the something',
          reading: '',
          dictionaryName: 'Oxford',
          extra: jsonEncode(<String, Object?>{'matched': 'quite some'}),
        ),
      );
      expect(
        request,
        const WordAudioRequest(
          expression: 'quite a/the something',
          matched: 'quite some',
          dictionaryName: 'Oxford',
        ),
      );
    });
  });

  group('wordAudioTtsLanguageTagFor（系统语音念哪种语言）', () {
    Dictionary dict(String name, String sourceLanguage) => Dictionary(
      name: name,
      formatKey: 'yomichan',
      order: 0,
      metadata: <String, String>{'sourceLanguage': sourceLanguage},
    );
    final Map<String, String?> zhAndJa = dictionaryLanguagesByName(<Dictionary>[
      dict('萌典', 'zh'),
      dict('JMdict', 'ja'),
    ]);

    test('报告场景：中日词典都装着，查中文词典的「搶」→ 用词典声明的 zh 念', () {
      expect(
        wordAudioTtsLanguageTagFor(
          const WordAudioRequest(
            expression: '搶',
            reading: 'qiǎng',
            dictionaryName: '萌典',
          ),
          zhAndJa,
        ),
        'zh',
      );
    });

    test('不知道词条出处时（制卡器手填、复习补音频）退回文字与已装词典：分不出就不猜', () {
      expect(
        wordAudioTtsLanguageTagFor(
          const WordAudioRequest(expression: '搶', reading: 'qiǎng'),
          zhAndJa,
        ),
        isNull,
      );
      expect(
        wordAudioTtsLanguageTagFor(
          const WordAudioRequest(expression: '猫', reading: 'ねこ'),
          zhAndJa,
        ),
        'ja',
      );
    });

    test('词典名不在给定词典里（别的配置 / 已删）：同样退回下一级判据', () {
      expect(
        wordAudioTtsLanguageTagFor(
          const WordAudioRequest(
            expression: 'run',
            reading: '',
            dictionaryName: '已删的词典',
          ),
          dictionaryLanguagesByName(<Dictionary>[dict('Oxford', 'en')]),
        ),
        'en',
      );
    });

    test('用户手动指定的词典语言优先于 index.json 声明', () {
      final Dictionary overridden = dict('粤典', 'zh')..languageOverride = 'yue';
      expect(
        wordAudioTtsLanguageTagFor(
          const WordAudioRequest(
            expression: '食',
            reading: 'sik6',
            dictionaryName: '粤典',
          ),
          dictionaryLanguagesByName(<Dictionary>[
            overridden,
            dict('JMdict', 'ja'),
          ]),
        ),
        'yue',
      );
    });
  });
}
