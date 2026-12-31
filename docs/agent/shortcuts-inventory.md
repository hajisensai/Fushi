# Fushi 快捷键清单（TODO-048a 统计）

> **2026-11-29 增补（标记刚才卡了）：** global scope 新增 `globalMarkJank`（`global_mark_jank`），默认桌面
> Ctrl + Shift + J（macOS ⌘⇧J），手柄留空；执行体是卡顿黑匣子 `markJankFromUser`
> （`diagnostics/jank_black_box.dart`），经 `runGlobalCommandAction` 与「打开待发卡片」同一条路，总是认领。
> 守卫 `test/shortcuts/global_mark_jank_shortcut_test.dart` 核全部 scope 默认表不撞键。手机上没有键盘时点状态监测
> 悬浮小窗的读数块也是同一个动作。

> **2026-11-27 增补（打开待发卡片）：** global scope 新增 `globalOpenPendingCards`（`global_open_pending_cards`），
> 三平台默认空绑定（用户拍板，应用内反馈 OElRvCndxk），不在播放器 / 阅读器工具栏放常驻按钮。全屏 / AI 助手 / 待发卡片
> 三个「直接做一件事」的 global 动作收口到 `runGlobalCommandAction`（`shortcuts/global_navigation.dart`）；桌面手柄
> 以前只经页面 Actions 派发、到不了 app 根的键事件处理器，这三个动作绑在手柄上按了没反应，现在由
> `GamepadService.runGlobalCommand`（main.dart 装上）兜底（BUG-5556）。

> **2026-11-24 增补（音乐推荐页刷新）：** home scope 新增 `musicRecommendRefresh`（`music_recommend_refresh`），
> 默认 Ctrl + R（macOS ⌘R），移动端无键盘绑定。执行体是音乐「推荐」（在线）Apple 布局的键事件节点
> （`music/apple/apple_music_recommend_layout.part.dart`，只在 Apple 外壳生效；焦点在推荐页内时命中即重载全部来源，
> 与下拉刷新 / macOS 工具栏刷新键同一件事）。M3E 推荐页不接（刷新在各来源段头）。

> **2026-11-24 增补（库页网格缩放）：** home scope 新增 `libraryGridZoomIn` / `libraryGridZoomOut`
> （`library_grid_zoom_in` / `_out`），默认 Ctrl + = / 小键盘 +、Ctrl + − / 小键盘 −（macOS ⌘），移动端无键盘绑定。
> 执行体是库页网格外的 `LibraryGridZoom`（`library_layout/library_grid_zoom.dart`，只在 Apple 外壳生效，与双指 /
> 触控板捏合、macOS 工具栏滑杆同一件事：写回 `library_grid_columns`）；挂在首页键事件节点之下、先于 home 页派发。

> **2026-11-08 增补（Linux Wayland 全局热键）：**
>
> - `globalExternal` 三个动作的 OS 注册收口到 `GlobalHotKeyBackend`（`lib/src/shortcuts/global_hotkey_backend.dart`）：
>   Windows / macOS / Linux X11 走 `NativeGlobalHotKeyBackend`（hotkey_manager，X11 即 keybinder，行为不变）；
>   Linux **Wayland 桌面**（按 `XDG_SESSION_TYPE` / `WAYLAND_DISPLAY` 判，不看 GTK 后端——Flatpak 钉了
>   `GDK_BACKEND=x11` 但桌面仍是 Wayland）走 XDG GlobalShortcuts portal（`portal_global_hotkey_backend.dart` +
>   `global_shortcuts_portal.dart`）。
> - portal 下按键归桌面：注册表里的键盘绑定只作 `preferred_trigger` 提示，桌面可能弹窗让用户确认 / 改键，之后改键在
>   系统设置里。设置页 `globalExternal` 的「键盘」视图在 Wayland 上换成 `GlobalHotKeyPortalPanel`：显示桌面回报的
>   实际触发键、portal 缺失 / 对话框被取消 / 会话被关等原因，以及「在系统设置中修改」（portal v2 `ConfigureShortcuts`）
>   或文字指引；手柄 / 鼠标视图不变。
> - 热键不再依附查词卡覆盖窗：Wayland 会话没有覆盖窗时照样注册；选中文本查词改落到主窗查词页
>   （`queueExternalLookup`），没取到选区就打开查词页；截屏识字需要覆盖窗，没有时不向 portal 声明。
>   Flatpak（XWayland 下 GTK 走 X11）有覆盖窗，所以三个动作都向 portal 声明、查词仍出卡片。
> - portal 会话生命周期：客户端按 `NameOwnerChanged` 跟踪 `org.freedesktop.portal.Desktop` 的属主——portal 进程
>   崩溃 / 重启时，未应答的 Request 以 `PortalFailure.aborted` 结束、该进程的会话按「已关闭」上报（旧进程不会发
>   `Closed`），之后只认新属主的信号；退出时 `dispose` 先 `abortPendingRequests()` 结束挂着的绑定对话框请求，再关会话
>   与连接，不让退出步骤卡到超时。
> - portal 缺 GlobalShortcuts（GNOME < 48、wlroots、Gamescope）而 GTK 跑在 XWayland 上（Flatpak、Steam 游戏模式启动脚本
>   都钉 `GDK_BACKEND=x11`）时，`FallbackGlobalHotKeyBackend` 把热键交回 X11 keybinder（`portalShouldFallBackToX11Grab`）：
>   X11 客户端（XWayland / Gamescope 下的游戏）有焦点时照样能触发，这是 portal 后端出现前这些会话本来就有的能力，不报
>   「不支持」。设置页跟随实际后端：回落后键盘视图回到应用内录键。原生 Wayland GTK 上 X11 抓键看不到任何按键，不回落。
> - 守卫 / 测试：`test/shortcuts/portal_global_hotkey_backend_test.dart`、`fallback_global_hotkey_backend_test.dart`、`global_shortcuts_portal_dbus_test.dart`（仅 Linux）、
>   `test/lookup/global_hotkey_backend_wiring_test.dart`、`test/pages/global_hotkey_portal_panel_test.dart`。

> **2026-11-08 增补（手柄查词模式 / 副屏面板驱动，副屏 S6；键位以 2026-11-22 统一为准）：**
>
> - `ControllerLookupMode`（`lib/src/second_screen/input/`）排在**一切页面分派之前**：桌面在
>   `GamepadService._dispatchButton`，Android 在 `FocusManager` 早期按键处理器
>   （`interceptNativeControllerLookupKey`）。进入方式是设备本地偏好 `controller_lookup_style`
>   （设置「通用 › 键盘与手柄」：按住 L1 / Select 切换 / 关）。**未设时一律按住 L1**（单屏也是，
>   原来单屏默认关）。
> - 查词模式内的键位是 `controllerLookup` scope 的注册表动作，**全部可在快捷键设置里改键**（进入模式的键
>   不进注册表）。默认：十字键 ←/→ 按词 / 字、↑/↓ 换行；L3 切换按词 / 按字；右摇杆 ←/→ 选区右端 −1/+1 字；
>   X 制卡；Y 发音；RT / LT 下 / 上一词条；A 进入结果；B 先关结果、再退出模式。**停下即查**（光标停到新位置
>   自动查词，不再先按 A）。结果去副屏「查词」页，副屏不在时走页内弹窗。
> - 右摇杆左 / 右是新的可绑定虚拟键 `RS←` / `RS→`（`gameButton15` / `gameButton16`），桌面由轮询器横轴
>   边沿检测，Android 由 `GamepadTriggerKeySynthesizer` 合成；只有查词模式消费。
> - 副屏伴侣在用时**按住 R1** = 十字键 / 左摇杆 / A / B 驱动副屏面板的焦点（其它键吞掉），松开回到上屏。
> - 行为变化：L1（有查词目标时）与 R1 的**轻点**改在**松开**时按原绑定补发（按住期间没有别的输入才算轻点）。
>   阅读器 RB/LB 翻页等因此在松开时触发。

> **2026-11-22 增补（手柄查词统一）：** 设计见 `docs/specs/2026-11-22-gamepad-lookup-unification-design.md`。
>
> - 删掉视频整句扫词动作 `videoLookupNextWord` / `videoLookupPrevWord`（旧持久化 key
>   `video_lookup_next_word` / `video_lookup_prev_word` 加载时忽略）。
> - `videoEnterCaret` / `readerEnterCaret` / `readerLookupAtCursor` 去掉手柄通道，只剩键盘（已存的自定义手柄
>   绑定失效且不再显示）。手柄查词只有查词模式这一条路。
> - 单屏默认按住 L1 带来的行为变化见上条：L1 轻点改在松开时补发。不想要的用户改成「Select 切换」或「关」。
>
> **2026-11-23 增补（拍板台 pr4141a）：** 阅读器整句扫词 `readerLookupNextWord` / `readerLookupPrevWord`（拍板台
> 5H922XeDHM，PR #4130）同样删除，键盘 / 手柄 / 鼠标 / 弹窗回传 / 歌词键桥通道一并去掉；旧持久化 key
> `reader_lookup_next_word` / `reader_lookup_prev_word` 加载时忽略（`kRetiredShortcutActionKeys`）。

> **2026-11-08 增补（视频页逐句学习工具，副屏 S6）：**
>
> - 新增三个 video scope 动作：`videoReplayCueThenPause`（重播当前句并在句尾暂停，默认
>   Ctrl+Shift+R）、`videoToggleAutoPauseAtCueEnd`（开关「每句播完自动暂停」，默认 Ctrl+Shift+P）、
>   `videoToggleAbLoop`（A-B 循环三态：标 A → 标 B 开始循环 → 清除，默认 Ctrl+Shift+B）。macOS 表
>   自动换成 ⌘⇧R / P / B；**手柄留空**（video scope 手柄键位已占满，手柄用户走副屏视频面板的
>   「逐句学习」区或自配）。持久化 key 依次为 `video_replay_cue_then_pause` /
>   `video_toggle_auto_pause_at_cue_end` / `video_toggle_ab_loop`。全新动作不在老快照里，直接取默认，
>   不需要 schema 迁移。
> - 状态归 `VideoPlayerController`：自动暂停与「重播本句」走同一套句尾暂停判定；循环当前句开着时
>   自动暂停让位；A-B 只在自然播放越过 B 时回到 A，显式 seek / 拖进度条撤武装，换片作废。开关类
>   动作在画面左上 OSD 报新状态。网页视频页不接线（默认 no-op）。
> - 副屏视频面板「逐句学习」区另有「循环当前句 ×1 / ×2 / ×3 / ×5 / 无限」（`startCueLoop(times:)`，
>   与 `videoToggleLoopCurrentSubtitle` 同一个循环模式），没有对应快捷键。

> **2026-11-01 增补（焦点导航进快捷键体系，反馈 bjPjRHsaUy）：**
>
> - 设置页新分组「焦点导航」= 原 `gamepad` scope（枚举名与动作名 `dpadUp/Down/Left/Right`、
>   持久化 key `dpad_*` **冻结**，操作目录 / MCP 按名字收发）。四个移焦动作开放键盘通道，
>   默认键盘 = 裸 ↑/↓/←/→、手柄 = dpad 四向；新增 `focusActivate`（确认，默认 Enter / 手柄 A）。
>   默认值就是改造前的硬编码键，行为不变；schema v15 给老快照补上方向键（只换键盘）。
> - 「返回」不另设动作，仍是 universal 的 `globalBack`（设置页分组「返回·退出」）。
> - 优先级：焦点导航是**兜底** scope——页面 scope（阅读器翻页 / 有声书上下句 / 视频 seek …）先解析，
>   页面没占用的键才落到焦点导航（键盘：`global_navigation.dart` 的 `_handleGlobalFocusNavigation`，
>   排在 `globalBack` 之后；手柄：`GamepadService._dispatchButton`，排在页面 Actions / 弹窗 / 滚页 /
>   B 返回之后，任何按钮都能绑）。所以要在 ←/→ 被句子导航占用的页面移焦，给焦点导航加一枚
>   页面没占用的备选键。
> - 设置页「焦点导航」分组顶部有两个**默认关闭**的一键预设开关：WASD、Shift+方向键（追加为
>   备选键，不替换方向键）。W/A/S/D 在视频页仍是 seek / 截图，Shift+←/→ 在音乐页仍是 ±5 秒。
>   音乐全屏播放页 / 歌词页另有 `musicPlayer` scope（拍板台 vo1KPp0_Rh）：裸 ←/→ 默认 ±5 秒，
>   页面键先于焦点导航解析；曲库页只解析 `music`，裸方向键仍是网格移焦。
> - 文本框持焦时，用户另加的移焦 / 确认键一律放行（WASD 照常打字、Shift+方向键照常扩选）；
>   裸方向键仍是既有契约（实验焦点导航关 → 框架 `DirectionalFocusIntent`；开 → 受管控件门 +
>   单行框逃逸）。裸 Enter / 手柄 A 的确认仍由框架完成（wrapper 不重复激活）。
> - 守卫：`fushi/test/shortcuts/focus_navigation_shortcuts_test.dart`。

> **2026-10-27 增补（视频页，反馈 Dbd86l4kA- / _Eb0txdN4H / Ix4j5SKUth）：**
>
> - 「重播当前句」`videoReplayCurrentSubtitle`（R / 手柄 LT）与「重播上一句」
>   `videoReplayPreviousSubtitle`（Shift+R）**一律起播**：暂停态按下也开始播放
>   （`VideoPlayerController.playFromCue` / `playFromPreviousCue`）。「上一句 / 下一句字幕」
>   仍只跳不播。浏览器扩展「重播本句」同口径。
> - 新增 `videoCopyCurrentSubtitle` / `videoCopyCurrentSecondarySubtitle`（复制当前台词，
>   主 / 副字幕）与 `videoToggleLoopCurrentSubtitle`（循环当前句开关），三者**默认空绑定**，
>   在快捷键设置页与屏幕自定义按钮里由用户自配（反馈提议的 Ctrl+C / Ctrl+Shift+C / Ctrl+R
>   不设为默认）。

> **2026-12-25 增补（视频页，拍板 3g6YdW5W91-rest）：** 新增 `videoOpenSubtitleBrowser`（打开 / 收起全屏字幕
> 浏览器），默认空绑定，由用户自配；返回上一级先收制卡卡片、再收浏览器。

> ⚠️ **2026-08-02 增补：「返回上一级」已统一，本文与之冲突的行以本段为准。**
>
> Esc / Alt+← / 手柄 B 现在全部绑在**唯一一个**可改键动作
> `ShortcutAction.globalBack`（新 `ShortcutScope.universal`，设置页分组「返回·退出」）
> 上，退出书籍 / 退出漫画 / 退出视频 / 退出设置页 / 关闭词典弹窗共用它。
> 每个表面在自己 scope 未命中后**兜底解析** universal，再按各自阶梯执行：
> 阅读器与漫画「有词典先关词典，否则退出」，视频「控件编辑 → 字幕列表 → 剧集列表
> → 侧栏 → 沉浸锁 → 全屏 → 浮层 → 退页」，其它页 `maybePop`。
>
> 随之删除的动作：`readerExitBook`（原 Ctrl+W）、`videoEscape`（原 Esc）；
> `readerDismissDict` / `mangaDismissDict` 降级为**默认空绑定**的可选动作
> （「只关词典、不退出」，典型用法是绑鼠标侧键）。`global_navigation.dart` 里那条
> **硬编码 Escape**（旧 `_handleGlobalEscape`）已并入注册表驱动的 `_handleGlobalBack`，
> 现在改键真的能改。schema v7 → v8 迁移见 `shortcut_registry.dart`，
> 不变式守卫见 `test/shortcuts/universal_back_test.dart`。
>
> 生成：2026-06-11，base develop@d94197419。本文件是「当前实际生效的快捷键 + 手柄
> + 鼠标绑定」的盘点，供 TODO-048（统计并优化快捷键）使用。**本清单只统计，不改任何
> 绑定行为**；发现的冲突/重复/缺失列在末尾「待优化」，改绑定属行为变更，须用户确认。
>
> 快捷键分两类来源：
> 1. **可配置注册表**（`ShortcutAction` + `ShortcutDefaults` + `FushiShortcutRegistry`，
>    用户可在「快捷键设置」页改键）—— reader / home / global / audiobook 四个 scope。
> 2. **硬编码**（视频播放器、全局 Esc/方向键焦点、有声书 Space 覆写、阅读方向翻页覆写）
>    —— 不进注册表，用户改不了。

---

## 1. 可配置注册表（桌面默认，`shortcut_defaults.dart` `_desktop`）

> macOS 把所有 `Ctrl` 自动换成 `Cmd`（`_macOS`）；移动端只保留手柄/鼠标绑定，去键盘
> （`_mobile`）。下表是桌面键盘 + 手柄默认值。

### reader scope（阅读器页面解析 reader + audiobook）

| Action | 键盘默认 | 手柄默认 | 功能 |
|---|---|---|---|
| readerPageForward | PageDown / → / ↓ / Space | RB, D-pad右 | 下一页 |
| readerPageBackward | PageUp / ← / ↑ / Shift+Space | LB, D-pad左 | 上一页 |
| readerToggleChrome | M | Y | 切换底栏 |
| readerDismissDict | ~~Esc~~ →（无默认，见顶部增补） | — | 只关词典弹窗，绝不退出 |
| globalBack（universal） | Esc / Alt+← | B | 返回上一级：有弹窗关弹窗，否则退出书 |
| readerToggleBookmark | Ctrl+D | X | 切换书签 |
| readerToggleFurigana | （无键盘默认） | R3 | 切换振假名 |

### home scope（首页解析 home + global）

| Action | 键盘默认 | 手柄默认 | 功能 |
|---|---|---|---|
| homeTabBooks | Ctrl+1 | — | 跳「书架」tab |
| homeTabDict | Ctrl+2 | — | 跳「查词」tab |
| homeTabSettings | Ctrl+3 | — | 跳「设置」tab |
| homeTabPrev | （无键盘默认） | LT | 上一个 tab |
| homeTabNext | （无键盘默认） | RT | 下一个 tab |
| homeFocusSearch | Ctrl+F | Y | 聚焦搜索框 |

### global scope（非阅读器页通用）

| Action | 键盘默认 | 手柄默认 | 功能 |
|---|---|---|---|
| globalBack | Alt+← | —（手柄留空，避免被 reader B 遮蔽） | 返回上一级 |
| globalScrollPageDown | PageDown | RB | 整页下滚（0.9 viewport） |
| globalScrollPageUp | PageUp | LB | 整页上滚 |
| globalScrollLineDown | ↓ | — | 单步下滚（0.15 viewport；焦点在真实控件上且下方有几何目标时让给焦点导航） |
| globalScrollLineUp | ↑ | — | 单步上滚（同上） |
| globalScrollToBottom | End | — | 滚到底 |
| globalScrollToTop | Home | — | 滚到顶 |
| globalOpenAiAssistant | Ctrl+J（macOS ⌘J） | — | 呼出 AI 助手浮层（带当前悬浮球场景上下文；AI 模块关着时不响应、照常冒泡）。执行体在 app 根 `wrapWithGlobalNavigation`，三通道（键盘 / 手柄 / 鼠标）共用 `openAiAgentFromShortcut` |
| globalOpenPendingCards | —（默认不绑） | — | 打开「待发卡片」列表（应用内反馈 OElRvCndxk）。与「已加入待发队列」提示上的「查看队列」同一个落点 `openPendingMinesPage`（已在栈顶不再叠一份）。执行体 `runGlobalCommandAction`：app 根 `wrapWithGlobalNavigation`（键盘 / Android 手柄键事件 / 鼠标）+ 桌面手柄 `GamepadService.runGlobalCommand` |

> 页面滚动六件套（2026-09-12）：键盘 / 手柄 / 鼠标三通道共用执行体
> `shortcuts/page_scroll_shortcuts.dart`，目标解析唯一入口
> `FushiFocusScroll.resolveActivePageScrollable`——焦点最近纵向 Scrollable →
> `PageScrollRegistry` → 焦点的 `PrimaryScrollController` → **零登记兜底**：从
> Navigator 当前路由子树里找第一个可见、可滚的纵向 Scrollable（剪掉非当前路由 /
> Offstage / IndexedStack 非当前 child / 滑到屏幕外的 PageView 页）。三级都要求
> 滚动视图属于**当前**路由，避免 Home/End 打到被阅读器或对话框盖住的书架上。
> 文本框聚焦时六个键一律放行；解析到但当前页没有可滚的 Scrollable 时返回 ignored
> （对话框里的 ↓ 仍由框架把焦点 bootstrap 到首个按钮）。reader / manga / video
> 三页在自己的 scope 先消费 PageUp/PageDown/↑/↓，global 只兜它们没绑的键。

### audiobook scope（有声书激活时，在 reader scope 之后解析）

| Action | 键盘默认 | 手柄/鼠标默认 | 功能 |
|---|---|---|---|
| audiobookPlayPause | Ctrl+Space | L3（手柄） | 播放/暂停 |
| audiobookNextSentence | Ctrl+→ | —（RB/LB 已被 reader 翻页占用会被遮蔽） | 下一句 |
| audiobookPrevSentence | Ctrl+← | — | 上一句 |
| audiobookSeekToClickedSentence | — | 鼠标中键（位置型，走 onPointerSeek） | 点句跳转并播放（EPUB 书与纯转录合成书一致；左键 / 单击只查词。触屏无中键：长按句子 → 选区操作条「从此句播放」） |

> 解析优先级的唯一登记处是 `shortcut_surface.dart` 的 `ShortcutSurface.layers`（分派
> 计划单表）：页面用 `FushiShortcutRegistry.resolve(surface, input)` 解析、谓词查询用
> `triggers(action, input)`，设置页冲突检测 `findConflict` 读同一张表。reader 页按
> `[reader, audiobook, universal]` 自解析，home 页按 `[home, universal, global]`；没消费
> 的键再经查词弹窗手柄覆盖层（弹窗可见时）落到 app 根兜底。同一物理键在一个界面里只
> 会触发一个，下层动作被遮蔽——默认值刻意给被遮蔽位置留空（如 audiobookNextSentence
> 不绑 RB/LB），确属设计的遮蔽登记为 `ScopeLayer.intentionalShadows`；用户改出未登记的
> 遮蔽时设置页报冲突。

---

## 2. 硬编码快捷键（不进注册表，用户改不了）

### 2a. 视频播放器（`video_player_shortcuts.dart` `buildVideoPlayerShortcuts`）

> **这一节属 TODO-048b（视频组）的优化对象，本任务只统计不改。** 当前是 asbplayer 风格
> 硬编码键，CallbackShortcuts 安装在 video 页（`video_fushi_page.dart:1697`）。

| 键 | 功能 |
|---|---|
| Space / P / MediaPlayPause | 播放暂停切换 |
| MediaPlay / MediaPause | 播放 / 暂停 |
| ← / A / J | 时间后退（seekBackward） |
| → / D / I | 时间前进（seekForward） |
| Ctrl+← / Ctrl+→ | 上一句 / 下一句字幕 |
| Shift+← / Shift+→ | 长步进后退 / 前进（videoLongSeekBackward/Forward，±longSeekSeconds，默认 30 秒；手柄无默认） |
| Shift+I | 当前播放流的媒体信息弹窗（videoMediaInfo：分辨率 / 编码 / 帧率 / 码率 / 缓冲 / 文件大小；只在原生播放器生效，网页档不响应；手柄无默认） |
| Shift+F | seekForward（**与 F=全屏冲突，见待优化**） |
| C | 切换着色器对比 |
| ↑ / 0 | 音量+ |
| ↓ / 9 | 音量- |
| M | 静音切换 |
| [ / - | 减速 |
| ] / = | 加速 |
| Backspace | 速度复位 |
| , / . | 上一帧 / 下一帧 |
| S | 截图 |
| F | 切换全屏 |
| Esc | 退出（逐级：控件编辑→字幕列表→剧集列表→侧栏→沉浸锁→全屏→浮层→退页）。**现由 universal 的 globalBack 驱动**，不再是 video 组的 videoEscape |
| B | 切换字幕模糊（`video_fushi_page.dart:3305`，内层 CallbackShortcuts，asbplayer 同款） |

### 2b. 全局焦点/导航（`global_navigation.dart`，仅实验性焦点导航开启时）

> 2026-11-01 起方向由注册表「焦点导航」分组决定（见顶部增补），下表的裸方向键路径不变。

| 键 | 功能 |
|---|---|
| Esc（在 Navigator 之上） | 退出全页路由层级。**已不再硬编码**：现按注册表解析 `globalBack`（`_handleGlobalBack`），Esc 落在弹层上仍让给框架的 barrierDismissible 契约 |
| 方向键（单行文本框聚焦时按上/下，press 边） | 逃出文本框焦点（框架把方向键全吞成 caret intent 的补救） |
| 方向键（无文本框聚焦，OS 自动重复 KeyRepeat） | 持续移动焦点（带面板几何 + 阅读顺序回退）；受管控件到了尽头（该方向再无目标）时落到注册表的 globalScrollLine*（默认 ↑/↓ = 单步滚页） |
| ↑/↓（焦点导航关闭，或焦点不在受管控件上） | 先问 `arrowKeyClaimedByFocus`（焦点在真实控件上且该方向有几何目标 → 移焦），否则按 global scope 解析成 globalScrollLineUp/Down 滚页。**不受**焦点导航开关门控 |
| 裸 Space | 中和为 DoNothingIntent（不触发激活，焦点确认统一走 Enter / 手柄 A） |

### 2c. 有声书 Space 覆写（`reader_space_override.dart`）

| 条件 | 覆写 |
|---|---|
| 有声书激活 + 无修饰 + Space | 翻页 → 改为 audiobookPlayPause（媒体播放器惯例） |

### 2d. 阅读方向翻页覆写（`reader_space_override.dart` resolveReaderArrowPageTurn，BUG-098）

| 条件 | 覆写 |
|---|---|
| 竖排 RTL（日文默认）+ 无修饰 ← | readerPageForward（下一页在左） |
| 竖排 RTL + 无修饰 → | readerPageBackward |
| 横排 LTR + 无修饰 ←/→ | 后退 / 前进（默认方向） |
| 有声书激活 + 弹窗不可见 + 无修饰 ←/→ | 上述页序再改作上一句 / 下一句（见 2d+） |

### 2d+. 小说 / 漫画左右键统一（反馈 uz_2m0E_Eu，2026-11 拍板「做」）

两个阅读器的裸 ← → 走同一套原语（`shortcuts/directional_page_turn.dart`）：
`resolveDirectionalPageTurn`（只接管出厂翻页绑定，`leftIsForward = rtl ^ reverse`）→
`resolveAudioArrowTakeover`（有声在场切句）。

| 条件 | 小说（reader） | 漫画（manga） |
|---|---|---|
| 裸 ← →，无有声 | 按阅读方向翻页 | 按跨页方向翻页 |
| 裸 ← →，有声在场、弹窗不可见 | 上一句 / 下一句（audiobookPrev/NextSentence） | 上一句 / 下一句（mangaAudioPrevious/NextLine） |
| PageUp / PageDown / ↑ / ↓，有声在场 | 照旧翻页 | 照旧翻页 |
| 裸空格，有声在场 | 播放 / 暂停 | 播放 / 暂停 |
| 长按 ← →（翻页） | 连发（BUG-687 / TODO-1370） | 连发，但等上一页翻页动画落定才翻下一页（`MangaHeldTurnGate`） |
| 查词弹窗开着时 ← → | 关弹窗并翻页（正文持焦 / 弹窗持焦两条路都接） | 关弹窗并翻页 |
| 「反转方向键翻页」开关 | 阅读控制 · `reverse_arrow_page_turn`（冻结键名） | 漫画 · 翻页 · `manga_reverse_arrow_page_turn`（两边分开） |

**鼠标键按住连发**（2026-11-26）：直接绑在中键 / 右键 / 侧键上的动作，按住时与键盘长按
同节奏连发（起步 500 ms、之后 33 ms 一次，取 Windows 键盘重复默认值），松开即停。只放行
步进类动作：判据 `mouseBindingRepeatsWhileHeld`（`mouse_binding_dispatch.dart`；阅读器段复用
`isRepeatableReaderKeyboardShortcut`），漫画复用自己的长按判决（翻页仍等动画落定）。
宿主拥有指针时由 `dispatchClaimedMouseAction(onHeldRepeat:)` 计时；指针归 WebView 的平台由页内
`webViewMouseHoldRepeatScript` 计时、每跳问 Dart，回 false 即停。外部改键软件（Logi Options+
等）把侧键映射成键盘快捷键时，按下瞬间就发完「按下 + 松开」，Fushi 看不到按住，这种映射下
无法连发——要连发就在软件里把侧键恢复成默认的前进 / 后退，再在 Fushi 里绑鼠标键。

用户改绑 / 解绑过左右键时上表全部让路，交回注册表的真实绑定。手柄 D-pad 跟随阅读方向，
但不受「反转方向键翻页」与有声切句影响。

### 2e. 查词弹窗

目录 / 内容内搜索已进注册表（`dictionaryPopup` scope 的 `popupToggleToc` / `popupOpenFind`，见 1b），
不再有绕开注入表的 JS 专用监听。目录菜单 / 搜索条开着时，弹窗的「上 / 下一个词条」动作（手柄十字键、
键盘 / Alt+滚轮绑定）改为在菜单里移动 / 跳上 / 下一处命中：app 内钩子也经 popup.js 的统一执行体
`fushiPopupRunAction`（`DictionaryPopupWebViewState.runPopupAction`），不再直调词条移动。
菜单开着时 T 不经 JS 关菜单（按键归菜单）；Flutter 持焦时 T 照常开关。关闭走 Flutter 层（reader 的
Esc→readerDismissDict 关栈顶弹窗 / 全局 Navigator pop / 手柄 B）。

阅读器**选字光标**在弹窗上时另有一组硬编码键（`reader_caret_router.dart`，只在光标
模式生效）：`]` / `[` 跳下/上一本词典段，`.` / `,` 跳下/上一个词条，RT / LT 是它们的
手柄同义键。

**可配置绑定（`dictionaryPopup` scope，见下）**：「上/下一个词条」「制卡」「播放发音」「目录」「搜索」
六个动作开四条通道（键盘 / 手柄 / 鼠标按钮 / 滚轮），弹窗打开时生效、**指针不必停在弹窗上**；滚轮默认
Alt+滚轮下/上 = 下/上一个词条，鼠标按钮不配默认。

---

## 1b. 可配置注册表（`dictionaryPopup` scope，拍板 pr4939-chain）

> 弹窗是每个界面分派计划里的条件覆盖层（`ShortcutLayerDispatch.overlay`），覆盖层**不另列
> 通道表**，覆盖 `ShortcutScope.dictionaryPopup.channels` 开放的全部通道（scope 开一条通道就
> 自动进覆盖层）。弹窗可见时一次输入只有两类落点，两类都执行同一批动作：
>
> - **指针 / 焦点在弹窗之外**：宿主页面被 `LookupDismissBarrier` 整个盖住。滚轮经
>   `resolveDictionaryPopupWheelAction`、非主键鼠标经 `routeDictionaryPopupInputToken`，都按
>   宿主界面的 `resolutionLayers(dictionaryPopupVisible: true)` 解析（宿主没有界面时只问弹窗
>   界面），命中弹窗动作就在弹窗上执行并认领这一下（不滚页面 / 不翻页）。键盘 / 手柄同理走
>   计划里的覆盖层（BUG-5968）。
> - **指针在弹窗上**：滚轮先到弹窗 WebView 的 JS。`popup_settings_injection` 按唯一登记源
>   `popupScopeJsActionIds`（scope 动作 → popup.js 动作 id）把 scope **全部动作**的滚轮绑定
>   序列化成 `window.__fushiPopupWheelBindings`，popup.js 命中即调统一执行体
>   `fushiPopupRunAction`（键盘监听、app 外宿主的手柄转发共用它）；鼠标键由弹窗表面回传
>   `Mouse<n>` token，同上按计划解析。浏览器扩展没有注入通道，吃 popup.js 里的同款默认值。

| 动作 | 默认绑定 | 说明 |
|---|---|---|
| `popup_next_entry` | Alt+滚轮下 | 多词条结果里跳到下一个词条并滚进视口（Yomitan Next entry） |
| `popup_prev_entry` | Alt+滚轮上 | 上一个词条 |
| `popup_mine_entry` | Ctrl+Enter / 手柄 X | 点当前词条的制卡按钮（滚轮 / 鼠标键可绑，默认不绑） |
| `popup_play_audio` | 手柄 Y | 点当前词条的发音按钮（键盘 / 滚轮 / 鼠标键可绑，默认不绑） |
| `popup_toggle_toc` | T / 手柄 Select（Xbox View / PS Create / Switch −） | 开关总目录（全部词条 × 词典）。弹窗关着时 T 归阅读器 `readerOpenMenu` |
| `popup_open_find` | Ctrl+F（macOS ⌘F） | 打开内容内搜索，并把键盘焦点交进弹窗 WebView（Windows / Android / macOS 的原生侧与 Linux 的 Flutter 焦点请求都答 `moveFocusIntoWebView`，入口 `webview_keyboard_focus.dart`；iOS 受 WebKit 限制没有，要点一下搜索框，BUG-6225）。弹窗关着时 Ctrl+F 归页面 |
| `popup_prev_dictionary` / `popup_next_dictionary` | 默认不绑 | 滚到上 / 下一个词典标题，跨词条接续（popup.js `fushiPopupJump`，与弹窗侧边跳转按钮排同一个执行体） |
| `popup_scroll_top` / `popup_scroll_bottom` | 默认不绑 | 到结果最顶 / 最底；到底会等后续结果加载完 |

**目录 / 搜索键的落点（2026-12-16）**：
- 单一消费者按宿主分：**app 内**是 Dart——弹窗可见时 T / Ctrl+F / Select 经分派计划的弹窗覆盖层解析成
  这两个动作；弹窗 WebView 持焦时按键经弹窗回传 token 交回宿主（`dictionaryPopupInputSpecFor` 恒带本
  scope 全部键），popup.js 的键盘判定被注入 `__fushiPopupKeyBindings = null` 关掉，一次按键只开关一次目录。
  **app 外查词窗**（剪贴板面板等得焦的窗；瞬态覆盖窗 `WS_EX_NOACTIVATE` 收不到键）没有 Dart 宿主，按注入的
  绑定由 popup.js 判定；**浏览器扩展**吃 popup.js 内置默认（T、Ctrl+F 与 ⌘F 都认），且只认来自弹窗内部的按键。
  游戏内查词卡片只接手柄目录（`gamepadAction('toc')`），不接搜索（卡片永不得焦）。
- 与页面同键时按覆盖层位置定输赢，都登记为有意遮蔽：阅读器 `T`（readerOpenMenu）/ `Ctrl+F`
  （readerOpenNavigation）与视频页 `Ctrl+F`（字幕列表搜索）弹窗可见时让给弹窗；首页库搜索与浏览器页内
  查找的 `Ctrl+F` 在 Flutter 持焦时仍归页面（这两个界面覆盖层排在页面层之后），弹窗自己持焦时归弹窗。
- 手柄 Select 出厂表里别处没占。手柄查词模式选「Select 切换」时 Select 先被模式截走（模式键不进注册表、
  排在一切页面分派之前），那时目录要改绑别的键。
- 目录按钮 tooltip「目录（T）」与目录菜单里「在内容中搜索」行的键提示跟随注册表：宿主经 `popupTocKeyHintsJson` 注入 `window.__fushiPopupTocKeys = {toc, find}`（当前第一条键盘绑定，清空 = 空串、不显示键）；浏览器扩展未注入，用 popup.js 内置默认 T / Ctrl F（Mac ⌘F）。

约束：裸滚轮永远留给内容滚动（设置页不收裸滚轮）；修饰键必须**全等**匹配，故 Ctrl+Alt+滚轮
不会误触 Alt+滚轮。指针在弹窗上时，动作没执行成（词条已到首/末、没有可点的按钮）该帧照常
滚动内容；指针在页面上时命中的一格总被认领。鼠标键只认按下、不连发；与页面鼠标绑定撞键时
按分派计划定输赢（阅读器 / 视频页弹窗赢，漫画 / 首页等页面赢），设置页照常报冲突。app 外
的弹窗（全局查词窗、剪贴板面板、浏览器扩展）没有鼠标通道。

---

## 3. 待优化（发现的冲突/重复/缺失，报 PM，不擅自改）

### 冲突（需 048b 视频组确认后改）

- **视频 `F` 双绑**：`F` = 切换全屏（line 88），`Shift+F` = seekForward（line 69-71）。
  Shift+F 与裸 F 不是同一 activator 故不会硬撞，但 `F`/`Shift+F` 语义割裂（一个全屏一个
  快进）容易误触，建议 048b 统一。
- **视频 seek 键重复**：`←`/`A`/`J` 三键都是 seekBackward，`→`/`D`/`I` 三键都是
  seekForward。功能正确但键位冗余，asbplayer 兼容性保留可，048b 决定是否精简。

### 重复（同 scope 多键绑同一动作，属设计，非 bug）

- reader 翻页：PageDown/→/↓/Space 四键都前进、PageUp/←/↑/Shift+Space 四键都后退——
  这是注册表里的设计冗余（覆盖多种习惯），非冲突。

### 缺失（注册表里手柄默认刻意留空，因 scope 遮蔽）

- audiobookNextSentence / audiobookPrevSentence 无手柄默认（RB/LB 被 reader 翻页占用，
  绑了也会被遮蔽，注释已说明）。这是正确的「不绑被遮蔽位」，非缺陷。
- globalBack 无手柄默认（reader B 已是 readerDismissDict）。同上。

### 注册表外无统一入口

- 视频播放器快捷键（2a）整套硬编码，**不进「快捷键设置」页**，用户无法自定义。把视频
  键纳入可配置注册表是 048b 的潜在工作（本任务不做）。
