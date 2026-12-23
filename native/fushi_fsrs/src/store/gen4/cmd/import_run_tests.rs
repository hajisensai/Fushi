//! 整批导入（`writes.rs` [super::writes::Session] 的攒批、`native.rs` `write_run`、`derive.rs` `queue_run`）与逐条写逐条维护的
//! 等价性：同一个库、同一批输入，一侧按产品路径整批落，一侧关掉攒批（[super::writes::ONE_BY_ONE]：每条操作当场落库、
//! 当场进索引、由触发器标脏），之后**整个库文件的每一张表**逐行相同——操作日志、派生表、缓存层、摘要、落库序、本机时钟都在内；
//! 导出的操作流（同步产出由它决定）与回包也逐字相同。

use std::collections::BTreeMap;
use std::sync::Arc;

use rusqlite::Connection;
use rusqlite::types::Value as Cell;
use serde_json::{Value, json};

use super::dispatch_tests::{T1, call, g4req, migrated};
use super::study;
use super::tests::{Pair, T0, library};
use super::writes::{self, ImportDraft, ONE_BY_ONE, Session};
use crate::gen4::op::{Body4, Edit4};
use crate::gen4_ids::rules::{self, CANONICAL};
use crate::store::gen4::derive::tests::{assert_rebuild_is_identity, dump};
use crate::store::gen4::derive::{Index, Ref};
use crate::store::gen4::export::export_ops;
use crate::store::gen4::truth::Truth;
use crate::store::queue::StudyHub;
use crate::store::sync2::tests::{DAY, Device, P};
use crate::sync2::id::{Id, Key};
use crate::sync2::op::EntKind;

const ME: [u8; 16] = [0xe4; 16];
pub(super) const NOTE_TYPE: i64 = 1_700_000_000_779;

/// 一个建好本机身份的新代库。
fn opened(d: &Device) -> Pair<'_> {
    let p = Pair::new(d);
    let made = Truth::new(&p.g4).tx(|t| t.create_self(p.col, &Id(ME), &[9; 32], None, T0));
    assert_eq!(made, Ok(true));
    p
}

/// 全部表的全部行（每张表内排好序）。
pub(super) fn everything(c: &Connection) -> BTreeMap<String, Vec<String>> {
    let mut names = c
        .prepare("SELECT name FROM main.sqlite_schema WHERE type = 'table'")
        .unwrap();
    let names: Vec<String> = names
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    names
        .into_iter()
        .map(|name| {
            let mut st = c.prepare(&format!("SELECT * FROM {name}")).unwrap();
            let n = st.column_count();
            let mut rows: Vec<String> = st
                .query_map([], |r| {
                    let cells: Result<Vec<Cell>, _> = (0..n).map(|i| r.get(i)).collect();
                    Ok(format!("{:?}", cells?))
                })
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap();
            rows.sort();
            (name, rows)
        })
        .collect()
}

pub(super) fn assert_same(
    a: &BTreeMap<String, Vec<String>>,
    b: &BTreeMap<String, Vec<String>>,
    at: &str,
) {
    assert_eq!(
        a.keys().collect::<Vec<_>>(),
        b.keys().collect::<Vec<_>>(),
        "{at}"
    );
    for (name, rows) in a {
        let other = &b[name];
        assert_eq!(rows.len(), other.len(), "{at}: rows of {name}");
        for (x, y) in rows.iter().zip(other) {
            assert_eq!(x, y, "{at}: {name}");
        }
    }
}

/// 导出的操作流。
fn exported(p: &Pair<'_>) -> Vec<u8> {
    export_ops(&Truth::new(&p.g4), p.col, Vec::new()).unwrap().0
}

fn digest(p: &Pair<'_>) -> String {
    p.ix(|ix| ix.digest()).unwrap()
}

pub(super) fn draft(kind: &str, entity: &str, key: &str, v: Value, init: bool) -> Value {
    json!({
        "e": {"t": "edit", "x": {"p": P, "k": kind, "e": entity, "f": key, "v": v, "ts": "anchored"}},
        "note": if kind == "note" { json!(entity) } else { Value::Null },
        "init": init,
    })
}

/// 笔记类型：两个字段、两个模板。
pub(super) fn note_type() -> Vec<Value> {
    let nt = rules::note_type(CANONICAL, NOTE_TYPE);
    let mut out = vec![
        json!({"e": {"t": "entity", "x": {"id": nt.text(), "p": P, "k": "notetype",
            "d": {"createdAt": 1, "ankiNum": NOTE_TYPE, "ntKind": "standard"}}}, "note": null}),
    ];
    for i in 0..2 {
        out.push(draft(
            "notetype",
            &nt.text(),
            &format!("fieldDef/{}", rules::field(&nt, i).text()),
            json!({"name": format!("F{i}"), "ord": i, "ankiNum": i}),
            true,
        ));
        out.push(draft(
            "notetype",
            &nt.text(),
            &format!("tmplDef/{}", rules::template(&nt, i).text()),
            json!({"name": format!("Card {i}"), "ord": i, "ankiNum": i,
                "front": format!("{{{{F{i}}}}}")}),
            true,
        ));
    }
    out
}

pub(super) fn note_id(n: i64) -> String {
    rules::note(CANONICAL, &format!("run-{n}")).text()
}

/// 笔记 [n]：两张卡、带媒体引用的字段、标签、调度字段、每张卡 [logs] 条日志；七条里有一条日志的来源卡已删除。[again]：
/// 这条本机已有，按「更新」重导（字段不是初值，已删除的恢复）。
fn note_items(n: i64, logs: i64, again: bool) -> Vec<Value> {
    let nt = rules::note_type(CANONICAL, NOTE_TYPE);
    let x = rules::note(CANONICAL, &format!("run-{n}"));
    let xt = x.text();
    let mut out = vec![
        json!({"e": {"t": "entity", "x": {"id": xt, "p": P, "k": "note",
            "d": {"createdAt": n + 1, "guid": format!("run-{n}"), "noteTypeId": nt.text()}}}, "note": null}),
    ];
    for i in 0..2 {
        let html = format!("語{n}<img src=\"m{}.png\">[sound:s{n}.mp3] {again}", n % 5);
        let key = format!("f/{}", rules::field(&nt, i).text());
        out.push(draft("note", &xt, &key, json!(html), !again));
    }
    out.push(draft(
        "note",
        &xt,
        "tags",
        json!(["bench", format!("t{}", n % 3)]),
        !again,
    ));
    if again {
        out.push(draft("note", &xt, "deleted", Value::Null, false));
        // 同一批里同一个键写两次：后一条盖前一条。
        let key = format!("f/{}", rules::field(&nt, 0).text());
        out.push(draft("note", &xt, &key, json!(format!("語{n}!")), false));
    }
    for i in 0..2 {
        let card = rules::card(&x, &rules::template(&nt, i), 0);
        let ct = card.text();
        for (key, v) in [
            ("newPos", json!(n * 2 + i)),
            ("suspended", json!(n % 4 == 0)),
        ] {
            let mut d = draft("card", &ct, key, v, true);
            d["note"] = json!(xt);
            out.push(d);
        }
        for k in 0..logs {
            let at = 1_600_000_000_000 + n * 1_000 + i + k * DAY;
            out.push(json!({"e": {"t": "log", "x": {
                "id": rules::imported_revlog(&card, at).text(), "p": P, "card": ct,
                "kind": "review", "rating": 1 + (n + k) % 4, "at": at, "ts": "wall", "origin": "anki",
                "rtype": if k == 0 { "learn" } else { "review" }, "dur": 1_000, "alg": "anki",
                "utcOff": 0, "rollover": 4, "fv": 1, "ankiId": at,
                "res": {"queue": "review", "ivl": k + 1, "step": 0, "reps": k + 1, "lapses": 0,
                    "scheduler": "fushi"}
            }}, "note": xt}));
        }
    }
    if n % 7 == 0 {
        let cid = 1_500_000_000_000 + n;
        let card = rules::deleted_anki_card(&rules::builtin_default_deck(CANONICAL), cid);
        let at = 1_550_000_000_000 + n;
        out.push(json!({"e": {"t": "log", "x": {
            "id": rules::imported_revlog(&card, at).text(), "p": P, "card": card.text(),
            "kind": "review", "rating": 3, "at": at, "ts": "wall", "origin": "anki", "rtype": "learn",
            "dur": 1_000, "alg": "anki", "utcOff": 0, "rollover": 4, "fv": 1, "ankiId": at,
            "res": {"queue": "review", "ivl": 1, "step": 0, "reps": 1, "lapses": 0, "scheduler": "fushi"},
            "ankiDeletedCard": cid
        }}}));
    }
    out
}

pub(super) fn notes_items(notes: std::ops::Range<i64>, logs: i64, old: i64) -> Vec<Value> {
    notes.flat_map(|n| note_items(n, logs, n < old)).collect()
}

/// 编成 [blocks] 块再解（`dispatch.rs` 的入口）。
fn parsed(items: &[Value], blocks: usize) -> Vec<ImportDraft> {
    let blobs: Vec<Vec<u8>> = items
        .chunks(items.len().div_ceil(blocks).max(1))
        .map(|c| Value::Array(c.to_vec()).to_string().into_bytes())
        .collect();
    writes::import_items(&blobs).unwrap()
}

pub(super) fn one_by_one<T>(f: impl FnOnce() -> T) -> T {
    ONE_BY_ONE.set(true);
    let v = f();
    ONE_BY_ONE.set(false);
    v
}

fn import(p: &Pair<'_>, now: i64, items: &[Value], blocks: usize) -> Result<Value, String> {
    let t = Truth::new(&p.g4);
    writes::import_drafts(&t, p.col, &json!({"now": now}), parsed(items, blocks))
}

fn apply(p: &Pair<'_>, now: i64, items: &[Value]) {
    writes::apply(&Truth::new(&p.g4), p.col, &json!({"now": now}), items).unwrap();
}

/// 已有的内容：一小批笔记，其中一条后来删掉、一条本机改过。
fn before_the_package(p: &Pair<'_>) {
    let mut first = note_type();
    first.extend(notes_items(0..12, 2, 0));
    import(p, T1, &first, 1).unwrap();
    let field = rules::field(&rules::note_type(CANONICAL, NOTE_TYPE), 1).text();
    apply(
        p,
        T1 + 1,
        &[
            draft("note", &note_id(3), "deleted", json!(T1), false),
            draft(
                "note",
                &note_id(5),
                &format!("f/{field}"),
                json!("本機"),
                false,
            ),
        ],
    );
}

const NOTES: i64 = 170;

/// 整批与逐条：已有笔记、删过又重导、本机改过、多模板、媒体、标签、带调度历史、来源卡已删除的日志、同一包再导一遍。每一步之后
/// 整个库逐行相同，回包、摘要、导出流逐字相同；末尾派生层与从头重建相同。
#[test]
fn a_batched_import_leaves_the_same_library_as_one_op_at_a_time() {
    let lib = library();
    let (run, single) = (opened(&lib), opened(&lib));
    before_the_package(&run);
    one_by_one(|| before_the_package(&single));
    assert_same(&everything(&run.g4), &everything(&single.g4), "before");
    let package = notes_items(0..NOTES, 3, 12);
    let ops = |p: &Pair<'_>| Truth::new(&p.g4).last_of(p.col, &Id(ME)).unwrap();
    for (i, at) in ["the package", "the same package again"].iter().enumerate() {
        let (now, had) = (T1 + 10 + i as i64, ops(&run));
        let a = import(&run, now, &package, 4).unwrap();
        let b = one_by_one(|| import(&single, now, &package, 1)).unwrap();
        assert_eq!(a, b, "{at}: reply");
        assert_same(&everything(&run.g4), &everything(&single.g4), at);
        assert_eq!(digest(&run), digest(&single), "{at}");
        assert_eq!(exported(&run), exported(&single), "{at}");
        if i == 0 {
            assert!(ops(&run) - had > 2_000, "{at}: wrote a real batch");
        }
    }
    let count = |sql: &str| -> i64 { run.g4.query_row(sql, [], |r| r.get(0)).unwrap() };
    assert!(count("SELECT COUNT(*) FROM cards") >= NOTES * 2);
    assert!(count("SELECT COUNT(*) FROM stats") >= NOTES * 2 * 3);
    assert_rebuild_is_identity(&Truth::new(&run.g4), run.col);
}

/// 每批多少条笔记不影响内容：一整批落的、每 40 条一批落的（宿主旧的批大小）、落到一半停下再从头重导整个包的，操作日志、派生表
/// 与缓存层逐行相同（变更记录 `cache_log` 与代号按批记，不比）。
#[test]
fn the_batch_size_and_a_cancelled_first_try_do_not_change_the_result() {
    let lib = library();
    let package = notes_items(12..NOTES, 3, 0);
    let per_note: Vec<Vec<Value>> = (12..NOTES).map(|n| note_items(n, 3, false)).collect();
    let small: Vec<Vec<Value>> = per_note.chunks(40).map(|c| c.concat()).collect();
    let whole = opened(&lib);
    before_the_package(&whole);
    import(&whole, T1 + 10, &package, 3).unwrap();
    let ops = |p: &Pair<'_>| everything(&p.g4).remove("ops").unwrap();
    let want = (ops(&whole), dump(&whole.g4, whole.col), digest(&whole));

    let split = opened(&lib);
    before_the_package(&split);
    for b in &small {
        import(&split, T1 + 10, b, 1).unwrap();
    }
    assert!(
        want == (ops(&split), dump(&split.g4, split.col), digest(&split)),
        "small batches"
    );

    let stopped = opened(&lib);
    before_the_package(&stopped);
    for b in &small[..2] {
        import(&stopped, T1 + 10, b, 1).unwrap();
    }
    assert_rebuild_is_identity(&Truth::new(&stopped.g4), stopped.col);
    import(&stopped, T1 + 10, &package, 3).unwrap();
    // 停下之前落了的再来一遍：同一个 ID 的日志、已有值的初值都不再生效，卡片缓存与统计相同。
    for table in [
        "notes",
        "cards",
        "stats",
        "rwkv_last",
        "note_languages",
        "anki_members",
    ] {
        let rows = |d: &[String]| -> Vec<String> {
            let head = format!("{table} ");
            d.iter().filter(|l| l.starts_with(&head)).cloned().collect()
        };
        assert_eq!(
            rows(&want.1),
            rows(&dump(&stopped.g4, stopped.col)),
            "{table}"
        );
    }
    assert_rebuild_is_identity(&Truth::new(&stopped.g4), stopped.col);
}

/// 一批落到一半出错：整批没发生（每张表与之前逐行相同），停掉的触发器都回来了，同一条连接上接着导入与从没出过错的库相同。
#[test]
fn a_failed_batch_changes_nothing_and_the_next_one_works() {
    let lib = library();
    let (broken, clean) = (opened(&lib), opened(&lib));
    before_the_package(&broken);
    before_the_package(&clean);
    let hub = Arc::new(StudyHub::default());
    study::install_touch(&hub, &broken.g4).unwrap();
    let before = everything(&broken.g4);
    let package = notes_items(12..NOTES, 2, 0);
    // 真相层在写完索引行之后拒绝提交：半批已经写下。
    broken
        .g4
        .execute_batch(
            "CREATE TEMP TRIGGER boom BEFORE INSERT ON main.log_ix WHEN NEW.k % 500 = 499
             BEGIN SELECT RAISE(FAIL, 'injected'); END;",
        )
        .unwrap();
    let with_hub = |now: i64| {
        let t = Truth::new(&broken.g4).with_study(Arc::clone(&hub));
        writes::import_drafts(&t, broken.col, &json!({"now": now}), parsed(&package, 2))
    };
    let triggers = |c: &Connection| -> i64 {
        c.query_row(
            "SELECT COUNT(*) FROM temp.sqlite_schema WHERE type = 'trigger'",
            [],
            |r| r.get(0),
        )
        .unwrap()
    };
    let had = triggers(&broken.g4);
    let e = with_hub(T1 + 10).unwrap_err();
    assert!(e.contains("injected"), "{e}");
    assert_same(&before, &everything(&broken.g4), "after the failure");
    assert_eq!(triggers(&broken.g4), had);
    broken.g4.execute_batch("DROP TRIGGER temp.boom").unwrap();
    let a = with_hub(T1 + 11).unwrap();
    let b = import(&clean, T1 + 11, &package, 1).unwrap();
    assert_eq!(a, b);
    assert_same(
        &everything(&broken.g4),
        &everything(&clean.g4),
        "after the retry",
    );
    // 触发器照样在：逐条写的一条修改标脏、记给常驻状态。
    let _ = hub.take_study(&broken.col.to_string());
    apply(
        &broken,
        T1 + 12,
        &[draft("note", &note_id(20), "deleted", json!(T1), false)],
    );
    assert!(!hub.take_study(&broken.col.to_string()).is_empty());
    assert_rebuild_is_identity(&Truth::new(&broken.g4), broken.col);
}

/// 整批写不逐行触发，记给常驻读侧状态（出卡队列、统计原料、浏览）的待重读与触发器逐条记下的是同一批行。
#[test]
fn a_run_marks_what_the_triggers_would() {
    let lib = library();
    let marks = |serial: bool| {
        let p = opened(&lib);
        before_the_package(&p);
        let hub = Arc::new(StudyHub::default());
        study::install_touch(&hub, &p.g4).unwrap();
        let t = Truth::new(&p.g4).with_study(Arc::clone(&hub));
        let items = parsed(&notes_items(0..NOTES, 2, 12), 1);
        let go = || writes::import_drafts(&t, p.col, &json!({"now": T1 + 10}), items).unwrap();
        if serial {
            one_by_one(go)
        } else {
            go()
        };
        let key = p.col.to_string();
        let sorted = |d: crate::store::queue::Dirty| {
            assert!(!d.overflow);
            let list = |s: std::collections::HashSet<String>| {
                let mut v: Vec<String> = s.into_iter().collect();
                v.sort();
                v
            };
            let mut at: Vec<i64> = d.stats_at.into_iter().collect();
            at.sort_unstable();
            (list(d.cards), list(d.logs), list(d.notes), at)
        };
        (sorted(hub.take_study(&key)), sorted(hub.take_stats(&key)))
    };
    let (run, single) = (marks(false), marks(true));
    assert!(
        run.0.0.len() as i64 >= NOTES * 2 && run.0.1.len() as i64 >= (NOTES * 2 - 24) * 2,
        "{}",
        run.0.1.len()
    );
    assert_eq!(run, single);
}

/// 一批的固定读写不随条数涨：本机时钟只写一次；一批只算一趟缓存层（回包 `settled.cacheNotes` = 这一批的笔记数，别名表 0 次
/// 整表重算）。
#[test]
fn a_batch_pays_its_fixed_costs_once() {
    let lib = library();
    let p = opened(&lib);
    before_the_package(&p);
    p.g4.execute_batch(
        "CREATE TEMP TABLE hits (n INTEGER);
         CREATE TEMP TRIGGER hit AFTER UPDATE ON main.self_ BEGIN INSERT INTO hits VALUES (1); END;",
    )
    .unwrap();
    let hits = || -> i64 {
        p.g4.query_row("SELECT COUNT(*) FROM hits", [], |r| r.get(0))
            .unwrap()
    };
    let mut seen = 0;
    for (range, notes) in [(12..32, 20), (32..NOTES, NOTES - 32)] {
        let v = import(&p, T1 + 10, &notes_items(range, 3, 0), 1).unwrap();
        assert_eq!(hits() - seen, 1, "one clock write per batch");
        seen = hits();
        assert_eq!(v["settled"]["aliasRebuilds"], json!(0), "{}", v["settled"]);
        assert_eq!(v["settled"]["cacheNotes"], json!(notes), "{}", v["settled"]);
    }
}

/// 整批写最多的那几张表：操作的索引行与缓存层的卡行 / 统计行。
const BULK_TABLES: [&str; 6] = ["log_ix", "reg_ix", "tag_ix", "ent_ix", "cards", "stats"];

/// 在库里（不是临时）给 [BULK_TABLES] 各装一个数插入的触发器：逐行触发时每行记一次，停着触发器整批写时一次不记
/// （[crate::store::gen4::truth::Truth::quiet]）。
pub(super) fn count_row_triggers(c: &Connection) {
    let mut q = "CREATE TABLE trigger_hits (tbl TEXT NOT NULL);".to_owned();
    for t in BULK_TABLES {
        q.push_str(&format!(
            "CREATE TRIGGER hit_{t} AFTER INSERT ON {t} BEGIN INSERT INTO trigger_hits VALUES ('{t}'); END;"
        ));
    }
    c.execute_batch(&q).unwrap();
}

/// 每张表（逐行触发了几次、现在几行）。
pub(super) fn row_triggers(c: &Connection) -> Vec<(&'static str, i64, i64)> {
    let count = |q: String| -> i64 { c.query_row(&q, [], |r| r.get(0)).unwrap() };
    BULK_TABLES
        .into_iter()
        .map(|t| {
            (
                t,
                count(format!(
                    "SELECT COUNT(*) FROM trigger_hits WHERE tbl = '{t}'"
                )),
                count(format!("SELECT COUNT(*) FROM {t}")),
            )
        })
        .collect()
}

/// 整批导入不逐行触发：几千行索引行、卡行、统计行一次都不跑库里的触发器；对照侧逐条写，每行都跑（这条测试数得到）。
#[test]
fn a_batch_never_falls_back_to_a_trigger_per_row() {
    let lib = library();
    let hits = |serial: bool| {
        let p = opened(&lib);
        import(&p, T1, &note_type(), 1).unwrap();
        count_row_triggers(&p.g4);
        let items = notes_items(0..NOTES, 3, 0);
        let go = || import(&p, T1 + 10, &items, 2).unwrap();
        if serial {
            one_by_one(go)
        } else {
            go()
        };
        row_triggers(&p.g4)
    };
    let (run, single) = (hits(false), hits(true));
    for ((table, n, rows), (_, each, same)) in run.into_iter().zip(single) {
        assert_eq!(rows, same, "{table}");
        assert!(rows >= NOTES, "{table}: {rows} rows");
        assert_eq!(n, 0, "{table}: row triggers fired during a batch");
        assert!(each >= NOTES, "{table}: the counter counts ({each})");
    }
}

/// 批量写入期间 WAL 放得更大，但过后留在盘上的有上限；阈值在最外层结束时恢复。
#[test]
fn the_wal_a_bulk_write_leaves_behind_is_bounded() {
    let m = migrated();
    let core = crate::store::ffi::core_of(m.h).unwrap();
    let pragma = |name: &str| -> i64 {
        core.writer()
            .unwrap()
            .query_row(&format!("PRAGMA {name}"), [], |r| r.get(0))
            .unwrap()
    };
    let had = pragma("wal_autocheckpoint");
    assert_eq!(core.bulk(true), Ok(1));
    let during = pragma("wal_autocheckpoint");
    assert_eq!(during, crate::store::BULK_WAL_AUTOCHECKPOINT_PAGES);
    assert_eq!(core.bulk(false), Ok(0));
    assert_eq!(pragma("wal_autocheckpoint"), had);
    let kept = pragma("journal_size_limit");
    assert_eq!(kept, crate::store::BULK_WAL_KEEP_BYTES);
}

/// 经 C ABI 导入一大批（新牌组、新笔记、日志）之后，常驻的出卡会话、统计原料、牌组树都看得见它，与整份重算相同。
#[test]
fn resident_readers_see_a_batched_import() {
    let m = migrated();
    let core = crate::store::ffi::core_of(m.h).unwrap();
    let col = super::resident_tests::col_of(&core);
    let now = T1 + 3_600_000;
    super::resident_tests::check(m.h, &core, col, now, "before");
    let deck = "0193a1b2-0000-7000-8000-0000000000d9";
    let mut items = vec![
        json!({"e": {"t": "entity", "x": {"id": deck, "p": P, "k": "deck", "d": {"createdAt": 1}}}, "note": null}),
        draft("deck", deck, "name", json!("Imported"), true),
    ];
    items.extend(note_type());
    for n in 0..80 {
        items.extend(note_items(n, 2, false));
        items.push(draft("note", &note_id(n), "deck", json!(deck), true));
    }
    for i in 0..2 {
        let req = g4req("import_drafts", now + 1 + i, json!({"echoEdits": false}));
        let (v, _) = call(m.h, &req, Some(&items)).unwrap();
        assert_eq!(v["edits"], json!([]), "not echoed");
        super::resident_tests::check(m.h, &core, col, now + 2 + i, "after");
    }
    let n = core
        .read(|t| {
            let ix = Index::new(t, col);
            Ok(ix.digest()?.len())
        })
        .unwrap();
    assert!(n > 0);
}

/// 攒着的操作刚好落完（攒满自己先落一次，或读派生层之前落的）之后才登记的归属提示照样交给别名表：缓存层还没有
/// 这张卡、它的笔记这一批没动过时，丢了提示就证不出它、整张别名表重算。
#[test]
fn a_card_hint_given_right_after_a_flush_is_kept() {
    let lib = library();
    let p = opened(&lib);
    before_the_package(&p);
    let nt = rules::note_type(CANONICAL, NOTE_TYPE);
    let rebuilt = |guid: &str, hinted: bool| -> Value {
        let note = rules::note(CANONICAL, guid);
        let mut bare = note_items(500, 0, false);
        bare.truncate(2);
        bare[0]["e"]["x"]["id"] = json!(note.text());
        bare[0]["e"]["x"]["d"]["guid"] = json!(guid);
        bare[1]["e"]["x"]["e"] = json!(note.text());
        apply(&p, T1 + 9, &bare);
        let card = Key::Uuid(rules::card(&note, &rules::template(&nt, 0), 0));
        let gone =
            p.g4.execute("DELETE FROM cards WHERE id = ?1", [Ref::of(&card)]);
        assert_eq!(gone, Ok(1));
        let body = Body4::Edit(Edit4 {
            kind: EntKind::Card,
            entity: card.clone(),
            key: "suspended".to_owned(),
            value: "true".to_owned(),
            machine: false,
            anchored: false,
            stamp: None,
        });
        let t = Truth::new(&p.g4);
        t.tx(|t| {
            let mut s = Session::open(t, p.col)?;
            s.batch()?;
            s.put(body, T1 + 10)?;
            s.flush()?;
            if hinted {
                s.card_hint(card, Key::Uuid(note));
            }
            let mut v = json!({});
            s.finish(&mut v)?;
            Ok(v["settled"]["aliasRebuilds"].clone())
        })
        .unwrap()
    };
    assert_eq!(rebuilt("hinted", true), json!(0));
    // 对照：没有提示确实要整表重算（这条测试测得出提示丢没丢）。
    assert_eq!(rebuilt("plain", false), json!(1));
}
