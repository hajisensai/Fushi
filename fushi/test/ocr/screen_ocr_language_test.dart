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

  group('resolveMangaOcrLanguage', () {
    test('falls back to ja when nothing is configured', () {
      expect(resolveMangaOcrLanguage(defaultContentLanguage: ''), 'ja');
    });

    test('follows defaultContentLanguage when manga OCR language is unset', () {
      expect(resolveMangaOcrLanguage(defaultContentLanguage: 'hi'), 'hi');
      expect(
        resolveMangaOcrLanguage(
          explicitOcrLanguage: '',
          bookLanguage: 'und',
          defaultContentLanguage: 'hi',
        ),
        'hi',
      );
    });

    test('prefers book language over defaultContentLanguage', () {
      expect(
        resolveMangaOcrLanguage(
          explicitOcrLanguage: '',
          bookLanguage: 'hi-IN',
          defaultContentLanguage: 'ja',
        ),
        'hi-IN',
      );
    });

    test('respects explicit user override above book and default language', () {
      expect(
        resolveMangaOcrLanguage(
          explicitOcrLanguage: 'en',
          bookLanguage: 'hi',
          defaultContentLanguage: 'hi',
        ),
        'en',
      );
      expect(
        resolveMangaOcrLanguage(
          explicitOcrLanguage: 'ja',
          bookLanguage: 'hi',
          defaultContentLanguage: 'hi',
        ),
        'ja',
      );
    });
  });
}
