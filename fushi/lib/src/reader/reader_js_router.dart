import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/reader/reader_bridge_capability.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

/// 页面处理一条已解码的事件；返回值原样交回 JS（`emit` 的 Promise 兑现值）。
typedef ReaderJsEventSink = FutureOr<Object?> Function(ReaderJsEvent event);

/// 对 WebView 求值一段脚本（router 释放悬停背压用；测试里替换）。
typedef ReaderJsEvaluate = Future<void> Function(String source);

/// 阅读器 WebView → Dart 事件的**唯一**落地点（每个 [ReaderJsSurface] 一个实例）。
///
/// * 文档身份：每次宿主装载一份新文档（章节 `loadUrl`、spread / 歌词 `loadData`）先
///   [beginDocument] 铸一个 doc id，写进那份文档的 `fushiBridge`；JS 发的每条事件末尾
///   都带信封 `{doc, gen}`。router 只放行 doc 等于当前文档的事件——被替换掉的文档晚到的
///   事件在结构上进不来（BUG-2399 / BUG-3798 那一类不再逐个 handler 补代次校验）。同一
///   文档内的导航（无缝换章、文档内重锚）不换 doc，事件照常放行；导航代次在信封的 `gen`
///   里，需要它的事件（[ReaderJsGenerationEvent]）自己读。
/// * 注册：[attach] 是阅读器里唯一调用 `addJavaScriptHandler` 的地方，按
///   [ReaderJsEvent.specsFor] 注册该表面的全部事件。
/// * 悬停查词背压：[ReaderTextSelected.hoverSeq] 非空时，页面处理完（成功、失败、异常都
///   算）由 router 对**发出它的那个 WebView** 求值 `__fushiHoverLookupSettled(seq)`，
///   正文与歌词共用这一份（JS 侧的悬停循环同样只有 `selection.js` 一份）。
///
/// * 能力（BUG-5635）：带 [capability] 的表面（正文：不可信的书内脚本与引擎同处一个 realm），
///   登记为 [ReaderJsEventOrigin.pageInput] / `pageActivation` 的事件只以
///   [WebViewBridgeCapability.handlerName] 的秘密名字注册，JS 侧经文档起始闭包的网关转发
///   （[readerBodyEventBridgeScript]）；书内脚本直调公开名什么也不发生。
final class ReaderJsRouter {
  ReaderJsRouter(
    this.surface, {
    required ReaderJsEventSink onEvent,
    this.capability,
  }) : _onEvent = onEvent;

  final ReaderJsSurface surface;
  final ReaderJsEventSink _onEvent;

  /// 本表面的秘密 handler 能力；null = 全部按公开名注册（歌词：文档只有阅读器自己的 HTML）。
  final WebViewBridgeCapability? capability;

  int _lastDocument = 0;
  int? _currentDocument;

  /// 当前文档的 id；null = 没有可接收事件的文档（尚未装载 / 已退役）。
  int? get currentDocument => _currentDocument;

  /// 宿主开始装载一份新文档：铸新 id 并设为当前，此前所有文档的事件从此一律丢弃。
  int beginDocument() => _currentDocument = ++_lastDocument;

  /// 当前文档作废（例如退出歌词模式）：之后到达的任何事件都丢弃，直到下一次
  /// [beginDocument]。
  void retireDocument() => _currentDocument = null;

  /// 装进当前文档的 `fushiBridge` 安装脚本（[gen] 是文档装载时的导航代次）。
  String bridgeScript({required int doc, required int gen}) =>
      capability == null
      ? webViewEventBridgeScript(envelope: (doc: doc, gen: gen))
      : readerBodyEventBridgeScript(doc: doc, gen: gen);

  /// 在 [controller] 上注册本表面的全部事件。WebView 换代（renderer 死亡重建）时对新
  /// controller 再调一次。
  void attach(InAppWebViewController controller) {
    Future<void> evaluate(String source) =>
        controller.evaluateJavascript(source: source).then((_) {});
    final WebViewBridgeCapability? capability = this.capability;
    for (final ReaderJsEventSpec spec in ReaderJsEvent.specsFor(surface)) {
      if (capability != null && spec.origin.gate != null) {
        // 网关转发：参数是一整张位置参数表（含末尾信封），见 webViewEventBridgeScript。
        controller.addJavaScriptHandler(
          handlerName: capability.handlerName(spec.name),
          callback: (List<dynamic> args) {
            final Object? positional = args.isEmpty ? null : args.first;
            if (args.length != 1 || positional is! List) return null;
            return dispatch(spec.name, positional, evaluate: evaluate);
          },
        );
        continue;
      }
      controller.addJavaScriptHandler(
        handlerName: spec.name,
        callback: (List<dynamic> args) =>
            dispatch(spec.name, args, evaluate: evaluate),
      );
    }
  }

  /// 一条原始消息的处理：剥信封 → 丢过期文档 → 解码 → 交页面 → 释放悬停背压。
  ///
  /// 页面回调在本方法里**同步**开始执行（第一处 await 之前），与改动前各 handler 直接
  /// 跑回调体的时序一致。
  FutureOr<Object?> dispatch(
    String name,
    List<dynamic> raw, {
    required ReaderJsEvaluate evaluate,
  }) {
    final ReaderJsEventSpec? spec = _spec(name);
    if (spec == null) return null;
    final ({List<Object?> args, ReaderJsEnvelope envelope})? split =
        ReaderJsEnvelope.split(raw);
    if (split == null) {
      ErrorLogService.instance.logDiagnostic(
        'ReaderJsRouter.${surface.name}',
        '$name without envelope dropped',
      );
      return null;
    }
    if (split.envelope.doc != _currentDocument) return null;
    final ReaderJsEvent? event;
    try {
      event = spec.decode(split.args, split.envelope);
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderJsRouter.${surface.name}.$name',
        e,
        stack,
      );
      return null;
    }
    if (event == null) return null;
    final int? hoverSeq = event is ReaderTextSelected ? event.hoverSeq : null;
    if (hoverSeq == null) return _deliver(name, event);
    return _deliverThenSettle(name, event, hoverSeq, evaluate);
  }

  FutureOr<Object?> _deliver(String name, ReaderJsEvent event) {
    final FutureOr<Object?> result;
    try {
      result = _onEvent(event);
    } catch (e, stack) {
      _logFailure(name, e, stack);
      return null;
    }
    if (result is Future<Object?>) return _awaitLogged(name, result);
    return result;
  }

  /// 页面处理的异步失败记日志、回 JS null。不用 `catchError`：处理方返回的
  /// Future 运行时类型可能更窄（如 `Future<bool>`），它的错误处理器不能回 null。
  Future<Object?> _awaitLogged(String name, Future<Object?> result) async {
    try {
      return await result;
    } catch (e, stack) {
      _logFailure(name, e, stack);
      return null;
    }
  }

  Future<Object?> _deliverThenSettle(
    String name,
    ReaderJsEvent event,
    int seq,
    ReaderJsEvaluate evaluate,
  ) async {
    try {
      return await _deliver(name, event);
    } finally {
      // 悬停查词背压的宿主侧显式释放：不只靠 emit 的 Promise（平台弄丢回包时悬停查词
      // 会永久卡死）。fire-and-forget：半销毁 WebView 上 eval 抛错时那份 JS 上下文也已
      // 作废，没有要释放的东西，记一条日志即可。
      unawaited(
        Future<void>.sync(
          () => evaluate(hoverLookupSettledScript(seq)),
        ).catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log(
            'ReaderJsRouter.${surface.name}.hoverLookupSettle',
            e,
            stack,
          );
        }),
      );
    }
  }

  void _logFailure(String name, Object e, StackTrace stack) {
    ErrorLogService.instance.log(
      'ReaderJsRouter.${surface.name}.$name',
      e,
      stack,
    );
  }

  ReaderJsEventSpec? _spec(String name) {
    for (final ReaderJsEventSpec spec in ReaderJsEvent.specsFor(surface)) {
      if (spec.name == name) return spec;
    }
    return null;
  }

  /// 释放 JS 侧在等的那一次悬停查词（序号对不上时 JS 侧忽略）。
  static String hoverLookupSettledScript(int seq) =>
      'window.__fushiHoverLookupSettled && '
      'window.__fushiHoverLookupSettled($seq)';
}
