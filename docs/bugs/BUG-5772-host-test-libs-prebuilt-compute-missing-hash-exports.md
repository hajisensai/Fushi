## BUG-5772 · host-test-libs：fushi_compute 预编译 .so 缺 ffc_hash_file / ffc_hash_update 导出
- **报告**：2026-12-02（PR #4786 读 CI 时发现；同一失败也出现在不改 native 的其它分支，见下）
- **真实性**：✅ 真问题（CI 红，不是本 PR 引入）。`host-test-libs` 作业校验预编译库导出时报
  `native/fushi_compute/prebuilt/linux-x64/libfushi_compute.so 没有导出：ffc_hash_file ffc_hash_update`
  （run 46804894825 / job 143200422479）。Dart 绑定 `packages/fushi_compute/lib/src/hash/ffc_hash.dart:539`
  起按名字查这两个符号，而 develop 上取回的 linux-x64 预编译产物还是加这两个导出之前的版本——
  源码（`native/fushi_compute/src`）与预编译产物（`native/crates.json` 登记的 artifact）没有一起更新。
  PR #4786 只改 Dart 代码与测试，diff 里没有 native / prebuilt；此前复审也在
  feat/anki-app-picker（run 46795214251）、arch/audiobook-coordinator 等分支见到同一条。
- **[ ] ① 未修复** — 根本方案：重发 fushi_compute 的 linux-x64（及同批其它平台）预编译产物，
  让产物与 `native/fushi_compute/src` 的导出表一致；再查为什么加导出的那次提交没有触发产物重发
  （导出表变化应当强制产物刷新，属于发布流程的缺口）。
- **[ ] ② 未加自动化测试** — `host-test-libs` 的导出校验本身就是守卫（它已正确报红）；① 修完后它转绿即验证。
- **备注**：交合并任务 / native 产物维护方处理。
