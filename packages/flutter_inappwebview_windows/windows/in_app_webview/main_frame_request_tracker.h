#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_MAIN_FRAME_REQUEST_TRACKER_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_MAIN_FRAME_REQUEST_TRACKER_H_

// BUG-6139: decides which WebResourceRequested request is the main frame's document.
//
// WebView2 does not say which frame a WebResourceRequested request belongs to:
// the event args only carry ResourceContext (DOCUMENT for the main frame *and*
// every iframe document) and, from ICoreWebView2WebResourceRequestedEventArgs2
// (SDK 1.0.2365.46), RequestedSourceKind (DOCUMENT = "main page including
// dedicated workers and iframes"). Neither separates the main frame from an
// iframe. What does: CoreWebView2.NavigationStarting is raised for main-frame
// navigations only (iframes raise FrameNavigationStarting), always before the
// navigation's network request. So a DOCUMENT request is the main frame's
// document exactly when it answers a main-frame navigation that is still in
// flight; each NavigationStarting (including the one raised per redirect)
// accounts for one such request.
//
// A `Sec-Fetch-Dest` request header, when WebView2 exposes one, is Chromium's
// own answer ("document" = top-level, "iframe" / "frame" / "embed" / "object" =
// nested) and takes precedence.
//
// Header-only and free of WebView2 / COM types so it can be unit tested with a
// plain `cl` build (windows/test/main_frame_request_tracker_test.cpp, run by
// tool/run_webview_main_frame_request_test.ps1).

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace flutter_inappwebview_plugin
{
  // What WebResourceRequested can truthfully report about a request's frame.
  // Optional fields are std::nullopt when WebView2 gives no way to know them.
  struct RequestFrameInfo
  {
    bool isForMainFrame = false;
    // Only known for the main frame's document: the NavigationStarting it answers
    // says whether it is a redirect and whether a user gesture started it.
    // Sub-resources and iframe documents: unknown.
    std::optional<bool> isRedirect;
    std::optional<bool> hasGesture;
  };

  // Strips the fragment: NavigationStarting reports the URI with its `#...`,
  // the network request never carries one.
  inline std::string MainFrameUrlKey(const std::string& url)
  {
    const auto hash = url.find('#');
    return hash == std::string::npos ? url : url.substr(0, hash);
  }

  inline std::string AsciiLower(std::string value)
  {
    std::transform(value.begin(), value.end(), value.begin(),
      [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return value;
  }

  class MainFrameRequestTracker
  {
  public:
    // Bound on navigations awaiting their document request; a navigation that
    // never issues one (same-document, cancelled before the request, served
    // from the back/forward cache) is normally dropped on NavigationCompleted.
    static constexpr std::size_t kMaxPending = 16;

    // CoreWebView2.NavigationStarting (main frame only). A redirect raises it
    // again with the same navigation id and the new URI: the entry is re-armed
    // for the redirected request.
    void OnNavigationStarting(uint64_t navigationId, const std::string& url, bool isRedirect, bool isUserInitiated)
    {
      Erase(navigationId);
      if (pending_.size() >= kMaxPending) {
        pending_.erase(pending_.begin());
      }
      pending_.push_back(Pending{ navigationId, MainFrameUrlKey(url), isRedirect, isUserInitiated });
    }

    // CoreWebView2.NavigationCompleted: the navigation will issue no more requests.
    void OnNavigationCompleted(uint64_t navigationId)
    {
      Erase(navigationId);
    }

    // Classifies one WebResourceRequested request.
    // [isDocument]: ResourceContext == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT.
    // [secFetchDest]: the request's Sec-Fetch-Dest header, if it carries one.
    RequestFrameInfo Classify(const std::string& url, bool isDocument, const std::optional<std::string>& secFetchDest)
    {
      if (!isDocument) {
        // Images, scripts, XHR... are never the main frame's document.
        return RequestFrameInfo{};
      }
      if (secFetchDest.has_value() && AsciiLower(*secFetchDest) != "document") {
        // Chromium says this is a nested document (iframe / frame / embed / object).
        return RequestFrameInfo{};
      }
      const auto key = MainFrameUrlKey(url);
      for (auto it = pending_.begin(); it != pending_.end(); ++it) {
        if (it->url == key) {
          RequestFrameInfo info{ true, it->isRedirect, it->isUserInitiated };
          // One NavigationStarting accounts for one document request: a later
          // iframe that loads the same URL is not the main frame.
          pending_.erase(it);
          return info;
        }
      }
      if (secFetchDest.has_value()) {
        // "document" without a tracked navigation (e.g. the WebView was created
        // mid-navigation): the header alone is authoritative.
        return RequestFrameInfo{ true, std::nullopt, std::nullopt };
      }
      // A document with no main-frame navigation waiting for it: an iframe.
      return RequestFrameInfo{};
    }

    std::size_t PendingCount() const { return pending_.size(); }

  private:
    struct Pending
    {
      uint64_t navigationId;
      std::string url;
      bool isRedirect;
      bool isUserInitiated;
    };

    void Erase(uint64_t navigationId)
    {
      pending_.erase(std::remove_if(pending_.begin(), pending_.end(),
        [navigationId](const Pending& p) { return p.navigationId == navigationId; }), pending_.end());
    }

    std::vector<Pending> pending_;
  };
}

#endif //FLUTTER_INAPPWEBVIEW_PLUGIN_MAIN_FRAME_REQUEST_TRACKER_H_
