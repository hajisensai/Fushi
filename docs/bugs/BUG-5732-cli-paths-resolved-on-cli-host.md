## BUG-5732 · cli-paths-resolved-on-cli-host
- **报告**：2026-12-01（第 3 批 N1 复审 nit，PR #4753）
- **真实性**：✅ 真问题（代码路径推出，未实测）。`fushi_cli` 把「app 那台设备上的路径」类参数在 CLI 这一侧用 `ctlAbsolutePath`（`packages/fushi_cli/lib/src/ctl_commands.dart:271`，`p.normalize(p.absolute(raw))`）按 CLI 的工作目录与平台补成绝对路径再发。CLI 连的是另一台 host（`--device` / 远端 host）时，相对路径会按 CLI 机器的 cwd 解析，Windows 盘符路径在 posix CLI 上还会被当成相对路径拼坏。用到它的有约 30 处（`data_commands.dart` 的 scan / import / export、`library_commands.dart`、`music_commands.dart`、`music_import_commands.dart`、`reader_commands.dart`、`game_commands.dart`、`game_hook_code_commands.dart`、`dictionary_commands.dart`）。其中一部分是「CLI 本机文件」（CLI 自己读的 `--file`，如 `game_commands.dart:1090`、`library_commands.dart:1286`），按 CLI 解析是对的；其余是交给 app 的路径，语义上属于 app 那台设备。
- **[ ] ① 未修复** — 根本方案：`OpSpec` 的路径参数带上语义角色（「CLI 本机文件」/「目标设备上的路径」），CLI 只对前者做 `ctlAbsolutePath`，后者原样交给 app，由 app 按自己的平台校验绝对路径（与 `dl relocate --to` 已改的做法一致：`ctl_download_job_routes.dart` 的 `_relocationOf` 只认这台设备上的绝对路径）；再加一条守卫，禁止 `ctlAbsolutePath` 出现在角色为「目标设备路径」的参数上。手写 `CtlRoute` 的老命令随操作目录迁移一并收口。
- **[ ] ② 未加自动化测试** — 修复时补：CLI 侧「目标设备路径原样透传」的参数化用例 + app 侧相对路径 400。
- **备注**：N1 只修了它自己新增的 `dl relocate --to`（PR #4753），整类未动，避免在 N1 里扩范围。
