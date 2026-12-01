## BUG-5682 · tts-local-installers-not-on-model-asset-manager
- **报告**：2026-12-01（用户：架构重构 I4 盘点，审计 model-provisioning-duplicated）
- **真实性**：✅ 真（结构缺口，无用户可见故障报告）。本机 TTS 部署包各自带一套「单飞 + 进度 + 失败原因 + 取消」：`packages/fushi_engine/lib/tts/local/irodori_local_package.dart:577`（`IrodoriInstaller`，`LocalInstallRun` 单飞 + `step` / `receivedBytes` / `failure`）、`packages/fushi_engine/lib/tts/local/voicevox_local_engine.dart:488`（`VoicevoxInstaller`，同上）、GPT-SoVITS 整合包同类。I4 已把 ASR 包 / 歌曲档 / MOSS / 漫画 OCR / GPU 运行时 / 音乐分析模型收进 `packages/fushi_engine/lib/model_assets/model_asset_manager.dart` 的 `ModelAssetManager`，这三家还没进。
- **[ ] ① 未修复** — 根本方案：`ModelAssetProgress` 增加「阶段」（下载 / 解压 / 装 Python / 装依赖）与日志尾两个可选字段，三家安装器改成 `ModelAsset`（就绪判据 = 各自的 install state / marker，安装流把阶段与日志一并报出），删掉 `LocalInstallRun` 与各安装器自己的 `step` / `receivedBytes` / `failure`，部署页与 `ctl_settings_model_routes.dart` 的 TTS 段只读管理器快照。没在 I4 一起做：阶段 / 日志要扩 `ModelAssetProgress` 契约、三家的失败分类（`IrodoriInstallFailure` / `VoicevoxInstallFailure` 的 UI 文案）要保留，改面与 I4 本体同量级，单开一批做。
- **[ ] ② 未加自动化测试** — 迁移时把 `voicevox_local_engine_test.dart` 等安装器单测改成经管理器跑（单飞 / 取消等收尾 / 失败原因可查）。
- **备注**：同类其余实例见 BUG-5683（服务端拉模型）。
