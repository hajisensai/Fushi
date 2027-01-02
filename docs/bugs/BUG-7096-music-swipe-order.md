## BUG-7096 · 库页横滑未跟随自定义页签顺序
- **报告**：2027-01-02（[GitHub #6276](https://github.com/hajisensai/Fushi/issues/6276)，反馈 jMQ50Hn5Ls）
- **真实性**：✅ 真 bug。修复前 `music/music_library_page.dart:1947` 按枚举拼横滑序，`media_library_shell.dart:572`、`video_library_shell.dart:456`、`home_game_page.dart:366` 同样使用默认序。页签展示时才应用用户排序，导致相邻页和交给首页切模块的边界都可能出错。
- **[x] ① 已修复** — `LibraryChromeSpec.swipeSections` 按组展开排好序的可见页签。Material 和墨水屏监听各组排序，Apple 直接复用外壳的排序结果。导入与诊断页保留原有横滑规则。
- **[x] ② 已加自动化测试** — `music_library_page_test.dart` 在已挂载的音乐库改序后右滑到新首项并验证越界。 `library_layout_test.dart` 在两套外壳下检查跨组、失效项和末项越界。
