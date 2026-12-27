//! 字段寄存器内核（铁律 H）：修改记录 → 多值寄存器 → 笔记 / 卡片标志 / 笔记类型 / 牌组的物化视图。
//!
//! 设计见 docs/specs/2026-10-23-srs-rust-core.md「第二阶段」。合并规则只在这里写一份，Dart 的
//! `SrsEntityEdits` / `SrsRegister`（packages/fushi_srs/lib/src/field_edit.dart、entities.dart）只是
//! 它的结果视图。一个批量入口 [materialize]，一次 FFI 调用处理一整批实体（一块缓存刷新 / 一次批量读）：
//!
//! - 修改记录是落库形态（canonical JSON 原文 + 服务器时刻 S(e)），解析与校验和 Dart
//!   `SrsFieldEdit.fromJson` 逐条对齐（必填键缺失 / 类型不对、ID 与 dot 不符都判坏数据）；
//! - 寄存器：同 ID 留最后一条 → 去掉被支配的（b 支配 a ⇔ b.ctx 含 a.dot）→ 按排序键（ordering.rs，
//!   与卡片历史共用）从大到小；并发且值不同 = 冲突；被覆盖的候选里值不同、且不全是机器产出的进冲突记录；
//! - 「值相同」的唯一口径 [same_value]：字段文本按「释义样式去重」的规范形比较（内联 `<style>` 与它的
//!   共享样式引用行是同一内容），其它值按规范 JSON 比较（int 与 double 不同、-0.0 与 0.0 不同）；
//! - 删除优先：删除寄存器里有没被支配的整数值 = 已删；与删除并发的内容修改另列出来（待裁决）；
//! - 卡片标志沿「前身」血统继承（广度优先、前身按 UTF-16 序、最多 256 张、防环）；
//! - 落库前的支配裁剪（[land]）与读路径同一个支配判据。
//!
//! 固定向量 packages/fushi_srs/test/registers/fixtures/ 由删除前的 Dart 实现生成，逐条一致。

use std::borrow::Cow;
use std::collections::HashMap;

use serde::Deserialize;
use serde_json::value::RawValue;
use serde_json::{Map, Value, json};
use sha1::{Digest, Sha1};

use crate::history::{NONE_I64, parse_hlc};
use crate::ordering::{SortKey, cmp_utf16};
use crate::style_dedup::same_field_text;

/// 修改记录 ID 的 UUIDv5 命名空间（Dart `srsNamespace`，冻结）。
const SRS_NAMESPACE: &str = "6f1c8a2e-4b7d-5e3f-9a10-2d4c6e8f0b13";

const KINDS: [&str; 5] = ["profile", "deck", "notetype", "note", "card"];

const KEY_DELETED: &str = "deleted";

/// 同步 v2 投影出的**合成**修改记录的写入者前缀（标签 OR-Set 每条笔记一行的 `sync2:tags:<笔记>`，见
/// store/sync2/semantics.rs `tags_writer`）。合成行不是某个作者的一次写入，没有因果 dot（`s` 恒为 1、`ctx` 空）：
/// 拿它和删除比「谁看见过谁」永远是「并发」。它与删除的并发由同步 v2 的扣住机制按底层 `#tag` 操作判定
/// （semantics.rs `evaluate_holds`：并发就扣住删除进冲突中心，删除根本不落进投影），这里不再判它。
pub(crate) const SYNTHETIC_WRITER_PREFIX: &str = "sync2:";
const HISTORY_FROM: &str = "historyFrom/";

/// 卡片血统（自己在前、再按广度优先列出前身）最多列多少张（[cards_group]）。超出的前身不进血统，统计归属
/// （`store/caches.rs` `stat_groups`）看到的后代表也随之截短；`store/gen4/cache.rs` 的就地升级按它判哪些分量可能截短。
pub(crate) const LINEAGE_MAX: usize = 256;

// ---------------------------------------------------------------- 因果上下文

/// dotted version vector（causal_context.dart）：连续前缀 vv + 额外 dot 集合 cloud。只读：这里只判
/// 「含不含某个 dot」；本机写入者的上下文维护（合并 / 闭包）仍在 Dart 的 `SrsEditWriter`。
#[derive(Debug, Default)]
struct Ctx {
    vv: HashMap<String, i64>,
    cloud: HashMap<String, Vec<i64>>,
}

impl Ctx {
    /// Dart `SrsCausalContext.fromJson`：不是对象当空；vv 只认整数且 > 0；cloud 只认整数列表。
    fn parse(v: Option<&Value>) -> Ctx {
        let mut ctx = Ctx::default();
        let Some(Value::Object(m)) = v else {
            return ctx;
        };
        if let Some(Value::Object(vv)) = m.get("vv") {
            for (k, x) in vv {
                if let Some(n) = x.as_i64() {
                    if n > 0 {
                        ctx.vv.insert(k.clone(), n);
                    }
                }
            }
        }
        if let Some(Value::Object(cloud)) = m.get("cloud") {
            for (k, x) in cloud {
                if let Value::Array(xs) = x {
                    let set: Vec<i64> = xs.iter().filter_map(Value::as_i64).collect();
                    if !set.is_empty() {
                        ctx.cloud.insert(k.clone(), set);
                    }
                }
            }
        }
        ctx
    }

    fn contains(&self, writer: &str, seq: i64) -> bool {
        if seq <= self.vv.get(writer).copied().unwrap_or(0) {
            return true;
        }
        self.cloud.get(writer).is_some_and(|s| s.contains(&seq))
    }
}

// ---------------------------------------------------------------- 修改记录

// 与列重复的键（id / p / k / e / f / w / s）在 srs.db v18 的瘦存里不在 JSON 里（store/slim.rs）：都可缺，缺了从
// [EditCols] 补；原文（不是瘦存）缺必需的键照旧报错。
#[derive(Deserialize)]
struct WireEdit<'a> {
    #[serde(default, borrow)]
    id: Option<&'a RawValue>,
    #[serde(default, borrow, rename = "p")]
    _p: Option<Cow<'a, str>>,
    #[serde(default, borrow)]
    k: Option<Cow<'a, str>>,
    #[serde(default, borrow)]
    e: Option<Cow<'a, str>>,
    #[serde(default, borrow)]
    f: Option<Cow<'a, str>>,
    #[serde(default, borrow)]
    w: Option<Cow<'a, str>>,
    #[serde(default)]
    s: Option<i64>,
    #[serde(default)]
    ctx: Option<Value>,
    #[serde(default)]
    v: Option<Value>,
    #[serde(borrow)]
    hlc: Cow<'a, str>,
    #[serde(default, borrow)]
    #[serde(rename = "ts")]
    _ts: Option<Cow<'a, str>>,
    #[serde(default)]
    m: Option<Value>,
}

/// 一条解析好的修改记录。
struct Edit<'a> {
    id: String,
    kind: &'static str,
    entity: Cow<'a, str>,
    key: Cow<'a, str>,
    writer: Cow<'a, str>,
    seq: i64,
    ctx: Ctx,
    value: Value,
    physical: i64,
    counter: i64,
    hlc_writer: String,
    server_time: Option<i64>,
    machine: bool,
}

impl Edit<'_> {
    fn sort_key(&self) -> SortKey<'_> {
        SortKey::new(
            self.physical,
            self.counter,
            &self.hlc_writer,
            &self.id,
            self.server_time,
        )
    }

    /// b 支配 a ⇔ b 的作者修改时已经看见了 a（dot 不同且 b.ctx 含 a.dot）。
    fn dominates(&self, other: &Edit<'_>) -> bool {
        !(self.writer == other.writer && self.seq == other.seq)
            && self.ctx.contains(&other.writer, other.seq)
    }

    /// 谁也没看见谁。
    fn concurrent(&self, other: &Edit<'_>) -> bool {
        !self.ctx.contains(&other.writer, other.seq) && !other.ctx.contains(&self.writer, self.seq)
    }
}

fn uuid_bytes(uuid: &str) -> [u8; 16] {
    let hex: Vec<u8> = uuid.bytes().filter(|b| *b != b'-').collect();
    let mut out = [0u8; 16];
    for i in 0..16 {
        let s = std::str::from_utf8(&hex[2 * i..2 * i + 2]).expect("ascii");
        out[i] = u8::from_str_radix(s, 16).expect("namespace is a uuid");
    }
    out
}

fn hex(bytes: &[u8]) -> String {
    const H: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push(H[(b >> 4) as usize] as char);
        s.push(H[(b & 15) as usize] as char);
    }
    s
}

/// RFC 9562 UUIDv5（Dart `uuidV5`，native/fushi_compute 同一算法）。
fn uuid_v5(namespace: &[u8; 16], name: &str) -> String {
    let mut h = Sha1::new();
    h.update(namespace);
    h.update(name.as_bytes());
    let d = h.finalize();
    let mut b = [0u8; 16];
    b.copy_from_slice(&d[..16]);
    b[6] = (b[6] & 0x0f) | 0x50;
    b[8] = (b[8] & 0x3f) | 0x80;
    let x = hex(&b);
    format!(
        "{}-{}-{}-{}-{}",
        &x[0..8],
        &x[8..12],
        &x[12..16],
        &x[16..20],
        &x[20..32]
    )
}

/// 修改记录 ID（Dart `SrsIds.fieldEdit`）：由 dot 决定。同步 v2 的投影行（sync2）与这里同一个函数。
pub fn edit_id(writer: &str, seq: i64) -> String {
    uuid_v5(&uuid_bytes(SRS_NAMESPACE), &format!("edit/{writer}/{seq}"))
}

/// Dart `SrsFieldEdit.fromJson`：kind 不认识 / 必填键缺失或类型不对 / ID 与 dot 不符 → 坏数据。
/// 修改记录行里与 JSON 键重复的列（ID 已解码成文本）。读 `jslim` + 这些列的读者（store/slim.rs）用它代替拼回的 `json`。
pub(crate) struct EditCols {
    pub id: String,
    pub k: String,
    pub e: String,
    pub f: String,
    pub w: String,
    pub s: i64,
}

fn parse_edit<'a>(
    stored: &'a str,
    server_time: Option<i64>,
    cols: Option<&'a EditCols>,
    ns: &[u8; 16],
) -> Result<Edit<'a>, String> {
    // 瘦存 `~<原文没有的键>{…}`：去掉的键从列补，记为原文没有的不补（与 slim::expand 拼回的原文同义）。
    let (json, absent, cols) = match (stored.strip_prefix('~'), cols) {
        (Some(rest), Some(c)) => {
            let brace = rest.find('{').ok_or("bad slim field edit")?;
            (&rest[brace..], &rest[..brace], Some(c))
        }
        (Some(_), None) => return Err("slim field edit read without its columns".to_owned()),
        (None, _) => (stored, "", None),
    };
    let w: WireEdit<'a> = serde_json::from_str(json).map_err(|e| format!("bad field edit: {e}"))?;
    let col = |v: Option<Cow<'a, str>>,
               key: &str,
               pick: fn(&'a EditCols) -> &'a str|
     -> Option<Cow<'a, str>> {
        v.or_else(|| {
            cols.filter(|_| !absent.split(',').any(|a| a == key))
                .map(|c| Cow::Borrowed(pick(c)))
        })
    };
    let need = |v: Option<Cow<'a, str>>, key: &str| {
        v.ok_or_else(|| format!("bad field edit: missing field `{key}`"))
    };
    // p 解出来用不到：瘦存里缺了不补，原文缺照旧报错。
    need(col(w._p, "p", |c| &c.id), "p")?;
    let k = col(w.k, "k", |c| &c.k);
    let e = need(col(w.e, "e", |c| &c.e), "e")?;
    let f = need(col(w.f, "f", |c| &c.f), "f")?;
    let wr = need(col(w.w, "w", |c| &c.w), "w")?;
    let seq = match w.s {
        Some(s) => s,
        None => cols
            .filter(|_| !absent.split(',').any(|a| a == "s"))
            .map(|c| c.s)
            .ok_or("bad field edit: missing field `s`")?,
    };
    let given_id: Option<Cow<'a, str>> = match w.id {
        Some(raw) if raw.get().starts_with('"') => Some(Cow::Owned(
            serde_json::from_str(raw.get()).map_err(|e| format!("bad field edit id: {e}"))?,
        )),
        Some(_) => None,
        None => col(None, "id", |c| &c.id),
    };
    edit_of_parts(
        k.as_deref(),
        e,
        f,
        wr,
        seq,
        given_id.as_deref(),
        w.ctx.as_ref(),
        w.v,
        &w.hlc,
        w.m == Some(Value::Bool(true)),
        server_time,
        ns,
    )
}

/// [parse_edit] 与 [edit_of_object] 共同的后一半：种类、HLC、ID 与 dot 相符的校验。
#[allow(clippy::too_many_arguments)]
fn edit_of_parts<'a>(
    k: Option<&str>,
    entity: Cow<'a, str>,
    key: Cow<'a, str>,
    writer: Cow<'a, str>,
    seq: i64,
    given_id: Option<&str>,
    ctx: Option<&Value>,
    value: Option<Value>,
    hlc: &str,
    machine: bool,
    server_time: Option<i64>,
    ns: &[u8; 16],
) -> Result<Edit<'a>, String> {
    let kind = match k {
        Some(k) => KINDS
            .iter()
            .copied()
            .find(|x| *x == k)
            .ok_or_else(|| format!("unknown entity kind {k}"))?,
        None => return Err("unknown entity kind null".to_owned()),
    };
    let (physical, counter, hlc_writer) = {
        let (p, c, wr) = parse_hlc(hlc)?;
        (p, c, wr.to_owned())
    };
    let id = uuid_v5(ns, &format!("edit/{writer}/{seq}"));
    if let Some(given) = given_id {
        if given != id {
            return Err(format!("field edit id mismatch: {given} vs {id}"));
        }
    }
    Ok(Edit {
        id,
        kind,
        entity,
        key,
        writer,
        seq,
        ctx: Ctx::parse(ctx),
        value: value.unwrap_or(Value::Null),
        physical,
        counter,
        hlc_writer,
        server_time,
        machine,
    })
}

/// 一条修改行的**对象**（内核读命令拼行时手里那份、还没写成文本的 JSON 对象，`store/gen4/derive.rs`
/// `edit_lines_with`）直接当修改记录：与 [parse_edit] 解它写成的文本得到的逐字段相同（测试
/// `object_edits_are_the_parsed_lines`），只是不把几十 KB 的字段正文再解析一遍（BUG-5572）。键的类型不对与解析文本
/// 时一样报坏数据。
fn edit_of_object(
    mut m: Map<String, Value>,
    server_time: Option<i64>,
    ns: &[u8; 16],
) -> Result<Edit<'static>, String> {
    let mut text = |k: &str| -> Result<Option<String>, String> {
        match m.remove(k) {
            None | Some(Value::Null) => Ok(None),
            Some(Value::String(s)) => Ok(Some(s)),
            Some(_) => Err(format!("bad field edit: `{k}` is not a string")),
        }
    };
    let need = |v: Option<String>, key: &str| {
        v.map(Cow::Owned)
            .ok_or_else(|| format!("bad field edit: missing field `{key}`"))
    };
    need(text("p")?, "p")?;
    let k = text("k")?;
    let e = need(text("e")?, "e")?;
    let f = need(text("f")?, "f")?;
    let wr = need(text("w")?, "w")?;
    let hlc = text("hlc")?.ok_or("bad field edit: missing field `hlc`")?;
    // 解析文本时 `id` 不是字符串就不核对（[parse_edit] 同）。
    let given_id = match m.remove("id") {
        Some(Value::String(s)) => Some(s),
        _ => None,
    };
    let seq = match m.remove("s") {
        None | Some(Value::Null) => return Err("bad field edit: missing field `s`".to_owned()),
        Some(v) => v.as_i64().ok_or("bad field edit: `s` is not an integer")?,
    };
    let machine = m.get("m") == Some(&Value::Bool(true));
    let ctx = m.remove("ctx");
    edit_of_parts(
        k.as_deref(),
        e,
        f,
        wr,
        seq,
        given_id.as_deref(),
        ctx.as_ref(),
        m.remove("v"),
        &hlc,
        machine,
        server_time,
        ns,
    )
}

// ---------------------------------------------------------------- 「值相同」

/// 规范 JSON 相等（Dart `srsCanonicalJson(a) == srsCanonicalJson(b)`）：对象键序无关；
/// 整数与浮点不同（`1` ≠ `1.0`），浮点按位比较（`-0.0` ≠ `0.0`）。
fn canonical_eq(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Null, Value::Null) => true,
        (Value::Bool(x), Value::Bool(y)) => x == y,
        (Value::String(x), Value::String(y)) => x == y,
        (Value::Number(x), Value::Number(y)) => {
            if x.is_f64() || y.is_f64() {
                x.is_f64()
                    && y.is_f64()
                    && x.as_f64().map(f64::to_bits) == y.as_f64().map(f64::to_bits)
            } else {
                x == y
            }
        }
        (Value::Array(x), Value::Array(y)) => {
            x.len() == y.len() && x.iter().zip(y).all(|(p, q)| canonical_eq(p, q))
        }
        (Value::Object(x), Value::Object(y)) => {
            x.len() == y.len()
                && x.iter()
                    .all(|(k, v)| y.get(k).is_some_and(|w| canonical_eq(v, w)))
        }
        _ => false,
    }
}

/// 「值相同」的唯一口径（冲突判定、no-op 判定都用它）。
pub fn same_value(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::String(x), Value::String(y)) => same_field_text(x, y),
        _ => canonical_eq(a, b),
    }
}

// ---------------------------------------------------------------- 寄存器

/// 一个字段键的合并结果。下标都指向该实体的输入切片。
struct Register {
    key: String,
    /// 没被支配的记录，按排序键从大到小；第一条是当前生效值。
    live: Vec<usize>,
    conflicted: bool,
    visible_losers: Vec<usize>,
}

/// 一个实体的全部寄存器（键按首次出现的顺序，与 Dart `Map` 同序）。
struct Entity<'e, 'a> {
    edits: &'e [Edit<'a>],
    regs: Vec<Register>,
}

impl<'e, 'a> Entity<'e, 'a> {
    fn build(edits: &'e [Edit<'a>]) -> Self {
        let mut order: Vec<(&str, Vec<usize>)> = Vec::new();
        let mut at: HashMap<&str, usize> = HashMap::new();
        for (i, e) in edits.iter().enumerate() {
            let k: &str = &e.key;
            match at.get(k) {
                Some(&p) => order[p].1.push(i),
                None => {
                    at.insert(k, order.len());
                    order.push((k, vec![i]));
                }
            }
        }
        let regs = order
            .into_iter()
            .map(|(k, idx)| resolve(k, edits, &idx))
            .collect();
        Entity { edits, regs }
    }

    fn reg(&self, key: &str) -> Option<&Register> {
        self.regs.iter().find(|r| r.key == key)
    }

    /// 生效值（没有记录 / 寄存器空 = null）。
    fn value(&self, key: &str) -> &Value {
        static NULL: Value = Value::Null;
        match self.reg(key).and_then(|r| r.live.first()) {
            Some(&i) => &self.edits[i].value,
            None => &NULL,
        }
    }

    /// 这个键有没有值：生效值为 null 与没有记录是同一状态（「未设」）。带子键的映射（笔记 `f/`、笔记类型
    /// `fieldDef/` `tmplDef/` `fieldDesc/`）按它决定这一项在不在——时间线恢复把「那一刻还没有的键」写回 null
    /// （store/sync2/timeline.rs `restored_value`），这一项就回到不存在：之后才加的模板 / 字段消失，内置笔记类型被改过的
    /// 模板 / 字段回到跟随代码的默认值，而不是变成一份全空的定义盖住它。
    /// 例外：卡片标志的血统继承（[cards_group]）里自己的 null 是显式值（`buried = null` = 取消埋卡），不走这里。
    fn is_set(&self, key: &str) -> bool {
        !self.value(key).is_null()
    }

    /// 删除优先：删除寄存器里第一条值为整数的候选的值。
    fn deleted_at(&self) -> Option<i64> {
        let r = self.reg(KEY_DELETED)?;
        r.live.iter().find_map(|&i| self.edits[i].value.as_i64())
    }

    /// 与删除记录并发（谁也没看见谁）的内容修改（原 Dart `srsEditsConcurrentWithDelete`）。
    fn concurrent_with_delete(&self) -> Vec<usize> {
        let Some(del) = self.reg(KEY_DELETED) else {
            return Vec::new();
        };
        let deletes: Vec<&Edit<'_>> = del
            .live
            .iter()
            .map(|&i| &self.edits[i])
            .filter(|e| e.value.as_i64().is_some())
            .collect();
        if deletes.is_empty() {
            return Vec::new();
        }
        let mut out = Vec::new();
        for r in &self.regs {
            if r.key == KEY_DELETED {
                continue;
            }
            for &c in &r.live {
                // 合成行没有因果 dot，不参与（[SYNTHETIC_WRITER_PREFIX]）。
                if self.edits[c].writer.starts_with(SYNTHETIC_WRITER_PREFIX) {
                    continue;
                }
                if deletes.iter().any(|d| d.concurrent(&self.edits[c])) {
                    out.push(c);
                }
            }
        }
        out
    }

    /// 内容类待裁决（Dart `SrsNoteView.hasPendingDecision`）。
    ///
    /// 已删除的实体只看「与删除并发的修改」：删除是这条记录上最后的决定，被删的内容既看不见也没法编辑，上面遗留的字段
    /// 冲突此刻没有要用户决定的事（BUG-5881：两台设备各改过同一字段、之后一台删掉，「确认删除」只再写一次删除，
    /// 字段冲突那一半判据不受删除影响，行一直挂在「等你决定的笔记」里）。恢复（删除寄存器回到 null）后字段冲突照旧
    /// 算待裁决——寄存器本身没动，恢复写的是删除键，实体照常重算。改这里的判据要同时升两代缓存的修订号
    /// （新代 `store/gen4/cache.rs` `CACHE_RULES`，协议 3 `store/cache_rev.rs` `CACHE_REVISION`）。
    fn pending_decision(&self, concurrent: &[usize]) -> bool {
        if self.deleted_at().is_some() {
            !concurrent.is_empty()
        } else {
            self.regs.iter().any(|r| r.conflicted)
        }
    }

    fn registers_json(&self) -> Value {
        Value::Array(
            self.regs
                .iter()
                .map(|r| json!([r.key, r.live, u8::from(r.conflicted), r.visible_losers]))
                .collect(),
        )
    }
}

/// 合并一个字段键上的全部记录（原 Dart `srsResolveRegister`；顺序无关、幂等）。
fn resolve(key: &str, edits: &[Edit<'_>], idx: &[usize]) -> Register {
    // 同 ID 留最后一条。
    let mut all: Vec<usize> = Vec::with_capacity(idx.len());
    for (p, &i) in idx.iter().enumerate() {
        if !idx[p + 1..].iter().any(|&j| edits[j].id == edits[i].id) {
            all.push(i);
        }
    }
    let mut live: Vec<usize> = all
        .iter()
        .copied()
        .filter(|&a| !all.iter().any(|&b| edits[b].dominates(&edits[a])))
        .collect();
    live.sort_by(|&a, &b| edits[b].sort_key().cmp(&edits[a].sort_key()));
    let (conflicted, visible_losers) = match live.first() {
        None => (false, Vec::new()),
        Some(&w) => {
            let winner = &edits[w];
            let losers: Vec<usize> = live[1..]
                .iter()
                .copied()
                .filter(|&i| !same_value(&edits[i].value, &winner.value))
                .collect();
            let conflicted = !losers.is_empty();
            let visible = if winner.machine && losers.iter().all(|&i| edits[i].machine) {
                Vec::new()
            } else {
                losers
            };
            (conflicted, visible)
        }
    };
    Register {
        key: key.to_owned(),
        live,
        conflicted,
        visible_losers,
    }
}

// ---------------------------------------------------------------- 物化：取值
//
// 寄存器的值来自别的设备 / 导入包，落日志时不校验类型。类型不符一律按没写过（`as_str()` / `as_i64()` 取不到就走
// 缺省那一支）：视图是整批一起出的（牌组树、全部笔记类型、一趟缓存刷新），一处坏值让这里报错就等于整批都没有，
// 而日志会随同步扩散、删不掉（BUG-6458）。笔记只有身份记录缺 `guid` / `noteTypeId` 才算不成形。

fn get<'v>(m: &'v Value, key: &str) -> &'v Value {
    static NULL: Value = Value::Null;
    match m {
        Value::Object(o) => o.get(key).unwrap_or(&NULL),
        _ => &NULL,
    }
}

/// `SrsEntityRecord.createdAt`，没有 = 0。
fn created_at(payload: &Value) -> i64 {
    get(payload, "createdAt").as_i64().unwrap_or(0)
}

// ---------------------------------------------------------------- 物化：笔记

/// 笔记的字段值（视图的 `f`）：(字段 ID, 值)，按寄存器序。[note_view] 与只要几个字段的 [note_fields_of] 共用。
fn note_fields(ent: &Entity<'_, '_>) -> Vec<(String, String)> {
    let mut fields: Vec<(String, String)> = Vec::new();
    for r in &ent.regs {
        if !ent.is_set(&r.key) {
            continue;
        }
        if let Some(id) = r.key.strip_prefix("f/") {
            let v = match ent.value(&r.key) {
                Value::String(s) => s.clone(),
                _ => String::new(),
            };
            fields.push((id.to_owned(), v));
        }
    }
    fields
}

/// 一条笔记的修改行（可以只是其中几个字段寄存器的行）→ 这些行里的字段值，与 [note_view_of] 的 `f` 同一个口径
/// （[note_fields]）。协议 4 的缓存层只重算笔记行里由类型派生的列时用（`store/gen4/cache.rs` `refresh_note_keys`）：
/// 不要身份记录、标签与别的寄存器。
pub(crate) fn note_fields_of(edits: &[StoredEdit<'_>]) -> Result<Vec<(String, String)>, String> {
    let parsed = parse_stored(edits)?;
    Ok(note_fields(&Entity::build(&parsed)))
}

fn note_view(ent: &Entity<'_, '_>, payload: &Value, concurrent: &[usize]) -> Result<Value, String> {
    let fields: Vec<Value> = note_fields(ent)
        .into_iter()
        .map(|(id, v)| json!([id, v]))
        .collect();
    let tags: Vec<Value> = match ent.value("tags") {
        Value::Array(xs) => xs.iter().filter(|x| x.is_string()).cloned().collect(),
        _ => Vec::new(),
    };
    let note_type = ent
        .value("noteType")
        .as_str()
        .or_else(|| get(payload, "noteTypeId").as_str())
        .ok_or("noteTypeId missing")?;
    let guid = get(payload, "guid").as_str().ok_or("guid missing")?;
    Ok(json!({
        "nt": note_type,
        "g": guid,
        "ca": created_at(payload),
        "f": fields,
        "t": tags,
        "s": ent.value("source"),
        "dk": ent.value("deck").as_str(),
        "da": ent.deleted_at(),
        "pd": ent.pending_decision(concurrent),
    }))
}

// ---------------------------------------------------------------- 物化：卡片标志

fn card_flags(inherited: &HashMap<&str, &Value>, note_deck: Option<&str>, fallback: &str) -> Value {
    static NULL: Value = Value::Null;
    let val = |k: &str| -> &Value { inherited.get(k).copied().unwrap_or(&NULL) };
    let deck = val("deck").as_str().or(note_deck).unwrap_or(fallback);
    let new_pos = match val("newPos") {
        Value::Number(n) => match n.as_i64() {
            Some(i) if n.is_i64() => Some(i),
            // Dart `num.toInt()`：向零截断。
            _ => n.as_f64().map(|f| f as i64),
        },
        _ => None,
    };
    json!({
        "dk": deck,
        "su": *val("suspended") == Value::Bool(true),
        "bu": val("buried").as_i64(),
        "fl": val("flag").as_i64().unwrap_or(0),
        "np": new_pos,
    })
}

// ---------------------------------------------------------------- 物化：笔记类型

#[derive(Clone)]
struct FieldDef {
    id: String,
    name: String,
    ord: i64,
    anki_num: Option<i64>,
    description: String,
    deleted: bool,
}

#[derive(Clone)]
struct TemplateDef {
    id: String,
    name: String,
    ord: i64,
    front: String,
    back: String,
    anki_num: Option<i64>,
    deleted: bool,
}

/// 定义 [v] 里的字符串 [key]，没有 = 空串。
fn def_text(v: &Value, key: &str) -> String {
    get(v, key).as_str().unwrap_or("").to_owned()
}

/// Dart `SrsFieldDef.fromValue`：不是对象当空对象。
fn field_def(id: &str, v: &Value) -> FieldDef {
    FieldDef {
        id: id.to_owned(),
        name: def_text(v, "name"),
        ord: get(v, "ord").as_i64().unwrap_or(0),
        anki_num: get(v, "ankiNum").as_i64(),
        description: String::new(),
        deleted: *get(v, "deleted") == Value::Bool(true),
    }
}

fn template_def(id: &str, v: &Value) -> TemplateDef {
    TemplateDef {
        id: id.to_owned(),
        name: def_text(v, "name"),
        ord: get(v, "ord").as_i64().unwrap_or(0),
        front: def_text(v, "front"),
        back: def_text(v, "back"),
        anki_num: get(v, "ankiNum").as_i64(),
        deleted: *get(v, "deleted") == Value::Bool(true),
    }
}

fn field_json(f: &FieldDef) -> Value {
    json!({"id": f.id, "name": f.name, "ord": f.ord, "ankiNum": f.anki_num, "description": f.description, "deleted": f.deleted})
}

fn template_json(t: &TemplateDef) -> Value {
    json!({"id": t.id, "name": t.name, "ord": t.ord, "front": t.front, "back": t.back, "ankiNum": t.anki_num, "deleted": t.deleted})
}

/// 按插入顺序的小映射（Dart `Map` 语义：覆盖保留原位置，新键追加）。
struct Ordered<T> {
    items: Vec<T>,
}

impl<T> Ordered<T> {
    fn put(&mut self, id: &str, item: T, id_of: impl Fn(&T) -> &str) {
        match self.items.iter().position(|x| id_of(x) == id) {
            Some(p) => self.items[p] = item,
            None => self.items.push(item),
        }
    }
}

fn by_ord(a_ord: i64, a_id: &str, b_ord: i64, b_id: &str) -> std::cmp::Ordering {
    a_ord.cmp(&b_ord).then_with(|| cmp_utf16(a_id, b_id))
}

fn note_type_view(ent: &Entity<'_, '_>, payload: &Value, builtin: &Value) -> Value {
    let mut fields = Ordered::<FieldDef> { items: Vec::new() };
    let mut templates = Ordered::<TemplateDef> { items: Vec::new() };
    // 内置字段 id → (改名前的默认名, 现在的默认名)。字段定义修改记录是整份快照（调序 / 改名都写全份），
    // 旧版本写下的快照里名字还是旧默认名——等于旧默认名就当「没改过名」，显示现在的默认名。
    // 只在物化时认、不写任何修改记录：多设备各自升级不产生同步操作，也就不会有冲突或重复改名。
    let mut legacy_names: Vec<(String, String, String)> = Vec::new();
    if let Value::Array(bf) = get(builtin, "fields") {
        for f in bf {
            let id = get(f, "id").as_str().unwrap_or("");
            if let Some(legacy) = get(f, "legacyName").as_str() {
                legacy_names.push((id.to_owned(), legacy.to_owned(), def_text(f, "name")));
            }
            let mut d = field_def(id, f);
            d.description = def_text(f, "description");
            fields.put(id, d, |x| &x.id);
        }
    }
    if let Value::Array(bt) = get(builtin, "templates") {
        for t in bt {
            let id = get(t, "id").as_str().unwrap_or("");
            templates.put(id, template_def(id, t), |x| &x.id);
        }
    }
    // 每条字段 / 模板定义修改记录本身（含已删除的）：Anki 导入按它解析字段 ID（definedFields）。
    let mut edited_fields: Vec<FieldDef> = Vec::new();
    let mut edited_templates: Vec<TemplateDef> = Vec::new();
    for r in &ent.regs {
        if !ent.is_set(&r.key) {
            continue;
        }
        if let Some(id) = r.key.strip_prefix("fieldDef/") {
            let mut d = field_def(id, ent.value(&r.key));
            if let Some((_, _, current)) = legacy_names
                .iter()
                .find(|(lid, legacy, _)| lid == id && *legacy == d.name)
            {
                d.name = current.clone();
            }
            edited_fields.push(d.clone());
            fields.put(id, d, |x| &x.id);
        } else if let Some(id) = r.key.strip_prefix("tmplDef/") {
            let t = template_def(id, ent.value(&r.key));
            edited_templates.push(t.clone());
            templates.put(id, t, |x| &x.id);
        }
    }
    // 字段说明是独立键，定义都物化完再并进去。生效值为 null = 未设（[Entity::is_set]）：内置字段留代码默认说明，
    // 不被一份空说明盖住。
    for r in &ent.regs {
        let Some(id) = r.key.strip_prefix("fieldDesc/") else {
            continue;
        };
        if !ent.is_set(&r.key) {
            continue;
        }
        let desc = match ent.value(&r.key) {
            Value::String(s) => s.clone(),
            _ => String::new(),
        };
        if let Some(f) = fields.items.iter_mut().find(|f| f.id == id) {
            f.description = desc;
        }
    }
    let mut live_fields: Vec<FieldDef> = fields
        .items
        .iter()
        .filter(|f| !f.deleted)
        .cloned()
        .collect();
    live_fields.sort_by(|a, b| by_ord(a.ord, &a.id, b.ord, &b.id));
    let mut live_templates: Vec<TemplateDef> = templates
        .items
        .iter()
        .filter(|t| !t.deleted)
        .cloned()
        .collect();
    live_templates.sort_by(|a, b| by_ord(a.ord, &a.id, b.ord, &b.id));

    // Dart 旧实现 `_haveDefs`（apkg 导入）：未删除的物化结果在前，再按记录顺序用定义记录本身覆盖。
    let mut defined_fields = Ordered::<FieldDef> {
        items: live_fields.clone(),
    };
    for d in edited_fields {
        let id = d.id.clone();
        defined_fields.put(&id, d, |x| &x.id);
    }
    let mut defined_templates = Ordered::<TemplateDef> {
        items: live_templates.clone(),
    };
    for t in edited_templates {
        let id = t.id.clone();
        defined_templates.put(&id, t, |x| &x.id);
    }

    // 修改记录优先，没写过用内置的代码默认值（不是内置类型 = null，取不到）。
    let pick = |key: &str, builtin_key: &str| -> Option<String> {
        ent.value(key)
            .as_str()
            .or_else(|| get(builtin, builtin_key).as_str())
            .map(str::to_owned)
    };
    let name = pick("name", "name").unwrap_or_default();
    let css = pick("css", "css").unwrap_or_default();
    let term = pick("termField", "termFieldId");
    // 词频序字段（新卡按词频出卡的排序键来源）：与词条字段同一套「修改记录优先、否则内置默认」。
    let freq = pick("freqField", "freqFieldId");
    // 实际生效的词频序字段（缓存行 `freq_rank` 的来源、编辑页「词频序字段」标签都读它，规则只在这里写一次）：
    // 显式设的 `freq`（字段还在时），否则名为 `FreqSort` / `FrequencyRank` 的字段（去首尾空白、不分大小写——Lapis 及其衍生类型、
    // 从 Anki 导入的同类笔记都用这个名字）；都没有 = None。
    let freq_effective = effective_frequency_field(freq.as_deref(), &live_fields);
    // 实际生效的单词字段（笔记缓存行 `term_key` 的来源：查词弹窗的复习标记与制卡查重都按它匹配；编辑页「单词字段」
    // 的「自动」也显示它，规则只在这里写一次）：显式设的 / 内置默认的 `term`（字段还在时），否则第一个名字像单词
    // 字段的字段（[WORD_FIELD_NAMES]）；都没有 = None。从 Anki 导入、AnkiConnect 建的笔记类型没有显式设置，以前
    // 这里一律 None，整类笔记查不到（BUG-5943）。
    let term_effective = effective_term_field(term.as_deref(), &live_fields);
    // 排序字段（Anki 的 sort field `sortf`）：浏览页的主字段、排序列与笔记缓存 `sort_field` 都读它。显式设的字段
    // 还在就用它，否则第一个字段（规则只在这里写一次，`se` 是生效值）。
    let sort = ent.value("sortField").as_str();
    let sort_effective = sort
        .filter(|id| live_fields.iter().any(|f| f.id == *id))
        .map(str::to_owned)
        .or_else(|| live_fields.first().map(|f| f.id.clone()));
    // 浏览预览的副字段（字段 ID 列表，按字段顺序、只留还在的、去掉排序字段，最多 [BROWSE_FIELDS_MAX] 个）；没设 =
    // None（自动：排序字段之外按字段顺序的前两个非空字段）。设成空列表 = 不显示副字段；选过的字段一个都不剩时也是
    // None（回到自动）。
    let browse = browse_fields(
        ent.value("browseFields"),
        &live_fields,
        sort_effective.as_deref(),
    );
    // 媒体别名表（BUG-5950，Dart `SrsMediaAliases`）：Anki 原媒体名 → 内容寻址的存储名。机器写的，值坏了不让整个
    // 笔记类型物化失败：不是列表 / 校验后一对都不剩 = null（Dart 读成空表）。
    let media_aliases = media_aliases(ent.value("mediaAliases"));
    json!({
        "ak": get(payload, "ankiNum").as_i64().unwrap_or(0),
        "nk": get(payload, "ntKind").as_str().unwrap_or("standard"),
        "nm": name,
        "fs": live_fields.iter().map(field_json).collect::<Vec<_>>(),
        "ts": live_templates.iter().map(template_json).collect::<Vec<_>>(),
        "df": defined_fields.items.iter().map(field_json).collect::<Vec<_>>(),
        "dt": defined_templates.items.iter().map(template_json).collect::<Vec<_>>(),
        "css": css,
        "tf": term,
        "te": term_effective,
        "qf": freq,
        "qe": freq_effective,
        "sf": sort,
        "se": sort_effective,
        "bf": browse,
        "ma": media_aliases,
        "da": ent.deleted_at(),
        "bk": get(payload, "builtin").as_str(),
    })
}

/// 一张媒体别名表最多几对（Dart `kSrsMediaAliasesMaxPairs`）。
pub(crate) const MEDIA_ALIASES_MAX_PAIRS: usize = 2048;

/// 一张媒体别名表全部名字（原名 + 存储名）的 UTF-8 字节总数上限（Dart `kSrsMediaAliasesMaxBytes`）。
pub(crate) const MEDIA_ALIASES_MAX_BYTES: usize = 256 * 1024;

/// 媒体别名表里单个名字最多几个 UTF-16 码元（Dart `kSrsMediaAliasNameMax`）。
pub(crate) const MEDIA_ALIAS_NAME_MAX: usize = 255;

/// 能不能当媒体别名表里的名字（Dart `srsIsMediaAliasName`，逐条一致）：非空、不超过 [MEDIA_ALIAS_NAME_MAX] 个
/// UTF-16 码元、裸文件名（不含 `/`、反斜杠、`:`，不是 `.` / `..`）、不含控制字符（U+0000–U+001F、U+007F）。
pub(crate) fn is_media_alias_name(n: &str) -> bool {
    !n.is_empty()
        && n.encode_utf16().count() <= MEDIA_ALIAS_NAME_MAX
        && n != "."
        && n != ".."
        && !n
            .chars()
            .any(|c| c < '\u{20}' || c == '\u{7f}' || matches!(c, '/' | '\\' | ':'))
}

/// 见 [note_type_view] 里 `ma` 的说明。校验与 Dart `SrsMediaAliases.fromWire` 逐条一致：只认恰好两个字符串的项、
/// 两个名字都合规（[is_media_alias_name]）；同一原名后出现的胜出；按原名 UTF-16 序排好，截到
/// [MEDIA_ALIASES_MAX_PAIRS] 对、[MEDIA_ALIASES_MAX_BYTES] 字节（放不下的第一对起都不要）。一对都不剩 = None。
fn media_aliases(v: &Value) -> Option<Vec<[String; 2]>> {
    let Value::Array(items) = v else {
        return None;
    };
    let mut by_orig: HashMap<&str, &str> = HashMap::new();
    for item in items {
        let Some([Value::String(orig), Value::String(stored)]) = item.as_array().map(Vec::as_slice)
        else {
            continue;
        };
        if is_media_alias_name(orig) && is_media_alias_name(stored) {
            by_orig.insert(orig, stored);
        }
    }
    let mut sorted: Vec<(&str, &str)> = by_orig.into_iter().collect();
    sorted.sort_by(|a, b| cmp_utf16(a.0, b.0));
    let mut out: Vec<[String; 2]> = Vec::new();
    let mut bytes = 0usize;
    for (orig, stored) in sorted {
        if out.len() >= MEDIA_ALIASES_MAX_PAIRS {
            break;
        }
        let size = orig.len() + stored.len();
        if bytes + size > MEDIA_ALIASES_MAX_BYTES {
            break;
        }
        bytes += size;
        out.push([orig.to_owned(), stored.to_owned()]);
    }
    if out.is_empty() { None } else { Some(out) }
}

/// 浏览预览最多显示几个副字段（浏览列表两行摘要、表格「字段 1 / 2」两列）。
pub(crate) const BROWSE_FIELDS_MAX: usize = 2;

/// 见 [note_type_view] 里 `bf` 的说明。
fn browse_fields(v: &Value, fields: &[FieldDef], sort: Option<&str>) -> Option<Vec<String>> {
    let picked: Vec<&str> = v.as_array()?.iter().filter_map(Value::as_str).collect();
    if picked.is_empty() {
        return Some(Vec::new());
    }
    let live: Vec<String> = fields
        .iter()
        .filter(|f| Some(f.id.as_str()) != sort && picked.contains(&f.id.as_str()))
        .take(BROWSE_FIELDS_MAX)
        .map(|f| f.id.clone())
        .collect();
    // 选过的字段一个都不剩（被删 / 后来被选成排序字段 / 同步来的别名对不上）：回到自动，而不是悄悄变成
    // 「不显示副字段」——那只有显式存空列表才算。
    if live.is_empty() { None } else { Some(live) }
}

/// 单词字段的候选名（已按 [normalize_field_role_name] 归一），见 [note_type_view] 里 `te` 的说明。
///
/// 名单的唯一登记源是 Dart 的字段角色表（`packages/fushi_anki/lib/src/fushi_field_role.dart` 的
/// `FieldRoleConsumer.reviewWordField`）；这里是内核要用的副本，两边由
/// `packages/fushi_anki/test/review_word_field_names_parity_test.dart` 对表，改名单两边一起改。
pub(crate) const WORD_FIELD_NAMES: &[&str] = &[
    "expression",
    "term",
    "word",
    "vocab",
    "vocabulary",
    "headword",
    "front",
    "target",
    "targetword",
    "单词",
    "單詞",
    "生词",
    "词语",
    "詞語",
    "単語",
    "見出し語",
    "词汇",
    "語彙",
    "正面",
    "表面",
    "단어",
];

/// 字段名归一（Dart `normalizeFieldRoleName`）：小写，去掉空白与常见分隔符（`Target Word` = `target_word`）。
fn normalize_field_role_name(name: &str) -> String {
    name.to_lowercase()
        .chars()
        .filter(|c| !c.is_whitespace() && !"_-.:/·・（）()[]【】「」".contains(*c))
        .collect()
}

/// 见 [note_type_view] 里 `te` 的说明。多个字段都像单词字段时取字段顺序最前的（Anki 笔记类型的单词字段
/// 几乎总在前面，且与「排序字段」默认取第一个字段同一取向）。
fn effective_term_field(explicit: Option<&str>, fields: &[FieldDef]) -> Option<String> {
    if let Some(id) = explicit {
        if fields.iter().any(|f| f.id == id) {
            return Some(id.to_owned());
        }
    }
    fields
        .iter()
        .find(|f| WORD_FIELD_NAMES.contains(&normalize_field_role_name(&f.name).as_str()))
        .map(|f| f.id.clone())
}

/// 见 [note_type_view] 里 `qe` 的说明。
fn effective_frequency_field(explicit: Option<&str>, fields: &[FieldDef]) -> Option<String> {
    if let Some(id) = explicit {
        if fields.iter().any(|f| f.id == id) {
            return Some(id.to_owned());
        }
    }
    // `FrequencyRank` 是 Fushi 卡片 2026-10-29 起的字段名（旧名 `FreqSort`），回导 Fushi 导出的包时认它。
    fields
        .iter()
        .find(|f| {
            matches!(
                f.name.trim().to_lowercase().as_str(),
                "freqsort" | "frequencyrank"
            )
        })
        .map(|f| f.id.clone())
}

// ---------------------------------------------------------------- 物化：牌组

/// 牌组的标量设置。参数组 / 步长 / RWKV 排队设置是值对象，原值交给 Dart 的值对象解析
/// （`SrsParamSet.fromValue` / `srsSanitizeSteps` / `SrsRwkvQueueSettings.fromValue`，别处也在用）；
/// 算法缺省值（`srsDefaultAlgorithm`）同样由 Dart 填。
///
/// 类型不符的值一律按没写过，所以没有失败这一说：值来自导入包 / 别的设备，会随日志同步、删了牌组也还在，
/// 一处坏值让这里报错就等于整棵牌组树（列表、出卡、写命令）永远打不开（BUG-6458）。
fn deck_view(ent: &Entity<'_, '_>, payload: &Value) -> Value {
    let limits = ent.value("limits");
    let steps = ent.value("steps");
    let alg = ent.value("algorithm");
    let baseline = ent.value("optimizeBaseline");
    let parent = ent.value("parent").as_str();
    let limit = |k: &str, d: i64| get(limits, k).as_i64().unwrap_or(d);
    let (alg_wire, alg_auto) = if alg.is_object() {
        (
            get(alg, "alg").as_str().map(str::to_owned),
            *get(alg, "auto") != Value::Bool(false),
        )
    } else {
        (None, true)
    };
    let baseline_at = get(baseline, "at").as_i64();
    let baseline_n = get(baseline, "n").as_i64();
    let position = match ent.value("position") {
        Value::Number(n) => n.as_f64().filter(|f| f.is_finite()),
        _ => None,
    };
    let (learn, relearn) = if steps.is_object() {
        (get(steps, "learn").clone(), get(steps, "relearn").clone())
    } else {
        (Value::Null, Value::Null)
    };
    let builtin = get(payload, "builtin").as_str();
    // 内置默认牌组没有「新建」那一刻（身份记录每台设备确定性生成、不写修改记录），没改过 RWKV 排队设置时
    // 按代码里的推荐值算——与内置笔记类型「没改过就跟代码默认」同一个做法。值 = Dart
    // `SrsRwkvQueueSettings.forNewDeck`（新建牌组写进去的那份），两边一致由 Dart 测试咬住。
    let rwkv_queue = match ent.value("rwkvQueue") {
        Value::Null if builtin == Some("default") => json!({ "minReviews": 40 }),
        v => v.clone(),
    };
    let mut view = json!({
        "nm": ent.value("name").as_str().unwrap_or("Default"),
        "pa": parent,
        "own": parent.is_none() || *ent.value("paramsMode") == Value::String("own".to_owned()),
        "np": limit("new", 20),
        "rp": limit("review", 200),
        // 每日上限的单位（store/study.rs `LimitUnit`：reviews / cards / minutes；没写过 = null = reviews）。
        // 单独一个寄存器而不放进 `limits`：旧版只认识 `limits` 的两项，改上限时整份重写会把单位冲掉。
        "lu": ent.value("limitUnit").as_str(),
        "ls": learn,
        "rs": relearn,
        "ret": ent.value("retention").as_f64().unwrap_or(0.8),
        "alg": alg_wire,
        "aa": alg_auto,
        "f6": ent.value("fsrs6Params"),
        "f7": ent.value("fsrs7Params"),
        "ao": *ent.value("autoOptimize") != Value::Bool(false),
        "mi": ent.value("maxInterval").as_i64().unwrap_or(36500),
        "co": *ent.value("collapsed") == Value::Bool(true),
        "po": position,
        "ap": *ent.value("autoplay") != Value::Bool(false),
        "no": ent.value("newOrder").as_str(),
        // 复习顺序 / 新卡与复习怎么排（store/study.rs `ReviewOrder` / `NewMix`；`nm` 已被名字占用）。
        "ro": ent.value("reviewOrder").as_str(),
        "mx": ent.value("newMix").as_str(),
        "rq": *ent.value("replayQuestion") != Value::Bool(false),
        // 没有音频就出朗读键的音频字段（Dart `SrsFieldKeys.deckTtsFill`）：原样透传，认哪些字段名由渲染方筛。
        "tf": ent.value("ttsFill"),
        "rw": rwkv_queue,
        "npl": ent.value("newPlan"),
        // 自定义学习「提升今日上限」（`{"day", "new", "review"}`；store/study.rs `today_extension`）。
        "ext": ent.value("extendLimits"),
        "ba": baseline_at,
        "bn": baseline_n,
        "da": ent.deleted_at(),
        "bk": builtin,
        "ca": get(payload, "createdAt").as_i64().unwrap_or(0),
    });
    // 旧客户端重写 limits / rwkvQueue 时保留独立设置。没配置的旧牌组不增键。
    let units = ["reviews", "cards", "minutes"];
    let primary = view["lu"]
        .as_str()
        .filter(|u| units.contains(u))
        .unwrap_or("reviews");
    if let Some(limits) = ent.value("additionalReviewLimits").as_object() {
        let extra: serde_json::Map<String, Value> = units
            .into_iter()
            .filter(|unit| *unit != primary)
            .filter_map(|unit| {
                let limit = limits.get(unit)?.as_i64().filter(|n| *n >= 0)?;
                Some((unit.to_owned(), Value::from(limit)))
            })
            .collect();
        if !extra.is_empty() {
            view["arl"] = Value::Object(extra);
        }
    }
    if let Some(unit) = ent
        .value("minimumReviewUnit")
        .as_str()
        .filter(|u| units.contains(u))
    {
        view["mlu"] = Value::from(unit);
    }
    view
}

// ---------------------------------------------------------------- 卡片血统

/// 一组卡（缓存刷新的一块：要的卡 + 预读到的全部前身）各自的寄存器、每张要的卡的血统与继承后的标志。
fn cards_group(
    edits: &[Edit<'_>],
    cards: &[(String, usize)],
    want: &[(String, Option<String>, String)],
) -> Result<Value, String> {
    let mut entities: Vec<Entity<'_, '_>> = Vec::with_capacity(cards.len());
    let mut by_id: HashMap<&str, usize> = HashMap::with_capacity(cards.len());
    let mut at = 0;
    for (k, (id, n)) in cards.iter().enumerate() {
        entities.push(Entity::build(&edits[at..at + n]));
        by_id.insert(id, k);
        at += n;
    }
    let mut wants = Vec::with_capacity(want.len());
    for (card, note_deck, fallback) in want {
        // 血统：自己在前，再按广度优先列出全部前身（防环，最多 256 张），各带层数（自己 0）。
        let mut lineage: Vec<&str> = Vec::new();
        let mut depths: Vec<usize> = Vec::new();
        let mut seen: Vec<&str> = vec![card];
        let mut queue: std::collections::VecDeque<(&str, usize)> =
            std::collections::VecDeque::from([(card.as_str(), 0)]);
        while let Some((id, depth)) = queue.pop_front() {
            if lineage.len() >= LINEAGE_MAX {
                break;
            }
            lineage.push(id);
            depths.push(depth);
            let Some(&k) = by_id.get(id) else { continue };
            let ent = &entities[k];
            let mut preds: Vec<&str> = ent
                .regs
                .iter()
                .filter_map(|r| {
                    r.key
                        .strip_prefix(HISTORY_FROM)
                        .filter(|_| *ent.value(&r.key) == Value::Bool(true))
                })
                .collect();
            preds.sort_by(|a, b| cmp_utf16(a, b));
            for p in preds {
                if !seen.contains(&p) {
                    seen.push(p);
                    queue.push_back((p, depth + 1));
                }
            }
        }
        // 标志按血统继承（[later]）：自己有记录的键用自己的，没有的取最近一层有记录的前身的；同一层几张前身
        // 都有时取生效写入最新的那张。
        // 键 → (层数, 实体下标, 生效写入下标)。
        let mut picked: HashMap<&str, (usize, usize, Option<usize>)> = HashMap::new();
        for (id, &depth) in lineage.iter().zip(&depths) {
            let Some(&k) = by_id.get(id) else { continue };
            let ent = &entities[k];
            for r in &ent.regs {
                if r.key.starts_with(HISTORY_FROM) {
                    continue;
                }
                let winner = r.live.first().copied();
                let take = match picked.get(r.key.as_str()) {
                    None => true,
                    Some(&(d, pk, pw)) => {
                        let order =
                            |e: usize, w: Option<usize>| w.map(|w| entities[e].edits[w].sort_key());
                        d == depth && later(order(k, winner), order(pk, pw))
                    }
                };
                if take {
                    picked.insert(&r.key, (depth, k, winner));
                }
            }
        }
        let inherited: HashMap<&str, &Value> = picked
            .into_iter()
            .map(|(key, (_, k, _))| (key, entities[k].value(key)))
            .collect();
        let flags = card_flags(&inherited, note_deck.as_deref(), fallback);
        wants.push(json!({"l": lineage, "f": flags}));
    }
    Ok(json!({
        "r": entities.iter().map(|e| entity_json(e, None)).collect::<Vec<_>>(),
        "w": wants,
    }))
}

/// 卡片标志按血统继承时，同一层两张前身都对一个键有生效写入：[a] 是不是比 [b] 新（排序键大，[SortKey]：HLC 物理
/// 时刻、计数、写入者、修改记录 ID）。没有生效写入的算最旧。
///
/// 同一层的前身不按卡 ID 排先后：卡 ID 在协议 3 是原值（带盐）、在新代是规范 ID，两种 ID 的先后约一半相反，按 ID
/// 取会让同一份历史在两边继承到不同前身的标志（BUG-5190，反馈 eZJEGqEt7K：迁移对拍卡行的 `new_position` / `flag`
/// 不同而整体回滚）。排序键只由写入本身决定，与 ID 的写法无关。三处同一规则：这里、新代恢复
/// （`store/gen4/cmd/writes_restore.rs` `card_inherited_at`）、协议 3 恢复的测试参照（`store/sync2/timeline.rs`）。
pub(crate) fn later(a: Option<SortKey<'_>>, b: Option<SortKey<'_>>) -> bool {
    match (a, b) {
        (Some(a), Some(b)) => a.cmp(&b) == std::cmp::Ordering::Greater,
        (Some(_), None) => true,
        (None, _) => false,
    }
}

/// [StoredEdit] 落库行的寄存器 [key] 的生效值与生效写入的排序键（[later] 比的那个）：(值, 物理时刻, 计数, HLC 写入者,
/// 修改记录 ID, server_time)。没有记录 = None。
pub(crate) fn register_winner(
    edits: &[StoredEdit<'_>],
    key: &str,
) -> Result<Option<(Value, WriteOrder)>, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let Some(r) = ent.reg(key) else {
        return Ok(None);
    };
    let order = r.live.first().map(|&i| WriteOrder::of(&parsed[i]));
    Ok(Some((ent.value(key).clone(), order.unwrap_or_default())))
}

/// 一条生效写入的排序键（[SortKey] 的自有形，跨调用比较用；[later]）。`Default` = 没有生效写入（最旧）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct WriteOrder {
    pub(crate) some: bool,
    pub(crate) physical: i64,
    pub(crate) counter: i64,
    pub(crate) writer: String,
    pub(crate) event_id: String,
    pub(crate) server_time: Option<i64>,
}

impl WriteOrder {
    fn of(e: &Edit<'_>) -> WriteOrder {
        WriteOrder {
            some: true,
            physical: e.physical,
            counter: e.counter,
            writer: e.hlc_writer.clone(),
            event_id: e.id.clone(),
            server_time: e.server_time,
        }
    }

    pub(crate) fn key(&self) -> Option<SortKey<'_>> {
        self.some.then(|| {
            SortKey::new(
                self.physical,
                self.counter,
                &self.writer,
                &self.event_id,
                self.server_time,
            )
        })
    }

    /// [self] 比 [other] 新（[later]）。
    pub(crate) fn later_than(&self, other: &WriteOrder) -> bool {
        later(self.key(), other.key())
    }
}

// ---------------------------------------------------------------- 落库前的支配裁剪

/// 已有的记录（前 [existing] 条）+ 依次到达的记录：每条到达的落不落库，以及它支配了哪些（已有的或
/// 先到的）、要从库里删掉（下标指向全部项，与到达顺序对齐）。与 Dart 旧 `_storeLocalBatch` / `SrsEventStore._applyEdit` 同语义：同 ID 已在（不论哪个
/// 字段键）或被同字段键上现存的记录支配 → 不落；落了就删掉同字段键上被它支配的。
fn land(edits: &[Edit<'_>], existing: usize) -> Value {
    let mut regs: HashMap<(&str, &str, &str), Vec<usize>> = HashMap::new();
    let mut ids: HashMap<&str, ()> = HashMap::new();
    for (i, e) in edits[..existing].iter().enumerate() {
        regs.entry((e.kind, &e.entity, &e.key)).or_default().push(i);
        ids.insert(&e.id, ());
    }
    let mut landed = Vec::with_capacity(edits.len() - existing);
    // 每条到达的记录删掉了谁（没落库的是空列表），与到达顺序对齐。
    let mut deleted: Vec<Vec<usize>> = Vec::with_capacity(edits.len() - existing);
    for (i, e) in edits.iter().enumerate().skip(existing) {
        let reg = regs.entry((e.kind, &e.entity, &e.key)).or_default();
        let ok = !ids.contains_key(e.id.as_str()) && !reg.iter().any(|&b| edits[b].dominates(e));
        landed.push(u8::from(ok));
        if !ok {
            deleted.push(Vec::new());
            continue;
        }
        let dominated: Vec<usize> = reg
            .iter()
            .copied()
            .filter(|&a| e.dominates(&edits[a]))
            .collect();
        reg.retain(|a| !dominated.contains(a));
        for &a in &dominated {
            ids.remove(edits[a].id.as_str());
        }
        deleted.push(dominated);
        reg.push(i);
        ids.insert(&e.id, ());
    }
    json!({"l": landed, "d": deleted})
}

// ---------------------------------------------------------------- 批量入口

#[derive(Deserialize)]
#[serde(tag = "t")]
enum Group {
    /// 只要寄存器。
    #[serde(rename = "edits")]
    Edits { n: usize },
    #[serde(rename = "note")]
    Note { n: usize, rec: Value },
    #[serde(rename = "notetype")]
    NoteType {
        n: usize,
        rec: Value,
        #[serde(default)]
        b: Value,
    },
    #[serde(rename = "deck")]
    Deck { n: usize, rec: Value },
    /// 落库裁剪：前 `e` 条是已有的，其余依次到达。
    #[serde(rename = "land")]
    Land { n: usize, e: usize },
    /// 两个原始 JSON 值是否相同（no-op 判定）：两项不是修改记录，是值本身。
    #[serde(rename = "same")]
    Same,
}

/// 批量物化。`header` 是组描述的 JSON 数组；第 i 项 = `text[offs[i]..offs[i+1]]`（修改记录的落库 JSON，
/// `same` 组是值本身），服务器时刻 `servers[i]`（[NONE_I64] = 未知）；各组按顺序依次消费项。
///
/// 输出是与组同序的 JSON 数组（UTF-8）。寄存器 = `[键, [生效顺序的项下标…], 冲突 0/1, [被覆盖的可见候选…]]`，
/// 下标相对该实体自己的项。
pub fn materialize(
    header: &[u8],
    text: &[u8],
    offs: &[u32],
    servers: &[i64],
) -> Result<Vec<u8>, String> {
    let n_items = servers.len();
    if offs.len() != n_items + 1 {
        return Err("bad register batch layout".to_owned());
    }
    let header =
        std::str::from_utf8(header).map_err(|_| "register header is not UTF-8".to_owned())?;
    let groups: Vec<Group> =
        serde_json::from_str(header).map_err(|e| format!("bad register header: {e}"))?;
    let text = std::str::from_utf8(text).map_err(|_| "register batch is not UTF-8".to_owned())?;
    let item = |i: usize| -> Result<&str, String> {
        let (a, b) = (offs[i] as usize, offs[i + 1] as usize);
        if a > b || b > text.len() || !text.is_char_boundary(a) || !text.is_char_boundary(b) {
            return Err("bad register batch offsets".to_owned());
        }
        Ok(&text[a..b])
    };
    let ns = uuid_bytes(SRS_NAMESPACE);
    let at = std::cell::Cell::new(0usize);
    let take = |n: usize| -> Result<Vec<Edit<'_>>, String> {
        let from = at.get();
        if from + n > n_items {
            return Err("register batch is shorter than its header".to_owned());
        }
        let mut out = Vec::with_capacity(n);
        for i in from..from + n {
            let s = servers[i];
            out.push(parse_edit(
                item(i)?,
                (s != NONE_I64).then_some(s),
                None,
                &ns,
            )?);
        }
        at.set(from + n);
        Ok(out)
    };
    let mut out: Vec<Value> = Vec::with_capacity(groups.len());
    for g in &groups {
        let v = match g {
            Group::Edits { n } => {
                let edits = take(*n)?;
                entity_json(&Entity::build(&edits), None)
            }
            Group::Note { n, rec } => note_entity(&take(*n)?, rec)?,
            Group::NoteType { n, rec, b } => {
                let edits = take(*n)?;
                let ent = Entity::build(&edits);
                let payload = rec;
                let view = note_type_view(&ent, &payload, b);
                entity_json(&ent, Some(view))
            }
            Group::Deck { n, rec } => {
                let edits = take(*n)?;
                let ent = Entity::build(&edits);
                let payload = rec;
                let view = deck_view(&ent, &payload);
                entity_json(&ent, Some(view))
            }
            Group::Land { n, e } => {
                if e > n {
                    return Err("bad land group".to_owned());
                }
                let edits = take(*n)?;
                land(&edits, *e)
            }
            Group::Same => {
                // `same` 组的两项是值本身，不走修改记录解析。
                let from = at.get();
                if from + 2 > n_items {
                    return Err("register batch is shorter than its header".to_owned());
                }
                let a: Value =
                    serde_json::from_str(item(from)?).map_err(|e| format!("bad value: {e}"))?;
                let b: Value =
                    serde_json::from_str(item(from + 1)?).map_err(|e| format!("bad value: {e}"))?;
                at.set(from + 2);
                Value::Bool(same_value(&a, &b))
            }
        };
        out.push(v);
    }
    if at.get() != n_items {
        return Err("register batch is longer than its header".to_owned());
    }
    serde_json::to_vec(&Value::Array(out)).map_err(|e| e.to_string())
}

fn entity_json(ent: &Entity<'_, '_>, view: Option<Value>) -> Value {
    let mut m = Map::new();
    m.insert("r".to_owned(), ent.registers_json());
    m.insert("d".to_owned(), json!(ent.deleted_at()));
    m.insert("x".to_owned(), json!(ent.concurrent_with_delete()));
    if let Some(v) = view {
        m.insert("v".to_owned(), v);
    }
    Value::Object(m)
}

// ---------------------------------------------------------------- crate 内部入口（同步 v2，sync2）

/// 一条落库修改记录（JSON 原文 + S(e)）。
/// (落库 JSON 或瘦存 `jslim`, 服务器时刻, 瘦存时同一行的列)。
pub(crate) type StoredEdit<'a> = (&'a str, Option<i64>, Option<&'a EditCols>);

#[cfg(test)]
thread_local! {
    /// 测试钩子：本线程上 [parse_stored] 解析过的修改行条数（成本守卫：一批里同一个实体逐键判「没变」时只解析一遍，
    /// `store/gen4/cmd/writes_retype_cost_tests.rs`）。
    pub(crate) static PARSED_LINES: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

fn parse_stored<'a>(edits: &[StoredEdit<'a>]) -> Result<Vec<Edit<'a>>, String> {
    #[cfg(test)]
    PARSED_LINES.with(|c| c.set(c.get() + edits.len() as u64));
    let ns = uuid_bytes(SRS_NAMESPACE);
    edits
        .iter()
        .map(|(j, s, c)| parse_edit(j, *s, *c, &ns))
        .collect()
}

/// 落库裁剪（[land]，与 `materialize` 的 `land` 组同一个判据）：前 [existing] 条是已有的，其余依次到达。
/// 返回每条到达的落不落、以及删掉了谁（下标指向全部项）。
pub(crate) fn land_stored(
    edits: &[StoredEdit<'_>],
    existing: usize,
) -> Result<(Vec<bool>, Vec<Vec<usize>>), String> {
    let parsed = parse_stored(edits)?;
    let v = land(&parsed, existing);
    let landed = v["l"]
        .as_array()
        .map(|a| a.iter().map(|x| x.as_u64() == Some(1)).collect())
        .unwrap_or_default();
    let deleted = v["d"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|d| {
                    d.as_array()
                        .map(|x| {
                            x.iter()
                                .filter_map(|i| i.as_u64().map(|i| i as usize))
                                .collect()
                        })
                        .unwrap_or_default()
                })
                .collect()
        })
        .unwrap_or_default();
    Ok((landed, deleted))
}

/// 牌组的物化视图（与 `materialize` 的 `deck` 组同一份，键见 [deck_view]）。
pub(crate) fn deck_view_of(payload: &Value, edits: &[StoredEdit<'_>]) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    Ok(deck_view(&ent, payload))
}

/// 笔记的物化视图（与 `materialize` 的 `note` 组同一份，键见 [note_view]）。
pub(crate) fn note_view_of(payload: &Value, edits: &[StoredEdit<'_>]) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let concurrent = ent.concurrent_with_delete();
    note_view(&ent, payload, &concurrent)
}

/// 一条笔记的寄存器与物化视图：`materialize` 的 `note` 组交出的那一项（[entity_json]，视图在 `v`）。
fn note_entity(edits: &[Edit<'_>], payload: &Value) -> Result<Value, String> {
    let ent = Entity::build(edits);
    let concurrent = ent.concurrent_with_delete();
    let view = note_view(&ent, payload, &concurrent)?;
    Ok(entity_json(&ent, Some(view)))
}

/// 内核读命令 `read note_views`（`store/gen4/cmd/reads.rs`）的物化：[edits] 是这条笔记的修改行**对象**与服务器时刻，
/// 按读命令交出的行序（寄存器里的下标指向它）。结果与把这些行写成文本、经 `materialize` 的 `note` 组物化逐字节相同
/// （[edit_of_object]），行不出内核再回来、不再解析第二遍（BUG-5572）。
pub(crate) fn note_entity_of_objects(
    payload: &Value,
    edits: Vec<(Map<String, Value>, Option<i64>)>,
) -> Result<Value, String> {
    let ns = uuid_bytes(SRS_NAMESPACE);
    let parsed = edits
        .into_iter()
        .map(|(m, st)| edit_of_object(m, st, &ns))
        .collect::<Result<Vec<_>, _>>()?;
    note_entity(&parsed, payload)
}

/// 一个牌组的寄存器与物化视图：`materialize` 的 `deck` 组交出的那一项（[entity_json]，视图在 `v`）。内核读命令
/// `read deck_tree`（`store/gen4/cmd/reads.rs`）就地物化用，宿主不再把修改行送回来走 `ffsrs_materialize`。
pub(crate) fn deck_entity_of(payload: &Value, edits: &[StoredEdit<'_>]) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let view = deck_view(&ent, payload);
    Ok(entity_json(&ent, Some(view)))
}

/// 一个笔记类型的寄存器与物化视图：`materialize` 的 `notetype` 组交出的那一项；[builtin] 同 [note_type_view_of]。
/// 内核读命令 `read note_type_views` 就地物化用。
pub(crate) fn note_type_entity_of(
    payload: &Value,
    edits: &[StoredEdit<'_>],
    builtin: &Value,
) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let view = note_type_view(&ent, payload, builtin);
    Ok(entity_json(&ent, Some(view)))
}

/// 笔记类型的物化视图（与 `materialize` 的 `notetype` 组同一份，键见 [note_type_view]）；[builtin] 是内置
/// 类型的代码默认值（不是内置类型 = null）。
pub(crate) fn note_type_view_of(
    payload: &Value,
    edits: &[StoredEdit<'_>],
    builtin: &Value,
) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    Ok(note_type_view(&ent, payload, builtin))
}

/// 这个笔记类型在缓存推导口径 13 及以前是不是算不出视图（有类型不符的值就整个报错、当作不在）：就地升级
/// `store/gen4/cache.rs` `InPlaceStep::MistypedValues` 据此只重算受影响的类型。
pub(crate) fn note_type_had_mistyped_values(
    payload: &Value,
    edits: &[StoredEdit<'_>],
) -> Result<bool, String> {
    let text = |v: &Value| v.is_null() || v.is_string();
    let int = |v: &Value| v.is_null() || v.is_i64();
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let fine = int(get(payload, "ankiNum"))
        && ["ntKind", "builtin"].iter().all(|k| text(get(payload, k)))
        && ent.regs.iter().all(|r| {
            let v = ent.value(&r.key);
            match r.key.as_str() {
                "name" | "css" | "termField" | "freqField" | "sortField" => text(v),
                "browseFields" => v.is_null() || v.is_array(),
                k if k.starts_with("fieldDef/") || k.starts_with("tmplDef/") => {
                    ["name", "front", "back"].iter().all(|k| text(get(v, k)))
                        && ["ord", "ankiNum"].iter().all(|k| int(get(v, k)))
                }
                _ => true,
            }
        });
    Ok(!fine)
}

/// 卡片 ID（Dart `SrsIds.card`）：UUIDv5(笔记 ID, `<模板 ID>/<cloze 序号>`)。笔记 ID 不是 UUID = 错误
/// （Dart `_uuidBytes` 抛 FormatException）。
pub(crate) fn card_id(note_id: &str, template_id: &str, cloze_ord: i64) -> Result<String, String> {
    let hex: Vec<u8> = note_id.bytes().filter(|b| *b != b'-').collect();
    if hex.len() != 32 || !hex.iter().all(u8::is_ascii_hexdigit) {
        return Err(format!("not a uuid: {note_id}"));
    }
    Ok(uuid_v5(
        &uuid_bytes(note_id),
        &format!("{template_id}/{cloze_ord}"),
    ))
}

/// 一个寄存器的裁决（[resolve]，与读路径同一个函数）：[edits] 是同一个字段键上的全部写入；返回没被支配的那些
/// （下标，按排序键从大到小，第一条是胜者）与是否冲突。协议 4 的派生索引（store/gen4/derive.rs）从操作体拼出
/// 这里要的行再来判，判据只有这一份。
pub(crate) fn judge_register(edits: &[StoredEdit<'_>]) -> Result<(Vec<usize>, bool), String> {
    let parsed = parse_stored(edits)?;
    let idx: Vec<usize> = (0..parsed.len()).collect();
    let r = resolve("", &parsed, &idx);
    Ok((r.live, r.conflicted))
}

/// 同一个字段键上的全部写入里有没有要进「同步冲突记录」的被覆盖候选（[Register::visible_losers]，Dart
/// `SrsRegister.visibleLosers` 不空）。
pub(crate) fn has_visible_losers(edits: &[StoredEdit<'_>]) -> Result<bool, String> {
    let parsed = parse_stored(edits)?;
    let idx: Vec<usize> = (0..parsed.len()).collect();
    Ok(!resolve("", &parsed, &idx).visible_losers.is_empty())
}

/// 某实体某字段键的生效值（多值寄存器按读路径的规则取胜者；没有记录 = null）。
pub(crate) fn register_value(edits: &[StoredEdit<'_>], key: &str) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    Ok(ent.value(key).clone())
}

/// [keys] 里每个字段键有没有修改记录（有任何一条就算，值是 null / 空串也算；Dart `SrsEntityEdits[key] != null`）。
/// 一次解析，逐键回答。
pub(crate) fn has_registers(
    edits: &[StoredEdit<'_>],
    keys: &[String],
) -> Result<Vec<bool>, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    Ok(keys.iter().map(|k| ent.reg(k).is_some()).collect())
}

/// 往某实体的字段键 [key] 写 [value] 是不是什么都不改（Dart 旧 `srsEditIsNoop`）：这个键有生效记录、不在待裁决里，且
/// 生效值与它「相同」（[same_value]）。没有记录、或这个键上有待裁决的一律要写——新写的记录见过全部候选，写下它就是
/// 裁决：寄存器有冲突；或者是删除键、而有与删除并发的修改（[Entity::pending_decision] 的删除那一半，BUG-5881：
/// 「以删除为准」再写一次同值的删除也要落库，否则并发修改照旧挂在待裁决里）。
pub(crate) fn write_is_noop(
    edits: &[StoredEdit<'_>],
    key: &str,
    value: &Value,
) -> Result<bool, String> {
    Ok(EntityJudge::of(edits)?.write_is_noop(key, value))
}

/// 一个实体的修改行解析一次、合并一次，之后逐键回答 [write_is_noop]：一批里同一个实体写好几个键（换笔记类型一条笔记
/// 二十几个字段、批量改字段、合并笔记）时，不再每问一个键就把整个实体的修改行（字段正文可能几十 KB）重新解析、
/// 重新合并一遍——那是每个实体 O(写的键数 × 修改行数) 的解析量。
///
/// 判据只有这一份（[write_is_noop]、`store/gen4/cmd/writes_intent.rs`、`drop_noops` 都走这里）：删除键上「已删除且有与删除
/// 并发的修改」（BUG-5881）是整个实体的性质，构造时随寄存器一起算好，逐键判定不再重建 [Entity]。
pub(crate) struct EntityJudge<'a> {
    edits: Vec<Edit<'a>>,
    regs: Vec<Register>,
    /// 已删除、且有与删除并发的内容修改（[Entity::pending_decision] 的删除那一半）：这时再写一次同值的删除也要落库。
    delete_pending: bool,
}

impl<'a> EntityJudge<'a> {
    pub(crate) fn of(edits: &[StoredEdit<'a>]) -> Result<Self, String> {
        let edits = parse_stored(edits)?;
        let (regs, delete_pending) = {
            let ent = Entity::build(&edits);
            let delete_pending =
                ent.deleted_at().is_some() && !ent.concurrent_with_delete().is_empty();
            (ent.regs, delete_pending)
        };
        Ok(EntityJudge {
            edits,
            regs,
            delete_pending,
        })
    }

    /// 往字段键 [key] 写 [value] 是不是什么都不改（[write_is_noop] 的判据）。
    pub(crate) fn write_is_noop(&self, key: &str, value: &Value) -> bool {
        if key == KEY_DELETED && self.delete_pending {
            return false;
        }
        match self.regs.iter().find(|r| r.key == key) {
            Some(r) if !r.conflicted => r
                .live
                .first()
                .is_some_and(|&i| same_value(&self.edits[i].value, value)),
            _ => false,
        }
    }
}

/// 撤销校验里「我们写的那条」：dot（写入者, 序号）与它落库的值。
pub(crate) struct UndoTarget<'v> {
    pub writer: &'v str,
    pub seq: i64,
    pub value: &'v Value,
}

/// 撤销校验里「这个键唯一没被支配的那条」（[undo_verdict] 交给调用方的「见没见过」判据）：dot 与它落库的上下文。
pub(crate) struct UndoLive<'e> {
    pub writer: &'e str,
    pub seq: i64,
    #[cfg(test)]
    ctx: &'e Ctx,
}

impl UndoLive<'_> {
    /// 这条记录落库的因果上下文含不含 dot `(w, q)`。只有上下文是写入者维护的完整 DVV 时（协议 3 的修改记录）它才
    /// 回答「见没见过」；新代原生写入的投影行只记了别的要输出的行（`store/gen4/derive.rs` `edit_lines_as`），不能拿来问。
    #[cfg(test)]
    pub(crate) fn ctx_contains(&self, w: &str, q: i64) -> bool {
        self.ctx.contains(w, q)
    }
}

/// 撤销校验（store/sync2/undo_check.rs、store/gen4/cmd/center.rs）：某字段键自 [ours] 那次写入以来有没有被别人动过。
///
/// 可以撤 ⇔ 这个键只剩一条没被支配的记录（没有并发候选），且它
/// - 就是 [ours]；或
/// - 值与 [ours] 相同，且因果上见过 [ours]（[sees]）——之后的改动又全部改回了 [ours] 写下的值（典型：先撤了更晚的
///   那一步，撤销写下的记录把值还原成 [ours] 的值），现值仍是这次操作的结果。
///
/// 「见没见过」是因果事实，由调用方按它的真相层回答（[sees]，值相同才问）：协议 3 的修改记录上下文是完整 DVV，按行
/// 上下文判（[UndoLive::ctx_contains]）；新代按操作的依赖与旧闭包判（`Index::write_sees`）。
///
/// [ours] 为 None（这一版之前记下的撤销载荷没有 dot）时只能按值：唯一的记录值与 [after] 相同。
/// 返回 (能不能撤, 现值)。
pub(crate) fn undo_verdict(
    edits: &[StoredEdit<'_>],
    key: &str,
    ours: Option<&UndoTarget<'_>>,
    after: Option<&Value>,
    sees: &mut dyn FnMut(&UndoLive<'_>, &UndoTarget<'_>) -> Result<bool, String>,
) -> Result<(bool, Value), String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let current = ent.value(key).clone();
    let live: &[usize] = ent.reg(key).map_or(&[], |r| r.live.as_slice());
    let [only] = live else {
        return Ok((false, current));
    };
    let x = &parsed[*only];
    let ok = match ours {
        Some(o) => {
            (x.writer == o.writer && x.seq == o.seq)
                || (same_value(&x.value, o.value)
                    && sees(
                        &UndoLive {
                            writer: &x.writer,
                            seq: x.seq,
                            #[cfg(test)]
                            ctx: &x.ctx,
                        },
                        o,
                    )?)
        }
        None => after.is_some_and(|a| same_value(&x.value, a)),
    };
    Ok((ok, current))
}

/// 测试用：一个实体全部寄存器的裁决（按记录 ID 而不是下标）——每个键的未被支配者（排序后，首个是胜者）、是否冲突、
/// 可见败者，以及与删除并发的内容修改。两份只差 ctx 的记录集比这个就知道支配 / 胜负有没有变。
#[cfg(test)]
pub(crate) fn registers_report(edits: &[StoredEdit<'_>]) -> Result<Value, String> {
    let parsed = parse_stored(edits)?;
    let ent = Entity::build(&parsed);
    let ids = |xs: &[usize]| -> Vec<&str> { xs.iter().map(|&i| parsed[i].id.as_str()).collect() };
    let regs: Vec<Value> = ent
        .regs
        .iter()
        .map(|r| json!([r.key, ids(&r.live), r.conflicted, ids(&r.visible_losers)]))
        .collect();
    Ok(json!({"regs": regs, "concurrentWithDelete": ids(&ent.concurrent_with_delete())}))
}

/// 浏览与统计要的一条笔记的内容（`store/browse.rs` `Source::contents`）：只看各寄存器的生效写入，不带修改行。
#[derive(Debug, Default, PartialEq)]
pub(crate) struct NoteContent {
    /// 各字段的生效原文：(字段 id, 原文)。非字符串记成空串（与 Dart 浏览按需读同值），null 的不在内。
    pub(crate) values: Vec<(String, String)>,
    /// 各寄存器生效写入 HLC 物理时刻的最大值（Dart `srsEditsModifiedAt` 去掉创建时刻那一项；没有 = None）。只读了
    /// 部分键时只对这些键成立（调用方只在读全部键时用它）。
    pub(crate) modified: Option<i64>,
    /// 出处寄存器（`source`，`SrsSourceRef.toJson()`；没有 = null，与笔记物化 `note_view` 的 `s` 同值）。
    pub(crate) source: Value,
}

impl NoteContent {
    /// 一个寄存器的生效写入：规范键、物理时刻、值（[NoteContent::wants_value] 的键才用得到）。
    pub(crate) fn add(&mut self, key: &str, physical: i64, value: &Value) {
        self.modified = Some(self.modified.map_or(physical, |m| m.max(physical)));
        if key == "source" {
            self.source = value.clone();
        } else if let Some(id) = key.strip_prefix("f/").filter(|_| !value.is_null()) {
            let v = value.as_str().unwrap_or("");
            self.values.push((id.to_owned(), v.to_owned()));
        }
    }

    pub(crate) fn wants_value(key: &str) -> bool {
        key == "source" || key.starts_with("f/")
    }

    /// 从落库的修改行算（寄存器内核判生效写入）：协议 3 的读法，也是新代直接读索引那条路的对拍基准。
    #[cfg(test)]
    pub(crate) fn of_edits(edits: &[StoredEdit<'_>]) -> Result<NoteContent, String> {
        let parsed = parse_stored(edits)?;
        let ent = Entity::build(&parsed);
        let mut out = NoteContent::default();
        for r in &ent.regs {
            if let Some(&i) = r.live.first() {
                out.add(&r.key, parsed[i].physical, &parsed[i].value);
            }
        }
        Ok(out)
    }
}

/// 一组卡的血统与标志（store/caches.rs 的血统查询、缓存刷新用）：[cards] 是 (卡 ID, 它的修改记录)，
/// [want] 是 (卡 ID, 笔记首选牌组, 默认牌组)。返回每个 want 的 (血统, 标志 JSON)。
pub(crate) fn card_lineage_flags(
    cards: &[(String, Vec<StoredEdit<'_>>)],
    want: &[(String, Option<String>, String)],
) -> Result<Vec<(Vec<String>, Value)>, String> {
    let mut all: Vec<StoredEdit<'_>> = Vec::new();
    let mut counts: Vec<(String, usize)> = Vec::with_capacity(cards.len());
    for (id, es) in cards {
        all.extend_from_slice(es);
        counts.push((id.clone(), es.len()));
    }
    let parsed = parse_stored(&all)?;
    let v = cards_group(&parsed, &counts, want)?;
    let mut out = Vec::with_capacity(want.len());
    for w in v["w"].as_array().cloned().unwrap_or_default() {
        let lineage = w["l"]
            .as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|x| x.as_str().map(str::to_owned))
                    .collect()
            })
            .unwrap_or_default();
        out.push((lineage, w["f"].clone()));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 一条笔记修改记录（向量的线格式）：写入者 [w] 的第 [s] 条，见过 [vv]。
    fn note_edit(n: u8, w: &str, s: i64, vv: Value, key: &str, v: Value) -> String {
        json!({
            "ctx": {"vv": vv}, "e": "N", "f": key, "hlc": format!("{}:0:{w}", 100 + n as i64),
            "k": "note", "p": "p",
            "s": s, "ts": "wall", "v": v, "w": w,
        })
        .to_string()
    }

    /// BUG-6458：每个牌组设置都写成错的类型，视图与「一项都没写过」逐字节相同（以前整棵牌组树报错）；类型对的照旧读出。
    #[test]
    fn deck_settings_of_the_wrong_type_read_as_never_written() {
        let view = |values: &[(&str, Value)]| {
            let texts: Vec<String> = values
                .iter()
                .enumerate()
                .map(|(i, (key, v))| {
                    let mut e: Value = serde_json::from_str(&note_edit(
                        i as u8,
                        "a",
                        i as i64 + 1,
                        json!({}),
                        key,
                        v.clone(),
                    ))
                    .unwrap();
                    e["k"] = json!("deck");
                    e.to_string()
                })
                .collect();
            let stored: Vec<StoredEdit<'_>> =
                texts.iter().map(|j| (j.as_str(), None, None)).collect();
            deck_view_of(&json!({"createdAt": 5}), &stored)
                .unwrap()
                .to_string()
        };
        let clean = view(&[]);
        for (key, bad) in [
            ("name", json!(1)),
            ("parent", json!(["x"])),
            ("limits", json!({"new": "20", "review": 1.5})),
            ("limits", json!("20")),
            ("algorithm", json!({"alg": 7})),
            ("optimizeBaseline", json!({"at": "x", "n": []})),
            ("retention", json!("0.9")),
            ("maxInterval", json!("100")),
            ("newOrder", json!(1)),
            ("reviewOrder", json!({})),
            ("newMix", json!(false)),
        ] {
            assert_eq!(view(&[(key, bad.clone())]), clean, "{key} = {bad}");
        }
        // 一项坏的不影响同一个值对象 / 同一个牌组里好的。
        let v: Value = serde_json::from_str(&view(&[
            ("limits", json!({"new": "x", "review": 50})),
            ("retention", json!(0.9)),
        ]))
        .unwrap();
        assert_eq!(
            (&v["np"], &v["rp"], &v["ret"]),
            (&json!(20), &json!(50), &json!(0.9))
        );
    }

    /// 笔记类型的值类型不符 = 没写过（BUG-6473）：以前一处坏值让 `read note_type_views` 整批失败、这个类型的卡全部隐藏。
    #[test]
    fn note_type_values_of_the_wrong_type_read_as_never_written() {
        let builtin = json!({
            "name": "Lapis", "css": "c", "termFieldId": "x", "freqFieldId": "x",
            "fields": [{"id": "x", "name": "Expression", "ord": 0}],
            "templates": [{"id": "t", "name": "Card", "ord": 0, "front": "{{Expression}}", "back": "b"}],
        });
        let texts = |values: &[(&str, Value)]| -> Vec<String> {
            values
                .iter()
                .enumerate()
                .map(|(i, (key, v))| {
                    note_edit(i as u8, "a", i as i64 + 1, json!({}), key, v.clone())
                })
                .collect()
        };
        let stored = |texts: &[String]| -> Vec<(String, bool)> {
            let es: Vec<StoredEdit<'_>> = texts.iter().map(|j| (j.as_str(), None, None)).collect();
            let payload = json!({"ntKind": "standard"});
            [&builtin, &Value::Null]
                .iter()
                .map(|b| {
                    let v = note_type_view_of(&payload, &es, b).unwrap();
                    let old = note_type_had_mistyped_values(&payload, &es).unwrap();
                    (v.to_string(), old)
                })
                .collect()
        };
        let clean = stored(&[]);
        assert!(clean.iter().all(|(_, mistyped)| !mistyped));
        for (key, bad) in [
            ("name", json!(1)),
            ("css", json!(["x"])),
            ("termField", json!(1)),
            ("freqField", json!({})),
            ("sortField", json!(true)),
            ("browseFields", json!("x")),
        ] {
            let got = stored(&texts(&[(key, bad.clone())]));
            for ((v, mistyped), (want, _)) in got.iter().zip(&clean) {
                assert_eq!(v, want, "{key} = {bad}");
                assert!(mistyped, "{key} = {bad}");
            }
        }
        // 字段 / 模板定义是整份快照：坏的那一项按快照里没写，其余照旧。
        for key in ["fieldDef/x", "tmplDef/t"] {
            let good = json!({"name": "N", "front": "f", "back": "b", "ord": 2, "ankiNum": 3});
            for (k, bad) in [
                ("name", json!(1)),
                ("front", json!(1)),
                ("back", json!([])),
                ("ord", json!("2")),
                ("ankiNum", json!(1.5)),
            ] {
                let (mut without, mut with) = (good.clone(), good.clone());
                without.as_object_mut().unwrap().remove(k);
                with[k] = bad.clone();
                let got = stored(&texts(&[(key, with)]));
                let want = stored(&texts(&[(key, without)]));
                assert_eq!(got[0].0, want[0].0, "{key}.{k} = {bad}");
                assert!(got[0].1 && !want[0].1, "{key}.{k} = {bad}");
            }
        }
        // 身份记录里的也一样。
        let bad = json!({"ntKind": 1, "ankiNum": "7", "builtin": []});
        assert_eq!(
            note_type_view_of(&bad, &[], &builtin).unwrap(),
            note_type_view_of(&json!({}), &[], &builtin).unwrap()
        );
        assert!(note_type_had_mistyped_values(&bad, &[]).unwrap());
    }

    /// 笔记与卡片标志同一条规则（BUG-6473）。卡片标志是一趟缓存刷新整批算的：以前别的设备同步来一条类型不对的
    /// 旗标，整次收尾失败、这个库再也写不进去。笔记缺 `guid` / `noteTypeId` 仍是不成形。
    #[test]
    fn note_and_card_values_of_the_wrong_type_read_as_never_written() {
        let payload = json!({"noteTypeId": "NT", "guid": "g", "createdAt": 5});
        let view = |payload: &Value, values: &[(&str, Value)]| {
            let texts: Vec<String> = values
                .iter()
                .enumerate()
                .map(|(i, (k, v))| note_edit(i as u8, "a", i as i64 + 1, json!({}), k, v.clone()))
                .collect();
            let es: Vec<StoredEdit<'_>> = texts.iter().map(|j| (j.as_str(), None, None)).collect();
            note_view_of(payload, &es)
        };
        let clean = view(&payload, &[]).unwrap();
        for (key, bad) in [("noteType", json!(1)), ("deck", json!({"id": "D"}))] {
            assert_eq!(view(&payload, &[(key, bad)]).unwrap(), clean, "{key}");
        }
        assert!(view(&json!({"guid": "g"}), &[]).is_err());
        assert!(view(&json!({"noteTypeId": "NT", "guid": 1}), &[]).is_err());

        let none = card_flags(&HashMap::new(), Some("ND"), "DEF");
        for (key, bad) in [
            ("deck", json!(1)),
            ("buried", json!("2")),
            ("flag", json!("red")),
            ("flag", json!(1.5)),
            ("newPos", json!("3")),
            ("suspended", json!("true")),
        ] {
            assert_eq!(
                card_flags(&HashMap::from([(key, &bad)]), Some("ND"), "DEF"),
                none,
                "{key} = {bad}"
            );
        }
    }

    fn pending_and_noop(texts: &[String], key: &str, v: &Value) -> (bool, Option<i64>, bool) {
        let stored: Vec<StoredEdit<'_>> = texts.iter().map(|j| (j.as_str(), None, None)).collect();
        let parsed = parse_stored(&stored).unwrap();
        let ent = Entity::build(&parsed);
        let pending = ent.pending_decision(&ent.concurrent_with_delete());
        let noop = write_is_noop(&stored, key, v).unwrap();
        // 批量路径（drop_noops / writes_intent / 换笔记类型）同一实体逐键复用一个 [EntityJudge]：先问别的键、再问这个键，
        // 判据必须与单键 [write_is_noop] 一致（BUG-5881 的删除规则不能在批量路径上丢掉）。
        let judge = EntityJudge::of(&stored).unwrap();
        let _ = judge.write_is_noop("f/x", &json!("A"));
        assert_eq!(
            judge.write_is_noop(key, v),
            noop,
            "EntityJudge 与 write_is_noop 同一判据"
        );
        (pending, ent.deleted_at(), noop)
    }

    /// BUG-5881：已删除的实体只看与删除并发的修改——看过两边字段冲突的删除之后不待裁决（字段冲突留着，恢复后照旧算）；
    /// 与删除并发的修改仍待裁决，这时再写一次同值的删除也要落库（写下就是裁决），不当空写。
    #[test]
    fn a_deleted_entity_is_pending_only_on_edits_concurrent_with_the_delete() {
        let a1 = note_edit(1, "a", 1, json!({}), "f/x", json!("A"));
        let b1 = note_edit(2, "b", 1, json!({}), "f/x", json!("B"));
        let (pending, deleted, _) = pending_and_noop(&[a1.clone(), b1.clone()], "f/x", &json!("A"));
        assert_eq!((pending, deleted), (true, None), "字段冲突待裁决");
        let del = note_edit(3, "a", 2, json!({"a": 1, "b": 1}), "deleted", json!(900));
        let all = [a1.clone(), b1.clone(), del.clone()];
        let (pending, deleted, noop) = pending_and_noop(&all, "deleted", &json!(900));
        assert_eq!(
            (pending, deleted, noop),
            (false, Some(900), true),
            "看过两边的删除"
        );
        let restore = note_edit(4, "a", 3, json!({"a": 2, "b": 1}), "deleted", Value::Null);
        let (pending, deleted, _) =
            pending_and_noop(&[a1.clone(), b1.clone(), del, restore], "f/x", &json!("A"));
        assert_eq!((pending, deleted), (true, None), "恢复后字段冲突照旧");
        // 与删除并发的修改：待裁决；同值的删除不是空写。
        let blind = note_edit(5, "c", 1, json!({}), "deleted", json!(950));
        let (pending, deleted, noop) = pending_and_noop(&[a1, blind], "deleted", &json!(950));
        assert_eq!((pending, deleted, noop), (true, Some(950), false));
    }

    /// 卡片修改记录 [json]：标志的值类型不符就换成 null（没写过），否则原样。
    fn unset_mistyped(json: &str) -> String {
        let mut e: Value = serde_json::from_str(json).unwrap();
        let fine = match e["f"].as_str() {
            Some("deck") => e["v"].is_string(),
            Some("flag" | "buried") => e["v"].is_i64(),
            _ => true,
        };
        if !fine {
            e["v"] = Value::Null;
        }
        e.to_string()
    }

    /// 卡片血统与继承后的标志（[card_lineage_flags] / [cards_group]）：tests/fixtures/card_lineage_vectors.json 是
    /// packages/fushi_srs/test/registers/fixtures/register_vectors.json.gz 里的 300 个 `card` 用例（由**删除前的
    /// Dart 实现**生成：成环、缺失前身、historyFrom 值不为 true、坏类型），以前经 Dart `srsCardLineages`（`cards`
    /// 批量组）对拍；那层 Dart 包装生产不再用、已删（L-5），这里直接测内核：血统、标志、每张输入卡的寄存器。
    #[test]
    fn card_lineage_vectors_match_the_old_dart_implementation() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/card_lineage_vectors.json"
        );
        let vectors: Vec<Value> =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        assert_eq!(vectors.len(), 300);
        let mut multi = 0;
        let mut mistyped = 0;
        let mut retie = 0;
        for v in &vectors {
            let server = v["server"].as_object().cloned().unwrap_or_default();
            let mut texts: Vec<(String, Vec<String>)> = Vec::new();
            for (id, items) in v["cards"].as_object().unwrap() {
                texts.push((
                    id.clone(),
                    items
                        .as_array()
                        .unwrap()
                        .iter()
                        .map(|j| j.as_str().unwrap().to_owned())
                        .collect(),
                ));
            }
            let id_of = |j: &str| -> Option<String> {
                serde_json::from_str::<Value>(j)
                    .ok()
                    .and_then(|x| x.get("id").and_then(Value::as_str).map(str::to_owned))
            };
            let cards: Vec<(String, Vec<StoredEdit<'_>>)> = texts
                .iter()
                .map(|(id, items)| {
                    let edits = items
                        .iter()
                        .map(|j| {
                            (
                                j.as_str(),
                                id_of(j)
                                    .and_then(|e| server.get(&e))
                                    .and_then(Value::as_i64),
                                None,
                            )
                        })
                        .collect();
                    (id.clone(), edits)
                })
                .collect();
            let want = vec![(
                v["card"].as_str().unwrap().to_owned(),
                v["noteDeckId"].as_str().map(str::to_owned),
                v["fallbackDeckId"].as_str().unwrap().to_owned(),
            )];
            let e = &v["expect"];
            let mut all: Vec<StoredEdit<'_>> = Vec::new();
            let mut counts: Vec<(String, usize)> = Vec::new();
            for (id, es) in &cards {
                all.extend_from_slice(es);
                counts.push((id.clone(), es.len()));
            }
            let got = parse_stored(&all).and_then(|parsed| cards_group(&parsed, &counts, &want));
            // 旧实现在这里抛类型错误的（BUG-6473）：现在类型不符的值 = 没写过，与把它换成 null 的同一份输入结果相同。
            if e.get("error").is_some() {
                let unset: Vec<String> = all.iter().map(|(j, ..)| unset_mistyped(j)).collect();
                let edits: Vec<StoredEdit<'_>> = unset
                    .iter()
                    .zip(&all)
                    .map(|(j, (_, s, _))| (j.as_str(), *s, None))
                    .collect();
                let want = parse_stored(&edits)
                    .and_then(|parsed| cards_group(&parsed, &counts, &want))
                    .unwrap();
                assert_eq!(got.unwrap()["w"], want["w"], "{v}");
                mistyped += 1;
                continue;
            }
            let got = got.unwrap_or_else(|err| panic!("{err}: {v}"));
            // 与旧 Dart 测试同一份序列化：标志用 Dart 字段名，寄存器里的项下标换回修改记录 id。
            let f = &got["w"][0]["f"];
            let flags = json!({
                "deckId": f["dk"],
                "suspended": f["su"] == Value::Bool(true),
                "buriedUntilDay": f["bu"],
                "flag": f["fl"],
                "newPosition": f["np"],
            });
            assert_eq!(got["w"][0]["l"], e["lineage"], "{v}");
            // 同一层几张前身都对一个键有生效写入时，旧 Dart 取卡 ID 序在前的那张，现在取生效写入最新的（[later]，
            // BUG-5190）：标志按新规则另算（[latest_inherited]，只用寄存器的公开读法），这类用例数目钉住；其余用例
            // 两条规则给出同一个值，照旧 Dart 的期望逐字比。
            let (oracle, retied) = latest_inherited(&cards, &want[0].0);
            let f = card_flags(
                &oracle.iter().map(|(k, v)| (k.as_str(), v)).collect(),
                want[0].1.as_deref(),
                &want[0].2,
            );
            let by_latest = json!({
                "deckId": f["dk"],
                "suspended": f["su"] == Value::Bool(true),
                "buriedUntilDay": f["bu"],
                "flag": f["fl"],
                "newPosition": f["np"],
            });
            assert_eq!(flags, by_latest, "{v}");
            if retied {
                retie += 1;
            } else {
                assert_eq!(flags, e["flags"], "{v}");
            }
            let mut regs = Map::new();
            for (k, (id, items)) in texts.iter().enumerate() {
                let ids: Vec<Option<String>> = items.iter().map(|j| id_of(j)).collect();
                let by = |xs: &Value| -> Value {
                    Value::Array(
                        xs.as_array()
                            .unwrap()
                            .iter()
                            .map(|i| json!(ids[i.as_u64().unwrap() as usize]))
                            .collect(),
                    )
                };
                let list: Vec<Value> = got["r"][k]["r"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|r| json!([r[0], by(&r[1]), r[2] == json!(1), by(&r[3])]))
                    .collect();
                regs.insert(id.clone(), Value::Array(list));
            }
            assert_eq!(Value::Object(regs), e["regs"], "{v}");
            if e["lineage"].as_array().unwrap().len() > 1 {
                multi += 1;
            }
        }
        assert!(multi > 60);
        assert_eq!(retie, RETIED_VECTORS);
        // BUG-6473 语义偏离的向量条数（旧实现抛类型错误的，全部在内）。
        assert_eq!(mistyped, 16);
    }

    /// 旧 Dart 用例里「同一层几张前身都对同一个键有生效写入、最新的那张不是卡 ID 序在前的那张」的个数。
    const RETIED_VECTORS: usize = 1;

    /// [cards_group] 的标志继承的独立写法（测试参照）：血统按广度优先（前身按 UTF-16 序入队，防环，最多 256 张），每个
    /// 非 `historyFrom/` 键取离 [card] 最近、有记录的一层；同一层几张都有时取生效写入最新的（[register_winner]）。
    /// 第二项：有没有哪个键因为「取最新」而不是「取 ID 序在前」换了前身。
    fn latest_inherited(
        cards: &[(String, Vec<StoredEdit<'_>>)],
        card: &str,
    ) -> (HashMap<String, Value>, bool) {
        let edits_of = |id: &str| -> Option<&Vec<StoredEdit<'_>>> {
            cards.iter().find(|(c, _)| c == id).map(|(_, e)| e)
        };
        let keys_of = |es: &[StoredEdit<'_>]| -> Vec<String> {
            let mut ks: Vec<String> = es
                .iter()
                .filter_map(|(j, _, _)| {
                    serde_json::from_str::<Value>(j)
                        .ok()
                        .and_then(|x| x["f"].as_str().map(str::to_owned))
                })
                .collect();
            ks.sort();
            ks.dedup();
            ks
        };
        let mut layers: Vec<(String, usize)> = Vec::new();
        let mut seen: Vec<String> = vec![card.to_owned()];
        let mut queue = std::collections::VecDeque::from([(card.to_owned(), 0usize)]);
        while let Some((id, depth)) = queue.pop_front() {
            if layers.len() >= 256 {
                break;
            }
            layers.push((id.clone(), depth));
            let Some(es) = edits_of(&id) else { continue };
            let mut preds: Vec<String> = keys_of(es)
                .into_iter()
                .filter(|k| k.starts_with(HISTORY_FROM))
                .filter(|k| register_winner(es, k).unwrap().map(|w| w.0) == Some(Value::Bool(true)))
                .map(|k| k[HISTORY_FROM.len()..].to_owned())
                .collect();
            preds.sort_by(|a, b| cmp_utf16(a, b));
            for p in preds {
                if !seen.contains(&p) {
                    seen.push(p.clone());
                    queue.push_back((p, depth + 1));
                }
            }
        }
        let mut out: HashMap<String, Value> = HashMap::new();
        let mut retied = false;
        let mut keys: Vec<String> = Vec::new();
        for (id, _) in &layers {
            if let Some(es) = edits_of(id) {
                keys.extend(
                    keys_of(es)
                        .into_iter()
                        .filter(|k| !k.starts_with(HISTORY_FROM)),
                );
            }
        }
        keys.sort();
        keys.dedup();
        for key in keys {
            // (层数, 值, 排序键)：第一张有记录的（ID 序在前）与最新的。
            let mut first: Option<(usize, Value)> = None;
            let mut best: Option<(usize, Value, WriteOrder)> = None;
            for (id, depth) in &layers {
                if best.as_ref().is_some_and(|b| b.0 < *depth) {
                    break;
                }
                let Some(es) = edits_of(id) else { continue };
                let Some((value, order)) = register_winner(es, &key).unwrap() else {
                    continue;
                };
                if first.is_none() {
                    first = Some((*depth, value.clone()));
                }
                if best.as_ref().is_none_or(|b| order.later_than(&b.2)) {
                    best = Some((*depth, value, order));
                }
            }
            if let Some((_, value, _)) = best {
                retied |= first.is_some_and(|f| f.1 != value);
                out.insert(key, value);
            }
        }
        (out, retied)
    }

    #[test]
    fn uuid_v5_matches_dart_field_edit_id() {
        // Dart: SrsIds.fieldEdit('A', 1)。
        let ns = uuid_bytes(SRS_NAMESPACE);
        let id = uuid_v5(&ns, "edit/A/1");
        assert_eq!(id.len(), 36);
        assert_eq!(&id[14..15], "5");
    }

    /// 内置字段改了默认名（Fushi 卡片 2026-10-29）：旧版本写下的字段定义快照（调序）里名字还是旧默认名时，
    /// 物化显示新默认名、保留快照的顺序；用户真改过的名字照旧；不带 `legacyName` 的内置类型不受影响。
    #[test]
    fn builtin_field_snapshot_with_legacy_default_name_shows_current_name() {
        let edit = |seq: i64, key: &str, v: Value| {
            json!({
                "p": "p", "k": "notetype", "e": "NT", "f": key, "w": "dev", "s": seq,
                "v": v, "hlc": format!("{}:0:dev", 1_700_000_000_000i64 + seq),
            })
            .to_string()
        };
        let edits = [
            // 旧版本调序：整份快照，名字是旧默认名。
            edit(
                1,
                "fieldDef/a",
                json!({"name": "Expression", "ord": 1, "ankiNum": 11}),
            ),
            edit(
                2,
                "fieldDef/b",
                json!({"name": "Picture", "ord": 0, "ankiNum": 12}),
            ),
            // 用户真改过名。
            edit(
                3,
                "fieldDef/c",
                json!({"name": "我的来源", "ord": 2, "ankiNum": 13}),
            ),
        ];
        let stored: Vec<StoredEdit<'_>> = edits.iter().map(|j| (j.as_str(), None, None)).collect();
        let builtin = json!({
            "name": "Fushi Card", "css": "",
            "fields": [
                {"id": "a", "name": "Term", "ord": 0, "ankiNum": 11, "legacyName": "Expression"},
                {"id": "b", "name": "Media", "ord": 1, "ankiNum": 12, "legacyName": "Picture"},
                {"id": "c", "name": "Source", "ord": 2, "ankiNum": 13, "legacyName": "MiscInfo"},
            ],
            "templates": [],
        });
        let payload = json!({"ankiNum": 1, "ntKind": "standard", "builtin": "fushi_card"});
        let v = note_type_view_of(&payload, &stored, &builtin).unwrap();
        let names = |key: &str| -> Vec<String> {
            v[key]
                .as_array()
                .unwrap()
                .iter()
                .map(|f| f["name"].as_str().unwrap().to_owned())
                .collect()
        };
        // 顺序跟快照（Media 调到最前），名字是新默认名；真改过的保留。
        assert_eq!(names("fs"), vec!["Media", "Term", "我的来源"]);
        assert!(names("df").contains(&"Term".to_owned()));
        assert!(!names("df").contains(&"Expression".to_owned()));
        // 幂等：同一份输入再物化一次结果相同（只在读时认，不产生任何修改记录）。
        assert_eq!(note_type_view_of(&payload, &stored, &builtin).unwrap(), v);

        // 内置默认值不带 legacyName（如 Lapis）：快照名字原样。
        let lapis = json!({
            "name": "Lapis", "css": "",
            "fields": [{"id": "a", "name": "Expression", "ord": 0, "ankiNum": 11}],
            "templates": [],
        });
        let only_a: Vec<StoredEdit<'_>> = vec![(edits[0].as_str(), None, None)];
        let v = note_type_view_of(&payload, &only_a, &lapis).unwrap();
        assert_eq!(v["fs"][0]["name"], "Expression");
    }

    /// 排序字段与浏览副字段：没设时排序字段 = 第一个字段、副字段 None；显式设的排序字段删了回到第一个字段；
    /// 副字段按字段顺序、去掉排序字段与已删 / 不存在的字段、最多 2 个；空列表原样（不显示副字段）。
    #[test]
    fn sort_field_and_browse_fields_materialize_with_fallbacks() {
        let edit = |seq: i64, key: &str, v: Value| {
            json!({
                "p": "p", "k": "notetype", "e": "NT", "f": key, "w": "dev", "s": seq,
                "v": v, "hlc": format!("{}:0:dev", 1_700_000_000_000i64 + seq),
            })
            .to_string()
        };
        let defs = [
            edit(1, "fieldDef/a", json!({"name": "A", "ord": 0})),
            edit(2, "fieldDef/b", json!({"name": "B", "ord": 1})),
            edit(3, "fieldDef/c", json!({"name": "C", "ord": 2})),
            edit(4, "fieldDef/d", json!({"name": "D", "ord": 3})),
        ];
        let payload = json!({"ankiNum": 1, "ntKind": "standard"});
        let view = |extra: &[String]| -> Value {
            let all: Vec<String> = defs.iter().chain(extra).cloned().collect();
            let stored: Vec<StoredEdit<'_>> =
                all.iter().map(|j| (j.as_str(), None, None)).collect();
            note_type_view_of(&payload, &stored, &Value::Null).unwrap()
        };
        let v = view(&[]);
        assert_eq!(v["sf"], Value::Null);
        assert_eq!(v["se"], "a");
        assert_eq!(v["bf"], Value::Null);

        let v = view(&[
            edit(5, "sortField", json!("c")),
            edit(6, "browseFields", json!(["d", "c", "zzz", "a", "b"])),
        ]);
        assert_eq!(v["sf"], "c");
        assert_eq!(v["se"], "c");
        assert_eq!(v["bf"], json!(["a", "b"]));

        let v = view(&[edit(5, "browseFields", json!([]))]);
        assert_eq!(v["bf"], json!([]));

        // 选过的字段一个都不剩（选的正是后来的排序字段 / 都已删 / 不存在）：回到自动，不变成「不显示副字段」。
        let v = view(&[
            edit(5, "browseFields", json!(["c"])),
            edit(6, "sortField", json!("c")),
        ]);
        assert_eq!(v["bf"], Value::Null);
        let v = view(&[edit(5, "browseFields", json!(["zzz"]))]);
        assert_eq!(v["bf"], Value::Null);

        let v = view(&[
            edit(5, "sortField", json!("c")),
            edit(
                6,
                "fieldDef/c",
                json!({"name": "C", "ord": 2, "deleted": true}),
            ),
        ]);
        assert_eq!(v["sf"], "c");
        assert_eq!(v["se"], "a");
    }

    /// 单词字段（BUG-5943）：`tf` 是显式 / 内置默认的设置，`te` 是生效值——没设时按字段名认（归一后比，字段顺序最前的
    /// 那个），显式设的优先，显式设的字段删了回到按名字认；`Kanji` 不认（汉字卡组的字段是单个汉字）；都认不出 = None。
    #[test]
    fn word_field_is_detected_by_name_when_not_set() {
        let edit = |seq: i64, key: &str, v: Value| {
            json!({
                "p": "p", "k": "notetype", "e": "NT", "f": key, "w": "dev", "s": seq,
                "v": v, "hlc": format!("{}:0:dev", 1_700_000_000_000i64 + seq),
            })
            .to_string()
        };
        let payload = json!({"ankiNum": 1, "ntKind": "standard"});
        let view = |all: &[String]| -> Value {
            let stored: Vec<StoredEdit<'_>> =
                all.iter().map(|j| (j.as_str(), None, None)).collect();
            note_type_view_of(&payload, &stored, &Value::Null).unwrap()
        };
        let kaishi = [
            edit(1, "fieldDef/k", json!({"name": "Kanji", "ord": 0})),
            edit(2, "fieldDef/w", json!({"name": " Target_Word ", "ord": 1})),
            edit(3, "fieldDef/x", json!({"name": "Word", "ord": 2})),
            edit(4, "fieldDef/m", json!({"name": "Meaning", "ord": 3})),
        ];
        let v = view(&kaishi);
        assert_eq!(v["tf"], Value::Null);
        assert_eq!(v["te"], "w", "Kanji 不认；两个都像时取字段顺序最前的");

        let mut set = kaishi.to_vec();
        set.push(edit(5, "termField", json!("m")));
        let v = view(&set);
        assert_eq!((v["tf"].as_str(), v["te"].as_str()), (Some("m"), Some("m")));

        set.push(edit(
            6,
            "fieldDef/m",
            json!({"name": "Meaning", "ord": 3, "deleted": true}),
        ));
        assert_eq!(view(&set)["te"], "w", "显式设的字段删了：回到按名字认");

        let v = view(&[
            edit(1, "fieldDef/a", json!({"name": "単語", "ord": 0})),
            edit(2, "fieldDef/b", json!({"name": "Front", "ord": 1})),
        ]);
        assert_eq!(v["te"], "a");

        let v = view(&[
            edit(1, "fieldDef/a", json!({"name": "Kanji", "ord": 0})),
            edit(2, "fieldDef/b", json!({"name": "Notes", "ord": 1})),
        ]);
        assert_eq!(v["te"], Value::Null);

        // 内置类型的默认单词字段照旧算「设了」（`tf` 不空），不按名字另认。
        let builtin = json!({
            "name": "B", "css": "", "termFieldId": "b",
            "fields": [
                {"id": "a", "name": "Word", "ord": 0},
                {"id": "b", "name": "Sentence", "ord": 1},
            ],
            "templates": [],
        });
        let none: Vec<StoredEdit<'_>> = Vec::new();
        let v = note_type_view_of(&payload, &none, &builtin).unwrap();
        assert_eq!((v["tf"].as_str(), v["te"].as_str()), (Some("b"), Some("b")));
    }

    /// 媒体别名表（视图键 `ma`，Dart `SrsMediaAliases.fromWire` 同一套校验）：没设 / 不是列表 / 一对都不剩 = null；
    /// 只认恰好两个合规名字的项，同一原名后出现的胜出，按原名 UTF-16 序排好；对数与字节数截断取原名序的前缀。
    #[test]
    fn media_aliases_materialize_validated_and_sorted() {
        let edit = |seq: i64, v: Value| {
            json!({
                "p": "p", "k": "notetype", "e": "NT", "f": "mediaAliases", "w": "dev", "s": seq,
                "v": v, "hlc": format!("{}:0:dev", 1_700_000_000_000i64 + seq),
            })
            .to_string()
        };
        let payload = json!({"ankiNum": 1, "ntKind": "standard"});
        let view = |edits: &[String]| -> Value {
            let stored: Vec<StoredEdit<'_>> =
                edits.iter().map(|j| (j.as_str(), None, None)).collect();
            note_type_view_of(&payload, &stored, &Value::Null).unwrap()
        };
        assert_eq!(view(&[])["ma"], Value::Null);
        // 不是列表：不让整个笔记类型物化失败，读成没有。
        assert_eq!(
            view(&[edit(1, json!({"_a.png": "b.png"}))])["ma"],
            Value::Null
        );
        assert_eq!(view(&[edit(1, json!([]))])["ma"], Value::Null);
        let long = "x".repeat(MEDIA_ALIAS_NAME_MAX + 1);
        let v = view(&[edit(
            1,
            json!([
                ["_z.webp", "zzzz.webp"],
                ["_a.webp", "first.webp"],
                ["_a.webp", "aaaa.webp"],
                ["_b.png"],
                ["_c.png", "cccc.png", "extra"],
                ["_d.png", 4],
                ["", "e.png"],
                ["_f.png", "sub/f.png"],
                ["_g.png", "g\\h.png"],
                ["_h.png", "c:h.png"],
                ["..", "i.png"],
                ["_j.png", "j\u{0}.png"],
                ["_k.png", long],
                ["\u{e9}_m.png", "mmmm.png"],
                ["_L.png", "llll.png"],
            ]),
        )]);
        assert_eq!(
            v["ma"],
            json!([
                ["_L.png", "llll.png"],
                ["_a.webp", "aaaa.webp"],
                ["_z.webp", "zzzz.webp"],
                ["\u{e9}_m.png", "mmmm.png"],
            ])
        );
        // 后写的修改记录整份盖掉先写的（LWW）。
        let v = view(&[
            edit(1, json!([["_a.png", "old.png"]])),
            edit(2, json!([["_b.png", "new.png"]])),
        ]);
        assert_eq!(v["ma"], json!([["_b.png", "new.png"]]));
        // 对数上限：按原名序留前 MEDIA_ALIASES_MAX_PAIRS 对。
        let many: Vec<Value> = (0..MEDIA_ALIASES_MAX_PAIRS + 5)
            .rev()
            .map(|i| json!([format!("_{i:05}.png"), format!("{i:05}.png")]))
            .collect();
        let v = view(&[edit(1, Value::Array(many))]);
        let got = v["ma"].as_array().unwrap();
        assert_eq!(got.len(), MEDIA_ALIASES_MAX_PAIRS);
        assert_eq!(got[0], json!(["_00000.png", "00000.png"]));
        assert_eq!(
            got[MEDIA_ALIASES_MAX_PAIRS - 1],
            json!([
                format!("_{:05}.png", MEDIA_ALIASES_MAX_PAIRS - 1),
                format!("{:05}.png", MEDIA_ALIASES_MAX_PAIRS - 1)
            ])
        );
        // 字节上限：每对 2 × 200 字节，放得下的前缀之后一对都不要。
        let per_pair = 400;
        let fit = MEDIA_ALIASES_MAX_BYTES / per_pair;
        let big: Vec<Value> = (0..fit + 3)
            .map(|i| {
                let o = format!("_{i:04}{}", "o".repeat(195));
                let s = format!("{i:04}{}", "s".repeat(196));
                assert_eq!((o.len(), s.len()), (200, 200));
                json!([o, s])
            })
            .collect();
        let v = view(&[edit(1, Value::Array(big))]);
        assert_eq!(v["ma"].as_array().unwrap().len(), fit);
    }

    #[test]
    fn canonical_eq_distinguishes_int_float_and_signed_zero() {
        let v = |s: &str| serde_json::from_str::<Value>(s).unwrap();
        assert!(!same_value(&v("1"), &v("1.0")));
        assert!(!same_value(&v("-0.0"), &v("0.0")));
        assert!(same_value(&v(r#"{"a":1,"b":2}"#), &v(r#"{"b":2,"a":1}"#)));
        assert!(same_value(&v("0.1"), &v("0.10")));
    }

    /// [edit_of_object] 与 [parse_edit] 解同一行写成的文本逐字段相同（BUG-5572：`read note_views` 不再把行写成文本
    /// 再解析）：好行的每个字段与物化结果一致；缺键、类型不对、ID 与 dot 不符两边都报坏数据；`id` 不是字符串两边都不核对。
    #[test]
    fn object_edits_are_the_parsed_lines() {
        let ns = uuid_bytes(SRS_NAMESPACE);
        let base = || {
            json!({
                "p": "p", "k": "note", "e": "N1", "f": "field/a", "w": "dev", "s": 3,
                "v": "表", "hlc": "1700000000003:2:dev",
            })
        };
        let with = |k: &str, v: Value| {
            let mut o = base();
            o[k] = v;
            o
        };
        let without = |k: &str| {
            let mut o = base();
            o.as_object_mut().unwrap().remove(k);
            o
        };
        let good = [
            base(),
            with("id", json!(edit_id("dev", 3))),
            with("id", json!(7)),
            with("m", json!(true)),
            with("m", json!("true")),
            with("ctx", Value::Null),
            with("v", Value::Null),
            with("v", json!({"html": "<b>x</b>", "n": [1, 2.5]})),
            without("v"),
        ];
        let bad = [
            without("p"),
            without("k"),
            without("e"),
            without("f"),
            without("w"),
            without("s"),
            without("hlc"),
            with("e", json!(1)),
            with("s", json!("3")),
            with("s", Value::Null),
            with("hlc", Value::Null),
            with("id", json!(edit_id("dev", 4))),
        ];
        for (st, o) in good.iter().flat_map(|o| [(None, o), (Some(42i64), o)]) {
            let text = o.to_string();
            let a = parse_edit(&text, st, None, &ns).unwrap_or_else(|e| panic!("{o}: {e}"));
            let b = edit_of_object(o.as_object().unwrap().clone(), st, &ns)
                .unwrap_or_else(|e| panic!("{o}: {e}"));
            assert_eq!(
                (&a.id, a.kind, &*a.entity, &*a.key, &*a.writer, a.seq),
                (&b.id, b.kind, &*b.entity, &*b.key, &*b.writer, b.seq),
                "{o}"
            );
            assert_eq!(
                (
                    a.physical,
                    a.counter,
                    &a.hlc_writer,
                    a.server_time,
                    a.machine
                ),
                (
                    b.physical,
                    b.counter,
                    &b.hlc_writer,
                    b.server_time,
                    b.machine
                ),
                "{o}"
            );
            assert_eq!(a.value, b.value, "{o}");
            assert_eq!(format!("{:?}", a.ctx), format!("{:?}", b.ctx), "{o}");
            let payload = json!({"noteTypeId": "NT", "guid": "g1", "createdAt": 5});
            assert_eq!(
                note_entity(&[a], &payload).unwrap(),
                note_entity_of_objects(&payload, vec![(o.as_object().unwrap().clone(), st)])
                    .unwrap(),
                "{o}"
            );
        }
        for o in &bad {
            let text = o.to_string();
            assert!(
                parse_edit(&text, None, None, &ns).is_err(),
                "parse_edit 接受了 {o}"
            );
            assert!(
                edit_of_object(o.as_object().unwrap().clone(), None, &ns).is_err(),
                "edit_of_object 接受了 {o}"
            );
        }
    }
}
