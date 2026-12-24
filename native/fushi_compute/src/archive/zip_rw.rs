//! ZIP 随机单条目读取与流式写入（C ABI `ffc_archive_zip_*`）。
//!
//! 补齐 [super] 既有整包探测 / 整包解包之外的两类能力：
//! - **随机读（[ZipReaderHandle]）**：打开磁盘文件或内存字节，读完整条目清单（含 `legacy_text`
//!   文件名解码与大小 / CRC-32 / 标志），按索引把单个条目解进内存或流式解到磁盘文件（常量缓冲、
//!   按实际解出量强制上限、自动验 CRC-32、支持取消标志与进度）。
//! - **流式写（[ZipWriterHandle]）**：流式写出磁盘 ZIP 或内存 ZIP，支持直接流式拷贝磁盘文件
//!   （零整文件入内存、零临时压缩文件、原生 `zlib-rs` deflate + 硬件 CRC-32、超 4 GiB 自动切
//!   ZIP64、按扩展名自动跳过已压缩格式）、写内存字节与写目录条目。

use std::ffi::c_void;
use std::fs::{self, File};
use std::io::{self, BufWriter, Cursor, Read, Write};
use std::panic::AssertUnwindSafe;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::time::UNIX_EPOCH;

use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, DateTime, ZipArchive, ZipWriter};

use crate::hash::{cancel_flag, input};
use crate::{guard, hand_over_bytes, status};
use fushi_ffi_core::FfiError;

use super::{COPY_CHUNK, utf8_arg, zip_entry_names, zip_open_status};

/// 条目元数据标志位（与 Dart 侧 `fushi_compute_zip.dart` 同值）。
pub mod entry_flags {
    pub const IS_FILE: u32 = 1 << 0;
    pub const IS_SYMLINK: u32 = 1 << 1;
    pub const IS_ENCRYPTED: u32 = 1 << 2;
    pub const IS_DIR: u32 = 1 << 3;
}

/// 写入压缩方式参数（与 Dart 侧 `FfcZipCompression` 同值）。
pub mod write_method {
    pub const STORED: u32 = 0;
    pub const DEFLATED: u32 = 8;
    /// 按扩展名与大小自动选：空内容或已是压缩格式走 STORED，其余走 DEFLATED。
    pub const AUTO: u32 = 255;
}

/// 已是压缩格式的扩展名（小写带点）：`AUTO` 下直接 STORE，不再重复 deflate。
const ALREADY_COMPRESSED_EXTS: &[&str] = &[
    ".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", ".heic", ".jxl", ".mp3", ".m4a", ".m4b",
    ".aac", ".ogg", ".oga", ".opus", ".flac", ".mp4", ".m4v", ".mkv", ".webm", ".zip", ".gz",
    ".7z", ".rar", ".xz", ".bz2", ".zst", ".cbz", ".epub", ".woff", ".woff2",
];

/// 单条目元数据的打包字节数：`u64 size + u64 compressed_size + u32 crc32 + u32 flags`。
const ENTRY_META_STRIDE: usize = 24;

/// 读入内存时的预分配上限（防恶意条目声明数 GB 导致 `Vec::with_capacity` OOM）。
const READ_PREALLOC_CAP: usize = 1024 * 1024;

/// ZIP64 阈值：条目达到 4 GiB - 1 时开启 `large_file(true)`。
const ZIP64_THRESHOLD: u64 = 0xFFFF_FFFF;

enum ZipSource {
    File(ZipArchive<File>),
    Memory(ZipArchive<Cursor<Vec<u8>>>),
}

struct ZipReaderHandle {
    source: ZipSource,
}

impl ZipReaderHandle {
    fn open_file(path: &Path) -> Result<Self, FfiError> {
        let file = File::open(path).map_err(|e| FfiError::io("open zip", e))?;
        let archive = ZipArchive::new(file).map_err(zip_open_status)?;
        Ok(Self {
            source: ZipSource::File(archive),
        })
    }

    fn open_bytes(bytes: Vec<u8>) -> Result<Self, FfiError> {
        let archive = ZipArchive::new(Cursor::new(bytes)).map_err(zip_open_status)?;
        Ok(Self {
            source: ZipSource::Memory(archive),
        })
    }

    fn entries(&self) -> Result<(Vec<String>, Vec<u8>), FfiError> {
        match &self.source {
            ZipSource::File(archive) => pack_entries(archive),
            ZipSource::Memory(archive) => pack_entries(archive),
        }
    }

    fn read_entry(&mut self, index: usize, max_bytes: u64) -> Result<Vec<u8>, FfiError> {
        match &mut self.source {
            ZipSource::File(archive) => read_entry_from(archive, index, max_bytes),
            ZipSource::Memory(archive) => read_entry_from(archive, index, max_bytes),
        }
    }

    fn extract_entry(
        &mut self,
        index: usize,
        dest: &Path,
        max_bytes: u64,
        cancel: Option<&AtomicU32>,
        progress: Option<&[AtomicU64; 2]>,
    ) -> Result<u64, FfiError> {
        match &mut self.source {
            ZipSource::File(archive) => {
                extract_entry_from(archive, index, dest, max_bytes, cancel, progress)
            }
            ZipSource::Memory(archive) => {
                extract_entry_from(archive, index, dest, max_bytes, cancel, progress)
            }
        }
    }
}

fn method_code(m: CompressionMethod) -> u32 {
    match m {
        CompressionMethod::Stored => 0,
        CompressionMethod::Deflated => 8,
        CompressionMethod::Deflate64 => 9,
        CompressionMethod::Bzip2 => 12,
        CompressionMethod::Lzma => 14,
        CompressionMethod::Xz => 95,
        CompressionMethod::Ppmd => 98,
        _ => 0xFFFF,
    }
}

fn pack_entries<R: Read + io::Seek>(
    archive: &ZipArchive<R>,
) -> Result<(Vec<String>, Vec<u8>), FfiError> {
    let names = zip_entry_names(archive)?;
    let mut meta = Vec::with_capacity(names.len() * ENTRY_META_STRIDE);
    for i in 0..names.len() {
        let entry = archive
            .by_index_data(i)
            .map_err(|e| FfiError::bad_input(format!("zip entry meta: {e}")))?;
        let mut flags = 0u32;
        if entry.is_file() {
            flags |= entry_flags::IS_FILE;
        }
        if entry.is_symlink() {
            flags |= entry_flags::IS_SYMLINK;
        }
        if entry.encrypted() {
            flags |= entry_flags::IS_ENCRYPTED;
        }
        if entry.is_dir() {
            flags |= entry_flags::IS_DIR;
        }
        flags |= (method_code(entry.compression()) & 0xFFFF) << 8;
        meta.extend_from_slice(&entry.size().to_le_bytes());
        meta.extend_from_slice(&entry.compressed_size().to_le_bytes());
        meta.extend_from_slice(&entry.crc32().to_le_bytes());
        meta.extend_from_slice(&flags.to_le_bytes());
    }
    Ok((names, meta))
}

fn read_entry_from<R: Read + io::Seek>(
    archive: &mut ZipArchive<R>,
    index: usize,
    max_bytes: u64,
) -> Result<Vec<u8>, FfiError> {
    if index >= archive.len() {
        return Err(FfiError::invalid_argument(format!(
            "zip entry index {index} out of range (len {})",
            archive.len()
        )));
    }
    {
        let meta = archive
            .by_index_data(index)
            .map_err(|e| FfiError::bad_input(format!("zip entry: {e}")))?;
        if meta.encrypted() {
            return Err(status::ARCHIVE_PASSWORD_REQUIRED.into());
        }
        if max_bytes > 0 && meta.size() > max_bytes {
            return Err(status::ARCHIVE_TOO_LARGE.into());
        }
    }
    let mut reader = archive.by_index(index).map_err(zip_open_status)?;
    let cap = (reader.size() as usize).min(READ_PREALLOC_CAP);
    let mut out = Vec::with_capacity(cap);
    let mut chunk = vec![0u8; COPY_CHUNK];
    loop {
        let n = match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(FfiError::bad_input(format!("read zip entry: {e}"))),
        };
        let next = (out.len() as u64).saturating_add(n as u64);
        if max_bytes > 0 && next > max_bytes {
            return Err(status::ARCHIVE_TOO_LARGE.into());
        }
        out.extend_from_slice(&chunk[..n]);
    }
    Ok(out)
}

fn extract_entry_from<R: Read + io::Seek>(
    archive: &mut ZipArchive<R>,
    index: usize,
    dest: &Path,
    max_bytes: u64,
    cancel: Option<&AtomicU32>,
    progress: Option<&[AtomicU64; 2]>,
) -> Result<u64, FfiError> {
    if index >= archive.len() {
        return Err(FfiError::invalid_argument(format!(
            "zip entry index {index} out of range (len {})",
            archive.len()
        )));
    }
    if cancel.is_some_and(|c| c.load(Ordering::Acquire) != 0) {
        return Err(status::CANCELLED.into());
    }
    {
        let meta = archive
            .by_index_data(index)
            .map_err(|e| FfiError::bad_input(format!("zip entry: {e}")))?;
        if meta.encrypted() {
            return Err(status::ARCHIVE_PASSWORD_REQUIRED.into());
        }
        if max_bytes > 0 && meta.size() > max_bytes {
            return Err(status::ARCHIVE_TOO_LARGE.into());
        }
    }
    let mut reader = archive.by_index(index).map_err(zip_open_status)?;
    if let Some(parent) = dest.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| FfiError::io("create entry parent", e))?;
        }
    }
    let mut out = File::create(dest).map_err(|e| FfiError::io("create entry file", e))?;
    let mut buf = vec![0u8; COPY_CHUNK];
    let mut written = 0u64;
    let res: Result<u64, FfiError> = (|| {
        loop {
            if cancel.is_some_and(|c| c.load(Ordering::Acquire) != 0) {
                return Err(status::CANCELLED.into());
            }
            let n = match reader.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(FfiError::bad_input(format!("read zip entry: {e}"))),
            };
            let next = written.saturating_add(n as u64);
            if max_bytes > 0 && next > max_bytes {
                return Err(status::ARCHIVE_TOO_LARGE.into());
            }
            out.write_all(&buf[..n])
                .map_err(|e| FfiError::io("write zip entry", e))?;
            written = next;
            if let Some([_files, bytes]) = progress {
                bytes.fetch_add(n as u64, Ordering::Relaxed);
            }
        }
        if let Some([files, _bytes]) = progress {
            files.fetch_add(1, Ordering::Relaxed);
        }
        Ok(written)
    })();
    if res.is_err() {
        drop(out);
        let _ = fs::remove_file(dest);
    }
    res
}

// ── Streaming ZIP Writer ───────────────────────────────────────────────────────────────

enum ZipTarget {
    File(ZipWriter<BufWriter<File>>),
    Memory(ZipWriter<Cursor<Vec<u8>>>),
    Finished,
}

struct ZipWriterHandle {
    target: ZipTarget,
    /// 磁盘写入器还没成功封口的目标文件；[finish_file](Self::finish_file) 成功后清空。
    unfinished_path: Option<PathBuf>,
}

/// 没有成功封口就释放（取消、写失败、调用方中途抛错）时删掉目标文件：`ZipWriter` 自己的 `Drop`
/// 会补写中央目录，留下的是一个能打开、但条目不全的包。
impl Drop for ZipWriterHandle {
    fn drop(&mut self) {
        // 先放掉写入器、关上文件，再删（Windows 上打开着的文件删不掉）。
        self.target = ZipTarget::Finished;
        if let Some(path) = self.unfinished_path.take() {
            let _ = fs::remove_file(path);
        }
    }
}

fn is_already_compressed_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    ALREADY_COMPRESSED_EXTS
        .iter()
        .any(|ext| lower.ends_with(ext))
}

fn resolve_method(method: u32, name: &str, size: u64) -> Result<CompressionMethod, FfiError> {
    match method {
        write_method::STORED => Ok(CompressionMethod::Stored),
        write_method::DEFLATED => Ok(CompressionMethod::Deflated),
        write_method::AUTO => {
            if size == 0 || is_already_compressed_name(name) {
                Ok(CompressionMethod::Stored)
            } else {
                Ok(CompressionMethod::Deflated)
            }
        }
        other => Err(FfiError::invalid_argument(format!(
            "unsupported zip write method: {other}"
        ))),
    }
}

/// Howard Hinnant civil-from-days：把 Unix 秒转为 ZIP DOS 日期时间（UTC，钳到 1980–2107）。
fn zip_datetime_from_unix(secs: i64) -> Option<DateTime> {
    if secs <= 0 {
        return None;
    }
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400) as u32;
    let hour = (rem / 3600) as u8;
    let minute = ((rem % 3600) / 60) as u8;
    let second = (rem % 60) as u8;
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let mut y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u8;
    let m = (if mp < 10 { mp + 3 } else { mp - 9 }) as u8;
    if m <= 2 {
        y += 1;
    }
    if !(1980..=2107).contains(&y) {
        return None;
    }
    DateTime::from_date_and_time(y as u16, m, d, hour, minute, second).ok()
}

fn build_options(
    method: CompressionMethod,
    level: i32,
    unix_mode: u32,
    mtime_secs: i64,
    size: u64,
) -> Result<SimpleFileOptions, FfiError> {
    if level < -1 || level > 9 {
        return Err(FfiError::invalid_argument(format!(
            "invalid deflate level: {level}"
        )));
    }
    let mut opts = SimpleFileOptions::default().compression_method(method);
    if method == CompressionMethod::Deflated && level >= 0 {
        opts = opts.compression_level(Some(level as i64));
    }
    if unix_mode != 0 {
        opts = opts.unix_permissions(unix_mode);
    }
    if let Some(dt) = zip_datetime_from_unix(mtime_secs) {
        opts = opts.last_modified_time(dt);
    }
    if size >= ZIP64_THRESHOLD {
        opts = opts.large_file(true);
    }
    Ok(opts)
}

fn write_bytes_to<W: Write + io::Seek>(
    writer: &mut ZipWriter<W>,
    name: &str,
    data: &[u8],
    method: u32,
    level: i32,
    unix_mode: u32,
    mtime_secs: i64,
) -> Result<(), FfiError> {
    let resolved = resolve_method(method, name, data.len() as u64)?;
    let opts = build_options(resolved, level, unix_mode, mtime_secs, data.len() as u64)?;
    writer
        .start_file(name, opts)
        .map_err(|e| FfiError::io("zip start_file", io::Error::other(e)))?;
    let written = writer
        .write_all(data)
        .map_err(|e| FfiError::io("zip write_bytes", e));
    keep_or_abort_entry(writer, written)
}

/// 条目内容写到一半失败 / 取消时把这个条目从包里撤掉：不撤的话它会带着截断的内容和一份
/// 「正确」的 CRC 进中央目录，读方分不出来。撤不掉（底层写坏了）时仍报原来的错。
fn keep_or_abort_entry<W: Write + io::Seek, T>(
    writer: &mut ZipWriter<W>,
    written: Result<T, FfiError>,
) -> Result<T, FfiError> {
    if written.is_err() {
        let _ = writer.abort_file();
    }
    written
}

fn write_file_to<W: Write + io::Seek>(
    writer: &mut ZipWriter<W>,
    name: &str,
    src_path: &Path,
    method: u32,
    level: i32,
    unix_mode: u32,
    mtime_secs: i64,
    cancel: Option<&AtomicU32>,
    progress: Option<&[AtomicU64; 2]>,
) -> Result<u64, FfiError> {
    if cancel.is_some_and(|c| c.load(Ordering::Acquire) != 0) {
        return Err(status::CANCELLED.into());
    }
    let mut file = File::open(src_path).map_err(|e| FfiError::io("open zip input file", e))?;
    let meta = file
        .metadata()
        .map_err(|e| FfiError::io("stat zip input file", e))?;
    let size = meta.len();
    let effective_mtime = if mtime_secs != 0 {
        mtime_secs
    } else {
        meta.modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0)
    };
    #[cfg(unix)]
    let effective_mode = if unix_mode != 0 {
        unix_mode
    } else {
        use std::os::unix::fs::PermissionsExt;
        meta.permissions().mode()
    };
    #[cfg(not(unix))]
    let effective_mode = unix_mode;

    let resolved = resolve_method(method, name, size)?;
    let opts = build_options(resolved, level, effective_mode, effective_mtime, size)?;
    writer
        .start_file(name, opts)
        .map_err(|e| FfiError::io("zip start_file", io::Error::other(e)))?;

    let copied = copy_into_entry(writer, &mut file, cancel, progress);
    keep_or_abort_entry(writer, copied)
}

/// 把 [file] 余下的内容流式写进当前条目，返回读入字节数。
fn copy_into_entry<W: Write + io::Seek, R: Read>(
    writer: &mut ZipWriter<W>,
    file: &mut R,
    cancel: Option<&AtomicU32>,
    progress: Option<&[AtomicU64; 2]>,
) -> Result<u64, FfiError> {
    let mut buf = vec![0u8; COPY_CHUNK];
    let mut written = 0u64;
    loop {
        if cancel.is_some_and(|c| c.load(Ordering::Acquire) != 0) {
            return Err(status::CANCELLED.into());
        }
        let n = match file.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(FfiError::io("read zip input file", e)),
        };
        writer
            .write_all(&buf[..n])
            .map_err(|e| FfiError::io("write zip entry", e))?;
        written = written.saturating_add(n as u64);
        if let Some([_files, bytes]) = progress {
            bytes.fetch_add(n as u64, Ordering::Relaxed);
        }
    }
    if let Some([files, _bytes]) = progress {
        files.fetch_add(1, Ordering::Relaxed);
    }
    Ok(written)
}

fn write_dir_to<W: Write + io::Seek>(
    writer: &mut ZipWriter<W>,
    name: &str,
    unix_mode: u32,
    mtime_secs: i64,
) -> Result<(), FfiError> {
    let opts = build_options(CompressionMethod::Stored, -1, unix_mode, mtime_secs, 0)?;
    writer
        .add_directory(name, opts)
        .map_err(|e| FfiError::io("zip add_directory", io::Error::other(e)))
}

impl ZipWriterHandle {
    fn create_file(path: &Path) -> Result<Self, FfiError> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                fs::create_dir_all(parent).map_err(|e| FfiError::io("create zip parent", e))?;
            }
        }
        let file = File::create(path).map_err(|e| FfiError::io("create zip file", e))?;
        let writer = ZipWriter::new(BufWriter::with_capacity(COPY_CHUNK, file));
        Ok(Self {
            target: ZipTarget::File(writer),
            unfinished_path: Some(path.to_path_buf()),
        })
    }

    fn create_mem() -> Self {
        Self {
            target: ZipTarget::Memory(ZipWriter::new(Cursor::new(Vec::new()))),
            unfinished_path: None,
        }
    }

    fn add_bytes(
        &mut self,
        name: &str,
        data: &[u8],
        method: u32,
        level: i32,
        unix_mode: u32,
        mtime_secs: i64,
    ) -> Result<(), FfiError> {
        match &mut self.target {
            ZipTarget::File(w) => {
                write_bytes_to(w, name, data, method, level, unix_mode, mtime_secs)
            }
            ZipTarget::Memory(w) => {
                write_bytes_to(w, name, data, method, level, unix_mode, mtime_secs)
            }
            ZipTarget::Finished => Err(FfiError::invalid_argument("zip writer already finished")),
        }
    }

    fn add_file(
        &mut self,
        name: &str,
        src_path: &Path,
        method: u32,
        level: i32,
        unix_mode: u32,
        mtime_secs: i64,
        cancel: Option<&AtomicU32>,
        progress: Option<&[AtomicU64; 2]>,
    ) -> Result<u64, FfiError> {
        match &mut self.target {
            ZipTarget::File(w) => write_file_to(
                w, name, src_path, method, level, unix_mode, mtime_secs, cancel, progress,
            ),
            ZipTarget::Memory(w) => write_file_to(
                w, name, src_path, method, level, unix_mode, mtime_secs, cancel, progress,
            ),
            ZipTarget::Finished => Err(FfiError::invalid_argument("zip writer already finished")),
        }
    }

    fn add_dir(&mut self, name: &str, unix_mode: u32, mtime_secs: i64) -> Result<(), FfiError> {
        match &mut self.target {
            ZipTarget::File(w) => write_dir_to(w, name, unix_mode, mtime_secs),
            ZipTarget::Memory(w) => write_dir_to(w, name, unix_mode, mtime_secs),
            ZipTarget::Finished => Err(FfiError::invalid_argument("zip writer already finished")),
        }
    }

    fn finish_file(&mut self) -> Result<(), FfiError> {
        let prev = std::mem::replace(&mut self.target, ZipTarget::Finished);
        match prev {
            ZipTarget::File(w) => {
                let mut buf = w
                    .finish()
                    .map_err(|e| FfiError::io("finish zip", io::Error::other(e)))?;
                buf.flush().map_err(|e| FfiError::io("flush zip", e))?;
                self.unfinished_path = None;
                Ok(())
            }
            ZipTarget::Memory(_) => Err(FfiError::invalid_argument(
                "memory zip writer requires finish_mem",
            )),
            ZipTarget::Finished => Err(FfiError::invalid_argument("zip writer already finished")),
        }
    }

    fn finish_mem(&mut self) -> Result<Vec<u8>, FfiError> {
        let prev = std::mem::replace(&mut self.target, ZipTarget::Finished);
        match prev {
            ZipTarget::Memory(w) => {
                let cursor = w
                    .finish()
                    .map_err(|e| FfiError::io("finish zip", io::Error::other(e)))?;
                Ok(cursor.into_inner())
            }
            ZipTarget::File(_) => Err(FfiError::invalid_argument(
                "file zip writer requires finish",
            )),
            ZipTarget::Finished => Err(FfiError::invalid_argument("zip writer already finished")),
        }
    }
}

// ── C ABI ──────────────────────────────────────────────────────────────────────────────

/// 打开磁盘 ZIP 文件以按条目随机读取；返回句柄由 [ffc_archive_zip_close] 释放。
///
/// # Safety
/// `path` 按 `path_len` 可读；`out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_open_file(
    path: *const u8,
    path_len: usize,
    out_handle: *mut *mut c_void,
) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_handle = std::ptr::null_mut();
        let path = match utf8_arg(path, path_len) {
            Ok(p) if !p.is_empty() => p,
            Ok(_) => return status::INVALID_ARGUMENT,
            Err(s) => return s.report(),
        };
        match ZipReaderHandle::open_file(Path::new(path)) {
            Ok(h) => {
                *out_handle = Box::into_raw(Box::new(h)) as *mut c_void;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 打开内存字节中的 ZIP 以按条目随机读取（Rust 侧拷走一份持有）；返回句柄由
/// [ffc_archive_zip_close] 释放。
///
/// # Safety
/// `data` 按 `data_len` 可读；`out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_open_bytes(
    data: *const u8,
    data_len: usize,
    out_handle: *mut *mut c_void,
) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_handle = std::ptr::null_mut();
        let Some(bytes) = input(data, data_len) else {
            return status::NULL_ARGUMENT;
        };
        match ZipReaderHandle::open_bytes(bytes.to_vec()) {
            Ok(h) => {
                *out_handle = Box::into_raw(Box::new(h)) as *mut c_void;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 释放 [ffc_archive_zip_open_file] / [ffc_archive_zip_open_bytes] 交出的句柄（空指针无操作）。
///
/// # Safety
/// `handle` 为空，或由本模块创建且尚未释放。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_close(handle: *mut c_void) {
    if handle.is_null() {
        return;
    }
    let _ = std::panic::catch_unwind(AssertUnwindSafe(|| {
        drop(Box::from_raw(handle as *mut ZipReaderHandle));
    }));
}

/// 列出已打开 ZIP 的全部条目名（含目录；`utf8_batch` 格式）与元数据（每条 24 字节小端）。
/// 两块缓冲区均由 [crate::ffc_free_bytes] 释放。
///
/// # Safety
/// `handle` 有效且非并发使用；四个出参可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_entries(
    handle: *mut c_void,
    out_names_ptr: *mut *mut u8,
    out_names_len: *mut usize,
    out_meta_ptr: *mut *mut u8,
    out_meta_len: *mut usize,
) -> i32 {
    guard(|| {
        if handle.is_null()
            || out_names_ptr.is_null()
            || out_names_len.is_null()
            || out_meta_ptr.is_null()
            || out_meta_len.is_null()
        {
            return status::NULL_ARGUMENT;
        }
        *out_names_ptr = std::ptr::null_mut();
        *out_names_len = 0;
        *out_meta_ptr = std::ptr::null_mut();
        *out_meta_len = 0;
        let reader = &*(handle as *const ZipReaderHandle);
        match reader.entries() {
            Ok((names, meta)) => {
                let header = (names.len() as u32).to_le_bytes();
                let packed_names = crate::byte_batch::pack_utf8_batch(&header, &names);
                hand_over_bytes(packed_names, out_names_ptr, out_names_len);
                hand_over_bytes(meta, out_meta_ptr, out_meta_len);
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 按索引把单个条目解进内存（自动验 CRC-32，`max_bytes > 0` 时按实际解压量封顶）。
/// 输出由 [crate::ffc_free_bytes] 释放。
///
/// # Safety
/// `handle` 有效且非并发使用；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_read_entry(
    handle: *mut c_void,
    index: usize,
    max_bytes: u64,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_ptr = std::ptr::null_mut();
        *out_len = 0;
        let reader = &mut *(handle as *mut ZipReaderHandle);
        match reader.read_entry(index, max_bytes) {
            Ok(bytes) => {
                hand_over_bytes(bytes, out_ptr, out_len);
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 按索引把单个条目流式解到磁盘文件 `dest`（256 KiB 常量缓冲、自动验 CRC-32、按实际量封顶、
/// 支持取消与进度）；失败时自动删除半成品文件。
///
/// # Safety
/// `handle` 有效且非并发使用；`dest` 按 `dest_len` 可读；`cancel` / `progress` 可空或对齐有效；
/// `out_written` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_extract_entry(
    handle: *mut c_void,
    index: usize,
    dest: *const u8,
    dest_len: usize,
    max_bytes: u64,
    cancel: *const u32,
    progress: *mut u64,
    out_written: *mut u64,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_written.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_written = 0;
        let dest = match utf8_arg(dest, dest_len) {
            Ok(p) if !p.is_empty() => p,
            Ok(_) => return status::INVALID_ARGUMENT,
            Err(s) => return s.report(),
        };
        let reader = &mut *(handle as *mut ZipReaderHandle);
        let prog = (!progress.is_null()).then(|| &*(progress as *const [AtomicU64; 2]));
        match reader.extract_entry(index, Path::new(dest), max_bytes, cancel_flag(cancel), prog) {
            Ok(written) => {
                *out_written = written;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 新建磁盘流式 ZIP 写入器；返回句柄由 [ffc_archive_zip_writer_close] 释放。
///
/// # Safety
/// `path` 按 `path_len` 可读；`out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_create_file(
    path: *const u8,
    path_len: usize,
    out_handle: *mut *mut c_void,
) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_handle = std::ptr::null_mut();
        let path = match utf8_arg(path, path_len) {
            Ok(p) if !p.is_empty() => p,
            Ok(_) => return status::INVALID_ARGUMENT,
            Err(s) => return s.report(),
        };
        match ZipWriterHandle::create_file(Path::new(path)) {
            Ok(h) => {
                *out_handle = Box::into_raw(Box::new(h)) as *mut c_void;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 新建内存 ZIP 写入器；返回句柄由 [ffc_archive_zip_writer_close] 释放。
///
/// # Safety
/// `out_handle` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_create_mem(out_handle: *mut *mut c_void) -> i32 {
    guard(|| {
        if out_handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let h = ZipWriterHandle::create_mem();
        *out_handle = Box::into_raw(Box::new(h)) as *mut c_void;
        status::OK
    })
}

/// 向 ZIP 写入一段内存字节条目。
///
/// # Safety
/// `handle` 有效且非并发使用；`name` / `data` 按各自长度可读。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_add_bytes(
    handle: *mut c_void,
    name: *const u8,
    name_len: usize,
    data: *const u8,
    data_len: usize,
    method: u32,
    level: i32,
    unix_mode: u32,
    mtime_secs: i64,
) -> i32 {
    guard(|| {
        if handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let name = match utf8_arg(name, name_len) {
            Ok(s) if !s.is_empty() => s,
            Ok(_) => return status::INVALID_ARGUMENT,
            Err(s) => return s.report(),
        };
        let Some(bytes) = input(data, data_len) else {
            return status::NULL_ARGUMENT;
        };
        let writer = &mut *(handle as *mut ZipWriterHandle);
        match writer.add_bytes(name, bytes, method, level, unix_mode, mtime_secs) {
            Ok(()) => status::OK,
            Err(s) => s.report(),
        }
    })
}

/// 向 ZIP 流式写入一个磁盘文件（256 KiB 常量缓冲，不整文件入内存、不建临时文件）。
/// `unix_mode == 0` / `mtime_secs == 0` 时自动读取源文件元数据。
///
/// # Safety
/// `handle` 有效且非并发使用；`name` / `src_path` 按长度可读；`cancel` / `progress` 可空或对齐有效；
/// `out_written` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_add_file(
    handle: *mut c_void,
    name: *const u8,
    name_len: usize,
    src_path: *const u8,
    src_path_len: usize,
    method: u32,
    level: i32,
    unix_mode: u32,
    mtime_secs: i64,
    cancel: *const u32,
    progress: *mut u64,
    out_written: *mut u64,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_written.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_written = 0;
        let (name, src_path) = match (utf8_arg(name, name_len), utf8_arg(src_path, src_path_len)) {
            (Ok(n), Ok(p)) if !n.is_empty() && !p.is_empty() => (n, p),
            (Ok(_), Ok(_)) => return status::INVALID_ARGUMENT,
            (Err(s), _) | (_, Err(s)) => return s.report(),
        };
        let writer = &mut *(handle as *mut ZipWriterHandle);
        let prog = (!progress.is_null()).then(|| &*(progress as *const [AtomicU64; 2]));
        match writer.add_file(
            name,
            Path::new(src_path),
            method,
            level,
            unix_mode,
            mtime_secs,
            cancel_flag(cancel),
            prog,
        ) {
            Ok(written) => {
                *out_written = written;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 向 ZIP 写入一个目录条目。
///
/// # Safety
/// `handle` 有效且非并发使用；`name` 按 `name_len` 可读。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_add_dir(
    handle: *mut c_void,
    name: *const u8,
    name_len: usize,
    unix_mode: u32,
    mtime_secs: i64,
) -> i32 {
    guard(|| {
        if handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let name = match utf8_arg(name, name_len) {
            Ok(s) if !s.is_empty() => s,
            Ok(_) => return status::INVALID_ARGUMENT,
            Err(s) => return s.report(),
        };
        let writer = &mut *(handle as *mut ZipWriterHandle);
        match writer.add_dir(name, unix_mode, mtime_secs) {
            Ok(()) => status::OK,
            Err(s) => s.report(),
        }
    })
}

/// 封口并刷盘磁盘 ZIP 写入器（写出中央目录）。之后仍需调 [ffc_archive_zip_writer_close] 释放句柄。
///
/// # Safety
/// `handle` 有效且非并发使用。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_finish(handle: *mut c_void) -> i32 {
    guard(|| {
        if handle.is_null() {
            return status::NULL_ARGUMENT;
        }
        let writer = &mut *(handle as *mut ZipWriterHandle);
        match writer.finish_file() {
            Ok(()) => status::OK,
            Err(s) => s.report(),
        }
    })
}

/// 封口内存 ZIP 写入器并交出完整 ZIP 字节（由 [crate::ffc_free_bytes] 释放）。
///
/// # Safety
/// `handle` 有效且非并发使用；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_finish_mem(
    handle: *mut c_void,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if handle.is_null() || out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_ptr = std::ptr::null_mut();
        *out_len = 0;
        let writer = &mut *(handle as *mut ZipWriterHandle);
        match writer.finish_mem() {
            Ok(bytes) => {
                hand_over_bytes(bytes, out_ptr, out_len);
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 释放 ZIP 写入器句柄（空指针无操作；磁盘写入器没有成功封口时一并删掉目标文件）。
///
/// # Safety
/// `handle` 为空，或由本模块创建且尚未释放。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_zip_writer_close(handle: *mut c_void) {
    if handle.is_null() {
        return;
    }
    let _ = std::panic::catch_unwind(AssertUnwindSafe(|| {
        drop(Box::from_raw(handle as *mut ZipWriterHandle));
    }));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use std::sync::atomic::AtomicU64;

    static NEXT_ID: AtomicU64 = AtomicU64::new(1);

    fn temp_dir(tag: &str) -> PathBuf {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let dir =
            std::env::temp_dir().join(format!("fushi_zip_rw_{tag}_{}_{id}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn memory_writer_and_reader_roundtrip_auto_and_dir() {
        let mut w = ZipWriterHandle::create_mem();
        w.add_dir("sub/", 0o755, 1_700_000_000).unwrap();
        w.add_bytes(
            "sub/hello.txt",
            b"hello world hello world",
            write_method::AUTO,
            6,
            0o644,
            1_700_000_000,
        )
        .unwrap();
        w.add_bytes(
            "sub/pic.jpg",
            b"\xff\xd8\xff\xe0jpeg",
            write_method::AUTO,
            -1,
            0,
            0,
        )
        .unwrap();
        w.add_bytes("empty.bin", b"", write_method::AUTO, -1, 0, 0)
            .unwrap();
        let zip_bytes = w.finish_mem().unwrap();

        let mut r = ZipReaderHandle::open_bytes(zip_bytes).unwrap();
        let (names, meta) = r.entries().unwrap();
        assert_eq!(
            names,
            vec!["sub/", "sub/hello.txt", "sub/pic.jpg", "empty.bin"]
        );
        assert_eq!(meta.len(), 4 * ENTRY_META_STRIDE);

        let flags_of =
            |i: usize| u32::from_le_bytes(meta[i * 24 + 20..i * 24 + 24].try_into().unwrap());
        assert_ne!(flags_of(0) & entry_flags::IS_DIR, 0);
        assert_eq!((flags_of(1) >> 8) & 0xFFFF, 8); // Deflated
        assert_eq!((flags_of(2) >> 8) & 0xFFFF, 0); // Stored (already compressed .jpg)
        assert_eq!((flags_of(3) >> 8) & 0xFFFF, 0); // Stored (empty)

        assert_eq!(r.read_entry(1, 0).unwrap(), b"hello world hello world");
        assert_eq!(r.read_entry(2, 0).unwrap(), b"\xff\xd8\xff\xe0jpeg");
        assert_eq!(r.read_entry(3, 0).unwrap(), b"");
    }

    #[test]
    fn file_writer_streams_files_and_reader_extracts_with_limits_and_cancel() {
        let dir = temp_dir("stream");
        let src = dir.join("big.txt");
        let payload: Vec<u8> = (0..600_000).map(|i| b'A' + (i % 26) as u8).collect();
        fs::write(&src, &payload).unwrap();

        let zip_path = dir.join("out.zip");
        let write_prog = [AtomicU64::new(0), AtomicU64::new(0)];
        let mut w = ZipWriterHandle::create_file(&zip_path).unwrap();
        let wrote = w
            .add_file(
                "nested/big.txt",
                &src,
                write_method::DEFLATED,
                1,
                0,
                0,
                None,
                Some(&write_prog),
            )
            .unwrap();
        assert_eq!(wrote, payload.len() as u64);
        assert_eq!(write_prog[0].load(Ordering::Relaxed), 1);
        assert_eq!(write_prog[1].load(Ordering::Relaxed), payload.len() as u64);
        w.finish_file().unwrap();

        let mut r = ZipReaderHandle::open_file(&zip_path).unwrap();
        // max_bytes 低于实际大小 → ARCHIVE_TOO_LARGE
        let err = r.read_entry(0, 1024).unwrap_err();
        assert_eq!(err.status, status::ARCHIVE_TOO_LARGE);

        // 取消标志已置位 → CANCELLED 且不留半成品
        let cancel = AtomicU32::new(1);
        let cancelled_dest = dir.join("cancelled.txt");
        let err = r
            .extract_entry(0, &cancelled_dest, 0, Some(&cancel), None)
            .unwrap_err();
        assert_eq!(err.status, status::CANCELLED);
        assert!(!cancelled_dest.exists());

        // 正常流式解出 + 进度统计
        let extract_prog = [AtomicU64::new(0), AtomicU64::new(0)];
        let dest = dir.join("extracted/big.txt");
        let extracted = r
            .extract_entry(0, &dest, 0, None, Some(&extract_prog))
            .unwrap();
        assert_eq!(extracted, payload.len() as u64);
        assert_eq!(extract_prog[0].load(Ordering::Relaxed), 1);
        assert_eq!(
            extract_prog[1].load(Ordering::Relaxed),
            payload.len() as u64
        );
        assert_eq!(fs::read(&dest).unwrap(), payload);
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn unfinished_file_writer_leaves_no_archive_behind() {
        let dir = temp_dir("unfinished");
        let zip_path = dir.join("out.zip");
        let mut w = ZipWriterHandle::create_file(&zip_path).unwrap();
        w.add_bytes("a.txt", b"payload", write_method::STORED, -1, 0, 0)
            .unwrap();
        assert!(zip_path.exists());
        drop(w);
        assert!(!zip_path.exists());
        fs::remove_dir_all(&dir).ok();
    }

    /// 读到一半被取消：该条目整个撤掉，之前与之后写入的条目完好。
    #[test]
    fn entry_cancelled_midway_is_dropped_from_the_archive() {
        /// 吐出第一块之后把取消标志置位的读取端。
        struct CancelAfterFirstRead<'a> {
            left: usize,
            cancel: &'a AtomicU32,
        }
        impl Read for CancelAfterFirstRead<'_> {
            fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
                let n = buf.len().min(self.left);
                // 不可压缩的内容：确保已有字节落进底层写入器。
                for (i, b) in buf[..n].iter_mut().enumerate() {
                    *b = (i.wrapping_mul(2_654_435_761) >> 13) as u8;
                }
                self.left -= n;
                self.cancel.store(1, Ordering::Release);
                Ok(n)
            }
        }

        for method in [CompressionMethod::Stored, CompressionMethod::Deflated] {
            let mut w = ZipWriter::new(Cursor::new(Vec::new()));
            write_bytes_to(
                &mut w,
                "before.txt",
                b"before",
                write_method::STORED,
                -1,
                0,
                0,
            )
            .unwrap();
            w.start_file("big.bin", build_options(method, -1, 0, 0, 0).unwrap())
                .unwrap();
            let cancel = AtomicU32::new(0);
            let mut src = CancelAfterFirstRead {
                left: COPY_CHUNK * 4,
                cancel: &cancel,
            };
            let copied = copy_into_entry(&mut w, &mut src, Some(&cancel), None);
            let err = keep_or_abort_entry(&mut w, copied).unwrap_err();
            assert_eq!(err.status, status::CANCELLED);
            write_bytes_to(
                &mut w,
                "after.txt",
                b"after",
                write_method::DEFLATED,
                -1,
                0,
                0,
            )
            .unwrap();
            let bytes = w.finish().unwrap().into_inner();

            let mut r = ZipReaderHandle::open_bytes(bytes).unwrap();
            assert_eq!(r.entries().unwrap().0, vec!["before.txt", "after.txt"]);
            assert_eq!(r.read_entry(0, 0).unwrap(), b"before");
            assert_eq!(r.read_entry(1, 0).unwrap(), b"after");
        }
    }

    #[test]
    fn corrupt_crc_is_rejected_and_partial_output_removed() {
        let dir = temp_dir("crc");
        let mut w = ZipWriterHandle::create_mem();
        w.add_bytes(
            "a.txt",
            b"checksum test payload",
            write_method::STORED,
            -1,
            0,
            0,
        )
        .unwrap();
        let mut bytes = w.finish_mem().unwrap();
        // 破坏负载中的一个字节（位于首个 local header 之后）
        let pos = bytes.windows(8).position(|w| w == b"checksum").unwrap();
        bytes[pos] ^= 0xFF;

        let mut r = ZipReaderHandle::open_bytes(bytes).unwrap();
        assert_eq!(r.read_entry(0, 0).unwrap_err().status, status::BAD_INPUT);
        let dest = dir.join("a.txt");
        assert_eq!(
            r.extract_entry(0, &dest, 0, None, None).unwrap_err().status,
            status::BAD_INPUT
        );
        assert!(!dest.exists());
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn zip_datetime_converts_known_epoch() {
        let dt = zip_datetime_from_unix(1_700_000_000).unwrap(); // 2023-11-14 22:13:20 UTC
        assert_eq!((dt.year(), dt.month(), dt.day()), (2023, 11, 14));
        assert_eq!((dt.hour(), dt.minute(), dt.second()), (22, 13, 20));
    }
}
