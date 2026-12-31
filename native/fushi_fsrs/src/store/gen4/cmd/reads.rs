//! `read` / `read_lib` 的新代实现：查询名、请求参数、结果的列名与类型都与协议 3 的 `store/reads.rs` 相同（Dart 侧
//! `srs_reads.dart` 不用改），数据从新代的派生层与缓存层来（设计 §2.3）：
//!
//! | 查询 | 协议 3 读 | 这里读 |
//! |---|---|---|
//! | `cards` `notes` `note_type_counts` `pending_notes` `media_refs` `term_status` | 两张缓存表 | `cards` / `notes`（列相同） |
//! | `dup_groups` | 两张缓存表 | `notes` / `cards` 出候选，`ent_ix` + 操作信封判是否并发创建 |
//! | `today_reviews` `review_grid` | `srs_stat_reviews` | `stats`（列 = `history::StatRow`） |
//! | `entities` `entity_count` | `srs_entities` | `ent_ix` → 每个别名类的定义（`cache.rs` `definition`） |
//! | `edits` `note_views` `deck_tree` `note_type_views` `conflict_edits` `lapis_backfill` | `srs_field_edits` | `reg_ix` → 按类判定活着的写入（`class.rs` `class_lines`） |
//! | `successors` `source_note_candidates` `style_candidates` | `srs_field_edits` | `reg_ix` + 操作体 |
//! | `logs` `anki_logs_at` `native_logs_near` | `srs_review_logs` | `log_ix` → 每个规范日志 ID 的代表（`cache.rs` `card_logs`），`res` 按血统重放写回（`replayed_card_logs`） |
//! | `server_times` `events` `events_present` `has_user_data` | 四张事件表 + `srs_event_local` | 上面几张索引 + 操作体 |
//!
//! # 与协议 3 有意不同的地方（都出自「派生层是操作集合的函数」与 D24「按规范 ID」）
//!
//! - **ID**：结果里是规范 ID；请求里的 ID 先归一（模块 `cmd` 文件头）。一个别名类只出一份：`entities` 是类的定义，
//!   `edits` 是按类判定活着的写入（实体、键、值里嵌的 ID、三处写入者都是规范形），`logs` 是每个规范日志 ID 的代表。
//! - **回包里的 ID 按什么对回去**（请求给的是别名类的成员时）：
//!   - 按实体出行的（`entities` `edits` `logs` `cards` `notes` `conflict_edits` …）：行里写规范 ID，一个类一份；调用方
//!     要按自己给的 ID 对回去，先用同一份别名表把它归一（远程 / 本机共用的视图解码器就是这么做的）。
//!   - 回答「这些 ID 在不在 / 是多少」的（`events_present` `server_times {ids}`）：**原样回请求里的 ID**（同协议 3 的
//!     `srs_id`：小写带连字符的 UUID 文本才当 UUID，别的写法是另一个文本 ID），每个请求 ID 至多一行，成员与规范 ID 都问了就各回一行；判定按类（成员在 = 类在、时刻取
//!     类的代表）。调用方问什么、对什么，不用知道别名。
//!   - `server_times` 不给 `ids`（取全部）：日志写规范日志 ID、修改记录写原值修改记录 ID（修改记录 ID 没有别名），与
//!     `logs` / `edits` / `events` 读出的 ID 同一口径。
//!   - 请求里的键（`edits` 的 `key` / `prefix`、`conflict_edits` 的规则键）按同一条规则归一成规范键再比
//!     （`Index::canonical_key`：以完整 ID 结尾的换成规范 ID；半截 ID 无从归一）。
//! - **顺序**：协议 3 `edits` 同一实体按落库顺序（rowid），新代没有落库顺序：按 (修改键, 行 JSON) 排。其余没写
//!   `ORDER BY` 的协议 3 查询这里也一律给确定顺序（按 ID 的 SQLite 序，`cmd::sql_order`）。
//! - **`conflict_edits`** 只交回按类判**可能有值不同的并发写入**的寄存器（协议 3 交回全部「还留着两条以上记录」的，
//!   含同值的并发写入）：调用方（Dart `syncConflicts`）本来就只留有可见败者的，结果相同；两台设备各导入同一个包后
//!   每条笔记的「所属牌组」都是两条同值写入，协议 3 的口径会把它们全部交回去再丢掉。键先按规则筛、再读操作体。
//! - **`dup_groups`** 只交回与同键的另一条**并发创建**的笔记（协议 3 交回全部同类型同词形同读音的）：有因果先后的
//!   两条是作者见过前一条还另建的（按义项拆卡的词库），不是同步冲突（[Reads::dup_groups]，BUG-6135）。
//! - **`server_time`**：只有承袭来的那份（`cache.rs` 文件头「取舍」）；原生操作、身份记录没有。
//! - **`style_candidates` 的游标 `rid`** 是操作主键 `k`（协议 3 是修改记录表的 rowid）：同样只增、只当游标用。
//! - **`events` 的 `unknown`** 是 `LegacyUnknown` 操作的原文；`events_present` 认的事件 ID 是：身份记录 / 日志按别名类
//!   （类里任何一个成员在就算在）、修改记录按 `edit_id(写入者, seq)`（带旧戳的取旧戳的）、不认识的事件按 `x.id`。
//!   `events_present` 每个 ID 一行（协议 3 按来源表 `UNION ALL`，同一 ID 在投影表与操作表各命中一次就出两行）。
//! - **笔记的 `tags` 行**与协议 3 投影相同（`cmd::edit_rows`）：碰过标签的笔记恰有一行合成的 `sync2:tags:<笔记>`，
//!   值 = 按类判的 OR-Set 当前值；整列表的 `tags` 修改不单独出。日志行的 `res` 是按 historyFrom 血统重放写回的那份，
//!   与协议 3 落库的相同（不是操作里的原值）。
//! - **`profile_merges`** 是迁移带过来的「并入做到一半」标记（G9-5：迁移不再拦，标记原样进新代库的 `srs_meta`，由
//!   `profile_merge_commit` 收尾后删掉）；新代自己不再起并入。
//! - **`successors`** 只认目标是 UUID 的 `historyFrom/` 键（紧凑键，`gen4::name`）：卡 ID 恒为 UUID（`registers::card_id`
//!   与 apkg 导入），文本形的目标不会出现；按 `reg_card_key` 索引的一段取，不扫全部卡寄存器（协议 3 BUG-3543 的同一个要求）。
//!
//! # 代价
//!
//! 热路径（缓存表、按 ID 取修改 / 日志、`term_status`）与协议 3 同阶：按键的点读或索引的一段。`events` /
//! `events_present` / `server_times` / `style_candidates` / `source_note_candidates` 与协议 3 一样是整集合扫描；其中
//! `events_present` / `server_times` 按修改记录 ID 找要逐条算 ID（协议 3 有按 ID 的表），它们的调用方（备份合并、profile
//! 并入）在整批里被按操作并集的新路径替换（规划 §2.2 G9-5 / G11-4）。

use std::cell::Cell as Flag;
use std::collections::{BTreeMap, BTreeSet, HashSet};

use rusqlite::params;
use serde_json::{Value, json};

use super::{
    Cell, Files, Sel, Table, canon_ids, canon_ids_echo, logs_between, profile_of, ref_of, snapshot,
    sql_order, with_profile,
};
use crate::gen4::name::{read_edit_key, write_edit_key};
use crate::gen4::op::{Body4, KIND_EDIT, KIND_LEGACY_UNKNOWN};
use crate::registers;
use crate::store::bulk::{self, KIND_I64, KIND_OPT_I64, KIND_OPT_STR, KIND_STR};
use crate::store::gen4::alias::key_ids_by;
use crate::store::gen4::class::builtin_rule_canon;
use crate::store::gen4::derive::{Index, R_CONFLICT, R_LIVE, R_WINNER, Ref, body_of};
use crate::store::gen4::schema::{k_range, sql};
use crate::store::gen4::truth::{Head, Truth};
use crate::store::gen4::weigh::S_PURGED;
use crate::store::sync2::canonical;
use crate::sync2::codec::{Reader, Writer};
use crate::sync2::op::EntKind;
use crate::sync2::vv::OpId;

/// 一条修改行：(修改键, 行 JSON, 服务器时刻)（[super::edit_rows]）。
type EditRow = (String, String, Option<i64>);

/// [Reads::reviewed_before] 的语句（查询计划测试用同一份）：`?1` = 集合号，`?2` = 牌组，`?3` = 时刻。`CROSS JOIN` 钉住
/// 「先卡、后统计行」：从统计行开头扫起来，没有命中时就是整表。
pub(super) fn reviewed_before_sql() -> String {
    format!(
        "SELECT EXISTS(SELECT 1 FROM cards c INDEXED BY cards_deck CROSS JOIN stats s INDEXED BY stats_card \
         WHERE c.col = ?1 AND c.deck_id = ?2 AND s.col = ?1 AND s.card = c.id AND s.at < ?3 \
         AND s.rating IS NOT NULL AND {})",
        crate::store::reads::native_log_sql("s.log")
    )
}

/// 一个可能有值不同的并发写入的寄存器：(实体种类, 规范实体, 活着的全部写入)。
type ConflictGroup = (EntKind, Ref, Vec<EditRow>);

/// 重复建议里的一条笔记（[Reads::dup_rows]）：类型、词条键、读音键、创建时刻、排序字段、复习次数。
struct DupNote {
    id: Ref,
    t: Ref,
    k: String,
    r: String,
    c: i64,
    s: String,
    reps: i64,
}

impl DupNote {
    /// 同一组 = 同类型、同词条键、同读音键。
    fn key(&self) -> (String, String, String) {
        (self.t.text(), self.k.clone(), self.r.clone())
    }
}

/// 只留与另外至少一个成员「成对」（[pair]，参数是下标）的成员。
fn retain_with_partner<T>(members: &mut Vec<T>, pair: impl Fn(usize, usize) -> bool) {
    let n = members.len();
    let keep: Vec<bool> = (0..n)
        .map(|a| (0..n).any(|b| b != a && pair(a, b)))
        .collect();
    let mut it = keep.into_iter();
    members.retain(|_| it.next().unwrap_or(false));
}

/// 冲突候选：(种类, 实体的 SQLite 序, 规范实体)。
type Candidate = (i64, (u8, Vec<u8>), Ref);

/// 单表结果在 `files` 里的名字（同协议 3）。
const TABLE: &str = "t";

/// `note_views` 的第二张表（全部笔记的修改行，[Reads::note_views]）在 `files` 里的名字。
const NOTE_EDITS_TABLE: &str = "e";

/// `note_views` 的第三张表（全部笔记的字段正文，[Reads::note_views]）在 `files` 里的名字。
const NOTE_FIELDS_TABLE: &str = "f";

fn opt_str<'a>(req: &'a Value, k: &str) -> Option<&'a str> {
    req.get(k).and_then(Value::as_str)
}

fn need_str<'a>(req: &'a Value, k: &str) -> Result<&'a str, String> {
    opt_str(req, k).ok_or_else(|| format!("read: missing {k}"))
}

fn opt_int(req: &Value, k: &str) -> Option<i64> {
    req.get(k).and_then(Value::as_i64)
}

fn need_int(req: &Value, k: &str) -> Result<i64, String> {
    opt_int(req, k).ok_or_else(|| format!("read: missing {k}"))
}

fn flag(req: &Value, k: &str) -> bool {
    req.get(k) == Some(&Value::Bool(true))
}

/// 请求里的数组参数（没给 / null = None；给了却不是数组是调用方的 bug）。
fn list<'a>(req: &'a Value, k: &str) -> Result<Option<&'a Value>, String> {
    match req.get(k) {
        None | Some(Value::Null) => Ok(None),
        Some(v @ Value::Array(_)) => Ok(Some(v)),
        Some(_) => Err(format!("read: {k} must be an array")),
    }
}

fn need_list<'a>(req: &'a Value, k: &str) -> Result<&'a Value, String> {
    list(req, k)?.ok_or_else(|| format!("read: missing {k}"))
}

/// 整数数组参数。
fn ints(v: &Value, k: &str) -> Result<Vec<i64>, String> {
    v.as_array()
        .into_iter()
        .flatten()
        .map(|x| {
            x.as_i64()
                .ok_or_else(|| format!("read: {k} must hold integers"))
        })
        .collect()
}

fn need_kind(req: &Value, k: &str) -> Result<EntKind, String> {
    let w = need_str(req, k)?;
    EntKind::parse(w).ok_or_else(|| format!("read: unknown entity kind {w}"))
}

/// `ent_ix.kind` / `reg_ix.ekind` 的整数 → 种类。
fn ent_kind(k: i64) -> Result<EntKind, String> {
    EntKind::ALL
        .get(k as usize)
        .copied()
        .ok_or_else(|| format!("gen4 read: bad entity kind {k}"))
}

/// 两条笔记是否并发创建（[Reads::dup_groups]）：任一方的任一条身份记录见过（[Head::saw]）另一方的任一条，就有
/// 因果先后、不是并发。任一方判不了先后（None）按并发算。
fn created_concurrently(a: Option<&[Head]>, b: Option<&[Head]>) -> bool {
    let (Some(a), Some(b)) = (a, b) else {
        return true;
    };
    !a.iter()
        .any(|x| b.iter().any(|y| x.saw(&y.id) || y.saw(&x.id)))
}

/// 按请求的 `fields` 从 [all] 里挑列（缺省全部）。
fn pick<'a>(
    all: &'a [(&'a str, u32)],
    req: &Value,
    what: &str,
) -> Result<Vec<(&'a str, u32)>, String> {
    match list(req, "fields")? {
        None => Ok(all.to_vec()),
        Some(xs) => xs
            .as_array()
            .into_iter()
            .flatten()
            .map(|x| {
                let w = x.as_str().unwrap_or_default();
                all.iter()
                    .find(|(n, _)| *n == w)
                    .copied()
                    .ok_or_else(|| format!("read {what}: unknown column {w}"))
            })
            .collect(),
    }
}

fn single(files: &mut Files, table: Vec<u8>) -> Value {
    files.push((TABLE.to_owned(), table));
    json!({})
}

/// 按实体出行、请求带 `ids` 的读（`entities` / `edits`）：表照 [single] 交出去，JSON 里放 `canon`（请求里是别名类
/// 成员的那几个 ID → 规范 ID，[canon_ids_echo]）；没有这样的 ID 时不带这个键。
fn single_echo(
    files: &mut Files,
    (table, canon): (Vec<u8>, serde_json::Map<String, Value>),
) -> Value {
    files.push((TABLE.to_owned(), table));
    if canon.is_empty() {
        json!({})
    } else {
        json!({ "canon": canon })
    }
}

fn key_bytes(key: &str) -> Vec<u8> {
    let mut w = Writer::new();
    write_edit_key(&mut w, key);
    w.into_vec()
}

fn key_text(b: &[u8]) -> Result<String, String> {
    read_edit_key(&mut Reader::new(b)).map_err(|e| format!("gen4 read: bad register key: {e}"))
}

/// 协议 3 `LIKE '%needle%'` 的判法：ASCII 字母不分大小写的子串（SQLite 的 LIKE 默认如此）。
fn like_contains(hay: &str, needle: &str) -> bool {
    if needle.is_empty() {
        return true;
    }
    let (h, n) = (hay.as_bytes(), needle.as_bytes());
    h.windows(n.len()).any(|w| w.eq_ignore_ascii_case(n))
}

/// 一条行 JSON（修改 / 日志）：分区键填上 profile（同 [with_profile]），顺手取出 [field]（字符串，没有 = 空串）。只解析
/// 一遍（以前换 profile 解一遍、取字段再解一遍）。
fn row_json(json: &str, profile: &str, field: &str) -> (String, String) {
    match serde_json::from_str::<Value>(json) {
        Ok(Value::Object(mut m)) => {
            let f = m
                .get(field)
                .and_then(Value::as_str)
                .map(str::to_owned)
                .unwrap_or_default();
            m.insert("p".to_owned(), Value::String(profile.to_owned()));
            (canonical(&Value::Object(m)), f)
        }
        _ => (json.to_owned(), String::new()),
    }
}

/// 修改记录 ID（协议 3 `registers::edit_id`）：带旧戳的按旧写入者与旧 seq，不带的按 (设备, seq)。
fn edit_id_of(stamp: &Option<crate::gen4::stamp::HeritageStamp>, op: &OpId) -> String {
    match stamp {
        Some(s) => crate::registers::edit_id(&s.writer, s.seq),
        None => crate::registers::edit_id(&op.device.text(), op.seq as i64),
    }
}

/// 一个读命令的上下文。
struct Reads<'t, 'c> {
    t: &'t Truth<'c>,
    col: i64,
    ix: Index<'t, 'c>,
    profile: String,
}

/// `read`：集合 [col] 的一条只读查询（请求的 `q` 是查询名，参数与结果同协议 3 `store/reads.rs`）。在一个读快照里
/// （[snapshot]）。
pub fn run(t: &Truth<'_>, col: i64, req: &Value, files: &mut Files) -> Result<Value, String> {
    snapshot(t, |t| {
        let q = need_str(req, "q")?;
        let mut r = Reads {
            t,
            col,
            ix: Index::new(t, col),
            profile: profile_of(t, col)?,
        };
        Ok(match q {
            // 成批按类读的查询（每个实体都要归一 ID、按类拼行）在一趟里跑（[Reads::read_pass]）。
            "entities" => single_echo(files, r.read_pass(|r| r.entities(req))?),
            "entity_count" => json!({"n": r.entity_count(req)?}),
            "has_user_data" => json!({"any": r.has_user_data(req)?}),
            "edits" => {
                let (table, canon, key_canon) = r.read_pass(|r| r.edits(req))?;
                let mut v = single_echo(files, (table, canon));
                if !key_canon.is_empty() {
                    v["keyCanon"] = Value::Object(key_canon);
                }
                v
            }
            "note_views" => r.read_pass(|r| r.note_views(req, files))?,
            "note_fields" => single(files, r.read_pass(|r| r.note_fields(req))?),
            "deck_tree" => r.read_pass(|r| r.config_views(EntKind::Deck, None, files))?,
            "note_type_views" => {
                let ids = list(req, "ids")?;
                r.read_pass(|r| r.config_views(EntKind::NoteType, ids, files))?
            }
            "successors" => single(files, r.successors()?),
            "history_owners" => single(files, r.read_pass(|r| r.history_owners(req))?),
            "conflict_edits" => single(files, r.conflict_edits(req)?),
            "style_candidates" => single(files, r.style_candidates(req)?),
            "source_note_candidates" => single(files, r.source_note_candidates(req)?),
            "lapis_backfill" => single(files, r.lapis_backfill(req)?),
            "logs" => single(files, r.read_pass(|r| r.logs(req))?),
            "card_histories" => r.read_pass(|r| r.card_histories(req, files))?,
            "deck_new_cards" => r.read_pass(|r| r.deck_new_cards(req, files))?,
            "anki_logs_at" => single(files, r.anki_logs_at(req)?),
            "native_logs_near" => single(files, r.native_logs_near(req)?),
            "today_reviews" => r.today_reviews(req)?,
            "due_cost" => r.due_cost(req)?,
            "limit_unit_legacy" => json!({"decks": r.limit_unit_legacy(req)?}),
            "review_grid" => single(files, r.review_grid(req)?),
            "server_times" => single(files, r.server_times(req)?),
            "cards" => single(files, r.cards(req)?),
            "notes" => single(files, r.notes(req)?),
            "note_type_counts" => single(files, r.note_type_counts()?),
            "pending_notes" => json!({"n": r.pending_notes()?}),
            "trash" => r.trash(req, files)?,
            "attention" => r.attention(req)?,
            "media_refs" => single(files, r.media_refs(req)?),
            "term_status" => single(files, r.term_status(req)?),
            "dup_groups" => single(files, r.dup_groups()?),
            "events" => r.events(req, files)?,
            "events_present" => single(files, r.events_present(req)?),
            other => return Err(format!("read: unknown query {other}")),
        })
    })
}

/// `profile_merges`：迁移带过来的「并入做到一半」标记（`profile_merge/<旧 uid>` 的键与原值，键升序；G9-5，
/// `cmd/profile_data.rs` 文件头「半截并入的收尾」）。语句同 `profile_merge_commit` 认的那份
/// （[super::profile_data::MERGE_MARKS_SQL]，`srs_meta` 主键区间）。
fn profile_merges(t: &Truth<'_>) -> Result<Vec<u8>, String> {
    let mut out = Table::new(&[("key", KIND_STR), ("value", KIND_STR)]);
    let mut stmt = t
        .conn()
        .prepare_cached(super::profile_data::MERGE_MARKS_SQL)
        .map_err(sql)?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
        .map_err(sql)?;
    for row in rows {
        let (k, v) = row.map_err(sql)?;
        out.push(vec![Cell::S(k), Cell::S(v)])?;
    }
    Ok(out.encode())
}

/// `read_lib`：不针对单个集合的只读查询（整个新代库）。
pub fn run_lib(t: &Truth<'_>, req: &Value, files: &mut Files) -> Result<Value, String> {
    snapshot(t, |t| {
        let q = need_str(req, "q")?;
        Ok(match q {
            "profile_merges" => single(files, profile_merges(t)?),
            "user_note_count" => json!({"n": user_note_count(t)?}),
            "entity_owners" => single(files, entity_owners(t)?),
            other => return Err(format!("read_lib: unknown query {other}")),
        })
    })
}

// ------------------------------------------------------------------ 不针对单个集合

/// 全部 profile 的集合的规范笔记数（协议 3 数全部 profile 的笔记身份记录；这里一个别名类算一条）。复习库重建的暂存 / 保留集合
/// 是同一份笔记的另一份副本，不算。
fn user_note_count(t: &Truth<'_>) -> Result<i64, String> {
    let cols: Vec<i64> = t
        .conn()
        .prepare("SELECT col FROM collections WHERE substr(profile_uid, 1, 8) != 'rebuild-' ORDER BY col")
        .map_err(sql)?
        .query_map([], |r| r.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)?;
    let mut n = 0i64;
    for col in cols {
        let ix = Index::new(t, col);
        let mut q = Sel::of(col);
        q.push(&format!(
            "SELECT DISTINCT id FROM ent_ix WHERE col = ?1 AND win = 1 AND kind = {}",
            EntKind::Note as i64
        ));
        let mut seen: HashSet<Ref> = HashSet::new();
        q.each(t, |r| {
            seen.insert(ix.canonical(&r.get::<_, Ref>(0).map_err(sql)?)?);
            Ok(())
        })?;
        n += seen.len() as i64;
    }
    Ok(n)
}

/// 有身份记录的集合绑定的 profile uid（`uid`，升序）。
fn entity_owners(t: &Truth<'_>) -> Result<Vec<u8>, String> {
    let mut q = Sel::of(0);
    q.push(
        "SELECT profile_uid FROM collections c WHERE ?1 = ?1 AND substr(profile_uid, 1, 8) != 'rebuild-' \
         AND EXISTS (SELECT 1 FROM ent_ix e WHERE e.col = c.col) ORDER BY profile_uid",
    );
    q.table(t, &[("uid", KIND_STR)])
}

impl<'t, 'c> Reads<'t, 'c> {
    fn canon(&self, r: &Ref) -> Result<Ref, String> {
        self.ix.canonical(r)
    }

    // -------------------------------------------------------------- 身份记录

    /// 集合里有身份记录的全部规范 ID（升序去重）。
    fn all_entities(&self, kind: Option<EntKind>) -> Result<BTreeSet<Ref>, String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT DISTINCT id FROM ent_ix WHERE col = ?1 AND win = 1");
        if let Some(k) = kind {
            let p = q.int(k as i64);
            q.push(&format!(" AND kind = {p}"));
        }
        let mut out = BTreeSet::new();
        q.each(self.t, |r| {
            out.insert(self.canon(&r.get::<_, Ref>(0).map_err(sql)?)?);
            Ok(())
        })?;
        Ok(out)
    }

    /// 规范 ID 的定义：(种类, 数据的规范 JSON 文本 = 协议 3 的 `payload_json`)。
    /// [f] 在一趟按类读里跑（[Index::in_read_pass]：归回的写入者表、内置规则表这一条命令只读一次）。
    fn read_pass<T>(
        &mut self,
        f: impl FnOnce(&mut Self) -> Result<T, String>,
    ) -> Result<T, String> {
        let done = self.ix.read_pass_begin().and_then(|()| f(self));
        self.ix.read_pass_end();
        done
    }

    fn definition(&self, c: &Ref) -> Result<Option<(EntKind, String)>, String> {
        Ok(match self.ix.definition(c)? {
            Some((k, _, d)) => Some((ent_kind(k)?, canonical(&d))),
            None => None,
        })
    }

    /// `entities {kind?, ids?, bare?, ordered?}`：每个别名类一行（`id`, `kind`, `payload_json`）。一律按 ID 的 SQLite
    /// 序（`ordered` 因此总成立）。`kind` 不认识 = 没有行（协议 3 同：没有这种行）。
    fn entities(
        &mut self,
        req: &Value,
    ) -> Result<(Vec<u8>, serde_json::Map<String, Value>), String> {
        let kind = opt_str(req, "kind");
        let want = kind.and_then(EntKind::parse);
        let mut canon = serde_json::Map::new();
        let mut targets: Vec<Ref> = match list(req, "ids")? {
            Some(ids) => {
                let (targets, echo) = canon_ids_echo(&self.ix, ids)?;
                canon = echo;
                targets
            }
            None if kind.is_some() && want.is_none() => Vec::new(),
            None => self.all_entities(want)?.into_iter().collect(),
        };
        targets.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let bare = flag(req, "bare");
        let mut out = Table::new(if bare {
            &[("id", KIND_STR)]
        } else {
            &[
                ("id", KIND_STR),
                ("kind", KIND_STR),
                ("payload_json", KIND_STR),
            ]
        });
        for c in targets {
            let Some((k, payload)) = self.definition(&c)? else {
                continue;
            };
            if kind.is_some_and(|w| w != k.wire()) {
                continue;
            }
            out.push(if bare {
                vec![Cell::S(c.text())]
            } else {
                vec![
                    Cell::S(c.text()),
                    Cell::S(k.wire().to_owned()),
                    Cell::S(payload),
                ]
            })?;
        }
        Ok((out.encode(), canon))
    }

    /// 集合里有身份记录的别名类，按成员 ID 的 SQLite 序**逐行**交给 [f]（每个类一次：第一次遇到它的成员时），[f] 回
    /// `false` 就停。语句不排序不物化，停下时只读过前面那几行：不给种类时沿 `ent_ix` 主键 `(col, id, k)` 顺序走，给了
    /// 种类时沿部分索引 `ent_kind (col, kind, id) WHERE win = 1` 只走这一种（不先走过别的种类的身份记录）——`entity_count
    /// {kind?, limit}` 与 `has_user_data` 因此与协议 3 的 `LIMIT` / `EXISTS` 同阶（O(limit) / 碰到第一个就停），不随集合
    /// 大小涨（`cmd/tests.rs` `keyed_reads_never_walk_the_whole_collection` 钉住给了种类的那条）。去重用的集合只装已经交
    /// 出去的类。
    fn each_class(
        &self,
        kind: Option<EntKind>,
        mut f: impl FnMut(&Self, Ref) -> Result<bool, String>,
    ) -> Result<(), String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT DISTINCT id FROM ent_ix WHERE col = ?1 AND win = 1");
        if let Some(k) = kind {
            let p = q.int(k as i64);
            q.push(&format!(" AND kind = {p}"));
        }
        // 顺序写明：两条索引（主键 / `ent_kind`）在各自的条件下都按 `id` 交出，不用排序；不写的话不给种类时规划器也
        // 可以挑 `ent_kind`（覆盖了 `win = 1`），那就成了按 (种类, ID) 交出。
        q.push(" ORDER BY id");
        let mut stmt = self.t.conn().prepare_cached(&q.sql).map_err(sql)?;
        let mut rows = stmt.query(q.params().as_slice()).map_err(sql)?;
        let mut seen: HashSet<Ref> = HashSet::new();
        while let Some(r) = rows.next().map_err(sql)? {
            let c = self.canon(&r.get::<_, Ref>(0).map_err(sql)?)?;
            if seen.insert(c.clone()) && !f(self, c)? {
                break;
            }
        }
        Ok(())
    }

    /// `entity_count {kind?, limit?}`：别名类的个数（`limit` 给了最多数到它：逐行数，到 `limit` 就停，[each_class]）。
    fn entity_count(&mut self, req: &Value) -> Result<i64, String> {
        let kind = opt_str(req, "kind");
        let want = kind.and_then(EntKind::parse);
        if kind.is_some() && want.is_none() {
            return Ok(0);
        }
        // 协议 3 是 SQL 的 `LIMIT`：负数 = 不限，0 = 一个都不数。
        let limit = opt_int(req, "limit").filter(|l| *l >= 0);
        if limit == Some(0) {
            return Ok(0);
        }
        let mut n = 0i64;
        self.each_class(want, |r, c| {
            if matches!(r.definition(&c)?, Some((k, _)) if want.is_none_or(|w| w == k)) {
                n += 1;
            }
            Ok(limit.is_none_or(|l| n < l))
        })?;
        Ok(n)
    }

    /// `has_user_data {builtins}`：集合里有没有 `builtins`（内置实体的 ID，可以是任何一个盐下的存量 ID 或规范 ID）之外
    /// 的数据——别的身份记录，或任何修改（含标签操作）/ 日志 / 不认识的事件。
    ///
    /// **口径**（调用方 `SrsDbStore.hasUserData`：判成「没有」= profile 关联会直接改用对方 uid、不并入本机数据，所以只许
    /// 往「有」那边偏）：
    ///
    /// - 已清除的写入（[S_PURGED]）不算：用户自己要求抹掉的内容，协议 3 的投影里也没有它们。
    /// - 被支配的写入（`R_DOMINATED`）算：盖掉它的写入同在一个寄存器里，有它就有活着的写入，结论与协议 3 相同。
    /// - 扣住的删除（[crate::store::gen4::weigh::S_HELD]）算：扣住的前提是实体上有与它并发、没被清除的操作，那条操作本身已让结果为「有」，
    ///   与协议 3（扣住的删除不进投影、并发的那条进）结论相同。
    /// - 不可信作者的删除 / 清除（[crate::store::gen4::weigh::S_DISTRUSTED]）算：协议 3 把它们放在投影外的扣住表里、不算；这里有意更保守——它们是
    ///   真实存在、等用户确认信任的操作，判成「有」只会让关联走并入而不是改用，不会丢任何东西。唯一结论不同的情形是
    ///   「除内置实体外只有一条不可信设备的删除」。
    ///
    /// 代价：身份记录逐行看、碰到第一个非内置的类就停（[Reads::each_class]），之后三个 `EXISTS` 各自碰到第一行就停。
    fn has_user_data(&mut self, req: &Value) -> Result<bool, String> {
        let rules = builtin_rule_canon(
            &self
                .t
                .binding(self.col)?
                .map(|b| b.salts.into_iter().collect::<Vec<_>>())
                .unwrap_or_default(),
        );
        let mut builtins: HashSet<Ref> = HashSet::new();
        for c in canon_ids(&self.ix, need_list(req, "builtins")?)? {
            if let Some(r) = match &c {
                Ref::Uuid(b) => rules.get(b),
                Ref::Text(_) => None,
            } {
                builtins.insert(Ref::Uuid(*r));
            }
            builtins.insert(c);
        }
        let mut user = false;
        self.each_class(None, |_, c| {
            user = !builtins.contains(&c);
            Ok(!user)
        })?;
        if user {
            return Ok(true);
        }
        let mut q = Sel::of(self.col);
        let purged = q.int(S_PURGED);
        q.push(&format!(
            "SELECT EXISTS (SELECT 1 FROM reg_ix WHERE col = ?1 AND state != {purged}) \
             OR EXISTS (SELECT 1 FROM tag_ix WHERE col = ?1 AND state != {purged}) \
             OR EXISTS (SELECT 1 FROM log_ix WHERE col = ?1)"
        ));
        if q.scalar(self.t)? != 0 {
            return Ok(true);
        }
        Ok(!self.unknown_ops(Some(1))?.is_empty())
    }

    /// 集合里 `LegacyUnknown` 操作的原文（[limit] 条为止），按操作主键。
    fn unknown_ops(&self, limit: Option<usize>) -> Result<Vec<String>, String> {
        let devs: Vec<i64> = self
            .t
            .conn()
            .prepare_cached("SELECT dev FROM devs WHERE col = ?1 ORDER BY dev")
            .map_err(sql)?
            .query_map([self.col], |r| r.get(0))
            .map_err(sql)?
            .collect::<Result<_, _>>()
            .map_err(sql)?;
        let mut out = Vec::new();
        for dev in devs {
            let (lo, hi) = k_range(dev);
            let ks: Vec<i64> = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT k FROM ops WHERE k BETWEEN ?1 AND ?2 AND kind = ?3 ORDER BY k",
                )
                .map_err(sql)?
                .query_map(params![lo, hi, i64::from(KIND_LEGACY_UNKNOWN)], |r| {
                    r.get(0)
                })
                .map_err(sql)?
                .collect::<Result<_, _>>()
                .map_err(sql)?;
            for k in ks {
                if let Some(Body4::LegacyUnknown { json }) =
                    self.t.entry_by_key(k)?.as_ref().and_then(body_of)
                {
                    out.push(json);
                    if limit.is_some_and(|l| out.len() >= l) {
                        return Ok(out);
                    }
                }
            }
        }
        Ok(out)
    }

    // -------------------------------------------------------------- 修改记录

    /// 一个别名类按类判定活着的修改行：(修改键, 行 JSON, 服务器时刻)，按 (键, JSON) 排（模块文件头「顺序」；笔记的
    /// `tags` 是合成的那一行，[super::edit_rows]）。
    fn class_rows(
        &mut self,
        kind: EntKind,
        c: &Ref,
    ) -> Result<Vec<(String, String, Option<i64>)>, String> {
        super::edit_rows(self.t, &mut self.ix, kind, c, &self.profile)
    }

    /// `edits {kind, ids, key? | prefix?}`：一组实体（每个别名类一份）活着的修改记录（`e` 规范实体 ID, `j`, `st`）。
    /// `key` = 只要这一个字段键；`prefix` = 只要以它开头的。实体按 ID 的 SQLite 序，同一实体内按 (键, JSON)。
    ///
    /// 给了 `key` / `prefix` 时只判、只拼选中的键（[super::edit_rows_where]）：别的键的写入不读操作体、不拼行，笔记的
    /// 合成 `tags` 行只在选中 `tags` 时拼。删字段前数「有内容的笔记」（Dart `notesWithFieldContent` →
    /// `noteFieldKeyValues`）以前每条笔记都把全部字段的正文拼成行再丢掉，53 字段的类型 2.4 万条要十几秒。
    /// 契约：出的行 = 不限键时那些行里键选中的，逐行相同，只是不带旧戳的写入的 `ctx.cloud` 只列出的行的 dot
    /// （「行在选中的键里判」，[Index::class_lines_picked]）。每个键的寄存器（值、胜负、冲突）、选中键之间的「与删除
    /// 并发」都与不限键再按键筛相同；调用方（`_keyValues`）只取逐键的寄存器值。要整个实体
    /// 才答得了的（笔记的待裁决：删除见没见过**别的**键上的内容修改）不能拿限了键的读来算，要读不限键的。
    ///
    /// 行里的键是规范键（`f/<字段>` 等嵌着的 ID 换成规范 ID），所以 `key` 与 `prefix` 先按同一条规则归一
    /// （[Index::canonical_key]）再比：以一个完整 ID 结尾的前缀（`historyFrom/<卡>`、`f/<字段>`）换成规范 ID，请求给别名
    /// 成员的形也命中；不含 ID 的前缀（`notDup/`、`f/`）不变。停在 ID 中间的前缀（半截 UUID）无从归一，只按规范键的
    /// 文本比。
    ///
    /// `keys`（可选，G9-7）：调用方接下来要按哪些字段键取值（Dart `_currentValues` 记撤销的改前值）。回包 `keyCanon` 给
    /// 其中归一后不同的那些「请求键 → 规范键」（键里嵌着别名类的非规范成员，如持久化的带盐字段 ID），与 `canon` 同一
    /// 口径、只列不同的；调用方按它换成规范键取，不再为键另发 `canonical_ids`。
    #[allow(clippy::type_complexity)]
    fn edits(
        &mut self,
        req: &Value,
    ) -> Result<
        (
            Vec<u8>,
            serde_json::Map<String, Value>,
            serde_json::Map<String, Value>,
        ),
        String,
    > {
        let kind = need_kind(req, "kind")?;
        let mut key_canon = serde_json::Map::new();
        if let Some(keys) = req.get("keys").filter(|v| !v.is_null()) {
            for k in keys.as_array().ok_or("read edits: keys must be an array")? {
                let k = k.as_str().ok_or("read edits: keys must be strings")?;
                let c = self.ix.canonical_key(k)?;
                if c != k {
                    key_canon.insert(k.to_owned(), Value::String(c));
                }
            }
        }
        let (mut ids, canon) = canon_ids_echo(&self.ix, need_list(req, "ids")?)?;
        ids.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let key = match opt_str(req, "key") {
            Some(k) => Some(self.ix.canonical_key(k)?),
            None => None,
        };
        let prefix = match opt_str(req, "prefix") {
            Some("") => return Err("read edits: empty prefix".to_owned()),
            Some(p) => Some(self.ix.canonical_key(p)?),
            None => None,
        };
        let picked = |f: &str| {
            key.as_ref().is_none_or(|k| k == f)
                && prefix.as_ref().is_none_or(|p| f.starts_with(p.as_str()))
        };
        let filter: Option<&dyn Fn(&str) -> bool> = if key.is_some() || prefix.is_some() {
            Some(&picked)
        } else {
            None
        };
        let mut out = Table::new(&[("e", KIND_STR), ("j", KIND_STR), ("st", KIND_OPT_I64)]);
        for c in ids {
            for (_, j, st) in
                super::edit_rows_where(self.t, &mut self.ix, kind, &c, &self.profile, filter)?
            {
                out.push(vec![Cell::S(c.text()), Cell::S(j), Cell::OptI(st)])?;
            }
        }
        Ok((out.encode(), canon, key_canon))
    }

    /// `note_fields {ids, fields}`：一组笔记里 [fields] 这几个字段的生效原文，列 `id`（规范笔记 ID）、`k`（规范字段 ID）、
    /// `s`（原文，与 `note_views` 表 `f` 同值）。没写过的字段不出行。只读这几个键的胜者（[super::note_content]）：成批只要
    /// 几个短字段的调用方（按词频重排新卡、数一个字段有没有内容）不为它们读回整条笔记的正文与修改记录。
    fn note_fields(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut keys: HashSet<String> = HashSet::new();
        for f in need_list(req, "fields")?
            .as_array()
            .ok_or("note_fields: fields must be an array")?
        {
            let f = f.as_str().ok_or("note_fields: fields must be strings")?;
            keys.insert(self.ix.canonical_key(&format!("f/{f}"))?);
        }
        let want = |k: &str| keys.contains(k);
        let mut out = Table::new(&[("id", KIND_STR), ("k", KIND_STR), ("s", KIND_STR)]);
        for c in canon_ids(&self.ix, need_list(req, "ids")?)? {
            for (k, s) in super::note_content(self.t, &mut self.ix, &c, Some(&want))?.values {
                out.push(vec![Cell::S(c.text()), Cell::S(k), Cell::S(s)])?;
            }
        }
        Ok(out.encode())
    }

    /// `note_views {ids}`：一组笔记（每个别名类一份，按 ID 的 SQLite 序）的物化，寄存器与视图在内核里就地算好——读出来的
    /// 修改行对象直接交给寄存器内核（`registers::note_entity_of_objects`），宿主不再把 `edits` 的行送回内核
    /// `ffsrs_materialize` 一遍（行 JSON 出内核、回内核、再解析一遍，每条笔记几十 KB 的字段正文多走三遍，BUG-5572）。
    ///
    /// - 表 `t`：`id` 规范笔记 ID、`v` = `materialize` 的 `note` 组那一项（`r` 寄存器 / `d` / `x` / `v` 视图）的 JSON，
    ///   只是视图里没有字段 `f`；`n` 这条笔记的修改行数、`nf` 字段数。
    /// - 表 `f`（[NOTE_FIELDS_TABLE]）：视图的字段 `f` 原样搬出来（`k` 字段 ID、`s` 正文，按 `f` 的顺序），全部笔记按 `t`
    ///   的顺序首尾相接、每条 `nf` 行：字段正文（释义 HTML 每个几十 KB）不进 JSON，两边都不转义 / 解析它。
    /// - 表 `e`（[NOTE_EDITS_TABLE]）：全部笔记的修改行按 `t` 的顺序首尾相接，每条笔记 `n` 行（`j` 行 JSON、`st` 服务器
    ///   时刻）；与 `edits {kind: note, ids}` 交出的逐行相同（含合成 `tags` 行），`v` 里寄存器的下标指向这条笔记自己那一段。
    /// - 没有身份记录、或身份记录不是笔记的 ID 不出行。JSON 带 `canon`（同 `edits`）。
    fn note_views(&mut self, req: &Value, files: &mut Files) -> Result<Value, String> {
        let (mut ids, canon) = canon_ids_echo(&self.ix, need_list(req, "ids")?)?;
        ids.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let mut notes = Table::new(&[
            ("id", KIND_STR),
            ("v", KIND_STR),
            ("n", KIND_I64),
            ("nf", KIND_I64),
        ]);
        let mut edits = Table::new(&[("j", KIND_STR), ("st", KIND_OPT_I64)]);
        let mut fields = Table::new(&[("k", KIND_STR), ("s", KIND_STR)]);
        for c in ids {
            let payload = match self.ix.definition(&c)? {
                Some((k, _, d)) if k == EntKind::Note as i64 => d,
                _ => continue,
            };
            let rows = super::note_edit_rows_objects(self.t, &mut self.ix, &c, &self.profile)?;
            let n = rows.len() as i64;
            let mut objects = Vec::with_capacity(rows.len());
            for (_, j, st, obj) in rows {
                edits.push(vec![Cell::S(j), Cell::OptI(st)])?;
                objects.push((obj, st));
            }
            let mut v = crate::registers::note_entity_of_objects(&payload, objects)?;
            // 字段正文不进 `v`：原样进表 `f` 的字符串列，两边都不按 JSON 转义 / 解析它（几十 KB 的释义 HTML）。
            let fs = match v
                .get_mut("v")
                .and_then(Value::as_object_mut)
                .and_then(|m| m.remove("f"))
            {
                Some(Value::Array(fs)) => fs,
                _ => return Err("note_views: view has no fields".to_owned()),
            };
            let nf = fs.len() as i64;
            for f in fs {
                let Value::Array(mut kv) = f else {
                    return Err("note_views: bad field".to_owned());
                };
                let (Some(Value::String(text)), Some(Value::String(key))) = (kv.pop(), kv.pop())
                else {
                    return Err("note_views: bad field".to_owned());
                };
                fields.push(vec![Cell::S(key), Cell::S(text)])?;
            }
            notes.push(vec![
                Cell::S(c.text()),
                Cell::S(canonical(&v)),
                Cell::I(n),
                Cell::I(nf),
            ])?;
        }
        files.push((TABLE.to_owned(), notes.encode()));
        files.push((NOTE_EDITS_TABLE.to_owned(), edits.encode()));
        files.push((NOTE_FIELDS_TABLE.to_owned(), fields.encode()));
        Ok(if canon.is_empty() {
            json!({})
        } else {
            json!({ "canon": canon })
        })
    }

    /// `deck_tree`（[kind] = 牌组，全部牌组）与 `note_type_views {ids?}`（[kind] = 笔记类型；`ids` 不给 = 全部）：
    /// 一组配置类实体（每个别名类一份，按 ID 的 SQLite 序）的物化，寄存器与视图在内核里就地算好，和 `note_views`
    /// 同一个做法——宿主不再 `read entities` + `read edits` 读出来、整块送回 `ffsrs_materialize`（两跳），也不必按
    /// 修订号自己缓存原料。已删除的照出（视图里带删除时刻，调用方自己筛）。
    ///
    /// - 表 `t`：`id` 规范 ID、`v` = `materialize` 的 `deck` / `notetype` 组那一项（`r` 寄存器 / `d` / `x` / `v` 视图）
    ///   的规范 JSON、`n` 这个实体的修改行数。
    /// - 表 `e`（[NOTE_EDITS_TABLE]）：全部实体的修改行按 `t` 的顺序首尾相接，每个 `n` 行（`j` 行 JSON、`st` 服务器
    ///   时刻）；与 `edits {kind, ids}` 交出的逐行相同，`v` 里寄存器的下标指向这个实体自己那一段。
    /// - 没有身份记录、或身份记录不是这个种类的 ID 不出行。JSON 带 `canon`（同 `edits`；不给 `ids` 时没有）。
    /// - 笔记类型：内置类型的代码默认值取这个集合的缓存配置（`cache.rs` [Index::cache_config]，同缓存层与媒体回收的
    ///   口径）；配置没设就明确报错，不拿「没有默认值」物化出一份缺字段的视图。
    fn config_views(
        &mut self,
        kind: EntKind,
        ids: Option<&Value>,
        files: &mut Files,
    ) -> Result<Value, String> {
        let (ids, canon) = match ids {
            Some(ids) => canon_ids_echo(&self.ix, ids)?,
            None => (
                self.all_entities(Some(kind))?.into_iter().collect(),
                serde_json::Map::new(),
            ),
        };
        self.push_config_views(kind, ids, TABLE, NOTE_EDITS_TABLE, files)?;
        Ok(if canon.is_empty() {
            json!({})
        } else {
            json!({ "canon": canon })
        })
    }

    /// 把一组配置类实体的视图与修改行分别写进 [files] 的 [views_name] / [edits_name] 两张表
    /// （[config_views] 与 `deck_new_cards` 共用）。
    fn push_config_views(
        &mut self,
        kind: EntKind,
        mut ids: Vec<Ref>,
        views_name: &str,
        edits_name: &str,
        files: &mut Files,
    ) -> Result<(), String> {
        ids.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let cfg = match kind {
            EntKind::NoteType if !ids.is_empty() => Some(self.ix.cache_config()?.ok_or(
                "read note_type_views: this collection has no cache config yet (cache_config_set)",
            )?),
            _ => None,
        };
        let mut views = Table::new(&[("id", KIND_STR), ("v", KIND_STR), ("n", KIND_I64)]);
        let mut edits = Table::new(&[("j", KIND_STR), ("st", KIND_OPT_I64)]);
        for c in ids {
            let payload = match self.ix.definition(&c)? {
                Some((k, _, d)) if k == kind as i64 => d,
                _ => continue,
            };
            let rows = self.class_rows(kind, &c)?;
            let v = {
                let stored: Vec<crate::registers::StoredEdit<'_>> = rows
                    .iter()
                    .map(|(_, j, st)| (j.as_str(), *st, None))
                    .collect();
                match &cfg {
                    Some(cfg) => crate::registers::note_type_entity_of(
                        &payload,
                        &stored,
                        &cfg.builtin_of(&payload),
                    )?,
                    None => crate::registers::deck_entity_of(&payload, &stored)?,
                }
            };
            let n = rows.len() as i64;
            for (_, j, st) in rows {
                edits.push(vec![Cell::S(j), Cell::OptI(st)])?;
            }
            views.push(vec![Cell::S(c.text()), Cell::S(canonical(&v)), Cell::I(n)])?;
        }
        files.push((views_name.to_owned(), views.encode()));
        files.push((edits_name.to_owned(), edits.encode()));
        Ok(())
    }

    /// 全部活着的「后继卡 → `historyFrom/<前身卡>`」规范链接（[successors] 与 [history_owners] 共用）。
    fn successor_links(&mut self) -> Result<Vec<(Ref, String)>, String> {
        // 紧凑键 `historyFrom/<UUID>` 的首字节（`gen4::name` 的前缀表）：这一段就是全部 UUID 目标的链接。
        let tag = key_bytes("historyFrom/00000000-0000-0000-0000-000000000000")[0];
        if tag == 0 {
            return Err("gen4 read: historyFrom keys have no compact form".to_owned());
        }
        let mut q = Sel::of(self.col);
        let lo = q.bind_blob(vec![tag]);
        let hi = q.bind_blob(vec![tag + 1]);
        let live = q.int(R_LIVE);
        q.push(&format!(
            "SELECT DISTINCT ent, key FROM reg_ix WHERE col = ?1 AND ekind = {} \
             AND key >= {lo} AND key < {hi} AND state >= {live}",
            EntKind::Card as i64
        ));
        let mut raw: Vec<(Ref, Vec<u8>)> = Vec::new();
        q.each(self.t, |r| {
            raw.push((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?));
            Ok(())
        })?;
        let mut links: BTreeSet<((u8, Vec<u8>), String, Ref)> = BTreeSet::new();
        for (ent, key) in raw {
            let c = self.canon(&ent)?;
            let k = self.ix.canonical_key(&key_text(&key)?)?;
            let (o, b) = sql_order(&c);
            links.insert(((o, b.to_vec()), k, c));
        }
        Ok(links.into_iter().map(|(_, k, c)| (c, k)).collect())
    }

    /// `successors`：全部「前身卡 → 后继卡」链接（`entity_id` 规范后继卡, `field_key` = `historyFrom/<规范前身卡>`），
    /// 去重、按 (后继, 键) 排。只看活着的写入（协议 3 投影里的行）。
    fn successors(&mut self) -> Result<Vec<u8>, String> {
        let mut out = Table::new(&[("entity_id", KIND_STR), ("field_key", KIND_STR)]);
        for (c, k) in self.successor_links()? {
            out.push(vec![Cell::S(c.text()), Cell::S(k)])?;
        }
        Ok(out.encode())
    }

    /// `history_owners {cards?}`：前身卡 → 继承它历史的可见卡（`pred`, `heir`）。
    ///
    /// - 省略 `cards`（`historyOwnerIndex`）：全库前身归属；前身自己还可见（`hidden = 0`）的排除。
    /// - 给出 `cards`（`visibleHeirsOf`）：只沿给定卡的后继链接扩，返回血统含给定卡（跳过自身）的最小可见后继。
    /// 一次读快照内完成（取代 Dart 侧 `successors` + `cards` + 分块 `lineages` + `cards` 多跳往返）。
    fn history_owners(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        const PREFIX: &str = "historyFrom/";
        let mut out_table = Table::new(&[("pred", KIND_STR), ("heir", KIND_STR)]);
        let filter_cards = list(req, "cards")?;
        let wanted: Option<HashSet<String>> = match filter_cards {
            None => None,
            Some(v) => {
                let ids: HashSet<String> = canon_ids(&self.ix, v)?
                    .into_iter()
                    .map(|r| r.text())
                    .collect();
                if ids.is_empty() {
                    return Ok(out_table.encode());
                }
                Some(ids)
            }
        };
        let links = self.successor_links()?;
        if links.is_empty() {
            return Ok(out_table.encode());
        }
        let candidates: Vec<Ref> = match &wanted {
            None => {
                let mut set: BTreeSet<Ref> = BTreeSet::new();
                for (succ, _) in &links {
                    set.insert(succ.clone());
                }
                set.into_iter().collect()
            }
            Some(want) => {
                let mut by_pred: BTreeMap<&str, Vec<&Ref>> = BTreeMap::new();
                for (succ, key) in &links {
                    if let Some(pred) = key.strip_prefix(PREFIX) {
                        by_pred.entry(pred).or_default().push(succ);
                    }
                }
                let mut seen: BTreeSet<String> = BTreeSet::new();
                let mut frontier: Vec<String> = want.iter().cloned().collect();
                while let Some(cur) = frontier.pop() {
                    if let Some(nexts) = by_pred.get(cur.as_str()) {
                        for n in nexts {
                            let nt = n.text();
                            if seen.insert(nt.clone()) {
                                frontier.push(nt);
                            }
                        }
                    }
                }
                if seen.is_empty() {
                    return Ok(out_table.encode());
                }
                seen.into_iter().map(|s| ref_of(&s)).collect()
            }
        };
        let mut visible = self.visible_card_ids(&candidates)?;
        if visible.is_empty() {
            return Ok(out_table.encode());
        }
        visible.sort_by(|a, b| crate::ordering::cmp_utf16(a, b));
        let lineages = super::lineage::lineages_in(&mut self.ix, &visible)?;
        let mut owners: BTreeMap<String, String> = BTreeMap::new();
        for (k, lineage) in lineages.iter().enumerate() {
            for pred in lineage.iter().skip(1) {
                if wanted.as_ref().is_some_and(|want| !want.contains(pred)) {
                    continue;
                }
                owners
                    .entry(pred.clone())
                    .or_insert_with(|| visible[k].clone());
            }
        }
        // `historyOwnerIndex`：前身自己还可见（没被换掉）时它的日志仍归它自己。
        if wanted.is_none() && !owners.is_empty() {
            let pred_refs: Vec<Ref> = owners.keys().map(|s| ref_of(s)).collect();
            for vis in self.visible_card_ids(&pred_refs)? {
                owners.remove(&vis);
            }
        }
        for (pred, heir) in owners {
            out_table.push(vec![Cell::S(pred), Cell::S(heir)])?;
        }
        Ok(out_table.encode())
    }

    /// [ids] 里此刻在 `cards` 缓存表中可见（`hidden = 0`）的规范卡 ID。
    fn visible_card_ids(&self, ids: &[Ref]) -> Result<Vec<String>, String> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut q = Sel::of(self.col);
        let sub = q.ids(ids);
        q.push(&format!(
            "SELECT c.id FROM {sub} AS want CROSS JOIN cards c \
             ON c.col = ?1 AND c.id = want.v WHERE c.hidden = 0"
        ));
        let mut out = Vec::new();
        q.each(self.t, |r| {
            let id: Ref = r.get(0).map_err(sql)?;
            out.push(id.text());
            Ok(())
        })?;
        Ok(out)
    }

    /// `conflict_edits {rules, kind?, id?}`：按类判定后**可能有值不同的并发写入**的寄存器上活着的全部写入（`k` 种类,
    /// `i` 规范实体, `f` 规范键, `j`, `st`），只看 `rules` 圈定的类别（[Rules]，键按规范形比）；`kind` + `id` 给了只看
    /// 这一个实体。调用方（Dart `syncConflicts`）拿这些行交给寄存器内核再判、只留有可见败者的：这里保证不漏任何一个
    /// 按类判有冲突的寄存器（[Index::class_conflict_lines]），同值的并发写入（两台设备各导入同一个包后每条笔记的
    /// 「所属牌组」）不再交回去（协议 3 交回全部「还留着两条以上记录」的，Dart 判完丢掉）。行里不带旧戳的写入的
    /// 上下文只回答「见没见过别的交回的行」（同一个寄存器内的支配判定只看这些）。
    ///
    /// 先按 `rules` 筛键再读操作体：不追踪的键（笔记字段正文、笔记的合成 `tags` 行）不读（BUG-3947，协议 3 在 SQL 里
    /// 用 `class_filter` 先筛）。候选实体见 [Reads::conflict_candidates]。
    fn conflict_edits(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut out = Table::new(&[
            ("k", KIND_STR),
            ("i", KIND_STR),
            ("f", KIND_STR),
            ("j", KIND_STR),
            ("st", KIND_OPT_I64),
        ]);
        // 归回的写入者表与内置规则表在这一条命令里不变（同一个读快照）：每个候选实体都要，读一次（同 `browse.rs`）。
        for (kind, c, rows) in self.read_pass(|r| r.conflict_groups(req))? {
            for (f, j, st) in rows {
                out.push(vec![
                    Cell::S(kind.wire().to_owned()),
                    Cell::S(c.text()),
                    Cell::S(f),
                    Cell::S(j),
                    Cell::OptI(st),
                ])?;
            }
        }
        Ok(out.encode())
    }

    /// `attention {rules}`：冲突中心与角标要的几个数，一条命令一个读快照（Dart `SrsDbStore.attentionCounts`）：
    ///
    /// - `conflicts`：有看得见的被覆盖候选的寄存器数（`rules` 同 [Reads::conflict_edits]；判据是寄存器内核的
    ///   `visible_losers`，Dart `syncConflicts` 列出来的就是它们）；
    /// - `held`：被并发改动扣住的删除（`conflicts` 命令的项数，`center.rs`）；
    /// - `devices`：待确认信任的别的设备（`status` 里 `trust = pending` 的行，`writes_local.rs`）；
    /// - `duplicates`：重复建议的组数（[Reads::dup_rows]）；
    /// - `pending`：待裁决笔记数。
    ///
    /// 只数不列：以前角标把五份清单各读一遍再取长度，其中 `status` 为了用不到的操作总数把整张操作表数一遍。
    fn attention(&mut self, req: &Value) -> Result<Value, String> {
        let mut conflicts = 0;
        for (_, _, rows) in self.read_pass(|r| r.conflict_groups(req))? {
            let edits: Vec<registers::StoredEdit<'_>> = rows
                .iter()
                .map(|(_, j, st)| (j.as_str(), *st, None))
                .collect();
            conflicts += i64::from(registers::has_visible_losers(&edits)?);
        }
        let held: usize = self
            .ix
            .holds()?
            .iter()
            .map(|h| {
                [h.edits, h.reviews, h.moves]
                    .iter()
                    .filter(|n| **n > 0)
                    .count()
            })
            .sum();
        let dups = self.dup_rows()?;
        let groups = dups.chunk_by(|a, b| a.key() == b.key()).count();
        Ok(json!({
            "conflicts": conflicts,
            "held": held,
            "devices": super::writes_local::pending_trust(self.t, self.col)?,
            "duplicates": groups,
            "pending": self.pending_notes()?,
        }))
    }

    fn conflict_groups(&mut self, req: &Value) -> Result<Vec<ConflictGroup>, String> {
        let rules = Rules::parse(&self.ix, req.get("rules").ok_or("read: missing rules")?)?;
        let only = match (opt_str(req, "kind"), opt_str(req, "id")) {
            (Some(kind), Some(id)) => Some((
                EntKind::parse(kind).ok_or_else(|| format!("read: unknown entity kind {kind}"))?,
                self.canon(&ref_of(id))?,
            )),
            (None, None) => None,
            _ => return Err("read conflict_edits: kind and id go together".into()),
        };
        let candidates: BTreeSet<Candidate> = match only {
            Some((k, c)) => {
                let (o, b) = sql_order(&c);
                BTreeSet::from([(k as i64, (o, b.to_vec()), c.clone())])
            }
            None => self.conflict_candidates(&rules)?,
        };
        let mut out: Vec<ConflictGroup> = Vec::new();
        for (k, _, c) in candidates {
            let kind = ent_kind(k)?;
            if !rules.touches(kind) {
                continue;
            }
            // 笔记的 `tags` 寄存器不出（读命令只出那一行合成行，`super::edit_rows`；它只有一行，不会成冲突）。
            let tracks = |f: &str| !(kind == EntKind::Note && f == "tags") && rules.tracks(kind, f);
            let pre = |raw: &str| rules.may_track(kind, raw);
            let mut rows: Vec<EditRow> =
                self.ix
                    .class_conflict_lines(kind, &c, &pre, &tracks, &self.profile)?;
            rows.sort();
            for group in rows.chunk_by(|a, b| a.0 == b.0) {
                if group.len() > 1 {
                    out.push((kind, c.clone(), group.to_vec()));
                }
            }
        }
        Ok(out)
    }

    /// [Reads::conflict_edits] 的候选 (种类, 排序键, 规范实体)：按类判可能有冲突的寄存器所在的全部别名类，不多拉。
    /// 一个寄存器按类判有冲突只有这几种来路（[Index::class_conflict_lines]）：
    ///
    /// 1. 单一原值寄存器、没碰归回写入者：原值判下就有 [R_CONFLICT] 的写入；
    /// 2. 别名类里不止一个成员在这种实体下有寄存器行（跨成员并起来）——只数**有行的**成员：迁移来的库里每个实体都
    ///    带一条旧 ID 的别名、规范 ID 自己没有行，按「类里有别名」取会把整库每个实体都拉进来；
    /// 3. 同一个实体的两个原值键归一成同一个规范键（键里嵌的 ID 有别名，[Reads::merged_key_candidates]）；
    /// 4. 有归回的写入者时：碰到它的寄存器按类重判，换名可能改变支配——参与判定的不止一条写入（或有扣住的删除）的
    ///    寄存器才判得出冲突，它一定有一条不是 [R_WINNER] 的行；没有归回写入者时这一种不存在。
    fn conflict_candidates(&mut self, rules: &Rules) -> Result<BTreeSet<Candidate>, String> {
        let renamed = self.ix.pass_writers.as_ref().is_some_and(|w| !w.is_empty());
        let mut raw: Vec<(i64, Ref)> = Vec::new();
        // 一趟按 (种类, 实体) 汇总：有没有冲突的写入、有没有不是胜者的写入，连同实体的规范 ID（别名表的主键点查）。
        let mut q = Sel::of(self.col);
        let conflict = q.int(R_CONFLICT);
        let winner = q.int(R_WINNER);
        q.push(&format!(
            "SELECT g.ekind, g.ent, a.canon, g.c, g.n FROM \
             (SELECT ekind, ent, MAX(state = {conflict}) AS c, MAX(state != {winner}) AS n \
              FROM reg_ix WHERE col = ?1 GROUP BY ekind, ent) g \
             LEFT JOIN alias_ix a ON a.col = ?1 AND a.id = g.ent"
        ));
        let mut members: BTreeMap<(i64, Ref), usize> = BTreeMap::new();
        q.each(self.t, |r| {
            let ekind: i64 = r.get(0).map_err(sql)?;
            let ent: Ref = r.get(1).map_err(sql)?;
            let canon: Option<Ref> = r.get(2).map_err(sql)?;
            let (c, n): (bool, bool) = (r.get(3).map_err(sql)?, r.get(4).map_err(sql)?);
            if !ent_kind(ekind).is_ok_and(|k| rules.touches(k)) {
                return Ok(());
            }
            // 与 [Index::canonical] 同一个口径：只有 UUID 查别名表。
            let canon = match (&ent, canon) {
                (Ref::Uuid(_), Some(c)) => c,
                _ => ent,
            };
            if c || (renamed && n) {
                raw.push((ekind, canon.clone()));
            }
            *members.entry((ekind, canon)).or_default() += 1;
            Ok(())
        })?;
        raw.extend(
            members
                .into_iter()
                .filter(|&(_, n)| n > 1)
                .map(|(key, _)| key),
        );
        raw.extend(self.merged_key_candidates(rules)?);
        let mut out = BTreeSet::new();
        for (k, c) in raw {
            let (o, b) = sql_order(&c);
            out.insert((k, (o, b.to_vec()), c));
        }
        Ok(out)
    }

    /// [Reads::conflict_candidates] 第 3 种：同一个原值实体下两个原值键归一成同一个规范键的 (种类, 规范实体)。只扫
    /// `rules` 可能追踪嵌 ID 键族的种类，只取嵌着 ID 的键（紧凑形 tag 不是 0 的，或文本形的 `fieldDesc/`；哪些键嵌
    /// ID 只认 `alias.rs` 的 `key_ids_by`）。
    fn merged_key_candidates(&mut self, rules: &Rules) -> Result<Vec<(i64, Ref)>, String> {
        let mut out = Vec::new();
        for kind in EntKind::ALL {
            if !rules.may_track_embedded(kind) {
                continue;
            }
            let mut q = Sel::of(self.col);
            let ekind = q.int(kind as i64);
            let desc = q.bind_blob(b"fieldDesc/".to_vec());
            q.push(&format!(
                "SELECT ent, key FROM reg_ix WHERE col = ?1 AND ekind = {ekind} \
                 AND (key >= x'01' OR instr(key, {desc}) > 0) GROUP BY ent, key"
            ));
            let mut keys: Vec<(Ref, Vec<u8>)> = Vec::new();
            q.each(self.t, |r| {
                keys.push((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?));
                Ok(())
            })?;
            // (原值实体, 规范键) → 有几个原值键。
            let mut seen: BTreeMap<(Ref, String), usize> = BTreeMap::new();
            for (ent, key) in keys {
                let text = key_text(&key)?;
                if !embeds_id(&text) || !rules.may_track(kind, &text) {
                    continue;
                }
                *seen
                    .entry((ent, self.ix.canonical_key(&text)?))
                    .or_default() += 1;
            }
            for ((ent, _), n) in seen {
                if n > 1 {
                    out.push((kind as i64, self.canon(&ent)?));
                }
            }
        }
        Ok(out)
    }

    /// `style_candidates {after, limit}`：笔记字段（`f/` 键）活着的写入里值带内联 `<style>` 块的，按操作主键游标取下一批
    /// （`rid` = 操作主键, `id` = 修改记录 ID, `json` = 这条写入的原值修改行）。存量样式去重的取数步。
    fn style_candidates(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let (after, limit) = (need_int(req, "after")?, need_int(req, "limit")?);
        let limit = usize::try_from(limit.max(0)).unwrap_or(usize::MAX);
        let mut out = Table::new(&[("rid", KIND_I64), ("id", KIND_STR), ("json", KIND_STR)]);
        let mut n = 0usize;
        for k in self.edit_keys_after(after)? {
            if n >= limit {
                break;
            }
            // 先只解值（便宜），命中了再解整条。
            let Some(v) = self.t.edit_value(k)? else {
                continue;
            };
            if !v.contains("<style>") {
                continue;
            }
            let Some(e) = self.t.edit_read(k, false)? else {
                continue;
            };
            let ed = &e.head;
            if ed.kind != EntKind::Note || !ed.key.starts_with("f/") {
                continue;
            }
            if !self.is_live(EntKind::Note, &ref_of(&ed.entity.text()), &ed.key, k)? {
                continue;
            }
            let line = self
                .ix
                .edit_lines_as(&[k], &|_| true, None, &self.profile)?
                .into_iter()
                .next()
                .ok_or("gen4 read: an edit gave no line")?;
            out.push(vec![
                Cell::I(k),
                Cell::S(edit_id_of(&ed.stamp, &e.id)),
                Cell::S(line.json),
            ])?;
            n += 1;
        }
        Ok(out.encode())
    }

    /// 集合里主键大于 [after] 的修改操作的主键，升序（逐台设备按主键段取）。
    fn edit_keys_after(&self, after: i64) -> Result<Vec<i64>, String> {
        let devs: Vec<i64> = self
            .t
            .conn()
            .prepare_cached("SELECT dev FROM devs WHERE col = ?1 ORDER BY dev")
            .map_err(sql)?
            .query_map([self.col], |r| r.get(0))
            .map_err(sql)?
            .collect::<Result<_, _>>()
            .map_err(sql)?;
        let mut out = Vec::new();
        for dev in devs {
            let (lo, hi) = k_range(dev);
            if hi <= after {
                continue;
            }
            let rows = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT k FROM ops WHERE k > ?1 AND k <= ?2 AND kind = ?3 ORDER BY k",
                )
                .map_err(sql)?
                .query_map(params![after.max(lo - 1), hi, i64::from(KIND_EDIT)], |r| {
                    r.get::<_, i64>(0)
                })
                .map_err(sql)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(sql)?;
            out.extend(rows);
        }
        Ok(out)
    }

    /// 这条写入（主键 [k]）在它原值寄存器里活着（`reg_ix.state >= R_LIVE`）。
    fn is_live(&self, kind: EntKind, ent: &Ref, key: &str, k: i64) -> Result<bool, String> {
        let state: Option<i64> = self
            .t
            .conn()
            .prepare_cached(
                "SELECT state FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 AND key = ?4 AND k = ?5",
            )
            .map_err(sql)?
            .query_row(
                params![self.col, kind as i64, ent, key_bytes(key), k],
                |r| r.get(0),
            )
            .map(Some)
            .or_else(|e| match e {
                rusqlite::Error::QueryReturnedNoRows => Ok(None),
                e => Err(e),
            })
            .map_err(sql)?;
        Ok(state.is_some_and(|s| s >= R_LIVE))
    }

    /// 笔记字段（`f/` 键）活着的写入：(原值实体, 值的规范 JSON 文本) 交给 [f]。
    fn each_live_note_field(
        &self,
        mut f: impl FnMut(&Ref, &str) -> Result<(), String>,
    ) -> Result<(), String> {
        let mut q = Sel::of(self.col);
        let live = q.int(R_LIVE);
        q.push(&format!(
            "SELECT ent, key, k FROM reg_ix WHERE col = ?1 AND ekind = {} AND state >= {live}",
            EntKind::Note as i64
        ));
        let mut rows: Vec<(Ref, Vec<u8>, i64)> = Vec::new();
        q.each(self.t, |r| {
            rows.push((
                r.get(0).map_err(sql)?,
                r.get(1).map_err(sql)?,
                r.get(2).map_err(sql)?,
            ));
            Ok(())
        })?;
        for (ent, key, k) in rows {
            if !key_text(&key)?.starts_with("f/") {
                continue;
            }
            if let Some(v) = self.t.edit_value(k)? {
                f(&ent, &v)?;
            }
        }
        Ok(())
    }

    /// `source_note_candidates {needle}`：活着的字段（`f/` 键）写入的值里出现 `needle`（ASCII 不分大小写，同协议 3 的
    /// `LIKE`）的规范笔记 ID（去重、按 ID 排；只是候选）。
    fn source_note_candidates(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let needle = need_str(req, "needle")?;
        let mut hits: BTreeSet<Ref> = BTreeSet::new();
        self.each_live_note_field(|ent, v| {
            if like_contains(v, needle) {
                hits.insert(ent.clone());
            }
            Ok(())
        })?;
        let mut ids: Vec<Ref> = Vec::new();
        for h in hits {
            let c = self.canon(&h)?;
            if !ids.contains(&c) {
                ids.push(c);
            }
        }
        ids.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let mut out = Table::new(&[("id", KIND_STR)]);
        for c in ids {
            out.push(vec![Cell::S(c.text())])?;
        }
        Ok(out.encode())
    }

    /// `lapis_backfill {pairs, to? | notes?}`：来源键上有非空文本（两端只去空格，同 SQLite `trim`）、目标键上没有任何
    /// 活着写入的笔记（规范 ID，去重、按 ID 排）。`to` = 当前类型是它的未删除笔记（笔记缓存）；`notes` = 只在这些里找。
    /// 键按规范形比（按类判定的修改行里键是规范形）。
    fn lapis_backfill(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut pairs: Vec<(String, String)> = Vec::new();
        for p in need_list(req, "pairs")?.as_array().into_iter().flatten() {
            let (Some(src), Some(dst)) = (
                p.get(0).and_then(Value::as_str),
                p.get(1).and_then(Value::as_str),
            ) else {
                continue;
            };
            pairs.push((self.ix.canonical_key(src)?, self.ix.canonical_key(dst)?));
        }
        let notes: Vec<Ref> = match list(req, "notes")? {
            Some(ids) => canon_ids(&self.ix, ids)?,
            None => {
                let to = self.canon(&ref_of(need_str(req, "to")?))?;
                let mut q = Sel::of(self.col);
                let p = q.id(&to);
                q.push(&format!(
                    "SELECT id FROM notes WHERE col = ?1 AND note_type_id = {p} AND deleted_at IS NULL"
                ));
                let mut ids = Vec::new();
                q.each(self.t, |r| {
                    ids.push(r.get::<_, Ref>(0).map_err(sql)?);
                    Ok(())
                })?;
                ids
            }
        };
        // 只看来源与目标这几个键（[super::edit_rows_where]）：别的字段的正文不读。
        let wanted: HashSet<&str> = pairs
            .iter()
            .flat_map(|(src, dst)| [src.as_str(), dst.as_str()])
            .collect();
        let picked = |f: &str| wanted.contains(f);
        let mut hits: Vec<Ref> = Vec::new();
        for n in notes {
            let rows = super::edit_rows_where(
                self.t,
                &mut self.ix,
                EntKind::Note,
                &n,
                &self.profile,
                Some(&picked),
            )?;
            let keys: HashSet<&str> = rows.iter().map(|r| r.0.as_str()).collect();
            let hit = pairs.iter().any(|(src, dst)| {
                !keys.contains(dst.as_str())
                    && rows.iter().filter(|r| r.0 == *src).any(|r| {
                        serde_json::from_str::<Value>(&r.1)
                            .ok()
                            .and_then(|v| v.get("v").and_then(Value::as_str).map(str::to_owned))
                            .is_some_and(|s| !s.trim_matches(' ').is_empty())
                    })
            });
            if hit && !hits.contains(&n) {
                hits.push(n);
            }
        }
        hits.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let mut out = Table::new(&[("id", KIND_STR)]);
        for n in hits {
            out.push(vec![Cell::S(n.text())])?;
        }
        Ok(out.encode())
    }

    // -------------------------------------------------------------- 复习日志

    /// `logs {cards}`：一组卡（每个别名类一份）的日志（`id` 规范日志 ID, `card_id` 规范卡, `json`, `st`, `oid`）：每个规范
    /// 日志 ID 一条代表（`cache.rs` `card_logs`）。卡按 ID 序，卡内按 (发生时刻, 操作主键)。`oid` = 别名归一前的原值日志 ID
    /// （与 `id` 相同时为空，`cache.rs` `LogIn::order_id`）：同一事件的几份副本按它排序、选代表（BUG-5476），Dart 的
    /// `SrsCardHistory` 把它交给列模式选取（history.rs `select_columns`），与内核的排程、统计选同一份。
    ///
    /// 整批卡所在的 historyFrom 连通分量一起重放一遍（`cache.rs` `replayed_logs`），不逐卡各重建一遍：同一个历史族的卡
    /// 以前每张都把整个族的 `card_logs` 重读、重放一次（真库 4096 张卡调 6104 次 `card_logs`、56690 次 `log_at`，交回的
    /// 只有 39971 条，BUG-5572）。每个连通分量的重放与只给它一张卡时逐字相同（分量之间没有链接，链尾按分量各自重放）。
    fn logs(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let cards = canon_ids(&self.ix, need_list(req, "cards")?)?;
        self.encode_replayed_logs(cards)
    }

    /// 把一组（规范、已去重）卡的重放后日志编码成 `FCL1` 表（[logs] 与 [card_histories] 共用）。
    fn encode_replayed_logs(&mut self, mut cards: Vec<Ref>) -> Result<Vec<u8>, String> {
        cards.sort_by(|a, b| sql_order(a).cmp(&sql_order(b)));
        let mut by_card = if cards.is_empty() {
            std::collections::HashMap::new()
        } else {
            self.ix.replayed_logs(&cards.iter().cloned().collect())?
        };
        let mut out = Table::new(&[
            ("id", KIND_STR),
            ("card_id", KIND_STR),
            ("json", KIND_STR),
            ("st", KIND_OPT_I64),
            ("oid", KIND_OPT_STR),
        ]);
        for c in cards {
            for l in by_card.remove(&c.text()).unwrap_or_default() {
                let (json, id) = row_json(&l.json, &self.profile, "id");
                out.push(vec![
                    Cell::S(id),
                    Cell::S(c.text()),
                    Cell::S(json),
                    Cell::OptI(l.server_time),
                    Cell::OptS(l.order_id),
                ])?;
            }
        }
        Ok(out.encode())
    }

    /// `card_histories {cards}`：一次读快照内同时算完每张卡的血统与整条血统去重后的全部重放日志。
    ///
    /// 回包 JSON `{"lineages": [[canon, pred1, ...], ...]}`（与请求 `cards` 同序），`files["t"]` 是与 `logs` 同构的
    /// 列式日志表。取代 Dart 侧分块 `lineages` + `logs` 的多跳往返，同时保证血统与日志出自同一读快照。
    fn card_histories(&mut self, req: &Value, files: &mut Files) -> Result<Value, String> {
        let raw = need_list(req, "cards")?
            .as_array()
            .ok_or("read card_histories: cards must be an array")?;
        let mut cards = Vec::with_capacity(raw.len());
        for x in raw {
            cards.push(
                x.as_str()
                    .ok_or("read card_histories: cards must be strings")?
                    .to_owned(),
            );
        }
        let lineages = super::lineage::lineages_in(&mut self.ix, &cards)?;
        let mut unique: BTreeSet<Ref> = BTreeSet::new();
        for l in &lineages {
            for id in l {
                unique.insert(ref_of(id));
            }
        }
        let table = self.encode_replayed_logs(unique.into_iter().collect())?;
        files.push((TABLE.to_owned(), table));
        Ok(json!({ "lineages": lineages }))
    }

    /// `deck_new_cards {deck, idsOnly?}`：全名为 `deck`（含同名牌组与全部子牌组）的可见新卡聚合查询。
    ///
    /// - `idsOnly: true`（`newCardIdsInDeck`）：只回一列 `t.id`（不读笔记、不传牌组树）。
    /// - 默认（`newCardsInDeck`）：`cards JOIN notes`（过滤 `notes.deleted_at IS NULL`），在 Rust 侧按
    ///   `compareNewCardOrder`（`new_position` 升序、null 在后，再按 `note_created_at`, UTF-16 `id`）排好，
    ///   `files["t"]` 带全部 `CARD_COLUMNS` + `note_type_id`，并顺手把涉及到的去重笔记类型视图放进 `files["nt"]` / `files["nte"]`。
    fn deck_new_cards(&mut self, req: &Value, files: &mut Files) -> Result<Value, String> {
        let deck_name = need_str(req, "deck")?;
        let ids_only = flag(req, "idsOnly");
        let default = super::default_deck(self.t, &self.ix, self.col)?;
        let tree = super::deck_tree(&mut self.ix, default)?;
        let mut sub_set: BTreeSet<String> = BTreeSet::new();
        for id in tree.decks.keys() {
            if super::writes_intent::full_name(&tree, id) == deck_name {
                for s in tree.subtree(id) {
                    sub_set.insert(s);
                }
            }
        }
        let sub: Vec<Ref> = sub_set.into_iter().map(|s| ref_of(&s)).collect();
        if ids_only {
            if sub.is_empty() {
                files.push((TABLE.to_owned(), Table::new(&[("id", KIND_STR)]).encode()));
                return Ok(json!({}));
            }
            let mut q = Sel::of(self.col);
            let sub_sql = q.ids(&sub);
            q.push(&format!(
                "SELECT c.id FROM {sub_sql} AS want CROSS JOIN cards c \
                 ON c.col = ?1 AND c.deck_id = want.v \
                 WHERE c.hidden = 0 AND c.queue = 'new' ORDER BY c.id"
            ));
            files.push((TABLE.to_owned(), q.table(self.t, &[("id", KIND_STR)])?));
            return Ok(json!({}));
        }

        let mut cols: Vec<(&str, u32)> = bulk::CARD_COLUMNS.to_vec();
        cols.push(("note_type_id", KIND_STR));
        if sub.is_empty() {
            let empty_cols: Vec<bulk::Col> = cols.iter().map(|(_, k)| empty_col(*k)).collect();
            let names: Vec<&str> = cols.iter().map(|(n, _)| *n).collect();
            files.push((TABLE.to_owned(), bulk::encode(0, &names, &empty_cols)));
            self.push_config_views(EntKind::NoteType, Vec::new(), "nt", "nte", files)?;
            return Ok(json!({}));
        }

        let mut q = Sel::of(self.col);
        let sub_sql = q.ids(&sub);
        let select_list = bulk::CARD_COLUMNS
            .iter()
            .map(|(n, _)| format!("c.{n}"))
            .chain(std::iter::once("n.note_type_id".to_owned()))
            .collect::<Vec<_>>()
            .join(", ");
        q.push(&format!(
            "SELECT {select_list} FROM {sub_sql} AS want \
             CROSS JOIN cards c ON c.col = ?1 AND c.deck_id = want.v \
             JOIN notes n ON n.col = ?1 AND n.id = c.note_id \
             WHERE c.hidden = 0 AND c.queue = 'new' AND n.deleted_at IS NULL"
        ));
        let names: Vec<&str> = cols.iter().map(|(n, _)| *n).collect();
        let kinds: Vec<u32> = cols.iter().map(|(_, k)| *k).collect();
        let (rows, data) = bulk::read_cols(self.t.conn(), &q.sql, &q.params(), &kinds)?;

        let idx_of = |name: &str| -> usize {
            names
                .iter()
                .position(|n| *n == name)
                .expect("deck_new_cards column exists")
        };
        let id_col = match &data[idx_of("id")] {
            bulk::Col::Str(v) => v,
            _ => unreachable!(),
        };
        let created_col = match &data[idx_of("note_created_at")] {
            bulk::Col::I64(v) => v,
            _ => unreachable!(),
        };
        let pos_col = match &data[idx_of("new_position")] {
            bulk::Col::OptI64(v) => v,
            _ => unreachable!(),
        };
        let type_col = match &data[idx_of("note_type_id")] {
            bulk::Col::Str(v) => v,
            _ => unreachable!(),
        };

        let mut order: Vec<usize> = (0..rows).collect();
        order.sort_by(|&a, &b| {
            (
                pos_col[a].is_none(),
                pos_col[a].unwrap_or(0),
                created_col[a],
            )
                .cmp(&(
                    pos_col[b].is_none(),
                    pos_col[b].unwrap_or(0),
                    created_col[b],
                ))
                .then_with(|| crate::ordering::cmp_utf16(&id_col[a], &id_col[b]))
        });

        let type_refs: Vec<Ref> = type_col
            .iter()
            .collect::<BTreeSet<_>>()
            .into_iter()
            .map(|s| ref_of(s))
            .collect();
        let sorted_data: Vec<bulk::Col> = data
            .into_iter()
            .map(|col| permute_col(col, &order))
            .collect();
        files.push((TABLE.to_owned(), bulk::encode(rows, &names, &sorted_data)));
        self.push_config_views(EntKind::NoteType, type_refs, "nt", "nte", files)?;
        Ok(json!({}))
    }

    /// `anki_logs_at {at}`：Anki 导入的评分类日志里发生时刻（= Anki revlog id）落在 `at` 的那些，连同日志所在卡（规范）
    /// 此刻的笔记与可见性（卡没有缓存行时两列为空）。走 `log_at (col, at)` 索引。按 (时刻, 卡, 日志 ID) 排。
    fn anki_logs_at(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut at = ints(need_list(req, "at")?, "at")?;
        at.sort_unstable();
        at.dedup();
        let mut reps = BTreeMap::new();
        for a in at {
            logs_between(self.t, &self.ix, self.col, a, Some(a), &mut reps)?;
        }
        let mut rows = Vec::new();
        for (id, (_, _, l)) in reps {
            if l.origin != "anki" || !(l.kind == "review" || l.kind == "manual") {
                continue;
            }
            let card = self.canon(&ref_of(&l.card.text()))?;
            let row: Option<(Ref, i64)> = self
                .t
                .conn()
                .prepare_cached("SELECT note_id, hidden FROM cards WHERE col = ?1 AND id = ?2")
                .map_err(sql)?
                .query_row(params![self.col, card], |r| Ok((r.get(0)?, r.get(1)?)))
                .map(Some)
                .or_else(|e| match e {
                    rusqlite::Error::QueryReturnedNoRows => Ok(None),
                    e => Err(e),
                })
                .map_err(sql)?;
            rows.push((l.at, card, id, l.rating, l.rtype, l.dur, row));
        }
        rows.sort_by(|a, b| {
            (a.0, sql_order(&a.1), sql_order(&a.2)).cmp(&(b.0, sql_order(&b.1), sql_order(&b.2)))
        });
        let mut out = Table::new(&[
            ("card_id", KIND_STR),
            ("at", KIND_I64),
            ("rating", KIND_OPT_I64),
            ("rtype", KIND_STR),
            ("dur", KIND_I64),
            ("note_id", KIND_OPT_STR),
            ("hidden", KIND_OPT_I64),
        ]);
        for (at, card, _, rating, rtype, dur, row) in rows {
            out.push(vec![
                Cell::S(card.text()),
                Cell::I(at),
                Cell::OptI(rating),
                Cell::S(rtype),
                Cell::I(dur),
                Cell::OptS(row.as_ref().map(|r| r.0.text())),
                Cell::OptI(row.map(|r| r.1)),
            ])?;
        }
        Ok(out.encode())
    }

    /// `native_logs_near {at, win}`：非 Anki 导入的评分类日志里发生时刻落在 `at` 任一值 ±`win` 毫秒内的（`id` 规范日志
    /// ID, `json`），每个规范日志 ID 一条，按 ID 排。
    fn native_logs_near(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let at = ints(need_list(req, "at")?, "at")?;
        let win = need_int(req, "win")?;
        let mut reps = BTreeMap::new();
        for a in at {
            logs_between(
                self.t,
                &self.ix,
                self.col,
                a.saturating_sub(win),
                Some(a.saturating_add(win)),
                &mut reps,
            )?;
        }
        let mut rows: Vec<(Ref, String)> = Vec::new();
        // 日志行要的是重放写回 `res` 的那份（协议 3 落库的就是它）：按卡整段重放一次，同一张卡只算一次。
        let mut replayed: BTreeMap<Ref, Vec<(String, String)>> = BTreeMap::new();
        for (id, (_, k, l)) in reps {
            if l.origin == "anki" || !(l.kind == "review" || l.kind == "manual") {
                continue;
            }
            let card = self.canon(&ref_of(&l.card.text()))?;
            if !replayed.contains_key(&card) {
                let ls = self.ix.replayed_card_logs(&card)?;
                let ls = ls
                    .into_iter()
                    .map(|x| row_json(&x.json, &self.profile, "id"))
                    .map(|(j, i)| (i, j))
                    .collect();
                replayed.insert(card.clone(), ls);
            }
            let json = match replayed[&card].iter().find(|(i, _)| *i == id.text()) {
                Some((_, j)) => j.clone(),
                None => with_profile(&self.ix.log_at(k)?.json, &self.profile),
            };
            rows.push((id, json));
        }
        rows.sort_by(|a, b| sql_order(&a.0).cmp(&sql_order(&b.0)));
        let mut out = Table::new(&[("id", KIND_STR), ("json", KIND_STR)]);
        for (id, json) in rows {
            out.push(vec![Cell::S(id.text()), Cell::S(json)])?;
        }
        Ok(out.encode())
    }

    /// `today_reviews {from, to}`：有效复习投影里落在 `[from, to)` 的评分复习：`{n, ms, again}`。
    fn today_reviews(&mut self, req: &Value) -> Result<Value, String> {
        let (from, to) = (need_int(req, "from")?, need_int(req, "to")?);
        self.t
            .conn()
            .prepare_cached(
                "SELECT COUNT(*), COALESCE(SUM(duration_ms), 0), \
                 COALESCE(SUM(CASE WHEN rating = 1 THEN 1 ELSE 0 END), 0) \
                 FROM stats WHERE col = ?1 AND rating IS NOT NULL AND at >= ?2 AND at < ?3",
            )
            .map_err(sql)?
            .query_row(params![self.col, from, to], |r| {
                Ok(json!({
                    "n": r.get::<_, i64>(0)?,
                    "ms": r.get::<_, i64>(1)?,
                    "again": r.get::<_, i64>(2)?,
                }))
            })
            .map_err(sql)
    }

    /// `due_cost {todayStart, to}`：最近 10 个有作答的 SRS 日 → 每张待复习卡做完的期望用时，整体一份、每个顶层牌组
    /// 一份（取样与估算在 `store::due_cost`，两代同一份）。卡归到哪个顶层牌组按此刻的牌组树（出卡读命令同一份
    /// [super::deck_tree]）与卡缓存里卡现在的牌组。
    fn due_cost(&mut self, req: &Value) -> Result<Value, String> {
        use crate::store::due_cost::{
            SampleRow, SampleSql, due_cost_json, request, sample_rows, sample_sql,
        };
        let (today_start, to) = request(req)?;
        let default = super::default_deck(self.t, &self.ix, self.col)?;
        let tree = super::deck_tree(&mut self.ix, default)?;
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(&sample_sql(&SampleSql {
                reviews: "stats",
                cards: "cards",
                join: "k.col = s.col AND k.id = s.card",
                deck: "k.deck_id",
                owner: "s.col = ?1",
                at: "at",
            }))
            .map_err(sql)?;
        let rows = stmt
            .query_map(params![self.col, to], |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get::<_, Option<Ref>>(4)?.map(|d| d.text()),
                ))
            })
            .map_err(sql)?
            .map(|r: rusqlite::Result<SampleRow>| r.map_err(sql));
        Ok(due_cost_json(&sample_rows(today_start, rows, |d| {
            tree.root_of(d)
        })?))
    }

    /// `limit_unit_legacy {before}`：「每日上限单位」的存量牌组（Dart `SrsDbStore.limitUnitLegacyDecks`）——还没写过单位
    /// （视图的 `lu`），且自己或子树里有卡在 `before`（本机第一次跑懂单位的版本的时刻）之前评过分；去重、升序。只算在
    /// Fushi 里做的复习：从 Anki 导入的复习（[crate::store::reads::native_log_sql]）从没受过 Fushi 的每日上限，不算。
    ///
    /// 先由牌组树筛出没写过单位的：没有就一行统计都不读（回应过提醒的库、新装的库都是这样）。要查的牌组逐个问「有没有」
    /// （`cards_deck` 找卡、`stats_card` 找它的统计行，命中第一条即停），祖先都已经确定的不再问。以前每次把整张统计行表
    /// 联卡表 `DISTINCT` 扫一遍。
    fn limit_unit_legacy(&mut self, req: &Value) -> Result<Vec<String>, String> {
        let before = need_int(req, "before")?;
        let default = super::default_deck(self.t, &self.ix, self.col)?;
        let tree = super::deck_tree(&mut self.ix, default)?;
        let mut open: HashSet<&str> = tree
            .decks
            .iter()
            .filter(|(_, d)| !d.view["lu"].is_string())
            .map(|(id, _)| id.as_str())
            .collect();
        let mut out: Vec<String> = Vec::new();
        for id in tree.decks.keys() {
            // 自己与祖先里还没确定的（父链在建树时已断环，这里照 [DeckTree] 的读法按 64 层封顶）。
            let mut chain: Vec<&str> = Vec::new();
            let mut cur = Some(id.as_str());
            for _ in 0..=64 {
                let Some(c) = cur else { break };
                if open.contains(c) {
                    chain.push(c);
                }
                cur = tree.decks.get(c).and_then(|d| d.parent.as_deref());
            }
            if chain.is_empty() || !self.reviewed_before(&ref_of(id), before)? {
                continue;
            }
            for c in chain {
                open.remove(c);
                out.push(c.to_owned());
            }
        }
        out.sort();
        Ok(out)
    }

    /// 牌组 [deck]（不含子牌组）里现在有没有卡在 [before] 之前在 Fushi 里评过分。
    fn reviewed_before(&self, deck: &Ref, before: i64) -> Result<bool, String> {
        self.t
            .conn()
            .prepare_cached(&reviewed_before_sql())
            .map_err(sql)?
            .query_row(params![self.col, deck, before], |r| r.get(0))
            .map_err(sql)
    }

    /// `review_grid {resetMs}`：评分复习按（统计日, 小时）聚合的时长（同协议 3），按 (日, 时) 排。
    fn review_grid(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        const LOCAL: &str = "(at + utc_offset_min * 60000)";
        let mut q = Sel::of(self.col);
        let reset = q.int(need_int(req, "resetMs")?);
        q.push(&format!(
            "SELECT ({LOCAL} - {reset}) / 86400000 AS d, \
             {LOCAL} / 3600000 - {LOCAL} / 86400000 * 24 AS h, \
             SUM(duration_ms), MAX(at) FROM stats \
             WHERE col = ?1 AND rating IS NOT NULL \
             GROUP BY d, h HAVING SUM(duration_ms) > 0 ORDER BY d, h"
        ));
        q.table(
            self.t,
            &[
                ("day", KIND_I64),
                ("hour", KIND_I64),
                ("ms", KIND_I64),
                ("last", KIND_I64),
            ],
        )
    }

    /// 修改操作的 (修改记录 ID, 服务器时刻) 交给 [f]：`reg_ix` 里 [min_state] 及以上的写入（含按类不再活着的；修改记录
    /// ID 是原值的）。不带旧戳的只看信封、不解操作体。
    fn each_edit_id(
        &self,
        min_state: i64,
        mut f: impl FnMut(String, Option<i64>) -> Result<(), String>,
    ) -> Result<(), String> {
        let mut q = Sel::of(self.col);
        let s = q.int(min_state);
        q.push(&format!(
            "SELECT DISTINCT k FROM reg_ix WHERE col = ?1 AND state >= {s} ORDER BY k"
        ));
        let mut ks: Vec<i64> = Vec::new();
        q.each(self.t, |r| {
            ks.push(r.get(0).map_err(sql)?);
            Ok(())
        })?;
        for k in ks {
            let Some(h) = self.t.head_by_key(k)? else {
                continue;
            };
            if !h.stamped && !h.raw {
                f(
                    crate::registers::edit_id(&h.id.device.text(), h.id.seq as i64),
                    None,
                )?;
                continue;
            }
            if let Some(e) = self.t.edit_read(k, false)? {
                let st = e.head.stamp.as_ref().and_then(|s| s.server_time);
                f(edit_id_of(&e.head.stamp, &e.id), st)?;
            }
        }
        Ok(())
    }

    /// `server_times {ids?}`：事件的服务器时刻（`id`, `st`；没有时刻的不出现），按 ID 的 SQLite 序。只有承袭来的事件有
    /// 时刻（模块文件头）。日志的时刻是规范日志 ID 的代表那份的；修改记录按原值修改记录 ID（修改记录 ID 没有别名）。
    ///
    /// **回包里的 ID**（调用方按它对回去）：
    ///
    /// - 没给 `ids`（profile 并入一次取全部）：日志是规范日志 ID、修改记录是原值修改记录 ID——与同一集合的 `logs` /
    ///   `edits` / `events` 读出来的 ID 同一个口径，调用方拿那几条读出的 ID 直接查这张表。
    /// - 给了 `ids`：**原样回请求里的那个 ID**（小写带连字符的 UUID 文本才当 UUID，同协议 3），每个请求 ID 至多一行。请求给的
    ///   是日志别名类里的某个成员时，按它的规范日志 ID 取时刻、回包仍写成员本身；同一个类的几个成员都问了，就各回一行。
    ///   调用方因此不用知道别名：问什么、对什么。
    fn server_times(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        // 请求的 ID（规整后的文本 → (原值, 规范)）。
        let asked: Option<Vec<(Ref, Ref)>> = match list(req, "ids")? {
            None => None,
            Some(ids) => {
                let mut seen: HashSet<Ref> = HashSet::new();
                let mut out = Vec::new();
                for x in ids.as_array().into_iter().flatten() {
                    let s = x.as_str().ok_or("read server_times: ids must be strings")?;
                    let r = ref_of(s);
                    if seen.insert(r.clone()) {
                        let c = self.canon(&r)?;
                        out.push((r, c));
                    }
                }
                Some(out)
            }
        };
        let canon_wanted: Option<HashSet<Ref>> = asked
            .as_ref()
            .map(|a| a.iter().map(|(_, c)| c.clone()).collect());
        let raw_wanted: Option<HashSet<Ref>> = asked
            .as_ref()
            .map(|a| a.iter().map(|(r, _)| r.clone()).collect());
        // 日志：每个规范日志 ID 的代表（操作号最小的那份）。
        let mut reps: BTreeMap<Ref, (OpId, Option<i64>)> = BTreeMap::new();
        {
            let mut q = Sel::of(self.col);
            q.push("SELECT k, id FROM log_ix WHERE col = ?1 AND win = 1");
            let mut rows: Vec<(i64, Ref)> = Vec::new();
            q.each(self.t, |r| {
                rows.push((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?));
                Ok(())
            })?;
            for (k, id) in rows {
                let c = self.canon(&id)?;
                if canon_wanted.as_ref().is_some_and(|w| !w.contains(&c)) {
                    continue;
                }
                let op = self.t.id_of_key(k)?;
                if reps.get(&c).is_some_and(|(o, _)| *o <= op) {
                    continue;
                }
                let st = self.ix.log_at(k)?.server_time;
                reps.insert(c, (op, st));
            }
        }
        let logs: BTreeMap<Ref, i64> = reps
            .into_iter()
            .filter_map(|(c, (_, st))| st.map(|st| (c, st)))
            .collect();
        // 修改记录（原值 ID）。
        let mut edits: BTreeMap<Ref, i64> = BTreeMap::new();
        self.each_edit_id(0, |id, st| {
            let r = ref_of(&id);
            if let Some(st) = st {
                if raw_wanted.as_ref().is_none_or(|w| w.contains(&r)) {
                    edits.entry(r).or_insert(st);
                }
            }
            Ok(())
        })?;
        let mut times: BTreeMap<(u8, Vec<u8>), (Ref, i64)> = BTreeMap::new();
        let mut put = |id: Ref, st: i64| {
            let (o, b) = sql_order(&id);
            times.entry((o, b.to_vec())).or_insert((id, st));
        };
        match asked {
            None => {
                for (c, st) in logs {
                    put(c, st);
                }
                for (r, st) in edits {
                    put(r, st);
                }
            }
            Some(asked) => {
                for (r, c) in asked {
                    if let Some(st) = logs.get(&c).or_else(|| edits.get(&r)) {
                        put(r, *st);
                    }
                }
            }
        }
        let mut out = Table::new(&[("id", KIND_STR), ("st", KIND_I64)]);
        for (_, (id, st)) in times {
            out.push(vec![Cell::S(id.text()), Cell::I(st)])?;
        }
        Ok(out.encode())
    }

    // -------------------------------------------------------------- 缓存行

    /// `cards {fields?, ids?, notes?, decks?, templates?, visibleOnly?, queue?, studyableOn?, ordered?}`：卡片缓存行（列见
    /// `bulk::CARD_COLUMNS`）。筛选同协议 3；ID 参数先归一。按 ID 排（`ordered` 因此总成立）。
    ///
    /// **计划**：给了的 ID 列表里按 `ids` > `notes` > `decks` > `templates` 取第一个当外层（`CROSS JOIN` 定死连接顺序：
    /// 先展开列表、再按 `cards` / `cards_note` / `cards_deck` / `cards_template` 逐个按键取），其余列表只当过滤条件。
    /// 以前四个列表都写成 `col IN (SELECT … FROM json_each(?))`：规划器把 `json_each` 估成 25 行，`cards_deck` /
    /// `cards_template` 的统计又是「一个牌组 / 模板约 5000 张」，25 × 5000 大于整集合的 10 万行，于是 `cards {decks}`
    /// / `cards {templates}` 选了整集合扫描。按列表逐个按键取的代价只与命中的行数有关（再加一次按 ID 排序），所以
    /// 连接顺序直接写死，不交给按统计的估算（统计只表达形状，估不出这次请求的列表有多长、命中多少）。
    fn cards(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let cols = pick(&bulk::CARD_COLUMNS, req, "cards")?;
        let mut q = Sel::of(self.col);
        let names = cols
            .iter()
            .map(|(n, _)| format!("c.{n}"))
            .collect::<Vec<_>>()
            .join(", ");
        let mut filters: Vec<(&str, Vec<Ref>)> = Vec::new();
        for (k, col) in [
            ("ids", "id"),
            ("notes", "note_id"),
            ("decks", "deck_id"),
            ("templates", "template_id"),
        ] {
            if let Some(v) = list(req, k)? {
                filters.push((col, canon_ids(&self.ix, v)?));
            }
        }
        let mut filters = filters.into_iter();
        match filters.next() {
            Some((col, ids)) => {
                let sub = q.ids(&ids);
                q.push(&format!(
                    "SELECT {names} FROM {sub} AS want CROSS JOIN cards c \
                     ON c.col = ?1 AND c.{col} = want.v WHERE 1"
                ));
            }
            None => q.push(&format!("SELECT {names} FROM cards c WHERE c.col = ?1")),
        }
        for (col, ids) in filters {
            let sub = q.ids(&ids);
            q.push(&format!(" AND c.{col} IN {sub}"));
        }
        if flag(req, "visibleOnly") {
            q.push(" AND c.hidden = 0");
        }
        if let Some(queue) = opt_str(req, "queue") {
            let p = q.text(queue);
            q.push(&format!(" AND c.queue = {p}"));
        }
        if let Some(today) = opt_int(req, "studyableOn") {
            let p = q.int(today);
            q.push(&format!(
                " AND c.suspended = 0 AND c.scheduler = 'fushi' \
                 AND (c.buried_until_day IS NULL OR c.buried_until_day <= {p})"
            ));
        }
        q.push(" ORDER BY c.id");
        q.table(self.t, &cols)
    }

    /// `notes {fields?, ids?, typeId?, termKey?, alive?, pending?, order?, limit?, offset?}`：笔记缓存行（列同协议 3）。
    /// 没给 `order` 时按 ID 排；给了按创建时刻，平局再按 ID（协议 3 平局无序）。
    fn notes(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let cols = pick(&NOTE_COLUMNS, req, "notes")?;
        let mut q = Sel::of(self.col);
        q.push(&format!(
            "SELECT {} FROM notes WHERE col = ?1",
            cols.iter().map(|(n, _)| *n).collect::<Vec<_>>().join(", ")
        ));
        if let Some(v) = list(req, "ids")? {
            let ids = canon_ids(&self.ix, v)?;
            let sub = q.ids(&ids);
            q.push(&format!(" AND id IN {sub}"));
        }
        if let Some(t) = opt_str(req, "typeId") {
            let c = self.canon(&ref_of(t))?;
            let p = q.id(&c);
            q.push(&format!(" AND note_type_id = {p}"));
        }
        if let Some(k) = opt_str(req, "termKey") {
            let p = q.text(k);
            q.push(&format!(" AND term_key = {p}"));
        }
        if flag(req, "alive") {
            q.push(" AND deleted_at IS NULL");
        }
        if flag(req, "pending") {
            q.push(" AND pending_decision = 1");
        }
        match opt_str(req, "order") {
            None => q.push(" ORDER BY id"),
            Some("created_asc") => q.push(" ORDER BY created_at, id"),
            Some("created_desc") => q.push(" ORDER BY created_at DESC, id"),
            Some(other) => return Err(format!("read notes: unknown order {other}")),
        }
        if let Some(limit) = opt_int(req, "limit") {
            let (l, o) = (q.int(limit), q.int(opt_int(req, "offset").unwrap_or(0)));
            q.push(&format!(" LIMIT {l} OFFSET {o}"));
        }
        q.table(self.t, &cols)
    }

    /// `note_type_counts`：每个笔记类型的未删除笔记数（`t`, `c`），按类型 ID 排。
    fn note_type_counts(&mut self) -> Result<Vec<u8>, String> {
        let mut q = Sel::of(self.col);
        q.push(
            "SELECT note_type_id, COUNT(*) FROM notes WHERE col = ?1 AND deleted_at IS NULL \
             GROUP BY note_type_id ORDER BY note_type_id",
        );
        q.table(self.t, &[("t", KIND_STR), ("c", KIND_I64)])
    }

    /// `pending_notes`：待裁决笔记数。
    fn pending_notes(&mut self) -> Result<i64, String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT COUNT(*) FROM notes WHERE col = ?1 AND pending_decision = 1");
        q.scalar(self.t)
    }

    /// `trash {ids?, limit?, offset?}`：删除了、内容还在的笔记（「已删除笔记」页），最近删除的在前、平局按 ID。回包的 `n` 是总数
    /// （给了 `ids` 时只在它们里面数），
    /// 表是这一段。牌组取它第一张卡的（卡随牌组走，删牌组会把卡移走），没有卡的取笔记自己记的。
    ///
    /// 彻底清除过的不算：缓存里还有它的行（删除寄存器永久保留），但没有内容可恢复。判据是「这条笔记（按类，含别名成员）
    /// 有生效的 Purge，且除删除寄存器外没有剩下的修改记录」——见过清除之后又写了内容的仍有东西可恢复，照样列出
    /// （与清除并发写的已经一起清掉）。
    fn trash(&mut self, req: &Value, files: &mut Files) -> Result<Value, String> {
        let kind = EntKind::Note as i64;
        let class = "(SELECT n.id UNION ALL SELECT a.id FROM alias_ix a \
                     WHERE a.col = n.col AND a.canon = n.id AND a.canon != a.id)";
        let ids = match list(req, "ids")? {
            Some(v) => Some(canon_ids(&self.ix, v)?),
            None => None,
        };
        let from = |q: &mut Sel| {
            let purged = q.int(S_PURGED);
            q.push(&format!(
                " FROM notes n WHERE n.col = ?1 AND n.deleted_at IS NOT NULL AND NOT (\
                 EXISTS (SELECT 1 FROM purge_ix p WHERE p.col = n.col AND p.ekind = {kind} \
                 AND p.state = 1 AND p.ent IN {class}) \
                 AND NOT EXISTS (SELECT 1 FROM reg_ix r WHERE r.col = n.col AND r.ekind = {kind} \
                 AND r.ent IN {class} AND r.state != {purged} AND r.key != x'{key}'))",
                key = super::hex(&key_bytes("deleted")),
            ));
            if let Some(ids) = &ids {
                let sub = q.ids(ids);
                q.push(&format!(" AND n.id IN {sub}"));
            }
        };
        let mut count = Sel::of(self.col);
        count.push("SELECT COUNT(*)");
        from(&mut count);
        let total = count.scalar(self.t)?;
        let mut q = Sel::of(self.col);
        q.push(
            "SELECT n.id, n.note_type_id, COALESCE((SELECT c.deck_id FROM cards c \
             WHERE c.col = n.col AND c.note_id = n.id ORDER BY c.id LIMIT 1), n.deck_id), \
             n.deleted_at, n.sort_field, n.media_refs <> '', n.pending_decision",
        );
        from(&mut q);
        q.push(" ORDER BY n.deleted_at DESC, n.id");
        if let Some(limit) = opt_int(req, "limit") {
            let (l, o) = (q.int(limit), q.int(opt_int(req, "offset").unwrap_or(0)));
            q.push(&format!(" LIMIT {l} OFFSET {o}"));
        }
        let table = q.table(
            self.t,
            &[
                ("id", KIND_STR),
                ("note_type_id", KIND_STR),
                ("deck_id", KIND_OPT_STR),
                ("deleted_at", KIND_I64),
                ("sort_field", KIND_STR),
                ("media", KIND_I64),
                ("pending_decision", KIND_I64),
            ],
        )?;
        files.push((TABLE.to_owned(), table));
        Ok(json!({ "n": total }))
    }

    /// `media_refs {deletedBefore? | deletedAfter?}`：非空的媒体引用列（`refs`），口径同协议 3，按笔记 ID 排。
    fn media_refs(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT media_refs FROM notes WHERE col = ?1 AND ");
        match (opt_int(req, "deletedBefore"), opt_int(req, "deletedAfter")) {
            (Some(before), None) => {
                let p = q.int(before);
                q.push(&format!("deleted_at <= {p}"));
            }
            (None, Some(after)) => {
                let p = q.int(after);
                q.push(&format!("(deleted_at IS NULL OR deleted_at > {p})"));
            }
            (None, None) => q.push("deleted_at IS NULL"),
            _ => {
                return Err("read media_refs: deletedBefore and deletedAfter are exclusive".into());
            }
        }
        q.push(" AND media_refs <> '' ORDER BY id");
        q.table(self.t, &[("refs", KIND_STR)])
    }

    /// `term_status {terms}`：词条键在 `terms` 里的未删除笔记的可见卡（查词热路径：走 `notes_term (col, term_key)`，
    /// 卡走 `cards_note`），按 (词条键, 读音键, 卡 ID) 排。
    fn term_status(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let mut q = Sel::of(self.col);
        let terms = q.text(&need_list(req, "terms")?.to_string());
        q.push(&format!(
            "SELECT n.term_key, n.reading_key, c.id, c.note_id, c.queue, c.suspended, \
             c.deck_id, c.due_day, c.due_at \
             FROM notes n CROSS JOIN cards c ON c.col = n.col AND c.note_id = n.id \
             WHERE n.col = ?1 AND n.term_key IN (SELECT value FROM json_each({terms})) \
             AND n.deleted_at IS NULL AND c.hidden = 0 \
             ORDER BY n.term_key, n.reading_key, c.id"
        ));
        q.table(
            self.t,
            &[
                ("term_key", KIND_STR),
                ("reading_key", KIND_STR),
                ("id", KIND_STR),
                ("note_id", KIND_STR),
                ("queue", KIND_STR),
                ("suspended", KIND_I64),
                ("deck_id", KIND_STR),
                ("due_day", KIND_OPT_I64),
                ("due_at", KIND_OPT_I64),
            ],
        )
    }

    /// `dup_groups`：**同步冲突**造成的重复笔记（列同协议 3），按笔记 ID 排。一条笔记入选要同时满足：
    ///
    /// - 与另一条未删除笔记同类型、同词条键、同读音键（候选，协议 3 的全部口径）；
    /// - 且与那样的至少一条**并发创建**：两条的身份记录谁也不在对方的因果上下文里（[Head::saw]）——两台设备各自制了
    ///   同一个词、事先都没见过对方那条，设计 §5.4 合并建议针对的正是这种。
    ///
    /// 有因果先后的两条不是同步冲突：后建的那条是作者在已经有前一条的库里另建的（同一台设备先后建，或另一台设备
    /// 同步见过前一条之后再建）。按义项拆卡的词库（しっかり「牢牢地」/「可靠」、ただ「仅仅」/「免费」）导入后就是
    /// 一批同词形同读音、释义不同的笔记，旧口径把它们全当成「多半是在两台设备上各加了一次」，点合并会丢掉一个义项的
    /// 字段、把两个义项的复习历史并成一条调度（BUG-6135）。
    ///
    /// 身份记录在本机日志里读不到信封的笔记判不了先后，按并发算：宁可多给一条建议（用户仍可点「不是重复」），不把
    /// 真冲突藏掉。
    ///
    /// 标过「不是重复」的对（笔记上的 `notDup/<对方>` = true）不算：与组里每一条都标过的笔记去掉，剩不到两条的组整组
    /// 不出。
    fn dup_groups(&mut self) -> Result<Vec<u8>, String> {
        let mut rows = self.dup_rows()?;
        rows.sort_by(|a, b| sql_order(&a.id).cmp(&sql_order(&b.id)));
        let mut out = Table::new(&[
            ("id", KIND_STR),
            ("t", KIND_STR),
            ("k", KIND_STR),
            ("r", KIND_STR),
            ("c", KIND_I64),
            ("s", KIND_STR),
            ("reps", KIND_I64),
        ]);
        for c in rows {
            out.push(vec![
                Cell::S(c.id.text()),
                Cell::S(c.t.text()),
                Cell::S(c.k),
                Cell::S(c.r),
                Cell::I(c.c),
                Cell::S(c.s),
                Cell::I(c.reps),
            ])?;
        }
        Ok(out.encode())
    }

    /// 笔记 [id] 标过「不是重复」的对方（规范 ID）。只判、只拼 `notDup/` 这一类键：不读字段正文（BUG-4187）。
    fn not_duplicates(&mut self, id: &Ref) -> Result<HashSet<String>, String> {
        const PREFIX: &str = "notDup/";
        let rows: Vec<EditRow> = super::edit_rows_where(
            self.t,
            &mut self.ix,
            EntKind::Note,
            id,
            &self.profile,
            Some(&|f: &str| f.starts_with(PREFIX)),
        )?
        .into_iter()
        .collect();
        let mut out = HashSet::new();
        for group in rows.chunk_by(|a, b| a.0 == b.0) {
            let key = &group[0].0;
            let edits: Vec<registers::StoredEdit<'_>> = group
                .iter()
                .map(|(_, j, st)| (j.as_str(), *st, None))
                .collect();
            if registers::register_value(&edits, key)? == Value::Bool(true) {
                out.insert(self.ix.canon_text(&key[PREFIX.len()..])?);
            }
        }
        Ok(out)
    }

    /// [Reads::dup_groups] 的行，同组的挨在一起。
    fn dup_rows(&mut self) -> Result<Vec<DupNote>, String> {
        let mut q = Sel::of(self.col);
        q.push(
            "SELECT n.id, n.note_type_id, n.term_key, n.reading_key, n.created_at, n.sort_field, \
             (SELECT COALESCE(SUM(x.reps), 0) FROM cards x WHERE x.col = ?1 AND x.note_id = n.id) \
             FROM notes n JOIN (\
             SELECT note_type_id, term_key, reading_key FROM notes \
             WHERE col = ?1 AND deleted_at IS NULL AND term_key != '' \
             GROUP BY note_type_id, term_key, reading_key HAVING COUNT(*) > 1\
             ) g ON g.note_type_id = n.note_type_id AND g.term_key = n.term_key \
             AND g.reading_key = n.reading_key \
             WHERE n.col = ?1 AND n.deleted_at IS NULL ORDER BY n.id",
        );
        let mut cands: Vec<DupNote> = Vec::new();
        q.each(self.t, |r| {
            cands.push(DupNote {
                id: r.get(0).map_err(sql)?,
                t: r.get(1).map_err(sql)?,
                k: r.get(2).map_err(sql)?,
                r: r.get(3).map_err(sql)?,
                c: r.get(4).map_err(sql)?,
                s: r.get(5).map_err(sql)?,
                reps: r.get(6).map_err(sql)?,
            });
            Ok(())
        })?;
        let mut groups: BTreeMap<(String, String, String), Vec<DupNote>> = BTreeMap::new();
        for c in cands {
            groups.entry(c.key()).or_default().push(c);
        }
        let mut out: Vec<DupNote> = Vec::new();
        for mut members in groups.into_values() {
            let born: Vec<Option<Vec<Head>>> = members
                .iter()
                .map(|m| self.note_creations(&m.id))
                .collect::<Result<_, _>>()?;
            retain_with_partner(&mut members, |a, b| {
                created_concurrently(born[a].as_deref(), born[b].as_deref())
            });
            if members.is_empty() {
                continue;
            }
            let ids: Vec<String> = members.iter().map(|m| m.id.text()).collect();
            let not: Vec<HashSet<String>> = members
                .iter()
                .map(|m| self.not_duplicates(&m.id))
                .collect::<Result<_, _>>()?;
            retain_with_partner(&mut members, |a, b| !not[a].contains(&ids[b]));
            if members.len() > 1 {
                out.append(&mut members);
            }
        }
        Ok(out)
    }

    /// 一条笔记（按别名类：规范 ID 与归到它的各个原值 ID）全部身份记录的信封。有一条读不到（本机日志里不是完整
    /// 操作）或一条都没有 = None：判不了先后（[Reads::dup_groups] 按并发算）。
    fn note_creations(&self, id: &Ref) -> Result<Option<Vec<Head>>, String> {
        let mut keys: Vec<i64> = Vec::new();
        for m in self.ix.class_of(id)? {
            let mut q = Sel::of(self.col);
            let p = q.id(&m);
            q.push(&format!(
                "SELECT k FROM ent_ix WHERE col = ?1 AND id = {p} AND kind = {}",
                EntKind::Note as i64
            ));
            q.each(self.t, |r| {
                keys.push(r.get(0).map_err(sql)?);
                Ok(())
            })?;
        }
        if keys.is_empty() {
            return Ok(None);
        }
        let mut heads = Vec::with_capacity(keys.len());
        for k in keys {
            match self.t.head_by_key(k)? {
                Some(h) => heads.push(h),
                None => return Ok(None),
            }
        }
        Ok(Some(heads))
    }

    // -------------------------------------------------------------- 整份事件

    /// `events {parts?, ordered?}`：集合的全部事件原文，四张表：`entities`（`id`, `kind`, `payload_json`）、`edits` /
    /// `logs` / `unknown`（各一列 `json`）。`parts` 限定要哪几张。一律确定顺序：身份记录与日志按 ID，修改按 (实体, 键,
    /// JSON)，不认识的按操作主键。
    fn events(&mut self, req: &Value, files: &mut Files) -> Result<Value, String> {
        let parts = list(req, "parts")?;
        let wanted = |name: &str| match parts {
            None => true,
            Some(p) => p
                .as_array()
                .is_some_and(|xs| xs.iter().any(|x| x.as_str() == Some(name))),
        };
        if wanted("entities") {
            files.push((
                "entities".to_owned(),
                self.entities(&json!({"ordered": true}))?.0,
            ));
        }
        if wanted("edits") {
            let mut out = Table::new(&[("json", KIND_STR)]);
            for (kind, c) in self.edited_classes()? {
                for (_, j, _) in self.class_rows(kind, &c)? {
                    out.push(vec![Cell::S(j)])?;
                }
            }
            files.push(("edits".to_owned(), out.encode()));
        }
        if wanted("logs") {
            let mut rows: Vec<(Ref, String)> = Vec::new();
            for c in self.logged_cards()? {
                for l in self.ix.replayed_card_logs(&c)? {
                    let (json, id) = row_json(&l.json, &self.profile, "id");
                    rows.push((ref_of(&id), json));
                }
            }
            rows.sort_by(|a, b| sql_order(&a.0).cmp(&sql_order(&b.0)));
            let mut out = Table::new(&[("json", KIND_STR)]);
            for (_, json) in rows {
                out.push(vec![Cell::S(json)])?;
            }
            files.push(("logs".to_owned(), out.encode()));
        }
        if wanted("unknown") {
            let mut out = Table::new(&[("json", KIND_STR)]);
            for json in self.unknown_ops(None)? {
                out.push(vec![Cell::S(json)])?;
            }
            files.push(("unknown".to_owned(), out.encode()));
        }
        Ok(json!({}))
    }

    /// 有写入的 (种类, 规范实体)，按 (实体的 SQLite 序, 种类)。
    fn edited_classes(&self) -> Result<Vec<(EntKind, Ref)>, String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT DISTINCT ekind, ent FROM reg_ix WHERE col = ?1");
        let mut raw: Vec<(i64, Ref)> = Vec::new();
        q.each(self.t, |r| {
            raw.push((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?));
            Ok(())
        })?;
        let mut set: BTreeSet<((u8, Vec<u8>), i64, Ref)> = BTreeSet::new();
        for (k, ent) in raw {
            let c = self.canon(&ent)?;
            let (o, b) = sql_order(&c);
            set.insert(((o, b.to_vec()), k, c));
        }
        set.into_iter()
            .map(|(_, k, c)| Ok((ent_kind(k)?, c)))
            .collect()
    }

    /// 有日志的规范卡。
    fn logged_cards(&self) -> Result<BTreeSet<Ref>, String> {
        let mut q = Sel::of(self.col);
        q.push("SELECT DISTINCT card FROM log_ix WHERE col = ?1");
        let mut out = BTreeSet::new();
        q.each(self.t, |r| {
            out.insert(self.canon(&r.get::<_, Ref>(0).map_err(sql)?)?);
            Ok(())
        })?;
        Ok(out)
    }

    /// `events_present {ids, ops?}`：`ids` 里已在这个集合里的事件 ID（按请求的顺序，每个一次）。身份记录与日志按别名类
    /// 认；修改记录按原值修改记录 ID 认——不带 `ops` 只认活着的写入（协议 3 投影里的行），带 `ops` 连被支配、被清除的
    /// 也认（协议 3 连操作索引一起看）；不认识的事件按 `x.id`。
    fn events_present(&mut self, req: &Value) -> Result<Vec<u8>, String> {
        let asked: Vec<String> = need_list(req, "ids")?
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect();
        let mut present: HashSet<String> = HashSet::new();
        let mut rest: HashSet<Ref> = HashSet::new();
        for a in &asked {
            let r = ref_of(a);
            if self.class_in(&r, "SELECT 1 FROM ent_ix WHERE col = ?1 AND id = ?2")?
                || self.class_in(&r, "SELECT 1 FROM log_ix WHERE col = ?1 AND id = ?2")?
            {
                present.insert(a.clone());
            } else {
                rest.insert(r);
            }
        }
        if !rest.is_empty() {
            let min = if flag(req, "ops") { S_PURGED } else { R_LIVE };
            let mut found: Vec<Ref> = Vec::new();
            self.each_edit_id(min, |id, _| {
                let r = ref_of(&id);
                if rest.contains(&r) {
                    found.push(r);
                }
                Ok(())
            })?;
            for json in self.unknown_ops(None)? {
                let v: Value = serde_json::from_str(&json).unwrap_or(Value::Null);
                let id = v["x"]["id"]
                    .as_str()
                    .map_or_else(|| json.clone(), str::to_owned);
                let r = ref_of(&id);
                if rest.contains(&r) {
                    found.push(r);
                }
            }
            for r in found {
                present.insert(r.text());
            }
        }
        let mut out = Table::new(&[("id", KIND_STR)]);
        let mut done: HashSet<&str> = HashSet::new();
        for a in &asked {
            let t = ref_of(a).text();
            if (present.contains(a) || present.contains(&t)) && done.insert(a.as_str()) {
                out.push(vec![Cell::S(t)])?;
            }
        }
        Ok(out.encode())
    }

    /// [r] 的别名类里有没有成员命中 [q]（`?1` 集合号, `?2` 成员）。
    fn class_in(&self, r: &Ref, q: &str) -> Result<bool, String> {
        let mut stmt = self.t.conn().prepare_cached(q).map_err(sql)?;
        for m in self.ix.members(r)?.into_iter().chain([r.clone()]) {
            if stmt.exists(params![self.col, m]).map_err(sql)? {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

/// 笔记缓存的列（`notes` 默认交回全部；同协议 3 `store/reads.rs`）。
const NOTE_COLUMNS: [(&str, u32); 13] = [
    ("id", KIND_STR),
    ("note_type_id", KIND_STR),
    ("guid", KIND_STR),
    ("created_at", KIND_I64),
    ("deck_id", KIND_OPT_STR),
    ("deleted_at", KIND_OPT_I64),
    ("term_key", KIND_STR),
    ("reading_key", KIND_STR),
    ("sort_field", KIND_STR),
    ("tags_json", KIND_STR),
    ("pending_decision", KIND_I64),
    ("updated_at", KIND_I64),
    ("media_refs", KIND_STR),
];

/// `conflict_edits` 的字段类别规则（协议 3 `class_filter` 的同一份语义）：每项 `{kind, keep: [键…]}`（只要这些键）或
/// `{kind, drop: [键…]}`（除这些键以外都要）。键先归一，与按类判定的修改行里的规范键比。
pub(super) struct Rules(Vec<(String, bool, HashSet<String>)>);

impl Rules {
    pub(super) fn parse(ix: &Index<'_, '_>, rules: &Value) -> Result<Rules, String> {
        let mut out = Vec::new();
        for rule in rules.as_array().ok_or("read: rules must be an array")? {
            let kind = need_str(rule, "kind").map_err(|_| "read: rule without kind")?;
            let keys = |v: &Value| -> Result<HashSet<String>, String> {
                v.as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .map(|k| ix.canonical_key(k))
                    .collect()
            };
            match (rule.get("keep"), rule.get("drop")) {
                (Some(keep), None) => out.push((kind.to_owned(), true, keys(keep)?)),
                (None, Some(drop)) => out.push((kind.to_owned(), false, keys(drop)?)),
                _ => return Err("read: rule needs exactly one of keep / drop".into()),
            }
        }
        Ok(Rules(out))
    }

    fn touches(&self, kind: EntKind) -> bool {
        self.0.iter().any(|(k, _, _)| k == kind.wire())
    }

    /// 原值键 [raw]（还没归一）归一之后可能被 [Rules::tracks] 留下吗：键里不嵌 ID 时归一不变，照规范键判；嵌着 ID
    /// 的按键族（ID 之前那段）判——`keep` 里有同族的键才可能，`drop` 一律可能（归一后才知道是不是被丢的那个）。
    /// 只用来在归一（查别名表）与读操作体之前粗筛，结论不能比 [Rules::tracks] 严。
    fn may_track(&self, kind: EntKind, raw: &str) -> bool {
        let family = embedded_family(raw);
        self.0.iter().any(|(k, keep, keys)| {
            k == kind.wire()
                && match (family, *keep) {
                    (None, true) => keys.contains(raw),
                    (None, false) => !keys.contains(raw),
                    (Some(f), true) => keys.iter().any(|x| embedded_family(x) == Some(f)),
                    (Some(_), false) => true,
                }
        })
    }

    /// 这种实体有没有可能追踪嵌 ID 的键（[Reads::merged_key_candidates] 要不要扫它）。
    fn may_track_embedded(&self, kind: EntKind) -> bool {
        self.0.iter().any(|(k, keep, keys)| {
            k == kind.wire() && (!*keep || keys.iter().any(|x| embeds_id(x)))
        })
    }

    pub(super) fn tracks(&self, kind: EntKind, key: &str) -> bool {
        self.0.iter().any(|(k, keep, keys)| {
            k == kind.wire()
                && if *keep {
                    keys.contains(key)
                } else {
                    !keys.contains(key)
                }
        })
    }
}

/// 修改键里嵌着 ID 吗（`alias.rs` `key_ids_by` 会换掉它的那些键）。
fn embeds_id(key: &str) -> bool {
    let hit = Flag::new(false);
    let _ = key_ids_by(key, &|s| {
        hit.set(true);
        Ok(s.to_owned())
    });
    hit.get()
}

/// 嵌着 ID 的修改键的键族：ID 之前那段（`f/`、`historyFrom/`、`fieldDesc/` …，ID 恒在末尾、36 个字符）；不嵌 ID = None。
fn embedded_family(key: &str) -> Option<&str> {
    if !embeds_id(key) {
        return None;
    }
    key.get(..key.len().checked_sub(36)?)
}

fn empty_col(kind: u32) -> bulk::Col {
    match kind {
        KIND_I64 => bulk::Col::I64(Vec::new()),
        bulk::KIND_F64 => bulk::Col::F64(Vec::new()),
        KIND_OPT_I64 => bulk::Col::OptI64(Vec::new()),
        bulk::KIND_OPT_F64 => bulk::Col::OptF64(Vec::new()),
        KIND_STR => bulk::Col::Str(Vec::new()),
        _ => bulk::Col::OptStr(Vec::new()),
    }
}

fn permute_col(col: bulk::Col, order: &[usize]) -> bulk::Col {
    match col {
        bulk::Col::I64(v) => bulk::Col::I64(order.iter().map(|&i| v[i]).collect()),
        bulk::Col::F64(v) => bulk::Col::F64(order.iter().map(|&i| v[i]).collect()),
        bulk::Col::OptI64(v) => bulk::Col::OptI64(order.iter().map(|&i| v[i]).collect()),
        bulk::Col::OptF64(v) => bulk::Col::OptF64(order.iter().map(|&i| v[i]).collect()),
        bulk::Col::Str(v) => bulk::Col::Str(order.iter().map(|&i| v[i].clone()).collect()),
        bulk::Col::OptStr(v) => bulk::Col::OptStr(order.iter().map(|&i| v[i].clone()).collect()),
    }
}
