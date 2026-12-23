## BUG-4794 · 经典版式字幕列表收藏档的筛选分段被截到剩余宽度一半，收藏计数用不满的宽度空着
- **报告**：2026-11-17（PR #3646 / BUG-4781 合入后的独立复审）
- **真实性**：✅ 真问题（BUG-4781 的修法引入）。`fushi/lib/src/media/video/video_subtitle_jump_panel.dart:2013`（筛选可滚区 `Flexible`）与 `:2081`（收藏计数 `Flexible`）同为 flex 1 的松弛 Flexible：Row 把开关 / 导出钮之外的剩余宽度 R 对半分配上限，计数实际只用 min(自身宽度, R/2)，用不满的部分不回补给筛选区，筛选区被截到 R/2。这正是 m3e 版式 BUG-4249（`:2765` 注释）修掉的「对半分」写法。widget 探针实测（收藏档，经典版式，分段内容宽 en 276px / zh 94px；修前数值的视口里还含开关 ~44px）：

  | 面板宽 | en 修前视口 | en 修后视口 | en 计数（修后实占 / 自然宽） |
  |---|---|---|---|
  | 520 | 294.3 | 204.0 | 157.8 / 157.8 |
  | 440 | 214.3 | 164.0 | 157.8 / 157.8 |
  | 400 | 174.3 | 144.0 | 144.0 / 157.8 |
  | 360 | 134.3 | 124.0 | 124.0 / 157.8 |

  英文 520 宽时修前分段 276px 完整可见（被挤掉的是开关），修后分段只露 204px、选中的「Favorites」段被截掉约 72px，而计数一侧空着约 46px。中文分段只有 94px，≥320 宽不受影响；240 / 280 宽修后反而比修前好（修前整行右溢）。
- **[x] ① 已修复** — 经典版式筛选行（`fushi/lib/src/media/video/video_subtitle_jump_panel.dart` `_buildHeader`）改为 `LayoutBuilder`：筛选区按自身宽度排满（上限 = 行宽减缝与固定上界 `_kHeaderIconButtonMaxExtent` 的开关 / 导出钮），收藏计数用 `Expanded` + 省略号拿剩余宽度，与 m3e 版式 BUG-4249 同口径。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_subtitle_list_show_effects_toggle_test.dart` 已覆盖经典收藏档 520 / 420 宽及显式英文 locale 520 宽断言：筛选分段完整可见（`maxScrollExtent == 0`）、特效开关直接命中且落在面板内、收藏计数在行内不溢出。
- **备注**：真机未复测，以上为 widget 测试探针数据（dist worker wight-mac，macOS arm64）。
