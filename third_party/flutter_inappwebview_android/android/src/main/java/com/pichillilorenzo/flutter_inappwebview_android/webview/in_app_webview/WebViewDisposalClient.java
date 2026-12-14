package com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview;

import android.os.Build;
import android.view.ViewGroup;
import android.view.ViewParent;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import androidx.annotation.RequiresApi;

/**
 * Owns the terminal callbacks of exactly one WebView (BUG-6127).
 * All callbacks and disposal run on the view's UI thread. The Dart channel
 * cannot handle renderer loss once teardown has started.
 */
final class WebViewDisposalClient extends WebViewClient {
  private static final String BLANK = "about:blank";
  private enum Phase { ACTIVE, RELEASING, WAITING, FINISHED }
  private Phase phase = Phase.ACTIVE;
  private boolean rendererGone;

  boolean begin(WebView view) {
    if (phase != Phase.ACTIVE) return false;
    phase = Phase.RELEASING;
    if (!rendererGone) view.setWebViewClient(this);
    return true;
  }

  void afterRelease(WebView view) {
    if (phase != Phase.RELEASING) return;
    phase = Phase.WAITING;
    if (rendererGone) {
      finish(view);
    } else {
      view.loadUrl(BLANK);
    }
  }

  // Both live clients notify this owner too. A live renderer loss must
  // still reach Dart, but disposal cannot wait for that dead process to
  // navigate. A callback already queued on the old client belongs here
  // once release has begun.
  boolean rendererExited(WebView view) {
    rendererGone = true;
    if (phase == Phase.ACTIVE) return false;
    finish(view);
    return true;
  }

  @RequiresApi(api = Build.VERSION_CODES.O)
  @Override
  public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
    return rendererExited(view);
  }

  @Override
  public void onPageFinished(WebView view, String url) {
    if (BLANK.equals(url)) finish(view);
  }

  private void finish(WebView view) {
    if (phase != Phase.WAITING) return;
    phase = Phase.FINISHED;
    ViewParent parent = view.getParent();
    if (parent instanceof ViewGroup) ((ViewGroup) parent).removeView(view);
    view.destroy();
  }
}
