import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_text_override.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 视频字幕覆盖层（反馈 gleDreKAvo / dpAsMkUjKT 改文本，N1s4veFrjT 改终点）：用户手改的
/// 单条字幕按 `(startMs, 原文)` 命中，换源 / 重载后幂等重套，还原换回原 cue。
AudioCue _cue(int index, int start, String text, {SubtitleMarkup? markup}) =>
    AudioCue()
      ..bookKey = ''
      ..chapterHref = ''
      ..sentenceIndex = index
      ..textFragmentId = ''
      ..text = text
      ..startMs = start
      ..endMs = start + 900
      ..audioFileIndex = 0
      ..markup = markup;

final SubtitleCueOverrides overridesTextOnly = SubtitleCueOverrides(
  <(int, String), SubtitleCueOverride>{
    (1000, '間違った字幕'): const SubtitleCueOverride(text: '正しい字幕'),
  },
);

void main() {
  group('applySubtitleCueOverrides', () {
    final SubtitleCueOverrides overrides = SubtitleCueOverrides(
      <(int, String), SubtitleCueOverride>{
        (1000, '間違った字幕'): const SubtitleCueOverride(text: '正しい字幕'),
      },
    );

    test('按 (起点, 原文) 命中换文本，原 cue 挂在 uneditedCue 上', () {
      final AudioCue a = _cue(0, 0, '一行目');
      final AudioCue b = _cue(1, 1000, '間違った字幕');
      final List<AudioCue> out = applySubtitleCueOverrides(<AudioCue>[
        a,
        b,
      ], overrides);
      expect(identical(out[0], a), isTrue, reason: '没改的句子原样复用');
      expect(out[1].text, '正しい字幕');
      expect(out[1].startMs, 1000);
      expect(out[1].endMs, 1900);
      expect(identical(out[1].uneditedCue, b), isTrue);
      expect(out[1].sourceText, '間違った字幕');
      expect(b.text, '間違った字幕', reason: '原 cue（可能在缓存里）不被就地改');
    });

    test('改起点：越过邻句时按新起点重排，还原后回到原顺序与原 cue', () {
      final AudioCue a = _cue(0, 0, '一');
      final AudioCue b = _cue(1, 1000, '二');
      final AudioCue c = _cue(2, 2000, '三');
      final List<AudioCue> out = applySubtitleCueOverrides(
        <AudioCue>[a, b, c],
        SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
          (1000, '二'): const SubtitleCueOverride(startMs: 2500, endMs: 3400),
        }),
      );
      expect(out.map((AudioCue e) => e.text), <String>['一', '三', '二']);
      expect(out.last.isStartEdited, isTrue);
      expect(out.last.sourceStartMs, 1000);
      final List<AudioCue> back = applySubtitleCueOverrides(
        out,
        SubtitleCueOverrides.empty,
      );
      expect(identical(back[1], b), isTrue);
      expect(identical(back[2], c), isTrue);
    });

    test('resolved：与源相同的起点记 null，不早于终点的起点不算', () {
      final AudioCue b = _cue(1, 1000, '二');
      SubtitleCueOverride? at(int start, int end) =>
          SubtitleCueOverride.resolved(
            source: b,
            text: b.text,
            startMs: start,
            endMs: end,
          );
      expect(at(1000, 1900), isNull);
      expect(at(1900, 1900), isNull);
      expect(at(800, 1900), const SubtitleCueOverride(startMs: 800));
      expect(
        at(2000, 2900),
        const SubtitleCueOverride(startMs: 2000, endMs: 2900),
      );
    });

    test('一条都没命中时返回原列表本身', () {
      final List<AudioCue> cues = <AudioCue>[_cue(0, 0, '一行目')];
      expect(
        identical(applySubtitleCueOverrides(cues, overrides), cues),
        isTrue,
      );
    });

    test('同起点但原文不同（字幕源变了 / 重新识别）不误套', () {
      final List<AudioCue> cues = <AudioCue>[_cue(0, 1000, '別の文')];
      expect(applySubtitleCueOverrides(cues, overrides).single.text, '別の文');
    });

    test('幂等：已改副本再套一遍不变；覆盖删掉后换回原 cue', () {
      final AudioCue b = _cue(1, 1000, '間違った字幕');
      final List<AudioCue> once = applySubtitleCueOverrides(<AudioCue>[
        b,
      ], overrides);
      final List<AudioCue> twice = applySubtitleCueOverrides(once, overrides);
      expect(identical(twice, once), isTrue);
      final List<AudioCue> restored = applySubtitleCueOverrides(
        once,
        SubtitleCueOverrides.empty,
      );
      expect(identical(restored.single, b), isTrue);
    });

    test('改后文本保留整句位置与 cue 级样式，丢掉按原文下标的行内区间', () {
      const SubtitleMarkup markup = SubtitleMarkup(
        plainText: '間違った字幕',
        spans: <SubtitleSpan>[
          SubtitleSpan(startGrapheme: 0, endGrapheme: 3, bold: true),
        ],
        posFraction: SubtitlePos(0.5, 0.1),
        lineBreakGraphemes: <int>[3],
        layer: 2,
      );
      final AudioCue edited = applySubtitleCueOverride(
        _cue(1, 1000, '間違った字幕', markup: markup),
        overrides,
      );
      expect(edited.markup!.plainText, '正しい字幕');
      expect(edited.markup!.spans, isEmpty);
      expect(edited.markup!.lineBreakGraphemes, isEmpty);
      expect(edited.markup!.posFraction, markup.posFraction);
      expect(edited.markup!.layer, 2);
    });

    test('落库永远写原文', () {
      final AudioCue edited = applySubtitleCueOverride(
        _cue(1, 1000, '間違った字幕'),
        overrides,
      );
      expect(AudioCue.toCompanion(edited).cueText.value, '間違った字幕');
    });
  });

  group('终点覆盖（N1s4veFrjT）', () {
    SubtitleCueOverrides endOnly(int endMs) =>
        SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
          (1000, '間違った字幕'): SubtitleCueOverride(endMs: endMs),
        });

    test('只改终点：文本、行内样式、逐 token 时间原样，原 cue 不被就地改', () {
      const SubtitleMarkup markup = SubtitleMarkup(
        plainText: '間違った字幕',
        spans: <SubtitleSpan>[
          SubtitleSpan(startGrapheme: 0, endGrapheme: 3, bold: true),
        ],
      );
      final AudioCue b = _cue(1, 1000, '間違った字幕', markup: markup);
      final AudioCue out = applySubtitleCueOverride(b, endOnly(3200));
      expect(out.endMs, 3200);
      expect(out.startMs, 1000);
      expect(out.text, '間違った字幕');
      expect(identical(out.markup, markup), isTrue);
      expect(out.isEndEdited, isTrue);
      expect(out.isTextEdited, isFalse);
      expect(out.sourceEndMs, 1900);
      expect(b.endMs, 1900);
      expect(b.isEndEdited, isFalse);
    });

    test('文本与终点同一行：两样一起套；幂等；去掉终点只留文本', () {
      final AudioCue b = _cue(1, 1000, '間違った字幕');
      final SubtitleCueOverrides both = SubtitleCueOverrides(
        <(int, String), SubtitleCueOverride>{
          (1000, '間違った字幕'): const SubtitleCueOverride(
            text: '正しい字幕',
            endMs: 2600,
          ),
        },
      );
      final List<AudioCue> once = applySubtitleCueOverrides(<AudioCue>[
        b,
      ], both);
      expect(once.single.text, '正しい字幕');
      expect(once.single.endMs, 2600);
      expect(identical(applySubtitleCueOverrides(once, both), once), isTrue);
      expect(
        SubtitleCueOverride.of(once.single),
        const SubtitleCueOverride(text: '正しい字幕', endMs: 2600),
      );

      final AudioCue textOnly = applySubtitleCueOverride(
        once.single,
        overridesTextOnly,
      );
      expect(textOnly.text, '正しい字幕');
      expect(textOnly.endMs, 1900);
      expect(textOnly.isEndEdited, isFalse);
    });

    test('对不上的终点（不晚于起点 / 等于原终点）不生效', () {
      final AudioCue b = _cue(1, 1000, '間違った字幕');
      expect(identical(applySubtitleCueOverride(b, endOnly(1000)), b), isTrue);
      expect(identical(applySubtitleCueOverride(b, endOnly(400)), b), isTrue);
      expect(identical(applySubtitleCueOverride(b, endOnly(1900)), b), isTrue);
    });

    test('resolved：与原 cue 相同的那一样记 null，两样都相同就是没有手改', () {
      final AudioCue b = _cue(1, 1000, '間違った字幕');
      expect(
        SubtitleCueOverride.resolved(source: b, text: b.text, endMs: 1900),
        isNull,
      );
      expect(
        SubtitleCueOverride.resolved(source: b, text: b.text, endMs: 2500),
        const SubtitleCueOverride(endMs: 2500),
      );
      expect(
        SubtitleCueOverride.resolved(source: b, text: '直した', endMs: 900),
        const SubtitleCueOverride(text: '直した'),
      );
    });

    test('落库永远写字幕源的终点', () {
      final AudioCue edited = applySubtitleCueOverride(
        _cue(1, 1000, '間違った字幕'),
        endOnly(3200),
      );
      expect(AudioCue.toCompanion(edited).endMs.value, 1900);
    });

    test('暂定时长收尾落在字幕源那条上：没改终点的副本跟着走，改过终点的保持用户值', () {
      // 文本手改副本：终点跟着字幕源收尾。
      final AudioCue source = _cue(1, 1000, '間違った字幕')..endMs = 6000;
      final AudioCue textCopy = applySubtitleCueOverride(
        source,
        overridesTextOnly,
      );
      expect(closeProvisionalCueEnd(textCopy, 2400), isTrue);
      expect(source.endMs, 2400);
      expect(textCopy.endMs, 2400);
      expect(textCopy.isEndEdited, isFalse);

      // 终点手改副本：字幕源收尾，用户的终点不动。
      final AudioCue source2 = _cue(1, 1000, '間違った字幕')..endMs = 6000;
      final AudioCue endCopy = applySubtitleCueOverride(source2, endOnly(3200));
      expect(closeProvisionalCueEnd(endCopy, 2400), isFalse);
      expect(source2.endMs, 2400);
      expect(endCopy.endMs, 3200);

      // 没手改的句子：就是它自己。
      final AudioCue plain = _cue(2, 1000, '一行目')..endMs = 6000;
      expect(closeProvisionalCueEnd(plain, 2400), isTrue);
      expect(plain.endMs, 2400);
    });
  });

  group('覆盖层键', () {
    test('外挂文件只取文件名（不存绝对路径）', () {
      expect(
        subtitleTextOverrideSourceKey(
          r'C:\Users\a\Documents\video_subtitles\ep01.ja.srt',
        ),
        'file:ep01.ja.srt',
      );
      expect(
        subtitleTextOverrideSourceKey(
          '/data/user/0/app/video_subtitles/ep01.srt',
        ),
        'file:ep01.srt',
      );
    });

    test('内封 / 在线轨键原样，默认字幕为空串', () {
      expect(subtitleTextOverrideSourceKey('embedded:2'), 'embedded:2');
      expect(subtitleTextOverrideSourceKey('yt:ja:asr'), 'yt:ja:asr');
      expect(subtitleTextOverrideSourceKey(null), '');
      expect(subtitleTextOverrideSourceKey('  '), '');
    });

    test('视频键：第 1 集就是 uid，之后带集下标', () {
      expect(subtitleTextOverrideVideoKey('uid', 0), 'uid');
      expect(subtitleTextOverrideVideoKey('uid', 3), 'uid#3');
    });
  });

  group('VideoPlayerController 覆盖层', () {
    final SubtitleCueOverrides overrides = SubtitleCueOverrides(
      <(int, String), SubtitleCueOverride>{
        (1000, '間違った字幕'): const SubtitleCueOverride(text: '正しい字幕'),
      },
    );

    test('setCueOverrides 就地换文本，下标不动；之后 setCues 新列表也套用', () {
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[_cue(0, 0, '一行目'), _cue(1, 1000, '間違った字幕')]);
      int notified = 0;
      c.addListener(() => notified++);
      c.setCueOverrides(overrides);
      expect(c.cues.map((AudioCue e) => e.text), <String>['一行目', '正しい字幕']);
      expect(notified, 1);
      // 同一份覆盖再设一次：没有变化，不通知。
      c.setCueOverrides(overrides);
      expect(notified, 1);

      // 重载（换集回来 / 重新解析出同一份字幕）：新列表照样命中。
      c.setCues(<AudioCue>[_cue(1, 1000, '間違った字幕')]);
      expect(c.cues.single.text, '正しい字幕');

      // 还原：清掉覆盖，换回原文。
      c.setCueOverrides(SubtitleCueOverrides.empty);
      expect(c.cues.single.text, '間違った字幕');
      expect(c.cues.single.uneditedCue, isNull);
    });

    test('改终点后立刻按当前位置重算当前句：延长后仍在句内，还原后落进间隙', () {
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[_cue(0, 0, '一行目'), _cue(1, 1000, '間違った字幕')]);
      // 第二句原本 1000–1900；播放头停在 2500（句子已结束）。
      c.debugSetPositionForTesting(2500);
      expect(c.currentCue, isNull);

      c.setCueOverrides(
        SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
          (1000, '間違った字幕'): const SubtitleCueOverride(endMs: 3000),
        }),
      );
      expect(c.cues[1].endMs, 3000);
      expect(c.currentCue?.text, '間違った字幕', reason: '不等 tick，当场生效');

      c.setCueOverrides(SubtitleCueOverrides.empty);
      expect(c.cues[1].endMs, 1900);
      expect(c.currentCue, isNull);
    });
  });
}
