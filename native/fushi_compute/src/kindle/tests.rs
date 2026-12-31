use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use super::budget::Budget;
use super::text::{HuffCdic, palmdoc, trim_trailing};
use super::{ffc_kindle_inspect, ffc_kindle_unpack, inspect, parts, unpack, unpack_within};
use crate::status;
use fushi_ffi_core::FfiError;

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

fn huff_cdic(huff: &[u8], cdic: &[u8]) -> Result<HuffCdic, FfiError> {
    let mut out = HuffCdic::new(huff)?;
    out.add_dictionary(cdic, &mut Budget::new())?;
    Ok(out)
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
        let mut huff = huff_cdic(&huff_record(len), &cdic_record(8, &phrases)).unwrap();
        for _ in 0..2 {
            assert_eq!(
                huff.unpack(&huff_encode(len, &[3, 0, 1]), &mut Budget::new())
                    .unwrap(),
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
    let mut huff = huff_cdic(&huff_record(8), &cdic_record(8, &[(&own, false)])).unwrap();
    assert_eq!(
        huff.unpack(&own, &mut Budget::new()).unwrap_err().report(),
        status::BAD_INPUT
    );
    // 每层翻 200 倍的词组：几层就到上限，不会真的展开。
    let seed = vec![b'x'; 200];
    let layers: Vec<Vec<u8>> = (0..10).map(|i| huff_encode(8, &vec![i; 200])).collect();
    let mut phrases: Vec<(&[u8], bool)> = vec![(&seed, true)];
    phrases.extend(layers.iter().map(|l| (l.as_slice(), false)));
    let mut huff = huff_cdic(&huff_record(8), &cdic_record(8, &phrases)).unwrap();
    assert_eq!(
        huff.unpack(&huff_encode(8, &[10]), &mut Budget::new())
            .unwrap_err()
            .report(),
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
    let out =
        String::from_utf8(super::kf8::drop_magnified_copies(page, &mut Budget::new()).unwrap())
            .unwrap();
    assert_eq!(out.matches("a.jpg").count(), 1);
    assert_eq!(out.matches("b.jpg").count(), 1);
    let plain = br#"<img src="a.jpg"/><img src="a.jpg"/>"#;
    assert!(
        !super::kf8::has_magnified_copies(plain),
        "没有放大标记的页不动"
    );
}

#[test]
fn container_mark_wins_over_a_title_that_looks_like_another_format() {
    // PalmDB 开头 32 字节是库名（取自书名）。
    for name in [b"CONTACT".as_slice(), b"TPZ story", b"PK stories"] {
        let temp = Temp::new();
        let mut data = Book7::new("<p>words</p>").build();
        data[..name.len()].copy_from_slice(name);
        unpack_all(&temp, &data).unwrap();
        assert!(temp.chapters()[0].contains("words"));
    }
}

/// 定长的可复现随机数。
struct Random(u64);

impl Random {
    fn below(&mut self, n: usize) -> usize {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 % n.max(1) as u64) as usize
    }
}

const SAMPLES: [&str; 6] = [
    "novel_kf7.mobi",
    "novel_joint.mobi",
    "novel_kf8.azw3",
    "comic_kf7.mobi",
    "comic_joint.mobi",
    "comic_kf8.azw3",
];

/// 一份损坏输入：不 panic、失败码是登记过的、写出的总量与耗时有界。返回是否转换成功。
///
/// 样本都只有几十 KB，正常转换不到 10 毫秒、写出不到 1 MB。
fn assert_survives(temp: &Temp, data: &[u8], what: &str) -> bool {
    const OUTPUT_LIMIT: u64 = 16 << 20;
    let _ = fs::remove_dir_all(temp.out());
    let path = temp.file(data);
    let started = std::time::Instant::now();
    let mut budget = Budget::new();
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        unpack_within(&path, &temp.out(), parts::ALL, OUTPUT_LIMIT, &mut budget)
    }))
    .unwrap_or_else(|_| panic!("{what}: panic"));
    let elapsed = started.elapsed();
    assert!(
        budget.peak() < 64 << 20,
        "{what}: 展开了 {} 字节",
        budget.peak()
    );
    assert!(elapsed.as_secs() < 10, "{what}: {elapsed:?}");
    match result {
        Ok(stats) => {
            assert!(stats.bytes <= OUTPUT_LIMIT, "{what}: {stats:?}");
            true
        }
        Err(e) => {
            let code = e.report();
            assert!(
                [
                    status::BAD_INPUT,
                    status::KINDLE_ENCRYPTED,
                    status::KINDLE_UNSUPPORTED,
                    status::KINDLE_TOO_LARGE
                ]
                .contains(&code),
                "{what}: {code}"
            );
            false
        }
    }
}

/// 加大轮数：`FFC_KINDLE_FUZZ=<倍数> cargo test --profile quick --lib kindle::tests::damaged`。
fn fuzz_scale() -> usize {
    std::env::var("FFC_KINDLE_FUZZ")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1)
}

/// 对每份样本做确定性的随机改写：整字节换成边界值 / 翻一位 / 抄别处的一段（表项互相重叠、乱序）。
#[test]
fn damaged_files_never_panic() {
    let mut random = Random(0x9E37_79B9_7F4A_7C15);
    let temp = Temp::new();
    let (mut ok, mut failed) = (0, 0);
    for name in SAMPLES {
        let original = fs::read(sample(name)).unwrap();
        // 各记录的开头是头部 / 索引表，最容易改出结构性错误。
        let count = usize::from(u16::from_be_bytes([original[76], original[77]]));
        let starts: Vec<usize> = (0..count)
            .map(|i| {
                let at = 78 + i * 8;
                u32::from_be_bytes(original[at..at + 4].try_into().unwrap()) as usize
            })
            .collect();
        for round in 0..200 * fuzz_scale() {
            let mut data = original.clone();
            for _ in 0..=random.below(6) {
                let at = match random.below(4) {
                    0 => random.below(data.len().min(2048)),
                    1 | 2 => starts[random.below(count)] + random.below(256),
                    _ => random.below(data.len()),
                }
                .min(data.len() - 1);
                match random.below(3) {
                    0 => data[at] = [0, 0xFF, 0x7F, 0x80, random.below(256) as u8][random.below(5)],
                    1 => data[at] ^= 1 << random.below(8),
                    _ => {
                        let len = [2, 4, 8, 16][random.below(4)].min(data.len() - at);
                        let from = random.below(data.len() - len + 1);
                        data.copy_within(from..from + len, at);
                    }
                }
            }
            if assert_survives(&temp, &data, &format!("{name} 第 {round} 轮")) {
                ok += 1;
            } else {
                failed += 1;
            }
        }
    }
    assert!(
        ok > 0 && failed > 0,
        "改写要同时覆盖成功与失败：{ok} / {failed}"
    );
}

#[test]
fn damaged_by_truncation_never_panics() {
    let temp = Temp::new();
    let step = (499 / fuzz_scale()).max(1);
    for name in SAMPLES {
        let original = fs::read(sample(name)).unwrap();
        for len in (0..original.len()).step_by(step) {
            assert_survives(&temp, &original[..len], &format!("{name} 截到 {len}"));
        }
    }
}

/// 单独的 KF8 书：一段不压缩的正文 + 骨架表 + 流表，第 0 号片段是插在正文开头的空片段（给链接当基准）。
struct Book8 {
    text: Vec<u8>,
    /// (起点, 长度)。
    skeletons: Vec<(u32, u32)>,
    flows: Vec<(u32, u32)>,
    ncx: Vec<Vec<u8>>,
    resources: Vec<Vec<u8>>,
}

fn forward(mut value: u32) -> Vec<u8> {
    let mut out = vec![value as u8 & 0x7F | 0x80];
    value >>= 7;
    while value != 0 {
        out.insert(0, value as u8 & 0x7F);
        value >>= 7;
    }
    out
}

/// 一张索引：主记录 + 每 2000 条一个数据记录 + CNCX。[tags] 是 (标签, 每组几个值, 掩码)。
fn index_records(tags: &[(u8, u8, u8)], entries: &[Vec<u8>], cncx: &[Vec<u8>]) -> Vec<Vec<u8>> {
    let mut master = vec![0u8; 192];
    master[..4].copy_from_slice(b"INDX");
    master[4..8].copy_from_slice(&192u32.to_be_bytes());
    let pages: Vec<&[Vec<u8>]> = entries.chunks(2000).collect();
    master[24..28].copy_from_slice(&(pages.len() as u32).to_be_bytes());
    master[52..56].copy_from_slice(&(cncx.len() as u32).to_be_bytes());
    master.extend_from_slice(b"TAGX");
    master.extend_from_slice(&(12 + (tags.len() as u32 + 1) * 4).to_be_bytes());
    master.extend_from_slice(&1u32.to_be_bytes());
    for (tag, values, mask) in tags {
        master.extend_from_slice(&[*tag, *values, *mask, 0]);
    }
    master.extend_from_slice(&[0, 0, 0, 1]);
    let mut out = vec![master];
    for page in pages {
        let mut data = vec![0u8; 192];
        data[..4].copy_from_slice(b"INDX");
        let mut table = b"IDXT".to_vec();
        for entry in page {
            table.extend_from_slice(&(data.len() as u16).to_be_bytes());
            data.extend_from_slice(entry);
        }
        let at = data.len() as u32;
        data[20..24].copy_from_slice(&at.to_be_bytes());
        data[24..28].copy_from_slice(&(page.len() as u32).to_be_bytes());
        data.extend_from_slice(&table);
        out.push(data);
    }
    out.extend_from_slice(cncx);
    out
}

impl Book8 {
    fn new(html: &str) -> Self {
        Self {
            text: html.as_bytes().to_vec(),
            skeletons: vec![(0, html.len() as u32)],
            flows: Vec::new(),
            ncx: Vec::new(),
            resources: Vec::new(),
        }
    }

    fn build(&self) -> Vec<u8> {
        const HEADER: usize = 0x108;
        let text: Vec<Vec<u8>> = self.text.chunks(4096).map(<[u8]>::to_vec).collect();
        let entries: Vec<Vec<u8>> = self
            .skeletons
            .iter()
            .enumerate()
            .map(|(i, (start, length))| {
                // 空名字；标签 1 = 片段数（只有第一章有），标签 6 = 起点与长度。
                [
                    vec![0, 0b101],
                    forward(u32::from(i == 0)),
                    forward(*start),
                    forward(*length),
                ]
                .concat()
            })
            .collect();
        let skeletons = index_records(&[(1, 1, 3), (6, 2, 12)], &entries, &[]);
        let fragment = [vec![1, b'0', 0b1], forward(0), forward(0)].concat();
        let fragments = index_records(&[(6, 2, 3)], &[fragment], &[]);
        let mut fdst = b"FDST\0\0\0\x0c".to_vec();
        fdst.extend_from_slice(&(self.flows.len() as u32).to_be_bytes());
        for (start, end) in &self.flows {
            fdst.extend_from_slice(&start.to_be_bytes());
            fdst.extend_from_slice(&end.to_be_bytes());
        }
        let resources_at = 1 + text.len();
        let skeleton_at = resources_at + self.resources.len();
        let fdst_at = skeleton_at + skeletons.len();
        let fragments_at = fdst_at + 1;
        let ncx_at = fragments_at + fragments.len();

        let mut r = vec![0u8; 16 + HEADER];
        let mut put = |at: usize, v: u32| r[at..at + 4].copy_from_slice(&v.to_be_bytes());
        put(4, self.text.len() as u32);
        put(0x14, HEADER as u32);
        put(0x1C, 65001);
        put(0x24, 8);
        put(0x6C, resources_at as u32);
        put(0xC0, fdst_at as u32);
        put(0xC4, self.flows.len() as u32);
        put(
            0xF4,
            if self.ncx.is_empty() {
                u32::MAX
            } else {
                ncx_at as u32
            },
        );
        put(0xF8, fragments_at as u32);
        put(0xFC, skeleton_at as u32);
        r[..2].copy_from_slice(&1u16.to_be_bytes());
        r[8..10].copy_from_slice(&(text.len() as u16).to_be_bytes());
        r[16..20].copy_from_slice(b"MOBI");
        pdb(&[
            vec![r],
            text,
            self.resources.clone(),
            skeletons,
            vec![fdst],
            fragments,
            self.ncx.clone(),
        ]
        .concat())
    }
}

/// 转换一份几 MB 以内的恶意书：只许在限时内给出 [expected]，不限写出量。
fn assert_rejected(data: &[u8], expected: i32) {
    assert!(data.len() < 8 << 20, "输入本身要小：{}", data.len());
    let temp = Temp::new();
    let path = temp.file(data);
    let started = std::time::Instant::now();
    let error = unpack(&path, &temp.out(), parts::ALL, 0).unwrap_err();
    assert_eq!(error.report(), expected);
    assert!(started.elapsed().as_secs() < 30, "{:?}", started.elapsed());
}

#[test]
fn overlapping_ranges_cannot_multiply_the_text() {
    let html = format!("<html><body><p>{}</p></body></html>", "x".repeat(200_000));
    let len = html.len() as u32;
    let temp = Temp::new();
    unpack_all(&temp, &Book8::new(&html).build()).unwrap();

    // 同一段正文当成很多章。
    let mut book = Book8::new(&html);
    book.skeletons = vec![(0, len); 10_000];
    assert_rejected(&book.build(), status::BAD_INPUT);
    // 错开一字节的也算重叠。
    book.skeletons = (0..10_000).map(|i| (i, len - 10_000)).collect();
    assert_rejected(&book.build(), status::BAD_INPUT);
    // 同一段正文当成很多份样式。
    let mut book = Book8::new(&html);
    book.flows = vec![(0, len); 10_000];
    assert_rejected(&book.build(), status::BAD_INPUT);
    // 空章不占正文，但一章一个文件。
    let mut book = Book8::new(&html);
    book.skeletons = vec![(0, 0); 30_000];
    assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);
}

#[test]
fn overlapping_huff_phrases_cannot_multiply_the_dictionary() {
    // 65536 个偏移全指向同一个 32 KB 的词组：164 KB 的记录「装着」2 GB。
    for plain in [0x8000u16, 0] {
        let mut cdic = b"CDIC\0\0\0\x10".to_vec();
        cdic.extend_from_slice(&65536u32.to_be_bytes());
        cdic.extend_from_slice(&16u32.to_be_bytes());
        cdic.extend_from_slice(&[0xFF; 65536 * 2]);
        cdic[16 + 0xFFFF - 1] = 0xFF;
        cdic.extend_from_slice(&[0; 65536]);
        let head = 16 + 0xFFFF;
        cdic[head..head + 2].copy_from_slice(&(0x7FFF | plain).to_be_bytes());
        let error = huff_cdic(&huff_record(8), &cdic).err().expect("拒绝");
        // 第一条就占了偏移表里的字节，其余偏移读到的是别的长度；无论如何总量被封住。
        assert!([status::KINDLE_TOO_LARGE, status::BAD_INPUT].contains(&error.report()));
    }
    // 不碰偏移表的写法：所有偏移指向表后同一处。
    let count = 16_384usize;
    let mut cdic = b"CDIC\0\0\0\x10".to_vec();
    cdic.extend_from_slice(&(count as u32).to_be_bytes());
    cdic.extend_from_slice(&14u32.to_be_bytes());
    for _ in 0..count {
        cdic.extend_from_slice(&(count as u16 * 2).to_be_bytes());
    }
    cdic.extend_from_slice(&0xFFFFu16.to_be_bytes());
    cdic.extend_from_slice(&[b'x'; 0x7FFF]);
    let mut book = Book7::new("");
    book.compression = 17480;
    book.text = vec![vec![0xFF]];
    book.huff = vec![huff_record(8), cdic];
    assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);
}

#[test]
fn repeated_references_draw_from_the_same_budget() {
    // 一段 SVG 被引用很多次。
    let svg = format!("<svg><!--{}--></svg>", "x".repeat(200_000));
    let page = format!(
        "<html><body>{}</body></html>",
        "<img src=\"kindle:flow:0001\"/>".repeat(10_000)
    );
    let mut book = Book8::new(&page);
    book.text.extend_from_slice(svg.as_bytes());
    book.flows = vec![
        (0, page.len() as u32),
        (page.len() as u32, book.text.len() as u32),
    ];
    assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);
    // 引用一次的正常。
    let page = "<html><body><img src=\"kindle:flow:0001\"/></body></html>";
    let mut book = Book8::new(page);
    book.text.extend_from_slice(svg.as_bytes());
    book.flows = vec![
        (0, page.len() as u32),
        (page.len() as u32, book.text.len() as u32),
    ];
    let temp = Temp::new();
    unpack_all(&temp, &book.build()).unwrap();
    assert!(temp.chapters()[0].contains("<svg xmlns="));

    // 很多目录项共用一个长名字：名字截短，总量从预算里扣。
    let name = [forward(60_000), vec![b'"'; 60_000]].concat();
    // 标签 1 = 位置 0，标签 3 = 名字在 CNCX 开头。
    let entries = vec![[vec![0, 0b11], forward(0), forward(0)].concat(); 100_000];
    let mut book = Book8::new("<html><body><p>x</p></body></html>");
    book.ncx = index_records(&[(1, 1, 1), (3, 1, 2)], &entries, &[name]);
    assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);

    // 高压缩比的字体。
    let mut book = Book8::new("<html><body><p>x</p></body></html>");
    book.resources = vec![packed_font(60, 60); 8];
    assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);
}

/// 一段压缩过的字体：[size] 是声明的大小，[actual] 是真正解出来的大小（都是 MB）。
fn packed_font(size: u32, actual: usize) -> Vec<u8> {
    let mut zlib = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
    std::io::Write::write_all(&mut zlib, &vec![0u8; actual << 20]).unwrap();
    let mut font = b"FONT".to_vec();
    for v in [size << 20, 1, 24, 0, 24] {
        font.extend_from_slice(&v.to_be_bytes());
    }
    font.extend_from_slice(&zlib.finish().unwrap());
    font
}

#[test]
fn fonts_that_fail_to_unpack_still_cost_their_size() {
    // 声明得比实际小 / 大：都解不出来，但都已经解了几十 MB。
    for (size, actual) in [(59, 60), (61, 60)] {
        let mut book = Book8::new("<html><body><p>x</p></body></html>");
        book.resources = vec![packed_font(size, actual); 8];
        assert_rejected(&book.build(), status::KINDLE_TOO_LARGE);
        // 只有一个坏字体的书照常导入，字体原样留着。
        book.resources.truncate(1);
        let temp = Temp::new();
        unpack_all(&temp, &book.build()).unwrap();
        assert!(temp.out().join("OEBPS/fonts/00001.ttf").is_file());
    }
}

#[test]
fn toc_entries_are_paid_for_one_by_one() {
    // 名字很短，但每一项都指到同一个长 id：链接转义后一条一千多字节。
    let id = "&amp;".repeat(250);
    let html = format!("<html><body><p id=\"{id}\">x</p></body></html>");
    // 标签 3 = 名字，标签 6 = 片段号与偏移。
    let entry = [vec![0, 0b11], forward(0), forward(0), forward(12)].concat();
    let name = [forward(1), b"t".to_vec()].concat();
    let mut book = Book8::new(&html);
    let mut toc = |n: usize| {
        book.ncx = index_records(
            &[(3, 1, 1), (6, 2, 2)],
            &vec![entry.clone(); n],
            std::slice::from_ref(&name),
        );
        book.build()
    };
    let temp = Temp::new();
    unpack_all(&temp, &toc(10)).unwrap();
    assert_eq!(
        temp.text("OEBPS/toc.ncx").matches("&amp;&amp;").count(),
        1250
    );
    assert_rejected(&toc(300_000), status::KINDLE_TOO_LARGE);
}

#[test]
fn long_attributes_are_not_copied_past_the_budget() {
    // 未闭合的 `<b>` 在每一段里重新打开，连同 2 MB 的属性一起。
    let html = format!(
        "<p><b x=\"{}\">{}",
        "v".repeat(2 << 20),
        "<p>x".repeat(50_000)
    );
    assert_rejected(&Book7::new(&html).build(), status::KINDLE_TOO_LARGE);
    // 领养算法里的复制走同一处。
    let html = format!(
        "<b x=\"{}\">{}",
        "v".repeat(2 << 20),
        "<p>x</b>y<b>".repeat(50_000)
    );
    let temp = Temp::new();
    let mut budget = Budget::new();
    let path = temp.file(&Book7::new(&html).build());
    let result = unpack_within(&path, &temp.out(), parts::ALL, 0, &mut budget);
    assert!(result.is_ok() || result.unwrap_err().report() == status::KINDLE_TOO_LARGE);
}

#[test]
fn only_letters_start_a_tag() {
    let html = concat!(
        "<p>1 <2 and <:x and <-y</p><mbp:pagebreak/>",
        // 都是分词器丢掉的东西，里面的分页不算数。
        "<p>a<!x <mbp:pagebreak>b</2 <mbp:pagebreak>c<?y <mbp:pagebreak>d</p>",
        "<!-- <mbp:pagebreak> --><mbp:pagebreak/><p>end</p>",
    );
    let temp = Temp::new();
    unpack_all(&temp, &Book7::new(html).build()).unwrap();
    let chapters = temp.chapters();
    assert_eq!(chapters.len(), 3, "{chapters:?}");
    chapters.iter().for_each(|c| assert_well_formed(c));
    assert!(chapters[0].contains("<p>1 &lt;2 and &lt;:x and &lt;-y</p>"));
    assert!(chapters[1].contains("<p>abcd</p>"), "{}", chapters[1]);
}

#[test]
fn released_budget_covers_books_near_the_text_limit() {
    // 中间产物用完即还：40 MB 正文、按章切开的老书仍在预算内。
    let chapter = format!("<p>{}</p><mbp:pagebreak/>", "x".repeat(400_000));
    let mut book = Book7::new("");
    book.text = chapter
        .repeat(100)
        .as_bytes()
        .chunks(60_000)
        .map(<[u8]>::to_vec)
        .collect();
    let temp = Temp::new();
    let path = temp.file(&book.build());
    let mut budget = Budget::new();
    unpack_within(&path, &temp.out(), parts::ALL, 0, &mut budget).unwrap();
    assert!(budget.peak() < 160 << 20, "{}", budget.peak());
}

#[test]
fn index_tags_without_values_are_rejected() {
    // 两个字节的条目配一张 250 项的标签表。
    let tags = vec![(1u8, 0u8, 1u8); 250];
    let mut book = Book8::new("<html><body><p>x</p></body></html>");
    book.ncx = index_records(&tags, &vec![vec![0, 1]; 100_000], &[]);
    assert_rejected(&book.build(), status::BAD_INPUT);
}

#[test]
fn long_ids_and_titles_are_not_copied_everywhere() {
    let id = "x".repeat(400_000);
    let links = "<a href=\"kindle:pos:fid:0000:off:0000000020\">t</a>".repeat(5_000);
    let html = format!("<html><body>{links}<p id=\"{id}\">x</p></body></html>");
    let mut book = Book8::new(&html);
    book.skeletons = vec![(0, html.len() as u32)];
    let temp = Temp::new();
    let stats = unpack_all(&temp, &book.build()).unwrap();
    assert!(stats.bytes < 2 << 20, "{stats:?}");

    let mut book = Book7::new(&"<p>x</p><mbp:pagebreak/>".repeat(5_000));
    book.exth = vec![(503, vec![b't'; 500_000]), (103, vec![b'd'; 400_000])];
    let temp = Temp::new();
    let stats = unpack_all(&temp, &book.build()).unwrap();
    assert!(stats.bytes < 16 << 20, "{stats:?}");
}

/// 让逐处查找变成平方级、或让少量标签长出大量节点的写法：几 MB 的正文必须很快有结果。
#[test]
fn hostile_markup_finishes_quickly() {
    let many = |s: &str, n: usize| s.repeat(n);
    let distinct: String = (0..20_000).map(|i| format!("<b a={i}>")).collect();
    // 切章时去掉 `<html>` / `<body>`；被注释拆开的 `<` 与名字在注释去掉之后又拼回来，解析器照样会见到。
    let bodies: String = (0..300_000)
        .map(|i| format!("<<!---->body a{i}=1>"))
        .collect();
    let roots: String = (0..300_000)
        .map(|i| format!("<<!---->html a{i}=1>"))
        .collect();
    let long_values: String = (0..60)
        .map(|i| format!("<b a=\"{}{i}\">", "v".repeat(50_000)))
        .collect();
    let attributes: String = (0..400_000).map(|i| format!(" a{i}")).collect();
    for (what, html) in [
        ("没有结束标签的 head", many("<head>x", 400_000)),
        (
            "深嵌套后逐段",
            many("<div>", 100_000) + &many("<p>x", 400_000),
        ),
        (
            "每段重开格式元素",
            format!("<p>{distinct}{}", many("<p>x", 100_000)),
        ),
        ("表格外溢", format!("<table>{}", many("<i></i>x", 300_000))),
        ("超多属性", format!("<p{attributes}>x</p>")),
        ("引号里的大于号", format!("<p b='>'{attributes}>x</p>")),
        ("重复的 body", format!("<p>x{bodies}")),
        ("重复的 html", format!("<p>x{roots}")),
        (
            "重复的 body 带同一批属性",
            many(&format!("x<<!---->body{}>", &attributes[..4000]), 1000),
        ),
        (
            "只差末尾的长属性",
            format!("<p>{long_values}{}", many("<p>x", 100_000)),
        ),
        (
            "越来越长的结束标签",
            format!("<textarea></{}", many("a", 5_000_000)),
        ),
        (
            "表格里的字符引用",
            format!("<table>{}", many("&x", 2_000_000)),
        ),
        (
            "反复问编码的 annotation-xml",
            format!(
                "<math><annotation-xml{} encoding={}>{}",
                &attributes[..1_000_000],
                many("e", 1_000_000),
                many("&x", 1_000_000)
            ),
        ),
        (
            "深嵌套里搬动子节点",
            format!("<b><div>{}</b>", many("<br>", 1_000_000)),
        ),
        (
            "两个字节一条的属性",
            format!("<p {}>x</p>", many("= ", 3_000_000)),
        ),
        ("未闭合的格式元素", many("<a href=x><b><i>x</a>", 100_000)),
    ] {
        let temp = Temp::new();
        let path = temp.file(&Book7::new(&html).build());
        let started = std::time::Instant::now();
        let result = unpack(&path, &temp.out(), parts::ALL, 0);
        let elapsed = started.elapsed();
        println!(
            "{what}: {elapsed:?} {:?}",
            result.as_ref().map_err(|e| e.status)
        );
        if let Err(e) = result {
            assert_eq!(e.report(), status::KINDLE_TOO_LARGE, "{what}");
        }
        assert!(elapsed.as_secs() < 30, "{what}: {elapsed:?}");
    }
    // 老书里常见的不闭合 `<font>`：乱，但得能导入。
    let sloppy = many("<font size=\"2\">text<br>", 20_000);
    unpack_all(&Temp::new(), &Book7::new(&sloppy).build()).unwrap();
    // KF8：没有任何标签的正文里全是指向自己的链接。
    let links: String = (0..100_000u32)
        .map(|i| format!("kindle:pos:fid:0000:off:{i:010} "))
        .collect();
    let temp = Temp::new();
    let path = temp.file(&Book8::new(&links).build());
    let started = std::time::Instant::now();
    let _ = unpack(&path, &temp.out(), parts::ALL, 0);
    assert!(started.elapsed().as_secs() < 30, "{:?}", started.elapsed());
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
