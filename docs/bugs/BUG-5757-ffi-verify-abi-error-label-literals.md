## BUG-5757 · fushi_compute verify_abi.sh 把 NativeCalls 错误标签字面量当成要导出的符号，host-test-libs / server 恒红
- **报告**：2026-12-02（架构重构 mining-destination 流在 PR #4726 的 CI 上发现；该 PR 未动原生 / fushi_compute）
- **真实性**：✅ 真 bug。`native/fushi_compute/verify_abi.sh:29` 用 `grep -rhoE "'f(fc|cp)_[a-z0-9_]+'"` 把 `packages/fushi_compute/lib/` 下**所有**单引号 `ffc_*` 字面量当成 Dart 绑定要 lookup 的符号；#4727（arch/ffi-core，d8e9a577fd「返回码成败只经 NativeCalls 判断」）之后，`NativeCalls.check` / `.failure` 的调用标签也写成 `ffc_*` 形状却不是导出名：`packages/fushi_compute/lib/src/hash/ffc_hash.dart:219` 的 `'ffc_hash_update'`、`:539` 的 `'ffc_hash_file'`。CI 的 host-test-libs / server 两个 job 在构建出的 `libfushi_compute.so` 上跑这个脚本，报「没有导出：ffc_hash_file ffc_hash_update」退 1（PR #4726 run 46758135611 / 46758135655，develop 尖端同源）。
- **[ ] ① 未修复** — 根本解是让期望集只取真正的 lookup 名，而不是「长得像符号的字面量」：期望集改由绑定的单一登记源派生（例如 lookup 一律经一个带符号名常量的入口，脚本 / Dart 守卫只扫那个入口的参数），错误标签与导出名分开（标签直接用 lookup 名或改成不像符号的形状）。`native/fushi_corpus/verify_abi.sh`、`native/fushi_fsrs/verify_abi.sh` 是同一写法，一并按同一机制改。归 ffi-core 流。
- **[ ] ② 未加自动化测试** — 应加「绑定里出现的 `ffc_*` 字面量要么是 lookup 名、要么不进期望集」的守卫，并用变异（加一个像符号的标签）实测会红。
- **备注**：不是 PR #4726 引入；在 develop 上修掉前，所有跑 host-test-libs 的 PR 都会被它染红。
