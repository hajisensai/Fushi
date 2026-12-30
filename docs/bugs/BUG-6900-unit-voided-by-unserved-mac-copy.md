## BUG-6900 · 替 GitHub 跑的分片：Mac 没空跑额外一份就整片作废
- **报告**：2026-12-30（用户：自己的机器跑了快一小时，一片都没帮上）
- **真实性**：✅ 真 bug。PR #5998 的第 12～15 片各约 450 个文件，没有红的，却全部作废。源码里按 `Platform.isMacOS` 分支的文件会在 Windows 和 Mac 上各跑一份；Windows 那份绿了，Mac 那份因为 self-mac 可用内存 6.5～7.0 GB、不到这类批次登记的 7168 MB，wight-mac 又被暂停，等满 10 分钟没跑成。`fushi/tool/local_gate.dart` 的 `gateSuitesAgain` 又把它当「云端没证明」重跑，再等 10 分钟，最后 `judgeRunAgain` 判整片失败。而这一片替代的 GitHub 分片只在 Linux 上跑，本来就没有 Mac 那一份。
- **[x] ① 已修复** — `readGateDistRun` 把「别的平台已绿、只是 Mac / Windows 额外那份没机器有空」单独列出（`GateDistRun.unservedCopies`）；分片不为它重跑，也不因它作废，结果里写明少了哪几份。Mac 有空时照跑，红了照样挡。配置里根本没有能跑的机器、哪个平台都没绿、有红的，仍不算数。
- **[x] ② 已加自动化测试** — `fushi/test/tools/local_gate_test.dart`「替 GitHub 跑的一片只差别的平台额外那一份」、`local_gate_baseline_test.dart`「no machine free for a copy on another platform」。
- **备注**：只改整套分片；整包测试和定向测试的判定不变。第一次的 10 分钟等待与这一片其余文件同时计时，没有另外缩短。
