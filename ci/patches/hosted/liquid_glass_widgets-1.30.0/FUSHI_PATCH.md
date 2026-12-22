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
