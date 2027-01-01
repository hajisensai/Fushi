#include "tray_panel_window.h"

#include <d2d1helper.h>
#include <dwrite_3.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <utility>

#include "resource.h"

#pragma comment(lib, "oleacc.lib")
#pragma comment(lib, "windowscodecs.lib")

namespace tp = fushi::tray_panel;
using Microsoft::WRL::ComPtr;

namespace fushi {
namespace {

constexpr wchar_t kClassName[] = L"FushiTrayPanelWindow";
// 标题不能是 "Fushi"：main.cpp 按标题 FindWindow 找主窗（单实例转发）。
constexpr wchar_t kTitle[] = L"Fushi Tray Panel";
constexpr UINT_PTR kTimerId = 1;
// 取整到一拍系统时钟（约 64fps）；进度按实际经过时间算。
constexpr UINT kTimerMs = 10;
constexpr double kOpenRiseDip = 8;
constexpr double kPressScale = 0.97;

double NowMs() {
  static const double frequency = [] {
    LARGE_INTEGER f;
    QueryPerformanceFrequency(&f);
    return static_cast<double>(f.QuadPart);
  }();
  LARGE_INTEGER now;
  QueryPerformanceCounter(&now);
  return static_cast<double>(now.QuadPart) * 1000.0 / frequency;
}

double EaseOut(double t) {
  const double u = 1 - std::clamp(t, 0.0, 1.0);
  return 1 - u * u * u;
}

D2D1_COLOR_F ColorOf(uint32_t argb, float opacity = 1.0f) {
  return D2D1::ColorF(((argb >> 16) & 0xFF) / 255.0f,
                      ((argb >> 8) & 0xFF) / 255.0f, (argb & 0xFF) / 255.0f,
                      ((argb >> 24) & 0xFF) / 255.0f * opacity);
}

uint32_t Mix(uint32_t a, uint32_t b, double t) {
  auto channel = [&](int shift) {
    const double x = (a >> shift) & 0xFF;
    const double y = (b >> shift) & 0xFF;
    return static_cast<uint32_t>(std::lround(x + (y - x) * t)) & 0xFF;
  };
  return (channel(24) << 24) | (channel(16) << 16) | (channel(8) << 8) |
         channel(0);
}

D2D1_RECT_F ToF(const tp::Rect& r) {
  return D2D1::RectF(static_cast<float>(r.left), static_cast<float>(r.top),
                     static_cast<float>(r.right),
                     static_cast<float>(r.bottom));
}

tp::Rect FromRect(const RECT& r) {
  return tp::Rect{static_cast<double>(r.left), static_cast<double>(r.top),
                  static_cast<double>(r.right), static_cast<double>(r.bottom)};
}

// app 的图标字体（Dart 侧引用的码位不会被裁剪掉，见 desktop_tray.dart）。
std::wstring IconFontPath() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                          static_cast<DWORD>(path.size()));
  if (length == 0 || length >= path.size()) return std::wstring();
  path.resize(length);
  const size_t separator = path.find_last_of(L"\\/");
  if (separator == std::wstring::npos) return std::wstring();
  path.resize(separator + 1);
  return path +
         L"data\\flutter_assets\\assets\\icon_fonts\\FushiSymbolsRounded.ttf";
}

bool LoadIconFont(IDWriteFactory* factory, IDWriteFontCollection** collection,
                  std::wstring* family_name) {
  const std::wstring path = IconFontPath();
  ComPtr<IDWriteFactory5> factory5;
  ComPtr<IDWriteFontSetBuilder1> builder;
  ComPtr<IDWriteFontFile> file;
  ComPtr<IDWriteFontSet> set;
  ComPtr<IDWriteFontCollection1> fonts;
  ComPtr<IDWriteFontFamily> family;
  ComPtr<IDWriteLocalizedStrings> names;
  UINT32 length = 0;
  if (path.empty() ||
      FAILED(factory->QueryInterface(IID_PPV_ARGS(factory5.GetAddressOf()))) ||
      FAILED(factory5->CreateFontSetBuilder(builder.GetAddressOf())) ||
      FAILED(factory5->CreateFontFileReference(path.c_str(), nullptr,
                                               file.GetAddressOf())) ||
      FAILED(builder->AddFontFile(file.Get())) ||
      FAILED(builder->CreateFontSet(set.GetAddressOf())) ||
      FAILED(factory5->CreateFontCollectionFromFontSet(
          set.Get(), fonts.GetAddressOf())) ||
      fonts->GetFontFamilyCount() == 0 ||
      FAILED(static_cast<IDWriteFontCollection*>(fonts.Get())
                 ->GetFontFamily(0, family.GetAddressOf())) ||
      FAILED(family->GetFamilyNames(names.GetAddressOf())) ||
      FAILED(names->GetStringLength(0, &length))) {
    return false;
  }
  std::wstring name(length + 1, L'\0');
  if (FAILED(names->GetString(0, name.data(), length + 1))) return false;
  name.resize(length);
  *family_name = std::move(name);
  *collection = fonts.Detach();
  return true;
}

const wchar_t* UiLocale() {
  static wchar_t locale[LOCALE_NAME_MAX_LENGTH] = L"";
  if (locale[0] == L'\0' &&
      GetUserDefaultLocaleName(locale, LOCALE_NAME_MAX_LENGTH) == 0) {
    wcscpy_s(locale, L"en-us");
  }
  return locale;
}

}  // namespace

// 读屏接口：一个弹出菜单，每格一个菜单项（MSAA 简单子元素，UIA 自动桥接）。
// 窗口销毁后读屏可能还握着引用：panel_ 置空，之后的调用一律回 CO_E_OBJNOTCONNECTED。
class TrayPanelAccessible : public IAccessible {
 public:
  explicit TrayPanelAccessible(TrayPanelWindow* panel) : panel_(panel) {}
  virtual ~TrayPanelAccessible() = default;
  void Disconnect() { panel_ = nullptr; }

  IFACEMETHODIMP QueryInterface(REFIID iid, void** out) override {
    if (out == nullptr) return E_POINTER;
    if (iid == IID_IUnknown || iid == IID_IDispatch || iid == IID_IAccessible) {
      *out = static_cast<IAccessible*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }
  IFACEMETHODIMP_(ULONG) AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&refs_));
  }
  IFACEMETHODIMP_(ULONG) Release() override {
    const LONG refs = InterlockedDecrement(&refs_);
    if (refs == 0) delete this;
    return static_cast<ULONG>(refs);
  }
  IFACEMETHODIMP GetTypeInfoCount(UINT* count) override {
    if (count != nullptr) *count = 0;
    return S_OK;
  }
  IFACEMETHODIMP GetTypeInfo(UINT, LCID, ITypeInfo**) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP GetIDsOfNames(REFIID, LPOLESTR*, UINT, LCID,
                               DISPID*) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP Invoke(DISPID, REFIID, LCID, WORD, DISPPARAMS*, VARIANT*,
                        EXCEPINFO*, UINT*) override {
    return E_NOTIMPL;
  }

  IFACEMETHODIMP get_accParent(IDispatch** parent) override {
    if (parent == nullptr) return E_POINTER;
    *parent = nullptr;
    if (!Alive()) return CO_E_OBJNOTCONNECTED;
    return AccessibleObjectFromWindow(
        panel_->hwnd_, static_cast<DWORD>(OBJID_WINDOW), IID_IAccessible,
        reinterpret_cast<void**>(parent));
  }
  IFACEMETHODIMP get_accChildCount(long* count) override {
    if (count == nullptr) return E_POINTER;
    *count = Alive() ? Count() : 0;
    return Alive() ? S_OK : CO_E_OBJNOTCONNECTED;
  }
  IFACEMETHODIMP get_accChild(VARIANT child, IDispatch** out) override {
    if (out == nullptr) return E_POINTER;
    *out = nullptr;
    // S_FALSE = 简单元素，没有自己的对象。
    return Index(child) >= -1 ? S_FALSE : E_INVALIDARG;
  }
  IFACEMETHODIMP get_accName(VARIANT child, BSTR* name) override {
    if (name == nullptr) return E_POINTER;
    *name = nullptr;
    const int i = Index(child);
    if (i < -1) return E_INVALIDARG;
    const std::wstring text = i < 0 ? std::wstring(L"Fushi") : panel_->NameFor(i);
    *name = SysAllocString(text.c_str());
    return *name != nullptr ? S_OK : E_OUTOFMEMORY;
  }
  IFACEMETHODIMP get_accValue(VARIANT, BSTR* value) override {
    if (value != nullptr) *value = nullptr;
    return S_FALSE;
  }
  IFACEMETHODIMP get_accDescription(VARIANT, BSTR* text) override {
    if (text != nullptr) *text = nullptr;
    return S_FALSE;
  }
  IFACEMETHODIMP get_accRole(VARIANT child, VARIANT* role) override {
    if (role == nullptr) return E_POINTER;
    VariantInit(role);
    const int i = Index(child);
    if (i < -1) return E_INVALIDARG;
    role->vt = VT_I4;
    role->lVal = i < 0 ? ROLE_SYSTEM_MENUPOPUP : ROLE_SYSTEM_MENUITEM;
    return S_OK;
  }
  IFACEMETHODIMP get_accState(VARIANT child, VARIANT* state) override {
    if (state == nullptr) return E_POINTER;
    VariantInit(state);
    const int i = Index(child);
    if (i < -1) return E_INVALIDARG;
    state->vt = VT_I4;
    state->lVal = STATE_SYSTEM_FOCUSABLE;
    if (i >= 0) {
      if (!panel_->EnabledAt(i)) state->lVal |= STATE_SYSTEM_UNAVAILABLE;
      if (i == panel_->hot_) {
        state->lVal |= STATE_SYSTEM_FOCUSED | STATE_SYSTEM_HOTTRACKED;
      }
    }
    return S_OK;
  }
  IFACEMETHODIMP get_accHelp(VARIANT, BSTR* text) override {
    if (text != nullptr) *text = nullptr;
    return S_FALSE;
  }
  IFACEMETHODIMP get_accHelpTopic(BSTR* file, VARIANT, long* topic) override {
    if (file != nullptr) *file = nullptr;
    if (topic != nullptr) *topic = 0;
    return S_FALSE;
  }
  IFACEMETHODIMP get_accKeyboardShortcut(VARIANT child, BSTR* text) override {
    if (text == nullptr) return E_POINTER;
    *text = nullptr;
    const int i = Index(child);
    if (i < 0) return S_FALSE;
    const TrayPanelWindow::Item* item =
        panel_->ItemFor(panel_->layout_.cells[i]);
    const std::wstring hint =
        item != nullptr ? panel_->HintFor(item->id) : std::wstring();
    if (hint.empty()) return S_FALSE;
    *text = SysAllocString(hint.c_str());
    return S_OK;
  }
  IFACEMETHODIMP get_accFocus(VARIANT* child) override {
    if (child == nullptr) return E_POINTER;
    VariantInit(child);
    if (!Alive()) return CO_E_OBJNOTCONNECTED;
    child->vt = VT_I4;
    child->lVal = panel_->hot_ >= 0 ? panel_->hot_ + 1 : CHILDID_SELF;
    return S_OK;
  }
  IFACEMETHODIMP get_accSelection(VARIANT* child) override {
    return get_accFocus(child);
  }
  IFACEMETHODIMP get_accDefaultAction(VARIANT, BSTR* text) override {
    if (text != nullptr) *text = nullptr;
    return S_FALSE;
  }
  IFACEMETHODIMP accSelect(long flags, VARIANT child) override {
    const int i = Index(child);
    if (i < 0) return E_INVALIDARG;
    if ((flags & SELFLAG_TAKEFOCUS) != 0) panel_->SetHot(i, true);
    return S_OK;
  }
  IFACEMETHODIMP accLocation(long* x, long* y, long* w, long* h,
                             VARIANT child) override {
    if (x == nullptr || y == nullptr || w == nullptr || h == nullptr) {
      return E_POINTER;
    }
    const int i = Index(child);
    if (i < -1) return E_INVALIDARG;
    const tp::Rect r = i < 0 ? tp::Rect{0, 0, tp::kWidth, panel_->layout_.height}
                             : panel_->layout_.cells[i].rect;
    const double s = panel_->scale_;
    *x = std::lround(panel_->origin_.x + r.left * s);
    *y = std::lround(panel_->origin_.y + r.top * s);
    *w = std::lround(r.Width() * s);
    *h = std::lround(r.Height() * s);
    return S_OK;
  }
  IFACEMETHODIMP accNavigate(long, VARIANT, VARIANT* end) override {
    if (end != nullptr) VariantInit(end);
    return S_FALSE;
  }
  IFACEMETHODIMP accHitTest(long x, long y, VARIANT* child) override {
    if (child == nullptr) return E_POINTER;
    VariantInit(child);
    if (!Alive()) return CO_E_OBJNOTCONNECTED;
    const double dx = (x - panel_->origin_.x) / panel_->scale_;
    const double dy = (y - panel_->origin_.y) / panel_->scale_;
    if (dx < 0 || dy < 0 || dx >= tp::kWidth || dy >= panel_->layout_.height) {
      return S_FALSE;
    }
    child->vt = VT_I4;
    child->lVal = tp::HitTest(panel_->layout_, dx, dy) + 1;
    return S_OK;
  }
  IFACEMETHODIMP accDoDefaultAction(VARIANT child) override {
    const int i = Index(child);
    if (i < 0) return E_INVALIDARG;
    // 不在读屏的同步调用里跑动作（它会关窗口）：投递成一次回车。
    panel_->SetHot(i, true);
    PostMessageW(panel_->hwnd_, WM_KEYDOWN, VK_RETURN, 0);
    return S_OK;
  }
  IFACEMETHODIMP put_accName(VARIANT, BSTR) override { return E_NOTIMPL; }
  IFACEMETHODIMP put_accValue(VARIANT, BSTR) override { return E_NOTIMPL; }

 private:
  bool Alive() const { return panel_ != nullptr && panel_->IsOpen(); }
  long Count() const {
    return static_cast<long>(panel_->layout_.cells.size());
  }
  // -1 = 面板自己；-2 = 无效。
  int Index(const VARIANT& child) const {
    if (!Alive() || child.vt != VT_I4 || child.lVal < 0 ||
        child.lVal > Count()) {
      return -2;
    }
    return static_cast<int>(child.lVal) - 1;
  }

  TrayPanelWindow* panel_;
  LONG refs_ = 1;
};

TrayPanelWindow::TrayPanelWindow(OnItem on_item, OnContinue on_continue)
    : on_item_(std::move(on_item)), on_continue_(std::move(on_continue)) {}

TrayPanelWindow::~TrayPanelWindow() {
  Close();
  UnregisterClassW(kClassName, GetModuleHandleW(nullptr));
}

void TrayPanelWindow::SetItems(std::vector<Item> items) {
  items_ = std::move(items);
  if (IsOpen()) {
    Relayout();
    Render();
  }
}

void TrayPanelWindow::SetContent(Content content) {
  content_ = std::move(content);
  covers_.clear();
  if (IsOpen()) {
    Relayout();
    Render();
  }
}

// ── 打开 / 关闭 ─────────────────────────────────────────────────────────────

void TrayPanelWindow::Open(const RECT& icon_rect) {
  if (items_.empty()) return;
  Close();
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = TrayPanelWindow::WndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kClassName;
  RegisterClassExW(&wc);  // 已注册过时失败，无妨。
  if (!EnsureResources()) return;

  icon_rect_ = icon_rect;
  hot_ = -1;
  pressed_ = -1;
  keyboard_focus_ = false;
  tracking_leave_ = false;
  app_icon_bitmap_.Reset();
  previous_foreground_ = GetForegroundWindow();
  // owner = nullptr：主窗口藏在托盘里时面板照样要出得来。
  hwnd_ = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
                          kClassName, kTitle, WS_POPUP, icon_rect.left,
                          icon_rect.top, 1, 1, nullptr, nullptr,
                          GetModuleHandleW(nullptr), this);
  if (hwnd_ == nullptr) return;
  Relayout();
  open_progress_ = content_.style.open_ms > 0 ? 0 : 1;
  // 先推像素再显示，首帧就是完整的面板。
  Render();
  ShowWindow(hwnd_, SW_SHOW);
  // 托盘交互刚给了本进程前台权；拿到前台后，点别处就会失去激活而关闭。
  SetForegroundWindow(hwnd_);
  SetFocus(hwnd_);
  NotifyWinEvent(EVENT_SYSTEM_MENUPOPUPSTART, hwnd_, OBJID_CLIENT,
                 CHILDID_SELF);
  if (open_progress_ < 1) StartTimer();
}

void TrayPanelWindow::Close() {
  if (hwnd_ == nullptr) return;
  HWND hwnd = hwnd_;
  NotifyWinEvent(EVENT_SYSTEM_MENUPOPUPEND, hwnd, OBJID_CLIENT, CHILDID_SELF);
  // 前台还在面板手里就先还回去：直接销毁的话，Windows 会挑本线程的下一个窗口
  // （主窗口）激活，把 Fushi 拽到用户正在用的应用前面。
  const bool foreground = GetForegroundWindow() == hwnd;
  // 先清状态再销毁：还前台 / DestroyWindow 会同步发 WM_ACTIVATE，又走回这里。
  hwnd_ = nullptr;
  timer_running_ = false;
  if (foreground && previous_foreground_ != nullptr &&
      IsWindow(previous_foreground_)) {
    SetForegroundWindow(previous_foreground_);
  }
  previous_foreground_ = nullptr;
  if (accessible_ != nullptr) {
    accessible_->Disconnect();
    accessible_->Release();
    accessible_ = nullptr;
  }
  DestroyWindow(hwnd);
  // 封面与画布不常驻：下次打开重建，几毫秒的事。
  DiscardTarget();
}

// ── 排版 ────────────────────────────────────────────────────────────────────

void TrayPanelWindow::Relayout() {
  // 重排前记住高亮的是谁：内容变了，下标会变。
  tp::Kind hot_kind = tp::Kind::kHeader;
  int hot_index = -1;
  if (hot_ >= 0 && hot_ < static_cast<int>(layout_.cells.size())) {
    hot_kind = layout_.cells[hot_].kind;
    hot_index = layout_.cells[hot_].index;
  }

  const HMONITOR monitor = MonitorFromRect(&icon_rect_, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  GetMonitorInfoW(monitor, &mi);
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  scale_ = dpi > 0 ? dpi / 96.0 : 1.0;
  const tp::Rect work = FromRect(mi.rcWork);
  const tp::Rect icon = FromRect(icon_rect_);
  const double gap = tp::kAnchorGap * scale_;
  const double margin = tp::kScreenMargin * scale_;

  tp::Spec spec;
  spec.headers = 0;
  spec.continues = static_cast<int>(content_.continues.size());
  const double tool_count = static_cast<double>(std::count_if(
      items_.begin(), items_.end(),
      [](const Item& item) { return item.role == Role::kTool; }));
  for (const Item& item : items_) {
    switch (item.role) {
      case Role::kHeader:
        ++spec.headers;
        break;
      case Role::kTool: {
        ++spec.tools;
        const double width =
            (tp::kWidth - 2 * tp::kPadding - tp::kToolGap * (tool_count - 1)) /
                tool_count -
            12;
        if (MeasureWidth(item.label, 12.5f, DWRITE_FONT_WEIGHT_NORMAL) >
            width) {
          spec.tall_tools = true;
        }
        break;
      }
      case Role::kNav:
        ++spec.navs;
        break;
      case Role::kFooter:
        ++spec.footers;
        break;
    }
  }
  spec.max_height = tp::AvailableHeight(work, icon, gap, margin) / scale_;
  layout_ = tp::ComputeLayout(spec);
  motion_.assign(layout_.cells.size(), CellMotion{});

  const tp::Placement p = tp::Place(work, icon, tp::kWidth * scale_,
                                    layout_.height * scale_, gap, margin);
  origin_ = POINT{static_cast<LONG>(std::lround(p.x)),
                  static_cast<LONG>(std::lround(p.y))};

  hot_ = -1;
  pressed_ = -1;
  if (hot_index >= 0) {
    for (size_t i = 0; i < layout_.cells.size(); ++i) {
      if (layout_.cells[i].kind == hot_kind &&
          layout_.cells[i].index == hot_index) {
        hot_ = static_cast<int>(i);
        motion_[i].hover = 1;
      }
    }
  }
}

const TrayPanelWindow::Item* TrayPanelWindow::ItemFor(
    const tp::Cell& cell) const {
  Role role = Role::kHeader;
  switch (cell.kind) {
    case tp::Kind::kHeader:
      role = Role::kHeader;
      break;
    case tp::Kind::kTool:
      role = Role::kTool;
      break;
    case tp::Kind::kNav:
      role = Role::kNav;
      break;
    case tp::Kind::kFooter:
      role = Role::kFooter;
      break;
    case tp::Kind::kContinue:
      return nullptr;
  }
  int index = 0;
  for (const Item& item : items_) {
    if (item.role == role && index++ == cell.index) return &item;
  }
  return nullptr;
}

std::wstring TrayPanelWindow::HintFor(const std::string& id) const {
  for (const auto& [key, hint] : content_.hints) {
    if (key == id) return hint;
  }
  return std::wstring();
}

std::wstring TrayPanelWindow::NameFor(int cell) const {
  const tp::Cell& c = layout_.cells[cell];
  if (c.kind == tp::Kind::kContinue) {
    const ContinueItem& item = content_.continues[c.index];
    return content_.continue_label + L" " + item.title + L", " + item.meta;
  }
  const Item* item = ItemFor(c);
  if (item == nullptr) return std::wstring();
  if (c.kind == tp::Kind::kHeader && !content_.subtitle.empty()) {
    return item->label + L", " + content_.subtitle;
  }
  return item->label;
}

bool TrayPanelWindow::EnabledAt(int cell) const {
  const tp::Cell& c = layout_.cells[cell];
  if (c.kind == tp::Kind::kContinue) return true;
  const Item* item = ItemFor(c);
  return item != nullptr && item->enabled;
}

// ── 绘制 ────────────────────────────────────────────────────────────────────

bool TrayPanelWindow::EnsureResources() {
  if (d2d_ == nullptr &&
      FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,
                               d2d_.GetAddressOf()))) {
    return false;
  }
  if (dwrite_ == nullptr &&
      FAILED(DWriteCreateFactory(
          DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
          reinterpret_cast<IUnknown**>(dwrite_.GetAddressOf())))) {
    return false;
  }
  if (!icon_fonts_tried_) {
    icon_fonts_tried_ = true;
    LoadIconFont(dwrite_.Get(), icon_fonts_.GetAddressOf(), &icon_family_);
  }
  if (wic_ == nullptr) {
    // 失败不致命：没有封面和 app 图标，文字与动作都在。
    CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                     IID_PPV_ARGS(wic_.GetAddressOf()));
  }
  if (target_ == nullptr) {
    const D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_DEFAULT,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                          D2D1_ALPHA_MODE_PREMULTIPLIED),
        96.0f, 96.0f);
    if (FAILED(d2d_->CreateDCRenderTarget(&props, target_.GetAddressOf()))) {
      return false;
    }
    target_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
  }
  return true;
}

void TrayPanelWindow::DiscardTarget() {
  covers_.clear();
  app_icon_bitmap_.Reset();
  target_.Reset();
}

void TrayPanelWindow::Render() {
  if (hwnd_ == nullptr) return;
  const double pad = tp::kShadowPad * scale_;
  const int w = static_cast<int>(std::ceil(tp::kWidth * scale_ + 2 * pad));
  const int h = static_cast<int>(std::ceil(layout_.height * scale_ + 2 * pad));
  // D2DERR_RECREATE_TARGET 时重建一次再画。
  for (int attempt = 0; attempt < 2; ++attempt) {
    if (!EnsureResources()) return;
    HDC screen = GetDC(nullptr);
    HDC memory = CreateCompatibleDC(screen);
    BITMAPINFO bmi = {};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    HBITMAP dib =
        CreateDIBSection(memory, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    HRESULT hr = E_FAIL;
    if (dib != nullptr) {
      HGDIOBJ old = SelectObject(memory, dib);
      const RECT bounds = {0, 0, w, h};
      hr = target_->BindDC(memory, &bounds);
      if (SUCCEEDED(hr)) {
        target_->BeginDraw();
        target_->Clear(D2D1::ColorF(0, 0, 0, 0));
        target_->SetTransform(
            D2D1::Matrix3x2F::Scale(static_cast<float>(scale_),
                                    static_cast<float>(scale_)) *
            D2D1::Matrix3x2F::Translation(static_cast<float>(pad),
                                          static_cast<float>(pad)));
        Draw();
        hr = target_->EndDraw();
      }
      if (SUCCEEDED(hr)) {
        const double t = EaseOut(open_progress_);
        POINT src = {0, 0};
        POINT dst = {
            static_cast<LONG>(std::lround(origin_.x - pad)),
            static_cast<LONG>(std::lround(
                origin_.y - pad + (1 - t) * kOpenRiseDip * scale_))};
        SIZE size = {w, h};
        BLENDFUNCTION blend = {};
        blend.BlendOp = AC_SRC_OVER;
        blend.SourceConstantAlpha = static_cast<BYTE>(std::lround(255 * t));
        blend.AlphaFormat = AC_SRC_ALPHA;
        UpdateLayeredWindow(hwnd_, screen, &dst, &size, memory, &src, 0, &blend,
                            ULW_ALPHA);
      }
      SelectObject(memory, old);
      DeleteObject(dib);
    }
    DeleteDC(memory);
    ReleaseDC(nullptr, screen);
    if (hr != D2DERR_RECREATE_TARGET) return;
    DiscardTarget();
  }
}

void TrayPanelWindow::FillRound(const D2D1_RECT_F& rect, float radius,
                                uint32_t color, float opacity) {
  ComPtr<ID2D1SolidColorBrush> brush;
  if (FAILED(target_->CreateSolidColorBrush(ColorOf(color, opacity),
                                            brush.GetAddressOf()))) {
    return;
  }
  target_->FillRoundedRectangle(D2D1::RoundedRect(rect, radius, radius),
                                brush.Get());
}

void TrayPanelWindow::StrokeRound(const D2D1_RECT_F& rect, float radius,
                                  uint32_t color, float width) {
  ComPtr<ID2D1SolidColorBrush> brush;
  if (FAILED(target_->CreateSolidColorBrush(ColorOf(color),
                                            brush.GetAddressOf()))) {
    return;
  }
  const float half = width / 2;
  target_->DrawRoundedRectangle(
      D2D1::RoundedRect(D2D1::RectF(rect.left + half, rect.top + half,
                                    rect.right - half, rect.bottom - half),
                        radius - half, radius - half),
      brush.Get(), width);
}

float TrayPanelWindow::MeasureWidth(const std::wstring& text, float size,
                                    DWRITE_FONT_WEIGHT weight) {
  ComPtr<IDWriteTextFormat> format;
  ComPtr<IDWriteTextLayout> layout;
  DWRITE_TEXT_METRICS metrics = {};
  if (dwrite_ == nullptr ||
      FAILED(dwrite_->CreateTextFormat(
          L"Segoe UI", nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
          DWRITE_FONT_STRETCH_NORMAL, size, UiLocale(),
          format.GetAddressOf())) ||
      FAILED(dwrite_->CreateTextLayout(text.c_str(),
                                       static_cast<UINT32>(text.size()),
                                       format.Get(), 10000, 100,
                                       layout.GetAddressOf())) ||
      FAILED(layout->GetMetrics(&metrics))) {
    return 0;
  }
  return metrics.width;
}

void TrayPanelWindow::DrawLabel(const std::wstring& text,
                                const D2D1_RECT_F& box, float size,
                                DWRITE_FONT_WEIGHT weight, uint32_t color,
                                DWRITE_TEXT_ALIGNMENT align, int lines,
                                bool shrink) {
  const float width = box.right - box.left;
  const float height = box.bottom - box.top;
  if (text.empty() || width <= 0 || height <= 0) return;
  if (shrink) {
    float natural = 0;
    if (lines == 1) {
      natural = MeasureWidth(text, size, weight);
    } else {
      for (size_t start = 0; start < text.size();) {
        const size_t space = text.find(L' ', start);
        if (space == std::wstring::npos && start == 0) break;  // 没有词界可言
        const size_t end = std::min(space, text.size());
        natural = std::max(
            natural, MeasureWidth(text.substr(start, end - start), size, weight));
        start = end + 1;
      }
    }
    if (natural > width) size *= std::max(0.8f, width / natural);
  }
  ComPtr<IDWriteTextFormat> format;
  ComPtr<IDWriteTextLayout> layout;
  ComPtr<ID2D1SolidColorBrush> brush;
  if (FAILED(dwrite_->CreateTextFormat(
          L"Segoe UI", nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
          DWRITE_FONT_STRETCH_NORMAL, size, UiLocale(),
          format.GetAddressOf()))) {
    return;
  }
  format->SetWordWrapping(lines == 1 ? DWRITE_WORD_WRAPPING_NO_WRAP
                                     : DWRITE_WORD_WRAPPING_WRAP);
  format->SetTextAlignment(align);
  format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  ComPtr<IDWriteInlineObject> ellipsis;
  if (SUCCEEDED(dwrite_->CreateEllipsisTrimmingSign(format.Get(),
                                                    ellipsis.GetAddressOf()))) {
    const DWRITE_TRIMMING trimming = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0,
                                      0};
    format->SetTrimming(&trimming, ellipsis.Get());
  }
  if (FAILED(dwrite_->CreateTextLayout(
          text.c_str(), static_cast<UINT32>(text.size()), format.Get(), width,
          height, layout.GetAddressOf())) ||
      FAILED(target_->CreateSolidColorBrush(ColorOf(color),
                                            brush.GetAddressOf()))) {
    return;
  }
  target_->DrawTextLayout(D2D1::Point2F(box.left, box.top), layout.Get(),
                          brush.Get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
}

void TrayPanelWindow::DrawGlyph(uint32_t codepoint, const D2D1_RECT_F& box,
                                float size, uint32_t color) {
  if (codepoint == 0 || icon_fonts_ == nullptr) return;
  ComPtr<IDWriteTextFormat> format;
  ComPtr<ID2D1SolidColorBrush> brush;
  if (FAILED(dwrite_->CreateTextFormat(
          icon_family_.c_str(), icon_fonts_.Get(), DWRITE_FONT_WEIGHT_NORMAL,
          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"en-us",
          format.GetAddressOf())) ||
      FAILED(target_->CreateSolidColorBrush(ColorOf(color),
                                            brush.GetAddressOf()))) {
    return;
  }
  format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
  format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
  format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  wchar_t text[2] = {};
  UINT32 length = 0;
  if (codepoint > 0xFFFF) {
    const uint32_t v = codepoint - 0x10000;
    text[length++] = static_cast<wchar_t>(0xD800 + (v >> 10));
    text[length++] = static_cast<wchar_t>(0xDC00 + (v & 0x3FF));
  } else {
    text[length++] = static_cast<wchar_t>(codepoint);
  }
  target_->DrawText(text, length, format.Get(), box, brush.Get());
}

ComPtr<ID2D1Bitmap> TrayPanelWindow::BitmapFromSource(IWICBitmapSource* source,
                                                      UINT width, UINT height) {
  ComPtr<ID2D1Bitmap> bitmap;
  UINT sw = 0;
  UINT sh = 0;
  if (source == nullptr || width == 0 || height == 0 ||
      FAILED(source->GetSize(&sw, &sh)) || sw == 0 || sh == 0) {
    return bitmap;
  }
  // 按目标宽高比取中间一块，再用 WIC 一次缩到位。
  const double ratio = static_cast<double>(width) / height;
  const UINT cw = std::max<UINT>(
      1, std::min<UINT>(sw, static_cast<UINT>(std::lround(sh * ratio))));
  const UINT ch = std::max<UINT>(
      1, std::min<UINT>(sh, static_cast<UINT>(std::lround(sw / ratio))));
  const WICRect crop = {static_cast<INT>((sw - cw) / 2),
                        static_cast<INT>((sh - ch) / 2), static_cast<INT>(cw),
                        static_cast<INT>(ch)};
  ComPtr<IWICFormatConverter> converter;
  ComPtr<IWICBitmapClipper> clipper;
  ComPtr<IWICBitmapScaler> scaler;
  if (FAILED(wic_->CreateFormatConverter(converter.GetAddressOf())) ||
      FAILED(converter->Initialize(source, GUID_WICPixelFormat32bppPBGRA,
                                   WICBitmapDitherTypeNone, nullptr, 0.0,
                                   WICBitmapPaletteTypeCustom)) ||
      FAILED(wic_->CreateBitmapClipper(clipper.GetAddressOf())) ||
      FAILED(clipper->Initialize(converter.Get(), &crop)) ||
      FAILED(wic_->CreateBitmapScaler(scaler.GetAddressOf())) ||
      FAILED(scaler->Initialize(clipper.Get(), width, height,
                                WICBitmapInterpolationModeFant))) {
    return bitmap;
  }
  target_->CreateBitmapFromWicBitmap(scaler.Get(), nullptr,
                                     bitmap.GetAddressOf());
  return bitmap;
}

ID2D1Bitmap* TrayPanelWindow::CoverFor(size_t index) {
  covers_.resize(content_.continues.size());
  const std::vector<uint8_t>& png = content_.continues[index].cover;
  if (covers_[index] != nullptr || png.empty() || wic_ == nullptr) {
    return covers_[index].Get();
  }
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  if (FAILED(wic_->CreateStream(stream.GetAddressOf())) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(png.data()),
                                          static_cast<DWORD>(png.size()))) ||
      FAILED(wic_->CreateDecoderFromStream(stream.Get(), nullptr,
                                           WICDecodeMetadataCacheOnLoad,
                                           decoder.GetAddressOf())) ||
      FAILED(decoder->GetFrame(0, frame.GetAddressOf()))) {
    return nullptr;
  }
  covers_[index] = BitmapFromSource(
      frame.Get(), static_cast<UINT>(std::ceil(36 * scale_)),
      static_cast<UINT>(std::ceil(50 * scale_)));
  return covers_[index].Get();
}

ID2D1Bitmap* TrayPanelWindow::AppIconBitmap() {
  if (app_icon_bitmap_ != nullptr || wic_ == nullptr) {
    return app_icon_bitmap_.Get();
  }
  const int px = static_cast<int>(std::ceil(32 * scale_));
  HICON icon = app_icon_;
  HICON loaded = nullptr;
  if (icon == nullptr) {
    loaded = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),
                                           MAKEINTRESOURCEW(IDI_APP_ICON),
                                           IMAGE_ICON, px, px, LR_DEFAULTCOLOR));
    icon = loaded;
  }
  ComPtr<IWICBitmap> source;
  if (icon != nullptr &&
      SUCCEEDED(wic_->CreateBitmapFromHICON(icon, source.GetAddressOf()))) {
    app_icon_bitmap_ = BitmapFromSource(source.Get(), static_cast<UINT>(px),
                                        static_cast<UINT>(px));
  }
  if (loaded != nullptr) DestroyIcon(loaded);
  return app_icon_bitmap_.Get();
}

void TrayPanelWindow::Draw() {
  const Style& style = content_.style;
  const D2D1_RECT_F panel = D2D1::RectF(0, 0, static_cast<float>(tp::kWidth),
                                        static_cast<float>(layout_.height));
  const float radius = static_cast<float>(tp::kRadius);
  if (!style.eink) {
    // 一圈圈叠低透明度圆角矩形近似投影，外圈不超出留好的阴影边。
    constexpr int kSteps = 14;
    for (int i = kSteps; i >= 1; --i) {
      const float spread = static_cast<float>(tp::kShadowPad - 5) * i / kSteps;
      const D2D1_RECT_F ring =
          D2D1::RectF(panel.left - spread, panel.top - spread + 5,
                      panel.right + spread, panel.bottom + spread + 5);
      FillRound(ring, radius + spread, 0xFF000000,
                0.030f * (1.0f - static_cast<float>(i - 1) / kSteps));
    }
  }
  FillRound(panel, radius, style.surface);
  StrokeRound(panel, radius, style.eink ? style.ink : style.line, 1);

  if (layout_.section_label_top >= 0) {
    const float top = static_cast<float>(layout_.section_label_top);
    DrawLabel(content_.continue_label,
              D2D1::RectF(16, top + 8, static_cast<float>(tp::kWidth) - 16,
                          top + static_cast<float>(tp::kSectionLabelHeight) - 2),
              11.5f, DWRITE_FONT_WEIGHT_NORMAL, style.sub,
              DWRITE_TEXT_ALIGNMENT_LEADING);
  }
  if (layout_.divider_y >= 0) {
    const float y = static_cast<float>(layout_.divider_y);
    FillRound(D2D1::RectF(8, y, static_cast<float>(tp::kWidth) - 8, y + 1), 0,
              style.eink ? style.ink : style.line);
  }

  const D2D1_MATRIX_3X2_F base = [&] {
    D2D1_MATRIX_3X2_F m;
    target_->GetTransform(&m);
    return m;
  }();
  for (size_t i = 0; i < layout_.cells.size(); ++i) {
    const tp::Cell& cell = layout_.cells[i];
    const bool pressed = static_cast<int>(i) == pressed_ &&
                         static_cast<int>(i) == hot_;
    if (pressed && !style.eink && style.hover_ms > 0) {
      const float s = static_cast<float>(kPressScale);
      target_->SetTransform(
          D2D1::Matrix3x2F::Scale(
              s, s,
              D2D1::Point2F(static_cast<float>(cell.rect.CenterX()),
                            static_cast<float>(cell.rect.CenterY()))) *
          *D2D1::Matrix3x2F::ReinterpretBaseType(&base));
    }
    DrawCell(cell, motion_[i].hover,
             keyboard_focus_ && static_cast<int>(i) == hot_);
    target_->SetTransform(base);
  }
}

void TrayPanelWindow::DrawCell(const tp::Cell& cell, double hover,
                               bool focused) {
  const Style& style = content_.style;
  const D2D1_RECT_F r = ToF(cell.rect);
  const float radius = static_cast<float>(tp::kItemRadius);
  const bool tool = cell.kind == tp::Kind::kTool;
  if (style.eink) {
    if (tool) StrokeRound(r, radius, style.ink, 1);
    if (hover > 0) StrokeRound(r, radius, style.ink, 2);
  } else {
    if (tool) {
      FillRound(r, radius, Mix(style.tile, style.hover, hover));
    } else if (hover > 0) {
      FillRound(r, radius, style.hover, static_cast<float>(hover));
    }
    if (focused) StrokeRound(r, radius, style.accent, 2);
  }

  if (cell.kind == tp::Kind::kContinue) {
    const ContinueItem& item = content_.continues[cell.index];
    const D2D1_RECT_F cover =
        D2D1::RectF(r.left + 8, r.top + 6, r.left + 44, r.top + 56);
    ID2D1Bitmap* bitmap = CoverFor(static_cast<size_t>(cell.index));
    bool painted = false;
    if (bitmap != nullptr) {
      ComPtr<ID2D1BitmapBrush> brush;
      if (SUCCEEDED(target_->CreateBitmapBrush(bitmap, brush.GetAddressOf()))) {
        const D2D1_SIZE_F size = bitmap->GetSize();
        brush->SetTransform(D2D1::Matrix3x2F::Scale(36 / size.width,
                                                    50 / size.height) *
                            D2D1::Matrix3x2F::Translation(cover.left,
                                                          cover.top));
        target_->FillRoundedRectangle(D2D1::RoundedRect(cover, 5, 5),
                                      brush.Get());
        painted = true;
      }
    }
    if (!painted) {
      FillRound(cover, 5, style.tile);
      if (style.eink) StrokeRound(cover, 5, style.ink, 1);
      DrawGlyph(item.icon, cover, 20, style.sub);
    }
    const float left = cover.right + 11;
    const float right = r.right - 34;
    const bool bar = item.progress >= 0;
    const float top = r.top + (bar ? 7 : 11);
    DrawLabel(item.title, D2D1::RectF(left, top, right, top + 20), 13.5f,
              DWRITE_FONT_WEIGHT_SEMI_BOLD, style.ink,
              DWRITE_TEXT_ALIGNMENT_LEADING, 1, /*shrink=*/false);
    DrawLabel(item.meta, D2D1::RectF(left, top + 20, right, top + 37), 11.5f,
              DWRITE_FONT_WEIGHT_NORMAL, style.sub,
              DWRITE_TEXT_ALIGNMENT_LEADING);
    if (bar) {
      const float y = r.top + 49;
      const float fill =
          (right - left) *
          static_cast<float>(std::clamp(item.progress, 0.0, 1.0));
      FillRound(D2D1::RectF(left, y, right, y + 3), 1.5f, style.line);
      if (fill >= 3) {
        FillRound(D2D1::RectF(left, y, left + fill, y + 3), 1.5f, style.accent);
      }
    }
    DrawGlyph(0xE5CC, D2D1::RectF(r.right - 28, r.top, r.right - 8, r.bottom),
              18, hover > 0.5 ? style.accent : style.sub);
    return;
  }

  const Item* item = ItemFor(cell);
  if (item == nullptr) return;
  const uint32_t ink = item->enabled ? style.ink : style.sub;
  const uint32_t idle = tool ? style.accent : style.sub;
  const uint32_t icon_color =
      item->enabled ? Mix(idle, style.accent, hover) : style.sub;
  switch (cell.kind) {
    case tp::Kind::kHeader: {
      const float cy = (r.top + r.bottom) / 2;
      const D2D1_RECT_F icon =
          D2D1::RectF(r.left + 8, cy - 16, r.left + 40, cy + 16);
      if (ID2D1Bitmap* bitmap = AppIconBitmap()) {
        target_->DrawBitmap(bitmap, icon);
      }
      const float left = icon.right + 10;
      const float right = r.right - 8;
      if (content_.subtitle.empty()) {
        DrawLabel(item->label, D2D1::RectF(left, r.top, right, r.bottom), 14.5f,
                  DWRITE_FONT_WEIGHT_SEMI_BOLD, ink,
                  DWRITE_TEXT_ALIGNMENT_LEADING);
      } else {
        DrawLabel(item->label, D2D1::RectF(left, cy - 19, right, cy + 1), 14.5f,
                  DWRITE_FONT_WEIGHT_SEMI_BOLD, ink,
                  DWRITE_TEXT_ALIGNMENT_LEADING);
        DrawLabel(content_.subtitle, D2D1::RectF(left, cy + 1, right, cy + 18),
                  11.5f, DWRITE_FONT_WEIGHT_NORMAL, style.sub,
                  DWRITE_TEXT_ALIGNMENT_LEADING);
      }
      break;
    }
    case tp::Kind::kTool: {
      DrawGlyph(item->icon, D2D1::RectF(r.left, r.top + 9, r.right, r.top + 33),
                22, icon_color);
      const bool tall = cell.rect.Height() > tp::kToolHeight + 1;
      const float label_bottom = r.top + (tall ? 71 : 55);
      DrawLabel(item->label,
                D2D1::RectF(r.left + 6, r.top + 37, r.right - 6, label_bottom),
                12.5f, DWRITE_FONT_WEIGHT_NORMAL, ink,
                DWRITE_TEXT_ALIGNMENT_CENTER, tall ? 2 : 1);
      DrawLabel(HintFor(item->id),
                D2D1::RectF(r.left + 4, label_bottom, r.right - 4,
                            label_bottom + 15),
                10, DWRITE_FONT_WEIGHT_NORMAL, style.sub,
                DWRITE_TEXT_ALIGNMENT_CENTER);
      break;
    }
    case tp::Kind::kNav:
      DrawGlyph(item->icon, D2D1::RectF(r.left, r.top + 7, r.right, r.top + 31),
                22, icon_color);
      DrawLabel(item->label,
                D2D1::RectF(r.left + 2, r.top + 33, r.right - 2, r.top + 52),
                12, DWRITE_FONT_WEIGHT_NORMAL, ink,
                DWRITE_TEXT_ALIGNMENT_CENTER);
      break;
    case tp::Kind::kFooter: {
      // 第一项靠左、其余靠右，底部一行两头对齐。
      float left = r.left + 8;
      if (cell.index > 0) {
        const float content =
            30 + std::ceil(MeasureWidth(item->label, 13,
                                        DWRITE_FONT_WEIGHT_NORMAL)) + 1;
        left = std::max(left, r.right - 10 - content);
      }
      DrawGlyph(item->icon, D2D1::RectF(left, r.top, left + 22, r.bottom), 20,
                icon_color);
      DrawLabel(item->label,
                D2D1::RectF(left + 30, r.top, r.right - 6, r.bottom), 13,
                DWRITE_FONT_WEIGHT_NORMAL, ink, DWRITE_TEXT_ALIGNMENT_LEADING);
      break;
    }
    case tp::Kind::kContinue:
      break;
  }
}

// ── 交互 ────────────────────────────────────────────────────────────────────

void TrayPanelWindow::StartTimer() {
  if (timer_running_ || hwnd_ == nullptr) return;
  last_tick_ms_ = NowMs();
  timer_running_ = SetTimer(hwnd_, kTimerId, kTimerMs, nullptr) != 0;
}

void TrayPanelWindow::Tick() {
  const double now = NowMs();
  const double elapsed = now - last_tick_ms_;
  last_tick_ms_ = now;
  bool active = false;
  if (open_progress_ < 1) {
    open_progress_ =
        std::min(1.0, open_progress_ + elapsed / std::max(
                                                     1, content_.style.open_ms));
    active = open_progress_ < 1;
  }
  const double step = elapsed / std::max(1, content_.style.hover_ms);
  for (size_t i = 0; i < motion_.size(); ++i) {
    const double goal = static_cast<int>(i) == hot_ ? 1 : 0;
    double& value = motion_[i].hover;
    value = value < goal ? std::min(goal, value + step)
                         : std::max(goal, value - step);
    if (value != goal) active = true;
  }
  if (!active) {
    KillTimer(hwnd_, kTimerId);
    timer_running_ = false;
  }
  Render();
}

void TrayPanelWindow::SetHot(int cell, bool from_keyboard) {
  if (cell == hot_ && from_keyboard == keyboard_focus_) return;
  const bool moved = cell != hot_;
  hot_ = cell;
  keyboard_focus_ = from_keyboard;
  if (moved && cell >= 0) {
    NotifyWinEvent(EVENT_OBJECT_FOCUS, hwnd_, OBJID_CLIENT, cell + 1);
  }
  if (content_.style.hover_ms > 0) {
    StartTimer();
  } else {
    for (size_t i = 0; i < motion_.size(); ++i) {
      motion_[i].hover = static_cast<int>(i) == hot_ ? 1 : 0;
    }
  }
  Render();
}

int TrayPanelWindow::CellAtClient(LPARAM lparam) const {
  const double x = GET_X_LPARAM(lparam) / scale_ - tp::kShadowPad;
  const double y = GET_Y_LPARAM(lparam) / scale_ - tp::kShadowPad;
  return tp::HitTest(layout_, x, y);
}

void TrayPanelWindow::Activate(int cell) {
  if (cell < 0 || cell >= static_cast<int>(layout_.cells.size()) ||
      !EnabledAt(cell)) {
    return;
  }
  const tp::Cell target = layout_.cells[cell];
  // 拷一份：回调可能经 Dart 同步改写内容。回调里会把主窗口带回前台，趁面板还是
  // 前台窗口时做，之后再关；不露主窗口的项由 Close 把前台还给原来的应用。
  if (target.kind == tp::Kind::kContinue) {
    const std::string link = content_.continues[target.index].link;
    if (on_continue_) on_continue_(link);
  } else if (const Item* found = ItemFor(target)) {
    const Item item = *found;
    if (!item.reveal_window) Close();
    if (on_item_) on_item_(item);
  }
  Close();
}

LRESULT TrayPanelWindow::Handle(UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE) Close();
      return 0;
    case WM_TIMER:
      if (wparam == kTimerId) Tick();
      return 0;
    case WM_MOUSEMOVE: {
      if (!tracking_leave_) {
        TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, hwnd_, 0};
        tracking_leave_ = TrackMouseEvent(&track) != FALSE;
      }
      SetHot(CellAtClient(lparam), false);
      return 0;
    }
    case WM_MOUSELEAVE:
      tracking_leave_ = false;
      if (!keyboard_focus_) SetHot(-1, false);
      return 0;
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN: {
      const double x = GET_X_LPARAM(lparam) / scale_ - tp::kShadowPad;
      const double y = GET_Y_LPARAM(lparam) / scale_ - tp::kShadowPad;
      // 阴影边上的点击算点在面板外面。
      if (x < 0 || y < 0 || x >= tp::kWidth || y >= layout_.height) {
        Close();
        return 0;
      }
      pressed_ = CellAtClient(lparam);
      Render();
      return 0;
    }
    case WM_LBUTTONUP:
    case WM_RBUTTONUP: {
      const int pressed = pressed_;
      pressed_ = -1;
      if (pressed >= 0 && pressed == CellAtClient(lparam)) {
        Activate(pressed);
      } else {
        Render();
      }
      return 0;
    }
    case WM_KEYDOWN: {
      const int count = static_cast<int>(layout_.cells.size());
      switch (wparam) {
        case VK_ESCAPE:
          Close();
          return 0;
        case VK_RETURN:
        case VK_SPACE:
          Activate(hot_);
          return 0;
        case VK_DOWN:
          SetHot(tp::MoveFocus(layout_, hot_, 0, 1), true);
          return 0;
        case VK_UP:
          SetHot(tp::MoveFocus(layout_, hot_, 0, -1), true);
          return 0;
        case VK_LEFT:
          SetHot(tp::MoveFocus(layout_, hot_, -1, 0), true);
          return 0;
        case VK_RIGHT:
          SetHot(tp::MoveFocus(layout_, hot_, 1, 0), true);
          return 0;
        case VK_HOME:
          SetHot(0, true);
          return 0;
        case VK_END:
          SetHot(count - 1, true);
          return 0;
        case VK_TAB: {
          const int step = GetKeyState(VK_SHIFT) < 0 ? count - 1 : 1;
          SetHot(hot_ < 0 ? (step == 1 ? 0 : count - 1)
                          : (hot_ + step) % count,
                 true);
          return 0;
        }
      }
      break;
    }
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
      // 锚点已经不可信，像系统菜单一样直接收起。
      Close();
      return 0;
    case WM_GETOBJECT:
      if (static_cast<LONG>(lparam) == OBJID_CLIENT) {
        if (accessible_ == nullptr) accessible_ = new TrayPanelAccessible(this);
        return LresultFromObject(IID_IAccessible, wparam, accessible_);
      }
      break;
  }
  return DefWindowProcW(hwnd_, message, wparam, lparam);
}

LRESULT CALLBACK TrayPanelWindow::WndProc(HWND hwnd, UINT message,
                                          WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* self = reinterpret_cast<TrayPanelWindow*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  // Close 先清 hwnd_ 再销毁：收尾途中的消息不再进 Handle。
  if (self == nullptr || self->hwnd_ != hwnd) {
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  return self->Handle(message, wparam, lparam);
}

}  // namespace fushi
