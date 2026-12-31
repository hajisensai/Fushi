import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_vertical_quote_font.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// 中文竖排的弯引号 “ ” 画成直角引号：只在中文 + 竖排 + 开关打开时注入引号字体，正文
/// 字符不改。真 Chrome 的像素断言见 `vertical_punctuation_render_test.dart`。
void main() {
  Future<String> css({
    required String? language,
    String writingMode = 'vertical-rl',
    String viewMode = 'paginated',
    bool? enabled,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode(writingMode);
    await settings.setViewMode(ReaderViewMode.fromStored(viewMode));
    if (enabled != null) await settings.setVerticalCornerQuotes(enabled);
    return ReaderContentStyles.css(
      settings: settings,
      contentLanguage: language,
      fontFaces: '@font-face { font-family: "UserFont"; }',
      fontFamily: '"UserFont"',
    );
  }

  void expectNone(String output) {
    for (final ReaderVerticalQuoteFont font in ReaderVerticalQuoteFont.values) {
      expect(output, isNot(contains(font.family)));
      expect(output, isNot(contains(font.urlPath)));
    }
  }

  group('正文 CSS', () {
    for (final String viewMode in <String>['paginated', 'continuous', 'vn']) {
      test('繁体竖排 $viewMode：默认用「」，排在用户字体之前', () async {
        final String output = await css(
          language: 'zh-Hant-TW',
          viewMode: viewMode,
        );
        const ReaderVerticalQuoteFont font = ReaderVerticalQuoteFont.corner;
        expect(output, contains(font.fontFace));
        expect(output, contains('font-family: "${font.family}", "UserFont"'));
        expect(output, isNot(contains(ReaderVerticalQuoteFont.white.family)));
      });
    }

    // 只标语言、没写繁简的书：简转繁电子书大多如此，按「」画。
    for (final String language in <String>['zh', 'zho', 'cmn', 'ZH', 'yue']) {
      for (final String viewMode in <String>['paginated', 'continuous', 'vn']) {
        test('只标 $language 竖排 $viewMode：用「」，不当成简体', () async {
          final String output = await css(
            language: language,
            viewMode: viewMode,
          );
          expect(output, contains(ReaderVerticalQuoteFont.corner.fontFace));
          expect(output, isNot(contains(ReaderVerticalQuoteFont.white.family)));
        });
      }
    }

    test('写明繁简的标签按写明的来', () {
      ReaderVerticalQuoteFont? fontFor(String language) =>
          ReaderVerticalQuoteFont.resolve(
            enabled: true,
            vertical: true,
            contentLanguage: language,
            platform: TargetPlatform.windows,
          );
      for (final String language in <String>['zh-Hans', 'zh_CN', 'cmn-Hans']) {
        expect(fontFor(language), ReaderVerticalQuoteFont.white);
      }
      for (final String language in <String>['zh-Hant', 'zh-TW', 'zh_HK']) {
        expect(fontFor(language), ReaderVerticalQuoteFont.corner);
      }
    });

    test('简体竖排：用『』', () async {
      final String output = await css(language: 'zh-CN');
      expect(output, contains(ReaderVerticalQuoteFont.white.fontFace));
      expect(
        output,
        contains('"${ReaderVerticalQuoteFont.white.family}", "UserFont"'),
      );
      expect(output, isNot(contains(ReaderVerticalQuoteFont.corner.family)));
    });

    for (final String? language in <String?>['ja', 'ko', 'en', null]) {
      test('竖排 ${language ?? '语言未知'}：不注入', () async {
        expectNone(await css(language: language));
      });
    }

    test('横排不注入', () async {
      expectNone(await css(language: 'zh-Hant', writingMode: 'horizontal-tb'));
    });

    test('开关关掉不注入', () async {
      expectNone(await css(language: 'zh-Hant', enabled: false));
    });

    test('Linux 不注入（强制 vert 会让旋转过的引号转两遍）', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        expectNone(await css(language: 'zh-Hant'));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('只覆盖 “ ”：单引号与英文撇号同码位，不能换', () {
      for (final ReaderVerticalQuoteFont font
          in ReaderVerticalQuoteFont.values) {
        expect(font.fontFace, contains('unicode-range: U+201C-201D;'));
      }
    });
  });

  group('歌词竖排与正文同一判据', () {
    String lyrics({
      bool vertical = true,
      bool enabled = true,
      String language = 'zh-Hant',
    }) => LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[
        AudioCue()
          ..id = 1
          ..bookKey = 'book'
          ..chapterHref = 'chapter'
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = '“二哥，開門嘍。”'
          ..startMs = 0
          ..endMs = 900
          ..audioFileIndex = 0,
      ],
      currentIndex: 0,
      backgroundColor: 'transparent',
      textColor: '#888888',
      accentColor: '#3366cc',
      fontSize: 24,
      vertical: vertical,
      contentLanguage: language,
      verticalCornerQuotes: enabled,
    );

    test('注入字体、正文字符不改', () {
      final String html = lyrics();
      const ReaderVerticalQuoteFont font = ReaderVerticalQuoteFont.corner;
      expect(html, contains(font.fontFace));
      expect(html, contains('body { font-family: "${font.family}", '));
      expect(html, contains('“二哥，開門嘍。”'));
    });

    test('只标 zh 用「」，写明简体用『』', () {
      expect(
        lyrics(language: 'zh'),
        contains(ReaderVerticalQuoteFont.corner.fontFace),
      );
      expect(
        lyrics(language: 'zh-CN'),
        contains(ReaderVerticalQuoteFont.white.fontFace),
      );
    });

    test('横排、开关关掉、日文都不注入', () {
      expectNone(lyrics(vertical: false));
      expectNone(lyrics(enabled: false));
      expectNone(lyrics(language: 'ja'));
    });
  });

  group('随包资产', () {
    for (final ReaderVerticalQuoteFont font in ReaderVerticalQuoteFont.values) {
      test('${font.name}：WOFF2、体积小、许可已登记、路径能解析', () {
        final List<int> bytes = File(font.assetKey).readAsBytesSync();
        expect(String.fromCharCodes(bytes.take(4)), 'wOF2');
        expect(bytes.length, lessThan(4 * 1024));
        expect(
          File('assets/licenses/noto-serif-jp.txt').readAsStringSync(),
          contains(font.assetKey.split('/').last),
        );
        expect(ReaderVerticalQuoteFont.forUrlPath(font.urlPath), font);
      });
    }

    test('阅读器拦截器下发这些路径，别的路径不认', () {
      expect(ReaderVerticalQuoteFont.forUrlPath('/fushi-assets/x'), isNull);
      expect(
        File(
          'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        ).readAsStringSync(),
        contains('ReaderVerticalQuoteFont.forUrlPath(path)?.assetKey'),
      );
    });
  });
}
