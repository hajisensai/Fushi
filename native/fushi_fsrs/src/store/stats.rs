//! 复习统计（统计中心「复习」分区、复习首页、桌面小组件、操作目录 `srs/stats`）：数据与聚合都在这里，Dart 只发一条
//! 粗粒度命令、拿回聚合好的数（对齐 Anki 2.1.50+ 统计页）。
//!
//! - 原料只读 SRS 自己的表：可见卡的卡片缓存（+ 笔记缓存的创建时刻与出处）与有效复习投影 `srs_stat_reviews`（被 undo
//!   撤销的、被判与原生日志等价的导入 Anki 日志都已不在投影里；分类、提前复习所需的上一到期日、成熟变化在投影刷新时
//!   定死，见 caches.rs `refresh_stats`）。原料整份读一次留在内存（[Snapshot]），换范围 / 牌组只重算聚合。
//! - 「今天」与日序号一律走请求带来的日界（[Day]：翻日时刻随 profile、时区用本机偏移，与复习页同一口径）；
//!   「按小时」用日志自己记下的 UTC 偏移（旅行不改历史复习落在几点）。
//! - 可提取度：按卡所在牌组的 FSRS 模型（请求带来的 `[算法, 参数]`，同 `ffsrs_retrievability_batch`）× 距上次复习的
//!   小数天；RWKV-Instant 排队的复习卡用 Dart 交来的 RWKV 此刻回忆率（[Ctx::recall]）。
//!
//! 与删除前的 Dart 实现（packages/fushi_engine/lib/srs/srs_stats.dart `SrsStatsData`，2026-11-10）逐值对应：浮点和
//! 按同样的顺序累加（卡片 = 读出的行序；直方图 = 排序后的值），字符串比较按 UTF-16 码元（Dart `compareTo`），去空白
//! 按 Dart `trim`。对拍向量：packages/fushi_engine/test/srs/fixtures/srs_stats_report_vectors.json.gz。

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
#[cfg(test)]
use std::sync::{Arc, Mutex};

use rusqlite::Connection;
use rusqlite::types::ValueRef;
use serde_json::{Map, Value, json};

use crate::ordering::cmp_utf16;
use crate::projection::{DAY_MS, Day};
use crate::store::SrsCore;
use crate::store::sync2::sql;

const HOUR_MS: i64 = 3_600_000;

/// 成熟卡的间隔门槛（天，与 Anki 一致）。
pub const MATURE_DAYS: i64 = 21;

/// RWKV「接近目标线」的余量（`SrsRwkvNow.nearMargin`）。
const NEAR_MARGIN: f64 = 0.05;

/// RWKV「停在这里的话」最多看几个将来时刻（Dart `SrsRwkvHorizon`：1 小时后、3 小时后、下一个翻日时刻）。
pub(crate) const RWKV_AHEAD: usize = 3;

/// RWKV 此刻回忆率直方图的格数（每格 5%，`SrsRwkvNow.recallBins`）。
const RWKV_RECALL_BINS: usize = 20;

/// 复习分类（`srs_stat_reviews.kind`，Dart `SrsStatReviewKind` 的下标）。
pub const KINDS: usize = 6;
pub(crate) const K_NEW: u8 = 0;
pub(crate) const K_LEARN: u8 = 1;
pub(crate) const K_YOUNG: u8 = 2;
pub(crate) const K_MATURE: u8 = 3;
pub(crate) const K_RELEARN: u8 = 4;

/// 卡片当前状态（卡片计数饼图的分类之一；暂停 / 搁置另算）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum State {
    New,
    Learning,
    Relearning,
    Young,
    Mature,
}

impl State {
    fn of(queue: &str, days: i64) -> State {
        match queue {
            "learning" => State::Learning,
            "relearning" => State::Relearning,
            "review" if days >= MATURE_DAYS => State::Mature,
            "review" => State::Young,
            // `SrsQueue.parse`：认不出的按新卡。
            _ => State::New,
        }
    }

    fn is_review(self) -> bool {
        matches!(self, State::Young | State::Mature)
    }

    fn name(self) -> &'static str {
        match self {
            State::New => "newCard",
            State::Learning => "learning",
            State::Relearning => "relearning",
            State::Young => "young",
            State::Mature => "mature",
        }
    }
}

/// 一张可见卡的原料（卡片缓存行）。
#[derive(Debug, Clone, PartialEq)]
struct Card {
    id: String,
    note: String,
    deck: String,
    queue: String,
    days: i64,
    suspended: bool,
    buried_until: Option<i64>,
    fushi: bool,
    due_day: Option<i64>,
    due_at: Option<i64>,
    stab: Option<f64>,
    diff: Option<f64>,
    last: Option<i64>,
    lapses: i64,
    reps: i64,
    added_at: i64,
    last_log: Option<String>,
    /// 出处在 [Snapshot::sources] 里的下标；没有笔记缓存行 = None。
    src: Option<usize>,
    language: String,
}

/// 有效复习投影的一行。
#[derive(Debug, Clone, Copy, PartialEq)]
struct Rev {
    /// 归属卡：< 可见卡数 = [Snapshot::cards] 的下标，其余是不可见的归属卡（[Snapshot::extra]）。
    card: usize,
    at: i64,
    off: i64,
    /// 1..4；None = 只是成熟变化。
    rating: Option<u8>,
    kind: u8,
    dur: i64,
    prev_due: Option<i64>,
    maturity: i64,
}

/// 一份原料（某 profile、某一版数据）。
#[derive(Clone)]
pub(crate) struct Snapshot {
    // 缓存命中判据（[SrsCore::stats_snapshot]，协议 3 的原料缓存）：换代后只在测试构建里编（G7-6），新代每条命令现读。
    #[cfg(test)]
    profile: String,
    #[cfg(test)]
    key: String,
    #[cfg(test)]
    gen: u64,
    cards: Vec<Card>,
    extra: Vec<String>,
    /// 按时刻升序。
    reviews: Vec<Rev>,
    /// 出处字典：(种类, 笔记缓存行的 `source_title`——带系列的出处是系列名、其余是原样标题，caches.rs
    /// `NoteInfo::of`)；种类空串 = 没有出处。
    sources: Vec<(String, String)>,
}

fn opt_text(v: ValueRef<'_>) -> Option<String> {
    match v {
        ValueRef::Text(_) | ValueRef::Blob(_) => super::ids::text(v),
        ValueRef::Integer(x) => Some(x.to_string()),
        _ => None,
    }
}

fn opt_int(v: ValueRef<'_>) -> Option<i64> {
    match v {
        ValueRef::Integer(x) => Some(x),
        ValueRef::Real(x) => Some(x as i64),
        _ => None,
    }
}

fn opt_real(v: ValueRef<'_>) -> Option<f64> {
    match v {
        ValueRef::Integer(x) => Some(x as f64),
        ValueRef::Real(x) => Some(x),
        _ => None,
    }
}

/// 出处字典：建原料时去重用。
#[derive(Default)]
struct Sources {
    list: Vec<(String, String)>,
    at: HashMap<(String, String), usize>,
}

impl Sources {
    fn of(list: Vec<(String, String)>) -> Sources {
        let at = list.iter().cloned().zip(0..).collect();
        Sources { list, at }
    }

    fn id(&mut self, kind: String, title: String) -> usize {
        let next = self.list.len();
        *self.at.entry((kind, title)).or_insert_with_key(|k| {
            self.list.push(k.clone());
            next
        })
    }
}

/// [Snapshot::apply] 的改动清单。ID 列表是给 `json_each` 的 JSON 数组（没有 = `[]`），编码由给查询的一方定。
pub(crate) struct StatsChange {
    /// 有增删改的卡。
    pub(crate) card_ids: Vec<String>,
    pub(crate) cards: String,
    /// 有增删改的笔记：它们的卡都重读（创建时刻、出处、语言在笔记行上）。
    pub(crate) notes: String,
    /// 有增删改的统计行的发生时刻。
    pub(crate) ats: Vec<i64>,
}

/// [Snapshot::apply] 的查询：`?1` = [owner]，`?2` = [StatsChange] 里对应的列表；列同 [Snapshot::load_with]。
pub(crate) struct StatsPatch<'a> {
    pub(crate) owner: i64,
    pub(crate) cards_by_id: &'a str,
    pub(crate) cards_by_note: &'a str,
    pub(crate) reviews_at: &'a str,
}

impl Card {
    /// [Snapshot::load_with] 第一条查询的一行。
    fn read(r: &rusqlite::Row<'_>, sources: &mut Sources) -> Result<Card, String> {
        let g = |i: usize| r.get_ref(i).map_err(sql);
        let text = |i: usize| -> Result<String, String> { Ok(opt_text(g(i)?).unwrap_or_default()) };
        let int = |i: usize| -> Result<i64, String> { Ok(opt_int(g(i)?).unwrap_or(0)) };
        let src = match opt_text(g(17)?) {
            None => None,
            Some(k) => Some(sources.id(k, opt_text(g(18)?).unwrap_or_default())),
        };
        Ok(Card {
            id: text(0)?,
            note: text(1)?,
            deck: text(2)?,
            queue: text(3)?,
            days: int(4)?,
            suspended: int(5)? != 0,
            buried_until: opt_int(g(6)?),
            fushi: text(7)? == "fushi",
            due_day: opt_int(g(8)?),
            due_at: opt_int(g(9)?),
            stab: opt_real(g(10)?),
            diff: opt_real(g(11)?),
            last: opt_int(g(12)?),
            lapses: int(13)?,
            reps: int(14)?,
            added_at: int(15)?,
            last_log: opt_text(g(16)?),
            src,
            language: text(19)?,
        })
    }
}

impl Rev {
    /// [Snapshot::load_with] 第二条查询的一行（归属卡的下标由调用方给）。
    fn read(r: &rusqlite::Row<'_>, card: usize) -> Result<Rev, String> {
        Ok(Rev {
            card,
            at: r.get(1).map_err(sql)?,
            off: r.get(2).map_err(sql)?,
            rating: r
                .get::<_, Option<i64>>(3)
                .map_err(sql)?
                .map(|x| x.clamp(0, 255) as u8),
            kind: r.get::<_, i64>(4).map_err(sql)?.clamp(0, KINDS as i64 - 1) as u8,
            dur: r.get(5).map_err(sql)?,
            prev_due: r.get(6).map_err(sql)?,
            maturity: r.get(7).map_err(sql)?,
        })
    }
}

impl Snapshot {
    /// 在一个只读快照里读原料：可见卡（`hidden = 0`，`added_at` = 笔记缓存的创建时刻，没有笔记缓存行时用卡片行上
    /// 记的）、出处字典、有效复习投影（按时刻升序）。
    #[cfg(test)]
    pub(crate) fn load(c: &Connection, profile: &str) -> Result<Snapshot, String> {
        Snapshot::load_with(
            c,
            "SELECT c.id, c.note_id, c.deck_id, c.queue, c.scheduled_days, c.suspended, c.buried_until_day, \
             c.scheduler, c.due_day, c.due_at, c.stability, c.difficulty, c.last_reviewed_at, c.lapses, c.reps, \
             COALESCE(n.created_at, c.note_created_at), c.last_log_id, n.source_kind, n.source_title, NULL \
             FROM srs_cards_cache c LEFT JOIN srs_notes_cache n ON n.id = c.note_id \
             WHERE c.profile_uid = srs_id(?1) AND c.hidden = 0",
            "SELECT card_id, occurred_at, utc_offset_min, rating, kind, duration_ms, prev_due_day, maturity_delta \
             FROM srs_stat_reviews WHERE profile_uid = srs_id(?1) ORDER BY occurred_at",
            &profile,
        )
    }

    /// [Snapshot::load] 的读法本身：[cards] 与 [reviews] 两条查询（`?1` = [owner]）的列与上面那两条一一对应，行就按它们
    /// 交回的顺序进原料（卡片的浮点和按这个顺序累加）。新代的读命令（`store/gen4/cmd/stats.rs`）换成新代的表、用同一份
    /// 解码与聚合。
    pub(crate) fn load_with(
        c: &Connection,
        cards: &str,
        reviews: &str,
        owner: &dyn rusqlite::ToSql,
    ) -> Result<Snapshot, String> {
        let mut stmt = c.prepare_cached(cards).map_err(sql)?;
        let mut it = stmt.query([owner]).map_err(sql)?;
        let mut cards = Vec::new();
        let mut sources = Sources::default();
        let mut index: HashMap<String, usize> = HashMap::new();
        while let Some(r) = it.next().map_err(sql)? {
            let card = Card::read(r, &mut sources)?;
            index.insert(card.id.clone(), cards.len());
            cards.push(card);
        }
        drop(it);
        let mut stmt = c.prepare_cached(reviews).map_err(sql)?;
        let mut it = stmt.query([owner]).map_err(sql)?;
        let mut reviews = Vec::new();
        let mut extra: Vec<String> = Vec::new();
        while let Some(r) = it.next().map_err(sql)? {
            let id = super::ids::col(r, 0).map_err(sql)?;
            let next = cards.len() + extra.len();
            let card = *index.entry(id).or_insert_with_key(|id| {
                extra.push(id.clone());
                next
            });
            reviews.push(Rev::read(r, card)?);
        }
        Ok(Snapshot {
            #[cfg(test)]
            profile: String::new(),
            #[cfg(test)]
            key: String::new(),
            #[cfg(test)]
            gen: 0,
            cards,
            extra,
            reviews,
            sources: sources.list,
        })
    }

    /// 把 [change] 点名的卡与统计行按库里现在的样子换进来，结果与 [Snapshot::load_with] 整份重读逐项相同（性质测试
    /// `gen4/cmd/resident_tests.rs`）。[q] 的查询列与 [Snapshot::load_with] 的两条一一对应；[order] = 卡行的顺序
    /// （整份读 `ORDER BY` 的同一个：卡片上的浮点和按行序累加，差一个位置末位就不同）。
    ///
    /// 代价随改动的行数：一次作答只换一张卡、插一条统计行。增删了卡才把统计行里的卡下标重排一遍（一趟整数加减）。
    pub(crate) fn apply(
        &mut self,
        c: &Connection,
        q: &StatsPatch<'_>,
        change: &StatsChange,
        order: &dyn Fn(&str, &str) -> std::cmp::Ordering,
    ) -> Result<(), String> {
        let moved = self.apply_cards(c, q, change, order)?;
        let landed = self.apply_reviews(c, q, change)?;
        if moved || (landed && !self.extra.is_empty()) {
            self.renumber_extra();
        }
        Ok(())
    }

    /// 可见卡：点名的卡与点名的笔记的卡重读。返回卡的下标变没变（有增删）。
    fn apply_cards(
        &mut self,
        c: &Connection,
        q: &StatsPatch<'_>,
        change: &StatsChange,
        order: &dyn Fn(&str, &str) -> std::cmp::Ordering,
    ) -> Result<bool, String> {
        let mut sources = Sources::of(std::mem::take(&mut self.sources));
        let mut fresh: HashMap<String, Card> = HashMap::new();
        for (text, ids) in [
            (q.cards_by_id, &change.cards),
            (q.cards_by_note, &change.notes),
        ] {
            if ids == "[]" {
                continue;
            }
            let mut stmt = c.prepare_cached(text).map_err(sql)?;
            let mut it = stmt.query(rusqlite::params![q.owner, ids]).map_err(sql)?;
            while let Some(r) = it.next().map_err(sql)? {
                let card = Card::read(r, &mut sources)?;
                fresh.insert(card.id.clone(), card);
            }
        }
        self.sources = sources.list;
        let find = |cards: &[Card], id: &str| cards.binary_search_by(|x| order(&x.id, id));
        // 点名了、可见卡里却读不到的：删了或藏起来了。
        let mut gone: HashSet<usize> = HashSet::new();
        for id in &change.card_ids {
            if !fresh.contains_key(id) {
                if let Ok(i) = find(&self.cards, id) {
                    gone.insert(i);
                }
            }
        }
        let mut added: Vec<Card> = Vec::new();
        for (id, card) in fresh {
            match find(&self.cards, &id) {
                Ok(i) => self.cards[i] = card,
                Err(_) => added.push(card),
            }
        }
        if gone.is_empty() && added.is_empty() {
            return Ok(false);
        }
        added.sort_by(|a, b| order(&a.id, &b.id));
        let total = self.cards.len() + added.len() - gone.len();
        // 旧下标 → 新下标；不可见的归属卡接在可见卡后面，被去掉的可见卡与变成可见的归属卡换边。
        let mut to: Vec<usize> = Vec::with_capacity(self.cards.len() + self.extra.len());
        let mut cards: Vec<Card> = Vec::with_capacity(total);
        let mut extra: Vec<String> = Vec::new();
        let mut added = added.into_iter().peekable();
        let mut placed: HashMap<String, usize> = HashMap::new();
        for (i, card) in std::mem::take(&mut self.cards).into_iter().enumerate() {
            while let Some(a) = added.next_if(|a| order(&a.id, &card.id).is_lt()) {
                placed.insert(a.id.clone(), cards.len());
                cards.push(a);
            }
            if gone.contains(&i) {
                to.push(total + extra.len());
                extra.push(card.id);
            } else {
                to.push(cards.len());
                cards.push(card);
            }
        }
        for a in added {
            placed.insert(a.id.clone(), cards.len());
            cards.push(a);
        }
        for id in std::mem::take(&mut self.extra) {
            match placed.get(&id) {
                Some(&i) => to.push(i),
                None => {
                    to.push(total + extra.len());
                    extra.push(id);
                }
            }
        }
        for r in &mut self.reviews {
            r.card = to[r.card];
        }
        self.cards = cards;
        self.extra = extra;
        Ok(true)
    }

    /// 点名的发生时刻上的统计行整组重读、换掉旧的。返回有没有真的变（作答时那张卡的统计行整张删了重写，绝大多数时刻上
    /// 的行一字未变：不动它们）。
    fn apply_reviews(
        &mut self,
        c: &Connection,
        q: &StatsPatch<'_>,
        change: &StatsChange,
    ) -> Result<bool, String> {
        if change.ats.is_empty() {
            return Ok(false);
        }
        let list = Value::from(change.ats.clone()).to_string();
        let mut stmt = c.prepare_cached(q.reviews_at).map_err(sql)?;
        let mut it = stmt.query(rusqlite::params![q.owner, list]).map_err(sql)?;
        // 时刻 → 那一刻的行（按日志 ID，同整份读）；卡先记 ID，下面换成下标。
        let mut by: std::collections::BTreeMap<i64, Vec<(String, Rev)>> =
            change.ats.iter().map(|at| (*at, Vec::new())).collect();
        while let Some(r) = it.next().map_err(sql)? {
            let id = super::ids::col(r, 0).map_err(sql)?;
            let rev = Rev::read(r, 0)?;
            by.entry(rev.at).or_default().push((id, rev));
        }
        let name = |s: &Snapshot, i: usize| -> String {
            match s.cards.get(i) {
                Some(c) => c.id.clone(),
                None => s.extra[i - s.cards.len()].clone(),
            }
        };
        let mut changed: std::collections::BTreeMap<i64, Vec<(String, Rev)>> =
            std::collections::BTreeMap::new();
        for (at, rows) in by {
            let lo = self.reviews.partition_point(|r| r.at < at);
            let hi = self.reviews.partition_point(|r| r.at <= at);
            let old = &self.reviews[lo..hi];
            let same = old.len() == rows.len()
                && old
                    .iter()
                    .zip(&rows)
                    .all(|(o, (id, n))| Rev { card: 0, ..*o } == *n && name(self, o.card) == *id);
            if !same {
                changed.insert(at, rows);
            }
        }
        let Some((&first, _)) = changed.first_key_value() else {
            return Ok(false);
        };
        let ids: HashSet<&str> = changed
            .values()
            .flatten()
            .map(|(id, _)| id.as_str())
            .collect();
        let mut index: HashMap<String, usize> = HashMap::new();
        for (i, id) in self
            .cards
            .iter()
            .map(|c| &c.id)
            .chain(&self.extra)
            .enumerate()
        {
            if ids.contains(id.as_str()) {
                index.insert(id.clone(), i);
            }
        }
        // 第一处变化之前的不动，之后的归并一遍。
        let tail = self
            .reviews
            .split_off(self.reviews.partition_point(|r| r.at < first));
        let mut tail = tail.into_iter().peekable();
        for (at, rows) in changed {
            while let Some(r) = tail.next_if(|r| r.at < at) {
                self.reviews.push(r);
            }
            while tail.next_if(|r| r.at == at).is_some() {}
            for (id, rev) in rows {
                let next = self.cards.len() + self.extra.len();
                let card = *index.entry(id).or_insert_with_key(|id| {
                    self.extra.push(id.clone());
                    next
                });
                self.reviews.push(Rev { card, ..rev });
            }
        }
        self.reviews.extend(tail);
        Ok(true)
    }

    /// 不可见的归属卡只留还有统计行指着的，按第一次出现的先后编号（同整份读）。
    fn renumber_extra(&mut self) {
        let n = self.cards.len();
        let mut to: Vec<Option<usize>> = vec![None; self.extra.len()];
        let mut kept: Vec<String> = Vec::new();
        for r in &mut self.reviews {
            if r.card >= n {
                let old = r.card - n;
                let i = *to[old].get_or_insert_with(|| {
                    kept.push(std::mem::take(&mut self.extra[old]));
                    kept.len() - 1
                });
                r.card = n + i;
            }
        }
        self.extra = kept;
    }

    /// 测试：两份原料逐项相同（出处按内容比：增量那份的出处字典里可能留着已没有卡用的旧项）。
    #[cfg(test)]
    pub(crate) fn assert_same(&self, o: &Snapshot, tag: &str) {
        assert_eq!(self.cards.len(), o.cards.len(), "{tag}: cards");
        for (a, b) in self.cards.iter().zip(&o.cards) {
            let src = |s: &Snapshot, c: &Card| c.src.map(|k| s.sources[k].clone());
            assert_eq!(src(self, a), src(o, b), "{tag}: source of {}", a.id);
            assert_eq!(
                Card {
                    src: None,
                    ..a.clone()
                },
                Card {
                    src: None,
                    ..b.clone()
                },
                "{tag}"
            );
        }
        assert_eq!(self.extra, o.extra, "{tag}: extra");
        assert_eq!(self.reviews, o.reviews, "{tag}: reviews");
    }

    #[cfg(test)]
    pub(crate) fn sizes(&self) -> (usize, usize) {
        (self.cards.len(), self.reviews.len())
    }
}

/// [SrsCore] 上的统计缓存：最近一份原料 + 写连接上「改过统计原料」的代数。
#[derive(Default)]
pub(crate) struct StatsCache {
    /// 原料缓存：只有协议 3 的统计读命令用，换代后只在测试构建里编（G7-6）；生产构建只剩写入代数。
    #[cfg(test)]
    snapshot: Mutex<Option<Arc<Snapshot>>>,
    /// 写连接上的触发器（queue.rs `srs_study_touch`：卡片缓存 / 日志 / 笔记缓存 / 笔记修改记录）每记一次 +1，事务
    /// 结束（[StatsCache::settle]）时若期间记过再 +1：读原料前取代数，取到的与缓存上的不同就重读。
    gen: AtomicU64,
    touched: AtomicBool,
}

impl StatsCache {
    pub(crate) fn touch(&self) {
        self.touched.store(true, Ordering::SeqCst);
        self.gen.fetch_add(1, Ordering::SeqCst);
    }

    pub(crate) fn settle(&self) {
        if self.touched.swap(false, Ordering::SeqCst) {
            self.gen.fetch_add(1, Ordering::SeqCst);
        }
    }

    #[cfg(test)]
    pub(crate) fn generation(&self) -> u64 {
        self.gen.load(Ordering::SeqCst)
    }
}

impl SrsCore {
    #[cfg(test)]
    fn stats_cache(&self) -> &StatsCache {
        &self.study_hub.stats
    }

    /// [profile] 的原料：缓存上的那份与 [key]（Dart `SrsDbStore.statsFingerprint`）和写入代数都相同就直接用，否则在
    /// 一个只读快照里重读。代数在开快照之前取：读的途中有写入，下次一定重读。
    #[cfg(test)]
    pub(crate) fn stats_snapshot(&self, profile: &str, key: &str) -> Result<Arc<Snapshot>, String> {
        let cache = self.stats_cache();
        let gen = cache.gen.load(Ordering::SeqCst);
        {
            let s = cache.snapshot.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(s) = s
                .as_ref()
                .filter(|s| s.profile == profile && s.key == key && s.gen == gen)
            {
                return Ok(Arc::clone(s));
            }
        }
        let mut snap = self.read_visible(|c| Snapshot::load(c, profile))?;
        snap.profile = profile.to_owned();
        snap.key = key.to_owned();
        snap.gen = gen;
        let snap = Arc::new(snap);
        *cache.snapshot.lock().unwrap_or_else(|e| e.into_inner()) = Some(Arc::clone(&snap));
        Ok(snap)
    }

    /// 丢掉缓存的原料（profile 切走 / 清除后不再留着它的数据）。
    #[cfg(test)]
    pub(crate) fn stats_release(&self) {
        *self
            .stats_cache()
            .snapshot
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = None;
    }

    /// `stats_report`：一个范围 + 一个牌组子集的全部聚合值（见 [report]）。
    #[cfg(test)]
    pub(crate) fn stats_report(&self, profile: &str, req: &Value) -> Result<Value, String> {
        let snap = self.stats_snapshot(
            profile,
            req.get("key").and_then(Value::as_str).unwrap_or(""),
        )?;
        report_of(&snap, req)
    }

    /// `stats_recall`：RWKV-Instant 排队的复习卡（请求里 `recallDecks` / `recallFallback` 认定的牌组里、复习队列的
    /// 可见卡），按卡片行序：`{cards: [[卡, 笔记, 牌组, 最后一条日志 | null]…]}`。Dart 拿去问 RWKV 此刻的回忆率，再随
    /// `stats_report` 的 `recall` 交回来。
    #[cfg(test)]
    pub(crate) fn stats_recall(&self, profile: &str, req: &Value) -> Result<Value, String> {
        let snap = self.stats_snapshot(
            profile,
            req.get("key").and_then(Value::as_str).unwrap_or(""),
        )?;
        recall_of(&snap, req)
    }

    /// `stats_rows`：归一化之后逐卡 / 逐条的统计视图（与删除前 Dart `SrsStatCard` / `SrsStatReview` /
    /// `SrsStatMaturityEvent` 同一组字段）。只给回归向量（srs_stats_vectors_test）核对归一化本身用；界面不读。
    #[cfg(test)]
    pub(crate) fn stats_rows(&self, profile: &str, req: &Value) -> Result<Value, String> {
        let snap = self.stats_snapshot(
            profile,
            req.get("key").and_then(Value::as_str).unwrap_or(""),
        )?;
        rows_of(&snap, req)
    }
}

/// `stats_report` 的回包：原料 [snap] + 请求（[SrsCore::stats_report] 与新代读命令共用）。
pub(crate) fn report_of(snap: &Snapshot, req: &Value) -> Result<Value, String> {
    report_with(snap, req, HashMap::new())
}

/// 同 [report_of]，制卡来源的系列名按 [titles]（笔记 → 系列名，宿主的视频库推导，`store/series.rs`）。
pub(crate) fn report_with(
    snap: &Snapshot,
    req: &Value,
    titles: HashMap<String, String>,
) -> Result<Value, String> {
    let mut ctx = Ctx::parse(req)?;
    ctx.series = titles;
    Ok(report(snap, &ctx, req))
}

/// `stats_recall` 的回包（[SrsCore::stats_recall]）。
pub(crate) fn recall_of(snap: &Snapshot, req: &Value) -> Result<Value, String> {
    let ctx = Ctx::parse(req)?;
    let cards: Vec<Value> = snap
        .cards
        .iter()
        .filter(|c| c.queue == "review" && ctx.recall_deck(&c.deck))
        .map(|c| json!([c.id, c.note, c.deck, c.last_log]))
        .collect();
    Ok(json!({ "cards": cards }))
}

/// `stats_rows` 的回包（[SrsCore::stats_rows]）。
pub(crate) fn rows_of(snap: &Snapshot, req: &Value) -> Result<Value, String> {
    rows_with(snap, req, HashMap::new())
}

/// 同 [rows_of]，[titles] 同 [report_with]。
pub(crate) fn rows_with(
    snap: &Snapshot,
    req: &Value,
    titles: HashMap<String, String>,
) -> Result<Value, String> {
    {
        let mut ctx = Ctx::parse(req)?;
        ctx.series = titles;
        let v = View::build(&snap, &ctx, None, None);
        let id_of = |i: usize| -> &str {
            if i < snap.cards.len() {
                &snap.cards[i].id
            } else {
                &snap.extra[i - snap.cards.len()]
            }
        };
        let cards: Vec<Value> = v
            .cards
            .iter()
            .map(|&i| {
                let c = &snap.cards[i];
                let d = &v.derived[i];
                json!([
                    c.id,
                    c.note,
                    c.deck,
                    d.state.name(),
                    c.suspended,
                    d.buried,
                    c.fushi,
                    c.days,
                    c.due_day,
                    c.due_at,
                    c.stab,
                    c.diff,
                    d.r,
                    c.lapses,
                    c.reps,
                    d.added_day,
                    d.desired,
                    d.by_recall,
                ])
            })
            .collect();
        let reviews: Vec<Value> = v
            .reviews
            .iter()
            .map(|r| {
                json!([
                    id_of(r.card),
                    r.at,
                    r.day,
                    r.hour,
                    r.rating,
                    r.kind,
                    r.dur,
                    r.early
                ])
            })
            .collect();
        // 原始有效复习投影的成熟事件（含不可见卡，供投影回归测试核对投影表本身；统计页曲线只看 View::maturity）。
        let maturity: Vec<Value> = snap
            .reviews
            .iter()
            .filter(|r| r.maturity != 0)
            .map(|r| json!([id_of(r.card), ctx.day.index(r.at), r.maturity]))
            .collect();
        Ok(json!({
            "today": v.today,
            "cards": cards,
            "reviews": reviews,
            "maturity": maturity,
            "sources": sources_json(&snap, &v, &ctx.series),
        }))
    }
}

// ------------------------------------------------------------------ 请求

/// 一次统计请求的口径：此刻、日界、每个牌组的排程配置（可提取度模型、目标保留率、是否按 RWKV 排队）与 RWKV 回忆率。
struct Ctx {
    now: i64,
    day: Day,
    today: i64,
    /// 可提取度用的 FSRS 模型（请求必带的 `[[算法, 参数]…]` 建好；参数不合法、建不起来的那一个为 None）。
    models: Vec<Option<fsrs::FSRS>>,
    deck_models: HashMap<String, usize>,
    fallback_model: Option<usize>,
    desired: HashMap<String, f64>,
    fallback_desired: f64,
    recall_decks: HashSet<String>,
    recall_fallback: bool,
    /// RWKV 回忆率（卡 → 此刻与将来几个时刻的 R）；None = RWKV 不可用：没有按回忆率排队的卡。
    recall: Option<HashMap<String, Recall>>,
    /// 笔记 → 宿主的视频库推导的系列名（[report_with]）。
    series: HashMap<String, String>,
}

/// 一张 RWKV 排队卡的回忆率：此刻 + `recall.ahead` 给的将来时刻（非有限值 / 没给 = None）。
#[derive(Clone, Copy, Default)]
struct Recall {
    now: Option<f64>,
    ahead: [Option<f64>; RWKV_AHEAD],
}

impl Ctx {
    fn parse(req: &Value) -> Result<Ctx, String> {
        let i = |k: &str| {
            req.get(k)
                .and_then(Value::as_i64)
                .ok_or_else(|| format!("stats: missing {k}"))
        };
        let day = Day {
            utc_offset_min: i("utcOff")?,
            rollover_hour: i("rollover")?,
        };
        let now = i("now")?;
        // 统计与排程内核是同一个库：调用方一定给得出模型表，没有「不带模型 = 不算可提取度」这种请求。
        let models = req
            .get("models")
            .and_then(Value::as_array)
            .ok_or_else(|| "stats: missing models".to_string())?
            .iter()
            .map(|m| {
                let alg = m.get(0).and_then(Value::as_str)?;
                crate::Algorithm::parse(alg)
                    .ok()
                    .and_then(|a| crate::build_model(a, m.get(1)).ok())
            })
            .collect();
        let index_map = |k: &str| -> HashMap<String, usize> {
            req.get(k)
                .and_then(Value::as_object)
                .map(|m| {
                    m.iter()
                        .filter_map(|(k, v)| Some((k.clone(), v.as_u64()? as usize)))
                        .collect()
                })
                .unwrap_or_default()
        };
        let desired = req
            .get("desired")
            .and_then(Value::as_object)
            .map(|m| {
                m.iter()
                    .filter_map(|(k, v)| Some((k.clone(), v.as_f64()?)))
                    .collect()
            })
            .unwrap_or_default();
        let strings = |k: &str| -> HashSet<String> {
            req.get(k)
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        };
        // `recall.ahead`（可选）：将来时刻的 R，每个时刻一个与 `ids` 按位置对齐的数组。
        let recall = req.get("recall").and_then(Value::as_object).map(|m| {
            let ids = m.get("ids").and_then(Value::as_array);
            let rs = m.get("r").and_then(Value::as_array);
            let ahead: Vec<&Vec<Value>> = m
                .get("ahead")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(Value::as_array)
                .take(RWKV_AHEAD)
                .collect();
            let finite = |v: Option<&Value>| v.and_then(Value::as_f64).filter(|x| x.is_finite());
            let mut out = HashMap::new();
            if let (Some(ids), Some(rs)) = (ids, rs) {
                for (i, (id, r)) in ids.iter().zip(rs).enumerate() {
                    if let Some(id) = id.as_str() {
                        let mut rec = Recall {
                            now: finite(Some(r)),
                            ..Recall::default()
                        };
                        for (k, at) in ahead.iter().enumerate() {
                            rec.ahead[k] = finite(at.get(i));
                        }
                        out.insert(id.to_owned(), rec);
                    }
                }
            }
            out
        });
        Ok(Ctx {
            now,
            day,
            today: day.index(now),
            models,
            deck_models: index_map("deckModels"),
            fallback_model: req
                .get("fallbackModel")
                .and_then(Value::as_u64)
                .map(|v| v as usize),
            desired,
            fallback_desired: req
                .get("fallbackDesired")
                .and_then(Value::as_f64)
                .unwrap_or(0.9),
            recall_decks: strings("recallDecks"),
            recall_fallback: req.get("recallFallback") == Some(&Value::Bool(true)),
            recall,
            series: HashMap::new(),
        })
    }

    fn recall_deck(&self, deck: &str) -> bool {
        if self.recall_decks.contains(deck) {
            return true;
        }
        // 不在牌组树里的牌组归默认牌组（同 `SrsDeckTree.effectiveDeckOf`）。
        !self.desired.contains_key(deck) && self.recall_fallback
    }

    fn desired_of(&self, deck: &str) -> f64 {
        self.desired
            .get(deck)
            .copied()
            .unwrap_or(self.fallback_desired)
    }

    /// FSRS 可提取度（f32 计算，同 `ffsrs_retrievability_batch`）；新卡、没有记忆状态或上次复习时刻、模型建不起来、
    /// 结果不是有限值 = None。
    fn retrievability(&self, c: &Card, state: State) -> Option<f64> {
        if state == State::New {
            return None;
        }
        let (s, d, last) = (c.stab?, c.diff?, c.last?);
        let k = self
            .deck_models
            .get(&c.deck)
            .copied()
            .or(self.fallback_model)?;
        let model = self.models.get(k)?.as_ref()?;
        let memory = crate::Memory {
            s: s as f32,
            d: d as f32,
            sf: None,
        };
        let elapsed = (self.now - last).max(0) as f64 / DAY_MS as f64;
        let r = model.current_retrievability(memory.to_fsrs(), elapsed as f32);
        r.is_finite().then_some(f64::from(r))
    }
}

// ------------------------------------------------------------------ 归一化

/// 一张卡此刻的派生值（与日界 / 排程配置有关的那部分）。
#[derive(Clone, Copy)]
struct Derived {
    state: State,
    buried: bool,
    by_recall: bool,
    r: Option<f64>,
    /// RWKV 排队卡在将来几个时刻的 R（[Recall::ahead]）；别的卡全是 None。
    r_ahead: [Option<f64>; RWKV_AHEAD],
    added_day: i64,
    desired: f64,
}

/// 一条有效评分复习（日序号 / 小时 / 提前复习按请求的日界算）。
#[derive(Clone, Copy)]
struct Review {
    card: usize,
    at: i64,
    day: i64,
    hour: i64,
    rating: u8,
    kind: u8,
    dur: i64,
    early: bool,
}

impl Review {
    fn correct(&self) -> bool {
        self.rating > 1
    }
}

/// 一个牌组子集上的统计视图：选中的可见卡（行序）、它们的复习（时刻升序）与成熟变化。
struct View {
    today: i64,
    now: i64,
    derived: Vec<Derived>,
    cards: Vec<usize>,
    reviews: Vec<Review>,
    /// (卡, 日, ±1)。
    maturity: Vec<(usize, i64, i64)>,
}

impl View {
    /// [decks] = 只看这些牌组里的卡（复习与成熟变化按卡跟随；不可见的归属卡不属于任何牌组）；None = 全部（复习含
    /// 归属到不可见卡的历史记录，成熟变化只计仍在库里的可见卡：删卡没有对应的 -1 事件，计入会导致成熟卡曲线终点
    /// 永久高于当前成熟卡数）。
    fn build(
        s: &Snapshot,
        ctx: &Ctx,
        decks: Option<&HashSet<String>>,
        language: Option<&str>,
    ) -> View {
        let derived: Vec<Derived> = s
            .cards
            .iter()
            .map(|c| {
                let state = State::of(&c.queue, c.days);
                let by_recall = ctx.recall.is_some()
                    && state != State::New
                    && c.queue == "review"
                    && ctx.recall_deck(&c.deck);
                let recall = if by_recall {
                    ctx.recall
                        .as_ref()
                        .and_then(|m| m.get(&c.id).copied())
                        .unwrap_or_default()
                } else {
                    Recall::default()
                };
                let r = if by_recall {
                    recall.now
                } else {
                    ctx.retrievability(c, state)
                };
                Derived {
                    state,
                    buried: c.buried_until.is_some_and(|b| b > ctx.today),
                    by_recall,
                    r,
                    r_ahead: recall.ahead,
                    added_day: ctx.day.index(c.added_at),
                    desired: ctx.desired_of(&c.deck),
                }
            })
            .collect();
        let selected: Vec<bool> = s
            .cards
            .iter()
            .map(|c| {
                decks.is_none_or(|d| d.contains(&c.deck))
                    && language.is_none_or(|l| l == c.language)
            })
            .collect();
        let keep_extra_reviews = decks.is_none() && language.is_none_or(str::is_empty);
        let cards = (0..s.cards.len()).filter(|&i| selected[i]).collect();
        let mut reviews = Vec::new();
        let mut maturity = Vec::new();
        for r in &s.reviews {
            let (in_reviews, in_maturity) = if r.card < selected.len() {
                let hit = selected[r.card];
                (hit, hit)
            } else {
                (keep_extra_reviews, false)
            };
            if !in_reviews && !in_maturity {
                continue;
            }
            let day = ctx.day.index(r.at);
            if in_reviews {
                if let Some(rating) = r.rating {
                    reviews.push(Review {
                        card: r.card,
                        at: r.at,
                        day,
                        hour: (r.at + r.off * 60_000).rem_euclid(DAY_MS) / HOUR_MS,
                        rating,
                        kind: r.kind,
                        dur: r.dur,
                        early: r.prev_due.is_some_and(|p| p > day),
                    });
                }
            }
            if in_maturity && r.maturity != 0 {
                maturity.push((r.card, day, r.maturity));
            }
        }
        View {
            today: ctx.today,
            now: ctx.now,
            derived,
            cards,
            reviews,
            maturity,
        }
    }

    fn card<'a>(&'a self, s: &'a Snapshot, i: usize) -> (&'a Card, &'a Derived) {
        (&s.cards[i], &self.derived[i])
    }

    fn between(&self, first: i64, last: i64) -> impl Iterator<Item = &Review> {
        self.reviews
            .iter()
            .filter(move |r| r.day >= first && r.day <= last)
    }

    /// 有数据的最早一天（复习或加卡）；都没有时为今天。
    fn earliest_day(&self) -> i64 {
        let mut d = self.today;
        if let Some(r) = self.reviews.first() {
            d = d.min(r.day);
        }
        for &i in &self.cards {
            d = d.min(self.derived[i].added_day);
        }
        d
    }

    fn first_day_of(&self, range: &str) -> i64 {
        match range {
            "month" => self.today - 29,
            "threeMonths" => self.today - 89,
            "year" => self.today - 364,
            _ => self.today.min(self.earliest_day()),
        }
    }
}

// ------------------------------------------------------------------ 分桶

/// 日历日序号 → (年, 月, 日)（公历，1970-01-01 = 0）。
fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// (年, 月, 日) → 日历日序号。
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = if m > 2 { m - 3 } else { m + 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// [first]..[last] 切桶：≤ 92 天逐日，≤ 400 天逐周（从末日往回数整 7 天，最新一周恒完整），更长按自然月。
fn buckets(first: i64, last: i64) -> (&'static str, Vec<(i64, i64)>) {
    if last < first {
        return ("day", Vec::new());
    }
    let span = last - first + 1;
    if span <= 92 {
        return ("day", (first..=last).map(|d| (d, d)).collect());
    }
    if span <= 400 {
        let mut out = Vec::new();
        let mut end = last;
        while end >= first {
            out.push((first.max(end - 6), end));
            end -= 7;
        }
        out.reverse();
        return ("week", out);
    }
    let mut out = Vec::new();
    let (mut y, mut m, _) = civil_from_days(first);
    loop {
        let start = first.max(days_from_civil(y, m, 1));
        if start > last {
            break;
        }
        let next = if m == 12 {
            days_from_civil(y + 1, 1, 1)
        } else {
            days_from_civil(y, m + 1, 1)
        };
        out.push((start, last.min(next - 1)));
        m += 1;
        if m == 13 {
            m = 1;
            y += 1;
        }
    }
    ("month", out)
}

// ------------------------------------------------------------------ 直方图

fn median(sorted: &[f64]) -> Option<f64> {
    if sorted.is_empty() {
        return None;
    }
    let mid = sorted.len() / 2;
    Some(if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        (sorted[mid - 1] + sorted[mid]) / 2.0
    })
}

fn empty_hist() -> Value {
    json!({"bins": [], "total": 0, "mean": null, "median": null, "openEnded": false, "sum": 0.0})
}

/// 以「天」为单位的直方图：长尾截在 95 分位（末格「≥」），格宽取 1 / 2 / 5 × 10ⁿ 天里让格数 ≤ 24 的最小者。
fn days_hist(mut v: Vec<f64>) -> Value {
    if v.is_empty() {
        return empty_hist();
    }
    v.sort_by(f64::total_cmp);
    let sum = v.iter().fold(0.0, |a, b| a + b);
    let p95 = v[((v.len() - 1) as f64 * 0.95).floor() as usize];
    let max_v = v[v.len() - 1];
    let top = f64::max(1.0, p95.ceil());
    let mut width;
    let mut pow10 = 1.0;
    'outer: loop {
        for m in [1.0, 2.0, 5.0] {
            width = pow10 * m;
            if top / width <= 24.0 {
                break 'outer;
            }
        }
        pow10 *= 10.0;
    }
    let open = max_v >= top + width;
    let bins = if open {
        (top / width).ceil() as usize + 1
    } else {
        (f64::max(top, max_v) / width).floor() as usize + 1
    };
    let mut counts = vec![0i64; bins];
    for x in &v {
        let i = ((x / width).floor().max(0.0) as usize).min(bins - 1);
        counts[i] += 1;
    }
    json!({
        "bins": (0..bins).map(|i| json!([i as f64 * width, (i + 1) as f64 * width, counts[i]])).collect::<Vec<_>>(),
        "total": v.len(),
        "mean": sum / v.len() as f64,
        "median": median(&v),
        "openEnded": open,
        "sum": sum,
    })
}

/// 0..1 的直方图（[bins] 等宽格，1.0 落进末格）。
fn unit_hist(mut v: Vec<f64>, bins: usize) -> Value {
    if v.is_empty() {
        return empty_hist();
    }
    v.sort_by(f64::total_cmp);
    let mut counts = vec![0i64; bins];
    let mut sum = 0.0;
    for x in &v {
        sum += x;
        counts[((x * bins as f64).floor().max(0.0) as usize).min(bins - 1)] += 1;
    }
    json!({
        "bins": (0..bins).map(|i| json!([i as f64 / bins as f64, (i + 1) as f64 / bins as f64, counts[i]])).collect::<Vec<_>>(),
        "total": v.len(),
        "mean": sum / v.len() as f64,
        "median": median(&v),
        "openEnded": false,
        "sum": sum,
    })
}

// ------------------------------------------------------------------ 字符串（Dart 口径）

/// Dart `String.trim` 认的空白：Unicode White_Space，外加 U+FEFF。
fn dart_trim(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}')
}

/// 制卡来源（按笔记计）：同种类同标题（标题去两侧空白）归一组，按笔记数倒序、种类、标题。带系列的出处按系列名计
/// （「系列 → 集」的上一级，反馈 MCJLSBR5Wg）：系列名在缓存刷新时已写进笔记缓存行的 `source_title`（caches.rs
/// `NoteInfo::of`，与出处分组键 `source_key` 同一个判据 store/browse.rs `source_series`），这里读到的标题就是它，
/// 不再另判一遍。宿主的视频库认得的笔记以 [series]（笔记 → 系列名）为准，存量卡因此也按系列计（BUG-6332）。
fn sources_json(s: &Snapshot, v: &View, series: &HashMap<String, String>) -> Value {
    let mut order: Vec<(String, String)> = Vec::new();
    let mut counts: HashMap<(String, String), i64> = HashMap::new();
    let mut seen: HashSet<&str> = HashSet::new();
    for &i in &v.cards {
        let c = &s.cards[i];
        if !seen.insert(&c.note) {
            continue;
        }
        let key = match c.src.map(|k| &s.sources[k]) {
            Some((kind, title)) if !kind.is_empty() => (
                kind.clone(),
                dart_trim(series.get(&c.note).unwrap_or(title)).to_owned(),
            ),
            _ => (String::new(), String::new()),
        };
        let n = counts.entry(key.clone()).or_insert(0);
        if *n == 0 {
            order.push(key);
        }
        *n += 1;
    }
    let mut out: Vec<(String, String, i64)> = order
        .into_iter()
        .map(|k| {
            let n = counts[&k];
            (k.0, k.1, n)
        })
        .collect();
    out.sort_by(|a, b| {
        b.2.cmp(&a.2)
            .then_with(|| cmp_utf16(&a.0, &b.0))
            .then_with(|| cmp_utf16(&a.1, &b.1))
    });
    Value::Array(out.into_iter().map(|(k, t, n)| json!([k, t, n])).collect())
}

// ------------------------------------------------------------------ 聚合

/// 一个时间窗的保留率与复习合计：`[年轻答对, 年轻总数, 成熟答对, 成熟总数, 复习数, 用时, 学习天数, 天数]`。
fn window(v: &View, first: i64, last: i64) -> Value {
    let (mut yo, mut ya, mut mo, mut ma, mut n, mut ms) = (0i64, 0i64, 0i64, 0i64, 0i64, 0i64);
    let mut studied: HashSet<i64> = HashSet::new();
    for r in v.between(first, last) {
        n += 1;
        ms += r.dur;
        studied.insert(r.day);
        match r.kind {
            K_YOUNG => {
                ya += 1;
                if r.correct() {
                    yo += 1;
                }
            }
            K_MATURE => {
                ma += 1;
                if r.correct() {
                    mo += 1;
                }
            }
            _ => {}
        }
    }
    json!([
        yo,
        ya,
        mo,
        ma,
        n,
        ms,
        studied.len(),
        (last - first + 1).max(0)
    ])
}

/// 一个范围 + 一个牌组子集的全部聚合值。请求：
///
/// - `range`：`month` / `threeMonths` / `year` / `all`（复习量、用时、按小时、评分按钮、添加、成熟卡增长、范围保留率）；
/// - `decks`：只看这些牌组里的卡（Dart 按牌组树展开好的子树）；缺省 = 全部；
/// - `future`：未来到期看几天（含今天）；缺省 = 最晚到期日（夹在 30..3650）；
/// - `windows`：`{名字: [往前第几天 | null = 最早一天, 往前第几天]}`，各回一个 [window]。
fn report(s: &Snapshot, ctx: &Ctx, req: &Value) -> Value {
    let decks: Option<HashSet<String>> = req.get("decks").and_then(Value::as_array).map(|a| {
        a.iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect()
    });
    let language = req["sourceLanguage"].as_str();
    let v = View::build(s, ctx, decks.as_ref(), language);
    let mut result = aggregate(
        s,
        &v,
        ctx.day,
        decks.is_some() || language.is_some(),
        req,
        &ctx.series,
    );
    if req["includeLanguages"] == true {
        let mut languages = s
            .cards
            .iter()
            .map(|c| c.language.as_str())
            .collect::<std::collections::BTreeSet<_>>();
        if s.reviews
            .iter()
            .any(|r| r.card >= s.cards.len() && r.rating.is_some())
        {
            languages.insert("");
        }
        result["sourceLanguages"] = json!(languages);
    }
    result
}

/// [report] 的聚合部分：[v] 是已按日界 / 排程配置归一好的视图（单测直接构造）。
fn aggregate(
    s: &Snapshot,
    v: &View,
    day: Day,
    filtered: bool,
    req: &Value,
    series: &HashMap<String, String>,
) -> Value {
    let today = v.today;
    let range = req.get("range").and_then(Value::as_str).unwrap_or("month");
    let first = v.first_day_of(range);
    let earliest = v.earliest_day();

    // 今日。
    let mut t_ratings = [0i64; 4];
    let mut t_kinds = [0i64; KINDS];
    let (mut t_n, mut t_ms, mut t_early, mut t_mok, mut t_mall) = (0i64, 0i64, 0i64, 0i64, 0i64);
    for r in v.between(today, today) {
        t_n += 1;
        t_ms += r.dur;
        t_ratings[(r.rating as usize).clamp(1, 4) - 1] += 1;
        t_kinds[r.kind as usize] += 1;
        if r.early {
            t_early += 1;
        }
        if r.kind == K_MATURE {
            t_mall += 1;
            if r.correct() {
                t_mok += 1;
            }
        }
    }

    // 日历与打卡。
    let mut by_day: std::collections::BTreeMap<i64, i64> = std::collections::BTreeMap::new();
    for r in &v.reviews {
        *by_day.entry(r.day).or_insert(0) += 1;
    }
    let mut current = 0i64;
    let mut d = if by_day.contains_key(&today) {
        today
    } else {
        today - 1
    };
    while by_day.contains_key(&d) {
        current += 1;
        d -= 1;
    }
    let (mut longest, mut run, mut prev) = (0i64, 0i64, None::<i64>);
    for &x in by_day.keys() {
        run = if prev.is_some_and(|p| x == p + 1) {
            run + 1
        } else {
            1
        };
        longest = longest.max(run);
        prev = Some(x);
    }

    // 未来到期。
    let mut far = 30i64;
    for &i in &v.cards {
        let (c, dv) = v.card(s, i);
        if !c.fushi || c.suspended || !dv.state.is_review() || dv.by_recall {
            continue;
        }
        far = far.max(c.due_day.unwrap_or(today) - today + 1);
    }
    let far = far.min(3650);
    let n = req
        .get("future")
        .and_then(Value::as_i64)
        .unwrap_or(far)
        .max(1) as usize;
    let mut per_day = vec![0i64; n];
    let mut young_day = vec![0i64; n];
    let (mut overdue, mut by_recall, mut load) = (0i64, 0i64, 0.0f64);
    // RWKV 此刻 / 有没有按到期日排队的卡。
    let mut recall_ids: HashSet<usize> = HashSet::new();
    let (mut r_due, mut r_near, mut due_date) = (0i64, 0i64, false);
    // 停在这里的话：此刻还在目标线上、到第 k 个将来时刻已掉到线下的张数；有没有哪张卡带了将来时刻的 R。
    let (mut r_ahead, mut any_ahead) = ([0i64; RWKV_AHEAD], false);
    let mut r_bins = [0i64; RWKV_RECALL_BINS];
    for &i in &v.cards {
        let (c, dv) = v.card(s, i);
        if !c.fushi || c.suspended {
            continue;
        }
        if dv.by_recall && dv.state.is_review() {
            by_recall += 1;
            recall_ids.insert(i);
            if let Some(r) = dv.r.filter(|r| r.is_finite()) {
                r_bins[((r.clamp(0.0, 1.0) * RWKV_RECALL_BINS as f64) as usize)
                    .min(RWKV_RECALL_BINS - 1)] += 1;
                if r <= dv.desired {
                    r_due += 1;
                } else {
                    if r <= dv.desired + NEAR_MARGIN {
                        r_near += 1;
                    }
                    for (k, later) in dv.r_ahead.iter().enumerate() {
                        if let Some(later) = later.filter(|x| x.is_finite()) {
                            any_ahead = true;
                            if later <= dv.desired {
                                r_ahead[k] += 1;
                            }
                        }
                    }
                }
            }
            continue;
        }
        if dv.state != State::New {
            due_date = true;
        }
        let (offset, young) = match dv.state {
            State::New => continue,
            State::Learning | State::Relearning => {
                load += 1.0;
                let at = c.due_at.unwrap_or(v.now);
                ((day.index(at) - today).max(0), true)
            }
            State::Young | State::Mature => {
                load += 1.0 / c.days.max(1) as f64;
                (c.due_day.unwrap_or(today) - today, dv.state == State::Young)
            }
        };
        if offset < 0 {
            overdue += 1;
            continue;
        }
        let o = offset as usize;
        if o >= n {
            continue;
        }
        per_day[o] += 1;
        if young {
            young_day[o] += 1;
        }
    }
    let rwkv_now = if recall_ids.is_empty() {
        Value::Null
    } else {
        let reviewed = v
            .reviews
            .iter()
            .filter(|r| r.day > today - 30 && r.day <= today && recall_ids.contains(&r.card))
            .count();
        json!([
            recall_ids.len(),
            r_due,
            r_near,
            reviewed as f64 / 30.0,
            if any_ahead {
                json!(r_ahead)
            } else {
                Value::Null
            },
            r_bins
        ])
    };
    let (future_unit, future_spans) = buckets(today, today + n as i64 - 1);
    let future_buckets: Vec<Value> = future_spans
        .iter()
        .map(|&(a, b)| {
            let (lo, hi) = ((a - today) as usize, (b - today) as usize);
            json!([
                a,
                b,
                per_day[lo..=hi].iter().sum::<i64>(),
                young_day[lo..=hi].iter().sum::<i64>()
            ])
        })
        .collect();

    // 范围：复习量 / 用时、成熟卡增长、添加、按小时、按钮。
    let (unit, spans) = buckets(first, today);
    let mut counts = vec![[0i64; KINDS]; spans.len()];
    let mut durs = vec![[0i64; KINDS]; spans.len()];
    let mut hourly = [[0i64; 24]; 2];
    let mut buttons = [[0i64; 4]; 3];
    for r in v.between(first, today) {
        if let Ok(k) = spans.binary_search_by(|&(a, b)| {
            if b < r.day {
                std::cmp::Ordering::Less
            } else if a > r.day {
                std::cmp::Ordering::Greater
            } else {
                std::cmp::Ordering::Equal
            }
        }) {
            counts[k][r.kind as usize] += 1;
            durs[k][r.kind as usize] += r.dur;
        }
        let h = r.hour.clamp(0, 23) as usize;
        hourly[0][h] += 1;
        if r.correct() {
            hourly[1][h] += 1;
        }
        let g = match r.kind {
            K_NEW | K_LEARN | K_RELEARN => Some(0),
            K_YOUNG => Some(1),
            K_MATURE => Some(2),
            _ => None,
        };
        if let Some(g) = g {
            buttons[g][(r.rating as usize).clamp(1, 4) - 1] += 1;
        }
    }
    let mut events: Vec<(i64, i64)> = v
        .maturity
        .iter()
        .filter(|&&(card, _, _)| card < s.cards.len())
        .map(|&(_, d, x)| (d, x))
        .collect();
    events.sort_by_key(|e| e.0);
    let mut mature_at = Vec::with_capacity(spans.len());
    let (mut running, mut ei) = (0i64, 0usize);
    for &(_, last) in &spans {
        while ei < events.len() && events[ei].0 <= last {
            running += events[ei].1;
            ei += 1;
        }
        mature_at.push(running.max(0));
    }
    let mut added = vec![0i64; spans.len()];
    for &i in &v.cards {
        let a = v.derived[i].added_day;
        if let Some(k) = spans.iter().position(|&(x, y)| a >= x && a <= y) {
            added[k] += 1;
        }
    }

    // 卡片计数、分布、期望保留率。
    let mut cc = [0i64; 7];
    let (mut iv, mut st, mut df, mut rt) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
    for &i in &v.cards {
        let (c, dv) = v.card(s, i);
        if c.suspended {
            cc[5] += 1;
        } else if dv.buried {
            cc[6] += 1;
        } else {
            cc[match dv.state {
                State::New => 0,
                State::Learning => 1,
                State::Relearning => 2,
                State::Young => 3,
                State::Mature => 4,
            }] += 1;
        }
        if dv.state.is_review() {
            iv.push(c.days as f64);
        }
        if dv.state != State::New {
            if let Some(x) = c.stab {
                st.push(x);
            }
            if let Some(x) = c.diff {
                df.push(((x - 1.0) / 9.0).clamp(0.0, 1.0));
            }
            if let Some(x) = dv.r {
                rt.push(x.clamp(0.0, 1.0));
            }
        }
    }
    let any_review = v.cards.iter().any(|&i| v.derived[i].state.is_review());
    let (mut dsum, mut dn) = (0.0f64, 0usize);
    for &i in &v.cards {
        if any_review && !v.derived[i].state.is_review() {
            continue;
        }
        dsum += v.derived[i].desired;
        dn += 1;
    }

    // 首页 / 小组件。
    let mut today_by_deck: Map<String, Value> = Map::new();
    {
        let mut m: HashMap<&str, i64> = HashMap::new();
        for r in v.between(today, today) {
            if r.card < s.cards.len() && (!filtered || v.cards.binary_search(&r.card).is_ok()) {
                *m.entry(s.cards[r.card].deck.as_str()).or_insert(0) += 1;
            }
        }
        let mut keys: Vec<&&str> = m.keys().collect();
        keys.sort();
        for k in keys {
            today_by_deck.insert((*k).to_owned(), json!(m[*k]));
        }
    }
    let mut learning_due_ats = Vec::new();
    for &i in &v.cards {
        let (c, dv) = v.card(s, i);
        if !c.fushi || c.suspended || dv.buried {
            continue;
        }
        if matches!(dv.state, State::Learning | State::Relearning) {
            if let Some(at) = c.due_at.filter(|&at| at > v.now) {
                learning_due_ats.push(at);
            }
        }
    }

    let mut windows = Map::new();
    if let Some(w) = req.get("windows").and_then(Value::as_object) {
        for (name, spec) in w {
            let a = spec.get(0).and_then(Value::as_i64);
            let b = spec.get(1).and_then(Value::as_i64).unwrap_or(0);
            let from = a.map_or(earliest, |a| today - a);
            windows.insert(name.clone(), window(v, from, today - b));
        }
    }

    json!({
        "today": today,
        "empty": v.reviews.is_empty() && v.cards.is_empty(),
        "earliestDay": earliest,
        "firstDay": first,
        "todayStats": [t_n, t_ms, t_ratings, t_kinds, t_early, t_mok, t_mall],
        "streak": [current, longest],
        "countsByDay": by_day.iter().map(|(d, n)| json!([d, n])).collect::<Vec<_>>(),
        "future": {
            "overdue": overdue,
            "byRecall": by_recall,
            "load": load,
            "perDay": per_day,
            "youngPerDay": young_day,
            "unit": future_unit,
            "buckets": future_buckets,
        },
        "furthestDue": far,
        "rwkvNow": rwkv_now,
        "hasDueDateCards": due_date,
        "reviews": {
            "unit": unit,
            "buckets": spans.iter().enumerate().map(|(k, &(a, b))| json!([a, b, counts[k], durs[k]])).collect::<Vec<_>>(),
        },
        "matureAt": mature_at,
        "added": added,
        "cardCounts": cc,
        "hist": {
            "interval": days_hist(iv),
            "stability": days_hist(st),
            "difficulty": unit_hist(df, 10),
            "retrievability": unit_hist(rt, 20),
        },
        "hourly": [hourly[0], hourly[1]],
        "buttons": buttons,
        "windows": windows,
        "desiredRetention": if dn == 0 { Value::Null } else { json!(dsum / dn as f64) },
        "sources": sources_json(s, v, series),
        "todayByDeck": today_by_deck,
        "learningDueAts": learning_due_ats,
    })
}

#[cfg(test)]
#[path = "stats_tests.rs"]
mod tests;
