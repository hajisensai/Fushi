#include "new_window_requested_args.h"

#include "../utils/log.h"

namespace flutter_inappwebview_plugin
{
  NewWindowRequestedArgs::NewWindowRequestedArgs(wil::com_ptr<ICoreWebView2NewWindowRequestedEventArgs> args,
    wil::com_ptr<ICoreWebView2Deferral> deferral)
    : args(std::move(args)), deferral(std::move(deferral))
  {}

  NewWindowRequestedArgs::~NewWindowRequestedArgs()
  {
    complete(nullptr);
  }

  void NewWindowRequestedArgs::complete(ICoreWebView2* newWindow)
  {
    if (!deferral) {
      return;
    }
    if (args) {
      if (newWindow) {
        failedLog(args->put_NewWindow(newWindow));
      }
      failedLog(args->put_Handled(TRUE));
    }
    failedLog(deferral->Complete());
    deferral = nullptr;
    args = nullptr;
  }
}
