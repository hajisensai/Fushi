# Hibiki patches

This package vendors `flutter_inappwebview_android` 1.1.3 because the hosted
release does not compile with the current Android SDK setup used by Hibiki.

## compileSdk 36 WebChromeClient access fix

`InAppWebViewChromeClient.openFileChooser(...)` overloads are declared
`protected` upstream. With compileSdk 36, these legacy `WebChromeClient`
overloads are public, so Java rejects the narrower access level:

```text
attempting to assign weaker access privileges; was public
```

The three overloads are changed to `public`, preserving the existing
implementation and file-picker behavior.

## JavaScript bridge handler-id injection fix

`JavaScriptBridgeInterface._callHandler(handlerName, _callHandlerID, args)` is a
`@JavascriptInterface`, so every frame of the page (including third-party ad
iframes) can call it with arbitrary strings. Upstream concatenates
`_callHandlerID` verbatim into the JavaScript it then evaluates in the top
frame (`window.flutter_inappwebview[<id>].resolve(...)`), which lets any frame
run script in the top-level page's origin (`_callHandlerID = '0]&&evil()//'`).
The bridge script only ever passes a `setTimeout()` handle, so the call is now
dropped unless the id is a plain integer (1-15 digits) and `handlerName` is
non-null. The Windows fork already validates the id the same way
(`packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview.cpp`).

## JavaScript bridge lock (BUG-3762)

`addJavascriptInterface` exposes `window.flutter_inappwebview` to every frame,
including `<iframe sandbox="allow-scripts">` frames that run dictionary-supplied
scripts in the lookup popup, and native code cannot tell which frame is calling.
A page can therefore opt into a per-document lock (contract:
`docs/specs/2026-10-23-dictionary-script-sandbox.md`, "JS ↔ 原生契约：桥锁定"):

- `callHandler('_fushiLockBridge')` is intercepted by the bridge script
  (`JavaScriptBridgeJS.JAVASCRIPT_BRIDGE_JS_SOURCE`) and never reaches app
  handlers (a raw `_callHandler` with that name is dropped natively). From the
  top frame only (`window.top === window`, inside try/catch) it calls the new
  `@JavascriptInterface _fushiLockBridge()`, which issues a 256-bit
  `SecureRandom` hex token, keeps it in `JavaScriptBridgeInterface`, and
  returns it synchronously to the calling frame. The bridge script keeps the
  token in its IIFE closure (never on `window`) and resolves the Promise with
  `'fushi-bridge-locked-v1'`. Subframes, an already-locked WebView, or a
  native refusal resolve `false`; the original token is kept.
- Once locked, `_callHandler` / `_hideContextMenu` (the upstream token-less
  entry points) and the new `_fushiCallHandler(..., token)` /
  `_fushiHideContextMenu(token)` are only dispatched when the token matches
  (constant-time compare); otherwise the call is dropped with `Log.w`, without
  dispatch or callback. Unlocked, all of them behave exactly as upstream.
- Every JS→native call site of the plugin goes through the bridge script's
  token-attaching internal functions: `callHandler` (used by every plugin
  script: Ajax/Fetch interception, onLoadResource, window focus/blur, print,
  `callAsyncJavaScript`, content-world `evaluateJavascript`, web message ports,
  injected script load/error) → `_fushiInvoke`; the keydown context-menu
  workaround in `PluginScriptsUtil` → `_fushiHideContextMenuCall`. Same-origin
  subframes (content worlds) forward through the top frame's `_fushiInvoke`
  (no wider than their existing access to `window.top.flutter_inappwebview.callHandler`);
  opaque-origin frames cannot read `window.top` and stay token-less.
- `onPageStarted` (both `InAppWebViewClient` and `InAppWebViewClientCompat`;
  Android only reports main-frame cross-document navigations there) and
  `dispose()` clear the token, so a new top-level document starts unlocked.

Known limits: the native side cannot verify the caller frame, so a frame that
reaches `_fushiLockBridge()` before the page locks gets the token (the page's
lock then resolves `false` and it must not run untrusted scripts). The reset
runs on the UI thread while bridge calls arrive on the JavaBridge thread, so the
bridge script itself defers a lock request until `flutterInAppWebViewPlatformReady`
(`_platformReady`, dispatched from `onPageFinished`, i.e. after `onPageStarted`'s
reset): the reset can no longer wipe a fresh lock, whenever the page asks.

Remove when upstream ships an equivalent per-frame / per-page bridge
authorization (e.g. `WebViewCompat.addWebMessageListener` with `isMainFrame`)
and Fushi's popup moves to it.

## Closure-safe `callHandler` (2026-11-29)

The app calls sensitive JS handlers under per-WebView secret names through a
`callHandler` reference captured at document parse time, while untrusted page
scripts (imported Anki card templates, EPUB scripts) run later in the same
realm. Invariant: once the bridge script has run, no later page script can
observe or alter the handler name, the arguments or the bridge-lock token of
such a call.

`plugin_scripts_js/JavaScriptBridgeJS.java` (`JAVASCRIPT_BRIDGE_JS_SOURCE`,
same core as the Windows / Apple / Linux bridges):

- The bridge IIFE is strict. `UTIL_JS_SOURCE` moved into a second, sloppy
  IIFE after it (same condition, same semantics).
- Captured when the script runs: `Function.prototype.call` / `bind`
  (uncurried), `Object.create`, `JSON.stringify`, `setTimeout` and
  `addEventListener` (bound to `window`), `Promise`, and the Java methods of
  the bridge object, bound to it (`_callHandler`, `_fushiCallHandler`,
  `_hideContextMenu`, `_fushiHideContextMenu`, `_fushiLockBridge`), so a page
  script overwriting `flutter_inappwebview._callHandler` etc. (properties added
  from JS shadow the Java ones) is not consulted. A method that is not a
  function when the script runs falls back to the upstream call-time lookup
  for that call only.
- Arguments are serialized by `_fushiArgsJson` (element-wise, same JSON as
  `JSON.stringify(Array.prototype.slice.call(arguments, 1))`, no
  `Array.prototype` / inherited-index / built-in-prototype `toJSON` lookups;
  see the Windows fork's PATCHES.md for the exact rules).
- `callHandler` dispatches to the closure functions `_fushiInvokeImpl` /
  `_fushiHideContextMenuImpl`; the public `_fushiInvoke` /
  `_fushiHideContextMenuCall` properties are still assigned (same functions)
  for `PluginScriptsUtil` and subframes. The lock's platform-ready listener
  gets a null-prototype `{once: true}`.
- Subframes: the top frame's `_fushiInvoke` / `_fushiHideContextMenuCall` are
  read once, when the subframe's script runs, instead of on every call; a
  frame without its own Java object also captures the top Java
  `_callHandler` (bound) when the top has no invoker. Later scripts in either
  frame replacing them are not consulted. Limit: top-document scripts that ran
  before the subframe existed can already have replaced the top's
  `_fushiInvoke` (or `window.flutter_inappwebview` itself); the subframe cannot
  tell, so secret handlers should be called from the top frame. A frame that
  could not read the top at injection keeps the upstream call-time path (which
  throws for a cross-origin top).

Bridge-lock semantics (previous section) are unchanged; the reply path
(`flutter_inappwebview[id] = {resolve, reject}`, resolved by native) stays
page-reachable as upstream. The lock token itself never transits page state
here (`_fushiLockBridge()` returns it synchronously into the closure).

Not verified on a device here: that the WebView's Java bridge methods are
functions `Function.prototype.bind` accepts (the fallback keeps upstream
behaviour if not). Guard (executes the real script in node against a fake
Java bridge, top frame + both subframe kinds):
`fushi/test/build/inappwebview_bridge_closure_safe_test.dart`; the bridge-lock
source guard is `fushi/test/build/inappwebview_bridge_lock_android_guard_test.dart`.

## Named WebView profiles (incognito isolation)

Upstream's `incognito: true` on Android calls
`CookieManager.getInstance().removeAllCookies(null)` and disables caching. That
neither isolates the incognito page (it shares the global cookie jar with all
other WebViews) nor leaves the other WebViews' logins alone, so Fushi could not
offer incognito tabs on Android.

Added (androidx.webkit 1.12.0, already the plugin's dependency, has the
`MULTI_PROFILE` API):

- `webview/WebViewProfileManager.java`: channel
  `com.pichillilorenzo/flutter_inappwebview_profile` (`isSupported`,
  `deleteProfile`, `deleteUnusedProfiles`, `getCookie`) plus a per-profile
  live-WebView ref count. A profile cannot be deleted by the process that
  loaded it (Chromium `AwBrowserContextStore::Delete` returns `kInUse` for any
  instantiated context and never unloads one; confirmed on WebView 158), so
  `deleteProfile` on a profile used in this process wipes its cookies, web
  storage and geolocation grants once its last WebView is destroyed, and
  `deleteUnusedProfiles` (called at startup) deletes the directories later.
  A request made while views are alive is carried out when the last one
  is destroyed, including views still navigating to about:blank.
- `FlutterWebView.java`: reads `initialSettings["webViewProfileName"]` and
  calls `WebViewCompat.setProfile` right after constructing the view, before
  `prepare()` / the initial load (setProfile must precede any other use).
- `InAppWebView.java`: `destroy()` releases the profile ref (posted to the main
  looper so it runs after Chromium's own posted `destroyNatives()`).
- Dart `lib/src/webview_profile.dart` (`AndroidWebViewProfile`, exported):
  the platform interface has no field for this, so the name is attached to the
  `InAppWebViewSettings` instance through an `Expando` and
  `AndroidInAppWebViewWidget.build` forwards it in the creation params.

## No hardware layer under Hybrid Composition (2026-11-05)

Upstream maps the default `hardwareAcceleration = true` to
`setLayerType(View.LAYER_TYPE_HARDWARE, null)` when `useHybridComposition` is
on. That is not "turn on GPU rendering" — the WebView is already a real View in
a hardware-accelerated window — it adds a full-size offscreen layer that has to
be redrawn and composited every frame while the page scrolls or animates. On a
120 Hz tablet the in-app browser's RenderThread took 13.6 ms per frame (over the
8.3 ms budget, so ~55 fps with 9% janky frames); with `LAYER_TYPE_NONE` it took
8.0 ms (74-82 fps, 0.3% janky). Texture Layer Hybrid Composition was measured
worse (29 fps), so Hybrid Composition stays.

`InAppWebView.prepare()` now always sets `LAYER_TYPE_NONE` under Hybrid
Composition, and `setSettings` no longer switches the layer type; the
`hardwareAcceleration` setting is kept for API compatibility and ignored.
Guard: `fushi/test/build/inappwebview_android_no_hardware_layer_guard_test.dart`.

### Static layer on demand (`fushiSetStaticLayer`)

Without the layer, a WebView that stays still while another WebView animates
over it (the in-app dictionary popup scrolling above the reader) has its whole
draw functor re-run every frame: popup scrolling measured 80 -> 61 fps. The
per-view channel therefore gets `fushiSetStaticLayer({enabled})`, handled by
`InAppWebView.setStaticLayer` (Hybrid Composition only), and Dart exports
`AndroidWebViewStaticLayer.set(viewId, enabled: ...)`
(`lib/src/webview_static_layer.dart`). Fushi turns it on for the page under the
popup while the popup stack is non-empty and off when it empties.

## Floating context menu closes when the selection ends (BUG-4180)

When the page has custom `ContextMenu` items (the dictionary popup's search /
copy), `rebuildActionMode` finishes the system ActionMode and draws its own
`floatingContextMenu` view. From then on WebView's own "selection cleared ->
finish ActionMode" no longer reaches the menu, and upstream's close paths are a
touch tap (`gestureDetector`), a menu-item click, and two texture-mode-only
paths (`checkContextMenuShouldBeClosedTask` poll, the in-page keydown script).
Under Hybrid Composition with no touch screen (Android TV, D-pad) none of them
fire: the menu stays on the WebView for its whole life and, because the popup
WebView is a reused warm slot, it covers the popup's buttons on every later
lookup until the app is restarted (feedback 5Sj-bzv_rm).

- `PluginScriptsUtil.FUSHI_HIDE_CONTEXT_MENU_ON_SELECTION_END_JS_PLUGIN_SCRIPT`
  (installed in every composition mode) listens to `selectionchange` in the top
  document and in each same-origin child frame's document; when neither the
  top document nor any reachable same-origin descendant has a non-empty
  selection and no editable element is focused, it calls the token-aware
  `_fushiHideContextMenuCall()` (native side is a no-op without a menu).
- `onPageStarted` (both clients) closes the menu: the old document's selection
  is gone and fires no `selectionchange`.

Known limit: a selection inside an opaque-origin (sandboxed) iframe is not
visible to the top frame, so the top document's own selection ending can still
close that frame's menu, as upstream's texture-mode poll already did.
Guard: `fushi/test/build/inappwebview_android_context_menu_close_guard_test.dart`.

## No cookie flush in onPageFinished (BUG-4261)

Upstream's `onPageFinished` (both `InAppWebViewClient` and
`InAppWebViewClientCompat`) called `CookieManager.getInstance().flush()`
(`CookieSyncManager.getInstance().sync()` before API 21) after every page load,
on the UI thread. `flush()` blocks until Chromium's cookie-store IO thread has
written the store; under memory / IO pressure or while the process sits in the
background cgroup that took 5-10 s and produced input-dispatch ANRs (main
thread parked in `CookieManagerAdapter.flush` <- `onPageFinished`; feedback
TxKJb9CbRy, JNfbCRiL4C).

The synchronous call is removed. `onPageFinished` now only calls
`BackgroundCookieFlusher.markDirty()` (an atomic flag set). The
`BackgroundCookieFlusher` (new file, owned by `InAppWebViewFlutterPlugin`,
registered as `ComponentCallbacks2` on the application context in
`onAttachedToEngine`, unregistered in `onDetachedFromEngine`) runs one
`CookieManager.getInstance().flush()` on a dedicated single-thread daemon
executor when the process UI is hidden (`onTrimMemory` level >=
`TRIM_MEMORY_UI_HIDDEN`, or `onLowMemory`). Requests are coalesced: no flush
when no page finished since the last one, at most one queued task, and a page
finishing during a running flush schedules exactly one more. The UI thread
never waits on Chromium's cookie IO thread. This keeps page-set cookies (e.g.
a Cloudflare clearance cookie) from being lost when the process is killed in
the background before Chromium's own periodic write. The explicit cookie-write
paths in `MyCookieManager` (`setCookie`, `deleteCookie`, `deleteCookies`,
`deleteAllCookies`, `removeSessionCookies`) keep their flush.

Known limit: a process killed while still in the foreground (crash, swipe-kill
without the UI being hidden first) can still lose cookies a page set since
Chromium's last periodic write; they are re-obtained on the next visit.
Incognito (named-profile) cookie stores are not flushed: they are wiped on
session end anyway.
Guard: `fushi/test/build/inappwebview_android_page_finished_no_cookie_flush_guard_test.dart`.

## AGP 9: no `proguard-android.txt` default file (Flutter 3.50)

The Flutter 3.50 Gradle plugin requires AGP >= 9.1.1, and AGP 9 fails the
module at configuration time on `getDefaultProguardFile('proguard-android.txt')`
(it contains `-dontoptimize`). Both build types now use
`proguard-android-optimize.txt` plus a module-only `proguard-dontoptimize.pro`
holding `-dontoptimize`, so the module's own minify output is unchanged. The
extra file is only in `proguardFiles`, never in `consumerProguardFiles`, so it
does not reach the app's R8 configuration.

## `shouldInterceptRequest` bodies from a file (BUG-5671)

The Dart reply of `shouldInterceptRequest` is a platform-channel result that
`StandardMessageCodec.readBytes` decodes on the **main thread** into a Java
`byte[]`. Fushi serves manga pages, EPUB images, chapter HTML and dictionary
fonts through it (1-14 MB each), and a few in flight exhausted the 256 MB Java
heap (`OutOfMemoryError` in `StandardMessageCodec.readBytes`, in-app feedback
cluster np_2kWQxw0).

The reply map may now carry `fushiBodyFile` (absolute path) instead of `data`,
plus `fushiBodyFileDelete` (bool). `WebResourceResponseExt.fromMap` reads both;
the new `types/FushiResponseBody` builds the `WebResourceResponse` for both
`InAppWebViewClient` and `InAppWebViewClientCompat`: it opens a
`FileInputStream` on the WebView IO thread and hands it to the WebView, so the
bytes never enter the Java heap. A missing file answers 404 with an empty body.
`fushiBodyFileDelete` marks a one-shot spill file: it is unlinked right after it
is opened (the descriptor keeps it readable), and only when it sits directly in
`<cacheDir>/fushi_webview_body` (`SPILL_DIR_NAME`), so a wrong flag cannot
delete user files. Replies without `fushiBodyFile` behave exactly as upstream.

The key is only produced by the app's `WebViewFileBodyResponse`
(`fushi/lib/src/webview/webview_resource_response.dart`), never from response
headers, so remote content cannot point it at a file.
Guard: `fushi/test/webview/webview_resource_response_test.dart`.

## Renderer exit during WebView disposal (BUG-6127)

`InAppWebView.dispose()` transfers the renderer callbacks to a per-view
`WebViewDisposalClient` before releasing the Dart channel. Both active
clients record a renderer exit and keep notifying Dart while the view is
live. A dead renderer cannot load about:blank, so release completes directly
in that case. Otherwise the blank navigation finishes normally or a renderer
exit completes it. Both outcomes detach and destroy the view exactly once,
preserving the named profile release in `InAppWebView.destroy()`.
Remove this change when upstream covers renderer exit through teardown.
Regression: `fushi/test/webview/webview_disposal_client_test.dart`.

## Programmatic keyboard focus

`WebViewChannelDelegate` handles a new method `moveFocusIntoWebView`
(`WebViewChannelDelegateMethods.moveFocusIntoWebView`): it calls
`webView.requestFocus()` and, when that succeeds,
`InputMethodManager.showSoftInput(webView, 0)`, returning whether the WebView
took focus. It reproduces the state a tap on the page leaves, for an app that
has just focused an editable with script while Flutter held focus (the dictionary
popup's in-content search opened by Ctrl+F / the toolbar button). Script
`focus()` alone moves only the DOM focus: Chromium shows the soft keyboard only
for a user gesture, and without native focus key events keep going to the
FlutterView. A connected hardware keyboard suppresses the soft keyboard by
system policy. The Dart side calls it through the controller's method channel
(`fushi/lib/src/webview/webview_keyboard_focus.dart`); the Windows fork exposes
the same method name.

## Platform view focus (BUG-6227)

`lib/src/in_app_webview/in_app_webview.dart` passes
`onFocus: () => params.onFocusChanged(true)` to
`PlatformViewsService.initExpensiveAndroidView` / `initSurfaceAndroidView`.
Upstream drops it, so the engine's `viewFocused` (sent when the WebView takes
native focus, e.g. a tap into a page `<input>`) never reaches
`PlatformViewLink`: Flutter focus stays on whatever text field had it, that
field keeps the text-input client, and the IME types into the Flutter field
while the page shows its own caret. With the callback the platform view's
`FocusNode` takes focus, the Flutter field loses it, and `PlatformViewLink`
calls `TextInput.setPlatformViewClient`, the same path Flutter's own
`AndroidView` uses.
Guard: `fushi/test/webview/android_webview_platform_view_focus_test.dart`.
