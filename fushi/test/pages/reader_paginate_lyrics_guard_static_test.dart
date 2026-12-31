import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource readerPage = DartSource.library(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  );
  // Regression: in lyrics mode the WebView holds LyricsModeHtml, which has no
  // fushiReader paginator. A keyboard/gamepad/volume page-turn funnels through
  // _paginate(); without an early bail it no-ops in JS, is misread as a page
  // edge, and triggers _handlePageTurnLimit → _navigateToChapter, replacing the
  // lyrics page with an EPUB chapter (the lyrics text disappears). _paginate
  // must bail on _lyrics.mode before touching the paginator — the single choke
  // point the swipe handlers (onSwipe/onBoundarySwipe) already guard.
  test('_paginate bails in lyrics mode before invoking the paginator', () {
    final String paginate = readerPage.declarationCode('_paginate');

    expect(
      paginate,
      contains('if (_lyrics.mode)'),
      reason: '_paginate must early-return in lyrics mode',
    );

    final int guardIndex = paginate.indexOf('_lyrics.mode');
    final int paginateCallIndex = paginate.indexOf('paginateInvocation');
    expect(guardIndex, isNonNegative);
    expect(paginateCallIndex, isNonNegative);
    expect(
      guardIndex,
      lessThan(paginateCallIndex),
      reason: 'the _lyrics.mode guard must precede the paginator invocation',
    );
  });
}
