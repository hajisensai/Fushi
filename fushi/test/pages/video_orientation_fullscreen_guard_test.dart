import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart' show compactCode;
import 'video_fushi_page_source_corpus.dart';

/// 源码守卫 (TODO-149 / BUG-221): 删除视频竖屏模式 + 双击暂停 + 返回手势直接退出。
///
/// 三个子问题同一病根: media_kit 全屏退出回调泄漏, 移动端弹回竖屏。
/// 子1: 自定义 _enterVideoNativeFullscreen / _exitVideoNativeFullscreen 替换 media_kit
///      默认回调 -- 移动端按方向策略锁 (拍板台 P9AS-fvjJh 起竖屏播放回归, 默认仍横屏,
///      方向集唯一出口 videoDeviceOrientationsFor) + 沉浸隐栏, 永不空列表; 桌面转调
///      media_kit 默认 (保留 全屏=OS窗口真全屏, 桌面不碰设备方向)。窗口侧 Video 与
///      自建全屏路由 Video 都接这俩回调。
/// 子2: _handleVideoPointerUp 双击按平台分流 -- 移动端双击 = playOrPause, 桌面保留全屏。
/// 子3: 移动端 _toggleVideoFullscreen no-op + 隐藏全屏按钮 -> 移动端永不进全屏路由
///      _pushNeutralizedVideoFullscreen -> 返回只命中页面 PopScope 一次退出。
///
/// 用静态扫描守卫: media_kit 跑不了 headless, 屏幕方向/系统栏/全屏路由/双击手势/系统返回
/// 手势都无法在 widget 测试里真实驱动 (与 _lockLandscapeForVideo/_restoreOrientationOnExit
/// /沉浸锁同范式)。
void main() {
  late String src;

  setUpAll(() {
    // TODO-590 batch11：桌面主题的 `toggleFullscreenOnDoublePress: false` 随
    // 两套 controls 主题搬到 controls_theme.part.dart，故改读合并语料。
    // batch15：fullscreen 域（_toggleVideoFullscreen / _enterVideoNativeFullscreen /
    // _exitVideoNativeFullscreen / _buildFullscreenButton 等）已搬到
    // fullscreen.part.dart，仍在合并语料内（part 段）；_handleVideoPointerUp /
    // _handleBackOrExit 仍在主壳（语料最前段）。methodBody 大括号配对与字符串断言
    // 用方法签名定位，均不受搬迁影响。
    src = readVideoFushiSource();
  });

  /// 取一个方法体 (含起始签名行到匹配的收尾大括号), 用大括号配对避免误截嵌套闭包。
  String methodBody(String source, String signature) {
    final int start = source.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: '找不到方法签名: $signature');
    // 所有传入签名都以末尾 ' {' 结尾, 函数体起始 { 即签名最后一个字符,
    // 不能用 indexOf('{') -- 会误命中命名参数列表的 { (如 {required bool desktop})。
    final int braceStart = start + signature.length - 1;
    int depth = 0;
    for (int i = braceStart; i < source.length; i++) {
      final String ch = source[i];
      if (ch == '{') depth++;
      if (ch == '}') {
        depth--;
        if (depth == 0) return source.substring(start, i + 1);
      }
    }
    fail('方法体大括号未闭合: $signature');
  }

  group('子1: 全屏方向回调-移动端永不放开方向, 桌面保留原生全屏', () {
    test('两个回调存在且替换 media_kit 默认 (窗口侧+全屏路由 Video 都接)', () {
      expect(
        src.contains('Future<void> _enterVideoNativeFullscreen() async {'),
        isTrue,
        reason: '缺 _enterVideoNativeFullscreen',
      );
      expect(
        src.contains('Future<void> _exitVideoNativeFullscreen() async {'),
        isTrue,
        reason: '缺 _exitVideoNativeFullscreen',
      );
      expect(
        src.contains('onEnterFullscreen: _enterVideoNativeFullscreen,'),
        isTrue,
        reason: '窗口侧 Video 未接 _enterVideoNativeFullscreen',
      );
      expect(
        src.contains('onExitFullscreen: _exitVideoNativeFullscreen,'),
        isTrue,
        reason: '窗口侧 Video 未接 _exitVideoNativeFullscreen',
      );
      expect(
        src.contains('onEnterFullscreen: enterNativeFullscreen,'),
        isTrue,
        reason: '全屏路由 Video 未接 enterNativeFullscreen',
      );
      expect(
        src.contains('onExitFullscreen: exitNativeFullscreen,'),
        isTrue,
        reason: '全屏路由 Video 未接 exitNativeFullscreen',
      );
      expect(
        src.contains(
          'final Future<void> Function() enterNativeFullscreen =\n'
          '        stateValue.widget.onEnterFullscreen;',
        ),
        isTrue,
        reason: '全屏路由回调必须来自窗口侧 widget.onEnterFullscreen (同一套)',
      );
    });

    test('移动端进/退全屏按方向策略锁, 永不空列表', () {
      for (final String sig in <String>[
        'Future<void> _enterVideoNativeFullscreen() async {',
        'Future<void> _exitVideoNativeFullscreen() async {',
      ]) {
        final String body = methodBody(src, sig);
        final int immersion = body.indexOf('await _applyVideoImmersiveMode();');
        const String ownershipGuard =
            'if (!VideoDisplayClaim.owns(this)) return;';
        expect(immersion, greaterThanOrEqualTo(0));
        expect(body.indexOf(ownershipGuard), lessThan(immersion));
        expect(
          body.lastIndexOf(ownershipGuard),
          greaterThan(immersion),
          reason: '已退页的全屏回调不得在 await 后重新锁方向',
        );
        expect(
          body.contains('setPreferredOrientations(<DeviceOrientation>[])'),
          isFalse,
          reason: '$sig 不得用空列表放开全部方向 (病根: 退全屏弹回竖屏)',
        );
        // 拍板台 P9AS-fvjJh 起竖屏播放回归（默认仍横屏），方向集不再写死在回调里，
        // 而是与进页同一出口取方向策略——回调不得自己另写一份方向集。
        expect(
          body.contains('videoDeviceOrientationsFor(_videoOrientationLock)'),
          isTrue,
          reason: '$sig 移动端分支必须取同一份方向策略 (与进页一致)',
        );
        expect(
          body.contains('DeviceOrientation.landscapeLeft') ||
              body.contains('DeviceOrientation.portraitUp'),
          isFalse,
          reason: '$sig 不得另写一份方向集',
        );
        expect(
          body.contains('DeviceOrientation.portraitDown'),
          isFalse,
          reason: '$sig 不得允许倒置竖屏',
        );
      }
    });

    test('桌面分支转调 media_kit 默认回调 (保留全屏=OS窗口真全屏, 不破坏桌面)', () {
      final String enterBody = methodBody(
        src,
        'Future<void> _enterVideoNativeFullscreen() async {',
      );
      final String exitBody = methodBody(
        src,
        'Future<void> _exitVideoNativeFullscreen() async {',
      );
      expect(
        enterBody.contains('!isMobilePlatform') &&
            enterBody.contains('defaultEnterNativeFullscreen()'),
        isTrue,
        reason: '进全屏桌面分支必须转调 defaultEnterNativeFullscreen (保留桌面真全屏)',
      );
      expect(
        enterBody.contains('FushiDesktopTitleBar.setContentFullscreen') &&
            enterBody.contains('owner: this') &&
            enterBody.contains('enabled: true'),
        isTrue,
        reason: 'Windows 进全屏前必须认领应用顶栏隐藏状态',
      );
      // BUG-973: 桌面退全屏分支在 `defaultExitNativeFullscreen()` 之后追加
      // `FushiDesktopTitleBar.reassertMacTrafficLights()`（AppKit 退全屏重建标题栏会
      // 复位交通灯 isHidden，按顶栏真值重申；钉序见
      // test/video/macos_video_trafficlight_hide_guard_test.dart）。分支不再是单行 return，但仍须在 !isMobilePlatform 下先转调
      // 默认退出回调（对称还原 OS 窗口），故守卫改为要求「桌面分支存在且调
      // defaultExitNativeFullscreen()」，而非钉死单行写法。
      expect(
        exitBody.contains('!isMobilePlatform') &&
            exitBody.contains('defaultExitNativeFullscreen()'),
        isTrue,
        reason: '退全屏桌面分支必须转调 defaultExitNativeFullscreen (对称还原OS窗口)',
      );
      expect(
        exitBody.contains('FushiDesktopTitleBar.reassertMacTrafficLights()'),
        isTrue,
        reason: '退全屏桌面分支必须按顶栏真值重申 macOS 红绿灯 (BUG-973)',
      );
      expect(
        enterBody.contains('if (!isMobilePlatform) return;'),
        isFalse,
        reason: '进全屏桌面分支不得 no-op (会丢桌面OS窗口真全屏)',
      );
      expect(
        exitBody.contains('if (!isMobilePlatform) return;'),
        isFalse,
        reason: '退全屏桌面分支不得 no-op',
      );
    });

    test('整个回调链不含真实的空列表 setPreferredOrientations (全文件守卫)', () {
      expect(
        src.contains('setPreferredOrientations(<DeviceOrientation>[])'),
        isFalse,
        reason: '视频页任何 setPreferredOrientations 都不得用空列表 (放开倒置/竖屏)',
      );
    });
  });

  group('子2: 双击按平台分流-移动端 playOrPause, 桌面全屏', () {
    test('移动端 / 桌面触屏双击接 playOrPause, 桌面鼠标保留全屏 toggle', () {
      // 判据收进 resolveVideoDoubleTapCenterAction（纯函数测试覆盖），页面只派发。
      final String body = methodBody(
        src,
        'void _handleVideoPointerUp(PointerUpEvent event) {',
      );
      expect(body.contains('resolveVideoDoubleTapCenterAction('), isTrue);
      expect(body.contains('desktopControls: _isDesktopVideoControls'), isTrue);
      final int fullscreenCase = body.indexOf(
        'case VideoDoubleTapCenterAction.toggleFullscreen:',
      );
      final int playbackCase = body.indexOf(
        'case VideoDoubleTapCenterAction.togglePlayback:',
      );
      expect(fullscreenCase, greaterThanOrEqualTo(0));
      expect(playbackCase, greaterThan(fullscreenCase));
      final int toggleIdx = body.indexOf(
        '_toggleVideoFullscreen(controlsContext)',
        fullscreenCase,
      );
      expect(toggleIdx, greaterThan(fullscreenCase));
      expect(
        toggleIdx,
        lessThan(playbackCase),
        reason: '_toggleVideoFullscreen 必须在全屏分支内',
      );
      expect(
        body.indexOf(
          'unawaited(_controller?.playOrPause() ?? Future<void>.value());',
          playbackCase,
        ),
        greaterThan(playbackCase),
        reason: '移动端双击必须 = playOrPause (不再进 media_kit 全屏路由弹回竖屏)',
      );
    });

    test('media_kit 桌面主题禁用内置双击全屏 (toggleFullscreenOnDoublePress:false)', () {
      expect(
        src.contains('toggleFullscreenOnDoublePress: false'),
        isTrue,
        reason: '桌面主题必须禁用 media_kit 内置双击全屏 (避免与 app 双击重复触发)',
      );
    });
  });

  group('子3: 移动端永不进全屏路由 - 系统返回只一段退出', () {
    test('_toggleVideoFullscreen 移动端 no-op (杜绝所有入口推进全屏路由)', () {
      // PR #1596 起该方法是 async（小窗里切全屏要先 await 退小窗），早返回写作裸 return。
      final String body = methodBody(
        src,
        'Future<void> _toggleVideoFullscreen(BuildContext context) async {',
      );
      expect(
        body.contains('if (isMobilePlatform) return;'),
        isTrue,
        reason: '移动端 _toggleVideoFullscreen 必须 no-op (否则全屏路由进栈 两段式返回)',
      );
      // 切全屏按画面来源分流（BUG-5839）：本机播放器驱动推 / 退全屏路由
      // （_pushNeutralizedVideoFullscreen），网页档走窗口全屏。移动端闸门必须排在
      // 交给驱动之前，任一来源都进不了全屏路由。
      final int gate = body.indexOf('if (isMobilePlatform) return;');
      final int push = body.indexOf('_driver.toggleFullscreen(context)');
      expect(gate, greaterThanOrEqualTo(0));
      expect(push, greaterThan(gate), reason: '移动端早返回必须排在进全屏路由之前');
      expect(
        compactCode(src),
        contains(
          'Future<void>toggleFullscreen(BuildContextcontext)=>isFullscreen(context)'
          '?_state._exitVideoFullscreen(context)'
          ':_state._pushNeutralizedVideoFullscreen(context);',
        ),
        reason: '本机播放器驱动切全屏 = 推 / 退全屏路由（唯一推路由处在移动端闸门之后）',
      );
    });

    test('移动端隐藏全屏按钮 (底栏无全屏入口, 永不进全屏路由)', () {
      final String body = methodBody(
        src,
        'Widget _buildFullscreenButton({required bool desktop}) {',
      );
      expect(
        body.contains('if (isMobilePlatform) return const SizedBox.shrink();'),
        isTrue,
        reason: '移动端全屏按钮必须隐藏 (与双击不进全屏/_toggleVideoFullscreen no-op 一致)',
      );
    });

    test('系统返回/Esc 退出经 _handleBackOrExit, 不依赖先退全屏', () {
      expect(
        src.contains('Future<void> _handleBackOrExit() async {'),
        isTrue,
        reason: '缺统一返回收口 _handleBackOrExit',
      );
      final String body = methodBody(
        src,
        'Future<void> _handleBackOrExit() async {',
      );
      // BUG-2119 起 pop 经 exitAfterPersist 的 `exit: nav.pop` 无条件执行；退出动作抽成了
      // _exitVideoPage，锚点跟着改；语义不变：直接退页，无全屏路由中间态。
      expect(
        body.contains('_exitVideoPage();'),
        isTrue,
        reason: '_handleBackOrExit 应直接退页 (无全屏路由中间态)',
      );
      final String exit = methodBody(src, 'void _exitVideoPage() {');
      expect(exit.contains('exit: nav.pop'), isTrue);
      expect(exit.contains('_pushNeutralizedVideoFullscreen'), isFalse);
      expect(
        body.contains('_pushNeutralizedVideoFullscreen'),
        isFalse,
        reason: '返回收口不得反向进全屏路由',
      );
    });
  });
}
