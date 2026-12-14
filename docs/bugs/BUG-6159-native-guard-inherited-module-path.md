## BUG-6159 · Python 拉起 Windows PowerShell 继承不兼容模块后找不到 Get-FileHash
- **报告**：2026-12-14。fushi/test/build/native_crate_registry_guard_test.dart 在 Windows 下触发 tool/native_crates_test.py 的两条并发复制用例失败。
- **真实性**：✅ 已核实。tool/native_crates_test.py:54–81、1173–1176、1189–1196 将父进程的 PowerShell 模块搜索路径交给 Windows PowerShell。继承本机 PowerShell 7 的模块时，Python 通过 powershell.exe 查询 Get-FileHash 退出 1。仅对进程指定系统 WindowsPowerShell 模块路径，完整守卫 124 项通过。
- [ ] ① 让跨版本启动子进程时按目标 PowerShell 解析内置模块。
- [ ] ② 覆盖 PowerShell 7 → Python → Windows PowerShell 的命令解析及两种并发复制入口。
