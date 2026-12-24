//! 重放用的排程配置（Dart `SrsDeckTree.schedulingConfig` 的同一套规则，读 srs.db 的投影行）。
//!
//! - 卡的牌组：血统继承的卡片标志（registers.rs `cards_group`）→ 笔记首选牌组 → 默认牌组；不在树里
//!   （已删 / 还没同步到）的归默认牌组（`effectiveDeckOf`）。
//! - 最大间隔取卡所在牌组自己的；算法 / 参数 / 记忆率 / 学习与重学步长取最近一个 own 祖先（顶层恒为 own）。
//!   步长随参数继承（拍板 design-subdeck-steps-inherit）：「继承上级」的子牌组上写过的步长不生效，
//!   「单独设置」后才用自己的。
//! - 成环的父子关系：环上 ID 字典序最小的那个视为顶层。

use std::collections::{BTreeMap, HashMap, HashSet};

use rusqlite::Connection;
use serde_json::Value;

use crate::ordering::cmp_utf16;
use crate::registers::{card_lineage_flags, deck_view_of, register_value};
use crate::store::study::{NewMix, NewOrder, ReviewOrder};
use crate::sync2::id::Id;
use crate::sync2::sched::{Config, MemAlg};

/// Dart `srsNamespace`（冻结）。
pub const SRS_NAMESPACE: &str = "6f1c8a2e-4b7d-5e3f-9a10-2d4c6e8f0b13";

pub fn default_deck_id(profile: &str) -> String {
    Id::v5(
        &Id::parse(SRS_NAMESPACE).expect("ns"),
        &format!("{profile}/builtin-deck/default"),
    )
    .text()
}

const DEFAULT_LEARN: [f64; 2] = [1.0, 10.0];
const DEFAULT_RELEARN: [f64; 1] = [10.0];

#[derive(Clone, Debug)]
pub struct DeckNode {
    pub parent: Option<String>,
    pub own: bool,
    pub view: Value,
}

/// 一个 profile 的（未删除的）牌组树。
pub struct DeckTree {
    pub decks: HashMap<String, DeckNode>,
    pub default_deck: String,
}

/// 某实体的全部落库修改记录（JSON 原文 + S(e)）。
pub fn edits_of(
    conn: &Connection,
    kind: &str,
    ids: &[String],
) -> Result<HashMap<String, Vec<(String, Option<i64>)>>, String> {
    let mut out: HashMap<String, Vec<(String, Option<i64>)>> = HashMap::new();
    for chunk in ids.chunks(400) {
        let marks = vec!["srs_id(?)"; chunk.len()].join(",");
        let sql = format!(
            "SELECT srs_idt(f.entity_id) AS entity_id, f.json, e.server_time FROM srs_field_edits f \
             LEFT JOIN srs_event_local e ON e.event_id = f.id \
             WHERE f.entity_kind = ? AND f.entity_id IN ({marks})"
        );
        let mut stmt = conn.prepare_cached(&sql).map_err(|e| e.to_string())?;
        let mut params: Vec<&dyn rusqlite::ToSql> = vec![&kind];
        for id in chunk {
            params.push(id);
        }
        let mut q = stmt.query(params.as_slice()).map_err(|e| e.to_string())?;
        while let Some(r) = q.next().map_err(|e| e.to_string())? {
            let id: String = r.get(0).map_err(|e| e.to_string())?;
            out.entry(id).or_default().push((
                r.get(1).map_err(|e| e.to_string())?,
                r.get(2).map_err(|e| e.to_string())?,
            ));
        }
    }
    Ok(out)
}

pub(crate) fn stored(v: &[(String, Option<i64>)]) -> Vec<crate::registers::StoredEdit<'_>> {
    v.iter().map(|(j, s)| (j.as_str(), *s, None)).collect()
}

impl DeckTree {
    pub fn load(conn: &Connection, profile: &str) -> Result<DeckTree, String> {
        let mut payloads: BTreeMap<String, Value> = BTreeMap::new();
        {
            let mut stmt = conn
                .prepare_cached("SELECT srs_idt(id) AS id, payload_json FROM srs_entities WHERE profile_uid = srs_id(?1) AND kind = 'deck'")
                .map_err(|e| e.to_string())?;
            let mut q = stmt.query([profile]).map_err(|e| e.to_string())?;
            while let Some(r) = q.next().map_err(|e| e.to_string())? {
                let id: String = r.get(0).map_err(|e| e.to_string())?;
                let p: String = r.get(1).map_err(|e| e.to_string())?;
                payloads.insert(id, serde_json::from_str(&p).unwrap_or(Value::Null));
            }
        }
        let ids: Vec<String> = payloads.keys().cloned().collect();
        let edits = edits_of(conn, "deck", &ids)?;
        let empty = Vec::new();
        let mut views = Vec::with_capacity(payloads.len());
        for (id, payload) in &payloads {
            views.push((
                id.clone(),
                deck_view_of(payload, &stored(edits.get(id).unwrap_or(&empty)))?,
            ));
        }
        Ok(DeckTree::of_views(views, default_deck_id(profile)))
    }

    /// 由每个牌组的视图（`registers::deck_view_of` 的结果）拼树：已删除的（`da` 不为 null）不进树，父子关系按
    /// [DeckTree::resolve_parents] 收拾。协议 3（[DeckTree::load]）与新代写命令（`store/gen4/cmd/writes.rs`）共用这
    /// 一处，两边的树规则只有一份。
    pub(crate) fn of_views(views: Vec<(String, Value)>, default_deck: String) -> DeckTree {
        let mut decks = HashMap::new();
        for (id, view) in views {
            if !view["da"].is_null() {
                continue;
            }
            let parent = view["pa"].as_str().map(str::to_owned);
            let own = view["own"] == Value::Bool(true);
            decks.insert(id, DeckNode { parent, own, view });
        }
        let mut tree = DeckTree {
            decks,
            default_deck,
        };
        tree.resolve_parents();
        tree
    }

    /// Dart `_resolveParents`：父不在树里 = 顶层；成环时环上最小 ID 视为顶层。
    fn resolve_parents(&mut self) {
        let ids: Vec<String> = {
            let mut v: Vec<String> = self.decks.keys().cloned().collect();
            v.sort();
            v
        };
        for id in &ids {
            let p = self.decks[id].parent.clone();
            if p.as_ref().is_some_and(|p| !self.decks.contains_key(p)) {
                self.decks.get_mut(id).expect("deck").parent = None;
            }
        }
        for start in &ids {
            let mut path: Vec<String> = Vec::new();
            let mut seen: HashSet<String> = HashSet::new();
            let mut cur = Some(start.clone());
            while let Some(c) = cur.clone() {
                if seen.contains(&c) {
                    break;
                }
                seen.insert(c.clone());
                path.push(c.clone());
                cur = self.decks.get(&c).and_then(|d| d.parent.clone());
            }
            if let Some(c) = cur {
                let at = path.iter().position(|x| *x == c).expect("cycle start");
                let mut cycle: Vec<String> = path[at..].to_vec();
                cycle.sort();
                self.decks.get_mut(&cycle[0]).expect("deck").parent = None;
            }
        }
    }

    pub fn effective(&self, deck: &str) -> String {
        if self.decks.contains_key(deck) {
            deck.to_owned()
        } else {
            self.default_deck.clone()
        }
    }

    /// [deck]（不在树里的按 [Self::effective] 落到默认牌组）所在的顶层牌组。父链在建树时已收拾过（不在树里的父 =
    /// 顶层，环已断开），这里仍按 64 层封顶。
    pub fn root_of(&self, deck: &str) -> String {
        let mut cur = self.effective(deck);
        for _ in 0..=64 {
            match self.decks.get(&cur).and_then(|d| d.parent.as_deref()) {
                Some(p) => cur = p.to_owned(),
                None => break,
            }
        }
        cur
    }

    /// 最近一个 own 祖先（顶层恒为 own）。
    pub fn params_owner(&self, id: &str) -> Option<&DeckNode> {
        self.params_owner_id(id).and_then(|o| self.decks.get(o))
    }

    /// [Self::params_owner] 的牌组 id。
    pub fn params_owner_id<'a>(&'a self, id: &'a str) -> Option<&'a str> {
        let mut cur = id;
        let mut guard = 0;
        loop {
            let d = self.decks.get(cur)?;
            match d.parent.as_deref() {
                Some(p) if !d.own && guard <= 64 => {
                    guard += 1;
                    cur = p;
                }
                _ => return Some(self.decks.get_key_value(cur)?.0.as_str()),
            }
        }
    }

    /// 新卡按牌组取时用列表的深度优先顺序。与 SrsDeckView.compareSiblings
    /// 同序，名称按 UTF-16 码元比较，不能用 id 或插入时间代替。
    pub fn display_subtree<'a>(&'a self, root: &'a str) -> Vec<&'a str> {
        let mut children: HashMap<&str, Vec<&str>> = HashMap::new();
        for (id, deck) in &self.decks {
            if let Some(parent) = deck.parent.as_deref() {
                children.entry(parent).or_default().push(id);
            }
        }
        let mut stack = vec![root];
        let mut out = Vec::new();
        while let Some(id) = stack.pop() {
            out.push(id);
            if let Some(mut kids) = children.remove(id) {
                // 栈后进先出，倒序压栈。
                kids.sort_unstable_by(|&b, &a| {
                    let av = &self.decks[a].view;
                    let bv = &self.decks[b].view;
                    let pos = |v: &Value| v["po"].as_f64().unwrap_or(f64::INFINITY);
                    pos(av)
                        .partial_cmp(&pos(bv))
                        .unwrap()
                        .then_with(|| {
                            cmp_utf16(
                                av["nm"].as_str().unwrap_or("Default"),
                                bv["nm"].as_str().unwrap_or("Default"),
                            )
                        })
                        .then_with(|| a.cmp(b))
                });
                stack.extend(kids);
            }
        }
        out
    }

    /// 子树（含自己）。
    pub fn subtree(&self, id: &str) -> Vec<String> {
        let mut children: HashMap<&str, Vec<&str>> = HashMap::new();
        for (k, d) in &self.decks {
            if let Some(parent) = d.parent.as_deref() {
                children.entry(parent).or_default().push(k);
            }
        }
        let mut out = vec![id.to_owned()];
        let mut i = 0;
        while i < out.len() {
            if let Some(mut kids) = children.remove(out[i].as_str()) {
                kids.sort_unstable();
                out.extend(kids.into_iter().map(str::to_owned));
            }
            i += 1;
        }
        out
    }

    /// 参数归属的 own 祖先的算法是 RWKV（`resolveLocalAlgorithm`：没写过 = 缺省 RWKV；本机不认识的值不是）。
    fn owner_uses_rwkv(owner: &DeckNode) -> bool {
        owner.view["alg"].as_str().unwrap_or("rwkv") == "rwkv"
    }

    /// 牌组按 RWKV 排程，且（参数归属的 own 祖先上）开了「忽略每日复习上限」（`SrsRwkvQueueSettings.ignoreReviewLimit`：
    /// 只有明确写了 `ignoreLimit: true` 才算开；没有这个键的牌组与新建牌组都按每日复习上限截断）。
    pub fn ignores_review_limit(&self, deck: &str) -> bool {
        let id = self.effective(deck);
        self.uses_rwkv(&id)
            && self.params_owner(&id).is_some_and(|owner| {
                owner.view["rw"].get("ignoreLimit") == Some(&Value::Bool(true))
            })
    }

    /// 牌组按 RWKV 排程（参数归属的 own 祖先 `alg` 缺省 / 为 `"rwkv"`）。不能拿 [Self::config] 的 `alg` 判：
    /// `MemAlg::of_wire` 把 `"rwkv"` 当 FSRS-7。
    pub fn uses_rwkv(&self, deck: &str) -> bool {
        let id = self.effective(deck);
        self.params_owner(&id).is_some_and(Self::owner_uses_rwkv)
    }

    /// 从 [root] 出卡时的复习顺序（牌组寄存器 `reviewOrder`，视图键 `ro`）：随参数继承取 own 祖先的值；own 祖先
    /// 按 RWKV 排程时整棵子树固定按可提取度（RWKV 一路的分数只有 R，别的键没有意义），寄存器里存的值照存不改。
    pub(crate) fn review_order(&self, root: &str) -> ReviewOrder {
        match self.params_owner(root) {
            Some(owner) if Self::owner_uses_rwkv(owner) => ReviewOrder::Retrievability,
            Some(owner) => ReviewOrder::from_wire(owner.view["ro"].as_str()),
            None => ReviewOrder::default(),
        }
    }

    /// 从 [root] 出卡时的新卡顺序（牌组寄存器 `newOrder`，视图键 `no`），随参数继承取 own 祖先的值。
    pub(crate) fn new_order(&self, root: &str) -> NewOrder {
        NewOrder::from_wire(
            self.params_owner(root)
                .and_then(|owner| owner.view["no"].as_str()),
        )
    }

    /// 从 [root] 出卡时新卡与复习怎么排（牌组寄存器 `newMix`，视图键 `mx`），随参数继承取 own 祖先的值。
    pub(crate) fn new_mix(&self, root: &str) -> NewMix {
        NewMix::from_wire(
            self.params_owner(root)
                .and_then(|owner| owner.view["mx"].as_str()),
        )
    }

    /// 某牌组复习时实际用的排程配置（`SrsDeckTree.schedulingConfig`）。
    pub fn config(&self, deck: &str) -> Config {
        let id = self.effective(deck);
        let Some(me) = self.decks.get(&id) else {
            return Config::default();
        };
        let owner = self.params_owner(&id).unwrap_or(me);
        let alg_wire = owner.view["alg"].as_str().unwrap_or("rwkv");
        let alg = MemAlg::of_wire(alg_wire);
        let set = match alg {
            MemAlg::Fsrs6 => &owner.view["f6"],
            MemAlg::Fsrs7 => &owner.view["f7"],
        };
        let params: Vec<f32> = set
            .get("params")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(Value::as_f64)
                    .map(|x| x as f32)
                    .collect()
            })
            .unwrap_or_default();
        let params = if params.len() == alg.param_count() {
            params
        } else {
            Vec::new()
        };
        // 步长与算法同一条继承：取 own 祖先上的（`SrsDeckTree.schedulingConfig`）；它没写过步长、又按 RWKV 排程时
        // 不用步长（`SrsDeckView.learnStepsFor`）。
        let rwkv = Self::owner_uses_rwkv(owner);
        let pick = |v: &Value, default: &[f64]| {
            if rwkv && !v.is_array() {
                Vec::new()
            } else {
                steps(v, default)
            }
        };
        Config {
            learn_steps: pick(&owner.view["ls"], &DEFAULT_LEARN),
            relearn_steps: pick(&owner.view["rs"], &DEFAULT_RELEARN),
            desired_retention: owner.view["ret"].as_f64().unwrap_or(0.8),
            max_interval: me.view["mi"].as_i64().unwrap_or(36500),
            alg,
            params,
            fuzz: true,
        }
    }
}

/// `srsSanitizeSteps`：每项 > 0 且 < 1 天；全被剔除用默认。空列表 = 不用步长。不是列表 = 默认。
fn steps(v: &Value, fallback: &[f64]) -> Vec<f64> {
    let Some(xs) = v.as_array() else {
        return fallback.to_vec();
    };
    if xs.is_empty() {
        return Vec::new();
    }
    let ok: Vec<f64> = xs
        .iter()
        .filter_map(Value::as_f64)
        .filter(|&s| s > 0.0 && s < 1440.0)
        .collect();
    if ok.is_empty() { fallback.to_vec() } else { ok }
}

/// 卡的有效牌组（血统继承的 deck 标志 → 笔记首选牌组 → 默认牌组；不在树里归默认）。
pub fn card_deck(
    conn: &Connection,
    tree: &DeckTree,
    card: &str,
    note: Option<&str>,
) -> Result<String, String> {
    let note_edits = match note {
        Some(n) => Some(
            edits_of(conn, "note", &[n.to_owned()])?
                .remove(n)
                .unwrap_or_default(),
        ),
        None => None,
    };
    card_deck_with(tree, card, note_edits, &mut |c| {
        Ok(edits_of(conn, "card", &[c.to_owned()])?
            .remove(c)
            .unwrap_or_default())
    })
}

/// [card_deck] 的规则本体：[note_edits] 是卡所属笔记的修改记录（没有笔记 = None），[card_edits] 给一张卡的修改记录。
/// 协议 3（读投影表）与新代写命令（`store/gen4/cmd/writes.rs`，按别名类读索引）共用。
pub(crate) fn card_deck_with(
    tree: &DeckTree,
    card: &str,
    note_edits: Option<Vec<(String, Option<i64>)>>,
    card_edits: &mut dyn FnMut(&str) -> Result<Vec<(String, Option<i64>)>, String>,
) -> Result<String, String> {
    // 血统：沿 historyFrom 前身（广度优先，最多 256 张）。先一次取全血统的记录。
    let mut lineage = vec![card.to_owned()];
    let mut i = 0;
    let mut by_card: HashMap<String, Vec<(String, Option<i64>)>> = HashMap::new();
    while i < lineage.len() && lineage.len() < 256 {
        let c = lineage[i].clone();
        let es = card_edits(&c)?;
        for p in predecessors(&es) {
            if !lineage.contains(&p) {
                lineage.push(p);
            }
        }
        by_card.insert(c, es);
        i += 1;
    }
    let note_deck = match note_edits {
        Some(es) => register_value(&stored(&es), "deck")?
            .as_str()
            .map(str::to_owned),
        None => None,
    };
    let cards: Vec<(String, Vec<crate::registers::StoredEdit<'_>>)> = lineage
        .iter()
        .map(|c| {
            (
                c.clone(),
                stored(by_card.get(c).map(Vec::as_slice).unwrap_or(&[])),
            )
        })
        .collect();
    let flags = card_lineage_flags(
        &cards,
        &[(card.to_owned(), note_deck, tree.default_deck.clone())],
    )?;
    let dk = flags
        .first()
        .and_then(|(_, f)| f["dk"].as_str().map(str::to_owned))
        .unwrap_or_else(|| tree.default_deck.clone());
    Ok(tree.effective(&dk))
}

/// 一张卡的修改记录里列出的前身（`historyFrom/<前身>` 的生效值为 true；按 UTF-16 序）。
pub fn predecessors(edits: &[(String, Option<i64>)]) -> Vec<String> {
    let mut keys: Vec<String> = Vec::new();
    for (j, _) in edits {
        if let Ok(v) = serde_json::from_str::<Value>(j) {
            if let Some(k) = v["f"].as_str().and_then(|f| f.strip_prefix("historyFrom/")) {
                if !keys.iter().any(|x| x == k) {
                    keys.push(k.to_owned());
                }
            }
        }
    }
    let st = stored(edits);
    let mut out: Vec<String> = keys
        .into_iter()
        .filter(|k| {
            register_value(&st, &format!("historyFrom/{k}")).is_ok_and(|v| v == Value::Bool(true))
        })
        .collect();
    out.sort_by(|a, b| crate::ordering::cmp_utf16(a, b));
    out
}

/// 继承了 [card] 历史的卡（`historyFrom/<card>` 生效为 true 的卡），按 ID 升序。
pub fn successors(conn: &Connection, card: &str) -> Result<Vec<String>, String> {
    let key = format!("historyFrom/{card}");
    let mut stmt = conn
        .prepare_cached(&format!(
            "SELECT DISTINCT srs_idt(entity_id) AS entity_id FROM srs_field_edits WHERE field_key = ?1 AND entity_kind = 'card' AND {}",
            crate::store::schema::HISTORY_FROM_CONDITION
        ))
        .map_err(|e| e.to_string())?;
    let ids: Vec<String> = stmt
        .query_map([&key], |r| r.get(0))
        .map_err(|e| e.to_string())?
        .collect::<Result<_, _>>()
        .map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for id in ids {
        let es = edits_of(conn, "card", std::slice::from_ref(&id))?
            .remove(&id)
            .unwrap_or_default();
        if register_value(&stored(&es), &key)? == Value::Bool(true) {
            out.push(id);
        }
    }
    out.sort();
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn tree(views: Vec<(&str, Value)>) -> DeckTree {
        DeckTree::of_views(
            views
                .into_iter()
                .map(|(id, v)| (id.to_owned(), v))
                .collect(),
            "root".to_owned(),
        )
    }

    /// 用户报的场景：Anki 导入时子牌组写上了重学步长 [10]，父牌组之后改成 RWKV、没写步长。继承上级的子牌组
    /// 跟着父牌组不用步长（按 Again 不进重学），单独设置的子牌组仍用自己的。
    #[test]
    fn learn_and_relearn_steps_follow_the_params_owner() {
        let t = tree(vec![
            ("root", json!({"own": true, "alg": "rwkv", "da": null})),
            (
                "inherit",
                json!({"pa": "root", "own": false, "ls": [1.0, 10.0], "rs": [10.0], "mi": 99, "da": null}),
            ),
            (
                "grandchild",
                json!({"pa": "inherit", "own": false, "ls": [3.0], "rs": [7.0], "da": null}),
            ),
            (
                "own",
                json!({"pa": "root", "own": true, "alg": "fsrs7", "ls": [2.0], "rs": [5.0], "da": null}),
            ),
            (
                "under_own",
                json!({"pa": "own", "own": false, "rs": [30.0], "da": null}),
            ),
        ]);
        let c = t.config("inherit");
        assert!(c.learn_steps.is_empty());
        assert!(c.relearn_steps.is_empty());
        assert_eq!(c.max_interval, 99, "最大间隔仍是牌组自己的");
        let c = t.config("grandchild");
        assert!(c.learn_steps.is_empty());
        assert!(c.relearn_steps.is_empty());
        let c = t.config("own");
        assert_eq!(c.learn_steps, vec![2.0]);
        assert_eq!(c.relearn_steps, vec![5.0]);
        let c = t.config("under_own");
        assert_eq!(c.learn_steps, vec![2.0]);
        assert_eq!(c.relearn_steps, vec![5.0]);
    }

    /// own 祖先是 FSRS、没写过步长：继承的子牌组用 FSRS 默认步长，不用自己写过的。
    #[test]
    fn an_fsrs_owner_without_steps_gives_inheriting_children_the_defaults() {
        let t = tree(vec![
            ("root", json!({"own": true, "alg": "fsrs7", "da": null})),
            (
                "kid",
                json!({"pa": "root", "own": false, "ls": [], "rs": [], "da": null}),
            ),
        ]);
        let c = t.config("kid");
        assert_eq!(c.learn_steps, DEFAULT_LEARN.to_vec());
        assert_eq!(c.relearn_steps, DEFAULT_RELEARN.to_vec());
    }
}

#[test]
fn deck_display_order_matches_list_preorder() {
    let mut decks = HashMap::new();
    for (id, parent, name, position) in [
        ("root", None, "Parent", None),
        ("a", Some("root"), "09001", None),
        ("z", Some("root"), "00001", None),
        ("child", Some("z"), "zzzz", None),
        ("first", Some("root"), "99999", Some(1.0)),
        ("second", Some("root"), "00000", Some(2.0)),
    ] {
        decks.insert(
            id.to_owned(),
            DeckNode {
                parent: parent.map(str::to_owned),
                own: false,
                view: serde_json::json!({"nm": name, "po": position}),
            },
        );
    }
    let tree = DeckTree {
        decks,
        default_deck: "root".to_owned(),
    };
    assert_eq!(
        tree.display_subtree("root"),
        ["root", "first", "second", "z", "child", "a"]
    );
}
