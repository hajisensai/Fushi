//! 常驻复习队列（按 profile）：牌组计数原料、到期复习候选、学习卡与「今天」的作答日志留在内存里，随写入增量
//! 更新；`study` 命令（store/study.rs）每次排队只读这份状态，不再按子树全部卡聚合 / 扫一遍到期卡。
//!
//! 协议 3 与新代共用这一份会话：「从哪读」抽成 [Feed]（协议 3 [P3Feed] 读 `srs_cards_cache` / `srs_review_logs`；新代
//! `store/gen4/cmd/study.rs` 读缓存层 `cards` 与日志索引，会话按集合号分、由库句柄 `G4Core` 持有），「写入怎么记账」各自装
//! 写连接上的临时触发器（下面是协议 3 的；新代的在那里，记进同一个 [StudyHub] 的待重读清单、同一套事务边界）。
//!
//! 以前（L2）每次排队：计数原料 `GROUP BY deck_id` 走覆盖索引扫子树全部卡、到期候选顺着到期索引扫全部到期卡
//! 做有界排序，十万张到期卡一次排队约 100 ms，评一张卡就排一次。现在（对齐 Anki v3 queue builder 的「建一次、
//! 答一张改一张」）：
//!
//! - **建**：一个 profile 第一次排队（或换了「今天」、攒的改动太多）时整份扫一遍缓存行与最近 30 天日志
//!   （[Session::build]），之后同一天里只做增量。
//! - **增量的来源**：写连接上装了临时触发器（[StudyHub::install]），`srs_cards_cache` / `srs_review_logs` 的
//!   每次增删改（Rust 的缓存刷新、作答、收段重放，Dart 经执行器直接写的 SQL 一样会触发）把那一行的 id 记进
//!   「待重读」。排队时按 id 重读那几行、先减旧贡献再加新贡献（[Session::reread]）——永远以库里的行为准，
//!   不信写入方报的值，所以 Drift 嵌套事务的 `ROLLBACK TO`、整笔回滚都不会让内存与库分叉：被回滚的行也在
//!   「待重读」里，重读到的就是回滚后的值。
//! - **事务边界**（失效判据）：写连接上的事务没结束时，触发器记下的 id 是「未提交」的；写连接回到 autocommit
//!   （写锁守卫释放时检查，[StudyHub::settle]）才挪进「已提交」。挪动晚于 COMMIT 对别的连接可见（守卫释放在
//!   COMMIT 之后；SQLite 也没有「提交可见的同一刻」的钩子：commit hook 在可见之前、提前挪会让读快照取走 id 却
//!   看不到提交，之后永远漏读），所以排队无论在哪条连接上都**两种 id 都重读**：已提交的取走，未提交的只读不清。
//!   读快照上重读一行未提交的改动读到的是旧值（与快照一致），提交 / 回滚挪进已提交后再按终态重读一遍——重读
//!   以库里的行为准，幂等。以前读快照只重读已提交的：COMMIT 之后、守卫释放之前开的快照看得见新行却不重读它，
//!   这一次排队漏读（集成审查【中低】）。
//! - **整份重建**：会话的日界（今天的日序号、翻日时刻、UTC 偏移）与请求不同（跨日：到期 / 埋卡 / 最近 30 天
//!   都随日变）；或一个 profile 攒的待重读 id 超过 [DIRTY_CAP]（导入、整体重建缓存、大同步收段），不再逐个记。
//! - 牌组树（含每日上限、父子关系、新卡顺序）不在会话里：协议 3 每次排队照读，新代取常驻的一份
//!   （`store/gen4/deck_trees.rs`，牌组一变就作废），改上限立即生效；新卡出卡仍走
//!   部分索引的 `LIMIT 1`（按新卡顺序命中第一张即停）。
//!
//! 到期复习候选按「此刻的可提取度」R = 1/(1 + t/(9S)) 排序，随此刻变化，排不成固定序。每个牌组把候选按稳定度
//! 分块、块上记（稳定度, 上次作答）的上下界，块组成一棵线段树；取最低 R 时按块的 R 下界最优先搜索，下界已高于
//! 当前最好的块整块跳过（[DueIndex::best]）。下界由同一组浮点运算在端点上算出：IEEE 除法 / 加法对每个参数单调，
//! 所以下界对块里每张卡**按 SQL 同一条式子算出的** R 都成立，结果与旧的 `ORDER BY R, id LIMIT 1` 逐张相同
//! （含 R 相等按 id、除以零得 NULL 排最前）。一次取最低只访问少数几块，不随到期卡数线性增长。
//!
//! 牌组设置「复习顺序」（`reviewOrder`，store/study.rs [ReviewOrder]）选了 R 以外的顺序时，排序键与此刻无关
//! （[order_key]：到期日 / 难度 / 间隔 / 当天哈希），每个牌组另建一份按键有序的 `BTreeSet`。按需懒建
//! （[Session::ensure_order]：第一次有人按这个顺序出卡时遍历到期候选建一次），之后随增量重读同步增删；会话
//! 跨日整份重建，当天哈希里的「今天」随之换。
//!
//! 牌组设置「新卡顺序」选了「词频 + 等待」（store/study.rs [crate::store::study::NewOrder]）时，「等待时长」那一路
//! 要按笔记创建时刻取最早的新卡：同样按需懒建一份有序集合（[Session::ensure_waiting]），随增量重读同步增删。库里
//! 没有按创建时刻的部分索引（加它要动 schema 与规划统计），而卡行本来就都在会话里，不必落库。

use std::cmp::Ordering;
use std::collections::{BTreeSet, BinaryHeap, HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard};

use rusqlite::functions::FunctionFlags;
use rusqlite::{Connection, params_from_iter, types::Value as Sql};
use serde_json::Value;

use crate::projection::Day;
use crate::store::study::{CardIx, P3Tables, ReviewOrder, Tables};
use crate::store::sync2::sql;

const DAY_MS: i64 = 86_400_000;
/// SQLite 变量上限内的 IN 列表分块。
const CHUNK: usize = 400;
/// 一个 profile 攒着的待重读 id 超过这个数就不再逐个记，下次排队整份重建（一次重建约等于重读这么多行）。
pub(crate) const DIRTY_CAP: usize = 20_000;
/// 学习卡的「快到期」窗口（与 study.rs 同一个数）。
pub(crate) const LEARN_AHEAD_MS: i64 = 20 * 60_000;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

// ------------------------------------------------------------------ 待重读

/// 触发器记下的行种类（`srs_study_touch` 的第一个参数）。
pub(crate) const TOUCH_CARD: i64 = 0;
pub(crate) const TOUCH_LOG: i64 = 1;
/// 笔记：笔记缓存行、笔记的修改记录、修改记录的服务器时刻（浏览会话 store/browse.rs 用）。
const TOUCH_NOTE: i64 = 2;
/// 「整份都可能变了」（新代：别名表变了，日志 / 卡归到的规范 ID 可能整批改变）：直接记成攒满（[Dirty::overflow]），
/// 下次排队整份重建。
pub(crate) const TOUCH_ALL: i64 = 3;

/// 一个 profile 写过、还没重读进会话的卡 / 日志 / 笔记 id。
#[derive(Default, Clone, Debug)]
pub(crate) struct Dirty {
    pub(crate) cards: HashSet<String>,
    pub(crate) logs: HashSet<String>,
    pub(crate) notes: HashSet<String>,
    /// 有增删改的统计行的发生时刻（毫秒；新代缓存层 `stats` 的主键打头列）。
    pub(crate) stats_at: HashSet<i64>,
    /// 攒满了 [DIRTY_CAP]：不再逐个记，下次整份重建。
    pub(crate) overflow: bool,
}

impl Dirty {
    fn add(&mut self, kind: i64, id: String) {
        if self.overflow {
            return;
        }
        if kind == TOUCH_ALL {
            self.overflow();
            return;
        }
        match kind {
            TOUCH_LOG => &mut self.logs,
            TOUCH_NOTE => &mut self.notes,
            _ => &mut self.cards,
        }
        .insert(id);
        self.cap();
    }

    /// 什么都没记下（攒满的不算空）。
    pub(crate) fn is_empty(&self) -> bool {
        !self.overflow
            && self.cards.is_empty()
            && self.logs.is_empty()
            && self.notes.is_empty()
            && self.stats_at.is_empty()
    }

    fn add_stats_at(&mut self, at: i64) {
        if !self.overflow {
            self.stats_at.insert(at);
            self.cap();
        }
    }

    fn cap(&mut self) {
        if self.cards.len() + self.logs.len() + self.notes.len() + self.stats_at.len() > DIRTY_CAP {
            self.overflow();
        }
    }

    /// 记成攒满：不再逐个记，下次整份重建。
    fn overflow(&mut self) {
        *self = Dirty {
            overflow: true,
            ..Dirty::default()
        };
    }

    fn merge(&mut self, o: Dirty) {
        if o.overflow {
            self.overflow();
            return;
        }
        for id in o.cards {
            self.add(TOUCH_CARD, id);
        }
        for id in o.logs {
            self.add(TOUCH_LOG, id);
        }
        for id in o.notes {
            self.add(TOUCH_NOTE, id);
        }
        for at in o.stats_at {
            self.add_stats_at(at);
        }
    }
}

/// 一个消费方（复习队列 / 浏览会话）的待重读清单：各自取走、互不影响。
#[derive(Default)]
struct Consumer {
    /// 写连接上还没结束的事务里写过的（未提交，或已回滚但写锁还没放）。
    pending: HashMap<String, Dirty>,
    /// 已提交（对读快照可见）、还没重读的。
    committed: HashMap<String, Dirty>,
}

impl Consumer {
    fn settle(&mut self) {
        for (p, d) in std::mem::take(&mut self.pending) {
            self.committed.entry(p).or_default().merge(d);
        }
    }

    /// 取走 [profile] 已提交的待重读；[uncommitted] 时再并上未提交的（不清掉，提交 / 回滚后还要按终态重读）。
    fn take(&mut self, profile: &str, uncommitted: bool) -> Dirty {
        let mut d = self.committed.remove(profile).unwrap_or_default();
        if uncommitted {
            if let Some(p) = self.pending.get(profile) {
                d.merge(p.clone());
            }
        }
        d
    }
}

#[derive(Default)]
struct Touched {
    /// 复习队列：卡与日志。
    study: Consumer,
    /// 浏览会话（store/browse.rs）：卡与笔记。
    browse: Consumer,
    /// 统计原料（store/stats.rs，新代的 `dispatch.rs` `stats`）：卡、笔记与统计行。
    stats: Consumer,
    /// 复习队列按「净变化」判整份重建的行（[StudyHub::touch_study_net]）：会话键 → 行 → 写连接上还没结束的事务里
    /// 插入次数减删除次数。
    study_net: HashMap<String, HashMap<String, i64>>,
}

/// 一个会话键下有没有净变化的行（插入与删除没有互相抵消）。
fn net_moved(net: &HashMap<String, HashMap<String, i64>>, key: &str) -> bool {
    net.get(key).is_some_and(|m| m.values().any(|n| *n != 0))
}

/// 一个 [crate::store::SrsCore] 的常驻复习队列：待重读清单 + 各 profile 的会话。
#[derive(Default)]
pub(crate) struct StudyHub {
    touched: Mutex<Touched>,
    /// 统计原料的缓存与写入代数（store/stats.rs）：同一组触发器每记一次就推进代数。
    pub(crate) stats: crate::store::stats::StatsCache,
    sessions: Mutex<HashMap<String, Session>>,
    /// 新代的常驻牌组树（`store/gen4/deck_trees.rs`）：同一组写连接触发器记账、同一个事务边界（[StudyHub::settle]）。
    pub(crate) decks: Arc<crate::store::gen4::deck_trees::DeckTrees>,
    /// 测试：整份重建过几次。
    #[cfg(test)]
    pub(crate) builds: std::sync::atomic::AtomicUsize,
}

/// 写连接上的临时触发器（只在这条连接上、不进库文件、不随备份走）：缓存行与日志的每次增删改记下 id。
pub(crate) const TRIGGERS: &str = "
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_card_ins AFTER INSERT ON main.srs_cards_cache
  BEGIN SELECT srs_study_touch(0, NEW.profile_uid, NEW.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_card_upd AFTER UPDATE ON main.srs_cards_cache
  BEGIN SELECT srs_study_touch(0, NEW.profile_uid, NEW.id);
        SELECT srs_study_touch(0, OLD.profile_uid, OLD.id) WHERE OLD.id IS NOT NEW.id OR OLD.profile_uid IS NOT NEW.profile_uid; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_card_del AFTER DELETE ON main.srs_cards_cache
  BEGIN SELECT srs_study_touch(0, OLD.profile_uid, OLD.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_log_ins AFTER INSERT ON main.srs_review_logs
  BEGIN SELECT srs_study_touch(1, NEW.profile_uid, NEW.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_log_upd AFTER UPDATE ON main.srs_review_logs
  BEGIN SELECT srs_study_touch(1, NEW.profile_uid, NEW.id);
        SELECT srs_study_touch(1, OLD.profile_uid, OLD.id) WHERE OLD.id IS NOT NEW.id OR OLD.profile_uid IS NOT NEW.profile_uid; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_study_log_del AFTER DELETE ON main.srs_review_logs
  BEGIN SELECT srs_study_touch(1, OLD.profile_uid, OLD.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_note_ins AFTER INSERT ON main.srs_notes_cache
  BEGIN SELECT srs_study_touch(2, NEW.profile_uid, NEW.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_note_upd AFTER UPDATE ON main.srs_notes_cache
  BEGIN SELECT srs_study_touch(2, NEW.profile_uid, NEW.id);
        SELECT srs_study_touch(2, OLD.profile_uid, OLD.id) WHERE OLD.id IS NOT NEW.id OR OLD.profile_uid IS NOT NEW.profile_uid; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_note_del AFTER DELETE ON main.srs_notes_cache
  BEGIN SELECT srs_study_touch(2, OLD.profile_uid, OLD.id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_edit_ins AFTER INSERT ON main.srs_field_edits WHEN NEW.entity_kind = 'note'
  BEGIN SELECT srs_study_touch(2, NEW.profile_uid, NEW.entity_id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_edit_upd AFTER UPDATE ON main.srs_field_edits
  BEGIN SELECT srs_study_touch(2, NEW.profile_uid, NEW.entity_id) WHERE NEW.entity_kind = 'note';
        SELECT srs_study_touch(2, OLD.profile_uid, OLD.entity_id) WHERE OLD.entity_kind = 'note'; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_edit_del AFTER DELETE ON main.srs_field_edits WHEN OLD.entity_kind = 'note'
  BEGIN SELECT srs_study_touch(2, OLD.profile_uid, OLD.entity_id); END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_stamp_ins AFTER INSERT ON main.srs_event_local WHEN NEW.server_time IS NOT NULL
  BEGIN SELECT srs_study_touch(2, f.profile_uid, f.entity_id) FROM main.srs_field_edits f
        WHERE f.id = NEW.event_id AND f.entity_kind = 'note'; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_stamp_upd AFTER UPDATE ON main.srs_event_local
  WHEN NEW.server_time IS NOT OLD.server_time OR NEW.event_id IS NOT OLD.event_id
  BEGIN SELECT srs_study_touch(2, f.profile_uid, f.entity_id) FROM main.srs_field_edits f
        WHERE f.id IN (NEW.event_id, OLD.event_id) AND f.entity_kind = 'note'; END;
CREATE TEMP TRIGGER IF NOT EXISTS srs_browse_stamp_del AFTER DELETE ON main.srs_event_local WHEN OLD.server_time IS NOT NULL
  BEGIN SELECT srs_study_touch(2, f.profile_uid, f.entity_id) FROM main.srs_field_edits f
        WHERE f.id = OLD.event_id AND f.entity_kind = 'note'; END;
";

impl StudyHub {
    /// 在写连接上装触发器（[crate::store::SrsCore::open] 建表 / 升级之后调）。
    pub(crate) fn install(hub: &Arc<StudyHub>, c: &Connection) -> Result<(), String> {
        let h = Arc::clone(hub);
        c.create_scalar_function(
            "srs_study_touch",
            3,
            FunctionFlags::SQLITE_UTF8,
            move |ctx| {
                let kind = ctx.get::<i64>(0)?;
                // ID 列存编码后的值（store/ids.rs）：这里要文本。
                let profile = crate::store::ids::text(ctx.get_raw(1)).unwrap_or_default();
                let id = crate::store::ids::text(ctx.get_raw(2)).unwrap_or_default();
                h.stats.touch();
                let mut t = lock(&h.touched);
                // 卡两边都要；日志只有复习队列要；笔记只有浏览要。
                if kind != TOUCH_NOTE {
                    t.study
                        .pending
                        .entry(profile.clone())
                        .or_default()
                        .add(kind, id.clone());
                }
                if kind != TOUCH_LOG {
                    t.browse.pending.entry(profile).or_default().add(kind, id);
                }
                Ok(0i64)
            },
        )
        .map_err(sql)?;
        c.execute_batch(TRIGGERS).map_err(sql)
    }

    /// 只给复习队列记一个待重读的 id（[kind] = 卡 / 日志 / [TOUCH_ALL]），记在 [key]（会话的键）名下、未提交一侧。
    /// 新代（`store/gen4/cmd/study.rs`）写连接上的临时触发器经它记账：新代的卡缓存行与日志索引不是协议 3 的表，
    /// 触发器另写，待重读清单与事务边界（[StudyHub::settle]）是同一份。
    pub(crate) fn touch_study(&self, kind: i64, key: String, id: String) {
        lock(&self.touched)
            .study
            .pending
            .entry(key)
            .or_default()
            .add(kind, id);
    }

    /// 给统计原料记一张待重读的卡 / 一条笔记（[note] = 笔记），未提交一侧；口径同 [StudyHub::touch_study]。
    pub(crate) fn touch_stats(&self, note: bool, key: String, id: String) {
        lock(&self.touched)
            .stats
            .pending
            .entry(key)
            .or_default()
            .add(if note { TOUCH_NOTE } else { TOUCH_CARD }, id);
    }

    /// 给统计原料记一行有增删改的统计行（发生时刻 [at]）。
    pub(crate) fn touch_stats_row(&self, key: String, at: i64) {
        lock(&self.touched)
            .stats
            .pending
            .entry(key)
            .or_default()
            .add_stats_at(at);
    }

    /// 解不出触发器那一行的 ID：统计原料下次整份重读。
    pub(crate) fn touch_stats_all(&self, key: String) {
        lock(&self.touched)
            .stats
            .pending
            .entry(key)
            .or_default()
            .overflow();
    }

    /// 取走 [key] 给统计原料记下的待重读，并上未提交的（只读不清，口径同 [StudyHub::with_feed]）。必须在这次读事务的
    /// 第一条读之前、拿着原料缓存的锁调。
    pub(crate) fn take_stats(&self, key: &str) -> Dirty {
        lock(&self.touched).stats.take(key, true)
    }

    /// 测试：统计原料此刻有没有记下待重读（两侧都算）。
    #[cfg(test)]
    pub(crate) fn stats_touched(&self) -> bool {
        let t = lock(&self.touched);
        !(t.stats.pending.is_empty() && t.stats.committed.is_empty())
    }

    /// 一行「整份都可能变了」的表（新代的别名表）的插入（[delta] = 1）/ 删除（-1），[row] = 这一行的值。同一个事务里删了
    /// 又插回同一行（整表重算把没变的行原样写回）互相抵消；事务结束（[StudyHub::settle]）时还有净变化的会话键记成攒满、
    /// 下次整份重建；排队时并上未提交的一侧（有净变化就整份重建，只读不清）。被回滚的事务也按净变化算（多重建一次，
    /// 不会漏）。
    pub(crate) fn touch_study_net(&self, key: String, row: String, delta: i64) {
        *lock(&self.touched)
            .study_net
            .entry(key)
            .or_default()
            .entry(row)
            .or_default() += delta;
    }

    /// 写连接回到 autocommit（事务已提交或回滚完）：未提交的 id 挪进已提交。写锁守卫释放时调（还持着写锁）。
    pub(crate) fn settle(&self) {
        let mut t = lock(&self.touched);
        for (key, rows) in std::mem::take(&mut t.study_net) {
            if rows.values().any(|n| *n != 0) {
                t.study
                    .committed
                    .entry(key)
                    .or_default()
                    .add(TOUCH_ALL, String::new());
            }
        }
        t.study.settle();
        t.browse.settle();
        t.stats.settle();
        drop(t);
        self.decks.settle();
        self.stats.settle();
    }

    /// 浏览会话（store/browse.rs）取走 [profile] 待重读的卡 / 笔记 id，并上未提交的（只读不清）：口径同
    /// [StudyHub::with_session]——COMMIT 对读连接可见早于 [settle]，只取已提交的会在这个窗口里漏读一次。
    /// [_uncommitted] 留给调用方表态，两种连接现在同一口径。
    #[cfg(test)]
    pub(crate) fn take_browse(&self, profile: &str, _uncommitted: bool) -> Dirty {
        lock(&self.touched).browse.take(profile, true)
    }

    /// 测试：持着会话表的锁 panic（建 / 重读到一半）。
    #[cfg(test)]
    pub(crate) fn panic_holding_sessions(&self) {
        let _sessions = self.sessions.lock().unwrap();
        panic!("test: injected panic while holding the study sessions");
    }

    /// 测试：取走 [profile] 复习队列待重读的卡 / 日志 id（含未提交的），对拍两条投影路径触发的待重读用。
    #[cfg(test)]
    pub(crate) fn take_study(&self, profile: &str) -> Dirty {
        lock(&self.touched).study.take(profile, true)
    }

    /// 在 [profile] 的会话上跑 [f]（协议 3：数据来自 `srs_cards_cache` / `srs_review_logs`，[P3Feed]）。口径见
    /// [StudyHub::with_feed]；[_uncommitted] = [c] 是写连接上还没结束的事务，两种连接现在同一口径，参数留给调用方表态。
    pub(crate) fn with_session<T>(
        &self,
        c: &Connection,
        profile: &str,
        day: Day,
        today: i64,
        _uncommitted: bool,
        f: impl FnOnce(&mut Session) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut feed = P3Feed {
            tb: P3Tables { c, profile },
        };
        self.with_feed(&mut feed, profile, day, today, None, |s, _| f(s))
    }

    /// 在键为 [key] 的会话上跑 [f]：先取走已提交的待重读 id、并上未提交的（只读不清，见文件头「事务边界」），会话
    /// 不存在 / 日界不同 / 攒满了 / 印记（[stamp]）与会话记的不同就整份重建，否则只重读那几行。数据从 [feed] 读
    /// （协议 3 [P3Feed]，新代 `store/gen4/cmd/study.rs`）；[feed] 的连接是这次排队的连接（读快照，或写连接上的事务），
    /// 必须在这条连接这次读事务的第一条读之前调（先取 id 再开快照：SQLite 的 `BEGIN` 是延迟的，第一条读才定快照）。
    /// [stamp]：没有写连接触发器可依的读者（新代 Secondary）给的「库变没变」印记，None = 只按待重读清单判。重建 / 重读
    /// 出错时丢掉会话，下次整份重建。
    pub(crate) fn with_feed<T>(
        &self,
        feed: &mut dyn Feed,
        key: &str,
        day: Day,
        today: i64,
        stamp: Option<&str>,
        f: impl FnOnce(&mut Session, &mut dyn Feed) -> Result<T, String>,
    ) -> Result<T, String> {
        // 建 / 重读到一半 panic（锁被毒化）时会话停在半截、取走的待重读 id 也没用上：整表丢掉、下次整份重建（同重建 /
        // 重读出错时丢会话，BUG-4297）。
        let mut sessions = self.sessions.lock().unwrap_or_else(|poisoned| {
            let mut s = poisoned.into_inner();
            s.clear();
            self.sessions.clear_poison();
            s
        });
        let dirty = {
            let mut t = lock(&self.touched);
            let mut d = t.study.take(key, true);
            if net_moved(&t.study_net, key) {
                d.add(TOUCH_ALL, String::new());
            }
            d
        };
        let fresh = match sessions.get(key) {
            Some(s) => {
                s.day != day || s.today != today || dirty.overflow || s.stamp.as_deref() != stamp
            }
            None => true,
        };
        let ready = if fresh {
            #[cfg(test)]
            self.builds
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            sessions.remove(key);
            Session::build(feed, day, today, stamp).map(|s| {
                sessions.insert(key.to_owned(), s);
            })
        } else {
            let s = sessions.get_mut(key).expect("checked above");
            feed.normalize(dirty)
                .and_then(|dirty| s.reread(feed, &dirty))
        };
        if let Err(e) = ready {
            sessions.remove(key);
            return Err(e);
        }
        f(sessions.get_mut(key).expect("ready above"), feed)
    }
}

/// 常驻会话从哪读（[StudyHub::with_feed]）：卡行经 [Feed::tables]（`srs_cards_cache` 或新代缓存层的 `cards`，列相同，
/// 见 [row_columns]），日志的计数上下文由各自的实现拼（协议 3 一条 SQL；新代从日志索引与操作体拼，`store/gen4/cmd/study.rs`）。
/// 会话的增删改规则只有本文件这一份。
pub(crate) trait Feed {
    fn tables(&self) -> &dyn Tables;
    /// 整份扫最近 30 天的日志。
    fn scan_logs(&mut self, day: Day, today: i64) -> Result<LogState, String>;
    /// 按 [dirty]（已经 [Feed::normalize] 过）重读日志的贡献：先减旧的、再按库里现在的加回。
    fn reread_logs(
        &mut self,
        logs: &mut LogState,
        dirty: &Dirty,
        day: Day,
        today: i64,
    ) -> Result<(), String>;
    /// 触发器记下的 id 换成会话里的口径（新代：归到规范 ID）。默认原样。
    fn normalize(&mut self, dirty: Dirty) -> Result<Dirty, String> {
        Ok(dirty)
    }
}

/// 协议 3 的数据来源（按 profile 分区的 `srs_cards_cache` / `srs_review_logs`）。
pub(crate) struct P3Feed<'a> {
    pub(crate) tb: P3Tables<'a>,
}

impl Feed for P3Feed<'_> {
    fn tables(&self) -> &dyn Tables {
        &self.tb
    }

    fn scan_logs(&mut self, day: Day, today: i64) -> Result<LogState, String> {
        LogState::scan(self.tb.c, self.tb.profile, day, today)
    }

    fn reread_logs(
        &mut self,
        logs: &mut LogState,
        dirty: &Dirty,
        day: Day,
        today: i64,
    ) -> Result<(), String> {
        if dirty.logs.is_empty() {
            return Ok(());
        }
        logs.reread(self.tb.c, self.tb.profile, day, today, &dirty.logs)
    }
}

// ------------------------------------------------------------------ 日志

/// 一条日志对计数上下文的贡献。
#[derive(Clone, Debug)]
struct Fold {
    slot: Option<usize>,
    card: String,
    at: i64,
    today: bool,
    reviewed: bool,
    introduced: bool,
    /// 作答用时（`duration_ms`，负数按 0；调用方已按计入口径 `history::counted_answer_ms` 封过顶）。
    duration_ms: i64,
}

/// 计数上下文里来自日志的部分：最近 30 天每天的复习数、今天已学的新卡 / 已复习的卡 / 全部作答。按日志 id 记
/// 每条的贡献，重读时可以减掉旧的再加新的。
#[derive(Default, Clone, Debug)]
pub(crate) struct LogState {
    last30: Vec<i64>,
    introduced: HashMap<String, u32>,
    /// 今天复习过的卡 → 今天对它的复习作答（`review_type = 'review'` 的日志）条数。
    reviewed: HashMap<String, u32>,
    /// 今天复习过的卡 → 这些复习作答的用时之和（毫秒）。与 [Self::reviewed] 同一批日志、同增同减。
    reviewed_ms: HashMap<String, i64>,
    /// 今天的作答：日志 id → (卡, 时刻)。
    answers: HashMap<String, (String, i64)>,
    /// [Self::answers] 按卡的索引：卡 → 今天对它的作答的日志 id。与 [Self::answers] 同增同删（[Self::apply] /
    /// [Self::unapply]）：增量重读（`store/gen4/cmd/study.rs` `reread_logs`）按碰到的卡找今天的作答，不扫整张作答表
    /// （HBK-AUDIT-010：以前每答一张整表扫三遍，今天答 N 次累计 O(N²)）。
    answers_by_card: HashMap<String, HashSet<String>>,
    folded: HashMap<String, Fold>,
}

#[cfg(test)]
thread_local! {
    /// 测试：本线程上整表遍历「今天的作答」（[LogState::answers]）访问过的条目数。普通出卡不该整表遍历（HBK-AUDIT-010）。
    static ANSWER_VISITS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// 测试：本线程到现在为止整表遍历「今天的作答」访问过的条目数（[LogState::answers]）。
#[cfg(test)]
pub(crate) fn answer_visits() -> usize {
    ANSWER_VISITS.with(std::cell::Cell::get)
}

/// 最近 30 天的复习日志（参数：profile, 30 天前的日界, 今天的日界）。
pub(crate) const LOGS_SQL: &str = "SELECT srs_idt(card_id) AS card_id, occurred_at, review_type, \
     CASE WHEN review_type = 'learn' AND occurred_at >= ?3 THEN json END, srs_idt(id) AS id, duration_ms, \
     origin FROM srs_review_logs WHERE profile_uid = srs_id(?1) AND kind = 'review' AND occurred_at >= ?2";

/// 按 id 重读几条日志（参数同 [LOGS_SQL]，其后是 id）：走主键，profile / 种类 / 时刻只当过滤（`+`），不让 SQLite 改走
/// 区间索引把 30 天日志扫一遍。
pub(crate) fn logs_by_id_sql(n: usize) -> String {
    format!(
        "SELECT srs_idt(card_id) AS card_id, occurred_at, review_type, CASE WHEN review_type = 'learn' AND occurred_at >= ?3 THEN json END, srs_idt(id) AS id, duration_ms, origin          FROM srs_review_logs WHERE id IN ({}) AND +profile_uid = srs_id(?1) AND +kind = 'review' AND +occurred_at >= ?2",
        marks(n)
    )
}

fn day_start(day: &Day, d: i64) -> i64 {
    d * DAY_MS + day.rollover_hour * 3_600_000 - day.utc_offset_min * 60_000
}

impl LogState {
    pub(crate) fn last30(&self) -> &[i64] {
        &self.last30
    }

    pub(crate) fn introduced(&self, card: &str) -> bool {
        self.introduced.contains_key(card)
    }

    pub(crate) fn reviewed(&self, card: &str) -> bool {
        self.reviewed.contains_key(card)
    }

    /// 今天复习过的卡（去重）。
    pub(crate) fn reviewed_cards(&self) -> impl Iterator<Item = &String> {
        self.reviewed.keys()
    }

    /// 今天对 [card] 的复习作答条数（没复习过 = 0）。
    pub(crate) fn review_answers(&self, card: &str) -> i64 {
        self.reviewed.get(card).map_or(0, |n| i64::from(*n))
    }

    /// 今天对 [card] 的复习作答用时之和（毫秒；没复习过 = 0）。
    pub(crate) fn review_ms(&self, card: &str) -> i64 {
        self.reviewed_ms.get(card).copied().unwrap_or(0)
    }

    /// 今天新学过的卡（去重）。
    pub(crate) fn introduced_cards(&self) -> impl Iterator<Item = &String> {
        self.introduced.keys()
    }

    /// 今天的全部作答 (卡, 时刻)。整表遍历：只给确实要整份的读（自定义学习「会话里答过」、RWKV 间隔守卫）；按卡找用
    /// [Self::answers_on]，按日志找用 [Self::answer_card]。
    pub(crate) fn answers(&self) -> impl Iterator<Item = (&String, i64)> {
        #[cfg(test)]
        ANSWER_VISITS.with(|v| v.set(v.get() + self.answers.len()));
        self.answers.values().map(|(c, at)| (c, *at))
    }

    /// 今天对 [card] 的作答的日志 id（按卡的索引，不扫整张作答表）。
    pub(crate) fn answers_on(&self, card: &str) -> impl Iterator<Item = &String> {
        self.answers_by_card.get(card).into_iter().flatten()
    }

    /// 今天的作答 [id] 记在哪张卡上（不是今天的作答 = None）。
    pub(crate) fn answer_card(&self, id: &str) -> Option<&String> {
        self.answers.get(id).map(|(c, _)| c)
    }

    /// 整份扫一遍最近 30 天的日志（`idx_srs_review_logs_profile_kind_time` 区间）。
    pub(crate) fn scan(
        c: &Connection,
        profile: &str,
        day: Day,
        today: i64,
    ) -> Result<LogState, String> {
        let mut s = LogState::empty();
        let (from, today_start) = LogState::window(day, today);
        let mut stmt = c.prepare_cached(LOGS_SQL).map_err(sql)?;
        let mut q = stmt
            .query(rusqlite::params![profile, from, today_start])
            .map_err(sql)?;
        while let Some(r) = q.next().map_err(sql)? {
            s.fold_row(r, day, today, today_start)?;
        }
        Ok(s)
    }

    /// [LOGS_SQL] 的一行记进来；[today_start] = [LogState::window] 的第二项（调用方算一次，不逐行重算）。
    fn fold_row(
        &mut self,
        r: &rusqlite::Row<'_>,
        day: Day,
        today: i64,
        today_start: i64,
    ) -> Result<(), String> {
        let at: i64 = r.get(1).map_err(sql)?;
        let card: String = r.get(0).map_err(sql)?;
        let id: String = r.get(4).map_err(sql)?;
        // 「按分钟」的每日上限按计入口径算（日志存真实用时，Fushi 记的单次封顶 60 秒，`history::counted_answer_ms`）。
        let origin: Option<String> = r.get(6).map_err(sql)?;
        let duration_ms: Option<i64> = r.get::<_, Option<i64>>(5).map_err(sql)?.map(|d| {
            crate::history::counted_answer_ms(crate::history::Origin::of_wire(origin.as_deref()), d)
        });
        let today_log = at >= today_start;
        let (review_type, learn_json) = if today_log {
            (
                r.get::<_, String>(2).map_err(sql)?,
                r.get::<_, Option<String>>(3).map_err(sql)?,
            )
        } else {
            (String::new(), None)
        };
        self.fold(
            id,
            card,
            at,
            &review_type,
            learn_json.as_deref(),
            duration_ms,
            day,
            today,
            today_start,
        );
        Ok(())
    }

    /// 一个空的计数上下文（最近 30 天全是 0）：调用方再逐条 [LogState::fold]。
    pub(crate) fn empty() -> LogState {
        LogState {
            last30: vec![0; 30],
            ..LogState::default()
        }
    }

    /// 最近 30 天的窗口：(30 天前的日界, 今天的日界)。[LOGS_SQL] 的第 2、3 个参数。
    pub(crate) fn window(day: Day, today: i64) -> (i64, i64) {
        (day_start(&day, today - 29), day_start(&day, today))
    }

    /// 同一批日志按另一个日界（[day] / [today]）重新折算：每条的归属日按发生时刻重算，今天的作答只会变少——窗口往后
    /// 挪，要的日志都在 [Self::folded] 里、「复习 / 引入」在它们落进会话的今天时已经判过。[from] / [from_today] = 这份
    /// 上下文自己的日界；新窗口早于它就判不出（日志与分类都没读过），报错。
    fn ahead(&self, from: Day, from_today: i64, day: Day, today: i64) -> Result<LogState, String> {
        let (was_from, was_start) = LogState::window(from, from_today);
        let (new_from, today_start) = LogState::window(day, today);
        if new_from < was_from || today_start < was_start {
            return Err("study: the projected day is before the session's day".into());
        }
        let mut out = LogState::empty();
        for (id, f) in &self.folded {
            if f.at < new_from {
                continue;
            }
            let slot = day.index(f.at) - (today - 29);
            let today_log = f.at >= today_start;
            out.apply(
                id.clone(),
                Fold {
                    slot: (0..30).contains(&slot).then_some(slot as usize),
                    today: today_log,
                    reviewed: today_log && f.reviewed,
                    introduced: today_log && f.introduced,
                    ..f.clone()
                },
            );
        }
        Ok(out)
    }

    /// 记一条 `kind = 'review'` 的日志（[LOGS_SQL] 的一行，列一一对应）：[review_type] / [learn_json] 只在今天的日志上
    /// 读（[learn_json] = 今天的学习步日志的行 JSON，看 `res.reps` 是不是 1；别的日志给 None）。新代读命令
    /// （`store/gen4/cmd/study.rs`）从操作里拼出同样的几列再调这里，计数规则只有这一份。[today_start] =
    /// [LogState::window] 的第二项（调用方对一整批日志算一次）。
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn fold(
        &mut self,
        id: String,
        card: String,
        at: i64,
        review_type: &str,
        learn_json: Option<&str>,
        duration_ms: Option<i64>,
        day: Day,
        today: i64,
        today_start: i64,
    ) {
        let d = day.index(at);
        let slot = d - (today - 29);
        let slot = (0..30).contains(&slot).then_some(slot as usize);
        let duration_ms = duration_ms.unwrap_or(0).max(0);
        let today_log = at >= today_start;
        let (mut reviewed, mut introduced) = (false, false);
        if today_log {
            reviewed = review_type == "review";
            if let Some(j) = learn_json {
                let v: Value = serde_json::from_str(j).unwrap_or(Value::Null);
                introduced = v["res"]["reps"].as_f64() == Some(1.0);
            }
        }
        self.apply(
            id,
            Fold {
                slot,
                card,
                at,
                today: today_log,
                reviewed,
                introduced,
                duration_ms,
            },
        );
    }

    fn apply(&mut self, id: String, f: Fold) {
        if let Some(s) = f.slot {
            self.last30[s] += 1;
        }
        if f.today {
            if f.reviewed {
                *self.reviewed.entry(f.card.clone()).or_default() += 1;
                *self.reviewed_ms.entry(f.card.clone()).or_default() += f.duration_ms;
            }
            if f.introduced {
                *self.introduced.entry(f.card.clone()).or_default() += 1;
            }
            if let Some((old, _)) = self.answers.insert(id.clone(), (f.card.clone(), f.at)) {
                self.unindex_answer(&old, &id);
            }
            self.answers_by_card
                .entry(f.card.clone())
                .or_default()
                .insert(id.clone());
        }
        self.folded.insert(id, f);
    }

    /// 去掉日志 [id] 的贡献（没记过 = 什么都不做）：重读前先减旧的，新代的重读（`store/gen4/cmd/study.rs`）用。
    pub(crate) fn forget(&mut self, id: &str) {
        self.unapply(id);
    }

    fn unapply(&mut self, id: &str) {
        let Some(f) = self.folded.remove(id) else {
            return;
        };
        let dec = |m: &mut HashMap<String, u32>, k: &str| {
            if let Some(n) = m.get_mut(k) {
                *n -= 1;
                if *n == 0 {
                    m.remove(k);
                }
            }
        };
        if let Some(s) = f.slot {
            self.last30[s] -= 1;
        }
        if f.today {
            if f.reviewed {
                dec(&mut self.reviewed, &f.card);
                // 与 `reviewed` 同进同出：那张卡今天的复习作答减到 0 时一并删掉。
                if self.reviewed.contains_key(&f.card) {
                    if let Some(ms) = self.reviewed_ms.get_mut(&f.card) {
                        *ms -= f.duration_ms;
                    }
                } else {
                    self.reviewed_ms.remove(&f.card);
                }
            }
            if f.introduced {
                dec(&mut self.introduced, &f.card);
            }
            if let Some((card, _)) = self.answers.remove(id) {
                self.unindex_answer(&card, id);
            }
        }
    }

    /// [Self::answers_by_card] 里去掉 [card] 上的作答 [id]（那张卡没有作答了就整条删掉）。
    fn unindex_answer(&mut self, card: &str, id: &str) {
        if let Some(ids) = self.answers_by_card.get_mut(card) {
            ids.remove(id);
            if ids.is_empty() {
                self.answers_by_card.remove(card);
            }
        }
    }

    /// 按 id 重读几条日志：先减掉旧贡献，再按库里的行（不在了 / 不在窗口里 = 没有贡献）加回。
    fn reread(
        &mut self,
        c: &Connection,
        profile: &str,
        day: Day,
        today: i64,
        ids: &HashSet<String>,
    ) -> Result<(), String> {
        let (from, today_start) = LogState::window(day, today);
        let all: Vec<&String> = ids.iter().collect();
        for chunk in all.chunks(CHUNK) {
            for id in chunk {
                self.unapply(id);
            }
            let text = logs_by_id_sql(chunk.len());
            let mut stmt = c.prepare_cached(&text).map_err(sql)?;
            let mut args: Vec<Sql> = vec![
                Sql::Text(profile.to_owned()),
                Sql::Integer(from),
                Sql::Integer(today_start),
            ];
            args.extend(chunk.iter().map(|s| Sql::Text((*s).clone())));
            let mut q = stmt.query(params_from_iter(args)).map_err(sql)?;
            while let Some(r) = q.next().map_err(sql)? {
                self.fold_row(r, day, today, today_start)?;
            }
        }
        Ok(())
    }
}

fn marks(n: usize) -> String {
    // ID 列表（store/ids.rs）：srs_id 对非 UUID 的值原样返回。
    vec!["srs_id(?)"; n].join(", ")
}

// ------------------------------------------------------------------ 卡

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Queue {
    /// learning / relearning。
    Learning,
    Review,
    /// 新卡（`queue = 'new'`，出新卡的 SQL 也只认它）：计数里算「新卡可用」。
    New,
    /// 其余不认识的值：计数里也算「新卡可用」，但不会被当新卡取出。
    Other,
}

/// 一张卡排队要用的列（`srs_cards_cache` 的一行）。
#[derive(Clone, Copy, PartialEq, Debug)]
struct Row {
    deck: u32,
    hidden: bool,
    suspended: bool,
    fushi: bool,
    buried: Option<i64>,
    queue: Queue,
    due_day: Option<i64>,
    due_at: Option<i64>,
    last: Option<i64>,
    stab: Option<f64>,
    /// `scheduled_days`（复习顺序「间隔从短到长」的键）。
    ivl: i32,
    /// `note_created_at`（新卡「等待时长」一路的键，[Session::first_waiting]）。
    created: i64,
    /// `difficulty`（复习顺序「难度从高到低」的键）。
    difficulty: Option<f32>,
}

impl Row {
    /// 「可出」（study.rs `LIVE`）：可见、未暂停、归 Fushi 排程、没埋或埋到今天为止。
    fn live(&self, today: i64) -> bool {
        !self.hidden && !self.suspended && self.fushi && self.buried.is_none_or(|b| b <= today)
    }

    /// 这张卡在 [today] 算进哪一类。会话的增量（[Session::place]）与按另一天计数（[Session::ahead]）同一份规则。
    fn part(&self, today: i64) -> Part {
        if !self.live(today) {
            return Part::None;
        }
        match self.queue {
            Queue::Learning => Part::Learning(self.due_at.unwrap_or(0)),
            Queue::Review if self.due_day.unwrap_or(0) <= today => Part::Due,
            Queue::Review => Part::None,
            Queue::New | Queue::Other => Part::New,
        }
    }
}

#[cfg(test)]
pub(crate) const ROW_COLUMNS: &str = "SELECT srs_idt(id) AS id, srs_idt(deck_id) AS deck_id, hidden, suspended, scheduler = 'fushi', buried_until_day, queue, due_day, due_at, \
     last_reviewed_at, stability, scheduled_days, note_created_at, difficulty FROM srs_cards_cache";

/// 会话读卡行的列（[tb] 的表名与 ID 列写法）；协议 3 就是 [ROW_COLUMNS]。
fn row_columns(tb: &dyn Tables) -> String {
    format!(
        "SELECT {} AS id, {} AS deck_id, hidden, suspended, scheduler = 'fushi', buried_until_day, queue, due_day, due_at, \
         last_reviewed_at, stability, scheduled_days, note_created_at, difficulty FROM {}",
        tb.id_sel("id"),
        tb.id_sel("deck_id"),
        tb.cards_via(CardIx::Rows)
    )
}

/// 一张卡在某一天算进哪一类（[Row::part]）。
enum Part {
    /// 不可出，或复习卡那天还没到期。
    None,
    /// 可出的学习 / 重学卡：COALESCE(due_at, 0)。
    Learning(i64),
    /// 到期复习候选。
    Due,
    /// 新卡可用。
    New,
}

/// 一份会话按另一个（不早于它的）日界算出的计数原料（[Session::ahead]）。只够算计数，不出卡。
pub(crate) struct DayAhead {
    pub(crate) now: i64,
    pub(crate) logs: LogState,
    /// 只有带 hidden = 0 的卡的牌组（同 [Session::tallies]）。
    pub(crate) raw: HashMap<String, DeckRaw>,
}

/// 一个牌组自己（不含子牌组）的计数原料。
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub(crate) struct DeckRaw {
    pub total: i64,
    pub new_avail: i64,
    pub learn: i64,
    pub due: i64,
}

#[derive(Default)]
struct DeckQueue {
    /// hidden = 0 的卡数。
    total: i64,
    new_avail: i64,
    /// 可出的学习 / 重学卡：(COALESCE(due_at, 0), 卡)。
    learning: BTreeSet<(i64, Arc<str>)>,
    /// 可出的新卡：(笔记创建时刻, 卡)。只在 [Session::ensure_waiting] 建过之后有内容。
    waiting: BTreeSet<(i64, Arc<str>)>,
    due: DueIndex,
    /// 到期复习候选按 R 以外的复习顺序排好的索引（只给 [Session] 里建过的顺序）：(键, 卡)。
    ordered: HashMap<ReviewOrder, BTreeSet<(OrdKey, u32)>>,
}

/// 一个 profile 的常驻队列状态（见文件头）。
pub(crate) struct Session {
    day: Day,
    today: i64,
    /// 建会话时的印记（[StudyHub::with_feed] 的 `stamp`）。
    stamp: Option<String>,
    ids: Vec<Arc<str>>,
    index: HashMap<Arc<str>, u32>,
    rows: Vec<Option<Row>>,
    deck_names: Vec<Arc<str>>,
    deck_index: HashMap<Arc<str>, u32>,
    decks: Vec<DeckQueue>,
    logs: LogState,
    /// 已建过顺序索引（`DeckQueue::ordered`）的复习顺序。
    orders: Vec<ReviewOrder>,
    /// 建过「等待时长」索引（`DeckQueue::waiting`）。
    waiting: bool,
}

/// 一张到期复习候选：(卡, 上次作答, 稳定度)。
pub(crate) type DueCand = (String, Option<i64>, Option<f64>);

impl Session {
    pub(crate) fn logs(&self) -> &LogState {
        &self.logs
    }

    fn card(&mut self, id: &str) -> u32 {
        if let Some(i) = self.index.get(id) {
            return *i;
        }
        let a: Arc<str> = Arc::from(id);
        let i = self.ids.len() as u32;
        self.ids.push(Arc::clone(&a));
        self.rows.push(None);
        self.index.insert(a, i);
        i
    }

    fn deck(&mut self, id: &str) -> u32 {
        if let Some(i) = self.deck_index.get(id) {
            return *i;
        }
        let a: Arc<str> = Arc::from(id);
        let i = self.deck_names.len() as u32;
        self.deck_names.push(Arc::clone(&a));
        self.decks.push(DeckQueue::default());
        self.deck_index.insert(a, i);
        i
    }

    fn read_row(&mut self, tb: &dyn Tables, r: &rusqlite::Row<'_>) -> Result<(u32, Row), String> {
        let id: String = tb.id_get(r, 0).map_err(sql)?;
        let deck_id: String = tb.id_get(r, 1).map_err(sql)?;
        let queue: String = r.get(6).map_err(sql)?;
        let card = self.card(&id);
        let deck = self.deck(&deck_id);
        Ok((
            card,
            Row {
                deck,
                hidden: r.get(2).map_err(sql)?,
                suspended: r.get(3).map_err(sql)?,
                fushi: r.get(4).map_err(sql)?,
                buried: r.get(5).map_err(sql)?,
                queue: match queue.as_str() {
                    "learning" | "relearning" => Queue::Learning,
                    "review" => Queue::Review,
                    "new" => Queue::New,
                    _ => Queue::Other,
                },
                due_day: r.get(7).map_err(sql)?,
                due_at: r.get(8).map_err(sql)?,
                last: r.get(9).map_err(sql)?,
                stab: r.get(10).map_err(sql)?,
                ivl: r.get(11).map_err(sql)?,
                created: r.get(12).map_err(sql)?,
                difficulty: r.get::<_, Option<f64>>(13).map_err(sql)?.map(|d| d as f32),
            },
        ))
    }

    /// 整份建（一个 profile / 集合的全部缓存行 + 最近 30 天日志）。
    fn build(
        feed: &mut dyn Feed,
        day: Day,
        today: i64,
        stamp: Option<&str>,
    ) -> Result<Session, String> {
        let logs = feed.scan_logs(day, today)?;
        let tb = feed.tables();
        let mut s = Session {
            day,
            today,
            stamp: stamp.map(str::to_owned),
            ids: Vec::new(),
            index: HashMap::new(),
            rows: Vec::new(),
            deck_names: Vec::new(),
            deck_index: HashMap::new(),
            decks: Vec::new(),
            logs,
            orders: Vec::new(),
            waiting: false,
        };
        // 协议 3 是 `+profile_uid`（[Tables::scope_by_id]）：整表顺扫比按 profile 前缀索引逐行回表快（一个 profile
        // 通常就是全表）；新代是主键 `(col, id)` 的前缀扫。
        let mut stmt = tb
            .conn()
            .prepare_cached(&format!("{} WHERE {}", row_columns(tb), tb.scope_by_id()))
            .map_err(sql)?;
        let mut q = stmt.query([tb.scope_arg()]).map_err(sql)?;
        let mut due: Vec<Vec<(u32, Option<i64>, Option<f64>)>> = Vec::new();
        while let Some(r) = q.next().map_err(sql)? {
            let (card, row) = s.read_row(tb, r)?;
            s.rows[card as usize] = Some(row);
            if s.place(card, &row, 1) {
                let d = row.deck as usize;
                if due.len() <= d {
                    due.resize_with(d + 1, Vec::new);
                }
                due[d].push((card, row.last, row.stab));
            }
        }
        for (d, entries) in due.into_iter().enumerate() {
            s.decks[d].due = DueIndex::build(entries, &s.ids);
        }
        Ok(s)
    }

    /// 加（[sign] = 1）/ 减（-1）一张卡对所在牌组的贡献；到期复习候选不在这里动，返回它是不是候选。
    fn place(&mut self, card: u32, row: &Row, sign: i64) -> bool {
        let (today, waiting) = (self.today, self.waiting);
        let id = Arc::clone(&self.ids[card as usize]);
        let dq = &mut self.decks[row.deck as usize];
        if !row.hidden {
            dq.total += sign;
        }
        match row.part(today) {
            Part::None => false,
            Part::Learning(due) => {
                let k = (due, id);
                if sign > 0 {
                    dq.learning.insert(k);
                } else {
                    dq.learning.remove(&k);
                }
                false
            }
            Part::Due => true,
            Part::New => {
                dq.new_avail += sign;
                if waiting && row.queue == Queue::New {
                    let k = (row.created, id);
                    if sign > 0 {
                        dq.waiting.insert(k);
                    } else {
                        dq.waiting.remove(&k);
                    }
                }
                false
            }
        }
    }

    /// 同一份卡行与日志按另一个日界重新计数（[DayAhead]）：桌面小组件要的「明天开始时」的到期数。会话自己不变。
    /// [today] 不得早于会话的今天（[LogState::ahead]）。
    pub(crate) fn ahead(&self, day: Day, today: i64, now: i64) -> Result<DayAhead, String> {
        let limit = now + LEARN_AHEAD_MS;
        let mut raw = vec![DeckRaw::default(); self.deck_names.len()];
        for row in self.rows.iter().flatten() {
            let d = &mut raw[row.deck as usize];
            if !row.hidden {
                d.total += 1;
            }
            match row.part(today) {
                Part::Learning(due) if due <= limit => d.learn += 1,
                Part::Due => d.due += 1,
                Part::New => d.new_avail += 1,
                Part::Learning(_) | Part::None => {}
            }
        }
        Ok(DayAhead {
            now,
            logs: self.logs.ahead(self.day, self.today, day, today)?,
            raw: raw
                .into_iter()
                .zip(&self.deck_names)
                .filter(|(r, _)| r.total > 0)
                .map(|(r, name)| (name.to_string(), r))
                .collect(),
        })
    }

    /// 按 id 重读写过的卡与日志（见文件头）。
    fn reread(&mut self, feed: &mut dyn Feed, dirty: &Dirty) -> Result<(), String> {
        feed.reread_logs(&mut self.logs, dirty, self.day, self.today)?;
        let tb = feed.tables();
        let all: Vec<&String> = dirty.cards.iter().collect();
        for chunk in all.chunks(CHUNK) {
            let mut fetched: HashMap<u32, Row> = HashMap::new();
            {
                let text = format!(
                    "{} WHERE id IN ({}) AND {}",
                    row_columns(tb),
                    vec![tb.mark(); chunk.len()].join(", "),
                    tb.scope_by_id()
                );
                let mut stmt = tb.conn().prepare_cached(&text).map_err(sql)?;
                let mut args: Vec<Sql> = chunk.iter().map(|s| tb.id_arg(s)).collect();
                args.push(tb.scope_arg());
                let mut q = stmt.query(params_from_iter(args)).map_err(sql)?;
                while let Some(r) = q.next().map_err(sql)? {
                    let (card, row) = self.read_row(tb, r)?;
                    fetched.insert(card, row);
                }
            }
            for id in chunk {
                let card = self.card(id);
                let new = fetched.remove(&card);
                let old = self.rows[card as usize];
                if old == new {
                    continue;
                }
                if let Some(o) = old {
                    if self.place(card, &o, -1) {
                        self.index_due(card, &o, false);
                    }
                }
                if let Some(n) = new {
                    if self.place(card, &n, 1) {
                        self.index_due(card, &n, true);
                    }
                }
                self.rows[card as usize] = new;
            }
        }
        Ok(())
    }

    /// 把一张到期复习候选加进（[add]）/ 移出所在牌组的 R 索引与全部已建的顺序索引。
    fn index_due(&mut self, card: u32, row: &Row, add: bool) {
        let today = self.today;
        let id = &self.ids[card as usize];
        let dq = &mut self.decks[row.deck as usize];
        if add {
            dq.due.insert(card, row.last, row.stab, &self.ids);
        } else {
            dq.due.remove(card, &self.ids);
        }
        for order in &self.orders {
            let k = (ord_key(*order, id, today, row), card);
            let set = dq.ordered.entry(*order).or_default();
            if add {
                set.insert(k);
            } else {
                set.remove(&k);
            }
        }
    }

    /// 按需建 [order] 的顺序索引（R 顺序用块索引，不用建）：已建过直接返回，否则遍历各牌组的到期候选建一份，
    /// 之后由 [Session::index_due] 随增量重读维护。
    pub(crate) fn ensure_order(&mut self, order: ReviewOrder) {
        if order == ReviewOrder::Retrievability || self.orders.contains(&order) {
            return;
        }
        self.orders.push(order);
        let today = self.today;
        let (ids, rows) = (&self.ids, &self.rows);
        for dq in &mut self.decks {
            let set: BTreeSet<(OrdKey, u32)> = dq
                .due
                .at
                .keys()
                .map(|&c| {
                    let row = rows[c as usize].expect("due cards have rows");
                    (ord_key(order, &ids[c as usize], today, &row), c)
                })
                .collect();
            dq.ordered.insert(order, set);
        }
    }

    /// 按需建新卡的「等待时长」索引：已建过直接返回，否则遍历全部卡行建一份，之后由 [Session::place] 随增量重读
    /// 维护（跨日 / 攒满整份重建会话时一起丢掉，下次再建）。
    pub(crate) fn ensure_waiting(&mut self) {
        if self.waiting {
            return;
        }
        self.waiting = true;
        for (row, id) in self.rows.iter().zip(&self.ids) {
            if let Some(r) = row.filter(|r| r.queue == Queue::New && r.live(self.today)) {
                self.decks[r.deck as usize]
                    .waiting
                    .insert((r.created, Arc::clone(id)));
            }
        }
    }

    /// 几个牌组的可出新卡里等得最久的一张（排除 [exclude]）：笔记创建时刻最早，同一时刻按卡 ID。要先
    /// [Session::ensure_waiting]。
    pub(crate) fn first_waiting(
        &self,
        decks: &[&str],
        exclude: &[&str],
    ) -> Result<Option<String>, String> {
        if !self.waiting {
            return Err("study: waiting new cards not indexed".into());
        }
        Ok(self
            .earliest(decks, |dq| &dq.waiting, i64::MAX, exclude)
            .map(|(_, id)| id.to_string()))
    }

    /// 几个牌组的 [set]（按 (时刻, 卡) 有序）里时刻不晚于 [limit]、不在 [exclude] 里的最早一项。
    fn earliest(
        &self,
        decks: &[&str],
        set: impl Fn(&DeckQueue) -> &BTreeSet<(i64, Arc<str>)>,
        limit: i64,
        exclude: &[&str],
    ) -> Option<&(i64, Arc<str>)> {
        let ex = self.excluded(exclude);
        decks
            .iter()
            .filter_map(|d| self.deck_index.get(*d))
            .filter_map(|di| {
                set(&self.decks[*di as usize])
                    .iter()
                    .take_while(|(at, _)| *at <= limit)
                    .find(|(_, id)| !self.index.get(id).is_some_and(|i| ex.contains(i)))
            })
            .min()
    }

    /// 几个牌组的到期复习卡里按 [order] 排第一的一张（排除 [exclude]）：R 顺序走 [Session::lowest_due]，其余
    /// 取各牌组顺序索引里跳过排除后的第一张、牌组之间按（键, id）取最小。顺序索引要先 [Session::ensure_order]。
    pub(crate) fn first_due(
        &self,
        decks: &[&str],
        order: ReviewOrder,
        now: i64,
        exclude: &HashSet<&str>,
    ) -> Result<Option<DueCand>, String> {
        if order == ReviewOrder::Retrievability {
            return Ok(self.lowest_due(decks, now, exclude));
        }
        if !self.orders.contains(&order) {
            return Err(format!("study: review order {order:?} not indexed"));
        }
        let ex: HashSet<u32> = exclude
            .iter()
            .filter_map(|e| self.index.get(*e).copied())
            .collect();
        let lt = |a: &(OrdKey, u32), b: &(OrdKey, u32)| {
            (a.0, &self.ids[a.1 as usize]) < (b.0, &self.ids[b.1 as usize])
        };
        let mut best: Option<(OrdKey, u32)> = None;
        for d in decks {
            let Some(di) = self.deck_index.get(*d) else {
                continue;
            };
            let Some(set) = self.decks[*di as usize].ordered.get(&order) else {
                continue;
            };
            if let Some(h) = set.iter().find(|(_, c)| !ex.contains(c)) {
                if best.as_ref().is_none_or(|b| lt(h, b)) {
                    best = Some(*h);
                }
            }
        }
        Ok(best.map(|(_, card)| {
            let row = self.rows[card as usize].expect("due cards have rows");
            (self.ids[card as usize].to_string(), row.last, row.stab)
        }))
    }

    /// 几个牌组各自的计数原料（只给有 hidden = 0 的卡的牌组，与旧 SQL `GROUP BY deck_id` 出不出行一致）；
    /// [decks] 为 None = 全部牌组。
    pub(crate) fn tallies(&self, now: i64, decks: Option<&[String]>) -> HashMap<String, DeckRaw> {
        let limit = now + LEARN_AHEAD_MS;
        let raw = |dq: &DeckQueue| DeckRaw {
            total: dq.total,
            new_avail: dq.new_avail,
            learn: dq
                .learning
                .iter()
                .take_while(|(due, _)| *due <= limit)
                .count() as i64,
            due: dq.due.len() as i64,
        };
        let mut out = HashMap::new();
        match decks {
            Some(ids) => {
                for id in ids {
                    if let Some(d) = self.deck_index.get(id.as_str()) {
                        let dq = &self.decks[*d as usize];
                        if dq.total > 0 {
                            out.insert(id.clone(), raw(dq));
                        }
                    }
                }
            }
            None => {
                for (i, dq) in self.decks.iter().enumerate() {
                    if dq.total > 0 {
                        out.insert(self.deck_names[i].to_string(), raw(dq));
                    }
                }
            }
        }
        out
    }

    /// 一组卡所在的牌组与是否隐藏（不在这个 profile 里的卡不给）。
    pub(crate) fn decks_of(&self, ids: &HashSet<String>) -> HashMap<String, (String, bool)> {
        let mut out = HashMap::new();
        for id in ids {
            let Some(i) = self.index.get(id.as_str()) else {
                continue;
            };
            if let Some(r) = &self.rows[*i as usize] {
                out.insert(
                    id.clone(),
                    (self.deck_names[r.deck as usize].to_string(), r.hidden),
                );
            }
        }
        out
    }

    fn excluded(&self, exclude: &[&str]) -> HashSet<u32> {
        exclude
            .iter()
            .filter_map(|e| self.index.get(*e).copied())
            .collect()
    }

    /// 子树里按 (COALESCE(due_at, 0), id) 最早、在 [limit] 之前到期的可出学习卡（排除 [exclude]）：(卡, due_at)。
    pub(crate) fn first_learning(
        &self,
        decks: &[&str],
        limit: i64,
        exclude: &[&str],
    ) -> Option<(String, Option<i64>)> {
        self.earliest(decks, |dq| &dq.learning, limit, exclude)
            .map(|(_, id)| {
                let row = self.rows[self.index[id] as usize].expect("learning cards have rows");
                (id.to_string(), row.due_at)
            })
    }

    /// 几个牌组的到期复习卡里此刻可提取度最低的一张（R 相等按 id；排除 [exclude]）。
    pub(crate) fn lowest_due(
        &self,
        decks: &[&str],
        now: i64,
        exclude: &HashSet<&str>,
    ) -> Option<DueCand> {
        let ex: HashSet<u32> = exclude
            .iter()
            .filter_map(|e| self.index.get(*e).copied())
            .collect();
        let mut best: Option<(Option<f64>, u32)> = None;
        for d in decks {
            let Some(di) = self.deck_index.get(*d) else {
                continue;
            };
            best = self.decks[*di as usize].due.best(now, &ex, &self.ids, best);
        }
        best.map(|(_, card)| {
            let row = self.rows[card as usize].expect("due cards have rows");
            (self.ids[card as usize].to_string(), row.last, row.stab)
        })
    }
}

// ------------------------------------------------------------------ 复习顺序的静态键

/// R 以外的复习顺序的排序键（升序）：(主键, 次键, 当天哈希)；整键相同（只在 64 位哈希碰撞时）再按卡。与此刻
/// 无关，一天之内不变。
pub(crate) type OrdKey = (i64, u32, u64);

/// FNV-1a 64（自己实现：标准库的 `DefaultHasher` 不保证跨版本稳定，换个 Rust 版本出卡顺序就变）。
fn fnv1a64(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in bytes {
        h ^= u64::from(*b);
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

/// splitmix64 终混（把 FNV 与日序号的异或打散）。
fn splitmix64(x: u64) -> u64 {
    let mut z = x.wrapping_add(0x9e37_79b9_7f4a_7c15);
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}

/// 当天哈希：同主键的卡按它断平（不按 id：id 与添加顺序相关，会悄悄变成「先加的先出」）；「随机」顺序只按它。
/// 同一天内不变，第二天换一组。
pub(crate) fn day_hash(id: &str, today: i64) -> u64 {
    splitmix64(fnv1a64(id.as_bytes()) ^ today as u64)
}

/// f32 的全序位（与 `f32::total_cmp` 同序）：难度取负后按它升序 = 难度从高到低。
fn total_order_bits(x: f32) -> u32 {
    let b = x.to_bits();
    if b >> 31 == 1 { !b } else { b | 0x8000_0000 }
}

/// 一张到期复习卡在 [order] 下的排序键。
fn ord_key(order: ReviewOrder, id: &str, today: i64, row: &Row) -> OrdKey {
    order_key(order, id, today, row.due_day, row.ivl, row.difficulty)
}

/// [ord_key] 的列版（store/study.rs [ReviewOrder] 的表；测试基准按 SQL 读出的列算同一个键）。
pub(crate) fn order_key(
    order: ReviewOrder,
    id: &str,
    today: i64,
    due_day: Option<i64>,
    ivl: i32,
    difficulty: Option<f32>,
) -> OrdKey {
    let h = day_hash(id, today);
    match order {
        ReviewOrder::DueDate => (due_day.unwrap_or(0), 0, h),
        // 最难的先出，没有难度的排最后。
        ReviewOrder::Difficulty => match difficulty {
            Some(d) => (0, total_order_bits(-d), h),
            None => (1, 0, h),
        },
        ReviewOrder::IntervalAscending => (i64::from(ivl), 0, h),
        ReviewOrder::Random | ReviewOrder::Retrievability => (0, 0, h),
    }
}

// ------------------------------------------------------------------ 到期复习候选

/// SQL 排序键（study.rs 旧的 `due_sql` 同一条式子，逐个运算同序）：
/// `1.0 / (1.0 + (CASE WHEN last IS NULL THEN 0.0 ELSE (now - last) / 86400000.0 END) / (9.0 * COALESCE(stability, 1.0)))`；
/// SQLite 除以零得 NULL、NaN 存成 NULL。
pub(crate) fn sql_r(now: i64, last: Option<i64>, stab: Option<f64>) -> Option<f64> {
    let t = match last {
        None => 0.0,
        Some(l) => elapsed(now, l) / 86_400_000.0,
    };
    let denom = 9.0 * stab.unwrap_or(1.0);
    if denom == 0.0 {
        return None;
    }
    let v = 1.0 + t / denom;
    if v == 0.0 {
        return None;
    }
    let r = 1.0 / v;
    (!r.is_nan()).then_some(r)
}

/// `now - last`：整数相减（溢出时 SQLite 改用浮点相减），再转浮点。
fn elapsed(now: i64, last: i64) -> f64 {
    match now.checked_sub(last) {
        Some(d) => d as f64,
        None => now as f64 - last as f64,
    }
}

/// 排序：NULL 最前，再按 R 升序，R 相等按 id。
fn key_lt(a: (Option<f64>, u32), b: (Option<f64>, u32), ids: &[Arc<str>]) -> bool {
    let by_r = match (a.0, b.0) {
        (None, None) => Ordering::Equal,
        (None, Some(_)) => Ordering::Less,
        (Some(_), None) => Ordering::Greater,
        (Some(x), Some(y)) => x.partial_cmp(&y).unwrap_or(Ordering::Equal),
    };
    by_r.then_with(|| ids[a.1 as usize].cmp(&ids[b.1 as usize])) == Ordering::Less
}

/// 能用块下界的候选：上次作答已知、分母 9·S 有限且为正。
#[derive(Clone, Copy, Debug)]
struct Entry {
    card: u32,
    last: i64,
    s: f64,
}

#[derive(Clone, Copy, Debug)]
struct Bounds {
    n: u32,
    s_min: f64,
    s_max: f64,
    l_min: i64,
    l_max: i64,
}

const EMPTY: Bounds = Bounds {
    n: 0,
    s_min: f64::INFINITY,
    s_max: f64::NEG_INFINITY,
    l_min: i64::MAX,
    l_max: i64::MIN,
};

impl Bounds {
    fn of(es: &[Entry]) -> Bounds {
        let mut b = EMPTY;
        for e in es {
            b.n += 1;
            b.s_min = b.s_min.min(e.s);
            b.s_max = b.s_max.max(e.s);
            b.l_min = b.l_min.min(e.last);
            b.l_max = b.l_max.max(e.last);
        }
        b
    }

    fn join(a: &Bounds, b: &Bounds) -> Bounds {
        Bounds {
            n: a.n + b.n,
            s_min: a.s_min.min(b.s_min),
            s_max: a.s_max.max(b.s_max),
            l_min: a.l_min.min(b.l_min),
            l_max: a.l_max.max(b.l_max),
        }
    }

    /// 块里每张卡按 [sql_r] 算出的 R 的下界；块里可能有 1 + x ≤ 0（上次作答远在此刻之后）的卡 = -∞（必须进去看）。
    /// 端点上做与 [sql_r] 同样的浮点运算：除法 / 加法对每个参数单调，所以端点给出的就是真界，不需要放宽。
    fn r_floor(&self, now: i64) -> f64 {
        let t_hi = elapsed(now, self.l_min) / 86_400_000.0;
        let t_lo = elapsed(now, self.l_max) / 86_400_000.0;
        let (d_min, d_max) = (9.0 * self.s_min, 9.0 * self.s_max);
        let x_hi = if t_hi >= 0.0 {
            t_hi / d_min
        } else {
            t_hi / d_max
        };
        let x_lo = if t_lo >= 0.0 {
            t_lo / d_max
        } else {
            t_lo / d_min
        };
        if !(1.0 + x_lo > 0.0) {
            return f64::NEG_INFINITY;
        }
        1.0 / (1.0 + x_hi)
    }
}

/// 一块的卡数。
const BLOCK: usize = 32;

#[derive(Clone, Copy, Debug)]
enum Slot {
    Block(u32),
    Loose,
    NoLast,
    Odd,
}

/// 一个牌组的到期复习候选（见文件头）。
#[derive(Default)]
struct DueIndex {
    blocks: Vec<Vec<Entry>>,
    /// 线段树（下标 1 是根，叶子 `size + 块号`）。
    tree: Vec<Bounds>,
    size: usize,
    /// 建好之后新加进来的可分块候选（逐张算）。
    loose: Vec<Entry>,
    /// 从没作答过的（t = 0，R 恒为 1）：按 id 有序。
    nolast: BTreeSet<(Arc<str>, u32)>,
    /// 其余（分母为零 / 非有限 / 负）：逐张按 SQL 式子算。
    odd: Vec<(u32, Option<i64>, Option<f64>)>,
    at: HashMap<u32, Slot>,
}

enum Class {
    Normal(Entry),
    NoLast,
    Odd,
}

fn classify(card: u32, last: Option<i64>, stab: Option<f64>) -> Class {
    let s = stab.unwrap_or(1.0);
    let denom = 9.0 * s;
    match last {
        Some(l) if denom.is_finite() && denom > 0.0 => Class::Normal(Entry { card, last: l, s }),
        None if denom != 0.0 && !denom.is_nan() => Class::NoLast,
        _ => Class::Odd,
    }
}

/// 最优先搜索的堆项：R 下界小的先出。
struct Item(f64, usize);

impl PartialEq for Item {
    fn eq(&self, o: &Self) -> bool {
        self.cmp(o) == Ordering::Equal
    }
}
impl Eq for Item {}
impl PartialOrd for Item {
    fn partial_cmp(&self, o: &Self) -> Option<Ordering> {
        Some(self.cmp(o))
    }
}
impl Ord for Item {
    fn cmp(&self, o: &Self) -> Ordering {
        o.0.total_cmp(&self.0).then_with(|| o.1.cmp(&self.1))
    }
}

impl DueIndex {
    fn len(&self) -> usize {
        self.at.len()
    }

    fn build(entries: Vec<(u32, Option<i64>, Option<f64>)>, ids: &[Arc<str>]) -> DueIndex {
        let mut ix = DueIndex::default();
        let mut normal = Vec::new();
        for (card, last, stab) in entries {
            match classify(card, last, stab) {
                Class::Normal(e) => normal.push(e),
                Class::NoLast => {
                    ix.nolast.insert((Arc::clone(&ids[card as usize]), card));
                    ix.at.insert(card, Slot::NoLast);
                }
                Class::Odd => {
                    ix.odd.push((card, last, stab));
                    ix.at.insert(card, Slot::Odd);
                }
            }
        }
        ix.layout(normal);
        ix
    }

    /// 按（稳定度, 上次作答）排好分块、建树。
    fn layout(&mut self, mut normal: Vec<Entry>) {
        normal.sort_by(|a, b| a.s.total_cmp(&b.s).then(a.last.cmp(&b.last)));
        self.blocks = normal.chunks(BLOCK).map(<[Entry]>::to_vec).collect();
        self.size = self.blocks.len().max(1).next_power_of_two();
        self.tree = vec![EMPTY; 2 * self.size];
        for (j, b) in self.blocks.iter().enumerate() {
            self.tree[self.size + j] = Bounds::of(b);
            for e in b {
                self.at.insert(e.card, Slot::Block(j as u32));
            }
        }
        for i in (1..self.size).rev() {
            self.tree[i] = Bounds::join(&self.tree[2 * i], &self.tree[2 * i + 1]);
        }
        self.loose.clear();
    }

    fn insert(&mut self, card: u32, last: Option<i64>, stab: Option<f64>, ids: &[Arc<str>]) {
        match classify(card, last, stab) {
            Class::Normal(e) => {
                self.loose.push(e);
                self.at.insert(card, Slot::Loose);
                // 零散的多了就重新分块（摊下来每次插入 O(log n)）。
                if self.loose.len() > 64.max(self.at.len() / 16) {
                    let mut all: Vec<Entry> = self.blocks.drain(..).flatten().collect();
                    all.append(&mut self.loose);
                    self.layout(all);
                }
            }
            Class::NoLast => {
                self.nolast.insert((Arc::clone(&ids[card as usize]), card));
                self.at.insert(card, Slot::NoLast);
            }
            Class::Odd => {
                self.odd.push((card, last, stab));
                self.at.insert(card, Slot::Odd);
            }
        }
    }

    fn remove(&mut self, card: u32, ids: &[Arc<str>]) {
        match self.at.remove(&card) {
            Some(Slot::Block(j)) => {
                let j = j as usize;
                let b = &mut self.blocks[j];
                if let Some(p) = b.iter().position(|e| e.card == card) {
                    b.swap_remove(p);
                }
                let mut i = self.size + j;
                self.tree[i] = Bounds::of(&self.blocks[j]);
                while i > 1 {
                    i /= 2;
                    self.tree[i] = Bounds::join(&self.tree[2 * i], &self.tree[2 * i + 1]);
                }
            }
            Some(Slot::Loose) => {
                if let Some(p) = self.loose.iter().position(|e| e.card == card) {
                    self.loose.swap_remove(p);
                }
            }
            Some(Slot::NoLast) => {
                self.nolast.remove(&(Arc::clone(&ids[card as usize]), card));
            }
            Some(Slot::Odd) => self.odd.retain(|(c, _, _)| *c != card),
            None => {}
        }
    }

    /// [best]（别的牌组已找到的最低）与这个牌组里的候选合起来最低的那张。
    fn best(
        &self,
        now: i64,
        ex: &HashSet<u32>,
        ids: &[Arc<str>],
        mut best: Option<(Option<f64>, u32)>,
    ) -> Option<(Option<f64>, u32)> {
        let consider = |k: (Option<f64>, u32), best: &mut Option<(Option<f64>, u32)>| {
            if !ex.contains(&k.1) && best.is_none_or(|b| key_lt(k, b, ids)) {
                *best = Some(k);
            }
        };
        for (card, last, stab) in &self.odd {
            consider((sql_r(now, *last, *stab), *card), &mut best);
        }
        if let Some((_, card)) = self.nolast.iter().find(|(_, c)| !ex.contains(c)) {
            consider((Some(1.0), *card), &mut best);
        }
        for e in &self.loose {
            consider((sql_r(now, Some(e.last), Some(e.s)), e.card), &mut best);
        }
        if self.tree.len() > 1 && self.tree[1].n > 0 {
            let mut heap = BinaryHeap::new();
            heap.push(Item(self.tree[1].r_floor(now), 1));
            while let Some(Item(floor, node)) = heap.pop() {
                // 堆顶的下界已经高于当前最好（R 相等还要比 id，不能跳）：剩下的全都不可能更低。
                if let Some((r, _)) = best {
                    if floor > r.unwrap_or(f64::NEG_INFINITY) {
                        break;
                    }
                }
                if node >= self.size {
                    for e in &self.blocks[node - self.size] {
                        consider((sql_r(now, Some(e.last), Some(e.s)), e.card), &mut best);
                    }
                    continue;
                }
                for child in [2 * node, 2 * node + 1] {
                    if self.tree[child].n > 0 {
                        heap.push(Item(self.tree[child].r_floor(now), child));
                    }
                }
            }
        }
        best
    }
}

#[cfg(test)]
mod answer_index_tests {
    use std::collections::{BTreeMap, BTreeSet};

    use super::LogState;
    use crate::projection::Day;

    const DAY: Day = Day {
        utc_offset_min: 0,
        rollover_hour: 4,
    };
    const TODAY: i64 = 20_000;

    /// 按卡的索引（[LogState::answers_on] / [LogState::answer_card]）与整张「今天的作答」按卡分组逐项相同。
    fn assert_index_matches(s: &LogState, cards: &[&str]) {
        let mut want: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
        for (id, (card, _)) in &s.answers {
            want.entry(card.clone()).or_default().insert(id.clone());
            assert_eq!(s.answer_card(id), Some(card), "{id}");
        }
        for c in cards {
            let got: BTreeSet<String> = s.answers_on(c).cloned().collect();
            assert_eq!(got, want.remove(*c).unwrap_or_default(), "card {c}");
        }
        assert!(
            want.is_empty(),
            "answers on cards outside the list: {want:?}"
        );
        assert_eq!(
            s.answers_by_card.len(),
            s.answers_by_card.values().filter(|v| !v.is_empty()).count(),
            "no empty entries"
        );
    }

    /// HBK-AUDIT-010：会话按卡的作答索引随加、减、同一条日志改记到别的卡（重读时归到的规范卡变了）、昨天的日志始终与
    /// 整张作答表一致——增量重读靠它找碰到的卡上今天的作答。
    #[test]
    fn the_per_card_answer_index_follows_every_fold_and_forget() {
        let (_, start) = LogState::window(DAY, TODAY);
        let mut s = LogState::empty();
        let cards = ["a", "b", "c"];
        let fold = |s: &mut LogState, id: &str, card: &str, at: i64| {
            s.fold(
                id.into(),
                card.into(),
                at,
                "review",
                None,
                Some(1_000),
                DAY,
                TODAY,
                start,
            );
        };
        fold(&mut s, "l1", "a", start + 10);
        fold(&mut s, "l2", "a", start + 20);
        fold(&mut s, "l3", "b", start + 30);
        // 昨天的日志：进 30 天计数，不是今天的作答。
        fold(&mut s, "old", "c", start - 10);
        assert_index_matches(&s, &cards);
        assert_eq!(s.answer_card("old"), None);
        // 重读：先减旧的再加回，归到了另一张规范卡。
        s.forget("l2");
        fold(&mut s, "l2", "c", start + 20);
        assert_index_matches(&s, &cards);
        // 没先减就再记同一条（覆盖）：索引跟着换卡，不留旧卡上的残项。
        fold(&mut s, "l3", "a", start + 30);
        assert_index_matches(&s, &cards);
        for id in ["l1", "l2", "l3", "old", "never"] {
            s.forget(id);
            assert_index_matches(&s, &cards);
        }
        assert!(s.answers_on("a").next().is_none());
    }
}
