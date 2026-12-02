## BUG-5776 · FFI 报错标签与实际调用的绑定函数分开写，能错配成另一个真实符号
- **报告**：2026-12-02（PR #4792 复审 nit）
- **真实性**：✅ 真缺陷（尚未出过错配，属「写得出来」的一类）。`NativeCalls.check` / `failure` / `handle` / `callBytes` / `callJson`（`packages/fushi_ffi_view/lib/src/native_call.dart:252,261,268,283,315`）的 `operation` 是调用点手写的字符串，和真正被调用的 lookup 结果（各绑定类里 `lib.lookupFunction<..>('<符号>')` 存成的字段）没有任何联系。`tool/native_crates.py check` 只能保证这个字符串是**某个**真实导出（BUG-5774），挡不住「crc32 的调用标成 `ffc_hash_sha256_file`」这种错配；插值标签（`packages/fushi_compute/lib/src/crypto/fushi_compute_crypto.dart:298` 的 `'ffc_crypto_sync_${op}_file'`）连这一层也绕过。例：`packages/fushi_compute/lib/src/hash/ffc_hash.dart:212,276,334,436,445,537`。
- **根本方案**：在 `fushi_ffi_view` 立一个把符号名与函数绑在一起的类型（例如 `NativeFn<F>(String symbol, F Function(String) lookup)`，lookup 闭包里写 `lib.lookupFunction<C, D>(s)`，名字只写一次），`NativeCalls` 改成只收它：`calls.check(fn, (F f) => f(...))` / `failure(fn, ...)` / `handle(fn, ...)` / `callBytes(fn, ...)`，报错标签直接取 `fn.symbol`，不再接受裸字符串；`abi_expected` 的字面量扫描不变（符号仍以字面量出现在 lookup 处）。
- **为什么本 PR 没做**：同类调用点约 120 处，分布在 compute / corpus / music 三个绑定包的 11+ 个文件（`grep -rnE "\.(check|failure|handle|callJson|callBytes)\(" packages/*/lib`），不少是先算 status 再 check、或经包内 `_check(symbol, status)` 中转，要逐处改成闭包形式；只迁 ffc_hash.dart 一处会留下两套写法。按「根本解波及面大」整类一次迁完，并把 `NativeCalls` 的字符串重载删掉（编译期即挡住新写法）。
- **[ ] ① 未修复** — 待按上面方案整类迁移。
- **[ ] ② 未加自动化测试** — 迁完后字符串重载不存在，错配写法编不过；另在 `tool/native_crates_test.py` 加「绑定里不得出现 `.check('<p>_` 形式」的守卫。
- **备注**：PR #4792 只登记，不改。
