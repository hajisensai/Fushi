## BUG-6425 · 扫描播放列表清单时，文件已不存在的集和 CD 音轨也照样入库
- **报告**：2026-12-24（整合原盘后重扫视频来源时在本机库实测）：`fushi_cli library scan --source` 一次入库 59 条指向已不存在文件的集（`.m3u8` 里写的是旧盘符路径），并把抓轨目录里的 `.m3u` 各建成一个视频合集（9 个合集、36 条 FLAC）；部分文件名是乱码，与清单文本解码有关，未细查。
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart` 的清单导入循环（`parseM3u8` 之后）只判清单是否为空，不看条目文件在不在，也不分音频与视频，就交给 `reconcileSplitPlaylist` / `admitSplitPlaylist`。
- **[x] ① 已修复** — 自动扫描在拆集前通过 `playlist_scan.dart` 排除纯音频和无法确认存在的本地文件。重扫时，离线卷上仍在清单里的原成员只保留、不新增。整份清单没有可用集时保留原合集。纯音频清单所在目录不再仅因清单被视作视频目录，音轨仍能交给音乐库。HLS 整条入库，网络流不逐集探测。
- **[x] ② 已加自动化测试** — `fushi/test/media/source_library/source_library_scanner_test.dart` 覆盖抓轨目录、混合清单、无效清单、文件恢复和重复扫描。`packages/fushi_engine/test/media/video/video_library_intake_test.dart` 覆盖离线成员、增删、进度、文件 URI 及网络流。`packages/fushi_server/test/library_scanner_prune_test.dart` 验证服务端回收缺失集后不会被同一份清单重新导入。
- **备注**：手动导入保留用户列出的集，允许先导清单再放入文件。此次不批量清理旧库中的误入条目，清单文本乱码仍待单独核实。
- **复核**（修复前，2026-12-27，`3a5b24fa2cc`）：`source_library_scanner.dart:5420–5457` 将非空清单交给重扫对账或首次导入。`video_library_intake.dart:434,513–541,579–596` 对清单项构造入库请求。重扫时第 529–530 行查文件是否存在，只处理同名改路径且新旧文件都不可见时保留原行的情形，不能拦截新加入的失效路径或音轨。未对真实库执行重扫。
