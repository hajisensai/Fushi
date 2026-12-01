//! Fushi 计算内核：CPU 密集操作（哈希 / 图像 / 文本匹配 / 信号处理）的 C ABI。
//!
//! ABI 约定（Dart 侧见 packages/fushi_compute）：
//! - 导出符号一律 `ffc_<域>_<动作>`，`#[no_mangle] pub extern "C"`；每个域一个模块文件
//!   （`archive.rs` / `font.rs` / `galcal.rs` / `hash.rs` / `image.rs` / `music_analysis.rs` / `ocr.rs` / `ocrline.rs` / `signal.rs` / `stats.rs` / `text.rs` / `ts.rs`），互不依赖；
//!   `dart.rs` 是共用的 Dart 数值语义复刻（`max` / `min` / `clamp` / `compareTo` / `List.sort`）。
//! - 数据走原始缓冲区（指针 + 长度），不走 JSON：这些接口按块 / 像素 / 字符批量调用，
//!   编码开销会吃掉收益（fushi_fsrs 实测逐次 JSON 往返 25～30 µs）。
//! - 能由调用方分配输出就由调用方分配；必须由 Rust 分配的缓冲区用 [ffc_free_bytes] 释放。
//! - 返回 `i32` 状态码：0 = 成功，负数 = 失败（见 [status]，全库同一套，fushi_ffi_core）；panic 一律接住转成
//!   [status::PANIC] 并记进本线程最近错误（[ffc_last_error]），不越过 FFI 边界。
//! - **硬依赖、无 Dart 回退**：五个平台 app 与无头服务端都必须随包本库（缺产物构建失败），
//!   Dart 侧加载失败抛带原因的 `NativeLibraryUnavailableError`。所以每个域只有这一份实现；
//!   从 Dart 迁过来的内核要先用旧 Dart 实现冻结输入 → 输出向量做回归测试，再删 Dart。
//! - 新增符号不升 [ABI_VERSION]（Dart 侧按域 lookup，库比绑定旧时那个域抛缺符号异常）；
//!   改动既有符号的签名或语义、或删掉符号才升（v2：有声书 cue 吸附 / 修边 / 余量的三个
//!   `ffc_signal_cue_*` 迁到上游 crate 后删除，改由 `fcp_*` 提供；v3：`ffc_upscale_configure` 加
//!   `out_generation` 出参，`EVENT_MODELS_FAILED` 的 token 改为失败那一代的代际；v4：`ffc_mana_start` / `ffc_upscale_start` 的事件
//!   回调改成 Dart 原生端口（`Dart_PostCObject` + 端口号），见 `dart_port.rs`；v5：本库专属返回码从
//!   与公共段重叠的 `-20..=-30` 搬进 `-400..=-499` 号段（[status]），同步文件读写失败改报公共的 `IO_ERROR`）。

// 让 cargo 的新鲜度指纹带上「这是哪个 worktree」：多个 worktree 共用一个 CARGO_TARGET_DIR 时，没有它会把别的
// worktree 编出的产物当成本 worktree 的直接用（假绿 / 假红）。值来自仓库根 .cargo/config.toml 的 [env]，不进产物。
// 每个 native crate 的入口文件都要有这一行（守卫 fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart）。
const _: Option<&str> = option_env!("FUSHI_WORKTREE_ROOT");

pub mod archive;
pub mod crypto;
pub mod dart;
/// 原生线程 → Dart 的事件通道（全库共用一份，见 fushi_ffi_core）。
pub use fushi_ffi_core::dart_port;
pub mod document_charset;
pub mod font;
pub mod galcal;
pub mod hash;
pub mod image;
pub mod legacy_text;
pub mod music_analysis;
pub mod ocr;
pub mod ocrline;
pub mod pano;
pub mod parse;
pub mod signal;
pub mod stats;
pub mod text;
pub mod ts;
pub mod upscale;

#[cfg(test)]
mod test_alloc;

// 上游 crate 的 `fcp_*` C 导出随本库一起导出（cdylib / staticlib / iOS 伞形库都靠这一行把它
// 链进来；不引用就会被当成没用的依赖丢掉）。见 Cargo.toml 的说明。
pub extern crate fushi_asr_cue_post;

/// C ABI 版本。Dart 侧加载时比对，不一致抛带原因的加载异常。
pub const ABI_VERSION: i32 = 5;

/// 各导出函数的返回码：公共段全库同一套（fushi_ffi_core），本库专属码只落在
/// `fushi_ffi_core::ranges::COMPUTE`（`-400..=-499`）里，按域分小段。Dart 侧对应 `FfiStatus.compute*`。
pub mod status {
    pub use fushi_ffi_core::status::*;

    /// 归档：包加密了、调用方没给口令。
    pub const ARCHIVE_PASSWORD_REQUIRED: i32 = -400;
    /// 归档：给的口令不对（或加密数据损坏——两者在密码学上分不开，7-Zip 也报「口令错误？」）。
    pub const ARCHIVE_WRONG_PASSWORD: i32 = -401;
    /// 归档：条目路径不安全（zip-slip 等），整包拒绝。
    pub const ARCHIVE_UNSAFE_ENTRY: i32 = -402;
    /// 归档：解出的总字节数或文件数超过调用方给的上限。
    pub const ARCHIVE_TOO_LARGE: i32 = -403;
    /// 归档：格式或压缩方法本库不支持（含 RAR、未编进的压缩算法）。
    pub const ARCHIVE_UNSUPPORTED: i32 = -404;
    /// 归档：分卷包拼不全：给的不是第一卷（`.001`），或后面缺卷。
    pub const ARCHIVE_MISSING_VOLUME: i32 = -405;

    /// AACS：未加密单元的 TS 同步字节不对（数据损坏或不是 M2TS），与密钥无关。
    pub const AACS_CLEAR_UNIT_INVALID: i32 = -410;
    /// AACS：所有 unit key 都解不出合法 TS，且还没有证据表明 key 是对的。
    pub const AACS_NO_MATCHING_KEY: i32 = -411;
    /// AACS：所有 unit key 都解不出合法 TS，但此前已用这批 key 解开过加密单元（数据损坏，不是密钥问题）。
    pub const AACS_UNIT_CORRUPT: i32 = -412;
    /// ECDSA P-256 验签不通过（签名格式合法但不对，或 r / s 不在 [1, n-1]）。
    pub const P256_SIGNATURE_INVALID: i32 = -413;

    /// 音乐分析：ORT 接不上（模型被禁用，只剩 DSP）。
    pub const MANA_RUNTIME_UNAVAILABLE: i32 = -420;
    /// 音乐分析：引擎没启动。
    pub const MANA_NOT_STARTED: i32 = -421;

    /// 超分：ORT 运行时接不上（库不在 / 版本太旧）。
    pub const UPSCALE_RUNTIME_UNAVAILABLE: i32 = -430;
    /// 超分：引擎还没 `ffc_upscale_start` / 没配置档位。
    pub const UPSCALE_NOT_READY: i32 = -431;
    /// 超分：缓存里没有。
    pub const UPSCALE_NOT_CACHED: i32 = -432;
    /// 超分：这个后端跑不了这一档。
    pub const UPSCALE_UNSUPPORTED: i32 = -433;
}

/// 跑 [body]，把 panic 转成 [status::PANIC]（并记进本线程最近错误，见 [ffc_last_error]）。
#[allow(unused_imports)]
pub(crate) use fushi_ffi_core::guard;

/// 把 Rust 分配的字节交给调用方：写 `out_ptr` / `out_len`，之后用 [ffc_free_bytes] 释放。
#[allow(unused_imports)]
pub(crate) use fushi_ffi_core::hand_over_bytes;

fushi_ffi_core::ffi_exports! {
    abi_version: ffc_abi_version = ABI_VERSION;
    free_bytes: ffc_free_bytes;
    free_string: ffc_free_string;
    last_error: ffc_last_error;
}

/// libmpv 等只认 `void (*)(void*)` 的 C 库的唤醒回调（见 [dart_port::port_wakeup]）。
///
/// # Safety
/// `d` 为空（什么也不做）或指向有效的 [dart_port::PortWakeup]。
#[no_mangle]
pub unsafe extern "C" fn ffc_port_wakeup(d: *mut std::ffi::c_void) {
    dart_port::port_wakeup(d)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guard_turns_panic_into_status() {
        assert_eq!(guard(|| panic!("boom")), status::PANIC);
        assert_eq!(guard(|| status::OK), status::OK);
    }

    #[test]
    fn handed_over_bytes_roundtrip() {
        let mut ptr = std::ptr::null_mut();
        let mut len = 0usize;
        unsafe { hand_over_bytes(vec![1, 2, 3], &mut ptr, &mut len) };
        assert_eq!(len, 3);
        assert_eq!(unsafe { std::slice::from_raw_parts(ptr, len) }, &[1, 2, 3]);
        unsafe { ffc_free_bytes(ptr, len) };
    }
}
