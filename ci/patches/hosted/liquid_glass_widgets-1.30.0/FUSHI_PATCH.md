# Fushi：键盘焦点环跟随主题强调色

liquid_glass_widgets 1.30.0 的 `lib/widgets/shared/glass_focus_region.dart` 是库内所有控件（按钮、
开关、滑块、步进器、分段、菜单行、alert 按钮、标签栏、列表行、输入框）画键盘焦点环的唯一一处，
颜色写死成 `CupertinoColors.activeBlue`：应用换了强调色，焦点环仍是系统蓝。

库没有入口：`GlassFocusRegion` 不收颜色参数，`GlassThemeData` / `GlassGlowColors` 里也没有对应字段；
alert 按钮、菜单行、标签栏内部自己建 `GlassFocusRegion`，从外面包不到。

改法：那一行改成 `CupertinoTheme.of(context).primaryColor`。应用在 `fushi/lib/main.dart` 用
`fushiCupertinoTheme` 把它设成当前配色的主色（经 `LegacyDesignCompatibility` 桥给库所用的 SDK
Cupertino 主题）；没有设置 `CupertinoTheme` 时它就是系统蓝，与上游一致。
形状、粗细、出现条件都不变。

影响范围：只有焦点环的颜色，五端的 Dart 代码，无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_glass_focus_ring_color_test.dart`。

**删除条件**：上游给焦点环开放颜色（主题字段，或改成取 `CupertinoTheme` 的主色）后，升级到那个版本
并删除本目录、`ci/patches/hosted.sha256` 对应行与根 `pubspec.yaml` 的 override；若是新增的主题字段，
同时在应用装配 `GlassTheme` 处给它赋值。

# Fushi：alert 按钮收 key

库的 `GlassDialog` 自己按 `GlassDialogAction` 的数据建按钮，数据里没有 key：调用方写在
`FushiDialogAction` 等按钮上的 key 在 Apple 外观下不进树，按 key 定位的测试与焦点驱动都找不到它。
从外面包不到（按钮在库内部生成）。

改法：`GlassDialogAction`（`lib/widgets/overlays/glass_dialog.dart`）与 `GlassAlertPlatterAction`
（`lib/src/widgets/overlays/glass_alert_platter.dart`）各加一个可选 `key`，原样挂到建出来的按钮上；
不传时与上游一致。

影响范围：只多一个可选参数，不改外观与行为，无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_glass_overlays_test.dart` 的「alert 按钮保留调用方的 key」。

**删除条件**：上游给 `GlassDialogAction` 加上 key（或等价入口）后，升级并删除这两个文件与本节。

# Fushi：倒计时按钮不换位

alert 的两个按钮并排还是竖排，由库按**当前**文字宽逐次判断。带倒计时的确认键文字从「OK (3)」变成
「OK」，竖排就在归零那一刻跳成并排，按键在手指底下换了位置。按钮在库内部排，从外面拦不到。

改法：`GlassDialogAction` / `GlassAlertPlatterAction` 各加可选 `layoutLabels`（这枚按钮在对话框存续
期间还会显示的其它文字），`_labelsFitSideBySide` 要求全部放得下才并排；不传时与上游一致。

影响范围：只有传了 `layoutLabels` 的 alert（带倒计时的确认框）。无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_confirm_countdown_alert_layout_test.dart`。

**删除条件**：上游按钮支持倒计时，或给出固定排布的参数后，升级并删除这处与本节。

# Fushi：alert 按钮的长文字换行不截断

库的 alert 按钮在常规字号下只排一行，放不下就省略号截断；独占一整行的按钮，德语、日语的长标签也会
被截掉一截，看不出这个键做什么。

改法：`glass_alert_platter.dart` 的按钮文字不限行数，放不下就换行、按钮随之长高。两键并排的前提本来
就是两段文字都放得下一行，不受影响；无障碍字号的圆角形状不变。

影响范围：只有文字比整行还长的 alert 按钮。无原生改动。

回归测试：`fushi/test/widgets/shared_components_text_clipping_matrix_test.dart` 的 A6。

**删除条件**：上游让 alert 按钮在常规字号下也换行后，升级并删除这处与本节。

# Fushi：实色菜单的阴影

`GlassMenu.opaqueColor` 把菜单面换成不透明实色，但不带阴影（玻璃自己画边光与投影，实色没有）：
菜单和底下的面板颜色相近时分不出层级。外面也包不到——面板在库自己的浮层里，尺寸逐帧变。

改法：`GlassMenu`（`lib/widgets/overlays/glass_menu.dart`）加可选 `opaqueShadows`，由
`shared/glass_menu_internal.dart` 的 `_panelSurface` 画在主面板与子菜单卡片下面，跟着形变走；
不传时与上游一致，玻璃档不受影响。

`GlassPopover`（`glass_popover.dart`、`shared/glass_popover_internal.dart`）同样加可选
`opaqueColor` / `opaqueShadows`：上游只有菜单有实色面，自由内容的弹层没有。带箭头的弹层不受影响。

影响范围：Fushi 设计的全部菜单 / 下拉，以及 Apple 设计的「实色」画质档。无原生改动。

**删除条件**：上游让实色面板带阴影、弹层也能用实色（或给出等价参数）后，升级并删除这四个文件与本节。

# Fushi：靠边的宽按钮，菜单与按钮同侧边对齐

库把「宽 > 高 × 1.25」的触发器一律按中心对齐展开菜单，再被屏幕边夹回来：设置行尾的当前值
按钮靠右，菜单因此越过分组卡的右边、贴到窗口边。iOS 设置行尾的菜单与按钮的同侧边对齐。

改法：`shared/glass_menu_internal.dart` 的自动对齐去掉宽触发器这一条，只有中心落在屏幕中间
带（35%–65%）或两侧都放不下时才居中；显式 `menuAlignment` 不受影响。

影响范围：两套设计系统里靠屏幕一侧的宽触发器的菜单横向位置。无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_settings_popup_morph_test.dart`。

**删除条件**：上游让靠边的宽触发器按边对齐（或给出只定横向的参数）后，升级并删除这处与本节。

# Fushi：焦点壳的激活动作带上具体类型

`GlassFocusRegion` 把 `ActivateIntent` 登记成 `CallbackAction<Intent>`。应用的确认键（回车 / 空格 /
手柄 A）经 `Actions.maybeFind<ActivateIntent>` 找当前焦点的动作，取回时要转成
`Action<ActivateIntent>`，类型不符直接抛异常，按键没有反应（flutter/flutter#180871）。

改法：`shared/glass_focus_region.dart` 登记为 `CallbackAction<ActivateIntent>`。

影响范围：所有经焦点壳接键盘的库控件。无原生改动。

回归测试：`fushi/test/srs/srs_browse_ime_and_inline_edit_focus_test.dart`、
`fushi/test/media/tracking/tracking_page_test.dart`（keyboard only）。

**删除条件**：上游登记带类型的动作后，升级并删除这处与本节。

# Fushi：界面缩放下菜单 / 弹层不伸出窗口

库用 `localToGlobal`（窗口坐标）记触发器位置，再拿去和 `MediaQuery` 的屏幕尺寸比。应用整体
缩放（`FushiAppUiScale`）时 `MediaQuery` 是缩放后的画布，两者差一个倍数：界面小于 100% 时
库以为右边 / 下边还放得下，菜单伸出窗口；大于 100% 时又提前往回夹。

改法：`shared/glass_menu_internal.dart`、`shared/glass_popover_internal.dart` 里
`_triggerGlobalPosition` 改记 `MediaQuery` 坐标系里的位置（`_viewportPosition`：浮层内位置 +
浮层原点 ÷ 浮层的缩放）；真正要和指针比的地方（`_restingMenuGlobalRect`、`_glideTo`）改用浮层
的变换换算。没有缩放时与上游数值相同。

影响范围：两套设计系统的全部库菜单与弹层，仅在界面大小不是 100% 时有变化。无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_glass_menu_ui_scale_test.dart`。

**删除条件**：上游在同一坐标系里算屏幕边界后，升级并删除这处与本节。
