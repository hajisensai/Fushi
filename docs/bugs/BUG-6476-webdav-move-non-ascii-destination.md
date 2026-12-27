## BUG-6476 · WebDAV 地址含中日文目录时，旧文件夹改名迁移每次都失败
- **报告**：2026-12-25（审查 PR #5773 时发现）
- **真实性**：✅ 真 bug。`webdav_ops.dart` 的 `movePath` 把目标地址原样写进 `Destination` 头，`dart:io` 拒绝非 ASCII 的头值，抛 `FormatException`；请求行经过 `Uri.parse` 编码，所以只有这一步失败。
- **[x] ① 已修复** — `Destination` 也按 URI 编码。
- **[x] ② 已加自动化测试** — `fushi/test/sync/webdav_ops_test.dart`「movePath：地址含中日文目录时」。
