//! Fushi 音乐胖核心：曲库扫描（目录遍历 + 标签 / 音频属性 + CUE 拆轨 + 内容派生 uid）的
//! C ABI。设计见 `docs/specs/2026-10-23-music-module-design.md` §4.1。
//!
//! ABI 约定（Dart 侧见 `packages/fushi_music`）：
//! - 导出符号一律 `ffm_<域>_<动作>`，`#[no_mangle] pub extern "C"`。
//! - **粗粒度**：一次扫描 = `ffm_scan_open` 建游标 → 反复 `ffm_scan_next` 取批（每批至多
//!   [scan::MAX_BATCH] 条记录，紧凑二进制，见 [wire]）→ `ffm_scan_close`。不逐文件跨 FFI、
//!   不拼 JSON；遍历 / 标签解析 / CUE 都在一次 `next` 调用里完成。
//! - Rust 分配的输出缓冲区用 [ffm_free_bytes] 释放。
//! - 返回 `i32` 状态码：0 = 成功，负数 = 失败（见 [status]）；panic 一律接住转成
//!   [status::PANIC]，不越过 FFI 边界。
//! - **硬依赖、无 Dart 回退**：Dart 侧加载失败抛带原因的 `NativeLibraryUnavailableError`。

// 让 cargo 的新鲜度指纹带上「这是哪个 worktree」：多个 worktree 共用一个 CARGO_TARGET_DIR 时，没有它会把别的
// worktree 编出的产物当成本 worktree 的直接用（假绿 / 假红）。值来自仓库根 .cargo/config.toml 的 [env]，不进产物。
// 每个 native crate 的入口文件都要有这一行（守卫 fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart）。
const _: Option<&str> = option_env!("FUSHI_WORKTREE_ROOT");

use std::panic::{AssertUnwindSafe, catch_unwind};

pub mod ac3;
pub mod cd;
pub mod credit;
pub mod cue;
pub mod dsf;
pub mod fingerprint;
// 本地多字节编码探测（ID3 乱码修复）：与 fushi_compute 的 ZIP 条目名重解共用同一份源码，
// 判据只在那一个文件里写（不链 fushi_compute 的 rlib：那会把它的全部 ffc_* 导出与图像 / AV1
// 解码一起带进本库产物）。
#[path = "../../fushi_compute/src/legacy_text.rs"]
pub mod legacy_text;
pub mod lyrics;
pub mod mp4_chapters;
pub mod playlist;
#[cfg(feature = "plugin")]
pub mod plugin;
pub mod remote;
pub mod scan;
pub mod tag_write;
pub mod tags;
pub mod uid;
pub mod wire;

/// C ABI 版本。Dart 侧加载时比对，不一致抛带原因的加载异常。
/// 批次二进制格式（[wire::BATCH_FORMAT_VERSION]）变化也必须升这里。
///
/// 4：状态码并进全库同一套（fushi_ffi_core）：本库专属码挪进 `-200..=-299` 号段，设备读失败改用公共的
/// `IO_ERROR`（-5）；歌词解析 / 内嵌读取失败不再把错误文字交进出参，原因改走 `ffm_last_error`。
///
/// 5：批次格式 4（播放列表记录带列表文件字节数）。
pub const ABI_VERSION: i32 = 5;

/// 各导出函数共用的返回码：公共段全库同一套（fushi_ffi_core），本库专属码在 `-200..=-299` 号段
/// （`fushi_ffi_core::ranges::MUSIC`）。设备读失败（光驱打不开 / 没有盘 / 不是音频 CD）= 公共的 `IO_ERROR`。
pub mod status {
    fushi_ffi_core::crate_status! {
        range: MUSIC;
        /// 扫描根不存在或不是目录。
        NOT_FOUND = -200 => "not_found";
        /// 写文件失败（只读 / 被占用 / 格式不支持写标签）。
        WRITE_FAILED = -201 => "write_failed";
        /// 本平台不支持（移动端读物理光驱）。
        UNSUPPORTED = -202 => "unsupported";
    }
}

#[allow(unused_imports)]
pub(crate) use fushi_ffi_core::{FfiError, guard, hand_over_bytes, slice_arg};

fushi_ffi_core::ffi_exports! {
    abi_version: ffm_abi_version = ABI_VERSION;
    free_bytes: ffm_free_bytes;
    free_string: ffm_free_string;
    last_error: ffm_last_error;
    kinds: status::kind_of;
}

/// 扫描解析修订号（[scan::PARSER_REVISION]）。调用方按来源记下上次全量解析时的值，变了就
/// 不传已知文件清单、整源重新解析，让解析改动落到已入库的曲目上。
#[no_mangle]
pub extern "C" fn ffm_scan_parser_revision() -> i32 {
    scan::PARSER_REVISION
}

/// 打开一个扫描游标：`root` 是 UTF-8 绝对路径——目录（来源扫描）或单个音频文件（单文件
/// 导入，见 `scan::Scanner::open`）。成功时写 `out_handle`（不透明指针，用 [ffm_scan_close]
/// 释放）。根不存在返回 [status::NOT_FOUND]。
///
/// # Safety
/// `root_ptr` 指向 `root_len` 字节；`out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_scan_open(
    root_ptr: *const u8,
    root_len: usize,
    recursive: u8,
    out_handle: *mut *mut scan::Scanner,
) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(bytes) = slice_arg(root_ptr, root_len) else {
            return status::NULL_ARGUMENT;
        };
        let Ok(root) = std::str::from_utf8(bytes) else {
            return status::INVALID_ARGUMENT;
        };
        match scan::Scanner::open(root, recursive != 0) {
            Some(scanner) => {
                *out_handle = Box::into_raw(Box::new(scanner));
                status::OK
            }
            None => status::NOT_FOUND,
        }
    })
}

/// 告诉游标「这些文件库里已有、且（修改时刻, 大小）没变就别再解析」：缓冲区格式见
/// [wire::parse_known_files]。没变的文件只回一条 `unchanged` 记录（只带路径）。
/// 必须在第一次 [ffm_scan_next] 之前调用。
///
/// # Safety
/// `handle` 来自 [ffm_scan_open] 且未关闭；`ptr` 指向 `len` 字节。
#[no_mangle]
pub unsafe extern "C" fn ffm_scan_set_known(
    handle: *mut scan::Scanner,
    ptr: *const u8,
    len: usize,
) -> i32 {
    guard(|| {
        if handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(bytes) = slice_arg(ptr, len) else {
            return status::NULL_ARGUMENT;
        };
        match wire::parse_known_files(bytes) {
            Some(known) => {
                (*handle).set_known(known);
                status::OK
            }
            None => status::BAD_INPUT,
        }
    })
}

/// 取下一批记录（至多 `max_records`，0 或超过上限按 [scan::MAX_BATCH]）。批次二进制格式见
/// [wire]；批头的 `done` 标志为 1 表示扫描结束（该批仍可能带记录）。
///
/// # Safety
/// `handle` 来自 [ffm_scan_open] 且未关闭；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_scan_next(
    handle: *mut scan::Scanner,
    max_records: u32,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let bytes = (*handle).next_batch(max_records as usize);
        hand_over_bytes(bytes, out_ptr, out_len);
        status::OK
    })
}

/// 关闭扫描游标。
///
/// # Safety
/// `handle` 来自 [ffm_scan_open]，只能关一次。
#[no_mangle]
pub unsafe extern "C" fn ffm_scan_close(handle: *mut scan::Scanner) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(Box::from_raw(handle))));
    }
}

/// 打开一个**远程**扫描游标（SFTP / WebDAV / AList 来源，见 [remote]）：`listing` 是 Dart 列好的
/// 文件清单 + `.cue` 原始字节（[remote::parse_listing]）。成功时写 `out_handle`（用
/// [ffm_remote_scan_close] 释放）；清单格式不对返回 [status::BAD_INPUT]。
///
/// # Safety
/// `listing_ptr` 指向 `listing_len` 字节；`out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_remote_scan_open(
    listing_ptr: *const u8,
    listing_len: usize,
    out_handle: *mut *mut remote::RemoteScanner,
) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(bytes) = slice_arg(listing_ptr, listing_len) else {
            return status::NULL_ARGUMENT;
        };
        match remote::parse_listing(bytes) {
            Some(listing) => {
                *out_handle = Box::into_raw(Box::new(remote::RemoteScanner::new(&listing)));
                status::OK
            }
            None => status::BAD_INPUT,
        }
    })
}

/// 远程游标的已知文件清单（格式同 [ffm_scan_set_known]）。必须在第一次 step 之前调用。
///
/// # Safety
/// `handle` 来自 [ffm_remote_scan_open] 且未关闭；`ptr` 指向 `len` 字节。
#[no_mangle]
pub unsafe extern "C" fn ffm_remote_scan_set_known(
    handle: *mut remote::RemoteScanner,
    ptr: *const u8,
    len: usize,
) -> i32 {
    guard(|| {
        if handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(bytes) = slice_arg(ptr, len) else {
            return status::NULL_ARGUMENT;
        };
        match wire::parse_known_files(bytes) {
            Some(known) => {
                (*handle).set_known(known);
                status::OK
            }
            None => status::BAD_INPUT,
        }
    })
}

/// 推进远程游标：交回 NEED（当前文件缺哪些字节区间）或一批记录，线格式见
/// [remote::encode_step]。批次的 `done` 为 1 表示扫描结束。
///
/// # Safety
/// `handle` 来自 [ffm_remote_scan_open] 且未关闭；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_remote_scan_step(
    handle: *mut remote::RemoteScanner,
    max_records: u32,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let step = (*handle).step(max_records as usize);
        hand_over_bytes(remote::encode_step(&step), out_ptr, out_len);
        status::OK
    })
}

/// 喂当前 NEED 文件 `[offset, offset+len)` 的字节。没有进行中的文件返回
/// [status::INVALID_ARGUMENT]。
///
/// # Safety
/// `handle` 来自 [ffm_remote_scan_open] 且未关闭；`ptr` 指向 `len` 字节。
#[no_mangle]
pub unsafe extern "C" fn ffm_remote_scan_feed(
    handle: *mut remote::RemoteScanner,
    offset: i64,
    ptr: *const u8,
    len: usize,
) -> i32 {
    guard(|| {
        if handle.is_null() || offset < 0 {
            return status::INVALID_ARGUMENT;
        }
        let Some(bytes) = slice_arg(ptr, len) else {
            return status::NULL_ARGUMENT;
        };
        if (*handle).feed(offset as u64, bytes) {
            status::OK
        } else {
            status::INVALID_ARGUMENT
        }
    })
}

/// 关闭远程游标。
///
/// # Safety
/// `handle` 来自 [ffm_remote_scan_open]，只能关一次。
#[no_mangle]
pub unsafe extern "C" fn ffm_remote_scan_close(handle: *mut remote::RemoteScanner) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(Box::from_raw(handle))));
    }
}

/// 解析一份播放列表文件（`.m3u` / `.m3u8`）的原始字节（[playlist::parse]）。`base` 是列表
/// 文件所在目录（UTF-8，相对条目按它拼）；空串 = 没有目录（远程来源 / 只看名字），相对
/// 条目原样交回。输出：`opt_str name | u32 count | str entry*count`（[playlist::write_parsed]）。
///
/// # Safety
/// `bytes_ptr` 指向 `bytes_len` 字节、`base_ptr` 指向 `base_len` 字节；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_playlist_parse(
    bytes_ptr: *const u8,
    bytes_len: usize,
    base_ptr: *const u8,
    base_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let (Some(bytes), Some(base)) = (
            slice_arg(bytes_ptr, bytes_len),
            slice_arg(base_ptr, base_len),
        ) else {
            return status::NULL_ARGUMENT;
        };
        let Ok(base) = std::str::from_utf8(base) else {
            return status::INVALID_ARGUMENT;
        };
        let base_dir = (!base.is_empty()).then(|| std::path::Path::new(base));
        let parsed = playlist::parse(bytes, base_dir);
        let mut w = wire::Writer::new();
        playlist::write_parsed(&mut w, &parsed);
        hand_over_bytes(w.into_bytes(), out_ptr, out_len);
        status::OK
    })
}

/// 取一个音频文件的内嵌封面（第一张 front cover，没有则第一张图）。没有封面时
/// `out_len = 0`、返回 OK；文件读不了返回 [status::BAD_INPUT]。
///
/// # Safety
/// `path_ptr` 指向 `path_len` 字节；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_tags_embedded_cover(
    path_ptr: *const u8,
    path_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let Some(bytes) = slice_arg(path_ptr, path_len) else {
            return status::NULL_ARGUMENT;
        };
        let Ok(path) = std::str::from_utf8(bytes) else {
            return status::INVALID_ARGUMENT;
        };
        match tags::embedded_cover(std::path::Path::new(path)) {
            Ok(Some(cover)) => {
                hand_over_bytes(cover, out_ptr, out_len);
                status::OK
            }
            Ok(None) => {
                *out_ptr = std::ptr::null_mut();
                *out_len = 0;
                status::OK
            }
            Err(e) => FfiError::bad_input(format!("embedded cover of {path}: {e}")).report(),
        }
    })
}

fn utf8_path_arg<'a>(ptr: *const u8, len: usize) -> Result<&'a str, i32> {
    let Some(bytes) = (unsafe { slice_arg(ptr, len) }) else {
        return Err(status::NULL_ARGUMENT);
    };
    std::str::from_utf8(bytes).map_err(|_| status::INVALID_ARGUMENT)
}

/// 读出文件主标签里「写回」白名单字段（[tag_write::FIELDS]），线格式见 [tag_write]。
/// 文件读不了返回 [status::BAD_INPUT]。
///
/// # Safety
/// `path_ptr` 指向 `path_len` 字节；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_tags_read_fields(
    path_ptr: *const u8,
    path_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let path = match utf8_path_arg(path_ptr, path_len) {
            Ok(p) => p,
            Err(code) => return code,
        };
        match tag_write::read_fields(std::path::Path::new(path)) {
            Ok(pairs) => {
                hand_over_bytes(tag_write::encode_kv(&pairs), out_ptr, out_len);
                status::OK
            }
            Err(e) => FfiError::bad_input(format!("read tags of {path}: {e:?}")).report(),
        }
    })
}

/// 把一组白名单字段写进文件主标签（值为空串 = 删除）。线格式坏 / 键不认识 / 数字字段
/// 非法 → [status::INVALID_ARGUMENT]（文件不动）；文件读不了 → [status::BAD_INPUT]；
/// 写盘失败 → [status::WRITE_FAILED]。
///
/// # Safety
/// `path_ptr` 指向 `path_len` 字节；`kv_ptr` 指向 `kv_len` 字节。
#[no_mangle]
pub unsafe extern "C" fn ffm_tags_write_fields(
    path_ptr: *const u8,
    path_len: usize,
    kv_ptr: *const u8,
    kv_len: usize,
) -> i32 {
    guard(|| {
        let path = match utf8_path_arg(path_ptr, path_len) {
            Ok(p) => p,
            Err(code) => return code,
        };
        let Some(kv) = slice_arg(kv_ptr, kv_len) else {
            return status::NULL_ARGUMENT;
        };
        let Some(pairs) = tag_write::parse_kv(kv) else {
            return status::INVALID_ARGUMENT;
        };
        match tag_write::write_fields(std::path::Path::new(path), &pairs) {
            Ok(()) => status::OK,
            Err(tag_write::TagWriteError::BadInput(m)) => FfiError::invalid_argument(m).report(),
            Err(tag_write::TagWriteError::Unreadable(m)) => {
                FfiError::bad_input(format!("read tags of {path}: {m}")).report()
            }
            Err(tag_write::TagWriteError::WriteFailed(m)) => {
                FfiError::new(status::WRITE_FAILED, format!("write tags of {path}: {m}")).report()
            }
        }
    })
}

/// 音频 CD：MMC READ TOC 格式 0 / 格式 5 的原始响应 → 盘信息（[cd::encode_info] 线格式）。
/// 纯计算（Disc ID、CD-TEXT 解析），不碰设备；`cdtext` 可为空。TOC 不合法返回
/// [status::BAD_INPUT]。
///
/// # Safety
/// `toc_ptr` 指向 `toc_len` 字节，`text_ptr` 为空（`text_len == 0`）或指向 `text_len` 字节；
/// `out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_cd_info_from_raw(
    toc_ptr: *const u8,
    toc_len: usize,
    text_ptr: *const u8,
    text_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let (Some(toc), Some(text)) = (slice_arg(toc_ptr, toc_len), slice_arg(text_ptr, text_len))
        else {
            return status::NULL_ARGUMENT;
        };
        match cd::info_from_raw(toc, text) {
            Some(info) => {
                hand_over_bytes(cd::encode_info(&info), out_ptr, out_len);
                status::OK
            }
            None => status::BAD_INPUT,
        }
    })
}

/// 音频 CD：读物理光驱（`device` = Windows 盘符 `E:` / Linux `/dev/srN` / macOS `/dev/rdiskN`）的
/// TOC 与 CD-TEXT，一次返回盘信息（Disc ID 已算好）。打不开 / 没有盘 / 不是音频 CD 返回
/// [status::IO_ERROR]，移动端返回 [status::UNSUPPORTED]。可能阻塞数百毫秒（光驱转起来），
/// 调用方放后台 isolate。
///
/// # Safety
/// `device_ptr` 指向 `device_len` 字节；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_cd_read(
    device_ptr: *const u8,
    device_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        let device = match utf8_path_arg(device_ptr, device_len) {
            Ok(d) => d,
            Err(code) => return code,
        };
        let (toc, text) = match cd::device::read(device) {
            Ok(raw) => raw,
            Err(cd::DeviceError::Unsupported) => return status::UNSUPPORTED,
            Err(cd::DeviceError::Io(m)) => {
                return FfiError::io(&format!("read {device}"), m).report();
            }
        };
        match cd::info_from_raw(&toc, &text) {
            Some(info) => {
                hand_over_bytes(cd::encode_info(&info), out_ptr, out_len);
                status::OK
            }
            // 读到了 TOC 但不像音频盘（全是数据轨 / 地址不单调）。
            None => FfiError::io(&format!("read {device}"), "not an audio CD").report(),
        }
    })
}

/// 本机光驱列表（[cd::encode_drives] 线格式）。移动端为空表。
///
/// # Safety
/// `out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffm_cd_list_drives(out_ptr: *mut *mut u8, out_len: *mut usize) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        hand_over_bytes(
            cd::encode_drives(&cd::device::list_drives()),
            out_ptr,
            out_len,
        );
        status::OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guard_turns_panic_into_status() {
        assert_eq!(guard(|| panic!("boom")), status::PANIC);
        assert_eq!(guard(|| status::OK), status::OK);
    }
}
