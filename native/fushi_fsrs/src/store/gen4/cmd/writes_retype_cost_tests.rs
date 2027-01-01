//! `change` 换类型段（`writes_retype.rs`）的结构性成本守卫（BUG-5941）：一块里每条笔记的修改行只按类拼一次（读现值、
//! 判「写过没有」、`chg` 判「没变」共用 [ApplyOpts::known] 那一份），同一个实体逐键判「没变」只解析一遍
//! （`registers::EntityJudge`），拼行时跨行的「见没见过」按写入者解一次设备 ID、不按行对解。量的是计数（拼行次数、
//! 解析的修改行条数、解写入者的次数），不是耗时：这些数随笔记数线性、随字段数线性，回到逐项重读 / 重解析就超界。
//!
//! 另有一个默认不跑的耗时基准（[retype_bench]）：
//!
//! ```text
//! RETYPE_BENCH_NOTES=2000 cargo test --profile quick --lib retype_bench -- --ignored --nocapture
//! ```
//!
//! 合成库与 Dart 侧探针同形：每条笔记 23 个字段、约 37 KB 字段正文（一个约 20 KB 的释义 HTML、三个例句块），两个
//! 模板；全部笔记换到另一个 23 字段的类型，字段错位映射（每个目标字段都要写）。
//!
//! [ApplyOpts::known]: super::writes::ApplyOpts

use std::time::Instant;

use serde_json::{Map, Value, json};

use super::dispatch_tests::{T1, call, g4req, migrated_prepared};
use crate::store::gen4::derive::cost;
use crate::store::sync2::tests::{P, edit};

/// 源 / 目标笔记类型与它们的字段、模板：UUIDv7 形（随机 ID），同宿主建的自定义类型。卡 ID 由笔记 + 模板派生，
/// 别名证明（`alias.rs` `alias_probe`）要能从笔记类型的模板验上新卡，所以这些都不能是文本 ID。
const SRC: &str = "0193a1b2-0000-7000-8000-00000000a001";
const DST: &str = "0193a1b2-0000-7000-8000-00000000a002";

fn src_field(k: usize) -> String {
    format!("0193a1b2-0000-7000-8000-0000000b{k:04x}")
}

fn dst_field(k: usize) -> String {
    format!("0193a1b2-0000-7000-8000-0000000c{k:04x}")
}

fn src_tmpl(t: usize) -> String {
    format!("0193a1b2-0000-7000-8000-0000000d{t:04x}")
}

fn dst_tmpl(t: usize) -> String {
    format!("0193a1b2-0000-7000-8000-0000000e{t:04x}")
}

fn nid(i: usize) -> String {
    format!("0193a1b2-0000-7000-8000-{:012x}", 0x10_0000 + i)
}

fn ent(kind: &str, id: &str, d: Value) -> Value {
    json!({"e": {"t": "entity", "x": {"id": id, "p": P, "k": kind, "d": d}}, "note": null})
}

fn ed(kind: &str, id: &str, key: &str, v: Value) -> Value {
    json!({"e": edit(kind, id, key, v), "note": null})
}

/// 迁移出的新代库里建两个 [fields] 字段、两个模板的笔记类型，灌 [notes] 条源类型笔记（字段值 [value]），返回库。
fn library(
    notes: usize,
    fields: usize,
    value: &dyn Fn(usize, usize) -> String,
) -> super::dispatch_tests::Migrated {
    let m = migrated_prepared(false, &|_| {});
    let mut setup = vec![
        ent(
            "notetype",
            SRC,
            json!({"createdAt": 1, "ntKind": "standard"}),
        ),
        ent(
            "notetype",
            DST,
            json!({"createdAt": 2, "ntKind": "standard"}),
        ),
    ];
    for k in 0..fields {
        let def = |name: String| json!({"name": name, "ord": k});
        setup.push(ed(
            "notetype",
            SRC,
            &format!("fieldDef/{}", src_field(k)),
            def(format!("S{k}")),
        ));
        setup.push(ed(
            "notetype",
            DST,
            &format!("fieldDef/{}", dst_field(k)),
            def(format!("D{k}")),
        ));
    }
    for t in 0..2 {
        let def = |name: String, front: &str| json!({"name": name, "ord": t, "front": front});
        setup.push(ed(
            "notetype",
            SRC,
            &format!("tmplDef/{}", src_tmpl(t)),
            def(format!("A{t}"), "{{S0}}"),
        ));
        setup.push(ed(
            "notetype",
            DST,
            &format!("tmplDef/{}", dst_tmpl(t)),
            def(format!("B{t}"), "{{D0}}"),
        ));
    }
    call(m.h, &g4req("apply", T1, json!({})), Some(&setup)).unwrap();
    for c in (0..notes).collect::<Vec<_>>().chunks(250) {
        let mut items = Vec::new();
        for &i in c {
            let id = nid(i);
            items.push(ent(
                "note",
                &id,
                json!({"createdAt": 100 + i as i64, "guid": id, "noteTypeId": SRC}),
            ));
            for k in 0..fields {
                items.push(ed(
                    "note",
                    &id,
                    &format!("f/{}", src_field(k)),
                    json!(value(k, i)),
                ));
            }
        }
        call(m.h, &g4req("apply", T1 + 1, json!({})), Some(&items)).unwrap();
    }
    m
}

/// 全部笔记换到目标类型（目标字段 k ← 源字段 k + 1，每个目标字段都要写；模板一一对应，旧卡的历史交给新卡）。
fn retype_req(notes: usize, fields: usize) -> Value {
    let field_map: Map<String, Value> = (0..fields)
        .map(|k| (dst_field(k), json!(src_field((k + 1) % fields))))
        .collect();
    g4req(
        "change",
        T1 + 10,
        json!({
            "checkpoint": {"name": "dst", "reason": "note_type"},
            "ts": "wall",
            "retype": {
                "notes": (0..notes).map(nid).collect::<Vec<_>>(),
                "from": {"id": SRC, "cloze": false, "templates": [src_tmpl(0), src_tmpl(1)]},
                "to": {"id": DST, "cloze": false, "templates": [dst_tmpl(0), dst_tmpl(1)],
                       "fields": (0..fields).map(dst_field).collect::<Vec<_>>()},
                "fieldMap": field_map,
                "templateMap": {dst_tmpl(0): src_tmpl(0), dst_tmpl(1): src_tmpl(1)},
                "fill": {},
            },
        }),
    )
}

/// 一次换类型的计数：(拼行次数, 其中笔记的, 解写入者的次数, 解析的修改行条数)。
fn counted(m: &super::dispatch_tests::Migrated, req: &Value) -> (Value, [u64; 4]) {
    let read = || {
        [
            cost::get(&cost::LINE_BUILDS),
            cost::get(&cost::NOTE_LINE_BUILDS),
            cost::get(&cost::WRITER_PARSES),
            crate::registers::PARSED_LINES.with(std::cell::Cell::get),
        ]
    };
    let before = read();
    let (v, _) = call(m.h, req, Some(&[])).unwrap_or_else(|e| panic!("{e:?}"));
    let after = read();
    (v, std::array::from_fn(|i| after[i] - before[i]))
}

/// 205 条笔记（跨内核一块 200 条的边界）、每条 16 个字段：
/// - 每条笔记的修改行只按类拼两次：换类型读现值一次（判「写过没有」与 `chg` 判「没变」用同一份）、收尾刷新缓存
///   行一次。逐项再读一遍（BUG-5941 之前 `drop_noops` 的做法）是三次。
/// - 解析的修改行条数每条笔记不超过 6 × (字段数 + 1)：读现值（16 行）、`chg` 判「没变」（16 行，一个实体解析一次）、
///   刷新缓存（换完 33 行）、卡片若干。逐键各解析一遍整个实体（之前的做法）每条笔记是 17 × 16 行，超界。
/// - 解写入者设备 ID 的次数不超过拼行次数的两倍（这里全是本机一个写入者）：按行对解（之前）是每次拼行几百次。
/// - 落库时别名闸问「这个实体出现过没有」的索引查询每条笔记不超过两次（BUG-5942：答「是」的记住，同一条笔记的下一个
///   字段不再查；之前每条修改各查一次，每条笔记 16 次）。
#[test]
fn retype_reads_each_note_once_and_parses_linearly() {
    const NOTES: usize = 205;
    const FIELDS: usize = 16;
    let m = library(NOTES, FIELDS, &|k, i| format!("v{k}-{i}"));
    let q0 = cost::get(&cost::OBSERVED_QUERIES);
    let (v, [builds, note_builds, writer_parses, parsed]) = counted(&m, &retype_req(NOTES, FIELDS));
    let observed_queries = cost::get(&cost::OBSERVED_QUERIES) - q0;
    assert_eq!(v["retyped"], json!(NOTES), "{v}");
    let notes = NOTES as u64;
    assert!(
        observed_queries <= 2 * notes,
        "alias gate entity lookups {observed_queries} > 2 per note ({notes} notes)"
    );
    assert!(
        note_builds <= 2 * notes,
        "note line builds {note_builds} > 2 per note ({notes} notes)"
    );
    let bound = notes * 6 * (FIELDS as u64 + 1);
    assert!(parsed <= bound, "parsed lines {parsed} > {bound}");
    assert!(
        writer_parses <= 2 * builds,
        "writer id parses {writer_parses} > 2 per line build ({builds} builds)"
    );
}

/// 全选改标签（`apply`，每条笔记一项整列表 `tags`，带撤销要的 `editRows`）：回包补的那一行合成 `tags` 不为只写了
/// 标签的笔记按类拼整条笔记的修改行（`writes.rs` `attach_rows`）——每条笔记只在收尾刷新缓存行时拼一次。之前补行时
/// 每条笔记再拼一次全部字段（还把每一行解析一遍才找到 `tags` 那行）。
#[test]
fn tag_edit_rows_do_not_rebuild_note_lines() {
    const NOTES: usize = 60;
    const FIELDS: usize = 8;
    let m = library(NOTES, FIELDS, &|k, i| format!("v{k}-{i}"));
    let items: Vec<Value> = (0..NOTES)
        .map(|i| {
            let mut it = ed("note", &nid(i), "tags", json!(["vocab"]));
            it["chg"] = json!(true);
            it
        })
        .collect();
    let before = cost::get(&cost::NOTE_LINE_BUILDS);
    let (v, _) = call(
        m.h,
        &g4req("apply", T1 + 20, json!({"editRows": true})),
        Some(&items),
    )
    .unwrap_or_else(|e| panic!("{e:?}"));
    let note_builds = cost::get(&cost::NOTE_LINE_BUILDS) - before;
    let writes = v["tagWrites"].as_array().expect("tagWrites");
    assert_eq!(writes.len(), NOTES, "{v}");
    for w in writes {
        let row: Value = serde_json::from_str(w[4].as_str().expect("tags row")).unwrap();
        assert_eq!(row["f"], json!("tags"), "{w}");
        assert_eq!(row["v"], json!(["vocab"]), "{w}");
    }
    assert!(
        note_builds <= NOTES as u64,
        "note line builds {note_builds} > 1 per note ({NOTES} notes)"
    );
}

fn glossary(i: usize) -> String {
    let mut b = String::from("<div class=\"yomitan-glossary\"><ol>");
    for k in 0..120 {
        b.push_str(&format!(
            "<li data-dict=\"辞書{k}\"><span>見る・観る【みる】{i} 目で物の存在・形・様子などをとらえる。</span></li>"
        ));
    }
    b.push_str("</ol></div>");
    b
}

/// 基准的字段正文（Dart 探针同形，每条笔记约 37 KB）。
fn big_value(k: usize, i: usize) -> String {
    match k {
        0 => format!("見る{i}"),
        1 => "みる".into(),
        2 => glossary(i),
        3..=5 => format!("<span>{}{i}</span>", "例文：毎日テレビを見る。".repeat(40)),
        _ => format!("v{k}-{i}"),
    }
}

fn ms(t: Instant) -> f64 {
    t.elapsed().as_secs_f64() * 1000.0
}

/// 耗时基准（见文件头）：灌库与换类型各自的耗时，与换类型的计数。
#[test]
#[ignore = "benchmark: run with --ignored --nocapture"]
fn retype_bench() {
    const FIELDS: usize = 23;
    let n: usize = std::env::var("RETYPE_BENCH_NOTES")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(2000);
    let t = Instant::now();
    let m = library(n, FIELDS, &big_value);
    eprintln!("[retype_bench] seeded {n} notes in {:.0} ms", ms(t));
    let t = Instant::now();
    let (v, c) = counted(&m, &retype_req(n, FIELDS));
    eprintln!(
        "[retype_bench] change.retype {n} notes in {:.0} ms: retyped={} builds={} noteBuilds={} writerParses={} parsedLines={}",
        ms(t),
        v["retyped"],
        c[0],
        c[1],
        c[2],
        c[3]
    );
    assert_eq!(v["retyped"], json!(n));
}

/// 同一份库上全选改标签（浏览页「改标签」→ `editFieldsUndoable` → `apply`：每条笔记一项整列表 `tags`，`chg`，带撤销要的
/// `editRows`）：同一套写入机制（`chg` 判定、落库、收尾刷新缓存、回包补修改行）的耗时与计数。
#[test]
#[ignore = "benchmark: run with --ignored --nocapture"]
fn tag_edit_bench() {
    const FIELDS: usize = 23;
    let n: usize = std::env::var("RETYPE_BENCH_NOTES")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(2000);
    let m = library(n, FIELDS, &big_value);
    let items: Vec<Value> = (0..n)
        .map(|i| {
            let mut it = ed("note", &nid(i), "tags", json!(["vocab", "n5"]));
            it["chg"] = json!(true);
            it
        })
        .collect();
    let req = g4req("apply", T1 + 20, json!({"editRows": true}));
    let read = || {
        [
            cost::get(&cost::LINE_BUILDS),
            cost::get(&cost::NOTE_LINE_BUILDS),
            crate::registers::PARSED_LINES.with(std::cell::Cell::get),
        ]
    };
    let before = read();
    let t = Instant::now();
    let (v, _) = call(m.h, &req, Some(&items)).unwrap_or_else(|e| panic!("{e:?}"));
    let after = read();
    eprintln!(
        "[tag_edit_bench] apply tags on {n} notes in {:.0} ms: tagWrites={} builds={} noteBuilds={} parsedLines={}",
        ms(t),
        v["tagWrites"].as_array().map_or(0, Vec::len),
        after[0] - before[0],
        after[1] - before[1],
        after[2] - before[2]
    );
}

/// 一块彻底清除只收尾固定几次，与这一块有几条笔记无关（BUG-7077）：清除让别名的证据变少，每次收尾都要整表重算别名，
/// 边认边写就是每条笔记各付一次全库的代价，库越大越慢。
#[test]
fn purging_many_notes_settles_as_often_as_purging_few() {
    let m = library(60, 2, &|k, i| format!("v{k}-{i}"));
    let settles = |at: i64, notes: std::ops::Range<usize>| {
        let before = cost::get(&cost::DERIVED_SETTLES);
        let ids: Vec<String> = notes.map(nid).collect();
        let req = g4req("purge", T1 + at, json!({"kind": "note", "entities": ids}));
        call(m.h, &req, Some(&[])).unwrap_or_else(|e| panic!("{e:?}"));
        cost::get(&cost::DERIVED_SETTLES) - before
    };
    let few = settles(30, 0..2);
    let many = settles(31, 2..50);
    assert!(few > 0);
    assert_eq!(many, few, "derived settles grow with the notes purged");
}

/// 耗时基准：库里 `PURGE_BENCH_NOTES` 条笔记，彻底清除其中 200 条（宿主的一块，srs_purge.dart `kSrsPurgeChunk`）。
#[test]
#[ignore = "benchmark: run with --ignored --nocapture"]
fn purge_bench() {
    const FIELDS: usize = 10;
    let n: usize = std::env::var("PURGE_BENCH_NOTES")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(2000);
    let t = Instant::now();
    let m = library(n, FIELDS, &|k, i| {
        if k == 2 {
            glossary(i)
        } else {
            format!("v{k}-{i}")
        }
    });
    eprintln!("[purge_bench] seeded {n} notes in {:.0} ms", ms(t));
    for c in 0..2 {
        let ids: Vec<String> = (c * 200..(c + 1) * 200).map(nid).collect();
        let t = Instant::now();
        let req = g4req(
            "purge",
            T1 + 30 + c as i64,
            json!({"kind": "note", "entities": ids}),
        );
        call(m.h, &req, Some(&[])).unwrap_or_else(|e| panic!("{e:?}"));
        eprintln!("[purge_bench] purge 200 of {n}: {:.0} ms", ms(t));
    }
}
