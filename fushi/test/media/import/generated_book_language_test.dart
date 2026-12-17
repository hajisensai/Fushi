// BUG-6229：Fushi 自己生成的书（字幕书 / 有声书正文、TXT / 粘贴文本、在线小说、网页小说）
// 标什么语言只有 [resolveGeneratedBookLanguage] 一个判据；生成器不许再写死语言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:fushi_engine/models/content_language.dart';

const String _ja = '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。';
const String _zh = '我们今天去图书馆看书，然后一起吃晚饭。这本书很有意思。';
const String _en = 'Once upon a time there was a fox who wanted the grapes.';

String? _resolve(BookLanguageEvidence evidence, [String text = '']) =>
    resolveGeneratedBookLanguage(evidence, sampleText: <String>[text]);

void main() {
  group('resolveGeneratedBookLanguage priority', () {
    test('picked > source metadata > file-name tag / text', () {
      expect(
        _resolve(
          const BookLanguageEvidence(
            picked: 'ko',
            sourceMetadata: 'zh',
            sourceFileName: 'book.en.srt',
          ),
          _ja,
        ),
        'ko',
      );
      expect(
        _resolve(
          const BookLanguageEvidence(
            sourceMetadata: 'Chinese',
            sourceFileName: 'book.en.srt',
          ),
          _ja,
        ),
        'zh',
      );
    });

    test('blank / und / unrecognised declarations fall through', () {
      expect(
        _resolve(
          const BookLanguageEvidence(picked: '  ', sourceMetadata: 'und'),
          _zh,
        ),
        'zh',
      );
      expect(
        _resolve(const BookLanguageEvidence(sourceMetadata: 'Klingon'), _ja),
        'ja',
      );
    });

    test('text detection: kana → ja, Han only → zh (never a ja default)', () {
      expect(_resolve(BookLanguageEvidence.none, _ja), 'ja');
      expect(_resolve(BookLanguageEvidence.none, _zh), 'zh');
    });

    test('CJK text beats a wrong file-name tag (fansub tags lie)', () {
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.ja.srt'), _zh),
        'zh',
      );
    });

    test('a tag that agrees with the text keeps its script subtag', () {
      expect(
        _resolve(
          const BookLanguageEvidence(sourceFileName: 'x.zh-Hant.srt'),
          _zh,
        ),
        'zh-Hant',
      );
    });

    test('Latin text: the tag names the language; untagged → unknown', () {
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.fr.txt'), _en),
        'fr',
      );
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.eng.srt'), _en),
        'en',
      );
      expect(_resolve(BookLanguageEvidence.none, _en), isNull);
    });

    test('nothing to go on → null (unknown, reader uses the default)', () {
      expect(_resolve(BookLanguageEvidence.none), isNull);
      expect(_resolve(BookLanguageEvidence.none, '猫'), isNull);
    });

    test('markup in the sample does not count as Latin text', () {
      final String html = List<String>.filled(
        20,
        '<p class="paragraph-style-long-name">我们看书。</p>',
      ).join();
      expect(_resolve(BookLanguageEvidence.none, html), 'zh');
    });
  });

  group('declaredLanguageTag', () {
    test('BCP 47 tags keep subtags; aliases / ISO 639-2 fold to 639-1', () {
      expect(declaredLanguageTag('zh-Hant-TW'), 'zh-Hant-TW');
      expect(declaredLanguageTag('ja_JP'), 'ja-JP');
      expect(declaredLanguageTag('jpn'), 'ja');
      expect(declaredLanguageTag('jp'), 'ja');
      expect(declaredLanguageTag('chi'), 'zh');
      expect(declaredLanguageTag('EN'), 'en');
    });

    test('language names (Audiobookshelf free text, plugin names)', () {
      expect(declaredLanguageTag('English'), 'en');
      expect(declaredLanguageTag('Japanese'), 'ja');
      expect(declaredLanguageTag('中文, 汉语'), 'zh');
      expect(declaredLanguageTag('Français'), 'fr');
    });

    test('empty / und / unknown → null', () {
      expect(declaredLanguageTag(null), isNull);
      expect(declaredLanguageTag(''), isNull);
      expect(declaredLanguageTag('und'), isNull);
      expect(declaredLanguageTag('Klingon'), isNull);
    });
  });

  group('fileNameLanguageTag', () {
    test('second-to-last dotted segment and bracket markers', () {
      expect(fileNameLanguageTag('/a/b/book.zh-Hans.srt'), 'zh-Hans');
      expect(fileNameLanguageTag('ep01.jpn.ass'), 'ja');
      expect(fileNameLanguageTag('Show [CHS].srt'), 'zh');
    });

    test('short non-language segments are not tags', () {
      expect(fileNameLanguageTag('disc.cd.srt'), isNull);
      expect(fileNameLanguageTag('Fables.srt'), isNull);
    });
  });

  test('resolveContentLanguage treats und as unset', () {
    expect(resolveContentLanguage(explicit: 'und', globalDefault: 'zh'), 'zh');
  });

  // 按类守住：生成 EPUB / OPF / XHTML 的代码里不许再出现写死的语言字面量，语言只能来自
  // 上面的判据。
  test('no generator hard-codes a document language', () {
    final RegExp literal = RegExp(
      r'''xml:lang=\\?["'][A-Za-z]|<dc:language>[A-Za-z]''',
    );
    final List<String> offenders = <String>[];
    for (final String root in <String>['lib', '../packages']) {
      for (final FileSystemEntity entity in Directory(
        root,
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String path = entity.path.replaceAll(r'\', '/');
        if (!path.contains('/lib/')) continue;
        final String source = entity.readAsStringSync();
        // 只看生成 (X)HTML 文档 / OPF 的代码（TTS 的 SSML 等不是书）。
        if (!source.contains('http://www.w3.org/1999/xhtml') &&
            !source.contains('dc:language')) {
          continue;
        }
        final List<String> lines = source.split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (literal.hasMatch(line)) offenders.add('$path:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'generated documents take their language from '
          'resolveGeneratedBookLanguage / EpubBuilder.languageAttributes',
    );
  });
}
