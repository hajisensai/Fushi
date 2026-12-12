## BUG-5668 · 系统 OCR「重新识别」不清旧逐页缓存，中途取消后重开书旧页被当成本轮成果恢复
- **报告**：2026-12-01（用户：架构审计 manga-ocr「核验补充」第 2 条，ocr-engine-pipeline-per-engine-copy）
- **真实性**：✅ 真 bug。根因：每个逐页引擎各写一套整卷编排，「重新识别」的语义各写各的。
  Lens 在 `fushi/lib/src/media/manga/manga_ocr_job_stream.dart:320`（develop `e095f6213b`）
  开跑前 `discardMangaOcrPageCache`，系统 OCR 那段（同文件 `:398-446`）没有这一步，只靠
  `fushi/lib/src/media/manga/ocr/system_ocr_manga_service.dart:231` 在 `onlyMissing=false`
  时不读缓存、逐页覆盖写。重新识别中途取消，没覆盖到的页还是旧结果，重开书时
  `manga_ocr_cache_recovery.dart` 按文件时间把它们当成本轮成果收回来。
- **[x] ① 已修复** — 按类修：整卷编排收成一份 `packages/fushi_engine/lib/ocr/manga_ocr_volume_runner.dart`
  的 `MangaOcrVolume`，重新识别统一走 `discardPageCaches()`（本签名 + 同源旧签名目录），
  所有逐页引擎（本地 ONNX / Lens / 系统 OCR）经 `mangaOcrPerPageEvents` 同一条路径；引擎
  只剩「识别一页」，写不出各自一套的重新识别语义。导入向导的前台运行也改走同一条事件流
  （以前它自己按引擎分发，本地 ONNX 前台重新识别同样不清缓存）。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_ocr_job_stream_rerun_test.dart`：
  Lens 与系统 OCR 各一组「重新识别：旧逐页缓存先作废，每页都重认，产物里没有旧文字」「只补缺页：
  整卷都在缓存里直接回放」，另钉 `discardPageCaches` 只删本签名与同源旧签名。
- **备注**：未做真机复测（本轮取消真机验证）。
