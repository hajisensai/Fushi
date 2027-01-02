#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <nlohmann/json.hpp>
#include <objbase.h>
#include <Shlwapi.h>
#include <windows.h>
#include <bcrypt.h>
#include <iostream>
#include <WebView2EnvironmentOptions.h>
#include <wil/wrl.h>

#include "../custom_platform_view/util/composition.desktop.interop.h"
#include "../plugin_scripts_js/javascript_bridge_js.h"
#include "../types/create_window_action.h"
#include "../types/web_resource_error.h"
#include "../types/web_resource_request.h"
#include "../utils/base64.h"
#include "../utils/log.h"
#include "../utils/map.h"
#include "../utils/strconv.h"
#include "../utils/test_mute.h"
#include "../utils/string.h"
#include "../webview_environment/webview_environment_manager.h"
#include "in_app_webview.h"
#include "in_app_webview_manager.h"

// Fushi bridge lock：BCryptGenRandom 生成桥令牌。
#pragma comment(lib, "bcrypt.lib")

namespace flutter_inappwebview_plugin
{
  using namespace Microsoft::WRL;

  namespace
  {
    std::wstring OptionalEnvWide(const wchar_t* name)
    {
      const DWORD len = GetEnvironmentVariableW(name, nullptr, 0);
      if (len == 0) {
        return std::wstring();
      }
      std::wstring value(len, L'\0');
      const DWORD written = GetEnvironmentVariableW(name, value.data(), len);
      if (written == 0 || written >= len) {
        return std::wstring();
      }
      value.resize(written);
      return value;
    }

    // Fushi bridge lock：丢弃消息时的 warn。debugLog 在 release 被编译掉，这条必须留痕。
    void fushiBridgeLockWarn(const std::string& message)
    {
      const std::string line = "[flutter_inappwebview_windows][bridge-lock][warn] " + message;
      std::cerr << line << std::endl;
      OutputDebugStringW(utf8_to_wide("\n" + line + "\n").c_str());
    }

    // ≥128 bit 的随机令牌：BCryptGenRandom(系统首选 RNG) 取 32 字节 → 64 位小写 hex。
    bool fushiGenerateBridgeLockToken(std::string* out)
    {
      unsigned char bytes[32] = {};
      if (!BCRYPT_SUCCESS(BCryptGenRandom(nullptr, bytes, static_cast<ULONG>(sizeof(bytes)), BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
        return false;
      }
      static const char kHex[] = "0123456789abcdef";
      std::string token;
      token.reserve(sizeof(bytes) * 2);
      for (unsigned char b : bytes) {
        token.push_back(kHex[b >> 4]);
        token.push_back(kHex[b & 0x0F]);
      }
      SecureZeroMemory(bytes, sizeof(bytes));
      *out = std::move(token);
      return true;
    }

    // 定长比较，不因首个不同字节提前返回。
    bool fushiTokensEqual(const std::string& a, const std::string& b)
    {
      if (a.size() != b.size()) {
        return false;
      }
      unsigned char diff = 0;
      for (size_t i = 0; i < a.size(); ++i) {
        diff |= static_cast<unsigned char>(a[i]) ^ static_cast<unsigned char>(b[i]);
      }
      return diff == 0;
    }
  }

  InAppWebView::InAppWebView(const FlutterInappwebviewWindowsPlugin* plugin, const InAppWebViewCreationParams& params, const HWND parentWindow, wil::com_ptr<ICoreWebView2Environment> webViewEnv,
    wil::com_ptr<ICoreWebView2Controller> webViewController,
    wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)
    : plugin(plugin), id(params.id),
    webViewEnv(std::move(webViewEnv)), webViewController(std::move(webViewController)), webViewCompositionController(std::move(webViewCompositionController)),
    settings(params.initialSettings), userContentController(std::make_unique<UserContentController>(this))
  {
    if (failedAndLog(this->webViewController->get_CoreWebView2(webView.put()))) {
      std::cerr << "Cannot create CoreWebView2." << std::endl;
    }

    if (this->webViewCompositionController) {
      if (!createSurface(parentWindow, plugin->inAppWebViewManager->compositor())) {
        std::cerr << "Cannot create InAppWebView surface." << std::endl;
      }
      registerSurfaceEventHandlers();
    }
    else {
      this->webViewController->put_IsVisible(true);
      // Resize WebView to fit the bounds of the parent window
      RECT bounds;
      GetClientRect(parentWindow, &bounds);
      this->webViewController->put_Bounds(bounds);
    }

    prepare(params);
  }

  InAppWebView::InAppWebView(InAppBrowser* inAppBrowser, const FlutterInappwebviewWindowsPlugin* plugin, const InAppWebViewCreationParams& params, const HWND parentWindow, wil::com_ptr<ICoreWebView2Environment> webViewEnv,
    wil::com_ptr<ICoreWebView2Controller> webViewController,
    wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)
    : InAppWebView(plugin, params, parentWindow, std::move(webViewEnv), std::move(webViewController), std::move(webViewCompositionController))
  {
    this->inAppBrowser = inAppBrowser;
  }

  void InAppWebView::createInAppWebViewEnv(const HWND parentWindow, const bool& willBeSurface, WebViewEnvironment* webViewEnvironment, const std::shared_ptr<InAppWebViewSettings> initialSettings, std::function<void(wil::com_ptr<ICoreWebView2Environment> webViewEnv,
    wil::com_ptr<ICoreWebView2Controller> webViewController,
    wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)> completionHandler)
  {
    auto callback = [parentWindow, willBeSurface, completionHandler, initialSettings](HRESULT result, wil::com_ptr<ICoreWebView2Environment> env) -> HRESULT
      {
        if (failedAndLog(result) || !env) {
          completionHandler(nullptr, nullptr, nullptr);
          return E_FAIL;
        }

        wil::com_ptr<ICoreWebView2Environment3> webViewEnv3;
        wil::com_ptr<ICoreWebView2Environment10> webViewEnv10;
        wil::com_ptr<ICoreWebView2ControllerOptions> options;
        if (initialSettings && succeededOrLog(env->QueryInterface(IID_PPV_ARGS(&webViewEnv10))) && succeededOrLog(webViewEnv10->CreateCoreWebView2ControllerOptions(&options))) {
          options->put_IsInPrivateModeEnabled(initialSettings->incognito);
        }
        else {
          webViewEnv10 = nullptr;
          options = nullptr;
          failedLog(env->QueryInterface(IID_PPV_ARGS(&webViewEnv3)));
        }
        if (willBeSurface && (webViewEnv10 || webViewEnv3)) {
          if (webViewEnv10 && options) {
            failedLog(webViewEnv10->CreateCoreWebView2CompositionControllerWithOptions(parentWindow, options.get(), Callback<ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
              [completionHandler, env](HRESULT result, wil::com_ptr<ICoreWebView2CompositionController> compositionController) -> HRESULT
              {
                wil::com_ptr<ICoreWebView2Controller3> webViewController = compositionController.try_query<ICoreWebView2Controller3>();

                if (failedAndLog(result) || !webViewController) {
                  completionHandler(nullptr, nullptr, nullptr);
                  return E_FAIL;
                }

                ICoreWebView2Controller3* webViewController3;
                if (succeededOrLog(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController3)))) {
                  webViewController3->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
                  webViewController3->put_ShouldDetectMonitorScaleChanges(FALSE);
                  webViewController3->put_RasterizationScale(1.0);
                }

                completionHandler(std::move(env), std::move(webViewController), std::move(compositionController));
                return S_OK;
              }
            ).Get()));
          }
          else {
            failedLog(webViewEnv3->CreateCoreWebView2CompositionController(parentWindow, Callback<ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
              [completionHandler, env](HRESULT result, wil::com_ptr<ICoreWebView2CompositionController> compositionController) -> HRESULT
              {
                wil::com_ptr<ICoreWebView2Controller3> webViewController = compositionController.try_query<ICoreWebView2Controller3>();

                if (failedAndLog(result) || !webViewController) {
                  completionHandler(nullptr, nullptr, nullptr);
                  return E_FAIL;
                }

                ICoreWebView2Controller3* webViewController3;
                if (succeededOrLog(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController3)))) {
                  webViewController3->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
                  webViewController3->put_ShouldDetectMonitorScaleChanges(FALSE);
                  webViewController3->put_RasterizationScale(1.0);
                }

                completionHandler(std::move(env), std::move(webViewController), std::move(compositionController));
                return S_OK;
              }
            ).Get()));
          }
        }
        else {
          if (webViewEnv10 && options) {
            failedLog(webViewEnv10->CreateCoreWebView2ControllerWithOptions(parentWindow, options.get(), Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
              [completionHandler, env](HRESULT result, wil::com_ptr<ICoreWebView2Controller> controller) -> HRESULT
              {
                if (failedAndLog(result) || !controller) {
                  completionHandler(nullptr, nullptr, nullptr);
                  return E_FAIL;
                }

                completionHandler(std::move(env), std::move(controller), nullptr);
                return S_OK;
              }).Get()));
          }
          else {
            failedLog(env->CreateCoreWebView2Controller(parentWindow, Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
              [completionHandler, env](HRESULT result, wil::com_ptr<ICoreWebView2Controller> controller) -> HRESULT
              {
                if (failedAndLog(result) || !controller) {
                  completionHandler(nullptr, nullptr, nullptr);
                  return E_FAIL;
                }

                completionHandler(std::move(env), std::move(controller), nullptr);
                return S_OK;
              }).Get()));
          }
        }
        return S_OK;
      };

    HRESULT hr;
    if (webViewEnvironment && webViewEnvironment->getEnvironment()) {
      hr = callback(S_OK, webViewEnvironment->getEnvironment());
    }
    else {
      // WebView2 requires COM to be initialized (apartment-threaded, with a
      // message pump) on the calling thread. Other plugins loaded later in the
      // process — notably media_kit/libmpv, which initializes when an audiobook
      // is opened — can leave this thread's COM uninitialized, making the
      // environment creation below fail with CO_E_NOTINITIALIZED so the reader
      // renders a permanent blank page. CoInitializeEx is per-thread refcounted
      // and idempotent (S_FALSE when already initialized), so restore the
      // documented precondition right where WebView2 needs it instead of relying
      // on global COM state staying intact. The platform thread lives for the
      // app lifetime, so we intentionally do not pair a CoUninitialize.
      CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
      const std::wstring userDataFolder =
        OptionalEnvWide(L"FUSHI_WEBVIEW2_USER_DATA_FOLDER");
      // BUG-1091: allow media autoplay without a user gesture. WebView2 has NO
      // per-view equivalent of `mediaPlaybackRequiresUserGesture` (the Dart-side
      // setting silently did nothing on this fork), so Chromium's autoplay policy
      // rejected the dictionary popup's first auto-read `audio.play()` on a
      // document that had never been clicked — first lookup per popup document
      // was silent until the user clicked once (sticky user activation). The
      // policy can only be set process-wide via a browser argument on the shared
      // environment. Every in-app WebView renders trusted first-party content
      // (EPUB reader / dictionary popup), so unconditional autoplay is the
      // intended behavior. NOTE: all environments created against the same user
      // data folder must use identical options (mismatch fails with
      // 0x8007139F) — this is the plugin's single default-environment site.
      //
      // BUG-3497: `fushi.local` is a virtual host served entirely by the
      // WebResourceRequested interceptor, yet Chromium still resolves it on
      // every main-frame navigation. `.local` goes to Windows multicast name
      // resolution (mDNS/LLMNR), which only fails after ~2.7 s and is not
      // negatively cached, so every book open and chapter turn sat blank for
      // ~2 s. The lookup already fails today (NavigationCompleted below turns
      // that failure into success); `~NOTFOUND` makes it fail immediately
      // without touching the system resolver. Keep the host in sync with
      // kReaderResourceHost (guard: webview2_reader_host_resolver_guard_test).
      auto options = Make<CoreWebView2EnvironmentOptions>();
      options->put_AdditionalBrowserArguments(WithTestMute(
        L"--autoplay-policy=no-user-gesture-required "
        L"--host-resolver-rules=\"MAP fushi.local ~NOTFOUND\"").c_str());
      hr = CreateCoreWebView2EnvironmentWithOptions(
        nullptr, userDataFolder.empty() ? nullptr : userDataFolder.c_str(),
        options.Get(),
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(callback).Get());
    }

    if (failedAndLog(hr)) {
      completionHandler(nullptr, nullptr, nullptr);
    }
  }

  void InAppWebView::initChannel(const std::optional<std::variant<std::string, int64_t>> viewId, const std::optional<std::string> channelName)
  {
    if (viewId.has_value()) {
      id = viewId.value();
    }
    channelDelegate = channelName.has_value() ? std::make_unique<WebViewChannelDelegate>(this, plugin->registrar->messenger(), channelName.value()) :
      std::make_unique<WebViewChannelDelegate>(this, plugin->registrar->messenger());
  }

  void InAppWebView::prepare(const InAppWebViewCreationParams& params)
  {
    if (!webView) {
      return;
    }

    wil::com_ptr<ICoreWebView2Settings> webView2Settings;
    auto hrWebView2Settings = webView->get_Settings(&webView2Settings);
    if (succeededOrLog(hrWebView2Settings)) {
      webView2Settings->put_IsScriptEnabled(settings->javaScriptEnabled);
      webView2Settings->put_IsZoomControlEnabled(settings->supportZoom);
      webView2Settings->put_AreDevToolsEnabled(settings->isInspectable);
      webView2Settings->put_AreDefaultContextMenusEnabled(!settings->disableContextMenu);
      // BUG-1105 / BUG-1097: kill WebView2's own link-preview status bar.
      //
      // Hovering a dictionary cross-reference (Yomitan structured content writes
      // the target straight into href) makes WebView2 paint the URL in the
      // bottom-left corner of the WebView. The runner's own native lookup
      // overlay was fixed for this in windows/runner/global_lookup_window.cpp,
      // but the IN-APP popup / reader / dictionary tab render the very same
      // popup.js through THIS fork, so they showed the same stray address.
      //
      // Deliberately UNCONDITIONAL — not a missing knob. Exposing it as a
      // setting would need a matching Dart field in
      // flutter_inappwebview_platform_interface, which lives in pub-cache and is
      // NOT forked here (only this windows package is vendored). And no Fushi
      // surface wants a browser status bar: every WebView in this app renders
      // EPUB / dictionary content, never a browsing chrome.
      //
      // put_IsStatusBarEnabled is on the BASE ICoreWebView2Settings, so the
      // get_Settings pointer above is enough — no QueryInterface for a newer
      // interface version.
      webView2Settings->put_IsStatusBarEnabled(FALSE);

      wil::com_ptr<ICoreWebView2Settings2> webView2Settings2;
      if (succeededOrLog(webView2Settings->QueryInterface(IID_PPV_ARGS(&webView2Settings2)))) {
        if (!settings->userAgent.empty()) {
          webView2Settings2->put_UserAgent(utf8_to_wide(settings->userAgent).c_str());
        }
      }
    }

    wil::com_ptr<ICoreWebView2Controller2> webViewController2;
    if (succeededOrLog(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController2)))) {
      BYTE alpha = settings->transparentBackground ? 0 : 255;
      webViewController2->put_DefaultBackgroundColor({ alpha, 255, 255, 255 });
    }

    // TODO-648 / BUG-361: disable WebView2's own OS drag-and-drop target.
    //
    // WebView2 defaults AllowExternalDrop=TRUE, which makes the runtime register
    // its own IDropTarget on the HOST top-level HWND so files can be dropped INTO
    // the web page. Fushi only renders trusted EPUB/dictionary HTML in WebView,
    // so dropping OS files into the page is never wanted. Worse, that registration
    // fights desktop_drop, which calls RegisterDragDrop once for the whole window:
    // WebView2 silently takes over the host HWND's drop target while a reader /
    // lookup WebView is alive, and on teardown (~InAppWebView -> Close()) it
    // RevokeDragDrop's its own target WITHOUT restoring desktop_drop's. The window
    // is then left with no valid IDropTarget, so dropping a .epub onto the shelf
    // shows the "forbidden" cursor app-wide (transient: only after a WebView has
    // been opened; an app restart re-registers and recovers).
    //
    // Explicitly opting out keeps the host window's drop registration owned solely
    // by desktop_drop for the whole app lifetime. AllowExternalDrop lives on
    // ICoreWebView2Controller4 (added in WebView2 SDK 1.0.1108.44; this fork pins a
    // newer SDK). QueryInterface can fail on an older installed Runtime, in which
    // case we skip silently (no crash) -- those Runtimes predate the API entirely.
    wil::com_ptr<ICoreWebView2Controller4> webViewController4;
    if (SUCCEEDED(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController4)))) {
      failedLog(webViewController4->put_AllowExternalDrop(FALSE));
    }

    // required to make Runtime events work
    failedLog(webView->CallDevToolsProtocolMethod(L"Runtime.enable", L"{}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        failedLog(errorCode);
        return S_OK;
      }
    ).Get()));

    // required to make Page events work and to add User Scripts
    failedLog(webView->CallDevToolsProtocolMethod(L"Page.enable", L"{}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        failedLog(errorCode);
        return S_OK;
      }
    ).Get()));

    // required to use Network domain
    failedLog(webView->CallDevToolsProtocolMethod(L"Network.enable", L"{}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        failedLog(errorCode);
        return S_OK;
      }
    ).Get()));

    // required to use Fetch domain and implement the shouldOverrideUrlLoading event correctly
    failedLog(webView->CallDevToolsProtocolMethod(L"Fetch.enable", L"{\"patterns\": [{\"resourceType\": \"Document\", \"requestStage\": \"Request\"}]}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        failedLog(errorCode);
        return S_OK;
      }
    ).Get()));

    failedLog(webView->CallDevToolsProtocolMethod(L"Page.getFrameTree", L"{}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        if (succeededOrLog(errorCode)) {
          auto treeJson = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
          pageFrameId_ = treeJson["frameTree"]["frame"]["id"].get<std::string>();
        }
        return S_OK;
      }
    ).Get()));

    if (userContentController) {
      userContentController->addPluginScript(std::move(createJavaScriptBridgePluginScript()));
      if (params.initialUserScripts.has_value()) {
        userContentController->addUserOnlyScripts(params.initialUserScripts.value());
      }
    }

    registerEventHandlers();
  }

  void InAppWebView::registerEventHandlers()
  {
    if (!webView) {
      return;
    }

    if (succeededOrLog(webView->GetDevToolsProtocolEventReceiver(L"Fetch.requestPaused", &fetchRequestPausedEventReceiver_))) {
      auto alive = alive_;
      failedAndLog(fetchRequestPausedEventReceiver_->add_DevToolsProtocolEventReceived(
        Callback<ICoreWebView2DevToolsProtocolEventReceivedEventHandler>(
          [this, alive](
            ICoreWebView2* sender,
            ICoreWebView2DevToolsProtocolEventReceivedEventArgs* args) -> HRESULT
          {
            if (!*alive) {
              return S_OK;
            }
            wil::unique_cotaskmem_string json;
            if (succeededOrLog(args->get_ParameterObjectAsJson(&json))) {
              auto requestPausedData = nlohmann::json::parse(wide_to_utf8(json.get()));

              auto requestId = requestPausedData.at("requestId").get<std::string>();
              auto resourceType = requestPausedData.at("resourceType").get<std::string>();
              auto isResponseStage = requestPausedData.contains("responseStatusCode");
              auto frameId = requestPausedData.at("frameId").get<std::string>();

              auto request = requestPausedData.at("request").get<nlohmann::json>();
              std::optional<std::string> url = request.at("url").is_string() ? request.at("url").get<std::string>() : std::optional<std::string>{};
              std::optional<std::string> urlFragment = request.contains("urlFragment") && request.at("urlFragment").is_string() ? request.at("urlFragment").get<std::string>() : std::optional<std::string>{};
              if (url.has_value() && urlFragment.has_value()) {
                url = url.value() + urlFragment.value();
              }
              auto isForMainFrame = pageFrameId_.empty() || string_equals(pageFrameId_, frameId);

              auto allowRequest = [this, requestId, url, isForMainFrame, alive]()
                {
                  if (!*alive) {
                    return;
                  }
                  failedAndLog(webView->CallDevToolsProtocolMethod(L"Fetch.continueRequest",
                    utf8_to_wide("{\"requestId\":\"" + requestId + "\"}").c_str(),
                    Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
                      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
                      {
                        failedLog(errorCode);
                        return S_OK;
                      }
                    ).Get()));

                  if (channelDelegate && isForMainFrame) {
                    // if shouldOverrideUrlLoading is used, then call onLoadStart and onProgressChanged here
                    // to match the behaviour of the other platforms
                    channelDelegate->onLoadStart(url);
                    channelDelegate->onProgressChanged(0);
                  }
                };

              auto cancelRequest = [this, requestId, alive]()
                {
                  if (!*alive) {
                    return;
                  }
                  failedAndLog(webView->CallDevToolsProtocolMethod(L"Fetch.failRequest",
                    utf8_to_wide("{\"requestId\":\"" + requestId + "\", \"errorReason\": \"Aborted\"}").c_str(),
                    Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
                      [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
                      {
                        failedLog(errorCode);
                        return S_OK;
                      }
                    ).Get()));
                };

              if (!isResponseStage && channelDelegate && settings->useShouldOverrideUrlLoading && string_equals(resourceType, "Document")) {
                std::optional<std::string> method = request.at("method").is_string() ? request.at("method").get<std::string>() : std::optional<std::string>{};
                std::optional<std::map<std::string, std::string>> headers = request.at("headers").is_object() ? request.at("headers").get<std::map<std::string, std::string>>() : std::optional<std::map<std::string, std::string>>{};
                std::optional<std::string> redirectedRequestId = request.contains("redirectedRequestId") && request.at("redirectedRequestId").is_string() ? request.at("redirectedRequestId").get<std::string>() : std::optional<std::string>{};

                std::optional<std::vector<uint8_t>> body = std::optional<std::vector<uint8_t>>{};
                auto hasPostData = request.contains("hasPostData") && request.at("hasPostData").is_boolean() && request.at("hasPostData").get<bool>()
                  && request.contains("postDataEntries") && request.at("postDataEntries").is_array();
                if (hasPostData) {
                  auto postDataEntries = request.at("postDataEntries").get<std::vector<nlohmann::json>>();

                  if (postDataEntries.size() > 0) {
                    body = std::vector<uint8_t>{};
                    for (auto const& entry : postDataEntries) {
                      if (entry.contains("bytes")) {
                        try {
                          auto entryData = base64_decode(entry.at("bytes").get<std::string>());
                          std::vector<uint8_t> bytes(entryData.begin(), entryData.end());
                          body->insert(body->end(), bytes.begin(), bytes.end());
                        }
                        catch (const std::exception& err) {
                          debugLog("Error decoding base64 data");
                          debugLog(err.what());
                          body = std::optional<std::vector<uint8_t>>{};
                          break;
                        }
                      }
                    }
                  }
                }

                BOOL isRedirect = redirectedRequestId.has_value() && !redirectedRequestId.value().empty();

                std::optional<NavigationActionType> navigationType = isRedirect ? NavigationActionType::other : std::optional<NavigationActionType>{};

                auto urlRequest = std::make_shared<URLRequest>(url, method, headers, body);
                auto navigationAction = std::make_shared<NavigationAction>(
                  urlRequest,
                  isForMainFrame,
                  isRedirect,
                  navigationType
                );

                auto callback = std::make_unique<WebViewChannelDelegate::ShouldOverrideUrlLoadingCallback>();
                callback->nonNullSuccess = [this, allowRequest, cancelRequest](const NavigationActionPolicy actionPolicy)
                  {
                    if (actionPolicy == NavigationActionPolicy::allow) {
                      allowRequest();
                    }
                    else {
                      cancelRequest();
                    }
                    return false;
                  };
                auto defaultBehaviour = [this, allowRequest](const std::optional<const NavigationActionPolicy> actionPolicy)
                  {
                    allowRequest();
                  };
                callback->defaultBehaviour = defaultBehaviour;
                callback->error = [defaultBehaviour](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
                  {
                    debugLog(error_code + ", " + error_message);
                    defaultBehaviour(std::nullopt);
                  };
                channelDelegate->shouldOverrideUrlLoading(std::move(navigationAction), std::move(callback));
              }
              else {
                // check if a custom event listener is found and give back the opportunity to it to handle the request
                // through the Chrome Dev Protocol API
                if (!map_contains(devToolsProtocolEventListener_, std::string("Fetch.requestPaused"))) {
                  // if a custom event listener is not found, continue the request
                  allowRequest();
                }
              }
            }

            return S_OK;
          })
        .Get(), &fetchRequestPausedToken_));
    }

    failedLog(webView->add_NavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
        [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2NavigationStartingEventArgs* args)
        {
          if (!*alive) {
            return S_OK;
          }
          isLoading_ = true;

          wil::unique_cotaskmem_string uri = nullptr;
          std::optional<std::string> url = SUCCEEDED(args->get_Uri(&uri)) ? wide_to_utf8(uri.get()) : std::optional<std::string>{};

          BOOL isUserInitiated;
          if (FAILED(args->get_IsUserInitiated(&isUserInitiated))) {
            isUserInitiated = FALSE;
          }

          BOOL isRedirect;
          if (FAILED(args->get_IsRedirected(&isRedirect))) {
            isRedirect = FALSE;
          }

          UINT64 navigationId;
          const bool hasNavigationId = SUCCEEDED(args->get_NavigationId(&navigationId));

          // BUG-6139: NavigationStarting is main-frame only and precedes the
          // navigation's request, so this is how WebResourceRequested learns which
          // DOCUMENT request is the main frame's (recorded even without a channel
          // delegate: the tracker must not miss a navigation).
          if (hasNavigationId && url.has_value()) {
            mainFrameRequests_.OnNavigationStarting(navigationId, url.value(), isRedirect, isUserInitiated);
          }

          if (!channelDelegate) {
            args->put_Cancel(false);
            return S_OK;
          }

          wil::unique_cotaskmem_string requestMethod = nullptr;
          wil::com_ptr<ICoreWebView2HttpRequestHeaders> requestHeaders = nullptr;
          std::optional<std::map<std::string, std::string>> headers = std::optional<std::map<std::string, std::string>>{};
          if (SUCCEEDED(args->get_RequestHeaders(&requestHeaders))) {
            headers = std::make_optional<std::map<std::string, std::string>>({});
            wil::com_ptr<ICoreWebView2HttpHeadersCollectionIterator> iterator;
            requestHeaders->GetIterator(&iterator);
            BOOL hasCurrent = FALSE;
            while (SUCCEEDED(iterator->get_HasCurrentHeader(&hasCurrent)) && hasCurrent) {
              wil::unique_cotaskmem_string name;
              wil::unique_cotaskmem_string value;

              if (SUCCEEDED(iterator->GetCurrentHeader(&name, &value))) {
                headers->insert({ wide_to_utf8(name.get()), wide_to_utf8(value.get()) });
              }

              BOOL hasNext = FALSE;
              iterator->MoveNext(&hasNext);
            }

            requestHeaders->GetHeader(L"Flutter-InAppWebView-Request-Method", &requestMethod);
            requestHeaders->RemoveHeader(L"Flutter-InAppWebView-Request-Method");
          }

          std::optional<std::string> method = requestMethod ? wide_to_utf8(requestMethod.get()) : std::optional<std::string>{};

          std::optional<NavigationActionType> navigationType = std::nullopt;
          wil::com_ptr<ICoreWebView2NavigationStartingEventArgs3> args3;
          if (SUCCEEDED(args->QueryInterface(IID_PPV_ARGS(&args3)))) {
            COREWEBVIEW2_NAVIGATION_KIND navigationKind;
            if (SUCCEEDED(args3->get_NavigationKind(&navigationKind))) {
              switch (navigationKind) {
              case COREWEBVIEW2_NAVIGATION_KIND_RELOAD:
                navigationType = NavigationActionType::reload;
                break;
              case COREWEBVIEW2_NAVIGATION_KIND_BACK_OR_FORWARD:
                navigationType = NavigationActionType::backForward;
                break;
              case COREWEBVIEW2_NAVIGATION_KIND_NEW_DOCUMENT:
                if (isUserInitiated && !isRedirect) {
                  navigationType = NavigationActionType::linkActivated;
                }
                else {
                  navigationType = NavigationActionType::other;
                }
                break;
              default:
                navigationType = NavigationActionType::other;
              }
            }
          }

          auto urlRequest = std::make_shared<URLRequest>(url, method, headers, std::nullopt);
          auto navigationAction = std::make_shared<NavigationAction>(
            urlRequest,
            true,
            isRedirect,
            navigationType
          );

          lastNavigationAction_ = navigationAction;

          if (hasNavigationId) {
            navigationActions_.insert({ navigationId, navigationAction });
          }

          // if shouldOverrideUrlLoading is not used, then call onLoadStart and onProgressChanged here
          if (!settings->useShouldOverrideUrlLoading) {
            channelDelegate->onLoadStart(url);
            channelDelegate->onProgressChanged(0);
          }
          args->put_Cancel(false);

          return S_OK;
        }
      ).Get(), &navigationStartingToken_));

    failedLog(webView->add_ContentLoading(
      Callback<ICoreWebView2ContentLoadingEventHandler>(
        [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2ContentLoadingEventArgs* args)
        {
          if (!*alive) {
            return S_OK;
          }
          // Fushi bridge lock：ContentLoading 只在顶层 frame 提交新文档时触发（同文档的
          // fragment / pushState 不触发，子 frame 导航走 Frame 事件）——新文档回到未锁定。
          // 故意不在 NavigationStarting 清：导航可能被取消 / 变成下载，旧文档仍活着，
          // 那时清令牌等于把还在跑的已锁页面解锁。
          bridgeLockToken_.clear();
          bridgeLockSource_.clear();
          if (channelDelegate) {
            channelDelegate->onProgressChanged(33);
          }
          return S_OK;
        }
      ).Get(), &contentLoadingToken_));

    failedLog(webView->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
        [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2NavigationCompletedEventArgs* args)
        {
          if (!*alive) {
            return S_OK;
          }
          isLoading_ = false;

          evaluateJavascript(PLATFORM_READY_JS_SOURCE, ContentWorld::page(), nullptr);

          std::shared_ptr<NavigationAction> navigationAction;
          UINT64 navigationId;
          if (SUCCEEDED(args->get_NavigationId(&navigationId))) {
            mainFrameRequests_.OnNavigationCompleted(navigationId);
            navigationAction = map_at_or_null(navigationActions_, navigationId);
            if (navigationAction) {
              navigationActions_.erase(navigationId);
            }
          }

          COREWEBVIEW2_WEB_ERROR_STATUS webErrorType = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
          args->get_WebErrorStatus(&webErrorType);

          BOOL isSuccess;
          args->get_IsSuccess(&isSuccess);

          if (channelDelegate) {
            wil::unique_cotaskmem_string uri;
            std::optional<std::string> url = SUCCEEDED(webView->get_Source(&uri)) ? wide_to_utf8(uri.get()) : std::optional<std::string>{};

            channelDelegate->onProgressChanged(100);
            if (isSuccess) {
              // 正常成功：清掉本次主框架可能记下的注入标记，避免集合泄漏。
              if (url.has_value()) {
                consumeMainFrameInjectedOk(url.value());
              }
              channelDelegate->onLoadStop(url);
            }
            else if (navigationAction) {
              // 证书错误（WebErrorStatus 1–5）也要回 onReceivedError：上游原先把它们滤掉、
              // 留给从未实现的 ServerTrustAuth 回调，结果 Dart 侧收不到任何失败信号，
              // 页面停在 WebView2 自带的拦截页上，app 的失败页 / 重试 / 历史判定都不跑。
              // 根治 fushi.local 假失败：拦截器已为该主框架 URL 注入 2xx 响应，
              // 内容已渲染，引擎因自定义域 DNS 解析失败误报 IsSuccess=FALSE —— 当成功。
              if (url.has_value() && consumeMainFrameInjectedOk(url.value())) {
                channelDelegate->onLoadStop(url);
              }
              else {
                auto webResourceRequest = std::make_unique<WebResourceRequest>(url, navigationAction->request->method, navigationAction->request->headers, navigationAction->isForMainFrame);
                int httpStatusCode = 0;
                wil::com_ptr<ICoreWebView2NavigationCompletedEventArgs2> args2;
                if (SUCCEEDED(args->QueryInterface(IID_PPV_ARGS(&args2))) && SUCCEEDED(args2->get_HttpStatusCode(&httpStatusCode)) && httpStatusCode >= 400) {
                  auto webResourceResponse = std::make_unique<WebResourceResponse>(std::optional<std::string>{},
                    std::optional<std::string>{},
                    httpStatusCode,
                    std::optional<std::string>{},
                    std::optional<std::map<std::string, std::string>>{},
                    std::optional<std::vector<uint8_t>>{});
                  channelDelegate->onReceivedHttpError(std::move(webResourceRequest), std::move(webResourceResponse));
                  // WebView2 把主框架 4xx/5xx 一律报成 IsSuccess=FALSE，但文档其实已经加载
                  // 完（网站自己的 404 页，或空响应体时 Chromium 换上的 HTTP ERROR 页）。
                  // Android / iOS 在 HTTP 错误后照常回 onLoadStop；这里不补，Dart 侧就永远
                  // 停在 loading、加载后钩子（标题、历史、取词脚本、空白页判定）一个都不跑。
                  channelDelegate->onLoadStop(url);
                }
                else if (httpStatusCode < 400) {
                  auto webResourceError = std::make_unique<WebResourceError>(WebErrorStatusDescription[webErrorType], webErrorType);
                  channelDelegate->onReceivedError(std::move(webResourceRequest), std::move(webResourceError));
                }
              }
            }
          }

          return S_OK;
        }
      ).Get(), &navigationCompletedToken_));

    failedLog(webView->add_DocumentTitleChanged(Callback<ICoreWebView2DocumentTitleChangedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, IUnknown* args)
      {
        if (!*alive) {
          return S_OK;
        }
        if (channelDelegate) {
          wil::unique_cotaskmem_string title;
          sender->get_DocumentTitle(&title);
          channelDelegate->onTitleChanged(title.is_valid() ? wide_to_utf8(title.get()) : std::optional<std::string>{});
        }
        return S_OK;
      }
    ).Get(), &documentTitleChangedToken_));

    failedLog(webView->add_HistoryChanged(Callback<ICoreWebView2HistoryChangedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, IUnknown* args)
      {
        if (!*alive) {
          return S_OK;
        }
        if (channelDelegate) {
          std::optional<bool> isReload = std::nullopt;
          if (lastNavigationAction_ && lastNavigationAction_->navigationType.has_value()) {
            isReload = lastNavigationAction_->navigationType.value() == NavigationActionType::reload;
          }
          channelDelegate->onUpdateVisitedHistory(getUrl(), isReload);
        }
        return S_OK;
      }
    ).Get(), &historyChangedToken_));

    // TODO-964：cdb dump 确证的崩点。WebMessageReceived 解析含 "name" 字段的 JSON，
    // 析构后迟到回调把已被复用为 JSON 消息缓冲的内存当 this 解引用 → UAF。
    // 捕获 alive_ 拷贝，入口先判存活；内部 callHandler 的 resolve/reject 回调经 Dart 桥
    // 异步回来仍会触碰 this->evaluateJavascript，也各自捕获 alive 并先判存活。
    failedLog(webView->add_WebMessageReceived(Callback<ICoreWebView2WebMessageReceivedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2WebMessageReceivedEventArgs* args)
      {
        if (!*alive) {
          return S_OK;
        }
        if (!channelDelegate) {
          return S_OK;
        }

        // Fushi bridge lock：WebMessageReceived 只承接顶层文档的 chrome.webview.postMessage
        // （iframe 的 postMessage 走 ICoreWebView2Frame::WebMessageReceived，本插件不订阅）；
        // Source 仍作为令牌之外的第二道校验（spec 第 7 条）。
        std::wstring messageSource;
        {
          wil::unique_cotaskmem_string sourceRaw;
          if (SUCCEEDED(args->get_Source(&sourceRaw)) && sourceRaw) {
            messageSource = sourceRaw.get();
          }
        }

        wil::unique_cotaskmem_string json;
        if (succeededOrLog(args->get_WebMessageAsJson(&json))) {
          auto message = nlohmann::json::parse(wide_to_utf8(json.get()), nullptr, false);

          if (message.is_object() && message.contains("name") && message.at("name").is_string() && message.contains("body") && message.at("body").is_object()) {
            auto name = message.at("name").get<std::string>();
            auto body = message.at("body").get<nlohmann::json>();

            if (name.compare(FUSHI_BRIDGE_LOCK_HANDLER_NAME) == 0) {
              auto lockCallHandlerID = body.contains("_callHandlerID") && body.at("_callHandlerID").is_number_integer() ? body.at("_callHandlerID").get<int64_t>() : 0;
              handleBridgeLockRequest(messageSource, lockCallHandlerID);
              return S_OK;
            }

            if (!bridgeLockToken_.empty()) {
              std::string presentedToken;
              const bool hasToken = body.contains("_fushiBridgeToken") && body.at("_fushiBridgeToken").is_string();
              if (hasToken) {
                presentedToken = body.at("_fushiBridgeToken").get<std::string>();
              }
              if (!isBridgeMessageAuthorized(messageSource, hasToken ? &presentedToken : nullptr)) {
                fushiBridgeLockWarn("dropped JS->native message on locked bridge (missing/invalid token or unexpected source): " + wide_to_utf8(messageSource));
                return S_OK;
              }
            }

            if (name.compare("callHandler") == 0 && body.contains("handlerName") && body.at("handlerName").is_string()) {
              auto handlerName = body.at("handlerName").get<std::string>();
              auto callHandlerID = body.at("_callHandlerID").is_number_integer() ? body.at("_callHandlerID").get<int64_t>() : 0;
              std::string handlerArgs = body.at("args").is_string() ? body.at("args").get<std::string>() : "";

              auto callback = std::make_unique<WebViewChannelDelegate::CallJsHandlerCallback>();
              callback->defaultBehaviour = [this, callHandlerID, alive](const std::optional<const flutter::EncodableValue*> response)
                {
                  if (!*alive) {
                    return;
                  }
                  std::string json = "null";
                  if (response.has_value() && !response.value()->IsNull()) {
                    json = std::get<std::string>(*(response.value()));
                  }

                  evaluateJavascript("if (window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "] != null) { \
                      window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "].resolve(" + json + "); \
                      delete window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "]; \
                    }", ContentWorld::page(), nullptr);
                };
              callback->error = [this, callHandlerID, alive](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
                {
                  if (!*alive) {
                    return;
                  }
                  auto errorMessage = error_code + ", " + error_message;
                  debugLog(errorMessage);

                  evaluateJavascript("if (window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "] != null) { \
                      window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "].reject(new Error('" + replace_all_copy(errorMessage, "\'", "\\'") + "')); \
                      delete window." + JAVASCRIPT_BRIDGE_NAME + "[" + std::to_string(callHandlerID) + "]; \
                    }", ContentWorld::page(), nullptr);
                };
              channelDelegate->onCallJsHandler(handlerName, handlerArgs, std::move(callback));
            }
          }
        }

        return S_OK;
      }
    ).Get(), &webMessageReceivedToken_));

    if (succeededOrLog(webView->GetDevToolsProtocolEventReceiver(L"Runtime.consoleAPICalled", &consoleMessageEventReceiver_))) {
      auto alive = alive_;
      failedLog(consoleMessageEventReceiver_->add_DevToolsProtocolEventReceived(
        Callback<ICoreWebView2DevToolsProtocolEventReceivedEventHandler>(
          [this, alive](
            ICoreWebView2* sender,
            ICoreWebView2DevToolsProtocolEventReceivedEventArgs* args) -> HRESULT
          {
            if (!*alive) {
              return S_OK;
            }
            if (!channelDelegate) {
              return S_OK;
            }

            wil::unique_cotaskmem_string json;
            if (succeededOrLog(args->get_ParameterObjectAsJson(&json))) {
              auto consoleMessageJson = nlohmann::json::parse(wide_to_utf8(json.get()));

              auto level = consoleMessageJson.at("type").get<std::string>();
              int64_t messageLevel = 1;
              if (string_equals(level, "log")) {
                messageLevel = 1;
              }
              else if (string_equals(level, "debug")) {
                messageLevel = 0;
              }
              else if (string_equals(level, "error")) {
                messageLevel = 3;
              }
              else if (string_equals(level, "info")) {
                messageLevel = 1;
              }
              else if (string_equals(level, "warn")) {
                messageLevel = 2;
              }

              auto consoleArgs = consoleMessageJson.at("args").get<std::vector<nlohmann::json>>();
              auto message = join(functional_map(consoleArgs, [](const nlohmann::json& json) { return json.contains("value") ? json.at("value").dump() : (json.contains("description") ? json.at("description").dump() : json.dump()); }), std::string{ " " });
              channelDelegate->onConsoleMessage(message, messageLevel);
            }

            return S_OK;
          })
        .Get(), &consoleMessageToken_));
    }

    failedLog(webView->add_NewWindowRequested(
      Callback<ICoreWebView2NewWindowRequestedEventHandler>(
        [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2NewWindowRequestedEventArgs* args)
        {
          if (!*alive) {
            return S_OK;
          }
          wil::com_ptr<ICoreWebView2Deferral> deferral;
          if (channelDelegate && plugin && plugin->inAppWebViewManager && succeededOrLog(args->GetDeferral(&deferral))) {
            plugin->inAppWebViewManager->windowAutoincrementId++;
            int64_t windowId = plugin->inAppWebViewManager->windowAutoincrementId;
            // The manager entry owns the deferral (NewWindowRequestedArgs completes it exactly
            // once); this WebView remembers the id so ~InAppWebView can complete a request the
            // app accepted (onCreateWindow -> true) but never opened a window WebView for.
            auto newWindowRequestedArgs = std::make_unique<NewWindowRequestedArgs>(args, deferral);
            plugin->inAppWebViewManager->windowWebViews.insert({ windowId, std::move(newWindowRequestedArgs) });
            trackPendingNewWindow(windowId);

            wil::unique_cotaskmem_string uri = nullptr;
            std::optional<std::string> url = SUCCEEDED(args->get_Uri(&uri)) ? wide_to_utf8(uri.get()) : std::optional<std::string>{};

            BOOL hasGesture;
            if (FAILED(args->get_IsUserInitiated(&hasGesture))) {
              hasGesture = FALSE;
            }

            wil::com_ptr<ICoreWebView2WindowFeatures> webviewWindowFeatures;
            std::optional<std::unique_ptr<WindowFeatures>> windowFeatures;
            if (SUCCEEDED(args->get_WindowFeatures(&webviewWindowFeatures))) {
              windowFeatures = std::make_unique<WindowFeatures>(webviewWindowFeatures);
            }

            auto urlRequest = std::make_shared<URLRequest>(url, "GET", std::nullopt, std::nullopt);
            auto createWindowAction = std::make_shared<CreateWindowAction>(
              urlRequest,
              windowId,
              true,
              hasGesture,
              std::move(windowFeatures));

            auto callback = std::make_unique<WebViewChannelDelegate::CreateWindowCallback>();
            auto defaultBehaviour = [this, windowId, urlRequest, alive](const std::optional<const bool> handledByClient)
              {
                if (!*alive) {
                  // ~InAppWebView already completed (and erased) this request, or the manager
                  // that owned it is gone and its entry completed itself.
                  return;
                }
                loadUrl(urlRequest);
                completePendingNewWindow(windowId);
              };
            callback->nonNullSuccess = [](const bool handledByClient)
              {
                return !handledByClient;
              };
            callback->defaultBehaviour = defaultBehaviour;
            callback->error = [this, defaultBehaviour](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
              {
                debugLog(error_code + ", " + error_message);
                defaultBehaviour(std::nullopt);
              };
            channelDelegate->onCreateWindow(std::move(createWindowAction), std::move(callback));
          }
          return S_OK;
        }
      ).Get(), &newWindowRequestedToken_));

    failedLog(webView->add_WindowCloseRequested(Callback<ICoreWebView2WindowCloseRequestedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, IUnknown* args)
      {
        if (!*alive) {
          return S_OK;
        }
        if (channelDelegate) {
          channelDelegate->onCloseWindow();
        }
        return S_OK;
      }
    ).Get(), &windowCloseRequestedToken_));

    // 下载：Dart 侧实现了 onDownloadStartRequest（_inferInitialSettings 会据此把
    // useOnDownloadStart 置 true，setSettings 也会实时更新）时，取消 WebView2 自带下载
    // （不落系统「下载」目录、不弹 Edge 下载浮层），把请求转给 Dart，由宿主自己下载；
    // 没实现则不碰，保持 WebView2 默认行为（headless / 其它使用方不受影响）。
    // 与 Android DownloadListener 的约定一致：事件是单向通知，Dart 回调无返回值。
    wil::com_ptr<ICoreWebView2_4> webView4;
    if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView4)))) {
      failedLog(webView4->add_DownloadStarting(
        Callback<ICoreWebView2DownloadStartingEventHandler>(
          [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2DownloadStartingEventArgs* args)
          {
            if (!*alive) {
              return S_OK;
            }
            if (!channelDelegate || !settings || !settings->useOnDownloadStart) {
              return S_OK;
            }

            wil::com_ptr<ICoreWebView2DownloadOperation> operation;
            if (FAILED(args->get_DownloadOperation(&operation)) || !operation) {
              return S_OK;
            }
            wil::unique_cotaskmem_string uri;
            if (FAILED(operation->get_Uri(&uri)) || !uri) {
              return S_OK;
            }
            const std::string url = wide_to_utf8(uri.get());
            // blob: 地址只在页面上下文里有效，宿主的 HTTP 客户端取不到；交给 Dart 只会
            // 失败并把这次下载弄丢，所以保留 WebView2 自带下载（平台边界，不转发）。
            if (url.empty() || starts_with(url, std::string{ "blob:" })) {
              return S_OK;
            }

            wil::unique_cotaskmem_string mimeTypeRaw;
            std::optional<std::string> mimeType = SUCCEEDED(operation->get_MimeType(&mimeTypeRaw)) && mimeTypeRaw && *mimeTypeRaw.get() != L'\0'
              ? wide_to_utf8(mimeTypeRaw.get()) : std::optional<std::string>{};

            wil::unique_cotaskmem_string contentDispositionRaw;
            std::optional<std::string> contentDisposition = SUCCEEDED(operation->get_ContentDisposition(&contentDispositionRaw)) && contentDispositionRaw && *contentDispositionRaw.get() != L'\0'
              ? wide_to_utf8(contentDispositionRaw.get()) : std::optional<std::string>{};

            // TotalBytesToReceive 来自 Content-Length，未知时为 -1（与 Android 约定一致）。
            INT64 totalBytes = -1;
            if (FAILED(operation->get_TotalBytesToReceive(&totalBytes))) {
              totalBytes = -1;
            }

            // WebView2 已按 Content-Disposition / URL / MIME 推好的保存路径，取文件名部分。
            std::optional<std::string> suggestedFilename;
            wil::unique_cotaskmem_string resultFilePath;
            if (SUCCEEDED(args->get_ResultFilePath(&resultFilePath)) && resultFilePath && *resultFilePath.get() != L'\0') {
              const std::wstring fileName = std::filesystem::path(resultFilePath.get()).filename().wstring();
              if (!fileName.empty()) {
                suggestedFilename = wide_to_utf8(fileName);
              }
            }

            std::optional<std::string> userAgent;
            wil::com_ptr<ICoreWebView2Settings> webViewSettings;
            wil::com_ptr<ICoreWebView2Settings2> webViewSettings2;
            wil::unique_cotaskmem_string userAgentRaw;
            if (webView && SUCCEEDED(webView->get_Settings(&webViewSettings)) &&
              SUCCEEDED(webViewSettings->QueryInterface(IID_PPV_ARGS(&webViewSettings2))) &&
              SUCCEEDED(webViewSettings2->get_UserAgent(&userAgentRaw)) && userAgentRaw) {
              userAgent = wide_to_utf8(userAgentRaw.get());
            }

            failedLog(args->put_Cancel(TRUE));

            auto request = std::make_shared<DownloadStartRequest>(
              url,
              userAgent,
              contentDisposition,
              mimeType,
              static_cast<int64_t>(totalBytes),
              suggestedFilename,
              std::nullopt);
            channelDelegate->onDownloadStartRequest(std::move(request));
            return S_OK;
          }
        ).Get(), &downloadStartingToken_));
    }

    // 进程失败：上游 Windows 实现从未接 ProcessFailed，主渲染进程 / 浏览器进程退出后 Dart 侧
    // onRenderProcessGone 永不触发，WebView 停在死页面（黑屏回不来）。这里按 kind 转发：
    // · RENDER_PROCESS_EXITED：主框架渲染进程没了，本 WebView 报废，宿主重建表面；
    // · BROWSER_PROCESS_EXITED：整个浏览器进程（含环境）没了，宿主还要换新环境再重建。
    // 其余 kind（iframe 渲染进程、GPU / 工具进程、无响应）WebView2 会自行恢复或不影响主页面，
    // 不转发——转发了宿主会无谓重建、打断正常播放。
    failedLog(webView->add_ProcessFailed(Callback<ICoreWebView2ProcessFailedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2ProcessFailedEventArgs* args)
      {
        if (!*alive || !channelDelegate) {
          return S_OK;
        }
        COREWEBVIEW2_PROCESS_FAILED_KIND kind;
        if (FAILED(args->get_ProcessFailedKind(&kind))) {
          return S_OK;
        }
        std::string kindName;
        if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) {
          kindName = "render";
        }
        else if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED) {
          kindName = "browser";
        }
        else {
          return S_OK;
        }
        // 被正常终止（任务管理器结束 / 系统回收）不算崩溃；读不到原因（旧运行时）按崩溃处理。
        bool didCrash = true;
        wil::com_ptr<ICoreWebView2ProcessFailedEventArgs2> args2;
        if (SUCCEEDED(args->QueryInterface(IID_PPV_ARGS(&args2)))) {
          COREWEBVIEW2_PROCESS_FAILED_REASON reason;
          if (SUCCEEDED(args2->get_Reason(&reason))) {
            didCrash = reason != COREWEBVIEW2_PROCESS_FAILED_REASON_TERMINATED;
          }
        }
        debugLog("ProcessFailed kind=" + kindName);
        channelDelegate->onRenderProcessGone(didCrash, kindName);
        return S_OK;
      }
    ).Get(), &processFailedToken_));

    failedLog(webView->add_PermissionRequested(Callback<ICoreWebView2PermissionRequestedEventHandler>(
      [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2PermissionRequestedEventArgs* args)
      {
        if (!*alive) {
          return S_OK;
        }
        wil::com_ptr<ICoreWebView2Deferral> deferral;
        if (channelDelegate && succeededOrLog(args->GetDeferral(&deferral))) {
          wil::unique_cotaskmem_string uri;
          std::string url = SUCCEEDED(args->get_Uri(&uri)) ? wide_to_utf8(uri.get()) : "";

          COREWEBVIEW2_PERMISSION_KIND resource = COREWEBVIEW2_PERMISSION_KIND_UNKNOWN_PERMISSION;
          failedAndLog(args->get_PermissionKind(&resource));

          auto callback = std::make_unique<WebViewChannelDelegate::PermissionRequestCallback>();
          auto defaultBehaviour = [this, deferral, args, alive](const std::optional<const std::shared_ptr<PermissionResponse>> permissionResponse)
            {
              if (!*alive) {
                failedLog(deferral->Complete());
                return;
              }
              failedLog(args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY));
              failedLog(deferral->Complete());
            };
          callback->nonNullSuccess = [this, deferral, args, alive](const std::shared_ptr<PermissionResponse> permissionResponse)
            {
              if (!*alive) {
                failedLog(deferral->Complete());
                return false;
              }
              auto action = permissionResponse->action;
              if (action.has_value()) {
                switch (action.value()) {
                case PermissionResponseActionType::grant:
                  failedLog(args->put_State(COREWEBVIEW2_PERMISSION_STATE_ALLOW));
                  break;
                case PermissionResponseActionType::prompt:
                  failedLog(args->put_State(COREWEBVIEW2_PERMISSION_STATE_DEFAULT));
                  break;
                default:
                  failedLog(args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY));
                  break;
                }
                failedLog(deferral->Complete());
                return false;
              }
              return true;
            };
          callback->defaultBehaviour = defaultBehaviour;
          callback->error = [this, defaultBehaviour](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
            {
              debugLog(error_code + ", " + error_message);
              defaultBehaviour(std::nullopt);
            };
          channelDelegate->onPermissionRequest(url, { resource }, std::move(callback));
        }
        return S_OK;
      }
    ).Get(), &permissionRequestedToken_));

    // BUG-6132: the legacy AddWebResourceRequestedFilter is never matched by
    // requests from a frame Chromium puts in another renderer process -- the
    // dictionary popup's `<iframe sandbox="allow-scripts" srcdoc>` is moved into
    // one by IsolateSandboxedIframes -- so none of its image:// / dictmedia://
    // requests ever reached the handler below (measured: 0 events, at any delay).
    // The request-source-kind filter (ICoreWebView2_22) covers every frame of the
    // page ("DOCUMENT: main page including dedicated workers, iframes"); DOCUMENT
    // rather than ALL so service / shared worker requests, which WebView2 raises
    // on every CoreWebView2 of the environment, are not routed here. Old runtimes
    // without ICoreWebView2_22 keep the legacy filter (guard:
    // webview2_sandboxed_iframe_media_guard_test).
    // Known gap (Runtime 158, measured): requests a freshly created isolated frame
    // issues while it is still starting up (e.g. a <link> in its <head>) are not
    // raised under either filter; later ones are. See BUG-6132.
    {
      wil::com_ptr<ICoreWebView2_22> webView22;
      if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView22)))) {
        failedLog(webView22->AddWebResourceRequestedFilterWithRequestSourceKinds(
          L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL, COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_DOCUMENT));
      }
      else {
        debugLog("ICoreWebView2_22 unavailable: WebResourceRequested will not see "
          "requests from out-of-process iframes (BUG-6132)", true);
        failedLog(webView->AddWebResourceRequestedFilter(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL));
      }
    }
    // TODO-931: WebResourceRequested 的 success/null/default 回调跨 Dart 桥异步回来，可能晚于
    // ~InAppWebView。捕获 alive_ 的拷贝，每个异步回调入口先判存活：对象已析构则只 Complete
    // 在途 deferral（COM 引用计数仍有效）后直接返回，绝不触碰 this/channelDelegate/args/webViewEnv。
    // 一个 deferral 仅在恰好一条分支里 Complete 一次，dead 分支与 live 分支互斥，故不会 double-complete。
    failedLog(webView->add_WebResourceRequested(
      Callback<ICoreWebView2WebResourceRequestedEventHandler>(
        [this](
          ICoreWebView2* sender, ICoreWebView2WebResourceRequestedEventArgs* args)
        {
          wil::com_ptr<ICoreWebView2Deferral> deferral;
          wil::com_ptr<ICoreWebView2WebResourceRequest> webResourceRequest;
          if (channelDelegate && succeededOrLog(args->get_Request(&webResourceRequest)) && succeededOrLog(args->GetDeferral(&deferral))) {
            COREWEBVIEW2_WEB_RESOURCE_CONTEXT resourceContext = COREWEBVIEW2_WEB_RESOURCE_CONTEXT_OTHER;
            failedLog(args->get_ResourceContext(&resourceContext));
            auto request = std::make_shared<WebResourceRequest>(webResourceRequest, resourceContext, mainFrameRequests_);
            // 异步回调存活守卫：alive 是 alive_ 的 shared_ptr 拷贝，回调触发时若 *alive==false
            // 说明 InAppWebView 已析构。
            auto alive = alive_;

            // The add_WebResourceRequested event is by default raised for file, http, and https URI schemes.
            // This is also raised for registered custom URI schemes.
            // https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2?view=webview2-1.0.2792.45#add_webresourcerequested
            auto url = request->url.has_value() ? request->url.value() : "";
            auto isCustomScheme = !url.empty() && !starts_with(url, std::string{ "file://" }) && !starts_with(url, std::string{ "http://" }) && !starts_with(url, std::string{ "https://" });

            auto onLoadResourceWithCustomSchemeCallback = [this, deferral, request, args, alive]()
              {
                if (!*alive) {
                  failedLog(deferral->Complete());
                  return;
                }
                if (channelDelegate) {
                  auto callback = std::make_unique<WebViewChannelDelegate::LoadResourceWithCustomSchemeCallback>();
                  auto defaultBehaviour = [this, deferral, args, alive](const std::optional<std::shared_ptr<CustomSchemeResponse>> response)
                    {
                      failedLog(deferral->Complete());
                    };
                  callback->nonNullSuccess = [this, deferral, args, alive](const std::shared_ptr<CustomSchemeResponse> response)
                    {
                      if (!*alive) {
                        failedLog(deferral->Complete());
                        return false;
                      }
                      args->put_Response(response->toWebView2Response(webViewEnv));
                      failedLog(deferral->Complete());
                      return false;
                    };
                  callback->defaultBehaviour = defaultBehaviour;
                  callback->error = [this, defaultBehaviour](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
                    {
                      debugLog(error_code + ", " + error_message);
                      defaultBehaviour(std::nullopt);
                    };
                  channelDelegate->onLoadResourceWithCustomScheme(request, std::move(callback));
                }
                else {
                  failedLog(deferral->Complete());
                }
              };

            if (settings->useShouldInterceptRequest) {
              auto callback = std::make_unique<WebViewChannelDelegate::ShouldInterceptRequestCallback>();
              auto defaultBehaviour = [this, deferral, args, alive](const std::optional<std::shared_ptr<WebResourceResponse>> response)
                {
                  failedLog(deferral->Complete());
                };
              callback->nonNullSuccess = [this, deferral, args, request, alive](const std::shared_ptr<WebResourceResponse> response)
                {
                  if (!*alive) {
                    failedLog(deferral->Complete());
                    return false;
                  }
                  args->put_Response(response->toWebView2Response(webViewEnv));
                  // 根治准备：拦截器为主框架 document 注入了 2xx 响应时记下其 URL，
                  // 供 NavigationCompleted 把 fushi.local 的 DNS 假失败纠正为成功。
                  // 只认主框架（BUG-6139）：ResourceContext DOCUMENT 也包括 iframe 文档。
                  const int64_t statusCode = response->statusCode.value_or(200);
                  if (request->url.has_value() && statusCode >= 200 && statusCode < 300 &&
                      request->isForMainFrame.value_or(false)) {
                    rememberMainFrameInjectedOk(request->url.value());
                  }
                  failedLog(deferral->Complete());
                  return false;
                };
              callback->nullSuccess = [this, deferral, args, isCustomScheme, onLoadResourceWithCustomSchemeCallback, alive]()
                {
                  if (!*alive) {
                    failedLog(deferral->Complete());
                    return false;
                  }
                  if (isCustomScheme) {
                    onLoadResourceWithCustomSchemeCallback();
                  }
                  else {
                    failedLog(deferral->Complete());
                  }
                  return false;
                };
              callback->defaultBehaviour = defaultBehaviour;
              callback->error = [this, defaultBehaviour](const std::string& error_code, const std::string& error_message, const flutter::EncodableValue* error_details)
                {
                  debugLog(error_code + ", " + error_message);
                  defaultBehaviour(std::nullopt);
                };
              channelDelegate->shouldInterceptRequest(request, std::move(callback));
            }
            else if (isCustomScheme) {
              onLoadResourceWithCustomSchemeCallback();
            }
            else {
              failedLog(deferral->Complete());
            }
          }
          return S_OK;
        }
      ).Get(), &webResourceRequestedToken_));

    wil::com_ptr<ICoreWebView2_2> webView2;
    if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView2)))) {
      failedLog(webView2->add_DOMContentLoaded(
        Callback<ICoreWebView2DOMContentLoadedEventHandler>(
          [this, alive = alive_](ICoreWebView2* sender, ICoreWebView2DOMContentLoadedEventArgs* args)
          {
            if (!*alive) {
              return S_OK;
            }
            if (channelDelegate) {
              channelDelegate->onProgressChanged(66);
            }
            return S_OK;
          }
        ).Get(), &domContentLoadedToken_));
    }

    /*
    wil::com_ptr<ICoreWebView2_14> webView14;
    if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView14)))) {
      failedLog(webView14->add_ServerCertificateErrorDetected(
        Callback<ICoreWebView2ServerCertificateErrorDetectedEventHandler>(
          [this](ICoreWebView2* sender, ICoreWebView2ServerCertificateErrorDetectedEventArgs* args)
          {
            debugLog("add_ServerCertificateErrorDetected");
            wil::com_ptr<ICoreWebView2Certificate> certificate = nullptr;
            if (SUCCEEDED(args->get_ServerCertificate(&certificate))) {
              wil::unique_cotaskmem_string displayName = nullptr;
              std::optional<std::string> url = SUCCEEDED(certificate->get_DisplayName(&displayName)) ? wide_to_utf8(displayName.get()) : std::optional<std::string>{};
              debugLog(displayName.get());
            }
            return S_OK;
          }
        ).Get(), nullptr));
    }*/

    if (userContentController) {
      userContentController->registerEventHandlers();
    }
  }

  void InAppWebView::registerSurfaceEventHandlers()
  {
    if (!webViewCompositionController) {
      return;
    }

    failedLog(webViewCompositionController->add_CursorChanged(
      Callback<ICoreWebView2CursorChangedEventHandler>(
        [this, alive = alive_](ICoreWebView2CompositionController* sender,
          IUnknown* args) -> HRESULT
        {
          if (!*alive) {
            return S_OK;
          }
          HCURSOR cursor;
          if (cursorChangedCallback_ &&
            sender->get_Cursor(&cursor) == S_OK) {
            cursorChangedCallback_(cursor);
          }
          return S_OK;
        })
      .Get(), &cursorChangedToken_));
  }

  std::optional<std::string> InAppWebView::getUrl() const
  {
    wil::unique_cotaskmem_string uri;
    return webView && succeededOrLog(webView->get_Source(&uri)) ? wide_to_utf8(uri.get()) : std::optional<std::string>{};
  }

  std::optional<std::string> InAppWebView::getTitle() const
  {
    wil::unique_cotaskmem_string title;
    return webView && succeededOrLog(webView->get_DocumentTitle(&title)) ? wide_to_utf8(title.get()) : std::optional<std::string>{};
  }

  void InAppWebView::loadUrl(const std::shared_ptr<URLRequest> urlRequest) const
  {
    if (!webView || !urlRequest->url.has_value()) {
      return;
    }

    std::wstring url = utf8_to_wide(urlRequest->url.value());

    wil::com_ptr<ICoreWebView2Environment2> webViewEnv2;
    wil::com_ptr<ICoreWebView2_2> webView2;
    if (SUCCEEDED(webViewEnv->QueryInterface(IID_PPV_ARGS(&webViewEnv2))) && SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView2)))) {
      wil::com_ptr<ICoreWebView2WebResourceRequest> webResourceRequest;
      std::wstring method = urlRequest->method.has_value() ? utf8_to_wide(urlRequest->method.value()) : L"GET";

      wil::com_ptr<IStream> postDataStream = nullptr;
      if (urlRequest->body.has_value()) {
        auto postData = std::string(urlRequest->body->begin(), urlRequest->body->end());
        postDataStream = SHCreateMemStream(
          reinterpret_cast<const BYTE*>(postData.data()), static_cast<UINT>(postData.length()));
      }
      if (succeededOrLog(webViewEnv2->CreateWebResourceRequest(
        url.c_str(),
        method.c_str(),
        postDataStream.get(),
        L"",
        &webResourceRequest
      ))) {
        wil::com_ptr<ICoreWebView2HttpRequestHeaders> requestHeaders;
        if (SUCCEEDED(webResourceRequest->get_Headers(&requestHeaders))) {
          if (method.compare(L"GET") != 0) {
            requestHeaders->SetHeader(L"Flutter-InAppWebView-Request-Method", method.c_str());
          }
          if (urlRequest->headers.has_value()) {
            auto& headers = urlRequest->headers.value();
            for (auto const& [key, val] : headers) {
              requestHeaders->SetHeader(utf8_to_wide(key).c_str(), utf8_to_wide(val).c_str());
            }
          }
        }
        failedLog(webView2->NavigateWithWebResourceRequest(webResourceRequest.get()));
      }
      return;
    }
    failedLog(webView->Navigate(url.c_str()));
  }


  void InAppWebView::loadFile(const std::string& assetFilePath) const
  {
    if (!webView) {
      return;
    }

    WCHAR* buf = new WCHAR[32768];
    GetModuleFileName(NULL, buf, 32768);
    std::filesystem::path exeAbsPath = std::wstring(buf);
    delete[] buf;

    std::filesystem::path flutterAssetPath("data/flutter_assets/" + assetFilePath);
    auto absAssetFilePath = exeAbsPath.parent_path() / flutterAssetPath;

    if (!std::filesystem::exists(absAssetFilePath)) {
      debugLog(absAssetFilePath.native() + L" asset file cannot be found!");
      return;
    }
    failedLog(webView->Navigate(absAssetFilePath.c_str()));
  }

  void InAppWebView::loadData(const std::string& data) const
  {
    if (!webView) {
      return;
    }

    failedLog(webView->NavigateToString(utf8_to_wide(data).c_str()));
  }

  void InAppWebView::reload() const
  {
    if (!webView) {
      return;
    }

    failedLog(webView->Reload());
  }

  void InAppWebView::goBack()
  {
    if (!webView) {
      return;
    }

    failedLog(webView->GoBack());
  }

  bool InAppWebView::canGoBack() const
  {
    BOOL canGoBack_;
    return webView && succeededOrLog(webView->get_CanGoBack(&canGoBack_)) ? canGoBack_ : false;
  }

  void InAppWebView::goForward()
  {
    if (!webView) {
      return;
    }

    failedLog(webView->GoForward());
  }

  bool InAppWebView::canGoForward() const
  {
    BOOL canGoForward_;
    return webView && succeededOrLog(webView->get_CanGoForward(&canGoForward_)) ? canGoForward_ : false;
  }

  void InAppWebView::goBackOrForward(const int64_t& steps)
  {
    getCopyBackForwardList(
      [this, steps](std::unique_ptr<WebHistory> webHistory)
      {
        if (webHistory && webHistory->currentIndex.has_value() && webHistory->list.has_value()) {
          auto currentIndex = webHistory->currentIndex.value();
          auto items = &webHistory->list.value();
          auto nextIndex = currentIndex + steps;
          int64_t size = items->size();
          if (nextIndex >= 0 && nextIndex < size) {
            auto entryId = items->at(nextIndex)->entryId;
            if (entryId.has_value()) {
              failedAndLog(webView->CallDevToolsProtocolMethod(L"Page.navigateToHistoryEntry", utf8_to_wide("{\"entryId\": " + std::to_string(entryId.value()) + "}").c_str(), Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
                [this](HRESULT errorCode, LPCWSTR returnObjectAsJson)
                {
                  failedLog(errorCode);
                  return S_OK;
                }
              ).Get()));
            }
          }
        }
      }
    );
  }

  void InAppWebView::canGoBackOrForward(const int64_t& steps, std::function<void(bool)> completionHandler) const
  {
    getCopyBackForwardList(
      [steps, completionHandler](std::unique_ptr<WebHistory> webHistory)
      {
        auto canGoBackOrForward_ = false;
        if (webHistory && webHistory->currentIndex.has_value() && webHistory->list.has_value()) {
          auto currentIndex = webHistory->currentIndex.value();
          auto items = &webHistory->list.value();
          auto nextIndex = currentIndex + steps;
          int64_t size = items->size();
          canGoBackOrForward_ = nextIndex >= 0 && nextIndex < size;
        }

        if (completionHandler) {
          completionHandler(canGoBackOrForward_);
        }
      }
    );
  }

  void InAppWebView::stopLoading() const
  {
    if (!webView) {
      return;
    }

    failedLog(webView->Stop());
  }

  void InAppWebView::getCopyBackForwardList(const std::function<void(std::unique_ptr<WebHistory>)> completionHandler) const
  {
    if (!webView) {
      if (completionHandler) {
        completionHandler(std::make_unique<WebHistory>(std::nullopt, std::nullopt));
      }
      return;
    }

    failedLog(webView->CallDevToolsProtocolMethod(L"Page.getNavigationHistory", L"{}", Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        if (!completionHandler) {
          return S_OK;
        }

        if (errorCode == S_OK) {
          auto historyJson = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));

          int64_t currentIndex = historyJson.at("currentIndex").is_number_unsigned() ? historyJson.at("currentIndex").get<int64_t>() : 0;
          std::vector<nlohmann::json> entries = historyJson.at("entries").is_array() ? historyJson.at("entries").get<std::vector<nlohmann::json>>() : std::vector<nlohmann::json>{};

          std::vector<std::shared_ptr<WebHistoryItem>> webHistoryItems;
          webHistoryItems.reserve(entries.size());
          int64_t i = 0;
          for (auto const& entry : entries) {
            int64_t offset = i - currentIndex;
            webHistoryItems.push_back(std::make_shared<WebHistoryItem>(
              entry.at("id").is_number_integer() ? entry.at("id").get<int64_t>() : std::optional<int64_t>{},
              i,
              offset,
              entry.at("userTypedURL").is_string() ? entry.at("userTypedURL").get<std::string>() : std::optional<std::string>{},
              entry.at("title").is_string() ? entry.at("title").get<std::string>() : std::optional<std::string>{},
              entry.at("url").is_string() ? entry.at("url").get<std::string>() : std::optional<std::string>{}
            ));
            i++;
          }

          completionHandler(std::make_unique<WebHistory>(currentIndex, webHistoryItems));
        }
        else {
          debugLog(errorCode);
          completionHandler(std::make_unique<WebHistory>(std::nullopt, std::nullopt));
        }

        return S_OK;
      }
    ).Get()));
  }

  void InAppWebView::evaluateJavascript(const std::string& source, const std::shared_ptr<ContentWorld> contentWorld, const std::function<void(std::string)> completionHandler) const
  {
    if (!webView || !userContentController) {
      if (completionHandler) {
        completionHandler("null");
      }
      return;
    }

    userContentController->createContentWorld(contentWorld,
      [=](const int& contextId)
      {
        nlohmann::json parameters = {
          {"expression", source},
          { "returnByValue", true }
        };

        if (contextId >= 0) {
          parameters["contextId"] = contextId;
        }

        auto hr = webView->CallDevToolsProtocolMethod(L"Runtime.evaluate", utf8_to_wide(parameters.dump()).c_str(), Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
          [this, completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
          {
            nlohmann::json result;
            if (succeededOrLog(errorCode)) {
              nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
              result = json["result"].contains("value") ? json["result"]["value"] : nlohmann::json{};
              if (json.contains("exceptionDetails")) {
                nlohmann::json exceptionDetails = json["exceptionDetails"];
                auto errorMessage = exceptionDetails.contains("exception") && exceptionDetails["exception"].contains("value")
                  ? exceptionDetails["exception"]["value"].dump() :
                  (result["value"].is_null() ? exceptionDetails["text"].get<std::string>() : result["value"].dump());
                result = nlohmann::json{};
                debugLog(exceptionDetails.dump());
                if (channelDelegate) {
                  channelDelegate->onConsoleMessage(errorMessage, 3);
                }
              }
            }
            if (completionHandler) {
              completionHandler(result.dump());
            }
            return S_OK;
          }
        ).Get());

        if (failedAndLog(hr) && completionHandler) {
          completionHandler("null");
        }
      });
  }

  void InAppWebView::callAsyncJavaScript(const std::string& functionBody, const std::string& argumentsAsJson, const std::shared_ptr<ContentWorld> contentWorld, const std::function<void(std::string)> completionHandler) const
  {
    if (!webView || !userContentController) {
      if (completionHandler) {
        completionHandler("null");
      }
      return;
    }

    userContentController->createContentWorld(contentWorld,
      [=](const int& contextId)
      {
        std::vector<std::string> functionArgumentNamesList;
        std::vector<std::string> functionArgumentValuesList;

        auto jsonVal = nlohmann::json::parse(argumentsAsJson);
        for (auto const& [key, val] : jsonVal.items()) {
          functionArgumentNamesList.push_back(key);
          functionArgumentValuesList.push_back(val.dump());
        }

        auto source = replace_all_copy(CALL_ASYNC_JAVASCRIPT_WRAPPER_JS, VAR_FUNCTION_ARGUMENT_NAMES, join(functionArgumentNamesList, ", "));
        replace_all(source, VAR_FUNCTION_ARGUMENT_VALUES, join(functionArgumentValuesList, ", "));
        replace_all(source, VAR_FUNCTION_BODY, functionBody);

        nlohmann::json parameters = {
          {"expression", source},
          {"awaitPromise", true},
          { "returnByValue", true }
        };

        if (contextId >= 0) {
          parameters["contextId"] = contextId;
        }

        auto hr = webView->CallDevToolsProtocolMethod(L"Runtime.evaluate", utf8_to_wide(parameters.dump()).c_str(), Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
          [this, completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
          {
            nlohmann::json result = {
              {"value", nlohmann::json{}},
              {"error", nlohmann::json{}}
            };
            if (succeededOrLog(errorCode)) {
              nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
              result["value"] = json["result"].contains("value") ? json["result"]["value"] : nlohmann::json{};
              if (json.contains("exceptionDetails")) {
                nlohmann::json exceptionDetails = json["exceptionDetails"];
                auto errorMessage = exceptionDetails.contains("exception") && exceptionDetails["exception"].contains("value")
                  ? exceptionDetails["exception"]["value"].dump() :
                  (result["value"].is_null() ? exceptionDetails["text"].get<std::string>() : result["value"].dump());
                result["value"] = nlohmann::json{};
                result["error"] = errorMessage;
                debugLog(exceptionDetails.dump());
                if (channelDelegate) {
                  channelDelegate->onConsoleMessage(errorMessage, 3);
                }
              }
            }
            if (completionHandler) {
              completionHandler(result.dump());
            }
            return S_OK;
          }
        ).Get());

        if (failedAndLog(hr) && completionHandler) {
          completionHandler("null");
        }
      });
  }

  void InAppWebView::addUserScript(const std::shared_ptr<UserScript> userScript) const
  {
    if (!userContentController) {
      return;
    }

    userContentController->addUserOnlyScript(userScript);
  }

  void InAppWebView::removeUserScript(const int64_t index, const std::shared_ptr<UserScript> userScript) const
  {
    if (!userContentController) {
      return;
    }

    userContentController->removeUserOnlyScriptAt(index, userScript->injectionTime);
  }

  void InAppWebView::removeUserScriptsByGroupName(const std::string& groupName) const
  {
    if (!userContentController) {
      return;
    }

    userContentController->removeUserOnlyScriptsByGroupName(groupName);
  }

  void InAppWebView::removeAllUserScripts() const
  {
    if (!userContentController) {
      return;
    }

    userContentController->removeAllUserOnlyScripts();
  }

  void InAppWebView::takeScreenshot(const std::optional<std::shared_ptr<ScreenshotConfiguration>> screenshotConfiguration, const std::function<void(const std::optional<std::string>)> completionHandler) const
  {
    if (!webView) {
      if (completionHandler) {
        completionHandler(std::nullopt);
      }
      return;
    }

    nlohmann::json parameters = {};
    if (screenshotConfiguration.has_value()) {
      auto& scp = screenshotConfiguration.value();
      parameters["format"] = to_lowercase_copy(CompressFormatToString(scp->compressFormat));
      if (scp->compressFormat == CompressFormat::jpeg) {
        parameters["quality"] = scp->quality;
      }
      if (scp->rect.has_value()) {
        auto& rect = scp->rect.value();
        parameters["clip"] = {
          {"x", rect->x},
          {"y", rect->y},
          {"width", rect->width},
          {"height", rect->height},
          {"scale", deviceScaleFactor_}
        };
      }
    }

    auto hr = webView->CallDevToolsProtocolMethod(L"Page.captureScreenshot", utf8_to_wide(parameters.dump()).c_str(), Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this, completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        std::optional<std::string> result = std::nullopt;
        if (succeededOrLog(errorCode)) {
          nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
          result = json["data"].get<std::string>();
        }
        if (completionHandler) {
          completionHandler(result);
        }
        return S_OK;
      }
    ).Get());
    if (failedAndLog(hr) && completionHandler) {
      completionHandler(std::nullopt);
    }
  }

  void InAppWebView::setSettings(const std::shared_ptr<InAppWebViewSettings> newSettings, const flutter::EncodableMap& newSettingsMap)
  {
    wil::com_ptr<ICoreWebView2Settings> webView2Settings;
    if (succeededOrLog(webView->get_Settings(&webView2Settings))) {
      if (fl_map_contains_not_null(newSettingsMap, "javaScriptEnabled") && settings->javaScriptEnabled != newSettings->javaScriptEnabled) {
        webView2Settings->put_IsScriptEnabled(newSettings->javaScriptEnabled);
      }

      if (fl_map_contains_not_null(newSettingsMap, "supportZoom") && settings->supportZoom != newSettings->supportZoom) {
        webView2Settings->put_IsZoomControlEnabled(newSettings->supportZoom);
      }

      if (fl_map_contains_not_null(newSettingsMap, "isInspectable") && settings->isInspectable != newSettings->isInspectable) {
        webView2Settings->put_AreDevToolsEnabled(newSettings->isInspectable);
      }

      if (fl_map_contains_not_null(newSettingsMap, "disableContextMenu") && settings->disableContextMenu != newSettings->disableContextMenu) {
        webView2Settings->put_AreDefaultContextMenusEnabled(!newSettings->disableContextMenu);
      }

      // BUG-1105: re-assert the status-bar kill on every settings
      // push, for the same unconditional reason as in prepare() above. Dart may
      // call setSettings at any point in a WebView's life (the popup re-pushes
      // InAppWebViewSettings on theme / zoom changes); keeping the assertion
      // here means the link-preview can never come back through a code path that
      // re-derives settings, and it costs one idempotent COM call.
      webView2Settings->put_IsStatusBarEnabled(FALSE);

      wil::com_ptr<ICoreWebView2Settings2> webView2Settings2;
      if (succeededOrLog(webView2Settings->QueryInterface(IID_PPV_ARGS(&webView2Settings2)))) {
        if (fl_map_contains_not_null(newSettingsMap, "userAgent") && !string_equals(settings->userAgent, newSettings->userAgent)) {
          webView2Settings2->put_UserAgent(utf8_to_wide(newSettings->userAgent).c_str());
        }
      }
    }

    wil::com_ptr<ICoreWebView2Controller2> webViewController2;
    if (succeededOrLog(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController2)))) {
      if (fl_map_contains_not_null(newSettingsMap, "transparentBackground") && settings->transparentBackground != newSettings->transparentBackground) {
        BYTE alpha = newSettings->transparentBackground ? 0 : 255;
        webViewController2->put_DefaultBackgroundColor({ alpha, 255, 255, 255 });
      }
    }

    if (isHeadless && webView &&
        fl_map_contains_not_null(newSettingsMap, "allowBackgroundAudioPlaying") &&
        settings->allowBackgroundAudioPlaying != newSettings->allowBackgroundAudioPlaying) {
      wil::com_ptr<ICoreWebView2_8> webView8;
      if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView8))) && webView8) {
        webView8->put_IsMuted(newSettings->allowBackgroundAudioPlaying ? FALSE : TRUE);
      }
    }

    settings = newSettings;
  }

  flutter::EncodableValue InAppWebView::getSettings() const
  {
    if (!settings || !webView) {
      return make_fl_value();
    }

    return settings->getRealSettings(this);
  }

  void InAppWebView::openDevTools() const
  {
    if (!webView) {
      return;
    }

    failedLog(webView->OpenDevToolsWindow());
  }

  void InAppWebView::callDevToolsProtocolMethod(const std::string& methodName, const std::optional<std::string>& parametersAsJson, const std::function<void(const HRESULT& errorCode, const std::optional<std::string>&)> completionHandler) const
  {
    if (!webView) {
      if (completionHandler) {
        completionHandler(S_OK, std::nullopt);
      }
      return;
    }

    auto hr = webView->CallDevToolsProtocolMethod(
      utf8_to_wide(methodName).c_str(),
      !parametersAsJson.has_value() || parametersAsJson.value().empty() ? L"{}" : utf8_to_wide(parametersAsJson.value()).c_str(),
      Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
        [completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
        {
          failedLog(errorCode);
          if (completionHandler) {
            completionHandler(errorCode, wide_to_utf8(returnObjectAsJson));
          }
          return S_OK;
        }
      ).Get());

    if (failedAndLog(hr) && completionHandler) {
      completionHandler(hr, std::nullopt);
    }
  }

  void InAppWebView::addDevToolsProtocolEventListener(const std::string& eventName)
  {
    if (map_contains(devToolsProtocolEventListener_, eventName)) {
      return;
    }

    wil::com_ptr<ICoreWebView2DevToolsProtocolEventReceiver> eventReceiver;
    if (succeededOrLog(webView->GetDevToolsProtocolEventReceiver(utf8_to_wide(eventName).c_str(), &eventReceiver))) {
      EventRegistrationToken token = {};
      auto hr = eventReceiver->add_DevToolsProtocolEventReceived(
        Callback<ICoreWebView2DevToolsProtocolEventReceivedEventHandler>(
          [this, eventName, alive = alive_](
            ICoreWebView2* sender,
            ICoreWebView2DevToolsProtocolEventReceivedEventArgs* args) -> HRESULT
          {
            if (!*alive) {
              return S_OK;
            }
            if (!channelDelegate) {
              return S_OK;
            }

            wil::unique_cotaskmem_string json;
            failedLog(args->get_ParameterObjectAsJson(&json));
            channelDelegate->onDevToolsProtocolEventReceived(eventName, wide_to_utf8(json.get()));

            return S_OK;
          })
        .Get(), &token);
      if (succeededOrLog(hr)) {
        devToolsProtocolEventListener_.insert({ eventName, std::make_pair(std::move(eventReceiver), token) });
      }
    }
  }

  void InAppWebView::removeDevToolsProtocolEventListener(const std::string& eventName)
  {
    if (map_contains(devToolsProtocolEventListener_, eventName)) {
      auto eventReceiver = devToolsProtocolEventListener_.at(eventName).first;
      auto token = devToolsProtocolEventListener_.at(eventName).second;
      eventReceiver->remove_DevToolsProtocolEventReceived(token);
      devToolsProtocolEventListener_.erase(eventName);
    }
  }


  void InAppWebView::pause()
  {
    isPaused_ = true;
    if (!webView || !webViewController) {
      return;
    }
    wil::com_ptr<ICoreWebView2_3> webView3;
    if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView3))) && succeededOrLog(webViewController->put_IsVisible(false))) {
      failedLog(webView3->TrySuspend(Callback<ICoreWebView2TrySuspendCompletedHandler>(
        [this](HRESULT errorCode, BOOL isSuccessful) -> HRESULT
        {
          failedLog(errorCode);
          return S_OK;
        })
        .Get()));
    }
  }

  void InAppWebView::resume()
  {
    isPaused_ = false;
    if (!webView || !webViewController) {
      return;
    }
    wil::com_ptr<ICoreWebView2_3> webView3;
    if (!SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView3)))) {
      return;
    }
    if (surface_ && !hostWindowVisible_) {
      failedLog(webView3->Resume());
      return;
    }
    if (succeededOrLog(webViewController->put_IsVisible(true))) {
      failedLog(webView3->Resume());
    }
  }


  void InAppWebView::getCertificate(const std::function<void(const std::optional<std::unique_ptr<SslCertificate>>)> completionHandler) const
  {
    auto url = getUrl();
    if (!webView || !url.has_value()) {
      if (completionHandler) {
        completionHandler(std::nullopt);
      }
      return;
    }

    nlohmann::json parameters = {
      {"origin", url.value()}
    };

    auto hr = webView->CallDevToolsProtocolMethod(L"Network.getCertificate", utf8_to_wide(parameters.dump()).c_str(), Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
      [this, completionHandler](HRESULT errorCode, LPCWSTR returnObjectAsJson)
      {
        std::optional<std::unique_ptr<SslCertificate>> result = std::nullopt;
        if (succeededOrLog(errorCode)) {
          nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
          if (json.at("tableNames").is_array()) {
            auto tableNames = json.at("tableNames").get<std::vector<std::string>>();
            if (tableNames.size() > 0) {
              result = std::make_unique<SslCertificate>(tableNames.at(0));
            }
          }
        }
        if (completionHandler) {
          completionHandler(std::move(result));
        }
        return S_OK;
      }
    ).Get());
    if (failedAndLog(hr) && completionHandler) {
      completionHandler(std::nullopt);
    }
  }

  // flutter_view
  void InAppWebView::applyWindowedBounds()
  {
    HWND child = nullptr;
    if (!webViewController || !succeededOrLog(webViewController->get_ParentWindow(&child)) || !child) {
      return;
    }
    // 子窗口坐标 = Flutter 视图客户区物理像素（逻辑 px × DPI），与 Flutter 布局一一对应。
    ::SetWindowPos(child, HWND_TOP, windowedX_, windowedY_, windowedWidth_, windowedHeight_,
      SWP_NOACTIVATE | SWP_SHOWWINDOW);
    RECT bounds{ 0, 0, windowedWidth_, windowedHeight_ };
    failedLog(webViewController->put_Bounds(bounds));
    applyWindowedRegion(child);
  }

  void InAppWebView::applyWindowedRegion(HWND child)
  {
    if (windowedExclusions_.empty()) {
      ::SetWindowRgn(child, nullptr, TRUE);
      return;
    }
    HRGN region = ::CreateRectRgn(0, 0, windowedWidth_, windowedHeight_);
    if (!region) {
      return;
    }
    const double scale = deviceScaleFactor_;
    for (const auto& e : windowedExclusions_) {
      // SetWindowRgn 同时裁掉子窗口的绘制：洞里没有网页像素，透出的是 Flutter 视图下的
      // 黑底，洞外沿任何一个不被 Flutter 不透明像素盖住的像素都会发黑。所以一律向内
      // 取整（左上 ceil、右下 floor），洞只会比 Dart 侧登记的形状小、不会大。
      const int left = static_cast<int>(std::ceil(e[0] * scale));
      const int top = static_cast<int>(std::ceil(e[1] * scale));
      const int right = static_cast<int>(std::floor(e[2] * scale));
      const int bottom = static_cast<int>(std::floor(e[3] * scale));
      // 圆角直径向上取整：角越圆、区域越小，同样不越出形状。
      const int diameter = static_cast<int>(std::ceil(e[4] * scale * 2));
      if (right <= left || bottom <= top) {
        continue;
      }
      // 两个 API 的右 / 下边都不含在内：[left, right) × [top, bottom) 正好落在形状里，
      // 不再补像素。
      HRGN hole = diameter > 0
        ? ::CreateRoundRectRgn(left, top, right, bottom, diameter, diameter)
        : ::CreateRectRgn(left, top, right, bottom);
      if (hole) {
        ::CombineRgn(region, region, hole, RGN_DIFF);
        ::DeleteObject(hole);
      }
    }
    // 成功后区域归系统所有，不再 DeleteObject。
    if (!::SetWindowRgn(child, region, TRUE)) {
      ::DeleteObject(region);
    }
  }

  bool InAppWebView::setWindowedInputExclusions(
    const std::vector<std::array<double, 5>>& exclusions)
  {
    HWND child = nullptr;
    if (surface_ || !webViewController ||
      !succeededOrLog(webViewController->get_ParentWindow(&child)) || !child) {
      return false;
    }
    if (exclusions == windowedExclusions_) {
      return true;
    }
    windowedExclusions_ = exclusions;
    applyWindowedRegion(child);
    return true;
  }

  bool InAppWebView::setWindowedInputEnabled(bool enabled)
  {
    HWND child = nullptr;
    if (surface_ || !webViewController ||
      !succeededOrLog(webViewController->get_ParentWindow(&child)) || !child) {
      return false;
    }
    // 禁用的子窗口不参与命中测试，整棵子树（含 WebView2 浏览器进程建的 HWND）一起跳过。
    ::EnableWindow(child, enabled ? TRUE : FALSE);
    return true;
  }

  void InAppWebView::setSurfaceSize(size_t width, size_t height,
    float capture_scale_factor, float device_scale_factor)
  {
    if (!webViewController) {
      return;
    }

    if (!surface_ && width > 0 && height > 0) {
      // 窗口宿主模式：不设 BoundsMode / RasterizationScale（WebView2 自己按显示器 DPI 栅格化，
      // 这正是硬件 PlayReady 走受保护输出所需的常规窗口路径）。
      // 子窗口按纹理栅格倍率（dpr × 祖先缩放）定物理尺寸；deviceScaleFactor_ 归 setPosition。
      captureScaleFactor_ = device_scale_factor;
      windowedWidth_ = static_cast<int>(width * device_scale_factor);
      windowedHeight_ = static_cast<int>(height * device_scale_factor);
      applyWindowedBounds();
      if (surfaceSizeChangedCallback_) {
        surfaceSizeChangedCallback_(width, height);
      }
      return;
    }

    if (surface_ && width > 0 && height > 0) {
      // 尺寸的倍率是纹理栅格倍率（Dart 侧 = dpr × 祖先缩放，见 surfaceRasterScale），
      // 可以不等于窗口 dpr；deviceScaleFactor_（窗口坐标 / 滚轮还原 / 截图）只归
      // setPosition 管，这里不覆盖，否则 app 界面大小 ≠ 100% 时滚轮倍率跟着偏。
      (void)device_scale_factor;
      captureScaleFactor_ = capture_scale_factor;
      auto scaled_width = width * capture_scale_factor;
      auto scaled_height = height * capture_scale_factor;

      RECT bounds;
      bounds.left = 0;
      bounds.top = 0;
      bounds.right = static_cast<LONG>(scaled_width);
      bounds.bottom = static_cast<LONG>(scaled_height);

      surface_->put_Size({ scaled_width, scaled_height });

      wil::com_ptr<ICoreWebView2Controller3> webViewController3;
      if (SUCCEEDED(webViewController->QueryInterface(IID_PPV_ARGS(&webViewController3)))) {
        webViewController3->put_RasterizationScale(capture_scale_factor);
      }

      if (webViewController->put_Bounds(bounds) != S_OK) {
        std::cerr << "Setting webview bounds failed." << std::endl;
      }

      if (surfaceSizeChangedCallback_) {
        surfaceSizeChangedCallback_(width, height);
      }
    }
  }


  void InAppWebView::setPosition(double x, double y, float scale_factor)
  {
    if (!webViewController || !plugin || !plugin->registrar) {
      return;
    }

    if (!surface_) {
      // 窗口宿主模式：位置相对 Flutter 视图客户区（WS_CHILD），不是屏幕坐标。
      captureScaleFactor_ = scale_factor;
      deviceScaleFactor_ = scale_factor;
      windowedX_ = static_cast<int>(std::lround(x * scale_factor));
      windowedY_ = static_cast<int>(std::lround(y * scale_factor));
      applyWindowedBounds();
      return;
    }

    // Composition source scale belongs to setSurfaceSize. Position reports
    // the device DPR for host alignment and wheel-delta restoration only.
    deviceScaleFactor_ = scale_factor;
    compositionLogicalX_ = x;
    compositionLogicalY_ = y;
    hasCompositionPosition_ = true;
    syncCompositionHostPosition();
  }

  void InAppWebView::syncCompositionHostPosition()
  {
    if (!surface_ || !hasCompositionPosition_ || !webViewController) {
      return;
    }

    // The composition host HWND is a hidden WS_CHILD of the Flutter view
    // (BUG-3871), so its position is in Flutter-view client pixels:
    // global logical offset * window DPR (deviceScaleFactor_, never the texture
    // raster scale). No clamping: a WS_CHILD is clipped by its parent and can
    // not leak onto the desktop, and WebView2 anchors popups (select, context
    // menu, IME candidates, drag/drop) to this HWND, so a WebView scrolled
    // partly out of view must keep its real (possibly negative) origin.
    const int targetX = static_cast<int>(std::lround(compositionLogicalX_ * deviceScaleFactor_));
    const int targetY = static_cast<int>(std::lround(compositionLogicalY_ * deviceScaleFactor_));

    HWND webViewHWnd = nullptr;
    if (succeededOrLog(webViewController->get_ParentWindow(&webViewHWnd)) && webViewHWnd) {
      ::SetWindowPos(webViewHWnd,
        nullptr,
        targetX,
        targetY,
        0, 0,
        SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE);
    }
    webViewController->NotifyParentWindowPositionChanged();
  }

  void InAppWebView::setHostWindowVisible(bool visible)
  {
    if (hostWindowVisible_ == visible) {
      return;
    }
    hostWindowVisible_ = visible;
    if (!surface_ || !webViewController) {
      return;
    }

    // Visibility = host window visible AND not explicitly paused from Dart.
    // Hiding flips document.visibilityState to hidden (same as a minimized
    // Chrome window) and drops the proxy Chrome_WidgetWin_1 out of desktop
    // hit testing.
    if (visible) {
      if (!isPaused_) {
        webViewController->put_IsVisible(TRUE);
        webViewController->NotifyParentWindowPositionChanged();
      }
    }
    else {
      webViewController->put_IsVisible(FALSE);
    }
  }

  void InAppWebView::onHostWindowBoundsChanged()
  {
    // The host HWND is a WS_CHILD, so moving the top-level window moves it
    // too; client-relative position is unchanged. WebView2 only needs to be
    // told its screen position changed (popup / IME placement).
    if (!surface_ || !webViewController || !hostWindowVisible_ || isPaused_) {
      return;
    }
    webViewController->NotifyParentWindowPositionChanged();
  }


  void InAppWebView::setCursorPos(double x, double y)
  {
    if (!webViewCompositionController) {
      return;
    }

    POINT point;
    point.x = static_cast<LONG>(x * captureScaleFactor_);
    point.y = static_cast<LONG>(y * captureScaleFactor_);
    lastCursorPos_ = point;

    // https://docs.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2?view=webview2-1.0.774.44
    webViewCompositionController->SendMouseInput(
      COREWEBVIEW2_MOUSE_EVENT_KIND::COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE,
      virtualKeys_.state(), 0, point);
  }

  void InAppWebView::setPointerUpdate(int32_t pointer,
    InAppWebViewPointerEventKind eventKind, double x,
    double y, double size, double pressure)
  {
    if (!webViewEnv || !webViewCompositionController) {
      return;
    }

    COREWEBVIEW2_POINTER_EVENT_KIND event =
      COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
    UINT32 pointerFlags = POINTER_FLAG_NONE;
    switch (eventKind) {
    case InAppWebViewPointerEventKind::Activate:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_ACTIVATE;
      break;
    case InAppWebViewPointerEventKind::Down:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_DOWN;
      pointerFlags =
        POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
      // BUG-871: the first contact to go down owns "primary" for its lifetime.
      if (primaryTouchPointerId_ == -1) {
        primaryTouchPointerId_ = pointer;
      }
      break;
    case InAppWebViewPointerEventKind::Enter:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_ENTER;
      break;
    case InAppWebViewPointerEventKind::Leave:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_LEAVE;
      break;
    case InAppWebViewPointerEventKind::Up:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_UP;
      pointerFlags = POINTER_FLAG_UP;
      break;
    case InAppWebViewPointerEventKind::Update:
      event = COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
      pointerFlags =
        POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
      break;
    }

    // BUG-871: mark the primary contact so Chromium recognises a pan/scroll
    // manipulation from injected touch (a second finger stays non-primary — two
    // primaries is an invalid pointer frame). Clear the primary on its own up so a
    // later gesture can claim it again; onPointerCancel forwards an up too so a
    // cancelled contact can never strand the primary id.
    if (pointer == primaryTouchPointerId_) {
      pointerFlags |= POINTER_FLAG_PRIMARY;
      if (eventKind == InAppWebViewPointerEventKind::Up) {
        primaryTouchPointerId_ = -1;
      }
    }

    POINT point;
    point.x = static_cast<LONG>(x * captureScaleFactor_);
    point.y = static_cast<LONG>(y * captureScaleFactor_);

    RECT rect;
    rect.left = point.x - 2;
    rect.right = point.x + 2;
    rect.top = point.y - 2;
    rect.bottom = point.y + 2;

    wil::com_ptr<ICoreWebView2Environment3> webViewEnv3;
    if (SUCCEEDED(webViewEnv->QueryInterface(IID_PPV_ARGS(&webViewEnv3)))) {
      wil::com_ptr<ICoreWebView2PointerInfo> pInfo;
      if (SUCCEEDED(webViewEnv3->CreateCoreWebView2PointerInfo(&pInfo))) {
        if (pInfo) {
          pInfo->put_PointerId(pointer);
          pInfo->put_PointerKind(PT_TOUCH);
          pInfo->put_PointerFlags(pointerFlags);
          pInfo->put_TouchFlags(TOUCH_FLAG_NONE);
          pInfo->put_TouchMask(TOUCH_MASK_CONTACTAREA | TOUCH_MASK_PRESSURE);
          pInfo->put_TouchPressure(
            std::clamp((UINT32)(pressure == 0.0 ? 1024 : 1024 * pressure),
              (UINT32)0, (UINT32)1024));
          pInfo->put_PixelLocationRaw(point);
          pInfo->put_TouchContactRaw(rect);
          webViewCompositionController->SendPointerInput(event, pInfo.get());
        }
      }
    }
  }

  void InAppWebView::setPointerButtonState(InAppWebViewPointerButton button, bool is_down)
  {
    if (!webViewCompositionController) {
      return;
    }

    COREWEBVIEW2_MOUSE_EVENT_KIND kind;
    switch (button) {
    case InAppWebViewPointerButton::Primary:
      virtualKeys_.setIsLeftButtonDown(is_down);
      kind = is_down ? COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_DOWN
        : COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_UP;
      break;
    case InAppWebViewPointerButton::Secondary:
      virtualKeys_.setIsRightButtonDown(is_down);
      kind = is_down ? COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_DOWN
        : COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_UP;
      break;
    case InAppWebViewPointerButton::Tertiary:
      virtualKeys_.setIsMiddleButtonDown(is_down);
      kind = is_down ? COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_DOWN
        : COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_UP;
      break;
    default:
      kind = static_cast<COREWEBVIEW2_MOUSE_EVENT_KIND>(0);
    }

    webViewCompositionController->SendMouseInput(kind, virtualKeys_.state(), 0,
      lastCursorPos_);
  }

  void InAppWebView::sendScroll(double delta, bool horizontal,
    COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS extraKeys)
  {
    if (!webViewCompositionController) {
      return;
    }

    // 视频页查词框滚轮比 galgame 覆盖窗「又快又一格一大跳」的根因（2026-09-27）：
    // 这里原先写死 `delta * 6 * dpr`，前提是「Flutter 一档 delta≈20 逻辑像素」。现行
    // Windows 引擎（flutter_window.cc UpdateScrollOffsetMultiplier / WM_MOUSEWHEEL）
    // 一档发的是 `WHEEL_DELTA 的份数 × 行数×100/3` **物理**像素——系统默认 3 行即
    // 100；框架 converter 再除以 devicePixelRatio 交到这里。于是一档到 WebView2 成了
    // 100/dpr × 6 × dpr = 600 = 5 个 WHEEL_DELTA，而 app 外覆盖窗
    // （global_lookup_window.cpp）原样转发系统的 120。同一份 popup.js 收到 5 倍 deltaY，
    // 被它的单步上限（POPUP_WHEEL_MAX_VISUAL_STEP）截成一格 120px 的硬跳。
    //
    // 正确换算是把引擎那条乘法原样逆回去：逻辑像素 × dpr = 物理像素，÷(行数×100/3)
    // = WHEEL_DELTA 份数，× WHEEL_DELTA = 原生滚轮单位。行数与引擎读同一个系统值
    // （SPI_GETWHEELSCROLLLINES），用户改了「一次滚动行数」两边一起变，WebView2 再按
    // 同一个设置把单位换成像素——与原生窗口逐档一致。触控板 pan-zoom 走同一入口：
    // 物理像素 → 份数 → WebView2 还原成同样的像素，1:1。
    // BUG-1065（按 dpr 还原被框架除掉的倍率）仍然成立，体现在 `* dprScale` 上。
    const double dprScale =
      (deviceScaleFactor_ > 0.0f) ? static_cast<double>(deviceScaleFactor_) : 1.0;
    // 引擎只在建窗时读一次行数（FlutterWindow 构造里 UpdateScrollOffsetMultiplier，
    // 之后不响应 WM_SETTINGCHANGE），运行中改「一次滚动行数」引擎仍用旧倍率。这里若每个
    // 事件重读，改设置后两边就失配——所以同样只读一次（进程内首个滚轮事件，Flutter 窗口
    // 早已建好，读到的就是引擎用的那个值）。
    static const UINT linesPerScroll = [] {
      UINT lines = 3;
      if (!SystemParametersInfo(SPI_GETWHEELSCROLLLINES, 0, &lines, 0)) {
        lines = 3;
      }
      return lines;
    }();
    // 与引擎同一公式、同一截断：引擎算 `float(行数) * 100.0 / 3.0` 后以 **int** 传给
    // SendScroll（1 行 = 33 而非 33.3），这里逐位照抄才能逆得严丝合缝。「整页滚动」
    // （WHEEL_PAGESCROLL）与 0 行都不是像素语义，回落系统默认 3 行（=100），绝不除零。
    int engineMultiplier = 100;
    if (linesPerScroll > 0 && linesPerScroll != WHEEL_PAGESCROLL && linesPerScroll <= 100) {
      engineMultiplier = static_cast<int>(
        static_cast<float>(static_cast<float>(linesPerScroll) * 100.0 / 3.0));
      if (engineMultiplier <= 0) {
        engineMultiplier = 100;
      }
    }
    const double wheelUnitsPerLogicalPixel =
      dprScale * static_cast<double>(WHEEL_DELTA) / static_cast<double>(engineMultiplier);

    // BUG-870 根因：static_cast<short>(delta * 6) 向零截断且无跨帧余量累积。精密触控板
    // 慢滑时 Flutter 每帧下发很小的 delta，delta*6 不足 1 时被截成 0 → 根本不发 wheel 给
    // WebView2 → 弹窗「滚不动 / 很难滚」（鼠标一档 delta≈20→120 不受影响，每帧即过整单位）。
    // 这是 popup.js 的 TODO-1387 子像素残差修复够不到的更上游截断点：wheel 还没进 DOM 就没了。
    // 改为按轴累加被截掉的小数余量，小 delta 攒够整数 wheel 单位再发，绝不丢帧。
    const bool pinch =
      (extraKeys & COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL) != 0;
    double& residual = pinch ? pinchResidual_
      : (horizontal ? scrollResidualX_ : scrollResidualY_);
    // 反向滚动时清掉反号亚单位余量，避免触控板下滑残余 -0.4 wheel unit 把随后首格向上鼠标滚轮
    // (+120) 吃成 +119 而干扰页面粗/细滚轮判定。
    if ((delta > 0.0 && residual < 0.0) || (delta < 0.0 && residual > 0.0)) {
      residual = 0.0;
    }
    double scaled = delta * wheelUnitsPerLogicalPixel + residual;
    // 防极快甩动换算后溢出 short（否则环绕成反向跳变）；被夹掉的部分直接丢弃、不进余量。
    if (scaled > 32760.0) { scaled = 32760.0; }
    else if (scaled < -32760.0) { scaled = -32760.0; }
    auto offset = static_cast<short>(scaled);  // toward zero
    residual = scaled - offset;                // 保留 sub-unit 余量到下次调用

    if (offset == 0) {
      // 本帧不足一个 wheel 单位——余量已累加，等下帧凑够再发（永不丢触控板慢滑）。
      return;
    }

    if (horizontal) {
      // 两个滚轮轴的符号约定相反：WM_MOUSEWHEEL 正值 = 向上滚（内容下移），
      // WM_MOUSEHWHEEL 正值 = 向右滚（内容左移；Chromium 的 Win 输入构建器把它取反
      // 成 WebKit 的「正 = 向左」，DOM deltaX 因而为正）。本入口的 delta 是「内容
      // 移动量」（Dart 侧传 -scrollDelta / 触控板 panDelta，两者都是内容跟着走的
      // 方向），纵向正好对上 WHEEL 的约定，横向必须取反才对上 HWHEEL。此前横向原样
      // 下发 → 倾斜滚轮向右滚成向左、触控板两指横滑内容逆着手指走，阅读器横向
      // 翻页随之反向（反馈 794gISjvgV）。
      webViewCompositionController->SendMouseInput(
        COREWEBVIEW2_MOUSE_EVENT_KIND_HORIZONTAL_WHEEL,
        virtualKeys_.state() | extraKeys, static_cast<short>(-offset),
        lastCursorPos_);
    }
    else {
      webViewCompositionController->SendMouseInput(COREWEBVIEW2_MOUSE_EVENT_KIND_WHEEL,
        virtualKeys_.state() | extraKeys, offset,
        lastCursorPos_);
    }
  }

  void InAppWebView::setScrollDelta(double delta_x, double delta_y)
  {
    if (!webViewCompositionController) {
      return;
    }

    // WebView2 合成控制器在同一调用栈内背靠背收到 HORIZONTAL_WHEEL 与 WHEEL 时，
    // 会把后一条纵向 WHEEL 合并成横向 deltaX（deltaY 归零）。双轴同时非零时按主轴优先
    // 单发一轴，避免 native 层任何入口同拍混发双轴。
    if (delta_x != 0.0 && delta_y != 0.0) {
      if (std::abs(delta_y) >= std::abs(delta_x)) {
        sendScroll(delta_y, false);
      }
      else {
        sendScroll(delta_x, true);
      }
      return;
    }

    if (delta_x != 0.0) {
      sendScroll(delta_x, true);
    }
    if (delta_y != 0.0) {
      sendScroll(delta_y, false);
    }
  }

  // BUG-2758：触控板捏合 → 带 Ctrl 的纵向滚轮，与 Chromium 在原生窗口里对
  // DirectManipulation 捏合的合成方式一致（页面按 exp(-deltaY/100) 还原比例）。
  // 换算与普通滚动同一条逻辑像素 → 滚轮单位链路，DOM 收到的 deltaY 1:1。
  void InAppWebView::setPinchDelta(double delta)
  {
    if (!webViewCompositionController || delta == 0.0) {
      return;
    }
    sendScroll(delta, false, COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL);
  }

  bool InAppWebView::createSurface(const HWND parentWindow,
    winrt::com_ptr<ABI::Windows::UI::Composition::ICompositor> compositor)
  {
    if (!webViewCompositionController || !webViewController) {
      return false;
    }

    winrt::com_ptr<ABI::Windows::UI::Composition::IContainerVisual> root;
    if (FAILED(compositor->CreateContainerVisual(root.put()))) {
      return false;
    }
    surface_ = root.try_as<ABI::Windows::UI::Composition::IVisual>();
    assert(surface_);

    // initial size. doesn't matter as we resize the surface anyway.
    surface_->put_Size({ 1280, 720 });
    surface_->put_IsVisible(true);

    winrt::com_ptr<ABI::Windows::UI::Composition::IVisual> webview_visual;
    compositor->CreateContainerVisual(
      reinterpret_cast<ABI::Windows::UI::Composition::IContainerVisual**>(
        webview_visual.put()));

    auto webview_visual2 =
      webview_visual.try_as<ABI::Windows::UI::Composition::IVisual2>();
    if (webview_visual2) {
      webview_visual2->put_RelativeSizeAdjustment({ 1.0f, 1.0f });
    }

    winrt::com_ptr<ABI::Windows::UI::Composition::IVisualCollection> children;
    root->get_Children(children.put());
    children->InsertAtTop(webview_visual.get());
    webViewCompositionController->put_RootVisualTarget(webview_visual2.get());

    if (HWND topWindow = ::GetAncestor(parentWindow, GA_ROOT)) {
      hostWindowVisible_ = hostWindowVisible_ &&
        (::IsWindowVisible(topWindow) != FALSE) &&
        (::IsIconic(topWindow) == FALSE);
    }
    webViewController->put_IsVisible(hostWindowVisible_ && !isPaused_ ? TRUE : FALSE);

    return true;
  }

  namespace {
    // 截断 '#' 之后的 fragment，消除主框架 URL 在注入侧与导航完成侧的规范化差异。
    std::string stripFragment(const std::string& url) {
      const auto hashPos = url.find('#');
      return hashPos == std::string::npos ? url : url.substr(0, hashPos);
    }
  }

  void InAppWebView::rememberMainFrameInjectedOk(const std::string& rawUrl)
  {
    mainFrameInjectedOkUrls_.insert(stripFragment(rawUrl));
  }

  bool InAppWebView::consumeMainFrameInjectedOk(const std::string& rawUrl)
  {
    const auto it = mainFrameInjectedOkUrls_.find(stripFragment(rawUrl));
    if (it == mainFrameInjectedOkUrls_.end()) {
      return false;
    }
    mainFrameInjectedOkUrls_.erase(it);
    return true;
  }

  // Fushi bridge lock — 处理桥脚本拦下的 callHandler('_fushiLockBridge')。
  // 已锁定 / Source 是 srcdoc 或空 / 取随机数失败 → 回 false（保持原令牌）；
  // 否则生成令牌、记下锁定方文档的 Source，并只回给顶层文档的桥闭包。
  void InAppWebView::handleBridgeLockRequest(const std::wstring& source, int64_t callHandlerID)
  {
    std::string token;
    bool granted = false;
    if (!bridgeLockToken_.empty()) {
      fushiBridgeLockWarn("refused _fushiLockBridge: bridge already locked");
    }
    else if (source.empty() || source.rfind(L"about:srcdoc", 0) == 0) {
      fushiBridgeLockWarn("refused _fushiLockBridge from unexpected source: " + wide_to_utf8(source));
    }
    else if (!fushiGenerateBridgeLockToken(&token)) {
      fushiBridgeLockWarn("refused _fushiLockBridge: BCryptGenRandom failed");
    }
    else {
      bridgeLockToken_ = token;
      bridgeLockSource_ = source;
      granted = true;
    }
    // evaluateJavascript 只在顶层文档执行；令牌是 hex，直接作 JS 字符串字面量拼入。
    const std::string reply = granted ? "'" + token + "'" : "false";
    evaluateJavascript("if (window." + JAVASCRIPT_BRIDGE_NAME + " != null && typeof window." + JAVASCRIPT_BRIDGE_NAME + "._fushiLockResult === 'function') { window." + JAVASCRIPT_BRIDGE_NAME + "._fushiLockResult(" + std::to_string(callHandlerID) + ", " + reply + "); }", ContentWorld::page(), nullptr);
  }

  // 锁定后每条消息：令牌必须一致，且发送方文档必须是锁定方（或当前顶层 Source，兼容同文档
  // pushState 改 URL）。about:srcdoc 等子文档 Source 两者都不会相等。
  bool InAppWebView::isBridgeMessageAuthorized(const std::wstring& source, const std::string* token) const
  {
    if (bridgeLockToken_.empty()) {
      return true;
    }
    if (token == nullptr || !fushiTokensEqual(*token, bridgeLockToken_)) {
      return false;
    }
    if (source.empty()) {
      return false;
    }
    if (source == bridgeLockSource_) {
      return true;
    }
    if (webView) {
      wil::unique_cotaskmem_string topSource;
      if (SUCCEEDED(webView->get_Source(&topSource)) && topSource && source == topSource.get()) {
        return true;
      }
    }
    return false;
  }

  void InAppWebView::trackPendingNewWindow(const int64_t windowId)
  {
    // Drop ids the manager no longer holds (window created, or default behaviour ran) so the
    // list only grows with requests that are really still pending.
    if (plugin && plugin->inAppWebViewManager) {
      const auto& pending = plugin->inAppWebViewManager->windowWebViews;
      pendingNewWindowIds_.erase(std::remove_if(pendingNewWindowIds_.begin(), pendingNewWindowIds_.end(),
        [&pending](const int64_t id) { return !map_contains(pending, id); }), pendingNewWindowIds_.end());
    }
    pendingNewWindowIds_.push_back(windowId);
  }

  void InAppWebView::declineNewWindow(const int64_t windowId)
  {
    completePendingNewWindow(windowId);
    pendingNewWindowIds_.erase(std::remove(pendingNewWindowIds_.begin(), pendingNewWindowIds_.end(), windowId),
      pendingNewWindowIds_.end());
  }

  bool InAppWebView::moveFocusIntoWebView()
  {
    if (!webViewController) {
      return false;
    }
    return succeededOrLog(webViewController->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC));
  }

  void InAppWebView::completePendingNewWindow(const int64_t windowId)
  {
    if (!plugin || !plugin->inAppWebViewManager) {
      return;
    }
    auto& pending = plugin->inAppWebViewManager->windowWebViews;
    auto entry = pending.find(windowId);
    if (entry == pending.end()) {
      return;
    }
    entry->second->complete(nullptr);
    pending.erase(entry);
  }

  InAppWebView::~InAppWebView()
  {
    debugLog("dealloc InAppWebView");
    // TODO-931: 先翻存活标志，让任何仍在 Dart 桥途中的 WebResourceRequested deferral 回调走
    // dead 分支（仅 Complete 在途 deferral，不再触碰已析构的 this/channelDelegate/args）。
    *alive_ = false;
    // NewWindowRequested 的 deferral：Dart onCreateWindow 回 true（已处理）却始终没建对应 windowId
    // 的窗口 WebView 时，manager 里的条目与 deferral 会一直挂着。打开方销毁即把仍挂着的请求按
    // 「已处理、无新窗口」完成并删掉（Fushi patch，PATCHES.md）。
    for (const int64_t windowId : pendingNewWindowIds_) {
      completePendingNewWindow(windowId);
    }
    pendingNewWindowIds_.clear();
    // 注销所有 WebView2 事件 handler，阻止析构开始后引擎再投递事件触发已析构对象的回调
    // （TODO-964：与 TODO-931 同一 UAF 模式，把范式推广到全部裸 [this] handler）。
    if (webView) {
      failedLog(webView->remove_WebResourceRequested(webResourceRequestedToken_));
      failedLog(webView->remove_NavigationStarting(navigationStartingToken_));
      failedLog(webView->remove_ContentLoading(contentLoadingToken_));
      failedLog(webView->remove_NavigationCompleted(navigationCompletedToken_));
      failedLog(webView->remove_DocumentTitleChanged(documentTitleChangedToken_));
      failedLog(webView->remove_HistoryChanged(historyChangedToken_));
      failedLog(webView->remove_WebMessageReceived(webMessageReceivedToken_));
      failedLog(webView->remove_NewWindowRequested(newWindowRequestedToken_));
      failedLog(webView->remove_WindowCloseRequested(windowCloseRequestedToken_));
      failedLog(webView->remove_PermissionRequested(permissionRequestedToken_));
      failedLog(webView->remove_ProcessFailed(processFailedToken_));
      // DOMContentLoaded 注册在 ICoreWebView2_2 接口上，需重新 QueryInterface 该接口才能 remove。
      wil::com_ptr<ICoreWebView2_2> webView2;
      if (SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView2)))) {
        failedLog(webView2->remove_DOMContentLoaded(domContentLoadedToken_));
      }
      wil::com_ptr<ICoreWebView2_4> webView4;
      if (downloadStartingToken_.value != 0 && SUCCEEDED(webView->QueryInterface(IID_PPV_ARGS(&webView4)))) {
        failedLog(webView4->remove_DownloadStarting(downloadStartingToken_));
      }
    }
    // DevTools 事件 receiver 注册在各自 receiver 对象上（成员保活），逐个 remove。
    if (fetchRequestPausedEventReceiver_) {
      failedLog(fetchRequestPausedEventReceiver_->remove_DevToolsProtocolEventReceived(fetchRequestPausedToken_));
    }
    if (consoleMessageEventReceiver_) {
      failedLog(consoleMessageEventReceiver_->remove_DevToolsProtocolEventReceived(consoleMessageToken_));
    }
    // CursorChanged 注册在 webViewCompositionController 上。
    if (webViewCompositionController) {
      failedLog(webViewCompositionController->remove_CursorChanged(cursorChangedToken_));
    }
    // 动态注册的 DevTools 协议事件监听器（addDevToolsProtocolEventListener）也捕获 [this]，
    // 析构前从各自 receiver remove，否则迟到回调同样 UAF。
    for (auto& entry : devToolsProtocolEventListener_) {
      if (entry.second.first) {
        failedLog(entry.second.first->remove_DevToolsProtocolEventReceived(entry.second.second));
      }
    }
    devToolsProtocolEventListener_.clear();
    userContentController = nullptr;
    if (webView) {
      failedLog(webView->Stop());
    }
    HWND parentWindow = nullptr;
    // InAppWebViewManager 建的宿主 hwnd（composition 模式恒有 compositionController；窗口宿主模式
    // 没有，由 destroyParentWindowOnClose 标记）随本实例销毁；InAppBrowser / headless 自管窗口。
    if ((webViewCompositionController || destroyParentWindowOnClose) && webViewController &&
        succeededOrLog(webViewController->get_ParentWindow(&parentWindow)) && parentWindow) {
      DestroyWindow(parentWindow);
    }
    if (webViewController) {
      failedLog(webViewController->Close());
    }
    navigationActions_.clear();
    mainFrameInjectedOkUrls_.clear();
    inAppBrowser = nullptr;
    plugin = nullptr;
  }
}
