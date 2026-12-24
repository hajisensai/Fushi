## BUG-6457 · AI 助手能不经确认换掉 App 之后要启动的程序
- **报告**：2026-12-24（代码审查，https://github.com/hajisensai/Fushi/issues/5734）
- **真实性**：✅ 真 bug（沿代码路径验证，未在 Windows 上实跑）。`settings.model.link` 声明成普通写操作：模型给个目录就把本机 GPT-SoVITS 指过去，之后 `settings.model.start`、甚至任意一次朗读的自动拉起都会执行那里的 `runtime/python.exe`。根因是参数角色只分「读 / 写」，「之后会被执行」被归进了 `readPath`。同类还有 `game.edit` 的 exe / 工作目录 / 启动参数、`settings.set` 写 Anki 桌面程序位置（制卡时自动启动）、`settings.item.add` 往 mpv Lua 脚本列表里加脚本。
- **[x] ① 已修复** — 新增参数角色 `OpParamRole.execTarget`，声明它的操作必须先确认（`validateOpSpec` 登记期强制）；模型给的网络共享路径（含 `\\?\UNC\` 写法）在出确认卡片、碰文件系统之前就拒，`settings.model.download` 的安装目录同样拒。Anki 程序位置与 Lua 脚本列表改成 `userOnly`（AI 导入脚本仍可走要确认的 `video.player.mpv_lua_scripts_import`）。确认卡片不再把参数截成 3 行；外部 MCP 的确认框把这类参数排在最前，长文本挤不掉它。用户自己在界面 / `fushi_cli` 里的操作不变。
- **[x] ② 已加自动化测试** — `packages/fushi_cli/test/ops/op_spec_test.dart`、`fushi/test/ops/op_write_path_confirm_guard_test.dart`、`fushi/test/ops/ctl_settings_body_anki_test.dart`、`fushi/test/settings/settings_cli_misc_rows_test.dart`、`fushi/test/pages/ai_agent_answer_binds_entry_test.dart`、`fushi/test/ai/mcp/ai_mcp_tool_host_test.dart`。
- **备注**：`settings.model.start` 没加确认：朗读会自动拉起同一个服务，在「启动」上拦挡不住；能换目录的入口都已要用户点头，启动的只会是用户认可过的目录。
