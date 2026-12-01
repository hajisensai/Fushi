//! `ffc_text_nfkc_batch`：Unicode NFKC 正规化，全仓唯一的完整 NFKC 实现。
//!
//! Dart 标准库没有 `String.normalize`，以前需要 NFKC 的地方要么把整张标量映射表写进 Dart
//! 源码（galgame 校准 OCR 的 4937 行常量表），要么各写一份「近似 NFKC」小映射。完整 NFKC
//! 一律调这里；刻意只要子集（全角 ASCII → 半角等，键已落库、口径不能变）的折叠在
//! `packages/fushi_core/lib/src/utils/jp_codepoint_fold.dart`，那里写明了与 NFKC 的差异。
//!
//! Unicode 版本由 `unicode-normalization` 的版本钉死（见 Cargo.toml 与
//! `tests::unicode_version_is_pinned`）。
//!
//! 一次调用处理一整批字符串（如一行 OCR 的全部字符单元），不逐项跨 FFI。

use crate::{guard, hand_over_bytes, status};
use unicode_normalization::UnicodeNormalization;

/// 本模块正规化所依据的 Unicode 版本（`unicode-normalization` 钉死的版本）。
pub const UNICODE_VERSION: (u8, u8, u8) = unicode_normalization::UNICODE_VERSION;

/// `s` 的 NFKC 形式。
pub fn nfkc(s: &str) -> String {
    s.nfkc().collect()
}

/// 一批 UTF-8 字符串整批做 NFKC。第 `i` 个输入是 `utf8[offsets[i]..offsets[i + 1]]`。
///
/// 输出（Rust 分配，[crate::ffc_free_bytes] 释放），小端：`count + 1` 个 `u32` UTF-8 偏移，
/// 再接结果的 UTF-8 字节（第 `i` 项是 `utf8[off[i]..off[i + 1]]`，与输入同序）。
/// `count == 0` 时返回 OK 且 `*out_ptr` = NULL、`*out_len` = 0。
///
/// 偏移不单调或越界时返回 [status::INVALID_ARGUMENT]，某项不是合法 UTF-8 时返回
/// [status::BAD_INPUT]。
///
/// # Safety
/// `count > 0` 时 `offsets` 指向 `count + 1` 个 `u32`、`utf8` 至少 `offsets[count]` 字节可读；
/// `out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_text_nfkc_batch(
    utf8: *const u8,
    offsets: *const u32,
    count: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if out_ptr.is_null() || out_len.is_null() {
        return status::NULL_ARGUMENT;
    }
    *out_ptr = std::ptr::null_mut();
    *out_len = 0;
    if count == 0 {
        return status::OK;
    }
    if offsets.is_null() {
        return status::NULL_ARGUMENT;
    }
    guard(|| {
        let off = std::slice::from_raw_parts(offsets, count + 1);
        let total = off[count] as usize;
        let all: &[u8] = if total == 0 {
            &[]
        } else if utf8.is_null() {
            return status::NULL_ARGUMENT;
        } else {
            std::slice::from_raw_parts(utf8, total)
        };
        let mut items: Vec<String> = Vec::with_capacity(count);
        for k in 0..count {
            let (a, b) = (off[k] as usize, off[k + 1] as usize);
            if a > b || b > total {
                return status::INVALID_ARGUMENT;
            }
            let Ok(s) = std::str::from_utf8(&all[a..b]) else {
                return status::BAD_INPUT;
            };
            items.push(nfkc(s));
        }
        let utf8_len: usize = items.iter().map(String::len).sum();
        let mut out = Vec::with_capacity(4 * (count + 1) + utf8_len);
        let mut cursor = 0u32;
        out.extend_from_slice(&cursor.to_le_bytes());
        for s in &items {
            cursor += s.len() as u32;
            out.extend_from_slice(&cursor.to_le_bytes());
        }
        for s in &items {
            out.extend_from_slice(s.as_bytes());
        }
        hand_over_bytes(out, out_ptr, out_len);
        status::OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 钉 Unicode 版本：galgame 校准 OCR 的折叠口径冻结在 Unicode 15.0（参照实现同版本）。
    /// 升级 crate 前先确认新版本不改既有标量的 NFKC 映射，再一起改这里。
    #[test]
    fn unicode_version_is_pinned() {
        assert_eq!(UNICODE_VERSION, (15, 0, 0));
    }

    #[test]
    fn nfkc_covers_compatibility_and_composition() {
        assert_eq!(nfkc("ＡＢＣ１２３"), "ABC123");
        assert_eq!(nfkc("\u{3000}"), " ");
        assert_eq!(nfkc("ｶﾞｷﾞ"), "ガギ");
        assert_eq!(nfkc("①㍻"), "1平成");
        assert_eq!(nfkc("e\u{301}"), "é");
        assert_eq!(nfkc("ﬁ"), "fi");
        assert_eq!(nfkc("…"), "...");
        assert_eq!(nfkc("日本語"), "日本語");
    }

    fn run_batch(items: &[&str]) -> (i32, Vec<String>) {
        let mut utf8 = Vec::new();
        let mut offsets = vec![0u32];
        for s in items {
            utf8.extend_from_slice(s.as_bytes());
            offsets.push(utf8.len() as u32);
        }
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len = 0usize;
        let code = unsafe {
            ffc_text_nfkc_batch(
                utf8.as_ptr(),
                offsets.as_ptr(),
                items.len(),
                &mut out_ptr,
                &mut out_len,
            )
        };
        if out_ptr.is_null() {
            return (code, Vec::new());
        }
        let bytes = unsafe { std::slice::from_raw_parts(out_ptr, out_len) }.to_vec();
        crate::ffc_free_bytes(out_ptr, out_len);
        let n = items.len();
        let off =
            |i: usize| u32::from_le_bytes(bytes[4 * i..4 * i + 4].try_into().unwrap()) as usize;
        let base = 4 * (n + 1);
        let texts = (0..n)
            .map(|i| String::from_utf8(bytes[base + off(i)..base + off(i + 1)].to_vec()).unwrap())
            .collect();
        (code, texts)
    }

    #[test]
    fn batch_keeps_order_and_empty_items() {
        let (code, out) = run_batch(&["Ａ", "", "ﾊﾟ", "x"]);
        assert_eq!(code, status::OK);
        assert_eq!(out, vec!["A", "", "パ", "x"]);
    }

    #[test]
    fn batch_rejects_invalid_utf8() {
        let utf8 = [0xffu8, 0xfe];
        let offsets = [0u32, 2];
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len = 0usize;
        let code = unsafe {
            ffc_text_nfkc_batch(
                utf8.as_ptr(),
                offsets.as_ptr(),
                1,
                &mut out_ptr,
                &mut out_len,
            )
        };
        assert_eq!(code, status::BAD_INPUT);
        assert!(out_ptr.is_null());
    }

    #[test]
    fn empty_batch_is_ok_and_null() {
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len = 0usize;
        let code = unsafe {
            ffc_text_nfkc_batch(
                std::ptr::null(),
                std::ptr::null(),
                0,
                &mut out_ptr,
                &mut out_len,
            )
        };
        assert_eq!(code, status::OK);
        assert!(out_ptr.is_null());
    }

    /// 一次性对拍用：把每个标量单独做 NFKC 的非恒等映射写到 `FUSHI_NFKC_DUMP` 指定的文件
    /// （`hex\thex hex…`）。不设环境变量时什么也不做。
    #[test]
    fn dump_scalar_map_when_requested() {
        let Ok(path) = std::env::var("FUSHI_NFKC_DUMP") else {
            return;
        };
        let mut lines = String::new();
        for cp in 0u32..=0x10ffff {
            let Some(c) = char::from_u32(cp) else {
                continue;
            };
            let s = c.to_string();
            let n = nfkc(&s);
            if n != s {
                let mapped: Vec<String> = n.chars().map(|m| format!("{:x}", m as u32)).collect();
                lines.push_str(&format!("{:x}\t{}\n", cp, mapped.join(" ")));
            }
        }
        std::fs::write(path, lines).unwrap();
    }
}
