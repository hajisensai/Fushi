#include "../utils/flutter.h"
#include "../utils/log.h"
#include "web_resource_request.h"

namespace flutter_inappwebview_plugin
{
  WebResourceRequest::WebResourceRequest(const std::optional<std::string>& url, const std::optional<std::string>& method,
    const std::optional<std::map<std::string, std::string>>& headers, const std::optional<bool>& isForMainFrame)
    : url(url), method(method), headers(headers), isForMainFrame(isForMainFrame)
  {}

  WebResourceRequest::WebResourceRequest(const flutter::EncodableMap& map)
    : url(get_optional_fl_map_value<std::string>(map, "url")),
    method(get_optional_fl_map_value<std::string>(map, "method")),
    headers(get_optional_fl_map_value<std::map<std::string, std::string>>(map, "headers")),
    isForMainFrame(get_optional_fl_map_value<bool>(map, "isForMainFrame")),
    isRedirect(get_optional_fl_map_value<bool>(map, "isRedirect")),
    hasGesture(get_optional_fl_map_value<bool>(map, "hasGesture")),
    resourceContext(get_optional_fl_map_value<std::string>(map, "resourceContext"))
  {}

  WebResourceRequest::WebResourceRequest(wil::com_ptr<ICoreWebView2WebResourceRequest> webResourceRequest,
    COREWEBVIEW2_WEB_RESOURCE_CONTEXT context, MainFrameRequestTracker& mainFrameRequests)
    : resourceContext(webResourceContextName(context))
  {
    wil::unique_cotaskmem_string uri;
    url = SUCCEEDED(webResourceRequest->get_Uri(&uri)) ? wide_to_utf8(uri.get()) : std::optional<std::string>{};

    wil::unique_cotaskmem_string methodStr;
    method = SUCCEEDED(webResourceRequest->get_Method(&methodStr)) ? wide_to_utf8(methodStr.get()) : std::optional<std::string>{};

    // Get the headers
    wil::com_ptr<ICoreWebView2HttpRequestHeaders> requestHeaders;
    if (SUCCEEDED(webResourceRequest->get_Headers(&requestHeaders))) {
      std::map<std::string, std::string> headersMap;
      wil::com_ptr<ICoreWebView2HttpHeadersCollectionIterator> iterator;
      if (SUCCEEDED(requestHeaders->GetIterator(&iterator))) {
        BOOL hasCurrent = FALSE;
        iterator->get_HasCurrentHeader(&hasCurrent);
        while (hasCurrent) {
          wil::unique_cotaskmem_string name, value;
          iterator->GetCurrentHeader(&name, &value);
          headersMap.emplace(wide_to_utf8(name.get()), wide_to_utf8(value.get()));
          iterator->MoveNext(&hasCurrent);
        }
        if (!headersMap.empty()) {
          headers = headersMap;
        }
      }
    }

    // BUG-6139: the request object does not say which frame it is for; this used
    // to be a hard-coded `isForMainFrame = true` for every request.
    const auto frameInfo = mainFrameRequests.Classify(url.value_or(""),
      context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT, findRequestHeader(headers, "Sec-Fetch-Dest"));
    isForMainFrame = frameInfo.isForMainFrame;
    isRedirect = frameInfo.isRedirect;
    hasGesture = frameInfo.hasGesture;
  }

  flutter::EncodableMap WebResourceRequest::toEncodableMap() const
  {
    return flutter::EncodableMap{
      {"url", make_fl_value(url)},
      {"method", make_fl_value(method)},
      {"headers", make_fl_value(headers)},
      {"isForMainFrame", make_fl_value(isForMainFrame)},
      {"isRedirect", make_fl_value(isRedirect)},
      {"hasGesture", make_fl_value(hasGesture)},
      {"resourceContext", make_fl_value(resourceContext)}
    };
  }

  std::optional<std::string> webResourceContextName(COREWEBVIEW2_WEB_RESOURCE_CONTEXT resourceContext)
  {
    // Names are the wire contract with WindowsWebResourceContext (Dart).
    switch (resourceContext) {
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT:
      return "document";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_STYLESHEET:
      return "stylesheet";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE:
      return "image";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_MEDIA:
      return "media";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FONT:
      return "font";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_SCRIPT:
      return "script";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_XML_HTTP_REQUEST:
      return "xmlHttpRequest";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FETCH:
      return "fetch";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_TEXT_TRACK:
      return "textTrack";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_EVENT_SOURCE:
      return "eventSource";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_WEBSOCKET:
      return "websocket";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_MANIFEST:
      return "manifest";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_SIGNED_EXCHANGE:
      return "signedExchange";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_PING:
      return "ping";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_CSP_VIOLATION_REPORT:
      return "cspViolationReport";
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_OTHER:
      return "other";
    default:
      return std::nullopt;
    }
  }

  std::optional<std::string> findRequestHeader(const std::optional<std::map<std::string, std::string>>& headers, const std::string& name)
  {
    if (!headers.has_value()) {
      return std::nullopt;
    }
    const auto wanted = AsciiLower(name);
    for (const auto& [key, value] : headers.value()) {
      if (AsciiLower(key) == wanted) {
        return value;
      }
    }
    return std::nullopt;
  }
}
