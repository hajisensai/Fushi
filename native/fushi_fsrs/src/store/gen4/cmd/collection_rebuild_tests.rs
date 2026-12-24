//! 复习库安全重建（`collection_rebuild.rs`）经 C ABI 的测试。位置是内存表（装置在 `sync_tests.rs`），原库与重建库各一张
//! （宿主把它们放在两个命名空间里）。

use serde_json::{Value, json};

use super::*;
use crate::store::ffi::{SrsCoreHandle, ffsrs_store_close};
use crate::store::gen4::cmd::dispatch_tests::{T1, g4req, migrated, open};
use crate::store::gen4::cmd::sync_tests::{Dev, Loc, Opts, cmd, raw, round, status_row, sync_all};
use crate::store::gen4::cmd::tests::{N1, N2, N3, card};
use crate::store::gen4::derive::tests::assert_rebuild_is_identity;
use crate::store::sync2::test_panic;
use crate::store::sync2::tests::{P, edit, review};
use crate::sync2::hlc::MAX_AHEAD_MS;

type H = *mut SrsCoreHandle;

type Hook = Box<dyn FnMut() -> Result<(), String>>;

thread_local! {
    static BETWEEN: std::cell::RefCell<Option<Hook>> = const { std::cell::RefCell::new(None) };
}

/// 建的途中每个小事务之后（写锁已放开）调一次测试装的钩子。
pub(super) fn between() -> Result<(), String> {
    let Some(mut hook) = BETWEEN.with(|b| b.borrow_mut().take()) else {
        return Ok(());
    };
    let done = hook();
    BETWEEN.with(|b| {
        b.borrow_mut().get_or_insert(hook);
    });
    done
}

fn hooked(hook: impl FnMut() -> Result<(), String> + 'static) {
    BETWEEN.with(|b| *b.borrow_mut() = Some(Box::new(hook)));
}

fn unhook() {
    BETWEEN.with(|b| *b.borrow_mut() = None);
}

fn run(h: H, op: &str, now: i64, extra: Value) -> Value {
    cmd(h, op, now, extra, &[]).0
}

fn err(h: H, op: &str, now: i64, extra: Value) -> String {
    raw(h, &g4req(op, now, extra), &[]).expect_err(op)
}

fn uid() -> String {
    staging_uid(P)
}

fn digest(h: H, profile: &str) -> String {
    run(h, "collection_content", T1, json!({"profile": profile}))["digest"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn info(h: H) -> Value {
    run(h, "collection_info", T1, json!({}))
}

fn apply(h: H, now: i64, items: Vec<Value>) {
    let n = items.len();
    let blob = Value::Array(items).to_string().into_bytes();
    let (v, _) = cmd(h, "apply", now, json!({}), &[blob]);
    assert_eq!(v["landed"], json!(vec![true; n]), "{v}");
}

/// 笔记 [note] 的字段 `fa` 现在的值。
fn text(d: &mut Dev, note: &str) -> Option<String> {
    d.direct(|t, col| Index::new(t, col).value(EntKind::Note, &Key::of(note), "f/fa"))
        .and_then(|v| serde_json::from_str(&v).ok())
}

/// 暂存集合同步一轮。
fn stage_round(d: &Dev, loc: &mut Loc, now: i64) {
    let u = uid();
    round(
        d,
        loc,
        "loc",
        now,
        Opts {
            profile: Some(&u),
            ..Opts::default()
        },
    );
}

fn begin_ok(h: H, now: i64) -> Value {
    run(h, "collection_rebuild_begin", now, json!({}))
}

fn switch_ok(h: H, now: i64, verified: &Value) -> Value {
    let v = run(
        h,
        "collection_rebuild_switch",
        now,
        json!({"verified": verified}),
    );
    assert_eq!(v["switched"], json!(true), "{v}");
    v
}

/// 清单正文：[v]（begin 的回包）那一份取代了它的那些。
fn body_of_offer(v: &Value) -> Value {
    json!({"collection": v["collection"], "dir": v["dir"], "supersedes": v["supersedes"], "device": "Peer"})
}

/// 已经切换过去的 [h] 签的清单（`collection_rebuild_receive` 的参数）。
fn offer_from(h: H, v: &Value) -> Value {
    let body = body_of_offer(v).to_string();
    let s = run(h, "collection_rebuild_sign", T1, json!({"body": body}));
    json!({"body": s["body"], "key": s["key"], "sig": s["sig"]})
}

/// 随便一把钥匙签的清单。
fn forged_offer(body: Value) -> Value {
    let (key, body) = (DeviceKey::generate(), body.to_string());
    json!({"body": body, "key": super::super::hex(&key.public()),
        "sig": super::super::hex(&key.sign(&signed(&body)))})
}

/// [d] 信任它现在的库里全部待确认的设备。
fn trust_everyone(d: &Dev, now: i64) {
    for row in run(d.h, "status", now, json!({}))["devices"]
        .as_array()
        .unwrap()
    {
        if row["trust"].is_string() {
            run(
                d.h,
                "trust",
                now,
                json!({"device": row["device"], "trust": true}),
            );
        }
    }
}

fn switch_try(h: H, now: i64, verified: &str, reviewed: Option<&Value>) -> Value {
    let mut req = json!({"verified": verified});
    if let Some(r) = reviewed {
        req["reviewed"] = r.clone();
    }
    run(h, "collection_rebuild_switch", now, req)
}

/// 一台有内容的设备：两条笔记、标签两个、一次复习、一次查词。
fn device(tag: &str) -> Dev {
    let d = Dev::new(tag);
    d.write(T1, N1, "一");
    d.write(T1 + 1, N2, "二");
    let c = card(N1, "t1");
    apply(
        d.h,
        T1 + 2,
        vec![
            json!({"e": review("0193a1b2-0000-7000-8000-0000000000e1", &c, T1 + 2, 3, "learn"), "note": N1}),
        ],
    );
    run(
        d.h,
        "lookup_record",
        T1 + 3,
        json!({"event": {"id": "0193a1b2-0000-7000-8000-0000000000e2", "at": T1 + 3, "headword": "語", "reading": "ご",
            "keySrc": "jmdict", "source": "reader", "dwellMs": 900, "cardId": null, "candidates": []}}),
    );
    d
}

/// 迁移来的库（旧设备的承袭操作、带盐的旧 ID、并发冲突、撤销、Anki 导入的复习、继承历史的后继卡、已删除的笔记）整份重建：
/// 内容摘要相同、缓存逐列相同（`verify` 里核对），增量 == 重建。
#[test]
fn a_migrated_library_is_rebuilt_with_the_same_content_and_schedules() {
    let m = migrated();
    let before = digest(m.h, P);
    let v = begin_ok(m.h, T1);
    assert_eq!(v["digest"], json!(before), "{v}");
    assert_eq!(digest(m.h, &uid()), before);
    assert!(v["counts"]["notes"].as_i64().unwrap() >= 3, "{v}");
    assert!(v["counts"]["reviews"].as_i64().unwrap() >= 3, "{v}");
    assert!(is_rebuilt_dir(v["dir"].as_str().unwrap()), "{v}");
    // 原库还绑着、照常读写；系统 uid 不进 profile 列表。
    assert_eq!(info(m.h)["collection"], v["source"]);
    let uids = run(m.h, "profile_uids", T1, json!({}));
    assert_eq!(uids["uids"], json!([P]), "{uids}");
    let s = switch_ok(m.h, T1 + 1, &v["digest"]);
    assert_eq!(info(m.h)["collection"], v["collection"]);
    assert_eq!(digest(m.h, P), before);
    assert_eq!(
        run(m.h, "profile_uids", T1, json!({}))["uids"],
        json!([P]),
        "{s}"
    );
}

/// 重建前后每一类内容都在：字段、标签与顺序、复习、查词；增量维护的派生层与整个重建的相同。
#[test]
fn every_kind_of_content_survives() {
    let mut d = device("rbk");
    apply(
        d.h,
        T1 + 4,
        vec![
            json!({"e": edit("note", N1, "tags", json!(["乙", "甲"])), "note": N1}),
            json!({"e": edit("note", N2, "deleted", json!(T1 + 4)), "note": N2}),
        ],
    );
    let v = begin_ok(d.h, T1 + 5);
    assert_eq!(v["counts"]["lookups"], json!(1), "{v}");
    assert_eq!(v["counts"]["reviews"], json!(1), "{v}");
    switch_ok(d.h, T1 + 6, &v["digest"]);
    assert_eq!(text(&mut d, N1).as_deref(), Some("一"));
    let events = run(
        d.h,
        "lookup_read",
        T1,
        json!({"from": 0, "to": T1 * 2, "limit": 10}),
    );
    assert_eq!(events["events"][0]["headword"], json!("語"), "{events}");
    let (tags, deleted) = d.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        let mut ix = Index::new(t, col);
        Ok((
            ix.class_tags(&Ref::of(&Key::of(N1)))?,
            ix.value(EntKind::Note, &Key::of(N2), "deleted")?,
        ))
    });
    assert_eq!(tags, ["乙", "甲"]);
    assert_eq!(deleted, Some((T1 + 4).to_string()), "回收站里的笔记照带");
}

/// 别的设备误删 / 误清除被本机扣住：重建出来的库里笔记都在，也不带那台设备；它的删除再也放不出来。
#[test]
fn held_deletes_and_purges_do_not_come_along() {
    let mut b = device("rbhb");
    let a = Dev::new("rbha");
    b.write(T1 + 4, N3, "三");
    let mut loc = Loc::new();
    sync_all(&[&b, &a], &mut loc, T1 + 5, Opts::default());
    let da = a.device();
    apply(
        a.h,
        T1 + 6,
        vec![json!({"e": edit("note", N2, "deleted", json!(T1 + 6)), "note": N2})],
    );
    run(
        a.h,
        "purge",
        T1 + 7,
        json!({"kind": "note", "entities": [N3]}),
    );
    sync_all(&[&a, &b], &mut loc, T1 + 8, Opts::default());
    assert_eq!(status_row(&b, &da)["heldDeletes"], json!(2));

    let v = begin_ok(b.h, T1 + 9);
    switch_ok(b.h, T1 + 10, &v["digest"]);
    assert_eq!(text(&mut b, N3).as_deref(), Some("三"));
    let (deleted, held, devices) = b.direct(|t, col| {
        let ix = Index::new(t, col);
        Ok((
            ix.value(EntKind::Note, &Key::of(N2), "deleted")?,
            ix.distrusted()?.len(),
            t.applied(col)?.0.len(),
        ))
    });
    assert_eq!((deleted, held, devices), (None, 0, 1));
}

/// 重建与切换之间原库又改过：带着旧摘要的切换不动任何东西；再 `begin` 一次只补差额（同一个集合），新摘要才换得过去。
#[test]
fn a_change_after_verification_refuses_the_switch_and_is_caught_up() {
    let mut d = device("rbch");
    let v = begin_ok(d.h, T1 + 4);
    d.write(T1 + 5, N1, "一改");
    apply(
        d.h,
        T1 + 6,
        vec![json!({"e": edit("note", N1, "tags", json!(["x", "y"])), "note": N1})],
    );
    let s = run(
        d.h,
        "collection_rebuild_switch",
        T1 + 7,
        json!({"verified": v["digest"]}),
    );
    assert_eq!(s, json!({"switched": false, "reason": "stale"}));
    assert_eq!(info(d.h)["collection"], v["source"]);
    let again = begin_ok(d.h, T1 + 8);
    assert_eq!(again["collection"], v["collection"], "接着用同一个暂存集合");
    assert_eq!(again["created"], json!(false));
    assert_ne!(again["digest"], v["digest"]);
    // 标签删掉一个也补得过去。
    apply(
        d.h,
        T1 + 9,
        vec![json!({"e": edit("note", N1, "tags", json!(["y"])), "note": N1})],
    );
    let third = begin_ok(d.h, T1 + 10);
    assert_eq!(third["collection"], v["collection"]);
    switch_ok(d.h, T1 + 11, &third["digest"]);
    assert_eq!(text(&mut d, N1).as_deref(), Some("一改"));
}

fn bytes_left(d: &mut Dev, needle: &str) -> i64 {
    let needle = needle.to_owned();
    d.direct(move |t, _| {
        t.conn()
            .query_row(
                "SELECT COUNT(*) FROM ops WHERE instr(body, CAST(?1 AS BLOB)) > 0",
                [needle],
                |r| r.get(0),
            )
            .map_err(|e| e.to_string())
    })
}

fn purge(h: H, now: i64, kept: bool) -> Value {
    let mut req = json!({"kind": "note", "entities": [N3]});
    if kept {
        req["kept"] = json!(true);
    }
    run(h, "purge", now, req)
}

/// 重建期间原库彻底清除了一条笔记：同一个事务里暂存集合也清掉，接着做完、切换之后哪里都没有它。
#[test]
fn a_purge_during_the_rebuild_reaches_the_staged_library() {
    let mut d = device("rbpu");
    d.write(T1 + 3, N3, "secret-rebuild");
    let v = begin_ok(d.h, T1 + 4);
    assert!(bytes_left(&mut d, "secret-rebuild") > 1);
    assert_eq!(purge(d.h, T1 + 5, false)["kept"], json!(0));
    assert_eq!(bytes_left(&mut d, "secret-rebuild"), 0);
    let again = begin_ok(d.h, T1 + 6);
    assert_eq!(again["collection"], v["collection"]);
    switch_ok(d.h, T1 + 7, &again["digest"]);
    assert_eq!(text(&mut d, N3), None);
}

/// 切换之后彻底清除：不带 `kept` 时报出保留着的旧库里还有原文，带上就同一个事务里一起清掉。
#[test]
fn a_purge_reports_the_kept_libraries_and_can_reach_them() {
    let mut d = device("rbpk");
    d.write(T1 + 3, N3, "secret-kept");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    assert_eq!(purge(d.h, T1 + 6, false)["kept"], json!(1));
    assert!(bytes_left(&mut d, "secret-kept") > 0, "旧库还留着原文");
    assert_eq!(purge(d.h, T1 + 7, true)["kept"], json!(0));
    assert_eq!(bytes_left(&mut d, "secret-kept"), 0);
}

/// 用户删掉保留的旧库：现在的库不动，被取代的记号还在（旧库照样并不回来）；再删报错。
#[test]
fn a_kept_library_is_deleted_only_when_asked() {
    let d = device("rbdk");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    let kept = &s["retained"][0];
    assert_eq!(kept["revertable"], json!(true), "{s}");
    assert!(kept["notes"].is_i64(), "{s}");
    assert!(kept["bytes"].as_i64().unwrap() > 0, "{s}");
    let one = json!({"collections": [v["source"]]});
    let r = run(d.h, "collection_rebuild_discard", T1 + 6, one.clone());
    assert_eq!(r, json!({"discarded": [v["source"]]}));
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["retained"], json!([]), "{s}");
    assert_eq!(s["superseded"][0]["collection"], v["source"], "{s}");
    assert_eq!(digest(d.h, P), v["digest"].as_str().unwrap());
    let e = err(d.h, "collection_rebuild_discard", T1 + 7, one);
    assert!(e.contains("not kept"), "{e}");
    let r = run(
        d.h,
        "collection_rebuild_discard",
        T1 + 7,
        json!({"collections": []}),
    );
    assert_eq!(r, json!({"discarded": []}));
}

fn sealed(h: H, profile: &str, location: &str) -> bool {
    run(
        h,
        "location_sealed",
        T1,
        json!({"profile": profile, "location": location}),
    )["sealed"]
        == json!(true)
}

fn seal(h: H, profile: &str, location: &str) {
    run(
        h,
        "location_seal",
        T1,
        json!({"profile": profile, "location": location, "seen": true}),
    );
}

/// 本机见过加密的位置，在暂存集合、换过去之后、换回来之后都还算见过；暂存期间任何一边新见到的也不丢。
#[test]
fn sealed_locations_stay_sealed_across_every_rebuild_step() {
    let d = device("rbse");
    seal(d.h, P, "before");
    begin_ok(d.h, T1 + 4);
    assert!(sealed(d.h, &uid(), "before"));
    // 续做：原库这段时间见到的带过去。
    seal(d.h, P, "meanwhile");
    let v = begin_ok(d.h, T1 + 5);
    assert!(sealed(d.h, &uid(), "meanwhile"));
    // 切换那一刻两边再并一次。
    seal(d.h, P, "late");
    seal(d.h, &uid(), "staged");
    switch_ok(d.h, T1 + 6, &v["digest"]);
    for l in ["before", "meanwhile", "late", "staged"] {
        assert!(sealed(d.h, P, l), "{l}");
    }
    seal(d.h, P, "after");
    run(
        d.h,
        "collection_rebuild_revert",
        T1 + 7,
        json!({"collection": v["source"]}),
    );
    for l in ["before", "staged", "after"] {
        assert!(sealed(d.h, P, l), "{l}");
    }
    // 丢掉暂存集合：它见过的记回原库。
    begin_ok(d.h, T1 + 8);
    seal(d.h, &uid(), "aborted");
    run(d.h, "collection_rebuild_abort", T1 + 9, json!({}));
    assert!(sealed(d.h, P, "aborted"));
}

/// 收别的设备重建的库：空的暂存集合一样带着本机见过的加密位置。
#[test]
fn a_received_library_starts_with_the_known_sealed_locations() {
    let d = device("rbsr");
    seal(d.h, P, "loc");
    let own = info(d.h);
    let id = "0193a1b2-0000-7000-8000-0000000000aa";
    run(
        d.h,
        "collection_rebuild_receive",
        T1 + 4,
        forged_offer(
            json!({"collection": id, "dir": format!("{REBUILT_DIR_PREFIX}{id}"),
            "supersedes": [{"collection": own["collection"], "dir": own["dir"]}]}),
        ),
    );
    assert!(sealed(d.h, &uid(), "loc"));
}

/// 集合 [profile] 的一条日志操作：`extra` 里塞上 [source] 之后写进去，返回它排序用的 HLC 的物理时刻。
fn forged_log(d: &mut Dev, now: i64, source: Value) -> i64 {
    d.direct(move |t, col| {
        let k: i64 = t
            .conn()
            .query_row("SELECT MIN(k) FROM log_ix WHERE col = ?1", [col], |r| {
                r.get(0)
            })
            .map_err(|e| e.to_string())?;
        let mut ix = Index::new(t, col);
        let Some(Body4::Log(mut l)) = t.entry_by_key(k)?.as_ref().and_then(body_of) else {
            return Err("no log".into());
        };
        l.id = Key::of("0193a1b2-0000-7000-8000-0000000000f7");
        l.extra = json!({"srsRebuiltFrom": source}).to_string();
        let (id, _) = Native::open(t, col)?.write(&mut ix, Body4::Log(l), now)?;
        ix.settle()?;
        let k = t.key_of(col, &id)?.ok_or("no key")?;
        let row: Value = serde_json::from_str(&ix.log_at(k)?.json).unwrap();
        let hlc = row["hlc"].as_str().unwrap_or_default().to_owned();
        Ok(crate::history::parse_hlc(&hlc)?.0)
    })
}

/// 来历是同步 / 导入来的不可信数据：普通集合里一概不认；重建出来的集合里排序用的时刻最多比载着它的操作晚一天。
#[test]
fn a_forged_log_source_cannot_reorder_reviews() {
    let future = json!({"hlc": format!("{}:0:evil", T1 * 2), "st": T1 * 2});
    let past = json!({"hlc": format!("{}:0:evil", T1 - 500)});
    let mut plain = device("rbf1");
    assert_eq!(forged_log(&mut plain, T1 + 50, past.clone()), T1 + 50);
    let mut d = device("rbf2");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    assert_eq!(forged_log(&mut d, T1 + 50, future), T1 + 50 + MAX_AHEAD_MS);
    let mut d = device("rbf3");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    assert_eq!(forged_log(&mut d, T1 + 50, past), T1 - 500);
}

/// 重建切换之后接着作答（老卡再答、新卡首答、另一张卡穿插）：增量维护的派生层与缓存，与整层重建逐行相同。
#[test]
fn answers_after_a_rebuild_match_a_full_rebuild_row_by_row() {
    let mut d = device("rbinc");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let day = 86_400_000;
    for (i, (note, rating)) in [(N1, 3), (N2, 1), (N1, 1), (N2, 3), (N1, 4)]
        .into_iter()
        .enumerate()
    {
        let at = T1 + (i as i64 + 1) * day;
        let id = format!("0193a1b2-0000-7000-8000-0000000001{i:02}");
        apply(
            d.h,
            at,
            vec![json!({"e": review(&id, &card(note, "t1"), at, rating, "review"), "note": note})],
        );
        d.direct(|t, col| {
            let logs: i64 = t
                .conn()
                .query_row("SELECT count(*) FROM log_ix WHERE col = ?1", [col], |r| {
                    r.get(0)
                })
                .unwrap();
            assert!(logs >= i as i64 + 2, "{logs}");
            assert_rebuild_is_identity(t, col);
            Ok(())
        });
    }
}

/// 设备时钟曾经快过、有复习记录的时刻在未来：照样建得成，本机时钟不被那个时刻带走；建好之后原库又有新复习也补得上。
#[test]
fn reviews_recorded_by_a_fast_clock_survive_the_rebuild() {
    for ahead in [MAX_AHEAD_MS / 2, MAX_AHEAD_MS * 400] {
        let mut d = device("rbfc");
        let c = card(N2, "t1");
        let answer = |d: &Dev, id: &str, at: i64| {
            apply(
                d.h,
                at,
                vec![json!({"e": review(id, &c, at, 3, "learn"), "note": N2})],
            );
        };
        answer(&d, "0193a1b2-0000-7000-8000-0000000000e7", T1 + ahead);
        answer(
            &d,
            "0193a1b2-0000-7000-8000-0000000000e8",
            T1 + ahead + 60_000,
        );
        begin_ok(d.h, T1 + 10);
        answer(&d, "0193a1b2-0000-7000-8000-0000000000e9", T1 + 20);
        let v = begin_ok(d.h, T1 + 30);
        switch_ok(d.h, T1 + 31, &v["digest"]);
        let wall = d.direct(|t, col| Ok(t.self_identity(col)?.unwrap().hlc.wall));
        assert!(wall <= T1 + 31, "本机时钟被带到了 {}", wall - T1);
        assert_eq!(digest(d.h, P), v["digest"].as_str().unwrap());
    }
}

/// 每条写命令在提交之前死掉（进程被杀 / panic）：库重开之后与没发过一样，原库还绑着、内容不变；重来一次照样做得完。
#[test]
fn dying_before_any_commit_leaves_the_original_library() {
    let mut d = device("rbint");
    let old = digest(d.h, P);
    let source = info(d.h)["collection"].clone();
    let die = |d: &mut Dev, op: &str, extra: Value| {
        test_panic::arm(test_panic::BEFORE_RELEASE);
        let e = err(d.h, op, T1 + 20, extra);
        assert!(!test_panic::armed(), "{op} never reached the commit: {e}");
        ffsrs_store_close(d.h);
        d.h = open(&d.dir.0, 0).unwrap();
        assert_eq!(info(d.h)["collection"], source, "{op}");
        assert_eq!(digest(d.h, P), old, "{op}");
    };
    die(&mut d, "collection_rebuild_begin", json!({}));
    assert_eq!(
        run(d.h, "collection_rebuild_state", T1, json!({}))["staging"],
        Value::Null
    );
    let v = begin_ok(d.h, T1 + 21);
    // 建好之后重开：暂存集合还在，接着用。
    ffsrs_store_close(d.h);
    d.h = open(&d.dir.0, 0).unwrap();
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["staging"]["collection"], v["collection"], "{s}");
    die(
        &mut d,
        "collection_rebuild_switch",
        json!({"verified": v["digest"]}),
    );
    die(&mut d, "collection_rebuild_abort", json!({}));
    switch_ok(d.h, T1 + 22, &v["digest"]);
    assert_eq!(digest(d.h, P), old);
}

/// 建到一半进程没了：原库照旧、状态里看得见进度；下次接着建同一份，内容与时刻都与一口气建完的相同。
#[test]
fn a_rebuild_interrupted_halfway_is_continued() {
    let mut d = device("rbhalf");
    let whole = {
        let v = begin_ok(d.h, T1 + 10);
        run(d.h, "collection_rebuild_abort", T1 + 10, json!({}));
        v["digest"].clone()
    };
    let old = digest(d.h, P);
    // 每一个中断点都试：写到一半、写完了别名 / 缓存还没做、缓存做到一半。
    for stop in 1.. {
        let mut left = stop;
        hooked(move || {
            left -= 1;
            if left == 0 {
                return Err("interrupted".to_owned());
            }
            Ok(())
        });
        let r = raw(
            d.h,
            &g4req("collection_rebuild_begin", T1 + 10, json!({})),
            &[],
        );
        unhook();
        let interrupted = r.is_err();
        ffsrs_store_close(d.h);
        d.h = open(&d.dir.0, 0).unwrap();
        assert_eq!(digest(d.h, P), old);
        let s = run(d.h, "collection_rebuild_state", T1, json!({}));
        if interrupted {
            let (done, total) = (&s["staging"]["done"], &s["staging"]["total"]);
            assert!(done.as_i64() > Some(0) && total.as_i64() > Some(0), "{s}");
        }
        let v = begin_ok(d.h, T1 + 1_000_000);
        assert_eq!(
            v["collection"], s["staging"]["collection"],
            "{stop}: 接着同一份"
        );
        assert_eq!(v["digest"], whole, "{stop}");
        let col = d.direct(|t, _| Ok(t.binding_of(&uid())?.unwrap().col));
        let wall = d.direct(move |t, _| Ok(t.self_identity(col)?.unwrap().hlc.wall));
        assert!(
            wall <= T1 + 10,
            "{stop}: 接着建的也用原来的时刻，不是现在（{}）",
            wall - T1
        );
        d.direct(move |t, _| {
            assert_rebuild_is_identity(t, col);
            Ok(())
        });
        run(d.h, "collection_rebuild_abort", T1 + 11, json!({}));
        if !interrupted {
            assert!(stop > 3, "中断点太少：{stop}");
            break;
        }
    }
}

/// 建的途中照常写原库：写得进去、不丢，建完的那份里也有；途中彻底清除的内容不留在新库里。
#[test]
fn writes_during_the_build_are_neither_lost_nor_left_out() {
    let mut d = device("rbmid");
    let h = d.h as usize;
    let c = card(N1, "t1");
    let mut n = 0;
    hooked(move || {
        n += 1;
        if n == 1 {
            let h = h as H;
            apply(
                h,
                T1 + 20,
                vec![
                    json!({"e": review("0193a1b2-0000-7000-8000-0000000000f1", &c, T1 + 20, 3, "learn"), "note": N1}),
                    json!({"e": edit("note", N1, "f/fa", json!("途中改的")), "note": N1}),
                ],
            );
        }
        if n == 3 {
            // 这时它多半已经写进暂存集合了。
            run(
                h as H,
                "purge",
                T1 + 21,
                json!({"kind": "note", "entities": [N2]}),
            );
        }
        Ok(())
    });
    let v = begin_ok(d.h, T1 + 30);
    unhook();
    assert_eq!(v["counts"]["reviews"], json!(2), "{v}");
    switch_ok(d.h, T1 + 31, &v["digest"]);
    assert_eq!(text(&mut d, N1).as_deref(), Some("途中改的"));
    assert_eq!(text(&mut d, N2), None);
}

/// 比较的快照之后、那一段写进暂存集合之前，原库彻底清除了它：之后的每一段都不再写它，哪份集合里都没有原文。每一个段间都试。
#[test]
fn content_purged_after_the_snapshot_is_never_written_back() {
    let mut tried = 0;
    for at in 1.. {
        let mut d = device("rblate");
        d.write(T1 + 3, N3, "secret-late");
        let h = d.h as usize;
        let mut n = 0;
        let fired = std::rc::Rc::new(std::cell::Cell::new(false));
        let mark = fired.clone();
        hooked(move || {
            n += 1;
            if n == at {
                purge(h as H, T1 + 20, false);
                mark.set(true);
            }
            Ok(())
        });
        let v = begin_ok(d.h, T1 + 30);
        unhook();
        if !fired.get() {
            break;
        }
        assert_eq!(bytes_left(&mut d, "secret-late"), 0, "段 {at}");
        switch_ok(d.h, T1 + 31, &v["digest"]);
        assert_eq!(text(&mut d, N3), None, "段 {at}");
        tried += 1;
    }
    assert!(tried >= 3, "段间太少：{tried}");
}

/// 清除之后又写过的笔记是活的：重建带着它，不当成已清除丢掉。
#[test]
fn a_note_written_again_after_a_purge_is_rebuilt() {
    let mut d = device("rbalive");
    d.write(T1 + 3, N3, "secret-old");
    purge(d.h, T1 + 4, false);
    apply(
        d.h,
        T1 + 5,
        vec![json!({"e": edit("note", N3, "f/fa", json!("又写")), "note": N3})],
    );
    assert_eq!(text(&mut d, N3).as_deref(), Some("又写"));
    let v = begin_ok(d.h, T1 + 6);
    switch_ok(d.h, T1 + 7, &v["digest"]);
    assert_eq!(text(&mut d, N3).as_deref(), Some("又写"));
}

/// 暂存集合建好之后，别的设备的彻底清除同步进原库、同一个字段又写了新值：两边比出来只是「值不同」，但暂存集合的历史里还有原文，
/// 所以核对与切换都不放行，再 `begin` 是丢掉重建，不是补一条新值。
#[test]
fn a_purge_from_another_device_restarts_the_staged_library() {
    let a = device("rbpsa");
    let mut b = Dev::new("rbpsb");
    a.write(T1 + 3, N3, "secret-sync");
    let mut loc = Loc::new();
    sync_all(&[&a, &b], &mut loc, T1 + 4, Opts::default());
    let v = begin_ok(b.h, T1 + 5);
    assert!(bytes_left(&mut b, "secret-sync") > 1);
    purge(a.h, T1 + 6, false);
    sync_all(&[&a, &b], &mut loc, T1 + 7, Opts::default());
    assert_eq!(
        bytes_left(&mut b, "secret-sync"),
        1,
        "原库已清，暂存集合里还有"
    );
    apply(
        b.h,
        T1 + 8,
        vec![json!({"e": edit("note", N3, "f/fa", json!("新值")), "note": N3})],
    );
    let stale = json!({"switched": false, "reason": "stale"});
    let req = json!({"verified": v["digest"]});
    assert_eq!(
        run(b.h, "collection_rebuild_check", T1 + 9, req.clone()),
        stale
    );
    assert_eq!(run(b.h, "collection_rebuild_switch", T1 + 9, req), stale);
    let again = begin_ok(b.h, T1 + 10);
    assert_eq!(again["restarted"], json!(true), "{again}");
    assert_eq!(bytes_left(&mut b, "secret-sync"), 0);
    switch_ok(b.h, T1 + 11, &again["digest"]);
    assert_eq!(text(&mut b, N3).as_deref(), Some("新值"));
}

/// 不管从哪条路丢掉暂存集合（取消、改收别人的、换回旧库、删 profile），提交之后都立刻做字节层收尾。
#[test]
fn dropping_the_staged_library_always_scrubs_the_files() {
    use crate::store::gen4::scrub::test_fail::ATTEMPTS;
    let scrubbed = |what: &str, f: &mut dyn FnMut()| {
        let before = ATTEMPTS.with(std::cell::Cell::get);
        f();
        assert!(ATTEMPTS.with(std::cell::Cell::get) > before, "{what}");
    };
    let d = device("rbscrub");
    begin_ok(d.h, T1 + 4);
    scrubbed("abort", &mut || {
        run(d.h, "collection_rebuild_abort", T1 + 5, json!({}));
    });
    begin_ok(d.h, T1 + 6);
    let own = info(d.h);
    let id = Id::new_v7(T1 as u64);
    scrubbed("receive", &mut || {
        run(
            d.h,
            "collection_rebuild_receive",
            T1 + 7,
            forged_offer(json!({"collection": id.text(), "dir": rebuilt_dir(&id),
                "supersedes": [{"collection": own["collection"], "dir": own["dir"]}]})),
        );
    });
    let v = begin_ok(d.h, T1 + 8);
    let s = switch_ok(d.h, T1 + 9, &v["digest"]);
    begin_ok(d.h, T1 + 10);
    scrubbed("revert", &mut || {
        run(
            d.h,
            "collection_rebuild_revert",
            T1 + 11,
            json!({"collection": s["retained"]}),
        );
        // 换下来的那份由宿主接着删（写锁之外）。
        run(d.h, "collection_rebuild_sweep", T1 + 11, json!({}));
    });
    begin_ok(d.h, T1 + 12);
    scrubbed("profile_purge", &mut || {
        run(d.h, "profile_purge", T1 + 13, json!({}));
    });
}

/// 核对给的 token：之后没变过就能直接切换；变过（原库或暂存集合）、参数不同就换不过去。
#[test]
fn a_check_token_is_good_only_while_nothing_changed() {
    let d = device("rbtok");
    let v = begin_ok(d.h, T1 + 4);
    let req = |token: &Value| json!({"verified": v["digest"], "token": token});
    let ok = run(
        d.h,
        "collection_rebuild_check",
        T1 + 5,
        json!({"verified": v["digest"]}),
    );
    assert!(ok["token"].is_string(), "{ok}");
    let stale = json!({"switched": false, "reason": "stale"});
    let bad = run(
        d.h,
        "collection_rebuild_check",
        T1 + 5,
        json!({"verified": "00"}),
    );
    assert_eq!(bad, stale);
    let other = json!({"verified": v["digest"], "token": ok["token"], "reviewed": "00"});
    assert_eq!(run(d.h, "collection_rebuild_switch", T1 + 6, other), stale);
    d.write(T1 + 7, N1, "又改");
    assert_eq!(
        run(d.h, "collection_rebuild_switch", T1 + 8, req(&ok["token"])),
        stale
    );
    let v = begin_ok(d.h, T1 + 9);
    let ok = run(
        d.h,
        "collection_rebuild_check",
        T1 + 10,
        json!({"verified": v["digest"]}),
    );
    let req = json!({"verified": v["digest"], "token": ok["token"]});
    let s = run(d.h, "collection_rebuild_switch", T1 + 11, req);
    assert_eq!(s["switched"], json!(true), "{s}");
}

/// 放弃：暂存集合整个没了，原库不变；没有暂存集合时也不报错。
#[test]
fn aborting_drops_only_the_staged_library() {
    let d = device("rbab");
    let old = digest(d.h, P);
    begin_ok(d.h, T1 + 4);
    let v = run(d.h, "collection_rebuild_abort", T1 + 5, json!({}));
    assert_eq!(v, json!({"aborted": true}));
    let v = run(d.h, "collection_rebuild_abort", T1 + 5, json!({}));
    assert_eq!(v, json!({"aborted": false}));
    assert_eq!(digest(d.h, P), old);
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(
        s,
        json!({"staging": null, "retained": [], "superseded": [],
            "turnedAway": [], "leftover": false, "pending": 0, "shared": 0, "review": null})
    );
}

/// 换回：旧集合一行不少，再换回去也行；换回之后旧集合不再算被取代。
#[test]
fn the_original_library_is_kept_and_can_be_restored() {
    let mut d = device("rbrv");
    let old = digest(d.h, P);
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    d.write(T1 + 6, N1, "新库里改的");
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["retained"][0]["collection"], v["source"], "{s}");
    assert_eq!(s["superseded"][0]["collection"], v["source"], "{s}");
    let r = run(
        d.h,
        "collection_rebuild_revert",
        T1 + 7,
        json!({"collection": v["source"]}),
    );
    assert_eq!(r["retained"], v["collection"], "{r}");
    assert_eq!(digest(d.h, P), old);
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["superseded"], json!([]), "{s}");
    run(
        d.h,
        "collection_rebuild_revert",
        T1 + 8,
        json!({"collection": v["collection"]}),
    );
    assert_eq!(text(&mut d, N1).as_deref(), Some("新库里改的"));
}

/// 旧库不能再并进来：换过之后认旧集合、认任何原来那一代的集合都报错，什么都不写；没换过的设备也不能把重建库并进有内容
/// 的旧库；空设备去认重建库是换绑，不留 `Join`。
#[test]
fn the_two_generations_are_never_joined() {
    let d = device("rbjn");
    let source = info(d.h);
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let adopt = |c: &Value, dir: &Value| json!({"collection": c, "dir": dir, "salts": [], "confirmed": true});
    let e = err(
        d.h,
        "collection_adopt",
        T1 + 6,
        adopt(&source["collection"], &source["dir"]),
    );
    assert!(
        e.contains("replaced by a rebuilt library") || e.contains("already bound"),
        "{e}"
    );
    let other = json!("0193a1b2-0000-7000-8000-00000000abcd");
    let e = err(d.h, "collection_adopt", T1 + 6, adopt(&other, &other));
    assert!(e.contains("never joined"), "{e}");
    assert_eq!(info(d.h)["joins"], json!([]));

    // 有内容、没换过的设备。
    let full = device("rbjf");
    let e = err(
        full.h,
        "collection_adopt",
        T1 + 6,
        adopt(&v["collection"], &v["dir"]),
    );
    assert!(e.contains("never joined"), "{e}");
    // 空设备：换绑。
    let empty = Dev::new("rbje");
    let r = run(
        empty.h,
        "collection_adopt",
        T1 + 6,
        adopt(&v["collection"], &v["dir"]),
    );
    assert_eq!(r["outcome"], json!("bound"), "{r}");
    assert_eq!(info(empty.h)["collection"], v["collection"]);
    assert_eq!(info(empty.h)["joins"], json!([]));
}

/// 另一台设备收重建好的库：没确认被取代的不是自己的库就拒绝；收完之前切换不了；本机独有的内容先报数，允许之后才换、旧库
/// 留着；换完两台设备在新集合里照常同步。
#[test]
fn another_device_receives_the_rebuilt_library_without_joining() {
    let mut a = device("rbra");
    let mut b = Dev::new("rbrb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    let v = begin_ok(a.h, T1 + 5);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 6);
    switch_ok(a.h, T1 + 7, &v["digest"]);
    // b 离线期间自己写了一条，没同步出去。
    b.write(T1 + 8, N3, "只在 b");

    let offer = offer_from(a.h, &v);
    let mut foreign = body_of_offer(&v);
    foreign["supersedes"] =
        json!([{"collection": "0193a1b2-0000-7000-8000-00000000abcd", "dir": "x"}]);
    let e = err(
        b.h,
        "collection_rebuild_receive",
        T1 + 9,
        forged_offer(foreign.clone()),
    );
    assert!(e.contains("does not replace"), "{e}");
    let mut tampered = offer.clone();
    tampered["body"] = json!(foreign.to_string());
    let e = err(b.h, "collection_rebuild_receive", T1 + 9, tampered);
    assert!(e.contains("bad signature"), "{e}");
    let r = run(b.h, "collection_rebuild_receive", T1 + 9, offer.clone());
    assert_eq!(r["resumed"], json!(false));
    // 还没收：摘要对不上。
    let s = run(
        b.h,
        "collection_rebuild_switch",
        T1 + 9,
        json!({"verified": v["digest"]}),
    );
    assert_eq!(s["reason"], json!("stale"), "{s}");
    stage_round(&b, &mut new, T1 + 10);
    assert_eq!(digest(b.h, &uid()), v["digest"].as_str().unwrap());
    let s = run(
        b.h,
        "collection_rebuild_switch",
        T1 + 11,
        json!({"verified": v["digest"]}),
    );
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["edits"], json!(1), "{s}");
    assert_eq!(s["untrusted"], json!([]), "a 是 b 信任的设备：{s}");
    assert_eq!(text(&mut b, N3).as_deref(), Some("只在 b"), "还没换");
    let s = run(
        b.h,
        "collection_rebuild_switch",
        T1 + 12,
        json!({"verified": v["digest"], "reviewed": s["review"]}),
    );
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(info(b.h)["collection"], v["collection"]);
    assert_eq!(info(b.h)["joins"], json!([]));
    let kept = run(b.h, "collection_rebuild_state", T1, json!({}));
    let kept = kept["retained"][0]["uid"].as_str().unwrap().to_owned();
    assert!(
        run(b.h, "collection_content", T1, json!({"profile": kept}))["counts"]["edits"]
            .as_i64()
            .unwrap()
            > v["counts"]["edits"].as_i64().unwrap()
    );
    b.write(T1 + 13, N1, "b 在新库里改");
    sync_all(&[&b, &a], &mut new, T1 + 14, Opts::default());
    assert_eq!(text(&mut a, N1).as_deref(), Some("b 在新库里改"));
}

/// 能写同步位置的人放一份「重建好的库」：不认识的钥匙、或旧库里待确认 / 已拒绝的设备，都不能不问用户就换过去；换过去之后它在新库里
/// 还是那个状态，它的删除与清除照样扣着。
#[test]
fn a_library_from_an_untrusted_device_is_not_followed_without_a_review() {
    for (i, known) in [None, Some("pending"), Some("rejected")]
        .into_iter()
        .enumerate()
    {
        let mut b = device(&format!("rbtrb{i}"));
        let m = device(&format!("rbtrm{i}"));
        let mut old = Loc::new();
        if known.is_some() {
            sync_all(&[&b, &m], &mut old, T1 + 4, Opts::default());
        }
        if known == Some("rejected") {
            run(
                b.h,
                "trust",
                T1 + 5,
                json!({"device": m.device(), "trust": false}),
            );
        }
        let v = begin_ok(m.h, T1 + 5);
        let mut new = Loc::new();
        stage_round(&m, &mut new, T1 + 6);
        switch_ok(m.h, T1 + 7, &v["digest"]);
        apply(
            m.h,
            T1 + 8,
            vec![json!({"e": edit("note", N1, "deleted", json!(T1 + 8)), "note": N1})],
        );
        round(&m, &mut new, "loc", T1 + 9, Opts::default());
        let mut body = body_of_offer(&v);
        let own = info(b.h);
        body["supersedes"] = json!([{"collection": own["collection"], "dir": own["dir"]}]);
        let text_ = body.to_string();
        let s = run(m.h, "collection_rebuild_sign", T1, json!({"body": text_}));
        let offer = json!({"body": s["body"], "key": s["key"], "sig": s["sig"]});
        let want = known.unwrap_or("unknown");
        let o = run(b.h, "collection_rebuild_offer", T1, offer.clone());
        assert_eq!(o, json!({"valid": true, "trust": want}));
        run(b.h, "collection_rebuild_receive", T1 + 10, offer);
        stage_round(&b, &mut new, T1 + 11);
        let got = digest(b.h, &uid());
        let r = switch_try(b.h, T1 + 12, &got, None);
        assert_eq!(r["reason"], json!("review"), "{want}: {r}");
        assert_eq!(r["untrusted"][0]["trust"], json!(want), "{r}");
        let again = switch_try(b.h, T1 + 12, &got, Some(&json!("00")));
        assert_eq!(again["reason"], json!("review"), "{again}");
        let done = switch_try(b.h, T1 + 13, &got, Some(&r["review"]));
        assert_eq!(done["switched"], json!(true), "{done}");
        let row = status_row(&b, &m.device());
        let state = if known == Some("rejected") {
            "rejected"
        } else {
            "pending"
        };
        assert_eq!(row["trust"], json!(state), "{row}");
        assert_eq!(row["heldDeletes"], json!(1), "{row}");
        assert_eq!(text(&mut b, N1).as_deref(), Some("一"));
        let gone =
            b.direct(|t, col| Index::new(t, col).value(EntKind::Note, &Key::of(N1), "deleted"));
        assert!(gone.is_none_or(|v| v == "null"), "扣住的删除没有生效");
    }
}

/// 旧库里信任的设备跟到新库之后，已经在新库里的设备照样信任它，不用再确认一遍。
#[test]
fn devices_trusted_before_the_rebuild_stay_trusted_after_it() {
    let a = device("rbkta");
    let b = Dev::new("rbktb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    trust_everyone(&a, T1 + 5);
    let v = begin_ok(a.h, T1 + 6);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    switch_ok(a.h, T1 + 8, &v["digest"]);
    run(
        b.h,
        "collection_rebuild_receive",
        T1 + 9,
        offer_from(a.h, &v),
    );
    stage_round(&b, &mut new, T1 + 10);
    switch_ok(b.h, T1 + 11, &v["digest"]);
    b.write(T1 + 12, N3, "b 的");
    sync_all(&[&b, &a], &mut new, T1 + 13, Opts::default());
    let row = status_row(&a, &b.device());
    assert!(row.get("trust").is_none(), "{row}");
}

/// 用户的确认只对看过的那一份算数：之后本机又多了独有的内容就得重新看。
#[test]
fn a_review_covers_only_what_was_shown() {
    let a = device("rbrva");
    let b = Dev::new("rbrvb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    let v = begin_ok(a.h, T1 + 5);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 6);
    switch_ok(a.h, T1 + 7, &v["digest"]);
    b.write(T1 + 8, N3, "只在 b");
    run(
        b.h,
        "collection_rebuild_receive",
        T1 + 9,
        offer_from(a.h, &v),
    );
    stage_round(&b, &mut new, T1 + 10);
    let want = v["digest"].as_str().unwrap();
    let first = switch_try(b.h, T1 + 11, want, None);
    b.write(T1 + 12, N1, "又一条");
    let second = switch_try(b.h, T1 + 13, want, Some(&first["review"]));
    assert_eq!(second["reason"], json!("review"), "{second}");
    assert_ne!(second["review"], first["review"]);
    let done = switch_try(b.h, T1 + 14, want, Some(&second["review"]));
    assert_eq!(done["switched"], json!(true), "{done}");
}

/// 两台设备同时重建同一份库：先看到对方那份的一台改收对方的，自己没发布完的那份丢掉；两边落在同一个集合里。
#[test]
fn when_two_devices_rebuild_at_once_one_follows_the_other() {
    let a = device("rb2a");
    let b = Dev::new("rb2b");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    let va = begin_ok(a.h, T1 + 5);
    let vb = begin_ok(b.h, T1 + 5);
    assert_ne!(va["collection"], vb["collection"]);
    assert_eq!(va["digest"], vb["digest"], "同一份内容，摘要相同");
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 6);
    switch_ok(a.h, T1 + 7, &va["digest"]);
    let r = run(
        b.h,
        "collection_rebuild_receive",
        T1 + 8,
        offer_from(a.h, &va),
    );
    assert_eq!(r["resumed"], json!(false), "换掉了自己那份");
    stage_round(&b, &mut new, T1 + 9);
    switch_ok(b.h, T1 + 10, &va["digest"]);
    assert_eq!(info(a.h)["collection"], info(b.h)["collection"]);
}

/// 两台都换完了才看到对方：目录名大的一边跟到小的那边，反方向拒绝；跟完两边是同一个集合，被放弃的那份也保留着。
#[test]
fn when_both_have_switched_the_larger_directory_follows() {
    let mut a = device("rb3a");
    let mut b = Dev::new("rb3b");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    trust_everyone(&a, T1 + 5);
    let va = begin_ok(a.h, T1 + 5);
    let vb = begin_ok(b.h, T1 + 6);
    let mut new = Loc::new();
    let mut other = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    stage_round(&b, &mut other, T1 + 7);
    switch_ok(a.h, T1 + 8, &va["digest"]);
    switch_ok(b.h, T1 + 8, &vb["digest"]);
    let a_first = va["dir"].as_str() < vb["dir"].as_str();
    let (win, lose, vw, vl, loc) = if a_first {
        (&mut a, &mut b, &va, &vb, &mut new)
    } else {
        (&mut b, &mut a, &vb, &va, &mut other)
    };
    let e = err(
        win.h,
        "collection_rebuild_receive",
        T1 + 9,
        offer_from(lose.h, vl),
    );
    assert!(e.contains("does not replace"), "{e}");
    run(
        lose.h,
        "collection_rebuild_receive",
        T1 + 9,
        offer_from(win.h, vw),
    );
    stage_round(lose, loc, T1 + 10);
    switch_ok(lose.h, T1 + 11, &vw["digest"]);
    assert_eq!(info(win.h)["collection"], info(lose.h)["collection"]);
    let s = run(lose.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["retained"].as_array().unwrap().len(), 2, "{s}");
    lose.write(T1 + 12, N1, "跟过来之后");
    sync_all(&[lose, win], loc, T1 + 13, Opts::default());
    assert_eq!(text(win, N1).as_deref(), Some("跟过来之后"));
}

/// 删 profile 时暂存 / 保留的集合一起删；库里什么都不剩。
#[test]
fn purging_the_profile_removes_its_kept_libraries() {
    let mut d = device("rbpp");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    begin_ok(d.h, T1 + 6);
    run(d.h, "profile_purge", T1 + 7, json!({}));
    ffsrs_store_close(d.h);
    let left: (i64, i64) = {
        let c =
            rusqlite::Connection::open(d.dir.0.join(crate::store::gen4::files::GEN4_FILE)).unwrap();
        c.query_row(
            "SELECT (SELECT COUNT(*) FROM collections), (SELECT COUNT(*) FROM ops)",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap()
    };
    d.h = open(&d.dir.0, 0).unwrap();
    assert_eq!(left, (0, 0));
}

/// 重建过的库可以再重建一次；再上一代、上上一代都算被取代。
#[test]
fn a_rebuilt_library_can_be_rebuilt_again() {
    let d = device("rbag");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let w = begin_ok(d.h, T1 + 6);
    let ids: Vec<&Value> = w["supersedes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| &s["collection"])
        .collect();
    assert!(
        ids.contains(&&v["source"]) && ids.contains(&&v["collection"]),
        "{w}"
    );
    let s = switch_ok(d.h, T1 + 7, &w["digest"]);
    assert_eq!(s["collection"], w["collection"]);
}

/// 两台互相信任、同步过的设备；[a] 重建并切换完，段在返回的位置上。
fn two_with_a_rebuilt(tag: &str, prepare: impl FnOnce(&Dev)) -> (Dev, Dev, Value, Loc) {
    two_devices(tag, true, prepare)
}

/// [two_with_a_rebuilt]；[trusting] = a 信不信任 b（b 是空着加入的，总是信任 a）。
fn two_devices(tag: &str, trusting: bool, prepare: impl FnOnce(&Dev)) -> (Dev, Dev, Value, Loc) {
    let a = device(&format!("{tag}a"));
    prepare(&a);
    let b = Dev::new(&format!("{tag}b"));
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    if trusting {
        trust_everyone(&a, T1 + 5);
    }
    let v = begin_ok(a.h, T1 + 6);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    switch_ok(a.h, T1 + 8, &v["digest"]);
    (a, b, v, new)
}

/// [b] 收下 [a] 重建好的那份（不切换）；返回收到的摘要。
fn receive_all(a: &Dev, b: &Dev, v: &Value, new: &mut Loc, now: i64) -> String {
    run(b.h, "collection_rebuild_receive", now, offer_from(a.h, v));
    stage_round(b, new, now + 1);
    digest(b.h, &uid())
}

/// 对方重建之后本机才彻底清除的：跟过去时新库里照样没有它，原文一个字节都不回来，对方同步后也清掉。
#[test]
fn a_purge_after_the_other_device_rebuilt_is_carried_into_its_library() {
    let (mut a, mut b, v, mut new) =
        two_with_a_rebuilt("rbca", |a| a.write(T1 + 3, N3, "secret-carry"));
    assert_eq!(text(&mut b, N3).as_deref(), Some("secret-carry"));
    purge(b.h, T1 + 20, false);
    assert_eq!(bytes_left(&mut b, "secret-carry"), 0);
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["switched"], json!(true), "没有别的差异，不用问：{s}");
    assert_eq!(s["carriedPurges"], json!(1), "{s}");
    assert_eq!(text(&mut b, N3), None);
    assert_eq!(bytes_left(&mut b, "secret-carry"), 0);
    sync_all(&[&b, &a], &mut new, T1 + 24, Opts::default());
    assert_eq!(text(&mut a, N3), None);
    b.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        Ok(())
    });
}

/// 核对给了 token 之后又清除：token 作废；重来一遍照样补清。
#[test]
fn a_purge_between_the_check_and_the_switch_is_not_missed() {
    let (a, mut b, v, mut new) = two_with_a_rebuilt("rbcb", |a| a.write(T1 + 3, N3, "secret-late"));
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let c = run(
        b.h,
        "collection_rebuild_check",
        T1 + 23,
        json!({"verified": got}),
    );
    purge(b.h, T1 + 24, false);
    let s = run(
        b.h,
        "collection_rebuild_switch",
        T1 + 25,
        json!({"verified": got, "token": c["token"]}),
    );
    assert_eq!(s["reason"], json!("stale"), "{s}");
    stage_round(&b, &mut new, T1 + 26);
    let got = digest(b.h, &uid());
    let s = switch_try(b.h, T1 + 27, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(text(&mut b, N3), None);
    assert_eq!(bytes_left(&mut b, "secret-late"), 0);
}

/// 清掉的查词不跟着重建库回来（它的清除只点名旧集合里的操作号）。
#[test]
fn purged_lookups_do_not_come_back_with_a_rebuilt_library() {
    let (a, b, v, mut new) = two_with_a_rebuilt("rbcl", |_| {});
    run(
        b.h,
        "purge",
        T1 + 20,
        json!({"kind": "lookup", "scope": "all"}),
    );
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
    let c = run(b.h, "collection_content", T1, json!({}));
    assert_eq!(c["counts"]["lookups"], json!(0), "{c}");
}

/// 清除之后又写过的：新库里那份分不出新旧（时刻不可信：这里改写用的还是更早的时刻），先给用户看过，再换成现在的内容；清掉的
/// 那份原文不回来。
#[test]
fn a_note_rewritten_after_its_purge_keeps_only_the_new_text() {
    let (a, mut b, v, mut new) =
        two_with_a_rebuilt("rbcw", |a| a.write(T1 + 3, N3, "secret-first"));
    purge(b.h, T1 + 1, false);
    b.write(T1 + 1, N3, "second");
    let got = receive_all(&a, &b, &v, &mut new, T1 + 22);
    let s = switch_try(b.h, T1 + 24, &got, None);
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["rewritten"], json!(1), "{s}");
    let s = switch_try(b.h, T1 + 25, &got, Some(&s["review"]));
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(text(&mut b, N3).as_deref(), Some("second"));
    assert_eq!(bytes_left(&mut b, "secret-first"), 0);
}

/// 反过来，对方在重建库里清除之后又写过：留作旧库的这份里也没有清除之前的原文；清除与改写在同一轮里收到也一样。
#[test]
fn a_purge_and_rewrite_from_a_trusted_device_reach_the_kept_library() {
    let (a, mut b, v, mut new) = two_with_a_rebuilt("rbkw", |a| {
        a.write(T1 + 2, N2, "secret-two");
        a.write(T1 + 3, N3, "secret-three");
    });
    purge(a.h, T1 + 9, false);
    a.write(T1 + 10, N3, "third");
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["missing"]["rewritten"], json!(1), "{s}");
    let s = switch_try(b.h, T1 + 24, &got, Some(&s["review"]));
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(text(&mut b, N3).as_deref(), Some("third"));
    assert_eq!(bytes_left(&mut b, "secret-three"), 0);
    run(
        a.h,
        "purge",
        T1 + 30,
        json!({"kind": "note", "entities": [N2]}),
    );
    a.write(T1 + 31, N2, "second");
    sync_all(&[&a, &b], &mut new, T1 + 32, Opts::default());
    assert_eq!(text(&mut b, N2).as_deref(), Some("second"));
    assert_eq!(bytes_left(&mut b, "secret-two"), 0, "保留的旧库里也没有了");
    let s = run(b.h, "collection_rebuild_state", T1, json!({}));
    let kept = json!({"profile": s["retained"][0]["uid"]});
    let kept = run(b.h, "collection_content", T1, kept);
    let mine = run(b.h, "collection_content", T1, json!({}));
    assert_eq!(
        kept["counts"], mine["counts"],
        "旧库里换成了现在的内容，没丢笔记"
    );
}

/// 本机拿掉的标签在对方的库里还在：不能不问就回来。
#[test]
fn a_removed_tag_that_would_come_back_needs_a_review() {
    let tags = |v: Value| json!({"e": edit("note", N1, "tags", v), "note": N1});
    let (a, b, v, mut new) = two_with_a_rebuilt("rbct", |a| {
        apply(a.h, T1 + 3, vec![tags(json!(["x", "y"]))])
    });
    apply(b.h, T1 + 20, vec![tags(json!(["x"]))]);
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["returning"], json!(1), "{s}");
    let s = switch_try(b.h, T1 + 24, &got, Some(&s["review"]));
    assert_eq!(s["switched"], json!(true), "{s}");
}

/// 对方在重建之后新加的标签不算要问的。
#[test]
fn a_tag_added_after_the_rebuild_needs_no_review() {
    let (a, b, v, mut new) = two_with_a_rebuilt("rbcn", |_| {});
    apply(
        a.h,
        T1 + 9,
        vec![json!({"e": edit("note", N1, "tags", json!(["new"])), "note": N1})],
    );
    round(&a, &mut new, "loc", T1 + 10, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
}

/// 确认的是那几条内容，不是条数：条数一样、内容换了要重新看。
#[test]
fn a_review_is_bound_to_the_contents_not_the_counts() {
    let (a, b, v, mut new) = two_with_a_rebuilt("rbcc", |_| {});
    b.write(T1 + 20, N1, "甲");
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let first = switch_try(b.h, T1 + 23, &got, None);
    b.write(T1 + 24, N1, "乙");
    let second = switch_try(b.h, T1 + 25, &got, Some(&first["review"]));
    assert_eq!(second["reason"], json!("review"), "{second}");
    assert_eq!(second["missing"], first["missing"]);
    assert_ne!(second["review"], first["review"]);
}

/// 对方在重建库里清掉的：跟过去时留作旧库的这份里也清掉；跟过去之后再收到的清除也一样。
#[test]
fn purges_from_a_trusted_device_reach_the_kept_library() {
    let (a, mut b, v, mut new) = two_with_a_rebuilt("rbck", |a| {
        a.write(T1 + 2, N2, "secret-two");
        a.write(T1 + 3, N3, "secret-three");
    });
    purge(a.h, T1 + 9, false);
    round(&a, &mut new, "loc", T1 + 10, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(bytes_left(&mut b, "secret-three"), 0);
    assert!(bytes_left(&mut b, "secret-two") > 0);
    run(
        a.h,
        "purge",
        T1 + 30,
        json!({"kind": "note", "entities": [N2]}),
    );
    sync_all(&[&a, &b], &mut new, T1 + 31, Opts::default());
    assert_eq!(text(&mut b, N2), None);
    assert_eq!(bytes_left(&mut b, "secret-two"), 0, "保留的旧库里也没有了");
}

/// 不信任的设备的清除扣着：碰不到保留的旧库。
#[test]
fn a_held_purge_does_not_touch_the_kept_library() {
    let (mut a, b, v, mut new) = two_devices("rbch", false, |a| a.write(T1 + 3, N3, "secret-held"));
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    switch_ok(b.h, T1 + 23, &json!(got));
    sync_all(&[&b, &a], &mut new, T1 + 24, Opts::default());
    let before = bytes_left(&mut a, "secret-held");
    purge(b.h, T1 + 26, true);
    sync_all(&[&b, &a], &mut new, T1 + 27, Opts::default());
    assert_eq!(text(&mut a, N3).as_deref(), Some("secret-held"));
    assert_eq!(bytes_left(&mut a, "secret-held"), before);
}

/// 换回旧库是用户的决定：位置上那份清单（本机自己签的、受信的）不能再把他请回去，删掉那份新库之后也一样；照旧库另建一份时，
/// 放弃的那份算被取代，跟着它的设备由此跟过来。
#[test]
fn going_back_is_remembered_until_the_user_decides_again() {
    let d = device("rbdl");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let offer = offer_from(d.h, &v);
    let back = json!({"collection": v["source"]});
    run(d.h, "collection_rebuild_revert", T1 + 6, back.clone());
    let state = || run(d.h, "collection_rebuild_state", T1, json!({}));
    let away = |s: &Value| {
        s["turnedAway"]
            .as_array()
            .unwrap()
            .contains(&v["collection"])
    };
    let s = state();
    assert!(away(&s), "{s}");
    assert_eq!(s["superseded"], json!([]), "{s}");
    let e = err(d.h, "collection_rebuild_receive", T1 + 7, offer.clone());
    assert!(e.contains("turned down"), "{e}");
    // 反悔：取代关系照旧恢复，再换回来又记上。
    run(
        d.h,
        "collection_rebuild_revert",
        T1 + 8,
        json!({"collection": v["collection"]}),
    );
    let s = state();
    assert_eq!(s["superseded"][0]["collection"], v["source"], "{s}");
    assert_eq!(s["superseded"][0]["by"]["collection"], v["collection"]);
    run(d.h, "collection_rebuild_revert", T1 + 9, back);
    run(
        d.h,
        "collection_rebuild_discard",
        T1 + 10,
        json!({"collections": [v["collection"]]}),
    );
    assert!(away(&state()), "删掉那份新库不等于又想要它");
    let e = err(d.h, "collection_rebuild_receive", T1 + 11, offer);
    assert!(e.contains("turned down"), "{e}");
    // 本机照样能重建，新的这份也取代放弃的那份。
    let w = begin_ok(d.h, T1 + 12);
    let ids: Vec<&Value> = w["supersedes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| &s["collection"])
        .collect();
    assert!(ids.contains(&&v["collection"]), "{w}");
    switch_ok(d.h, T1 + 13, &w["digest"]);
    let s = state();
    assert!(
        s["superseded"]
            .as_array()
            .unwrap()
            .iter()
            .any(|m| m["collection"] == v["collection"]),
        "{s}"
    );
}

/// 收到一半：状态里带着那份签过名的清单，宿主照它接着收，不用从头来。
#[test]
fn a_half_received_library_can_be_continued_from_the_state() {
    let (a, b, v, mut new) = two_with_a_rebuilt("rbhr", |_| {});
    let offer = offer_from(a.h, &v);
    run(b.h, "collection_rebuild_receive", T1 + 20, offer.clone());
    stage_round(&b, &mut new, T1 + 21);
    let s = run(b.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["staging"]["offer"], offer, "{s}");
    let r = run(
        b.h,
        "collection_rebuild_receive",
        T1 + 22,
        s["staging"]["offer"].clone(),
    );
    assert_eq!(r["resumed"], json!(true), "{r}");
    switch_ok(b.h, T1 + 23, &v["digest"]);
}

/// 删一份集合分成许多小事务：段间别的写入照常落库；删到一半停下，谁都看不见剩下的，之后接着删得干干净净。
#[test]
fn a_library_is_deleted_in_slices_and_can_be_continued() {
    let mut d = device("rbsl");
    d.write(T1 + 3, N3, "secret-slice");
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    let one = json!({"collections": [v["source"]]});
    // 第一段之后进程没了。
    let mut left = 1;
    hooked(move || {
        left -= 1;
        if left == 0 {
            Err("stopped".to_owned())
        } else {
            Ok(())
        }
    });
    let e = err(d.h, "collection_rebuild_discard", T1 + 6, one);
    assert!(e.contains("stopped"), "{e}");
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(
        (&s["leftover"], &s["retained"]),
        (&json!(true), &json!([])),
        "{s}"
    );
    assert_eq!(digest(d.h, P), v["digest"].as_str().unwrap());
    assert_eq!(run(d.h, "profile_uids", T1, json!({}))["uids"], json!([P]));
    // 接着删，段间照常写。
    let slices = std::rc::Rc::new(std::cell::Cell::new(0));
    let (n, h) = (slices.clone(), d.h);
    hooked(move || {
        n.set(n.get() + 1);
        if n.get() == 1 {
            apply(
                h,
                T1 + 7,
                vec![json!({"e": edit("note", N1, "f/fa", json!("删的途中")), "note": N1})],
            );
        }
        Ok(())
    });
    run(d.h, "collection_rebuild_sweep", T1 + 7, json!({}));
    unhook();
    assert!(slices.get() > 1, "{}", slices.get());
    assert_eq!(text(&mut d, N1).as_deref(), Some("删的途中"));
    let s = run(d.h, "collection_rebuild_state", T1, json!({}));
    assert_eq!(s["leftover"], json!(false), "{s}");
    assert_eq!(bytes_left(&mut d, "secret-slice"), 1, "只剩现在的库那份");
    let (cols, stray) = d.direct(|t, col| {
        let n = |q: &str| -> Result<i64, String> {
            t.conn().query_row(q, [col], |r| r.get(0)).map_err(|e| e.to_string())
        };
        Ok((
            n("SELECT COUNT(*) FROM collections WHERE ?1 = ?1")?,
            n("SELECT (SELECT COUNT(*) FROM devs WHERE col != ?1) \
               + (SELECT COUNT(*) FROM reg_ix WHERE col != ?1) \
               + (SELECT COUNT(*) FROM notes WHERE col != ?1) \
               + (SELECT COUNT(*) FROM dg_dirty WHERE col != ?1) \
               + (SELECT COUNT(*) FROM ops o WHERE NOT EXISTS (SELECT 1 FROM devs d WHERE d.dev = o.k >> 40))")?,
        ))
    });
    assert_eq!((cols, stray), (1, 0));
}

/// 重建之前的 `.fushisrs` 备份：旧库删掉之后，它能导进一个新 profile，整份都在；现在的库一行不动，清掉过的也不回来。导回现在
/// 的库则照样拒绝。
#[test]
fn a_backup_from_before_the_rebuild_imports_into_a_new_profile() {
    use crate::store::gen4::cmd::dispatch_tests::cfg;
    use crate::store::gen4::cmd::fushisrs_tests::{export_to, import_path, manifest, try_g4};
    const Q: &str = "0193a1b2-0000-7000-8000-00000000f00d";
    let mut d = device("rbbk");
    d.write(T1 + 3, N3, "secret-backup");
    let work = crate::store::sync2::tests::tempdir::new("rbbk-work");
    let (exp, path) = export_to(d.h, P, &work.0);
    let v = begin_ok(d.h, T1 + 4);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    purge(d.h, T1 + 6, true);
    run(
        d.h,
        "collection_rebuild_discard",
        T1 + 7,
        json!({"collections": [v["source"]]}),
    );
    let now = digest(d.h, P);
    let ask = json!({"manifest": manifest(&exp), "confirmed": true});
    let e = import_path(d.h, P, &path, ask.clone()).unwrap_err();
    assert!(e.contains("replaced by a rebuilt library"), "{e}");
    // 新 profile 已经有自己的空集合（开过一次），或还没有。
    try_g4(d.h, Q, "identity", json!({})).unwrap();
    try_g4(d.h, Q, "cache_config_set", json!({"caches": cfg()})).unwrap();
    import_path(d.h, Q, &path, ask).unwrap();
    assert_eq!(digest(d.h, Q), v["digest"].as_str().unwrap());
    assert_eq!(digest(d.h, P), now);
    assert_eq!(text(&mut d, N3), None);
    // 两个 profile 之后互不相干：新的那个不会又被请去跟现在这份。
    let s = run(d.h, "collection_rebuild_state", T1, json!({"profile": Q}));
    assert!(
        s["turnedAway"]
            .as_array()
            .unwrap()
            .contains(&v["collection"]),
        "{s}"
    );
}

/// 备份里写的笔记数不把暂存 / 保留的副本算进去。
#[test]
fn staged_and_kept_copies_are_not_counted_as_notes() {
    let d = device("rbnc");
    let count = || run(d.h, "read_lib", T1, json!({"q": "user_note_count"}))["n"].clone();
    let before = count();
    let v = begin_ok(d.h, T1 + 4);
    assert_eq!(count(), before);
    switch_ok(d.h, T1 + 5, &v["digest"]);
    assert_eq!(count(), before);
}

// ---------------------------------------------------------------------- 彻底清除的矩阵

/// 内容此刻在哪一份里。
#[derive(Clone, Copy, Debug, PartialEq)]
enum Held {
    /// 本机自己建的暂存。
    Built,
    /// 收下的暂存，清的时候什么都还没收到 / 已经收齐。
    Receiving,
    Received,
    /// 保留的旧库。
    Kept,
    /// 等着删的。
    Trash,
}

/// 清完之后。
#[derive(Clone, Copy, Debug, PartialEq)]
enum After {
    Gone,
    /// 又写了，与清掉之前最后的样子不同 / 相同（历史里都有要清的原文）。
    Rewritten,
    Same,
}

const SECRET: &str = "secret-history";
/// 重建之前就清过、两台都见过的两条：一条清完就没有了、重建之后才重新加回来，一条清完又写过、重建之后接着改。它们之后新写的内容
/// 哪一格里都不能被那次清除带走。
const N8: &str = "0193a1b2-0000-7000-8000-0000000000e8";
const N9: &str = "0193a1b2-0000-7000-8000-0000000000e9";

fn purge_notes(h: H, now: i64, notes: &[&str]) {
    run(h, "purge", now, json!({"kind": "note", "entities": notes}));
}

/// 重建之后（在重建的那台现在的库里）新写的。
fn write_anew(d: &Dev, now: i64) {
    d.write(now, N8, "added-again");
    d.write(now, N9, "edited-later");
}
const LAST: &str = "last-text";

/// 清掉 [N3] 与全部查词；[after] 要写的话再写。
fn erase(d: &Dev, now: i64, kept: bool, after: After) {
    for req in [
        json!({"kind": "note", "entities": [N3], "kept": kept}),
        json!({"kind": "lookup", "scope": "all", "kept": kept}),
    ] {
        run(d.h, "purge", now, req);
    }
    match after {
        After::Gone => {}
        After::Rewritten => d.write(now + 1, N3, "fresh"),
        After::Same => d.write(now + 1, N3, LAST),
    }
}

/// 换过去；要看的看过就确认。返回看过的数目。
fn switch_reviewed(d: &Dev, now: i64, verified: &str) -> Value {
    let mut s = switch_try(d.h, now, verified, None);
    if s["reason"] == json!("review") {
        let seen = s["missing"].clone();
        s = switch_try(d.h, now + 1, verified, Some(&s["review"]));
        assert_eq!(s["switched"], json!(true), "{s}");
        return seen;
    }
    assert_eq!(s["switched"], json!(true), "{s}");
    Value::Null
}

/// 彻底清除 × 内容在哪一份里 × 清完之后 × 谁清的 × 中途断没断 × 重建之前清没清过：最后本机哪个集合里都没有清掉的原文（历史操作里也没有）、没有清掉的
/// 查词，现在的库里是清除之后的样子，增量 == 重建；反过来，清除之后新写的（[N3] 清完再写的、[N8] / [N9]）同步之后两台都还在。
mod a_purge_reaches_every_copy_in_every_state {
    use super::*;

    fn every_cell(held: Held) {
        for after in [After::Gone, After::Rewritten, After::Same] {
            for synced in [false, true] {
                for crash in [false, true] {
                    for before in [false, true] {
                        let cell = format!(
                            "{held:?} {after:?} synced={synced} crash={crash} before={before}"
                        );
                        eprintln!("[matrix] {cell}");
                        purge_cell(held, after, (synced, crash, before), &cell);
                    }
                }
            }
        }
    }

    #[test]
    fn built() {
        every_cell(Held::Built);
    }

    #[test]
    fn receiving() {
        every_cell(Held::Receiving);
    }

    #[test]
    fn received() {
        every_cell(Held::Received);
    }

    #[test]
    fn kept() {
        every_cell(Held::Kept);
    }

    #[test]
    fn trash() {
        every_cell(Held::Trash);
    }
}

fn purge_cell(held: Held, after: After, how: (bool, bool, bool), cell: &str) {
    let (synced, crash, before) = how;
    // b 是要查的那台，a 是同步过来清除的那台；互相信任。
    let a = device("rbma");
    if before {
        // 重建之前就清过、又写过：带进重建库的是写的那些。
        a.write(T1 + 1, N3, "first");
        purge(a.h, T1 + 2, false);
    }
    a.write(T1 + 3, N3, SECRET);
    a.write(T1 + 4, N3, LAST);
    a.write(T1 + 3, N8, "old-eight");
    a.write(T1 + 3, N9, "old-nine");
    let mut b = Dev::new("rbmb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 5, Opts::default());
    trust_everyone(&a, T1 + 6);
    purge_notes(a.h, T1 + 7, &[N8, N9]);
    a.write(T1 + 8, N9, "between");
    sync_all(&[&a, &b], &mut old, T1 + 9, Opts::default());
    let mut new = Loc::new();
    let mut unclear = 0;
    let die = |n: i32| {
        let mut left = n;
        hooked(move || {
            left -= 1;
            if left == 0 {
                Err("stopped".to_owned())
            } else {
                Ok(())
            }
        });
    };
    match held {
        Held::Built => {
            if crash {
                die(2);
                err(b.h, "collection_rebuild_begin", T1 + 10, json!({}));
                unhook();
            } else {
                begin_ok(b.h, T1 + 10);
            }
            if synced {
                erase(&a, T1 + 11, false, after);
                sync_all(&[&a, &b], &mut old, T1 + 13, Opts::default());
            } else {
                erase(&b, T1 + 11, false, after);
            }
            let v = begin_ok(b.h, T1 + 14);
            stage_round(&b, &mut new, T1 + 14);
            switch_ok(b.h, T1 + 15, &v["digest"]);
            write_anew(&b, T1 + 16);
            // 另一台跟过来：两边都得是同一个样子。
            let got = receive_all(&b, &a, &v, &mut new, T1 + 17);
            switch_reviewed(&a, T1 + 19, &got);
        }
        Held::Receiving | Held::Received => {
            let v = begin_ok(a.h, T1 + 10);
            stage_round(&a, &mut new, T1 + 11);
            switch_ok(a.h, T1 + 12, &v["digest"]);
            // 重新加回来的已经在位置上，接着改的切换之后才到。
            a.write(T1 + 12, N8, "added-again");
            round(&a, &mut new, "loc", T1 + 12, Opts::default());
            a.write(T1 + 13, N9, "edited-later");
            run(
                b.h,
                "collection_rebuild_receive",
                T1 + 13,
                offer_from(a.h, &v),
            );
            if held == Held::Received {
                stage_round(&b, &mut new, T1 + 14);
            }
            if synced {
                erase(&a, T1 + 15, false, after);
                round(&a, &mut new, "loc", T1 + 17, Opts::default());
            } else {
                erase(&b, T1 + 15, false, after);
            }
            if crash {
                // 收到一半停下，照状态里的清单接着收。
                let s = run(b.h, "collection_rebuild_state", T1, json!({}));
                let offer = s["staging"]["offer"].clone();
                run(b.h, "collection_rebuild_receive", T1 + 18, offer);
            }
            stage_round(&b, &mut new, T1 + 19);
            let seen = switch_reviewed(&b, T1 + 20, &digest(b.h, &uid()));
            if held == Held::Receiving && synced {
                // 对方清掉的查词到这里时已经是空洞，说不出是哪条：不猜着删，算本机独有的给用户看，留在保留的旧库里。
                assert_eq!(seen["lookups"], json!(1), "{cell}: {seen}");
                unclear = 1;
            }
        }
        Held::Kept | Held::Trash => {
            let v = begin_ok(b.h, T1 + 10);
            stage_round(&b, &mut new, T1 + 11);
            switch_ok(b.h, T1 + 12, &v["digest"]);
            let got = receive_all(&b, &a, &v, &mut new, T1 + 13);
            switch_reviewed(&a, T1 + 15, &got);
            write_anew(&b, T1 + 16);
            sync_all(&[&a, &b], &mut new, T1 + 17, Opts::default());
            let one = json!({"collections": [v["source"]]});
            let trash = held == Held::Trash;
            if trash && crash {
                die(1);
                err(b.h, "collection_rebuild_discard", T1 + 18, one.clone());
                unhook();
                let id = run(b.h, "identity", T1 + 18, json!({}));
                assert_eq!(id["leftover"], json!(true), "{cell}");
            }
            if synced {
                erase(&a, T1 + 19, false, after);
                sync_all(&[&a, &b], &mut new, T1 + 21, Opts::default());
            } else {
                erase(&b, T1 + 19, true, after);
            }
            if trash {
                if crash {
                    run(b.h, "collection_rebuild_sweep", T1 + 22, json!({}));
                } else {
                    run(b.h, "collection_rebuild_discard", T1 + 22, one);
                }
                let id = run(b.h, "identity", T1 + 23, json!({}));
                assert_eq!(id.get("leftover"), None, "{cell}");
            }
        }
    }
    let want = match after {
        After::Gone => None,
        After::Rewritten => Some("fresh"),
        After::Same => Some(LAST),
    };
    assert_eq!(text(&mut b, N3).as_deref(), want, "{cell}");
    sync_all(&[&a, &b], &mut new, T1 + 30, Opts::default());
    let mut a = a;
    for (who, d) in [("a", &mut a), ("b", &mut b)] {
        assert_eq!(text(d, N3).as_deref(), want, "{cell} {who}");
        assert_eq!(
            text(d, N8).as_deref(),
            Some("added-again"),
            "{cell} {who}：重新加回来的还在"
        );
        assert_eq!(
            text(d, N9).as_deref(),
            Some("edited-later"),
            "{cell} {who}：接着改的还在"
        );
    }
    assert_eq!(bytes_left(&mut b, SECRET), 0, "{cell}");
    assert_eq!(
        text(&mut b, N1).as_deref(),
        Some("一"),
        "{cell}：别的笔记还在"
    );
    let lookups = b.direct(|t, col| {
        assert_rebuild_is_identity(t, col);
        t.conn()
            .query_row("SELECT COUNT(*) FROM lookup_ix", [], |r| r.get::<_, i64>(0))
            .map_err(|e| e.to_string())
    });
    assert_eq!(lookups, unclear, "{cell}");
}

/// 两边各清过、又各写过：哪边都没有要清的原文，谁的新内容都不悄悄丢——先给用户看，本机的留在保留的旧库里。
#[test]
fn contents_written_after_both_sides_purged_are_never_dropped_silently() {
    for (mine, theirs) in [(true, false), (false, true), (true, true)] {
        let (a, mut b, v, mut new) = two_with_a_rebuilt("rbbp", |a| a.write(T1 + 3, N3, SECRET));
        purge(a.h, T1 + 9, false);
        if theirs {
            a.write(T1 + 10, N3, "their-new");
        }
        round(&a, &mut new, "loc", T1 + 11, Opts::default());
        purge(b.h, T1 + 12, false);
        if mine {
            b.write(T1 + 13, N3, "my-new");
        }
        let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
        let s = switch_try(b.h, T1 + 23, &got, None);
        assert_eq!(s["reason"], json!("review"), "{mine} {theirs}: {s}");
        if !mine {
            assert_eq!(s["missing"]["returning"], json!(1), "{s}");
        }
        let s = switch_try(b.h, T1 + 24, &got, Some(&s["review"]));
        assert_eq!(s["switched"], json!(true), "{s}");
        assert_eq!(text(&mut b, N3).as_deref(), theirs.then_some("their-new"));
        assert_eq!(bytes_left(&mut b, SECRET), 0);
        assert_eq!(bytes_left(&mut b, "my-new") > 0, mine);
    }
}

/// 重建之前就清过、又写过的笔记：写的内容带进了重建库，在那里再清一次，跟过去的设备留着的旧库里也要清掉——不能因为旧库自己清过
/// 就当它是干净的。
#[test]
fn a_note_purged_and_rewritten_before_the_rebuild_is_cleared_from_the_kept_library() {
    for after in [After::Gone, After::Rewritten] {
        let (a, mut b, v, mut new) = two_with_a_rebuilt("rbpb", |a| {
            a.write(T1 + 2, N3, "first");
            purge(a.h, T1 + 3, false);
            a.write(T1 + 3, N3, SECRET);
        });
        assert_eq!(text(&mut b, N3).as_deref(), Some(SECRET));
        purge(a.h, T1 + 9, false);
        if after == After::Rewritten {
            a.write(T1 + 10, N3, "fresh");
        }
        round(&a, &mut new, "loc", T1 + 11, Opts::default());
        let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
        let seen = switch_reviewed(&b, T1 + 23, &got);
        assert_eq!(seen.is_null(), after == After::Gone, "{seen}");
        assert_eq!(bytes_left(&mut b, SECRET), 0, "{after:?}");
        // 自己重建、自己再清也一样（保留的旧库里清过又写过）。
        let mut a = a;
        run(
            a.h,
            "purge",
            T1 + 30,
            json!({"kind": "note", "entities": [N3], "kept": true}),
        );
        assert_eq!(bytes_left(&mut a, SECRET), 0, "{after:?}");
    }
}

/// 对方在重建库里清掉的、本机在重建之后又改过：对方没见过那次修改，先给用户看过才清。
#[test]
fn an_edit_the_purging_device_never_saw_is_shown_before_it_is_cleared() {
    let (a, mut b, v, mut new) = two_with_a_rebuilt("rbue", |a| a.write(T1 + 3, N3, SECRET));
    b.write(T1 + 9, N3, "edited-here");
    purge(a.h, T1 + 10, false);
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 21);
    let s = switch_try(b.h, T1 + 23, &got, None);
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["rewritten"], json!(1), "{s}");
    let s = switch_try(b.h, T1 + 24, &got, Some(&s["review"]));
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(bytes_left(&mut b, SECRET), 0);
}

/// 两台都同步过、互相信任；[N3] 在重建之前就清掉、两台都见过（[then] = 清完又写的），然后 [a] 重建并切换。
fn purged_before_the_split(tag: &str, then: Option<&str>) -> (Dev, Dev, Value, Loc) {
    let a = device(&format!("{tag}a"));
    a.write(T1 + 2, N3, SECRET);
    let b = Dev::new(&format!("{tag}b"));
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 3, Opts::default());
    trust_everyone(&a, T1 + 4);
    purge(a.h, T1 + 4, false);
    if let Some(text) = then {
        a.write(T1 + 5, N3, text);
    }
    sync_all(&[&a, &b], &mut old, T1 + 6, Opts::default());
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    (a, b, v, new)
}

fn both_have(a: &mut Dev, b: &mut Dev, new: &mut Loc, want: &str) {
    sync_all(&[&*a, &*b], new, T1 + 40, Opts::default());
    for (who, d) in [("a", a), ("b", b)] {
        assert_eq!(text(d, N3).as_deref(), Some(want), "{who}");
        assert_eq!(bytes_left(d, SECRET), 0, "{who}");
    }
}

/// 重建的那台早就见过的清除，跟过去的设备不再往重建库里做一遍：之后重新加回来的笔记两边都在。
#[test]
fn a_note_added_again_after_the_rebuild_survives_being_followed() {
    let (mut a, mut b, v, mut new) = purged_before_the_split("rbra", None);
    a.write(T1 + 10, N3, "added-again");
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    let s = switch_try(b.h, T1 + 14, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(text(&mut b, N3).as_deref(), Some("added-again"));
    both_have(&mut a, &mut b, &mut new, "added-again");
}

/// 清完又写过的，重建之后还没上传的修改不被跟过去的设备拿重建之前的内容顶掉。
#[test]
fn a_later_edit_not_uploaded_yet_is_not_replaced_by_the_follower() {
    let (mut a, mut b, v, mut new) = purged_before_the_split("rbrb", Some("between"));
    a.write(T1 + 10, N3, "newest");
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    let s = switch_try(b.h, T1 + 14, &got, None);
    assert_eq!(s["switched"], json!(true), "{s}");
    assert_eq!(text(&mut b, N3).as_deref(), Some("between"));
    both_have(&mut a, &mut b, &mut new, "newest");
}

/// 同上，修改已经上传：没有要用户决定的，也不被顶掉。
#[test]
fn a_later_edit_already_uploaded_is_not_replaced_by_the_follower() {
    let (mut a, mut b, v, mut new) = purged_before_the_split("rbrc", Some("between"));
    a.write(T1 + 10, N3, "newest");
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    let seen = switch_reviewed(&b, T1 + 14, &got);
    assert!(
        seen.is_null() || seen["rewritten"] == json!(0),
        "不会有东西被换掉：{seen}"
    );
    assert_eq!(text(&mut b, N3).as_deref(), Some("newest"));
    both_have(&mut a, &mut b, &mut new, "newest");
}

/// 重建那一刻见过什么清单里没写：分不出清除在前在后，不悄悄清，先给用户看。
#[test]
fn without_a_baseline_nothing_is_cleared_silently() {
    let (a, mut b, v, mut new) = purged_before_the_split("rbrd", None);
    let mut a = a;
    a.write(T1 + 10, N3, "added-again");
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    a.direct(|t, _| {
        for (id, _) in keyed_by_collection(t, LINEAGE_PREFIX)? {
            meta_delete(t, &format!("{LINEAGE_PREFIX}{id}"))?;
        }
        Ok(())
    });
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    let s = switch_try(b.h, T1 + 14, &got, None);
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["rewritten"], json!(1), "{s}");
    assert_eq!(text(&mut b, N1).as_deref(), Some("一"));
}

/// 重建的那台见过、但还没执行（作者当时没受信）的清除：它把内容带进了重建库，跟过去的设备照样清掉，不当成「早做过」。
#[test]
fn a_purge_the_rebuilding_device_only_held_is_still_carried_over() {
    let a = device("rbrha");
    a.write(T1 + 2, N3, SECRET);
    let mut b = Dev::new("rbrhb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 3, Opts::default());
    purge(b.h, T1 + 4, false);
    sync_all(&[&b, &a], &mut old, T1 + 5, Opts::default());
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    switch_reviewed(&b, T1 + 14, &got);
    assert_eq!(text(&mut b, N3), None);
    assert_eq!(bytes_left(&mut b, SECRET), 0);
}

/// 清除之后重建的那台又写了东西、而它没见过这次清除：先给用户看过才清。
#[test]
fn new_contents_the_purge_never_saw_are_shown_before_they_are_cleared() {
    let (a, b, v, mut new) = two_with_a_rebuilt("rbrn", |a| a.write(T1 + 3, N3, SECRET));
    a.write(T1 + 9, N3, "written-over-there");
    round(&a, &mut new, "loc", T1 + 10, Opts::default());
    purge(b.h, T1 + 11, false);
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    let s = switch_try(b.h, T1 + 14, &got, None);
    assert_eq!(s["reason"], json!("review"), "{s}");
    assert_eq!(s["missing"]["rewritten"], json!(1), "{s}");
}

/// 用户在彻底清除时选了不清保留的旧库：别的设备之后才同步来的旧修改落成空洞时，也不替他改主意。
#[test]
fn a_late_edit_does_not_undo_the_choice_to_leave_the_kept_library() {
    let (mut a, b, v, mut new) = two_with_a_rebuilt("rbrl", |a| a.write(T1 + 3, N3, SECRET));
    let got = receive_all(&a, &b, &v, &mut new, T1 + 10);
    switch_reviewed(&b, T1 + 12, &got);
    sync_all(&[&a, &b], &mut new, T1 + 14, Opts::default());
    b.write(T1 + 15, N3, "late-edit");
    let r = purge(a.h, T1 + 16, false);
    assert_eq!(r["kept"], json!(1), "{r}");
    let before = bytes_left(&mut a, SECRET);
    assert!(before > 0);
    sync_all(&[&b, &a], &mut new, T1 + 17, Opts::default());
    assert_eq!(text(&mut a, N3), None);
    assert_eq!(bytes_left(&mut a, "late-edit"), 0);
    assert_eq!(bytes_left(&mut a, SECRET), before, "用户说过不清旧库");
    assert_eq!(kept_row(a.h)["pending"], json!(0), "用户定过的不再问");
}

/// 换回旧库之后才收到重建的那台早就执行过的清除：不往保留着的重建库里再做一遍，那里重新加回来的留着；再换过去两边都在。
#[test]
fn a_purge_from_before_the_rebuild_does_not_reach_the_library_turned_away() {
    let mut a = device("rbrpa");
    a.write(T1 + 2, N3, SECRET);
    let mut b = Dev::new("rbrpb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 3, Opts::default());
    trust_everyone(&a, T1 + 4);
    purge(a.h, T1 + 4, false);
    round(&a, &mut old, "loc", T1 + 5, Opts::default());
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    a.write(T1 + 10, N3, "added-again");
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    switch_reviewed(&b, T1 + 14, &got);
    run(
        b.h,
        "collection_rebuild_revert",
        T1 + 16,
        json!({"collection": v["source"]}),
    );
    round(&b, &mut old, "loc", T1 + 17, Opts::default());
    assert_eq!(text(&mut b, N3), None, "清除到了旧库");
    run(
        b.h,
        "collection_rebuild_revert",
        T1 + 18,
        json!({"collection": v["collection"]}),
    );
    assert_eq!(text(&mut b, N3).as_deref(), Some("added-again"));
    both_have(&mut a, &mut b, &mut new, "added-again");
}

/// 查词也一样：早就清过的，重建之后又记回来（同一个事件 ID），跟过去的设备不再清它。
#[test]
fn a_lookup_recorded_again_after_the_rebuild_survives_being_followed() {
    let a = device("rbrwa");
    let b = Dev::new("rbrwb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 3, Opts::default());
    trust_everyone(&a, T1 + 4);
    run(
        a.h,
        "purge",
        T1 + 5,
        json!({"kind": "lookup", "scope": "all"}),
    );
    sync_all(&[&a, &b], &mut old, T1 + 6, Opts::default());
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    run(
        a.h,
        "lookup_record",
        T1 + 10,
        json!({"event": {"id": "0193a1b2-0000-7000-8000-0000000000e2", "at": T1 + 3, "headword": "語", "reading": "ご",
            "keySrc": "jmdict", "source": "reader", "dwellMs": 900, "cardId": null, "candidates": []}}),
    );
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    switch_reviewed(&b, T1 + 14, &got);
    sync_all(&[&a, &b], &mut new, T1 + 16, Opts::default());
    for d in [&a, &b] {
        let c = run(d.h, "collection_content", T1, json!({}));
        assert_eq!(c["counts"]["lookups"], json!(1), "{c}");
    }
}

fn kept_row(h: H) -> Value {
    let s = run(h, "collection_rebuild_state", T1, json!({}));
    s["retained"].get(0).cloned().unwrap_or(Value::Null)
}

/// 换回旧库之后同步来的清除，碰上保留着的重建库里它没见过的新内容：不替用户清（新写的会跟着没），也不当成办过了——状态里看得见，
/// 换过去之前要确认；用户可以清掉，或整份删掉。
#[test]
fn a_purge_that_would_take_new_contents_waits_for_the_user() {
    for after in [After::Gone, After::Rewritten, After::Same] {
        for choice in ["keep", "clear", "delete"] {
            let cell = format!("{after:?} {choice}");
            let a = device("rbrsa");
            a.write(T1 + 2, N3, SECRET);
            a.write(T1 + 3, N3, LAST);
            let (mut b, c) = (Dev::new("rbrsb"), Dev::new("rbrsc"));
            let mut old = Loc::new();
            sync_all(&[&a, &b, &c], &mut old, T1 + 4, Opts::default());
            trust_everyone(&a, T1 + 5);
            trust_everyone(&b, T1 + 5);
            let v = begin_ok(a.h, T1 + 7);
            let mut new = Loc::new();
            stage_round(&a, &mut new, T1 + 8);
            switch_ok(a.h, T1 + 9, &v["digest"]);
            a.write(T1 + 10, N3, "newer-there");
            round(&a, &mut new, "loc", T1 + 11, Opts::default());
            let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
            switch_reviewed(&b, T1 + 14, &got);
            let (source, rebuilt) = (&v["source"], &v["collection"]);
            run(
                b.h,
                "collection_rebuild_revert",
                T1 + 16,
                json!({"collection": source}),
            );
            assert_eq!(kept_row(b.h)["pending"], json!(0), "{cell}");
            // 还在旧库里的那台清掉它。
            erase(&c, T1 + 17, false, after);
            sync_all(&[&c, &b], &mut old, T1 + 19, Opts::default());
            let want = match after {
                After::Gone => None,
                After::Rewritten => Some("fresh"),
                After::Same => Some(LAST),
            };
            assert_eq!(text(&mut b, N3).as_deref(), want, "{cell}");
            assert!(bytes_left(&mut b, "newer-there") > 0, "{cell}：没有悄悄清");
            let row = kept_row(b.h);
            assert_eq!(row["pending"], json!(1), "{cell}: {row}");
            // 再同步、再写别的都不会把它忘掉。
            b.write(T1 + 21, N1, "一二");
            round(&b, &mut old, "loc", T1 + 22, Opts::default());
            assert_eq!(kept_row(b.h)["review"], row["review"], "{cell}");
            let ask = json!({"collection": rebuilt});
            let told = run(b.h, "collection_rebuild_revert", T1 + 23, ask.clone());
            assert_eq!(told["reason"], json!("review"), "{cell}: {told}");
            assert_eq!(told["switched"], json!(false), "{cell}");
            assert_eq!(told["review"], row["review"], "{cell}");
            assert_eq!(info(b.h)["collection"], *source, "{cell}");
            let yes = json!({"collection": rebuilt, "reviewed": row["review"]});
            match choice {
                "keep" | "clear" => {
                    let e = err(b.h, "collection_rebuild_clear", T1 + 24, yes.clone());
                    assert!(e.contains("not the current library"), "{cell}: {e}");
                    let s = run(b.h, "collection_rebuild_revert", T1 + 24, yes.clone());
                    assert_eq!(s["switched"], json!(true), "{cell}: {s}");
                    let now = text(&mut b, N3);
                    assert_eq!(now.as_deref(), Some("newer-there"), "{cell}：只换不清");
                    let s = run(b.h, "collection_rebuild_clear", T1 + 25, ask);
                    assert_eq!(s["reason"], json!("review"), "{cell}: {s}");
                    let mut yes = yes;
                    yes["keep"] = json!(choice == "keep");
                    let s = run(b.h, "collection_rebuild_clear", T1 + 25, yes);
                    let s = s.as_object().unwrap().values().next().cloned();
                    assert_eq!(s, Some(json!(1)), "{cell}");
                    let s = run(b.h, "collection_rebuild_state", T1 + 26, json!({}));
                    assert_eq!(s["pending"], json!(0), "{cell}: {s}");
                    if choice == "keep" {
                        // 看过、留着：什么都没清，也不再问。
                        assert_eq!(text(&mut b, N3), now, "{cell}");
                        continue;
                    }
                    assert_eq!(text(&mut b, N3).as_deref(), want, "{cell}");
                    assert_eq!(kept_row(b.h)["pending"], json!(0), "{cell}");
                }
                _ => {
                    let one = json!({"collections": [rebuilt]});
                    run(b.h, "collection_rebuild_discard", T1 + 24, one);
                    assert_eq!(kept_row(b.h), Value::Null, "{cell}");
                    assert_eq!(text(&mut b, N3).as_deref(), want, "{cell}");
                }
            }
            assert_eq!(bytes_left(&mut b, "newer-there"), 0, "{cell}");
            assert_eq!(bytes_left(&mut b, SECRET), 0, "{cell}");
        }
    }
}

/// 保留的旧库 [id] 在状态里的那一行。
fn kept_of(h: H, id: &Value) -> Value {
    let s = run(h, "collection_rebuild_state", T1, json!({}));
    s["retained"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["collection"] == *id)
        .cloned()
        .unwrap_or(Value::Null)
}

/// 换到保留着的 [to]；有待处理的就带着看过的确认码换。
fn revert_seen(h: H, now: i64, to: &Value) {
    let s = run(
        h,
        "collection_rebuild_revert",
        now,
        json!({"collection": to, "reviewed": kept_of(h, to)["review"]}),
    );
    assert_eq!(s["switched"], json!(true), "{s}");
}

/// 换回旧库之后又照旧库另建一份（「放弃过」的记号随之没了）：用新建那份的设备清掉的，保留着的上一份重建库里有它没见过的新内容，
/// 照样等用户决定；换过去同步之后，写它的那台也还在。
#[test]
fn a_purge_after_rebuilding_again_does_not_take_what_only_the_kept_rebuild_has() {
    let a = device("rbs1a");
    a.write(T1 + 2, N3, SECRET);
    let (mut b, c) = (Dev::new("rbs1b"), Dev::new("rbs1c"));
    let mut old = Loc::new();
    sync_all(&[&a, &b, &c], &mut old, T1 + 3, Opts::default());
    trust_everyone(&a, T1 + 4);
    trust_everyone(&b, T1 + 4);
    let v = begin_ok(a.h, T1 + 5);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 6);
    switch_ok(a.h, T1 + 7, &v["digest"]);
    a.write(T1 + 8, N3, "newer-there");
    round(&a, &mut new, "loc", T1 + 9, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 10);
    switch_reviewed(&b, T1 + 12, &got);
    revert_seen(b.h, T1 + 14, &v["source"]);
    let v2 = begin_ok(b.h, T1 + 16);
    let mut third = Loc::new();
    stage_round(&b, &mut third, T1 + 17);
    switch_ok(b.h, T1 + 18, &v2["digest"]);
    let got = receive_all(&b, &c, &v2, &mut third, T1 + 19);
    switch_reviewed(&c, T1 + 21, &got);
    purge_notes(c.h, T1 + 23, &[N3]);
    sync_all(&[&c, &b], &mut third, T1 + 24, Opts::default());
    assert_eq!(text(&mut b, N3), None);
    assert_eq!(kept_of(b.h, &v["collection"])["pending"], json!(1));
    assert_eq!(
        kept_of(b.h, &v["source"])["pending"],
        json!(0),
        "旧库里的都带进了重建库"
    );
    revert_seen(b.h, T1 + 27, &v["collection"]);
    let mut a = a;
    sync_all(&[&a, &b], &mut new, T1 + 30, Opts::default());
    for d in [&mut a, &mut b] {
        assert_eq!(text(d, N3).as_deref(), Some("newer-there"));
    }
}

/// 换回旧库之后在旧库里改的，再换到重建库就只有保留的旧库里有：别的设备清掉那条笔记时不悄悄带走它。
#[test]
fn a_purge_does_not_take_what_was_edited_after_going_back() {
    let (mut a, mut b, v, mut new) = two_with_a_rebuilt("rbs2", |a| a.write(T1 + 3, N3, SECRET));
    let got = receive_all(&a, &b, &v, &mut new, T1 + 9);
    switch_reviewed(&b, T1 + 11, &got);
    revert_seen(b.h, T1 + 13, &v["source"]);
    b.write(T1 + 14, N3, "only-in-old");
    revert_seen(b.h, T1 + 15, &v["collection"]);
    purge_notes(a.h, T1 + 16, &[N3]);
    sync_all(&[&a, &b], &mut new, T1 + 17, Opts::default());
    for d in [&mut a, &mut b] {
        assert_eq!(text(d, N3), None);
    }
    assert_eq!(kept_of(b.h, &v["source"])["pending"], json!(1));
    assert!(bytes_left(&mut b, "only-in-old") > 0);
    revert_seen(b.h, T1 + 20, &v["source"]);
    assert_eq!(text(&mut b, N3).as_deref(), Some("only-in-old"));
}

/// 换过去只换、不清：那份库里别的设备后来写的、这台还没看过的先同步过来，按最新的内容再问；确认之后才清，两台一致。
#[test]
fn going_back_clears_nothing_until_the_latest_contents_were_seen() {
    let a = device("rbs3a");
    a.write(T1 + 2, N3, SECRET);
    let (mut b, c) = (Dev::new("rbs3b"), Dev::new("rbs3c"));
    let mut old = Loc::new();
    sync_all(&[&a, &b, &c], &mut old, T1 + 3, Opts::default());
    trust_everyone(&a, T1 + 4);
    trust_everyone(&b, T1 + 4);
    let v = begin_ok(a.h, T1 + 5);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 6);
    switch_ok(a.h, T1 + 7, &v["digest"]);
    a.write(T1 + 8, N3, "newer-there");
    round(&a, &mut new, "loc", T1 + 9, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 10);
    switch_reviewed(&b, T1 + 12, &got);
    revert_seen(b.h, T1 + 14, &v["source"]);
    purge_notes(c.h, T1 + 15, &[N3]);
    sync_all(&[&c, &b], &mut old, T1 + 16, Opts::default());
    let seen = kept_of(b.h, &v["collection"]);
    assert_eq!(seen["pending"], json!(1), "{seen}");
    // b 看过之后，a 又写了；b 还没同步到。
    a.write(T1 + 18, N3, "never-seen-by-b");
    round(&a, &mut new, "loc", T1 + 19, Opts::default());
    let mut a = a;
    revert_seen(b.h, T1 + 20, &v["collection"]);
    assert_eq!(text(&mut b, N3).as_deref(), Some("newer-there"), "只换不清");
    sync_all(&[&b, &a], &mut new, T1 + 21, Opts::default());
    for d in [&mut a, &mut b] {
        assert_eq!(text(d, N3).as_deref(), Some("never-seen-by-b"));
    }
    let s = run(b.h, "collection_rebuild_state", T1 + 24, json!({}));
    assert_eq!(s["pending"], json!(1), "{s}");
    let clear = |h: H, code: &Value, keep: bool| {
        run(
            h,
            "collection_rebuild_clear",
            T1 + 25,
            json!({"collection": v["collection"], "reviewed": code, "keep": keep}),
        )
    };
    let r = clear(b.h, &seen["review"], false);
    assert_eq!(r["reason"], json!("review"), "旧的确认码不算: {r}");
    assert_eq!(r["review"], s["review"], "{r}");
    let r = clear(b.h, &s["review"], false);
    assert_eq!(r["cleared"], json!(1), "{r}");
    sync_all(&[&b, &a], &mut new, T1 + 26, Opts::default());
    for d in [&mut a, &mut b] {
        assert_eq!(text(d, N3), None);
        assert_eq!(bytes_left(d, "never-seen-by-b"), 0);
    }
    let s = run(b.h, "collection_rebuild_state", T1 + 29, json!({}));
    assert_eq!(s["pending"], json!(0), "{s}");
}

/// 保留着的那份：没换回过（旧库）/ 换回过（放弃的重建库）/ 换回之后又重建过（放弃的记号没了）× 里面有没有清除没见过的写入 × 清完之后：
/// 有就等用户决定、什么都不丢；没有就清干净、不来问。
#[test]
fn a_kept_library_keeps_what_the_purge_never_saw() {
    for back in ["no", "yes", "rebuilt"] {
        for unseen in [false, true] {
            for after in [After::Gone, After::Rewritten, After::Same] {
                kept_cell(back, unseen, after);
            }
        }
    }
}

fn kept_cell(back: &str, unseen: bool, after: After) {
    let cell = format!("back={back} unseen={unseen} {after:?}");
    eprintln!("[matrix] {cell}");
    let a = device("rbka");
    a.write(T1 + 2, N3, SECRET);
    a.write(T1 + 3, N3, LAST);
    let (mut b, c) = (Dev::new("rbkb"), Dev::new("rbkc"));
    let mut old = Loc::new();
    sync_all(&[&a, &b, &c], &mut old, T1 + 4, Opts::default());
    trust_everyone(&a, T1 + 5);
    trust_everyone(&b, T1 + 5);
    let v = begin_ok(a.h, T1 + 6);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    switch_ok(a.h, T1 + 8, &v["digest"]);
    if unseen {
        // 清除落在哪份库里，这一笔就写在另一份里。
        if back == "no" { &b } else { &a }.write(T1 + 9, N3, "unseen");
    }
    round(&a, &mut new, "loc", T1 + 10, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 11);
    switch_reviewed(&b, T1 + 13, &got);
    let kept = if back == "no" {
        erase(&a, T1 + 20, false, after);
        sync_all(&[&a, &b], &mut new, T1 + 23, Opts::default());
        &v["source"]
    } else {
        revert_seen(b.h, T1 + 15, &v["source"]);
        if back == "yes" {
            erase(&c, T1 + 20, false, after);
            sync_all(&[&c, &b], &mut old, T1 + 23, Opts::default());
        } else {
            let v2 = begin_ok(b.h, T1 + 16);
            let mut third = Loc::new();
            stage_round(&b, &mut third, T1 + 17);
            switch_ok(b.h, T1 + 18, &v2["digest"]);
            let got = receive_all(&b, &c, &v2, &mut third, T1 + 19);
            switch_reviewed(&c, T1 + 19, &got);
            erase(&c, T1 + 21, false, after);
            sync_all(&[&c, &b], &mut third, T1 + 23, Opts::default());
        }
        &v["collection"]
    };
    let want = match after {
        After::Gone => None,
        After::Rewritten => Some("fresh"),
        After::Same => Some(LAST),
    };
    assert_eq!(text(&mut b, N3).as_deref(), want, "{cell}");
    let row = kept_of(b.h, kept);
    assert_eq!(row["pending"], json!(unseen as i64), "{cell}: {row}");
    if unseen {
        assert!(bytes_left(&mut b, "unseen") > 0, "{cell}：没有悄悄清");
    } else {
        assert_eq!(bytes_left(&mut b, SECRET), 0, "{cell}：清干净");
    }
    revert_seen(b.h, T1 + 30, kept);
    let now = if unseen { Some("unseen") } else { want };
    assert_eq!(text(&mut b, N3).as_deref(), now, "{cell}：换过去只换不清");
}

/// 换回来、待处理的还没定，就照这份库再重建一份并切过去：待处理的跟着内容走，新的那份上照样会问；定下来之后各份都清干净。
#[test]
fn what_waits_for_the_user_survives_another_rebuild() {
    for keep in [false, true] {
        let a = device("rbw1a");
        a.write(T1 + 2, N3, SECRET);
        let (mut b, c) = (Dev::new("rbw1b"), Dev::new("rbw1c"));
        let mut old = Loc::new();
        sync_all(&[&a, &b, &c], &mut old, T1 + 3, Opts::default());
        trust_everyone(&a, T1 + 4);
        trust_everyone(&b, T1 + 4);
        let v = begin_ok(a.h, T1 + 5);
        let mut new = Loc::new();
        stage_round(&a, &mut new, T1 + 6);
        switch_ok(a.h, T1 + 7, &v["digest"]);
        a.write(T1 + 8, N3, "newer-there");
        round(&a, &mut new, "loc", T1 + 9, Opts::default());
        let got = receive_all(&a, &b, &v, &mut new, T1 + 10);
        switch_reviewed(&b, T1 + 12, &got);
        revert_seen(b.h, T1 + 14, &v["source"]);
        purge_notes(c.h, T1 + 15, &[N3]);
        sync_all(&[&c, &b], &mut old, T1 + 16, Opts::default());
        revert_seen(b.h, T1 + 18, &v["collection"]);
        let state = |b: &Dev| run(b.h, "collection_rebuild_state", T1 + 24, json!({}));
        assert_eq!(state(&b)["pending"], json!(1));
        // 没定就再重建。
        let v2 = begin_ok(b.h, T1 + 20);
        let mut third = Loc::new();
        stage_round(&b, &mut third, T1 + 21);
        switch_reviewed(&b, T1 + 22, v2["digest"].as_str().unwrap());
        assert_eq!(text(&mut b, N3).as_deref(), Some("newer-there"));
        let s = state(&b);
        assert_eq!(s["pending"], json!(1), "{s}");
        assert_eq!(kept_of(b.h, &v["collection"])["pending"], json!(1));
        let ask = json!({"collection": v2["collection"], "reviewed": s["review"], "keep": keep});
        run(b.h, "collection_rebuild_clear", T1 + 25, ask);
        assert_eq!(state(&b)["pending"], json!(0));
        if keep {
            assert_eq!(text(&mut b, N3).as_deref(), Some("newer-there"));
            // 换到早先那份：那里的还没定过。
            assert_eq!(kept_of(b.h, &v["collection"])["pending"], json!(1));
        } else {
            assert_eq!(text(&mut b, N3), None);
            assert_eq!(kept_of(b.h, &v["collection"])["pending"], json!(0));
            assert_eq!(bytes_left(&mut b, "newer-there"), 0);
            assert_eq!(bytes_left(&mut b, SECRET), 0);
        }
    }
}

const SALTS: [&str; 2] = [
    "0192f0aa-0000-7000-8000-00000000000a",
    "0192f0aa-0000-7000-8000-00000000000b",
];

/// 同一条 Anki 笔记带两个盐的 ID；盐进了集合才认得出是一条。
fn twins() -> [Id; 2] {
    SALTS.map(|s| crate::gen4_ids::rules::note(Some(s), "g"))
}

fn write_native(d: &mut Dev, now: i64, bodies: Vec<Body4>) {
    d.direct(|t, col| {
        t.tx(|t| {
            let mut nat = Native::open(t, col)?;
            let mut ix = Index::new(t, col);
            for body in bodies {
                nat.write(&mut ix, body, now)?;
            }
            ix.settle()
        })
    });
}

fn write_salts(d: &mut Dev, now: i64) {
    d.direct(|t, col| {
        t.tx(|t| {
            let mut ix = Index::new(t, col);
            Native::open(t, col)?.write_salts(&mut ix, &SALTS.map(str::to_owned).into(), now)?;
            ix.settle()
        })
    });
}

/// 两份库里的身份归并不同（一份认出两个 ID 是同一条笔记，另一份没有）：清除照样找得到人——没见过的新内容等用户决定，没有就清干净。
#[test]
fn a_purge_finds_the_same_note_under_another_identity() {
    for merged_kept in [false, true] {
        for unseen in [false, true] {
            let cell = format!("merged_kept={merged_kept} unseen={unseen}");
            let twins = twins();
            let ids = twins.map(|i| i.text());
            let mut a = device("rbida");
            let bodies = twins
                .iter()
                .map(|i| Body4::Entity {
                    kind: EntKind::Note,
                    id: Key::Uuid(*i),
                    data: json!({"createdAt": 1, "guid": "g"}).to_string(),
                })
                .collect();
            write_native(&mut a, T1 + 2, bodies);
            for id in &ids {
                a.write(T1 + 3, id, SECRET);
            }
            let (mut b, mut c) = (Dev::new("rbidb"), Dev::new("rbidc"));
            let mut old = Loc::new();
            sync_all(&[&a, &b, &c], &mut old, T1 + 4, Opts::default());
            for d in [&a, &b, &c] {
                trust_everyone(d, T1 + 5);
            }
            let v = begin_ok(a.h, T1 + 6);
            let mut new = Loc::new();
            stage_round(&a, &mut new, T1 + 7);
            switch_ok(a.h, T1 + 8, &v["digest"]);
            if unseen {
                for id in &ids {
                    a.write(T1 + 9, id, "newer-there");
                }
            }
            if merged_kept {
                write_salts(&mut a, T1 + 10);
            }
            round(&a, &mut new, "loc", T1 + 11, Opts::default());
            let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
            switch_reviewed(&b, T1 + 14, &got);
            revert_seen(b.h, T1 + 16, &v["source"]);
            if merged_kept {
                purge_notes(c.h, T1 + 18, &[&ids[0], &ids[1]]);
            } else {
                write_salts(&mut c, T1 + 17);
                purge_notes(c.h, T1 + 18, &[&ids[1]]);
            }
            sync_all(&[&c, &b], &mut old, T1 + 19, Opts::default());
            for id in &ids {
                assert_eq!(text(&mut b, id), None, "{cell}");
            }
            let row = kept_of(b.h, &v["collection"]);
            // 保留的那份跟着现在的库认得出两个 ID 是一条，不论谁先认出来。
            let want = i64::from(unseen);
            assert_eq!(row["pending"], json!(want), "{cell}: {row}");
            assert_eq!(bytes_left(&mut b, SECRET) > 0, unseen, "{cell}");
            assert_eq!(bytes_left(&mut b, "newer-there") > 0, unseen, "{cell}");
        }
    }
}

/// 只清了其中一个，而保留的库里它和还活着的那个是同一条：清掉的清干净，活着的那份还在。
#[test]
fn a_purge_does_not_take_a_live_note_merged_with_it_in_the_kept_library() {
    let twins = twins();
    let ids = twins.map(|i| i.text());
    let mut a = device("rbjna");
    let entity = |i: &Id| Body4::Entity {
        kind: EntKind::Note,
        id: Key::Uuid(*i),
        data: json!({"createdAt": 1, "guid": "g"}).to_string(),
    };
    write_native(&mut a, T1 + 2, twins.iter().map(entity).collect());
    a.write(T1 + 3, &ids[0], LAST);
    a.write(T1 + 3, &ids[1], SECRET);
    let (b, c) = (Dev::new("rbjnb"), Dev::new("rbjnc"));
    let mut old = Loc::new();
    sync_all(&[&a, &b, &c], &mut old, T1 + 4, Opts::default());
    trust_everyone(&a, T1 + 5);
    trust_everyone(&b, T1 + 5);
    let v = begin_ok(a.h, T1 + 6);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    switch_ok(a.h, T1 + 8, &v["digest"]);
    write_salts(&mut a, T1 + 10);
    round(&a, &mut new, "loc", T1 + 11, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 12);
    switch_reviewed(&b, T1 + 14, &got);
    revert_seen(b.h, T1 + 16, &v["source"]);
    purge_notes(c.h, T1 + 18, &[&ids[1]]);
    sync_all(&[&c, &b], &mut old, T1 + 19, Opts::default());
    let row = kept_of(b.h, &v["collection"]);
    assert_eq!(row["pending"], json!(0), "{row}");
    let mut b = b;
    assert_eq!(bytes_left(&mut b, SECRET), 0);
    revert_seen(b.h, T1 + 22, &v["collection"]);
    let canon = crate::gen4_ids::rules::note(crate::gen4_ids::rules::CANONICAL, "g").text();
    assert_eq!(field(&mut b, &canon, "f/fa").as_deref(), Some(LAST));
}

/// 同一条笔记的两个 ID 分开着：N0 有效，N1 在旧库里清掉又重写成「新文本」；换到重建库，那里的 N1 有清除没见过的内容。
/// [order] = 什么时候认出两个 ID 是一条：先归一再重建（重建库里只剩规范 ID 一份）/ 换过去之后别的设备才同步来 / 那之后又重建一次。
fn pending_twin(order: &str) -> (Dev, Value) {
    let ids = twins().map(|i| i.text());
    let mut a = device("rbtwa");
    let entity = |i: &Id| Body4::Entity {
        kind: EntKind::Note,
        id: Key::Uuid(*i),
        data: json!({"createdAt": 1, "guid": "g"}).to_string(),
    };
    write_native(&mut a, T1 + 2, twins().iter().map(entity).collect());
    write_set(&mut a, T1 + 3, &ids[0], "f/other", "only-in-n0");
    write_set(&mut a, T1 + 3, &ids[1], "f/fa", SECRET);
    let (mut b, mut c) = (Dev::new("rbtwb"), Dev::new("rbtwc"));
    let mut old = Loc::new();
    sync_all(&[&a, &b, &c], &mut old, T1 + 4, Opts::default());
    for d in [&a, &b, &c] {
        trust_everyone(d, T1 + 5);
    }
    if order == "before the rebuild" {
        write_salts(&mut a, T1 + 5);
        sync_all(&[&a, &b, &c], &mut old, T1 + 5, Opts::default());
    }
    let v = begin_ok(a.h, T1 + 6);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 7);
    switch_ok(a.h, T1 + 8, &v["digest"]);
    write_set(&mut a, T1 + 9, &ids[1], "f/fa", "newer-there");
    round(&a, &mut new, "loc", T1 + 10, Opts::default());
    let got = receive_all(&a, &b, &v, &mut new, T1 + 11);
    switch_reviewed(&b, T1 + 13, &got);
    revert_seen(b.h, T1 + 14, &v["source"]);
    // 只点名 N1 的清除（写它的那台没认出两个 ID 是一条），再重写。
    let purge = Body4::Purge {
        kind: EntKind::Note,
        entity: Key::of(&ids[1]),
    };
    write_native(&mut c, T1 + 15, vec![purge]);
    write_set(&mut c, T1 + 16, &ids[1], "f/fa", "新文本");
    sync_all(&[&c, &b], &mut old, T1 + 17, Opts::default());
    revert_seen(b.h, T1 + 19, &v["collection"]);
    if order != "before the rebuild" {
        write_salts(&mut a, T1 + 20);
        sync_all(&[&a, &b], &mut new, T1 + 21, Opts::default());
    }
    let now = field(&mut b, &ids[1], "f/fa");
    assert_eq!(now.as_deref(), Some("newer-there"));
    if order != "then rebuilt again" {
        return (b, v["collection"].clone());
    }
    let v2 = begin_ok(b.h, T1 + 22);
    let mut third = Loc::new();
    stage_round(&b, &mut third, T1 + 22);
    switch_reviewed(&b, T1 + 23, v2["digest"].as_str().unwrap());
    (b, v2["collection"].clone())
}

fn write_set(d: &mut Dev, now: i64, note: &str, key: &str, value: &str) {
    let edit = Edit4 {
        kind: EntKind::Note,
        entity: Key::of(note),
        key: key.to_owned(),
        value: json!(value).to_string(),
        machine: false,
        anchored: false,
        stamp: None,
    };
    write_native(d, now, vec![Body4::Edit(edit)]);
}

fn field(d: &mut Dev, note: &str, key: &str) -> Option<String> {
    d.direct(|t, col| {
        let mut ix = Index::new(t, col);
        let canon = ix.canonical(&Ref::of(&Key::of(note)))?;
        ix.class_value(EntKind::Note, &canon, key)
    })
    .and_then(|v| serde_json::from_str(&v).ok())
}

/// 等用户决定的那条和仍有效的笔记认成了同一条（三种次序，[pending_twin]）：清掉时照样把清完又写的写回来，有效的那份也还在；清之前
/// 报得出会改到有效的笔记。
#[test]
fn clearing_a_note_merged_with_a_live_one_keeps_what_is_still_valid() {
    for order in [
        "after going back",
        "before the rebuild",
        "then rebuilt again",
    ] {
        let (mut b, current) = pending_twin(order);
        let s = run(b.h, "collection_rebuild_state", T1 + 24, json!({}));
        assert_eq!(s["pending"], json!(1), "{order}: {s}");
        assert_eq!(s["shared"], json!(1), "{order}: {s}");
        run(
            b.h,
            "collection_rebuild_clear",
            T1 + 25,
            json!({"collection": current, "reviewed": s["review"]}),
        );
        let canon = crate::gen4_ids::rules::note(crate::gen4_ids::rules::CANONICAL, "g").text();
        let now = field(&mut b, &canon, "f/fa");
        assert_eq!(now.as_deref(), Some("新文本"), "{order}");
        let other = field(&mut b, &canon, "f/other");
        assert_eq!(other.as_deref(), Some("only-in-n0"), "{order}");
        assert_eq!(bytes_left(&mut b, "newer-there"), 0, "{order}");
        assert_eq!(bytes_left(&mut b, SECRET), 0, "{order}");
        let s = run(b.h, "collection_rebuild_state", T1 + 26, json!({}));
        assert_eq!(s["pending"], json!(0), "{order}: {s}");
    }
}

/// 清除处置完之后，现在的库才认出清掉的和有效的是同一条：不是新的一次清除，照常写，也不再问。
#[test]
fn recognizing_a_cleared_note_as_a_live_one_later_is_not_a_new_purge() {
    let ids = twins().map(|i| i.text());
    let mut a = device("rbrea");
    let entity = |i: &Id| Body4::Entity {
        kind: EntKind::Note,
        id: Key::Uuid(*i),
        data: json!({"createdAt": 1, "guid": "g"}).to_string(),
    };
    write_native(&mut a, T1 + 2, twins().iter().map(entity).collect());
    write_set(&mut a, T1 + 3, &ids[0], "f/other", "only-in-n0");
    write_set(&mut a, T1 + 3, &ids[1], "f/fa", SECRET);
    let v = begin_ok(a.h, T1 + 5);
    switch_ok(a.h, T1 + 6, &v["digest"]);
    for (kept, now) in [(false, T1 + 7), (true, T1 + 8)] {
        run(
            a.h,
            "purge",
            now,
            json!({"kind": "note", "entities": [&ids[1]], "kept": kept}),
        );
    }
    write_salts(&mut a, T1 + 9);
    a.write(T1 + 10, N1, "after");
    assert_eq!(kept_row(a.h)["pending"], json!(0));
    let other = field(&mut a, &ids[1], "f/other");
    assert_eq!(other.as_deref(), Some("only-in-n0"));
}

/// 重建的那台先认出两个 ID 是一条（重建库里只剩规范 ID）、跟过来的这台的旧库里还分开着：在重建库里清掉，旧库里两份一样清到。
#[test]
fn a_purge_of_the_rebuilt_note_reaches_the_kept_library_that_never_merged_it() {
    let ids = twins().map(|i| i.text());
    let mut a = device("rbnma");
    let entity = |i: &Id| Body4::Entity {
        kind: EntKind::Note,
        id: Key::Uuid(*i),
        data: json!({"createdAt": 1, "guid": "g"}).to_string(),
    };
    write_native(&mut a, T1 + 2, twins().iter().map(entity).collect());
    write_set(&mut a, T1 + 3, &ids[0], "f/other", SECRET);
    write_set(&mut a, T1 + 3, &ids[1], "f/fa", SECRET);
    let mut b = Dev::new("rbnmb");
    let mut old = Loc::new();
    sync_all(&[&a, &b], &mut old, T1 + 4, Opts::default());
    trust_everyone(&a, T1 + 5);
    trust_everyone(&b, T1 + 5);
    write_salts(&mut a, T1 + 6);
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    let got = receive_all(&a, &b, &v, &mut new, T1 + 10);
    switch_reviewed(&b, T1 + 12, &got);
    let canon = crate::gen4_ids::rules::note(crate::gen4_ids::rules::CANONICAL, "g").text();
    purge_notes(a.h, T1 + 14, &[&canon]);
    sync_all(&[&a, &b], &mut new, T1 + 15, Opts::default());
    assert_eq!(field(&mut b, &canon, "f/fa"), None);
    let row = kept_row(b.h);
    assert!(
        row["pending"] != json!(0) || bytes_left(&mut b, SECRET) == 0,
        "{row}"
    );
}

/// 查词的原句是本机附表、不在集合内容里：换到重建的那一份时跟着查词过去。
#[test]
fn lookup_sentences_follow_the_switch() {
    let a = device("rbctx");
    run(
        a.h,
        "lookup_record",
        T1 + 2,
        json!({"event": {"id": "0193a1b2-0000-7000-8000-0000000000e7", "at": T1 + 1, "headword": "語", "reading": "ご",
            "keySrc": "local", "source": "reader", "dwellMs": 900, "cardId": null, "candidates": [],
            "context": {"sentence": "語を学ぶ", "offset": 0, "shownMs": null}}}),
    );
    let v = begin_ok(a.h, T1 + 7);
    let mut new = Loc::new();
    stage_round(&a, &mut new, T1 + 8);
    switch_ok(a.h, T1 + 9, &v["digest"]);
    let read = run(
        a.h,
        "lookup_read",
        T1 + 10,
        json!({"headword": "語", "context": true}),
    );
    let kept = read["events"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["context"]["sentence"] == json!("語を学ぶ"));
    assert!(kept, "{read}");
}
