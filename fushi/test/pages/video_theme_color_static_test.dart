import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

void main() {
  final DartSource video = DartSource.files(videoFushiPageFiles());
  test('video subtitles and chrome derive visible colors from ColorScheme', () {
    // 浮动侧栏已经改用 chrome 前景色，无须豁免相邻的一整段方法。
    final String source = video.units.map(video.code).join('\n');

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
    final String source = video.units.map(video.code).join('\n');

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
