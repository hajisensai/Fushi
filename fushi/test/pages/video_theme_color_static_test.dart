import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

/// 剥掉 `_buildVideoSideActionRail` 方法体（TODO-274 右侧悬浮操作 rail）：浮在视频画面
/// 上的圆形操作按钮按播放器惯例用「半透明黑底 + 白图标」做高对比悬浮 chrome（与
/// allowlist 的 letterbox `fill: Colors.black` 同理是覆盖在画面上的内容层，不是跟随主题
/// 的页面 chrome）。白/黑禁令针对的是字幕 / 控制条颜色应跟随 ColorScheme，不应殃及该
/// 悬浮 rail，否则守卫会误把这枚合法浮层按钮判为「硬编码白色」。
String _withoutVideoSideActionRail(String source) {
  const String start = 'Widget _buildVideoSideActionRail(';
  final int startIdx = source.indexOf(start);
  if (startIdx < 0) return source;
  // rail 方法后紧跟一个 doc-comment + 方法；用下一个方法签名作为终点边界。
  final int endIdx = source.indexOf('/// 把 [video]（media_kit', startIdx);
  if (endIdx <= startIdx) return source;
  return source.substring(0, startIdx) + source.substring(endIdx);
}

void main() {
  test('video subtitles and chrome derive visible colors from ColorScheme', () {
    // TODO-590 batch16: 字幕/chrome 取色断言（_subtitleStyle.resolveTextColor 等）与
    // _buildVideoSideActionRail 都已搬到 video_fushi/layout.part.dart，故读「主壳 + 全部
    // part」合并语料；strip 锚点（rail 起点 + _videoWithSubtitlePanel doc）在 part 内相邻、
    // 合并语料保持原顺序，剥离范围与原单文件等价。
    final String source = _withoutVideoSideActionRail(readVideoFushiSource());

    // #2312：字幕文字色画在视频画面上，不跟随 App 主题（旧数据 null 解析为固定白），
    // 页面不得再从 ColorScheme 给它喂回退色。
    expect(source, isNot(contains('_subtitleTextColor(')));
    expect(source, contains('_videoChromeColorScheme'));
    // UI 巡检 PR-4：标题前景改 chrome 固定近白（不随 colorScheme），签名去 cs 参。
    expect(source, contains('TextStyle _videoControlTitleStyle()'));
    expect(source, contains('_osdSurfaceColor(ColorScheme'));
    expect(source, contains('_osdTextColor(ColorScheme'));
    // 链式调用允许 formatter 在 receiver 与方法名之间断行；仍锁同一 receiver/method。
    for (final String method in <String>[
      'resolveTextColor',
      'resolveShadowColor',
      'resolveBackgroundColor',
      'resolveFontWeight',
      'resolveShadowThickness',
    ]) {
      expect(
        // 字幕 overlay 经 ValueListenableBuilder 订阅样式（video-36f），receiver 是 builder
        // 的 `style`。
        RegExp(
          '(?:_subtitleStyle|\\bstyle)\\s*\\.\\s*$method\\s*\\(',
        ).hasMatch(source),
        isTrue,
        reason: '字幕样式必须经 _subtitleStyle.$method 解析，不能绕过主题/缩放',
      );
    }
    expect(
      source,
      contains('double get _videoUiScale => appModel.themeNotifier.appUiScale'),
    );
    expect(source, contains('uiScale: _videoUiScale'));
    expect(source, isNot(contains('FushiAppUiScale.of(context)')));
    expect(source, isNot(contains('fontWeight: _subtitleStyle.fontWeight')));
    expect(source, isNot(contains('fontWeight: style.fontWeight')));
    expect(source, isNot(contains('shadowThickness: style.shadowThickness')));
    expect(
      source,
      isNot(contains('shadowThickness: _subtitleStyle.shadowThickness')),
    );
    expect(source, isNot(contains('color: Colors.white')));
    expect(source, isNot(contains('color: Colors.black.withValues')));
  });

  test('video letterbox/pillarbox fill is solid black (TODO-053)', () {
    // TODO-590 batch16: letterbox 的 `fill: Colors.black,` 在 _buildVideoBody 已搬到
    // video_fushi/layout.part.dart，故读「主壳 + 全部 part」合并语料。
    final String source = readVideoFushiSource();

    // 播放器画面外围（letterbox/pillarbox）按播放器惯例固定纯黑，不跟随主题 surface。
    // 唯一例外是网页档（底层合成）：站点画面在 Flutter 下面，Video 必须透明才透得出来，
    // 黑边由页面里的 <video> 自己垫（web_video_glue.js 的 video-only 样式）。
    expect(
      source.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        'fill: _driver.videoShowsThroughPage ? Colors.transparent : Colors.black,',
      ),
    );
    expect(
      source,
      isNot(contains('fill: Theme.of(context).colorScheme.surface')),
    );
  });
}
