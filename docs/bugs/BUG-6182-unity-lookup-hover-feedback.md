## BUG-6182 · Unity 内嵌查词已能点击但悬停无高亮
- **报告**：2026-12-14。MANOSABA 经 BUG-6181 修复后，用户确认点字能弹卡，悬停没有高亮。
- **真实性**：✅ 真 bug。`native/galgame_hook/hook/adapters/unity_mono_lookup.inc:2582` 原来仅消费点击请求，未向项目现有的悬停高亮窗口提交当前可点击字框。
- **[x] ① 修复** — 在 Unity 查词工作线程复用现有高亮请求，悬停与点击共用第 1513 行的命中条件与同一组字框。按窗口 DPI 判断命中，在物理屏幕坐标显示。失焦、未命中、数据过期、已有查词卡或来源撤销时清除该来源的高亮。悬停不发起查词，不改变点击判定与按键归属。
- **[x] ② 自动化测试** — `native/galgame_hook/tests/unity_mono_lookup_test.cpp` 中的 `TestClientHoverAndPress` 覆盖逻辑像素与物理字框映射、临界点、未显示字、无来源字及重叠歧义。
- **备注**：Windows x64 与 Win32 原生测试分别通过 154、158 项。用户已确认普通台词的悬停与点击可用，带振假名的台词另见 BUG-6058。未完整验证前后台切换和触屏。维持 `implemented_unverified`。
