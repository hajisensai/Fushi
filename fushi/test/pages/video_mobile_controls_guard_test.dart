import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';

import 'video_fushi_page_source_corpus.dart';

/// BUG-134/147 follow-up source guard（随 TODO-274 + BUG-248B + BUG-257 刷新）。
///
/// 不变式：
/// - 移动视频 controls 顶栏直接暴露动作（字幕/音轨/截图），不依赖右上角「⋮」溢出菜单；
///   设置（tune）已移出顶栏（BUG-248B），改由可配置右侧 rail 承载（与桌面一致）。
/// - 底栏 ±10s seek 按钮按可用宽度门控（窄屏收起），桌面/移动**共用**同一个
///   [_centeredBottomControlBar]（BUG-257：底栏从两套主题各写一遍合并为单一 helper，
///   按 `desktop:` 参数择按钮组件），故进度/播放/seek 各图标只出现一次。
void main() {
  final String src = readVideoFushiSource();

  String region(String startSig, String endSig) {
    final int start = src.indexOf(startSig);
    expect(start, greaterThanOrEqualTo(0), reason: 'missing $startSig');
    final int end = src.indexOf(endSig, start + startSig.length);
    expect(end, greaterThan(start), reason: 'missing $endSig after $startSig');
    return src.substring(start, end);
  }

  test('mobile top bar exposes actions directly without a more menu', () {
    // TODO-590 batch11：两套 controls 主题已搬到 controls_theme.part.dart，改读合并语料 /
    // 端点 `\n}`。`_mobileControlsTheme` 是 part 末方法，主壳里的 `_slotChipItems` 现排在它
    // 之前，不能再当下界；改用 part 顶格闭合 `\n}` 精确覆盖到方法体末（含完整 top/bottom 按钮条）。
    final String body = region(
      'MaterialVideoControlsThemeData _mobileControlsTheme(',
      '\n}',
    );
    // 顶栏按钮行出自 chrome 契约（[_VideoChromeSkin.topButtonBar]）：移动主题传
    // desktop: false，M3E 的按钮行由 [_m3eTopButtonBar] 一处构造（桌面 / 移动共用）。
    expect(
      topButtonBarRegion(body),
      contains(
        '...skin.topButtonBar(this, controller, layout, desktop: false)',
      ),
    );
    final String topBar = region(
      'List<Widget> _m3eTopButtonBar(',
      'List<Widget> _m3eBottomButtonBar(',
    );
    expect(
      topBar.contains('Icons.more_vert'),
      isFalse,
      reason: 'mobile top bar should not depend on an overflow menu',
    );
    expect(
      topBar.contains('_showMobileMoreMenu('),
      isFalse,
      reason: 'mobile more menu entry should stay removed',
    );
    expect(
      topBar.contains('MediaQuery.of(context).size.width >= 600'),
      isFalse,
      reason: 'top bar should not branch into narrow more menu / wide inline',
    );
    expect(
      RegExp(
        r'_topBarSlotGroup\(\s*VideoControlSlot\.topRight',
      ).hasMatch(topBar),
      isTrue,
      reason:
          'top-right actions should be rendered by the real top-bar slot group',
    );
    final String group = region(
      'Widget _topBarSlotGroup(',
      'String get _clipExportTooltip',
    );
    // BUG-2832：按钮放得下时照旧直接摆在顶栏上（不依赖菜单）；只有放不下的才按优先级
    // 收进组尾「⋯」——取代旧的横滚 ListView（右组从左边被裁，只剩半个图标）。组按实际
    // 显示的内容宽收缩（fill: false），顶栏才能把按钮用剩的宽度交给标题。
    expect(
      group.contains('return VideoControlBar('),
      isTrue,
      reason: 'top-bar groups must lay out through VideoControlBar',
    );
    expect(
      group.contains('fill: false'),
      isTrue,
      reason:
          'top-bar groups must shrink-wrap to their visible content so the top '
          'bar can hand the leftover width to the title',
    );
    expect(
      group.contains('ListView('),
      isFalse,
      reason: 'top-bar groups must not scroll/clip buttons when squeezed',
    );
    expect(
      group.contains('SingleChildScrollView('),
      isFalse,
      reason: 'top-bar groups must not scroll/clip buttons when squeezed',
    );
    final List<VideoControlItem> topRightItems = VideoControlLayout
        .currentChrome
        .itemsIn(VideoControlSlot.topRight);
    // 2026-10-05 M3E 重排：字幕轨默认挪到底栏右（高频），仍在真实控制条里。
    expect(
      VideoControlLayout.currentChrome
          .itemsIn(VideoControlSlot.bottomRight)
          .contains(VideoControlItem.subtitleTrack),
      isTrue,
      reason: 'subtitle source must default into the real bottom-right slot',
    );
    // 2026-10-06 遮挡最小化：音轨默认移出播放器，常驻右上「⋯」。
    expect(
      topRightItems.contains(VideoControlItem.audioTrack),
      isFalse,
      reason: 'audio track folds into the top-right ⋯ by default',
    );
    expect(
      VideoControlLayout.currentChrome.removedItems,
      contains(VideoControlItem.audioTrack),
    );
    expect(
      topRightItems.contains(VideoControlItem.screenshot),
      isTrue,
      reason: 'screenshot action must default into the real top-right slot',
    );
    expect(src.contains('_showSubtitleSourceMenu(controller)'), isTrue);
    expect(src.contains('_showAudioTrackMenu(controller)'), isTrue);
    expect(src.contains('_saveScreenshot()'), isTrue);
    // BUG-248B：设置（tune）已从顶栏移出，改由可配置右侧 rail 承载（与桌面一致），
    // 故顶栏不再硬编码 tune 按钮；设置仍经数据化按钮模型可达。
    expect(
      topBar.contains('Icons.tune'),
      isFalse,
      reason: 'settings moved off the top bar to the configurable right rail',
    );
    expect(
      src.contains('case VideoControlButton.settings:'),
      isTrue,
      reason: 'settings reachable via configurable VideoControlButton.settings',
    );
    expect(
      topBar.contains('Icons.speed'),
      isFalse,
      reason: 'speed remains reachable from settings without crowding top bar',
    );
  });

  test(
    'mobile fullscreen slot is a real rotate button, never a zero-width entry',
    () {
      // BUG-221：移动端不进全屏路由。BUG-2832 审查：零宽条目照样进 VideoControlBar、
      // 被收进「⋯」，菜单里冒出一行点了无效的条目——所以移动端要么在渲染门上排除，要么
      // 画成真按钮。拍板台 P9AS-fvjJh 起移动端这个槽位是「转竖屏 / 转横屏」：两端都渲染，
      // 移动端画普通图标按钮、点击只改方向锁（不进全屏路由）。
      final String gate = region(
        'bool _shouldRenderControlItem(',
        'Widget _topBarSlotGroup(',
      );
      expect(
        RegExp(
          r'case VideoControlItem\.fullscreen:\s*return true;',
        ).hasMatch(gate),
        isTrue,
        reason: 'fullscreen slot renders on both platforms',
      );
      expect(
        RegExp(
          r'case VideoControlItem\.fullscreen:\s*//[^\n]*\n\s*if \(isMobilePlatform\) \{\s*return _plainSlotButton\(',
        ).hasMatch(src),
        isTrue,
        reason: 'mobile draws the rotate button as a plain slot button',
      );
      expect(
        RegExp(
          r'case VideoControlItem\.fullscreen:\s*//[^\n]*\n\s*if \(isMobilePlatform\) \{\s*_toggleVideoScreenOrientation\(\);',
        ).hasMatch(src),
        isTrue,
        reason: 'mobile tap toggles the orientation instead of fullscreen',
      );
    },
  );

  test('video bottom bar is one shared width-gated helper (BUG-257)', () {
    // BUG-257：桌面 + 移动底栏合并为单一 [_centeredBottomControlBar]（按 desktop: 参数
    // 择 Material*/MaterialDesktop* 组件），故各按钮只出现一次，不再 per-theme 重复。
    // BUG-2832：±10s 带不带文字不再按任何宽度阈值判（旧 `barWidth >= 600`），而是由
    // VideoControlBar 按这条栏实际放不放得下决定（compactChild = 纯图标形态）。
    expect(
      src.contains('_hasRoomyVideoBottomBar'),
      isFalse,
      reason: 'seek labels must follow actual fit, not a width threshold',
    );
    // 两套 controls 主题 bottomButtonBar 都经 chrome 契约取同一条按钮行，M3E 的
    // 按钮行（[_m3eBottomButtonBar]）委托同一个共享 helper。
    for (final String desktop in <String>['true', 'false']) {
      expect(
        src,
        contains(
          '...skin.bottomButtonBar(this, controller, layout, desktop: $desktop)',
        ),
      );
    }
    expect(
      'child: _centeredBottomControlBar('.allMatches(src).length,
      1,
      reason:
          'both desktop and mobile bottomButtonBar delegate the shared helper',
    );

    final String bar = region(
      'Widget _centeredBottomControlBar(',
      'Widget _seekLabelButton(',
    );
    expect(
      bar.contains('return VideoControlBar('),
      isTrue,
      reason: 'shared bottom bar should collapse into one VideoControlBar',
    );
    expect(bar.contains('PositionIndicator'), isTrue);
    // 播放键出自 chrome 契约（两套各一个：M3E 的 VideoM3ePlayPauseButton、
    // Apple 的系统字形键），底栏槽位只问契约要。
    expect(src.contains('_chromeSkin.playPauseButton('), isTrue);
    expect(src.contains('VideoM3ePlayPauseButton('), isTrue);
    expect(
      src.contains('_buildVolumeButton(controller'),
      isTrue,
      reason: 'bottom bar should expose a volume adjustment entry',
    );
    expect(
      src.contains('_buildFullscreenButton('),
      isTrue,
      reason: 'bottom bar should use Fushi neutralized fullscreen',
    );
    // TODO-067: ±10s 按钮用左右对称的 fast_rewind/forward（取代显歪的 replay_10/forward_10），
    // 守卫意图仍是「宽屏保留 ±N 秒 seek 按钮」。BUG-257 合并后各只出现一次。
    expect(
      src.contains('Icons.fast_rewind_rounded'),
      isTrue,
      reason: 'shared bottom bar keeps -10s when width allows',
    );
    expect(
      src.contains('Icons.fast_forward_rounded'),
      isTrue,
      reason: 'shared bottom bar keeps +10s when width allows',
    );
    expect(
      src.contains('Icons.replay_10'),
      isFalse,
      reason: 'lopsided replay_10 must stay replaced (TODO-067)',
    );
    expect(
      src.contains('Icons.forward_10'),
      isFalse,
      reason: 'lopsided forward_10 must stay replaced (TODO-067)',
    );
    expect(
      src.contains('Icons.skip_previous'),
      isTrue,
      reason: 'shared bottom bar keeps previous subtitle cue',
    );
    expect(
      src.contains('Icons.skip_next'),
      isTrue,
      reason: 'shared bottom bar keeps next subtitle cue',
    );
  });

  /// 源码守卫（源自 video_mobile_controls_static_test.dart，守卫审计并入）：确保
  /// 「移动端视频播放页有字幕/音轨/设置（剧集）按钮」的接线不被回退。
  ///
  /// 根因：字幕/音轨切换按钮原本只配在 [MaterialDesktopVideoControlsThemeData] 的
  /// topButtonBar（桌面专属）。media_kit 的 [AdaptiveVideoControls] 按平台**互斥**择一
  /// 渲染——桌面读 Desktop 主题，移动（Android/iOS）渲染 [MaterialVideoControls] 读
  /// [MaterialVideoControlsThemeData]。移动端从未配置后者 → 用默认控制条，没有字幕/音轨
  /// 入口；且移动端全屏走 media_kit 独立 root 路由、丢掉 Scaffold AppBar，连设置/剧集
  /// 也不可达。修复是新增 [_mobileControlsTheme] 把这些按钮放进移动 controls 的
  /// topButtonBar，并让 [_buildVideoBody] 同时嵌套两套主题。
  ///
  /// 用静态扫描守卫，因为按平台分流的真实 controls 渲染在 widget 测试里依赖 host 平台、
  /// 难稳定复现移动分支。
  group('移动端字幕/音轨/设置按钮接线（BUG-248 底座）', () {
    final File page = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    final File themePair = File(
      'lib/src/media/video/video_controls_theme_pair.dart',
    );

    late String src;
    late String themePairSrc;
    setUpAll(() {
      expect(page.existsSync(), isTrue, reason: '视频页源文件应存在');
      expect(
        themePair.existsSync(),
        isTrue,
        reason: '视频 controls 主题配对 helper 应存在',
      );
      // TODO-590 batch11：_mobileControlsTheme 已搬到 controls_theme.part.dart，读「合并语料」
      // （主壳 + 全部 part）；其余断言命中的 VideoControlItem/VideoControlButton 分支与接线仍在主壳。
      src = readVideoFushiSource();
      themePairSrc = themePair.readAsStringSync();
    });

    test('存在移动端控制主题 _mobileControlsTheme', () {
      expect(
        src,
        contains('MaterialVideoControlsThemeData _mobileControlsTheme('),
        reason: '应有移动端 controls 主题，否则 AdaptiveVideoControls 在移动端用默认无按钮控制条',
      );
    });

    test('_buildVideoBody 同时嵌套移动与桌面两套 controls 主题', () {
      // 两套主题互斥被对应平台读取，必须都包上才能桌面/移动/全屏全覆盖。
      expect(
        src,
        contains('VideoControlsThemePair('),
        reason: '页面必须通过 VideoControlsThemePair 同时接入移动与桌面 controls 主题',
      );
      expect(
        themePairSrc,
        contains('MaterialVideoControlsTheme('),
        reason: 'helper 必须包 MaterialVideoControlsTheme（移动端 controls 读取）',
      );
      expect(
        themePairSrc,
        contains('MaterialDesktopVideoControlsTheme('),
        reason:
            'helper 必须保留 MaterialDesktopVideoControlsTheme（桌面端 controls 读取）',
      );
      // 移动主题的 normal/fullscreen 都用 _mobileControlsTheme（全屏丢 AppBar 也可达）。
      expect(
        src,
        contains('_currentVideoControlsTheme('),
        reason: '页面应通过同一个 helper 产出移动/桌面 controls 主题',
      );
      expect(
        src,
        contains('mobile: controlsTheme.mobile'),
        reason: '页面应把当前 layout 产出的 mobile controls 主题传给 VideoControlsThemePair',
      );
      expect(
        src,
        contains('desktop: controlsTheme.desktop'),
        reason:
            '页面应把当前 layout 产出的 desktop controls 主题传给 VideoControlsThemePair',
      );
      expect(
        themePairSrc,
        contains('fullscreen: mobile'),
        reason: '移动主题 normal/fullscreen 必须同源，保证全屏可达',
      );
    });

    test('移动 controls 主题含字幕/音轨入口；设置经可配置右侧 rail', () {
      // 截取 _mobileControlsTheme 方法体，断言入口都在其中，避免误把桌面主题命中算进来。
      // 搬出后它是 controls_theme.part 的末方法，原下界 _slotChipItems 在主壳、排到了它
      // 之前（合并语料 part 整体追加在主壳后），故改用 part 顶格 extension 闭合 `\n}` 作下界。
      final int start = src.indexOf(
        'MaterialVideoControlsThemeData _mobileControlsTheme(',
      );
      expect(
        start,
        greaterThanOrEqualTo(0),
        reason: '应能定位 _mobileControlsTheme 方法',
      );
      final int end = src.indexOf('\n}', start);
      expect(
        end,
        greaterThan(start),
        reason: '应能界定 _mobileControlsTheme 方法体范围',
      );
      final String body = src.substring(start, end);
      // 顶栏按钮行出自 chrome 契约：移动主题传 desktop: false，M3E 的按钮行
      // （[_m3eTopButtonBar]）把它原样传给 slot renderer。
      expect(
        body,
        contains(
          '...skin.topButtonBar(this, controller, layout, desktop: false)',
        ),
      );
      final String topBar = region(
        'List<Widget> _m3eTopButtonBar(',
        'List<Widget> _m3eBottomButtonBar(',
      );

      expect(
        RegExp(
          r'_topBarSlotGroup\(\s*VideoControlSlot\.topLeft[\s\S]*?desktop:\s*desktop',
        ).hasMatch(topBar),
        isTrue,
        reason: '移动 controls 应使用真实 topLeft slot 渲染顶栏按钮',
      );
      expect(
        RegExp(
          r'_topBarSlotGroup\(\s*VideoControlSlot\.topRight[\s\S]*?desktop:\s*desktop',
        ).hasMatch(topBar),
        isTrue,
        reason: '移动 controls 应使用真实 topRight slot 渲染字幕/音轨/截图等入口',
      );
      expect(
        body,
        contains('desktop: false'),
        reason: '移动主题调用 slot renderer 时必须走 mobile 按钮分支',
      );
      expect(
        src.contains('case VideoControlItem.subtitleTrack:'),
        isTrue,
        reason: '字幕轨入口应由数据化 VideoControlItem 承载',
      );
      expect(
        src.contains('_showSubtitleSourceMenu(controller)'),
        isTrue,
        reason: '字幕轨入口激活后仍应打开字幕菜单',
      );
      expect(
        src.contains('case VideoControlItem.audioTrack:'),
        isTrue,
        reason: '音轨入口应由数据化 VideoControlItem 承载',
      );
      expect(
        src.contains('_showAudioTrackMenu(controller)'),
        isTrue,
        reason: '音轨入口激活后仍应打开音轨菜单',
      );
      expect(
        src.contains('case VideoControlItem.episodeList:'),
        isTrue,
        reason: '剧集入口应由数据化 VideoControlItem 承载',
      );
      expect(
        src.contains('_showEpisodeList();'),
        isTrue,
        reason: '剧集入口激活后仍应打开剧集列表',
      );
      // BUG-248B / TODO-274：设置（tune）已从 topButtonBar 移出（与桌面一致），改由可配置
      // 的右侧 rail settings 按钮（VideoControlButton.settings → _activateVideoControlButton
      // → _showPlayerSettings）承载，全屏复用同一 builder 故仍可达。故此处不再断言
      // topButtonBar 含设置按钮，而验证设置走数据化按钮模型。
      expect(
        src,
        contains('case VideoControlButton.settings:'),
        reason: '设置入口经可配置 VideoControlButton.settings 承载',
      );
      expect(
        src,
        contains('_showPlayerSettings(sourceSlot: sourceSlot)'),
        reason: '可配置 settings 按钮激活时仍打开 _showPlayerSettings',
      );
      expect(
        src.contains('VideoAppleBarButton('),
        isTrue,
        reason: 'Apple 播放器按钮走 CupertinoButton，不再用 media_kit 的 Material 按钮壳',
      );
      expect(
        body,
        contains('bottomButtonBar: <Widget>['),
        reason: '移动 controls 应继续提供共享底栏',
      );
    });
  });
}

String topButtonBarRegion(String methodBody) {
  final int top = methodBody.indexOf('topButtonBar:');
  final int bottom = methodBody.indexOf('bottomButtonBar:');
  expect(top, greaterThanOrEqualTo(0), reason: 'missing topButtonBar');
  expect(bottom, greaterThan(top), reason: 'missing bottomButtonBar');
  return methodBody.substring(top, bottom);
}
