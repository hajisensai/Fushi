## BUG-6492 · 主机原生库不进本机仓，同一份源码反复重编
- **报告**：2026-12-25（用户：新 worktree 初始化时 `fushi_fsrs` 两份 cargo release 一前一后编了 4 分 18 秒 + 4 分 23 秒）
- **真实性**：✅ 真 bug（那一次重编本身是必要的：那个 worktree 改了词典 / 复习内核源码）。三处：① 按源码键存放的本机仓只有 Android 用，主机平台 8 个库只能从还在的兄弟 worktree 拷（修复前 `tool/native_libs.ps1:405` `Install-NativeTestCrate`、`tool/native_libs.sh:141`），编过它的 worktree 一删就重编；② 两个 worktree 同时要同一个键时各编一次，没有人等人；③ 要编的 crate 一个接一个编（`native_libs.ps1:611`、`native_libs.sh:141`），`fushi_fsrs` 的两份也是（修复前 `native/fushi_fsrs/build_windows_dll.ps1:79`、`:82`）。
- **[x] ① 已修复** — `tool/native_libs.*` 主机库也进、也取本机仓，同一个键用仓里的文件锁保证只有一个在编，要编的 crate 同时编；`fushi_fsrs` 三个平台的构建脚本让两份 cargo 同时跑。两份不能共用依赖产物：feature 集不同，共用 target 会互相覆盖同名 cdylib、每次重做 fat LTO，而时间几乎全在 LTO。
- **[x] ② 已加自动化测试** — `tool/native_crates_test.py`：`test_the_store_has_them_when_no_worktree_does`、`NativeLibsBuildTest`（同时编、同键只编一次、失败不进仓）、`NativeLibsShTest.test_build_skip_rebuild_and_sibling_copy`（仓取回）。
- **备注**：
  - 源码键把 `tests/`、别的平台的构建脚本也算进去，只改它们也会重编一次。缩小范围会让所有机器上的库全部失效一次，没有在这里做。
