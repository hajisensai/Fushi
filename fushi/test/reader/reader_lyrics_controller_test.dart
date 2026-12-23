import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_illustrations.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_lyrics_controller.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// G6：阅读器 State 拆出的歌词模式子域 [ReaderLyricsController] 里不依赖 WebView /
/// 播放器的那部分，直接行为测试。
///
/// 页面怎么编排（进退歌词、装文档、推 cue、喂账本）由阅读器页合并语料的源码守卫钉住
/// （`reader_lyrics_*_static_test` 等）；这里钉对象自身的语义。

AudioCue _cue(int i) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = 'c.xhtml'
  ..sentenceIndex = i
  ..text = 'sentence $i'
  ..startMs = i * 1000
  ..endMs = i * 1000 + 900
  ..audioFileIndex = 0;

ReaderLyricsController _controller({
  VoidCallback? onWebViewRetired,
  VoidCallback? afterWebViewRebuild,
}) => ReaderLyricsController(
  onJsEvent: (ReaderJsEvent event) => null,
  onWebViewRetired: onWebViewRetired ?? () {},
  afterWebViewRebuild: afterWebViewRebuild ?? () {},
);

void main() {
  group('模式', () {
    test('enter 挂上 WebView 位、复位就绪与当前句去重；leave 只关模式', () {
      final ReaderLyricsController lyrics = _controller();
      final AudioCue cue = _cue(1);
      expect(lyrics.mode, isFalse);
      expect(lyrics.webViewRetained, isFalse);
      lyrics.markPageReady();
      expect(lyrics.settle(cue), isTrue);

      lyrics.enter();
      expect(lyrics.mode, isTrue);
      expect(lyrics.webViewRetained, isTrue);
      expect(lyrics.pageReady, isFalse);
      expect(lyrics.settle(cue), isTrue, reason: '进入后同一句要重新落定一次');
      expect(lyrics.settle(cue), isFalse);

      lyrics.leave();
      expect(lyrics.mode, isFalse);
      expect(lyrics.webViewRetained, isTrue, reason: '停放不卸载（BUG-3913）');
      expect(lyrics.controller, isNull);
      expect(lyrics.hasWebView, isFalse);
    });

    test('全屏歌词动画只在歌词模式里在场；时间轴按窗口缓存，离开模式即关', () {
      final ReaderLyricsController lyrics = _controller()..enter();
      final List<AudioCue> cues = <AudioCue>[
        for (int i = 0; i < 6; i++) _cue(i),
      ];
      Object timelineAt(int current, [List<AudioCue>? list]) =>
          lyrics.visualizerTimelineFor(
            cues: list ?? cues,
            current: current,
            chapterOf: (AudioCue c) => c.sentenceIndex ~/ 3,
            textOf: (AudioCue c) => c.text,
            globalMsOf: (AudioCue c) => c.startMs,
          );
      expect(lyrics.visualizerShown, isFalse);
      lyrics.showVisualizer(null);
      expect(lyrics.visualizerShown, isTrue);
      final Object first = timelineAt(0);
      expect(timelineAt(2), same(first), reason: '同一章不重建');
      final Object second = timelineAt(3);
      expect(second, isNot(same(first)), reason: '换章');
      expect(
        timelineAt(3, List<AudioCue>.of(cues)),
        isNot(same(second)),
        reason: '换了 cue 列表',
      );
      // 插图表是进歌词模式后才探测完的：装好后要重排出来。
      final Object before = timelineAt(3);
      lyrics.adoptIllustrations(
        LyricsIllustrationController()..load(const <LyricsIllustration>[]),
      );
      final Object after = timelineAt(3);
      expect(after, isNot(same(before)));
      expect(timelineAt(3), same(after));
      lyrics.leave();
      expect(lyrics.visualizerShown, isFalse);
      lyrics.enter();
      expect(lyrics.visualizerShown, isFalse, reason: '再进歌词模式从歌词页开始');
    });

    test('头像随时间轴换章更新，同一章同一个对象，关掉动画清空', () {
      final ReaderLyricsController lyrics = _controller()..enter();
      final List<AudioCue> cues = <AudioCue>[
        for (int i = 0; i < 6; i++) _cue(i),
      ];
      final List<int> asked = <int>[];
      lyrics.showVisualizer(null, (int section) {
        asked.add(section);
        return <int, ImageProvider>{section: const AssetImage('a')};
      });
      Map<int, ImageProvider> avatarsAt(int current) {
        lyrics.visualizerTimelineFor(
          cues: cues,
          current: current,
          chapterOf: (AudioCue c) => c.sentenceIndex ~/ 3,
          textOf: (AudioCue c) => c.text,
          globalMsOf: (AudioCue c) => c.startMs,
        );
        return lyrics.visualizerAvatars;
      }

      final Map<int, ImageProvider> first = avatarsAt(0);
      expect(first.keys, <int>[0]);
      expect(avatarsAt(2), same(first));
      expect(avatarsAt(4).keys, <int>[1]);
      expect(asked, <int>[0, 1]);
      lyrics.hideVisualizer();
      expect(lyrics.visualizerAvatars, isEmpty);
    });

    test('待恢复意图与首次提示旗都是一次性的', () {
      final ReaderLyricsController lyrics = _controller();
      expect(lyrics.takePendingRestore(), isFalse);
      lyrics.pendingRestore = true;
      expect(lyrics.takePendingRestore(), isTrue);
      expect(lyrics.takePendingRestore(), isFalse);

      expect(lyrics.takeHintOnReady(), isFalse);
      lyrics.armHintOnReady();
      expect(lyrics.takeHintOnReady(), isTrue);
      expect(lyrics.takeHintOnReady(), isFalse);
    });

    test('切换在途', () {
      final ReaderLyricsController lyrics = _controller();
      lyrics.beginTransition();
      expect(lyrics.transitioning, isTrue);
      lyrics.endTransition();
      expect(lyrics.transitioning, isFalse);
    });
  });

  group('文档代次', () {
    test('beginDocumentLoad 推进代次、铸新文档 id、复位就绪与浏览态', () {
      final ReaderLyricsController lyrics = _controller();
      lyrics.markPageReady();
      lyrics.jsBrowsing = true;
      final ({int loadGeneration, int documentId}) first = lyrics
          .beginDocumentLoad();
      expect(lyrics.isCurrentLoad(first.loadGeneration), isTrue);
      expect(lyrics.jsRouter.currentDocument, first.documentId);
      expect(lyrics.pageReady, isFalse);
      expect(lyrics.jsBrowsing, isFalse);

      final ({int loadGeneration, int documentId}) second = lyrics
          .beginDocumentLoad();
      expect(second.loadGeneration, greaterThan(first.loadGeneration));
      expect(second.documentId, greaterThan(first.documentId));
      expect(lyrics.isCurrentLoad(first.loadGeneration), isFalse);
    });

    test('只有在途的当前代次文档 URL 放行，且必须在歌词模式', () {
      final ReaderLyricsController lyrics = _controller();
      final int g = lyrics.beginDocumentLoad().loadGeneration;
      final String url = 'https://fushi.local/lyrics?generation=$g';
      lyrics.beginDocumentRequest(g);
      expect(lyrics.isCurrentDocumentUrl(url), isFalse, reason: '不在歌词模式');
      lyrics.enter();
      expect(lyrics.isCurrentDocumentUrl(url), isTrue);
      expect(
        lyrics.isCurrentDocumentUrl('https://fushi.local/other?generation=$g'),
        isFalse,
      );
      lyrics.endDocumentRequest(g);
      expect(lyrics.isCurrentDocumentUrl(url), isFalse);
    });

    test('主框架加载失败只结束当前在途那一份', () {
      final ReaderLyricsController lyrics = _controller()..enter();
      final int g = lyrics.beginDocumentLoad().loadGeneration;
      final String url = 'https://fushi.local/lyrics?generation=$g';
      lyrics.beginDocumentRequest(g);
      lyrics.noteDocumentLoadFailed(
        'https://fushi.local/lyrics?generation=${g - 1}',
      );
      expect(lyrics.isCurrentDocumentUrl(url), isTrue);
      lyrics.noteDocumentLoadFailed(url);
      expect(lyrics.isCurrentDocumentUrl(url), isFalse);
    });

    test('finalize 同代次幂等；retireDocument 作废一切在途', () {
      final ReaderLyricsController lyrics = _controller()..enter();
      final int g = lyrics.beginDocumentLoad().loadGeneration;
      expect(lyrics.beginFinalizing(g), isTrue);
      expect(lyrics.beginFinalizing(g), isFalse);
      lyrics.endFinalizing(g);
      expect(lyrics.beginFinalizing(g), isTrue);

      lyrics.beginDocumentRequest(g);
      lyrics.markPageReady();
      lyrics.retireDocument();
      expect(lyrics.isCurrentLoad(g), isFalse);
      expect(lyrics.jsRouter.currentDocument, isNull);
      expect(lyrics.pageReady, isFalse);
      expect(
        lyrics.beginFinalizing(g),
        isTrue,
        reason: 'retire 清掉了在途 finalize 登记',
      );
    });

    test('documentGenerationFromUrl 只认 fushi.local/lyrics', () {
      expect(
        ReaderLyricsController.documentGenerationFromUrl(
          'https://fushi.local/lyrics?generation=7',
        ),
        7,
      );
      expect(
        ReaderLyricsController.documentGenerationFromUrl(
          'http://fushi.local/lyrics?generation=7',
        ),
        isNull,
      );
      expect(ReaderLyricsController.documentGenerationFromUrl(null), isNull);
    });

    test('renderer 死亡换代：作废文档并回调页面', () async {
      int retired = 0;
      int rebuilt = 0;
      final ReaderLyricsController lyrics = _controller(
        onWebViewRetired: () => retired++,
        afterWebViewRebuild: () => rebuilt++,
      )..enter();
      final int g = lyrics.beginDocumentLoad().loadGeneration;
      lyrics.markPageReady();
      await lyrics.deathGuard.handleWebContentTerminated();
      expect(retired, 1);
      expect(rebuilt, 1);
      expect(lyrics.isCurrentLoad(g), isFalse);
      expect(lyrics.pageReady, isFalse);
      expect(lyrics.controller, isNull);
    });
  });

  group('cue 窗口与退出', () {
    test('adoptWindow / adoptSlice；resetForExit 清空并交回阅读位置', () {
      final ReaderLyricsController lyrics = _controller()..enter();
      final List<AudioCue> all = List<AudioCue>.generate(10, _cue);
      lyrics.adoptWindow(
        LyricsCueWindow.select(
          allBookCues: all,
          chapterCues: const <AudioCue>[],
          allBookIndex: 5,
          chapterIndex: 0,
          maxCues: 4,
        ),
      );
      expect(lyrics.cueWindowUsesAllBookCues, isTrue);
      expect(lyrics.cueIndexOffset, 3);
      expect(lyrics.cueList, all.sublist(3, 7));

      lyrics.adoptSlice(all.sublist(4, 8), 4);
      expect(lyrics.cueIndexOffset, 4);
      expect(lyrics.cueList.length, 4);

      lyrics.setReadingPoint(2, 30);
      lyrics.armHintOnReady();
      expect(lyrics.settle(all.first), isTrue);
      final int probe = lyrics.beginIllustrationProbe();

      final ({int chapter, int offset})? point = lyrics.resetForExit();
      expect(point, (chapter: 2, offset: 30));
      expect(lyrics.readingPoint, isNull);
      expect(lyrics.cueList, isEmpty);
      expect(lyrics.cueIndexOffset, 0);
      expect(lyrics.cueWindowUsesAllBookCues, isFalse);
      expect(lyrics.takeHintOnReady(), isFalse);
      expect(lyrics.settle(all.first), isTrue, reason: '当前句去重复位');
      expect(lyrics.isCurrentIllustrationProbe(probe), isFalse);
      expect(lyrics.illustrations, isNull);
    });

    test('没有整书 cue 时窗口就是当前章 cue', () {
      final List<AudioCue> chapter = List<AudioCue>.generate(3, _cue);
      final LyricsCueWindow window = LyricsCueWindow.select(
        allBookCues: const <AudioCue>[],
        chapterCues: chapter,
        allBookIndex: -1,
        chapterIndex: 9,
      );
      expect(window.usesAllBookCues, isFalse);
      expect(window.indexOffset, 0);
      expect(window.currentIndex, 2);
      expect(identical(window.cues, chapter), isTrue);
    });
  });

  test('插图观测：swap 交回上一次观测', () {
    final ReaderLyricsController lyrics = _controller();
    expect(
      lyrics.swapIllustrationObservation((jumpSerial: 1, audioMs: 10)),
      isNull,
    );
    expect(lyrics.swapIllustrationObservation(null), (
      jumpSerial: 1,
      audioMs: 10,
    ));
  });
}
