## BUG-5824 · remote-graphic-subtitle-temp-handjoin
- **报告**：2026-12-03（第 3 批 D3 PR #4843 定向验证时撞见；不是 D3 引入，`origin/integration/batch3` 上就红）
- **真实性**：✅ 真红。守卫 `fushi/test/storage/storage_area_derivation_guard_test.dart`「没有不经登记表从数据根手拼的目录 / 状态文件」报 `fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:6359`：远端图形字幕轨下载在 `tempDirectory()` 返回的目录下手拼 `fushi_remote_graphic_<id>_e<集>_s<轨>_<微秒>` 文件名（引入提交 `6f365137ea`，经 `d310c3fe1d` 进集成分支）。清单「只许减」，这一处是新增。
- **[ ] ① 未修复** — 根本方案：一次性下载载荷走专属临时根 `createScratchTemp('fushi_remote_graphic_')` 拿独占目录（各次下载天然不撞名，不再靠微秒后缀），解析完连目录一起删；`tempDirectory` 形参随之删掉。归视频字幕那条流修，不在 D3 范围。
- **[ ] ② 未加自动化测试** — 守卫本身就是回归测试（修完转绿）；另补一条并发两次下载不互相截断的单测。
- **备注**：
