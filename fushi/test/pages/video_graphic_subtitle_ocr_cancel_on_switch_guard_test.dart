import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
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
    // 光盘换标题：开新一程（_episodeSlot.renew）处紧跟取消。
    final RegExp bumpThenCancel = RegExp(
      r'_episodeSlot\.renew\(\);\s*\n(?:\s*//[^\n]*\n)*\s*_cancelGraphicSubtitleOcr\(\);',
    );
    expect(bumpThenCancel.hasMatch(src), isTrue, reason: '光盘换标题');

    // 远端换集（H2 起）：每集在 _openRemoteEpisode 里开一程，把它交给 _loadRemoteStream
    // 取流起播；同一集重载（换线路 / 换档）经 _reloadRemoteEpisode 换一程后也进同一个
    // _loadRemoteStream。取消钉在这个唯一的取流入口里、第一个 await 之前——旧流的抽轨
    // 在新流开始取之前就被强杀，两条开程路径都覆盖到。
    final String load = methodBody(src, 'Future<void> _loadRemoteStream(');
    final String loadCode = maskCommentsAndStrings(load);
    final int cancelAt =
        identifierCall(
          '_cancelGraphicSubtitleOcr',
          allowNamedConstructor: false,
        ).firstMatch(loadCode)?.start ??
        -1;
    final int firstAwait =
        RegExp(
          r'(?<![A-Za-z0-9_$])await(?![A-Za-z0-9_$])',
        ).firstMatch(loadCode)?.start ??
        loadCode.length;
    expect(cancelAt, isNonNegative, reason: '远端换集：取流入口必须取消在途的整轨转文字');
    expect(cancelAt, lessThan(firstAwait), reason: '远端换集：取消必须在取流的第一个 await 之前');
    expect(
      enclosingIfConditions(load, cancelAt),
      isEmpty,
      reason: '远端换集：取消是无条件的，不挂在任何分支里',
    );
    // 表达式级的条件（`c ? _cancel() : null;`、`c && _cancel();`）不是 if 门，另判：
    // 取消调用必须自成一条语句——前一个有效字符是上一条语句 / 块的边界。
    final String beforeCancel = loadCode.substring(0, cancelAt).trimRight();
    expect(
      <String>[';', '{', '}'],
      contains(
        beforeCancel.isEmpty ? '' : beforeCancel[beforeCancel.length - 1],
      ),
      reason: '远端换集：取消必须自成一条语句，不挂在表达式条件里',
    );
    // 远端开新一程的入口都把那一程交给 _loadRemoteStream（没有绕开它直接起播的远端开程）。
    for (final String opener in <String>[
      'Future<void> _openRemoteEpisode(',
      'Future<bool> _reloadRemoteEpisode(',
    ]) {
      expect(
        containsIdentifierCall(methodBody(src, opener), '_loadRemoteStream'),
        isTrue,
        reason: '$opener 开的新一程必须经 _loadRemoteStream 起播（取消钉在那里）',
      );
    }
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
