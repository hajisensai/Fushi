use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use super::text::{HuffCdic, palmdoc, trim_trailing};
use super::{ffc_kindle_inspect, ffc_kindle_unpack, inspect, parts, unpack};
use crate::status;

const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest-of-image";
const JPEG: &[u8] = b"\xff\xd8\xff\xe0rest-of-image";

struct Temp(PathBuf);

impl Temp {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let dir = std::env::temp_dir().join(format!(
            "ffc_kindle_{}_{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }

    fn file(&self, data: &[u8]) -> PathBuf {
        let path = self.0.join("book.mobi");
        fs::write(&path, data).unwrap();
        path
    }

    fn out(&self) -> PathBuf {
        self.0.join("out")
    }

    fn text(&self, relative: &str) -> String {
        fs::read_to_string(self.out().join(relative)).unwrap_or_else(|e| panic!("{relative}: {e}"))
    }

    fn chapters(&self) -> Vec<String> {
        let opf = self.text("OEBPS/content.opf");
        let href = regex::Regex::new(r#"href="(text/[^"]+)""#).unwrap();
        href.captures_iter(&opf)
            .map(|m| self.text(&format!("OEBPS/{}", &m[1])))
            .collect()
    }
}

impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn sample(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("testdata/kindle")
        .join(name)
}

fn pdb(records: &[Vec<u8>]) -> Vec<u8> {
    let mut out = vec![0u8; 60];
    out.extend_from_slice(b"BOOKMOBI");
    out.extend_from_slice(&[0; 8]);
    out.extend_from_slice(&(records.len() as u16).to_be_bytes());
    let mut at = 78 + records.len() * 8;
    for r in records {
        out.extend_from_slice(&(at as u32).to_be_bytes());
        out.extend_from_slice(&[0; 4]);
        at += r.len();
    }
    for r in records {
        out.extend_from_slice(r);
    }
    out
}

struct Book7 {
    compression: u16,
    encryption: u16,
    text: Vec<Vec<u8>>,
    images: Vec<Vec<u8>>,
    huff: Vec<Vec<u8>>,
    exth: Vec<(u32, Vec<u8>)>,
}

impl Book7 {
    fn new(html: &str) -> Self {
        Self {
            compression: 1,
            encryption: 0,
            text: html.as_bytes().chunks(4096).map(<[u8]>::to_vec).collect(),
            images: Vec::new(),
            huff: Vec::new(),
            exth: Vec::new(),
        }
    }

    fn build(&self) -> Vec<u8> {
        const HEADER: usize = 0xE8;
        let mut r = vec![0u8; 16 + HEADER];
        let first_image = 1 + self.text.len();
        let total: usize = self.text.iter().map(Vec::len).sum();
        let mut put = |at: usize, v: &[u8]| r[at..at + v.len()].copy_from_slice(v);
        put(0, &self.compression.to_be_bytes());
        put(4, &(total as u32).to_be_bytes());
        put(8, &(self.text.len() as u16).to_be_bytes());
        put(10, &4096u16.to_be_bytes());
        put(12, &self.encryption.to_be_bytes());
        put(16, b"MOBI");
        put(0x14, &(HEADER as u32).to_be_bytes());
        put(0x1C, &65001u32.to_be_bytes());
        put(0x24, &6u32.to_be_bytes());
        put(0x5C, &0x11u32.to_be_bytes());
        put(0x6C, &(first_image as u32).to_be_bytes());
        put(0x80, &0x40u32.to_be_bytes());
        put(0xF4, &u32::MAX.to_be_bytes());
        if !self.huff.is_empty() {
            put(
                0x70,
                &((first_image + self.images.len()) as u32).to_be_bytes(),
            );
            put(0x74, &(self.huff.len() as u32).to_be_bytes());
        }
        let items: Vec<u8> = self
            .exth
            .iter()
            .flat_map(|(k, v)| {
                let mut e = k.to_be_bytes().to_vec();
                e.extend_from_slice(&((v.len() + 8) as u32).to_be_bytes());
                e.extend_from_slice(v);
                e
            })
            .collect();
        r.extend_from_slice(b"EXTH");
        r.extend_from_slice(&((items.len() + 12) as u32).to_be_bytes());
        r.extend_from_slice(&(self.exth.len() as u32).to_be_bytes());
        r.extend_from_slice(&items);
        let mut records = vec![r];
        records.extend(self.text.iter().cloned());
        records.extend(self.images.iter().cloned());
        records.extend(self.huff.iter().cloned());
        pdb(&records)
    }
}

fn unpack_all(temp: &Temp, data: &[u8]) -> Result<super::UnpackStats, i32> {
    unpack(&temp.file(data), &temp.out(), parts::ALL, 0).map_err(|e| e.report())
}

/// 章节必须是合法 XML：阅读器与同步对端都可能按 XHTML 严格解析。这里只核标签配平与转义。
fn assert_well_formed(xhtml: &str) {
    let tag = regex::Regex::new(r"<(/?)([A-Za-z][\w:.-]*)([^<>]*?)(/?)>").unwrap();
    let mut open: Vec<String> = Vec::new();
    for m in tag.captures_iter(xhtml) {
        if &m[1] == "/" {
            assert_eq!(open.pop().as_deref(), Some(&m[2]), "{xhtml}");
        } else if m[4].is_empty() {
            open.push(m[2].to_string());
        }
    }
    assert!(open.is_empty(), "未关闭 {open:?}: {xhtml}");
}

#[test]
fn calibre_novels_convert_in_every_container() {
    for name in ["novel_kf7.mobi", "novel_joint.mobi", "novel_kf8.azw3"] {
        let temp = Temp::new();
        unpack(&sample(name), &temp.out(), parts::ALL, 0).unwrap_or_else(|e| panic!("{name}: {e}"));
        let opf = temp.text("OEBPS/content.opf");
        assert!(
            opf.contains("<dc:title>試験の本</dc:title>"),
            "{name}: {opf}"
        );
        assert!(
            opf.contains("<dc:creator>作者名</dc:creator>"),
            "{name}: {opf}"
        );
        assert!(
            opf.contains("<dc:language>ja</dc:language>"),
            "{name}: {opf}"
        );
        assert!(opf.contains("properties=\"cover-image\""), "{name}: {opf}");
        let chapters = temp.chapters();
        let all = chapters.concat();
        chapters.iter().for_each(|c| assert_well_formed(c));
        assert!(
            chapters.len() >= 3,
            "{name}: 封面 + 两章，得到 {}",
            chapters.len()
        );
        for text in [
            "第一章 はじまり",
            "第1章の39行目",
            "節の見出し",
            "第3章の19行目",
        ] {
            assert_eq!(all.matches(text).count(), 1, "{name}: {text}");
        }
        // calibre 写 KF7 时自己就把 ruby 标签丢了，只剩文字。
        let ruby = if name.contains("kf7") {
            "試験しけん"
        } else {
            "<rt>しけん</rt>"
        };
        assert_eq!(all.matches(ruby).count(), 80, "{name}");
        assert!(!all.contains("kindle:"), "{name}: 有没换掉的内部引用");
        // 正文里的页图都真的写出来了。
        let src = regex::Regex::new(r#"src="\.\./([^"]+)""#).unwrap();
        for m in src.captures_iter(&all) {
            assert!(
                temp.out().join("OEBPS").join(&m[1]).is_file(),
                "{name}: {}",
                &m[1]
            );
        }
        // 目录：两章 + 一节，每条都指到存在的文件与存在的锚点，且锚点就在对应标题上。
        let ncx = temp.text("OEBPS/toc.ncx");
        let entry = regex::Regex::new(
            r##"<text>([^<]*)</text></navLabel><content src="([^"#]+)(?:#([^"]*))?""##,
        )
        .unwrap();
        let labels: Vec<String> = entry
            .captures_iter(&ncx)
            .map(|m| m[1].to_string())
            .collect();
        assert_eq!(labels, ["第一章", "第二章", "節"], "{name}: {ncx}");
        for m in entry.captures_iter(&ncx) {
            let chapter = temp.text(&format!("OEBPS/{}", &m[2]));
            let from = match m.get(3) {
                Some(id) => chapter
                    .find(&format!("id=\"{}\"", id.as_str()))
                    .unwrap_or_else(|| panic!("{name}: 目录锚点 {} 不存在", id.as_str())),
                None => 0,
            };
            let heading = match &m[1] {
                "第一章" => "第一章 はじまり",
                "第二章" => "第二章 つづき",
                _ => "節の見出し",
            };
            let distance = chapter[from..].find(heading).unwrap_or_else(|| {
                panic!("{name}: 「{}」没有指到 {heading}", &m[1]);
            });
            assert!(
                distance < 600,
                "{name}: 「{}」离 {heading} 有 {distance} 字节",
                &m[1]
            );
        }
        // 正文里的站内链接。
        let link =
            regex::Regex::new(r##"<a [^>]*href="([^"#]+)#([^"]+)"[^>]*>第二章の途中へ"##).unwrap();
        let m = link
            .captures(&all)
            .unwrap_or_else(|| panic!("{name}: 站内链接没转出来"));
        let target = temp.text(&format!("OEBPS/text/{}", &m[1]));
        let at = target.find(&format!("id=\"{}\"", &m[2])).expect("链接锚点");
        assert!(
            target[at..].find("節の見出し").expect("落点") < 200,
            "{name}"
        );
    }
}

#[test]
fn kf8_keeps_styles_and_direction() {
    let temp = Temp::new();
    unpack(&sample("novel_kf8.azw3"), &temp.out(), parts::ALL, 0).unwrap();
    assert!(
        temp.text("OEBPS/content.opf")
            .contains("page-progression-direction=\"rtl\"")
    );
    let chapters = temp.chapters();
    let style = regex::Regex::new(r#"href="\.\./(styles/\d+\.css)""#).unwrap();
    let css = &style.captures(&chapters[1]).expect("章节引用样式表")[1];
    assert!(temp.text(&format!("OEBPS/{css}")).contains("text-indent"));
}

#[test]
fn calibre_comics_give_one_image_per_page_in_order() {
    for name in ["comic_kf7.mobi", "comic_joint.mobi", "comic_kf8.azw3"] {
        let temp = Temp::new();
        unpack(&sample(name), &temp.out(), parts::ALL, 0).unwrap_or_else(|e| panic!("{name}: {e}"));
        let chapters = temp.chapters();
        let image = regex::Regex::new(r#"(?:src|xlink:href)="\.\./(images/[^"]+)""#).unwrap();
        let pages: Vec<Vec<u8>> = chapters
            .iter()
            .flat_map(|c| {
                image
                    .captures_iter(c)
                    .map(|m| m[1].to_string())
                    .collect::<Vec<_>>()
            })
            .map(|href| fs::read(temp.out().join("OEBPS").join(href)).unwrap())
            .collect();
        assert_eq!(pages.len(), 5, "{name}: {chapters:?}");
        assert!(chapters.iter().all(|c| !super::has_text(c)), "{name}");
        for (i, a) in pages.iter().enumerate() {
            assert!(
                pages[i + 1..].iter().all(|b| a != b),
                "{name}: 第 {i} 页重复"
            );
        }
        assert!(inspect(&sample(name)).unwrap().1 >= 5, "{name}");
    }
}

#[test]
fn two_stage_unpack_writes_the_same_tree() {
    let (whole, staged) = (Temp::new(), Temp::new());
    let path = sample("comic_kf8.azw3");
    let all = unpack(&path, &whole.out(), parts::ALL, 0).unwrap();
    let docs = unpack(&path, &staged.out(), parts::DOCUMENTS, 0).unwrap();
    assert!(!staged.out().join("OEBPS/images").exists(), "第一段不写图");
    let media = unpack(&path, &staged.out(), parts::MEDIA, 0).unwrap();
    assert_eq!(all.files, docs.files + media.files);
    assert_eq!(all.bytes, docs.bytes + media.bytes);
    let list = |root: PathBuf| {
        let mut files = Vec::new();
        let mut stack = vec![root.clone()];
        while let Some(dir) = stack.pop() {
            for entry in fs::read_dir(dir).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    stack.push(path);
                } else {
                    files.push((
                        path.strip_prefix(&root).unwrap().to_path_buf(),
                        fs::read(&path).unwrap(),
                    ));
                }
            }
        }
        files.sort();
        files
    };
    assert_eq!(list(whole.out()), list(staged.out()));
}

#[test]
fn kf7_splits_at_page_breaks_and_rewrites_markup() {
    let html = concat!(
        "<html><head><guide><reference type=\"toc\" filepos=0000000229 /></guide></head><body>",
        "<div align=\"center\"><p height=\"1em\" width=\"0pt\">A &amp; B<br>",
        "<img recindex=\"00001\" alt=x onclick=\"evil()\"></p><mbp:pagebreak/><mbp:pagebreak/>",
        "<p>still centered</p></div><mbp:pagebreak>",
        "<p><a filepos=",
    );
    let at =
        html.len() + "0000000000>next</a> <a filepos=0000000000>none</a></p><mbp:pagebreak/>".len();
    let toc = html.rfind("<p><a").unwrap();
    let html = format!(
        "{html}{at:010}>next</a> <a filepos=9999999999>none</a></p><mbp:pagebreak/><p>end 1 < 2</p></body></html>"
    )
    .replace("0000000229", &format!("{toc:010}"));
    let mut book = Book7::new(&html);
    book.images = vec![JPEG.to_vec()];
    book.exth = vec![(503, "書名 <1>".into()), (122, b"true".to_vec())];
    let temp = Temp::new();
    unpack_all(&temp, &book.build()).unwrap();
    let chapters = temp.chapters();
    assert_eq!(chapters.len(), 4, "{chapters:?}");
    chapters.iter().for_each(|c| assert_well_formed(c));
    assert!(
        chapters[0].contains("A &amp; B<br/><img alt=\"x\" src=\"../images/00001.jpg\"/>"),
        "{}",
        chapters[0]
    );
    assert!(
        chapters[0].contains("style=\"margin-top:1em;text-indent:0pt;\""),
        "{}",
        chapters[0]
    );
    assert!(!chapters[0].contains("onclick"));
    // 跨分页仍开着的外层标签在下一章继续生效。
    assert!(
        chapters[1].contains("<div align=\"center\"><p>still centered</p></div>"),
        "{}",
        chapters[1]
    );
    assert!(
        chapters[2].contains(&format!("href=\"part0003.xhtml#filepos{at}\"")),
        "{}",
        chapters[2]
    );
    assert!(
        chapters[3].contains(&format!("<a id=\"filepos{at}\"></a>")),
        "{}",
        chapters[3]
    );
    assert!(chapters[3].contains("end 1 &lt; 2"));
    // 没有 NCX：目录从 guide 登记的目录页取。
    let ncx = temp.text("OEBPS/toc.ncx");
    assert!(
        ncx.contains(&format!(
            "<text>next</text></navLabel><content src=\"text/part0003.xhtml#filepos{at}\"/>"
        )),
        "{ncx}"
    );
    let opf = temp.text("OEBPS/content.opf");
    assert!(opf.contains("<dc:title>書名 &lt;1&gt;</dc:title>"), "{opf}");
    assert!(opf.contains("pre-paginated"), "{opf}");
    assert!(
        opf.contains("<dc:language>ja</dc:language>"),
        "locale 字段兜底：{opf}"
    );
}

#[test]
fn unused_cover_is_added_to_text_books_only() {
    for (html, pages) in [
        ("<p>words</p><mbp:pagebreak/><p>more</p>", 3),
        (
            "<img recindex=\"1\"/><mbp:pagebreak/><img recindex=\"2\"/>",
            2,
        ),
    ] {
        let mut book = Book7::new(html);
        book.images = vec![PNG.to_vec(), PNG.to_vec(), JPEG.to_vec()];
        book.exth = vec![(201, 2u32.to_be_bytes().to_vec())];
        let temp = Temp::new();
        unpack_all(&temp, &book.build()).unwrap();
        assert_eq!(temp.chapters().len(), pages, "{html}");
        assert!(
            temp.text("OEBPS/content.opf").contains(
                "images/00003.jpg\" media-type=\"image/jpeg\" properties=\"cover-image\""
            )
        );
    }
}

/// 码长 [len] 的定长 HUFF 码：第 i 个词组的码字 = 全 1 - i。
fn huff_record(len: u32) -> Vec<u8> {
    let mut r = b"HUFF\0\0\0\x18".to_vec();
    r.extend_from_slice(&24u32.to_be_bytes());
    r.extend_from_slice(&(24u32 + 1024).to_be_bytes());
    r.extend_from_slice(&[0; 8]);
    let max = (1u32 << len) - 1;
    for _ in 0..256 {
        let terminal = if len <= 8 { 0x80 } else { 0 };
        r.extend_from_slice(&(max << 8 | terminal | len).to_be_bytes());
    }
    for l in 1..=32u32 {
        // 比 len 短的码不存在：最小码取得比任何码都大。
        let (low, high) = if l < len {
            ((1u32 << l), 0)
        } else if l == len {
            (0, max)
        } else {
            (0, 0)
        };
        r.extend_from_slice(&low.to_be_bytes());
        r.extend_from_slice(&high.to_be_bytes());
    }
    r
}

fn cdic_record(bits: u32, phrases: &[(&[u8], bool)]) -> Vec<u8> {
    let mut r = b"CDIC\0\0\0\x10".to_vec();
    r.extend_from_slice(&(phrases.len() as u32).to_be_bytes());
    r.extend_from_slice(&bits.to_be_bytes());
    let mut at = phrases.len() * 2;
    for (p, _) in phrases {
        r.extend_from_slice(&(at as u16).to_be_bytes());
        at += 2 + p.len();
    }
    for (p, plain) in phrases {
        r.extend_from_slice(&(p.len() as u16 | if *plain { 0x8000 } else { 0 }).to_be_bytes());
        r.extend_from_slice(p);
    }
    r
}

fn huff_encode(len: u32, symbols: &[u32]) -> Vec<u8> {
    let mut bits = String::new();
    for s in symbols {
        bits.push_str(&format!(
            "{:0width$b}",
            (1u32 << len) - 1 - s,
            width = len as usize
        ));
    }
    while bits.len() % 8 != 0 {
        bits.push('1');
    }
    bits.as_bytes()
        .chunks(8)
        .map(|b| u8::from_str_radix(std::str::from_utf8(b).unwrap(), 2).unwrap())
        .collect()
}

#[test]
fn huff_cdic_text_with_nested_phrases() {
    for len in [8, 9] {
        // 词组 2 = 词组 0 + 词组 1（压缩形式），词组 3 = 词组 2 + 词组 2。
        let two = huff_encode(len, &[0, 1]);
        let three = huff_encode(len, &[2, 2]);
        let phrases: [(&[u8], bool); 4] = [
            (b"<p>ab", true),
            (b"c</p>", true),
            (&two, false),
            (&three, false),
        ];
        let mut huff =
            HuffCdic::from_records(&huff_record(len), &[cdic_record(8, &phrases)]).unwrap();
        for _ in 0..2 {
            assert_eq!(
                huff.unpack(&huff_encode(len, &[3, 0, 1])).unwrap(),
                b"<p>abc</p><p>abc</p><p>abc</p>"
            );
        }
        let mut book = Book7::new("");
        book.compression = 17480;
        book.text = vec![huff_encode(len, &[3, 0, 1])];
        book.huff = vec![huff_record(len), cdic_record(8, &phrases)];
        let temp = Temp::new();
        unpack_all(&temp, &book.build()).unwrap();
        assert_eq!(temp.chapters().concat().matches("<p>abc</p>").count(), 3);
    }
}

#[test]
fn huff_phrase_cycles_and_expansion_are_rejected() {
    let own = huff_encode(8, &[0]);
    let mut huff =
        HuffCdic::from_records(&huff_record(8), &[cdic_record(8, &[(&own, false)])]).unwrap();
    assert_eq!(huff.unpack(&own).unwrap_err().report(), status::BAD_INPUT);
    // 每层翻 200 倍的词组：几层就到上限，不会真的展开。
    let seed = vec![b'x'; 200];
    let layers: Vec<Vec<u8>> = (0..10).map(|i| huff_encode(8, &vec![i; 200])).collect();
    let mut phrases: Vec<(&[u8], bool)> = vec![(&seed, true)];
    phrases.extend(layers.iter().map(|l| (l.as_slice(), false)));
    let mut huff = HuffCdic::from_records(&huff_record(8), &[cdic_record(8, &phrases)]).unwrap();
    assert_eq!(
        huff.unpack(&huff_encode(8, &[10])).unwrap_err().report(),
        status::KINDLE_TOO_LARGE
    );
}

#[test]
fn palmdoc_and_trailing_bytes() {
    let mut out = Vec::new();
    // 字面量、转义、空格 + 字符、回溯（距离 3、长度 6 → 重叠拷贝）。
    palmdoc(
        &[b'a', b'b', b'c', 2, 0xE3, 0x81, 0xE4, 0x80, (3 << 3) | 3],
        &mut out,
    )
    .unwrap();
    assert_eq!(out, b"abc\xE3\x81 d\x81 d\x81 d");
    assert_eq!(
        palmdoc(&[b'a', 0x80, 0xF8], &mut Vec::new())
            .unwrap_err()
            .report(),
        status::BAD_INPUT
    );
    // 两段附加数据（各自的长度写在末尾）+ 多字节尾巴。
    assert_eq!(
        trim_trailing(b"text\x00\x00\x82\x00\x00\x83", 0b111),
        b"text"
    );
    assert_eq!(trim_trailing(b"\xff", 0xFFFF), b"");
}

#[test]
fn drm_and_foreign_formats_are_told_apart() {
    let temp = Temp::new();
    let mut book = Book7::new("<p>secret</p>");
    book.encryption = 2;
    assert_eq!(
        unpack_all(&temp, &book.build()),
        Err(status::KINDLE_ENCRYPTED)
    );
    assert!(!temp.out().exists(), "加密的书一个文件都不写");
    assert_eq!(
        unpack_all(&temp, b"\xeaDRMION\xee\0\0\0\0"),
        Err(status::KINDLE_ENCRYPTED)
    );
    for other in [b"TPZ0-topaz".as_slice(), b"CONT\x02\0-kfx", &[b'x'; 200]] {
        assert_eq!(unpack_all(&temp, other), Err(status::KINDLE_UNSUPPORTED));
    }
    assert_eq!(unpack_all(&temp, b"short"), Err(status::BAD_INPUT));
    let mut replica = Book7::new("%MOP pdf");
    replica.compression = 1;
    assert_eq!(
        unpack_all(&temp, &replica.build()),
        Err(status::KINDLE_UNSUPPORTED)
    );
    // 混合文件里只有后一半加密也一样。
    let mut joint = fs::read(sample("novel_joint.mobi")).unwrap();
    let boundary = joint.windows(8).position(|w| w == b"BOUNDARY").unwrap();
    joint[boundary + 8 + 13] = 2;
    assert_eq!(unpack_all(&temp, &joint), Err(status::KINDLE_ENCRYPTED));
}

#[test]
fn output_is_capped_by_actual_bytes() {
    let temp = Temp::new();
    let error = unpack(&sample("comic_kf8.azw3"), &temp.out(), parts::ALL, 2000).unwrap_err();
    assert_eq!(error.report(), status::KINDLE_TOO_LARGE);
}

#[test]
fn magnified_copies_of_a_page_are_dropped() {
    let page = br#"<body><img class="p" src="a.jpg"/><a data-app-amzn-magnify='{"targetId":"t"}' class="app-amzn-magnify"></a><div id="t"><img src="a.jpg" style="x"/></div><img src="b.jpg"/></body>"#;
    let out = String::from_utf8(super::kf8::drop_magnified_copies(page)).unwrap();
    assert_eq!(out.matches("a.jpg").count(), 1);
    assert_eq!(out.matches("b.jpg").count(), 1);
    let plain = br#"<img src="a.jpg"/><img src="a.jpg"/>"#;
    assert_eq!(
        super::kf8::drop_magnified_copies(plain),
        plain,
        "没有放大标记的页不动"
    );
}

/// 损坏输入：对每份样本做确定性的随机改写 / 截断。只要求不 panic、能结束、给出已登记的失败码。
#[test]
fn damaged_files_never_panic() {
    let mut seed = 0x9E37_79B9_7F4A_7C15u64;
    let mut next = |n: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed % n.max(1) as u64) as usize
    };
    let temp = Temp::new();
    let (mut ok, mut failed) = (0, 0);
    for name in [
        "novel_kf7.mobi",
        "novel_joint.mobi",
        "novel_kf8.azw3",
        "comic_kf8.azw3",
    ] {
        let original = fs::read(sample(name)).unwrap();
        for round in 0..250 {
            let mut data = original.clone();
            for _ in 0..=next(6) {
                // 一半落在头部与索引集中的开头，其余全文件均匀。
                let at = if next(2) == 0 {
                    next(data.len().min(2048))
                } else {
                    next(data.len())
                };
                data[at] = [0, 0xFF, 0x7F, 0x80, next(256) as u8][next(5)];
            }
            if round % 10 == 0 {
                data.truncate(next(data.len()));
            }
            let _ = fs::remove_dir_all(temp.out());
            let path = temp.file(&data);
            let result = std::panic::catch_unwind(|| {
                unpack(&path, &temp.0.join("out"), parts::ALL, 64 << 20)
            });
            match result.unwrap_or_else(|_| panic!("{name} 第 {round} 轮 panic")) {
                Ok(_) => ok += 1,
                Err(e) => {
                    failed += 1;
                    assert_ne!(e.report(), status::PANIC);
                }
            }
        }
    }
    assert!(
        ok > 0 && failed > 0,
        "改写要同时覆盖成功与失败：{ok} / {failed}"
    );
}

#[test]
fn ffi_round_trip() {
    let temp = Temp::new();
    let path = sample("comic_joint.mobi");
    let path = path.to_str().unwrap();
    let dest = temp.out();
    let dest = dest.to_str().unwrap();
    let (mut files, mut bytes) = (0u64, 0u64);
    let call = |what: u32, files: &mut u64, bytes: &mut u64| unsafe {
        ffc_kindle_unpack(
            path.as_ptr(),
            path.len(),
            dest.as_ptr(),
            dest.len(),
            what,
            0,
            files,
            bytes,
        )
    };
    assert_eq!(call(0, &mut files, &mut bytes), status::INVALID_ARGUMENT);
    assert_eq!(call(8, &mut files, &mut bytes), status::INVALID_ARGUMENT);
    assert_eq!(call(parts::ALL, &mut files, &mut bytes), status::OK);
    assert!(files > 5 && bytes > 0);
    let (mut images, mut ptr, mut len) = (0u32, std::ptr::null_mut(), 0usize);
    unsafe {
        assert_eq!(
            ffc_kindle_inspect(path.as_ptr(), path.len(), &mut images, &mut ptr, &mut len),
            status::OK
        );
        let opf = std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).unwrap();
        assert!(opf.contains("色の漫画"));
        crate::ffc_free_bytes(ptr, len);
        let missing = "/nonexistent/book.mobi";
        assert_eq!(
            ffc_kindle_inspect(
                missing.as_ptr(),
                missing.len(),
                &mut images,
                &mut ptr,
                &mut len
            ),
            status::IO_ERROR
        );
        assert!(ptr.is_null());
    }
}
