//! 一次转换的展开预算：凡是由书里的内容生成、大小不受源文件大小约束的东西（解压的正文、HUFF 词组、
//! 索引条目、拼出来的章节、解析出的 DOM、样式、内联的 SVG、换进去的链接、目录、解压的字体）都先从同一份
//! 预算里扣，扣不出来就报 [crate::status::KINDLE_TOO_LARGE]。
//!
//! 口径只有一条：**先扣、后分配**。大小事先不知道的先按上界扣，生成后把多扣的还回来；只在转换中途存在的
//! （上一步的正文、一章的 DOM）用完也还，所以扣着的数约等于此刻占着的内存。解压失败的不还：解压的耗时
//! 也由这份预算封住。
//!
//! 单独给每一段设上限挡不住「每段都不大、段数很多」与「同一段字节被反复引用」：这两种只有合计才看得见。

use encoding_rs::Encoding;
use fushi_ffi_core::FfiError;
use regex::bytes::{Captures, Regex};
use std::ops::Range;

use super::pdb::{decode, too_large};

/// 一本书的总预算。一段正文要先后以「解压后 / 拼好的章 / XHTML」三份形式存在，所以真实的书约占正文
/// 大小的三倍；最大的合集正文几十 MB。
const TOTAL_BYTES: u64 = 384 * 1024 * 1024;

pub struct Budget {
    left: u64,
    /// 扣得最多时扣着多少。
    #[cfg(test)]
    peak: u64,
}

impl Budget {
    pub fn new() -> Self {
        Self::with_total(TOTAL_BYTES)
    }

    pub fn with_total(total: u64) -> Self {
        Self {
            left: total,
            #[cfg(test)]
            peak: 0,
        }
    }

    /// 扣掉 [bytes]。在生成那段内容**之前**调。扣不出来之后，后面的也一律扣不出来：调用方就算吞掉
    /// 某一段的失败，也不会接着生成别的。
    pub fn take(&mut self, bytes: usize) -> Result<(), FfiError> {
        match self.left.checked_sub(bytes as u64) {
            Some(left) => {
                self.left = left;
                #[cfg(test)]
                {
                    self.peak = self.peak.max(TOTAL_BYTES.saturating_sub(left));
                }
                Ok(())
            }
            None => {
                self.left = 0;
                Err(too_large("the book expands too far"))
            }
        }
    }

    /// 还回扣过的 [bytes]：东西已经释放，或当初按上界多扣了。
    pub fn release(&mut self, bytes: usize) {
        self.left += bytes as u64;
    }

    pub fn left(&self) -> u64 {
        self.left
    }

    #[cfg(test)]
    pub fn peak(&self) -> u64 {
        self.peak
    }
}

/// 解码一段文字，扣着结果的长度。
pub fn decode_within(
    encoding: &'static Encoding,
    bytes: &[u8],
    budget: &mut Budget,
) -> Result<String, FfiError> {
    // 认不出的字节一个换成 U+FFFD（3 字节），各代码页的字符也都不超过每字节 3 字节。
    let most = bytes.len().saturating_mul(3);
    budget.take(most)?;
    let text = decode(encoding, bytes);
    budget.release(most.saturating_sub(text.len()));
    Ok(text)
}

/// 把 [data] 里 [pattern] 的每处匹配按 [edit] 给出的（区间, 新内容）换掉，`None` = 这处不动。扣着结果的
/// 长度。[edit] 的新内容必须是短的、与书的大小无关的（引用、路径）。
pub fn rewrite<'d>(
    pattern: &Regex,
    data: &'d [u8],
    budget: &mut Budget,
    mut edit: impl FnMut(&Captures<'d>) -> Option<(Range<usize>, Vec<u8>)>,
) -> Result<Vec<u8>, FfiError> {
    budget.take(data.len())?;
    let mut out = Vec::with_capacity(data.len());
    let mut copied = 0usize;
    let mut removed = 0usize;
    for found in pattern.captures_iter(data) {
        let Some((range, new)) = edit(&found) else {
            continue;
        };
        budget.take(new.len())?;
        out.extend_from_slice(&data[copied..range.start]);
        out.extend_from_slice(&new);
        removed += range.len();
        copied = range.end;
    }
    out.extend_from_slice(&data[copied..]);
    budget.release(removed);
    Ok(out)
}

/// 边写边扣的文本：每一段都先扣再接上。
pub struct Sink<'b> {
    text: String,
    pub budget: &'b mut Budget,
}

impl<'b> Sink<'b> {
    pub fn new(budget: &'b mut Budget) -> Self {
        Self {
            text: String::new(),
            budget,
        }
    }

    pub fn push(&mut self, text: &str) -> Result<(), FfiError> {
        self.budget.take(text.len())?;
        self.text.push_str(text);
        Ok(())
    }

    /// 接上转义后的 [text]。
    pub fn escaped(&mut self, text: &str) -> Result<(), FfiError> {
        self.budget.take(super::epub::escaped_len(text))?;
        super::epub::escape(text, &mut self.text);
        Ok(())
    }

    /// 写好的文本；它的长度仍扣着。
    pub fn finish(self) -> String {
        self.text
    }
}
