//! 归档探测与解包（zip / 7z / rar，含密码），C ABI `ffc_archive_*`。
//!
//! 导入链路（书 / 漫画 / 有声书 / 游戏 / 发现页下载）唯一的解包实现，五端同一份：Dart 侧
//! `packages/fushi_engine` 的 `ArchiveUnpacker` 先 [ffc_archive_probe] 定性（格式、是否加密、
//! 归档指纹），再 [ffc_archive_extract] 解进它自己建的暂存目录；失败时由 Dart 删掉暂存目录，
//! 所以这里不回滚已写出的文件。RAR / CBR（1.3–7.x）见子模块 [rar]（纯 Rust 的 `rars`，
//! 不含 UnRAR 源码）。
//!
//! 加密：
//! - zip：传统 ZipCrypto 与 WinZip AES-128/192/256（`zip` crate）。ZipCrypto 的口令校验字节
//!   只有 1/256 的区分度，错口令漏过去的那 1/256 在条目读完时由 CRC 判出，同样报
//!   [status::ARCHIVE_WRONG_PASSWORD]。
//! - 7z：AES-256 + SHA-256，含「加密文件名」（`-mhe=on`，不给口令连条目表都读不出）。
//! - rar：RAR 5 / 7 的 AES-256、RAR 3 / 4 的 AES-128、更老的专有流密码，含「加密文件名」。
//!
//! 分卷：7-Zip「分卷」是把整个归档按字节切成 `name.7z.001`、`.002`…（zip 同理），这里把
//! 第一卷及其后连续编号的各卷拼成一个连续的 `Read + Seek` 流（[VolumeReader]）再照常探测 /
//! 解包，指纹也按拼接后的流算。只认第一卷（`.001`）：给的是后续卷、或拼出来的流比条目表声明
//! 的短（缺卷），报 [status::ARCHIVE_MISSING_VOLUME]。RAR 另有自己的分卷格式
//! （`name.part1.rar`、`name.rar` + `name.r00`…），同样只认第一卷，见 [rar]。
//!
//! 安全：条目路径一律相对、不含 `..` / 盘符 / 绝对路径 / `:`（NTFS 备用流）/ NUL，否则整包
//! 报 [status::ARCHIVE_UNSAFE_ENTRY]（下载物与用户拖进来的包都是不可信输入）；符号链接条目
//! 缺省跳过不写；解出总字节数与文件数按调用方给的上限**按实际写出量**强制（声明大小可以谎报）。
//!
//! 软件包（[extract_flags]）：本机语音引擎这类「钉版 + sha256 校验过」的发行包是要拿来运行的，
//! 包里的 Unix 可执行位与符号链接（`libfoo.so -> libfoo.so.1`）丢了就起不来。调用方按包的来源
//! 逐次打开 [extract_flags::UNIX_MODE] / [extract_flags::SYMLINKS]，导入链路一律不开。还原只在
//! Unix 上生效（Windows 的包里没有这两样）；zip 与 7z 支持，RAR 不支持（没有这种发行包）。
//!
//! 进度：调用方可给一块 `[u64; 2]`（已写出文件数、字节数），解包过程中原子地更新，另一个线程 /
//! isolate 随时读，不需要回调跨边界。

use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};

use sha2::{Digest, Sha256};

use crate::hash::{cancel_flag, input};
use crate::{guard, status};
use fushi_ffi_core::FfiError;

mod rar;
pub mod zip_rw;

/// [ffc_archive_probe] 报的容器格式。
pub mod format {
    /// 不认识（不是 zip / 7z / rar）。
    pub const UNKNOWN: i32 = 0;
    pub const ZIP: i32 = 1;
    pub const SEVEN_Z: i32 = 2;
    /// RAR（1.3–7.x）。
    pub const RAR: i32 = 3;
}

/// [ffc_archive_probe] 报的加密情况。
pub mod encryption {
    pub const NONE: i32 = 0;
    /// 条目内容加密（条目表可读）。
    pub const ENTRIES: i32 = 1;
    /// 条目表本身加密（7z `-mhe=on` / rar `-hp`）：不给口令什么都读不出，条目数 / 大小报 0。
    pub const HEADERS: i32 = 2;
}

/// [ffc_archive_extract] 的 `flags` 位。
pub mod extract_flags {
    /// 还原条目的 Unix 权限位（只取 rwx 九位，属主恒可读写）。
    pub const UNIX_MODE: u32 = 1;
    /// 还原符号链接：目标必须是相对路径且按字面不越出解包根；已建成链接的路径之下不再写任何条目。
    pub const SYMLINKS: u32 = 1 << 1;
    pub const ALL: u32 = UNIX_MODE | SYMLINKS;
}

/// 符号链接目标（条目内容）的长度上限：Linux 的 `PATH_MAX`。
const LINK_TARGET_MAX: usize = 4096;

/// 指纹取样：文件头尾各这么多字节。
const FINGERPRINT_SAMPLE: u64 = 1 << 20;

/// 解包时的拷贝块大小。
const COPY_CHUNK: usize = 256 * 1024;

/// 7z 解码器（条目表缓冲、LZMA 字典、PPMd 模型）的内存上限，KiB。`sevenz-rust2` 缺省不设
/// 上限：PPMd 模型按头里声明的大小一次分配，不可信的包声明几 GB 会让分配失败直接 abort
/// 整个进程（`catch_unwind` 兜不住）。2 GiB 盖得住 7-Zip 最大的 1536 MiB 字典；超了报
/// [status::ARCHIVE_TOO_LARGE]。RAR 的上限与它同值（[rar]）。
const SEVEN_Z_MEMORY_LIMIT_KB: usize = 2 * 1024 * 1024;

const ZIP_MAGICS: [&[u8]; 3] = [b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08"];
const SEVEN_Z_MAGIC: &[u8] = b"7z\xBC\xAF\x27\x1C";
const RAR_MAGIC: &[u8] = b"Rar!\x1A\x07";

/// 探测结果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArchiveInfo {
    pub format: i32,
    pub encryption: i32,
    /// 文件条目数（不含目录）。
    pub entry_count: u64,
    /// 条目表声明的解出总字节数（只作预检，可谎报）。
    pub unpacked_size: u64,
    /// 归档指纹：`SHA-256("fushi-archive-fp-v1" ‖ 文件长度 u64 LE ‖ 头 1 MiB ‖ 尾 1 MiB)`。
    /// 记住的口令按它找；整文件哈希对几 GB 的包太慢，头尾 + 长度对「同一个包」足够稳定。
    pub fingerprint: [u8; 32],
}

/// 解包选项。
pub struct ExtractOptions<'a> {
    /// 口令（UTF-8）；`None` = 不给口令。
    pub password: Option<&'a str>,
    /// 只解这些扩展名（小写、带点）；空 = 全解。
    pub include_extensions: Vec<String>,
    /// 解出总字节数上限（0 = 不限）。
    pub max_total_bytes: u64,
    /// 解出文件数上限（0 = 不限）。
    pub max_entries: u64,
    pub cancel: Option<&'a AtomicU32>,
    /// 还原 Unix 权限位（[extract_flags::UNIX_MODE]）。
    pub restore_unix_mode: bool,
    /// 还原符号链接（[extract_flags::SYMLINKS]）。
    pub restore_symlinks: bool,
    /// 进度出口：`[已写出文件数, 已写出字节数]`，写出过程中更新。
    pub progress: Option<&'a [AtomicU64; 2]>,
}

/// 解包统计。
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct ExtractStats {
    pub files: u64,
    pub bytes: u64,
}

/// 归档指纹（见 [ArchiveInfo::fingerprint]）；分卷按拼接后的流算。
pub fn fingerprint(path: &Path) -> Result<[u8; 32], FfiError> {
    let mut source = open_source(path)?;
    fingerprint_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))
}

fn fingerprint_of<R: Read + Seek>(file: &mut R) -> io::Result<[u8; 32]> {
    let len = file.seek(SeekFrom::End(0))?;
    let mut hasher = Sha256::new();
    hasher.update(b"fushi-archive-fp-v1");
    hasher.update(len.to_le_bytes());
    let head = len.min(FINGERPRINT_SAMPLE);
    feed_range(file, 0, head, &mut hasher)?;
    if len > head {
        let tail_start = len.saturating_sub(FINGERPRINT_SAMPLE).max(head);
        feed_range(file, tail_start, len - tail_start, &mut hasher)?;
    }
    Ok(hasher.finalize().into())
}

fn feed_range<R: Read + Seek>(
    file: &mut R,
    start: u64,
    len: u64,
    hasher: &mut Sha256,
) -> io::Result<()> {
    file.seek(SeekFrom::Start(start))?;
    let mut limited = file.take(len);
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let n = limited.read(&mut buf)?;
        if n == 0 {
            return Ok(());
        }
        hasher.update(&buf[..n]);
    }
}

/// 按魔数定格式；都不是时再试一次 zip 中央目录（自解压 exe 等前面带东西的 zip）。
pub fn sniff_format(path: &Path) -> Result<i32, FfiError> {
    let mut source = open_source(path)?;
    sniff_format_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))
}

fn sniff_format_of(file: &mut VolumeReader) -> io::Result<i32> {
    let mut head = [0u8; 8];
    file.seek(SeekFrom::Start(0))?;
    let mut filled = 0;
    while filled < head.len() {
        let n = file.read(&mut head[filled..])?;
        if n == 0 {
            break;
        }
        filled += n;
    }
    let head = &head[..filled];
    if head.starts_with(SEVEN_Z_MAGIC) {
        return Ok(format::SEVEN_Z);
    }
    if head.starts_with(RAR_MAGIC) {
        return Ok(format::RAR);
    }
    if ZIP_MAGICS.iter().any(|m| head.starts_with(m)) {
        return Ok(format::ZIP);
    }
    file.seek(SeekFrom::Start(0))?;
    Ok(if zip::ZipArchive::new(&mut *file).is_ok() {
        format::ZIP
    } else {
        format::UNKNOWN
    })
}

/// 探测：格式、加密情况、条目数、声明大小、指纹。读不了文件 → `Err(IO_ERROR)`；格式认出来
/// 但条目表坏 → `Err(BAD_INPUT)`。
pub fn probe(path: &Path) -> Result<ArchiveInfo, FfiError> {
    let mut source = open_source(path)?;
    let fp = fingerprint_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))?;
    let fmt = sniff_format_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))?;
    source.check_complete(fmt)?;
    let mut info = ArchiveInfo {
        format: fmt,
        encryption: encryption::NONE,
        entry_count: 0,
        unpacked_size: 0,
        fingerprint: fp,
    };
    match fmt {
        format::ZIP => {
            let archive = source.open_zip()?;
            for i in 0..archive.len() {
                let entry = archive
                    .by_index_data(i)
                    .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?;
                if entry.encrypted() {
                    info.encryption = encryption::ENTRIES;
                }
                if entry.is_file() {
                    info.entry_count += 1;
                    info.unpacked_size = info.unpacked_size.saturating_add(entry.size());
                }
            }
        }
        format::SEVEN_Z => match open_7z_archive(path)? {
            Ok(archive) => {
                for (i, entry) in archive.files.iter().enumerate() {
                    if archive.is_file_encrypted(i) {
                        info.encryption = encryption::ENTRIES;
                    }
                    if !entry.is_directory && !entry.is_anti_item {
                        info.entry_count += 1;
                        info.unpacked_size = info.unpacked_size.saturating_add(entry.size);
                    }
                }
            }
            Err(sevenz_rust2::Error::PasswordRequired) => info.encryption = encryption::HEADERS,
            Err(e @ sevenz_rust2::Error::MaxMemLimited { .. }) => {
                return Err(sevenz_status(e, false));
            }
            Err(e) => return Err(FfiError::bad_input(format!("7z: {e}"))),
        },
        format::RAR => rar::probe(path, source.volumes, &mut info)?,
        _ => {}
    }
    Ok(info)
}

/// 只列文件条目的名字（包内相对路径，不含目录），不解包：给「按内容定性」的入口用（这个包
/// 装的是一批书还是一卷漫画）。条目表加密 → `Err(ARCHIVE_PASSWORD_REQUIRED)`（定性阶段不
/// 向用户要口令）；不认识的格式 → `Err(ARCHIVE_UNSUPPORTED)`。
pub fn entry_names(path: &Path) -> Result<Vec<String>, FfiError> {
    let mut source = open_source(path)?;
    let fmt = sniff_format_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))?;
    source.check_complete(fmt)?;
    match fmt {
        format::ZIP => {
            let archive = source.open_zip()?;
            let mut names = zip_entry_names(&archive)?;
            let mut index = 0;
            let mut failed = None;
            names.retain(|_| {
                let is_file = match archive.by_index_data(index) {
                    Ok(entry) => entry.is_file(),
                    Err(e) => {
                        failed.get_or_insert(e);
                        false
                    }
                };
                index += 1;
                is_file
            });
            match failed {
                Some(e) => Err(FfiError::bad_input(format!("archive: {e}"))),
                None => Ok(names),
            }
        }
        format::SEVEN_Z => match open_7z_archive(path)? {
            Ok(archive) => Ok(archive
                .files
                .iter()
                .filter(|entry| !entry.is_directory && !entry.is_anti_item)
                .map(|entry| entry.name.clone())
                .collect()),
            Err(e) => Err(sevenz_status(e, false)),
        },
        format::RAR => rar::entry_names(path, source.volumes),
        _ => Err(status::ARCHIVE_UNSUPPORTED.into()),
    }
}

/// 解包到 `dest`（不存在会建）。失败返回状态码（[status]），已写出的文件
/// 留给调用方清理。
pub fn extract(
    path: &Path,
    dest: &Path,
    opts: &ExtractOptions<'_>,
) -> Result<ExtractStats, FfiError> {
    fs::create_dir_all(dest).map_err(|e| FfiError::io("read archive", e))?;
    let mut source = open_source(path)?;
    let fmt = sniff_format_of(&mut source.reader).map_err(|e| FfiError::io("read archive", e))?;
    source.check_complete(fmt)?;
    let mut sink = Sink::new(dest, opts);
    match fmt {
        format::ZIP => extract_zip(source, opts.password, &mut sink)?,
        format::SEVEN_Z => extract_7z(path, opts.password, &mut sink)?,
        format::RAR => rar::extract(path, source.volumes, opts.password, &sink)?,
        _ => return Err(status::ARCHIVE_UNSUPPORTED.into()),
    }
    Ok(sink.meter.stats())
}

/// 写出量计数与上限：按**实际写出量**强制（声明大小可以谎报）。zip / 7z 的拉式拷贝
/// （[Sink::write]）与 RAR 的推式写出（[rar]）共用这一份，超限一律 [status::ARCHIVE_TOO_LARGE]。
struct Meter {
    max_total_bytes: u64,
    max_entries: u64,
    files: Cell<u64>,
    bytes: Cell<u64>,
    /// 调用方的进度出口。裸指针而不是借用：RAR 的写出端要求 `'static`（[rar]），带不了生命周期。
    /// 指向的内存在整次 [extract] 期间有效，[Meter] 不会活过 [extract]。
    progress: Option<*const [AtomicU64; 2]>,
}

impl Meter {
    fn publish(&self) {
        if let Some(progress) = self.progress {
            // SAFETY: 见字段说明——指针来自 ExtractOptions::progress 的借用，extract 返回前有效。
            let [files, bytes] = unsafe { &*progress };
            files.store(self.files.get(), Ordering::Relaxed);
            bytes.store(self.bytes.get(), Ordering::Relaxed);
        }
    }

    /// 记一个要写出的文件。
    fn add_file(&self) -> Result<(), FfiError> {
        self.files.set(self.files.get() + 1);
        self.publish();
        if self.max_entries > 0 && self.files.get() > self.max_entries {
            return Err(status::ARCHIVE_TOO_LARGE.into());
        }
        Ok(())
    }

    /// 记 `n` 个要写出的字节（写之前记：超限的那一块不落盘）。
    fn add_bytes(&self, n: usize) -> Result<(), FfiError> {
        self.bytes.set(self.bytes.get().saturating_add(n as u64));
        self.publish();
        if self.max_total_bytes > 0 && self.bytes.get() > self.max_total_bytes {
            return Err(status::ARCHIVE_TOO_LARGE.into());
        }
        Ok(())
    }

    fn stats(&self) -> ExtractStats {
        ExtractStats {
            files: self.files.get(),
            bytes: self.bytes.get(),
        }
    }
}

/// 条目写出端：路径校验、扩展名过滤、上限、取消。
struct Sink<'a> {
    dest: &'a Path,
    include: &'a [String],
    cancel: Option<&'a AtomicU32>,
    meter: Rc<Meter>,
    buf: Vec<u8>,
    restore_unix_mode: bool,
    restore_symlinks: bool,
    /// 这次解包建成的符号链接（相对路径）。之后的条目不许落在它们之下或顶替它们。
    links: RefCell<HashSet<PathBuf>>,
    /// 已建成的链接的目标「当目录穿过」的路径（相对解包根，见 [LinkTarget::via]）。它们不许
    /// 再被建成链接：目标按字面不越出解包根，只有在字面路径上没有别的链接时才等于实际解析
    /// 不越出——`hop -> up/..` 而 `up -> ..` 时，`hop` 实际指到根外。
    traversed: RefCell<HashSet<PathBuf>>,
}

/// 写一个条目失败的原因：读端（解码 / 解密）出错要由调用方按「是否加密」定性。
enum WriteError {
    Status(FfiError),
    Read(io::Error),
}

impl<'a> Sink<'a> {
    fn new(dest: &'a Path, opts: &'a ExtractOptions<'a>) -> Self {
        Self {
            dest,
            include: &opts.include_extensions,
            cancel: opts.cancel,
            meter: Rc::new(Meter {
                max_total_bytes: opts.max_total_bytes,
                max_entries: opts.max_entries,
                files: Cell::new(0),
                bytes: Cell::new(0),
                progress: opts.progress.map(std::ptr::from_ref),
            }),
            buf: vec![0u8; COPY_CHUNK],
            restore_unix_mode: opts.restore_unix_mode && cfg!(unix),
            restore_symlinks: opts.restore_symlinks && cfg!(unix),
            links: RefCell::default(),
            traversed: RefCell::default(),
        }
    }

    /// 条目路径不经过、也不顶替这次建成的符号链接。
    fn clear_of_links(&self, rel: &Path) -> Result<(), FfiError> {
        let links = self.links.borrow();
        if !links.is_empty() && rel.ancestors().any(|a| links.contains(a)) {
            return Err(status::ARCHIVE_UNSAFE_ENTRY.into());
        }
        Ok(())
    }

    fn cancelled(&self) -> bool {
        self.cancel
            .is_some_and(|flag| flag.load(Ordering::Acquire) != 0)
    }

    /// 校验条目路径并按扩展名过滤：不安全 → `Err(UNSAFE_ENTRY)`；过滤掉 → `Ok(None)`。
    fn admit(&self, name: &str) -> Result<Option<PathBuf>, FfiError> {
        let rel =
            safe_relative_path(name).ok_or_else(|| FfiError::from(status::ARCHIVE_UNSAFE_ENTRY))?;
        let Some(rel) = rel else { return Ok(None) };
        if !self.include.is_empty() {
            let lower = name.to_lowercase();
            if !self.include.iter().any(|ext| lower.ends_with(ext.as_str())) {
                return Ok(None);
            }
        }
        Ok(Some(rel))
    }

    /// 开始写一个已 [Self::admit] 的条目：查取消、记文件数、建父目录与文件。
    fn create(&self, rel: &Path) -> Result<File, FfiError> {
        if self.cancelled() {
            return Err(status::CANCELLED.into());
        }
        self.clear_of_links(rel)?;
        self.meter.add_file()?;
        let target = self.dest.join(rel);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| FfiError::io("write archive entry", e))?;
        }
        File::create(&target).map_err(|e| FfiError::io("write archive entry", e))
    }

    /// 写一个符号链接条目（只在 [Self::restore_symlinks] 时调）：`reader` 的内容是链接目标。
    /// 目标不是「相对、按字面不越出解包根」的路径、目标穿过已建成的链接、链接的位置是之前
    /// 某个链接的目标要穿过的目录，或链接的位置已经有东西 → `UNSAFE_ENTRY`。由此每个建成的
    /// 链接实际解析都在解包根之内（不论条目先后）。
    fn link(&self, rel: &Path, reader: &mut dyn Read) -> Result<(), WriteError> {
        let mut raw = Vec::new();
        reader
            .take(LINK_TARGET_MAX as u64 + 1)
            .read_to_end(&mut raw)
            .map_err(WriteError::Read)?;
        let unsafe_entry = || WriteError::Status(status::ARCHIVE_UNSAFE_ENTRY.into());
        let link_target = safe_link_target(rel, &raw).ok_or_else(unsafe_entry)?;
        if self.cancelled() {
            return Err(WriteError::Status(status::CANCELLED.into()));
        }
        self.clear_of_links(rel).map_err(WriteError::Status)?;
        {
            let links = self.links.borrow();
            if link_target.via.iter().any(|v| links.contains(v))
                || self.traversed.borrow().contains(rel)
            {
                return Err(unsafe_entry());
            }
        }
        self.meter.add_file().map_err(WriteError::Status)?;
        let at = self.dest.join(rel);
        let io_error = |e| WriteError::Status(FfiError::io("write archive entry", e));
        if let Some(parent) = at.parent() {
            fs::create_dir_all(parent).map_err(io_error)?;
        }
        if fs::symlink_metadata(&at).is_ok() {
            return Err(unsafe_entry());
        }
        make_symlink(&link_target.target, &at).map_err(io_error)?;
        self.links.borrow_mut().insert(rel.to_path_buf());
        self.traversed.borrow_mut().extend(link_target.via);
        Ok(())
    }

    /// 写一个文件条目。`mode`：条目表里的 Unix 模式（没有就 `None`），只在
    /// [Self::restore_unix_mode] 时用。
    fn write(
        &mut self,
        rel: &Path,
        reader: &mut dyn Read,
        mode: Option<u32>,
    ) -> Result<(), WriteError> {
        let mut out = self.create(rel).map_err(WriteError::Status)?;
        loop {
            let n = match reader.read(&mut self.buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(WriteError::Read(e)),
            };
            self.meter.add_bytes(n).map_err(WriteError::Status)?;
            if self.cancelled() {
                return Err(WriteError::Status(status::CANCELLED.into()));
            }
            out.write_all(&self.buf[..n])
                .map_err(|e| WriteError::Status(FfiError::io("write archive entry", e)))?;
        }
        if let (true, Some(mode)) = (self.restore_unix_mode, mode) {
            set_unix_mode(&out, mode)
                .map_err(|e| WriteError::Status(FfiError::io("write archive entry", e)))?;
        }
        Ok(())
    }
}

/// 把 `mode` 的 rwx 九位设到刚写完的文件上（属主恒可读写：装完还要能改、能删）。
#[cfg(unix)]
fn set_unix_mode(file: &File, mode: u32) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    file.set_permissions(fs::Permissions::from_mode((mode & 0o777) | 0o600))
}

#[cfg(not(unix))]
fn set_unix_mode(_file: &File, _mode: u32) -> io::Result<()> {
    Ok(())
}

#[cfg(unix)]
fn make_symlink(target: &Path, at: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(target, at)
}

/// 非 Unix 上 [Sink::restore_symlinks] 恒为 false，走不到这里。
#[cfg(not(unix))]
fn make_symlink(_target: &Path, _at: &Path) -> io::Result<()> {
    Err(io::Error::from(io::ErrorKind::Unsupported))
}

/// 校验过的符号链接目标。
#[derive(Debug, PartialEq, Eq)]
pub struct LinkTarget {
    /// 原样的目标路径（写进链接）。
    pub target: PathBuf,
    /// 按字面走目标时当目录穿过的路径（相对解包根）：具名段后面还有段的，走到它为止的前缀。
    /// 这些位置是真实目录（或还不存在）时，字面解析才等于实际解析。
    pub via: Vec<PathBuf>,
}

/// 校验符号链接 `rel` 的目标 `raw`（条目内容）：合法 UTF-8、非空、不超过 [LINK_TARGET_MAX]、
/// 相对路径（`/` 分隔）、从链接所在目录按字面走完不越出解包根。字面不越界只在穿过的路径
/// （[LinkTarget::via]）上没有链接时才等于实际不越界，这一半由 [Sink::link] 对照已建成的链接查。
pub fn safe_link_target(rel: &Path, raw: &[u8]) -> Option<LinkTarget> {
    if raw.is_empty() || raw.len() > LINK_TARGET_MAX {
        return None;
    }
    let target = std::str::from_utf8(raw).ok()?;
    if target.starts_with('/') || target.contains(['\\', '\0', ':']) {
        return None;
    }
    let mut at: PathBuf = rel.parent().map(Path::to_path_buf).unwrap_or_default();
    let mut via = Vec::new();
    let mut named = false;
    let mut segments = target.split('/').peekable();
    while let Some(segment) = segments.next() {
        match segment {
            "" | "." => {}
            ".." => {
                if !at.pop() {
                    return None;
                }
            }
            _ => {
                at.push(segment);
                named = true;
                if segments.peek().is_some() {
                    via.push(at.clone());
                }
            }
        }
    }
    // 一个具名段都没有（`.`、`..`）= 指向某个目录自身，发行包里不会有。
    named.then(|| LinkTarget {
        target: PathBuf::from(target),
        via,
    })
}

/// 归一条目路径：`\` 当分隔符，去掉空段与 `.`。返回 `None` = 不安全；`Some(None)` = 空路径
/// （只有分隔符 / `.`，没有可写的东西）。
pub fn safe_relative_path(name: &str) -> Option<Option<PathBuf>> {
    let normalized = name.replace('\\', "/");
    if normalized.starts_with('/') || normalized.contains('\0') {
        return None;
    }
    let bytes = normalized.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return None;
    }
    let mut out = PathBuf::new();
    let mut any = false;
    for segment in normalized.split('/') {
        match segment {
            "" | "." => continue,
            ".." => return None,
            s if s.contains(':') => return None,
            s => {
                out.push(s);
                any = true;
            }
        }
    }
    Some(any.then_some(out))
}

// ── zip ────────────────────────────────────────────────────────────────────────────────

/// 条目名：合法 UTF-8 原样用；其余（老式日文包的 Shift_JIS 等）整批交 [crate::legacy_text]
/// 判编码，判不出再退回 zip 规范的 CP437。
fn zip_entry_names<R: Read + Seek>(archive: &zip::ZipArchive<R>) -> Result<Vec<String>, FfiError> {
    let mut names: Vec<Option<String>> = Vec::with_capacity(archive.len());
    let mut legacy_raw: Vec<Vec<u8>> = Vec::new();
    let mut legacy_index: Vec<usize> = Vec::new();
    for i in 0..archive.len() {
        let entry = archive
            .by_index_data(i)
            .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?;
        let raw = entry.name_raw();
        match std::str::from_utf8(raw) {
            Ok(s) => names.push(Some(s.to_owned())),
            Err(_) => {
                legacy_index.push(i);
                legacy_raw.push(raw.to_vec());
                names.push(None);
            }
        }
    }
    if !legacy_raw.is_empty() {
        let slices: Vec<&[u8]> = legacy_raw.iter().map(|v| v.as_slice()).collect();
        if let Some((_, decoded)) = crate::legacy_text::decode_batch(&slices) {
            for (slot, name) in legacy_index.iter().zip(decoded) {
                names[*slot] = Some(name);
            }
        }
    }
    let mut out = Vec::with_capacity(names.len());
    for (i, name) in names.into_iter().enumerate() {
        out.push(match name {
            Some(n) => n,
            None => archive
                .by_index_data(i)
                .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?
                .name()
                .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?
                .into_owned(),
        });
    }
    Ok(out)
}

fn extract_zip(
    source: Source,
    password: Option<&str>,
    sink: &mut Sink<'_>,
) -> Result<(), FfiError> {
    let mut archive = source.open_zip()?;
    let names = zip_entry_names(&archive)?;
    let mut any_encrypted = false;
    // 先整包过一遍路径与加密：不安全的包、缺口令的包一个文件都不写。
    for (i, name) in names.iter().enumerate() {
        let entry = archive
            .by_index_data(i)
            .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?;
        safe_relative_path(name).ok_or_else(|| FfiError::from(status::ARCHIVE_UNSAFE_ENTRY))?;
        any_encrypted |= entry.encrypted();
    }
    if any_encrypted && password.is_none() {
        return Err(status::ARCHIVE_PASSWORD_REQUIRED.into());
    }
    for (i, name) in names.iter().enumerate() {
        let (is_file, is_symlink, encrypted, mode) = {
            let entry = archive
                .by_index_data(i)
                .map_err(|e| FfiError::bad_input(format!("archive: {e}")))?;
            (
                entry.is_file(),
                entry.is_symlink(),
                entry.encrypted(),
                entry.unix_mode(),
            )
        };
        if !is_file && !(is_symlink && sink.restore_symlinks) {
            continue;
        }
        let Some(rel) = sink.admit(name)? else {
            continue;
        };
        let mut reader = if encrypted {
            let pw = password.unwrap_or_default();
            archive
                .by_index_decrypt(i, pw.as_bytes())
                .map_err(zip_open_status)?
        } else {
            archive.by_index(i).map_err(zip_open_status)?
        };
        let written = if is_symlink {
            sink.link(&rel, &mut reader)
        } else {
            sink.write(&rel, &mut reader, mode)
        };
        match written {
            Ok(()) => {}
            Err(WriteError::Status(s)) => return Err(s),
            // AES 的 HMAC / ZipCrypto 漏过校验字节后的 CRC 都在读到条目末尾时才判出。
            Err(WriteError::Read(e)) => {
                let code = if encrypted {
                    status::ARCHIVE_WRONG_PASSWORD
                } else {
                    status::BAD_INPUT
                };
                return Err(FfiError::new(code, format!("zip entry {name}: {e}")));
            }
        }
    }
    Ok(())
}

fn zip_open_status(e: zip::result::ZipError) -> FfiError {
    use zip::result::ZipError;
    match e {
        e @ ZipError::InvalidPassword => {
            FfiError::new(status::ARCHIVE_WRONG_PASSWORD, format!("zip: {e}"))
        }
        e @ (ZipError::UnsupportedArchive(_) | ZipError::CompressionMethodNotSupported(_)) => {
            FfiError::new(status::ARCHIVE_UNSUPPORTED, format!("zip: {e}"))
        }
        ZipError::Io(e) => FfiError::io("read zip", e),
        e => FfiError::bad_input(format!("zip: {e}")),
    }
}

// ── 7z ─────────────────────────────────────────────────────────────────────────────────

/// 7z 条目是不是符号链接：Windows 重解析点属性，或高 16 位带 Unix 模式且是 `S_IFLNK`。
fn sevenz_is_symlink(entry: &sevenz_rust2::ArchiveEntry) -> bool {
    if !entry.has_windows_attributes {
        return false;
    }
    let attrs = entry.windows_attributes;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    const UNIX_EXTENSION: u32 = 0x8000;
    if attrs & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return true;
    }
    attrs & UNIX_EXTENSION != 0 && (attrs >> 16) & 0o170000 == 0o120000
}

/// 7z 条目的 Unix 模式：p7zip / 7-Zip 在 Unix 上打的包把它放在属性的高 16 位（带标记位）。
fn sevenz_unix_mode(entry: &sevenz_rust2::ArchiveEntry) -> Option<u32> {
    const UNIX_EXTENSION: u32 = 0x8000;
    (entry.has_windows_attributes && entry.windows_attributes & UNIX_EXTENSION != 0)
        .then(|| entry.windows_attributes >> 16)
}

fn extract_7z(path: &Path, password: Option<&str>, sink: &mut Sink<'_>) -> Result<(), FfiError> {
    use sevenz_rust2::{ArchiveReader, Error, Password};
    let pw = password.map(Password::new).unwrap_or_else(Password::empty);
    let file = open_source(path)?.reader;
    let mut reader = match ArchiveReader::new_with_memory_limit(file, pw, SEVEN_Z_MEMORY_LIMIT_KB) {
        Ok(r) => r,
        Err(e @ (Error::Io(..) | Error::FileOpen(..))) if !path.is_file() => {
            return Err(FfiError::io("open 7z", e));
        }
        // 条目表加密的包：错口令解出来的条目表是乱码，报什么错都有可能。
        Err(e) => {
            return Err(sevenz_status(
                e,
                password.is_some() && sevenz_headers_encrypted(path),
            ));
        }
    };
    let archive = reader.archive();
    let any_encrypted = (0..archive.files.len()).any(|i| archive.is_file_encrypted(i));
    for entry in &archive.files {
        safe_relative_path(&entry.name)
            .ok_or_else(|| FfiError::from(status::ARCHIVE_UNSAFE_ENTRY))?;
    }
    if any_encrypted && password.is_none() {
        return Err(status::ARCHIVE_PASSWORD_REQUIRED.into());
    }
    let mut abort: Option<FfiError> = None;
    let result = reader.for_each_entries(|entry, rd| {
        let is_symlink = sevenz_is_symlink(entry);
        if entry.is_directory || entry.is_anti_item || (is_symlink && !sink.restore_symlinks) {
            return Ok(true);
        }
        let rel = match sink.admit(&entry.name) {
            Ok(Some(rel)) => rel,
            Ok(None) => return Ok(true),
            Err(s) => {
                abort = Some(s);
                return Err(Error::Other("aborted".into()));
            }
        };
        let written = if is_symlink {
            sink.link(&rel, rd)
        } else {
            sink.write(&rel, rd, sevenz_unix_mode(entry))
        };
        match written {
            Ok(()) => Ok(true),
            Err(WriteError::Status(s)) => {
                abort = Some(s);
                Err(Error::Other("aborted".into()))
            }
            Err(WriteError::Read(e)) => {
                let code = if any_encrypted {
                    status::ARCHIVE_WRONG_PASSWORD
                } else {
                    status::BAD_INPUT
                };
                abort = Some(FfiError::new(code, format!("7z entry {}: {e}", entry.name)));
                Err(Error::Other("aborted".into()))
            }
        }
    });
    if let Some(s) = abort {
        return Err(s);
    }
    result.map_err(|e| sevenz_status(e, any_encrypted))
}

/// 7z 读端的错误 → 状态码 + 带上 sevenz_rust2 原文的原因。[encrypted]：这个包有加密（条目表或内容），
/// 其余读坏按口令错误算（错口令解出来的数据是乱码，报什么错都有可能）。
fn sevenz_status(e: sevenz_rust2::Error, encrypted: bool) -> FfiError {
    use sevenz_rust2::Error;
    let code = match &e {
        Error::PasswordRequired => status::ARCHIVE_PASSWORD_REQUIRED,
        Error::MaxMemLimited { .. } => status::ARCHIVE_TOO_LARGE,
        Error::UnsupportedCompressionMethod(_) | Error::Unsupported(_) => {
            status::ARCHIVE_UNSUPPORTED
        }
        _ if encrypted => status::ARCHIVE_WRONG_PASSWORD,
        _ => status::BAD_INPUT,
    };
    FfiError::new(code, format!("7z: {e}"))
}

/// 不给口令读 7z 条目表（带 [SEVEN_Z_MEMORY_LIMIT_KB] 上限）。外层 `Err` 是打不开源文件 /
/// 拼不全分卷（状态码），内层是 7z 解析结果。
fn open_7z_archive(
    path: &Path,
) -> Result<Result<sevenz_rust2::Archive, sevenz_rust2::Error>, FfiError> {
    let mut file = open_source(path)?.reader;
    Ok(sevenz_rust2::Archive::read_with_memory_limit(
        &mut file,
        &sevenz_rust2::Password::empty(),
        SEVEN_Z_MEMORY_LIMIT_KB,
    ))
}

fn sevenz_headers_encrypted(path: &Path) -> bool {
    matches!(
        open_7z_archive(path),
        Ok(Err(sevenz_rust2::Error::PasswordRequired))
    )
}

// ── 分卷 ───────────────────────────────────────────────────────────────────────────────

/// 分卷编号：文件名形如 `<名>.<归档扩展名>.<至少 3 位数字>`（`book.7z.001`），返回
/// （去掉编号的文件名 `book.7z`、编号位数、编号）。`book.001`（编号前没有扩展名）不认。
fn volume_number(path: &Path) -> Option<(String, usize, u64)> {
    let name = path.file_name()?.to_str()?;
    let (stem, digits) = name.rsplit_once('.')?;
    if digits.len() < 3 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let (base, ext) = stem.rsplit_once('.')?;
    if base.is_empty() || ext.is_empty() {
        return None;
    }
    Some((stem.to_string(), digits.len(), digits.parse().ok()?))
}

/// 打开的归档源：单文件或拼好的分卷。
struct Source {
    reader: VolumeReader,
    /// 来自 `*.NNN` 分卷（哪怕只有一卷）。
    volumes: bool,
}

/// 打开 `path`：`*.001` 连同其后连续编号的各卷拼成一个流；给的是后续卷报
/// [status::ARCHIVE_MISSING_VOLUME]。
fn open_source(path: &Path) -> Result<Source, FfiError> {
    let Some((stem, width, number)) = volume_number(path) else {
        let file = File::open(path).map_err(|e| FfiError::io("read archive", e))?;
        return Ok(Source {
            reader: VolumeReader::new(vec![file]).map_err(|e| FfiError::io("read archive", e))?,
            volumes: false,
        });
    };
    if number != 1 {
        return Err(FfiError::new(
            status::ARCHIVE_MISSING_VOLUME,
            format!(
                "{} is volume {number}, not the first volume",
                path.display()
            ),
        ));
    }
    let mut files = Vec::new();
    for k in 1u64.. {
        let part = path.with_file_name(format!("{stem}.{k:0width$}"));
        if !part.is_file() {
            break;
        }
        files.push(File::open(&part).map_err(|e| FfiError::io("read archive", e))?);
    }
    if files.is_empty() {
        return Err(FfiError::io(
            "read archive",
            format!("{} is not a file", path.display()),
        ));
    }
    Ok(Source {
        reader: VolumeReader::new(files).map_err(|e| FfiError::io("read archive", e))?,
        volumes: true,
    })
}

impl Source {
    /// 分卷拼出来的流够不够长：7z 起始头声明了条目表的偏移与长度，流比它短就是缺卷；zip 的
    /// 中央目录在最后一卷，缺卷时读不出来。单文件不在这里判（截断的单文件照旧报坏包）。
    fn check_complete(&mut self, fmt: i32) -> Result<(), FfiError> {
        if !self.volumes {
            return Ok(());
        }
        match fmt {
            format::SEVEN_Z => {
                let mut head = [0u8; 32];
                self.reader
                    .seek(SeekFrom::Start(0))
                    .and_then(|_| self.reader.read_exact(&mut head))
                    .map_err(|e| {
                        FfiError::new(status::ARCHIVE_MISSING_VOLUME, format!("7z volumes: {e}"))
                    })?;
                let offset = u64::from_le_bytes(head[12..20].try_into().unwrap());
                let size = u64::from_le_bytes(head[20..28].try_into().unwrap());
                let needed = 32u64.saturating_add(offset).saturating_add(size);
                if needed > self.reader.total {
                    return Err(status::ARCHIVE_MISSING_VOLUME.into());
                }
                Ok(())
            }
            format::ZIP => {
                self.reader
                    .seek(SeekFrom::Start(0))
                    .map_err(|e| FfiError::io("read archive", e))?;
                zip::ZipArchive::new(&mut self.reader)
                    .map(|_| ())
                    .map_err(|e| {
                        FfiError::new(status::ARCHIVE_MISSING_VOLUME, format!("zip volumes: {e}"))
                    })
            }
            // 首卷认不出格式：不是分卷归档，交给调用方按「不认识」处理。
            _ => Ok(()),
        }
    }

    fn open_zip(mut self) -> Result<zip::ZipArchive<VolumeReader>, FfiError> {
        self.reader
            .seek(SeekFrom::Start(0))
            .map_err(|e| FfiError::io("read archive", e))?;
        zip::ZipArchive::new(self.reader).map_err(|e| FfiError::bad_input(format!("archive: {e}")))
    }
}

/// 把若干文件按顺序当成一个连续流读（单文件 = 一卷）。
struct VolumeReader {
    files: Vec<File>,
    /// 每卷在拼接流里的起点（升序）。
    starts: Vec<u64>,
    total: u64,
    pos: u64,
    /// 文件读指针已对齐到 `pos` 的那一卷（`None` = 下次读前先定位）。
    cursor: Option<usize>,
}

impl VolumeReader {
    fn new(files: Vec<File>) -> io::Result<Self> {
        let mut starts = Vec::with_capacity(files.len());
        let mut total = 0u64;
        for file in &files {
            starts.push(total);
            total = total.saturating_add(file.metadata()?.len());
        }
        Ok(Self {
            files,
            starts,
            total,
            pos: 0,
            cursor: None,
        })
    }
}

impl Read for VolumeReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() || self.pos >= self.total {
            return Ok(0);
        }
        // 起点 <= pos 的最后一卷（自然跳过长度为 0 的卷）。
        let idx = self.starts.partition_point(|&s| s <= self.pos) - 1;
        let end = self.starts.get(idx + 1).copied().unwrap_or(self.total);
        if self.cursor != Some(idx) {
            self.files[idx].seek(SeekFrom::Start(self.pos - self.starts[idx]))?;
            self.cursor = Some(idx);
        }
        let want = (end - self.pos).min(buf.len() as u64) as usize;
        let n = self.files[idx].read(&mut buf[..want])?;
        if n == 0 {
            // 打开之后卷被截短了。
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        self.pos += n as u64;
        if self.pos == end {
            self.cursor = None;
        }
        Ok(n)
    }
}

impl Seek for VolumeReader {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let target = match to {
            SeekFrom::Start(n) => Some(n),
            SeekFrom::End(d) => self.total.checked_add_signed(d),
            SeekFrom::Current(d) => self.pos.checked_add_signed(d),
        }
        .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidInput))?;
        if target != self.pos {
            self.pos = target;
            self.cursor = None;
        }
        Ok(self.pos)
    }
}

// ── C ABI ──────────────────────────────────────────────────────────────────────────────

unsafe fn utf8_arg<'a>(ptr: *const u8, len: usize) -> Result<&'a str, FfiError> {
    let bytes = input(ptr, len).ok_or_else(|| FfiError::from(status::NULL_ARGUMENT))?;
    std::str::from_utf8(bytes)
        .map_err(|e| FfiError::invalid_argument(format!("path is not UTF-8: {e}")))
}

/// 探测归档：格式（[format]）、加密（[encryption]）、文件条目数、声明的解出总字节数、32 字节
/// 指纹（见 [ArchiveInfo::fingerprint]）。不认识的格式也返回 OK（格式字段说明）。
///
/// 失败：路径空 / 出参空 → NULL_ARGUMENT；路径非 UTF-8 → INVALID_ARGUMENT；读不了 →
/// IO_ERROR；条目表坏 → BAD_INPUT。
///
/// # Safety
/// `path` 至少 `path_len` 字节可读；各出参可写，`out_fingerprint` 至少 32 字节。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_probe(
    path: *const u8,
    path_len: usize,
    out_format: *mut i32,
    out_encryption: *mut i32,
    out_entry_count: *mut u64,
    out_unpacked_size: *mut u64,
    out_fingerprint: *mut u8,
) -> i32 {
    guard(|| {
        if out_format.is_null()
            || out_encryption.is_null()
            || out_entry_count.is_null()
            || out_unpacked_size.is_null()
            || out_fingerprint.is_null()
        {
            return status::NULL_ARGUMENT;
        }
        let path = match utf8_arg(path, path_len) {
            Ok(p) => p,
            Err(s) => return s.report(),
        };
        match probe(Path::new(path)) {
            Ok(info) => {
                *out_format = info.format;
                *out_encryption = info.encryption;
                *out_entry_count = info.entry_count;
                *out_unpacked_size = info.unpacked_size;
                std::slice::from_raw_parts_mut(out_fingerprint, 32)
                    .copy_from_slice(&info.fingerprint);
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 列归档里文件条目的名字（不含目录、不解包）。
///
/// 成功时输出（Rust 分配，[crate::ffc_free_bytes] 释放），小端：`u32 条目数`、`条目数 + 1` 个
/// `u32` UTF-8 偏移、各条目名的 UTF-8 字节（[crate::byte_batch] 的批量线格式，归档内顺序）。
///
/// 失败：路径空 / 出参空 → NULL_ARGUMENT；路径非 UTF-8 → INVALID_ARGUMENT；读不了 →
/// IO_ERROR；条目表坏 → BAD_INPUT；条目表加密 → ARCHIVE_PASSWORD_REQUIRED；不认识的格式 →
/// ARCHIVE_UNSUPPORTED；分卷拼不全 → ARCHIVE_MISSING_VOLUME。失败时 `*out_ptr` = NULL。
///
/// # Safety
/// `path` 至少 `path_len` 字节可读；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_entry_names(
    path: *const u8,
    path_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_ptr = std::ptr::null_mut();
        *out_len = 0;
        let path = match utf8_arg(path, path_len) {
            Ok(p) => p,
            Err(s) => return s.report(),
        };
        match entry_names(Path::new(path)) {
            Ok(names) => {
                let header = (names.len() as u32).to_le_bytes();
                crate::hand_over_bytes(
                    crate::byte_batch::pack_utf8_batch(&header, &names),
                    out_ptr,
                    out_len,
                );
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

/// 解包 zip / 7z / rar 到 `dest`。
///
/// - `password` / `password_len`：UTF-8 口令；长度 0 = 不给口令。
/// - `include` / `include_len`：只解的扩展名，UTF-8、`\n` 分隔、小写带点（`.png\n.jpg`）；
///   长度 0 = 全解。
/// - `max_total_bytes` / `max_entries`：按实际写出量强制的上限，0 = 不限。
/// - `flags`：[extract_flags] 的位或（0 = 导入链路的缺省：不还原权限位、跳过符号链接）；带未定义
///   的位报 INVALID_ARGUMENT。
/// - `cancel`：可空的取消标志（与 `ffc_hash_cancel` 同一种），每个条目、每块拷贝前查一次。
/// - `progress`：可空的进度出口，指向调用方的 `[u64; 2]`（已写出文件数、字节数），解包过程中
///   原子地更新（Relaxed），别的线程 / isolate 可以随时读。
/// - 成功时 `out_files` / `out_bytes` 写解出的文件数与字节数。
///
/// 返回 OK，或 [status] 的负数码。失败时已写出的文件不回滚。
///
/// # Safety
/// 各指针按长度可读；`cancel` 非空时指向 4 字节对齐、调用期间有效的 `u32`；`progress` 非空时
/// 指向 8 字节对齐、调用期间有效、可写的两个 `u64`；出参可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_archive_extract(
    path: *const u8,
    path_len: usize,
    dest: *const u8,
    dest_len: usize,
    password: *const u8,
    password_len: usize,
    include: *const u8,
    include_len: usize,
    max_total_bytes: u64,
    max_entries: u64,
    flags: u32,
    cancel: *const u32,
    progress: *mut u64,
    out_files: *mut u64,
    out_bytes: *mut u64,
) -> i32 {
    guard(|| {
        if out_files.is_null() || out_bytes.is_null() {
            return status::NULL_ARGUMENT;
        }
        let (path, dest) = match (utf8_arg(path, path_len), utf8_arg(dest, dest_len)) {
            (Ok(p), Ok(d)) => (p, d),
            (Err(s), _) | (_, Err(s)) => return s.report(),
        };
        if path.is_empty() || dest.is_empty() || flags & !extract_flags::ALL != 0 {
            return status::INVALID_ARGUMENT;
        }
        let password = if password_len == 0 {
            None
        } else {
            match utf8_arg(password, password_len) {
                Ok(p) => Some(p),
                Err(s) => return s.report(),
            }
        };
        let include = match utf8_arg(include, include_len) {
            Ok(s) => s,
            Err(s) => return s.report(),
        };
        let opts = ExtractOptions {
            password,
            include_extensions: include
                .split('\n')
                .map(|s| s.trim().to_lowercase())
                .filter(|s| !s.is_empty())
                .collect(),
            max_total_bytes,
            max_entries,
            cancel: cancel_flag(cancel),
            restore_unix_mode: flags & extract_flags::UNIX_MODE != 0,
            restore_symlinks: flags & extract_flags::SYMLINKS != 0,
            // SAFETY: 调用方保证非空时指向对齐、调用期间有效的两个 u64；AtomicU64 与 u64 布局相同。
            progress: (!progress.is_null()).then(|| &*(progress as *const [AtomicU64; 2])),
        };
        match extract(Path::new(path), Path::new(dest), &opts) {
            Ok(stats) => {
                *out_files = stats.files;
                *out_bytes = stats.bytes;
                status::OK
            }
            Err(s) => s.report(),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const PASSWORD: &str = "fushi-pw";

    /// 只比状态码（原因文字随底层库变）。
    fn code<T>(r: Result<T, FfiError>) -> Result<T, i32> {
        r.map_err(|e| e.status)
    }

    fn fixture(name: &str) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/fushi_compute/test/fixtures/archive")
            .join(name)
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ffc_archive_{tag}_{}_{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn opts(password: Option<&str>) -> ExtractOptions<'_> {
        ExtractOptions {
            password,
            include_extensions: Vec::new(),
            max_total_bytes: 0,
            max_entries: 0,
            cancel: None,
            restore_unix_mode: false,
            restore_symlinks: false,
            progress: None,
        }
    }

    fn assert_pages(dir: &Path) {
        for page in ["001.png", "002.png", "003.png"] {
            let bytes = fs::read(dir.join("卷1").join(page)).unwrap();
            assert!(bytes.starts_with(b"\x89PNG"), "{page} 不是 PNG");
        }
        let text = fs::read_to_string(dir.join("卷1").join("读我.txt")).unwrap();
        assert!(text.starts_with("パスワード保護テスト"));
    }

    #[test]
    fn probe_reports_format_and_encryption() {
        let cases = [
            ("plain.zip", format::ZIP, encryption::NONE, 4),
            ("aes256.zip", format::ZIP, encryption::ENTRIES, 4),
            ("zipcrypto.zip", format::ZIP, encryption::ENTRIES, 4),
            ("plain.7z", format::SEVEN_Z, encryption::NONE, 4),
            (
                "content_encrypted.7z",
                format::SEVEN_Z,
                encryption::ENTRIES,
                4,
            ),
            (
                "header_encrypted.7z",
                format::SEVEN_Z,
                encryption::HEADERS,
                0,
            ),
        ];
        for (name, fmt, enc, count) in cases {
            let info = probe(&fixture(name)).unwrap();
            assert_eq!(info.format, fmt, "{name}");
            assert_eq!(info.encryption, enc, "{name}");
            assert_eq!(info.entry_count, count, "{name}");
        }
    }

    /// 把夹具按字节切成 `name.001`、`.002`…（7-Zip「分卷」的切法），返回各卷路径。
    fn split_fixture(name: &str, dir: &Path, parts: usize) -> Vec<PathBuf> {
        let bytes = fs::read(fixture(name)).unwrap();
        let chunk = bytes.len().div_ceil(parts);
        bytes
            .chunks(chunk)
            .enumerate()
            .map(|(i, part)| {
                let path = dir.join(format!("{name}.{:03}", i + 1));
                fs::write(&path, part).unwrap();
                path
            })
            .collect()
    }

    #[test]
    fn split_volumes_probe_and_extract_like_the_whole_archive() {
        for name in [
            "plain.7z",
            "plain.zip",
            "content_encrypted.7z",
            "header_encrypted.7z",
            "aes256.zip",
        ] {
            let src = temp_dir("split_src");
            let volumes = split_fixture(name, &src, 3);
            let whole = probe(&fixture(name)).unwrap();
            let split = probe(&volumes[0]).unwrap();
            assert_eq!(split.format, whole.format, "{name}");
            assert_eq!(split.encryption, whole.encryption, "{name}");
            assert_eq!(split.entry_count, whole.entry_count, "{name}");
            // 指纹按拼接后的流算：分卷与整包是同一个包，记住的口令通用。
            assert_eq!(split.fingerprint, whole.fingerprint, "{name}");
            let dir = temp_dir("split_out");
            let password = (whole.encryption != encryption::NONE).then_some(PASSWORD);
            let stats = extract(&volumes[0], &dir, &opts(password)).unwrap();
            assert_eq!(stats.files, 4, "{name}");
            assert_pages(&dir);
            fs::remove_dir_all(dir).ok();
            fs::remove_dir_all(src).ok();
        }
    }

    #[test]
    fn split_volumes_need_first_volume_and_all_parts() {
        for name in ["plain.7z", "header_encrypted.7z", "plain.zip"] {
            let src = temp_dir("split_missing");
            let volumes = split_fixture(name, &src, 3);
            let dir = temp_dir("split_missing_out");
            assert_eq!(
                code(probe(&volumes[1]).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{name} 给了第二卷"
            );
            assert_eq!(
                code(extract(&volumes[1], &dir, &opts(None)).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{name} 给了第二卷"
            );
            fs::remove_file(&volumes[2]).unwrap();
            assert_eq!(
                code(probe(&volumes[0]).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{name} 缺最后一卷"
            );
            assert_eq!(
                code(extract(&volumes[0], &dir, &opts(Some(PASSWORD))).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{name} 缺最后一卷"
            );
            fs::remove_dir_all(dir).ok();
            fs::remove_dir_all(src).ok();
        }
    }

    #[test]
    fn volume_names_need_an_archive_extension_before_the_number() {
        assert_eq!(
            volume_number(Path::new("a/book.7z.001")),
            Some(("book.7z".into(), 3, 1))
        );
        assert_eq!(
            volume_number(Path::new("book.zip.0002")),
            Some(("book.zip".into(), 4, 2))
        );
        assert_eq!(volume_number(Path::new("book.001")), None);
        assert_eq!(volume_number(Path::new("book.7z.01")), None);
        assert_eq!(volume_number(Path::new("book.7z")), None);
    }

    #[test]
    fn fingerprint_is_stable_and_distinguishes_files() {
        let a = probe(&fixture("aes256.zip")).unwrap().fingerprint;
        assert_eq!(a, probe(&fixture("aes256.zip")).unwrap().fingerprint);
        assert_ne!(a, probe(&fixture("zipcrypto.zip")).unwrap().fingerprint);
    }

    #[test]
    fn plain_archives_extract_without_password() {
        for name in ["plain.zip", "plain.7z"] {
            let dir = temp_dir("plain");
            let stats = extract(&fixture(name), &dir, &opts(None)).unwrap();
            assert_eq!(stats.files, 4, "{name}");
            assert_pages(&dir);
            fs::remove_dir_all(dir).ok();
        }
    }

    #[test]
    fn encrypted_archives_need_password_then_reject_wrong_then_accept_right() {
        for name in [
            "aes256.zip",
            "zipcrypto.zip",
            "content_encrypted.7z",
            "header_encrypted.7z",
        ] {
            let dir = temp_dir("enc");
            assert_eq!(
                code(extract(&fixture(name), &dir, &opts(None))),
                Err(status::ARCHIVE_PASSWORD_REQUIRED),
                "{name} 无口令"
            );
            let wrong = temp_dir("wrong");
            assert_eq!(
                code(extract(&fixture(name), &wrong, &opts(Some("not-it")))),
                Err(status::ARCHIVE_WRONG_PASSWORD),
                "{name} 错口令"
            );
            let stats = extract(&fixture(name), &dir, &opts(Some(PASSWORD))).unwrap();
            assert_eq!(stats.files, 4, "{name}");
            assert_pages(&dir);
            fs::remove_dir_all(dir).ok();
            fs::remove_dir_all(wrong).ok();
        }
    }

    #[test]
    fn include_filter_and_limits() {
        let dir = temp_dir("filter");
        let mut o = opts(Some(PASSWORD));
        o.include_extensions = vec![".png".into()];
        let stats = extract(&fixture("content_encrypted.7z"), &dir, &o).unwrap();
        assert_eq!(stats.files, 3);
        assert!(!dir.join("卷1").join("读我.txt").exists());
        fs::remove_dir_all(&dir).ok();

        let dir = temp_dir("limit");
        let mut o = opts(Some(PASSWORD));
        o.max_entries = 2;
        assert_eq!(
            code(extract(&fixture("aes256.zip"), &dir, &o)),
            Err(status::ARCHIVE_TOO_LARGE)
        );
        let mut o = opts(None);
        o.max_total_bytes = 10;
        assert_eq!(
            code(extract(&fixture("plain.7z"), &dir, &o)),
            Err(status::ARCHIVE_TOO_LARGE)
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn cancel_flag_stops_extraction() {
        let flag = AtomicU32::new(1);
        let dir = temp_dir("cancel");
        let mut o = opts(None);
        o.cancel = Some(&flag);
        assert_eq!(
            code(extract(&fixture("plain.zip"), &dir, &o)),
            Err(status::CANCELLED)
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn unsafe_entry_paths_are_rejected_before_writing() {
        let dir = temp_dir("slip");
        let archive = dir.join("slip.zip");
        {
            let mut w = zip::ZipWriter::new(File::create(&archive).unwrap());
            let o = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Stored);
            w.start_file("ok.txt", o).unwrap();
            w.write_all(b"ok").unwrap();
            w.start_file("../evil.txt", o).unwrap();
            w.write_all(b"evil").unwrap();
            w.finish().unwrap();
        }
        let out = dir.join("out");
        assert_eq!(
            code(extract(&archive, &out, &opts(None))),
            Err(status::ARCHIVE_UNSAFE_ENTRY)
        );
        assert!(!out.join("ok.txt").exists());
        assert!(!dir.join("evil.txt").exists());
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn safe_relative_path_rules() {
        assert_eq!(
            safe_relative_path("a/b.png"),
            Some(Some(PathBuf::from("a").join("b.png")))
        );
        assert_eq!(
            safe_relative_path("a\\.\\b.png"),
            Some(Some(PathBuf::from("a").join("b.png")))
        );
        assert_eq!(safe_relative_path("dir/"), Some(Some(PathBuf::from("dir"))));
        assert_eq!(safe_relative_path("./"), Some(None));
        assert_eq!(safe_relative_path("../x"), None);
        assert_eq!(safe_relative_path("a/../../x"), None);
        assert_eq!(safe_relative_path("/etc/passwd"), None);
        assert_eq!(safe_relative_path("C:/x"), None);
        assert_eq!(safe_relative_path("a.txt:stream"), None);
    }

    #[test]
    fn non_archives_are_unknown_and_unsupported() {
        let dir = temp_dir("unknown");
        let path = dir.join("not.zip");
        fs::write(&path, b"hello, not an archive").unwrap();
        assert_eq!(probe(&path).unwrap().format, format::UNKNOWN);
        assert_eq!(
            code(extract(&path, &dir.join("out"), &opts(None))),
            Err(status::ARCHIVE_UNSUPPORTED)
        );
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn ffi_probe_and_extract_roundtrip() {
        let path = fixture("header_encrypted.7z");
        let path_s = path.to_str().unwrap();
        let (mut fmt, mut enc, mut count, mut size) = (0i32, 0i32, 0u64, 0u64);
        let mut fp = [0u8; 32];
        let rc = unsafe {
            ffc_archive_probe(
                path_s.as_ptr(),
                path_s.len(),
                &mut fmt,
                &mut enc,
                &mut count,
                &mut size,
                fp.as_mut_ptr(),
            )
        };
        assert_eq!(rc, status::OK);
        assert_eq!((fmt, enc), (format::SEVEN_Z, encryption::HEADERS));

        let dir = temp_dir("ffi");
        let dest = dir.to_str().unwrap();
        let (mut files, mut bytes) = (0u64, 0u64);
        let run = |pw: &str, files: &mut u64, bytes: &mut u64| unsafe {
            ffc_archive_extract(
                path_s.as_ptr(),
                path_s.len(),
                dest.as_ptr(),
                dest.len(),
                pw.as_ptr(),
                pw.len(),
                std::ptr::null(),
                0,
                0,
                0,
                0,
                std::ptr::null(),
                std::ptr::null_mut(),
                files,
                bytes,
            )
        };
        assert_eq!(
            run("", &mut files, &mut bytes),
            status::ARCHIVE_PASSWORD_REQUIRED
        );
        assert_eq!(
            run("nope", &mut files, &mut bytes),
            status::ARCHIVE_WRONG_PASSWORD
        );
        assert_eq!(run(PASSWORD, &mut files, &mut bytes), status::OK);
        assert_eq!(files, 4);
        assert_pages(&dir);
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn ffi_extract_reports_progress_and_rejects_unknown_flags() {
        let path = fixture("plain.7z");
        let path_s = path.to_str().unwrap();
        let dir = temp_dir("ffi_progress");
        let dest = dir.to_str().unwrap();
        let (mut files, mut bytes) = (0u64, 0u64);
        let mut progress = [0u64; 2];
        let mut run = |flags: u32| unsafe {
            ffc_archive_extract(
                path_s.as_ptr(),
                path_s.len(),
                dest.as_ptr(),
                dest.len(),
                std::ptr::null(),
                0,
                std::ptr::null(),
                0,
                0,
                0,
                flags,
                std::ptr::null(),
                progress.as_mut_ptr(),
                &mut files,
                &mut bytes,
            )
        };
        assert_eq!(run(1 << 7), status::INVALID_ARGUMENT);
        assert_eq!(run(extract_flags::ALL), status::OK);
        assert_eq!(files, 4);
        assert_eq!(progress, [files, bytes]);
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn progress_tracks_what_was_written() {
        for name in ["plain.zip", "plain.7z", "rar/m3_default.rar"] {
            let dir = temp_dir("progress");
            let progress = [AtomicU64::new(0), AtomicU64::new(0)];
            let mut o = opts(None);
            o.progress = Some(&progress);
            let stats = extract(&fixture(name), &dir, &o).unwrap();
            assert_eq!(progress[0].load(Ordering::Relaxed), stats.files, "{name}");
            assert_eq!(progress[1].load(Ordering::Relaxed), stats.bytes, "{name}");
            assert!(stats.bytes > 0, "{name}");
            fs::remove_dir_all(dir).ok();
        }
    }

    #[test]
    fn link_targets_must_stay_inside_the_root() {
        let ok = |rel: &str, target: &str| {
            safe_link_target(Path::new(rel), target.as_bytes()).map(|t| t.target)
        };
        assert_eq!(
            ok("lib/libfoo.so", "libfoo.so.1"),
            Some(PathBuf::from("libfoo.so.1"))
        );
        assert_eq!(
            ok("a/b/link", "../c/real"),
            Some(PathBuf::from("../c/real"))
        );
        assert_eq!(ok("link", "./dir/real"), Some(PathBuf::from("./dir/real")));
        // 穿过的目录（相对解包根）：具名段后面还有段的前缀；`..` 退回去的不算新穿过。
        let via = |rel: &str, target: &str| {
            safe_link_target(Path::new(rel), target.as_bytes())
                .unwrap()
                .via
        };
        assert_eq!(via("lib/libfoo.so", "libfoo.so.1"), Vec::<PathBuf>::new());
        assert_eq!(
            via("a/b/link", "../c/d/real"),
            vec![PathBuf::from("a/c"), PathBuf::from("a/c/d")]
        );
        assert_eq!(
            via("hop", "engine/lib/up/../x"),
            vec![
                PathBuf::from("engine"),
                PathBuf::from("engine/lib"),
                PathBuf::from("engine/lib/up"),
            ]
        );
        for (rel, target) in [
            ("link", "../outside"),
            ("a/link", "../../outside"),
            ("a/link", "b/../../../outside"),
            ("link", "/etc/passwd"),
            ("link", "C:/Windows"),
            ("link", "a\\b"),
            ("link", ""),
            ("link", "."),
            ("a/link", ".."),
        ] {
            assert_eq!(ok(rel, target), None, "{rel} -> {target}");
        }
        assert_eq!(
            safe_link_target(Path::new("link"), &[0xff, 0xfe]),
            None,
            "非 UTF-8"
        );
        assert_eq!(
            safe_link_target(Path::new("link"), "a/".repeat(LINK_TARGET_MAX).as_bytes()),
            None,
            "过长"
        );
    }

    /// 一个「软件包」zip：可执行文件、普通文件、指向同目录文件的符号链接，外加 `extra` 里的
    /// 符号链接（名字 → 目标）与其后的文件条目。
    fn software_zip(dir: &Path, extra_links: &[(&str, &str)], extra_files: &[&str]) -> PathBuf {
        let archive = dir.join("package.zip");
        let mut w = zip::ZipWriter::new(File::create(&archive).unwrap());
        let plain = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        w.start_file("engine/run", plain.unix_permissions(0o755))
            .unwrap();
        w.write_all(b"#!/bin/sh\n").unwrap();
        w.start_file("engine/lib/libfoo.so.1", plain.unix_permissions(0o644))
            .unwrap();
        w.write_all(b"elf").unwrap();
        w.add_symlink("engine/lib/libfoo.so", "libfoo.so.1", plain)
            .unwrap();
        for (name, target) in extra_links {
            w.add_symlink(*name, *target, plain).unwrap();
        }
        for name in extra_files {
            w.start_file(*name, plain).unwrap();
            w.write_all(b"x").unwrap();
        }
        w.finish().unwrap();
        archive
    }

    #[cfg(unix)]
    fn software_opts<'a>() -> ExtractOptions<'a> {
        let mut o = opts(None);
        o.restore_unix_mode = true;
        o.restore_symlinks = true;
        o
    }

    #[test]
    fn imports_skip_symlinks_and_ignore_modes() {
        let dir = temp_dir("import_links");
        let archive = software_zip(&dir, &[], &[]);
        let out = dir.join("out");
        let stats = extract(&archive, &out, &opts(None)).unwrap();
        assert_eq!(stats.files, 2);
        assert!(out.join("engine/run").is_file());
        assert!(fs::symlink_metadata(out.join("engine/lib/libfoo.so")).is_err());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(out.join("engine/run"))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o111, 0, "导入链路不还原可执行位");
        }
        fs::remove_dir_all(dir).ok();
    }

    #[cfg(unix)]
    fn assert_software_layout(out: &Path) {
        use std::os::unix::fs::PermissionsExt;
        let mode = |rel: &str| fs::metadata(out.join(rel)).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode("engine/run"), 0o755);
        assert_eq!(mode("engine/lib/libfoo.so.1"), 0o644);
        let link = out.join("engine/lib/libfoo.so");
        assert!(
            fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(fs::read_link(&link).unwrap(), Path::new("libfoo.so.1"));
        assert_eq!(fs::read(&link).unwrap(), b"elf");
    }

    #[cfg(unix)]
    #[test]
    fn software_zip_keeps_exec_bits_and_symlinks() {
        let dir = temp_dir("software_zip");
        let archive = software_zip(&dir, &[], &[]);
        let out = dir.join("out");
        let stats = extract(&archive, &out, &software_opts()).unwrap();
        assert_eq!(stats.files, 3);
        assert_software_layout(&out);
        fs::remove_dir_all(dir).ok();
    }

    #[cfg(unix)]
    #[test]
    fn software_7z_keeps_exec_bits_and_symlinks() {
        use sevenz_rust2::{ArchiveEntry, ArchiveWriter};
        let dir = temp_dir("software_7z");
        let archive = dir.join("package.7z");
        let mut w = ArchiveWriter::create(&archive).unwrap();
        // p7zip 的 Unix 扩展：属性高 16 位放 st_mode，0x8000 是标记位。
        let unix = |name: &str, mode: u32| {
            let mut entry = ArchiveEntry::new_file(name);
            entry.has_windows_attributes = true;
            entry.windows_attributes = 0x8000 | (mode << 16);
            entry
        };
        w.push_archive_entry(unix("engine/run", 0o100755), Some(&b"#!/bin/sh\n"[..]))
            .unwrap();
        w.push_archive_entry(unix("engine/lib/libfoo.so.1", 0o100644), Some(&b"elf"[..]))
            .unwrap();
        w.push_archive_entry(
            unix("engine/lib/libfoo.so", 0o120777),
            Some(&b"libfoo.so.1"[..]),
        )
        .unwrap();
        w.finish().unwrap();

        let out = dir.join("out");
        let stats = extract(&archive, &out, &software_opts()).unwrap();
        assert_eq!(stats.files, 3);
        assert_software_layout(&out);

        let skipped = dir.join("skipped");
        assert_eq!(extract(&archive, &skipped, &opts(None)).unwrap().files, 2);
        assert!(fs::symlink_metadata(skipped.join("engine/lib/libfoo.so")).is_err());
        fs::remove_dir_all(dir).ok();
    }

    #[cfg(unix)]
    fn assert_unsafe(name: &str, links: &[(&str, &str)], files: &[&str]) {
        let dir = temp_dir(name);
        let archive = software_zip(&dir, links, files);
        assert_eq!(
            code(extract(&archive, &dir.join("out"), &software_opts())),
            Err(status::ARCHIVE_UNSAFE_ENTRY),
            "{name}"
        );
        assert!(!dir.join("evil.txt").exists(), "{name}");
        fs::remove_dir_all(&dir).ok();
    }

    #[cfg(unix)]
    #[test]
    fn software_package_links_resolve_inside_the_root() {
        // 链接目标按字面就越出解包根。
        assert_unsafe("link_escape", &[("engine/up", "../../outside")], &[]);

        // 每个链接按字面都不越界，但第二个穿过第一个：`up` 指到 `engine`，`hop` 实际指到根外。
        // 先建被穿过的、后建穿过它的。
        assert_unsafe(
            "link_chain",
            &[
                ("engine/lib/up", "../../engine"),
                ("hop", "engine/lib/up/../.."),
            ],
            &[],
        );
        // 反过来：先建穿过者（那时 `up` 还不存在），再把被穿过的位置建成链接。
        assert_unsafe(
            "link_chain_reversed",
            &[
                ("hop", "engine/lib/up/../.."),
                ("engine/lib/up", "../../engine"),
            ],
            &[],
        );

        // 链接合规（指向根内的目录），但之后的条目要沿它写。
        assert_unsafe(
            "link_through",
            &[("engine/data", "lib")],
            &["engine/data/evil.txt"],
        );

        // 顶替已建成的链接（名字写法不同、归一后同名：zip 写端不许字面重名）。
        assert_unsafe("link_replace", &[], &["engine/lib/./libfoo.so"]);

        // 合规的链接串照常建：`b -> a`、`c -> b`（指向链接本身不算穿过）。
        let dir = temp_dir("link_ok_chain");
        let archive = software_zip(&dir, &[("engine/b", "run"), ("engine/c", "b")], &[]);
        let out = dir.join("out");
        assert_eq!(extract(&archive, &out, &software_opts()).unwrap().files, 5);
        assert_eq!(fs::read(out.join("engine/c")).unwrap(), b"#!/bin/sh\n");
        fs::remove_dir_all(dir).ok();
    }
}
