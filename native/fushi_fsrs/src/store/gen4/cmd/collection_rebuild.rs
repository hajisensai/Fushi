//! 复习库安全重建（拍板 pr5320-ask / pr5320-ask2）：从一个 profile **此刻生效的内容**另建一个干净的集合，在各个启用的
//! 位置上回读核对通过之后才切换过去。用在「别的设备误删 / 误清除被本机扣住、想要一份不带那段历史的库」这类场景。
//!
//! | 命令 | 读 / 写 | 做什么 |
//! |---|---|---|
//! | `collection_rebuild_begin {profile, now}` | 一个写事务 | 没有暂存集合就建；有就把原库之后的变化补进去；核对两边内容相同 |
//! | `collection_rebuild_receive {profile, now, collection, dir, supersedes}` | 一个写事务 | 绑一个空的暂存集合，去收别的设备重建好的那一份 |
//! | `collection_rebuild_state {profile}` | 读快照 | 暂存集合、保留的旧集合、被取代的集合 |
//! | `collection_content {profile}` | 临时表 | 内容摘要与规模（跨集合、跨设备可比） |
//! | `collection_rebuild_switch {profile, now, verified, allowMissing?}` | 一个写事务 | 核对之后把 profile 换绑到暂存集合，旧集合原样保留 |
//! | `collection_rebuild_abort {profile}` | 一个写事务 | 丢掉暂存集合 |
//! | `collection_rebuild_revert {profile, collection, now}` | 一个写事务 | 换回保留着的旧集合 |
//! | `collection_rebuild_discard {profile, collection?}` | 一个写事务 | 用户确认后删掉保留着的旧集合（不给 `collection` = 全部） |
//!
//! # 原库始终完整
//!
//! 一个库文件里本来就能放多个集合（每张表都带集合号）。暂存集合绑在系统 uid `rebuild-staging:<profile>` 上，与原库并排放着：
//! 建它、同步它、丢掉它都不碰原集合的任何一行，profile 在切换之前一直绑着原集合、照常读写。切换只改 `collections` 里两行的
//! `profile_uid`（一个事务）：旧集合改绑到 `rebuild-retained:<profile>:<旧集合标识>`，一行数据都不删。所以任何一步中断，库要么
//! 还是原样，要么已经整个换好，没有中间态。系统 uid 不出现在 `profile_uids` / `read_lib` 里（列 profile 的语句都带
//! `substr(profile_uid, 1, 8) != 'rebuild-'`），无主数据扫描
//! 看不见、也就删不掉它们；删 profile 时随它一起删（[purge_owned]），profile 的库并进另一个 profile 时改挂到那边（[rehome]）。
//!
//! # 加密记忆跟着走
//!
//! 「这个位置是加密的」（`loc_state`，BUG-4299：见过就不再往那里写明文）是位置的事实，却按集合记。暂存 / 重建出来的集合与
//! 原集合同步的是同一批位置，所以这份记忆必须两边都有：建、续做、切换、换回、丢掉时都把一边见过的并进另一边
//! （[carry_seals]），只升不降。漏带就等于在加密的位置上把整份库再用明文写一遍。
//!
//! # 彻底清除与保留的旧集合
//!
//! 「彻底清除」总是同时落在暂存集合上（[purge_kept]）：它马上要成为这份库，内容不能从那里回来。保留着的旧集合是另一份副本，
//! 由用户决定：`purge` 带 `kept: true` 在同一个事务里一起清，不带就在回包 `kept` 里报还有几份留着原文；整份不要了用
//! `collection_rebuild_discard`。
//!
//! # 「内容」是什么
//!
//! [scan] 把一个集合此刻生效的内容摊成一张 (键摘要, 值摘要) 表：身份记录、每个寄存器的胜者、标签与顺序、媒体绑定、复习日志、
//! 查词事件，ID 全部取规范形。不含操作号、作者、时间戳，所以同一份内容在哪个集合、哪台设备上摘要都相同。**建、补、核对用同一个
//! 函数**：建 = 源表与空表之差，补 = 源表与暂存表之差，核对 = 差为空。被扣住 / 被拒绝的删除与清除不在胜者里，自然不带过去；
//! 已生效的删除（回收站）是寄存器的值，照带。
//!
//! 核对还有第二道：两个集合物化出来的 `notes` / `cards` / `stats` 缓存行必须逐列相同（`notes` 的
//! `updated_at` 与「有未裁决冲突」标记除外），即界面上看到的
//! 每条笔记、每张卡的排程都没变（[caches_differ]）。任何一道没过，整笔回滚、原库不动。
//!
//! 不带过去的：还原点与修改历史（指向旧操作）、并发冲突里没被采用的那一支（条数在回包 `unresolved`）、`Join`（见下）。它们都还
//! 在保留的旧集合里。
//!
//! # 两代集合之间不并入
//!
//! 重建出来的集合目录名以 [REBUILT_DIR_PREFIX] 打头（Dart 据此把它放进独立的命名空间，旧客户端看不见）。旧集合一旦被取代就在
//! `srs_meta` 记 `collection_superseded/<集合标识>`；`identity.rs` 拒绝把被取代的集合、或另一代的集合并进来（[refuse_join]）——
//! 不然一条 `Join` 就把那段被扣住的历史整个带回来。唯一放行的是本机集合还是空的、去认一个重建过的集合。

use std::collections::{BTreeMap, BTreeSet};

use rusqlite::params;
use serde_json::{Value, json};
use sha2::Digest as _;

use super::identity::{Emitting, PendingSelf, declare_salts};
use super::profile_data::{meta_delete, meta_get, meta_put};
use super::snapshot;
use crate::gen4::op::{BODY_FMT, Body4, Edit4};
use crate::store::gen4::derive::{Index, Ref, body_of};
use crate::store::gen4::discard::discard_collection;
use crate::store::gen4::identity::{BindingChanged, DERIVE_CFG_OF_SQL};
use crate::store::gen4::ingest::{Settle, ingest_settle};
use crate::store::gen4::local;
use crate::store::gen4::native::Native;
use crate::store::gen4::refresh::{TALLY_KEY, Tally};
use crate::store::gen4::schema::sql;
use crate::store::gen4::scrub;
use crate::store::gen4::truth::{BindStage, Binding, Truth};
use crate::store::sync2::canonical;
use crate::sync2::id::{Id, Key};
use crate::sync2::op::EntKind;

/// 系统 uid 的共同前缀：不是任何 profile（profile uid 是 UUID）。列 profile 的语句按它排除。
pub const SYSTEM_UID_PREFIX: &str = "rebuild-";
const STAGING_PREFIX: &str = "rebuild-staging:";
const RETAINED_PREFIX: &str = "rebuild-retained:";
/// 同样是保留着的旧集合，但它原来的 profile 已经并进这个 profile（[rehome]）：留着、能删、换不回去（换回去等于用另一份库顶掉
/// 共享库）。
const MERGED_PREFIX: &str = "rebuild-merged:";

/// 重建出来的集合的位置目录名前缀（后面跟集合标识）。与 Dart `kSrsRebuiltDirPrefix` 相同。
pub const REBUILT_DIR_PREFIX: &str = "r1-";

/// 暂存集合的来历：`collection_rebuild/<profile>`。
pub const REBUILD_PREFIX: &str = "collection_rebuild/";
/// 被取代的集合：`collection_superseded/<集合标识>`。
const SUPERSEDED_PREFIX: &str = "collection_superseded/";

/// 保留着的旧集合（?1 = [RETAINED_PREFIX] / [MERGED_PREFIX] + profile + `:`）。`collections` 一台设备几行，全表扫。
const RETAINED_SQL: &str = "SELECT col, profile_uid, collection, dir FROM collections \
     WHERE substr(profile_uid, 1, length(?1)) = ?1 ORDER BY col";
/// 被取代的集合（主键区间：`/` 的下一个字符是 `0`）。
const SUPERSEDED_SQL: &str = "SELECT key, value FROM srs_meta \
     WHERE key >= 'collection_superseded/' AND key < 'collection_superseded0' ORDER BY key";

/// 暂存集合的 uid。同步一轮的命令按 profile uid 寻址，拿它就能单独同步暂存集合。
pub fn staging_uid(owner: &str) -> String {
    format!("{STAGING_PREFIX}{owner}")
}

fn retained_uid(owner: &str, collection: &Id) -> String {
    format!("{RETAINED_PREFIX}{owner}:{}", collection.text())
}

/// 加密记忆：?1 见过的并进 ?2（只升不降；?2 已经记着 kdf 的留着自己那份，kdf 与校验值成对取）。
const CARRY_SEALS_SQL: &str = "INSERT INTO loc_state (col, loc_key, sealed, kdf, check_) \
     SELECT ?2, loc_key, 1, kdf, check_ FROM loc_state WHERE col = ?1 AND sealed = 1 \
     ON CONFLICT (col, loc_key) DO UPDATE SET sealed = 1, \
     check_ = CASE WHEN kdf IS NULL THEN excluded.check_ ELSE check_ END, \
     kdf = COALESCE(kdf, excluded.kdf)";

/// 把集合 [from] 见过的「位置是加密的」并进集合 [to]（文件头「加密记忆跟着走」）。
fn carry_seals(t: &Truth<'_>, from: i64, to: i64) -> Result<(), String> {
    if from == to {
        return Ok(());
    }
    t.conn()
        .prepare_cached(CARRY_SEALS_SQL)
        .map_err(sql)?
        .execute([from, to])
        .map_err(sql)?;
    Ok(())
}

/// 目录名是不是重建出来的集合的。
pub fn is_rebuilt_dir(dir: &str) -> bool {
    dir.strip_prefix(REBUILT_DIR_PREFIX)
        .and_then(Id::parse)
        .is_some()
}

fn rebuilt_dir(collection: &Id) -> String {
    format!("{REBUILT_DIR_PREFIX}{}", collection.text())
}

/// 集合 [collection] 在本机是不是已经被重建出来的集合取代。
fn superseded(t: &Truth<'_>, collection: &Id) -> Result<bool, String> {
    Ok(meta_get(t, &format!("{SUPERSEDED_PREFIX}{}", collection.text()))?.is_some())
}

/// 本机集合（目录名 [own_dir]；还没绑定 = None）要认外来集合时该不该拒绝（文件头「两代集合之间不并入」）。
/// [replaceable]：本机集合是空的、会被整个换掉而不是并入。
pub fn refuse_join(
    t: &Truth<'_>,
    own_dir: Option<&str>,
    replaceable: bool,
    collection: &Id,
    dir: &str,
) -> Result<(), String> {
    if superseded(t, collection)? {
        return Err(format!(
            "gen4 identity: collection {collection} was replaced by a rebuilt library on this device and cannot be joined"
        ));
    }
    let Some(own) = own_dir else { return Ok(()) };
    if is_rebuilt_dir(own) == is_rebuilt_dir(dir) || (replaceable && is_rebuilt_dir(dir)) {
        return Ok(());
    }
    Err(format!(
        "gen4 identity: {own} and {dir} are an original and a rebuilt library; they are never joined"
    ))
}

// ---------------------------------------------------------------------- 内容表

/// 内容表：一次比较最多两侧（0 = 源，1 = 目标）。TEMP：每连接一份，不进库文件、不随同步走；大库几百万行也不占堆内存。
/// `ord` / `sub` 是写进目标集合的顺序：按原来的时刻（日志按发生时刻、同一时刻按原来的先后），新集合的 HLC 就与原来同序。
const TABLE_SQL: &str = "CREATE TEMP TABLE IF NOT EXISTS rebuild_items (\
       side INTEGER NOT NULL, key BLOB NOT NULL, val BLOB NOT NULL, what INTEGER NOT NULL, \
       ord INTEGER NOT NULL, sub INTEGER NOT NULL, kind INTEGER NOT NULL, body BLOB NOT NULL, \
       PRIMARY KEY (side, key)) WITHOUT ROWID;\
     DELETE FROM temp.rebuild_items;";

/// [what] 列：一行内容是哪一类（规模按它数）。
#[derive(Clone, Copy, PartialEq, Eq)]
enum What {
    Entity = 0,
    Note = 1,
    Edit = 2,
    Tag = 3,
    TagOrder = 4,
    Media = 5,
    Log = 6,
    Lookup = 7,
}

const WHATS: [(&str, i64); 6] = [
    ("notes", What::Note as i64),
    ("edits", What::Edit as i64),
    ("tags", What::Tag as i64),
    ("media", What::Media as i64),
    ("reviews", What::Log as i64),
    ("lookups", What::Lookup as i64),
];

fn short(parts: &[&[u8]]) -> [u8; 20] {
    let mut h = sha2::Sha256::new();
    for p in parts {
        h.update((p.len() as u64).to_le_bytes());
        h.update(p);
    }
    let d = h.finalize();
    let mut out = [0; 20];
    out.copy_from_slice(&d[..20]);
    out
}

/// 一侧的扫描。
struct Scan<'t, 'c> {
    t: &'t Truth<'c>,
    ix: Index<'t, 'c>,
    side: i64,
    unresolved: u64,
}

/// 引用 [r] 的规范形。
fn keyed(r: &Ref, ix: &Index<'_, '_>) -> Result<Key, String> {
    Ok(Key::of(&ix.canonical(r)?.text()))
}

impl Scan<'_, '_> {
    fn put(
        &self,
        what: What,
        key: &[&[u8]],
        body: &Body4,
        ord: i64,
        sub: i64,
    ) -> Result<(), String> {
        let tag = [what as u8];
        // 笔记与别的身份记录同一个键空间：按实体认，不按类。
        let space = if what == What::Note { [0u8] } else { tag };
        let mut parts: Vec<&[u8]> = vec![&space];
        parts.extend_from_slice(key);
        let bytes = body.encode();
        self.t
            .conn()
            .prepare_cached(
                "INSERT OR IGNORE INTO temp.rebuild_items (side, key, val, what, ord, sub, kind, body) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )
            .map_err(sql)?
            .execute(params![
                self.side,
                short(&parts).as_slice(),
                short(&[&bytes]).as_slice(),
                what as i64,
                ord,
                sub,
                i64::from(body.kind()),
                bytes,
            ])
            .map_err(sql)?;
        Ok(())
    }

    fn wall(&self, k: i64) -> Result<i64, String> {
        Ok(self.t.head_by_key(k)?.map_or(0, |h| h.wall))
    }

    fn body(&self, k: i64) -> Result<Body4, String> {
        self.t
            .entry_by_key(k)?
            .as_ref()
            .and_then(body_of)
            .ok_or_else(|| format!("collection_rebuild: row {k} has no readable op"))
    }

    fn entity(&mut self, kind: EntKind, canon: &Ref) -> Result<(), String> {
        let id = Key::of(&canon.text());
        let name = canon.text();
        let kind_tag = [kind as u8];
        if let Some((_, k, data)) = self
            .ix
            .definition(canon)?
            .filter(|(got, ..)| *got == kind as i64)
        {
            let body = Body4::Entity {
                kind,
                id: id.clone(),
                data: canonical(&data),
            };
            let what = if kind == EntKind::Note {
                What::Note
            } else {
                What::Entity
            };
            self.put(what, &[&kind_tag, name.as_bytes()], &body, self.wall(k)?, 0)?;
        }
        for w in self.ix.class_winners(kind, canon)? {
            self.unresolved += u64::from(w.conflict);
            let (machine, anchored) = match self.body(w.k)? {
                Body4::Edit(e) => (e.machine, e.anchored),
                _ => (false, false),
            };
            let parts: [&[u8]; 3] = [&kind_tag, name.as_bytes(), w.key.as_bytes()];
            let body = Body4::Edit(Edit4 {
                kind,
                entity: id.clone(),
                key: w.key.clone(),
                value: w.value,
                machine,
                anchored,
                stamp: None,
            });
            self.put(What::Edit, &parts, &body, self.wall(w.k)?, 1)?;
        }
        if kind == EntKind::Note {
            let tags = self.ix.class_tags(canon)?;
            if !tags.is_empty() {
                let at = self.ix.tag_time(canon)?;
                for (i, tag) in tags.iter().enumerate() {
                    let body = Body4::TagAdd {
                        note: id.clone(),
                        tag: tag.clone(),
                    };
                    let parts: [&[u8]; 2] = [name.as_bytes(), tag.as_bytes()];
                    self.put(What::Tag, &parts, &body, at, 2 + i as i64)?;
                }
                if tags.len() > 1 {
                    let sub = 2 + tags.len() as i64;
                    let body = Body4::TagOrder { note: id, tags };
                    self.put(What::TagOrder, &[name.as_bytes()], &body, at, sub)?;
                }
            }
        }
        Ok(())
    }

    fn rows<T: rusqlite::types::FromSql>(&self, q: &str) -> Result<Vec<T>, String> {
        let mut stmt = self.t.conn().prepare_cached(q).map_err(sql)?;
        let rows = stmt.query_map([self.ix.col], |r| r.get(0)).map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)
    }

    fn entities(&mut self) -> Result<(), String> {
        let mut gone: BTreeSet<(i64, Ref)> = BTreeSet::new();
        for (kind, ent) in self.ix.purged_entities()? {
            gone.insert((kind as i64, self.ix.canonical(&ent)?));
        }
        let mut all: BTreeSet<(i64, Ref)> = BTreeSet::new();
        for kind in EntKind::ALL {
            let k = kind as i64;
            for q in [
                format!("SELECT DISTINCT id FROM ent_ix WHERE col = ?1 AND kind = {k} AND win = 1"),
                format!("SELECT DISTINCT ent FROM reg_ix WHERE col = ?1 AND ekind = {k}"),
            ] {
                for r in self.rows::<Ref>(&q)? {
                    all.insert((k, self.ix.canonical(&r)?));
                }
            }
        }
        for r in self.ix.tagged_notes()? {
            all.insert((EntKind::Note as i64, self.ix.canonical(&r)?));
        }
        for (k, canon) in all.difference(&gone) {
            self.entity(EntKind::ALL[*k as usize], canon)?;
        }
        Ok(())
    }

    fn media(&self) -> Result<(), String> {
        for (name, sha256, size) in self.ix.media()? {
            let body = Body4::Media {
                name: name.clone(),
                sha256,
                size,
            };
            self.put(What::Media, &[name.as_bytes()], &body, 0, 0)?;
        }
        Ok(())
    }

    fn logs(&self) -> Result<(), String> {
        let ids: Vec<Ref> =
            self.rows("SELECT DISTINCT id FROM log_ix WHERE col = ?1 AND win = 1")?;
        let mut last: Option<Ref> = None;
        for id in ids {
            let canon = self.ix.canonical(&id)?;
            if last.as_ref() == Some(&canon) {
                continue;
            }
            last = Some(canon.clone());
            let Some((k, ..)) = self.ix.log_class_rep(&canon)? else {
                continue;
            };
            let Body4::Log(mut l) = self.body(k)? else {
                return Err(format!("collection_rebuild: row {k} is not a review log"));
            };
            let (source, physical) = self.ix.log_at(k)?.source()?;
            l.id = Key::of(&canon.text());
            l.card = keyed(&Ref::of(&l.card), &self.ix)?;
            if let Some(n) = &l.note {
                l.note = Some(keyed(&Ref::of(n), &self.ix)?);
            }
            if let Some(r) = &l.revokes {
                l.revokes = Some(keyed(&Ref::of(r), &self.ix)?);
            }
            source.put(&mut l);
            let body = Body4::Log(l);
            // 排在同一时刻的别的内容之后，彼此按发生时刻、再按原来的先后。
            self.put(
                What::Log,
                &[canon.text().as_bytes()],
                &body,
                physical,
                k.saturating_add(1 << 20),
            )?;
        }
        Ok(())
    }

    fn lookups(&self) -> Result<(), String> {
        for k in self.rows::<i64>("SELECT k FROM lookup_ix WHERE col = ?1 ORDER BY at, id, k")? {
            let Body4::Lookup(mut l) = self.body(k)? else {
                return Err(format!("collection_rebuild: row {k} is not a lookup"));
            };
            if let Some(c) = &l.card {
                l.card = Some(keyed(&Ref::of(c), &self.ix)?);
            }
            let id = l.id.text();
            let at = l.at;
            let body = Body4::Lookup(l);
            self.put(What::Lookup, &[id.as_bytes()], &body, at, 0)?;
        }
        Ok(())
    }
}

/// 把集合 [col] 此刻生效的内容摊进内容表的 [side] 侧（文件头「内容是什么」）。返回有未裁决并发冲突的寄存器数。
fn scan(t: &Truth<'_>, col: i64, side: i64) -> Result<u64, String> {
    t.conn()
        .prepare_cached("DELETE FROM temp.rebuild_items WHERE side = ?1")
        .map_err(sql)?
        .execute([side])
        .map_err(sql)?;
    let mut s = Scan {
        t,
        ix: Index::new(t, col),
        side,
        unresolved: 0,
    };
    s.entities()?;
    s.media()?;
    s.logs()?;
    s.lookups()?;
    Ok(s.unresolved)
}

fn table(t: &Truth<'_>) -> Result<(), String> {
    t.conn().execute_batch(TABLE_SQL).map_err(sql)
}

fn clear(t: &Truth<'_>) -> Result<(), String> {
    t.conn()
        .execute_batch("DELETE FROM temp.rebuild_items")
        .map_err(sql)
}

/// 一侧的摘要与规模：`{digest, counts}`。
fn summary(t: &Truth<'_>, side: i64) -> Result<Value, String> {
    let mut h = sha2::Sha256::new();
    let mut by: BTreeMap<i64, i64> = BTreeMap::new();
    let mut stmt = t
        .conn()
        .prepare_cached(
            "SELECT key, val, what FROM temp.rebuild_items WHERE side = ?1 ORDER BY key",
        )
        .map_err(sql)?;
    let mut rows = stmt.query([side]).map_err(sql)?;
    while let Some(r) = rows.next().map_err(sql)? {
        h.update(r.get_ref(0).map_err(sql)?.as_blob().map_err(sql)?);
        h.update(r.get_ref(1).map_err(sql)?.as_blob().map_err(sql)?);
        *by.entry(r.get(2).map_err(sql)?).or_default() += 1;
    }
    let mut counts = json!({});
    for (name, w) in WHATS {
        counts[name] = json!(by.get(&w).copied().unwrap_or(0));
    }
    Ok(json!({"digest": super::hex(&h.finalize()), "counts": counts}))
}

/// 源（0 侧）有、目标（1 侧）没有或值不同的行数，与反过来目标多出来的行数。
fn gaps(t: &Truth<'_>) -> Result<(i64, i64), String> {
    let count = |q: &str| -> Result<i64, String> {
        t.conn()
            .prepare_cached(q)
            .map_err(sql)?
            .query_row([], |r| r.get(0))
            .map_err(sql)
    };
    Ok((
        count(MISSING_COUNT_SQL)?,
        count(
            "SELECT COUNT(*) FROM temp.rebuild_items b WHERE b.side = 1 AND NOT EXISTS \
             (SELECT 1 FROM temp.rebuild_items a WHERE a.side = 0 AND a.key = b.key)",
        )?,
    ))
}

const MISSING_COUNT_SQL: &str = "SELECT COUNT(*) FROM temp.rebuild_items a WHERE a.side = 0 AND NOT EXISTS \
     (SELECT 1 FROM temp.rebuild_items b WHERE b.side = 1 AND b.key = a.key AND b.val = a.val)";

/// 源里有、目标里没有的条数（笔记 / 修改 / 复习 / 查词），与两边都有而值不同的条数 `changed`。收别人重建的库时用：前者是本机还没
/// 同步出去的，后者可能是本机离线改的、也可能是对方重建之后又改的，分不清，一并报给用户。
fn missing(t: &Truth<'_>) -> Result<Value, String> {
    let mut stmt = t
        .conn()
        .prepare_cached(
            "SELECT a.what, COUNT(*) FROM temp.rebuild_items a WHERE a.side = 0 AND NOT EXISTS \
             (SELECT 1 FROM temp.rebuild_items b WHERE b.side = 1 AND b.key = a.key) GROUP BY a.what",
        )
        .map_err(sql)?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)))
        .map_err(sql)?
        .collect::<Result<BTreeMap<_, _>, _>>()
        .map_err(sql)?;
    let all: i64 = rows.values().sum();
    let n = |w: What| rows.get(&(w as i64)).copied().unwrap_or(0);
    let (notes, reviews, lookups) = (n(What::Note), n(What::Log), n(What::Lookup));
    Ok(json!({
        "notes": notes, "reviews": reviews, "lookups": lookups,
        "edits": all - notes - reviews - lookups, "changed": gaps(t)?.0 - all,
    }))
}

/// 两个集合物化的缓存行有没有不同：第一张不同的表与行数。
fn caches_differ(t: &Truth<'_>, a: i64, b: i64) -> Result<Option<String>, String> {
    for name in ["notes", "cards", "stats"] {
        let cols: Vec<String> = t
            .conn()
            .prepare_cached(
                "SELECT name FROM pragma_table_info(?1) WHERE name NOT IN \
                 ('col', 'updated_at', 'pending_decision') ORDER BY cid",
            )
            .map_err(sql)?
            .query_map([name], |r| r.get(0))
            .map_err(sql)?
            .collect::<Result<_, _>>()
            .map_err(sql)?;
        let cols = cols.join(", ");
        for (x, y) in [(a, b), (b, a)] {
            let n: i64 = t
                .conn()
                .query_row(
                    &format!(
                        "SELECT COUNT(*) FROM (SELECT {cols} FROM {name} WHERE col = ?1 \
                         EXCEPT SELECT {cols} FROM {name} WHERE col = ?2)"
                    ),
                    [x, y],
                    |r| r.get(0),
                )
                .map_err(sql)?;
            if n > 0 {
                return Ok(Some(format!("{n} rows of {name}")));
            }
        }
    }
    Ok(None)
}

// ---------------------------------------------------------------------- 建与补

/// 把 0 侧有、1 侧没有的内容按原来的时刻顺序写进集合 [col]。
fn write_missing(t: &Truth<'_>, col: i64, now: i64, fresh: bool) -> Result<(), String> {
    let mut nat = Native::open(t, col)?;
    let mut ix = Index::new(t, col);
    {
        let mut stmt = t
            .conn()
            .prepare_cached(
                "SELECT a.kind, a.body, a.ord FROM temp.rebuild_items a WHERE a.side = 0 AND NOT EXISTS \
                 (SELECT 1 FROM temp.rebuild_items b WHERE b.side = 1 AND b.key = a.key AND b.val = a.val) \
                 ORDER BY a.ord, a.sub, a.key",
            )
            .map_err(sql)?;
        let mut rows = stmt.query([]).map_err(sql)?;
        while let Some(r) = rows.next().map_err(sql)? {
            let kind: u16 = r.get(0).map_err(sql)?;
            let bytes: Vec<u8> = r.get(1).map_err(sql)?;
            let at: i64 = r.get(2).map_err(sql)?;
            let body = Body4::decode(kind, BODY_FMT, &bytes)
                .map_err(|e| format!("collection_rebuild: {e:?}"))?;
            // 新建的集合沿用原来的时刻（「修改于」、与以后并发写入的先后都不变），但不晚于现在：时刻是别的设备 / 导入给的，
            // 拿未来的时刻当本机的「现在」会把本机时钟推到那里。补写用现在。日志原来的先后另由带着的来历定（`cache.rs`
            // [LogSource]），不靠这个时刻。
            let wall = if fresh { at.clamp(0, now) } else { now };
            nat.write(&mut ix, body, wall)?;
        }
    }
    let mode = if fresh {
        Settle::Rebuild
    } else {
        Settle::Incremental
    };
    ingest_settle(t, &mut ix, col, mode)?;
    Ok(())
}

/// 1 侧多出来的只有标签（原库后来删了标签）时在集合 [col] 里删掉它们；有别的多出来（原库彻底清除过东西）= false。
fn remove_extra(t: &Truth<'_>, col: i64, now: i64) -> Result<bool, String> {
    let extra: Vec<(i64, u16, Vec<u8>)> = {
        let mut stmt = t
            .conn()
            .prepare_cached(
                "SELECT b.what, b.kind, b.body FROM temp.rebuild_items b WHERE b.side = 1 AND NOT EXISTS \
                 (SELECT 1 FROM temp.rebuild_items a WHERE a.side = 0 AND a.key = b.key)",
            )
            .map_err(sql)?;
        let rows = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };
    if extra
        .iter()
        .any(|(w, ..)| *w != What::Tag as i64 && *w != What::TagOrder as i64)
    {
        return Ok(false);
    }
    if extra.is_empty() {
        return Ok(true);
    }
    let mut nat = Native::open(t, col)?;
    let mut ix = Index::new(t, col);
    for (_, kind, bytes) in extra {
        if let Ok(Body4::TagAdd { note, tag }) = Body4::decode(kind, BODY_FMT, &bytes) {
            nat.write(&mut ix, Body4::TagRemove { note, tag }, now)?;
        }
    }
    ingest_settle(t, &mut ix, col, Settle::Incremental)?;
    Ok(true)
}

fn now_of(req: &Value, op: &str) -> Result<i64, String> {
    req.get("now")
        .and_then(Value::as_i64)
        .ok_or_else(|| format!("{op}: missing now"))
}

fn bound(t: &Truth<'_>, profile: &str, op: &str) -> Result<Binding, String> {
    if profile.is_empty() || profile.starts_with(SYSTEM_UID_PREFIX) {
        return Err(format!("{op}: {profile:?} is not a profile"));
    }
    t.binding_of(profile)?
        .ok_or_else(|| format!("{op}: profile {profile} has no collection"))
}

/// 切换之后不再认的集合：[b] 自己、受信的 `Join` 并进过它的那些、它自己取代过的那些。`[{collection, dir}]`。
fn supersedes_of(t: &Truth<'_>, b: &Binding) -> Result<Vec<Value>, String> {
    let mut out: BTreeMap<String, String> = BTreeMap::new();
    for (id, v) in marks(t)? {
        if v["by"]["collection"] == json!(b.collection.text()) {
            out.insert(id, v["dir"].as_str().unwrap_or_default().to_owned());
        }
    }
    for j in Index::new(t, b.col).joins()? {
        if j.trusted {
            out.insert(j.from.text(), j.dir);
        }
    }
    out.insert(b.collection.text(), b.dir.clone());
    Ok(out
        .into_iter()
        .map(|(c, d)| json!({"collection": c, "dir": d}))
        .collect())
}

fn marks(t: &Truth<'_>) -> Result<Vec<(String, Value)>, String> {
    let mut stmt = t.conn().prepare_cached(SUPERSEDED_SQL).map_err(sql)?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
        .map_err(sql)?;
    let mut out = Vec::new();
    for row in rows {
        let (key, value) = row.map_err(sql)?;
        out.push((
            key[SUPERSEDED_PREFIX.len()..].to_owned(),
            serde_json::from_str(&value).unwrap_or(Value::Null),
        ));
    }
    Ok(out)
}

fn mark_of(t: &Truth<'_>, owner: &str) -> Result<Option<Value>, String> {
    Ok(meta_get(t, &format!("{REBUILD_PREFIX}{owner}"))?
        .and_then(|v| serde_json::from_str(&v).ok()))
}

/// 新绑一个暂存集合：派生层配置与加密记忆照搬 [src]，本机身份新建。不写 `Salts{暂存 uid}`（系统 uid 不是盐）。
fn stage(
    t: &Truth<'_>,
    owner: &str,
    src: &Binding,
    collection: &Id,
    dir: &str,
    now: i64,
) -> Result<i64, String> {
    let col = t.bind(&staging_uid(owner), collection, dir)?;
    let cfg: Vec<(String, String)> = {
        let mut stmt = t.conn().prepare_cached(DERIVE_CFG_OF_SQL).map_err(sql)?;
        let rows = stmt
            .query_map([src.col], |r| Ok((r.get(0)?, r.get(1)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };
    for (k, v) in &cfg {
        t.set_derive_cfg(col, k, Some(v))?;
    }
    let me = PendingSelf::generate(owner, now);
    t.create_self(col, &me.device, &me.seed, None, now)?;
    carry_seals(t, src.col, col)?;
    Ok(col)
}

/// 丢掉 [owner] 的暂存集合与它的来历、本机状态行；它这段时间见过的加密位置先记回 [owner] 现在的集合。
fn drop_staging(t: &Truth<'_>, owner: &str) -> Result<bool, String> {
    let uid = staging_uid(owner);
    let had = match t.binding_of(&uid)? {
        Some(b) => {
            if let Some(own) = t.binding_of(owner)? {
                carry_seals(t, b.col, own.col)?;
            }
            discard_collection(t, b.col)?;
            true
        }
        None => false,
    };
    meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    meta_delete(t, &format!("{REBUILD_PREFIX}{owner}"))?;
    Ok(had)
}

/// `collection_rebuild_begin`：建暂存集合，或把原库之后的变化补进已有的那个（幂等：没变化就只是核对）。原库彻底清除过暂存集合
/// 里已有的东西时丢掉它重建（回包 `restarted`，集合标识是新的：清除过的内容不该留在新库的历史里）。
pub fn begin(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    let now = now_of(req, "collection_rebuild_begin")?;
    let src = bound(t, profile, "collection_rebuild_begin")?;
    table(t)?;
    let unresolved = scan(t, src.col, 0)?;
    let mark = mark_of(t, profile)?;
    let kept = match t.binding_of(&staging_uid(profile))? {
        Some(b)
            if mark.as_ref().is_some_and(|m| {
                m["mode"] == json!("build") && m["source"] == json!(src.collection.text())
            }) =>
        {
            scan(t, b.col, 1)?;
            // 切换前不会有别的作者写暂存集合；有（位置被人动过）就不沿用。
            (t.applied(b.col)?.0.len() <= 1 && remove_extra(t, b.col, now)?).then_some(b)
        }
        _ => None,
    };
    let kept = match kept {
        Some(b) => {
            write_missing(t, b.col, now, false)?;
            // 续做期间原库可能新见到加密的位置。
            carry_seals(t, src.col, b.col)?;
            scan(t, b.col, 1)?;
            // 补完仍不同（时钟快过的设备留下的「未来」日志在暂存集合里按上限排，之后的新复习插不到它前面）：整个重建。
            mismatch(t, src.col, b.col)?.is_none().then_some(b)
        }
        None => None,
    };
    let restarted = kept.is_none() && drop_staging(t, profile)?;
    let (col, fresh) = match &kept {
        Some(b) => (b.col, false),
        None => {
            let id = Id::new_v7(now.max(0) as u64);
            let col = stage(t, profile, &src, &id, &rebuilt_dir(&id), now)?;
            let salts = Index::new(t, src.col).trusted_salts()?;
            Native::open(t, col)?.write_salts(&mut Index::new(t, col), &salts, 0)?;
            meta_put(
                t,
                &format!("{REBUILD_PREFIX}{profile}"),
                &json!({"mode": "build", "source": src.collection.text(), "at": now}).to_string(),
            )?;
            t.conn()
                .execute("DELETE FROM temp.rebuild_items WHERE side = 1", [])
                .map_err(sql)?;
            write_missing(t, col, now, true)?;
            (col, true)
        }
    };
    let content = verify(t, src.col, col)?;
    clear(t)?;
    let b = t
        .binding(col)?
        .ok_or("collection_rebuild_begin: the staged collection vanished")?;
    Ok(json!({
        "uid": b.profile,
        "collection": b.collection.text(),
        "dir": b.dir,
        "source": src.collection.text(),
        "supersedes": supersedes_of(t, &src)?,
        "digest": content["digest"],
        "counts": content["counts"],
        "unresolved": unresolved,
        "created": fresh,
        "restarted": restarted,
    }))
}

/// 两道核对（文件头「内容是什么」）：0 侧已经是源。没过 = 报错，调用方整笔回滚。
fn verify(t: &Truth<'_>, src: i64, dst: i64) -> Result<Value, String> {
    scan(t, dst, 1)?;
    if let Some(what) = mismatch(t, src, dst)? {
        return Err(format!("collection_rebuild: {what}; nothing was changed"));
    }
    summary(t, 1)
}

/// 两侧都摊好之后：目标 [dst] 与源 [src] 哪里不同（None = 一样）。
fn mismatch(t: &Truth<'_>, src: i64, dst: i64) -> Result<Option<String>, String> {
    let (lost, extra) = gaps(t)?;
    if lost != 0 || extra != 0 {
        return Ok(Some(format!(
            "the rebuilt library is not the same content ({lost} missing or different, {extra} extra)"
        )));
    }
    Ok(caches_differ(t, src, dst)?
        .map(|what| format!("the rebuilt library reads differently ({what})")))
}

/// `collection_content {profile, media?}`：[profile]（可以是暂存集合的 uid）此刻内容的摘要与规模；`media: true` 再带上它的
/// 媒体绑定 `[[名字, sha256]]`（宿主据此在做媒体的位置上逐个传、逐个读回来核对）。只写临时表。
pub fn content(t: &Truth<'_>, col: i64, req: &Value) -> Result<Value, String> {
    table(t)?;
    scan(t, col, 0)?;
    let mut v = summary(t, 0)?;
    if req["media"] == json!(true) {
        let list: Vec<Value> = Index::new(t, col)
            .media()?
            .into_iter()
            .map(|(name, sha, _)| json!([name, super::hex(&sha)]))
            .collect();
        v["media"] = json!(list);
    }
    clear(t)?;
    Ok(v)
}

// ---------------------------------------------------------------------- 收别的设备重建好的

fn pair_of(v: &Value, op: &str) -> Result<(Id, String), String> {
    let id = v["collection"]
        .as_str()
        .and_then(Id::parse)
        .ok_or_else(|| format!("{op}: bad collection"))?;
    let dir = v["dir"]
        .as_str()
        .filter(|d| crate::gen4::location::dir_name_ok(d))
        .ok_or_else(|| format!("{op}: bad dir"))?;
    Ok((id, dir.to_owned()))
}

/// `collection_rebuild_receive`：清单说集合 `{collection, dir}` 取代了 `supersedes`，其中必须有 [profile] 现在绑的集合。绑一个空的
/// 暂存集合去收它；之后由同步一轮按暂存 uid 收段。已有的暂存集合就是它 = 接着收；是别的（含本机自己正在建的）= 换掉。
pub fn receive(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_receive";
    let now = now_of(req, OP)?;
    let own = bound(t, profile, OP)?;
    let (id, dir) = pair_of(req, OP)?;
    if dir != rebuilt_dir(&id) {
        return Err(format!("{OP}: {dir} is not a rebuilt library directory"));
    }
    let list = req["supersedes"]
        .as_array()
        .ok_or_else(|| format!("{OP}: missing supersedes"))?;
    let mut list = list.clone();
    // 本机已经换到的库也是从清单取代的某个库重建来的 = 两台设备同时重建了同一份库、都换完了才看到对方：目录名大的一边跟过去
    // （两边按同一个规则比，不会互相跟）。本机现在的库随之算进被取代的。
    let sibling = is_rebuilt_dir(&own.dir) && dir < own.dir && {
        let before: BTreeSet<String> = marks(t)?
            .into_iter()
            .filter(|(_, v)| v["by"]["collection"] == json!(own.collection.text()))
            .map(|(c, _)| c)
            .collect();
        list.iter()
            .any(|v| v["collection"].as_str().is_some_and(|c| before.contains(c)))
    };
    if sibling {
        list.push(json!({"collection": own.collection.text(), "dir": own.dir}));
    }
    let mut mine = false;
    for v in &list {
        let (c, _) = pair_of(v, OP)?;
        mine |= c == own.collection;
        if c == id {
            return Err(format!("{OP}: a library cannot replace itself"));
        }
    }
    if !mine {
        return Err(format!(
            "{OP}: {id} does not replace the library of this profile ({})",
            own.collection
        ));
    }
    if superseded(t, &id)? {
        return Err(format!("{OP}: {id} was itself replaced on this device"));
    }
    let uid = staging_uid(profile);
    let resumed = match t.binding_of(&uid)? {
        Some(b) if b.collection == id && b.dir == dir => {
            carry_seals(t, own.col, b.col)?;
            true
        }
        _ => {
            drop_staging(t, profile)?;
            stage(t, profile, &own, &id, &dir, now)?;
            false
        }
    };
    meta_put(
        t,
        &format!("{REBUILD_PREFIX}{profile}"),
        &json!({"mode": "receive", "source": own.collection.text(), "at": now, "supersedes": list})
            .to_string(),
    )?;
    Ok(json!({"uid": uid, "collection": id.text(), "dir": dir, "resumed": resumed}))
}

// ---------------------------------------------------------------------- 状态

/// `collection_rebuild_state`：暂存集合（没有 = null）、保留着的旧集合、本机记着被取代的集合。
pub fn state(t: &Truth<'_>, profile: &str) -> Result<Value, String> {
    snapshot(t, |t| {
        let staging = match (t.binding_of(&staging_uid(profile))?, mark_of(t, profile)?) {
            (Some(b), Some(m)) => json!({
                "uid": b.profile, "collection": b.collection.text(), "dir": b.dir,
                "mode": m["mode"], "source": m["source"], "at": m["at"],
            }),
            _ => Value::Null,
        };
        let all = marks(t)?;
        let kept = retained(t, profile)?;
        let file = if kept.is_empty() { 0 } else { file_bytes(t)? };
        let ops = if kept.is_empty() { 0 } else { all_ops(t)? };
        let mut retained: Vec<Value> = Vec::new();
        for (col, uid, id, dir) in kept {
            let at = all
                .iter()
                .find(|(c, _)| *c == id.text())
                .map_or(Value::Null, |(_, v)| v["at"].clone());
            let notes: i64 = t
                .conn()
                .prepare_cached("SELECT COUNT(*) FROM notes WHERE col = ?1 AND deleted_at IS NULL")
                .map_err(sql)?
                .query_row([col], |r| r.get(0))
                .map_err(sql)?;
            // 占用只能估：同一个文件里几份集合的页混着放，按操作数分摊。
            let bytes = (file as f64 * ops_of(t, col)? as f64 / ops.max(1) as f64) as i64;
            retained.push(json!({
                "uid": uid, "collection": id.text(), "dir": dir, "at": at,
                "revertable": !uid.starts_with(MERGED_PREFIX), "notes": notes, "bytes": bytes,
            }));
        }
        let superseded: Vec<Value> = all
            .into_iter()
            .map(|(c, v)| json!({"collection": c, "dir": v["dir"], "by": v["by"]}))
            .collect();
        Ok(json!({"staging": staging, "retained": retained, "superseded": superseded}))
    })
}

/// 库文件的字节数。
fn file_bytes(t: &Truth<'_>) -> Result<i64, String> {
    t.conn()
        .query_row(
            "SELECT page_count * page_size FROM pragma_page_count(), pragma_page_size()",
            [],
            |r| r.get(0),
        )
        .map_err(sql)
}

/// 集合 [col] 各设备日志末尾之和。
fn ops_of(t: &Truth<'_>, col: i64) -> Result<u64, String> {
    Ok(t.applied(col)?.0.values().sum())
}

/// 全部集合的 [ops_of] 之和。
fn all_ops(t: &Truth<'_>) -> Result<u64, String> {
    let mut stmt = t
        .conn()
        .prepare_cached("SELECT col FROM collections")
        .map_err(sql)?;
    let cols: Vec<i64> = stmt
        .query_map([], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    cols.into_iter().map(|c| ops_of(t, c)).sum()
}

/// [profile] 保留着的旧集合：(集合号, uid, 标识, 目录名)。
fn retained(t: &Truth<'_>, profile: &str) -> Result<Vec<(i64, String, Id, String)>, String> {
    let mut stmt = t.conn().prepare_cached(RETAINED_SQL).map_err(sql)?;
    let mut out = Vec::new();
    for prefix in [RETAINED_PREFIX, MERGED_PREFIX] {
        let rows = stmt
            .query_map([[prefix, profile, ":"].concat()], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get::<_, [u8; 16]>(2)?, r.get(3)?))
            })
            .map_err(sql)?;
        for r in rows {
            let (col, uid, id, dir) = r.map_err(sql)?;
            out.push((col, uid, Id(id), dir));
        }
    }
    Ok(out)
}

/// [profile] 保留着的旧集合号（媒体回收：旧集合还引用着的文件不删，换回去时才完整）。
pub(super) fn retained_cols(t: &Truth<'_>, profile: &str) -> Result<Vec<i64>, String> {
    Ok(retained(t, profile)?.into_iter().map(|r| r.0).collect())
}

fn drop_retained(t: &Truth<'_>, col: i64, uid: &str) -> Result<(), String> {
    discard_collection(t, col)?;
    meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    // 旧集合里可能有彻底清除过的内容的原文：连同 WAL 里的旧帧一起抹掉（`scrub.rs`）。
    scrub::mark_due(t.conn())
}

/// 删 profile 时：它的暂存集合与保留的旧集合一并删掉。返回删掉的集合数。
pub(super) fn purge_owned(t: &Truth<'_>, profile: &str) -> Result<i64, String> {
    let mut n = i64::from(drop_staging(t, profile)?);
    for (col, uid, ..) in retained(t, profile)? {
        drop_retained(t, col, &uid)?;
        n += 1;
    }
    Ok(n)
}

/// 用户确认后删掉保留着的旧集合：`{collection?}`，不给 = 全部。「已被取代」的记号留着：别的设备上的旧库照样不许并回来。
/// 位置上旧集合的目录不动（别的设备可能还在用）。回包 `{"discarded": [集合标识]}`；指名的那份不在 = 报错。
pub fn discard(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_discard";
    let own = bound(t, profile, OP)?;
    let want = match req.get("collection").filter(|v| !v.is_null()) {
        None => None,
        Some(v) => Some(
            v.as_str()
                .and_then(Id::parse)
                .ok_or_else(|| format!("{OP}: bad collection"))?,
        ),
    };
    let mut gone: Vec<String> = Vec::new();
    for (col, uid, id, _) in retained(t, profile)? {
        if want.as_ref().is_some_and(|w| *w != id) {
            continue;
        }
        carry_seals(t, col, own.col)?;
        drop_retained(t, col, &uid)?;
        gone.push(id.text());
    }
    match want {
        Some(w) if gone.is_empty() => Err(format!("{OP}: {w} is not kept for this profile")),
        _ => Ok(json!({"discarded": gone})),
    }
}

/// [from] 的库并进 [into] 时（`cmd/collection_merge.rs`、`cmd/profile_data.rs`，同一个事务，丢掉 [from] 的集合之前）：做到
/// 一半的重建丢掉，保留着的旧集合改挂到 [into] 名下（[MERGED_PREFIX]）——留在 [from] 名下就再也没有哪个入口看得见、删得掉。
pub(super) fn rehome(t: &Truth<'_>, from: &str, into: &str) -> Result<(), String> {
    drop_staging(t, from)?;
    for (col, uid, id, _) in retained(t, from)? {
        t.reassign(col, &format!("{MERGED_PREFIX}{into}:{}", id.text()))?;
        meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    }
    Ok(())
}

/// `purge` 在 [profile] 现在的集合上做完之后（同一个事务）：同样的清除落到暂存集合上；`kept: true` 时也落到保留着的旧集合上，
/// 否则 [reply] 的 `kept` = 还有几份旧集合没清（文件头「彻底清除与保留的旧集合」）。
pub fn purge_kept(
    t: &Truth<'_>,
    profile: &str,
    req: &Value,
    reply: &mut Value,
) -> Result<(), String> {
    if let Some(b) = t.binding_of(&staging_uid(profile))? {
        super::writes::purge(t, b.col, req)?;
    }
    let cols = retained_cols(t, profile)?;
    let also = req.get("kept") == Some(&Value::Bool(true));
    if also {
        for col in &cols {
            super::writes::purge(t, *col, req)?;
        }
    }
    reply["kept"] = json!(if also { 0 } else { cols.len() });
    Ok(())
}

// ---------------------------------------------------------------------- 切换 / 换回 / 放弃

/// 提交后要作废的缓存与宿主事件：[profile] 从此读另一个集合。本机状态行按 profile 记、不动，修订号 +1。
fn switched(
    t: &Truth<'_>,
    profile: &str,
    col: i64,
    now: i64,
    mut v: Value,
) -> Result<Emitting, String> {
    let salt = BTreeSet::from([profile.to_owned()]);
    declare_salts(t, col, &salt, now)?;
    let mut probe = json!({"changed": [Value::Null]});
    local::persist(t, profile, None, &mut probe)?;
    v["localRevision"] = probe["localRevision"].clone();
    v["localEpoch"] = probe["localEpoch"].clone();
    v[TALLY_KEY] = Tally::all().json();
    Ok((
        v,
        Some(BindingChanged {
            profile: profile.to_owned(),
            col,
        }),
    ))
}

/// `collection_rebuild_switch {verified}`：[verified] 是宿主在各个位置上回读核对过的内容摘要。同一个事务里重算暂存集合的摘要，
/// 必须还是它；本机自己建的那份还要与原库此刻的内容相同。对不上 = `{"switched": false, "reason": "stale"}`，什么都不改，
/// 调用方补齐再核对。收别人重建的那份，本机原库里有它没有或不同的内容时先回 `{"reason": "missing", "missing"}`，
/// 带 `allowMissing: true` 才换（它们留在保留的旧集合里）。
pub fn switch(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Emitting, String> {
    const OP: &str = "collection_rebuild_switch";
    let now = now_of(req, OP)?;
    let verified = req["verified"]
        .as_str()
        .ok_or_else(|| format!("{OP}: missing verified"))?;
    let old = bound(t, profile, OP)?;
    let uid = staging_uid(profile);
    let new = t
        .binding_of(&uid)?
        .ok_or_else(|| format!("{OP}: no rebuilt library is staged for {profile}"))?;
    let mark =
        mark_of(t, profile)?.ok_or_else(|| format!("{OP}: the staged library has no record"))?;
    let stay = |reason: &str| Ok((json!({"switched": false, "reason": reason}), None));
    if mark["source"] != json!(old.collection.text()) {
        return stay("stale");
    }
    table(t)?;
    scan(t, old.col, 0)?;
    scan(t, new.col, 1)?;
    if summary(t, 1)?["digest"] != json!(verified) {
        clear(t)?;
        return stay("stale");
    }
    let built = mark["mode"] == json!("build");
    let supersedes = if built {
        if gaps(t)? != (0, 0) || caches_differ(t, old.col, new.col)?.is_some() {
            clear(t)?;
            return stay("stale");
        }
        supersedes_of(t, &old)?
    } else {
        let gone = missing(t)?;
        if gaps(t)?.0 != 0 && req.get("allowMissing") != Some(&Value::Bool(true)) {
            clear(t)?;
            return Ok((
                json!({"switched": false, "reason": "missing", "missing": gone}),
                None,
            ));
        }
        mark["supersedes"].as_array().cloned().unwrap_or_default()
    };
    clear(t)?;
    carry_seals(t, old.col, new.col)?;
    carry_seals(t, new.col, old.col)?;
    t.reassign(old.col, &retained_uid(profile, &old.collection))?;
    t.reassign(new.col, profile)?;
    t.settle_binding(new.col, BindStage::Settled, "rebuild", now)?;
    for s in &supersedes {
        let (id, dir) = pair_of(s, OP)?;
        if id != new.collection {
            meta_put(
                t,
                &format!("{SUPERSEDED_PREFIX}{}", id.text()),
                &json!({"dir": dir, "at": now,
                        "by": {"collection": new.collection.text(), "dir": new.dir}})
                .to_string(),
            )?;
        }
    }
    meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    meta_delete(t, &format!("{REBUILD_PREFIX}{profile}"))?;
    let v = json!({
        "switched": true,
        "collection": new.collection.text(),
        "dir": new.dir,
        "retained": old.collection.text(),
        "supersedes": supersedes,
    });
    switched(t, profile, new.col, now, v)
}

/// `collection_rebuild_revert {collection}`：换回保留着的旧集合，现在的集合反过来留着。旧集合不再算被取代。
pub fn revert(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Emitting, String> {
    const OP: &str = "collection_rebuild_revert";
    let now = now_of(req, OP)?;
    let want = req["collection"]
        .as_str()
        .and_then(Id::parse)
        .ok_or_else(|| format!("{OP}: bad collection"))?;
    let cur = bound(t, profile, OP)?;
    let back = t
        .binding_of(&retained_uid(profile, &want))?
        .ok_or_else(|| format!("{OP}: {want} is not kept for this profile"))?;
    drop_staging(t, profile)?;
    carry_seals(t, cur.col, back.col)?;
    carry_seals(t, back.col, cur.col)?;
    t.reassign(cur.col, &retained_uid(profile, &cur.collection))?;
    t.reassign(back.col, profile)?;
    meta_delete(t, &format!("{SUPERSEDED_PREFIX}{}", want.text()))?;
    let v = json!({
        "switched": true,
        "collection": back.collection.text(),
        "dir": back.dir,
        "retained": cur.collection.text(),
    });
    switched(t, profile, back.col, now, v)
}

/// `collection_rebuild_abort`：丢掉暂存集合，原库不动。没有 = `{"aborted": false}`。
pub fn abort(t: &Truth<'_>, profile: &str) -> Result<Value, String> {
    Ok(json!({"aborted": drop_staging(t, profile)?}))
}

#[cfg(test)]
#[path = "collection_rebuild_tests.rs"]
mod tests;
