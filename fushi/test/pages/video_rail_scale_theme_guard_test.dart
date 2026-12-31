import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

/// 源码守卫（TODO-388 / TODO-604 / M3E 46% 暗圆底）：屏幕左 / 右浮动 rail 按钮吃
/// 「界面大小」+「固定亮前景」，并按设计系统走 [_VideoChromeSkin.sideRailButton]。
///
/// - M3E 浮动工具栏撤掉整屏黑幕后，裸白图标在纯白画面下会隐身；改为低调的 46%
///   中性半透明暗圆底（[videoM3eSideRailBackdropColor]）+ 固定纯白字形，尺寸走
///   [_m3eButtonExtent]（吃 `_videoUiScale * _controlsDensityScale`），不切彩色选中态；
/// - Cupertino（Apple）保留 [VideoGlassSurface] 透明液态玻璃圆钮 + [_videoControlIconSize]
///   + 固定白字形。
void main() {
  late String src;
  late String skinSrc;
  setUpAll(() {
    src = readVideoFushiSource();
    skinSrc = File(
      'lib/src/pages/implementations/video_fushi/chrome_skin.part.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
  });

  String railForBody() {
    final int start = src.indexOf('Widget _buildVideoSideRailFor(');
    expect(start, greaterThan(0), reason: '应有 _buildVideoSideRailFor');
    final int end = src.indexOf('Widget _videoWithSubtitlePanel(', start);
    expect(end, greaterThan(start));
    return src.substring(start, end);
  }

  String skinSection(String classHeader, String methodHeader) {
    final int cls = skinSrc.indexOf(classHeader);
    expect(cls, greaterThan(0), reason: '应有 $classHeader');
    final int start = skinSrc.indexOf(methodHeader, cls);
    expect(start, greaterThan(cls), reason: '$classHeader 应实现 $methodHeader');
    final int nextOverride = skinSrc.indexOf('@override', start);
    final int end = nextOverride > start ? nextOverride : skinSrc.length;
    return skinSrc.substring(start, end);
  }

  test('_buildVideoSideRailFor 经 _chromeSkin.sideRailButton 分派两套设计系统', () {
    final String body = railForBody();
    expect(
      body.contains('_chromeSkin.sideRailButton('),
      isTrue,
      reason: 'rail 按钮应走 _chromeSkin.sideRailButton，避免在页面里按设计系统分支',
    );
    expect(
      body.contains('cs.surface.withValues(alpha: 0.55)'),
      isFalse,
      reason: 'rail 不得退回旧的 surface@0.55 Material 圆底',
    );
    expect(
      body.contains('shape: const CircleBorder()'),
      isFalse,
      reason: 'rail 不应再用 CircleBorder 圆形背景容器',
    );
  });

  test('M3E sideRailButton 走 _m3eButtonExtent + 46% 暗圆底 + 固定白前景（无彩色选中态）', () {
    final String m3e = skinSection(
      'final class _VideoM3eChromeSkin',
      'Widget sideRailButton(',
    );
    expect(
      m3e.contains('s._m3eButtonExtent'),
      isTrue,
      reason: 'M3E 侧栏按钮必须吃界面缩放与密度档（_m3eButtonExtent）',
    );
    expect(
      m3e.contains('foreground: videoChromeNeutralForeground'),
      isTrue,
      reason: 'M3E 侧栏按钮字形恒用固定纯白（不随日间模式变暗）',
    );
    expect(
      m3e.contains('background: videoM3eSideRailBackdropColor(s.context)'),
      isTrue,
      reason: 'M3E 侧栏按钮必须走 videoM3eSideRailBackdropColor（46% 中性暗圆底）',
    );
    expect(m3e.contains('selected:'), isFalse, reason: 'M3E 侧栏按钮保持低调，不切彩色选中态');
    expect(m3e.contains('tone:'), isFalse, reason: 'M3E 侧栏按钮保持低调，不上 tonal 彩色块');
  });

  test(
    'Cupertino sideRailButton 保持 VideoGlassSurface + _videoControlIconSize + 白前景',
    () {
      final String apple = skinSection(
        'final class _VideoAppleChromeSkin',
        'Widget sideRailButton(',
      );
      expect(
        apple.contains('VideoGlassSurface('),
        isTrue,
        reason: 'Cupertino 侧栏按钮应保持 VideoGlassSurface 玻璃圆钮',
      );
      expect(
        apple.contains('iconSize: s._videoControlIconSize'),
        isTrue,
        reason: 'Cupertino 侧栏按钮必须显式传 iconSize: s._videoControlIconSize（吃缩放）',
      );
      expect(
        apple.contains('color: videoChromeNeutralForeground'),
        isTrue,
        reason: 'Cupertino 侧栏按钮图标应恒用 videoChromeNeutralForeground',
      );
      expect(
        apple.contains('Colors.black.withValues(alpha: 0.42)'),
        isFalse,
        reason: 'rail 不应再硬编码黑色背景（TODO-388）',
      );
      expect(
        apple.contains('color: Colors.white'),
        isFalse,
        reason: 'rail 不应再硬编码白色图标（TODO-388）',
      );
    },
  );
}
