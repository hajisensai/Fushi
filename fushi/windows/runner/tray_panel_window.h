#ifndef RUNNER_TRAY_PANEL_WINDOW_H_
#define RUNNER_TRAY_PANEL_WINDOW_H_

#include <windows.h>

#include <d2d1.h>
#include <dwrite.h>
#include <oleacc.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "tray_panel_layout.h"

namespace fushi {

class TrayPanelAccessible;

// 托盘图标的右键面板（设计：「继续」+ 查词三件套 + 各库 + 设置 / 退出）。
//
// 自绘的独立顶层窗口，不是 Flutter 画的：主窗口多半正藏在托盘里，没有可画的
// 视图，而且面板要在右键的同一刻出现，不能等 Dart。内容、文案、配色都由 Dart
// 推过来，这里保存最后一份；打开着时内容变了就原地重排。
//
// 像系统菜单一样工作：打开时拿前台与键盘，失去前台 / Esc / 选中一项就关；
// 读屏经 IAccessible 看到的是一个菜单和它的菜单项。
//
// 所有方法都在消息循环线程上调用。
class TrayPanelWindow {
 public:
  enum class Role { kHeader, kTool, kNav, kFooter };

  struct Item {
    std::string id;
    std::wstring label;
    Role role = Role::kFooter;
    // 图标字体（FushiSymbolsRounded）码位，0 = 不画。
    uint32_t icon = 0;
    bool enabled = true;
    // 选中后要先把主窗口带回前台，见 TrayIcon::MenuItem。
    bool reveal_window = false;
  };

  struct ContinueItem {
    // fushi://widget/continue?... 深链，原样还给 Dart。
    std::string link;
    std::wstring title;
    std::wstring meta;
    // 0..1；< 0 = 不知道，不画进度条。
    double progress = -1;
    // 已由 Dart 缩小的 PNG；空 = 没有封面，画 [icon]。
    std::vector<uint8_t> cover;
    uint32_t icon = 0;
  };

  struct Style {
    uint32_t surface = 0xFF1E1B24;
    uint32_t tile = 0xFF2A2632;
    uint32_t hover = 0xFF393344;
    uint32_t ink = 0xFFECE8F2;
    uint32_t sub = 0xFFAAA3B7;
    uint32_t accent = 0xFFCCB8FF;
    uint32_t line = 0xFF48454E;
    // 墨水屏：描边代替底色与投影。
    bool eink = false;
    // 动效时长由 Dart 从 FushiMotion 取；0 = 直接到位。
    int open_ms = 0;
    int hover_ms = 0;
  };

  // Dart 在悬停 / 打开时刷新的那一半内容。
  struct Content {
    std::wstring subtitle;
    std::wstring continue_label;
    std::vector<ContinueItem> continues;
    // 菜单项 id → 快捷键文字。
    std::vector<std::pair<std::string, std::wstring>> hints;
    Style style;
  };

  using OnItem = std::function<void(const Item&)>;
  using OnContinue = std::function<void(const std::string& link)>;

  TrayPanelWindow(OnItem on_item, OnContinue on_continue);
  ~TrayPanelWindow();

  TrayPanelWindow(const TrayPanelWindow&) = delete;
  TrayPanelWindow& operator=(const TrayPanelWindow&) = delete;

  void SetItems(std::vector<Item> items);
  void SetContent(Content content);
  // 不接管所有权，只在 Open 时读一次像素。nullptr = exe 内嵌图标。
  void SetAppIcon(HICON icon) { app_icon_ = icon; }

  // [icon_rect]：托盘图标的屏幕矩形（物理像素）。
  void Open(const RECT& icon_rect);
  void Close();
  bool IsOpen() const { return hwnd_ != nullptr; }

 private:
  friend class TrayPanelAccessible;

  struct CellMotion {
    double hover = 0;
  };

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam);
  LRESULT Handle(UINT message, WPARAM wparam, LPARAM lparam);

  bool EnsureResources();
  void DiscardTarget();
  void Relayout();
  void Render();
  void Draw();
  void DrawCell(const tray_panel::Cell& cell, double hover, bool focused);
  void DrawGlyph(uint32_t codepoint, const D2D1_RECT_F& box, float size,
                 uint32_t color);
  // 单行，放不下先缩字号再省略号；[lines] = 2 时允许折行（最长的词放不下才缩）。
  // [shrink] = false：只省略，不缩（同一列里的标题字号要一致）。
  void DrawLabel(const std::wstring& text, const D2D1_RECT_F& box, float size,
                 DWRITE_FONT_WEIGHT weight, uint32_t color,
                 DWRITE_TEXT_ALIGNMENT align, int lines = 1,
                 bool shrink = true);
  float MeasureWidth(const std::wstring& text, float size,
                     DWRITE_FONT_WEIGHT weight);
  void FillRound(const D2D1_RECT_F& rect, float radius, uint32_t color,
                 float opacity = 1.0f);
  void StrokeRound(const D2D1_RECT_F& rect, float radius, uint32_t color,
                   float width);
  Microsoft::WRL::ComPtr<ID2D1Bitmap> BitmapFromSource(
      IWICBitmapSource* source, UINT width, UINT height);
  ID2D1Bitmap* CoverFor(size_t index);
  ID2D1Bitmap* AppIconBitmap();

  const Item* ItemFor(const tray_panel::Cell& cell) const;
  std::wstring HintFor(const std::string& id) const;
  std::wstring NameFor(int cell) const;
  bool EnabledAt(int cell) const;
  int CellAtClient(LPARAM lparam) const;
  void SetHot(int cell, bool from_keyboard);
  void Activate(int cell);
  void StartTimer();
  void Tick();

  OnItem on_item_;
  OnContinue on_continue_;
  std::vector<Item> items_;
  Content content_;
  HICON app_icon_ = nullptr;

  HWND hwnd_ = nullptr;
  HWND previous_foreground_ = nullptr;
  TrayPanelAccessible* accessible_ = nullptr;
  RECT icon_rect_ = {};
  double scale_ = 1;
  tray_panel::Layout layout_;
  std::vector<CellMotion> motion_;
  // 面板本体左上角，屏幕物理像素。
  POINT origin_ = {};
  int hot_ = -1;
  int pressed_ = -1;
  bool keyboard_focus_ = false;
  bool tracking_leave_ = false;
  bool timer_running_ = false;
  double open_progress_ = 1;
  double last_tick_ms_ = 0;

  Microsoft::WRL::ComPtr<ID2D1Factory> d2d_;
  Microsoft::WRL::ComPtr<ID2D1DCRenderTarget> target_;
  Microsoft::WRL::ComPtr<IDWriteFactory> dwrite_;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> icon_fonts_;
  std::wstring icon_family_;
  bool icon_fonts_tried_ = false;
  Microsoft::WRL::ComPtr<IWICImagingFactory> wic_;
  std::vector<Microsoft::WRL::ComPtr<ID2D1Bitmap>> covers_;
  Microsoft::WRL::ComPtr<ID2D1Bitmap> app_icon_bitmap_;
};

}  // namespace fushi

#endif  // RUNNER_TRAY_PANEL_WINDOW_H_
