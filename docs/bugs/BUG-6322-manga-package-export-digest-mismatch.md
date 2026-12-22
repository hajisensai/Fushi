## BUG-6322 · 有声漫画导出期间成品被改，打出来的包自己校验不过
- **报告**：2026-12-22（#5376 审查报告里的编号 6254；修复取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认，未实测复现）。`fushi/lib/src/media/manga/audio/manga_audio_package_export.dart` 先把每个源文件读一遍算摘要写进 `package.json`，再由 `manga_audio_package_io.dart` 重新读一遍写进 zip；两遍之间没有拿 `mangaAudioWriteGate`，`manga_audio_volume_busy.dart` 也不把「正在导出」算作忙，标注 / 生成 / 编辑能在中间改掉文件，对方导入时摘要校验失败。
- **[x] ① 已修复** — 每个文件只读一次，同一份字节既算摘要又写包，`package.json` 最后写；整个导出在涉及各卷的写锁内进行，拿到锁后重新列一次文件表（等锁期间前一个写入可能已换过成品）；导出任务像导入一样占住卷，标注、生成与重叠的导入 / 导出都会被拒并说明原因。
  包格式没有变：版本号、字段、路径、摘要算法都照旧，只是 `package.json` 从第一条变成最后一条；读取端按名字在中央目录里找它，新旧版本互相都能导入。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/audio/manga_audio_package_roundtrip_test.dart`（导出中途改盘仍自洽、写入等锁、锁内重新计划、超过内存上限的条目、占卷互斥）。
- **备注**：导出一整个系列时，对其中任何一卷的手动编辑要等导出结束才落盘。
