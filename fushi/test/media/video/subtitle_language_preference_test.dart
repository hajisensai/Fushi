import 'package:test/test.dart';

import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';

class _Cand {
  const _Cand(this.name, this.language);
  final String name;
  final String? language;
}

void main() {
  group('normalizeSubtitleLanguageCode', () {
    test('BCP-47 取主标签', () {
      expect(normalizeSubtitleLanguageCode('ja-JP'), 'ja');
      expect(normalizeSubtitleLanguageCode('zh-Hans'), 'zh');
      expect(normalizeSubtitleLanguageCode('zh_CN'), 'zh');
      expect(normalizeSubtitleLanguageCode('pt-BR'), 'pt');
      expect(normalizeSubtitleLanguageCode('  KO  '), 'ko');
    });

    test('ISO 639-2 / 俗写映射到 639-1', () {
      expect(normalizeSubtitleLanguageCode('jpn'), 'ja');
      expect(normalizeSubtitleLanguageCode('jp'), 'ja');
      expect(normalizeSubtitleLanguageCode('kor'), 'ko');
      expect(normalizeSubtitleLanguageCode('chs'), 'zh');
      expect(normalizeSubtitleLanguageCode('cht'), 'zh');
      expect(normalizeSubtitleLanguageCode('yue'), 'zh');
      expect(normalizeSubtitleLanguageCode('eng'), 'en');
      expect(normalizeSubtitleLanguageCode('ger'), 'de');
      expect(normalizeSubtitleLanguageCode('swe'), 'sv');
      expect(normalizeSubtitleLanguageCode('hin'), 'hi');
      expect(normalizeSubtitleLanguageCode('hi-IN'), 'hi');
      expect(normalizeSubtitleLanguageCode('hi-Deva'), 'hi');
      expect(normalizeSubtitleLanguageCode('hi-Latn'), 'hi');
      expect(normalizeSubtitleLanguageCode('hi-FJ'), 'hi');
      expect(normalizeSubtitleLanguageCode('hi-Deva-IN'), 'hi');
    });

    test('hi-* 子标签只放行合法 BCP-47 script/region，拒绝听障与非语言组合', () {
      for (final String rejected in const <String>[
        'hi-sdh',
        'hi-cc',
        'hi-forced',
        'hi-en',
        'hi-eng',
        'hi-fi',
        'hi-def',
        'hi-res',
      ]) {
        expect(
          normalizeSubtitleLanguageCode(rejected),
          isNull,
          reason: rejected,
        );
      }
    });

    test('空/空白 → null；不在别名表里的三字母原样返回（比错映射安全）', () {
      expect(normalizeSubtitleLanguageCode(null), isNull);
      expect(normalizeSubtitleLanguageCode(''), isNull);
      expect(normalizeSubtitleLanguageCode('   '), isNull);
      expect(normalizeSubtitleLanguageCode('gsw'), 'gsw');
    });
  });

  group('resolveSubtitleDownloadLanguage（默认取视频语言）', () {
    test('用户显式选的字幕语言压过一切——他就这件事表过态', () {
      expect(
        resolveSubtitleDownloadLanguage(
          explicitSubtitlePreference: 'zh',
          videoContentLanguage: 'ja',
          contentMetadataLanguage: 'ja',
          globalDefaultContentLanguage: 'ja',
        ),
        'zh',
      );
    });

    test('没显式选 → 视频内容语言（用户对本视频手动指定的最优先）', () {
      expect(
        resolveSubtitleDownloadLanguage(
          videoContentLanguage: 'ko-KR',
          contentMetadataLanguage: 'ja',
          globalDefaultContentLanguage: 'en',
        ),
        'ko',
        reason: 'VideoBooks.language 是用户手动指定，压过刮削与音轨',
      );
    });

    test('没手动指定 → 内容元数据（刮削 originalLanguage / 音轨 tag）', () {
      expect(
        resolveSubtitleDownloadLanguage(
          contentMetadataLanguage: 'jpn',
          globalDefaultContentLanguage: 'en',
        ),
        'ja',
      );
    });

    test('都没有 → 全局默认内容语言', () {
      expect(
        resolveSubtitleDownloadLanguage(
          globalDefaultContentLanguage: 'zh-Hant',
        ),
        'zh',
      );
    });

    test('🔴 全空 → null，绝不猜、绝不硬编码日语（本 app 无全局学习语言）', () {
      expect(resolveSubtitleDownloadLanguage(), isNull);
      expect(
        resolveSubtitleDownloadLanguage(
          explicitSubtitlePreference: '',
          videoContentLanguage: '   ',
          contentMetadataLanguage: '',
          globalDefaultContentLanguage: '',
        ),
        isNull,
      );
    });
  });

  group('rankByPreferredLanguage（是排序，不是过滤）', () {
    final List<_Cand> candidates = <_Cand>[
      const _Cand('en1', 'en'),
      const _Cand('ja1', 'ja'),
      const _Cand('zh1', 'zh'),
      const _Cand('ja2', 'ja-JP'),
      const _Cand('unknown', null),
    ];

    List<String> namesOf(List<_Cand> list) =>
        list.map((_Cand c) => c.name).toList();

    test('首选语言排到前面，其余**一条不丢**', () {
      final List<_Cand> ranked = rankByPreferredLanguage(
        candidates,
        'ja',
        (_Cand c) => c.language,
      );
      expect(namesOf(ranked), <String>['ja1', 'ja2', 'en1', 'zh1', 'unknown']);
      expect(
        ranked.length,
        candidates.length,
        reason: '按语言硬过滤会把「只有英文字幕的日语番」从有字幕变成没字幕',
      );
    });

    test('归一后比较：`jpn` / `ja-JP` 都算 ja', () {
      final List<_Cand> ranked = rankByPreferredLanguage(
        <_Cand>[const _Cand('en', 'en'), const _Cand('x', 'jpn')],
        'ja-JP',
        (_Cand c) => c.language,
      );
      expect(namesOf(ranked), <String>['x', 'en']);
    });

    test('同语言内部保持原顺序（稳定）——否则重跑两次拿到不同字幕', () {
      final List<_Cand> ranked = rankByPreferredLanguage(
        candidates,
        'ja',
        (_Cand c) => c.language,
      );
      expect(namesOf(ranked).sublist(0, 2), <String>[
        'ja1',
        'ja2',
      ], reason: '候选进来时已按 provider 优先级+下载量排好，语言只是外层键');
    });

    test('首选为 null / 无人命中 → 原样返回（不做无谓重排）', () {
      expect(
        rankByPreferredLanguage(candidates, null, (_Cand c) => c.language),
        same(candidates),
      );
      expect(
        rankByPreferredLanguage(candidates, 'sv', (_Cand c) => c.language),
        same(candidates),
      );
    });
  });

  group('parseFfprobeFacts（时长 + 音轨语言一次拿到）', () {
    const String json = '''
{
  "streams": [
    {"index": 0, "codec_type": "video"},
    {"index": 1, "codec_type": "audio", "tags": {"language": "jpn"}},
    {"index": 2, "codec_type": "audio", "tags": {"language": "eng"}},
    {"index": 3, "codec_type": "subtitle", "tags": {"language": "chi"}}
  ],
  "format": {"duration": "1421.234000"}
}
''';

    test('时长与音轨语言都解析出来，按流顺序', () {
      final VideoProbeFacts facts = parseFfprobeFacts(json);
      expect(facts.durationMs, 1421234);
      expect(facts.audioLanguages, <String>['jpn', 'eng']);
      expect(facts.primaryAudioLanguage, 'jpn');
    });

    test('只取音轨——字幕轨的 language 不能冒充视频语言', () {
      expect(parseFfprobeFacts(json).audioLanguages, isNot(contains('chi')));
    });

    test('`und` 等同未标注，跳过它去看后面真有标注的音轨', () {
      const String withUnd = '''
{"streams":[
  {"index":0,"codec_type":"audio","tags":{"language":"und"}},
  {"index":1,"codec_type":"audio","tags":{"language":"kor"}}
]}
''';
      final VideoProbeFacts facts = parseFfprobeFacts(withUnd);
      expect(facts.audioLanguages, <String>['kor']);
      expect(facts.primaryAudioLanguage, 'kor');
    });

    test('一半缺失不让另一半作废', () {
      expect(
        parseFfprobeFacts('{"format":{"duration":"60"}}').durationMs,
        60000,
      );
      expect(
        parseFfprobeFacts('{"format":{"duration":"60"}}').audioLanguages,
        isEmpty,
      );
      final VideoProbeFacts noDuration = parseFfprobeFacts(
        '{"streams":[{"codec_type":"audio","tags":{"language":"ja"}}]}',
      );
      expect(noDuration.durationMs, isNull);
      expect(noDuration.primaryAudioLanguage, 'ja');
    });

    test('无 tags / 非 json / 空 → 空结果，不抛', () {
      expect(
        parseFfprobeFacts(
          '{"streams":[{"codec_type":"audio"}]}',
        ).audioLanguages,
        isEmpty,
      );
      expect(parseFfprobeFacts('not json').durationMs, isNull);
      expect(parseFfprobeFacts('').audioLanguages, isEmpty);
    });
  });

  group('subtitleLanguageNativeName', () {
    test('主码 / 三字母码 → 母语名', () {
      expect(subtitleLanguageNativeName('ja'), '日本語');
      expect(subtitleLanguageNativeName('jpn'), '日本語');
      expect(subtitleLanguageNativeName('hin'), 'हिन्दी');
      expect(subtitleLanguageNativeName('fr'), 'Français');
    });

    test('地区码保留后缀：简繁中文、巴葡欧葡分得开', () {
      expect(subtitleLanguageNativeName('zh-cn'), '中文 (CN)');
      expect(subtitleLanguageNativeName('zh-tw'), '中文 (TW)');
      expect(
        subtitleLanguageNativeName('zh-tw'),
        isNot(subtitleLanguageNativeName('zh-cn')),
      );
      expect(subtitleLanguageNativeName('pt_BR'), 'Português (BR)');
    });

    test('表外回退原码大写', () {
      expect(subtitleLanguageNativeName('gsw-ch'), 'GSW-CH');
      expect(subtitleLanguageNativeName('xx'), 'XX');
    });
  });

  // 反馈 Fz9HXThdSW：主 / 副字幕轨默认语言（PotPlayer 式偏好串）。
  group('字幕轨默认语言偏好', () {
    SubtitleSource emb(int i, String? lang, String codec, {String? title}) =>
        SubtitleSource.embedded(
          streamIndex: i,
          language: lang,
          codec: codec,
          label: embeddedSubtitleTrackLabel(
            EmbeddedSubtitleTrack(
              streamIndex: i,
              codec: codec,
              language: lang,
              title: title,
            ),
          ),
        );

    final List<SubtitleSource> tracks = <SubtitleSource>[
      emb(0, 'eng', 'ass', title: 'Signs & Songs'),
      emb(1, 'eng', 'ass', title: 'Full Subtitles'),
      emb(2, 'chi', 'subrip', title: '简体中文'),
      emb(3, 'jpn', 'hdmv_pgs_subtitle'),
      emb(4, 'jpn', 'ass'),
    ];

    test('解析：逗号 / 分号 / 空白分隔，小写去空', () {
      expect(
        parseSubtitleLanguagePreferences(' Jpn, ja;English  chs '),
        <String>['jpn', 'ja', 'english', 'chs'],
      );
      expect(parseSubtitleLanguagePreferences(''), isEmpty);
      expect(parseSubtitleLanguagePreferences(null), isEmpty);
    });

    test('按偏好顺序挑第一条命中的文本轨，图形轨跳过', () {
      final SubtitleSource? pick = pickSubtitleSourceByPreference(
        tracks,
        parseSubtitleLanguagePreferences('japanese, eng'),
        accept: isTextEmbeddedSubtitleSource,
      );
      expect(pick?.streamIndex, 4, reason: 'PGS 日语轨不能抽文本，取 ass 日语轨');
    });

    test('前一个条目不命中就看下一个', () {
      final SubtitleSource? pick = pickSubtitleSourceByPreference(
        tracks,
        parseSubtitleLanguagePreferences('kor, chs'),
        accept: isTextEmbeddedSubtitleSource,
      );
      expect(pick?.streamIndex, 2);
    });

    test('& 连接：语言与标题词同时满足', () {
      final SubtitleSource? pick = pickSubtitleSourceByPreference(
        tracks,
        parseSubtitleLanguagePreferences('full&english'),
        accept: isTextEmbeddedSubtitleSource,
      );
      expect(pick?.streamIndex, 1, reason: '跳过同为英语的 Signs & Songs');
    });

    test('accept 排除主字幕那条', () {
      final SubtitleSource? pick = pickSubtitleSourceByPreference(
        tracks,
        parseSubtitleLanguagePreferences('eng'),
        accept: (SubtitleSource s) =>
            s.streamIndex != 0 && isTextEmbeddedSubtitleSource(s),
      );
      expect(pick?.streamIndex, 1);
    });

    test('外挂文件名里的语言标记也能命中', () {
      final List<SubtitleSource> ext = <SubtitleSource>[
        const SubtitleSource.external(
          externalPath: '/v/ep1.en.srt',
          label: 'ep1.en.srt',
        ),
        const SubtitleSource.external(
          externalPath: '/v/ep1.ja.srt',
          label: 'ep1.ja.srt',
        ),
      ];
      expect(
        pickSubtitleSourceByPreference(ext, <String>['jpn'])?.externalPath,
        '/v/ep1.ja.srt',
      );
    });

    test('普通单词不被当成语言；短词不做子串匹配', () {
      expect(trackPreferenceLanguageCode('forced'), isNull);
      expect(trackPreferenceLanguageCode('eng'), 'en');
      expect(trackPreferenceLanguageCode('日本語'), 'ja');
      expect(trackPreferenceLanguageCode('hin'), 'hi');
      expect(trackPreferenceLanguageCode('hi'), 'hi');
      expect(trackPreferenceLanguageCode('hindi'), 'hi');
      expect(trackPreferenceLanguageCode('हिन्दी'), 'hi');
      expect(trackPreferenceLanguageCode('हिंदी'), 'hi');
      expect(
        pickSubtitleSourceByPreference(
          <SubtitleSource>[
            emb(0, 'eng', 'ass', title: 'English'),
            emb(1, null, 'subrip', title: 'Track 2 (हिन्दी)'),
            emb(2, null, 'subrip', title: 'हिंदी Subtitles'),
          ],
          parseSubtitleLanguagePreferences('hin'),
          accept: isTextEmbeddedSubtitleSource,
        )?.streamIndex,
        1,
        reason: '天城文组合记号不截断词，偏好 hin 命中标题含 हिन्दी 的轨',
      );
      expect(
        pickSubtitleSourceByPreference(<SubtitleSource>[
          const SubtitleSource.external(
            externalPath: '/v/ep1.en.srt',
            label: 'ep1.en.srt',
          ),
          const SubtitleSource.external(
            externalPath: '/v/ep1.hin.srt',
            label: 'ep1.hin.srt',
          ),
        ], parseSubtitleLanguagePreferences('हिंदी'))?.externalPath,
        '/v/ep1.hin.srt',
      );
      expect(
        pickSubtitleSourceByPreference(tracks, <String>['xx']),
        isNull,
        reason: '都不命中返回 null，由调用方决定下一步',
      );
      expect(pickSubtitleSourceByPreference(tracks, const <String>[]), isNull);
    });

    SubtitleSource ext(String name) =>
        SubtitleSource.external(externalPath: '/v/$name', label: name);

    test('用 - / _ 连着的多语言 / 带修饰文件名，每一段都能命中', () {
      const Map<String, List<String>> cases = <String, List<String>>{
        'Show 01 CHS_JPN.ass': <String>['chs', 'jpn', 'ja', 'zh'],
        'Show 01 [CHS_JPN].ass': <String>['chs', 'jpn'],
        'Show - 01 JP_SC.ass': <String>['ja', 'sc'],
        'Show.S01E01.ENG-JPN.srt': <String>['en', 'ja'],
        'Show_01_Japanese.srt': <String>['ja', 'japanese'],
        'Show 01 English-SDH.srt': <String>['en', 'eng', 'english'],
        'Show_01_zh-TW.srt': <String>['zh'],
        'Show.pt-BR.srt': <String>['pt'],
      };
      cases.forEach((String name, List<String> preferences) {
        for (final String preference in preferences) {
          expect(
            subtitleSourceMatchesPreference(ext(name), preference),
            isTrue,
            reason: '$name / $preference',
          );
        }
        expect(
          subtitleSourceMatchesPreference(ext(name), 'ko'),
          isFalse,
          reason: name,
        );
      });
    });

    test('片名里恰好含着三字母语言码的词不算语言', () {
      for (final (String name, String preference) in <(String, String)>[
        ('Nothing But Love - 01.srt', 'hin'),
        ('Digital Girl.ass', 'ita'),
        ('Thailand Trip.ass', 'thai'),
        ('England 1984.ass', 'eng'),
        ('Polar Bear.ass', 'pol'),
      ]) {
        expect(
          subtitleSourceMatchesPreference(ext(name), preference),
          isFalse,
          reason: '$name / $preference',
        );
      }
      // 不是语言的部分仍按子串找（字幕组名、forced）。
      expect(
        subtitleSourceMatchesPreference(ext('[NekoSubs] Show.ass'), 'neko'),
        isTrue,
      );
    });

    test('连写标记带序号 / 版本 / 简繁 / 片源后缀也认', () {
      for (final (String name, String preference) in <(String, String)>[
        ('Show JPN1.ass', 'jpn'),
        ('Show Eng2.srt', 'eng'),
        ('Show CHS2.ass', 'chs'),
        ('Show Japanese2.ass', 'jpn'),
        ('Show EngSub01.srt', 'eng'),
        ('Show JPNv2.ass', 'jpn'),
        ('Show JPNSC.ass', 'jpn'),
        ('Show JPNSC.ass', 'chs'),
        ('Show JPNBD.ass', 'jpn'),
        ('Show CHSBIG5.ass', 'chs'),
        ('Show CHSJP.ass', 'jpn'),
      ]) {
        expect(
          subtitleSourceMatchesPreference(ext(name), preference),
          isTrue,
          reason: '$name / $preference',
        );
      }
      // 短写法自己不算证据；带数字的片名词仍不算。
      for (final (String name, String preference) in <(String, String)>[
        ('Show JPNBD.ass', 'chs'),
        ('Show BDTC.ass', 'chs'),
        ('Nothing2.srt', 'hin'),
        ('England1984.ass', 'eng'),
        ('Digital01.ass', 'ita'),
        ('Show 01.ass', 'jpn'),
      ]) {
        expect(
          subtitleSourceMatchesPreference(ext(name), preference),
          isFalse,
          reason: '$name / $preference',
        );
      }
    });

    test('连写标记整词拆得开才认，不拿别的语言名里的字母凑', () {
      expect(
        subtitleSourceMatchesPreference(ext('Show CHSJPN.ass'), 'chs'),
        isTrue,
      );
      expect(
        subtitleSourceMatchesPreference(ext('Show ENGHIN.ass'), 'hin'),
        isTrue,
      );
      expect(
        subtitleSourceMatchesPreference(ext('Show CHSJPN.ass'), 'jpn'),
        isTrue,
      );
      expect(
        subtitleSourceMatchesPreference(ext('JapaneseSubs.ass'), 'japanese'),
        isTrue,
      );
      // `hin` ⊂ chinese、`ind` ⊂ hindi。
      expect(
        subtitleSourceMatchesPreference(ext('Show Chinese.ass'), 'hin'),
        isFalse,
      );
      expect(
        subtitleSourceMatchesPreference(ext('SimplifiedChinese.ass'), 'hin'),
        isFalse,
      );
      expect(
        subtitleSourceMatchesPreference(ext('Show Hindi.ass'), 'ind'),
        isFalse,
      );
    });

    test('片名里的英文词不当三字母语言码；声明的标签照认', () {
      expect(
        subtitleSourceMatchesPreference(ext('The Cat - 01.ass'), 'ca'),
        isFalse,
      );
      expect(
        subtitleSourceMatchesPreference(emb(0, 'cat', 'subrip'), 'ca'),
        isTrue,
      );
    });

    test('听障 HI 标记与非 BCP-47 hi-* 子标签不劫持印地语轨偏好', () {
      // hi-* BCP-47 白名单校验。
      expect(trackPreferenceLanguageCode('hi-IN'), 'hi');
      expect(trackPreferenceLanguageCode('hi-Deva'), 'hi');
      expect(trackPreferenceLanguageCode('hi-Latn'), 'hi');
      expect(trackPreferenceLanguageCode('hi-FJ'), 'hi');
      expect(trackPreferenceLanguageCode('hi-Deva-IN'), 'hi');
      for (final String bad in const <String>[
        'hi-sdh',
        'hi-cc',
        'hi-forced',
        'hi-en',
        'hi-eng',
        'hi-fi',
        'hi-def',
        'hi-res',
        'hi-foo',
      ]) {
        expect(trackPreferenceLanguageCode(bad), isNull, reason: bad);
      }

      // 内封轨：Track 1 是 English (HI)，Track 2 是 Hindi；印地语偏好必须选 Track 2。
      final List<SubtitleSource> embeddedHiConflict = <SubtitleSource>[
        emb(1, 'eng', 'subrip', title: 'English (HI)'),
        emb(2, 'hin', 'subrip', title: 'Hindi'),
      ];
      expect(
        pickSubtitleSourceByPreference(
          embeddedHiConflict,
          parseSubtitleLanguagePreferences('hi'),
          accept: isTextEmbeddedSubtitleSource,
        )?.streamIndex,
        2,
      );
      expect(
        pickSubtitleSourceByPreference(
          embeddedHiConflict,
          parseSubtitleLanguagePreferences('hindi'),
          accept: isTextEmbeddedSubtitleSource,
        )?.streamIndex,
        2,
      );
      expect(
        pickSubtitleSourceByPreference(
          embeddedHiConflict,
          parseSubtitleLanguagePreferences('en'),
          accept: isTextEmbeddedSubtitleSource,
        )?.streamIndex,
        1,
      );

      // 扁平标签形态 `English (HI) eng` 同样不能被裸 HI 劫持成印地语。
      final List<SubtitleSource> flatEmbedded = <SubtitleSource>[
        const SubtitleSource.embedded(
          streamIndex: 1,
          language: 'eng',
          codec: 'subrip',
          label: 'English (HI) eng',
        ),
        const SubtitleSource.embedded(
          streamIndex: 2,
          language: null,
          codec: 'subrip',
          label: 'Hindi',
        ),
      ];
      expect(
        pickSubtitleSourceByPreference(flatEmbedded, <String>[
          'hi',
        ])?.streamIndex,
        2,
      );

      // 外挂文件名里的听障标记与标题词 Hi 不命中印地语偏好。
      const List<SubtitleSource> externalNonHindi = <SubtitleSource>[
        SubtitleSource.external(
          externalPath: '/v/Show.S01E01.en.hi.srt',
          label: 'Show.S01E01.en.hi.srt',
        ),
        SubtitleSource.external(
          externalPath: '/v/Movie.2024.1080p.WEB-DL.HI.srt',
          label: 'Movie.2024.1080p.WEB-DL.HI.srt',
        ),
        SubtitleSource.external(
          externalPath: '/v/Hi Score Girl - 01.en.srt',
          label: 'Hi Score Girl - 01.en.srt',
        ),
        SubtitleSource.external(
          externalPath: '/v/ep01.hi-sdh.srt',
          label: 'ep01.hi-sdh.srt',
        ),
      ];
      expect(
        pickSubtitleSourceByPreference(externalNonHindi, <String>['hi']),
        isNull,
      );
      expect(
        pickSubtitleSourceByPreference(externalNonHindi, <String>['en'])?.label,
        'Show.S01E01.en.hi.srt',
      );
      expect(
        pickSubtitleSourceByPreference(
          <SubtitleSource>[
            ...externalNonHindi,
            const SubtitleSource.external(
              externalPath: '/v/ep01.hi.srt',
              label: 'ep01.hi.srt',
            ),
          ],
          <String>['hi'],
        )?.label,
        'ep01.hi.srt',
      );

      // 无 language tag 的听障标题也不命中印地语；含明确语言时仍命中该语言。
      const List<SubtitleSource> labelOnly = <SubtitleSource>[
        SubtitleSource.embedded(
          streamIndex: 0,
          codec: 'subrip',
          label: '[HI] English',
        ),
        SubtitleSource.embedded(
          streamIndex: 1,
          codec: 'subrip',
          label: 'HI - English',
        ),
        SubtitleSource.embedded(
          streamIndex: 2,
          codec: 'subrip',
          label: 'Subtitles (HI)',
        ),
      ];
      expect(pickSubtitleSourceByPreference(labelOnly, <String>['hi']), isNull);
      expect(
        pickSubtitleSourceByPreference(labelOnly, <String>['en'])?.streamIndex,
        0,
      );
    });
  });
}
