import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/models/content_font_chain.dart' show htmlLanguageTag;
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// BUG-6413：渲染正文的 WebView 文档必须带**生效的** `lang`。
///
/// 章节一律当 text/html 下发，HTML 解析器不认 `xml:lang`；本仓生成的字幕书 / 有声书
/// EPUB 与大量真书只写 `xml:lang`，阅读器又从不把本书的内容语言标进文档。语言未知时字体链
/// 兜不住的字形由系统区域的 CJK 回退字体画——中文系统上的日文书出中文字形（用户实报）。
void main() {
  group('htmlLanguageTag', () {
    test('BCP 47 原样、下划线写法改成连字符', () {
      expect(htmlLanguageTag('ja'), 'ja');
      expect(htmlLanguageTag(' zh-Hant-TW '), 'zh-Hant-TW');
      expect(htmlLanguageTag('zh_TW'), 'zh-TW');
    });

    test('未知或不像语言标签的值不标', () {
      for (final String? raw in <String?>[
        null,
        '',
        '  ',
        'und',
        'j',
        '12',
        'ja"><script>',
        'ja jp',
      ]) {
        expect(htmlLanguageTag(raw), isNull, reason: '$raw');
      }
    });
  });

  group('阅读器章节（buildChapterHtml）', () {
    String serve(String chapter, String? contentLanguage) => utf8.decode(
      ReaderResourceSanitizer.buildChapterHtml(
        Uint8List.fromList(utf8.encode(chapter)),
        mergedImagesHtml: '',
        headStart: '',
        headEnd: '',
        contentLanguage: contentLanguage,
      ).bytes,
    );

    test('只写 xml:lang 的章节（生成的字幕书 / 有声书形态）补上同值的 lang，书的声明优先', () {
      final String html = serve(
        '<?xml version="1.0" encoding="utf-8"?>\n'
            '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja">'
            '<head><title>c</title></head><body><p>今日は</p></body></html>',
        'zh',
      );
      expect(html, contains('<html lang="ja" xmlns='));
      expect(html, isNot(contains('lang="zh"')));
    });

    test('书没声明语言：标上本书的内容语言（归一后）', () {
      const String chapter =
          '<html><head></head><body><p xml:lang="en">a</p></body></html>';
      final String html = serve(chapter, 'zh_TW');
      expect(html, contains('<html lang="zh-TW">'));
      // 后代的 xml:lang 照样生效。
      expect(html, contains('<p lang="en" xml:lang="en">'));
    });

    test('内容语言未知：不猜', () {
      final String html = serve('<html><body><p>a</p></body></html>', null);
      expect(html, contains('<html>'));
      expect(html, isNot(contains('lang=')));
    });
  });

  test('歌词视图文档的 lang 跟本书内容语言走（原先写死 ja）', () {
    final AudioCue cue = AudioCue()
      ..id = 1
      ..bookKey = 'book'
      ..chapterHref = 'chapter'
      ..sentenceIndex = 0
      ..textFragmentId = ''
      ..text = '行'
      ..startMs = 0
      ..endMs = 900
      ..audioFileIndex = 0;
    String doc(String? contentLanguage) => LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[cue],
      currentIndex: 0,
      backgroundColor: 'transparent',
      textColor: '#888888',
      accentColor: '#3366cc',
      fontSize: 24,
      vertical: false,
      contentLanguage: contentLanguage,
    );
    expect(doc('zh-Hans'), contains('<html lang="zh-Hans">'));
    expect(doc('ja'), contains('<html lang="ja">'));
    expect(doc(null), contains('<html>'));
    expect(doc(null), isNot(contains('lang="ja"')));
  });

  test('片段分享图文档的 lang 跟本书内容语言走（原先写死 ja）', () {
    String doc(String? contentLanguage) => buildAudiobookClipHtml(
      segments: const <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(text: '文字'),
      ],
      layout: computeClipTextLayout(
        textLength: 2,
        baseFontSize: 22,
        vertical: true,
        lineHeight: 1.6,
        background: const Color(0xFFFFFFFF),
        foreground: const Color(0xFF000000),
        highlight: const Color(0x66FFCC00),
        contentLanguage: contentLanguage,
      ),
    );
    expect(doc('zh'), contains('<html lang="zh">'));
    expect(doc(null), contains('<html>'));
    expect(doc(null), isNot(contains(r'$HTMLLANG')));
  });
}
