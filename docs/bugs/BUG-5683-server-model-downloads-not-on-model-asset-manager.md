## BUG-5683 · server-model-downloads-not-on-model-asset-manager
- **报告**：2026-12-01（用户：架构重构 I4 盘点，审计 model-provisioning-duplicated）
- **真实性**：✅ 真（结构缺口）。服务端 admin「拉模型」（`packages/fushi_server/lib/src/admin/admin_api.dart:1512` `_pullModel`）按任务表的 `subject`（`ja` / `ja@mixedAudio` / `ocr:<key>` 这类请求串）单飞，自己写一份「plan → `downloadModel` → 再 plan 复核」（`admin_api.dart:1545-1565`）与 OCR 的 `downloadModels` 直下（`admin_api.dart:1524`）。同一个包目录可能被两个不同 subject 同时写（语言串与「语言@素材」串落到同一个包时），也没有经 I4 的 `ModelAssetManager`（`packages/fushi_engine/lib/model_assets/model_asset_manager.dart`）——app 侧的 ASR / OCR / MOSS / GPU 运行时 / 音乐分析模型已全部收进去。
- **[ ] ① 未修复** — 根本方案：服务端宿主持有一个 `ModelAssetManager`，`_pullModel` 改成 `manager.ensure(<asset>)`，单飞键用资产 id（包 id / OCR 模型 key）而不是请求串，复核交给管理器；任务表只记「哪个任务在等哪个资产」。ASR / OCR 的 provider 需要从 `fushi/lib/src/asr_host/asr_model_assets.dart`、`fushi/lib/src/media/manga/ocr/manga_ocr_model_downloads.dart` 下沉到 `fushi_engine`（它们只依赖上游 `fushi_asr_core` 与引擎的 OCR 服务接口，app 专属的只有 GPU 运行时随行）。没在 I4 做：`admin_api.dart` 是在途分支 arch/server-admin-routes 的核心文件。
- **[ ] ② 未加自动化测试** — 迁移时加：同一包两个 subject 并发拉只起一个写者；拉完复核不齐按失败结束。
- **备注**：同类其余实例见 BUG-5682（本机 TTS 部署包）。
