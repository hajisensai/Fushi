## BUG-6444 · 上传到主机的两部日文视频共用一个目录，删一部把另一部也删了
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5720）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart` `_sanitizeVideoIdForPath` 把视频 id 的非 ASCII 字符逐个换成 `_` 当目录名，「葬送のフリーレン 01」和「薬屋のひとりごと 01」得到同一个目录；`_deleteUploadedVideoCopy` 只确认本行的文件在目录内就递归删掉整个目录。文件名也相同时，后上传的还会覆盖先上传的。
- **[x] ① 已修复** — 新目录名追加 id 全串的哈希。旧目录按库里记的实际路径继续使用；删除前查库里还有没有别的行指着目录里的文件，独占才整个删，否则只删本行自己的视频和字幕。重传沿用原目录（换了文件名就收掉旧文件），原目录与别的视频共用时搬去新目录并收掉旧副本。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/sync/uploaded_video_directory_test.dart`（真实库 + 真实磁盘）。
- **备注**：已经被同名覆盖或误删的文件找不回来，要从客户端重新上传。
