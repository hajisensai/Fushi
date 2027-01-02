#ifndef RUNNER_GLOBAL_LOOKUP_WINDOW_H_
#define RUNNER_GLOBAL_LOOKUP_WINDOW_H_

// TODO-617 global lookup overlay (Windows MVP).
//
// A runner-owned bare Win32 top-level window that hosts a WebView2 control to
// render the existing dictionary popup (assets/popup/popup.html). It is the
// Windows counterpart of Android's native ":popup" process: no second Flutter
// engine — the main Dart engine performs the lookup, produces the self-contained
// popupJson, and pushes it here for rendering. The overlay never activates
// (WS_EX_NOACTIVATE) so the foreground app keeps keyboard focus; gaiji images
// (image://) and audio resolution route back to the main Dart engine.
//
// See docs/specs/2026-06-25-global-lookup-webview-overlay-design.md.

#include <windows.h>
#include <wrl.h>

// The WebView2 SDK headers trip /WX (warnings-as-errors) via C4458 ('value'
// hides class member) on the runner target. Suppress around the SDK includes
// only — the warning is in Microsoft's headers, not our code.
#pragma warning(push)
#pragma warning(disable : 4458)
#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>
#include <wil/com.h>
#pragma warning(pop)

// 剪切板面板背景逐像素透明（composition 模式）：DirectComposition 视觉树承载
// WebView2 composition controller 的透明像素，配 WS_EX_NOREDIRECTIONBITMAP 真透到桌面。
#include <d3d11.h>
#include <dxgi.h>
#include <dcomp.h>

#include <array>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

// BUG-1166 — 滚轮载荷类型（fushi::MouseHookWheel）来自钩子线程的消息契约。
#include "low_level_mouse_hook.h"
// 2026-08-23 弹窗观感 — layered 伴随投影窗（region 窗口拿不到 DWM 系统投影，
// 见 global_lookup_shadow.h 头注释）。
#include "global_lookup_shadow.h"
// Issue #6309 — route-scoped dismissal / pending-reveal / fail-closed policy.
#include "global_lookup_reveal_policy.h"

class GlobalLookupWindow {
 public:
  struct RouteContext {
    std::string source = "desktop";
    int64_t route_epoch = 0;
    int64_t lookup_epoch = 0;
  };

  // Dart's answer for one intercepted resource: the bytes AND the Content-Type
  // Dart picked (review-overlay-mime-single-source: the type has ONE source,
  // fushi/lib/src/lookup/overlay_resource_reply.dart; native never guesses it
  // from the URL). Empty bytes or an empty type -> 404.
  struct MediaReply {
    std::vector<uint8_t> bytes;
    std::string content_type;
  };
  // Resolves a custom-scheme resource request (image://...).
  // Asynchronous on purpose: the bytes come from the main Dart engine over a
  // MethodChannel whose reply is delivered on the platform thread, so blocking
  // here would deadlock the message loop. The window hands the resolver a
  // |respond| continuation that completes the WebView2 deferral once Dart
  // replies.
  using MediaResolver = std::function<void(
      const std::string& url, std::function<void(MediaReply)> respond)>;
  // Receives raw JSON sent by popup JS via window.chrome.webview.postMessage.
  using MessageCallback =
      std::function<void(const std::string& json, const RouteContext& route)>;
  // TODO-1153 -- receives a native bring-up error message (WebView2 environment
  // /controller create failure) so Dart can surface it via ErrorLogService.
  using ErrorCallback = std::function<void(const std::string& message)>;
  // TODO-1233 -- fired when the overlay transitions from on-screen to hidden via
  // a GENUINE dismissal (foreground hook / click-outside / JS dismiss), so Dart
  // can hang a resume-on-dismiss (video subtitle lookup BUG-072 pause/resume) or
  // reset its own reveal state. NOT fired for the programmatic reset Hide() that
  // precedes a fresh lookup (see Hide(bool)).
  using HiddenCallback = std::function<void(const RouteContext& route)>;

  GlobalLookupWindow();
  ~GlobalLookupWindow();

  GlobalLookupWindow(const GlobalLookupWindow&) = delete;
  GlobalLookupWindow& operator=(const GlobalLookupWindow&) = delete;

  // Absolute folder that holds popup.html / popup.js / popup.css and the
  // injected bridge adapter (flutter_assets/assets/popup at runtime). Must be
  // set (via the channel "prepare" call) before the first ShowAt.
  void SetPopupAssetsDir(const std::wstring& dir) { popup_assets_dir_ = dir; }

  // TODO-1079 — creates the overlay window + WebView2 OFF-SCREEN and navigates
  // to host.html WITHOUT revealing it, so the first hotkey lookup hits a WARM
  // WebView2 (webview_ready_ already set) instead of racing a cold create chain
  // (environment + controller + navigation + host/popup double-iframe, commonly
  // >450ms). Idempotent: a no-op once the window exists. Mirrors the in-app
  // keepWebViewWarm hot-slot ownership for this app-external overlay window.
  // |width|/|height| size the off-screen host so its first self-measure is at a
  // sane size; the real card size is applied on the first ShowAt/Reveal.
  void PrewarmWebView(int width, int height, HWND owner);
  // TODO-1079 — whether the WebView2 has finished its initial navigation (the
  // host document + popup iframes are loaded). The ready-driven reveal fallback
  // must confirm this before revealing so a not-yet-loaded overlay never shows
  // as a blank window.
  bool IsWebViewReady() const { return webview_ready_; }

  // Binds a MethodChannel call to the immutable lookup that issued it. Epochs
  // are monotonic per window; a late bridge reply from an older lookup must not
  // take ownership away from the newer render before an OS-driven dismissal.
  // Returns false when the incoming route is stale or mismatches the source.
  bool SetRouteContext(std::string source, int64_t route_epoch,
                       int64_t lookup_epoch);

  // Arms pass-through outside-click / foreground cancellation for an ordinary
  // desktop lookup before ShowAt (covers the 0..150ms capture / search gap).
  // Never steals the hook for galCard or attached outside-click owners.
  void ArmPendingDismiss();

  // Shows the overlay at screen coordinates (physical pixels) without stealing
  // focus. Creates the window + WebView2 lazily on first call. Returns false if
  // window creation failed.
  bool ShowAt(int x, int y, int width, int height, HWND owner);
  // Resizes to fit the rendered card (physical px); clamps to the monitor work
  // area and nudges back on-screen if the bottom/right would overflow.
  void ResizeTo(int width, int height);
  // Resizes an off-screen render surface without applying the on-screen work-
  // area clamp. The galgame card capture window must stay parked outside the
  // virtual desktop while WebView2 remains shown for layout and capture.
  // Returns true only when Win32 accepted the requested HWND geometry.  The
  // geometry-epoch caller must not acknowledge a failed resize to the host.
  bool ResizeOffscreen(int width, int height);
  // Updates the gal-card nested union. Before direct presentation this keeps the
  // renderer off-screen; once the composition HWND is attached to the game it
  // resizes/repositions that SAME visible HWND in place, preserving every live
  // iframe instead of flashing the whole stack away.
  // [root_height] = 根卡实测高度（物理 px，0 = 未上报），见 direct_root_height_。
  void ResizeStackForGal(int dx, int dy, int width, int height,
                         double bbox_left, double bbox_top,
                         int64_t geometry_epoch, int root_height = 0);
  // Moves the off-screen-rendered card to the pending cursor anchor at its final
  // size and makes it visible (arming the click-outside hooks). Called once per
  // lookup after the page has self-measured, so the user never sees the
  // measure->resize jitter. Pass <=0 to keep the current size.
  //
  // [layer_origin] 说明调用方把窗口放在了哪：
  //   * kCursorSingleCard（默认）—— legacy 路径，窗口在光标处、单卡尺寸，host 图层
  //     必须复位到 (0,0)（BUG-2123）。
  //   * kCommittedBBox —— 直连游戏内卡（RevealOverProcessClient）：窗口落在**已提交
  //     几何**的 union bbox 原点、union 尺寸，图层平移正是同一几何的
  //     commitLayerShift(bbox) 写进去的，绝不能复位（BUG-4355：子卡向上翻出后复位会把
  //     整叠卡画回 window-local 原点，两张卡下方各露出一截透明区）。
  enum class RevealLayerOrigin { kCursorSingleCard, kCommittedBBox };
  void Reveal(int width, int height, bool clamp_to_work_area = true,
              HWND consume_outside_owner = nullptr,
              RevealLayerOrigin layer_origin =
                  RevealLayerOrigin::kCursorSingleCard);
  // TODO-867 P3c E1 — reveals/resizes to the nested-stack union bounding box.
  // |dx|/|dy| offset the window from the pending cursor anchor (physical px; the
  // host bbox origin × dpr) so a left/up cascade shifts the window while the root
  // card stays pinned at the cursor; |width|/|height| are the bbox size (physical
  // px). Clamps to the monitor work area like Reveal/ResizeTo. The epoch is
  // forwarded only after SetWindowPos succeeds, allowing the host to reveal
  // shells that were gated against exactly this geometry transaction.
  void RevealStack(int dx, int dy, int width, int height,
                   double bbox_left, double bbox_top,
                   int64_t geometry_epoch);
  // attached 校准字形表面（通用回退）打开的**普通桌面 route** 弹窗：点卡外关闭
  // 那一记 down/up 必须成对吞掉，不得穿透到 |owner| 游戏窗口推进台词（与
  // direct galCard 的 consume_outside_owner 同一条 WH_MOUSE_LL 消费策略）。
  // Dart 在 hide(notify:false) 之后、showAt 之前设置；随后 Reveal(参数为空时)
  // 与 RevealStack 都改走 ArmLowLevelMouseHookAndWait(hwnd_, owner)。nullptr =
  // 清空。Hide() 自清，普通桌面查词从不设置，行为零变化。
  void SetOutsideClickConsumeOwner(HWND owner);
  // TODO-1233 -- [notify]=true (default) fires the HiddenCallback on a genuine
  // dismissal; the programmatic reset before a fresh lookup passes false so the
  // between-lookups reset does not look like a user dismissal.
  void Hide(bool notify = true);
  bool IsShowing() const;

  // 置顶带内的 Z 序天花板句柄：卡片正在显示时返回它的 HWND，否则 nullptr。
  // 台词浮窗正文窗的置顶守卫据此把自己插到卡片**正下方**，而不是抢到置顶带最顶
  // ——两个窗口都按固定间隔重申 HWND_TOPMOST 的话会互相顶掉，查词卡会周期性地
  // 闪到浮窗底下。这里只暴露句柄，不暴露窗口对象。
  HWND TopmostCeilingHandle() const;

  // Temporarily removes the lookup card from the DWM composition tree while a
  // galgame mining capture is taken.  Unlike Hide(), this preserves the live
  // WebView route, dismissal hooks and card geometry so the exact same lookup
  // can be restored afterwards.  The caller-provided generation and the bound
  // route form a one-shot transaction: a stale release can never resurrect a
  // card belonging to an older lookup.
  bool SuspendForCapture(int64_t capture_generation);
  // |return_foreground|（可为 nullptr）：卡片收起期间主窗被临时拉到前台（截屏识字
  // 「制卡时框选截图」，反馈 6RETmKY1TH），放回卡片前先把前台交还给这个窗口——
  // 用户发起这次查词时正在用的程序。前台钩子会看到这次交还，登记成「本进程主动
  // 交还」放过它，不当成用户点了卡外。
  bool RestoreAfterCapture(int64_t capture_generation,
                           HWND return_foreground = nullptr);

  // 卡内改句子（拍板 7kbmnugTRi-window）：true = 记下此刻的前台、激活这张卡并把键盘
  // 交给 WebView2；false = 收回键盘、把前台交还给记下的窗口。返回卡片此刻是否持有键盘。
  // 平时的「卡片永不拿焦点」契约（WS_EX_NOACTIVATE + ActivationGuardProc）不变，只在
  // 这段窗口期放行。编辑期间前台真被别的窗口拿走（WM_ACTIVATE/WA_INACTIVE）才算失焦
  // 关卡；输入法候选窗不激活，点它不关卡。离屏 / 未上屏的卡片恒返回 false。
  bool SetTextInputActive(bool active);

  // Injects |popup_json| and calls window.renderPopup(). Cached until the
  // WebView2 finishes initial navigation if called too early.
  void RenderJson(const std::string& popup_json);

  // 手柄重设计 P5：把一枚 Dart 侧解析好的手柄动作转发进 host
  // (window.__globalLookupHost.gamepadAction)。动作名走实现里的白名单，
  // 绝不把任意字符串拼进 ExecuteScript；WebView 未就绪时静默丢弃
  // （手柄动作是瞬时输入，不做 pending 缓存）。
  void DispatchGamepadAction(const std::string& action, double dy);

  // BUG-5310 — app 外查词热键 / 手柄 / 鼠标侧键按下时，卡片在屏且卡片里有非空
  // 选区（host 经 overlaySelection 上报的 selection_present_）就由卡片接手：让 host
  // 把这段选区当作「点了释义正文」发一次 textSelected，走既有的嵌套查词链；返回
  // |done| 收到 true 表示 host 已发出嵌套查词，Dart 不再收卡、不再去抓前台程序的
  // 选区；false（没选区 / 卡片已收 / host 取不到可查的字）则照旧走前台抓取。
  // |done| 恰好调用一次：结果取自 host 脚本的返回值，不在脚本入队时就臆断接手。
  // 卡片窗口 WS_EX_NOACTIVATE、永不成为前台，前台抓取只会抓到底下程序里原来那个词。
  void LookupOverlaySelection(std::function<void(bool)> done);

  // review-gal-overlay-mine-fail: pushes the outcome of a BACKGROUND card write
  // (the popup only got "queued" and painted "added") into every card frame via
  // window.__globalLookupHost.settleQueuedMine -> popup.js
  // fushiSettleQueuedMine, so the card drops its "queued" mark and says the
  // failure reason in place -- the main-window toast is invisible over a
  // fullscreen game (BUG-1908). |json_literal| is a JS string literal (Dart
  // double-encodes it); anything else is dropped. No-op while the WebView is
  // not ready (the page holding the mark is gone).
  void SettleQueuedMine(const std::string& json_literal);

  // Resolves a deferred JS bridge promise. |json_value| is a JSON literal
  // (e.g. "\"file:///a.mp3\"", "true", "null") passed straight to
  // window.__fushiBridgeResolve(id, json_value). Used by the audio handlers,
  // whose real reply comes from the main Dart engine.
  void ResolveBridge(int64_t id, const std::string& json_value);

  void SetMediaResolver(MediaResolver resolver) {
    media_resolver_ = std::move(resolver);
  }
  void SetMessageCallback(MessageCallback cb) {
    message_cb_ = std::move(cb);
  }
  // TODO-1153 -- wires the native overlay-error reporter (see ReportOverlayError).
  void SetErrorCallback(ErrorCallback cb) {
    error_cb_ = std::move(cb);
  }
  // TODO-1233 -- wires the overlay-dismissed reporter (see HiddenCallback).
  void SetHiddenCallback(HiddenCallback cb) {
    hidden_cb_ = std::move(cb);
  }


  // 背景逐像素透明 — 仅 gal 卡片离屏实例开启：窗口用 WS_EX_NOREDIRECTIONBITMAP
  // 建、WebView2 走 composition controller + DirectComposition 视觉树，透明像素
  // 真透到桌面（背景全透 + 文字实心），取代整窗 LWA_ALPHA 的「文字一起变淡」。
  // 瞬态查词覆盖窗保持默认 false（windowed，行为一字不改）。必须在首次
  // ShowAt/PrewarmWebView（窗口 + WebView 创建）前设置。
  void SetCompositionMode(bool composition) { composition_mode_ = composition; }

  // 防截屏 — SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)：
  // 窗口对用户可见，但被排除在截图 / 录屏 / 屏幕共享捕获之外（内容不外泄）。
  // 记住 [block] 到 block_capture_，窗口重建（ForgetDeadWindow → 新 hwnd）后由
  // CreateWindowExW 之后的 ApplyBlockCapture() 自动重加。默认 false；Dart 控制器
  // 按 pref 置 true。
  void SetBlockCapture(bool block);

  // ── v14 游戏内查词（KiriKiri/KAGEX）：本窗当卡片的**像素来源** ──────────────────
  //
  // 词典卡片在游戏渲染树里显示，但像素仍由本窗出：注入侧只做几何传感与位图落地，
  // 分词/查词/排版/主题/17 语言全部留在这一份既有实现里（见
  // docs/specs/2026-08-10-kirikiri-ingame-lookup-plan.md §4.1）。所以这里加的不是
  // 第二个 WebView2，而是给**已有的离屏合成实例**开两个出口：取像素、喂输入。
  //
  // [ok]=false 时其余参数无意义。[clamped]=true 表示源画面比 max_width/max_height 大、
  // 已按左上角裁剪——上层据此知道卡片被切过，而不是默默投一张残帧出去。
  //
  // 为什么是 continuation 而不是 `bool CaptureBgra(out…)` 这种同步签名：
  // `ICoreWebView2::CapturePreview` 是异步 API，它的完成回调排在**本线程**的消息队列上。
  // 想同步等它就只有两条路——阻塞等待（队列永远派发不到那个回调，直接死锁）或就地泵
  // 消息（重入 WndProc / WebView2 内部状态机）。MediaResolver 当初就是为同一个理由做成
  // 异步的，这里照抄那套纪律。
  using BgraFrameCallback = std::function<void(
      bool ok, bool clamped, const std::vector<uint8_t>& bgra, uint32_t width,
      uint32_t height, uint32_t pitch)>;

  // 把当前离屏 WebView2 的内容取成契约规定的位图格式：
  // **BGRA8 / 直通（非预乘）alpha / 自顶向下 / pitch 恒为正**
  // （真相源是 voice_hook_ipc.h 的 v14 查词区注释）。写成预乘不会报错，只会让卡片
  // 半透明边缘发暗——所以格式不由这里"看着办"，由契约钉死。
  //
  // 回退路径：`CapturePreview`（JPEG/PNG 流）+ WIC 解码成 32bppBGRA。WebView2 的
  // composition controller 不暴露它私有 visual tree 的 texture/surface；RootVisualTarget
  // 也只接受宿主 visual，不能用自建 swap chain 读回 WebView 内容。交互主路因此直接把
  // composition HWND 贴到游戏客户区，只有该路径不可用时才走这里的压缩整帧回退。
  //
  // 必须在平台线程（本窗的消息循环线程）调用；continuation 也在该线程回调。
  void CaptureBgraAsync(uint32_t max_width, uint32_t max_height,
                        BgraFrameCallback done);

  // BUG-1833 — 把已渲染的 composition WebView 直接贴到目标进程的游戏客户区。
  // [anchor_*]/[view_*] 属于游戏 primaryLayer 像素域。目前仅在它与实际
  // 画布(view)按引擎的等比缩放+居中映射到客户区后直接呈现，放大运行的游戏也走这条路。
  // 卡片**不随画布缩放**：它保持自身物理像素，既不经画布重采样（这是它清晰的原因），
  // 也与台词浮窗同尺度；缩放 WebView viewport 才会触发重排，这里不做。
  //
  // 正因为卡片不再是画布单位，[anchor_x]/[anchor_y]（Dart 按画布尺寸排出来的卡片左上角）
  // 不能直接乘 scale 当屏幕位置用——那会让卡片离字形 (scale-1)×卡片高。所以贴附以
  // **字形矩形**为基准在屏幕空间重排，anchor 仅用于回退。
  bool RevealOverProcessClient(uint32_t pid, int32_t anchor_x,
                               int32_t anchor_y, uint32_t card_width,
                               uint32_t card_height, uint32_t view_width,
                               uint32_t view_height, int32_t glyph_x,
                               int32_t glyph_y, uint32_t glyph_w,
                               uint32_t glyph_h, uint32_t* out_client_width,
                               uint32_t* out_client_height,
                               int32_t* out_root_client_x = nullptr,
                               int32_t* out_root_client_y = nullptr);
  // BUG-2921 — [out_root_client_x]/[out_root_client_y]：根卡在游戏客户区里的真实左上角
  // （物理 px）。Dart 拿它把嵌套子卡的布局视口切到客户区域，子卡才排得进真实画面。

  // 把游戏侧转发来的一条 LookupInputSlot 喂给已有的 composition controller。
  // [kind] 取 voice_hook_ipc.h 的 kLookupInput*（0=move 1=leftDown 2=leftUp
  // 3=wheel 4=leave）；.cpp 里有 static_assert 钉住这组取值，契约改了编译期就红。
  // [x]/[y] 是**卡片局部坐标**（注入侧已减去 anchor），正好等于 WebView 客户区坐标。
  // [keys] 是 MK_* 位掩码。
  //
  // 只有 composition 实例能收：windowed WebView2 没有 SendMouseInput（输入靠它自己的
  // 子 HWND），而游戏内卡片根本没有对应的子窗口。所以游戏内查词的像素源实例**必须**
  // 先 SetCompositionMode(true)；否则本方法一律返回 false 而不是假装喂进去了。
  bool InjectLookupInput(uint32_t kind, int32_t x, int32_t y, int32_t wheel,
                         uint32_t keys);

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;
  // Closes the overlay when the user activates another window (alt-tab away).
  static void CALLBACK ForegroundHookProc(HWINEVENTHOOK hook, DWORD event,
                                          HWND hwnd, LONG id_object,
                                          LONG id_child, DWORD thread,
                                          DWORD time);
  // BUG-2788 — 平台线程上的 WH_CBT：否决 Chromium 在触摸时对卡片子窗的
  // SetFocus 连带激活卡片（见 window_activation_policy.h 的第 2 条路径）。
  static LRESULT CALLBACK ActivationGuardProc(int code, WPARAM wparam,
                                              LPARAM lparam);
  static void EnsureActivationGuard();
  // BUG-1048 — 处理钩子线程投递过来的「全局点击」消息（见 low_level_mouse_hook.h）：
  // 落在窗口外 -> 关闭浮窗；落在窗口内 -> 交给 web host 自己命中测试。跑在窗口线程，
  // 钩子线程只搬坐标，不碰任何 C++ 对象。
  // |consumed| = 钩子已把这一击从游戏输入流吞掉（BUG-2710 取证：吞了却不关卡 /
  // 不转发，就是一次被静默吃掉的点击）。
  void HandleGlobalClick(POINT screen_pt, bool inside_window, bool consumed);
  // BUG-1166 — 处理钩子线程投递过来的「落在卡片上的滚轮」（钩子已把它从输入流里
  // 吞掉，见 low_level_mouse_hook.h）。这里把它还原成一条真 WM_MOUSEWHEEL 交给
  // WebView2：composition 实例经 SendMouseInput，windowed 实例投给光标压着的
  // WebView2 子窗——两条路都是各自模式下 WebView 本来就在收输入的那条路。
  void HandleGlobalWheel(POINT screen_pt, const fushi::MouseHookWheel& wheel);
  // BUG-1166 — 带 Ctrl/Alt 的滚轮的落地点。修饰键过不了「合成 WM_MOUSEWHEEL」那道
  // 边界（Chromium 读 GetKeyState，合成消息不更新键状态表），所以把修饰键当数据交给
  // host JS 合成一条带显式 flag 的 WheelEvent，交由既有的 JS 监听按**用户绑定**判定
  // （Ctrl→缩放走 popupZoomFontStep 回 Dart；Alt→换词条留在 popup.js）。
  // C++ 只做传输，不复制任何绑定语义。
  void ForwardGlobalWheelToHost(POINT screen_pt,
                                const fushi::MouseHookWheel& wheel);
  LRESULT HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  int OffscreenX() const;
  // 离屏停放位是「建窗那一刻」的虚拟桌面右缘 + 200：显示拓扑变了（分辨率 / 缩放 /
  // 热插拔让桌面变宽），已显示未上屏（!revealed_）的停放窗就会落进屏幕，变成一块
  // 吞点击的不可见区域（BUG-2886）。按新拓扑重新停放；已上屏的卡片不动。
  void ReparkOffscreenIfParked();
  // TODO-867 P2: round the window corners to match popup.css's card radius.
  // BUG-749: when the host has reported per-shell rects (transient cascade
  // mode), the region is the UNION of those card rects instead of the full
  // window — the TODO-1345 reserved-floor window spans ~the whole work area,
  // and an opaque full-window region both paints a giant sheet and swallows
  // every click meant for the app below (next-word tap in the app beneath).
  void ApplyRoundedRegion();
  // BUG-749 — parses the host's {handler:'shellRects', args:['l,t,w,h;…']}
  // message (window-relative CSS px) and re-applies the window region.
  void SetShellRectsFromCsv(const std::string& body);
  // TODO-867 P3c E2: forward a global click (screen physical px) into the web
  // host as host CSS px relative to the window, so the host hit-tests its shells
  // and dismisses the appropriate layer (the host owns the shell geometry truth).
  void ForwardGlobalClickToHost(int screen_x, int screen_y);
  // BUG-2651 (issue #1581) — 覆盖窗带 WS_EX_NOACTIVATE、永不拿键盘焦点，卡片里的
  // 选区没法用系统路径复制：Ctrl+C 落到前台应用，WebView2 自带右键菜单又被置顶的
  // 卡片盖住。host 上报「卡片里有没有非空选区」，只在「有选区且卡片在屏」时临时
  // 注册 Ctrl+C 热键，命中后由 native 取选区写剪贴板；右键菜单改为本窗自己弹的
  // Win32 菜单（天然在置顶带之上）。
  void OnOverlaySelectionChanged(bool has_selection);
  // 收回键盘并把前台交还给 text_input_return_foreground_（前台此刻还在本卡时）。
  // 幂等；Hide 也经这里，否则藏掉一个前台窗口会让系统随便挑下一个。
  void EndTextInput();
  // 编辑期间前台被别的窗口拿走（由 WM_ACTIVATE 投递、出了激活流程再判）。
  void HandleTextInputFocusLoss();
  void UpdateCopyHotkey();
  void CopyOverlaySelectionToClipboard();
  void HandleContextMenuRequested(
      ICoreWebView2ContextMenuRequestedEventArgs* args);
  void ShowPendingContextMenu();
  void EnsureWindowClass();
  // Root fix: hwnd_ must be non-null IFF a LIVE window that is OURS exists.
  // External teardown (WebView2 runtime crash/update, owner destroy, any
  // DestroyWindow) left hwnd_ dangling-non-null, so ShowAt kept SetWindowPos-ing
  // a corpse instead of rebuilding -> the app-external lookup/panel window
  // "never came back without an app restart". OwnsLiveWindow() rejects a
  // destroyed handle (IsWindow) AND a handle recycled to another window
  // (GWLP_USERDATA != this); ForgetDeadWindow() drops such a handle + its dead
  // WebView2 proxies so the next ShowAt/PrewarmWebView rebuilds from scratch.
  bool OwnsLiveWindow() const;
  void ForgetDeadWindow();
  // Geometry epochs are monotonic within one routed host-document lifetime.
  // Equal values are retries; a lower (or legacy zero after epochs started)
  // request is stale and must not move the live HWND or acknowledge the host.
  bool BeginGeometryRequest(int64_t geometry_epoch);
  bool CommitPendingShellGeometry(int64_t geometry_epoch);
  void FinalizePendingShellGeometry(int64_t geometry_epoch,
                                    double clamp_dx_css = 0.0,
                                    double clamp_dy_css = 0.0);
  void ClearPendingShellGeometry();

  // Tear down the dismissal hooks (foreground WinEvent + low-level mouse) and
  // give up hook ownership if it is ours.
  //
  // BUG-1471: arming happens in Reveal()/RevealStack(), but disarming used to
  // live only in Hide() and the destructor. ForgetDeadWindow() — the path taken
  // when the HWND is destroyed under us — dropped every other resource and left
  // these armed, pointing at a dead HWND. The low-level mouse hook has a 1s
  // liveness re-arm timer, so that leak does not decay: it keeps a pure
  // pass-through hook alive on the chain forever. One funnel, two callers.
  void ReleaseDismissHooks();
  // Arms pass-through foreground + mouse hooks for pending desktop lookups
  // (idempotent; never registers overlay click-shield or consume owner).
  void ArmPendingDismissHooks();
  // BUG-1471 / BUG-2746 — the single rollback for a hook armed synchronously
  // before reveal when that reveal then fails (arm / wheel source not
  // acknowledged, SetWindowPos failed). Reveal and RevealStack share it.
  void RollBackRevealArm();

  /// 显示期间周期性重申置顶（BUG-1479）。
  ///
  /// 症状：gal 会话里查词卡被游戏盖住。**不是**独占全屏那条 OS 硬限制——那样
  /// LunaTranslator 也会中招，而用户实测 Luna 没有这个问题。真因是同一个置顶带内
  /// 「最后一次 SetWindowPos(HWND_TOPMOST) 的赢」：大量 galgame 自带「窗口置顶」
  /// 选项且会周期性重申，而我们**只在 Reveal/Resize 设一次、此后永不重申**。
  ///
  /// 工具条窗早就有这层兜底（hook_toolbar_window.cpp 的 Sync：「Still re-assert Z」），
  /// 查词卡漏了。这里补上同一条：本类所有实例都是置顶窗，无条件重申即可。
  void ReassertTopmost();
  void StartTopmostGuard();
  void StopTopmostGuard();
  // 防截屏 — 把 block_capture_ 应用到当前 hwnd_（SetWindowDisplayAffinity）。
  // 每次 CreateWindowExW 之后调用一次，故窗口重建（ForgetDeadWindow / 崩溃恢复）
  // 后依然按最后一次 SetBlockCapture 的值生效。No-op before the window exists.
  void ApplyBlockCapture();
  void EnsureWebView();
  // 背景逐像素透明（composition 模式）辅助：
  // InitCompositionDevice — 建 D3D11 + DComp 设备（无需 HWND），可在建窗前探测能力；
  //   失败即 composition_active_=false，回退 windowed（面板照常工作、只是不透明）。
  // EnsureCompositionTargetVisual — 为 hwnd_ 建 DComp target + 承载 WebView 的 visual。
  bool InitCompositionDevice();
  bool EnsureCompositionTargetVisual();
  // 建窗 ex-style（含 composition 能力探测）：composition_active_ 时带
  // WS_EX_NOREDIRECTIONBITMAP。ShowAt / PrewarmWebView 共用，避免两处重复。
  DWORD OverlayCreateExStyle();
  // 背景逐像素透明（composition）无子 HWND，鼠标消息直达本窗：把它们转发给
  // composition controller（SendMouseInput），否则透明面板点不动/滚不动。windowed
  // 瞬态窗的 WebView2 子窗自动收输入，不经此路径。
  void ForwardCompositionMouse(UINT message, WPARAM wparam, LPARAM lparam);
  // BUG-2770：触摸 / 触控笔的 WM_POINTER* 经 SendPointerInput 原样进 WebView2。
  // 返回 false（鼠标指针、非 composition、取不到指针信息）时调用方落回
  // DefWindowProc，由系统照旧提升成鼠标消息走 ForwardCompositionMouse。
  bool ForwardCompositionPointer(UINT message, WPARAM wparam);
  void RecoverDeadWebView(const std::string& replay_script);
  RouteContext RouteForMessage(const std::string& json) const;
  // TODO-1153 -- logs + reports an overlay WebView2 bring-up failure (never
  // swallows it) so the "app-external lookup shows no popup" cause is visible.
  void ReportOverlayError(const std::string& message, HRESULT hr);
  void ConfigureWebView();
  // BUG-1104 — 把「这个 HWND 当前的 DPI」推给 WebView2 控制器（BoundsMode /
  // ShouldDetectMonitorScaleChanges / RasterizationScale）。composition 与
  // windowed 两条创建路径、以及 WM_DPICHANGED 都只走这一个入口，两条路径的
  // DPI 行为因此不可能再漂开。
  void ApplyDpiScale();
  std::wstring LoadAdapterScript() const;
  // TODO-867 P3c — reads global_lookup_host.js for top-level injection.
  std::wstring LoadHostScript() const;
  // 2026-08-23 弹窗观感 — 投影同步单漏斗：锚窗每次 WM_WINDOWPOSCHANGED
  // （移动/缩放/显隐/置顶重申都会经过）+ shellRects 更新 + Hide 显式调用。
  // 投影可见性 = revealed_ && visible_（离屏渲染/预热/gal 采集面绝不带影）；
  // 模态 resize 循环中（resizing_）几何脏时不重画只隐藏，防拖拽掉帧。
  void SyncShadow();
  void CancelCaptureSuppression();
  bool CaptureRouteIsCurrent() const;

  HWND hwnd_ = nullptr;
  HWINEVENTHOOK foreground_hook_ = nullptr;
  // SetOutsideClickConsumeOwner 记下的游戏 HWND；Reveal/RevealStack 据此选择
  // 同步吞点击 Arm，Hide() 清空。只对本实例（普通桌面 route）生效。
  HWND pending_outside_click_owner_ = nullptr;
  // BUG-1048 — 本实例是否已让钩子线程装上 WH_MOUSE_LL（钩子本身不再由本线程持有）。
  // 仍是**每实例**标志：常驻剪贴板面板从不 arm，它的 Hide() 也就不会卸掉瞬态查词
  // 覆盖窗的点击外关闭。
  bool mouse_hook_armed_ = false;
  static GlobalLookupWindow* s_hook_owner_;
  static HHOOK s_activation_guard_hook_;
  // 本实例正主动抢前台（自绘右键菜单）：ActivationGuardProc 只放行这一窗口期。
  bool self_activation_allowed_ = false;
  bool visible_ = false;
  // Pins only suppress implicit dismissal for this desktop lookup.
  bool lookup_pinned_ = false;
  bool revealed_ = false;
  bool capture_suppressed_ = false;
  bool capture_was_window_visible_ = false;
  int64_t capture_generation_ = 0;
  RouteContext capture_route_;
  // The galgame capture surface is intentionally never "visible" in desktop
  // semantics, but a rendered off-screen card still owns a live popup session
  // whose JS dismiss must notify Dart and hide the in-game bitmap.
  bool offscreen_active_ = false;
  int pending_x_ = 0;
  int pending_y_ = 0;
  // BUG-1835 — direct gal composition geometry. bbox dx/dy are in the same
  // primaryLayer/WebView physical-pixel domain as the root anchor. The current
  // visible union starts at root+bbox; caching the root lets nested growth move
  // the HWND in place without recomputing an anchor from the larger union.
  bool direct_process_client_active_ = false;
  HWND direct_game_hwnd_ = nullptr;
  int32_t direct_root_anchor_x_ = 0;
  int32_t direct_root_anchor_y_ = 0;
  int32_t direct_bbox_dx_ = 0;
  int32_t direct_bbox_dy_ = 0;
  uint32_t direct_view_width_ = 0;
  uint32_t direct_view_height_ = 0;
  // 上一次 present 时字形在**游戏客户区局部**坐标系下的屏幕矩形。嵌套 resize 要维持
  // 同一贴附基准，否则卡片会在同一次查词里跳位。有效性由 direct_glyph_valid_ 表达，
  // 不用 0 兼作「没有」——字形完全可能落在客户区原点。
  bool direct_glyph_valid_ = false;
  double direct_glyph_left_ = 0.0;
  double direct_glyph_top_ = 0.0;
  double direct_glyph_width_ = 0.0;
  double direct_glyph_height_ = 0.0;
  // BUG-2921 — 贴字形的是**根卡**，不是整个 union。本次查词首次直连上屏时只有根卡
  // （union == 根卡），记下根卡在 host window-local 坐标里的左上角与宽度；之后每次
  // present / 嵌套 resize 都先按根卡尺寸贴字形，再用 bbox 偏移推出 union 原点。
  // 拿 union 尺寸去贴字形会在子卡出现时把根卡整体挪走（翻到字形下方再被夹回），
  // 子卡顶部随之越出客户区被裁。高度取 Dart 每次随 revealStack 带来的根卡实测高度，
  // 根卡因尾批词典长高时仍贴着字形那条边。
  void ResetDirectRootPin();
  bool direct_root_pin_valid_ = false;
  int32_t direct_root_local_left_ = 0;
  int32_t direct_root_local_top_ = 0;
  int32_t direct_root_width_ = 0;
  int32_t direct_root_height_ = 0;
  bool webview_ready_ = false;
  // Fushi bridge lock（docs/specs/2026-10-23-dictionary-script-sandbox.md）。
  // 锁定方是 popup 文档，但它的消息一律经宿主 global_lookup_host.js 由顶层文档
  // 转发，所以原生这里看到的 Source 永远是宿主文档 URL。令牌空 = 未锁定（旧行为）；
  // 锁定后只认带令牌、Source == 锁定时宿主文档的消息。顶层新文档
  // （ContentLoading）与 ConfigureWebView 重建时清空。
  std::string bridge_lock_token_;
  std::wstring bridge_lock_source_;
  void HandleBridgeLockRequest(const std::wstring& source);
  // 锁定后校验 + 剥掉令牌字段（不把令牌转给 Dart / 日志）。返回 false = 丢弃。
  bool AuthorizeLockedBridgeMessage(const std::wstring& source,
                                    std::string* body);
  // TODO-1268 (BUG-693): a dead-surface rebuild is in flight; renders
  // cache into pending_json_ until NavigationCompleted re-arms
  // webview_ready_.
  bool recovering_ = false;
  // Phase C（弹窗尺寸精细化 2026-07-13）— 用户正拖右下角 grip 调整窗口尺寸（在
  // WM_ENTERSIZEMOVE..WM_EXITSIZEMOVE 之间为 true）。瞬态覆盖窗平时按 shell 卡矩形
  // 裁剪窗口区域（BUG-749 gap click-through），裁剪区不随窗口增大 → 拖拽看不到窗口
  // 变大；resize 期间 ApplyRoundedRegion 改用整窗区域，让窗口可见地随拖拽增长，结束
  // 复原 shell 裁剪。面板实例 shell_rects_css_ 为空，此标志对它无副作用。
  bool resizing_ = false;
  // Phase C（2026-07-14）— 拖拽起始（WM_ENTERSIZEMOVE 那刻）的窗口物理尺寸。瞬态覆盖
  // 窗恒比可见卡片大一截（reserve-to-edge 级联余量），故 WM_EXITSIZEMOVE 回报「起始+结束」
  // 两个尺寸，Dart 用二者之差（恒定余量抵消）折算 overlay 增量——绝对窗口尺寸会把余量算
  // 进去导致尺寸暴涨/卡片甩边（乱跳）。0 = 未在拖拽。
  int resize_start_w_ = 0;
  int resize_start_h_ = 0;
  /// 置顶重申定时器 id（0 = 未起）。见 [ReassertTopmost]。
  UINT_PTR topmost_guard_timer_ = 0;
  // 防截屏当前请求值（真相源是 Dart pref；窗口重建后 ApplyBlockCapture 用它重加）。
  // 默认 false：Dart 控制器按 pref 置 true。
  bool block_capture_ = false;
  // 背景逐像素透明模式（仅 gal 卡片离屏实例）：composition controller + DirectComposition。
  // 默认 false=windowed（瞬态窗与历史行为一字不改）。见 SetCompositionMode。
  bool composition_mode_ = false;
  // composition_mode_ 请求下 DComp 设备真的建起来了才为 true：任何 D3D11/DComp/
  // composition controller 创建失败都回退 composition_active_=false（windowed），
  // 窗口永不因透明改造而黑屏/崩溃（graceful degrade，只是不透明）。窗口样式、
  // controller 分支、WM_SIZE 都以 composition_active_（而非 _mode_）为准。
  bool composition_active_ = false;
  std::wstring window_title_ = L"Fushi Lookup";
  // WebView2 profile folder leaf under %LOCALAPPDATA%（见 OverlayUserDataFolder）。
  const std::wstring user_data_leaf_ = L"GlobalLookupWebView2";
  std::wstring popup_assets_dir_;
  std::string pending_json_;
  RouteContext route_context_;
  bool route_context_bound_ = false;
  fushi::global_lookup::RevealState reveal_state_;
  int64_t latest_geometry_epoch_ = 0;
  // BUG-749 — host-reported shell rects (window-relative CSS px, one
  // {l,t,w,h} per card). Non-empty only on the transient cascade instance
  // (the panel host short-circuits measureAndReport and never posts them).
  // Cleared on Hide()/ForgetDeadWindow() so a fresh lookup re-posts.
  std::vector<std::array<double, 4>> shell_rects_css_;
  // shellRects arrives before its matching HWND resize. Keep the announced
  // region separate from the last committed shadow geometry so SetWindowRgn's
  // synchronous WM_WINDOWPOSCHANGED cannot raster the new cards against the old
  // (often much larger) window bounds.
  bool shell_geometry_pending_ = false;
  int64_t pending_shell_geometry_epoch_ = 0;
  std::vector<std::array<double, 4>> pending_shell_rects_css_;

  wil::com_ptr<ICoreWebView2Environment> env_;
  wil::com_ptr<ICoreWebView2Controller> controller_;
  wil::com_ptr<ICoreWebView2> webview_;

  // 背景逐像素透明（composition 模式）COM 对象。composition_active_ 时才创建。
  wil::com_ptr<ID3D11Device> d3d_device_;
  wil::com_ptr<IDCompositionDevice> dcomp_device_;
  wil::com_ptr<IDCompositionTarget> dcomp_target_;
  wil::com_ptr<IDCompositionVisual> dcomp_visual_;
  wil::com_ptr<ICoreWebView2CompositionController> composition_controller_;
  // composition 模式下 WebView2 请求的光标（add_CursorChanged 回调更新）；
  // WM_SETCURSOR 据此 SetCursor，让 hover 链接/文本时光标形状正确。
  HCURSOR composition_cursor_ = nullptr;

  // BUG-2651 — host 最近一次上报的「卡片里有非空选区」；不随 Hide 清零（host 只在
  // 变化时上报），热键是否注册由 UpdateCopyHotkey 按「有选区 && IsShowing()」推导。
  bool selection_present_ = false;
  bool copy_hotkey_registered_ = false;
  // 自绘右键菜单的模态循环进行中：全局点击钩子此时不得把点在菜单上的那一下当成
  // 「点卡外」关卡。
  bool context_menu_active_ = false;
  // 本进程主动把前台交还给的那个窗口（为弹菜单临时抢前台后交还，BUG-2651；
  // 卡内改完句子后交还；截屏识字框选完把前台还给原程序，反馈 6RETmKY1TH）；前台钩子看到它回来时不关卡。
  HWND expected_foreground_return_ = nullptr;
  // 卡内改句子进行中，以及改完要把前台交还给谁。
  bool text_input_active_ = false;
  HWND text_input_return_foreground_ = nullptr;
  wil::com_ptr<ICoreWebView2ContextMenuRequestedEventArgs>
      pending_context_menu_args_;
  wil::com_ptr<ICoreWebView2Deferral> pending_context_menu_deferral_;

  // 2026-08-23 弹窗观感 — 伴随投影窗（每实例一个：瞬态查词窗按 shellRects
  // 逐卡画影，面板整窗一影）。生命周期随本实例；显隐由 SyncShadow 驱动。
  LookupShadowWindow shadow_;

  MediaResolver media_resolver_;
  MessageCallback message_cb_;
  ErrorCallback error_cb_;
  HiddenCallback hidden_cb_;
};

#endif  // RUNNER_GLOBAL_LOOKUP_WINDOW_H_
