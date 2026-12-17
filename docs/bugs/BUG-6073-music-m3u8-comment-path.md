## BUG-6073 · 歌单导出漏掉以井号开头的相对路径
- **报告**：2026-12-12（反馈 Raxn6jpE3Y，HBK-AUDIT-226）
- **真实性**：✅ 真 bug。原 fushi/lib/src/media/music/music_local_playlists.dart:438-446,461-463 原样写入相对路径。native/fushi_music/src/playlist.rs:40-51 在去除首尾空白后跳过以 # 开头的行，导出到同目录再读会漏掉这种文件或文件夹内的曲目。
- **[x] ① 已修复** — M3U8 编码器统一检查输出路径行，可能被识别为指令或注释的相对路径加 ./ 目录段，保留文件原名。
- **[x] ② 已加自动化测试** — fushi/test/media/music/music_playlist_import_e2e_test.dart 的 BUG-6073 用真实音频走导出、原生解析和扫描入库，核对特殊文件名、目录与普通曲目的顺序和数量。
