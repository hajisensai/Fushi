import 'dart:io';

import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioTextNormalizer;
import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

/// 还没下发过的章节的映射表（与下发路径同一条清洗链，见
/// [ReaderResourceSanitizer.chapterTextMap]）。
ChapterTextMap _map(String html) =>
    ReaderResourceSanitizer.chapterTextMap(html)!;

StudySpan? _unique(ChapterTextMap map, String text) =>
    map.studySpanOfUniqueText(AudioTextNormalizer.normalize(text));

StudySpan? _fragment(ChapterTextMap map, int start, int end) =>
    map.studySpanOfMatchable(MatchableOffset(start), MatchableOffset(end));

StudySpan _span(int offset, int length) =>
    (offset: StudyOffset(offset), length: length);

void main() {
  test(
    'cue text restores inside a chapter using learning-unit coordinates',
    () {
      final ChapterTextMap index = _map(
        '<body><p>序章</p><p>ABC 123𠮷<ruby>猫<rt>ねこ</rt></ruby>だ。</p></body>',
      );
      expect(_unique(index, '猫 だ。'), _span(5, 2));
      expect(_unique(index, '𠮷猫だ'), _span(4, 3));
    },
  );

  test('totals match what the JS engine recounts at install', () {
    // 与 test/js/reader_engine_modes.test.mjs 的 TEXT_MAP_BODY 同一份样本：引擎 install
    // 时按 core 的文本节点序列重数出 5 / 9，这里的映射表必须给出同样的总数，否则对账
    // （onTextMapMismatch）会在每一章误报。
    final ChapterTextMap map = _map(
      '<html><head></head><body><p><ruby>漢<rt>かん</rt><rp>(</rp></ruby>字だ。'
      '</p><p>abc def</p></body></html>',
    );
    expect(map.studyUnitCount, 5);
    expect(map.matchableLength, 9);
  });

  test('absent, empty and repeated cue text cannot select a chapter start', () {
    final ChapterTextMap index = _map('<body>猫だ。犬だ。猫だ。</body>');
    for (final String text in <String>['', '。 ', '鳥だ', '猫だ']) {
      expect(_unique(index, text), isNull);
    }
  });

  test('overlapping repeated cue text is ambiguous', () {
    final ChapterTextMap index = _map('<body>あああ</body>');
    expect(_unique(index, 'ああ'), isNull);
  });

  test('chapter-only audio fallback must supply a character anchor', () {
    final String audio = File(
      'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
    ).readAsStringSync();
    final int start = audio.indexOf('final int fallbackChapter =');
    final int end = audio.indexOf('int _chapterIndexForCue(', start);
    final String fallback = audio.substring(start, end);
    expect(
      fallback,
      contains(
        'studySpanOfUniqueText(AudioTextNormalizer.normalize(cue.text))',
      ),
    );
    expect(
      fallback,
      contains('if (range == null || range.length <= 0) return false;'),
    );
    expect(fallback, contains('charOffset: range.offset.value'));
    expect(fallback, isNot(contains('progress: 0.0,')));
  });

  test('Latin and astral CJK audio coordinates convert to study range', () {
    final ChapterTextMap index = _map(
      '<body>ABC 123𠮷<ruby>猫<rt>ねこ</rt></ruby>だ。</body>',
    );
    expect(_fragment(index, 8, 10), _span(3, 2));
  });

  test('node boundaries preserve reader word accounting', () {
    final ChapterTextMap index = _map(
      '<body><span>ab</span><em>cd</em><p>猫</p></body>',
    );
    expect(_fragment(index, 4, 5), _span(2, 1));
  });

  test('word prefixes do not count unfinished study units', () {
    final ChapterTextMap index = _map('<body>ABC 猫</body>');
    expect(_fragment(index, 1, 2), _span(0, 0));
    expect(_fragment(index, 1, 3), _span(0, 1));
  });

  test(
    'nonmatchable study units and transparent apostrophes are accounted for',
    () {
      final ChapterTextMap index = _map('<body>don\'t café русский 𠮷猫</body>');
      expect(_fragment(index, 9, 10), _span(4, 1));
      expect(_fragment(index, 4, 7), _span(1, 0));
    },
  );

  test('matched EPUB fragment does not require verbatim subtitle equality', () {
    // A fuzzy SRT match can pair "猫なんだ" with the EPUB fragment "猫だ".
    // Its persisted position is authoritative; no text-search replacement is used.
    final ChapterTextMap index = _map('<body>ABC猫だ犬猫だ</body>');
    expect(_fragment(index, 6, 8), _span(4, 2));
  });

  test('invalid ranges and split surrogate boundaries are rejected', () {
    final ChapterTextMap index = _map('<body>ABC𠮷猫</body>');
    for (final (int start, int end) in <(int, int)>[
      (-1, 0),
      (6, 7),
      (4, 5),
      (3, 4),
      (3, 3),
    ]) {
      expect(_fragment(index, start, end), isNull);
    }
    expect(_fragment(index, 3, 5), _span(1, 1));
  });

  test(
    'restore, cross chapter, lyrics persistence and favorites convert positions',
    () {
      const String base = 'lib/src/pages/implementations/reader_fushi/';
      final String audio = File(
        '${base}audiobook.part.dart',
      ).readAsStringSync();
      final String navigation = File(
        '${base}navigation.part.dart',
      ).readAsStringSync();
      final String lookup = File('${base}lookup.part.dart').readAsStringSync();
      // 钉不变式而不是写法：起点字段统一走唯一写入口 [_setOpenResumePoint]
      // （某条分支只写 progress 不决定 charOffset，会让上一条分支残留的锚把视口
      // 拽回旧位置），所以这里要的是「映射出来的 studyOffset 被交给起点的
      // charOffset」，而不是某一行手写赋值长什么样。
      expect(
        audio,
        matches(RegExp(r'charOffset:\s*studyOffset')),
        reason: '音频 cue 派生的起点必须带上映射后的学习单位字符锚',
      );
      // 反过来也钉住：不得绕开写入口直接把起点交给位置机（绕开就会留下别的分支的
      // 残留锚）。
      expect(
        audio.contains('ResumePointChosen('),
        isFalse,
        reason: 'audiobook.part 不得绕开 _setOpenResumePoint 直接写开书起点',
      );
      expect(
        audio,
        contains('_navigateToChapter(newSection, charOffset: studyOffset)'),
      );
      // 跟读落库（_syncPositionFromCurrentCue）经 _readingPositionFromCurrentCue 取位置
      // （BUG-3431：同一份映射也决定跟读是否独占位置），字符锚必须是映射出的 studyOffset。
      expect(
        navigation,
        matches(RegExp(r'charOffset:\s*studyOffset')),
        reason: '跟读派生的阅读位置必须带上映射后的学习单位字符锚',
      );
      expect(
        navigation.replaceAll(RegExp(r'\s+'), ''),
        contains(
          'CueSampled(anchor:ReadingAnchor(section:position.section,'
          'progress:position.progress,charOffset:position.charOffset,',
        ),
      );
      expect(
        navigation,
        isNot(contains('frag.normCharStart / _chapterCharCounts')),
      );
      expect(audio, isNot(contains('normCharStart: frag.normCharStart')));
      expect(lookup, contains('_cachedSentenceRange = studyRange'));
      expect(
        lookup.replaceAll(RegExp(r'\s+'), ''),
        contains('_studyRangeForAudioFragment(frag'),
      );
    },
  );
}
