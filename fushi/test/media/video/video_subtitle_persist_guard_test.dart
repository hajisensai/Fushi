import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';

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
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test(
    '_selectSubtitleSource persists cues+source atomically for single videos',
    () {
      final FunctionBody select = page.body('_selectSubtitleSource');
      final Expression save = callsNamed(
        select,
        '_savePrimarySubtitle',
      ).singleWhere((Expression call) => namedArgumentOf(call, 'cues') != null);
      expect(
        namedArgumentOf(save, 'cues')?.toSource(),
        'cues',
        reason:
            'parsed cues + source must be saved atomically so re-open restores them consistently',
      );
      expect(countExpressions(save, 'SubtitleTrackRef.parse(persisted)'), 1);
    },
  );

  test('_selectSubtitleOff clears persisted cues for single videos', () {
    final Expression save = callsNamed(
      page.body('_selectSubtitleOff'),
      '_savePrimarySubtitle',
    ).single;
    expect(
      countExpressions(save, 'const SubtitleTrackOff()'),
      1,
      reason: 'the off pointer must clear the persisted cues as well',
    );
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
