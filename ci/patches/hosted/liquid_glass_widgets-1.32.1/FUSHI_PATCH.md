# Fushi：键盘焦点环跟随主题强调色

liquid_glass_widgets 1.32.1 的 `lib/widgets/shared/glass_focus_region.dart` 是库内所有控件（按钮、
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

回归测试：`fushi/test/widgets/glass/fushi_settings_popup_clear_test.dart`。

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

# Fushi：带 frost 的玻璃在平台视图上也用兜底色

iOS 27 一档的玻璃先跑一遍 frost（系统模糊），着色器再从结果里取样。玻璃压在原生平台视图（阅读器的
WebView）上时引擎采不到底下的像素，得到的是透明黑。`uBackgroundFallback`
（`platformViewFallbackColor`）本来就是给这种情况垫底的，但 frost 的两条取样路径没有用它，透明黑被当成
黑色背景，菜单与面板变成一块脏灰。

改法：`shaders/liquid_glass_render.frag` 把取样收进 `backdropRgb()`，两条路径都先与兜底色混合再用。
frost 会把 `frostWeight` 写进 alpha，真背景的 alpha 落在 `[min(w, 1/w), 1]`，低于下限的部分才算没采到，
所以采得到背景时颜色不变。权重由 `lib/src/engine/rendering/liquid_glass_render_object.dart` 经原先空着的
53 号 uniform 传入。

影响范围：设了 `platformViewFallbackColor` 且带 frost 的玻璃。没有平台视图时输出与上游一致。无原生改动。

**删除条件**：上游 frost 取样也与 `uBackgroundFallback` 混合后，升级并删除这两个文件与本节。

# Fushi：外部滑选在长菜单里也高亮、停在边缘自动滚动

`GlassMenuController.glideTo` 让菜单外面的手势接着滑选（按住按钮打开菜单，手指不抬滑到某一项）。上游只在
放得下的菜单里显示滑选的高亮；要滚动的菜单里手指滑过去没有反馈，也够不着屏外的项。iOS 的菜单会高亮，
手指停在上下边缘时继续滚。

改法：`lib/widgets/overlays/shared/glass_menu_internal.dart` 让外部滑选在可滚动的菜单里也画高亮，停在上下
边缘 44 px 内时匀速滚动，手指离开边缘、抬起或菜单关闭就停。`lib/widgets/overlays/glass_menu.dart` 只更新
`glideTo` 的说明。菜单自己的手势（点按、拖动滚动）不变。

影响范围：调用 `glideTo` 的菜单，即 `FushiGlassMenu` 里按住打开的滑选。无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_menu_press_hold_test.dart`。

**删除条件**：上游的外部滑选支持可滚动菜单后，升级并删除这处与本节。

# Fushi：对话框也能走平台视图的系统模糊

菜单、弹层、确认气泡、底部面板都有 `platformViewBackdrop`，只有 `GlassDialog` 没有：弹在 WebView 上时
正文不模糊、原样透出来，高级画质下圆角外还漏出一圈系统模糊。

改法：`lib/widgets/overlays/glass_dialog.dart` 与 `lib/src/widgets/overlays/glass_alert_platter.dart` 加同名参数
（默认 false），原样传给里面的 `GlassContainer`。`GlassContainer.card` 不收这个参数，两处改用
`GlassContainer`，其余取值与 `.card` 的默认值相同。

影响范围：显式传 true 的对话框。无原生改动。

**删除条件**：上游 `GlassDialog` 支持该参数后，升级并删除这处与本节。

# Fushi：平台视图上的系统模糊盖掉底下的原字

`platformViewBackdrop` 走 `BackdropFilter`。画在平台视图之上的 Flutter 内容（阅读器顶栏的标题）落在一层
透明底的叠层里，模糊出来是半透明的，默认的 `srcOver` 把它叠在清晰的原字上，菜单底下仍看得见一层字影。

改法：`lib/widgets/shared/adaptive_glass.dart` 的兜底模糊在 `platformViewBackdrop` 时用 `BlendMode.src`，
裁剪范围内直接换成模糊结果。没有平台视图时不变。

影响范围：显式传 `platformViewBackdrop: true` 的玻璃。无原生改动。

**删除条件**：上游在平台视图上替换（而不是叠加）模糊结果后，升级并删除这处与本节。

# Fushi：菜单 / 弹层不挡触发按钮

库的菜单与弹层是「按钮变成菜单」：面板从按钮的矩形展开、停在按钮上面，按钮和它旁边的键都被盖住
（音量滑条盖住播放键、歌词页「⋯」菜单盖住整排按钮）。维护者 2026-12-29 定：弹层在任何位置都不许挡住
触发它的按钮。从外面包不到：展开的终点和形变的起点都由库按触发器的矩形推出。

改法：`GlassMenu` / `GlassPopover` 加可选 `placement`（`GlassAnchorPlacementResolver`）。打开时库把
触发器矩形、面板尺寸和可用范围交给它，它返回触发器外侧的一条线（`GlassAnchorPlacement.edge`）、对齐
方向和那一侧的可用高度；之后库把这条线当成触发器，终点、形变起点、子菜单的高度预算都随之落在按钮
之外，弹簧过冲由 `keepClear` 收回。放哪一侧的规则在应用里（`fushi_menu_placement.dart`），库不含策略。
不传时与上游一致。

影响范围：两套设计系统的全部库菜单与弹层（都传了 `placement`）。无原生改动。

回归测试：`fushi/test/widgets/glass/fushi_menu_clear_of_trigger_test.dart`。

**删除条件**：上游支持菜单 / 弹层停在触发器之外（含形变起点）后，升级并删除这处与本节。

# Fushi：底部弹层认得倒序列表

弹层按「内容还能不能往上翻」决定手势归谁：能翻就滚内容，不能翻才下拉收起。上游只看像素轴
（`pixels > minScrollExtent`），默认列表是正序的。倒序列表（对话停在最新一条，像素 0 在底部）全反了：
停在最新一条往下拖着看前文，被判成已到顶，弹层把手势抢走收起；半屏档更是不看内容、下拉一律归弹层。

改法（`lib/widgets/overlays/shared/` 下三个文件）：
- `glass_modal_sheet_internal.dart`：`_hasContentAbove` / `_isReversed` 按滚动方向判「视觉上的顶」，两套滚动
  物理（先展开后滚动、顶端不回弹）与 `glass_modal_sheet_state.dart` 的到顶、越界判断都用它；
- `glass_modal_sheet_mechanics.dart`：没到最高档时，下拉也先问内容上面还有没有东西，有就归内容；这一次
  手势归了内容之后上下都能滚（`contentOwnsDrag`），中途改向不会卡死；
- `glass_modal_sheet_state.dart`：「内容」只认手指按下点所在的、会接这次竖拖的最内层滚动体
  （`_scrollableUnder`）。上游看的是整个弹层最近一次上报的度量，不管手指在哪：对话列表上面还有前文时，
  在标题行、输入栏下拉也被判给列表，既不滚也不收；消息里的可选文本、输入框各自带一个滚动体，谁最后上报
  还会盖掉列表的度量。按在滚动体之外，手势始终归弹层；
- `glass_modal_sheet_state.dart`：内容滚到顶、把手势交还弹层时从当前手指位置起算，弹层不会一下跳过内容
  已经滚掉的那段。

影响范围：两套设计系统窄屏的全部库弹层。正序列表停在顶端时与上游一致；正序列表在半屏档仍停在中间时，
下拉先滚回顶端再收起（上游注释写的就是这个意图）。全高档在滚动体之外上拉，弹层
有橡皮筋回弹（上游没有反应）。无原生改动。

回归测试：`fushi/test/widgets/adaptive_modal_sheet_reversed_list_test.dart`。

**删除条件**：上游按 `axisDirection` 判断内容顶端、按手指所在的滚动体判归属、并在半屏档先让内容滚完后，升级并删除这三个文件与本节。

# Fushi：显示器不在引擎表里时不抛

`FlutterView.display` 拿视图的 displayId 查引擎的显示器表，查不到就抛（debug `assert`、release 空断言）；
显示器休眠、插拔、远程桌面切换后视图可能暂时对不上表（BUG-6232）。库有两处裸读它的刷新率：
高级档玻璃层在 build 里读，抛了整块玻璃连同内容变成错误占位；`GlassAdaptiveScope` 在挂载和窗口度量变化时读。

改法：新增 `lib/src/utils/view_display.dart` 的 `displayRefreshRateOfView`，查不到时退到已知显示器里最大的
一块，一块都没有或读数无效时按 60 Hz，只接这个 getter 自己的两种「查不到」；语义与应用的
`fushi/lib/src/utils/misc/view_display.dart` 一致（库不能反向依赖应用，所以各有一份）。
`lib/src/engine/liquid_glass_layer.dart` 与 `lib/widgets/shared/glass_adaptive_scope.dart` 改用它。
`LiquidGlassLayer` 另加测试开关 `debugShaderFilterSupported`：测试引擎不是 Impeller，不开就建不到真机走的那棵树。

影响范围：只在显示器查不到时有变化。无原生改动。

回归测试：`fushi/test/utils/misc/view_display_test.dart`（含守卫：整个库只有那一个文件读 `display`）。

**删除条件**：Flutter 让 `FlutterView.display` 查不到时不抛，或上游自己兜住这两处后，升级并删除这三个文件与本节。

# Fushi：底部弹层外壳不占焦点停靠点

弹层用一个包住全部内容的 `Focus` 监听「里面有东西拿到焦点」（好升到最高档）。上游没关掉它自己的可聚焦性，
键盘 / 手柄遍历会停在这块看不见的整块容器上：没有焦点环，按确认键没有反应（BUG-7007）。

改法：`lib/widgets/overlays/shared/glass_modal_sheet_state.dart` 给它加 `canRequestFocus: false` 与
`skipTraversal: true`。后代照常可聚焦，`onFocusChange` 照常触发。

影响范围：两套设计系统窄屏的全部库弹层，只少一个空停靠点。无原生改动。

回归测试：`fushi/test/widgets/adaptive_modal_sheet_focus_stops_test.dart`。

**删除条件**：上游让这层只监听、不可聚焦后，升级并删除这处与本节。
