import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show BlockFunctionBody, Statement;
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioTextNormalizer;
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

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

  group('shared cross-language fixture (test/js/fixtures/'
      'chapter_text_map_cases.json)', () {
    // JS 引擎 install 时按 selection.js isNonBodyText 的文本节点序列重数总数并对账
    // （test/js/reader_engine_modes.test.mjs 三种 mode 读同一份夹具）；这里钉住夹具的
    // 期望值就是 Rust 映射表给出的值。任一侧改了「哪些文本算正文」或计数规则，两边之一就红。
    const String fixturePath =
        '../test/js/fixtures/chapter_text_map_cases.json';
    final Map<String, Object?> fixture =
        jsonDecode(File(fixturePath).readAsStringSync())
            as Map<String, Object?>;
    final List<Map<String, Object?>> cases = <Map<String, Object?>>[
      for (final Object? c in fixture['cases']! as List<Object?>)
        c! as Map<String, Object?>,
    ];
    String documentOf(String body) =>
        '<!DOCTYPE html><html><head></head><body>$body</body></html>';

    test('expected totals are what the Rust map yields', () {
      expect(cases.length, greaterThanOrEqualTo(8));
      final List<Map<String, Object?>> actual = <Map<String, Object?>>[
        for (final Map<String, Object?> c in cases)
          () {
            final ChapterTextMap map = _map(documentOf(c['body']! as String));
            return <String, Object?>{
              'name': c['name'],
              'body': c['body'],
              'studyUnits': map.studyUnitCount,
              'matchableLength': map.matchableLength,
            };
          }(),
      ];
      if (Platform.environment['FUSHI_JS_FIXTURE_WRITE'] == '1') {
        File(fixturePath).writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(<String, Object?>{'generatedBy': fixture['generatedBy'], 'cases': actual})}\n',
        );
      }
      expect(cases, actual);
    });

    test('the audiobook matcher text is the map matchable text', () {
      // fragment 的 normCharStart/End 是在 EpubSection.text（= chapterPlainText）上归一化出来
      // 的，studySpanOfMatchable 直接拿它当映射表下标：两份可匹配文本必须逐码元相同。
      for (final Map<String, Object?> c in cases) {
        final String html = documentOf(c['body']! as String);
        final EpubBook book = EpubBook(
          title: 't',
          chapters: <EpubChapter>[
            EpubChapter(
              id: 'c',
              href: 'c.xhtml',
              mediaType: 'application/xhtml+xml',
              html: html,
            ),
          ],
        );
        expect(
          AudioTextNormalizer.normalize(book.chapterPlainText(0)),
          _map(html).matchableText,
          reason: c['name']! as String,
        );
      }
    });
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
    final DartSource page = DartSource(audio);
    final BlockFunctionBody restore =
        page.body('_restoreFromCurrentAudioCue') as BlockFunctionBody;
    final String fallback = restore.block.statements
        .skipWhile(
          (Statement s) =>
              !page.code(s).startsWith('final int fallbackChapter ='),
        )
        .map(page.code)
        .join('\n');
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
      expect(lookup, contains('studySpan: studyRange == null'));
      expect(
        lookup.replaceAll(RegExp(r'\s+'), ''),
        contains('_studyRangeForAudioFragment(frag'),
      );
    },
  );
}
