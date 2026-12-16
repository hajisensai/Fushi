//! RAR / CBR（1.3–7.x）的探测与解包：纯 Rust 的 `rars`（Apache-2.0，按公开格式规格独立
//! 实现，不含 UnRAR 源码，所以能链进 GPL 本体），五端同一份，不再依赖外部 7-Zip 命令行。
//!
//! 覆盖：RAR 1.3 / 1.5–4.x（LZSS、PPMd、六种标准过滤器）/ 5.x / 7.x，固实包，加密（含加密
//! 文件名），RAR 自己的分卷（`name.part1.rar`…、`name.rar` + `name.r00`…）。分卷只认第一卷：
//! 给的是后续卷、或后面缺卷，报 [status::ARCHIVE_MISSING_VOLUME]。
//!
//! 不做：
//! - RAR 2.9–4.x 包里自带的非标准 RARVM 过滤器程序（包里带的任意字节码；现行 WinRAR / unrar
//!   同样不跑）→ [status::ARCHIVE_UNSUPPORTED]。
//! - 符号链接 / 硬链接 / 文件副本等重定向条目：一律跳过不写（zip / 7z 给软件包用的
//!   [super::extract_flags] 在 RAR 上不生效：没有用 RAR 发行的软件包）。
//!
//! 内存：解码器工作区与 RAR 5 / 7 字典都按 [RAR_MEMORY_LIMIT] 设上限（RAR 7 的字典最大能声明
//! 64 GiB，不可信的包不能让它照单分配），超了报 [status::ARCHIVE_TOO_LARGE]。

use std::cell::RefCell;
use std::fs::File;
use std::io::{self, Write};
use std::path::Path;
use std::rc::Rc;

use encoding_rs::Encoding;
use rars::{Archive, ArchiveMember, ArchiveReadOptions, ArchiveReader, ErrorKind};

use super::{ArchiveInfo, Meter, Sink, encryption, open_source, safe_relative_path};
use crate::status;
use fushi_ffi_core::FfiError;

/// 解码器工作区、RAR 5 / 7 字典各自的上限：与 7z 的 [super::SEVEN_Z_MEMORY_LIMIT_KB] 同值。
const RAR_MEMORY_LIMIT: u64 = 2 * 1024 * 1024 * 1024;

fn read_options(password: Option<&str>) -> ArchiveReadOptions<'_> {
    ArchiveReadOptions::with_optional_password(password.map(str::as_bytes))
        .with_max_reader_workspace_bytes(RAR_MEMORY_LIMIT)
        .with_max_rar50_dictionary_bytes(RAR_MEMORY_LIMIT)
}

/// 打开第一卷并按 RAR 自己的分卷命名接上其后各卷。外层 `Err` 是打不开源文件（状态码），
/// 内层是 RAR 解析结果（口令 / 缺卷 / 坏包由调用方按场合定性）。
///
/// `byte_split`：`path` 是按字节切出来的 `name.rar.001`（[super::open_source] 已拼成一个流）；
/// 拼出来的流在条目中间断掉、或没读到归档末尾就是缺卷。
fn open_set(
    path: &Path,
    byte_split: bool,
    password: Option<&str>,
) -> Result<Result<Vec<Archive>, rars::Error>, FfiError> {
    let options = read_options(password);
    let first = if byte_split {
        let reader = open_source(path)?.reader;
        match ArchiveReader::read_reader_with_options(reader, options) {
            Ok(archive) if archive.truncation().is_some() => Err(rars::Error::MissingVolume),
            Err(e) if e.kind() == ErrorKind::InvalidArchive => Err(rars::Error::MissingVolume),
            other => other,
        }
    } else {
        ArchiveReader::read_path_with_options(path, options)
    };
    let first = match first {
        Ok(first) => first,
        Err(e) => return Ok(Err(e)),
    };
    if first.is_volume() && first.is_first_volume() == Some(false) {
        return Ok(Err(rars::Error::MissingVolume));
    }
    let mut volumes = vec![first];
    // 末块说「后面还有」就必须找得到下一卷；RAR 1.3–2.0 的卷没有这个标记（None），按文件在不在定。
    while let Some(more) = next_volume_expected(&volumes) {
        let next = volumes[0]
            .volume_path(path, volumes.len())
            .filter(|p| p.is_file());
        match next {
            Some(next) => match ArchiveReader::read_path_with_options(&next, options) {
                Ok(volume) => volumes.push(volume),
                Err(e) => return Ok(Err(e)),
            },
            None if more => return Ok(Err(rars::Error::MissingVolume)),
            None => break,
        }
    }
    Ok(Ok(volumes))
}

/// 最后一卷之后还要不要找下一卷：`None` = 到头了；`Some(true)` = 头里写明后面还有；
/// `Some(false)` = 头里没写（老格式），有文件就接。
fn next_volume_expected(volumes: &[Archive]) -> Option<bool> {
    let last = volumes.last()?;
    if !last.is_volume() {
        return None;
    }
    match last.has_next_volume() {
        Some(false) => None,
        Some(true) => Some(true),
        None => Some(false),
    }
}

/// `rars` 的错误 → 状态码 + 带上原文的原因。`encrypted`：这个包有加密（条目表或内容），校验和
/// 不对 / 解出来是乱码按口令错误算（RAR 3 / 4 没有口令校验值，错口令只能从 CRC 看出来）。
fn rar_status(e: rars::Error, encrypted: bool) -> FfiError {
    let code = match e.root_cause() {
        rars::Error::MissingVolume | rars::Error::VolumeOutOfOrder => {
            status::ARCHIVE_MISSING_VOLUME
        }
        _ => match e.kind() {
            ErrorKind::PasswordRequired => status::ARCHIVE_PASSWORD_REQUIRED,
            ErrorKind::BadPassword => status::ARCHIVE_WRONG_PASSWORD,
            ErrorKind::ResourceLimit => status::ARCHIVE_TOO_LARGE,
            ErrorKind::UnsupportedFormat | ErrorKind::UnsupportedFeature => {
                status::ARCHIVE_UNSUPPORTED
            }
            ErrorKind::Cancelled => status::CANCELLED,
            ErrorKind::Io => status::IO_ERROR,
            _ if encrypted => status::ARCHIVE_WRONG_PASSWORD,
            _ => status::BAD_INPUT,
        },
    };
    FfiError::new(code, format!("rar: {e}"))
}

/// 条目表加密（`-hp`）：不给口令打开时要口令。
fn headers_encrypted(path: &Path, byte_split: bool) -> bool {
    matches!(
        open_set(path, byte_split, None),
        Ok(Err(e)) if e.kind() == ErrorKind::PasswordRequired
    )
}

/// 条目名解码：RAR 5 / 7 与带 Unicode 名的 RAR 3 / 4 条目是 UTF-8；其余（老式日文包的
/// Shift_JIS 等）整批交 [crate::legacy_text] 判一个编码，判不出就按 UTF-8 宽松解。
struct Names {
    legacy: Option<&'static Encoding>,
}

impl Names {
    fn detect(members: &[ArchiveMember]) -> Self {
        let legacy: Vec<&[u8]> = members
            .iter()
            .filter(|m| !m.name_is_unicode() && std::str::from_utf8(&m.meta.name).is_err())
            .map(|m| m.meta.name.as_slice())
            .collect();
        Self {
            legacy: crate::legacy_text::decode_batch(&legacy).map(|(encoding, _)| encoding),
        }
    }

    fn decode(&self, raw: &[u8], unicode: bool) -> String {
        match (std::str::from_utf8(raw), self.legacy) {
            (Ok(name), _) => name.to_owned(),
            (Err(_), Some(encoding)) if !unicode => {
                encoding.decode_without_bom_handling(raw).0.into_owned()
            }
            (Err(_), _) => String::from_utf8_lossy(raw).into_owned(),
        }
    }
}

/// 是会写出来的文件（不是目录，也不是链接 / 副本这类重定向）。
fn is_file(member: &ArchiveMember) -> bool {
    !member.meta.is_directory && !member.meta.is_redirection
}

/// 探测：填加密情况、文件条目数、声明的解出总字节数。
pub(super) fn probe(path: &Path, byte_split: bool, info: &mut ArchiveInfo) -> Result<(), FfiError> {
    let volumes = match open_set(path, byte_split, None)? {
        Ok(volumes) => volumes,
        Err(e) if e.kind() == ErrorKind::PasswordRequired => {
            info.encryption = encryption::HEADERS;
            return Ok(());
        }
        Err(e) => return Err(rar_status(e, false)),
    };
    let members = rars::volume_members(&volumes).map_err(|e| rar_status(e, false))?;
    for member in &members {
        if member.meta.is_encrypted {
            info.encryption = encryption::ENTRIES;
        }
        if is_file(member) {
            info.entry_count += 1;
            info.unpacked_size = info.unpacked_size.saturating_add(member.meta.unpacked_size);
        }
    }
    Ok(())
}

/// 文件条目的名字（归档内顺序）。条目表加密 → `Err(ARCHIVE_PASSWORD_REQUIRED)`。
pub(super) fn entry_names(path: &Path, byte_split: bool) -> Result<Vec<String>, FfiError> {
    let volumes = open_set(path, byte_split, None)?.map_err(|e| rar_status(e, false))?;
    let members = rars::volume_members(&volumes).map_err(|e| rar_status(e, false))?;
    let names = Names::detect(&members);
    Ok(members
        .iter()
        .filter(|member| is_file(member))
        .map(|member| names.decode(&member.meta.name, member.name_is_unicode()))
        .collect())
}

/// 一个条目的写出端：按实际写出量过 [Meter]，落盘失败 / 超限把状态码记进 `failure`
/// （`rars` 只看得到 `io::Error`，真正的原因由 [extract] 从这里取回）。
struct EntryWriter {
    file: File,
    meter: Rc<Meter>,
    failure: Rc<RefCell<Option<FfiError>>>,
}

impl EntryWriter {
    fn fail(&self, error: FfiError) -> io::Error {
        *self.failure.borrow_mut() = Some(error);
        io::Error::other("archive extraction aborted")
    }
}

impl Write for EntryWriter {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if let Err(limit) = self.meter.add_bytes(buf.len()) {
            return Err(self.fail(limit));
        }
        match self.file.write_all(buf) {
            Ok(()) => Ok(buf.len()),
            Err(e) => Err(self.fail(FfiError::io("write archive entry", e))),
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file
            .flush()
            .map_err(|e| self.fail(FfiError::io("write archive entry", e)))
    }
}

/// 解包进 `sink`。取消标志在每个条目开写前查一次（`rars` 的写出端要求 `'static`，借不到
/// 调用方的标志，所以条目内部不再逐块查）。
pub(super) fn extract(
    path: &Path,
    byte_split: bool,
    password: Option<&str>,
    sink: &Sink<'_>,
) -> Result<(), FfiError> {
    let volumes = match open_set(path, byte_split, password)? {
        Ok(volumes) => volumes,
        // 条目表加密的包：错口令解出来的条目表是乱码，报什么错都有可能。
        Err(e) => {
            return Err(rar_status(
                e,
                password.is_some() && headers_encrypted(path, byte_split),
            ));
        }
    };
    let encrypted_headers = volumes[0].has_encrypted_headers();
    let members = rars::volume_members(&volumes).map_err(|e| rar_status(e, encrypted_headers))?;
    let names = Names::detect(&members);
    // 先整包过一遍路径与加密：不安全的包、缺口令的包一个文件都不写。
    for member in &members {
        let name = names.decode(&member.meta.name, member.name_is_unicode());
        safe_relative_path(&name).ok_or_else(|| FfiError::from(status::ARCHIVE_UNSAFE_ENTRY))?;
    }
    let encrypted = encrypted_headers || members.iter().any(|m| m.meta.is_encrypted);
    if encrypted && password.is_none() {
        return Err(status::ARCHIVE_PASSWORD_REQUIRED.into());
    }
    let failure: Rc<RefCell<Option<FfiError>>> = Rc::default();
    let result = rars::extract_volumes_to_with_options(
        &volumes,
        read_options(password),
        |meta| -> rars::Result<Box<dyn Write>> {
            if meta.is_directory {
                return Ok(Box::new(io::sink()));
            }
            let name = names.decode(&meta.name, meta.name_is_unicode);
            // 过滤掉的条目照样要解码（固实包后面的条目靠它的历史），只是不落盘、不计数。
            let opened = sink
                .admit(&name)
                .and_then(|rel| rel.map(|rel| sink.create(&rel)).transpose());
            match opened {
                Ok(Some(file)) => Ok(Box::new(EntryWriter {
                    file,
                    meter: Rc::clone(&sink.meter),
                    failure: Rc::clone(&failure),
                })),
                Ok(None) => Ok(Box::new(io::sink())),
                Err(error) => {
                    *failure.borrow_mut() = Some(error);
                    Err(rars::Error::Cancelled)
                }
            }
        },
    );
    if let Some(error) = failure.borrow_mut().take() {
        return Err(error);
    }
    result.map_err(|e| rar_status(e, encrypted))
}

#[cfg(test)]
mod tests {
    use super::super::{
        ExtractOptions, encryption, entry_names, extract, ffc_archive_entry_names, format, probe,
    };
    use crate::status;
    use fushi_ffi_core::FfiError;
    use std::fs;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::AtomicU32;

    /// 夹具来源见 `packages/fushi_compute/test/fixtures/archive/rar/README.md`（真实 RAR 3.00 /
    /// 3.93 / 4.20 / 7.x 打的包）。
    fn fixture(name: &str) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/fushi_compute/test/fixtures/archive/rar")
            .join(name)
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ffc_rar_{tag}_{}_{}",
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

    fn code<T>(r: Result<T, FfiError>) -> Result<T, i32> {
        r.map_err(|e| e.status)
    }

    const HELLO_RAR3: &str = "Hello, RAR 3.x fixture world.\n";
    const HELLO_RAR5: &str = "Hello, RAR 5.0 fixture world.\n";

    #[test]
    fn probe_reports_encryption_entries_and_sizes() {
        let cases = [
            ("compressed_text_rar300.rar", encryption::NONE, 1, 2400),
            ("ppmd_lorem_rar300.rar", encryption::NONE, 1, 130_048),
            ("solid_rar300.rar", encryption::NONE, 3, 65_575),
            ("m3_default.rar", encryption::NONE, 1, 65_536),
            ("rar723_unix_defaults.rar", encryption::NONE, 2, 4998),
            ("rar4_password.rar", encryption::ENTRIES, 1, 6),
            ("password_aes.rar", encryption::ENTRIES, 1, 30),
            ("rar4_header_encrypted.rar", encryption::HEADERS, 0, 0),
            ("header_encrypted.rar", encryption::HEADERS, 0, 0),
            // 分卷按整套算；链接 / 副本不算文件。
            ("multivol.part1.rar", encryption::NONE, 1, 4096),
            ("multivol_oldnaming_rar300.rar", encryption::NONE, 1, 65_536),
            ("flat_links.rar", encryption::NONE, 2, 13),
        ];
        for (name, enc, count, size) in cases {
            let info = probe(&fixture(name)).unwrap();
            assert_eq!(info.format, format::RAR, "{name}");
            assert_eq!(info.encryption, enc, "{name}");
            assert_eq!(info.entry_count, count, "{name}");
            assert_eq!(info.unpacked_size, size, "{name}");
        }
    }

    /// RAR 3（LZSS / PPMd / 固实）、RAR 5、RAR 7 各解一遍；内容由 `rars` 按包里的 CRC /
    /// BLAKE2 校验过，这里再对已知明文。
    #[test]
    fn plain_archives_of_every_generation_extract() {
        let dir = temp_dir("plain");
        let stats = extract(&fixture("compressed_text_rar300.rar"), &dir, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (1, 2400));
        assert!(
            fs::read_to_string(dir.join("text.txt"))
                .unwrap()
                .starts_with(HELLO_RAR3)
        );

        let stats = extract(&fixture("ppmd_lorem_rar300.rar"), &dir, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (1, 130_048));
        assert!(
            fs::read_to_string(dir.join("lorem_127k.txt"))
                .unwrap()
                .starts_with("incididunt ut ipsum sed dolore")
        );

        let stats = extract(&fixture("solid_rar300.rar"), &dir, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (3, 65_575));
        assert_eq!(
            fs::read_to_string(dir.join("hello.txt")).unwrap(),
            HELLO_RAR3
        );
        assert_eq!(
            fs::read_to_string(dir.join("tiny.txt")).unwrap(),
            "AAAAAAAA\n"
        );
        assert_eq!(
            fs::metadata(dir.join("bigtext_64k.bin")).unwrap().len(),
            65_536
        );

        let out = dir.join("rar5");
        let stats = extract(&fixture("m3_default.rar"), &out, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (1, 65_536));
        assert!(
            fs::read(out.join("bigtext_64k.bin"))
                .unwrap()
                .starts_with(b"amet dolor sed sit")
        );

        let stats = extract(&fixture("rar723_unix_defaults.rar"), &out, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (2, 4998));
        assert!(
            fs::read_to_string(out.join("first.txt"))
                .unwrap()
                .starts_with("member header open record")
        );
        assert_eq!(fs::metadata(out.join("second.txt")).unwrap().len(), 1999);
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn encrypted_archives_need_password_then_reject_wrong_then_accept_right() {
        let cases = [
            ("rar4_password.rar", "password", "file1.txt", "file1\n"),
            (
                "rar4_header_encrypted.rar",
                "password",
                "file1.txt",
                "file1\n",
            ),
            ("password_aes.rar", "password", "hello.txt", HELLO_RAR5),
            ("header_encrypted.rar", "password", "hello.txt", HELLO_RAR5),
        ];
        for (name, password, member, text) in cases {
            let dir = temp_dir("enc");
            assert_eq!(
                code(extract(&fixture(name), &dir, &opts(None))),
                Err(status::ARCHIVE_PASSWORD_REQUIRED),
                "{name} 无口令"
            );
            assert!(!dir.join(member).exists(), "{name} 无口令不该写文件");
            let wrong = temp_dir("wrong");
            assert_eq!(
                code(extract(&fixture(name), &wrong, &opts(Some("not-it")))),
                Err(status::ARCHIVE_WRONG_PASSWORD),
                "{name} 错口令"
            );
            let stats = extract(&fixture(name), &dir, &opts(Some(password))).unwrap();
            assert_eq!(stats.files, 1, "{name}");
            assert_eq!(
                fs::read_to_string(dir.join(member)).unwrap(),
                text,
                "{name}"
            );
            fs::remove_dir_all(dir).ok();
            fs::remove_dir_all(wrong).ok();
        }
    }

    /// 一个包里混着不加密与加密条目、带 RAR 4 的 Unicode 名（WinRAR 4.20 打的包）。
    #[test]
    fn mixed_encryption_and_unicode_names() {
        let path = fixture("rar4_mixed_visible_names_password.rar");
        assert_eq!(
            entry_names(&path).unwrap(),
            ["1File.txt", "2中文.txt", "3Sec.txt"]
        );
        let dir = temp_dir("mixed");
        let stats = extract(&path, &dir, &opts(Some("known-pass"))).unwrap();
        assert_eq!(stats.files, 3);
        assert_eq!(fs::read_to_string(dir.join("1File.txt")).unwrap(), "1File");
        assert!(dir.join("2中文.txt").is_file());
        assert_eq!(
            fs::read_to_string(dir.join("3Sec.txt")).unwrap(),
            "known encrypted ascii payload\n"
        );
        fs::remove_dir_all(dir).ok();
    }

    /// RAR 自己的分卷：RAR 5 的 `.partN.rar`、RAR 3 的 `.partNN.rar` 与老式 `.rar` + `.r00`。
    const VOLUME_SETS: [(&[&str], &str, u64); 3] = [
        (
            &[
                "multivol.part1.rar",
                "multivol.part2.rar",
                "multivol.part3.rar",
            ],
            "random_4k.bin",
            4096,
        ),
        (
            &[
                "multivol_newnaming_rar300.part01.rar",
                "multivol_newnaming_rar300.part02.rar",
            ],
            "bigtext_64k.bin",
            65_536,
        ),
        (
            &[
                "multivol_oldnaming_rar300.rar",
                "multivol_oldnaming_rar300.r00",
            ],
            "bigtext_64k.bin",
            65_536,
        ),
    ];

    #[test]
    fn rar_volume_sets_extract_from_the_first_volume() {
        for (volumes, member, size) in VOLUME_SETS {
            let dir = temp_dir("vol");
            let stats = extract(&fixture(volumes[0]), &dir, &opts(None)).unwrap();
            assert_eq!((stats.files, stats.bytes), (1, size), "{}", volumes[0]);
            assert_eq!(fs::metadata(dir.join(member)).unwrap().len(), size);
            fs::remove_dir_all(dir).ok();
        }
    }

    #[test]
    fn rar_volume_sets_need_the_first_volume_and_every_part() {
        for (volumes, _, _) in VOLUME_SETS {
            let src = temp_dir("vol_src");
            for name in volumes {
                fs::copy(fixture(name), src.join(name)).unwrap();
            }
            let out = temp_dir("vol_out");
            let last = src.join(volumes[volumes.len() - 1]);
            assert_eq!(
                code(probe(&last).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{} 给了后续卷",
                volumes[0]
            );
            assert_eq!(
                code(extract(&last, &out, &opts(None)).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{} 给了后续卷",
                volumes[0]
            );
            fs::remove_file(&last).unwrap();
            let first = src.join(volumes[0]);
            assert_eq!(
                code(probe(&first).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{} 缺最后一卷",
                volumes[0]
            );
            assert_eq!(
                code(extract(&first, &out, &opts(None)).map(|_| ())),
                Err(status::ARCHIVE_MISSING_VOLUME),
                "{} 缺最后一卷",
                volumes[0]
            );
            fs::remove_dir_all(src).ok();
            fs::remove_dir_all(out).ok();
        }
    }

    /// 按字节切出来的 `name.rar.001`…（7-Zip「分卷」的切法）与 7z / zip 一样拼起来解。
    #[test]
    fn byte_split_rar_is_joined_and_missing_parts_are_reported() {
        let src = temp_dir("split_src");
        let bytes = fs::read(fixture("solid_rar300.rar")).unwrap();
        let chunk = bytes.len().div_ceil(3);
        let parts: Vec<PathBuf> = bytes
            .chunks(chunk)
            .enumerate()
            .map(|(i, part)| {
                let path = src.join(format!("solid.rar.{:03}", i + 1));
                fs::write(&path, part).unwrap();
                path
            })
            .collect();
        let whole = probe(&fixture("solid_rar300.rar")).unwrap();
        let split = probe(&parts[0]).unwrap();
        assert_eq!(split.format, format::RAR);
        assert_eq!(split.entry_count, whole.entry_count);
        assert_eq!(split.fingerprint, whole.fingerprint);
        let out = temp_dir("split_out");
        let stats = extract(&parts[0], &out, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (3, 65_575));
        fs::remove_file(&parts[2]).unwrap();
        assert_eq!(
            code(probe(&parts[0]).map(|_| ())),
            Err(status::ARCHIVE_MISSING_VOLUME)
        );
        assert_eq!(
            code(extract(&parts[0], &out, &opts(None)).map(|_| ())),
            Err(status::ARCHIVE_MISSING_VOLUME)
        );
        fs::remove_dir_all(src).ok();
        fs::remove_dir_all(out).ok();
    }

    /// 硬链接 / 文件副本 / 符号链接（含指向 `/etc/hosts` 与 `../` 的）一律不写，普通文件照解。
    #[test]
    fn links_and_copies_are_skipped() {
        let dir = temp_dir("links");
        let stats = extract(&fixture("flat_links.rar"), &dir, &opts(None)).unwrap();
        assert_eq!((stats.files, stats.bytes), (2, 13));
        assert_eq!(
            fs::read_to_string(dir.join("local.txt")).unwrap(),
            "local\n"
        );
        assert_eq!(
            fs::read_to_string(dir.join("c").join("target.txt")).unwrap(),
            "target\n"
        );
        assert!(!dir.join("a").exists());
        assert!(!dir.join("b").exists());
        fs::remove_dir_all(dir).ok();
    }

    /// RAR 7.23 打的包，条目头声明 4224 MiB 字典：不照单分配，报超限。
    #[test]
    fn oversized_dictionary_is_refused() {
        let dir = temp_dir("dict");
        assert_eq!(
            code(extract(
                &fixture("rar723_rar5_compat_solid.rar"),
                &dir,
                &opts(None)
            )),
            Err(status::ARCHIVE_TOO_LARGE)
        );
        assert!(!dir.join("first.txt").exists());
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn include_filter_limits_and_cancel() {
        let path = fixture("solid_rar300.rar");
        // 固实包里过滤掉的条目照样要解码，后面的条目才解得对。
        let dir = temp_dir("filter");
        let mut o = opts(None);
        o.include_extensions = vec![".bin".into()];
        let stats = extract(&path, &dir, &o).unwrap();
        assert_eq!((stats.files, stats.bytes), (1, 65_536));
        assert!(!dir.join("hello.txt").exists());
        assert!(
            fs::read(dir.join("bigtext_64k.bin"))
                .unwrap()
                .starts_with(b"amet dolor sed sit")
        );
        fs::remove_dir_all(&dir).ok();

        let dir = temp_dir("limit");
        let mut o = opts(None);
        o.max_entries = 2;
        assert_eq!(
            code(extract(&path, &dir, &o)),
            Err(status::ARCHIVE_TOO_LARGE)
        );
        let mut o = opts(None);
        o.max_total_bytes = 100;
        assert_eq!(
            code(extract(&path, &dir, &o)),
            Err(status::ARCHIVE_TOO_LARGE)
        );
        // 超限的那一块不落盘：第三个文件（64 KiB）一个字节都没写进去。
        assert_eq!(fs::metadata(dir.join("bigtext_64k.bin")).unwrap().len(), 0);

        let flag = AtomicU32::new(1);
        let mut o = opts(None);
        o.cancel = Some(&flag);
        assert_eq!(code(extract(&path, &dir, &o)), Err(status::CANCELLED));
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn entry_names_cover_every_format_and_refuse_encrypted_listings() {
        let other = |name: &str| fixture("..").join(name);
        let mut zip = entry_names(&other("plain.zip")).unwrap();
        let mut seven = entry_names(&other("plain.7z")).unwrap();
        zip.sort();
        seven.sort();
        assert_eq!(zip.len(), 4);
        assert_eq!(zip, seven);
        assert!(zip.iter().all(|name| name.starts_with("卷1/")), "{zip:?}");
        assert_eq!(
            entry_names(&fixture("solid_rar300.rar")).unwrap(),
            ["hello.txt", "tiny.txt", "bigtext_64k.bin"]
        );
        // 链接不列，目录不列。
        assert_eq!(
            entry_names(&fixture("flat_links.rar")).unwrap(),
            ["c/target.txt", "local.txt"]
        );
        for encrypted in [
            other("header_encrypted.7z"),
            fixture("header_encrypted.rar"),
            fixture("rar4_header_encrypted.rar"),
        ] {
            assert_eq!(
                code(entry_names(&encrypted)),
                Err(status::ARCHIVE_PASSWORD_REQUIRED),
                "{}",
                encrypted.display()
            );
        }
        let dir = temp_dir("names");
        let junk = dir.join("not.rar");
        fs::write(&junk, b"hello, not an archive").unwrap();
        assert_eq!(code(entry_names(&junk)), Err(status::ARCHIVE_UNSUPPORTED));
        fs::remove_dir_all(dir).ok();
    }

    #[test]
    fn ffi_entry_names_roundtrip() {
        let path = fixture("rar4_mixed_visible_names_password.rar");
        let path_s = path.to_str().unwrap();
        let mut ptr: *mut u8 = std::ptr::null_mut();
        let mut len = 0usize;
        let rc =
            unsafe { ffc_archive_entry_names(path_s.as_ptr(), path_s.len(), &mut ptr, &mut len) };
        assert_eq!(rc, status::OK);
        let out = unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec();
        unsafe { crate::ffc_free_bytes(ptr, len) };
        let u32_at = |i: usize| u32::from_le_bytes(out[i..i + 4].try_into().unwrap()) as usize;
        let count = u32_at(0);
        assert_eq!(count, 3);
        let base = 4 + 4 * (count + 1);
        let names: Vec<&str> = (0..count)
            .map(|i| {
                std::str::from_utf8(&out[base + u32_at(4 + 4 * i)..base + u32_at(8 + 4 * i)])
                    .unwrap()
            })
            .collect();
        assert_eq!(names, ["1File.txt", "2中文.txt", "3Sec.txt"]);

        let locked = fixture("header_encrypted.rar");
        let locked_s = locked.to_str().unwrap();
        let rc = unsafe {
            ffc_archive_entry_names(locked_s.as_ptr(), locked_s.len(), &mut ptr, &mut len)
        };
        assert_eq!(rc, status::ARCHIVE_PASSWORD_REQUIRED);
        assert!(ptr.is_null());
    }

    /// 只有魔数的截断文件：认得出是 RAR，条目表坏 → BAD_INPUT（与 zip / 7z 的坏包同一口径）。
    #[test]
    fn truncated_rar_is_bad_input() {
        let dir = temp_dir("cut");
        let path = dir.join("x.rar");
        fs::write(&path, b"Rar!\x1A\x07\x01\x00rest").unwrap();
        assert_eq!(code(probe(&path).map(|_| ())), Err(status::BAD_INPUT));
        assert_eq!(
            code(extract(&path, &dir.join("out"), &opts(None)).map(|_| ())),
            Err(status::BAD_INPUT)
        );
        fs::remove_dir_all(dir).ok();
    }
}
