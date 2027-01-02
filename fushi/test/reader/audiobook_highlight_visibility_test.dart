@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/audio_highlight_style.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

/// Issue #6279：听书时背景 / 字色四种组合在分页、连续滚动、视觉小说三种模式都看得出
/// 当前句，书自带文字颜色（高特异性 !important、内联 style、链接、<ruby>/<rb>、深色
/// author_styles.js）与热切换（直换 CSS / reanchor、Range / Wrapper / .fushi-active）
/// 同样生效。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  const String paragraph =
      '第一句带作者重要类颜色<span class="inner-imp">内部重要字</span>'
      '与<span class="author-span-imp">外包重要字</span>'
      '和<span class="inline-green" style="color:#007700">内联绿字</span>'
      '及<span class="inline-imp" style="color:#112233 !important">内联重要</span>'
      '与<a href="#fn">脚注</a>还有<ruby><rb style="color:#000">漢字</rb><rt>かんじ</rt></ruby>。';

  const String cueText = '第一句带作者重要类颜色内部重要字与外包重要字和内联绿字及内联重要与脚注还有漢字';
  const int customRedArgb = 0xFFD32F2F;
  const String lookupWhite = 'rgb(255, 255, 255)';

  double contrastRatio(Color a, Color b) {
    final double la = a.computeLuminance();
    final double lb = b.computeLuminance();
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  String rgbaCss(Color c) =>
      'rgba(${(c.r * 255).round()},${(c.g * 255).round()},${(c.b * 255).round()},${c.a.toStringAsFixed(2)})';

  String rgbCss(Color c) =>
      'rgb(${(c.r * 255).round()}, ${(c.g * 255).round()}, ${(c.b * 255).round()})';

  String hexCss(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  // M3E 跟随主题（亮/暗，tertiaryContainer tone 86 / 30 叠纸）与全部手调纸色预设
  // （kReaderPaperPresets 同值）。
  const List<({String name, Color bg, Color fg, Color highlight, Color link})>
  themes = <({String name, Color bg, Color fg, Color highlight, Color link})>[
    (
      name: 'm3e-light',
      bg: Color(0xFFF6FAFD),
      fg: Color(0xFF1B2023),
      highlight: Color(0xA6D4E3FF),
      link: Color(0xFF006A6A),
    ),
    (
      name: 'm3e-dark',
      bg: Color(0xFF0F1417),
      fg: Color(0xFFDFE3E7),
      highlight: Color(0x99344862),
      link: Color(0xFF80D5D4),
    ),
    (
      name: 'ecru-theme',
      bg: Color(0xFFF7F6EB),
      fg: Color(0xDE000000),
      highlight: Color(0x66A8C68C),
      link: Color(0xFF7A6232),
    ),
    (
      name: 'water-theme',
      bg: Color(0xFFDFECF4),
      fg: Color(0xDE000000),
      highlight: Color(0x6664B4DC),
      link: Color(0xFF3A5FAD),
    ),
    (
      name: 'eyecare-theme',
      bg: Color(0xFFC7EDCC),
      fg: Color(0xDE000000),
      highlight: Color(0x66A0C878),
      link: Color(0xFF4C7A3E),
    ),
    (
      name: 'gray-theme',
      bg: Color(0xFF23272A),
      fg: Color(0xDEFFFFFF),
      highlight: Color(0x595096C8),
      link: Color(0xFF6FA8DC),
    ),
    (
      name: 'dark-theme',
      bg: Color(0xFF121212),
      fg: Color(0x99FFFFFF),
      highlight: Color(0x594682B4),
      link: Color(0xFF7AACDF),
    ),
    (
      name: 'black-theme',
      bg: Color(0xFF000000),
      fg: Color(0xDEFFFFFF),
      highlight: Color(0x663C78AA),
      link: Color(0xFF5B9BD5),
    ),
  ];

  test(
    '关底色默认字色在 M3E 深浅主题与全部预设纸色下与纸色对比度均 ≥ 4.5:1，且 ::highlight 写字面量色',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();

      for (final ({
            String name,
            Color bg,
            Color fg,
            Color highlight,
            Color link,
          })
          theme
          in themes) {
        final AudioHighlightStyle style = resolveAudioHighlightStyle(
          highlight: theme.highlight,
          showBackground: false,
          customTextColor: 0,
          pageBackground: theme.bg,
          fallbackAccent: theme.link,
        );
        expect(style.background.a, 0, reason: '${theme.name}: 底色应透明');
        expect(style.text, isNotNull, reason: '${theme.name}: 关底色必须产出字色');
        final double ratio = contrastRatio(style.text!, theme.bg);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason:
              '${theme.name}: 关底色退回字色 ${style.text} 落在纸色 ${theme.bg} 上对比度仅 '
              '${ratio.toStringAsFixed(2)} (< 4.5)，几乎看不清',
        );
      }

      // ::highlight(fushi-sentence-audio) 在 WebKit 上不能依赖 :root var() 继承，
      // 换字色时必须直接写字面量颜色。
      final String css = ReaderContentStyles.css(
        settings: settings,
        sentenceAudioHighlightColor: 'rgba(0,0,0,0.00)',
        sentenceAudioTextColor: 'rgba(211,47,47,1.00)',
      );
      final RegExpMatch? hlRule = RegExp(
        r'::highlight\(fushi-sentence-audio\)\s*\{([^{}]*)\}',
      ).firstMatch(css);
      expect(hlRule, isNotNull);
      expect(hlRule!.group(1), contains('color: rgba(211,47,47,1.00);'));
      expect(hlRule.group(1), isNot(contains('var(--')));
    },
  );

  test(
    '真 Chrome：四组合 × 三模式（分页/滚动/VN）× 书自带字色 × 热切换（sasayaki Wrap/Range 与 .fushi-active）',
    () async {
      final String nodeExe = runtime.requireNode();
      final List<Map<String, Object?>> cases = <Map<String, Object?>>[];

      final ({String name, Color bg, Color fg, Color highlight, Color link})
      lightTheme = themes[0];
      final ({String name, Color bg, Color fg, Color highlight, Color link})
      darkTheme = themes[1];

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');

      for (final ReaderViewMode mode in ReaderViewMode.values) {
        await settings.setViewMode(mode);

        for (final ({
              String tag,
              ({String name, Color bg, Color fg, Color highlight, Color link})
              theme,
              bool forceRange,
            })
            variant
            in <
              ({
                String tag,
                ({String name, Color bg, Color fg, Color highlight, Color link})
                theme,
                bool forceRange,
              })
            >[
              (tag: 'light-default', theme: lightTheme, forceRange: false),
              (tag: 'dark-range', theme: darkTheme, forceRange: true),
            ]) {
          final t = variant.theme;

          String buildCss({
            required bool showBackground,
            required int customTextColor,
          }) {
            final AudioHighlightStyle style = resolveAudioHighlightStyle(
              highlight: t.highlight,
              showBackground: showBackground,
              customTextColor: customTextColor,
              pageBackground: t.bg,
              fallbackAccent: t.link,
            );
            return ReaderContentStyles.css(
              settings: settings,
              themeOverride: 'system-theme',
              customBg: hexCss(t.bg),
              customFg: rgbaCss(t.fg),
              selectionColor: 'rgb(20, 20, 20)',
              selectionTextColor: lookupWhite,
              sentenceAudioHighlightColor: rgbaCss(style.background),
              sentenceAudioTextColor: style.text == null
                  ? null
                  : rgbaCss(style.text!),
              linkColor: rgbaCss(t.link),
              rubyColor: rgbaCss(t.fg.withValues(alpha: 0.65)),
            );
          }

          final AudioHighlightStyle fallbackStyle = resolveAudioHighlightStyle(
            highlight: t.highlight,
            showBackground: false,
            customTextColor: 0,
            pageBackground: t.bg,
            fallbackAccent: t.link,
          );
          final String cssBgOnTextOff = buildCss(
            showBackground: true,
            customTextColor: 0,
          );
          final String cssBgOffTextOff = buildCss(
            showBackground: false,
            customTextColor: 0,
          );
          final String cssBgOffTextOn = buildCss(
            showBackground: false,
            customTextColor: customRedArgb,
          );
          final String cssBgOnTextOn = buildCss(
            showBackground: true,
            customTextColor: customRedArgb,
          );

          final String engine = readerEngineShellScript(mode);
          final Map<String, Object?> config = <String, Object?>{
            'viewMode': mode.storedName,
            'dartPageWidth': 900,
            'dartPageHeight': 650,
            'chromeTopInset': 0,
            'chromeBottomInset': 0,
            'initialCharOffset': -1,
            'initialProgress': 0,
            'initialFragment': null,
            'sentenceAudioCues': <Map<String, Object>>[
              <String, Object>{
                'id': 'c1',
                'text': cueText,
                'start': 0,
                'length': cueText.length,
              },
            ],
            'perfTraceEnabled': false,
            'vnRevealSpeed': 0,
            'vnSentencesPerScreen': 4,
            'vnScreenMode': 'sentences',
            'vnPreserveDialogue': true,
            'vnMergeCrossScreenSentenceAudioCues': false,
            'navigationGeneration': 1,
            'revealedKeys': <String>[],
            'blurImages': false,
          };

          final String html =
              '<!doctype html><html><head><meta charset="utf-8">'
              '<style>'
              '#ch p.author-id-imp { color: #003366 !important; }'
              '#ch span.inner-imp { color: #003366 !important; }'
              '#ch .author-span-imp, #ch .author-span-imp span { color: #003366 !important; }'
              '</style>'
              '<style id="fushi-reader-style">$cssBgOnTextOff</style>'
              '<script>'
              'window.__fushiSentenceAudioRangeMode = ${variant.forceRange};'
              'window.__fushiRestored = new Promise(function(r) '
              '{ window.__fushiMarkRestored = r; });'
              'window.flutter_inappwebview = { callHandler: function(name) '
              '{ if (name === "onRestoreComplete") window.__fushiMarkRestored(); '
              'return Promise.resolve(null); } };'
              'window.__fushiApplyReaderMargins = function() {};'
              '</script>'
              '</head><body>'
              '<div id="ch"><p id="s1" data-cue-id="0" class="author-id-imp">'
              '$paragraph</p></div>'
              '$engine'
              '<script>window.__fushiInstallShell(${jsonEncode(config)});</script>'
              '</body></html>';

          cases.add(<String, Object?>{
            'name': '${mode.storedName}/${variant.tag}',
            'html': html,
            'expectedLookupYieldRgb': variant.forceRange ? null : lookupWhite,
            'cfg': <String, Object?>{
              'mode': mode.storedName,
              'cssBgOnTextOff': cssBgOnTextOff,
              'cssBgOffTextOff': cssBgOffTextOff,
              'cssBgOffTextOn': cssBgOffTextOn,
              'cssBgOnTextOn': cssBgOnTextOn,
              'expectedFallbackRgb': rgbCss(fallbackStyle.text!),
              'expectedCustomRgb': rgbCss(const Color(customRedArgb)),
            },
          });
        }
      }

      final NodeHarnessResult run = await runNodeHarness(
        nodeExe,
        'test/reader/audiobook_highlight_visibility_harness.mjs',
        <String, Object>{'cases': cases},
        timeout: const Duration(seconds: 100),
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      expect(run.stdout, contains('PASS ${cases.length} audiobook highlight'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 150)),
  );
}
