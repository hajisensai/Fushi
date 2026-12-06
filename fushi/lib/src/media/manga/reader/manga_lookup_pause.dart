/// 漫画阅读器「查词时暂停」：查词出现时把正在播的朗读 / 漫画有声按住，所有查词都
/// 关掉后恢复；查词前本来就停着的不动。
///
/// 查词有两个来源（[MangaLookupSource]）：页内弹窗（BUG-4907）与第二块屏的伴侣查词
/// （BUG-4908，副屏开着时主屏点字的查词也显示在那边）。两边可能同时开着，所以这里记
/// 「哪些来源还开着」，全部关掉才放手——不让一边关掉就把另一边还在看的查词底下的播放
/// 恢复起来。
///
/// 恢复时可「从被查那句的句首重播」（BUG-4909，与小说阅读器共用
/// `ReaderFushiSource.restartSentenceAfterLookup`）：主屏点 OCR 字查词时阅读器先
/// [noteSentence] 记下被查的句子（页 + OCR 块），这次查词按住的播放恢复时带上它；副屏
/// 面板上自己发起的查词没有被查句，恢复时由音源退到当前句句首。
///
/// 开关与小说阅读器共用「查词时暂停」（`ReaderFushiSource.pauseOnLookup`）。两种音源
/// （成品音频驱动 / 现场合成控制器）由阅读器适配成 [MangaLookupPausable] 交进来。
///
/// 「谁还按着、放手后续不续播」的记账是媒体无关的 [PlaybackHoldSet]；本类只在它上面
/// 加漫画自己的两件事：被查句子的认领，和「已按住的不重复按」。
library;

import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';

/// 查词的来源。
enum MangaLookupSource {
  /// 阅读器自己的查词弹窗栈。
  page,

  /// 第二块屏的伴侣查词。
  companion,
}

/// 被查的句子：第 [pageIndex] 页的 OCR 块 [blocks]。
typedef MangaLookupSentence = ({int pageIndex, List<int> blocks});

/// 能被查词按住的播放。
abstract interface class MangaLookupPausable {
  /// 此刻在出声（或正在为出声做准备：合成 / 等页文字）。
  bool get isRunning;

  void pause();

  /// 恢复被按住的播放；用户这期间自己已经恢复或停掉时由实现自行跳过。
  ///
  /// [restartSentence] 为 true 时从句首重播：[sentence] 非空就是被查的那句（对不上
  /// 任何句子时退到当前句），为空就是当前句；为 false 时原地续播。
  @startsPlayback
  void resume({required bool restartSentence, MangaLookupSentence? sentence});
}

class MangaLookupPause {
  final _MangaHoldTarget _target = _MangaHoldTarget();
  late final PlaybackHoldSet _holds = PlaybackHoldSet(_target);

  /// 主屏刚选中、还没被哪次查词认领的句子（[noteSentence]）。
  MangaLookupSentence? _pending;

  /// 按住期间最近一次带句子的查词所查的句子。
  MangaLookupSentence? _sentence;

  /// 查词正按住播放。
  bool get held => _holds.resumeOwed;

  /// 还开着的查词来源。
  Set<MangaLookupSource> get openSources => <MangaLookupSource>{
    for (final MangaLookupSource source in MangaLookupSource.values)
      if (_holds.holds(_reasonOf(source))) source,
  };

  static PlaybackHoldReason _reasonOf(MangaLookupSource source) =>
      switch (source) {
        MangaLookupSource.page => PlaybackHoldReason.lookup,
        MangaLookupSource.companion => PlaybackHoldReason.companionLookup,
      };

  /// 主屏点 OCR 字要查词了（弹窗或副屏随后打开）：记下被查的句子，由接下来那次
  /// [lookupOpened] 认领。
  void noteSentence(MangaLookupSentence? sentence) => _pending = sentence;

  /// [source] 的查词出现（每层弹窗 / 每个新查词都会来，幂等）。在播且 [enabled] 时
  /// 暂停并按住；已按住的不重复按。
  void lookupOpened(
    MangaLookupSource source,
    MangaLookupPausable? playback, {
    required bool enabled,
  }) {
    final MangaLookupSentence? noted = _pending;
    _pending = null;
    if (noted != null) _sentence = noted;
    _target.playback = playback;
    _holds.acquire(_reasonOf(source), pause: enabled);
  }

  /// [source] 的查词关闭。[resume]：用户关的（false = 副屏带着开着的查词走了，只放手
  /// 不起播）。其它来源还开着就继续按住；全部关掉才放手，[restartSentence] 决定从
  /// 句首重播还是原地续播。
  void lookupClosed(
    MangaLookupSource source,
    MangaLookupPausable? playback, {
    required bool resume,
    required bool restartSentence,
  }) {
    _target
      ..playback = playback
      ..restartSentence = restartSentence
      ..sentence = _sentence;
    _holds.release(_reasonOf(source), resume: resume);
    if (!_holds.isHeld) _sentence = null;
  }

  /// 用户停掉 / 换了音源：撤掉按住，之后关查词不再恢复。
  void drop() {
    _holds.surrender();
    _sentence = null;
  }
}

/// 交给 [PlaybackHoldSet] 的漫画音源：音源每次调用时由阅读器现取（成品音频 / 现场
/// 合成会换），恢复时带上「从哪句重播」。
class _MangaHoldTarget implements PlaybackHoldTarget {
  MangaLookupPausable? playback;
  bool restartSentence = false;
  MangaLookupSentence? sentence;

  @override
  bool get isPlaying => playback?.isRunning ?? false;

  @override
  bool get isAtNaturalEnd => false;

  @override
  void pause() => playback?.pause();

  @override
  void resume() =>
      playback?.resume(restartSentence: restartSentence, sentence: sentence);
}
