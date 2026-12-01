//! 本仓 Rust 原生 crate 共用的 C ABI 约定。每个 crate 只写业务体，下面这些只在这里写一次：
//!
//! - **状态码**（[status]）：`0` 成功、负数失败。公共段 `-1..=-99` 与 `-100`（panic）全库同义；各 crate
//!   专属的码只能落在 [ranges] 给它分的号段里，不再出现「同一个 -4 在两个库里是两回事」。Dart 侧只有一份
//!   `FfiStatus`（packages/fushi_ffi_view `native_call.dart`），由守卫 `ffi_status_parity_guard_test.dart`
//!   逐项对着本文件核对。
//! - **panic 隔离**（[guard] / [guard_result] / [guard_ptr]）：一律 `catch_unwind`，panic 转成 [status::PANIC] /
//!   空指针，并把原因写进本线程的最近错误。
//! - **报错通道**（[FfiError] / [take_last_error_json]）：每次导出调用进门先清掉本线程的最近错误，失败时
//!   由 guard 统一写一条新的——[guard_result] 写业务体给的 [FfiError]（状态码 + 具体原因），[guard] 遇到
//!   裸返回的负数状态码只记码。最近错误里只存「码 + 原因」，kind 一律在 `<p>_last_error` 取走时由码派生
//!   （公共码查 [status::kind_of]，crate 专属码查该 crate 用 [crate_status!] 声明的表），码与 kind 一一
//!   对应、调用点写不出别的 kind。Dart 经 `<p>_last_error` 取回结构化 JSON `{"kind": ..., "message": ...}`，
//!   读一次就取走：最近错误只可能是这一次调用的，不会把上一次（例如一次早先的 panic）的原因当成这一次的。
//!   这条只在「导出函数体第一句就是 guard」时成立：接了 [ffi_exports!] 的 crate 里，返回状态码的导出一律
//!   整段包在 guard 里（参数校验也在里面），守卫 `ffi_guard_first_guard_test.dart` 逐个核对。JSON 命令型接口
//!   （`ffsrs_call`、`fp2p_*`）的错误信封用 [error_envelope]，形如 `{"error": "<message>", "kind": "<kind>"}`：
//!   `error` 仍是字符串（服务端 / ctl 原样透传给外部客户端的形状不变），`kind` 是新增字段。
//! - **缓冲区所有权**（[hand_over_bytes] / [free_bytes] / [into_c_string] / [free_c_string]）：Rust 分配、交给
//!   调用方的内存只能经同一个库的 `<p>_free_bytes` / `<p>_free_string` 还回来。
//! - **ABI 握手**（[ffi_exports!]）：生成 `<p>_abi_version` / `<p>_free_bytes` / `<p>_free_string` /
//!   `<p>_last_error` 四个导出；名字由调用方给全（带 crate 前缀），iOS 伞形单库里不会重名。
//! - **原生线程 → Dart 的事件通道**（[dart_port]）：长驻、带回调的引擎唯一的回调通道（不用
//!   `NativeCallable.listener`，BUG-5413）。

// 让 cargo 的新鲜度指纹带上「这是哪个 worktree」：多个 worktree 共用一个 CARGO_TARGET_DIR 时，没有它会把别的
// worktree 编出的产物当成本 worktree 的直接用（假绿 / 假红）。值来自仓库根 .cargo/config.toml 的 [env]，不进产物。
// 每个 native crate 的入口文件都要有这一行（守卫 fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart）。
const _: Option<&str> = option_env!("FUSHI_WORKTREE_ROOT");

use std::cell::RefCell;
use std::ffi::{CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr::NonNull;

pub mod dart_port;

/// 全库共用的返回码。公共段的含义在所有 crate 里一致；crate 专属码见 [ranges]。
pub mod status {
    /// 成功。
    pub const OK: i32 = 0;
    /// 必需的指针为空。
    pub const NULL_ARGUMENT: i32 = -1;
    /// 参数取值非法（长度、尺寸、取值范围、路径不是 UTF-8、句柄已关闭）。
    pub const INVALID_ARGUMENT: i32 = -2;
    /// 输入数据无法解析（坏图、截断的流、线格式不对）。
    pub const BAD_INPUT: i32 = -3;
    /// 调用方给的输出缓冲区不够大。
    pub const BUFFER_TOO_SMALL: i32 = -4;
    /// 读写文件 / 设备失败。
    pub const IO_ERROR: i32 = -5;
    /// 调用方经取消标志取消。
    pub const CANCELLED: i32 = -6;
    /// Rust 侧 panic（已接住）。
    pub const PANIC: i32 = -100;

    /// 公共码的稳定 kind（`snake_case`，进 `<p>_last_error` 的 `kind`）。crate 专属码的 kind 由该 crate
    /// 用 [crate_status!](crate::crate_status) 和码一起声明，它生成的 `status::kind_of` 先查自己的表、再落到
    /// 这里；不在任何表里的码是 `"unknown_status"`。
    pub const fn kind_of(code: i32) -> &'static str {
        match code {
            OK => "ok",
            NULL_ARGUMENT => "null_argument",
            INVALID_ARGUMENT => "invalid_argument",
            BAD_INPUT => "bad_input",
            BUFFER_TOO_SMALL => "buffer_too_small",
            IO_ERROR => "io",
            CANCELLED => "cancelled",
            PANIC => "panic",
            _ => "unknown_status",
        }
    }
}

/// 各 crate 专属状态码的号段（闭区间，负数）。专属码只能取自己号段里的值；公共段（`-1..=-99`、`-100`）
/// 不许另作他用。新 crate 在这里领一个号段。
pub mod ranges {
    /// fushi_music：`-200..=-299`。
    pub const MUSIC: (i32, i32) = (-299, -200);
    /// fushi_rwkv：`-300..=-399`。
    pub const RWKV: (i32, i32) = (-399, -300);
    /// fushi_compute：`-400..=-499`。
    pub const COMPUTE: (i32, i32) = (-499, -400);
    /// fushi_fsrs：`-1000..=-1099`。
    pub const FSRS: (i32, i32) = (-1099, -1000);

    /// [code] 是否落在 [range] 里。
    pub const fn contains(range: (i32, i32), code: i32) -> bool {
        code >= range.0 && code <= range.1
    }
}

/// 在一个 crate 的 `pub mod status { ... }` 里声明本 crate 的专属返回码：码与它的 kind 写在一起，生成
///
/// - `pub use fushi_ffi_core::status::*;`（公共段）；
/// - 每个码一个 `pub const NAME: i32`（编译期断言落在 [ranges] 里本 crate 的号段内）；
/// - `pub const KINDS: &[(i32, &str)]` 与 `pub const fn kind_of(code) -> &str`：先查本表，再落到公共的
///   [status::kind_of]。[ffi_exports!] 生成的 `<p>_last_error` 用它派生 kind。
///
/// ```ignore
/// pub mod status {
///     fushi_ffi_core::crate_status! {
///         range: MUSIC;
///         /// 扫描根不存在或不是目录。
///         NOT_FOUND = -200 => "not_found";
///     }
/// }
/// ```
#[macro_export]
macro_rules! crate_status {
    (
        range: $range:ident;
        $( $(#[$meta:meta])* $name:ident = $code:literal => $kind:literal; )*
    ) => {
        pub use $crate::status::*;
        $(
            $(#[$meta])*
            pub const $name: i32 = $code;
        )*
        const _: () = {
            $(
                assert!(
                    $crate::ranges::contains($crate::ranges::$range, $code),
                    concat!(stringify!($name), " is outside this crate's status range"),
                );
            )*
        };

        /// 本 crate 专属码与它的 kind（`<p>_last_error` 的 `kind`）。
        pub const KINDS: &[(i32, &str)] = &[$(($code, $kind)),*];

        /// 码 → kind：本 crate 专属码查 [KINDS]，其余落到公共的 `fushi_ffi_core::status::kind_of`。
        pub const fn kind_of(code: i32) -> &'static str {
            let mut i = 0;
            while i < KINDS.len() {
                if KINDS[i].0 == code {
                    return KINDS[i].1;
                }
                i += 1;
            }
            $crate::status::kind_of(code)
        }
    };
}

/// 本线程最近一次失败：状态码 + 原因（None = 只有码，取走时由 kind 与码拼一条）。
type LastError = (i32, Option<String>);

thread_local! {
    static LAST_ERROR: RefCell<Option<LastError>> = const { RefCell::new(None) };
}

/// 一次失败：状态码 + 给人看的原因。kind 不由调用点给，取走最近错误时由码派生（见 [crate_status!]），
/// 同一个码永远是同一个 kind。返回状态码的导出函数的业务体返回 `Result<i32, FfiError>`，交给
/// [guard_result] 统一写最近错误、转成状态码。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FfiError {
    /// 返回给调用方的状态码（负数；公共段或本 crate 号段里的码）。
    pub status: i32,
    /// 给人看的原因；None 时由 kind 与码拼一条。
    pub message: Option<String>,
}

impl FfiError {
    /// 状态码 + 原因（公共码或本 crate 专属码都行，kind 由码派生）。
    pub fn new(status: i32, message: impl Into<String>) -> Self {
        Self {
            status,
            message: Some(message.into()),
        }
    }

    /// 只有状态码，没有更具体的原因。
    pub fn from_status(code: i32) -> Self {
        Self {
            status: code,
            message: None,
        }
    }

    /// 读写文件 / 设备失败（[status::IO_ERROR]），原因带上底层错误。
    pub fn io(context: &str, err: impl std::fmt::Display) -> Self {
        Self::new(status::IO_ERROR, format!("{context}: {err}"))
    }

    /// 输入数据无法解析（[status::BAD_INPUT]）。
    pub fn bad_input(message: impl Into<String>) -> Self {
        Self::new(status::BAD_INPUT, message)
    }

    /// 参数取值非法（[status::INVALID_ARGUMENT]）。
    pub fn invalid_argument(message: impl Into<String>) -> Self {
        Self::new(status::INVALID_ARGUMENT, message)
    }

    /// 必需的指针为空（[status::NULL_ARGUMENT]）。
    pub fn null_argument(what: &str) -> Self {
        Self::new(status::NULL_ARGUMENT, format!("{what} is null"))
    }

    /// 写进本线程的最近错误。
    fn record(&self) {
        LAST_ERROR.with(|slot| *slot.borrow_mut() = Some((self.status, self.message.clone())));
    }

    /// 在 [guard] 业务体里就地失败：写进本线程的最近错误，返回状态码（guard 不会再拿只有码的一条
    /// 覆盖它）。整段业务体本来就是 `Result` 的用 [guard_result]。
    pub fn report(self) -> i32 {
        self.record();
        self.status
    }
}

impl From<i32> for FfiError {
    fn from(code: i32) -> Self {
        Self::from_status(code)
    }
}

impl std::fmt::Display for FfiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match &self.message {
            Some(message) => write!(f, "{message} ({})", self.status),
            None => write!(f, "status {}", self.status),
        }
    }
}

/// 清掉本线程的最近错误。每个 guard 进门都调，免得把上一次调用的原因当成这一次的。
pub fn clear_last_error() {
    LAST_ERROR.with(|slot| *slot.borrow_mut() = None);
}

/// 本线程最近一次失败的 `(状态码, 原因)`（不取走；测试与 crate 内部诊断用）。只有码时原因为 None。
pub fn last_error() -> Option<(i32, Option<String>)> {
    LAST_ERROR.with(|slot| slot.borrow().clone())
}

/// 取走本线程最近一次失败，序列化成 `{"kind": ..., "message": ..., "status": <码>}`；没有返回 None。取走后
/// 再读为 None。kind 由 [kind_of] 从码派生（[ffi_exports!] 传入本 crate 的 `status::kind_of`）；没有原因时
/// message 是 `"<kind> (<码>)"`。`status` 让只拿到空指针的调用方（[guard_ptr] 导出）也知道失败码。
pub fn take_last_error_json(kind_of: fn(i32) -> &'static str) -> Option<String> {
    LAST_ERROR
        .with(|slot| slot.borrow_mut().take())
        .map(|(code, message)| {
            let kind = kind_of(code);
            let message = message.unwrap_or_else(|| format!("{kind} ({code})"));
            let mut out = String::from("{\"kind\":");
            push_json_string(&mut out, kind);
            out.push_str(",\"message\":");
            push_json_string(&mut out, &message);
            out.push_str(&format!(",\"status\":{code}}}"));
            out
        })
}

/// JSON 命令型接口的错误信封：`{"error": "<message>", "kind": "<kind>"}`，后面可再接 [extra] 里的
/// 字段（已序列化的 `"key": value` 片段，逗号分隔，不带外层括号）。`error` 恒为字符串。
pub fn error_envelope(kind: &str, message: &str, extra: Option<&str>) -> String {
    let mut out = String::from("{\"error\":");
    push_json_string(&mut out, message);
    out.push_str(",\"kind\":");
    push_json_string(&mut out, kind);
    if let Some(extra) = extra.filter(|e| !e.is_empty()) {
        out.push(',');
        out.push_str(extra);
    }
    out.push('}');
    out
}

/// 把 [s] 写成 JSON 字符串字面量（带引号）追加到 [out]。
pub fn push_json_string(out: &mut String, s: &str) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

/// panic 载荷里的文字。
pub fn panic_message(payload: &(dyn std::any::Any + Send)) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        format!("panic: {s}")
    } else if let Some(s) = payload.downcast_ref::<String>() {
        format!("panic: {s}")
    } else {
        "panic".to_string()
    }
}

/// 记下一次 panic（[status::PANIC] + 载荷文字）。
fn record_panic(payload: &(dyn std::any::Any + Send)) {
    FfiError::new(status::PANIC, panic_message(payload)).record();
}

/// 跑返回状态码的 [body]：进门清掉本线程最近错误；返回负数状态码而业务体没写更具体的原因时，只记下
/// 这个码（kind 取走时派生）；panic 转成 [status::PANIC] 并记进最近错误。失败有具体原因可给的业务体用
/// [guard_result]。导出函数体的第一句必须就是它（或 [guard_result]），参数校验也写在 [body] 里。
pub fn guard(body: impl FnOnce() -> i32) -> i32 {
    clear_last_error();
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(code) => {
            if code < 0 && last_error().is_none() {
                FfiError::from_status(code).record();
            }
            code
        }
        Err(payload) => {
            record_panic(payload.as_ref());
            status::PANIC
        }
    }
}

/// 跑返回 `Result<i32, FfiError>` 的 [body]：进门清掉本线程最近错误；`Err` 写进最近错误并返回它的状态码；
/// panic 同 [guard]。
pub fn guard_result(body: impl FnOnce() -> Result<i32, FfiError>) -> i32 {
    guard(|| match body() {
        Ok(code) => code,
        Err(err) => err.report(),
    })
}

/// 跑返回指针（句柄）的 [body]：进门清掉本线程最近错误；业务体失败（[FfiError]）或 panic 时返回空指针并
/// 记进最近错误。成功值是 [NonNull]，所以「返回空指针」与「写了这一次的原因」总是同时发生：调用方见到
/// 空指针就读 `<p>_last_error`（带 `status`）。返回指针的导出函数体第一句必须就是它（守卫
/// `ffi_guard_first_guard_test.dart`）。
pub fn guard_ptr<T>(body: impl FnOnce() -> Result<NonNull<T>, FfiError>) -> *mut T {
    clear_last_error();
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(ptr)) => ptr.as_ptr(),
        Ok(Err(err)) => {
            err.record();
            std::ptr::null_mut()
        }
        Err(payload) => {
            record_panic(payload.as_ref());
            std::ptr::null_mut()
        }
    }
}

/// 把新建的 Rust 对象交给调用方当句柄（[guard_ptr] 的成功值）；对应的 `*_free` 导出用 `Box::from_raw`
/// 还回来。
pub fn into_handle<T>(value: T) -> NonNull<T> {
    NonNull::from(Box::leak(Box::new(value)))
}

/// 把 Rust 分配的字节交给调用方：写 `out_ptr` / `out_len`，之后用本库的 `<p>_free_bytes` 释放。
///
/// # Safety
/// `out_ptr` / `out_len` 必须非空且可写。
pub unsafe fn hand_over_bytes(bytes: Vec<u8>, out_ptr: *mut *mut u8, out_len: *mut usize) {
    let boxed = bytes.into_boxed_slice();
    *out_len = boxed.len();
    *out_ptr = Box::into_raw(boxed) as *mut u8;
}

/// 释放 [hand_over_bytes] 交出的缓冲区（长度必须与交出时一致）。空指针为 no-op。
///
/// # Safety
/// `ptr` / `len` 必须原样来自本库的 [hand_over_bytes]（或等价的 `Box<[u8]>::into_raw`），且只释放一次。
pub unsafe fn free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)));
    }
}

/// 把 [s] 交给调用方成 NUL 结尾的 C 字符串（内部的 NUL 去掉），之后用本库的 `<p>_free_string` 释放。
pub fn into_c_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(e) => {
            let mut bytes = e.into_vec();
            bytes.retain(|b| *b != 0);
            CString::new(bytes)
                .map(CString::into_raw)
                .unwrap_or(std::ptr::null_mut())
        }
    }
}

/// 释放 [into_c_string] 交出的字符串。空指针为 no-op。
///
/// # Safety
/// `s` 必须原样来自本库的 [into_c_string]，且只释放一次。
pub unsafe fn free_c_string(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

/// `(ptr, len)` → `&[u8]`：空指针且 `len == 0` 是空切片，空指针且 `len > 0` 返回 None。
///
/// # Safety
/// 非空时 `ptr` 指向至少 `len` 字节的可读内存，且在返回切片的生命周期内不被改写。
pub unsafe fn slice_arg<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if ptr.is_null() {
        if len == 0 {
            return Some(&[]);
        }
        return None;
    }
    Some(std::slice::from_raw_parts(ptr, len))
}

/// 生成一个库的四个公共导出：ABI 版本、释放字节、释放字符串、本线程最近错误（JSON，调用方用释放字符串
/// 那个导出释放；没有则空指针）。名字由调用方给全，带 crate 前缀；`kinds` 是本 crate 的码 → kind
/// （有专属码的 crate 用 [crate_status!] 生成的 `status::kind_of`，没有的用公共的）：
///
/// ```ignore
/// fushi_ffi_core::ffi_exports! {
///     abi_version: ffc_abi_version = ABI_VERSION;
///     free_bytes: ffc_free_bytes;
///     free_string: ffc_free_string;
///     last_error: ffc_last_error;
///     kinds: status::kind_of;
/// }
/// ```
#[macro_export]
macro_rules! ffi_exports {
    (
        abi_version: $abi:ident = $version:expr;
        free_bytes: $free_bytes:ident;
        free_string: $free_string:ident;
        last_error: $last_error:ident;
        kinds: $kinds:path;
    ) => {
        /// C ABI 版本。Dart 侧加载时比对，不一致视为库不可用。
        #[no_mangle]
        pub extern "C" fn $abi() -> i32 {
            $version
        }

        /// 释放本库分配并交给调用方的缓冲区（长度必须与交出时一致）。空指针为 no-op。
        ///
        /// # Safety
        /// `ptr` / `len` 必须原样来自本库，且只释放一次。
        #[no_mangle]
        pub unsafe extern "C" fn $free_bytes(ptr: *mut u8, len: usize) {
            let _ = ::std::panic::catch_unwind(::std::panic::AssertUnwindSafe(|| unsafe {
                $crate::free_bytes(ptr, len)
            }));
        }

        /// 释放本库交出的字符串。空指针为 no-op。
        ///
        /// # Safety
        /// `s` 必须原样来自本库，且只释放一次。
        #[no_mangle]
        pub unsafe extern "C" fn $free_string(s: *mut ::std::ffi::c_char) {
            let _ = ::std::panic::catch_unwind(::std::panic::AssertUnwindSafe(|| unsafe {
                $crate::free_c_string(s)
            }));
        }

        /// 取走本线程最近一次失败：`{"kind": ..., "message": ..., "status": <码>}`（UTF-8，新分配，用同一个库的释放字符串
        /// 导出释放）；没有则空指针。读一次就取走，再读为空指针。
        #[no_mangle]
        pub extern "C" fn $last_error() -> *mut ::std::ffi::c_char {
            ::std::panic::catch_unwind(|| $crate::take_last_error_json($kinds))
                .ok()
                .flatten()
                .map($crate::into_c_string)
                .unwrap_or(::std::ptr::null_mut())
        }
    };
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    #[test]
    fn common_codes_are_stable() {
        assert_eq!(status::OK, 0);
        assert_eq!(status::NULL_ARGUMENT, -1);
        assert_eq!(status::INVALID_ARGUMENT, -2);
        assert_eq!(status::BAD_INPUT, -3);
        assert_eq!(status::BUFFER_TOO_SMALL, -4);
        assert_eq!(status::IO_ERROR, -5);
        assert_eq!(status::CANCELLED, -6);
        assert_eq!(status::PANIC, -100);
    }

    #[test]
    fn crate_ranges_do_not_overlap_the_common_codes_or_each_other() {
        let all = [ranges::MUSIC, ranges::RWKV, ranges::COMPUTE, ranges::FSRS];
        for (i, a) in all.iter().enumerate() {
            assert!(a.1 < -100, "{a:?} overlaps the common section");
            for b in &all[i + 1..] {
                assert!(a.1 < b.0 || b.1 < a.0, "{a:?} overlaps {b:?}");
            }
        }
    }

    /// 一个有专属码的假 crate（号段借 MUSIC 的）。测试里用不到它转出的公共段。
    #[allow(unused_imports)]
    mod fake_status {
        crate::crate_status! {
            range: MUSIC;
            /// 写失败。
            WRITE_FAILED = -201 => "write_failed";
            /// 不支持。
            UNSUPPORTED = -202 => "unsupported";
        }
    }

    ffi_exports! {
        abi_version: ftest_abi_version = 7;
        free_bytes: ftest_free_bytes;
        free_string: ftest_free_string;
        last_error: ftest_last_error;
        kinds: fake_status::kind_of;
    }

    /// 经导出取走最近错误（JSON）。
    fn take_export() -> Option<String> {
        let raw = ftest_last_error();
        if raw.is_null() {
            return None;
        }
        let text = unsafe { CStr::from_ptr(raw) }.to_str().unwrap().to_string();
        unsafe { ftest_free_string(raw) };
        Some(text)
    }

    #[test]
    fn guard_turns_a_panic_into_status_and_last_error() {
        clear_last_error();
        assert_eq!(guard(|| 3), 3);
        assert_eq!(last_error(), None);
        let code = guard(|| panic!("boom"));
        assert_eq!(code, status::PANIC);
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"panic","message":"panic: boom","status":-100}"#)
        );
        let p: *mut u8 = guard_ptr(|| panic!("again"));
        assert!(p.is_null());
        assert_eq!(
            last_error(),
            Some((status::PANIC, Some("panic: again".into())))
        );
        let p: *mut u8 = guard_ptr(|| Err(FfiError::invalid_argument("bad size")));
        assert!(p.is_null());
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"invalid_argument","message":"bad size","status":-2}"#)
        );
    }

    #[test]
    fn a_later_failure_never_reports_an_earlier_panic() {
        clear_last_error();
        assert_eq!(guard(|| panic!("old")), status::PANIC);
        // 不读 last_error 就接着调：进门清掉，非 panic 失败写自己的原因。
        assert_eq!(guard(|| status::IO_ERROR), status::IO_ERROR);
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"io","message":"io (-5)","status":-5}"#)
        );
        assert_eq!(guard(|| panic!("old")), status::PANIC);
        let code = guard_result(|| Err(FfiError::io("open x", "denied")));
        assert_eq!(code, status::IO_ERROR);
        assert_eq!(
            last_error(),
            Some((status::IO_ERROR, Some("open x: denied".into())))
        );
        assert_eq!(guard(|| panic!("old")), status::PANIC);
        assert_eq!(
            guard(|| FfiError::bad_input("short").report()),
            status::BAD_INPUT
        );
        assert_eq!(
            last_error(),
            Some((status::BAD_INPUT, Some("short".into())))
        );
        // 成功的调用不留任何原因。
        assert_eq!(guard(|| panic!("old")), status::PANIC);
        assert_eq!(guard_result(|| Ok(status::OK)), status::OK);
        assert_eq!(last_error(), None);
        assert_eq!(guard(|| panic!("old")), status::PANIC);
        let p: *mut u64 = guard_ptr(|| Ok(into_handle(7u64)));
        assert!(!p.is_null());
        assert_eq!(last_error(), None);
        // SAFETY: p 刚由 into_handle 交出，只还这一次。
        drop(unsafe { Box::from_raw(p) });
    }

    #[test]
    fn last_error_export_takes_the_error() {
        clear_last_error();
        assert_eq!(guard(|| status::BAD_INPUT), status::BAD_INPUT);
        assert!(take_export().is_some());
        assert!(take_export().is_none());
    }

    #[test]
    fn a_code_has_one_kind_whether_returned_bare_or_with_a_reason() {
        clear_last_error();
        assert_eq!(guard(|| fake_status::WRITE_FAILED), -201);
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"write_failed","message":"write_failed (-201)","status":-201}"#)
        );
        assert_eq!(
            guard(|| FfiError::new(fake_status::WRITE_FAILED, "disk full").report()),
            -201
        );
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"write_failed","message":"disk full","status":-201}"#)
        );
        assert_eq!(
            guard_result(|| Err(fake_status::UNSUPPORTED.into())),
            fake_status::UNSUPPORTED
        );
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"unsupported","message":"unsupported (-202)","status":-202}"#)
        );
        // 不在任何表里的码。
        assert_eq!(guard(|| -299), -299);
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"unknown_status","message":"unknown_status (-299)","status":-299}"#)
        );
        assert_eq!(fake_status::kind_of(status::CANCELLED), "cancelled");
        assert_eq!(fake_status::KINDS.len(), 2);
    }

    #[test]
    fn last_error_export_is_structured_json() {
        clear_last_error();
        assert!(ftest_last_error().is_null());
        assert_eq!(
            guard(|| FfiError::io("open", "can't open \"x\"\n").report()),
            status::IO_ERROR
        );
        assert_eq!(
            take_export().as_deref(),
            Some(r#"{"kind":"io","message":"open: can't open \"x\"\n","status":-5}"#)
        );
        assert_eq!(ftest_abi_version(), 7);
    }

    #[test]
    fn error_envelope_keeps_error_a_string_and_adds_kind() {
        assert_eq!(
            error_envelope("unwired", "gen4: not wired", Some(r#""op":"x""#)),
            r#"{"error":"gen4: not wired","kind":"unwired","op":"x"}"#
        );
        assert_eq!(
            error_envelope("other", "a\u{1}b", None),
            r#"{"error":"a\u0001b","kind":"other"}"#
        );
    }

    #[test]
    fn bytes_round_trip_through_the_free_export() {
        let mut ptr = std::ptr::null_mut();
        let mut len = 0usize;
        unsafe {
            hand_over_bytes(vec![1, 2, 3], &mut ptr, &mut len);
            assert_eq!(std::slice::from_raw_parts(ptr, len), &[1, 2, 3]);
            ftest_free_bytes(ptr, len);
            ftest_free_bytes(std::ptr::null_mut(), 0);
        }
        let s = into_c_string("a\0b".to_string());
        assert_eq!(unsafe { CStr::from_ptr(s) }.to_str().unwrap(), "ab");
        unsafe { ftest_free_string(s) };
    }

    #[test]
    fn slice_arg_handles_null() {
        unsafe {
            assert_eq!(slice_arg(std::ptr::null(), 0), Some(&[][..]));
            assert_eq!(slice_arg(std::ptr::null(), 3), None);
        }
    }
}
