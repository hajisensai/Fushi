import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-3434 / 反馈 miuMwosYbx：有声书「歌词模式」里打开高级制卡，「前加一句 /
/// 后加一句」一点就灰掉、句子数不变。
///
/// 根因：阅读器的 `onSetSentenceContextToDraft` 只会去**正文** WebView 跑
/// `getSurroundingSentences`（按 DOM 选区切句），而歌词模式的查词发生在独立的歌词
/// WebView 里，正文没有选区 → 恒返回空 → 控制器判「到边界」禁用按钮。
///
/// 歌词视图一行就是一条 cue；修复让歌词模式取相邻 cue，与视频字幕共用同一个纯函数
/// `cueContextNeighbors`（切法本身由 mining_sentence_draft_test.dart 覆盖）。阅读器页
/// 依赖 WebView + 有声书播放器，无头 widget 测试驱动不了，这里用源码扫描钉死接线。
void main() {
  final DartSource readerPage = DartSource.library(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  );
  final DartSource video = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test(
    'reader set-context routes lyrics mode before touching the body WebView',
    () {
      final String set = readerPage.declarationCode(
        'onSetSentenceContextToDraft',
      );
      final int lyrics = set.indexOf('if (_lyrics.mode) {');
      expect(lyrics, greaterThanOrEqualTo(0));
      expect(
        set.indexOf(
          'return _setLyricsSentenceContextToDraft(prevCount, nextCount);',
        ),
        greaterThan(lyrics),
      );
      // 必须在取正文 controller / 跑 DOM 取句之前分流，否则歌词模式仍走空选区。
      expect(
        lyrics,
        lessThan(set.indexOf('final InAppWebViewController? controller')),
      );
    },
  );

  test(
    'lyrics context takes neighbouring lyric cues via the shared helper',
    () {
      final String full = readerPage.declarationCode(
        '_setLyricsSentenceContextToDraft',
      );
      expect(full, contains('final AudioCue? anchor = _audiobook.lookupCue;'));
      expect(full, contains('_lyrics.cueList.indexOf(anchor)'));
      // 切法 + 每句取自己 cue 的音频坐标，都在纯函数里（行为由
      // mining_sentence_draft_test.dart 的 cueContextDraftSentences 组钉死）。
      expect(full, contains('cueContextDraftSentences('));
      expect(full, contains('cues: _lyrics.cueList,'));
      // 不得再走按查词句章节号换算位置的 _sentenceAudioRangeFor：相邻句跨章时会被
      // 换算进本章、合并成整章区间（BUG-3434 复核）。
      expect(full, isNot(contains('_sentenceAudioRangeFor(')));
      expect(full, contains('_mining.draft.setContext('));
    },
  );

  test('video subtitle context reuses the same helper (one slicing rule)', () {
    final String set = video.declarationCode('_setSentenceContextToDraft');
    // 视频按「同时显示的多行合一句」切，元素类型是 List<AudioCue>，调用带泛型实参。
    expect(set, matches(RegExp(r'cueContextNeighbors(<[\w<>, ]*>)?\(')));
    // 不再各自手写 clamp 切片。
    expect(set, isNot(contains('.clamp(0, idx)')));
  });
}
