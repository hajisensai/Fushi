## BUG-5681 · ffi-core-adoption-remaining
- **报告**：2026-12-01（架构审计 rust-ffi-core-crate / ffi-marshalling-boilerplate，arch/ffi-core 遗留）
- **真实性**：✅ 真问题。arch/ffi-core 建了共用层（Rust `native/fushi_ffi_core`，Dart `package:fushi_ffi_view/native_call.dart` 的 `FfiStatus` / `NativeError` / `NativeCalls`），fushi_compute / fushi_corpus / fushi_music 已接上 `ffi_exports!`（三库 Dart 入口类都持有读 `<p>_last_error` 的 `NativeCalls`），fushi_rwkv 的返回码已并进同一套（`crate_status!`）；仍各写一份或没接上的地方：
  - `native/fushi_web_core/src/ffi_util.rs`（自己的 `LAST_ERROR` / `fwc_bytes_free` / `fwc_string_free` / `catch_unwind` 包装）、`native/fushi_p2p/src/lib.rs:654`（`fp2p_last_error` 与信封）、`native/fushi_rwkv/src/lib.rs`（`LAST_ERROR` 纯文本、`guarded`）、`native/fushi_fsrs/src/store/ffi.rs:31-48`（`STORE_*` 返回码不在号段里，见 BUG-5680）；
  - fushi_compute 内部仍是 `Result<_, i32>` 的模块（`image.rs`、`image/avif*.rs`、`image/composite.rs`、`ocrline.rs`
    等的 `map_err(|_| status::BAD_INPUT)`）失败时只有由码派生的 kind（`bad_input`），丢了解码器给的具体原因。
    已带原因的：archive（zip / 7z 的错误原文、分卷、口令、路径非 UTF-8 都带上底层错误文本）、hash / 云同步文件
    的 IO、corpus、music 标签读写。修法同 archive：内部错误类型换成 `fushi_ffi_core::FfiError`（`From<i32>`
    兜住，`?` 不用逐处改），`map_err` 处带上底层错误文本；
  - **Dart 侧只返回状态码的调用**：已改走 `NativeCalls.check` / `errorOf` 的是 corpus（open / put / remove /
    remove_kinds）、music 标签读写（`MusicTagWriteException.error`）、compute 归档（`FfcArchiveException.error`）、
    加密域（含云同步文件，IO 失败的 `FileSystemException` 带原因）、哈希域。其余文件仍自己 `!= FfiStatus.ok`
    再抛不带原因的 `StateError`：清单即守卫 `fushi/test/build/ffi_guard_first_guard_test.dart` 的
    `_legacyStatusFiles`（compute 的 font / image / music_analysis / ocr / pano / parse/* / signal / stats /
    text / ts / upscale，music 的 audio_cd / audio_fingerprint / lyrics_ffi / music_playlist_file /
    music_scanner / plugin_ffi，app 侧 manga_upscale_controller / music_audio_analysis_service），只减不增；
  - Dart 各绑定仍手写「calloc 出参 → 调 → 读 → `freeBytes` → free 出参」：`packages/fushi_compute/lib/src/**`（约 40 个文件）、`packages/fushi_music/lib/src/*.dart`、`packages/fushi_web_core`、`packages/fushi_p2p`；fushi_corpus 与 music 标签读取已改用 `NativeCalls.callBytes`。
- **[ ] ① 未修复** — 方案：上述 Rust crate 依赖 `fushi_ffi_core`，删本地 `LAST_ERROR` / free / guard 副本改用 `ffi_exports!`（导出名不变的保留旧名做别名、升 ABI）；rwkv `frwkv_last_error` 改出 `{"kind","message"}` JSON，Dart 用 `NativeError.fromLastErrorJson`；`_legacyStatusFiles` 里的状态码检查一律改成各库 `calls.check(op, status)`（领域异常用 `calls.errorOf(status)` 带原因）；Dart 绑定的「交出字节」调用一律改走各库 `NativeCalls.callBytes` / `callJson`，热路径大缓冲保留 `NativeScratch`（按需选用）。最后加守卫：绑定包里 `calloc<Pointer<Uint8>>()` + `freeBytes(` 的手写组合只减不增。
- **[ ] ② 未加自动化测试** — 计划：守卫（上条）+ 各包现有绑定测试覆盖行为不变。已有：`ffi_guard_first_guard_test.dart`（导出先进 guard、每个 `ffi_exports!` 库 Dart 侧有 `NativeCalls`、`NativeCallException` 只在 `NativeCalls` 里构造、`_legacyStatusFiles` 只减不增）。
- **备注**：Rust 侧 `ffi_status_parity_guard_test.dart` 已保证 crate 专属码只经 `crate_status!` 声明（码与 kind 写在一起）、专属码在号段内且 Dart 有对应项。
