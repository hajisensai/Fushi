## BUG-5927 · Anki import inflates and SHA-1 hashes every media file on the UI isolate
- **报告**：2026-12-01（同 BUG-5925 的实测包：用户反馈导入时应用一直卡顿）
- **真实性**：✅ 真 bug。导入流程跑在 UI isolate，每个媒体文件的 CPU 活都在它上面：
  - `packages/fushi_engine/lib/srs/apkg/srs_zip_file_reader.dart` `srsReadZipEntry`：异步读出压缩数据后在调用方 isolate 上同步 `ZLibDecoder` 解压；
  - `packages/fushi_engine/lib/srs/srs_media_store.dart` `store`：同步 `sha1.convert(bytes)` 定内容寻址名；目标已存在时 `_write` 再读出旧文件整份重算一遍 SHA-1 核对（重导入时同样的 CPU 再来一次）。
  - 实测包 14.5 万媒体 / 2.4 GB：inflate 10.5 s + SHA-1 15.8 s 的 CPU 全在 UI isolate，单个文件最多 12 ms，16 路并发预存时接连成串，界面掉帧。
- **[x] ① 已修复**（提交 `8cead55083`）— 媒体来源改成可发送的描述（`srs_media_source.dart`：`SrsZipMediaSource` / `SrsFolderMediaSource` / 测试用的 `SrsMemoryMediaSource`，`SrsAnkiPackage.mediaSource`），一次导入起一个小 worker 池（`srs_media_loader.dart` `SrsMediaLoader`，`spawnOwnedIsolate`，最多 4 个，第一次取媒体才起、导入结束关），worker 里同步读条目、解压、解 zstd、算 SHA-1，字节经 `TransferableTypedData` 交回。落盘回调契约改为 `SrsImportMediaSink(name, bytes, sha1)`，媒体库新增 `SrsMediaStore.storeHashed` 直接用这个哈希；已存在文件的核对从「重算 SHA-1」改成逐字节比对（名字已是内容哈希，等价；8 字节一比）。共享样式文件（少量小文件）仍走 `SrsAnkiPackage.mediaBytes`，是调用方 isolate 上唯一的包内读。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/apkg/srs_media_loader_test.dart`：zip 条目解压 / zstd / 哈希、缺条目、坏 zstd 报损坏且池子继续可用、64 路并发分到 3 个 worker 结果各归各、媒体目录越界名字不读、关闭后再取报错、未用过的池子不起 worker、`storeHashed` 对长度相同的坏文件重写（含未对齐视图）、守卫（导入流程不出现 `sha1.convert(`，`_storeMedia` 经 `media.load`，`pkg.mediaBytes(` 只剩共享样式一处）；`srs_apkg_import_test.dart` 的落盘回调逐个核对传入的哈希就是那份字节的 SHA-1。
- **备注**：worker 数取 `min(4, 核数 - 2)`：留核给 UI 与原生导入。
