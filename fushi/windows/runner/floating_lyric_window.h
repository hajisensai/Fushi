#ifndef RUNNER_FLOATING_LYRIC_WINDOW_H_
#define RUNNER_FLOATING_LYRIC_WINDOW_H_

#include <windows.h>

#include <d2d1.h>
#include <dwrite.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "caption_idle_reveal.h"
#include "hook_toolbar_window.h"
#include "lyric_continuation_indent.h"

// A standalone always-on-top "QQ Music style" desktop lyric strip.
//
// This is a self-owned Win32 layered top-level window — NOT a Flutter view and
// NOT a child of the main Fushi window. It mirrors the Android
// FloatingLyricService: the Dart side feeds it text / style / playback state
// over the floating_lyric MethodChannel, and it reports control taps (previous
// / play-pause / next / close) and word-lookup taps back through callbacks.
//
// Rendering uses Direct2D + DirectWrite so a tap can be hit-tested to an exact
// character index (same contract as Android's getCharIndexAt), which is sent
// back as a `lookupText` event for the in-app dictionary popup to resolve.
//
// Click-through contract (the core of TODO-038): the strip must NOT block apps
// when the mouse is outside its bounds, yet its words must be tappable on the
// very first click after the cursor enters the bar. The window is therefore
// mouse-interactive from creation and uses WS_EX_NOACTIVATE to avoid stealing
// keyboard focus; outside the strip rectangle Windows naturally hit-tests the
// app underneath.
//
// All methods must be called on the thread that owns the message loop (the
// runner's main thread); the channel handler in flutter_window.cpp guarantees
// this because MethodChannel callbacks run on the platform thread.
class FloatingLyricWindow {
 public:
  // Reports a tap on a character at |char_index| within the full |text|.
  using LookupCallback =
      std::function<void(const std::string& text, int char_index)>;
  // |word_rect| is the tapped character's rectangle in SCREEN LOGICAL px
  // (already un-scaled by DPI) — the lookup card anchors to the word the user
  // actually pointed at instead of to the mouse cursor.
  using ContextLookupCallback = std::function<void(
      const std::string& context_id, const std::string& text, int char_index,
      const D2D1_RECT_F& word_rect)>;
  // Reports a tap on one of the control buttons. |action| is one of
  // "previousCue", "playPause", "nextCue", "close" (the "lock" button is
  // handled internally and surfaced through LockCallback instead).
  using ControlCallback = std::function<void(const std::string& action)>;
  // Reports the new locked state after the user toggles the lock button, so the
  // Dart side can persist it and refresh any in-app mirror of the strip state.
  using LockCallback = std::function<void(bool locked)>;
  // BUG-951 — native vetoed pass-through (the escape-hatch toolbar window could
  // not be created, so turning the body click-through would strand the user).
  // Dart must hear about it or its own flag stays stuck on "enabled" and the
  // user's next press on the button does nothing visible.
  using PassThroughCallback = std::function<void(bool enabled)>;
  using BoundsCallback =
      std::function<void(int left, int top, int width, int height)>;
  // HWND 生命周期终点（WM_NCDESTROY）。Dart 侧的可见性镜像靠这条事件**被动**
  // 复位；没有它，消费端只能每行台词往 native 打一次 IsShowing() 轮询问「窗口
  // 还在吗」——那是拿往返去模拟一个 native 本来就知道的事实。
  using DestroyedCallback = std::function<void()>;

  // 一段振假名（ruby）：|ruby| 画在 text 的 [start, start + length) 上方。
  //
  // start / length 与 |text| 同为 UTF-16 code unit 下标，也就是 CharIndexAt()
  // 回传给 Dart 的那个坐标系 —— 三者共用一套下标，注音不需要任何偏移映射表，
  // 点字查词的 index 契约一个字都不用改。
  struct RubySpan {
    int start = 0;
    int length = 0;
    std::wstring ruby;
  };

  struct Style {
    double font_size = 20.0;
    std::wstring font_family;
    std::wstring font_path;
    double letter_spacing = 0.0;
    double line_height = 1.0;
    bool bold = true;
    int text_alignment = 0;  // 0 = center, 1 = leading.
    // BUG-1890: 0 = vertically centred (legacy behaviour), 1 = top (NEAR).
    // Orthogonal to text_alignment: horizontal and vertical are two axes,
    // never folded into one tri-state.
    int vertical_alignment = 0;
    uint32_t text_color = 0xFFFFFFFF;
    uint32_t bg_color = 0xCC000000;
    uint32_t outline_color = 0xE0000000;
    double outline_width = 1.6;
    double text_padding = 20.0;
    uint32_t button_text_color = 0xFFFFFFFF;
    uint32_t button_bg_color = 0x33000000;
    uint32_t highlight_color = 0x80FFD54F;
    uint32_t active_color = 0xFFFFD54F;
    // M3E floating toolbar palette resolved from the app theme on the Dart side
    // (galgame hook overlay only). toolbar_bg_color alpha 0 = field absent ->
    // the pass-through toolbar keeps the legacy look built from the four colours
    // above. See hook_toolbar::Style::surface_color.
    uint32_t toolbar_bg_color = 0;
    uint32_t toolbar_icon_color = 0;
    uint32_t toolbar_hover_color = 0;
    uint32_t toolbar_active_bg_color = 0;
    uint32_t toolbar_active_icon_color = 0;
    // 工具条悬停提示气泡（alpha 0 = 系统样式）。
    uint32_t toolbar_tooltip_bg_color = 0;
    uint32_t toolbar_tooltip_text_color = 0;
    // TODO-708 P2: 窗宽/窗高仍用 0 = 平台原生默认（720dip 起始宽 + 可拖拽）：0 宽窗
    // 不是合法用户取值，拿它当哨兵没有歧义。
    //
    // 圆角**不能**这么做：0 是合法取值（直角），偏好里 min 就是 0。原实现让绘制点
    // 读到 0 就回退 14dp，于是用户把圆角拖到 0 什么都不会发生，而且看不出为什么。
    // 这里直接把历史默认写成默认值，绘制点不再有哨兵分支——0 就是 0。
    // 数值与 floating_lyric_window.cpp 的 kCornerRadiusDip 由 static_assert 钉死同源。
    double corner_radius = 14.0;
    double window_width = 0.0;
    double window_height = 0.0;
    // 多行上下文（有声书悬浮字幕）：当前句的字色。alpha 0 = 字段缺省，当前句沿用
    // text_color（老 payload 逐像素不变）。
    uint32_t current_line_color = 0;
    // 多行上下文：非当前句相对 text_color 的不透明度（0..1）。历史固定 0.55。
    double context_line_opacity = 0.55;
    // 用户「竖排」偏好：只在 hook 台词模式（有声书悬浮字幕 / galgame 台词浮窗）
    // 生效——字从上往下、行从右往左，溢出改为横向滚动。false = 老行为逐像素不变。
    bool vertical_text = false;
    // 续行缩进（拍板台 OX0GaMWn7M-ask1）：同一段里自动折出来的第二行起相对第一行
    // 平移多少个「字宽」（全角空格步进 + 字距），负值 = 第一行相对续行右移。只在
    // hook 台词模式 + 前端对齐（text_alignment == 1）时生效：居中排时行没有共同
    // 的起边，缩进没有可对齐的对象。0 = 老行为逐像素不变。
    double continuation_indent = 0.0;
  };

  struct Labels {
    std::wstring previous = L"Previous";
    std::wstring play_pause = L"Play";
    std::wstring next = L"Next";
    std::wstring lock = L"Lock";
    std::wstring unlock = L"Unlock";
    std::wstring close = L"Close";
  };

  FloatingLyricWindow();
  ~FloatingLyricWindow();

  FloatingLyricWindow(const FloatingLyricWindow&) = delete;
  FloatingLyricWindow& operator=(const FloatingLyricWindow&) = delete;

  void SetLookupCallback(LookupCallback callback) {
    on_lookup_ = std::move(callback);
  }
  void SetContextLookupCallback(ContextLookupCallback callback) {
    on_context_lookup_ = std::move(callback);
  }
  void SetControlCallback(ControlCallback callback) {
    on_control_ = std::move(callback);
  }
  void SetLockCallback(LockCallback callback) {
    on_lock_ = std::move(callback);
  }
  void SetPassThroughCallback(PassThroughCallback callback) {
    on_pass_through_ = std::move(callback);
  }
  void SetBoundsCallback(BoundsCallback callback) {
    on_bounds_ = std::move(callback);
  }
  void SetDestroyedCallback(DestroyedCallback callback) {
    on_destroyed_ = std::move(callback);
  }

  // Creates (if needed) and shows the strip. Returns false if the OS window
  // could not be created. |owner| is the main window, used only for initial
  // positioning relative to the active monitor.
  bool Show(HWND owner);
  void Hide();
  bool IsShowing() const;

  // TODO-708 P4: 多行上下文文本 + 块内当前行区间。current_line_start<0 = 无行
  // 标记（N=0 单行/旧 payload），整块满色 = 今天观感（never-break userspace）。
  // |ruby_spans| 为空 = 没有注音，排版与绘制与引入注音之前逐像素一致
  // （旧 payload / 不带注音的行都走这条路，never-break userspace）。
  void UpdateText(const std::wstring& text, int current_line_start = -1,
                  int current_line_length = 0,
                  const std::string& context_id = std::string(),
                  const std::vector<RubySpan>& ruby_spans =
                      std::vector<RubySpan>());
  // Highlights [start, start + length) UTF-16 code units of the current text.
  void Highlight(int start, int length);
  void UpdateStyle(const Style& style);
  void UpdateLabels(const Labels& labels);
  void SetPlaybackState(bool playing);
  // Hook-text voice controls: whether the line's captured audio is currently
  // being replayed, and whether a recapture window is open. Drives the two
  // leading toolbar glyphs' active highlight — the overlay is a separate
  // window, so this is the only place the user can see either state.
  void SetVoiceState(bool replaying, bool recapturing, bool speaking,
                     bool auto_speak);
  // 在正文窗底部闪一枚提示胶囊（拍板台 pr4413-mine-fail-closed-card：查词卡已关时
  // 后台写卡失败）。|enter_ms| 淡入上移、停 |hold_ms|、|exit_ms| 淡出；0 = 瞬间到位
  // （Dart 已按动效 token 与「减弱动态」算好）。点胶囊即提前淡出。窗口没显示时直接
  // 丢弃——这一刻看不见的提示，过后再冒出来只会误导。新的一条顶掉旧的一条。
  // |notice_id| 非 0 时点胶囊还会经 SetNoticeTapCallback 回报这个 id 一次（失败
  // 胶囊上的「点按重试」）；0 = 点了只收起。
  void FlashNotice(const std::wstring& text, uint32_t bg_color,
                   uint32_t text_color, int enter_ms, int hold_ms,
                   int exit_ms, int64_t notice_id);
  // 用户点了带 id 的提示胶囊（见 FlashNotice）。
  using NoticeTapCallback = std::function<void(int64_t notice_id)>;
  void SetNoticeTapCallback(NoticeTapCallback callback) {
    on_notice_tap_ = std::move(callback);
  }
  // OCR 游戏模式的识别是否被暂停（kGalOcr 槽表 toggleOcrPause 的高亮与字形）。
  void SetOcrPaused(bool paused);
  void SetClickLookupEnabled(bool enabled);
  // 查词触发方式（Dart 偏好 `gal_hook_lookup_trigger`）：
  // 0 = 左键单击（默认，历史行为）/ 1 = 鼠标中键 / 2 = 鼠标侧键（XButton1/2）。
  //
  // 用户诉求：「至少开启穿透的时候我不是很想单击点到单词，还是习惯用侧键查」。
  // 单击查词的**开关**是 [SetClickLookupEnabled]（关掉就完全不查）；本项决定的是
  // 「用哪个键查」，两者正交：可以既关单击、又用侧键查。
  void SetLookupTrigger(int trigger);
  // 工具条自动隐藏（LunaHook 式）：平时整条工具条 `SW_HIDE`，鼠标进入台词框或
  // 工具条所在区域才现身。**真隐藏而不是降透明度**——这个窗口盖在游戏上，每一个
  // 还在的像素都是玩家点不到的像素（BUG-951 的原话）。
  void SetToolbarAutoHide(bool enabled);
  // 平时把整个台词窗收起（|mode| 0 = 一直显示 / 1 = 变淡 / 2 = 隐藏），鼠标移到台词框
  // 附近再显示（拍板台 JnKf8WFk7T）。|enter_ms| / |exit_ms| 是淡入淡出时长，0 = 直接到位。
  void SetCaptionIdle(int mode, int enter_ms, int exit_ms);
  // 工具条在图标下方显示简短文字（文案经 hook_toolbar::SetSlotLabels 下发）。
  // 台词窗不够宽放不下带字的一排时自动退回纯图标 + 悬停提示。
  void SetToolbarLabels(bool enabled);
  // 穿透态下正文是否仍然拦截落在**文字行盒**上的鼠标（默认 true = 拦截，历史行为，
  // 点字查词才成立）。关掉后连字也不接，整窗对游戏彻底透明——用户原话「穿透不彻底
  // 等于彻底不穿透」「我想点击文字底下的东西点不到了」。关掉后自然也没有点字查词，
  // 查词只能靠 [SetLookupTrigger] 里那些不经本窗口的方式或工具条。
  void SetPassThroughBlocksMouse(bool enabled);
  // 「悬停即查词」（Dart 偏好 `hover_auto_lookup`，与阅读器 / 视频字幕同一开关）。
  // 关闭时（默认）hook 浮窗只在**按住 Shift** 悬停时查词；打开时纯悬停即查。
  // Shift-悬停本身不受此开关控制，它是查词的通用手势。
  void SetHoverAutoLookup(bool enabled);
  // 这个浮窗画哪张工具条槽表。hook 台词浮窗用 kGalHook（试听 / 重捕 / 工作台），
  // 有声书悬浮字幕用 kAudiobook（上一句 / 播放暂停 / 下一句）。两者共用同一套富
  // 文本渲染面（换行、滚动、resize、穿透、点字锚定查词），只有按钮语义不同 ——
  // 这正是槽表按用途分表、而不是再复制一份窗口类的原因。
  //
  // 运行中也能切（hook 浮窗在 kGalHook 与 kGalOcr 之间：OCR 游戏模式多两颗 OCR 键）：
  // 槽数变了，窗口下限跟着变（[MinStripWidthDip]），比新下限窄的窗口就地加宽，再重排
  // 正文、重摆工具条。
  void SetToolbarProfile(hook_toolbar::Profile profile);
  hook_toolbar::Profile ToolbarProfile() const { return toolbar_profile_; }

  // Rich text-only mode used by the galgame Hook window: the strip draws the
  // draggable, tappable text (no playback / close controls) and enables
  // wrapping, resizing, the shared-slot toolbar (see SetToolbarProfile),
  // line-context lookup and body pass-through. Set once right after
  // construction (before Show); the audiobook lyric instance leaves it false so
  // its rendering + hit-testing stay byte-for-byte unchanged.
  void SetHookTextMode(bool enabled) {
    hook_text_mode_ = enabled;
    text_only_ = enabled;
    // 兜底字族按模式分派（DefaultFontFamily：hook 用全宽假名的 Yu Gothic，其余
    // 表面保持界面字体 Yu Gothic UI）。模式一变，上一次解析出来的
    // resolved_font_family_ 就可能属于另一个模式，必须重解析。
    font_collection_dirty_ = true;
  }
  // Position lock: when locked the strip can no longer be dragged, but word
  // lookup taps and the playback-control buttons keep working (mirrors the
  // Android FloatingLyricService position lock — drag-only restriction).
  void SetLocked(bool locked);
  bool IsLocked() const { return locked_; }
  // BUG-951 — galgame hook mode only. Pass-through makes the overlay BODY
  // click-through for real (WS_EX_TRANSPARENT, the only cross-process
  // mechanism), and hands the toolbar to a separate always-clickable window so
  // the user is never locked out. Non-hook instances keep their historical
  // behaviour: the flag is stored, no ex-style is touched, no second window is
  // created.
  void SetPassThrough(bool enabled);
  bool IsPassThrough() const { return pass_through_; }
  // 置顶（📌）。用户按按钮时由 DispatchControlAction 就地翻转；这个入口给 Dart 在
  // 每次 show 时**按会话复位**用——与 locked / passThrough / following 同规矩，
  // 不然上一局关掉置顶之后，下一局浮窗会藏在全屏游戏后面，用户只会以为它没出来。
  void SetTopmost(bool enabled);
  bool IsTopmost() const { return topmost_; }
  // Restores a physical-pixel window rectangle before the next Show. Invalid
  // rectangles are ignored and Show uses its DPI-aware default.
  void SetInitialBounds(int left, int top, int width, int height);
  // BUG-2365 —— 置顶守卫的「Z 序天花板」。返回一个必须留在正文窗**之上**的窗口
  // 句柄（当前是可见的查词卡，见 GlobalLookupWindow::TopmostCeilingHandle），
  // nullptr = 没有天花板、正文窗抢置顶带最顶。不设 provider 时行为等同于恒 nullptr。
  void SetTopmostCeilingProvider(std::function<HWND()> provider);

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;
  // |hwnd| 是**这条消息自己的**窗口句柄，由 WndProc 透传。不要在实现里改回
  // 读成员 hwnd_：旧窗口的 WM_NCDESTROY 完全可能晚于新窗口创建，那时成员已
  // 经指向新窗口，拿它去 SetWindowLongPtr(GWLP_USERDATA, 0) 就是把活着的新
  // 窗口的 back-pointer 抹掉、再把 hwnd_ 清成 null（BUG-1981 家族）。
  LRESULT HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                        LPARAM lparam) noexcept;

  void EnsureWindowClass();
  bool OwnsLiveWindow() const;
  // BUG-2365 —— 显示期间周期性把正文窗重申回置顶带（全屏游戏会把自己抬上来）。
  // 见 .cpp 里 kTopmostGuardTimerId 的注释。
  HWND ResolveTopmostCeiling() const;
  void ReassertTopmost();
  void StartTopmostGuard();
  void StopTopmostGuard();
  void StopCaptionFade();
  void ResetWindowInteractionState();
  void ForgetDeadWindow();
  bool EnsureDeviceResources();
  void DiscardDeviceResources();
  bool EnsureTextResources();
  void RebuildFontCollection();
  void Render();
  void RequestRender();

  // Geometry of the lyric text area in client (DIP-equivalent physical px),
  // computed during the last Render. Used for tap hit-testing.
  struct TextLayoutRect {
    float left = 0;
    float top = 0;
    float width = 0;
    float height = 0;
  };

  // Returns the UTF-16 code-unit index nearest the client point, or -1 when
  // the point is outside the text area or no text is present.
  // Returns the character index under the client-area point, or -1. When
  // |out_char_rect| is given it receives that character's rect in client-area
  // physical px (callers lift it to screen logical px for the lookup anchor).
  int CharIndexAt(float x, float y, D2D1_RECT_F* out_char_rect = nullptr);

  // Returns the control action at the client point, or empty when none.
  std::string ControlActionAt(float x, float y);

  // hook 模式工具条几何的唯一真相（物理 px）。绘制（Render）、命中
  // （ControlActionAt）、穿透工具条窗定位（ComputePassThroughToolbarLayout）
  // 与悬停提示四处共用，谁也不可能自己算偏。
  //  * RowWidth：一行 kHookTextControlSlotCount 颗按钮的总宽；
  //  * RowLeft ：该行在宽 |width| 的容器里居中后的左起点；
  //  * SlotAt  ：client 点落在第几槽（-1 = 不在任何按钮上）。SlotAt 只判几何，
  //    「按钮此刻是否可见/可点」（hovered_）留给调用方，与改造前逐字节同门。
  float HookToolbarRowWidth() const;
  float HookToolbarRowLeft(float width) const;
  int HookToolbarSlotAt(float x, float y) const;

  // 当前表面的兜底字族：hook 台词浮窗用 Yu Gothic（全宽假名），有声书歌词条 /
  // 剪贴板文字窗仍用界面字体 Yu Gothic UI。用户显式设了 style_.font_family 时
  // 兜底不参与（见 RebuildFontCollection）。
  const wchar_t* DefaultFontFamily() const;

  // 把 client 点上的那个字送去查词（回调带屏幕逻辑 px 的词矩形）。点击查词与
  // Shift-悬停查词共用这一个出口，两条路径的取词、坐标换算、载荷永远同形。
  // 返回是否真的派发了一次查词。
  bool DispatchLookupAt(float x, float y);

  // Shift-悬停查词（gal hook 浮窗）。命中新字才派发一次，因此鼠标在同一个字上
  // 抖动、或定时器每次轮询都不会重复查词。
  void MaybeHoverLookup(float x, float y);
  // 复位悬停去重锚（松开 Shift / 移出文本 / 换台词），使下次进入同一个字仍会查。
  void ResetHoverLookupAnchor();
  // 只在鼠标停在窗口里时开着的轮询定时器：浮窗是 WS_EX_NOACTIVATE 的分层窗，键盘
  // 焦点永远在游戏那边，收不到任何 WM_KEYDOWN，所以「光标不动、按下 Shift」只能靠
  // 轮询物理键态发现（这正是 BUG-880 在视频页踩过的坑：只绑 hover 事件 = 不抖鼠标
  // 就不出词）。离开窗口即停表，不在后台空转。
  void StartHoverLookupPolling();
  void StopHoverLookupPolling();

  // ── 工具条揭示（自动隐藏）─────────────────────────────────────────────
  // 悬停轮询只在鼠标**已经在窗口里**时才挂表，对「鼠标正在靠近」无能为力；工具条
  // 隐藏后更是连 WM_MOUSEMOVE 都收不到。所以揭示判定走一张独立的常驻表，只在 hook
  // 台词浮窗可见期间挂着。
  void StartToolbarRevealPolling();
  void StopToolbarRevealPolling();

  // ── 提示胶囊（见 FlashNotice）──────────────────────────────────────────
  // 当前时刻胶囊的显隐进度（0 = 不可见，1 = 完全显示）。动画走完返回 -1。
  float NoticeProgress(ULONGLONG now) const;
  // 按当前阶段挂下一次重绘定时器：动画段逐帧、停留段一次跳到淡出开始。
  void ScheduleNoticeTick(ULONGLONG now);
  // 清掉提示并停表（Hide / 动画走完）。
  void ClearNotice();
  // 用户点了胶囊：从当前不透明度接着淡出。
  void DismissNotice();
  // 把胶囊画进当前 BeginDraw 区间，并记下命中矩形。
  void DrawNotice(float width, float height);
  // 客户区点 (x, y) 是否落在上一帧画出的胶囊上（点按收起、遮住台词不判字都用它）。
  bool NoticeContains(float x, float y) const;
  void UpdateToolbarReveal();
  bool CursorInToolbarRevealZone() const;
  // 自动隐藏此刻是否生效。穿透态恒 false——工具条是那时屏幕上唯一还能点的东西
  // （BUG-951 不变式），不能让轮询表把它藏起来。
  bool ToolbarAutoHideActive() const;
  // 把工具条窗调到当前该有的显隐状态。返回 false = 期望显示却没能上屏（穿透态下
  // 这就是「没有回退入口」，调用方必须据此拒绝开启穿透）。
  bool ApplyToolbarVisibility();
  void BindToolbarCallbacks();

  // ── 平时收起（见 SetCaptionIdle）──────────────────────────────────────
  // 按鼠标位置、查词卡、拖动与提示的现状重定台词窗该显示还是收起；变了就开始淡变。
  // 与工具条揭示共用同一张轮询表和同一个揭示区：收起时整窗像素全透明，收不到任何鼠标
  // 消息，只能自己去看鼠标在哪。
  void UpdateCaptionIdle();
  // 完全隐藏时留在原位的小把手：不留它就没人知道台词窗在哪。
  void DrawCaptionIdleMarker(float width);

  // Runs a toolbar action. Single dispatcher shared by the in-body toolbar
  // (WM_LBUTTONDOWN) and the standalone pass-through toolbar window, so a
  // button behaves identically no matter which window the click landed in.
  void DispatchControlAction(const std::string& action);

  // ── BUG-951: pass-through as two windows ─────────────────────────────────
  //
  // Applies the CURRENT pass-through intent to the OS. This is the only place
  // that decides whether the body is click-through, and it enforces the
  // invariant that makes the whole design safe: the body only ever goes
  // click-through AFTER the always-clickable toolbar window is on screen. If
  // that window cannot be created the body stays interactive and pass_through_
  // is dropped back to false — better to ignore the toggle than to strand the
  // user behind an overlay they can no longer click.
  // Drop any in-flight left-button gesture and hand mouse capture back.
  //
  // BUG-1471: `pressed_` / `dragging_` / `press_was_text_` are one transaction,
  // and WM_LBUTTONUP is NOT its only terminator. This body is a background
  // thread window created WS_EX_NOACTIVATE, so the moment the foreground window
  // changes (the game taking focus back, a modal it pops, an alt-tab) the system
  // revokes our capture and the button-up is delivered somewhere else, or not at
  // all. Every terminator must therefore route through this one function --
  // three sites each clearing half the state is exactly how `pressed_` got stuck
  // true forever, which silently kills hover lookup (see MaybeHoverLookup) and
  // turns the next click into a phantom drag. Idempotent on purpose: it is also
  // called from the WM_CAPTURECHANGED we raise ourselves on a normal button-up.
  void CancelPointerGesture();

  void ApplyPassThroughExStyle();
  // Adds / removes WS_EX_TRANSPARENT on the body window. Called ONLY from
  // ApplyPassThroughExStyle (see the guard test).
  void SetBodyExTransparent(bool enabled);
  // Toolbar geometry, derived from the body's own control-row constants so the
  // floating buttons land exactly where the in-body toolbar drew them.
  hook_toolbar::Layout ComputePassThroughToolbarLayout() const;
  hook_toolbar::Style ToolbarStyle() const;
  hook_toolbar::States ToolbarStates() const;
  // Pushes geometry / colours / states to the toolbar window (no-op when it is
  // not showing, and a no-op repaint when nothing changed).
  void SyncPassThroughToolbar();
  // Moves the body window to |x|,|y| (screen physical px), clamped to the work
  // area, and drags the toolbar along. Used by the toolbar's own drag: while
  // pass-through is on the body receives no mouse input at all.
  void MoveBodyTo(int x, int y);

  // True when the client point falls inside the bottom-right resize grip — used
  // by WM_NCHITTEST to hand the corner to the system resize loop.
  bool ResizeGripContains(float x, float y) const;
  // Recomputes the logical strip size from the current window size (after a
  // system resize) so the font + control layout track the new dimensions.
  void SyncStripSizeFromWindow();
  void NotifyBoundsChanged();

  // TODO-708 P2: applies style_.window_width (logical dp, >0) to the live window
  // by resizing it (clamped to the drag min/max), keeping the top-left origin
  // and re-clamping to the monitor. No-op when the width is 0 (platform default)
  // or the window does not exist yet.
  void ApplyStyleWidth();

  float ScaleForDpi(float value) const;

  // BUG-1095 (第二阶段) — hook 台词的垂直滚动。
  //
  // 这是个分层窗 + Direct2D 自绘的条，没有任何系统滚动条：文本超出
  // text_rect_ 时曾经只能硬裁（见 Render 里的 PushAxisAlignedClip）。ScrollBy
  // 把滚动偏移推进 |delta_px| 物理像素并夹到 [0, scroll_max_px_]，返回
  // true 表示偏移真的变了（调用方据此决定要不要吞掉 WM_MOUSEWHEEL）。
  // 非 hook 模式、穿透模式、没有溢出时恒为 no-op，歌词条与剪贴板文本
  // 窗逐像素不变。
  bool ScrollBy(float delta_px);
  // 把滚动偏移写成 |offset_px|（夹到 [0, scroll_max_px_]）；变了就重绘并返回
  // true。ScrollBy（滚轮）与拖 thumb（BUG-1860）共用的唯一写入口。
  bool SetScrollOffset(float offset_px);

  // BUG-1860 — 滚动条几何（客户区物理 px），绘制 / 命中 / 拖 thumb 的唯一真相。
  // visible=false 时其余字段无意义。
  struct ScrollBarGeometry {
    bool visible = false;
    float bar_x = 0.0f;  // 画出来的细条左沿
    float bar_w = 0.0f;
    float track_top = 0.0f;
    float track_bottom = 0.0f;
    float thumb_y = 0.0f;
    float thumb_h = 0.0f;
    float hit_left = 0.0f;  // 命中带（比细条宽，见 kScrollBarHitWidthDip）
    float hit_right = 0.0f;
  };
  ScrollBarGeometry ComputeScrollBar() const;
  // 文本排版块在客户区里的绘制原点（物理 px）。横排：x = text_rect_.left，
  // y = text_rect_.top - scroll_offset_px_（与引入竖排之前同一表达式）；竖排：
  // x = text_rect_.left + vertical_flow_shift_px_ + scroll_offset_px_，y 恒为
  // text_rect_.top。所有 DrawTextLayout / 高亮框 / catch fill / CharIndexAt 共用。
  float TextOriginX() const;
  float TextOriginY() const;
  // 客户区点是否落在滚动条命中带里（hook 模式且真有溢出时才可能为 true）。
  bool ScrollBarContains(float x, float y) const;
  // 从客户区 y 开始拖 thumb：按在 thumb 外先把 thumb 中心搬到指针下。返回 false
  // = 没有可拖行程（thumb 撑满轨道），调用方按普通按压处理。
  bool BeginScrollThumbDrag(float y);

  // Minimum visible margin (in 96-DPI logical px) that must always stay inside
  // the target monitor's work area, so the strip can never be dragged or
  // restored entirely off-screen (TODO-832). Run through ScaleForDpi before use
  // — drag math is in screen physical px. Mirrors Android MIN_VISIBLE_DP=48.
  static constexpr float kMinVisibleMarginDip = 48.0f;

  // Clamps a proposed top-left window origin (screen physical px) so at least
  // ScaleForDpi(kMinVisibleMarginDip) of the window stays inside |work| on
  // every edge. |work| is the target monitor's rcWork (chosen by the caller:
  // MonitorFromPoint(cursor) on drag, MonitorFromWindow(hwnd_) on display/DPI
  // change). Returns the clamped origin as {x, y}. Single source of truth for
  // the same formula as Dart clampFloatingWindowOrigin.
  POINT ClampOriginToWorkArea(int x, int y, int width, int height,
                              const RECT& work) const;

  // Pulls the current window back inside the work area of the monitor it sits
  // on (MonitorFromWindow), used by WM_DISPLAYCHANGE / WM_DPICHANGED where the
  // cursor is not necessarily over the strip. No-op when already inside.
  void ClampCurrentPositionToWindowMonitor();

  // Narrowest width the strip may be resized / restored to. Hook mode floors at
  // its own toolbar row width so the voice buttons can never be clipped.
  float MinStripWidthDip() const;

  HWND hwnd_ = nullptr;
  bool class_registered_ = false;
  bool visible_ = false;
  bool playing_ = false;
  // Hook-text voice control state (see SetVoiceState).
  bool replaying_ = false;
  // TTS reading / auto-read state, pushed with the voice state by Dart.
  bool speaking_ = false;
  bool auto_speak_ = false;
  bool recapturing_ = false;
  // OCR 识别暂停态（见 SetOcrPaused）。
  bool ocr_paused_ = false;
  bool click_lookup_enabled_ = true;
  // 查词触发方式镜像（见 SetLookupTrigger）。
  int lookup_trigger_ = 0;
  // 工具条自动隐藏（见 SetToolbarAutoHide）。
  bool toolbar_auto_hide_ = true;
  // 工具条文字标签开关（见 SetToolbarLabels）。
  bool toolbar_labels_ = false;
  // 当前宽度 |body_width_px| 下是否真的画文字标签（开关开 + 有文案 + 放得下）。
  bool ToolbarLabelsActive(float body_width_px) const;
  // 工具条当前是否处于「已揭示」状态（自动隐藏关时恒 true）。
  bool toolbar_revealed_ = false;
  fushi::CaptionIdleReveal caption_idle_;
  // 揭示轮询定时器是否已挂。
  bool toolbar_reveal_poll_active_ = false;
  // 置顶守卫定时器是否已挂（BUG-2365）。
  bool topmost_guard_active_ = false;
  // 提示胶囊（见 FlashNotice）。notice_text_ 为空 = 没有提示。时间点取
  // GetTickCount64（ms）：notice_start_ms_ 起淡入，notice_exit_at_ms_ 起淡出。
  std::wstring notice_text_;
  uint32_t notice_bg_color_ = 0;
  uint32_t notice_text_color_ = 0;
  // 点胶囊要回报的 id（0 = 不回报）；回报一次即清零。
  int64_t notice_id_ = 0;
  ULONGLONG notice_start_ms_ = 0;
  ULONGLONG notice_exit_at_ms_ = 0;
  int notice_enter_ms_ = 0;
  int notice_exit_ms_ = 0;
  // 上一帧画出的胶囊矩形（客户区物理 px），WM_LBUTTONDOWN 据此判「点了胶囊」。
  bool notice_rect_valid_ = false;
  D2D1_RECT_F notice_rect_ = {0, 0, 0, 0};
  // 置顶守卫的 Z 序天花板取值口（见 SetTopmostCeilingProvider）。
  std::function<HWND()> topmost_ceiling_;
  // 穿透态下文字行盒是否仍接鼠标（见 SetPassThroughBlocksMouse）。
  bool passthrough_blocks_mouse_ = true;
  // 「悬停即查词」偏好镜像（见 SetHoverAutoLookup）。false 时悬停查词需按住 Shift。
  bool hover_auto_lookup_ = false;
  // Shift-悬停查词去重锚：上一次真正派发查词的字下标（-1 = 无）。命中同一个字不
  // 重复查词——鼠标横穿一行时按字触发，停住不动时不刷屏。
  int hover_lookup_index_ = -1;
  // 悬停轮询定时器是否已挂（只在鼠标在窗口内时挂着）。
  bool hover_poll_active_ = false;
  // Text-only surface (set by SetHookTextMode): suppress the transport control
  // buttons, use the full window height for text. Never true for the audiobook
  // lyric strip.
  bool text_only_ = false;
  bool hook_text_mode_ = false;
  // 工具条槽表用途（见 SetToolbarProfile）。默认 kGalHook：hook 浮窗是这套工具条
  // 的原始用户，默认值保持它零改动。
  hook_toolbar::Profile toolbar_profile_ =
      hook_toolbar::Profile::kGalHook;
  bool pass_through_ = false;
  // Mirrors the WS_EX_TRANSPARENT bit currently on hwnd_ so the ex-style is
  // only rewritten when it actually changes.
  bool ex_transparent_ = false;
  // The toolbar's callbacks are bound lazily on first use (the toolbar object
  // itself is inert until pass-through is switched on).
  bool toolbar_callbacks_bound_ = false;
  bool hovered_ = false;
  bool tracking_mouse_leave_ = false;
  // Position lock: drag disabled, everything else (lookup + controls) still
  // works. Toggled by the lock button or SetLocked() over the channel.
  bool locked_ = false;
  // Always-on-top state. The window is created WS_EX_TOPMOST, so it starts true;
  // the text-only Luna toolbar's pin button toggles it (mirrors LunaTranslator's
  // window-always-on-top button). Every window-Z SetWindowPos derives its
  // insert-after handle from this so drag / resize / re-show never silently
  // re-assert topmost after the user pinned it off. The audiobook lyric strip
  // never toggles it, so its behaviour is unchanged.
  bool topmost_ = true;
  UINT dpi_ = 96;

  // Logical (96-DPI) strip size. Mutable so the bottom-right resize grip can
  // grow / shrink the bar; the font + control layout follow this size.
  float strip_width_dip_ = 720.0f;
  float strip_height_dip_ = 96.0f;

  bool has_initial_bounds_ = false;
  RECT initial_bounds_ = {0, 0, 0, 0};

  std::wstring text_;
  // 当前文本的注音区间（下标落在 text_ 上）。空 = 无注音，Render 完全跳过注音
  // 相关的行距加高与附加绘制。
  std::vector<RubySpan> ruby_spans_;
  std::string context_id_;
  // Window title for the lyric strip (tool window: never shown in the taskbar).
  std::wstring window_title_ = L"Fushi Lyric";
  int highlight_start_ = -1;
  int highlight_length_ = 0;
  // TODO-708 P4: 块内当前行区间（UTF-16）。-1/0 = 无行标记（不 dim）。
  int current_line_start_ = -1;
  int current_line_length_ = 0;
  // 多行上下文溢出视口时，每帧把当前句滚到视口中央（歌词模式式跟随）。新的一句
  // 到来时置位；用户滚轮 / 拖滚动条手动翻看后清零，直到下一句再接管。窗口被拖高
  // 拖矮时跟随照旧生效，所以拖大窗口就是「看到更多前后句」。
  bool follow_current_line_ = false;
  // 渲染目标已套上「清晰文字」渲染参数（重建渲染目标后重置）。
  bool text_rendering_params_applied_ = false;
  Style style_;
  Labels labels_;

  TextLayoutRect text_rect_;

  // BUG-1095 (第二阶段) — hook 台词的垂直滚动状态，单位是客户区物理 px。
  // scroll_max_px_ 每帧由 Render 依据实测排版高度重算（0 = 没有溢出，整支滚动
  // 关闭），scroll_offset_px_ 随之重新夹紧——字号 / 窗高 / 文本任一变化都不会
  // 把偏移留在旧行程外。
  float scroll_offset_px_ = 0.0f;
  float scroll_max_px_ = 0.0f;
  // 竖排模式是否**真的**生效：hook 模式 + style_.vertical_text + text_format_ /
  // text_layout_ 的竖排方向设置成功。由 Render 在建 format / layout 时写入
  // （失败即回退横排并保持 false），CharIndexAt / ComputeScrollBar 等 Render 之外
  // 的读者只信它，不各自再判 style_.vertical_text。
  //
  // 竖排时滚动轴是 x：scroll_offset_px_ = 0 显示最右侧的开头（第一行贴视口右沿），
  // 增大 = 内容右移、向左看后文；scroll_max_px_ = max(0, metrics.width - 视口宽)。
  bool vertical_active_ = false;
  // 竖排溢出时把「排版块右沿」对齐到视口右沿所需的 x 平移（layout 坐标 → 视口），
  // 每帧由 Render 按实测 metrics 重算；不溢出 / 横排时恒 0。
  float vertical_flow_shift_px_ = 0.0f;
  // BUG-1860 — 拖滚动条 thumb 的手势状态。与 pressed_ / dragging_ 互斥，同样由
  // CancelPointerGesture 统一终结。
  bool scroll_thumb_dragging_ = false;
  float scroll_drag_origin_y_ = 0.0f;      // 按下时的客户区 y
  float scroll_drag_start_offset_ = 0.0f;  // 按下时的 scroll_offset_px_
  float scroll_drag_px_per_px_ = 0.0f;     // 指针走 1px ↔ 内容滚多少 px

  // Press / drag / resize state for moving and sizing the strip.
  //
  // A left-press over the lyric text starts in the "pressed, not yet decided"
  // state: if the cursor moves past a small threshold it becomes a drag,
  // otherwise the button-up fires a word-lookup at the original press point.
  // This is what makes the bar draggable from anywhere on the text instead of
  // only the tiny blank margins (BUG-203), while preserving single-tap lookup.
  bool pressed_ = false;        // left button held, decision pending
  bool press_was_text_ = false; // press landed on the lyric text (lookup case)
  bool dragging_ = false;       // promoted to a move-the-strip drag
  POINT drag_anchor_ = {0, 0};  // cursor offset inside the window at press
  POINT press_origin_ = {0, 0};  // screen point where the press began
  POINT press_client_ = {0, 0};  // client point where the press began (lookup)

  // Direct2D / DirectWrite.
  Microsoft::WRL::ComPtr<ID2D1Factory> d2d_factory_;
  Microsoft::WRL::ComPtr<IDWriteFactory> dwrite_factory_;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> icon_font_collection_;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> custom_font_collection_;
  std::wstring resolved_font_family_ = L"Yu Gothic UI";
  bool font_collection_dirty_ = true;
  Microsoft::WRL::ComPtr<ID2D1DCRenderTarget> render_target_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> text_format_;
  // 振假名用的小号 format（居中、不换行）。与 text_format_ 同生命周期：字号 /
  // 样式变化时一起 Reset，下一帧按新字号重建。
  Microsoft::WRL::ComPtr<IDWriteTextFormat> ruby_format_;
  Microsoft::WRL::ComPtr<IDWriteTextLayout> text_layout_;
  // 当前 text_layout_ 上被加了续行缩进（leading spacing）的字。与 text_layout_ 在同
  // 一处建好、同一处读：高亮框 / 注音用它把首字矩形里缩进那一截切掉。
  std::vector<fushi::lyric_continuation_indent::IndentedPosition>
      indented_positions_;

  // BUG-951: the always-clickable toolbar used while the body is click-through.
  // Only ever created / shown for hook_text_mode_ instances in pass-through.
  HookToolbarWindow pass_through_toolbar_;

  // 正文内工具条的槽位悬停提示（文案共享 hook_toolbar::SlotTooltip 表，与
  // 穿透工具条窗同一张，两处提示不可能各说各话）。
  hook_toolbar::SlotTooltipHost slot_tooltip_;

  LookupCallback on_lookup_;
  ContextLookupCallback on_context_lookup_;
  ControlCallback on_control_;
  NoticeTapCallback on_notice_tap_;
  LockCallback on_lock_;
  PassThroughCallback on_pass_through_;
  BoundsCallback on_bounds_;
  DestroyedCallback on_destroyed_;
};

#endif  // RUNNER_FLOATING_LYRIC_WINDOW_H_
