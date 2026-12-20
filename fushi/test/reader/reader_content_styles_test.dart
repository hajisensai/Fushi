import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';

import '../helpers/source_guard.dart';

Future<ReaderSettings> _defaultSettings() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final ReaderSettings settings = ReaderSettings(db);
  await settings.refreshFromDb();
  return settings;
}

void main() {
  group('ReaderContentStyles.styleTag', () {
    test('wraps css in style tag', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String tag = ReaderContentStyles.styleTag(settings: settings);
      expect(tag, startsWith('<style>'));
      expect(tag, endsWith('</style>'));
    });
  });

  group('ReaderContentStyles.css with default settings', () {
    late String css;

    setUp(() async {
      final ReaderSettings settings = await _defaultSettings();
      css = ReaderContentStyles.css(settings: settings);
    });

    test('contains body selector', () {
      expect(css, contains('body'));
    });

    test('sets writing-mode to vertical-rl by default', () {
      expect(css, contains('vertical-rl'));
    });

    test('sets font-size from default (22)', () {
      expect(css, contains('22px'));
    });

    test('sets line-height from default (1.65)', () {
      expect(css, contains('1.65'));
    });

    test('contains image sizing constraints', () {
      expect(css, contains('img'));
    });

    test('contains furigana rt rule', () {
      expect(css, contains('rt'));
    });

    test('contains light theme background by default', () {
      expect(css, contains('#fff'));
    });

    test('BUG-765 续：下发选区手柄主题色变量 --fushi-sel-handle', () {
      // 移动端自绘选区起/止手柄用 var(--fushi-sel-handle) 上色，须由本 CSS 从主题
      // linkColor 下发，主题切换重注入时手柄自动跟随。
      expect(
        css,
        contains('--fushi-sel-handle:'),
        reason: '注入 CSS 必须定义 --fushi-sel-handle 供手柄引用',
      );
    });
  });

  group('ReaderContentStyles.css theme overrides', () {
    test('dark-theme sets dark background', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'dark-theme',
      );
      expect(css, contains('#121212'));
    });

    test('ecru-theme sets ecru background', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'ecru-theme',
      );
      expect(css, contains('#f7f6eb'));
    });

    test('black-theme sets pure black background', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'black-theme',
      );
      expect(css, contains('#000'));
    });

    test('custom-theme uses custom colors', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        themeOverride: 'custom-theme',
        customBg: '#FF0000',
        customFg: '#00FF00',
      );
      expect(css, contains('#FF0000'));
      expect(css, contains('#00FF00'));
    });

    // TODO-165 / BUG-224：默认主题 system-theme（以及 light-theme / 任何未命中 preset
    // 的 key）此前落 _themeColors 的 default 分支，正文 <body> 背景恒白底 #fff，无视
    // 调用方按真实 ColorScheme 派生传入的 customBg → 「书籍正文背景没吃背景色」。
    // 现在：传了 customBg/customFg 时正文用它们；preset/custom 行为不变。
    test(
      'system-theme with derived customBg uses it as body background',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'system-theme',
          customBg: '#1E2A38',
          customFg: '#ECEFF4',
        );
        // 断言精确到正文 <body> 背景 selector（`background: <bg> !important;`），而不是
        // 宽泛 contains('#fff')——CSS 里另有无关的 `--fushi-system-text-color: #fff`
        // dark 媒体查询变量，与正文背景无关，不能误伤。
        expect(
          css,
          contains('background: #1E2A38 !important'),
          reason: 'system-theme 正文背景应吃派生的 ColorScheme 背景色',
        );
        expect(css, contains('#ECEFF4'));
        expect(
          css,
          isNot(contains('background: #fff')),
          reason: '传了派生背景后正文背景不应再落硬编码白底',
        );
      },
    );

    test(
      'unknown theme key with derived customBg follows it (not white)',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'future-unmapped-theme',
          customBg: '#0A0A0A',
          customFg: '#F0F0F0',
        );
        expect(css, contains('background: #0A0A0A !important'));
        expect(css, isNot(contains('background: #fff')));
      },
    );

    test(
      'system-theme without customBg still falls back to white body (compat)',
      () async {
        // 调用方未提供派生色时（无主题信息），正文背景保持旧的浅色默认 #fff，向后兼容。
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'system-theme',
        );
        expect(css, contains('background: #fff !important'));
      },
    );
  });

  group('ReaderContentStyles.css with custom settings', () {
    test('horizontal writing mode produces horizontal-tb', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');

      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('horizontal-tb'));
      expect(css, isNot(contains('text-orientation')));
    });

    test('continuous mode produces different layout', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setViewMode(ReaderViewMode.continuous);

      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('overflow'));
    });

    test('custom font faces are injected', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        fontFaces: '@font-face { font-family: "TestFont"; }',
        fontFamily: '"TestFont"',
      );
      expect(css, contains('@font-face'));
      expect(css, contains('TestFont'));
    });

    test(
      'settings custom fonts use Apple custom scheme in produced CSS',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
        });
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'fushi_reader_css_font_',
        );
        addTearDown(() async {
          await tempDir.delete(recursive: true);
        });
        final File fontFile = File('${tempDir.path}/body.ttf')
          ..writeAsBytesSync(<int>[0, 1, 0, 0]);
        final ReaderSettings settings = await _defaultSettings();
        await settings.setCustomFonts(<Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Body Font',
            'path': fontFile.path,
            'enabled': true,
          },
        ]);

        final String css = ReaderContentStyles.css(settings: settings);

        expect(css, contains('@font-face'));
        expect(
          css,
          contains('${ReaderFushiSource.kResourceScheme}://fushi.local/fonts/'),
        );
        expect(css, isNot(contains('https://fushi.local/fonts/')));
      },
    );

    test('selection color override (opaque) appears verbatim in css', () async {
      // BUG-125：查词高亮预合成成不透明色；alpha=1 的覆盖色原样透传，故仍逐字出现。
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(
        settings: settings,
        selectionColor: 'rgb(1, 2, 3)',
      );
      expect(css, contains('rgb(1, 2, 3)'));
    });

    test(
      'translucent selection override is blended to opaque (not verbatim)',
      () async {
        // 半透明覆盖色会被合成到背景色 → 不再逐字出现原 rgba，且查词高亮处不含半透明。
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          selectionColor: 'rgba(255, 0, 0, 0.5)',
        );
        expect(
          css,
          isNot(contains('rgba(255, 0, 0, 0.5)')),
          reason: '半透明查词色须被预合成成不透明 rgb()，不能原样进 CSS',
        );
      },
    );
  });

  group('ReaderContentStyles.composeOpaqueColor (BUG-125)', () {
    test('blends translucent fg over hex bg', () {
      // 0.5*255 + 0.5*0 = 127.5 → 128;  0.5*0 + 0.5*0 = 0
      expect(
        ReaderContentStyles.composeOpaqueColor('rgba(255, 0, 0, 0.5)', '#000'),
        'rgb(128, 0, 0)',
      );
      // over white: r=255, g=128, b=128
      expect(
        ReaderContentStyles.composeOpaqueColor(
          'rgba(255, 0, 0, 0.5)',
          '#ffffff',
        ),
        'rgb(255, 128, 128)',
      );
    });

    test('opaque fg passes through unchanged', () {
      expect(
        ReaderContentStyles.composeOpaqueColor('rgb(10, 20, 30)', '#000'),
        'rgb(10, 20, 30)',
      );
      expect(
        ReaderContentStyles.composeOpaqueColor('#abcdef', '#000'),
        '#abcdef',
      );
    });

    test('falls back to fg when a color cannot be parsed', () {
      expect(
        ReaderContentStyles.composeOpaqueColor('rgba(1,2,3,0.5)', 'tomato'),
        'rgba(1,2,3,0.5)',
      );
      expect(
        ReaderContentStyles.composeOpaqueColor('not-a-color', '#000'),
        'not-a-color',
      );
    });

    test('parses #rgb shorthand background', () {
      // #888 -> (136,136,136); fg rgba(0,0,0,0.5) over it -> 68
      expect(
        ReaderContentStyles.composeOpaqueColor('rgba(0, 0, 0, 0.5)', '#888'),
        'rgb(68, 68, 68)',
      );
    });
  });

  group('ReaderContentStyles furigana modes', () {
    test('default mode (off) shows furigana', () async {
      final ReaderSettings settings = await _defaultSettings();
      expect(settings.furiganaMode, 'off');
      final String css = ReaderContentStyles.css(settings: settings);
      // Default furigana mode is 'off' → rt { font-size: 0.45em; }, nothing hidden.
      expect(css, contains('rt'));
      expect(css, contains('0.45em'));
      expect(css, isNot(contains('furigana-revealed')));
      expect(css, isNot(contains('rt, rtc { display: none !important; }')));
    });

    test(
      'hidden mode renders display:none for rt/rtc (legacy value "hide" too)',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setFuriganaMode('hidden');
        expect(
          ReaderContentStyles.css(settings: settings),
          contains('rt, rtc { display: none !important; }'),
        );
        await settings.setFuriganaMode('hide');
        expect(settings.furiganaMode, 'hidden');
        expect(
          ReaderContentStyles.css(settings: settings),
          contains('rt, rtc { display: none !important; }'),
        );
      },
    );

    test('toggle mode: CSS-owned hide + per-ruby reveal + dotted hint + '
        'whole-page reveal (Hoshi Reader iOS Toggle)', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setFuriganaMode('toggle');
      final String css = ReaderContentStyles.css(settings: settings);
      // 未揭示的 ruby：注音 visibility:hidden（占位保留，行高不抖），不是 display:none。
      expect(
        css,
        contains(
          'ruby:not(.furigana-revealed) > rt,\n'
          'ruby:not(.furigana-revealed) > rtc,\n'
          'ruby:not(.furigana-revealed) > rp {\n'
          '  visibility: hidden !important;\n}',
        ),
      );
      expect(css, isNot(contains('rt, rtc { display: none !important; }')));
      // 显示态仍强制 rt 为 ruby-text（TODO-1308），rtc 接管照旧。
      expect(
        css,
        contains('rt { display: ruby-text !important; font-size: 0.45em; }'),
      );
      // 灰色虚线下划线提示可点（与 Hoshi iOS 同款）。
      expect(css, contains('ruby:not(.furigana-revealed):has(rt) {'));
      expect(css, contains('text-decoration-style: dotted !important;'));
      expect(
        css,
        contains('text-decoration-color: rgba(160, 160, 160, 0.8) !important;'),
      );
      // readerToggleFurigana 快捷键的整页揭示。
      expect(
        css,
        contains(
          'body.show-all-rt ruby > rt,\nbody.show-all-rt ruby > rtc {\n  visibility: visible !important;\n}',
        ),
      );
      // 旧四态残留不得复活。
      expect(css, isNot(contains('show-rt rt')));
      // 历史值 partial 归到 toggle。
      await settings.setFuriganaMode('partial');
      expect(settings.furiganaMode, 'toggle');
    });

    test('dimmed mode: rt stays ruby-text but is faded via opacity; '
        'show-all-rt restores full opacity', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setFuriganaMode('dimmed');
      expect(settings.furiganaMode, 'dimmed');
      final String css = ReaderContentStyles.css(settings: settings);
      // 显示态：rt 仍强制 ruby-text（TODO-1308），rtc 接管照旧 —— dimmed 只是淡，
      // 不是隐藏，注音结构与 off 完全一致。
      expect(
        css,
        contains('rt { display: ruby-text !important; font-size: 0.45em; }'),
      );
      expect(
        css,
        contains(
          'rtc {\n'
          '  display: ruby-text !important;\n'
          '  font-size: 0.45em;\n}',
        ),
      );
      expect(css, isNot(contains('rt, rtc { display: none !important; }')));
      expect(
        css,
        isNot(contains('furigana-revealed')),
        reason: 'dimmed 不走 toggle 的逐个揭示机制',
      );
      // 淡显只用 opacity（不改 color）：深浅主题 / 自定义正文色都成立。
      expect(
        css,
        contains(
          'ruby > rt,\n'
          'ruby > rtc {\n'
          '  opacity: 0.45 !important;\n}',
        ),
      );
      // readerToggleFurigana 快捷键在 dimmed 下 = 临时恢复全亮。
      expect(
        css,
        contains(
          'body.show-all-rt ruby > rt,\n'
          'body.show-all-rt ruby > rtc {\n'
          '  opacity: 1 !important;\n}',
        ),
      );
      // off 态不得漏出淡显规则（否则四态互相污染）。
      await settings.setFuriganaMode('off');
      final String offCss = ReaderContentStyles.css(settings: settings);
      expect(offCss, isNot(contains('opacity: 0.45 !important')));
      expect(offCss, isNot(contains('body.show-all-rt ruby > rt')));
    });
  });

  group('ReaderContentStyles audiobook/selection highlight fill', () {
    // BUG-716：narrow-lane(1em 窄条 + background-position:left) 在书籍行距≠字号
    // 或 <ruby> 盒含注音轨时把条画偏（竖排往基字左侧偏移、有无振假名两种宽度不一），
    // 用户实机确认有声书与查词的注音高亮都错位。回到整句 background-color 填充：
    // 按元素 class 只刷一遍背景，注音轨天然在 ruby 元素背景盒外（BUG-110/643 不回归）。
    test(
      'narrow-lane mechanism is fully removed in both writing modes',
      () async {
        for (final String mode in <String>['vertical-rl', 'horizontal-tb']) {
          final ReaderSettings settings = await _defaultSettings();
          await settings.setWritingMode(mode);
          final String css = ReaderContentStyles.css(settings: settings);
          expect(
            css,
            isNot(contains('--fushi-highlight-lane-color')),
            reason: '[$mode] BUG-716：高亮不再落到 lane 变量',
          );
          expect(
            css,
            isNot(contains('linear-gradient(var(--fushi-highlight-lane-color')),
            reason: '[$mode] BUG-716：不再用窄条渐变绘制高亮',
          );
          expect(
            css,
            isNot(contains('background-size: 1em 100%')),
            reason: '[$mode] BUG-716：竖排不再有 1em 窄条',
          );
          expect(
            css,
            isNot(contains('background-size: 100% 1em')),
            reason: '[$mode] BUG-716：横排不再有 1em 窄条',
          );
        }
      },
    );

    test(
      'sentenceAudioHighlight ruby class paints no box of its own; the lane layer colours it',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        await settings.setWritingMode('vertical-rl');

        final String css = ReaderContentStyles.css(settings: settings);

        final int sentenceAudioStart = css.indexOf(
          'ruby.fushi-sentence-audio-ruby-active {',
        );
        expect(sentenceAudioStart, isNonNegative);
        final String sentenceAudioBlock = css.substring(
          sentenceAudioStart,
          css.indexOf('}', sentenceAudioStart),
        );
        expect(
          sentenceAudioBlock,
          contains('background-color: transparent !important'),
          reason:
              '用户 2026-10-15：高亮一律一个字高。元素背景按文字盒（ascent + descent）铺，'
              '随字体变粗；底色改由窄条层（__fushiLanes）画',
        );
        final int laneStart = css.indexOf(
          'fushi-hl-lane[data-hl="fushi-sentence-audio"] {',
        );
        expect(laneStart, isNonNegative);
        expect(
          css.substring(laneStart, css.indexOf('}', laneStart)),
          contains('var(--fushi-sentence-audio-background-color)'),
          reason: '当前句窄条读同一个高亮色变量（样式组的底色开关 / 自定义色照常生效）',
        );
      },
    );

    test(
      'sentenceAudioHighlight text span paints no box of its own, no box model',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        await settings.setWritingMode('vertical-rl');

        final String css = ReaderContentStyles.css(settings: settings);

        expect(
          css,
          contains('.fushi-sentence-audio-cue.fushi-sentence-audio-active'),
          reason: '普通正文 cue 也必须有 active span 样式，不能只靠 CSS Highlight',
        );

        final int activeStart = css.indexOf(
          '.fushi-sentence-audio-cue.fushi-sentence-audio-active {',
        );
        expect(activeStart, isNonNegative);
        final String activeBlock = css.substring(
          activeStart,
          css.indexOf('}', activeStart),
        );
        expect(
          activeBlock,
          contains('background-color: transparent !important'),
          reason: '用户 2026-10-15：当前句底色由窄条层画（一行一条 1em 窄条），wrapper 自己不铺底',
        );
        expect(
          activeBlock,
          isNot(contains('line-height')),
          reason:
              'active 态禁止改写盒模型。line-height:1 !important 会在书籍 CSS '
              'strut < 1em 时逐句增厚激活行盒，竖排下行盒厚度=列厚，其后所有列随播放'
              '逐句平移（TODO-1371/BUG-690）',
        );
      },
    );

    test(
      'selection (lookup) ruby highlight also fills with full background-color',
      () async {
        // 用户 re-report：查词的注音高亮也因 narrow-lane 错位。查词 ruby 同样回填充。
        final ReaderSettings settings = await _defaultSettings();
        await settings.setWritingMode('vertical-rl');

        final String css = ReaderContentStyles.css(settings: settings);

        final int start = css.indexOf('ruby.fushi-selection-ruby-active {');
        expect(start, isNonNegative);
        final String block = css.substring(start, css.indexOf('}', start));
        expect(
          block,
          contains('background-color:'),
          reason: 'BUG-716：查词 ruby 高亮回到整句填充',
        );
        expect(
          block,
          isNot(contains('--fushi-highlight-lane-color')),
          reason: 'BUG-716：查词 ruby 不再走窄 lane',
        );
      },
    );

    test(
      'audio wrapper inside a lookup ruby yields to the lookup highlight (BUG-2806)',
      () async {
        // BUG-2806 起基字 wrapper 挪进 <ruby> 里面：子元素背景画在 ruby 的查词背景
        // 之上，不让位就把 BUG-125 的「查词优先」反过来了（连同内联补缝阴影）。
        const String selector =
            'ruby.fushi-selection-ruby-active '
            '.fushi-sentence-audio-cue.fushi-sentence-audio-active {';
        // 墨水屏在普通规则之后再追加一条同选择器覆盖，按出现顺序取全部块。
        List<String> blocksOf(String css) {
          final List<String> blocks = <String>[];
          int start = css.indexOf(selector);
          while (start >= 0) {
            blocks.add(css.substring(start, css.indexOf('}', start)));
            start = css.indexOf(selector, start + selector.length);
          }
          expect(blocks, isNotEmpty, reason: '缺少查词 ruby 内 wrapper 的让位规则');
          return blocks;
        }

        final ReaderSettings settings = await _defaultSettings();
        await settings.setWritingMode('vertical-rl');

        // 底色的「查词优先」由窄条层的叠放顺序保证（查词组在最上，见
        // highlight_lanes_test）；wrapper 自己不铺底，这里只让出字色。
        final String normal = blocksOf(
          ReaderContentStyles.css(settings: settings),
        ).first;
        expect(normal, contains('color: inherit !important'));

        final String eink = blocksOf(
          ReaderContentStyles.css(settings: settings, einkMode: true),
        ).last;
        expect(
          eink,
          contains('text-decoration-line: none !important'),
          reason: '墨水屏只留查词的粗实线',
        );
        expect(eink, contains('box-shadow: none !important'));
      },
    );

    test(
      'active highlight blocks are paint-only in both writing modes',
      () async {
        // TODO-1371/BUG-690 守卫：跟随句/查词/收藏的运行时 toggle 高亮（-active 类、
        // ::highlight、dict-highlight）只允许绘制层属性。任何盒模型/排版属性
        // （line-height/margin/padding/font/…）都会让「高亮激活」改变文字位置。
        const Set<String> paintOnlyAllowlist = <String>{
          'color',
          'background-color',
          'background-image',
          'background-repeat',
          'background-size',
          'background-position',
          'text-decoration-line',
          'text-decoration-color',
          'text-decoration-thickness',
          'text-underline-offset',
          'box-decoration-break',
          '-webkit-box-decoration-break',
          // BUG-2806：box-shadow 不占盒、不改排版；补缝就是靠它做到「只画不排」。
          'box-shadow',
          // 用户 10-09（#2019）：高亮条圆角。border-radius 只裁背景的绘制形状，不改盒
          // 尺寸与排版（这些规则不带 padding / border）。
          'border-radius',
        };
        final RegExp blockPattern = RegExp(r'([^{}]+)\{([^{}]*)\}');
        final RegExp declPattern = RegExp(r'^\s*([a-zA-Z-]+)\s*:');

        for (final String mode in <String>['vertical-rl', 'horizontal-tb']) {
          final ReaderSettings settings = await _defaultSettings();
          await settings.setWritingMode(mode);
          // TODO-2477：先做共享 CSS 词法掩码，块注释（含跨行、含花括号的）不再
          // 参与 blockPattern 配对，也不必在逐行处手判 `/*` 开头。
          final String css = maskCssComments(
            ReaderContentStyles.css(settings: settings),
          );

          int enforcedBlocks = 0;
          for (final RegExpMatch block in blockPattern.allMatches(css)) {
            final String selector = block.group(1)!;
            final bool isToggleHighlight =
                selector.contains('-active') ||
                selector.contains('::highlight(') ||
                selector.contains('.fushi-dict-highlight');
            if (!isToggleHighlight) continue;
            enforcedBlocks++;
            for (final String line in block.group(2)!.split('\n')) {
              final String trimmed = line.trim();
              if (trimmed.isEmpty) continue;
              if (trimmed.startsWith('--')) continue; // 自定义变量本身不参与布局。
              final RegExpMatch? decl = declPattern.firstMatch(trimmed);
              if (decl == null) continue;
              final String property = decl.group(1)!.toLowerCase();
              expect(
                paintOnlyAllowlist.contains(property),
                isTrue,
                reason:
                    '[$mode] 高亮 toggle 规则出现非绘制层属性 `$property`（选择器：'
                    '${selector.trim()}）。active 态改盒模型会让文字位置随高亮移动'
                    '（TODO-1371/BUG-690）；确属纯绘制属性再显式加进 allowlist',
              );
            }
          }
          expect(
            enforcedBlocks,
            greaterThan(5),
            reason: '[$mode] 守卫必须真扫到高亮 toggle 规则块，不能空转',
          );
        }
      },
    );

    test(
      'horizontal ruby highlight also leaves the colour to the lane layer',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        await settings.setWritingMode('horizontal-tb');

        final String css = ReaderContentStyles.css(settings: settings);

        final int start = css.indexOf(
          'ruby.fushi-sentence-audio-ruby-active {',
        );
        expect(start, isNonNegative);
        final String block = css.substring(start, css.indexOf('}', start));
        expect(
          block,
          contains('background-color: transparent !important'),
          reason: '横排同样由窄条层画一个字高的当前句窄条，ruby 元素自己不铺底',
        );
      },
    );
  });

  group('ReaderLayoutDefaults', () {
    test('constants are consistent', () {
      expect(ReaderLayoutDefaults.fontSizePx, 22);
      expect(
        ReaderLayoutDefaults.bottomOverlapPx,
        ReaderLayoutDefaults.fontSizePx,
      );
      expect(ReaderLayoutDefaults.imageWidthViewportRatio, 0.95);
    });
  });

  group('ReaderContentStyles chrome inset CSS variables', () {
    test(
      'BUG-1812 reader margins use Dart-sized CSS vars, never raw vh/vw',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        await settings.setMarginTop(1.3);
        await settings.setMarginBottom(2.7);
        await settings.setMarginLeft(3.1);
        await settings.setMarginRight(4.2);

        for (final ReaderViewMode mode in ReaderViewMode.values) {
          await settings.setViewMode(mode);
          final String css = ReaderContentStyles.css(settings: settings);
          expect(
            css,
            contains('var(--reader-margin-top, 1.3vh)'),
            reason: '$mode top margin must have a pre-init fallback',
          );
          expect(css, contains('var(--reader-margin-bottom, 2.7vh)'));
          expect(css, contains('var(--reader-margin-left, 3.1vw)'));
          expect(css, contains('var(--reader-margin-right, 4.2vw)'));
          expect(
            css,
            isNot(contains('padding-top: calc(1.3vh')),
            reason:
                '$mode must consume the Dart-sized variable on iOS where '
                'window.innerHeight is 0',
          );
        }
      },
    );

    test(
      'paginated layout contains --chrome-top-inset in padding-top',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        // Default is paginated mode
        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('--chrome-top-inset'));
        expect(css, contains('padding-top:'));
      },
    );

    test(
      'paginated layout contains --chrome-bottom-inset in padding-bottom',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('--chrome-bottom-inset'));
        expect(css, contains('padding-bottom:'));
      },
    );

    test(
      'paginated layout padding-top uses calc with vh and var fallback 0px',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'padding-top: calc(var(--reader-margin-top, ${settings.marginTop}vh) + var(--chrome-top-inset, 0px))',
          ),
        );
      },
    );

    test(
      'paginated layout padding-bottom uses calc with vh, fontSize, and var fallback 0px',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'padding-bottom: calc(var(--reader-margin-bottom, ${settings.marginBottom}vh) + var(--chrome-bottom-inset, 0px))',
          ),
        );
      },
    );

    test(
      'continuous layout contains --chrome-top-inset in padding-top',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(ReaderViewMode.continuous);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('--chrome-top-inset'));
        expect(css, contains('padding-top:'));
      },
    );

    test(
      'continuous layout contains --chrome-bottom-inset in padding-bottom',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(ReaderViewMode.continuous);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('--chrome-bottom-inset'));
        expect(css, contains('padding-bottom:'));
      },
    );

    // TODO-788：连续模式无 multicol pitch，那份独立的 fontSize px 项只是底部预留，
    // 与几何无关（不像分页 :507 的 F 要镜像 column-width/contentBox 维持翻页周期）。
    // 去掉它后「下边距」真正控制底部空白：用户调下边距=0 时不再残留约一份字号高的空白，
    // 末行下方仍由 --chrome-bottom-inset 给底栏预留。分页 :507 的 F 不动（见上方分页守卫）。
    test(
      'continuous layout padding-bottom is only marginBottom + chrome-bottom-inset (no independent fontSize term)',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(ReaderViewMode.continuous);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'padding-bottom: calc(var(--reader-margin-bottom, ${settings.marginBottom}vh) + var(--chrome-bottom-inset, 0px))',
          ),
        );
      },
    );

    // TODO-729：单一量纲。column-gap 固定为常量（22px），inset/margin/fontSize 不再
    // 塞进 gap——它们由 column-width(content-box) 与 padding 承载。竖排 turn 轴=scrollTop，
    // content-box 高 = page-height 扣上下 padding(margin + fontSize + 两 chrome inset)，
    // 使列周期(column-width + 22px gap) == JS pageStep，maxScroll 与对齐量同源，杜绝
    // 「翻一半跳章」（旧实现把 inset 塞进 gap 致 pitch 随 inset 漂移失配）。
    test(
      'vertical paginated column-gap is a fixed constant (no insets)',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        // Default writing-mode is vertical-rl.
        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('column-gap: 22px !important;'));
        // gap 绝不再含 inset/margin/fontSize 的 calc。
        expect(css, isNot(contains('column-gap: calc(')));
      },
    );

    test(
      'vertical paginated column-width is content-box carrying turn-axis insets',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(settings: settings);
        // TODO-734：竖排 content-box 高 = reader-viewport-height(纯 V) − 上下 padding
        // （margin + chrome insets），与 padding-top/padding-bottom 逐项镜像（BUG-2469：
        // 不再多扣一个字号）。基准是 --reader-viewport-height 不是 --page-height。
        // TODO-743：竖排 column-width 现包一层 max(<F>px, calc(...)) 坍塌地板。
        expect(
          css,
          contains(
            'column-width: max(${settings.fontSize.round()}px, calc(var(--reader-viewport-height, 100vh) - var(--reader-margin-top, ${settings.marginTop}vh) - var(--reader-margin-bottom, ${settings.marginBottom}vh) - var(--chrome-top-inset, 0px) - var(--chrome-bottom-inset, 0px)))',
          ),
        );
      },
    );

    test('horizontal paginated column-gap is the same fixed constant', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');

      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('column-gap: 22px !important;'));
      expect(css, isNot(contains('column-gap: calc(')));
      // 横排 turn 轴=scrollLeft；content-box 宽 = page-width 扣左右 padding(margin +
      // chrome-left/right-inset) 并夹字号地板（与 verticalColumnWidthCss / JS 同源）。
      expect(
        css,
        contains(
          'column-width: ${ReaderContentStyles.horizontalColumnWidthCss(marginLeftVw: settings.marginLeft, marginRightVw: settings.marginRight, fontSizePx: settings.fontSize.round())}',
        ),
      );
    });

    // TODO-1285：每页列数（pageColumns）根因修复。旧实现（TODO-729 遗留）只发
    // `column-count:N` 却把 column-width 钉死在整页 content-box —— CSS multicol 规范下并
    // 存时实际列数 = min(N, floor((content-box+gap)/(column-width+gap))) = min(N,1) = 1，
    // N 被整页列宽压成 1 列，「每页列数」永不生效（当年 headless 无法验证 → punt 成
    // 「留真机兜底」，实为坏结构）。正解：column-width 必须 = 单个子列宽 =
    // (content-box − (N−1)·gap)/N，浏览器才在 content-box 里正好排下 N 列；gap 仍固定
    // 22px（单量纲）。与 JS getScrollContext 的 pageStep = columnCount·(usedColW+gap) 成对，
    // N·(subW+gap) == content-box+gap，翻页网格不动（保 TODO-729/753/792 不变式）。
    test('TODO-1285 横排双页：column-count:2 + column-width 均分成子列宽', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');
      await settings.setPageSpread(ReaderPageSpread.double);

      final String css = ReaderContentStyles.css(settings: settings);
      expect(
        css,
        contains('column-count: 2 !important;'),
        reason: '每页列数 N 必须发 column-count:N',
      );
      // gap 仍固定常量（单量纲不变式）。
      expect(css, contains('column-gap: 22px !important;'));
      // 根因修复断言：column-width 必须均分成子列宽 (content-box − (N−1)·22px)/N，
      // 且子列宽地板与 JS getScrollContext 的字号下限对齐（B4）。
      final int fontFloor = settings.fontSize.round();
      final String base = ReaderContentStyles.horizontalColumnWidthCss(
        marginLeftVw: settings.marginLeft,
        marginRightVw: settings.marginRight,
        fontSizePx: fontFloor,
      );
      expect(
        css,
        contains(
          'column-width: max(${fontFloor}px, calc(($base - 22px) / 2)) !important;',
        ),
        reason: 'N=2：子列宽 = (content-box − 22px)/2，浏览器才排下 2 列',
      );
      // 防回归：绝不能退回「整页 content-box 当 column-width」的坏结构。
      expect(
        css,
        isNot(contains('column-width: $base !important;')),
        reason: '整页列宽会把 column-count:N 压成 1 列 → 每页列数失效（旧 bug）',
      );
    });

    test('TODO-1285 单双页=自动（无窗口信息时单页）：无 column-count、列宽仍整页', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');
      // 默认单双页 = 自动；css() 不带窗口信息时按单页排。
      final String css = ReaderContentStyles.css(settings: settings);
      expect(
        css,
        isNot(contains('column-count:')),
        reason: '单页不发 column-count',
      );
      // 单列列宽仍是整页 content-box（不再被除以 N）。
      final String base = ReaderContentStyles.horizontalColumnWidthCss(
        marginLeftVw: settings.marginLeft,
        marginRightVw: settings.marginRight,
        fontSizePx: settings.fontSize.round(),
      );
      expect(css, contains('column-width: $base !important;'));
      expect(css, isNot(contains(' / 2))')));
    });

    // 单双页（2026-11-07）：竖排双页是对开（一屏右页 + 左页，column-wrap），不再是
    // 旧「每页 N 列」那样上下叠 N 段。
    test('竖排双页 = 对开：不发 column-count，发 @supports column-wrap 对开几何', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('vertical-rl');
      await settings.setPageSpread(ReaderPageSpread.double);

      final String css = ReaderContentStyles.css(settings: settings);
      expect(
        css,
        isNot(contains('column-count: 2 !important;')),
        reason: '竖排双页不能退回上下两段',
      );
      expect(css, contains('@supports (column-wrap: wrap)'));
      expect(css, contains('column-wrap: wrap !important;'));
      // 竖排列高仍是整页 content-box（一列 = 一页），没有被均分。
      final String base = ReaderContentStyles.verticalColumnWidthCss(
        marginTopVh: settings.marginTop,
        marginBottomVh: settings.marginBottom,
        fontSizePx: settings.fontSize.round(),
      );
      expect(css, contains('column-width: $base !important;'));
    });

    test('旧版存下的 3、4 栏读出来是双页（不需要迁移）', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      await db.setPref('src:reader_fushi:page_columns', '4');
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      expect(settings.pageSpread, ReaderPageSpread.double);
      await settings.setWritingMode('horizontal-tb');
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('column-count: 2 !important;'));
      expect(css, isNot(contains('column-count: 4')));
    });

    // 直接单测 helper 的均分代数（不经整条 css 组装）。
    test('TODO-1285 columnWidthForColumns 均分代数（N≤1 原样、N≥2 均分）', () {
      const String base = 'calc(100px)';
      // N=0/1：原样返回（零行为变化）。
      expect(
        ReaderContentStyles.columnWidthForColumns(
          baseContentBoxCss: base,
          pageColumns: 0,
          columnGapPx: 22,
        ),
        base,
      );
      expect(
        ReaderContentStyles.columnWidthForColumns(
          baseContentBoxCss: base,
          pageColumns: 1,
          columnGapPx: 22,
        ),
        base,
      );
      // N=2：(base − 22px)/2。
      expect(
        ReaderContentStyles.columnWidthForColumns(
          baseContentBoxCss: base,
          pageColumns: 2,
          columnGapPx: 22,
        ),
        'max(1px, calc((calc(100px) - 22px) / 2))',
      );
      // N=4：(base − 66px)/4。
      expect(
        ReaderContentStyles.columnWidthForColumns(
          baseContentBoxCss: base,
          pageColumns: 4,
          columnGapPx: 22,
        ),
        'max(1px, calc((calc(100px) - 66px) / 4))',
      );
    });

    // TODO-1285（相邻页/列泄露根因修复）：headless Blink 实测 pageStep/列几何均正确、
    // 且分页 CSS 一直缺 column-fill（默认 balance）——分页 multicol 规范要求显式
    // column-fill:auto，否则按规范引擎可对每个 fragment 均摊列高 → 列不落 pageStep 网格
    // → 相邻页列露出。守卫：分页 body 必发 column-fill:auto（横排/竖排/单列都发）。
    test('TODO-1285 分页 multicol 必发 column-fill: auto（横排/竖排/单列）', () async {
      for (final ({String mode, ReaderPageSpread cols}) c
          in <({String mode, ReaderPageSpread cols})>[
            (mode: 'horizontal-tb', cols: ReaderPageSpread.double),
            (mode: 'vertical-rl', cols: ReaderPageSpread.double),
            (mode: 'horizontal-tb', cols: ReaderPageSpread.auto),
          ]) {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setWritingMode(c.mode);
        await settings.setPageSpread(c.cols);
        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains('column-fill: auto !important;'),
          reason:
              '分页 multicol（${c.mode} 单双页=${c.cols.name}）必须显式 column-fill:auto',
        );
      }
    });

    // TODO-1285（相邻页/列泄露根因修复其二·overflow 裁剪失效兜底）：截图实测证明——
    // 相邻页的列几何上落在 body 的 padding(页边距)带里，body{overflow:hidden} 裁不掉它，
    // 唯一遮住它的是 body 的 clip-path(paint 期特性，个别 WebView 不解析/滚动不重绘就漏)。
    // 兜底：在未被 body clip-path 裁剪的 html 上加 ::before 覆盖条，四边 border 宽 == body
    // 四边 padding、border-color=背景色、pointer-events:none、z-index 压正文之上但低于 caret。
    test('TODO-1285 分页 html::before 覆盖条：引擎无关遮 padding 泄露带', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');
      await settings.setPageSpread(ReaderPageSpread.double);
      final String css = ReaderContentStyles.css(settings: settings);

      expect(
        css,
        contains('html::before {'),
        reason: '分页必须发 html::before 覆盖条兜底 padding 泄露',
      );
      expect(css, contains('position: fixed !important;'));
      expect(
        css,
        contains('pointer-events: none !important;'),
        reason: '覆盖条不得拦截选词/点按',
      );
      // TODO-1285 + B1 + B3：横排翻页轴为 X（左右遮相邻列，行尾让出 columnGapPx 给悬挂标点、
      // 行首让出 8px 对称字形余量且不侵入 --chrome-left/right-inset）；Y 交叉轴无相邻列，
      // 仅遮 --chrome-top/bottom-inset，释放上下用户页边距给注音/着重号/上下伸字形。
      final String leftInset =
          'calc(var(--reader-margin-left, ${settings.marginLeft}vw) + var(--chrome-left-inset, 0px))';
      final String rightInset =
          'calc(var(--reader-margin-right, ${settings.marginRight}vw) + var(--chrome-right-inset, 0px))';
      expect(
        css,
        contains('border-top-width: var(--chrome-top-inset, 0px) !important;'),
      );
      expect(
        css,
        contains(
          'border-right-width: max(var(--chrome-right-inset, 0px), calc($rightInset - ${ReaderLayoutDefaults.columnGapPx}px)) !important;',
        ),
      );
      expect(
        css,
        contains(
          'border-bottom-width: var(--chrome-bottom-inset, 0px) !important;',
        ),
      );
      expect(
        css,
        contains(
          'border-left-width: max(var(--chrome-left-inset, 0px), calc($leftInset - 8px)) !important;',
        ),
      );
      // 覆盖条色 == 页背景色（不透明覆盖泄露文字）。
      expect(css, contains('html::before {'));
      // z-index 必须低于 caret（2147483646）以免遮住焦点/查词 caret。
      expect(css, contains('z-index: 2147483000 !important;'));
    });

    // BUG-3518 + B1：悬挂标点（两端对齐关时注入 hanging-punctuation）行尾释放完整列间距；
    // 两端对齐开（不悬挂）时翻页轴两端保留对称 8px 字形溢出余量（远小于 22px 列间距，零相邻页泄露）；
    // 竖排单条交叉轴（左右）仅裁剪硬件安全区，释放左右用户边距防止首列振假名/下划线被切。
    test('BUG-3518 + B1 行尾让出列间距给悬挂标点、交叉轴释放用户页边距', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('vertical-rl');
      const String gap = '${ReaderLayoutDefaults.columnGapPx}px';
      final String bottom =
          'calc(var(--reader-margin-bottom, ${settings.marginBottom}vh) + var(--chrome-bottom-inset, 0px))';
      final String revealed =
          'max(var(--chrome-bottom-inset, 0px), calc($bottom - $gap))';
      final String justifiedBleed =
          'max(var(--chrome-bottom-inset, 0px), calc($bottom - 8px))';
      String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('hanging-punctuation: allow-end'));
      expect(css, contains('border-bottom-width: $revealed !important;'));
      expect(
        css,
        contains('$revealed var(--chrome-left-inset, 0px)'),
        reason: 'body clip-path 的下边与遮罩条一致，且左侧交叉轴仅裁硬件安全区',
      );
      expect(
        css,
        contains(
          'border-right-width: var(--chrome-right-inset, 0px) !important;',
        ),
        reason: '竖排单条右侧为交叉轴，无相邻列，释放右边距防首列振假名/着重号被切',
      );

      await settings.setEnableTextJustification(true);
      css = ReaderContentStyles.css(settings: settings);
      expect(css, isNot(contains('hanging-punctuation: allow-end')));
      expect(
        css,
        contains('border-bottom-width: $justifiedBleed !important;'),
        reason: '两端对齐时翻页轴行尾保留对称 8px 字形溢出余量（仍在 22px 列间距内零泄露）',
      );
    });

    // 覆盖条只属分页：连续模式不发 html::before（避免连续滚动被 padding 条错遮）。
    test('TODO-1285 连续模式不发 html::before 覆盖条', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');
      await settings.setViewMode(ReaderViewMode.continuous);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(
        css,
        isNot(contains('html::before {')),
        reason: '连续模式不是分页 padding 泄露模型，不应发覆盖条',
      );
    });
  });

  group('ReaderContentStyles themed scrollbar', () {
    test('emits webkit scrollbar rules with a transparent track', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('::-webkit-scrollbar'));
      expect(css, contains('::-webkit-scrollbar-thumb'));
      expect(css, contains('::-webkit-scrollbar-track'));
      expect(css, contains('scrollbar-width: thin;'));
    });

    test(
      'thumb colour follows the theme text colour (dark theme → light thumb)',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'dark-theme',
        );
        // dark-theme textColor is rgba(255, 255, 255, 0.6); the thumb must reuse it.
        expect(
          css,
          contains('scrollbar-color: rgba(255, 255, 255, 0.6) transparent;'),
        );
        expect(css, contains('background-color: rgba(255, 255, 255, 0.6);'));
      },
    );

    test(
      'thumb colour follows a light theme text colour (ecru → dark thumb)',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'ecru-theme',
        );
        // ecru-theme textColor is rgba(0, 0, 0, 0.87).
        expect(
          css,
          contains('scrollbar-color: rgba(0, 0, 0, 0.87) transparent;'),
        );
      },
    );

    // The native WebView2 Fluent overlay scrollbar ignores ::-webkit-scrollbar
    // and follows the UA color-scheme. Pin it to the reader theme so it flips
    // light/dark with the book background instead of the OS.
    test('light themes pin color-scheme: light', () async {
      final ReaderSettings settings = await _defaultSettings();
      for (final String theme in <String>['ecru-theme', 'water-theme']) {
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: theme,
        );
        expect(css, contains('color-scheme: light;'), reason: theme);
      }
    });

    test('dark themes pin color-scheme: dark', () async {
      final ReaderSettings settings = await _defaultSettings();
      for (final String theme in <String>[
        'gray-theme',
        'dark-theme',
        'black-theme',
      ]) {
        final String css = ReaderContentStyles.css(
          settings: settings,
          themeOverride: theme,
        );
        expect(css, contains('color-scheme: dark;'), reason: theme);
      }
    });

    test(
      'custom theme derives color-scheme from background luminance',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String darkCss = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'custom-theme',
          customBg: '#101015',
          customFg: '#eeeeee',
        );
        expect(darkCss, contains('color-scheme: dark;'));

        final String lightCss = ReaderContentStyles.css(
          settings: settings,
          themeOverride: 'custom-theme',
          customBg: '#FAF0E6',
          customFg: '#222222',
        );
        expect(lightCss, contains('color-scheme: light;'));
      },
    );
  });

  group('ReaderContentStyles negative margin clamping', () {
    test('negative margins are clamped to 0 in padding CSS', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setMarginTop(-5);
      await settings.setMarginBottom(-3);
      await settings.setMarginLeft(-2);
      await settings.setMarginRight(-4);

      final String css = ReaderContentStyles.css(settings: settings);
      // Negative values must not appear in padding declarations
      expect(css, isNot(contains('padding: -')));
      expect(css, isNot(contains('padding-top: calc(-')));
      expect(css, isNot(contains('padding-bottom: calc(-')));
      // TODO-729：column-gap 现在是固定常量，天然不可能为负。
      expect(css, contains('column-gap: 22px !important;'));
      // column-width(content-box) 也不得出现负 padding 项（margin 已 clamp 到 0）。
      // TODO-734：竖排基准现为 --reader-viewport-height。
      expect(
        css,
        isNot(
          contains(
            'column-width: calc(var(--reader-viewport-height, 100vh) - -',
          ),
        ),
      );
    });

    test('overflow-wrap: anywhere is present in body', () async {
      final ReaderSettings settings = await _defaultSettings();
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('overflow-wrap: anywhere'));
    });
  });

  // TODO-362（PR#3 响应式页边距）：①左右默认各 2% 留白（每行变窄）；上下默认 0%。
  // ②竖排/横排底部预留必须跟随 settings.fontSize，禁止退化成硬编码常量（防止大字号
  // 正文被底栏遮挡的回归）。
  group('TODO-362 responsive page margins', () {
    test(
      'default left/right margin is 2%, top/bottom 0% (single source)',
      () async {
        // ReaderSettings 默认是单一真相，source 的 fallback 默认引用它。
        expect(ReaderSettings.defaultMarginLeftPercent, 2);
        expect(ReaderSettings.defaultMarginRightPercent, 2);
        expect(ReaderSettings.defaultMarginTopPercent, 0);
        expect(ReaderSettings.defaultMarginBottomPercent, 0);

        final ReaderSettings settings = await _defaultSettings();
        expect(settings.marginLeft, 2);
        expect(settings.marginRight, 2);
        expect(settings.marginTop, 0);
        expect(settings.marginBottom, 0);
      },
    );

    test('reading a default margin writes the 2% default through to the DB '
        '(existing users get 2% on first open)', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();

      // 触发 getter → _get 把默认值写回 DB。
      expect(settings.marginLeft, 2);
      expect(settings.marginRight, 2);

      final Map<String, String> prefs = await db.getAllPrefs();
      expect(prefs['src:reader_fushi:margin_left'], '2.0');
      expect(prefs['src:reader_fushi:margin_right'], '2.0');
    });

    test(
      'default css emits viewport-backed margin vars on all four sides',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'padding: var(--reader-margin-top, 0.0vh) '
            'var(--reader-margin-right, 2.0vw) '
            'var(--reader-margin-bottom, 0.0vh) '
            'var(--reader-margin-left, 2.0vw) !important;',
          ),
        );
      },
    );

    test(
      'normalizeMarginPercent clamps to [0, 50] and maps non-finite to 0',
      () {
        expect(ReaderSettings.normalizeMarginPercent(-3), 0);
        expect(ReaderSettings.normalizeMarginPercent(60), 50);
        expect(ReaderSettings.normalizeMarginPercent(12), 12);
        expect(ReaderSettings.normalizeMarginPercent(double.nan), 0);
        expect(ReaderSettings.normalizeMarginPercent(double.infinity), 0);
      },
    );

    // ② 回归守卫（BUG-2469 改写）：底部 padding 只含页边距 + chrome inset，**不再**
    // 多留一个字号或旧的 22px 常量——那是 TODO-734 之前列高建在 V+O 上的配对项，基准
    // 改纯 V 后只剩一条空带。把字号抬到 128 断言 padding-bottom / column-width 都不含它。
    test('vertical bottom reserve has no font-size band (BUG-2469)', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('vertical-rl');
      await settings.setFontSize(128);

      final String css = ReaderContentStyles.css(settings: settings);
      // 分页竖排 padding-bottom = 页边距 + chrome inset，不含字号。
      expect(
        css,
        contains(
          'padding-bottom: calc(var(--reader-margin-bottom, ${settings.marginBottom}vh) + var(--chrome-bottom-inset, 0px))',
        ),
      );
      expect(css, isNot(contains('+ 128px + var(--chrome-bottom-inset')));
      // TODO-729：gap 固定 22px。TODO-734：基准改为 --reader-viewport-height(纯 V)。
      // 列高 = V − 上下页边距 − chrome inset；128px 只作 TODO-743 坍塌地板。
      // TODO-743：max(128px, calc(...)) 坍塌地板；宽裕视口下 max 取 calc，零变化。
      expect(
        css,
        contains(
          'column-width: max(128px, calc(var(--reader-viewport-height, 100vh) - var(--reader-margin-top, ${settings.marginTop}vh) - var(--reader-margin-bottom, ${settings.marginBottom}vh) - var(--chrome-top-inset, 0px) - var(--chrome-bottom-inset, 0px)))',
        ),
      );
      // column-gap 固定常量，不再把 fontSize 塞进去。
      expect(css, contains('column-gap: 22px !important;'));
      // 防回归：底部预留(padding-bottom)绝不能退化成 22px（旧 bottomOverlapPx 常量）。
      expect(css, isNot(contains('+ 22px + var(--chrome-bottom-inset')));
    });

    test(
      'horizontal bottom reserve has no font-size band either (BUG-2469)',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setWritingMode('horizontal-tb');
        await settings.setFontSize(96);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'padding-bottom: calc(var(--reader-margin-bottom, ${settings.marginBottom}vh) + var(--chrome-bottom-inset, 0px))',
          ),
        );
        expect(css, isNot(contains('+ 96px + var(--chrome-bottom-inset')));
      },
    );

    test('source margin getters fall back to the 2% defaults', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      ReaderFushiSource.readerSettings = settings;
      addTearDown(() => ReaderFushiSource.readerSettings = null);

      expect(ReaderFushiSource.instance.readerMarginLeft, 2);
      expect(ReaderFushiSource.instance.readerMarginRight, 2);
      expect(ReaderFushiSource.instance.readerMarginTop, 0);
      expect(ReaderFushiSource.instance.readerMarginBottom, 0);
    });

    test('source margin setters normalize out-of-range input', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      ReaderFushiSource.readerSettings = settings;
      addTearDown(() => ReaderFushiSource.readerSettings = null);

      await ReaderFushiSource.instance.setReaderMarginLeft(99);
      await ReaderFushiSource.instance.setReaderMarginRight(-10);
      expect(ReaderFushiSource.instance.readerMarginLeft, 50);
      expect(ReaderFushiSource.instance.readerMarginRight, 0);
    });
  });

  group('ReaderFushiSource live settings callbacks', () {
    test('style setting writes trigger the live callback', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      ReaderFushiSource.readerSettings = settings;
      addTearDown(() => ReaderFushiSource.readerSettings = null);

      int calls = 0;
      ReaderFushiSource.onSettingsChangedLive = () => calls++;
      addTearDown(() => ReaderFushiSource.onSettingsChangedLive = null);

      await ReaderFushiSource.instance.setReaderFontSize(25);
      await ReaderFushiSource.instance.setReaderPrioritizeReaderStyles(true);
      await ReaderFushiSource.instance.addCustomFont(name: 'Test Font');

      expect(calls, 3);
    });
  });

  group('ReaderContentStyles vertical-only CSS probes (T1)', () {
    Future<ReaderSettings> verticalSettings() async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('vertical-rl');
      return settings;
    }

    Future<ReaderSettings> horizontalSettings() async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode('horizontal-tb');
      return settings;
    }

    test(
      'vertical upright orientation emits text-orientation: upright',
      () async {
        final ReaderSettings settings = await verticalSettings();
        await settings.setVerticalTextOrientation('upright');
        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('text-orientation: upright;'));
        expect(css, isNot(contains('text-orientation: mixed;')));
      },
    );

    test('vertical mixed orientation emits text-orientation: mixed', () async {
      final ReaderSettings settings = await verticalSettings();
      await settings.setVerticalTextOrientation('mixed');
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('text-orientation: mixed;'));
      expect(css, isNot(contains('text-orientation: upright;')));
    });

    test('vertical kerning ON emits font-kerning: normal', () async {
      final ReaderSettings settings = await verticalSettings();
      await settings.setEnableVerticalFontKerning(true);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('font-kerning: normal !important;'));
    });

    test('vertical kerning OFF omits font-kerning declaration', () async {
      final ReaderSettings settings = await verticalSettings();
      await settings.setEnableVerticalFontKerning(false);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, isNot(contains('font-kerning')));
    });

    test('vertical VPAL ON emits font-feature-settings vpal 1', () async {
      final ReaderSettings settings = await verticalSettings();
      await settings.setEnableFontVPAL(true);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains("font-feature-settings: 'vpal' 1 !important;"));
    });

    test('vertical VPAL OFF omits vpal feature setting', () async {
      final ReaderSettings settings = await verticalSettings();
      await settings.setEnableFontVPAL(false);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, isNot(contains('vpal')));
    });

    test(
      'horizontal-tb gates out all three even with every toggle ON',
      () async {
        final ReaderSettings settings = await horizontalSettings();
        await settings.setVerticalTextOrientation('upright');
        await settings.setEnableVerticalFontKerning(true);
        await settings.setEnableFontVPAL(true);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('horizontal-tb'));
        expect(css, isNot(contains('text-orientation')));
        expect(css, isNot(contains('font-kerning')));
        expect(css, isNot(contains('vpal')));
      },
    );
  });
  // TODO-810：手机竖排书顶部 notch（摄像头）区漏出上一页文字。根因=WebView 是 Positioned.fill
  // 全铺 edge-to-edge，notch 遮挡只靠 body 透明 padding-top（=var(--chrome-top-inset)）腾出物理区，
  // 没有真实裁剪；竖排翻页轴=纵向 scrollTop 与顶部安全带同轴，上一页文字滚经透明带落入 notch 可见。
  // 修复=在 body 上加 clip-path: inset(...) 在顶/底 inset 带处真实裁掉滚入的文字（横竖排同生效，
  // 横排顶带本无字故无副作用；不动高度/pageStep/column-width/scrollTop 几何）。
  // 此守卫锁住分页+连续两模式 body 块都含 clip-path 且引用 --chrome-top-inset（撤回即红）。
  group('TODO-810 notch clip-path guards', () {
    test(
      'paginated body clips top/bottom inset bands via clip-path inset',
      () async {
        final ReaderSettings settings = await _defaultSettings();
        // Default is paginated mode (vertical-rl).
        final String css = ReaderContentStyles.css(settings: settings);
        // TODO-810 + B1 + B3：翻页轴上下保 notch 与相邻列裁剪，交叉轴左右仅裁硬件安全区。
        expect(
          css,
          contains('clip-path: inset(max(var(--chrome-top-inset, 0px),'),
          reason: '竖排分页 body clip-path 必须在顶部 notch 与相邻列带硬裁',
        );
        expect(
          css,
          contains('var(--chrome-top-inset, 0px)'),
          reason: 'clip 顶边须含 chrome-top（防 notch 滚入）',
        );
        expect(
          css,
          contains('var(--chrome-bottom-inset, 0px)'),
          reason: 'clip 底边须含 chrome-bottom',
        );
        expect(
          css,
          contains('var(--chrome-left-inset, 0px)'),
          reason: 'clip 左边须含 chrome-left（横屏安全区）',
        );
        expect(
          css,
          contains('var(--chrome-right-inset, 0px)'),
          reason: 'clip 右边须含 chrome-right（横屏安全区）',
        );
      },
    );

    test(
      'continuous body clips top/bottom/left/right inset bands via clip-path inset',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(ReaderViewMode.continuous);

        final String css = ReaderContentStyles.css(settings: settings);
        expect(
          css,
          contains(
            'clip-path: inset(var(--chrome-top-inset, 0px) var(--chrome-right-inset, 0px) ',
          ),
          reason: '连续 body 同样在四边硬件安全区 / chrome inset 带硬裁',
        );
        expect(css, contains('var(--chrome-bottom-inset, 0px)'));
        expect(css, contains('var(--chrome-left-inset, 0px)) !important;'));
      },
    );

    test(
      'vertical paginated still clips (notch leak path is vertical)',
      () async {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setWritingMode('vertical-rl');

        final String css = ReaderContentStyles.css(settings: settings);
        // TODO-810 + B1：竖排分页 clip 顶边下界为 chrome-top-inset 防 notch 滚入。
        expect(
          css,
          contains('clip-path: inset(max(var(--chrome-top-inset, 0px),'),
        );
        expect(css, contains('var(--chrome-top-inset, 0px)'));
      },
    );
  });

  // TODO-718（真机铁证·2026-06-25）：连续模式隐藏溢出轴只能放 html，不能放 body。
  // 放 body 会触发 CSS「一轴非 visible→另一轴算 auto」使 body 成为滚动容器，
  // scrollingElement/root 与真实 window 滚动器错位 → 横排滚轮跳章+进度卡 0.34%、
  // 竖排恢复(scrollToCharOffset 写 root.scrollLeft)幽灵→视口留章首。守卫两种写向。
  group('TODO-718 连续溢出轴只放 html（防 body 成滚动容器回归）', () {
    Future<String> continuousCss(String writingMode) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setViewMode(ReaderViewMode.continuous);
      await settings.setWritingMode(writingMode);
      return ReaderContentStyles.css(settings: settings);
    }

    test('横排连续：overflow-x:hidden 在 html{}、不在 html, body{}', () async {
      final String css = await continuousCss('horizontal-tb');
      expect(
        css,
        contains('html {\n  overflow-x: hidden !important;\n}'),
        reason: 'overflow-x:hidden 必须只放 html',
      );
      expect(
        css,
        isNot(contains('html, body {\n  overflow-x: hidden')),
        reason: 'overflow-x:hidden 绝不能放 body（否则 body 成滚动容器→滚轮跳章/进度卡）',
      );
    });

    test('竖排连续：overflow-y:hidden 在 html{}、不在 html, body{}', () async {
      final String css = await continuousCss('vertical-rl');
      expect(
        css,
        contains('html {\n  overflow-y: hidden !important;\n}'),
        reason: 'overflow-y:hidden 必须只放 html',
      );
      expect(
        css,
        isNot(contains('html, body {\n  overflow-y: hidden')),
        reason: 'overflow-y:hidden 绝不能放 body（否则恢复 root.scrollLeft 幽灵→视口留章首）',
      );
    });
  });

  group('BUG-2015 连续模式章末操作留白', () {
    test('横排沿 block 轴预留 36vh，分页模式不注入', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setWritingMode('horizontal-tb');
      await settings.setViewMode(ReaderViewMode.continuous);
      final String continuous = ReaderContentStyles.css(settings: settings);
      expect(continuous, contains('body::after {'));
      expect(continuous, contains('block-size: 36vh !important;'));

      await settings.setViewMode(ReaderViewMode.paginated);
      final String paginated = ReaderContentStyles.css(settings: settings);
      // B4 后全引擎分页模式注入 1px 强制分栏哨兵，但绝不注入连续模式的 36vh 尾部操作留白。
      expect(paginated, isNot(contains('block-size: 36vh')));
    });

    test('竖排沿 block 轴预留 36vw', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setWritingMode('vertical-rl');
      await settings.setViewMode(ReaderViewMode.continuous);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('block-size: 36vw !important;'));
      expect(css, contains('inline-size: 100% !important;'));
      expect(css, contains('pointer-events: none !important;'));
    });
  });

  // TODO-861①（段落间距）：纯 CSS，按书写轴选 margin 轴，=0 不注入。
  group('TODO-861① paragraph spacing CSS', () {
    test('横排 paragraphSpacing>0 注入 top/bottom margin', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setWritingMode('horizontal-tb');
      await settings.setParagraphSpacing(1.5);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('margin-top: 1.5em !important;'));
      expect(css, contains('margin-bottom: 1.5em !important;'));
      expect(css, isNot(contains('margin-right: 1.5em')));
    });

    test('竖排 paragraphSpacing>0 注入 left/right margin', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setWritingMode('vertical-rl');
      await settings.setParagraphSpacing(2.0);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('margin-right: 2.0em !important;'));
      expect(css, contains('margin-left: 2.0em !important;'));
      expect(css, isNot(contains('margin-top: 2.0em')));
    });

    test('paragraphSpacing=0 不注入任何 p{margin', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setParagraphSpacing(0);
      final String css = ReaderContentStyles.css(settings: settings);
      // =0 时段距分支返回空串：margin-top/bottom/left/right 任一段距注入都不应出现。
      expect(css, isNot(contains('margin-top: 0.0em')));
      expect(css, isNot(contains('margin-right: 0.0em')));
    });
  });

  // TODO-861④（图片防剧透）：blurImages=true 注入 .blurred filter、false 不注入。
  group('TODO-861④ blur images CSS', () {
    test('blurImages=true 注入 .blurred 的 24px 模糊', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setBlurImages(true);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, contains('img.block-img.blurred'));
      expect(css, contains('filter: blur(24px) !important;'));
      expect(css, contains('clip-path: inset(0) !important;'));
    });

    test('blurImages=false 不注入 .blurred 规则', () async {
      final ReaderSettings settings = await _defaultSettings();
      await settings.setBlurImages(false);
      final String css = ReaderContentStyles.css(settings: settings);
      expect(css, isNot(contains('.blurred')));
      expect(css, isNot(contains('filter: blur(24px)')));
    });
  });

  // 单双页设置写穿守卫——UI onChanged → source.setReaderPageSpread →
  // ReaderSettings.setPageSpread → preferences 表 `page_columns`（键冻结沿用旧「每页列数」）。
  group('单双页写穿 DB', () {
    test('setPageSpread 写穿 preferences 且 getter 反读一致', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();

      expect(settings.pageSpread, ReaderPageSpread.auto, reason: '默认自动');
      await settings.setPageSpread(ReaderPageSpread.double);
      expect(settings.pageSpread, ReaderPageSpread.double);

      final Map<String, String> prefs = await db.getAllPrefs();
      expect(
        prefs['src:reader_fushi:page_columns'],
        '2',
        reason: '单双页必须落到 preferences 表（写穿，沿用 page_columns 键）',
      );

      // 独立实例重新从 DB 加载（真持久化，非内存态）。
      final ReaderSettings reloaded = ReaderSettings(db);
      await reloaded.refreshFromDb();
      expect(reloaded.pageSpread, ReaderPageSpread.double);

      await reloaded.setPageSpread(ReaderPageSpread.single);
      expect((await db.getAllPrefs())['src:reader_fushi:page_columns'], '1');
    });

    test('source.setReaderPageSpread 经 ReaderSettings 写穿并反读', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      ReaderFushiSource.readerSettings = settings;
      addTearDown(() => ReaderFushiSource.readerSettings = null);

      await ReaderFushiSource.instance.setReaderPageSpread(
        ReaderPageSpread.single,
      );
      expect(
        ReaderFushiSource.instance.readerPageSpread,
        ReaderPageSpread.single,
      );
      final Map<String, String> prefs = await db.getAllPrefs();
      expect(prefs['src:reader_fushi:page_columns'], '1');
    });
  });
}
