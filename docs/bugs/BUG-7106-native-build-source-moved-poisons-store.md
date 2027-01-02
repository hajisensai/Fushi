## BUG-7106 · 编原生库期间源码变了，产物仍按旧源码键写戳记并存进整台机器共用的本机仓
- **报告**：2027-01-02（修 BUG-6898 时沿戳记写入路径盘点同类问题发现）
- **真实性**：✅ 真 bug。`tool/native_libs.ps1` 的 `Install-NativeTestCrate` / `Install-NativeAndroidCrate` 与 `tool/native_libs.sh` 的 `--compile` 都在编译前算一次源码键，编完（几分钟后）直接拿它写戳记并 `Save-NativeAllToCache` / `store_put`。期间切分支、提交或改文件，编出来的是另一份源码的库，却顶着旧键进了本机仓；仓里的库只凭路径里的键认，之后这台机器上每个 worktree 都会拿它当同源码产物，结果是假绿或成片假红。
- **[x] ① 已修复** — 编完再算一次键（`Confirm-NativeSourceTree`；sh 里同一处判断）：变了就不写戳记、不进本机仓，下次重编。存进本机仓时另核对拷到的内容就是戳记写的那一份（`native_crates.py place --to-store`）。
- **[x] ② 已加自动化测试** — `tool/native_crates_test.py`：`NativeLibsBuildTest` / `NativeLibsShTest` 的 `test_source_that_changes_while_it_is_built_is_nobodys`（假构建脚本编到一半改自己的源码，真跑 ps1 / sh）。
- **备注**：
