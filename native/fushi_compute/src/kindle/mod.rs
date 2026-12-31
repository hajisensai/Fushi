//! Kindle 电子书（mobi / azw / azw3）→ 解开的 EPUB 目录树，C ABI `ffc_kindle_*`。
//!
//! 导入链路里 Kindle 书不是另一种书，而是 EPUB 的另一种**容器**：这里把它一次转成 EPUB 解压后的
//! 目录（`META-INF/container.xml` + `OEBPS/`），Dart 侧 `EpubParser` 拿到的东西与解开一个 `.epub`
//! 完全一样，章节 / 目录 / 纯图漫画判定 / 就地转漫画 / 同步打包都走同一套。
//!
//! 支持：KF7（老 mobi，[kf7]）、KF8（azw3，[kf8]）、两者合在一个文件里的（取 KF8）；正文不压缩 /
//! PalmDOC / HUFF-CDIC；固定版式漫画、内嵌字体、同文件里的高清图。
//!
//! **不解密**：带 DRM 的（书头加密标志、KFX 的 DRMION 外壳）一律报 [crate::status::KINDLE_ENCRYPTED]。
//! KFX、Topaz、印刷复刻版（PDF 套壳）报 [crate::status::KINDLE_UNSUPPORTED]。
//!
//! 输入不可信：凡是大小不受源文件约束的产物都从同一份 [budget::Budget] 里扣，个数、深度与单段长度另有
//! 上限（各模块的 `MAX_*`），超限报 [crate::status::KINDLE_TOO_LARGE]，结构不对（含区间重叠、乱序）报
//! `BAD_INPUT`；文件名全部由本模块按序号生成，书里的字符串不进路径。
//!
//! 格式依据 MobileRead Wiki 的 MOBI / KF8 说明，用 calibre 生成的样本核对（`testdata/kindle/`）。

mod budget;
mod epub;
mod index;
mod kf7;
mod kf8;
mod pdb;
mod resources;
#[cfg(test)]
mod tests;
mod text;

use std::path::Path;

use fushi_ffi_core::FfiError;

use crate::hash::input;
use crate::{guard, hand_over_bytes, status};
use budget::Budget;
use pdb::Book;
use resources::Resources;

/// [ffc_kindle_unpack] 要写出哪些文件（位或）。
pub mod parts {
    /// `mimetype`、`META-INF/`、OPF、目录、章节、样式表。
    pub const DOCUMENTS: u32 = 1;
    /// 图片与字体。
    pub const MEDIA: u32 = 1 << 1;
    pub const ALL: u32 = DOCUMENTS | MEDIA;
}

/// [unpack] 的统计。
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct UnpackStats {
    pub files: u64,
    pub bytes: u64,
}

/// 把 [path] 转成 EPUB 目录树写进 [dest]。[max_bytes] 按实际写出量封顶，0 = 不限。
pub fn unpack(
    path: &Path,
    dest: &Path,
    what: u32,
    max_bytes: u64,
) -> Result<UnpackStats, FfiError> {
    unpack_within(path, dest, what, max_bytes, &mut Budget::new())
}

fn unpack_within(
    path: &Path,
    dest: &Path,
    what: u32,
    max_bytes: u64,
    budget: &mut Budget,
) -> Result<UnpackStats, FfiError> {
    let mut book = Book::open(path)?;
    let resources = Resources::load(&mut book)?;
    let mut out = epub::Output::new(dest, max_bytes);
    if what & parts::DOCUMENTS != 0 {
        let raw = text::extract(&mut book, budget)?;
        let mut content = if book.header.is_kf8() {
            kf8::convert(&mut book, &raw, &resources, budget)?
        } else {
            kf7::convert(&mut book, &raw, &resources, budget)?
        };
        restore_cover_page(&book, &resources, &mut content);
        epub::write_documents(&mut out, &book.header, &resources, &content, budget)?;
    }
    if what & parts::MEDIA != 0 {
        epub::write_media(&mut out, &mut book.pdb, &resources, budget)?;
    }
    Ok(UnpackStats {
        files: out.files,
        bytes: out.bytes,
    })
}

/// 封面图没有任何一章用到时，补成第一页。
///
/// 纯图的书（漫画）例外：封面图常常是第一页的缩小副本，补进去会多出一页、整本左右错位；只有
/// RESC 里留下的原 spine 项数比章数多（说明封面页确实被转换器去掉了）才补。
fn restore_cover_page(book: &Book, resources: &Resources, content: &mut epub::Content) {
    let Some(cover) = book
        .header
        .exth
        .cover_offset
        .and_then(|n| resources.get(n.checked_add(1)?))
        .filter(|r| r.is_image())
    else {
        return;
    };
    if content
        .chapters
        .iter()
        .any(|c| c.xhtml.contains(&cover.href))
    {
        return;
    }
    let dropped = resources
        .resc
        .as_deref()
        .is_some_and(|r| r.matches("<itemref").count() > content.chapters.len());
    if dropped || content.chapters.iter().any(|c| has_text(&c.xhtml)) {
        content.chapters.insert(0, epub::cover_chapter(&cover.href));
    }
}

/// `<body>` 里除标签外有没有文字。
fn has_text(xhtml: &str) -> bool {
    let body = xhtml.find("<body").map_or(xhtml, |at| &xhtml[at..]);
    let mut inside = false;
    body.split("&nbsp;").flat_map(str::chars).any(|c| match c {
        '<' => {
            inside = true;
            false
        }
        '>' => {
            inside = false;
            false
        }
        _ => !inside && !c.is_whitespace(),
    })
}

/// 只读书头：元数据 OPF 与图片张数，不解正文。
pub fn inspect(path: &Path) -> Result<(String, u32), FfiError> {
    let mut book = Book::open(path)?;
    let resources = Resources::load(&mut book)?;
    Ok((
        epub::metadata_opf(&book.header),
        resources.image_count() as u32,
    ))
}

// ── C ABI ──────────────────────────────────────────────────────────────────────────────

unsafe fn path_arg<'a>(ptr: *const u8, len: usize) -> Result<&'a Path, FfiError> {
    let bytes = input(ptr, len).ok_or_else(|| FfiError::from(status::NULL_ARGUMENT))?;
    let path = std::str::from_utf8(bytes)
        .map_err(|e| FfiError::invalid_argument(format!("path is not UTF-8: {e}")))?;
    if path.is_empty() {
        return Err(FfiError::invalid_argument("path is empty"));
    }
    Ok(Path::new(path))
}

/// 把 Kindle 书转成解开的 EPUB 目录树写进 `dest`（目录按需建）。
///
/// - `what`：[parts] 的位或；分两次调用（先文档、后媒体）写出的文件与一次全写相同，给「先看是不是
///   漫画、再决定要不要写图」用。
/// - `max_total_bytes`：按实际写出量强制的上限，0 = 不限。
/// - 成功时 `out_files` / `out_bytes` 写出文件数与字节数。
///
/// 失败：读写失败 → IO_ERROR；结构坏 → BAD_INPUT；有加密 → KINDLE_ENCRYPTED；KFX / Topaz / 不是
/// Kindle 书 → KINDLE_UNSUPPORTED；超限 → KINDLE_TOO_LARGE。失败时已写出的文件不回滚。
///
/// # Safety
/// 各指针按长度可读；出参可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_kindle_unpack(
    path: *const u8,
    path_len: usize,
    dest: *const u8,
    dest_len: usize,
    what: u32,
    max_total_bytes: u64,
    out_files: *mut u64,
    out_bytes: *mut u64,
) -> i32 {
    guard(|| {
        if out_files.is_null() || out_bytes.is_null() {
            return status::NULL_ARGUMENT;
        }
        if what == 0 || what & !parts::ALL != 0 {
            return status::INVALID_ARGUMENT;
        }
        let result = path_arg(path, path_len)
            .and_then(|p| Ok((p, path_arg(dest, dest_len)?)))
            .and_then(|(p, d)| unpack(p, d, what, max_total_bytes));
        match result {
            Ok(stats) => {
                *out_files = stats.files;
                *out_bytes = stats.bytes;
                status::OK
            }
            Err(e) => e.report(),
        }
    })
}

/// 只读书头：`out_ptr` / `out_len` 是只含 `<metadata>` 的 OPF（UTF-8，[crate::ffc_free_bytes]
/// 释放），`out_images` 是图片张数。失败码同 [ffc_kindle_unpack]，失败时 `*out_ptr` = NULL。
///
/// # Safety
/// `path` 至少 `path_len` 字节可读；出参可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_kindle_inspect(
    path: *const u8,
    path_len: usize,
    out_images: *mut u32,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_images.is_null() || out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_ptr = std::ptr::null_mut();
        *out_len = 0;
        match path_arg(path, path_len).and_then(inspect) {
            Ok((opf, images)) => {
                *out_images = images;
                hand_over_bytes(opf.into_bytes(), out_ptr, out_len);
                status::OK
            }
            Err(e) => e.report(),
        }
    })
}
