## BUG-6425 · 扫描播放列表清单时，文件已不存在的集和 CD 音轨也照样入库
- **报告**：2026-12-24（整合原盘后重扫视频来源时在本机库实测）：`fushi_cli library scan --source` 一次入库 59 条指向已不存在文件的集（`.m3u8` 里写的是旧盘符路径），并把抓轨目录里的 `.m3u` 各建成一个视频合集（9 个合集、36 条 FLAC）；部分文件名是乱码，与清单文本解码有关，未细查。
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart` 的清单导入循环（`parseM3u8` 之后）只判清单是否为空，不看条目文件在不在，也不分音频与视频，就交给 `reconcileSplitPlaylist` / `admitSplitPlaylist`。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：要区分「文件真没了」和「移动盘 / 网络盘暂时离线」，不能简单按不存在就跳过。用户手动导入清单是否保留缺失集，修时一并定。
