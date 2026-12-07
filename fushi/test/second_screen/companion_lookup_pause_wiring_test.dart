import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';
import '../pages/video_fushi_page_source_corpus.dart';

/// Pause on lookup with the dual-screen companion (reader audiobook, video).
///
/// Root cause of the user report: the pause sat only in each page's in-page
/// popup path, after the early `return` that hands the lookup to the
/// companion, and the resume hung off the popup closing. Now each page has
/// one pause entry and one release used by both its popup and the companion
/// (`CompanionContextRegistry.lookupOpened` / `lookupClosed` through the
/// claim). The reader (WebView) and the video page (media_kit) cannot run
/// headless, so their wiring is guarded here; the registry, bridge, hooks and
/// the music page have behaviour tests.
void main() {
  group('reader (audiobook view)', () {
    final String src = maskComments(readReaderPageSource());

    test('popup and companion share the "pause on lookup" entry', () {
      final String select = methodBody(
        src,
        'Future<void> _handleTextSelected(',
      );
      final int routed = select.indexOf('_routeLookupToCompanion(data');
      final int pause = select.indexOf(
        '_audiobook.pauseForLookup(\n        PlaybackHoldReason.lookup,\n'
        '        pause: ReaderFushiSource.instance.pauseOnLookup,',
      );
      expect(routed, isNonNegative);
      expect(pause, greaterThan(routed), reason: 'popup path after routing');
      expect(select, isNot(contains('abc.pause()')), reason: 'no second copy');

      final String entry = methodBody(
        src,
        'void pauseForLookup(PlaybackHoldReason reason, {required bool pause}) {',
      );
      expect(entry, contains('_lookupHolds.acquire(reason, pause: pause)'));

      final String opened = methodBody(src, 'void lookupOpened() {');
      expect(
        opened,
        contains(
          '_state._audiobook.pauseForLookup(\n'
          '        PlaybackHoldReason.companionLookup,\n'
          '        pause: ReaderFushiSource.instance.pauseOnLookup,',
        ),
      );
    });

    test('each surface releases its own hold; the set resumes on the last', () {
      final String popupClosed = methodBody(
        src,
        'void onAllPopupsDismissed() {',
      );
      expect(
        popupClosed,
        contains(
          '_audiobook.releaseLookupPause(PlaybackHoldReason.lookup, '
          'resume: true)',
        ),
      );

      final String companionClosed = methodBody(
        src,
        'void lookupClosed({required bool resume}) {',
      );
      expect(
        companionClosed,
        contains(
          '_state._audiobook.releaseLookupPause(\n'
          '      PlaybackHoldReason.companionLookup,\n'
          '      resume: resume,',
        ),
      );

      final String release = methodBody(
        src,
        'void releaseLookupPause(PlaybackHoldReason reason, {required bool resume}) {',
      );
      expect(release, contains('_lookupHolds.release(reason, resume: resume)'));
      // The resume keeps the in-flight hold the lyrics overlay reads.
      final String resume = methodBody(
        src,
        'void _resumeAudiobookAfterLookup() {',
      );
      expect(resume, contains('_lookupResumeInFlight = true'));
      expect(resume, contains('lookupResumeHoldReleased('));
    });
  });

  group('video', () {
    final String src = maskComments(readVideoFushiSource());

    test('popup and companion share the pause entry; the caret always '
        'holds', () {
      final String lookupAt = methodBody(src, 'Future<int> _lookupAt(');
      expect(
        lookupAt.indexOf('_pauseForLookup(PlaybackHoldReason.lookup);'),
        greaterThan(lookupAt.indexOf('routeCompanionLookup(')),
      );
      // The caret pauses whatever "Pause on lookup" says: subtitles moving on
      // under it would lose its anchor (BUG-5824 keeps it out of the setting).
      final String caret = methodBody(
        src,
        'void _enterSubtitleCaret(VideoPlayerController controller) {',
      );
      expect(
        caret,
        contains(
          '_playbackHolds.acquire(PlaybackHoldReason.caret, pause: true);',
        ),
      );
      final String opened = methodBody(src, 'void lookupOpened() {');
      expect(
        opened,
        contains('_state._pauseForLookup(PlaybackHoldReason.companionLookup)'),
      );
    });

    test('caret and companion each release their own hold; neither resumes '
        'by itself', () {
      final String caretEnd = methodBody(
        src,
        'void _finishSubtitleCaretSession({required bool resume}) {',
      );
      expect(
        caretEnd,
        contains(
          '_playbackHolds.release(PlaybackHoldReason.caret, resume: resume)',
        ),
      );
      expect(caretEnd, isNot(contains('resumePlayback(')));
      final String closed = methodBody(
        src,
        'void _companionLookupClosed({required bool resume}) {',
      );
      expect(
        closed,
        contains(
          '_playbackHolds.release(PlaybackHoldReason.companionLookup, '
          'resume: resume)',
        ),
      );
      expect(closed, isNot(contains('resumePlayback(')));
    });
  });
}
