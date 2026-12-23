//! 别名表（设计 §5.3）：把 `gen4_ids::alias` 的判定落成派生表，读侧按规范 ID 归并。[Index] 的一部分——逐条维护时
//! [Index::settle] 在证据变了的时候重算，[Index::rebuild_all] 总是重算，两条路出来的行逐行相同。
//!
//! # 表
//!
//! - `alias_ix(col, id, canon, how)`：一个在操作里出现过的 ID 的规范 ID。只存两种行：规范 ID 不是它自己的
//!   （[A_SALTED] 带盐的根规则验上、[A_DERIVED] 由父 ID 派生验上、[A_FALLBACK] 旧并入的兜底 ID），与「按规则该验得上、
//!   却没验上」的（[A_UNVERIFIED]，`canon = id`；随机 ID 本来就不是派生的，不记）。表里没有的 ID，规范 ID 就是它自己。
//!   索引 `alias_canon(col, canon, id)` 只盖前一种：由规范 ID 找它的全部别名。
//! - `alias_writer_ix(col, name, origin)`：旧并入改了名的写入者（`merged-…`）里，验得上、且有「是同一套 seq」的
//!   正面证据的，归回最初的写入者。
//!
//! # 证据
//!
//! 别名表是「操作集合 + 盐集合 + 内置笔记类型表」的函数（判定规则只有 `gen4_ids` 那一份）。这里只负责把索引里的
//! 东西装成它要的证据：
//!
//! - 盐：集合的盐集合 = **本机信任的作者**写的带盐操作（Salts、Join；读入点在 `derive.rs` 的 `salts_of`，记在
//!   `salt_ix(col, k, salt)`）的盐之并。它是「操作集合 + 本机信任状态」的函数：重建与逐条维护算的是同一个并，
//!   `collections.salts` 只是它的缓存。操作集合只增，所以信任状态不变时盐只增不减；作者被本机拒绝（或还没确认）时
//!   它带来的盐不算，放行后算回来。信任状态不同的两台设备盐集合可以不同（与下面的清除同源：可检测，
//!   [Index::withheld_salts]）。
//! - 内置笔记类型表：内核持有（`gen4_ids::builtins`，只能追加）。不是宿主输入：别名表因此不随宿主版本、也不随哪台
//!   设备先给了哪一版而变。
//! - 笔记类型 / 笔记 / 牌组 / 卡 / profile 级实体：身份记录（`ent_ix`），并上修改记录里出现过的同种类实体（`reg_ix`）。
//!   定义史（`fieldDef/` `tmplDef/` 的 `ankiNum` / `name`）、笔记的 `noteType` 史、牌组的 `name` / `parent` 史取寄存器的
//!   **全部**写入（被支配的也算：证据是历史值）。卡再加 `historyFrom/<id>` 键里的 ID。
//! - 日志：`log_ix` 里 ID 与卡都是规范 UUID 的；`ankiId`、导入锚点的时刻、undo 点名的日志读操作体。
//! - 写入者：旧戳的 dot（写入者、seq、HLC 的物理时刻与计数）。只在闭包里出现过 `merged-…` 形状的名字时才扫
//!   （没有这种名字就没有东西可归）。
//!
//! 「已清除」的修改记录（`reg_ix.state` = [S_PURGED]）不算证据——按逻辑标记，不看它落没落成空洞，所以同一个操作集合
//! 加同一个信任状态，别名表逐行相同。信任状态不同的两台设备（一台不执行另一台信任的 Purge）证据不同、别名表可以
//! 不同（设计 §10 第 18 条；按答法 A：接受，但可检测）：[Index::hollowed] 列出本机见过 Purge（生效的、作者没被
//! 信任的都算）的、带自然键的那几种实体与本机还算数的证据条数，[Index::key_evidence] 回答「这个实体在本机还剩几条
//! 自然键证据」，上层拿一台设备的清单去另一台问、条数不同的就是会分叉的集合。
//!
//! 身份记录不受清除影响（`weigh.rs`），所以笔记的 `guid`、笔记类型的 `ankiNum` 清除后还在；丢的是定义史、
//! `noteType` 史、牌组的名字与父牌组史（设计 §10 第 19 条：证据变少时规范 ID 退回它自己）。
//!
//! # 重算与增量（设计 §10 第 13 条）
//!
//! 判定只有一份（`gen4_ids::alias::resolve`，纯函数）。逐条维护分三档：
//!
//! 1. **不改证据**（复习日志落在出现过的卡上、对出现过的实体改非证据键、标签、媒体；改字段 / 模板定义里不是自然键的
//!    部分——模板正文、调序、删除标记……）：什么都不做。定义寄存器的写入对证据只贡献三样：「(笔记类型, 定义 ID, 字段
//!    还是模板) 出现过」、它的 `ankiNum`、它的 `name`（[def_keys]；被支配的写入也算，证据是集合）。同一个寄存器此前
//!    已有没被清除的写入、新值的 `ankiNum` 与 `name` 也都在那些写入里出现过（[Index::def_evidence_known]），`resolve`
//!    的输入就逐项相同，别名表逐行相同。
//! 2. **只添了笔记 / 牌组 / 卡 / 日志的证据，或出现过的笔记类型上字段 / 模板定义的证据**（新建笔记、新卡的第一条复习、
//!    牌组改名、加字段 / 模板、字段 / 模板改名……，记在 [AliasDelta]）：收尾时先试**增量证明**（[Index::alias_probe]），
//!    证得出只写这一批自己的行，证不出退回第 3 档。
//! 3. 其余（拿走任何东西、清除状态或盐集合变了、写入者证据变了、笔记类型的身份记录、没出现过的笔记类型上的修改、
//!    别的种类的实体）：整表重算一次。大批灌入时用 [Index::hold_aliases] 攒到最后。
//!
//! 增量证明不另写一套判定：拿同一个 `resolve` 在一小份证据 P 上跑——P = 盐 + 内置表 + **全部**笔记类型（连同全部字段 /
//! 模板定义）与牌组 + 这一批的笔记与「新卡的提示笔记」的全部证据 + 新卡 + 这一批的日志 + 表里全部「候选行」
//! （[A_UNVERIFIED] 与 [A_FALLBACK]，既当卡又当叶子）。证得出的条件（任何一条不成立就整表重算）：
//!
//! - a. 候选行在 P 里一行不变（兜底行可以验不上：它归到的那个类不在 P 里）；
//! - b. 这一批自己的 ID（笔记、牌组、卡、派生形状的日志、字段 / 模板定义）在 P 里都验上了（随机 ID 除外：它验不上，
//!   也不会是谁的别名）；
//! - c. P 里每条笔记的别名类是全的：表里归到同一个规范 ID 的笔记都在 P 里，规范 ID 本身若是出现过的笔记也在 P 里；
//! - d. 借来的上下文（提示笔记、日志落的已出现过的卡、undo 点名的日志）在 P 里的规范 ID 与表里的相同；
//! - e. 这一批添了模板定义的证据时，表里没有一行 [A_UNVERIFIED]。
//!
//! 为什么这样就与整表重算逐行相同：表里一行的值只取决于它自己的自然键 + 盐（根规则）、它的父类（派生：字段 /
//! 模板看笔记类型，卡看笔记与模板，导入日志看卡，补的 undo 看被点名的日志）、或「它是哪个别名的兜底 ID」。
//! 笔记类型的根判定只看身份记录（`ankiNum`）与盐、不看定义，笔记的根判定只看 `guid` 与盐，这一批不添身份记录以外的
//! 根证据（新笔记的身份记录只牵动它自己的类，c 看着），所以①根规则验上的旧行不变（哈希相等是逐个 ID 的事）；
//! ②牌组的证据全在 P 里，牌组的结果就是整表重算的结果；③派生行只可能因为父类变了而变——变了父类的只有这一批的笔记，
//! 它们的类按 c 在 P 里是全的，由它们派生出来的、此前出现过的 ID 此前都验不上（父类不全）、都在候选行里，a 看着；
//! ④一个 ID 成了新的兜底 ID，它此前必是「出现过、验不上」的，也在候选行里，a 看着；⑤这一批自己的 ID 的结果在 P 里
//! 算得全（b、c、d 保证它用到的父类与上下文在 P 里与整表相同）；⑥定义证据（这一批添的字段 / 模板定义，所在笔记类型
//! 出现过）只改它所在笔记类型类的「定义自然键」与「出现过的定义」：多出来的定义类、它们在类每个别名下的值、类的兜底
//! 成员（[A_FALLBACK] 行，在候选行里）都在 P 里，出现过的定义 ID 也全在 P 里。由此能变的只有：这一批的定义 ID 自己
//! （b 看着、写回）；此前验不上的定义（候选行，a 看着）；定义的兜底闭包新认出、或整类并进来的 ID——兜底 ID 是 v5，
//! 不会是随机 ID，此前验上了就是两个不同的规则输入得同一个 ID，所以它此前只能是「出现过、验不上」的候选行，a 看着。
//! 字段不派生别的东西，到此为止。模板还派生卡：新模板类 × 这个笔记类型的每条笔记（多半不在 P 里）× 序号，连同这些卡
//! （没出现过的也算，`Limits::virtual_aliases`）的兜底链。其中等于某个出现过的 ID 的，同理此前只能是 [A_UNVERIFIED]
//! 行，e 要求表里没有这种行，所以没有一行会变；导入日志、补的 undo 按卡 / 日志的规范 ID 派生，卡没变它们也不变。内置
//! （带盐）笔记类型不另算：内置表只给类添自然键，P 里同样有。哈希碰撞（两个不同的规则输入得到同一个 ID）不在论证里，
//! 与整表重算本身对它的处理（记冲突、按验不上算）一样不追求。逐条维护 == 整表重算由 `parity.rs` 的到达方式重排
//! 与本文件的性质测试对所有场景钉住。
//!
//! 新卡的提示笔记从哪来：日志带的 `note`、卡片修改的调用方声明的笔记（[Index::alias_card_hint]，导入时 Dart 给每张
//! 新卡都带上）；都没带（日常改一张从没出现过的卡的牌组 / 暂停 / 新卡位置）就取缓存层 `cards` 行的 `note_id`
//! （[Index::card_parent_hint]），缓存层也没有（笔记是同一条写命令里前面才建的、缓存层还攒着没刷）就把等缓存层重算的
//! 笔记都当提示（[Index::pending_cache_notes]）。
//! 提示笔记连同它在表里的整个别名类并进 P。提示只往 P 里添证据，a–e 不变：提示错了、旧了、缺了（没配置缓存、卡 ID
//! 不是规范形）都只是证不出、退回整表重算，所以别名表不依赖缓存层的内容，只有「走不走增量」依赖它。不另建一张
//! 「卡 → 笔记」的反查表：一条笔记有哪些卡要看填空序号，序号来自字段内容（`card_cache::cloze_ordinals`），
//! 别名层不读字段，在这里再算一遍就是第二份「笔记有哪些卡」的判定；缓存层已经是那唯一一份（C8）。

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use rusqlite::{OptionalExtension, params};
use serde_json::{Value, json};

use super::derive::{Index, Ref, Reg, body_of};
use super::schema::sql;
use super::weigh::{S_DISTRUSTED, S_PURGED};
use crate::gen4::name::write_edit_key;
use crate::gen4::op::{Body4, Log4};
use crate::gen4::stamp::{HeritageStamp, StampHlc};
use crate::gen4_ids::alias::WriterBound;
use crate::gen4_ids::alias::{
    DeckEv, DefEv, Dot, Evidence, How, Limits, LogEv, NoteEv, NoteTypeEv, WriterEv, resolve,
    strict_id,
};
use crate::gen4_ids::rules;
use crate::sync2::codec::Writer;
use crate::sync2::id::{Id, Key};
use crate::sync2::op::EntKind;
use crate::sync2::vv::OpId;

/// `derive_cfg` 里归回写入者证据撑得住的范围的键：值是 `{存量名字: WriterBound}` 的 JSON（`{"upto": n, "own": [...]}`），没有归回的写入者 = 没有这一行
/// （[Index::rebuild_aliases] 写，`class.rs` 的 [Index::writer_aliases] 读）。
pub const WRITER_UPTO_KEY: &str = "aliasWriterUpto";

/// `alias_ix.how`：带盐的根规则验上。
pub const A_SALTED: i64 = 1;
/// `alias_ix.how`：由父 ID 按公式派生验上，规范 ID 按规范的父 ID 重算。
pub const A_DERIVED: i64 = 2;
/// `alias_ix.how`：旧并入的兜底 ID。
pub const A_FALLBACK: i64 = 3;
/// `alias_ix.how`：出现过、不是随机 ID、却没有一条规则验得上（`canon = id`）。
pub const A_UNVERIFIED: i64 = 4;

/// 旧并入改名的写入者的前缀（`gen4_ids::alias`；这里只用来问「有没有这种形状的名字」，判定不在这里）。
const MERGED_PREFIX: &str = "merged-";

const DECK: i64 = EntKind::Deck as i64;
const NOTE_TYPE: i64 = EntKind::NoteType as i64;
const NOTE: i64 = EntKind::Note as i64;
const CARD: i64 = EntKind::Card as i64;

/// 字段说明的键前缀（存成文本，不在紧凑键的前缀表里）。
const FIELD_DESC: &str = "fieldDesc/";

/// 修改键紧凑字节形的 tag（`gen4::name::write_edit_key`）。
const K_FIELD_DEF: u8 = 2;
const K_TMPL_DEF: u8 = 3;
const K_HISTORY_FROM: u8 = 4;

/// 随机 ID（UUIDv7）：不是任何规则派生出来的。
fn random(id: &[u8; 16]) -> bool {
    id[6] >> 4 == 7
}

fn key_bytes(key: &str) -> Vec<u8> {
    let mut w = Writer::new();
    write_edit_key(&mut w, key);
    w.into_vec()
}

/// 这个键上的写入是不是别名证据（文件头「证据」）。
fn evidence_key(ekind: i64, key: &[u8]) -> bool {
    match ekind {
        NOTE_TYPE => matches!(key.first(), Some(&K_FIELD_DEF | &K_TMPL_DEF)),
        NOTE => key == key_bytes("noteType"),
        DECK => key == key_bytes("name") || key == key_bytes("parent"),
        CARD => key.first() == Some(&K_HISTORY_FROM),
        _ => false,
    }
}

/// 紧凑键里嵌的那个 ID（tag 不是 0 的键）。
fn key_id(key: &[u8]) -> Option<Id> {
    <[u8; 16]>::try_from(key.get(1..17)?).ok().map(Id)
}

/// 字段 / 模板定义的一次写入带的自然键（`ankiNum`、`name`）：别名证据从定义值里只取这两项（[EvBuild::register]
/// 收、[Index::def_evidence_known] 比，同一份取法）。
fn def_keys(v: &Value) -> (Option<i64>, Option<&str>) {
    (v["ankiNum"].as_i64(), v["name"].as_str())
}

/// 修改键里嵌的 ID（`f/<字段>`、`fieldDef/<…>`、`tmplDef/<…>`、`historyFrom/<…>`、`fieldDesc/<…>`）换成 [text] 给的，
/// 别的键原样。[Index::canonical_key] 用它归一，`class.rs` 的 `legacy_config_for` 用它换回带盐 ID——「哪些键嵌着 ID」
/// 只写在这里。`fieldDesc/` 不在紧凑键的前缀表里（`gen4::name`，那张表是存储编码、冻结），按文本认：后面是规范形状的
/// UUID 才换。
pub(super) fn key_ids_by(
    key: &str,
    text: &dyn Fn(&str) -> Result<String, String>,
) -> Result<String, String> {
    if let Some(rest) = key.strip_prefix(FIELD_DESC) {
        if strict_id(rest).is_none() {
            return Ok(key.to_owned());
        }
        return Ok(format!("{FIELD_DESC}{}", text(rest)?));
    }
    let bytes = key_bytes(key);
    let (Some(id), true) = (key_id(&bytes), bytes.first() != Some(&0)) else {
        return Ok(key.to_owned());
    };
    Ok(format!("{}{}", &key[..key.len() - 36], text(&id.text())?))
}

/// 同一个日志（规范卡 + 规范日志 ID）的一份：操作里写的原值，与它在哪条操作里。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LogCopy {
    pub op: OpId,
    pub id: Ref,
    pub card: Ref,
    pub at: i64,
}

/// 本机见过 Purge 的、带自然键的实体（[Index::hollowed]）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Hollow {
    pub kind: EntKind,
    pub entity: Ref,
    /// 生效的 Purge。
    pub purges: Vec<OpId>,
    /// 作者还没被本机信任、不执行的 Purge。本机不清，但别的设备执行了它、传来的空洞本机照收（设计 §3.2「本机还
    /// 没有这个槽」），所以本机的证据也可能少了。
    pub distrusted: Vec<OpId>,
    /// 本机还算数的自然键证据有几条（= [Index::key_evidence]）。另一台设备对同一个实体答的条数与它不同，两边的
    /// 别名表就会分叉。
    pub evidence: u64,
    /// 已清除、还没落成空洞的自然键证据有几条（落成空洞之后就数不出来了：0 不代表它没带过）。
    pub pending: u64,
}

/// 别名表里各种行的条数（[Index::alias_counts]）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AliasCounts {
    pub salted: u64,
    pub derived: u64,
    pub fallback: u64,
    pub unverified: u64,
    pub writers: u64,
}

fn ent_kind(code: i64) -> Result<EntKind, String> {
    EntKind::ALL
        .get(code as usize)
        .copied()
        .ok_or_else(|| format!("gen4 alias: bad entity kind {code}"))
}

fn uuid(k: &Key) -> Option<[u8; 16]> {
    match Ref::of(k) {
        Ref::Uuid(b) => Some(b),
        Ref::Text(_) => None,
    }
}

/// 别名证据的半成品。整个集合（[Index::alias_evidence]）与证明增量的那一小份（[Index::alias_probe]）共用这一套
/// 「索引的一行 → 证据」的拼法，两边不会各拼各的。
struct EvBuild {
    seen: HashSet<Id>,
    note_types: BTreeMap<Id, NoteTypeEv>,
    notes: BTreeMap<(Id, Option<String>), Vec<Id>>,
    note_ids: BTreeSet<Id>,
    note_history: BTreeMap<Id, Vec<Id>>,
    decks: BTreeMap<Id, DeckEv>,
    cards: BTreeSet<Id>,
    other: BTreeSet<Id>,
    defs: BTreeMap<(Id, bool, Id), DefEv>,
    k_name: Vec<u8>,
    k_parent: Vec<u8>,
    k_note_type: Vec<u8>,
}

/// 一趟只读的按类读里别名表的查询结果（[Index::pass_memo]）：ID → 规范 ID、规范 ID → 别的成员。读快照里别名表
/// 不变，批量读（几千条笔记的字段键、几万条日志里嵌的卡 / 笔记 ID）不再每次各点查一遍（BUG-5572）。
#[derive(Default)]
pub(crate) struct PassMemo {
    pub(super) canon: HashMap<[u8; 16], [u8; 16]>,
    pub(super) aliases: HashMap<[u8; 16], Vec<Ref>>,
    /// 整张表里 `canon != id` 的行都在上面两项里了（[Index::alias_memo]）：查不到的就是它自己、没有别的成员。
    pub(super) whole: bool,
}

/// 要问的 ID 不少于这么多，才值得先看一眼整张别名表有没有几行改名（[Index::alias_memo]）。
const ALIAS_WHOLE_MIN: usize = 256;

impl EvBuild {
    fn new() -> Self {
        EvBuild {
            seen: HashSet::new(),
            note_types: BTreeMap::new(),
            notes: BTreeMap::new(),
            note_ids: BTreeSet::new(),
            note_history: BTreeMap::new(),
            decks: BTreeMap::new(),
            cards: BTreeSet::new(),
            other: BTreeSet::new(),
            defs: BTreeMap::new(),
            k_name: key_bytes("name"),
            k_parent: key_bytes("parent"),
            k_note_type: key_bytes("noteType"),
        }
    }

    fn note_type(&mut self, id: Id) -> &mut NoteTypeEv {
        self.note_types.entry(id).or_insert_with(|| NoteTypeEv {
            id,
            ..NoteTypeEv::default()
        })
    }

    fn deck(&mut self, id: Id) -> &mut DeckEv {
        self.decks.entry(id).or_insert_with(|| DeckEv {
            id,
            ..DeckEv::default()
        })
    }

    /// `ent_ix` 的一行（身份记录）。
    fn entity(&mut self, ix: &Index<'_, '_>, id: Id, kind: i64, k: i64) -> Result<(), String> {
        self.seen.insert(id);
        match kind {
            NOTE => {
                let p = ix.entity_data(k)?;
                self.note_ids.insert(id);
                let of = self
                    .notes
                    .entry((id, p["guid"].as_str().map(str::to_owned)))
                    .or_default();
                of.extend(p["noteTypeId"].as_str().and_then(strict_id));
            }
            NOTE_TYPE => {
                let p = ix.entity_data(k)?;
                let nt = self.note_type(id);
                nt.anki_num = nt.anki_num.or(p["ankiNum"].as_i64());
                nt.cloze |= p["ntKind"].as_str() == Some("cloze");
            }
            DECK => {
                self.deck(id);
            }
            CARD => {
                self.cards.insert(id);
            }
            _ => {
                self.other.insert(id);
            }
        }
        Ok(())
    }

    /// `reg_ix` 的一行（没被清除的修改记录；被支配的也是历史值）。
    fn register(
        &mut self,
        ix: &Index<'_, '_>,
        ekind: i64,
        ent: Id,
        key: &[u8],
        k: i64,
    ) -> Result<(), String> {
        self.seen.insert(ent);
        match ekind {
            DECK => {
                if key == self.k_name.as_slice() {
                    let name = ix.value_at(k)?;
                    self.deck(ent)
                        .names
                        .extend(name.as_str().map(str::to_owned));
                } else if key == self.k_parent.as_slice() {
                    let parent = ix.value_at(k)?;
                    self.deck(ent)
                        .parents
                        .extend(parent.as_str().and_then(strict_id));
                } else {
                    self.deck(ent);
                }
            }
            NOTE_TYPE => {
                self.note_type(ent);
                let is_field = match key.first() {
                    Some(&K_FIELD_DEF) => true,
                    Some(&K_TMPL_DEF) => false,
                    _ => return Ok(()),
                };
                let Some(def) = key_id(key) else {
                    return Ok(());
                };
                let v = ix.value_at(k)?;
                let (num, name) = def_keys(&v);
                let d = self
                    .defs
                    .entry((ent, is_field, def))
                    .or_insert_with(|| DefEv {
                        id: def,
                        ..DefEv::default()
                    });
                d.anki_nums.extend(num);
                d.names.extend(name.map(str::to_owned));
                self.seen.insert(def);
            }
            NOTE => {
                self.note_ids.insert(ent);
                if key == self.k_note_type.as_slice() {
                    let v = ix.value_at(k)?;
                    self.note_history
                        .entry(ent)
                        .or_default()
                        .extend(v.as_str().and_then(strict_id));
                }
            }
            CARD => {
                self.cards.insert(ent);
                if key.first() == Some(&K_HISTORY_FROM) {
                    if let Some(from) = key_id(key) {
                        self.cards.insert(from);
                        self.seen.insert(from);
                    }
                }
            }
            _ => {
                self.other.insert(ent);
            }
        }
        Ok(())
    }

    /// 一条日志操作（`log_ix` 里 ID 与卡都是 UUID 的那种）。
    fn log(&mut self, id: Id, card: Id, l: &Log4) -> LogEv {
        let revokes = l.revokes.as_ref().and_then(uuid).map(Id);
        if !random(&id.0) {
            self.seen.insert(id);
        }
        self.seen.insert(card);
        self.seen.extend(revokes.filter(|x| !random(&x.0)));
        LogEv {
            id,
            card,
            anki_revlog_id: l.anki_id,
            anchor_at: (l.kind == "importAnchor").then_some(l.at),
            revokes,
            remap_of: crate::anki_import_rules::remap_origin(&l.extra),
            deleted_anki_card: crate::anki_import_rules::deleted_card_origin(&l.extra),
        }
    }

    /// 收尾：[ev] 带着盐、内置表、日志、写入者，这里补上实体那几类。
    fn finish(self, mut ev: Evidence) -> (Evidence, HashSet<Id>) {
        let EvBuild {
            mut seen,
            mut note_types,
            mut notes,
            note_ids,
            note_history,
            decks,
            cards,
            other,
            defs,
            ..
        } = self;
        for ((nt, is_field, _), d) in defs {
            let t = note_types.entry(nt).or_insert_with(|| NoteTypeEv {
                id: nt,
                ..NoteTypeEv::default()
            });
            if is_field {
                t.fields.push(d);
            } else {
                t.templates.push(d);
            }
        }
        let recorded: BTreeSet<Id> = notes.keys().map(|(id, _)| *id).collect();
        for id in note_ids {
            if !recorded.contains(&id) {
                notes.insert((id, None), Vec::new());
            }
        }
        ev.notes = notes
            .into_iter()
            .map(|((id, guid), mut note_types)| {
                note_types.extend(note_history.get(&id).into_iter().flatten().copied());
                NoteEv {
                    id,
                    guid,
                    note_types,
                    cloze_ords: Vec::new(),
                }
            })
            .collect();
        ev.note_types = note_types.into_values().collect();
        ev.decks = decks.into_values().collect();
        ev.cards = cards.into_iter().collect();
        ev.other_ids = other.into_iter().collect();
        seen.extend(ev.cards.iter().copied());
        (ev, seen)
    }
}

/// 别名表里一个 ID 的那一行（`how` 码）；None = 不存（规范 ID 是它自己且验上了 / 随机 ID / 没在操作里出现过）。
/// 整表重算与增量写回共用。
fn alias_row(id: &Id, canon: &Id, how: How, seen: &HashSet<Id>) -> Option<i64> {
    let code = match how {
        How::Salted { .. } => A_SALTED,
        How::Derived => A_DERIVED,
        How::Fallback { .. } => A_FALLBACK,
        How::Unverified(_) if !random(&id.0) => A_UNVERIFIED,
        How::Unverified(_) | How::Canonical | How::Unknown => return None,
    };
    // 规范 ID 是它自己的验上了也不用记；算得出、却没在操作里出现过的（别的盐下的值）没有人会来查。
    if (canon == id && code != A_UNVERIFIED) || !seen.contains(id) {
        return None;
    }
    Some(code)
}

/// 这一批里改了别名证据、但未必要整表重算的东西（[Index::alias_probe] 来证明）。只收「添」：拿走任何东西、清除
/// 状态或盐集合变了、写入者的证据变了、笔记类型的身份记录、没出现过的笔记类型上的修改、别的种类的实体，一律整表重算。
#[derive(Default)]
pub(crate) struct AliasDelta {
    /// 身份记录或 `noteType` 史变了的笔记。
    notes: BTreeSet<Id>,
    /// 身份记录或名字 / 父牌组史变了的牌组。
    decks: BTreeSet<Id>,
    /// 新出现的卡 → 它可能属于的笔记（日志里写的 `note`；只是提示：猜错了证明不过、退回整表重算）。
    cards: BTreeMap<Id, BTreeSet<Id>>,
    /// 改了证据的日志（落在没出现过的卡上，或 ID 是派生形状的）。
    logs: Vec<LogEv>,
    /// 添了证据的字段 / 模板定义（所在笔记类型此前已出现过）：定义 ID → 是不是模板（模板还派生卡，证明条件 e）。
    defs: BTreeMap<Id, bool>,
}

impl AliasDelta {
    pub(crate) fn is_empty(&self) -> bool {
        self.notes.is_empty()
            && self.decks.is_empty()
            && self.cards.is_empty()
            && self.logs.is_empty()
            && self.defs.is_empty()
    }
}

impl Index<'_, '_> {
    // ------------------------------------------------------------ 宿主输入

    /// 大批灌入时把别名表的重算攒到最后：打开期间 [Index::settle] 不重算，关掉后的下一次 [Index::settle] 补上。
    /// 攒着的时候别名表是旧的（[Index::aliases_stale]）；只在同一个 [Index] 活着的期间有效。
    pub fn hold_aliases(&mut self, on: bool) {
        self.alias_held = on;
    }

    /// 之前的事务攒着别名表没重算就提交了（[Index::hold_aliases]，只有还没建完的重建集合这样做）：这一趟收尾整表重算。
    pub(super) fn force_aliases(&mut self) {
        self.alias_held = false;
        self.alias_dirty = true;
        self.salts_dirty = true;
    }

    /// 证据变了（或者带盐的操作进出过、还没看盐集合变没变），别名表还没重算。
    pub fn aliases_stale(&self) -> bool {
        self.alias_dirty || self.salts_dirty || !self.alias_delta.is_empty()
    }

    // ------------------------------------------------------------ 盐集合

    /// `salt_ix` 里的全部行：(盐, 带它的操作)。
    fn salt_rows(&self) -> Result<Vec<(String, OpId)>, String> {
        let rows: Vec<(String, i64)> = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached("SELECT salt, k FROM salt_ix WHERE col = ?1 ORDER BY salt, k")
                .map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| Ok((r.get(0)?, r.get(1)?)))
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        rows.into_iter()
            .map(|(salt, k)| Ok((salt, self.t.id_of_key(k)?)))
            .collect()
    }

    /// 盐集合 = 受信作者的带盐操作之并。变了就改缓存、标记别名表要重算。
    pub(super) fn settle_salts(&mut self) -> Result<bool, String> {
        let mut salts: BTreeSet<String> = BTreeSet::new();
        for (salt, op) in self.salt_rows()? {
            if !self.distrusts(&op.device)? {
                salts.insert(salt);
            }
        }
        let changed = self.t.set_salts(self.col, &salts)?;
        self.alias_dirty |= changed;
        Ok(changed)
    }

    /// 只有本机不信任的作者带来的盐：(盐, 带它的操作)。这些盐在信任它们的设备上算数——两边的别名表可以因此不同
    /// （设计 §10 第 17 / 18 条：接受，但上层要看得见）。
    pub fn withheld_salts(&mut self) -> Result<Vec<(String, Vec<OpId>)>, String> {
        let held: BTreeSet<String> = self.salts()?.into_iter().collect();
        let mut out: BTreeMap<String, Vec<OpId>> = BTreeMap::new();
        for (salt, op) in self.salt_rows()? {
            if !held.contains(&salt) {
                out.entry(salt).or_default().push(op);
            }
        }
        Ok(out.into_iter().collect())
    }

    // ------------------------------------------------------------ 逐条维护：这条操作改不改证据

    /// `touch` 在动索引之前调（[add] = 进日志，否则是拿走）。
    pub(super) fn alias_touch(&mut self, k: i64, body: &Body4, add: bool) -> Result<(), String> {
        if self.alias_dirty || self.alias_neutral(k, body, add)? {
            return Ok(());
        }
        if !(add && self.alias_delta_take(body)?) {
            self.alias_dirty = true;
        }
        Ok(())
    }

    /// 一条带旧戳的记录进出日志（修改，或副本记录）：它的 dot 会不会改写入者的判定。
    pub(super) fn alias_stamp(&mut self, s: &HeritageStamp) -> Result<(), String> {
        if !self.alias_dirty {
            self.alias_dirty = self.writer_sensitive(s)?;
        }
        Ok(())
    }

    /// 清除状态变了的修改记录：证据多了或少了一条。
    pub(super) fn alias_purge_flipped(&mut self) {
        self.alias_dirty = true;
        // 判成已清除的行不再算出现过（[Index::observed]）。
        self.observed.clear();
    }

    fn alias_neutral(&mut self, k: i64, body: &Body4, add: bool) -> Result<bool, String> {
        match body {
            // 身份记录是根证据。
            Body4::Entity { id, .. } => Ok(uuid(id).is_none()),
            Body4::Edit(ed) => {
                if let Some(s) = &ed.stamp {
                    if self.writer_sensitive(s)? {
                        return Ok(false);
                    }
                }
                let reg = Reg::new(ed.kind, &ed.entity, &ed.key);
                let Ref::Uuid(_) = reg.ent else {
                    return Ok(true);
                };
                if !add {
                    // 拿走的是已清除的：它本来就不算证据。
                    return Ok(self.reg_state(&reg, k)? == Some(S_PURGED));
                }
                if evidence_key(reg.ekind, &reg.key) {
                    return match reg.ekind {
                        NOTE_TYPE => self.def_evidence_known(&reg, &ed.value),
                        _ => Ok(false),
                    };
                }
                self.entity_seen_before(reg.ekind, reg.ent)
            }
            Body4::Log(l) => {
                if !add {
                    return Ok(uuid(&l.id).is_none() || uuid(&l.card).is_none());
                }
                self.log_neutral(l)
            }
            // 带盐的操作由读入点（`touch`）按盐集合变没变来标；标签、媒体、Purge、Checkpoint……不带别名证据
            // （Purge 的作用经清除状态的变化进来）。
            _ => Ok(true),
        }
    }

    /// 一条新日志只在这些都成立时不改证据：它的 ID 是随机的（不会被任何派生规则验上）、它的卡已经是出现过的卡、
    /// undo 点名的日志已经出现过、它自己在任何盐下的兜底 ID 都不是一个「出现过却没验上」的 ID。
    fn log_neutral(&mut self, l: &Log4) -> Result<bool, String> {
        let (Some(id), Some(card)) = (uuid(&l.id), uuid(&l.card)) else {
            return Ok(true);
        };
        if !random(&id) || !self.card_observed(&Ref::Uuid(card))? {
            return Ok(false);
        }
        if let Some(r) = l.revokes.as_ref().and_then(uuid) {
            if !self.log_observed(&Ref::Uuid(r))? {
                return Ok(false);
            }
        }
        let salts = self.t.salts(self.col)?;
        if salts.is_empty() || self.log_observed(&Ref::Uuid(id))? {
            return Ok(true);
        }
        let text = Id(id).text();
        for s in salts.iter() {
            if *s == text {
                return Ok(false);
            }
            let f = rules::merge_fallback(s, &text);
            if self.alias_how(&f)? == Some(A_UNVERIFIED) {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// 一条字段 / 模板定义的写入带的证据是不是早就有了（文件头「重算与增量」第 1 档）：同一个寄存器（同一个笔记类型、
    /// 同一个定义键）此前已有没被清除的写入（「这个定义出现过」已在证据里），且新值的 `ankiNum`、`name`（[def_keys]；
    /// 没有的那项不添证据）都在那些写入里出现过。改模板正文、调序、标删除都是这样：只改不是自然键的部分。
    fn def_evidence_known(&self, reg: &Reg, value: &str) -> Result<bool, String> {
        let v: Value = serde_json::from_str(value).unwrap_or(Value::Null);
        let (mut num, name) = def_keys(&v);
        let mut name = name.map(str::to_owned);
        let ks: Vec<i64> = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT k FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 AND key = ?4 AND state != ?5 \
                     ORDER BY k DESC",
                )
                .map_err(sql)?;
            let rows = stmt
                .query_map(
                    params![self.col, reg.ekind, reg.ent, reg.key, S_PURGED],
                    |r| r.get(0),
                )
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        if ks.is_empty() {
            return Ok(false);
        }
        for k in ks {
            if num.is_none() && name.is_none() {
                break;
            }
            let w = self.value_at(k)?;
            let (n, s) = def_keys(&w);
            if num.is_some() && num == n {
                num = None;
            }
            if name.is_some() && name.as_deref() == s {
                name = None;
            }
        }
        Ok(num.is_none() && name.is_none())
    }

    pub(super) fn salts(&self) -> Result<Vec<String>, String> {
        Ok(self.t.salts(self.col)?.to_vec())
    }

    /// 笔记 [id]（身份记录的数据 [data]）是不是这个集合里全新的一条，而且用不着收尾就能断定：ID 是它 `guid` 的规范 ID，
    /// 能归到它的 ID——每个盐下的值、它们与它自己在每个盐下的兜底值——在这个集合里连同它自己都没有过身份记录、修改、
    /// 标签。是 = 这几个 ID（含它自己），否则 None（该收尾后再查）。
    ///
    /// 规范笔记 ID 是根规则直接验上的（`gen4_ids::alias` `root_notes`）：别的证据改变不了它的规范 ID，归得到它的又只有
    /// 上面这些；更深一层的兜底要先有上面某一个出现过。所以在这几个 ID 有行之前，它的定义与标签就是「没有」，与这条命令
    /// 前面还有多少写入没收尾无关。写命令「先写后读」用它省掉逐条笔记的收尾（`cmd/writes.rs` `apply_in`）。
    pub(super) fn brand_new_note(&self, id: &Ref, data: &str) -> Result<Option<Vec<Ref>>, String> {
        // 盐集合这一批还会变：能归到它的 ID 列不全。
        if self.salts_dirty {
            return Ok(None);
        }
        let Ref::Uuid(b) = id else {
            return Ok(None);
        };
        let own = Id(*b);
        let guid = serde_json::from_str::<Value>(data)
            .ok()
            .and_then(|d| d["guid"].as_str().map(str::to_owned));
        let Some(guid) = guid.filter(|g| rules::note(rules::CANONICAL, g) == own) else {
            return Ok(None);
        };
        let salts = self.t.salts(self.col)?;
        let mut ids = vec![own];
        ids.extend(salts.iter().map(|s| rules::note(Some(s.as_str()), &guid)));
        for x in ids.clone() {
            ids.extend(salts.iter().map(|s| rules::merge_fallback(s, &x.text())));
        }
        let refs: Vec<Ref> = ids.into_iter().map(|x| Ref::Uuid(x.0)).collect();
        for r in &refs {
            if self.entity_observed(NOTE, r)? {
                return Ok(None);
            }
        }
        Ok((!self.any_tag_ops(&refs)?).then_some(refs))
    }

    /// 这几个（原值）笔记 ID 里有没有哪个有过标签操作。
    pub(super) fn any_tag_ops(&self, notes: &[Ref]) -> Result<bool, String> {
        for n in notes {
            let any: bool = self
                .t
                .conn()
                .prepare_cached("SELECT EXISTS(SELECT 1 FROM tag_ix WHERE col = ?1 AND note = ?2)")
                .map_err(sql)?
                .query_row(params![self.col, n], |r| r.get(0))
                .map_err(sql)?;
            if any {
                return Ok(true);
            }
        }
        Ok(false)
    }

    /// [Index::entity_observed]，答「是」的记进 [Index::observed]：一批里同一个实体的修改（换笔记类型一条笔记二十几个
    /// 字段、批量改字段）只查一次索引。记住的「是」在下一次拿走行或判出清除之前一直成立（字段注释）。
    fn entity_seen_before(&mut self, ekind: i64, ent: Ref) -> Result<bool, String> {
        let key = (ekind, ent);
        if self.observed.contains(&key) {
            return Ok(true);
        }
        let seen = self.entity_observed(key.0, &key.1)?;
        if seen {
            self.observed.insert(key);
        }
        Ok(seen)
    }

    /// 这个实体是不是已经在同种类的证据里（身份记录，或一条没被清除的修改记录）。
    fn entity_observed(&self, ekind: i64, ent: &Ref) -> Result<bool, String> {
        #[cfg(test)]
        super::derive::cost::bump(&super::derive::cost::OBSERVED_QUERIES);
        self.t
            .conn()
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 AND state != ?4) \
                 OR EXISTS(SELECT 1 FROM ent_ix WHERE col = ?1 AND id = ?3 AND kind = ?2)",
            )
            .map_err(sql)?
            .query_row(params![self.col, ekind, ent, S_PURGED], |r| r.get(0))
            .map_err(sql)
    }

    fn card_observed(&mut self, card: &Ref) -> Result<bool, String> {
        if self.run_seen.cards.contains(card) || self.entity_seen_before(CARD, card.clone())? {
            return Ok(true);
        }
        self.t
            .conn()
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM log_ix WHERE col = ?1 AND card = ?2 AND typeof(id) = 'blob')",
            )
            .map_err(sql)?
            .query_row(params![self.col, card], |r| r.get(0))
            .map_err(sql)
    }

    fn log_observed(&self, id: &Ref) -> Result<bool, String> {
        if self.run_seen.logs.contains(id) {
            return Ok(true);
        }
        self.t
            .conn()
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM log_ix WHERE col = ?1 AND id = ?2 AND typeof(card) = 'blob')",
            )
            .map_err(sql)?
            .query_row(params![self.col, id], |r| r.get(0))
            .map_err(sql)
    }

    fn alias_how(&self, id: &Id) -> Result<Option<i64>, String> {
        self.t
            .conn()
            .prepare_cached("SELECT how FROM alias_ix WHERE col = ?1 AND id = ?2")
            .map_err(sql)?
            .query_row(params![self.col, id.0.as_slice()], |r| r.get(0))
            .optional()
            .map_err(sql)
    }

    /// 闭包里（= 现有旧戳的 dot 与上下文里）有没有 `merged-…` 形状的写入者。没有就没有写入者可归，旧戳的 dot
    /// 不是证据。
    fn merged_known(&mut self) -> Result<bool, String> {
        Ok(self.closures()?.values().any(|(_, d)| {
            d.vv.keys()
                .chain(d.cloud.keys())
                .any(|w| w.starts_with(MERGED_PREFIX))
        }))
    }

    fn writer_sensitive(&mut self, s: &HeritageStamp) -> Result<bool, String> {
        if s.writer.starts_with(MERGED_PREFIX)
            || s.ctx
                .entries()
                .iter()
                .any(|e| e.writer.starts_with(MERGED_PREFIX))
        {
            return Ok(true);
        }
        self.merged_known()
    }

    // ------------------------------------------------------------ 重算

    fn entity_data(&self, k: i64) -> Result<Value, String> {
        Ok(self
            .t
            .entry_by_key(k)?
            .and_then(|e| body_of(&e))
            .and_then(|b| match b {
                Body4::Entity { data, .. } => serde_json::from_str(&data).ok(),
                _ => None,
            })
            .unwrap_or(Value::Null))
    }

    fn value_at(&self, k: i64) -> Result<Value, String> {
        Ok(self
            .t
            .edit_value(k)?
            .and_then(|v| serde_json::from_str(&v).ok())
            .unwrap_or(Value::Null))
    }

    /// 装证据（整个集合）。第二项是「出现过的 ID」里可能有别名行的那些（日志的随机 ID 不收：它们不会是别名）。
    fn alias_evidence(&mut self) -> Result<(Evidence, HashSet<Id>), String> {
        let (t, col) = (self.t, self.col);
        let conn = t.conn();
        let mut b = EvBuild::new();

        // 身份记录（清除不碰它们）。
        {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT id, kind, k FROM ent_ix WHERE col = ?1 AND typeof(id) = 'blob' ORDER BY id, k",
                )
                .map_err(sql)?;
            let mut rows = stmt.query([col]).map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let id = Id(r.get::<_, [u8; 16]>(0).map_err(sql)?);
                let (kind, k): (i64, i64) = (r.get(1).map_err(sql)?, r.get(2).map_err(sql)?);
                b.entity(self, id, kind, k)?;
            }
        }

        // 修改记录：没被清除的全部写入（被支配的也是历史值）。
        {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT ekind, ent, key, k FROM reg_ix \
                     WHERE col = ?1 AND state != ?2 AND typeof(ent) = 'blob' ORDER BY ekind, ent, key, k",
                )
                .map_err(sql)?;
            let mut rows = stmt.query(params![col, S_PURGED]).map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let ekind: i64 = r.get(0).map_err(sql)?;
                let ent = Id(r.get::<_, [u8; 16]>(1).map_err(sql)?);
                let key = r
                    .get_ref(2)
                    .map_err(sql)?
                    .as_blob()
                    .map_err(|e| e.to_string())?;
                let k: i64 = r.get(3).map_err(sql)?;
                b.register(self, ekind, ent, key, k)?;
            }
        }

        // 日志。
        let mut logs: Vec<LogEv> = Vec::new();
        {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT id, card, k FROM log_ix \
                     WHERE col = ?1 AND typeof(id) = 'blob' AND typeof(card) = 'blob' ORDER BY card, at, k",
                )
                .map_err(sql)?;
            let mut rows = stmt.query([col]).map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let id = Id(r.get::<_, [u8; 16]>(0).map_err(sql)?);
                let card = Id(r.get::<_, [u8; 16]>(1).map_err(sql)?);
                let k: i64 = r.get(2).map_err(sql)?;
                let Some(Body4::Log(l)) = t.entry_by_key(k)?.and_then(|e| body_of(&e)) else {
                    return Err(format!("gen4 alias: log_ix row {k} is not a log"));
                };
                logs.push(b.log(id, card, &l));
            }
        }

        // 写入者：有 `merged-…` 形状的名字才值得扫旧戳。
        let mut writers: BTreeMap<String, (Vec<Dot>, Vec<u64>)> = BTreeMap::new();
        let devices = t.devices(col)?;
        if self.merged_known()? {
            for d in &devices {
                t.for_each_stamp(col, &d.id, u64::MAX, |_, s| {
                    if s.seq <= 0 {
                        return Ok(());
                    }
                    let (dots, raw) = match writers.get_mut(&s.writer) {
                        Some(d) => d,
                        None => writers.entry(s.writer.clone()).or_default(),
                    };
                    match &s.hlc {
                        StampHlc::Parsed {
                            physical, counter, ..
                        } => dots.push(Dot {
                            seq: s.seq as u64,
                            physical: *physical,
                            counter: *counter,
                        }),
                        StampHlc::Raw(_) => raw.push(s.seq as u64),
                    }
                    Ok(())
                })?;
            }
        }

        let ev = Evidence {
            salts: self.salts()?,
            builtins: crate::gen4_ids::builtins::builtin_note_types(),
            writer_hints: devices.iter().map(|d| d.id.text()).collect(),
            logs,
            writers: writers
                .into_iter()
                .map(|(name, (dots, raw))| WriterEv { name, dots, raw })
                .collect(),
            ..Evidence::default()
        };
        Ok(b.finish(ev))
    }

    /// 一条改了证据的「添」能不能记进 [AliasDelta]（false = 这一批整表重算）。
    fn alias_delta_take(&mut self, body: &Body4) -> Result<bool, String> {
        match body {
            Body4::Entity { kind, id, .. } => {
                let Some(id) = uuid(id).map(Id) else {
                    return Ok(true);
                };
                match kind {
                    EntKind::Note => {
                        self.alias_delta.notes.insert(id);
                    }
                    EntKind::Deck => {
                        self.alias_delta.decks.insert(id);
                    }
                    EntKind::Card => {
                        self.alias_delta.cards.entry(id).or_default();
                    }
                    _ => return Ok(false),
                }
                Ok(true)
            }
            Body4::Edit(ed) => {
                if let Some(s) = &ed.stamp {
                    if self.writer_sensitive(s)? {
                        return Ok(false);
                    }
                }
                let Some(ent) = uuid(&ed.entity).map(Id) else {
                    return Ok(true);
                };
                match ed.kind {
                    EntKind::Note => {
                        self.alias_delta.notes.insert(ent);
                    }
                    EntKind::Deck => {
                        self.alias_delta.decks.insert(ent);
                    }
                    EntKind::Card => {
                        self.alias_delta.cards.entry(ent).or_default();
                        let reg = Reg::new(ed.kind, &ed.entity, &ed.key);
                        if reg.key.first() == Some(&K_HISTORY_FROM) {
                            if let Some(from) = key_id(&reg.key) {
                                self.alias_delta.cards.entry(from).or_default();
                            }
                        }
                    }
                    EntKind::NoteType => {
                        // 字段 / 模板定义（文件头「重算与增量」⑥）。笔记类型没出现过的（它自己成了出现过的 ID）、
                        // 别的键（笔记类型第一次出现在修改里），整表重算。
                        let reg = Reg::new(ed.kind, &ed.entity, &ed.key);
                        let is_template = match reg.key.first() {
                            Some(&K_FIELD_DEF) => false,
                            Some(&K_TMPL_DEF) => true,
                            _ => return Ok(false),
                        };
                        let Some(def) = key_id(&reg.key) else {
                            return Ok(false);
                        };
                        if !self.entity_seen_before(NOTE_TYPE, reg.ent)? {
                            return Ok(false);
                        }
                        *self.alias_delta.defs.entry(def).or_default() |= is_template;
                    }
                    _ => return Ok(false),
                }
                Ok(true)
            }
            Body4::Log(l) => {
                let (Some(id), Some(card)) = (uuid(&l.id), uuid(&l.card)) else {
                    return Ok(true);
                };
                let revokes = l.revokes.as_ref().and_then(uuid);
                if let Some(r) = revokes {
                    // undo 点名一条还没出现过的派生日志：那条日志的规范 ID 证明里拿不到。
                    if !random(&r) && !self.log_observed(&Ref::Uuid(r))? {
                        return Ok(false);
                    }
                }
                if !self.card_observed(&Ref::Uuid(card))? {
                    let hints = self.alias_delta.cards.entry(Id(card)).or_default();
                    hints.extend(l.note.as_ref().and_then(uuid).map(Id));
                }
                self.alias_delta.logs.push(LogEv {
                    id: Id(id),
                    card: Id(card),
                    anki_revlog_id: l.anki_id,
                    anchor_at: (l.kind == "importAnchor").then_some(l.at),
                    revokes: revokes.map(Id),
                    remap_of: crate::anki_import_rules::remap_origin(&l.extra),
                    deleted_anki_card: crate::anki_import_rules::deleted_card_origin(&l.extra),
                });
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    /// 收尾时的别名表：证据「只添了 [AliasDelta] 里那些」就先试着证明不必整表重算（[Index::alias_probe]），证不出、
    /// 或有别的变化就整表重算。返回 (写了几行, 是不是证出来的, 是不是整表重算了)。
    pub(super) fn settle_aliases(&mut self) -> Result<(u64, bool, bool), String> {
        if self.alias_held {
            return Ok((0, false, false));
        }
        if !self.alias_dirty && !self.alias_delta.is_empty() {
            let delta = std::mem::take(&mut self.alias_delta);
            if let Some(n) = self.alias_probe(&delta)? {
                return Ok((n, true, false));
            }
            self.alias_dirty = true;
        }
        if self.alias_dirty {
            // 表变了的那几行牵动的 ID 要重看：缓存层按规范 ID 建（`cache.rs`），扣住按别名类判（`weigh.rs`
            // [Index::weigh_rest]）。后者不论物化没物化缓存都要，所以总是记。
            self.alias_snapshot()?;
            let n = self.rebuild_aliases()?;
            self.alias_diff()?;
            return Ok((n, false, true));
        }
        Ok((0, false, false))
    }

    /// 一张新卡（这一批里没带提示笔记的）的父笔记提示：缓存层 `cards` 行的 `note_id`（`cache.rs`：「存在的笔记应有
    /// 的卡」按规范 ID 物化，从没出现在操作里的卡也有行）。只是提示：缓存是上一次收尾的结果、可能旧，没配置缓存时
    /// 没有行，卡 ID 不是规范形时查不到——这些情况证明照样证不出、退回整表重算，只慢不错（文件头「重算与增量」）。
    fn card_parent_hint(&self, card: &Id) -> Result<Option<Id>, String> {
        let note: Option<Ref> = self
            .t
            .conn()
            .prepare_cached("SELECT note_id FROM cards WHERE col = ?1 AND id = ?2")
            .map_err(sql)?
            .query_row(params![self.col, Ref::Uuid(card.0)], |r| r.get(0))
            .optional()
            .map_err(sql)?;
        Ok(match note {
            Some(Ref::Uuid(b)) => Some(Id(b)),
            _ => None,
        })
    }

    /// 还在等缓存层重算的笔记（[Index::dirt] 里的笔记，与身份记录进出过、现在是笔记的 ID）：写命令里只读派生索引的读
    /// 不刷缓存层（`derive.rs` [Index::settle_derived]），这条命令里前面新建的笔记还没有 `cards` 行，
    /// [Index::card_parent_hint] 查不到它们的卡。
    fn pending_cache_notes(&self) -> Result<Vec<Id>, String> {
        let mut out: BTreeSet<Id> = BTreeSet::new();
        for (kind, ent) in &self.dirt.entities {
            if let (true, Ref::Uuid(b)) = (*kind == NOTE, ent) {
                out.insert(Id(*b));
            }
        }
        for id in &self.dirt.ids {
            if let Ref::Uuid(b) = id {
                if self.entity_observed(NOTE, id)? {
                    out.insert(Id(*b));
                }
            }
        }
        Ok(out.into_iter().collect())
    }

    /// 调用方声明的「这张卡是这条笔记的」（`apply` / `import_drafts` 输入里卡片修改带的 `note`，`cmd/writes.rs`
    /// [Item::card_note]）：与日志带的 `note` 一样记成新卡的提示（只添证据，文件头「新卡的提示笔记从哪来」）。卡没进
    /// [AliasDelta]（已出现过、或这一批已要整表重算）就不用记。
    pub(super) fn alias_card_hint(&mut self, card: &Key, note: &Key) {
        if self.alias_dirty {
            return;
        }
        let (Some(c), Some(n)) = (uuid(card), uuid(note)) else {
            return;
        };
        if let Some(h) = self.alias_delta.cards.get_mut(&Id(c)) {
            h.insert(Id(n));
        }
    }

    /// 提示笔记 [n] 所在别名类的全部成员（表里的规范 ID 与归到它的每个 ID）：证明条件 c 要 P 里每条笔记的类是全的，
    /// 只并进一个成员的话类不全、照样证不出。
    fn hint_class(&self, n: &Id) -> Result<Vec<Id>, String> {
        let canon = self.stored_canon(n)?.unwrap_or(*n);
        let mut out = vec![*n, canon];
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(
                "SELECT id FROM alias_ix WHERE col = ?1 AND canon = ?2 AND canon != id ORDER BY id",
            )
            .map_err(sql)?;
        let mut rows = stmt
            .query(params![self.col, canon.0.as_slice()])
            .map_err(sql)?;
        while let Some(r) = rows.next().map_err(sql)? {
            out.push(Id(r.get::<_, [u8; 16]>(0).map_err(sql)?));
        }
        Ok(out)
    }

    /// 整表重算之前把这个集合的别名表抄进连接的临时表（[Index::alias_diff] 用；同一个事务里，回滚一起回滚）。
    fn alias_snapshot(&self) -> Result<(), String> {
        let conn = self.t.conn();
        conn.execute_batch(
            "CREATE TEMP TABLE IF NOT EXISTS alias_before (id BLOB PRIMARY KEY, canon BLOB NOT NULL) WITHOUT ROWID;
             CREATE TEMP TABLE IF NOT EXISTS alias_writer_before (name TEXT PRIMARY KEY, origin TEXT NOT NULL) WITHOUT ROWID;
             DELETE FROM temp.alias_before;
             DELETE FROM temp.alias_writer_before;",
        )
        .map_err(sql)?;
        conn.prepare_cached(
            "INSERT INTO temp.alias_before (id, canon) SELECT id, canon FROM main.alias_ix WHERE col = ?1",
        )
        .map_err(sql)?
        .execute([self.col])
        .map_err(sql)?;
        conn.prepare_cached(
            "INSERT INTO temp.alias_writer_before (name, origin) \
             SELECT name, origin FROM main.alias_writer_ix WHERE col = ?1",
        )
        .map_err(sql)?
        .execute([self.col])
        .map_err(sql)?;
        Ok(())
    }

    /// 重算之后与 [Index::alias_snapshot] 抄下的比：变了的行的 ID 与它前后两个规范 ID 记进 `alias_moves`，归回的
    /// 写入者有任何一行不同就置 `writers_moved`（缓存层按它们重看，`cache.rs` 文件头「别名」第 5 条）。
    fn alias_diff(&mut self) -> Result<(), String> {
        let conn = self.t.conn();
        let mut moved: Vec<([u8; 16], [u8; 16])> = Vec::new();
        for q in [
            "SELECT id, canon FROM temp.alias_before EXCEPT SELECT id, canon FROM main.alias_ix WHERE col = ?1",
            "SELECT id, canon FROM main.alias_ix WHERE col = ?1 EXCEPT SELECT id, canon FROM temp.alias_before",
        ] {
            let mut stmt = conn.prepare_cached(q).map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| Ok((r.get(0)?, r.get(1)?)))
                .map_err(sql)?;
            for row in rows {
                moved.push(row.map_err(sql)?);
            }
        }
        for (id, canon) in moved {
            // 缺行与 A_UNVERIFIED 都归到自己，不算移动。真改归时，双向 EXCEPT 里
            // 至少一侧是非自映射行，已包含原 ID 与另一端（与 alias_probe 一致）。
            if id == canon {
                continue;
            }
            self.alias_moves.insert(Ref::Uuid(id));
            self.alias_moves.insert(Ref::Uuid(canon));
        }
        let writers: i64 = conn
            .prepare_cached(
                "SELECT (SELECT COUNT(*) FROM (SELECT name, origin FROM temp.alias_writer_before \
                 EXCEPT SELECT name, origin FROM main.alias_writer_ix WHERE col = ?1)) \
                 + (SELECT COUNT(*) FROM (SELECT name, origin FROM main.alias_writer_ix WHERE col = ?1 \
                 EXCEPT SELECT name, origin FROM temp.alias_writer_before))",
            )
            .map_err(sql)?
            .query_row([self.col], |r| r.get(0))
            .map_err(sql)?;
        self.writers_moved |= writers > 0;
        conn.execute_batch("DELETE FROM temp.alias_before; DELETE FROM temp.alias_writer_before;")
            .map_err(sql)?;
        Ok(())
    }

    fn stored_canon(&self, id: &Id) -> Result<Option<Id>, String> {
        self.t
            .conn()
            .prepare_cached("SELECT canon FROM alias_ix WHERE col = ?1 AND id = ?2")
            .map_err(sql)?
            .query_row(params![self.col, id.0.as_slice()], |r| {
                r.get::<_, [u8; 16]>(0)
            })
            .optional()
            .map_err(sql)
            .map(|c| c.map(Id))
    }

    /// 增量的证明（设计 §10 第 13 条；论证见文件头「增量」一节）。证得出就写这一批自己的行、返回写了几行；
    /// 证不出返回 None，表一行没动。
    fn alias_probe(&mut self, d: &AliasDelta) -> Result<Option<u64>, String> {
        let (t, col) = (self.t, self.col);
        let conn = t.conn();
        // 1. 唯一可能被新证据牵动的那些现存行：出现过却没验上的、旧并入的兜底 ID。
        let pool: Vec<(Id, Id, i64)> = {
            let mut stmt = conn
                .prepare_cached("SELECT id, canon, how FROM alias_ix WHERE col = ?1 AND how >= 3")
                .map_err(sql)?;
            let rows = stmt
                .query_map([col], |r| {
                    Ok((
                        Id(r.get::<_, [u8; 16]>(0)?),
                        Id(r.get::<_, [u8; 16]>(1)?),
                        r.get::<_, i64>(2)?,
                    ))
                })
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        // 5e. 添了模板定义的证据：新模板类派生的卡（这个笔记类型的每条笔记，不在这一小份里）只可能碰到表里验不上的
        //     行（文件头⑥），有这种行就证不出。
        if d.defs.values().any(|t| *t) && pool.iter().any(|(_, _, how)| *how == A_UNVERIFIED) {
            return Ok(None);
        }
        let mut b = EvBuild::new();
        // 2. 全部笔记类型（连同全部字段 / 模板定义）与牌组（量小；它们的判定只看彼此与盐）。
        for kind in [NOTE_TYPE, DECK] {
            {
                let mut stmt = conn
                    .prepare_cached(
                        "SELECT id, k FROM ent_ix WHERE col = ?1 AND kind = ?2 AND typeof(id) = 'blob' ORDER BY id, k",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![col, kind]).map_err(sql)?;
                while let Some(r) = rows.next().map_err(sql)? {
                    let id = Id(r.get::<_, [u8; 16]>(0).map_err(sql)?);
                    let k: i64 = r.get(1).map_err(sql)?;
                    b.entity(self, id, kind, k)?;
                }
            }
            let mut stmt = conn
                .prepare_cached(
                    "SELECT ent, key, k FROM reg_ix \
                     WHERE col = ?1 AND ekind = ?2 AND state != ?3 AND typeof(ent) = 'blob' ORDER BY ent, key, k",
                )
                .map_err(sql)?;
            let mut rows = stmt.query(params![col, kind, S_PURGED]).map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let ent = Id(r.get::<_, [u8; 16]>(0).map_err(sql)?);
                let key = r
                    .get_ref(1)
                    .map_err(sql)?
                    .as_blob()
                    .map_err(|e| e.to_string())?;
                let k: i64 = r.get(2).map_err(sql)?;
                b.register(self, kind, ent, key, k)?;
            }
        }
        // 3. 这一批的笔记，加上新卡的提示里的笔记与它们的别名类（全部证据）。日志没带提示的新卡（只有卡片修改：
        //    导入时卡片修改与它的笔记分在两次收尾里、日常改新卡的牌组 / 暂停 / 新卡位置）向缓存层要父笔记——不要
        //    的话这张卡在 P 里验不上，每次都整表重算（C8）。
        //    缓存层也没有这张卡（它的笔记是这条写命令里前面才建的，缓存层攒着还没刷——`derive.rs`
        //    [Index::settle_derived]）就把还在等缓存层重算的笔记都并进来：卡只可能属于有缓存行的笔记或这些笔记。
        let mut hinted: BTreeSet<Id> = BTreeSet::new();
        let mut pending: Option<Vec<Id>> = None;
        for (c, hints) in &d.cards {
            if !hints.is_empty() {
                hinted.extend(hints.iter().copied());
                continue;
            }
            match self.card_parent_hint(c)? {
                Some(n) => {
                    hinted.insert(n);
                }
                None => {
                    if pending.is_none() {
                        pending = Some(self.pending_cache_notes()?);
                    }
                    hinted.extend(pending.iter().flatten().copied());
                }
            }
        }
        let mut notes: BTreeSet<Id> = d.notes.clone();
        for h in &hinted {
            if !d.notes.contains(h) {
                notes.extend(self.hint_class(h)?);
            }
        }
        for n in &notes {
            {
                let mut stmt = conn
                    .prepare_cached(
                        "SELECT kind, k FROM ent_ix WHERE col = ?1 AND id = ?2 ORDER BY k",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![col, n.0.as_slice()]).map_err(sql)?;
                while let Some(r) = rows.next().map_err(sql)? {
                    let (kind, k): (i64, i64) = (r.get(0).map_err(sql)?, r.get(1).map_err(sql)?);
                    b.entity(self, *n, kind, k)?;
                }
            }
            let mut stmt = conn
                .prepare_cached(
                    "SELECT key, k FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 AND state != ?4 ORDER BY key, k",
                )
                .map_err(sql)?;
            let mut rows = stmt
                .query(params![col, NOTE, n.0.as_slice(), S_PURGED])
                .map_err(sql)?;
            while let Some(r) = rows.next().map_err(sql)? {
                let key = r
                    .get_ref(0)
                    .map_err(sql)?
                    .as_blob()
                    .map_err(|e| e.to_string())?;
                let k: i64 = r.get(1).map_err(sql)?;
                b.register(self, NOTE, *n, key, k)?;
            }
        }
        // 4. 新卡、这一批的日志；候选行既当卡也当叶子（它们可能是新笔记的卡，也可能是新别名的兜底 ID）。
        for c in d.cards.keys() {
            b.cards.insert(*c);
        }
        for l in &d.logs {
            if !random(&l.id.0) {
                b.seen.insert(l.id);
            }
            b.seen.insert(l.card);
            b.seen.extend(l.revokes.filter(|x| !random(&x.0)));
        }
        for (p, _, _) in &pool {
            b.cards.insert(*p);
            b.other.insert(*p);
            b.seen.insert(*p);
        }
        let ev = Evidence {
            salts: self.salts()?,
            builtins: crate::gen4_ids::builtins::builtin_note_types(),
            logs: d.logs.clone(),
            ..Evidence::default()
        };
        let (ev, seen) = b.finish(ev);
        let aliases = resolve(&ev, &Limits::default());
        drop(ev);

        // 5a. 候选行一行不变（兜底行在这一小份里可以验不上：它归到的那个类不在这里）。
        for (p, canon, how) in &pool {
            let same = match aliases.how(p) {
                How::Unverified(_) => true,
                How::Fallback { .. } => *how == A_FALLBACK && aliases.canonical(p) == *canon,
                _ => false,
            };
            if !same {
                return Ok(None);
            }
        }
        // 5b. 这一批自己的 ID 都验上了（随机 ID 本来就验不上，也不会是谁的别名）。
        let mut own: BTreeSet<Id> = d.notes.clone();
        own.extend(d.decks.iter().copied());
        own.extend(d.cards.keys().copied());
        own.extend(d.logs.iter().map(|l| l.id).filter(|x| !random(&x.0)));
        own.extend(d.defs.keys().copied());
        for x in &own {
            if matches!(aliases.how(x), How::Unverified(_) | How::Unknown) && !random(&x.0) {
                return Ok(None);
            }
        }
        // 5c. 这一小份里每条笔记的别名类是全的：表里归到同一个规范 ID 的都在这一小份里。
        for x in &notes {
            let c = aliases.canonical(x);
            {
                let mut stmt = conn
                    .prepare_cached(
                        "SELECT id FROM alias_ix WHERE col = ?1 AND canon = ?2 AND canon != id ORDER BY id",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![col, c.0.as_slice()]).map_err(sql)?;
                while let Some(r) = rows.next().map_err(sql)? {
                    let m = Id(r.get::<_, [u8; 16]>(0).map_err(sql)?);
                    if !notes.contains(&m) {
                        return Ok(None);
                    }
                }
            }
            if c != *x && !notes.contains(&c) && self.entity_observed(NOTE, &Ref::Uuid(c.0))? {
                return Ok(None);
            }
        }
        // 5d. 借来的上下文（提示里的笔记、日志落的已出现过的卡、undo 点名的日志）的规范 ID 与表里的相同。
        let mut ctx: BTreeSet<Id> = notes.difference(&d.notes).copied().collect();
        for l in &d.logs {
            if !d.cards.contains_key(&l.card) {
                ctx.insert(l.card);
            }
            ctx.extend(l.revokes);
        }
        for x in &ctx {
            let have = self.stored_canon(x)?.unwrap_or(*x);
            let want = match aliases.how(x) {
                How::Unknown => *x,
                _ => aliases.canonical(x),
            };
            if have != want {
                return Ok(None);
            }
        }

        // 6. 写这一批自己的行。
        let mut n = 0;
        let mut del = conn
            .prepare_cached("DELETE FROM alias_ix WHERE col = ?1 AND id = ?2")
            .map_err(sql)?;
        let mut put = conn
            .prepare_cached("INSERT INTO alias_ix (col, id, canon, how) VALUES (?1, ?2, ?3, ?4)")
            .map_err(sql)?;
        for x in &own {
            // 缓存层要重看变了规范 ID 的（与 [Index::alias_diff] 同一个记法）。
            let stored = self.stored_canon(x)?;
            let before = stored.unwrap_or(*x);
            let after = aliases.canonical(x);
            if before != after {
                self.alias_moves.insert(Ref::Uuid(x.0));
                self.alias_moves.insert(Ref::Uuid(before.0));
                self.alias_moves.insert(Ref::Uuid(after.0));
            }
            if stored.is_some() {
                del.execute(params![col, x.0.as_slice()]).map_err(sql)?;
            }
            let canon = aliases.canonical(x);
            if let Some(code) = alias_row(x, &canon, aliases.how(x), &seen) {
                put.execute(params![col, x.0.as_slice(), canon.0.as_slice(), code])
                    .map_err(sql)?;
                n += 1;
            }
        }
        Ok(Some(n))
    }

    /// 整表重算。返回写了几行。
    pub(super) fn rebuild_aliases(&mut self) -> Result<u64, String> {
        self.writing()?;
        let (ev, seen) = self.alias_evidence()?;
        let aliases = resolve(&ev, &Limits::default());
        drop(ev);
        let conn = self.t.conn();
        conn.prepare_cached("DELETE FROM alias_ix WHERE col = ?1")
            .map_err(sql)?
            .execute([self.col])
            .map_err(sql)?;
        conn.prepare_cached("DELETE FROM alias_writer_ix WHERE col = ?1")
            .map_err(sql)?
            .execute([self.col])
            .map_err(sql)?;
        let mut n = 0;
        {
            let mut put = conn
                .prepare_cached(
                    "INSERT INTO alias_ix (col, id, canon, how) VALUES (?1, ?2, ?3, ?4)",
                )
                .map_err(sql)?;
            for (id, canon, how) in aliases.entries() {
                let Some(code) = alias_row(&id, &canon, how, &seen) else {
                    continue;
                };
                put.execute(params![self.col, id.0.as_slice(), canon.0.as_slice(), code])
                    .map_err(sql)?;
                n += 1;
            }
            let mut put = conn
                .prepare_cached(
                    "INSERT INTO alias_writer_ix (col, name, origin) VALUES (?1, ?2, ?3)",
                )
                .map_err(sql)?;
            for (name, origin) in aliases.merged_writers() {
                put.execute(params![self.col, name, origin]).map_err(sql)?;
                n += 1;
            }
        }
        // 归回写入者证据撑得住的范围（`gen4_ids::alias::WriterBound`）与 `alias_writer_ix` 同一次重建写下。存在
        // `derive_cfg` 里而不给 `alias_writer_ix` 加列：派生层的口径记录本来就记在这里（`cache.rs` 的 `RULES_KEY`），
        // 不升 schema、已迁移的新代库照常打开；`CACHE_RULES` 4 让这些库在下次打开时整层重建一次补上它。
        let upto: BTreeMap<&str, &WriterBound> = aliases
            .merged_writers()
            .into_iter()
            .filter_map(|(name, _)| aliases.writer_bound(name).map(|b| (name, b)))
            .collect();
        let text = (!upto.is_empty())
            .then(|| serde_json::to_string(&upto).map_err(|e| e.to_string()))
            .transpose()?;
        // 名字表没变、只有范围变了（新到的旧戳把 `upto` 推高、清除让它缩回）也改判：缓存层按归回的写入者重看
        // （同 [Index::alias_diff] 的 `writers_moved`）。
        if self
            .t
            .set_derive_cfg(self.col, WRITER_UPTO_KEY, text.as_deref())?
        {
            self.writers_moved = true;
        }
        self.alias_dirty = false;
        self.alias_delta = AliasDelta::default();
        Ok(n)
    }

    // ------------------------------------------------------------ 读

    /// 规范 ID。不是 UUID 的引用、表里没有的 ID 就是它自己。
    ///
    /// 只查表、不按内置规则回退：这里问的是**实体**（作为实体在操作里出现过的 ID 都在表里），别名类的成员
    /// （[Index::members]、缓存层 `anki_members`）也只从表里来——要是这里按规则把表外的 ID 归到别处，[Index::members]
    /// 就会给出一个不含它自己的类。只**嵌在**键 / 值 / 配置里、从不作为实体出现的内置 ID（带盐的内置字段、模板）由
    /// [Index::canonical_embedded] 在查表之后再按规则认；键、值、整份 JSON、宿主缓存配置的归一全部经它（`class.rs`），
    /// 对同一个 ID 只有这一个结论。
    pub fn canonical(&self, r: &Ref) -> Result<Ref, String> {
        let Ref::Uuid(b) = r else {
            return Ok(r.clone());
        };
        if let Some(m) = &self.pass_memo {
            let m = m.borrow();
            if let Some(c) = m.canon.get(b) {
                return Ok(Ref::Uuid(*c));
            }
            if m.whole {
                return Ok(r.clone());
            }
        }
        let canon: Option<[u8; 16]> = self
            .t
            .conn()
            .prepare_cached("SELECT canon FROM alias_ix WHERE col = ?1 AND id = ?2")
            .map_err(sql)?
            .query_row(params![self.col, b.as_slice()], |r| r.get(0))
            .optional()
            .map_err(sql)?;
        if let Some(m) = &self.pass_memo {
            m.borrow_mut().canon.insert(*b, canon.unwrap_or(*b));
        }
        Ok(canon.map_or_else(|| r.clone(), Ref::Uuid))
    }

    /// 一趟里别名表不变时用的记忆（[Index::pass_memo]），这一趟要问大约 [asks] 个 ID：真改了名的行不多于这么多就一次
    /// 读齐，之后一次都不查库（没有带盐存量的库里这种行本来就几乎没有）；多于这么多就照旧问到谁查谁。
    pub(super) fn alias_memo(&self, asks: usize) -> Result<PassMemo, String> {
        let mut m = PassMemo::default();
        if asks < ALIAS_WHOLE_MIN {
            return Ok(m);
        }
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(
                "SELECT id, canon FROM alias_ix WHERE col = ?1 AND canon != id ORDER BY canon, id LIMIT ?2",
            )
            .map_err(sql)?;
        let mut rows = stmt
            .query(params![self.col, asks as i64 + 1])
            .map_err(sql)?;
        let mut n = 0;
        while let Some(r) = rows.next().map_err(sql)? {
            n += 1;
            if n > asks {
                return Ok(PassMemo::default());
            }
            let (id, canon): ([u8; 16], [u8; 16]) =
                (r.get(0).map_err(sql)?, r.get(1).map_err(sql)?);
            m.canon.insert(id, canon);
            m.aliases.entry(canon).or_default().push(Ref::Uuid(id));
        }
        m.whole = true;
        Ok(m)
    }

    /// [r] 所在的别名类：规范 ID 与出现过的、归到它的全部 ID，升序。
    pub fn members(&self, r: &Ref) -> Result<Vec<Ref>, String> {
        let canon = self.canonical(r)?;
        let mut out = self.aliases_of(&canon)?;
        out.push(canon);
        out.sort();
        Ok(out)
    }

    /// 规范 ID [canon] 的别名类里出现过的、不是它自己的成员（`alias_canon` 索引的一段），按 ID 的 SQLite 序。
    /// [canon] 必须已是规范 ID（不再归一）；[Index::members] 与缓存层的 `anki_members`（`cache.rs`）共用。
    pub(super) fn aliases_of(&self, canon: &Ref) -> Result<Vec<Ref>, String> {
        let Ref::Uuid(b) = canon else {
            return Ok(Vec::new());
        };
        if let Some(m) = &self.pass_memo {
            let m = m.borrow();
            if let Some(a) = m.aliases.get(b) {
                return Ok(a.clone());
            }
            if m.whole {
                return Ok(Vec::new());
            }
        }
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(
                "SELECT id FROM alias_ix WHERE col = ?1 AND canon = ?2 AND canon != id ORDER BY id",
            )
            .map_err(sql)?;
        let rows = stmt
            .query_map(params![self.col, b.as_slice()], |r| r.get::<_, Ref>(0))
            .map_err(sql)?;
        let out: Vec<Ref> = rows.collect::<Result<_, _>>().map_err(sql)?;
        if let Some(m) = &self.pass_memo {
            m.borrow_mut().aliases.insert(*b, out.clone());
        }
        Ok(out)
    }

    /// 修改键的规范形：键里嵌着 ID 的（`f/<字段>`、`fieldDef/<…>`、`tmplDef/<…>`、`historyFrom/<…>`、
    /// `fieldDesc/<…>`）把那个 ID 换成规范 ID。`fieldDesc/` 不在紧凑键的前缀表里（`gen4::name`，那张表是存储编码、
    /// 冻结），按文本认：后面是规范形状的 UUID 才换。
    pub fn canonical_key(&self, key: &str) -> Result<String, String> {
        key_ids_by(key, &|s| self.canonical_text(s))
    }

    /// 写入者的规范名字（归回最初的写入者的 `merged-…`；其余是它自己）。用它的人要把一条旧修改里的三处一起换：
    /// dot 的写入者、HLC 的写入者、旧上下文的键。
    pub fn canonical_writer(&self, w: &str) -> Result<String, String> {
        let origin: Option<String> = self
            .t
            .conn()
            .prepare_cached("SELECT origin FROM alias_writer_ix WHERE col = ?1 AND name = ?2")
            .map_err(sql)?
            .query_row(params![self.col, w], |r| r.get(0))
            .optional()
            .map_err(sql)?;
        Ok(origin.unwrap_or_else(|| w.to_owned()))
    }

    /// 一张卡（连同它的全部别名）名下的日志，按「规范卡 + 规范日志 ID」成组（设计 §2.4 / §5.3）：每组是同一条日志的
    /// 各份，按操作号升序（第一份是代表）。组按代表的发生时刻、再按规范日志 ID 排。
    pub fn logs_of_class(&self, card: &Ref) -> Result<Vec<(Ref, Vec<LogCopy>)>, String> {
        let mut groups: BTreeMap<Ref, Vec<LogCopy>> = BTreeMap::new();
        let mut canon: BTreeMap<Ref, Ref> = BTreeMap::new();
        for member in self.members(card)? {
            let rows: Vec<(Ref, i64, i64)> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT id, at, k FROM log_ix WHERE col = ?1 AND card = ?2 ORDER BY at, k",
                    )
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, member], |r| {
                        Ok((r.get(0)?, r.get(1)?, r.get(2)?))
                    })
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            for (id, at, k) in rows {
                let c = match canon.get(&id) {
                    Some(c) => c.clone(),
                    None => {
                        let c = self.canonical(&id)?;
                        canon.insert(id.clone(), c.clone());
                        c
                    }
                };
                groups.entry(c).or_default().push(LogCopy {
                    op: self.t.id_of_key(k)?,
                    id,
                    card: member.clone(),
                    at,
                });
            }
        }
        let mut out: Vec<(Ref, Vec<LogCopy>)> = groups
            .into_iter()
            .map(|(id, mut copies)| {
                copies.sort_by(|a, b| a.op.cmp(&b.op));
                (id, copies)
            })
            .collect();
        out.sort_by(|a, b| (a.1[0].at, &a.0).cmp(&(b.1[0].at, &b.0)));
        Ok(out)
    }

    pub fn alias_counts(&self) -> Result<AliasCounts, String> {
        let conn = self.t.conn();
        let mut out = AliasCounts::default();
        let mut stmt = conn
            .prepare_cached("SELECT how, COUNT(*) FROM alias_ix WHERE col = ?1 GROUP BY how")
            .map_err(sql)?;
        let rows = stmt
            .query_map([self.col], |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?))
            })
            .map_err(sql)?;
        for row in rows {
            let (how, n) = row.map_err(sql)?;
            match how {
                A_SALTED => out.salted = n as u64,
                A_DERIVED => out.derived = n as u64,
                A_FALLBACK => out.fallback = n as u64,
                _ => out.unverified = n as u64,
            }
        }
        out.writers = conn
            .prepare_cached("SELECT COUNT(*) FROM alias_writer_ix WHERE col = ?1")
            .map_err(sql)?
            .query_row([self.col], |r| r.get::<_, i64>(0))
            .map_err(sql)? as u64;
        Ok(out)
    }

    // ------------------------------------------------------------ 信任状态不同的设备（设计 §10 第 18 条，答法 A）

    /// [entity] 在本机的自然键证据：(算数的, 已清除还没落成空洞的) 各几条。
    fn evidence_rows(&self, ekind: i64, ent: &Ref) -> Result<(u64, u64), String> {
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(
                "SELECT key, state FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3",
            )
            .map_err(sql)?;
        let mut rows = stmt.query(params![self.col, ekind, ent]).map_err(sql)?;
        let (mut live, mut purged) = (0, 0);
        while let Some(r) = rows.next().map_err(sql)? {
            let key = r
                .get_ref(0)
                .map_err(sql)?
                .as_blob()
                .map_err(|e| e.to_string())?;
            if !evidence_key(ekind, key) {
                continue;
            }
            if r.get::<_, i64>(1).map_err(sql)? == S_PURGED {
                purged += 1;
            } else {
                live += 1;
            }
        }
        Ok((live, purged))
    }

    /// 本机见过 Purge 的、带自然键的实体（笔记类型、笔记、牌组），带本机还算数的证据条数。
    ///
    /// 两台设备的证据会因为两种原因不同：本机执行了清除（生效的 Purge：定义史 / `noteType` 史 / 名字史不算证据了），
    /// 或者本机不执行、但收到的是执行了它的设备传来的空洞（作者没被信任的 Purge：收什么留什么，空洞里没有内容）。
    /// 后一种本机认不出哪个空洞是哪个实体的，所以作者没被信任的 Purge 点名的实体也列上——只列生效的，两台都不信任
    /// 作者、一台有原文一台只有空洞的设备互相问时清单都是空的，分叉查不出来。
    ///
    /// 上层拿这张清单去另一台设备问 [Index::key_evidence]：答的条数与清单里的 [Hollow::evidence] 不同的就是会分叉的。
    /// 清单是保守的超集（列上了不代表证据真的少了）。
    pub fn hollowed(&self) -> Result<Vec<Hollow>, String> {
        let rows: Vec<(i64, Ref, i64, i64)> = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT ekind, ent, k, state FROM purge_ix \
                     WHERE col = ?1 AND state IN (1, ?5) AND ekind IN (?2, ?3, ?4) \
                     AND typeof(ent) = 'blob' ORDER BY ekind, ent, k",
                )
                .map_err(sql)?;
            let rows = stmt
                .query_map(
                    params![self.col, DECK, NOTE_TYPE, NOTE, S_DISTRUSTED],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
                )
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        let mut out: Vec<Hollow> = Vec::new();
        for (ekind, ent, k, state) in rows {
            let op = self.t.id_of_key(k)?;
            let kind = ent_kind(ekind)?;
            let same = matches!(out.last(), Some(h) if h.kind == kind && h.entity == ent);
            if !same {
                let (evidence, pending) = self.evidence_rows(ekind, &ent)?;
                out.push(Hollow {
                    kind,
                    entity: ent,
                    purges: Vec::new(),
                    distrusted: Vec::new(),
                    evidence,
                    pending,
                });
            }
            let Some(h) = out.last_mut() else {
                unreachable!("刚放进去");
            };
            if state == S_DISTRUSTED {
                h.distrusted.push(op);
            } else {
                h.purges.push(op);
            }
        }
        for h in &mut out {
            h.purges.sort();
            h.distrusted.sort();
        }
        Ok(out)
    }

    /// [entity] 在本机还算数的自然键证据有几条（见 [Index::hollowed]）。
    pub fn key_evidence(&self, kind: EntKind, entity: &Ref) -> Result<u64, String> {
        Ok(self.evidence_rows(kind as i64, entity)?.0)
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use proptest::prelude::*;

    use super::*;
    use crate::gen4::op::tests::{id, native_edit, sample_log};
    use crate::gen4::op::{Edit4, Join4};
    use crate::gen4_ids::rules::CANONICAL;
    use crate::store::gen4::derive::Settled;
    use crate::store::gen4::derive::tests::{
        assert_rebuild_is_identity, dump, heritage, native, op, stamp, with,
    };
    use crate::store::gen4::truth::{TRUST_PENDING, Truth};

    /// 旧 profile uid（盐）。
    const U1: &str = "0192f0aa-0000-7000-8000-00000000000a";
    const U2: &str = "0192f0aa-0000-7000-8000-00000000000b";
    const GUID: &str = "guid-1";
    const ANKI_NT: i64 = 1_700_000_000_001;

    /// BUG-6153：缺行与自映射的规范 ID 相同；别名改归或退回原值时两端都要失效。
    #[test]
    fn alias_diff_tracks_canonical_changes_not_self_rows() {
        with(|t, col| {
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let (raw, a, b) = (r(id(1)), r(id(2)), r(id(3)));
                for (next, expected) in [
                    (Some(&raw), vec![]),
                    (None, vec![]),
                    (Some(&a), vec![&raw, &a]),
                    (Some(&b), vec![&raw, &a, &b]),
                    (Some(&raw), vec![&raw, &b]),
                    (Some(&a), vec![&raw, &a]),
                    (None, vec![&raw, &a]),
                ] {
                    ix.alias_snapshot()?;
                    t.conn()
                        .execute("DELETE FROM alias_ix WHERE col = ?1", [col])
                        .map_err(sql)?;
                    if let Some(to) = next {
                        let how = if to == &raw { A_UNVERIFIED } else { A_DERIVED };
                        t.conn().execute(
                            "INSERT INTO alias_ix (col, id, canon, how) VALUES (?1, ?2, ?3, ?4)",
                            params![col, raw, to, how],
                        ).map_err(sql)?;
                    }
                    ix.alias_diff()?;
                    assert_eq!(
                        std::mem::take(&mut ix.alias_moves),
                        expected.into_iter().cloned().collect::<BTreeSet<_>>()
                    );
                    assert!(!ix.writers_moved);
                }
                ix.alias_snapshot()?;
                t.conn().execute(
                    "INSERT INTO alias_writer_ix (col, name, origin) VALUES (?1, 'merged-a', 'a')",
                    [col],
                ).map_err(sql)?;
                ix.alias_diff()?;
                assert!(ix.writers_moved);
                assert!(ix.alias_moves.is_empty());
                Ok(())
            })
            .unwrap();
        });
    }

    /// 样本探针：把 [notes] 当「这一批的笔记」证一次。
    pub(crate) fn probe_notes(ix: &mut Index<'_, '_>, notes: &[Id]) -> Result<Option<u64>, String> {
        let d = AliasDelta {
            notes: notes.iter().copied().collect(),
            ..AliasDelta::default()
        };
        ix.alias_probe(&d)
    }

    pub(crate) fn key(id: Id) -> Key {
        Key::Uuid(id)
    }

    /// 样本库里一个 profile 的盐：它自己的 uid，加上这台设备记着的已退役 uid（G3 探针的同一个口径；迁移时由 G4
    /// 写成一条 Salts 操作）。
    pub(crate) fn sample_salts(src: &rusqlite::Connection, profile: &str) -> Vec<String> {
        crate::store::gen4::legacy::salts(src, profile).unwrap()
    }

    fn r(id: Id) -> Ref {
        Ref::Uuid(id.0)
    }

    fn entity(kind: EntKind, id: Id, data: Value) -> Body4 {
        Body4::Entity {
            kind,
            id: key(id),
            data: data.to_string(),
        }
    }

    fn edit(kind: EntKind, entity: Id, k: &str, value: Value) -> Body4 {
        Body4::Edit(Edit4 {
            kind,
            entity: key(entity),
            key: k.to_owned(),
            value: value.to_string(),
            ..native_edit()
        })
    }

    fn log(id: Id, card: Id, at: i64) -> Body4 {
        Body4::Log(Log4 {
            id: key(id),
            card: key(card),
            note: None,
            revokes: None,
            at,
            anki_id: None,
            hlc: None,
            ..sample_log()
        })
    }

    /// 一个存量库的一小块：盐 U1 下建的笔记类型（一个模板）、一条笔记、它的卡、一条导入日志、一条本机复习。
    struct World {
        nt: Id,
        tmpl: Id,
        note: Id,
        card: Id,
        imported: Id,
        review: Id,
        /// 规范规则下的值。
        c_note: Id,
        c_card: Id,
        c_imported: Id,
    }

    fn world() -> World {
        let salt = Some(U1);
        let nt = rules::note_type(salt, ANKI_NT);
        let tmpl = rules::template(&nt, 0);
        let note = rules::note(salt, GUID);
        let card = rules::card(&note, &tmpl, 0);
        let c_nt = rules::note_type(CANONICAL, ANKI_NT);
        let c_note = rules::note(CANONICAL, GUID);
        let c_card = rules::card(&c_note, &rules::template(&c_nt, 0), 0);
        World {
            nt,
            tmpl,
            note,
            card,
            imported: rules::imported_revlog(&card, 42),
            review: Id::new_v7(1_700_000_000_000),
            c_note,
            c_card,
            c_imported: rules::imported_revlog(&c_card, 42),
        }
    }

    /// 那一小块的操作，按「自然」的顺序（设备 0xa1）。
    fn ops_of(w: &World) -> Vec<Body4> {
        vec![
            Body4::salts([U1]).unwrap(),
            entity(EntKind::NoteType, w.nt, json!({"ankiNum": ANKI_NT})),
            edit(
                EntKind::NoteType,
                w.nt,
                &format!("tmplDef/{}", w.tmpl.text()),
                json!({"ankiNum": 0, "name": "Card 1"}),
            ),
            entity(
                EntKind::Note,
                w.note,
                json!({"guid": GUID, "noteTypeId": w.nt.text()}),
            ),
            edit(EntKind::Card, w.card, "due", json!(1)),
            Body4::Log(Log4 {
                anki_id: Some(42),
                ..match log(w.imported, w.card, 1000) {
                    Body4::Log(l) => l,
                    _ => unreachable!(),
                }
            }),
            log(w.review, w.card, 2000),
        ]
    }

    fn feed(t: &Truth<'_>, ix: &mut Index<'_, '_>, col: i64, dev: u8, bodies: &[Body4]) {
        for (i, b) in bodies.iter().enumerate() {
            native(t, ix, col, &op(dev, i as u64 + 1, 100 + i as i64, &[], b));
        }
    }

    /// 内置笔记类型表由内核持有（`gen4_ids::builtins`）：不给任何宿主输入，存量库里内置类型的带盐 ID、
    /// 只留了名字没留 `ankiNum` 的字段定义，也都按表里的种子归到规范 ID。
    #[test]
    fn builtin_note_types_resolve_without_any_host_input() {
        with(|t, col| {
            let n = rules::builtin_note_type_anki_num("lapis");
            let salted = rules::note_type(Some(U1), n);
            let field = rules::field(
                &salted,
                rules::builtin_field_anki_num("lapis", "Expression"),
            );
            let c_nt = rules::note_type(CANONICAL, n);
            let c_field = rules::field(&c_nt, rules::builtin_field_anki_num("lapis", "Expression"));
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(
                    t,
                    &mut ix,
                    col,
                    0xa1,
                    &[
                        Body4::salts([U1]).unwrap(),
                        entity(
                            EntKind::NoteType,
                            salted,
                            json!({"ankiNum": n, "builtin": "lapis"}),
                        ),
                        edit(
                            EntKind::NoteType,
                            salted,
                            &format!("fieldDef/{}", field.text()),
                            json!({"name": "Expression"}),
                        ),
                    ],
                );
                ix.settle()?;
                assert!(t.derive_cfg(col, "builtins")?.is_none());
                assert_eq!(ix.canonical(&r(salted))?, r(c_nt));
                assert_eq!(
                    ix.canonical_key(&format!("fieldDef/{}", field.text()))?,
                    format!("fieldDef/{}", c_field.text())
                );
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    #[test]
    fn salted_ids_resolve_to_the_canonical_ones_and_logs_group_by_canonical_card_and_log() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                assert!(!ix.aliases_stale());
                assert_eq!(ix.canonical(&r(w.note))?, r(w.c_note));
                assert_eq!(ix.canonical(&r(w.card))?, r(w.c_card));
                assert_eq!(ix.canonical(&r(w.imported))?, r(w.c_imported));
                // 随机 ID、不是 UUID 的引用：它自己。
                assert_eq!(ix.canonical(&r(w.review))?, r(w.review));
                assert_eq!(ix.canonical(&Ref::Text("x".into()))?, Ref::Text("x".into()));
                assert_eq!(
                    ix.canonical_key(&format!("tmplDef/{}", w.tmpl.text()))?,
                    format!(
                        "tmplDef/{}",
                        rules::template(&rules::note_type(CANONICAL, ANKI_NT), 0).text()
                    )
                );
                assert_eq!(ix.canonical_key("due")?, "due");
                let mut class = vec![r(w.c_card), r(w.card)];
                class.sort();
                assert_eq!(ix.members(&r(w.card))?, class);
                assert_eq!(ix.members(&r(w.c_card))?, class);

                // 另一台设备按规范 ID 写：同一张卡上同一条导入日志的另一份，再加一条它自己的复习。
                let other = Id::new_v7(1_700_000_000_500);
                feed(
                    t,
                    &mut ix,
                    col,
                    0xa2,
                    &[
                        edit(EntKind::Card, w.c_card, "due", json!(2)),
                        Body4::Log(Log4 {
                            anki_id: Some(42),
                            ..match log(w.c_imported, w.c_card, 1000) {
                                Body4::Log(l) => l,
                                _ => unreachable!(),
                            }
                        }),
                        log(other, w.c_card, 3000),
                    ],
                );
                ix.settle()?;
                for card in [w.card, w.c_card] {
                    let groups = ix.logs_of_class(&r(card))?;
                    let ids: Vec<Ref> = groups.iter().map(|g| g.0.clone()).collect();
                    assert_eq!(ids, [r(w.c_imported), r(w.review), r(other)]);
                    // 导入日志有两份（两个原值 ID、两张原值卡），代表是操作号小的那份。
                    let copies: Vec<(u8, Ref, Ref)> = groups[0]
                        .1
                        .iter()
                        .map(|c| (c.op.device.0[15], c.id.clone(), c.card.clone()))
                        .collect();
                    assert_eq!(
                        copies,
                        [
                            (0xa1, r(w.imported), r(w.card)),
                            (0xa2, r(w.c_imported), r(w.c_card))
                        ]
                    );
                    assert_eq!(groups[1].1.len(), 1);
                }
                let n = ix.alias_counts()?;
                assert!(n.salted >= 2 && n.derived >= 3, "{n:?}");
                assert_eq!((n.fallback, n.unverified, n.writers), (0, 0, 0));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 盐经 Join 进来也一样（被并入集合带来的盐表）；没有盐时带盐的 ID 验不上，记成「没验上」。
    #[test]
    fn salts_come_from_salts_and_join_ops_and_without_them_ids_stay_unverified() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let bodies = ops_of(&w);
                feed(t, &mut ix, col, 0xa1, &bodies[1..]);
                ix.settle()?;
                assert_eq!(ix.canonical(&r(w.note))?, r(w.note));
                assert_eq!(ix.alias_how(&w.note)?, Some(A_UNVERIFIED));
                assert_eq!(ix.alias_how(&w.review)?, None);
                // 别的盐不管用。
                let join = |salt: &str| {
                    Body4::Join(Join4 {
                        from: id(0xb0),
                        dir: "b".into(),
                        salts: vec![salt.to_owned()],
                    })
                };
                native(t, &mut ix, col, &op(0xa2, 1, 500, &[], &join(U2)));
                ix.settle()?;
                assert_eq!(ix.canonical(&r(w.note))?, r(w.note));
                native(t, &mut ix, col, &op(0xa2, 2, 501, &[], &join(U1)));
                assert!(ix.aliases_stale());
                assert!(ix.settle()?.aliases > 0);
                assert_eq!(ix.canonical(&r(w.note))?, r(w.c_note));
                assert_eq!(ix.canonical(&r(w.card))?, r(w.c_card));
                // 同一个盐再来一遍：盐集合没变，不重算。
                native(t, &mut ix, col, &op(0xa2, 3, 502, &[], &join(U1)));
                assert_eq!(ix.settle()?.aliases, 0);
                assert!(!ix.aliases_stale());
                assert_eq!(ix.withheld_salts()?, []);

                // 本机不信任写盐的那台设备：它带来的盐不算，别名退回去；清单里看得见。放行后回来。
                t.set_trust(col, &id(0xa2), Some(TRUST_PENDING), 1)?;
                ix.trust_changed();
                ix.settle()?;
                assert_eq!(ix.canonical(&r(w.note))?, r(w.note));
                let withheld = ix.withheld_salts()?;
                let names: Vec<&str> = withheld.iter().map(|(s, _)| s.as_str()).collect();
                assert_eq!(names, [U1, U2]);
                assert_eq!(withheld[0].1.len(), 2);
                // 另一台受信的设备也带了同一个盐：算数。
                native(
                    t,
                    &mut ix,
                    col,
                    &op(0xa3, 1, 600, &[], &Body4::salts([U1]).unwrap()),
                );
                ix.settle()?;
                assert_eq!(ix.canonical(&r(w.note))?, r(w.c_note));
                let withheld = ix.withheld_salts()?;
                assert_eq!(withheld.len(), 1);
                assert_eq!(withheld[0].0, U2);
                t.set_trust(col, &id(0xa2), None, 0)?;
                ix.trust_changed();
                ix.settle()?;
                assert_eq!(ix.withheld_salts()?, []);
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 旧并入的兜底 ID：`v5(NS, profile-merge/<盐>/<X>)` 归到 X 的规范 ID；日志先到、它的兜底副本后到，或者反过来，
    /// 结果一样。
    #[test]
    fn merge_fallback_ids_join_the_class_of_what_they_were_made_from() {
        for flip in [false, true] {
            with(|t, col| {
                let w = world();
                let fallback = rules::merge_fallback(U1, &w.review.text());
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    let mut bodies = ops_of(&w);
                    let review = bodies.pop().unwrap();
                    feed(t, &mut ix, col, 0xa1, &bodies);
                    ix.settle()?;
                    let copy = log(fallback, w.card, 2000);
                    let pair = if flip { [copy, review] } else { [review, copy] };
                    native(t, &mut ix, col, &op(0xa2, 1, 900, &[], &pair[0]));
                    ix.settle()?;
                    native(t, &mut ix, col, &op(0xa2, 2, 901, &[], &pair[1]));
                    ix.settle()?;
                    assert_eq!(ix.canonical(&r(fallback))?, r(w.review));
                    assert_eq!(ix.alias_how(&fallback)?, Some(A_FALLBACK));
                    let groups = ix.logs_of_class(&r(w.c_card))?;
                    let review_group = groups.iter().find(|g| g.0 == r(w.review)).unwrap();
                    assert_eq!(review_group.1.len(), 2);
                    Ok(())
                })
                .unwrap();
                assert_rebuild_is_identity(t, col);
            });
        }
    }

    /// 不改证据的操作不触发重算；改证据的触发。
    #[test]
    fn only_evidence_bearing_ops_mark_the_table_stale() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                let mut seq = 0;
                let mut put = |ix: &mut Index<'_, '_>, b: Body4| {
                    seq += 1;
                    native(t, ix, col, &op(0xa3, seq, 5000 + seq as i64, &[], &b));
                    let stale = ix.aliases_stale();
                    ix.settle().unwrap();
                    stale
                };
                // 复习、对出现过的卡 / 笔记改非证据键、标签、媒体：不动。
                let v7 = |n: u64| Id::new_v7(1_700_000_100_000 + n);
                assert!(!put(&mut ix, log(v7(1), w.card, 6000)));
                assert!(!put(&mut ix, edit(EntKind::Card, w.card, "due", json!(9))));
                assert!(!put(
                    &mut ix,
                    edit(
                        EntKind::Note,
                        w.note,
                        &format!("f/{}", id(9).text()),
                        json!("x")
                    )
                ));
                assert!(!put(
                    &mut ix,
                    Body4::TagAdd {
                        note: key(w.note),
                        tag: "t".into()
                    }
                ));
                // 不是 UUID 的实体不在证据里。
                assert!(!put(
                    &mut ix,
                    Body4::Edit(Edit4 {
                        kind: EntKind::Deck,
                        entity: Key::Text("legacy-deck".into()),
                        key: "name".into(),
                        value: "\"x\"".into(),
                        ..native_edit()
                    })
                ));
                // 没见过的卡上的日志、派生形状的日志 ID、没见过的实体、证据键、身份记录：重算。
                assert!(put(&mut ix, log(v7(2), v7(3), 6100)));
                assert!(put(
                    &mut ix,
                    log(rules::imported_revlog(&w.card, 7), w.card, 6200)
                ));
                assert!(put(&mut ix, edit(EntKind::Card, v7(4), "due", json!(1))));
                assert!(put(
                    &mut ix,
                    edit(EntKind::Note, w.note, "noteType", json!(w.nt.text()))
                ));
                assert!(put(&mut ix, edit(EntKind::Deck, v7(5), "name", json!("d"))));
                assert!(put(&mut ix, entity(EntKind::Note, v7(6), json!({}))));
                // undo 点名一条没见过的日志。
                let undo = |target: Id| {
                    Body4::Log(Log4 {
                        revokes: Some(key(target)),
                        ..match log(v7(7), w.card, 6300) {
                            Body4::Log(l) => l,
                            _ => unreachable!(),
                        }
                    })
                };
                assert!(put(&mut ix, undo(v7(8))));
                // 改模板定义里不是自然键的部分（正文、删除标记）、只带已有自然键的子集：证据没变，不动。
                let tmpl_key = format!("tmplDef/{}", w.tmpl.text());
                let def = |v: Value| edit(EntKind::NoteType, w.nt, &tmpl_key, v);
                assert!(!put(
                    &mut ix,
                    def(json!({"ankiNum": 0, "name": "Card 1", "qfmt": "{{Front}}"}))
                ));
                assert!(!put(
                    &mut ix,
                    def(json!({"ankiNum": 0, "name": "Card 1", "deleted": true}))
                ));
                assert!(!put(&mut ix, def(json!({"name": "Card 1"}))));
                assert!(!put(&mut ix, def(json!({"qfmt": "x"}))));
                // 新名字、新 ankiNum：证据添了。改回用过的名字：历史值里已有，不动。
                assert!(put(&mut ix, def(json!({"ankiNum": 0, "name": "Recall"}))));
                assert!(put(&mut ix, def(json!({"ankiNum": 3, "name": "Recall"}))));
                assert!(!put(&mut ix, def(json!({"ankiNum": 0, "name": "Card 1"}))));
                // 同一个笔记类型上没出现过的定义键：添了。
                let new_field = format!("fieldDef/{}", rules::field(&w.nt, 7).text());
                assert!(put(
                    &mut ix,
                    edit(EntKind::NoteType, w.nt, &new_field, json!({"ord": 0}))
                ));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 证据只添了笔记 / 牌组 / 卡 / 日志时，别名表靠增量证明维护（不整表重算）；证不出的情形退回整表重算。两条路
    /// 出来的表都与从空重建逐行相同（[assert_rebuild_is_identity]）。
    #[test]
    fn new_native_entities_are_proven_without_a_full_recompute() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                let c_nt = rules::note_type(CANONICAL, ANKI_NT);
                let c_tmpl = rules::template(&c_nt, 0);
                let mut seq = 0;
                let mut put = |ix: &mut Index<'_, '_>, bodies: &[Body4]| -> Settled {
                    for b in bodies {
                        seq += 1;
                        native(t, ix, col, &op(0xa3, seq, 5000 + seq as i64, &[], b));
                    }
                    ix.settle().unwrap()
                };
                let first_review = |id: u64, card: Id, note: Option<Id>| -> Body4 {
                    match log(Id::new_v7(1_700_000_200_000 + id), card, 7000 + id as i64) {
                        Body4::Log(l) => Body4::Log(Log4 {
                            note: note.map(key),
                            ..l
                        }),
                        _ => unreachable!(),
                    }
                };
                // 新建笔记（规范 ID）、它的卡的第一条复习（日志里带着笔记）：证得出，表里不多一行。
                let x = rules::note(CANONICAL, "guid-new");
                let xc = rules::card(&x, &c_tmpl, 0);
                let s = put(
                    &mut ix,
                    &[entity(
                        EntKind::Note,
                        x,
                        json!({"guid": "guid-new", "noteTypeId": c_nt.text()}),
                    )],
                );
                assert_eq!((s.aliases_proven, s.aliases), (1, 0));
                let s = put(&mut ix, &[first_review(1, xc, Some(x))]);
                assert_eq!((s.aliases_proven, s.aliases), (1, 0));
                assert_eq!(ix.canonical(&r(xc))?, r(xc));
                // 新建牌组、改名：证得出。
                let d = rules::deck(CANONICAL, "Deck A");
                let s = put(
                    &mut ix,
                    &[
                        entity(EntKind::Deck, d, json!({})),
                        edit(EntKind::Deck, d, "name", json!("Deck A")),
                    ],
                );
                assert_eq!(s.aliases_proven, 1);
                let s = put(&mut ix, &[edit(EntKind::Deck, d, "name", json!("Deck B"))]);
                assert_eq!(s.aliases_proven, 1);
                // 同 guid 的笔记已经有带盐的成员：这一小份里类不全，整表重算。
                let s = put(
                    &mut ix,
                    &[entity(
                        EntKind::Note,
                        w.c_note,
                        json!({"guid": GUID, "noteTypeId": c_nt.text()}),
                    )],
                );
                assert_eq!(s.aliases_proven, 0);
                assert!(s.aliases > 0);
                // 卡先到（日志里没写笔记）：证不出，整表重算，卡成了「出现过、验不上」的候选行。
                let y = rules::note(CANONICAL, "guid-late");
                let yc = rules::card(&y, &c_tmpl, 0);
                let s = put(&mut ix, &[first_review(2, yc, None)]);
                assert_eq!(s.aliases_proven, 0);
                assert_eq!(ix.alias_how(&yc)?, Some(A_UNVERIFIED));
                // 笔记后到：候选行在这一小份里验上了——不能只写这一批，整表重算。
                let s = put(
                    &mut ix,
                    &[entity(
                        EntKind::Note,
                        y,
                        json!({"guid": "guid-late", "noteTypeId": c_nt.text()}),
                    )],
                );
                assert_eq!(s.aliases_proven, 0);
                assert_eq!(ix.alias_how(&yc)?, None);
                // 新笔记在另一个盐下的值，它的兜底 ID 早就作为卡出现过（验不上）：新笔记一到它就成了兜底别名，
                // 这一小份里的候选行变了，整表重算。
                let f = rules::merge_fallback(U1, &rules::note(Some(U1), "guid-fb").text());
                put(&mut ix, &[first_review(4, f, None)]);
                assert_eq!(ix.alias_how(&f)?, Some(A_UNVERIFIED));
                let z = rules::note(CANONICAL, "guid-fb");
                let s = put(
                    &mut ix,
                    &[entity(
                        EntKind::Note,
                        z,
                        json!({"guid": "guid-fb", "noteTypeId": c_nt.text()}),
                    )],
                );
                assert_eq!(s.aliases_proven, 0);
                assert_eq!(ix.alias_how(&f)?, Some(A_FALLBACK));
                // 不改证据的照旧什么都不做。
                let s = put(&mut ix, &[first_review(3, xc, Some(x))]);
                assert_eq!((s.aliases_proven, s.aliases), (0, 0));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// C8：新卡只有卡片修改（没有日志带提示笔记）、又与它的笔记分在两次收尾里时，父笔记取自缓存层的卡行，照样证得出；
    /// 缓存里也没有的（父笔记从没出现过）照旧证不出、整表重算，卡成了候选行——提示只添证据。
    #[test]
    fn a_new_cards_own_edits_are_proven_from_the_cached_parent_note() {
        with(|t, col| {
            let cfg = json!({"defaultDeck": rules::deck(CANONICAL, "Default").text()}).to_string();
            t.tx(|t| t.set_derive_cfg(col, super::super::cache::CFG_KEY, Some(&cfg)))
                .unwrap();
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                let c_nt = rules::note_type(CANONICAL, ANKI_NT);
                let c_tmpl = rules::template(&c_nt, 0);
                let mut seq = 0;
                let mut put = |ix: &mut Index<'_, '_>, bodies: &[Body4]| -> Settled {
                    for b in bodies {
                        seq += 1;
                        native(t, ix, col, &op(0xa3, seq, 5000 + seq as i64, &[], b));
                    }
                    ix.settle().unwrap()
                };
                for i in 0..6 {
                    let guid = format!("guid-c8-{i}");
                    let x = rules::note(CANONICAL, &guid);
                    let xc = rules::card(&x, &c_tmpl, 0);
                    let s = put(
                        &mut ix,
                        &[entity(
                            EntKind::Note,
                            x,
                            json!({"guid": guid, "noteTypeId": c_nt.text()}),
                        )],
                    );
                    assert_eq!((s.aliases_proven, s.aliases_rebuilt), (1, 0));
                    // 下一次收尾只有这张卡自己的修改。
                    let s = put(
                        &mut ix,
                        &[
                            edit(EntKind::Card, xc, "due", json!(i)),
                            edit(EntKind::Card, xc, "suspended", json!(true)),
                        ],
                    );
                    assert_eq!(
                        (s.aliases_proven, s.aliases_rebuilt, s.aliases),
                        (1, 0, 0),
                        "card {i}"
                    );
                    assert_eq!(ix.alias_how(&xc)?, None);
                }
                // 笔记类型添了一个模板：表里没有验不上的行，增量证得出（文件头⑥）；缓存层随之物化新模板的卡，提示
                // 跟着定义走——已有笔记在新模板下的卡，只有卡片修改也证得出。
                let s = put(
                    &mut ix,
                    &[edit(
                        EntKind::NoteType,
                        w.nt,
                        &format!("tmplDef/{}", rules::template(&w.nt, 1).text()),
                        json!({"ankiNum": 1, "name": "Card 2"}),
                    )],
                );
                assert_eq!((s.aliases_proven, s.aliases_rebuilt), (1, 0));
                let x0 = rules::note(CANONICAL, "guid-c8-0");
                let x0c2 = rules::card(&x0, &rules::template(&c_nt, 1), 0);
                let s = put(&mut ix, &[edit(EntKind::Card, x0c2, "due", json!(9))]);
                assert_eq!((s.aliases_proven, s.aliases_rebuilt, s.aliases), (1, 0, 0));
                // 父笔记哪里都没有：证不出，整表重算，卡是「出现过、验不上」的候选行。
                let y = rules::note(CANONICAL, "guid-c8-nowhere");
                let yc = rules::card(&y, &c_tmpl, 0);
                let s = put(&mut ix, &[edit(EntKind::Card, yc, "due", json!(1))]);
                assert_eq!((s.aliases_proven, s.aliases_rebuilt), (0, 1));
                assert_eq!(ix.alias_how(&yc)?, Some(A_UNVERIFIED));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 笔记类型上字段 / 模板定义的编辑（文件头「重算与增量」第 1 档与⑥）：只改不是自然键的部分（调序、删除标记、模板
    /// 正文）什么都不做；加字段 / 改名、加模板 / 改名靠增量证明——自建的规范类型、存量带盐类型、两个盐下的内置 Lapis
    /// 都一样；证不出的（模板到之前它的卡已作为验不上的行出现过、表里有验不上的行时加模板、定义 ID 验不上、笔记类型
    /// 没出现过）退回整表重算。每一步之后别名表都与强制整表重算逐行相同，最后派生层整体与从空重建逐行相同。
    #[test]
    fn note_type_definition_edits_are_proven_without_a_full_recompute() {
        with(|t, col| {
            let cfg = json!({"defaultDeck": rules::deck(CANONICAL, "Default").text()}).to_string();
            t.tx(|t| t.set_derive_cfg(col, super::super::cache::CFG_KEY, Some(&cfg)))
                .unwrap();
            let w = world();
            let table = |t: &Truth<'_>| -> Vec<String> {
                dump(t.conn(), col)
                    .into_iter()
                    .filter(|l| l.starts_with("alias_"))
                    .collect()
            };
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let mut bodies = ops_of(&w);
                // 两个盐：U2 是并进来的另一个旧 profile。
                bodies.insert(1, Body4::salts([U2]).unwrap());
                feed(t, &mut ix, col, 0xa1, &bodies);
                ix.settle()?;
                let mut seq = 0;
                // 写一批、收尾；再强制整表重算一次，表必须一行不变。
                let mut put = |ix: &mut Index<'_, '_>, bodies: &[Body4]| -> (Settled, bool) {
                    for b in bodies {
                        seq += 1;
                        native(t, ix, col, &op(0xa3, seq, 5000 + seq as i64, &[], b));
                    }
                    let stale = ix.aliases_stale();
                    let s = ix.settle().unwrap();
                    let settled = table(t);
                    ix.alias_dirty = true;
                    ix.settle().unwrap();
                    assert_eq!(settled, table(t), "after {bodies:?}");
                    (s, stale)
                };
                let proven = |s: &Settled| (s.aliases_proven, s.aliases_rebuilt);
                let def = |nt: Id, k: &str, d: Id, v: Value| {
                    edit(EntKind::NoteType, nt, &format!("{k}/{}", d.text()), v)
                };

                // 自建的笔记类型（规范 ID，ankiNum 随机）与它的一条笔记。
                let num = 1_800_000_000_123;
                let nt = rules::note_type(CANONICAL, num);
                let f1 = rules::field(&nt, 11);
                let t1 = rules::template(&nt, 21);
                let note = rules::note(CANONICAL, "guid-custom");
                put(
                    &mut ix,
                    &[
                        entity(EntKind::NoteType, nt, json!({"ankiNum": num})),
                        def(
                            nt,
                            "fieldDef",
                            f1,
                            json!({"ankiNum": 11, "name": "Front", "ord": 0}),
                        ),
                        def(nt, "tmplDef", t1, json!({"ankiNum": 21, "name": "Card 1"})),
                        entity(
                            EntKind::Note,
                            note,
                            json!({"guid": "guid-custom", "noteTypeId": nt.text()}),
                        ),
                    ],
                );
                assert_eq!(ix.alias_counts()?.unverified, 0);

                // 加字段（`srsNewFieldId`：ID 由笔记类型 + 随机 ankiNum 派生）、改名：证得出，规范 ID 是它自己，不多一行。
                let f2 = rules::field(&nt, 12);
                let back = |name: &str, ord: i64| {
                    def(
                        nt,
                        "fieldDef",
                        f2,
                        json!({"ankiNum": 12, "name": name, "ord": ord}),
                    )
                };
                let (s, _) = put(&mut ix, &[back("Back", 1)]);
                assert_eq!((proven(&s), s.aliases), ((1, 0), 0));
                let (s, _) = put(&mut ix, &[back("Reverse", 1)]);
                assert_eq!(proven(&s), (1, 0));
                // 调序、标删除：自然键没变，什么都不做。
                let (s, stale) = put(
                    &mut ix,
                    &[
                        back("Reverse", 0),
                        def(
                            nt,
                            "fieldDef",
                            f1,
                            json!({"ankiNum": 11, "name": "Front", "ord": 1}),
                        ),
                    ],
                );
                assert_eq!((proven(&s), stale), ((0, 0), false));
                let (s, stale) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "fieldDef",
                        f2,
                        json!({"ankiNum": 12, "name": "Reverse", "ord": 0, "deleted": true}),
                    )],
                );
                assert_eq!((proven(&s), stale), ((0, 0), false));

                // 加模板、改名：表里没有验不上的行，证得出；已有笔记在新模板下的卡随后只有卡片修改也证得出。
                let t2 = rules::template(&nt, 22);
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "tmplDef",
                        t2,
                        json!({"ankiNum": 22, "name": "Card 2"}),
                    )],
                );
                assert_eq!(proven(&s), (1, 0));
                let c2 = rules::card(&note, &t2, 0);
                let (s, _) = put(&mut ix, &[edit(EntKind::Card, c2, "due", json!(3))]);
                assert_eq!(proven(&s), (1, 0));
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "tmplDef",
                        t2,
                        json!({"ankiNum": 22, "name": "Reverse"}),
                    )],
                );
                assert_eq!(proven(&s), (1, 0));
                // 模板正文：不动。
                let (s, stale) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "tmplDef",
                        t2,
                        json!({"ankiNum": 22, "name": "Reverse", "qfmt": "{{Back}}"}),
                    )],
                );
                assert_eq!((proven(&s), stale), ((0, 0), false));

                // 存量带盐的笔记类型（U1）：加字段证得出，带盐的字段 ID 写成一行派生别名。
                let c_nt = rules::note_type(CANONICAL, ANKI_NT);
                let fs = rules::field(&w.nt, 5);
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        w.nt,
                        "fieldDef",
                        fs,
                        json!({"ankiNum": 5, "name": "Extra"}),
                    )],
                );
                assert_eq!((proven(&s), s.aliases), ((1, 0), 1));
                assert_eq!(ix.alias_how(&fs)?, Some(A_DERIVED));
                assert_eq!(
                    ix.canonical_key(&format!("fieldDef/{}", fs.text()))?,
                    format!("fieldDef/{}", rules::field(&c_nt, 5).text())
                );

                // 内置 Lapis，带的是另一个盐（U2）：头一次写内置字段的定义、改名，都证得出。
                let ln = rules::builtin_note_type_anki_num("lapis");
                let lapis = rules::note_type(Some(U2), ln);
                let bn = rules::builtin_field_anki_num("lapis", "Expression");
                let lf = rules::field(&lapis, bn);
                put(
                    &mut ix,
                    &[entity(
                        EntKind::NoteType,
                        lapis,
                        json!({"ankiNum": ln, "builtin": "lapis"}),
                    )],
                );
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        lapis,
                        "fieldDef",
                        lf,
                        json!({"ankiNum": bn, "name": "Expression"}),
                    )],
                );
                assert_eq!(proven(&s), (1, 0));
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        lapis,
                        "fieldDef",
                        lf,
                        json!({"ankiNum": bn, "name": "Word"}),
                    )],
                );
                assert_eq!(proven(&s), (1, 0));
                let c_lapis = rules::note_type(CANONICAL, ln);
                assert_eq!(
                    ix.canonical_key(&format!("fieldDef/{}", lf.text()))?,
                    format!("fieldDef/{}", rules::field(&c_lapis, bn).text())
                );

                // 模板到之前，它的卡已经出现过（同步重排）：卡是验不上的行。模板一到，卡在整表重算里验上了——这条笔记
                // 不在这一小份里，所以条件 e 让它整表重算，不靠这一小份。
                let t3 = rules::template(&nt, 23);
                let c3 = rules::card(&note, &t3, 0);
                put(&mut ix, &[edit(EntKind::Card, c3, "due", json!(4))]);
                assert_eq!(ix.alias_how(&c3)?, Some(A_UNVERIFIED));
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "tmplDef",
                        t3,
                        json!({"ankiNum": 23, "name": "Card 3"}),
                    )],
                );
                assert_eq!(proven(&s), (0, 1));
                assert_eq!(ix.alias_how(&c3)?, None);

                // 定义 ID 验不上（不是随机 ID、也不是任何规则的值）：条件 b，整表重算，记成验不上的行。
                let odd = id(0x4d);
                let (s, _) = put(&mut ix, &[def(nt, "fieldDef", odd, json!({"name": "Odd"}))]);
                assert_eq!(proven(&s), (0, 1));
                assert_eq!(ix.alias_how(&odd)?, Some(A_UNVERIFIED));
                // 表里有验不上的行：加模板证不出（条件 e），加字段照样证得出（字段不派生卡）。
                let t4 = rules::template(&nt, 24);
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "tmplDef",
                        t4,
                        json!({"ankiNum": 24, "name": "Card 4"}),
                    )],
                );
                assert_eq!(proven(&s), (0, 1));
                let f3 = rules::field(&nt, 13);
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        nt,
                        "fieldDef",
                        f3,
                        json!({"ankiNum": 13, "name": "Notes"}),
                    )],
                );
                assert_eq!(proven(&s), (1, 0));

                // 笔记类型没出现过：它自己成了出现过的 ID，整表重算。
                let stranger = Id::new_v7(1_700_000_300_000);
                let (s, _) = put(
                    &mut ix,
                    &[def(
                        stranger,
                        "fieldDef",
                        rules::field(&stranger, 1),
                        json!({"ankiNum": 1}),
                    )],
                );
                assert_eq!(proven(&s), (0, 1));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 定义编辑的菜单（[definition_edits_settle_like_a_full_recompute] 从里面随机取）：覆盖增量证明 ⑥ 的每一种
    /// 情形——加字段 / 模板、改名、改回用过的名字、改成兄弟定义的名字（按名字的定义类合到一起）、只改正文 / 调序 /
    /// 删除标记、不带自然键的写入、模板到之前它的卡已出现（验不上的行）、规范与带盐两种 ID 的卡、旧并入的兜底定义 ID
    /// 与它派生的卡、验不上的定义 ID、随机定义 ID、没有自然键的笔记类型、没出现过的笔记类型、内置类型（另一个盐）、
    /// 笔记换笔记类型、按名字派生的定义 ID（存量只留了名字的定义）与它的卡——改名让此前验不上的定义 / 卡验上、
    /// 拿走（Purge）。
    struct DefMenu {
        w: World,
        custom: Id,
        custom_note: Id,
        loose: Id,
        loose_note: Id,
        lapis: Id,
    }

    impl DefMenu {
        const LEN: u8 = 33;

        fn new() -> Self {
            let custom = rules::note_type(CANONICAL, 1_800_000_000_123);
            let loose = id(0x5e);
            DefMenu {
                w: world(),
                custom,
                custom_note: rules::note(CANONICAL, "guid-custom"),
                loose,
                loose_note: rules::note(CANONICAL, "guid-loose"),
                lapis: rules::note_type(Some(U2), rules::builtin_note_type_anki_num("lapis")),
            }
        }

        /// 固定的开头：U1 的那一小块、两个盐、自建规范类型（一个字段一个模板）与它的笔记、没有自然键的笔记类型与
        /// 它的笔记、U2 下的内置 Lapis。
        fn base(&self) -> Vec<Body4> {
            let mut v = ops_of(&self.w);
            v.insert(1, Body4::salts([U2]).unwrap());
            v.extend([
                entity(
                    EntKind::NoteType,
                    self.custom,
                    json!({"ankiNum": 1_800_000_000_123_i64}),
                ),
                self.def(self.custom, "fieldDef", rules::field(&self.custom, 11), json!({"ankiNum": 11, "name": "Front"})),
                self.def(self.custom, "tmplDef", rules::template(&self.custom, 21), json!({"ankiNum": 21, "name": "Card 1"})),
                entity(
                    EntKind::Note,
                    self.custom_note,
                    json!({"guid": "guid-custom", "noteTypeId": self.custom.text()}),
                ),
                entity(EntKind::NoteType, self.loose, json!({"name": "Loose"})),
                entity(
                    EntKind::Note,
                    self.loose_note,
                    json!({"guid": "guid-loose", "noteTypeId": self.loose.text()}),
                ),
                entity(
                    EntKind::NoteType,
                    self.lapis,
                    json!({"ankiNum": rules::builtin_note_type_anki_num("lapis"), "builtin": "lapis"}),
                ),
            ]);
            v
        }

        fn def(&self, nt: Id, k: &str, d: Id, v: Value) -> Body4 {
            edit(EntKind::NoteType, nt, &format!("{k}/{}", d.text()), v)
        }

        fn pick(&self, n: u8) -> Body4 {
            let w = &self.w;
            let (f5, t1) = (rules::field(&w.nt, 5), rules::template(&w.nt, 1));
            let f5_fb = rules::merge_fallback(U2, &f5.text());
            let t1_fb = rules::merge_fallback(U2, &t1.text());
            let (cf2, ct2) = (
                rules::field(&self.custom, 12),
                rules::template(&self.custom, 22),
            );
            let lt = rules::template(&self.loose, 1);
            let lf = rules::field(
                &self.lapis,
                rules::builtin_field_anki_num("lapis", "Expression"),
            );
            let card = |kind_note: &Id, tpl: &Id| {
                edit(
                    EntKind::Card,
                    rules::card(kind_note, tpl, 0),
                    "due",
                    json!(7),
                )
            };
            match n {
                0 => self.def(w.nt, "fieldDef", f5, json!({"ankiNum": 5, "name": "Extra"})),
                1 => self.def(w.nt, "fieldDef", f5, json!({"ankiNum": 5, "name": "Hint"})),
                2 => self.def(
                    w.nt,
                    "fieldDef",
                    f5,
                    json!({"ankiNum": 5, "name": "Extra", "ord": 3}),
                ),
                3 => self.def(w.nt, "fieldDef", f5, json!({"ord": 1})),
                4 => self.def(w.nt, "tmplDef", t1, json!({"ankiNum": 1, "name": "Card 2"})),
                // 改成兄弟模板的名字：按名字的模板类与模板 0 的合到一起。
                5 => self.def(w.nt, "tmplDef", t1, json!({"ankiNum": 1, "name": "Card 1"})),
                6 => self.def(
                    w.nt,
                    "tmplDef",
                    t1,
                    json!({"ankiNum": 1, "name": "Card 2", "qfmt": "x", "deleted": true}),
                ),
                7 => card(&w.note, &t1),
                8 => card(
                    &w.c_note,
                    &rules::template(&rules::note_type(CANONICAL, ANKI_NT), 1),
                ),
                // 旧并入的兜底定义 ID（U2 下）与它派生的卡。
                9 => self.def(w.nt, "fieldDef", f5_fb, json!({"ankiNum": 5})),
                10 => self.def(w.nt, "tmplDef", t1_fb, json!({"ankiNum": 1})),
                11 => card(&w.note, &t1_fb),
                12 => self.def(
                    self.custom,
                    "fieldDef",
                    cf2,
                    json!({"ankiNum": 12, "name": "Back"}),
                ),
                // 改成兄弟字段的名字。
                13 => self.def(
                    self.custom,
                    "fieldDef",
                    cf2,
                    json!({"ankiNum": 12, "name": "Front"}),
                ),
                14 => self.def(
                    self.custom,
                    "tmplDef",
                    ct2,
                    json!({"ankiNum": 22, "name": "Card 2"}),
                ),
                15 => self.def(
                    self.custom,
                    "tmplDef",
                    ct2,
                    json!({"ankiNum": 22, "name": "Card 2", "deleted": true}),
                ),
                16 => card(&self.custom_note, &ct2),
                17 => self.def(self.custom, "fieldDef", id(0x4d), json!({"name": "Odd"})),
                18 => self.def(
                    self.custom,
                    "tmplDef",
                    Id::new_v7(1_700_000_400_000),
                    json!({"name": "Random"}),
                ),
                19 => self.def(
                    self.loose,
                    "fieldDef",
                    rules::field(&self.loose, 3),
                    json!({"ankiNum": 3, "name": "X"}),
                ),
                20 => self.def(
                    self.loose,
                    "tmplDef",
                    lt,
                    json!({"ankiNum": 1, "name": "T"}),
                ),
                21 => card(&self.loose_note, &lt),
                22 => self.def(self.lapis, "fieldDef", lf, json!({"name": "Expression"})),
                23 => self.def(self.lapis, "fieldDef", lf, json!({"name": "Word"})),
                // 没出现过的笔记类型（规范 ID）上的定义。
                24 => {
                    let c_nt = rules::note_type(CANONICAL, ANKI_NT);
                    self.def(
                        c_nt,
                        "tmplDef",
                        rules::template(&c_nt, 2),
                        json!({"ankiNum": 2, "name": "Card 3"}),
                    )
                }
                // 笔记换到自建类型（笔记证据与定义证据同一批）。
                25 => edit(EntKind::Note, w.note, "noteType", json!(self.custom.text())),
                // 按名字派生的定义 ID：先以别的名字出现（验不上），兄弟定义改成这个名字后验上。
                26 => self.def(
                    w.nt,
                    "fieldDef",
                    rules::field_by_name(&w.nt, "Alt"),
                    json!({"name": "Other"}),
                ),
                27 => self.def(w.nt, "fieldDef", f5, json!({"ankiNum": 5, "name": "Alt"})),
                28 => {
                    let t = rules::template_by_name(&w.nt, "Back side");
                    self.def(w.nt, "tmplDef", t, json!({"name": "Back side"}))
                }
                29 => card(&w.note, &rules::template_by_name(&w.nt, "Back side")),
                // 规范 ID 下按名字的模板的卡：模板 1 改成这个名字之前验不上。
                30 => card(
                    &w.c_note,
                    &rules::template_by_name(&rules::note_type(CANONICAL, ANKI_NT), "Alt2"),
                ),
                31 => self.def(w.nt, "tmplDef", t1, json!({"ankiNum": 1, "name": "Alt2"})),
                _ => Body4::Purge {
                    kind: EntKind::NoteType,
                    entity: key(self.custom),
                },
            }
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]
        /// 增量 == 全量（BUG-6147 复核）：两台设备任意交错地写一串定义编辑（[DefMenu]，可重复、可乱序），任意分批
        /// 收尾；每次收尾后强制整表重算，别名表一行不变；最后派生层整体与从空重建逐行相同。
        #[test]
        fn definition_edits_settle_like_a_full_recompute(
            steps in proptest::collection::vec((0..DefMenu::LEN, any::<bool>(), any::<bool>()), 1..24),
        ) {
            let m = DefMenu::new();
            with(|t, col| {
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    feed(t, &mut ix, col, 0xa1, &m.base());
                    ix.settle()?;
                    let table = |t: &Truth<'_>| -> Vec<String> {
                        dump(t.conn(), col)
                            .into_iter()
                            .filter(|l| l.starts_with("alias_"))
                            .collect()
                    };
                    let mut seqs = [0u64; 2];
                    let last = steps.len() - 1;
                    for (i, (n, dev, cut)) in steps.iter().enumerate() {
                        let d = usize::from(*dev);
                        seqs[d] += 1;
                        let body = m.pick(*n);
                        native(t, &mut ix, col, &op(0xb1 + d as u8, seqs[d], 6000 + i as i64, &[], &body));
                        if *cut || i == last {
                            ix.settle()?;
                            let settled = table(t);
                            ix.alias_dirty = true;
                            ix.settle()?;
                            assert_eq!(settled, table(t), "after step {i} ({n}) of {steps:?}");
                        }
                    }
                    Ok(())
                })
                .unwrap();
                assert_rebuild_is_identity(t, col);
            });
        }
    }

    /// 真库基准（BUG-6147）：笔记最多的那个笔记类型上改字段名、加字段、改模板正文、改模板名，别名表这一步（进索引时的
    /// `alias_touch` + [Index::settle_aliases]）各要多久；对照组是同一条修改强制整表重算（修前带 ID 的定义键全走这条）。
    /// 每种修改两条路的别名表逐行相同。每次都在回滚掉的事务里，库不动。
    ///
    /// ```text
    /// FUSHI_G4_BENCH_DB=<副本> cargo test --profile quick --lib real_db_note_type_def_edits_bench -- --ignored --nocapture
    /// ```
    #[test]
    #[ignore = "needs FUSHI_G4_BENCH_DB (a copy of a real gen4 library)"]
    fn real_db_note_type_def_edits_bench() {
        use std::time::Instant;

        let path = std::env::var("FUSHI_G4_BENCH_DB").expect("FUSHI_G4_BENCH_DB");
        let conn = super::super::schema::open(std::path::Path::new(&path)).unwrap();
        let t = Truth::new(&conn);
        let col: i64 = conn
            .query_row("SELECT MIN(col) FROM collections", [], |r| r.get(0))
            .unwrap();
        let (typ, notes): (Ref, i64) = conn
            .query_row(
                "SELECT note_type_id, COUNT(*) FROM notes WHERE col = ?1 AND deleted_at IS NULL \
                 GROUP BY note_type_id ORDER BY COUNT(*) DESC LIMIT 1",
                [col],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        let Ref::Uuid(nt) = typ else {
            panic!("note type id is not a UUID")
        };
        let nt = Id(nt);
        let alias_rows: i64 = conn
            .query_row("SELECT COUNT(*) FROM alias_ix WHERE col = ?1", [col], |r| {
                r.get(0)
            })
            .unwrap();
        println!(
            "BENCH note type {} notes {notes} alias rows {alias_rows}",
            nt.text()
        );
        // 这个笔记类型上的一个字段定义、一个模板定义，与它们最新一次写入的值。
        let latest = |tag: u8| -> (String, Value) {
            let (key, k): (Vec<u8>, i64) = conn
                .query_row(
                    "SELECT key, MAX(k) FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND ent = ?3 \
                     AND state != ?4 AND substr(key, 1, 1) = ?5 GROUP BY key ORDER BY key LIMIT 1",
                    params![col, NOTE_TYPE, nt.0.as_slice(), S_PURGED, vec![tag]],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .unwrap();
            let prefix = if tag == K_FIELD_DEF {
                "fieldDef"
            } else {
                "tmplDef"
            };
            let ix = Index::new(&t, col);
            let v = ix.value_at(k).unwrap();
            (format!("{prefix}/{}", key_id(&key).unwrap().text()), v)
        };
        let (fkey, fval) = latest(K_FIELD_DEF);
        let (tkey, tval) = latest(K_TMPL_DEF);
        let with_name = |v: &Value, name: &str| {
            let mut v = v.clone();
            v["name"] = json!(name);
            v
        };
        let mut body = tval.clone();
        body["benchProbe"] = json!(1);
        let n_new = 987_654_321_i64;
        let cases: Vec<(&str, String, Value)> = vec![
            (
                "fieldDef rename",
                fkey.clone(),
                with_name(&fval, "bench renamed field"),
            ),
            (
                "fieldDef add",
                format!("fieldDef/{}", rules::field(&nt, n_new).text()),
                json!({"ankiNum": n_new, "name": "bench new field", "ord": 999}),
            ),
            ("tmplDef body", tkey.clone(), body),
            (
                "tmplDef rename",
                tkey.clone(),
                with_name(&tval, "bench renamed template"),
            ),
        ];
        let table = || -> Vec<(Vec<u8>, Vec<u8>, i64)> {
            conn.prepare("SELECT id, canon, how FROM alias_ix WHERE col = ?1 ORDER BY id")
                .unwrap()
                .query_map([col], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        for (label, key_text, value) in cases {
            let mut tables = Vec::new();
            let mut line = format!("BENCH {label}:");
            for forced in [false, true] {
                let mut best = f64::MAX;
                let mut how = (0, false, false);
                for _ in 0..3 {
                    conn.execute_batch("BEGIN IMMEDIATE").unwrap();
                    let o = op(
                        0xb7,
                        1,
                        4_000_000_000_000,
                        &[],
                        &edit(EntKind::NoteType, nt, &key_text, value.clone()),
                    );
                    t.append_native(col, &o).unwrap();
                    let entry = t.entry(col, &o.id).unwrap().unwrap();
                    let mut ix = Index::new(&t, col);
                    let started = Instant::now();
                    ix.add(&entry).unwrap();
                    if forced {
                        ix.alias_dirty = true;
                    }
                    how = ix.settle_aliases().unwrap();
                    best = best.min(started.elapsed().as_secs_f64() * 1000.0);
                    if tables.len() < usize::from(forced) + 1 {
                        tables.push(table());
                    }
                    drop(ix);
                    conn.execute_batch("ROLLBACK").unwrap();
                    t.reset();
                }
                line.push_str(&format!(
                    " {} {best:.1} ms (rows {}, proven {}, rebuilt {})",
                    if forced { "| forced full" } else { "new" },
                    how.0,
                    how.1,
                    how.2
                ));
            }
            println!("{line}");
            assert_eq!(tables[0], tables[1], "{label}: alias tables differ");
        }
    }

    /// 攒着的时候不重算，放开后的下一次收尾补上。
    #[test]
    fn held_recomputation_catches_up_on_the_next_settle() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                ix.hold_aliases(true);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                assert!(ix.aliases_stale());
                assert_eq!(ix.canonical(&r(w.note))?, r(w.note));
                ix.hold_aliases(false);
                ix.settle()?;
                assert!(!ix.aliases_stale());
                assert_eq!(ix.canonical(&r(w.note))?, r(w.c_note));
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 清除掉定义史之后，由它派生的卡验不上了（设计 §10 第 19 条），本机把这个实体列进「有生效清除、带自然键」的
    /// 清单；落不落成空洞别名表都一样。不信任清除作者的设备证据还在。
    #[test]
    fn a_purge_takes_the_evidence_away_and_the_entity_is_listed() {
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                ix.settle()?;
                assert_eq!(ix.key_evidence(EntKind::NoteType, &r(w.nt))?, 1);
                assert_eq!(ix.hollowed()?, []);
                let purge = Body4::Purge {
                    kind: EntKind::NoteType,
                    entity: key(w.nt),
                };
                native(t, &mut ix, col, &op(0xa2, 1, 9000, &[], &purge));
                ix.settle()?;
                // 笔记的 guid 在身份记录里，还验得上；卡要靠模板定义，验不上了。
                assert_eq!(ix.canonical(&r(w.note))?, r(w.c_note));
                assert_eq!(ix.canonical(&r(w.card))?, r(w.card));
                assert_eq!(ix.key_evidence(EntKind::NoteType, &r(w.nt))?, 0);
                let listed = ix.hollowed()?;
                assert_eq!(listed.len(), 1);
                assert_eq!(
                    (listed[0].kind, &listed[0].entity, listed[0].pending),
                    (EntKind::NoteType, &r(w.nt), 1)
                );
                assert_eq!(listed[0].purges.len(), 1);
                assert_eq!((listed[0].evidence, listed[0].distrusted.len()), (0, 0));
                let before = dump(t.conn(), col);
                assert_eq!(ix.execute_purges()?, 1);
                let after = dump(t.conn(), col);
                let alias = |d: &[String]| -> Vec<String> {
                    d.iter()
                        .filter(|l| l.starts_with("alias_"))
                        .cloned()
                        .collect()
                };
                assert_eq!(alias(&before), alias(&after));
                assert_eq!(ix.hollowed()?[0].pending, 0);
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
        // 同样的操作，本机不信任清除的作者：清除不执行，别名照旧。
        with(|t, col| {
            let w = world();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w));
                let purge = Body4::Purge {
                    kind: EntKind::NoteType,
                    entity: key(w.nt),
                };
                native(t, &mut ix, col, &op(0xa2, 1, 9000, &[], &purge));
                t.set_trust(col, &id(0xa2), Some(TRUST_PENDING), 1)?;
                ix.trust_changed();
                ix.settle()?;
                assert_eq!(ix.canonical(&r(w.card))?, r(w.c_card));
                // 不执行也列上（别的设备执行了它、传来的空洞本机照收），证据条数是本机还算数的。
                let listed = ix.hollowed()?;
                assert_eq!(listed.len(), 1);
                assert_eq!(
                    (
                        listed[0].purges.len(),
                        listed[0].distrusted.len(),
                        listed[0].evidence,
                        listed[0].pending
                    ),
                    (0, 1, 1, 0)
                );
                assert_eq!(ix.key_evidence(EntKind::NoteType, &r(w.nt))?, 1);
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 两台都不信任清除作者的设备：一台有原文，一台只收到执行了清除的设备传来的空洞（设计 §3.2「本机还没有这个槽」）。
    /// 两边证据不同、别名表不同；没有执行清除的设备在场，两边的清单也得各自列出这个实体，互相问就看得出分叉。
    #[test]
    fn distrusting_devices_with_and_without_the_original_both_see_the_fork() {
        let w = world();
        let purge = Body4::Purge {
            kind: EntKind::NoteType,
            entity: key(w.nt),
        };
        // (清单, 本机证据条数, 卡的规范 ID)
        type Side = (Vec<Hollow>, u64, Ref);
        let run = |void_at: Option<crate::sync2::segment::Chain>| -> Side {
            with(|t, col| {
                let mut side: Option<Side> = None;
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    for (i, b) in ops_of(&w).iter().enumerate() {
                        let seq = i as u64 + 1;
                        match (&void_at, seq) {
                            // 定义史那一条：只收到了空洞。
                            (Some(chain), 3) => t.append_native_void(col, &id(0xa1), 1, chain)?,
                            _ => native(t, &mut ix, col, &op(0xa1, seq, 100 + i as i64, &[], b)),
                        }
                    }
                    native(t, &mut ix, col, &op(0xa2, 1, 9000, &[], &purge));
                    t.set_trust(col, &id(0xa2), Some(TRUST_PENDING), 1)?;
                    ix.trust_changed();
                    ix.settle()?;
                    side = Some((
                        ix.hollowed()?,
                        ix.key_evidence(EntKind::NoteType, &r(w.nt))?,
                        ix.canonical(&r(w.card))?,
                    ));
                    Ok(())
                })
                .unwrap();
                assert_rebuild_is_identity(t, col);
                side.unwrap()
            })
        };
        let chain3 = with(|t, col| {
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 0xa1, &ops_of(&w)[..3]);
                t.chain_at(col, &id(0xa1), 3)
            })
            .unwrap()
        });
        let (b_list, b_evidence, b_card) = run(None);
        let (d_list, d_evidence, d_card) = run(Some(chain3));
        assert_eq!((b_evidence, d_evidence), (1, 0));
        assert_eq!(b_card, r(w.c_card));
        assert_eq!(d_card, r(w.card));
        for (list, evidence) in [(&b_list, b_evidence), (&d_list, d_evidence)] {
            assert_eq!(list.len(), 1);
            assert_eq!(
                (list[0].kind, &list[0].entity),
                (EntKind::NoteType, &r(w.nt))
            );
            assert_eq!((list[0].purges.len(), list[0].distrusted.len()), (0, 1));
            assert_eq!(list[0].evidence, evidence);
        }
        // 拿任一边的清单去另一边问，条数都不同。
        assert_ne!(d_list[0].evidence, b_evidence);
        assert_ne!(b_list[0].evidence, d_evidence);
    }

    /// 旧并入改名的写入者：两边有同 seq 的同一条记录才归回去。
    #[test]
    fn a_renamed_writer_goes_back_to_the_original_when_the_dots_agree() {
        with(|t, col| {
            let merged = format!("merged-{}~w1", rules::merged_writer_hash(U1, "w1").text());
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                native(
                    t,
                    &mut ix,
                    col,
                    &op(0xa1, 1, 1, &[], &Body4::salts([U1]).unwrap()),
                );
                let write = |s: HeritageStamp| {
                    Body4::Edit(Edit4 {
                        stamp: Some(s),
                        ..native_edit()
                    })
                };
                heritage(
                    t,
                    &mut ix,
                    col,
                    op(0xd1, 1, 1, &[], &write(stamp("w1", 1, r#"{"vv":{}}"#, 100))),
                );
                ix.settle()?;
                assert!(!ix.aliases_stale());
                heritage(
                    t,
                    &mut ix,
                    col,
                    op(
                        0xd2,
                        1,
                        2,
                        &[],
                        &write(stamp(&merged, 1, r#"{"vv":{}}"#, 100)),
                    ),
                );
                assert!(ix.aliases_stale());
                ix.settle()?;
                // HLC 里的写入者名字不同、物理时刻与计数相同 = 同一条记录。
                assert_eq!(ix.canonical_writer(&merged)?, "w1");
                assert_eq!(ix.canonical_writer("w1")?, "w1");
                assert_eq!(ix.alias_counts()?.writers, 1);
                Ok(())
            })
            .unwrap();
            assert_rebuild_is_identity(t, col);
        });
    }

    // ------------------------------------------------------------ 性质：到达顺序

    /// 两台设备的日志（设备内保序），任意交错、任意分批收尾，别名表与重建的相同。
    fn interleave(seed: &[bool], a: usize, b: usize) -> Vec<bool> {
        let (mut i, mut j) = (0, 0);
        let mut out = Vec::new();
        let mut it = seed.iter().cycle();
        while i < a || j < b {
            let first = *it.next().unwrap_or(&true);
            if (first && i < a) || j >= b {
                i += 1;
                out.push(true);
            } else {
                j += 1;
                out.push(false);
            }
        }
        out
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(48))]
        #[test]
        fn the_alias_table_does_not_depend_on_arrival_order(
            seed in proptest::collection::vec(any::<bool>(), 1..12),
            cuts in proptest::collection::vec(any::<bool>(), 24),
            purge in any::<bool>(),
        ) {
            let w = world();
            let fallback = rules::merge_fallback(U1, &w.review.text());
            let first = ops_of(&w);
            let (f5, t1) = (rules::field(&w.nt, 5), rules::template(&w.nt, 1));
            let def = |k: &str, d: Id, v: Value| {
                edit(EntKind::NoteType, w.nt, &format!("{k}/{}", d.text()), v)
            };
            let mut second = vec![
                edit(EntKind::Card, w.c_card, "due", json!(2)),
                log(fallback, w.card, 2000),
                log(Id::new_v7(1_700_000_000_900), w.c_card, 3000),
                edit(EntKind::Deck, rules::deck(Some(U1), "D"), "name", json!("D")),
                edit(EntKind::Card, w.card, "deck", json!(rules::deck(Some(U1), "D").text())),
                // 字段 / 模板定义：加、改名、只改正文；新模板下的卡可能先于模板到。
                def("fieldDef", f5, json!({"ankiNum": 5, "name": "Extra"})),
                edit(EntKind::Card, rules::card(&w.note, &t1, 0), "due", json!(5)),
                def("tmplDef", t1, json!({"ankiNum": 1, "name": "Card 2"})),
                def("fieldDef", f5, json!({"ankiNum": 5, "name": "Hint"})),
                def("tmplDef", t1, json!({"ankiNum": 1, "name": "Card 2", "qfmt": "x"})),
            ];
            if purge {
                second.push(Body4::Purge { kind: EntKind::NoteType, entity: key(w.nt) });
            }
            let order = interleave(&seed, first.len(), second.len());
            let run = |order: &[bool], cuts: &[bool]| -> Vec<String> {
                with(|t, col| {
                    t.tx(|t| {
                        let mut ix = Index::new(t, col);
                        let (mut i, mut j) = (0, 0);
                        for (n, from_first) in order.iter().enumerate() {
                            if *from_first {
                                native(t, &mut ix, col, &op(0xa1, i as u64 + 1, 100 + i as i64, &[], &first[i]));
                                i += 1;
                            } else {
                                native(t, &mut ix, col, &op(0xa2, j as u64 + 1, 900 + j as i64, &[], &second[j]));
                                j += 1;
                            }
                            if cuts[n % cuts.len()] {
                                ix.settle()?;
                            }
                        }
                        ix.settle()?;
                        Ok(())
                    })
                    .unwrap();
                    let incremental = dump(t.conn(), col);
                    t.tx(|t| Index::new(t, col).rebuild_all()).unwrap();
                    let rebuilt = dump(t.conn(), col);
                    assert_eq!(incremental, rebuilt);
                    rebuilt.into_iter().filter(|l| l.starts_with("alias_")).collect()
                })
            };
            let got = run(&order, &cuts);
            let straight: Vec<bool> = (0..first.len()).map(|_| true).chain((0..second.len()).map(|_| false)).collect();
            // 操作主键含本机设备号（按设备第一次出现的顺序发），别名表里没有它：换一种到达顺序逐行相同。
            prop_assert_eq!(got, run(&straight, &[false]));
        }
    }
}
