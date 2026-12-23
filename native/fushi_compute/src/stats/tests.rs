use super::*;

/// 测试用打包器：与 Dart `FfcStatInput` 同一格式。
#[derive(Default)]
struct Pack {
    ints: Vec<i64>,
    ends: Vec<u32>,
    text: Vec<u16>,
}

impl Pack {
    fn i(&mut self, v: i64) -> &mut Self {
        self.ints.push(v);
        self
    }
    fn s(&mut self, v: &str) -> &mut Self {
        self.text.extend(v.encode_utf16());
        self.ends.push(self.text.len() as u32);
        self
    }
}

type FactRow = (String, String, String, String, String, [i64; 5]);

/// 解出的快照（字符串已还原）。
#[derive(Clone, Debug, Default, PartialEq)]
struct Snap {
    daily: Vec<FactRow>,
    /// 小时面自有的行；其余 = `daily` 从 [Self::hourly_from] 往后。
    legacy_hourly: Vec<FactRow>,
    hourly_from: i64,
    sessions: Vec<(Vec<String>, [i64; 5], Option<i64>, Vec<String>)>,
    days: Vec<(String, i64, i64)>,
    book_days: Vec<(String, i64, i64)>,
    activity: Vec<Act>,
    lookups: Vec<(Vec<String>, i64)>,
}

#[derive(Clone, Debug, PartialEq)]
enum Act {
    Legacy(i64),
    Segment(Vec<String>, [i64; 3]),
    Game(Vec<String>, [i64; 2]),
}

/// 一份快照的字节流：代际、是不是差异、新编码的行数，以及套在 [base] 上之后的内容。
struct Decoded {
    generation: i64,
    delta: bool,
    fresh_rows: usize,
    snap: Snap,
}

fn decode(bytes: &[u8], base: &Snap) -> Decoded {
    let rd = |o: usize| u64::from_le_bytes(bytes[o..o + 8].try_into().unwrap()) as usize;
    let (ni, ne, nt) = (rd(0), rd(8), rd(16));
    let ints: Vec<i64> = (0..ni)
        .map(|k| i64::from_le_bytes(bytes[24 + k * 8..32 + k * 8].try_into().unwrap()))
        .collect();
    let eo = 24 + ni * 8;
    let ends: Vec<usize> = (0..ne)
        .map(|k| u32::from_le_bytes(bytes[eo + k * 4..eo + k * 4 + 4].try_into().unwrap()) as usize)
        .collect();
    let to = eo + ne * 4;
    let text: Vec<u16> = (0..nt)
        .map(|k| u16::from_le_bytes(bytes[to + k * 2..to + k * 2 + 2].try_into().unwrap()))
        .collect();
    assert_eq!(bytes.len(), to + nt * 2);
    let strs: Vec<String> = (0..ne)
        .map(|k| {
            let start = if k == 0 { 0 } else { ends[k - 1] };
            String::from_utf16(&text[start..ends[k]]).unwrap()
        })
        .collect();
    let mut p = 0usize;
    let mut next = || {
        p += 1;
        ints[p - 1]
    };
    let mut fresh_rows = 0usize;
    fn list<T: Clone>(
        next: &mut dyn FnMut() -> i64,
        fresh_rows: &mut usize,
        old: &[T],
        mut item: impl FnMut(&mut dyn FnMut() -> i64) -> T,
    ) -> Vec<T> {
        let total = next() as usize;
        let mut out = Vec::new();
        for _ in 0..next() {
            let (from, n) = (next(), next() as usize);
            if from >= 0 {
                out.extend_from_slice(&old[from as usize..from as usize + n]);
            } else {
                *fresh_rows += n;
                out.extend((0..n).map(|_| item(next)));
            }
        }
        assert_eq!(out.len(), total);
        out
    }
    let text_of = |next: &mut dyn FnMut() -> i64, n: usize| -> Vec<String> {
        (0..n).map(|_| strs[next() as usize].clone()).collect()
    };
    let fact = |next: &mut dyn FnMut() -> i64| -> FactRow {
        let [a, b, c, d, e]: [String; 5] = text_of(next, 5).try_into().unwrap();
        (a, b, c, d, e, std::array::from_fn(|_| next()))
    };
    let day = |next: &mut dyn FnMut() -> i64| (strs[next() as usize].clone(), next(), next());
    let generation = next();
    let delta = next() == 1;
    let empty = Snap::default();
    let old = if delta { base } else { &empty };
    let hourly_from = next();
    let f = &mut fresh_rows;
    let snap = Snap {
        hourly_from,
        daily: list(&mut next, f, &old.daily, fact),
        legacy_hourly: list(&mut next, f, &old.legacy_hourly, fact),
        sessions: list(&mut next, f, &old.sessions, |next| {
            let s = text_of(next, 5);
            let n = std::array::from_fn(|_| next());
            let g = if next() >= 0 { Some(next()) } else { None };
            let m = next() as usize;
            (s, n, g, text_of(next, m))
        }),
        days: list(&mut next, f, &old.days, day),
        book_days: list(&mut next, f, &old.book_days, day),
        activity: list(&mut next, f, &old.activity, |next| match next() {
            0 => Act::Legacy(next()),
            1 => Act::Segment(text_of(next, 4), std::array::from_fn(|_| next())),
            2 => Act::Game(text_of(next, 3), std::array::from_fn(|_| next())),
            t => panic!("bad activity tag {t}"),
        }),
        lookups: list(&mut next, f, &old.lookups, |next| {
            (text_of(next, 4), next())
        }),
    };
    assert_eq!(p, ints.len());
    Decoded {
        generation,
        delta,
        fresh_rows,
        snap,
    }
}

/// 一次请求。
#[derive(Clone, Default)]
struct Ask {
    kind: &'static str,
    activity_limit: i64,
    skeleton_limit: i64,
    lookups: bool,
    token: i64,
    reviews: Vec<[i64; 4]>,
    legacy_ts: Vec<i64>,
}

impl Ask {
    fn pack(&self, base: i64) -> Pack {
        let mut p = Pack::default();
        p.i(INPUT_VERSION)
            .i(self.activity_limit)
            .i(self.skeleton_limit)
            .i(i64::from(self.lookups))
            .i(base)
            .i(self.token)
            .s(self.kind);
        p.i(self.reviews.len() as i64);
        p.ints.extend(self.reviews.iter().flatten());
        p.i(self.legacy_ts.len() as i64);
        p.ints.extend(&self.legacy_ts);
        p
    }
}

fn view(state: &mut State, ask: &Ask, base: i64, old: &Snap) -> Decoded {
    let p = ask.pack(base);
    let bytes = state
        .view(&mut Reader::new(&p.ints, &p.ends, &p.text))
        .unwrap();
    decode(&bytes, old)
}

fn apply(state: &mut State, p: &Pack) -> Result<(), BadInput> {
    state.apply(&mut Reader::new(&p.ints, &p.ends, &p.text))
}

/// 从零装入 [p] 再取一份整份快照。
fn run(gap: i64, p: &Pack, ask: &Ask) -> Snap {
    let mut state = State::new(gap);
    apply(&mut state, p).unwrap();
    view(&mut state, ask, -1, &Snap::default()).snap
}

fn everything() -> Ask {
    Ask {
        skeleton_limit: 200,
        lookups: true,
        ..Ask::default()
    }
}

/// 段一行。
#[derive(Clone, Debug)]
struct Seg {
    uid: String,
    dev: String,
    kind: &'static str,
    key: String,
    title: String,
    date: String,
    start: i64,
    end: i64,
    hour: i64,
    ms: i64,
    chars: i64,
    pages: i64,
    lookups: i64,
}

fn seg(uid: &str, dev: &str, kind: &'static str, key: &str, title: &str, n: [i64; 4]) -> Seg {
    let [start, end, ms, chars] = n;
    Seg {
        uid: uid.into(),
        dev: dev.into(),
        kind,
        key: key.into(),
        title: title.into(),
        date: "x".into(),
        start,
        end,
        hour: 9,
        ms,
        chars,
        pages: 0,
        lookups: 0,
    }
}

const UPSERT: i64 = 9;
const REMOVE: i64 = 10;

fn segments<'a>(p: &mut Pack, op: i64, rows: impl ExactSizeIterator<Item = &'a Seg>) {
    p.i(op).i(rows.len() as i64);
    for s in rows {
        p.s(&s.uid).s(&s.dev).s(s.kind).s(&s.key).s(&s.title);
        p.s(if s.kind == "book" { "epub" } else { "" }).s(&s.date);
        p.i(s.start).i(s.end).i(s.hour).i(s.ms);
        p.i(s.chars).i(s.pages).i(s.lookups);
    }
}

/// 只有段 + 游戏会话 (game, id, start, end, seconds) + 名字的输入。
fn sessions_input(
    segs: &[Seg],
    games: &[(&str, i64, i64, i64, i64)],
    names: &[(&str, &str)],
) -> Pack {
    let mut p = Pack::default();
    p.i(INPUT_VERSION);
    segments(&mut p, UPSERT, segs.iter());
    p.i(11).i(games.len() as i64);
    for &(g, id, s, e, d) in games {
        p.s(g).s("gd").s("").i(id).i(s).i(e).i(d);
    }
    p.i(12).i(names.len() as i64);
    for &(k, v) in names {
        p.s(k).s(v);
    }
    p
}

#[test]
fn calendar_day_key_matches_dart_format() {
    assert_eq!(calendar_day_key(0), "1970-01-01");
    assert_eq!(calendar_day_key(59), "1970-03-01");
    assert_eq!(calendar_day_key(20_454), "2026-01-01");
    assert_eq!(calendar_day_key(11_016), "2000-02-29");
    assert_eq!(calendar_day_key(-1), "1969-12-31");
}

#[test]
fn rejects_wrong_version_unknown_op_and_truncated_rows() {
    let apply_all = |p: &Pack| apply(&mut State::new(1), p);
    assert!(apply_all(&sessions_input(&[], &[], &[])).is_ok());
    let mut p = sessions_input(&[], &[], &[]);
    p.ints[0] = INPUT_VERSION + 1;
    assert!(apply_all(&p).is_err());
    let mut p = sessions_input(&[], &[], &[]);
    p.i(99).i(0);
    assert!(apply_all(&p).is_err());
    let mut p = sessions_input(&[seg("u", "d", "book", "k", "", [0, 1, 1, 0])], &[], &[]);
    p.ints.truncate(5);
    assert!(apply_all(&p).is_err());
    let mut p = sessions_input(&[], &[], &[]);
    p.s("left over");
    assert!(apply_all(&p).is_err());
}

#[test]
fn empty_input_gives_empty_snapshot() {
    let s = run(1, &sessions_input(&[], &[], &[]), &everything());
    assert_eq!(s, Snap::default());
}

#[test]
fn facts_follow_legacy_order_and_identity_rules() {
    let mut p = Pack::default();
    p.i(INPUT_VERSION);
    // epubs：A 唯一、B 同名两本（不反查）。
    p.i(1).i(3);
    p.s("A").s("ka").s("epub");
    p.s("B").s("kb1").s("pdf");
    p.s("B").s("kb2").s("manga");
    // reading
    p.i(2).i(3);
    p.s("A").s("2026-01-02").i(10).i(20).i(1).i(100);
    p.s("B").s("2026-01-02").i(11).i(21).i(2).i(101);
    p.s("Gone").s("2026-01-03").i(12).i(22).i(3).i(102);
    // watch
    p.i(3).i(1);
    p.s("vu").s("V").s("2026-01-02").i(30).i(5).i(103);
    // readingHourly / videoHourly
    p.i(4).i(1);
    p.s("epub").s("2026-01-02").i(7).i(40);
    p.i(5).i(1);
    p.s("2026-01-02").i(8).i(50);
    // gameTitles / gameDaily
    p.i(6).i(1);
    p.s("g1").s("Old name");
    p.i(7).i(2);
    p.s("g1").s("2026-01-02").i(60);
    p.s("g2").s("2026-01-04").i(61);
    // gameActivity：零字数行不进。
    p.i(8).i(2);
    p.s("g1").s("Hook").s("2026-01-02").i(0).i(104);
    p.s("g1").s("Hook").s("2026-01-02").i(70).i(105);
    // segments：一条写零（不进）、一条有效。
    let zero = Seg {
        date: "2026-01-02".into(),
        ..seg("u0", "d", "book", "ka", "A", [1, 2, 0, 0])
    };
    let one = Seg {
        date: "2026-01-05".into(),
        hour: 4,
        pages: 1,
        ..seg("u1", "d", "book", "ka", "A", [1000, 2000, 80, 90])
    };
    segments(&mut p, UPSERT, [zero, one].iter());
    let ask = Ask {
        // reviews：时长 0 的格子不出。
        reviews: vec![[20_454, 5, 0, 1], [20_455, 6, 500, 106]],
        ..everything()
    };
    let s = run(1_800_000, &p, &ask);
    let f = |k: &str, key: &str, t: &str, fm: &str, d: &str, n: [i64; 5]| {
        (k.into(), key.into(), t.into(), fm.into(), d.into(), n)
    };
    let d2 = "2026-01-02";
    assert_eq!(
        s.daily,
        vec![
            f("book", "ka", "A", "epub", d2, [-1, 10, 20, 1, 100]),
            f("book", "", "B", "", d2, [-1, 11, 21, 2, 101]),
            f("book", "", "Gone", "", "2026-01-03", [-1, 12, 22, 3, 102]),
            f("video", "vu", "V", "", d2, [-1, 30, 5, 0, 103]),
            f("game", "g1", "Old name", "", d2, [-1, 60_000, 0, 0, 0]),
            f("game", "g2", "", "", "2026-01-04", [-1, 61_000, 0, 0, 0]),
            f("game", "g1", "Hook", "", d2, [-1, 0, 70, 0, 105]),
            f(
                "book",
                "ka",
                "A",
                "epub",
                "2026-01-05",
                [4, 80, 90, 1, 2000]
            ),
            f("review", "srs", "", "", d2, [6, 500, 0, 0, 106]),
        ]
    );
    assert_eq!(
        s.legacy_hourly,
        vec![
            f("book", "", "", "epub", d2, [7, 40, 0, 0, 0]),
            f("video", "", "", "", d2, [8, 50, 0, 0, 0]),
        ]
    );
    // 段与复习两面共用。
    assert_eq!(s.hourly_from, 7);
    assert_eq!(
        s.days,
        vec![
            (d2.into(), 20 + 21 + 5 + 70, 10 + 11 + 30 + 60_000 + 500),
            ("2026-01-03".into(), 22, 12),
            ("2026-01-04".into(), 0, 61_000),
            ("2026-01-05".into(), 90, 80),
        ]
    );
    assert_eq!(
        s.book_days,
        vec![
            (d2.into(), 41, 21),
            ("2026-01-03".into(), 22, 12),
            ("2026-01-05".into(), 90, 80)
        ]
    );
    // 只要一个域：别的域的行一条都不在，复习照给。
    let books = run(
        1_800_000,
        &p,
        &Ask {
            kind: "book",
            ..ask
        },
    );
    let kinds: Vec<&str> = books.daily.iter().map(|x| x.0.as_str()).collect();
    assert_eq!(kinds, ["book", "book", "book", "book", "review"]);
    assert_eq!((books.hourly_from, books.legacy_hourly.len()), (3, 1));
}

#[test]
fn sessions_merge_within_gap_and_split_beyond() {
    let p = sessions_input(
        &[
            seg("a", "d", "book", "k", "T1", [0, 50, 5, 1]),
            seg("b", "d", "book", "k", "", [150, 200, 6, 2]), // 150-50 = 100 ≤ gap：并
            seg("c", "d", "book", "k", "T3", [301, 400, 7, 3]), // 301-200 > gap：新会话
            seg("z", "d", "book", "k", "T0", [500, 600, 0, 0]), // 写零：不进
        ],
        &[],
        &[],
    );
    let s = run(100, &p, &everything());
    assert_eq!(s.sessions.len(), 2);
    let (strs, nums, game, uids) = &s.sessions[0];
    assert_eq!(strs, &vec!["book", "k", "T3", "epub", "d"]);
    assert_eq!(nums, &[301, 400, 7, 3, 0]);
    assert_eq!((game, uids), (&None, &vec!["c".to_string()]));
    let (strs, nums, _, uids) = &s.sessions[1];
    assert_eq!(strs[2], "T1"); // 后一段 title 为空：保留上一段的
    assert_eq!(nums, &[0, 200, 11, 3, 0]);
    assert_eq!(uids, &vec!["a".to_string(), "b".to_string()]);
}

#[test]
fn game_skeleton_absorbs_overlapping_chars_and_drops_older_orphans() {
    let p = sessions_input(
        &[
            seg("h1", "dev", "game", "g", "Hook", [1000, 1100, 0, 40]),
            seg("h2", "dev", "game", "g", "Hook", [1900, 2100, 0, 2]), // 与骨架相交
            seg("old", "dev", "game", "g", "Hook", [10, 20, 0, 9]),    // 骨架窗口之前：丢
            seg("out", "dev", "game", "g", "Hook", [5000, 5100, 0, 3]), // 窗口内、未被吸收
        ],
        &[("g", 7, 900, 2000, 60), ("g2", 8, 3000, 3500, 10)],
        &[("g", "Display")],
    );
    let s = run(1_800_000, &p, &everything());
    let ends: Vec<i64> = s.sessions.iter().map(|x| x.1[1]).collect();
    assert_eq!(ends, vec![5100, 3500, 2000]);
    let skeleton = &s.sessions[2];
    assert_eq!(skeleton.0, vec!["game", "g", "Display", "", "dev"]);
    assert_eq!(skeleton.1, [900, 2000, 60_000, 42, 0]);
    assert_eq!(skeleton.2, Some(7));
    assert_eq!(skeleton.3, vec!["h1".to_string(), "h2".to_string()]);
    let empty_skeleton = &s.sessions[1];
    assert_eq!(empty_skeleton.0, vec!["game", "g2", "", "", ""]);
    assert!(empty_skeleton.3.is_empty());
    assert_eq!(s.sessions[0].3, vec!["out".to_string()]);
}

/// 结束时刻并列的会话按内容定序，与段给进来的先后无关。
#[test]
fn a_game_session_keeps_its_own_origin() {
    // 手动补记的游玩会话：没有字数段也认得出来源；有字数段时以会话行上的为准。
    let mut p = Pack::default();
    p.i(INPUT_VERSION);
    let hook = seg("h", "dev", "game", "g", "Hook", [1000, 1100, 0, 40]);
    segments(&mut p, UPSERT, [&hook].into_iter());
    p.i(11).i(2);
    p.s("g").s("gd").s("manual:1").i(1).i(900).i(1200).i(1);
    p.s("g").s("gd").s("manual:2").i(2).i(5000).i(6000).i(1);
    let s = run(600, &p, &everything());
    let origins: Vec<(&str, i64)> = s
        .sessions
        .iter()
        .map(|x| (x.0[4].as_str(), x.1[3]))
        .collect();
    assert_eq!(origins, vec![("manual:2", 0), ("manual:1", 40)]);
}

#[test]
fn ties_are_ordered_by_content_not_arrival() {
    let a = seg("x", "\u{1F600}", "book", "k", "", [0, 10, 1, 0]);
    let b = seg("y", "\u{FF21}", "book", "k", "", [0, 10, 1, 0]);
    let c = seg("z", "d", "book", "k", "", [5, 10, 1, 0]);
    let of = |rows: [&Seg; 3]| {
        let rows: Vec<Seg> = rows.into_iter().cloned().collect();
        run(0, &sessions_input(&rows, &[], &[]), &everything())
    };
    let s = of([&a, &b, &c]);
    let firsts: Vec<&str> = s.sessions.iter().map(|x| x.3[0].as_str()).collect();
    assert_eq!(firsts, ["z", "x", "y"]);
    assert_eq!(of([&c, &b, &a]), s);
}

#[test]
fn ffi_status_codes() {
    let mut out_ptr = std::ptr::null_mut();
    let mut out_len = 0usize;
    let p = sessions_input(&[], &[], &[]);
    let ask = everything().pack(-1);
    // 空缓冲也给非空指针。
    let (one, one32) = ([0u16], [0u32]);
    unsafe {
        let h = ffc_stats_open(1);
        assert!(!h.is_null());
        let empty = |ints: &[i64]| {
            ffc_stats_apply(
                h,
                ints.as_ptr(),
                ints.len(),
                one32.as_ptr(),
                0,
                one.as_ptr(),
                0,
            )
        };
        assert_eq!(empty(&p.ints), status::OK);
        let view = |h: *const StatsHandle, out_ptr: *mut *mut u8, out_len: *mut usize| {
            ffc_stats_view(
                h,
                ask.ints.as_ptr(),
                ask.ints.len(),
                ask.ends.as_ptr(),
                ask.ends.len(),
                one.as_ptr(),
                0,
                out_ptr,
                out_len,
            )
        };
        assert_eq!(view(h, &mut out_ptr, &mut out_len), status::OK);
        let got = decode(
            std::slice::from_raw_parts(out_ptr, out_len),
            &Snap::default(),
        );
        assert_eq!(got.snap, Snap::default());
        crate::ffc_free_bytes(out_ptr, out_len);
        assert_eq!(
            view(h, std::ptr::null_mut(), &mut out_len),
            status::NULL_ARGUMENT
        );
        assert_eq!(
            view(std::ptr::null(), &mut out_ptr, &mut out_len),
            status::NULL_ARGUMENT
        );
        assert_eq!(empty(&[INPUT_VERSION + 1]), status::BAD_INPUT);
        ffc_stats_close(h);
        ffc_stats_close(std::ptr::null_mut());
    }
}

#[test]
fn activity_merges_sources_sorts_desc_and_truncates() {
    let segs = [
        seg("s0", "d", "book", "k", "", [0, 10, 1, 0]),
        seg("zero", "d", "book", "k", "", [0, 99, 0, 0]),
        seg("s1", "d", "video", "v", "V", [20, 30, 1, 0]),
        seg("s2", "d", "game", "g", "", [1, 2, 0, 4]),
    ];
    let p = sessions_input(&segs, &[("g", 1, 25, 30, 5)], &[("g", "G")]);
    let ask = |activity_limit: i64, kind: &'static str| Ask {
        kind,
        activity_limit,
        legacy_ts: vec![5, 30],
        ..everything()
    };
    let text = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let game = Act::Game(text(&["g", "G", "gd"]), [30, 5000]);
    let s1 = Act::Segment(text(&["video", "v", "V", "x"]), [30, 1, 0]);
    let s0 = Act::Segment(text(&["book", "k", "", "x"]), [10, 1, 0]);
    let s2 = Act::Segment(text(&["game", "g", "", "x"]), [2, 0, 4]);
    let (l0, l1) = (Act::Legacy(0), Act::Legacy(1));
    // 时刻并列（30）：legacy 行、游玩会话、段。
    let all = [l1, game, s1.clone(), s0, l0, s2];
    for limit in 0..8 {
        assert_eq!(
            run(0, &p, &ask(limit as i64, "")).activity,
            all[..all.len().min(limit)],
            "limit {limit}"
        );
    }
    let videos = run(0, &p, &ask(9, "video")).activity;
    assert_eq!(videos, vec![Act::Legacy(1), s1, Act::Legacy(0)]);
}

/// 段按（媒体, 日, 小时）归并：量求和、最后活跃取最大、落在首见位置；标题 / 小时 / 正负形态
/// 不同的不并；会话流与按日合计仍按每一段算。
#[test]
fn segments_fold_into_media_day_hour_cells() {
    let row = |uid: &str, title: &str, hour: i64, n: [i64; 4]| Seg {
        hour,
        ..seg(uid, "dev", "book", "ka", title, n)
    };
    let p = sessions_input(
        &[
            row("u1", "A", 9, [0, 100, 100, 10]),
            row("u2", "A", 9, [100, 300, 200, 20]),
            row("u3", "A", 10, [300, 400, 100, 5]), // 别的小时
            row("u4", "A2", 9, [400, 500, 100, 7]), // 改过名
            row("u5", "A", 9, [500, 900, 50, 0]),   // 只有时长
            row("u6", "A", 9, [900, 901, 0, 0]),    // 写零：不进
            row("u7", "A", 9, [901, 950, 1, 1]),
        ],
        &[],
        &[],
    );
    let s = run(1_000, &p, &everything());
    let cell = |title: &str, n: [i64; 5]| {
        let t = |v: &str| v.to_string();
        (t("book"), t("ka"), t(title), t("epub"), t("x"), n)
    };
    assert_eq!(
        s.daily,
        vec![
            cell("A", [9, 301, 31, 0, 950]),
            cell("A", [10, 100, 5, 0, 400]),
            cell("A2", [9, 100, 7, 0, 500]),
            cell("A", [9, 50, 0, 0, 900]),
        ]
    );
    // 两面共用同一条。
    assert_eq!((s.hourly_from, s.legacy_hourly.len()), (0, 0));
    assert_eq!(s.days, vec![("x".into(), 43, 551)]);
    assert_eq!(s.sessions.len(), 1);
}

/// 段内查词：写零的段也算（与 `lookups > 0` 的 SQL 同一口径），标题取按码点最大的快照。
#[test]
fn lookups_sum_per_media_day() {
    let row = |uid: &str, title: &str, lookups: i64| Seg {
        lookups,
        ..seg(uid, "d", "book", "k", title, [0, 1, 0, 0])
    };
    let rows = [
        row("a", "\u{FF21}", 2),
        row("b", "\u{1F600}", 3),
        row("c", "\u{2FFFF}", 0),
    ];
    let p = sessions_input(&rows, &[], &[]);
    let want = vec![(
        ["book", "k", "\u{1F600}", "x"].map(String::from).to_vec(),
        5,
    )];
    assert_eq!(run(1, &p, &everything()).lookups, want);
    let without = Ask {
        lookups: false,
        ..everything()
    };
    assert!(run(1, &p, &without).lookups.is_empty());
}

#[test]
fn diff_rebuilds_the_new_list() {
    let check = |old: &[i32], new: &[i32], fresh: usize| {
        let parts = state::diff(old, new);
        let mut out: Vec<i32> = Vec::new();
        let mut added = 0;
        for &(from, n) in &parts {
            match from {
                Some(i) => out.extend_from_slice(&old[i..i + n]),
                None => {
                    out.extend_from_slice(&new[out.len()..out.len() + n]);
                    added += n;
                }
            }
        }
        assert_eq!(out, new, "{old:?} -> {new:?}");
        assert_eq!(added, fresh, "{old:?} -> {new:?}: {parts:?}");
    };
    check(&[], &[], 0);
    check(&[], &[1, 2], 2);
    check(&[1, 2], &[], 0);
    check(&[1, 2, 3], &[1, 2, 3], 0);
    check(&[1, 2, 3, 4, 5], &[1, 9, 3, 8, 5], 2);
    check(&[1, 2, 3, 4], &[0, 1, 2, 3, 4], 1);
    check(&[1, 2, 3, 4], &[1, 4], 0);
    check(&[1, 1, 1], &[1, 1], 0);
    check(&[1, 2, 3, 4], &[4, 3, 2, 1], 0);
}

/// 固定种子的线性同余序列。
struct Lcg(u64);

impl Lcg {
    fn next(&mut self, bound: i64) -> i64 {
        self.0 = self.0.wrapping_mul(6_364_136_223_846_793_005) ^ (self.0 >> 29);
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        ((self.0 >> 33) as i64) % bound
    }
}

const HOUR: i64 = 3_600_000;

fn random_seg(r: &mut Lcg, uid: String) -> Seg {
    let kind = ["book", "book", "video", "game", "music"][r.next(5) as usize];
    let start = r.next(24 * 12) * HOUR / 2 + r.next(3) * 60_000;
    let end = start + r.next(3) * 900_000;
    let zero = r.next(9) == 0;
    Seg {
        uid,
        dev: ["d1", "d2"][r.next(2) as usize].into(),
        kind,
        key: format!("{kind}{}", r.next(3)),
        title: ["", "T", "T2"][r.next(3) as usize].into(),
        date: format!("2026-01-{:02}", 1 + start / (24 * HOUR)),
        start,
        end,
        hour: start / HOUR % 24,
        ms: if zero || kind == "game" {
            0
        } else {
            end - start
        },
        chars: if zero { 0 } else { r.next(3) * 10 },
        pages: if zero { 0 } else { r.next(2) },
        lookups: r.next(3),
    }
}

fn game_table(r: &mut Lcg) -> Vec<(&'static str, i64, i64, i64, i64)> {
    (0..r.next(8))
        .map(|id| {
            let start = r.next(24 * 6) * HOUR;
            let seconds = 60 + r.next(9000);
            let game = ["game0", "game1", "game9"][r.next(3) as usize];
            (game, id, start, start + seconds * 1000, seconds)
        })
        .collect()
}

/// 随机增 / 改 / 删 / 整批换掉 / 换骨架与名字：每一步之后，每种请求的「上一份 + 差异」都与
/// 把当前全部行从零装入一遍的结果逐项相同。
#[test]
fn random_edits_match_a_rebuild_from_scratch() {
    for seed in 0..12u64 {
        let r = &mut Lcg(seed + 1);
        let mut rows: Vec<Seg> = Vec::new();
        let mut games = game_table(r);
        let mut name = "G";
        let mut state = State::new(30 * 60_000);
        apply(&mut state, &sessions_input(&[], &games, &[("game0", name)])).unwrap();
        let ask = |kind: &'static str, activity_limit: i64, skeleton_limit: i64| Ask {
            kind,
            activity_limit,
            skeleton_limit,
            lookups: kind.is_empty(),
            token: 1,
            reviews: vec![[20_454, 5, 100, 1]],
            legacy_ts: vec![3 * HOUR, 40 * HOUR, 90 * HOUR],
        };
        let asks = [
            ask("", 0, 200),
            ask("", 7, 3),
            ask("book", 0, 200),
            ask("game", 0, 200),
            ask("video", 500, 200),
        ];
        let mut held: Vec<(i64, Snap)> = vec![(-1, Snap::default()); asks.len()];
        for step in 0..60 {
            let mut p = Pack::default();
            p.i(INPUT_VERSION);
            match r.next(10) {
                0 => {
                    games = game_table(r);
                    name = ["G", "H"][r.next(2) as usize];
                    p = sessions_input(&[], &games, &[("game0", name)]);
                    p.ints.drain(1..3); // 不带段表那条操作。
                }
                1 if step % 7 == 0 => {
                    p.i(REMOVE).i(rows.len() as i64);
                    for s in &rows {
                        p.s(&s.uid);
                    }
                    rows = (0..r.next(40))
                        .map(|i| random_seg(r, format!("r{step}-{i}")))
                        .collect();
                    segments(&mut p, UPSERT, rows.iter());
                }
                2 | 3 if !rows.is_empty() => {
                    let n = 1 + r.next(rows.len().min(5) as i64);
                    p.i(REMOVE).i(n + 1).s("never there");
                    for _ in 0..n {
                        let gone = rows.swap_remove(r.next(rows.len() as i64) as usize);
                        p.s(&gone.uid);
                    }
                    // 删了又在同一批里加回来（同步倒灌）。
                    let back = random_seg(r, format!("b{step}"));
                    segments(&mut p, UPSERT, [&back].into_iter());
                    rows.push(back);
                }
                _ => {
                    let mut batch: Vec<Seg> = Vec::new();
                    for i in 0..1 + r.next(6) {
                        let edit = !rows.is_empty() && r.next(2) == 0;
                        if edit {
                            let at = r.next(rows.len() as i64) as usize;
                            let uid = rows[at].uid.clone();
                            // 一半整行换掉（改绑媒体 / 挪日期），一半只让它继续走。
                            if r.next(2) == 0 {
                                rows[at] = random_seg(r, uid);
                            } else {
                                rows[at].end += 60_000;
                                rows[at].chars += 1;
                            }
                            batch.push(rows[at].clone());
                        } else {
                            let s = random_seg(r, format!("n{step}-{i}"));
                            rows.push(s.clone());
                            batch.push(s);
                        }
                    }
                    segments(&mut p, UPSERT, batch.iter());
                }
            }
            apply(&mut state, &p).unwrap();
            let mut shuffled = rows.clone();
            for i in (1..shuffled.len()).rev() {
                shuffled.swap(i, r.next(i as i64 + 1) as usize);
            }
            let fresh = sessions_input(&shuffled, &games, &[("game0", name)]);
            for (ask, held) in asks.iter().zip(&mut held) {
                let got = view(&mut state, ask, held.0, &held.1);
                assert_eq!(got.delta, held.0 >= 0);
                let want = run(30 * 60_000, &fresh, ask);
                assert_eq!(
                    got.snap,
                    want,
                    "seed {seed} step {step} {:?}",
                    (ask.kind, ask.activity_limit)
                );
                *held = (got.generation, got.snap);
            }
        }
    }
}

/// 写一段只交出碰到的那几行，不随历史总量走；手里快照对不上号时给整份。
#[test]
fn a_single_write_emits_only_what_it_touched() {
    let fresh_rows_after_write = |history: i64| {
        let rows: Vec<Seg> = (0..history)
            .map(|i| Seg {
                date: format!("d{}", i / 48),
                ..seg(
                    &format!("u{i}"),
                    "d",
                    "book",
                    &format!("k{}", i % 7),
                    "T",
                    [i * HOUR / 2, i * HOUR / 2 + 1000, 1000, 5],
                )
            })
            .collect();
        let mut state = State::new(60_000);
        apply(&mut state, &sessions_input(&rows, &[], &[])).unwrap();
        let ask = Ask {
            activity_limit: 50,
            ..everything()
        };
        let first = view(&mut state, &ask, -1, &Snap::default());
        let mut p = Pack::default();
        p.i(INPUT_VERSION);
        let mut open = rows.last().unwrap().clone();
        open.end += 1000;
        open.ms += 1000;
        segments(&mut p, UPSERT, [&open].into_iter());
        apply(&mut state, &p).unwrap();
        let next = view(&mut state, &ask, first.generation, &first.snap);
        assert!(next.delta);
        // 没有新改动：一行都不编码。
        let idle = view(&mut state, &ask, next.generation, &next.snap);
        assert_eq!((idle.fresh_rows, &idle.snap), (0, &next.snap));
        // 手里是更早的一份：给整份，不在错的底上套差异。
        let stale = view(&mut state, &ask, first.generation, &first.snap);
        assert!(!stale.delta);
        assert_eq!(stale.snap, next.snap);
        next.fresh_rows
    };
    // 日面一格、会话一次、按日合计两份、活动流一行。
    assert_eq!(fresh_rows_after_write(200), 5);
    assert_eq!(fresh_rows_after_write(4_000), 5);
}

/// 常驻内存与段数成正比（含一份请求的上一份快照）。一次坐下来读二十段、一小时一格。
#[test]
fn resident_memory_stays_proportional() {
    let per_segment = |history: i64| {
        let rows: Vec<Seg> = (0..history)
            .map(|i| Seg {
                date: format!("d{}", i / 200),
                hour: i / 20 % 24,
                ..seg(
                    &format!("{i:032x}"),
                    "0123456789abcdef0123456789abcdef",
                    "book",
                    &format!("k{}", i / 20 % 400),
                    "T",
                    [i * 60_000, i * 60_000 + 50_000, 50_000, 5],
                )
            })
            .collect();
        let p = sessions_input(&rows, &[], &[]);
        drop(rows);
        let (state, retained) = crate::test_alloc::retained_bytes_after(|| {
            let mut state = State::new(1_800_000);
            apply(&mut state, &p).unwrap();
            view(&mut state, &everything(), -1, &Snap::default());
            state
        });
        drop(state);
        retained / history as usize
    };
    for history in [20_000, 120_000] {
        let bytes = per_segment(history);
        println!("{history} segments: {bytes} resident bytes per segment");
        assert!(bytes < 500, "{bytes} bytes per segment at {history}");
    }
}
