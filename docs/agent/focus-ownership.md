# 媒体页焦点所有权（丢快捷键 / 丢鼠标事件）

> [CLAUDE.md](../../CLAUDE.md) 的子文档。改视频页 / 阅读器页 / 漫画页的键盘、鼠标、手柄接线前先读这里。

## 先分清两层，别再合并成「快捷键坏了」

用户报「丢快捷键 / 丢鼠标事件」时，症状几乎从不在**绑定层**：

| 层 | 真相源 | 状态 |
|---|---|---|
| 绑定：哪个键触发哪个动作 | `lib/src/shortcuts/`（分派计划 `ShortcutSurface.layers`；`FushiShortcutRegistry.resolve(surface, input)` / `triggers` / `findConflict`、`InputBinding`、`WheelBinding`、`ShortcutScope`） | 早已统一。视频页、阅读器页全量接入 |
| 所有权：此刻谁持有键盘焦点 | `lib/src/focus/page_focus_ownership.dart`（`PageFocusOwnership`） | 2026-07 统一（PR #480） |

**丢键和丢鼠标是同一个机制的两个表现**：原生 WebView2 / media_kit surface 在任一指针手势后捕获 OS 焦点，Flutter 的 `FocusNode` 静默变孤儿，此后键盘和指针一起失联。所以先查所有权，别一上来翻 registry 绑定。

## 规矩：焦点回收只能走 PageFocusOwnership

页面持有一个 `_focusOwnership`，提供一个按 `FocusReclaimCause` 分流的判据（`_canOwnVideoFocus` / `_canOwnReaderFocus`），回收一律经：

- `reclaim(cause)` — 立即按判据回收
- `reclaimAfterFrame(cause)` — 需要等新宿主 build / reparent 时（进出全屏）。**它内部会 `ensureVisualUpdate()`**，因为 `addPostFrameCallback` 本身不调度帧——树静止（视频暂停）时裸用它，回调永不触发（BUG-1168）
- `guardOverlay(() => showDialog(...))` — 包裹一切会夺焦的覆盖层。`try/finally` 覆盖正常返回 / 抛异常 / 被 pop 三条路径

`reclaim` 判据放行后**同时恢复两层焦点**：Flutter 节点 `requestFocus`，再经 `lib/src/focus/native_surface_focus_arbiter.dart`（`NativeSurfaceFocusArbiter.reclaimViewFocus`）请求 OS 视图焦点（`requestViewFocusChange`）。原生表面抢走的是 OS 焦点，只挪 Flutter 节点时引擎不会 `SetFocus(FlutterView)`（BUG-3704）。仲裁只在主窗拥有 OS 焦点时请求（与 `main_window_focus_gate.dart` 同一判据，BUG-1619）。页面不再各写一份 `requestViewFocusChange`。

守卫 `fushi/test/focus/native_surface_focus_guard_test.dart`：

- `requestViewFocusChange` 只许出现在仲裁文件里；
- 构造 `PageFocusOwnership` 的页面（连同 part 文件，自动推导）不得出现**任何形式**的 `requestFocus`（按裸 token 扫、按文件放行——`FocusScope.of(context).requestFocus(node)` 和经局部变量中转同样拦得住）；
- lib/ 下每个挂屏上原生表面（`InAppWebView` / media_kit `Video` / 平台视图）的文件都要归类：属于持焦页面，或登记进守卫的 `_nonOwnerSurfaceHosts` 并写明理由（登录页 / 浏览器要让网页拿 OS 焦点打字、预览、装饰背景）。新页面挂了原生表面而没归类就红。

**别为了省事绕过它**：统一之前视频页 29 处、阅读器页 28 处补丁各带一套略有出入的门控，新增一个覆盖层就漏一处归还（BUG-1167 即此），这是回不去的老路。

页面内焦点转移豁免（守卫里的 `_intraPageFocusTransfer`）：`reader_fushi/caret.part.dart`——popup header ↔ 正文之间的焦点来回；`srs/srs_browse_page.dart`——快捷键聚焦搜索框。两者都是两个 Flutter 节点之间搬运，不是「从原生控件手里夺回」。

## cause 不是装饰，判据真的按它分流

同一个页面对「弹窗可见时该不该抢焦点」有**相反**的正确答案，这是历史上最容易接错的一处：

- `gesture`（手势后）：弹窗可见 → **不抢**。弹窗是合法的 Flutter 焦点所有者（BUG-136）
- `popupRendered`（指针唤出弹窗后）：弹窗可见 → **必须抢**。词典弹窗是纯原生 WebView、没有 Flutter 焦点节点，不把焦点拉回正文，关词典键就永远抵达不了 `_handleKeyEvent`（BUG-1071 ②）
- `appResumed`：额外判 `ModalRoute.isCurrent`。这是全局生命周期回调，页面上方压着对话框时抢焦点会夺走它的键盘（Never break userspace）
- `chromeToggled`（本页底栏显隐）：**无条件收回**。底栏整体是 `ExcludeFocus`，任何时刻都不是合法的焦点所有者，没有「让位给谁」这回事——这里只是重新确认焦点仍在正文（已持焦时纯 no-op）。**别复用 `overlayClosed`**：后者带着「内容未就绪 / 歌词态 / 光标态 / 弹窗态一律不抢」的严格门控，套到切底栏上就成了「歌词模式下切一次底栏键盘再也回不来」（守卫 `fushi/test/reader/reader_chrome_focus_guard_728_test.dart`）

新增回收点时先想清楚属于哪个 cause，别习惯性复制最近的一行。cause 判据里最容易错的一类，就是把「本页自己的 chrome」和「压在本页之上的覆盖层」混成一个。

## 方向导航引擎的候选集（手柄 / 键盘方向键，BUG-2749）

`FushiFocusController.move()` 在**当前焦点作用域**（主焦点最近的 `FocusScopeNode`：页面路由 / 对话框 / 菜单 / 页内面板）里**所有可聚焦叶子**上做几何选择，不只是 `FushiFocusTarget` 登记过的目标。登记只是增强（稳定 id、方向锚点、`autoHome`、几何锚点 context）。所以：

- 新页面用原生 Material 控件也能被手柄走到，**不必**为了「手柄能到」去包 `FushiFocusTarget`；需要锚点 / 稳定 id / 自定义几何边界时才包。
- 一个控件「按了没反应」却能被走到，先查它是不是挂着空转回调（Material 控件有回调就算 enabled、可聚焦）——装饰性控件的回调必须给 null。
- 包着别的可聚焦控件的原生节点（整页 / 整区 key sink）不会成为落点；受管复合控件内部的原生节点由外层登记节点代表。
- 控制器是唯一引擎：它说「该方向没有目标」就只剩边缘滚动接管，不再跑第二遍框架 `focusInDirection`。

## 整页 key sink 别抢持焦控件的确认键（BUG-4628）

页面外层 `Focus(onKeyEvent: …)` 处在 `WidgetsApp` 应用级 `Shortcuts`（Enter / 手柄 A → `ActivateIntent`）**之下**：按键先到主焦点，再沿祖先链冒泡，整页 handler 比应用级激活先看到键。页面若把 Enter 当自己的快捷键（翻面 / 打开详情）并返回 handled，焦点所在的按钮 / 分段按钮就收不到激活——键盘和手柄用户「按 Enter 没反应」。

规矩：整页 handler 处理确认键前先问 `lib/src/focus/focus_activation.dart` 的 `focusedDescendantClaimsActivation(node, key)`，true 就返回 ignored。判据是「确认键 + 主焦点是本 sink 子树里另一个挂着启用 `ActivateIntent` 的控件」，不按控件类型 / key 写特例。确认键集合 `kFushiActivationKeys` 不含空格：本应用全局中和了裸空格（`global_navigation.dart` 的 `_neutralizeBareSpace`），空格从来不激活控件，页面照常把它当快捷键。已接：SRS 浏览页与其窄屏详情页。

## WebView 宿主还要一层：键盘桥

焦点抢回来只解决「OS 焦点归 Flutter」的情况。焦点归 WebView2 期间按下的键**只存在于 DOM 里**，必须在内容层截获后交回 Dart——桌面 Windows 上 fork 的 `flutter_inappwebview_windows` 只转鼠标不转键盘。

用 `lib/src/focus/webview_key_bridge.dart` 的 `webViewKeyBridgeScript({handlerName, keys, forwardRepeats, stopPropagation})`，别自己写一份 `keydown` 监听：它固化了「只拦裸键、放行修饰键组合 / IME composing / `input|textarea|contenteditable`、命中才 `preventDefault`」这套判据，漏一条就是吃掉用户改键语义或打不出空格。

生成结果整体裹在 `;(function () { … })();` 里，键表关在闭包中：同一 document 注入多份桥（阅读器的 Space 桥、漫画的导航键桥）时，若键表是脚本级全局 `var`，后注入的一份会把先注入的整个覆盖掉而两个 listener 都还在，表现为「某一页的键突然全不响应」。前导 `;` 是拼接安全惯例（本脚本插在 setup 大脚本中间）。

改动注入脚本后跑 `test/js` 的 jsdom 测试（`reader_engine_modes.test.mjs` 等）：三种 view mode 的引擎按 Dart 装配出的同一份产物（`test/js/fixtures/reader_engine_dart.json`）在那里真执行一遍。装章那一次注入由 `ReaderInjectionBatch` 拼成：每段只隔离运行时异常；有语法错误时整批不执行，由成败表缺失归因。

## 网页输入框与 Flutter 焦点（平台视图，BUG-6225 / BUG-6227）

- **Flutter 焦点必须跟着原生焦点进平台视图**，输入法 client 才会交给 WebView；否则宿主里持焦的 Flutter 文本框一直握着输入连接，网页里显示着光标、字却打进 Flutter 文本框。Android 的 inappwebview fork 把 `onFocus` 传给 `initExpensiveAndroidView` / `initSurfaceAndroidView`（上游漏传，`third_party/flutter_inappwebview_android/PATCHES.md`「Platform view focus」），引擎的 `viewFocused` 才落到 `PlatformViewLink`。新写平台视图一律带上这条回调。
- **反方向：Flutter 持焦时由快捷键在网页里聚焦了输入框**（弹窗 Ctrl+F），脚本 `focus()` 只挪 DOM 焦点，要再调 `moveKeyboardFocusIntoWebView`（`lib/src/webview/webview_keyboard_focus.dart`）把系统键盘焦点交进去。各平台在控制器 method channel 上答同名 `moveFocusIntoWebView`（Linux 是 Flutter 焦点请求）；iOS 受 WebKit 限制无解，返回 false。别为单个页面另写平台分支。
- **应用外查词卡平时不拿键盘**（Windows `WS_EX_NOACTIVATE`、macOS 非激活 `NSPanel`）：卡里要打字（制卡前改句子）先经桥 `cardTextInput` 向原生借，提交 / 取消 / 关卡先还键盘并交还前台，再做别的。前台真被别的程序拿走就关卡（钉住的不关），输入法候选窗不算点卡外；组词中的 Esc 归输入法。新增卡内输入框一律走这条桥，别在 popup.js 里单独 `focus()`；Linux 覆盖窗没有这条借用，仍借主窗。

## 漫画页（已接入，注意两处与阅读器相反的规则）

实现在 `lib/src/media/manga/reader/manga_fushi_page.dart`（`lib/src/pages/implementations/manga_fushi_page.dart` 只是 3 行兼容 export，别改那个）。三层都已接：`PageFocusOwnership` + `ShortcutScope.manga` + 共享键盘桥。

**① 词典弹窗可见时，漫画不让位。** 阅读器的 `gesture` 判据在弹窗可见时早退（弹窗自持焦点，BUG-136）；漫画的 `_canOwnMangaFocus` 必须相反——本页规定弹窗可见时左右键仍要「关弹窗并翻页」、Escape 要关弹窗，而弹窗是纯原生 WebView、没有 Flutter 焦点节点，不主动收回这些键就全部落空。这与本页覆写 `capturesDictionaryPopupNavigationKeys` 是同一诉求的两半，改任一边都要同时想另一边。小说阅读器 2026-11 起也是「弹窗开着时 ← → 关弹窗并翻页」（反馈 uz_2m0E_Eu ③），但它不改焦点判据：正文持焦时由 `_executeShortcutAction` 在 ← → 触发的翻页前关弹窗；弹窗持焦时由 `withPopupArrowPageTurnKeys` 只把裸 ← → 追加进弹窗回传表（翻页的其它键位留给弹窗滚动释义），回传后走同一个 `_resolveReaderArrowKey`。弹窗层的 Flutter 侧回传（`DictionaryPopupLayer._maybeWrapHostKeyInput`）在**顶栏按钮持焦**时把方向键 / Enter / 空格留给按钮（`dictionaryPopupTopBarOwnsKey`）：键盘光标从弹窗正文顶端上移进顶栏后，左右键是按钮间遍历，不是关弹窗翻页。

**② 左右方向键不受 webtoon / 弹窗门控。** 它们是**跨页步进**语义（`inputActionForShortcut` 的 `horizontalArrow` 参数）：webtoon 的纵向滚动不影响它们，弹窗可见时也要生效。其余前进/后退键则要让位——弹窗可见时空格归词典，webtoon 下纵向键归 WebView 原生竖滚。

翻页方向：注册表存**页序语义**（forward = 下一页），左右键的物理朝向由 `shortcuts/manga_arrow_override.dart` 的 `resolveMangaArrowPageTurn` 按跨页方向（日漫默认 rtl）校正，与 reader 的 `resolveReaderArrowPageTurn` 同构。方向不能进注册表——注册表全局、每本书排版不同，直接把 `ArrowLeft` 绑成 backward 会让 rtl 的书翻反。

键盘桥用 `forwardRepeats: true` + `reportRepeats: true`（回传 `e.repeat`）+ `stopPropagation: true`：长按 ← → 连发翻页，但每次等上一页翻页动画落定才放行下一次（`MangaHeldTurnGate`，反馈 uz_2m0E_Eu ②），Esc / F11 的长按在 Dart 侧按「不可连发」丢掉。Flutter 持焦路径（`_handleReaderKey` 的 `KeyRepeatEvent`）与键桥回传共用同一个 `_heldInputVerdict`，两条路手感必须一致；被节流的重复返回 handled（冒泡上去会被全局方向键焦点导航当成移焦）。注意桥从旧手写版的 **capture 阶段**（`addEventListener(..., true)`）改成了共享生成器的**冒泡阶段**（仍带 `stopImmediatePropagation`）——漫画文档目前没有别的 `keydown` 监听，所以行为等价；若将来给漫画页图注入了自己的键盘处理，要重新核这条。桥每次换加载窗口都会重新注入，靠生成器自带的幂等守卫防 listener 叠加（否则一次按键翻两页）。

**③ 漫画只接了键盘通道，没接手柄/鼠标。** `ShortcutScope.manga.channels` 因此只开 `keyboard`，默认表里也**不许**有手柄绑定。曾经配过 RB/LB/dpad/B，但本页既没有手柄的 `resolve(surface, GamepadShortcutInput)` 解析入口、也没有 `GamepadButtonIntent` 的 Action（Android 的 `gameButton*` 键事件同样匹配不到纯键盘绑定），结果是用户在设置里能配、按下去毫无反应——**比压根没这个选项更糟**，用户会以为自己手柄坏了。要加回来必须先照 reader 的 `_handleGamepadButton`（`caret.part.dart`）接上解析入口 + 在 build 里挂 `Actions(GamepadButtonIntent: …)`，并真机验证过再开通道。滚轮同理：本页翻页走硬编码的 `wheelInputAction`，不查注册表。

两条守卫分工别搞混：`shortcut_action_wiring_guard` 只看「`ShortcutAction.<名>` 这个符号在执行体文件里出现过没有」，抓不到「键盘接了、手柄没接」这种半接线；`shortcut_channel_wiring_guard` 才是按 **(scope, channel)** 核解析入口的那条——新增 action 后报「死项」找前者，开了通道却没接线报红找后者。
