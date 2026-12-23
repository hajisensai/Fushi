import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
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
  group('cross-axis unclipping, turn-axis bleed, horizontal insets', () {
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

  group('engine config', () {
    test('ReaderEngineConfig hands the horizontal safe area to the engine', () {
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
        layout: ReaderLayoutGeometry(
          chromeTopInset: 48,
          chromeBottomInset: 34,
          chromeLeftInset: 44,
          chromeRightInset: 12,
          pageWidth: 393.8,
          pageHeight: 852.9,
          marginTop: 2,
          marginBottom: 2,
          marginLeft: 3,
          marginRight: 3,
        ),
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
      expect(json['chromeLeftInset'], 44.0);
      expect(json['chromeRightInset'], 12.0);
    });
  });

  group('VN: horizontal safe area & scrolling fallback', () {
    test(
      'VN stage reserves the safe area, oversized blocks can scroll',
      () async {
        final ReaderSettings settings = await _makeSettings(
          writingMode: 'vertical-rl',
          viewMode: ReaderViewMode.vn,
        );
        final String css = ReaderContentStyles.css(settings: settings);
        final String stage = _ruleBody(css, '.fushi-vn-stage');
        final String scrollable = _ruleBody(
          css,
          '.fushi-vn-screen.fushi-vn-scrollable',
        );

        // The stage reserves the hardware safe area on all four sides.
        expect(stage, contains('var(--chrome-top-inset, 0px)'));
        expect(
          stage,
          contains('padding-right: var(--chrome-right-inset, 0px) !important;'),
        );
        expect(stage, contains('var(--chrome-bottom-inset, 0px)'));
        expect(
          stage,
          contains('padding-left: var(--chrome-left-inset, 0px) !important;'),
        );
        expect(scrollable, contains('overflow: auto !important;'));
      },
    );
  });

  group('lyrics vertical wrapping/overflow measurement & chrome scaling', () {
    test(
      'vertical lyrics HTML gives .lyrics-container height: 100%, scroll measurement',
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
