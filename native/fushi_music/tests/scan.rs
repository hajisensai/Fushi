//! 固定输入 → 输出向量：经 C ABI 扫 `tests/fixtures/library`（generate.sh 生成、入库），
//! 把每条记录摊成一行与 `tests/fixtures/scan_golden.txt` 逐字比对。uid 不进 golden（含绝对 /
//! 平台相关路径），由 `uid.rs` 的固定向量单测冻结派生规则；这里只核 uid 的形状与唯一性。
//!
//! 改了解析行为、确认新输出正确后，用 `FUSHI_MUSIC_UPDATE_GOLDEN=1 cargo test --test scan`
//! 重写 golden。

use std::collections::{HashMap, HashSet};
use std::path::Path;

use fushi_music::wire::{self, Record, TrackRecord, Writer};
use fushi_music::{
    ffm_abi_version, ffm_free_bytes, ffm_scan_close, ffm_scan_next, ffm_scan_open,
    ffm_scan_parser_revision, ffm_scan_set_known, ffm_tags_embedded_cover, status,
};

const ROOT: &str = "tests/fixtures/library";
const GOLDEN: &str = "tests/fixtures/scan_golden.txt";

fn scan_all(max: u32, known: Option<Vec<u8>>) -> Vec<(bool, Vec<Record>)> {
    scan_root(ROOT, max, known)
}

fn scan_root(root: &str, max: u32, known: Option<Vec<u8>>) -> Vec<(bool, Vec<Record>)> {
    let mut handle = std::ptr::null_mut();
    let rc = unsafe { ffm_scan_open(root.as_ptr(), root.len(), 1, &mut handle) };
    assert_eq!(rc, status::OK);
    if let Some(k) = known {
        assert_eq!(
            unsafe { ffm_scan_set_known(handle, k.as_ptr(), k.len()) },
            status::OK
        );
    }
    let mut batches = Vec::new();
    loop {
        let mut ptr = std::ptr::null_mut();
        let mut len = 0usize;
        assert_eq!(
            unsafe { ffm_scan_next(handle, max, &mut ptr, &mut len) },
            status::OK
        );
        let bytes = unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec();
        // Safety: ptr / len 原样来自本库刚交出的缓冲区，只释放这一次。
        unsafe { ffm_free_bytes(ptr, len) };
        let (done, records) = wire::decode_batch(&bytes).expect("batch decodes");
        batches.push((done, records));
        if done {
            break;
        }
        assert!(batches.len() < 1000, "scan never finished");
    }
    unsafe { ffm_scan_close(handle) };
    batches
}

fn rel(p: &str) -> String {
    let p = p.replace('\\', "/");
    p.strip_prefix(&format!("{ROOT}/")).unwrap_or(&p).to_owned()
}

fn opt<T: ToString>(v: &Option<T>) -> String {
    v.as_ref()
        .map(|x| x.to_string())
        .unwrap_or_else(|| "-".into())
}

fn line(t: &TrackRecord) -> String {
    let credits: Vec<String> = t
        .credits
        .iter()
        .map(|c| format!("{}:{}", c.role, c.name))
        .collect();
    format!(
        "{} | cue={}..{} | dur={} | {} {}Hz {}bit {}ch lossless={} | title={} | artist={} | \
         album={} | albumArtist={} | disc={} track={} | year={} date={} genre={} | \
         rg={}/{}/{}/{} | embeddedCover={} | folderCover={} | cueSheet={} | credits=[{}]",
        rel(&t.path),
        opt(&t.cue_start_ms),
        opt(&t.cue_end_ms),
        opt(&t.duration_ms),
        opt(&t.codec),
        opt(&t.sample_rate),
        opt(&t.bit_depth),
        opt(&t.channels),
        t.is_lossless,
        t.title,
        opt(&t.artist_credit),
        opt(&t.album_title),
        opt(&t.album_artist),
        opt(&t.disc_no),
        opt(&t.track_no),
        opt(&t.year),
        opt(&t.release_date),
        opt(&t.genre),
        opt(&t.rg_track_gain),
        opt(&t.rg_track_peak),
        opt(&t.rg_album_gain),
        opt(&t.rg_album_peak),
        t.has_embedded_cover,
        t.folder_cover_path
            .as_deref()
            .map(rel)
            .unwrap_or_else(|| "-".into()),
        t.cue_sheet_path
            .as_deref()
            .map(rel)
            .unwrap_or_else(|| "-".into()),
        credits.join(", "),
    )
}

fn tracks(batches: &[(bool, Vec<Record>)]) -> Vec<TrackRecord> {
    batches
        .iter()
        .flat_map(|(_, r)| r.iter())
        .filter_map(|r| match r {
            Record::Track(t) => Some((**t).clone()),
            _ => None,
        })
        .collect()
}

#[test]
fn abi_version_is_four() {
    // 4：状态码并进全库同一套（专属码挪进 -200..=-299）；3：批次格式加了播放列表记录（kind 4）与
    // ffm_playlist_parse（2：远程封面记录与远程扫描游标）。
    assert_eq!(ffm_abi_version(), 5);
}

#[test]
fn parser_revision_is_exported_and_covers_credit_split() {
    // 1：BUG-4493 合写署名拆分。改解析结果（同一文件重新解析入库不同）时必须升它，
    // Dart 侧据此对存量来源整源重新解析。
    assert_eq!(
        ffm_scan_parser_revision(),
        fushi_music::scan::PARSER_REVISION
    );
    assert!(ffm_scan_parser_revision() >= 1);
}

#[test]
fn scan_matches_golden_vector() {
    let batches = scan_all(0, None);
    let all: Vec<&Record> = batches.iter().flat_map(|(_, r)| r.iter()).collect();
    for r in &all {
        if let Record::Error { path, message } = r {
            panic!("unexpected error record {path}: {message}");
        }
    }
    let ts = tracks(&batches);
    let actual: String = ts.iter().map(|t| line(t) + "\n").collect();
    if std::env::var("FUSHI_MUSIC_UPDATE_GOLDEN").is_ok() {
        std::fs::write(GOLDEN, &actual).unwrap();
    }
    let expected = std::fs::read_to_string(GOLDEN)
        .expect("golden missing: run with FUSHI_MUSIC_UPDATE_GOLDEN=1")
        .replace("\r\n", "\n");
    assert_eq!(actual, expected);

    // uid：32 位十六进制、全库唯一；同一专辑的曲目共享专辑 uid。
    let mut seen = HashSet::new();
    for t in &ts {
        assert_eq!(t.track_uid.len(), 32);
        assert!(t.track_uid.chars().all(|c| c.is_ascii_hexdigit()));
        assert!(seen.insert(t.track_uid.clone()), "duplicate uid {}", t.path);
    }
    let albums: HashMap<String, HashSet<String>> = ts.iter().fold(HashMap::new(), |mut m, t| {
        if let (Some(a), Some(u)) = (&t.album_title, &t.album_uid) {
            m.entry(a.clone()).or_default().insert(u.clone());
        }
        m
    });
    for (album, uids) in &albums {
        assert_eq!(uids.len(), 1, "album {album} split into {uids:?}");
    }
}

#[test]
fn single_file_root_scans_only_that_file() {
    let whole = tracks(&scan_all(0, None));
    // 与目录扫描同样的拼接方式（uid 含路径，分隔符要一致）。
    let file = Path::new(ROOT).join("Album A").join("02 Second Song.mp3");
    let only = tracks(&scan_root(file.to_str().unwrap(), 0, None));
    assert_eq!(only.len(), 1, "a file root yields exactly that one track");
    let from_dir = whole
        .iter()
        .find(|t| rel(&t.path) == "Album A/02 Second Song.mp3")
        .expect("dir scan has the track");
    // 同一文件经单文件导入与目录扫描得到同一条曲目（uid / 专辑 / 目录封面一致），
    // 之后目录来源再扫到它只是更新同一行。
    assert_eq!(line(&only[0]), line(from_dir));
    assert_eq!(only[0].track_uid, from_dir.track_uid);
    assert_eq!(only[0].album_uid, from_dir.album_uid);

    // 调用方按来源根的归一写法（正斜杠）给文件路径：与登记在它父目录上的来源（同样
    // 正斜杠写法的根）扫到同一条曲目、同一个 uid。
    let dir_root = format!("{ROOT}/Album A");
    let by_dir = tracks(&scan_root(&dir_root, 0, None));
    let slash_file = format!("{ROOT}/Album A/02 Second Song.mp3");
    let by_file = tracks(&scan_root(&slash_file, 0, None));
    let twin = by_dir
        .iter()
        .find(|t| t.path.ends_with("02 Second Song.mp3"))
        .expect("parent-dir scan has the track");
    assert_eq!(by_file.len(), 1);
    assert_eq!(by_file[0].path, twin.path);
    assert_eq!(by_file[0].track_uid, twin.track_uid);

    // 单文件导入 M4B 同样按章节拆成虚拟曲目，与目录扫描逐条一致。
    let book = Path::new(ROOT).join("Formats").join("chapters.m4b");
    let chapters = tracks(&scan_root(book.to_str().unwrap(), 0, None));
    let in_dir: Vec<&TrackRecord> = whole
        .iter()
        .filter(|t| rel(&t.path) == "Formats/chapters.m4b")
        .collect();
    assert_eq!(chapters.len(), 3);
    assert_eq!(
        chapters.iter().map(line).collect::<Vec<_>>(),
        in_dir.iter().map(|t| line(t)).collect::<Vec<_>>()
    );
    assert_eq!(
        chapters.iter().map(|t| t.cue_start_ms).collect::<Vec<_>>(),
        vec![Some(0), Some(1000), Some(2500)]
    );

    // 不是曲库认的音频：空扫描，不报错。
    let cover = Path::new(ROOT).join("Album A").join("cover.png");
    let none = scan_root(cover.to_str().unwrap(), 0, None);
    assert!(tracks(&none).is_empty());
    assert!(
        none.iter()
            .flat_map(|(_, r)| r.iter())
            .all(|r| !matches!(r, Record::Error { .. }))
    );
}

/// 拍板台 jeNKF9u0WJ：音乐来源目录里的本地 MV（视频容器）进曲库，一个文件一条曲目，标题
/// 用文件名；字幕、文本等非媒体文件照旧不收。
#[test]
fn music_source_scan_takes_local_music_videos() {
    let dir = std::env::temp_dir().join(format!("fushi_music_mv_scan_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let mut ebml = vec![0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01];
    ebml.extend(vec![0u8; 64]);
    std::fs::write(dir.join("Song MV.mkv"), &ebml).unwrap();
    std::fs::write(dir.join("Live.webm"), &ebml).unwrap();
    std::fs::write(dir.join("Song MV.ass"), b"[Script Info]\n").unwrap();
    std::fs::write(dir.join("notes.txt"), b"x").unwrap();

    let root = dir.to_str().unwrap().replace('\\', "/");
    let batches = scan_root(&root, 0, None);
    assert!(
        batches
            .iter()
            .flat_map(|(_, r)| r.iter())
            .all(|r| !matches!(r, Record::Error { .. })),
        "video containers must not come out as error records"
    );
    let mut got: Vec<(String, Option<String>)> = tracks(&batches)
        .into_iter()
        .map(|t| (t.title, t.codec))
        .collect();
    got.sort();
    assert_eq!(
        got,
        vec![
            ("Live".to_owned(), Some("unknown".to_owned())),
            ("Song MV".to_owned(), Some("unknown".to_owned())),
        ]
    );

    // 单文件根（手动导入一个 MV）同样收。
    let single = tracks(&scan_root(&format!("{root}/Song MV.mkv"), 0, None));
    assert_eq!(single.len(), 1);
    let _ = std::fs::remove_dir_all(&dir);
}

/// 同一个文件从三种根进来（单文件、所在目录、上层递归目录，根都按 Dart 的归一写成
/// 正斜杠）得到同一条路径、同一个 uid——uid 含路径原文，拼法不一会在曲库里出两行。
#[test]
fn one_file_has_one_path_and_uid_whatever_the_root() {
    let upper = tracks(&scan_root(ROOT, 0, None));
    let by_dir = tracks(&scan_root(&format!("{ROOT}/Album A"), 0, None));
    let by_file = tracks(&scan_root(
        &format!("{ROOT}/Album A/02 Second Song.mp3"),
        0,
        None,
    ));
    let pick = |ts: &[TrackRecord]| {
        ts.iter()
            .find(|t| t.path.ends_with("02 Second Song.mp3"))
            .cloned()
            .expect("track present")
    };
    let (a, b, c) = (pick(&upper), pick(&by_dir), pick(&by_file));
    assert_eq!(a.path, b.path);
    assert_eq!(a.path, c.path);
    assert_eq!(a.track_uid, b.track_uid);
    assert_eq!(a.track_uid, c.track_uid);
    assert_eq!(a.album_uid, b.album_uid);
    assert_eq!(a.folder_cover_path, c.folder_cover_path);
    // 路径里只有平台分隔符。
    let foreign = if cfg!(windows) { '/' } else { '\\' };
    assert!(!a.path.contains(foreign), "{}", a.path);
}

/// 库里存着旧版本的混合分隔符写法（`root/Album A\x`）：「文件没动过」照样认得出，
/// 不因为拼法变了把整库重新解析一遍。
#[test]
fn known_files_in_legacy_spelling_still_count_as_unchanged() {
    let first = tracks(&scan_all(0, None));
    let flac = first
        .iter()
        .find(|t| rel(&t.path) == "Album A/01 First Song.flac")
        .unwrap();
    let legacy = if cfg!(windows) {
        format!("{ROOT}/Album A\\01 First Song.flac")
    } else {
        format!("{ROOT}//Album A/./01 First Song.flac")
    };
    assert_ne!(legacy, flac.path);
    let mut w = Writer::new();
    w.u32(1);
    w.str(&legacy);
    w.i64(flac.file_mtime_ms);
    w.i64(flac.file_size);
    let second = scan_all(0, Some(w.into_bytes()));
    let unchanged: Vec<String> = second
        .iter()
        .flat_map(|(_, r)| r.iter())
        .filter_map(|r| match r {
            Record::Unchanged(p) => Some(p.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(unchanged, vec![flac.path.clone()]);
}

#[test]
fn batches_respect_the_limit_and_are_order_stable() {
    let small = scan_all(2, None);
    assert!(small.iter().all(|(_, r)| r.len() <= 2));
    assert!(small.len() > 2, "limit 2 must take several batches");
    let a: Vec<String> = tracks(&small).iter().map(|t| t.track_uid.clone()).collect();
    let b: Vec<String> = tracks(&scan_all(0, None))
        .iter()
        .map(|t| t.track_uid.clone())
        .collect();
    assert_eq!(a, b, "batch size must not change content or order");
}

#[test]
fn known_unchanged_files_skip_tag_parsing() {
    let first = tracks(&scan_all(0, None));
    let flac = first
        .iter()
        .find(|t| rel(&t.path) == "Album A/01 First Song.flac")
        .unwrap();
    let cue = first
        .iter()
        .find(|t| rel(&t.path) == "Cue Album/full.flac")
        .unwrap();
    let mut w = Writer::new();
    w.u32(2);
    w.str(&flac.path);
    w.i64(flac.file_mtime_ms);
    w.i64(flac.file_size);
    w.str(&cue.path);
    w.i64(cue.file_mtime_ms);
    w.i64(cue.file_size);
    let second = scan_all(0, Some(w.into_bytes()));
    let unchanged: Vec<String> = second
        .iter()
        .flat_map(|(_, r)| r.iter())
        .filter_map(|r| match r {
            Record::Unchanged(p) => Some(rel(p)),
            _ => None,
        })
        .collect();
    assert_eq!(
        unchanged,
        vec!["Album A/01 First Song.flac", "Cue Album/full.flac"],
        "one unchanged record per file (the CUE file covers all its virtual tracks)"
    );
    assert_eq!(tracks(&second).len(), first.len() - 1 - 3);
}

#[test]
fn bad_inputs_are_rejected_not_panicking() {
    let mut handle = std::ptr::null_mut();
    let missing = "tests/fixtures/no-such-dir";
    assert_eq!(
        unsafe { ffm_scan_open(missing.as_ptr(), missing.len(), 1, &mut handle) },
        status::NOT_FOUND
    );
    let bad = [0xFFu8, 0xFE];
    assert_eq!(
        unsafe { ffm_scan_open(bad.as_ptr(), bad.len(), 1, &mut handle) },
        status::INVALID_ARGUMENT
    );
    let mut h = std::ptr::null_mut();
    assert_eq!(
        unsafe { ffm_scan_open(ROOT.as_ptr(), ROOT.len(), 1, &mut h) },
        status::OK
    );
    let garbage = [1u8, 0, 0, 0, 9];
    assert_eq!(
        unsafe { ffm_scan_set_known(h, garbage.as_ptr(), garbage.len()) },
        status::BAD_INPUT
    );
    unsafe { ffm_scan_close(h) };
}

#[test]
fn embedded_cover_absent_returns_empty() {
    let p = format!("{ROOT}/Album A/01 First Song.flac");
    assert!(Path::new(&p).is_file());
    let mut ptr = std::ptr::null_mut();
    let mut len = 7usize;
    assert_eq!(
        unsafe { ffm_tags_embedded_cover(p.as_ptr(), p.len(), &mut ptr, &mut len) },
        status::OK
    );
    assert_eq!(len, 0);
    assert!(ptr.is_null());
}

/// 目录里的 `.m3u8` 出一条播放列表记录：条目按列表所在目录拼成与曲目记录同一拼法的绝对
/// 路径（Dart 据此对曲库），曲目记录不受影响。
#[test]
fn playlist_files_come_out_as_playlist_records_with_resolved_entries() {
    let dir = std::env::temp_dir().join(format!("fushi_music_playlist_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let album = dir.join("Album A");
    std::fs::create_dir_all(&album).unwrap();
    for name in ["01 First Song.flac", "02 Second Song.mp3"] {
        std::fs::copy(Path::new(ROOT).join("Album A").join(name), album.join(name)).unwrap();
    }
    std::fs::create_dir_all(dir.join("Lists")).unwrap();
    let list_text =
        "#EXTM3U\n#PLAYLIST:Mix\n../Album A/02 Second Song.mp3\n../Album A/01 First Song.flac\n";
    std::fs::write(dir.join("Lists").join("mix.m3u8"), list_text).unwrap();

    let root = dir.to_string_lossy().into_owned();
    let records: Vec<Record> = scan_root(&root, 256, None)
        .into_iter()
        .flat_map(|(_, r)| r)
        .collect();
    let track_paths: HashSet<String> = records
        .iter()
        .filter_map(|r| match r {
            Record::Track(t) => Some(t.path.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(track_paths.len(), 2);
    let playlists: Vec<_> = records
        .iter()
        .filter_map(|r| match r {
            Record::Playlist {
                path,
                size,
                playlist,
                ..
            } => {
                // 列表文件字节数随记录报回（app 自动导入歌单判「文件变了没」的指纹）。
                assert_eq!(*size, list_text.len() as i64);
                Some((path.clone(), playlist.clone()))
            }
            _ => None,
        })
        .collect();
    assert_eq!(playlists.len(), 1);
    let (path, list) = &playlists[0];
    assert!(path.ends_with("mix.m3u8"));
    assert_eq!(list.name.as_deref(), Some("Mix"));
    assert_eq!(list.entries.len(), 2);
    assert!(list.entries[0].ends_with("02 Second Song.mp3"));
    for e in &list.entries {
        assert!(
            track_paths.contains(e),
            "{e} should match a scanned track path"
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
}
