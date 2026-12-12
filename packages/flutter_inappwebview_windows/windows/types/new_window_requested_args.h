#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_NEW_WINDOW_REQUESTED_ARGS_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_NEW_WINDOW_REQUESTED_ARGS_H_

#include <WebView2.h>
#include <wil/com.h>

namespace flutter_inappwebview_plugin
{
  // A NewWindowRequested event whose deferral waits for the app (Fushi patch,
  // PATCHES.md "NewWindowRequested deferral is always completed"). The entry
  // owns the deferral: it is completed exactly once, either by complete() or,
  // when the entry is dropped still pending (opener WebView destroyed, manager
  // torn down), by the destructor as "handled without a window".
  class NewWindowRequestedArgs
  {
  public:
    wil::com_ptr<ICoreWebView2NewWindowRequestedEventArgs> args;
    wil::com_ptr<ICoreWebView2Deferral> deferral;

    NewWindowRequestedArgs(wil::com_ptr<ICoreWebView2NewWindowRequestedEventArgs> args, wil::com_ptr<ICoreWebView2Deferral> deferral);
    ~NewWindowRequestedArgs();

    // Completes the deferral as handled: with newWindow as the window WebView
    // when the app created one, nullptr to cancel the window. No-op once done.
    void complete(ICoreWebView2* newWindow);
  };
}

#endif //FLUTTER_INAPPWEBVIEW_PLUGIN_NEW_WINDOW_REQUESTED_ARGS_H_
