import 'dart:io';

import 'package:test/test.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// Source-scan guards for the desktop floating-lyric strip. The native window
/// and the `Platform.is*` gate cannot be exercised on the host, so these guards
/// pin the load-bearing wiring that a refactor could silently break.
void main() {
  group('desktop floating lyric guards', () {
    test('channel isSupported delegates to the single platform predicate', () {
      final File file = File(
        'lib/src/media/audiobook/floating_lyric_channel.dart',
      );
      final String src = file.readAsStringSync();
      // 平台判据只写一处（floatingLyricBackendAvailableOn，行为在
      // floating_lyric_channel_test 里按 OS 取值逐个钉）；isSupported 不得再自己
      // 拼 Platform.isXxx，否则入口与 channel 会各说各的。
      expect(
        RegExp(
          r'platformOverride \?\?\s*floatingLyricBackendAvailableOn\(\s*'
          r'Platform\.operatingSystem',
        ).hasMatch(src),
        isTrue,
        reason: 'isSupported must delegate to floatingLyricBackendAvailableOn.',
      );
      expect(src.contains('Platform.isLinux'), isFalse);
    });

    test('reader wires the lookup handler so taps reach the dictionary', () {
      final String reader = readReaderPageSource();
      final String session = File(
        'lib/src/media/audiobook/audiobook_session.dart',
      ).readAsStringSync();
      // TODO-291 阶段2: the desktop strip handlers now live on AudiobookSession;
      // the reader installs its popup-lookup handler into the session while
      // attached (session.installReaderSurfaces(onFloatingLyricLookup: ...)).
      expect(
        reader.contains('onFloatingLyricLookup: _lookupFromFloatingLyric'),
        isTrue,
        reason: 'Reader must install its lookup handler into the session.',
      );
      expect(
        session.contains('onLookupText: _onFloatingLyricLookup'),
        isTrue,
        reason: 'Session wires the strip lookup tap to the installed handler.',
      );
      // 签名带 wordRect：native 回传被点字的屏幕矩形，查词卡据此锚定到那个词而不是
      // 鼠标位置。丢了这个参数卡片会退回跟着光标飘。
      //
      // 用正则而不是整段字面量 contains：这个签名在源码里是折行写的，行宽一变
      // 字面量就不匹配，守卫会红在「格式变了」而不是「参数没了」。tall 格式会在
      // 末参后补尾逗号再换行收括号，所以 `,?\s*` 也放过。
      expect(
        RegExp(
          r'_lookupFromFloatingLyric\(\s*String text,\s*int index,\s*'
          r'Rect\? wordRect,?\s*\)',
        ).hasMatch(reader),
        isTrue,
        reason:
            'Lookup handler must carry the tapped word rect so the card '
            'anchors to the word instead of the mouse.',
      );
      // The lookup must reuse the shared word picker + popup path. BUG-6170:
      // the word picker is lookupWordAtIndex (Latin words start at the word
      // head), the same one the overlay route uses — not the raw Japanese
      // segmenter.
      expect(reader.contains('lookupWordAtIndex(text, index)'), isTrue);
      expect(reader.contains('searchDictionaryResult('), isTrue);
    });

    test('desktop failure shows the generic hint, not a false permission hint', () {
      // TODO-1227: the failure-hint selection moved out of the reader page into
      // the shared pure helper floating_lyric_hint.dart (floatingLyricFailureHint).
      // Assert the branching lives there: Android failure = overlay permission,
      // desktop (!isAndroid) failure = generic unavailable hint, so desktop never
      // shows the misleading overlay-permission message.
      final String src = File(
        'lib/src/utils/misc/floating_lyric_hint.dart',
      ).readAsStringSync();
      expect(src.contains('isAndroid'), isTrue);
      expect(src.contains('floating_lyric_permission_hint'), isTrue);
      expect(src.contains('floating_lyric_unavailable_hint'), isTrue);
    });
  });
}
