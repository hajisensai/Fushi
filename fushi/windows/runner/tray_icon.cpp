#include "tray_icon.h"

#include <shellapi.h>
#include <windowsx.h>

#include <utility>

#include "resource.h"

namespace fushi {
namespace {

// 托盘回调消息号。WM_APP 段已用：0x03 / 0x31 / 0x51-0x63 / 0x70-0x71 / 0x235。
constexpr UINT kTrayCallbackMessage = WM_APP + 0x80;
constexpr UINT kTrayIconUid = 1;

// 光标在图标上移动会连发 WM_MOUSEMOVE：这么久之内只刷新一次。
constexpr ULONGLONG kRefreshIntervalMs = 3000;

// 本进程的原生弹出菜单（悬浮球「切换配置」、查词窗右键）默认永远是浅色。uxtheme 的
// SetPreferredAppMode（序号 135，1903 起；1809 上同一序号是
// AllowDarkModeForApp(BOOL)，传 1 语义一致）设成 AllowDark 后，菜单跟随系统
// 「应用模式」深浅色——记事本、资源管理器同一做法。未公开 API，按序号取不到就保持
// 浅色菜单，不影响功能。
void AllowDarkPopupMenus() {
  static bool applied = false;
  if (applied) return;
  applied = true;
  HMODULE uxtheme =
      LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (uxtheme == nullptr) return;
  using SetPreferredAppModeFn = int(WINAPI*)(int);
  using FlushMenuThemesFn = void(WINAPI*)();
  auto set_mode = reinterpret_cast<SetPreferredAppModeFn>(
      GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  auto flush = reinterpret_cast<FlushMenuThemesFn>(
      GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));
  if (set_mode != nullptr) {
    constexpr int kAllowDark = 1;
    set_mode(kAllowDark);
    if (flush != nullptr) flush();
  }
}

void CopyTruncated(wchar_t* dest, size_t capacity, const std::wstring& src) {
  if (capacity == 0) return;
  const size_t n = src.size() < capacity - 1 ? src.size() : capacity - 1;
  wmemcpy(dest, src.c_str(), n);
  dest[n] = L'\0';
}

}  // namespace

TrayIcon::TrayIcon(HWND owner, Callbacks callbacks)
    : owner_(owner),
      callbacks_(std::move(callbacks)),
      panel_(
          [this](const TrayPanelWindow::Item& item) {
            // 在面板点击的同一调用栈里把主窗口带回前台：此刻本进程还握着前台权，
            // 等 Dart 绕一圈再调 SetForegroundWindow 可能已被降级成任务栏闪烁。
            if (item.reveal_window) RevealWindow(owner_);
            if (callbacks_.on_menu_item) callbacks_.on_menu_item(item.id);
          },
          [this](const std::string& link) {
            RevealWindow(owner_);
            if (callbacks_.on_continue) callbacks_.on_continue(link);
          }) {
  default_icon_ = static_cast<HICON>(
      LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                 IMAGE_ICON, GetSystemMetrics(SM_CXSMICON),
                 GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  AllowDarkPopupMenus();
}

TrayIcon::~TrayIcon() {
  panel_.Close();
  Remove();
  if (default_icon_ != nullptr) DestroyIcon(default_icon_);
}

HICON TrayIcon::CurrentIcon() const {
  return override_icon_ != nullptr ? override_icon_ : default_icon_;
}

void TrayIcon::FillData(NOTIFYICONDATAW* data, UINT flags) const {
  ZeroMemory(data, sizeof(*data));
  data->cbSize = sizeof(*data);
  data->hWnd = owner_;
  data->uID = kTrayIconUid;
  data->uFlags = flags;
  data->uCallbackMessage = kTrayCallbackMessage;
  data->hIcon = CurrentIcon();
  CopyTruncated(data->szTip, ARRAYSIZE(data->szTip), tooltip_);
}

bool TrayIcon::Add() {
  if (added_) return true;
  NOTIFYICONDATAW data;
  FillData(&data, NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP);
  if (!Shell_NotifyIconW(NIM_ADD, &data)) return false;
  // v4：回调的 lParam 低字是事件、wParam 是锚点坐标；键盘与鼠标的「选中」统一成
  // NIN_SELECT / NIN_KEYSELECT，右键 / Shift+F10 / 菜单键统一成 WM_CONTEXTMENU。
  data.uVersion = NOTIFYICON_VERSION_4;
  Shell_NotifyIconW(NIM_SETVERSION, &data);
  added_ = true;
  return true;
}

void TrayIcon::Remove() {
  if (!added_) return;
  NOTIFYICONDATAW data;
  FillData(&data, 0);
  Shell_NotifyIconW(NIM_DELETE, &data);
  added_ = false;
}

void TrayIcon::Modify(UINT flags) {
  if (!added_) return;
  NOTIFYICONDATAW data;
  FillData(&data, flags | NIF_SHOWTIP);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::SetVisible(bool visible) {
  want_visible_ = visible;
  if (visible) {
    Add();
  } else {
    Remove();
  }
}

void TrayIcon::SetTooltip(const std::wstring& tooltip) {
  tooltip_ = tooltip.empty() ? L"Fushi" : tooltip;
  Modify(NIF_TIP);
}

void TrayIcon::SetMenu(std::vector<TrayPanelWindow::Item> items) {
  panel_.SetItems(std::move(items));
}

void TrayIcon::SetPanelContent(TrayPanelWindow::Content content) {
  panel_.SetContent(std::move(content));
}

void TrayIcon::SetIcon(HICON icon, HICON large) {
  override_icon_ = icon;
  panel_.SetAppIcon(large != nullptr ? large : icon);
  Modify(NIF_ICON);
}

void TrayIcon::ShowNotification(const std::wstring& title,
                                const std::wstring& body) {
  if (!added_) return;
  NOTIFYICONDATAW data;
  FillData(&data, NIF_INFO);
  CopyTruncated(data.szInfoTitle, ARRAYSIZE(data.szInfoTitle), title);
  CopyTruncated(data.szInfo, ARRAYSIZE(data.szInfo), body);
  data.dwInfoFlags = NIIF_NONE | NIIF_RESPECT_QUIET_TIME;
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::RevealWindow(HWND window) {
  if (window == nullptr) return;
  if (!IsWindowVisible(window)) ShowWindow(window, SW_SHOW);
  if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
}

RECT TrayIcon::IconRect(int x, int y) const {
  NOTIFYICONIDENTIFIER id = {};
  id.cbSize = sizeof(id);
  id.hWnd = owner_;
  id.uID = kTrayIconUid;
  RECT rect = {};
  if (SUCCEEDED(Shell_NotifyIconGetRect(&id, &rect)) && !IsRectEmpty(&rect)) {
    return rect;
  }
  return RECT{x, y, x + 1, y + 1};
}

void TrayIcon::RequestRefresh(bool force) {
  const ULONGLONG now = GetTickCount64();
  if (!force && last_refresh_ms_ != 0 &&
      now - last_refresh_ms_ < kRefreshIntervalMs) {
    return;
  }
  last_refresh_ms_ = now;
  if (callbacks_.on_refresh) callbacks_.on_refresh();
}

void TrayIcon::ShowPanel(int x, int y) {
  // 先用手上这份内容打开，不等 Dart；刷新结果到了面板原地更新。悬停时通常已经
  // 刷新过，打开时就是最新的。
  panel_.Open(IconRect(x, y));
  RequestRefresh(/*force=*/false);
}

std::optional<LRESULT> TrayIcon::HandleMessage(UINT message, WPARAM wparam,
                                               LPARAM lparam) {
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    // Explorer 重启后通知区域是空的，按当前期望重新挂上。不消费：其它监听者
    // （如果有）也需要这条广播。
    added_ = false;
    if (want_visible_) Add();
    return std::nullopt;
  }
  if (message != kTrayCallbackMessage) return std::nullopt;
  switch (LOWORD(lparam)) {
    case NIN_SELECT:
    case NIN_KEYSELECT:
      panel_.Close();
      if (callbacks_.on_activate) callbacks_.on_activate();
      return 0;
    case WM_CONTEXTMENU:
      ShowPanel(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
      return 0;
    case WM_MOUSEMOVE:
      RequestRefresh(/*force=*/false);
      return 0;
    default:
      return 0;
  }
}

}  // namespace fushi
