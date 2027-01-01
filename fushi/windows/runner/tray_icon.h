#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "tray_panel_window.h"

namespace fushi {

// 主窗口被「关闭到托盘」藏起来时挂在它身上的窗口属性。第二实例启动（再点一次桌面
// 图标）靠它判断要不要把隐藏的主窗口重新显示出来——不能只看 IsWindowVisible：
// 冷启动时主窗口在首帧前也是隐藏的，那时提前显示会露出空白窗口。
inline constexpr wchar_t kTrayHiddenWindowProp[] = L"FushiHiddenToTray";

// 主窗口的系统托盘图标（通知区域图标）+ 右键面板。
//
// 面板内容与「关闭时最小化到托盘」开关都由 Dart 经 app.fushi/tray 推过来
// （标签要跟 app 内语言、条目要跟「功能模块」开关走），这里只负责 Win32 侧：
// Shell_NotifyIcon 的增删改、Explorer 重启（TaskbarCreated）后重新挂图标、
// 打开面板（TrayPanelWindow）、把点击结果回调出去。
class TrayIcon {
 public:
  struct Callbacks {
    // 单击 / 键盘选中图标（不打开面板）。
    std::function<void()> on_activate;
    // 选中了某个菜单项，参数是 Dart 给的 id。
    std::function<void(const std::string&)> on_menu_item;
    // 选中了「继续」里的一条，参数是 Dart 给的深链。
    std::function<void(const std::string&)> on_continue;
    // 光标移到图标上 / 面板要打开了：Dart 该刷新「继续」、待复习数与配色。
    std::function<void()> on_refresh;
  };

  TrayIcon(HWND owner, Callbacks callbacks);
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  // 显示 / 移除托盘图标。重复调用幂等。
  void SetVisible(bool visible);
  bool visible() const { return added_; }

  void SetTooltip(const std::wstring& tooltip);
  void SetMenu(std::vector<TrayPanelWindow::Item> items);
  void SetPanelContent(TrayPanelWindow::Content content);

  // 用户换了应用图标（ApplyWindowIcon）后跟着换；nullptr = 回到 exe 内嵌图标。
  // [large] 画在面板顶部。不接管所有权：调用方保证在下一次 SetIcon 之前不销毁它们。
  void SetIcon(HICON icon, HICON large);

  // 托盘气泡（Windows 10/11 上显示为系统通知）。图标不可见时什么也不做。
  void ShowNotification(const std::wstring& title, const std::wstring& body);

  // 主窗口消息过程里先调它：是托盘回调 / TaskbarCreated 就处理并返回结果。
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam);

  // 把主窗口从托盘里带回来：显示、必要时还原、抢前台。
  static void RevealWindow(HWND window);

 private:
  bool Add();
  void Remove();
  void Modify(UINT flags);
  void ShowPanel(int x, int y);
  // 图标的屏幕矩形；Shell 给不出来时用锚点 [x],[y]。
  RECT IconRect(int x, int y) const;
  void RequestRefresh(bool force);
  void FillData(NOTIFYICONDATAW* data, UINT flags) const;
  HICON CurrentIcon() const;

  HWND owner_;
  Callbacks callbacks_;
  TrayPanelWindow panel_;
  ULONGLONG last_refresh_ms_ = 0;
  std::wstring tooltip_ = L"Fushi";
  HICON default_icon_ = nullptr;
  HICON override_icon_ = nullptr;
  UINT taskbar_created_message_ = 0;
  bool want_visible_ = false;
  bool added_ = false;
};

}  // namespace fushi

#endif  // RUNNER_TRAY_ICON_H_
