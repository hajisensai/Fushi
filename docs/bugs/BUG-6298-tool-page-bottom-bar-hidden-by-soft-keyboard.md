## BUG-6298 · 工具页底部的保存 / 取消键被软键盘盖住
- **报告**：2026-12-22（反馈 `usHJoA_U2o` 的前半：iOS 上 CSS 编辑器的保存键被键盘挡住）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/utils/components/fushi_material_components.dart` 的 `FushiToolScaffold` 把动作条原样交给 `Scaffold.bottomNavigationBar`）
- **[x] ① 已修复** — `FushiToolScaffold` / `FushiPageScaffold` / `FushiMastheadScaffold` 的底部动作条统一经 `FushiKeyboardFollowingBar`，键盘弹起时上移到键盘上沿；多行编辑面板 `FushiEditorPanel` 在键盘弹着时给出「收起键盘」
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_keyboard_following_bar_test.dart`（四个外壳 × iOS / Android、横屏、收起键盘、源码守卫）；CSS 编辑、系统字体浏览、文本处理编辑、Lapis 样式编辑各一条手机尺寸的键盘用例
- **备注**：同一反馈的后半（查词弹窗关不掉）缺信息，不在本条范围。没有在 iOS 真机上复测

### 根因

`Scaffold.resizeToAvoidBottomInset` 只缩 body，`bottomNavigationBar` 始终贴窗口底边，键盘
弹起时整条压在键盘下面。多行编辑框的回车是换行，iOS 键盘又没有收起键，保存键够不着。
Android 是同一套布局，同样受影响。

### 同类盘点

- 底部动作条 + 输入框、经共享外壳：书籍 CSS 编辑、系统字体浏览、galgame 文本处理编辑、
  Lapis 样式编辑、Apple 整页形态的对话框（`FushiAppleSurface`）——全部由外壳修好。
- 后三个编辑 / 浏览页的窄屏布局有定高预览，动作条上移后可用高度变小会溢出，改成按可用
  高度取比例；系统字体浏览页搜索时收起样张，改样张文字时才留着。
- 多选底栏（漫画系列、在线番剧、合集详情）的页面没有内嵌输入框，不受影响。
- 首页与副屏外壳的主导航底栏本就该留在键盘后面，不改。
- 手机横屏键盘以上不足 320 时动作条不上移（会把输入区挤没），先收键盘再点。
