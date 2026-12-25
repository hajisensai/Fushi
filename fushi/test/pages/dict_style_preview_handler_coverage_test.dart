import 'dart:io';

// ignore: depend_on_referenced_packages — 记录平台桩需要直接切换插件的传递依赖。
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart'
    show InAppWebViewPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/pages/implementations/dict_style_preview.dart';

import '../helpers/fake_inappwebview_platform.dart';
import 'dictionary_popup_push_dedup_test.dart'
    show RecordingWebViewHarness, RecordingInAppWebViewPlatform;

// BUG-1918：打开「词典样式」→ 可视化页闪退（Windows，0xC0000005）。
//
// 根因在原生侧（`packages/flutter_inappwebview_windows/windows/in_app_webview/
// webview_channel_delegate.cpp` 的 CallJsHandlerCallback::decodeResult 把
// Dart 的 **null 答复**（StandardMethodCodec 走无参 Success() → value ==
// nullptr）原样塞进一个已引发的 optional，下游 `response.value()->IsNull()`
// 直接解引用空指针）。触发条件是 **JS 调了一个 Dart 侧没注册的 handler 名**：
// `_handleMethod` 走到末尾 `return null`，于是回复就是 null。
//
// 真实挂载预览，检查所有清单成员均有无副作用的应答，并且渲染前就关闭全部动作。
// popup.html 各脚本与清单的对齐由共享协议测试检查。
void main() {
  testWidgets('预览注册所有词典桥，只声明词条头按钮能力，动作全是空实现，保留样式点选', (
    WidgetTester tester,
  ) async {
    final RecordingWebViewHarness harness = RecordingWebViewHarness();
    InAppWebViewPlatform.instance = RecordingInAppWebViewPlatform(harness);
    addTearDown(installFakeInAppWebViewPlatform);
    final List<DictStylePart> picks = <DictStylePart>[];
    await tester.pumpWidget(
      MaterialApp(
        home: DictStylePreview(
          css: '.expression {color:red}',
          highlightPart: DictStylePart.expression,
          onPickPart: picks.add,
        ),
      ),
    );
    await tester.pump();

    const PopupBridgeHost preview = DictStylePreviewBridgeHost();
    final String render = harness.scripts.singleWhere(
      (String script) => script.contains('window.renderPopup();'),
    );
    expect(
      render.indexOf(popupBridgeCapsScript(preview)),
      inInclusiveRange(0, render.indexOf('window.renderPopup();') - 1),
    );
    expect(render, contains('window.lookupEntries = '));
    expect(render, contains("callHandler('fushiStylePickPart', hit.name)"));
    expect(harness.handlers, isNot(contains('_fushiLockBridge')));
    // 预览只为画出和真弹窗同样的词条头声明 + / ☆ / ↗ 及其渲染时就发的查询，
    // 其余一律不建入口（样式预览不改用户可见的按钮集合）。
    expect(
      <PopupBridge>{
        for (final PopupBridge bridge in PopupBridge.values)
          if (preview.supports(bridge)) bridge,
      },
      <PopupBridge>{
        PopupBridge.mineEntry,
        PopupBridge.duplicateCheck,
        // 制卡方案按钮渲染时就问各自写进哪个牌组。
        PopupBridge.miningSchemeDecks,
        PopupBridge.favoriteEntry,
        PopupBridge.favoriteCheck,
        PopupBridge.openInAnki,
      },
    );
    for (final PopupBridge bridge in PopupBridge.values) {
      expect(harness.handlers, contains(bridge.wireName));
      expect(
        await harness.handlers[bridge.wireName]!(<dynamic>['expression']),
        isNull,
      );
    }
    expect(picks, isEmpty);
    for (final DictStylePart part in DictStylePart.values) {
      await harness.handlers['fushiStylePickPart']!(<dynamic>[part.name]);
    }
    expect(picks, DictStylePart.values);
    await tester.pumpWidget(const SizedBox.shrink());
    await harness.handlers['fushiStylePickPart']!(<dynamic>['expression']);
    expect(picks, DictStylePart.values, reason: '预览卸载后不消费迟到的点选');
  });

  test('原生侧 decodeResult 对 null 答复有空守卫（BUG-1918 根因）', () {
    // 真正的崩点在 C++，flutter test 跑不到它；但那一行的存在与否是二元的，源码
    // 扫描能钉住。要求：CallJsHandlerCallback 的 decodeResult 体内出现 `!value`
    // 判空并返回 nullopt——去掉它就回到「空回复被当指针解引用」的闪退。
    final File cpp = File(
      '../packages/flutter_inappwebview_windows/windows/in_app_webview/'
      'webview_channel_delegate.cpp',
    );
    expect(cpp.existsSync(), isTrue, reason: '找不到 ${cpp.path}');
    final String source = cpp.readAsStringSync();

    const String marker = 'CallJsHandlerCallback::CallJsHandlerCallback()';
    final int start = source.indexOf(marker);
    expect(start, greaterThanOrEqualTo(0), reason: '构造函数改名了，先更新本守卫');
    // 截到下一个构造函数为止，避免把别的 decodeResult 的空守卫当成这一个的。
    final int next = source.indexOf('Callback::', start + marker.length);
    final String body = source.substring(
      start,
      next < 0 ? source.length : next,
    );

    expect(body.contains('decodeResult'), isTrue);
    expect(
      body.contains('if (!value)') || body.contains('!value ||'),
      isTrue,
      reason:
          'CallJsHandlerCallback::decodeResult 必须先判 value 是否为空：'
          'Dart 回 null 时这里收到的就是 nullptr，直接 return value 会装出一个 '
          'has_value()==true 但值为 nullptr 的 optional，下游解引用即闪退。',
    );
    expect(
      body.contains('std::nullopt'),
      isTrue,
      reason: '空 value 必须降成 std::nullopt，让下游 has_value() 守卫真的能拦住。',
    );
  });
}
