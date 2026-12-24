## BUG-6421 · Apple 合集页头横幅与获取封面、清除封面与删除合集图标相同
- **报告**：2026-12-24（#5496 合入后离屏实看合集页截图时发现）
- **真实性**：✅ 真 bug。`fushi/tool/icons/gen_fushi_symbols.py` 的 Apple 字形表里 `imageSearch` 与 `image` 都映射到 `photo`，`deleteSweep` 与 `delete` 都继承 `trash`；合集页头恰好把这两对并排放。
- **[x] ① 已修复** — `imageSearch` 的 Apple 字形改成带圈放大镜；新登记 `imageClear`（Symbols `hide_image`，Apple 是带叉的图框）给「清除已获取的封面」，删除合集独占垃圾桶。字体子集与 `fushi_icons.g.dart` 由脚本重新生成。
- **[x] ② 已加自动化测试** — `fushi/test/pages/collection_detail_poster_hero_test.dart`「页头图片动作与删除在 Apple 外观下各是各的字形」。
- **备注**：`imageSearch` 的其它用处（以图搜索）在 Apple 外观下也一起换成带圈放大镜，此前同样与「图片」分不清。
