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

# Fushi：实色菜单的阴影

`GlassMenu.opaqueColor` 把菜单面换成不透明实色，但不带阴影（玻璃自己画边光与投影，实色没有）：
菜单和底下的面板颜色相近时分不出层级。外面也包不到——面板在库自己的浮层里，尺寸逐帧变。

改法：`GlassMenu`（`lib/widgets/overlays/glass_menu.dart`）加可选 `opaqueShadows`，由
`shared/glass_menu_internal.dart` 的 `_panelSurface` 画在主面板与子菜单卡片下面，跟着形变走；
不传时与上游一致，玻璃档不受影响。

影响范围：Fushi 设计的全部菜单 / 下拉，以及 Apple 设计的「实色」画质档。无原生改动。

**删除条件**：上游让实色面板带阴影（或给出等价参数）后，升级并删除这两个文件与本节。
