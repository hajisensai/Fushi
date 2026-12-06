## BUG-5651 · Windows 上原子写的替换撞上目标的元数据探测（existsSync / stat）以「拒绝访问」失败
- **报告**：2026-12-01（集成分支全量 pre-push：`packages/fushi_engine/test/utils/atomic_text_file_concurrent_test.dart`
  「逐页缓存：一边循环读、一边循环写同一页，写入全部成功」间歇红，
  `PathAccessException: Cannot rename file to '...\cache\p1.png.json' ... (OS Error: 拒绝访问。, errno = 5)`，
  栈在 `_withWindowsTargetLock` ← `writeTextFileAtomically` ← `MangaOcrFilePageCache.write`；前一次几乎同样的 develop 是绿的）
- **真实性**：✅ 真 bug。两层：
  - 直接触发点 `packages/fushi_engine/lib/ocr/manga_ocr_folder_job.dart:283`（修之前的行号）——
    `MangaOcrFilePageCache.read` 在读写锁**外面**先 `file.existsSync()`，然后才走
    `readAtomicallyWrittenTextFile` 取共享锁。`existsSync` 在 Windows 上是
    `GetFileAttributesExW`（Dart `runtime/bin/file_win.cc` `File::Exists` → `StatHelper`），
    它在内核里会短暂打开目标。
  - 机制 `packages/fushi_engine/lib/utils/misc/atomic_text_file.dart` `_replaceTarget`（修之前）——
    Windows 上替换用 `File.rename`（`MoveFileExW(MOVEFILE_REPLACE_EXISTING)`，经典语义）。经典语义下
    目标只要还有**任何**打开着的句柄，替换就 `ERROR_ACCESS_DENIED`，即使那个句柄带
    `FILE_SHARE_DELETE`。读写锁只覆盖「经 `readAtomicallyWrittenTextFile` 读内容」这一种打开；
    `exists` / `stat` / `length` / `setLastModified`、杀软、索引器、资源管理器对目标的打开都在锁外。
  - 本机实测（Flutter 3.50.0 自带 Dart VM，NTFS，`%TEMP%` 下，一个 isolate 循环探测目标、主 isolate
    循环「写临时文件 → 替换目标」3000 次）：

    | 探测方 | 经典替换（`File.rename` / `FileRenameInfoEx` 只带 REPLACE_IF_EXISTS） | POSIX 语义替换 |
    |---|---|---|
    | 无 | 0 / 3000 失败 | — |
    | `existsSync` | 186 / 3000（`File.rename`）、147 / 3000（errno 5） | 0 / 3000 |
    | `statSync` | 168 / 3000 | 0 / 3000 |
    | `FileSystemEntity.typeSync` | 176 / 3000 | — |
    | `readAsStringSync`（不带 `FILE_SHARE_DELETE`） | — | 772 / 3000（errno 32） |

    没有探测方时 0 次失败，所以本机的杀软 / 索引器不是这次的原因；失败完全由锁外的元数据探测解释。
  - 同一写法（锁外先 `exists` 再经锁读）还有 5 处：`fushi_manga_ocr_host.dart` `resultJson`、
    `manga_ocr_content_cache.dart` `read`、app 的 `manga_ocr_job_registry.dart` `_alignToVolume`、
    `manga_download_page_ledger.dart` `readMangaDownloadPageLedger`、`google_lens_ocr_service.dart`
    逐页缓存 `read`（外加 `length()`）。
- **[x] ① 已修复** —
  - 机制层：`packages/fushi_engine/lib/platform/windows_posix_rename.dart`
    `renameReplacingWithPosixSemantics`：`NtCreateFile(DELETE)` 打开临时文件后
    `NtSetInformationFile(FileRenameInformationEx, REPLACE_IF_EXISTS | POSIX_SEMANTICS)`（直接调 ntdll：
    错误码随 `NTSTATUS` 返回；第一版走 kernel32 + `GetLastError`，实测失败的 `CreateFileW` 之后经
    `dart:ffi` 读回来是 0，判不了错误类型）。目标上带
    `FILE_SHARE_DELETE` 的句柄（所有元数据探测、`setLastModified`、通常的杀软 / 索引器）不再挡替换；
    `_replaceTarget` 在原来的独占锁里改用它。文件系统不支持 POSIX 语义的 rename（FAT / exFAT、部分网络盘、
    1607 前的 Windows：`ERROR_INVALID_PARAMETER` / `ERROR_NOT_SUPPORTED` / `ERROR_INVALID_FUNCTION`）时
    返回 false、退回 `File.rename`——那是文件系统能力边界，不是对失败的重试。不带 `FILE_SHARE_DELETE` 的
    读者（`dart:io` 读内容）两种语义都挡，仍由原来的读写锁管。
  - 调用方：新增 `readAtomicallyWrittenTextFileIfExists`（不存在由锁里那次打开判、返回 null），上面 6 处
    「锁外先 exists 再读」全改掉（Google Lens 那处的 `length()` 上限检查保留：它是共享删除的元数据探测，
    NTFS 上不再挡替换；不存在时 `length` 抛错落到原有 catch 当未命中）。这样退回经典替换的文件系统上，
    本仓自己的读者也不再在锁外开目标，并顺带去掉了「探完到读之间目标变了」的竞态。
  - 没走的路：替换失败后隔一会儿重试（掩盖症状，且外部进程的探测永远可能撞上）；让探测也取锁（锁管不到
    别的进程、杀软、索引器）。
- **[x] ② 已加自动化测试** —
  - `packages/fushi_engine/test/utils/windows_posix_rename_test.dart`（Windows）：替换走 POSIX 语义（返回
    true，防静默退回经典替换）、目标不存在、源不存在抛 `PathNotFoundException`、别的 isolate 循环
    `existsSync` / `statSync` 时 1500 次替换全部成功、目标被 `dart:io` 开着读时抛 `PathAccessException`
    且源与目标原样、超过 MAX_PATH 的路径。
  - `packages/fushi_engine/test/utils/atomic_text_file_concurrent_test.dart`：「别的 isolate 循环
    existsSync / stat 目标，这边循环写：写入全部成功」（600 次；换回旧的 `atomic_text_file.dart` 时红）、
    逐页缓存读未写过的页是未命中、`readAtomicallyWrittenTextFileIfExists` 的契约。
  - `fushi/test/sync/manga_ocr_output_atomic_readers_guard_test.dart`：互联 host 回传产物不在锁外探测存在。
- **审查返修（PR #4707）**：
  - Google Lens 缓存的 `length()` 上限检查也挪进锁里：`readAtomicallyWrittenTextFileIfExists(maxBytes:)`
    在锁里那次打开上取长度，超过返回 null；锁外不再有任何探测。
  - 守卫改成枚举式：`fushi/test/sync/manga_ocr_output_atomic_readers_guard_test.dart` 扫 `fushi/lib` 与
    `packages/*/lib` 里每一处 `readAtomicallyWrittenTextFile*` 调用，同一函数体里调用之前出现
    `exists / existsSync / stat / statSync / length / lengthSync(` 就红；附扫描器自测（BUG-5651 原写法
    两处都认得出）。
  - 原生改名是同步调用，改在一次性的后台 isolate（`Isolate.run`）里做，不卡调用方的事件循环（app 的
    UI isolate 也写下载账本 / Lens 缓存）。`LockFileEx` 锁按句柄算，句柄留在调用方 isolate、整个改名
    期间都拿着，改名在别的 isolate 里做不影响互斥（并发 / 跨 isolate / 跨进程的锁测试全绿）。源码守卫：
    `atomic_text_file_test.dart`「Windows 的原生改名只在一次性的后台 isolate 里调」。
  - `NtCreateFile` 加 `FILE_OPEN_REPARSE_POINT`：源是链接时改链接本身，与 `MoveFileEx` 一致。
  - NT 路径字节数超过 `UNICODE_STRING` 的 16 位上限时抛 `FileSystemException`，不截断。
  - CI 盲区：Windows 专属测试（文件头 `@TestOn(...windows...)`）此前在 CI 上零执行。
    `build-multiplatform.yml` 的 windows job 加一步跑 `.github/scripts/run_windows_only_tests.sh`
    （从文件头现推清单、按包 pubspec 选 dart / flutter test）；classify 里改到这类测试文件也会开
    windows job。
- **遗留**：
  - 只改了 lib、没改 Windows 专属测试文件的 PR 不会开 windows job（classify 只按路径 + 改到的测试文件
    内容判），这类改动由 push / 夜间整轮的 windows job 兜住。
  - 逐用例 `testOn: 'windows'`（不是文件头 `@TestOn`）的用例仍只在本机跑，CI 不执行，例如
    `fushi/test/media/audiobook/book_import_dialog_test.dart`、`fushi/test/media/manga/mihon_sidecar_temp_dir_test.dart`、
    `fushi/test/tools/heavy_result_cache_test.dart`。
  - `FILE_OPEN_REPARSE_POINT` 没有专门的测试：建符号链接要开发者模式 / 管理员权限。
  - FAT / exFAT / 网络盘上退回经典替换的那条路本机没有这类卷，没有实测。
- **备注**：仓库里别处还有大量 `File.rename` 覆盖目标的写法（单写者的偏好 / 侧车文件等），它们不在
  「与并发读写者共用目标」的契约里，这次没改；以后谁要并发读写同一目标，一律走 `writeTextFileAtomically`。
