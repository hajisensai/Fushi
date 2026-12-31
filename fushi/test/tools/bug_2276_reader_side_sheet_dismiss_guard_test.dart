import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';

import '../flutter_test_config.dart' as app_defaults;
import '../helpers/source_guard.dart';
import '../helpers/reader_engine_sources.dart';
import '../helpers/reader_js_event_source.dart';

/// BUG-2276 守卫：阅读设置 / 导航抽屉开着时，点正文必须把抽屉关掉。
///
/// 根因是 BUG-1692 那套 macOS 平台视图命中模型的**另一面**：engine 只把「平台视图
/// 之后**画了东西**的 Flutter 图层」的 `paint_region` 写进
/// `FlutterMutatorView._hitTestIgnoreRegion`，落在忽略区里的鼠标事件才会被 Flutter
/// 截住。而 [showReaderSideSheet] 用的是 `barrierColor: Colors.transparent`
/// （ッツ 形态不给正文压暗），透明遮罩一个像素都不画 ⇒ 在 macOS 上等于不存在 ⇒
/// 点正文的鼠标事件直穿到 WKWebView，`barrierDismissible: true` 永远等不到那次
/// 点击，抽屉关不掉。
///
/// 修法不是给遮罩硬塞一层几乎不可见的颜色（那是拿观感换命中，还得赌 engine 的
/// cull rect 细节），而是接住 WebView **已经收到**的那次点击：正文 tap 桥在
/// 「抽屉正压着正文」时先关抽屉并吞掉该次点击。其它平台遮罩照常吃点击、JS 侧根本
/// 不会上报 tap，判据恒假、行为零变化。
Future<void> main() => app_defaults.testExecutable(_tests);

void _tests() {
  group('BUG-2276 readerWebViewPointerClosesSideSheet 判据', () {
    test('抽屉开着且阅读器不是顶层路由 → 这次点击用来关抽屉', () {
      expect(
        readerWebViewPointerClosesSideSheet(
          sideSheetOpen: true,
          readerRouteIsCurrent: false,
        ),
        isTrue,
      );
    });

    test('没开抽屉 → 正常正文点击（翻页 / 查词 / 收放控制栏）', () {
      expect(
        readerWebViewPointerClosesSideSheet(
          sideSheetOpen: false,
          readerRouteIsCurrent: false,
        ),
        isFalse,
        reason:
            '压在正文上的是别的路由（图片查看器 / 制卡对话框…）时不得借道关它——'
            '那些遮罩有实色，macOS 上照常吃点击，根本不会走到这里',
      );
    });

    test('抽屉标志还没复位但阅读器已回到顶层 → 不吞点击', () {
      expect(
        readerWebViewPointerClosesSideSheet(
          sideSheetOpen: true,
          readerRouteIsCurrent: true,
        ),
        isFalse,
        reason: '关闭动画尾巴上误吞一次正文点击 = 用户「关掉面板后第一下点击没反应」',
      );
    });
  });

  group('BUG-2276 源码守卫：正文 tap 桥接入点', () {
    test('sideSheetOpen 只在 showReaderSideSheet 两侧翻，且 finally 复位', () {
      final File f = File(
        'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      );
      final File c = File(
        'lib/src/pages/implementations/reader_fushi/controllers/'
        'reader_panel_controller.dart',
      );
      expect(f.existsSync(), isTrue, reason: 'chrome part 被移动了，守卫需同步更新');
      expect(c.existsSync(), isTrue, reason: '面板 controller 被移动了，守卫需同步更新');
      // 两个呈现调用都在 whileSideSheet 的闭包里（置旗 / 复位只在 controller）。
      final String present = maskCommentsAndStrings(
        methodBody(f.readAsStringSync(), 'Future<void> _presentSideSheet('),
      );
      final int wrapped = present.indexOf(
        'await _panel.whileSideSheet(() async {',
      );
      expect(wrapped, greaterThanOrEqualTo(0));
      for (final String call in <String>[
        'await showReaderSettingsSideDialog<void>(',
        'await showReaderSideSheet<void>(',
      ]) {
        expect(present.indexOf(call), greaterThan(wrapped), reason: call);
      }
      expect(
        RegExp(r'_sideSheetOpen\s*=').allMatches(f.readAsStringSync()),
        isEmpty,
        reason: '旗只许 controller 写，页面不得再有第二个写者',
      );
      final String src = maskCommentsAndStrings(
        methodBody(c.readAsStringSync(), 'Future<void> whileSideSheet('),
      );
      final int opened = src.indexOf('_sideSheetOpen = true');
      final int guarded = src.indexOf('try {');
      final int finallyAt = src.indexOf('} finally {');
      final int reset = src.indexOf('_sideSheetOpen = false');
      final int call = src.indexOf('await present();');
      expect(
        opened,
        greaterThanOrEqualTo(0),
        reason: '旗没在抽屉打开前置位 ⇒ macOS 上点正文仍然关不掉抽屉（BUG-2276 回归）',
      );
      expect(guarded, greaterThan(opened));
      expect(call, greaterThan(guarded), reason: '呈现必须在置旗后的 try 内');
      expect(call, lessThan(finallyAt), reason: '呈现必须受 finally 复位保护');
      expect(
        reset,
        greaterThan(finallyAt),
        reason:
            '复位不在 finally 里 ⇒ 抽屉内抛异常后旗永久顶着 ⇒ 此后每一次正文点击都被'
            '当成「关遮罩」吞掉，正文彻底点不动',
      );
    });

    // 反馈 C9wcnKaPq_ 删掉了合成书左键跳句桥 onCueTap（左键只查词），故不再列它。
    test('正文 tap 桥都必须先过 _closeSideSheetForWebViewPointer', () {
      final String src = readReaderSources(
        dart: const <String>[
          'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        ],
        engine: const <String>['install', 'wheel_paged'],
      );

      // 事件类 → 正文 router 里该事件的落地处（case 分支连同它委托的 `_onXxx`）
      // 必须出现的门控调用。
      const List<String> bridges = <String>[
        'ReaderTap', // 正文点击（命中文字 / 唤出控制栏）
        'ReaderTapEmpty', // 正文空白
        'ReaderVnBlankTap', // VN 模式空白
        'ReaderSpreadTapEmpty', // 双页 spread 空白
        'ReaderImageTap', // 插图（spread / 图片章几乎整屏都是它）
      ];
      for (final String bridge in bridges) {
        final String body = readerJsEventCaseBody(src, bridge);
        expect(
          body.contains('_closeSideSheetForWebViewPointer()'),
          isTrue,
          reason:
              '$bridge 少了门控 ⇒ macOS 上抽屉开着时点正文会照常翻页 / 查词 / 跳播，'
              '抽屉却纹丝不动（BUG-2276）',
        );
      }
    });

    // 2026-10-04 歌词覆盖层有自己的 WebView（lyrics.part.dart），它的空白点击与
    // 点行跳句同样要先过抽屉门控。
    test('歌词覆盖层 WebView 的空白 / 跳句桥都先过 _closeSideSheetForWebViewPointer', () {
      final String src = File(
        'lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
      ).readAsStringSync();
      final int consumed = src.indexOf('bool _lyricsTapEmptyConsumed() {');
      expect(consumed, greaterThan(-1));
      expect(
        src.substring(consumed, consumed + 400),
        contains('_closeSideSheetForWebViewPointer()'),
      );
      for (final String event in <String>['ReaderTapEmpty', 'LyricsTapEmpty']) {
        expect(
          readerJsEventCaseBody(src, event),
          contains('_lyricsTapEmptyConsumed()'),
          reason: event,
        );
      }
      final int cueTap = src.indexOf('case LyricsCueTap():');
      expect(cueTap, greaterThan(-1));
      expect(
        src.substring(cueTap, cueTap + 700),
        contains('_closeSideSheetForWebViewPointer()'),
      );
    });

    test('门控用 maybePop —— 不得绕过阅读器 PopScope 直接 pop', () {
      final String src = File(
        'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      ).readAsStringSync();
      final int at = src.indexOf('bool _closeSideSheetForWebViewPointer() {');
      expect(at, greaterThan(-1), reason: '门控方法改名了，守卫需同步更新');
      final String body = src.substring(at, at + 700);
      expect(
        body.contains('maybePop()'),
        isTrue,
        reason: '直接 Navigator.pop() 会绕过 PopScope 回调链（BUG-782 同族）',
      );
    });
  });
}
