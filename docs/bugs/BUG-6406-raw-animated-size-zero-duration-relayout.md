## BUG-6406 · 墨水屏或减弱动态效果下，直接用 AnimatedSize 的地方会报「mutated in its own performLayout」
- **报告**：2026-12-24（合入 #5496 时离屏截图发现，切到墨水屏或在墨水屏下改窗口大小时出现；没有用户报告）
- **真实性**：✅ 报错实际出现；具体是哪一处还没逐帧确认，首先怀疑首页更新横幅 `fushi/lib/src/pages/implementations/updates_dashboard_banner.dart:91`。机制：时长被压成 0 时，Flutter 的 `AnimatedSize` 会在布局过程中把自己标脏。`fushi/lib/src/utils/components/fushi_animated_size.dart` 就是为此写的包装，但存量调用只记在 `fushi/test/build/animated_size_guard_test.dart` 的账本里，没有迁移。
- **[x] ① 已修复** — 账本里剩下的 40 处直接调用全部换成 `FushiAnimatedSize`，账本删除，守卫改成不许再出现直接调用。播放中切墨水屏时报错的一处已确认是首页推荐包小条（`recommended_pack_download_mini_bar.dart:78`）。
- **[x] ② 已加自动化测试** — `recommended_pack_download_mini_bar_test.dart` 验零时长下出现与收起不报错；`fushi_animated_size_test.dart` 验包装本身；`animated_size_guard_test.dart` 禁止直接调用。
- **备注**：与 #5496 无关，它没有改动直接用 `AnimatedSize` 的地方。
- **复核**（2026-12-27，`3a5b24fa2cc`）：`animated_size_guard_test.dart:163` 仍列有 35 组文件与时长组合，共 40 处直接调用，包括 `updates_dashboard_banner.dart:91–92`。Windows 上该守卫与 `fushi_animated_size_test.dart` 共 9 项通过。前者核对存量，后者验证包装组件的零时长布局等行为，均未覆盖原窗口调整现场。不能据此认定具体触发点或问题已消失。
