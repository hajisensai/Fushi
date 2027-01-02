import 'dart:async';

import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages  — 测试桩需直接实现该平台接口（flutter_inappwebview 的传递依赖）
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebView, InAppWebViewController;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show kReaderWebViewCreationFailedSentinel;
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

AppPopupBridgeHost testPopupHost({
  PopupMiningBridge? mining,
  PopupFavoriteBridge? favorites,
  VoidCallback? onRendered,
  VoidCallback? onScrolledToBottom,
}) => AppPopupBridgeHost(
  shortcutRouting: DictionaryPopupShortcutRouting.webView,
  mining: mining,
  favorites: favorites,
  selection: null,
  sentences: null,
  input: null,
  reading: null,
  browse: null,
  crossAppAudio: null,
  layout: onRendered == null && onScrolledToBottom == null
      ? null
      : PopupLayoutBridge(
          onRendered: onRendered,
          onRenderError: null,
          onTapOutside: null,
          onScrolledToBottom: onScrolledToBottom,
          forwardScrollToHost: false,
          onTopPullReleased: null,
          onSideSwipeReleased: null,
          onContentMetrics: null,
        ),
);

/// BUG-712 P1 守卫：每次查词只把结果推进弹窗 WebView 一次。
///
/// 此前 didUpdateWidget 推一遍、宿主可见后一帧的 refreshCurrentResult 又无条件全量
/// 重推一遍——第二遍 stamp 的新 render token 会作废第一遍的 `popupRendered`，内容
/// 可见时刻被推迟到第二遍渲染完成（查词时延翻倍）。修复后 refreshCurrentResult
/// 变成三分支去重状态机：
///  - 当前结果已渲染完成（`identical(_lastRenderedResult, widget.result)`）→ 返回
///    false，宿主必须立即按已渲染处理（撤盖板），不空等 1.8s failsafe；
///  - 当前结果已推出、渲染在途（`identical(_lastPushedResult, widget.result)`）→
///    返回 true 且**不重推**；
///  - 否则（BUG-523 的「didUpdateWidget 未跑到 / 推送被漏掉」场景）→ 真正补推并
///    返回 true（安全网仍在）。
///
/// 既有 helpers/fake_inappwebview_platform.dart 的套件级桩「永不发生命周期回调」
/// （controller 恒 null，推送永远只排队），数不了注入次数；本文件自带一个会真发
/// onWebViewCreated → onLoadStop、并记录 evaluateJavascript 脚本与 JS 处理器的
/// 记录桩，用真实的 _pushResults / popupRendered 往返驱动上述状态机。
void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  late RecordingWebViewHarness harness;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    harness = RecordingWebViewHarness();
    InAppWebViewPlatform.instance = RecordingInAppWebViewPlatform(harness);
  });

  // 归还套件级哑桩（flutter_test_config 装的），不让本文件的记录桩泄漏语义。
  tearDownAll(installFakeInAppWebViewPlatform);

  testWidgets('BUG-7076：平台视图建不起来时就地说明原因，并放行挂起的弹窗层', (
    WidgetTester tester,
  ) async {
    final PushDedupAppModel model = PushDedupAppModel();
    await ensureMemoryDictionaries(model, tester: tester);
    wireTempAppDirectory(model);
    int revealed = 0;
    final AppPopupBridgeHost host = AppPopupBridgeHost(
      shortcutRouting: DictionaryPopupShortcutRouting.webView,
      mining: null,
      favorites: null,
      selection: null,
      sentences: null,
      input: null,
      reading: null,
      browse: null,
      crossAppAudio: null,
      layout: PopupLayoutBridge(
        onRendered: null,
        onRenderError: () => revealed++,
        onTapOutside: null,
        onScrolledToBottom: null,
        forwardScrollToHost: false,
        onTopPullReleased: null,
        onSideSwipeReleased: null,
        onContentMetrics: null,
      ),
    );
    Future<void> mount(DictionarySearchResult result) async {
      await tester.pumpWidget(
        wrapPopup(
          appModel: model,
          popup: DictionaryPopupWebView(result: result, host: host),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    await mount(makeResult('語'));
    final InAppWebView webView = tester.widget<InAppWebView>(
      find.byType(InAppWebView),
    );
    webView.platform.params.onReceivedError!(
      InAppWebViewController.fromPlatform(
        platform: _RecordingPlatformController(harness),
      ),
      WebResourceRequest(url: WebUri('about:blank')),
      WebResourceError(
        type: WebResourceErrorType.UNKNOWN,
        description:
            '$kReaderWebViewCreationFailedSentinel: Graphics Context is not valid!',
      ),
    );
    await tester.pump();
    expect(revealed, 1);
    expect(find.byType(InAppWebView), findsNothing);
    expect(
      find.textContaining(t.popup_webview_unavailable, findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Graphics Context is not valid!', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        kReaderWebViewCreationFailedSentinel,
        findRichText: true,
      ),
      findsNothing,
    );

    // 下一次查词重新创建。
    await mount(makeResult('猫'));
    expect(find.byType(InAppWebView), findsOneWidget);
  });

  testWidgets('清单全注册，热槽只在实际能力改变时刷新按钮和能力表', (WidgetTester tester) async {
    final PushDedupAppModel model = PushDedupAppModel();
    await ensureMemoryDictionaries(model, tester: tester);
    wireTempAppDirectory(model);
    final DictionarySearchResult result = makeResult('語');
    Future<void> mount(AppPopupBridgeHost host) async {
      await tester.pumpWidget(
        wrapPopup(
          appModel: model,
          popup: DictionaryPopupWebView(result: result, host: host),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    final AppPopupBridgeHost empty = testPopupHost();
    await mount(empty);
    expect(
      harness.handlers.keys,
      containsAll(
        PopupBridge.values.map((PopupBridge bridge) => bridge.wireName),
      ),
    );
    expect(
      harness.scripts.indexOf(popupBridgeCapsScript(empty)),
      inInclusiveRange(
        0,
        harness.scripts.indexWhere(
              (String s) => s.contains('window.renderPopup();'),
            ) -
            1,
      ),
    );
    expect(empty.supports(PopupBridge.mineEntry), isFalse);
    expect(empty.supports(PopupBridge.favoriteEntry), isFalse);
    expect(empty.supports(PopupBridge.hostInputToken), isTrue);
    expect(empty.supports(PopupBridge.popupRendered), isTrue);

    AppPopupBridgeHost withFavorites(bool value) => testPopupHost(
      favorites: PopupFavoriteBridge(
        onFavoriteEntry: (Map<String, String> _) async => value,
        onFavoriteCheck: null,
      ),
    );
    await harness.firePopupRendered();
    final AppPopupBridgeHost enabled = withFavorites(true);
    await mount(enabled);
    expect(
      tester
          .state<DictionaryPopupWebViewState>(
            find.byType(DictionaryPopupWebView),
          )
          .refreshCurrentResult(),
      isTrue,
      reason: '能力切换后的重绘还未完成，不能沿用旧回执',
    );
    expect(enabled.supports(PopupBridge.favoriteEntry), isTrue);
    expect(enabled.supports(PopupBridge.favoriteCheck), isFalse);
    expect(harness.scripts, contains(popupBridgeCapsScript(enabled)));
    expect(harness.pushCount, 2);
    Future<dynamic> toggle() async =>
        harness.handlers[PopupBridge.favoriteEntry.wireName]!(<dynamic>[
          <String, String>{'expression': '語'},
        ]);
    expect(await toggle(), isTrue);

    // 不重建 controller；同能力换回调不能重绘，但必须使用新回调。
    await mount(withFavorites(false));
    expect(harness.pushCount, 2);
    expect(await toggle(), isFalse);
    await mount(empty);
    expect(harness.pushCount, 3);
    expect(
      harness.scripts.where((String s) => s == popupBridgeCapsScript(empty)),
      hasLength(2),
    );
    expect(await toggle(), isFalse);

    // 首页加载更多只改动滚动能力，必须接入新监听且不能清掉滚动位。
    int loads = 0;
    final AppPopupBridgeHost paged = testPopupHost(
      onScrolledToBottom: () => loads++,
    );
    await mount(paged);
    expect(harness.pushCount, 3);
    expect(harness.scripts, contains(popupBridgeCapsScript(paged)));
    expect(
      harness.scripts.any((String s) => s.contains('__fushiScrollInstalled')),
      isTrue,
    );
    await harness.handlers[PopupBridge.scrolledToBottom.wireName]!(<dynamic>[]);
    expect(loads, 1);
    await mount(empty);
    await harness.handlers[PopupBridge.scrolledToBottom.wireName]!(<dynamic>[]);
    expect(loads, 1);
    expect(harness.pushCount, 3);
  });

  group('BUG-712 P1 refreshCurrentResult push dedup', () {
    testWidgets('in-flight same result: refreshCurrentResult returns true '
        'without a second renderPopup injection', (WidgetTester tester) async {
      final appModel = PushDedupAppModel();
      await ensureMemoryDictionaries(appModel, tester: tester);
      wireTempAppDirectory(appModel);
      await tester.pumpWidget(
        wrapPopup(
          appModel: appModel,
          popup: DictionaryPopupWebView(
            host: testPopupHost(),
            result: makeResult('語'),
          ),
        ),
      );
      await tester.pump(); // post-frame：onWebViewCreated → onLoadStop
      await tester.pump(); // loadStop 的 caret-script then → 初始 _pushResults 落地

      expect(
        harness.handlers,
        contains('popupRendered'),
        reason: '记录桩必须已把生产 JS 处理器接进来（生命周期真发出）',
      );
      expect(harness.pushCount, 1, reason: '冷加载完成只有一次初始结果推送');

      final DictionaryPopupWebViewState state = tester
          .state<DictionaryPopupWebViewState>(
            find.byType(DictionaryPopupWebView),
          );

      // 渲染在途（popupRendered 未回）：宿主可见后一帧的兜底探询不得重推——
      // 此前的第二推会用新 token 作废第一遍渲染（BUG-712 P1 的根因）。
      expect(
        state.refreshCurrentResult(),
        isTrue,
        reason: '在途结果的渲染信号稍后必到，返回 true 让宿主继续等',
      );
      expect(state.refreshCurrentResult(), isTrue, reason: '重复探询幂等，依旧不重推');
      await tester.pump();

      expect(harness.pushCount, 1, reason: '同一结果在途时零重推（每次查词只推一次）');
      expect(harness.renderPopupCount, 1, reason: 'renderPopup() 注入只出现一次');
    });

    testWidgets(
      'popupRendered with the matching token flips refreshCurrentResult '
      'to false; a stale token does not',
      (WidgetTester tester) async {
        final appModel = PushDedupAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        wireTempAppDirectory(appModel);
        int renderedCount = 0;
        await tester.pumpWidget(
          wrapPopup(
            appModel: appModel,
            popup: DictionaryPopupWebView(
              result: makeResult('語'),
              host: testPopupHost(onRendered: () => renderedCount++),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(harness.pushCount, 1);

        final DictionaryPopupWebViewState state = tester
            .state<DictionaryPopupWebViewState>(
              find.byType(DictionaryPopupWebView),
            );

        // 陈旧 token（被更新推送作废的前一遍渲染）回报：不得记「已渲染」，也不回调
        // onRendered——BUG-523 的 token 次序语义必须保留。
        await harness.firePopupRendered(token: 9999);
        await tester.pump();
        expect(renderedCount, 0, reason: '陈旧 token 不触发 onRendered');
        expect(
          state.refreshCurrentResult(),
          isTrue,
          reason: '陈旧 token 不算完成，当前推送仍在途',
        );

        // 命中当前 token → 渲染完成。此后渲染信号不会再来，refreshCurrentResult
        // 必须返回 false，宿主据此立即撤盖板而不是空等 1.8s failsafe。
        await harness.firePopupRendered();
        await tester.pump();
        expect(renderedCount, 1);
        expect(
          state.refreshCurrentResult(),
          isFalse,
          reason: '已渲染完成的结果不再有 popupRendered，必须回 false',
        );
        expect(harness.pushCount, 1, reason: 'false 分支自然也零重推');
      },
    );

    testWidgets('a swapped result object IS re-pushed by refreshCurrentResult '
        '(didUpdateWidget-missed safety net stays)', (
      WidgetTester tester,
    ) async {
      final appModel = PushDedupAppModel();
      await ensureMemoryDictionaries(appModel, tester: tester);
      wireTempAppDirectory(appModel);
      // widget.result 可变替身：换结果对象但不重建 widget → didUpdateWidget 不跑，
      // 精确复现 BUG-523「隐藏/屏外槽的结果推送被漏掉」，refreshCurrentResult 是
      // 唯一安全网。
      final ResultHolder holder = ResultHolder(makeResult('語'));
      await tester.pumpWidget(
        wrapPopup(
          appModel: appModel,
          popup: MutableResultPopupWebView(holder: holder),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(harness.pushCount, 1);
      await harness.firePopupRendered();

      final DictionaryPopupWebViewState state = tester
          .state<DictionaryPopupWebViewState>(
            find.byType(MutableResultPopupWebView),
          );
      expect(state.refreshCurrentResult(), isFalse, reason: '前置：旧结果已渲染完成');

      // 宿主换上了全新结果对象（既没渲染完、也不在途）。
      holder.value = makeResult('別');
      expect(
        state.refreshCurrentResult(),
        isTrue,
        reason: '漏推的新结果必须补推，返回 true 等它的 popupRendered',
      );
      await tester.pump();

      expect(harness.pushCount, 2, reason: '安全网必须真正发出第二次注入');
      expect(harness.renderPopupCount, 2);
      expect(harness.scripts.last, contains('別'), reason: '补推注入的是新结果的词条');

      // 新推送 stamp 了新 token；其 popupRendered 回报后本结果彻底完成。
      await harness.firePopupRendered();
      expect(state.refreshCurrentResult(), isFalse);
      expect(harness.pushCount, 2);
    });
  });

  group('lookup session (same cached result object re-looked-up)', () {
    // 本地查词缓存命中时同一个词再查拿回同一个结果实例；宿主在同一帧里走完
    // 复位 → beginTop → fillResult，WebView 只看到 A→A。新会话必须全量重推（归零滚动），
    // 不能按「结果身份没变」跳过——否则弹窗带着上一次的滚动位翻出。
    Widget popupAt(
      AppModel appModel,
      GlobalKey<DictionaryPopupWebViewState> key,
      DictionarySearchResult result,
      int session,
    ) => wrapPopup(
      appModel: appModel,
      popup: DictionaryPopupWebView(
        key: key,
        host: testPopupHost(),
        result: result,
        lookupSession: session,
      ),
    );

    testWidgets(
      'new session with the identical result re-pushes a full render',
      (WidgetTester tester) async {
        final appModel = PushDedupAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        wireTempAppDirectory(appModel);
        final GlobalKey<DictionaryPopupWebViewState> key =
            GlobalKey<DictionaryPopupWebViewState>();
        final DictionarySearchResult cached = makeResult('語');
        await tester.pumpWidget(popupAt(appModel, key, cached, 1));
        await tester.pump();
        await tester.pump();
        expect(harness.pushCount, 1);
        await harness.firePopupRendered();

        // 同会话重建：不重推（BUG-712 去重保留）。
        await tester.pumpWidget(popupAt(appModel, key, cached, 1));
        await tester.pump();
        expect(harness.pushCount, 1);
        expect(key.currentState!.refreshCurrentResult(), isFalse);

        // 新会话、同一个结果对象：全量重推，脚本里带归零。
        await tester.pumpWidget(popupAt(appModel, key, cached, 2));
        await tester.pump();
        expect(harness.pushCount, 2);
        expect(harness.renderPopupCount, 2, reason: '新会话不得被当成 load-more');
        final String push = harness.scripts.lastWhere(
          (String s) => s.contains('window.__fushiRenderToken ='),
        );
        expect(push, contains('window.__fushiResetPopupScroll();'));
        // 渲染在途：宿主翻出前的兜底探询返回 true（等新 popupRendered，不按旧渲染翻出）。
        expect(key.currentState!.refreshCurrentResult(), isTrue);
        await tester.pump();
        expect(harness.pushCount, 2, reason: '在途时探询不重推');
        await harness.firePopupRendered();
        expect(key.currentState!.refreshCurrentResult(), isFalse);
      },
    );

    testWidgets('placeholder in a new session is not pushed; load-more in the '
        'same session stays incremental', (WidgetTester tester) async {
      final appModel = PushDedupAppModel();
      await ensureMemoryDictionaries(appModel, tester: tester);
      wireTempAppDirectory(appModel);
      final GlobalKey<DictionaryPopupWebViewState> key =
          GlobalKey<DictionaryPopupWebViewState>();
      await tester.pumpWidget(
        popupAt(appModel, key, kPopupSearchingPlaceholderResult, 1),
      );
      await tester.pump();
      await tester.pump();
      final int afterInitial = harness.pushCount;

      // 搜索期：占位单例 + 新会话 → 不推送（mixin「搜索期不推」约定）。
      await tester.pumpWidget(
        popupAt(appModel, key, kPopupSearchingPlaceholderResult, 2),
      );
      await tester.pump();
      expect(harness.pushCount, afterInitial);

      final DictionarySearchResult first = makeResult('語');
      await tester.pumpWidget(popupAt(appModel, key, first, 2));
      await tester.pump();
      expect(harness.pushCount, afterInitial + 1);
      final int renders = harness.renderPopupCount;

      // 同会话 load-more（同词、词条变多）：增量，不全量、不归零。
      final DictionarySearchResult more = DictionarySearchResult(
        searchTerm: '語',
        entries: <DictionaryEntry>[
          ...first.entries,
          DictionaryEntry(
            dictionaryName: 'd',
            word: '語',
            reading: 'ご',
            meaning: '"more"',
          ),
        ],
      );
      await tester.pumpWidget(popupAt(appModel, key, more, 2));
      await tester.pump();
      expect(harness.pushCount, afterInitial + 2);
      expect(harness.renderPopupCount, renders);
      expect(
        harness.scripts.lastWhere(
          (String s) => s.contains('window.__fushiRenderToken ='),
        ),
        contains('window.updatePopupIncremental();'),
      );
    });
  });

  group('popup WebView lifecycle', () {
    testWidgets('live viewport injection failure still pushes first results', (
      WidgetTester tester,
    ) async {
      harness.failViewportInjection = true;
      final PushDedupAppModel hostApp = PushDedupAppModel();
      await ensureMemoryDictionaries(hostApp, tester: tester);
      wireTempAppDirectory(hostApp);
      await tester.pumpWidget(
        wrapPopup(
          appModel: hostApp,
          popup: DictionaryPopupWebView(
            host: testPopupHost(),
            result: makeResult('語'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        harness.pushCount,
        1,
        reason: 'viewport sizing is best-effort; lookup content must render',
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'a live platform JS failure must be logged, not unhandled',
      );
    });

    testWidgets(
      'controller teardown during viewport injection does not escape as an '
      'unhandled Flutter error',
      (WidgetTester tester) async {
        harness.blockViewportInjection = true;
        final PushDedupAppModel hostApp = PushDedupAppModel();
        await ensureMemoryDictionaries(hostApp, tester: tester);
        wireTempAppDirectory(hostApp);
        await tester.pumpWidget(
          wrapPopup(
            appModel: hostApp,
            popup: DictionaryPopupWebView(
              host: testPopupHost(),
              result: makeResult('語'),
            ),
          ),
        );
        await tester.pump(); // onWebViewCreated → onLoadStop
        await tester.pump(); // caret bootstrap → viewport injection starts

        final Completer<dynamic>? viewport = harness.pendingViewportInjection;
        expect(
          viewport,
          isNotNull,
          reason:
              'the real popup must have started the Flutter-sized viewport '
              'injection before teardown',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        viewport!.completeError(StateError('controller disposed mid-flight'));
        await tester.pump();

        expect(
          tester.takeException(),
          isNull,
          reason:
              'a platform controller can be disposed after the JS call '
              'starts; that lifecycle race must stay inside the popup',
        );
      },
    );
  });

  group('popup document reload', () {
    testWidgets('late loadStop from a replaced controller is ignored', (
      WidgetTester tester,
    ) async {
      final PushDedupAppModel hostApp = PushDedupAppModel();
      await ensureMemoryDictionaries(hostApp, tester: tester);
      wireTempAppDirectory(hostApp);
      await tester.pumpWidget(
        wrapPopup(
          appModel: hostApp,
          popup: DictionaryPopupWebView(
            host: testPopupHost(),
            result: makeResult('語'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        harness.hasDistinctControllerWrappers,
        isTrue,
        reason: 'Windows creates distinct wrappers around one platform',
      );
      expect(harness.pushCount, 1);
      await harness.firePopupRendered();
      final VoidCallback oldLoadStop = harness.captureLoadStop();

      harness.replaceController();
      harness.fireLoadStart();
      oldLoadStop();
      await tester.pump();
      await tester.pump();
      expect(
        harness.pushCount,
        1,
        reason: 'an old native view cannot complete the replacement load',
      );

      harness.fireLoadStop();
      await tester.pump();
      await tester.pump();
      expect(harness.pushCount, 2);
      await harness.firePopupRendered();
      oldLoadStop();
      await tester.pump();
      await tester.pump();
      expect(
        harness.pushCount,
        2,
        reason: 'a late old loadStop cannot invalidate the current document',
      );
      final DictionaryPopupWebViewState state = tester
          .state<DictionaryPopupWebViewState>(
            find.byType(DictionaryPopupWebView),
          );
      expect(state.refreshCurrentResult(), isFalse);
    });

    testWidgets(
      'rendered result reload sends full entries, static and extras',
      (WidgetTester tester) async {
        final PushDedupAppModel hostApp = PushDedupAppModel();
        await ensureMemoryDictionaries(hostApp, tester: tester);
        wireTempAppDirectory(hostApp);
        await tester.pumpWidget(
          wrapPopup(
            appModel: hostApp,
            popup: DictionaryPopupWebView(
              host: testPopupHost(),
              result: makeResult('語'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await harness.firePopupRendered();
        expect(harness.pushCount, 1);
        final int? oldToken = harness.lastRenderToken;

        harness.fireLoadStart();
        harness.fireLoadStop();
        await tester.pump();
        await tester.pump();

        expect(
          harness.pushCount,
          2,
          reason: 'the same Dart result belongs to a new, empty document',
        );
        final String script = harness.scripts.lastWhere(
          (String s) => s.contains('window.lookupEntries'),
        );
        for (final String marker in <String>[
          '語',
          'window.dictionaryStyles',
          'window.i18nCtx',
          'window.__fushiResetPopupScroll();',
          'window.renderPopup();',
        ]) {
          expect(script, contains(marker));
        }
        final DictionaryPopupWebViewState state = tester
            .state<DictionaryPopupWebViewState>(
              find.byType(DictionaryPopupWebView),
            );
        await harness.firePopupRendered(token: oldToken);
        expect(
          state.refreshCurrentResult(),
          isTrue,
          reason:
              'the old document render callback cannot complete the new one',
        );
        await harness.firePopupRendered();
        expect(state.refreshCurrentResult(), isFalse);
        expect(harness.pushCount, 2);
      },
    );

    testWidgets('result changes during navigation wait for the new document', (
      WidgetTester tester,
    ) async {
      final GlobalKey<ReorderProbeState> probe = GlobalKey<ReorderProbeState>();
      final PushDedupAppModel hostApp = PushDedupAppModel();
      await ensureMemoryDictionaries(hostApp, tester: tester);
      wireTempAppDirectory(hostApp);
      await tester.pumpWidget(
        wrapPopup(
          appModel: hostApp,
          popup: ReorderProbe(key: probe, initial: makeResult('語')),
        ),
      );
      await tester.pump();
      await tester.pump();
      await harness.firePopupRendered();
      expect(harness.pushCount, 1);

      harness.fireLoadStart();
      probe.currentState!.show(makeResult('途中'));
      await tester.pump();
      probe.currentState!.show(makeResult('最新'));
      await tester.pump();
      expect(
        harness.pushCount,
        1,
        reason: 'no result may be injected into a document being replaced',
      );

      harness.fireLoadStop();
      await tester.pump();
      await tester.pump();
      expect(harness.pushCount, 2);
      final String script = harness.scripts.lastWhere(
        (String s) => s.contains('window.lookupEntries'),
      );
      expect(script, contains('最新'));
      expect(script, isNot(contains('途中')));
      expect(script, contains('window.renderPopup();'));
    });

    for (final bool replaceController in <bool>[false, true]) {
      testWidgets(
        'stale bootstrap after ${replaceController ? "controller replacement" : "navigation"} '
        'cannot ready the new document',
        (WidgetTester tester) async {
          harness.blockViewportInjection = true;
          final PushDedupAppModel hostApp = PushDedupAppModel();
          await ensureMemoryDictionaries(hostApp, tester: tester);
          wireTempAppDirectory(hostApp);
          await tester.pumpWidget(
            wrapPopup(
              appModel: hostApp,
              popup: DictionaryPopupWebView(
                host: testPopupHost(),
                result: makeResult('語'),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          final Completer<dynamic>? pending = harness.pendingViewportInjection;
          expect(pending, isNotNull);
          // P2-G：引导脚本（caret / 视口）与首推连发不等——视口注入还挂着时首推
          // 已经发出（同一 WebView 的 eval 按发出顺序执行，宽度仍先于渲染生效）。
          expect(
            harness.pushCount,
            1,
            reason: 'the first push must not wait on the bootstrap round trips',
          );

          if (replaceController) harness.replaceController();
          harness.fireLoadStart();
          harness.blockViewportInjection = false;
          pending!.complete();
          await tester.pump();
          expect(
            harness.pushCount,
            1,
            reason: 'a prior bootstrap completion is not the new loadStop',
          );

          harness.fireLoadStop();
          await tester.pump();
          await tester.pump();
          expect(
            harness.pushCount,
            2,
            reason: 'only the new loadStop re-pushes into the new document',
          );
          expect(
            harness.scripts.lastWhere(
              (String s) => s.contains('window.lookupEntries'),
            ),
            contains('window.renderPopup();'),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('BUG-712 ③ static settings payload dedup', () {
    testWidgets(
      'a repeat push with unchanged settings omits the static payload '
      'but still carries the entries + renderPopup',
      (WidgetTester tester) async {
        final appModel = PushDedupAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        wireTempAppDirectory(appModel);
        final ResultHolder holder = ResultHolder(makeResult('語'));
        await tester.pumpWidget(
          wrapPopup(
            appModel: appModel,
            popup: MutableResultPopupWebView(holder: holder),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(harness.pushCount, 1);
        // 结果推送脚本以 lookupEntries 为标记定位（push 之后还有 __hasChildPopup
        // 种子等小脚本，scripts.last 不一定是推送本体）。
        String lastPushScript() => harness.scripts.lastWhere(
          (String s) => s.contains('window.lookupEntries'),
        );
        // 首推（页面加载后第一次）：静态设置负载必须整体下发（新页面无 window.* 状态）。
        expect(
          lastPushScript(),
          contains('window.dictionaryStyles'),
          reason: '首推必须带静态设置负载',
        );
        await harness.firePopupRendered();

        final DictionaryPopupWebViewState state = tester
            .state<DictionaryPopupWebViewState>(
              find.byType(MutableResultPopupWebView),
            );
        // 换新结果触发第二次真实推送（安全网路径，与 P1 组用法一致）。
        holder.value = makeResult('別');
        expect(state.refreshCurrentResult(), isTrue);
        await tester.pump();
        expect(harness.pushCount, 2);

        // 第二推：主题/设置/词典集未变 → 静态段串级比对命中，整段跳过；每次查词
        // 只发词条 + renderPopup（BUG-712 ③——热槽 WebView 的 window.* 跨渲染持久，
        // 真实词典下重复注入是数十 KB 的纯带宽/解析浪费）。
        final String secondPush = lastPushScript();
        expect(
          secondPush,
          isNot(contains('window.dictionaryStyles')),
          reason: '静态设置负载未变化时不得重复注入',
        );
        expect(secondPush, isNot(contains('window.customDictCSS')));
        expect(secondPush, contains('別'));
        expect(secondPush, contains('window.renderPopup()'));
      },
    );

    testWidgets(
      'BUG-717 ③: the fixed in-app i18n/reset block is sent once, then '
      'omitted; a static-relevant pref flip resends BOTH static + extras',
      (WidgetTester tester) async {
        final appModel = PushDedupAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        wireTempAppDirectory(appModel);
        final ResultHolder holder = ResultHolder(makeResult('語'));
        await tester.pumpWidget(
          wrapPopup(
            appModel: appModel,
            popup: MutableResultPopupWebView(holder: holder),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(harness.pushCount, 1);
        String lastPushScript() => harness.scripts.lastWhere(
          (String s) => s.contains('window.lookupEntries'),
        );
        // 首推：静态段 + in-app 固定块（i18nCtx）都下发。
        expect(
          lastPushScript(),
          contains('window.i18nCtx'),
          reason: '首推必须带 in-app 固定块（新页面无 window.* 状态）',
        );
        expect(lastPushScript(), contains('window.__fushiResetPopupScroll();'));
        await harness.firePopupRendered();

        final DictionaryPopupWebViewState state = tester
            .state<DictionaryPopupWebViewState>(
              find.byType(MutableResultPopupWebView),
            );

        // 第二推（设置未变）：固定块与静态段一起省略——它此前每次查词重发 1-2KB。
        holder.value = makeResult('別');
        expect(state.refreshCurrentResult(), isTrue);
        await tester.pump();
        expect(harness.pushCount, 2);
        final String secondPush = lastPushScript();
        expect(
          secondPush,
          isNot(contains('window.i18nCtx')),
          reason: '设置未变时固定 i18n 块不得重复注入（并入静态段失效节奏）',
        );
        // 换词的全量推送每次都归零滚动（调用随推送走，定义在 popup.js）。
        expect(secondPush, contains('window.__fushiResetPopupScroll();'));
        expect(secondPush, contains('window.renderPopup()'));
        await harness.firePopupRendered();

        // 偏好翻转 → builder memo 失效换 revision → 第三推重发静态段 + 固定块。
        appModel.collapseDictionariesValue = true;
        holder.value = makeResult('猫');
        expect(state.refreshCurrentResult(), isTrue);
        await tester.pump();
        expect(harness.pushCount, 3);
        final String thirdPush = lastPushScript();
        expect(
          thirdPush,
          contains('window.collapseDictionaries = true'),
          reason: '偏好变化必须随下一次推送重发静态段（新值生效）',
        );
        expect(thirdPush, contains('window.dictionaryStyles'));
        expect(thirdPush, contains('window.i18nCtx'), reason: '固定块随静态段版本一起重发');
        await harness.firePopupRendered();

        // 语言切换 → memo 键含 locale → 第四推重发（i18n 文案不得陈旧）。
        LocaleSettings.setLocale(AppLocale.ja);
        addTearDown(() => LocaleSettings.setLocale(AppLocale.en));
        holder.value = makeResult('犬');
        expect(state.refreshCurrentResult(), isTrue);
        await tester.pump();
        expect(harness.pushCount, 4);
        final String fourthPush = lastPushScript();
        expect(
          fourthPush,
          contains('window.dictionaryStyles'),
          reason: '语言切换必须失效静态段（内嵌 i18n 文案）',
        );
        expect(
          fourthPush,
          contains('window.i18nCtx'),
          reason: '语言切换必须重发固定 i18n 块，弹窗文案随语言更新',
        );
      },
    );
  });

  group('BUG-712 P1 host cover release on already-rendered result', () {
    testWidgets(
      'base_source_page post-frame drops the loading cover immediately '
      'when refreshCurrentResult reports already-rendered',
      (WidgetTester tester) async {
        final appModel = PushDedupAppModel(
          results: <DictionaryEntry>[
            DictionaryEntry(
              dictionaryName: 'd',
              word: '語',
              reading: 'ご',
              meaning: '"def"',
            ),
          ],
        );
        await ensureMemoryDictionaries(appModel, tester: tester);
        wireTempAppDirectory(appModel);
        final hostKey = GlobalKey<DedupHostPageState>();
        await tester.pumpWidget(
          buildDedupHostApp(appModel: appModel, hostKey: hostKey),
        );
        await tester.pump(); // post-frame：热槽 seed
        await tester.pump(); // 热槽层挂载 WebView；记录桩发出生命周期回调
        await tester.pump(); // loadStop 链路的占位初始推送落地
        expect(harness.handlers, contains('popupRendered'));
        final int seedPushes = harness.pushCount; // 热槽种子（占位空结果）的推送

        // 阅读器 deferDisplay 真实时序：先查词填充（隐藏热槽层 didUpdateWidget 推送
        // 本次结果）……
        await hostKey.currentState!.deferredSearch('語');
        await tester.pump();
        expect(
          harness.pushCount,
          seedPushes + 1,
          reason: 'didUpdateWidget 对新结果推送一次（在途）',
        );

        // ……popupRendered 先于盖板架起到达（正是 P1 修的竞态方向：渲染信号早到，
        // 等信号的宿主此前会空等 1.8s failsafe）。
        await harness.firePopupRendered();
        await tester.pump();

        // 再 reveal：P1-C 起 _revealPopupAfterRender 先挂起（不露最大高度的空壳、
        // 也不架盖板），post-frame 探询。
        hostKey.currentState!.showDeferredPopup();
        await tester.pump();
        expect(
          _activeLoadingCover(),
          findsNothing,
          reason: '挂起等渲染期间不再带盖板翻出最大高度外壳（P1-C）',
        );
        await tester.pump();

        // ……post-frame 拿到 false（已渲染完成）就地翻可见——不等 1.8s failsafe。
        final stack = hostKey.currentState!.debugPopupStack;
        expect(stack.single.visible, isTrue);
        expect(stack.single.revealOnRender, isFalse);
        expect(
          _activeLoadingCover(),
          findsNothing,
          reason:
              'refreshCurrentResult 返回 false（已渲染完成、信号不会再来）时，'
              '宿主必须立即走 rendered 路径翻出，而不是空等 failsafe 超时',
        );
        expect(harness.pushCount, seedPushes + 1, reason: '兜底探询对已渲染结果零重推');
        // 全程零时长 pump：若撤盖板路径没取消 1.8s failsafe Timer，testWidgets 会以
        // pending timer 失败——测试干净结束本身就是「不等 failsafe」的证据。
      },
    );

    testWidgets('Issue #6275：占位单例的 popupRendered 不得触发 onRendered，真结果渲染完才触发', (
      WidgetTester tester,
    ) async {
      final PushDedupAppModel model = PushDedupAppModel();
      await ensureMemoryDictionaries(model, tester: tester);
      wireTempAppDirectory(model);

      int renderedCalls = 0;
      final AppPopupBridgeHost host = testPopupHost(
        onRendered: () => renderedCalls++,
      );

      // 阶段 1：热槽挂载空闲占位单例，JS 回调 popupRendered → 绝不能触发 onRendered。
      await tester.pumpWidget(
        wrapPopup(
          appModel: model,
          popup: DictionaryPopupWebView(
            result: kPopupSearchingPlaceholderResult,
            lookupSession: 1,
            host: host,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await harness.firePopupRendered();
      expect(renderedCalls, 0, reason: '空闲/搜索占位单例的 popupRendered 不得提前把挂起弹窗翻可见');

      // 阶段 2：推入真实词条结果，popupRendered 回来后才触发 onRendered。
      await tester.pumpWidget(
        wrapPopup(
          appModel: model,
          popup: DictionaryPopupWebView(
            result: makeResult('動画'),
            lookupSession: 2,
            host: host,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await harness.firePopupRendered();
      expect(renderedCalls, 1, reason: '真结果渲染完成必须正常触发 onRendered');
    });
  });
}

/// 可换 result 的宿主（重建 widget，真走 didUpdateWidget）。
class ReorderProbe extends StatefulWidget {
  const ReorderProbe({super.key, required this.initial});
  final DictionarySearchResult initial;

  @override
  State<ReorderProbe> createState() => ReorderProbeState();
}

class ReorderProbeState extends State<ReorderProbe> {
  late DictionarySearchResult _result = widget.initial;

  void show(DictionarySearchResult result) {
    setState(() => _result = result);
  }

  @override
  Widget build(BuildContext context) =>
      DictionaryPopupWebView(host: testPopupHost(), result: _result);
}

// ───────────────────────── 记录桩（可数注入的假 WebView 平台） ─────────────────────────

/// 记录 WebView 往返的测试探针：脚本注入按顺序进 [scripts]，生产代码注册的 JS
/// 处理器进 [handlers]，供测试数推送次数、手动回放 popupRendered。
class RecordingWebViewHarness {
  final List<String> scripts = <String>[];
  final Map<String, JavaScriptHandlerCallback> handlers =
      <String, JavaScriptHandlerCallback>{};
  bool blockViewportInjection = false;
  bool failViewportInjection = false;
  Completer<dynamic>? pendingViewportInjection;

  late PlatformInAppWebViewWidgetCreationParams _params;
  dynamic _createdController;
  dynamic _controller;

  bool get hasDistinctControllerWrappers =>
      !identical(_createdController, _controller);

  /// Keep the same platform view while replaying document navigation events.
  void attach(PlatformInAppWebViewWidgetCreationParams params) {
    _params = params;
    replaceController();
    fireLoadStart();
    fireLoadStop();
  }

  void replaceController() {
    final _RecordingPlatformController platformController =
        _RecordingPlatformController(this);
    // Windows caches a wrapper for events in the platform controller, then
    // creates another wrapper for onWebViewCreated. Both own the same platform.
    _controller =
        _params.controllerFromPlatform?.call(platformController) ??
        platformController;
    _createdController =
        _params.controllerFromPlatform?.call(platformController) ??
        platformController;
    _params.onWebViewCreated?.call(_createdController);
  }

  void fireLoadStart() => _params.onLoadStart?.call(_controller, null);

  void fireLoadStop() => _params.onLoadStop?.call(_controller, null);

  VoidCallback captureLoadStop() {
    final dynamic controller = _controller;
    return () => _params.onLoadStop?.call(controller, null);
  }

  static final RegExp _tokenPattern = RegExp(
    r'window\.__fushiRenderToken = (\d+);',
  );

  /// 结果推送次数：只有 _pushResults 的注入会 stamp render token，其它注入
  /// （主题变量 / instant-scroll / hasChildPopup）都不带，天然可数。
  int get pushCount => scripts
      .where((String s) => s.contains('window.__fushiRenderToken ='))
      .length;

  /// 全量 renderPopup() 注入次数（load-more 走 updatePopupIncremental 不计入）。
  int get renderPopupCount =>
      scripts.where((String s) => s.contains('window.renderPopup();')).length;

  /// 最近一次推送 stamp 的 render token（popup.js 会原样带回 popupRendered）。
  int? get lastRenderToken {
    for (final String s in scripts.reversed) {
      final Match? m = _tokenPattern.firstMatch(s);
      if (m != null) return int.parse(m.group(1)!);
    }
    return null;
  }

  /// 模拟 popup.js 渲染完成回报：
  /// `callHandler('popupRendered', scrollHeight, token)`（args 次序与
  /// assets/popup/popup.js 的 _firePopupRendered 一致）。默认带最近 stamp 的
  /// token（命中）；传 [token] 可模拟被作废的陈旧 token。
  Future<void> firePopupRendered({int? token}) async {
    final JavaScriptHandlerCallback handler = handlers['popupRendered']!;
    await handler(<dynamic>[0, token ?? lastRenderToken]);
  }
}

/// 会真发生命周期回调的 [InAppWebViewPlatform] 桩（对照 helpers 里的哑桩：那个
/// 永不回调，controller 恒 null，测不了推送计数）。
class RecordingInAppWebViewPlatform extends InAppWebViewPlatform {
  RecordingInAppWebViewPlatform(this.harness);
  final RecordingWebViewHarness harness;

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    return _RecordingWebViewWidget(params, harness);
  }
}

class _RecordingWebViewWidget extends PlatformInAppWebViewWidget {
  _RecordingWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
    this.harness,
  ) : super.implementation(params);
  final RecordingWebViewHarness harness;

  @override
  Widget build(BuildContext context) =>
      _RecordingWebViewLifecycle(params: params, harness: harness);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) {
    throw UnimplementedError(
      'controllerFromPlatform is not used by the recording fake',
    );
  }

  @override
  void dispose() {}
}

class _RecordingWebViewLifecycle extends StatefulWidget {
  const _RecordingWebViewLifecycle({
    required this.params,
    required this.harness,
  });
  final PlatformInAppWebViewWidgetCreationParams params;
  final RecordingWebViewHarness harness;

  @override
  State<_RecordingWebViewLifecycle> createState() =>
      _RecordingWebViewLifecycleState();
}

class _RecordingWebViewLifecycleState
    extends State<_RecordingWebViewLifecycle> {
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    // 模拟真实平台视图：挂载后（帧末）才异步回调 onWebViewCreated → onLoadStop，
    // 与生产时序一致（loadStop 之后才允许 evaluateJavascript）。State 跨 rebuild
    // 存活、只发一次——宿主重建不等于换了一个新 WebView。
    WidgetsBinding.instance.addPostFrameCallback((_) => _fireLifecycle());
  }

  void _fireLifecycle() {
    if (!mounted || _fired) return;
    _fired = true;
    widget.harness.attach(widget.params);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _RecordingPlatformController extends PlatformInAppWebViewController {
  _RecordingPlatformController(this.harness)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 0),
      );
  final RecordingWebViewHarness harness;

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    harness.scripts.add(source);
    if (harness.blockViewportInjection &&
        source.contains('--fushi-popup-viewport-width')) {
      final Completer<dynamic> pending = Completer<dynamic>();
      harness.pendingViewportInjection = pending;
      return pending.future;
    }
    if (harness.failViewportInjection &&
        source.contains('--fushi-popup-viewport-width')) {
      throw StateError('viewport JS rejected');
    }
    return null;
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    harness.handlers[handlerName] = callback;
  }

  @override
  void dispose({bool isKeepAlive = false}) {}
}

// ───────────────────────── 测试替身 / 组装 ─────────────────────────

/// 本桩会让推送真正执行到 buildPopupSettingsJs，prefsRepo 未初始化的 late getter
/// 必须全部盖掉（对照既有 base_source_page 测试 fake，只是多盖注入路径的键）。
class PushDedupAppModel extends AppModel {
  PushDedupAppModel({this.results = const <DictionaryEntry>[]})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _PushDedupAppModelTheme();
  }

  final List<DictionaryEntry> results;

  // ── 弹窗布局 / 搜索路径（照抄既有 base_source_page 测试 fake）──
  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];
  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);
  // BUG-717 ③：可变，供「偏好翻转 → 静态段重发」用例驱动 memo 失效。
  bool collapseDictionariesValue = false;

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    return DictionarySearchResult(searchTerm: query.rawTerm, entries: results);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _PushDedupAppModelPrefs
            ? prefsRepo
            : _PushDedupAppModelPrefs(prefsRepo, this),
      );
}

/// [PushDedupAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _PushDedupAppModelPrefs extends PreferencesRepository {
  _PushDedupAppModelPrefs(super.base, this._app) : super.sharing();

  final PushDedupAppModel _app;

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;

  // ── _pushResults / buildPopupSettingsJs 真跑到的注入 getter ──
  @override
  double get dictionaryFontSize => 16;

  // BUG-1026：buildPopupStaticSettingsJs 现注入 popupWheelSpeed；本 fake 的 prefsRepo 为
  // null（记录桩不初始化偏好），须与其它注入 getter 一样直接给常量，否则真 getter 走
  // prefsRepo! 抛 Null check 使整个 _pushResults 中断（pushCount 归零）。
  @override
  double get popupWheelSpeed => 1.0;

  @override
  bool get popupInstantScroll => false;

  @override
  double get popupInstantScrollWheelStep => 0.5;

  @override
  double get popupInstantScrollTouchStep => 0.25;

  // BUG-2284：与 popupInstantScroll 同批新增的注入项；本 fake 的 prefsRepo 为 null，
  // 不覆写就会在 _pushResults 里抛 null check，pushCount 归零。
  @override
  bool get compactGlossaries => false;

  @override
  bool get dictionaryUnifiedStyle => true;

  @override
  bool get deduplicatePitchAccents => false;

  @override
  bool get harmonicFrequency => false;

  @override
  bool get showExpressionTags => false;

  @override
  bool get popupNavButtons => true;

  @override
  bool get collapseDictionaries => _app.collapseDictionariesValue;

  @override
  Map<String, String> get customDictCSS => const <String, String>{};

  @override
  String get globalDictCSS => '';
}

/// [PushDedupAppModel] 覆写的 [ThemeNotifier] 成员。
/// 弹窗经 `themeProvider` 读它，那边要监听。
class _PushDedupAppModelTheme extends Fake
    with ChangeNotifier
    implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// 持有可变结果的盒子（配合 [MutableResultPopupWebView]）。
class ResultHolder {
  ResultHolder(this.value);
  DictionarySearchResult value;
}

/// widget.result 可变的测试替身：换结果对象但不重建 widget（didUpdateWidget 不跑、
/// 不触发它的常规推送），把 refreshCurrentResult 的「补推安全网」分支单独暴露出来。
class MutableResultPopupWebView extends DictionaryPopupWebView {
  MutableResultPopupWebView({required this.holder, super.key})
    : super(result: holder.value, host: testPopupHost());
  final ResultHolder holder;

  @override
  DictionarySearchResult get result => holder.value;
}

DictionarySearchResult makeResult(String term) => DictionarySearchResult(
  searchTerm: term,
  entries: <DictionaryEntry>[
    DictionaryEntry(
      dictionaryName: 'd',
      word: term,
      reading: 'よみ',
      meaning: '"def"',
    ),
  ],
);

Widget wrapPopup({required AppModel appModel, required Widget popup}) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: Center(child: SizedBox(width: 320, height: 400, child: popup)),
        ),
      ),
    ),
  );
}

// ───────────────────────── 宿主（base_source_page）harness ─────────────────────────

class DedupHostPage extends BaseSourcePage {
  const DedupHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<DedupHostPage> createState() => DedupHostPageState();
}

class DedupHostPageState extends BaseSourcePageState<DedupHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  /// 阅读器查词路径：先查词填充（隐藏），高亮完成后再 showDeferredPopup reveal。
  Future<void> deferredSearch(String term) => searchDictionaryResult(
    searchTerm: term,
    selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
    deferDisplay: true,
  );

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: SizedBox.expand()),
        buildDictionary(),
      ],
    );
  }
}

Widget buildDedupHostApp({
  required AppModel appModel,
  required GlobalKey<DedupHostPageState> hostKey,
}) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: Scaffold(body: DedupHostPage(key: hostKey)),
      ),
    ),
  );
}

/// 查词浮层的加载盖板（[FushiDeferredLoading]）当前是否在盖。
Finder _activeLoadingCover() =>
    find.byWidgetPredicate((Widget w) => w is FushiDeferredLoading && w.active);
