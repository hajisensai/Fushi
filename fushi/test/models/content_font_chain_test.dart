import 'dart:ui' show FontWeight;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/cjk_font_families.dart';
import 'package:fushi/src/models/content_font_chain.dart';

/// 断言 [chain] 里 [first] 出现在 [second] 之前（两者都必须存在）。
///
/// 字体链的正确性几乎全在**顺序**上：链首决定拉丁归谁管，繁简谁在前决定
/// 「门/門」怎么显示。只断言「包含」的测试对调换顺序的回归是瞎的。
void expectOrdered(List<String> chain, String first, String second) {
  final int a = chain.indexOf(first);
  final int b = chain.indexOf(second);
  expect(a, isNonNegative, reason: '$first 不在链里: $chain');
  expect(b, isNonNegative, reason: '$second 不在链里: $chain');
  expect(a, lessThan(b), reason: '$first 应排在 $second 之前: $chain');
}

void main() {
  group('cjkScriptForLanguageTag', () {
    test('识别常见写法与大小写/分隔符变体', () {
      expect(cjkScriptForLanguageTag('ja'), CjkScript.japanese);
      expect(cjkScriptForLanguageTag('JA-JP'), CjkScript.japanese);
      expect(cjkScriptForLanguageTag('jpn'), CjkScript.japanese);
      expect(cjkScriptForLanguageTag('ko'), CjkScript.korean);
      // EPUB 的 dc:language 常见 `zh_CN` 这种下划线写法。
      expect(cjkScriptForLanguageTag('zh_CN'), CjkScript.simplifiedChinese);
      expect(cjkScriptForLanguageTag('  ja  '), CjkScript.japanese);
    });

    test('繁简分流：script 子标签优先于地区', () {
      expect(cjkScriptForLanguageTag('zh'), CjkScript.simplifiedChinese);
      expect(cjkScriptForLanguageTag('zh-Hant'), CjkScript.traditionalChinese);
      expect(cjkScriptForLanguageTag('zh-TW'), CjkScript.traditionalChinese);
      expect(cjkScriptForLanguageTag('zh-HK'), CjkScript.traditionalChinese);
      expect(
        cjkScriptForLanguageTag('zh-Hans-TW'),
        CjkScript.simplifiedChinese,
      );
      // 粤语默认繁体，但显式 Hans 要尊重。
      expect(cjkScriptForLanguageTag('yue'), CjkScript.traditionalChinese);
      expect(cjkScriptForLanguageTag('yue-Hans'), CjkScript.simplifiedChinese);
    });

    test('非 CJK 与空值返回 null（调用方据此决定不猜）', () {
      expect(cjkScriptForLanguageTag('en'), isNull);
      expect(cjkScriptForLanguageTag('fr-CA'), isNull);
      expect(cjkScriptForLanguageTag(''), isNull);
      expect(cjkScriptForLanguageTag('   '), isNull);
      expect(cjkScriptForLanguageTag(null), isNull);
    });
  });

  group('contentFontFamilies', () {
    test('语言未知且无自定义字体 → 空链（不接管拉丁排版）', () {
      // 这是整个设计的核心不变式：CSS font-family 列表里第一个含该字形的 face
      // 就胜出，而拉丁字母几乎每个 CJK face 都有。链首放 CJK face = 把西文排版
      // 也交给它。语言真的未知时宁可什么都不写。
      expect(
        contentFontFamilies(
          languageTag: null,
          platform: TargetPlatform.windows,
        ),
        isEmpty,
      );
      expect(
        contentFontFamilies(
          languageTag: 'en',
          platform: TargetPlatform.windows,
        ),
        isEmpty,
      );
    });

    test('fallbackWhenUnknown 打开时给受控顺序，日文优先 Noto Sans 后兜底全宽假名正文版', () {
      final List<String> chain = contentFontFamilies(
        languageTag: null,
        platform: TargetPlatform.windows,
        fallbackWhenUnknown: true,
      );
      expect(chain, isNotEmpty);
      // Windows 日文内容链优先 Noto Sans JP，未安装时兜底全宽假名 Yu Gothic。
      expect(chain.take(3), <String>[
        'Noto Sans CJK JP',
        'Noto Sans JP',
        'Yu Gothic',
      ]);
      expectOrdered(chain, 'Yu Gothic', 'Yu Gothic UI');
      // 日文家族必须完整排在中文家族之前，否则「无信息时」又回到中文字形。
      expectOrdered(chain, 'Yu Gothic', 'Noto Sans CJK SC');
      expectOrdered(chain, 'Noto Sans CJK SC', 'Microsoft YaHei');
      // 中文内容链同样首选 Noto Sans SC，未安装时兜底正文版（全宽弯引号）。
      expectOrdered(chain, 'Microsoft YaHei', 'Microsoft YaHei UI');
    });

    test('已知语言时该语言排在其余 CJK 兜底之前', () {
      final List<String> chain = contentFontFamilies(
        languageTag: 'zh-Hant',
        platform: TargetPlatform.windows,
      );
      // 繁体是内容语言 → 必须压过兜底段里排第一的日文。只断言「包含繁体家族」
      // 会漏掉「繁体被日文挤到后面」这种真回归。
      expect(chain.take(3), <String>[
        'Noto Sans CJK TC',
        'Noto Sans TC',
        'Microsoft JhengHei',
      ]);
      expectOrdered(chain, 'Microsoft JhengHei', 'Microsoft JhengHei UI');
      expectOrdered(chain, 'Microsoft JhengHei', 'Noto Sans CJK JP');
      expectOrdered(chain, 'Microsoft JhengHei', 'Yu Gothic');
      expectOrdered(chain, 'Microsoft JhengHei', 'Microsoft YaHei');
    });

    test('用户自定义字体永远在系统字体之前', () {
      final List<String> chain = contentFontFamilies(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
        customFamilies: <String>['My Font', '  ', 'Second Font'],
      );
      expect(chain.first, 'My Font');
      expectOrdered(chain, 'Second Font', 'Yu Gothic');
      // 空白项被丢弃，不产生空家族名。
      expect(chain.contains(''), isFalse);
    });

    test('自定义字体让「未知语言」也不再返回空链', () {
      final List<String> chain = contentFontFamilies(
        languageTag: null,
        platform: TargetPlatform.windows,
        customFamilies: <String>['My Font'],
      );
      // 用户显式选了字体 = 有主字体 = 追加 CJK 兜底不会伤到拉丁。
      expect(chain.first, 'My Font');
      expect(chain.length, greaterThan(1));
    });

    test('去重且保序（用户手动加了同名系统字体时）', () {
      final List<String> chain = contentFontFamilies(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
        customFamilies: <String>['Meiryo'],
      );
      expect(chain.first, 'Meiryo');
      expect(
        chain.where((String f) => f == 'Meiryo').length,
        1,
        reason: '同一家族名不该在链里出现两次: $chain',
      );
    });

    test('serif 风格给明朝体/宋体，不是黑体', () {
      final List<String> serif = contentFontFamilies(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
        style: CjkFontStyle.serif,
      );
      expect(serif, contains('Yu Mincho'));
      expect(
        serif.contains('Yu Gothic UI'),
        isFalse,
        reason: 'serif 链里混进黑体说明取表取错了: $serif',
      );
    });

    test('按平台取各自存在的家族名', () {
      expect(
        contentFontFamilies(languageTag: 'ja', platform: TargetPlatform.macOS),
        contains('Hiragino Sans'),
      );
      expect(
        contentFontFamilies(
          languageTag: 'ja',
          platform: TargetPlatform.android,
        ),
        contains('Noto Sans CJK JP'),
      );
      // Windows 的家族名不该出现在 Apple 平台的链里。
      expect(
        contentFontFamilies(
          languageTag: 'ja',
          platform: TargetPlatform.macOS,
        ).contains('Yu Gothic UI'),
        isFalse,
      );
    });
  });

  group('BUG-6213 已知非 CJK 内容在 WebView 里钉拉丁 face', () {
    test('Windows：英文 / 法文 / 俄文正文链首是拉丁 face，不含任何 CJK face', () {
      for (final String lang in <String>['en', 'en-US', 'fr', 'ru']) {
        expect(
          contentFontFamilyCss(
            languageTag: lang,
            platform: TargetPlatform.windows,
            style: CjkFontStyle.serif,
          ),
          '"Times New Roman", serif',
          reason: lang,
        );
        expect(
          contentFontFamilyCss(
            languageTag: lang,
            platform: TargetPlatform.windows,
          ),
          '"Segoe UI", sans-serif',
          reason: lang,
        );
      }
    });

    test('用户字体仍在最前，拉丁 face 排在 CJK 兜底之前', () {
      final List<String> chain = contentFontFamilies(
        languageTag: 'en',
        platform: TargetPlatform.windows,
        style: CjkFontStyle.serif,
        customFamilies: <String>['Noto Serif JP'],
        latinFaceForNonCjk: true,
      );
      expect(chain.first, 'Noto Serif JP');
      expect(chain[1], 'Times New Roman');
      expect(chain.indexOf('Yu Mincho'), greaterThan(1));
    });

    test('CJK 语言、语言未知、und 与非 Windows 平台不变', () {
      expect(
        contentFontFamilyCss(
          languageTag: 'ja',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        ),
        isNot(contains('Times New Roman')),
      );
      for (final String? lang in <String?>[null, '', 'und', 'mul']) {
        expect(
          contentFontFamilyCss(
            languageTag: lang,
            platform: TargetPlatform.windows,
            style: CjkFontStyle.serif,
          ),
          isEmpty,
          reason: '$lang',
        );
      }
      for (final TargetPlatform p in <TargetPlatform>[
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        expect(
          contentFontFamilyCss(
            languageTag: 'en',
            platform: p,
            style: CjkFontStyle.serif,
          ),
          isEmpty,
          reason: '$p',
        );
      }
    });

    test('Flutter 侧（contentFontFamilies 默认）不加拉丁 face', () {
      expect(
        contentFontFamilies(
          languageTag: 'en',
          platform: TargetPlatform.windows,
        ),
        isEmpty,
      );
    });

    test('isKnownNonCjkLanguage', () {
      expect(isKnownNonCjkLanguage('en'), isTrue);
      expect(isKnownNonCjkLanguage('fr-CA'), isTrue);
      expect(isKnownNonCjkLanguage('ja'), isFalse);
      expect(isKnownNonCjkLanguage('zh-Hant'), isFalse);
      expect(isKnownNonCjkLanguage('ko'), isFalse);
      expect(isKnownNonCjkLanguage(null), isFalse);
      expect(isKnownNonCjkLanguage(' '), isFalse);
      expect(isKnownNonCjkLanguage('und'), isFalse);
    });
  });

  group('contentFontFamilyCss', () {
    test('空链 → 空串（调用方据此整条声明都不写）', () {
      expect(
        contentFontFamilyCss(
          languageTag: null,
          platform: TargetPlatform.windows,
        ),
        isEmpty,
      );
    });

    test(
      '家族名加引号并以 generic family 收尾；Windows 无衬线 Noto 在前，Yu Gothic 前插 Medium 映射别名',
      () {
        final String css = contentFontFamilyCss(
          languageTag: 'ja',
          platform: TargetPlatform.windows,
        );
        expect(
          css,
          startsWith(
            '"Noto Sans CJK JP", "Noto Sans JP", "$kWindowsJaContentFontAlias", "Yu Gothic"',
          ),
        );
        expect(css, endsWith(', sans-serif'));
        final String serifCss = contentFontFamilyCss(
          languageTag: 'ja',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        );
        expect(serifCss, isNot(contains(kWindowsJaContentFontAlias)));
        expect(serifCss, endsWith(', serif'));
      },
    );

    test('用户显式选择系统 Yu Gothic 时不强行插入 Medium 映射别名', () {
      final String css = contentFontFamilyCss(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
        customFamilies: const <String>['Yu Gothic'],
      );
      expect(css, startsWith('"Yu Gothic",'));
      expect(css, isNot(contains(kWindowsJaContentFontAlias)));
    });

    test('contentFontFaceCss 仅在 Windows 无衬线下产出 Medium/Bold 映射声明', () {
      final String winSans = contentFontFaceCss(
        platform: TargetPlatform.windows,
      );
      expect(winSans, contains('font-family: "$kWindowsJaContentFontAlias"'));
      expect(winSans, contains('local("Yu Gothic Medium")'));
      expect(winSans, contains('local("Yu Gothic Bold")'));
      expect(
        contentFontFaceCss(
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        ),
        isEmpty,
      );
      for (final TargetPlatform p in <TargetPlatform>[
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        expect(contentFontFaceCss(platform: p), isEmpty, reason: '$p');
      }
    });

    test('用户字体名里的引号/反斜杠被转义（CSS 注入防线）', () {
      final String css = contentFontFamilyCss(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
        customFamilies: <String>['Evil", monospace; color: red; x: "'],
      );
      // 未转义的话这里会出现一个提前闭合的引号，把后面的内容变成新声明。
      expect(css, contains(r'\"'));
      expect(css.contains('color: red;'), isTrue, reason: '文本本身仍在，只是被转义进了字符串里');
      expect(
        RegExp(r'(?<!\\)"').allMatches(css).length.isEven,
        isTrue,
        reason: '未转义的引号必须成对，否则说明字符串被提前闭合: $css',
      );
    });
  });

  group('contentUsesThinYuGothic（Flutter 自绘的游ゴシック补偿判定）', () {
    const SystemFontCoverage noNoto = <String, bool>{
      'arial': false,
      'segoe ui': false,
      'klee one': true,
      'yu gothic': true,
      'yu gothic ui': true,
      'meiryo': true,
      'microsoft yahei': true,
    };

    bool thin({
      String? languageTag = 'ja',
      TargetPlatform platform = TargetPlatform.windows,
      SystemFontCoverage? coverage = noNoto,
      List<String> customFamilies = const <String>[],
      List<String> authorFamilies = const <String>[],
      String? ambientFamily,
    }) => contentUsesThinYuGothic(
      languageTag: languageTag,
      platform: platform,
      systemFamilies: contentFontFamilies(
        languageTag: languageTag,
        platform: platform,
        fallbackWhenUnknown: true,
      ),
      coverage: coverage,
      customFamilies: customFamilies,
      authorFamilies: authorFamilies,
      ambientFamily: ambientFamily,
    );

    test('没装 Noto 才算；语言未知走日文优先链，同样算', () {
      expect(thin(), isTrue);
      expect(thin(languageTag: null), isTrue);
      for (final String noto in <String>['noto sans jp', 'noto sans cjk jp']) {
        expect(
          thin(coverage: <String, bool>{...noNoto, noto: true}),
          isFalse,
          reason: noto,
        );
      }
    });

    test('游ゴシック自己没装：不算', () {
      expect(thin(coverage: const <String, bool>{'meiryo': true}), isFalse);
    });

    test('中文 / 韩文内容、非 Windows：不算', () {
      expect(thin(languageTag: 'zh-Hans'), isFalse);
      expect(thin(languageTag: 'zh-TW'), isFalse);
      expect(thin(languageTag: 'ko'), isFalse);
      for (final TargetPlatform p in TargetPlatform.values) {
        if (p == TargetPlatform.windows) continue;
        expect(thin(platform: p), isFalse, reason: '$p');
      }
    });

    test('用户从字体库选了字体：不算（那款字体不能被加粗）', () {
      expect(thin(customFamilies: <String>['My Font']), isFalse);
    });

    test('卡片 CSS 的字体：西文 / 没装的跳过，能画日文的或点名游ゴシック的不算', () {
      expect(thin(authorFamilies: <String>['Arial', 'Osaka']), isTrue);
      expect(thin(authorFamilies: <String>['Arial', 'Klee One']), isFalse);
      expect(thin(authorFamilies: <String>['Yu Gothic']), isFalse);
      expect(thin(authorFamilies: <String>['游ゴシック']), isFalse);
    });

    test('继承来的主字体：平台默认 / 没装的系统族跳过，用户导入的界面字体不算', () {
      expect(thin(ambientFamily: 'Segoe UI'), isTrue);
      expect(thin(ambientFamily: 'Noto Sans CJK SC'), isTrue);
      expect(thin(ambientFamily: 'Microsoft YaHei'), isFalse);
      expect(thin(ambientFamily: 'My UI Font'), isFalse);
    });

    test('已知非 CJK 内容：前面装了的西文字体自己就画完正文，不算', () {
      for (final String lang in <String>['en', 'fr-CA', 'ru']) {
        // 没有别的字体时西文也由游ゴシック画，照旧补偿；没装的点名字体不作数。
        expect(thin(languageTag: lang), isTrue, reason: lang);
        expect(
          thin(languageTag: lang, authorFamilies: <String>['Osaka']),
          isTrue,
          reason: lang,
        );
        expect(
          thin(languageTag: lang, authorFamilies: <String>['Osaka', 'Arial']),
          isFalse,
          reason: lang,
        );
        expect(
          thin(languageTag: lang, ambientFamily: 'Segoe UI'),
          isFalse,
          reason: lang,
        );
      }
      // 语言未知时仍按日文内容判。
      for (final String? lang in <String?>[null, 'und']) {
        expect(
          thin(languageTag: lang, authorFamilies: <String>['Arial']),
          isTrue,
          reason: '$lang',
        );
      }
    });

    test('清单未知：只在前面只剩 Noto 日语族时算', () {
      expect(thin(coverage: null), isTrue);
      expect(thin(coverage: null, authorFamilies: <String>['Arial']), isFalse);
      expect(thin(coverage: null, ambientFamily: 'Segoe UI'), isFalse);
    });

    test('只把常规字重提到 Medium', () {
      for (final FontWeight w in FontWeight.values) {
        expect(
          contentTextWeight(w, thinYuGothic: true),
          w == FontWeight.w400 ? FontWeight.w500 : w,
        );
        expect(contentTextWeight(w, thinYuGothic: false), w);
      }
    });
  });

  group('天城文 / 印地语（hi）五平台字体链', () {
    test('isDevanagariLanguageTag 识别 hi/hin/Deva 并排除 hi-Latn', () {
      expect(isDevanagariLanguageTag('hi'), isTrue);
      expect(isDevanagariLanguageTag('hi-IN'), isTrue);
      expect(isDevanagariLanguageTag('HI_IN'), isTrue);
      expect(isDevanagariLanguageTag('hin'), isTrue);
      expect(isDevanagariLanguageTag('hi-Deva'), isTrue);
      expect(isDevanagariLanguageTag('sa-Deva'), isTrue);
      expect(isDevanagariLanguageTag('hi-IN-x-test'), isTrue);
      expect(isDevanagariLanguageTag('hi-Deva-x-test'), isTrue);

      expect(isDevanagariLanguageTag('hi-Latn'), isFalse);
      expect(isDevanagariLanguageTag('en-x-deva'), isFalse);
      expect(isDevanagariLanguageTag('en-u-ca-deva'), isFalse);
      expect(isDevanagariLanguageTag('en'), isFalse);
      expect(isDevanagariLanguageTag('ja'), isFalse);
      expect(isDevanagariLanguageTag(''), isFalse);
      expect(isDevanagariLanguageTag(null), isFalse);
      // 天城文不并入 CjkScript（保护 CJK 专属消费方）。
      expect(cjkScriptForLanguageTag('hi'), isNull);
    });

    test('五平台 sans / serif 返回原生天城文字体链，且不混入 CJK 或 Windows 拉丁字体', () {
      expect(
        contentFontFamilies(
          languageTag: 'hi',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.sansSerif,
        ),
        <String>['Nirmala UI', 'Kokila', 'Aparajita'],
      );
      expect(
        contentFontFamilies(
          languageTag: 'hi',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        ),
        <String>['Kokila', 'Aparajita', 'Nirmala UI'],
      );
      for (final TargetPlatform apple in <TargetPlatform>[
        TargetPlatform.macOS,
        TargetPlatform.iOS,
      ]) {
        expect(
          contentFontFamilies(
            languageTag: 'hi-IN',
            platform: apple,
            style: CjkFontStyle.sansSerif,
          ),
          <String>[
            'Kohinoor Devanagari',
            'Devanagari Sangam MN',
            'Devanagari MT',
          ],
          reason: '$apple sans',
        );
        expect(
          contentFontFamilies(
            languageTag: 'hi-IN',
            platform: apple,
            style: CjkFontStyle.serif,
          ),
          <String>[
            'Devanagari MT',
            'Kohinoor Devanagari',
            'Devanagari Sangam MN',
          ],
          reason: '$apple serif',
        );
      }
      for (final TargetPlatform noto in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        expect(
          contentFontFamilies(
            languageTag: 'hi',
            platform: noto,
            style: CjkFontStyle.sansSerif,
          ),
          <String>['Noto Sans Devanagari', 'Noto Serif Devanagari'],
          reason: '$noto sans',
        );
        expect(
          contentFontFamilies(
            languageTag: 'hi',
            platform: noto,
            style: CjkFontStyle.serif,
          ),
          <String>['Noto Serif Devanagari', 'Noto Sans Devanagari'],
          reason: '$noto serif',
        );
      }

      // Windows CSS 形态不把 Segoe UI / Times New Roman 塞到天城文前面。
      expect(
        contentFontFamilyCss(
          languageTag: 'hi',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.sansSerif,
        ),
        '"Nirmala UI", "Kokila", "Aparajita", sans-serif',
      );
      expect(
        contentFontFamilyCss(
          languageTag: 'hi',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        ),
        '"Kokila", "Aparajita", "Nirmala UI", serif',
      );
      // hi-Latn（罗马化印地语）仍按拉丁内容处理。
      expect(
        contentFontFamilyCss(
          languageTag: 'hi-Latn',
          platform: TargetPlatform.windows,
          style: CjkFontStyle.serif,
        ),
        '"Times New Roman", serif',
      );
    });

    test('自定义字体居首去重；fallbackWhenUnknown 时天城文排在 CJK 兜底之前', () {
      final List<String> custom = contentFontFamilies(
        languageTag: 'hi',
        platform: TargetPlatform.windows,
        customFamilies: const <String>['Tiro Devanagari Hindi', 'Nirmala UI'],
      );
      expect(custom, <String>[
        'Tiro Devanagari Hindi',
        'Nirmala UI',
        'Kokila',
        'Aparajita',
      ]);

      final List<String> withFallback = contentFontFamilies(
        languageTag: 'hi',
        platform: TargetPlatform.windows,
        fallbackWhenUnknown: true,
      );
      expectOrdered(withFallback, 'Nirmala UI', 'Yu Gothic UI');
      expectOrdered(withFallback, 'Aparajita', 'Yu Gothic UI');
    });
  });
}
