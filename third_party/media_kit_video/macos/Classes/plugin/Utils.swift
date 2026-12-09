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
  // 窗口已在全屏时的 enter 不改这个标记：换集接管（BUG-2043）时新集页会对「上一集切进
  // 的全屏」再 enter 一次，若在这里清掉，退出时就不再切回，窗口停在全屏里。
  private var enteredFullscreenByUs = false

  public func enterNativeFullscreen() {
    guard let window = window else {
      return printWarning()
    }

    if !window.styleMask.contains(.fullScreen) {
      enteredFullscreenByUs = true
      window.toggleFullScreen(nil)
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
