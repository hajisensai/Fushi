import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_audio_cue_set.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_audiobook_binding.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show MatchableOffset;

/// G6：阅读器 State 拆出的有声书 cue 子域 [ReaderAudioCueSet] 与有声书绑定子域
/// [ReaderAudiobookBinding] 里不依赖播放器 / WebView 的那部分，直接行为测试。
///
/// 页面怎么把它们接起来（解绑时 clear、prime 时 adopt、查词时 cueForOffset……）由
/// 阅读器页合并语料的源码守卫钉住；这里钉对象自身的语义。

AudioCue _cue(int i, {String fragment = '', String? text}) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = 'c.xhtml'
  ..sentenceIndex = i
  ..textFragmentId = fragment
  ..text = text ?? 'sentence number $i'
  ..startMs = i * 400000
  ..endMs = i * 400000 + 900
  ..audioFileIndex = 0;

String _hit(int section, int start, int end) => SubtitleRematchCodec.encodeHit(
  sectionIndex: section,
  normCharStart: start,
  normCharEnd: end,
);

/// 生成的正文：第 0 章带句 0..1，第 1 章带句 2..3（`data-cue-id` 与 CuesToEpub 同形）。
GeneratedBodyCueChapters _body() =>
    GeneratedBodyCueChapters.fromChapterXhtmls(<String?>[
      '<p><span data-cue-id="0">a</span><span data-cue-id="1">b</span></p>',
      '<p><span data-cue-id="2">c</span><span data-cue-id="3">d</span></p>',
    ]);

void main() {
  group('ReaderAudioCueSet', () {
    test('来源身份：SRT / 有声书 / TTS 各自落位，clear 一并失效', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      set.bindSrtBook('srt-1');
      expect(set.srtBookUid, 'srt-1');
      expect(set.audiobookBookKey, isNull);

      set.clear();
      set.bindAudiobook('book-1');
      expect(set.srtBookUid, isNull);
      expect(set.audiobookBookKey, 'book-1');

      final List<AudioCue> tts = <AudioCue>[_cue(0)];
      set.bindTts(cues: tts, bookKey: 'book-2');
      expect(set.ttsCues, same(tts));
      expect(set.audiobookBookKey, 'book-2');
    });

    test('逐句音频判据按 cue 内容算；TTS 恒为逐句音频', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      final List<AudioCue> plain = <AudioCue>[_cue(0), _cue(1)];
      set.adoptAllCues(plain);
      expect(set.allCues, same(plain));
      expect(set.sentenceAudio, isFalse);

      set.adoptAllCues(<AudioCue>[_cue(0), _cue(1, fragment: _hit(0, 0, 5))]);
      expect(set.sentenceAudio, isTrue);

      final List<AudioCue> tts = <AudioCue>[_cue(0)];
      set.adoptTtsCues(tts);
      expect(set.allCues, same(tts));
      expect(set.sentenceAudio, isTrue);
    });

    test('clear 丢掉缓存 / 映射 / 身份，但音频槽已落定是开书一次性事实', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet()
        ..bindSrtBook('srt-1')
        ..markSlotResolved();
      final List<AudioCue> cues = <AudioCue>[
        for (int i = 0; i < 4; i++)
          _cue(i, fragment: _hit(0, i * 10, i * 10 + 5)),
      ];
      set.adoptAllCues(cues);
      set.adoptSrtChapters(_body());
      expect(set.hasSrtChapterMap, isTrue);

      set.clear();
      expect(set.srtBookUid, isNull);
      expect(set.audiobookBookKey, isNull);
      expect(set.ttsCues, isNull);
      expect(set.allCues, isNull);
      expect(set.sentenceAudio, isFalse);
      expect(set.hasSrtChapterMap, isFalse);
      expect(set.srtChapterOf(0), isNull);
      expect(set.slotResolved, isTrue);
    });

    test('SRT 映射从正文读回：句号 → 正文章号与首末句号，越界为 null', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      expect(set.srtChapterOf(0), isNull);
      set.adoptSrtChapters(_body());
      expect(set.srtChapterOf(1), 0);
      expect(set.srtChapterOf(2), 1);
      expect(set.srtChapterOf(9), isNull);
      expect(set.srtChapterRange(0), (0, 1));
      expect(set.srtChapterRange(1), (2, 3));
      expect(set.srtChapterRange(2), isNull);
      expect(set.srtChapterRange(-1), isNull);

      // 正文里没有 cue span（配对进用户 EPUB 的书）：读回过、但查询一律 null。
      final ReaderAudioCueSet empty = ReaderAudioCueSet()
        ..adoptSrtChapters(GeneratedBodyCueChapters.empty());
      expect(empty.hasSrtChapterMap, isTrue);
      expect(empty.srtChapterRange(0), isNull);
      expect(empty.srtChapterOf(0), isNull);
    });

    test('ensureSrtChapterMap：只对 SRT 书读，一次绑定只读一次，解绑后迟到的结果作废', () async {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      int reads = 0;
      Future<GeneratedBodyCueChapters> read() async {
        reads++;
        return _body();
      }

      await set.ensureSrtChapterMap(read);
      expect(reads, 0, reason: '没挂 SRT 书不读正文');

      set.bindSrtBook('srt-1');
      await Future.wait(<Future<void>>[
        set.ensureSrtChapterMap(read),
        set.ensureSrtChapterMap(read),
      ]);
      await set.ensureSrtChapterMap(read);
      expect(reads, 1);
      expect(set.srtChapterOf(3), 1);

      // 读盘期间解绑（换书）：旧绑定的结果不能落到新绑定上。
      set.clear();
      set.bindSrtBook('srt-2');
      final Completer<GeneratedBodyCueChapters> slow =
          Completer<GeneratedBodyCueChapters>();
      final Future<void> stale = set.ensureSrtChapterMap(() => slow.future);
      set.clear();
      set.bindSrtBook('srt-3');
      slow.complete(_body());
      await stale;
      expect(set.hasSrtChapterMap, isFalse);
      await set.ensureSrtChapterMap(read);
      expect(reads, 2);
      expect(set.hasSrtChapterMap, isTrue);
    });

    test('查词坐标索引：命中本章区间，换列表实例后重建', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      final List<AudioCue> first = <AudioCue>[
        _cue(0, fragment: _hit(3, 0, 10)),
        _cue(1, fragment: _hit(3, 10, 20)),
        _cue(2, fragment: _hit(4, 0, 10)),
      ];
      expect(set.cueForOffset(first, 3, const MatchableOffset(12)), first[1]);
      expect(set.cueForOffset(first, 4, const MatchableOffset(5)), first[2]);
      expect(set.cueForOffset(first, 3, const MatchableOffset(25)), isNull);

      final List<AudioCue> second = <AudioCue>[
        _cue(7, fragment: _hit(3, 0, 30)),
      ];
      expect(set.cueForOffset(second, 3, const MatchableOffset(12)), second[0]);
    });

    test('SRT 按句子文本反查：只在正文本章里找，先全等再包含；非 SRT 书为 null', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, text: 'alpha line'),
        _cue(1, text: 'beta line'),
        _cue(2, text: 'alpha line'),
        _cue(3, text: 'gamma'),
      ];
      set.adoptAllCues(cues);
      expect(set.srtCueForSentence('alpha line', 0), isNull);

      set.bindSrtBook('srt-1');
      set.adoptSrtChapters(_body());
      expect(set.srtCueForSentence(' alpha line ', 1), same(cues[2]));
      expect(set.srtCueForSentence('alpha line', 0), same(cues[0]));
      expect(set.srtCueForSentence('say gamma now', 1), same(cues[3]));
      expect(set.srtCueForSentence('   ', 0), isNull);
      // 章号越界：退回全书范围。
      expect(set.srtCueForSentence('beta line', 9), same(cues[1]));
    });

    test('SRT 制卡候选：正文本章的 cue；没有映射时全书；非 SRT 书为 null', () {
      final ReaderAudioCueSet set = ReaderAudioCueSet();
      final List<AudioCue> cues = <AudioCue>[
        for (int i = 0; i < 4; i++) _cue(i),
      ];
      set.adoptAllCues(cues);
      expect(set.srtMiningCues(0), isNull);

      set.bindSrtBook('srt-1');
      expect(set.srtMiningCues(0), same(cues));
      set.adoptSrtChapters(_body());
      expect(set.srtMiningCues(1), <AudioCue>[cues[2], cues[3]]);
      expect(set.srtMiningCues(5), same(cues));
    });
  });

  group('ReaderAudiobookBinding（不依赖控制器的部分）', () {
    ReaderAudiobookBinding binding({void Function()? onHold}) =>
        ReaderAudiobookBinding(
          onChromePlaybackChanged: () {},
          onChromeAttached: (_) {},
          onChromeDetached: (_) {},
          restartSentenceAfterLookup: () => false,
          onLookupHoldChanged: onHold ?? () {},
        );

    test('句内翻页代际：换代后旧代际作废', () {
      final ReaderAudiobookBinding b = binding();
      final int first = b.nextCueEdgeGen();
      expect(b.isCueEdgeGen(first), isTrue);
      final int second = b.nextCueEdgeGen();
      expect(b.isCueEdgeGen(first), isFalse);
      expect(b.isCueEdgeGen(second), isTrue);
    });

    test('跨章到达标记：只在目标章落地后的第一条真实 cue 消费', () {
      final ReaderAudiobookBinding b = binding()..markChapterArrival(5);
      final AudioCue real = _cue(0, fragment: _hit(5, 0, 3));
      expect(
        b.consumeChapterArrival(
          cue: _cue(0),
          currentChapter: 5,
          restoreInFlight: false,
        ),
        isFalse,
        reason: '未匹配 cue 不消费',
      );
      expect(
        b.consumeChapterArrival(
          cue: real,
          currentChapter: 5,
          restoreInFlight: true,
        ),
        isFalse,
        reason: '恢复中不消费',
      );
      expect(
        b.consumeChapterArrival(
          cue: real,
          currentChapter: 4,
          restoreInFlight: false,
        ),
        isFalse,
        reason: '还没到目标章不消费',
      );
      expect(
        b.consumeChapterArrival(
          cue: real,
          currentChapter: 5,
          restoreInFlight: false,
        ),
        isTrue,
      );
      expect(
        b.consumeChapterArrival(
          cue: real,
          currentChapter: 5,
          restoreInFlight: false,
        ),
        isFalse,
        reason: '只消费一次',
      );
      b.markChapterArrival(-1);
      expect(
        b.consumeChapterArrival(
          cue: real,
          currentChapter: 5,
          restoreInFlight: false,
        ),
        isFalse,
      );
    });

    test('纯图片章停留与片段导出的在途标记', () {
      final ReaderAudiobookBinding b = binding();
      expect(b.imageChapterPauseInFlight, isFalse);
      b.beginImageChapterPause();
      expect(b.imageChapterPauseInFlight, isTrue);
      b.endImageChapterPause();
      expect(b.imageChapterPauseInFlight, isFalse);

      expect(b.clipExporting, isFalse);
      b.beginClipExport();
      expect(b.clipExporting, isTrue);
      b.endClipExport();
      expect(b.clipExporting, isFalse);
    });

    test('没挂有声书时查词暂停只登记、不欠续播，放手不回调', () {
      int holdChanges = 0;
      final ReaderAudiobookBinding b = binding(onHold: () => holdChanges++);
      expect(b.controller, isNull);
      b.pauseForLookup(PlaybackHoldReason.lookup, pause: true);
      expect(b.lookupResumeOwed, isFalse);
      expect(b.playbackHeldForLookup, isFalse);
      b.releaseLookupPause(PlaybackHoldReason.lookup, resume: true);
      b.dropLookupPauseDebt();
      expect(holdChanges, 0);
    });
  });
}
