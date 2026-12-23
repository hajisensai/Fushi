//! 命令层的三份常驻状态随写入增量维护的结果，与整份重算逐项相同（随机操作序列）：
//!
//! - 统计原料（`dispatch.rs` `stats_snapshot`）：卡、统计行、不可见归属卡的编号与顺序全都相同——卡片上的浮点和按行序
//!   累加，顺序不同末位就不同；
//! - 牌组树（`deck_trees.rs`）：与现拼的一棵相同；
//! - 同一份出卡会话按明天重新计数（`study` 的 `then`）：与无状态基准按明天排一次的计数相同。
//!
//! 再按次数钉住「真的是增量」：哪类写入让哪一份重来。

use std::sync::atomic::Ordering;

use proptest::prelude::*;
use proptest::test_runner::{Config, TestRunner};
use serde_json::{Value, json};

use super::dispatch_tests::{T1, call, g4, g4req, migrated_prepared, open, stats_req};
use super::study::study_stateless;
use super::study_tests::study_extras;
use super::tests::{N1, N2, N3, N4, card, note};
use crate::store::ffi::{SrsCoreHandle, ffsrs_store_close};
use crate::store::gen4::derive::Index;
use crate::store::gen4::dispatch::{assert_stats_fresh, stats_cached};
use crate::store::gen4::kernel::G4Core;
use crate::store::sync2::config::{DeckTree, default_deck_id};
use crate::store::sync2::tests::{DAY, P, deck_entity, edit, review};

const N5: &str = "0193a1b2-0000-7000-8000-0000000000a5";
const N6: &str = "0193a1b2-0000-7000-8000-0000000000a6";
const NOW: i64 = T1 + 8 * 3_600_000;

pub(super) fn col_of(core: &G4Core) -> i64 {
    core.read(|t| Ok(t.binding_of(P)?.unwrap().col)).unwrap()
}

/// 一棵树的全部内容（牌组按 ID 排）。
fn shape(t: &DeckTree) -> Vec<(String, Option<String>, bool, Value)> {
    let mut out: Vec<_> = t
        .decks
        .iter()
        .map(|(id, d)| (id.clone(), d.parent.clone(), d.own, d.view.clone()))
        .collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out.push((t.default_deck.clone(), None, false, Value::Null));
    out
}

/// [now] 与 [now] 一天之后各要一次计数：一条 `study` 带 `then`。
fn two_days(h: *mut SrsCoreHandle, core: &G4Core, col: i64, now: i64, tag: &str) {
    let day = |now: i64| json!({"now": now, "utcOff": 0, "rollover": 4});
    let mut req = day(now);
    req["then"] = day(now + DAY);
    let mut got = g4(h, "study", now, req);
    let then = got.as_object_mut().unwrap().remove("then").unwrap();
    let fresh = |now: i64| core.read(|t| study_stateless(t, col, &day(now))).unwrap();
    assert_eq!(got, fresh(now), "{tag}: today");
    assert_eq!(
        then["counts"],
        fresh(now + DAY)["counts"],
        "{tag}: tomorrow"
    );
}

/// 三份常驻状态都与整份重算相同。
pub(super) fn check(h: *mut SrsCoreHandle, core: &G4Core, col: i64, now: i64, tag: &str) {
    assert_stats_fresh(core, col, tag);
    let (kept, fresh) = core
        .read(|t| {
            super::snapshot(t, |t| {
                let mut ix = Index::new(t, col);
                let default = super::default_deck(t, &ix, col)?;
                let kept = super::deck_tree(&mut ix, default.clone())?;
                Ok((
                    shape(&kept),
                    shape(&super::build_deck_tree(&mut ix, default)?),
                ))
            })
        })
        .unwrap();
    assert_eq!(kept, fresh, "{tag}: deck tree");
    two_days(h, core, col, now, tag);
}

/// 一步随机操作：(哪一种, 哪条笔记, 哪张卡 / 哪个取值, 参数)。
type Step = (u8, usize, usize, i64);

const NOTES: [&str; 6] = [N1, N2, N3, N4, N5, N6];
const DECKS: [&str; 3] = ["DCHILD", "DMIX", "DNEW"];

/// 跑一步，返回它的名字（断言失败时看得出是哪一步）。[at] 是这一步的时刻。
fn run(
    h: *mut SrsCoreHandle,
    i: usize,
    at: i64,
    last: &mut Option<(String, String)>,
    s: Step,
) -> String {
    let (kind, n, k, v) = s;
    let note_id = NOTES[n % NOTES.len()];
    let tmpl = ["t1", "t2"][k % 2];
    let deck = DECKS[k % DECKS.len()];
    let apply = |extra: Value, items: Vec<Value>| {
        call(h, &g4req("apply", at, extra), Some(&items)).unwrap();
    };
    let on_note =
        |key: &str, v: Value| json!({"e": edit("note", note_id, key, v), "note": note_id});
    let on_deck = |key: &str, v: Value| json!({"e": edit("deck", deck, key, v), "note": N1});
    match kind % 13 {
        0 | 1 => {
            let c = card(note_id, tmpl);
            let id = format!("pa{i}");
            let r = review(
                &id,
                &c,
                at,
                1 + v % 4,
                if v % 3 == 0 { "learn" } else { "review" },
            );
            apply(
                json!({}),
                vec![json!({"e": r, "note": note_id, "intent": "answer"})],
            );
            *last = Some((c, id));
            "answer".into()
        }
        2 => {
            if let Some((c, id)) = last.take() {
                g4(
                    h,
                    "sched",
                    at,
                    json!({"at": at, "utcOff": 0, "rollover": 4, "ts": "anchored",
                    "items": [{"a": "undo", "card": c, "log": id}]}),
                );
            }
            "undo".into()
        }
        3 => {
            apply(json!({}), vec![on_note("f/fa", json!(format!("語{v}")))]);
            "edit a field".into()
        }
        4 => {
            // 删除 / 恢复：卡从可见变成不可见，它的统计行还在（归属卡换到不可见那一侧），再变回来。
            let v = if v % 2 == 0 { json!(at) } else { Value::Null };
            apply(json!({}), vec![on_note("deleted", v)]);
            "delete or restore".into()
        }
        5 => {
            apply(json!({}), vec![on_note("deck", json!(deck))]);
            "move a note".into()
        }
        6 => {
            let id = format!(
                "0193a1b2-0000-7000-8000-{:012x}",
                0x9000 + ((v as usize) << 8) + i
            );
            apply(
                json!({}),
                vec![
                    json!({"e": note(&id, "NT", at), "note": id}),
                    json!({"e": edit("note", &id, "f/fa", json!(format!("新{i}"))), "note": id}),
                ],
            );
            "add a note".into()
        }
        7 => {
            let id = format!("DR{i}");
            apply(
                json!({}),
                vec![
                    json!({"e": deck_entity(&id), "note": N1}),
                    json!({"e": edit("deck", &id, "name", json!(id)), "note": N1}),
                    json!({"e": edit("deck", &id, "parent", json!(deck)), "note": N1}),
                ],
            );
            "add a deck".into()
        }
        8 => {
            apply(
                json!({}),
                vec![on_deck("limits", json!({"new": v % 5, "review": v % 7}))],
            );
            "deck limits".into()
        }
        9 => {
            // 可能成环：断环规则也要一样。
            apply(
                json!({}),
                vec![on_deck("parent", json!(DECKS[n % DECKS.len()]))],
            );
            "deck parent".into()
        }
        10 => {
            // 别的设备的复习，时刻在过去：统计行插在中间。
            let c = card(note_id, tmpl);
            let r = review(&format!("pr{i}"), &c, at - v * 3_600_000, 3, "learn");
            apply(
                json!({"remote": true}),
                vec![json!({"e": r, "note": note_id})],
            );
            "a remote review".into()
        }
        11 => {
            // 只写卡的标志：卡行就地改几列，不重写统计行；统计原料照样换到新的牌组 / 暂停。
            let c = card(note_id, tmpl);
            let (key, value) = match v % 5 {
                0 => ("deck", json!(deck)),
                1 => ("suspended", json!(v % 2 == 1)),
                2 => ("buried", json!(at / DAY)),
                3 => ("flag", json!(v % 8)),
                _ => ("newPos", json!(v)),
            };
            apply(
                json!({}),
                vec![json!({"e": edit("card", &c, key, value), "note": note_id})],
            );
            format!("card {key}")
        }
        _ => {
            g4(
                h,
                "local_anchor",
                at,
                json!({"anchor": {"s": i as i64 + 1, "t": 1, "e": 2}}),
            );
            "a local-only write".into()
        }
    }
}

#[test]
fn resident_state_equals_a_full_rebuild_after_any_sequence_of_writes() {
    let mut runner = TestRunner::new(Config {
        cases: 10,
        max_shrink_iters: 40,
        failure_persistence: None,
        ..Config::default()
    });
    let steps = prop::collection::vec((0u8..13, 0usize..6, 0usize..6, 0i64..40), 24);
    runner
        .run(&steps, |steps| {
            let m = migrated_prepared(false, &study_extras);
            let core = crate::store::ffi::core_of(m.h).unwrap();
            let col = col_of(&core);
            check(m.h, &core, col, NOW, "initial");
            let loads = core.stats_loads.load(Ordering::SeqCst);
            let mut at = NOW;
            let mut last = None;
            for (i, s) in steps.into_iter().enumerate() {
                at += 60_000;
                let tag = run(m.h, i, at, &mut last, s);
                // 隔几步才读一次：几次写入攒在一起也对。
                if i % 3 != 1 {
                    check(m.h, &core, col, at + 1, &format!("step {i}: {tag} {s:?}"));
                }
            }
            check(m.h, &core, col, at + 1, "end");
            assert_eq!(
                core.stats_loads.load(Ordering::SeqCst),
                loads,
                "every step was refreshed in place"
            );
            Ok(())
        })
        .unwrap();
}

/// 哪类写入让哪一份重来（按次数）：作答、改字段、本机状态行不让牌组树重拼；改牌组只重拼一次；统计原料一直就地换；攒满了
/// （这里直接整份作废）才整份读。
#[test]
fn each_kind_of_write_only_redoes_what_it_touches() {
    let m = migrated_prepared(false, &study_extras);
    let core = crate::store::ffi::core_of(m.h).unwrap();
    let col = col_of(&core);
    let deck = default_deck_id(P);
    let trees = || core.study.decks.builds.load(Ordering::SeqCst);
    let mut sreq = stats_req();
    sreq["now"] = json!(NOW);
    let pick =
        |now: i64| json!({"now": now, "utcOff": 0, "rollover": 4, "deck": deck, "pick": true});
    g4(m.h, "study", NOW, pick(NOW));
    g4(m.h, "stats_rows", NOW, sreq.clone());
    let (t0, s0) = (trees(), stats_cached(&core).unwrap());
    let sessions = || core.study.builds.load(Ordering::SeqCst);
    let b0 = sessions();
    // 「作答并取下一张」：预览、盖生效配置、排队都用常驻的那棵。
    let c = card(N1, "t1");
    let items =
        vec![json!({"e": review("k1", &c, NOW + 1, 3, "review"), "note": N1, "intent": "answer"})];
    call(
        m.h,
        &g4req("apply", NOW + 1, json!({"study": pick(NOW + 2)})),
        Some(&items),
    )
    .unwrap();
    g4(m.h, "study", NOW + 3, pick(NOW + 3));
    let field = vec![json!({"e": edit("note", N2, "f/fa", json!("鯨")), "note": N2})];
    call(m.h, &g4req("apply", NOW + 4, json!({})), Some(&field)).unwrap();
    g4(m.h, "study", NOW + 5, pick(NOW + 5));
    g4(
        m.h,
        "read",
        NOW + 5,
        json!({"q": "limit_unit_legacy", "before": NOW}),
    );
    assert_eq!(trees(), t0, "no deck was written");
    // 今天与明天的计数来自同一个会话。
    let mut both = json!({"now": NOW + 6, "utcOff": 0, "rollover": 4});
    both["then"] = json!({"now": NOW + 6 + DAY, "utcOff": 0, "rollover": 4});
    for _ in 0..3 {
        g4(m.h, "study", NOW + 6, both.clone());
    }
    assert_eq!(sessions(), b0, "tomorrow is projected, not rebuilt");
    // 改牌组：下一次用到时重拼一次，之后又是常驻的；看得到新值。
    let limits = vec![
        json!({"e": edit("deck", "DNEW", "limits", json!({"new": 9, "review": 9})), "note": N1}),
    ];
    call(m.h, &g4req("apply", NOW + 7, json!({})), Some(&limits)).unwrap();
    for i in 0..3 {
        g4(m.h, "study", NOW + 8 + i, pick(NOW + 8 + i));
    }
    assert_eq!(trees(), t0 + 1, "one rebuild per deck change");
    g4(m.h, "stats_rows", NOW, sreq.clone());
    assert_eq!(stats_cached(&core), Some(s0), "refreshed in place");
    check(m.h, &core, col, NOW + 20, "in place");
    core.study.touch_stats_all(col.to_string());
    core.study.settle();
    g4(m.h, "stats_rows", NOW, sreq);
    assert_eq!(stats_cached(&core), Some(s0 + 1), "overflow reloads");
}

/// 回滚的写入：触发器记下的行按回滚后的库重读，三份都还对得上。
#[test]
fn a_rolled_back_write_leaves_the_resident_state_right() {
    let m = migrated_prepared(false, &study_extras);
    let core = crate::store::ffi::core_of(m.h).unwrap();
    let col = col_of(&core);
    check(m.h, &core, col, NOW, "initial");
    let items = vec![
        json!({"e": review("rb", &card(N6, "t1"), NOW + 1, 3, "learn"), "note": N6, "intent": "answer"}),
        json!({"e": edit("deck", "DNEW", "limits", json!({"new": 7, "review": 7})), "note": N1}),
        json!({"e": edit("note", N1, "deleted", json!(NOW)), "note": N1}),
    ];
    let bad = json!({"now": NOW + 1, "deck": default_deck_id(P), "pick": true});
    assert!(
        call(
            m.h,
            &g4req("apply", NOW + 1, json!({"study": bad})),
            Some(&items)
        )
        .is_err()
    );
    check(m.h, &core, col, NOW + 2, "rolled back");
}

/// `then` 只给计数：带牌组 / 出卡的报错，不悄悄答错。
#[test]
fn the_projected_day_refuses_to_pick_cards() {
    let m = migrated_prepared(false, &study_extras);
    let mut req = json!({"now": NOW, "utcOff": 0, "rollover": 4});
    req["then"] = json!({"now": NOW + DAY, "utcOff": 0, "rollover": 4, "pick": true});
    let (_, e) = call(m.h, &g4req("study", NOW, req), None).unwrap_err();
    assert!(e.contains("only counts"), "{e}");
}

/// Secondary 没有写连接触发器：Primary 改了牌组、作答之后，它的两份计数与 Primary 相同，牌组树不留常驻的。
#[test]
fn a_secondary_never_keeps_a_deck_tree() {
    let m = migrated_prepared(false, &study_extras);
    let core = crate::store::ffi::core_of(m.h).unwrap();
    let col = col_of(&core);
    let s = open(&m.dir.0, 1).unwrap();
    let sc = crate::store::ffi::core_of(s).unwrap();
    two_days(s, &core, col, NOW, "secondary");
    let limits = vec![
        json!({"e": edit("deck", "DNEW", "limits", json!({"new": 0, "review": 0})), "note": N1}),
    ];
    call(m.h, &g4req("apply", NOW + 1, json!({})), Some(&limits)).unwrap();
    two_days(s, &core, col, NOW + 2, "after a deck write by the primary");
    assert_eq!(sc.study.decks.builds.load(Ordering::SeqCst), 0);
    ffsrs_store_close(s);
}
