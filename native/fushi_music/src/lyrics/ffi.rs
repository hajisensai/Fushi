//! 歌词 C ABI（Dart 侧 `packages/fushi_music/lib/src/lyrics_ffi.dart`）。全部粗粒度：一次调用
//! 处理整首；输入输出都是一块字节（时间轴线格式见 [super::wire]）。
//!
//! | 符号 | 作用 |
//! |---|---|
//! | `ffm_lyrics_parser_version() -> u32` | 解析器版本（缓存失效判据） |
//! | `ffm_lyrics_parse(data, len, hint, hint_len, duration_ms, out, out_len) -> i32` | 解析；内容解析不了返回 `BAD_INPUT`（原因在 `ffm_last_error`） |
//! | `ffm_lyrics_embedded(path, path_len, duration_ms, out, out_len) -> i32` | 读文件内嵌歌词（列表） |
//! | `ffm_lyrics_merge(primary, len, secondary, len, lang, lang_len, out, out_len) -> i32` | 翻译按时间配对 |
//! | `ffm_lyrics_export(timeline, len, format, format_len, out, out_len) -> i32` | 导出 `ttml` / `lrc` |
//! | `ffm_lyrics_ass_raw(data, len, out, out_len) -> i32` | ASS 原样渲染准备：`u32 PlayResX · u32 PlayResY · UTF-8 脚本` |
//! | `ffm_lyrics_slice(timeline, len, start_ms, end_ms, out, out_len) -> i32` | 按 `[start, end)` 截取并平移（`end_ms < 0` = 到结尾） |
//!
//! `duration_ms < 0` = 曲长未知。
//!
//! 失败一律只返回状态码、原因写进 `ffm_last_error`（`FfiError::report`），出参不交缓冲区：Dart 侧
//! 全部经 `NativeCalls.callBytes` 调用，绑定里拿不到原始返回码。

use super::embedded::{self, Embedded};
use super::wire::{self, Writer};
use crate::{FfiError, guard, hand_over_bytes, slice_arg, status};

unsafe fn str_arg<'a>(ptr: *const u8, len: usize) -> Result<&'a str, i32> {
    let b = slice_arg(ptr, len).ok_or(status::NULL_ARGUMENT)?;
    std::str::from_utf8(b).map_err(|_| status::INVALID_ARGUMENT)
}

fn duration(d: i64) -> Option<i64> {
    (d > 0).then_some(d)
}

#[no_mangle]
pub extern "C" fn ffm_lyrics_parser_version() -> u32 {
    super::PARSER_VERSION
}

/// # Safety
/// 各指针指向对应长度的可读内存；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_parse(
    data_ptr: *const u8,
    data_len: usize,
    hint_ptr: *const u8,
    hint_len: usize,
    duration_ms: i64,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(data) = slice_arg(data_ptr, data_len) else {
            return status::NULL_ARGUMENT;
        };
        let hint = match str_arg(hint_ptr, hint_len) {
            Ok(h) => h,
            Err(code) => return code,
        };
        match super::parse(data, hint, duration(duration_ms)) {
            Ok(t) => {
                hand_over_bytes(wire::encode(&t), out_ptr, out_len);
                status::OK
            }
            Err(msg) => FfiError::bad_input(msg).report(),
        }
    })
}

/// 内嵌歌词列表：`u32 count | (str key | str format | u32 rawLen | raw | u32 tlLen | timeline)*`。
/// `key` 是来源键（`lyrics` / `unsyncedlyrics` / `sylt`），`raw` 是可回存 DB 的原文（SYLT 导出成
/// 增强 LRC 文本）。读不了文件返回 `BAD_INPUT`（原因在 `ffm_last_error`）。
///
/// # Safety
/// 同 [ffm_lyrics_parse]。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_embedded(
    path_ptr: *const u8,
    path_len: usize,
    duration_ms: i64,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let path = match str_arg(path_ptr, path_len) {
            Ok(p) => p,
            Err(code) => return code,
        };
        let items = match embedded::read(std::path::Path::new(path)) {
            Ok(v) => v,
            Err(msg) => {
                return FfiError::bad_input(format!("embedded lyrics of {path}: {msg}")).report();
            }
        };
        let mut w = Writer::new();
        let mut entries: Vec<(String, super::model::Timeline, Vec<u8>)> = Vec::new();
        for item in items {
            match item {
                Embedded::Text { key, text } => {
                    if let Ok(t) = super::parse(text.as_bytes(), "", duration(duration_ms)) {
                        entries.push((key, t, text.into_bytes()));
                    }
                }
                Embedded::Sylt { language, events } => {
                    let t = embedded::sylt_timeline(&language, &events, duration(duration_ms));
                    let raw = super::export::to_lrc(&t).into_bytes();
                    entries.push(("sylt".to_owned(), t, raw));
                }
            }
        }
        w.u32(entries.len() as u32);
        for (key, t, raw) in entries {
            w.str(&key);
            w.str(&t.meta.format);
            w.u32(raw.len() as u32);
            w.buf.extend_from_slice(&raw);
            let tl = wire::encode(&t);
            w.u32(tl.len() as u32);
            w.buf.extend_from_slice(&tl);
        }
        hand_over_bytes(w.buf, out_ptr, out_len);
        status::OK
    })
}

/// # Safety
/// 同 [ffm_lyrics_parse]。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_merge(
    primary_ptr: *const u8,
    primary_len: usize,
    secondary_ptr: *const u8,
    secondary_len: usize,
    lang_ptr: *const u8,
    lang_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let (Some(p), Some(s)) = (
            slice_arg(primary_ptr, primary_len),
            slice_arg(secondary_ptr, secondary_len),
        ) else {
            return status::NULL_ARGUMENT;
        };
        let lang = match str_arg(lang_ptr, lang_len) {
            Ok(l) => l,
            Err(code) => return code,
        };
        let (Some(p), Some(s)) = (wire::decode(p), wire::decode(s)) else {
            return status::BAD_INPUT;
        };
        hand_over_bytes(
            wire::encode(&super::merge::merge_translation(&p, &s, lang)),
            out_ptr,
            out_len,
        );
        status::OK
    })
}

/// # Safety
/// 同 [ffm_lyrics_parse]。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_export(
    timeline_ptr: *const u8,
    timeline_len: usize,
    format_ptr: *const u8,
    format_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(tb) = slice_arg(timeline_ptr, timeline_len) else {
            return status::NULL_ARGUMENT;
        };
        let format = match str_arg(format_ptr, format_len) {
            Ok(f) => f,
            Err(code) => return code,
        };
        let Some(t) = wire::decode(tb) else {
            return status::BAD_INPUT;
        };
        let out = match format.to_ascii_lowercase().as_str() {
            "ttml" => super::export::to_ttml(&t),
            "lrc" => super::export::to_lrc(&t),
            _ => return status::INVALID_ARGUMENT,
        };
        hand_over_bytes(out.into_bytes(), out_ptr, out_len);
        status::OK
    })
}

/// ASS 原样渲染（设计 §6.3）的准备：任意编码 → UTF-8 脚本 + 画布尺寸。输出
/// `u32 LE PlayResX · u32 LE PlayResY · 余下全部 = UTF-8 脚本`。
///
/// # Safety
/// 同 [ffm_lyrics_parse]。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_ass_raw(
    data_ptr: *const u8,
    data_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(data) = slice_arg(data_ptr, data_len) else {
            return status::NULL_ARGUMENT;
        };
        let raw = super::ass::prepare_raw(data);
        let mut out = Vec::with_capacity(8 + raw.text.len());
        out.extend_from_slice(&raw.play_res_x.to_le_bytes());
        out.extend_from_slice(&raw.play_res_y.to_le_bytes());
        out.extend_from_slice(raw.text.as_bytes());
        hand_over_bytes(out, out_ptr, out_len);
        status::OK
    })
}

/// 时间轴切片（[super::slice::slice]）：CUE 整轨一次转写出的字幕按曲目区间截取、平移成
/// 曲内时间。`end_ms < 0` = 取到结尾。
///
/// # Safety
/// 同 [ffm_lyrics_parse]。
#[no_mangle]
pub unsafe extern "C" fn ffm_lyrics_slice(
    timeline_ptr: *const u8,
    timeline_len: usize,
    start_ms: i64,
    end_ms: i64,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(tb) = slice_arg(timeline_ptr, timeline_len) else {
            return status::NULL_ARGUMENT;
        };
        let Some(t) = wire::decode(tb) else {
            return status::BAD_INPUT;
        };
        let end = (end_ms >= 0).then_some(end_ms);
        hand_over_bytes(
            wire::encode(&super::slice::slice(&t, start_ms, end)),
            out_ptr,
            out_len,
        );
        status::OK
    })
}
