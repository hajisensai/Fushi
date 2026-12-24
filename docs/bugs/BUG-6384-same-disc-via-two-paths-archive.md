## BUG-6384 · 同一张盘经两条路径入库时，归档其中一套会连带删掉另一套还在用的码流，事先不提示
- **报告**：2026-12-23（来源：PR #5489 修复的独立复审）
- **真实性**：✅ 代码路径确认，未在真机复现。归档认「同一张盘 / 同一个文件」只比路径文本（`packages/fushi_core/lib/src/utils/path_identity.dart` 的 `platformPathKey`、`packages/fushi_engine/lib/media/video/disc/disc_streams.dart` 的 `discUnitKey`），不解析映射盘与目录链接。同一个网络目录既以 `Z:\` 又以 `\\nas\share` 加成来源时，库里有两套条目，归档一套，另一套的文件同时消失，确认框不提。
- **[x] ① 已修复（根因）** — PR #5580 归档前解析真实路径再比；解析不了的在库引用，末级名相同就按仍在用处理，音乐库同样（8800b4908a4，`packages/fushi_engine/lib/storage/real_path_resolver.dart`）。
  原方案：删前对候选文件与库内其它引用解析真实路径再比一次，命中按「还有条目在用」处理；普通视频文件与原盘走同一处。
- **[x] ② 已加自动化测试** — `fushi_engine` 的归档与 `real_path_resolver` 测试，含断开的目录链接。真实映射盘断开没有实测。
- **备注**：普通视频文件原来就有这个限制；原盘一次删整张盘，影响更大。
