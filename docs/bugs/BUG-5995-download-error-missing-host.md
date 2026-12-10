## BUG-5995 · 模型 / 引擎下载失败的提示与日志不写失败的地址
- **报告**：2026-12-09（BUG-5994 排查中发现，外部 PR #4711 备注「同类问题一起修」）
- **真实性**：✅ 真 bug（诊断缺口）。ASR 语言包下载失败时 `fushi/lib/src/media/audiobook/asr_models_settings_section.dart:71`（`t.asr_models_download_failed(error: '$error')`）把异常原样拼进提示；`HandshakeException` / `SocketException` 的文本不含请求地址，一个包要从 huggingface.co 与 github.com 两处取文件时，用户与日志都看不出是哪一个主机失败（BUG-5994 靠逐个域名排查才定位到 github.com）。Irodori / GPT-SoVITS / MOSS 一键部署的「下载失败」同样不带地址。
- **[ ] ① 未修复** — 按类修：下载链路的失败在下载器一层（`ResumableDownloader` 与各引擎包的取文件入口）统一包成带「方法 + 主机 + 文件名」的领域异常，提示与日志从它取，不在各提示点逐个拼。
- **[ ] ② 未加自动化测试** — 修复时加：本地服务器让某个文件握手 / 连接失败，断言提示文本与错误日志含该文件的主机名。
- **备注**：BUG-5994（信任根）已修，本条只管诊断信息。
