//! 并入时补发被并入集合的作者段（BUG-5908；拍板台 `design-srs-merge-publish-absorbed-ops` 选 a）。
//!
//! # 问题
//!
//! 三处把一个集合 `from` 并进另一个集合 `into`：手动合并进共享库（`cmd/collection_merge.rs` `collection_merge`）、别的
//! 设备跟随合并（同一条命令带 `follow: true`）、迁移带来的半截并入收尾（`cmd/profile_data.rs` `profile_merge_commit`）。
//! 都是丢掉 `from` 的集合、把它的操作作为**外来作者**的操作导入 `into`。`from` 的操作原本只发布在 `from` 自己的位置上
//! （`fushi-srs/<from 的目录>/`）；而 `into` 的同步只发本机在 `into` 里的原生身份写的段（`cmd/sync.rs` `outbox`），
//! 转发只转本机收到过、留了原文的别的设备的段（`cmd/sync_relay.rs`）。只同步 `into` 的设备于是永远读不到 `from` 的
//! 操作，依赖它们的修改——合并时写回的裁决、此后本机在 `into` 里的每一条操作——在那边永远扣住。
//!
//! # 做法
//!
//! 丢 `from` 之前（[collect]，只读，结果在内存里）：
//!
//! 1. 本机在 `from` 里写过的原生日志——当前身份与旧身份（同一把签名钥匙，`cmd/sync_oldroot.rs` `former_identities`）——
//!    从 seq 1 起整条切段（与发件同一个切法 `cmd/sync.rs` `cut`），用 `from` 的身份私钥签成原生段（段头的集合 =
//!    `from` 的集合标识）、包成不封装的中继件 `FRL4`，再签一份 head（代号比本机见过的这台设备的任何 head 都大）。
//!    **私钥随 `from` 的集合一起丢**，所以只能在丢之前签。
//! 2. 别的设备在 `from` 里的段：本机转发缓存里留着原文、凑得齐它最新 head 列的全部段的，连同那份 head 原样带过去；
//!    凑不齐的不带（本机没有原文，也没有它的私钥）——那台设备跟随合并时自己补发，它那边走的是同一个 [collect]。
//!
//! 导入之后（[stash]）存进 `into` 的转发缓存（`relay_segs` 与记下的 head，`gen4_rhead/<into>/<设备>`）、为本机签的段记下
//! 作者签名版本（以后本机清除了其中的操作，要从日志重切这一段，`sync_state.rs` `recut_from_log`），并把这些作者记成
//! **本机负责补发**（[ABSORBED_PREFIX]）：`relay_outbox` 对它们不要求同步着 ≥ 2 个位置（并入来的段一律要往 `into` 的
//! 位置补），`prune` 只在本机记着的每个位置（至少一个）都有了才删。读者那边是现成的：段头写着被并入集合标识的段照收
//! （`receive.rs` 文件头「集合」），被转发的 head 用来认公钥、定要拉的段（`cmd/sync.rs` `plan`）；`Join` 还没收到的
//! 那一轮读者不认这份 head（集合对不上），收下 `Join` 之后的下一轮再认。
//!
//! # 原子性
//!
//! [collect] 不写库；[stash] 与丢 `from`、写 `Join`、导入在调用方的同一个写事务里（分发器的 `BEGIN IMMEDIATE`）：
//! 要么切段、存缓存、丢集合都提交，要么都没发生——`from` 的集合连同私钥原样还在，重做时再切一遍：同一份日志切出同样
//! 的段（切点只取决于日志，`cut` 文件注释），签出同样的段字节（Ed25519 是确定性签名），head 只多一个新的时刻。
//!
//! # 不在这里的
//!
//! 承袭日志（迁移带来的协议 3 设备的槽）不经转发：并进 `into` 之后由 `into` 的承袭上传照常补到位置上（`inherit.rs`，
//! 上传本机持有的、位置上缺的全部承袭日志）。

use std::collections::{BTreeMap, BTreeSet};

use rusqlite::{OptionalExtension, params};
use serde_json::Value;

use super::sync::{HEAD_DERIVE, cut, meta_get, meta_set, seg_cap};
use super::sync_oldroot::former_identities;
use super::sync_relay::{RELAY_PUT_SQL, piece_of, relayable, rhead_key, stored_head, stored_heads};
use crate::gen4::head::Head4;
use crate::gen4::relay::{open_any4, wrap_relay4};
use crate::gen4::segment::{NativeItem, pack_native};
use crate::gen4::{MIN_READER, PROTOCOL};
use crate::store::gen4::derive::Index;
use crate::store::gen4::schema::sql;
use crate::store::gen4::sync_state::AuthorVersion;
use crate::store::gen4::truth::{DEV_NATIVE, Truth};
use crate::sync2::id::Id;
use crate::sync2::keys::DeviceKey;
use crate::sync2::segment::{CHAIN_ZERO, chain_tag};

/// 「本机负责往这个集合的位置补发这位作者」的标记：`gen4_absorbed/<集合号>/<设备>`（值无意义）。丢集合时随
/// `discard.rs` 的 `META_COL_PREFIXES` 一起删。
pub(crate) const ABSORBED_PREFIX: &str = "gen4_absorbed/";

fn absorbed_key(col: i64, device: &Id) -> String {
    format!("{ABSORBED_PREFIX}{col}/{}", device.text())
}

/// 作者 [device] 的段由本机负责补发到集合 [col] 的位置（[stash] 记的）。
pub(crate) fn absorbed(t: &Truth<'_>, col: i64, device: &Id) -> Result<bool, String> {
    Ok(meta_get(t, &absorbed_key(col, device))?.is_some())
}

/// 一台设备在某个集合的各位置上见过的最大 head 代号（`loc_heads` 主键前缀 `col` 之后按设备过滤；行数 = 位置数 ×
/// 设备数，很少）。
pub(crate) const LOC_HEAD_GEN_SQL: &str =
    "SELECT MAX(gen) FROM loc_heads WHERE col = ?1 AND device = ?2";

/// 本机各进度身份的已传水位（`srs_meta` 主键区间 `gen4_out/<col>/`）：本机身份在各位置上写过的 head 代号。
pub(crate) const OUT_RANGE_SQL: &str = "SELECT value FROM srs_meta WHERE key >= ?1 AND key < ?2";

/// 要带进 `into` 的一位作者：签好的 head（原文）与它列的全部段（不封装的中继件 / 重切件）。
pub(crate) struct Author {
    head: Head4,
    text: String,
    /// (first, last, 链尾标签, 件)。
    pieces: Vec<(u64, u64, String, Vec<u8>)>,
    /// 本机签的段的作者签名版本（别的作者的已随导入流过来，`import.rs`）。
    versions: Vec<AuthorVersion>,
}

/// [collect] 的结果：丢 `from` 之前切好、签好的全部作者。
pub(crate) struct Absorbed {
    authors: Vec<Author>,
}

/// 丢集合 [src] 之前调（模块文件头「做法」）：切好、签好要补发到并入方 [into]（还没有集合 = None）的位置上的作者段。
/// 只读。
pub(crate) fn collect(
    t: &Truth<'_>,
    src: i64,
    into: Option<i64>,
    now: i64,
) -> Result<Absorbed, String> {
    let binding = t
        .binding(src)?
        .ok_or_else(|| format!("absorb: no collection {src}"))?;
    let mut authors = Vec::new();
    let mut own: BTreeSet<Id> = BTreeSet::new();
    if let Some(me) = t.self_identity(src)? {
        let natives: BTreeMap<Id, u64> = t
            .devices(src)?
            .into_iter()
            .filter(|d| d.kind == Some(DEV_NATIVE))
            .map(|d| (d.id, d.last))
            .collect();
        let mut ids = vec![me.device];
        ids.extend(former_identities(t, src)?);
        let ack = t.applied(src)?;
        let digest = Index::new(t, src).digest()?;
        let name = super::writes_local::self_name(t, src)?;
        for device in ids {
            own.insert(device);
            let last = natives.get(&device).copied().unwrap_or(0);
            if last == 0 {
                continue;
            }
            let draft = Head4 {
                gen: next_gen(t, src, into, &device)?,
                protocol: PROTOCOL,
                min_reader: MIN_READER,
                collection: binding.collection,
                device,
                public: me.public(),
                seq: last,
                chain: CHAIN_ZERO,
                segs: Vec::new(),
                ack: ack.clone(),
                digest: digest.clone(),
                at_ms: now,
                name: name.clone(),
                loc: String::new(),
                seal: String::new(),
                derive: HEAD_DERIVE,
                prev: if device == me.device {
                    me.prev.clone()
                } else {
                    None
                },
                ext: None,
                extra: BTreeMap::new(),
            };
            authors.push(own_author(t, src, draft, &me.key())?);
        }
    }
    // 别的设备：本机留着它最新 head 列的全部段的原文，才带过去（凑不齐的由它自己跟随合并时补发）。
    'others: for (device, h) in stored_heads(t, src)? {
        if own.contains(&device) || !relayable(t, src, &device)? {
            continue;
        }
        let Some(text) = meta_get(t, &rhead_key(src, &device))? else {
            continue;
        };
        let mut pieces = Vec::with_capacity(h.segs.len());
        for (a, b, tag) in &h.segs {
            match piece_of(t, src, &device, (*a, *b, tag))? {
                Some(p) => pieces.push((*a, *b, tag.clone(), p)),
                None => continue 'others,
            }
        }
        authors.push(Author {
            head: h,
            text,
            pieces,
            versions: Vec::new(),
        });
    }
    Ok(Absorbed { authors })
}

/// 本机身份（或旧身份）[draft].device 在集合 [src] 里的整条原生日志：切段、用 [key] 签成原生段、包成中继件，填好
/// [draft] 的段清单与链尾、签 head。
fn own_author(
    t: &Truth<'_>,
    src: i64,
    mut draft: Head4,
    key: &DeviceKey,
) -> Result<Author, String> {
    let device = draft.device;
    let public = draft.public;
    let mut pieces = Vec::new();
    let mut versions = Vec::new();
    for p in cut(
        t,
        src,
        &device,
        1,
        CHAIN_ZERO,
        draft.seq,
        seg_cap(),
        u64::MAX,
    )? {
        let (header, bytes) = pack_native(
            draft.collection,
            device,
            p.first,
            &p.items,
            p.prev_chain,
            key,
            None,
        )?;
        let unreadable =
            |e| format!("absorb: a segment just signed for {device} is unreadable: {e:?}");
        let sig = open_any4(&bytes, &public, None)
            .map_err(unreadable)?
            .author_sig();
        let piece = wrap_relay4(&bytes, &public, None, None).map_err(unreadable)?;
        let mut voids = Vec::new();
        let mut seq = p.first;
        for item in &p.items {
            if let NativeItem::Void { count, chain_after } = item {
                voids.push((seq, *count, *chain_after));
            }
            seq += item.span();
        }
        let tag = chain_tag(&header.last_chain);
        draft.chain = header.last_chain;
        draft.segs.push((p.first, p.last, tag.clone()));
        pieces.push((p.first, p.last, tag, piece));
        versions.push(AuthorVersion { header, sig, voids });
    }
    if draft.segs.last().map(|s| s.1) != Some(draft.seq) {
        return Err(format!(
            "absorb: the log of {device} did not cut up to its end {}",
            draft.seq
        ));
    }
    let text = String::from_utf8(draft.encode(key)?)
        .map_err(|_| format!("absorb: the head of {device} is not UTF-8"))?;
    Ok(Author {
        head: draft,
        text,
        pieces,
        versions,
    })
}

/// 这台设备下一份 head 的代号：比本机见过的它的任何 head 都大——[src] / [into] 各位置上的（`loc_heads`）、[src] 里
/// 本机身份写过的（已传水位）、[into] 里已经记下的被转发 head。
fn next_gen(t: &Truth<'_>, src: i64, into: Option<i64>, device: &Id) -> Result<u64, String> {
    let mut gen = 0u64;
    for col in std::iter::once(src).chain(into) {
        let at: Option<i64> = t
            .conn()
            .prepare_cached(LOC_HEAD_GEN_SQL)
            .map_err(sql)?
            .query_row(params![col, &device.0[..]], |r| r.get(0))
            .optional()
            .map_err(sql)?
            .flatten();
        gen = gen.max(at.map_or(0, |g| g.max(0) as u64));
        if let Some(h) = stored_head(t, col, device)? {
            gen = gen.max(h.gen);
        }
    }
    let (lo, hi) = (format!("gen4_out/{src}/"), format!("gen4_out/{src}0"));
    let outs: Vec<String> = {
        let mut stmt = t.conn().prepare_cached(OUT_RANGE_SQL).map_err(sql)?;
        let rows = stmt.query_map(params![lo, hi], |r| r.get(0)).map_err(sql)?;
        rows.collect::<rusqlite::Result<_>>().map_err(sql)?
    };
    for s in outs {
        let Ok(v) = serde_json::from_str::<Value>(&s) else {
            continue;
        };
        if v["device"].as_str() == Some(device.text().as_str()) {
            gen = gen.max(v["gen"].as_u64().unwrap_or(0));
        }
    }
    Ok(gen + 1)
}

/// 导入之后调（调用方同一个写事务）：把 [absorbed] 存进集合 [into] 的转发缓存，记作者签名版本，把作者记成本机负责
/// 补发。[into] 里已经记着同一台设备更新的 head（别的设备先转发过来了）时 head 不倒退，段照存。返回存进去的作者数。
pub(crate) fn stash(t: &Truth<'_>, into: i64, absorbed: Absorbed) -> Result<usize, String> {
    let n = absorbed.authors.len();
    for a in absorbed.authors {
        let device = a.head.device;
        if stored_head(t, into, &device)?.is_none_or(|old| old.gen < a.head.gen) {
            meta_set(t, &rhead_key(into, &device), &a.text)?;
        }
        t.write(|| {
            let mut stmt = t.conn().prepare_cached(RELAY_PUT_SQL).map_err(sql)?;
            for (first, last, tag, piece) in &a.pieces {
                let first = i64::try_from(*first).map_err(|_| "absorb: seq out of range")?;
                let last = i64::try_from(*last).map_err(|_| "absorb: seq out of range")?;
                stmt.execute(params![into, &device.0[..], first, last, tag, piece])
                    .map_err(sql)?;
            }
            Ok(())
        })?;
        for v in &a.versions {
            t.note_author_version(into, v)?;
        }
        meta_set(t, &absorbed_key(into, &device), "1")?;
    }
    Ok(n)
}
