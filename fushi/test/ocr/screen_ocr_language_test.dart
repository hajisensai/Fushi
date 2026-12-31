import 'package:test/test.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart';

void main() {
  test('默认内容语言为空或只有空白时回落日语', () {
    expect(resolveScreenOcrLanguage(''), kScreenOcrFallbackLanguage);
    expect(resolveScreenOcrLanguage('   '), 'ja');
    expect(resolveScreenOcrLanguage('und'), 'ja');
    expect(resolveScreenOcrLanguage('multi'), 'ja');
  });

  test('设了默认内容语言就原样交给系统 OCR（去首尾空白）', () {
    expect(resolveScreenOcrLanguage('zh-Hans'), 'zh-Hans');
    expect(resolveScreenOcrLanguage(' zh-TW '), 'zh-TW');
    expect(resolveScreenOcrLanguage('ko'), 'ko');
    expect(resolveScreenOcrLanguage('hi'), 'hi');
    expect(resolveScreenOcrLanguage(' hi-IN '), 'hi-IN');
    expect(resolveScreenOcrLanguage('HI_IN'), 'hi-IN');
  });

  group('usableOcrLanguageTag', () {
    test('rejects empty, non-specific placeholders, and unsafe values', () {
      for (final String? raw in const <String?>[
        null,
        '',
        '   ',
        'und',
        'UND',
        'mul',
        'zxx',
        'mis',
        'all',
        'multi',
        'other',
        'unknown',
        '../hi',
        'a',
      ]) {
        expect(usableOcrLanguageTag(raw), isNull, reason: 'raw=$raw');
      }
    });

    test('maps ISO 639-2 codes from book metadata to two-letter tags', () {
      expect(usableOcrLanguageTag('jpn'), 'ja');
      expect(usableOcrLanguageTag('kor'), 'ko');
      expect(usableOcrLanguageTag('zho-Hant'), 'zh-Hant');
      expect(usableOcrLanguageTag('eng'), 'en');
      expect(usableOcrLanguageTag('hin'), 'hi');
      expect(evidencedMangaOcrLanguage(bookLanguage: 'jpn'), 'ja');
    });

    test('normalizes BCP-47 subtag casing and underscores canonically', () {
      expect(usableOcrLanguageTag('HI'), 'hi');
      expect(usableOcrLanguageTag(' hi_IN '), 'hi-IN');
      expect(usableOcrLanguageTag('hi-in'), 'hi-IN');
      expect(usableOcrLanguageTag('ZH-Hans'), 'zh-Hans');
      expect(usableOcrLanguageTag('zh_hans'), 'zh-Hans');
      expect(usableOcrLanguageTag('zh-hant-tw'), 'zh-Hant-TW');
      expect(usableOcrLanguageTag('ja_jp'), 'ja-JP');
    });
  });

  group('evidencedMangaOcrLanguage', () {
    test('no evidence is null; only the recognizer falls back to ja', () {
      expect(evidencedMangaOcrLanguage(), isNull);
      final String? undetermined = evidencedMangaOcrLanguage(
        explicitOcrLanguage: '',
        bookLanguage: 'und',
      );
      expect(undetermined, isNull);
      expect(mangaOcrRecognitionLanguage(undetermined), 'ja');
      expect(mangaOcrRecognitionLanguage('hi-IN'), 'hi-IN');
    });

    test('an explicit or book ja is evidence, unlike the fallback', () {
      expect(evidencedMangaOcrLanguage(explicitOcrLanguage: 'ja'), 'ja');
      expect(evidencedMangaOcrLanguage(bookLanguage: 'ja'), 'ja');
    });

    test('uses the book language when manga OCR language is unset', () {
      expect(
        evidencedMangaOcrLanguage(
          explicitOcrLanguage: '',
          bookLanguage: 'hi-IN',
        ),
        'hi-IN',
      );
    });

    test('respects explicit user override above book language', () {
      expect(
        evidencedMangaOcrLanguage(
          explicitOcrLanguage: 'en',
          bookLanguage: 'hi',
        ),
        'en',
      );
      expect(
        evidencedMangaOcrLanguage(
          explicitOcrLanguage: 'ja',
          bookLanguage: 'hi',
        ),
        'ja',
      );
    });
  });
}
