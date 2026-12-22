## BUG-6363 · Windows 选文件夹对话框起始目录不存在时整个不弹（本地 Irodori 安装位置选不了）
- **报告**：2026-12-19（用户：Windows 上「本地 Irodori-TTS」页点安装位置没反应，选不了文件夹）
- **真实性**：✅ 真 bug。错误日志里每点一次一条 `UncaughtZone` `Error 0x80070002: The system cannot find the file specified.`，栈
  `FilePickerWindows._checkHr` ← `_showDirectoryDialog`（`ci/patches/hosted/file_picker-8.3.7/lib/src/windows/file_picker_windows.dart:178`）
  ← `pickDirectorySync` ← `getDirectoryPath`。
  根因：Windows 选文件夹对话框（`IFileOpenDialog` + `FOS_PICKFOLDERS`）把调用方的 `initialDirectory` 原样交给
  `SHCreateItemFromParsingName`，路径不存在就返回 0x80070002，`_checkHr` 在 `Show()` 之前抛出，对话框根本不弹；
  调用方 `unawaited(...)` 起的 Future 只把异常落进错误日志，界面上什么都没有。
  `irodori_local_page.dart` 的安装位置默认是 `IrodoriLocalEngine.defaultInstallDir`（`<support>/irodori_tts`），装之前不存在，
  所以首次安装时必现。
- **同类盘点**：`initialDirectory` 在各平台、以及同一文件里的 `pickFiles()` / `saveFile()`（`OPENFILENAMEW.lpstrInitialDir`，
  不存在时系统自己退回）都只是「从哪儿开始浏览」，唯独 Windows 选文件夹对话框把它当硬要求。全仓只有这一处
  `SHCreateItemFromParsingName` / `setFolder`，`pickRealDirectoryPath` 与其余直接调 `getDirectoryPath` 的入口（共 37 处）
  都经它，所以修在这一处即覆盖全部；其中凡默认指向「选完才建」目录的入口（本地 Irodori、本地 GPT-SoVITS 等安装位置）都会同样不弹。
- **[x] ① 已修复**（03f5c09261）— 补丁里新增 `FilePickerWindows.dialogStartFolder`：起始目录退到最近一个存在的上级，一个都没有就不设起始目录、
  由 Windows 决定；`_showDirectoryDialog` 只用它的结果。真正的 COM 失败照旧抛出。
- **[x] ② 已加自动化测试** — `fushi/test/platform/windows_directory_dialog_start_folder_test.dart`（`dialogStartFolder` 行为：
  空 / 存在 / 缺一层 / 缺多层 / 路径中间是文件）；`fushi/test/build/windows_directory_picker_com_lifecycle_guard_test.dart`
  加一条：`_showDirectoryDialog` 只经 `dialogStartFolder` 取起始目录，不把 `initialDirectory` 原样传进 COM（升级 file_picker 换补丁时咬住）。
- **备注**：对话框本身弹不出来的其余失败（真正的 COM 错误）仍只进错误日志、界面无提示，属于「选择器失败不告诉用户」这一类，
  未在本条处理。待补：Windows 真机点一次本地 Irodori 安装位置，确认对话框弹出并停在 `<support>`。
