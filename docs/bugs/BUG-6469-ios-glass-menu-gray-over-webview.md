## BUG-6469 · iOS 阅读器上打开的玻璃菜单变成灰块，或原样透出正文
- **报告**：2026-12-25（用户录屏：iPhone、Apple 外观，小说阅读器点右上「⋯」，菜单是一块脏灰，顶栏胶囊处有彩色锯齿）
- **真实性**：✅ 真 bug，iPhone 17（iOS 27）模拟器用真触摸复现，「玻璃画质」三档都不对：高级是灰块（与录屏一致），精简 / 标准是正文不模糊、原样透出来，和菜单文字叠在一起。菜单压在正文 WebView（平台视图）上，引擎采不到它的像素，两处都没有为此处理：
  - 高级：着色器先跑一遍 frost 再从结果取样，frost 的取样（上游 `shaders/liquid_glass_render.frag:255` `texelAt`）不混 `uBackgroundFallback`，采不到的透明黑被当成黑色背景。不带 frost 的那条路（同文件 `:247`）本来就混。
  - 精简 / 标准：模糊画在自绘裁剪里，iOS 引擎对平台视图不支持带路径裁剪的模糊。库为此留了 `platformViewBackdrop`（系统模糊），但 `fushi_glass_menu.dart` 的 `FushiGlassMenu` 与 `FushiGlassPopover` 都没传。
- **[x] ① 已修复** — `fushiPlatformViewOnScreen`（`fushi_glass_scope.dart`）判断此刻屏幕上有没有看得见的平台视图，菜单与弹层打开时问一次，有就走 `platformViewBackdrop`。frost 取样改为与兜底色混合（`ci/patches/hosted/liquid_glass_widgets-1.30.0/`，说明见其中 `FUSHI_PATCH.md`），仍走着色器的面板也不会再变灰。
  对话框与提示条是同一类问题（精简 / 标准正文透出，高级圆角外漏一圈），一并修：弹出入口 `showAppDialog` 与 `FushiToast` 判一次，用 `FushiOverPlatformView` 传给里面的玻璃面；库的 `GlassDialog` 原来没有这个参数，在补丁里加了 `platformViewBackdrop`。
  画在正文之上的 Flutter 内容（顶栏标题）也会透出一层清晰的字影：叠层底是透明的，模糊结果半透明，`srcOver` 盖不住原字。补丁把 `adaptive_glass.dart` 里压在平台视图上的那次模糊改成 `BlendMode.src`，直接换掉裁剪范围内的像素。
  标准 / 高级档的对话框（不必在阅读器里）还有同样的叠字：`fushiDialogGlassSettings` 用的是控件的薄玻璃，几乎不模糊，底下的标题和按钮文字和对话框正文叠成一团。改为与精简档同一个强模糊半径（`kFushiThickMaterialBlur`），边缘折射保留。
  菜单右上圆角外还露出一条灰边：「⋯」是一枚独立圆胶囊，菜单打开时只有图标交给形变（`FushiMenuTriggerHost`），圆底留在菜单底下。悬浮面（`FushiAppleFloatingSurface`、`FushiFloatingToolbar` 的实色胶囊、`VideoGlassSurface`、`VideoGlassCircleButton`、`MangaChromeSurface`）改为自带宿主，胶囊里只有这一枚按钮时整枚胶囊一起变形成菜单。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_platform_view_on_screen_test.dart`、`fushi/test/widgets/glass/fushi_thick_material_test.dart`（三档对话框的模糊半径）、`fushi/test/widgets/glass/fushi_capsule_menu_morph_test.dart`（整枚胶囊交给菜单）；真机像素看 `fushi/integration_test/ios_reader_blank_tap_itest.dart`（在正文上按三个画质档各开一次菜单，编排脚本留整屏截图）。
- **备注**：着色器输出只能在 iOS 引擎上看，widget 测试覆盖不到，靠上面的截图。
