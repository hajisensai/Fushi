//! 目录扫描游标：深度优先、按名字排序（同一棵树每次产出同一顺序），每次 [Scanner::next_batch]
//! 至多吐 [MAX_BATCH] 条记录。
//!
//! 一个目录展开时先认 `.cue`：被 CUE 引用的整轨文件按 CUE 拆成虚拟曲目、不再作为普通
//! 文件出现；其余音频文件各成一首（FLAC 内嵌 CUESHEET 也在这里拆）。

use std::collections::{HashSet, VecDeque};
use std::fs;
use std::path::{Component, Path, PathBuf, Prefix};
use std::time::UNIX_EPOCH;

use crate::cue::{self, CueSheet, CueTrack};
use crate::playlist;
use crate::tags::{self, FileMeta};
use crate::uid::{self, AudioFingerprint};
use crate::wire::{self, Credit, KnownFiles, Record, TrackRecord};

/// 解析修订号：同一个文件（mtime / size 没变）重新解析会得出**不同入库结果**的改动都要升它
/// （署名拆分、标签映射、CUE 规则……）。调用方按来源记下上次全量解析时的修订号，与本值不一致
/// 就不传已知文件清单（`set_known`），整源重新解析一遍，已入库的旧结果（如合写署名的
/// `artist_uid` / `music_track_credits` 行）随之重写；否则增量扫描只认 mtime / size，存量
/// 曲库永远看不到解析改动。
///
/// - 1：BUG-4493 合写艺人署名拆成一人一个 `artist_uid`（[credit::split_artist_credit]）。
/// - 2：ID3v2 后填充超过嗅探窗口的 MP3 按扩展名兜底读标签（[crate::tags] 的 `read_lofty`），
///   之前入库成字段全空的曲目要重读。
///
/// [credit::split_artist_credit]: crate::credit::split_artist_credit
pub const PARSER_REVISION: i32 = 2;

/// 每批记录上限（设计 §4.1：每批 ≥256 条的粗粒度；这里取上限 256，调用方可以要更少）。
pub const MAX_BATCH: usize = 256;

/// 目录封面候选名（不含扩展名，小写），按优先级。
pub(crate) const COVER_STEMS: &[&str] = &["cover", "folder", "front", "album", "albumart"];
const COVER_EXTS: &[&str] = &["jpg", "jpeg", "png", "webp"];

enum Item {
    Audio {
        path: PathBuf,
        folder_cover: Option<String>,
    },
    Cue {
        audio: PathBuf,
        sheet: Box<CueSheet>,
        file_index: usize,
        cue_path: PathBuf,
        cue_mtime_ms: i64,
        folder_cover: Option<String>,
    },
    Playlist {
        path: PathBuf,
    },
    Error {
        path: PathBuf,
        message: String,
    },
}

pub struct Scanner {
    dirs: Vec<PathBuf>,
    recursive: bool,
    pending: VecDeque<Item>,
    /// 一个条目可能展开成多条记录（一张 CUE = N 首）；超出本批上限的留到下一批，
    /// 批次上限是硬上限。
    ready: VecDeque<Record>,
    known: KnownFiles,
}

fn path_str(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

/// 曲目路径的唯一拼法（曲目 uid 含路径原文，同一个文件必须只有一种写法）。
///
/// 只做词法处理、不碰文件系统（不跟随符号链接 / junction，用户看到的路径不变）：
/// 分隔符统一成平台分隔符（Windows 上 `D:/Music\Album` 与 `D:\Music\Album` 是同一个），
/// 合并重复分隔符、去掉 `.` 段，Windows 盘符大写。`..` 原样保留（解析它要看文件系统）。
/// 来源根经 Dart 归一成正斜杠，而目录展开用平台分隔符拼子路径，不统一的话同一个文件
/// 从「它所在目录」「上层目录」「单文件」三种根进来会拼出三种写法、三个 uid。
pub fn canonical_track_path(p: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in p.components() {
        match c {
            Component::Prefix(pre) => match pre.kind() {
                Prefix::Disk(d) => out.push(format!("{}:", (d as char).to_ascii_uppercase())),
                Prefix::VerbatimDisk(d) => {
                    out.push(format!(r"\\?\{}:", (d as char).to_ascii_uppercase()))
                }
                _ => out.push(pre.as_os_str()),
            },
            Component::CurDir => {}
            other => out.push(other.as_os_str()),
        }
    }
    if out.as_os_str().is_empty() {
        return p.to_path_buf();
    }
    out
}

/// [canonical_track_path] 的字符串形式。
pub fn canonical_track_path_str(p: &str) -> String {
    path_str(&canonical_track_path(Path::new(p)))
}

fn ext_lower(p: &Path) -> String {
    p.extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .unwrap_or_default()
}

fn mtime_ms(meta: &fs::Metadata) -> i64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn file_stem(p: &Path) -> String {
    p.file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default()
}

impl Scanner {
    /// `root` 是目录：按目录扫（[Scanner::expand_dir]）。`root` 是**单个文件**：只扫这一个
    /// 文件——曲库的单文件导入（视频页拖入的纯音频、旧版按「无画面视频」入库的存量
    /// 迁移，指名几首就只收这几首，不把同目录的别的文件一起拖进来）。目录封面照常取
    /// 同目录的 `cover.*` 等；同目录的 `.cue` 不认（FLAC 内嵌 CUESHEET 仍照常拆）；不是
    /// 曲库认的音频扩展名时产出空扫描，与目录里的非音频文件同样被忽略。根先经
    /// [canonical_track_path] 统一拼法，单文件、父目录、上层目录三种根扫到的是同一条
    /// 路径、同一个 uid。
    pub fn open(root: &str, recursive: bool) -> Option<Self> {
        let root = canonical_track_path(Path::new(root));
        let mut pending = VecDeque::new();
        let dirs = if root.is_dir() {
            vec![root]
        } else if root.is_file() {
            if tags::is_track_extension(&ext_lower(&root)) {
                let siblings: Vec<PathBuf> = root
                    .parent()
                    .and_then(|d| fs::read_dir(d).ok())
                    .map(|rd| {
                        rd.flatten()
                            .map(|e| e.path())
                            .filter(|p| p.is_file())
                            .collect()
                    })
                    .unwrap_or_default();
                pending.push_back(Item::Audio {
                    folder_cover: find_folder_cover(&siblings),
                    path: root.clone(),
                });
            }
            Vec::new()
        } else {
            return None;
        };
        Some(Self {
            dirs,
            recursive,
            pending,
            ready: VecDeque::new(),
            known: KnownFiles::new(),
        })
    }

    /// 调用方给的是库里存的路径原文，可能是旧版本的混合分隔符写法：先统一成
    /// [canonical_track_path] 再比，否则「文件没动过」一条都对不上，整库重新解析。
    pub fn set_known(&mut self, known: KnownFiles) {
        self.known = known
            .into_iter()
            .map(|(path, v)| (canonical_track_path_str(&path), v))
            .collect();
    }

    /// 下一批（编码好的批次字节）。
    pub fn next_batch(&mut self, max: usize) -> Vec<u8> {
        let max = if max == 0 || max > MAX_BATCH {
            MAX_BATCH
        } else {
            max
        };
        let mut out: Vec<Record> = Vec::new();
        loop {
            while out.len() < max {
                match self.ready.pop_front() {
                    Some(r) => out.push(r),
                    None => break,
                }
            }
            if out.len() >= max {
                break;
            }
            let Some(item) = self.pending.pop_front() else {
                match self.dirs.pop() {
                    Some(dir) => {
                        self.expand_dir(&dir);
                        continue;
                    }
                    None => break,
                }
            };
            let produced = self.process(item);
            self.ready.extend(produced);
        }
        let done = self.ready.is_empty() && self.pending.is_empty() && self.dirs.is_empty();
        wire::encode_batch(&out, done)
    }

    fn expand_dir(&mut self, dir: &Path) {
        let entries = match fs::read_dir(dir) {
            Ok(rd) => rd,
            Err(e) => {
                self.pending.push_back(Item::Error {
                    path: dir.to_path_buf(),
                    message: e.to_string(),
                });
                return;
            }
        };
        self.expand_entries(dir, entries);
    }

    // 没拿到条目名时只能把父目录报告为未完整枚举；已知名字的错误只影响该路径。
    fn expand_entries(
        &mut self,
        dir: &Path,
        entries: impl Iterator<Item = std::io::Result<fs::DirEntry>>,
    ) {
        let mut files: Vec<PathBuf> = Vec::new();
        let mut subdirs: Vec<PathBuf> = Vec::new();
        for entry in entries {
            let entry = match entry {
                Ok(entry) => entry,
                Err(e) => {
                    self.pending.push_back(Item::Error {
                        path: dir.to_path_buf(),
                        message: e.to_string(),
                    });
                    continue;
                }
            };
            let path = entry.path();
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') {
                continue;
            }
            match entry.file_type() {
                Ok(t) if t.is_dir() => subdirs.push(path),
                Ok(t) if t.is_file() => files.push(path),
                // 符号链接：跟随到文件（目录链接不跟，避免环）。
                Ok(t) if t.is_symlink() => match fs::metadata(&path) {
                    Ok(meta) if meta.is_file() => files.push(path),
                    Ok(_) => {}
                    Err(e) => self.pending.push_back(Item::Error {
                        path,
                        message: e.to_string(),
                    }),
                },
                Err(e) => self.pending.push_back(Item::Error {
                    path,
                    message: e.to_string(),
                }),
                Ok(_) => {}
            }
        }
        files.sort();
        subdirs.sort();
        if self.recursive {
            // 栈：逆序压入，按名字顺序弹出。
            for d in subdirs.into_iter().rev() {
                self.dirs.push(d);
            }
        }

        let folder_cover = find_folder_cover(&files);
        let mut covered: HashSet<PathBuf> = HashSet::new();
        let mut items: Vec<Item> = Vec::new();
        for cue_path in files.iter().filter(|p| ext_lower(p) == "cue") {
            let (bytes, cue_mtime) = match fs::read(cue_path)
                .and_then(|b| fs::metadata(cue_path).map(|m| (b, mtime_ms(&m))))
            {
                Ok(v) => v,
                Err(e) => {
                    items.push(Item::Error {
                        path: cue_path.clone(),
                        message: e.to_string(),
                    });
                    continue;
                }
            };
            let Some(sheet) = cue::parse(&cue::decode_text(&bytes)) else {
                continue;
            };
            for (file_index, f) in sheet.files.iter().enumerate() {
                let Some(audio) = resolve_cue_audio(&f.name, &files) else {
                    continue;
                };
                if !covered.insert(audio.clone()) {
                    continue; // 同一个整轨被两张 CUE 引用：先到先得。
                }
                items.push(Item::Cue {
                    audio,
                    sheet: Box::new(sheet.clone()),
                    file_index,
                    cue_path: cue_path.clone(),
                    cue_mtime_ms: cue_mtime,
                    folder_cover: folder_cover.clone(),
                });
            }
        }
        for f in &files {
            if playlist::is_playlist_extension(&ext_lower(f)) {
                items.push(Item::Playlist { path: f.clone() });
                continue;
            }
            if covered.contains(f) || !tags::is_track_extension(&ext_lower(f)) {
                continue;
            }
            items.push(Item::Audio {
                path: f.clone(),
                folder_cover: folder_cover.clone(),
            });
        }
        // 按音频路径排序，CUE 与普通文件交错时顺序仍稳定。
        items.sort_by(|a, b| item_path(a).cmp(item_path(b)));
        self.pending.extend(items);
    }

    fn is_unchanged(&self, path: &str, mtime: i64, size: i64) -> bool {
        self.known.get(path) == Some(&(mtime, size))
    }

    fn process(&self, item: Item) -> Vec<Record> {
        match item {
            Item::Error { path, message } => vec![Record::Error {
                path: path_str(&path),
                message,
            }],
            Item::Playlist { path } => {
                let read = fs::read(&path).and_then(|b| fs::metadata(&path).map(|m| (b, m)));
                match read {
                    Ok((bytes, meta)) => vec![Record::Playlist {
                        path: path_str(&path),
                        mtime_ms: mtime_ms(&meta),
                        size: meta.len() as i64,
                        playlist: playlist::parse(&bytes, path.parent()),
                    }],
                    Err(e) => vec![Record::Error {
                        path: path_str(&path),
                        message: e.to_string(),
                    }],
                }
            }
            Item::Audio { path, folder_cover } => {
                let ps = path_str(&path);
                let fs_meta = match fs::metadata(&path) {
                    Ok(m) => m,
                    Err(e) => {
                        return vec![Record::Error {
                            path: ps,
                            message: e.to_string(),
                        }];
                    }
                };
                let (mtime, size) = (mtime_ms(&fs_meta), fs_meta.len() as i64);
                if self.is_unchanged(&ps, mtime, size) {
                    return vec![Record::Unchanged(ps)];
                }
                let meta = match tags::read_file_meta(&path) {
                    Ok(m) => m,
                    Err(message) => return vec![Record::Error { path: ps, message }],
                };
                if let Some((sheet, tracks)) = embedded_split_tracks(&path, &meta) {
                    let loc = Loc::of_path(&path);
                    return tracks
                        .iter()
                        .map(|t| {
                            Record::Track(Box::new(cue_track_record(
                                &loc,
                                &meta,
                                &sheet,
                                t,
                                mtime,
                                size,
                                folder_cover.clone(),
                                None,
                            )))
                        })
                        .collect();
                }
                vec![Record::Track(Box::new(plain_record(
                    &Loc::of_path(&path),
                    &meta,
                    mtime,
                    size,
                    folder_cover,
                )))]
            }
            Item::Cue {
                audio,
                sheet,
                file_index,
                cue_path,
                cue_mtime_ms,
                folder_cover,
            } => {
                let ps = path_str(&audio);
                let fs_meta = match fs::metadata(&audio) {
                    Ok(m) => m,
                    Err(e) => {
                        return vec![Record::Error {
                            path: ps,
                            message: e.to_string(),
                        }];
                    }
                };
                // 改 CUE 也要重解析：有效修改时刻取两者较新的。
                let mtime = mtime_ms(&fs_meta).max(cue_mtime_ms);
                let size = fs_meta.len() as i64;
                if self.is_unchanged(&ps, mtime, size) {
                    return vec![Record::Unchanged(ps)];
                }
                let meta = match tags::read_file_meta(&audio) {
                    Ok(m) => m,
                    Err(message) => return vec![Record::Error { path: ps, message }],
                };
                let cue_ps = path_str(&cue_path);
                let loc = Loc::of_path(&audio);
                sheet.files[file_index]
                    .tracks
                    .iter()
                    .map(|t| {
                        Record::Track(Box::new(cue_track_record(
                            &loc,
                            &meta,
                            &sheet,
                            t,
                            mtime,
                            size,
                            folder_cover.clone(),
                            Some(cue_ps.clone()),
                        )))
                    })
                    .collect()
            }
        }
    }
}

fn item_path(i: &Item) -> &Path {
    match i {
        Item::Audio { path, .. } | Item::Error { path, .. } | Item::Playlist { path } => path,
        Item::Cue { audio, .. } => audio,
    }
}

fn find_folder_cover(files: &[PathBuf]) -> Option<String> {
    choose_folder_cover(files, |f| (file_stem(f), ext_lower(f))).map(|f| path_str(f))
}

/// 目录封面挑选（本地 [PathBuf] 与远程 URL 串共用）：`parts` 给出（主名, 小写扩展名）。
pub(crate) fn choose_folder_cover<T>(
    files: &[T],
    parts: impl Fn(&T) -> (String, String),
) -> Option<&T> {
    for stem in COVER_STEMS {
        for f in files {
            let (s, ext) = parts(f);
            if COVER_EXTS.contains(&ext.as_str()) && s.eq_ignore_ascii_case(stem) {
                return Some(f);
            }
        }
    }
    None
}

/// CUE 的 FILE 名 → 目录里实际的音频文件。原名找不到时按同名换扩展名找（CUE 写
/// `x.wav`、实际转成了 `x.flac` 是最常见的情况）；大小写不敏感。
fn resolve_cue_audio(name: &str, files: &[PathBuf]) -> Option<PathBuf> {
    choose_cue_audio(name, files, |f| {
        (
            f.file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default(),
            file_stem(f),
            ext_lower(f),
        )
    })
    .cloned()
}

/// [resolve_cue_audio] 的通用版：`parts` 给出（文件名, 主名, 小写扩展名）。
pub(crate) fn choose_cue_audio<'a, T>(
    name: &str,
    files: &'a [T],
    parts: impl Fn(&T) -> (String, String, String),
) -> Option<&'a T> {
    // CUE 的 FILE 可能带 Windows 或 POSIX 目录前缀，只认最后一段。
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name).to_owned();
    if base.is_empty() {
        return None;
    }
    if let Some(f) = files
        .iter()
        .find(|f| parts(f).0.eq_ignore_ascii_case(&base))
    {
        if tags::is_audio_extension(&parts(f).2) {
            return Some(f);
        }
    }
    let stem = match base.rfind('.') {
        Some(i) if i > 0 => base[..i].to_owned(),
        _ => base.clone(),
    };
    files.iter().find(|f| {
        let (_, s, ext) = parts(f);
        s.eq_ignore_ascii_case(&stem) && tags::is_audio_extension(&ext)
    })
}

/// 一个文件自带的分轨信息拆成虚拟曲目（与外置 `.cue` 同一种记录：`cue_start_ms` /
/// `cue_end_ms`，播放端按 EDL 分段播）。
///
/// - FLAC 内嵌 CUE：先认 Vorbis 注释里的 `CUESHEET` 文本（有标题），没有再读元数据块里
///   的二进制 CUESHEET（只有起点）。只有一首、从 0 开始的不算拆轨（那就是普通单曲）。
/// - M4B 章节（`tags::FileMeta::mp4_chapters`，只有 `.m4b` 会填）：两章以上才拆，每章
///   一首，书名作专辑（没有专辑标签取标题，再没有取文件名）。起点落在曲长之外的章节
///   丢掉（坏章节表），剩不到两章就按整文件一首。
fn embedded_split_tracks(path: &Path, meta: &FileMeta) -> Option<(CueSheet, Vec<CueTrack>)> {
    embedded_split_tracks_with(&file_stem(path), meta, || read_flac_head(path))
}

/// [embedded_split_tracks] 的通用版：[stem] 是文件主名（M4B 没有书名时作专辑），
/// `flac_head` 按需给出含 CUESHEET 块的 FLAC 头字节（本地读文件头，远程由稀疏缓冲拼出）。
pub(crate) fn embedded_split_tracks_with(
    stem: &str,
    meta: &FileMeta,
    flac_head: impl FnOnce() -> Option<Vec<u8>>,
) -> Option<(CueSheet, Vec<CueTrack>)> {
    if !meta.mp4_chapters.is_empty() {
        return m4b_chapter_tracks(stem, meta);
    }
    if meta.codec.as_deref() != Some("flac") {
        return None;
    }
    let sheet = meta.embedded_cuesheet.as_deref().and_then(cue::parse);
    let tracks = match &sheet {
        Some(sheet) => sheet.files.first().map(|f| f.tracks.clone()),
        None => flac_head().and_then(|h| cue::parse_flac_cuesheet_block(&h)),
    }?;
    if tracks.len() < 2 && tracks.first().map(|t| t.start_ms) == Some(0) {
        return None;
    }
    Some((sheet.unwrap_or_default(), tracks))
}

fn m4b_chapter_tracks(stem: &str, meta: &FileMeta) -> Option<(CueSheet, Vec<CueTrack>)> {
    let starts: Vec<&crate::mp4_chapters::Mp4Chapter> = meta
        .mp4_chapters
        .iter()
        .filter(|c| c.start_ms >= 0 && meta.duration_ms.is_none_or(|d| c.start_ms < d))
        .collect();
    if starts.len() < 2 {
        return None;
    }
    let tracks: Vec<CueTrack> = starts
        .iter()
        .enumerate()
        .map(|(i, c)| CueTrack {
            number: i as u32 + 1,
            title: c.title.clone(),
            // 第一章从文件头播：章节表首章不从 0 开始时，前面那段归第一章，不丢。
            start_ms: if i == 0 { 0 } else { c.start_ms },
            end_ms: starts.get(i + 1).map(|n| n.start_ms),
            ..Default::default()
        })
        .collect();
    let sheet = CueSheet {
        title: meta
            .album
            .clone()
            .or_else(|| meta.title.clone())
            .or_else(|| Some(stem.to_owned())),
        performer: meta.album_artist.clone(),
        ..Default::default()
    };
    Some((sheet, tracks))
}

fn read_flac_head(path: &Path) -> Option<Vec<u8>> {
    use std::io::Read;
    // 元数据块都在文件头；CUESHEET 很小，但前面可能有大 PICTURE 块，读 16 MiB 封顶。
    let mut f = fs::File::open(path).ok()?;
    let mut buf = Vec::new();
    f.by_ref().take(16 << 20).read_to_end(&mut buf).ok()?;
    Some(buf)
}

/// 一首曲目的署名：每个字段先按 [crate::credit::split_artist_credit] 拆成单人，一人一个
/// `artist_uid`（同一人的不同合写拼法落到同一位艺人）。显示用的 `artist_credit` 仍是原文。
fn credits_of(meta: &FileMeta, artists: &[String], album_artist: Option<&str>) -> Vec<Credit> {
    let mut out: Vec<Credit> = Vec::new();
    let mut push = |role: &str, field: &str| {
        for name in crate::credit::split_artist_credit(field) {
            let artist_uid = uid::artist_uid(&name);
            if out
                .iter()
                .any(|c| c.role == role && c.artist_uid == artist_uid)
            {
                continue;
            }
            out.push(Credit {
                role: role.into(),
                name,
                artist_uid,
            });
        }
    };
    for a in artists {
        push("artist", a);
    }
    if let Some(a) = album_artist {
        push("album_artist", a);
    }
    for c in &meta.composers {
        push("composer", c);
    }
    for l in &meta.lyricists {
        push("lyricist", l);
    }
    for a in &meta.arrangers {
        push("arranger", a);
    }
    out
}

pub(crate) fn fingerprint(meta: &FileMeta) -> AudioFingerprint {
    AudioFingerprint {
        duration_ms: meta.duration_ms,
        sample_rate: meta.sample_rate,
        channels: meta.channels,
    }
}

fn dir_of(path: &Path) -> String {
    path.parent().map(path_str).unwrap_or_default()
}

/// 一首曲目所在文件的（路径原文, 主名, 所在目录）：本地 [Path] 与远程 URL 串共用
/// 同一套记录构造，uid / 专辑 uid 规则只写一次。
pub(crate) struct Loc {
    pub path: String,
    pub stem: String,
    pub dir: String,
}

impl Loc {
    fn of_path(p: &Path) -> Self {
        Self {
            path: path_str(p),
            stem: file_stem(p),
            dir: dir_of(p),
        }
    }
}

pub(crate) fn plain_record(
    loc: &Loc,
    meta: &FileMeta,
    mtime: i64,
    size: i64,
    folder_cover: Option<String>,
) -> TrackRecord {
    let ps = loc.path.clone();
    let album_uid = meta
        .album
        .as_deref()
        .map(|a| uid::album_uid(a, meta.album_artist.as_deref(), &loc.dir));
    TrackRecord {
        track_uid: uid::track_uid(&ps, None, fingerprint(meta)),
        path: ps,
        cue_start_ms: None,
        cue_end_ms: None,
        duration_ms: meta.duration_ms,
        codec: meta.codec.clone(),
        sample_rate: meta.sample_rate,
        bit_depth: meta.bit_depth,
        channels: meta.channels,
        bitrate_kbps: meta.bitrate_kbps,
        is_lossless: meta.is_lossless,
        title: meta.title.clone().unwrap_or_else(|| loc.stem.clone()),
        title_sort: meta.title_sort.clone(),
        artist_credit: (!meta.artists.is_empty()).then(|| meta.artists.join(" / ")),
        album_title: meta.album.clone(),
        album_title_sort: meta.album_sort.clone(),
        album_artist: meta.album_artist.clone(),
        album_uid,
        disc_no: meta.disc_no,
        disc_total: meta.disc_total,
        track_no: meta.track_no,
        year: meta.year,
        release_date: meta.release_date.clone(),
        genre: meta.genre.clone(),
        catalog_no: meta.catalog_no.clone(),
        rg_track_gain: meta.rg_track_gain,
        rg_track_peak: meta.rg_track_peak,
        rg_album_gain: meta.rg_album_gain,
        rg_album_peak: meta.rg_album_peak,
        mb_recording_id: meta.mb_recording_id.clone(),
        mb_work_id: meta.mb_work_id.clone(),
        mb_release_id: meta.mb_release_id.clone(),
        mb_release_group_id: meta.mb_release_group_id.clone(),
        file_mtime_ms: mtime,
        file_size: size,
        has_embedded_cover: meta.has_embedded_cover,
        folder_cover_path: folder_cover,
        cue_sheet_path: None,
        credits: credits_of(meta, &meta.artists, meta.album_artist.as_deref()),
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn cue_track_record(
    loc: &Loc,
    meta: &FileMeta,
    sheet: &CueSheet,
    t: &CueTrack,
    mtime: i64,
    size: i64,
    folder_cover: Option<String>,
    cue_sheet_path: Option<String>,
) -> TrackRecord {
    let ps = loc.path.clone();
    let artists: Vec<String> = match t.performer.clone().or_else(|| sheet.performer.clone()) {
        Some(p) => vec![p],
        None => meta.artists.clone(),
    };
    let album = sheet.title.clone().or_else(|| meta.album.clone());
    let album_artist = sheet
        .performer
        .clone()
        .or_else(|| meta.album_artist.clone());
    let album_uid = album
        .as_deref()
        .map(|a| uid::album_uid(a, album_artist.as_deref(), &loc.dir));
    let duration = match t.end_ms {
        Some(end) => Some(end - t.start_ms),
        None => meta.duration_ms.map(|d| (d - t.start_ms).max(0)),
    };
    let release_date = sheet.date.clone().or_else(|| meta.release_date.clone());
    let mut file_meta_for_credits = meta.clone();
    if let Some(sw) = t.songwriter.clone().or_else(|| sheet.songwriter.clone()) {
        file_meta_for_credits.composers = vec![sw];
    }
    TrackRecord {
        track_uid: uid::track_uid(&ps, Some(t.start_ms), fingerprint(meta)),
        path: ps,
        cue_start_ms: Some(t.start_ms),
        cue_end_ms: t.end_ms,
        duration_ms: duration,
        codec: meta.codec.clone(),
        sample_rate: meta.sample_rate,
        bit_depth: meta.bit_depth,
        channels: meta.channels,
        bitrate_kbps: meta.bitrate_kbps,
        is_lossless: meta.is_lossless,
        title: t
            .title
            .clone()
            .unwrap_or_else(|| format!("Track {:02}", t.number)),
        title_sort: None,
        artist_credit: (!artists.is_empty()).then(|| artists.join(" / ")),
        album_title: album,
        album_title_sort: None,
        album_artist: album_artist.clone(),
        album_uid,
        disc_no: sheet.disc_number.or(meta.disc_no),
        disc_total: sheet.total_discs.or(meta.disc_total),
        track_no: Some(t.number as i64),
        year: release_date
            .as_deref()
            .and_then(tags::year_of)
            .or(meta.year),
        release_date,
        genre: sheet.genre.clone().or_else(|| meta.genre.clone()),
        catalog_no: sheet.catalog.clone().or_else(|| meta.catalog_no.clone()),
        // 整轨文件的 track gain 量的是整张碟，不适用于其中一段：不继承。
        rg_track_gain: None,
        rg_track_peak: None,
        rg_album_gain: sheet.album_gain.or(meta.rg_album_gain),
        rg_album_peak: sheet.album_peak.or(meta.rg_album_peak),
        mb_recording_id: None,
        mb_work_id: None,
        mb_release_id: meta.mb_release_id.clone(),
        mb_release_group_id: meta.mb_release_group_id.clone(),
        file_mtime_ms: mtime,
        file_size: size,
        has_embedded_cover: meta.has_embedded_cover,
        folder_cover_path: folder_cover,
        cue_sheet_path,
        credits: credits_of(&file_meta_for_credits, &artists, album_artist.as_deref()),
    }
}

#[cfg(test)]
mod tests {
    use super::canonical_track_path_str;

    #[test]
    fn unreadable_entry_reports_incomplete_directory() {
        let mut scanner = super::Scanner::open(".", true).unwrap();
        let dir = std::path::Path::new("Music/Album");
        let denied = std::io::Error::from(std::io::ErrorKind::PermissionDenied);
        scanner.expand_entries(dir, std::iter::once(Err(denied)));
        let item = scanner.pending.pop_front().unwrap();
        assert!(matches!(
            scanner.process(item).as_slice(),
            [super::Record::Error { path, .. }] if path == "Music/Album"
        ));
    }

    #[test]
    fn credits_split_combined_artist_fields_into_one_uid_per_person() {
        // BUG-4493：同一组人的不同合写拼法落到同一组 artist_uid。
        use crate::tags::FileMeta;
        use crate::uid::artist_uid;
        let meta = FileMeta {
            composers: vec!["藤澤慶昌、加藤達也".into()],
            ..Default::default()
        };
        let credits = super::credits_of(
            &meta,
            &["藤澤慶昌&加藤達也".into(), "藤澤慶昌".into()],
            Some("藤澤慶昌/加藤達也"),
        );
        let got: Vec<(String, String, String)> = credits
            .into_iter()
            .map(|c| (c.role, c.name, c.artist_uid))
            .collect();
        let row = |role: &str, name: &str| (role.to_owned(), name.to_owned(), artist_uid(name));
        assert_eq!(
            got,
            vec![
                row("artist", "藤澤慶昌"),
                row("artist", "加藤達也"),
                row("album_artist", "藤澤慶昌"),
                row("album_artist", "加藤達也"),
                row("composer", "藤澤慶昌"),
                row("composer", "加藤達也"),
            ]
        );
    }

    #[cfg(windows)]
    #[test]
    fn canonical_path_unifies_windows_spellings() {
        let want = r"D:\Music\Album\x.flac";
        for spelling in [
            r"D:/Music\Album\x.flac",
            r"D:/Music/Album\x.flac",
            r"d:\Music\Album\.\x.flac",
            "D:/Music/Album/x.flac",
        ] {
            assert_eq!(canonical_track_path_str(spelling), want, "{spelling}");
        }
        assert_eq!(
            canonical_track_path_str(r"\server\share/Music\x.flac"),
            r"\server\share\Music\x.flac"
        );
        // `..` 不解析（要看文件系统）。
        assert_eq!(canonical_track_path_str(r"D:/a/../b"), r"D:\a\..\b");
    }

    #[cfg(not(windows))]
    #[test]
    fn canonical_path_collapses_posix_spellings() {
        assert_eq!(
            canonical_track_path_str("/music//album/./x.flac"),
            "/music/album/x.flac"
        );
        assert_eq!(canonical_track_path_str("/a/../b"), "/a/../b");
    }
}
