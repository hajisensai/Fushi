import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_contract.dart';
import 'package:fushi/src/reader/audio_highlight_style.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// 有声书「当前句高亮」样式组：正文底色开关 / 正文字色 / 歌词逐字渐变，以及
/// BUG-3105（歌词竖排不逐字推进、暂停或查词时当前句被纯色块盖住）。
const LyricsHtmlTheme _theme = LyricsHtmlTheme(
  textColor: Color(0xFF888888),
  currentColor: Color(0xFF3366CC),
  accentColor: Color(0x553366CC),
  selectionTextColor: Color(0xFFFFFFFF),
  contextOpacities: <double>[0.6, 0.5, 0.4, 0.3],
  browsingOpacity: 0.7,
  deselectedScale: 0.95,
  anchorY: 0.45,
  edgeFade: 0.06,
  alignStart: true,
  contextBlurPx: 0,
  rowRadius: 16,
);

Future<ReaderSettings> _settings() async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  addTearDown(db.close);
  final ReaderSettings settings = ReaderSettings(db);
  await settings.refreshFromDb();
  return settings;
}

AudioCue _cue(int i, String text) => AudioCue()
  ..id = i + 1
  ..bookKey = 'book'
  ..chapterHref = 'chapter'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = text
  ..startMs = i * 1000
  ..endMs = i * 1000 + 900
  ..audioFileIndex = 0;

String _lyricsHtml({required bool vertical, bool sweep = true}) =>
    LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[_cue(0, 'ほっと胸を撫で下ろす'), _cue(1, '雪ノ下を見る。')],
      currentIndex: 0,
      backgroundColor: 'transparent',
      textColor: '#888888',
      accentColor: '#3366cc',
      fontSize: 24,
      vertical: vertical,
      theme: _theme,
      sweep: sweep,
    );

/// 生成 CSS 里所有「扫过进行中」才生效的当前行规则（选择器 → 声明块）：底层
/// `.tx` 的未读色、上层 `.ly-sw` 的显示。
Map<String, String> _sweepActiveRules(String html) {
  final Map<String, String> rules = <String, String>{};
  final RegExp rule = RegExp(r'([^{}]+)\{([^{}]*)\}');
  for (final RegExpMatch m in rule.allMatches(html)) {
    final String selector = m.group(1)!.trim().split('\n').last.trim();
    final String body = m.group(2)!;
    if (selector.contains('.cue.current') && selector.contains('.ly-sw-on')) {
      rules[selector] = body;
    }
  }
  return rules;
}

void main() {
  group('resolveAudioHighlightStyle', () {
    const Color hl = Color(0x66FFCC00);

    test('默认：铺底色、不改字色（历史行为）', () {
      final AudioHighlightStyle s = resolveAudioHighlightStyle(
        highlight: hl,
        showBackground: true,
        customTextColor: 0,
      );
      expect(s.background, hl);
      expect(s.text, isNull);
    });

    test('关底色未设字色：底色透明，字色退回不透明高亮色', () {
      final AudioHighlightStyle s = resolveAudioHighlightStyle(
        highlight: hl,
        showBackground: false,
        customTextColor: 0,
      );
      expect(s.background.a, 0);
      expect(s.text, const Color(0xFFFFCC00));
    });

    test('只变字色、无底色：自定义字色优先', () {
      final AudioHighlightStyle s = resolveAudioHighlightStyle(
        highlight: hl,
        showBackground: false,
        customTextColor: 0xFFB00020,
      );
      expect(s.background.a, 0);
      expect(s.text, const Color(0xFFB00020));
    });

    test('底色 + 字色', () {
      final AudioHighlightStyle s = resolveAudioHighlightStyle(
        highlight: hl,
        showBackground: true,
        customTextColor: 0xFFB00020,
      );
      expect(s.background, hl);
      expect(s.text, const Color(0xFFB00020));
    });

    double contrastRatio(Color a, Color b) {
      final double la = a.computeLuminance();
      final double lb = b.computeLuminance();
      return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
    }

    test('带纸色时，关底色退回字色把低对比度底色调整到 ≥ 4.5:1（浅纸变深、深纸变亮）', () {
      // M3E 浅纸淡底色
      final AudioHighlightStyle light = resolveAudioHighlightStyle(
        highlight: const Color(0xA6D4E3FF),
        showBackground: false,
        customTextColor: 0,
        pageBackground: const Color(0xFFF6FAFD),
      );
      expect(light.background.a, 0);
      expect(light.text!.a, 1);
      expect(
        contrastRatio(light.text!, const Color(0xFFF6FAFD)),
        greaterThanOrEqualTo(4.5),
      );

      // M3E 深纸暗底色
      final AudioHighlightStyle dark = resolveAudioHighlightStyle(
        highlight: const Color(0x99344862),
        showBackground: false,
        customTextColor: 0,
        pageBackground: const Color(0xFF0F1417),
      );
      expect(dark.background.a, 0);
      expect(dark.text!.a, 1);
      expect(
        contrastRatio(dark.text!, const Color(0xFF0F1417)),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('带纸色时，高对比度高亮色原样沿用；无彩色高亮色借用 fallbackAccent', () {
      // 已经高对比度且高彩度的蓝色
      final AudioHighlightStyle vivid = resolveAudioHighlightStyle(
        highlight: const Color(0x661565C0),
        showBackground: false,
        customTextColor: 0,
        pageBackground: const Color(0xFFFFFFFF),
      );
      expect(vivid.text, const Color(0xFF1565C0));

      // 无彩色灰高亮色：改借强调色相，避免与中性黑字撞色
      final AudioHighlightStyle gray = resolveAudioHighlightStyle(
        highlight: const Color(0x66808080),
        showBackground: false,
        customTextColor: 0,
        pageBackground: const Color(0xFFFFFFFF),
        fallbackAccent: const Color(0xFF006A6A),
      );
      expect(gray.text, isNotNull);
      expect(
        contrastRatio(gray.text!, const Color(0xFFFFFFFF)),
        greaterThanOrEqualTo(4.5),
      );
      // 借用青色强调色后不再是 R==G==B 的中性灰
      final Color c = gray.text!;
      expect((c.r - c.g).abs() + (c.g - c.b).abs(), greaterThan(0.05));
    });
  });

  group('ReaderSettings 高亮样式偏好', () {
    test('默认值与写穿', () async {
      final ReaderSettings settings = await _settings();
      expect(settings.lyricsSweep, isTrue);
      expect(settings.audioHighlightBackground, isTrue);
      expect(settings.audioHighlightTextColor, 0);

      await settings.setLyricsSweep(false);
      await settings.setAudioHighlightBackground(false);
      await settings.setAudioHighlightTextColor(0xFF112233);
      expect(settings.lyricsSweep, isFalse);
      expect(settings.audioHighlightBackground, isFalse);
      expect(settings.audioHighlightTextColor, 0xFF112233);
    });
  });

  group('正文 CSS 当前句字色', () {
    test('传了字色就写进 --fushi-sentence-audio-text-color，否则沿用正文色', () async {
      final ReaderSettings settings = await _settings();
      final String plain = ReaderContentStyles.css(
        settings: settings,
        customFg: 'rgba(10,20,30,1.0)',
      );
      expect(
        plain,
        contains('--fushi-sentence-audio-text-color: rgba(10,20,30,1.0);'),
      );

      final String recolored = ReaderContentStyles.css(
        settings: settings,
        customFg: 'rgba(10,20,30,1.0)',
        sentenceAudioHighlightColor: 'rgba(0,0,0,0.0)',
        sentenceAudioTextColor: 'rgba(176,0,32,1.0)',
      );
      expect(
        recolored,
        contains('--fushi-sentence-audio-text-color: rgba(176,0,32,1.0);'),
      );
      expect(
        recolored,
        contains('--fushi-sentence-audio-background-color: rgba(0,0,0,0.0);'),
      );
    });

    // SRT / VTT / LRC 合成书的当前句走 AudiobookBridge 的 `.fushi-active`（分页、
    // 滚动、VN 的 highlightSelectorCue 都是它），不是 sasayaki 的 wrapper / ::highlight。
    // 样式组对它也必须生效，且随正文 CSS 热更（bridge 只在进章时注入）。
    String? plainCueRule(String css) {
      final RegExpMatch? m = RegExp(
        r'(?:^|\n)\.fushi-active \{([^{}]*)\}',
      ).firstMatch(css);
      return m?.group(1);
    }

    test('SRT 类书的 .fushi-active 读同一组变量；默认不改字色', () async {
      final ReaderSettings settings = await _settings();
      final String plain = ReaderContentStyles.css(
        settings: settings,
        sentenceAudioHighlightColor: 'rgba(255,200,0,0.4)',
      );
      final String? plainRule = plainCueRule(plain);
      expect(plainRule != null, isTrue);
      // 用户 2026-10-15：高亮一律一个字高。底色由窄条层按 .fushi-active 画，读同一个
      // 变量；元素自己不铺底（压掉 bridge 注入的整盒底色）。
      expect(plainRule, contains('background-color: transparent !important;'));
      final int lane = plain.indexOf(
        'fushi-hl-lane[data-hl="fushi-sentence-audio"] {',
      );
      expect(lane, isNonNegative);
      expect(
        plain.substring(lane, plain.indexOf('}', lane)),
        contains('var(--fushi-sentence-audio-background-color)'),
      );
      expect(plainRule, isNot(contains('--fushi-sentence-audio-text-color')));

      final String recolored = ReaderContentStyles.css(
        settings: settings,
        sentenceAudioHighlightColor: 'rgba(0,0,0,0.0)',
        sentenceAudioTextColor: 'rgba(255,200,0,1.0)',
      );
      expect(
        plainCueRule(recolored),
        contains('color: var(--fushi-sentence-audio-text-color) !important;'),
      );
    });

    test('墨水屏不给 .fushi-active 套变量（墨水屏把变量钉成透明）', () async {
      final ReaderSettings settings = await _settings();
      final String eink = ReaderContentStyles.css(
        settings: settings,
        sentenceAudioTextColor: 'rgba(255,200,0,1.0)',
        einkMode: true,
      );
      expect(plainCueRule(eink), isNull);
      expect(eink, contains('--fushi-sentence-audio-recolor: 0;'));
      expect(eink, isNot(contains(':not(#fushi-hl):not(#fushi-hl-s)')));
    });

    test('三种模式 × 四组合：::highlight 写字面量色、高特异性覆盖压过书内与链接色', () async {
      final ReaderSettings settings = await _settings();
      for (final ReaderViewMode mode in ReaderViewMode.values) {
        await settings.setViewMode(mode);

        // 背景开、字色关：不改字色，::highlight 不写 color，不发高特异性换色块
        final String bgOnly = ReaderContentStyles.css(
          settings: settings,
          sentenceAudioHighlightColor: 'rgba(135,206,235,0.40)',
        );
        expect(bgOnly, contains('--fushi-sentence-audio-recolor: 0;'));
        final RegExpMatch? hlOff = RegExp(
          r'::highlight\(fushi-sentence-audio\)\s*\{([^{}]*)\}',
        ).firstMatch(bgOnly);
        expect(hlOff, isNotNull);
        expect(hlOff!.group(1), isNot(contains(RegExp(r'(?:^|\s)color:'))));
        expect(bgOnly, isNot(contains(':not(#fushi-hl):not(#fushi-hl-s)')));

        // 换字色（关底色或底色+自定义字色）：::highlight 写字面量色，高特异性块在 a 之后
        final String recolored = ReaderContentStyles.css(
          settings: settings,
          sentenceAudioHighlightColor: 'rgba(0,0,0,0.00)',
          sentenceAudioTextColor: 'rgba(211,47,47,1.00)',
        );
        expect(recolored, contains('--fushi-sentence-audio-recolor: 1;'));
        final RegExpMatch? hlOn = RegExp(
          r'::highlight\(fushi-sentence-audio\)\s*\{([^{}]*)\}',
        ).firstMatch(recolored);
        expect(hlOn, isNotNull);
        expect(hlOn!.group(1), contains('color: rgba(211,47,47,1.00);'));
        expect(hlOn.group(1), isNot(contains('var(--')));
        final int linkIdx = recolored.indexOf('\na {\n');
        final int recolorIdx = recolored.indexOf(
          '.fushi-sentence-audio-cue.fushi-sentence-audio-active:not(#fushi-hl):not(#fushi-hl-s)',
        );
        expect(linkIdx, isNonNegative);
        expect(recolorIdx, greaterThan(linkIdx));
      }
    });
  });

  group('歌词逐字跟读渐变开关', () {
    test('sweep=false 不挂 ly-sweep（整行纯色），默认挂', () {
      expect(
        LyricsModeHtml.themeVars(_theme).bodyClasses,
        contains('ly-sweep'),
      );
      expect(
        LyricsModeHtml.themeVars(_theme, sweep: false).bodyClasses,
        isNot(contains('ly-sweep')),
      );
      expect(
        LyricsModeHtml.applyThemeInvocation(_theme, sweep: false),
        isNot(contains('ly-sweep')),
        reason: '运行期热更必须能把 ly-sweep 摘掉',
      );
      expect(
        _lyricsHtml(vertical: false, sweep: false),
        isNot(contains('ly-sweep ')),
      );
    });
  });

  group('BUG-3105 歌词竖排逐字推进 / 暂停不盖字', () {
    test('每条扫过生效规则都带「播放中、非查词」门', () {
      for (final bool vertical in <bool>[false, true]) {
        final Map<String, String> rules = _sweepActiveRules(
          _lyricsHtml(vertical: vertical),
        );
        expect(rules, hasLength(2), reason: '上层显示 + 底层未读色');
        // BUG-4504：注音（rt）不再在底层单独钉成当前色，随基字一起被上层窗口扫亮。
        expect(
          rules.keys.where((String k) => RegExp(r'rt').hasMatch(k)),
          isEmpty,
        );
        for (final String selector in rules.keys) {
          expect(selector, startsWith('body.ly-sweep:not(.ly-paused)'));
          expect(
            selector,
            contains(':not(.ly-nosweep)'),
            reason: '查词时整行点亮、不盖查词底块：$selector',
          );
        }
      }
    });

    test('竖排列序右起左排：vertical-rl + 块方向 flex，不得反转', () {
      final String html = _lyricsHtml(vertical: true);
      expect(html, contains('writing-mode: vertical-rl;'));
      // vertical-rl 下 flex column 的主轴就是块方向（右 → 左）；row 会把句子
      // 叠进一屏高，*-reverse 会把列序翻成左起右排。
      expect(
        html,
        contains(
          'flex-direction: column; justify-content: flex-start; align-items: center;',
        ),
      );
      expect(html, isNot(contains('column-reverse')));
      expect(html, isNot(contains('row-reverse')));
      expect(html, isNot(contains('direction: rtl')));
    });

    test('横竖排同一套扫过规则，不再铺 background-clip 渐变', () {
      for (final bool vertical in <bool>[false, true]) {
        final String html = _lyricsHtml(vertical: vertical);
        // 竖排的阅读顺序（右起逐列、列内自上而下）由 JS 量列 + translateY 决定，
        // 见 lyrics_sweep_compositor_test；CSS 不再分横竖两条渐变。
        expect(html, isNot(contains('background-clip: text')));
        expect(html, isNot(contains('-webkit-text-fill-color: transparent')));
        expect(
          _sweepActiveRules(
            html,
          ).keys.where((String k) => k.contains('.ly-vertical')),
          isEmpty,
        );
      }
    });
  });
}
