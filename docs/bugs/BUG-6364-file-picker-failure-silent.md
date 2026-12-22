## BUG-6364 · 文件 / 文件夹选择器出错时界面无提示（只进错误日志，安卓 SAF 连日志都没有）
- **报告**：2026-12-19（BUG-6363 排查中发现：本地 Irodori 安装位置点了没反应，用户只看到「没反应」）
- **真实性**：✅ 真 bug。选择器出错有两种结局，界面上都是「点了没反应」：
  - file_picker（桌面三端、移动端选文件 / 存文件）抛出的异常：七十多个调用点大多以 `unawaited(...)` 起 Future、没有 catch，
    异常只作为 `UncaughtZone` 落进错误日志（BUG-6363 的 0x80070002 就是这样，用户点了 7 次）。
  - 安卓 SAF 通道：`lib/src/media/import/real_path_directory_picker.dart` 的 `_pickRealPathViaSaf` / `_pickFileViaSaf`
    把 `PlatformException` / `MissingPluginException` 直接 `return null`，与用户取消无法区分，连日志都没有。
- **根因**：选择器层没有「出错」这条出口，只有「选到 / 没选到」，失败要么漏成未捕获异常，要么被当成取消。逐个调用点补提示
  既补不全、也拦不住新增的。
- **[x] ① 已修复**（c979f0d64e）— 收在选择器层一次：
  - `lib/src/platform/file_picker_failure_notice.dart`：`reportFilePickerFailure` 是唯一上报口（记错误日志 + 弹
    `file_picker_dialog_failed` 错误提示）；`FilePickerFailureNotice` 装在 `FilePicker.platform` 最外层（`main.dart` 在
    `WindowsOwnedFilePicker` / `FilePickerCopyNotice` 之后装），`pickFiles` / `getDirectoryPath` / `saveFile` 出错上报一次后按
    「没选到」返回 null——调用方对 null 早有处理（与取消同一条路），不会各自再弹第二条。
  - 安卓 SAF 两处 catch 改为经 `reportFilePickerFailure` 上报后返回 null。
  - iOS 的 `pickImportDirectory` 本就把通道失败抛成 `DirectoryImportCopyException` 交调用方提示，不变。
- **[x] ② 已加自动化测试** — `fushi/test/platform/file_picker_failure_notice_test.dart`（三个选择方法出错各上报一次并返回 null；
  选到 / 取消原样返回、不上报；参数原样透传；重复装不套两层；`main()` 在其它两层之后装；SAF 两处 catch 都经同一上报口、
  不再静默 `return null`）；`fushi/test/tools/file_picker_discipline_guard_test.dart` 把它登记为装饰层（不改任何参数，
  「只做透传」那条照样钉住它）。
- **补充（2026-12-22 审查 PR #5411）**：快速连点「选择」时第二次请求会被原生以 `BUSY`（安卓 SAF）/ `already_active`（file_picker 安卓端）
  拒绝，先开的选择器正常，不算出错：`reportFilePickerFailure` 认出这两个码就不上报、仍按「没选到」返回 null，测试同文件。
  file_picker iOS 端的 `multiple_request` 会把先开的那次选择一并作废，照常上报。
- **备注**：提示文案只说「出错了、详情见错误日志」，不带原始异常（Windows HRESULT 等对用户无意义，日志里有全文）。
  未在真机 / 运行中的 app 里触发过一次真实失败；BUG-6363 修复后的 Windows 已无已知必现路径。
