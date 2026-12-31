//! 一次转换的展开预算：凡是由书里的内容生成、大小不受源文件大小约束的东西（解压的正文、HUFF 词组、
//! 索引条目、拼出来的章节、样式、内联的 SVG、换进去的链接、目录、解压的字体）都先从同一份预算里扣，
//! 扣不出来就报 [crate::status::KINDLE_TOO_LARGE]。
//!
//! 单独给每一段设上限挡不住「每段都不大、段数很多」与「同一段字节被反复引用」：这两种只有合计才看得见。

use fushi_ffi_core::FfiError;

use super::pdb::too_large;

/// 一本书的总预算。一段正文要先后以「解压后 / 拼好的章 / XHTML」三份形式存在，所以真实的书约占正文
/// 大小的三倍；最大的合集正文几十 MB。
const TOTAL_BYTES: u64 = 384 * 1024 * 1024;

pub struct Budget {
    left: u64,
}

impl Budget {
    pub fn new() -> Self {
        Self::with_total(TOTAL_BYTES)
    }

    pub fn with_total(total: u64) -> Self {
        Self { left: total }
    }

    /// 扣掉 [bytes]。在生成那段内容**之前**调。扣不出来之后，后面的也一律扣不出来：调用方就算吞掉
    /// 某一段的失败，也不会接着生成别的。
    pub fn take(&mut self, bytes: usize) -> Result<(), FfiError> {
        match self.left.checked_sub(bytes as u64) {
            Some(left) => {
                self.left = left;
                Ok(())
            }
            None => {
                self.left = 0;
                Err(too_large("the book expands too far"))
            }
        }
    }

    pub fn left(&self) -> u64 {
        self.left
    }

    #[cfg(test)]
    pub fn used(&self) -> u64 {
        TOTAL_BYTES - self.left
    }
}
