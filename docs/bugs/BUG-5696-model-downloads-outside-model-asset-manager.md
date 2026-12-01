## BUG-5696 · model-downloads-outside-model-asset-manager
- **报告**：2026-12-01（用户：架构重构 I4 复审 PR #4731，「同类实例没有盘全」）
- **真实性**：✅ 真（结构缺口）。下面三处本机模型下载没经 `packages/fushi_engine/lib/model_assets/model_asset_manager.dart` 的 `ModelAssetManager`，各自没有（或只有页面级的）单飞，同一份目录可能被两个写者同时写（BUG-3693 那类）、进度 / 失败原因 / 取消在别处看不到：
  - Galgame 回环语音检测的 Silero VAD：`fushi/lib/src/mining/gal_loopback_voice_detector.dart:191`（`_ensureModel` 直接 `ModelFileDownloader().downloadAll`，无单飞、无取消、无进度）。
  - Galgame 查词校准 OCR 模型：`fushi/lib/src/ocr/gal_lookup_calibration_ocr.dart:155`（`GalCalibrationOcrModels.download`），入口 `:2423`。
  - SRS RWKV 调度模型：`packages/fushi_engine/lib/srs/srs_rwkv_models.dart:186`（`SrsRwkvModels.download`，取消做得对，但单飞只在 `srs_rwkv_panel.dart` 页面里）。
  - 服务端两处同类见 BUG-5683（`admin_api.dart:1551`），另有 `packages/fushi_server/lib/src/cli.dart:798`（`models download` 直接 `service.downloadModel`）与 `packages/fushi_server/lib/src/commands/ocr_commands.dart:1191`（分镜模型直下）同一类，随 BUG-5683 一起收。
- **[ ] ① 未修复** — 根本方案：三处各写一个 `ModelAsset` provider（VAD：就绪判据 = 任一 ASR 包目录或专用目录里有字节数对的 `silero_vad.onnx`；校准 OCR：`GalCalibrationOcrModels.status`；RWKV：`SrsRwkvModels.isReady`，安装即各自现有的 download 流），调用方改成 `modelAssets.ensure(...)`，删掉页面级单飞。fushi_engine 里的 RWKV provider 放引擎侧（管理器本来就在引擎）。没在 #4731 做：VAD / 校准 OCR 属 Galgame Hook 领域（开工前必须按 `docs/agent/galgame-hooking.md` 全流程），RWKV 面板要连同 UI 状态一起改，单开一批。
- **[x] ② 已加自动化测试** — `fushi/test/model_assets/model_asset_provisioning_guard_test.dart`：lib 下出现模型下载原语（`ModelFileDownloader(` / `MangaOcrModelDownloader(` / `.downloadModel(`）的文件必须是 `ModelAsset` provider、或登记为某个 provider 包着的下载原语、或登记本 BUG / BUG-5683；登记只减不增，收编一处删一条。
- **备注**：同类已收编的：ASR 包 / 歌曲档 / MOSS / 漫画 OCR / GPU 运行时 / 音乐分析模型 / 漫画分镜模型 / 漫画超分模型。
