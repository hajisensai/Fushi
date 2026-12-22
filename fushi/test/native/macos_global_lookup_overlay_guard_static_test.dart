// Source guard for the macOS app-external global lookup overlay
// (macos/Runner/GlobalLookupOverlay.swift + SelectionCaptureMac.swift), the
// macOS counterpart of windows/runner/global_lookup_window.cpp. macOS native
// code cannot be compiled on the Windows/Linux CI runners, so this scans the
// Swift sources (like macos_foreground_selection_guard_static_test) to guard
// that the MethodChannel contract shared with lib/src/lookup/
// overlay_window_channel.dart, the JS entry points the host expects, the
// never-activate window contract and the Xcode wiring stay in place.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  String read(String relativeToFushi) {
    final File file = File(relativeToFushi);
    expect(
      file.existsSync(),
      isTrue,
      reason: 'expected file at ${file.absolute.path}',
    );
    return file.readAsStringSync().replaceAll('\r\n', '\n');
  }

  group('macOS global lookup overlay (GlobalLookupOverlay.swift)', () {
    late String swift;
    late String dartChannel;
    setUpAll(() {
      swift = read('macos/Runner/GlobalLookupOverlay.swift');
      dartChannel = read('lib/src/lookup/overlay_window_channel.dart');
    });

    test('registers the shared global_lookup channel', () {
      expect(swift, contains('FushiChannelName.globalLookup'));
      expect(
        read(
          '../packages/fushi_platform/lib/src/channels/channel_constants.dart',
        ),
        contains("/global_lookup'"),
      );
    });

    test('implements every forward method the Dart channel invokes', () {
      // Every _invoke<...>('name' ...) in the Dart wrapper must have a Swift
      // `case "name"` (an unhandled one would reply MethodNotImplemented and
      // silently break that step of the lookup pipeline on macOS).
      final RegExp invoke = RegExp(r"_invoke<[^>]+>\(\s*'([a-zA-Z]+)'");
      final Set<String> methods = invoke
          .allMatches(dartChannel)
          .map((RegExpMatch m) => m.group(1)!)
          .toSet();
      expect(methods, contains('showAt'));
      expect(methods, contains('revealStack'));
      expect(methods, contains('setGlobalMouseTrigger'));
      for (final String method in methods) {
        expect(
          swift,
          contains('case "$method"'),
          reason: 'Swift overlay must handle "$method"',
        );
      }
    });

    test('emits every reverse call the Dart channel handles', () {
      for (final String reverse in <String>[
        'getMedia',
        'jsMessage',
        'overlayHidden',
        'nativeError',
        'globalMouseTrigger',
      ]) {
        expect(dartChannel, contains("case '$reverse'"));
        expect(
          swift,
          contains('invokeMethod("$reverse"'),
          reason: 'Swift overlay must emit "$reverse"',
        );
      }
      // jsMessage / overlayHidden carry the routed envelope
      // {payload, source, routeEpoch, lookupEpoch} like the Windows runner.
      expect(swift, contains('envelope["payload"] = json'));
      expect(swift, contains('"routeEpoch": NSNumber(value: routeEpoch)'));
    });

    test('calls the same host / adapter JS entry points as Windows', () {
      for (final String entry in <String>[
        'window.__globalLookupHost.commitLayerShift(',
        'resetLayerOffsetForLegacyReveal',
        'window.__globalLookupHost.handleGlobalClick(',
        'window.__globalLookupHost.gamepadAction(',
        'window.__globalLookupHost.endLiveResize();',
        'window.__fushiBridgeResolve(',
      ]) {
        expect(swift, contains(entry), reason: 'missing JS entry $entry');
      }
      // The gamepad action whitelist is pinned (strings are spliced into JS).
      expect(swift, contains('["next", "prev", "mine", "audio", "scroll"]'));
    });

    test('bridges chrome.webview.postMessage + injects adapter and host', () {
      expect(swift, contains('window.chrome.webview = {'));
      expect(swift, contains('window.webkit.messageHandlers.'));
      expect(
        swift,
        contains('injectionTime: .atDocumentStart, forMainFrameOnly: false'),
      );
      expect(
        swift,
        contains('"popup_bridge_adapter.js", "global_lookup_host.js"'),
      );
      expect(swift, contains('global_lookup_host.html'));
    });

    // docs/specs/2026-10-23-dictionary-script-sandbox.md：global_lookup_host.js
    // 发 {handler:'_fushiLockBridge'} 后只等 window.__fushiBridgeLockResult；原生
    // 不接就一直 pending，之后宿主发的每条消息都排队、整个 app 外查词哑掉。
    test('answers the host bridge lock and enforces it natively', () {
      final String hostJs = read('assets/popup/global_lookup_host.js');
      expect(hostJs, contains("var BRIDGE_LOCK_HANDLER = '_fushiLockBridge';"));
      expect(hostJs, contains('window.__fushiBridgeLockResult = function'));
      expect(hostJs, contains('{__fushiBridgeToken: bridgeLock.token}'));

      expect(
        swift,
        contains('private let kBridgeLockHandler = "_fushiLockBridge"'),
      );
      expect(
        swift,
        contains('private let kBridgeTokenField = "__fushiBridgeToken"'),
      );
      // 锁请求在原生处理、不转给 Dart；锁定后的消息先过令牌 + frame 校验再转。
      // lastIndexOf：前面那个同签名的是 WeakScriptMessageProxy 的转发。
      final int recv = swift.lastIndexOf(
        'didReceive message: WKScriptMessage\n  ) {',
      );
      expect(recv, greaterThan(0));
      final String handlerBody = swift.substring(recv);
      final int lockIdx = handlerBody.indexOf('handler == kBridgeLockHandler');
      final int authIdx = handlerBody.indexOf('authorizeLockedBridgeMessage(');
      final int forwardIdx = handlerBody.indexOf(
        'channel.invokeMethod("jsMessage"',
      );
      expect(lockIdx, greaterThan(0));
      expect(authIdx, greaterThan(lockIdx));
      expect(forwardIdx, greaterThan(authIdx));
      // 回令牌只走宿主闭包的回调；令牌来自系统 CSPRNG、常量时间比较。
      expect(swift, contains('window.__fushiBridgeLockResult('));
      expect(swift, contains('SecRandomCopyBytes(kSecRandomDefault'));
      expect(swift, contains('bridgeTokensEqual('));
      // 第二道：shim 在所有 frame 都有，锁定后只认宿主文档的主 frame。
      expect(swift, contains('guard frame.isMainFrame else { return false }'));
      expect(swift, contains('origin.protocol == kPopupAssetScheme'));
      // 顶层新文档提交 / 宿主重载即解锁。
      expect(
        swift,
        contains(
          'func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {\n'
          '    bridgeLockToken = nil',
        ),
      );
    });

    test('deferred bridge handlers match the Windows router', () {
      final String cpp = read('windows/runner/global_lookup_window.cpp');
      for (final String handler in <String>[
        'resolveWordAudio',
        'queryLocalAudio',
        'favoriteEntry',
        'favoriteCheck',
        'mineEntry',
        'duplicateCheck',
        'overwriteTargetNoteId',
        'updateEntry',
        'findMinedMatches',
        'openMinedNote',
        'openInAnki',
        // Fushi 复习词状态标记（复习模块开着时才有回包）。
        'srsTermStatus',
        'srsTermStatusBatch',
        'kanjiStrokes',
        'srsOpenCard',
        // review-gal-overlay-mine-fail：「已加入」的 ✓ 再点，Dart 照后台写卡台账回答。
        'queueOverwrite',
      ]) {
        expect(
          cpp,
          contains('"\\"$handler\\""'),
          reason: 'Windows deferred list changed: $handler',
        );
        expect(
          swift,
          contains('"$handler"'),
          reason: 'macOS deferred list must include $handler',
        );
      }
    });

    test('serves image:// and dictmedia:// through Dart getMedia', () {
      expect(swift, contains('forURLScheme: "image"'));
      expect(swift, contains('forURLScheme: "dictmedia"'));
      expect(swift, contains('FlutterStandardTypedData'));
      // Bytes and Content-Type both come from Dart's getMedia reply.
      expect(swift, contains('map["contentType"] as? String'));
      expect(swift, contains('_ respond: @escaping (Resource?) -> Void'));
      expect(
        swift,
        contains('respond(GlobalLookupMediaSchemeHandler.Resource(reply))'),
      );
      expect(
        swift,
        contains('headers["Content-Type"] = resource?.contentType'),
      );
      expect(swift, contains('statusCode: resource == nil ? 404 : 200'));
      expect(swift, contains('urlSchemeTask.didReceive(resource.data)'));
    });

    test('never activates; key only while editing text in the card', () {
      expect(swift, contains('.nonactivatingPanel'));
      expect(
        swift,
        contains('override var canBecomeKey: Bool { return acceptsTextInput }'),
        reason: '只有卡里改句子借键盘时（setCardTextInput）才能成为 key',
      );
      expect(swift, contains('var acceptsTextInput = false'));
      expect(
        swift,
        contains('override var canBecomeMain: Bool { return false }'),
      );
      expect(swift, contains('orderFrontRegardless()'));
      // click-outside (global + local monitors) + foreground app switch.
      expect(swift, contains('addGlobalMonitorForEvents'));
      expect(swift, contains('addLocalMonitorForEvents'));
      expect(swift, contains('NSWorkspace.didActivateApplicationNotification'));
      // Armed only while shown, released on hide (BUG-1077 discipline).
      expect(swift, contains('private func armDismissMonitors()'));
      expect(swift, contains('disarmDismissMonitors()'));
    });

    test('showAt reply carries the physical-px work area + monitor dpr', () {
      for (final String key in <String>[
        '"ok"',
        '"workW"',
        '"workH"',
        '"cursorWorkX"',
        '"cursorWorkY"',
        '"monitorDpr"',
      ]) {
        expect(swift, contains(key));
      }
      expect(swift, contains('backingScaleFactor'));
      expect(swift, contains('visibleFrame'));
    });

    test('block-capture maps to NSWindow.sharingType', () {
      expect(swift, contains('sharingType = blockCapture ? .none : .readOnly'));
    });

    test('test hooks are env-gated (no production JS evaluation surface)', () {
      expect(swift, contains('environment["FUSHI_TEST_INPUT"] != nil'));
      expect(swift, contains('case "debugEvaluateJs" where testHooksEnabled'));
      expect(swift, contains('case "debugSnapshot" where testHooksEnabled'));
    });
  });

  group('macOS selection capture (SelectionCaptureMac.swift)', () {
    late String swift;
    late String appDelegate;
    late String dart;
    setUpAll(() {
      swift = read('macos/Runner/SelectionCaptureMac.swift');
      appDelegate = read('macos/Runner/AppDelegate.swift');
      dart = read('lib/src/lookup/selection_capture_ffi.dart');
    });

    test('rides the shared foreground_selection channel', () {
      expect(
        appDelegate,
        contains('MacSelectionCapture.handle(call, result: result)'),
      );
      for (final String method in <String>[
        'captureSelection',
        'isAccessibilityTrusted',
        'requestAccessibilityTrust',
      ]) {
        expect(swift, contains('case "$method"'));
        expect(dart, contains("'$method'"));
      }
    });

    test('AX selection first, then clean ⌘C with pasteboard restore', () {
      expect(swift, contains('kAXSelectedTextAttribute'));
      expect(swift, contains('.maskCommand'));
      expect(swift, contains('post(tap: .cghidEventTap)'));
      expect(swift, contains('pasteboard.changeCount'));
      expect(swift, contains('pasteboard.clearContents()'));
      expect(swift, contains('pasteboard.writeObjects(items)'));
    });

    test('prompting is isolated to the explicit permission request path', () {
      // The prompting variant only in requestAccessibilityTrust. Dart calls
      // it from settings and the first explicit global-lookup trigger; it is
      // never part of app startup.
      final int prompts = 'AXIsProcessTrustedWithOptions'
          .allMatches(swift)
          .length;
      expect(prompts, 1);
      expect(swift, contains('case "requestAccessibilityTrust"'));
      expect(dart, contains('first explicit global-lookup'));
    });

    test('Dart macOS capture runs inside the clipboard gate', () {
      expect(dart, contains('if (Platform.isMacOS || Platform.isLinux) {'));
      expect(
        dart,
        contains(
          '_runClipboardExclusive<String>(\n        _captureForegroundSelectionNative,',
        ),
      );
    });
  });

  group('Xcode wiring', () {
    test('both Swift files are in the Runner target sources', () {
      final String pbx = read('macos/Runner.xcodeproj/project.pbxproj');
      expect(pbx, contains('GlobalLookupOverlay.swift in Sources'));
      expect(pbx, contains('SelectionCaptureMac.swift in Sources'));
      expect(pbx, contains('path = GlobalLookupOverlay.swift;'));
      expect(pbx, contains('path = SelectionCaptureMac.swift;'));
    });

    test('AppDelegate owns the overlay controller', () {
      final String appDelegate = read('macos/Runner/AppDelegate.swift');
      expect(
        appDelegate,
        contains('globalLookupOverlay = GlobalLookupOverlayController('),
      );
    });
  });
}
