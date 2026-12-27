//! 查词事件（`cmd/lookups.rs`，种类 16 `Lookup`）：一律经 C ABI。
//!
//! - 记一条、按时间窗 / 词键读、分页游标读完全部；同一个事件 ID 只记一次；坏的事件拒、什么都不写。
//! - 两台设备经文件夹位置同步：各自记的查词两边都读得到、逐项相同；派生层增量 == 重建。
//! - 删 profile（`profile_purge`）：这个集合的查词操作与投影一起没了，另一个 profile 的不动。
//! - 不认识种类 16 的旧版本留下的库（真相里有查词、`lookup_ix` 空、缓存口径 10）：开库的 `cache_config_set` 就地补齐，
//!   与重建相同。
//! - 新语句的查询计划不扫整个集合。

use rusqlite::{Connection, OpenFlags};
use serde_json::{Value, json};

use super::dispatch_tests::{T1, cfg, g4};
use super::sync_tests::{Dev, Loc, Opts, raw, sync_all};
use crate::store::gen4::cache::RULES_KEY;
use crate::store::gen4::derive::LOOKUP_OPS_SQL;
use crate::store::gen4::derive::tests::assert_rebuild_is_identity;
use crate::store::gen4::files::GEN4_FILE;
use crate::store::gen4::schema::open_in_memory;
use crate::store::sync2::tests::P;

const P2: &str = "0193a1b2-0000-7000-8000-00000000cafe";
const CARD: &str = "0193a1b2-0000-7000-8000-0000000c0a7d";

fn uuid(n: u32) -> String {
    format!("0193a1b2-0000-7000-8000-{n:012x}")
}

fn event(n: u32, at: i64, headword: &str, reading: &str, source: &str) -> Value {
    json!({
        "id": uuid(0x1000 + n),
        "at": at,
        "headword": headword,
        "reading": reading,
        "keySrc": "jmdict",
        "source": source,
        "dwellMs": 1200 + n,
        "cardId": null,
        "candidates": [],
    })
}

fn record_as(d: &Dev, profile: &str, e: &Value) -> Value {
    g4(
        d.h,
        "lookup_record",
        T1 + 5,
        json!({"profile": profile, "event": e}),
    )
}

fn record(d: &Dev, e: &Value) -> Value {
    record_as(d, P, e)
}

fn read_as(d: &Dev, profile: &str, q: Value) -> Value {
    let mut q = q;
    q["profile"] = json!(profile);
    g4(d.h, "lookup_read", T1 + 6, q)
}

fn read(d: &Dev, q: Value) -> Value {
    read_as(d, P, q)
}

fn events(v: &Value) -> Vec<Value> {
    v["events"].as_array().unwrap().clone()
}

/// 一页一页读完（`next` 原样放进 `after`），每页 [limit] 条。
fn read_all(d: &Dev, profile: &str, limit: u64) -> Vec<Value> {
    let mut out = Vec::new();
    let mut after = Value::Null;
    loop {
        let v = read_as(d, profile, json!({"after": after, "limit": limit}));
        let page = events(&v);
        assert!(page.len() as u64 <= limit);
        out.extend(page);
        if v["next"].is_null() {
            return out;
        }
        after = v["next"].clone();
    }
}

#[test]
fn record_then_read_by_window_word_and_pages() {
    let d = Dev::new("lk-rw");
    let mut full = event(1, 1_000, "鯨", "くじら", "reader");
    full["cardId"] = json!(CARD);
    full["candidates"] = json!([{"headword": "勇魚", "reading": "いさな"}]);
    full["keySrc"] = json!("local");
    let v = record(&d, &full);
    assert_eq!(v["recorded"], json!(true), "{v}");
    // 统一写回包与本机状态行都在（宿主按改投影的命令接）。
    assert!(v["localRevision"].is_i64(), "{v}");
    assert!(v["nextSeq"].is_i64(), "{v}");
    for (n, at, w, r, src) in [
        (2, 2_000, "猫", "ねこ", "video"),
        (3, 3_000, "鯨", "げい", "galgame"),
        (4, 4_000, "鯨", "くじら", "srs_review"),
        (5, 5_000, "犬", "いぬ", "global"),
        (6, 5_000, "狐", "きつね", "other"),
    ] {
        assert_eq!(
            record(&d, &event(n, at, w, r, src))["recorded"],
            json!(true)
        );
    }
    // 同一个事件 ID 再记：不写。
    let again = record(&d, &event(2, 9_999, "別", "べつ", "reader"));
    assert_eq!(again["recorded"], json!(false), "{again}");

    let all = events(&read(&d, json!({})));
    assert_eq!(all.len(), 6);
    assert_eq!(all[0], full, "写进去什么读出来什么");
    let ats: Vec<i64> = all.iter().map(|e| e["at"].as_i64().unwrap()).collect();
    assert_eq!(ats, vec![1_000, 2_000, 3_000, 4_000, 5_000, 5_000]);
    assert_eq!(all[1]["candidates"], json!([]));
    assert_eq!(all[1]["cardId"], Value::Null);
    assert_eq!(all[1]["dwellMs"], json!(1202));

    // 时间窗 [from, to)。
    let w = events(&read(&d, json!({"from": 2_000, "to": 4_000})));
    assert_eq!(
        w.iter()
            .map(|e| e["at"].as_i64().unwrap())
            .collect::<Vec<_>>(),
        vec![2_000, 3_000]
    );
    // 词键：词头 + 读音；只给词头 = 任何读音；窗口同样适用。
    let kujira = events(&read(&d, json!({"headword": "鯨", "reading": "くじら"})));
    assert_eq!(
        kujira
            .iter()
            .map(|e| e["at"].as_i64().unwrap())
            .collect::<Vec<_>>(),
        vec![1_000, 4_000]
    );
    assert_eq!(events(&read(&d, json!({"headword": "鯨"}))).len(), 3);
    assert_eq!(
        events(&read(&d, json!({"headword": "鯨", "from": 2_000}))).len(),
        2
    );
    assert!(events(&read(&d, json!({"headword": "無"}))).is_empty());

    // 分页：同一时刻的两条也不重不漏；每页都满的最后一页之后再来一页空的。
    for limit in [1, 2, 3, 6, 7] {
        assert_eq!(read_all(&d, P, limit), all, "limit {limit}");
    }
    let first = read(&d, json!({"limit": 6}));
    assert!(!first["next"].is_null());
    let rest = read(&d, json!({"limit": 6, "after": first["next"]}));
    assert!(events(&rest).is_empty() && rest["next"].is_null(), "{rest}");
    // 游标落在窗口下界之前：从下界起。
    let one = read(&d, json!({"limit": 1}));
    let v = read(&d, json!({"after": one["next"], "from": 4_000}));
    assert_eq!(events(&v).len(), 3);
}

/// 坏的事件一律拒、什么都不写。
#[test]
fn bad_events_are_refused_and_write_nothing() {
    let d = Dev::new("lk-bad");
    let base = event(1, 1_000, "鯨", "くじら", "reader");
    let bad: Vec<(&str, Value)> = vec![
        ("id", json!("not-a-uuid")),
        ("at", json!(-1)),
        ("headword", json!("")),
        ("keySrc", json!("yomitan")),
        ("source", json!("browser")),
        ("dwellMs", json!(-5)),
        ("cardId", json!("card-1")),
        ("candidates", json!([{"headword": "", "reading": "x"}])),
        (
            "candidates",
            Value::Array(
                (0..257)
                    .map(|i| json!({"headword": format!("h{i}"), "reading": ""}))
                    .collect(),
            ),
        ),
    ];
    for (k, v) in bad {
        let mut e = base.clone();
        e[k] = v;
        let req = super::dispatch_tests::g4req("lookup_record", T1, json!({"event": e}));
        let err = raw(d.h, &req, &[]).unwrap_err();
        assert!(err.contains("lookup_record"), "{k}: {err}");
    }
    let mut no_reading = base.clone();
    no_reading.as_object_mut().unwrap().remove("reading");
    let req = super::dispatch_tests::g4req("lookup_record", T1, json!({"event": no_reading}));
    assert!(raw(d.h, &req, &[]).is_err());
    assert!(events(&read(&d, json!({}))).is_empty());
    // 读的参数同样核对。
    for q in [
        json!({"limit": 0}),
        json!({"limit": 10_001}),
        json!({"reading": "くじら"}),
        json!({"after": [1, 2]}),
    ] {
        let req = super::dispatch_tests::g4req("lookup_read", T1, q.clone());
        assert!(raw(d.h, &req, &[]).is_err(), "{q}");
    }
}

/// 两台设备各记各的，经文件夹位置同步后两边读到同一份；派生层增量 == 重建。
#[test]
fn lookups_travel_with_sync() {
    let mut a = Dev::new("lk-sa");
    let mut b = Dev::new("lk-sb");
    for n in 0..5 {
        record(
            &a,
            &event(n, 10_000 + i64::from(n), "鯨", "くじら", "reader"),
        );
        record(
            &b,
            &event(100 + n, 10_000 + i64::from(n), "猫", "ねこ", "video"),
        );
    }
    let mut full = event(200, 20_000, "犬", "いぬ", "galgame");
    full["cardId"] = json!(CARD);
    full["candidates"] = json!([{"headword": "狗", "reading": "いぬ"}]);
    record(&a, &full);
    let mut loc = Loc::new();
    sync_all(&[&a, &b], &mut loc, T1 + 100, Opts::default());
    let on_a = read_all(&a, P, 4);
    let on_b = read_all(&b, P, 4);
    assert_eq!(on_a.len(), 11);
    assert_eq!(on_a, on_b);
    assert_eq!(on_b.last().unwrap(), &full);
    assert_eq!(
        events(&read(&b, json!({"headword": "鯨", "reading": "くじら"}))).len(),
        5
    );
    // 同步之后再记，下一轮照样过去。
    record(&b, &event(300, 30_000, "狐", "きつね", "global"));
    sync_all(&[&a, &b], &mut loc, T1 + 200, Opts::default());
    assert_eq!(read_all(&a, P, 100), read_all(&b, P, 100));
    assert_eq!(read_all(&a, P, 100).len(), 12);
    assert_eq!(a.derived(), b.derived());
}

/// 删 profile：查词的操作与投影随集合一起没了；另一个 profile 的查词一条不少。
#[test]
fn profile_purge_drops_the_lookups_of_that_collection_only() {
    let d = Dev::new("lk-purge");
    g4(d.h, "identity", T1, json!({"profile": P2}));
    g4(
        d.h,
        "cache_config_set",
        T1,
        json!({"profile": P2, "caches": cfg()}),
    );
    for n in 0..3 {
        record(
            &d,
            &event(n, 1_000 + i64::from(n), "鯨", "くじら", "reader"),
        );
    }
    record_as(&d, P2, &event(50, 1_000, "猫", "ねこ", "reader"));
    let p2_before = read_all(&d, P2, 100);
    assert_eq!(p2_before.len(), 1);
    // P 的事件 ID 不串到 P2：在 P2 里同一个 ID 照样能记（按集合幂等）。
    assert_eq!(
        record_as(&d, P2, &event(0, 9_000, "鯨", "くじら", "reader"))["recorded"],
        json!(true)
    );
    let p2_before = read_all(&d, P2, 100);
    let v = g4(d.h, "profile_purge", T1 + 10, json!({}));
    assert!(v["tables"]["lookup_ix"].as_i64().unwrap() >= 3, "{v}");
    let c = Connection::open_with_flags(d.dir.0.join(GEN4_FILE), OpenFlags::SQLITE_OPEN_READ_ONLY)
        .unwrap();
    let left: i64 = c
        .query_row("SELECT COUNT(*) FROM lookup_ix", [], |r| r.get(0))
        .unwrap();
    assert_eq!(left, 2, "只剩 P2 的两条");
    let ops: i64 = c
        .query_row("SELECT COUNT(*) FROM ops WHERE kind = 16", [], |r| r.get(0))
        .unwrap();
    assert_eq!(ops, 2, "真相里 P 的查词操作也删了");
    assert_eq!(read_all(&d, P2, 100), p2_before);
}

/// 不认识种类 16 的旧版本留下的库：别的设备写的查词原样存在真相里、`lookup_ix` 是空的，缓存口径记的是 10。开库的
/// `cache_config_set` 就地补齐（不整层重建），结果与重建相同。
#[test]
fn an_old_reader_library_fills_lookups_in_place_on_open() {
    let a = Dev::new("lk-olda");
    let mut b = Dev::new("lk-oldb");
    for n in 0..4 {
        record(
            &a,
            &event(n, 1_000 + i64::from(n), "鯨", "くじら", "reader"),
        );
    }
    let mut loc = Loc::new();
    sync_all(&[&a, &b], &mut loc, T1 + 100, Opts::default());
    let want = read_all(&b, P, 100);
    assert_eq!(want.len(), 4);
    // 把 b 改成旧版本收完这一轮的样子。
    b.direct(|t, col| {
        t.conn()
            .execute("DELETE FROM lookup_ix WHERE col = ?1", [col])
            .unwrap();
        t.set_derive_cfg(col, RULES_KEY, Some("10"))?;
        Ok(())
    });
    assert!(read_all(&b, P, 100).is_empty());
    let v = g4(b.h, "cache_config_set", T1 + 200, json!({"caches": cfg()}));
    assert!(v.get("settled").is_none(), "就地升级、不整层重建：{v}");
    assert_eq!(read_all(&b, P, 100), want);
    // 再开一次：已是当前口径，什么都不做。
    let v = g4(b.h, "cache_config_set", T1 + 201, json!({"caches": cfg()}));
    assert_eq!(v["changed"], json!(false), "{v}");
    b.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
    assert_eq!(read_all(&b, P, 100), want);
    drop(a);
}

/// 新语句走索引：时间窗按主键、词键按 `lookup_word`、幂等按 `lookup_id`、就地升级按 `ops` 主键区间。
#[test]
fn lookup_statements_use_an_index() {
    let conn = open_in_memory().unwrap();
    let mut stmts: Vec<&str> = super::lookups::STATEMENTS.to_vec();
    stmts.push(LOOKUP_OPS_SQL);
    for q in stmts {
        let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {q}")).unwrap();
        let mut rows = stmt.raw_query();
        let mut plan = Vec::new();
        while let Some(r) = rows.next().unwrap() {
            plan.push(r.get::<_, String>(3).unwrap());
        }
        assert!(
            plan.iter()
                .all(|s| (!s.starts_with("SCAN ") || s.contains("CONSTANT"))
                    && !s.ends_with("(col=?)")),
            "{q}\n{plan:?}"
        );
    }
}

#[test]
fn lookup_purge_validates_scope_and_scrubs_records_including_candidates() {
    let mut d = Dev::new("lk-purge-v2");
    g4(d.h, "identity", T1, json!({"profile":P2}));
    g4(
        d.h,
        "cache_config_set",
        T1,
        json!({"profile":P2,"caches":cfg()}),
    );
    let mut candidate = event(2, 2000, "別", "べつ", "video");
    candidate["candidates"] = json!([{"headword":"secret-lk-term","reading":"よみ"}]);
    record(&d, &event(1, 1000, "secret-lk-term", "よみ", "reader"));
    record(&d, &candidate);
    record(&d, &event(3, 3000, "犬", "いぬ", "reader"));
    record(&d, &event(4, 4000, "猫", "ねこ", "reader"));
    record_as(&d, P2, &event(7, 3000, "猫", "ねこ", "reader"));
    for bad in [
        json!({"kind":"lookup"}),
        json!({"kind":"lookup","scope":"window","from":0}),
        json!({"kind":"lookup","scope":"word","headword":""}),
    ] {
        let req = super::dispatch_tests::g4req("purge", T1 + 10, bad);
        assert!(raw(d.h, &req, &[]).is_err());
    }
    assert_eq!(read_all(&d, P, 9).len(), 4);
    let v = g4(
        d.h,
        "purge",
        T1 + 20,
        json!({"kind":"lookup","scope":"word","headword":"secret-lk-term"}),
    );
    assert_eq!(v["clearedLookups"], 2);
    assert_eq!(read_all(&d, P, 9).len(), 2);
    let v = g4(
        d.h,
        "purge",
        T1 + 21,
        json!({"kind":"lookup","scope":"window","from":3000,"to":4000}),
    );
    assert_eq!(v["clearedLookups"], 1);
    assert_eq!(read_all(&d, P, 9)[0]["headword"], "猫");
    let all = json!({"kind":"lookup","scope":"all"});
    assert_eq!(g4(d.h, "purge", T1 + 22, all.clone())["clearedLookups"], 1);
    assert_eq!(g4(d.h, "purge", T1 + 23, all)["clearedLookups"], 0);
    assert!(read_all(&d, P, 9).is_empty());
    assert_eq!(read_all(&d, P2, 9).len(), 1);
    d.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
}

#[test]
fn lookup_purge_linked_card_propagates_and_keeps_unlinked_events() {
    let mut a = Dev::new("lk-card-a");
    let mut b = Dev::new("lk-card-b");
    let mut linked = event(1, 1000, "秘密", "ひみつ", "reader");
    linked["cardId"] = json!(CARD);
    record(&a, &linked);
    let other = event(2, 1001, "秘密", "ひみつ", "reader");
    record(&a, &other);
    let mut loc = Loc::new();
    sync_all(&[&a, &b], &mut loc, T1 + 10, Opts::default());
    g4(
        b.h,
        "purge",
        T1 + 11,
        json!({"kind":"card","entities":[CARD]}),
    );
    assert_eq!(read_all(&b, P, 9), vec![other.clone()]);
    sync_all(&[&a, &b], &mut loc, T1 + 20, Opts::default());
    // A 是非空库，初次见到 B 会先扣住它的清除，受信之后才按已收的操作执行。
    assert_eq!(read_all(&a, P, 9).len(), 2);
    g4(
        a.h,
        "trust",
        T1 + 21,
        json!({"device":b.device(),"trust":true}),
    );
    sync_all(&[&a, &b], &mut loc, T1 + 30, Opts::default());
    assert_eq!(read_all(&a, P, 9), vec![other]);
    assert_eq!(a.derived(), b.derived());
}

#[test]
fn lookup_purge_note_clears_its_cards_before_cache_removal() {
    use super::tests::{N1, card, note};
    use crate::store::sync2::tests::edit;
    let mut d = Dev::new("lk-note");
    let item = |e: Value| json!({"e":e,"note":N1});
    let items = vec![
        item(
            json!({"t":"entity","x":{"id":"NT","p":P,"k":"notetype","d":{"createdAt":1,"ntKind":"standard"}}}),
        ),
        item(edit(
            "notetype",
            "NT",
            "fieldDef/fa",
            json!({"name":"Expression","ord":0}),
        )),
        item(edit(
            "notetype",
            "NT",
            "tmplDef/t1",
            json!({"name":"A","ord":0,"front":"{{Expression}}"}),
        )),
        item(note(N1, "NT", 10)),
        item(edit("note", N1, "f/fa", json!("犬"))),
    ];
    super::sync_tests::cmd(
        d.h,
        "apply",
        T1,
        json!({}),
        &[Value::Array(items).to_string().into_bytes()],
    );
    let mut linked = event(1, 1000, "linked", "x", "reader");
    linked["cardId"] = json!(card(N1, "t1"));
    record(&d, &linked);
    let mut unaffected = event(2, 1010, "linked", "x", "reader");
    unaffected["cardId"] = json!(CARD);
    record(&d, &unaffected);
    g4(
        d.h,
        "purge",
        T1 + 10,
        json!({"kind":"note","entities":[N1]}),
    );
    assert_eq!(read_all(&d, P, 9), vec![unaffected]);
    d.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
}

/// 按词清除一律按折叠后的词键比（BUG-6306）：写法与记录不逐字相同也要清掉，不相干的不动。
#[test]
fn lookup_purge_by_word_uses_folded_word_key() {
    let mut d = Dev::new("lk-purge-fold");
    record(&d, &event(1, 1_000, "食べる", "たべる", "reader"));
    record(&d, &event(2, 2_000, "タベル", "たべる", "reader"));
    record(&d, &event(3, 3_000, "ＡＢＣ", "えーびーしー", "reader"));
    let mut cand_event = event(4, 4_000, "別語", "べつご", "video");
    cand_event["candidates"] = json!([{"headword": "走る", "reading": "はしる"}]);
    record(&d, &cand_event);
    let kept = event(5, 5_000, "犬", "いぬ", "reader");
    record(&d, &kept);

    let purge = |n: i64, headword: &str| {
        super::dispatch_tests::g4req(
            "purge",
            T1 + n,
            json!({"kind": "lookup", "scope": "word", "headword": headword}),
        )
    };
    for blank in ["", "   ", "\u{3000} \t"] {
        assert!(raw(d.h, &purge(10, blank), &[]).is_err(), "{blank:?}");
    }
    assert_eq!(read_all(&d, P, 10).len(), 5);
    for (n, headword, left) in [
        (20, "食べる ", 4),
        // 平假名输入命中片假名词头；汉字写法不同的「食べる」是别的词头，不在此列。
        (21, "たべる", 3),
        (22, "abc", 2),
        // 命中的是未选候选。
        (23, "\u{3000}走る\u{3000}", 1),
    ] {
        let v = g4(
            d.h,
            "purge",
            T1 + n,
            json!({"kind": "lookup", "scope": "word", "headword": headword}),
        );
        assert_eq!(v["clearedLookups"], 1, "{headword:?}");
        assert_eq!(read_all(&d, P, 10).len(), left, "{headword:?}");
    }
    assert_eq!(read_all(&d, P, 10), vec![kept]);
    d.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
}

/// 按词清除在大库上的耗时（折叠没有索引，要过一遍全部查词）。默认不跑：
/// `cargo test --profile quick --lib lookup_purge_by_word_scale -- --ignored --nocapture`
#[test]
#[ignore]
fn lookup_purge_by_word_scale() {
    const ROWS: i64 = 500_000;
    let mut d = Dev::new("lk-purge-scale");
    record(&d, &event(1, 1, "犬", "いぬ", "reader"));
    d.direct(|t, col| {
        // 只量扫描：投影行直接灌，不经真相。三分之一的行带 4 个候选。
        t.conn()
            .execute(
                "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?2) \
                 INSERT INTO lookup_ix (col, at, k, id, hw, rd, ksrc, src, dwell, card, cands) \
                 SELECT ?1, i+1, (SELECT MAX(k) FROM lookup_ix)+i, 'e'||i, '単語'||(i%20000), 'たんご', 'jmdict', 'reader', 900, NULL, \
                   CASE WHEN i%3=0 THEN '[[\"候補一\",\"こうほ\"],[\"候補二\",\"こうほ\"],\
                   [\"候補三\",\"こうほ\"],[\"候補四\",\"こうほ\"]]' END FROM n",
                rusqlite::params![col, ROWS],
            )
            .map_err(|e| e.to_string())?;
        let old = std::time::Instant::now();
        let n: i64 = t
            .conn()
            .query_row(
                "SELECT COUNT(*) FROM lookup_ix WHERE col=?1 AND (hw=?2 OR EXISTS \
                 (SELECT 1 FROM json_each(cands) WHERE json_extract(value,'$[0]')=?2))",
                rusqlite::params![col, "ナイ"],
                |r| r.get(0),
            )
            .map_err(|e| e.to_string())?;
        eprintln!("exact match in SQL (before): {n} hits, {:?}", old.elapsed());
        Ok(())
    });
    // 重开库后的第一条写另有一次性开销，先用一条命不中的按时段清除把它付掉、再单独量一次作底。
    for (what, q) in [
        (
            "first write after open",
            json!({"scope": "window", "from": -9, "to": -8}),
        ),
        (
            "empty purge",
            json!({"scope": "window", "from": -9, "to": -8}),
        ),
        (
            "folded word purge",
            json!({"scope": "word", "headword": "ナイ"}),
        ),
    ] {
        let mut q = q;
        q["kind"] = json!("lookup");
        let start = std::time::Instant::now();
        let v = g4(d.h, "purge", T1 + 30, q);
        eprintln!("{what} over {ROWS} rows: {:?}", start.elapsed());
        assert_eq!(v["clearedLookups"], 0);
    }
}

/// 原句只在本机：默认读不带、同步不带走、重建派生层不丢；清除这条查词（本机或别的设备发起）时一起没，字节也不留。
#[test]
fn lookup_context_stays_on_this_device_and_dies_with_the_lookup() {
    let mut a = Dev::new("lk-ctx-a");
    let b = Dev::new("lk-ctx-b");
    let context = json!({"sentence": "secret-lk-sentence 鯨を見た", "offset": 19, "shownMs": 2400});
    let with = |n: u32, w: &str| {
        let mut e = event(n, 1_000 * i64::from(n), w, "よみ", "reader");
        e["context"] = context.clone();
        e
    };
    for (n, w) in [(1, "鯨"), (2, "見る"), (3, "犬")] {
        assert_eq!(record(&a, &with(n, w))["recorded"], json!(true));
    }
    let mut bad = with(9, "猫");
    bad["context"]["sentence"] = json!("");
    let req = super::dispatch_tests::g4req("lookup_record", T1, json!({"event": bad}));
    assert!(raw(a.h, &req, &[]).is_err());

    let contexts = |d: &Dev| -> Vec<Value> {
        events(&read(d, json!({"context": true})))
            .iter()
            .map(|e| e["context"].clone())
            .collect()
    };
    assert_eq!(contexts(&a), vec![context.clone(); 3]);
    assert!(
        read_all(&a, P, 9)
            .iter()
            .all(|e| e.get("context").is_none())
    );
    a.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
    assert_eq!(contexts(&a), vec![context.clone(); 3]);

    let mut loc = Loc::new();
    sync_all(&[&a, &b], &mut loc, T1 + 10, Opts::default());
    assert_eq!(contexts(&b), vec![Value::Null; 3]);

    let word = |w: &str| json!({"kind": "lookup", "scope": "word", "headword": w});
    g4(a.h, "purge", T1 + 20, word("鯨"));
    assert_eq!(contexts(&a), vec![context.clone(); 2]);
    // 别的设备发起的清除同步过来，本机的原句也删。
    let trust = json!({"device": b.device(), "trust": true});
    g4(a.h, "trust", T1 + 21, trust);
    g4(b.h, "purge", T1 + 21, word("見る"));
    sync_all(&[&b, &a], &mut loc, T1 + 22, Opts::default());
    assert_eq!(contexts(&a), vec![context.clone(); 1]);
    a.direct(|t, col| {
        let left: i64 = t
            .conn()
            .query_row(
                "SELECT COUNT(*) FROM lookup_ctx WHERE col = ?1",
                [col],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(left, 1);
        Ok(())
    });
}
