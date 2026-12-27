import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 视频渲染三修复的源码守卫（media_kit 驱动的 VideoFushiPage 无法 headless 行为测试，
/// 故锁定关键配线）：
///  1. 「视频没画面」——所有打开视频页的入口都经 [VideoFushiPage.neutralized] 在路由层
///     用 FushiAppUiScaleNeutralizer 中和全局缩放，使 media_kit Texture 按原生密度渲染。
///  2. 「退视频红屏」——根 Overlay 浮层 builder 用自身 overlayContext + !mounted 守卫，
///     销毁期先摘 entry 再清栈，杜绝用失效 State context 重建浮层抛异常。
/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

void main() {
  const String videoPage =
      'lib/src/pages/implementations/video_fushi_page.dart';

  test('视频页打开入口统一经 neutralized 中和缩放（视频没画面）', () {
    final String src = File(videoPage).readAsStringSync();
    // 工厂存在，且确实用 FushiAppUiScaleNeutralizer 包裹整页。
    expect(src, contains('static Widget neutralized('));
    expect(
      _flat(src),
      contains(_flat('FushiAppUiScaleNeutralizer(child: VideoFushiPage(')),
      reason: 'neutralized() 必须在路由层用中和器包裹整页',
    );

    // 三个 push 点都走 .neutralized，没有任何一处裸用 VideoFushiPage( 构造（避免漏包）。
    const List<String> pushSites = <String>[
      'lib/app_main.dart',
      'lib/src/pages/implementations/home_video_page.dart',
    ];
    for (final String path in pushSites) {
      final String s = File(path).readAsStringSync();
      expect(
        s,
        contains('VideoFushiPage.neutralized('),
        reason: '$path 必须经 VideoFushiPage.neutralized 打开视频页',
      );
      // 这里必须 allowNamedConstructor: false —— 契约是「只禁裸构造，命名构造器
      // （.neutralized / .remote / .neutralizedRemote）才是唯一合法入口」。默认
      // 吃命名构造器的匹配会把上一行正向要求的写法判成违规。
      // 换匹配器的收益是补上前边界：将来出现任何 `_XxxVideoFushiPage(` 这类以该名
      // 结尾的更长标识符时不会假红。
      expect(
        containsIdentifierCall(
          s,
          'VideoFushiPage',
          allowNamedConstructor: false,
        ),
        isFalse,
        reason: '$path 不得裸用 VideoFushiPage( 构造（会漏掉缩放中和→无画面）',
      );
    }
    // 书架不再打开视频页（视频归「视频」tab 独占，书架视频分区已删），故此处不再
    // 校验书架语料的 VideoFushiPage.neutralized 接线。
  });

  test('根 Overlay 浮层 builder 用自身 context + mounted 守卫（退视频红屏）', () {
    final String src = File(videoPage).readAsStringSync();

    // builder 顶部有 mounted 守卫：State 失效就不渲染浮层。
    expect(
      src,
      contains('Widget _buildPopupOverlay(BuildContext overlayContext) {\n'),
    );
    // BUG-121 强化：仅 !mounted 不够——deactivate（未 unmount）期 mounted 仍为 true，
    // 但同帧 layout 阶段 LayoutBuilder 重建仍会做失效祖先查找。守卫并入 _overlayInert。
    expect(
      src,
      contains(
        'if (!mounted || _overlayInert) return const SizedBox.shrink();',
      ),
      reason: 'State 失效/销毁期根 Overlay 重建浮层不得触碰失效 context/appModel',
    );
    // Theme 读 entry 自身的 overlayContext，而非更短命的 State context。
    expect(src, contains('Theme.of(overlayContext)'));

    // dispose：先摘/释放根 Overlay entry，再 clear 栈（entry 摘掉就不会被重建）。
    final int entryRemoveIdx = src.indexOf('_popupOverlayEntry = null;');
    final int clearIdx = src.indexOf('_popup.clear();');
    expect(entryRemoveIdx, greaterThanOrEqualTo(0));
    expect(
      clearIdx,
      greaterThan(entryRemoveIdx),
      reason: 'dispose 必须先摘除根 Overlay entry，再 clear 浮层栈',
    );
  });
}
