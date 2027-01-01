## BUG-6396 · Windows 后台无操作时引擎 abort（系统提交内存几乎耗尽）

- **报告**：2026-12-13（应用内反馈 KHMoUXnGzc，Windows 3.4.2-debug.36988，18:00:02，停在设置首页、无操作）
- **真实性**：✅ 真崩溃（Windows 错误报告 1000：`0xc0000409`，`flutter_windows.dll+0xfc2819`，pid 22784）。**触发者未定位。**
  - 符号化：用 `flutter-engine-3.50.0-hdr-output-3` 的 pdb（dll 时间戳 `6b044d97`，与报告一致）还原为 `flutter_windows!abort+0x35`，即引擎主动 abort，不是访问违例。偏移只到 CRT 的 `abort`，谁调用的要看 dump 的调用栈。
  - 旁证：会话标记的内存采样里，系统提交内存在崩前三分钟一直贴着上限（17:56:59 39437/40362MB → 17:59:29 40704/41157MB），Fushi 自身私有提交约 1.5GB。内存分配失败导致的 abort 与此吻合，但没有栈，**只是推测**。
- **[ ] ① 未修复** — 缺调用栈。用户本机有完整 dump（`fushi.exe.22784.dmp`），未随报告上传。
- **[ ] ② 未加自动化测试** — 同上。
- **备注**：拿到 dump 后用 `fushi/tool/windows_dump_symbolize.dart stack` 还原（步骤见 `docs/agent/release.md`「Windows 卡死 / 崩溃 dump 的符号」）。
- **续报（2026-12-30，应用内反馈 Y6Gl8ngS7G，3.4.2-debug.40390）**：同样是 `0xc0000409`，`flutter_windows.dll+0xfc29c9`（dll 时间戳 `6b217b53`，与上次不是同一个引擎构建，没有符号化）。崩前 2 分钟系统提交内存 27926 → 28371 / 28735MB，贴着上限；Fushi 自身私有提交不到 0.9GB，占满的主要是别的程序。形态与上次一致，仍缺 dump。
