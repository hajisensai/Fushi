import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';
import '../helpers/dart_decl_ast.dart';

/// flutter_inappwebview_windows fork native 源码合并守卫
/// （inappwebview-windows-native），合并自：
///   - process_exit_gate_guard_test.dart（TODO-618 fix3）
///   - webview2_disable_external_drop_guard_test.dart（TODO-648 / BUG-361）
///   - wgc_capture_lifecycle_log_guard_test.dart（TODO-506）
/// 各守卫保持独立 test() 块（保失败隔离），断言逐字搬运。放在 fushi/test/ 下
/// 是因为 _read 的双候选相对路径（'packages/...' 与 '../packages/...'）依赖从
/// 仓库根或 fushi/ 运行。本机无 MSVC 不能编译该 native fork，由 CI 编译验证；
/// 源码扫描守卫保证逻辑不回退。
String _read(List<String> candidates, String name) {
  final File? file = candidates
      .map(File.new)
      .cast<File?>()
      .firstWhere((File? f) => f != null && f.existsSync(), orElse: () => null);
  expect(file, isNotNull, reason: '$name not found');
  return file!.readAsStringSync();
}

String _readTextureBridgeSource() {
  final File? file =
      <String>[
            'packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
            '../packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
          ]
          .map(File.new)
          .cast<File?>()
          .firstWhere(
            (File? f) => f != null && f.existsSync(),
            orElse: () => null,
          );
  expect(file, isNotNull, reason: 'texture_bridge.cc not found');
  return file!.readAsStringSync();
}

final RegExp _eventPattern = RegExp(r'\bevt=([^\s]+)');
final RegExp _poolPattern = RegExp(r'\bpool=([^\s]+)');
final RegExp _generationPattern = RegExp(r'\bgeneration=(\d+)');

const Set<String> _bannedLifecycleEvents = <String>{
  'retire-defer-fail',
  'remove-before-close-fail',
  'remove-before-close-closed-unexpected',
  'retire-remove-closed',
  'remove-before-close-start',
  'remove-before-close-done',
  'handler-release-done',
};

const List<String> _requiredClosureEvents = <String>[
  'worker-stop-start',
  'worker-stop-joined',
  'worker-stop-done',
  'session-close-done',
  'pool-close-done',
  'retire-register-done',
];

class _PoolClosure {
  _PoolClosure(this.pool, this.generation);

  final String pool;
  final String generation;
  final Map<String, int> eventIndexes = <String, int>{};
}

bool _isValidWgcLifecycleLog(String log) {
  final Map<String, _PoolClosure> closures = <String, _PoolClosure>{};
  final List<String> lines = log
      .split(RegExp(r'\r?\n'))
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .toList();

  for (int i = 0; i < lines.length; i += 1) {
    final String line = lines[i];
    final String? event = _eventPattern.firstMatch(line)?.group(1);
    if (event == null) {
      continue;
    }
    if (_bannedLifecycleEvents.contains(event) ||
        line.contains('defer_enqueue=0')) {
      return false;
    }

    if (!_requiredClosureEvents.contains(event)) {
      continue;
    }
    final String? pool = _poolPattern.firstMatch(line)?.group(1);
    final String? generation = _generationPattern.firstMatch(line)?.group(1);
    if (pool == null || generation == null) {
      return false;
    }
    final String key = '$pool#$generation';
    closures
            .putIfAbsent(key, () => _PoolClosure(pool, generation))
            .eventIndexes[event] =
        i;
  }

  if (closures.isEmpty) {
    return false;
  }
  for (final _PoolClosure closure in closures.values) {
    int previous = -1;
    for (final String event in _requiredClosureEvents) {
      final int? index = closure.eventIndexes[event];
      if (index == null || index <= previous) {
        return false;
      }
      previous = index;
    }
  }
  return true;
}

void main() {
  /// TODO-618 fix3 守卫：native 退出态总闸（g_process_exiting）。
  ///
  /// 断言：
  ///   1. texture_bridge.h 声明跨 TU 的 SetProcessExiting/IsProcessExiting。
  ///   2. texture_bridge.cc 定义 std::atomic<bool> g_process_exiting，且
  ///      DeliverFrameLocked 的帧上报回调 frame_available_() 之前存在退出态短路
  ///      早返回。
  ///   3. in_app_webview_manager.cpp 的 prepareForProcessExit 入口在
  ///      webViews.clear() 之前调 SetProcessExiting()（早返回闸门必须在任何
  ///      teardown 之前置位）。
  group('process exit gate (TODO-618 fix3)', () {
    test(
      'TODO-618 fix3: native process-exit master gate short-circuits frame reports',
      () {
        final String header = _read(<String>[
          'packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.h',
          '../packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.h',
        ], 'texture_bridge.h');
        final String bridge = _read(<String>[
          'packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
          '../packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
        ], 'texture_bridge.cc');
        final String manager = _read(<String>[
          'packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp',
          '../packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp',
        ], 'in_app_webview_manager.cpp');

        // 1) 头文件跨 TU 声明（external linkage）。
        expect(
          header.contains('void SetProcessExiting() noexcept'),
          isTrue,
          reason: 'process-exit master gate setter must be declared in header',
        );
        expect(
          header.contains('bool IsProcessExiting() noexcept'),
          isTrue,
          reason: 'process-exit master gate getter must be declared in header',
        );

        // 2) cc 定义进程级 atomic 总闸。
        expect(
          bridge.contains('std::atomic<bool> g_process_exiting'),
          isTrue,
          reason: 'process-exit master gate must be a std::atomic<bool>',
        );
        expect(
          bridge.contains('void SetProcessExiting() noexcept'),
          isTrue,
          reason: 'SetProcessExiting must be defined in texture_bridge.cc',
        );
        expect(
          bridge.contains('bool IsProcessExiting() noexcept'),
          isTrue,
          reason: 'IsProcessExiting must be defined in texture_bridge.cc',
        );

        // 3) 帧上报短路：DeliverFrameLocked 内 IsProcessExiting() 早返回必须在
        //    frame_available_() 之前（退出态一律不再向引擎推帧），且既有
        //    frame_available_() 调用未被删除（不回退）。
        final String pumpBody = methodBody(
          bridge,
          'void TextureBridge::DeliverFrameLocked(',
        );
        final int exitGate = pumpBody.indexOf('if (IsProcessExiting())');
        final int frameReport = pumpBody.indexOf('frame_available_()');
        expect(
          exitGate,
          greaterThanOrEqualTo(0),
          reason:
              'DeliverFrameLocked must short-circuit when process is exiting',
        );
        expect(
          frameReport,
          greaterThan(exitGate),
          reason:
              'IsProcessExiting() early-return must guard the frame_available_() call',
        );
        // 短路使用早返回，不得退化成只记日志后继续推帧。
        final String afterGate = balancedBlockFrom(pumpBody, exitGate);
        expect(exitGate + afterGate.length, lessThan(frameReport));
        expect(
          afterGate.contains('return;'),
          isTrue,
          reason:
              'exit gate must return early, not fall through to frame report',
        );

        // 4) prepareForProcessExit 入口在 webViews.clear() 之前置位总闸。
        final String prepareBody = methodBody(
          manager,
          'void InAppWebViewManager::prepareForProcessExit()',
        );
        final int setExit = prepareBody.indexOf('SetProcessExiting()');
        final int clearWebViews = prepareBody.indexOf('webViews.clear()');
        expect(
          setExit,
          greaterThanOrEqualTo(0),
          reason: 'prepareForProcessExit must arm the master gate',
        );
        expect(
          clearWebViews,
          greaterThan(setExit),
          reason:
              'SetProcessExiting() must run before webViews.clear() / any teardown',
        );

        // manager.cpp 必须 include texture_bridge.h 才能看到 SetProcessExiting 声明。
        expect(
          manager.contains(
            '#include "../custom_platform_view/texture_bridge.h"',
          ),
          isTrue,
          reason: 'manager must include texture_bridge.h for SetProcessExiting',
        );
      },
    );
  });

  /// TODO-648 / BUG-361 源码守卫：vendored fork `flutter_inappwebview_windows`
  /// 的 WebView2 控制器初始化路径必须显式 `put_AllowExternalDrop(FALSE)`。
  ///
  /// 根因（已验真）：WebView2 运行时默认 `AllowExternalDrop=TRUE`，会在**宿主主窗口**
  /// HWND 上注册自己的 `IDropTarget`（让 OS 文件能拖进网页），抢占 desktop_drop 的整窗
  /// 单点 `RegisterDragDrop`。WebView2 关闭时（`~InAppWebView` -> `Close()`）`RevokeDragDrop`
  /// 自己的 target 但**不恢复** desktop_drop 的 → 主 HWND 无有效 `IDropTarget` → 拖 .epub
  /// 进书架显示「禁止」光标（瞬态：开过 reader/查词 WebView 才触发，重启恢复）。
  ///
  /// 修复不变量：在 fork 的 WebView2 控制器初始化路径（`InAppWebView::prepare`）QI 拿
  /// `ICoreWebView2Controller4` 后显式 `put_AllowExternalDrop(FALSE)`，使 WebView2 不在宿主
  /// 窗口注册 drop target，desktop_drop 主 HWND 注册全程不被抢占。本守卫扫源码钉死这条，
  /// 防回归把它退回 WebView2 的默认 TRUE。
  group('WebView2 AllowExternalDrop (TODO-648 / BUG-361)', () {
    test('TODO-648/BUG-361: fork WebView2 controller init disables AllowExternalDrop '
        'so desktop_drop keeps the host HWND drop registration', () {
      final List<String> sourceCandidates = <String>[
        'packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview.cpp',
        '../packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview.cpp',
      ];
      final File? sourceFile = sourceCandidates
          .map(File.new)
          .cast<File?>()
          .firstWhere(
            (File? f) => f != null && f.existsSync(),
            orElse: () => null,
          );
      expect(sourceFile, isNotNull, reason: 'in_app_webview.cpp 未找到');

      final String src = sourceFile!.readAsStringSync();

      // 修复说明注释必须保留 BUG-361 / TODO-648 标识，钉住根因与修复契约。
      expect(
        src.contains('BUG-361'),
        isTrue,
        reason: '修复说明注释应保留 BUG-361，标识 WebView2 抢占主窗口 drop 注册根因',
      );

      // 必须显式关闭 AllowExternalDrop（默认 TRUE 是根因，不关就回归）。
      expect(
        src.contains('put_AllowExternalDrop(FALSE)'),
        isTrue,
        reason:
            'WebView2 控制器初始化必须显式 put_AllowExternalDrop(FALSE)，否则默认 TRUE '
            '会在宿主主窗口注册 IDropTarget，关闭后留主 HWND 无有效 drop target -> 禁止光标',
      );

      // AllowExternalDrop 在 ICoreWebView2Controller4，必须经 QueryInterface 拿到再调，
      // 老 Runtime 无该接口时 QI 失败应静默跳过（不崩）。
      expect(
        src.contains('ICoreWebView2Controller4'),
        isTrue,
        reason: 'put_AllowExternalDrop 在 ICoreWebView2Controller4，必须 QI 拿到该接口',
      );

      // 守卫调用位置：必须落在控制器初始化路径（prepare），且 QI 成功才调（容错）。
      final int prepareIdx = src.indexOf('void InAppWebView::prepare(');
      expect(
        prepareIdx,
        greaterThanOrEqualTo(0),
        reason: 'AllowExternalDrop 必须在 InAppWebView::prepare 控制器初始化路径设置',
      );
      final int qiIdx = src.indexOf(
        'IID_PPV_ARGS(&webViewController4)',
        prepareIdx,
      );
      expect(
        qiIdx,
        greaterThan(prepareIdx),
        reason: 'prepare 内必须 QueryInterface 拿 ICoreWebView2Controller4',
      );
      final int dropIdx = src.indexOf('put_AllowExternalDrop(FALSE)', qiIdx);
      expect(
        dropIdx,
        greaterThan(qiIdx),
        reason: 'put_AllowExternalDrop(FALSE) 必须在 QueryInterface 成功之后调用',
      );
    });
  });

  /// TODO-506 WGC capture lifecycle log 守卫：attribution 事件可见性 +
  /// 取帧线程 retire 排序（StopFrameWorkerLocked 先于 finalize、无 FrameArrived
  /// handler-stack 路径残留）+ 行为型日志校验器夹具（拒绝旧事件驱动负样本、
  /// 接受 per-pool 成功闭包序列）。
  group('WGC capture lifecycle log (TODO-506)', () {
    test(
      'TODO-506 active WGC pool logs carry enough attribution to explain skips',
      () {
        final String src = _readTextureBridgeSource();

        for (final String event in <String>[
          'start-skip-running',
          'surface-size-changed',
          'frame-first-success',
          'frame-needs-update',
          'frame-noop',
          'worker-start',
          'worker-stop-start',
          'worker-stop-joined',
          'worker-stop-done',
          'recreate-skip-fits',
        ]) {
          expect(
            src.contains('WgcLog::Write("$event"'),
            isTrue,
            reason: 'TODO-506 must make $event visible in WGC.captureLog',
          );
        }

        final String startBody = methodBody(src, 'bool TextureBridge::Start()');
        expect(
          startBody.contains('BridgeStateDetail'),
          isTrue,
          reason:
              'start/start-skip-running must use the shared attribution detail builder',
        );
        for (final String field in <String>[
          'GenerationDetail',
          'pool_size',
          'capture_item_size',
          'needs_update',
          'bridge',
        ]) {
          expect(
            src.contains(field),
            isTrue,
            reason: 'start/start-skip-running log must include $field',
          );
        }

        final String recreateBody = methodBody(
          src,
          'bool TextureBridge::RecreateFramePoolLocked()',
        );
        expect(
          recreateBody.contains('current_size'),
          isTrue,
          reason: 'recreate-skip-fits must log current capture item size',
        );
        expect(
          recreateBody.contains('lifetime_size'),
          isTrue,
          reason:
              'recreate-skip-fits must log existing frame-pool lifetime size',
        );

        final String frameBody = methodBody(
          src,
          'void TextureBridge::DeliverFrameLocked(',
        );
        expect(
          frameBody.contains('FrameHandlerDetail'),
          isTrue,
          reason:
              'DeliverFrameLocked must use the shared frame attribution detail builder',
        );
        for (final String field in <String>[
          'GenerationDetail',
          'in_handler',
          'retiring',
          'has_frame',
          'needs_update',
        ]) {
          expect(
            src.contains(field),
            isTrue,
            reason: 'DeliverFrameLocked low-frequency logs must include $field',
          );
        }
      },
    );

    test(
      'WGC retire joins the frame worker before closing capture resources',
      () {
        final String src = _readTextureBridgeSource();
        final String retireBody = methodBody(
          src,
          'void TextureBridge::RetireFramePoolLocked(',
        );

        expect(
          retireBody.contains('StopFrameWorkerLocked(lifetime, reason)'),
          isTrue,
          reason:
              'retire must stop and join the frame worker before finalizing',
        );
        expect(
          retireBody.contains('TryEnqueue'),
          isFalse,
          reason:
              'FrameArrived handler-stack defer is not part of the frame worker path',
        );
        expect(
          src.contains('add_FrameArrived'),
          isFalse,
          reason: 'default WGC path must not subscribe to FrameArrived',
        );
        expect(
          src.contains('WgcLog::Write("retire-defer-fail"'),
          isFalse,
          reason: 'retire-defer-fail belongs to the removed handler-stack path',
        );
        expect(
          src.contains('defer_enqueue=0'),
          isFalse,
          reason:
              'frame worker path must not use handler-stack enqueue fallback',
        );
      },
    );

    test(
      'WGC lifecycle log fixture rejects old event-driven negative events',
      () {
        const String userFailureLog = '''
2026-06-17T11:00:00.000Z tid=42 evt=create-pool pool=0xABC generation=9
2026-06-17T11:00:00.100Z tid=42 evt=retire pool=0xABC reason=recreate
2026-06-17T11:00:00.101Z tid=42 evt=remove-before-close-start pool=0xABC generation=9
2026-06-17T11:00:00.102Z tid=42 evt=handler-release-done pool=0xABC generation=9
2026-06-17T11:00:00.104Z tid=42 evt=session-close-done pool=0xABC generation=9
2026-06-17T11:00:00.105Z tid=42 evt=pool-close-done pool=0xABC generation=9
2026-06-17T11:00:00.106Z tid=42 evt=retire-register-done pool=0xABC generation=9
''';

        expect(_isValidWgcLifecycleLog(userFailureLog), isFalse);
      },
    );

    test('WGC lifecycle log fixture accepts per-pool successful closure', () {
      const String successLog = '''
2026-06-17T11:00:00.000Z tid=42 evt=create-pool pool=0xABC generation=9
2026-06-17T11:00:00.100Z tid=42 evt=retire pool=0xABC reason=recreate
2026-06-17T11:00:00.101Z tid=42 evt=worker-stop-start pool=0xABC generation=9 reason=recreate
2026-06-17T11:00:00.102Z tid=42 evt=worker-stop-joined pool=0xABC generation=9
2026-06-17T11:00:00.103Z tid=42 evt=worker-stop-done pool=0xABC generation=9
2026-06-17T11:00:00.104Z tid=42 evt=session-close-done pool=0xABC generation=9 hr=0x00000000
2026-06-17T11:00:00.105Z tid=42 evt=pool-close-done pool=0xABC generation=9 hr=0x00000000
2026-06-17T11:00:00.106Z tid=42 evt=retire-register-done pool=0xABC generation=9
''';

      expect(_isValidWgcLifecycleLog(successLog), isTrue);
    });
  });

  // BUG-5186: minimizing / hiding the main window left composition-mode
  // WebView2 proxy windows (Chrome_WidgetWin_1) hit-testable on the desktop,
  // swallowing clicks. Host visibility is synced from the top-level window;
  // the WS_CHILD host (BUG-3871) is positioned in Flutter-view client pixels.
  group('composition host visibility and position (BUG-5186)', () {
    const String pkg = 'packages/flutter_inappwebview_windows/windows';
    String readPkg(String rel) =>
        _read(<String>['$pkg/$rel', '../$pkg/$rel'], rel);

    test('manager forwards top-level show/hide/minimize without consuming '
        'messages, never caches registration-time visibility, and '
        'unregisters', () {
      final String hdr = readPkg('in_app_webview/in_app_webview_manager.h');
      final String src = readPkg('in_app_webview/in_app_webview_manager.cpp');
      final String ctor = methodBody(
        src,
        'InAppWebViewManager::InAppWebViewManager(',
      );
      final String delegate = balancedBlockFrom(
        ctor,
        ctor.indexOf('host_window_proc_delegate_id_ ='),
      );
      expect(delegate, contains('RegisterTopLevelWindowProcDelegate('));
      // WM_WINDOWPOSCHANGED is the one message every show / hide / minimize /
      // restore goes through (window_manager eats WM_SIZE SIZE_MINIMIZED).
      expect(delegate, contains('WM_WINDOWPOSCHANGED'));
      expect(delegate, contains('SWP_HIDEWINDOW'));
      expect(delegate, contains('IsIconic'));
      // A child of the Flutter view moves with the top-level window; WM_MOVE
      // duplicated WM_WINDOWPOSCHANGED on every drag step.
      expect(delegate, isNot(contains('WM_MOVE')));
      // Observe only: never swallow the main window's messages.
      expect(delegate, contains('return std::nullopt;'));
      expect(
        RegExp(r'return\s+(0|TRUE|FALSE|\d+)\s*;').hasMatch(delegate),
        isFalse,
      );

      // Plugins register before the main window is shown, so a cached
      // registration-time flag would start every WebView hidden.
      expect(hdr, isNot(contains('host_window_visible_')));
      final String create = methodBody(
        src,
        'void InAppWebViewManager::createInAppWebView(',
      );
      expect(
        'setHostWindowVisible(isHostWindowVisible())'.allMatches(create).length,
        2,
        reason: 'keepAlive reuse and fresh create both read live host state',
      );

      final String visitors = methodBody(
        src,
        'void InAppWebViewManager::forEachManagedWebView(',
      );
      expect(visitors, contains('keepAliveWebViews'));

      final String dtor = methodBody(
        src,
        'InAppWebViewManager::~InAppWebViewManager()',
      );
      expect(
        dtor,
        contains(
          'UnregisterTopLevelWindowProcDelegate(host_window_proc_delegate_id_)',
        ),
      );
    });

    test('WebView visibility = host visible AND not paused', () {
      final String src = readPkg('in_app_webview/in_app_webview.cpp');
      final String resume = methodBody(src, 'void InAppWebView::resume()');
      expect(resume, contains('surface_ && !hostWindowVisible_'));

      final String setVisible = methodBody(
        src,
        'void InAppWebView::setHostWindowVisible(bool visible)',
      );
      expect(setVisible, contains('if (!isPaused_)'));
      expect(setVisible, contains('put_IsVisible(TRUE)'));
      expect(setVisible, contains('put_IsVisible(FALSE)'));

      final String createSurface = methodBody(
        src,
        'bool InAppWebView::createSurface(',
      );
      expect(createSurface, contains('hostWindowVisible_ && !isPaused_'));
      expect(
        createSurface,
        isNot(
          contains(RegExp(r'webViewController->put_IsVisible\((true|TRUE)\)')),
        ),
      );
    });

    test('host HWND sits at Flutter-view client coords: logical * window DPR, '
        'unclamped', () {
      final String pv = readPkg('custom_platform_view/custom_platform_view.cc');
      final String setPosCall = methodBody(
        pv,
        'if (method_name.compare(kMethodSetPosition) == 0)',
      );
      expect(setPosCall, contains('std::isfinite(x)'));
      expect(setPosCall, isNot(contains('static_cast<size_t>')));

      final String src = readPkg('in_app_webview/in_app_webview.cpp');
      final String sync = methodBody(
        src,
        'void InAppWebView::syncCompositionHostPosition()',
      );
      expect(sync, contains('deviceScaleFactor_'));
      // captureScaleFactor_ is the texture raster scale (dpr x ancestor
      // scale), not the window DPR; clamping pushed popups / IME anchors off
      // when the UI scale != 100% or the WebView was scrolled partly out.
      expect(sync, isNot(contains('captureScaleFactor_')));
      expect(sync, isNot(contains('std::clamp')));
      expect(sync, isNot(contains('GetWindowRect')));
      expect(sync, isNot(contains('SM_CYCAPTION')));
      expect(sync, contains('NotifyParentWindowPositionChanged()'));

      // Top-level moves carry the child along: only notify WebView2.
      final String bounds = methodBody(
        src,
        'void InAppWebView::onHostWindowBoundsChanged()',
      );
      expect(bounds, isNot(contains('SetWindowPos')));
      expect(bounds, contains('NotifyParentWindowPositionChanged()'));
    });
  });

  group('headless WebView audio opt-in (allowBackgroundAudioPlaying)', () {
    const String pkg = 'packages/flutter_inappwebview_windows/windows';
    String readPkg(String rel) =>
        _read(<String>['$pkg/$rel', '../$pkg/$rel'], rel);

    test(
      'InAppWebViewSettings parses and round-trips allowBackgroundAudioPlaying',
      () {
        final String hdr = readPkg('in_app_webview/in_app_webview_settings.h');
        expect(hdr, contains('bool allowBackgroundAudioPlaying = false;'));

        final String src = readPkg(
          'in_app_webview/in_app_webview_settings.cpp',
        );
        final String ctor = methodBody(
          src,
          'InAppWebViewSettings::InAppWebViewSettings(const flutter::EncodableMap& encodableMap)',
        );
        expect(
          ctor,
          contains(
            'get_fl_map_value(encodableMap, "allowBackgroundAudioPlaying", allowBackgroundAudioPlaying)',
          ),
        );

        final String toMap = methodBody(
          src,
          'flutter::EncodableMap InAppWebViewSettings::toEncodableMap() const',
        );
        expect(
          toMap,
          contains(
            '{"allowBackgroundAudioPlaying", allowBackgroundAudioPlaying}',
          ),
        );
      },
    );

    test(
      'HeadlessInAppWebView::prepare defaults to muted unless allowBackgroundAudioPlaying is true',
      () {
        final String src = readPkg(
          'headless_in_app_webview/headless_in_app_webview.cpp',
        );
        final String prepare = methodBody(
          src,
          'void HeadlessInAppWebView::prepare(',
        );
        expect(prepare, contains('webView->isHeadless = true;'));
        expect(prepare, contains('allowBackgroundAudioPlaying'));
        expect(prepare, contains('!allowAudio'));
        expect(prepare, contains('put_IsMuted(TRUE)'));
        expect(
          prepare.indexOf('!allowAudio'),
          lessThan(prepare.indexOf('put_IsMuted(TRUE)')),
        );
      },
    );

    test(
      'InAppWebView::setSettings syncs put_IsMuted only for headless views',
      () {
        final String hdr = readPkg('in_app_webview/in_app_webview.h');
        expect(hdr, contains('bool isHeadless = false;'));

        final String src = readPkg('in_app_webview/in_app_webview.cpp');
        final String setSettings = methodBody(
          src,
          'void InAppWebView::setSettings(',
        );
        expect(setSettings, contains(RegExp(r'if\s*\(\s*isHeadless\b')));
        expect(setSettings, contains('allowBackgroundAudioPlaying'));
        expect(setSettings, contains('put_IsMuted('));
      },
    );

    test('Apple Music web bridge opts in to allowBackgroundAudioPlaying', () {
      final String bridgeSrc = _read(<String>[
        'fushi/lib/src/media/music/apple_music/apple_music_web_bridge.dart',
        'lib/src/media/music/apple_music/apple_music_web_bridge.dart',
      ], 'apple_music_web_bridge.dart');
      final String settingsFn = DartSource(
        bridgeSrc,
      ).bodyCode('appleMusicWebViewSettings');
      expect(settingsFn, contains('allowBackgroundAudioPlaying: true'));
    });
  });

  group('clearAllCache / clearCache (issue #6290)', () {
    const String pkg = 'packages/flutter_inappwebview_windows/windows';
    String readPkg(String rel) =>
        _read(<String>['$pkg/$rel', '../$pkg/$rel'], rel);

    test('ClearCacheForWebView clears only cache kinds, never cookies or site '
        'storage, and handles errors safely', () {
      final String envSrc = readPkg(
        'webview_environment/webview_environment.cpp',
      );
      final String body = methodBody(
        envSrc,
        'void WebViewEnvironment::ClearCacheForWebView(',
      );
      expect(body, contains('if (!includeDiskFiles)'));
      expect(body, contains('E_NOTIMPL'));
      expect(body, contains('if (!webView)'));
      expect(body, contains('E_POINTER'));
      expect(body, contains('ICoreWebView2_13'));
      expect(body, contains('get_Profile(&profile)'));
      expect(body, contains('ICoreWebView2Profile2'));
      expect(body, contains('COREWEBVIEW2_BROWSING_DATA_KINDS_DISK_CACHE'));
      expect(body, contains('COREWEBVIEW2_BROWSING_DATA_KINDS_CACHE_STORAGE'));
      expect(body, contains('profile2->ClearBrowsingData('));
      expect(body, contains('ICoreWebView2ClearBrowsingDataCompletedHandler'));
      expect(body, contains('if (failedAndLog(hr) && completionHandler)'));
      for (final String forbidden in <String>[
        'COREWEBVIEW2_BROWSING_DATA_KINDS_COOKIES',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_ALL_SITE',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_ALL_PROFILE',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_LOCAL_STORAGE',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_INDEXED_DB',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_ALL_DOM_STORAGE',
        'COREWEBVIEW2_BROWSING_DATA_KINDS_SERVICE_WORKERS',
        'ClearBrowsingDataAll',
      ]) {
        expect(
          body,
          isNot(contains(forbidden)),
          reason: 'cache clear must never touch $forbidden',
        );
      }
    });

    test('InAppWebViewManager and WebViewChannelDelegate share '
        'ClearCacheForWebView and never fall back on an explicit env id', () {
      final String managerSrc = readPkg(
        'in_app_webview/in_app_webview_manager.cpp',
      );
      final String handle = methodBody(
        managerSrc,
        'void InAppWebViewManager::HandleMethodCall(',
      );
      expect(handle, contains('string_equals(methodName, "clearAllCache")'));

      final String clearBody = methodBody(
        managerSrc,
        'void InAppWebViewManager::clearAllCache(',
      );
      expect(clearBody, contains('if (!includeDiskFiles)'));
      expect(clearBody, contains('WebViewEnvironment::ClearCacheForWebView('));
      final int envBranch = clearBody.indexOf(
        'if (webViewEnvironmentId.has_value())',
      );
      expect(envBranch, greaterThanOrEqualTo(0));
      final String branchBlock = balancedBlockFrom(clearBody, envBranch);
      expect(branchBlock, contains('environments.find('));
      expect(branchBlock, contains('result_->Error('));
      expect(branchBlock, contains('return;'));
      expect(
        branchBlock,
        isNot(contains('createOrGetDefaultWebViewEnvironment')),
      );

      final String delegateSrc = readPkg(
        'in_app_webview/webview_channel_delegate.cpp',
      );
      final String delegateHandle = methodBody(
        delegateSrc,
        'void WebViewChannelDelegate::HandleMethodCall(',
      );
      expect(
        delegateHandle,
        contains('string_equals(methodName, "clearCache")'),
      );
      expect(
        delegateHandle,
        contains('WebViewEnvironment::ClearCacheForWebView('),
      );
    });
  });

  group('forwarded mouse events carry keyboard modifiers (#6277)', () {
    String readPkg(String relative) => File(
      '../packages/flutter_inappwebview_windows/windows/$relative',
    ).readAsStringSync();

    test('every SendMouseInput ORs the per-event modifiers', () {
      final String src = readPkg('in_app_webview/in_app_webview.cpp');
      for (final String fn in <String>[
        'void InAppWebView::setCursorPos(',
        'void InAppWebView::setPointerButtonState(',
      ]) {
        expect(
          methodBody(src, fn),
          contains('virtualKeys_.state() | modifiers'),
          reason: fn,
        );
      }
      final String scroll = methodBody(
        src,
        'void InAppWebView::setScrollDelta(',
      );
      expect(scroll, contains('sendScroll(delta_x, true, modifiers)'));
      expect(scroll, contains('sendScroll(delta_y, false, modifiers)'));
      expect(
        'virtualKeys_.state() | extraKeys'
            .allMatches(methodBody(src, 'void InAppWebView::sendScroll('))
            .length,
        2,
      );
    });

    test('channel decodes the Dart mask and keeps only keyboard bits', () {
      final String src = readPkg(
        'custom_platform_view/custom_platform_view.cc',
      );
      final String mask = methodBody(src, 'KeyboardModifiersFromMask(int32_t');
      expect(mask, contains('COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_SHIFT'));
      expect(mask, contains('COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL'));
      expect(src, contains('view->setCursorPos(x, y, modifiers)'));
      expect(src, contains('view->setScrollDelta(dx, dy, modifiers)'));
      expect(src, contains('KeyboardModifiersFromMask(*modifiersValue)'));
    });
  });
}
