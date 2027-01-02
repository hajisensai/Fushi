import Cocoa
import FlutterMacOS
import Security
import WebKit

// macOS app-external global lookup overlay — the macOS counterpart of
// windows/runner/global_lookup_window.cpp + FlutterWindow::
// RegisterGlobalLookupChannel().
//
// Same design as Windows (docs/specs/2026-06-25-global-lookup-webview-overlay-
// design.md): NO second Flutter engine. The main Dart engine performs the
// lookup, builds the self-contained render script and pushes it here; this
// file only hosts a bare WKWebView inside a non-activating NSPanel that renders
// the SAME popup assets (assets/popup/global_lookup_host.html + popup.html),
// and answers the reverse calls (image:// + dictmedia:// bytes, JS bridge
// messages, dismissal). The MethodChannel contract is byte-for-byte the one in
// lib/src/lookup/overlay_window_channel.dart; the JS entry points
// (window.__globalLookupHost.*, window.__fushiBridgeResolve) are the ones the
// Windows runner calls, so the host/popup JS runs unchanged.
//
// Coordinate contract: Dart speaks PHYSICAL px with a TOP-LEFT origin (the
// Win32 convention). AppKit speaks points with a BOTTOM-LEFT origin. Every
// boundary crossing goes through `topLeftPoints` / `appKitRect` below, using
// the ANCHOR screen's backingScaleFactor as the dpr (reported back to Dart as
// `monitorDpr`, mirroring BUG-859).
//
// Three "never disturb the foreground app" guarantees (design §5), mapped:
//   WS_EX_NOACTIVATE            -> NSPanel .nonactivatingPanel + canBecomeKey=false (true only while editing text in the card)
//                                  (true only while a sentence is edited in the card)
//   HWND_TOPMOST                -> level .popUpMenu + canJoinAllSpaces
//   click-outside / foreground  -> NSEvent global+local mouse monitors +
//   hooks (armed only while shown)  NSWorkspace.didActivateApplication
//
// WebKit note (memory: hidden windows freeze rAF): the host measures itself
// with requestAnimationFrame, which WebKit suspends while the window is not on
// any screen. So the off-screen measurement of the Windows design is replaced
// by an ON-screen, fully transparent (webView.alphaValue = 0), mouse-ignoring
// parking at the anchor; reveal() just flips alpha/mouse back on.

private let kGlobalLookupChannelName = FushiChannelName.globalLookup
private let kPopupAssetScheme = "fushi-popup"
private let kPopupAssetHost = "assets"
private let kPopupHostDocument = "global_lookup_host.html"
private let kScriptMessageName = "fushiOverlay"
// Fushi bridge lock contract (global_lookup_host.js / global_lookup_window.cpp).
private let kBridgeLockHandler = "_fushiLockBridge"
private let kBridgeTokenField = "__fushiBridgeToken"

/// Route identity bound to one lookup render (mirrors GlobalLookupWindow::
/// RouteContext). Stamped on every reverse call so a late callback from an
/// older lookup can never take ownership away from the newer render.
struct GlobalLookupRouteContext {
  var source: String = "desktop"
  var routeEpoch: Int64 = 0
  var lookupEpoch: Int64 = 0

  var envelope: [String: Any] {
    return [
      "source": source,
      "routeEpoch": NSNumber(value: routeEpoch),
      "lookupEpoch": NSNumber(value: lookupEpoch),
    ]
  }
}

/// Best-effort native diagnostic logger — appends to the SAME file the Dart
/// side uses (glog -> <systemTemp>/hibiki_glookup.log; Dart's Directory.
/// systemTemp is $TMPDIR = NSTemporaryDirectory()) so both halves correlate.
func globalLookupNativeLog(_ message: String) {
  let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("hibiki_glookup.log")
  let formatter = ISO8601DateFormatter()
  let line = "\(formatter.string(from: Date()))  [native-mac] \(message)\n"
  guard let data = line.data(using: .utf8) else { return }
  if let handle = FileHandle(forWritingAtPath: path) {
    handle.seekToEndOfFile()
    handle.write(data)
    handle.closeFile()
  } else {
    FileManager.default.createFile(atPath: path, contents: data, attributes: nil)
  }
}

// MARK: - Panel

/// Borderless, non-activating, never-key panel: the overlay must never take
/// keyboard focus away from the app the user is reading in (design §5
/// guarantee 3). Mouse (click / scroll) still reaches the WKWebView because
/// AppKit routes mouse events to the window under the cursor regardless of
/// key status, and the web view accepts first mouse.
///
/// The one exception is editing the mined sentence inside the card (decision
/// 7kbmnugTRi-window): `acceptsTextInput` lets the panel become KEY for that
/// time only. Being a non-activating panel it takes the keyboard without
/// activating Fushi, so the user's app stays the active one and the main
/// window is never brought forward.
final class GlobalLookupOverlayPanel: NSPanel {
  var acceptsTextInput = false
  /// The panel lost key status (another window took the keyboard).
  var onResignKey: (() -> Void)?

  override var canBecomeKey: Bool { return acceptsTextInput }
  override var canBecomeMain: Bool { return false }

  override func resignKey() {
    super.resignKey()
    onResignKey?()
  }
}

/// WKWebView that accepts the first click without the window being key, so
/// a card link / button works on the very first click like on Windows.
final class GlobalLookupWebView: WKWebView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
}

/// Breaks the WKUserContentController -> handler retain cycle.
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(target: WKScriptMessageHandler) { self.target = target }
  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

// MARK: - URL scheme handlers

/// Serves the popup assets folder (flutter_assets/assets/popup) at
/// fushi-popup://assets/<file> — the WebKit stand-in for WebView2's
/// SetVirtualHostNameToFolderMapping("hibiki.popup"). A custom scheme (not
/// file://) so the host document and its popup.html iframes share ONE origin
/// (the host scripts the iframes' chrome.webview bridge) without any
/// file-access preference.
///
/// Content-Type comes from Dart's per-file manifest sent with "prepare"
/// (fushi/lib/src/lookup/overlay_resource_reply.dart popupAssetContentTypes);
/// nothing is guessed from the file name here. A file Dart did not list is 404.
final class GlobalLookupAssetSchemeHandler: NSObject, WKURLSchemeHandler {
  var assetsDir: String = ""
  var assetContentTypes: [String: String] = [:]

  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url else {
      urlSchemeTask.didFailWithError(URLError(.badURL))
      return
    }
    let root = URL(fileURLWithPath: assetsDir, isDirectory: true).standardizedFileURL
    let relative = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
    let file = root.appendingPathComponent(relative).standardizedFileURL
    // Never serve outside the assets folder (the URL is page-controlled).
    guard file.path.hasPrefix(root.path + "/"),
          let contentType = assetContentTypes[String(file.path.dropFirst(root.path.count + 1))],
          let data = FileManager.default.contents(atPath: file.path)
    else {
      urlSchemeTask.didReceive(
        HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
      urlSchemeTask.didFinish()
      return
    }
    let headers = [
      "Content-Type": contentType,
      "Content-Length": String(data.count),
      "Access-Control-Allow-Origin": "*",
    ]
    urlSchemeTask.didReceive(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
    urlSchemeTask.didReceive(data)
    urlSchemeTask.didFinish()
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

/// image:// (gaiji / <img>) and dictmedia:// (dictionary <link> stylesheets +
/// their fonts) — routed to the main Dart engine over the channel's reverse
/// `getMedia` call, exactly like the Windows WebResourceRequested handler.
/// Dart answers with the bytes AND their Content-Type (the in-app
/// DictionaryMediaRequest.contentType); nothing is guessed from the URL.
final class GlobalLookupMediaSchemeHandler: NSObject, WKURLSchemeHandler {
  /// A channel reply either supplies a complete response or means "not found".
  struct Resource {
    let data: Data
    let contentType: String

    init?(_ reply: Any?) {
      guard let map = reply as? [String: Any],
            let typed = map["data"] as? FlutterStandardTypedData, !typed.data.isEmpty,
            let contentType = map["contentType"] as? String, !contentType.isEmpty
      else { return nil }
      self.data = typed.data
      self.contentType = contentType
    }
  }

  typealias Resolver = (
    _ url: String, _ respond: @escaping (Resource?) -> Void
  ) -> Void
  var resolver: Resolver?
  private var live = Set<ObjectIdentifier>()

  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url, let resolver = resolver else {
      urlSchemeTask.didFailWithError(URLError(.badURL))
      return
    }
    let id = ObjectIdentifier(urlSchemeTask)
    live.insert(id)
    resolver(url.absoluteString) { [weak self] resource in
      guard let self = self, self.live.remove(id) != nil else { return }
      var headers = [
        "Content-Length": String(resource?.data.count ?? 0),
        "Access-Control-Allow-Origin": "*",
      ]
      headers["Content-Type"] = resource?.contentType
      urlSchemeTask.didReceive(
        HTTPURLResponse(
          url: url, statusCode: resource == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
      if let resource = resource {
        urlSchemeTask.didReceive(resource.data)
      }
      urlSchemeTask.didFinish()
    }
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
    live.remove(ObjectIdentifier(urlSchemeTask))
  }
}

// MARK: - Overlay controller

final class GlobalLookupOverlayController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  private let channel: FlutterMethodChannel
  private let mainWindow: () -> NSWindow?
  private let assetHandler = GlobalLookupAssetSchemeHandler()
  private let mediaHandler = GlobalLookupMediaSchemeHandler()

  private var panel: GlobalLookupOverlayPanel?
  private var webView: GlobalLookupWebView?
  private var assetsDir: String = ""
  private var webViewReady = false
  private var recovering = false
  private var pendingScript: String?

  // Fushi bridge lock (docs/specs/2026-10-23-dictionary-script-sandbox.md) —
  // the macOS twin of global_lookup_window.cpp bridge_lock_token_. nil =
  // unlocked (legacy behaviour). Set by `_fushiLockBridge`, cleared on every
  // top-level document commit / host reload.
  private var bridgeLockToken: String?

  private var route = GlobalLookupRouteContext()
  private var routeBound = false
  private var routeDismissed = false
  private var showArmed = false

  // Anchor for the next reveal: PHYSICAL px in the top-left screen domain, in
  // the anchor screen's scale (see file header).
  private var pendingX: CGFloat = 0
  private var pendingY: CGFloat = 0
  private var anchorScale: CGFloat = 1
  private var anchorScreen: NSScreen?

  private var visible = false
  private var lookupPinned = false
  /// The card holds the keyboard for in-card sentence editing, and the own
  /// window (e.g. the screen OCR freeze layer) that was key before.
  private var textInputActive = false
  private weak var keyWindowBeforeTextInput: NSWindow?
  private var revealed = false
  private var measuring = false
  private var blockCapture = false
  private var latestGeometryEpoch: Int64 = 0

  private var captureSuppressed = false
  private var captureGeneration: Int64 = 0
  /// 本进程主动把前台交还给的 app（反馈 6RETmKY1TH：截屏识字框选完把前台还给原
  /// 程序）。激活观察者看到它被激活时放过一次，不当成用户切走了。
  private var expectedActivationPid: pid_t = 0

  private var globalClickMonitor: Any?
  private var localClickMonitor: Any?
  private var activationObserver: NSObjectProtocol?
  private var mouseTriggerMonitor: Any?
  private var mouseTriggerButton: Int = 0

  private var resizeMonitor: Any?
  private var resizeStartFrame = NSRect.zero
  private var resizeStartMouse = NSPoint.zero

  /// Test hooks (debugEvaluateJs / debugSnapshot) are registered only under
  /// the same env gate the Mac input hook uses (FUSHI_TEST_INPUT), so a
  /// production build exposes no script-evaluation surface.
  private let testHooksEnabled: Bool =
    ProcessInfo.processInfo.environment["FUSHI_TEST_INPUT"] != nil

  init(binaryMessenger: FlutterBinaryMessenger, mainWindow: @escaping () -> NSWindow?) {
    self.mainWindow = mainWindow
    channel = FlutterMethodChannel(name: kGlobalLookupChannelName, binaryMessenger: binaryMessenger)
    super.init()
    mediaHandler.resolver = { [weak self] url, respond in
      guard let self = self else {
        respond(nil)
        return
      }
      // Dart answers {data: Uint8List, contentType: String} or nil
      // (fushi/lib/src/lookup/overlay_resource_reply.dart OverlayResourceReply).
      self.channel.invokeMethod("getMedia", arguments: ["url": url]) { reply in
        respond(GlobalLookupMediaSchemeHandler.Resource(reply))
      }
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "overlay_unavailable", message: "overlay released", details: nil))
        return
      }
      self.handle(call, result: result)
    }
  }

  // MARK: Channel dispatch

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    // The in-game (galCard) off-screen card window is a Windows-only galgame
    // surface (native/galgame_hook is Windows-only by CLAUDE.md rule).
    if (args["target"] as? String) == "galCard" {
      result(FlutterError(
        code: "gal_card_unavailable",
        message: "in-game lookup card window is not available on macOS",
        details: nil))
      return
    }
    let routeAccepted = bindRouteContext(args)
    let routeExempt =
      call.method == "prepare" || call.method == "prewarmWebView"
      || call.method == "setBlockCapture" || call.method == "setGlobalMouseTrigger"
      || call.method == "isShowing" || call.method == "isWebViewReady"
      || call.method == "lookupOverlaySelection" || call.method == "resolveBridge"
      || call.method == "settleQueuedMine"
    if !routeAccepted && !routeExempt {
      if call.method == "showAt" {
        result([
          "ok": false, "workW": 0.0, "workH": 0.0,
          "cursorWorkX": 0.0, "cursorWorkY": 0.0, "monitorDpr": 0.0,
        ])
      } else if call.method == "setCardTextInput" || call.method == "suspendForCapture"
        || call.method == "restoreAfterCapture"
      {
        result(false)
      } else {
        result(nil)
      }
      return
    }

    switch call.method {
    case "prepare":
      assetsDir = args["assetsDir"] as? String ?? ""
      assetHandler.assetsDir = assetsDir
      assetHandler.assetContentTypes = args["assetContentTypes"] as? [String: String] ?? [:]
      result(nil)
    case "prewarmWebView":
      prewarm(width: intArg(args, "width", 420), height: intArg(args, "height", 600))
      result(nil)
    case "isWebViewReady":
      result(webViewReady)
    case "showAt":
      result(showAt(args))
    case "render":
      render(args["json"] as? String ?? "")
      result(nil)
    case "gamepadAction":
      dispatchGamepadAction(args["action"] as? String ?? "", dy: doubleArg(args, "dy", 0))
      result(nil)
    case "resize":
      resizeTo(width: intArg(args, "width", 0), height: intArg(args, "height", 0))
      result(nil)
    case "resolveBridge":
      resolveBridge(id: int64Arg(args, "id", 0), jsValue: args["value"] as? String ?? "null")
      result(nil)
    case "reveal":
      reveal(width: intArg(args, "width", 0), height: intArg(args, "height", 0))
      result(nil)
    case "revealStack":
      revealStack(
        dx: intArg(args, "dx", 0), dy: intArg(args, "dy", 0),
        width: intArg(args, "width", 0), height: intArg(args, "height", 0),
        bboxLeft: doubleArg(args, "left", 0), bboxTop: doubleArg(args, "top", 0),
        geometryEpoch: int64Arg(args, "geometryEpoch", 0))
      result(nil)
    case "hide":
      hide(notify: (args["notify"] as? Bool) ?? true)
      result(nil)
    case "isShowing":
      result(isShowing)
    case "lookupOverlaySelection":
      // BUG-5310: only the Windows card reports its in-card selection
      // (overlaySelection), so a lookup hotkey never hands off to this card; the
      // explicit false tells Dart to dismiss it and capture the foreground
      // selection as usual.
      result(false)
    case "setCardTextInput":
      result(setCardTextInput((args["active"] as? Bool) ?? false))
    case "suspendForCapture":
      result(suspendForCapture(int64Arg(args, "captureGeneration", 0)))
    case "restoreAfterCapture":
      result(
        restoreAfterCapture(
          int64Arg(args, "captureGeneration", 0),
          returnForeground: int64Arg(args, "returnForeground", 0)))
    case "setBlockCapture":
      blockCapture = (args["block"] as? Bool) ?? false
      applyBlockCapture()
      result(nil)
    case "setOutsideClickOwner", "armPendingDismiss":
      // attached galgame glyph surface / Windows pre-reveal hook; accepted as a no-op.
      result(nil)
    case "setGlobalMouseTrigger":
      result(setGlobalMouseTrigger(intArg(args, "button", 0)))
    case "debugEvaluateJs" where testHooksEnabled:
      debugEvaluate(args["script"] as? String ?? "", result: result)
    case "debugSnapshot" where testHooksEnabled:
      debugSnapshot(path: args["path"] as? String ?? "", result: result)
    case "debugWindowState" where testHooksEnabled:
      result(debugWindowState())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func bindRouteContext(_ args: [String: Any]) -> Bool {
    var next = GlobalLookupRouteContext()
    next.source = (args["source"] as? String) == "galCard" ? "galCard" : "desktop"
    next.routeEpoch = max(0, int64Arg(args, "routeEpoch", 0))
    next.lookupEpoch = max(0, int64Arg(args, "lookupEpoch", 0))
    if routeBound {
      if next.routeEpoch < route.routeEpoch
        || (next.routeEpoch == route.routeEpoch && next.lookupEpoch < route.lookupEpoch)
      {
        return false
      }
      if next.routeEpoch == route.routeEpoch && next.lookupEpoch == route.lookupEpoch {
        return next.source == route.source
      }
    }
    route = next
    routeBound = true
    routeDismissed = false
    showArmed = false
    return true
  }

  private func intArg(_ args: [String: Any], _ key: String, _ fallback: Int) -> Int {
    return (args[key] as? NSNumber)?.intValue ?? fallback
  }

  private func int64Arg(_ args: [String: Any], _ key: String, _ fallback: Int64) -> Int64 {
    return (args[key] as? NSNumber)?.int64Value ?? fallback
  }

  private func doubleArg(_ args: [String: Any], _ key: String, _ fallback: Double) -> Double {
    return (args[key] as? NSNumber)?.doubleValue ?? fallback
  }

  // MARK: Coordinates

  /// Height of the primary screen in points: the top-left domain flips y
  /// against it (AppKit's global origin is the primary screen's bottom-left).
  private var primaryScreenHeight: CGFloat {
    return NSScreen.screens.first?.frame.maxY ?? 0
  }

  private func topLeftPoint(fromAppKit p: NSPoint) -> NSPoint {
    return NSPoint(x: p.x, y: primaryScreenHeight - p.y)
  }

  /// AppKit frame for a window whose TOP-LEFT corner sits at `topLeft`
  /// (points, top-left domain) with the given size.
  private func appKitRect(topLeft: NSPoint, size: NSSize) -> NSRect {
    return NSRect(
      x: topLeft.x, y: primaryScreenHeight - topLeft.y - size.height,
      width: size.width, height: size.height)
  }

  private func screen(containingTopLeft p: NSPoint) -> NSScreen {
    let appKit = NSPoint(x: p.x, y: primaryScreenHeight - p.y)
    return NSScreen.screens.first { NSMouseInRect(appKit, $0.frame, false) }
      ?? NSScreen.main ?? NSScreen.screens[0]
  }

  /// Work area (menu bar + Dock excluded) of `screen` in the top-left domain.
  private func workArea(of screen: NSScreen) -> NSRect {
    let vf = screen.visibleFrame
    return NSRect(
      x: vf.minX, y: primaryScreenHeight - vf.maxY, width: vf.width, height: vf.height)
  }

  /// Clamps a top-left rect (points) into the anchor screen's work area the
  /// way Reveal/RevealStack/ResizeTo do on Windows: shrink to fit, then nudge
  /// back on-screen if the bottom/right would overflow.
  private func clampToWorkArea(topLeft: NSPoint, size: NSSize) -> (NSPoint, NSSize) {
    guard let screen = anchorScreen ?? NSScreen.main else { return (topLeft, size) }
    let work = workArea(of: screen)
    var w = min(size.width, work.width)
    var h = min(size.height, work.height)
    var x = topLeft.x
    var y = topLeft.y
    if x + w > work.maxX { x = work.maxX - w }
    if y + h > work.maxY { y = work.maxY - h }
    if x < work.minX { x = work.minX }
    if y < work.minY { y = work.minY }
    w = max(w, 1)
    h = max(h, 1)
    return (NSPoint(x: x, y: y), NSSize(width: w, height: h))
  }

  // MARK: Window + WebView lifecycle

  @discardableResult
  private func ensurePanel(width: Int, height: Int) -> Bool {
    if panel != nil {
      return true
    }
    let scale = anchorScreen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    let size = NSSize(width: max(CGFloat(width) / scale, 1), height: max(CGFloat(height) / scale, 1))
    let panel = GlobalLookupOverlayPanel(
      contentRect: NSRect(origin: NSPoint(x: -32000, y: -32000), size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false)
    panel.isReleasedWhenClosed = false
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.animationBehavior = .none
    panel.becomesKeyOnlyIfNeeded = true
    panel.ignoresMouseEvents = true
    panel.title = "Fushi Lookup"
    panel.onResignKey = { [weak self] in
      // Decide after AppKit finished handing key status over.
      DispatchQueue.main.async { self?.handleTextInputFocusLoss() }
    }

    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(assetHandler, forURLScheme: kPopupAssetScheme)
    config.setURLSchemeHandler(mediaHandler, forURLScheme: "image")
    config.setURLSchemeHandler(mediaHandler, forURLScheme: "dictmedia")
    // BUG-1091 parity: the card auto-plays word audio from its own <audio>.
    config.mediaTypesRequiringUserActionForPlayback = []
    let ucc = config.userContentController
    ucc.add(WeakScriptMessageProxy(target: self), name: kScriptMessageName)
    // 1) chrome.webview shim: popup_bridge_adapter.js and global_lookup_host.js
    //    post through window.chrome.webview.postMessage (WebView2 API). Map it
    //    onto the WKScriptMessageHandler in EVERY frame (the host wraps the
    //    iframe-level postMessage, so each frame needs its own object).
    ucc.addUserScript(WKUserScript(
      source: GlobalLookupOverlayController.chromeWebViewShim,
      injectionTime: .atDocumentStart, forMainFrameOnly: false))
    // 2) bridge adapter, 3) nested-stack host — same order and same
    //    all-frames injection as AddScriptToExecuteOnDocumentCreated (host.js
    //    bails on sub-frames itself via window.top !== window.self).
    for name in ["popup_bridge_adapter.js", "global_lookup_host.js"] {
      let path = (assetsDir as NSString).appendingPathComponent(name)
      if let source = try? String(contentsOfFile: path, encoding: .utf8), !source.isEmpty {
        ucc.addUserScript(WKUserScript(
          source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
      } else {
        reportError("overlay script missing: \(path)")
      }
    }

    let webView = GlobalLookupWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
    webView.autoresizingMask = [.width, .height]
    webView.navigationDelegate = self
    // Transparent page background so the card's rounded shell + the gaps
    // between cascade cards show the desktop (the per-pixel transparency the
    // Windows composition mode provides).
    webView.setValue(false, forKey: "drawsBackground")
    if #available(macOS 12.0, *) {
      webView.underPageBackgroundColor = .clear
    }
    webView.alphaValue = 0
    panel.contentView = webView

    self.panel = panel
    self.webView = webView
    applyBlockCapture()
    loadHostDocument()
    return true
  }

  private func loadHostDocument() {
    guard let webView = webView else { return }
    webViewReady = false
    bridgeLockToken = nil
    guard let url = URL(string: "\(kPopupAssetScheme)://\(kPopupAssetHost)/\(kPopupHostDocument)") else {
      return
    }
    webView.load(URLRequest(url: url))
  }

  private func prewarm(width: Int, height: Int) {
    // TODO-1079 parity: build the panel + WKWebView now so the first hotkey
    // lookup hits a WARM surface. Parked far off-screen and ordered OUT (no
    // measurement happens until showAt moves it on-screen).
    guard panel == nil else { return }
    ensurePanel(width: width, height: height)
    globalLookupNativeLog("prewarm: panel created \(width)x\(height)")
  }

  private func applyBlockCapture() {
    // NSWindowSharingNone: visible to the user, excluded from screenshots /
    // screen recording / screen sharing — the macOS counterpart of
    // SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE).
    panel?.sharingType = blockCapture ? .none : .readOnly
  }

  // MARK: showAt / reveal / resize / hide

  private func showAt(_ args: [String: Any]) -> [String: Any] {
    if routeDismissed {
      return [
        "ok": false, "workW": 0.0, "workH": 0.0,
        "cursorWorkX": 0.0, "cursorWorkY": 0.0, "monitorDpr": 0.0,
      ]
    }
    showArmed = true
    let widthPx = intArg(args, "width", 420)
    let heightPx = intArg(args, "height", 600)
    let atCursor = (args["atCursor"] as? Bool) ?? false

    var anchorTL: NSPoint
    let screen: NSScreen
    if atCursor {
      // NSEvent.mouseLocation is points, bottom-left. Same +8px cursor offset
      // as the Windows GetCursorPos path.
      let loc = NSEvent.mouseLocation
      screen = NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) }
        ?? NSScreen.main ?? NSScreen.screens[0]
      let scale = screen.backingScaleFactor
      anchorTL = topLeftPoint(fromAppKit: loc)
      anchorTL.x += 8 / scale
      anchorTL.y += 8 / scale
    } else {
      // Dart converted the anchor with the MAIN window's dpr; undo with the
      // same scale, then re-anchor on the screen that point lands on.
      let guess = mainWindow()?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
      anchorTL = NSPoint(x: CGFloat(intArg(args, "x", 0)) / guess, y: CGFloat(intArg(args, "y", 0)) / guess)
      screen = self.screen(containingTopLeft: anchorTL)
    }
    anchorScreen = screen
    anchorScale = screen.backingScaleFactor
    pendingX = anchorTL.x * anchorScale
    pendingY = anchorTL.y * anchorScale
    revealed = false

    // Cursor-screen work area in PHYSICAL px + the window-local origin's
    // offset inside it (TODO-893 / BUG-859 reply contract).
    let work = workArea(of: screen)
    var workW = work.width * anchorScale
    var workH = work.height * anchorScale
    var cursorWorkX = (anchorTL.x - work.minX) * anchorScale
    var cursorWorkY = (anchorTL.y - work.minY) * anchorScale
    let capW = intArg(args, "capW", 0)
    let capH = intArg(args, "capH", 0)
    if capW > 0 && capH > 0 {
      workW = CGFloat(capW)
      workH = CGFloat(capH)
      cursorWorkX = CGFloat(intArg(args, "capX", 0))
      cursorWorkY = CGFloat(intArg(args, "capY", 0))
    }

    let ok = ensurePanel(width: widthPx, height: heightPx)
    if ok, let panel = panel, let webView = webView {
      // On-screen, invisible, mouse-transparent measurement parking (see the
      // file header for why not off-screen).
      let size = NSSize(width: CGFloat(widthPx) / anchorScale, height: CGFloat(heightPx) / anchorScale)
      webView.alphaValue = 0
      panel.ignoresMouseEvents = true
      panel.hasShadow = false
      panel.setFrame(appKitRect(topLeft: anchorTL, size: size), display: true)
      panel.orderFrontRegardless()
      measuring = true
      visible = false
    }
    globalLookupNativeLog(
      "showAt: ok=\(ok) atCursor=\(atCursor) pending=(\(Int(pendingX)),\(Int(pendingY))) "
        + "scale=\(anchorScale) work=\(Int(workW))x\(Int(workH))")
    return [
      "ok": ok,
      "workW": Double(workW),
      "workH": Double(workH),
      "cursorWorkX": Double(cursorWorkX),
      "cursorWorkY": Double(cursorWorkY),
      "monitorDpr": Double(anchorScale),
    ]
  }

  /// Makes the parked panel visible + interactive and arms the dismissal
  /// monitors (the Windows Reveal/RevealStack tail).
  private func present() {
    guard let panel = panel, let webView = webView else { return }
    webView.alphaValue = 1
    panel.ignoresMouseEvents = false
    panel.hasShadow = true
    panel.orderFrontRegardless()
    panel.invalidateShadow()
    measuring = false
    visible = true
    revealed = true
    armDismissMonitors()
  }

  private func reveal(width: Int, height: Int) {
    guard !captureSuppressed, !routeDismissed, showArmed, let panel = panel else { return }
    var size = panel.frame.size
    if width > 0 { size.width = CGFloat(width) / anchorScale }
    if height > 0 { size.height = CGFloat(height) / anchorScale }
    let topLeft = NSPoint(x: pendingX / anchorScale, y: pendingY / anchorScale)
    let (clampedTL, clampedSize) = clampToWorkArea(topLeft: topLeft, size: size)
    panel.setFrame(appKitRect(topLeft: clampedTL, size: clampedSize), display: true)
    present()
    // BUG-2123 parity: this legacy path places the window at the cursor at the
    // single-card size; undo the host's pre-shift so the root card is not
    // pushed outside the window.
    evaluate(
      "(function(){var h=window.__globalLookupHost;"
        + "if(h&&typeof h.resetLayerOffsetForLegacyReveal==='function'){"
        + "h.resetLayerOffsetForLegacyReveal();}})();")
  }

  private func beginGeometryRequest(_ epoch: Int64) -> Bool {
    if epoch < 0 { return false }
    if epoch == 0 { return latestGeometryEpoch == 0 }
    if epoch < latestGeometryEpoch { return false }
    if epoch > latestGeometryEpoch { latestGeometryEpoch = epoch }
    return true
  }

  private func revealStack(
    dx: Int, dy: Int, width: Int, height: Int, bboxLeft: Double, bboxTop: Double,
    geometryEpoch: Int64
  ) {
    guard !captureSuppressed, !routeDismissed, showArmed, beginGeometryRequest(geometryEpoch),
          let panel = panel, width > 0, height > 0
    else { return }
    let intended = NSPoint(
      x: (pendingX + CGFloat(dx)) / anchorScale, y: (pendingY + CGFloat(dy)) / anchorScale)
    let size = NSSize(width: CGFloat(width) / anchorScale, height: CGFloat(height) / anchorScale)
    let (clampedTL, clampedSize) = clampToWorkArea(topLeft: intended, size: size)
    panel.setFrame(appKitRect(topLeft: clampedTL, size: clampedSize), display: true)
    present()
    // TODO-1231 P2 / BUG-859 parity: content shift AFTER the window move, with
    // any work-area clamp delta folded in. Points == CSS px here (the WKWebView
    // rasterizes at the anchor screen's scale, which is the dpr the host uses).
    let clampDx = Double(clampedTL.x - intended.x)
    let clampDy = Double(clampedTL.y - intended.y)
    evaluate(
      "window.__globalLookupHost && window.__globalLookupHost.commitLayerShift("
        + "\(bboxLeft + clampDx), \(bboxTop + clampDy), \(geometryEpoch));")
  }

  private func resizeTo(width: Int, height: Int) {
    guard let panel = panel, width > 0, height > 0 else { return }
    let topLeft = topLeftPoint(fromAppKit: NSPoint(x: panel.frame.minX, y: panel.frame.maxY))
    let size = NSSize(width: CGFloat(width) / anchorScale, height: CGFloat(height) / anchorScale)
    let (clampedTL, clampedSize) = clampToWorkArea(topLeft: topLeft, size: size)
    panel.setFrame(appKitRect(topLeft: clampedTL, size: clampedSize), display: true)
    panel.invalidateShadow()
  }

  private var isShowing: Bool {
    return visible && (panel?.isVisible ?? false)
  }

  /// The single dismissal funnel (TODO-1233): every genuine dismissal
  /// (click-outside / app switch / JS dismiss) and the programmatic
  /// between-lookups reset (notify=false) go through here.
  private func hide(notify: Bool) {
    lookupPinned = false
    let previousKeyWindow = takeTextInputState()
    let wasShowing = visible
    let hiddenRoute = route
    captureSuppressed = false
    captureGeneration = 0
    expectedActivationPid = 0
    visible = false
    revealed = false
    measuring = false
    showArmed = false
    if notify {
      routeDismissed = true
    }
    disarmDismissMonitors()
    endResizeTracking(report: false)
    if let panel = panel {
      panel.orderOut(nil)
      panel.ignoresMouseEvents = true
      panel.hasShadow = false
      webView?.alphaValue = 0
    }
    if let window = previousKeyWindow, window.isVisible { window.makeKey() }
    if notify && wasShowing {
      channel.invokeMethod("overlayHidden", arguments: hiddenRoute.envelope)
    }
  }

  // MARK: Card text input (decision 7kbmnugTRi-window)

  /// Lends the keyboard to the card (true) or takes it back (false); returns
  /// whether the card holds it now.
  private func setCardTextInput(_ active: Bool) -> Bool {
    guard active else {
      endTextInput()
      return false
    }
    guard isShowing, revealed, !captureSuppressed, let panel = panel, let webView = webView else {
      return false
    }
    if !textInputActive {
      keyWindowBeforeTextInput = NSApp.keyWindow === panel ? nil : NSApp.keyWindow
    }
    panel.acceptsTextInput = true
    panel.makeKey()
    panel.makeFirstResponder(webView)
    textInputActive = panel.isKeyWindow
    if !textInputActive { panel.acceptsTextInput = false }
    globalLookupNativeLog("text input begin key=\(textInputActive)")
    return textInputActive
  }

  /// Clears the text-input state first, so the resignKey that follows is our
  /// own hand-back and not a focus loss. Returns the own window to make key.
  private func takeTextInputState() -> NSWindow? {
    let previous = textInputActive ? keyWindowBeforeTextInput : nil
    textInputActive = false
    keyWindowBeforeTextInput = nil
    panel?.acceptsTextInput = false
    return previous
  }

  private func endTextInput() {
    guard textInputActive else { return }
    let previous = takeTextInputState()
    guard let panel = panel else { return }
    panel.makeFirstResponder(nil)
    // AppKit has no "give key status back" call: a key panel keeps the keyboard
    // until it leaves the screen. Re-ordering it in the same run loop turn
    // returns the keyboard to the active app without taking the card away.
    if panel.isKeyWindow {
      panel.orderOut(nil)
      if visible && !captureSuppressed { panel.orderFrontRegardless() }
    }
    if let window = previous, window.isVisible { window.makeKey() }
  }

  /// The user moved the keyboard elsewhere while editing: an unpinned card
  /// closes, like any other click-away.
  private func handleTextInputFocusLoss() {
    guard textInputActive, let panel = panel, !panel.isKeyWindow else { return }
    _ = takeTextInputState()
    guard !captureSuppressed, !lookupPinned else { return }
    hide(notify: true)
  }

  private func suspendForCapture(_ generation: Int64) -> Bool {
    guard generation > 0, routeBound, !captureSuppressed, visible else { return false }
    captureSuppressed = true
    captureGeneration = generation
    panel?.orderOut(nil)
    return true
  }

  private func restoreAfterCapture(_ generation: Int64, returnForeground: Int64 = 0) -> Bool {
    guard generation > 0, captureSuppressed, captureGeneration == generation else { return false }
    captureSuppressed = false
    captureGeneration = 0
    // 反馈 6RETmKY1TH：卡片收起期间主窗被临时拉到前台（框选截图），放回卡片前先把
    // 前台交还给发起查词时用户在用的 app（Dart 经 floating_ball 通道的
    // foregroundAppToken 记下的 pid；0 = 不交还）。
    if returnForeground > 0,
      let app = NSRunningApplication(processIdentifier: pid_t(returnForeground)),
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isActive
    {
      expectedActivationPid = app.processIdentifier
      if !app.activate(options: []) {
        expectedActivationPid = 0
      }
    }
    if visible {
      panel?.orderFrontRegardless()
    }
    return true
  }

  // MARK: Dismissal monitors (armed only while the card is on-screen)

  private func armDismissMonitors() {
    if globalClickMonitor == nil {
      // Clicks in OTHER apps never reach our own event queue: a global monitor
      // fires only for them, so any hit is by definition outside the card.
      globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      ) { [weak self] _ in
        // 收起中（suspendForCapture）卡片不在屏上，点哪儿都不是「点卡外」。
        // 卡内改句子时，点输入法候选窗（别的进程）也会到这里：是否关卡只看键盘有没有
        // 真被拿走（handleTextInputFocusLoss）。
        guard let self = self, !self.captureSuppressed, !self.lookupPinned, !self.textInputActive
        else { return }
        self.hide(notify: true)
      }
    }
    if localClickMonitor == nil {
      // Clicks in our own process: inside the panel -> forward to the host,
      // which owns the per-shell geometry and decides card-vs-gap (TODO-867
      // C4/E2); any other own window (the main Flutter window) -> dismiss.
      localClickMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      ) { [weak self] event in
        // 收起中（suspendForCapture，例如截屏识字在主窗里框选截图）：点主窗不关卡。
        guard let self = self, self.visible, !self.captureSuppressed, !self.lookupPinned,
          !self.textInputActive, let panel = self.panel
        else { return event }
        if event.window === panel {
          let p = event.locationInWindow
          let localX = Double(p.x)
          let localY = Double(panel.frame.height - p.y)
          self.evaluate(
            "window.__globalLookupHost && window.__globalLookupHost.handleGlobalClick("
              + "\(localX), \(localY));")
        } else {
          self.hide(notify: true)
        }
        return event
      }
    }
    if activationObserver == nil {
      // The user switched to another app (Cmd-Tab etc.) — the Windows
      // EVENT_SYSTEM_FOREGROUND hook; own-process activation is skipped.
      activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] note in
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
          return
        }
        guard let self = self, !self.captureSuppressed, !self.lookupPinned else { return }
        // 本进程主动交还前台（restoreAfterCapture 的 returnForeground）：放过这一次。
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           self.expectedActivationPid != 0,
           app.processIdentifier == self.expectedActivationPid {
          self.expectedActivationPid = 0
          return
        }
        self.hide(notify: true)
      }
    }
  }

  private func disarmDismissMonitors() {
    if let m = globalClickMonitor {
      NSEvent.removeMonitor(m)
      globalClickMonitor = nil
    }
    if let m = localClickMonitor {
      NSEvent.removeMonitor(m)
      localClickMonitor = nil
    }
    if let o = activationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(o)
      activationObserver = nil
    }
  }

  // MARK: Global mouse side-button trigger (TODO-1066)

  /// button = DOM MouseEvent.button (3 = back, 4 = forward; same numbering as
  /// NSEvent.buttonNumber); 0 = unregister. Observe-only, like the Windows
  /// RawInput listener: the click still reaches the app under the cursor.
  /// Registered only while a side button is actually bound (BUG-1077 spirit:
  /// no system-wide listener for users who never use the feature).
  private func setGlobalMouseTrigger(_ button: Int) -> Bool {
    if let m = mouseTriggerMonitor {
      NSEvent.removeMonitor(m)
      mouseTriggerMonitor = nil
    }
    mouseTriggerButton = 0
    guard button == 3 || button == 4 else { return button == 0 }
    mouseTriggerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) {
      [weak self] event in
      guard let self = self, event.buttonNumber == self.mouseTriggerButton else { return }
      self.channel.invokeMethod("globalMouseTrigger", arguments: nil)
    }
    mouseTriggerButton = button
    return mouseTriggerMonitor != nil
  }

  // MARK: Host-chrome window resize (Phase C grip)

  private func beginWindowResize() {
    guard let panel = panel, visible else { return }
    endResizeTracking(report: false)
    resizeStartFrame = panel.frame
    resizeStartMouse = NSEvent.mouseLocation
    resizeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) {
      [weak self] event in
      guard let self = self, let panel = self.panel else { return event }
      if event.type == .leftMouseDragged {
        let loc = NSEvent.mouseLocation
        let dx = loc.x - self.resizeStartMouse.x
        let dy = self.resizeStartMouse.y - loc.y
        let w = max(120, self.resizeStartFrame.width + dx)
        let h = max(80, self.resizeStartFrame.height + dy)
        panel.setFrame(
          NSRect(x: self.resizeStartFrame.minX, y: self.resizeStartFrame.maxY - h, width: w, height: h),
          display: true)
      } else {
        self.endResizeTracking(report: true)
      }
      return event
    }
  }

  /// Ends the drag; `report` mirrors WM_EXITSIZEMOVE: endLiveResize first, then
  /// windowMoved [left, top, w, h, startW, startH] in physical px for Dart to
  /// persist the overlay size.
  private func endResizeTracking(report: Bool) {
    guard let m = resizeMonitor else { return }
    NSEvent.removeMonitor(m)
    resizeMonitor = nil
    guard report, let panel = panel else { return }
    panel.invalidateShadow()
    evaluate("window.__globalLookupHost && window.__globalLookupHost.endLiveResize();")
    let tl = topLeftPoint(fromAppKit: NSPoint(x: panel.frame.minX, y: panel.frame.maxY))
    let s = anchorScale
    let body = "{\"handler\":\"windowMoved\",\"args\":["
      + "\(Int(tl.x * s)),\(Int(tl.y * s)),\(Int(panel.frame.width * s)),\(Int(panel.frame.height * s)),"
      + "\(Int(resizeStartFrame.width * s)),\(Int(resizeStartFrame.height * s))]}"
    channel.invokeMethod("jsMessage", arguments: routedPayload(body, route: route))
  }

  // MARK: JS execution

  private func evaluate(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
    guard let webView = webView else {
      completion?(nil, nil)
      return
    }
    webView.evaluateJavaScript(script) { value, error in
      completion?(value, error)
    }
  }

  /// `script` is the COMPLETE render script built in Dart (settings +
  /// lookupEntries + renderPopup). Cached until the host document finished
  /// loading (renderPopup must exist) — last-wins, like pending_json_.
  private func render(_ script: String) {
    if routeDismissed {
      return
    }
    if recovering || !webViewReady || webView == nil {
      pendingScript = script
      return
    }
    evaluate(script) { [weak self] _, error in
      // A JS exception still completes normally; only an infra-level failure
      // (dead content process) surfaces as an error here.
      if let error = error as NSError?, error.domain == WKError.errorDomain,
         error.code == WKError.webContentProcessTerminated.rawValue {
        self?.recoverDeadWebView(replay: script)
      }
    }
  }

  private static let allowedGamepadActions: Set<String> = ["next", "prev", "mine", "audio", "scroll"]

  private func dispatchGamepadAction(_ action: String, dy: Double) {
    guard webViewReady, !recovering,
          GlobalLookupOverlayController.allowedGamepadActions.contains(action)
    else { return }
    evaluate(
      "window.__globalLookupHost && window.__globalLookupHost.gamepadAction('\(action)', \(dy));")
  }

  /// `jsValue` is a ready JS string literal (Dart double-encodes it); the
  /// adapter JSON.parses it. Spliced verbatim like the Windows runner.
  private func resolveBridge(id: Int64, jsValue: String) {
    evaluate("window.__fushiBridgeResolve && window.__fushiBridgeResolve(\(id), \(jsValue));")
  }

  /// TODO-1268 parity: rebuild a dead content process in place, replaying the
  /// last render once the host document has reloaded.
  private func recoverDeadWebView(replay: String?) {
    if let replay = replay, !replay.isEmpty {
      pendingScript = replay
    }
    webViewReady = false
    latestGeometryEpoch = 0
    if recovering { return }
    recovering = true
    reportError("overlay web content process died; reloading host document")
    loadHostDocument()
  }

  private func reportError(_ message: String) {
    globalLookupNativeLog("ERROR: \(message)")
    channel.invokeMethod("nativeError", arguments: message)
  }

  // MARK: WKNavigationDelegate

  /// Main-frame commits only (WKNavigationDelegate never reports sub-frame
  /// navigations here). Mirrors the Windows ContentLoading reset: a new
  /// top-level document starts unlocked; a merely *started* navigation does
  /// not unlock, since it can still be cancelled while the locked page lives.
  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    bridgeLockToken = nil
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    webViewReady = true
    recovering = false
    if let script = pendingScript {
      pendingScript = nil
      render(script)
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    reportError("overlay host navigation failed: \(error.localizedDescription)")
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
  ) {
    reportError("overlay host provisional navigation failed: \(error.localizedDescription)")
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    recoverDeadWebView(replay: pendingScript)
  }

  // MARK: WKScriptMessageHandler (chrome.webview.postMessage stand-in)

  /// Bridge handlers whose Promise is settled by the main Dart engine
  /// (ResolveBridge) instead of the immediate `null` — the exact list the
  /// Windows router keeps (see global_lookup_window.cpp WebMessageReceived).
  private static let deferredHandlers: Set<String> = [
    "resolveWordAudio", "listWordAudioSources", "queryLocalAudio", "favoriteEntry",
    "favoriteCheck",
    "mineEntry", "duplicateCheck", "overwriteTargetNoteId", "updateEntry",
    "findMinedMatches", "openMinedNote", "swapMainDefinition", "openInAnki",
    "miningSchemeDecks", "miningDecks", "popupSettings",
    "srsTermStatus", "srsTermStatusBatch", "kanjiStrokes", "srsOpenCard",
    "queueOverwrite", "retryQueuedMine",
    // In-card sentence editing: keyboard loan + the sentence to edit.
    "cardTextInput",
    // BUG-6132: dictionary script source / media bytes for the sandbox srcdoc.
    "getDictAsset",
    // Dictionary scripts' localStorage (decision c3n-b6Qmjg): snapshot load and
    // writes, answered by the main Dart engine (dictStorageBridgeReply).
    "dictStorage",
    // Popup in-content search inflection matching: one batch of word forms →
    // lemmas from the main Dart engine (popupLemmasBridgeReply).
    "popupLemmas",
  ]

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.name == kScriptMessageName, var body = message.body as? String else { return }
    guard let data = body.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          let dict = object as? [String: Any]
    else { return }
    let handler = dict["handler"] as? String ?? ""
    // Fushi bridge lock — handled natively, never forwarded to Dart.
    if handler == kBridgeLockHandler {
      handleBridgeLockRequest(message)
      return
    }
    guard authorizeLockedBridgeMessage(message, dict: dict, body: &body) else { return }
    let messageRoute = routeForMessage(dict)

    switch handler {
    case "pinLookup", "unpinLookup":
      if visible, messageRoute.source == "desktop", messageRoute.source == route.source,
         messageRoute.routeEpoch == route.routeEpoch, messageRoute.lookupEpoch == route.lookupEpoch {
        lookupPinned = handler == "pinLookup"
      }
      return
    case "shellRects":
      // Window-region truth for the Win32 HRGN clip. The WKWebView is
      // per-pixel transparent already, so nothing to apply; not forwarded
      // (Windows does not forward it either).
      return
    case "beginWindowResize":
      beginWindowResize()
      return
    default:
      break
    }

    channel.invokeMethod("jsMessage", arguments: routedPayload(body, route: messageRoute))

    // Resolve the callHandler promise so popup.js await-points never hang;
    // deferred handlers get their real reply via resolveBridge from Dart.
    if !GlobalLookupOverlayController.deferredHandlers.contains(handler),
       let bridgeId = (dict["__bridgeId"] as? NSNumber)?.int64Value {
      evaluate("window.__fushiBridgeResolve && window.__fushiBridgeResolve(\(bridgeId), null);")
    }
  }

  // MARK: Fushi bridge lock (docs/specs/2026-10-23-dictionary-script-sandbox.md)
  //
  // Same contract as global_lookup_window.cpp HandleBridgeLockRequest /
  // AuthorizeLockedBridgeMessage. global_lookup_host.js (top-level host
  // document) forwards a popup document's callHandler('_fushiLockBridge') as
  // { handler: '_fushiLockBridge' }; the token goes back ONLY to the host
  // closure via window.__fushiBridgeLockResult, and from then on the host
  // stamps it first on every message it posts.
  //
  // Unlike WebView2, the chrome.webview shim (and so the WKScriptMessageHandler)
  // exists in EVERY frame, including a dictionary's sandboxed srcdoc iframe.
  // That iframe has an opaque origin, so it can neither read the host closure
  // (token) nor pass the frame check: once locked, only the main frame of the
  // fushi-popup:// host document is heard (the second gate, spec item 7).

  private func isBridgeHostFrame(_ message: WKScriptMessage) -> Bool {
    let frame = message.frameInfo
    guard frame.isMainFrame else { return false }
    let origin = frame.securityOrigin
    guard origin.protocol == kPopupAssetScheme, origin.host == kPopupAssetHost else { return false }
    return frame.request.url?.path == "/\(kPopupHostDocument)"
  }

  private func handleBridgeLockRequest(_ message: WKScriptMessage) {
    var token: String?
    if bridgeLockToken != nil {
      globalLookupNativeLog("[bridge-lock][warn] refused _fushiLockBridge: already locked")
    } else if !isBridgeHostFrame(message) {
      globalLookupNativeLog(
        "[bridge-lock][warn] refused _fushiLockBridge from frame "
          + "\(message.frameInfo.request.url?.absoluteString ?? "?") "
          + "main=\(message.frameInfo.isMainFrame)")
    } else if let generated = GlobalLookupOverlayController.generateBridgeLockToken() {
      bridgeLockToken = generated
      token = generated
    } else {
      globalLookupNativeLog("[bridge-lock][warn] refused _fushiLockBridge: SecRandomCopyBytes failed")
    }
    // The token is lower-case hex, safe to splice as a JS string literal.
    let arg = token.map { "'\($0)'" } ?? "false"
    evaluate("window.__fushiBridgeLockResult && window.__fushiBridgeLockResult(\(arg));")
  }

  /// Unlocked: legacy behaviour, byte-for-byte. Locked: the message must come
  /// from the host document's main frame and carry the token; the token
  /// (which the host puts FIRST) is stripped so Dart never sees it.
  private func authorizeLockedBridgeMessage(
    _ message: WKScriptMessage, dict: [String: Any], body: inout String
  ) -> Bool {
    guard let expected = bridgeLockToken else { return true }
    guard isBridgeHostFrame(message),
          let token = dict[kBridgeTokenField] as? String,
          GlobalLookupOverlayController.bridgeTokensEqual(token, expected)
    else {
      globalLookupNativeLog(
        "[bridge-lock][warn] dropped message on locked bridge "
          + "(missing/invalid token or unexpected frame "
          + "\(message.frameInfo.request.url?.absoluteString ?? "?") "
          + "main=\(message.frameInfo.isMainFrame))")
      return false
    }
    let prefix = "{\"\(kBridgeTokenField)\":\"\(token)\""
    if body.hasPrefix(prefix) {
      let rest = body.dropFirst(prefix.count)
      if rest.first == "," {
        body = "{" + rest.dropFirst()
      } else if rest.first == "}" {
        body = "{" + rest
      }
    }
    return true
  }

  /// >=128 bit random token: 32 bytes from the system CSPRNG, lower hex.
  private static func generateBridgeLockToken() -> String? {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      return nil
    }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }

  /// Constant-time comparison (no early exit on the first differing byte).
  private static func bridgeTokensEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8)
    let y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<x.count { diff |= x[i] ^ y[i] }
    return diff == 0
  }

  private func routeForMessage(_ dict: [String: Any]) -> GlobalLookupRouteContext {
    var r = route
    if let source = dict["__source"] as? String, source == "desktop" || source == "galCard" {
      r.source = source
    }
    if let epoch = (dict["__routeEpoch"] as? NSNumber)?.int64Value, epoch >= 0 {
      r.routeEpoch = epoch
    }
    if let epoch = (dict["__lookupEpoch"] as? NSNumber)?.int64Value, epoch >= 0 {
      r.lookupEpoch = epoch
    }
    return r
  }

  private func routedPayload(_ json: String, route: GlobalLookupRouteContext) -> [String: Any] {
    var envelope = route.envelope
    envelope["payload"] = json
    return envelope
  }

  /// Installed at document start in every frame: the WebView2 API surface the
  /// popup adapter + host post through. Objects are serialized here (the
  /// Windows side receives them as JSON via get_WebMessageAsJson).
  private static let chromeWebViewShim = """
    (function () {
      if (window.chrome && window.chrome.webview &&
          typeof window.chrome.webview.postMessage === 'function') {
        return;
      }
      window.chrome = window.chrome || {};
      window.chrome.webview = {
        postMessage: function (message) {
          try {
            window.webkit.messageHandlers.\(kScriptMessageName).postMessage(
                JSON.stringify(message));
          } catch (e) {
            // No bridge in this realm: drop (matches the adapter's own guard).
          }
        }
      };
    })();
    """

  // MARK: Test hooks (FUSHI_TEST_INPUT only)

  private func debugEvaluate(_ script: String, result: @escaping FlutterResult) {
    evaluate(script) { value, error in
      if let error = error {
        result(FlutterError(code: "js_error", message: error.localizedDescription, details: nil))
        return
      }
      if let value = value {
        result(String(describing: value))
      } else {
        result(nil)
      }
    }
  }

  /// Native-side visibility facts for the itest: whether AppKit/WindowServer
  /// consider the panel on-screen (WebKit derives document.visibilityState —
  /// and therefore requestAnimationFrame — from the window's occlusion state).
  private func debugWindowState() -> String {
    guard let panel = panel, let webView = webView else { return "panel=nil" }
    let occluded = !panel.occlusionState.contains(.visible)
    let screenDesc = panel.screen.map {
      "\(Int($0.frame.width))x\(Int($0.frame.height))@\($0.backingScaleFactor)"
    } ?? "none"
    let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    return "isVisible=\(panel.isVisible) occluded=\(occluded) onScreen=\(panel.isOnActiveSpace) "
      + "frame=\(NSStringFromRect(panel.frame)) screen=\(screenDesc) "
      + "webAlpha=\(webView.alphaValue) webHidden=\(webView.isHiddenOrHasHiddenAncestor) "
      + "ignoresMouse=\(panel.ignoresMouseEvents) level=\(panel.level.rawValue) "
      + "displayAsleep=\(displayAsleep) visible=\(visible) measuring=\(measuring)"
  }

  private func debugSnapshot(path: String, result: @escaping FlutterResult) {
    guard let webView = webView, !path.isEmpty else {
      result(false)
      return
    }
    let config = WKSnapshotConfiguration()
    webView.takeSnapshot(with: config) { image, error in
      guard let image = image, error == nil,
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
      else {
        result(false)
        return
      }
      do {
        try png.write(to: URL(fileURLWithPath: path))
        result(true)
      } catch {
        result(false)
      }
    }
  }
}
