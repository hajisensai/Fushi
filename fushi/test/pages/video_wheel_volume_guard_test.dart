import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';
import 'video_picture_listener.dart';

/// TODO-1058: mouse-wheel over the video PICTURE adjusts volume (desktop).
///
/// The real wheel event is a [PointerSignalEvent] delivered by the platform, so
/// this locks the video page wiring/gating contract at the source level:
///   - the outer video-body Listener (the same one that owns onPointerUp for
///     tap-to-pause / double-tap) wires `onPointerSignal: _handleVideoWheelSignal`
///     so the wheel is caught over the whole picture, not only the volume chip;
///   - the handler only acts on a PointerScrollEvent (ignores other signals);
///   - gated to desktop (`_isDesktopVideoControls`) — mobile has no wheel;
///   - respects the immersive lock (`_immersiveAllowsFullControls`, same gate as
///     the keyboard volume keys);
///   - does NOT fire when a side panel is open, or when the pointer is over the
///     control-bar chrome (`videoPointerHitsChrome`) — the bottom volume chip has
///     its own wheel Listener and lists/seek-bar own their scroll, so the
///     picture-level handler only serves the bare picture (no double-fire / no
///     stolen chrome scroll);
///   - delegates to the existing `_onVolumeWheel` -> `_adjustVolume` volume
///     channel, which already drives the right-side level HUD (OSD feedback).
///
/// PointerSignal does not enter the gesture arena, so this is orthogonal to the
/// long-press horizontal-drag seek (TODO-756) and single-tap pause — no conflict.
void main() {
  final DartSource page = DartSource.files(videoFushiPageFiles());

  test('video-body Listener wires onPointerSignal to the wheel handler', () {
    expect(
      videoPictureListener()['onPointerSignal']?.toSource(),
      '_handleVideoWheelSignal',
    );
  });

  test('_handleVideoWheelSignal gates and delegates to the volume channel', () {
    final FunctionBody handler = page.body('_handleVideoWheelSignal');
    final Statement adjust = singleStatement(
      handler,
      '_onVolumeWheel(controller, event.scrollDelta.dy);',
    );
    for (final String gate in <String>[
      'if (event is! PointerScrollEvent) return;',
      'if (!_isDesktopVideoControls) return;',
      'if (!_immersiveAllowsFullControls) return;',
      'if (_videoSidePanel.value != null) return;',
    ]) {
      final Statement guard = singleStatement(handler, gate);
      expect(guard.parent, same(adjust.parent), reason: gate);
      expect(guard.end, lessThan(adjust.offset), reason: gate);
    }
    final IfStatement chrome = nodesOf<IfStatement>(handler).singleWhere(
      (IfStatement branch) =>
          callsNamed(branch.expression, 'videoPointerHitsChrome').isNotEmpty,
    );
    expect(
      chrome.expression,
      same(callsNamed(handler, 'videoPointerHitsChrome').single),
    );
    expect(chrome.parent, same(adjust.parent));
    expect(chrome.end, lessThan(adjust.offset));
    expect(hasStatement(chrome.thenStatement, 'return;'), isTrue);
  });

  test('the delegated wheel path uses the shared step and volume channel', () {
    final FunctionBody wheel = page.body('_onVolumeWheel');
    final Expression delta = variableInitializerIn(wheel, 'delta');
    expect(
      sameCode(
        delta.toSource(),
        'scrollDeltaY > 0 ? -_VideoFushiPageState._volumeStep : _VideoFushiPageState._volumeStep',
      ),
      isTrue,
    );
    expect(countExpressions(wheel, '_adjustVolume(delta)'), 1);
  });
}
