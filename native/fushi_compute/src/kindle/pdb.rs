//! PalmDB 容器与 record 0 的头部（PalmDOC / MOBI / EXTH）。
//!
//! 输入不可信：记录偏移必须单调、不越过文件尾，单条记录按需读（不整本进内存），所有字段都带界读取。

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use encoding_rs::Encoding;
use fushi_ffi_core::FfiError;

use crate::status;

/// 「没有这条索引」。
pub const NULL_INDEX: u32 = 0xFFFF_FFFF;
/// 单条记录的读取上限：高清漫画页也只有几 MB，超过它的只可能是坏文件。
const MAX_RECORD_BYTES: u64 = 256 * 1024 * 1024;
/// 书头记录的读取上限（真实文件几 KB 到几十 KB）。
const MAX_HEADER_BYTES: u64 = 1024 * 1024;
/// EXTH 条目数上限（真实文件几十条）。
const MAX_EXTH_ITEMS: u32 = 4096;
/// 元数据里一个字段最多留多少个字符，超出的截掉。书名要写进每一章的 `<title>`，单独收紧。
const MAX_FIELD_CHARS: usize = 16 * 1024;
const MAX_TITLE_CHARS: usize = 1024;

pub fn corrupt(message: impl Into<String>) -> FfiError {
    FfiError::bad_input(message)
}

pub fn encrypted() -> FfiError {
    FfiError::new(
        status::KINDLE_ENCRYPTED,
        "the book is protected with DRM and cannot be opened",
    )
}

pub fn unsupported(message: impl Into<String>) -> FfiError {
    FfiError::new(status::KINDLE_UNSUPPORTED, message)
}

pub fn too_large(message: impl Into<String>) -> FfiError {
    FfiError::new(status::KINDLE_TOO_LARGE, message)
}

pub fn be16(data: &[u8], at: usize) -> Option<u16> {
    let b = data.get(at..at.checked_add(2)?)?;
    Some(u16::from_be_bytes([b[0], b[1]]))
}

pub fn be32(data: &[u8], at: usize) -> Option<u32> {
    let b = data.get(at..at.checked_add(4)?)?;
    Some(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
}

/// 打开的 PalmDB：只记偏移表，记录按需读。
pub struct Pdb {
    file: File,
    /// 各记录起点，末尾多一个文件长度。
    offsets: Vec<u64>,
}

impl Pdb {
    pub fn open(path: &Path) -> Result<Self, FfiError> {
        let mut file = File::open(path).map_err(|e| FfiError::io("open kindle book", e))?;
        let len = file
            .metadata()
            .map_err(|e| FfiError::io("stat kindle book", e))?
            .len();
        let mut head = Vec::with_capacity(78);
        (&mut file)
            .take(78)
            .read_to_end(&mut head)
            .map_err(|e| FfiError::io("read kindle book", e))?;
        // MOBI 容器的开头 32 字节是库名（取自书名），可以恰好是 `CONT…` / `TPZ…`：先认容器标志。
        if !head
            .get(60..68)
            .is_some_and(|t| t.eq_ignore_ascii_case(b"BOOKMOBI"))
        {
            // 顺着扩展名来、但不是 MOBI 容器的几种：把「有加密」与「没做这种格式」分清楚再报。
            return Err(if head.starts_with(b"\xeaDRMION\xee") {
                encrypted()
            } else if head.starts_with(b"TPZ") {
                unsupported("Topaz books are not supported")
            } else if head.starts_with(b"CONT") {
                unsupported("KFX books are not supported")
            } else if head.len() < 78 {
                corrupt("not a Kindle book: file is too short")
            } else {
                unsupported("not a MOBI / AZW3 file")
            });
        }
        if head.len() < 78 {
            return Err(corrupt("not a Kindle book: file is too short"));
        }
        let count = be16(&head, 76).unwrap_or(0) as usize;
        if count == 0 {
            return Err(corrupt("the book has no records"));
        }
        let mut table = vec![0u8; count * 8];
        file.read_exact(&mut table)
            .map_err(|_| corrupt("record table is truncated"))?;
        let mut offsets = Vec::with_capacity(count + 1);
        let mut previous = 78 + table.len() as u64;
        for i in 0..count {
            let offset = u64::from(be32(&table, i * 8).unwrap_or(0));
            if offset < previous || offset > len {
                return Err(corrupt(format!(
                    "record {i} is outside the file (truncated or damaged)"
                )));
            }
            offsets.push(offset);
            previous = offset;
        }
        offsets.push(len);
        Ok(Self { file, offsets })
    }

    pub fn len(&self) -> usize {
        self.offsets.len() - 1
    }

    /// 读第 [index] 条记录的前 [limit] 字节。
    fn read(&mut self, index: usize, limit: u64) -> Result<Vec<u8>, FfiError> {
        if index >= self.len() {
            return Err(corrupt(format!("record {index} does not exist")));
        }
        let start = self.offsets[index];
        let size = self.offsets[index + 1] - start;
        let want = size.min(limit);
        if want > MAX_RECORD_BYTES {
            return Err(too_large(format!("record {index} has {size} bytes")));
        }
        self.file
            .seek(SeekFrom::Start(start))
            .map_err(|e| FfiError::io("seek kindle book", e))?;
        let mut out = vec![0u8; want as usize];
        self.file
            .read_exact(&mut out)
            .map_err(|e| FfiError::io("read kindle book", e))?;
        Ok(out)
    }

    pub fn record(&mut self, index: usize) -> Result<Vec<u8>, FfiError> {
        self.read(index, u64::MAX)
    }

    /// 只读开头几个字节（认资源类型用，不把整张图读进来）。
    pub fn record_head(&mut self, index: usize, bytes: u64) -> Result<Vec<u8>, FfiError> {
        self.read(index, bytes)
    }

    pub fn record_len(&self, index: usize) -> u64 {
        match (self.offsets.get(index), self.offsets.get(index + 1)) {
            (Some(a), Some(b)) => b - a,
            _ => 0,
        }
    }
}

/// EXTH 里用得到的字段。
#[derive(Debug, Default, Clone)]
pub struct Exth {
    pub authors: Vec<String>,
    pub publisher: Option<String>,
    pub description: Option<String>,
    pub isbn: Option<String>,
    pub subjects: Vec<String>,
    pub published: Option<String>,
    pub title: Option<String>,
    pub language: Option<String>,
    pub fixed_layout: bool,
    pub primary_writing_mode: Option<String>,
    pub page_progression: Option<String>,
    /// 封面在资源表里的下标（0 起）。
    pub cover_offset: Option<u32>,
    /// 混合文件里 KF8 那一半的 record 0。
    pub kf8_header: Option<u32>,
}

/// 一份书头（KF7 或 KF8 那一半的 record 0）。记录号已加上 [Header::base]，都是文件内的绝对下标。
#[derive(Debug, Clone)]
pub struct Header {
    /// 这份书头所在的记录号（KF7 / 单独的 KF8 是 0，混合文件里的 KF8 是分界之后那条）。
    pub base: usize,
    pub compression: u16,
    pub text_length: u32,
    pub text_records: usize,
    pub encryption: u16,
    pub encoding: &'static Encoding,
    pub version: u32,
    pub extra_flags: u16,
    pub title: Option<String>,
    pub locale: u32,
    pub first_resource: Option<usize>,
    pub huff: Option<(usize, usize)>,
    pub ncx: Option<usize>,
    pub fragments: Option<usize>,
    pub skeletons: Option<usize>,
    pub fdst: Option<usize>,
    pub exth: Exth,
}

/// 代码页 → 编码。没登记的按 windows-1252（MOBI 的缺省）。
fn encoding_for(codepage: u32) -> &'static Encoding {
    match codepage {
        65001 => encoding_rs::UTF_8,
        932 => encoding_rs::SHIFT_JIS,
        936 => encoding_rs::GBK,
        949 => encoding_rs::EUC_KR,
        950 => encoding_rs::BIG5,
        1250 => encoding_rs::WINDOWS_1250,
        1251 => encoding_rs::WINDOWS_1251,
        _ => encoding_rs::WINDOWS_1252,
    }
}

/// 解码一段文字。不做 BOM 嗅探：编码以书头为准。
pub fn decode(encoding: &'static Encoding, bytes: &[u8]) -> String {
    encoding.decode_without_bom_handling(bytes).0.into_owned()
}

fn clean(text: &str, max_chars: usize) -> Option<String> {
    let cleaned: String = text
        .trim_start()
        .chars()
        .take(max_chars)
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let trimmed = cleaned.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

impl Header {
    pub fn parse(pdb: &mut Pdb, base: usize) -> Result<Self, FfiError> {
        let raw = pdb.record_head(base, MAX_HEADER_BYTES)?;
        if raw.len() < 0x84 || &raw[16..20] != b"MOBI" {
            return Err(corrupt("the book header is missing"));
        }
        let long = |at: usize| be32(&raw, at).unwrap_or(NULL_INDEX);
        let header_len = long(0x14) as usize;
        let encoding = encoding_for(long(0x1C));
        let version = long(0x24);
        // 索引类字段：缺字段 / 0xFFFFFFFF / 越界都当没有；给出的一律换成绝对记录号。
        let total = pdb.len();
        let index = |at: usize| -> Option<usize> {
            // 字段要在书头声明的长度之内，否则读到的是后面 EXTH 的字节。
            if at + 4 > header_len.saturating_add(16) {
                return None;
            }
            let value = be32(&raw, at)?;
            if value == NULL_INDEX {
                return None;
            }
            let absolute = base.checked_add(value as usize)?;
            (absolute < total).then_some(absolute)
        };
        let is_kf8 = version == 8;
        let title = {
            let at = long(0x54) as usize;
            let len = long(0x58) as usize;
            at.checked_add(len)
                .and_then(|end| raw.get(at..end))
                .and_then(|bytes| clean(&decode(encoding, bytes), MAX_TITLE_CHARS))
        };
        let exth = if long(0x80) & 0x40 != 0 {
            raw.get(16usize.saturating_add(header_len)..)
                .map(|data| parse_exth(data, encoding))
                .unwrap_or_default()
        } else {
            Exth::default()
        };
        let huff_count = long(0x74) as usize;
        let compression = be16(&raw, 0).unwrap_or(0);
        Ok(Self {
            base,
            compression,
            text_length: long(4),
            text_records: usize::from(be16(&raw, 8).unwrap_or(0)),
            encryption: be16(&raw, 12).unwrap_or(0),
            encoding,
            version,
            extra_flags: if header_len >= 0xE4 {
                be16(&raw, 0xF2).unwrap_or(0)
            } else {
                0
            },
            title,
            locale: long(0x5C),
            first_resource: index(0x6C),
            huff: index(0x70)
                .filter(|_| huff_count > 0 && huff_count != NULL_INDEX as usize)
                .map(|at| (at, huff_count)),
            ncx: index(0xF4),
            fragments: index(0xF8).filter(|_| is_kf8),
            skeletons: index(0xFC).filter(|_| is_kf8),
            // 只有一段流时 FDST 记录号可能是垃圾值。
            fdst: index(0xC0).filter(|_| is_kf8 && long(0xC4) > 1 && long(0xC4) != NULL_INDEX),
            exth,
        })
    }

    pub fn is_kf8(&self) -> bool {
        self.version == 8 && self.skeletons.is_some()
    }

    /// 书名：EXTH 的更新后书名优先（书头里那个可能是截断的）。
    pub fn display_title(&self) -> Option<&str> {
        self.exth.title.as_deref().or(self.title.as_deref())
    }

    /// 语言标签；没声明时 `None`（不猜）。
    pub fn language_tag(&self) -> Option<String> {
        self.exth
            .language
            .clone()
            .or_else(|| locale_language(self.locale).map(str::to_string))
    }
}

/// 书头 locale 字段（Windows LANGID 的变体：低字节语言，10 位以上子语言）→ BCP 47。
fn locale_language(locale: u32) -> Option<&'static str> {
    let sub = (locale >> 10) & 0xFF;
    Some(match locale & 0xFF {
        0x04 => match sub {
            1 | 3 | 5 => "zh-Hant",
            _ => "zh-Hans",
        },
        0x05 => "cs",
        0x06 => "da",
        0x07 => "de",
        0x08 => "el",
        0x09 => "en",
        0x0A => "es",
        0x0B => "fi",
        0x0C => "fr",
        0x0E => "hu",
        0x10 => "it",
        0x11 => "ja",
        0x12 => "ko",
        0x13 => "nl",
        0x14 => "no",
        0x15 => "pl",
        0x16 => "pt",
        0x18 => "ro",
        0x19 => "ru",
        0x1D => "sv",
        0x1E => "th",
        0x1F => "tr",
        0x21 => "id",
        0x22 => "uk",
        0x2A => "vi",
        _ => return None,
    })
}

fn parse_exth(data: &[u8], encoding: &'static Encoding) -> Exth {
    let mut out = Exth::default();
    if !data.starts_with(b"EXTH") {
        return out;
    }
    let count = be32(data, 8).unwrap_or(0).min(MAX_EXTH_ITEMS);
    let mut at = 12usize;
    for _ in 0..count {
        let (Some(kind), Some(size)) = (be32(data, at), be32(data, at + 4)) else {
            break;
        };
        let size = size as usize;
        let Some(value) = at
            .checked_add(size)
            .filter(|_| size >= 8)
            .and_then(|end| data.get(at + 8..end))
        else {
            break;
        };
        at += size;
        let text = || clean(&decode(encoding, value), MAX_FIELD_CHARS);
        let number = || be32(value, 0).filter(|&n| n != NULL_INDEX);
        match kind {
            100 => out.authors.extend(text()),
            101 => out.publisher = text(),
            103 => out.description = text(),
            104 => out.isbn = text(),
            105 => out.subjects.extend(text()),
            106 => out.published = text(),
            121 => out.kf8_header = number(),
            122 => out.fixed_layout = text().is_some_and(|t| t.eq_ignore_ascii_case("true")),
            201 => out.cover_offset = number(),
            503 => out.title = clean(&decode(encoding, value), MAX_TITLE_CHARS),
            524 => out.language = text().filter(|t| !t.eq_ignore_ascii_case("und")),
            525 => out.primary_writing_mode = text(),
            527 => out.page_progression = text(),
            _ => {}
        }
    }
    out
}

/// 一本书该用哪一半：混合文件取 KF8（排版完整），否则就是 record 0。
pub struct Book {
    pub pdb: Pdb,
    pub header: Header,
    /// 混合文件里 KF7 那一半的书头（它的资源段排在前面，KF8 的引用也从那里数起）。
    pub kf7: Option<Header>,
}

impl Book {
    pub fn open(path: &Path) -> Result<Self, FfiError> {
        let mut pdb = Pdb::open(path)?;
        let main = Header::parse(&mut pdb, 0)?;
        if main.encryption != 0 {
            return Err(encrypted());
        }
        if !main.is_kf8() {
            if let Some(at) = main.exth.kf8_header.map(|n| n as usize) {
                if at > 0 && at < pdb.len() && pdb.record_head(at - 1, 8)? == b"BOUNDARY" {
                    let kf8 = Header::parse(&mut pdb, at)?;
                    if kf8.encryption != 0 {
                        return Err(encrypted());
                    }
                    if kf8.is_kf8() {
                        return Ok(Self {
                            pdb,
                            header: kf8,
                            kf7: Some(main),
                        });
                    }
                }
            }
        }
        Ok(Self {
            pdb,
            header: main,
            kf7: None,
        })
    }
}
