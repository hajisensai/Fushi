import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/reader/vertical_glyph_features.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-6391：Linux 的 WPE WebKit 竖排不自动开 `vert`，标点 / 长音符 / 破折号全画横排形。
/// 每个竖排 WebView 画面在 Linux 上都必须显式写 `'vert' 1`，其它平台与横排一个字节不变。
void main() {
  const String vert = "font-feature-settings: 'vert' 1";

  Future<T> onPlatform<T>(
    TargetPlatform platform,
    Future<T> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      return await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<String> readerCss({
    required String writingMode,
    required String viewMode,
    bool vpal = false,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode(writingMode);
    await settings.setViewMode(ReaderViewMode.fromStored(viewMode));
    await settings.setEnableFontVPAL(vpal);
    return ReaderContentStyles.css(settings: settings);
  }

  group('正文 CSS', () {
    for (final String viewMode in <String>['paginated', 'continuous', 'vn']) {
      test('Linux 竖排 $viewMode：body 显式开 vert', () async {
        final String css = await onPlatform(
          TargetPlatform.linux,
          () => readerCss(writingMode: 'vertical-rl', viewMode: viewMode),
        );
        expect(css, contains('$vert !important;'));
      });

      test('Linux 竖排 $viewMode + 比例字距：只发 vert，不与 vpal 叠加', () async {
        final String css = await onPlatform(
          TargetPlatform.linux,
          () => readerCss(
            writingMode: 'vertical-rl',
            viewMode: viewMode,
            vpal: true,
          ),
        );
        expect(css, contains('$vert !important;'));
        expect(css, isNot(contains("'vpal'")));
      });

      test('Linux 横排 $viewMode：不写', () async {
        final String css = await onPlatform(
          TargetPlatform.linux,
          () => readerCss(writingMode: 'horizontal-tb', viewMode: viewMode),
        );
        expect(css, isNot(contains('font-feature-settings')));
      });

      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        test('${platform.name} 竖排 $viewMode：引擎自己开，只有 vpal 设置会写', () async {
          final (String off, String on) = await onPlatform(
            platform,
            () async => (
              await readerCss(writingMode: 'vertical-rl', viewMode: viewMode),
              await readerCss(
                writingMode: 'vertical-rl',
                viewMode: viewMode,
                vpal: true,
              ),
            ),
          );
          expect(off, isNot(contains('font-feature-settings')));
          expect(on, contains("font-feature-settings: 'vpal' 1 !important;"));
        });
      }
    }
  });

  group('歌词', () {
    String lyrics(TargetPlatform platform, {required bool vertical}) =>
        LyricsModeHtml.generate(
          documentId: 1,
          cues: const <Never>[],
          currentIndex: 0,
          backgroundColor: 'transparent',
          textColor: '#888888',
          accentColor: '#3366cc',
          fontSize: 24,
          vertical: vertical,
          platform: platform,
        );

    // 文档里内嵌的选区脚本注释提到过这个属性名，所以认整条声明而不是属性名。
    test('只有 Linux 竖排写 vert', () {
      expect(lyrics(TargetPlatform.linux, vertical: true), contains('$vert;'));
      expect(
        lyrics(TargetPlatform.linux, vertical: false),
        isNot(contains(vert)),
      );
      expect(
        lyrics(TargetPlatform.android, vertical: true),
        isNot(contains(vert)),
      );
    });
  });

  group('片段导出画面', () {
    Future<String> clip(TargetPlatform platform, {required bool vertical}) =>
        onPlatform(
          platform,
          () async => buildAudiobookClipHtml(
            segments: const <AudiobookClipTextSegment>[
              AudiobookClipTextSegment(text: '「コート」、。'),
            ],
            layout: AudiobookClipTextLayout(
              width: 1080,
              height: 1920,
              vertical: vertical,
              fontSize: 40,
              lineHeight: 1.6,
              padding: 32,
              background: const Color(0xFF101010),
              foreground: const Color(0xFFF0F0F0),
              highlight: const Color(0xFFFF0000),
            ),
          ),
        );

    test('只有 Linux 竖排写 vert，占位符不残留', () async {
      final String linux = await clip(TargetPlatform.linux, vertical: true);
      expect(linux, contains('$vert;'));
      for (final String html in <String>[
        linux,
        await clip(TargetPlatform.linux, vertical: false),
        await clip(TargetPlatform.windows, vertical: true),
      ]) {
        expect(html, isNot(contains(r'$VERTICALFEATURES')));
        if (!identical(html, linux)) {
          expect(html, isNot(contains('font-feature-settings')));
        }
      }
    });
  });

  test('词典翻阅竖排：把特性交给 popup.js，横排不带', () async {
    Future<Object?> features(TargetPlatform platform, bool vertical) =>
        onPlatform(
          platform,
          () async => DictionaryArticlePresentation(
            dictionary: 'D',
            vertical: vertical,
          ).toJson()['verticalFeatures'],
        );
    expect(await features(TargetPlatform.linux, true), "'vert' 1");
    expect(await features(TargetPlatform.linux, false), isNull);
    expect(await features(TargetPlatform.windows, true), '');
  });

  group('书内样式表里的横排块', () {
    String linux(String css) => VerticalGlyphFeatures.resetInHorizontalBlocks(
      css,
      platform: TargetPlatform.linux,
    );

    test('横排声明后补复位，不带 !important（盖不过阅读器 body）', () {
      expect(
        linux('.yoko{writing-mode:horizontal-tb}'),
        '.yoko{writing-mode:horizontal-tb;font-feature-settings:normal}',
      );
      expect(
        linux('.y { -webkit-writing-mode : horizontal-tb !important; }'),
        '.y { -webkit-writing-mode : horizontal-tb !important;'
        'font-feature-settings:normal; }',
      );
    });

    test('@supports 括号里的条件不动，声明后跟注释照样补', () {
      for (final String css in <String>[
        '@supports (writing-mode: horizontal-tb) {.y{color:red}}',
        '@supports (writing-mode: horizontal-tb !important ) {.y{color:red}}',
      ]) {
        expect(linux(css), css);
      }
      expect(
        linux('.y{writing-mode:horizontal-tb /* 横 */;color:red}'),
        '.y{writing-mode:horizontal-tb;font-feature-settings:normal'
        ' /* 横 */;color:red}',
      );
    });

    test('阅读器下发书内 CSS 的后台入口接了复位，只在 Linux', () async {
      final Directory dir = Directory.systemTemp.createTempSync('fushi_vert_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File file = File('${dir.path}/s.css')
        ..writeAsStringSync('.y{writing-mode:horizontal-tb}');
      Future<String> served(TargetPlatform platform) => onPlatform(
        platform,
        () async => utf8.decode(
          await ReaderResourceSanitizer.sanitizeCssFileOffUi(file.path),
        ),
      );
      expect(
        await served(TargetPlatform.linux),
        contains('horizontal-tb;font-feature-settings:normal'),
      );
      expect(
        await served(TargetPlatform.windows),
        isNot(contains('font-feature-settings')),
      );
    });

    test('竖排声明、别的前缀与其它平台不动', () {
      for (final String css in <String>[
        '.t{writing-mode:vertical-rl}',
        '.x{-foo-writing-mode:horizontal-tb}',
      ]) {
        expect(linux(css), css);
      }
      final Uint8List bytes = utf8.encode('.y{writing-mode:horizontal-tb}');
      expect(
        VerticalGlyphFeatures.resetInHorizontalBlocksBytes(
          bytes,
          platform: TargetPlatform.android,
        ),
        same(bytes),
      );
      expect(
        utf8.decode(
          VerticalGlyphFeatures.resetInHorizontalBlocksBytes(
            utf8.encode('/* 横 */.y{writing-mode:horizontal-tb}'),
            platform: TargetPlatform.linux,
          ),
        ),
        '/* 横 */.y{writing-mode:horizontal-tb;font-feature-settings:normal}',
      );
    });
  });
}
