## BUG-7100 · 音乐详情页：排法切换按了没反应，简介的「折叠」压在文字上
- **报告**：2027-01-02（用户：「折叠有问题，而且切换样式不生效」，在线专辑页截图）
- **真实性**：✅ 真 bug，两个独立根因。
  - 切换不生效：封面网格布局（升级上来的老用户与 Apple 外观的出厂值）下 `musicCoverBlocksActive`（`music_collection_view.dart`）恒为 false，没有网格卡的视图（曲目、艺人、本地歌单）「色块」与「列表」排的都是单列行；而切换键只看是不是墨水屏，照样出现。点击写进了 `music_view_style_tracks`，画面不变。在线专辑、在线 / 本地歌单、艺人页、曲库、服务器曲库、搜索页都是同一问题。
  - 「折叠」压字：`FushiExpandableText`（`fushi_expandable_text.dart`）按 `Text` 量折行，可选文字底下是 `RenderEditable`，行尾给光标留 3px、带 strut，折行会差一两个字，按量出来的末行宽放的「折叠」就压在真正的末行上。
- **[x] ① 已修复** — 切换键只经 `musicViewStyleToggleOffered` 产生，本页此刻没有两种画法就不出；在线专辑页改用与本地专辑页同一份单列 / 双列。简介按正文控件自己的排版参数量（`_BodyText`）。
- **[x] ② 已加自动化测试** — `fushi_expandable_text_test.dart`（30 个宽度逐一核对「收起」不压末行）、`music_plugin_detail_page_test.dart`（专辑单列 / 双列、歌单在两种布局下的切换）、`music_grid_layout_original_view_test.dart`（切换键只在有两种画法时出现）。
- **备注**：封面网格布局下曲目仍没有封面网格画法（反馈 Tj28bZywxp 定的单列行），所以歌单在该布局下不再显示切换键。
