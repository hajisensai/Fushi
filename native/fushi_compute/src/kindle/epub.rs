//! 把转好的章节 / 样式 / 目录写成一棵解开的 EPUB 目录树（`mimetype`、`META-INF/`、`OEBPS/`）。
//!
//! 产物只由输入文件决定（没有时间戳、没有随机 id）：同一本书在哪台设备上导入都得到同样的字节。

use std::fs;
use std::path::{Path, PathBuf};

use fushi_ffi_core::FfiError;

use super::budget::{Budget, Sink};
use super::index::NcxItem;
use super::pdb::{Header, too_large};
use super::resources::Resources;

/// 往目标目录写文件，按实际写出量封顶。
pub struct Output {
    root: PathBuf,
    /// 0 = 不限。
    max_bytes: u64,
    pub bytes: u64,
    pub files: u64,
}

impl Output {
    pub fn new(root: &Path, max_bytes: u64) -> Self {
        Self {
            root: root.to_path_buf(),
            max_bytes,
            bytes: 0,
            files: 0,
        }
    }

    /// [relative] 只由本模块生成（固定目录 + 数字文件名），不含来自书里的文字。
    pub fn write(&mut self, relative: &str, data: &[u8]) -> Result<(), FfiError> {
        self.bytes += data.len() as u64;
        if self.max_bytes != 0 && self.bytes > self.max_bytes {
            return Err(too_large("the book expands beyond the allowed size"));
        }
        let path = self.root.join(relative);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| FfiError::io("create book directory", e))?;
        }
        fs::write(&path, data).map_err(|e| FfiError::io("write book file", e))?;
        self.files += 1;
        Ok(())
    }
}

/// 一章。
pub struct Chapter {
    /// 相对 `OEBPS/`。
    pub href: String,
    pub xhtml: String,
}

/// 目录的一项，`href` 相对 `OEBPS/`。
pub struct TocItem {
    pub label: String,
    pub href: String,
    pub children: Vec<TocItem>,
}

impl TocItem {
    /// 把索引里的目录树换成带链接的；[link] 给不出去处的项去掉、子项提上来。名字从 [items] 里移过来，
    /// 不再复制；链接一条不到 2 KB，逐条扣。
    pub fn from_ncx(
        items: Vec<NcxItem>,
        link: &dyn Fn(&NcxItem) -> Option<String>,
        budget: &mut Budget,
    ) -> Result<Vec<TocItem>, FfiError> {
        let mut out = Vec::new();
        for mut item in items {
            let children = Self::from_ncx(std::mem::take(&mut item.children), link, budget)?;
            match link(&item) {
                Some(href) => {
                    budget.take(size_of::<TocItem>() + href.len())?;
                    out.push(TocItem {
                        label: item.label,
                        href,
                        children,
                    });
                }
                None => out.extend(children),
            }
        }
        Ok(out)
    }
}

/// 转换结果（不含图片 / 字体字节，那些在 [Resources] 里按需取）。
pub struct Content {
    pub chapters: Vec<Chapter>,
    pub styles: Vec<(String, String)>,
    pub toc: Vec<TocItem>,
}

/// 转义时要换掉的字符；XML 1.0 不允许的字符去掉（否则整章按 XML 解析失败）。
fn entity(c: char) -> Option<&'static str> {
    match c {
        '&' => Some("&amp;"),
        '<' => Some("&lt;"),
        '>' => Some("&gt;"),
        '"' => Some("&quot;"),
        '\t' | '\n' | '\r' => None,
        '\u{0}'..='\u{1F}' | '\u{FFFE}' | '\u{FFFF}' => Some(""),
        _ => None,
    }
}

/// XML 文本 / 属性转义。
pub fn escape(text: &str, out: &mut String) {
    for c in text.chars() {
        match entity(c) {
            Some(e) => out.push_str(e),
            None => out.push(c),
        }
    }
}

/// [escape] 会写出多少字节。
pub fn escaped_len(text: &str) -> usize {
    text.chars()
        .map(|c| entity(c).map_or(c.len_utf8(), str::len))
        .sum()
}

pub fn escaped(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    escape(text, &mut out);
    out
}

/// OPF 的 `<metadata>`：书名、作者、语言、ISBN、翻页方向等。没有的字段不写（不猜、不写占位值）。
fn metadata(header: &Header, cover_id: Option<&str>) -> String {
    let mut out = String::from(
        "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:opf=\"http://www.idpf.org/2007/opf\">\n",
    );
    let mut element = |name: &str, value: &str, attributes: &str| {
        out.push_str(&format!(
            "<dc:{name}{attributes}>{}</dc:{name}>\n",
            escaped(value)
        ));
    };
    let exth = &header.exth;
    if let Some(title) = header.display_title() {
        element("title", title, "");
    }
    for author in &exth.authors {
        element("creator", author, "");
    }
    if let Some(language) = header.language_tag() {
        element("language", &language, "");
    }
    if let Some(isbn) = &exth.isbn {
        element("identifier", &format!("urn:isbn:{isbn}"), " id=\"isbn\"");
    }
    if let Some(publisher) = &exth.publisher {
        element("publisher", publisher, "");
    }
    if let Some(description) = &exth.description {
        element("description", description, "");
    }
    for subject in &exth.subjects {
        element("subject", subject, "");
    }
    if let Some(date) = &exth.published {
        element("date", date, "");
    }
    if let Some(id) = cover_id {
        out.push_str(&format!("<meta name=\"cover\" content=\"{id}\"/>\n"));
    }
    if let Some(mode) = &exth.primary_writing_mode {
        out.push_str(&format!(
            "<meta name=\"primary-writing-mode\" content=\"{}\"/>\n",
            escaped(mode)
        ));
    }
    if exth.fixed_layout {
        out.push_str("<meta property=\"rendition:layout\">pre-paginated</meta>\n");
    }
    out.push_str("</metadata>\n");
    out
}

/// 只有元数据的 OPF：导入前查书名 / 语言用，不解正文。
pub fn metadata_opf(header: &Header) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\">\n{}</package>\n",
        metadata(header, None)
    )
}

/// 翻页方向：EXTH 明写的优先，其次 RESC 里留下的原 spine 声明，再次由书写方向推出。
fn page_progression(header: &Header, resources: &Resources) -> Option<&'static str> {
    let known = |s: &str| match s {
        "rtl" => Some("rtl"),
        "ltr" => Some("ltr"),
        _ => None,
    };
    if let Some(direction) = header.exth.page_progression.as_deref().and_then(known) {
        return Some(direction);
    }
    if let Some(resc) = &resources.resc {
        for (marker, direction) in [
            ("page-progression-direction=\"rtl\"", "rtl"),
            ("page-progression-direction=\"ltr\"", "ltr"),
        ] {
            if resc.contains(marker) {
                return Some(direction);
            }
        }
    }
    header
        .exth
        .primary_writing_mode
        .as_deref()
        .filter(|m| m.ends_with("-rl"))
        .map(|_| "rtl")
}

/// 写出除图片 / 字体之外的全部文件。
pub fn write_documents(
    out: &mut Output,
    header: &Header,
    resources: &Resources,
    content: &Content,
    budget: &mut Budget,
) -> Result<(), FfiError> {
    out.write("mimetype", b"application/epub+zip")?;
    out.write(
        "META-INF/container.xml",
        b"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>\n",
    )?;
    let cover = header
        .exth
        .cover_offset
        .and_then(|n| resources.get(n.checked_add(1)?))
        .filter(|r| r.is_image());

    let mut manifest = String::new();
    let mut spine = String::new();
    // 每行都是固定格式加序号，长度与书的内容无关；行数由章数 / 流数 / 记录数定，所以逐行扣。
    let mut item = |budget: &mut Budget, id: &str, href: &str, media_type: &str, extra: &str| {
        let line =
            format!("<item id=\"{id}\" href=\"{href}\" media-type=\"{media_type}\"{extra}/>\n");
        budget.take(line.len())?;
        manifest.push_str(&line);
        Ok::<_, FfiError>(())
    };
    for (i, chapter) in content.chapters.iter().enumerate() {
        item(
            budget,
            &format!("c{i}"),
            &chapter.href,
            "application/xhtml+xml",
            "",
        )?;
        let line = format!("<itemref idref=\"c{i}\"/>\n");
        budget.take(line.len())?;
        spine.push_str(&line);
        out.write(&format!("OEBPS/{}", chapter.href), chapter.xhtml.as_bytes())?;
    }
    for (i, (href, css)) in content.styles.iter().enumerate() {
        item(budget, &format!("s{i}"), href, "text/css", "")?;
        out.write(&format!("OEBPS/{href}"), css.as_bytes())?;
    }
    let mut cover_id = None;
    for (i, resource) in resources.iter().enumerate() {
        let id = format!("r{i}");
        let is_cover = cover.is_some_and(|c| c.href == resource.href);
        item(
            budget,
            &id,
            &resource.href,
            resource.media_type,
            if is_cover {
                " properties=\"cover-image\""
            } else {
                ""
            },
        )?;
        if is_cover {
            cover_id = Some(id);
        }
    }
    item(budget, "ncx", "toc.ncx", "application/x-dtbncx+xml", "")?;
    let direction = page_progression(header, resources)
        .map(|d| format!(" page-progression-direction=\"{d}\""))
        .unwrap_or_default();
    // 元数据全部出自不超过 1 MB 的书头记录。
    let metadata = metadata(header, cover_id.as_deref());
    budget.take(metadata.len() + manifest.len() + spine.len() + 512)?;
    let opf = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\">\n{metadata}<manifest>\n{manifest}</manifest>\n<spine toc=\"ncx\"{direction}>\n{spine}</spine>\n</package>\n"
    );
    out.write("OEBPS/content.opf", opf.as_bytes())?;

    let mut ncx = Sink::new(budget);
    ncx.push(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\"><head/><docTitle><text>",
    )?;
    ncx.escaped(header.display_title().unwrap_or_default())?;
    ncx.push("</text></docTitle><navMap>\n")?;
    let mut order = 0;
    write_nav_points(&content.toc, &mut order, &mut ncx)?;
    ncx.push("</navMap></ncx>\n")?;
    out.write("OEBPS/toc.ncx", ncx.finish().as_bytes())
}

/// 递归深度由读目录时的层数上限封住。
fn write_nav_points(
    items: &[TocItem],
    order: &mut usize,
    out: &mut Sink<'_>,
) -> Result<(), FfiError> {
    for item in items {
        *order += 1;
        out.push(&format!(
            "<navPoint id=\"n{order}\" playOrder=\"{order}\"><navLabel><text>"
        ))?;
        out.escaped(&item.label)?;
        out.push("</text></navLabel><content src=\"")?;
        out.escaped(&item.href)?;
        out.push("\"/>")?;
        write_nav_points(&item.children, order, out)?;
        out.push("</navPoint>\n")?;
    }
    Ok(())
}

/// 写出图片与字体。
pub fn write_media(
    out: &mut Output,
    pdb: &mut super::pdb::Pdb,
    resources: &Resources,
    budget: &mut Budget,
) -> Result<(), FfiError> {
    for resource in resources.iter() {
        out.write(
            &format!("OEBPS/{}", resource.href),
            &resource.read(pdb, budget)?,
        )?;
    }
    Ok(())
}

/// 正文没引用到的封面补成第一页：转换器会把「只有封面图」的那一页从正文里去掉。
pub fn cover_chapter(href: &str) -> Chapter {
    Chapter {
        href: "text/cover.xhtml".to_string(),
        xhtml: format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title></title></head><body><div><img src=\"../{href}\" alt=\"\"/></div></body></html>\n"
        ),
    }
}
