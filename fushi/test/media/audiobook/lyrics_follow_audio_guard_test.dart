import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../../pages/reader_fushi_page_source_corpus.dart';

/// BUG-019 回归守卫：歌词模式「自动音频跟随」开关必须真控制自动滚动。
///
/// 根因：`_onCueChanged` 的歌词分支原来无条件 `__lyricsSetCue(idx)`，
/// 而 `setCue` 末尾恒调 `scrollToCenter` —— 从不读 `followAudio.value`，
/// 所以跟随关掉后歌词仍自动滚到当前句（开关失效）。非歌词路径靠
/// `shouldRevealCurrentCue`（controller 内 `followAudio.value && ...`）门控。
///
/// 修复：① JS `setCue(index, scroll)` 把 `scrollToCenter` 门控到 `scroll`，类
/// 切换（当前句高亮）照旧；② Dart 把 `controller.followAudio.value` 透传进
/// `__lyricsSetCue`。两层都用源码/生成器扫描守卫——reader 页含真实 WebView，
/// `_onCueChanged` 无法 widget 挂载，JS 滚动是 WebView 行为，最强可落地层是
/// 「生成的 HTML 契约」+「reader 源码透传 followAudio」。
void main() {
  AudioCue cue(int i) => AudioCue()
    ..id = i + 1
    ..bookKey = 'book'
    ..chapterHref = 'chapter'
    ..sentenceIndex = i
    ..textFragmentId = ''
    ..text = 'cue $i'
    ..startMs = i * 1000
    ..endMs = i * 1000 + 900
    ..audioFileIndex = 0;

  test('lyrics setCue gates auto-scroll on a scroll flag', () {
    final String html = LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[cue(0), cue(1), cue(2)],
      currentIndex: 0,
      backgroundColor: 'rgba(255,255,255,1.00)',
      textColor: 'rgba(0,0,0,1.00)',
      accentColor: 'rgba(255,220,0,1.00)',
      fontSize: 20,
    );

    // setCue 接受 scroll 形参，scrollToCenter 受其门控（关跟随时不滚）。
    expect(html, contains('function setCue(index, scroll)'));
    expect(
      html,
      contains(
        'if (scroll !== false && !window.__lyricsCaretActive) scrollToCenter',
      ),
    );
    // 桥接把第二参（followAudio）透传给 setCue。
    expect(html, contains('window.__lyricsSetCue = function(index, scroll)'));
    // 旧码（恒调 scrollToCenter、单参 setCue）下这三条全红——非同义反复。
    expect(html, isNot(contains('window.__lyricsSetCue = function(index) {')));
  });

  test(
    'lyrics scroll targets the real overflow container, not window (BUG-784)',
    () {
      final String html = LyricsModeHtml.generate(
        documentId: 1,
        cues: <AudioCue>[cue(0), cue(1), cue(2)],
        currentIndex: 1,
        backgroundColor: 'rgba(255,255,255,1.00)',
        textColor: 'rgba(0,0,0,1.00)',
        accentColor: 'rgba(255,220,0,1.00)',
        fontSize: 20,
      );

      // BUG-784: `html,body{height:100%;overflow-x:hidden}` 让 overflow-y 计算成 auto，
      // body 才是真正滚动容器；旧码 `window.scrollBy` 作用于 scrollingElement(html) → 空转，
      // 高亮更新但页面不跟随滚动。修后必须滚真正有溢出的元素、且不再用 window.scrollBy。
      expect(html, isNot(contains('window.scrollBy(')));
      expect(html, contains('function _lyricsScrollTarget()'));
      // 增量滚动打到容器的 scrollTop/scrollLeft（横排纵滚 / 竖排横滚）。
      expect(html, contains('s.scrollTop += d'));
      expect(html, contains('s.scrollLeft += d'));
    },
  );

  test(
    'reader _onCueChanged passes followAudio (+force-reveal) into __lyricsSetCue',
    () {
      final String src = readReaderPageSource();

      // 歌词分支必须把跟随开关透传进 JS scroll 形参（否则自动滚动永远发生）。
      // BUG-757 后 scroll = followAudio || forceReveal（snap 也放行），故断言从
      // 旧的 `${controller.followAudio.value}` 直插改成新的派生变量与推导式。
      // BUG-4007 R2：同步脚本统一由 LyricsModeHtml.overlaySyncScript 拼，reader 只透传。
      expect(src, contains('scroll: scroll,'));
      expect(src, contains('controller.followAudio.value || forceReveal'));
      expect(
        LyricsModeHtml.overlaySyncScript(
          playing: true,
          cue: (
            index: 4,
            scroll: false,
            forceReveal: false,
            fraction: 0,
            ratePerSec: 0,
            sentAtMs: 0,
          ),
        ),
        contains('window.__lyricsSetCue(4, false);'),
      );
    },
  );

  test(
    'lyrics branch consumes force-reveal and re-centers on snap (BUG-757)',
    () {
      final String src = readReaderPageSource();

      // ① force-reveal 一次性旗必须**也在歌词分支**消费——否则 snapReaderToAudio
      //   置的位会泄漏到之后退回正文的 _onCueChanged，凭空多滚。原来只有正文分支调一次
      //   consumeForceReveal()；歌词分支补上后全语料至少 2 处（非同义反复）。
      expect(
        'consumeForceReveal()'.allMatches(src).length,
        greaterThanOrEqualTo(2),
        reason: '歌词分支必须独立消费 force-reveal，防泄漏到正文路径',
      );
      // ② snap 那刻 cue 常没变，__lyricsSetCue 的 index===_currentIdx 早退会吞掉回中；
      //   forceReveal 下必须再显式 __lyricsScrollToCue 强制居中（绕过早退）。
      //   reader 把 forceReveal 透传进 overlaySyncScript，由它拼出显式回中调用。
      expect(src, contains('forceReveal: forceReveal,'));
      expect(
        LyricsModeHtml.overlaySyncScript(
          playing: false,
          cue: (
            index: 4,
            scroll: true,
            forceReveal: true,
            fraction: 0,
            ratePerSec: 0,
            sentAtMs: 0,
          ),
        ),
        contains('window.__lyricsScrollToCue(4);'),
      );
      expect(
        LyricsModeHtml.overlaySyncScript(
          playing: false,
          cue: (
            index: 4,
            scroll: true,
            forceReveal: false,
            fraction: 0,
            ratePerSec: 0,
            sentAtMs: 0,
          ),
        ),
        isNot(contains('__lyricsScrollToCue')),
      );
    },
  );

  test('lyrics html wires middle-button seek via data-cue-index', () {
    // 标准 click 事件对中键从不触发，中键点句 seek 必须单列 mousedown 监听——
    // 本守卫防止它被删掉（并自 lyrics_pointer_seek_guard_test.dart，改为对
    // 生成 HTML 断言：lyrics mode must wire a non-left mouse button to
    // onLyricsPointerSeek using the cue element's data-cue-index）。
    final String html = LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[cue(0), cue(1), cue(2)],
      currentIndex: 0,
      backgroundColor: 'rgba(255,255,255,1.00)',
      textColor: 'rgba(0,0,0,1.00)',
      accentColor: 'rgba(255,220,0,1.00)',
      fontSize: 20,
    );

    expect(html, contains("_lc.addEventListener('mousedown'"));
    expect(html, contains("fushiBridge.emit('onLyricsPointerSeek'"));
    expect(html, contains('data-cue-index'));
  });
}
