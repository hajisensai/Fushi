## BUG-5909 · 下载失败留下的 0 字节 / 半截 libwebrtc zip 被下次构建当成已下载
- **报告**：2026-12-07（合并任务第三轮登记的遗留）
- **真实性**：✅ 真 bug（本机 CMake 4.3.3 实测机制；现场磁盘上暂未找到坏文件）。根因在上游 flutter_webrtc 的
  `third_party/CMakeLists.txt`（仓库未打补丁，store 副本 `.dart_tool/fushi_patched/flutter_webrtc/third_party/CMakeLists.txt`，
  Windows / Linux 经各自 `CMakeLists.txt:10` include）：
  - `:122` 只用 `if(NOT EXISTS "${ZIPFILE}")` 判「已下载」，不看大小、不校验哈希；
  - `:125` `file(DOWNLOAD ... ${ZIPFILE})` 直接写最终路径、没有 `EXPECTED_HASH`；连接被拒 / HTTP 404 时留下 `size=0` 的文件；
  - `:130-131` 失败报 FATAL 但不删残留；
  - 下次构建走 else：`:136-138` 见 `libwebrtc/` 不在就解压残留 zip——`file(ARCHIVE_EXTRACT)` 对 0 字节 zip **不报错**，
    `_libwebrtc_extract_and_normalize`（`:110-112`）照样建出空的 `libwebrtc/`，此后 `:136` 永远满足，配置静默通过，直到链接
    `libwebrtc/lib/libwebrtc.dll.lib`（`windows/CMakeLists.txt:57`）才失败，且每次构建都失败。断网中途留下的半截 zip 同一条路。
  - 推测（未验证）：macOS / Linux 上 `.dart_tool/fushi_patched/<pkg>` 是指向机器级 store 的符号链接（`fushi/tool/patched_pub.dart:714`），
    `REALPATH` 会把下载写进本应不可变的共享 store 条目，坏一次全机器的 checkout 都坏。
- **[ ] ① 未修复** — 建议修法：在补丁目录 `ci/patches/hosted/flutter_webrtc-1.6.2+hotfix.3/` 加一份 `third_party/CMakeLists.txt`
  覆盖上游：每个 asset（win-x64 / linux-x64 / linux-arm64）钉 SHA256；先下到 `${ZIPFILE}.part` 带 `EXPECTED_HASH`，成功再
  `file(RENAME)`，失败删 `.part`；「已下载」改判哈希一致；解压完成写带版本与哈希的 stamp，「已解压」只认 stamp；`FUSHI_PATCH.md` 记一笔。
  下载 / 解压逻辑拆成独立 `.cmake` 函数文件以便 `cmake -P` 测试。钉哈希要先取三个 asset 的 SHA256，Linux 端要 CI 验证，本轮没做。
- **[ ] ② 未加自动化测试** — 建议：`fushi/test/build/` 下 Dart 测试用 `cmake -P` + 本地 HTTP 服务覆盖「404 不留 zip」「哈希不符重下」「有 stamp 跳过」。
- **备注**：委托方提的「下载脚本」就是上游 CMake，仓库自己的 `fushi/tool/` 不参与下载。
