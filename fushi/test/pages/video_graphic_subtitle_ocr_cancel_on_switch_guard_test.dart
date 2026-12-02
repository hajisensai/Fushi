import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

/// 源码守卫：图形字幕整轨转文字（`_runGraphicTrackOcr`）在**换视频源**时
/// 必须被取消。
///
/// 任务按 `isCurrent()`（`_episodeSlot` 的当前一程 / `_currentVideoPath` / controller）判断结果
/// 是否作废，但抽轨 ffmpeg 只认取消信号：换集 / 换片 / 换光盘标题后若不取消，它会在
/// 后台把旧文件整个读完（大文件可达十几分钟），期间进度卡一直挂在新视频上、
/// `_graphicSubtitleOcrRunning` 也一直把新视频的「转成文字字幕」入口锁成禁用。
///
/// media_kit 在 headless test 跑不起真视频 widget（无 libmpv），沿用源码扫描守卫范式。
void main() {
  final String src = readVideoFushiSource();

  /// [signature] 所在方法体（到下一个同缩进成员为止的粗切片）。
  String bodyOf(String signature) {
    final int start = src.indexOf(signature);
    expect(start, isNonNegative, reason: '找不到 $signature');
    final int end = src.indexOf('\n  }\n', start);
    expect(end, greaterThan(start));
    return src.substring(start, end);
  }

  test('本地换片（_applyLoad 换了视频源）取消在途的整轨转文字', () {
    expect(
      src.contains('if (clipExportSourceChanged) _cancelGraphicSubtitleOcr();'),
      isTrue,
    );
  });

  test('远端换集与光盘换标题同样取消', () {
    // 光盘换标题：在开新一程（_episodeSlot.renew）的地方紧跟取消。
    final RegExp bumpThenCancel = RegExp(
      r'_episodeSlot\.renew\(\);\s*\n(?:\s*//[^\n]*\n)*\s*_cancelGraphicSubtitleOcr\(\);',
    );
    expect(bumpThenCancel.hasMatch(src), isTrue, reason: '光盘换标题');
    // 远端：换集（_openRemoteEpisode 开新一程）与同一集重载都经唯一的取流出口
    // _loadRemoteStream，取消放在那里、且在它第一次 await（向来源取流）之前。
    final String open = bodyOf('Future<void> _openRemoteEpisode(');
    final int openAt = open.indexOf('_episodeSlot.open(');
    expect(openAt, isNonNegative, reason: '远端换集应开新一程');
    expect(
      open.indexOf('_loadRemoteStream(', openAt),
      greaterThan(openAt),
      reason: '远端换集开新一程后经 _loadRemoteStream 取流',
    );
    final String load = bodyOf('Future<void> _loadRemoteStream(');
    final int cancelAt = load.indexOf('_cancelGraphicSubtitleOcr();');
    expect(cancelAt, isNonNegative, reason: '远端换集');
    final int firstAwait = load.indexOf('await ');
    expect(
      firstAwait == -1 || cancelAt < firstAwait,
      isTrue,
      reason: '远端取流前先取消旧流的整轨转文字',
    );
  });

  test('取消信号就是抽轨与逐条识别共用的那一个', () {
    // 本地 / 远端两个入口共用 [_runGraphicTrackOcr]。
    final String body = bodyOf('Future<void> _runGraphicTrackOcr(');
    expect(body.contains('cancel: cancel.future'), isTrue);
    expect(body.contains('!isCurrent() || cancelled()'), isTrue);
    final String cancel = bodyOf('void _cancelGraphicSubtitleOcr()');
    expect(cancel.contains('cancel.complete()'), isTrue);
  });
}
