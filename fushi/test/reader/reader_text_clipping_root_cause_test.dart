import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_status_bar.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

Future<ReaderSettings> _makeSettings({
  String writingMode = 'vertical-rl',
  ReaderViewMode viewMode = ReaderViewMode.paginated,
  ReaderPageSpread spread = ReaderPageSpread.single,
  bool justified = false,
  String furiganaMode = 'off',
  double marginTop = 4,
  double marginBottom = 4,
  double marginLeft = 5,
  double marginRight = 5,
}) async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final ReaderSettings settings = ReaderSettings(db);
  await settings.refreshFromDb();
  await settings.setWritingMode(writingMode);
  await settings.setViewMode(viewMode);
  await settings.setPageSpread(spread);
  await settings.setEnableTextJustification(justified);
  await settings.setFuriganaMode(furiganaMode);
  await settings.setMarginTop(marginTop);
  await settings.setMarginBottom(marginBottom);
  await settings.setMarginLeft(marginLeft);
  await settings.setMarginRight(marginRight);
  return settings;
}

String _ruleBody(String css, String selector) {
  final Iterable<RegExpMatch> matches = RegExp(
    '(?:^|\\n)${RegExp.escape(selector)} \\{',
  ).allMatches(css);
  expect(matches, isNotEmpty, reason: 'missing CSS rule "$selector {"');
  final StringBuffer out = StringBuffer();
  for (final RegExpMatch match in matches) {
    final int contentStart = match.end;
    final int end = css.indexOf('}', contentStart);
    expect(
      end,
      greaterThan(contentStart),
      reason: 'unclosed CSS rule "$selector {"',
    );
    out.writeln(css.substring(contentStart, end));
  }
  return out.toString();
}

void main() {
  group('B1 + B3: cross-axis unclipping, turn-axis bleed, horizontal insets', () {
    test('horizontal-tb paginated unclips Y user margins & grants X bleed', () async {
      final ReaderSettings settings = await _makeSettings(
        writingMode: 'horizontal-tb',
      );
      final String css = ReaderContentStyles.css(settings: settings);
      final String body = _ruleBody(css, 'body');
      final String before = _ruleBody(css, 'html::before');

      // Horizontal safe area propagated into padding and column-width.
      expect(
        body,
        contains(
          'padding-left: calc(var(--reader-margin-left, 5.0vw) + var(--chrome-left-inset, 0px)) !important;',
        ),
      );
      expect(
        body,
        contains(
          'padding-right: calc(var(--reader-margin-right, 5.0vw) + var(--chrome-right-inset, 0px)) !important;',
        ),
      );
      expect(body, contains('var(--chrome-left-inset, 0px)'));
      expect(body, contains('var(--chrome-right-inset, 0px)'));

      // Y cross axis clips ONLY hardware chrome inset (user marginTop/Bottom unclipped).
      expect(
        before,
        contains('border-top-width: var(--chrome-top-inset, 0px) !important;'),
      );
      expect(
        before,
        contains(
          'border-bottom-width: var(--chrome-bottom-inset, 0px) !important;',
        ),
      );
      // X turn axis: inline-start has 8px symmetric overhang bleed, inline-end has 22px hanging-punctuation reveal.
      expect(
        before,
        contains(
          'border-left-width: max(var(--chrome-left-inset, 0px), calc(calc(var(--reader-margin-left, 5.0vw) + var(--chrome-left-inset, 0px)) - 8px)) !important;',
        ),
      );
      expect(
        before,
        contains(
          'border-right-width: max(var(--chrome-right-inset, 0px), calc(calc(var(--reader-margin-right, 5.0vw) + var(--chrome-right-inset, 0px)) - 22px)) !important;',
        ),
      );
    });

    test(
      'vertical-rl single-strip paginated unclips X user margins & grants Y bleed',
      () async {
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'vertical-rl',
          spread: ReaderPageSpread.single,
        );
        final String css = ReaderContentStyles.css(settings: settings);
        final String before = _ruleBody(css, 'html::before');

        // X cross axis: only hardware insets clipped (never slices right-edge <rt> or left-edge underlines).
        expect(
          before,
          contains(
            'border-right-width: var(--chrome-right-inset, 0px) !important;',
          ),
        );
        expect(
          before,
          contains(
            'border-left-width: var(--chrome-left-inset, 0px) !important;',
          ),
        );
        // Y turn axis: top grants 8px bleed clamped at chrome-top-inset; bottom grants 22px hanging reveal.
        expect(
          before,
          contains(
            'border-top-width: max(var(--chrome-top-inset, 0px), calc(calc(var(--reader-margin-top, 4.0vh) + var(--chrome-top-inset, 0px)) - 8px)) !important;',
          ),
        );
        expect(
          before,
          contains(
            'border-bottom-width: max(var(--chrome-bottom-inset, 0px), calc(calc(var(--reader-margin-bottom, 4.0vh) + var(--chrome-bottom-inset, 0px)) - 22px)) !important;',
          ),
        );
      },
    );

    test(
      'vertical-rl two-page spread masks X turn axis & releases Y cross axis inside @supports',
      () async {
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'vertical-rl',
          spread: ReaderPageSpread.double,
        );
        final String css = ReaderContentStyles.css(
          settings: settings,
          spreadLayout: ReaderSpreadLayout.verticalDouble,
        );
        final int spreadAt = css.indexOf('@supports (column-wrap: wrap) {');
        expect(spreadAt, isNonNegative);
        final String spreadBlock = css.substring(spreadAt);

        expect(
          spreadBlock,
          contains(
            'border-top-width: var(--chrome-top-inset, 0px) !important;',
          ),
        );
        expect(
          spreadBlock,
          contains(
            'border-bottom-width: var(--chrome-bottom-inset, 0px) !important;',
          ),
        );
        expect(
          spreadBlock,
          contains(
            'border-right-width: max(var(--chrome-right-inset, 0px), calc(calc(var(--reader-margin-right, 5.0vw) + var(--chrome-right-inset, 0px)) - 8px)) !important;',
          ),
        );
        expect(
          spreadBlock,
          contains(
            'border-left-width: max(var(--chrome-left-inset, 0px), calc(calc(var(--reader-margin-left, 5.0vw) + var(--chrome-left-inset, 0px)) - 8px)) !important;',
          ),
        );
        expect(
          spreadBlock,
          contains(
            '- var(--chrome-left-inset, 0px) - var(--chrome-right-inset, 0px) - 22px) / 2)) !important;',
          ),
        );
      },
    );

    test(
      'WebKit paginated ruby reserve extends to headings, lists, blockquotes and leaf divs',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'vertical-rl',
        );
        final String css = ReaderContentStyles.css(settings: settings);
        expect(css, contains('h1,\nh2,\nh3,\nh4,\nh5,\nh6,\nli,\nblockquote,'));
        expect(
          css,
          contains(
            'div:where(:not(.block-img-wrapper):not(#fushi-flow-lead):not(:has(> div, > p, > section, > article, > ul, > ol, > table, > blockquote))),',
          ),
        );
      },
    );

    test(
      'continuous CSS carries horizontal safe-area insets and vertical hanging-punctuation breathing room',
      () async {
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'vertical-rl',
          viewMode: ReaderViewMode.continuous,
        );
        final String css = ReaderContentStyles.css(settings: settings);
        final String body = _ruleBody(css, 'body');
        expect(
          body,
          contains(
            'padding-left: calc(var(--reader-margin-left, 5.0vw) + var(--chrome-left-inset, 0px)) !important;',
          ),
        );
        expect(
          body,
          contains(
            'padding-right: calc(var(--reader-margin-right, 5.0vw) + var(--chrome-right-inset, 0px)) !important;',
          ),
        );
        expect(
          body,
          contains(
            'clip-path: inset(var(--chrome-top-inset, 0px) var(--chrome-right-inset, 0px) '
            'max(0px, calc(var(--chrome-bottom-inset, 0px) - max(0px, 22px - var(--reader-margin-bottom, 4.0vh)))) '
            'var(--chrome-left-inset, 0px)) !important;',
          ),
        );
      },
    );

    test('setChromeInsetsInvocation forwards all four safe-area insets', () {
      expect(
        ReaderPaginationScripts.setChromeInsetsInvocation(48, 34, 44, 16),
        'window.fushiReader && window.fushiReader.setChromeInsets(48.0, 34.0, 44.0, 16.0)',
      );
      expect(
        ReaderPaginationScripts.setChromeInsetsInvocation(48, 34),
        'window.fushiReader && window.fushiReader.setChromeInsets(48.0, 34.0, 0.0, 0.0)',
      );
    });
  });

  group('B2: paragraph flow & atomic media break-inside', () {
    test(
      'paragraphs allow column breaks with orphans/widows while atomic media avoid breaks',
      () async {
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'horizontal-tb',
        );
        final String css = ReaderContentStyles.css(settings: settings);
        final String pRule = _ruleBody(css, 'p');

        expect(pRule, contains('break-inside: auto !important;'));
        expect(
          pRule,
          contains('-webkit-column-break-inside: auto !important;'),
        );
        expect(pRule, contains('orphans: 2;'));
        expect(pRule, contains('widows: 2;'));
        expect(pRule, isNot(contains('break-inside: avoid')));

        for (final String selector in <String>[
          'img.block-img',
          '.block-img-wrapper',
          'figure',
          'svg',
        ]) {
          expect(
            _ruleBody(css, selector),
            contains('break-inside: avoid !important;'),
            reason: '$selector must remain atomic',
          );
        }
      },
    );
  });

  group('B4: scroll-end sentinel on all engines & floor viewport sizing', () {
    test(
      'Blink platforms emit 1px break-before: column sentinel in paginated',
      () async {
        for (final TargetPlatform platform in <TargetPlatform>[
          TargetPlatform.android,
          TargetPlatform.windows,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final ReaderSettings settings = await _makeSettings(
            writingMode: 'horizontal-tb',
          );
          final String css = ReaderContentStyles.css(settings: settings);
          final String after = _ruleBody(css, 'body::after');
          expect(after, contains('block-size: 1px !important;'));
          expect(after, contains('break-before: column !important;'));
        }
      },
    );

    test(
      'ReaderEngineConfig floors fractional dartPageWidth/Height and defaults horizontal insets to 0',
      () {
        const ReaderEngineConfig config = ReaderEngineConfig(
          navigationGeneration: 1,
          viewMode: ReaderViewMode.paginated,
          vnClickAdvance: false,
          scanNonJapaneseText: true,
          hoverAutoLookup: false,
          highlightOnTap: true,
          showChrome: true,
          debugLogging: false,
          swipeDistThreshold: 44,
          swipeFastDistThreshold: 22,
          swipeFastVelocity: 300,
          wheelGestureQuietMs: 300,
          continuousTurnPullPx: 80,
          continuousTurnPinMidGesture: false,
          furiganaMode: 'off',
          caretColor: '#000',
          caretInsetTop: 0,
          caretInsetBottom: 0,
          initialProgress: 0,
          initialCharOffset: -1,
          initialCharOffsetEnd: -1,
          initialFragment: null,
          chromeTopInset: 48,
          chromeBottomInset: 34,
          chromeLeftInset: 44,
          chromeRightInset: 12,
          dartPageWidth: 393.8,
          dartPageHeight: 852.9,
          marginTop: 2,
          marginBottom: 2,
          marginLeft: 3,
          marginRight: 3,
          blurImages: false,
          revealedKeys: <String>[],
          perfTraceEnabled: false,
          vnRevealSpeed: 0,
          vnScreenMode: 'sentences',
          vnSentencesPerScreen: 1,
          vnPreserveDialogue: true,
          vnMergeCrossScreenSentenceAudioCues: false,
        );
        final Map<String, Object?> json = config.toJson();
        expect(json['dartPageWidth'], 393);
        expect(json['dartPageHeight'], 852);
        expect(json['chromeLeftInset'], 44.0);
        expect(json['chromeRightInset'], 12.0);
      },
    );
  });

  group(
    'B5: VN layout eliminates double vertical margins & supports scrolling fallback',
    () {
      test(
        'VN CSS separates stage chrome insets from screen user margins',
        () async {
          final ReaderSettings settings = await _makeSettings(
            writingMode: 'vertical-rl',
            viewMode: ReaderViewMode.vn,
          );
          final String css = ReaderContentStyles.css(settings: settings);
          final String root = _ruleBody(css, 'html, body');
          final String stage = _ruleBody(css, '.fushi-vn-stage');
          final String screen = _ruleBody(css, '.fushi-vn-screen');
          final String content = _ruleBody(css, '.fushi-vn-content');
          final String scrollable = _ruleBody(
            css,
            '.fushi-vn-screen.fushi-vn-scrollable',
          );

          expect(root, contains('width: var(--page-width, 100vw) !important;'));
          expect(
            root,
            contains(
              'height: var(--reader-viewport-height, 100vh) !important;',
            ),
          );

          // Stage carries ONLY chrome/safe-area insets (no user --reader-margin-*).
          expect(
            stage,
            contains('padding-top: var(--chrome-top-inset, 0px) !important;'),
          );
          expect(
            stage,
            contains(
              'padding-right: var(--chrome-right-inset, 0px) !important;',
            ),
          );
          expect(
            stage,
            contains(
              'padding-bottom: var(--chrome-bottom-inset, 0px) !important;',
            ),
          );
          expect(
            stage,
            contains('padding-left: var(--chrome-left-inset, 0px) !important;'),
          );
          expect(stage, isNot(contains('--reader-margin-top')));
          expect(stage, isNot(contains('--reader-margin-bottom')));

          // Screen carries ONLY user margins.
          expect(screen, contains('padding: var(--reader-margin-top, 4.0vh)'));
          expect(content, contains('min-width: 0 !important;'));
          expect(content, contains('min-height: 0 !important;'));
          expect(scrollable, contains('overflow: auto !important;'));
        },
      );
    },
  );

  group('B7: furigana rt/rtc line-height: 1', () {
    test(
      'emits line-height: 1 !important in shown modes and omits in hidden',
      () async {
        for (final String mode in <String>['off', 'toggle', 'dimmed']) {
          final ReaderSettings settings = await _makeSettings(
            furiganaMode: mode,
          );
          final String css = ReaderContentStyles.css(settings: settings);
          expect(
            css,
            contains('rt, rtc {\n  line-height: 1 !important;\n}'),
            reason: 'mode=$mode must bound rt/rtc line-height',
          );
        }
        final ReaderSettings hidden = await _makeSettings(
          furiganaMode: 'hidden',
        );
        expect(
          ReaderContentStyles.css(settings: hidden),
          isNot(contains('line-height: 1 !important;')),
        );
      },
    );
  });

  group('B8: lyrics vertical wrapping/overflow measurement & chrome scaling', () {
    test(
      'vertical lyrics HTML gives .lyrics-container height: 100%, scroll measurement & current clearance',
      () {
        final AudioCue cue = AudioCue()
          ..id = 1
          ..bookKey = 'book'
          ..chapterHref = 'ch1'
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = 'とても長い縦書きのセリフが折り返されて表示されるテストです。'
          ..startMs = 0
          ..endMs = 2000
          ..audioFileIndex = 0;

        final String html = LyricsModeHtml.generate(
          documentId: 1,
          cues: <AudioCue>[cue],
          currentIndex: 0,
          backgroundColor: '#ffffff',
          textColor: '#111111',
          accentColor: '#3366cc',
          fontSize: 24,
          vertical: true,
        );

        expect(
          html,
          contains(
            '.lyrics-container {\n  display: flex;\n  height: 100%; flex-direction: column;',
          ),
        );
        expect(html, contains('Math.max(el.offsetHeight, el.scrollHeight)'));
        expect(html, contains('Math.max(el.offsetWidth, el.scrollWidth)'));
        expect(
          html,
          contains('Math.max(fresh[i].offsetHeight, fresh[i].scrollHeight)'),
        );
        expect(html, contains('margin-block: 0.35em;'));
      },
    );

    test(
      'chrome height helpers keep exact base values at 1.0x and grow cleanly at 1.5x/2.0x',
      () {
        const TextScaler s1 = TextScaler.noScaling;
        const TextScaler s15 = TextScaler.linear(1.5);
        const TextScaler s2 = TextScaler.linear(2.0);

        expect(readerScaledStatusHeaderHeight(s1), kReaderStatusHeaderHeight);
        expect(
          readerScaledStatusHeaderHeight(s15),
          greaterThan(kReaderStatusHeaderHeight),
        );
        expect(
          readerScaledStatusHeaderHeight(s2),
          greaterThan(readerScaledStatusHeaderHeight(s15)),
        );

        expect(readerScaledStatusFooterHeight(s1), kReaderStatusFooterHeight);
        expect(
          readerScaledStatusFooterHeight(s15),
          greaterThan(kReaderStatusFooterHeight),
        );
        expect(
          readerScaledStatusFooterHeight(s2),
          greaterThan(readerScaledStatusFooterHeight(s15)),
        );

        expect(readerScaledTopProgressStripHeight(s1), kTopProgressStripHeight);
        expect(
          readerScaledTopProgressStripHeight(s15),
          greaterThan(kTopProgressStripHeight),
        );
        expect(
          readerScaledTopProgressStripHeight(s2),
          greaterThan(readerScaledTopProgressStripHeight(s15)),
        );

        expect(
          audiobookMiniPlayerScaledExtent(
            baseExtent: kAudiobookMiniPlayerExpressiveMinHeight,
            textScaler: s1,
          ),
          greaterThanOrEqualTo(74),
        );
        expect(
          audiobookMiniPlayerScaledExtent(
            baseExtent: kAudiobookMiniPlayerExpressiveMinHeight,
            textScaler: s2,
          ),
          greaterThan(
            audiobookMiniPlayerScaledExtent(
              baseExtent: kAudiobookMiniPlayerExpressiveMinHeight,
              textScaler: s1,
            ),
          ),
        );

        expect(readerMissingImagesNoticeReserve(visible: false), 0);
        expect(
          readerMissingImagesNoticeReserve(visible: true, textScaler: s1),
          kReaderMissingImagesNoticeExtent,
        );
        expect(
          readerMissingImagesNoticeReserve(visible: true, textScaler: s2),
          greaterThan(kReaderMissingImagesNoticeExtent),
        );
      },
    );

    test('status bar text style uses line-height 1.2 (never tight 1.0)', () {
      final TextStyle style = readerStatusBarTextStyle(Colors.black);
      expect(style.height, 1.2);
    });

    testWidgets(
      'ReaderStatusFooter and ReaderDesktopHeader scale cleanly at 2.0x textScaler without clipping',
      (WidgetTester tester) async {
        const TextScaler big = TextScaler.linear(2.0);
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: big),
                child: Scaffold(
                  body: Column(
                    children: <Widget>[
                      ReaderDesktopHeader(
                        title: 'テスト書籍タイトル',
                        chapter: '第一章',
                        textColor: Colors.black,
                        backgroundColor: Colors.white,
                        leading: <ReaderHeaderAction>[
                          ReaderHeaderAction(
                            icon: Icons.arrow_back,
                            label: 'Back',
                            pinned: true,
                            onPressed: () {},
                          ),
                        ],
                        trailing: const <ReaderHeaderAction>[],
                      ),
                      ReaderStatusFooter(
                        sessionTotals: () =>
                            (durationMs: 65000, chars: 1200, active: true),
                        currentChars: 500,
                        totalChars: 1000,
                        showTimer: true,
                        showProgress: true,
                        showChars: false,
                        showSpeed: false,
                        textColor: Colors.black,
                        backgroundColor: Colors.white,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final double footerHeight = tester
            .getSize(find.byType(ReaderStatusFooter))
            .height;
        expect(footerHeight, readerScaledStatusFooterHeight(big));
        expect(footerHeight, greaterThan(kReaderStatusFooterHeight));

        final double headerHeight = tester
            .getSize(find.byType(ReaderDesktopHeader))
            .height;
        expect(headerHeight, readerScaledDesktopHeaderHeight(big));
        expect(headerHeight, greaterThan(kReaderDesktopHeaderHeight));
      },
    );
  });
}
