//! 查词事件的命令（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「实现契约 A」）。
//!
//! 一次查词弹窗（打开到关闭）= 本机原生日志里一条种类 16 `Lookup`（`gen4/op.rs` 文件头「查词」）：只增不改、带 HLC、随
//! 同步收发，派生层把它投影成 `lookup_ix` 的一行（`derive.rs` `lookup_row`）。删 profile（`profile_purge`）时随集合一起丢
//! （`discard.rs` 按 `col` 列删，派生表自动在删除面里；真相的操作按设备区间删）。
//!
//! - `lookup_record {now, event}`（本机写命令，`dispatch.rs` `local_write`）：记一条。同一个事件 ID 本机已有就什么都不写、
//!   回 `{"recorded": false}`（宿主重试一次失败的写不会记两遍）；否则 `{"recorded": true}` 加写命令的统一回包。卡 ID 按
//!   这个集合此刻的别名表归一后写（规范 ID）。
//! - `lookup_read {from?, to?, headword?, reading?, after?, limit?}`（读快照）：按时间窗（`at` ∈ [from, to)）、按词键
//!   （给了 `headword` 就只要这个词头；再给 `reading` 就只要这个读音）读，按 (`at`, 操作) 升序，一页最多 `limit` 条
//!   （默认 [DEFAULT_LIMIT]，上限 [MAX_LIMIT]）。回包 `{"events": [事件…], "next": 游标 | null}`：`next` 原样放进下一次
//!   请求的 `after` 接着读（游标不透明：`[at, 事件 ID, 本机操作键]`）（捐赠导出就这样按 profile 全量流式读完）；null = 读完了。卡 ID 按读的这一刻的别名表归一。
//!
//! 事件的 JSON（写入的 `event` 与读出的每一项同形）：
//!
//! ```text
//! {"id": UUID, "at": 毫秒, "headword": 文本, "reading": 文本, "keySrc": "jmdict" | "local",
//!  "source": "reader" | "video" | "galgame" | "global" | "srs_review" | "other", "dwellMs": 毫秒,
//!  "cardId": UUID | null, "candidates": [{"headword": 文本, "reading": 文本}, …]}
//! ```
//!
//! 写入的 `event` 还可以带 `"context": {"sentence": 文本, "offset"?: UTF-16 起点, "shownMs"?: 毫秒}`：查词出自的原句，
//! 只落本机附表 `lookup_ctx`（`schema.rs`），**不进操作体、不同步**；清除这条查词时一起删。`lookup_read` 默认不带它，
//! 请求 `"context": true` 才在有原句的事件上带回同形的 `context`（捐赠导出走默认，拿不到原句）。
//!
//! 读出的 `keySrc` / `source` 也可能是表外的文本（更新版本写的，`gen4/op.rs`「查词」）；写入只收表内的值。

use rusqlite::types::Value as Sv;
use rusqlite::{OptionalExtension, params};
use serde_json::{Value, json};

use super::super::derive::Ref;
use super::super::schema::sql;
use super::super::truth::Truth;
use super::snapshot;
use super::writes::{Session, write};
use crate::card_cache::fold_word_key;
use crate::gen4::op::{Body4, LOOKUP_KEY_SRCS, LOOKUP_MAX_CANDIDATES, LOOKUP_SOURCES, Lookup4};
use crate::sync2::id::Key;
use crate::sync2::op::EntKind;
use std::borrow::Cow;
use std::collections::BTreeSet;

/// 一条原句最多多少字节（宿主只送一句话；超了是调用方送错了东西）。
pub const MAX_SENTENCE_BYTES: usize = 8192;
/// 写原句（同一个事件 ID 已有就不动）。参数：col, 事件 ID, 原句, 起点, 出现毫秒数。
pub(crate) const PUT_CONTEXT_SQL: &str = "INSERT INTO lookup_ctx (col, id, sentence, off, shown) \
     VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (col, id) DO NOTHING";
/// 读原句。参数：col, 事件 ID。
pub(crate) const CONTEXT_SQL: &str =
    "SELECT sentence, off, shown FROM lookup_ctx WHERE col = ?1 AND id = ?2";

/// `lookup_read` 一页默认多少条。
pub const DEFAULT_LIMIT: u64 = 1000;
/// `lookup_read` 一页最多多少条。
pub const MAX_LIMIT: u64 = 10_000;

/// 这个集合里有没有这个事件 ID（`lookup_id` 索引）。
pub(crate) const EXISTS_SQL: &str =
    "SELECT EXISTS (SELECT 1 FROM lookup_ix WHERE col = ?1 AND id = ?2)";

/// 按时间窗读（主键 `(col, at, id, k)` 上的区间）。参数：col, 游标 (at, id, k), 窗口上界（不含）, limit。顺序 (时刻,
/// 事件 ID) 在各设备上相同；`k`（本机设备下标）只在事件 ID 也相同时分先后。
pub(crate) const WINDOW_SQL: &str = "SELECT at, k, id, hw, rd, ksrc, src, dwell, card, cands FROM lookup_ix \
     WHERE col = ?1 AND (at, id, k) > (?2, ?3, ?4) AND at < ?5 ORDER BY at, id, k LIMIT ?6";

/// 按词头 + 读音读（`lookup_word` 索引上的区间）。参数：col, 词头, 读音, 游标 (at, id, k), 上界, limit。
pub(crate) const WORD_SQL: &str = "SELECT at, k, id, hw, rd, ksrc, src, dwell, card, cands FROM lookup_ix \
     WHERE col = ?1 AND hw = ?2 AND rd = ?3 AND (at, id, k) > (?4, ?5, ?6) AND at < ?7 ORDER BY at, id, k LIMIT ?8";

/// 按词头读（任何读音；`lookup_word` 的前缀，结果按时间排一次）。参数：col, 词头, 游标 (at, id, k), 上界, limit。
pub(crate) const HEADWORD_SQL: &str = "SELECT at, k, id, hw, rd, ksrc, src, dwell, card, cands FROM lookup_ix \
     WHERE col = ?1 AND hw = ?2 AND (at, id, k) > (?3, ?4, ?5) AND at < ?6 ORDER BY at, id, k LIMIT ?7";

/// 请求里的一个字段（模块文件头的事件 JSON）。
fn field<'a>(v: &'a Value, k: &str) -> Result<&'a Value, String> {
    v.get(k)
        .ok_or_else(|| format!("lookup_record: event missing {k}"))
}

fn text<'a>(v: &'a Value, k: &str) -> Result<&'a str, String> {
    field(v, k)?
        .as_str()
        .ok_or_else(|| format!("lookup_record: event {k} is not a string"))
}

/// 一个 UUID 文本（事件 ID、卡 ID）。
fn uuid_key(s: &str, what: &str) -> Result<Key, String> {
    match Key::of(s) {
        k @ Key::Uuid(_) => Ok(k),
        Key::Text(_) => Err(format!("lookup_record: {what} {s:?} is not a UUID")),
    }
}

/// 写入的事件（模块文件头）→ 操作体；卡 ID 还没归一。表外的 `keySrc` / `source`、负的时刻 / 停留、空词头、过多的候选拒。
fn parse_event(e: &Value) -> Result<Lookup4, String> {
    let id = uuid_key(text(e, "id")?, "event id")?;
    let at = field(e, "at")?
        .as_i64()
        .filter(|at| *at >= 0)
        .ok_or("lookup_record: event at must be a non-negative integer")?;
    let headword = text(e, "headword")?;
    if headword.is_empty() {
        return Err("lookup_record: empty headword".to_owned());
    }
    let reading = text(e, "reading")?;
    let key_src = text(e, "keySrc")?;
    if !LOOKUP_KEY_SRCS.contains(&key_src) {
        return Err(format!("lookup_record: unknown keySrc {key_src:?}"));
    }
    let source = text(e, "source")?;
    if !LOOKUP_SOURCES.contains(&source) {
        return Err(format!("lookup_record: unknown source {source:?}"));
    }
    let dwell_ms = field(e, "dwellMs")?
        .as_u64()
        .ok_or("lookup_record: event dwellMs must be a non-negative integer")?;
    let card = match e.get("cardId") {
        None | Some(Value::Null) => None,
        Some(Value::String(s)) => Some(uuid_key(s, "card id")?),
        Some(v) => return Err(format!("lookup_record: bad cardId {v}")),
    };
    let mut candidates = Vec::new();
    match e.get("candidates") {
        None | Some(Value::Null) => {}
        Some(Value::Array(xs)) => {
            if xs.len() > LOOKUP_MAX_CANDIDATES {
                return Err(format!(
                    "lookup_record: {} candidates, at most {LOOKUP_MAX_CANDIDATES}",
                    xs.len()
                ));
            }
            for c in xs {
                let h = text(c, "headword")?;
                if h.is_empty() {
                    return Err("lookup_record: empty candidate headword".to_owned());
                }
                candidates.push((h.to_owned(), text(c, "reading")?.to_owned()));
            }
        }
        Some(v) => return Err(format!("lookup_record: bad candidates {v}")),
    }
    Ok(Lookup4 {
        id,
        at,
        headword: headword.to_owned(),
        reading: reading.to_owned(),
        key_src: key_src.to_owned(),
        source: source.to_owned(),
        dwell_ms,
        card,
        candidates,
    })
}

/// 查词的本机附注（模块文件头 `context`）。
struct Context {
    sentence: String,
    offset: Option<i64>,
    shown_ms: Option<i64>,
}

fn parse_context(e: &Value) -> Result<Option<Context>, String> {
    let c = match e.get("context") {
        None | Some(Value::Null) => return Ok(None),
        Some(c) => c,
    };
    let sentence = c["sentence"]
        .as_str()
        .filter(|s| !s.is_empty() && s.len() <= MAX_SENTENCE_BYTES)
        .ok_or("lookup_record: context sentence must be 1..=8192 bytes of text")?;
    let count =
        |k: &str| match c.get(k) {
            None | Some(Value::Null) => Ok(None),
            Some(v) => v.as_i64().filter(|n| *n >= 0).map(Some).ok_or_else(|| {
                format!("lookup_record: context {k} must be a non-negative integer")
            }),
        };
    Ok(Some(Context {
        sentence: sentence.to_owned(),
        offset: count("offset")?,
        shown_ms: count("shownMs")?,
    }))
}

/// `lookup_record`（模块文件头）。
pub fn record(t: &Truth<'_>, col: i64, req: &Value) -> Result<Value, String> {
    let now = req
        .get("now")
        .and_then(Value::as_i64)
        .ok_or("lookup_record: missing now")?;
    let event = req.get("event").ok_or("lookup_record: missing event")?;
    let mut l = parse_event(event)?;
    let context = parse_context(event)?;
    write(t, col, |s| {
        let have: bool =
            s.t.conn()
                .prepare_cached(EXISTS_SQL)
                .map_err(sql)?
                .query_row(params![col, Ref::of(&l.id)], |r| r.get(0))
                .map_err(sql)?;
        if have {
            return Ok(json!({"recorded": false}));
        }
        if let Some(c) = &l.card {
            l.card = Some(Key::of(&s.ix().canonical(&Ref::of(c))?.text()));
        }
        if let Some(c) = &context {
            s.t.conn()
                .prepare_cached(PUT_CONTEXT_SQL)
                .map_err(sql)?
                .execute(params![
                    col,
                    Ref::of(&l.id),
                    c.sentence,
                    c.offset,
                    c.shown_ms
                ])
                .map_err(sql)?;
        }
        s.land_native(Body4::Lookup(l), now)?;
        Ok(json!({"recorded": true}))
    })
}

/// 引用的 SQLite 值（与 `Ref` 落库的样子相同：UUID 是 16 字节 BLOB，其余文本）。
fn ref_value(r: &Ref) -> Sv {
    match r {
        Ref::Uuid(b) => Sv::Blob(b.to_vec()),
        Ref::Text(s) => Sv::Text(s.clone()),
    }
}

/// 一行 → 事件 JSON（卡 ID 归一到此刻的规范 ID），连同它的游标 `[at, 事件 ID, k]`。
fn row_json(
    ix: &super::super::derive::Index<'_, '_>,
    r: &rusqlite::Row<'_>,
) -> Result<(Value, Value), String> {
    let at: i64 = r.get(0).map_err(sql)?;
    let k: i64 = r.get(1).map_err(sql)?;
    let id: Ref = r.get(2).map_err(sql)?;
    let card: Option<Ref> = r.get(8).map_err(sql)?;
    let card = match card {
        Some(c) => Value::String(ix.canonical(&c)?.text()),
        None => Value::Null,
    };
    let cands: Option<String> = r.get(9).map_err(sql)?;
    let candidates: Vec<Value> = match cands {
        Some(text) => serde_json::from_str::<Vec<[String; 2]>>(&text)
            .map_err(|e| format!("lookup_read: bad candidates in lookup_ix: {e}"))?
            .into_iter()
            .map(|[h, rd]| json!({"headword": h, "reading": rd}))
            .collect(),
        None => Vec::new(),
    };
    let event = json!({
        "id": id.text(),
        "at": at,
        "headword": r.get::<_, String>(3).map_err(sql)?,
        "reading": r.get::<_, String>(4).map_err(sql)?,
        "keySrc": r.get::<_, String>(5).map_err(sql)?,
        "source": r.get::<_, String>(6).map_err(sql)?,
        "dwellMs": r.get::<_, i64>(7).map_err(sql)?,
        "cardId": card,
        "candidates": candidates,
    });
    Ok((event, json!([at, id.text(), k])))
}

/// `lookup_read`（模块文件头）。
pub fn read(t: &Truth<'_>, col: i64, req: &Value) -> Result<Value, String> {
    let int = |k: &str| -> Result<Option<i64>, String> {
        match req.get(k) {
            None | Some(Value::Null) => Ok(None),
            Some(v) => v
                .as_i64()
                .map(Some)
                .ok_or_else(|| format!("lookup_read: {k} is not an integer")),
        }
    };
    let opt_text = |k: &str| -> Result<Option<&str>, String> {
        match req.get(k) {
            None | Some(Value::Null) => Ok(None),
            Some(v) => v
                .as_str()
                .map(Some)
                .ok_or_else(|| format!("lookup_read: {k} is not a string")),
        }
    };
    let from = int("from")?;
    let to = int("to")?.unwrap_or(i64::MAX);
    // 游标：上一页回包的 `next` = 上一页最后一条的 `[at, 事件 ID, k]`；没有就从 `from`（含）起。下界的事件 ID 用整数
    // （SQLite 里整数排在一切文本与 BLOB 之前），所以 `(from, 下界, 下界)` 之后就是时刻 >= from 的第一条。
    let floor = |at: i64| (at, Sv::Integer(i64::MIN), i64::MIN);
    let (cur_at, cur_id, cur_k) = match req.get("after") {
        None | Some(Value::Null) => floor(from.unwrap_or(i64::MIN)),
        Some(Value::Array(a)) if a.len() == 3 => {
            match (a[0].as_i64(), a[1].as_str(), a[2].as_i64()) {
                (Some(at), Some(id), Some(k)) => match from {
                    Some(f) if f > at => floor(f),
                    _ => (at, ref_value(&Ref::of(&Key::of(id))), k),
                },
                _ => {
                    return Err(format!(
                        "lookup_read: bad after {}",
                        Value::Array(a.clone())
                    ));
                }
            }
        }
        Some(v) => return Err(format!("lookup_read: bad after {v}")),
    };
    let limit = match req.get("limit") {
        None | Some(Value::Null) => DEFAULT_LIMIT,
        Some(v) => v
            .as_u64()
            .filter(|n| (1..=MAX_LIMIT).contains(n))
            .ok_or_else(|| format!("lookup_read: limit must be 1..={MAX_LIMIT}"))?,
    };
    let with_context = match req.get("context") {
        None | Some(Value::Null) => false,
        Some(v) => v.as_bool().ok_or("lookup_read: context is not a boolean")?,
    };
    let headword = opt_text("headword")?;
    let reading = opt_text("reading")?;
    if reading.is_some() && headword.is_none() {
        return Err("lookup_read: reading without headword".to_owned());
    }
    snapshot(t, |t| {
        let ix = super::super::derive::Index::new(t, col);
        let conn = t.conn();
        let lim = limit as i64;
        let rows = match (headword, reading) {
            (Some(h), Some(rd)) => {
                let mut stmt = conn.prepare_cached(WORD_SQL).map_err(sql)?;
                page(
                    &ix,
                    &mut stmt,
                    params![col, h, rd, cur_at, cur_id, cur_k, to, lim],
                )?
            }
            (Some(h), None) => {
                let mut stmt = conn.prepare_cached(HEADWORD_SQL).map_err(sql)?;
                page(
                    &ix,
                    &mut stmt,
                    params![col, h, cur_at, cur_id, cur_k, to, lim],
                )?
            }
            _ => {
                let mut stmt = conn.prepare_cached(WINDOW_SQL).map_err(sql)?;
                page(&ix, &mut stmt, params![col, cur_at, cur_id, cur_k, to, lim])?
            }
        };
        // 满一页才可能还有：给游标（最后一条的 `[at, 事件 ID, k]`）；不满 = 读完了。
        let next = match rows.last() {
            Some((_, cursor)) if rows.len() as u64 == limit => cursor.clone(),
            _ => Value::Null,
        };
        let mut events: Vec<Value> = rows.into_iter().map(|(e, _)| e).collect();
        if with_context {
            let mut stmt = conn.prepare_cached(CONTEXT_SQL).map_err(sql)?;
            for e in &mut events {
                let id = Ref::of(&Key::of(e["id"].as_str().unwrap_or_default()));
                let context = stmt
                    .query_row(params![col, id], |r| {
                        Ok(json!({
                            "sentence": r.get::<_, String>(0)?,
                            "offset": r.get::<_, Option<i64>>(1)?,
                            "shownMs": r.get::<_, Option<i64>>(2)?,
                        }))
                    })
                    .optional()
                    .map_err(sql)?;
                if let Some(c) = context {
                    e["context"] = c;
                }
            }
        }
        Ok(json!({"events": events, "next": next}))
    })
}

/// 跑一条读语句（列序见 [WINDOW_SQL]），每行 (事件, 游标)。
fn page(
    ix: &super::super::derive::Index<'_, '_>,
    stmt: &mut rusqlite::CachedStatement<'_>,
    p: impl rusqlite::Params,
) -> Result<Vec<(Value, Value)>, String> {
    let mut rows = stmt.query(p).map_err(sql)?;
    let mut out = Vec::new();
    while let Some(r) = rows.next().map_err(sql)? {
        out.push(row_json(ix, r)?);
    }
    Ok(out)
}

/// 本模块执行的语句（查询计划测试用同一份）。
#[cfg(test)]
pub(crate) const STATEMENTS: [&str; 5] =
    [EXISTS_SQL, WINDOW_SQL, WORD_SQL, HEADWORD_SQL, CONTEXT_SQL];

/// 清除对象是这次确认时库里能看到的操作号。线上的标记不携带查询词或时间范围。
fn clear(s: &mut Session<'_, '_>, keys: BTreeSet<i64>, now: i64) -> Result<usize, String> {
    let n = keys.len();
    let mut dots = BTreeSet::new();
    for k in keys {
        s.t.check_cancelled()?;
        dots.insert(s.t.id_of_key(k)?);
        if dots.len() == crate::gen4::op::LOOKUP_PURGE_MAX {
            s.land_native(Body4::LookupPurge(std::mem::take(&mut dots)), now)?;
        }
    }
    if !dots.is_empty() {
        s.land_native(Body4::LookupPurge(dots), now)?;
    }
    Ok(n)
}

/// 这条查词的词头或任一未选候选，折叠后是不是 `target`（`fold_word_key` 的结果）。
fn names_word(headword: &str, cands: Option<&str>, target: &str) -> Result<bool, String> {
    if fold_word_key(headword) == target {
        return Ok(true);
    }
    let Some(cands) = cands else {
        return Ok(false);
    };
    let list: Vec<[Cow<'_, str>; 2]> = serde_json::from_str(cands)
        .map_err(|e| format!("purge: bad candidates in lookup_ix: {e}"))?;
    Ok(list.iter().any(|[h, _]| fold_word_key(h) == target))
}

/// "purge" 的查词分支，范围必须显式给出。词头按折叠后的词键比（`fold_word_key`，BUG-6306）：用户手输的写法
/// 不必与记录逐字相同；也包含未选候选，整条清除。折叠没有索引可用，按词清除要过一遍这个集合的全部查词。
pub(super) fn purge(t: &Truth<'_>, col: i64, req: &Value, now: i64) -> Result<Value, String> {
    let (from, to, word) = match req["scope"].as_str() {
        Some("all") => (None, None, None),
        Some("word") => {
            let word = req["headword"]
                .as_str()
                .map(fold_word_key)
                .filter(|x| !x.is_empty())
                .ok_or("purge: missing headword")?;
            (None, None, Some(word))
        }
        Some("window") => {
            let from = req["from"].as_i64().ok_or("purge: missing from")?;
            let to = req["to"].as_i64().ok_or("purge: missing to")?;
            if from >= to {
                return Err("purge: invalid window".to_owned());
            }
            (Some(from), Some(to), None)
        }
        _ => return Err("purge: missing lookup scope".to_owned()),
    };
    write(t, col, |s| {
        let mut keys = BTreeSet::new();
        if let Some(target) = &word {
            let mut stmt = t
                .conn()
                .prepare_cached("SELECT k, hw, cands FROM lookup_ix WHERE col=?1")
                .map_err(sql)?;
            let mut rows = stmt.query(params![col]).map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let text = |i| -> Result<Option<&str>, String> {
                    r.get_ref(i)
                        .map_err(sql)?
                        .as_str_or_null()
                        .map_err(|e| e.to_string())
                };
                if names_word(text(1)?.unwrap_or_default(), text(2)?, target)? {
                    keys.insert(r.get(0).map_err(sql)?);
                }
            }
        } else {
            let mut stmt = t
                .conn()
                .prepare_cached(
                    "SELECT k FROM lookup_ix WHERE col=?1 AND at>=?2 AND (?3 IS NULL OR at<?3)",
                )
                .map_err(sql)?;
            let rows = stmt
                .query_map(params![col, from.unwrap_or(i64::MIN), to], |r| r.get(0))
                .map_err(sql)?;
            for k in rows {
                keys.insert(k.map_err(sql)?);
            }
        }
        Ok(json!({"clearedLookups":clear(s,keys,now)?}))
    })
}

/// 清掉事件 ID 在 [ids] 里的查词（`cmd/collection_rebuild_carry.rs`：同一条查词在另一个集合里的那一份）。
pub(super) fn purge_ids(t: &Truth<'_>, col: i64, ids: &[Ref], now: i64) -> Result<(), String> {
    if ids.is_empty() {
        return Ok(());
    }
    write(t, col, |s| {
        let mut keys = BTreeSet::new();
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT k FROM lookup_ix WHERE col = ?1 AND id = ?2")
            .map_err(sql)?;
        for id in ids {
            let rows = stmt
                .query_map(params![col, id], |r| r.get(0))
                .map_err(sql)?;
            for k in rows {
                keys.insert(k.map_err(sql)?);
            }
        }
        Ok(json!({"clearedLookups": clear(s, keys, now)?}))
    })?;
    Ok(())
}

/// 清卡与清笔记同一写事务，在卡片缓存被删前读出关联。把当时命中的操作号带到其它副本，
/// 对端无需依赖自己的卡片缓存或别名表。即使同词也不连带删除未关联的查词。
pub(super) fn purge_linked(
    s: &mut Session<'_, '_>,
    kind: EntKind,
    entity: &Key,
    now: i64,
) -> Result<(), String> {
    let cards = match kind {
        EntKind::Card => vec![Ref::of(entity)],
        EntKind::Note => {
            let mut stmt =
                s.t.conn()
                    .prepare_cached("SELECT id FROM cards WHERE col=?1 AND note_id=?2")
                    .map_err(sql)?;
            let rows = stmt
                .query_map(params![s.col, Ref::of(entity)], |r| r.get::<_, Ref>(0))
                .map_err(sql)?;
            rows.collect::<Result<Vec<_>, _>>().map_err(sql)?
        }
        _ => return Ok(()),
    };
    let mut keys = BTreeSet::new();
    {
        let mut stmt =
            s.t.conn()
                .prepare_cached("SELECT k FROM lookup_ix WHERE col=?1 AND card=?2")
                .map_err(sql)?;
        for card in &cards {
            for member in s.ix().class_of(card)? {
                let rows = stmt
                    .query_map(params![s.col, member], |r| r.get::<_, i64>(0))
                    .map_err(sql)?;
                for row in rows {
                    keys.insert(row.map_err(sql)?);
                }
            }
        }
    }
    clear(s, keys, now)?;
    Ok(())
}
