## BUG-6290 · 设置页分组跳转条与懒加载列表互相推，停着也无休止重排
- **报告**：2026-12-21（开发 TTS 声音列表时发现，非用户报告）
- **真实性**：✅ 真 bug，旧代码上测试复现（`pumpAndSettle` 永不停）。修前 `fushi/lib/src/utils/components/settings_section_anchor.dart:94` 的 `_unregister` 把「被懒加载列表回收」当成「分组没了」，跳转条因此只认已挂载的分组。条的高度又经 `fushi/lib/src/settings/settings_kit_core.dart:1936` 的 `_onJumpBarHeight` 变成正文顶部让位：条一出现，卡在加载边缘的分组被推出去回收，条消失，正文回来，分组又建出来，如此循环。同一根因还让滚远的分组从跳转条里消失、跳不回去。只影响正文用懒加载列表的设置页；主设置页一次建完，不受影响。
- **[x] ① 已修复** — `SettingsSectionSpy` 按最后的位置记住懒加载列表回收的分组，重新建出来时认回原 id，也能直接跳过去；滚到它的位置却没建出来，才算真的删了。
- **[x] ② 已加自动化测试** — `fushi/test/settings/settings_section_spy_lazy_list_test.dart`：加载边缘不循环、回收的分组留在条里且可跳回、删掉的分组离开跳转条（懒加载 / 非懒加载、回收期间删除）。前两条在旧代码上为红。
- **备注**：未在真机上复测。
