//! KF7（老 mobi：Mobipocket HTML）→ 章节。
//!
//! 正文是一整份 HTML：分页写成 `<mbp:pagebreak>`，链接写成 `filepos=<正文字节偏移>`，图片写成
//! `recindex=<资源号>`，段前距 / 首行缩进写成 `<p height= width=>`。这里按分页切章、在链接落点补
//! 锚点，再把每章解析成 DOM 重新序列化成合法的 XHTML。

use std::collections::{BTreeMap, HashSet};
use std::sync::OnceLock;

use fushi_ffi_core::FfiError;
use regex::bytes::Regex;

use super::budget::{Budget, Sink, decode_within};
use super::epub::{Chapter, Content, TocItem};
use super::index::{NcxItem, read_ncx};
use super::pdb::{Book, corrupt, too_large};
use super::resources::Resources;
use crate::parse::html5lib::{self, Dom, Limits, NodeKind, Ns};
use crate::status;

/// 章数上限（再多的分页不切）。
const MAX_CHAPTERS: usize = 20_000;
/// 切章时带到下一章继续生效的外层标签：最多几层、单个标签最长多少字节。
const MAX_CARRIED: usize = 16;
const MAX_CARRIED_TAG: usize = 256;
/// 跨分页仍然生效、需要在下一章重新打开的标签。`p` / `li` 这类可省略结束标签的不在内。
const CARRIED: &[&str] = &[
    "div",
    "blockquote",
    "center",
    "font",
    "b",
    "strong",
    "i",
    "em",
    "u",
    "s",
    "small",
    "big",
    "span",
    "tt",
];
const VOID: &[&str] = &[
    "br", "hr", "img", "col", "area", "input", "wbr", "embed", "param", "source",
];

/// 解析整本书的步数上限（各章共用）。HTML 的作用域查找随嵌套深度线性增长，几 MB 的恶意标签就能让它变成平方级；
/// 正常的书是标签数 × 几层到几十层。
const MAX_PARSE_STEPS: u64 = 1 << 28;
/// 一个链接落点在各张表里约占多少字节，记账用。
const TARGET_BYTES: usize = 64;

pub fn convert(
    book: &mut Book,
    text: &[u8],
    resources: &Resources,
    budget: &mut Budget,
) -> Result<Content, FfiError> {
    let header = book.header.clone();
    let ncx = match header.ncx {
        // 老书的目录索引坏了不影响正文：当没有目录，下面还能从目录页取。
        Some(at) => match read_ncx(&mut book.pdb, at, header.encoding, budget) {
            Err(e) if e.status == status::BAD_INPUT => Vec::new(),
            other => other?,
        },
        None => Vec::new(),
    };
    let mut targets: BTreeMap<usize, usize> = BTreeMap::new();
    for m in filepos_regex().captures_iter(text) {
        if let Some(at) = parse_number(&m[1]) {
            request(at, &mut targets, budget)?;
        }
    }
    collect_positions(&ncx, &mut targets, budget)?;
    let toc_page = guide_toc(text);

    // 没有任何分页标记的书按目录的第一层切，否则整本是一章。
    let has_breaks = pagebreak_regex().is_match(text);
    let extra_breaks: Vec<usize> = if has_breaks {
        Vec::new()
    } else {
        let mut at: Vec<usize> = ncx.iter().map(|i| i.position as usize).collect();
        at.sort_unstable();
        at.dedup();
        at
    };
    let segments = split(text, &mut targets, &extra_breaks, budget)?;
    if segments.is_empty() {
        return Err(corrupt("the book has no text"));
    }

    let link = |position: usize| -> Option<String> {
        targets
            .get(&position)
            .map(|&chapter| format!("{}#filepos{position}", chapter_name(chapter)))
    };
    let title = header.display_title().unwrap_or_default().to_string();
    let toc_chapter = toc_page.and_then(|at| targets.get(&at).copied());
    let mut steps_left = MAX_PARSE_STEPS;
    let mut toc_links: Vec<TocItem> = Vec::new();
    let mut chapters = Vec::with_capacity(segments.len());
    for (i, segment) in segments.into_iter().enumerate() {
        let html = decode_within(header.encoding, &segment, budget)?;
        budget.release(segment.len());
        drop(segment);
        let (open, close) = ("<!DOCTYPE html><html><head></head><body>", "</body></html>");
        let page_len = open.len() + html.len() + close.len();
        budget.take(page_len)?;
        let page = [open, &html, close].concat();
        budget.release(html.len());
        drop(html);
        // 分词器按字符展开一份输入；DOM 里的文字最多是输入的三倍（全是 NUL，每个换成 U+FFFD）。
        let scratch = page.chars().count() * size_of::<char>();
        let texts = page_len.saturating_mul(3);
        budget.take(scratch + texts)?;
        let dom = html5lib::parse_document_within(
            &page,
            Limits {
                bytes: budget.left(),
                steps: steps_left,
            },
        )
        .map_err(|e| {
            if e == html5lib::LIMIT_REACHED {
                too_large(format!("chapter {i} is too complex"))
            } else {
                corrupt(format!("chapter {i} cannot be parsed: {}", e.0))
            }
        })?;
        drop(page);
        budget.release(scratch + page_len);
        steps_left = steps_left.saturating_sub(dom.steps());
        let nodes = usize::try_from(dom.bytes()).unwrap_or(usize::MAX);
        budget.take(nodes)?;
        let mut writer = Writer {
            dom: &dom,
            resources,
            link: &link,
            out: Sink::new(budget),
        };
        writer.document(&title)?;
        let xhtml = writer.out.finish();
        if ncx.is_empty() && toc_chapter == Some(i) {
            toc_links = collect_links(&dom, &link, budget)?;
        }
        drop(dom);
        budget.release(nodes + texts);
        chapters.push(Chapter {
            href: format!("text/{}", chapter_name(i)),
            xhtml,
        });
    }
    let toc = if ncx.is_empty() {
        toc_links
    } else {
        let link = |item: &NcxItem| link(item.position as usize).map(|l| format!("text/{l}"));
        TocItem::from_ncx(ncx, &link, budget)?
    };
    Ok(Content {
        chapters,
        styles: Vec::new(),
        toc,
    })
}

fn chapter_name(chapter: usize) -> String {
    format!("part{chapter:04}.xhtml")
}

/// 登记一个链接落点，切章时补锚点。
fn request(
    at: usize,
    targets: &mut BTreeMap<usize, usize>,
    budget: &mut Budget,
) -> Result<(), FfiError> {
    if !targets.contains_key(&at) {
        budget.take(TARGET_BYTES)?;
        targets.insert(at, 0);
    }
    Ok(())
}

fn collect_positions(
    items: &[NcxItem],
    out: &mut BTreeMap<usize, usize>,
    budget: &mut Budget,
) -> Result<(), FfiError> {
    for item in items {
        request(item.position as usize, out, budget)?;
        collect_positions(&item.children, out, budget)?;
    }
    Ok(())
}

fn filepos_regex() -> &'static Regex {
    static FILEPOS: OnceLock<Regex> = OnceLock::new();
    FILEPOS.get_or_init(|| {
        Regex::new(r#"(?i-u)\sfilepos\s*=\s*["']?\s*([0-9]{1,10})"#).expect("kindle regex")
    })
}

fn pagebreak_regex() -> &'static Regex {
    static BREAK: OnceLock<Regex> = OnceLock::new();
    BREAK.get_or_init(|| Regex::new(r"(?i-u)<mbp:pagebreak\b").expect("kindle regex"))
}

fn parse_number(digits: &[u8]) -> Option<usize> {
    std::str::from_utf8(digits).ok()?.parse().ok()
}

/// `<guide>` 里登记的目录页位置。
fn guide_toc(text: &[u8]) -> Option<usize> {
    static REFERENCE: OnceLock<Regex> = OnceLock::new();
    static TOC: OnceLock<Regex> = OnceLock::new();
    let reference =
        REFERENCE.get_or_init(|| Regex::new(r"(?i-u)<reference\b[^>]*>").expect("kindle regex"));
    let toc =
        TOC.get_or_init(|| Regex::new(r#"(?i-u)\stype\s*=\s*["']?toc\b"#).expect("kindle regex"));
    reference
        .find_iter(text)
        .filter(|m| toc.is_match(m.as_bytes()))
        .find_map(|m| parse_number(&filepos_regex().captures(m.as_bytes())?[1]))
}

struct Tag<'a> {
    name: String,
    closing: bool,
    self_closing: bool,
    source: &'a [u8],
    start: usize,
    end: usize,
}

/// 从 [from] 起的下一个标签，与 HTML 分词器一个口径：`<` 或 `</` 后面是 ASCII 字母才是标签。注释、
/// `<!…>`、`<?…>`、`</` 后面不是字母的都不产出内容，当名字为空的标签跳过；别的 `<` 是正文里的裸小于号。
fn next_tag(text: &[u8], from: usize) -> Option<Tag<'_>> {
    let mut at = from;
    loop {
        let start = at + memchr::memchr(b'<', text.get(at..)?)?;
        if text[start..].starts_with(b"<!--") {
            let end = memchr::memmem::find(&text[start + 4..], b"-->")
                .map_or(text.len(), |i| start + 4 + i + 3);
            return Some(Tag {
                name: String::new(),
                closing: false,
                self_closing: true,
                source: &text[start..end],
                start,
                end,
            });
        }
        let closing = text.get(start + 1) == Some(&b'/');
        let name_at = start + 1 + usize::from(closing);
        let name_len = text[name_at..]
            .iter()
            .take(64)
            .take_while(|b| b.is_ascii_alphanumeric() || matches!(b, b':' | b'-' | b'_'))
            .count();
        if !text.get(name_at).is_some_and(u8::is_ascii_alphabetic) {
            if !closing && !matches!(text.get(name_at), Some(b'!' | b'?')) {
                at = start + 1;
                continue;
            }
            let end = memchr::memchr(b'>', &text[start..]).map_or(text.len(), |i| start + i + 1);
            return Some(Tag {
                name: String::new(),
                closing: false,
                self_closing: true,
                source: &text[start..end],
                start,
                end,
            });
        }
        let end = start + memchr::memchr(b'>', &text[start..])? + 1;
        return Some(Tag {
            name: String::from_utf8_lossy(&text[name_at..name_at + name_len]).to_ascii_lowercase(),
            closing,
            self_closing: text[..end - 1].ends_with(b"/"),
            source: &text[start..end],
            start,
            end,
        });
    }
}

/// 切章，扣着各章的长度。[targets] 的键是链接指到的字节偏移，切的时候把落在哪一章填进值里、并在那里补锚点。
fn split(
    text: &[u8],
    targets: &mut BTreeMap<usize, usize>,
    extra_breaks: &[usize],
    budget: &mut Budget,
) -> Result<Vec<Vec<u8>>, FfiError> {
    let mut splitter = Splitter {
        budget,
        segments: Vec::new(),
        current: Vec::new(),
        visible: false,
        carried: Vec::new(),
        anchors: Vec::new(),
    };
    // 已经确认后文没有结束标签的：不再从每一处重新找到文件尾。
    let mut unclosed: HashSet<String> = HashSet::new();
    let mut pending = targets
        .keys()
        .copied()
        .collect::<Vec<_>>()
        .into_iter()
        .peekable();
    let mut breaks = extra_breaks.iter().copied().peekable();
    let mut placed: Vec<(usize, usize)> = Vec::new();
    let mut at = 0usize;
    while at < text.len() {
        let tag = next_tag(text, at);
        let text_end = tag.as_ref().map_or(text.len(), |t| t.start);
        // 标签之前的文字；落点正好在文字中间的锚点插在那里（按字符边界对齐）。
        while let Some(&target) = pending.peek() {
            if target >= text_end {
                break;
            }
            pending.next();
            let mut to = target.max(at);
            while to < text_end && text[to] & 0xC0 == 0x80 {
                to += 1;
            }
            splitter.text(&text[at..to])?;
            at = to;
            splitter.anchor(target)?;
        }
        splitter.text(&text[at..text_end])?;
        let Some(tag) = tag else { break };
        // 目录切章点落在这个标签上：先切再补锚点，锚点归新的一章。
        let mut cut = false;
        while breaks.peek().is_some_and(|&b| b < tag.end) {
            breaks.next();
            cut = true;
        }
        let pagebreak = tag.name == "mbp:pagebreak";
        if (cut || pagebreak) && !tag.closing {
            splitter.cut(&mut placed)?;
        }
        // 指到标签开头的落在标签之前，指到标签里面的落在标签之后。
        while pending.peek().is_some_and(|&t| t <= tag.start) {
            splitter.anchor(pending.next().unwrap_or_default())?;
        }
        at = tag.end;
        match tag.name.as_str() {
            "mbp:pagebreak" | "html" | "body" => {}
            // 头部不是正文；没有结束标签时只丢这个标签本身。
            "head" | "guide" | "metadata" | "script"
                if !tag.closing && !tag.self_closing && !unclosed.contains(&tag.name) =>
            {
                let close = format!("</{}", tag.name);
                if let Some(end) = find_ignore_case(&text[at..], close.as_bytes()) {
                    at += end;
                    if let Some(gt) = memchr::memchr(b'>', &text[at..]) {
                        at += gt + 1;
                    }
                } else {
                    unclosed.insert(tag.name.clone());
                }
            }
            "head" | "guide" | "metadata" | "script" => {}
            _ => splitter.tag(&tag)?,
        }
        while pending.peek().is_some_and(|&t| t < tag.end) {
            splitter.anchor(pending.next().unwrap_or_default())?;
        }
    }
    for target in pending {
        splitter.anchor(target)?;
    }
    splitter.finish(&mut placed);
    for (target, chapter) in placed {
        targets.insert(target, chapter);
    }
    Ok(splitter.segments)
}

fn find_ignore_case(text: &[u8], needle: &[u8]) -> Option<usize> {
    text.windows(needle.len())
        .position(|w| w.eq_ignore_ascii_case(needle))
}

struct Splitter<'b> {
    budget: &'b mut Budget,
    segments: Vec<Vec<u8>>,
    current: Vec<u8>,
    /// 当前章有没有看得见的内容（文字 / 图 / 线）。
    visible: bool,
    /// 还开着、要带到下一章的标签（名字, 原文）。
    carried: Vec<(String, Vec<u8>)>,
    /// 当前章里已放下的锚点。
    anchors: Vec<usize>,
}

/// 除空白与 `&nbsp;` 之外还有没有东西。
fn is_visible(data: &[u8]) -> bool {
    data.utf8_chunks().any(|chunk| {
        let text = chunk.valid().split("&nbsp;").flat_map(str::chars);
        !chunk.invalid().is_empty() || text.into_iter().any(|c| !c.is_whitespace())
    })
}

impl Splitter<'_> {
    fn push(&mut self, data: &[u8]) -> Result<(), FfiError> {
        self.budget.take(data.len())?;
        self.current.extend_from_slice(data);
        Ok(())
    }

    fn text(&mut self, data: &[u8]) -> Result<(), FfiError> {
        self.visible = self.visible || is_visible(data);
        self.push(data)
    }

    fn anchor(&mut self, target: usize) -> Result<(), FfiError> {
        self.anchors.push(target);
        self.push(format!("<a id=\"filepos{target}\"></a>").as_bytes())
    }

    fn tag(&mut self, tag: &Tag<'_>) -> Result<(), FfiError> {
        if tag.name.is_empty() {
            return Ok(());
        }
        if matches!(tag.name.as_str(), "img" | "hr" | "svg" | "table") && !tag.closing {
            self.visible = true;
        }
        self.push(tag.source)?;
        if !CARRIED.contains(&tag.name.as_str()) {
            return Ok(());
        }
        if tag.closing {
            if let Some(i) = self.carried.iter().rposition(|(n, _)| *n == tag.name) {
                self.carried.remove(i);
            }
        } else if !tag.self_closing
            && self.carried.len() < MAX_CARRIED
            && tag.source.len() <= MAX_CARRIED_TAG
        {
            self.carried.push((tag.name.clone(), tag.source.to_vec()));
        }
        Ok(())
    }

    /// 在这里分章。前面还没有看得见的内容时不切：连续的分页、分页前后的空段落不单独成章。
    fn cut(&mut self, placed: &mut Vec<(usize, usize)>) -> Result<(), FfiError> {
        if !self.visible || self.segments.len() + 1 >= MAX_CHAPTERS {
            return Ok(());
        }
        self.finish(placed);
        for (_, source) in &self.carried {
            self.budget.take(source.len())?;
            self.current.extend_from_slice(source);
        }
        Ok(())
    }

    fn finish(&mut self, placed: &mut Vec<(usize, usize)>) {
        let html = std::mem::take(&mut self.current);
        let visible = std::mem::take(&mut self.visible);
        // 书末只剩收尾标签的空段并进最后一章。
        if !visible {
            if let Some(last) = self.segments.last_mut() {
                last.extend_from_slice(&html);
                let chapter = self.segments.len() - 1;
                placed.extend(self.anchors.drain(..).map(|t| (t, chapter)));
                return;
            }
        }
        let chapter = self.segments.len();
        placed.extend(self.anchors.drain(..).map(|t| (t, chapter)));
        if visible || !html.is_empty() {
            self.segments.push(html);
        }
    }
}

/// 目录页里的链接 → 目录（没有 NCX 的老书）。
fn collect_links(
    dom: &Dom,
    link: &dyn Fn(usize) -> Option<String>,
    budget: &mut Budget,
) -> Result<Vec<TocItem>, FfiError> {
    let mut out: Vec<TocItem> = Vec::new();
    let mut stack = vec![0usize];
    while let Some(id) = stack.pop() {
        let node = &dom.nodes[id];
        if dom.local_name(id) == "a" {
            let href = dom
                .attrs(id)
                .borrow()
                .get_plain("filepos")
                .and_then(|v| v.trim().parse().ok())
                .and_then(link);
            if let Some(href) = href {
                let label = text_of(dom, id, budget)?;
                if !label.is_empty() {
                    let href = format!("text/{href}");
                    budget.take(size_of::<TocItem>() + href.len())?;
                    out.push(TocItem {
                        label,
                        href,
                        children: Vec::new(),
                    });
                }
                continue;
            }
        }
        stack.extend(node.children.iter().rev());
    }
    Ok(out)
}

/// [root] 里的全部文字，连续空白并成一个空格、去掉首尾空白；扣着结果的长度。
fn text_of(dom: &Dom, root: usize, budget: &mut Budget) -> Result<String, FfiError> {
    let mut text = String::new();
    let mut gap = false;
    let mut stack = vec![root];
    while let Some(id) = stack.pop() {
        if let NodeKind::Text(t) = &dom.nodes[id].kind {
            // 多出来的 1 是与上一段之间的空格。
            let (most, before) = (t.len() + 1, text.len());
            budget.take(most)?;
            for c in t.chars() {
                if c.is_whitespace() {
                    gap = true;
                    continue;
                }
                if std::mem::take(&mut gap) && !text.is_empty() {
                    text.push(' ');
                }
                text.push(c);
            }
            budget.release(most - (text.len() - before));
        }
        stack.extend(dom.nodes[id].children.iter().rev());
    }
    Ok(text)
}

/// DOM → XHTML。显式栈，不递归：嵌套深度由输入决定。
struct Writer<'a> {
    dom: &'a Dom,
    resources: &'a Resources,
    link: &'a dyn Fn(usize) -> Option<String>,
    out: Sink<'a>,
}

enum Step {
    Open(usize),
    Close(usize),
}

impl Writer<'_> {
    fn document(&mut self, title: &str) -> Result<(), FfiError> {
        self.out.push(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:xlink=\"http://www.w3.org/1999/xlink\"><head><title>",
        )?;
        self.out.escaped(title)?;
        self.out.push("</title></head><body>")?;
        let body = (0..self.dom.nodes.len()).find(|&i| self.dom.local_name(i) == "body");
        let mut stack: Vec<Step> = body.map(|b| self.children(b)).unwrap_or_default();
        while let Some(step) = stack.pop() {
            match step {
                Step::Close(id) => {
                    self.out.push("</")?;
                    self.out.push(self.dom.local_name(id))?;
                    self.out.push(">")?;
                }
                Step::Open(id) => match &self.dom.nodes[id].kind {
                    NodeKind::Text(t) => self.out.escaped(t)?,
                    NodeKind::Element { name, .. } => self.element(id, name, &mut stack)?,
                    _ => {}
                },
            }
        }
        self.out.push("</body></html>\n")
    }

    fn children(&self, id: usize) -> Vec<Step> {
        self.dom.nodes[id]
            .children
            .iter()
            .rev()
            .map(|&c| Step::Open(c))
            .collect()
    }

    fn element(&mut self, id: usize, name: &str, stack: &mut Vec<Step>) -> Result<(), FfiError> {
        if matches!(
            name,
            "script" | "title" | "meta" | "link" | "base" | "guide" | "metadata"
        ) {
            return Ok(());
        }
        // `mbp:section` 这类 Mobipocket 自有标签、以及不能当 XML 元素名的：只留内容。
        if !is_xml_name(name) {
            stack.extend(self.children(id));
            return Ok(());
        }
        self.out.push("<")?;
        self.out.push(name)?;
        self.attributes(id, name)?;
        if VOID.contains(&name) {
            return self.out.push("/>");
        }
        self.out.push(">")?;
        stack.push(Step::Close(id));
        stack.extend(self.children(id));
        Ok(())
    }

    fn attributes(&mut self, id: usize, name: &str) -> Result<(), FfiError> {
        let attrs = self.dom.attrs(id).borrow();
        if self.dom.ns(id) == Ns::Svg && name == "svg" {
            self.push("xmlns", Ns::Svg.uri())?;
        }
        let mut style = String::new();
        let mut image: Option<u32> = None;
        for (key, value) in &attrs.entries {
            let key = key.label();
            match (name, key.as_str()) {
                ("a", "filepos") => {
                    if let Some(href) = value.trim().parse().ok().and_then(self.link) {
                        self.push("href", &href)?;
                    }
                }
                // 高清 / 普通两份都在时取高清的那份。
                ("img", "hirecindex") => image = parse_index(value).or(image),
                ("img", "recindex") => image = image.or(parse_index(value)),
                ("img", "lorecindex") => {}
                ("p" | "div", "height") => style.push_str(&length_rule("margin-top", value)),
                ("p" | "div", "width") => style.push_str(&length_rule("text-indent", value)),
                (_, "style") => style.push_str(value.trim_end_matches(';')),
                (_, "xmlns") => {}
                _ if key.starts_with("on") => {}
                _ if is_xml_name(&key) || key == "xlink:href" => self.push(&key, value)?,
                _ => {}
            }
            if key == "style" && !style.is_empty() {
                style.push(';');
            }
        }
        if let Some(number) = image {
            let src = match self.resources.get(number) {
                Some(r) => format!("../{}", r.href),
                None => format!("../images/missing-{number:05}"),
            };
            self.push("src", &src)?;
        }
        if !style.is_empty() {
            self.push("style", &style)?;
        }
        Ok(())
    }

    fn push(&mut self, name: &str, value: &str) -> Result<(), FfiError> {
        self.out.push(" ")?;
        self.out.push(name)?;
        self.out.push("=\"")?;
        self.out.escaped(value)?;
        self.out.push("\"")
    }
}

fn parse_index(value: &str) -> Option<u32> {
    value.trim().parse().ok()
}

/// 不带冒号的 XML 名字（ASCII 子集，够用）。
fn is_xml_name(name: &str) -> bool {
    let mut chars = name.bytes();
    chars
        .next()
        .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
        && chars.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
}

/// Mobipocket 的长度值 → CSS 声明；认不得的值丢掉。
fn length_rule(property: &str, value: &str) -> String {
    let value = value.trim();
    let digits = value
        .trim_start_matches('-')
        .bytes()
        .take_while(|b| b.is_ascii_digit() || *b == b'.')
        .count();
    let split = value.len() - value.trim_start_matches('-').len() + digits;
    let (number, unit) = value.split_at(split);
    if digits == 0 || number.parse::<f64>().is_err() {
        return String::new();
    }
    match unit.trim() {
        "" => format!("{property}:{number}px;"),
        unit @ ("em" | "pt" | "px" | "%") => format!("{property}:{number}{unit};"),
        _ => String::new(),
    }
}
