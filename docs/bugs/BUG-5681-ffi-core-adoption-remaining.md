## BUG-5681 · ffi-core-adoption-remaining
- **报告**：2026-12-01（架构审计 rust-ffi-core-crate / ffi-marshalling-boilerplate，arch/ffi-core 遗留）
- **真实性**：✅ 真问题。arch/ffi-core 建了共用层（Rust `native/fushi_ffi_core`，Dart `package:fushi_ffi_view/native_call.dart` 的 `FfiStatus` / `NativeError` / `NativeCalls`），fushi_compute / fushi_corpus / fushi_music 已接上 `ffi_exports!`（三库的 spec 声明 `exportsPrefix`，加载期查齐三个公共导出；三库绑定的返回码成败一律经 `NativeCalls.check` / `failure` / `handle` 判断，失败都带 `<p>_last_error` 的原因，守卫逐行查、无豁免清单），fushi_rwkv 的返回码已并进同一套（`crate_status!`）；仍各写一份或没接上的地方：
  - `native/fushi_web_core/src/ffi_util.rs`（自己的 `LAST_ERROR` / `fwc_bytes_free` / `fwc_string_free` / `catch_unwind` 包装）、`native/fushi_p2p/src/lib.rs:654`（`fp2p_last_error` 与信封）、`native/fushi_rwkv/src/lib.rs`（`LAST_ERROR` 纯文本、`guarded`）、`native/fushi_fsrs/src/store/ffi.rs:31-48`（`STORE_*` 返回码不在号段里，见 BUG-5680）；
  - fushi_compute 内部仍是 `Result<_, i32>` 的模块（`image.rs`、`image/avif*.rs`、`image/composite.rs`、`ocrline.rs`
    等的 `map_err(|_| status::BAD_INPUT)`）失败时只有由码派生的 kind（`bad_input`），丢了解码器给的具体原因。
    已带原因的：archive（zip / 7z 的错误原文、分卷、口令、路径非 UTF-8 都带上底层错误文本）、hash / 云同步文件
    的 IO、corpus、music 标签读写。修法同 archive：内部错误类型换成 `fushi_ffi_core::FfiError`（`From<i32>`
    兜住，`?` 不用逐处改），`map_err` 处带上底层错误文本；
  - Dart 各绑定仍手写「calloc 出参 → 调 → 读 → `freeBytes` → free 出参」：`packages/fushi_compute/lib/src/**`（约 40 个文件）、`packages/fushi_music/lib/src/*.dart`、`packages/fushi_web_core`、`packages/fushi_p2p`；fushi_corpus、music 标签读取与歌词（`lyrics_ffi.dart`，失败原因走 `ffm_last_error`、绑定拿不到原始返回码）已改用 `NativeCalls.callBytes`。在全部改完之前，逐行守卫另查「按原始返回码分流后抛」的 if / else / guard-clause 落空抛 / 别名变量 / 记录模式 / switch / 三元写法。
- **[ ] ① 未修复** — 方案：上述 Rust crate 依赖 `fushi_ffi_core`，删本地 `LAST_ERROR` / free / guard 副本改用 `ffi_exports!`（导出名不变的保留旧名做别名、升 ABI）；rwkv `frwkv_last_error` 改出 `{"kind","message"}` JSON，Dart 用 `NativeError.fromLastErrorJson`；web_core / p2p / rwkv / fsrs 接上后其 spec 声明 `exportsPrefix`，Dart 绑定自动进入「返回码成败只经 NativeCalls 判断」的逐行守卫，届时按它把各自的 `rc != 0` / `code < 0` 改走 `calls.check` / `failure`；Dart 绑定的「交出字节」调用一律改走各库 `NativeCalls.callBytes` / `callJson`，热路径大缓冲保留 `NativeScratch`（按需选用）。最后加守卫：绑定包里 `calloc<Pointer<Uint8>>()` + `freeBytes(` 的手写组合只减不增。
- **[ ] ② 未加自动化测试** — 计划：守卫（上条）+ 各包现有绑定测试覆盖行为不变。已有：`ffi_guard_first_guard_test.dart`（返回码的导出第一句是 guard、返回句柄的导出第一句是 guard_ptr、每个 `ffi_exports!` 库的 spec 声明 `exportsPrefix`、`NativeCallException` 只在 `NativeCalls` 里构造、`exportsPrefix` 包与 `fushi/lib` 逐行不许自判返回码成败 / 抛只带码的 StateError，判定式另有自检用例）。
- **备注**：Rust 侧 `ffi_status_parity_guard_test.dart` 已保证 crate 专属码只经 `crate_status!` 声明（码与 kind 写在一起）、专属码在号段内且 Dart 有对应项。
