//! 正文记录的解压：不压缩 / PalmDOC（LZ77）/ HUFF-CDIC，以及记录尾部附加数据的裁剪。

use fushi_ffi_core::FfiError;

use super::budget::Budget;
use super::pdb::{Book, Header, Pdb, be16, be32, corrupt, too_large, unsupported};

/// 单条正文记录解出的上限（正常 4 KB；HUFF 词组可以嵌套展开，必须单独封顶）。
const MAX_RECORD_TEXT: usize = 1024 * 1024;
/// HUFF 词组互相引用的最大深度。
const MAX_PHRASE_DEPTH: u32 = 32;
/// HUFF 词组总量上限：压缩形式与展开后的一起算。词典按 16 位偏移指向词组，偏移可以互相重叠，几十 KB
/// 的词典记录就能指出几 GB 的「词组」；逐条展开的耗时也由它封住。真实词典几 MB。
const MAX_PHRASE_BYTES: usize = 64 * 1024 * 1024;
/// 一条词组在内容之外占多少字节，记账用。
const PHRASE_OVERHEAD: usize = 48;
/// HUFF 词典词组数上限。
const MAX_PHRASES: usize = 1 << 20;

const NONE: u16 = 1;
const PALMDOC: u16 = 2;
const HUFF_CDIC: u16 = 17480;

/// 解出整本正文的原始字节（位置引用都以它为准，所以不在这里转码）。
pub fn extract(book: &mut Book, budget: &mut Budget) -> Result<Vec<u8>, FfiError> {
    let header = book.header.clone();
    let mut huff = match header.compression {
        NONE | PALMDOC => None,
        HUFF_CDIC => Some(HuffCdic::load(&mut book.pdb, &header, budget)?),
        other => {
            return Err(unsupported(format!("unknown text compression {other}")));
        }
    };
    let mut out = Vec::with_capacity((header.text_length as usize).min(16 * 1024 * 1024));
    for i in 1..=header.text_records {
        let record = book.pdb.record(header.base + i)?;
        let data = trim_trailing(&record, header.extra_flags);
        match (&mut huff, header.compression) {
            (Some(h), _) => {
                out.extend_from_slice(&h.unpack(data, budget)?);
            }
            (None, PALMDOC) => {
                // 最能展开的是两个字节的回溯，出 10 个字节。
                let most = data.len().saturating_mul(5).min(MAX_RECORD_TEXT + 10);
                budget.take(most)?;
                let before = out.len();
                palmdoc(data, &mut out)?;
                budget.release(most.saturating_sub(out.len() - before));
            }
            _ => {
                budget.take(data.len())?;
                out.extend_from_slice(data);
            }
        }
    }
    if out.starts_with(b"%MOP") {
        return Err(unsupported(
            "print replica (PDF) Kindle books are not supported",
        ));
    }
    if out.is_empty() {
        return Err(corrupt("the book has no text"));
    }
    Ok(out)
}

/// 裁掉记录尾部的附加数据：每一位标志一段（长度写在段尾、从后往前读），最低位是跨记录的多字节字符。
pub fn trim_trailing(record: &[u8], flags: u16) -> &[u8] {
    let mut data = record;
    for _ in 0..(flags >> 1).count_ones() {
        let mut size = 0usize;
        for &b in &data[data.len().saturating_sub(4)..] {
            if b & 0x80 != 0 {
                size = 0;
            }
            size = (size << 7) | usize::from(b & 0x7F);
        }
        data = &data[..data.len().saturating_sub(size)];
    }
    if flags & 1 != 0 {
        if let Some(&last) = data.last() {
            data = &data[..data.len().saturating_sub(usize::from(last & 3) + 1)];
        }
    }
    data
}

/// PalmDOC 解压，接在 [out] 后面（回溯距离只能落在本记录内）。
pub fn palmdoc(data: &[u8], out: &mut Vec<u8>) -> Result<(), FfiError> {
    let start = out.len();
    let mut i = 0;
    while i < data.len() {
        let c = data[i];
        i += 1;
        match c {
            1..=8 => {
                let end = (i + usize::from(c)).min(data.len());
                out.extend_from_slice(&data[i..end]);
                i = end;
            }
            0 | 9..=0x7F => out.push(c),
            0x80..=0xBF => {
                let Some(&next) = data.get(i) else {
                    break;
                };
                i += 1;
                let pair = (usize::from(c) << 8 | usize::from(next)) & 0x3FFF;
                let (distance, length) = (pair >> 3, (pair & 7) + 3);
                if distance == 0 || distance > out.len() - start {
                    return Err(corrupt("damaged PalmDOC text"));
                }
                for _ in 0..length {
                    out.push(out[out.len() - distance]);
                }
            }
            0xC0..=0xFF => {
                out.push(b' ');
                out.push(c ^ 0x80);
            }
        }
        if out.len() - start > MAX_RECORD_TEXT {
            return Err(too_large("a text record expands too far"));
        }
    }
    Ok(())
}

enum Phrase {
    /// 还要再解一遍的词组（压缩形式）。
    Packed(Vec<u8>),
    Plain(Vec<u8>),
    /// 正在展开：再次遇到就是自己引用自己。
    Busy,
}

/// HUFF 码表 + CDIC 词典。
pub struct HuffCdic {
    /// 高 8 位直接查表：码长、是否终结、该码长的最大码（左对齐到 32 位）。
    table: Vec<(u32, bool, u64)>,
    /// 各码长的最小 / 最大码（左对齐到 32 位），下标 = 码长。
    min_code: [u64; 33],
    max_code: [u64; 33],
    phrases: Vec<Phrase>,
    /// 词组已占的字节（[MAX_PHRASE_BYTES]）。
    phrase_bytes: usize,
}

impl HuffCdic {
    fn load(pdb: &mut Pdb, header: &Header, budget: &mut Budget) -> Result<Self, FfiError> {
        let (at, count) = header
            .huff
            .ok_or_else(|| corrupt("the HUFF tables are missing"))?;
        let huff = pdb.record(at)?;
        if at.saturating_add(count) > pdb.len() {
            return Err(corrupt("the CDIC dictionary is truncated"));
        }
        let mut out = Self::new(&huff)?;
        for i in 1..count {
            out.add_dictionary(&pdb.record(at + i)?, budget)?;
        }
        Ok(out)
    }

    pub fn new(huff: &[u8]) -> Result<Self, FfiError> {
        let bad = || corrupt("damaged HUFF table");
        if !huff.starts_with(b"HUFF") {
            return Err(bad());
        }
        let cache_at = be32(huff, 8).ok_or_else(bad)? as usize;
        let base_at = be32(huff, 12).ok_or_else(bad)? as usize;
        let mut table = Vec::with_capacity(256);
        for i in 0..256 {
            let v = be32(huff, cache_at.checked_add(i * 4).ok_or_else(bad)?).ok_or_else(bad)?;
            let (len, terminal) = (v & 0x1F, v & 0x80 != 0);
            if len == 0 || (len <= 8 && !terminal) {
                return Err(bad());
            }
            table.push((len, terminal, align_max(v >> 8, len)));
        }
        let (mut min_code, mut max_code) = ([0u64; 33], [0u64; 33]);
        for len in 1..=32u32 {
            let pair = base_at
                .checked_add((len as usize - 1) * 8)
                .ok_or_else(bad)?;
            let low = be32(huff, pair).ok_or_else(bad)?;
            let high = be32(huff, pair + 4).ok_or_else(bad)?;
            min_code[len as usize] = u64::from(low) << (32 - len);
            max_code[len as usize] = align_max(high, len);
        }
        Ok(Self {
            table,
            min_code,
            max_code,
            phrases: Vec::new(),
            phrase_bytes: 0,
        })
    }

    /// 接上一条 CDIC 记录里的词组。
    pub fn add_dictionary(&mut self, cdic: &[u8], budget: &mut Budget) -> Result<(), FfiError> {
        let bad = || corrupt("damaged CDIC dictionary");
        if !cdic.starts_with(b"CDIC") {
            return Err(bad());
        }
        let total = be32(cdic, 8).ok_or_else(bad)? as usize;
        let bits = be32(cdic, 12).ok_or_else(bad)?;
        if bits > 16 || total > MAX_PHRASES {
            return Err(bad());
        }
        let here = (1usize << bits).min(total.saturating_sub(self.phrases.len()));
        for i in 0..here {
            let at = 16 + usize::from(be16(cdic, 16 + i * 2).ok_or_else(bad)?);
            let head = be16(cdic, at).ok_or_else(bad)?;
            let len = usize::from(head & 0x7FFF);
            let bytes = cdic.get(at + 2..at + 2 + len).ok_or_else(bad)?;
            budget.take(PHRASE_OVERHEAD)?;
            self.take_phrase(len, budget)?;
            self.phrases.push(if head & 0x8000 != 0 {
                Phrase::Plain(bytes.to_vec())
            } else {
                Phrase::Packed(bytes.to_vec())
            });
        }
        Ok(())
    }

    /// 给一条 [bytes] 字节的词组记账。
    fn take_phrase(&mut self, bytes: usize, budget: &mut Budget) -> Result<(), FfiError> {
        self.phrase_bytes += bytes;
        if self.phrase_bytes > MAX_PHRASE_BYTES {
            return Err(too_large("the HUFF dictionary expands too far"));
        }
        budget.take(bytes)
    }

    /// 展开一条正文记录；结果的长度已从 [budget] 里扣掉。
    pub fn unpack(&mut self, data: &[u8], budget: &mut Budget) -> Result<Vec<u8>, FfiError> {
        self.unpack_at(data, 0, budget)
    }

    fn unpack_at(
        &mut self,
        data: &[u8],
        depth: u32,
        budget: &mut Budget,
    ) -> Result<Vec<u8>, FfiError> {
        if depth > MAX_PHRASE_DEPTH {
            return Err(corrupt("HUFF phrases are nested too deeply"));
        }
        let total_bits = data.len() * 8;
        let mut at = 0usize;
        let mut out = Vec::new();
        while at < total_bits {
            let code = peek32(data, at);
            let (mut len, terminal, mut max) = self.table[(code >> 24) as usize];
            if !terminal {
                while code < self.min_code[len as usize] {
                    len += 1;
                    if len > 32 {
                        return Err(corrupt("damaged HUFF text"));
                    }
                }
                max = self.max_code[len as usize];
            }
            at += len as usize;
            // 记录末尾不满一个码字的填充位。
            if at > total_bits {
                break;
            }
            let index = max
                .checked_sub(code)
                .map(|d| (d >> (32 - len)) as usize)
                .filter(|&i| i < self.phrases.len())
                .ok_or_else(|| corrupt("damaged HUFF text"))?;
            if let Phrase::Packed(packed) = &mut self.phrases[index] {
                let packed = std::mem::take(packed);
                self.phrases[index] = Phrase::Busy;
                let plain = self.unpack_at(&packed, depth + 1, budget)?;
                self.phrases[index] = Phrase::Plain(plain);
            }
            let Phrase::Plain(bytes) = &self.phrases[index] else {
                return Err(corrupt("a HUFF phrase refers to itself"));
            };
            let len = bytes.len();
            if out.len() + len > MAX_RECORD_TEXT {
                return Err(too_large("a text record expands too far"));
            }
            // 里层展开出来的是词组，另受词典总量的上限。
            if depth > 0 {
                self.take_phrase(len, budget)?;
            } else {
                budget.take(len)?;
            }
            if let Phrase::Plain(bytes) = &self.phrases[index] {
                out.extend_from_slice(bytes);
            }
        }
        Ok(out)
    }
}

/// 码长 [len] 的最大码左对齐到 32 位（低位补 1）。
fn align_max(code: u32, len: u32) -> u64 {
    ((u64::from(code) + 1) << (32 - len)) - 1
}

/// 从第 [bit] 位起取 32 位（不足补 0）。
fn peek32(data: &[u8], bit: usize) -> u64 {
    let mut window = 0u64;
    for i in 0..5 {
        window = window << 8 | u64::from(data.get(bit / 8 + i).copied().unwrap_or(0));
    }
    (window >> (8 - bit % 8)) & 0xFFFF_FFFF
}
