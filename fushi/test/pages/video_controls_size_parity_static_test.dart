import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

void main() {
  test('desktop and mobile controls use shared normal/fullscreen sizing', () {
    // TODO-590 batch11：两套 controls 主题已搬到 video_fushi/controls_theme.part.dart，
    // 读「合并语料」（主壳 + 全部 part）才能命中它们 + 全文计数仍覆盖主题体内的引用。
    final String source = readVideoFushiSource();
    final String compact = source.replaceAll(RegExp(r'\s+'), '');

    // 两套 media_kit controls 主题方法体区间（桌面 + 移动），用于把「主题构造器参数」类
    // 计数限定在主题里——BUG-238 让 _subtitleControlsBottomReserve 也用了同名命名参数
    // `buttonBarHeight:`，全文件裸计数会被它污染（2→3），故 theme 参数按区间内计数。
    final int themesStart = source.indexOf(
      'MaterialDesktopVideoControlsThemeData _desktopControlsTheme(',
    );
    // 搬出后主题是 controls_theme.part 的末两方法，原终点 _buildVideoControlButton 在主壳、
    // 排到了它们之前（合并语料里 part 整体追加在主壳后），故改用 part 顶格 extension 闭合
    // `\n}` 作终点——它紧随末方法 _mobileControlsTheme，恰涵盖桌面 + 移动两套主题。
    final int themesEnd = source.indexOf('\n}', themesStart);
    expect(themesStart, greaterThanOrEqualTo(0));
    expect(themesEnd, greaterThan(themesStart));
    // BUG-3062：移动主题的 seekBarBottom 改由纯函数 videoSeekBarContainerBottom(...) 算，
    // 它也有同名命名参数 `buttonBarHeight:`（同 BUG-238 的污染形态）——那是几何函数
    // 入参、不是主题构造器参数，计数前把这段调用整体剥掉。
    final String themes = source
        .substring(themesStart, themesEnd)
        .replaceAll(RegExp(r'videoSeekBarContainerBottom\([^;]*\);'), '');
    expect(
      source.substring(themesStart, themesEnd),
      contains('videoSeekBarContainerBottom('),
      reason: '剥离规则须仍命中真实调用，否则这段豁免已过期',
    );

    // 尺寸基线常量(界面缩放×1.0 时的值)保持 56/32/36(TODO-067 未改基线数值)。
    expect(
      source,
      contains('static const double _videoButtonBarHeightBase = 56'),
    );
    expect(
      source,
      contains('static const double _videoControlIconSizeBase = 32'),
    );
    expect(
      source,
      contains('static const double _videoPlayPauseIconSizeBase = 36'),
    );
    expect(
      source,
      contains('static const double _videoControlTitleFontSizeBase = 16'),
    );
    // UI 巡检 PR-4：标题样式不再吃 ColorScheme（chrome 固定亮色），字号仍随缩放。
    expect(source, contains('TextStyle _videoControlTitleStyle()'));

    // TODO-067:控制条尺寸 getter 必须乘以 _videoUiScale,让顶/底栏图标、按钮条高度、
    // 播放键、标题字号都随「界面大小」缩放(视频页被 FushiAppUiScaleNeutralizer 中和,
    // 否则控制条不吃缩放)。撤掉任一 * _videoUiScale 即转红。
    // 基线按设计系统取自 chrome 契约（[_VideoChromeSkin]），缩放统一乘在这里。
    expect(
      compact,
      contains(
        'doubleget_videoButtonBarHeight=>'
        '_chromeSkin.buttonBarHeightBase(this)*_videoUiScale;',
      ),
      reason: 'button bar height must follow appUiScale (TODO-067)',
    );
    expect(
      compact,
      contains(
        'doubleget_videoControlIconSize=>'
        '_chromeSkin.controlIconSizeBase*_videoUiScale;',
      ),
      reason: 'control icon size must follow appUiScale (TODO-067)',
    );
    expect(
      compact,
      contains(
        'doubleget_videoPlayPauseIconSize=>'
        '_chromeSkin.playPauseIconSizeBase*_videoUiScale;',
      ),
      reason: 'play/pause icon size must follow appUiScale (TODO-067)',
    );
    expect(
      source,
      contains('_videoControlTitleFontSizeBase * _videoUiScale'),
      reason: 'top-bar title font size must follow appUiScale (TODO-067)',
    );

    // TODO-128:底栏进度/总时长文字（media_kit PositionIndicator）默认硬编码 fontSize
    // 12.0、不传 style 时永不随 appUiScale 缩放（067 漏）。桌面 + 移动两处都必须显式
    // 传 style 把字号乘 _videoUiScale。撤掉 * _videoUiScale 即转红。
    // BUG-2832：桌面 / 移动两个指示器收进同一个 `_bottomPositionIndicator`，共用一份
    // style，所以字号表达式只出现一次，且两种指示器都必须吃这份 style。
    expect(
      'fontSize: 12.0 * _videoUiScale'.allMatches(source).length,
      1,
      reason:
          'desktop+mobile position indicators must scale time text by appUiScale (TODO-128)',
    );
    final int indicatorStart = source.indexOf(
      'Widget _bottomPositionIndicator(',
    );
    expect(indicatorStart, greaterThanOrEqualTo(0));
    final String indicator = source.substring(
      indicatorStart,
      source.indexOf('\n  }\n', indicatorStart),
    );
    expect(indicator, contains('fontSize: 12.0 * _videoUiScale'));
    expect(
      indicator,
      contains('MaterialDesktopPositionIndicator(style: style)'),
    );
    expect(indicator, contains('MaterialPositionIndicator(style: style)'));
    expect(
      source,
      isNot(contains('const MaterialDesktopPositionIndicator()')),
      reason:
          'desktop position indicator must pass a scaled style, not fall back to hardcoded 12.0 (TODO-128)',
    );
    expect(
      source,
      isNot(contains('const MaterialPositionIndicator()')),
      reason:
          'mobile position indicator must pass a scaled style, not fall back to hardcoded 12.0 (TODO-128)',
    );

    expect(
      'buttonBarButtonSize: _videoControlIconSize'.allMatches(themes).length,
      2,
      reason:
          'media_kit built-in fullscreen buttons must use the same shared icon size as custom controls',
    );
    expect(
      'buttonBarHeight: _videoButtonBarHeight'.allMatches(themes).length,
      2,
      reason:
          'normal and fullscreen controls should share one explicit touch-height source',
    );
    expect(
      '_videoControlIconSize'.allMatches(source).length,
      greaterThanOrEqualTo(10),
      reason: 'all top/bottom control buttons should share one icon size',
    );
    // media_kit 按钮壳里的播放键（Apple，桌面 / 移动两种壳）同取一个尺寸源。
    final int playStart = source.indexOf('Widget _applePlayPauseButton(');
    expect(playStart, isNonNegative);
    final String play = source.substring(
      playStart,
      source.indexOf('\n  }\n', playStart),
    );
    expect(play, contains('final double size = _videoPlayPauseIconSize;'));
    expect(
      'iconSize: size'.allMatches(play).length,
      2,
      reason: 'desktop and mobile play buttons should use the same size',
    );
    expect(source, isNot(contains('iconSize: 32')));
    expect(source, isNot(contains('iconSize: 36')));
    expect(
      source,
      isNot(
        contains('style: const TextStyle(color: Colors.white, fontSize: 16)'),
      ),
    );

    // TODO-067:左下快进快退用左右镜像对称、平行的 fast_rewind/forward(实心双三角),
    // 取代视觉重心偏移的 replay_10/forward_10(带数字「10」圆弧箭头,显歪)。
    expect(
      source,
      isNot(contains('Icons.replay_10')),
      reason: 'lopsided replay_10 replaced by parallel fast_rewind (TODO-067)',
    );
    expect(
      source,
      isNot(contains('Icons.forward_10')),
      reason:
          'lopsided forward_10 replaced by parallel fast_forward (TODO-067)',
    );
    // BUG-257：桌面 + 移动底栏合并为单一 _centeredBottomControlBar(desktop:)，故并行
    // fast_rewind/forward 在底栏只出现一次（不再 per-theme 重复）。守卫意图（用对称图标、
    // 不用显歪的 replay_10/forward_10）仍由上面的 isNot(replay_10/forward_10) + 此处存在性守住。
    //
    // 计数 1 → 2：小窗档（mini_window.part.dart 的 _buildMiniWindowCenterControls）
    // 是**第二个** ±10 秒表面——mini 档整行底栏已被 theme 收掉（小窗里 56px 的按钮行
    // 吃掉三分之一画面），三键改成居中大圆钮。它与底栏是互斥的两套渲染、不是
    // per-theme 重复，且用的正是本守卫要求的那对对称图标。**上限仍钉死**：再冒出
    // 第三处就说明有人又在按 theme 复制底栏了（BUG-257 的原病），照样转红。
    expect(
      'Icons.fast_rewind_rounded'.allMatches(source).length,
      2,
      reason:
          'bottom bar + mini-window transport each use parallel fast_rewind once '
          '(BUG-257/TODO-067)',
    );
    expect(
      'Icons.fast_forward_rounded'.allMatches(source).length,
      2,
      reason:
          'bottom bar + mini-window transport each use parallel fast_forward once '
          '(BUG-257/TODO-067)',
    );
  });

  test('fullscreen video route is neutralized like the windowed video page', () {
    // _pushNeutralizedVideoFullscreen / _buildFullscreenButton 仍在主壳（合并语料前段），
    // 此切片相对顺序不变；统一读合并语料即可。
    final String source = readVideoFushiSource();

    expect(
      source,
      contains('Future<void> _pushNeutralizedVideoFullscreen('),
      reason:
          'media_kit default fullscreen route is outside VideoFushiPage.neutralized; Fushi must push its own neutralized route',
    );
    final int helper = source.indexOf(
      'Future<void> _pushNeutralizedVideoFullscreen(',
    );
    expect(helper, greaterThanOrEqualTo(0));
    final int end = source.indexOf('Widget _buildFullscreenButton(', helper);
    expect(end, greaterThan(helper));
    final String helperBody = source.substring(helper, end);

    expect(
      helperBody,
      contains('FushiAppUiScaleNeutralizer('),
      reason: 'fullscreen route must cancel the app-wide UI scale too',
    );
    expect(
      helperBody,
      contains('VideoStateInheritedWidget('),
      reason: 'fullscreen route must preserve media_kit video state',
    );
    expect(
      helperBody,
      contains('FullscreenInheritedWidget('),
      reason: 'fullscreen controls must still see media_kit fullscreen context',
    );
    expect(helperBody, contains('width: null'));
    expect(helperBody, contains('height: null'));
    expect(
      source,
      contains('toggleFullscreenOnDoublePress: false'),
      reason:
          'package default double-click route is unneutralized; Fushi should replace it with its own double-click handler',
    );
    expect(
      source,
      contains('void _handleVideoPointerUp('),
      reason: 'double-click fullscreen must remain available',
    );
    expect(source, isNot(contains('const MaterialDesktopFullscreenButton()')));
    expect(source, isNot(contains('const MaterialFullscreenButton()')));
    expect(
      source,
      isNot(contains('package:media_kit_video/media_kit_video_controls/src/')),
      reason:
          'fullscreen route must use media_kit public exports, not private package internals',
    );
  });
}
