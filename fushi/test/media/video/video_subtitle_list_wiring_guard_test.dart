import 'package:flutter_test/flutter_test.dart';
import '../../pages/video_fushi_page_source_corpus.dart';

/// Source guard for the video subtitle-list panel wiring (TODO-278 / TODO-301 /
/// TODO-309, BUG-266 / BUG-267 / BUG-268). The page-level wiring lives in the
/// 5500-line [VideoFushiPage] which cannot be driven under headless libmpv, so
/// these invariants are guarded by source scan (the widget behaviour itself is
/// covered by video_subtitle_jump_panel_test.dart / video_subtitle_overlay_test.dart):
///
/// 1. TODO-278: the jump panel is given an [onLookupCue] callback so list rows
///    can word-look-up through the same `_lookupAt` chain as the bottom overlay.
/// 2. TODO-301: both the jump panel and the bottom overlay receive
///    `isCueFavorited`, and the favorite cache is refreshed on video open (not
///    only when the list is first opened) so the bottom star marker is available.
/// 3. The favorite cache refresh is wired right after the warm-popup seed on the
///    successful open path.
void main() {
  final String src = readVideoFushiSource();

  group('TODO-278/BUG-266 list-row word lookup wiring', () {
    test('VideoSubtitleJumpPanel is given onLookupCue', () {
      expect(
        src.contains('onLookupCue: _handleSubtitleListLookup'),
        isTrue,
        reason:
            'jump panel must receive onLookupCue so list rows can look up '
            'words (revert -> rows cannot look up, BUG-266)',
      );
    });

    test('_handleSubtitleListLookup routes through the _lookupAt chain', () {
      // TODO-340: signature now carries the hit graphemeIndex (precise lookup,
      // not always 0); still routes through the shared _lookupAt chain.
      // BUG-966: 必须把被点的列表 cue 作为 overrideCue 透传，否则制卡音频锚到播放
      // 位置那句而非被点条目（撤掉 overrideCue: cue 会让此断言转红 = 守卫成立）。
      expect(
        RegExp(
          // 尾部允许一段可选命名参数块（如 `{bool fromHover = false}`：标记本次查词
          // 是否悬停发起，供「离开即续播」判据用）。本守卫钉的是**位置参数**契约与
          // overrideCue 透传，加可选参数不动那两条，故放行而不是逐个列举。
          r'void _handleSubtitleListLookup\(\s*AudioCue cue,\s*'
          r'int graphemeIndex,\s*Rect charRect,?\s*(?:\{[^{}]*\}\s*)?\)'
          r'[\s\S]*?_lookupAt\(\s*sentence,\s*graphemeIndex,\s*charRect,\s*'
          r'overrideCue: cue,?\s*\)',
        ).hasMatch(src),
        isTrue,
        reason:
            'list lookup must pass the hit graphemeIndex AND the clicked cue '
            '(overrideCue) through the shared _lookupAt chain (TODO-340 precise '
            'per-char lookup; BUG-966 mining audio anchors the clicked row)',
      );
    });
  });

  group('TODO-301/BUG-267 favorite marker wiring', () {
    test('VideoSubtitleOverlay receives isCueFavorited', () {
      expect(
        RegExp(
          r'VideoSubtitleOverlay\([\s\S]*?isCueFavorited: _isCueFavorited',
        ).hasMatch(src),
        isTrue,
        reason:
            'bottom overlay must know if the current cue is favorited to '
            'draw the star marker (BUG-267)',
      );
    });

    test('VideoSubtitleJumpPanel receives isCueFavorited', () {
      expect(
        RegExp(
          r'VideoSubtitleJumpPanel\([\s\S]*?isCueFavorited: _isCueFavorited',
        ).hasMatch(src),
        isTrue,
        reason: 'list rows must know favorite state to draw the row marker',
      );
    });

    test(
      'favorite cache is refreshed on video open (after warm-popup seed)',
      () {
        expect(
          RegExp(
            r'_seedWarmPopup\(\);[\s\S]*?_refreshFavoritedCueCache\(\)',
          ).hasMatch(src),
          isTrue,
          reason:
              'favorite cache must be filled on open so the bottom star shows '
              'before the subtitle list is ever opened (BUG-267)',
        );
      },
    );
  });

  group('TODO-566 favorite star shows instantly when opening the list', () {
    test('opening the subtitle list does NOT re-query the favorite DB', () {
      // The fix removes the redundant async DB re-query when opening the panel.
      // The cache ([_favoritedVideoSentences]) is the single source of truth:
      // filled once on video open, then kept in sync by row / popup favorite
      // toggles. Re-querying it on panel open made the list render first with
      // hollow stars and only fill the filled stars after the async DB
      // round-trip -- the "star loads slowly" symptom (TODO-566).
      final RegExp openBranch = RegExp(
        r'_subtitleListVisible\.value = true;[\s\S]*?_focusOwnership\.reclaim\(',
      );
      final Match? match = openBranch.firstMatch(src);
      expect(
        match,
        isNotNull,
        reason: 'must find the open branch of _toggleSubtitleJumpList',
      );
      expect(
        match!.group(0)!.contains('_refreshFavoritedCueCache'),
        isFalse,
        reason:
            'opening the subtitle list must read the already-filled '
            'favorite cache (O(1) instant stars), not trigger another async '
            'DB round-trip that delays the filled stars (TODO-566)',
      );
    });
  });

  group('TODO-631 favorite-sentences panel + side-panel lock removed', () {
    test('the side-panel lock machinery is fully gone', () {
      // TODO-631: the standalone "episode favorites" panel was the ONLY lockable
      // side panel; with it removed the whole side-panel lock machinery
      // (notifier / reset / lockable flag / onToggleLock) is dead and deleted.
      expect(
        src.contains('_sidePanelLocked'),
        isFalse,
        reason: 'side-panel lock notifier removed with the favorite panel',
      );
      expect(
        src.contains('_resetSidePanelLockWhenHidden'),
        isFalse,
        reason: 'side-panel lock reset removed with the favorite panel',
      );
      expect(
        src.contains('_subtitleListLocked'),
        isFalse,
        reason: 'subtitle-list lock already removed (TODO-637/634)',
      );
    });

    test('no side panel is lockable anymore', () {
      // No barrier onTap is gated by a lock; the tap-outside barrier always
      // just closes the panel.
      expect(
        RegExp(r'onTap:\s*\(?lockable').hasMatch(src),
        isFalse,
        reason: 'no lockable gate on the side-panel close barrier (TODO-631)',
      );
      expect(
        src.contains('onTap: _hideVideoSidePanel,'),
        isTrue,
        reason: 'side-panel tap-outside barrier closes unconditionally',
      );
    });

    test(
      'the favorite-sentences side panel kind and entry points are gone',
      () {
        expect(src.contains('_VideoSidePanelKind.favoriteSentences'), isFalse);
        expect(src.contains('_showFavoriteSentencesPanel'), isFalse);
        expect(src.contains('_buildFavoriteSentencesSidePanel'), isFalse);
        expect(src.contains('VideoFavoriteSentencesPanel'), isFalse);
      },
    );

    test('subtitle-list video area has no tap-outside barrier', () {
      // TODO-637/636: the subtitle list is a non-blocking sidebar; the video
      // area carries no opaque "tap to close" barrier.
      expect(
        RegExp(r'onTap:\s*locked\s*\?\s*null\s*:').hasMatch(src),
        isFalse,
        reason: 'subtitle-list close barrier removed (non-blocking sidebar)',
      );
    });

    test('jump panel does not wire a lock', () {
      expect(
        RegExp(r'VideoSubtitleJumpPanel\([\s\S]*?onToggleLock:').hasMatch(src),
        isFalse,
        reason: 'jump panel closes via header X / Esc / subtitle button',
      );
    });
  });

  group('TODO-613 subtitle-list auto-scroll persistence wiring', () {
    test('jump panel reads the persisted auto-scroll value on open', () {
      // 接线断言对 dart format 的换行容忍：源里 initialAutoScroll: 与
      // appModel.prefsRepo.videoSubtitleListAutoScroll 可能被折到两行（subtitle.part.dart
      // 缩进较深时会换行），用 \s+ 匹配而非写死单空格。
      expect(
        RegExp(
          r'initialAutoScroll:\s*(?:browser != null \|\| )?appModel\.prefsRepo\.videoSubtitleListAutoScroll,',
        ).hasMatch(src),
        isTrue,
        reason:
            'auto-scroll initial state must come from Drift preferences '
            '(TODO-613)',
      );
    });

    test('toggling auto-scroll persists through appModel setter', () {
      expect(
        // 与上一条同样要容忍 dart format 的换行：缩进变深时 `appModel` 与
        // `.setVideoSubtitleListAutoScroll` 之间也会被折行（接线没变、只是排版变了），
        // 写死点号紧邻会让这条守卫在无关改动上假红。
        RegExp(
          r'onAutoScrollChanged:\s*\(bool value\)\s*=>\s*unawaited\(\s*'
          r'appModel\s*\.\s*prefsRepo\s*\.\s*setVideoSubtitleListAutoScroll\(value\)',
        ).hasMatch(src),
        isTrue,
        reason:
            'auto-scroll toggle must be persisted via the appModel setter '
            '(TODO-613)',
      );
    });
  });
}
