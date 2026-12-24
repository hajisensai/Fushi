//! 训练集（参数优化、校准图）的日志直读：一批卡的有效日志选取与记忆状态输入只要操作体里的事实，不拼投影行、不重放。
//!
//! 逐卡重放那条路（`cache.rs` [Index::replayed_logs]）每条日志要拼一行 JSON、解两遍、把排程重算一遍，再解一遍成
//! `ScanLog`；22 万条评分要 6 秒多，而训练集从重放里真正用到的只有一样：手动日志的结果（是不是「设为新卡」、是不是恢复
//! 照抄的状态，`projection.rs` `EffLog::is_reset` / `is_restore_state`）。选取规则（`history::select`）不看结果，历史完整的
//! 卡（只有它们进训练集，`projection::optimizer_card`）的记忆状态输入也只看评分与时刻；导入锚点的结果只影响历史不完整的
//! 卡。所以这里：
//!
//! - 一般的日志从操作体直接解成 [LogFacts]；
//! - 手动日志与 `extra` 里混进已知键的日志（正常写入不会有）走 [Index::log_at] 拼出的投影行，与旧路径同一份解析；
//! - 有「派生」意图的手动日志（设为新卡、改到期日：结果由重放写回）的卡，整张换成重放写回的日志（[Index::replayed_logs]）。
//!
//! 手动之外的日志自带的结果在这里不解：它的内容坏了不会让取训练集报错（那种日志在缓存层物化时就报过了）。
//!
//! 卡多时（[SCAN_CARDS] 起）日志索引整个集合顺序扫一遍、别名表一次读齐，再按操作主键的次序读操作体；卡少时按卡取。两种
//! 取法给出同一批代表（`training_tests.rs` 随机对拍）。

use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fmt;

use rusqlite::params;
use rusqlite::types::ValueRef;
use serde::Deserialize;
use serde::de::{IgnoredAny, MapAccess, Visitor};
use serde_json::value::RawValue;

use super::cache::{LogSrc, history_from, log_order_hlc};
use super::derive::{Index, Ref};
use super::schema::sql;
use crate::history::{Kind, Origin, RType, parse_hlc};
use crate::projection::MemAlg;
use crate::store::projections::{CHECK_EVERY, Check, LogFacts, LogsByCard, ScanId};
use crate::sync2::id::{Id, Key};
use crate::sync2::op::Intent;
use crate::sync2::vv::OpId;

/// 不少于这么多张卡就整个集合扫一遍日志索引，少于它按卡取。
pub(super) const SCAN_CARDS: usize = 1024;

/// 一次一起重放的卡数（`cmd/training.rs` 同）。
const REPLAY_BATCH: usize = 512;

/// 整个集合的有效日志行（每个原值日志 ID 操作号最小的那份），按主键（卡）的次序，不排序。
pub(crate) const WIN_LOGS_SQL: &str = "SELECT k, card, id FROM log_ix WHERE col = ?1 AND win = 1";

impl Index<'_, '_> {
    /// 要扫整个集合之前把真改了名的别名行一次读齐。在 [Index::in_read_pass] 里调。
    pub(super) fn warm_aliases(&mut self) -> Result<(), String> {
        // 不设实际上限；取 i32::MAX 而不是更大的数：32 位安卓的 usize 装不下。
        self.pass_memo = Some(RefCell::new(self.alias_memo(i32::MAX as usize)?));
        Ok(())
    }

    /// 写过 `historyFrom/<前身>` 的卡（规范 ID）：只有它们可能有前身，别的卡血统就是自己。不看这些写入现在算不算数
    /// （判定归 `cmd/lineage.rs`），宁多不漏。
    pub(super) fn cards_with_predecessors(&self) -> Result<HashSet<Ref>, String> {
        let mut stmt = self
            .t
            .conn()
            .prepare_cached("SELECT ent, key FROM reg_ix WHERE col = ?1 AND ekind = 4")
            .map_err(sql)?;
        let mut rows = stmt.query(params![self.col]).map_err(sql)?;
        let mut out = HashSet::new();
        while let Some(r) = rows.next().map_err(sql)? {
            let ValueRef::Blob(key) = r.get_ref(1).map_err(sql)? else {
                return Err("gen4 training: bad register key".to_owned());
            };
            if history_from(key)?.is_some() {
                out.insert(self.canonical(&r.get::<_, Ref>(0).map_err(sql)?)?);
            }
        }
        Ok(out)
    }

    /// [cards]（规范 ID，不重复）的日志，卡内按 (发生时刻, 操作主键)。[scan]：整个集合扫一遍日志索引（卡多），还是按卡取。
    pub(super) fn training_logs(
        &mut self,
        cards: &[Ref],
        scan: bool,
        check: Check<'_>,
    ) -> Result<LogsByCard, String> {
        let mut rows = self.log_rows(cards, scan, check)?;
        // 按操作主键的次序读操作体：几十万次点查落在相邻的页上。
        rows.sort_unstable();
        let texts: Vec<String> = cards.iter().map(Ref::text).collect();
        let mut logs = LogsByCard::default();
        let mut replay: BTreeSet<u32> = BTreeSet::new();
        let mut extra = ExtraMemo::default();
        for (n, (k, card)) in rows.into_iter().enumerate() {
            if n % CHECK_EVERY == 0 {
                check()?;
            }
            if replay.contains(&card) {
                continue;
            }
            let src = self.log_src(k)?;
            let kind = Kind::parse(&src.log.kind);
            if kind == Kind::Manual && src.log.intent != Intent::Absolute {
                replay.insert(card);
                continue;
            }
            let text = texts[card as usize].clone();
            let facts = extra.of(&src.log.extra);
            if kind == Kind::Manual || !facts.plain {
                logs.push(text, k, self.log_at(k)?.stored())?;
            } else {
                self.insert_log(&mut logs, text, k, &src, kind, &facts)?;
            }
        }
        let replay: Vec<Ref> = replay
            .into_iter()
            .map(|c| cards[c as usize].clone())
            .collect();
        for chunk in replay.chunks(REPLAY_BATCH) {
            check()?;
            let mut done = self.replayed_logs(&chunk.iter().cloned().collect())?;
            for c in chunk {
                let text = c.text();
                logs.forget(&text);
                for l in done.remove(&text).unwrap_or_default() {
                    logs.push(text.clone(), l.k, l.stored())?;
                }
            }
        }
        logs.sort();
        Ok(logs)
    }

    /// [cards] 的每个规范日志 ID 的代表：(操作主键, 卡在 [cards] 里的下标)，次序不定。
    fn log_rows(
        &self,
        cards: &[Ref],
        scan: bool,
        check: Check<'_>,
    ) -> Result<Vec<(i64, u32)>, String> {
        if !scan {
            let mut out = Vec::new();
            for (i, c) in cards.iter().enumerate() {
                if i % CHECK_EVERY == 0 {
                    check()?;
                }
                out.extend(self.card_log_keys(c)?.into_iter().map(|k| (k, i as u32)));
            }
            return Ok(out);
        }
        let index: HashMap<&Ref, u32> = cards
            .iter()
            .enumerate()
            .map(|(i, c)| (c, i as u32))
            .collect();
        let mut out = Vec::new();
        // 别名类里不止一个 ID 的日志：全类（不管落在哪张卡上）操作号最小的那条是代表（[Index::log_class_rep] 同一条规则）。
        let mut classes: HashMap<Ref, (OpId, i64, Option<u32>)> = HashMap::new();
        let mut last: Option<(Ref, Option<u32>)> = None;
        let mut stmt = self.t.conn().prepare_cached(WIN_LOGS_SQL).map_err(sql)?;
        let mut rows = stmt.query(params![self.col]).map_err(sql)?;
        let mut n = 0usize;
        while let Some(r) = rows.next().map_err(sql)? {
            if n % (CHECK_EVERY * 16) == 0 {
                check()?;
            }
            n += 1;
            let k: i64 = r.get(0).map_err(sql)?;
            let raw: Ref = r.get(1).map_err(sql)?;
            let id: Ref = r.get(2).map_err(sql)?;
            let card = match &last {
                Some((c, i)) if *c == raw => *i,
                _ => {
                    let i = index.get(&self.canonical(&raw)?).copied();
                    last = Some((raw, i));
                    i
                }
            };
            let canon = self.canonical(&id)?;
            if self.aliases_of(&canon)?.is_empty() {
                out.extend(card.map(|c| (k, c)));
                continue;
            }
            let op = self.t.id_of_key(k)?;
            match classes.get_mut(&canon) {
                Some(best) if best.0 <= op => {}
                Some(best) => *best = (op, k, card),
                None => {
                    classes.insert(canon, (op, k, card));
                }
            }
        }
        out.extend(classes.into_values().filter_map(|(_, k, c)| Some((k, c?))));
        Ok(out)
    }

    /// 一条日志的规范 ID（嵌着的 ID 的归一，与 [Index::log_at] 同一个函数）与它变没变。
    fn log_ref(&self, key: &Key) -> Result<(ScanId, Option<ScanId>), String> {
        let raw = Ref::of(key);
        let Ref::Uuid(b) = &raw else {
            return Ok((ScanId::of(&raw.text()), None));
        };
        let canon = self.canonical_embedded(&Id(*b))?;
        let order = (canon != raw).then_some(ScanId::Uuid(*b));
        Ok((
            match canon {
                Ref::Uuid(c) => ScanId::Uuid(c),
                Ref::Text(t) => ScanId::of(&t),
            },
            order,
        ))
    }

    /// 操作体直接解成的日志（字段口径与「拼投影行 + `history::parse_stored`」逐项相同）。
    fn insert_log(
        &self,
        logs: &mut LogsByCard,
        card: String,
        k: i64,
        src: &LogSrc,
        kind: Kind,
        extra: &ExtraFacts,
    ) -> Result<(), String> {
        let l = &src.log;
        let (id, order_id) = self.log_ref(&l.id)?;
        let order_id = order_id.or_else(|| src.source.id.as_deref().map(ScanId::of));
        let revokes = match &l.revokes {
            Some(r) => Some(self.log_ref(r)?.0),
            None => None,
        };
        let hlc = log_order_hlc(l, src.wall);
        let own: String;
        let (physical, counter, writer) = match &hlc {
            Some(h) => parse_hlc(h)?,
            None => {
                own = src.device.text();
                (src.wall, i64::from(src.logical), own.as_str())
            }
        };
        logs.insert(
            card,
            k,
            LogFacts {
                id,
                order_id,
                revokes,
                writer,
                physical,
                counter,
                server_time: l.server_time,
                anki_id: l.anki_id,
                at: l.at,
                rating: l.rating,
                dur: l.dur,
                utc_off: l.utc_off,
                has_result: l.res.is_some(),
                res: None,
                kind,
                origin: Origin::of_wire(Some(&l.origin)),
                rtype: RType::parse(Some(&l.rtype)),
                mem_alg: extra.mem_alg,
                ts_wall: l.ts != 1,
                restore: extra.restore,
                alg_rwkv: l.alg.as_deref() == Some("rwkv"),
            },
        );
        Ok(())
    }
}

/// 日志 `extra`（不认识的键）里投影要看的。
#[derive(Clone, Copy)]
struct ExtraFacts {
    mem_alg: MemAlg,
    restore: bool,
    /// 没有与投影行已知键同名的键、解得开：可以不经 JSON。
    plain: bool,
}

const NO_EXTRA: ExtraFacts = ExtraFacts {
    mem_alg: MemAlg::Absent,
    restore: false,
    plain: true,
};

/// 上一条日志的 `extra` 与它的结果：本机作答的日志都带生效配置快照（几百字节），相邻的多半是同一份。
#[derive(Default)]
struct ExtraMemo(Option<(String, ExtraFacts)>);

impl ExtraMemo {
    fn of(&mut self, extra: &str) -> ExtraFacts {
        if extra == "{}" {
            return NO_EXTRA;
        }
        if let Some((text, facts)) = &self.0 {
            if text == extra {
                return *facts;
            }
        }
        let facts = serde_json::from_str::<ExtraFacts>(extra).unwrap_or(ExtraFacts {
            plain: false,
            ..NO_EXTRA
        });
        self.0 = Some((extra.to_owned(), facts));
        facts
    }
}

impl<'de> Deserialize<'de> for ExtraFacts {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct Keys;
        impl<'de> Visitor<'de> for Keys {
            type Value = ExtraFacts;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a review log's extra keys")
            }

            fn visit_map<A: MapAccess<'de>>(self, mut m: A) -> Result<ExtraFacts, A::Error> {
                let mut out = NO_EXTRA;
                while let Some(key) = m.next_key::<Cow<'de, str>>()? {
                    match key.as_ref() {
                        "memAlg" => {
                            out.mem_alg = MemAlg::of(m.next_value::<Option<&'de RawValue>>()?);
                        }
                        "restoreOf" => {
                            out.restore = m.next_value::<Option<IgnoredAny>>()?.is_some();
                        }
                        other => {
                            out.plain &= !WIRE_KEYS.contains(&other);
                            m.next_value::<IgnoredAny>()?;
                        }
                    }
                }
                Ok(out)
            }
        }
        d.deserialize_map(Keys)
    }
}

/// 投影行（`store/sync2/mod.rs` `log_json`）自己写的键：`extra` 里出现同名的，拼行时的覆盖规则说了算。
const WIRE_KEYS: [&str; 19] = [
    "id", "p", "card", "kind", "rating", "revokes", "hlc", "at", "ts", "origin", "rtype", "dur",
    "params", "alg", "utcOff", "rollover", "res", "ankiId", "fv",
];
