import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫（TODO-388 / TODO-604 / M3E 46% 暗圆底）：屏幕左 / 右浮动 rail 按钮吃
/// 「界面大小」+「固定亮前景」，并按设计系统走 [_VideoChromeSkin.sideRailButton]。
///
/// - M3E 浮动工具栏撤掉整屏黑幕后，裸白图标在纯白画面下会隐身；改为低调的 46%
///   中性半透明暗圆底（[videoM3eSideRailBackdropColor]）+ 固定纯白字形，不切彩色选中态。
///   **这改掉了 TODO-635「去掉圆底、只留裸图标」的旧决定**，依据是 2026-12-31 的拍板卡
///   pr6060（选 a：加半透明暗圆底，但按钮不缩小，上锁后同一列等大）；
/// - 尺寸只有 [VideoM3eSideRailButton] 一个来源，字形走 [_videoControlIconSize]，不跟
///   控制条密度档缩小；解锁钮走同一个出口；
/// - Cupertino（Apple）保留 [VideoGlassSurface] 透明液态玻璃圆钮 + [_videoControlIconSize]
///   + 固定白字形。
void main() {
  late DartSource ast;
  setUpAll(() {
    ast = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
  });

  test('_buildVideoSideRailFor 经 _chromeSkin.sideRailButton 分派两套设计系统', () {
    final String body = ast.declarationCode('_buildVideoSideRailFor');
    expect(
      body.contains('_chromeSkin.sideRailButton('),
      isTrue,
      reason: 'rail 按钮应走 _chromeSkin.sideRailButton，避免在页面里按设计系统分支',
    );
    expect(
      body.contains('cs.surface.withValues(alpha: 0.55)'),
      isFalse,
      reason: 'rail 的圆底只有 46% 中性黑一种，不得退回旧的 surface@0.55 主题色圆底',
    );
    expect(
      body.contains('shape: const CircleBorder()'),
      isFalse,
      reason: 'rail 不应再用 CircleBorder 圆形背景容器',
    );
  });

  test('解锁钮与侧栏别的按钮同一个出口（同列等大）', () {
    final String lock = ast.declarationCode('_buildLockToggleButton');
    expect(lock.contains('_chromeSkin.sideRailButton('), isTrue);
    expect(lock.contains('prominent: true'), isTrue);
    expect(
      lock.contains('iconSize:'),
      isFalse,
      reason: '解锁钮不得自带尺寸，否则上锁后同一列大小不一',
    );
  });

  test('M3E sideRailButton 走 VideoM3eSideRailButton + 顶 / 底栏同源字形尺寸', () {
    final String m3e = ast.declarationCode(
      'sideRailButton',
      owner: '_VideoM3eChromeSkin',
    );
    expect(m3e.contains('VideoM3eSideRailButton('), isTrue);
    expect(
      m3e.contains('iconSize: s._videoControlIconSize'),
      isTrue,
      reason: '字形与顶 / 底栏同源、吃界面缩放，不得缩小',
    );
    expect(
      m3e.contains('s._m3eButtonExtent'),
      isFalse,
      reason: '侧栏单钮用拇指点，不跟控制条按钮的 40 与密度档缩小',
    );
    expect(m3e.contains('selected:'), isFalse, reason: 'M3E 侧栏按钮保持低调，不切彩色选中态');
    expect(m3e.contains('tone:'), isFalse, reason: 'M3E 侧栏按钮保持低调，不上 tonal 彩色块');
  });

  test(
    'Cupertino sideRailButton 保持 VideoGlassSurface + _videoControlIconSize + 白前景',
    () {
      final String apple = ast.declarationCode(
        'sideRailButton',
        owner: '_VideoAppleChromeSkin',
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
