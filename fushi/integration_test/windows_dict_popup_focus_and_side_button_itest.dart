// 任务 A + 任务 B 的 Windows 真机（真 WebView2 + 真 Win32 消息）验证。
//
// 覆盖两件纯 widget test 测不到的真 Windows 行为：
//   1. 任务 B（多层嵌套查词弹窗 Esc 退到 L0 死锁）：
//      真 3 层嵌套 DictionaryPopupWebView（真 WebView2），用真 Win32 鼠标左键点进 L2
//      WebView2 正文让 Chromium 子 HWND 真实拿走 OS 键盘焦点（GetGUIThreadInfo.hwndFocus
//      离开 FLUTTERVIEW），然后连续注入 3 次真 Win32 Esc：
//      - 对照轮（no-reclaim，把 NativeSurfaceFocusArbiter.requestViewFocus 临时置空）：
//        验证 L2 退入 parkedRealms 后 OS 焦点卡死在停驻的 WebView2 上、后续 Esc 失效；
//      - 修复轮（with-reclaim，现行实现）：
//        验证每层离屏都把 OS 焦点交回 FLUTTERVIEW，连续 3 次真 Esc 逐层关净 3→2→1→0。
//   2. 任务 A（视频页根 Overlay 拓扑 + videoDismissDict 绑鼠标后退侧键 Mouse3）：
//      通过真 Win32 WM_XBUTTONDOWN(XBUTTON1) / WM_XBUTTONUP 投递给 FLUTTERVIEW，
//      实测全部 4 种组合（单层 L0 / 嵌套 L2 且 WebView2 持 OS 焦点 × 光标在弹窗正文 / 光标在
//      barrier），并加测 globalBack 同绑 Mouse3 时只关一层弹窗、不弹出视频路由。
//
// 运行：
//   .\tool\run_windows_itest.ps1 -Visible integration_test/windows_dict_popup_focus_and_side_button_itest.dart
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show FlutterView;

import 'package:ffi/ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/native_surface_focus_arbiter.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/startup/test_environment.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');
final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

final int Function() _getCurrentProcessId = _kernel32
    .lookupFunction<Uint32 Function(), int Function()>('GetCurrentProcessId');
final int Function(int, int, Pointer<Utf16>, Pointer<Utf16>) _findWindowEx =
    _user32.lookupFunction<
      IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
      int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
    >('FindWindowExW');
final int Function(int, Pointer<Uint32>) _getWindowThreadProcessId = _user32
    .lookupFunction<
      Uint32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetWindowThreadProcessId');
final int Function(int, Pointer<Uint8>) _getGuiThreadInfo = _user32
    .lookupFunction<
      Int32 Function(Uint32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>)
    >('GetGUIThreadInfo');
final int Function(int, Pointer<Utf16>, int) _getClassName = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Utf16>, Int32),
      int Function(int, Pointer<Utf16>, int)
    >('GetClassNameW');
final int Function(int, int) _getAncestor = _user32
    .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
      'GetAncestor',
    );
final int Function() _getForegroundWindow = _user32
    .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');
final int Function(int) _setForegroundWindow = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'SetForegroundWindow',
    );
final int Function(int, int) _getWindowLongPtr = _user32
    .lookupFunction<IntPtr Function(IntPtr, Int32), int Function(int, int)>(
      'GetWindowLongPtrW',
    );
final int Function(int, int, int) _setWindowLongPtr = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, Int32, IntPtr),
      int Function(int, int, int)
    >('SetWindowLongPtrW');
final void Function(int, int, int, int) _keybdEvent = _user32
    .lookupFunction<
      Void Function(Uint8, Uint8, Uint32, IntPtr),
      void Function(int, int, int, int)
    >('keybd_event');
final int Function(int, int, int, int) _postMessage = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('PostMessageW');

const int _gwlExStyle = -20;
const int _wsExNoActivate = 0x08000000;
const int _vkEscape = 0x1B;
const int _vkMenu = 0x12;
const int _keyeventfKeyUp = 0x0002;
const int _wmKeyDown = 0x0100;
const int _wmKeyUp = 0x0101;
const int _wmMouseMove = 0x0200;
const int _wmLButtonDown = 0x0201;
const int _wmLButtonUp = 0x0202;
const int _wmXButtonDown = 0x020B;
const int _wmXButtonUp = 0x020C;
const int _mkLButton = 0x0001;
const int _mkXButton1 = 0x0020;
const int _xButton1 = 0x0001;

String _className(int hwnd) {
  if (hwnd == 0) return '-';
  final Pointer<Utf16> buf = calloc<Uint16>(256).cast<Utf16>();
  try {
    _getClassName(hwnd, buf, 256);
    return buf.toDartString();
  } finally {
    calloc.free(buf);
  }
}

int _pidOf(int hwnd) {
  final Pointer<Uint32> pid = calloc<Uint32>();
  try {
    _getWindowThreadProcessId(hwnd, pid);
    return pid.value;
  } finally {
    calloc.free(pid);
  }
}

int _threadOf(int hwnd) => _getWindowThreadProcessId(hwnd, nullptr);

int _mainWindow() {
  final int me = _getCurrentProcessId();
  final Pointer<Utf16> cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  try {
    int h = 0;
    while (true) {
      h = _findWindowEx(0, h, cls, nullptr);
      if (h == 0) return 0;
      if (_pidOf(h) == me) return h;
    }
  } finally {
    calloc.free(cls);
  }
}

int _flutterViewWindow(int mainHwnd) {
  final Pointer<Utf16> cls = 'FLUTTERVIEW'.toNativeUtf16();
  try {
    return _findWindowEx(mainHwnd, 0, cls, nullptr);
  } finally {
    calloc.free(cls);
  }
}

int _focusOfThread(int thread) {
  final Pointer<Uint8> info = calloc<Uint8>(72);
  try {
    info.cast<Uint32>().value = 72;
    if (_getGuiThreadInfo(thread, info) == 0) return -1;
    return (info + 16).cast<IntPtr>().value;
  } finally {
    calloc.free(info);
  }
}

String _describe(int hwnd) {
  if (hwnd <= 0) return 'hwnd=$hwnd';
  final List<String> chain = <String>[];
  int h = hwnd;
  for (int i = 0; i < 6 && h != 0; i++) {
    chain.add(_className(h));
    h = _getAncestor(h, 1);
  }
  final bool own = _pidOf(hwnd) == _getCurrentProcessId();
  return 'hwnd=0x${hwnd.toRadixString(16)} class=${_className(hwnd)} '
      'ownPid=$own chain=${chain.join(" < ")}';
}

int _packClientPoint(int x, int y) => ((y & 0xFFFF) << 16) | (x & 0xFFFF);

void _log(String line) {
  debugPrint(line);
  final Directory? docs = fushiTestDirectory('app-documents');
  if (docs == null) return;
  File(
    p.join(docs.path, 'windows_dict_popup_probe.txt'),
  ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
}

Future<void> _pumpFor(WidgetTester tester, Duration d) async {
  final Stopwatch sw = Stopwatch()..start();
  while (sw.elapsed < d) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

DictionarySearchResult _fakeResult(String term) => DictionarySearchResult(
  searchTerm: term,
  entries: <DictionaryEntry>[
    DictionaryEntry(
      word: term,
      reading: term,
      meaning: '测试释义 $term：这是一段足够长的占位词典正文，确保 WebView2 正常排版并可点击获焦。',
    ),
  ],
);

/// 精确复刻 VideoFushiPage 的根 Overlay 查词浮层拓扑与快捷键派发链。
class _VideoTopologyHostPage extends ConsumerStatefulWidget {
  const _VideoTopologyHostPage({required this.appModel, super.key});

  final AppModel appModel;

  @override
  ConsumerState<_VideoTopologyHostPage> createState() =>
      _VideoTopologyHostPageState();
}

class _VideoTopologyHostPageState extends ConsumerState<_VideoTopologyHostPage>
    with DictionaryPageMixin {
  final DictionaryPopupController _popup = DictionaryPopupController(
    lowMemory: false,
  );
  final FocusNode _pageFocusNode = FocusNode(debugLabel: 'video-itest-page');
  OverlayEntry? _popupOverlayEntry;
  final List<String> tokenLog = <String>[];
  int pageKeyDismissCount = 0;

  @override
  AppModel get mixinAppModel => widget.appModel;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  @override
  ModuleId? get lookupHostModule => ModuleId.video;

  @override
  void dropLookupPauseMark() {}

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.video;

  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions => <ShortcutAction>{
    ...ShortcutAction.actionsForScope(ShortcutScope.video),
    ShortcutAction.globalBack,
  };

  int get visibleLayerCount =>
      _popup.entries.where((DictionaryPopupEntry e) => e.visible).length;

  int get parkedRealmCount => _popup.parkedRealms.length;

  void openSingleLayer() {
    setState(() {
      _popup.beginTop(
        term: '単語L0',
        rect: const Rect.fromLTWH(80, 80, 40, 24),
        reuseWarmSlot: true,
        replaceStack: true,
        visible: true,
        initialResult: _fakeResult('単語L0'),
      );
    });
    _syncOverlay();
  }

  void openThreeLayers() {
    setState(() {
      _popup.beginTop(
        term: '単語L0',
        rect: const Rect.fromLTWH(80, 80, 40, 24),
        reuseWarmSlot: true,
        replaceStack: true,
        visible: true,
        initialResult: _fakeResult('単語L0'),
      );
      final DictionaryPopupEntry l1 = _popup.pushChild(
        term: '単語L1',
        rect: const Rect.fromLTWH(160, 120, 40, 24),
        parentIndex: 0,
        visible: true,
      );
      _popup.fillResult(l1, result: _fakeResult('単語L1'), allLoaded: true);
      final DictionaryPopupEntry l2 = _popup.pushChild(
        term: '単語L2',
        rect: const Rect.fromLTWH(240, 160, 40, 24),
        parentIndex: 1,
        visible: true,
      );
      _popup.fillResult(l2, result: _fakeResult('単語L2'), allLoaded: true);
    });
    _syncOverlay();
  }

  void clearAllPopups() {
    if (_popup.entries.isNotEmpty) {
      setState(() => _popup.dismissAt(0));
    }
    _syncOverlay();
  }

  void _popNestedPopupAt(int index) {
    if (index < 0) return;
    setState(() => _popup.dismissAt(index));
    _syncOverlay();
  }

  void _dismissTopVisiblePopup() {
    final int top = _popup.lastVisibleIndex;
    if (top >= 0) _popNestedPopupAt(top);
  }

  @override
  bool onDictionaryPopupInputToken(String token) {
    tokenLog.add(token);
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: widget.appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.video,
    );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    _dismissTopVisiblePopup();
    return true;
  }

  void _syncOverlay() {
    if (!mounted) return;
    if (_popupOverlayEntry != null) {
      _popupOverlayEntry!.markNeedsBuild();
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final OverlayEntry entry = OverlayEntry(builder: _buildPopupOverlay);
    _popupOverlayEntry = entry;
    overlay.insert(entry);
  }

  Widget _wrapPopupHoverProbe(Widget child) =>
      lookupOverlayHitClaim(child: MouseRegion(opaque: false, child: child));

  Widget _buildPopupOverlay(BuildContext overlayContext) {
    if (!mounted) return const SizedBox.shrink();
    return LookupOverlayNavigator(
      child: FushiAppUiScaleNeutralizer(
        child: Theme(
          data: Theme.of(overlayContext),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Size screen = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              return Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  if (shouldShowLookupDismissBarrier(
                    hasVisiblePopup: _popup.hasVisiblePopup,
                    isSearching: _popup.isSearchingUi,
                    hiddenByDialog: lookupPopupHiddenByDialog,
                  ))
                    Positioned.fill(
                      child: lookupOverlayHitClaim(
                        child: MouseRegion(
                          opaque: false,
                          child: LookupDismissBarrier(
                            onTapDismiss: (Offset _) => _popNestedPopupAt(0),
                            onSwipeDismiss: _dismissTopVisiblePopup,
                            swipeEnabled: false,
                            sensitivity: 0.5,
                            shortcutSurface: dictionaryPopupInputSurface,
                            onNonPrimaryButtonDown:
                                onDismissBarrierNonPrimaryButton,
                          ),
                        ),
                      ),
                    ),
                  for (int i = 0; i < _popup.entries.length; i++)
                    buildNestedPopupLayer(
                      index: i,
                      screen: screen,
                      controller: _popup,
                      wrapContent: _wrapPopupHoverProbe,
                      onPush:
                          (
                            String _,
                            Rect __,
                            List<FushiRubySpan> ___,
                            String ____,
                          ) async => 0,
                      onPop: _popNestedPopupAt,
                    ),
                  ...buildParkedRealmLayers(screen: screen, controller: _popup),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _popupOverlayEntry?.remove();
    _popupOverlayEntry?.dispose();
    _popupOverlayEntry = null;
    _pageFocusNode.dispose();
    _popup.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _pageFocusNode,
      autofocus: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final ShortcutAction? action = widget.appModel.shortcutRegistry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            event.logicalKey,
            modifiers: activeModifierKeys(),
          ),
        );
        if (action == ShortcutAction.videoDismissDict ||
            action == ShortcutAction.globalBack) {
          if (_popup.hasVisiblePopup) {
            pageKeyDismissCount++;
            _dismissTopVisiblePopup();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: const Scaffold(
        body: Center(child: Text('video-topology-itest-host')),
      ),
    );
  }
}

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows 真 WebView2：嵌套 Esc OS 焦点回收（任务 B）+ 视频 Mouse3 侧键四组合（任务 A）', (
    WidgetTester tester,
  ) async {
    final bool prevPropagate = binding.shouldPropagateDevicePointerEvents;
    binding.shouldPropagateDevicePointerEvents = true;
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = await readyAppModel(tester);
    await _pumpFor(tester, const Duration(seconds: 1));

    final int main = _mainWindow();
    final int flutterView = _flutterViewWindow(main);
    final int thread = _threadOf(main);
    final int previousForeground = _getForegroundWindow();
    _log(
      '[dict-win-itest] main=${_describe(main)} '
      'flutterView=${_describe(flutterView)} thread=$thread',
    );
    expect(main, isNot(0), reason: '应找到本进程主窗');
    expect(flutterView, isNot(0), reason: '应找到 FLUTTERVIEW 子窗');

    _setWindowLongPtr(
      main,
      _gwlExStyle,
      _getWindowLongPtr(main, _gwlExStyle) & ~_wsExNoActivate,
    );
    bool ensureForeground() {
      if (_getForegroundWindow() == main) return true;
      _keybdEvent(_vkMenu, 0, 0, 0);
      _keybdEvent(_vkMenu, 0, _keyeventfKeyUp, 0);
      _setForegroundWindow(main);
      return _getForegroundWindow() == main;
    }

    String logFocus(String label) {
      final int f = _focusOfThread(thread);
      final int fg = _getForegroundWindow();
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      final String line =
          '[dict-win-itest] $label os=${_describe(f)} '
          'isFlutterView=${f == flutterView} fg=${fg == main} '
          'flutterPrimary=${primary?.debugLabel}';
      _log(line);
      return line;
    }

    double dpr() => tester.view.devicePixelRatio;

    void sendWin32LeftClick(Offset logicalPos) {
      final int px = (logicalPos.dx * dpr()).round();
      final int py = (logicalPos.dy * dpr()).round();
      final int lp = _packClientPoint(px, py);
      _log(
        '[dict-win-itest] Win32 LClick logical=$logicalPos phys=($px,$py) dpr=${dpr()}',
      );
      _postMessage(flutterView, _wmMouseMove, 0, lp);
      _postMessage(flutterView, _wmLButtonDown, _mkLButton, lp);
      _postMessage(flutterView, _wmLButtonUp, 0, lp);
    }

    void sendWin32BackSideButton(Offset logicalPos) {
      final int px = (logicalPos.dx * dpr()).round();
      final int py = (logicalPos.dy * dpr()).round();
      final int lp = _packClientPoint(px, py);
      final int downWParam = (_xButton1 << 16) | _mkXButton1;
      final int upWParam = _xButton1 << 16;
      _log(
        '[dict-win-itest] Win32 XBUTTON1 logical=$logicalPos phys=($px,$py) dpr=${dpr()}',
      );
      _postMessage(flutterView, _wmMouseMove, 0, lp);
      _postMessage(flutterView, _wmXButtonDown, downWParam, lp);
      _postMessage(flutterView, _wmXButtonUp, upWParam, lp);
    }

    void sendWin32Escape() {
      if (_getForegroundWindow() == main) {
        _log('[dict-win-itest] Win32 ESC via keybd_event');
        _keybdEvent(_vkEscape, 0x01, 0, 0);
        _keybdEvent(_vkEscape, 0x01, _keyeventfKeyUp, 0);
        return;
      }
      final int f = _focusOfThread(thread);
      _log('[dict-win-itest] Win32 ESC via PostMessage->${_className(f)}');
      _postMessage(f, _wmKeyDown, _vkEscape, 0x00010001);
      _postMessage(f, _wmKeyUp, _vkEscape, 0xC0010001);
    }

    // 诊断钩子：记录 Flutter 实际收到的每一次鼠标 PointerDownEvent（验证 Win32 XBUTTON1
    // 经 Flutter engine 是否真的带 kBackMouseButton 到达 Dart）。
    final List<String> pointerDownEvents = <String>[];
    void pointerObserver(PointerEvent event) {
      if (event is PointerDownEvent) {
        final String rec =
            'ptr=${event.pointer} kind=${event.kind.name} '
            'buttons=0x${event.buttons.toRadixString(16)} pos=${event.position}';
        pointerDownEvents.add(rec);
        _log('[dict-win-itest] Dart PointerDown: $rec');
      }
    }

    GestureBinding.instance.pointerRouter.addGlobalRoute(pointerObserver);

    // 绑定 Mouse3 到 videoDismissDict，globalBack 保留默认（Escape / Alt+Left）。
    final ShortcutBindingSet oldVideoDismiss = appModel.shortcutRegistry
        .bindingsFor(ShortcutAction.videoDismissDict);
    final ShortcutBindingSet oldGlobalBack = appModel.shortcutRegistry
        .bindingsFor(ShortcutAction.globalBack);
    appModel.shortcutRegistry.updateBinding(
      ShortcutAction.videoDismissDict,
      oldVideoDismiss.copyWith(
        mouseBindings: const <MouseBinding>[MouseBinding(3)],
      ),
    );

    final GlobalKey<_VideoTopologyHostPageState> hostKey =
        GlobalKey<_VideoTopologyHostPageState>();
    unawaited(
      appModel.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (BuildContext _) =>
              _VideoTopologyHostPage(key: hostKey, appModel: appModel),
        ),
      ),
    );
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(hostKey.currentState, isNotNull, reason: '测试宿主页应挂载成功');
    _log('[dict-win-itest] foregroundOk=${ensureForeground()}');

    final _VideoTopologyHostPageState host = hostKey.currentState!;

    List<Rect> visiblePopupRects() {
      final Size winSize =
          tester.view.physicalSize / tester.view.devicePixelRatio;
      final Rect screenRect = Offset.zero & winSize;
      final List<Rect> out = <Rect>[];
      for (final Element el in find.byType(DictionaryPopupLayer).evaluate()) {
        final RenderObject? ro = el.renderObject;
        if (ro is! RenderBox || !ro.hasSize) continue;
        final Rect r = ro.localToGlobal(Offset.zero) & ro.size;
        if (r.overlaps(screenRect)) out.add(r);
      }
      return out;
    }

    Rect topPopupRect() {
      final List<Rect> visible = visiblePopupRects();
      expect(visible, isNotEmpty, reason: '屏上应至少存在一层可见 DictionaryPopupLayer');
      return visible.last;
    }

    /// 找一个不在任何可见弹窗矩形内、且在窗口可视区内的 barrier 点。
    Offset safeBarrierPoint() {
      final Size winSize =
          tester.view.physicalSize / tester.view.devicePixelRatio;
      final List<Rect> popupRects = visiblePopupRects();
      final List<Offset> candidates = <Offset>[
        Offset(winSize.width - 30, winSize.height - 30),
        Offset(30, winSize.height - 30),
        Offset(winSize.width - 30, 80),
        const Offset(20, 80),
      ];
      for (final Offset c in candidates) {
        if (!popupRects.any((Rect r) => r.contains(c))) return c;
      }
      return Offset(winSize.width - 15, winSize.height - 15);
    }

    /// 点击顶层可见弹窗的 WebView 正文中心（避开顶部 44px 工具栏），使真 WebView2 拿走 OS 焦点。
    Future<void> focusTopWebViewByWin32Click() async {
      for (int attempt = 0; attempt < 4; attempt++) {
        final Rect r = topPopupRect();
        final Offset bodyPoint = Offset(r.center.dx, r.top + (r.height * 0.65));
        sendWin32LeftClick(bodyPoint);
        await _pumpFor(tester, const Duration(milliseconds: 1000));
        if (_focusOfThread(thread) != flutterView) break;
      }
    }

    final void Function(FlutterView) realRequest =
        NativeSurfaceFocusArbiter.requestViewFocus;

    try {
      // =====================================================================
      // 场景 1（任务 B）：真 WebView2 3 层嵌套 Esc 退到 L0 — 对照 + 修复
      // =====================================================================
      final Map<String, List<int>> taskBCounts = <String, List<int>>{};
      for (final String mode in <String>['no-reclaim', 'with-reclaim']) {
        int reclaimCalls = 0;
        NativeSurfaceFocusArbiter.requestViewFocus = mode == 'with-reclaim'
            ? (FlutterView v) {
                reclaimCalls++;
                realRequest(v);
              }
            : (FlutterView _) => reclaimCalls++;

        host.openThreeLayers();
        await _pumpFor(tester, const Duration(seconds: 3));
        expect(host.visibleLayerCount, 3, reason: '$mode: 应先打开 3 层嵌套弹窗');
        _log(
          '[dict-win-itest] TaskB/$mode webviews=${find.byType(InAppWebView).evaluate().length}',
        );

        ensureForeground();
        await focusTopWebViewByWin32Click();
        logFocus('TaskB/$mode 00-after-click-L2');
        expect(
          _focusOfThread(thread),
          isNot(flutterView),
          reason:
              '$mode: 前提——点击真 WebView2 后 OS 键盘焦点必须离开 FLUTTERVIEW 进入 Chromium 子窗',
        );

        final List<int> afterCounts = <int>[];
        for (int step = 1; step <= 3; step++) {
          sendWin32Escape();
          await _pumpFor(tester, const Duration(milliseconds: 800));
          afterCounts.add(host.visibleLayerCount);
          logFocus(
            'TaskB/$mode 0$step-after-esc visible=${host.visibleLayerCount} '
            'parked=${host.parkedRealmCount} reclaimCalls=$reclaimCalls',
          );
        }
        taskBCounts[mode] = afterCounts;
        host.clearAllPopups();
        await _pumpFor(tester, const Duration(milliseconds: 500));
      }
      _log('[dict-win-itest] TaskB SUMMARY: $taskBCounts');
      NativeSurfaceFocusArbiter.requestViewFocus = realRequest;

      expect(
        taskBCounts['with-reclaim'],
        <int>[2, 1, 0],
        reason:
            '任务 B 修复后，真 WebView2 持 OS 焦点状态下连按 3 次真 Win32 Esc 必须逐层关净 3→2→1→0',
      );
      expect(
        _focusOfThread(thread),
        flutterView,
        reason: '全部弹窗退屏后 OS 键盘焦点必须回到 FLUTTERVIEW',
      );

      // =====================================================================
      // 场景 2（任务 A）：videoDismissDict 绑 Mouse3，真 Win32 WM_XBUTTONDOWN 四组合
      // =====================================================================

      // 组合 1：单层 L0，光标在弹窗正文
      host.openSingleLayer();
      await _pumpFor(tester, const Duration(seconds: 2));
      expect(host.visibleLayerCount, 1);
      final Rect l0Body = topPopupRect();
      sendWin32BackSideButton(
        Offset(l0Body.center.dx, l0Body.top + l0Body.height * 0.65),
      );
      await _pumpFor(tester, const Duration(milliseconds: 600));
      _log(
        '[dict-win-itest] TaskA combo1 (L0 + popup body) visible=${host.visibleLayerCount}',
      );
      expect(
        host.visibleLayerCount,
        0,
        reason: '任务 A 组合 1：单层 L0 光标在弹窗正文按真 Win32 Mouse3 必须关闭弹窗',
      );

      // 组合 2：单层 L0，光标在 barrier（弹窗外）
      host.openSingleLayer();
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(host.visibleLayerCount, 1);
      sendWin32BackSideButton(safeBarrierPoint());
      await _pumpFor(tester, const Duration(milliseconds: 600));
      _log(
        '[dict-win-itest] TaskA combo2 (L0 + barrier) visible=${host.visibleLayerCount}',
      );
      expect(
        host.visibleLayerCount,
        0,
        reason: '任务 A 组合 2：单层 L0 光标在 barrier 按真 Win32 Mouse3 必须关闭弹窗',
      );

      // 组合 3：嵌套 3 层且 WebView2 持 OS 焦点，光标在弹窗正文连按 3 次
      host.openThreeLayers();
      await _pumpFor(tester, const Duration(seconds: 2));
      expect(host.visibleLayerCount, 3);
      ensureForeground();
      await focusTopWebViewByWin32Click();
      logFocus('TaskA combo3 after-click-L2');
      final List<int> combo3Steps = <int>[];
      for (int step = 1; step <= 3; step++) {
        final Rect r = topPopupRect();
        sendWin32BackSideButton(Offset(r.center.dx, r.top + r.height * 0.65));
        await _pumpFor(tester, const Duration(milliseconds: 600));
        combo3Steps.add(host.visibleLayerCount);
      }
      _log(
        '[dict-win-itest] TaskA combo3 (nested + popup body) steps=$combo3Steps',
      );
      expect(combo3Steps, <int>[
        2,
        1,
        0,
      ], reason: '任务 A 组合 3：嵌套 L2 持焦时在弹窗正文按真 Win32 Mouse3 必须逐层关净');

      // 组合 4：嵌套 3 层且 WebView2 持 OS 焦点，光标在 barrier 连按 3 次
      host.openThreeLayers();
      await _pumpFor(tester, const Duration(seconds: 2));
      expect(host.visibleLayerCount, 3);
      ensureForeground();
      await focusTopWebViewByWin32Click();
      logFocus('TaskA combo4 after-click-L2');
      final List<int> combo4Steps = <int>[];
      for (int step = 1; step <= 3; step++) {
        sendWin32BackSideButton(safeBarrierPoint());
        await _pumpFor(tester, const Duration(milliseconds: 600));
        combo4Steps.add(host.visibleLayerCount);
      }
      _log(
        '[dict-win-itest] TaskA combo4 (nested + barrier) steps=$combo4Steps',
      );
      expect(combo4Steps, <int>[
        2,
        1,
        0,
      ], reason: '任务 A 组合 4：嵌套 L2 持焦时在 barrier 按真 Win32 Mouse3 必须逐层关净');

      // =====================================================================
      // 场景 3（任务 A + D1 交互）：globalBack 也绑了 Mouse3 时，按侧键只关一层不退页
      // =====================================================================
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.globalBack,
        oldGlobalBack.copyWith(
          mouseBindings: const <MouseBinding>[MouseBinding(3)],
        ),
      );
      host.openThreeLayers();
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(host.visibleLayerCount, 3);
      final Rect rBody = topPopupRect();
      sendWin32BackSideButton(
        Offset(rBody.center.dx, rBody.top + rBody.height * 0.65),
      );
      await _pumpFor(tester, const Duration(milliseconds: 500));
      expect(host.visibleLayerCount, 2, reason: '弹窗正文按 Mouse3 应只关顶层 L2');
      expect(
        find.byType(_VideoTopologyHostPage),
        findsOneWidget,
        reason: '弹窗认领指针后，外层 globalBack 不得把视频路由 pop 掉',
      );

      sendWin32BackSideButton(safeBarrierPoint());
      await _pumpFor(tester, const Duration(milliseconds: 500));
      expect(host.visibleLayerCount, 1, reason: 'barrier 按 Mouse3 应只关顶层 L1');
      expect(
        find.byType(_VideoTopologyHostPage),
        findsOneWidget,
        reason: 'barrier 认领指针后，外层 globalBack 不得把视频路由 pop 掉',
      );

      _log(
        '[dict-win-itest] ALL PASSED! tokens=${host.tokenLog} '
        'pointerDownCount=${pointerDownEvents.length}',
      );
    } finally {
      binding.shouldPropagateDevicePointerEvents = prevPropagate;
      NativeSurfaceFocusArbiter.requestViewFocus = realRequest;
      GestureBinding.instance.pointerRouter.removeGlobalRoute(pointerObserver);
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.videoDismissDict,
        oldVideoDismiss,
      );
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.globalBack,
        oldGlobalBack,
      );
      if (hostKey.currentState != null && hostKey.currentState!.mounted) {
        hostKey.currentState!.clearAllPopups();
      }
      if (previousForeground != 0) _setForegroundWindow(previousForeground);
    }
  });
}
