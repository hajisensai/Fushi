//! 独立复习库并进共享复习库（`collection_merge.rs`，组合阶段 5）经 C ABI 的测试：同一个库里 A（被并入的独立库）、
//! B（共享库）各自导入同一份内容（同 guid 的笔记、同一张卡），各自改字段、各自复习。
//!
//! - 预览：共有笔记数、只在 A 的笔记数、冲突（字段内容不同 / 笔记类型不同），两边的值与名字；
//! - 默认保留共享库：并集里 A 的值较新也写回 B 的值；选了 A 的写回 A 的值（B 的较新也一样）；笔记类型冲突写回选定的类型；
//! - 复习日志两边全部保留，只在 A 的笔记进了 B，A 的集合没了、B 的日志里一条 from = A 的集合的 `Join`；
//! - 墓碑：并入后 `collection_merges` 列出、`collection_merge_done` 删掉；
//! - 拒绝：坏的选择值、选了两边都没有的笔记——整笔回滚，A 的集合原样；A 在本机没有集合 = `merged: false`；
//! - 新语句的执行计划。

use serde_json::{Value, json};

use crate::gen4_ids::rules;
use crate::store::ffi::{SrsCoreHandle, ffsrs_store_close};
use crate::store::gen4::cmd::dispatch_tests::{T1, call, g4req, open};
use crate::store::gen4::derive::{Index, Ref};
use crate::store::gen4::files::OpenMode;
use crate::store::gen4::kernel::G4Core;
use crate::store::sync2::config::default_deck_id;
use crate::store::sync2::tests::tempdir;
use crate::sync2::id::Key;
use crate::sync2::op::EntKind;

/// 共享库（`into`）。
const B: &str = "0193a1b2-0000-7000-8000-00000000b0b0";
/// 被并入的独立库（`from`）。
const A: &str = "0193a1b2-0000-7000-8000-00000000a0a0";

const NT_NUM: i64 = 7001;
const NT2_NUM: i64 = 7002;
const GUID: &str = "shared-guid";
const A_ONLY_GUID: &str = "a-only-guid";

struct Ids {
    nt: String,
    field: String,
    tmpl: String,
    nt2: String,
    field2: String,
    note: String,
    card: String,
    a_only: String,
}

fn ids() -> Ids {
    let nt = rules::note_type(rules::CANONICAL, NT_NUM);
    let nt2 = rules::note_type(rules::CANONICAL, NT2_NUM);
    let tmpl = rules::template(&nt, 1);
    let note = rules::note(rules::CANONICAL, GUID);
    Ids {
        field: rules::field(&nt, 1).text(),
        field2: rules::field(&nt2, 1).text(),
        tmpl: tmpl.text(),
        card: rules::card(&note, &tmpl, 0).text(),
        note: note.text(),
        a_only: rules::note(rules::CANONICAL, A_ONLY_GUID).text(),
        nt: nt.text(),
        nt2: nt2.text(),
    }
}

fn try_run(
    h: *mut SrsCoreHandle,
    profile: &str,
    op: &str,
    now: i64,
    extra: Value,
    items: &[Value],
) -> Result<Value, String> {
    let mut r = g4req(op, now, extra);
    r["profile"] = json!(profile);
    let items = (!items.is_empty()).then_some(items);
    call(h, &r, items)
        .map(|(v, _)| v)
        .map_err(|(rc, e)| format!("{rc} {e}"))
}

fn run(
    h: *mut SrsCoreHandle,
    profile: &str,
    op: &str,
    now: i64,
    extra: Value,
    items: &[Value],
) -> Value {
    try_run(h, profile, op, now, extra, items).unwrap_or_else(|e| panic!("{op}: {e}"))
}

fn ready(h: *mut SrsCoreHandle, profile: &str) {
    run(h, profile, "identity", T1, json!({}), &[]);
    let caches = json!({"defaultDeck": default_deck_id(profile)});
    run(
        h,
        profile,
        "cache_config_set",
        T1,
        json!({"caches": caches}),
        &[],
    );
}

fn entity(profile: &str, kind: &str, id: &str, d: Value) -> Value {
    json!({"e": {"t": "entity", "x": {"id": id, "p": profile, "k": kind, "d": d}}})
}

fn edit(profile: &str, kind: &str, id: &str, key: &str, v: Value) -> Value {
    let note = if kind == "note" {
        json!(id)
    } else {
        Value::Null
    };
    json!({"e": {"t": "edit", "x": {"id": "ignored", "p": profile, "k": kind, "e": id, "f": key, "w": "dart", "s": 1, "ctx": {"vv": {}}, "v": v, "hlc": "0:0:dart", "ts": "anchored"}}, "note": note})
}

fn note_type(profile: &str, id: &str, num: i64, field: &str, tmpl: Option<&str>) -> Vec<Value> {
    let mut out = vec![
        entity(
            profile,
            "notetype",
            id,
            json!({"ankiNum": num, "ntKind": "standard", "createdAt": 1}),
        ),
        edit(
            profile,
            "notetype",
            id,
            "name",
            json!(format!("类型 {num}")),
        ),
        edit(
            profile,
            "notetype",
            id,
            &format!("fieldDef/{field}"),
            json!({"name": format!("Expression {num}"), "ord": 0}),
        ),
    ];
    if let Some(t) = tmpl {
        out.push(edit(
            profile,
            "notetype",
            id,
            &format!("tmplDef/{t}"),
            json!({"name": "Card 1", "ord": 0, "front": format!("{{{{fld:{field}}}}}"), "back": ""}),
        ));
    }
    out
}

/// [profile] 导入同一份内容：笔记类型 + 共有笔记（字段值 [value]）。
fn content(profile: &str, i: &Ids, value: &str) -> Vec<Value> {
    let mut out = note_type(profile, &i.nt, NT_NUM, &i.field, Some(&i.tmpl));
    out.push(entity(
        profile,
        "note",
        &i.note,
        json!({"guid": GUID, "noteTypeId": i.nt, "createdAt": 5}),
    ));
    out.push(edit(
        profile,
        "note",
        &i.note,
        &format!("f/{}", i.field),
        json!(value),
    ));
    out
}

fn review(profile: &str, id: &str, card: &str, note: &str, at: i64) -> Value {
    json!({"e": {"t": "log", "x": {
        "id": id, "p": profile, "card": card, "kind": "review", "rating": 3, "hlc": format!("{at}:0:dart"), "at": at,
        "ts": "anchored", "origin": "fushi", "rtype": "learn", "utcOff": 0, "rollover": 4, "fv": 1,
        "res": {"queue": "new", "ivl": 0, "step": 0, "reps": 0, "lapses": 0, "scheduler": "fushi"}
    }}, "note": note})
}

/// 同一个库里的 B（共享库）与 A（独立库），各自导入同一份内容、各自复习一次同一张卡；A 还有一条只在它那里的笔记。
/// [b_value] / [a_value] 是两边的字段值，[a_later]：A 的改动比 B 的晚（否则 B 的晚）。
struct Lib {
    dir: tempdir::Dir,
    h: *mut SrsCoreHandle,
    i: Ids,
}

fn lib(tag: &str, a_later: bool) -> Lib {
    let dir = tempdir::new(tag);
    let h = open(&dir.0, 0).unwrap();
    ready(h, B);
    ready(h, A);
    let i = ids();
    let (tb, ta) = if a_later {
        (T1, T1 + 60_000)
    } else {
        (T1 + 60_000, T1)
    };
    let v = run(h, B, "apply", tb, json!({}), &content(B, &i, "鳥"));
    assert_eq!(v["foreign"], json!([]), "{v}");
    let mut a = content(A, &i, "鯨");
    a.push(entity(
        A,
        "note",
        &i.a_only,
        json!({"guid": A_ONLY_GUID, "noteTypeId": i.nt, "createdAt": 6}),
    ));
    a.push(edit(
        A,
        "note",
        &i.a_only,
        &format!("f/{}", i.field),
        json!("猫"),
    ));
    let v = run(h, A, "apply", ta, json!({}), &a);
    assert_eq!(v["foreign"], json!([]), "{v}");
    run(
        h,
        B,
        "apply",
        tb + 1,
        json!({}),
        &[review(
            B,
            "0193a1b2-0000-7000-8000-0000000001b1",
            &i.card,
            &i.note,
            tb,
        )],
    );
    run(
        h,
        A,
        "apply",
        ta + 1,
        json!({}),
        &[review(
            A,
            "0193a1b2-0000-7000-8000-0000000001a1",
            &i.card,
            &i.note,
            ta,
        )],
    );
    Lib { dir, h, i }
}

fn merge_req(resolutions: Value) -> Value {
    json!({"from": A, "into": B, "resolutions": resolutions})
}

fn preview(l: &Lib) -> Value {
    run(
        l.h,
        B,
        "collection_merge_preview",
        T1,
        json!({"from": A, "into": B}),
        &[],
    )
}

fn merge(l: &Lib, resolutions: Value) -> Value {
    run(
        l.h,
        B,
        "collection_merge",
        T1 + 120_000,
        merge_req(resolutions),
        &[],
    )
}

/// 关掉句柄，按 B 的集合读笔记 [note] 的寄存器 [key]（类读，规范 JSON 文本）。
fn value_after(l: Lib, note: &str, key: &str) -> Option<String> {
    ffsrs_store_close(l.h);
    let c = G4Core::open(&l.dir.0, OpenMode::Primary).unwrap();
    let v = c
        .read(|t| {
            let col = t.binding_of(B)?.unwrap().col;
            Index::new(t, col).class_value(EntKind::Note, &Ref::of(&Key::of(note)), key)
        })
        .unwrap();
    c.close();
    drop(l.dir);
    v
}

fn reviews(h: *mut SrsCoreHandle, profile: &str) -> i64 {
    run(h, profile, "profile_footprint", T1, json!({}), &[])["reviews"]
        .as_i64()
        .unwrap()
}

/// 被并入的库重建过：保留着的旧库改挂到共享库名下（看得见、删得掉、换不回去），做到一半的重建丢掉，不留没有主人的集合。
#[test]
fn a_merge_takes_the_kept_libraries_of_the_merged_one_along() {
    let l = lib("cm-kept", true);
    let v = run(
        l.h,
        A,
        "collection_rebuild_begin",
        T1 + 70_000,
        json!({}),
        &[],
    );
    let sw = json!({"verified": v["digest"]});
    let s = run(l.h, A, "collection_rebuild_switch", T1 + 70_001, sw, &[]);
    assert_eq!(s["switched"], json!(true), "{s}");
    run(
        l.h,
        A,
        "collection_rebuild_begin",
        T1 + 70_002,
        json!({}),
        &[],
    );
    let m = merge(&l, json!({}));
    assert_eq!(m["merged"], json!(true), "{m}");
    let s = run(l.h, B, "collection_rebuild_state", T1, json!({}), &[]);
    assert_eq!(s["retained"][0]["collection"], v["source"], "{s}");
    assert_eq!(s["retained"][0]["revertable"], json!(false), "{s}");
    let one = json!({"collection": v["source"]});
    let e = try_run(l.h, B, "collection_rebuild_revert", T1 + 130_000, one, &[]);
    assert!(e.unwrap_err().contains("not kept"));
    let r = run(
        l.h,
        B,
        "collection_rebuild_discard",
        T1 + 130_001,
        json!({"collections": [v["source"]]}),
        &[],
    );
    assert_eq!(r["discarded"], json!([v["source"]]), "{r}");
    ffsrs_store_close(l.h);
    let c = G4Core::open(&l.dir.0, OpenMode::Primary).unwrap();
    let uids: Vec<String> = c
        .read(|t| {
            let mut s = t
                .conn()
                .prepare("SELECT profile_uid FROM collections")
                .unwrap();
            let r = s.query_map([], |r| r.get(0)).unwrap();
            Ok(r.map(Result::unwrap).collect())
        })
        .unwrap();
    c.close();
    assert_eq!(uids, vec![B.to_owned()]);
}

#[test]
fn preview_lists_the_notes_whose_content_differs() {
    let l = lib("cm-preview", true);
    let v = preview(&l);
    assert_eq!(v["bound"], json!(true), "{v}");
    assert_eq!(v["shared"], json!(1), "{v}");
    assert_eq!(v["added"], json!(1), "{v}");
    assert_eq!(v["from"]["reviews"], json!(1), "{v}");
    let cs = v["conflicts"].as_array().unwrap();
    assert_eq!(cs.len(), 1, "{v}");
    let c = &cs[0];
    assert_eq!(c["note"], json!(l.i.note));
    assert_eq!(c["guid"], json!(GUID));
    assert_eq!(c["typeDiffers"], json!(false));
    assert_eq!(c["deletedDiffers"], json!(false));
    assert_eq!(c["newer"], json!("from"), "{c}");
    assert_eq!(c["into"]["typeName"], json!(format!("类型 {NT_NUM}")));
    assert_eq!(
        c["fields"],
        json!([{"field": l.i.field, "name": format!("Expression {NT_NUM}"), "into": "鳥", "from": "鯨"}])
    );
    ffsrs_store_close(l.h);
}

#[test]
fn merging_keeps_the_shared_value_by_default_and_keeps_every_review() {
    let l = lib("cm-default", true);
    let info_a = run(l.h, A, "identity", T1, json!({}), &[]);
    assert_eq!((reviews(l.h, A), reviews(l.h, B)), (1, 1));
    let v = merge(&l, json!({}));
    assert_eq!(v["merged"], json!(true), "{v}");
    assert_eq!(v["outcome"], json!("joined"), "{v}");
    assert_eq!(v["conflicts"], json!(1), "{v}");
    assert_eq!(v["keptFrom"], json!(0), "{v}");
    // A 的值较新：并集里它胜，默认保留共享库要写回 B 的值。
    assert_eq!(v["rewritten"], json!(1), "{v}");
    assert_eq!(v["bindingChanged"]["profile"], json!(B), "{v}");
    assert_eq!(reviews(l.h, B), 2, "两边的复习日志都在");
    let fp = run(l.h, B, "profile_footprint", T1, json!({}), &[]);
    assert_eq!(fp["notes"], json!(2), "只在 A 的笔记进了 B：{fp}");
    let info = run(l.h, B, "collection_info", T1, json!({}), &[]);
    let joins = info["joins"].as_array().unwrap();
    assert_eq!(joins.len(), 1, "{info}");
    assert_eq!(joins[0]["from"], info_a["collection"], "{info}");
    assert_eq!(
        run(l.h, B, "profile_uids", T1, json!({}), &[])["uids"],
        json!([B]),
        "A 的集合没了"
    );
    // 墓碑：并入后列出，收尾删掉。
    let m = run(l.h, B, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["merges"].as_array().unwrap().len(), 1, "{m}");
    assert_eq!(m["merges"][0]["from"], json!(A), "{m}");
    assert_eq!(m["merges"][0]["into"], json!(B), "{m}");
    assert_eq!(m["merges"][0]["collection"], info_a["collection"], "{m}");
    let d = run(l.h, B, "collection_merge_done", T1, json!({"from": A}), &[]);
    assert_eq!(d["cleared"], json!(1), "{d}");
    let m = run(l.h, B, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["merges"], json!([]), "{m}");
    let field = format!("f/{}", l.i.field);
    let note = l.i.note.clone();
    assert_eq!(value_after(l, &note, &field).as_deref(), Some("\"鳥\""));
}

/// 内核并完、app 还没恢复继承（墓碑在）时，经被并入库的 uid 打开（`identity`）明确失败、不会悄悄给它另建一个空集合
/// （否则之后在上面制的卡收尾时成了看不见的孤儿）；收尾删了墓碑之后照常能建。
#[test]
fn an_unfinished_merge_refuses_to_recreate_the_merged_library() {
    let l = lib("cm-tombstone", false);
    let v = merge(&l, json!({}));
    assert_eq!(v["merged"], json!(true), "{v}");
    let e = try_run(l.h, A, "identity", T1 + 10, json!({}), &[]).unwrap_err();
    assert!(e.contains("was merged into") && e.contains(B), "{e}");
    assert_eq!(
        run(l.h, B, "profile_uids", T1, json!({}), &[])["uids"],
        json!([B]),
        "被拒的 identity 什么都没建"
    );
    run(l.h, B, "collection_merge_done", T1, json!({"from": A}), &[]);
    let info = run(l.h, A, "identity", T1 + 20, json!({}), &[]);
    assert!(info["collection"].is_string(), "{info}");
}

#[test]
fn choosing_the_merged_library_writes_its_value_back() {
    // B 的值较新：并集里 B 胜，选了 A 要写回 A 的值。
    let l = lib("cm-from", false);
    let note = l.i.note.clone();
    let v = merge(&l, json!({ note.clone(): "from" }));
    assert_eq!(v["keptFrom"], json!(1), "{v}");
    assert_eq!(v["rewritten"], json!(1), "{v}");
    let field = format!("f/{}", l.i.field);
    assert_eq!(value_after(l, &note, &field).as_deref(), Some("\"鯨\""));
}

#[test]
fn a_note_type_conflict_is_listed_and_the_chosen_type_is_written_back() {
    let l = lib("cm-type", true);
    // A 把共有笔记换成它自己的第二个类型（只在 A 有）。
    let mut items = note_type(A, &l.i.nt2, NT2_NUM, &l.i.field2, None);
    items.push(edit(A, "note", &l.i.note, "noteType", json!(l.i.nt2)));
    items.push(edit(
        A,
        "note",
        &l.i.note,
        &format!("f/{}", l.i.field2),
        json!("新"),
    ));
    let v = run(l.h, A, "apply", T1 + 90_000, json!({}), &items);
    assert_eq!(v["foreign"], json!([]), "{v}");
    let p = preview(&l);
    let c = &p["conflicts"][0];
    assert_eq!(c["typeDiffers"], json!(true), "{p}");
    assert_eq!(c["into"]["type"], json!(l.i.nt), "{p}");
    assert_eq!(c["from"]["type"], json!(l.i.nt2), "{p}");
    assert_eq!(
        c["from"]["typeName"],
        json!(format!("类型 {NT2_NUM}")),
        "{p}"
    );
    merge(&l, json!({}));
    let note = l.i.note.clone();
    let nt = l.i.nt.clone();
    assert_eq!(
        value_after(l, &note, "noteType"),
        Some(json!(nt).to_string()),
        "默认保留共享库的类型"
    );
}

#[test]
fn refusals_roll_everything_back() {
    let l = lib("cm-refuse", true);
    let before = run(l.h, A, "identity", T1, json!({}), &[]);
    for bad in [
        json!({ l.i.note.clone(): "both" }),
        json!({ "0193a1b2-0000-7000-8000-00000000ffff": "from" }),
    ] {
        let e = try_run(
            l.h,
            B,
            "collection_merge",
            T1 + 120_000,
            merge_req(bad.clone()),
            &[],
        );
        assert!(e.is_err(), "{bad}: {e:?}");
    }
    let e = try_run(
        l.h,
        B,
        "collection_merge",
        T1,
        json!({"from": B, "into": B}),
        &[],
    );
    assert!(e.is_err(), "{e:?}");
    assert_eq!(run(l.h, A, "identity", T1, json!({}), &[]), before);
    assert_eq!(reviews(l.h, A), 1);
    assert_eq!(
        run(l.h, B, "collection_merges", T1, json!({}), &[])["merges"],
        json!([])
    );
    ffsrs_store_close(l.h);
}

#[test]
fn a_library_never_opened_on_this_device_has_nothing_to_merge() {
    let dir = tempdir::new("cm-unbound");
    let h = open(&dir.0, 0).unwrap();
    ready(h, B);
    let p = run(
        h,
        B,
        "collection_merge_preview",
        T1,
        json!({"from": A, "into": B}),
        &[],
    );
    assert_eq!(p["bound"], json!(false), "{p}");
    let v = run(
        h,
        B,
        "collection_merge",
        T1,
        json!({"from": A, "into": B}),
        &[],
    );
    assert_eq!(v["merged"], json!(false), "{v}");
    assert_eq!(
        run(h, B, "collection_merges", T1, json!({}), &[])["merges"],
        json!([])
    );
    ffsrs_store_close(h);
}

#[test]
fn collection_merge_statements_use_their_keys() {
    let dir = tempdir::new("cm-plan");
    let h = open(&dir.0, 0).unwrap();
    ready(h, B);
    ffsrs_store_close(h);
    let c = rusqlite::Connection::open(dir.0.join(crate::store::gen4::files::GEN4_FILE)).unwrap();
    for q in [super::MERGED_MARKS_SQL, super::SHARED_NOTES_SQL] {
        let mut stmt = c.prepare(&format!("EXPLAIN QUERY PLAN {q}")).unwrap();
        let mut rows = stmt.raw_query();
        let mut plan = Vec::new();
        while let Some(r) = rows.next().unwrap() {
            plan.push(r.get::<_, String>(3).unwrap());
        }
        assert!(
            plan.iter().all(|l| l.starts_with("SEARCH")),
            "{q}: {plan:?}"
        );
    }
    // `join_ix` 整表扫（每条 `Join` 一行），两边的 `collections` 按唯一键点查。
    let mut stmt = c
        .prepare(&format!(
            "EXPLAIN QUERY PLAN {}",
            super::JOINED_ELSEWHERE_SQL
        ))
        .unwrap();
    let mut rows = stmt.raw_query();
    let mut plan = Vec::new();
    while let Some(r) = rows.next().unwrap() {
        plan.push(r.get::<_, String>(3).unwrap());
    }
    assert!(
        plan.iter()
            .filter(|l| l.as_str() != "SCAN j" && !l.contains("TEMP B-TREE"))
            .all(|l| l.starts_with("SEARCH")),
        "{plan:?}"
    );
}

/// 设备 1 上把独立库并进共享库之后，设备 2（同步着同一份共享库、本机还拆着同一个独立库）跟随（模块文件头「别的设备上
/// 跟随」）：收到共享库的段之后 `collection_merges` 的 `joined` 列出它；`follow` 合并不算冲突、不写回——设备 1 的裁决
/// （默认保留共享库、合并时刻写回）照常按 HLC 胜出，设备 2 上还没发出去的独立库复习进了共享库；`joined` 随即清空，
/// 墓碑与手动合并相同。没有受信 `Join` 时 `follow` 被拒，带裁决的 `follow` 被拒。
#[test]
fn another_device_follows_a_merge_made_elsewhere_without_asking_again() {
    use super::super::sync_tests::{Dev, Loc, sync_all};
    use crate::store::sync2::tests::P;

    let i = ids();
    let mut d1 = Dev::new("cm-follow-1");
    ready(d1.h, A);
    run(d1.h, P, "apply", T1, json!({}), &content(P, &i, "鳥"));
    run(
        d1.h,
        A,
        "apply",
        T1 + 60_000,
        json!({}),
        &content(A, &i, "鯨"),
    );
    run(
        d1.h,
        A,
        "apply",
        T1 + 60_001,
        json!({}),
        &[review(
            A,
            "0193a1b2-0000-7000-8000-0000000002a1",
            &i.card,
            &i.note,
            T1 + 60_001,
        )],
    );
    let mut loc = Loc::new();
    sync_all(&[&d1], &mut loc, T1 + 100_000, Default::default());
    let d2 = d1.copy("cm-follow-2");
    sync_all(&[&d1, &d2], &mut loc, T1 + 110_000, Default::default());

    let follow = json!({"from": A, "into": P, "follow": true});
    // 还没有谁并过：不列、`follow` 被拒，什么都没动。
    let m = run(d2.h, P, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["joined"], json!([]), "{m}");
    let e = try_run(
        d2.h,
        P,
        "collection_merge",
        T1 + 115_000,
        follow.clone(),
        &[],
    )
    .unwrap_err();
    assert!(e.contains("has not joined"), "{e}");
    assert_eq!(reviews(d2.h, A), 1, "被拒的 follow 什么都没动");

    // 设备 1 合并（默认保留共享库：A 的值较新，写回「鳥」），收尾。
    let v = run(
        d1.h,
        P,
        "collection_merge",
        T1 + 120_000,
        json!({"from": A, "into": P, "resolutions": {}}),
        &[],
    );
    assert_eq!(
        (v["merged"].clone(), v["rewritten"].clone()),
        (json!(true), json!(1)),
        "{v}"
    );
    run(
        d1.h,
        P,
        "collection_merge_done",
        T1,
        json!({"from": A}),
        &[],
    );
    // 设备 2 在独立库里又复习了一次（还没发出去）。
    run(
        d2.h,
        A,
        "apply",
        T1 + 125_000,
        json!({}),
        &[review(
            A,
            "0193a1b2-0000-7000-8000-0000000002a2",
            &i.card,
            &i.note,
            T1 + 125_000,
        )],
    );
    sync_all(&[&d1, &d2], &mut loc, T1 + 130_000, Default::default());

    let m = run(d2.h, P, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["merges"], json!([]), "{m}");
    assert_eq!(m["joined"], json!([{"from": A, "into": P}]), "{m}");
    let e = try_run(
        d2.h,
        P,
        "collection_merge",
        T1 + 135_000,
        json!({"from": A, "into": P, "follow": true, "resolutions": {i.note.clone(): "from"}}),
        &[],
    )
    .unwrap_err();
    assert!(e.contains("takes no resolutions"), "{e}");

    let v = run(d2.h, P, "collection_merge", T1 + 140_000, follow, &[]);
    assert_eq!(v["merged"], json!(true), "{v}");
    assert_eq!(v["outcome"], json!("alreadyJoined"), "{v}");
    assert_eq!(
        (v["conflicts"].clone(), v["rewritten"].clone()),
        (json!(0), json!(0)),
        "{v}"
    );
    assert_eq!(
        run(d2.h, P, "profile_uids", T1, json!({}), &[])["uids"],
        json!([P]),
        "设备 2 上独立库的集合也没了"
    );
    assert_eq!(
        reviews(d2.h, P),
        2,
        "两次复习（设备 1 并进来的与设备 2 后来的）都在共享库里"
    );
    let m = run(d2.h, P, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["joined"], json!([]), "{m}");
    assert_eq!(m["merges"][0]["from"], json!(A), "{m}");
    // 设备 1 的裁决（合并时刻的写回）依赖它并进来的独立库操作，在设备 2 上一直扣着等依赖；跟随把那些操作并进共享库之后，
    // 下一轮收段放出它，按 HLC 胜过独立库里更早的旧值。
    sync_all(&[&d1, &d2], &mut loc, T1 + 150_000, Default::default());
    let field = d2_field(&d2, &i.note, &format!("f/{}", i.field));
    assert_eq!(field.as_deref(), Some("\"鳥\""), "设备 1 的裁决胜出");
}

/// 设备 [d] 上共享库（`P`）里笔记 [note] 的寄存器 [key]（只读连接现读）。
fn d2_field(d: &super::super::sync_tests::Dev, note: &str, key: &str) -> Option<String> {
    let c = G4Core::open(&d.dir.0, OpenMode::Secondary).unwrap();
    let v = c
        .read(|t| {
            let col = t.binding_of(crate::store::sync2::tests::P)?.unwrap().col;
            Index::new(t, col).class_value(EntKind::Note, &Ref::of(&Key::of(note)), key)
        })
        .unwrap();
    c.close();
    v
}

/// 几台设备在同一个位置 [loc] 上各跑三轮（每轮同步之后转发，同 Dart 的一轮），全部收敛。
fn converge(
    devs: &[&super::super::sync_tests::Dev],
    loc: &mut super::super::sync_tests::Loc,
    now: i64,
) {
    use super::super::sync_relay_tests::relay;
    use super::super::sync_tests::round;
    for _ in 0..3 {
        for d in devs {
            round(d, loc, "loc", now, Default::default());
            relay(d, loc, "loc", None, now);
        }
    }
}

/// 设备 1 上的独立库 A：与共享库同 guid 的笔记（值「鯨」，比共享库的晚）、A 独有的笔记（「猫」）、一次复习。
fn own_library(h: *mut SrsCoreHandle, i: &Ids, at: i64) {
    ready(h, A);
    let mut a = content(A, i, "鯨");
    a.push(entity(
        A,
        "note",
        &i.a_only,
        json!({"guid": A_ONLY_GUID, "noteTypeId": i.nt, "createdAt": 6}),
    ));
    a.push(edit(
        A,
        "note",
        &i.a_only,
        &format!("f/{}", i.field),
        json!("猫"),
    ));
    run(h, A, "apply", at, json!({}), &a);
    run(
        h,
        A,
        "apply",
        at + 1,
        json!({}),
        &[review(
            A,
            "0193a1b2-0000-7000-8000-0000000003a1",
            &i.card,
            &i.note,
            at + 1,
        )],
    );
}

/// BUG-5908：合并进共享库之后，被并入独立库的操作发布到共享库的位置。设备 1 有共享库 P 与独立库 A，设备 3 只同步 P。
/// 设备 1 合并（默认保留共享库：合并时刻写回「鳥」）之后两台同步、转发：设备 3 收到 A 独有的笔记、A 里的复习与设备 1
/// 的裁决，设备 1 在它那里不再被扣住（`behind` 0、没冻结）；设备 1 之后在 P 里写的也到了；两台派生状态相同。
#[test]
fn a_merge_reaches_devices_that_only_sync_the_shared_library() {
    use super::super::sync_tests::{Dev, Loc, status_row};
    use crate::store::sync2::tests::P;

    let i = ids();
    let mut d1 = Dev::new("cm-pub-1");
    run(d1.h, P, "apply", T1, json!({}), &content(P, &i, "鳥"));
    own_library(d1.h, &i, T1 + 60_000);
    let mut d3 = Dev::new("cm-pub-3");
    let mut loc = Loc::new();
    converge(&[&d1, &d3], &mut loc, T1 + 100_000);
    assert_eq!(reviews(d3.h, P), 0);

    let v = run(
        d1.h,
        P,
        "collection_merge",
        T1 + 120_000,
        json!({"from": A, "into": P, "resolutions": {}}),
        &[],
    );
    assert_eq!(v["rewritten"], json!(1), "{v}");
    converge(&[&d1, &d3], &mut loc, T1 + 130_000);

    let row = status_row(&d3, &d1.device());
    assert_eq!(
        (row["behind"].clone(), row["frozen"].clone()),
        (json!(0), json!(false)),
        "设备 1 的操作在设备 3 上不再被扣住：{row}"
    );
    let field = format!("f/{}", i.field);
    assert_eq!(
        d2_field(&d3, &i.a_only, &field).as_deref(),
        Some("\"猫\""),
        "A 独有的笔记到了设备 3"
    );
    assert_eq!(
        d2_field(&d3, &i.note, &field).as_deref(),
        Some("\"鳥\""),
        "设备 1 的裁决"
    );
    assert_eq!(reviews(d3.h, P), 1, "A 里的复习到了设备 3");

    d1.write(T1 + 140_000, super::super::tests::N1, "犬");
    converge(&[&d1, &d3], &mut loc, T1 + 150_000);
    assert_eq!(d3.field(super::super::tests::N1), Some(json!("犬")));
    assert_eq!(d1.derived(), d3.derived());
}

/// BUG-5908 跟随合并：设备 2 也同步着独立库 A（经它自己的位置），在 A 里改过 A 独有的笔记（设备 1 收到了，合并时的
/// 裁决依赖它），合并之后又在 A 里复习了一次（还没发出去）。设备 1 合并后，只同步共享库的设备 3 先收到设备 1 在 A 里写
/// 的，设备 1 的裁决还等着设备 2 的那条；设备 2 跟随合并时补发它自己在 A 里写的，三台收敛：设备 3 上有设备 2 的修改与
/// 两次复习，设备 1、2 都不再被扣住，派生状态相同。
#[test]
fn a_follow_merge_publishes_what_the_following_device_wrote() {
    use super::super::sync_relay_tests::relay_in;
    use super::super::sync_tests::{Dev, Loc, Opts, round, status_row};
    use crate::store::sync2::tests::P;

    let i = ids();
    let field = format!("f/{}", i.field);
    let mut d1 = Dev::new("cm-fol-1");
    run(d1.h, P, "apply", T1, json!({}), &content(P, &i, "鳥"));
    own_library(d1.h, &i, T1 + 60_000);
    let mut d2 = Dev::new("cm-fol-2");
    ready(d2.h, A);
    let mut d3 = Dev::new("cm-fol-3");
    let mut loc = Loc::new();
    converge(&[&d1, &d2, &d3], &mut loc, T1 + 100_000);
    // A 在它自己的位置上同步（设备 1、2）。
    let mut loc_a = Loc::new();
    let in_a = Opts {
        profile: Some(A),
        ..Opts::default()
    };
    let sync_a = |loc_a: &mut Loc, now: i64| {
        for _ in 0..2 {
            for d in [&d1, &d2] {
                round(d, loc_a, "locA", now, in_a);
                relay_in(d, A, loc_a, "locA", None, now);
            }
        }
    };
    sync_a(&mut loc_a, T1 + 101_000);
    run(
        d2.h,
        A,
        "apply",
        T1 + 105_000,
        json!({}),
        &[edit(A, "note", &i.a_only, &field, json!("虎"))],
    );
    sync_a(&mut loc_a, T1 + 106_000);

    let v = run(
        d1.h,
        P,
        "collection_merge",
        T1 + 120_000,
        json!({"from": A, "into": P, "resolutions": {}}),
        &[],
    );
    assert_eq!(v["merged"], json!(true), "{v}");
    run(
        d2.h,
        A,
        "apply",
        T1 + 125_000,
        json!({}),
        &[review(
            A,
            "0193a1b2-0000-7000-8000-0000000003a2",
            &i.card,
            &i.note,
            T1 + 125_000,
        )],
    );
    converge(&[&d1, &d2, &d3], &mut loc, T1 + 130_000);
    assert_eq!(
        d2_field(&d3, &i.note, &field).as_deref(),
        Some("\"鯨\""),
        "设备 1 在 A 里写的到了设备 3，设备 1 的裁决还在等设备 2 的修改"
    );

    let m = run(d2.h, P, "collection_merges", T1, json!({}), &[]);
    assert_eq!(m["joined"], json!([{"from": A, "into": P}]), "{m}");
    let v = run(
        d2.h,
        P,
        "collection_merge",
        T1 + 140_000,
        json!({"from": A, "into": P, "follow": true}),
        &[],
    );
    assert_eq!(v["merged"], json!(true), "{v}");
    converge(&[&d1, &d2, &d3], &mut loc, T1 + 150_000);

    assert_eq!(
        d2_field(&d3, &i.a_only, &field).as_deref(),
        Some("\"虎\""),
        "设备 2 在 A 里的修改到了设备 3"
    );
    assert_eq!(
        d2_field(&d3, &i.note, &field).as_deref(),
        Some("\"鳥\""),
        "设备 1 的裁决"
    );
    assert_eq!(reviews(d3.h, P), 2, "两次复习都到了设备 3");
    for d in [&d1, &d2] {
        let row = status_row(&d3, &d.device());
        assert_eq!(
            (row["behind"].clone(), row["frozen"].clone()),
            (json!(0), json!(false)),
            "{row}"
        );
    }
    let g = d1.derived();
    assert_eq!(g, d2.derived());
    assert_eq!(g, d3.derived());
}

/// BUG-5908 迁移带来的半截并入收尾（`profile_merge_commit`）：本机把旧 uid 的集合并进共享库之后，只同步共享库的设备 3
/// 收到旧 uid 里写的内容（同 guid 的笔记取较新的「鯨」），两台派生状态相同。
#[test]
fn finishing_a_half_done_merge_reaches_devices_that_only_sync_the_target() {
    use super::super::sync_tests::{Dev, Loc};
    use crate::store::gen4::files::GEN4_FILE;
    use crate::store::sync2::tests::P;

    let i = ids();
    let mut d1 = Dev::new("cm-half-1");
    run(d1.h, P, "apply", T1, json!({}), &content(P, &i, "鳥"));
    ready(d1.h, A);
    run(
        d1.h,
        A,
        "apply",
        T1 + 60_000,
        json!({}),
        &content(A, &i, "鯨"),
    );
    let mut d3 = Dev::new("cm-half-3");
    let mut loc = Loc::new();
    converge(&[&d1, &d3], &mut loc, T1 + 100_000);
    rusqlite::Connection::open(d1.dir.0.join(GEN4_FILE))
        .unwrap()
        .execute(
            "INSERT INTO srs_meta (key, value) VALUES (?1, ?2)",
            [
                format!("profile_merge/{A}"),
                json!({"profileId": 7, "newUid": P}).to_string(),
            ],
        )
        .unwrap();
    let v = run(
        d1.h,
        P,
        "profile_merge_commit",
        T1 + 120_000,
        json!({"from": A, "to": P}),
        &[],
    );
    assert_eq!(v["folded"], json!(true), "{v}");
    converge(&[&d1, &d3], &mut loc, T1 + 130_000);
    let field = format!("f/{}", i.field);
    assert_eq!(
        d2_field(&d3, &i.note, &field).as_deref(),
        Some("\"鯨\""),
        "旧 uid 里写的到了设备 3"
    );
    assert_eq!(d1.derived(), d3.derived());
}
