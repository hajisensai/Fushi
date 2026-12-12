#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_RESOURCE_REQUEST_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_RESOURCE_REQUEST_H_

#include <flutter/standard_method_codec.h>
#include <optional>
#include <WebView2.h>
#include <wil/com.h>

#include "../in_app_webview/main_frame_request_tracker.h"

namespace flutter_inappwebview_plugin
{
  class WebResourceRequest
  {
  public:
    std::optional<std::string> url;
    std::optional<std::string> method;
    std::optional<std::map<std::string, std::string>> headers;
    std::optional<bool> isForMainFrame;
    // std::nullopt where WebView2 gives no way to know (see RequestFrameInfo).
    std::optional<bool> isRedirect;
    std::optional<bool> hasGesture;
    // Fushi (BUG-6139): WebView2's ResourceContext of a WebResourceRequested
    // request ("document", "image", "script", ...; see
    // webResourceContextName). Decoded on the Dart side by
    // WindowsWebResourceRequest.resourceContext. std::nullopt for requests that
    // do not come from WebResourceRequested.
    std::optional<std::string> resourceContext;

    WebResourceRequest(const std::optional<std::string>& url, const std::optional<std::string>& method,
      const std::optional<std::map<std::string, std::string>>& headers, const std::optional<bool>& isForMainFrame);
    WebResourceRequest(const flutter::EncodableMap& map);
    // A WebResourceRequested request. The frame is not on the request object;
    // [mainFrameRequests] (fed by the WebView's NavigationStarting /
    // NavigationCompleted) works it out (BUG-6139: this constructor used to
    // claim every request was the main frame's). Consumes the tracker's entry
    // when the request is the main frame's document, so build it once per event.
    WebResourceRequest(wil::com_ptr<ICoreWebView2WebResourceRequest> webResourceRequest,
      COREWEBVIEW2_WEB_RESOURCE_CONTEXT resourceContext, MainFrameRequestTracker& mainFrameRequests);
    ~WebResourceRequest() = default;

    flutter::EncodableMap toEncodableMap() const;
  };

  // Wire name of a ResourceContext; std::nullopt for COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL
  // (a filter value, never a request's context) and unknown future values.
  std::optional<std::string> webResourceContextName(COREWEBVIEW2_WEB_RESOURCE_CONTEXT resourceContext);

  // Value of the request header [name] (ASCII case-insensitive), if present.
  std::optional<std::string> findRequestHeader(const std::optional<std::map<std::string, std::string>>& headers, const std::string& name);
}

#endif //FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_RESOURCE_REQUEST_H_
