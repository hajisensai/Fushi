//! 「一批字节串 + `u32` 偏移表」线格式的唯一实现（crate 内部）。
//!
//! 整批文本类入口（[crate::text::ffc_text_legacy_decode]、
//! [crate::unicode_norm::ffc_text_nfkc_batch]）共用同一套协议，一次跨 FFI 处理一整批：
//!
//! - 输入：`count + 1` 个 `u32` 偏移，第 `i` 项是 `bytes[offsets[i]..offsets[i + 1]]`。偏移不单调或
//!   越界返回 [status::INVALID_ARGUMENT]；`count == 0` 返回 OK 且输出为 NULL。
//! - 输出（Rust 分配，[crate::ffc_free_bytes] 释放），小端：入口自定的前缀、`count + 1` 个 `u32`
//!   UTF-8 偏移、各项 UTF-8 字节（与输入同序）。
//!
//! Dart 侧对应 `packages/fushi_compute/lib/src/text/utf8_batch.dart`（`callByteBatch` /
//! `decodeUtf8Batch`）；改协议两边一起改。

use crate::{guard, hand_over_bytes, status};

/// 批量入口的公共外壳：校验指针、按偏移表切出各项交给 [body]，把它的结果交给调用方。
///
/// [body] 返回 `Ok(Some(输出))` 时交出输出；`Ok(None)` 表示「没有结果」（OK 且输出为 NULL）；
/// `Err(code)` 原样作为状态码返回。panic 收成 [status::PANIC]。
/// 函数体第一句就是 [guard]，指针校验也在里面：guard 进门清本线程旧错误、失败时记下这一次的原因
/// （fushi_ffi_core；守卫 `fushi/test/build/ffi_guard_first_guard_test.dart`）。
///
/// # Safety
/// `count > 0` 时 `offsets` 指向 `count + 1` 个 `u32`、`bytes` 至少 `offsets[count]` 字节可读；
/// `out_ptr` / `out_len` 可写。
pub(crate) unsafe fn run_byte_batch(
    bytes: *const u8,
    offsets: *const u32,
    count: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
    body: impl FnOnce(&[&[u8]]) -> Result<Option<Vec<u8>>, i32>,
) -> i32 {
    guard(|| {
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
        let off = std::slice::from_raw_parts(offsets, count + 1);
        let total = off[count] as usize;
        let all: &[u8] = if total == 0 {
            &[]
        } else if bytes.is_null() {
            return status::NULL_ARGUMENT;
        } else {
            std::slice::from_raw_parts(bytes, total)
        };
        let mut items: Vec<&[u8]> = Vec::with_capacity(count);
        for k in 0..count {
            let (a, b) = (off[k] as usize, off[k + 1] as usize);
            if a > b || b > total {
                return status::INVALID_ARGUMENT;
            }
            items.push(&all[a..b]);
        }
        match body(&items) {
            Ok(Some(out)) => {
                hand_over_bytes(out, out_ptr, out_len);
                status::OK
            }
            Ok(None) => status::OK,
            Err(code) => code,
        }
    })
}

/// 输出打包：[header]、`items.len() + 1` 个小端 `u32` UTF-8 偏移、各项 UTF-8 字节。
pub(crate) fn pack_utf8_batch(header: &[u8], items: &[String]) -> Vec<u8> {
    let utf8_len: usize = items.iter().map(String::len).sum();
    let mut out = Vec::with_capacity(header.len() + 4 * (items.len() + 1) + utf8_len);
    out.extend_from_slice(header);
    let mut cursor = 0u32;
    out.extend_from_slice(&cursor.to_le_bytes());
    for s in items {
        cursor += s.len() as u32;
        out.extend_from_slice(&cursor.to_le_bytes());
    }
    for s in items {
        out.extend_from_slice(s.as_bytes());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_non_monotonic_offsets() {
        let bytes = *b"abc";
        let offsets = [0u32, 2, 1];
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len = 0usize;
        let code = unsafe {
            run_byte_batch(
                bytes.as_ptr(),
                offsets.as_ptr(),
                2,
                &mut out_ptr,
                &mut out_len,
                |_| Ok(Some(vec![1])),
            )
        };
        assert_eq!(code, status::INVALID_ARGUMENT);
        assert!(out_ptr.is_null());
    }

    #[test]
    fn none_result_is_ok_and_null() {
        let bytes = *b"ab";
        let offsets = [0u32, 1, 2];
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len = 0usize;
        let code = unsafe {
            run_byte_batch(
                bytes.as_ptr(),
                offsets.as_ptr(),
                2,
                &mut out_ptr,
                &mut out_len,
                |items| {
                    assert_eq!(items, &[b"a".as_slice(), b"b".as_slice()]);
                    Ok(None)
                },
            )
        };
        assert_eq!(code, status::OK);
        assert!(out_ptr.is_null());
        assert_eq!(out_len, 0);
    }

    #[test]
    fn pack_layout_is_header_offsets_bytes() {
        let out = pack_utf8_batch(
            &[9, 9, 9, 9],
            &["ab".to_string(), String::new(), "é".to_string()],
        );
        let u32_at = |i: usize| u32::from_le_bytes(out[i..i + 4].try_into().unwrap());
        assert_eq!(&out[..4], &[9, 9, 9, 9]);
        assert_eq!((u32_at(4), u32_at(8), u32_at(12), u32_at(16)), (0, 2, 2, 4));
        assert_eq!(&out[20..], "abé".as_bytes());
    }
}
