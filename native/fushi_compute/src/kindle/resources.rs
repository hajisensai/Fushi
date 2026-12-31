//! 资源记录（图片 / 字体）：正文按「第几个资源」引用，这里给每个下标定类型、文件名，并按需取出字节。

use std::io::Read;

use fushi_ffi_core::FfiError;

use super::budget::Budget;
use super::pdb::{Book, Pdb, be32};

/// 字体解压后的上限。
const MAX_FONT_BYTES: u64 = 64 * 1024 * 1024;
/// 混淆字体只异或开头这么多字节（kindlegen 固定值）。
const FONT_XOR_EXTENT: usize = 1040;
/// 认图片类型要看的开头字节数。
const HEAD_BYTES: u64 = 64;
/// 高清图容器里每张图前面自己的头。
const HD_HEADER_BYTES: usize = 12;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Image,
    Font,
    /// 高清图容器里的图（前 12 字节是容器自己的头）。
    HdImage,
}

#[derive(Debug, Clone)]
pub struct Resource {
    kind: Kind,
    record: usize,
    /// 相对 `OEBPS/` 的路径。
    pub href: String,
    pub media_type: &'static str,
}

impl Resource {
    pub fn is_image(&self) -> bool {
        self.kind != Kind::Font
    }

    /// 图片原样取出，总量不会超过源文件；字体要解压，从 [budget] 里扣。
    pub fn read(&self, pdb: &mut Pdb, budget: &mut Budget) -> Result<Vec<u8>, FfiError> {
        let mut raw = pdb.record(self.record)?;
        Ok(match self.kind {
            Kind::Image => raw,
            Kind::HdImage => raw.split_off(raw.len().min(HD_HEADER_BYTES)),
            // 解不开的字体原样留着：缺一个内嵌字体只是换成系统字体，不该让整本书打不开。
            Kind::Font => decode_font(&raw, MAX_FONT_BYTES, budget)?.unwrap_or(raw),
        })
    }
}

/// 整张资源表：下标 = 正文引用号 - 1；不是资源的记录占位为 `None`。
pub struct Resources {
    pub items: Vec<Option<Resource>>,
    /// KF8 的 RESC 记录（原 EPUB 的 spine 片段：翻页方向、有没有被去掉的封面页）。
    pub resc: Option<String>,
}

impl Resources {
    pub fn load(book: &mut Book) -> Result<Self, FfiError> {
        let total = book.pdb.len();
        let after_text = |base: usize, records: usize| base + records + 1;
        let mut ranges = Vec::new();
        match &book.kf7 {
            // 混合文件：图片在 KF7 那一半，KF8 的引用先数完它们，再接着数自己那一半的（字体等）。
            Some(kf7) => {
                let boundary = book.header.base - 1;
                ranges.push(
                    kf7.first_resource
                        .unwrap_or(after_text(0, kf7.text_records))
                        .min(boundary)..boundary,
                );
                if let Some(first) = book.header.first_resource {
                    ranges.push(first..total);
                }
            }
            None => ranges.push(
                book.header
                    .first_resource
                    .unwrap_or(after_text(0, book.header.text_records))
                    .min(total)..total,
            ),
        }
        let mut out = Self {
            items: Vec::new(),
            resc: None,
        };
        // 高清图容器：CRES 依次对应第 1、2、3……个资源，空位用 4 字节的 A0 占着。
        let mut container = false;
        let mut hd_slot = 0usize;
        let mut hd: Vec<(usize, Resource)> = Vec::new();
        for range in ranges {
            for record in range {
                let head = book.pdb.record_head(record, HEAD_BYTES)?;
                if head == b"CONTBOUNDARY" {
                    // 与 KindleUnpack / calibre 一致：分界记录不占资源号。
                    container = false;
                    continue;
                }
                let index = out.items.len() + 1;
                let mut item = None;
                if head.starts_with(b"CONT") {
                    container = true;
                    hd_slot = 0;
                } else if head.starts_with(b"CRES") {
                    hd_slot += 1;
                    if let Some((ext, media_type)) =
                        head.get(HD_HEADER_BYTES..).and_then(sniff_image)
                    {
                        hd.push((
                            hd_slot,
                            Resource {
                                kind: Kind::HdImage,
                                record,
                                href: format!("images/{hd_slot:05}.{ext}"),
                                media_type,
                            },
                        ));
                    }
                } else if container && head == b"\xa0\xa0\xa0\xa0" {
                    hd_slot += 1;
                } else if head.starts_with(b"FONT") {
                    // 类型要解开才知道：这里只解开头几个字节，整份在写出时再解。
                    let (ext, media_type) = font_type(&book.pdb.record(record)?)?;
                    item = Some(Resource {
                        kind: Kind::Font,
                        record,
                        href: format!("fonts/{index:05}.{ext}"),
                        media_type,
                    });
                } else if head.starts_with(b"RESC") {
                    if out.resc.is_none() && book.pdb.record_len(record) <= 4 * 1024 * 1024 {
                        let raw = book.pdb.record(record)?;
                        out.resc = Some(String::from_utf8_lossy(&raw).into_owned());
                    }
                } else if let Some((ext, media_type)) = sniff_image(&head) {
                    item = Some(Resource {
                        kind: Kind::Image,
                        record,
                        href: format!("images/{index:05}.{ext}"),
                        media_type,
                    });
                }
                out.items.push(item);
            }
        }
        for (slot, resource) in hd {
            // 只顶替本来就是图片的那一格。
            if let Some(Some(old)) = out.items.get_mut(slot - 1) {
                if old.is_image() {
                    *old = resource;
                }
            }
        }
        Ok(out)
    }

    /// 正文引用号（从 1 起）对应的资源。
    pub fn get(&self, number: u32) -> Option<&Resource> {
        self.items
            .get((number as usize).checked_sub(1)?)
            .and_then(Option::as_ref)
    }

    pub fn iter(&self) -> impl Iterator<Item = &Resource> {
        self.items.iter().flatten()
    }

    pub fn image_count(&self) -> usize {
        self.iter().filter(|r| r.is_image()).count()
    }
}

/// 按魔数认图片。
pub fn sniff_image(head: &[u8]) -> Option<(&'static str, &'static str)> {
    if head.starts_with(b"\xff\xd8\xff") {
        Some(("jpg", "image/jpeg"))
    } else if head.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(("png", "image/png"))
    } else if head.starts_with(b"GIF8") {
        Some(("gif", "image/gif"))
    } else if head.starts_with(b"BM") {
        Some(("bmp", "image/bmp"))
    } else if head.starts_with(b"RIFF") && head.get(8..12) == Some(b"WEBP") {
        Some(("webp", "image/webp"))
    } else if head.starts_with(b"II\xbc") {
        Some(("jxr", "image/vnd.ms-photo"))
    } else {
        None
    }
}

fn font_type(record: &[u8]) -> Result<(&'static str, &'static str), FfiError> {
    // 只解 4 个字节，不占整本书的预算。
    let font = decode_font(record, 4, &mut Budget::with_total(4))?.unwrap_or_default();
    Ok(if font.starts_with(b"OTTO") {
        ("otf", "font/otf")
    } else if font.starts_with(b"wOFF") {
        ("woff", "font/woff")
    } else {
        ("ttf", "font/ttf")
    })
}

/// 还原 FONT 记录：按标志异或去混淆、zlib 解压。这是 kindlegen 对内嵌字体的固定封装（钥匙就在
/// 记录里），不是 DRM。
///
/// 只解开头 [limit] 字节：比声明的大小小时给出的就是前缀，不小时必须恰好解出声明的大小。解不开给
/// `None`。解出多少就从 [budget] 里扣多少，最后不管成没成功都不还：否则一批故意声明错大小的字体能
/// 反复触发大解压。
fn decode_font(
    record: &[u8],
    limit: u64,
    budget: &mut Budget,
) -> Result<Option<Vec<u8>>, FfiError> {
    let Some((data, inflated)) = font_data(record) else {
        return Ok(None);
    };
    let Some(size) = inflated else {
        return Ok(Some(data));
    };
    let most = (size + 1).min(limit);
    let mut reader = flate2::read::ZlibDecoder::new(data.as_slice()).take(most);
    let mut out = Vec::new();
    let mut chunk = [0u8; 16 * 1024];
    loop {
        match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                budget.take(n)?;
                out.extend_from_slice(&chunk[..n]);
            }
            Err(_) => return Ok(None),
        }
    }
    Ok((out.len() as u64 == size.min(limit)).then_some(out))
}

/// 去掉混淆后的数据；压缩过的另给出声明的原大小。
fn font_data(record: &[u8]) -> Option<(Vec<u8>, Option<u64>)> {
    let size = u64::from(be32(record, 4)?);
    let flags = be32(record, 8)?;
    let data_at = be32(record, 12)? as usize;
    let key_len = be32(record, 16)? as usize;
    let key_at = be32(record, 20)? as usize;
    let data = record.get(data_at..)?;
    if data.len() as u64 > MAX_FONT_BYTES {
        return None;
    }
    let mut data = data.to_vec();
    if flags & 2 != 0 && key_len > 0 {
        let key = record.get(key_at..key_at.checked_add(key_len)?)?;
        for (i, b) in data.iter_mut().take(FONT_XOR_EXTENT).enumerate() {
            *b ^= key[i % key_len];
        }
    }
    if flags & 1 != 0 {
        if size > MAX_FONT_BYTES {
            return None;
        }
        return Some((data, Some(size)));
    }
    Some((data, None))
}
