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
    // 远端：换集与同一集重载都经 [_loadRemoteStream] 取流起播，取消收在它里面，
    // 一处覆盖所有远端入口；开新一程（_episodeSlot.open）后紧跟的就是它。
    final RegExp remoteOpenThenLoad = RegExp(
      r'final VideoEpisodeSession session = _episodeSlot\.open\(identity, exit: exit\);\s*\n\s*await _loadRemoteStream\(\s*\n\s*session,',
    );
    expect(
      remoteOpenThenLoad.hasMatch(src),
      isTrue,
      reason: '远端换集经 _loadRemoteStream',
    );
    final String remoteLoad = bodyOf('Future<void> _loadRemoteStream(');
    final int cancelAt = remoteLoad.indexOf('_cancelGraphicSubtitleOcr();');
    expect(cancelAt, isNonNegative, reason: '远端取流起播先取消在途的整轨转文字');
    // 取消在应用新流（_applyLoad）之前，旧流的抽轨不会和新流的起播重叠。
    final int applyAt = remoteLoad.indexOf('_applyLoad(');
    expect(applyAt, isNonNegative, reason: '远端取流起播复用 _applyLoad');
    expect(cancelAt, lessThan(applyAt), reason: '取消先于 _applyLoad');
    // 光盘：换标题（_episodeSlot.renew）的地方紧跟取消。
    final RegExp bumpThenCancel = RegExp(
      r'_episodeSlot\.renew\(\);\s*\n(?:\s*//[^\n]*\n)*\s*_cancelGraphicSubtitleOcr\(\);',
    );
    expect(bumpThenCancel.hasMatch(src), isTrue, reason: '光盘换标题');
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
