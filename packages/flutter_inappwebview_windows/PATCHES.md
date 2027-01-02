# Fushi patches

This package is Fushi's fork of `flutter_inappwebview_windows` 0.6.0 (see
`CLAUDE.md`). This file records the security-relevant deviations from upstream
so a future rebase can carry them over deliberately.

## Bridge lock (`_fushiLockBridge`, 2026-10-23)

Contract: `docs/specs/2026-10-23-dictionary-script-sandbox.md`, section
"JS ↔ 原生契约：桥锁定". The dictionary popup runs dictionary scripts in a
`<iframe sandbox="allow-scripts" srcdoc>` and then locks the bridge so that
nothing but its own top-level document can reach native handlers.

- `windows/plugin_scripts_js/javascript_bridge_js.h`: `callHandler` is now a
  closure. `callHandler('_fushiLockBridge')` is intercepted there (never
  dispatched to an app handler): only the top frame may ask, once per document.
  It posts `{name: '_fushiLockBridge'}`; native replies through
  `flutter_inappwebview._fushiLockResult(id, token|false)`. The token stays in
  the closure (never on `window`); the Promise resolves to
  `'fushi-bridge-locked-v1'` on success and `false` otherwise. `callHandler`
  posts issued while the lock request is in flight are queued and flushed with
  the token, because native rejects tokenless messages as soon as it locked.
  Every `callHandler` message carries `body._fushiBridgeToken` once locked.
  This is the plugin's only JS→native call site (`callAsyncJavaScript` and
  `evaluateJavascript` go through CDP / `ExecuteScript`, not `postMessage`).
- `windows/in_app_webview/in_app_webview.cpp`:
  - `handleBridgeLockRequest`: 32 random bytes from `BCryptGenRandom`
    (system-preferred RNG) → 64-char hex token; refused (reply `false`, keep
    the old token) when already locked, when the sender's
    `ICoreWebView2WebMessageReceivedEventArgs::get_Source` is empty or
    `about:srcdoc`, or when the RNG fails. The reply is evaluated in the top
    document only.
  - `add_WebMessageReceived`: once locked, a message is dispatched only if its
    token matches (constant-time compare) **and** its Source equals the
    locking document's Source or the current top-level `get_Source` (same
    document `pushState`). Everything else is dropped with a
    `[bridge-lock][warn]` line on stderr / `OutputDebugString` (also in
    release builds). Unlocked WebViews behave exactly as before. JSON parsing
    of the message no longer throws on malformed input.
  - `add_ContentLoading` clears the token: it fires only when the top-level
    frame commits a new document (not for fragment / `pushState`, not for
    sub-frames). It is deliberately not cleared on `NavigationStarting`, since
    a started navigation can be cancelled or become a download while the
    locked document stays alive.

### Do sub-frame `chrome.webview.postMessage` calls reach `WebMessageReceived`?

Per the WebView2 SDK 1.0.2792.45 docs shipped in the NuGet package
(`lib/net462/Microsoft.Web.WebView2.Core.xml`): `CoreWebView2.WebMessageReceived`
"is raised when … the top-level document of the WebView runs
`window.chrome.webview.postMessage`", while an iframe's `postMessage` raises
`CoreWebView2Frame.WebMessageReceived` instead. This plugin never subscribes to
`FrameCreated` / frame message events, so sub-frame calls are not delivered at
all (which is also why sub-frame `callHandler` never worked on Windows). The
Source check is therefore defence in depth, not the primary gate. Not yet
verified at runtime on this machine.

## No Flutter focus request on mouse down (BUG-3858, 2026-10-28)

- `custom_platform_view.dart` `onPointerDown`: upstream called
  `_focusNode.requestFocus()` (plus a 50 ms retry) whenever the platform-view
  focus node lacked focus. Since Flutter's multi-view focus API, a focus request
  inside a view whose native window lost focus makes the framework call
  `requestViewFocusChange(focused)`, and the Windows engine answers with
  `SetFocus` on the Flutter view HWND. WebView2 has just moved Win32 focus to
  Chromium for the same click, so the two fight; the page sees a `window` blur
  on every click and focus-sensitive popups (the YouTube settings menu's
  sub-panels) close. Removed: clicking web content leaves keyboard focus with
  WebView2, and Flutter parks focus at the root scope via the engine's
  `unfocused` view event. Test: `test/pointer_down_view_focus_test.dart`.

## Composition host HWND is a hidden child, not an owned top-level (BUG-3871, 2026-10-28)

- `in_app_webview_manager.cpp` `createInAppWebView`: upstream created the
  WebView2 host window with style `0` and the Flutter view as "parent", which
  makes it an **owned top-level** window. Chromium parks its keyboard-focus
  window (`Chrome_WidgetWin_0`) under that host, so as soon as the page takes
  focus the active window switches to the hidden host and the app window
  deactivates. The user's next real mouse click has to re-activate the app
  window; the runner's `WM_ACTIVATE` handler restores focus to the Flutter view,
  so the page gets `blur` before `mousedown` and focus-sensitive popups close
  (every YouTube settings sub-menu). Composition mode now creates the host with
  `WS_CHILD` (still not `WS_VISIBLE`), keeping Chromium's focus window inside
  the app window's tree. Flutter-synthesised pointers bypass Windows activation
  and could not see this; evidence comes from the real-mouse mode of
  `fushi/integration_test/web_browser_youtube_menu_probe_itest.dart`.
  Test: `test/composition_host_child_window_test.dart`.

## Capacity-sized shared texture and WGC frame pool (BUG-3913, 2026-10-31)

- `texture_bridge_gpu.cc` / `texture_bridge.cc`: upstream recreated both the
  WGC capture frame pool (`RecreateFramePoolLocked`, exact-size compare) and the
  shared destination texture handed to Flutter (`EnsureSurface`, exact-size
  compare) on every WebView resize. Neither is reclaimed: the Flutter engine /
  ANGLE keeps what it opened for each retired DXGI share handle, and every
  closed frame pool leaves roughly one pool buffer behind in the system. At 4K
  200% every resize cost ~130 MB of fushi.exe dedicated VRAM, forever.
- Dart (`texture_capacity.dart`) now computes a grow-only capacity (256 px
  steps, ×1.5 growth, capped at the display size) and sends it as the 4th/5th
  `setSize` argument. The frame pool is created at `max(capture size,
  capacity)` and only recreated when that no longer fits; frames carry their
  `ContentSize`. The shared texture is allocated at the capacity, the content is
  copied into its top-left corner (`CopySubresourceRegion`), and the rest is
  cleared to transparent whenever the content size changes.
- The engine always maps the whole texture onto the `Texture` widget's box
  (`visible_width` is not a crop), so `CustomPlatformView` lays the `Texture`
  out at `capacity / scale` inside `ClipRect` + top-left `OverflowBox`: texels
  stay 1:1 with physical pixels and only the visible content shows.
  `SelectSurfaceSize` keeps serving the old-capacity texture while the engine
  still paints a frame laid out for it (the request size it passes is the
  `Texture` box), so a capacity switch never draws one stretched frame.
- `GetSurfaceDescriptor` no longer rewrites `output_size_` from the engine
  request: that request is the capacity box now, not the visible size.
- Shader chains (libplacebo) render into private, non-shared intermediates and
  are then copied into the shared texture.
- Tests: `test/texture_capacity_test.dart` (policy), source guard
  `fushi/test/build/webview_texture_capacity_guard_test.dart`.

## WGC frames pulled on a compositor-clocked worker thread (BUG-4108, 2026-11-05)

- `texture_bridge.cc`: frames used to be pulled by a `DispatcherQueueTimer` on
  the platform thread (merged with the Dart UI thread), with a single-buffer
  frame pool, and the raster callback copied straight out of the WGC buffer.
  The tick phase had nothing to do with DWM frames, so `MarkTextureFrameAvailable`
  landed before or after the next Flutter vsync at random: ~10 of every ~57
  captured frames per second were overwritten or repeated (raster interval p95
  33.8 ms during lyrics wheel scrolling, page rAF a steady 16.7 ms).
- Each frame pool now has its own worker thread (`RunFrameWorker`) that waits
  on `DCompositionWaitForCompositorClock` (high-resolution waitable timer at the
  DWM refresh period as a fallback) together with a stop event, drains a
  free-threaded 2-buffer pool keeping only the newest frame, copies it into a
  private staging texture (`WgcFrameMailbox`) and releases the WGC frame at
  once. There is still no `FrameArrived` subscription (BUG-209/BUG-163).
- Delivery hops back to the platform thread through an agile
  `IDispatcherQueueHandler`: `DeliverFrameLocked` keeps every old check
  (invalidation gate, resize/recreate, fps limit, `IsProcessExiting`) before
  `frame_available_()`. The raster callback copies staging → the fixed-handle
  shared texture under the mailbox lock. The plugin D3D11 device has
  `SetMultithreadProtected(TRUE)`.
- Retire order: invalidate delivery → signal stop → join the worker → close
  session → close pool → registry `MarkRetired`.
- Diagnostics: `windows/utils/wgc_pacing_probe.h` (`FUSHI_WGC_PACING_PROBE=1`,
  off by default) writes a once-per-second `evt=pacing` line to
  `wgc_capture.log`.
- Tests: source guards `fushi/test/widgets/texture_bridge_stop_guard_test.dart`,
  `wgc_pump_tick_agile_guard_test.dart`, `wgc_pump_interval_guard_test.dart`,
  `wgc_capture_logging_guard_test.dart`, `inappwebview_windows_native_guards_test.dart`.

## `contentEncoding` is the charset (BUG-4108, 2026-11-05)

- `windows/utils/content_type.h` `contentTypeWithCharset`, used by
  `types/web_resource_response.cpp` and `types/custom_scheme_response.cpp`.
  Upstream appended `contentEncoding` as an HTTP `Content-Encoding` header. In
  the platform interface it is the response charset (Android
  `WebResourceResponse`'s `encoding`, iOS `textEncodingName`), so it now rides
  as the `charset=` parameter of `Content-Type` and no `Content-Encoding` header
  is emitted. Without it WebView2 decoded intercepted documents lacking
  `<meta charset>` with the system ANSI code page (GBK on zh-CN): EPUB chapters
  showed UTF-8 curly quotes as mojibake. Unchanged when the type already has a
  `charset=` parameter, or when `contentEncoding` is empty or `binary`.
  The Linux fork carries the same helper (`linux/utils/content_type.h`).
- Keep `content_type.h` pure ASCII: MSVC reads sources in the system code page
  and the plugin builds with `/WX`, so a non-ASCII comment fails with C4819.

## Sync composition host visibility & `WS_CHILD` position (BUG-5186, 2026-11-21)

- `windows/in_app_webview/in_app_webview_manager.{h,cpp}`: register a
  top-level `WindowProc` delegate (observe only, always `std::nullopt`) on
  `WM_WINDOWPOSCHANGED` (`SWP_HIDEWINDOW` / `IsIconic` / `IsWindowVisible`),
  plus `WM_SIZE` / `WM_SHOWWINDOW` as redundant visibility signals, forwarding
  host visibility to all active and `keepAlive` WebViews. Without this,
  minimizing or hiding the Fushi window left composition-mode WebView2
  `Chrome_WidgetWin_1` proxy windows hit-testable on the desktop, swallowing
  clicks (`window_manager` also eats `WM_SIZE` `SIZE_MINIMIZED`).
  New / reused WebViews read the live top-level state (`isHostWindowVisible()`);
  nothing is cached at plugin registration, when the main window is not shown
  yet. No `WM_MOVE` handling: top-level moves only need
  `NotifyParentWindowPositionChanged()`, done from `WM_WINDOWPOSCHANGED`.
- `windows/custom_platform_view/custom_platform_view.cc` and
  `windows/in_app_webview/in_app_webview.{h,cpp}`:
  - `isPaused_` (Dart `pause()`) and `hostWindowVisible_` are independent;
    `put_IsVisible` = host visible AND not paused. Hiding flips the page's
    `document.visibilityState` to `hidden`, same as a minimized Chrome window.
  - `setPosition` takes signed `double` coordinates (validated with
    `std::isfinite`) instead of truncating via `static_cast<size_t>`.
  - Composition mode: the host is a `WS_CHILD` of the Flutter view (BUG-3871),
    so its position is `lround(logical * deviceScaleFactor_)` in Flutter-view
    client pixels. Not clamped (a child is clipped by its parent anyway, and
    WebView2 anchors select / context menu / IME / drag-drop to this HWND, so a
    WebView scrolled partly out must keep its real, possibly negative, origin),
    and never scaled by `captureScaleFactor_` (texture raster scale).
- Guard: `fushi/test/widgets/inappwebview_windows_native_guards_test.dart`
  (the package's own tests are skipped by CI).

## Headless WebView mute opt-out via `allowBackgroundAudioPlaying` (2026-11-22)

- `windows/headless_in_app_webview/headless_in_app_webview.cpp` (`prepare`)
  formerly muted every `HeadlessInAppWebView` unconditionally via
  `ICoreWebView2_8::put_IsMuted(TRUE)` so background manga/novel scrapers
  sharing `--autoplay-policy=no-user-gesture-required` could not play ad audio.
  That also silenced the Windows Apple Music MusicKit JS `HeadlessInAppWebView`
  bridge (`fushi/lib/src/media/music/apple_music/apple_music_web_bridge.dart`).
- `windows/in_app_webview/in_app_webview_settings.{h,cpp}` now parse and
  round-trip `allowBackgroundAudioPlaying` (default `false`).
- `windows/headless_in_app_webview/headless_in_app_webview.cpp`: sets
  `webView->isHeadless = true` and skips `put_IsMuted(TRUE)` when
  `allowBackgroundAudioPlaying` is `true` (background scrapers remain muted by
  default).
- `windows/in_app_webview/in_app_webview.{h,cpp}`: adds `isHeadless` and, in
  `InAppWebView::setSettings`, updates `ICoreWebView2_8::put_IsMuted` only when
  `isHeadless` is `true` so visible WebViews (whose `allowBackgroundAudioPlaying`
  defaults to `false`) are never muted.
- Guards: `fushi/test/widgets/inappwebview_windows_native_guards_test.dart` and
  `fushi/test/media/video/web_video_shared_cookie_jar_test.dart`.

## Snap WebView texture paint origin to integer physical pixels (2026-11-28)

- `custom_platform_view.dart` renders the shared WebView2 `Texture` with
  `FilterQuality.none` (`GL_NEAREST`) by default so texels stay crisp 1:1. At
  fractional DPI (125%/150%/175%), layout offsets such as a 1 logical px popup
  border (`1.5` physical px at 150% DPI) place the `Texture` origin on a
  half-pixel boundary `k + 0.5`. Once the shared texture expands to a
  non-power-of-two capacity dimension (BUG-3913, e.g. `1280x1024`, `768`,
  `1536`), ANGLE D3D11 / GPU barycentric float32 interpolation splits across the
  quad anti-diagonal: one triangle suffers periodic texel duplication and
  skipping (e.g. 4->5 in X for `1280`, 2->3 in Y for `768`/`1536`), making
  WebView content look severely downscaled while surrounding Flutter UI stays
  sharp.
- `custom_platform_view.dart` now wraps the `Texture` inside `_buildTextureLayout`
  (preserving `ClipRect` + top-left `OverflowBox`) with `_PhysicalPixelSnap`
  using `physicalPixelSnapOffset` and `_snapAxisToPhysicalPixel`
  (`ceil(originPhys - 0.5 - 1e-6)` to match the D3D11/OpenGL top-left fill rule
  with zero uncovered edge pixels), plus post-frame `_syncTexturePixelSnap()`
  in `_reportWidgetPositionIfChanged()` so moving an ancestor
  `RepaintBoundary` / `FadeTransition` / `Viewport` also re-snaps.
- Tests & CI guard: `test/physical_pixel_snap_test.dart` and
  `fushi/test/build/webview_texture_capacity_guard_test.dart`.

## Closure-safe `callHandler` (2026-11-29)

The app registers sensitive JS handlers under per-WebView secret names and
calls them through a `callHandler` reference it captured (bound to
`window.flutter_inappwebview`) at document parse time, while untrusted page
scripts (imported Anki card templates, EPUB scripts) run later in the same
realm. Invariant: once the bridge script has run, no later page script can
observe or alter the handler name, the arguments or the bridge-lock token of
such a call, whatever page-reachable primitive it hooks.

`windows/plugin_scripts_js/javascript_bridge_js.h` (same core on every
platform):

- The bridge IIFE is strict (no `.caller` / `.arguments` on its functions).
- Every primitive a call touches is captured when the script runs:
  `Function.prototype.call` / `bind` (methods are uncurried,
  `_uncurry(f)(self, a) === f.call(self, a)`, so nothing looks up `.call` /
  `.apply` / `.bind` at call time), `Object.create`, `JSON.stringify`,
  `setTimeout` (bound to `window`), `Promise`, and
  `chrome.webview.postMessage` bound to `chrome.webview`.
- Message objects (`{name, body}`, the body, the lock request) are
  `Object.create(null)` objects filled by plain assignment: no
  `Object.prototype` setters fire and the native JSON serializer finds no
  inherited `toJSON`. Key order (and so the JSON) is unchanged.
- The arguments are serialized element-wise by `_fushiArgsJson`, which
  produces exactly what `JSON.stringify(Array.prototype.slice.call(arguments, 1))`
  produced (checked against V8's `JSON.stringify` for primitives, nested
  objects / arrays, holes, `undefined` / functions / symbols, wrappers, `Date`,
  own and class `toJSON`, cycles, BigInt) without any page-reachable lookup:
  no `Array.prototype` methods, inherited array indices are skipped (own
  elements only), and a `toJSON` a page script adds to a built-in prototype
  (`Object.prototype`, `Array.prototype`, `Date.prototype`, typed arrays, ...,
  captured at injection) is ignored; `Date` keeps its standard `toJSON`,
  re-implemented on the captured `getTime` / `toISOString`.
- The lock queue is a null-prototype object; internal dispatch only calls
  closure functions. `bridge._fushiLockResult` stays a public property (native
  calls it).
- If `chrome.webview` is missing when the script runs, `callHandler` throws a
  `TypeError` (upstream threw one on the call-time lookup); the lock request
  resolves `false`, as before.

Bridge-lock semantics (`_fushiLockBridge`, above) are unchanged.

Still page-reachable, by design: the reply path. `bridge[id] = {resolve,
reject}` and `bridge._fushiLockResult` are properties native resolves through
`ExecuteScript`, so a same-realm script can forge or observe replies, and a
script that is already running when the page asks for the lock can take the
lock token from the `_fushiLockResult` reply (by replacing it or
`window.flutter_inappwebview`). Lock before running untrusted same-realm
scripts if the lock has to hold against them (the dictionary popup locks
before its sandboxed iframes exist, and they are cross-origin anyway).

Not verified natively here (no WebView2 runtime in the test): that WebView2
serializes a null-prototype object like a plain one (it uses V8's internal
JSON serializer, which reads own properties). Guard (executes the real script
in node against a fake `chrome.webview`, with every hook above installed):
`fushi/test/build/inappwebview_bridge_closure_safe_test.dart`.

## `NewWindowRequested` deferral is always completed (2026-11-29)

Upstream stored each `NewWindowRequested` event (args + deferral) in
`InAppWebViewManager::windowWebViews[windowId]` and completed it either in the
opener's default behaviour (Dart `onCreateWindow` returned `false` / failed) or
when the app created an `InAppWebView` with that `windowId`. When Dart returned
`true` (handled) but never created the window WebView, nothing completed the
deferral and the entry leaked for the manager's lifetime; WebView2 kept the
`window.open` pending.

- `windows/types/new_window_requested_args.{h,cpp}`: the entry owns the
  deferral. `complete(newWindow)` sets `NewWindow` (when given) and
  `Handled = TRUE`, completes the deferral and drops it (later calls are
  no-ops); the destructor calls `complete(nullptr)`, so an entry erased or
  cleared while still pending (manager teardown, `prepareForProcessExit`)
  cancels the window instead of leaving WebView2 waiting.
- `windows/in_app_webview/in_app_webview.{h,cpp}`: the opener remembers the
  ids it handed out (`pendingNewWindowIds_`, pruned of ids the manager no
  longer holds on every new request). `~InAppWebView` completes and erases the
  ones still pending (handled, no window). The default behaviour now loads the
  URL and completes through the entry (`completePendingNewWindow`); its
  lambdas no longer capture the deferral / args, and the dead-object branch
  has nothing left to complete (the destructor or the entry already did).
- `windows/in_app_webview/in_app_webview_manager.cpp` (`createInAppWebView`
  with a `windowId`): unchanged flow, now `entry->complete(webView)` then
  erase.

Trade-off: a window WebView the app creates for a `windowId` after its opener
was destroyed is no longer attached to the (already cancelled) request; it is
created as a plain WebView. Not compiled or run here.

## Declining a new window (BUG-5963, 2026-11-29)

`onCreateWindow` has two answers and neither means "don't open": `false` (or a
failure) runs the default behaviour, which loads the requested URL in the
opener itself, and `true` keeps the request pending until a window WebView
claims the `windowId`. With the change above, a `true` that is never followed
by a window completes only when the opener is destroyed. WebView2 holds the
opener's `window.open` call until then, so the page's script stops (seen in a
real-app itest: a script `window.open` in an EPUB chapter never returned).

- `windows/in_app_webview/in_app_webview.{h,cpp}`: `declineNewWindow(windowId)`
  completes the pending request now (`Handled = TRUE`, no `NewWindow`, so
  `window.open` returns null) and forgets the id.
- `windows/in_app_webview/webview_channel_delegate.cpp`: channel method
  `declineNewWindow` (`windowId`).
- `lib/src/in_app_webview/in_app_webview_controller.dart`:
  `WindowsInAppWebViewController.declineNewWindow(int windowId)`.

The app declines through one helper, `declineWebViewNewWindow`
(`fushi/lib/src/webview/webview_new_window.dart`): on Windows it calls this
and answers `true`; on Android it answers `false` (the plugin drops the
request); elsewhere it answers `true` (the plugin does not load the URL in the opener).
Order does not matter: if the answer arrives first, `true` runs nothing and the
decline then completes the entry; if the decline arrives first, the entry is
gone and the answer is a no-op.

## Programmatic keyboard focus (dictionary popup in-content search, 2026-12-16)

Upstream exposes no way to give a WebView keyboard focus on Windows: the fork
does not forward keyboard input, and since BUG-3858 the platform-view focus
node no longer moves Win32 focus. A WebView only got keys after the user
clicked its page. The dictionary popup's "search in results" shortcut
(`popupOpenFind`, fired while Flutter holds focus) opens a search field inside
the popup page, and typing must reach it.

- `windows/in_app_webview/in_app_webview.{h,cpp}`: `moveFocusIntoWebView()`
  calls `ICoreWebView2Controller::MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC)`,
  which leaves the same state as a click on the page (WebView2 restores the
  page's last focused element).
- `windows/in_app_webview/webview_channel_delegate.cpp`: channel method
  `moveFocusIntoWebView` (returns bool).

The app calls it over the controller's method channel through one helper,
`moveKeyboardFocusIntoWebView` (`fushi/lib/src/webview/webview_keyboard_focus.dart`);
the Android fork (`third_party/flutter_inappwebview_android`) and the macOS
patch (`ci/patches/hosted/flutter_inappwebview_macos-1.1.2`) answer the same
method name, so there is no per-platform Dart API.

## Real main-frame flag and resource type for `WebResourceRequested` (BUG-6139, 2026-12-12)

Upstream builds every `WebResourceRequested` request with
`isForMainFrame = true` (`types/web_resource_request.cpp`), so on Windows
every sub-resource and iframe document claimed to be the main frame, and no
resource type reached Dart.

- `windows/in_app_webview/main_frame_request_tracker.h` (header-only, no COM):
  WebView2 cannot say which frame a request is for (`ResourceContext` is
  `DOCUMENT` for main-frame and iframe documents alike; `RequestedSourceKind`
  `DOCUMENT` covers "main page including dedicated workers and iframes"). The
  tracker records main-frame navigations from `NavigationStarting` (main frame
  only, re-raised per redirect) and drops them on `NavigationCompleted`; a
  `DOCUMENT` request is the main frame's document when it matches a pending
  navigation's URL (fragment ignored), and consumes it. A `Sec-Fetch-Dest`
  header, when present, wins. Test:
  `windows/test/main_frame_request_tracker_test.cpp`
  (`tool/run_webview_main_frame_request_test.ps1`).
- `types/web_resource_request.{h,cpp}`: the only constructor from
  `ICoreWebView2WebResourceRequest` takes the `ResourceContext` and the
  tracker. It fills `isForMainFrame`, `isRedirect` / `hasGesture` (main-frame
  document only; null otherwise, WebView2 does not report them per request)
  and a Fushi-only `resourceContext` map key.
- `in_app_webview.cpp`: feeds the tracker; `rememberMainFrameInjectedOk` uses
  the real main-frame flag instead of `ResourceContext == DOCUMENT`.
- Dart: `WindowsWebResourceRequest` (subclass of `WebResourceRequest` with
  `resourceContext`, enum `WindowsWebResourceContext`) is what the controller
  decodes every native request map into.

## `clearAllCache` / `clearCache` via `ICoreWebView2Profile2::ClearBrowsingData` (#6290, 2027-01-02)

Upstream `WindowsInAppWebViewController.clearAllCache` calls
`com.pichillilorenzo/flutter_inappwebview_manager` with method `clearAllCache`,
and `clearCache` calls `clearCache` on the view channel, but neither had a
native handler (always threw `MissingPluginException`).

- `windows/webview_environment/webview_environment.{h,cpp}`:
  `WebViewEnvironment::ClearCacheForWebView(webView, includeDiskFiles,
  completionHandler)` queries `ICoreWebView2_13::get_Profile` ->
  `ICoreWebView2Profile2::ClearBrowsingData` with only
  `COREWEBVIEW2_BROWSING_DATA_KINDS_DISK_CACHE |
  COREWEBVIEW2_BROWSING_DATA_KINDS_CACHE_STORAGE` (cookies, localStorage,
  IndexedDB, service workers, history, and settings stay untouched). Returns
  `E_NOTIMPL` when `includeDiskFiles` is `false` (WebView2 has no RAM-only
  cache clear API) and `E_POINTER` when `webView` is null. Reports both
  synchronous `FAILED(hr)` and asynchronous `errorCode` failures without
  capturing raw plugin/environment/view pointers.
- `windows/in_app_webview/in_app_webview_manager.{h,cpp}`: handles
  `clearAllCache` (`includeDiskFiles`, optional `webViewEnvironmentId`). Rejects
  `includeDiskFiles == false` before creating any environment. When
  `webViewEnvironmentId` is supplied, looks it up in `webViewEnvironments` and
  errors out if missing (never falls back to the default environment); when
  omitted, uses `createOrGetDefaultWebViewEnvironment`.
- `windows/in_app_webview/webview_channel_delegate.cpp`: handles `clearCache`
  through the same `WebViewEnvironment::ClearCacheForWebView`.
- `lib/src/in_app_webview/in_app_webview_controller.dart`:
  `WindowsInAppWebViewController.clearAllCache` accepts an optional
  `WindowsWebViewEnvironment? webViewEnvironment` and forwards
  `webViewEnvironmentId` when supplied.
- Tests: `test/clear_all_cache_test.dart`, guard group in
  `fushi/test/widgets/inappwebview_windows_native_guards_test.dart`.

## Host pointer-scroll interceptor before `SendMouseInput` (Issue #6277, 2027-01-02)

WebView2 composition mode forwards mouse wheels via
`ICoreWebView2CompositionController::SendMouseInput`, whose
`COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS` enum has no `Alt` bit (and
`VirtualKeyState` only tracks mouse buttons). When the pointer hovers inside
the in-app dictionary popup on Windows while the keyboard stays in Flutter,
`Alt+wheel` (the default prev/next-entry shortcut) therefore arrived at DOM
`wheel` listeners with `altKey: false` and degenerated into ordinary scrolling,
while hovering outside the popup hit `LookupDismissBarrier` in Flutter and
worked.

- `lib/src/in_app_webview/custom_platform_view.dart`: added
  `WebViewPointerScrollInterceptor` (`InheritedWidget`, exported from
  `lib/src/in_app_webview/main.dart`). On `PointerScrollEvent`,
  `CustomPlatformView` asks `WebViewPointerScrollInterceptor.maybeConsume`
  before forwarding `_setScrollDelta`, and otherwise registers `_setScrollDelta`
  with `GestureBinding.instance.pointerSignalResolver` so a single wheel event
  cannot fire both WebView scrolling and an ancestor fallback handler.

## Keyboard modifiers on every forwarded mouse event (#6277 follow-up, 2027-01-02)

Measured with a standalone composition-controller probe (WebView2 159): the DOM
modifiers of a `SendMouseInput` event are its `virtualKeys` bits OR'ed with the
key-state table of the *browser process UI thread*. Ctrl held in the host
thread's table alone never reached the page. Since the WebView now claims the
wheel in `pointerSignalResolver`, page scripts are the only place Ctrl+wheel
zoom can be handled, so the modifiers must travel with the event.

- `lib/src/in_app_webview/custom_platform_view.dart`:
  `webView2KeyboardModifiersOf` encodes Ctrl / Shift as
  `COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS` bits; `setCursorPos`,
  `setPointerButton` and wheel `setScrollDelta` carry it. Trackpad pan / fling
  pass 0 (zooming on a trackpad is the pinch path, `setPinchDelta`).
- `windows/custom_platform_view/custom_platform_view.cc`,
  `windows/in_app_webview/in_app_webview.{h,cpp}`: the mask is reduced to the two
  keyboard bits and OR'ed into `virtualKeys_.state()` for that one event; it is
  never stored, so it cannot get stuck.
- Tests: `test/mouse_keyboard_modifiers_test.dart`, guard in
  `fushi/test/widgets/inappwebview_windows_native_guards_test.dart`, real DOM
  check in `fushi/integration_test/webview_wheel_units_itest.dart`.
