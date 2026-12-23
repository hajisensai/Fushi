//! 收段整批落库、整批进索引、整批标脏（`receive.rs` [Receiver::land_run]、`derive.rs` `queue_run`）与逐条路径的等价性：同一个
//! 库的两份拷贝经同样的 C ABI 命令收同样的段，一份按产品路径，一份每条操作当场落库、当场进索引、由触发器标脏
//! （[super::writes::ONE_BY_ONE]）；每一步的回包、最后**整个库文件的每一张表**逐行相同。来料里有一整个导入的牌组包、两台设备
//! 并发改同一个字段、一边删一边改、标签增删、彻底清除、几条日志；到达方式有正序、倒序、重复、切成小片、片与片之间本机在写、
//! 一片落到一半失败再续。

use rusqlite::{Connection, OpenFlags};
use serde_json::{Value, json};

use super::dispatch_tests::{T1, g4req};
use super::import_run_tests::{
    NOTE_TYPE, assert_same, count_row_triggers, draft, everything, note_id, note_type, notes_items,
    one_by_one, row_triggers,
};
use super::sync_relay_tests::fetch_of;
use super::sync_tests::{Dev, Loc, Opts, cmd, raw, round};
use crate::gen4_ids::rules::{self, CANONICAL};
use crate::store::ffi::core_of;
use crate::store::gen4::files::GEN4_FILE;
use crate::store::gen4::receive::SEGMENTS_OPENED;

const NOTES: i64 = 120;

fn write(d: &Dev, op: &str, now: i64, items: &[Value]) {
    let blob = Value::Array(items.to_vec()).to_string().into_bytes();
    cmd(d.h, op, now, json!({}), &[blob]);
}

fn field_key(i: i64) -> String {
    format!(
        "f/{}",
        rules::field(&rules::note_type(CANONICAL, NOTE_TYPE), i).text()
    )
}

fn field(n: i64, v: &str) -> Value {
    draft("note", &note_id(n), &field_key(0), json!(v), false)
}

/// 两台设备互相同步过一个导入的包之后各自接着改（谁也没见过对方这一轮的），都发到位置上。
fn world(seg_bytes: u64) -> (Dev, Dev, Loc) {
    let (a, b) = (Dev::new("run-a"), Dev::new("run-b"));
    let o = Opts {
        seg_bytes: Some(seg_bytes),
        ..Opts::default()
    };
    let mut package = note_type();
    package.extend(notes_items(0..NOTES, 3, 0));
    write(&a, "import_drafts", T1 + 1, &package);
    let mut loc = Loc::new();
    round(&a, &mut loc, "loc", T1 + 2, o);
    round(&b, &mut loc, "loc", T1 + 3, o);
    let deleted = |n: i64, at: i64| draft("note", &note_id(n), "deleted", json!(at), false);
    let tags = |n: i64, t: Value| draft("note", &note_id(n), "tags", t, false);
    // 1 / 2 并发改同一个字段（冲突）；3 一边删一边改；4 两边都删；5 / 6 标签并发增删。
    write(
        &a,
        "apply",
        T1 + 10,
        &[
            field(1, "a1"),
            field(2, "a2"),
            field(2, "a2 again"),
            deleted(3, T1 + 10),
            deleted(4, T1 + 10),
            tags(5, json!(["bench", "from a"])),
            tags(6, json!([])),
        ],
    );
    write(
        &b,
        "apply",
        T1 + 11,
        &[
            field(1, "b1"),
            field(2, "b2"),
            field(3, "b3"),
            field(7, "b7"),
            deleted(4, T1 + 11),
            tags(5, json!(["from b"])),
            tags(6, json!(["bench", "t0", "more"])),
        ],
    );
    write(&b, "import_drafts", T1 + 12, &notes_items(100..160, 2, 110));
    let (v, _) = cmd(
        b.h,
        "purge",
        T1 + 13,
        json!({"kind": "note", "entities": [note_id(7), note_id(8)]}),
        &[],
    );
    assert!(v.is_object());
    // a 先发：它的段里还带着 b 清除掉的原文，收的一方自己落成空洞；b 自己写在 7 上的那条在它的段里已经是空洞。
    for d in [&a, &b] {
        round(d, &mut loc, "loc", T1 + 14, o);
    }
    (a, b, loc)
}

/// 一份库的全部表。
fn tables(d: &Dev) -> std::collections::BTreeMap<String, Vec<String>> {
    let c = Connection::open_with_flags(d.dir.0.join(GEN4_FILE), OpenFlags::SQLITE_OPEN_READ_ONLY)
        .unwrap();
    everything(&c)
}

/// 照 `SrsDbStore.sync2IngestBatch` 收一批（`ingest_like_dart` 同一个循环），[between] 在两片之间跑。回各片的回包。
fn feed(
    d: &Dev,
    mut pending: Vec<Vec<u8>>,
    budget: Option<u64>,
    now: i64,
    between: &dyn Fn(usize),
) -> Vec<Value> {
    let mut out = Vec::new();
    loop {
        let (v, _) = cmd(d.h, "ingest", now, json!({"maxItems": budget}), &pending);
        out.push(v.clone());
        assert!(out.len() < 400, "{v}");
        let done = v["rest"].as_u64().unwrap() as usize;
        if done >= pending.len() {
            if v["drainMore"] != json!(true) {
                return out;
            }
            pending.clear();
        } else {
            let back: Vec<Vec<u8>> = v["requeue"]
                .as_array()
                .unwrap()
                .iter()
                .map(|i| pending[i.as_u64().unwrap() as usize].clone())
                .collect();
            pending.drain(..done);
            pending.extend(back);
        }
        between(out.len());
    }
}

/// 一台新设备：认过位置、读过 head（库还是空的 = 两位作者都受信，它们的删除与清除照执行），收段之前本机有了自己的内容
/// （其中一条与来料并发改同一个字段）。回它与要拉的段（按作者分）。
fn receiver(loc: &Loc) -> (Dev, Vec<Vec<Vec<u8>>>) {
    let r = Dev::new("run-r");
    let segs = fetch_of(&r, loc, T1 + 20).into_iter().map(|(_, s)| s);
    let segs: Vec<Vec<Vec<u8>>> = segs.collect();
    assert!(segs.len() == 2 && segs.iter().all(|s| s.len() > 1));
    let mut own = note_type();
    own.extend(notes_items(155..165, 1, 0));
    write(&r, "import_drafts", T1 + 21, &own);
    write(&r, "apply", T1 + 22, &[field(156, "local")]);
    (r, segs)
}

/// 到达顺序：0 = 按作者、按序；1 = 整个倒过来；2 = 两位作者交错、每段来两遍。
fn arrival(segs: &[Vec<Vec<u8>>], how: usize) -> Vec<Vec<u8>> {
    let mut all: Vec<Vec<u8>> = segs.concat();
    match how {
        0 => all,
        1 => {
            all.reverse();
            all
        }
        _ => {
            let n = segs.iter().map(Vec::len).max().unwrap();
            let once: Vec<Vec<u8>> = (0..n)
                .flat_map(|i| segs.iter().rev().filter_map(move |s| s.get(i).cloned()))
                .collect();
            once.iter().chain(&once).cloned().collect()
        }
    }
}

/// 正序 / 倒序 / 交错重复 × 一次收完 / 切小片（片间本机在写）：每一步的回包与最后整个库都与逐条路径相同；派生层与从头重建
/// 相同；各种到达方式收敛到同一份语义摘要。
#[test]
fn a_batched_ingest_leaves_the_same_library_as_one_op_at_a_time() {
    let (_a, _b, loc) = world(20_000);
    let (mut base, segs) = receiver(&loc);
    let mut digests = Vec::new();
    for how in 0..3 {
        for budget in [None, Some(300)] {
            let at = format!("order {how}, budget {budget:?}");
            let run = base.copy("run-r1");
            let single = base.copy("run-r2");
            let go = |d: &Dev| {
                let write_between = |i: usize| {
                    // 本机同时在写：同一条笔记的另一个值、来料里也有的一条。
                    if i <= 3 {
                        let (n, v) = ([1, 9, 156][i - 1], format!("while syncing {i}"));
                        write(d, "apply", T1 + 30 + i as i64, &[field(n, &v)]);
                    }
                };
                feed(d, arrival(&segs, how), budget, T1 + 40, &write_between)
            };
            let x = go(&run);
            let y = one_by_one(|| go(&single));
            assert_eq!(x, y, "{at}: replies");
            assert_same(&tables(&run), &tables(&single), &at);
            assert_eq!(x.last().unwrap()["pending"], json!(0), "{at}");
            assert!(x.iter().all(|v| v["errors"] == json!([])), "{at}: {x:?}");
            assert!(x.iter().any(|v| v["voided"] != json!(0)), "{at}: purged");
            if budget.is_some() {
                assert!(x.len() > 5, "{at}: {} slices", x.len());
            }
            let mut run = run;
            let digest = run.derived();
            if budget.is_none() {
                digests.push(digest);
            }
        }
    }
    assert!(digests.windows(2).all(|w| w[0] == w[1]));
}

/// 切在哪里不影响结果：同样的来料按每片 256 / 1000 / 5000 项与一次收完，操作日志与派生层相同。
#[test]
fn slicing_a_batch_does_not_change_the_result() {
    let (_a, _b, loc) = world(1 << 20);
    let (mut base, segs) = receiver(&loc);
    let mut want: Option<(Vec<String>, String)> = None;
    for budget in [None, Some(256), Some(1000), Some(5000)] {
        let mut d = base.copy("run-s");
        feed(&d, arrival(&segs, 0), budget, T1 + 40, &|_| {});
        let got = (tables(&d).remove("ops").unwrap(), d.derived());
        match &want {
            Some(w) => assert!(*w == got, "{budget:?}"),
            None => want = Some(got),
        }
    }
}

/// 一段切成几片落，只验、只解一次；换了内容（同一段重交、别的段）照样重新验。收段会话结束就放掉。
#[test]
fn a_segment_sliced_across_transactions_is_opened_once() {
    let (_a, _b, loc) = world(1 << 20);
    let (mut base, segs) = receiver(&loc);
    let d = base.copy("run-o");
    let distinct = segs.concat().len() as u64;
    SEGMENTS_OPENED.set(0);
    let slices = feed(&d, segs.concat(), Some(200), T1 + 40, &|_| {}).len();
    assert!(slices > 10, "{slices}");
    assert_eq!(SEGMENTS_OPENED.get(), distinct);
    // 停在中途的一段被改过一个字节：不拿留着的那份顶替。
    let e = base.copy("run-p");
    let first = segs.iter().map(|s| &s[0]).max_by_key(|b| b.len());
    let first = first.unwrap().clone();
    let (v, _) = cmd(
        e.h,
        "ingest",
        T1 + 40,
        json!({"maxItems": 50}),
        &[first.clone()],
    );
    assert_eq!((&v["rest"], &v["landed"]), (&json!(0), &json!(50)));
    let mut bad = first.clone();
    *bad.last_mut().unwrap() ^= 1;
    let (v, _) = cmd(e.h, "ingest", T1 + 41, json!({"maxItems": 50}), &[bad]);
    assert_eq!(
        (&v["rejected"], &v["landed"]),
        (&json!(1), &json!(0)),
        "{v}"
    );
    let (v, _) = cmd(
        e.h,
        "ingest",
        T1 + 42,
        json!({"maxItems": 50}),
        &[first.clone()],
    );
    assert_eq!(v["landed"], json!(50), "{v}");
    let core = core_of(e.h).unwrap();
    assert!(core.segments.holds());
    cmd(e.h, "ingest_end", T1 + 43, json!({}), &[]);
    assert!(!core.segments.holds());
}

/// 一片落到一半出错：整片没发生（每张表与之前逐行相同），之前的片都在；接着重交剩下的，与从没出过错的库逐行相同。
#[test]
fn a_failed_slice_changes_nothing_and_the_rest_resumes() {
    let (_a, _b, loc) = world(1 << 20);
    let (mut base, segs) = receiver(&loc);
    let (broken, clean) = (base.copy("run-f"), base.copy("run-g"));
    let budget = json!({"maxItems": 700});
    let all = segs.concat();
    let (first, _) = cmd(broken.h, "ingest", T1 + 40, budget.clone(), &all);
    let mut rest = all.clone();
    rest.drain(..first["rest"].as_u64().unwrap() as usize);
    let before = tables(&broken);
    let core = core_of(broken.h).unwrap();
    core.writer()
        .unwrap()
        .execute_batch(
            "CREATE TEMP TRIGGER boom BEFORE INSERT ON main.log_ix WHEN NEW.k % 100 = 99
             BEGIN SELECT RAISE(FAIL, 'injected'); END;",
        )
        .unwrap();
    let req = g4req("ingest", T1 + 40, budget);
    let e = raw(broken.h, &req, &rest).unwrap_err();
    assert!(e.contains("injected"), "{e}");
    assert_same(&before, &tables(&broken), "after the failure");
    core.writer()
        .unwrap()
        .execute_batch("DROP TRIGGER temp.boom")
        .unwrap();
    feed(&broken, rest, Some(700), T1 + 40, &|_| {});
    feed(&clean, all, Some(700), T1 + 40, &|_| {});
    assert_same(&tables(&broken), &tables(&clean), "after the retry");
    let (mut broken, mut clean) = (broken, clean);
    assert_eq!(broken.derived(), clean.derived());
}

/// 收段也不逐行触发：整批落的索引行、缓存层的卡行与统计行一次都不跑库里的触发器；对照侧逐条落，每行都跑。
#[test]
fn a_segment_never_falls_back_to_a_trigger_per_row() {
    let (_a, _b, loc) = world(1 << 20);
    let (mut base, segs) = receiver(&loc);
    let hits = |d: Dev| {
        let core = core_of(d.h).unwrap();
        count_row_triggers(&core.writer().unwrap());
        feed(&d, segs.concat(), None, T1 + 40, &|_| {});
        let n = row_triggers(&core.writer().unwrap());
        n
    };
    let run = hits(base.copy("run-h"));
    let single = one_by_one(|| hits(base.copy("run-i")));
    for ((table, n, rows), (_, each, same)) in run.into_iter().zip(single) {
        assert_eq!(rows, same, "{table}");
        assert!(rows >= NOTES, "{table}: {rows} rows");
        assert!(n < 16, "{table}: {n} row triggers fired for {rows} rows");
        assert!(each >= NOTES, "{table}: the counter counts ({each})");
    }
}
