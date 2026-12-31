//! KF8（azw3 / 混合 mobi 的后一半）→ 章节。
//!
//! 正文是一整段字节：第 0 段流是 XHTML，按「骨架 + 片段」拆开存；其余各段流是样式表与 SVG。
//! 内部链接写成 `kindle:pos:fid:<片段号>:off:<偏移>`，资源写成 `kindle:embed:<资源号>`，样式 / SVG
//! 写成 `kindle:flow:<段号>`（数字都是 32 进制）。

use std::collections::BTreeMap;
use std::rc::Rc;
use std::sync::OnceLock;

use fushi_ffi_core::FfiError;
use regex::bytes::{Captures, Regex};

use super::budget::Budget;
use super::epub::{Chapter, Content, TocItem};
use super::index::{Index, NcxItem, read_ncx};
use super::pdb::{Book, be32, corrupt, decode, too_large};
use super::resources::Resources;

/// 流段数上限。
const MAX_FLOWS: usize = 1 << 16;
/// 拼片段时搬动字节的总预算（正常只搬每个骨架末尾的几十字节；恶意的片段表能让它变成平方级）。
const MAX_SPLICE_BYTES: u64 = 4 * 1024 * 1024 * 1024;
/// 章数上限（一章一个文件）。
const MAX_CHAPTERS: usize = 20_000;
/// 正文里现成的 `id` 最长多少字节还拿来当锚点：它会被抄进每一条指过来的链接。更长的退到章首。
const MAX_ANCHOR_ID: usize = 256;
/// 一个待定位的链接落点在内存里约占多少字节，记账用。
const TARGET_BYTES: usize = 64;

struct Fragment {
    insert_at: usize,
    length: usize,
}

/// 一个骨架拼出来的一章。
struct Part {
    /// 本章在「拼好的整段正文」坐标里的起点与终点（片段的插入位置用这个坐标）。
    start: usize,
    end: usize,
    html: Vec<u8>,
}

fn regex(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    // 全是本文件里写死的模式。
    cell.get_or_init(|| Regex::new(pattern).expect("kindle regex"))
}

/// 32 进制引用号。
fn base32(digits: &[u8]) -> Option<u32> {
    u32::from_str_radix(std::str::from_utf8(digits).ok()?, 32).ok()
}

pub fn convert(
    book: &mut Book,
    text: &[u8],
    resources: &Resources,
    budget: &mut Budget,
) -> Result<Content, FfiError> {
    let header = book.header.clone();
    let flows = split_flows(book, text)?;
    let (mut parts, fragments) = build_parts(book, flows[0], budget)?;
    let ncx = match header.ncx {
        Some(at) => read_ncx(&mut book.pdb, at, header.encoding, budget)?,
        None => Vec::new(),
    };

    let mut anchors = Anchors::new(&parts, &fragments);
    let mut positions = Vec::new();
    collect_positions(&ncx, &mut positions);
    for part in &parts {
        for m in position_regex().captures_iter(&part.html) {
            positions.extend(base32(&m[1]).zip(base32(&m[2])));
        }
    }
    budget.take(positions.len() * TARGET_BYTES)?;
    for (fragment, offset) in positions {
        anchors.request(fragment, offset);
    }
    anchors.place(&mut parts);

    let mut styles = Vec::new();
    let mut graphics: Vec<Option<InlineSvg<'_>>> = vec![None];
    for (i, flow) in flows.iter().enumerate().skip(1) {
        graphics.push(InlineSvg::parse(flow));
        if !is_svg(flow) {
            let css = replace_media(flow, resources);
            let css = decode(header.encoding, &css)
                .replace("<![CDATA[", "")
                .replace("]]>", "");
            budget.take(css.len())?;
            styles.push((format!("styles/{i:04}.css"), css));
        }
    }

    let mut chapters = Vec::with_capacity(parts.len());
    for (i, part) in parts.into_iter().enumerate() {
        let html = inline_svg(&part.html, &graphics, budget)?;
        let html = replace_media(&html, resources);
        let mut linked = Ok(());
        let html = position_regex().replace_all(&html, |m: &Captures<'_>| {
            let link = base32(&m[1])
                .zip(base32(&m[2]))
                .and_then(|(f, o)| anchors.link(f, o))
                .map(|(part, id)| format!("{}{}", chapter_name(part), suffix(id)))
                .unwrap_or_else(|| "#".to_string())
                .into_bytes();
            if linked.is_ok() {
                linked = budget.take(link.len());
            }
            if linked.is_ok() { link } else { Vec::new() }
        });
        linked?;
        let html = drop_magnified_copies(&html);
        let xhtml = tidy(&decode(header.encoding, &html));
        budget.take(xhtml.len())?;
        chapters.push(Chapter {
            href: format!("text/{}", chapter_name(i)),
            xhtml,
        });
    }
    let toc = TocItem::from_ncx(&ncx, &|item: &NcxItem| {
        let (part, id) = match item.fragment {
            Some((fragment, offset)) => anchors.link(fragment, offset)?,
            None => (anchors.part_at(item.position as usize)?, ""),
        };
        Some(format!("text/{}{}", chapter_name(part), suffix(id)))
    });
    Ok(Content {
        chapters,
        styles,
        toc,
    })
}

fn chapter_name(part: usize) -> String {
    format!("part{part:04}.xhtml")
}

fn suffix(id: &str) -> String {
    if id.is_empty() {
        String::new()
    } else {
        format!("#{}", super::epub::escaped(id))
    }
}

fn collect_positions(items: &[NcxItem], out: &mut Vec<(u32, u32)>) {
    for item in items {
        out.extend(item.fragment);
        collect_positions(&item.children, out);
    }
}

/// 按 FDST 切成各段流；没有 FDST 就只有正文一段。各段依次排开、互不重叠：重叠的表能让同一段字节展开
/// 几万份。
fn split_flows<'a>(book: &mut Book, text: &'a [u8]) -> Result<Vec<&'a [u8]>, FfiError> {
    let Some(at) = book.header.fdst else {
        return Ok(vec![text]);
    };
    let bad = || corrupt("damaged flow table");
    let record = book.pdb.record(at)?;
    if !record.starts_with(b"FDST") {
        return Err(bad());
    }
    let table = be32(&record, 4).ok_or_else(bad)? as usize;
    let count = be32(&record, 8).ok_or_else(bad)? as usize;
    if count == 0 || count > MAX_FLOWS {
        return Err(bad());
    }
    let mut flows = Vec::with_capacity(count);
    let mut previous = 0usize;
    for i in 0..count {
        let start = be32(&record, table.checked_add(i * 8).ok_or_else(bad)?).ok_or_else(bad)?;
        let end = be32(&record, table + i * 8 + 4).ok_or_else(bad)?;
        let (start, end) = (start as usize, end as usize);
        if start < previous {
            return Err(bad());
        }
        flows.push(text.get(start..end).ok_or_else(bad)?);
        previous = end;
    }
    Ok(flows)
}

/// 骨架 + 片段 → 各章。骨架后面紧跟着它的各个片段，依次插进骨架里登记的位置；各章在正文里也依次排开、
/// 互不重叠（[Anchors::part_at] 的二分同样以此为前提）。
fn build_parts(
    book: &mut Book,
    text: &[u8],
    budget: &mut Budget,
) -> Result<(Vec<Part>, Vec<Fragment>), FfiError> {
    let bad = || corrupt("damaged KF8 text layout");
    let skeletons = Index::read(
        &mut book.pdb,
        book.header.skeletons.ok_or_else(bad)?,
        budget,
    )?;
    if skeletons.entries.len() > MAX_CHAPTERS {
        return Err(too_large("the book has too many chapters"));
    }
    let fragments: Vec<Fragment> = match book.header.fragments {
        None => Vec::new(),
        Some(at) => Index::read(&mut book.pdb, at, budget)?
            .entries
            .iter()
            .map(|e| {
                Some(Fragment {
                    insert_at: std::str::from_utf8(&e.name).ok()?.trim().parse().ok()?,
                    length: e.value(6, 1)? as usize,
                })
            })
            .collect::<Option<_>>()
            .ok_or_else(bad)?,
    };
    let mut parts = Vec::with_capacity(skeletons.entries.len());
    let mut next = 0usize;
    let mut moved = 0u64;
    let mut previous = 0usize;
    for skeleton in &skeletons.entries {
        let count = skeleton.value(1, 0).ok_or_else(bad)? as usize;
        let start = skeleton.value(6, 0).ok_or_else(bad)? as usize;
        let length = skeleton.value(6, 1).ok_or_else(bad)? as usize;
        let mut at = start.checked_add(length).ok_or_else(bad)?;
        if start < previous {
            return Err(bad());
        }
        let frame = text.get(start..at).ok_or_else(bad)?;
        budget.take(length)?;
        let mut html = frame.to_vec();
        for _ in 0..count {
            let fragment = fragments.get(next).ok_or_else(bad)?;
            next += 1;
            let end = at.checked_add(fragment.length).ok_or_else(bad)?;
            let piece = text.get(at..end).ok_or_else(bad)?;
            let insert = fragment
                .insert_at
                .checked_sub(start)
                .filter(|&i| i <= html.len())
                .ok_or_else(bad)?;
            budget.take(piece.len())?;
            moved = moved.saturating_add((html.len() - insert) as u64);
            if moved > MAX_SPLICE_BYTES {
                return Err(bad());
            }
            html.splice(insert..insert, piece.iter().copied());
            at = end;
        }
        previous = at;
        parts.push(Part {
            start,
            end: at,
            html,
        });
    }
    if parts.is_empty() {
        return Err(corrupt("the book has no chapters"));
    }
    Ok((parts, fragments))
}

/// 内部链接的落点：先收集全部目标，再一次把缺 id 的标签补上，链接与目录都从这里取。
struct Anchors {
    ranges: Vec<(usize, usize)>,
    inserts: Vec<usize>,
    /// (章, 章内字节偏移) → 锚点 id（没有 = 章首）。
    targets: BTreeMap<(usize, usize), Option<Rc<str>>>,
}

impl Anchors {
    fn new(parts: &[Part], fragments: &[Fragment]) -> Self {
        Self {
            ranges: parts.iter().map(|p| (p.start, p.end)).collect(),
            inserts: fragments.iter().map(|f| f.insert_at).collect(),
            targets: BTreeMap::new(),
        }
    }

    fn part_at(&self, position: usize) -> Option<usize> {
        let i = self.ranges.partition_point(|&(start, _)| start <= position);
        let i = i.checked_sub(1)?;
        (position < self.ranges[i].1.max(self.ranges[i].0 + 1)).then_some(i)
    }

    fn locate(&self, fragment: u32, offset: u32) -> Option<(usize, usize)> {
        let position = self
            .inserts
            .get(fragment as usize)?
            .checked_add(offset as usize)?;
        let part = self.part_at(position)?;
        Some((part, position - self.ranges[part].0))
    }

    fn request(&mut self, fragment: u32, offset: u32) {
        if let Some(target) = self.locate(fragment, offset) {
            self.targets.entry(target).or_default();
        }
    }

    fn link(&self, fragment: u32, offset: u32) -> Option<(usize, &str)> {
        let target = self.locate(fragment, offset)?;
        Some((
            target.0,
            self.targets.get(&target)?.as_deref().unwrap_or(""),
        ))
    }

    /// 给每个目标定 id：落点所在（或之后第一个）的开始标签自己有 id 就用它，没有就补一个。
    fn place(&mut self, parts: &mut [Part]) {
        for (i, part) in parts.iter_mut().enumerate() {
            let wanted: Vec<usize> = self
                .targets
                .range((i, 0)..=(i, usize::MAX))
                .map(|((_, at), _)| *at)
                .collect();
            if wanted.is_empty() {
                continue;
            }
            // 从前往后边拷边插，避免逐个插入搬动整章。
            let mut out = Vec::with_capacity(part.html.len() + wanted.len() * 24);
            let mut copied = 0usize;
            // 上一次用到的标签（起点, id）：多个偏移落进同一个标签时共用一个 id。
            let mut last: Option<(usize, Option<Rc<str>>)> = None;
            let mut tags = OpenTags::new(&part.html);
            for at in wanted {
                let Some((start, name_end, end)) = tags.at(at) else {
                    continue;
                };
                if last.as_ref().map(|(s, _)| *s) != Some(start) {
                    let id = match existing_id(&part.html[start..end]) {
                        // 过长的现成 id 不用：补第二个 id 会让标签不合法，只好指到章首。
                        Some(id) => (id.len() <= MAX_ANCHOR_ID).then(|| Rc::from(id)),
                        None => {
                            let id = format!("kindle-{at}");
                            out.extend_from_slice(&part.html[copied..name_end]);
                            out.extend_from_slice(format!(" id=\"{id}\"").as_bytes());
                            copied = name_end;
                            Some(Rc::from(id))
                        }
                    };
                    last = Some((start, id));
                }
                if let Some((_, id)) = &last {
                    self.targets.insert((i, at), id.clone());
                }
            }
            out.extend_from_slice(&part.html[copied..]);
            part.html = out;
        }
    }
}

/// 从前往后依次回答「[OpenTags::at] 所在的开始标签」：标签只扫一遍，所以落点再多也是线性的。
struct OpenTags<'a> {
    tags: std::iter::Peekable<regex::bytes::CaptureMatches<'static, 'a>>,
}

impl<'a> OpenTags<'a> {
    fn new(html: &'a [u8]) -> Self {
        static TAG: OnceLock<Regex> = OnceLock::new();
        Self {
            tags: regex(&TAG, r"(?s-u)<([A-Za-z][A-Za-z0-9:]*)[^>]*>")
                .captures_iter(html)
                .peekable(),
        }
    }

    /// [at] 所在的开始标签；不在标签里 / 在结束标签里就取之后第一个。返回 (起点, 标签名之后, 终点)。
    /// `<html>` / `<head>` 里的不算（锚点打在那里没有意义），找到 `<body>` 本身也不算，等于章首。
    /// [at] 必须从小到大地问。
    fn at(&mut self, at: usize) -> Option<(usize, usize, usize)> {
        let ends_before = |m: &Captures<'_>| m.get(0).is_none_or(|w| w.end() <= at + 1);
        while self.tags.next_if(ends_before).is_some() {}
        let found = self.tags.peek()?;
        let whole = found.get(0)?;
        let name = found.get(1)?;
        let skip = [
            b"html".as_slice(),
            b"head",
            b"body",
            b"title",
            b"meta",
            b"link",
            b"style",
        ];
        if skip.iter().any(|s| name.as_bytes().eq_ignore_ascii_case(s)) {
            return None;
        }
        Some((whole.start(), name.end(), whole.end()))
    }
}

fn existing_id(tag: &[u8]) -> Option<String> {
    static ID: OnceLock<Regex> = OnceLock::new();
    let found = regex(&ID, r#"(?i-u)\sid\s*=\s*(?:"([^"]+)"|'([^']+)')"#).captures(tag)?;
    let value = found.get(1).or_else(|| found.get(2))?;
    // 属性值里的转义先还原，写进链接时再统一转义。
    std::str::from_utf8(value.as_bytes())
        .ok()
        .map(|s| s.replace("&amp;", "&").replace("&quot;", "\""))
}

fn position_regex() -> &'static Regex {
    static POSITION: OnceLock<Regex> = OnceLock::new();
    regex(
        &POSITION,
        r"(?-u)kindle:pos:fid:([0-9A-Va-v]{1,6}):off:([0-9A-Va-v]{1,10})",
    )
}

/// `kindle:embed` → 图片 / 字体路径，`kindle:flow` → 样式表路径。章节与样式表都在 `OEBPS/` 下一层，
/// 相对路径一样。
fn replace_media(data: &[u8], resources: &Resources) -> Vec<u8> {
    static MEDIA: OnceLock<Regex> = OnceLock::new();
    regex(
        &MEDIA,
        r"(?-u)kindle:(embed|flow):([0-9A-Va-v]{1,6})(?:\?mime=[0-9A-Za-z/+.\-]*)?",
    )
    .replace_all(data, |m: &Captures<'_>| {
        let number = base32(&m[2]).unwrap_or(0);
        if &m[1] == b"flow" {
            format!("../styles/{number:04}.css").into_bytes()
        } else {
            match resources.get(number) {
                Some(r) => format!("../{}", r.href).into_bytes(),
                None => format!("../images/missing-{number:05}").into_bytes(),
            }
        }
    })
    .into_owned()
}

fn is_svg(flow: &[u8]) -> bool {
    static SVG: OnceLock<Regex> = OnceLock::new();
    let head = &flow[..flow.len().min(4096)];
    regex(&SVG, r"(?i-u)<svg[\s>]").is_match(head)
}

/// 一段 SVG 流内联进章节时的样子：去掉 `<svg` 之前的 XML 声明 / DOCTYPE，补上所需的命名空间。每段只认
/// 一次，不随引用次数重复扫。
struct InlineSvg<'a> {
    open: String,
    rest: &'a [u8],
}

impl<'a> InlineSvg<'a> {
    fn parse(flow: &'a [u8]) -> Option<Self> {
        static OPEN: OnceLock<Regex> = OnceLock::new();
        if !is_svg(flow) {
            return None;
        }
        let tag = regex(&OPEN, r"(?is-u)<svg\b[^>]*>").find(flow)?;
        let declared = tag.as_bytes();
        let has = |name: &[u8]| declared.windows(name.len()).any(|w| w == name);
        let mut open = String::from("<svg");
        if !has(b"xmlns=") {
            open.push_str(" xmlns=\"http://www.w3.org/2000/svg\"");
        }
        if !has(b"xmlns:xlink") {
            open.push_str(" xmlns:xlink=\"http://www.w3.org/1999/xlink\"");
        }
        Some(Self {
            open,
            rest: &flow[tag.start() + 4..],
        })
    }
}

/// 引用 SVG 流的 `<img>` 换成内联的 `<svg>`：转换前它本来就是内联的，而浏览器不会替
/// `<img src="x.svg">` 里的 SVG 去取它引用的页图。
fn inline_svg(
    html: &[u8],
    graphics: &[Option<InlineSvg<'_>>],
    budget: &mut Budget,
) -> Result<Vec<u8>, FfiError> {
    static IMG: OnceLock<Regex> = OnceLock::new();
    let img = regex(
        &IMG,
        r"(?i-u)<(?:img|image|embed)\b[^<>]*?kindle:flow:([0-9A-V]{1,6})[^<>]*>",
    );
    let mut out = Vec::with_capacity(html.len());
    let mut copied = 0usize;
    for m in img.captures_iter(html) {
        let Some(whole) = m.get(0) else { continue };
        let Some(svg) = base32(&m[1])
            .and_then(|n| graphics.get(n as usize))
            .and_then(Option::as_ref)
        else {
            continue;
        };
        // 同一段可以被引用很多次，每次都是一份新的。
        budget.take(svg.open.len() + svg.rest.len())?;
        out.extend_from_slice(&html[copied..whole.start()]);
        copied = whole.end();
        out.extend_from_slice(svg.open.as_bytes());
        out.extend_from_slice(svg.rest);
    }
    out.extend_from_slice(&html[copied..]);
    Ok(out)
}

/// 固定版式漫画的「点一下放大这一格」把同一张页图在页里再放几份（平时隐藏）。那不是新的一页，
/// 只留第一份，否则一页会变成五页。
pub(super) fn drop_magnified_copies(html: &[u8]) -> Vec<u8> {
    static MAGNIFY: OnceLock<Regex> = OnceLock::new();
    static IMG: OnceLock<Regex> = OnceLock::new();
    if !regex(&MAGNIFY, r"(?-u)app-amzn-magnify").is_match(html) {
        return html.to_vec();
    }
    let img = regex(
        &IMG,
        r#"(?is-u)<img\b[^<>]*?\ssrc\s*=\s*["']([^"'<>]*)["'][^<>]*/>"#,
    );
    let mut seen = std::collections::HashSet::new();
    img.replace_all(html, |m: &Captures<'_>| {
        if seen.insert(m[1].to_vec()) {
            m[0].to_vec()
        } else {
            Vec::new()
        }
    })
    .into_owned()
}

/// 去掉 kindlegen 给每个标签加的 `aid`，补上 XHTML 命名空间。
fn tidy(html: &str) -> String {
    static AID: OnceLock<regex::Regex> = OnceLock::new();
    let aid = AID.get_or_init(|| {
        regex::Regex::new(r#"(<[A-Za-z][^<>]*?)\said\s*=\s*(?:"[^"<>]*"|'[^'<>]*')"#)
            .expect("kindle regex")
    });
    let mut out = aid.replace_all(html, "$1").into_owned();
    if let Some(at) = out.find("<html") {
        let end = out[at..].find('>').map_or(out.len(), |e| at + e);
        if !out[at..end].contains("xmlns=") {
            out.insert_str(at + 5, " xmlns=\"http://www.w3.org/1999/xhtml\"");
        }
    }
    out
}
