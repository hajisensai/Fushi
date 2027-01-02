import 'dart:io';
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_host_hover_lookup.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../pages/reader_fushi_page_source_corpus.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-2508：macOS 阅读器 Shift 悬停查词无反应。
///
/// 阅读器悬停查词此前只有 WebView 文档内的 JS `mousemove` 一条腿；WebKit 只在
/// AppKit 命中测试判定 WKWebView 为最顶视图时才把 mouseMoved 交给页面，而 Flutter
/// macOS 嵌入层把平台视图之上的任何 Flutter 绘制都写进 `_hitTestIgnoreRegion`
/// （BUG-1692 同机制）——那条腿在 macOS 上收不到事件。修复给宿主（Flutter）补一条腿，
/// 两条腿按 `hostOwnsWebViewHoverLookup`（只有 macOS）互斥；Windows / Android / iOS / Linux 维持 JS 腿。
///
/// 第一组是宿主腿门控/节流的纯行为测试；第二组是接线守卫：reader 页含真实
/// `InAppWebView` 平台视图，无法在 widget 测试里驱动 hover / keydown 到 JS，故按
/// 源扫描钉住（与 BUG-880 视频页守卫同范式）。
void main() {
  group('ReaderHostHoverLookupGate', () {
    test('门关着（无 Shift 且未开悬停即查词）不触发并复位锚点', () {
      final ReaderHostHoverLookupGate gate = ReaderHostHoverLookupGate();
      expect(
        gate.shouldLookup(
          const Offset(100, 100),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
      );
      // 松开 Shift：不触发，且锚点复位——再按住 Shift 回到同一点也要立即触发。
      expect(
        gate.shouldLookup(
          const Offset(100, 100),
          shiftPressed: false,
          hoverAutoLookup: false,
        ),
        isFalse,
      );
      expect(
        gate.shouldLookup(
          const Offset(100, 100),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
        reason: '未触发分支必须复位锚点，否则重新按 Shift 进入时被 8px 阈值吃掉',
      );
    });

    test('「悬停即查词」开着时不要求 Shift', () {
      final ReaderHostHoverLookupGate gate = ReaderHostHoverLookupGate();
      expect(
        gate.shouldLookup(
          const Offset(10, 10),
          shiftPressed: false,
          hoverAutoLookup: true,
        ),
        isTrue,
      );
    });

    test('8px 内的移动不重复触发，越过阈值才再查（与 JS 腿 dx²+dy²<64 同阈值）', () {
      final ReaderHostHoverLookupGate gate = ReaderHostHoverLookupGate();
      expect(
        gate.shouldLookup(
          const Offset(100, 100),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
      );
      // 7.9px 斜移：dx²+dy² < 64。
      expect(
        gate.shouldLookup(
          const Offset(105, 105),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isFalse,
      );
      // 锚点没动，累计到 8px 即触发。
      expect(
        gate.shouldLookup(
          const Offset(108, 100),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
      );
      expect(ReaderHostHoverLookupGate.thresholdPx, 8);
    });

    test('markLookedUp 把锚点钉到 Shift 按下处，紧随的抖动不再查', () {
      final ReaderHostHoverLookupGate gate = ReaderHostHoverLookupGate();
      gate.markLookedUp(const Offset(50, 50));
      expect(
        gate.shouldLookup(
          const Offset(53, 51),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isFalse,
      );
      gate.reset();
      expect(
        gate.shouldLookup(
          const Offset(53, 51),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
      );
    });

    test('盒内判定：负坐标与超出尺寸都算盒外', () {
      const Size box = Size(200, 100);
      expect(readerHostHoverPointInside(const Offset(0, 0), box), isTrue);
      expect(
        readerHostHoverPointInside(const Offset(199.9, 99.9), box),
        isTrue,
      );
      expect(readerHostHoverPointInside(const Offset(-1, 10), box), isFalse);
      expect(readerHostHoverPointInside(const Offset(10, -1), box), isFalse);
      expect(readerHostHoverPointInside(const Offset(200, 10), box), isFalse);
      expect(readerHostHoverPointInside(const Offset(10, 100), box), isFalse);
    });
  });

  group('ReaderEngineConfig.hostHoverLookup', () {
    test('默认 false（JS 腿维持），序列化进 JS 配置', () {
      const ReaderEngineConfig config = ReaderEngineConfig(
        navigationGeneration: 1,
        viewMode: ReaderViewMode.paginated,
        vnClickAdvance: false,
        scanNonJapaneseText: false,
        hoverAutoLookup: false,
        highlightOnTap: true,
        showChrome: true,
        debugLogging: false,
        swipeDistThreshold: 44,
        swipeFastDistThreshold: 22,
        swipeFastVelocity: 300,
        wheelGestureQuietMs: 450,
        continuousTurnPullPx: 20,
        continuousTurnPinMidGesture: false,
        furiganaMode: 'toggle',
        caretColor: 'rgba(0,0,0,0.5)',
        caretInsetTop: 0,
        caretInsetBottom: 0,
        initialProgress: 0,
        initialCharOffset: -1,
        initialCharOffsetEnd: -1,
        initialFragment: null,
        layout: ReaderLayoutGeometry(
          chromeTopInset: 0,
          chromeBottomInset: 0,
          pageWidth: 800,
          pageHeight: 600,
          marginTop: 0,
          marginBottom: 0,
          marginLeft: 0,
          marginRight: 0,
        ),
        blurImages: false,
        revealedKeys: <String>[],
        perfTraceEnabled: false,
        vnRevealSpeed: 0,
        vnScreenMode: 'block',
        vnSentencesPerScreen: 1,
        vnPreserveDialogue: false,
        vnMergeCrossScreenSentenceAudioCues: false,
        sentenceAudioCuesJson: null,
      );
      expect(config.hostHoverLookup, isFalse);
      expect(config.toJson()['hostHoverLookup'], isFalse);
      expect(config.hoverKeyName, 'Shift');
      expect(config.toJson()['hoverKeyName'], 'Shift');
    });
  });

  group('BUG-2508 接线守卫', () {
    final String src = readReaderPageSource();
    final String js = readReaderSources(
      dart: const <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      ],
      engine: const <String>['install', 'wheel_paged', 'selection'],
    ).replaceAll('\r\n', '\n');
    final String lyrics = File(
      'lib/src/media/audiobook/lyrics_mode_html.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('只在宿主腿平台把正文 WebView 紧包 MouseRegion，且不改命中（opaque: false）', () {
      expect(
        RegExp(
          r'KeyedSubtree\(\s*key:\s*_webViewKey,\s*'
          r'child:\s*hostOwnsWebViewHoverLookup\s*\?\s*MouseRegion\('
          r'[\s\S]{0,200}?opaque:\s*false[\s\S]{0,200}?'
          r'onEnter:\s*_handleWebViewHostHoverEnter[\s\S]{0,120}?'
          r'onHover:\s*_handleWebViewHostHover[\s\S]{0,120}?'
          r'onExit:\s*_handleWebViewHostHoverExit[\s\S]{0,120}?'
          r'child:\s*PageBodySurface\(child:\s*webView\),\s*'
          r'\)\s*:\s*WebViewHoverPresence\(\s*tracker:\s*_bodyHover,\s*'
          r'child:\s*PageBodySurface\(child:\s*webView\),\s*\),',
        ).hasMatch(src),
        isTrue,
        reason:
            '宿主腿必须挂在 WebView 自己的盒上（localPosition == CSS 视口坐标），'
            'opaque:false 不得改变弹窗 barrier / chrome 的命中；非宿主腿平台'
            '（Windows / Android / iOS / Linux）查词仍归 JS 腿，宿主只经 '
            'WebViewHoverPresence 报「鼠标在不在这块 WebView 上」',
      );
    });

    test('宿主腿平台判据只有 macOS，不借 !hostOwnsWebViewPointerInput 反推', () {
      final String bridge = File(
        'lib/src/focus/webview_key_bridge.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        bridge.contains(
          'bool get hostOwnsWebViewHoverLookup => isMacOSPlatform;',
        ),
        isTrue,
        reason:
            '根因（WKMouseTrackingObserver 命中测试门）只在 macOS 定性；'
            'Android（DeX / 外接鼠标）/ iOS / Linux 的 JS 腿此前能用，'
            '宿主 hover 在 hybrid composition 下未验证，不能顺带关掉它们唯一的一条腿',
      );
      for (final String file in <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        'lib/src/pages/implementations/reader_fushi_page.dart',
      ]) {
        expect(
          File(
            file,
          ).readAsStringSync().contains('!hostOwnsWebViewPointerInput'),
          isFalse,
          reason: '$file：悬停腿的分工不得用鼠标按下所有权的反面来推',
        );
      }
    });

    test('宿主腿与 JS 腿按 hostOwnsWebViewHoverLookup 互斥（一平台一条腿）', () {
      // Flutter 腿：只在宿主腿平台装配，装了就查词，方法体内不再有平台分支。
      expect(
        RegExp(
          r'void _handleWebViewHostHover\(PointerHoverEvent event\)[\s\S]*?'
          r'_selection\.noteHover\(local\);\s*'
          r'_hostHoverLookupAt\(\s*local,\s*hoverAutoLookup:',
        ).hasMatch(src),
        isTrue,
      );
      // JS 腿：宿主接管时文档内 mousemove 让路。
      expect(
        js.contains('hostHoverLookup: hostOwnsWebViewHoverLookup,'),
        isTrue,
        reason: '引擎配置必须把「宿主腿是否接管」下发给文档，判据与 MouseRegion 同一个',
      );
      expect(
        js.contains('window.__fushiHostHoverLookup = C.hostHoverLookup;'),
        isTrue,
      );
      expect(
        RegExp(
          r"document\.addEventListener\('mousemove', function\(e\) \{\s*"
          r'(?://[^\n]*\n\s*)*if \(window\.__fushiHostHoverLookup\) return;',
        ).hasMatch(js),
        isTrue,
        reason: '正文 mousemove 腿必须在入口按 __fushiHostHoverLookup 让路',
      );
      // 歌词页是独立文档：它装的是同一份页内悬停腿（selection.js 的
      // __fushiInstallHoverLookup，正文 install.js 也装它），让路判据随之同一份。
      expect(
        js.contains('window.__fushiInstallHoverLookup = function() {'),
        isTrue,
      );
      expect(js.contains('window.__fushiInstallHoverLookup();'), isTrue);
      expect(
        lyrics.contains('window.__fushiInstallHoverLookup();'),
        isTrue,
        reason: '歌词页的 mousemove 腿必须是正文同一份（同样按宿主腿让路）',
      );
      expect(
        lyrics.contains("document.addEventListener('mousemove'"),
        isFalse,
        reason: '歌词页不得另写一份悬停腿',
      );
      // 歌词页不经 setup 脚本：开关随 __hoverAutoLookup 一起 live 下发。
      expect(
        RegExp(
          r"'window\.__hoverAutoLookup = \$enabled;'\s*"
          r"'window\.__fushiHostHoverLookup = \$hostHover;'",
        ).hasMatch(src),
        isTrue,
      );
    });

    test('barrier 与正文两个 hover 入口共用同一把门控/节流；barrier 只认 Shift', () {
      // barrier 是五平台共用的（base_source_page 装，无平台门）：弹窗开着时鼠标要
      // 能挪进弹窗，路上不能因「悬停即查词」偏好换词——与改宿主腿之前的语义一致。
      expect(
        RegExp(
          r'void onDismissBarrierHover\(PointerHoverEvent event\)[\s\S]*?'
          r'_selection\.noteHover\(local\);[\s\S]*?'
          r'_hostHoverLookupAt\(local, hoverAutoLookup: false\);',
        ).hasMatch(src),
        isTrue,
        reason: 'dismiss barrier 入口恒 Shift-only，不读 hoverAutoLookup 偏好',
      );
      // 正文 MouseRegion 入口（只在 macOS 装配）才读偏好，语义与 JS 腿逐字对齐。
      expect(
        RegExp(
          r'void _handleWebViewHostHover\(PointerHoverEvent event\)[\s\S]*?'
          r'_selection\.noteHover\(local\);\s*_hostHoverLookupAt\(\s*local,\s*'
          r'hoverAutoLookup:\s*ReaderFushiSource\.instance\.hoverAutoLookup,\s*\);',
        ).hasMatch(src),
        isTrue,
        reason: '正文入口：Shift 或悬停即查词开着才触发',
      );
      expect(
        RegExp(
          r'void _hostHoverLookupAt\(\s*Offset local,\s*\{required bool hoverAutoLookup\}\s*\)'
          r'[\s\S]*?_selection\.shouldHostHoverLookup\([\s\S]*?'
          r'shiftPressed:\s*ReaderFushiSource\.instance\.hoverLookupModifier\s*'
          r'\.isPressed\(\)[\s\S]*?'
          r'hoverAutoLookup:\s*hoverAutoLookup[\s\S]*?'
          r'_selectTextAt\(local\.dx, local\.dy, fromHover: true\);',
        ).hasMatch(src),
        isTrue,
        reason: '两个入口共用一把门控/节流，且走 fromHover 路径',
      );
    });

    test('查词修饰键按下在最后指针位置直接查词（全平台统一，caret 扩选不受影响）', () {
      expect(
        RegExp(
          r'KeyEventResult _handleKeyEvent\(FocusNode node, KeyEvent event\) \{'
          r'[\s\S]{0,900}?hoverLookupModifier\.isPurePressEvent\([\s\S]*?event[\s\S]*?\)'
          r'[\s\S]*?focusedEditableText\(\) == null[\s\S]*?'
          r'_triggerShiftLookupAtLastPointer\(\);',
        ).hasMatch(src),
        isTrue,
        reason:
            '修饰键 keydown 必须在按键处理入口处按 hoverLookupModifier.isPurePressEvent 触发反查、'
            '不消费按键，且文本框聚焦时放行（打字不是查词）',
      );
      expect(
        RegExp(
          r'void _triggerShiftLookupAtLastPointer\(\) \{\s*'
          r'if \(_focusNavEnabled && _caretActive\) return;[\s\S]*?'
          r'final Offset\? local = _selection\.takeShiftLookupPoint\(\);[\s\S]*?'
          r'_selectTextAt\(local\.dx, local\.dy, fromHover: true\);[\s\S]*?'
          r'window\.__fushiTriggerHoverLookup\(\);',
        ).hasMatch(src),
        isTrue,
        reason:
            '全平台焦点在 Flutter 时都能静止反查：光标模式下必须早退保护 Shift+方向键扩选；'
            'macOS 与 barrier 接管时走宿主 _selection.takeShiftLookupPoint，其余平台走 '
            'window.__fushiTriggerHoverLookup() 共用页内状态机',
      );
      expect(
        RegExp(
          r'Offset\? takeShiftLookupPoint\(\) \{\s*'
          r'final Offset\? local = _lastHoverLocal;\s*'
          r'if \(local == null\) return null;\s*'
          r'if \(!_hoverGate\.shouldLookup\([\s\S]*?return null;\s*'
          r'\}\s*'
          r'return local;',
        ).hasMatch(src),
        isTrue,
        reason: '取出反查位置的同时按节流锚去重，同一位置重复按 / 连按不重复查',
      );
    });

    test('鼠标移动不得唤出悬浮 chrome：两条腿连同 JS 回传一起不在场', () {
      // 用户 2026-09-14 的裁决：悬浮控制栏只认点击。此前（2026-09-13 chrome 重做）
      // 鼠标在正文上一动就把栏顶出来，两条腿（Windows/macOS 的宿主 Listener、其余
      // 平台的页内 pointermove 回传）一起删掉。悬停**查词**的两条腿不受影响——它们
      // 是 mousemove + Shift 门控，与本守卫扫的符号无交集，删错了上面几条会先红。
      for (final String symbol in <String>[
        '_handleReaderPointerHover',
        '_handleJsHoverReveal',
        '_applyHoverReveal',
        'onPointerHoverReveal',
        'readerHoverRevealAction',
      ]) {
        expect(
          src.contains(symbol),
          isFalse,
          reason: '\$symbol 是鼠标移动唤出控制栏的残留，控制栏只能由点击开关',
        );
        expect(
          js.contains(symbol),
          isFalse,
          reason: '\$symbol 不得在页内脚本里复活成 JS 腿',
        );
      }
      expect(
        src.contains('onPointerHover:'),
        isFalse,
        reason: '页面根 Listener 不再挂 hover 通道',
      );
    });

    test('滚动 / 换章 / 关弹窗只复位去重锚；鼠标离开遮罩（进弹窗）才清位置', () {
      expect(
        RegExp(
          r'case ReaderScrolled\(\):\s*_selection\.resetHoverAnchor\(\);',
        ).hasMatch(src),
        isTrue,
        reason: '滚动时鼠标没动，位置不能丢',
      );
      expect(
        RegExp(
          r'void onAllPopupsDismissed\(\) \{[\s\S]*?'
          r'if \(hostOwnsWebViewHoverLookup\) \{\s*'
          r'_selection\.resetHoverAnchor\(\);\s*\} else \{\s*'
          r'_selection\.clearHover\(\);\s*'
          r'unawaited\(_evaluateHoverJs\(_surfaceController, kResetHoverAnchorJs\)\);',
        ).hasMatch(src),
        isTrue,
        reason: '关窗后同一个词上再按查词键要能重查：宿主与页内两把锚都复位',
      );
      expect(
        RegExp(
          r'void onDismissBarrierExit\(PointerExitEvent event\) =>\s*'
          r'_selection\.clearHover\(\);',
        ).hasMatch(src),
        isTrue,
      );
      // 弹窗开着时只信宿主的位置：鼠标在弹窗里（没有位置）就什么都不查，不退回页内旧位置。
      expect(
        RegExp(
          r'if \(hostOwnsWebViewHoverLookup \|\| isDictionaryShown\) \{\s*'
          r'final Offset\? local = _selection\.takeShiftLookupPoint\(\);',
        ).hasMatch(src),
        isTrue,
      );
      // 新文档（翻章）补报位置。
      expect(
        RegExp(
          r'await _onChapterLoadComplete\(controller\);\s*_bodyHover\.documentReady\(\);',
        ).hasMatch(src),
        isTrue,
      );
    });

    test('指针离开正文才清最后位置；弹窗 barrier 接管引起的 exit 不算离开', () {
      expect(
        RegExp(
          r'void _handleWebViewHostHoverExit\(PointerExitEvent event\) \{\s*'
          r'if \(isDictionaryShown\) return;\s*'
          r'_selection\.clearHover\(\);',
        ).hasMatch(src),
        isTrue,
      );
      // 清位置与复位节流锚是同一个动作（下次进入即触发）。
      expect(
        RegExp(
          r'void clearHover\(\) \{\s*'
          r'_lastHoverLocal = null;\s*_hoverGate\.reset\(\);',
        ).hasMatch(src),
        isTrue,
      );
    });
  });
}
