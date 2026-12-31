## BUG-7026 · 命运石之门（SGRE）装第三方配音补丁后，游戏有声但取不到语音
- **报告**：2026-12-11（应用内反馈 P0w1hfR6VW，Windows 3.4.2，STEINS;GATE RE:BOOT + 2009 配音补丁）；2026-12-30 拍板选 a「改成读包自带的偏移表来定位」。
- **真实性**：⚠️ 代码层面成立，未用真实补丁包复现（手上没有样本）。根因：`native/galgame_hook/hook/adapters/sgre_voice_archive.h:108-121` 的 `FindSgreVoiceArchiveResourceParts` 找到音频正文后，按「fmt(18) + 2 字节零 + dpds + 正文」的固定距离往前倒推 fmt / dpds。这个距离只是官方打包器对齐的结果，真正的位置写在正文所属 PSB 条目自己的块偏移表 / 长度表里；重新打包后块与块紧挨着或顺序不同，倒推就落在错误位置，整条语音被放弃。
- **[x] ① 已修复** — 新增 `hook/adapters/sgre_voice_archive_parts.h`：从正文往前找最近的合法 PSB 头，读块偏移表与长度表，按内容认定三块（正文块起点等于命中位置、dpds 与运行时表逐字节相等、fmt 是 18 字节 WMAUDIO2），顺序与填充以表为准。偏移、长度、数量、位宽都先查范围再读，越界、溢出、重叠、多个不同 fmt 一律拒绝；坏文件能引起的工作量有上限。官方布局的原检查原样保留并先行，原来能解析的包结果不变。
- **[x] ② 已加自动化测试** — `native/galgame_hook/tests/sgre_voice_archive_test.cpp`（合成包：官方布局、去掉 2 字节、顺序相反、正文在前、相邻条目不串、越界 / 溢出 / 重叠 / 歧义、元数据逐字节变异与截断）。
- **备注**：未用真实补丁包验证，也没有在官方包实物上确认 PSB 表（格式按 PSB 公开结构实现），所以保留官方布局检查；在官方包上确认后可删掉 `MatchSgreOfficialLayout`。`engine-support.yaml` 状态不变，仍是 `implemented_unverified`。
