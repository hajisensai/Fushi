//! 训练集直读（`cmd/training.rs` `training_set`、`training_logs.rs`）与逐卡重放那条路（血统逐卡判、日志整批重放写回再解，
//! RWKV 命令仍走的那一份）的随机对拍：别名类（两个盐下各一份）、继承历史、撤销、重置、改到期日、恢复照抄、等价导入、
//! 时间不可信、历史不完整、导入锚点都在里面；整集合扫描与按卡取各跑一遍。

use serde_json::{Value, json};

use super::collection_rebuild::REBUILT_DIR_PREFIX;
use super::training::{TrainingScope, replayed_training_set, training_set_by};
use crate::gen4::op::tests::{id, native_edit, sample_log};
use crate::gen4::op::{Body4, Edit4, Log4};
use crate::gen4::stamp::StampHlc;
use crate::gen4_ids::rules;
use crate::projection::{Alg, Day};
use crate::store::gen4::cache::{CFG_KEY, LogSource};
use crate::store::gen4::derive::tests::{heritage, native, op, with};
use crate::store::gen4::derive::{Index, Ref};
use crate::store::gen4::truth::Truth;
use crate::sync2::id::{Id, Key};
use crate::sync2::op::{EntKind, Intent};
use crate::sync2::sched::Config;
use crate::training_set::TrainingSet;

const U1: &str = "0192f0aa-0000-7000-8000-00000000000a";
const U2: &str = "0192f0aa-0000-7000-8000-00000000000b";
const ANKI_NT: i64 = 1_700_000_000_001;
const T0: i64 = 1_760_000_000_000;
const DAY_MS: i64 = 86_400_000;
const DECK: u8 = 0x0d;

const D: Day = Day {
    utc_offset_min: 540,
    rollover_hour: 4,
};

/// splitmix64。
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }

    fn one_in(&mut self, n: u64) -> bool {
        self.below(n) == 0
    }

    fn pick<'a, T>(&mut self, xs: &'a [T]) -> &'a T {
        &xs[self.below(xs.len() as u64) as usize]
    }
}

fn entity(kind: EntKind, key: Key, data: Value) -> Body4 {
    Body4::Entity {
        kind,
        id: key,
        data: data.to_string(),
    }
}

fn set(kind: EntKind, entity: Key, key: &str, value: Value) -> Body4 {
    Body4::Edit(Edit4 {
        kind,
        entity,
        key: key.to_owned(),
        value: value.to_string(),
        ..native_edit()
    })
}

/// 一个随机的库：操作体（seq 从 1 起）与里面出现过的卡（原值 ID，含带盐的成员）。
fn random_library(r: &mut Rng) -> (Vec<Body4>, Vec<Key>) {
    let mut out = vec![
        Body4::salts([U1, U2]).unwrap(),
        entity(
            EntKind::Deck,
            Key::Uuid(id(DECK)),
            json!({"createdAt": 1, "builtin": "default"}),
        ),
    ];
    let salts = [Some(U1), Some(U2)];
    let types: Vec<Id> = salts
        .iter()
        .map(|s| rules::note_type(*s, ANKI_NT))
        .collect();
    for nt in &types {
        let key = Key::Uuid(*nt);
        out.push(entity(
            EntKind::NoteType,
            key.clone(),
            json!({"createdAt": 1, "ntKind": "standard", "ankiNum": ANKI_NT}),
        ));
        out.push(set(
            EntKind::NoteType,
            key.clone(),
            &format!("fieldDef/{}", rules::field(nt, 0).text()),
            json!({"ankiNum": 0, "name": "E", "ord": 0}),
        ));
        for ord in 0..2 {
            out.push(set(
                EntKind::NoteType,
                key.clone(),
                &format!("tmplDef/{}", rules::template(nt, ord).text()),
                json!({"ankiNum": ord, "name": format!("T{ord}"), "ord": ord, "front": "{{E}}"}),
            ));
        }
    }
    let mut cards: Vec<Key> = Vec::new();
    for g in 0..8 {
        let guid = format!("g{g}");
        for (s, salt) in salts.iter().enumerate() {
            if s == 1 && !r.one_in(3) {
                continue;
            }
            let note = rules::note(*salt, &guid);
            out.push(entity(
                EntKind::Note,
                Key::Uuid(note),
                json!({"createdAt": 1 + g, "guid": guid, "noteTypeId": types[s].text()}),
            ));
            out.push(set(
                EntKind::Note,
                Key::Uuid(note),
                &format!("f/{}", rules::field(&types[s], 0).text()),
                json!("x"),
            ));
            for ord in 0..2 {
                cards.push(Key::Uuid(rules::card(
                    &note,
                    &rules::template(&types[s], ord),
                    0,
                )));
            }
        }
    }
    let sc = Config::default().to_json();
    let mut logs: Vec<Log4> = Vec::new();
    let mut at = T0;
    for card in &cards {
        for n in 0..2 + r.below(11) {
            at += r.below(3 * DAY_MS as u64) as i64;
            let mut l = Log4 {
                id: Key::Uuid(Id((u128::from(r.next()) << 64 | u128::from(r.next())).to_be_bytes())),
                card: card.clone(),
                note: None,
                rating: Some(1 + r.below(4) as i64),
                rtype: if n == 0 && !r.one_in(6) { "learn" } else { r.pick(&["learn", "review", "relearn", "filtered"]) }
                    .to_owned(),
                at,
                ts: r.below(2) as u8,
                alg: Some(r.pick(&["fsrs7", "fsrs6", "rwkv"]).to_string()),
                res: Some(json!({"queue": "review", "ivl": 3, "reps": n + 1, "lapses": 0, "step": 0, "scheduler": "fushi"}).to_string()),
                ..sample_log()
            };
            let mut extra = serde_json::Map::new();
            if r.one_in(2) {
                extra.insert("sc".into(), sc.clone());
            }
            match r.below(28) {
                // 撤销一条已有的（多半是别的卡上的，那就不起作用）。
                0 | 1 if !logs.is_empty() => {
                    let hit = logs.iter().rev().find(|x| x.card == l.card);
                    l.revokes = Some(hit.unwrap_or_else(|| r.pick(&logs)).id.clone());
                    l.kind = "undo".into();
                    l.rating = None;
                    l.rtype = "manual".into();
                    l.res = None;
                    l.intent = Intent::Absolute;
                }
                // 设为新卡：派生意图（有配置快照时结果由重放写回，作者写的故意不对）与照抄作者结果的各半。
                2 | 3 => {
                    l.kind = "manual".into();
                    l.rtype = "manual".into();
                    l.rating = None;
                    l.intent = if r.one_in(2) {
                        Intent::Reset
                    } else {
                        Intent::Absolute
                    };
                    let reps = if r.one_in(2) { 0 } else { 4 };
                    l.res = Some(json!({"queue": "new", "ivl": 0, "reps": reps, "lapses": 0, "step": 0, "scheduler": "fushi"}).to_string());
                }
                4 => {
                    l.kind = "manual".into();
                    l.rtype = "rescheduled".into();
                    l.rating = None;
                    l.intent = Intent::SetDue { due_day: 21_000 };
                    l.res = Some(json!({"queue": "new", "ivl": 0, "reps": 0, "lapses": 0, "step": 0, "scheduler": "fushi"}).to_string());
                }
                // 恢复照抄的状态。
                5 => {
                    l.kind = "manual".into();
                    l.rtype = "manual".into();
                    l.rating = None;
                    l.intent = Intent::Absolute;
                    extra.insert("restoreOf".into(), json!({"at": at}));
                    extra.insert("memAlg".into(), json!("fsrs7"));
                    l.res = Some(json!({"queue": "review", "ivl": 9, "reps": 3, "lapses": 0, "step": 0, "scheduler": "fushi",
                        "mem": {"s": 4.5, "d": 5.5}, "lastReviewedAt": at}).to_string());
                }
                6 => {
                    l.kind = "importAnchor".into();
                    l.rtype = "manual".into();
                    l.rating = None;
                    l.intent = Intent::Absolute;
                    l.origin = "anki".into();
                    l.res = Some(json!({"queue": "review", "ivl": 9, "reps": 3, "ease": 2300, "scheduler": "anki"}).to_string());
                }
                7 => {
                    l.kind = r
                        .pick(&["handOff", "reschedule", "someFutureKind"])
                        .to_string();
                    l.rtype = "manual".into();
                    l.rating = None;
                    l.intent = Intent::HandOff {
                        to_anki: r.one_in(2),
                    };
                }
                // Anki 导入的复习：多半与刚写的一条原生复习差不到一秒（等价导入），两个盐下的同一条归成一条。
                8..=10 => {
                    l.origin = "anki".into();
                    l.intent = Intent::Absolute;
                    if let Some(near) = logs.iter().rev().find(|x| x.card == l.card) {
                        if r.one_in(2) {
                            l.at = near.at + r.below(2_000) as i64 - 1_000;
                            l.rating = near.rating;
                        }
                    }
                    l.anki_id = Some(l.at);
                    let Key::Uuid(c) = &l.card else {
                        unreachable!()
                    };
                    l.id = Key::Uuid(rules::imported_revlog(c, l.at));
                }
                // 服务器时刻比作者时钟早得多：排序键被钳位，墙钟来源的就是时间不可信。
                11 => {
                    l.ts = r.below(2) as u8;
                    l.hlc = Some(StampHlc::of(&format!(
                        "{}:{}:w{}",
                        l.at,
                        r.below(3),
                        r.below(2)
                    )));
                    l.server_time = Some(l.at - 3_600_000);
                }
                12 => {
                    extra.insert("foreign".into(), json!(true));
                }
                // 与投影行的键同名的 `extra`（正常写入不会有）。
                13 => {
                    extra.insert("dur".into(), json!(5));
                    extra.insert("fv".into(), json!(9));
                }
                _ => {}
            }
            l.extra = Value::Object(extra).to_string();
            logs.push(l);
        }
    }
    // 同一次 Anki 复习在另一个盐的卡上也有一份。
    for l in logs.clone() {
        if l.origin == "anki" && l.kind == "review" && r.one_in(2) {
            let twin = r.pick(&cards).clone();
            let Key::Uuid(c) = &twin else { unreachable!() };
            logs.push(Log4 {
                id: Key::Uuid(rules::imported_revlog(c, l.at)),
                card: twin,
                ..l
            });
        }
    }
    // 到达次序打乱（操作主键不随发生时刻单调）。
    for i in (1..logs.len()).rev() {
        logs.swap(i, r.below(i as u64 + 1) as usize);
    }
    out.extend(logs.into_iter().map(Body4::Log));
    for _ in 0..r.below(6) {
        let (a, b) = (r.pick(&cards).clone(), r.pick(&cards).clone());
        out.push(set(
            EntKind::Card,
            a,
            &format!("historyFrom/{}", b.text()),
            json!(!r.one_in(4)),
        ));
    }
    if r.one_in(2) {
        out.push(set(
            EntKind::Card,
            r.pick(&cards).clone(),
            "suspended",
            json!(true),
        ));
    }
    (out, cards)
}

/// [rebuilt] = 当成复习库重建出来的集合：带作者 HLC / 服务器时刻的日志是本机新写的，原来的四样抄在 `extra` 里。
fn load(t: &Truth<'_>, col: i64, bodies: &[Body4], rebuilt: bool) {
    if rebuilt {
        let to = id(0xce);
        let dir = format!("{REBUILT_DIR_PREFIX}{}", to.text());
        t.tx(|t| t.rebind(col, &to, &dir)).unwrap();
    }
    let cfg = json!({"defaultDeck": id(DECK).text()}).to_string();
    t.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
        .unwrap();
    t.tx(|t| {
        let mut ix = Index::new(t, col);
        // 带旧 HLC / 服务器时刻的日志只能是承袭来的（另一台设备的槽），别的是本机原生写入。
        let (mut own, mut old) = (0u64, 0u64);
        for b in bodies {
            if matches!(b, Body4::Log(l) if l.hlc.is_some() || l.server_time.is_some()) {
                old += 1;
                if rebuilt {
                    own += 1;
                    let b = recorded(b, old);
                    native(
                        t,
                        &mut ix,
                        col,
                        &op(0xa1, own, 2 * T0 + own as i64, &[], &b),
                    );
                    continue;
                }
                heritage(t, &mut ix, col, op(0xd1, old, 2 * T0 + old as i64, &[], b));
            } else {
                own += 1;
                native(t, &mut ix, col, &op(0xa1, own, 2 * T0 + own as i64, &[], b));
            }
        }
        ix.settle()?;
        Ok(())
    })
    .unwrap();
}

/// 重建时抄过来的样子（`cache.rs` [LogSource]）；一半带着原来的卡与日志 ID。
fn recorded(b: &Body4, n: u64) -> Body4 {
    let Body4::Log(l) = b else { return b.clone() };
    let mut l = l.clone();
    let source = LogSource {
        hlc: l.hlc.as_ref().map(StampHlc::text),
        server_time: l.server_time,
        card: (n % 2 == 0).then(|| U1.to_owned()),
        id: (n % 2 == 0).then(|| format!("0193a1b2-0000-7000-8000-{:012x}", 0xffff - n)),
    };
    source.put(&mut l);
    Body4::Log(l)
}

fn deck_cards(t: &Truth<'_>, col: i64) -> Vec<String> {
    t.conn()
        .prepare("SELECT id FROM cards WHERE col = ?1 AND hidden = 0 ORDER BY id")
        .unwrap()
        .query_map([col], |r| r.get::<_, Ref>(0))
        .unwrap()
        .map(|r| r.unwrap().text())
        .collect()
}

fn bits(s: &TrainingSet) -> Vec<u32> {
    s.delta_days.iter().map(|d| d.to_bits()).collect()
}

#[test]
fn direct_reads_give_the_same_training_set_as_the_replay_path() {
    compare(false);
}

/// 重建出来的库：直读与重放看到的是同一份来历。
#[test]
fn direct_reads_of_a_rebuilt_library_use_the_recorded_sources() {
    compare(true);
}

fn compare(rebuilt: bool) {
    let (mut items, mut aliased, mut resets) = (0usize, 0i64, 0usize);
    for seed in 0..80u64 {
        with(|t, col| {
            let (bodies, raw) = random_library(&mut Rng(seed));
            load(t, col, &bodies, rebuilt);
            resets += bodies
                .iter()
                .filter(|b| matches!(b, Body4::Log(l) if l.intent == Intent::Reset))
                .count();
            aliased += t
                .conn()
                .query_row(
                    "SELECT count(*) FROM alias_ix a JOIN log_ix l ON l.col = a.col AND l.id = a.id WHERE a.canon != a.id",
                    [],
                    |r| r.get::<_, i64>(0),
                )
                .unwrap();
            let decks = TrainingScope::Decks(vec![id(DECK).text()]);
            let cards = TrainingScope::Cards(raw.iter().map(Key::text).collect());
            for alg in [Alg::Fsrs6, Alg::Fsrs7] {
                for scope in [&decks, &cards] {
                    let old = replayed_training_set(t, col, scope, alg, &D).unwrap();
                    for scan_from in [0, usize::MAX] {
                        let new =
                            training_set_by(t, col, scope, alg, &D, true, &|| Ok(()), scan_from)
                                .unwrap();
                        assert_eq!(new, old, "seed {seed} {alg:?} scan_from {scan_from}");
                        assert_eq!(bits(&new), bits(&old), "seed {seed} {alg:?}");
                    }
                    items += old.item_cards.len();
                }
            }
            assert!(!deck_cards(t, col).is_empty());
        });
    }
    assert!(items > 2_000, "{items}");
    assert!(aliased > 100, "{aliased}");
    assert!(resets > 50, "{resets}");
}

/// 取消（或关库）在任何一次检查上报错都原样冒出来，不留读事务。
#[test]
fn a_cancelled_read_stops_at_the_next_check() {
    use std::cell::Cell;
    with(|t, col| {
        let (bodies, _) = random_library(&mut Rng(7));
        load(t, col, &bodies, false);
        let scope = TrainingScope::Decks(vec![id(DECK).text()]);
        let run = |stop_at: usize| {
            let seen = Cell::new(0usize);
            let got = training_set_by(
                t,
                col,
                &scope,
                Alg::Fsrs7,
                &D,
                false,
                &|| {
                    seen.set(seen.get() + 1);
                    if seen.get() == stop_at {
                        Err("cancelled".to_owned())
                    } else {
                        Ok(())
                    }
                },
                0,
            );
            (got, seen.get())
        };
        let (full, checks) = run(usize::MAX);
        assert!(full.is_ok());
        assert!(checks >= 4, "{checks}");
        for k in 1..=checks {
            let (got, seen) = run(k);
            assert_eq!(got.unwrap_err(), "cancelled");
            assert_eq!(seen, k, "nothing runs after the failed check");
            assert!(t.conn().is_autocommit());
        }
    });
}

/// 取训练集的逐卡 / 逐条成本：没有前身链接的卡不逐卡读修改记录，评分与导入锚点不拼投影行 JSON；只有手动改过排程的那张卡
/// 才重放。断言次数，不断言耗时。
#[test]
fn only_manually_rescheduled_cards_pay_for_a_replay() {
    use crate::store::gen4::derive::cost;
    with(|t, col| {
        let (bodies, cards) = random_library(&mut Rng(3));
        let mut bodies: Vec<Body4> = bodies
            .into_iter()
            .filter(|b| {
                !matches!(b, Body4::Log(_))
                    && !matches!(b, Body4::Edit(e) if e.kind == EntKind::Card)
            })
            .collect();
        let mut n = 0u64;
        let mut log = |card: &Key, kind: &str, intent: Intent| {
            n += 1;
            Body4::Log(Log4 {
                id: Key::Uuid(Id(u128::from(n).to_be_bytes())),
                card: card.clone(),
                note: None,
                kind: kind.into(),
                rating: (kind == "review").then_some(3),
                rtype: if kind == "review" { "learn" } else { "manual" }.into(),
                at: T0 + n as i64 * DAY_MS,
                intent,
                res: Some(json!({"queue": "review", "ivl": 3, "reps": 1, "lapses": 0, "step": 0, "scheduler": "fushi"}).to_string()),
                extra: json!({"sc": Config::default().to_json()}).to_string(),
                ..sample_log()
            })
        };
        for c in &cards {
            bodies.push(log(c, "importAnchor", Intent::Absolute));
            for _ in 0..4 {
                bodies.push(log(c, "review", Intent::Answer));
            }
        }
        let plain = bodies.clone();
        let reset = log(&cards[0], "manual", Intent::Reset);
        let scope = TrainingScope::Decks(vec![id(DECK).text()]);
        let run = |t: &Truth<'_>, col: i64| {
            let (rows, lines) = (cost::get(&cost::LOG_ROWS), cost::get(&cost::LINE_BUILDS));
            let set =
                training_set_by(t, col, &scope, Alg::Fsrs7, &D, false, &|| Ok(()), 0).unwrap();
            (
                set.item_cards.len(),
                cost::get(&cost::LOG_ROWS) - rows,
                cost::get(&cost::LINE_BUILDS) - lines,
            )
        };
        load(t, col, &plain, false);
        let (items, rows, lines) = run(t, col);
        assert!(items >= 3 * deck_cards(t, col).len(), "{items}");
        assert_eq!(
            (rows, lines),
            (0, 0),
            "nothing is rendered or looked up per card"
        );
        with(|t, col| {
            bodies.push(reset.clone());
            load(t, col, &bodies, false);
            let (_, rows, _) = run(t, col);
            assert!((1..=20).contains(&rows), "only the reset card: {rows}");
        });
    });
}
