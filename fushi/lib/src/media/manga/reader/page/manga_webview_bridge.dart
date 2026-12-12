/// 漫画阅读页正文 WebView 的消息分派（L4 拆漫画页 State 第三轮）：页内 JS 经
/// `callHandler` 回报的全部消息在这里注册、解码、分派到各子对象。
///
/// 原先是 `_MangaFushiPageState._buildWebViewSurface` 的 `onWebViewCreated` 里那十几个
/// `addJavaScriptHandler` 和 `_registerSelectionHandlers`，以及只服务它们的状态
/// （`_menuDismiss`、`_imageTransformFailureLogged`、debug 命中胶囊的三个字段）。
/// WebView 本身（设置、资源拦截、加载 / 进程死亡回调）仍由页面构造；页面在
/// `onWebViewCreated` 里调一次 [MangaWebViewBridge.install]。
///
/// 分派去向：输入桥（翻页键 / 平移键 / 命令键 / 鼠标键、气泡放大 / 聚焦）→
/// [MangaReaderInputController]；空白点按、滚动收起 → [MangaReaderChromeController]；
/// 页内指针活动 → [MangaStudySession]；右键菜单、长按页图、中键跳句 →
/// [MangaPageActionsController]；选词、翻页、滚动、缩放、卷页跟手、文档就绪这些
/// 动页面状态的 → [MangaWebViewBridgeHost]。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:fushi/src/media/manga/manga_overlay_html.dart'
    show kMangaDocumentReadyHandler;
import 'package:fushi/src/media/manga/manga_view_prefs.dart'
    show kMangaZoomMaxPercent, kMangaZoomMinPercent;
import 'package:fushi/src/media/manga/reader/page/manga_page_actions_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show contextMenuButtonNumberMatches;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';
import 'package:material_ui/material_ui.dart' show debugPrint;

/// debug 命中胶囊要显示的页内证据（release 下恒为 null）。
typedef MangaWebViewDebugHit = ({
  String orientation,
  String? character,
  String? selected,
});

/// 消息分派要页面接手的那几类：动页面状态的翻页 / 滚动 / 缩放 / 选词 / 卷页 /
/// 文档就绪，以及焦点回收与重建。
abstract interface class MangaWebViewBridgeHost {
  /// 页面还挂着（`State.mounted`）。
  bool get webViewHostAlive;

  /// debug 命中证据变了：页面重建（debug 胶囊跟着换）。
  void webViewHostChanged();

  /// 阅读设置面板开着：滚动收起界面此时不响应。
  bool get webViewHostSettingsOpen;

  /// 指针已让原生 WebView 夺走 OS 焦点：收回来（否则此后方向键翻页全部失效）。
  void webViewHostReclaimFocus();

  /// OCR 文字命中后的选词 payload（[controllerLookup] 是手柄查词模式的令牌）。
  Future<void> webViewHostSelection(
    ReaderSelectionData data, {
    Object? controllerLookup,
  });

  /// 卷页跟手：JS 手势转发的手指位置。
  void webViewHostPageCurlDrag(List<dynamic> args);

  /// JS 手势机报的翻页方向（'next' / 'prev'，页序语义）。
  Future<void> webViewHostTurn(String direction);

  /// 进行中的那一轮翻页 drain 完成（连滑时本次入队立即返回，步数要等那一轮消费）。
  Future<void> get webViewHostTurnsIdle;

  /// 页内捏合 / Ctrl+滚轮报的本次会话缩放倍率（已夹到合法范围）。
  void webViewHostZoomReported(int percent);

  /// webtoon 滚动报告（更新 fraction / 页码，绝不重载）。
  Future<void> webViewHostScroll(String payloadJson);

  /// 窗口文档就绪（文档脚本跑完就发，不等页图）。
  Future<void> webViewHostDocumentReady(InAppWebViewController controller);
}

/// 漫画正文 WebView 的 JS → Dart 消息的唯一注册点。
class MangaWebViewBridge {
  MangaWebViewBridge({
    required MangaWebViewBridgeHost host,
    required FushiShortcutRegistry registry,
    required MangaReaderInputController input,
    required MangaReaderChromeController chrome,
    required MangaStudySession study,
    required MangaPageActionsController actions,
  }) : _host = host,
       _registry = registry,
       _input = input,
       _chrome = chrome,
       _study = study,
       _actions = actions;

  final MangaWebViewBridgeHost _host;
  final FushiShortcutRegistry _registry;
  final MangaReaderInputController _input;
  final MangaReaderChromeController _chrome;
  final MangaStudySession _study;
  final MangaPageActionsController _actions;

  /// 右键菜单盖在整页 WebView 上：macOS 上点 WebView 的事件到不了菜单遮罩，由页内
  /// JS 回报鼠标按下来关菜单（反馈 U_8sCB0h_f）；不叠加由 showFushiMenu 自己保证。
  final WebViewMenuDismissBridge _menuDismiss = WebViewMenuDismissBridge();

  /// 裁白边读像素失败已记过日志（见 `onMangaImageTransformUnavailable`）。
  bool _imageTransformFailureLogged = false;

  String? _debugOcrHitOrientation;
  String? _debugOcrHitCharacter;
  String? _debugOcrSelectedText;

  /// debug 命中胶囊的页内证据；页内还没报过命中时为 null。
  MangaWebViewDebugHit? get debugHit {
    final String? orientation = _debugOcrHitOrientation;
    if (orientation == null) return null;
    return (
      orientation: orientation,
      character: _debugOcrHitCharacter,
      selected: _debugOcrSelectedText,
    );
  }

  /// 拆页：交还菜单遮罩桥。
  void dispose() => _menuDismiss.detach();

  /// 在新建的 [controller] 上注册全部消息。每个 WebView（含死亡守卫重建出的新
  /// WebView）只调一次。
  void install(InAppWebViewController controller) {
    // ERRATA H2/C1：唯一的 onTextSelected 注册点。
    _registerSelectionHandler(controller);
    // 空白 tap 本身是 no-op；但指针已让原生 WebView 夺走 OS 焦点，焦点回收
    // 必须做，否则此后方向键翻页全部失效。
    controller.addJavaScriptHandler(
      handlerName: 'onTapEmpty',
      callback: (List<dynamic> _) {
        _host.webViewHostReclaimFocus();
        _chrome.toggleFloatingChrome();
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaBubbleZoom',
      callback: _input.onBubbleZoom,
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaBubbleFocus',
      callback: _input.onBubbleFocus,
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaReaderHide',
      callback: (List<dynamic> args) {
        if (!_host.webViewHostAlive ||
            _host.webViewHostSettingsOpen ||
            args.isEmpty ||
            args.first is! bool) {
          return;
        }
        _chrome.onReaderScrollHide(args.first as bool);
      },
    );
    // 裁白边要读像素；跨域无 CORS 的页图读不了，JS 侧保持原尺寸显示（安全
    // 降级），这里只负责留痕，否则「开了裁边却没裁」无从排查。每本书记一次。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaImageTransformUnavailable',
      callback: (List<dynamic> args) {
        if (_imageTransformFailureLogged) return;
        _imageTransformFailureLogged = true;
        ErrorLogService.instance.log(
          'MangaFushiPage.imageTransformUnavailable',
          StateError(
            'crop borders unavailable: '
            '${args.isEmpty ? 'unknown' : args.first}',
          ),
          StackTrace.current,
        );
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaOcrHitDebug',
      callback: (List<dynamic> args) {
        if (!kDebugMode || args.isEmpty || args[0] is! String) return;
        try {
          final Map<String, dynamic> data =
              jsonDecode(args[0] as String) as Map<String, dynamic>;
          if (!_host.webViewHostAlive) return;
          _debugOcrHitOrientation = data['orientation']?.toString() ?? '';
          _debugOcrHitCharacter = data['text']?.toString() ?? '';
          _host.webViewHostChanged();
        } catch (_) {
          // Debug-only evidence must never affect lookup.
        }
      },
    );
    // 卷页跟手（JS 手势转发手指位置，manga_fushi/page_curl.part.dart）。
    controller.addJavaScriptHandler(
      handlerName: 'onPageCurlDrag',
      callback: (List<dynamic> args) => _host.webViewHostPageCurlDrag(args),
    );
    // 翻页：JS 手势机报方向（'next'/'prev'，页序语义），Dart 推进 spread。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaTurn',
      callback: (List<dynamic> args) {
        if (args.isEmpty) return null;
        // 手势/滚轮翻页经原生 WebView 触发，指针已夺焦：翻完把键盘收回，
        // 否则「滑一下之后方向键就不灵了」（与阅读器 BUG-136 同源）。
        _host.webViewHostReclaimFocus();
        // 返回 Future：桥在它完成后才答复 JS 的 callHandler Promise。横滑跟手
        // 松手后靠这个答复判断「Dart 换没换页」，没换才回弹（BUG-3219）。
        // 还要等进行中的那一轮 drain：连滑时本次 enqueue 会立即返回，步数要等
        // 那一轮才消费（见 [MangaTurnQueue.whenIdle]）。
        return _host
            .webViewHostTurn(args[0] as String)
            .then((void _) => _host.webViewHostTurnsIdle);
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaNavigationKey',
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return;
        _input.handleBridgeToken(
          args[0] as String,
          repeat: args.length > 1 && args[1] == true,
        );
      },
    );
    // 平移桥（第二座，允许连发）。回调与翻页桥同一个——token 一律走
    // InputBinding.deserialize + 注册表解析，动作由绑定决定而不是由桥决定。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaPanKey',
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return;
        _input.handleBridgeToken(args[0] as String);
      },
    );
    // 命令键桥（第四座，键表按当前绑定生成）。回调同样汇进
    // [MangaReaderInputController.handleBridgeToken]，动作由绑定决定。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaCommandKey',
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return;
        _input.handleBridgeToken(args[0] as String);
      },
    );
    // 鼠标桥（第三座，只在指针归 WebView 的平台安装）。回调同样汇进
    // [MangaReaderInputController.handleBridgeToken]——它按 token 先试 MouseBinding 再试
    // InputBinding，动作由绑定决定而不是由桥决定。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaMouseButton',
      // 回传布尔值：页内鼠标桥的按住连发据此决定继续还是停（false = 不连发）。
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return false;
        return _input.handleBridgeToken(
          args[0] as String,
          repeat: args.length > 1 && args[1] == true,
        );
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onMangaContextMenu',
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return;
        // BUG-2111：页内 JS 那一路仍然硬判 `e.button === 2`，因为漫画的右键还兼着
        // 「缩放态下按住拖拽平移」（rightDrag），换键会牵连那半边。所以归属判据补在
        // 这里：右键若已经被别的漫画动作占用，菜单让位——否则一次右键既翻页又弹菜单，
        // 正是本 bug 在漫画页的形态。判据与 Flutter 那二十余处入口是同一个函数。
        if (!contextMenuButtonNumberMatches(
          registry: _registry,
          button: 2,
          surface: ShortcutSurface.manga,
        )) {
          return;
        }
        unawaited(_actions.showContextMenu(args[0] as String));
      },
    );
    // 非左键、非右键按下（中键 / 侧键）带落点回传：「跳到点击句」只有页内 JS
    // 拿得到点在哪句上，所以它恒走这条路，各平台都装（与小说阅读器的
    // `onPointerSeek` 同构）；是不是这个动作由 [MangaPageActionsController.onPointerSeek]
    // 按绑定判。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaPointerSeek',
      callback: (List<dynamic> args) {
        if (args.length < 2 || args[1] is! String) return;
        final int button = (args[0] as num?)?.toInt() ?? -1;
        if (button < 0) return;
        _actions.onPointerSeek(button, args[1] as String);
      },
    );
    _menuDismiss.attach(controller);
    // 触屏长按页图：与右键菜单同一条 JS 桥，但只在触摸主触点上触发（鼠标
    // 仍走上面的右键菜单）。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaPageLongPress',
      callback: (List<dynamic> args) {
        if (args.isEmpty || args[0] is! String) return;
        unawaited(_actions.onPageLongPress(args[0] as String));
      },
    );
    controller.addJavaScriptHandler(
      // 只同步会话状态，不写默认缩放偏好（BUG-2782）。
      handlerName: 'onMangaZoomChanged',
      callback: (List<dynamic> args) {
        if (args.isEmpty) return;
        final int? value = switch (args[0]) {
          final num number => number.round(),
          final String text => int.tryParse(text),
          _ => null,
        };
        if (value == null) return;
        _host.webViewHostZoomReported(
          value.clamp(kMangaZoomMinPercent, kMangaZoomMaxPercent),
        );
      },
    );
    // 页内指针 / 滚轮输入（捏合缩放、拖动平移、双击缩放…，JS 侧已节流）：只喂
    // 学习计时空闲门，见 [MangaStudySession.touch]。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaUserActivity',
      callback: (List<dynamic> _) => _study.touch(),
    );
    // webtoon 滚动报告：更新 fraction/页码（绝不重载）。
    controller.addJavaScriptHandler(
      handlerName: 'onMangaScroll',
      callback: (List<dynamic> args) {
        if (args.isEmpty) return;
        unawaited(_host.webViewHostScroll(args[0] as String));
      },
    );
    // 窗口文档就绪（BUG-5495）：文档脚本跑完就发，不等页图。onLoadStop 要等
    // load 事件——首屏 ±1 跨页的 eager 页图经 shouldInterceptRequest 逐张取完、
    // 按显示宽度转码完才到；Android 上这一段常常超过 5～10 秒，导航锁一直挂着，
    // 翻页全被挡住。就绪收尾只碰 DOM（键桥、平移、OCR 命中层），不需要页图。
    controller.addJavaScriptHandler(
      handlerName: kMangaDocumentReadyHandler,
      callback: (List<dynamic> _) => _host.webViewHostDocumentReady(controller),
    );
  }

  /// 注册**全工程唯一**的 `onTextSelected` Dart handler（ERRATA H2）。触发它的
  /// pointerup 监听内嵌且仅存在于 `mangaWindowDocument`（L3），这里绝不注册第二个
  /// pointerup。payload 解码成 [ReaderSelectionData] 交页面的选词入口，镜像
  /// reader_fushi 的现代形态（webview.part.dart）。
  void _registerSelectionHandler(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'onTextSelected',
      callback: (List<dynamic> args) async {
        if (args.isEmpty) return;
        try {
          final Map<String, dynamic> payload =
              jsonDecode(args[0] as String) as Map<String, dynamic>;
          final ReaderSelectionData data = ReaderSelectionData.fromJson(
            payload,
          );
          if (kDebugMode && _host.webViewHostAlive) {
            _debugOcrSelectedText = data.text;
            _host.webViewHostChanged();
          }
          await _host.webViewHostSelection(
            data,
            controllerLookup: payload['controllerLookup'],
          );
        } catch (e, stack) {
          ErrorLogService.instance.log('MangaFushi.onTextSelected', e, stack);
          debugPrint('[MangaFushi] onTextSelected error: $e');
        }
      },
    );
  }
}
