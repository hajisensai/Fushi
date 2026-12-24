//! 本机缓存行（`srs_notes_cache` / `srs_cards_cache` / `srs_stat_reviews`）的刷新：原 Dart
//! `SrsDbStore._flushCachesNow` 整段（笔记类型 → 成员笔记的展开、笔记缓存行与应有的卡、前身 → 后继闭包上的
//! 卡片缓存行、有效复习投影的归属分组）。缓存只在本机、可随时由事件重建，不同步。
//!
//! 投影命令（apply / ingest / import / 冲突解决 / 清除 / 恢复…）在同一次 FFI 调用里接着刷新（ffi.rs
//! `sync2_dispatch`），Dart 只收写过哪些笔记 / 卡（变更日志与数字索引用）。规则与删除前的 Dart 实现逐条
//! 对应；固定向量 packages/fushi_engine/test/srs/fixtures/cache_vectors.json.gz 由删除前的 Dart 实现生成。
//!
//! 每条笔记 / 每张卡的缓存行只由它自己的事件（加笔记类型、血统）决定，所以分块读写与逐条重算同结果；分块只是
//! 把 SQL 参数控制在上限以内。

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use rusqlite::{Connection, params_from_iter};
use serde_json::Value;

use crate::card_cache;
use crate::history;
use crate::ordering::cmp_utf16;
use crate::registers::{self, StoredEdit};
use crate::store::sync2::sql;
use crate::store::{LogRow, logs_of};

/// 一块笔记 / 卡的数量（SQL 参数上限以内）。
const CHUNK: usize = 200;

const HISTORY_FROM: &str = "historyFrom/";

/// 缓存刷新要的、只有 Dart 知道的配置（随投影命令一起传：`"caches": {...}`）。
pub(crate) struct CacheConfig {
    /// 本 profile 的内置默认牌组（卡没有牌组、笔记也没有首选牌组时的归属）。
    default_deck: String,
    /// 内置笔记类型 key → (代码默认值，交给 registers.rs `note_type_view` 的 `b`——含词条字段 `termFieldId` 与
    /// 词频序字段 `freqFieldId`；读音字段 ID)。
    builtins: HashMap<String, (Value, Option<String>)>,
}

impl CacheConfig {
    /// `{"defaultDeck": "...", "builtins": {"<key>": {"b": {...}, "reading": "<fieldId>"|null}}}`。
    pub(crate) fn parse(v: &Value) -> Result<CacheConfig, String> {
        let default_deck = v["defaultDeck"]
            .as_str()
            .ok_or("caches: missing defaultDeck")?
            .to_owned();
        let mut builtins = HashMap::new();
        if let Some(m) = v["builtins"].as_object() {
            for (k, b) in m {
                builtins.insert(
                    k.clone(),
                    (b["b"].clone(), b["reading"].as_str().map(str::to_owned)),
                );
            }
        }
        Ok(CacheConfig {
            default_deck,
            builtins,
        })
    }

    /// 内置默认牌组。
    pub(crate) fn default_deck(&self) -> &str {
        &self.default_deck
    }

    /// 笔记类型身份记录里的 `builtin` 对应的代码默认值（不是内置类型 / 配置里没有 = null）。
    pub(crate) fn builtin_of(&self, payload: &Value) -> Value {
        payload["builtin"]
            .as_str()
            .and_then(|k| self.builtins.get(k))
            .map_or(Value::Null, |b| b.0.clone())
    }
}

/// 要刷新什么。
#[derive(Default, Debug)]
pub(crate) struct Dirty {
    pub notes: BTreeSet<String>,
    pub cards: BTreeSet<String>,
    pub note_types: BTreeSet<String>,
    /// 本 profile 的全部笔记（重建 / 推导规则升级）。
    pub all_notes: bool,
    /// 有效复习投影按本 profile 全部有日志的卡重算（重建 / 升级）。
    pub all_stats: bool,
}

impl Dirty {
    /// 一次投影命令的结果（`marks` / `replayed` / `changed`）里要刷新的实体：与 Dart 旧 `_absorbProjection`
    /// 的标脏规则相同（被冲突扣住 / 解除改变了可见性的笔记类型不看字段键，一律算影响缓存）。
    pub(crate) fn of_projection(r: &Value) -> Dirty {
        let mut d = Dirty::default();
        let ids = |v: &Value, into: &mut BTreeSet<String>| {
            for x in v.as_array().into_iter().flatten() {
                if let Some(s) = x.as_str() {
                    into.insert(s.to_owned());
                }
            }
        };
        ids(&r["marks"]["notes"], &mut d.notes);
        ids(&r["marks"]["cards"], &mut d.cards);
        ids(&r["marks"]["noteTypes"], &mut d.note_types);
        ids(&r["replayed"], &mut d.cards);
        for c in r["changed"].as_array().into_iter().flatten() {
            let (Some(kind), Some(id)) = (c[0].as_str(), c[1].as_str()) else {
                continue;
            };
            match kind {
                "note" => d.notes.insert(id.to_owned()),
                "card" => d.cards.insert(id.to_owned()),
                "notetype" => d.note_types.insert(id.to_owned()),
                _ => false,
            };
        }
        d
    }

    /// 并入另一份。
    pub(crate) fn merge(&mut self, o: Dirty) {
        self.notes.extend(o.notes);
        self.cards.extend(o.cards);
        self.note_types.extend(o.note_types);
        self.all_notes |= o.all_notes;
        self.all_stats |= o.all_stats;
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.notes.is_empty()
            && self.cards.is_empty()
            && self.note_types.is_empty()
            && !self.all_notes
            && !self.all_stats
    }
}

/// 这次写过缓存行的笔记 / 卡（Dart 的变更日志与 AnkiConnect 数字索引用）。
#[derive(Default, Debug)]
pub(crate) struct Written {
    pub notes: Vec<String>,
    /// 写了整行的卡。
    pub cards: Vec<String>,
    /// 删掉的卡缓存行（笔记不再生成的卡：删掉的模板 / cloze 序号、更改笔记类型的前身卡）。它的日志与修改记录
    /// 都还在，再生成时（同一卡 ID）按血统原样重算。
    pub removed: Vec<String>,
}

impl Written {
    /// 并入同一笔里后一次刷新写过的（`change` 的移牌组段，store/legacy3 `local_write`）：各自去重；后一次写了整行的卡
    /// 不再算删掉的，后一次删掉的不再算写过的。
    #[cfg(test)]
    pub(crate) fn absorb(&mut self, later: Written) {
        use std::collections::HashSet;
        {
            let rewritten: HashSet<&str> = later.cards.iter().map(String::as_str).collect();
            let dropped: HashSet<&str> = later.removed.iter().map(String::as_str).collect();
            self.removed.retain(|c| !rewritten.contains(c.as_str()));
            self.cards.retain(|c| !dropped.contains(c.as_str()));
        }
        for (into, from) in [
            (&mut self.notes, later.notes),
            (&mut self.cards, later.cards),
            (&mut self.removed, later.removed),
        ] {
            let have: HashSet<String> = into.iter().cloned().collect();
            into.extend(from.into_iter().filter(|id| !have.contains(id)));
        }
    }

    pub(crate) fn to_json(&self) -> Value {
        serde_json::json!({"notes": self.notes, "cards": self.cards, "removed": self.removed})
    }
}

/// 丢掉本 profile 的全部缓存行，由事件重建（Dart `rebuildCaches`）。生产上只有迁移对拍调（带探针的 [rebuild_probed]），
/// 这个不带探针的入口留给测试造协议 3 的现成缓存。
#[cfg(test)]
pub(crate) fn rebuild(c: &Connection, profile: &str, cfg: &CacheConfig) -> Result<Written, String> {
    rebuild_probed(c, profile, cfg, Projection::default())
}

/// 迁移重建用规范 ID 打破归属并列，投影及日志仍在旧库的原值空间独立计算。
#[derive(Default)]
pub(crate) struct Projection<'a> {
    pub probe: Option<&'a mut StatsProbe>,
    pub canonical: Option<&'a dyn Fn(&str) -> String>,
}

/// 迁移时以规范 ID 打破统计归属并列。探针只记录去重的落选者，不改变结果。
pub(crate) fn rebuild_probed(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    projection: Projection<'_>,
) -> Result<Written, String> {
    // 全量重建覆盖收段会话记下的待刷新实体。
    for t in [
        "srs_cards_cache",
        "srs_notes_cache",
        "srs_stat_reviews",
        "sync2_cache_pending",
    ] {
        c.execute(
            &format!("DELETE FROM {t} WHERE profile_uid = srs_id(?1)"),
            [profile],
        )
        .map_err(sql)?;
    }
    refresh_probed(
        c,
        profile,
        cfg,
        Dirty {
            all_notes: true,
            all_stats: true,
            ..Dirty::default()
        },
        projection,
    )
}

/// 按影响面刷新缓存行。调用方在写连接的事务 / savepoint 里。
pub(crate) fn refresh(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    dirty: Dirty,
) -> Result<Written, String> {
    refresh_probed(c, profile, cfg, dirty, Projection::default())
}

fn refresh_probed(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    dirty: Dirty,
    projection: Projection<'_>,
) -> Result<Written, String> {
    let mut out = Written::default();
    if dirty.is_empty() {
        return Ok(out);
    }
    let mut notes = dirty.notes;
    if !dirty.note_types.is_empty() {
        // 成员按笔记缓存的**当前**类型找：本批新落的笔记已经因自己的事件标脏，不必解析全部身份记录。
        let types: Vec<&String> = dirty.note_types.iter().collect();
        for chunk in types.chunks(500) {
            let q = format!(
                "SELECT srs_idt(id) AS id FROM srs_notes_cache WHERE profile_uid = srs_id(?) AND note_type_id IN ({})",
                marks(chunk.len())
            );
            let mut args: Vec<&str> = vec![profile];
            args.extend(chunk.iter().map(|s| s.as_str()));
            notes.extend(strings(c, &q, &args)?);
        }
    }
    if dirty.all_notes {
        notes.extend(strings(c, "SELECT srs_idt(id) AS id FROM srs_entities WHERE profile_uid = srs_id(?1) AND kind = 'note'", &[profile])?);
    }
    let now = wall_now();
    let mut stat_seeds: BTreeSet<String> = BTreeSet::new();
    // 本次刷新里已经按最新事件重算过的卡（笔记刷新会重算它全部的卡）。
    let mut refreshed: HashSet<String> = HashSet::new();
    // 一次刷新内同一笔记类型只物化一次。
    let mut types: HashMap<String, Option<TypeInfo>> = HashMap::new();
    let notes: Vec<String> = notes.into_iter().collect();
    let p_notes = super::prof::span("cache.notes");
    for chunk in notes.chunks(CHUNK) {
        flush_notes(
            c,
            profile,
            cfg,
            chunk,
            &mut types,
            &mut refreshed,
            now,
            &mut out,
        )?;
    }
    drop(p_notes);
    let p_cards = super::prof::span("cache.cards");
    // 卡片的历史 / 标志沿「前身」继承：前身变了，后继卡也要重算。链接从种子卡按需查（[Links]）：一次作答只碰
    // 这张卡的血统，不再把全库的前身链接读进内存；全量重建投影（`all_stats`）本来就要走遍全库，一次读完。
    let mut links = if dirty.all_stats {
        Links::load_all(c)?
    } else {
        Links::default()
    };
    let closure = successor_closure(c, &mut links, dirty.cards)?;
    let rest: Vec<String> = closure
        .iter()
        .filter(|c| !refreshed.contains(*c))
        .cloned()
        .collect();
    for chunk in rest.chunks(CHUNK) {
        flush_cards(c, profile, cfg, chunk, &mut out)?;
    }
    drop(p_cards);
    let _p_stats = super::prof::span("cache.stats");
    // 投影在全部缓存行（可见性）写完之后再算：归属看的是这一轮之后的可见性。还没有缓存行的卡也算。
    stat_seeds.extend(closure);
    stat_seeds.extend(out.cards.iter().cloned());
    stat_seeds.extend(out.removed.iter().cloned());
    if dirty.all_stats {
        stat_seeds.extend(strings(c, "SELECT DISTINCT srs_idt(card_id) AS card_id FROM srs_review_logs WHERE profile_uid = srs_id(?1)", &[profile])?);
    }
    if !stat_seeds.is_empty() {
        refresh_stats(
            c,
            profile,
            cfg,
            &mut links,
            &stat_seeds,
            !dirty.all_stats,
            projection,
        )?;
    }
    Ok(out)
}

// ---------------------------------------------------------------- 笔记

/// 笔记类型里缓存行用得到的部分。
pub(crate) struct TypeInfo {
    cloze: bool,
    /// (字段 ID, 字段名)，按 ord。
    fields: Vec<(String, String)>,
    /// (模板 ID, ord, 解析好的正面)，按 ord。正面在这里解析一次，这个类型的每条笔记判空共用（[expected_cards]）。
    templates: Vec<(String, i64, card_cache::CardFront)>,
    term_field: Option<String>,
    reading_field: Option<String>,
    /// 词频序字段（卡片缓存行的 `freq_rank` 从它解析），即视图的 `qe`（registers.rs `effective_frequency_field`）。
    freq_field: Option<String>,
    /// 排序字段（笔记缓存行的 `sort_field` 从它取），即视图的 `se`（registers.rs `note_type_view`：显式设的
    /// `sortField` 还在就用它，否则第一个字段）。
    sort_field: Option<String>,
    deleted: bool,
}

/// 一个笔记类型的缓存签名（[TypeInfo::cache_signature]）：按读它的缓存列分成两部分，各是一个 JSON 值。
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct CacheSignature {
    /// 只进笔记行、由类型派生的那几列（[NoteKeys]）读的。
    pub(crate) note: Value,
    /// 应有的卡、判空、卡行读的。
    pub(crate) cards: Value,
}

impl TypeInfo {
    /// [note_keys] 从笔记读的字段（单词 / 读音 / 排序字段、首字段），去重。只读这几个字段的值就算得出 [NoteKeys]。
    pub(crate) fn note_key_fields(&self) -> Vec<&str> {
        let mut out: Vec<&str> = Vec::new();
        let first = self.fields.first().map(|f| f.0.as_str());
        for f in [
            self.term_field.as_deref(),
            self.reading_field.as_deref(),
            self.sort_field.as_deref(),
            first,
        ]
        .into_iter()
        .flatten()
        {
            if !out.contains(&f) {
                out.push(f);
            }
        }
        out
    }

    /// 这个类型的笔记有没有词条键可算（单词字段或读音字段至少一个）：都没有时 [note_keys] 的 `term` / `reading` 恒为空串。
    pub(crate) fn has_term_keys(&self) -> bool {
        self.term_field.is_some() || self.reading_field.is_some()
    }

    /// 笔记行与它应有的卡（[note_row]）从这个类型读到的全部东西，按读它的列分成两部分归一（[CacheSignature]）：两个
    /// [TypeInfo] 的某一部分相同 ⇒ 这个类型的**每条**笔记算出来的那部分列逐项相同。协议 4 的缓存层（`store/gen4/cache.rs`
    /// `refresh_caches`）据此判断改了笔记类型之后这一类的笔记要重算多少：两部分都没变（加字段、给字段改名、改模板背面、
    /// 改浏览副字段）= 不重算（BUG-6145：两万多条笔记的类型每次要十几秒）；只有笔记部分变了（改排序字段、给按名字认出
    /// 的单词字段改名、调序换了首字段）= 只重算笔记行里由类型派生的几列（[NoteKeys]），不碰卡行、不重放、不重算统计；
    /// 卡部分变了 = 整类重算。
    ///
    /// 两部分各自归一的口径（逐项对 [note_row] / [expected_cards] / [note_keys] 的读法）：
    /// - 笔记部分 = [note_keys] 读的：单词 / 读音 / 排序字段的 ID，首字段的 ID（`dupe_norm`）。只进笔记行，卡行不读
    ///   （卡行从笔记行读的只有牌组与建立时刻，都是笔记自己的列）。
    /// - 卡部分 = 应有的卡、判空、隐藏与卡行读的：是不是 cloze、删除标记（[NoteRow::gone] → 卡隐藏）、词频序字段 ID
    ///   （卡行的 `freq_rank`）、模板。正面判空按**名字**查字段表（[expected_cards] 的 `by_name`：同名后者覆盖），所以
    ///   正面里的每个键换成它此刻的解析结果：有同名字段 = `F:<胜出的字段 ID>`，没有 = `S:<键>`（特殊字段或查不到，只
    ///   取决于键本身与卡序号）。字段改名不改解析结果就不变；模板里按名字写着、还不存在的字段（`{{Extra}}`）在加了同名
    ///   字段后解析结果变了，签名跟着变。卡序号进签名（特殊字段 `c<序号+1>`）。cloze 的应有卡取决于按名字表顺序拼起来
    ///   的全部字段值：放胜出字段 ID 的序列。
    ///
    /// 下面的解构不带 `..`：给 [TypeInfo] 加字段而不在这里决定它进哪一部分，编译不过。[note_row] 读这个类型的方式变了
    /// （例如开始读字段名），签名要一起改；协议 4 存签名时带上缓存修订号，升修订号会让旧签名全部失效。
    pub(crate) fn cache_signature(&self) -> CacheSignature {
        let TypeInfo {
            cloze,
            fields,
            templates,
            term_field,
            reading_field,
            freq_field,
            sort_field,
            deleted,
        } = self;
        // 名字 → 胜出的字段 ID，按名字第一次出现的顺序（同 [expected_cards] 的 `by_name`）。
        let mut by_name: Vec<(&str, &str)> = Vec::with_capacity(fields.len());
        for (id, name) in fields {
            match by_name.iter_mut().find(|(k, _)| *k == name) {
                Some(slot) => slot.1 = id,
                None => by_name.push((name, id)),
            }
        }
        let resolve = |key: &str| -> String {
            match by_name.iter().find(|(k, _)| *k == key) {
                Some((_, id)) => format!("F:{id}"),
                None => format!("S:{key}"),
            }
        };
        let expected = if *cloze {
            serde_json::json!({
                "template": templates.first().map(|t| &t.0),
                "joined": by_name.iter().map(|(_, id)| *id).collect::<Vec<_>>(),
            })
        } else {
            Value::Array(
                templates
                    .iter()
                    .map(|(id, ord, front)| serde_json::json!([id, ord, front.signature(&resolve)]))
                    .collect(),
            )
        };
        CacheSignature {
            note: serde_json::json!({
                "term": term_field,
                "reading": reading_field,
                "sort": sort_field,
                "first": fields.first().map(|f| &f.0),
            }),
            cards: serde_json::json!({
                "cloze": cloze,
                "deleted": deleted,
                "freq": freq_field,
                "cards": expected,
            }),
        }
    }

    fn of(view: &Value, cfg: &CacheConfig) -> TypeInfo {
        let s = |v: &Value| v.as_str().unwrap_or("").to_owned();
        let fields: Vec<(String, String)> = view["fs"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|f| (s(&f["id"]), s(&f["name"])))
            .collect();
        // 正面里的 `fld:<id>` 换成字段名（同 id 取最后一个，Dart `templateIdsToNames` 的表）。
        let id_to_name = |id: &str| {
            fields
                .iter()
                .rev()
                .find(|(k, _)| k == id)
                .map(|(_, name)| name.clone())
        };
        let templates = view["ts"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|t| {
                (
                    s(&t["id"]),
                    t["ord"].as_i64().unwrap_or(0),
                    card_cache::CardFront::parse(t["front"].as_str().unwrap_or(""), &id_to_name),
                )
            })
            .collect();
        TypeInfo {
            cloze: view["nk"].as_str() == Some("cloze"),
            freq_field: view["qe"].as_str().map(str::to_owned),
            sort_field: view["se"].as_str().map(str::to_owned),
            fields,
            templates,
            // 生效值（registers.rs `note_type_view` 的 `te`：显式 / 内置默认，否则按字段名认）。
            term_field: view["te"].as_str().map(str::to_owned),
            reading_field: view["bk"]
                .as_str()
                .and_then(|k| cfg.builtins.get(k))
                .and_then(|b| b.1.clone()),
            deleted: !view["da"].is_null(),
        }
    }
}

/// 一个笔记类型的身份记录与修改记录 → 缓存行用得到的部分（[load_types] 与协议 4 的 `store/gen4/cache.rs` 共用）。
pub(crate) fn type_info_of(
    payload: &Value,
    edits: &[StoredEdit<'_>],
    cfg: &CacheConfig,
) -> Result<TypeInfo, String> {
    Ok(TypeInfo::of(
        &registers::note_type_view_of(payload, edits, &cfg.builtin_of(payload))?,
        cfg,
    ))
}

/// 物化好的笔记里缓存行用得到的部分。
pub(crate) struct NoteInfo {
    pub(crate) id: String,
    pub(crate) note_type: String,
    pub(crate) guid: String,
    pub(crate) created_at: i64,
    /// (字段 ID, 值)，寄存器视图 `f` 的原序（同一 ID 后者为准，见 [NoteInfo::field]）。
    pub(crate) fields: Vec<(String, String)>,
    pub(crate) tags: Vec<String>,
    pub(crate) deck: Option<String>,
    pub(crate) deleted_at: Option<i64>,
    pub(crate) pending: bool,
    /// 出处（`SrsSourceRef`）：kind 与原样 title（带系列的出处是系列名）；没有出处（或不是带 kind 的对象）时按 Fushi 制卡标签认
    /// （[source_from_tags]），也认不出 = 两个空串。
    pub(crate) source_language: String,
    pub(crate) source_kind: String,
    pub(crate) source_title: String,
    /// 出处寄存器的分组键（store/browse.rs [super::browse::source_key]，`srs_notes_cache.source_key`，srs.db v25）：
    /// 只看寄存器、不按制卡标签推；没有出处 = 空串。
    pub(crate) source_key: String,
}

/// 没有 `SrsSourceRef` 的笔记按 Fushi 自己的制卡标签认出处（反馈 AhIskigAq3：改名前的 Hibiki / 早期 Fushi 制的卡、
/// 经 Anki 迁进来的卡没有出处记录，统计页「制卡来源」全归「无出处」）。
///
/// 标签契约见 packages/fushi_anki/lib/src/anki_note_composer.dart `buildNoteTags`：制卡标记 `fushi`（改名前是
/// `hibiki`）+ 分类标签 `book` / `video`（更早是 `anime`）/ `game` / `music`，「作品名挂在分类下」开着时作品名是
/// `<分类>::<作品名>`。只有带制卡标记的笔记才认（别的工具也可能打 `video` 之类的标签）；分类按标签顺序取第一个；
/// 作品名只认层级形式（平级的作品名标签与用户自己的标签分不开，不猜），没有 = 空串（统计页显示「未命名」）。
/// 标签比较不分 ASCII 大小写（Anki 标签不分大小写）。
pub(crate) fn source_from_tags(tags: &[String]) -> Option<(&'static str, String)> {
    fn category(tag: &str) -> Option<&'static str> {
        const MAP: [(&str, &str); 5] = [
            ("book", "book"),
            ("video", "video"),
            ("anime", "video"),
            ("game", "game"),
            ("music", "music"),
        ];
        MAP.iter()
            .find(|(t, _)| tag.eq_ignore_ascii_case(t))
            .map(|(_, k)| *k)
    }
    if !tags
        .iter()
        .any(|t| t.eq_ignore_ascii_case("fushi") || t.eq_ignore_ascii_case("hibiki"))
    {
        return None;
    }
    let mut flat: Option<&'static str> = None;
    for t in tags {
        if let Some((parent, title)) = t.split_once("::") {
            if let Some(kind) = category(parent) {
                if !title.is_empty() {
                    return Some((kind, title.to_owned()));
                }
            }
        } else if flat.is_none() {
            flat = category(t);
        }
    }
    flat.map(|k| (k, String::new()))
}

impl NoteInfo {
    pub(crate) fn of(id: &str, v: &Value) -> NoteInfo {
        let s = |v: &Value| v.as_str().unwrap_or("").to_owned();
        let mut n = NoteInfo {
            id: id.to_owned(),
            note_type: s(&v["nt"]),
            guid: s(&v["g"]),
            created_at: v["ca"].as_i64().unwrap_or(0),
            fields: v["f"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|f| (s(&f[0]), s(&f[1])))
                .collect(),
            tags: v["t"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|t| t.as_str().map(str::to_owned))
                .collect(),
            deck: v["dk"].as_str().map(str::to_owned),
            deleted_at: v["da"].as_i64(),
            pending: v["pd"] == Value::Bool(true),
            source_language: String::new(),
            source_kind: String::new(),
            source_title: String::new(),
            source_key: super::browse::source_key(&v["s"]).map_or_else(String::new, |k| k.0),
        };
        // Dart `SrsSourceRef.fromJson`：不是对象或 kind 不是字符串 = 没有出处；title 不是字符串 = 没有标题。
        // 没有出处（含 kind 为空串：统计页同样算「无出处」）时按制卡标签认（[source_from_tags]）——与
        // [backfill_tag_sources] 只补 `source_kind = ''` 的行同一判据。
        match v["s"]["kind"].as_str().filter(|k| !k.is_empty()) {
            Some(kind) => {
                n.source_kind = kind.to_owned();
                if let Some(lang) = v["s"]["sourceLanguage"].as_str() {
                    let code = lang.trim().split(['-', '_']).next().unwrap_or_default();
                    if (2..=3).contains(&code.len())
                        && code.bytes().all(|b| b.is_ascii_alphabetic())
                        && !code.eq_ignore_ascii_case("und")
                    {
                        n.source_language = code.to_ascii_lowercase();
                    }
                }
                // 带系列的出处（反馈 MCJLSBR5Wg）记系列名：统计页「制卡来源」按「系列 → 集」的上一级计，与
                // `source_key` 的系列键同一个判据（store/browse.rs `source_series`）。
                n.source_title = super::browse::source_series(&v["s"])
                    .or_else(|| v["s"]["title"].as_str())
                    .map(str::to_owned)
                    .unwrap_or_default();
            }
            None => {
                if let Some((kind, title)) = source_from_tags(&n.tags) {
                    n.source_kind = kind.to_owned();
                    n.source_title = title;
                }
            }
        }
        n
    }

    /// Dart `SrsNoteView.field`：没有 = 空串。
    pub(crate) fn field(&self, id: &str) -> &str {
        field_of(&self.fields, id)
    }
}

/// 一条笔记应有的卡：(卡 ID, 模板 ID, cloze 序号, 判空)。
fn expected_cards(n: &NoteInfo, t: &TypeInfo) -> Result<Vec<(String, String, i64, bool)>, String> {
    // 按名字的字段表（Dart `Map`：同名后者覆盖、位置不变）。
    let mut by_name: Vec<(String, String)> = Vec::with_capacity(t.fields.len());
    for (id, name) in &t.fields {
        let v = n.field(id).to_owned();
        match by_name.iter_mut().find(|(k, _)| k == name) {
            Some(slot) => slot.1 = v,
            None => by_name.push((name.clone(), v)),
        }
    }
    let mut out: Vec<(String, String, i64, bool)> = Vec::new();
    let mut put =
        |card: String, tpl: &str, ord: i64, empty: bool| match out.iter_mut().find(|x| x.0 == card)
        {
            Some(slot) => *slot = (card, tpl.to_owned(), ord, empty),
            None => out.push((card, tpl.to_owned(), ord, empty)),
        };
    if t.cloze && !t.templates.is_empty() {
        let tpl = &t.templates[0].0;
        let joined = by_name
            .iter()
            .map(|(_, v)| v.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        for ord in card_cache::cloze_ordinals(&joined) {
            put(
                registers::card_id(&n.id, tpl, ord as i64)?,
                tpl,
                ord as i64,
                false,
            );
        }
    } else if !t.cloze {
        for (tpl, ord, front) in &t.templates {
            // 模板语法错误：Dart 侧 catch 成「不空」。
            let empty = front.is_empty(&by_name, *ord).unwrap_or(false);
            put(registers::card_id(&n.id, tpl, 0)?, tpl, 0, empty);
        }
    }
    Ok(out)
}

/// 一组笔记物化好的视图（不存在的跳过）：身份记录与修改记录分块一次读、整块一次寄存器内核。
pub(crate) fn note_infos(c: &Connection, chunk: &[String]) -> Result<Vec<NoteInfo>, String> {
    let rows = entity_rows(c, chunk)?;
    let edits = edits_of(c, "note", chunk)?;
    let mut views: Vec<NoteInfo> = Vec::new();
    for id in chunk {
        let Some(payload) = rows.get(id) else {
            continue;
        };
        let es: Vec<StoredEdit<'_>> = edits
            .get(id)
            .map(|v| {
                v.iter()
                    .map(|e| (e.1.as_str(), e.2, e.3.as_ref()))
                    .collect()
            })
            .unwrap_or_default();
        views.push(NoteInfo::of(id, &registers::note_view_of(payload, &es)?));
    }
    Ok(views)
}

/// 把 [ids] 里还没物化过的笔记类型物化进 [types]（不存在的记 None）。一次刷新内同一笔记类型只物化一次。
fn load_types<'a>(
    c: &Connection,
    cfg: &CacheConfig,
    ids: impl Iterator<Item = &'a String>,
    types: &mut HashMap<String, Option<TypeInfo>>,
) -> Result<(), String> {
    let missing: Vec<String> = ids
        .filter(|t| !types.contains_key(*t))
        .cloned()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    if missing.is_empty() {
        return Ok(());
    }
    let trows = entity_rows(c, &missing)?;
    let tedits = edits_of(c, "notetype", &missing)?;
    for id in &missing {
        let info = match trows.get(id) {
            None => None,
            Some(payload) => {
                let es: Vec<StoredEdit<'_>> = tedits
                    .get(id)
                    .map(|v| {
                        v.iter()
                            .map(|e| (e.1.as_str(), e.2, e.3.as_ref()))
                            .collect()
                    })
                    .unwrap_or_default();
                Some(type_info_of(payload, &es, cfg)?)
            }
        };
        types.insert(id.clone(), info);
    }
    Ok(())
}

/// 本 profile 全部笔记类型（含已删除的）物化视图里媒体回收要算的存活引用来源（[NoteTypeMedia]，store/media_gc.rs）。
/// 与 Dart `SrsDbStore.noteTypesById` 物化出的 `templates` / `css` / `mediaAliases` 同一份视图（内置类型的代码默认值取
/// 缓存配置）。
#[cfg(test)]
pub(crate) fn note_type_media(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
) -> Result<NoteTypeMedia, String> {
    let ids = strings(
        c,
        "SELECT srs_idt(id) AS id FROM srs_entities WHERE profile_uid = srs_id(?1) AND kind = 'notetype' ORDER BY rowid",
        &[profile],
    )?;
    let rows = entity_rows(c, &ids)?;
    let edits = edits_of(c, "notetype", &ids)?;
    let mut out = NoteTypeMedia::default();
    for id in &ids {
        let Some(payload) = rows.get(id) else {
            continue;
        };
        let es: Vec<StoredEdit<'_>> = edits
            .get(id)
            .map(|v| {
                v.iter()
                    .map(|e| (e.1.as_str(), e.2, e.3.as_ref()))
                    .collect()
            })
            .unwrap_or_default();
        let builtin = payload["builtin"]
            .as_str()
            .and_then(|k| cfg.builtins.get(k))
            .map_or(Value::Null, |b| b.0.clone());
        let view = registers::note_type_view_of(payload, &es, &builtin)?;
        out.add_view(&view);
    }
    Ok(out)
}

/// 笔记类型给媒体回收的存活引用来源（协议 3 [note_type_media] 与新代 `gen4/cmd/media_gc.rs` 共用）：要扫引用的文本
/// [NoteTypeMedia::texts]，与直接给出名字、不必再扫的 [NoteTypeMedia::names]。
#[derive(Debug, Default)]
pub(crate) struct NoteTypeMedia {
    /// [note_type_view_texts]：模板与 CSS。
    pub(crate) texts: Vec<String>,
    /// [note_type_view_media_names]：媒体别名表的存储名。
    pub(crate) names: BTreeSet<String>,
}

impl NoteTypeMedia {
    /// 并进一份笔记类型物化视图（`registers::note_type_view_of`）。
    pub(crate) fn add_view(&mut self, view: &Value) {
        note_type_view_texts(view, &mut self.texts);
        note_type_view_media_names(view, &mut self.names);
    }
}

/// 一份笔记类型物化视图里直接点名的媒体（[NoteTypeMedia::names]）：媒体别名表（视图键 `ma`，内核已校验成裸文件名，
/// registers.rs `media_aliases`）的存储名。模板 JS 运行时拼出原名、再经别名表解析到这些文件，模板文本里扫不到它们，
/// 不算进存活引用就会被回收删掉（BUG-5950）。
pub(crate) fn note_type_view_media_names(view: &Value, out: &mut BTreeSet<String>) {
    for pair in view["ma"].as_array().into_iter().flatten() {
        if let Some(stored) = pair[1].as_str() {
            out.insert(stored.to_owned());
        }
    }
}

/// 一份笔记类型物化视图里媒体回收要扫的文本（[NoteTypeMedia::texts]）：每个现行模板的正面、背面，再加 CSS。
pub(crate) fn note_type_view_texts(view: &Value, out: &mut Vec<String>) {
    for t in view["ts"].as_array().into_iter().flatten() {
        for side in ["front", "back"] {
            if let Some(s) = t[side].as_str() {
                out.push(s.to_owned());
            }
        }
    }
    if let Some(css) = view["css"].as_str() {
        out.push(css.to_owned());
    }
}

/// 字段表 [fields]（(字段 ID, 值)，[NoteInfo::fields] 的口径）里字段 [id] 的值：同一 ID 后者为准，没有 = 空串。
fn field_of<'a>(fields: &'a [(String, String)], id: &str) -> &'a str {
    fields
        .iter()
        .rev()
        .find(|(k, _)| k == id)
        .map_or("", |(_, v)| v.as_str())
}

/// 笔记缓存行的 `dupe_norm`（srs.db v15）：首字段（笔记类型字段顺序第一个）的 AnkiConnect 查重规范形
/// （`search::dupe_norm`，与 canAddNotes 给候选首字段算的同一个函数）。笔记类型不在 / 没有字段 = 空串
/// （查重只拿非空规范形去比，空串永远不命中）。[fields] 同 [field_of]。
fn dupe_norm_of(fields: &[(String, String)], t: Option<&TypeInfo>) -> String {
    match t.and_then(|t| t.fields.first()) {
        Some((f, _)) => crate::search::dupe_norm(field_of(fields, f)),
        None => String::new(),
    }
}

/// 补算 `dupe_norm IS NULL` 的笔记缓存行（v15 加列后的老行；Dart 缓存修订号 8 的升级步调用）：只物化这些笔记与
/// 它们的笔记类型、只改这一列，不重算整行与卡片（整行重算要读每张卡的血统与日志，十万卡库慢一个量级）。与
/// [flush_notes] 写的值同一个函数（[dupe_norm_of]）。身份记录已不在的行（缓存孤行）写空串。幂等。返回补了几行。
pub(crate) fn backfill_dupe_norms(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
) -> Result<usize, String> {
    let ids = strings(
        c,
        "SELECT srs_idt(id) AS id FROM srs_notes_cache WHERE profile_uid = srs_id(?1) AND dupe_norm IS NULL",
        &[profile],
    )?;
    let mut types: HashMap<String, Option<TypeInfo>> = HashMap::new();
    let mut up = c
        .prepare_cached("UPDATE srs_notes_cache SET dupe_norm = ?1 WHERE id = srs_id(?2)")
        .map_err(sql)?;
    for chunk in ids.chunks(CHUNK) {
        let views = note_infos(c, chunk)?;
        load_types(c, cfg, views.iter().map(|v| &v.note_type), &mut types)?;
        let mut done: HashSet<&str> = HashSet::with_capacity(chunk.len());
        for n in &views {
            let norm = dupe_norm_of(&n.fields, types.get(&n.note_type).and_then(Option::as_ref));
            up.execute(rusqlite::params![norm, n.id]).map_err(sql)?;
            done.insert(n.id.as_str());
        }
        for id in chunk.iter().filter(|id| !done.contains(id.as_str())) {
            up.execute(rusqlite::params!["", id]).map_err(sql)?;
        }
    }
    Ok(ids.len())
}

/// 补算 `source_key IS NULL` 的笔记缓存行（srs.db v25 加列后的老行；Dart 缓存修订号 10 的升级步调用）：只物化这些
/// 笔记、只改这一列，不重算整行与卡片。与 [flush_notes] 写的值同一个来源（[NoteInfo::of] 的 `source_key`）。身份记录
/// 已不在的行（缓存孤行）写空串。幂等。返回补了几行。
pub(crate) fn backfill_source_keys(c: &Connection, profile: &str) -> Result<usize, String> {
    let ids = strings(
        c,
        "SELECT srs_idt(id) AS id FROM srs_notes_cache WHERE profile_uid = srs_id(?1) AND source_key IS NULL",
        &[profile],
    )?;
    let mut up = c
        .prepare_cached("UPDATE srs_notes_cache SET source_key = ?1 WHERE id = srs_id(?2)")
        .map_err(sql)?;
    for chunk in ids.chunks(CHUNK) {
        let views = note_infos(c, chunk)?;
        let mut done: HashSet<&str> = HashSet::with_capacity(chunk.len());
        for n in &views {
            up.execute(rusqlite::params![n.source_key, n.id])
                .map_err(sql)?;
            done.insert(n.id.as_str());
        }
        for id in chunk.iter().filter(|id| !done.contains(id.as_str())) {
            up.execute(rusqlite::params!["", id]).map_err(sql)?;
        }
    }
    Ok(ids.len())
}

/// 补算按制卡标签认得出的出处（Dart 缓存修订号 9 的升级步调用）：出处列为空的笔记缓存行按它自己的 `tags_json`
/// 跑 [source_from_tags]，与写缓存行时的推导同一个函数。只改这两列，不重算整行与卡片。认不出的行原样留空；
/// 幂等（再跑一遍只会重扫仍为空的行、什么也不改）。返回补了几行。
pub(crate) fn backfill_tag_sources(c: &Connection, profile: &str) -> Result<usize, String> {
    let rows: Vec<(String, String)> = {
        let mut st = c
            .prepare_cached(
                "SELECT srs_idt(id), tags_json FROM srs_notes_cache \
                 WHERE profile_uid = srs_id(?1) AND source_kind = '' AND tags_json IS NOT NULL AND tags_json != '[]'",
            )
            .map_err(sql)?;
        let it = st
            .query_map([profile], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql)?;
        it.collect::<Result<_, _>>().map_err(sql)?
    };
    let mut up = c
        .prepare_cached(
            "UPDATE srs_notes_cache SET source_kind = ?1, source_title = ?2 WHERE id = srs_id(?3)",
        )
        .map_err(sql)?;
    let mut filled = 0;
    for (id, json) in rows {
        let tags: Vec<String> = serde_json::from_str(&json).unwrap_or_default();
        if let Some((kind, title)) = source_from_tags(&tags) {
            up.execute(rusqlite::params![kind, title, id])
                .map_err(sql)?;
            filled += 1;
        }
    }
    Ok(filled)
}

/// 一条笔记缓存行里由笔记与它的类型算出来的列，与它应有的卡（[flush_notes] 与协议 4 的 `store/gen4/cache.rs` 共用；
/// 笔记自己带的列直接取 [NoteInfo]）。
pub(crate) struct NoteRow {
    pub(crate) term: String,
    pub(crate) reading: String,
    pub(crate) sort: String,
    pub(crate) tags: String,
    pub(crate) media: String,
    pub(crate) dupe: String,
    pub(crate) anki_id: i64,
    /// 词频名次：笔记上的值，写进这条笔记的每张卡。
    pub(crate) freq: Option<i64>,
    /// (卡 ID, 模板 ID, cloze 序号, 判空)。
    pub(crate) expected: Vec<(String, String, i64, bool)>,
    /// 笔记删了或笔记类型删了 / 不在：它的卡全部隐藏。
    pub(crate) gone: bool,
}

/// 笔记缓存行里由笔记类型派生的列（[note_keys]）：笔记类型只改了这几列读的东西（[CacheSignature::note]）时，协议 4
/// 的缓存层只重算它们（`store/gen4/cache.rs` `refresh_note_keys`），不碰卡行。
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct NoteKeys {
    /// `term_key` / `reading_key`：生效的单词字段 / 读音字段的值按 [card_cache::note_term_key] 归一，没有那个字段 =
    /// 空串。
    pub(crate) term: String,
    pub(crate) reading: String,
    /// `sort_field`：排序字段的值按 [card_cache::sort_field] 归一，没有 = 空串。
    pub(crate) sort: String,
    /// `dupe_norm`：[dupe_norm_of]。
    pub(crate) dupe: String,
}

/// 字段表为 [fields]（[NoteInfo::fields] 的口径，可以只含 [TypeInfo::note_key_fields] 那几个字段）的笔记在类型 [t]
/// 下的 [NoteKeys]。[note_row] 与协议 4 只重算这几列的路径（`store/gen4/cache.rs` `refresh_note_keys`：笔记类型只改了
/// 笔记部分签名、`CACHE_RULES` 9 的就地升级）共用这一个函数。
pub(crate) fn note_keys(fields: &[(String, String)], t: Option<&TypeInfo>) -> NoteKeys {
    let key = |f: Option<&str>| {
        f.map_or_else(String::new, |f| {
            card_cache::note_term_key(field_of(fields, f))
        })
    };
    NoteKeys {
        term: key(t.and_then(|t| t.term_field.as_deref())),
        reading: key(t.and_then(|t| t.reading_field.as_deref())),
        sort: match t.and_then(|t| t.sort_field.as_deref()) {
            Some(f) => card_cache::sort_field(field_of(fields, f)),
            None => String::new(),
        },
        dupe: dupe_norm_of(fields, t),
    }
}

pub(crate) fn note_row(n: &NoteInfo, t: Option<&TypeInfo>) -> Result<NoteRow, String> {
    let NoteKeys {
        term,
        reading,
        sort,
        dupe,
    } = note_keys(&n.fields, t);
    let freq = t
        .and_then(|t| t.freq_field.as_deref())
        .and_then(|f| card_cache::freq_rank(n.field(f)));
    let expected = match t {
        Some(t) => expected_cards(n, t)?,
        None => Vec::new(),
    };
    Ok(NoteRow {
        term,
        reading,
        sort,
        tags: serde_json::to_string(&n.tags).map_err(|e| e.to_string())?,
        media: card_cache::media_refs(n.fields.iter().map(|(_, v)| v.as_str())),
        dupe,
        anki_id: crate::store::schema::anki_numeric_id(&n.id),
        freq,
        expected,
        gone: n.deleted_at.is_some() || t.is_none_or(|t| t.deleted),
    })
}

#[allow(clippy::too_many_arguments)]
fn flush_notes(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    chunk: &[String],
    types: &mut HashMap<String, Option<TypeInfo>>,
    refreshed: &mut HashSet<String>,
    now: i64,
    out: &mut Written,
) -> Result<(), String> {
    let p_views = super::prof::span("cache.notes.views");
    let views = note_infos(c, chunk)?;
    let existing = cards_of_notes(c, chunk)?;
    load_types(c, cfg, views.iter().map(|v| &v.note_type), types)?;
    drop(p_views);
    let p_rows = super::prof::span("cache.notes.rows");
    // 笔记缓存行与应有的卡。
    // (笔记下标, 应有的卡, 笔记已不在, 词频名次)。
    let mut plans: Vec<(usize, Vec<(String, String, i64, bool)>, bool, Option<i64>)> =
        Vec::with_capacity(views.len());
    let mut want: Vec<(String, Option<String>)> = Vec::new();
    let mut note_stmt = c.prepare_cached(NOTE_UPSERT).map_err(sql)?;
    for (k, n) in views.iter().enumerate() {
        let t = types.get(&n.note_type).and_then(Option::as_ref);
        let row = note_row(n, t)?;
        note_stmt
            .execute(rusqlite::params![
                n.id,
                profile,
                n.note_type,
                n.guid,
                n.created_at,
                n.deck,
                n.deleted_at,
                row.term,
                row.reading,
                row.sort,
                row.tags,
                n.pending,
                now,
                row.media,
                n.source_kind,
                n.source_title,
                row.anki_id,
                row.dupe,
                n.source_key,
            ])
            .map_err(sql)?;
        out.notes.push(n.id.clone());
        for e in &row.expected {
            want.push((e.0.clone(), n.deck.clone()));
        }
        plans.push((k, row.expected, row.gone, row.freq));
    }
    // 不再应有的旧卡删行：缓存是事件的纯函数，增量刷新与 [rebuild] 必须得到同一张表（删除前的 Dart 增量路径
    // 把它们留成 hidden=1、重建又不写，两条路径的结果取决于这台机器重建过没有，更改笔记类型的预演会因此
    // 多 / 少继承一张旧卡的历史）。
    let mut gone_cards: Vec<String> = Vec::new();
    for (k, expected, _, _) in &plans {
        for card in existing.get(&views[*k].id).into_iter().flatten() {
            if !expected.iter().any(|e| &e.0 == card) {
                gone_cards.push(card.clone());
            }
        }
    }
    delete_cards(c, &gone_cards)?;
    out.removed.extend(gone_cards);
    drop(p_rows);
    let materials = card_materials(c, cfg, &want)?;
    let _p_cards = super::prof::span("cache.notes.card_rows");
    let mut card_stmt = c.prepare_cached(CARD_UPSERT).map_err(sql)?;
    for (k, expected, gone, freq) in &plans {
        let n = &views[*k];
        for (card, tpl, ord, empty) in expected {
            let m = materials.get(card).ok_or("card material missing")?;
            write_card(
                &mut card_stmt,
                profile,
                card,
                &n.id,
                tpl,
                *ord,
                n.created_at,
                *gone || *empty,
                *freq,
                m,
            )?;
            out.cards.push(card.clone());
            refreshed.insert(card.clone());
        }
    }
    Ok(())
}

// ---------------------------------------------------------------- 卡

/// 一张卡的缓存行原料：继承后的标志与卡片历史内核算出的当前状态。
pub(crate) struct Material {
    flags: Value,
    state: history::State,
}

impl Material {
    /// 继承后的标志 + 血统上全部日志（落库形态）→ 原料（[card_materials] 与协议 4 的 `store/gen4/cache.rs` 共用）。
    pub(crate) fn of(flags: Value, logs: &[history::StoredLog<'_>]) -> Result<Material, String> {
        Ok(Material {
            flags,
            state: history::state_from_stored(logs)?,
        })
    }
}

/// 卡片缓存行里由原料算出来的列（[write_card] 与协议 4 的 `store/gen4/cache.rs` 共用；卡 / 笔记 / 模板 / 序号 /
/// 可见性 / 笔记创建时刻 / 词频名次由调用方给）。
pub(crate) struct CardRow<'m> {
    pub(crate) flags: CardFlags<'m>,
    pub(crate) queue: &'static str,
    pub(crate) state: &'m history::State,
}

/// 卡片缓存行里只由血统上的标志寄存器定的列（与日志无关，[CARD_FLAG_KEYS]）。
#[derive(PartialEq)]
pub(crate) struct CardFlags<'m> {
    pub(crate) deck: &'m str,
    pub(crate) suspended: bool,
    pub(crate) buried_until_day: Option<i64>,
    pub(crate) flag: i64,
    pub(crate) new_position: Option<i64>,
}

/// [CardFlags] 读的卡片修改键（`registers::card_flags`）：只写了这几个键的卡，排程状态、统计行与归属组都不变。
pub(crate) const CARD_FLAG_KEYS: [&str; 5] = ["deck", "suspended", "buried", "flag", "newPos"];

impl<'m> CardFlags<'m> {
    /// [f] 是继承后的标志（`registers::card_lineage_flags` 的第二项）。
    pub(crate) fn of(f: &'m Value) -> Result<CardFlags<'m>, String> {
        Ok(CardFlags {
            deck: f["dk"].as_str().ok_or("flags: deck missing")?,
            suspended: f["su"] == Value::Bool(true),
            buried_until_day: f["bu"].as_i64(),
            flag: f["fl"].as_i64().unwrap_or(0),
            new_position: f["np"].as_i64(),
        })
    }
}

pub(crate) fn card_row(m: &Material) -> Result<CardRow<'_>, String> {
    Ok(CardRow {
        flags: CardFlags::of(&m.flags)?,
        queue: QUEUES.get(m.state.queue as usize).ok_or("bad queue")?,
        state: &m.state,
    })
}

/// 一组卡（卡 ID, 笔记首选牌组）的血统、标志与当前状态：血统的修改记录按轮读（每轮把新发现的前身一起读，
/// 只看前身键、不看值，多读不少读），血统与标志整组一次寄存器内核，日志在写连接上直读。
fn card_materials(
    c: &Connection,
    cfg: &CacheConfig,
    want: &[(String, Option<String>)],
) -> Result<HashMap<String, Material>, String> {
    let p_lineages = super::prof::span("cache.material.lineages");
    let lineages = lineages(c, cfg, want)?;
    drop(p_lineages);
    let groups: Vec<Vec<String>> = lineages.iter().map(|l| l.0.clone()).collect();
    let p_logs = super::prof::span("cache.material.logs");
    let logs = logs_of(c, &groups)?;
    drop(p_logs);
    let _p_state = super::prof::span("cache.material.state");
    let empty: Vec<LogRow> = Vec::new();
    let mut out = HashMap::with_capacity(want.len());
    for ((card, _), (lineage, flags)) in want.iter().zip(lineages) {
        let mut stored: Vec<crate::history::StoredLog<'_>> = Vec::new();
        for id in &lineage {
            for (j, s, cols, order_id) in logs.get(id).unwrap_or(&empty) {
                stored.push((j, *s, cols.as_ref(), order_id.as_deref()));
            }
        }
        out.insert(card.clone(), Material::of(flags, &stored)?);
    }
    Ok(out)
}

/// 一组卡各自的血统（自己在前、再按广度优先列出全部前身，防环、最多 256 张），与输入同序。与 [lineages]
/// 同一条规则（`registers::card_lineage_flags`），但只读前身链接那几条修改记录（血统只看 `historyFrom/<前身>`
/// 寄存器，每个键的值与别的键无关）：优化器 / RWKV 取数、卡片历史按卡 id 调，血统在内核里解析
/// （以前 Dart 先把整条血统的全部修改记录预读回 UI isolate 再交给内核，十万张卡上百次往返）。
/// gen4 迁移诊断也用本函数从旧库重放，必须在非测试构建中可用。
pub(crate) fn lineage_ids(c: &Connection, cards: &[String]) -> Result<Vec<Vec<String>>, String> {
    if cards.is_empty() {
        return Ok(Vec::new());
    }
    let mut edits: BTreeMap<String, Vec<(String, Option<i64>, Option<registers::EditCols>)>> =
        BTreeMap::new();
    let mut next: BTreeSet<String> = cards.iter().cloned().collect();
    for _ in 0..256 {
        if next.is_empty() {
            break;
        }
        let ids: Vec<String> = next.iter().cloned().collect();
        let mut preds: BTreeSet<String> = BTreeSet::new();
        for id in &ids {
            edits.entry(id.clone()).or_default();
        }
        for chunk in ids.chunks(400) {
            let q = format!(
                "SELECT srs_idt(f.entity_id) AS entity_id, f.field_key, e.server_time, {} FROM srs_field_edits f \
                 LEFT JOIN srs_event_local e ON e.event_id = f.id \
                 WHERE f.entity_kind = 'card' AND f.entity_id IN ({}) AND substr(f.field_key, 1, 12) = 'historyFrom/'",
                super::slim::EDIT_READ,
                marks(chunk.len())
            );
            let mut stmt = c.prepare_cached(&q).map_err(sql)?;
            let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
            while let Some(r) = it.next().map_err(sql)? {
                let id: String = r.get(0).map_err(sql)?;
                let key: String = r.get(1).map_err(sql)?;
                if let Some(p) = key.strip_prefix(HISTORY_FROM) {
                    if !edits.contains_key(p) {
                        preds.insert(p.to_owned());
                    }
                }
                let (j, cols) = super::slim::edit_row(r, 3).map_err(sql)?;
                edits
                    .entry(id)
                    .or_default()
                    .push((j, r.get(2).map_err(sql)?, cols));
            }
        }
        next = preds;
    }
    let all: Vec<(String, Vec<StoredEdit<'_>>)> = edits
        .iter()
        .map(|(id, es)| {
            (
                id.clone(),
                es.iter()
                    .map(|(j, s, c)| (j.as_str(), *s, c.as_ref()))
                    .collect(),
            )
        })
        .collect();
    let want: Vec<(String, Option<String>, String)> = cards
        .iter()
        .map(|id| (id.clone(), None, String::new()))
        .collect();
    Ok(registers::card_lineage_flags(&all, &want)?
        .into_iter()
        .map(|(l, _)| l)
        .collect())
}

/// 每个要的卡的 (血统：自己在前、再按广度优先列出全部前身, 继承后的标志 JSON)，与输入同序。
fn lineages(
    c: &Connection,
    cfg: &CacheConfig,
    want: &[(String, Option<String>)],
) -> Result<Vec<(Vec<String>, Value)>, String> {
    if want.is_empty() {
        return Ok(Vec::new());
    }
    let mut edits: BTreeMap<String, Vec<EditRow>> = BTreeMap::new();
    let mut next: BTreeSet<String> = want.iter().map(|w| w.0.clone()).collect();
    for _ in 0..256 {
        if next.is_empty() {
            break;
        }
        let ids: Vec<String> = next.iter().cloned().collect();
        let mut got = edits_of(c, "card", &ids)?;
        let mut preds: BTreeSet<String> = BTreeSet::new();
        for id in &ids {
            let es = got.remove(id).unwrap_or_default();
            for (key, _, _, _) in &es {
                if let Some(p) = key.strip_prefix(HISTORY_FROM) {
                    if !edits.contains_key(p) && !ids.iter().any(|x| x == p) {
                        preds.insert(p.to_owned());
                    }
                }
            }
            edits.insert(id.clone(), es);
        }
        next = preds;
    }
    let cards: Vec<(String, Vec<StoredEdit<'_>>)> = edits
        .iter()
        .map(|(id, es)| {
            (
                id.clone(),
                es.iter()
                    .map(|e| (e.1.as_str(), e.2, e.3.as_ref()))
                    .collect(),
            )
        })
        .collect();
    let want3: Vec<(String, Option<String>, String)> = want
        .iter()
        .map(|(id, deck)| (id.clone(), deck.clone(), cfg.default_deck.clone()))
        .collect();
    registers::card_lineage_flags(&cards, &want3)
}

/// 「只有卡片事件变了」的一块卡：已有缓存行的模板 / 序号 / 可见性不变，标志与状态按血统重算。还没有缓存行的
/// 卡跳过（日志先于笔记到达：笔记到时一起生成）。
fn flush_cards(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    chunk: &[String],
    out: &mut Written,
) -> Result<(), String> {
    struct Row {
        id: String,
        note: String,
        template: String,
        ord: i64,
        hidden: bool,
        note_created: i64,
        freq: Option<i64>,
    }
    let q = format!(
        "SELECT srs_idt(id) AS id, srs_idt(note_id) AS note_id, srs_idt(template_id) AS template_id, cloze_ord, hidden, note_created_at, freq_rank FROM srs_cards_cache \
         WHERE id IN ({})",
        marks(chunk.len())
    );
    let mut stmt = c.prepare_cached(&q).map_err(sql)?;
    let mut rows: HashMap<String, Row> = HashMap::new();
    let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
    while let Some(r) = it.next().map_err(sql)? {
        let id: String = r.get(0).map_err(sql)?;
        rows.insert(
            id.clone(),
            Row {
                id,
                note: r.get(1).map_err(sql)?,
                template: r.get(2).map_err(sql)?,
                ord: r.get(3).map_err(sql)?,
                hidden: r.get::<_, i64>(4).map_err(sql)? != 0,
                note_created: r.get(5).map_err(sql)?,
                freq: r.get(6).map_err(sql)?,
            },
        );
    }
    drop(it);
    if rows.is_empty() {
        return Ok(());
    }
    let note_ids: Vec<String> = rows
        .values()
        .map(|r| r.note.clone())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    let mut notes: HashMap<String, (Option<String>, i64)> = HashMap::new();
    for ids in note_ids.chunks(500) {
        let q = format!(
            "SELECT srs_idt(id) AS id, srs_idt(deck_id) AS deck_id, created_at FROM srs_notes_cache WHERE id IN ({})",
            marks(ids.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(ids.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            notes.insert(
                r.get(0).map_err(sql)?,
                (r.get(1).map_err(sql)?, r.get(2).map_err(sql)?),
            );
        }
    }
    let ordered: Vec<&Row> = chunk.iter().filter_map(|id| rows.get(id)).collect();
    let want: Vec<(String, Option<String>)> = ordered
        .iter()
        .map(|r| (r.id.clone(), notes.get(&r.note).and_then(|n| n.0.clone())))
        .collect();
    let materials = card_materials(c, cfg, &want)?;
    let mut card_stmt = c.prepare_cached(CARD_UPSERT).map_err(sql)?;
    for r in ordered {
        let created = notes.get(&r.note).map_or(r.note_created, |n| n.1);
        let m = materials.get(&r.id).ok_or("card material missing")?;
        // 名次由笔记派生：只有卡片事件变了时沿用缓存里的值（笔记变了走 [flush_notes] 重算）。
        write_card(
            &mut card_stmt,
            profile,
            &r.id,
            &r.note,
            &r.template,
            r.ord,
            created,
            r.hidden,
            r.freq,
            m,
        )?;
        out.cards.push(r.id.clone());
    }
    Ok(())
}

const QUEUES: [&str; 4] = ["new", "learning", "review", "relearning"];

#[allow(clippy::too_many_arguments)]
fn write_card(
    stmt: &mut rusqlite::CachedStatement<'_>,
    profile: &str,
    card: &str,
    note: &str,
    template: &str,
    ord: i64,
    note_created: i64,
    hidden: bool,
    freq_rank: Option<i64>,
    m: &Material,
) -> Result<(), String> {
    let r = card_row(m)?;
    let s = r.state;
    stmt.execute(rusqlite::params![
        card,
        profile,
        note,
        template,
        ord,
        r.flags.deck,
        r.flags.suspended,
        r.flags.buried_until_day,
        r.flags.flag,
        hidden,
        r.queue,
        s.due_day,
        s.due_at,
        s.scheduled_days,
        s.reps,
        s.lapses,
        s.memory.map(|m| m.0),
        s.memory.map(|m| m.1),
        s.last_reviewed_at,
        s.last_log_id,
        s.scheduler,
        note_created,
        r.flags.new_position,
        freq_rank,
        crate::store::schema::anki_numeric_id(card),
    ])
    .map_err(sql)?;
    Ok(())
}

fn delete_cards(c: &Connection, ids: &[String]) -> Result<(), String> {
    for chunk in ids.chunks(500) {
        let q = format!(
            "DELETE FROM srs_cards_cache WHERE id IN ({})",
            marks(chunk.len())
        );
        c.prepare_cached(&q)
            .map_err(sql)?
            .execute(params_from_iter(chunk.iter()))
            .map_err(sql)?;
    }
    Ok(())
}

const NOTE_UPSERT: &str = "INSERT INTO srs_notes_cache (id, profile_uid, note_type_id, guid, created_at, deck_id, \
     deleted_at, term_key, reading_key, sort_field, tags_json, pending_decision, updated_at, media_refs, source_kind, \
     source_title, anki_id, dupe_norm, source_key) \
     VALUES (srs_id(?1), srs_id(?2), srs_id(?3), ?4, ?5, srs_id(?6), ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19) ON CONFLICT(id) DO UPDATE SET \
     profile_uid = excluded.profile_uid, note_type_id = excluded.note_type_id, guid = excluded.guid, \
     created_at = excluded.created_at, deck_id = excluded.deck_id, deleted_at = excluded.deleted_at, \
     term_key = excluded.term_key, reading_key = excluded.reading_key, sort_field = excluded.sort_field, \
     tags_json = excluded.tags_json, pending_decision = excluded.pending_decision, \
     updated_at = excluded.updated_at, media_refs = excluded.media_refs, source_kind = excluded.source_kind, \
     source_title = excluded.source_title, anki_id = excluded.anki_id, dupe_norm = excluded.dupe_norm, \
     source_key = excluded.source_key";

const CARD_UPSERT: &str = "INSERT INTO srs_cards_cache (id, profile_uid, note_id, template_id, cloze_ord, deck_id, \
     suspended, buried_until_day, flag, hidden, queue, due_day, due_at, scheduled_days, reps, lapses, stability, \
     difficulty, last_reviewed_at, last_log_id, scheduler, note_created_at, new_position, freq_rank, anki_id) \
     VALUES (srs_id(?1), srs_id(?2), srs_id(?3), srs_id(?4), ?5, srs_id(?6), ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, srs_id(?20), ?21, ?22, ?23, \
     ?24, ?25) \
     ON CONFLICT(id) DO UPDATE SET profile_uid = excluded.profile_uid, note_id = excluded.note_id, \
     template_id = excluded.template_id, cloze_ord = excluded.cloze_ord, deck_id = excluded.deck_id, \
     suspended = excluded.suspended, buried_until_day = excluded.buried_until_day, flag = excluded.flag, \
     hidden = excluded.hidden, queue = excluded.queue, due_day = excluded.due_day, due_at = excluded.due_at, \
     scheduled_days = excluded.scheduled_days, reps = excluded.reps, lapses = excluded.lapses, \
     stability = excluded.stability, difficulty = excluded.difficulty, last_reviewed_at = excluded.last_reviewed_at, \
     last_log_id = excluded.last_log_id, scheduler = excluded.scheduler, note_created_at = excluded.note_created_at, \
     new_position = excluded.new_position, freq_rank = excluded.freq_rank, anki_id = excluded.anki_id";

// ---------------------------------------------------------------- 有效复习投影

/// 「前身卡 → 后继卡」链接：卡的 `historyFrom/<前身>` 修改记录（不看值：链接是超集，真正的血统按修改记录的
/// 生效值另算）。从种子卡按需查——后继按 `field_key`（v119 的部分覆盖索引 `idx_srs_field_edits_history_from`）、
/// 前身按 `entity_id`（`idx_srs_field_edits_entity`）——只查走到的卡；查过的卡记下，一次刷新里卡片闭包与投影
/// 连通分量共用。[Links::load_all] 一次读完全库（全量重建投影用，结果与逐卡查相同）。
#[derive(Default)]
pub(crate) struct Links {
    /// 查过后继的卡 → 它的后继（可为空；同一链接有几条修改记录就出现几次）。
    succ: HashMap<String, Vec<String>>,
    /// 查过前身的卡 → 它的前身。
    pred: HashMap<String, Vec<String>>,
    /// 全库已读完：没记下的卡就是没有链接。
    complete: bool,
}

impl Links {
    pub(crate) fn load_all(c: &Connection) -> Result<Links, String> {
        let mut stmt = c
            .prepare_cached(
                "SELECT srs_idt(entity_id) AS entity_id, field_key FROM srs_field_edits \
                 WHERE substr(field_key, 1, 12) = 'historyFrom/' AND +entity_kind = 'card'",
            )
            .map_err(sql)?;
        let mut out = Links {
            complete: true,
            ..Links::default()
        };
        let mut it = stmt.query([]).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            let succ: String = r.get(0).map_err(sql)?;
            let key: String = r.get(1).map_err(sql)?;
            out.add(key[HISTORY_FROM.len()..].to_owned(), succ);
        }
        Ok(out)
    }

    fn add(&mut self, pred: String, succ: String) {
        self.pred
            .entry(succ.clone())
            .or_default()
            .push(pred.clone());
        self.succ.entry(pred).or_default().push(succ);
    }

    /// 补查 [ids] 里还没查过后继的卡。
    fn load_successors(&mut self, c: &Connection, ids: &[&String]) -> Result<(), String> {
        if self.complete {
            return Ok(());
        }
        let want: Vec<String> = ids
            .iter()
            .filter(|id| !self.succ.contains_key(**id))
            .map(|id| format!("{HISTORY_FROM}{id}"))
            .collect();
        for chunk in want.chunks(500) {
            let q = format!(
                "SELECT srs_idt(entity_id) AS entity_id, field_key FROM srs_field_edits WHERE field_key IN ({}) \
                 AND substr(field_key, 1, 12) = 'historyFrom/' AND +entity_kind = 'card'",
                plain_marks(chunk.len())
            );
            let mut stmt = c.prepare_cached(&q).map_err(sql)?;
            let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
            while let Some(r) = it.next().map_err(sql)? {
                let succ: String = r.get(0).map_err(sql)?;
                let key: String = r.get(1).map_err(sql)?;
                self.succ
                    .entry(key[HISTORY_FROM.len()..].to_owned())
                    .or_default()
                    .push(succ);
            }
            for k in chunk {
                self.succ
                    .entry(k[HISTORY_FROM.len()..].to_owned())
                    .or_default();
            }
        }
        Ok(())
    }

    /// 补查 [ids] 里还没查过前身的卡。
    fn load_predecessors(&mut self, c: &Connection, ids: &[&String]) -> Result<(), String> {
        if self.complete {
            return Ok(());
        }
        let want: Vec<&String> = ids
            .iter()
            .copied()
            .filter(|id| !self.pred.contains_key(*id))
            .collect();
        for chunk in want.chunks(500) {
            let q = format!(
                "SELECT srs_idt(entity_id) AS entity_id, field_key FROM srs_field_edits WHERE entity_kind = 'card' AND entity_id IN ({}) \
                 AND substr(field_key, 1, 12) = 'historyFrom/'",
                marks(chunk.len())
            );
            let mut stmt = c.prepare_cached(&q).map_err(sql)?;
            let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
            while let Some(r) = it.next().map_err(sql)? {
                let succ: String = r.get(0).map_err(sql)?;
                let key: String = r.get(1).map_err(sql)?;
                self.pred
                    .entry(succ)
                    .or_default()
                    .push(key[HISTORY_FROM.len()..].to_owned());
            }
            for id in chunk {
                self.pred.entry((*id).clone()).or_default();
            }
        }
        Ok(())
    }

    fn successors(&self, id: &str) -> &[String] {
        self.succ.get(id).map_or(&[], Vec::as_slice)
    }

    fn predecessors(&self, id: &str) -> &[String] {
        self.pred.get(id).map_or(&[], Vec::as_slice)
    }
}

/// [seeds] 与沿后继链接能走到的全部卡（广度优先，每一层一次批量查询）。
fn successor_closure(
    c: &Connection,
    links: &mut Links,
    seeds: impl IntoIterator<Item = String>,
) -> Result<BTreeSet<String>, String> {
    let mut closure: BTreeSet<String> = BTreeSet::new();
    let mut frontier: Vec<String> = seeds
        .into_iter()
        .filter(|s| closure.insert(s.clone()))
        .collect();
    while !frontier.is_empty() {
        links.load_successors(c, &frontier.iter().collect::<Vec<_>>())?;
        let mut next = Vec::new();
        for id in &frontier {
            for s in links.successors(id) {
                if closure.insert(s.clone()) {
                    next.push(s.clone());
                }
            }
        }
        frontier = next;
    }
    Ok(closure)
}

/// [seeds] 与沿后继链接能走到的全部卡（收尾按块刷新时补刷后继用，transport.rs `settle_refreshed_cards`）。
pub(crate) fn successors_of(
    c: &Connection,
    seeds: &BTreeSet<String>,
) -> Result<BTreeSet<String>, String> {
    successor_closure(c, &mut Links::default(), seeds.iter().cloned())
}

/// [seeds] 所在的「前身 ↔ 后继」连通分量（沿链接双向扩，广度优先、每一层两次批量查询）；返回里的每张卡前身 /
/// 后继都已查过（[Links::successors] / [Links::predecessors] 可直接用）。
fn link_family(
    c: &Connection,
    links: &mut Links,
    seeds: &BTreeSet<String>,
) -> Result<HashSet<String>, String> {
    let mut family: HashSet<String> = seeds.iter().cloned().collect();
    let mut frontier: Vec<String> = seeds.iter().cloned().collect();
    while !frontier.is_empty() {
        let refs: Vec<&String> = frontier.iter().collect();
        links.load_successors(c, &refs)?;
        links.load_predecessors(c, &refs)?;
        let mut next = Vec::new();
        for id in &frontier {
            for n in links.successors(id).iter().chain(links.predecessors(id)) {
                if family.insert(n.clone()) {
                    next.push(n.clone());
                }
            }
        }
        frontier = next;
    }
    Ok(family)
}

/// 有效复习投影（`srs_stat_reviews`）：[seeds] 所在的「前身 ↔ 后继」连通分量整份重算。归属：卡自己可见 → 归
/// 自己；否则归继承它历史的可见卡中 id 最小的；都不可见 → 归后代里的链尾中 id 最小的；没有后代 → 归自己。
///
/// 同一条 Anki revlog 导入到两张**没有血统链接**的卡上（BUG-4254：删光重导时笔记按来源类型恢复，旧卡隐藏、新卡
/// 可见，日志 ID 由卡派生而各有一份）时，两个归属组各投影一份，统计算两遍。所以 [expand] 时再把「有同一 Anki
/// 复习时刻日志的卡」（[anki_partners]）及其连通分量一起重算（到不动点，结果与刷新顺序无关），投影后按
/// [history::AnkiEvent] 只留一份（[anki_duplicate_log_ids]）。全量重建（`all_stats`）的种子已是全部有日志的卡，不必扩。
fn refresh_stats(
    c: &Connection,
    profile: &str,
    cfg: &CacheConfig,
    links: &mut Links,
    seeds: &BTreeSet<String>,
    expand: bool,
    projection: Projection<'_>,
) -> Result<(), String> {
    let p_family = super::prof::span("cache.stats.family");
    // 连通分量：沿链接双向扩（链接表是超集；真正的血统下面按修改记录的生效值算）。
    let mut family = link_family(c, links, seeds)?;
    if expand {
        loop {
            let partners = anki_partners(c, profile, &family)?;
            if partners.iter().all(|p| family.contains(p)) {
                break;
            }
            let grown: BTreeSet<String> = family.iter().cloned().chain(partners).collect();
            family = link_family(c, links, &grown)?;
        }
    }
    drop(p_family);
    let p_owners = super::prof::span("cache.stats.owners");
    let ids = sorted_ids(&family);
    let mut visible: HashSet<String> = HashSet::new();
    // 有缓存行的卡所属的笔记（隐藏的也有）；没有缓存行的卡（例如笔记换了类型后不再属于它的旧卡）认不出笔记。
    let mut note_of: HashMap<String, String> = HashMap::new();
    for chunk in ids.chunks(500) {
        let q = format!(
            "SELECT srs_idt(id) AS id, srs_idt(note_id) AS note_id, hidden FROM srs_cards_cache WHERE id IN ({})",
            marks(chunk.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            let id: String = r.get(0).map_err(sql)?;
            let hidden: bool = r.get(2).map_err(sql)?;
            note_of.insert(id.clone(), r.get(1).map_err(sql)?);
            if !hidden {
                visible.insert(id);
            }
        }
    }
    // 真后代：p 在 X 的血统里（X ≠ p）。只有带链接的卡才可能有前身 / 后代。
    let linked: Vec<String> = ids
        .iter()
        .filter(|c| !links.successors(c).is_empty() || !links.predecessors(c).is_empty())
        .cloned()
        .collect();
    let mut descendants: HashMap<String, BTreeSet<String>> = HashMap::new();
    for chunk in linked.chunks(CHUNK) {
        let want: Vec<(String, Option<String>)> =
            chunk.iter().map(|id| (id.clone(), None)).collect();
        for (k, (lineage, _)) in lineages(c, cfg, &want)?.into_iter().enumerate() {
            add_descendants(&chunk[k], lineage, &mut descendants);
        }
    }
    let (order, groups) = ordered_stat_groups(&ids, &visible, &descendants, projection.canonical);
    drop(p_owners);
    let p_delete = super::prof::span("cache.stats.delete");
    let family: Vec<&String> = family.iter().collect();
    for chunk in family.chunks(500) {
        let q = format!(
            "DELETE FROM srs_stat_reviews WHERE card_id IN ({})",
            marks(chunk.len())
        );
        c.prepare_cached(&q)
            .map_err(sql)?
            .execute(params_from_iter(chunk.iter()))
            .map_err(sql)?;
    }
    drop(p_delete);
    let mut ins = c
        .prepare_cached(
            "INSERT INTO srs_stat_reviews (log_id, profile_uid, card_id, occurred_at, utc_offset_min, rating, kind, \
             duration_ms, prev_due_day, maturity_delta) VALUES (srs_id(?1), srs_id(?2), srs_id(?3), ?4, ?5, ?6, ?7, ?8, ?9, ?10) \
             ON CONFLICT(log_id) DO UPDATE SET profile_uid = excluded.profile_uid, card_id = excluded.card_id, \
             occurred_at = excluded.occurred_at, utc_offset_min = excluded.utc_offset_min, rating = excluded.rating, \
             kind = excluded.kind, duration_ms = excluded.duration_ms, prev_due_day = excluded.prev_due_day, \
             maturity_delta = excluded.maturity_delta",
        )
        .map_err(sql)?;
    let empty: Vec<LogRow> = Vec::new();
    // 按归属卡分批边算边插（全量重建时分量就是整个 profile，不把全部投影行攒进内存）；去重只需要 Anki 行的
    // 轻量键（事件、归属卡在 [order] 里的下标、日志 ID），插完再删掉落选的副本。
    let mut anki_keys: Vec<AnkiStatKey> = Vec::new();
    for (base, owners) in order.chunks(500).enumerate().map(|(k, o)| (k * 500, o)) {
        let batch: Vec<Vec<String>> = owners.iter().map(|o| groups[o].clone()).collect();
        let p_logs = super::prof::span("cache.stats.logs");
        let logs = logs_of(c, &batch)?;
        drop(p_logs);
        let _p_rows = super::prof::span("cache.stats.rows");
        for (k, (o, g)) in owners.iter().zip(&batch).enumerate() {
            let mut stored: Vec<crate::history::StoredLog<'_>> = Vec::new();
            for id in g {
                for (j, s, cols, order_id) in logs.get(id).unwrap_or(&empty) {
                    stored.push((j, *s, cols.as_ref(), order_id.as_deref()));
                }
            }
            for r in history::stats_from_stored(&stored)? {
                ins.execute(rusqlite::params![
                    r.log_id,
                    profile,
                    o,
                    r.occurred_at,
                    r.utc_off,
                    r.rating,
                    r.kind,
                    r.dur,
                    r.prev_due_day,
                    r.maturity_delta,
                ])
                .map_err(sql)?;
                if let Some(event) = r.anki_event {
                    anki_keys.push(AnkiStatKey {
                        event,
                        owner: base + k,
                        log_id: r.log_id,
                        order_id: r.order_id,
                    });
                }
            }
        }
    }
    let pairs = anki_duplicate_pairs(&anki_keys, &order, &visible, &note_of);
    if let Some(probe) = projection.probe {
        probe.record(&anki_keys, &order, &pairs);
    }
    let losers: Vec<String> = pairs
        .iter()
        .map(|&(lose, _)| anki_keys[lose].log_id.clone())
        .collect();
    for chunk in losers.chunks(500) {
        let q = format!(
            "DELETE FROM srs_stat_reviews WHERE log_id IN ({})",
            marks(chunk.len())
        );
        c.prepare_cached(&q)
            .map_err(sql)?
            .execute(params_from_iter(chunk.iter()))
            .map_err(sql)?;
    }
    Ok(())
}

/// 一组卡按 UTF-16 序排好（[stat_groups] 的输入顺序）。
pub(crate) fn sorted_ids<'a>(family: impl IntoIterator<Item = &'a String>) -> Vec<String> {
    let mut ids: Vec<String> = family.into_iter().cloned().collect();
    ids.sort_by(|a, b| cmp_utf16(a, b));
    ids
}

/// 把 [card] 的血统（自己在前）记进「前身 → 真后代」表：p 在 X 的血统里（X ≠ p）。
pub(crate) fn add_descendants(
    card: &str,
    lineage: Vec<String>,
    descendants: &mut HashMap<String, BTreeSet<String>>,
) {
    for p in lineage.into_iter().skip(1) {
        descendants.entry(p).or_default().insert(card.to_owned());
    }
}

/// 有效复习投影的归属组（[refresh_stats] 与协议 4 的 `store/gen4/cache.rs` 共用）：[ids] 是一个「前身 ↔ 后继」连通
/// 分量（按 [sorted_ids] 排好）。归属：卡自己可见 → 归自己；否则归继承它历史的可见卡中 id 最小的；都不可见 → 归
/// 后代里的链尾中 id 最小的；没有后代 → 归自己。返回 (归属卡按首次出现的顺序, 归属卡 → 组：归属卡在前、再按 id 序
/// 列出归它的卡)。
pub(crate) fn stat_groups(
    ids: &[String],
    visible: &HashSet<String>,
    descendants: &HashMap<String, BTreeSet<String>>,
) -> (Vec<String>, HashMap<String, Vec<String>>) {
    ordered_stat_groups(ids, visible, descendants, None)
}

fn ordered_stat_groups(
    ids: &[String],
    visible: &HashSet<String>,
    descendants: &HashMap<String, BTreeSet<String>>,
    canonical: Option<&dyn Fn(&str) -> String>,
) -> (Vec<String>, HashMap<String, Vec<String>>) {
    let sorted = |xs: Vec<&String>| -> Option<String> {
        // 带盐 ID 和规范 ID 的字典序可能相反。只在有多个候选时算规范键，
        // 并列再按原值排，防止两个别名导致顺序不确定。
        if let (Some(key), true) = (canonical, xs.len() > 1) {
            return xs
                .into_iter()
                .map(|x| (key(x), x))
                .min_by(|a, b| cmp_utf16(&a.0, &b.0).then_with(|| cmp_utf16(a.1, b.1)))
                .map(|(_, x)| x.clone());
        }
        xs.into_iter().min_by(|a, b| cmp_utf16(a, b)).cloned()
    };
    let mut terminal = HashMap::<&String, bool>::new();
    let mut owner_of = |id: &String| -> String {
        if visible.contains(id) {
            return id.clone();
        }
        let Some(d) = descendants.get(id).filter(|d| !d.is_empty()) else {
            return id.clone();
        };
        if let Some(o) = sorted(d.iter().filter(|x| visible.contains(*x)).collect()) {
            return o;
        }
        if let Some(o) = sorted(
            d.iter()
                .filter(|x| descendants.get(*x).is_none_or(BTreeSet::is_empty))
                .collect(),
        ) {
            return o;
        }
        // 无可见后代也没有链尾：找没有出边的环。真后代表不含自己，
        // 但环上每张卡都应在同一批候选里选代表，否则 A 和 B 会互选。
        let in_terminal_cycle = |x: &String| {
            descendants.get(x).is_some_and(|next| {
                !next.is_empty()
                    && next
                        .iter()
                        .all(|y| descendants.get(y).is_some_and(|back| back.contains(x)))
            })
        };
        let mut candidates: Vec<&String> = d
            .iter()
            .filter(|x| *terminal.entry(*x).or_insert_with(|| in_terminal_cycle(x)))
            .collect();
        if in_terminal_cycle(id) {
            candidates.push(id);
        }
        // 血统遍历有 256 张的上限，截短的后代表未必能证明哪个环没有出边。
        sorted(candidates).unwrap_or_else(|| id.clone())
    };
    let mut order: Vec<String> = Vec::new();
    let mut groups: HashMap<String, Vec<String>> = HashMap::new();
    for id in ids {
        let o = owner_of(id);
        let g = groups.entry(o.clone()).or_insert_with(|| {
            order.push(o.clone());
            Vec::new()
        });
        // 仅在遍历到源卡时加入一次。预填归属卡会让同一条日志同时进入两组，
        // 去重时被当成自己的副本删除（BUG-6222）。
        if *id == o {
            g.insert(0, id.clone());
        } else {
            g.push(id.clone());
        }
    }
    (order, groups)
}

/// [refresh_stats] 去重用的一条 Anki 投影行的轻量键：事件身份、归属卡（在归属组顺序里的下标）、日志 ID。
pub(crate) struct AnkiStatKey {
    pub(crate) event: history::AnkiEvent,
    pub(crate) owner: usize,
    pub(crate) log_id: String,
    pub(crate) order_id: Option<String>,
}

/// [cards] 上 Anki 导入日志的时刻（导入日志的发生时刻 = revlog id）在本 profile 里出现过的全部卡（含 [cards] 自己）。
/// 只按落库列粗筛（走 `idx_srs_review_logs_profile_kind_time`），是否同一事件由 [anki_duplicate_log_ids] 判。
fn anki_partners(
    c: &Connection,
    profile: &str,
    cards: &HashSet<String>,
) -> Result<BTreeSet<String>, String> {
    let cards: Vec<&String> = cards.iter().collect();
    let mut times: BTreeSet<i64> = BTreeSet::new();
    for chunk in cards.chunks(500) {
        let q = format!(
            "SELECT DISTINCT occurred_at FROM srs_review_logs WHERE origin = 'anki' \
             AND kind IN ('review', 'manual') AND card_id IN ({})",
            marks(chunk.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            times.insert(r.get(0).map_err(sql)?);
        }
    }
    let times: Vec<i64> = times.into_iter().collect();
    let mut out: BTreeSet<String> = BTreeSet::new();
    for chunk in times.chunks(500) {
        let q = format!(
            "SELECT DISTINCT srs_idt(card_id) AS card_id FROM srs_review_logs WHERE profile_uid = srs_id(?) \
             AND kind IN ('review', 'manual') AND occurred_at IN ({}) AND origin = 'anki'",
            plain_marks(chunk.len())
        );
        let mut args: Vec<rusqlite::types::Value> =
            vec![rusqlite::types::Value::Text(profile.to_owned())];
        args.extend(chunk.iter().map(|t| rusqlite::types::Value::Integer(*t)));
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(args.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            out.insert(r.get(0).map_err(sql)?);
        }
    }
    Ok(out)
}

/// 不同归属组里同一次 Anki 复习（[history::AnkiEvent] 相同）的投影行只留一份（BUG-4254）。同一份历史里的副本已由
/// 选取规则（history.rs `EventKey`）去掉，这里只管没有血统链接的卡。
///
/// 按笔记收紧：组里认得出笔记的行（归属卡有缓存行）若分属不止一条笔记，只在同一笔记内合并，认不出笔记的行原样
/// 保留（不同集合撞同一毫秒、同评分同用时的复习不误并）；只有一条或没有可认的笔记时整组是一次复习。留哪一份：
/// 归属卡可见的优先，再取原始日志 ID（UTF-16 序）最小的——只由参与的日志与可见性决定，与刷新顺序无关。
///
/// 返回落选副本的日志 ID（由调用方从投影里删掉）。
pub(crate) fn anki_duplicate_log_ids(
    keys: &[AnkiStatKey],
    owners: &[String],
    visible: &HashSet<String>,
    note_of: &HashMap<String, String>,
) -> Vec<String> {
    anki_duplicate_pairs(keys, owners, visible, note_of)
        .into_iter()
        .map(|(lose, _)| keys[lose].log_id.clone())
        .collect()
}

/// [anki_duplicate_log_ids]，给出 (落选副本, 留下的那份) 在 [keys] 里的下标。
fn anki_duplicate_pairs(
    keys: &[AnkiStatKey],
    owners: &[String],
    visible: &HashSet<String>,
    note_of: &HashMap<String, String>,
) -> Vec<(usize, usize)> {
    let mut by_event: HashMap<history::AnkiEvent, Vec<usize>> = HashMap::new();
    for (i, k) in keys.iter().enumerate() {
        by_event.entry(k.event).or_default().push(i);
    }
    let owner = |i: usize| -> &String { &owners[keys[i].owner] };
    let better = |a: usize, b: usize| -> bool {
        let (va, vb) = (visible.contains(owner(a)), visible.contains(owner(b)));
        if va != vb {
            return va;
        }
        let order_id = |i: usize| keys[i].order_id.as_deref().unwrap_or(&keys[i].log_id);
        cmp_utf16(order_id(a), order_id(b)) == std::cmp::Ordering::Less
    };
    let mut drop: Vec<(usize, usize)> = Vec::new();
    for members in by_event.values() {
        if members.len() < 2 {
            continue;
        }
        let notes: BTreeSet<&String> = members
            .iter()
            .filter_map(|&i| note_of.get(owner(i)))
            .collect();
        let clusters: Vec<Vec<usize>> = if notes.len() <= 1 {
            vec![members.clone()]
        } else {
            notes
                .iter()
                .map(|n| {
                    members
                        .iter()
                        .copied()
                        .filter(|&i| note_of.get(owner(i)) == Some(*n))
                        .collect()
                })
                .collect()
        };
        for cluster in clusters {
            let Some(keep) = cluster
                .iter()
                .copied()
                .reduce(|a, b| if better(b, a) { b } else { a })
            else {
                continue;
            };
            drop.extend(
                cluster
                    .into_iter()
                    .filter(|&i| i != keep)
                    .map(|i| (i, keep)),
            );
        }
    }
    drop
}

/// 全量重建时统计投影里 Anki 副本去重的落选者（[rebuild_probed]；诊断用，迁移报告的 `statsTrace`）。只记落选的那几条
/// （通常很少），不记全部投影行：大库的峰值内存不因诊断上涨。
#[derive(Debug, Default)]
pub(crate) struct StatsProbe {
    /// 落选副本的日志 ID → (它的归属卡, 留下的那份的日志 ID, 那份的归属卡)。
    pub(crate) losers: HashMap<String, (String, String, String)>,
}

impl StatsProbe {
    fn record(&mut self, keys: &[AnkiStatKey], owners: &[String], pairs: &[(usize, usize)]) {
        for &(lose, keep) in pairs {
            self.losers.insert(
                keys[lose].log_id.clone(),
                (
                    owners[keys[lose].owner].clone(),
                    keys[keep].log_id.clone(),
                    owners[keys[keep].owner].clone(),
                ),
            );
        }
    }
}

/// 诊断（迁移报告的 `statsTrace`）：[cards] 所在的「前身 ↔ 后继」连通分量按 [refresh_stats] 的规则分归属组，给出含
/// [cards] 的每个组：组里的卡（可见与否、认得出的笔记）、链接，与组里每条日志的去向（[history::log_fates]）。
/// [visible] / [note_of] 是重建后的卡缓存行给的（与 [refresh_stats] 看到的同一份）。只读。
pub(crate) fn explain_stat_groups(
    c: &Connection,
    cfg: &CacheConfig,
    cards: &BTreeSet<String>,
    visible: &HashSet<String>,
    note_of: &HashMap<String, String>,
    canonical: Option<&dyn Fn(&str) -> String>,
) -> Result<Value, String> {
    let mut links = Links::default();
    let family = link_family(c, &mut links, cards)?;
    let ids = sorted_ids(&family);
    let linked: Vec<String> = ids
        .iter()
        .filter(|c| !links.successors(c).is_empty() || !links.predecessors(c).is_empty())
        .cloned()
        .collect();
    let mut descendants: HashMap<String, BTreeSet<String>> = HashMap::new();
    let mut lineage_of: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for chunk in linked.chunks(CHUNK) {
        let want: Vec<(String, Option<String>)> =
            chunk.iter().map(|id| (id.clone(), None)).collect();
        for (k, (lineage, _)) in lineages(c, cfg, &want)?.into_iter().enumerate() {
            lineage_of.insert(chunk[k].clone(), lineage.clone());
            add_descendants(&chunk[k], lineage, &mut descendants);
        }
    }
    let (order, groups) = ordered_stat_groups(&ids, visible, &descendants, canonical);
    let mut out: Vec<Value> = Vec::new();
    for o in &order {
        let g = &groups[o];
        if !g.iter().any(|x| cards.contains(x)) {
            continue;
        }
        let logs = logs_of(c, std::slice::from_ref(g))?;
        let empty: Vec<LogRow> = Vec::new();
        let mut stored: Vec<history::StoredLog<'_>> = Vec::new();
        for id in g {
            for (j, s, cols, order_id) in logs.get(id).unwrap_or(&empty) {
                stored.push((j, *s, cols.as_ref(), order_id.as_deref()));
            }
        }
        let fates: Vec<Value> = match history::log_fates(&stored) {
            Ok(f) => f.iter().map(fate_json).collect(),
            Err(e) => vec![serde_json::json!({ "error": e })],
        };
        let members: Vec<Value> = g
            .iter()
            .map(|x| {
                serde_json::json!({
                    "card": x,
                    "visible": visible.contains(x),
                    "note": note_of.get(x),
                    "successors": links.successors(x),
                    "predecessors": links.predecessors(x),
                    "lineage": lineage_of.get(x),
                })
            })
            .collect();
        out.push(serde_json::json!({ "owner": o, "cards": members, "logs": fates }));
    }
    Ok(serde_json::json!({ "familySize": family.len(), "groups": out }))
}

/// 一条 [history::LogFate] 的报告形（只有 ID、时刻与规则字段）。
pub(crate) fn fate_json(f: &history::LogFate) -> Value {
    serde_json::json!({
        "id": f.id,
        "card": f.card,
        "writer": f.writer,
        "hlc": format!("{}:{}", f.physical, f.counter),
        "kind": format!("{:?}", f.kind),
        "origin": format!("{:?}", f.origin),
        "ratingType": f.rating_type,
        "rating": f.rating,
        "ankiId": f.anki_id,
        "at": f.occurred_at,
        "revokes": f.revokes,
        "hasResult": f.has_result,
        "status": f.status.map(history::status_names),
        "produced": f.produced,
        "ankiEvent": f.anki_event.map(|e| serde_json::json!({
            "ankiId": e.anki_id, "hlc": format!("{}:{}", e.physical, e.counter), "kind": e.kind,
            "ratingType": e.rating_type, "rating": e.rating, "dur": e.dur,
        })),
    })
}

// ---------------------------------------------------------------- 读

fn marks(n: usize) -> String {
    // ID 列表（store/ids.rs）：srs_id 对非 UUID 的值原样返回。
    vec!["srs_id(?)"; n].join(", ")
}

/// 非 ID 列的占位符列表。
fn plain_marks(n: usize) -> String {
    vec!["?"; n].join(", ")
}

fn wall_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

fn strings(c: &Connection, q: &str, args: &[&str]) -> Result<Vec<String>, String> {
    let mut stmt = c.prepare_cached(q).map_err(sql)?;
    let rows = stmt
        .query_map(params_from_iter(args.iter()), |r| r.get::<_, String>(0))
        .map_err(sql)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(sql)?;
    Ok(rows)
}

/// 身份记录的 payload（按 ID，不分类型）。
fn entity_rows(c: &Connection, ids: &[String]) -> Result<HashMap<String, Value>, String> {
    let mut out = HashMap::new();
    for chunk in ids.chunks(500) {
        let q = format!(
            "SELECT srs_idt(id) AS id, payload_json FROM srs_entities WHERE id IN ({})",
            marks(chunk.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            let id: String = r.get(0).map_err(sql)?;
            let json: String = r.get(1).map_err(sql)?;
            out.insert(
                id,
                serde_json::from_str(&json).map_err(|e| format!("bad entity payload: {e}"))?,
            );
        }
    }
    Ok(out)
}

/// 一组实体的全部修改记录：实体 ID → [(字段键, 存储值, 服务器时刻, 列)]，与 Dart 旧预读同一条 JOIN。读 `jslim` + 列
/// （store/slim.rs `EDIT_READ`），不经逐行拼回的 `json`。
/// [edits_of] 的一行：(字段键, 存储值, 服务器时刻, 列)。
type EditRow = (String, String, Option<i64>, Option<registers::EditCols>);

fn edits_of(
    c: &Connection,
    kind: &str,
    ids: &[String],
) -> Result<HashMap<String, Vec<EditRow>>, String> {
    let mut out: HashMap<String, Vec<EditRow>> = HashMap::new();
    for chunk in ids.chunks(500) {
        let q = format!(
            "SELECT srs_idt(f.entity_id) AS entity_id, f.field_key, s.server_time, {} FROM srs_field_edits f \
             LEFT JOIN srs_event_local s ON s.event_id = f.id WHERE f.entity_kind = ? AND f.entity_id IN ({})",
            super::slim::EDIT_READ,
            marks(chunk.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let args = std::iter::once(kind).chain(chunk.iter().map(String::as_str));
        let mut it = stmt.query(params_from_iter(args)).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            let id: String = r.get(0).map_err(sql)?;
            let (j, cols) = super::slim::edit_row(r, 3).map_err(sql)?;
            out.entry(id).or_default().push((
                r.get(1).map_err(sql)?,
                j,
                r.get(2).map_err(sql)?,
                cols,
            ));
        }
    }
    Ok(out)
}

/// 一组笔记现有的卡缓存行 ID。
fn cards_of_notes(
    c: &Connection,
    notes: &[String],
) -> Result<HashMap<String, Vec<String>>, String> {
    let mut out: HashMap<String, Vec<String>> = HashMap::new();
    for chunk in notes.chunks(500) {
        let q = format!(
            "SELECT srs_idt(id) AS id, srs_idt(note_id) AS note_id FROM srs_cards_cache WHERE note_id IN ({})",
            marks(chunk.len())
        );
        let mut stmt = c.prepare_cached(&q).map_err(sql)?;
        let mut it = stmt.query(params_from_iter(chunk.iter())).map_err(sql)?;
        while let Some(r) = it.next().map_err(sql)? {
            let id: String = r.get(0).map_err(sql)?;
            out.entry(r.get(1).map_err(sql)?).or_default().push(id);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod link_tests {
    use std::collections::{BTreeSet, HashMap, HashSet};

    use rusqlite::Connection;

    use super::{
        CacheConfig, HISTORY_FROM, Links, lineage_ids, lineages, link_family, successor_closure,
    };
    use crate::store::SrsCore;
    use serde_json::Value;

    /// 改写前的实现（全库前身链接读进内存，再在内存里扩）：对拍用，逐字保留原逻辑。
    fn old_successor_index(c: &Connection) -> HashMap<String, Vec<String>> {
        let mut stmt = c
            .prepare(
                "SELECT srs_idt(entity_id) AS entity_id, field_key FROM srs_field_edits \
                 WHERE substr(field_key, 1, 12) = 'historyFrom/' AND +entity_kind = 'card'",
            )
            .unwrap();
        let mut out: HashMap<String, Vec<String>> = HashMap::new();
        let mut it = stmt.query([]).unwrap();
        while let Some(r) = it.next().unwrap() {
            let succ: String = r.get(0).unwrap();
            let key: String = r.get(1).unwrap();
            out.entry(key[HISTORY_FROM.len()..].to_owned())
                .or_default()
                .push(succ);
        }
        out
    }

    fn old_closure(succ: &HashMap<String, Vec<String>>, seeds: &[&str]) -> BTreeSet<String> {
        let mut closure: BTreeSet<String> = BTreeSet::new();
        let mut queue: Vec<String> = seeds.iter().map(|s| (*s).to_owned()).collect();
        while let Some(id) = queue.pop() {
            if closure.contains(&id) {
                continue;
            }
            if let Some(s) = succ.get(&id) {
                queue.extend(s.iter().cloned());
            }
            closure.insert(id);
        }
        closure
    }

    /// 旧 `refresh_stats` 的连通分量与「带链接的卡」。
    fn old_family(
        succ: &HashMap<String, Vec<String>>,
        seeds: &BTreeSet<String>,
    ) -> (BTreeSet<String>, BTreeSet<String>) {
        let mut pred: HashMap<&str, Vec<&str>> = HashMap::new();
        for (p, ss) in succ {
            for s in ss {
                pred.entry(s.as_str()).or_default().push(p.as_str());
            }
        }
        let mut family: HashSet<String> = HashSet::new();
        let mut queue: Vec<String> = seeds.iter().cloned().collect();
        while let Some(id) = queue.pop() {
            if family.contains(&id) {
                continue;
            }
            for s in succ.get(&id).into_iter().flatten() {
                queue.push(s.clone());
            }
            for p in pred.get(id.as_str()).into_iter().flatten() {
                queue.push((*p).to_owned());
            }
            family.insert(id);
        }
        let linked = family
            .iter()
            .filter(|c| succ.contains_key(*c) || pred.contains_key(c.as_str()))
            .cloned()
            .collect();
        (family.into_iter().collect(), linked)
    }

    fn new_family(
        c: &Connection,
        links: &mut Links,
        seeds: &BTreeSet<String>,
    ) -> (BTreeSet<String>, BTreeSet<String>) {
        let family = link_family(c, links, seeds).unwrap();
        let linked = family
            .iter()
            .filter(|x| !links.successors(x).is_empty() || !links.predecessors(x).is_empty())
            .cloned()
            .collect();
        (family.into_iter().collect(), linked)
    }

    fn edit(c: &Connection, n: &mut i64, kind: &str, entity: &str, key: &str) {
        *n += 1;
        c.execute(
            "INSERT INTO srs_field_edits (id, profile_uid, entity_kind, entity_id, field_key, writer_id, seq, jslim) \
             VALUES (srs_id(?1), 'p', ?2, srs_id(?3), ?4, 'w', ?5, '{}')",
            rusqlite::params![format!("e{n}"), kind, entity, key, *n],
        )
        .unwrap();
    }

    /// 多分叉链：分叉（A→B、A→C）、汇合成菱形（B→D、C→D）、两条链并入一张（D→E、F→E）、同一链接两条记录
    /// （不同写入者）、环（H→I→H）、跨链（E→J，K→J）、孤立卡、以及不该算进来的噪声（笔记上的 historyFrom/、
    /// 卡的别的字段）。每个种子、几组多种子、全部卡逐一对拍：按需 BFS 与旧的全库读入结果完全一致。
    #[test]
    fn on_demand_link_walks_match_the_full_index() {
        let dir = std::env::temp_dir().join(format!("ffsrs_links_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("srs.db");
        let _ = std::fs::remove_file(&path);
        let core = SrsCore::open(&path).unwrap();
        let w = core.writer().unwrap();
        let mut n = 0;
        let links: &[(&str, &str)] = &[
            ("A", "B"),
            ("A", "C"),
            ("B", "D"),
            ("C", "D"),
            ("D", "E"),
            ("F", "E"),
            ("D", "E"),
            ("H", "I"),
            ("I", "H"),
            ("E", "J"),
            ("K", "J"),
            ("L", "M"),
            ("M", "N"),
            ("L", "N"),
        ];
        for (pred, succ) in links {
            edit(&w, &mut n, "card", succ, &format!("{HISTORY_FROM}{pred}"));
        }
        for card in ["A", "B", "G", "J", "Z"] {
            edit(&w, &mut n, "card", card, "deck");
            edit(&w, &mut n, "card", card, "flag");
        }
        edit(&w, &mut n, "note", "A", &format!("{HISTORY_FROM}Q"));
        edit(&w, &mut n, "note", "Q", &format!("{HISTORY_FROM}G"));
        let all = [
            "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "Q", "Z", "none",
        ];
        let mut seed_sets: Vec<Vec<&str>> = all.iter().map(|s| vec![*s]).collect();
        seed_sets.extend([
            vec!["A", "F"],
            vec!["G", "H"],
            vec!["N", "K", "Z"],
            vec!["E", "M", "I"],
            all.to_vec(),
            vec![],
        ]);
        let index = old_successor_index(&w);
        for seeds in &seed_sets {
            let set: BTreeSet<String> = seeds.iter().map(|s| (*s).to_owned()).collect();
            let expect_closure = old_closure(&index, seeds);
            let expect_family = old_family(&index, &set);
            // 每组种子用一份新的按需链接（与一次刷新相同），再用全库读入的 Links 各跑一遍。
            let mut lazy = Links::default();
            assert_eq!(
                successor_closure(&w, &mut lazy, set.iter().cloned()).unwrap(),
                expect_closure,
                "closure {seeds:?}"
            );
            assert_eq!(
                new_family(&w, &mut lazy, &set),
                expect_family,
                "family after closure {seeds:?}"
            );
            let mut fresh = Links::default();
            assert_eq!(
                new_family(&w, &mut fresh, &set),
                expect_family,
                "family {seeds:?}"
            );
            let mut full = Links::load_all(&w).unwrap();
            assert_eq!(
                successor_closure(&w, &mut full, set.iter().cloned()).unwrap(),
                expect_closure,
                "full closure {seeds:?}"
            );
            assert_eq!(
                new_family(&w, &mut full, &set),
                expect_family,
                "full family {seeds:?}"
            );
        }
        // 抽查：菱形 + 汇合的闭包、环的分量。
        assert_eq!(
            old_closure(&index, &["A"]).into_iter().collect::<Vec<_>>(),
            ["A", "B", "C", "D", "E", "J"].map(String::from).to_vec()
        );
        let (fam, linked) = old_family(&index, &BTreeSet::from(["H".to_owned()]));
        assert_eq!(
            fam.into_iter().collect::<Vec<_>>(),
            ["H", "I"].map(String::from).to_vec()
        );
        assert_eq!(linked.len(), 2);
        drop(w);
        core.close();
    }

    /// 只读前身链接的 [lineage_ids] 与读全部修改记录的 [lineages]（缓存刷新用的那条）逐卡同血统：分叉、菱形、环、
    /// 被同一写入者后来改成 false 的链接（不再算前身）、卡的别的字段与笔记上的同名键（噪声）。
    #[test]
    fn lineage_ids_match_full_edit_lineages() {
        let dir = std::env::temp_dir().join(format!("ffsrs_lineage_ids_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("srs.db");
        let _ = std::fs::remove_file(&path);
        let core = SrsCore::open(&path).unwrap();
        let w = core.writer().unwrap();
        let mut n = 0i64;
        let mut put = |kind: &str, entity: &str, key: &str, v: Value| {
            n += 1;
            let json = serde_json::json!({
                "p": "p", "k": kind, "e": entity, "f": key, "w": "w", "s": n, "v": v,
                "hlc": format!("{}:0:w", 1_700_000_000_000i64 + n),
            })
            .to_string();
            w.execute(
                "INSERT INTO srs_field_edits (id, profile_uid, entity_kind, entity_id, field_key, writer_id, seq, jslim)                  VALUES (srs_id(?1), 'p', ?2, srs_id(?3), ?4, 'w', ?5, ?6)",
                rusqlite::params![format!("e{n}"), kind, entity, key, n, json],
            )
            .unwrap();
        };
        for (pred, succ) in [
            ("A", "B"),
            ("A", "C"),
            ("B", "D"),
            ("C", "D"),
            ("D", "E"),
            ("H", "I"),
            ("I", "H"),
            ("X", "E"),
        ] {
            put(
                "card",
                succ,
                &format!("{HISTORY_FROM}{pred}"),
                Value::Bool(true),
            );
        }
        // E 后来撤掉了 X 这个前身（同一写入者更新的记录支配旧的）。
        put("card", "E", &format!("{HISTORY_FROM}X"), Value::Bool(false));
        put("card", "B", "deck", Value::String("d".into()));
        put("card", "D", "flag", serde_json::json!(2));
        put("note", "A", &format!("{HISTORY_FROM}Q"), Value::Bool(true));
        let cfg = CacheConfig::parse(&serde_json::json!({"defaultDeck": "d"})).unwrap();
        let cards: Vec<String> = ["A", "B", "C", "D", "E", "H", "I", "X", "Q", "none"]
            .map(String::from)
            .to_vec();
        let want: Vec<(String, Option<String>)> = cards.iter().map(|c| (c.clone(), None)).collect();
        let full: Vec<Vec<String>> = lineages(&w, &cfg, &want)
            .unwrap()
            .into_iter()
            .map(|(l, _)| l)
            .collect();
        assert_eq!(lineage_ids(&w, &cards).unwrap(), full);
        assert_eq!(
            full[4],
            ["E", "D", "B", "C", "A"].map(String::from).to_vec(),
            "E without the retracted X"
        );
        assert!(lineage_ids(&w, &[]).unwrap().is_empty());
        drop(w);
        core.close();
    }

    /// 按需查只碰种子所在的链：库里别的链再多，一次刷新的查询行数只与这条链有关（不再全表读入）。
    #[test]
    fn on_demand_walk_reads_only_the_seed_lineage() {
        let dir = std::env::temp_dir().join(format!("ffsrs_links_scope_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("srs.db");
        let _ = std::fs::remove_file(&path);
        let core = SrsCore::open(&path).unwrap();
        let w = core.writer().unwrap();
        let mut n = 0;
        for i in 0..2000 {
            edit(
                &w,
                &mut n,
                "card",
                &format!("s{i}"),
                &format!("{HISTORY_FROM}p{i}"),
            );
        }
        edit(&w, &mut n, "card", "y", &format!("{HISTORY_FROM}x"));
        let mut links = Links::default();
        let fam = link_family(&w, &mut links, &BTreeSet::from(["y".to_owned()])).unwrap();
        assert_eq!(fam, HashSet::from(["x".to_owned(), "y".to_owned()]));
        assert_eq!(
            links.succ.len() + links.pred.len(),
            4,
            "walked beyond the seed lineage"
        );
        drop(w);
        core.close();
    }

    /// 一次作答的缓存刷新里，前身链接这一步的耗时：旧（全库链接读进内存再扩）vs 新（从种子按需查）。库里
    /// [n] 条链（每条 3 张卡），种子是其中一条的头。手动跑：
    /// `cargo test --release --lib link_walk_bench -- --ignored --nocapture`。
    #[test]
    #[ignore]
    fn link_walk_bench() {
        let dir = std::env::temp_dir().join(format!("ffsrs_links_bench_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("srs.db");
        let _ = std::fs::remove_file(&path);
        let core = SrsCore::open(&path).unwrap();
        let w = core.writer().unwrap();
        let n = 50_000;
        let mut k = 0;
        w.execute_batch("BEGIN").unwrap();
        for i in 0..n {
            edit(
                &w,
                &mut k,
                "card",
                &format!("b{i}"),
                &format!("{HISTORY_FROM}a{i}"),
            );
            edit(
                &w,
                &mut k,
                "card",
                &format!("c{i}"),
                &format!("{HISTORY_FROM}b{i}"),
            );
        }
        w.execute_batch("COMMIT").unwrap();
        let seeds = BTreeSet::from(["a7".to_owned()]);
        let runs = 20;
        let t0 = std::time::Instant::now();
        for _ in 0..runs {
            let index = old_successor_index(&w);
            let closure = old_closure(&index, &["a7"]);
            let fam = old_family(&index, &closure);
            assert_eq!(fam.0.len(), 3);
        }
        let old_ms = t0.elapsed().as_secs_f64() * 1000.0 / runs as f64;
        let t0 = std::time::Instant::now();
        for _ in 0..runs {
            let mut links = Links::default();
            let closure = successor_closure(&w, &mut links, seeds.iter().cloned()).unwrap();
            let fam = new_family(&w, &mut links, &closure);
            assert_eq!(fam.0.len(), 3);
        }
        let new_ms = t0.elapsed().as_secs_f64() * 1000.0 / runs as f64;
        println!(
            "{} 条前身链接：旧 全库读入 {old_ms:.3} ms -> 新 按需 BFS {new_ms:.3} ms（闭包 + 连通分量，{runs} 次平均）",
            2 * n
        );
        drop(w);
        core.close();
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use std::collections::{BTreeSet, HashMap, HashSet};

    use super::{
        CacheConfig, Dirty, Projection, StatsProbe, add_descendants, explain_stat_groups,
        ordered_stat_groups, rebuild, rebuild_probed, refresh,
    };
    use crate::store::sync2::in_savepoint;
    use crate::store::sync2::tests::{Device, P, deck_entity, edit, review};

    const T0: i64 = 1_700_000_000_000;
    const N1: &str = "0193a1b2-0000-7000-8000-000000000001";
    const N2: &str = "0193a1b2-0000-7000-8000-000000000002";
    const N3: &str = "0193a1b2-0000-7000-8000-000000000003";

    fn note(id: &str, nt: &str) -> Value {
        json!({"t": "entity", "x": {"id": id, "p": P, "k": "note", "d": {"createdAt": 1, "guid": id, "noteTypeId": nt}}})
    }

    fn note_type(id: &str, payload: Value) -> Value {
        json!({"t": "entity", "x": {"id": id, "p": P, "k": "notetype", "d": payload}})
    }

    fn run(d: &Device, cfg: &CacheConfig, dirty: Dirty) {
        let w = d.core.writer().unwrap();
        in_savepoint(&w, |c| refresh(c, P, cfg, dirty)).unwrap();
    }

    const N4: &str = "0193a1b2-0000-7000-8000-000000000004";

    /// Anki 导入的一条评分复习（与 srs_apkg_import.dart `_revlogLog` 同形：HLC / 发生时刻由 revlog id 派生、写入者
    /// 固定 `anki`；日志 ID 由卡派生，这里直接给）。
    fn anki_review(id: &str, card: &str, rid: i64, rating: i64, dur: i64) -> Value {
        json!({"t": "log", "x": {
            "id": id, "p": P, "card": card, "kind": "review", "rating": rating, "hlc": format!("{rid}:0:anki"),
            "at": rid, "ts": "wall", "origin": "anki", "ankiId": rid, "rtype": "review", "dur": dur, "utcOff": 0,
            "rollover": 4, "alg": "anki",
            "res": {"queue": "review", "ivl": 3, "step": 0, "reps": 1, "lapses": 0, "scheduler": "fushi", "dueDay": 1}
        }})
    }

    fn stat_count(d: &Device) -> usize {
        d.rows("SELECT log_id FROM srs_stat_reviews").len() - 1
    }

    /// BUG-4254：同一条 Anki revlog 先导入到旧卡（之后笔记被删、按来源类型恢复，旧卡不再属于它），删光重导又按新卡派生
    /// 一份日志——两张卡没有血统链接，各自投影进统计，复习数 ×2。投影后按 Anki 事件身份只留一份；后到的那张卡
    /// 单独刷新（增量，只带它自己）也要把旧卡一起重算，结果与一次全量重建相同。
    #[test]
    fn anki_revlog_on_two_unlinked_cards_is_projected_once() {
        let d = Device::new("anki-copies-unlinked");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        let cards = |xs: &[&str]| Dirty {
            cards: xs.iter().map(|c| (*c).to_owned()).collect(),
            ..Dirty::default()
        };
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                anki_review("old-1", "card-old", 1_000, 3, 5_000),
                anki_review("old-2", "card-old", 2_000, 3, 4_000),
            ],
        );
        run(&d, &cfg, cards(&["card-old"]));
        assert_eq!(stat_count(&d), 2);
        // 重导：同两条 revlog 落到新卡，另多一条 Anki 端新做的复习；用时不同的同一毫秒复习（另一个集合）不算副本。
        d.apply(
            T0 + 1,
            vec![
                anki_review("new-1", "card-new", 1_000, 3, 5_000),
                anki_review("new-2", "card-new", 2_000, 3, 4_000),
                anki_review("new-3", "card-new", 3_000, 4, 3_000),
                anki_review("other", "card-other", 1_000, 3, 7_777),
            ],
        );
        run(&d, &cfg, cards(&["card-new", "card-other"]));
        assert_eq!(stat_count(&d), 4);
        // 两张卡都没有缓存行（不可见）：留日志 ID 最小的那份。
        let ids: Vec<String> = d
            .rows("SELECT srs_idt(log_id) FROM srs_stat_reviews ORDER BY log_id")
            .into_iter()
            .skip(1)
            .map(|r| r[0].clone())
            .collect();
        assert_eq!(ids, ["new-1", "new-2", "new-3", "other"]);
        // 只刷新旧卡也不会把它的那份加回来；全量重建同一结果。
        run(&d, &cfg, cards(&["card-old"]));
        assert_eq!(stat_count(&d), 4);
        run(
            &d,
            &cfg,
            Dirty {
                all_stats: true,
                ..Dirty::default()
            },
        );
        assert_eq!(stat_count(&d), 4);
    }

    #[test]
    fn migration_orders_ambiguous_owners_by_canonical_id() {
        let ids = vec!["A".to_owned(), "B".to_owned(), "C".to_owned()];
        let canon = |id: &str| match id {
            "A" => "Z".to_owned(),
            other => other.to_owned(),
        };
        let mut descendants = HashMap::from([(
            "C".to_owned(),
            BTreeSet::from([ids[0].clone(), ids[1].clone()]),
        )]);
        let visible = HashSet::from([ids[0].clone(), ids[1].clone()]);
        let (_, groups) = ordered_stat_groups(&ids, &visible, &descendants, Some(&canon));
        assert_eq!(groups["B"], ["B", "C"]);
        descendants.insert(ids[0].clone(), BTreeSet::from([ids[1].clone()]));
        descendants.insert(ids[1].clone(), BTreeSet::from([ids[0].clone()]));
        let (order, groups) =
            ordered_stat_groups(&ids, &HashSet::new(), &descendants, Some(&canon));
        assert_eq!(order, ["B"]);
        assert_eq!(groups["B"], ["B", "A", "C"]);
    }

    /// BUG-6222：血统截短（[crate::registers::LINEAGE_MAX]）的长链，前段的卡看不到链尾，后代表里也没有可见卡，但不是
    /// 环：归自己（之前取后代里 ID 最小的那张，那张自己又归更下游的卡，归属卡同时进两个组、日志被投影两次）。看得到链尾
    /// 的那段照常归链尾；每张卡恰好进一个组。
    #[test]
    fn truncated_lineage_owns_itself() {
        use crate::registers::LINEAGE_MAX;
        let cut = 44;
        let n = LINEAGE_MAX + cut;
        let ids: Vec<String> = (0..n).map(|i| format!("c{i:04}")).collect();
        // c(k) 继承 c(k-1)：血统是自己在前、再往前数，最多 LINEAGE_MAX 张（registers.rs `cards_group`）。
        let mut descendants: HashMap<String, BTreeSet<String>> = HashMap::new();
        for k in 0..n {
            let lineage: Vec<String> = (0..=k)
                .rev()
                .take(LINEAGE_MAX)
                .map(|i| ids[i].clone())
                .collect();
            add_descendants(&ids[k], lineage, &mut descendants);
        }
        let (order, groups) = ordered_stat_groups(&ids, &HashSet::new(), &descendants, None);
        let tail = &ids[n - 1];
        for id in &ids[..cut] {
            assert_eq!(groups[id], [id.clone()], "{id} 的后代表截短：归自己");
        }
        assert_eq!(groups[tail][0], *tail);
        assert_eq!(groups[tail].len(), n - cut);
        assert_eq!(order.len(), cut + 1);
        assert_eq!(groups.values().map(Vec::len).sum::<usize>(), n);
    }

    #[test]
    fn hidden_history_cycle_keeps_each_anki_log_once() {
        let d = Device::new("anki-cycle");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        let mut events = vec![deck_entity(&deck)];
        for (from, to) in [("A", "C"), ("C", "A"), ("B", "C"), ("C", "B")] {
            events.push(edit(
                "card",
                to,
                &format!("historyFrom/{from}"),
                json!(true),
            ));
        }
        for i in 1..=5 {
            events.push(anki_review(&format!("review-{i}"), "B", i * 1000, 3, 5000));
        }
        d.apply(T0, events);
        let w = d.core.writer().unwrap();
        let mut probe = StatsProbe::default();
        in_savepoint(&w, |c| {
            rebuild_probed(
                c,
                P,
                &cfg,
                Projection {
                    probe: Some(&mut probe),
                    canonical: None,
                },
            )
        })
        .unwrap();
        assert!(probe.losers.is_empty(), "{probe:?}");
        assert_eq!(stat_count(&d), 5);
    }

    /// 诊断（反馈 QW3kL_jEQF）：全量重建带探针时记下 Anki 副本去重的每个落选者（它的归属卡、留下的那份与那份的归属卡），
    /// 结果与不带探针的重建逐行相同；[explain_stat_groups] 给出落选那张卡的归属组与组里每条日志的去向（落选是跨组去重，
    /// 组内照样投影出了统计行）。
    #[test]
    fn a_probed_rebuild_names_the_anki_copies_it_dropped() {
        let d = Device::new("anki-copies-probe");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                anki_review("old-1", "card-old", 1_000, 3, 5_000),
                anki_review("new-1", "card-new", 1_000, 3, 5_000),
                anki_review("new-2", "card-new", 2_000, 4, 3_000),
            ],
        );
        let w = d.core.writer().unwrap();
        in_savepoint(&w, |c| rebuild(c, P, &cfg)).unwrap();
        let plain = d
            .rows("SELECT srs_idt(log_id), srs_idt(card_id) FROM srs_stat_reviews ORDER BY log_id");
        let mut probe = StatsProbe::default();
        in_savepoint(&w, |c| {
            rebuild_probed(
                c,
                P,
                &cfg,
                Projection {
                    probe: Some(&mut probe),
                    canonical: None,
                },
            )
        })
        .unwrap();
        assert_eq!(
            d.rows(
                "SELECT srs_idt(log_id), srs_idt(card_id) FROM srs_stat_reviews ORDER BY log_id"
            ),
            plain
        );
        // 两张卡都没有缓存行（不可见）：留日志 ID 最小的那份（new-1），old-1 落选。
        assert_eq!(
            probe.losers,
            HashMap::from([(
                "old-1".to_owned(),
                (
                    "card-old".to_owned(),
                    "new-1".to_owned(),
                    "card-new".to_owned()
                )
            )])
        );
        let got = explain_stat_groups(
            &w,
            &cfg,
            &BTreeSet::from(["card-old".to_owned()]),
            &HashSet::new(),
            &HashMap::new(),
            None,
        )
        .unwrap();
        let groups = got["groups"].as_array().unwrap();
        assert_eq!(groups.len(), 1, "{got:#}");
        assert_eq!(groups[0]["owner"], "card-old", "{got:#}");
        let logs = groups[0]["logs"].as_array().unwrap();
        assert_eq!(logs.len(), 1, "{got:#}");
        assert_eq!(logs[0]["id"], "old-1", "{got:#}");
        assert_eq!(logs[0]["produced"], true, "{got:#}");
        assert_eq!(logs[0]["status"], json!(["effective"]), "{got:#}");
        assert_eq!(logs[0]["ankiEvent"]["ankiId"], 1_000, "{got:#}");
    }

    fn tags(xs: &[&str]) -> Vec<String> {
        xs.iter().map(|t| (*t).to_owned()).collect()
    }

    /// 反馈 AhIskigAq3：按 `buildNoteTags` 的制卡标签认出处。只认带制卡标记（`fushi` / 改名前 `hibiki`）的；
    /// 层级 `<分类>::<作品名>` 给出作品名；平级分类只给 kind；`anime` 是旧的 video；不分 ASCII 大小写。
    #[test]
    fn source_from_tags_follows_the_mining_tag_contract() {
        use super::source_from_tags as f;
        assert_eq!(
            f(&tags(&["fushi", "video"])),
            Some(("video", String::new()))
        );
        assert_eq!(f(&tags(&["Hibiki", "Book"])), Some(("book", String::new())));
        assert_eq!(
            f(&tags(&["hibiki", "anime"])),
            Some(("video", String::new()))
        );
        assert_eq!(
            f(&tags(&["fushi", "video", "video::ゆるキャン△"])),
            Some(("video", "ゆるキャン△".to_owned()))
        );
        assert_eq!(
            f(&tags(&["fushi", "game::Summer Pockets"])),
            Some(("game", "Summer Pockets".to_owned()))
        );
        assert_eq!(
            f(&tags(&["fushi", "music", "book"])),
            Some(("music", String::new()))
        );
        // 没有制卡标记：别的工具也会打 video 之类的标签，不认。
        assert_eq!(f(&tags(&["video", "video::X"])), None);
        // 有标记但没有分类、或层级父级不是分类 / 作品名为空：认不出。
        assert_eq!(f(&tags(&["fushi"])), None);
        assert_eq!(f(&tags(&["fushi", "jlpt::n3"])), None);
        assert_eq!(f(&tags(&["fushi", "video::"])), None);
        assert_eq!(f(&[]), None);
    }

    /// 没有 `SrsSourceRef` 的制卡笔记：写缓存行时按标签推出处，没有制卡标记的不认；清空两列后
    /// `backfill_tag_sources` 补回与写缓存行时相同的值，再跑一遍什么也不改。
    #[test]
    fn tag_sources_are_derived_on_cache_write_and_backfilled() {
        let d = Device::new("tag-sources");
        let deck = crate::store::sync2::config::default_deck_id(P);
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                note_type("NT", json!({"createdAt": 1, "ntKind": "standard"})),
                note(N1, "NT"),
                edit(
                    "note",
                    N1,
                    "tags",
                    json!(["fushi", "video", "video::ゆるキャン△"]),
                ),
                note(N2, "NT"),
                edit("note", N2, "tags", json!(["hibiki", "book"])),
                note(N3, "NT"),
                edit("note", N3, "tags", json!(["video", "mine"])),
                note(N4, "NT"),
                edit("note", N4, "tags", json!(["fushi", "video"])),
                edit("note", N4, "source", json!({"kind": "book", "title": "本"})),
            ],
        );
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        run(
            &d,
            &cfg,
            Dirty {
                all_notes: true,
                ..Dirty::default()
            },
        );
        let sources = |d: &Device| -> Vec<Vec<String>> {
            d.rows("SELECT srs_idt(id), source_kind, source_title FROM srs_notes_cache ORDER BY id")
                .into_iter()
                .skip(1)
                .collect()
        };
        let expect = vec![
            vec![N1.to_owned(), "video".to_owned(), "ゆるキャン△".to_owned()],
            vec![N2.to_owned(), "book".to_owned(), String::new()],
            vec![N3.to_owned(), String::new(), String::new()],
            // 有出处记录的以记录为准，不看标签。
            vec![N4.to_owned(), "book".to_owned(), "本".to_owned()],
        ];
        assert_eq!(sources(&d), expect);

        let backfill = |d: &Device| {
            let w = d.core.writer().unwrap();
            in_savepoint(&w, |c| super::backfill_tag_sources(c, P)).unwrap()
        };
        // 修订号 9 之前写的行：按标签认的出处列为空（有出处记录的行本来就有值）。
        d.core
            .writer()
            .unwrap()
            .execute_batch(&format!(
                "UPDATE srs_notes_cache SET source_kind = '', source_title = '' WHERE id != srs_id('{N4}')"
            ))
            .unwrap();
        assert_eq!(backfill(&d), 2);
        assert_eq!(sources(&d), expect);
        assert_eq!(backfill(&d), 0);
    }

    /// `source_key`（srs.db v25，按作品出卡用）：写缓存行时按出处寄存器算（与浏览页出处分组同一个键），按制卡标签
    /// 推得出的出处不算（空串）；整列置 NULL 后 `backfill_source_keys` 补回同样的值，再跑一遍什么也不改。
    #[test]
    fn source_keys_follow_the_source_register_and_are_backfilled() {
        let d = Device::new("source-keys");
        let deck = crate::store::sync2::config::default_deck_id(P);
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                note_type("NT", json!({"createdAt": 1, "ntKind": "standard"})),
                note(N1, "NT"),
                edit(
                    "note",
                    N1,
                    "source",
                    json!({"kind": "book", "bookKey": "bk1", "title": "本", "chapter": 3}),
                ),
                note(N2, "NT"),
                edit("note", N2, "tags", json!(["fushi", "video", "video::X"])),
                note(N3, "NT"),
                edit(
                    "note",
                    N3,
                    "source",
                    json!({"kind": "web", "url": "https://e.x/a"}),
                ),
            ],
        );
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        run(
            &d,
            &cfg,
            Dirty {
                all_notes: true,
                ..Dirty::default()
            },
        );
        let keys = |d: &Device| -> Vec<Vec<String>> {
            d.rows("SELECT srs_idt(id), source_key FROM srs_notes_cache ORDER BY id")
                .into_iter()
                .skip(1)
                .collect()
        };
        let expect = vec![
            vec![N1.to_owned(), "book:bk1".to_owned()],
            vec![N2.to_owned(), String::new()],
            vec![N3.to_owned(), "web:https://e.x/a".to_owned()],
        ];
        assert_eq!(keys(&d), expect);
        let backfill = |d: &Device| {
            let w = d.core.writer().unwrap();
            in_savepoint(&w, |c| super::backfill_source_keys(c, P)).unwrap()
        };
        d.core
            .writer()
            .unwrap()
            .execute_batch("UPDATE srs_notes_cache SET source_key = NULL")
            .unwrap();
        let filled = backfill(&d);
        assert!(filled >= 3, "filled {filled}");
        assert_eq!(keys(&d), expect);
        assert_eq!(backfill(&d), 0);
    }

    /// 带系列的出处（反馈 MCJLSBR5Wg）：缓存行的 `source_key` 是系列键、`source_title` 是系列名（统计页「制卡来源」
    /// 按系列计）；系列名全是空白 = 没有系列，照旧按集（作品键 + 集标题）。
    #[test]
    fn series_sources_key_and_title_the_cache_row_by_series() {
        let d = Device::new("series-sources");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let video = |media: &str, title: &str, series: &str| json!({"kind": "video", "mediaKey": media, "startMs": 0, "title": title, "seriesTitle": series});
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                note_type("NT", json!({"createdAt": 1, "ntKind": "standard"})),
                note(N1, "NT"),
                edit("note", N1, "source", video("e1", "RWBY - E1", "RWBY")),
                note(N2, "NT"),
                edit("note", N2, "source", video("e2", "RWBY - E2", "RWBY")),
                note(N3, "NT"),
                edit("note", N3, "source", video("e3", "Solo", "  ")),
            ],
        );
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        run(
            &d,
            &cfg,
            Dirty {
                all_notes: true,
                ..Dirty::default()
            },
        );
        let rows: Vec<Vec<String>> = d
            .rows(
                "SELECT srs_idt(id), source_kind, source_title, source_key FROM srs_notes_cache ORDER BY id",
            )
            .into_iter()
            .skip(1)
            .collect();
        let row = |id: &str, title: &str, key: &str| {
            vec![
                id.to_owned(),
                "video".to_owned(),
                title.to_owned(),
                key.to_owned(),
            ]
        };
        assert_eq!(
            rows,
            vec![
                row(N1, "RWBY", "video::RWBY"),
                row(N2, "RWBY", "video::RWBY"),
                row(N3, "Solo", "video:e3"),
            ]
        );
    }

    /// 每条笔记的卡的 freq_rank（NULL 记成 "null"）。
    fn ranks(d: &Device) -> Vec<(String, String)> {
        d.rows("SELECT srs_idt(note_id), IFNULL(freq_rank, 'null') FROM srs_cards_cache ORDER BY note_id")
            .into_iter()
            .skip(1)
            .map(|r| (r[0].clone(), r[1].clone()))
            .collect()
    }

    fn pairs(xs: &[(&str, &str)]) -> Vec<(String, String)> {
        xs.iter()
            .map(|(a, b)| ((*a).to_owned(), (*b).to_owned()))
            .collect()
    }

    /// freq_rank 由缓存刷新从笔记的词频序字段写出（原 Dart `_planNote` + `freqRankOf`）：没显式设时按字段名
    /// `FreqSort`（去空白、不分大小写）认；显式设 `freqField` 后改读那个字段（笔记类型标脏 → 成员笔记重算）；
    /// 只有卡片事件变了时沿用缓存里的名次；内置类型的代码默认 `freqFieldId` 经 [CacheConfig] 生效。
    #[test]
    fn freq_rank_follows_the_note_types_frequency_field() {
        let d = Device::new("freq-rank");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let fdef = |name: &str, ord: i64| json!({"name": name, "ord": ord});
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                note_type("NT", json!({"createdAt": 1, "ntKind": "standard"})),
                edit("notetype", "NT", "fieldDef/fa", fdef("Expression", 0)),
                edit("notetype", "NT", "fieldDef/fb", fdef(" freqSORT ", 1)),
                edit("notetype", "NT", "fieldDef/fc", fdef("Other", 2)),
                edit(
                    "notetype",
                    "NT",
                    "tmplDef/t1",
                    json!({"name": "C", "ord": 0, "front": "{{Expression}}"}),
                ),
                note(N1, "NT"),
                edit("note", N1, "f/fa", json!("猫")),
                edit("note", N1, "f/fb", json!("<b>1,234</b>")),
                edit("note", N1, "f/fc", json!("rank 77")),
                note(N2, "NT"),
                edit("note", N2, "f/fa", json!("犬")),
                edit("note", N2, "f/fb", json!("0")),
                note_type(
                    "NB",
                    json!({"createdAt": 1, "ntKind": "standard", "builtin": "bk"}),
                ),
                note(N3, "NB"),
                edit("note", N3, "f/x", json!("鳥")),
                edit("note", N3, "f/y", json!("&#53;")),
            ],
        );
        let builtin = json!({
            "name": "B", "css": "", "termFieldId": "x", "freqFieldId": "y",
            "fields": [{"id": "x", "name": "Word", "ord": 0}, {"id": "y", "name": "Rank", "ord": 1}],
            "templates": [{"id": "t", "name": "C", "ord": 0, "front": "{{Word}}", "back": ""}],
        });
        let cfg = CacheConfig::parse(
            &json!({"defaultDeck": deck, "builtins": {"bk": {"b": builtin, "reading": null}}}),
        )
        .unwrap();
        run(
            &d,
            &cfg,
            Dirty {
                all_notes: true,
                ..Dirty::default()
            },
        );
        assert_eq!(ranks(&d), pairs(&[(N1, "1"), (N2, "null"), (N3, "5")]));

        // 显式指定词频序字段：类型标脏，成员笔记重算。
        let r = d.apply(
            T0 + 1,
            vec![edit("notetype", "NT", "freqField", json!("fc"))],
        );
        let dirty = Dirty::of_projection(&r);
        assert!(dirty.note_types.contains("NT"), "{r}");
        run(&d, &cfg, dirty);
        assert_eq!(ranks(&d), pairs(&[(N1, "77"), (N2, "null"), (N3, "5")]));

        // 只有卡片事件变了：名次沿用。
        let card = d.rows(&format!(
            "SELECT srs_idt(id) AS id FROM srs_cards_cache WHERE note_id = srs_id('{N1}')"
        ))[1][0]
            .clone();
        let r = d.apply(T0 + 2, vec![review("r1", &card, T0 + 2, 3, "learn")]);
        let dirty = Dirty::of_projection(&r);
        assert!(dirty.cards.contains(&card), "{r}");
        run(&d, &cfg, dirty);
        assert_eq!(ranks(&d), pairs(&[(N1, "77"), (N2, "null"), (N3, "5")]));

        // 显式字段指向不存在的字段：退回按名字认。
        let r = d.apply(
            T0 + 3,
            vec![edit("notetype", "NT", "freqField", json!("gone"))],
        );
        run(&d, &cfg, Dirty::of_projection(&r));
        assert_eq!(ranks(&d), pairs(&[(N1, "1"), (N2, "null"), (N3, "5")]));
    }

    fn sorts(d: &Device) -> Vec<(String, String)> {
        d.rows("SELECT srs_idt(id), sort_field FROM srs_notes_cache ORDER BY id")
            .into_iter()
            .skip(1)
            .map(|r| (r[0].clone(), r[1].clone()))
            .collect()
    }

    /// 笔记缓存的 `sort_field` 取笔记类型的排序字段（Anki `sortf`）：没设时第一个字段；设 `sortField` 后类型标脏、
    /// 成员笔记改取那个字段；指向的字段删了退回第一个字段。
    #[test]
    fn sort_field_follows_the_note_types_sort_field() {
        let d = Device::new("sort-field");
        let deck = crate::store::sync2::config::default_deck_id(P);
        let fdef = |name: &str, ord: i64| json!({"name": name, "ord": ord});
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                note_type("NT", json!({"createdAt": 1, "ntKind": "standard"})),
                edit("notetype", "NT", "fieldDef/fa", fdef("Id", 0)),
                edit("notetype", "NT", "fieldDef/fb", fdef("Word", 1)),
                edit(
                    "notetype",
                    "NT",
                    "tmplDef/t1",
                    json!({"name": "C", "ord": 0, "front": "{{Word}}"}),
                ),
                note(N1, "NT"),
                edit("note", N1, "f/fa", json!("0001")),
                edit("note", N1, "f/fb", json!("<b>猫</b>")),
            ],
        );
        let cfg = CacheConfig::parse(&json!({"defaultDeck": deck, "builtins": {}})).unwrap();
        run(
            &d,
            &cfg,
            Dirty {
                all_notes: true,
                ..Dirty::default()
            },
        );
        assert_eq!(sorts(&d), pairs(&[(N1, "0001")]));

        let r = d.apply(
            T0 + 1,
            vec![edit("notetype", "NT", "sortField", json!("fb"))],
        );
        let dirty = Dirty::of_projection(&r);
        assert!(dirty.note_types.contains("NT"), "{r}");
        run(&d, &cfg, dirty);
        assert_eq!(sorts(&d), pairs(&[(N1, "猫")]));

        let r = d.apply(
            T0 + 2,
            vec![edit(
                "notetype",
                "NT",
                "fieldDef/fb",
                json!({"name": "Word", "ord": 1, "deleted": true}),
            )],
        );
        run(&d, &cfg, Dirty::of_projection(&r));
        assert_eq!(sorts(&d), pairs(&[(N1, "0001")]));
    }

    /// 缓存签名的守卫（BUG-6145 审查）：签名正确性靠「[super::TypeInfo::cache_signature] 覆盖了 note_row / expected_cards /
    /// note_keys 从类型读的全部东西」。这里不看签名怎么写的，只看结果：任取两个类型 A、B，签名某一部分相同，对任意
    /// 笔记，那一部分对应的列必须逐项相同。以后 note_row 等对类型已有字段的读法变了而签名没同步，就会在这里红。
    mod signature_guard {
        use proptest::prelude::*;

        use crate::card_cache::CardFront;
        use crate::store::caches::{NoteInfo, TypeInfo, expected_cards, note_keys, note_row};

        const NOTE: &str = "0193a1b2-0000-7000-8000-000000000001";
        const FIELD_IDS: [&str; 3] = ["f1", "f2", "f3"];
        const NAMES: [&str; 3] = ["A", "B", "Deck"];
        /// 含：按名字取字段、特殊字段、条件段、否定条件段、语法错误、纯文本（判空时被略去）。
        const FRONTS: [&str; 7] = [
            "{{A}}",
            "{{B}}",
            "{{#A}}{{B}}{{/A}}",
            "{{^B}}{{A}}{{/B}}",
            "{{Deck}}",
            "text only",
            "{{#A}}",
        ];
        const VALUES: [&str; 4] = ["", "a", "{{c1::x}} {{c2::y}}", "{{c3::z}}"];

        /// 笔记类型里缓存行读的各组成部分，分开存放，方便只重抽其中几组做出「一部分相同」的对。
        #[derive(Clone, Debug)]
        struct Spec {
            /// 每个字段的名字下标（字段 ID 取 `FIELD_IDS` 前几个）。
            names: Vec<usize>,
            /// 每个模板的正面下标。
            fronts: Vec<usize>,
            term: Option<usize>,
            reading: Option<usize>,
            freq: Option<usize>,
            sort: Option<usize>,
            cloze: bool,
            deleted: bool,
        }

        fn spec() -> impl Strategy<Value = Spec> {
            (
                proptest::collection::vec(0..NAMES.len(), 1..=3),
                proptest::collection::vec(0..FRONTS.len(), 1..=2),
                // 下标 3 = 一个类型里不存在的字段 ID。
                proptest::option::of(0usize..4),
                proptest::option::of(0usize..4),
                proptest::option::of(0usize..4),
                proptest::option::of(0usize..4),
                any::<bool>(),
                any::<bool>(),
            )
                .prop_map(
                    |(names, fronts, term, reading, freq, sort, cloze, deleted)| Spec {
                        names,
                        fronts,
                        term,
                        reading,
                        freq,
                        sort,
                        cloze,
                        deleted,
                    },
                )
        }

        /// B = A 的拷贝，按 `take[i]` 把第 i 组换成 `fresh` 的（一半以上的组与 A 相同，签名才常常有一部分相同）。
        fn mix(a: &Spec, fresh: &Spec, take: [bool; 8]) -> Spec {
            Spec {
                names: if take[0] {
                    fresh.names.clone()
                } else {
                    a.names.clone()
                },
                fronts: if take[1] {
                    fresh.fronts.clone()
                } else {
                    a.fronts.clone()
                },
                term: if take[2] { fresh.term } else { a.term },
                reading: if take[3] { fresh.reading } else { a.reading },
                freq: if take[4] { fresh.freq } else { a.freq },
                sort: if take[5] { fresh.sort } else { a.sort },
                cloze: if take[6] { fresh.cloze } else { a.cloze },
                deleted: if take[7] { fresh.deleted } else { a.deleted },
            }
        }

        fn build(s: &Spec) -> TypeInfo {
            let id = |i: usize| {
                FIELD_IDS
                    .get(i)
                    .map_or_else(|| "gone".to_owned(), |f| (*f).to_owned())
            };
            TypeInfo {
                cloze: s.cloze,
                fields: s
                    .names
                    .iter()
                    .enumerate()
                    .map(|(i, n)| (FIELD_IDS[i].to_owned(), NAMES[*n].to_owned()))
                    .collect(),
                templates: s
                    .fronts
                    .iter()
                    .enumerate()
                    .map(|(i, f)| {
                        (
                            format!("t{i}"),
                            i as i64,
                            CardFront::parse(FRONTS[*f], &|_| None),
                        )
                    })
                    .collect(),
                term_field: s.term.map(id),
                reading_field: s.reading.map(id),
                freq_field: s.freq.map(id),
                sort_field: s.sort.map(id),
                deleted: s.deleted,
            }
        }

        fn note_of(values: &[usize; 3]) -> NoteInfo {
            NoteInfo::of(
                NOTE,
                &serde_json::json!({
                    "nt": "nt", "g": NOTE, "ca": 1,
                    "f": FIELD_IDS.iter().zip(values).map(|(f, v)| serde_json::json!([f, VALUES[*v]])).collect::<Vec<_>>(),
                }),
            )
        }

        proptest! {
            #![proptest_config(ProptestConfig::with_cases(2000))]

            #[test]
            fn equal_signature_part_means_equal_columns(
                a in spec(),
                fresh in spec(),
                take in any::<[bool; 8]>(),
                notes in proptest::collection::vec(any::<[usize; 3]>().prop_map(|v| v.map(|x| x % VALUES.len())), 1..6),
            ) {
                let b = mix(&a, &fresh, take);
                let (ta, tb) = (build(&a), build(&b));
                let (sa, sb) = (ta.cache_signature(), tb.cache_signature());
                for v in &notes {
                    let n = note_of(v);
                    if sa.note == sb.note {
                        prop_assert_eq!(
                            note_keys(&n.fields, Some(&ta)),
                            note_keys(&n.fields, Some(&tb)),
                            "笔记部分签名相同，note_keys 必须相同：{:?} / {:?}", a, b
                        );
                    }
                    if sa.cards == sb.cards {
                        prop_assert_eq!(
                            expected_cards(&n, &ta),
                            expected_cards(&n, &tb),
                            "卡部分签名相同，应有的卡必须相同：{:?} / {:?}", a, b
                        );
                        let (ra, rb) = (note_row(&n, Some(&ta)).unwrap(), note_row(&n, Some(&tb)).unwrap());
                        prop_assert_eq!((ra.gone, ra.freq), (rb.gone, rb.freq), "{:?} / {:?}", a, b);
                    }
                }
            }
        }
    }
}
