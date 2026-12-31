//! INDX 索引（目录 NCX、KF8 的骨架表与片段表）：TAGX 描述的变长标签表 + CNCX 字符串区。

use std::collections::HashMap;

use encoding_rs::Encoding;
use fushi_ffi_core::FfiError;

use super::budget::Budget;
use super::pdb::{Pdb, be16, be32, corrupt, decode};

/// 一张索引的条目总数上限（真实书的片段表几千条）。
const MAX_ENTRIES: usize = 1 << 20;
/// 一条目录名最多取多少字节：很多目录项可以指向同一个字符串。
const MAX_LABEL_BYTES: usize = 4096;
/// 每条、每个标签在内存里的固定开销（向量头 + 堆块），记账用。
const ENTRY_OVERHEAD: usize = 128;
const TAG_OVERHEAD: usize = 64;

pub struct Entry {
    pub name: Vec<u8>,
    tags: Vec<(u8, Vec<u32>)>,
}

impl Entry {
    /// 标签 [tag] 的第 [i] 个值。
    pub fn value(&self, tag: u8, i: usize) -> Option<u32> {
        self.tags
            .iter()
            .find(|(t, _)| *t == tag)
            .and_then(|(_, v)| v.get(i).copied())
    }
}

pub struct Index {
    pub entries: Vec<Entry>,
    cncx: Vec<Vec<u8>>,
}

struct Tag {
    tag: u8,
    values: u8,
    mask: u8,
    end: bool,
}

/// 前向变长整数：每字节 7 位，最高位置位的是最后一个字节。
fn varint(data: &[u8], at: &mut usize) -> Option<u32> {
    let mut value = 0u32;
    for _ in 0..5 {
        let b = *data.get(*at)?;
        *at += 1;
        value = value << 7 | u32::from(b & 0x7F);
        if b & 0x80 != 0 {
            return Some(value);
        }
    }
    None
}

impl Index {
    pub fn read(pdb: &mut Pdb, at: usize, budget: &mut Budget) -> Result<Self, FfiError> {
        let bad = || corrupt("damaged index");
        let master = pdb.record(at)?;
        if !master.starts_with(b"INDX") {
            return Err(bad());
        }
        let header_len = be32(&master, 4).ok_or_else(bad)? as usize;
        let count = be32(&master, 24).ok_or_else(bad)? as usize;
        let cncx_count = be32(&master, 52).unwrap_or(0) as usize;
        if at.saturating_add(count).saturating_add(cncx_count) > pdb.len() {
            return Err(bad());
        }
        let (control_bytes, tags) = parse_tagx(master.get(header_len..).ok_or_else(bad)?)?;
        let mut entries = Vec::new();
        for i in 1..=count {
            let data = pdb.record(at + i)?;
            if !data.starts_with(b"INDX") {
                return Err(bad());
            }
            let table = be32(&data, 20).ok_or_else(bad)? as usize;
            let here = be32(&data, 24).ok_or_else(bad)? as usize;
            if here > data.len() || entries.len() + here > MAX_ENTRIES {
                return Err(bad());
            }
            let position = |j: usize| -> Result<usize, FfiError> {
                if j == here {
                    return Ok(table);
                }
                be16(&data, table + 4 + j * 2)
                    .map(usize::from)
                    .ok_or_else(bad)
            };
            for j in 0..here {
                let raw = data.get(position(j)?..position(j + 1)?).ok_or_else(bad)?;
                let name_len = usize::from(*raw.first().ok_or_else(bad)?);
                let name = raw.get(1..1 + name_len).ok_or_else(bad)?;
                budget.take(ENTRY_OVERHEAD + name_len)?;
                let name = name.to_vec();
                let tags = parse_tags(&raw[1 + name_len..], control_bytes, &tags, budget)?;
                entries.push(Entry { name, tags });
            }
        }
        let mut cncx = Vec::new();
        for i in 0..cncx_count {
            let at = at + 1 + count + i;
            budget.take(usize::try_from(pdb.record_len(at)).unwrap_or(usize::MAX))?;
            cncx.push(pdb.record(at)?);
        }
        Ok(Self { entries, cncx })
    }

    /// CNCX 里的字符串：高位选记录、低 16 位是记录内偏移。过长的截到 [MAX_LABEL_BYTES]。
    pub fn string(&self, offset: u32, encoding: &'static Encoding) -> Option<String> {
        let record = self.cncx.get((offset >> 16) as usize)?;
        let mut at = (offset & 0xFFFF) as usize;
        let len = varint(record, &mut at)? as usize;
        let text = record.get(at..at.checked_add(len)?)?;
        Some(decode(encoding, &text[..len.min(MAX_LABEL_BYTES)]))
    }
}

fn parse_tagx(data: &[u8]) -> Result<(usize, Vec<Tag>), FfiError> {
    let bad = || corrupt("damaged index tag table");
    if !data.starts_with(b"TAGX") {
        return Err(bad());
    }
    let end = be32(data, 4).ok_or_else(bad)? as usize;
    let control_bytes = be32(data, 8).ok_or_else(bad)? as usize;
    let table = data.get(12..end).ok_or_else(bad)?;
    if control_bytes > 16 || table.len() > 4 * 256 {
        return Err(bad());
    }
    Ok((
        control_bytes,
        table
            .chunks_exact(4)
            .map(|t| Tag {
                tag: t[0],
                values: t[1],
                mask: t[2],
                end: t[3] == 1,
            })
            .collect(),
    ))
}

enum Amount {
    /// 共多少个值。
    Values(usize),
    /// 值共占多少字节。
    Bytes(usize),
}

fn parse_tags(
    data: &[u8],
    control_bytes: usize,
    table: &[Tag],
    budget: &mut Budget,
) -> Result<Vec<(u8, Vec<u32>)>, FfiError> {
    let bad = || corrupt("damaged index entry");
    let mut at = control_bytes;
    let mut control = 0usize;
    let mut plan: Vec<(u8, Amount)> = Vec::new();
    for t in table {
        if t.end {
            control += 1;
            continue;
        }
        // 不带值的标签没有意义，却能让两个字节的条目占掉整张标签表那么多内存。
        if control >= control_bytes || t.values == 0 {
            return Err(bad());
        }
        let value = *data.get(control).ok_or_else(bad)? & t.mask;
        if value == 0 {
            continue;
        }
        let amount = if value == t.mask && t.mask.count_ones() > 1 {
            // 掩码全 1 且不止一位：后面跟一个变长整数，写明值占多少**字节**。
            Amount::Bytes(varint(data, &mut at).ok_or_else(bad)? as usize)
        } else {
            let count = usize::from(value >> t.mask.trailing_zeros());
            Amount::Values(count * usize::from(t.values))
        };
        plan.push((t.tag, amount));
    }
    let mut out = Vec::with_capacity(plan.len());
    for (tag, amount) in plan {
        // 一个值至少占一个字节：声明的多于剩下的就是坏的，不坏的按最多那么多个先扣。
        let most = match amount {
            Amount::Values(n) | Amount::Bytes(n) => n,
        };
        if most > data.len().saturating_sub(at) {
            return Err(bad());
        }
        budget.take(TAG_OVERHEAD + most * size_of::<u32>())?;
        let mut values = Vec::with_capacity(most);
        match amount {
            Amount::Values(n) => {
                for _ in 0..n {
                    values.push(varint(data, &mut at).ok_or_else(bad)?);
                }
            }
            Amount::Bytes(n) => {
                let end = at + n;
                while at < end {
                    values.push(varint(data, &mut at).ok_or_else(bad)?);
                }
            }
        }
        budget.release((most - values.len()) * size_of::<u32>());
        values.shrink_to_fit();
        out.push((tag, values));
    }
    Ok(out)
}

/// 目录的一项：位置的含义由调用方定（KF7 是正文偏移，KF8 是片段号 + 偏移）。
#[derive(Debug, Clone)]
pub struct NcxItem {
    pub label: String,
    pub position: u32,
    pub fragment: Option<(u32, u32)>,
    pub children: Vec<NcxItem>,
}

/// 目录最多几层（更深的不收：真实书三四层，递归深度也就此有界）。
const MAX_TOC_DEPTH: usize = 12;

/// 读 NCX。索引里各项按层排（先全部第一层、再第二层……），父子关系写在标签 21。
pub fn read_ncx(
    pdb: &mut Pdb,
    at: usize,
    encoding: &'static Encoding,
    budget: &mut Budget,
) -> Result<Vec<NcxItem>, FfiError> {
    let index = Index::read(pdb, at, budget)?;
    let mut children: HashMap<Option<usize>, Vec<usize>> = HashMap::new();
    for (i, entry) in index.entries.iter().enumerate() {
        // 父项必须是别的、真实存在的项；坏的父项当顶层。
        let parent = entry
            .value(21, 0)
            .map(|p| p as usize)
            .filter(|&p| p != i && p < index.entries.len());
        children.entry(parent).or_default().push(i);
    }
    let mut visited = vec![false; index.entries.len()];
    build_ncx(&index, encoding, &children, None, 0, &mut visited, budget)
}

fn build_ncx(
    index: &Index,
    encoding: &'static Encoding,
    children: &HashMap<Option<usize>, Vec<usize>>,
    parent: Option<usize>,
    depth: usize,
    visited: &mut [bool],
    budget: &mut Budget,
) -> Result<Vec<NcxItem>, FfiError> {
    let mut out = Vec::new();
    for &i in children.get(&parent).map(Vec::as_slice).unwrap_or(&[]) {
        // 环（父子互指）只会让这几项从根够不着，不会无限递归；重复访问也挡掉。
        if std::mem::replace(&mut visited[i], true) {
            continue;
        }
        let entry = &index.entries[i];
        let nested = if depth + 1 < MAX_TOC_DEPTH {
            build_ncx(
                index,
                encoding,
                children,
                Some(i),
                depth + 1,
                visited,
                budget,
            )?
        } else {
            Vec::new()
        };
        let label = entry
            .value(3, 0)
            .and_then(|at| index.string(at, encoding))
            // 名字已经截短过，这里的中间副本最多几十 KB，留下来的先扣。
            .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
            .filter(|s| !s.is_empty());
        budget.take(size_of::<NcxItem>() + label.as_ref().map_or(0, String::len))?;
        let position = entry.value(1, 0);
        let fragment = entry.value(6, 0).zip(entry.value(6, 1));
        match label {
            Some(label) if position.is_some() || fragment.is_some() => out.push(NcxItem {
                label,
                position: position.unwrap_or(0),
                fragment,
                children: nested,
            }),
            // 没有名字 / 没有去处的项不留，它的子项提上来。
            _ => out.extend(nested),
        }
    }
    Ok(out)
}
