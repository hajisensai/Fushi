## BUG-6389 · 扩展目录多列时安装进度条把卡片撑溢出 18px
- **报告**：2026-12-22（修 BUG-6386 后用真扩展走全流程时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/manga/extension_management_tile.dart` 的 `_RenderExtensionCatalogRow.performLayout`：第一遍量出整行最高的卡片，第二遍用紧约束（宽高都钉死）重排。紧约束让卡片成为布局边界，之后卡片自己长高（安装进度条展开、「包含的源」展开）传不到这一行，行高停在旧值，内容在卡片里溢出。漫画 / 视频 / 小说三个扩展目录共用这一行，宽度够排两列以上就中招。
- **[x] ① 已修复** — 第二遍只给最小高度、不封顶，并继续依赖子项尺寸；卡片长高时整行重新量高。首页小组件面板（`home_dashboard_widgets.dart`）早先同样的问题也是这样修的；其余自绘行没有这种写法。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/extension_catalog_row_test.dart`「多列时一张卡开始安装，整行跟着长高、不溢出」，M3E 与 Cupertino 各一条，逐帧检查展开与收起；换回旧写法两条都红。
- **备注**：Linux 桌面 app 上装真扩展复测，安装过程不再报溢出。
