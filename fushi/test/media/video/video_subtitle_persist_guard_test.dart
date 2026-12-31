import 'package:flutter_test/flutter_test.dart';
import '../../pages/video_fushi_page_source_corpus.dart';

/// BUG-081 source guard: when the user manually loads/switches a subtitle for a
/// single video at runtime, the parsed cues must be persisted (repo.saveCues)
/// so re-opening the video restores them via `_loadSingle`'s `loadCues`. The
/// initial-import dialog already does this; the runtime path used to skip it.
/// Persisting is gated to single videos — playlists intentionally re-parse each
/// episode from disk. Since H7 step 2 the gate lives in the backend's subtitle
/// store (`LibraryVideoSubtitleStore`, `VideoSubtitleStoreDeps.singleVideo`,
/// behaviour pinned by `test/media/video/backend/video_subtitle_store_test.dart`);
/// the page only hands the parsed cues to `_savePrimarySubtitle`.
///
/// media_kit cannot run headless, so this locks the call-site invariant rather
/// than driving a real player (the saveCues/loadCues DB round-trip itself is
/// covered by video_book_repository_test.dart).
void main() {
  final String src = readVideoFushiSource();

  String region(String startSig, String endSig) {
    final int start = src.indexOf(startSig);
    expect(start, greaterThanOrEqualTo(0), reason: 'missing $startSig');
    final int end = src.indexOf(endSig, start + startSig.length);
    expect(end, greaterThan(start), reason: 'missing $endSig after $startSig');
    return src.substring(start, end);
  }

  test(
    '_selectSubtitleSource persists cues+source atomically for single videos',
    () {
      final String body = region(
        'Future<bool> _selectSubtitleSource(',
        'Future<void> _selectSubtitleOff(',
      );
      expect(
        body.contains('_savePrimarySubtitle('),
        isTrue,
        reason: 'the selection goes through the backend subtitle store',
      );
      expect(
        body.contains('cues: cues,'),
        isTrue,
        reason:
            'parsed cues + source must be saved atomically (W1) so re-open '
            'restores them consistently',
      );
    },
  );

  test('_selectSubtitleOff clears persisted cues for single videos', () {
    final String body = region(
      'Future<void> _selectSubtitleOff(',
      'Widget _subtitleJumpSidePanel(',
    );
    expect(
      body.contains('_savePrimarySubtitle('),
      isTrue,
      reason:
          'turning subtitles off must clear DB cues (the store writes an empty '
          'cue list with the off: pointer), else they return',
    );
    expect(body.contains('const SubtitleTrackOff()'), isTrue);
  });

  test('the choice is saved before waiting for the native player', () {
    // Leaving the page while the player is still switching must not lose it.
    for (final String body in <String>[
      region(
        'Future<bool> _selectSubtitleSource(',
        'Future<void> _selectSubtitleOff(',
      ),
      region(
        'Future<void> _selectSubtitleOff(',
        'Widget _subtitleJumpSidePanel(',
      ),
    ]) {
      final int saved = body.indexOf(
        'final Future<void> saved = _savePrimarySubtitle(',
      );
      final int native = body.indexOf(
        'await controller.selectSubtitleTrack(SubtitleTrack.no())',
      );
      expect(saved, isNonNegative);
      expect(native, greaterThan(saved));
      expect(body.indexOf('await saved;'), greaterThan(native));
    }
  });
}
