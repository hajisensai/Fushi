//! 同步 v2 在 srs.db 上的持久化（设计 §3、§6、§7；计划 P3 / P4 的 Rust 侧）。
//!
//! - `sync2_ops` 是唯一事实表；`srs_entities` / `srs_field_edits` / `srs_review_logs` /
//!   `srs_unknown_events` 是它的投影（读侧——字段寄存器、缓存刷新、统计、优化器、RWKV——一行不改）。
//! - 本机写入（[SrsCore::sync2_apply_local]）：Dart 照旧组好事件，这里分配 OpId / HLC / 因果上下文，
//!   改写修改记录的 dot 为 (设备, seq)、日志的 HLC 为本设备，落 ops、落投影、重放受影响的卡。
//! - 远端操作（transport.rs）走同一条投影与重放路径；按设备连续前缀、因果满足才应用。
//! - 卡片调度状态由重放推出（sync2::replay），写回投影行的 `res`。
//!
//! 所有命令在写连接上的一个 SAVEPOINT 里做：写连接上没有别人开着的事务（读命令只用只读连接池），它自成一笔事务；
//! 只有旧库搬迁那笔跨调用的事务开着时是嵌在里面。

pub(crate) mod change;
pub(crate) mod changing;
pub(crate) mod channel;
pub mod config;
pub(crate) mod deck_delete;
pub(crate) mod dedup;
pub(crate) mod devices;
pub mod digest;
pub(crate) mod former;
pub(crate) mod heal;
pub mod media;
pub(crate) mod merge_notes;
pub(crate) mod min_reader;
pub(crate) mod mvr;
pub(crate) mod note_fields_if;
pub(crate) mod ownership;
pub mod relay;
pub(crate) mod sched_local;
pub mod schema;
pub(crate) mod sealed;
pub(crate) mod semantics;
pub(crate) mod snapshots;
pub mod timeline;
pub mod transport;
pub(crate) mod trust;
pub(crate) mod undo_check;

use std::collections::BTreeSet;
use std::sync::Arc;

use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Map, Value, json};

use crate::sync2::dvv::Dvv;
use crate::sync2::hlc::{Clock, Hlc};
use crate::sync2::id::{Id, Key};
use crate::sync2::keys::DeviceKey;
use crate::sync2::op::{self, Body, EditBody, EntKind, Intent, LegacyStamp, LogBody, Op};
use crate::sync2::replay::{self, Row, infer_intent};
use crate::sync2::segment::{CHAIN_ZERO, Chain, chain_next};
use crate::sync2::vv::{OpId, Vv};

use super::SrsCore;

pub(crate) fn sql<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

/// 在 SAVEPOINT 里跑（外面有事务——旧库搬迁、调用方自己的 SAVEPOINT——就嵌套，没有就自成事务）。
pub(crate) fn in_savepoint<T>(
    conn: &Connection,
    f: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<T, String> {
    conn.execute_batch("SAVEPOINT sync2").map_err(sql)?;
    // panic 时这里不 ROLLBACK TO：SAVEPOINT 留在写连接上，由取写锁时的恢复整笔回滚（store/mod.rs
    // `SrsCore::recover_writer`，BUG-4297）。
    let out = f(conn);
    #[cfg(test)]
    if out.is_ok() {
        test_panic::hit(test_panic::BEFORE_RELEASE);
    }
    match out {
        Ok(v) => match conn.execute_batch("RELEASE sync2") {
            Ok(()) => Ok(v),
            // 没有外层事务时 RELEASE 就是 COMMIT：提交失败不能把事务挂在写连接上（之后的写入都会落进这笔、
            // 读路径也会误以为有跨命令事务），撤销后报错，调用方按失败处理（收段会话随之作废）。
            Err(e) => {
                let _ = conn.execute_batch("ROLLBACK TO sync2; RELEASE sync2");
                Err(sql(e))
            }
        },
        Err(e) => {
            let _ = conn.execute_batch("ROLLBACK TO sync2; RELEASE sync2");
            Err(e)
        }
    }
}

/// 测试用的 panic 注入点（BUG-4297）：[arm] 之后，本线程下一次走到同名注入点时 panic 一次。
#[cfg(test)]
pub(crate) mod test_panic {
    use std::cell::Cell;

    /// [super::in_savepoint]：写完、RELEASE 之前。
    pub(crate) const BEFORE_RELEASE: &str = "in_savepoint.before_release";

    thread_local! {
        static ARMED: Cell<Option<&'static str>> = const { Cell::new(None) };
    }

    pub(crate) fn arm(site: &'static str) {
        ARMED.with(|a| a.set(Some(site)));
    }

    pub(crate) fn armed() -> bool {
        ARMED.with(|a| a.get().is_some())
    }

    pub(crate) fn hit(site: &'static str) {
        if ARMED.with(|a| a.get() == Some(site)) {
            ARMED.with(|a| a.set(None));
            panic!("test: injected panic at {site}");
        }
    }
}

/// 一个 profile 的集合 ID：由 profile uid 确定性派生（各设备不用协调就是同一个集合）。
pub fn collection_of(profile: &str) -> Id {
    Id::v5(
        &Id::parse(config::SRS_NAMESPACE).expect("ns"),
        &format!("sync2/collection/{profile}"),
    )
}

/// 本机在某 profile 集合里的身份与写入状态。
pub(crate) struct Local {
    pub profile: String,
    pub collection: Id,
    pub device: Id,
    pub key: DeviceKey,
    pub next_seq: u64,
    pub chain: Chain,
    pub clock: Clock,
    pub head_gen: u64,
    pub migrated: bool,
    /// 设备显示名：只有协议 3 的 `sync2_identity` 回包读它，换代后那条命令只在测试构建里编（G7-6）。
    #[cfg(test)]
    pub name: String,
}

fn id_of(b: Vec<u8>) -> Result<Id, String> {
    let a: [u8; 16] = b.try_into().map_err(|_| "bad id blob".to_string())?;
    Ok(Id(a))
}

fn chain_of(b: Vec<u8>) -> Result<Chain, String> {
    b.try_into().map_err(|_| "bad chain blob".to_string())
}

impl Local {
    pub fn load(conn: &Connection, profile: &str) -> Result<Option<Local>, String> {
        conn.query_row(
            "SELECT collection, device, key_seed, next_seq, chain, hlc_wall, hlc_logical, head_gen, migrated_at, name \
             FROM sync2_self WHERE profile_uid = srs_id(?1)",
            [profile],
            |r| {
                Ok((
                    r.get::<_, Vec<u8>>(0)?,
                    r.get::<_, Vec<u8>>(1)?,
                    r.get::<_, Vec<u8>>(2)?,
                    r.get::<_, i64>(3)?,
                    r.get::<_, Vec<u8>>(4)?,
                    r.get::<_, i64>(5)?,
                    r.get::<_, i64>(6)?,
                    r.get::<_, i64>(7)?,
                    r.get::<_, Option<i64>>(8)?,
                    r.get::<_, String>(9)?,
                ))
            },
        )
        .optional()
        .map_err(sql)?
        .map(|(c, d, k, n, ch, w, l, g, m, _name)| {
            let device = id_of(d)?;
            let seed: [u8; 32] = k.try_into().map_err(|_| "bad key".to_string())?;
            let mut clock = Clock::new(device);
            clock.last = Hlc { wall: w, logical: l as u32, device };
            Ok(Local {
                profile: profile.to_owned(),
                collection: id_of(c)?,
                device,
                key: DeviceKey::from_seed(&seed),
                next_seq: n as u64,
                chain: chain_of(ch)?,
                clock,
                head_gen: g as u64,
                migrated: m.is_some(),
                #[cfg(test)]
                name: _name,
            })
        })
        .transpose()
    }

    /// 新身份（首次启用 v2，或分叉后换身份，设计 §7.3）。
    pub fn create(conn: &Connection, profile: &str, now: i64) -> Result<Local, String> {
        let device = Id::new_v7(now.max(0) as u64);
        let key = DeviceKey::generate();
        let local = Local {
            profile: profile.to_owned(),
            collection: collection_of(profile),
            device,
            key,
            next_seq: 1,
            chain: CHAIN_ZERO,
            clock: Clock::new(device),
            head_gen: 0,
            migrated: false,
            #[cfg(test)]
            name: String::new(),
        };
        conn.execute(
            "INSERT INTO sync2_self (profile_uid, collection, device, key_seed, next_seq, chain) VALUES (srs_id(?1), ?2, ?3, ?4, 1, ?5) \
             ON CONFLICT(profile_uid) DO UPDATE SET collection = excluded.collection, device = excluded.device, \
             key_seed = excluded.key_seed, next_seq = 1, chain = excluded.chain, hlc_wall = 0, hlc_logical = 0, head_gen = 0",
            params![profile, local.collection.0.to_vec(), device.0.to_vec(), local.key.seed().to_vec(), CHAIN_ZERO.to_vec()],
        )
        .map_err(sql)?;
        conn.execute(
            "INSERT OR REPLACE INTO sync2_devices (profile_uid, device, public, applied, chain) VALUES (srs_id(?1), ?2, ?3, 0, ?4)",
            params![profile, device.0.to_vec(), local.key.public().to_vec(), CHAIN_ZERO.to_vec()],
        )
        .map_err(sql)?;
        Ok(local)
    }

    pub fn save(&self, conn: &Connection) -> Result<(), String> {
        conn.execute(
            "UPDATE sync2_self SET next_seq = ?2, chain = ?3, hlc_wall = ?4, hlc_logical = ?5, head_gen = ?6 WHERE profile_uid = srs_id(?1)",
            params![
                self.profile,
                self.next_seq as i64,
                self.chain.to_vec(),
                self.clock.last.wall,
                i64::from(self.clock.last.logical),
                self.head_gen as i64
            ],
        )
        .map_err(sql)?;
        conn.execute(
            "UPDATE sync2_devices SET applied = ?3, chain = ?4 WHERE profile_uid = srs_id(?1) AND device = ?2",
            params![self.profile, self.device.0.to_vec(), (self.next_seq - 1) as i64, self.chain.to_vec()],
        )
        .map_err(sql)?;
        Ok(())
    }
}

/// 本机已应用的版本向量（含本设备）。
pub(crate) fn applied_vv(conn: &Connection, profile: &str) -> Result<Vv, String> {
    let mut stmt = conn
        .prepare_cached("SELECT device, applied FROM sync2_devices WHERE profile_uid = srs_id(?1)")
        .map_err(sql)?;
    let mut q = stmt.query([profile]).map_err(sql)?;
    let mut vv = Vv::new();
    while let Some(r) = q.next().map_err(sql)? {
        vv.set(
            id_of(r.get(0).map_err(sql)?)?,
            r.get::<_, i64>(1).map_err(sql)? as u64,
        );
    }
    Ok(vv)
}

/// 版本向量（[Vv::encode] 的字节）在 `sync2_deps` 里的行号（没有就加一行）。
pub(crate) fn intern_deps(conn: &Connection, bytes: &[u8]) -> Result<i64, String> {
    conn.prepare_cached("INSERT OR IGNORE INTO sync2_deps (vv) VALUES (?1)")
        .map_err(sql)?
        .execute([bytes])
        .map_err(sql)?;
    conn.prepare_cached("SELECT srs_idt(id) AS id FROM sync2_deps WHERE vv = ?1")
        .map_err(sql)?
        .query_row([bytes], |r| r.get(0))
        .map_err(sql)
}

#[cfg(test)]
pub(crate) fn insert_op(
    conn: &Connection,
    profile: &str,
    op: &Op,
    chain: &Chain,
    now: i64,
) -> Result<(), String> {
    insert_op_cached(conn, profile, op, chain, now, &mut None)
}

/// [insert_op]，依赖向量的行号按 [deps] 记住上一条的（编码相同就不再查 `sync2_deps`）：本机一批写入的依赖向量
/// 全都相同（本设备那一项恒为 0，见 [append_local]），以前每条操作都要 INSERT OR IGNORE + SELECT 各一次。
pub(crate) fn insert_op_cached(
    conn: &Connection,
    profile: &str,
    op: &Op,
    chain: &Chain,
    now: i64,
    deps: &mut Option<(Vec<u8>, i64)>,
) -> Result<(), String> {
    let bytes = op.deps.encode();
    let row = match deps {
        Some((b, row)) if *b == bytes => *row,
        _ => {
            let row = intern_deps(conn, &bytes)?;
            *deps = Some((bytes, row));
            row
        }
    };
    insert_op_at(conn, profile, op, chain, now, row)
}

/// [insert_op]，依赖向量已换成 `sync2_deps` 的行号 [deps]（收段通道追加时按会话缓存它，channel.rs `Append`）。
pub(crate) fn insert_op_at(
    conn: &Connection,
    profile: &str,
    op: &Op,
    chain: &Chain,
    now: i64,
    deps: i64,
) -> Result<(), String> {
    // 配置快照原文只存一份、其余按 zstd 压缩（snapshots.rs）；载荷读回来逐字节相同（[load_op]）。
    let packed = snapshots::pack_payload(conn, op.kind, &op.payload)?;
    conn.prepare_cached(
        "INSERT INTO sync2_ops (profile_uid, device, seq, wall, logical, deps, kind, schema, payload, purged, chain, received_at, sc, sc_at, pz) \
         VALUES (srs_id(?1), ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)",
    )
    .map_err(sql)?
    .execute(params![
        profile,
        op.id.device.0.to_vec(),
        op.id.seq as i64,
        op.hlc.wall,
        i64::from(op.hlc.logical),
        deps,
        i64::from(op.kind),
        i64::from(op.schema),
        packed.bytes,
        i64::from(op.purged),
        chain.to_vec(),
        now,
        packed.sc,
        packed.sc_at,
        packed.pz
    ])
    .map_err(sql)?;
    Ok(())
}

/// 读一条操作（因果判定、前缀闭包、重签发用）。
pub(crate) fn load_op(conn: &Connection, profile: &str, id: &OpId) -> Result<Option<Op>, String> {
    conn.prepare_cached(
        "SELECT o.wall, o.logical, d.vv, o.kind, o.schema, o.payload, o.purged, o.sc, o.sc_at, o.pz FROM sync2_ops o \
         JOIN sync2_deps d ON d.id = o.deps WHERE o.profile_uid = srs_id(?1) AND o.device = ?2 AND o.seq = ?3",
    )
    .map_err(sql)?
    .query_row(params![profile, id.device.0.to_vec(), id.seq as i64], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, Vec<u8>>(2)?,
            r.get::<_, i64>(3)?,
            r.get::<_, i64>(4)?,
            r.get::<_, Vec<u8>>(5)?,
            r.get::<_, i64>(6)? != 0,
            r.get::<_, Option<String>>(7)?,
            r.get::<_, Option<i64>>(8)?,
            r.get::<_, i64>(9)?,
        ))
    })
    .optional()
    .map_err(sql)?
    .map(|(w, l, vv, k, s, p, purged, sc, sc_at, pz)| {
        let deps = Vv::read(&mut crate::sync2::codec::Reader::new(&vv)).map_err(|e| e.to_string())?;
        let p = snapshots::unpack_payload(conn, p, sc, sc_at, pz)?;
        Ok(Op {
            id: *id,
            hlc: Hlc { wall: w, logical: l as u32, device: id.device },
            deps: Arc::new(deps),
            kind: k as u16,
            schema: s as u16,
            payload: p.into(),
            purged,
        })
    })
    .transpose()
}

// ---------------------------------------------------------------- 合成写入者不进因果上下文

/// 合成写入者（`sync2:tags:<笔记>`，registers.rs [crate::registers::SYNTHETIC_WRITER_PREFIX]）不进任何因果上下文
/// （BUG-3959）。理由：它的 dot 只属于那条笔记的合成 `tags` 行，而 `tags` 寄存器里永远只有这一行
/// （semantics.rs `refresh_tags_row` 直接改写、删掉别的 `tags` 行，标签走 OR-Set 不经 [land_edit] 的支配裁剪）；
/// 支配只在同一寄存器内判（registers.rs `land` / `resolve`），「与删除并发」本就跳过合成行。所以任何上下文里有没有
/// 它，所有寄存器的胜者、可见败者、冲突与待裁决都不变——留着只会让本设备每条新修改的 ctx 带上整份闭包（一条
/// 笔记一项，实测 15027 项 ≈ 780 KB / 条）。
pub(crate) fn is_synthetic_writer(w: &str) -> bool {
    w.starts_with(crate::registers::SYNTHETIC_WRITER_PREFIX)
}

/// 投影行 / 旧戳里的 ctx（JSON 原形）去掉合成写入者：vv 与 cloud 里删掉这些键，cloud 因此删空就整个去掉（与
/// [Dvv::to_json] 不输出空 cloud 一致），其余逐字不动。没有可去的返回 `None`。迁移（[strip_synthetic_writers]）与
/// 投影（[edit_row]）用同一个函数，所以旧行迁移后与新代码重新投影出来的逐字节相同。
pub(crate) fn strip_synthetic_ctx(ctx: &Value) -> Option<Value> {
    let Value::Object(m) = ctx else { return None };
    let mut out = m.clone();
    let mut changed = false;
    for key in ["vv", "cloud"] {
        if let Some(Value::Object(inner)) = out.get_mut(key) {
            let before = inner.len();
            inner.retain(|k, _| !is_synthetic_writer(k));
            if inner.len() != before {
                changed = true;
                if key == "cloud" && inner.is_empty() {
                    out.remove("cloud");
                }
            }
        }
    }
    changed.then_some(Value::Object(out))
}

/// 外来 / 迁移的修改记录包成操作时的旧上下文原文：先去掉合成写入者（新操作的载荷里不再带它们）。
fn legacy_ctx_json(x: &Value) -> String {
    let empty = json!({"vv": {}});
    let ctx = x.get("ctx").unwrap_or(&empty);
    canonical(&strip_synthetic_ctx(ctx).unwrap_or_else(|| ctx.clone()))
}

/// srs.db v26（BUG-4218）：卡片历史选取改成同一事件的多 ID 副本只算一份、撤销任一份即整组撤销（history.rs
/// `EventKey`）。重放（sync2/replay.rs）按选取结果推进状态、把派生日志的结果写回投影行的 `res`，副本带着生效配置
/// 快照 `sc`（profile 合并照抄整条日志、只换 ID）时，旧规则让副本再推进一次、新规则不推进，后面每条派生日志的 `res`
/// 都可能不同。存量库的这些行是旧规则算的，收段新建的库按新规则算，摘要（digest.rs，比的就是投影行原文）会对不上，
/// 所以升级时把可能带副本的卡按新规则重放一遍，结果与新代码从操作重新投影逐位相同。
///
/// 只处理已启用同步 v2 的 profile（`sync2_self`；没启用的 profile 从不重放、结果就是作者原值）。候选按落库列粗筛：
/// 同卡、同 kind（undo 不成组）、同发生时刻 / 评分 / 是否评分类复习类型 / 来源的日志不止一条——`EventKey` 的这些分量都是列，
/// HLC 与 ankiId 在 JSON 里不参与粗筛，所以候选是带副本的卡的超集；多出来的卡重放一遍也只是写回它本来就该有的值
/// （重放是操作集合的纯函数）。摘要桶由 UPDATE 触发器随行增减。可重放：第二次重放写不出不同的行。返回改了投影行的卡。
pub(crate) fn replay_event_copies(c: &Connection) -> Result<BTreeSet<String>, String> {
    let cards: BTreeSet<String> = c
        .prepare(
            "SELECT DISTINCT srs_idt(card_id) AS card_id FROM (                SELECT card_id FROM srs_review_logs                WHERE kind <> 'undo' AND profile_uid IN (SELECT profile_uid FROM sync2_self)                GROUP BY profile_uid, card_id, kind, occurred_at, rating, review_type IN ('learn', 'review', 'relearn'), origin HAVING COUNT(*) > 1)",
        )
        .map_err(sql)?
        .query_map([], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    replay_cards(c, &cards)
}

/// srs.db v28（BUG-4254）：卡片历史选取把「同一条 Anki revlog 导入到血统里不同卡上」的两份算同一事件（history.rs
/// `EventKey` 对 Anki 来源不比卡）。与 v26 同理：旧规则让第二份再推进一次状态，后面每条派生日志重放写回的 `res`
/// 都可能不同，升级时把可能带这种副本的卡按新规则重放一遍。
///
/// 候选按落库列粗筛：Anki 来源、同 kind / 发生时刻（= revlog id）/ 评分 / 是否评分类复习类型的日志落在不止一张卡上——
/// 是带副本的卡的超集（不在同一血统里的两张卡也会被选中，多重放一遍只是写回它本来就该有的值）。只处理已启用
/// 同步 v2 的 profile（`sync2_self`）。可重放。返回改了投影行的卡。
pub(crate) fn replay_anki_copies(c: &Connection) -> Result<BTreeSet<String>, String> {
    let cards: BTreeSet<String> = c
        .prepare(
            "SELECT DISTINCT srs_idt(l.card_id) AS card_id FROM srs_review_logs l JOIN (\
               SELECT profile_uid, kind, occurred_at, rating, review_type IN ('learn', 'review', 'relearn') AS rt \
               FROM srs_review_logs WHERE origin = 'anki' AND kind <> 'undo' \
               AND profile_uid IN (SELECT profile_uid FROM sync2_self) \
               GROUP BY profile_uid, kind, occurred_at, rating, rt HAVING COUNT(DISTINCT card_id) > 1) d \
             ON l.profile_uid = d.profile_uid AND l.kind = d.kind AND l.occurred_at = d.occurred_at \
             AND l.rating IS d.rating AND (l.review_type IN ('learn', 'review', 'relearn')) = d.rt \
             WHERE l.origin = 'anki'",
        )
        .map_err(sql)?
        .query_map([], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    replay_cards(c, &cards)
}

/// [revoke_copies_of_revoked_events] 补的 undo 的 HLC 写入者（各设备共用：同一条补的 undo 在每台设备上逐字节相同）。
pub(crate) const COPY_REPAIR_WRITER: &str = "repair-event-copy";

/// 补的 undo 的 ID：只由被点名的副本 ID 派生（各设备独立算出同一个 ID）。
pub(crate) fn copy_repair_undo_id(copy: &str) -> Key {
    Key::Uuid(Id::v5(
        &Id::parse(config::SRS_NAMESPACE).expect("ns"),
        &format!("event-copy-revoke/{}", Key::of(copy).text()),
    ))
}

/// srs.db v27（BUG-4218 后续）：给「整组已撤销、但还没被 undo 直接点名」的事件副本各补一条确定性 undo
/// （[crate::history::unnamed_revoked_copies]），让只按 ID 认撤销的旧版本客户端（BUG-4218 之前）经同步也看到这次
/// 事件被撤销——用户在旧客户端上撤销一份副本、另一份还算有效（「撤销没生效」）的那一类分歧从此收敛。
///
/// 补的 undo 逐字段由被点名的副本决定：ID = [copy_repair_undo_id]，HLC = 副本的 `physical:counter` + 固定写入者
/// [COPY_REPAIR_WRITER]（带旧 HLC，投影行原样带回），S(e) = 副本的物理时刻（不钳位），卡 / 笔记 / 发生时刻 / 时间来源 /
/// 时区 / 换日时刻照抄副本，结果为空。所以各设备独立升级写出的是同一条日志、载荷逐字节相同：投影按 ID 只落一份，
/// 两条操作流里的重复由存量重复流收敛（dedup.rs，带旧 HLC 的日志按载荷核对）收掉。
///
/// **只补整组已撤销的组**：在新规则（BUG-4218）下这些副本已随整组撤销，补的 undo 不改变任何选取结果，任何版本都不会
/// 因此多撤销一次真实复习。「同一次复习两份都算有效」的那一类（组里没有任何一份被撤销）**不补**：要让旧客户端只算一份
/// 就得撤销其中一份，而已发布的 BUG-4218 版本（3.3.0）把「组里任何一份被撤销」当整组撤销，补的 undo 会让这些版本上
/// 每一次被合并成两份的复习整条消失。
///
/// 只处理已启用同步 v2 的 profile（`sync2_self`）：别的设备只能经同步看到补的 undo，没启用的 profile 本机新规则已经
/// 只算一份。候选与 v26 同一个粗筛（带副本的卡的超集）。可重放：补过的副本已被点名，第二次什么也不写。返回补的条数。
pub(crate) fn revoke_copies_of_revoked_events(c: &Connection, now: i64) -> Result<usize, String> {
    let rows: Vec<(String, String)> = c
        .prepare(
            "SELECT DISTINCT srs_idt(profile_uid) AS p, srs_idt(card_id) AS card_id FROM srs_review_logs \
             WHERE kind <> 'undo' AND profile_uid IN (SELECT profile_uid FROM sync2_self) \
             GROUP BY profile_uid, card_id, kind, occurred_at, rating, review_type IN ('learn', 'review', 'relearn'), origin HAVING COUNT(*) > 1",
        )
        .map_err(sql)?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut by_profile: std::collections::BTreeMap<String, BTreeSet<String>> = Default::default();
    for (p, card) in rows {
        by_profile.entry(p).or_default().insert(card);
    }
    let mut written = 0usize;
    for (profile, cards) in &by_profile {
        let Some(mut local) = Local::load(c, profile)? else {
            continue;
        };
        let mut groups: BTreeSet<String> = BTreeSet::new();
        for card in cards {
            groups.extend(tails(c, card)?);
        }
        let mut bodies: std::collections::BTreeMap<String, LogBody> = Default::default();
        for tail in &groups {
            let Group { rows, .. } = group_of(c, tail)?;
            let parsed: Vec<crate::history::Log<'_>> = rows
                .iter()
                .map(|(_, j, s, _, _)| crate::history::parse_full(j, *s).map(|p| p.0))
                .collect::<Result<_, _>>()?;
            for i in crate::history::unnamed_revoked_copies(&parsed) {
                let l = &parsed[i];
                let id = copy_repair_undo_id(&l.id);
                if bodies.contains_key(&id.text()) {
                    continue;
                }
                let x: Value = serde_json::from_str(&rows[i].1).map_err(sql)?;
                let note: Option<String> = c
                    .prepare_cached(
                        "SELECT srs_idt(note_id) FROM sync2_log_meta WHERE log_id = srs_id(?1)",
                    )
                    .map_err(sql)?
                    .query_row([&*l.id], |r| r.get(0))
                    .optional()
                    .map_err(sql)?
                    .flatten();
                bodies.insert(
                    id.text(),
                    LogBody {
                        id,
                        card: Key::of(&l.card),
                        note: note.as_deref().map(Key::of),
                        kind: "undo".into(),
                        rating: None,
                        revokes: Some(Key::of(&l.id)),
                        at: l.occurred_at,
                        ts: op::ts_code(x["ts"].as_str().unwrap_or("wall")),
                        origin: "fushi".into(),
                        rtype: "manual".into(),
                        dur: 0,
                        params: None,
                        alg: None,
                        utc_off: x["utcOff"].as_i64().unwrap_or(0),
                        rollover: x["rollover"].as_i64().unwrap_or(4),
                        anki_id: None,
                        fv: 1,
                        intent: Intent::Absolute,
                        res: None,
                        extra: "{\"repairOf\":\"eventCopy\"}".into(),
                        legacy_hlc: Some(format!(
                            "{}:{}:{COPY_REPAIR_WRITER}",
                            l.physical, l.counter
                        )),
                        legacy_server_time: Some(l.physical),
                    },
                );
            }
        }
        if bodies.is_empty() {
            continue;
        }
        let mut applied = applied_vv(c, profile)?;
        // 与本机批量写入（[SrsCore::sync2_apply_local]）同样：依赖向量行在一批里复用，批内记住「没有删除」。
        let mut t = Touched {
            log_no_delete: Some(Default::default()),
            ..Touched::default()
        };
        let mut deps_row: Option<(Vec<u8>, i64)> = None;
        for (_, b) in bodies {
            let b = Body::Log(b);
            let op = append_local_cached(c, &mut local, &mut applied, &b, now, &mut deps_row)?;
            project_body(c, profile, &op, b, now, true, &mut t)?;
            written += 1;
        }
        local.save(c)?;
        replay_touched(c, &t)?;
    }
    Ok(written)
}

/// srs.db v19：去掉存量因果上下文里的合成写入者（[is_synthetic_writer]）——`sync2_legacy.ctx` 与投影行
/// `srs_field_edits` 的 `ctx`。确定性：只是对各设备逐位相同的投影套同一个函数，结果等于新代码从操作重新投影；
/// 操作日志（`sync2_ops`，已上传的载荷）一个字节不动。摘要桶由 UPDATE 触发器随行增减（digest.rs）。可重放：
/// 第二次什么也找不到。返回 `(改了的 legacy 行, 改了的投影行)`。
pub(crate) fn strip_synthetic_writers(c: &Connection) -> Result<(usize, usize), String> {
    // 合成写入者在 ctx 里只会以键 `"sync2:…"` 出现：先按子串筛，再解析确认。
    let needle = format!("\"{}", crate::registers::SYNTHETIC_WRITER_PREFIX);
    let legacy: Vec<(String, Vec<u8>, String)> = c
        .prepare(
            "SELECT srs_idt(profile_uid), device, ctx FROM sync2_legacy WHERE instr(ctx, ?1) > 0",
        )
        .map_err(sql)?
        .query_map([&needle], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut n_legacy = 0;
    for (profile, device, ctx) in legacy {
        let mut d = Dvv::parse(&ctx);
        if d.drop_writers(crate::registers::SYNTHETIC_WRITER_PREFIX) {
            c.execute(
                "UPDATE sync2_legacy SET ctx = ?3 WHERE profile_uid = srs_id(?1) AND device = ?2",
                params![profile, device, d.to_json().to_string()],
            )
            .map_err(sql)?;
            n_legacy += 1;
        }
    }
    let rows: Vec<(String, String)> = c
        .prepare("SELECT srs_idt(id), json FROM srs_field_edits WHERE instr(jslim, ?1) > 0")
        .map_err(sql)?
        .query_map([&needle], |r| Ok((r.get(0)?, r.get(1)?)))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut n_rows = 0;
    for (id, text) in rows {
        let Ok(mut v) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        let Some(ctx) = v.get("ctx").and_then(strip_synthetic_ctx) else {
            continue;
        };
        v["ctx"] = ctx;
        c.prepare_cached(
            // 不能 REPLACE（摘要桶，见 semantics.rs `refresh_tags_row`）：UPDATE 走触发器先减后加。
            "UPDATE srs_field_edits SET jslim = srs_edit_pack(?2, id, profile_uid, entity_kind, entity_id, field_key, writer_id, seq)              WHERE id = srs_id(?1)",
        )
        .map_err(sql)?
        .execute(params![id, canonical(&v)])
        .map_err(sql)?;
        n_rows += 1;
    }
    Ok((n_legacy, n_rows))
}

// ---------------------------------------------------------------- 旧修改记录的因果闭包

/// `L(vv)`：这个版本向量覆盖的操作里，迁移进来的旧修改记录的旧 dot 与旧上下文之并（见 dvv.rs）。
pub(crate) fn legacy_closure(conn: &Connection, profile: &str, vv: &Vv) -> Result<Dvv, String> {
    legacy_closure_with(conn, profile, vv, |d| stored_legacy(conn, profile, d))
}

/// 一台设备的旧修改记录闭包（`sync2_legacy` 一行）：(upto, 闭包)。
pub(crate) fn stored_legacy(
    conn: &Connection,
    profile: &str,
    device: &Id,
) -> Result<Option<(i64, Dvv)>, String> {
    Ok(conn
        .prepare_cached(
            "SELECT upto, ctx FROM sync2_legacy WHERE profile_uid = srs_id(?1) AND device = ?2",
        )
        .map_err(sql)?
        .query_row(params![profile, device.0.to_vec()], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
        })
        .optional()
        .map_err(sql)?
        .map(|(upto, ctx)| (upto, Dvv::parse(&ctx))))
}

#[cfg(test)]
thread_local! {
    static PARTIAL_CLOSURES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// 测试：[legacy_closure_with] 走「部分」分支的累计次数（冷启动探针 bootstrap_probe.rs 的覆盖计数用）。
#[cfg(test)]
pub(crate) fn partial_closures() -> usize {
    PARTIAL_CLOSURES.with(|c| c.get())
}

/// [legacy_closure]，每台设备的 `sync2_legacy` 行由 [row] 给（冷启动探针 bootstrap_probe.rs 的行在内存里；子模块
/// 可见，不对 crate 导出）。
fn legacy_closure_with(
    conn: &Connection,
    profile: &str,
    vv: &Vv,
    mut row: impl FnMut(&Id) -> Result<Option<(i64, Dvv)>, String>,
) -> Result<Dvv, String> {
    let mut out = Dvv::default();
    for (d, &s) in &vv.0 {
        let Some((upto, ctx)) = row(d)? else { continue };
        if s as i64 >= upto {
            out.merge(&ctx);
            continue;
        }
        #[cfg(test)]
        PARTIAL_CLOSURES.with(|c| c.set(c.get() + 1));
        // 只覆盖了这台设备迁移操作的一部分（少见）：逐条并到 s 为止。修改操作的载荷从不剪快照（snapshots.rs 只剪日志），
        // 只可能压缩过。
        // 副本骨架（dedup.rs）带着旧戳，与原文同样并进来。
        let mut stmt = conn
            .prepare_cached("SELECT payload, pz, purged FROM sync2_ops WHERE profile_uid = srs_id(?1) AND device = ?2 AND seq <= ?3 AND kind = ?4")
            .map_err(sql)?;
        let mut q = stmt
            .query(params![
                profile,
                d.0.to_vec(),
                s as i64,
                i64::from(op::KIND_EDIT)
            ])
            .map_err(sql)?;
        while let Some(r) = q.next().map_err(sql)? {
            let p = snapshots::unpack_payload(
                conn,
                r.get(0).map_err(sql)?,
                None,
                None,
                r.get(1).map_err(sql)?,
            )?;
            let body = if r.get::<_, i64>(2).map_err(sql)? != 0 {
                op::skeleton_body(&p)
            } else {
                Body::decode(op::KIND_EDIT, &p)
            };
            let stamp = match body {
                Ok(Body::Edit(EditBody {
                    legacy: Some(l), ..
                }))
                | Ok(Body::Duplicate {
                    legacy: Some(l), ..
                }) => Some(l),
                _ => None,
            };
            if let Some(l) = stamp {
                out.merge(&Dvv::parse(&l.ctx_json));
                if !is_synthetic_writer(&l.writer) {
                    out.add(&l.writer, l.seq);
                }
            }
        }
    }
    // 已上传的旧操作载荷里可能带着合成写入者（BUG-3959 之前包的）：一律不收（[is_synthetic_writer]）。
    out.drop_writers(crate::registers::SYNTHETIC_WRITER_PREFIX);
    Ok(out)
}

fn note_legacy(
    conn: &Connection,
    profile: &str,
    device: &Id,
    seq: u64,
    l: &LegacyStamp,
) -> Result<(), String> {
    let cur: Option<String> = conn
        .prepare_cached(
            "SELECT ctx FROM sync2_legacy WHERE profile_uid = srs_id(?1) AND device = ?2",
        )
        .map_err(sql)?
        .query_row(params![profile, device.0.to_vec()], |r| r.get(0))
        .optional()
        .map_err(sql)?;
    let mut d = cur.map(|c| Dvv::parse(&c)).unwrap_or_default();
    d.merge(&Dvv::parse(&l.ctx_json));
    // 合成写入者不进闭包（[is_synthetic_writer]）：既不记它自己的 dot，也不收旧载荷 ctx 里带着的。
    if !is_synthetic_writer(&l.writer) {
        d.add(&l.writer, l.seq);
    }
    d.drop_writers(crate::registers::SYNTHETIC_WRITER_PREFIX);
    conn.prepare_cached("INSERT OR REPLACE INTO sync2_legacy (profile_uid, device, upto, ctx) VALUES (srs_id(?1), ?2, ?3, ?4)")
        .map_err(sql)?
        .execute(params![profile, device.0.to_vec(), seq as i64, d.to_json().to_string()])
        .map_err(sql)?;
    Ok(())
}

// ---------------------------------------------------------------- 投影

/// 一次投影涉及的东西（交回 Dart 刷新缓存 / 做标记用）。
#[derive(Default, Debug)]
pub(crate) struct Touched {
    /// 真正落进投影的事件的粗粒度摘要（受影响实体 + 修订号增量）。以前这里存每条事件的全文 JSON 原样交回
    /// Dart，一批 8 MiB 的压缩段解开后是几百 MB，跨 isolate 拷一份再在 UI 线程逐条解析，大同步直接卡死 /
    /// OOM；Dart 只拿它做标记和计数，所以内核在这里就把标记算完，只回实体 ID 与几个计数。
    pub marks: Marks,
    /// 被新落的修改记录支配、从投影删掉的修改记录 ID。
    pub dominated: Vec<String>,
    /// 需要重放的卡（新落的日志、血统变化）。牌组配置 / 归属的变化不在这里：派生日志按自己记下的配置快照
    /// 重放（replay.rs 文件头），改配置不追溯改写历史。
    pub cards: BTreeSet<String>,
    /// 可见性 / 内容被冲突扣住、解除、清除改变了的实体 (kind, id)：Dart 侧要刷新它们的缓存。
    pub entities_changed: BTreeSet<(String, String)>,
    /// 这一次被彻底清除的实体 (kind, id)：Dart 侧要通知依赖它们的派生表（RWKV 分数表）。
    pub purged: BTreeSet<(String, String)>,
    pub diagnostics: Vec<String>,
    /// 只在本机写入（[SrsCore::sync2_apply_local]）里打开：这一批里已查过「没有删除操作」的 (种类, 实体)，日志投影
    /// 不再逐条重查（导入一张卡几十条日志，每条都对卡和笔记各问一次）。日志操作不会写删除，批里每投一条非日志
    /// 操作就整个清空，所以记住的「没有」在下一条非日志操作之前一直成立。`None` = 不记（其它入口照旧逐条查）。
    pub log_no_delete: Option<std::collections::HashSet<(&'static str, String)>>,
}

/// 落进投影的事件对 Dart 缓存 / 修订号的影响（规则与 Dart `SrsDbStore` 旧 `_absorbProjection` 逐条解析时
/// 相同：`_markEntity` / `_touchesContent` / `_touchesRwkvScores` / `_noteTypeKeyAffectsCaches`）。
#[derive(Default, Debug)]
pub(crate) struct Marks {
    /// 缓存要刷新的笔记 / 卡 / 笔记类型（类型只记影响缓存行的字段键，见 [note_type_key_affects_caches]）。
    pub notes: BTreeSet<String>,
    pub cards: BTreeSet<String>,
    pub note_types: BTreeSet<String>,
    /// 落进投影的事件数（Dart 修订号的增量）。
    pub landed: u64,
    /// 其中推进内容修订号的（日志与界面状态类修改记录以外）。
    pub content: u64,
    /// 界面状态类修改记录（牌组收起 / 展开、排序位、新卡位置）。
    pub view: u64,
    /// 推进 RWKV 分数表全量刷新的（牌组 / profile 的身份记录与非界面状态修改记录）。
    pub rwkv: u64,
}

impl Marks {
    fn mark(&mut self, kind: EntKind, id: &str, key: Option<&str>) {
        match kind {
            EntKind::Note => {
                self.notes.insert(id.to_owned());
            }
            EntKind::Card => {
                self.cards.insert(id.to_owned());
            }
            EntKind::NoteType => {
                if key.is_none_or(note_type_key_affects_caches) {
                    self.note_types.insert(id.to_owned());
                }
            }
            EntKind::Deck | EntKind::Profile => {}
        }
    }

    /// 一条身份记录落进投影。
    pub(crate) fn entity(&mut self, kind: EntKind, id: &str) {
        self.mark(kind, id, None);
        self.landed += 1;
        self.content += 1;
        if matches!(kind, EntKind::Deck | EntKind::Profile) {
            self.rwkv += 1;
        }
    }

    /// 一条修改记录落进投影。
    pub(crate) fn edit(&mut self, kind: EntKind, id: &str, key: &str) {
        self.mark(kind, id, Some(key));
        self.landed += 1;
        let view = is_view_state(kind, key);
        if view {
            self.view += 1;
        } else {
            self.content += 1;
            if matches!(kind, EntKind::Deck | EntKind::Profile) {
                self.rwkv += 1;
            }
        }
    }

    /// 一条复习日志落进投影。
    pub(crate) fn log(&mut self, card: &str) {
        self.cards.insert(card.to_owned());
        self.landed += 1;
    }

    /// 交回 Dart 的形态：`{"notes":[..],"cards":[..],"noteTypes":[..],"landed":n,"content":n,"view":n,"rwkv":n}`。
    pub(crate) fn to_json(&self) -> Value {
        json!({
            "notes": self.notes,
            "cards": self.cards,
            "noteTypes": self.note_types,
            "landed": self.landed,
            "content": self.content,
            "view": self.view,
            "rwkv": self.rwkv,
        })
    }
}

/// 字段类别是不是界面状态（Dart `srsFieldClassOf` 的 viewState 分支，packages/fushi_srs/lib/src/field_edit.dart）。
pub(crate) fn is_view_state(kind: EntKind, key: &str) -> bool {
    match kind {
        EntKind::Card => key == "newPos",
        EntKind::Deck => key == "collapsed" || key == "position",
        _ => false,
    }
}

/// 笔记类型的这个字段键是否影响笔记 / 卡片缓存行：名字、CSS、字段说明只在渲染 / 编辑时读，媒体别名表
/// （`mediaAliases`）只在卡面渲染与媒体回收时读（回收每轮现读笔记类型视图，不经缓存行）。
pub(crate) fn note_type_key_affects_caches(key: &str) -> bool {
    key != "name" && key != "css" && key != "mediaAliases" && !key.starts_with("fieldDesc/")
}

pub(crate) fn canonical(v: &Value) -> String {
    serde_json::to_string(v).expect("json")
}

/// 日志投影行（Dart `SrsReviewLog.toJson` 的线格式）。结果先放作者原值，重放再改写。
pub(crate) fn log_row(profile: &str, op: &Op, l: &LogBody) -> Value {
    log_json(profile, l, || {
        format!("{}:{}:{}", op.hlc.wall, op.hlc.logical, op.id.device.text())
    })
}

/// 日志投影行的 JSON（[log_row] 与协议 4 的 `store/gen4/cache.rs` 共用）：日志自己没带 HLC 时用 [op_hlc]（操作的 HLC 文本）。
pub(crate) fn log_json(profile: &str, l: &LogBody, op_hlc: impl FnOnce() -> String) -> Value {
    let mut m: Map<String, Value> = match serde_json::from_str::<Value>(&l.extra) {
        Ok(Value::Object(m)) => m,
        _ => Map::new(),
    };
    m.insert("id".into(), json!(l.id.text()));
    m.insert("p".into(), json!(profile));
    m.insert("card".into(), json!(l.card.text()));
    m.insert("kind".into(), json!(l.kind));
    if let Some(r) = l.rating {
        m.insert("rating".into(), json!(r));
    }
    if let Some(r) = &l.revokes {
        m.insert("revokes".into(), json!(r.text()));
    }
    let hlc = l.legacy_hlc.clone().unwrap_or_else(op_hlc);
    m.insert("hlc".into(), json!(hlc));
    m.insert("at".into(), json!(l.at));
    m.insert("ts".into(), json!(op::ts_wire(l.ts)));
    m.insert("origin".into(), json!(l.origin));
    m.insert("rtype".into(), json!(l.rtype));
    if l.dur != 0 {
        m.insert("dur".into(), json!(l.dur));
    }
    if let Some(p) = &l.params {
        m.insert("params".into(), json!(p));
    }
    if let Some(a) = &l.alg {
        m.insert("alg".into(), json!(a));
    }
    m.insert("utcOff".into(), json!(l.utc_off));
    m.insert("rollover".into(), json!(l.rollover));
    if let Some(r) = &l.res {
        if let Ok(v) = serde_json::from_str::<Value>(r) {
            m.insert("res".into(), v);
        }
    }
    if let Some(a) = l.anki_id {
        m.insert("ankiId".into(), json!(a));
    }
    m.insert("fv".into(), json!(l.fv));
    Value::Object(m)
}

/// 修改记录投影行的 ID（与 [edit_row] 的 `id` 相同）：只看 dot，不读旧闭包、不拼 ctx。只要 ID 的地方用它——以前
/// 每收一条修改操作，投影前为取 ID 先整份算一遍 [edit_row]（解析、合并旧修改记录闭包 [legacy_closure]），落地时
/// 再算一遍，收段时同样大小的临时分配翻倍。
pub(crate) fn edit_row_id(op: &Op, e: &EditBody) -> String {
    match &e.legacy {
        Some(l) => crate::registers::edit_id(&l.writer, l.seq),
        None => crate::registers::edit_id(&op.id.device.text(), op.id.seq as i64),
    }
}

/// 修改记录投影行（Dart `SrsFieldEdit.toJson`）。v2 写入：dot = (设备, seq)、ctx = 作者已应用的版本向量
/// 并上旧修改记录闭包；迁移进来的旧记录：原样的旧 dot / 旧 ctx / 旧 HLC。
pub(crate) fn edit_row(
    conn: &Connection,
    profile: &str,
    op: &Op,
    e: &EditBody,
) -> Result<(String, Value), String> {
    edit_row_with(profile, op, e, |vv| legacy_closure(conn, profile, vv))
}

/// [edit_row]，旧修改记录闭包由 [closure] 算（只有 v2 写入用到它；冷启动探针 bootstrap_probe.rs 另给闭包）。
fn edit_row_with(
    profile: &str,
    op: &Op,
    e: &EditBody,
    closure: impl FnOnce(&Vv) -> Result<Dvv, String>,
) -> Result<(String, Value), String> {
    let (writer, seq, ctx, hlc) = match &e.legacy {
        Some(l) => {
            let ctx = serde_json::from_str::<Value>(&l.ctx_json).unwrap_or(json!({"vv": {}}));
            // 旧载荷里的合成写入者不进投影行（[strip_synthetic_ctx]，与 v19 迁移同一个函数）。
            (
                l.writer.clone(),
                l.seq,
                strip_synthetic_ctx(&ctx).unwrap_or(ctx),
                l.hlc.clone(),
            )
        }
        None => {
            let full = op.ctx();
            let mut d = closure(&full)?;
            for (dev, &s) in &full.0 {
                d.raise(&dev.text(), s as i64);
            }
            (
                op.id.device.text(),
                op.id.seq as i64,
                d.to_json(),
                format!("{}:{}:{}", op.hlc.wall, op.hlc.logical, op.id.device.text()),
            )
        }
    };
    let id = crate::registers::edit_id(&writer, seq);
    let mut m = Map::new();
    m.insert("id".into(), json!(id));
    m.insert("p".into(), json!(profile));
    m.insert("k".into(), json!(e.kind.wire()));
    m.insert("e".into(), json!(e.entity.text()));
    m.insert("f".into(), json!(e.key));
    m.insert("w".into(), json!(writer));
    m.insert("s".into(), json!(seq));
    m.insert("ctx".into(), ctx);
    m.insert(
        "v".into(),
        serde_json::from_str::<Value>(&e.value).unwrap_or(Value::Null),
    );
    m.insert("hlc".into(), json!(hlc));
    m.insert("ts".into(), json!(op::ts_wire(e.ts)));
    if e.machine {
        m.insert("m".into(), json!(true));
    }
    Ok((id, Value::Object(m)))
}

fn upsert_server_time(
    conn: &Connection,
    profile: &str,
    id: &str,
    s: Option<i64>,
    now: i64,
) -> Result<(), String> {
    let Some(s) = s else { return Ok(()) };
    conn.prepare_cached(
        "INSERT INTO srs_event_local (event_id, profile_uid, outbox_seq, server_time, received_at) VALUES (srs_id(?1), srs_id(?2), NULL, ?3, ?4) \
         ON CONFLICT(event_id) DO UPDATE SET server_time = MIN(COALESCE(server_time, excluded.server_time), excluded.server_time)",
    )
    .map_err(sql)?
    .execute(params![id, profile, s, now])
    .map_err(sql)?;
    Ok(())
}

/// 牌组配置相关的键（改了要重放该牌组子树里的卡）。
/// 把一条操作落进投影。[project] = false 时只记意图 / 索引 / 闭包（迁移：投影行本来就在）。
pub(crate) fn project(
    conn: &Connection,
    profile: &str,
    op: &Op,
    now: i64,
    project: bool,
    t: &mut Touched,
) -> Result<(), String> {
    let body = op.body().map_err(|e| e.to_string())?;
    project_body(conn, profile, op, body, now, project, t)
}

/// [project]，载荷已解析成 [body]。
pub(crate) fn project_body(
    conn: &Connection,
    profile: &str,
    op: &Op,
    body: Body,
    now: i64,
    project: bool,
    t: &mut Touched,
) -> Result<(), String> {
    match body {
        Body::Entity { kind, id, data } => {
            if project {
                project_entity(conn, profile, kind, &id.text(), &data, t)?;
            }
        }
        Body::Edit(e) => project_edit(conn, profile, op, &e, now, project, t)?,
        Body::Log(l) => project_log(conn, profile, op, &l, now, project, t)?,
        Body::TagOrder { note, tags } => {
            let n = note.text();
            semantics::index(conn, profile, "note", &n, &op.id, "#tag")?;
            if semantics::purged_for(conn, profile, "note", &n, op)? {
                semantics::purge_op(conn, profile, &op.id, Some(&self_device(conn, profile)?))?;
                return Ok(());
            }
            semantics::tag_order(conn, profile, &n, &tags, op)?;
            semantics::refresh_tags_row(conn, profile, &n, t)?;
        }
        Body::TagAdd { note, tag } | Body::TagRemove { note, tag } => {
            let n = note.text();
            semantics::index(conn, profile, "note", &n, &op.id, "#tag")?;
            if semantics::purged_for(conn, profile, "note", &n, op)? {
                semantics::purge_op(conn, profile, &op.id, Some(&self_device(conn, profile)?))?;
                return Ok(());
            }
            if op.kind == op::KIND_TAG_ADD {
                semantics::tag_add(conn, profile, &n, &tag, op)?;
            } else {
                semantics::tag_remove(conn, profile, &n, &tag, op)?;
            }
            semantics::refresh_tags_row(conn, profile, &n, t)?;
            semantics::evaluate_holds(conn, profile, "note", &n, now, t)?;
        }
        Body::Purge { kind, entity } => {
            // 不可信设备的彻底清除先扣住（trust.rs）：本机确认这台设备之前不改写日志、不删投影。
            if trust::hold_purge(conn, profile, op, kind, &entity.text())? {
                return Ok(());
            }
            let own = self_device(conn, profile)?;
            semantics::purge_entity(conn, profile, kind, &entity.text(), op, &own, t)?;
        }
        Body::Checkpoint { name, reason } => {
            conn.prepare_cached(
                "INSERT OR IGNORE INTO sync2_checkpoints (profile_uid, device, seq, wall, name, reason) VALUES (srs_id(?1), ?2, ?3, ?4, ?5, ?6)",
            )
            .map_err(sql)?
            .execute(params![profile, op.id.device.0.to_vec(), op.id.seq as i64, op.hlc.wall, name, reason])
            .map_err(sql)?;
        }
        Body::Media { name, .. } => {
            // 文件名 → 内容：因果优先，真并发才 HLC 大者胜（同一文件名并发绑了两份内容 = 低价值标量，设计 §5.2）。
            let win = mvr::write(conn, profile, &mvr::reg("m", &[&name]), op)?;
            land_media_binding(conn, profile, &name, &win)?;
        }
        Body::MediaAt {
            location,
            flags,
            names,
        } => media::project_media_at(conn, profile, op, &location, flags, &names)?,
        Body::LegacyUnknown { json } => {
            if project {
                let v: Value = serde_json::from_str(&json).unwrap_or(Value::Null);
                let id = v["x"]["id"]
                    .as_str()
                    .map(str::to_owned)
                    .unwrap_or_else(|| json.clone());
                conn.prepare_cached("INSERT OR IGNORE INTO srs_unknown_events (id, profile_uid, json) VALUES (srs_id(?1), srs_id(?2), ?3)")
                    .map_err(sql)?
                    .execute(params![id, profile, json])
                    .map_err(sql)?;
            }
        }
        Body::Dedup { pairs } => {
            let own = self_device(conn, profile)?;
            dedup::apply(conn, profile, &op.id.device, &own, &pairs, now, t)?;
        }
        // 副本骨架（dedup.rs）：原件另有一份，不投影、不进索引；旧修改记录的旧戳照记进闭包（与收到原文的设备相同）。
        Body::Duplicate { legacy, .. } => {
            if let Some(l) = &legacy {
                note_legacy(conn, profile, &op.id.device, op.id.seq, l)?;
            }
        }
        // 不认识的种类 / 已清除的骨架 / 牌组别名：只保存事实，不投影。
        Body::Unknown | Body::Purged | Body::DeckAlias { .. } => {}
    }
    Ok(())
}

/// 媒体绑定投影 `sync2_media` 落到寄存器的当前值 [win]（与投影已有的相同就不写）。
pub(crate) fn land_media_binding(
    conn: &Connection,
    profile: &str,
    name: &str,
    win: &mvr::Write,
) -> Result<(), String> {
    let cur: Option<(i64, i64, Vec<u8>)> = conn
        .prepare_cached("SELECT wall, logical, device FROM sync2_media WHERE profile_uid = srs_id(?1) AND name = ?2")
        .map_err(sql)?
        .query_row(params![profile, name], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .optional()
        .map_err(sql)?;
    if cur.as_ref().is_some_and(|(w, l, d)| {
        (*w, *l, d.as_slice()) == (win.wall, win.logical, &win.id.device.0[..])
    }) {
        return Ok(());
    }
    let Some(Body::Media { sha256, size, .. }) =
        load_op(conn, profile, &win.id)?.and_then(|o| o.body().ok())
    else {
        return Ok(());
    };
    conn.prepare_cached(
        "INSERT OR REPLACE INTO sync2_media (profile_uid, name, sha256, size, wall, logical, device) VALUES (srs_id(?1), ?2, ?3, ?4, ?5, ?6, ?7)",
    )
    .map_err(sql)?
    .execute(params![profile, name, sha256.to_vec(), size as i64, win.wall, win.logical, win.id.device.0.to_vec()])
    .map_err(sql)?;
    Ok(())
}

/// 收到（已应用的）远端操作后推进本机 HLC 并持久化（设计 §3.2：`hlc = max(local, remote) + 1`，+1 在下一次发出时）。[seen] = 这批
/// 远端操作里不超前的最大 HLC；超前（远端 wall 超出本机墙钟 [crate::sync2::hlc::MAX_AHEAD_MS]）的作者在
/// [ahead] 里：照收，`sync2_devices.warning` 打 `clock_ahead`（已有分叉告警的不覆盖），不把本机时钟拽过去。
#[cfg(test)]
pub(crate) fn observe_remote(
    conn: &Connection,
    profile: &str,
    seen: Option<Hlc>,
    ahead: &BTreeSet<Id>,
    now: i64,
) -> Result<(), String> {
    for d in ahead {
        conn.prepare_cached(
            "UPDATE sync2_devices SET warning = 'clock_ahead' WHERE profile_uid = srs_id(?1) AND device = ?2 AND warning IS NULL",
        )
        .map_err(sql)?
        .execute(params![profile, d.0.to_vec()])
        .map_err(sql)?;
    }
    let Some(remote) = seen else { return Ok(()) };
    let row: Option<(Vec<u8>, i64, i64)> = conn
        .prepare_cached(
            "SELECT device, hlc_wall, hlc_logical FROM sync2_self WHERE profile_uid = srs_id(?1)",
        )
        .map_err(sql)?
        .query_row([profile], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .optional()
        .map_err(sql)?;
    let Some((d, w, l)) = row else { return Ok(()) };
    let device = id_of(d)?;
    let mut clock = Clock::new(device);
    clock.last = Hlc {
        wall: w,
        logical: l as u32,
        device,
    };
    // 吸收（取最大）而不是 `observe` 的 +1：收段按任意边界切批时结果相同（下一次 tick 自然更大）。
    clock.absorb(remote, now);
    if (clock.last.wall, i64::from(clock.last.logical)) != (w, l) {
        conn.prepare_cached(
            "UPDATE sync2_self SET hlc_wall = ?2, hlc_logical = ?3 WHERE profile_uid = srs_id(?1)",
        )
        .map_err(sql)?
        .execute(params![
            profile,
            clock.last.wall,
            i64::from(clock.last.logical)
        ])
        .map_err(sql)?;
    }
    Ok(())
}

fn self_device(conn: &Connection, profile: &str) -> Result<Id, String> {
    conn.prepare_cached("SELECT device FROM sync2_self WHERE profile_uid = srs_id(?1)")
        .map_err(sql)?
        .query_row([profile], |r| r.get::<_, Vec<u8>>(0))
        .map_err(sql)
        .and_then(id_of)
}

fn project_entity(
    conn: &Connection,
    profile: &str,
    kind: EntKind,
    idt: &str,
    data: &str,
    t: &mut Touched,
) -> Result<(), String> {
    let d: Value = serde_json::from_str(data).unwrap_or(Value::Null);
    let rec = json!({"id": idt, "p": profile, "k": kind.wire(), "d": d});
    let existing: Option<(String, String)> = conn
        .prepare_cached("SELECT payload_json, kind FROM srs_entities WHERE id = srs_id(?1)")
        .map_err(sql)?
        .query_row([idt], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()
        .map_err(sql)?;
    let write = match existing {
        None => true,
        Some((pj, k)) => {
            let old = json!({"id": idt, "p": profile, "k": k, "d": serde_json::from_str::<Value>(&pj).unwrap_or(Value::Null)});
            if canonical(&old) == canonical(&rec) {
                false
            } else {
                t.diagnostics
                    .push(format!("entity {idt}: same id, different content"));
                canonical(&rec) < canonical(&old)
            }
        }
    };
    if write {
        conn.prepare_cached(
            "INSERT INTO srs_entities (id, profile_uid, kind, payload_json, created_at) VALUES (srs_id(?1), srs_id(?2), ?3, ?4, ?5) \
             ON CONFLICT(id) DO UPDATE SET profile_uid = excluded.profile_uid, kind = excluded.kind, \
             payload_json = excluded.payload_json, created_at = excluded.created_at",
        )
        .map_err(sql)?
        .execute(params![idt, profile, kind.wire(), canonical(&d), d["createdAt"].as_i64().unwrap_or(0)])
        .map_err(sql)?;
        t.marks.entity(kind, idt);
    }
    Ok(())
}

fn project_edit(
    conn: &Connection,
    profile: &str,
    op: &Op,
    e: &EditBody,
    now: i64,
    project: bool,
    t: &mut Touched,
) -> Result<(), String> {
    if let Some(l) = &e.legacy {
        note_legacy(conn, profile, &op.id.device, op.id.seq, l)?;
    }
    project_edit_noted(conn, profile, op, e, now, project, t)
}

/// 修改操作的记账：修改记录 ID → 操作、实体 → 操作索引（移卡另记目标牌组）。
pub(crate) fn index_edit(
    conn: &Connection,
    profile: &str,
    op: &Op,
    e: &EditBody,
    ent: &str,
) -> Result<(), String> {
    let eid = edit_row_id(op, e);
    conn.prepare_cached("INSERT OR REPLACE INTO sync2_edit_ops (edit_id, profile_uid, device, seq) VALUES (srs_id(?1), srs_id(?2), ?3, ?4)")
        .map_err(sql)?
        .execute(params![eid, profile, op.id.device.0.to_vec(), op.id.seq as i64])
        .map_err(sql)?;
    semantics::index(conn, profile, e.kind.wire(), ent, &op.id, &e.key)?;
    if e.kind == EntKind::Card && e.key == "deck" {
        if let Ok(Value::String(d)) = serde_json::from_str::<Value>(&e.value) {
            semantics::index(conn, profile, "deck", &d, &op.id, "#move")?;
        }
    }
    Ok(())
}

/// [project_edit]，旧修改记录闭包已记过（收段通道在追加时记，channel.rs `Append::note_legacy`）。
pub(crate) fn project_edit_noted(
    conn: &Connection,
    profile: &str,
    op: &Op,
    e: &EditBody,
    now: i64,
    project: bool,
    t: &mut Touched,
) -> Result<(), String> {
    // 不可信设备的删除先扣住（trust.rs）：不投影、不进实体 → 操作索引，本机确认这台设备后由 trust::release 放行。
    if project && trust::hold_edit(conn, profile, op, e)? {
        return Ok(());
    }
    let ent = e.entity.text();
    index_edit(conn, profile, op, e, &ent)?;
    // 标签是 OR-Set：整列表的 `tags` 写入（迁移进来的旧记录）按「添加其中每个标签」并入。迁移时也要做：
    // 合成行替换掉旧的 `tags` 行，各设备收到同一批操作后结果相同。
    if e.kind == EntKind::Note && e.key == "tags" {
        // 整列表标签同样是内容：没见过清除的迟到写入当场清除（以前这条分支在清除判断之前，被清除笔记的
        // 标签照样并回来）。
        if project && semantics::purged_for(conn, profile, "note", &ent, op)? {
            semantics::purge_op(conn, profile, &op.id, Some(&self_device(conn, profile)?))?;
            return Ok(());
        }
        if let Ok(Value::Array(xs)) = serde_json::from_str::<Value>(&e.value) {
            let tags: Vec<String> = xs
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect();
            for x in &tags {
                semantics::tag_add(conn, profile, &ent, x, op)?;
            }
            semantics::tag_order(conn, profile, &ent, &tags, op)?;
        }
        semantics::refresh_tags_row(conn, profile, &ent, t)?;
        semantics::evaluate_holds(conn, profile, "note", &ent, now, t)?;
        return Ok(());
    }
    if !project {
        return Ok(());
    }
    if e.key != "deleted" && semantics::purged_for(conn, profile, e.kind.wire(), &ent, op)? {
        semantics::purge_op(conn, profile, &op.id, Some(&self_device(conn, profile)?))?;
        return Ok(());
    }
    if semantics::should_hold(conn, profile, e.kind.wire(), &ent, op)? {
        semantics::evaluate_holds(conn, profile, e.kind.wire(), &ent, now, t)?;
        return Ok(());
    }
    land_edit(
        conn,
        profile,
        op,
        e,
        e.legacy.as_ref().and_then(|l| l.server_time),
        now,
        t,
    )?;
    semantics::evaluate_holds(conn, profile, e.kind.wire(), &ent, now, t)
}

/// 一条修改记录落进投影（与 Dart 旧 `_storeLocalBatch` 同语义：同 ID 已在或被同字段键上现存的记录支配
/// → 不落；落了就删掉被它支配的）。
pub(crate) fn land_edit(
    conn: &Connection,
    profile: &str,
    op: &Op,
    e: &EditBody,
    server: Option<i64>,
    now: i64,
    t: &mut Touched,
) -> Result<(), String> {
    let (eid, row) = edit_row(conn, profile, op, e)?;
    let row_text = canonical(&row);
    let (writer, seq) = (
        row["w"].as_str().unwrap_or_default(),
        row["s"].as_i64().unwrap_or(0),
    );
    let ent = e.entity.text();
    // 现存记录读 `jslim` + 列（store/slim.rs `EDIT_READ`），不经逐行拼回的 `json`：每收一条修改记录都读一遍。
    // 只读同一字段键的（支配只在同一 (种类, 实体, 字段键) 里比，registers.rs `land`）加上同 ID 的那行（「同 ID 已在
    // 就不落」），结果与读整个实体相同。以前读整个实体：一条笔记的每次修改都把它全部字段的正文读出来、拼回再解析，
    // 新设备追赶时随字段数与修改次数放大，是收段投递的大头。
    let existing: Vec<(String, String, Option<i64>, Option<crate::registers::EditCols>)> = conn
        .prepare_cached(
            "SELECT srs_idt(f.id) AS id, l.server_time, f.jslim, f.id, f.profile_uid, f.entity_kind, f.entity_id, f.field_key, f.writer_id, f.seq \
             FROM srs_field_edits f LEFT JOIN srs_event_local l ON l.event_id = f.id \
             WHERE f.entity_kind = ?1 AND f.entity_id = srs_id(?2) AND (f.field_key = ?3 OR f.id = srs_id(?4))",
        )
        .map_err(sql)?
        .query_map(params![e.kind.wire(), ent, e.key, eid], |r| {
            let (j, cols) = crate::store::slim::edit_row(r, 2)?;
            Ok((r.get(0)?, j, r.get(1)?, cols))
        })
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut items: Vec<crate::registers::StoredEdit<'_>> = existing
        .iter()
        .map(|(_, j, s, c)| (j.as_str(), *s, c.as_ref()))
        .collect();
    items.push((&row_text, server, None));
    let (landed, deleted) = crate::registers::land_stored(&items, existing.len())?;
    if landed.first().copied() != Some(true) {
        return Ok(());
    }
    for &d in &deleted[0] {
        let id = &existing[d].0;
        conn.prepare_cached("DELETE FROM srs_field_edits WHERE id = srs_id(?1)")
            .map_err(sql)?
            .execute([id])
            .map_err(sql)?;
        t.dominated.push(id.clone());
    }
    conn.prepare_cached(
        // `jslim`：去掉与列重复的键（store/slim.rs）；拼回用的参数与写进列的值逐个相同。
        "INSERT INTO srs_field_edits (id, profile_uid, entity_kind, entity_id, field_key, writer_id, seq, jslim) \
         VALUES (srs_id(?1), srs_id(?2), ?3, srs_id(?4), ?5, srs_id(?6), ?7, srs_edit_pack(?8, ?1, ?2, ?3, ?4, ?5, ?6, ?7))",
    )
    .map_err(sql)?
    .execute(params![eid, profile, e.kind.wire(), ent, e.key, writer, seq, row_text])
    .map_err(sql)?;
    upsert_server_time(conn, profile, &eid, server, now)?;
    match e.kind {
        // 血统变了：归属组变了，链尾与前身都要重放。
        EntKind::Card if e.key.starts_with("historyFrom/") => {
            t.cards.insert(ent.clone());
            if let Some(p) = e.key.strip_prefix("historyFrom/") {
                t.cards.insert(p.to_owned());
            }
        }
        _ => {}
    }
    t.marks.edit(e.kind, &ent, &e.key);
    Ok(())
}

/// 日志操作的记账：意图、卡 / 笔记 → 操作索引。
pub(crate) fn index_log(
    conn: &Connection,
    profile: &str,
    op: &Op,
    l: &LogBody,
    lid: &str,
    card: &str,
) -> Result<(), String> {
    let (intent, arg) = intent_code(&l.intent);
    conn.prepare_cached(
        "INSERT OR IGNORE INTO sync2_log_meta (log_id, profile_uid, card_id, note_id, intent, arg, device, seq) \
         VALUES (srs_id(?1), srs_id(?2), srs_id(?3), srs_id(?4), ?5, ?6, ?7, ?8)",
    )
    .map_err(sql)?
    .execute(params![lid, profile, card, l.note.as_ref().map(Key::text), intent, arg, op.id.device.0.to_vec(), op.id.seq as i64])
    .map_err(sql)?;
    semantics::index(conn, profile, "card", card, &op.id, "#log")?;
    if let Some(n) = &l.note {
        semantics::index(conn, profile, "note", &n.text(), &op.id, "#log")?;
    }
    Ok(())
}

fn project_log(
    conn: &Connection,
    profile: &str,
    op: &Op,
    l: &LogBody,
    now: i64,
    project: bool,
    t: &mut Touched,
) -> Result<(), String> {
    let lid = l.id.text();
    let card = l.card.text();
    index_log(conn, profile, op, l, &lid, &card)?;
    if !project {
        return Ok(());
    }
    let exists: bool = conn
        .prepare_cached("SELECT 1 FROM srs_review_logs WHERE id = srs_id(?1)")
        .map_err(sql)?
        .exists([&lid])
        .map_err(sql)?;
    if !exists {
        let row = log_row(profile, op, l);
        conn.prepare_cached(
            "INSERT INTO srs_review_logs (id, profile_uid, card_id, kind, rating, occurred_at, review_type, origin, duration_ms, jslim) \
             VALUES (srs_id(?1), srs_id(?2), srs_id(?3), ?4, ?5, ?6, ?7, ?8, ?9, srs_log_pack(?10, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9))",
        )
        .map_err(sql)?
        .execute(params![lid, profile, card, l.kind, l.rating, l.at, l.rtype, l.origin, l.dur, canonical(&row)])
        .map_err(sql)?;
        upsert_server_time(conn, profile, &lid, l.legacy_server_time, now)?;
        t.cards.insert(card.clone());
        t.marks.log(&card);
    } else {
        // 同一条日志又来了一份，而先到的那份是本机自己的操作、来的这份出自 ID 更小的设备：本机流里有别的设备的副本
        // （存量重复流），排一次收敛作业（dedup.rs；已排的不动）。
        let first: Option<Vec<u8>> = conn
            .prepare_cached("SELECT device FROM sync2_log_meta WHERE log_id = srs_id(?1)")
            .map_err(sql)?
            .query_row([&lid], |r| r.get(0))
            .optional()
            .map_err(sql)?;
        let own = self_device(conn, profile)?;
        if first.as_deref() == Some(&own.0[..]) && op.id.device < own {
            dedup::enqueue(conn, profile)?;
        }
    }
    log_holds(conn, profile, "card", &card, now, t)?;
    if let Some(n) = &l.note {
        log_holds(conn, profile, "note", &n.text(), now, t)?;
    }
    Ok(())
}

/// 日志投影后的冲突扣住判定（[semantics::evaluate_holds]），带 [Touched::log_no_delete] 的批内记忆。
fn log_holds(
    conn: &Connection,
    profile: &str,
    kind: &'static str,
    entity: &str,
    now: i64,
    t: &mut Touched,
) -> Result<(), String> {
    let Some(known) = t.log_no_delete.as_mut() else {
        return semantics::evaluate_holds(conn, profile, kind, entity, now, t);
    };
    let key = (kind, entity.to_owned());
    if known.contains(&key) {
        return Ok(());
    }
    if !semantics::any_delete(conn, profile, kind, entity)? {
        known.insert(key);
        return Ok(());
    }
    semantics::evaluate_holds(conn, profile, kind, entity, now, t)
}

pub(crate) fn intent_code(i: &Intent) -> (i64, Option<i64>) {
    match i {
        Intent::Absolute => (0, None),
        Intent::Answer => (1, None),
        Intent::SetDue { due_day } => (2, Some(*due_day)),
        Intent::Reset => (3, None),
        Intent::Reschedule => (4, None),
        Intent::HandOff { to_anki } => (5, Some(i64::from(*to_anki))),
    }
}

pub(crate) fn intent_of(code: i64, arg: Option<i64>) -> Intent {
    match code {
        1 => Intent::Answer,
        2 => Intent::SetDue {
            due_day: arg.unwrap_or(0),
        },
        3 => Intent::Reset,
        4 => Intent::Reschedule,
        5 => Intent::HandOff {
            to_anki: arg == Some(1),
        },
        _ => Intent::Absolute,
    }
}

// ---------------------------------------------------------------- 重放写回

/// 重放受影响的卡：每张卡找到血统的链尾（继承它历史的、没有后继的卡），在链尾的归属组里重放
/// （链尾 + 全部前身的日志一起排），派生日志按各自记下的配置快照算，结果写回投影行。返回日志行被改写的卡。
pub(crate) fn replay_touched(conn: &Connection, t: &Touched) -> Result<BTreeSet<String>, String> {
    replay_cards(conn, &t.cards)
}

/// [cards] 的链尾。
fn tails(conn: &Connection, card: &str) -> Result<Vec<String>, String> {
    tails_with(card, &mut |c| config::successors(conn, c))
}

/// [card] 的链尾（沿「继承了它历史的卡」走到没有后继的卡，防环、最多看 256 张）。[successors] 给一张卡的后继
/// （`historyFrom/<它>` 生效为 true 的卡）。协议 3 的重放驱动与协议 4 的 `store/gen4/cache.rs` 共用这条选取规则。
pub(crate) fn tails_with(
    card: &str,
    successors: &mut dyn FnMut(&str) -> Result<Vec<String>, String>,
) -> Result<Vec<String>, String> {
    let mut out = Vec::new();
    let mut seen = BTreeSet::new();
    let mut stack = vec![card.to_owned()];
    while let Some(c) = stack.pop() {
        if !seen.insert(c.clone()) || seen.len() > 256 {
            continue;
        }
        let s = successors(&c)?;
        if s.is_empty() {
            out.push(c);
        } else {
            stack.extend(s);
        }
    }
    out.sort();
    out.dedup();
    Ok(out)
}

/// 一个归属组的卡：链尾 + 广度优先的全部前身（最多 256 张）。[predecessors] 给一张卡生效的前身（按 UTF-16 序）。
/// 与 [tails_with] 同为协议 3 / 协议 4 共用的选取规则。
pub(crate) fn group_lineage(
    tail: &str,
    predecessors: &mut dyn FnMut(&str) -> Result<Vec<String>, String>,
) -> Result<Vec<String>, String> {
    let mut lineage = vec![tail.to_owned()];
    let mut i = 0;
    while i < lineage.len() && lineage.len() < 256 {
        let c = lineage[i].clone();
        for p in predecessors(&c)? {
            if !lineage.contains(&p) {
                lineage.push(p);
            }
        }
        i += 1;
    }
    Ok(lineage)
}

/// 一个归属组（链尾 + 广度优先的全部前身）的日志行与链尾所属的笔记（日志上记的，没有则取调用方给的）。
/// 笔记只有协议 3 的作答预览（[preview_on]）读，换代后它只在测试构建里编（G7-6）：生产构建不取。
struct Group {
    rows: Vec<(String, String, Option<i64>, Intent, String)>,
    #[cfg(test)]
    note: Option<String>,
}

fn group_of(conn: &Connection, tail: &str) -> Result<Group, String> {
    let tail = &tail.to_owned();
    // 归属组：链尾 + 广度优先的全部前身。
    let lineage = group_lineage(tail, &mut |c| {
        let es = config::edits_of(conn, "card", &[c.to_owned()])?
            .remove(c)
            .unwrap_or_default();
        Ok(config::predecessors(&es))
    })?;
    let mut rows: Vec<(String, String, Option<i64>, Intent, String)> = Vec::new();
    #[cfg(test)]
    let mut note: Option<String> = None;
    for c in &lineage {
        let mut stmt = conn
            .prepare_cached(
                "SELECT srs_idt(l.id) AS id, l.json, e.server_time, m.intent, m.arg, srs_idt(m.note_id) AS note_id FROM srs_review_logs l \
                 LEFT JOIN srs_event_local e ON e.event_id = l.id LEFT JOIN sync2_log_meta m ON m.log_id = l.id \
                 WHERE l.card_id = srs_id(?1)",
            )
            .map_err(sql)?;
        let mut q = stmt.query([c]).map_err(sql)?;
        while let Some(r) = q.next().map_err(sql)? {
            let id: String = r.get(0).map_err(sql)?;
            let json: String = r.get(1).map_err(sql)?;
            let st: Option<i64> = r.get(2).map_err(sql)?;
            let code: Option<i64> = r.get(3).map_err(sql)?;
            let arg: Option<i64> = r.get(4).map_err(sql)?;
            // 笔记取链尾自己日志上记的；链尾还没有日志就取前身的（换笔记类型不换笔记）。
            #[cfg(test)]
            {
                let n: Option<String> = r.get(5).map_err(sql)?;
                if n.is_some() && (note.is_none() || c == tail) {
                    note = n;
                }
            }
            let intent = match code {
                Some(k) => intent_of(k, arg),
                None => infer_intent(&serde_json::from_str(&json).unwrap_or(Value::Null)),
            };
            rows.push((id, json, st, intent, c.clone()));
        }
    }
    Ok(Group {
        rows,
        #[cfg(test)]
        note,
    })
}

pub(crate) fn replay_cards(
    conn: &Connection,
    cards: &BTreeSet<String>,
) -> Result<BTreeSet<String>, String> {
    let p_tails = crate::store::prof::span("replay.tails");
    let mut groups: BTreeSet<String> = BTreeSet::new();
    for c in cards {
        groups.extend(tails(conn, c)?);
    }
    drop(p_tails);
    let mut changed = BTreeSet::new();
    if groups.is_empty() {
        return Ok(changed);
    }
    for tail in &groups {
        let p_group = crate::store::prof::span("replay.group");
        let Group { rows, .. } = group_of(conn, tail)?;
        drop(p_group);
        if rows.is_empty() {
            continue;
        }
        let _p_compute = crate::store::prof::span("replay.compute_write");
        let input: Vec<Row<'_>> = rows
            .iter()
            .map(|(_, j, s, i, _)| Row {
                seed_card: None,
                order_id: None,
                json: j,
                server_time: *s,
                intent: i.clone(),
            })
            .collect();
        let out = replay::replay(&input)?;
        for (k, new) in out.rows.iter().enumerate() {
            if let Some(json) = new {
                conn.prepare_cached("UPDATE srs_review_logs SET jslim = srs_log_pack(?2, id, profile_uid, card_id, kind, rating, occurred_at, review_type, origin, duration_ms) \
                 WHERE id = srs_id(?1)")
                    .map_err(sql)?
                    .execute(params![rows[k].0, json])
                    .map_err(sql)?;
                changed.insert(rows[k].4.clone());
            }
        }
    }
    Ok(changed)
}

// ---------------------------------------------------------------- 本机写入

/// Dart 事件（`SrsEvent.toJson`）→ 操作载荷。修改记录的 dot / ctx / hlc / id 由这里重新分配（不读 Dart 给的）；
/// 日志按作者结果推出意图，结果作为作者原值留在操作里。[note] 是日志卡片所属的笔记（Dart 知道）。
///
/// [stamped]：外来的、已经盖过戳的事件（备份合并、按时间点恢复并入的备份事件）——修改记录**保留**原 dot /
/// 因果上下文 / HLC / S(e)（与迁移同一机制），支配关系照旧成立；当本机新写入并入会把旧值盖在现值上。
pub(crate) fn body_of_event(
    ev: &Value,
    note: Option<&str>,
    stamped: bool,
    server: Option<i64>,
) -> Result<Body, String> {
    if stamped {
        let x = &ev["x"];
        if ev["t"].as_str() == Some("edit") {
            let s = |k: &str| x.get(k).and_then(Value::as_str);
            return Ok(Body::Edit(EditBody {
                kind: EntKind::parse(s("k").unwrap_or_default()).ok_or("unknown entity kind")?,
                entity: Key::of(s("e").ok_or("edit entity")?),
                key: s("f").ok_or("edit key")?.to_owned(),
                value: canonical(x.get("v").unwrap_or(&Value::Null)),
                machine: x.get("m") == Some(&Value::Bool(true)),
                ts: op::ts_code(s("ts").unwrap_or("wall")),
                legacy: Some(LegacyStamp {
                    writer: s("w").ok_or("edit writer")?.to_owned(),
                    seq: x["s"].as_i64().ok_or("edit seq")?,
                    ctx_json: legacy_ctx_json(x),
                    hlc: s("hlc").ok_or("edit hlc")?.to_owned(),
                    server_time: server,
                }),
            }));
        }
        if ev["t"].as_str() == Some("log") {
            return Ok(Body::Log(log_body_of(
                x,
                note,
                x.get("hlc").and_then(Value::as_str).map(str::to_owned),
                server,
            )?));
        }
    }
    let x = &ev["x"];
    let s = |k: &str| x.get(k).and_then(Value::as_str);
    Ok(match ev["t"].as_str() {
        Some("entity") => Body::Entity {
            kind: EntKind::parse(s("k").unwrap_or_default()).ok_or("unknown entity kind")?,
            id: Key::of(s("id").ok_or("entity id")?),
            data: canonical(&x["d"]),
        },
        Some("edit") => Body::Edit(EditBody {
            kind: EntKind::parse(s("k").unwrap_or_default()).ok_or("unknown entity kind")?,
            entity: Key::of(s("e").ok_or("edit entity")?),
            key: s("f").ok_or("edit key")?.to_owned(),
            value: canonical(x.get("v").unwrap_or(&Value::Null)),
            machine: x.get("m") == Some(&Value::Bool(true)),
            ts: op::ts_code(s("ts").unwrap_or("wall")),
            legacy: None,
        }),
        // 日志的排序键是它自带的 HLC（导入的 Anki 复习按原始复习时刻排、撤销排在被撤者之后），原样保留。
        Some("log") => Body::Log(log_body_of(
            x,
            note,
            x.get("hlc").and_then(Value::as_str).map(str::to_owned),
            None,
        )?),
        _ => Body::LegacyUnknown {
            json: canonical(ev),
        },
    })
}

/// 迁移队列：要包成操作的旧行（phase 0 身份记录 / 1 修改记录 / 2 日志 / 3 不认识的事件），`pos` 是确定的包装顺序。
const MIGRATE_QUEUE_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS sync2_migrate_queue (\
     profile_uid UUIDTEXT NOT NULL, pos INTEGER NOT NULL, phase INTEGER NOT NULL, src TEXT NOT NULL, \
     PRIMARY KEY (profile_uid, pos)) WITHOUT ROWID;";

/// `srs_meta` 里「这个 profile 的迁移已开始、队列已排好」的标记键前缀（值 = 开始时刻）。
const MIGRATING_KEY: &str = "sync2_migrating/";

/// 把这一刻已有、**还没有任何设备的操作代表**的旧行按迁移顺序排进队列：身份记录按创建时刻再按 ID；修改记录按旧
/// writer 再按旧 seq（同一旧写入者的记录保持原先后，闭包按序累积）；日志按发生时刻再按 ID；不认识的事件按 ID。
/// 返回排进的条数。
///
/// 「已被代表」逐条判（以前整库判：本库里只要有别的设备的操作就整个不迁，自己独有的旧行永远不进操作日志；本库里
/// 还没有别的设备的操作就整个包一遍，两台设备各迁一遍同一份旧库 = 两条重复的操作流，见 BUG-4011）：
/// - 修改记录：`sync2_edit_ops` 里有这个 ID（迁移出的修改记录投影 ID 由旧 dot 派生，[edit_row_id]，同一条旧记录
///   在哪台设备迁出都是同一个 ID）；合成写入者 `sync2:` 的行是操作投影出来的，从不包；
/// - 日志：`sync2_log_meta` 里有这个 ID；
/// - 身份记录 / 不认识的事件：没有按 ID 的操作索引，扫一遍操作日志里这两种操作（每个实体 / 事件一条，量小）。
fn enqueue_legacy_rows(c: &Connection, profile: &str) -> Result<i64, String> {
    load_known(c, profile)?;
    let phases: [(i64, &str, &str, &str); 4] = [
        // 按 ID 文本排（store/ids.rs：非 UUID 的文本与 BLOB 混排时 SQLite 的顺序不同），包装顺序与旧版本逐条相同。
        (
            0,
            "srs_entities",
            "t.created_at, srs_idt(t.id)",
            "NOT EXISTS (SELECT 1 FROM temp.sync2_migrate_known k WHERE k.phase = 0 AND k.id = t.id)",
        ),
        (
            1,
            "srs_field_edits",
            "srs_idt(t.writer_id), t.seq",
            "srs_idt(t.writer_id) NOT LIKE 'sync2:%' AND NOT EXISTS (SELECT 1 FROM sync2_edit_ops o WHERE o.edit_id = t.id AND o.profile_uid = t.profile_uid)",
        ),
        (
            2,
            "srs_review_logs",
            "t.occurred_at, srs_idt(t.id)",
            "NOT EXISTS (SELECT 1 FROM sync2_log_meta m WHERE m.log_id = t.id AND m.profile_uid = t.profile_uid)",
        ),
        (
            3,
            "srs_unknown_events",
            "srs_idt(t.id)",
            "NOT EXISTS (SELECT 1 FROM temp.sync2_migrate_known k WHERE k.phase = 3 AND k.id = t.id)",
        ),
    ];
    let mut base: i64 = 0;
    for (phase, table, order, fresh) in phases {
        let added = c
            .execute(
                &format!(
                    "INSERT INTO sync2_migrate_queue (profile_uid, pos, phase, src) \
                     SELECT srs_id(?1), ?2 + ROW_NUMBER() OVER (ORDER BY {order}), ?3, srs_idt(t.id) FROM {table} t \
                     WHERE t.profile_uid = srs_id(?1) AND {fresh}"
                ),
                params![profile, base, phase],
            )
            .map_err(sql)?;
        base += added as i64;
    }
    c.execute_batch("DELETE FROM temp.sync2_migrate_known;")
        .map_err(sql)?;
    Ok(base)
}

/// 本 profile 投影里有没有还没被**本 profile** 的操作代表的旧修改记录 / 日志（判据同 [enqueue_legacy_rows] 的
/// 1、2 两段；身份记录与不认识的事件要扫操作日志才判得出，留给 [enqueue_legacy_rows]）。只读，按主键查，不建临时表：
/// 迁移前提核对（`store/gen4/legacy.rs` `preflight`）在只读快照上也调它。
pub(crate) fn has_unrepresented_rows(c: &Connection, profile: &str) -> Result<bool, String> {
    for q in [
        "SELECT 1 FROM srs_field_edits t WHERE t.profile_uid = srs_id(?1) AND srs_idt(t.writer_id) NOT LIKE 'sync2:%'          AND NOT EXISTS (SELECT 1 FROM sync2_edit_ops o WHERE o.edit_id = t.id AND o.profile_uid = t.profile_uid) LIMIT 1",
        "SELECT 1 FROM srs_review_logs t WHERE t.profile_uid = srs_id(?1)          AND NOT EXISTS (SELECT 1 FROM sync2_log_meta m WHERE m.log_id = t.id AND m.profile_uid = t.profile_uid) LIMIT 1",
    ] {
        if c.prepare_cached(q)
            .map_err(sql)?
            .exists([profile])
            .map_err(sql)?
        {
            return Ok(true);
        }
    }
    Ok(false)
}

/// 把本 profile 操作日志里已有的身份记录 / 不认识的事件按 `(phase, id)` 记进 `temp.sync2_migrate_known`（先清空）：
/// 这两种旧行没有按 ID 的操作索引，「已被代表」靠它判（[enqueue_legacy_rows] 排队时、[represented] 每批包装前）。
fn load_known(c: &Connection, profile: &str) -> Result<(), String> {
    c.execute_batch(
        "CREATE TEMP TABLE IF NOT EXISTS sync2_migrate_known (phase INTEGER NOT NULL, id BLOB NOT NULL, PRIMARY KEY (phase, id)) WITHOUT ROWID; \
         DELETE FROM temp.sync2_migrate_known;",
    )
    .map_err(sql)?;
    let mut stmt = c
        .prepare("SELECT kind, payload, pz FROM sync2_ops WHERE profile_uid = srs_id(?1) AND kind IN (?2, ?3) AND purged = 0")
        .map_err(sql)?;
    let mut known = c
        .prepare(
            "INSERT OR IGNORE INTO temp.sync2_migrate_known (phase, id) VALUES (?1, srs_id(?2))",
        )
        .map_err(sql)?;
    let mut q = stmt
        .query(params![
            profile,
            i64::from(op::KIND_ENTITY),
            i64::from(op::KIND_LEGACY_UNKNOWN)
        ])
        .map_err(sql)?;
    while let Some(r) = q.next().map_err(sql)? {
        let kind: i64 = r.get(0).map_err(sql)?;
        let payload = snapshots::unpack_payload(
            c,
            r.get(1).map_err(sql)?,
            None,
            None,
            r.get(2).map_err(sql)?,
        )?;
        let (phase, id) = match Body::decode(kind as u16, &payload) {
            Ok(Body::Entity { id, .. }) => (0, id.text()),
            Ok(Body::LegacyUnknown { json }) => {
                let v: Value = serde_json::from_str(&json).unwrap_or(Value::Null);
                (3, v["x"]["id"].as_str().map(str::to_owned).unwrap_or(json))
            }
            _ => continue,
        };
        known.execute(params![phase, id]).map_err(sql)?;
    }
    Ok(())
}

/// 排着的一条旧行此刻是否已被某台设备的操作代表（判据同 [enqueue_legacy_rows]）。迁移分批进出独占区（Dart
/// `SrsDbStore.migrateLegacy`），批与批之间可能插进收到的操作——别的设备迁出的同一条旧行先到了，这一批就不再包它，
/// 否则又是第二条重复的操作流（BUG-4011）。身份记录 / 不认识的事件查 `temp.sync2_migrate_known`（调用方本批先
/// [load_known]）。
fn represented(c: &Connection, profile: &str, phase: i64, src: &str) -> Result<bool, String> {
    let q = match phase {
        0 => {
            "SELECT 1 FROM temp.sync2_migrate_known WHERE phase = 0 AND id = srs_id(?1) AND ?2 IS NOT NULL"
        }
        1 => "SELECT 1 FROM sync2_edit_ops WHERE edit_id = srs_id(?1) AND profile_uid = srs_id(?2)",
        2 => "SELECT 1 FROM sync2_log_meta WHERE log_id = srs_id(?1) AND profile_uid = srs_id(?2)",
        _ => {
            "SELECT 1 FROM temp.sync2_migrate_known WHERE phase = 3 AND id = srs_id(?1) AND ?2 IS NOT NULL"
        }
    };
    c.prepare_cached(q)
        .map_err(sql)?
        .exists(params![src, profile])
        .map_err(sql)
}

/// 一条排队的旧行 → 操作载荷；行已经不在了（批与批之间本机删掉 / 撤销了它）返回 `None`。
fn legacy_body(c: &Connection, phase: i64, src: &str) -> Result<Option<Body>, String> {
    Ok(match phase {
        0 => {
            let row: Option<(String, String)> = c
                .prepare_cached("SELECT kind, payload_json FROM srs_entities WHERE id = srs_id(?1)")
                .map_err(sql)?
                .query_row([src], |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()
                .map_err(sql)?;
            row.and_then(|(kind, payload)| {
                let kind = EntKind::parse(&kind)?;
                let data =
                    canonical(&serde_json::from_str::<Value>(&payload).unwrap_or(Value::Null));
                Some(Body::Entity {
                    kind,
                    id: Key::of(src),
                    data,
                })
            })
        }
        1 => {
            let row: Option<(String, Option<i64>)> = c
                .prepare_cached(
                    "SELECT f.json, e.server_time FROM srs_field_edits f LEFT JOIN srs_event_local e ON e.event_id = f.id \
                     WHERE f.id = srs_id(?1)",
                )
                .map_err(sql)?
                .query_row([src], |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()
                .map_err(sql)?;
            let Some((json, st)) = row else {
                return Ok(None);
            };
            let x: Value =
                serde_json::from_str(&json).map_err(|e| format!("bad field edit: {e}"))?;
            let s = |k: &str| x.get(k).and_then(Value::as_str);
            let Some(kind) = EntKind::parse(s("k").unwrap_or_default()) else {
                return Ok(None);
            };
            Some(Body::Edit(EditBody {
                kind,
                entity: Key::of(s("e").ok_or("edit entity")?),
                key: s("f").ok_or("edit key")?.to_owned(),
                value: canonical(x.get("v").unwrap_or(&Value::Null)),
                machine: x.get("m") == Some(&Value::Bool(true)),
                ts: op::ts_code(s("ts").unwrap_or("wall")),
                legacy: Some(LegacyStamp {
                    writer: s("w").ok_or("edit writer")?.to_owned(),
                    seq: x["s"].as_i64().ok_or("edit seq")?,
                    ctx_json: legacy_ctx_json(&x),
                    hlc: s("hlc").ok_or("edit hlc")?.to_owned(),
                    server_time: st,
                }),
            }))
        }
        2 => {
            // 笔记 ID 取缓存行（迁移时卡都已物化过）。
            let row: Option<(String, Option<i64>, Option<String>)> = c
                .prepare_cached(
                    "SELECT l.json, e.server_time, srs_idt(cc.note_id) AS note_id FROM srs_review_logs l \
                     LEFT JOIN srs_event_local e ON e.event_id = l.id LEFT JOIN srs_cards_cache cc ON cc.id = l.card_id \
                     WHERE l.id = srs_id(?1)",
                )
                .map_err(sql)?
                .query_row([src], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                .optional()
                .map_err(sql)?;
            let Some((json, st, note)) = row else {
                return Ok(None);
            };
            let x: Value =
                serde_json::from_str(&json).map_err(|e| format!("bad review log: {e}"))?;
            let hlc = x["hlc"].as_str().map(str::to_owned);
            // 旧日志不带配置快照（`sc`）：重放按作者结果照抄，迁移不改任何卡的到期日。
            Some(Body::Log(log_body_of(&x, note.as_deref(), hlc, st)?))
        }
        _ => c
            .prepare_cached("SELECT json FROM srs_unknown_events WHERE id = srs_id(?1)")
            .map_err(sql)?
            .query_row([src], |r| r.get::<_, String>(0))
            .optional()
            .map_err(sql)?
            .map(|json| Body::LegacyUnknown { json }),
    })
}

/// 迁移收尾：本机标成已迁移。
fn finish_migration(
    c: &Connection,
    local: &mut Local,
    profile: &str,
    now: i64,
    ops: u64,
) -> Result<Value, String> {
    local.migrated = true;
    local.save(c)?;
    c.execute(
        "UPDATE sync2_self SET migrated_at = COALESCE(migrated_at, ?2) WHERE profile_uid = srs_id(?1)",
        params![profile, now],
    )
    .map_err(sql)?;
    Ok(json!({"done": true, "ops": ops, "remaining": 0}))
}

/// 把 [l] 所属卡此刻的生效排程配置写进日志的 `sc`（[replay::SNAPSHOT_KEY]）。
fn stamp_config(conn: &Connection, tree: &config::DeckTree, l: &mut LogBody) -> Result<(), String> {
    let note = l.note.as_ref().map(Key::text);
    let deck = config::card_deck(conn, tree, &l.card.text(), note.as_deref())?;
    let mut extra: Map<String, Value> = match serde_json::from_str::<Value>(&l.extra) {
        Ok(Value::Object(m)) => m,
        _ => Map::new(),
    };
    extra.insert(replay::SNAPSHOT_KEY.into(), tree.config(&deck).to_json());
    l.extra = canonical(&Value::Object(extra));
    Ok(())
}

const LOG_KNOWN_KEYS: [&str; 19] = [
    "id", "p", "card", "kind", "rating", "revokes", "hlc", "at", "ts", "origin", "rtype", "dur",
    "params", "alg", "utcOff", "rollover", "res", "ankiId", "fv",
];

pub(crate) fn log_body_of(
    x: &Value,
    note: Option<&str>,
    legacy_hlc: Option<String>,
    server: Option<i64>,
) -> Result<LogBody, String> {
    let s = |k: &str| x.get(k).and_then(Value::as_str);
    let i = |k: &str| x.get(k).and_then(Value::as_i64);
    let extra: Map<String, Value> = x
        .as_object()
        .map(|m| {
            m.iter()
                .filter(|(k, _)| !LOG_KNOWN_KEYS.contains(&k.as_str()))
                .map(|(k, v)| (k.clone(), v.clone()))
                .collect()
        })
        .unwrap_or_default();
    Ok(LogBody {
        id: Key::of(s("id").ok_or("log id")?),
        card: Key::of(s("card").ok_or("log card")?),
        note: note.map(Key::of),
        kind: s("kind").ok_or("log kind")?.to_owned(),
        rating: i("rating"),
        revokes: s("revokes").map(Key::of),
        at: i("at").ok_or("log at")?,
        ts: op::ts_code(s("ts").unwrap_or("wall")),
        origin: s("origin").unwrap_or("fushi").to_owned(),
        rtype: s("rtype").unwrap_or("manual").to_owned(),
        dur: i("dur").unwrap_or(0),
        params: s("params").map(str::to_owned),
        alg: s("alg").map(str::to_owned),
        utc_off: i("utcOff").unwrap_or(0),
        rollover: i("rollover").unwrap_or(4),
        anki_id: i("ankiId"),
        fv: i("fv").unwrap_or(1),
        intent: infer_intent(x),
        res: x.get("res").filter(|v| v.is_object()).map(canonical),
        extra: canonical(&Value::Object(extra)),
        legacy_hlc,
        legacy_server_time: server,
    })
}

/// 追加一条本机操作（分配 seq / HLC / 上下文，推进链），返回操作。
pub(crate) fn append_local(
    conn: &Connection,
    local: &mut Local,
    applied: &mut Vv,
    body: &Body,
    now: i64,
) -> Result<Op, String> {
    append_local_cached(conn, local, applied, body, now, &mut None)
}

/// [append_local]，依赖向量行号按 [deps] 在一批里复用（[insert_op_cached]）。
pub(crate) fn append_local_cached(
    conn: &Connection,
    local: &mut Local,
    applied: &mut Vv,
    body: &Body,
    now: i64,
    deps_row: &mut Option<(Vec<u8>, i64)>,
) -> Result<Op, String> {
    let seq = local.next_seq;
    let mut deps = applied.clone();
    deps.set(local.device, 0);
    let op = Op {
        id: OpId {
            device: local.device,
            seq,
        },
        hlc: local.clock.tick(now),
        deps: Arc::new(deps),
        kind: body.kind(),
        schema: op::SCHEMA,
        payload: body.encode().into(),
        purged: false,
    };
    let chain = chain_next(&local.chain, &op);
    insert_op_cached(conn, &local.profile, &op, &chain, now, deps_row)?;
    // head 的 `minReader` 按本机写过的内容声明（sync2/min_reader.rs）；载荷就是 [body] 的规范编码，不用再解一遍。
    min_reader::raise(
        conn,
        &local.profile,
        crate::sync2::min_reader::min_reader_of_body(body),
    )?;
    local.chain = chain;
    local.next_seq += 1;
    applied.set(local.device, seq);
    Ok(op)
}

/// 本机刚写下的一条字段修改（不含整列表 `tags`：它已展开成 OR-Set 的标签操作）记进命令结果的 `edits`：
/// `[种类, 实体, 字段键, 设备, 序号, 落库的值]`。编辑类撤销据这个 dot 判断之后有没有被别人动过（undo_check.rs）。
fn note_written_edit(out: &mut Vec<Value>, op: &Op, b: &Body) {
    if let Body::Edit(e) = b {
        if e.legacy.is_none() {
            out.push(json!([
                e.kind.wire(),
                e.entity.text(),
                e.key,
                op.id.device.text(),
                op.id.seq,
                serde_json::from_str::<Value>(&e.value).unwrap_or(Value::Null),
            ]));
        }
    }
}

/// [SrsCore::sync2_identity] 的结果。
#[cfg(test)]
fn identity_json(l: &Local) -> Value {
    json!({
        "device": l.device.text(),
        "collection": l.collection.text(),
        "nextSeq": l.next_seq,
        "migrated": l.migrated,
        "name": l.name,
        "public": l.key.public().iter().map(|b| format!("{b:02x}")).collect::<String>(),
    })
}

impl SrsCore {
    /// 本机身份（没有就建）。返回 `{device, collection, nextSeq, migrated, name}`。
    ///
    /// 身份已在（每轮同步、开库都走这里，绝大多数情况）只是一次读：走读连接的快照，不排写锁
    /// （[SrsCore::read_visible]）。只有还没有身份时才进写连接，
    /// 在 SAVEPOINT 里重查一遍再建（两个调用方同时看到「没有」，后进写锁的那个读到先建的那份，不会建两份）。
    #[cfg(test)]
    pub fn sync2_identity(&self, profile: &str, now: i64) -> Result<Value, String> {
        if let Some(l) = self.read_visible(|c| Local::load(c, profile))? {
            return Ok(identity_json(&l));
        }
        let w = self.writer()?;
        in_savepoint(&w, |c| {
            let l = match Local::load(c, profile)? {
                Some(l) => l,
                None => Local::create(c, profile, now)?,
            };
            Ok(identity_json(&l))
        })
    }

    /// 本机写入（设计 §6.2 第 1 步之前：复习立即本地落盘）。[input] 是 JSON 数组，每项
    /// `{"e": <SrsEvent JSON>, "note": <日志卡片的笔记 ID | null>, "intent"?: "answer"}`。返回
    /// `{"marks":{..见 [Marks::to_json]}, "landed":[每项是否落了], "foreign":[被拒绝的输入项下标], "replayed":[...]}`。
    /// 指向别的 profile 实体的输入项不追加、不投影（[ownership]，在 [apply_local_on] 里判），下标在 `foreign` 里交回。
    ///
    /// 不带旧版时钟（[apply_local_on] 的 `legacy` 为 None）：内核自己的测试 / 基准用。宿主的 `apply` 命令走分发器
    /// （store/legacy3 `local_write`），那里必带。
    pub fn sync2_apply_local(
        &self,
        profile: &str,
        now: i64,
        input: &str,
    ) -> Result<String, String> {
        let items = parse_apply_input(input)?;
        let w = self.writer()?;
        in_savepoint(&w, |c| apply_local_on(c, profile, now, &items, None)).map(|v| v.to_string())
    }

    /// 旧库并入（计划 P3.2；拍板 5）：把本 profile 现有的身份记录、修改记录、日志、不认识的事件逐条包成
    /// **本机新身份**的操作（旧修改记录带上旧 dot / 旧上下文 / 旧 HLC / S(e)，因果判定照旧成立）。投影行
    /// 本来就在，只补 ops 与元数据。
    ///
    /// **不改任何一张卡的排程**：迁移来的日志没有配置快照，重放按作者结果照抄（replay.rs 文件头），迁移后也不
    /// 重放。旧投影行（身份记录 / 日志 / 修改记录）原样留着——唯一的改写是旧的整列表 `tags` 行换成等值的
    /// OR-Set 合成行——所以迁移随时中断都不丢旧数据（设计 §13「迁移」）。
    ///
    /// **分批、可续跑**（[limit] 条一批，`None` = 一次做完）：第一批把要包的旧行按确定顺序排进
    /// `sync2_migrate_queue`（只排这一刻已有的行，之后的本机写入本来就是操作），每批在自己的 savepoint 里包一段、
    /// 从队列里删掉、提交；进程被杀 / 关库只丢正在做的那一批，下次打开从队列剩下的接着做。备份快照里带着队列与
    /// 进行中标记：从迁移到一半的快照恢复出来的新身份也接着做完，而不是被「已经有操作了」误判为迁移完成。
    /// 批与批之间写连接是放开的（Dart 每批单独进出独占区，本机评分 / 撤销 / 编辑与收到的操作都可能插进来）：续做的
    /// 批次包装前逐条再判「已被代表」（[represented]），中途收到的别的设备迁出的同一条旧行不再包第二份；中途被本机
    /// 删掉的旧行（[legacy_body] 返回 `None`）跳过。
    /// 返回 `{"done": bool, "ops": 这一批包的条数, "remaining": 队列剩余}`。
    pub fn sync2_migrate(
        &self,
        profile: &str,
        now: i64,
        limit: Option<u64>,
    ) -> Result<Value, String> {
        let w = self.writer()?;
        in_savepoint(&w, |c| {
            let mut local = match Local::load(c, profile)? {
                Some(l) => l,
                None => Local::create(c, profile, now)?,
            };
            // 已迁移过的 profile 也可能有没被本 profile 的操作代表的旧行（BUG-5295：以前「已被代表」的判据不分
            // profile，别的 profile 的操作占着同一个修改记录 / 日志 ID 时这里的旧行就漏包了）。投影里看得见、操作日志
            // 里没有，换代（只认操作日志）会丢掉它们：照样补包。没有就和以前一样什么都不写。
            if local.migrated && !has_unrepresented_rows(c, profile)? {
                return Ok(json!({"done": true, "ops": 0, "remaining": 0}));
            }
            c.execute_batch(MIGRATE_QUEUE_SCHEMA).map_err(sql)?;
            let marker = format!("{MIGRATING_KEY}{profile}");
            let started: bool = c
                .prepare_cached("SELECT 1 FROM srs_meta WHERE key = ?1")
                .map_err(sql)?
                .exists([&marker])
                .map_err(sql)?;
            if !started {
                // 只排还没有任何设备的操作代表的旧行（[enqueue_legacy_rows]）：v2 之后的备份恢复出来的库（本机身份被
                // 快照剥掉、迁移标记随之没了，但投影行全是操作投影出来的）一条都不排，只补标记；先收到了别的设备迁出的
                // 同一份旧库的操作，只包本机独有的那些——不造第二条重复的操作流，也不丢本机独有的旧行。
                if enqueue_legacy_rows(c, profile)? == 0 {
                    return finish_migration(c, &mut local, profile, now, 0);
                }
                c.execute(
                    "INSERT INTO srs_meta (key, value) VALUES (?1, ?2)",
                    params![marker, now.to_string()],
                )
                .map_err(sql)?;
            }
            let mut applied = applied_vv(c, profile)?;
            let mut t = Touched::default();
            let mut n = 0u64;
            let batch: Vec<(i64, i64, String)> = c
                .prepare_cached("SELECT pos, phase, src FROM sync2_migrate_queue WHERE profile_uid = srs_id(?1) ORDER BY pos LIMIT ?2")
                .map_err(sql)?
                .query_map(params![profile, limit.map_or(-1, |l| l.max(1) as i64)], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                .map_err(sql)?
                .collect::<Result<_, _>>()
                .map_err(sql)?;
            // 续做的批次（这一次调用没有刚排队）：上一批之后独占区放开过，可能插进了收到的操作，包装前逐条再判一次
            // 「已被代表」（[represented]）。刚排队的这一批与排队在同一个 savepoint 里，不用再判。
            let recheck = started;
            if recheck && batch.iter().any(|(_, phase, _)| *phase == 0 || *phase == 3) {
                load_known(c, profile)?;
            }
            for (_, phase, src) in &batch {
                if recheck && represented(c, profile, *phase, src)? {
                    continue;
                }
                let Some(body) = legacy_body(c, *phase, src)? else {
                    continue;
                };
                let op = append_local(c, &mut local, &mut applied, &body, now)?;
                if !matches!(body, Body::LegacyUnknown { .. }) {
                    project(c, profile, &op, now, false, &mut t)?;
                }
                n += 1;
            }
            if let Some((last, _, _)) = batch.last() {
                c.prepare_cached(
                    "DELETE FROM sync2_migrate_queue WHERE profile_uid = srs_id(?1) AND pos <= ?2",
                )
                .map_err(sql)?
                .execute(params![profile, last])
                .map_err(sql)?;
            }
            let remaining: i64 = c
                .prepare_cached(
                    "SELECT COUNT(*) FROM sync2_migrate_queue WHERE profile_uid = srs_id(?1)",
                )
                .map_err(sql)?
                .query_row([profile], |r| r.get(0))
                .map_err(sql)?;
            if remaining > 0 {
                local.save(c)?;
                return Ok(json!({"done": false, "ops": n, "remaining": remaining}));
            }
            c.execute("DELETE FROM srs_meta WHERE key = ?1", [&marker])
                .map_err(sql)?;
            finish_migration(c, &mut local, profile, now, n)
        })
    }

    /// 本 profile 操作日志里每条带旧 dot 的修改记录（迁移来的、备份 / 档案合并并入的）的 dot 与 HLC 物理时刻、计数：
    /// `{"writers": {写入者: [seq, wall, logical, seq, wall, logical, ...]}}`。读操作日志而不是投影：被支配、已不在
    /// 投影里的记录也在。档案合并（Dart `srs_profile_merge.dart` `_Writers.alias`）据此判断目标里是否已有同一批记录
    /// （BUG-4011）。已清除内容的操作不算（载荷已剥掉）。
    #[cfg(test)]
    pub fn sync2_legacy_dots(&self, profile: &str) -> Result<Value, String> {
        let r = self.reader()?;
        let mut out: Map<String, Value> = Map::new();
        let mut stmt = r
            .prepare("SELECT payload, pz FROM sync2_ops WHERE profile_uid = srs_id(?1) AND kind = ?2 AND purged = 0")
            .map_err(sql)?;
        let mut q = stmt
            .query(params![profile, i64::from(op::KIND_EDIT)])
            .map_err(sql)?;
        while let Some(row) = q.next().map_err(sql)? {
            let payload = snapshots::unpack_payload(
                &r,
                row.get(0).map_err(sql)?,
                None,
                None,
                row.get(1).map_err(sql)?,
            )?;
            let Ok(Body::Edit(e)) = Body::decode(op::KIND_EDIT, &payload) else {
                continue;
            };
            let Some(l) = e.legacy else { continue };
            let mut parts = l.hlc.splitn(3, ':');
            let (Some(wall), Some(logical)) = (
                parts.next().and_then(|x| x.parse::<i64>().ok()),
                parts.next().and_then(|x| x.parse::<i64>().ok()),
            ) else {
                continue;
            };
            if let Value::Array(a) = out
                .entry(l.writer)
                .or_insert_with(|| Value::Array(Vec::new()))
            {
                a.extend([json!(l.seq), json!(wall), json!(logical)]);
            }
        }
        Ok(json!({"writers": out}))
    }

    /// 追加一批本机内部操作（冲突解决、清除、还原点）：与 [SrsCore::sync2_apply_local] 同一条落库 / 投影 / 重放路径。
    #[cfg(test)]
    pub(crate) fn sync2_append(
        &self,
        profile: &str,
        now: i64,
        bodies: Vec<Body>,
    ) -> Result<Value, String> {
        let w = self.writer()?;
        in_savepoint(&w, |c| append_on(c, profile, now, &bodies))
    }

    /// 冲突中心（设计 §5.3）：待用户定的破坏性并发。每项
    /// `{"id","kind":"delete_edit|delete_review|delete_move","entityKind","entity","by","others","at"}`。
    #[cfg(test)]
    pub fn sync2_conflicts(&self, profile: &str) -> Result<Value, String> {
        let r = self.reader()?;
        let mut stmt = r
            .prepare(
                "SELECT srs_idt(id) AS id, kind, entity_kind, srs_idt(entity) AS entity, device, other_count, at FROM sync2_conflicts \
                 WHERE profile_uid = srs_id(?1) ORDER BY at, id",
            )
            .map_err(sql)?;
        let rows = stmt
            .query_map([profile], |x| {
                Ok(json!({
                    "id": x.get::<_, String>(0)?,
                    "kind": x.get::<_, String>(1)?,
                    "entityKind": x.get::<_, String>(2)?,
                    "entity": x.get::<_, String>(3)?,
                    "by": <[u8; 16]>::try_from(x.get::<_, Vec<u8>>(4)?).map(|a| Id(a).text()).unwrap_or_default(),
                    "others": x.get::<_, i64>(5)?,
                    "at": x.get::<_, i64>(6)?,
                }))
            })
            .map_err(sql)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql)?;
        Ok(Value::Array(rows))
    }

    /// 解决一项冲突：`delete` = 以删除为准（一条因果覆盖并发方的新删除）；`keep` = 保留（一条覆盖删除的恢复）。
    /// 结论是普通操作，同步到各设备后同一冲突不会在别处再冒出来。
    #[cfg(test)]
    pub fn sync2_resolve(
        &self,
        profile: &str,
        conflict: &str,
        delete: bool,
        now: i64,
    ) -> Result<Value, String> {
        let (kind, entity) = self.sync2_conflict_target(profile, conflict)?;
        self.sync2_append(profile, now, resolve_bodies(kind, &entity, delete, now))
    }

    /// 冲突 [conflict] 的实体（[SrsCore::sync2_resolve] 的预读）：在读连接上读已提交的冲突表，写锁外做。命令本身还没写过
    /// 任何东西，读不到「本命令内未提交」的行是对的；冲突行只由投影写入、只在写锁里改，读到的就是写锁里会看到的。
    #[cfg(test)]
    pub(crate) fn sync2_conflict_target(
        &self,
        profile: &str,
        conflict: &str,
    ) -> Result<(EntKind, String), String> {
        let (kind, entity): (String, String) = {
            let r = self.reader()?;
            r.query_row(
                "SELECT entity_kind, srs_idt(entity) AS entity FROM sync2_conflicts WHERE profile_uid = srs_id(?1) AND id = srs_id(?2)",
                params![profile, conflict],
                |x| Ok((x.get(0)?, x.get(1)?)),
            )
            .map_err(|e| format!("no such conflict {conflict}: {e}"))?
        };
        Ok((
            EntKind::parse(&kind).ok_or("bad conflict entity kind")?,
            entity,
        ))
    }

    /// 彻底清除（设计 §10.5）：二次确认由界面做。先删除（保证实体不可见），再追加清除操作。
    #[cfg(test)]
    pub fn sync2_purge(
        &self,
        profile: &str,
        kind: &str,
        entity: &str,
        now: i64,
    ) -> Result<Value, String> {
        self.sync2_append(profile, now, purge_bodies(kind, entity, now)?)
    }

    /// 自动 / 手动还原点（设计 §10.2）。
    #[cfg(test)]
    pub fn sync2_checkpoint(
        &self,
        profile: &str,
        name: &str,
        reason: &str,
        now: i64,
    ) -> Result<Value, String> {
        self.sync2_append(profile, now, checkpoint_bodies(name, reason))
    }

    /// 全量重放一个 profile 的全部卡（参数整体变更、自检用；设计 §3.4 `rebuild_all` 的调度部分）。
    #[cfg(test)]
    pub fn sync2_replay_all(&self, profile: &str) -> Result<Vec<String>, String> {
        let w = self.writer()?;
        in_savepoint(&w, |c| {
            let cards: BTreeSet<String> = c
                .prepare("SELECT DISTINCT srs_idt(card_id) AS card_id FROM srs_review_logs WHERE profile_uid = srs_id(?1)")
                .map_err(sql)?
                .query_map([profile], |r| r.get(0))
                .map_err(sql)?
                .collect::<Result<_, _>>()
                .map_err(sql)?;
            Ok(replay_cards(c, &cards)?.into_iter().collect())
        })
    }
}

/// 设备 ID 文本 → 字节（FFI 入参）。
#[cfg(test)]
pub fn parse_device(s: &str) -> Result<Id, String> {
    Id::parse(s).ok_or_else(|| format!("bad device id {s}"))
}

#[cfg(test)]
mod bootstrap_probe;
#[cfg(test)]
mod dedup_measure;
#[cfg(test)]
mod dedup_probe;
#[cfg(test)]
mod import_apply_bench;
#[cfg(test)]
mod ingest_mem_bench;
#[cfg(test)]
pub(crate) mod mem_bench;
#[cfg(test)]
mod real_folder_bench;
#[cfg(test)]
pub(crate) mod tests;
#[cfg(test)]
mod tests_break;
#[cfg(test)]
mod tests_cache_pending;
#[cfg(test)]
mod tests_causal;
#[cfg(test)]
mod tests_change;
#[cfg(test)]
mod tests_changing;
#[cfg(test)]
mod tests_channel;
#[cfg(test)]
mod tests_copy_migration_bench;
#[cfg(test)]
mod tests_deck_delete;
#[cfg(test)]
mod tests_dedup;
#[cfg(test)]
mod tests_delivery_window;
#[cfg(test)]
mod tests_devices;
#[cfg(test)]
mod tests_digest;
#[cfg(test)]
mod tests_footprint;
#[cfg(test)]
mod tests_former;
#[cfg(test)]
mod tests_head_gap;
#[cfg(test)]
mod tests_heal;
#[cfg(test)]
mod tests_local_write;
#[cfg(test)]
mod tests_merge_notes;
#[cfg(test)]
mod tests_migrate_dedup;
#[cfg(test)]
mod tests_note_fields_if;
#[cfg(test)]
mod tests_ownership;
#[cfg(test)]
mod tests_perf;
#[cfg(test)]
mod tests_replay_pending;
#[cfg(test)]
mod tests_retention;
#[cfg(test)]
mod tests_sched_local;
#[cfg(test)]
mod tests_synthetic_ctx;
#[cfg(test)]
mod tests_trust;
#[cfg(test)]
mod tests_undo_check;

impl SrsCore {
    /// 评分预览（原 Dart `SrsCardOps.preview` 的 v2 实现）：在这张卡的归属组重放到此刻的状态上，用当前牌组配置与
    /// 确定性 FSRS 算四个按钮的结果。[note] = 卡所属笔记（新卡没有日志时据它找牌组）。日界用调用方此刻的口径
    /// （与写进日志的 utcOff / rollover 相同）。
    ///
    /// 只读（牌组树、血统日志、修改记录全是 SELECT，重放与 FSRS 是纯计算）：走读连接的快照，复习时每张卡的
    /// 预览不排在同步投递 / 缓存刷新这类长写后面（[SrsCore::read_visible]）。
    #[cfg(test)]
    pub fn sync2_preview(
        &self,
        profile: &str,
        card: &str,
        note: Option<&str>,
        now: i64,
        utc_off: i64,
        rollover: i64,
    ) -> Result<Value, String> {
        self.read_visible(|c| preview_on(c, profile, card, note, now, utc_off, rollover))
    }
}

/// [SrsCore::sync2_preview] 在连接 [c] 上（调用方负责快照；对拍测试在写连接的 SAVEPOINT 里调）。
#[cfg(test)]
pub(crate) fn preview_on(
    c: &Connection,
    profile: &str,
    card: &str,
    note: Option<&str>,
    now: i64,
    utc_off: i64,
    rollover: i64,
) -> Result<Value, String> {
    let tree = config::DeckTree::load(c, profile)?;
    // 别的 profile 的卡按「没有这张卡」算（ownership.rs）：不读它的笔记与日志，回包与不存在的卡同形。
    let foreign = ownership::foreign(c, profile, EntKind::Card, card)?;
    let note = if foreign { None } else { note };
    // 调用方没给笔记（作答路径不再先读一遍卡片缓存行）：按缓存行补上，结果里交回（落日志时要带上）。
    let looked_up: Option<String> = match note {
        Some(_) => None,
        None if foreign => None,
        None => c
            .prepare_cached(
                "SELECT srs_idt(note_id) AS note_id FROM srs_cards_cache WHERE id = srs_id(?1)",
            )
            .map_err(sql)?
            .query_row([card], |r| r.get(0))
            .optional()
            .map_err(sql)?,
    };
    let note = note.or(looked_up.as_deref());
    let Group {
        rows,
        note: group_note,
    } = if foreign {
        Group {
            rows: Vec::new(),
            note: None,
        }
    } else {
        group_of(c, card)?
    };
    // 组里的日志都没记笔记：取调用方给的（或按缓存行补上的）。
    let group_note = group_note.or_else(|| note.map(str::to_owned));
    let deck = if rows.is_empty() && note.is_none() {
        None
    } else {
        Some(config::card_deck(c, &tree, card, group_note.as_deref())?)
    };
    let input: Vec<Row<'_>> = rows
        .iter()
        .map(|(_, j, s, i, _)| Row {
            seed_card: None,
            order_id: None,
            json: j,
            server_time: *s,
            intent: i.clone(),
        })
        .collect();
    let day = crate::projection::Day {
        utc_offset_min: utc_off,
        rollover_hour: rollover,
    };
    preview_of(&tree, note, deck, &input, card, now, &day)
}

/// 评分预览的结果（[SrsCore::sync2_preview] 的计算与回包，协议 3 与新代 `store/gen4/cmd/preview.rs` 共用）：[deck] =
/// 卡的有效牌组（None = 用默认配置），[rows] = 归属组的全部日志行，[note] 原样交回。
pub(crate) fn preview_of(
    tree: &config::DeckTree,
    note: Option<&str>,
    deck: Option<String>,
    rows: &[Row<'_>],
    card: &str,
    now: i64,
    day: &crate::projection::Day,
) -> Result<Value, String> {
    // 此刻的生效配置：预览的是「现在作答」，作答落库时 `sc` 记下的也是这一份（[stamp_config]）。
    let cfg = match &deck {
        None => crate::sync2::sched::Config::default(),
        Some(d) => tree.config(d),
    };
    let (cur, mem, plan) = replay::preview(rows, &cfg, card, now, day)?;
    let f = crate::sync2::sched::f32_json;
    Ok(json!({
        "note": note,
        "deck": deck,
        "current": cur.to_json(),
        "memoryBefore": mem.map(|m| json!({"s": f(m.s), "d": f(m.d), "sf": f(m.sf)})),
        "plan": plan.iter().map(|s| s.to_json()).collect::<Vec<_>>(),
        // 实际生效的参数（牌组没定参数 = 该算法默认参数；与旧 Dart `schedulingConfig(defaultsOf:)` 同口径，
        // 日志的 `params` 出处哈希按它算）。
        "params": if cfg.params.is_empty() {
            crate::sync2::fsrs_det::Model::defaults(cfg.alg.version()).to_vec()
        } else {
            cfg.params.clone()
        }
        .iter()
        .map(|p| f(*p))
        .collect::<Vec<_>>(),
        "memoryAlgorithm": match cfg.alg {
            crate::sync2::sched::MemAlg::Fsrs6 => "fsrs6",
            crate::sync2::sched::MemAlg::Fsrs7 => "fsrs7",
        },
    }))
}

/// 本机新写的派生日志记下此刻的生效配置（重放按它算，改配置不追溯；replay.rs 文件头）。外来、已盖戳的日志保留它
/// 原有的（旧日志没有 = 按作者结果照抄）。[tree] 是这一批缓存的牌组树：落过非日志操作（可能改了配置 / 归属）就作废重读。
fn stamp_local_config(
    c: &Connection,
    profile: &str,
    body: Body,
    stamped: bool,
    tree: &mut Option<config::DeckTree>,
) -> Result<Body, String> {
    match body {
        Body::Log(mut l) if !stamped && !matches!(l.intent, Intent::Absolute) => {
            if tree.is_none() {
                *tree = Some(config::DeckTree::load(c, profile)?);
            }
            stamp_config(c, tree.as_ref().expect("tree just loaded"), &mut l)?;
            Ok(Body::Log(l))
        }
        other => {
            if !matches!(other, Body::Log(_)) {
                *tree = None;
            }
            Ok(other)
        }
    }
}

/// 标签是 OR-Set：Dart 写的整列表 `tags` 按与当前值的差拆成添加 / 观察删除（再加一条显示顺序）；其余操作原样一条。
fn expand_tags(c: &Connection, profile: &str, body: Body) -> Result<Vec<Body>, String> {
    let e = match &body {
        Body::Edit(e) if e.kind == EntKind::Note && e.key == "tags" && e.legacy.is_none() => e,
        _ => return Ok(vec![body]),
    };
    let note = e.entity.text();
    let cur = semantics::current_tags(c, profile, &note)?;
    let want: Vec<String> = match serde_json::from_str::<Value>(&e.value) {
        Ok(Value::Array(xs)) => xs
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect(),
        _ => Vec::new(),
    };
    let mut out: Vec<Body> = Vec::new();
    for tag in want.iter().filter(|x| !cur.contains(x)) {
        out.push(Body::TagAdd {
            note: e.entity.clone(),
            tag: tag.clone(),
        });
    }
    for tag in cur.iter().filter(|x| !want.contains(x)) {
        out.push(Body::TagRemove {
            note: e.entity.clone(),
            tag: tag.clone(),
        });
    }
    // 显示顺序跟作者这一刻的列表走（只是提示，集合本身由上面的添加 / 观察删除决定）。
    let mut seen = std::collections::BTreeSet::new();
    let order: Vec<String> = want
        .iter()
        .filter(|t| seen.insert((*t).clone()))
        .cloned()
        .collect();
    if order != cur || !out.is_empty() {
        out.push(Body::TagOrder {
            note: e.entity.clone(),
            tags: order,
        });
    }
    Ok(out)
}

/// `apply` 的输入（[SrsCore::sync2_apply_local]）：JSON 数组。在写锁外解析。
pub(crate) fn parse_apply_input(input: &str) -> Result<Vec<Value>, String> {
    serde_json::from_str(input).map_err(|e| format!("bad apply input: {e}"))
}

/// `apply` 的旧版时钟部分（store/legacy_clock.rs；宿主的 `apply` 命令必带，见 store/legacy3 `local_write_body`）。
///
/// 输入项的 `clk` 是这一项对旧版时钟的指令（与以前 Dart `SrsDbStore` 发命令前在内存时钟上做的逐值相同）：
/// - `"r"`：这一项带着来源给的 HLC（导入的日志 / 记录、并入的外来事件）——按收到对端事件的规则推进（先钳位，
///   `S(e)` = 这一项的 `server`，此刻 = [recv_now]）。**整批的 `"r"` 先于任何 `"t"` 做**（Dart 旧 `_receiveAll` 在
///   `_finalize` 之前）。
/// - `"t"`：本机此刻新写的一项——时钟按 [tick_now] 走一步；是日志的话这一步的值就是它的 HLC（写进 `x.hlc`，输入里
///   不带），是修改记录的话只推进时钟（修改记录的 HLC 是操作的，见 [edit_row]）。
/// - 不带：不动时钟（身份记录、不认识的事件）。
pub(crate) struct LegacyApply<'a> {
    /// 宿主的设备 ID（Dart `SrsDbStore.deviceId`）：行里还没有 `writerId` 时拼缺省写入者。
    pub device: &'a str,
    pub recv_now: Option<i64>,
    pub tick_now: Option<i64>,
    /// 回包带 `stamps`（与输入等长）：日志 = 它的 HLC（字符串）；修改记录 = 落库用的投影行（[edit_row]，Dart
    /// `SrsFieldEdit.toJson` 的线格式；标签写入取展开出的最后一条操作的身份，展开为空 = null）；其余 = null。
    pub stamps: bool,
}

/// 一项的 `clk`（见 [LegacyApply]）。
fn clk_of(it: &Value) -> Result<Option<char>, String> {
    match it.get("clk").and_then(Value::as_str) {
        None => Ok(None),
        Some("r") => Ok(Some('r')),
        Some("t") => Ok(Some('t')),
        Some(other) => Err(format!("apply: unknown clk {other}")),
    }
}

/// [SrsCore::sync2_apply_local] 的本体：在调用方持着的写连接、调用方开的 SAVEPOINT 里做（不自己取锁），分发器把它与
/// 缓存刷新、排队、本机状态行合进同一个 SAVEPOINT（store/legacy3 `local_write`）。[legacy]：旧版时钟（见
/// [LegacyApply]）；None 时输入里不得有 `clk`。
///
/// 归属核对在这里（ownership.rs）：所有经这个本体落库的命令——`apply`、`change`、`import_drafts`、`note_fields_if`、
/// `merge_notes`、`deck_delete`——共用同一处判定。指向别的 profile 实体的输入项不追加、不投影，`landed` 记 false、
/// `stamps` 记 null，下标在回包 `foreign` 里交回。旧版时钟照走（那一项的 `clk` 已经在判定之前执行；时钟只往前走，
/// 不落任何行）。
pub(crate) fn apply_local_on(
    c: &Connection,
    profile: &str,
    now: i64,
    items: &[Value],
    legacy: Option<&LegacyApply<'_>>,
) -> Result<Value, String> {
    use crate::store::legacy_clock::{LegacyClock, LegacyHlc};
    let mut clock = match legacy {
        Some(l) => Some(LegacyClock::load(c, profile, l.device)?),
        None => None,
    };
    // 先收：整批带来源 HLC 的项按序推进时钟（事件类别与 Dart 旧 `_receiveAll` 相同：修改记录与日志）。
    for it in items {
        if clk_of(it)? != Some('r') {
            continue;
        }
        let (Some(clock), Some(l)) = (clock.as_mut(), legacy) else {
            return Err("apply: clk without legacyDevice".into());
        };
        let ev = &it["e"];
        if !matches!(ev["t"].as_str(), Some("edit" | "log")) {
            continue;
        }
        let Some(h) = ev["x"].get("hlc").and_then(Value::as_str) else {
            continue;
        };
        clock.receive(
            &LegacyHlc::parse(h)?,
            it["server"].as_i64(),
            l.recv_now.ok_or("apply: missing recvNow")?,
        );
    }
    let want_stamps = legacy.is_some_and(|l| l.stamps);
    let mut stamps: Vec<Value> = Vec::with_capacity(if want_stamps { items.len() } else { 0 });
    let mut local = match Local::load(c, profile)? {
        Some(l) => l,
        None => Local::create(c, profile, now)?,
    };
    let mut applied = applied_vv(c, profile)?;
    let mut t = Touched {
        log_no_delete: Some(Default::default()),
        ..Touched::default()
    };
    let mut deps_row: Option<(Vec<u8>, i64)> = None;
    let mut landed = Vec::with_capacity(items.len());
    let mut edits: Vec<Value> = Vec::new();
    // 指向别的 profile 实体的输入项（下标）：不追加、不投影（ownership.rs）。
    let mut foreign: Vec<usize> = Vec::new();
    let mut owners = ownership::Seen::new();
    // 牌组树（配置快照用）：这一批里落过非日志操作（可能改了配置 / 归属）就重读。
    let mut tree: Option<config::DeckTree> = None;
    for (at, it) in items.iter().enumerate() {
        let stamped = it["stamped"] == Value::Bool(true);
        // 本机此刻新写的一项：时钟走一步；日志的 HLC 就是这一步的值。
        let ticked: Option<Value> = if clk_of(it)? == Some('t') {
            let (Some(clock), Some(l)) = (clock.as_mut(), legacy) else {
                return Err("apply: clk without legacyDevice".into());
            };
            if stamped {
                return Err("apply: a stamped event cannot tick the clock".into());
            }
            let hlc = clock.tick(l.tick_now.ok_or("apply: missing tickNow")?);
            if it["e"]["t"].as_str() == Some("log") {
                let mut ev = it["e"].clone();
                ev["x"]["hlc"] = json!(hlc);
                Some(ev)
            } else {
                None
            }
        } else {
            None
        };
        let body = body_of_event(
            ticked.as_ref().unwrap_or(&it["e"]),
            it["note"].as_str(),
            stamped,
            it["server"].as_i64(),
        )?;
        // 本机作答显式声明意图（Dart `answerAndStudy`），不从日志形状反推；不带的（导入、恢复、并入的旧形态
        // 日志）照旧按 [infer_intent]。手动排程操作走 `sched`（sched_local.rs）。
        let body = match (body, it["intent"].as_str()) {
            (Body::Log(mut l), Some("answer")) => {
                l.intent = Intent::Answer;
                Body::Log(l)
            }
            (_, Some(other)) => return Err(format!("apply: unknown intent {other}")),
            (b, None) => b,
        };
        if ownership::targets_foreign(c, profile, &body, &mut owners)? {
            foreign.push(at);
            landed.push(false);
            if want_stamps {
                stamps.push(Value::Null);
            }
            continue;
        }
        let body = stamp_local_config(c, profile, body, stamped, &mut tree)?;
        let before = t.marks.landed;
        // 戳（见 [LegacyApply::stamps]）：日志的 HLC 现在就有；修改记录的等操作追加出来再取。
        let mut stamp = Value::Null;
        let mut stamp_edit: Option<EditBody> = None;
        if want_stamps {
            match &body {
                Body::Log(l) => stamp = json!(l.legacy_hlc),
                Body::Edit(e) => stamp_edit = Some(e.clone()),
                _ => {}
            }
        }
        let bodies = expand_tags(c, profile, body)?;
        for b in &bodies {
            let op = append_local_cached(c, &mut local, &mut applied, b, now, &mut deps_row)?;
            if let Some(e) = &stamp_edit {
                // 每条都算、留最后一条：普通修改记录只有一条操作；标签写入展开成若干条，取最后一条的身份。
                stamp = edit_row(c, profile, &op, e)?.1;
            }
            if !matches!(b, Body::Log(_)) {
                // 非日志操作可能写下删除：批内「没有删除」的记忆作废（[Touched::log_no_delete]）。
                if let Some(k) = t.log_no_delete.as_mut() {
                    k.clear();
                }
            }
            // 载荷刚由 [b] 编码而来，直接投 [b]，不再把它解码一遍（与 [project] 解出的相同）。
            debug_assert_eq!(op.body().ok().as_ref(), Some(b));
            note_written_edit(&mut edits, &op, b);
            project_body(c, profile, &op, b.clone(), now, true, &mut t)?;
        }
        landed.push(t.marks.landed > before);
        if want_stamps {
            stamps.push(stamp);
        }
    }
    local.save(c)?;
    // 宿主的 `apply` 每次都把旧版时钟写下（没推进、但行里还没有 `hlc` / `writerId` 时也写，见 `LegacyClock::save`）。
    if let Some(clock) = clock.as_mut() {
        clock.save(c, profile)?;
    }
    let replayed = replay_touched(c, &t)?;
    let mut out = json!({
        "marks": t.marks.to_json(),
        "landed": landed,
        "foreign": foreign,
        "replayed": replayed,
        "diagnostics": t.diagnostics,
        "changed": t.entities_changed.iter().map(|(k, e)| json!([k, e])).collect::<Vec<_>>(),
        "purged": t.purged.iter().map(|(k, e)| json!([k, e])).collect::<Vec<_>>(),
        "nextSeq": local.next_seq,
        "edits": edits,
    });
    if want_stamps {
        out["stamps"] = Value::Array(stamps);
    }
    Ok(out)
}

/// `import_drafts`（导入攒的一批草稿：Anki 包、AnkiConnect）：[apply_local_on] 的本体，外加两件以前 Dart 在命令之前
/// 各读一遍库才知道的事，现在与落库在同一笔里判——读与写之间插不进别的写入：
///
/// - 输入项 `init: true` 是「新建实体的初值」（Dart `SrsEditDraft.initial`）：攒批时以为本机还没有这个实体的记录。
///   落库这一刻这个（类别, 实体, 字段键）已经有修改记录（攒批期间同步把对端的同一实体应用进来了——实体 ID 由 guid /
///   全名确定性派生）就不落：它此刻才分配 HLC 与因果上下文，会支配对端的编辑、把用户的新值盖成源里的旧值。不落的项
///   旧版时钟也不走。判据是这一批落库之前的库（同一批里先落的项不算）。
/// - 回包 `existed`：这批身份记录里落库前就已存在的实体 ID（导入据此按实际新建数计数）。
///
/// 其余回包与 `apply` 同形；`landed` 按去掉不落的项之后的顺序。
#[cfg(test)]
pub(crate) fn import_drafts_on(
    c: &Connection,
    profile: &str,
    now: i64,
    items: &mut Vec<Value>,
    legacy: &LegacyApply<'_>,
) -> Result<Value, String> {
    use std::collections::{BTreeMap, HashSet};
    // 「值没变就不写」（`chg`，changing.rs）是 `apply` / `change` 的：导入的草稿攒批时已经按现值筛过或标了 `init`。
    if changing::any(items) {
        return Err("import_drafts: chg items are not accepted".into());
    }
    let entity_ids: Vec<&str> = items
        .iter()
        .filter(|it| it["e"]["t"].as_str() == Some("entity"))
        .filter_map(|it| it["e"]["x"]["id"].as_str())
        .collect();
    let mut existed: Vec<String> = Vec::new();
    for chunk in entity_ids.chunks(400) {
        let marks = vec!["srs_id(?)"; chunk.len()].join(",");
        let mut stmt = c
            .prepare_cached(&format!(
                "SELECT srs_idt(id) AS id FROM srs_entities WHERE id IN ({marks})"
            ))
            .map_err(sql)?;
        let rows = stmt
            .query_map(rusqlite::params_from_iter(chunk.iter()), |r| {
                r.get::<_, String>(0)
            })
            .map_err(sql)?;
        for id in rows {
            existed.push(id.map_err(sql)?);
        }
    }
    existed.sort();
    existed.dedup();
    // 初值项涉及的实体，按类别分组，各自已有修改记录的字段键。
    let is_init =
        |it: &Value| it["init"] == Value::Bool(true) && it["e"]["t"].as_str() == Some("edit");
    let mut by_kind: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for it in items.iter().filter(|it| is_init(it)) {
        let x = &it["e"]["x"];
        if let (Some(k), Some(e)) = (x["k"].as_str(), x["e"].as_str()) {
            by_kind
                .entry(k.to_owned())
                .or_default()
                .insert(e.to_owned());
        }
    }
    let mut authored: HashSet<(String, String, String)> = HashSet::new();
    for (kind, entities) in &by_kind {
        let entities: Vec<&String> = entities.iter().collect();
        for chunk in entities.chunks(400) {
            let marks = vec!["srs_id(?)"; chunk.len()].join(",");
            let mut stmt = c
                .prepare_cached(&format!(
                    "SELECT DISTINCT srs_idt(entity_id) AS e, field_key FROM srs_field_edits                      WHERE profile_uid = srs_id(?) AND entity_kind = ? AND entity_id IN ({marks})"
                ))
                .map_err(sql)?;
            let mut args: Vec<&dyn rusqlite::ToSql> = vec![&profile, kind];
            for e in chunk {
                args.push(*e);
            }
            let mut q = stmt.query(args.as_slice()).map_err(sql)?;
            while let Some(r) = q.next().map_err(sql)? {
                authored.insert((kind.clone(), r.get(0).map_err(sql)?, r.get(1).map_err(sql)?));
            }
        }
    }
    if !authored.is_empty() {
        items.retain(|it| {
            if !is_init(it) {
                return true;
            }
            let x = &it["e"]["x"];
            match (x["k"].as_str(), x["e"].as_str(), x["f"].as_str()) {
                (Some(k), Some(e), Some(f)) => {
                    !authored.contains(&(k.to_owned(), e.to_owned(), f.to_owned()))
                }
                _ => true,
            }
        });
    }
    let mut v = apply_local_on(c, profile, now, items, Some(legacy))?;
    v["existed"] = json!(existed);
    Ok(v)
}

/// [SrsCore::sync2_append] 的本体：在调用方的写连接、调用方开的 SAVEPOINT 里追加并投影（不自己取锁）。
/// 指向别的 profile 实体的操作按「没有这个实体」跳过（ownership.rs；冲突解决、彻底清除都经这里）。
#[cfg(test)]
pub(crate) fn append_on(
    c: &Connection,
    profile: &str,
    now: i64,
    bodies: &[Body],
) -> Result<Value, String> {
    let mut local = match Local::load(c, profile)? {
        Some(l) => l,
        None => Local::create(c, profile, now)?,
    };
    let mut applied = applied_vv(c, profile)?;
    let mut t = Touched::default();
    let mut edits: Vec<Value> = Vec::new();
    let mut owners = ownership::Seen::new();
    for b in bodies {
        // 别的 profile 的实体：按没有这个实体处理，不追加（ownership.rs）。
        if ownership::targets_foreign(c, profile, b, &mut owners)? {
            continue;
        }
        let op = append_local(c, &mut local, &mut applied, b, now)?;
        note_written_edit(&mut edits, &op, b);
        project(c, profile, &op, now, true, &mut t)?;
    }
    local.save(c)?;
    let replayed = replay_touched(c, &t)?;
    Ok(json!({
        "marks": t.marks.to_json(),
        "replayed": replayed,
        "edits": edits,
        "changed": t.entities_changed.iter().map(|(k, e)| json!([k, e])).collect::<Vec<_>>(),
        "purged": t.purged.iter().map(|(k, e)| json!([k, e])).collect::<Vec<_>>(),
    }))
}

/// 解决冲突的结论（[SrsCore::sync2_resolve]）：`delete` = 一条因果覆盖并发方的新删除；否则一条覆盖删除的恢复。
pub(crate) fn resolve_bodies(kind: EntKind, entity: &str, delete: bool, now: i64) -> Vec<Body> {
    let value = if delete { json!(now) } else { Value::Null };
    vec![Body::Edit(EditBody {
        kind,
        entity: Key::of(entity),
        key: "deleted".into(),
        value: canonical(&value),
        machine: false,
        ts: 0,
        legacy: None,
    })]
}

/// 彻底清除（[SrsCore::sync2_purge]）：先删除（保证实体不可见），再追加清除操作。
pub(crate) fn purge_bodies(kind: &str, entity: &str, now: i64) -> Result<Vec<Body>, String> {
    let k = EntKind::parse(kind).ok_or("bad entity kind")?;
    Ok(vec![
        Body::Edit(EditBody {
            kind: k,
            entity: Key::of(entity),
            key: "deleted".into(),
            value: canonical(&json!(now)),
            machine: false,
            ts: 0,
            legacy: None,
        }),
        Body::Purge {
            kind: k,
            entity: Key::of(entity),
        },
    ])
}

/// 还原点（[SrsCore::sync2_checkpoint]）。
pub(crate) fn checkpoint_bodies(name: &str, reason: &str) -> Vec<Body> {
    vec![Body::Checkpoint {
        name: name.to_owned(),
        reason: reason.to_owned(),
    }]
}
