## BUG-5772 · host-test-libs：fushi_compute 校验把哈希绑定的报错标签当成缺失导出（ffc_hash_file / ffc_hash_update）
- **报告**：2026-12-02（PR #4786 读 CI 时发现；不改 native 的其它分支同样红，如 feat/anki-app-picker run 46795214251）
- **真实性**：✅ 真问题（develop 上的 CI 红，不是 PR #4786 引入）。`host-test-libs` 作业报
  `native/fushi_compute/prebuilt/linux-x64/libfushi_compute.so 没有导出：ffc_hash_file ffc_hash_update`
  （run 46804894825 / job 143200422479）。根因在 `packages/fushi_compute/lib/src/hash/ffc_hash.dart:539`
  一带：`calls.failure('ffc_hash_file', …)` 等处把不存在的名字当报错标签写成 `ffc_*` 字面量，
  `native/fushi_compute/verify_abi.sh` 按「Dart 绑定里出现的 `ffc_*` / `fcp_*` 字面量都必须是导出」
  去查，于是报缺失。真实导出是 `ffc_hash_*_update` / `ffc_hash_*_file`。
- **[x] ① 已修复**（已核实合入 `develop @ d0668e7b`：`native/fushi_compute/verify_abi.sh:51` 已切换为 `tool/native_crates.py abi-verify fushi_compute`，不再把报错标签误当缺失导出） — 根因修复已在 `origin/arch/manga-io` 的 a7844db025
  （报错标签改用真实导出名），随那条分支合入 develop 即解；在此之前所有 PR 的 `host-test-libs` 都会红。
- **[x] ② 已加自动化测试**（已核实：`native/fushi_compute/verify_abi.sh` + `tool/native_crates.py abi-verify` 即导出校验守卫） — `verify_abi.sh` 的导出校验本身就是守卫（它正确地抓到了标签与导出名不一致）。
- **备注**：交合并任务；合入 arch/manga-io 后把 ① 勾上并记提交哈希。
