## BUG-6979 · Windows 复习卡释义与笔记编辑器释义预览空白，根因未定位
- **报告**：2026-12-31（应用内反馈 ssWHUKQUEG：Windows 11 build 26300、200% 缩放、3.4.2；复习卡背面不显示释义，「编辑笔记」里主释义空白，点「编辑文字」能看到内容，点完成又变空）
- **真实性**：⚠️ 现象可信，**根因未定位**，没有 Windows 环境，未复现。
- **已确认**：字段里有内容（原生文本编辑器能显示），不是制卡漏写。两处空白是同一个部件：卡面 WebView（`fushi/lib/src/pages/implementations/srs/srs_card_face.dart` `SrsWebCardFace`；编辑器预览见 `srs_field_editors.dart` `_buildStructured`），「编辑文字」走的是原生编辑器。日志 `SrsWebCardFace.pageOffset note-editor#MainDefinition` 报正文高 126、视口 699×124，说明页面已加载、脚本在跑、内容有真实高度，但屏幕上没有像素。
- **已排除**：WebView 创建失败、外壳加载失败、换卡脚本抛错（日志里没有 `creationFailed` / `shellLoadFailed` / `setCard`）；释义被判为空而隐藏（高度不为 0）；复习截图做边缘检测，空白区里没有任何淡色字迹。查词弹窗同为 WebView，显示正常。
- **剩余嫌疑**：Windows 的 WebView 纹理没有把画好的帧交给 Flutter（与 BUG-4100 的嫌疑 2 同类）；或文字颜色与背景完全相同。日志里另有三条 `PlatformException(invalidArguments)`，来自 WebView 平台通道一类的调用，时间与空白对不上，未能解释。随日志上传的帧捕获记录是上一次运行的，里面没有这两处视图。
- **还差的证据**：空白时拖动窗口改变大小、切换深浅色，释义会不会出现（出现 = 纹理没交帧；只有切换颜色才出现 = 配色）；空白当次运行之后再启动一次上传的日志（其中才有那一次的帧捕获记录）。
- **[ ] ① 未修复** — 定位后再修，不用延时重试或强制重载遮盖。
- **[ ] ② 未加自动化测试** — 定位后补。
