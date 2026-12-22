//! 彻底清除在两代集合之间的传递（`collection_rebuild.rs` 文件头「彻底清除与保留的旧集合」）。
//!
//! 清除只在它落进的那个集合里生效；重建之后同一份内容在另一个集合里还有一份，清除不跟过去，内容就从那边回来。三处补：
//!
//! 1. **切换到别的设备重建好的那份时**（[plan] / [apply]，[super::switch] 的写事务里现算现做，不靠之前的核对）：一边清掉过、另一边
//!    没有清过的实体，另一边也清：本机清的、受信设备同步来的在新集合里清；新集合里受信设备清掉的，在就要留作旧库的这份里清（同一个
//!    集合里收到这条清除时的结果就是这样）。清除之后又写过东西的（[Gone::rewritten]），另一边连历史一起清、换成清除那一边现在的
//!    内容——不管眼下的内容是不是已经相同：历史里仍有清除之前的原文；另一边那份是旧内容还是对方后来改的也分不出（时刻是各设备自己
//!    报的，不能拿来判），所以眼下不同的一定先给用户看过（[Plan::rewrites]）。重建的那台那时已经执行过
//!    的清除不往新集合里做（清单里写着，[Base]）：清掉的没有带进去，那里现在有的是之后写的，再清就是把新内容清给所有设备。
//!    要清的里有清的那一边没见过的新内容、或清单没写分不清先后的，先给用户看过（[Plan::unseen]）。两份分开（重建）之后两边各自
//!    清过又写的互不再动：剩下的是对方从没见过的新内容，按普通差异给用户看（[todo_in] 的 `apart`、[returning]）；分开之前清过、又写
//!    过的已经带进了重建库，和别的内容一样清。核对（[super::refuse]）先按同一份 [Plan] 把两侧的内容表改成清完之后的样子
//!    （[Plan::preview]）再比，用户看到的差异就是切换之后的差异。
//! 2. **切换之后**（[settle]，每个写事务提交之前）：现在的库里又有内容被清除（不管哪台设备发的），保留着的旧集合一起清。本机
//!    `purge` 命令不走这里：它自己问用户要不要连旧库一起清（[super::purge_kept]）。哪一份旧集合都一样：里面有这边没见过的写入
//!    （[written_since]，凭来历 [Kin] 判断，说不清的也算），就不替用户清，记成等他决定；他换过去、同步之后再定（[super::clear_pending]）。
//! 3. 建暂存集合期间：[super::purge_kept] 与抹除计数。
//!
//! 哪些东西被清过记在 `erased`（`schema.rs`）：实体的清除本来就点名实体，由 `purge_ix` 上的触发器抄来（没有内容可清的也有）；查词的
//! 清除只点名那个集合里的操作号，换一个集合就对不上了，只有清的那一刻知道是哪条查词，由 `Truth::note_erased` 写。`todo` = 还没往
//! 保留的旧集合里做。
//!
//! 每条清除在另一份库里怎么处置的记在 `carried`，只有三种：清掉了、用户决定留着、等用户决定（[dispose] 是唯一写它的判定）。两份库的
//! 身份归并可以不同（一份认出两个 ID 是同一条、另一份没有），一律按类里全部成员去找（[over]），记在找到的那个上。切换时要用户决定的跟着
//! 内容搬到新的那份（[Plan::apply]）；换回、并进来之后头一次碰上的两份从头对一遍（`collection_met/`，[settle]）。测试里每个写事务都核对
//! 没有第四种（[audit]）。

use std::collections::{BTreeMap, BTreeSet};

use super::*;
use crate::store::gen4::derive::LOOKUP_TARGET;
use crate::sync2::vv::OpId;

/// 集合里彻底清除过的实体：清完就没有了的，与清除之后又写过东西的。规范 ID。
pub(super) struct Gone {
    pub(super) dead: BTreeSet<(i64, Ref)>,
    pub(super) rewritten: BTreeSet<(i64, Ref)>,
}

pub(super) fn gone(ix: &mut Index<'_, '_>) -> Result<Gone, String> {
    let mut out = Gone {
        dead: BTreeSet::new(),
        rewritten: BTreeSet::new(),
    };
    for (kind, ent) in ix.purged_entities()? {
        let canon = ix.canonical(&ent)?;
        // 清除之后又写过东西的是活的（`weigh.rs`：见过清除的写入留着），照样算内容；`deleted` 不算（清除本来就带一条）。
        let alive = ix
            .class_winners(kind, &canon)?
            .iter()
            .any(|w| w.key != "deleted")
            || (kind == EntKind::Note && !ix.class_tags(&canon)?.is_empty());
        let set = if alive {
            &mut out.rewritten
        } else {
            &mut out.dead
        };
        set.insert((kind as i64, canon));
    }
    Ok(out)
}

/// 在集合 [to] 里要补做的：集合 [from] 里清掉的（[g]）里，清了就没有的、清完又写过的各是哪些（[to] 的规范 ID）。切换（[plan]，两个
/// 方向）用它。[to] 里早已没有的不动。[to] 自己也清过、之后又写过的，里面仍可能是这次清掉的内容——两份曾经是同一份——照样清；只有
/// [apart] 里的例外：剩下的是另一边从没见过的新内容，不能不说一声就丢（按普通差异给用户看）。
fn todo_in(
    t: &Truth<'_>,
    from: i64,
    g: &Gone,
    to: i64,
    apart: &BTreeSet<(i64, Ref)>,
) -> Result<(Vec<(i64, Ref)>, Vec<(i64, Ref)>), String> {
    let mut skip = gone(&mut Index::new(t, to))?.dead;
    skip.extend(apart.iter().cloned());
    let left = |list: &BTreeSet<(i64, Ref)>, skip: &BTreeSet<(i64, Ref)>| {
        let (a, mut b) = (Index::new(t, from), Index::new(t, to));
        let mut out = BTreeSet::new();
        for e in list {
            for e in over(&a, &b, e)? {
                if !skip.contains(&e) && has(&mut b, &e)? {
                    out.insert(e);
                }
            }
        }
        Ok::<_, String>(out.into_iter().collect())
    };
    Ok((left(&g.dead, &skip)?, left(&g.rewritten, apart)?))
}

/// 集合 [a] 的实体 [e] 在集合 [b] 里是哪几个（规范 ID）：两份的身份归并可以不同，[a] 里并成一个的在 [b] 里可能还是几个。
fn over(
    a: &Index<'_, '_>,
    b: &Index<'_, '_>,
    (kind, id): &(i64, Ref),
) -> Result<BTreeSet<(i64, Ref)>, String> {
    if *kind == LOOKUP_TARGET {
        return Ok(BTreeSet::from([(*kind, id.clone())]));
    }
    let mut out = BTreeSet::new();
    for m in a.class_of(id)? {
        out.insert((*kind, b.canonical(&m)?));
    }
    Ok(out)
}

/// 集合里有没有实体 [e]（规范 ID）的内容。
fn has(ix: &mut Index<'_, '_>, (k, id): &(i64, Ref)) -> Result<bool, String> {
    let kind = EntKind::ALL[*k as usize];
    Ok(ix.definition(id)?.is_some_and(|d| d.0 == *k)
        || !ix.class_winners(kind, id)?.is_empty()
        || (kind == EntKind::Note && !ix.class_tags(id)?.is_empty()))
}

/// [to] 里的实体 [e] 还并着别的、[from] 里仍活着（没清过，[g]）的内容：照清掉的那个清，会把它们一起带走。
fn joined_with_live(
    t: &Truth<'_>,
    from: i64,
    g: &Gone,
    to: i64,
    e: &(i64, Ref),
) -> Result<bool, String> {
    if e.0 == LOOKUP_TARGET {
        return Ok(false);
    }
    let mut a = Index::new(t, from);
    for m in Index::new(t, to).class_of(&e.1)? {
        let c = (e.0, a.canonical(&m)?);
        if !g.dead.contains(&c) && !g.rewritten.contains(&c) && has(&mut a, &c)? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// 一份集合的内容带进重建库那一刻的样子（[super::base_of]）。清单是受信的人签的才走得到这里不问就换；写错了最多是多问或少补。
pub(super) struct Base {
    seen: Value,
    held: BTreeSet<(String, u64)>,
}

impl Base {
    pub(super) fn parse(v: &Value) -> Option<Base> {
        if !v["seen"].is_object() {
            return None;
        }
        let mut held = BTreeSet::new();
        for h in v["held"].as_array()? {
            held.insert((h[0].as_str()?.to_owned(), h[1].as_u64()?));
        }
        Some(Base {
            seen: v["seen"].clone(),
            held,
        })
    }

    /// 原库那时见过这条操作。
    fn seen(&self, p: &OpId) -> bool {
        covers(&self.seen, p)
    }

    /// 原库那时已经执行过这条清除：清掉的没有带进重建库，那里现在有的是之后写的。
    fn executed(&self, p: &OpId) -> bool {
        self.seen(p) && !self.held.contains(&(p.device.text(), p.seq))
    }
}

/// 写成 JSON 的版本向量盖住 [p]。
fn covers(vv: &Value, p: &OpId) -> bool {
    p.seq <= vv[p.device.text()].as_u64().unwrap_or(0)
}

/// 几份集合之间谁的内容带进了谁（[super::LINEAGE_PREFIX]）。
struct Kin(BTreeMap<String, Value>);

impl Kin {
    /// [staged] = 还没切换过去的那份的来历（清单里写的）。
    fn load(t: &Truth<'_>, staged: Option<(&Id, Value)>) -> Result<Kin, String> {
        let mut m: BTreeMap<String, Value> = keyed_by_collection(t, LINEAGE_PREFIX)?
            .into_iter()
            .collect();
        if let Some((id, v)) = staged {
            m.insert(id.text(), v);
        }
        Ok(Kin(m))
    }

    /// 集合 [from] 带进重建库 [to] 那一刻的样子；[to] 不是从它建的 = None。
    fn base(&self, from: &Id, to: &Id) -> Option<Base> {
        Base::parse(&self.0.get(&to.text())?[from.text()])
    }

    /// 直接的一步：[a] 的哪些操作的内容 [b] 里也有（版本向量），与 [b] 走到哪一步时就有了（没记 = null）。
    fn step(&self, a: &str, b: &str) -> Option<(&Value, &Value)> {
        let rec = |from: &str, to: &str| {
            self.0
                .get(to)
                .map(|m| &m[from])
                .filter(|r| r["seen"].is_object())
        };
        // [b] 照 [a] 建的：建的那一刻 [a] 有的。
        if let Some(r) = rec(a, b) {
            return Some((&r["seen"], &r["built"]));
        }
        // [a] 照 [b] 建的：照着写出来的那些。
        rec(b, a)
            .filter(|r| r["built"].is_object())
            .map(|r| (&r["built"], &r["seen"]))
    }

    /// 集合 [a] 的哪些操作的内容确定也在 [b] 里（几个版本向量之并）。隔着别的集合的，只有中间那份把它带过去的那一刻已经有了才算；
    /// 说不清的不算——不在里面的就是 [b] 那边没见过的。
    fn known(&self, a: &Id, b: &Id) -> Vec<&Value> {
        let (from, to) = (a.text(), b.text());
        let mut names: BTreeSet<&str> = BTreeSet::new();
        for (n, v) in &self.0 {
            names.insert(n);
            names.extend(v.as_object().into_iter().flatten().map(|(k, _)| k.as_str()));
        }
        let mut out = Vec::new();
        let mut seen: BTreeSet<&str> = BTreeSet::from([from.as_str()]);
        // 从 [a] 出发一层层找：(到了哪份, 带过去的操作, 那份走到哪一步时有了)。
        let mut edge: Vec<(&str, Option<(&Value, &Value)>)> = vec![(from.as_str(), None)];
        while let Some((at, via)) = edge.pop() {
            for next in &names {
                if seen.contains(next) {
                    continue;
                }
                let Some((took, then)) = self.step(at, next) else {
                    continue;
                };
                let known = match via {
                    None => took,
                    Some((known, since)) if within(since, took) => known,
                    Some(_) => continue,
                };
                if **next == to {
                    out.push(known);
                } else {
                    seen.insert(next);
                    edge.push((next, Some((known, then))));
                }
            }
        }
        out
    }
}

/// 版本向量 [a] 不超过 [b]；没记着的说不清 = 假。
fn within(a: &Value, b: &Value) -> bool {
    a.as_object().is_some_and(|m| {
        m.iter()
            .all(|(d, s)| s.as_u64().unwrap_or(u64::MAX) <= b[d].as_u64().unwrap_or(0))
    })
}

/// 实体 [e]（查词：`kind` = [LOOKUP_TARGET]）在集合 [col] 里会被清掉的内容（字段与标签；复习记录不随清除走）中，有没有不在 [known]（[Kin::known]）里的写入：
/// 清掉它们，别处就再也没有了，所以要先问用户。这条判据只在这里。
fn written_since(
    t: &Truth<'_>,
    col: i64,
    (kind, id): &(i64, Ref),
    known: &[&Value],
) -> Result<bool, String> {
    let ks = |q: &str, ent: &Ref| -> Result<Vec<i64>, String> {
        let mut stmt = t.conn().prepare_cached(q).map_err(sql)?;
        let rows = stmt
            .query_map(params![col, ent], |r| r.get(0))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)
    };
    let mut ops: Vec<OpId> = Vec::new();
    let mut keys: Vec<i64> = Vec::new();
    if *kind == LOOKUP_TARGET {
        keys = ks("SELECT k FROM lookup_ix WHERE col = ?1 AND id = ?2", id)?;
    } else {
        let kind = EntKind::ALL[*kind as usize];
        let mut ix = Index::new(t, col);
        let canon = ix.canonical(id)?;
        let won = ix.class_winners(kind, &canon)?;
        ops.extend(won.iter().filter(|w| w.key != "deleted").map(|w| w.op));
        if kind == EntKind::Note {
            for m in ix.class_of(&canon)? {
                keys.extend(ks(
                    "SELECT k FROM tag_ix WHERE col = ?1 AND note = ?2 AND state >= 0",
                    &m,
                )?);
            }
        }
    }
    for k in keys {
        ops.push(t.id_of_key(k)?);
    }
    Ok(ops.iter().any(|p| !known.iter().any(|vv| covers(vv, p))))
}

/// 集合 [col] 里清过的实体中，那次清除满足 [f] 的。
fn purged_where(
    t: &Truth<'_>,
    col: i64,
    f: impl Fn(&OpId) -> bool,
) -> Result<BTreeSet<(i64, Ref)>, String> {
    let ix = Index::new(t, col);
    let mut stmt = t
        .conn()
        .prepare_cached("SELECT ekind, ent, k FROM purge_ix WHERE col = ?1 AND state = 1")
        .map_err(sql)?;
    let rows = stmt
        .query_map([col], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)?)))
        .map_err(sql)?;
    let mut out = BTreeSet::new();
    for r in rows {
        let (kind, ent, k): (i64, Ref, i64) = r.map_err(sql)?;
        if kind != LOOKUP_TARGET && f(&t.id_of_key(k)?) {
            out.insert((kind, ix.canonical(&ent)?));
        }
    }
    Ok(out)
}

/// 切换时两边各要补清什么。
#[derive(Default)]
pub(super) struct Plan {
    /// 在新集合里清掉的。
    new_dead: Vec<(i64, Ref)>,
    /// 在新集合里清掉、再写上本机现在的内容的。
    new_rewrite: Vec<(i64, Ref)>,
    new_lookups: Vec<Ref>,
    /// 在旧集合里清掉的。
    old_dead: Vec<(i64, Ref)>,
    /// 在旧集合里清掉、再写上新集合里现在的内容的。
    old_rewrite: Vec<(i64, Ref)>,
    old_lookups: Vec<Ref>,
    /// 要清掉的里，清的那一边没见过的内容（或说不清见没见过）：哪一侧（真 = 新集合）、哪个。先给用户看过。
    unseen: Vec<(bool, (i64, Ref))>,
}

/// 内容表里借来单独摊一个实体的两侧。
const SIDE_NEW: i64 = 2;
const SIDE_OLD: i64 = 3;

fn scan_one(
    t: &Truth<'_>,
    items: &Items,
    col: i64,
    side: i64,
    (kind, id): &(i64, Ref),
) -> Result<(), String> {
    items.clear(side)?;
    let mut s = Scan {
        t,
        items,
        ix: Index::new(t, col),
        side,
        unresolved: 0,
    };
    let canon = s.ix.canonical(id)?;
    s.entity(EntKind::ALL[*kind as usize], &canon)
}

/// 集合 [col] 的实体 [e] 摊好加进 [side] 侧。
fn copy_one(
    t: &Truth<'_>,
    items: &Items,
    col: i64,
    e: &(i64, Ref),
    side: i64,
) -> Result<(), String> {
    scan_one(t, items, col, SIDE_NEW, e)?;
    items
        .0
        .prepare_cached(
            "INSERT OR REPLACE INTO items (side, key, val, what, ord, sub, kind, body) \
             SELECT ?1, key, val, what, ord, sub, kind, body FROM items WHERE side = 2",
        )
        .map_err(sql)?
        .execute([side])
        .map_err(sql)?;
    Ok(())
}

/// 实体 [e] 在 [to] 里有内容、又与 [from] 里现在的不同。
fn differs(
    t: &Truth<'_>,
    items: &Items,
    from: i64,
    to: i64,
    e: &(i64, Ref),
) -> Result<bool, String> {
    scan_one(t, items, to, SIDE_NEW, e)?;
    scan_one(t, items, from, SIDE_OLD, e)?;
    let n = |a: i64, b: i64| -> Result<i64, String> {
        items
            .0
            .prepare_cached(
                "SELECT COUNT(*) FROM items a WHERE a.side = ?1 AND NOT EXISTS \
                 (SELECT 1 FROM items b WHERE b.side = ?2 AND b.key = a.key AND b.val = a.val)",
            )
            .map_err(sql)?
            .query_row([a, b], |r| r.get(0))
            .map_err(sql)
    };
    let there = items.count("SELECT COUNT(*) FROM items WHERE side = 2")? > 0;
    let out = there && (n(SIDE_NEW, SIDE_OLD)? > 0 || n(SIDE_OLD, SIDE_NEW)? > 0);
    items.clear(SIDE_NEW)?;
    items.clear(SIDE_OLD)?;
    Ok(out)
}

/// [from] 里清掉了、此刻也确实没有、[to] 里还有的查词，只算清它的那条清除满足 [by]（操作主键）的。清掉它的作者不用再核：内容只在作者受信时才会落成空洞（`weigh.rs`），受信
/// 之后收不回去（`writes_local.rs` `trust`）。
fn lookups_left_in(
    t: &Truth<'_>,
    from: i64,
    to: i64,
    by: impl Fn(i64) -> Result<bool, String>,
) -> Result<Vec<Ref>, String> {
    let mut stmt = t
        .conn()
        .prepare_cached(
            "SELECT e.id, e.k FROM erased e WHERE e.col = ?1 AND e.kind = ?2 \
             AND NOT EXISTS (SELECT 1 FROM lookup_ix l WHERE l.col = ?1 AND l.id = e.id) \
             AND EXISTS (SELECT 1 FROM lookup_ix l WHERE l.col = ?3 AND l.id = e.id)",
        )
        .map_err(sql)?;
    let rows = stmt
        .query_map([from, LOOKUP_TARGET, to], |r| {
            Ok((r.get::<_, Ref>(0)?, r.get::<_, i64>(1)?))
        })
        .map_err(sql)?;
    let mut out = BTreeSet::new();
    for row in rows {
        let (id, k) = row.map_err(sql)?;
        if by(k)? {
            out.insert(id);
        }
    }
    Ok(out.into_iter().collect())
}

/// 切换到收下来的 [s] 之前两边各要补清什么（文件头第 1 条）。自己建的那份不用：它就是照现在的库建的，之后的清除另有
/// [super::Staged::current] 管。
pub(super) fn plan(t: &Truth<'_>, s: &Staged) -> Result<Plan, String> {
    let mut p = Plan::default();
    if s.built() {
        return Ok(p);
    }
    let (old, new) = (s.old.col, s.new.col);
    let base = s.base();
    let base = base.as_ref();
    let all = gone(&mut Index::new(t, old))?;
    let mut here = gone(&mut Index::new(t, old))?;
    let there = gone(&mut Index::new(t, new))?;
    // 本机的清除，重建的那台那时已经执行过的不再往新集合里做：清掉的没有带过去，那里现在有的都是之后写的。
    let fresh = purged_where(t, old, |p| !base.is_some_and(|b| b.executed(p)))?;
    here.dead.retain(|e| fresh.contains(e));
    here.rewritten.retain(|e| fresh.contains(e));
    // 新集合里：那里清过之后还在的，作者都见过那次清除（没见过的已经一起清了），是新内容；别人清过的，本机清完又写的也不往上写。
    let me = t.self_identity(new)?.map(|s| s.device);
    let mut apart = purged_where(t, new, |p| Some(p.device) != me)?;
    apart.extend(there.rewritten.iter().cloned());
    (p.new_dead, p.new_rewrite) = todo_in(t, old, &here, new, &apart)?;
    p.new_lookups = lookups_left_in(t, old, new, |k| {
        let by = t.id_of_key(k)?;
        Ok(!base.is_some_and(|b| b.executed(&by)))
    })?;
    // 旧集合里：清除在重建之后（重建的那台没见过）的。
    let seen = |p: &OpId| base.is_some_and(|b| b.seen(p));
    let apart = purged_where(t, old, |p| !seen(p))?;
    (p.old_dead, p.old_rewrite) = todo_in(t, new, &there, old, &apart)?;
    p.old_lookups = lookups_left_in(t, new, old, |_| Ok(true))?;
    // 清的那一边没见过的内容：清单没写就都算没见过。
    let kin = Kin::load(t, Some((&s.new.collection, mark_lineage(&s.mark))))?;
    let to_old = kin.known(&s.new.collection, &s.old.collection);
    let to_new = kin.known(&s.old.collection, &s.new.collection);
    let lookup = |id: &Ref| (LOOKUP_TARGET, id.clone());
    for e in p
        .new_dead
        .iter()
        .cloned()
        .chain(p.new_lookups.iter().map(lookup))
    {
        if written_since(t, new, &e, &to_old)? || joined_with_live(t, old, &all, new, &e)? {
            p.unseen.push((true, e));
        }
    }
    for e in p
        .old_dead
        .iter()
        .cloned()
        .chain(p.old_lookups.iter().map(lookup))
    {
        if written_since(t, old, &e, &to_new)? || joined_with_live(t, new, &there, old, &e)? {
            p.unseen.push((false, e));
        }
    }
    Ok(p)
}

impl Plan {
    /// 要换成清除那一边现在的内容、而眼下两边不同的：每条是哪个实体、被换掉的那份的摘要。切换之前必须先给用户看过。
    pub(super) fn rewrites(
        &self,
        t: &Truth<'_>,
        items: &Items,
        s: &Staged,
    ) -> Result<Vec<Value>, String> {
        let mut out = Vec::new();
        let (old, new) = (s.old.col, s.new.col);
        for (list, from, col) in [(&self.new_rewrite, old, new), (&self.old_rewrite, new, old)] {
            for e in list {
                if !differs(t, items, from, col, e)? {
                    continue;
                }
                scan_one(t, items, col, SIDE_NEW, e)?;
                out.push(json!([
                    e.0,
                    e.1.text(),
                    summary(items, SIDE_NEW)?["digest"]
                ]));
            }
        }
        for (at_new, e) in &self.unseen {
            if e.0 == LOOKUP_TARGET {
                out.push(json!([at_new, e.0, e.1.text()]));
                continue;
            }
            scan_one(t, items, if *at_new { new } else { old }, SIDE_NEW, e)?;
            out.push(json!([
                at_new,
                e.0,
                e.1.text(),
                summary(items, SIDE_NEW)?["digest"]
            ]));
        }
        items.clear(SIDE_NEW)?;
        Ok(out)
    }

    /// 把内容表的 0 侧（旧）与 1 侧（新）改成补清之后的样子。
    pub(super) fn preview(&self, t: &Truth<'_>, items: &Items, s: &Staged) -> Result<(), String> {
        let drop_side = |side: i64| {
            items
                .0
                .prepare_cached(
                    "DELETE FROM items WHERE side = ?1 \
                     AND key IN (SELECT key FROM items WHERE side = 2)",
                )
                .map_err(sql)?
                .execute([side])
                .map_err(sql)
        };
        for e in self.new_dead.iter().chain(&self.new_rewrite) {
            scan_one(t, items, s.new.col, SIDE_NEW, e)?;
            drop_side(1)?;
        }
        for e in &self.new_rewrite {
            copy_one(t, items, s.old.col, e, 1)?;
        }
        for e in self.old_dead.iter().chain(&self.old_rewrite) {
            scan_one(t, items, s.old.col, SIDE_NEW, e)?;
            drop_side(0)?;
        }
        for e in &self.old_rewrite {
            copy_one(t, items, s.new.col, e, 0)?;
        }
        items.clear(SIDE_NEW)?;
        for (side, ids) in [(1, &self.new_lookups), (0, &self.old_lookups)] {
            for id in ids {
                let key = short(&[&[What::Lookup as u8], id.text().as_bytes()]);
                items
                    .0
                    .prepare_cached("DELETE FROM items WHERE side = ?1 AND key = ?2")
                    .map_err(sql)?
                    .execute(params![side, key.as_slice()])
                    .map_err(sql)?;
            }
        }
        Ok(())
    }

    /// 在切换的写事务里做。两边之间每条清除都处置过了（清掉的、用户看过的），记下来（[record]）。返回清了几样。
    pub(super) fn apply(
        &self,
        t: &Truth<'_>,
        items: &Items,
        s: &Staged,
        now: i64,
    ) -> Result<usize, String> {
        let (old, new) = (s.old.col, s.new.col);
        let (at_old, at_new) = (written(t, old)?, written(t, new)?);
        purge_there(t, new, &self.new_dead, &self.new_lookups, now)?;
        replace_there(t, items, old, new, &self.new_rewrite, now)?;
        purge_there(t, old, &self.old_dead, &self.old_lookups, now)?;
        replace_there(t, items, new, old, &self.old_rewrite, now)?;
        for (from, to) in [(old, new), (new, old)] {
            let (a, b) = (Index::new(t, from), Index::new(t, to));
            for (kind, id, k) in effective(t, from)? {
                for e in over(&a, &b, &(kind, id))? {
                    record(t, to, &e, &by_of(t, k)?, CLEARED, false)?;
                }
            }
            set_met(t, to, from)?;
        }
        // 要用户决定的、决定留着的跟着内容走：重建库里也有同样的内容，也还没定。
        let (a, b) = (Index::new(t, old), Index::new(t, new));
        for (e, by, state) in records(t, old)? {
            if state == CLEARED && !s.built() {
                continue;
            }
            for e in over(&a, &b, &e)? {
                if state == CLEARED || written_since(t, new, &e, &[])? {
                    record(t, new, &e, &by, state, false)?;
                }
            }
        }
        if s.built() {
            copy_met(t, old, new)?;
        }
        let profile = &s.old.profile;
        echo(t, profile, new, at_new, old)?;
        echo(t, profile, old, at_old, new)?;
        Ok(self.new_dead.len()
            + self.new_rewrite.len()
            + self.new_lookups.len()
            + self.old_dead.len()
            + self.old_rewrite.len()
            + self.old_lookups.len())
    }
}

/// 集合 [to] 里的 [entities] 换成集合 [from] 里现在的内容：清掉（连历史）再照着写一遍。
fn replace_there(
    t: &Truth<'_>,
    items: &Items,
    from: i64,
    to: i64,
    entities: &[(i64, Ref)],
    now: i64,
) -> Result<(), String> {
    purge_there(t, to, entities, &[], now)?;
    // 几个实体在 [from] 里是同一个的只写一遍。
    let ix = Index::new(t, from);
    let mut sources = BTreeSet::new();
    for (kind, id) in entities {
        for m in Index::new(t, to).class_of(id)? {
            sources.insert((*kind, ix.canonical(&m)?));
        }
    }
    for e in &sources {
        scan_one(t, items, from, SIDE_OLD, e)?;
        let mut stmt = items
            .0
            .prepare_cached("SELECT kind, body FROM items WHERE side = 3 ORDER BY ord, sub, key")
            .map_err(sql)?;
        let mut rows = stmt.query([]).map_err(sql)?;
        let mut nat = Native::open(t, to)?;
        let mut ix = Index::new(t, to);
        while let Some(r) = rows.next().map_err(sql)? {
            let bytes: Vec<u8> = r.get(1).map_err(sql)?;
            let body = Body4::decode(r.get(0).map_err(sql)?, BODY_FMT, &bytes)
                .map_err(|e| format!("collection_rebuild: {e:?}"))?;
            nat.write(&mut ix, body, now)?;
        }
        ingest_settle(t, &mut ix, to, Settle::Incremental)?;
    }
    items.clear(SIDE_OLD)
}

/// 在集合 [col] 里彻底清除 [entities] 与 [lookups]：与用户自己清是同一条命令路径（关联的查词、别名类、字节层收尾）。
fn purge_there(
    t: &Truth<'_>,
    col: i64,
    entities: &[(i64, Ref)],
    lookups: &[Ref],
    now: i64,
) -> Result<(), String> {
    for kind in EntKind::ALL {
        let ids: Vec<String> = entities
            .iter()
            .filter(|(k, _)| *k == kind as i64)
            .map(|(_, id)| id.text())
            .collect();
        if ids.is_empty() {
            continue;
        }
        let v = super::super::writes::purge(
            t,
            col,
            &json!({"now": now, "kind": kind.wire(), "entities": ids}),
        )?;
        if v["foreign"].as_array().is_some_and(|f| !f.is_empty()) {
            return Err("collection_rebuild: a purge could not be carried over".to_owned());
        }
    }
    super::super::lookups::purge_ids(t, col, lookups, now)
}

// ---------------------------------------------------------------------- 一条清除在每一份里的处置

/// `carried.state`：已经清掉（或本来就没有）/ 用户决定留着 / 等用户决定。
const CLEARED: i64 = 0;
const LEFT: i64 = 1;
const WAITING: i64 = 2;

/// 一条生效的清除管到了谁：(种类, ID, 清除的操作主键)。
type Hit = (i64, Ref, i64);

/// 集合 [col] 里此刻生效的全部清除。
fn effective(t: &Truth<'_>, col: i64) -> Result<Vec<Hit>, String> {
    hits(
        t,
        col,
        "SELECT ekind, ent, k FROM purge_ix WHERE col = ?1 AND state = 1 AND ekind <> 101 \
         UNION ALL SELECT kind, id, k FROM erased WHERE col = ?1 AND kind = 101",
    )
}

/// 其中还没拿去问保留着的旧集合的。
fn fresh_hits(t: &Truth<'_>, col: i64) -> Result<Vec<Hit>, String> {
    hits(
        t,
        col,
        "SELECT kind, id, k FROM erased INDEXED BY erased_todo WHERE col = ?1 AND todo = 1 ORDER BY kind, id, k",
    )
}

fn hits(t: &Truth<'_>, col: i64, q: &str) -> Result<Vec<Hit>, String> {
    let rows: Vec<Hit> = t
        .conn()
        .prepare_cached(q)
        .map_err(sql)?
        .query_map([col], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut live = t
        .conn()
        .prepare_cached(
            "SELECT 1 FROM purge_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 AND k = ?4 AND state = 1",
        )
        .map_err(sql)?;
    let mut again = t
        .conn()
        .prepare_cached("SELECT 1 FROM lookup_ix WHERE col = ?1 AND id = ?2")
        .map_err(sql)?;
    let mut out = Vec::with_capacity(rows.len());
    for (kind, id, k) in rows {
        // 作者后来不受信的不生效（再受信时触发器重新标上）；又记回来的查词不算清掉。
        let on = if kind == LOOKUP_TARGET {
            !again.exists(params![col, id]).map_err(sql)?
        } else {
            live.exists(params![col, kind, id, k]).map_err(sql)?
        };
        if on {
            out.push((kind, id, k));
        }
    }
    Ok(out)
}

/// 清除 [k] 的写法（`carried.by`）：操作号在哪份库里都不重复，主键会随集合删掉而复用。
fn by_of(t: &Truth<'_>, k: i64) -> Result<String, String> {
    let p = t.id_of_key(k)?;
    Ok(format!("{}:{}", p.device.text(), p.seq))
}

/// 记下清除 [by] 在集合 [col] 的实体 [e] 上的处置。[over] = 改掉以前记的，不然以前记的算数。
fn record(
    t: &Truth<'_>,
    col: i64,
    (kind, id): &(i64, Ref),
    by: &str,
    state: i64,
    over: bool,
) -> Result<(), String> {
    t.conn()
        .prepare_cached(if over {
            "INSERT INTO carried (col, kind, id, by, state) VALUES (?1, ?2, ?3, ?4, ?5) \
             ON CONFLICT(col, kind, id, by) DO UPDATE SET state = excluded.state"
        } else {
            "INSERT INTO carried (col, kind, id, by, state) VALUES (?1, ?2, ?3, ?4, ?5) \
             ON CONFLICT(col, kind, id, by) DO NOTHING"
        })
        .map_err(sql)?
        .execute(params![col, kind, id, by, state])
        .map_err(sql)?;
    Ok(())
}

/// 集合 [col] 里记着的全部处置。
fn records(t: &Truth<'_>, col: i64) -> Result<Vec<((i64, Ref), String, i64)>, String> {
    t.conn()
        .prepare_cached("SELECT kind, id, by, state FROM carried WHERE col = ?1")
        .map_err(sql)?
        .query_map([col], |r| {
            Ok(((r.get(0)?, r.get(1)?), r.get(2)?, r.get(3)?))
        })
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)
}

/// 集合 [col] 的实体 [e] 上记着的处置：清除 → 哪一种。
fn recorded(
    t: &Truth<'_>,
    col: i64,
    (kind, id): &(i64, Ref),
) -> Result<BTreeMap<String, i64>, String> {
    t.conn()
        .prepare_cached("SELECT by, state FROM carried WHERE col = ?1 AND kind = ?2 AND id = ?3")
        .map_err(sql)?
        .query_map(params![col, kind, id], |r| Ok((r.get(0)?, r.get(1)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)
}

/// `collection_met/<集合标识>/<另一份>`：另一份里以前的清除在这份里都处置过了，之后只看新的。
const MET_PREFIX: &str = "collection_met/";

fn met_key(t: &Truth<'_>, col: i64, with: i64) -> Result<String, String> {
    let id = |c: i64| -> Result<String, String> {
        Ok(t.binding(c)?.map_or(String::new(), |b| b.collection.text()))
    };
    Ok(format!("{MET_PREFIX}{}/{}", id(col)?, id(with)?))
}

fn set_met(t: &Truth<'_>, col: i64, with: i64) -> Result<(), String> {
    meta_put(t, &met_key(t, col, with)?, "1")
}

/// [new] 是照 [old] 建的：[old] 和谁对过，[new] 就和谁对过。
fn copy_met(t: &Truth<'_>, old: i64, new: i64) -> Result<(), String> {
    let id = |c: i64| -> Result<String, String> {
        Ok(t.binding(c)?.map_or(String::new(), |b| b.collection.text()))
    };
    let (from, to) = (id(old)?, id(new)?);
    for (rest, _) in keyed_by_collection(t, &format!("{MET_PREFIX}{from}/"))? {
        if rest != to {
            meta_put(t, &format!("{MET_PREFIX}{to}/{rest}"), "1")?;
        }
    }
    Ok(())
}

/// 本机在集合 [col] 里写到第几条。
fn written(t: &Truth<'_>, col: i64) -> Result<u64, String> {
    Ok(match t.self_identity(col)? {
        Some(me) => t.applied(col)?.get(&me.device),
        None => 0,
    })
}

/// 本机刚在集合 [at] 里写的（第 [since] 条之后的）清除，是照集合 [of] 的清除做的：在其它几份里它不是新的一次——[of] 自己早清过，别的
/// 按那一次怎么处置的算。
fn echo(t: &Truth<'_>, profile: &str, at: i64, since: u64, of: i64) -> Result<(), String> {
    let Some(me) = t.self_identity(at)? else {
        return Ok(());
    };
    let mut made: Vec<Hit> = Vec::new();
    for (kind, id, k) in effective(t, at)? {
        let p = t.id_of_key(k)?;
        if p.device == me.device && p.seq > since {
            made.push((kind, id, k));
        }
    }
    if made.is_empty() {
        return Ok(());
    }
    let mut family = retained_cols(t, profile)?;
    family.extend(t.binding_of(profile)?.map(|b| b.col));
    let a = Index::new(t, at);
    for z in family.into_iter().chain([of]).filter(|z| *z != at) {
        let b = Index::new(t, z);
        for (kind, id, k) in &made {
            let by = by_of(t, *k)?;
            for e in over(&a, &b, &(*kind, id.clone()))? {
                let state = if z == of {
                    Some(CLEARED)
                } else {
                    recorded(t, z, &e)?.values().max().copied()
                };
                if let Some(state) = state {
                    record(t, z, &e, &by, state, false)?;
                }
            }
        }
    }
    Ok(())
}

/// 清除碰上另一份里的内容怎么办。
#[derive(Clone, Copy, PartialEq, Eq)]
enum How {
    /// 没人可问：别处没有的不清，记成等用户决定。
    Ask,
    /// 用户说了一起清。
    Clear,
    /// 用户说了留着。
    Leave,
}

/// 集合 [cur] 里的清除 [list] 在集合 [k] 里逐条处置并记下来（[record]）：处置过的不再动。每一条都落到三种之一，没有「认不出是谁就
/// 不管」。这里是唯一一处。
fn dispose(
    t: &Truth<'_>,
    cur: &Binding,
    k: i64,
    list: &[Hit],
    how: How,
    now: i64,
) -> Result<(), String> {
    let Some(other) = t.binding(k)? else {
        return Ok(());
    };
    if list.is_empty() {
        return Ok(());
    }
    let kin = Kin::load(t, None)?;
    // 照这份库重建出来的：建的时候已经执行过的清除不再做，那里现在有的是之后写的。
    let base = kin.base(&cur.collection, &other.collection);
    let (a, mut b) = (Index::new(t, cur.col), Index::new(t, k));
    let mut reach: BTreeMap<(i64, Ref), (BTreeSet<(i64, Ref)>, Vec<String>)> = BTreeMap::new();
    for (kind, id, op) in list {
        if base
            .as_ref()
            .is_some_and(|b| t.id_of_key(*op).is_ok_and(|p| b.executed(&p)))
        {
            continue;
        }
        let from = (
            *kind,
            if *kind == LOOKUP_TARGET {
                id.clone()
            } else {
                a.canonical(id)?
            },
        );
        for e in over(&a, &b, &from)? {
            let r = reach.entry(e).or_default();
            r.0.insert(from.clone());
            r.1.push(by_of(t, *op)?);
        }
    }
    let known = kin.known(&other.collection, &cur.collection);
    let g = gone(&mut Index::new(t, cur.col))?;
    let clean = gone(&mut Index::new(t, k))?.dead;
    let items = Items::open()?;
    let (mut dead, mut rewrite, mut lookups) = (Vec::new(), Vec::new(), Vec::new());
    for (e, (from, mut by)) in reach {
        let had = recorded(t, k, &e)?;
        if how == How::Ask {
            by.retain(|b| !had.contains_key(b));
            if by.is_empty() {
                continue;
            }
        }
        // 那里清掉、没再写过的已经是干净的，这边的内容不往上写。
        let there = if e.0 == LOOKUP_TARGET {
            written_since(t, k, &e, &[])?
        } else {
            !clean.contains(&e) && has(&mut b, &e)?
        };
        let again = from.iter().any(|f| g.rewritten.contains(f));
        let state = if !there || how == How::Clear {
            CLEARED
        } else if how == How::Leave {
            LEFT
        } else if had.values().any(|s| *s == LEFT) || joined_with_live(t, cur.col, &g, k, &e)? {
            // 用户说过留着的又清了一次，或清它会连带清掉还活着的：再问一次。
            WAITING
        } else if written_since(t, k, &e, &known)? {
            // 两边眼下一样的，换成这边的什么也不少。
            if again && !differs(t, &items, cur.col, k, &e)? {
                CLEARED
            } else {
                WAITING
            }
        } else {
            CLEARED
        };
        for b in &by {
            record(t, k, &e, b, state, how != How::Ask)?;
        }
        if there && state == CLEARED {
            if e.0 == LOOKUP_TARGET {
                lookups.push(e.1);
            } else if again {
                rewrite.push(e);
            } else {
                dead.push(e);
            }
        }
    }
    purge_there(t, k, &dead, &lookups, now)?;
    replace_there(t, &items, cur.col, k, &rewrite, now)?;
    #[cfg(test)]
    for e in &dead {
        if written_since(t, k, e, &[])? {
            return Err(format!(
                "audit: {e:?} is recorded as cleared but still there"
            ));
        }
    }
    Ok(())
}

/// 每个写事务提交之前（`kernel.rs` `write_tx`）：现在的库里生效的清除在每一份保留着的旧集合里都处置掉（文件头第 2 条）。头一次碰上
/// 的一对（换回、并进来的）从头对一遍，之后只看新的。没有保留着的只查两次小表。
pub(in crate::store::gen4) fn settle(t: &Truth<'_>) -> Result<(), String> {
    let owners = owners(t)?;
    for profile in &owners {
        let Some(cur) = t.binding_of(profile)? else {
            continue;
        };
        let new = fresh_hits(t, cur.col)?;
        let mut did: Vec<(i64, u64)> = Vec::new();
        for k in retained_cols(t, profile)? {
            let first = meta_get(t, &met_key(t, k, cur.col)?)?.is_none();
            if !first && new.is_empty() {
                continue;
            }
            let since = written(t, k)?;
            if first {
                dispose(t, &cur, k, &effective(t, cur.col)?, How::Ask, now_ms())?;
                set_met(t, k, cur.col)?;
            } else {
                dispose(t, &cur, k, &new, How::Ask, now_ms())?;
            }
            did.push((k, since));
        }
        for (k, since) in did {
            echo(t, profile, k, since, cur.col)?;
        }
    }
    done(t)?;
    #[cfg(test)]
    audit(t, &owners)?;
    Ok(())
}

/// 有保留着的旧集合的 profile。
fn owners(t: &Truth<'_>) -> Result<BTreeSet<String>, String> {
    let uids: Vec<String> = t
        .conn()
        .prepare_cached(
            "SELECT profile_uid FROM collections WHERE substr(profile_uid, 1, 8) = 'rebuild-'",
        )
        .map_err(sql)?
        .query_map([], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    Ok(uids
        .iter()
        .filter_map(|u| {
            let rest = u
                .strip_prefix(RETAINED_PREFIX)
                .or_else(|| u.strip_prefix(MERGED_PREFIX))?;
            Some(rest.rsplit_once(':')?.0.to_owned())
        })
        .collect())
}

/// 不变式：现在的库里每条生效的清除，在每份保留着的库里要么那里没有这份内容、要么记着三种处置之一（或建那份库之前就执行过）。每个写事务
/// 提交之前都查，所以这个 crate 的每条测试的每一步都查到。
#[cfg(test)]
fn audit(t: &Truth<'_>, owners: &BTreeSet<String>) -> Result<(), String> {
    let kin = Kin::load(t, None)?;
    for profile in owners {
        let Some(cur) = t.binding_of(profile)? else {
            continue;
        };
        for (k, _, id, _) in retained(t, profile)? {
            let base = kin.base(&cur.collection, &id);
            let (a, mut b) = (Index::new(t, cur.col), Index::new(t, k));
            for (kind, ent, op) in effective(t, cur.col)? {
                let p = t.id_of_key(op)?;
                if base.as_ref().is_some_and(|b| b.executed(&p)) {
                    continue;
                }
                for e in over(&a, &b, &(kind, ent))? {
                    let there = if kind == LOOKUP_TARGET {
                        written_since(t, k, &e, &[])?
                    } else {
                        has(&mut b, &e)?
                    };
                    if there && !recorded(t, k, &e)?.contains_key(&by_of(t, op)?) {
                        return Err(format!(
                            "audit: purge {} of {:?} is neither cleared, kept nor pending in {}",
                            by_of(t, op)?,
                            e,
                            id.text()
                        ));
                    }
                }
            }
        }
    }
    Ok(())
}

/// 用户自己清的（[profile] 现在的集合里刚写的那些）在保留着的旧集合里：[clear] = 一起清，不然都留着；不再自动处置。[since] = 动手
/// 之前各份写到第几条。
pub(super) fn dispose_own(
    t: &Truth<'_>,
    profile: &str,
    clear: bool,
    since: &[(i64, u64)],
    now: i64,
) -> Result<(), String> {
    let cur = bound(t, profile, "purge")?;
    let list = fresh_hits(t, cur.col)?;
    let how = if clear { How::Clear } else { How::Leave };
    for (k, _) in since {
        dispose(t, &cur, *k, &list, how, now)?;
    }
    for (k, at) in since {
        echo(t, profile, *k, *at, cur.col)?;
    }
    Ok(())
}

/// 保留着的各份（与 [also]）与本机在里面写到第几条。
pub(super) fn before(t: &Truth<'_>, cols: &[i64]) -> Result<Vec<(i64, u64)>, String> {
    cols.iter().map(|c| Ok((*c, written(t, *c)?))).collect()
}

/// 重建出来、还没换过去的那份 [staged] 跟着现在的库清（它马上要成为这份库，不问）。
pub(super) fn follow_staged(
    t: &Truth<'_>,
    cur: &Binding,
    staged: i64,
    since: u64,
    now: i64,
) -> Result<(), String> {
    dispose(t, cur, staged, &fresh_hits(t, cur.col)?, How::Clear, now)?;
    echo(t, &cur.profile, staged, since, cur.col)
}

/// 集合 [col]（保留着的，或换过去之后现在的）里等用户决定的是哪几个。内容后来没了的（他连旧库一起清过、或那边自己清了）不算。
fn pending(t: &Truth<'_>, col: i64) -> Result<Vec<(i64, Ref)>, String> {
    let rows: Vec<(i64, Ref)> = t
        .conn()
        .prepare_cached(
            "SELECT DISTINCT kind, id FROM carried INDEXED BY carried_ask WHERE col = ?1 AND state = 2 ORDER BY kind, id",
        )
        .map_err(sql)?
        .query_map([col], |r| Ok((r.get(0)?, r.get(1)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let ix = Index::new(t, col);
    let mut out = BTreeSet::new();
    for (kind, id) in rows {
        // 记下之后又并过身份的按现在的算。
        let e = if kind == LOOKUP_TARGET {
            (kind, id)
        } else {
            (kind, ix.canonical(&id)?)
        };
        if written_since(t, col, &e, &[])? {
            out.insert(e);
        }
    }
    Ok(out.into_iter().collect())
}

/// [pending] 有几个，与它们此刻内容的指纹（用户看过的就是这些）；没有 = None。[id] = 那份集合。
pub(super) fn pending_review(
    t: &Truth<'_>,
    col: i64,
    id: &Id,
) -> Result<Option<(usize, String)>, String> {
    let list = pending(t, col)?;
    if list.is_empty() {
        return Ok(None);
    }
    let items = Items::open()?;
    let mut seen = vec![json!(id.text())];
    for e in &list {
        let digest = if e.0 == LOOKUP_TARGET {
            Value::Null
        } else {
            scan_one(t, &items, col, SIDE_NEW, e)?;
            summary(&items, SIDE_NEW)?["digest"].clone()
        };
        seen.push(json!([e.0, e.1.text(), digest]));
    }
    let code = sha2::Sha256::digest(Value::Array(seen).to_string().as_bytes());
    Ok(Some((list.len(), super::super::hex(&code))))
}

/// 用户看过、决定清：现在的集合 [cur] 里 [pending] 的那些清掉；清它们的那份（多半就是换下来、还留着的）里清完又写过的，换成那边
/// 现在的。
pub(super) fn clear_pending(t: &Truth<'_>, cur: &Binding, now: i64) -> Result<(), String> {
    let mut dead: BTreeSet<(i64, Ref)> = pending(t, cur.col)?.into_iter().collect();
    let items = Items::open()?;
    for from in retained_cols(t, &cur.profile)? {
        // 是这份里的清除要它清的，才换成这份里的。
        let mut asked: BTreeSet<(i64, Ref)> = BTreeSet::new();
        let (a, b) = (Index::new(t, from), Index::new(t, cur.col));
        let g = gone(&mut Index::new(t, from))?;
        for (kind, id, k) in effective(t, from)? {
            if kind == LOOKUP_TARGET || !g.rewritten.contains(&(kind, a.canonical(&id)?)) {
                continue;
            }
            let by = by_of(t, k)?;
            for e in over(&a, &b, &(kind, id))? {
                if dead.contains(&e) && recorded(t, cur.col, &e)?.get(&by) == Some(&WAITING) {
                    asked.insert(e);
                }
            }
        }
        let list: Vec<(i64, Ref)> = asked.into_iter().collect();
        let since = written(t, cur.col)?;
        replace_there(t, &items, from, cur.col, &list, now)?;
        echo(t, &cur.profile, cur.col, since, from)?;
        dead.retain(|e| !list.contains(e));
    }
    let (lookups, dead): (Vec<_>, Vec<_>) = dead.into_iter().partition(|e| e.0 == LOOKUP_TARGET);
    let lookups: Vec<Ref> = lookups.into_iter().map(|e| e.1).collect();
    purge_there(t, cur.col, &dead, &lookups, now)?;
    decide(t, cur.col, CLEARED)
}

/// 用户看过、决定留着集合 [col] 里等他决定的：不再问。
pub(super) fn leave_pending(t: &Truth<'_>, col: i64) -> Result<(), String> {
    decide(t, col, LEFT)
}

fn decide(t: &Truth<'_>, col: i64, state: i64) -> Result<(), String> {
    t.conn()
        .prepare_cached(
            "UPDATE carried INDEXED BY carried_ask SET state = ?2 WHERE col = ?1 AND state = 2",
        )
        .map_err(sql)?
        .execute([col, state])
        .map_err(sql)?;
    Ok(())
}

/// 现在的库里新的清除都拿去问过了。
fn done(t: &Truth<'_>) -> Result<(), String> {
    t.conn()
        .prepare_cached("UPDATE erased SET todo = 0 WHERE todo = 1")
        .map_err(sql)?
        .execute([])
        .map_err(sql)?;
    Ok(())
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

/// 1 侧多出来、而 0 侧明确拿掉过的：这里清掉、对方也清过之后又写了的实体，删掉的标签，与查词清除记录说不清是哪条的（`erased` 有之前清的）。返回这些行的键。
/// 对方后来新加的内容不算。
pub(super) fn returning(
    t: &Truth<'_>,
    items: &Items,
    old: i64,
    new: i64,
    plan: &Plan,
) -> Result<Vec<Vec<u8>>, String> {
    let ix = Index::new(t, old);
    let unclear = unclear_lookups_until(t, old)?;
    let mut tag_known = t
        .conn()
        .prepare_cached("SELECT 1 FROM tag_ix WHERE col = ?1 AND note = ?2 AND tag = ?3")
        .map_err(sql)?;
    let mut stmt = items
        .0
        .prepare_cached(
            "SELECT b.key, b.kind, b.body FROM items b WHERE b.side = 1 AND b.what IN (?1, ?2) \
             AND NOT EXISTS (SELECT 1 FROM items a WHERE a.side = 0 AND a.key = b.key) \
             ORDER BY b.key",
        )
        .map_err(sql)?;
    let mut out = Vec::new();
    let there = gone(&mut Index::new(t, new))?.rewritten;
    for e in &gone(&mut Index::new(t, old))?.dead {
        // 切换时会清掉的不算。
        if there.contains(e) && !plan.new_dead.contains(e) {
            scan_one(t, items, new, SIDE_NEW, e)?;
            out.push(summary(items, SIDE_NEW)?["digest"].to_string().into_bytes());
        }
    }
    items.clear(SIDE_NEW)?;
    let mut rows = stmt
        .query([What::Tag as i64, What::Lookup as i64])
        .map_err(sql)?;
    while let Some(r) = rows.next().map_err(sql)? {
        let bytes: Vec<u8> = r.get(2).map_err(sql)?;
        let back = match Body4::decode(r.get(1).map_err(sql)?, BODY_FMT, &bytes) {
            Ok(Body4::TagAdd { note, tag }) => {
                let mut hit = false;
                for m in ix.class_of(&ix.canonical(&Ref::of(&note))?)? {
                    hit = hit || tag_known.exists(params![old, m, tag]).map_err(sql)?;
                }
                hit
            }
            Ok(Body4::Lookup(l)) => l.at < unclear,
            _ => false,
        };
        if back {
            out.push(r.get(0).map_err(sql)?);
        }
    }
    Ok(out)
}

/// 集合 [col] 里有清掉了、`erased` 却没记下是哪条的查词（升级到有这张表之前清的，或到本机时已经是空洞）时，最晚那条清除的
/// 时刻；没有 = 0。
fn unclear_lookups_until(t: &Truth<'_>, col: i64) -> Result<i64, String> {
    let known: i64 = t
        .conn()
        .prepare_cached("SELECT COUNT(DISTINCT id) FROM erased WHERE col = ?1 AND kind = ?2")
        .map_err(sql)?
        .query_row([col, LOOKUP_TARGET], |r| r.get(0))
        .map_err(sql)?;
    let (mut named, mut top) = (BTreeSet::new(), 0);
    let mut stmt = t
        .conn()
        .prepare_cached("SELECT k FROM ops WHERE k BETWEEN ?1 AND ?2 AND kind = ?3")
        .map_err(sql)?;
    for d in t.devices(col)? {
        if t.trust_of(col, &d.id)?.is_some() {
            continue;
        }
        let (lo, hi) = crate::store::gen4::schema::k_range(d.dev);
        let ks: Vec<i64> = stmt
            .query_map(
                params![lo, hi, i64::from(crate::gen4::op::KIND_LOOKUP_PURGE)],
                |r| r.get(0),
            )
            .map_err(sql)?
            .collect::<Result<_, _>>()
            .map_err(sql)?;
        for k in ks {
            let Some(e) = t.entry_by_key(k)? else {
                continue;
            };
            if let Some(Body4::LookupPurge(dots)) = body_of(&e) {
                named.extend(dots);
                top = top.max(t.head_by_key(k)?.map_or(0, |h| h.wall));
            }
        }
    }
    Ok(if named.len() as i64 > known { top } else { 0 })
}
