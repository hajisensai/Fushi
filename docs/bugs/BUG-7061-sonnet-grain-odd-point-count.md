## BUG-7061 · 歌词动画「商籁」开后期颗粒时，部分窗口大小下每帧报错、画面出不来
- **报告**：2027-01-01（应用内反馈 KKaUdtG5-G）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_painter.dart` `_paintGrain`：点数由面积取整得来，可能是奇数，又直接当坐标数组长度传给 `drawRawPoints`；该接口要求长度是偶数（x、y 交错），奇数就抛错，整帧画不完。
- **[x] ① 已修复** — 先定点数，数组长度恒为点数的 2 倍；颗粒密度和上限不变。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/modes/sonnet_visualizer_test.dart`「胶片颗粒在 …… 下不抛错」，四个尺寸 × 两档强度，旧代码在其中两个尺寸上红。
- **备注**：同目录另外四处 `drawRawPoints`（街景天气、隐喻纹理、摆锤、坦培拉）都按「点数 × 2」建数组，长度恒偶，没有同样的问题。
