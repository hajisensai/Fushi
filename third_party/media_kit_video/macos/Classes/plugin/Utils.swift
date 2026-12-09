import FlutterMacOS

public class Utils: NSObject, UtilsProtocol {
  private let registrar: FlutterPluginRegistrar

  init(_ registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
  }

  private var window: NSWindow? {
    registrar.view?.window
  }

  // fushi: 只有「是我们把窗口切进全屏」才在退出时切回。进视频页前窗口本来就在 macOS
  // 全屏（用户自己开的）时，退视频页不能把用户的窗口全屏态一并退掉。
  private var enteredFullscreenByUs = false

  public func enterNativeFullscreen() {
    guard let window = window else {
      return printWarning()
    }

    if !window.styleMask.contains(.fullScreen) {
      enteredFullscreenByUs = true
      window.toggleFullScreen(nil)
    } else {
      enteredFullscreenByUs = false
    }
  }

  public func exitNativeFullscreen() {
    guard let window = window else {
      return printWarning()
    }

    let restore = enteredFullscreenByUs
    enteredFullscreenByUs = false
    if restore && window.styleMask.contains(.fullScreen) {
      window.toggleFullScreen(nil)
    }
  }

  private func printWarning() {
    NSLog("Utils: warning: unable to find the window")
  }
}
