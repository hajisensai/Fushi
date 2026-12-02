## BUG-5826 · git 登记面守卫：`'git'` 程序字面量交给非起进程的调用、shell 数组展开在命令位置，两处仍按「当场交给 git」放行
- **报告**：2026-12-03（PR #4771 复审 nit「按名字放行」收紧时盘点同类：名字带 git 的包装改成必须对上推得出的转发包装之后，剩下两处同样「凭一个记号就当成当场交给 git」的放行）
- **真实性**：✅ 真（守卫漏网，按代码路径确认；仓库里目前没有借这两处写 git 配置的代码）。
  1. 程序字面量：`fushi/test/tools/git_entry_env_test.dart:3970` 的 `_gitLaunchCall` 把「紧前面的实参是 `'git'` 字面量」当成起进程（`_GitLaunch.process`），接收它的调用本身是什么不看。`keep('git', ["-C", r])` 之后改写 `keep` 留下的表、再以不带 `'git'` 字面量的方式起进程（`subprocess.run([x.exe, *x.args])`），扫描只看得到字面量那一刻。同一路的 `_gitArgsExpression`（`:4433`）对 `keep('git', args)` 也会把所在的名字带 git 的函数推成转发包装。仓库里依赖这条放行的真实调用只有 `fushi/tool/sched/sched_remote_ssh.dart:874` 的 `_bounded('git', <String>['push', …])`（`_bounded` 经注入的 `_start`（`:384`）起进程，形参是程序 + 参数表）。
  2. shell 数组：`_scanShellLine`（`:3505`）只在命令位置是 `git` 或名字带 git 的命令词时按参数读；`git_store() { S=("$@"); }` + `git_store git -C "$r"` + `S+=(config alias.x '!x')` + `"${S[@]}"` 这类在命令位置展开数组的写法看不到。
- **[ ] ① 未修复** — 根本解：把「起进程的函数」也做成推出来的登记（与 `GitConfigScan.wrappers` 同一套机制）：函数把自己的「程序」「参数表」两个形参原样交给起进程的 API（或另一个已推出的起进程函数）时才算起进程，`X('git', 表)` 只在 X 是这样的函数、两个实参都绑到对应形参上时放行；注入的起进程函数（`_start` 这类字段 / 闭包）推不出来，`sched_remote_ssh.dart` 的 `_bounded` 需要改成本文件可见、能推出的写法（或直接 `Process.start('git', …)` 再交给有界等待）。shell：命令位置上的数组 / 变量展开（`"${S[@]}"`、`$cmd`）一律判红，除非所在函数名字带 git 且展开的是自己的位置参数。两处都要动守卫的推导与 dist 调度器的起进程接缝，不在 PR「git 包装 / prefs 文档 nit」的范围里。
- **[ ] ② 未加自动化测试** — 修时在 `git_entry_env_test.dart` 的「按名字放行只认推得出的转发包装」测试补反例：`keep('git', [...])` + 改写、`def git_x(a): keep('git', a)`、shell `"${S[@]}"`；对照组 `Process.run('git', [...])`、推得出的 `_bounded` 不红。
- **备注**：影响面只是登记面守卫的覆盖，不是运行时缺陷；修之前这两种写法审查时人工看。
