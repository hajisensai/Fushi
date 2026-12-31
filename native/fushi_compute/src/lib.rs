//! Fushi 计算内核：CPU 密集操作（哈希 / 图像 / 文本匹配 / 信号处理）的 C ABI，外加少量进程级有状态引擎
//! （音乐分析 / 超分的工作线程，以及 `presence.rs` 的 Discord 动态本地 IPC 客户端）。presence 不是计算型，
//! 放在这里是因为本库已是五端硬依赖、已有「后台线程 + Dart 原生端口事件」的引擎形态，新开 crate 要动原生
//! 登记表、五端构建脚本与多个 CI workflow；移动端照样编进来但从不调用。
//!
//! ABI 约定（Dart 侧见 packages/fushi_compute）：
//! - 导出符号一律 `ffc_<域>_<动作>`，`#[no_mangle] pub extern "C"`；每个域一个模块文件
//!   （`archive.rs` / `font.rs` / `galcal.rs` / `hash.rs` / `image.rs` / `kindle/` / `music_analysis.rs` / `ocr.rs` / `ocrline.rs` / `presence.rs` / `signal.rs` / `stats.rs` / `text.rs` / `ts.rs`），互不依赖；
//!   `dart.rs` 是共用的 Dart 数值语义复刻（`max` / `min` / `clamp` / `compareTo` / `List.sort`）。
//! - 数据走原始缓冲区（指针 + 长度），不走 JSON：这些接口按块 / 像素 / 字符批量调用，
//!   编码开销会吃掉收益（fushi_fsrs 实测逐次 JSON 往返 25～30 µs）。
//!   例外：`ffc_presence_set` 收一段 JSON（Discord 协议本身就是 JSON，Rust 原样嵌入、低频调用）。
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
//!   与公共段重叠的 `-20..=-30` 搬进 `-400..=-499` 号段（[status]），同步文件读写失败改报公共的 `IO_ERROR`；v6：`ffc_archive_extract` 加 `flags`
//!   （软件包还原 Unix 权限位 / 符号链接）与 `progress`（进度出口）两个参数；v7：`ffc_parse_sanitize_chapter`
//!   加 `lang` 参数（[parse::sanitize::STEP_CONTENT_LANGUAGE] 的兜底内容语言）；v8：学习统计派生从一次性的
//!   `ffc_stats_derive` 换成常驻状态的 `ffc_stats_open` / `ffc_stats_apply` / `ffc_stats_view` / `ffc_stats_close`；
//!   v9：`ffc_parse_sanitize_chapter` 的 head 注入总在 `<html …>` 之后，不再因标签次序返回 `BAD_INPUT`；
//!   v10：`ffc_stats_apply` 的游玩会话行加来源 `deviceId`（输入格式 4）；v12：文件名解析记录的 `flags` 加
//!   位 1，标明季号只是标题末尾的裸数字，调用方不能再把它当成明写的季号）。

// 让 cargo 的新鲜度指纹带上「这是哪个 worktree」：多个 worktree 共用一个 CARGO_TARGET_DIR 时，没有它会把别的
// worktree 编出的产物当成本 worktree 的直接用（假绿 / 假红）。值来自仓库根 .cargo/config.toml 的 [env]，不进产物。
// 每个 native crate 的入口文件都要有这一行（守卫 fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart）。
const _: Option<&str> = option_env!("FUSHI_WORKTREE_ROOT");

pub mod archive;
mod byte_batch;
pub mod crypto;
pub mod dart;
/// 原生线程 → Dart 的事件通道（全库共用一份，见 fushi_ffi_core）。
pub use fushi_ffi_core::dart_port;
pub mod document_charset;
pub mod font;
pub mod galcal;
pub mod hash;
pub mod image;
pub mod kindle;
pub mod legacy_text;
pub mod music_analysis;
pub mod ocr;
pub mod ocrline;
pub mod pano;
pub mod parse;
pub mod presence;
pub mod signal;
pub mod stats;
pub mod text;
pub mod ts;
pub mod unicode_norm;
pub mod upscale;

#[cfg(test)]
mod test_alloc;

// 上游 crate 的 `fcp_*` C 导出随本库一起导出（cdylib / staticlib / iOS 伞形库都靠这一行把它
// 链进来；不引用就会被当成没用的依赖丢掉）。见 Cargo.toml 的说明。
pub extern crate fushi_asr_cue_post;

/// C ABI 版本。Dart 侧加载时比对，不一致抛带原因的加载异常。
pub const ABI_VERSION: i32 = 12;

/// 各导出函数的返回码：公共段全库同一套（fushi_ffi_core），本库专属码只落在
/// `fushi_ffi_core::ranges::COMPUTE`（`-400..=-499`）里，按域分小段。Dart 侧对应 `FfiStatus.compute*`。
pub mod status {
    fushi_ffi_core::crate_status! {
        range: COMPUTE;
        /// 归档：包加密了、调用方没给口令。
        ARCHIVE_PASSWORD_REQUIRED = -400 => "archive_password_required";
        /// 归档：给的口令不对（或加密数据损坏——两者在密码学上分不开，7-Zip 也报「口令错误？」）。
        ARCHIVE_WRONG_PASSWORD = -401 => "archive_wrong_password";
        /// 归档：条目路径不安全（zip-slip 等），整包拒绝。
        ARCHIVE_UNSAFE_ENTRY = -402 => "archive_unsafe_entry";
        /// 归档：解出的总字节数或文件数超过调用方给的上限。
        ARCHIVE_TOO_LARGE = -403 => "archive_too_large";
        /// 归档：格式或压缩方法本库不支持（含 RAR、未编进的压缩算法）。
        ARCHIVE_UNSUPPORTED = -404 => "archive_unsupported";
        /// 归档：分卷包拼不全：给的不是第一卷（`.001`），或后面缺卷。
        ARCHIVE_MISSING_VOLUME = -405 => "archive_missing_volume";

        /// AACS：未加密单元的 TS 同步字节不对（数据损坏或不是 M2TS），与密钥无关。
        AACS_CLEAR_UNIT_INVALID = -410 => "aacs_clear_unit_invalid";
        /// AACS：所有 unit key 都解不出合法 TS，且还没有证据表明 key 是对的。
        AACS_NO_MATCHING_KEY = -411 => "aacs_no_matching_key";
        /// AACS：所有 unit key 都解不出合法 TS，但此前已用这批 key 解开过加密单元（数据损坏，不是密钥问题）。
        AACS_UNIT_CORRUPT = -412 => "aacs_unit_corrupt";
        /// ECDSA P-256 验签不通过（签名格式合法但不对，或 r / s 不在 [1, n-1]）。
        P256_SIGNATURE_INVALID = -413 => "p256_signature_invalid";

        /// 音乐分析：ORT 接不上（模型被禁用，只剩 DSP）。
        MANA_RUNTIME_UNAVAILABLE = -420 => "mana_runtime_unavailable";
        /// 音乐分析：引擎没启动。
        MANA_NOT_STARTED = -421 => "mana_not_started";

        /// 超分：ORT 运行时接不上（库不在 / 版本太旧）。
        UPSCALE_RUNTIME_UNAVAILABLE = -430 => "upscale_runtime_unavailable";
        /// 超分：引擎还没 `ffc_upscale_start` / 没配置档位。
        UPSCALE_NOT_READY = -431 => "upscale_not_ready";
        /// 超分：缓存里没有。
        UPSCALE_NOT_CACHED = -432 => "upscale_not_cached";
        /// 超分：这个后端跑不了这一档。
        UPSCALE_UNSUPPORTED = -433 => "upscale_unsupported";

        /// Discord 动态：客户端没启动（`ffc_presence_set` 在 `ffc_presence_start` 之前 / `ffc_presence_stop` 之后）。
        PRESENCE_NOT_STARTED = -440 => "presence_not_started";

        /// Kindle 书：有 DRM 加密（本库不解密）。
        KINDLE_ENCRYPTED = -450 => "kindle_encrypted";
        /// Kindle 书：不是 MOBI / KF8 容器，或是没做的变体（KFX、Topaz、印刷复刻版、未知压缩）。
        KINDLE_UNSUPPORTED = -451 => "kindle_unsupported";
        /// Kindle 书：解出的内容超过上限。
        KINDLE_TOO_LARGE = -452 => "kindle_too_large";
    }
}

/// 跑 [body]，把 panic 转成 [status::PANIC]（并记进本线程最近错误，见 [ffc_last_error]）。
#[allow(unused_imports)]
pub(crate) use fushi_ffi_core::guard;

/// 返回句柄的导出用：失败 / panic 返回空指针并记进本线程最近错误（见 [ffc_last_error]）。
pub(crate) use fushi_ffi_core::{guard_ptr, into_handle};

/// 把 Rust 分配的字节交给调用方：写 `out_ptr` / `out_len`，之后用 [ffc_free_bytes] 释放。
#[allow(unused_imports)]
pub(crate) use fushi_ffi_core::hand_over_bytes;

fushi_ffi_core::ffi_exports! {
    abi_version: ffc_abi_version = ABI_VERSION;
    free_bytes: ffc_free_bytes;
    free_string: ffc_free_string;
    last_error: ffc_last_error;
    kinds: status::kind_of;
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
