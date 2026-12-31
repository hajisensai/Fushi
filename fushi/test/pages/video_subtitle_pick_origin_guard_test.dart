import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_subtitle_pick_origin.dart';

import '../helpers/dart_decl_ast.dart';

/// A subtitle pick made on the second-screen companion's video panel shows its
/// extraction progress on the panel; the player opens its settings sheet only
/// for picks made on the player side (sheet, shortcuts, remote, CLI).
///
/// The decision is [VideoSubtitlePickOrigin.opensPlayerSettings] (unit tests
/// below). media_kit cannot run the real video page headless, so the page's
/// wiring of the origin is checked on the source (same approach as
/// `video_subtitle_loading_overlay_guard_test.dart`).
void main() {
  group('VideoSubtitlePickOrigin.opensPlayerSettings', () {
    test('a player pick opens the sheet on the subtitle category', () {
      expect(
        VideoSubtitlePickOrigin.player.opensPlayerSettings(
          subtitlePanelOpen: false,
        ),
        isTrue,
      );
    });

    test(
      'a player pick with the subtitle category already open: no reopen',
      () {
        expect(
          VideoSubtitlePickOrigin.player.opensPlayerSettings(
            subtitlePanelOpen: true,
          ),
          isFalse,
        );
      },
    );

    test('a companion pick never opens the sheet', () {
      for (final bool open in <bool>[false, true]) {
        expect(
          VideoSubtitlePickOrigin.companion.opensPlayerSettings(
            subtitlePanelOpen: open,
          ),
          isFalse,
        );
      }
    });
  });

  group('video page wiring', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    const String companion = '_VideoCompanionPageAdapter';
    const String remote = '_VideoPagePlaybackRemote';

    test('the loading state opens the sheet only through the origin', () {
      final FunctionBody body = page.body('_showSubtitleLoadingOverlay');
      final AssignmentExpression shown = nodesOf<AssignmentExpression>(body)
          .singleWhere(
            (AssignmentExpression e) =>
                sameCode(e.toSource(), '_subtitleLoadingShown = true'),
          );
      final IfStatement gate = nodesOf<IfStatement>(body).singleWhere(
        (IfStatement s) => sameCode(
          s.expression.toSource(),
          'origin.opensPlayerSettings(subtitlePanelOpen: _videoSidePanel.value?.kind == _VideoSidePanelKind.subtitle)',
        ),
      );
      expect(
        shown.end,
        lessThan(gate.offset),
        reason: 'the single progress state is set for every origin',
      );
      expect(callsNamed(body, '_showPlayerSettings'), hasLength(1));
      expect(
        hasStatement(
          gate.thenStatement,
          "_showPlayerSettings(initialCategory: 'subtitle');",
        ),
        isTrue,
      );
    });

    test('the companion panel picks with the companion origin', () {
      final Expression body = page.arrowExpression(
        'selectSubtitle',
        owner: companion,
      );
      expect(
        sameCode(
          callsNamed(body, '_selectSubtitleFrom').single.toSource(),
          '_remote._selectSubtitleFrom(source, secondary: false, origin: VideoSubtitlePickOrigin.companion)',
        ),
        isTrue,
      );
      int uses = 0;
      for (final CompilationUnit unit in page.units) {
        uses += countExpressions(unit, 'VideoSubtitlePickOrigin.companion');
      }
      expect(
        uses,
        1,
        reason: 'only the companion adapter picks as the companion',
      );
    });

    test('remote control / CLI picks keep the player origin', () {
      final Expression body = page.arrowExpression(
        'selectSubtitle',
        owner: remote,
      );
      expect(
        sameCode(
          body.toSource(),
          '_selectSubtitleFrom(source, secondary: secondary, origin: VideoSubtitlePickOrigin.player)',
        ),
        isTrue,
      );
    });

    test('the origin reaches the local and the streamed-video paths', () {
      final FunctionBody route = page.body(
        '_selectSubtitleFrom',
        owner: remote,
      );
      expect(
        hasStatement(
          route,
          'await _state._driver.subtitleRoute.remoteControlSelect(this, controller, source, secondary: secondary, origin: origin);',
        ),
        isTrue,
      );
      expect(
        countExpressions(
          page.body('_selectLibrarySubtitle', owner: remote),
          '_state._selectSubtitleSource(controller, found, origin: origin)',
        ),
        1,
      );
      for (final String method in <String>[
        '_selectSubtitleSource',
        '_applyRemoteSubtitle',
      ]) {
        expect(
          hasStatement(
            page.body(method),
            '_showSubtitleLoadingOverlay(origin: origin);',
          ),
          isTrue,
          reason: method,
        );
      }
      final Expression apply = callsNamed(
        page.body('_applyRemoteEmbeddedSubtitle'),
        '_applyRemoteSubtitle',
      ).single;
      expect(namedArgumentOf(apply, 'origin')?.toSource(), 'origin');
    });

    test('the companion frame reports the single loading state', () {
      final Expression frame = callsNamed(
        page.body('frame', owner: companion),
        'VideoCompanionFrame',
      ).single;
      expect(
        namedArgumentOf(frame, 'subtitleLoading')?.toSource(),
        '_state._subtitleLoadingShown',
      );
    });
  });
}
