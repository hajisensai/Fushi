//! 本仓 Rust 原生 crate 共用的 C ABI 约定。每个 crate 只写业务体，下面这些只在这里写一次：
//!
//! - **状态码**（[status]）：`0` 成功、负数失败。公共段 `-1..=-99` 与 `-100`（panic）全库同义；各 crate
//!   专属的码只能落在 [ranges] 给它分的号段里，不再出现「同一个 -4 在两个库里是两回事」。Dart 侧只有一份
//!   `FfiStatus`（packages/fushi_ffi_view `native_call.dart`），由守卫 `ffi_status_parity_guard_test.dart`
//!   逐项对着本文件核对。
//! - **panic 隔离**（[guard] / [guard_ptr]）：一律 `catch_unwind`，panic 转成 [status::PANIC] / 空指针，并把
//!   原因写进本线程的最近错误。
//! - **报错通道**（[set_last_error] / [take_last_error_json]）：返回状态码的函数失败时，原因写进线程局部的
//!   最近错误；Dart 经 `<p>_last_error` 取回结构化 JSON `{"kind": ..., "message": ...}`。JSON 命令型接口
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
}

/// 各 crate 专属状态码的号段（闭区间，负数）。专属码只能取自己号段里的值；公共段（`-1..=-99`、`-100`）
/// 不许另作他用。新 crate 在这里领一个号段。
pub mod ranges {
    /// fushi_music：`-200..=-299`。
    pub const MUSIC: (i32, i32) = (-299, -200);
    /// fushi_rwkv：`-300..=-399`。
    pub const RWKV: (i32, i32) = (-399, -300);
    /// fushi_fsrs：`-1000..=-1099`。
    pub const FSRS: (i32, i32) = (-1099, -1000);

    /// [code] 是否落在 [range] 里。
    pub const fn contains(range: (i32, i32), code: i32) -> bool {
        code >= range.0 && code <= range.1
    }
}

thread_local! {
    static LAST_ERROR: RefCell<Option<(String, String)>> = const { RefCell::new(None) };
}

/// 记下本线程最近一次失败：[kind] 是稳定的机器可读类别（`snake_case`），[message] 是给人看的原因。
pub fn set_last_error(kind: &str, message: impl Into<String>) {
    LAST_ERROR.with(|slot| *slot.borrow_mut() = Some((kind.to_string(), message.into())));
}

/// 清掉本线程的最近错误（一次调用开始时调，免得把上一次的原因当成这一次的）。
pub fn clear_last_error() {
    LAST_ERROR.with(|slot| *slot.borrow_mut() = None);
}

/// 本线程最近一次失败的 `(kind, message)`（不取走）。
pub fn last_error() -> Option<(String, String)> {
    LAST_ERROR.with(|slot| slot.borrow().clone())
}

/// 本线程最近一次失败，序列化成 `{"kind": ..., "message": ...}`；没有返回 None。
pub fn take_last_error_json() -> Option<String> {
    last_error().map(|(kind, message)| {
        let mut out = String::from("{\"kind\":");
        push_json_string(&mut out, &kind);
        out.push_str(",\"message\":");
        push_json_string(&mut out, &message);
        out.push('}');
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

/// 跑返回状态码的 [body]：panic 转成 [status::PANIC] 并记进最近错误（kind `panic`）。
pub fn guard(body: impl FnOnce() -> i32) -> i32 {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(code) => code,
        Err(payload) => {
            set_last_error("panic", panic_message(payload.as_ref()));
            status::PANIC
        }
    }
}

/// 跑返回指针的 [body]：panic 转成空指针并记进最近错误（kind `panic`）。
pub fn guard_ptr<T>(body: impl FnOnce() -> *mut T) -> *mut T {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(ptr) => ptr,
        Err(payload) => {
            set_last_error("panic", panic_message(payload.as_ref()));
            std::ptr::null_mut()
        }
    }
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
/// 那个导出释放；没有则空指针）。名字由调用方给全，带 crate 前缀：
///
/// ```ignore
/// fushi_ffi_core::ffi_exports! {
///     abi_version: ffc_abi_version = ABI_VERSION;
///     free_bytes: ffc_free_bytes;
///     free_string: ffc_free_string;
///     last_error: ffc_last_error;
/// }
/// ```
#[macro_export]
macro_rules! ffi_exports {
    (
        abi_version: $abi:ident = $version:expr;
        free_bytes: $free_bytes:ident;
        free_string: $free_string:ident;
        last_error: $last_error:ident;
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

        /// 本线程最近一次失败：`{"kind": ..., "message": ...}`（UTF-8，新分配，用同一个库的释放字符串导出
        /// 释放）；没有则空指针。
        #[no_mangle]
        pub extern "C" fn $last_error() -> *mut ::std::ffi::c_char {
            ::std::panic::catch_unwind($crate::take_last_error_json)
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

    ffi_exports! {
        abi_version: ftest_abi_version = 7;
        free_bytes: ftest_free_bytes;
        free_string: ftest_free_string;
        last_error: ftest_last_error;
    }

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
        let all = [ranges::MUSIC, ranges::RWKV, ranges::FSRS];
        for (i, a) in all.iter().enumerate() {
            assert!(a.1 < -100, "{a:?} overlaps the common section");
            for b in &all[i + 1..] {
                assert!(a.1 < b.0 || b.1 < a.0, "{a:?} overlaps {b:?}");
            }
        }
    }

    #[test]
    fn guard_turns_a_panic_into_status_and_last_error() {
        clear_last_error();
        assert_eq!(guard(|| 3), 3);
        assert_eq!(last_error(), None);
        let code = guard(|| panic!("boom"));
        assert_eq!(code, status::PANIC);
        assert_eq!(last_error(), Some(("panic".into(), "panic: boom".into())));
        let p: *mut u8 = guard_ptr(|| panic!("again"));
        assert!(p.is_null());
    }

    #[test]
    fn last_error_export_is_structured_json() {
        clear_last_error();
        assert!(ftest_last_error().is_null());
        set_last_error("io", "can't open \"x\"\n");
        let raw = ftest_last_error();
        let text = unsafe { CStr::from_ptr(raw) }.to_str().unwrap().to_string();
        unsafe { ftest_free_string(raw) };
        assert_eq!(text, r#"{"kind":"io","message":"can't open \"x\"\n"}"#);
        assert_eq!(ftest_abi_version(), 7);
    }

    #[test]
    fn error_envelope_keeps_error_a_string_and_adds_kind() {
        assert_eq!(
            error_envelope("unwired", "gen4: not wired", Some(r#""op":"x""#)),
            r#"{"error":"gen4: not wired","kind":"unwired","op":"x"}"#
        );
        assert_eq!(error_envelope("other", "a\u{1}b", None), r#"{"error":"a\u0001b","kind":"other"}"#);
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
