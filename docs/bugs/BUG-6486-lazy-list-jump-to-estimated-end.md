## BUG-6486 · lazy-list-jump-to-estimated-end
- **报告**：2026-12-25（用户：反馈 NFZjAuqxza，呼出 AI 助手没停在最新一条）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/pages/implementations/ai_agent_page.dart:971`（修复前的 `_jumpToLatest`）：对话列表是懒构建的，`maxScrollExtent` 按已建几条的平均高度估算，首帧后只 `jumpTo` 一次；消息长短差别大时停在半路。`_onChanged`（同文件 :976）用同一个估算值，并且不管用户是否正往上翻都拽到底。同类：`ai_video_acquisition_page.dart:127`、`texthooker_page.dart:718 / 1785 / 2012 / 3284`（MD3 与 Apple 两套列表）。
- **[x] ① 已修复** — 新增 `FushiLatestList`（`fushi/lib/src/utils/components/fushi_latest_list.dart`）：倒序列表，最新一条是布局起点、位置恒为 0，与高度无关；停在最新时跟随，翻上去时在同一次布局内按看着的那一条补回位置。上述三个页面（含 Apple 工作台）全部改用它，删掉全部「跳到估算末尾」。倒序列表暴露出的同类方向问题一并修：页头收起 / 顶部遮罩（`extentBefore`）与键盘 / 手柄翻屏（`fushi_focus_scroll.dart`）原先按像素轴判方向，在倒序列表上是反的，统一走 `visual_scroll_metrics.dart`（视频实时聊天面板的键盘翻屏也因此修正）。
- **[x] ② 已加自动化测试** — `fushi/test/utils/components/fushi_latest_list_test.dart`（含「不许再写跳到估算末尾」的守卫）、`fushi/test/pages/ai_agent_opens_at_latest_test.dart`（侧栏 / 底部面板 / 整页夹长回复打开停在最新；翻上去不被拽回）。
- **备注**：用户报告时的 3.4.2 正式版不含上一次修复（BUG-6043），「停在第一条」本身没有在当前代码上复现；这里修的是已核实的估算漏洞。
