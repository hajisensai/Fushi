//! 章节字符坐标映射表（`ChapterTextMap`）：阅读器里「第 N 个字」的各套口径之间的换算，
//! **只在这里定义**。
//!
//! 输入是下发给 WebView 的最终章节 HTML（由 [super::sanitize] 在产出这份 HTML 的同一次
//! FFI 调用里交进来，见 `ffc_parse_sanitize_chapter` 的 [super::sanitize::WANT_TEXT_MAP]），
//! 所以映射表与运行时 DOM 同源：清洗链改了什么，映射表跟着变，不会出现「解析期模型」与
//! 「实际 DOM」两份文本。
//!
//! 文本节点序列取 [super::epub::reader_text_nodes]（JS 引擎 `createWalker` 走的同一个
//! 序列：body 下的文本节点，跳过 ruby 注释 `rt` / `rp` / `rtc` 与 `script` / `style` 等从不渲染的
//! 元素子树——
//! 判据只有 [super::epub::is_non_body_text] 一处，章节纯文本（有声书匹配器的 `EpubSection.text`）
//! 也用它，所以这里的可匹配文本与匹配器归一化出来的文本同源）。各节点之间插 U+0000 后整段交给
//! [super::fold::fold_study_utf16]：U+0000 是断词码点、不在归一化白名单里，所以整段一次扫描
//! 等于逐节点各扫一次（与 JS `countChars(node.textContent)` 逐节点计数同口径）。
//!
//! 现有列（新增一种口径 = 在这里加一列，Dart 侧加一个 extension type）：
//! - 可匹配文本（`AudioTextNormalizer` 白名单 + 值折叠，UTF-16）：下标即**可匹配偏移**
//!   （有声书 fragment 的 `normCharStart/End`、JS `getMatchableOffset`）；
//! - 每个可匹配码元所在码点的**学习单位**起点 / 终点（`countStudyChars` 口径，DB 的
//!   `char_offset`、书签字符锚、统计字数）；
//! - 整章学习单位总数。
//!
//! 输出格式（小端）：`u32 n`、`u32 study_total`、`n × u16` 可匹配文本、
//! `n × u32` 学习起点、`n × u32` 学习终点。

use super::epub::parse_reader_text_nodes;
use super::fold::fold_study_utf16;
use super::html5lib::ParseFailure;

/// 一章的坐标映射表（见模块注释）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TextMap {
    pub matchable: Vec<u16>,
    pub study_starts: Vec<u32>,
    pub study_ends: Vec<u32>,
    pub study_total: u32,
}

impl TextMap {
    /// 按模块注释的格式编码。
    pub fn encode(&self) -> Vec<u8> {
        let n = self.matchable.len();
        let mut out = Vec::with_capacity(8 + n * 10);
        out.extend_from_slice(&(n as u32).to_le_bytes());
        out.extend_from_slice(&self.study_total.to_le_bytes());
        for &u in &self.matchable {
            out.extend_from_slice(&u.to_le_bytes());
        }
        for &s in &self.study_starts {
            out.extend_from_slice(&s.to_le_bytes());
        }
        for &e in &self.study_ends {
            out.extend_from_slice(&e.to_le_bytes());
        }
        out
    }
}

/// [html] 是阅读器 DOM 的来源文本（清洗链的输出）。解析失败（`package:html` 会抛异常的
/// 输入）返回 `Err`。
pub fn chapter_text_map(html: &str) -> Result<TextMap, ParseFailure> {
    let nodes = parse_reader_text_nodes(html)?;
    let mut joined: Vec<u16> =
        Vec::with_capacity(nodes.iter().map(Vec::len).sum::<usize>() + nodes.len());
    for (k, node) in nodes.iter().enumerate() {
        if k > 0 {
            joined.push(0);
        }
        joined.extend_from_slice(node);
    }
    let len = joined.len();
    let mut matchable = vec![0u16; len];
    let mut study_starts = vec![0u32; len];
    let mut study_ends = vec![0u32; len];
    let (n, study_total) =
        fold_study_utf16(&joined, &mut matchable, &mut study_starts, &mut study_ends);
    matchable.truncate(n);
    study_starts.truncate(n);
    study_ends.truncate(n);
    Ok(TextMap {
        matchable,
        study_starts,
        study_ends,
        study_total,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn map(html: &str) -> TextMap {
        chapter_text_map(html).expect("parse")
    }

    fn text(m: &TextMap) -> String {
        String::from_utf16(&m.matchable).unwrap()
    }

    #[test]
    fn ruby_annotations_are_not_text() {
        let m = map("<body><ruby>漢<rt>かん</rt></ruby>字<rp>(</rp></body>");
        assert_eq!(text(&m), "漢字");
        assert_eq!(m.study_total, 2);
        assert_eq!(m.study_starts, vec![0, 1]);
        assert_eq!(m.study_ends, vec![1, 2]);
    }

    #[test]
    fn rtc_is_a_ruby_annotation_too() {
        // rtc（连同它直接带的文字与其中的 rt）与章节纯文本同口径排除：有声书 fragment 的
        // normCharStart/End 是在章节纯文本上归一化出来的，映射表多算一个字，其后全部错位。
        let m = map("<body><ruby>漢<rt>かん</rt><rtc>注<rt>ちゅう</rt></rtc></ruby>字</body>");
        assert_eq!(text(&m), "漢字");
        assert_eq!(m.study_total, 2);
    }

    #[test]
    fn text_nodes_break_words() {
        // 两个节点各自断词：「ab」「cd」是两个学习单位，不是一个。
        let m = map("<body><span>ab</span><span>cd</span></body>");
        assert_eq!(m.study_total, 2);
        assert_eq!(text(&m), "abcd");
        assert_eq!(m.study_ends, vec![0, 1, 1, 2]);
    }

    #[test]
    fn punctuation_counts_neither() {
        let m = map("<body>猫だ。犬</body>");
        assert_eq!(text(&m), "猫だ犬");
        assert_eq!(m.study_total, 3);
        assert_eq!(m.study_starts, vec![0, 1, 2]);
    }

    #[test]
    fn head_and_missing_body() {
        let m = map("<html><head><title>題</title></head></html>");
        assert!(m.matchable.is_empty());
        assert_eq!(m.study_total, 0);
    }

    #[test]
    fn encode_layout() {
        let m = map("<body>猫</body>");
        let bytes = m.encode();
        assert_eq!(bytes.len(), 8 + 2 + 4 + 4);
        assert_eq!(&bytes[0..4], &1u32.to_le_bytes());
        assert_eq!(&bytes[4..8], &1u32.to_le_bytes());
        assert_eq!(&bytes[8..10], &0x732Bu16.to_le_bytes());
    }

    #[test]
    fn deep_nesting_does_not_overflow() {
        let depth = 20_000;
        let html = format!(
            "<body>{}猫{}</body>",
            "<span>".repeat(depth),
            "</span>".repeat(depth)
        );
        assert_eq!(text(&map(&html)), "猫");
    }
}
