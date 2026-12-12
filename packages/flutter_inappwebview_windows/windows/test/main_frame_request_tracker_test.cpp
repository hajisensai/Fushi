// MainFrameRequestTracker（BUG-6139）的回归测试：不依赖 WebView2 / COM / gtest，cl 直接编。
// 跑法：在仓库根运行 tool/run_webview_main_frame_request_test.ps1（开发期脚本，不随 app 出货）
//
// 修复前 WebResourceRequest 由 ICoreWebView2WebResourceRequest 构造时无条件
// isForMainFrame = true：子资源、iframe 文档全都自称主框架，浏览模块的逐请求广告拦截
// 把它们全部放行。WebView2 的事件参数分不出主框架与 iframe（ResourceContext 两者都是
// DOCUMENT），只能靠「只有主框架才触发的 NavigationStarting」配对。
#include "in_app_webview/main_frame_request_tracker.h"

#include <cstdio>
#include <optional>
#include <string>

using flutter_inappwebview_plugin::MainFrameRequestTracker;
using flutter_inappwebview_plugin::RequestFrameInfo;

namespace
{
  int g_failures = 0;
  int g_checks = 0;

  void Check(bool ok, const char* what)
  {
    ++g_checks;
    if (!ok) {
      ++g_failures;
      std::printf("FAIL: %s\n", what);
    }
  }

  const std::optional<std::string> kNoHeader = std::nullopt;

  void SubresourcesAreNeverMainFrame()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(1, "https://example.com/page", false, true);
    // Same URL as the pending navigation but not a document (e.g. a prefetch-like
    // image request): still not the main frame's document.
    auto info = tracker.Classify("https://example.com/page", false, kNoHeader);
    Check(!info.isForMainFrame, "non-document request with the navigation's URL is not main frame");
    Check(!info.isRedirect.has_value() && !info.hasGesture.has_value(), "sub-resource redirect / gesture are unknown");
    info = tracker.Classify("https://ads.example.net/ad.js", false, kNoHeader);
    Check(!info.isForMainFrame, "script is not main frame");
    Check(tracker.PendingCount() == 1, "sub-resources do not consume the pending navigation");
  }

  void MainDocumentMatchesPendingNavigation()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(7, "https://example.com/page#section", false, true);
    auto info = tracker.Classify("https://example.com/page", true, kNoHeader);
    Check(info.isForMainFrame, "document answering the main-frame navigation is main frame (fragment ignored)");
    Check(info.isRedirect == std::optional<bool>(false), "main document carries the navigation's redirect flag");
    Check(info.hasGesture == std::optional<bool>(true), "main document carries the navigation's user gesture");
    Check(tracker.PendingCount() == 0, "main document consumes its navigation");

    // A same-URL iframe later in that page is not the main frame.
    info = tracker.Classify("https://example.com/page", true, kNoHeader);
    Check(!info.isForMainFrame, "second document with the same URL is an iframe");
  }

  void IframeDocumentsAreNotMainFrame()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(3, "https://example.com/", false, false);
    auto info = tracker.Classify("https://ads.example.net/frame.html", true, kNoHeader);
    Check(!info.isForMainFrame, "document with no pending main-frame navigation is an iframe");
    Check(tracker.PendingCount() == 1, "iframe document leaves the main navigation pending");
    info = tracker.Classify("https://example.com/", true, kNoHeader);
    Check(info.isForMainFrame, "main document still recognised after an iframe request");
    Check(info.hasGesture == std::optional<bool>(false), "script-initiated navigation has no gesture");
  }

  void RedirectReArmsTheNavigation()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(5, "http://example.com/", false, true);
    Check(tracker.Classify("http://example.com/", true, kNoHeader).isForMainFrame, "first hop is main frame");
    tracker.OnNavigationStarting(5, "https://example.com/", true, true);
    auto info = tracker.Classify("https://example.com/", true, kNoHeader);
    Check(info.isForMainFrame, "redirected hop is main frame");
    Check(info.isRedirect == std::optional<bool>(true), "redirected hop reports isRedirect");
    Check(tracker.PendingCount() == 0, "one entry per navigation id");
  }

  void CompletedNavigationIsForgotten()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(9, "https://example.com/a", false, false);
    tracker.OnNavigationCompleted(9);
    Check(tracker.PendingCount() == 0, "completed navigation dropped");
    Check(!tracker.Classify("https://example.com/a", true, kNoHeader).isForMainFrame,
      "document after the navigation completed is not main frame");
  }

  void SecFetchDestIsAuthoritative()
  {
    MainFrameRequestTracker tracker;
    tracker.OnNavigationStarting(11, "https://example.com/self", false, false);
    // Chromium says nested: not main frame even though the URL matches, and the
    // main navigation stays pending.
    auto info = tracker.Classify("https://example.com/self", true, std::optional<std::string>("IFrame"));
    Check(!info.isForMainFrame, "Sec-Fetch-Dest iframe overrides the URL match");
    Check(tracker.PendingCount() == 1, "nested document does not consume the navigation");
    info = tracker.Classify("https://example.com/self", true, std::optional<std::string>("document"));
    Check(info.isForMainFrame && info.isRedirect.has_value(), "Sec-Fetch-Dest document + match takes the navigation's flags");
    info = tracker.Classify("https://example.com/untracked", true, std::optional<std::string>("document"));
    Check(info.isForMainFrame, "Sec-Fetch-Dest document alone is main frame");
    Check(!info.isRedirect.has_value() && !info.hasGesture.has_value(), "untracked main document flags are unknown");
  }

  void PendingIsBounded()
  {
    MainFrameRequestTracker tracker;
    for (uint64_t id = 0; id < MainFrameRequestTracker::kMaxPending + 4; ++id) {
      tracker.OnNavigationStarting(id, "https://example.com/" + std::to_string(id), false, false);
    }
    Check(tracker.PendingCount() == MainFrameRequestTracker::kMaxPending, "pending navigations are bounded");
    Check(!tracker.Classify("https://example.com/0", true, kNoHeader).isForMainFrame, "oldest pending navigation evicted");
    Check(tracker.Classify("https://example.com/19", true, kNoHeader).isForMainFrame, "newest pending navigation kept");
  }
}

int main()
{
  SubresourcesAreNeverMainFrame();
  MainDocumentMatchesPendingNavigation();
  IframeDocumentsAreNotMainFrame();
  RedirectReArmsTheNavigation();
  CompletedNavigationIsForgotten();
  SecFetchDestIsAuthoritative();
  PendingIsBounded();
  std::printf("main_frame_request_tracker_test: %d checks, %d failures\n", g_checks, g_failures);
  return g_failures == 0 ? 0 : 1;
}
