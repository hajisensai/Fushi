/// 全应用唯一的本机模型资产管理器（[modelAssets]）。
///
/// 语音识别模型包、歌曲档人声分离模型、MOSS、漫画 OCR 模型、Windows GPU 运行时
/// 都经它装：同一份目录同一时刻只有一个写者，安装订阅归进程而不归页面（关掉
/// 弹层 / 离开设置页下载照跑），进度、最近一次失败原因、取消在设置页、各弹层与
/// `fushi_cli models` 之间互相可见。调度规则全在引擎的 [ModelAssetManager]；各种类
/// 的就绪判据与安装在各自的 adapter（`asr_model_assets.dart`、
/// `gpu_acceleration.dart` 的 `GpuRuntimeAsset`、`video_subtitle_model_ports.dart`
/// 的 `MossModelAsset`、`manga_ocr_model_downloads.dart` 的 `MangaOcrModelAsset`、
/// `music_audio_analysis_service.dart` 的 `MusicAnalysisModelsAsset`、
/// `manga_panel_model_service.dart` 的 `MangaPanelModelAsset`、
/// `manga_upscale_controller.dart` 的 `MangaUpscaleModelAsset`、
/// `silero_vad_model_asset.dart` 的 `SileroVadModelAsset`）。新的本机模型下载
/// 一律写成 provider（守卫 `model_asset_provisioning_guard_test.dart`）。
/// 要 Flutter `Listenable` 时用 `EngineListenable(modelAssets)` 或按包 / 按模型的
/// 视图（`AsrModelDownloads` / `MangaOcrModelDownloads`）。
library;

import 'package:fushi_engine/model_assets/model_asset_manager.dart';

/// 见文件头。
final ModelAssetManager modelAssets = ModelAssetManager();
