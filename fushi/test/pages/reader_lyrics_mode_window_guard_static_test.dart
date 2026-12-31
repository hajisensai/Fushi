import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource readerPage = DartSource.library(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  );
  test('lyrics mode windows all-book cues before rendering HTML', () {
    expect(
      readerPage.bodyCode('_loadLyricsPage'),
      contains('_loadLyricsPageBody()'),
    );
    final String loadLyrics = readerPage.declarationCode('_loadLyricsPageBody');

    expect(
      loadLyrics,
      contains('LyricsCueWindow'),
      reason: '歌词模式不能把整本 allBookCuesSnapshot 直接塞进一个 WebView HTML。',
    );
    expect(
      loadLyrics,
      contains('_lyrics.adoptWindow(cueWindow);'),
      reason: '窗口化后 Dart→JS 当前 cue index 必须能从全书索引换算为窗口内索引。',
    );
    expect(
      loadLyrics,
      isNot(
        contains(
          'ctrl.allBookCuesSnapshot.isNotEmpty\n'
          '        ? ctrl.allBookCuesSnapshot\n'
          '        : ctrl.chapterCuesSnapshot',
        ),
      ),
      reason: '直接选择整本 allBookCuesSnapshot 会让大书 iOS WebView loadData 超时/白屏。',
    );
  });

  test(
    'lyrics cue updates translate global all-book index into window index',
    () {
      final String cueChanged = readerPage.declarationCode('_onCueChanged');

      // 歌词覆盖层（2026-10）：歌词同步从 _onCueChanged 收进 _syncLyricsOverlayCue，
      // _onCueChanged 在歌词态调它；窗口换算 / 越界重载的不变式在那里成立。
      expect(
        cueChanged,
        contains('_syncLyricsOverlayCue('),
        reason: 'cue 更新必须在歌词态同步歌词层。',
      );
      final String lyricsSync = readerPage.declarationCode(
        '_syncLyricsOverlayCue',
      );
      expect(
        lyricsSync,
        contains('_lyrics.cueIndexOffset'),
        reason: '歌词页只渲染窗口时，cue 更新必须扣除窗口起点。',
      );
      expect(
        lyricsSync,
        contains('_loadLyricsPage()'),
        reason: '播放位置走出当前歌词窗口时必须重载邻近窗口，不能静默停住。',
      );
    },
  );
}
