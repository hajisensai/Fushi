## BUG-7133 · TyranoScript DOM 语音写盘后，语音索引要等系统通知才看得到它
- **报告**：2027-01-02（#6433 合并门在 self-mac 上红：`galgame_multi_voice_resources_test.dart`「Tyrano DOM 语音」）
- **真实性**：✅ 真 bug。`EngineHookGalAudioSource.storeDomVoiceResource` 写完文件只调 `requestFreshness()`，索引没被告知有变化；`GalVoiceDumpIndex.synchronize()` 在监视器健康、没有待办时直接答内存快照。文件变化通知到得晚（macOS 的 FSEvents 攒批上报），写完紧接着取同组伴音就看不到刚写的那条。清理旧文件那条路早已主动 `invalidate()`，写入这条漏了。
- **[x] ① 已修复** — 新增 `GalVoiceDumpIndex.noteWritten(path)`：应用自己写的文件当场排进增量更新，只读这一个文件，不整目录重扫；系统通知随后再到也只是幂等更新。
- **[x] ② 已加自动化测试** — `fushi/test/mining/gal_voice_dump_index_test.dart`「a file the app wrote is indexed before any watcher event」：监视器一条通知都不发，各平台必现。
- **备注**：同类核对：dump 目录里由应用写或删的只有 `storeDomVoiceResource` 与 `pruneVoiceDump`，其余文件都由注入进程写，只能靠监视器。
