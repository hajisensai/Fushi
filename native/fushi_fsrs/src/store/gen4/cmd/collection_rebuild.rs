//! 复习库安全重建（拍板 pr5320-ask / pr5320-ask2）：从一个 profile **此刻生效的内容**另建一个干净的集合，在各个启用的
//! 位置上回读核对通过之后才切换过去。用在「别的设备误删 / 误清除被本机扣住、想要一份不带那段历史的库」这类场景。
//!
//! | 命令 | 读 / 写 | 做什么 |
//! |---|---|---|
//! | `collection_rebuild_begin {profile, now}` | 读快照 + 许多小写事务 | 没有暂存集合就建；有就把原库之后的变化补进去；核对两边内容相同 |
//! | `collection_rebuild_sign {profile, body}` | 读 | 用本机在现在这个集合里的钥匙签一份清单 |
//! | `collection_rebuild_offer {profile, body, key, sig}` | 读 | 清单验不验得过、签它的人本机信不信 |
//! | `collection_rebuild_receive {profile, now, body, key, sig}` | 一个写事务 | 绑一个空的暂存集合，去收别的设备重建好的那一份 |
//! | `collection_rebuild_probe {profile, now, collection, dir, trust}` | 一个写事务 | 空的临时库绑到一个集合上，信任照给的（宿主回读核对用） |
//! | `collection_rebuild_state {profile}` | 读快照 | 暂存集合、保留的旧集合、被取代的集合 |
//! | `collection_content {profile}` | 读快照 | 内容摘要与规模（跨集合、跨设备可比） |
//! | `collection_rebuild_check {profile, verified, reviewed?}` | 读快照 | 切换前的两道核对，过了给一个 `token` |
//! | `collection_rebuild_switch {profile, now, verified, reviewed?, token?}` | 一个写事务 | 核对之后把 profile 换绑到暂存集合，旧集合原样保留 |
//! | `collection_rebuild_abort {profile}` | 一个写事务 | 丢掉暂存集合 |
//! | `collection_rebuild_revert {profile, collection, now, reviewed?}` | 一个写事务 | 换回保留着的旧集合 |
//! | `collection_rebuild_clear {profile, collection, now, reviewed}` | 一个写事务 | 保留着的集合里等用户决定的那几条，照现在的库清掉 |
//! | `collection_rebuild_discard {profile, collections}` | 一个写事务 | 用户确认后删掉点名的那几份保留着的旧集合 |
//! | `collection_rebuild_sweep` | 许多小写事务 | 接着删上一次没删完的（见「丢掉一份集合」） |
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
//! # 不挡作答
//!
//! 大库摊一遍内容、写一份新集合要几十秒到几分钟，复习照常进行，所以都不在写锁里做：比较在读连接的一个快照里算，两侧的内容摊在
//! 命令自己的临时库里（[Items]）；写入切成一个个 [SLICE_MS] 左右的小事务，每个事务之间放开写锁。期间原库变了，下一轮比较看得见、
//! 再补（[begin]）。建到一半的暂存集合在来历里记着 `filling`：进程没了，下次从差额接着建，时刻的取法不变。
//!
//! 快照之后原库里可能又有内容被彻底清除（本机的，或同步进来的别的设备的）。每个集合有一个抹除计数（`scrub.rs` [scrub::erasures]）：
//! 每段写入先在自己的事务里看计数还是不是快照时的，变了就一条都不写、回去重新比较（[fill]）。来历里也记着暂存集合的内容是从计数
//! 几的原库来的（`erasures`）：之后原库抹过东西、而暂存集合没有跟着抹（[purge_kept]），它的历史里就可能还有原文，只能丢掉重建，
//! 核对与切换也都不放行（[Staged::current]）。
//!
//! 切换前的核对也在快照里算（[check]），给出的 `token` 是两个集合当时的状态（[token_of]：语义摘要、版本向量、扣住的操作、派生层
//! 配置）；[switch] 在写事务里只重算 `token`，没变就等于刚核对过，变了就是 `stale`、什么都不改。
//!
//! # 丢掉一份集合
//!
//! 取消、换回、改收别的设备那份、删保留的旧库、删 profile 都要丢掉整份集合，几万条日志一个事务删要占写锁几秒。所以分两步：命令
//! 自己的事务里只把它从 profile 名下摘走（[bury]：挂到 `rebuild-trash:` 名下、集合标识换掉），从那一刻起谁都看不见；内容由
//! [sweep] 切成 [SLICE_MS] 左右的小事务删，删完再做字节层收尾，命令等它做完才回。中途进程没了，摘下来的还在那里
//! （[state] 与 `identity` 回包的 `leftover`）：主库每次开一份 profile 都先问 `identity`，宿主看到就在后台调
//! `collection_rebuild_sweep` 接着删（不占开库的时间）；下一条丢集合的命令也会接着删。
//!
//! # 加密记忆跟着走
//!
//! 「这个位置是加密的」（`loc_state`，BUG-4299：见过就不再往那里写明文）是位置的事实，却按集合记。暂存 / 重建出来的集合与
//! 原集合同步的是同一批位置，所以这份记忆必须两边都有：建、续做、切换、换回、丢掉时都把一边见过的并进另一边
//! （[carry_seals]），只升不降。漏带就等于在加密的位置上把整份库再用明文写一遍。
//!
//! # 信任跟着走
//!
//! 同步位置是不可信的：谁都可能往上面放一份「重建好的库」。所以每台设备在新集合里沿用旧集合的签名钥匙（设备 ID 是新的），
//! 清单由切换过去的设备签名（[sign]），收的一边在本机现在的库里按公钥认人（`truth/trust.rs` 换代继承）：旧库里待确认 / 已拒绝的
//! 原样带进新集合，它们的删除与清除照样扣住；不认识的按待确认。签清单的、以及新集合里每个操作的作者有一个不可信，核对就不放行、
//! 报出是谁（[refuse]），由用户看过再定。用户的确认绑在看过的那一份上（回包 `review`：集合、条数、不可信的作者），对不上就重新给他看。
//! 判据只有这一处，app 与服务端都不另写。
//!
//! # 彻底清除与保留的旧集合
//!
//! 「彻底清除」总是同时落在暂存集合上（[purge_kept]）：它马上要成为这份库，内容不能从那里回来。保留着的旧集合是另一份副本，
//! 本机发起的清除由用户决定：`purge` 带 `kept: true` 在同一个事务里一起清，不带就在回包 `kept` 里报还有几份留着原文；整份不要了
//! 用 `collection_rebuild_discard`。别的设备同步来的清除没有人可问，照样落到旧集合上；切换到别的设备重建好的那份时，两边清掉过的
//! 都在对方那里补清（[carry]）。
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
//! 不然一条 `Join` 就把那段被扣住的历史整个带回来。放行的是 profile 还没有内容的时候（[Joining]）：去认一个重建过的集合，或
//! 把重建之前的 `.fushisrs` 备份导进一个新 profile。
//!
//! # 换回是用户的决定
//!
//! 换回旧库（[revert]）之后，位置上那份清单还在、签它的设备还受信，不记下来就会马上又被请去跟它。所以换掉的那份记进
//! `collection_declined/<集合标识>`：[receive] 不收、[state] 的 `turnedAway` 告诉宿主别再提它。用户再换过去（[revert] 到它）、
//! 或照旧库另建一份取代了它（[supersedes_of] 把它算进被取代的，跟着它的别的设备由此跟过来），记号才去掉。

use std::collections::{BTreeMap, BTreeSet};

use std::time::{Duration, Instant};

use rusqlite::{Connection, params};
use serde_json::{Value, json};
use sha2::Digest as _;

use super::identity::{Emitting, PendingSelf, declare_salts};
use super::media_sync::unhex32;
use super::profile_data::{meta_delete, meta_get, meta_put};
use super::snapshot;
use crate::gen4::op::{BODY_FMT, Body4, Edit4};
use crate::store::gen4::derive::{Index, Ref, body_of};
use crate::store::gen4::discard::{discard_collection, discard_some};
use crate::store::gen4::identity::{BindingChanged, DERIVE_CFG_OF_SQL};
use crate::store::gen4::ingest::{Settle, ingest_settle};
use crate::store::gen4::kernel::G4Core;
use crate::store::gen4::local;
use crate::store::gen4::native::Native;
use crate::store::gen4::refresh::{TALLY_KEY, Tally};
use crate::store::gen4::schema::sql;
use crate::store::gen4::scrub;
use crate::store::gen4::truth::{BindStage, Binding, TRUST_REJECTED, Truth};
use crate::store::sync2::canonical;
use crate::sync2::id::{Id, Key};
use crate::sync2::keys::{self, DeviceKey};
use crate::sync2::op::EntKind;
use crate::sync2::vv::Vv;

/// 系统 uid 的共同前缀：不是任何 profile（profile uid 是 UUID）。列 profile 的语句按它排除。
pub const SYSTEM_UID_PREFIX: &str = "rebuild-";
const STAGING_PREFIX: &str = "rebuild-staging:";
const RETAINED_PREFIX: &str = "rebuild-retained:";
/// 同样是保留着的旧集合，但它原来的 profile 已经并进这个 profile（[rehome]）：留着、能删、换不回去（换回去等于用另一份库顶掉
/// 共享库）。
const MERGED_PREFIX: &str = "rebuild-merged:";
/// 要丢掉的集合：摘下来的那一刻起谁都看不见，内容分批删（[sweep]）。后面跟集合号。
const TRASH_PREFIX: &str = "rebuild-trash:";

/// 重建出来的集合的位置目录名前缀（后面跟集合标识）。与 Dart `kSrsRebuiltDirPrefix` 相同。
pub const REBUILT_DIR_PREFIX: &str = "r1-";

/// 暂存集合的来历：`collection_rebuild/<profile>`。
pub const REBUILD_PREFIX: &str = "collection_rebuild/";
/// 被取代的集合：`collection_superseded/<集合标识>` = `{"dir", "at", "by"}`（[mark_superseded]）。
const SUPERSEDED_PREFIX: &str = "collection_superseded/";
/// 重建出来的集合的来历：`collection_lineage/<集合标识>` = `{原来的集合: [base_of]}`，切换时写下，不再改也不删——换回、再重建、
/// 删掉哪一份都不影响「哪些内容带进了哪一份」。保留着的库里有没有别处没见过的写入只凭它判断（[carry::Kin]）。
const LINEAGE_PREFIX: &str = "collection_lineage/";
/// 用户换回旧库时放弃的重建库：`collection_declined/<集合标识>` = `{"at", "dir", "supersedes"}`（[revert]）。
const DECLINED_PREFIX: &str = "collection_declined/";

/// 保留着的旧集合（?1 = [RETAINED_PREFIX] / [MERGED_PREFIX] + profile + `:`）。`collections` 一台设备几行，全表扫。
const RETAINED_SQL: &str = "SELECT col, profile_uid, collection, dir FROM collections \
     WHERE substr(profile_uid, 1, length(?1)) = ?1 ORDER BY col";
/// 按集合标识记的一类键：?1 = 前缀，末尾是 `/`（主键区间：`/` 的下一个字符是 `0`）。
const BY_COLLECTION_SQL: &str = "SELECT key, value FROM srs_meta \
     WHERE key >= ?1 AND key < substr(?1, 1, length(?1) - 1) || '0' ORDER BY key";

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

/// 查词的原句（本机附表 `lookup_ctx`，不是操作、[scan] 里没有）：?1 里有、?2 也有这条查词的抄过去。
const CARRY_CONTEXTS_SQL: &str = "INSERT INTO lookup_ctx (col, id, sentence, off, shown) \
     SELECT ?2, c.id, c.sentence, c.off, c.shown FROM lookup_ctx c WHERE c.col = ?1 \
     AND EXISTS (SELECT 1 FROM lookup_ix l WHERE l.col = ?2 AND l.id = c.id) \
     ON CONFLICT (col, id) DO NOTHING";

/// 换绑到集合 [to] 之前，把 [from] 里同一条查词的原句带过去（已清掉的查词 [to] 里没有，原句也就不带）。
fn carry_contexts(t: &Truth<'_>, from: i64, to: i64) -> Result<(), String> {
    t.conn()
        .prepare_cached(CARRY_CONTEXTS_SQL)
        .map_err(sql)?
        .execute([from, to])
        .map_err(sql)?;
    Ok(())
}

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

/// 本机这一侧拿什么去认外来的集合（[refuse_join]）。
#[derive(Clone, Copy)]
pub enum Joining<'a> {
    /// profile 还没有集合：直接绑，谁的内容都不会混进来。
    Fresh,
    /// 有集合（目录名）但是空的，会被整个换掉或只多出对方的内容。
    Empty(&'a str),
    /// 有内容的集合（目录名）。
    Held(&'a str),
    /// 用户在本机明确点的「并进共享库」与半截并入的收尾：两代之间也可以。
    Merge,
}

/// 要认外来集合时该不该拒绝（文件头「两代集合之间不并入」）。被取代的集合不许并进有内容的库；认进空的 profile 可以——那就是
/// 重建之前的备份唯一导得回来的地方，现在的库一行都不动。
pub fn refuse_join(
    t: &Truth<'_>,
    own: Joining<'_>,
    collection: &Id,
    dir: &str,
) -> Result<(), String> {
    if matches!(own, Joining::Held(_) | Joining::Merge) && superseded(t, collection)? {
        return Err(format!(
            "gen4 identity: collection {collection} was replaced by a rebuilt library on this device and cannot be joined"
        ));
    }
    let own = match own {
        Joining::Fresh | Joining::Merge => return Ok(()),
        Joining::Empty(_) if is_rebuilt_dir(dir) => return Ok(()),
        Joining::Empty(own) | Joining::Held(own) => own,
    };
    if is_rebuilt_dir(own) == is_rebuilt_dir(dir) {
        return Ok(());
    }
    Err(format!(
        "gen4 identity: {own} and {dir} are an original and a rebuilt library; they are never joined"
    ))
}

// ---------------------------------------------------------------------- 内容表

/// 内容表：一次比较最多两侧（0 = 源，1 = 目标）。放在这条命令自己的临时库里（SQLite 私有临时文件，连接一关就没了）：不占库的
/// 写锁，大库几百万行也不占堆内存。`ord` / `sub` 是写进目标集合的顺序：按原来的时刻（日志按发生时刻、同一时刻按原来的先后），新
/// 集合的 HLC 就与原来同序。主键是摘要、写入是随机的，页缓存小了会随规模翻倍地慢，所以给 [ITEMS_CACHE_KIB]。
const TABLE_SQL: &str = "CREATE TABLE items (\
       side INTEGER NOT NULL, key BLOB NOT NULL, val BLOB NOT NULL, what INTEGER NOT NULL, \
       ord INTEGER NOT NULL, sub INTEGER NOT NULL, kind INTEGER NOT NULL, body BLOB NOT NULL, \
       PRIMARY KEY (side, key)) WITHOUT ROWID;\
     CREATE TABLE todo (seq INTEGER PRIMARY KEY, kind INTEGER NOT NULL, body BLOB NOT NULL, at INTEGER NOT NULL);";
const ITEMS_CACHE_KIB: i64 = 32 * 1024;

/// 一条命令的临时库（[TABLE_SQL]）。
struct Items(Connection);

impl Items {
    fn open() -> Result<Items, String> {
        let c = Connection::open("").map_err(sql)?;
        c.execute_batch(&format!(
            "PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF; PRAGMA cache_size = -{ITEMS_CACHE_KIB}; {TABLE_SQL} BEGIN"
        ))
        .map_err(sql)?;
        Ok(Items(c))
    }

    fn clear(&self, side: i64) -> Result<(), String> {
        self.0
            .execute("DELETE FROM items WHERE side = ?1", [side])
            .map_err(sql)?;
        Ok(())
    }

    fn count(&self, q: &str) -> Result<i64, String> {
        self.0
            .prepare_cached(q)
            .map_err(sql)?
            .query_row([], |r| r.get(0))
            .map_err(sql)
    }
}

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
    items: &'t Items,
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
        self.items
            .0
            .prepare_cached(
                "INSERT OR IGNORE INTO items (side, key, val, what, ord, sub, kind, body) \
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
        self.entity_in(kind, canon, None)
    }

    /// [Scan::entity]，但只看 [keep] 留下的写入（按操作主键）。
    fn entity_in(
        &mut self,
        kind: EntKind,
        canon: &Ref,
        keep: Option<&dyn Fn(i64) -> bool>,
    ) -> Result<(), String> {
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
        let winners = match keep {
            None => self.ix.class_winners(kind, canon)?,
            Some(f) => self.ix.class_winners_in(kind, canon, f)?,
        };
        for w in winners {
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
            let tags = match keep {
                None => self.ix.class_tags(canon)?,
                Some(f) => self.ix.class_tags_in(canon, f)?,
            };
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
        let gone = carry::gone(&mut self.ix)?.dead;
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
fn scan(t: &Truth<'_>, items: &Items, col: i64, side: i64) -> Result<u64, String> {
    items.clear(side)?;
    let mut s = Scan {
        t,
        items,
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

/// 一侧的摘要与规模：`{digest, counts}`。
fn summary(items: &Items, side: i64) -> Result<Value, String> {
    let mut h = sha2::Sha256::new();
    let mut by: BTreeMap<i64, i64> = BTreeMap::new();
    let mut stmt = items
        .0
        .prepare_cached("SELECT key, val, what FROM items WHERE side = ?1 ORDER BY key")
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
fn gaps(items: &Items) -> Result<(i64, i64), String> {
    Ok((
        items.count(MISSING_COUNT_SQL)?,
        items.count(
            "SELECT COUNT(*) FROM items b WHERE b.side = 1 AND NOT EXISTS \
             (SELECT 1 FROM items a WHERE a.side = 0 AND a.key = b.key)",
        )?,
    ))
}

const MISSING_COUNT_SQL: &str = "SELECT COUNT(*) FROM items a WHERE a.side = 0 AND NOT EXISTS \
     (SELECT 1 FROM items b WHERE b.side = 1 AND b.key = a.key AND b.val = a.val)";

/// 源里有、目标里没有的条数（笔记 / 修改 / 复习 / 查词），与两边都有而值不同的条数 `changed`。收别人重建的库时用：前者是本机还没
/// 同步出去的，后者可能是本机离线改的、也可能是对方重建之后又改的，分不清，一并报给用户。
fn missing(items: &Items) -> Result<Value, String> {
    let mut stmt = items
        .0
        .prepare_cached(
            "SELECT a.what, COUNT(*) FROM items a WHERE a.side = 0 AND NOT EXISTS \
             (SELECT 1 FROM items b WHERE b.side = 1 AND b.key = a.key) GROUP BY a.what",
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
        "edits": all - notes - reviews - lookups, "changed": gaps(items)?.0 - all,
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

/// 一个写事务大约占多久写锁（毫秒）：复习的作答排在它后面也感觉不到。
const SLICE_MS: u128 = 60;
/// 两个写事务之间让出写锁的时间：标准库的互斥锁不保证先来先得，立刻再拿会把等着的作答一直压在后面。
const YIELD: Duration = Duration::from_millis(3);

/// 把 0 侧有、1 侧没有的内容按原来的时刻顺序排进 `todo`。返回条数。
fn plan_fill(items: &Items) -> Result<i64, String> {
    items
        .0
        .execute_batch(
            "DELETE FROM todo; \
             INSERT INTO todo (kind, body, at) \
             SELECT a.kind, a.body, a.ord FROM items a WHERE a.side = 0 AND NOT EXISTS \
             (SELECT 1 FROM items b WHERE b.side = 1 AND b.key = a.key AND b.val = a.val) \
             ORDER BY a.ord, a.sub, a.key",
        )
        .map_err(sql)?;
    items.count("SELECT COUNT(*) FROM todo")
}

/// 把 `1..=total` 分成一段段小事务做：每段调一次 [step]（自己开写事务），条数按上一段的耗时向 [SLICE_MS] 靠；段间让出写锁。
/// [step] 返回 false = 停下。返回有没有全做完。
fn sliced(
    total: i64,
    mut step: impl FnMut(i64, i64) -> Result<bool, String>,
) -> Result<bool, String> {
    let mut next = 1;
    let mut rows: i64 = if cfg!(test) { 2 } else { 64 };
    while next <= total {
        let at = Instant::now();
        let last = (next + rows - 1).min(total);
        if !step(next, last)? {
            return Ok(false);
        }
        next = last + 1;
        let took = at.elapsed().as_millis().max(1);
        rows = (rows as u128 * SLICE_MS / took).clamp(rows as u128 / 2, rows as u128 * 2) as i64;
        rows = rows.clamp(8, 4096);
        std::thread::sleep(YIELD);
        #[cfg(test)]
        tests::between()?;
    }
    Ok(true)
}

/// 把 `todo` 写进暂存集合 [dst]（文件头「不挡作答」）。[fresh] = 第一次建：派生索引随写随判，别名表与缓存行攒到 [finish] 再做
/// （每段都重算一遍别名表，花的时间会随规模平方地长）。`todo` 出自 [cmp] 那个快照：之后原库抹过东西就停下、返回 false，调用方
/// 重新比较。
fn fill(
    c: &G4Core,
    profile: &str,
    items: &Items,
    cmp: &Compared,
    dst: &Binding,
    now: i64,
    fresh: bool,
) -> Result<bool, String> {
    let whole = sliced(plan_fill(items)?, |from, to| {
        c.write(|t| {
            still(t, profile, dst)?;
            if scrub::erasures(t.conn(), cmp.src.col)? != cmp.erasures {
                return Ok(false);
            }
            let mut nat = Native::open(t, dst.col)?;
            let mut ix = Index::new(t, dst.col);
            ix.hold_aliases(fresh);
            let mut stmt = items
                .0
                .prepare_cached(
                    "SELECT kind, body, at FROM todo WHERE seq BETWEEN ?1 AND ?2 ORDER BY seq",
                )
                .map_err(sql)?;
            let mut got = stmt.query([from, to]).map_err(sql)?;
            while let Some(r) = got.next().map_err(sql)? {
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
            if fresh {
                ix.settle_derived()?;
            } else {
                ingest_settle(t, &mut ix, dst.col, Settle::Incremental)?;
            }
            Ok(true)
        })
    })?;
    if whole && fresh {
        finish(c, profile, dst, now)?;
    }
    Ok(whole)
}

/// 第一次建的写入都落完了：重算别名表（一个事务），再分段物化缓存行，最后去掉来历里的 `filling`。
fn finish(c: &G4Core, profile: &str, dst: &Binding, now: i64) -> Result<(), String> {
    c.write(|t| {
        still(t, profile, dst)?;
        let mut ix = Index::new(t, dst.col);
        ix.force_aliases();
        ix.settle_derived()?;
        ix.cache_slices_begin()
    })?;
    let (notes, cards) = c.read(|t| snapshot(t, |t| Index::new(t, dst.col).cache_worklist()))?;
    let part = |v: &[Ref], from: i64, to: i64| -> BTreeSet<Ref> {
        v[from as usize - 1..to as usize].iter().cloned().collect()
    };
    sliced(notes.len() as i64, |from, to| {
        c.write(|t| {
            still(t, profile, dst)?;
            Index::new(t, dst.col).cache_slice(part(&notes, from, to), BTreeSet::new())?;
            Ok(true)
        })
    })?;
    let bare: Vec<Ref> = c.read(|t| {
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT 1 FROM cards WHERE col = ?1 AND id = ?2")
            .map_err(sql)?;
        let mut out = Vec::new();
        for r in &cards {
            if !stmt.exists(params![dst.col, r]).map_err(sql)? {
                out.push(r.clone());
            }
        }
        Ok(out)
    })?;
    sliced(bare.len() as i64, |from, to| {
        c.write(|t| {
            still(t, profile, dst)?;
            Index::new(t, dst.col).cache_slice(BTreeSet::new(), part(&bare, from, to))?;
            Ok(true)
        })
    })?;
    c.write(|t| {
        still(t, profile, dst)?;
        Index::new(t, dst.col).cache_slices_end()?;
        built_mark(t, profile, now)
    })
}

/// 小事务之间暂存集合可能被丢掉 / 换掉（取消、删 profile、另一个窗口）：不是 [dst] 了就停。
fn still(t: &Truth<'_>, profile: &str, dst: &Binding) -> Result<(), String> {
    match t.binding_of(&staging_uid(profile))? {
        Some(b) if b.col == dst.col && b.collection == dst.collection => Ok(()),
        _ => Err("collection_rebuild: the rebuild was cancelled".to_owned()),
    }
}

/// 1 侧多出来的：只有标签（原库后来删了标签）= 该删的那些 `(笔记, 标签)`；有别的（原库彻底清除过东西）= None。
fn extra_tags(items: &Items) -> Result<Option<Vec<(Key, String)>>, String> {
    let mut stmt = items
        .0
        .prepare_cached(
            "SELECT b.what, b.kind, b.body FROM items b WHERE b.side = 1 AND NOT EXISTS \
             (SELECT 1 FROM items a WHERE a.side = 0 AND a.key = b.key)",
        )
        .map_err(sql)?;
    let mut rows = stmt.query([]).map_err(sql)?;
    let mut out = Vec::new();
    while let Some(r) = rows.next().map_err(sql)? {
        let what: i64 = r.get(0).map_err(sql)?;
        if what == What::TagOrder as i64 {
            continue;
        }
        if what != What::Tag as i64 {
            return Ok(None);
        }
        let kind: u16 = r.get(1).map_err(sql)?;
        let bytes: Vec<u8> = r.get(2).map_err(sql)?;
        if let Ok(Body4::TagAdd { note, tag }) = Body4::decode(kind, BODY_FMT, &bytes) {
            out.push((note, tag));
        }
    }
    Ok(Some(out))
}

fn remove_tags(t: &Truth<'_>, col: i64, tags: Vec<(Key, String)>, now: i64) -> Result<(), String> {
    if tags.is_empty() {
        return Ok(());
    }
    let mut nat = Native::open(t, col)?;
    let mut ix = Index::new(t, col);
    for (note, tag) in tags {
        nat.write(&mut ix, Body4::TagRemove { note, tag }, now)?;
    }
    ingest_settle(t, &mut ix, col, Settle::Incremental)?;
    Ok(())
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

/// 记下集合 [id]（目录名 [dir]）被 [by] 取代。
fn mark_superseded(
    t: &Truth<'_>,
    id: &str,
    dir: &str,
    by: &Binding,
    now: i64,
) -> Result<(), String> {
    let v =
        json!({"dir": dir, "at": now, "by": {"collection": by.collection.text(), "dir": by.dir}});
    meta_put(t, &format!("{SUPERSEDED_PREFIX}{id}"), &v.to_string())
}

/// 收下的清单（[receive] 记的 [mark]）里写的来历（[LINEAGE_PREFIX] 的值同形）；没写 = 空。
fn mark_lineage(mark: &Value) -> Value {
    mark["body"]
        .as_str()
        .and_then(|b| serde_json::from_str::<Value>(b).ok())
        .map(|mut b| b["bases"].take())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}))
}

/// 集合 [id] 的来历（[LINEAGE_PREFIX]）；不是重建出来的 = 空。
fn lineage_of(t: &Truth<'_>, id: &Id) -> Result<Value, String> {
    Ok(meta_get(t, &format!("{LINEAGE_PREFIX}{}", id.text()))?
        .and_then(|v| serde_json::from_str::<Value>(&v).ok())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({})))
}

/// 自己建的 [s] 的来历：原库 = [base_of]；原库自己的来历里的那些也随它带了进来，被带走的那一刻早过了，照旧。它们的 `built` 不留：
/// 说的是上一份重建库。
fn built_lineage(t: &Truth<'_>, s: &Staged) -> Result<Value, String> {
    let mut v = lineage_of(t, &s.old.collection)?;
    if let Some(o) = v.as_object_mut() {
        for b in o.values_mut().filter_map(Value::as_object_mut) {
            b.remove("built");
        }
        o.insert(s.old.collection.text(), base_of(t, s)?);
    }
    Ok(v)
}

/// 自己建的 [s] 切换那一刻的样子，写进清单（[sign]）给跟过来的设备分先后：`seen` = 原库见过的操作；`held` = 其中见过、却没有
/// 执行的清除（作者当时没受信：内容还在，带进了重建库），`[[设备, 序号]]`；`built` = 重建库里照原库写出来的到哪一条，再往后的
/// 都是重建之后新写的。
fn base_of(t: &Truth<'_>, s: &Staged) -> Result<Value, String> {
    let mut stmt = t
        .conn()
        .prepare_cached("SELECT DISTINCT k FROM purge_ix WHERE col = ?1 AND state <> 1")
        .map_err(sql)?;
    let ks: Vec<i64> = stmt
        .query_map([s.old.col], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut held = Vec::new();
    for k in ks {
        let p = t.id_of_key(k)?;
        held.push(json!([p.device.text(), p.seq]));
    }
    Ok(json!({
        "seen": vv_json(&t.applied(s.old.col)?), "held": held,
        "built": vv_json(&t.applied(s.new.col)?),
    }))
}

/// 版本向量写成 `{设备: 序号}`。
fn vv_json(vv: &Vv) -> Value {
    vv.0.iter().map(|(d, s)| (d.text(), json!(s))).collect()
}

/// 切换之后不再认的集合：[b] 自己、受信的 `Join` 并进过它的那些、它自己取代过的那些。`[{collection, dir}]`。
fn supersedes_of(t: &Truth<'_>, b: &Binding) -> Result<Vec<Value>, String> {
    let mut out: BTreeMap<String, String> = BTreeMap::new();
    for (id, v) in marks(t)? {
        if v["by"]["collection"] == json!(b.collection.text()) {
            out.insert(id, v["dir"].as_str().unwrap_or_default().to_owned());
        }
    }
    // 换回来时放弃的那些：它们取代的就是这份库，另建的这一份也取代它们。
    for (id, v) in declined(t)? {
        let list = v["supersedes"].as_array().cloned().unwrap_or_default();
        if list
            .iter()
            .any(|s| s["collection"] == json!(b.collection.text()))
        {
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
    keyed_by_collection(t, SUPERSEDED_PREFIX)
}

/// 换回旧库时放弃的那些（[DECLINED_PREFIX]）。
fn declined(t: &Truth<'_>) -> Result<Vec<(String, Value)>, String> {
    keyed_by_collection(t, DECLINED_PREFIX)
}

fn keyed_by_collection(t: &Truth<'_>, prefix: &str) -> Result<Vec<(String, Value)>, String> {
    let mut stmt = t.conn().prepare_cached(BY_COLLECTION_SQL).map_err(sql)?;
    let rows = stmt
        .query_map([prefix], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })
        .map_err(sql)?;
    let mut out = Vec::new();
    for row in rows {
        let (key, value) = row.map_err(sql)?;
        out.push((
            key[prefix.len()..].to_owned(),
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
    // 钥匙沿用（文件头「信任跟着走」）。
    let me = match t.self_identity(src.col)? {
        Some(s) => PendingSelf::carrying(owner, now, s.sk),
        None => PendingSelf::generate(owner, now),
    };
    t.create_self(col, &me.device, &me.seed, None, now)?;
    carry_seals(t, src.col, col)?;
    Ok(col)
}

/// 丢掉 [owner] 的暂存集合与它的来历、本机状态行；它这段时间见过的加密位置先记回 [owner] 现在的集合。内容由 [sweep] 删。
fn drop_staging(t: &Truth<'_>, owner: &str) -> Result<bool, String> {
    let uid = staging_uid(owner);
    let had = match t.binding_of(&uid)? {
        Some(b) => {
            if let Some(own) = t.binding_of(owner)? {
                carry_seals(t, b.col, own.col)?;
            }
            bury(t, b.col)?;
            true
        }
        None => false,
    };
    meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    meta_delete(t, &format!("{REBUILD_PREFIX}{owner}"))?;
    Ok(had)
}

/// 集合 [col] 此刻的状态：语义摘要（活着的写入、标签、日志、定义、媒体、查词）、版本向量、扣住的操作、派生层配置。内容（[scan]）与
/// 缓存行都是它们的函数，所以两次相同 = 内容没变。只读派生层维护好的表，大库也只要几十毫秒。
fn token_of(t: &Truth<'_>, col: i64) -> Result<String, String> {
    let mut h = sha2::Sha256::new();
    let mut put = |s: &str| {
        h.update((s.len() as u64).to_le_bytes());
        h.update(s.as_bytes());
    };
    put(&Index::new(t, col).digest()?);
    let mut stmt = t.conn().prepare_cached(DERIVE_CFG_OF_SQL).map_err(sql)?;
    let mut rows = stmt.query([col]).map_err(sql)?;
    while let Some(r) = rows.next().map_err(sql)? {
        put(&r.get::<_, String>(0).map_err(sql)?);
        put(&r.get::<_, String>(1).map_err(sql)?);
    }
    drop(rows);
    Ok(super::hex(&h.finalize()))
}

/// [begin] 一轮比较的结果（一个读快照）。
struct Compared {
    src: Binding,
    /// 能接着用的暂存集合：本机为现在这份库建的、没有别的作者写过。
    dst: Option<Binding>,
    /// 它还没第一次建完（[mark_filling]）。
    filling: bool,
    unresolved: u64,
    /// 源的 [token_of]。
    token: String,
    /// 源的抹除计数（[scrub::erasures]）。
    erasures: i64,
    /// 两侧差多少（[gaps]）；没有暂存集合时没意义。
    gaps: (i64, i64),
    /// 内容相同之后缓存行还不同的地方。
    differ: Option<String>,
    supersedes: Vec<Value>,
}

fn compare(t: &Truth<'_>, items: &Items, profile: &str) -> Result<Compared, String> {
    let src = bound(t, profile, "collection_rebuild_begin")?;
    let unresolved = scan(t, items, src.col, 0)?;
    items.clear(1)?;
    let mark = mark_of(t, profile)?.unwrap_or(Value::Null);
    let dst = match t.binding_of(&staging_uid(profile))? {
        Some(b)
            if mark["mode"] == json!("build")
                && mark["source"] == json!(src.collection.text())
                // 原库后来抹过内容，它的历史里可能还有原文。
                && mark["erasures"] == json!(scrub::erasures(t.conn(), src.col)?)
                // 切换前不会有别的作者写暂存集合；有（位置被人动过）就不沿用。
                && t.applied(b.col)?.0.len() <= 1 =>
        {
            Some(b)
        }
        _ => None,
    };
    let mut out = Compared {
        token: token_of(t, src.col)?,
        erasures: scrub::erasures(t.conn(), src.col)?,
        supersedes: supersedes_of(t, &src)?,
        filling: mark["filling"] == json!(true),
        unresolved,
        gaps: (0, 0),
        differ: None,
        src,
        dst,
    };
    if let Some(b) = &out.dst {
        scan(t, items, b.col, 1)?;
        out.gaps = gaps(items)?;
        // 没建完的还没有缓存行（[finish]）。
        if out.gaps == (0, 0) && !out.filling {
            out.differ = caches_differ(t, out.src.col, b.col)?;
        }
    }
    Ok(out)
}

/// 新的暂存集合的来历（[REBUILD_PREFIX]）。`filling` = 还没第一次建完：接着建时时刻照原来的取，不用「现在」；`erasures` = 它还空着时
/// 原库的抹除计数。
fn new_mark(
    t: &Truth<'_>,
    profile: &str,
    src: &Binding,
    now: i64,
    total: i64,
) -> Result<(), String> {
    let m = json!({
        "mode": "build", "source": src.collection.text(), "at": now,
        "filling": true, "total": total, "erasures": scrub::erasures(t.conn(), src.col)?,
    });
    put_mark(t, profile, &m)
}

/// 建完了：来历去掉 `filling`，别的照旧（`erasures` 不动：这里没有重新核对过它的历史）。
fn built_mark(t: &Truth<'_>, profile: &str, now: i64) -> Result<(), String> {
    let mut m =
        mark_of(t, profile)?.ok_or("collection_rebuild: the staged library has no record")?;
    if let Some(m) = m.as_object_mut() {
        m.remove("filling");
        m.remove("total");
        m.insert("at".to_owned(), json!(now));
    }
    put_mark(t, profile, &m)
}

fn put_mark(t: &Truth<'_>, profile: &str, m: &Value) -> Result<(), String> {
    meta_put(t, &format!("{REBUILD_PREFIX}{profile}"), &m.to_string())
}

/// 原库一直在变时最多补几轮；还没追上 = 回包 `busy`，已经建好的留着，下次接着补。
const ROUNDS: usize = 6;

/// `collection_rebuild_begin`：建暂存集合，或把原库之后的变化补进已有的那个（幂等：没变化就只是核对），直到某一个快照里两边内容
/// 与缓存行都相同。原库彻底清除过暂存集合里已有的东西、或补不成一样时丢掉它重建（回包 `restarted`，集合标识是新的：清除过的内容
/// 不该留在新库的历史里）。不占写锁（文件头「不挡作答」）。
pub fn begin(c: &G4Core, profile: &str, req: &Value) -> Result<Value, String> {
    let now = now_of(req, "collection_rebuild_begin")?;
    let items = Items::open()?;
    let (mut created, mut restarted) = (false, false);
    // 上一轮补完时源的状态：没变过还是不同 = 补写补不成一样。
    let mut filled: Option<String> = None;
    for _ in 0..ROUNDS {
        let cmp = c.read(|t| snapshot(t, |t| compare(t, &items, profile)))?;
        let done = cmp.gaps == (0, 0) && cmp.differ.is_none() && !cmp.filling;
        if let (Some(b), true) = (&cmp.dst, done) {
            c.write(|t| {
                still(t, profile, b)?;
                built_mark(t, profile, now)?;
                // 续做期间原库可能新见到加密的位置。
                carry_seals(t, cmp.src.col, b.col)
            })?;
            let content = summary(&items, 1)?;
            return Ok(json!({
                "uid": b.profile,
                "collection": b.collection.text(),
                "dir": b.dir,
                "source": cmp.src.collection.text(),
                "supersedes": cmp.supersedes,
                "digest": content["digest"],
                "counts": content["counts"],
                "unresolved": cmp.unresolved,
                "created": created,
                "restarted": restarted,
            }));
        }
        let stuck = cmp.dst.is_some()
            && !cmp.filling
            && (cmp.differ.is_some() || filled.as_deref() == Some(cmp.token.as_str()));
        if stuck && created {
            // 从头建的一份都不一样：重来也一样。丢掉它，原库没动过。
            let (lost, extra) = cmp.gaps;
            c.write(|t| drop_staging(t, profile))?;
            sweep(c)?;
            return Err(format!(
                "collection_rebuild: the rebuilt library is not the same ({lost} missing or different, {extra} extra, {}); nothing was changed",
                cmp.differ.as_deref().unwrap_or("same rows")
            ));
        }
        let tags = if stuck { None } else { extra_tags(&items)? };
        let (dst, fresh) = match (&cmp.dst, tags) {
            (Some(b), Some(tags)) => {
                c.write(|t| {
                    still(t, profile, b)?;
                    // 快照之后抹过东西：要删的标签可能就在其中（删标签的操作里也带着它的原文），不写，[fill] 会停下重来。
                    if scrub::erasures(t.conn(), cmp.src.col)? != cmp.erasures {
                        return Ok(());
                    }
                    remove_tags(t, b.col, tags, now)
                })?;
                (b.clone(), cmp.filling)
            }
            _ => {
                let total = plan_fill(&items)?;
                let id = Id::new_v7(now.max(0) as u64);
                let (b, dropped) = c.write(|t| {
                    let src = bound(t, profile, "collection_rebuild_begin")?;
                    if src.collection != cmp.src.collection {
                        return Err(
                            "collection_rebuild: the library was replaced meanwhile".to_owned()
                        );
                    }
                    let dropped = drop_staging(t, profile)?;
                    let col = stage(t, profile, &src, &id, &rebuilt_dir(&id), now)?;
                    let salts = Index::new(t, src.col).trusted_salts()?;
                    let mut ix = Index::new(t, col);
                    Native::open(t, col)?.write_salts(&mut ix, &salts, 0)?;
                    ingest_settle(t, &mut ix, col, Settle::Incremental)?;
                    new_mark(t, profile, &src, now, total)?;
                    let b = t
                        .binding(col)?
                        .ok_or("collection_rebuild: the staged collection vanished")?;
                    Ok((b, dropped))
                })?;
                sweep(c)?;
                restarted |= dropped;
                created = true;
                items.clear(1)?;
                (b, true)
            }
        };
        let whole = fill(c, profile, &items, &cmp, &dst, now, fresh)?;
        filled = whole.then_some(cmp.token);
    }
    Ok(json!({"busy": true}))
}

/// 切换前的核对（0 侧 = 现在的库，1 侧 = 暂存集合），不改任何东西。过了 = None，没过 = 回包（`{"switched": false, …}`）。
fn refuse(t: &Truth<'_>, items: &Items, s: &Staged, req: &Value) -> Result<Option<Value>, String> {
    scan(t, items, s.old.col, 0)?;
    scan(t, items, s.new.col, 1)?;
    if summary(items, 1)?["digest"] != req["verified"] {
        return Ok(Some(stale()));
    }
    if s.built() {
        let same = gaps(items)? == (0, 0) && caches_differ(t, s.old.col, s.new.col)?.is_none();
        return Ok((!same).then(stale));
    }
    // 以下比的是切换之后的样子：两边的彻底清除都补过（[carry]，切换的写事务里现做）。
    let plan = carry::plan(t, s)?;
    let rewrites = plan.rewrites(t, items, s)?;
    plan.preview(t, items, s)?;
    let untrusted = s.untrusted(t)?;
    let back = carry::returning(t, items, s.old.col, s.new.col, &plan)?;
    if gaps(items)?.0 == 0 && back.is_empty() && rewrites.is_empty() && untrusted.is_empty() {
        return Ok(None);
    }
    let mut missing = missing(items)?;
    missing["returning"] = json!(back.len());
    missing["rewritten"] = json!(rewrites.len());
    let seen = json!([s.new.collection.text(), missing, rewrites, untrusted]);
    let review = review_code(items, &seen, &back)?;
    if req["reviewed"] == json!(review) {
        return Ok(None);
    }
    Ok(Some(json!({
        "switched": false, "reason": "review",
        "missing": missing, "untrusted": untrusted, "review": review,
    })))
}

/// 用户看过的这一份的指纹：哪个集合、差的是哪几条（两边各是什么内容）、哪些拿掉过的会回来、不可信的作者。条数相同而内容不同也
/// 不是同一份。
fn review_code(items: &Items, seen: &Value, back: &[Vec<u8>]) -> Result<String, String> {
    let mut h = sha2::Sha256::new();
    let mut put = |b: &[u8]| {
        h.update((b.len() as u64).to_le_bytes());
        h.update(b);
    };
    put(seen.to_string().as_bytes());
    let mut stmt = items
        .0
        .prepare_cached(
            "SELECT a.key, a.val, (SELECT b.val FROM items b WHERE b.side = 1 AND b.key = a.key) \
             FROM items a WHERE a.side = 0 AND NOT EXISTS \
             (SELECT 1 FROM items b WHERE b.side = 1 AND b.key = a.key AND b.val = a.val) \
             ORDER BY a.key",
        )
        .map_err(sql)?;
    let mut rows = stmt.query([]).map_err(sql)?;
    while let Some(r) = rows.next().map_err(sql)? {
        for i in 0..3 {
            put(&r
                .get::<_, Option<Vec<u8>>>(i)
                .map_err(sql)?
                .unwrap_or_default());
        }
    }
    for key in back {
        put(key);
    }
    Ok(super::hex(&h.finalize()))
}

fn stale() -> Value {
    json!({"switched": false, "reason": "stale"})
}

/// 切换涉及的两个集合与暂存集合的来历。
struct Staged {
    old: Binding,
    new: Binding,
    mark: Value,
}

impl Staged {
    fn of(t: &Truth<'_>, profile: &str, op: &str) -> Result<Staged, String> {
        Ok(Staged {
            old: bound(t, profile, op)?,
            new: t
                .binding_of(&staging_uid(profile))?
                .ok_or_else(|| format!("{op}: no rebuilt library is staged for {profile}"))?,
            mark: mark_of(t, profile)?
                .ok_or_else(|| format!("{op}: the staged library has no record"))?,
        })
    }

    /// 收下的重建库：现在这份库带进它的那一刻是什么样（清单里写的，[sign]）；没写 = None。
    fn base(&self) -> Option<carry::Base> {
        carry::Base::parse(&mark_lineage(&self.mark)[self.old.collection.text()])
    }

    fn built(&self) -> bool {
        self.mark["mode"] == json!("build")
    }

    /// 来历对得上现在的库；自己建的那份还要没有漏掉原库之后的抹除（文件头「不挡作答」）。
    fn current(&self, t: &Truth<'_>) -> Result<bool, String> {
        Ok(self.mark["source"] == json!(self.old.collection.text())
            && (!self.built()
                || self.mark["erasures"] == json!(scrub::erasures(t.conn(), self.old.col)?)))
    }

    /// 收下来的那份里本机不信任的人：签清单的，与每个操作的作者。按**现在**的库认（收的途中信任可能变了）。
    fn untrusted(&self, t: &Truth<'_>) -> Result<Vec<Value>, String> {
        let kin = kin_cols(t, self.new.col)?.0;
        let me = t.self_identity(self.new.col)?.map(|s| s.device);
        let mut out = Vec::new();
        let mut keys = BTreeSet::new();
        for d in t.devices(self.new.col)? {
            if Some(d.id) == me {
                continue;
            }
            let peer = t.peer(self.new.col, &d.id)?;
            let state = match &peer {
                Some(p) => trust_text(t, &kin, &p.public)?,
                None => UNKNOWN,
            };
            if state != TRUSTED {
                keys.extend(peer.as_ref().map(|p| p.public));
                out.push(json!({
                    "device": d.id.text(), "name": peer.and_then(|p| p.name), "trust": state,
                }));
            }
        }
        let signer = self.mark["key"]
            .as_str()
            .and_then(unhex32)
            .ok_or("collection_rebuild: the staged library has no signer")?;
        let state = trust_text(t, &kin, &signer)?;
        if state != TRUSTED && !keys.contains(&signer) {
            out.push(json!({"device": null, "name": self.mark["by"], "trust": state}));
        }
        Ok(out)
    }

    /// 「两个集合处在这个状态、按这两个参数核对过」。
    fn token(&self, t: &Truth<'_>, req: &Value) -> Result<String, String> {
        let mut h = sha2::Sha256::new();
        for part in [
            token_of(t, self.old.col)?,
            token_of(t, self.new.col)?,
            self.mark.to_string(),
            req["verified"].to_string(),
            req["reviewed"].to_string(),
            if self.built() {
                String::new()
            } else {
                json!(self.untrusted(t)?).to_string()
            },
        ] {
            h.update((part.len() as u64).to_le_bytes());
            h.update(part.as_bytes());
        }
        Ok(super::hex(&h.finalize()))
    }
}

/// `collection_rebuild_check {verified, reviewed?}`：切换前的核对，在读快照里算、不排写锁。过了 = `{"token"}`（交给
/// [switch]），没过 = 与 [switch] 没过时同形。
pub fn check(c: &G4Core, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_check";
    let items = Items::open()?;
    c.read(|t| {
        snapshot(t, |t| {
            let s = Staged::of(t, profile, OP)?;
            if !s.current(t)? {
                return Ok(stale());
            }
            Ok(match refuse(t, &items, &s, req)? {
                Some(v) => v,
                None => json!({"token": s.token(t, req)?}),
            })
        })
    })
}

/// `collection_content {profile, media?}`：[profile]（可以是暂存集合的 uid）此刻内容的摘要与规模；`media: true` 再带上它的
/// 媒体绑定 `[[名字, sha256]]`（宿主据此在做媒体的位置上逐个传、逐个读回来核对）。在读快照里算。
pub fn content(t: &Truth<'_>, col: i64, req: &Value) -> Result<Value, String> {
    let items = Items::open()?;
    scan(t, &items, col, 0)?;
    let mut v = summary(&items, 0)?;
    if req["trust"] == json!(true) {
        // 宿主回读核对的临时库要照同样的信任收（[probe]）：扣住的删除与清除不同，内容就不同。
        let mut list = Vec::new();
        for (d, state) in t.untrusted(col)? {
            let since = t.trust_entry(col, &d)?.map_or(0, |e| e.1);
            list.push(json!([d.text(), state, since]));
        }
        v["trust"] = json!(list);
    }
    if req["media"] == json!(true) {
        let list: Vec<Value> = Index::new(t, col)
            .media()?
            .into_iter()
            .map(|(name, sha, _)| json!([name, super::hex(&sha)]))
            .collect();
        v["media"] = json!(list);
    }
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

/// 清单签名的域分隔。
const SIGN_DOMAIN: &[u8] = b"fushi-srs-rebuild/1\n";

const TRUSTED: &str = "trusted";
/// 本机现在的库里没见过这把钥匙。
const UNKNOWN: &str = "unknown";

/// 判集合 [col] 的作者时到哪些集合里认人，与它是不是暂存集合。暂存集合：它要顶替的那份，连同那个 profile 保留着的；profile 现在的
/// 集合：保留着的。
pub(crate) fn kin_cols(t: &Truth<'_>, col: i64) -> Result<(Vec<i64>, bool), String> {
    let Some(b) = t.binding(col)? else {
        return Ok((Vec::new(), false));
    };
    let owner = b.profile.strip_prefix(STAGING_PREFIX);
    let mut out = retained_cols(t, owner.unwrap_or(&b.profile))?;
    if let Some(o) = owner {
        out.extend(t.binding_of(o)?.map(|b| b.col));
    }
    Ok((out, owner.is_some()))
}

fn trust_text(t: &Truth<'_>, kin: &[i64], public: &[u8; 32]) -> Result<&'static str, String> {
    Ok(match t.known_author(kin, public)? {
        None => UNKNOWN,
        Some((_, None)) => TRUSTED,
        Some((_, Some((TRUST_REJECTED, _)))) => "rejected",
        Some(_) => "pending",
    })
}

fn signed(body: &str) -> Vec<u8> {
    [SIGN_DOMAIN, body.as_bytes()].concat()
}

/// `collection_rebuild_sign {body}`：[body] 是清单正文（JSON 文本），写的必须是 [profile] 现在的集合。回包 `{body, key, sig}`：
/// 签的是回包里的 `body`，比给进来的多一项 `bases` = `{被取代的集合: [base_of]}`。
pub fn sign(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_sign";
    let own = bound(t, profile, OP)?;
    let body = req["body"]
        .as_str()
        .ok_or_else(|| format!("{OP}: missing body"))?;
    let v: Value = serde_json::from_str(body).map_err(|e| format!("{OP}: {e}"))?;
    if pair_of(&v, OP)? != (own.collection, own.dir.clone()) {
        return Err(format!("{OP}: not the library of this profile"));
    }
    let me = t
        .self_identity(own.col)?
        .ok_or_else(|| format!("{OP}: this device has no identity yet"))?;
    let key = DeviceKey::from_seed(&me.sk);
    let mut v = v;
    // 跟过来的设备据此分清一次清除、一笔写入在重建之前还是之后。
    v["bases"] = lineage_of(t, &own.collection)?;
    let body = v.to_string();
    let body = body.as_str();
    Ok(json!({
        "body": body, "key": super::hex(&key.public()), "sig": super::hex(&key.sign(&signed(body))),
    }))
}

/// 验过签名的清单：正文与签它的公钥。没过 = None。
fn verified(req: &Value) -> Option<(Value, [u8; 32])> {
    let body = req["body"].as_str()?;
    let key = req["key"].as_str().and_then(unhex32)?;
    let sig = req["sig"]
        .as_str()
        .filter(|s| s.is_ascii() && s.len() == 128)?;
    let (a, b) = (unhex32(&sig[..64])?, unhex32(&sig[64..])?);
    let sig: [u8; 64] = [a, b].concat().try_into().ok()?;
    if !keys::verify(&key, &signed(body), &sig) {
        return None;
    }
    Some((serde_json::from_str(body).ok()?, key))
}

/// `collection_rebuild_offer {body, key, sig}`：`{valid, trust}`；`trust` = `trusted` / `pending` / `rejected` / `unknown`。
pub fn offer(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    let own = bound(t, profile, "collection_rebuild_offer")?;
    let Some((_, key)) = verified(req) else {
        return Ok(json!({"valid": false}));
    };
    let mut kin = retained_cols(t, profile)?;
    kin.push(own.col);
    Ok(json!({"valid": true, "trust": trust_text(t, &kin, &key)?}))
}

/// `collection_rebuild_probe {collection, dir, trust: [[设备, 状态, since]]}`：[profile] 在这个库文件里还没绑过。
pub fn probe(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_probe";
    let now = now_of(req, OP)?;
    let (id, dir) = pair_of(req, OP)?;
    if t.binding_of(profile)?.is_some() {
        return Err(format!("{OP}: {profile} already has a library"));
    }
    let col = t.bind(profile, &id, &dir)?;
    let me = PendingSelf::generate(profile, now);
    t.create_self(col, &me.device, &me.seed, None, now)?;
    for r in req["trust"].as_array().into_iter().flatten() {
        let d = r[0]
            .as_str()
            .and_then(Id::parse)
            .ok_or_else(|| format!("{OP}: bad device"))?;
        let state = r[1].as_i64().ok_or_else(|| format!("{OP}: bad trust"))?;
        t.set_trust(col, &d, Some(state), r[2].as_i64().unwrap_or(0))?;
    }
    Ok(json!({"collection": id.text(), "dir": dir}))
}

/// `collection_rebuild_receive`：清单说集合 `{collection, dir}` 取代了 `supersedes`，其中必须有 [profile] 现在绑的集合。绑一个空的
/// 暂存集合去收它；之后由同步一轮按暂存 uid 收段。已有的暂存集合就是它 = 接着收；是别的（含本机自己正在建的）= 换掉。
pub fn receive(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_receive";
    let now = now_of(req, OP)?;
    let own = bound(t, profile, OP)?;
    let (body, key) = verified(req).ok_or_else(|| format!("{OP}: bad signature"))?;
    let (id, dir) = pair_of(&body, OP)?;
    if dir != rebuilt_dir(&id) {
        return Err(format!("{OP}: {dir} is not a rebuilt library directory"));
    }
    let list = body["supersedes"]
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
    if meta_get(t, &format!("{DECLINED_PREFIX}{}", id.text()))?.is_some() {
        return Err(format!(
            "{OP}: {id} was turned down on this device by going back to the previous library"
        ));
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
        &json!({
            "mode": "receive", "source": own.collection.text(), "at": now, "supersedes": list,
            "key": super::hex(&key), "by": body["device"].as_str(),
            // 收到一半时宿主照它接着收（[state]）。
            "body": req["body"], "sig": req["sig"],
        })
        .to_string(),
    )?;
    Ok(json!({"uid": uid, "collection": id.text(), "dir": dir, "resumed": resumed}))
}

// ---------------------------------------------------------------------- 状态

/// `collection_rebuild_state`：暂存集合（没有 = null）、保留着的旧集合、本机记着被取代的集合；`pending` / `shared` / `review`（[carry::Ask]）= 现在这份库里等
/// 用户决定的（保留着的那些各有各的）。
pub fn state(t: &Truth<'_>, profile: &str) -> Result<Value, String> {
    snapshot(t, |t| {
        let staging = match (t.binding_of(&staging_uid(profile))?, mark_of(t, profile)?) {
            (Some(b), Some(m)) => {
                let mut v = json!({
                    "uid": b.profile, "collection": b.collection.text(), "dir": b.dir,
                    "mode": m["mode"], "source": m["source"], "at": m["at"],
                });
                if m["filling"] == json!(true) {
                    // 第一次建到哪了（进度条）：一条内容一条操作，开头的盐不算。
                    v["total"] = m["total"].clone();
                    v["done"] = json!(ops_of(t, b.col)?);
                }
                if m["sig"].is_string() {
                    v["offer"] = json!({"body": m["body"], "key": m["key"], "sig": m["sig"]});
                }
                v
            }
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
            let ask = carry::pending_review(t, col, &id)?;
            retained.push(json!({
                "pending": ask.count, "shared": ask.shared, "review": ask.code,
                "uid": uid, "collection": id.text(), "dir": dir, "at": at,
                "revertable": !uid.starts_with(MERGED_PREFIX), "notes": notes, "bytes": bytes,
            }));
        }
        let superseded: Vec<Value> = all
            .into_iter()
            .map(|(c, v)| json!({"collection": c, "dir": v["dir"], "by": v["by"]}))
            .collect();
        // 别再提的：放弃过的，与已经绑在这个库文件别处（保留着的、别的 profile 的）、收不下来的。
        let mut away: BTreeSet<String> = declined(t)?.into_iter().map(|(c, _)| c).collect();
        let (own, staged) = (t.binding_of(profile)?, t.binding_of(&staging_uid(profile))?);
        let ask = match &own {
            Some(b) => carry::pending_review(t, b.col, &b.collection)?,
            None => carry::Ask::default(),
        };
        let own = own.map_or(0, |b| b.col);
        let staged = staged.map(|b| b.collection);
        away.extend(
            t.other_collections(own)?
                .iter()
                .filter(|c| staged.as_ref() != Some(c))
                .map(Id::text),
        );
        Ok(json!({
            "staging": staging, "retained": retained, "superseded": superseded,
            "turnedAway": away, "leftover": trash(t)?.is_some(),
            "pending": ask.count, "shared": ask.shared, "review": ask.code,
        }))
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
    bury(t, col)?;
    meta_delete(t, &format!("{}{uid}", local::KEY_PREFIX))?;
    Ok(())
}

// ---------------------------------------------------------------------- 丢掉一份集合

/// 把集合 [col] 摘下来等着删（文件头「丢掉一份集合」）。
fn bury(t: &Truth<'_>, col: i64) -> Result<(), String> {
    t.bury(col, &format!("{TRASH_PREFIX}{col}"))
}

/// 有没有摘下来还没删完的（正在删，或上一次删到一半进程没了）。
fn trash(t: &Truth<'_>) -> Result<Option<i64>, String> {
    let mut stmt = t
        .conn()
        .prepare_cached(
            "SELECT col FROM collections WHERE substr(profile_uid, 1, length(?1)) = ?1 ORDER BY col",
        )
        .map_err(sql)?;
    let mut rows = stmt.query([TRASH_PREFIX]).map_err(sql)?;
    match rows.next().map_err(sql)? {
        Some(r) => Ok(Some(r.get(0).map_err(sql)?)),
        None => Ok(None),
    }
}

/// 有没有删到一半的（`identity` 回包给宿主）。
pub fn leftover(t: &Truth<'_>) -> Result<bool, String> {
    Ok(trash(t)?.is_some())
}

/// `collection_rebuild_sweep`：把摘下来的集合一段段删干净，段间放开写锁（文件头「丢掉一份集合」）。没有 = 什么都不做。
pub fn sweep(c: &G4Core) -> Result<(), String> {
    let slice = Duration::from_millis(if cfg!(test) { 0 } else { SLICE_MS as u64 });
    while let Some(col) = c.read(trash)? {
        // 没有剩的了 = 只差收尾的几行：同一个事务里删掉绑定，记下字节层收尾（里面可能有彻底清除过的内容的原文，`scrub.rs`）。
        while c.write(|t| {
            // 另一个窗口也在删：谁先做完都行。
            if trash(t)? != Some(col) {
                return Ok(false);
            }
            let more = discard_some(t, col, DISCARD_STEP, Instant::now() + slice)?;
            if !more {
                discard_collection(t, col)?;
                t.owe_scrub()?;
            }
            Ok(more)
        })? {
            std::thread::sleep(YIELD);
            #[cfg(test)]
            tests::between()?;
        }
    }
    Ok(())
}

/// [sweep] 一条删除语句最多删几行（几毫秒）。
const DISCARD_STEP: i64 = if cfg!(test) { 16 } else { 64 };

/// 删 profile 时：它的暂存集合与保留的旧集合一并删掉。返回删掉的集合数。
pub(super) fn purge_owned(t: &Truth<'_>, profile: &str) -> Result<i64, String> {
    let mut n = i64::from(drop_staging(t, profile)?);
    for (col, uid, ..) in retained(t, profile)? {
        drop_retained(t, col, &uid)?;
        n += 1;
    }
    Ok(n)
}

/// 用户确认后删掉保留着的旧集合：`{collections: [集合标识]}` = 用户看到、确认的那几份。有一份不在（profile 换了、已经删过）= 报错、
/// 一份都不删。「已被取代」的记号留着：别的设备上的旧库照样不许并回来。位置上旧集合的目录不动（别的设备可能还在用）。回包
/// `{"discarded": [集合标识]}`。
pub fn discard(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_discard";
    let own = bound(t, profile, OP)?;
    let want: BTreeSet<Id> = req["collections"]
        .as_array()
        .ok_or_else(|| format!("{OP}: missing collections"))?
        .iter()
        .map(|v| {
            v.as_str()
                .and_then(Id::parse)
                .ok_or_else(|| format!("{OP}: bad collection"))
        })
        .collect::<Result<_, _>>()?;
    let kept = retained(t, profile)?;
    if let Some(w) = want.iter().find(|w| !kept.iter().any(|k| k.2 == **w)) {
        return Err(format!("{OP}: {w} is not kept for this profile"));
    }
    let mut gone: Vec<String> = Vec::new();
    for (col, uid, id, _) in kept {
        if want.contains(&id) {
            carry_seals(t, col, own.col)?;
            drop_retained(t, col, &uid)?;
            gone.push(id.text());
        }
    }
    Ok(json!({"discarded": gone}))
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

/// `purge` 动手之前 [purge_kept] 要记住的：集合 [col] 的抹除计数。
pub fn before_purge(t: &Truth<'_>, col: i64) -> Result<i64, String> {
    scrub::erasures(t.conn(), col)
}

/// `purge` 在 [profile] 现在的集合上做完之后（同一个事务；[before] = [before_purge]）：同样的清除落到暂存集合上；`kept: true` 时也
/// 落到保留着的旧集合上，否则记成用户决定留着，[reply] 的 `kept` = 还有几份旧集合没清（文件头「彻底清除与保留的旧集合」）。
pub fn purge_kept(
    t: &Truth<'_>,
    profile: &str,
    req: &Value,
    before: i64,
    reply: &mut Value,
) -> Result<(), String> {
    let now = now_of(req, "purge")?;
    if let (Some(b), Some(own)) = (t.binding_of(&staging_uid(profile))?, t.binding_of(profile)?) {
        let since = carry::before(t, &[b.col])?[0].1;
        super::writes::purge(t, b.col, req)?;
        // 建完的一份跟着抹过了，来历的抹除计数随原库走。没建完的不算：它的派生层还不全，关联内容找不齐，下次重建。
        if let Some(mut m) = mark_of(t, profile)?
            .filter(|m| m["erasures"] == json!(before) && m["filling"] != json!(true))
        {
            // 两份的身份归并可以不同：按实体再对一遍。
            carry::follow_staged(t, &own, b.col, since, now)?;
            m["erasures"] = json!(scrub::erasures(t.conn(), own.col)?);
            put_mark(t, profile, &m)?;
        }
    }
    let cols = retained_cols(t, profile)?;
    let also = req.get("kept") == Some(&Value::Bool(true));
    let since = carry::before(t, &cols)?;
    if also {
        for col in &cols {
            super::writes::purge(t, *col, req)?;
        }
    }
    reply["kept"] = json!(if also { 0 } else { cols.len() });
    if cols.is_empty() {
        return Ok(());
    }
    carry::dispose_own(t, profile, also, &since, now)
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

/// `collection_rebuild_switch {verified, token?}`：[verified] 是宿主在各个位置上回读核对过的内容摘要。暂存集合此刻必须还是它；本机
/// 自己建的那份还要与原库此刻的内容相同。对不上 = `{"switched": false, "reason": "stale"}`，什么都不改，调用方补齐再核对。收别人
/// 重建的那份，本机原库里有它没有或不同的内容、或里面有本机不信任的人写的东西时先回 `{"reason": "review", "missing", "untrusted",
/// "review"}`，把这个 `review` 当 `reviewed` 带回来（= 用户看过的就是这些）才换（它们留在保留
/// 的旧集合里）。带着 [check] 给的 `token` 时只核对两个集合从那时起没变过；不带就在这个写事务里整个核对一遍。
pub fn switch(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Emitting, String> {
    const OP: &str = "collection_rebuild_switch";
    let now = now_of(req, OP)?;
    if !req["verified"].is_string() {
        return Err(format!("{OP}: missing verified"));
    }
    let s = Staged::of(t, profile, OP)?;
    if !s.current(t)? {
        return Ok((stale(), None));
    }
    match req["token"].as_str() {
        Some(token) => {
            if s.token(t, req)? != token {
                return Ok((stale(), None));
            }
        }
        None => {
            if let Some(v) = refuse(t, &Items::open()?, &s, req)? {
                return Ok((v, None));
            }
        }
    }
    let supersedes = if s.built() {
        supersedes_of(t, &s.old)?
    } else {
        s.mark["supersedes"].as_array().cloned().unwrap_or_default()
    };
    // 自己建的，此刻两份内容相同；收下的照清单里写的。
    let lineage = if s.built() {
        built_lineage(t, &s)?
    } else {
        mark_lineage(&s.mark)
    };
    // 核对之后才到的清除也在这里：[carry::plan] 在这个事务里现算。
    let items = Items::open()?;
    let carried = carry::plan(t, &s)?.apply(t, &items, &s, now)?;
    let (old, new, uid) = (s.old, s.new, staging_uid(profile));
    meta_put(
        t,
        &format!("{LINEAGE_PREFIX}{}", new.collection.text()),
        &lineage.to_string(),
    )?;
    carry_contexts(t, old.col, new.col)?;
    carry_seals(t, old.col, new.col)?;
    carry_seals(t, new.col, old.col)?;
    t.reassign(old.col, &retained_uid(profile, &old.collection))?;
    t.reassign(new.col, profile)?;
    t.settle_binding(new.col, BindStage::Settled, "rebuild", now)?;
    for s in &supersedes {
        let (id, dir) = pair_of(s, OP)?;
        if id != new.collection {
            meta_delete(t, &format!("{DECLINED_PREFIX}{}", id.text()))?;
            mark_superseded(t, &id.text(), &dir, &new, now)?;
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
        "carriedPurges": carried,
    });
    switched(t, profile, new.col, now, v)
}

/// `collection_rebuild_revert {collection}`：换回保留着的旧集合，现在的集合反过来留着。旧集合不再算被取代；现在的集合记成放弃了的
/// （文件头「换回是用户的决定」）；那份里有等用户决定的清除（[carry::pending]）时先回 `{"reason": "review", "pending", "shared", "review"}`，
/// 带着 `reviewed` 再来才换。只换不清：保留期间别的设备可能又写过，先换过去同步，再照最新的内容问（[clear_pending]）。现在的集合取代过的那些改记在换回的这份名下。换到一份放弃过的 = 反悔：原来的取代关系照旧恢复。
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
    if let Err(v) = shown_pending(t, back.col, &want, req)? {
        return Ok((v, None));
    }
    drop_staging(t, profile)?;
    carry_contexts(t, cur.col, back.col)?;
    carry_seals(t, cur.col, back.col)?;
    carry_seals(t, back.col, cur.col)?;
    t.reassign(cur.col, &retained_uid(profile, &cur.collection))?;
    t.reassign(back.col, profile)?;
    let key = |prefix: &str, id: &str| format!("{prefix}{id}");
    let (cur_id, want_id) = (cur.collection.text(), want.text());
    let mark = |c: &str, s: &Value| {
        let dir = s["dir"].as_str().unwrap_or_default();
        mark_superseded(t, c, dir, &back, now)
    };
    let turned = meta_get(t, &key(DECLINED_PREFIX, &want_id))?
        .and_then(|v| serde_json::from_str::<Value>(&v).ok());
    let before = turned.as_ref().and_then(|v| v["supersedes"].as_array());
    match before.filter(|l| l.iter().any(|s| s["collection"] == json!(cur_id))) {
        Some(list) => {
            for s in list {
                if let Some(c) = s["collection"].as_str() {
                    mark(c, s)?;
                }
            }
        }
        None => {
            let list: Vec<(String, Value)> = marks(t)?
                .into_iter()
                .filter(|(_, v)| v["by"]["collection"] == json!(cur_id))
                .collect();
            for (c, v) in list.iter().filter(|(c, _)| *c != want_id) {
                mark(c, v)?;
            }
            let list: Vec<Value> = list
                .iter()
                .map(|(c, v)| json!({"collection": c, "dir": v["dir"]}))
                .collect();
            meta_put(
                t,
                &key(DECLINED_PREFIX, &cur_id),
                &json!({"at": now, "dir": cur.dir, "supersedes": list}).to_string(),
            )?;
        }
    }
    meta_delete(t, &key(DECLINED_PREFIX, &want_id))?;
    meta_delete(t, &key(SUPERSEDED_PREFIX, &want_id))?;
    let v = json!({
        "switched": true,
        "collection": back.collection.text(),
        "dir": back.dir,
        "retained": cur.collection.text(),
    });
    switched(t, profile, back.col, now, v)
}

/// 集合 [col] 里等用户决定的（[carry::pending]）有几条，`reviewed` 就是给他看过的这几条；没看过或又变了 = Err(要给他看的)。
fn shown_pending(
    t: &Truth<'_>,
    col: i64,
    id: &Id,
    req: &Value,
) -> Result<Result<usize, Value>, String> {
    let ask = carry::pending_review(t, col, id)?;
    if ask.count > 0 && req["reviewed"] != json!(ask.code) {
        return Ok(Err(json!({
            "switched": false, "reason": "review",
            "pending": ask.count, "shared": ask.shared, "review": ask.code,
        })));
    }
    Ok(Ok(ask.count))
}

/// `collection_rebuild_clear {collection, reviewed, keep?}`：现在的库里等用户决定的那几条清掉（清的那份里清完又写过的换成那边现在
/// 的），或 `keep: true` = 留着、不再问。[collection] 必须就是现在的库：这里清掉的会同步给别的设备，保留着的那份看不到它们后来写的，
/// 先换过去同步（宿主同步完才来，`srs_library_rebuild.dart`）。`reviewed` = 给他看的那一份的 `review`；对不上与 [revert] 没过时
/// 同形。回包 `{"cleared": 几条}` / `{"kept": 几条}`。
pub fn clear_pending(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Value, String> {
    const OP: &str = "collection_rebuild_clear";
    let now = now_of(req, OP)?;
    let cur = bound(t, profile, OP)?;
    if req["collection"] != json!(cur.collection.text()) {
        return Err(format!("{OP}: not the current library of this profile"));
    }
    let n = match shown_pending(t, cur.col, &cur.collection, req)? {
        Ok(n) => n,
        Err(v) => return Ok(v),
    };
    if req["keep"] == json!(true) {
        carry::leave_pending(t, cur.col)?;
        return Ok(json!({"kept": n}));
    }
    carry::clear_pending(t, &cur, now)?;
    Ok(json!({"cleared": n}))
}

/// `collection_rebuild_abort`：丢掉暂存集合，原库不动。没有 = `{"aborted": false}`。
pub fn abort(t: &Truth<'_>, profile: &str) -> Result<Value, String> {
    Ok(json!({"aborted": drop_staging(t, profile)?}))
}

#[path = "collection_rebuild_carry.rs"]
pub(in crate::store::gen4) mod carry;

#[cfg(test)]
#[path = "collection_rebuild_tests.rs"]
mod tests;
